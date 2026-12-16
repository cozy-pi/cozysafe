//! The library and its vaults: create, unlock, lock, change keys.
//!
//! On disk (all under one library directory):
//!
//! ```text
//! library.json            format, Argon2id parameters, library salt, Secret Key
//!                         fingerprint (none of it secret)
//! vaults/<id>/header.json vault salt, wrapped Master Key, sealed metadata (name)
//! vaults/<id>/items/      one encrypted object per item, see [`items`]
//! vaults/<id>/vault.db    SQLite index of the items' sealed records, see [`db`]
//! ```
//!
//! Unlocking derives the root key once and then tries every vault header; the
//! password alone decides which vault opens, and nothing on disk names a vault in
//! the clear.
//!
//! The Secret Key is not stored here: the app keeps it in the platform keystore and
//! passes it in (`docs/adr/0001-encryption.md`).

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};

use cs_crypto::kdf::{self, KdfParams};
use cs_crypto::{wrap, Key, SecretKey, SALT_LEN};
use zeroize::Zeroizing;

use crate::passwords::{check_new_password, PasswordCheck};
use crate::{db, pin};
use crate::{Error, Result};

const FORMAT: u32 = 1;
pub const LIBRARY_FILE: &str = "library.json";
pub const VAULTS_DIR: &str = "vaults";
pub const HEADER_FILE: &str = "header.json";
/// Master Key wrapped by a key that lives in the platform keystore behind biometrics.
const BIOMETRIC_FILE: &str = "biometric";
/// Vaults set to be deleted later, one file per vault id ([`Library::schedule_delete`]).
const DELETE_AT_DIR: &str = "delete-at";

use crate::format::{KdfJson, LibraryHeader, VaultHeader, VaultMeta};

/// The set of vaults in one directory, sharing a library salt and Secret Key.
pub struct Library {
    dir: PathBuf,
    params: KdfParams,
    salt: [u8; SALT_LEN],
    secret_key: SecretKey,
}

/// An unlocked vault. Holds the Master Key until dropped (wiped on drop).
pub struct OpenVault {
    pub id: String,
    pub name: String,
    pub icon: String,
    pub color: String,
    /// Top Secret Mode for this vault (ADR 0007), sealed in its meta.
    pub top_secret: bool,
    pub(crate) dir: PathBuf,
    pub(crate) master_key: Key,
    pub(crate) index: db::Index,
}

/// Sealing and opening with a vault's Master Key, for the code built on the core (sync):
/// the key itself never leaves `cs-core`. Shared across threads where the vault (its
/// SQLite connection) cannot be.
#[derive(Clone, Copy)]
pub struct Sealer<'a>(&'a Key);

impl Sealer<'_> {
    pub fn seal(&self, plain: &[u8], aad: &[u8]) -> Vec<u8> {
        wrap::seal(self.0, plain, aad)
    }

    pub fn open(&self, sealed: &[u8], aad: &[u8]) -> Result<Zeroizing<Vec<u8>>> {
        Ok(wrap::open(self.0, sealed, aad)?)
    }
}

impl OpenVault {
    /// The same vault for reading only, on its own SQLite connection ([`db::Index::
    /// open_reader`]): it opens items and lists them while this one is busy (a sync), and
    /// any write through it fails. Its copy of the Master Key is wiped when it is dropped.
    pub fn reader(&self) -> Result<OpenVault> {
        Ok(OpenVault {
            id: self.id.clone(),
            name: self.name.clone(),
            icon: self.icon.clone(),
            color: self.color.clone(),
            top_secret: self.top_secret,
            dir: self.dir.clone(),
            master_key: self.master_key.clone(),
            index: db::Index::open_reader(&self.dir)?,
        })
    }

    /// The vault's folder on this device.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// The vault index.
    pub fn index(&self) -> &db::Index {
        &self.index
    }

    /// Seal and open with the Master Key ([`Sealer`]).
    pub fn sealer(&self) -> Sealer<'_> {
        Sealer(&self.master_key)
    }

    /// The key a nearby-device session is built on (docs/adr/0003, P2P security): only a
    /// device holding this vault can derive it.
    pub fn p2p_key(&self) -> Key {
        cs_crypto::kdf::subkey(&self.master_key, &format!("p2p/v1/{}", self.id))
    }

    /// The seed of the vault's identity keys (cs-identity, docs/adr/0008-vault-identity.md):
    /// from the Master Key, which never changes, so every device holding the vault, and a
    /// restore from the 24 words, gets the same identity.
    pub fn identity_seed(&self) -> Key {
        identity_seed(&self.master_key, &self.id)
    }

    /// Forget what was agreed with a sync place made anew for one session between two
    /// devices. A place other devices may have read before: [`OpenVault::restart_journal`].
    pub fn forget_sync_place(&self, key: &str) -> Result<()> {
        self.index.forget_remote(key)
    }

    /// The copy in a sync place was deleted: the next sync sends everything there again,
    /// in a new journal of this device that the other devices read from its start.
    pub fn restart_journal(&self, key: &str) -> Result<()> {
        let journal = crate::hex::encode(&cs_crypto::generate_salt()[..8]);
        self.index.restart_journal(key, &journal)
    }

    /// The connections this vault made, newest first (Settings → Sync shows them). Sealed
    /// with the Master Key like everything else in the index.
    pub fn connection_log(&self) -> Result<Vec<String>> {
        let Some(sealed) = self.index.meta_get(CONNECTION_LOG)? else {
            return Ok(Vec::new());
        };
        let bytes = crate::hex::decode(sealed).ok_or(Error::Corrupt("connection log"))?;
        let plain = cs_crypto::wrap::open(&self.master_key, &bytes, CONNECTION_LOG.as_bytes())
            .map_err(|_| Error::Corrupt("connection log"))?;
        crate::format::strings_from_json(&plain).map_err(|_| Error::Corrupt("connection log"))
    }

    /// Add one line to [`OpenVault::connection_log`], keeping the newest
    /// [`CONNECTION_LOG_LEN`].
    pub fn log_connection(&self, line: &str) -> Result<()> {
        let mut log = self.connection_log().unwrap_or_default();
        log.insert(0, line.to_owned());
        log.truncate(CONNECTION_LOG_LEN);
        let plain = crate::format::strings_to_json(&log);
        let sealed = cs_crypto::wrap::seal(&self.master_key, &plain, CONNECTION_LOG.as_bytes());
        self.index
            .meta_set(CONNECTION_LOG, &crate::hex::encode(sealed))
    }
}

const CONNECTION_LOG: &str = "connection-log";
/// Lines kept in the connection log.
pub const CONNECTION_LOG_LEN: usize = 50;

impl Library {
    /// Whether a library with at least one vault exists in `dir`.
    /// The vaults on this device, as far as can be told without opening them: an id and
    /// which ways open each (names and icons are sealed with each vault's own key). For
    /// the Debug page only: in everyday use the app never lists vaults, so a second vault
    /// stays unseen.
    pub fn vault_slots(dir: &Path) -> Result<Vec<VaultSlot>> {
        let entries = match fs::read_dir(dir.join(VAULTS_DIR)) {
            Ok(d) => d,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(e.into()),
        };
        let mut slots = Vec::new();
        for entry in entries {
            let entry = entry?;
            let Some(id) = id_name(&entry.file_name().to_string_lossy()) else {
                continue;
            };
            let Some(header) = read_header(&entry.path()) else {
                continue;
            };
            slots.push(VaultSlot {
                size_bytes: dir_size(&entry.path()),
                has_password: header.has_password(),
                has_pin: entry.path().join(pin::PIN_FILE).is_file(),
                has_biometric: entry.path().join(BIOMETRIC_FILE).is_file(),
                delete_at_ms: Library::delete_at(dir, &id),
                created_ms: created_ms(&entry.path()),
                id,
            });
        }
        slots.sort_by(|a, b| a.id.cmp(&b.id));
        Ok(slots)
    }

    /// Delete a vault without opening it (its password and PIN forgotten): its folder,
    /// header first as [`OpenVault::destroy`] does. Nothing in it can be brought back.
    /// The caller makes sure it is not the open one and that the owner confirmed.
    pub fn destroy_unopened(dir: &Path, vault_id: &str) -> Result<()> {
        let id = id_name(vault_id).ok_or(Error::Corrupt("vault id"))?;
        let vault_dir = dir.join(VAULTS_DIR).join(&id);
        if !vault_dir.join(HEADER_FILE).is_file() {
            return Err(Error::Corrupt("no such vault"));
        }
        fs::remove_file(vault_dir.join(HEADER_FILE))?;
        fs::remove_dir_all(&vault_dir)?;
        Library::cancel_delete(dir, &id)?;
        Ok(())
    }

    /// Set a vault whose password is forgotten to be deleted at `at_ms` (the app: seven
    /// days on). Kept beside the vaults, not in the vault's folder (backups and sync
    /// carry that folder), as `delete-at/<id>`: the time in the clear, as the vault's
    /// size already is. The caller asked the phone's owner first.
    pub fn schedule_delete(dir: &Path, vault_id: &str, at_ms: i64) -> Result<()> {
        let id = id_name(vault_id).ok_or(Error::Corrupt("vault id"))?;
        if !dir.join(VAULTS_DIR).join(&id).join(HEADER_FILE).is_file() {
            return Err(Error::Corrupt("no such vault"));
        }
        fs::create_dir_all(dir.join(DELETE_AT_DIR))?;
        write_atomic(
            &dir.join(DELETE_AT_DIR).join(&id),
            at_ms.to_string().as_bytes(),
        )
    }

    /// When `vault_id` is set to be deleted, if it is.
    pub fn delete_at(dir: &Path, vault_id: &str) -> Option<i64> {
        let id = id_name(vault_id)?;
        fs::read_to_string(dir.join(DELETE_AT_DIR).join(id))
            .ok()?
            .trim()
            .parse()
            .ok()
    }

    /// Keep the vault after all: its deletion is dropped (it opened with its password,
    /// or the owner cancelled).
    pub fn cancel_delete(dir: &Path, vault_id: &str) -> Result<()> {
        let id = id_name(vault_id).ok_or(Error::Corrupt("vault id"))?;
        remove_if_exists(&dir.join(DELETE_AT_DIR).join(id))
    }

    /// Delete every vault whose time has come, never one `in_use` says is (the open one, or
    /// one a sync still holds). The ids deleted.
    pub fn purge_due(
        dir: &Path,
        now_ms: i64,
        in_use: &dyn Fn(&str) -> bool,
    ) -> Result<Vec<String>> {
        let entries = match fs::read_dir(dir.join(DELETE_AT_DIR)) {
            Ok(d) => d,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(e) => return Err(e.into()),
        };
        let mut gone = Vec::new();
        for entry in entries.flatten() {
            let Some(id) = id_name(&entry.file_name().to_string_lossy()) else {
                continue;
            };
            if in_use(&id) {
                continue;
            }
            match Library::delete_at(dir, &id) {
                Some(at) if at <= now_ms => {}
                _ => continue,
            }
            if dir.join(VAULTS_DIR).join(&id).join(HEADER_FILE).is_file() {
                Library::destroy_unopened(dir, &id)?;
            } else {
                Library::cancel_delete(dir, &id)?;
            }
            gone.push(id);
        }
        Ok(gone)
    }

    pub fn has_vaults(dir: &Path) -> bool {
        fs::read_dir(dir.join(VAULTS_DIR))
            .map(|mut it| {
                it.any(|e| {
                    e.map(|e| e.path().join(HEADER_FILE).is_file())
                        .unwrap_or(false)
                })
            })
            .unwrap_or(false)
    }

    /// With no vault left in `dir`, forget the library's salt and Secret Key fingerprint,
    /// so the next vault can start it with a new Secret Key (a device whose last vault was
    /// deleted, holding a 128-bit key from before the 24 words). Refuses, returning
    /// false, while any vault is there.
    pub fn reset_if_empty(dir: &Path) -> Result<bool> {
        if Library::has_vaults(dir) {
            return Ok(false);
        }
        match fs::remove_file(dir.join(LIBRARY_FILE)) {
            Ok(()) => Ok(true),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(true),
            Err(e) => Err(e.into()),
        }
    }

    /// Open the library in `dir` with the app's Secret Key, creating the library (salt,
    /// fingerprint) with `params_if_new` if absent. A Secret Key from another library is
    /// refused with [`Error::WrongSecretKey`] instead of failing every password.
    pub fn open_or_create(
        dir: &Path,
        params_if_new: KdfParams,
        secret_key: SecretKey,
    ) -> Result<Library> {
        let header_path = dir.join(LIBRARY_FILE);
        if !header_path.exists() {
            fs::create_dir_all(dir.join(VAULTS_DIR))?;
            let header = LibraryHeader {
                format: FORMAT,
                kdf: KdfJson {
                    m_kib: params_if_new.m_kib,
                    t: params_if_new.t,
                    p: params_if_new.p,
                },
                salt: crate::hex::encode(cs_crypto::generate_salt()),
                secret_key: Some(secret_key.fingerprint()),
                prev_secret_key: None,
            };
            write_atomic(&header_path, &header.to_json_pretty())?;
        }

        let mut header = read_library_header(dir)?;
        // A cost under the floor means a tampered library.json: refused before any
        // password is tried with it.
        let params = KdfParams::from(header.kdf);
        params.check()?;
        let fits = |f: &Option<String>| {
            f.as_deref()
                .is_some_and(|f| secret_key.fingerprint_matches(f))
        };
        let (current, prev) = (fits(&header.secret_key), fits(&header.prev_secret_key));
        match &header.secret_key {
            // The new key of a change that has reached the device: the old one goes. Not
            // when the old key's 16 bits match too (one change in 65536): which one the
            // device holds cannot be told, so both stay accepted.
            Some(_) if current && header.prev_secret_key.is_some() && !prev => {
                finish_key_change(dir, &mut header, &secret_key)?;
            }
            // The old key of a change the device has not taken up yet: still fine.
            Some(_) if current || prev => {}
            Some(_) => return Err(Error::WrongSecretKey),
            None => {
                // Older library: record the fingerprint now.
                header.secret_key = Some(secret_key.fingerprint());
                write_atomic(&header_path, &header.to_json_pretty())?;
            }
        }
        // Fingerprints from before 0.1.68 (16 hex) are cut to the 4 now written.
        if shorten_fingerprints(&mut header) {
            write_atomic(&header_path, &header.to_json_pretty())?;
        }
        let salt = decode_array::<SALT_LEN>(&header.salt, "library salt")?;
        first_seen()
            .entry((dir.to_path_buf(), salt))
            .or_insert_with(|| changing(&header));
        Ok(Library {
            dir: dir.to_path_buf(),
            params,
            salt,
            secret_key,
        })
    }

    /// Whether `secret_key` belongs to the library in `dir` (true when the library
    /// predates fingerprints and cannot tell). A hint only: a key that matches by chance
    /// still opens nothing.
    pub fn secret_key_fits(dir: &Path, secret_key: &SecretKey) -> bool {
        match read_library_header(dir) {
            Ok(h) => h
                .secret_key
                .is_none_or(|f| secret_key.fingerprint_matches(&f)),
            Err(_) => false,
        }
    }

    /// Create a vault. Refuses passwords [`check_new_password`] refuses and passwords another
    /// vault already opens with.
    pub fn create_vault(&self, name: &str, password: &str) -> Result<OpenVault> {
        let name = name.trim();
        if name.is_empty() {
            return Err(Error::EmptyName);
        }
        self.create_with_meta(
            VaultMeta {
                name: name.to_owned(),
                ..Default::default()
            },
            password,
        )
    }

    /// Create a vault known by its icon and colour (no name), opened by `password`: what
    /// the app makes since the PIN went (decisions 2026-10-28). Same checks as
    /// [`Library::create_vault`].
    pub fn create_vault_with_password(
        &self,
        icon: &str,
        color: &str,
        password: &str,
    ) -> Result<OpenVault> {
        self.create_vault_in_mode(icon, color, password, false)
    }

    /// [`Library::create_vault_with_password`] in a chosen mode: each vault has its own
    /// (ADR 0007).
    pub fn create_vault_in_mode(
        &self,
        icon: &str,
        color: &str,
        password: &str,
        top_secret: bool,
    ) -> Result<OpenVault> {
        self.create_with_meta(
            VaultMeta {
                icon: icon.to_owned(),
                color: color.to_owned(),
                top_secret,
                ..Default::default()
            },
            password,
        )
    }

    /// [`Library::create_vault_in_mode`] for a vault drafted first ([`VaultDraft`]): it
    /// gets the draft's id and Master Key, so the identity shown before the password was
    /// typed is the vault's.
    pub fn create_vault_from_draft(
        &self,
        draft: VaultDraft,
        icon: &str,
        color: &str,
        password: &str,
        top_secret: bool,
    ) -> Result<OpenVault> {
        if check_new_password(password) != PasswordCheck::Ok {
            return Err(Error::WeakPassword);
        }
        let meta = VaultMeta {
            icon: icon.to_owned(),
            color: color.to_owned(),
            top_secret,
            ..Default::default()
        };
        self.create_unchecked_with(meta, password, Some(draft))
    }

    /// The test vault of Android test builds (owner 2026-11-01): an everyday vault opened
    /// by [`TEST_VAULT_PASSWORD`], which testers type on their other devices. The only
    /// vault made without the new-password rules, and only with that fixed password: no
    /// caller can pass a weak one of its own.
    pub fn create_test_vault(&self, icon: &str, color: &str) -> Result<OpenVault> {
        self.create_unchecked(
            VaultMeta {
                icon: icon.to_owned(),
                color: color.to_owned(),
                ..Default::default()
            },
            TEST_VAULT_PASSWORD,
        )
    }

    fn create_with_meta(&self, meta: VaultMeta, password: &str) -> Result<OpenVault> {
        if check_new_password(password) != PasswordCheck::Ok {
            return Err(Error::WeakPassword);
        }
        self.create_unchecked(meta, password)
    }

    fn create_unchecked(&self, meta: VaultMeta, password: &str) -> Result<OpenVault> {
        self.create_unchecked_with(meta, password, None)
    }

    fn create_unchecked_with(
        &self,
        meta: VaultMeta,
        password: &str,
        draft: Option<VaultDraft>,
    ) -> Result<OpenVault> {
        let root = kdf::derive_root(
            password.as_bytes(),
            &self.secret_key,
            &self.salt,
            self.params,
        )?;
        if self.find_vault(&root)?.is_some() {
            return Err(Error::PasswordInUse);
        }

        let VaultDraft { id, master_key } = draft.unwrap_or_default();
        let vault_salt = cs_crypto::generate_salt();
        let kek = kdf::vault_kek(&root, &vault_salt);
        let sealed = meta.to_json();
        let header = VaultHeader {
            format: FORMAT,
            prev_wrapped_master_key: String::new(),
            secret_key: None,
            salt: crate::hex::encode(vault_salt),
            wrapped_master_key: crate::hex::encode(wrap::wrap_key(
                &kek,
                &master_key,
                &aad(&id, "master-key"),
            )),
            meta: crate::hex::encode(wrap::seal(&master_key, &sealed, &aad(&id, "meta"))),
        };
        let vault_dir = self.dir.join(VAULTS_DIR).join(&id);
        fs::create_dir_all(&vault_dir)?;
        write_atomic(&vault_dir.join(HEADER_FILE), &header.to_json_pretty())?;
        let index = db::Index::open(&vault_dir)?;
        Ok(OpenVault {
            id,
            name: meta.name,
            icon: meta.icon,
            color: meta.color,
            top_secret: meta.top_secret,
            dir: vault_dir,
            master_key,
            index,
        })
    }

    /// Open whichever vault this password belongs to, or `None`.
    pub fn unlock(&self, password: &str) -> Result<Option<OpenVault>> {
        let root = kdf::derive_root(
            password.as_bytes(),
            &self.secret_key,
            &self.salt,
            self.params,
        )?;
        let Some(found) = self.find_key(&root)? else {
            return Ok(None);
        };
        // The current wrap opens with the key this device holds: the one kept from a key
        // change has done its work (and may open with a password changed since).
        if found.current
            && !found.header.prev_wrapped_master_key.is_empty()
            && self.holds_its_key().unwrap_or(false)
        {
            let mut header = found.header.clone();
            header.prev_wrapped_master_key.clear();
            header.secret_key = None;
            // Not in the way of opening the vault: tried again at the next unlock.
            let _ = write_atomic(&found.dir.join(HEADER_FILE), &header.to_json_pretty())
                .and_then(|()| self.forget_old_key());
        }
        found.open().map(Some)
    }

    /// This library's folder.
    pub fn dir(&self) -> &Path {
        &self.dir
    }

    /// Whether `password` opens a vault in this library. Opens nothing: asked before a
    /// restore or a new vault, so that two vaults on a device never share a password
    /// (the password picks the vault, and only the first would ever open).
    pub fn opens_with(&self, password: &str) -> Result<bool> {
        let root = kdf::derive_root(
            password.as_bytes(),
            &self.secret_key,
            &self.salt,
            self.params,
        )?;
        Ok(self.find_key(&root)?.is_some())
    }

    fn find_vault(&self, root: &Key) -> Result<Option<OpenVault>> {
        self.find_key(root)?.map(Found::open).transpose()
    }

    /// The vault `root` unwraps.
    fn find_key(&self, root: &Key) -> Result<Option<Found>> {
        let dir = match fs::read_dir(self.dir.join(VAULTS_DIR)) {
            Ok(d) => d,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        for entry in dir {
            let entry = entry?;
            let id = entry.file_name().to_string_lossy().into_owned();
            // A damaged header must not stop the other vaults from opening.
            let Some(header) = read_header(&entry.path()) else {
                continue;
            };
            if !header.has_password() {
                continue;
            }
            let Ok(salt) = decode_array::<SALT_LEN>(&header.salt, "vault salt") else {
                continue;
            };
            let kek = kdf::vault_kek(root, &salt);
            // The current wrap, or the old one while a Secret Key change is under way.
            let opened = [&header.wrapped_master_key, &header.prev_wrapped_master_key]
                .into_iter()
                .enumerate()
                .filter(|(_, w)| !w.is_empty())
                .filter_map(|(n, w)| Some((n, crate::hex::decode(w)?)))
                .find_map(|(n, w)| {
                    let key = wrap::unwrap_key(&kek, &w, &aad(&id, "master-key")).ok()?;
                    Some((n == 0, key))
                });
            let Some((current, master_key)) = opened else {
                continue;
            };
            return Ok(Some(Found {
                id,
                dir: entry.path(),
                header,
                master_key,
                current,
            }));
        }
        Ok(None)
    }

    /// Whether some vault in `dir` can be opened with biometrics on this device.
    pub fn has_biometric(dir: &Path) -> bool {
        fs::read_dir(dir.join(VAULTS_DIR))
            .map(|mut it| {
                it.any(|e| {
                    e.map(|e| e.path().join(BIOMETRIC_FILE).is_file())
                        .unwrap_or(false)
                })
            })
            .unwrap_or(false)
    }

    /// Drop every biometric copy, e.g. after the keystore invalidated its key because
    /// the enrolled fingerprints or face changed.
    pub fn forget_biometric(dir: &Path) -> Result<()> {
        if let Ok(entries) = fs::read_dir(dir.join(VAULTS_DIR)) {
            for entry in entries.flatten() {
                remove_if_exists(&entry.path().join(BIOMETRIC_FILE))?;
            }
        }
        Ok(())
    }

    /// Open the vault whose biometric copy `key` unwraps. Needs neither the password nor
    /// the Secret Key: `key` comes out of the platform keystore only after a biometric check.
    pub fn unlock_biometric(dir: &Path, key: &Key) -> Result<Option<OpenVault>> {
        let entries = match fs::read_dir(dir.join(VAULTS_DIR)) {
            Ok(d) => d,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        for entry in entries {
            let path = entry?.path();
            let Ok(wrapped) = fs::read_to_string(path.join(BIOMETRIC_FILE)) else {
                continue;
            };
            let (Some(header), Some(id)) = (read_header(&path), path.file_name()) else {
                continue;
            };
            let id = id.to_string_lossy().into_owned();
            let Some(wrapped) = crate::hex::decode(wrapped.trim()) else {
                continue;
            };
            let Ok(master_key) = wrap::unwrap_key(key, &wrapped, &aad(&id, "biometric")) else {
                continue;
            };
            return open_with(id, path, &header, master_key).map(Some);
        }
        Ok(None)
    }
}

impl Library {
    /// Create a vault that starts with only a PIN on this device (no password yet).
    /// The PIN must not open another vault here: a PIN picks its vault.
    pub fn create_vault_with_pin(
        &self,
        icon: &str,
        color: &str,
        pin: &str,
        device_key: &SecretKey,
        pin_params: KdfParams,
    ) -> Result<OpenVault> {
        if Library::pin_owner(&self.dir, pin, device_key)?.is_some() {
            return Err(Error::PinInUse);
        }
        let id = crate::hex::encode(cs_crypto::generate_salt());
        let master_key = Key::generate();
        let meta = VaultMeta {
            icon: icon.to_owned(),
            color: color.to_owned(),
            ..Default::default()
        };
        let header = VaultHeader {
            format: FORMAT,
            prev_wrapped_master_key: String::new(),
            secret_key: None,
            salt: crate::hex::encode(cs_crypto::generate_salt()),
            wrapped_master_key: String::new(),
            meta: crate::hex::encode(wrap::seal(&master_key, &meta.to_json(), &aad(&id, "meta"))),
        };
        let vault_dir = self.dir.join(VAULTS_DIR).join(&id);
        fs::create_dir_all(&vault_dir)?;
        write_atomic(&vault_dir.join(HEADER_FILE), &header.to_json_pretty())?;
        let index = db::Index::open(&vault_dir)?;
        let vault = OpenVault {
            id,
            name: String::new(),
            icon: meta.icon,
            color: meta.color,
            top_secret: meta.top_secret,
            dir: vault_dir,
            master_key,
            index,
        };
        if let Err(e) = vault.enable_pin(pin, device_key, pin_params) {
            let _ = fs::remove_dir_all(&vault.dir);
            return Err(e);
        }
        Ok(vault)
    }

    /// Whether any vault here can be opened with a password (shows "Use password").
    pub fn any_password(dir: &Path) -> bool {
        fs::read_dir(dir.join(VAULTS_DIR))
            .map(|it| {
                it.flatten()
                    .any(|e| read_header(&e.path()).is_some_and(|h| h.has_password()))
            })
            .unwrap_or(false)
    }

    /// Set or change this vault's password: re-wraps the Master Key, nothing else is
    /// re-encrypted, so it is instant whatever the vault's size. A password that already
    /// opens another vault is refused (the password picks the vault).
    ///
    /// The old password opens nothing here afterwards, also when a Recovery Key change was
    /// left half-way: the new wrap replaces both of that change's. That is only safe with
    /// the words this device keeps, so while that is not known
    /// ([`Library::holds_its_key`]) it is refused with [`Error::KeyChangePending`]. The
    /// header is written last and at once: stopped before it, the old password still
    /// opens the vault.
    pub fn set_password(&self, vault: &OpenVault, password: &str) -> Result<()> {
        if check_new_password(password) != PasswordCheck::Ok {
            return Err(Error::WeakPassword);
        }
        if !self.holds_its_key()? {
            return Err(Error::KeyChangePending);
        }
        let root = kdf::derive_root(
            password.as_bytes(),
            &self.secret_key,
            &self.salt,
            self.params,
        )?;
        if let Some(other) = self.find_vault(&root)? {
            if other.id != vault.id {
                return Err(Error::PasswordInUse);
            }
        }
        let mut header = read_header(&vault.dir).ok_or(Error::Corrupt("vault header"))?;
        let salt = decode_array::<SALT_LEN>(&header.salt, "vault salt")?;
        let kek = kdf::vault_kek(&root, &salt);
        let mut lib = read_library_header(&self.dir)?;
        if self.matches(&lib.prev_secret_key) {
            // The change never reached this device: its words are still the old ones, and
            // the library is theirs again. Any other vault keeps both its wraps; the old
            // words open it as before.
            lib.secret_key = Some(self.secret_key.fingerprint());
            lib.prev_secret_key = None;
            write_atomic(&self.dir.join(LIBRARY_FILE), &lib.to_json_pretty())?;
        }
        header.wrapped_master_key = crate::hex::encode(wrap::wrap_key(
            &kek,
            &vault.master_key,
            &aad(&vault.id, "master-key"),
        ));
        header.prev_wrapped_master_key.clear();
        header.secret_key = None;
        write_atomic(&vault.dir.join(HEADER_FILE), &header.to_json_pretty())?;
        // The password is changed; what is left of a finished key change can wait.
        let _ = self.forget_old_key();
        Ok(())
    }

    fn matches(&self, fingerprint: &Option<String>) -> bool {
        fingerprint
            .as_deref()
            .is_some_and(|f| self.secret_key.fingerprint_matches(f))
    }

    /// Whether the key this library was opened with is certainly the one this device
    /// keeps. Not so from the moment a Recovery Key change is made until the app says the
    /// new key is stored: this run still holds the old key, the keystore may have either.
    /// When the change was already half-way the first time this run opened the library,
    /// the key came from the keystore after it, so it is the one kept there.
    fn holds_its_key(&self) -> Result<bool> {
        let lib = read_library_header(&self.dir)?;
        let current = self.matches(&lib.secret_key);
        let Some(now) = changing(&lib) else {
            if !current && lib.secret_key.is_some() {
                return Err(Error::WrongSecretKey); // the change ended, this is the old key
            }
            return Ok(true);
        };
        if current && !self.matches(&lib.prev_secret_key) {
            return Ok(true);
        }
        Ok(first_seen().get(&(self.dir.clone(), self.salt)) == Some(&Some(now)))
    }

    /// Whether a change to `new_key` may start: not over one whose end is not known, which
    /// would drop the wrap of words this device may already keep. The same key again is
    /// that change tried again.
    fn may_change_to(&self, new_key: &SecretKey) -> Result<()> {
        let current = read_library_header(&self.dir)?.secret_key;
        if self.holds_its_key()? || current.is_some_and(|f| new_key.fingerprint_matches(&f)) {
            return Ok(());
        }
        Err(Error::KeyChangePending)
    }

    /// With the new key in use and no vault keeping an old wrap, the library stops
    /// accepting the old key.
    fn forget_old_key(&self) -> Result<()> {
        let mut lib = read_library_header(&self.dir)?;
        if lib.prev_secret_key.is_none()
            || !self.matches(&lib.secret_key)
            || self.matches(&lib.prev_secret_key)
        {
            return Ok(());
        }
        for entry in fs::read_dir(self.dir.join(VAULTS_DIR))? {
            if read_header(&entry?.path()).is_some_and(|h| !h.prev_wrapped_master_key.is_empty()) {
                return Ok(());
            }
        }
        lib.prev_secret_key = None;
        write_atomic(&self.dir.join(LIBRARY_FILE), &lib.to_json_pretty())
    }

    /// Move this library to `new_key` (a new Recovery Key), keeping every item: the
    /// vault's Master Key is wrapped again with its password and the new key. False if
    /// `password` is not this vault's. Only when no other vault here opens by password
    /// (they share the key); [`Library::change_secret_key_all`] moves them all.
    ///
    /// Crash-safe in this order: (1) the vault keeps its old wrap beside the new one,
    /// (2) the library accepts both keys, (3) the app stores the new key, (4) opening with
    /// it ([`Library::open_or_create`]) drops the old wrap and fingerprint. Stopped
    /// anywhere, the key the device holds still opens the vault. Backups made before
    /// still need the old key.
    pub fn change_secret_key(
        &self,
        vault: &OpenVault,
        password: &str,
        new_key: &SecretKey,
    ) -> Result<bool> {
        if self.password_vaults()?.iter().any(|id| *id != vault.id) {
            return Err(Error::Corrupt("another vault uses this Recovery Key"));
        }
        self.may_change_to(new_key)?;
        if !self.rewrap(vault, password, new_key)? {
            return Ok(false);
        }
        self.accept_key(new_key)?;
        Ok(true)
    }

    /// [`Library::change_secret_key`] for every vault here that opens by password (owner
    /// 2026-10-25: with two vaults the change refused): one password per vault, in any
    /// order. Nothing changes until each of them is given; then each is wrapped again
    /// (same crash-safe order), and only then does the library take the new key.
    /// Vaults opened only by a PIN do not depend on the key and are left alone.
    pub fn change_secret_key_all(
        &self,
        passwords: &[&str],
        new_key: &SecretKey,
    ) -> Result<KeyChange> {
        self.may_change_to(new_key)?;
        let mut opened: Vec<(OpenVault, &str)> = Vec::new();
        for &password in passwords {
            let Some(vault) = self.unlock(password)? else {
                return Ok(KeyChange::WrongPassword);
            };
            if !opened.iter().any(|(v, _)| v.id == vault.id) {
                opened.push((vault, password));
            }
        }
        let missing = self
            .password_vaults()?
            .iter()
            .filter(|id| !opened.iter().any(|(v, _)| v.id == **id))
            .count();
        if missing > 0 {
            return Ok(KeyChange::OthersNeeded(missing));
        }
        for (vault, password) in &opened {
            if !self.rewrap(vault, password, new_key)? {
                return Ok(KeyChange::WrongPassword);
            }
        }
        self.accept_key(new_key)?;
        Ok(KeyChange::Changed)
    }

    /// The vaults here that open by password (their wraps depend on the Recovery Key).
    fn password_vaults(&self) -> Result<Vec<String>> {
        let mut ids = Vec::new();
        for entry in fs::read_dir(self.dir.join(VAULTS_DIR))? {
            let entry = entry?;
            if read_header(&entry.path()).is_some_and(|h| h.has_password()) {
                ids.push(entry.file_name().to_string_lossy().into_owned());
            }
        }
        Ok(ids)
    }

    /// Step 1 for one vault: its Master Key wrapped with `password` and `new_key`, the old
    /// wrap kept beside it. False if `password` is not this vault's.
    fn rewrap(&self, vault: &OpenVault, password: &str, new_key: &SecretKey) -> Result<bool> {
        let old_root = kdf::derive_root(
            password.as_bytes(),
            &self.secret_key,
            &self.salt,
            self.params,
        )?;
        let mut header = read_header(&vault.dir).ok_or(Error::Corrupt("vault header"))?;
        let salt = decode_array::<SALT_LEN>(&header.salt, "vault salt")?;
        let old_kek = kdf::vault_kek(&old_root, &salt);
        let aad = aad(&vault.id, "master-key");
        // Which wrap the old key opens (the current one, or the kept one after a change
        // that stopped half-way): that one is kept until the end.
        let Some(old_wrap) = [&header.wrapped_master_key, &header.prev_wrapped_master_key]
            .into_iter()
            .filter(|w| !w.is_empty())
            .find(|w| {
                crate::hex::decode(w).is_some_and(|b| {
                    wrap::unwrap_key(&old_kek, &b, &aad).is_ok_and(|k| k == vault.master_key)
                })
            })
            .cloned()
        else {
            return Ok(false);
        };
        let new_root = kdf::derive_root(password.as_bytes(), new_key, &self.salt, self.params)?;
        let new_kek = kdf::vault_kek(&new_root, &salt);
        header.prev_wrapped_master_key = old_wrap;
        header.wrapped_master_key =
            crate::hex::encode(wrap::wrap_key(&new_kek, &vault.master_key, &aad));
        header.secret_key = Some(new_key.fingerprint());
        write_atomic(&vault.dir.join(HEADER_FILE), &header.to_json_pretty())?;
        Ok(true)
    }

    /// Step 2: the library accepts both keys.
    fn accept_key(&self, new_key: &SecretKey) -> Result<()> {
        // From here on this run cannot tell which key the keystore has.
        first_seen().insert((self.dir.clone(), self.salt), None);
        let mut lib = read_library_header(&self.dir)?;
        lib.prev_secret_key = Some(self.secret_key.fingerprint());
        lib.secret_key = Some(new_key.fingerprint());
        write_atomic(&self.dir.join(LIBRARY_FILE), &lib.to_json_pretty())?;
        Ok(())
    }
}

/// The bytes under `dir`, folders included (0 for what cannot be read).
fn dir_size(dir: &Path) -> u64 {
    let Ok(entries) = fs::read_dir(dir) else {
        return 0;
    };
    entries
        .flatten()
        .map(|e| match e.file_type() {
            Ok(t) if t.is_dir() => dir_size(&e.path()),
            Ok(_) => e.metadata().map_or(0, |m| m.len()),
            Err(_) => 0,
        })
        .sum()
}

/// A vault on this device, seen from outside ([`Library::vault_slots`]).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VaultSlot {
    pub id: String,
    /// What it takes on this device (sealed files), in bytes.
    pub size_bytes: u64,
    pub has_password: bool,
    pub has_pin: bool,
    pub has_biometric: bool,
    /// When it will be deleted (ms since the epoch), when a deletion is set for it.
    pub delete_at_ms: Option<i64>,
    /// When its folder was made on this device (ms since the epoch), where the file
    /// system keeps that (not every Android one does). A restored vault: when it came.
    pub created_ms: Option<i64>,
}

fn created_ms(dir: &Path) -> Option<i64> {
    let t = fs::metadata(dir).ok()?.created().ok()?;
    let ms = t.duration_since(std::time::UNIX_EPOCH).ok()?.as_millis();
    i64::try_from(ms).ok()
}

/// What came of [`Library::change_secret_key_all`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyChange {
    Changed,
    /// A password given opens no vault here.
    WrongPassword,
    /// This many vaults that open by password were not given theirs.
    OthersNeeded(usize),
}

/// Cut fingerprints written before 0.1.68 (8 bytes) to the 2 bytes written now: their
/// first characters are exactly the new fingerprint. True if anything changed.
fn shorten_fingerprints(header: &mut LibraryHeader) -> bool {
    let mut changed = false;
    for f in [&mut header.secret_key, &mut header.prev_secret_key]
        .into_iter()
        .flatten()
    {
        if f.len() > cs_crypto::FINGERPRINT_HEX && f.is_char_boundary(cs_crypto::FINGERPRINT_HEX) {
            f.truncate(cs_crypto::FINGERPRINT_HEX);
            changed = true;
        }
    }
    changed
}

/// A vault found by what it unwraps with ([`Library::find_key`]).
struct Found {
    id: String,
    dir: PathBuf,
    header: VaultHeader,
    master_key: Key,
    /// Opened by its current wrap, not the one kept during a Secret Key change.
    current: bool,
}

impl Found {
    fn open(self) -> Result<OpenVault> {
        open_with(self.id, self.dir, &self.header, self.master_key)
    }
}

/// A Secret Key change under way: the new and the old key's fingerprints.
type Changing = Option<(String, String)>;

fn changing(header: &LibraryHeader) -> Changing {
    let old = header.prev_secret_key.clone()?;
    Some((header.secret_key.clone().unwrap_or_default(), old))
}

/// What each library (by its folder and salt) was going through when this run first opened it
/// ([`Library::holds_its_key`]). `None` also once this run made a change itself.
fn first_seen() -> MutexGuard<'static, BTreeMap<(PathBuf, [u8; SALT_LEN]), Changing>> {
    static SEEN: Mutex<BTreeMap<(PathBuf, [u8; SALT_LEN]), Changing>> = Mutex::new(BTreeMap::new());
    SEEN.lock().unwrap_or_else(|p| p.into_inner())
}

/// The end of a Secret Key change, opened with the new key: the old one no longer opens
/// anything here. A vault whose header does not say its current wrap is the new key's (a
/// version before that field wrote it, perhaps with a password changed half-way, under the old
/// key) keeps its old wrap, and the library the old key, until its password opens the
/// current one ([`Library::unlock`]): the old wrap may be the only way in.
fn finish_key_change(dir: &Path, header: &mut LibraryHeader, key: &SecretKey) -> Result<()> {
    let mut all = true;
    if let Ok(entries) = fs::read_dir(dir.join(VAULTS_DIR)) {
        for entry in entries.flatten() {
            if let Some(mut h) = read_header(&entry.path()) {
                if h.prev_wrapped_master_key.is_empty() {
                    continue;
                }
                if h.secret_key
                    .as_deref()
                    .is_some_and(|f| key.fingerprint_matches(f))
                {
                    h.prev_wrapped_master_key.clear();
                    h.secret_key = None;
                    write_atomic(&entry.path().join(HEADER_FILE), &h.to_json_pretty())?;
                } else {
                    all = false;
                }
            }
        }
    }
    if !all {
        return Ok(());
    }
    header.prev_secret_key = None;
    write_atomic(&dir.join(LIBRARY_FILE), &header.to_json_pretty())
}

impl OpenVault {
    pub fn has_password(&self) -> bool {
        read_header(&self.dir).is_some_and(|h| h.has_password())
    }

    /// Change the icon and colour (sealed with the Master Key like the rest of the meta).
    pub fn set_identity(&mut self, icon: &str, color: &str) -> Result<()> {
        self.write_meta(VaultMeta {
            name: self.name.clone(),
            icon: icon.to_owned(),
            color: color.to_owned(),
            top_secret: self.top_secret,
        })
    }

    /// Turn Top Secret Mode on or off for this vault (ADR 0007), sealed in its meta.
    pub fn set_top_secret(&mut self, on: bool) -> Result<()> {
        self.write_meta(VaultMeta {
            name: self.name.clone(),
            icon: self.icon.clone(),
            color: self.color.clone(),
            top_secret: on,
        })
    }

    fn write_meta(&mut self, meta: VaultMeta) -> Result<()> {
        let mut header = read_header(&self.dir).ok_or(Error::Corrupt("vault header"))?;
        header.meta = crate::hex::encode(wrap::seal(
            &self.master_key,
            &meta.to_json(),
            &aad(&self.id, "meta"),
        ));
        write_atomic(&self.dir.join(HEADER_FILE), &header.to_json_pretty())?;
        self.icon = meta.icon;
        self.color = meta.color;
        self.top_secret = meta.top_secret;
        Ok(())
    }

    /// Turn on biometric unlock for this vault and off for every other one (one per
    /// device). Returns the key the caller must put in the biometric-gated keystore.
    pub fn enable_biometric(&self) -> Result<Key> {
        if let Some(vaults) = self.dir.parent() {
            for entry in fs::read_dir(vaults)?.flatten() {
                if entry.path() != self.dir {
                    remove_if_exists(&entry.path().join(BIOMETRIC_FILE))?;
                }
            }
        }
        let key = Key::generate();
        let wrapped = wrap::wrap_key(&key, &self.master_key, &aad(&self.id, "biometric"));
        write_atomic(
            &self.dir.join(BIOMETRIC_FILE),
            crate::hex::encode(wrapped).as_bytes(),
        )?;
        Ok(key)
    }

    pub fn disable_biometric(&self) -> Result<()> {
        remove_if_exists(&self.dir.join(BIOMETRIC_FILE))
    }

    /// Delete this vault and everything in it from this device: items, its PIN and
    /// biometric copies all live in its folder. The header goes first, so a crash
    /// midway leaves a folder that no longer opens (and is cleaned up next time).
    pub fn destroy(self) -> Result<()> {
        fs::remove_file(self.dir.join(HEADER_FILE))?;
        fs::remove_dir_all(&self.dir)?;
        Ok(())
    }

    pub fn biometric_enabled(&self) -> bool {
        self.dir.join(BIOMETRIC_FILE).is_file()
    }
}

/// The test vault's password (Android test builds, owner 2026-11-01: "1 to 9"). Known
/// to everyone: that vault is for trying the app, never for real things.
pub const TEST_VAULT_PASSWORD: &str = "123456789";

/// The most `library.json` or a `header.json` may hold (they are under 2 KB): a crafted
/// one is refused before it is read into memory.
pub const MAX_HEADER_LEN: u64 = 1 << 20;

/// A header file's bytes, never more than [`MAX_HEADER_LEN`].
fn read_header_file(path: &Path) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    fs::File::open(path)?
        .take(MAX_HEADER_LEN + 1)
        .read_to_end(&mut bytes)?;
    if bytes.len() as u64 > MAX_HEADER_LEN {
        return Err(Error::Corrupt("header too long"));
    }
    Ok(bytes)
}

pub fn read_library_header(dir: &Path) -> Result<LibraryHeader> {
    let header = LibraryHeader::from_json(&read_header_file(&dir.join(LIBRARY_FILE))?)
        .map_err(|_| Error::Corrupt("library.json"))?;
    if header.format != FORMAT {
        return Err(Error::Corrupt("unsupported library format"));
    }
    Ok(header)
}

/// An id (a vault's or an item's: 32 lowercase hex) as it may go into a file name,
/// rebuilt from its number: nothing but hex digits can reach a path, whatever came from
/// a sync place, another device or Dart (and CodeQL sees the check).
pub fn id_name(id: &str) -> Option<String> {
    if id.len() != SALT_LEN * 2 {
        return None;
    }
    let n = u128::from_str_radix(id, 16).ok()?;
    let name = format!("{n:032x}");
    // "+…" parses too, and capitals format back in lowercase: only the exact form passes.
    (name == id).then_some(name)
}

/// The bucket of an item: the last two hex digits of its id, "00" to "ff". Item ids are
/// random, so each of the 256 buckets holds about 1/256 of a vault's items: the folder
/// its files are kept in, on this device (`items/<bucket>/`) and in Google Drive alike.
/// `None` for anything that is not an item id.
pub fn bucket_of(item_id: &str) -> Option<&str> {
    id_name(item_id)?;
    Some(&item_id[item_id.len() - 2..])
}

pub fn read_header(vault_dir: &Path) -> Option<VaultHeader> {
    let bytes = read_header_file(&vault_dir.join(HEADER_FILE)).ok()?;
    let header = VaultHeader::from_json(&bytes).ok()?;
    (header.format == FORMAT).then_some(header)
}

pub fn open_with(
    id: String,
    dir: PathBuf,
    header: &VaultHeader,
    master_key: Key,
) -> Result<OpenVault> {
    let meta_bytes = crate::hex::decode(&header.meta).ok_or(Error::Corrupt("vault meta"))?;
    let meta_json = wrap::open(&master_key, &meta_bytes, &aad(&id, "meta"))?;
    let meta = VaultMeta::from_json(&meta_json).map_err(|_| Error::Corrupt("vault meta"))?;
    let index = db::Index::open(&dir)?;
    let vault = OpenVault {
        id,
        name: meta.name,
        icon: meta.icon,
        color: meta.color,
        top_secret: meta.top_secret,
        dir,
        master_key,
        index,
    };
    // Files from before buckets (0.1.57 and earlier) go into theirs.
    vault.move_into_buckets()?;
    // Every vault from before the index, every restored backup, and any change the
    // index missed (the app stopped between the two writes) comes in here.
    let aside = vault.sync_index()?;
    // Content whose replacement was cut short goes back, once per run and before this run
    // can replace any: a later open may find one under way (a sync in another thread).
    if settled().insert(vault.dir.clone()) {
        for id in aside {
            let _ = vault.settle_content(&id);
        }
    }
    // Secure items whose summary an older app dropped, or sync left behind, get it back.
    // Never in the way of opening the vault: a failure leaves the old summary.
    let _ = vault.restore_summaries();
    Ok(vault)
}

/// The vaults (by folder) this run has opened and settled ([`open_with`]).
fn settled() -> MutexGuard<'static, BTreeSet<PathBuf>> {
    static SETTLED: Mutex<BTreeSet<PathBuf>> = Mutex::new(BTreeSet::new());
    SETTLED.lock().unwrap_or_else(|p| p.into_inner())
}

pub fn remove_if_exists(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(e.into()),
        _ => Ok(()),
    }
}

/// Associated data binding a sealed value to its vault and role.
pub fn aad(vault_id: &str, role: &str) -> Vec<u8> {
    format!("cozysafe/v1/vault/{vault_id}/{role}").into_bytes()
}

pub fn decode_array<const N: usize>(s: &str, what: &'static str) -> Result<[u8; N]> {
    crate::hex::decode(s)
        .and_then(|v| v.try_into().ok())
        .ok_or(Error::Corrupt(what))
}

/// Write via a temporary file and rename, so a crash never leaves a half-written header.
pub fn write_atomic(path: &Path, data: &[u8]) -> Result<()> {
    let tmp = path.with_extension("tmp");
    {
        let mut f = fs::File::create(&tmp)?;
        f.write_all(data)?;
        f.sync_all()?;
    }
    fs::rename(&tmp, path)?;
    Ok(())
}

/// The seed of a vault's identity keys (ADR 0008), from its Master Key and id.
fn identity_seed(master_key: &Key, id: &str) -> Key {
    cs_crypto::kdf::subkey(master_key, &format!("identity/v1/{id}"))
}

/// A vault about to be made (ADR 0008): its id and Master Key are chosen first, so its
/// identity, and the code that names it, are known while the password is typed (the
/// system's password manager saves the password under that code).
/// [`Library::create_vault_from_draft`] makes the vault from it. Dropped unused, nothing
/// is left anywhere: the Master Key is wiped.
pub struct VaultDraft {
    id: String,
    master_key: Key,
}

impl Default for VaultDraft {
    fn default() -> Self {
        Self {
            id: crate::hex::encode(cs_crypto::generate_salt()),
            master_key: Key::generate(),
        }
    }
}

impl VaultDraft {
    pub fn new() -> Self {
        Self::default()
    }

    /// The id the vault will have.
    pub fn id(&self) -> &str {
        &self.id
    }

    /// What [`OpenVault::identity_seed`] will give once the vault is made.
    pub fn identity_seed(&self) -> Key {
        identity_seed(&self.master_key, &self.id)
    }
}

#[cfg(test)]
pub mod tests {
    use super::*;
    use cs_crypto::SECRET_KEY_LEN;

    #[test]
    fn only_exact_lowercase_hex_ids_reach_a_path() {
        let id = "0123456789abcdef0123456789abcdef";
        assert_eq!(id_name(id).as_deref(), Some(id));
        for bad in [
            "0123456789ABCDEF0123456789abcdef",
            "+123456789abcdef0123456789abcdef",
            "../../../../../../../../etc/pass",
            "0123456789abcdef0123456789abcde",
            "",
        ] {
            assert_eq!(id_name(bad), None, "{bad}");
        }
    }

    const FAST: KdfParams = KdfParams {
        m_kib: 64,
        t: 1,
        p: 1,
    };
    /// A vault password, random each run: none is written in the code.
    fn pw_a() -> &'static str {
        static P: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        P.get_or_init(|| crate::hex::encode(cs_crypto::generate_salt()))
    }
    /// A vault password, random each run: none is written in the code.
    fn pw_b() -> &'static str {
        static P: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        P.get_or_init(|| crate::hex::encode(cs_crypto::generate_salt()))
    }

    /// A vault password, random each run: none is written in the code.
    fn pw_c() -> &'static str {
        static P: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        P.get_or_init(|| crate::hex::encode(cs_crypto::generate_salt()))
    }

    /// `n` random digits: no PIN is written in the code.
    pub fn digits(n: usize) -> String {
        let mut out = String::new();
        while out.len() < n {
            for b in cs_crypto::generate_salt() {
                if out.len() < n {
                    out.push(char::from(b'0' + b % 10));
                }
            }
        }
        out
    }

    /// Four different 6-digit PINs, a 4-digit one (allowed before 2026-10-23) and one
    /// that differs from the first in its last digit, the same for the whole run.
    pub fn pins() -> &'static [String; 6] {
        static P: std::sync::OnceLock<[String; 6]> = std::sync::OnceLock::new();
        P.get_or_init(|| loop {
            let a = digits(6);
            let last = a.as_bytes()[5] - b'0';
            let near = format!("{}{}", &a[..5], (last + 1) % 10);
            let p = [a, digits(6), digits(6), digits(6), digits(4), near];
            let distinct = (0..6).all(|i| (0..i).all(|j| p[i] != p[j]));
            if distinct {
                break p;
            }
        })
    }

    /// As when the app starts again: the vaults under `dir` are settled at their next open.
    pub fn forget_settled(dir: &Path) {
        settled().retain(|v| !v.starts_with(dir));
    }

    pub fn sk() -> SecretKey {
        SecretKey::from_bytes([7; SECRET_KEY_LEN])
    }

    fn lib(dir: &Path) -> Library {
        Library::open_or_create(dir, FAST, sk()).unwrap()
    }

    fn note(v: &OpenVault, text: &str) -> String {
        v.add_item(crate::items::NewItem {
            kind: crate::items::kind::NOTE,
            name: "n",
            mime: "text/plain",
            created_ms: 1,
            content: text.as_bytes(),
            thumbnail: None,
        })
        .unwrap()
        .id
    }

    /// ADR 0008: the identity known from the draft is the one the vault has, before and
    /// after it is locked and opened again.
    #[test]
    fn a_drafted_vault_keeps_the_drafts_identity() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        let draft = VaultDraft::new();
        let id = draft.id().to_owned();
        let seed = draft.identity_seed();
        let v = l
            .create_vault_from_draft(draft, "house", "green", pw_a(), false)
            .unwrap();
        assert_eq!(v.id, id);
        assert_eq!(v.identity_seed().as_bytes(), seed.as_bytes());
        drop(v);
        let again = l.unlock(pw_a()).unwrap().unwrap();
        assert_eq!(again.identity_seed().as_bytes(), seed.as_bytes());
        // A vault made without a draft gets an identity of its own.
        let other = l.create_vault("B", pw_b()).unwrap();
        assert_ne!(other.identity_seed().as_bytes(), seed.as_bytes());
    }

    #[test]
    fn a_vault_set_for_deletion_goes_when_its_time_comes() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        let a = l.create_vault("A", pw_a()).unwrap().id.clone();
        let b = l.create_vault("B", pw_b()).unwrap().id.clone();
        Library::schedule_delete(tmp.path(), &a, 100).unwrap();
        Library::schedule_delete(tmp.path(), &b, 100).unwrap();
        assert_eq!(Library::delete_at(tmp.path(), &a), Some(100));
        assert!(Library::purge_due(tmp.path(), 99, &|_| false)
            .unwrap()
            .is_empty());
        // Never one in use.
        assert_eq!(
            Library::purge_due(tmp.path(), 100, &|id| id == b).unwrap(),
            vec![a.clone()]
        );
        assert!(l.unlock(pw_a()).unwrap().is_none());
        Library::cancel_delete(tmp.path(), &b).unwrap();
        assert!(Library::purge_due(tmp.path(), 1_000, &|_| false)
            .unwrap()
            .is_empty());
        assert!(l.unlock(pw_b()).unwrap().is_some());
        assert_eq!(Library::delete_at(tmp.path(), &a), None);
    }

    #[test]
    fn each_vault_keeps_its_own_mode_sealed() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        let a = l.create_vault_in_mode("i", "c", pw_a(), true).unwrap();
        let b = l.create_vault_in_mode("i", "c", pw_b(), false).unwrap();
        assert!(a.top_secret && !b.top_secret);
        let header = fs::read_to_string(a.dir.join(HEADER_FILE)).unwrap();
        assert!(
            !header.contains("top_secret"),
            "the mode is sealed, not in the clear"
        );
        drop((a, b));
        let mut a = l.unlock(pw_a()).unwrap().unwrap();
        assert!(a.top_secret);
        assert!(!l.unlock(pw_b()).unwrap().unwrap().top_secret);
        a.set_identity("j", "d").unwrap();
        assert!(a.top_secret, "a new look keeps the mode");
        a.set_top_secret(false).unwrap();
        drop(a);
        let a = l.unlock(pw_a()).unwrap().unwrap();
        assert!(!a.top_secret && a.icon == "j");
    }

    #[test]
    fn the_recovery_key_changes_to_new_24_words() {
        let tmp = tempfile::tempdir().unwrap();
        let old = SecretKey::from_slice(&[9u8; 32]).unwrap();
        let new = SecretKey::generate();
        let l = Library::open_or_create(tmp.path(), FAST, old.clone()).unwrap();
        let v = l.create_vault("Két", pw_a()).unwrap();
        let id = note(&v, "giữ nguyên");
        let dk = SecretKey::generate();
        v.enable_pin(&pins()[0], &dk, FAST).unwrap();

        assert!(
            !l.change_secret_key(&v, pw_b(), &new).unwrap(),
            "wrong password"
        );
        assert!(l.change_secret_key(&v, pw_a(), &new).unwrap());
        drop(v);
        // Until the device holds the new key, the old one still opens it.
        let still = Library::open_or_create(tmp.path(), FAST, old.clone()).unwrap();
        assert!(still.unlock(pw_a()).unwrap().is_some());
        // The new key: opens, and the change finishes.
        let l = Library::open_or_create(tmp.path(), FAST, new.clone()).unwrap();
        let v = l.unlock(pw_a()).unwrap().expect("opens with the new key");
        let mut out = Vec::new();
        v.read_item(&id, &mut out).unwrap();
        assert_eq!(out, "giữ nguyên".as_bytes());
        drop(v);
        // The old key opens nothing any more; the PIN still does.
        assert!(matches!(
            Library::open_or_create(tmp.path(), FAST, old),
            Err(Error::WrongSecretKey)
        ));
        assert!(Library::unlock_pin(tmp.path(), &pins()[0], &dk)
            .unwrap()
            .is_some());
        let h = read_header(&tmp.path().join(VAULTS_DIR).join(id_of(tmp.path()))).unwrap();
        assert!(h.prev_wrapped_master_key.is_empty());
    }

    #[test]
    fn the_recovery_key_changes_for_every_vault_given_their_passwords() {
        let tmp = tempfile::tempdir().unwrap();
        let old = sk();
        let new = SecretKey::generate();
        let l = Library::open_or_create(tmp.path(), FAST, old.clone()).unwrap();
        let a = l.create_vault("A", pw_a()).unwrap();
        let b = l.create_vault("B", pw_b()).unwrap();
        let in_a = note(&a, "của A");
        let in_b = note(&b, "của B");
        drop((a, b));
        // One password is not enough while the other vault shares the key: nothing moves.
        assert_eq!(
            l.change_secret_key_all(&[pw_a()], &new).unwrap(),
            KeyChange::OthersNeeded(1)
        );
        assert!(Library::open_or_create(tmp.path(), FAST, old.clone())
            .unwrap()
            .unlock(pw_b())
            .unwrap()
            .is_some());
        let wrong: String = pw_a().chars().rev().collect();
        assert_eq!(
            l.change_secret_key_all(&[pw_a(), &wrong], &new).unwrap(),
            KeyChange::WrongPassword
        );
        // Both, in any order: both move.
        assert_eq!(
            l.change_secret_key_all(&[pw_b(), pw_a()], &new).unwrap(),
            KeyChange::Changed
        );
        let l = Library::open_or_create(tmp.path(), FAST, new.clone()).unwrap();
        for (pw, id, text) in [(pw_a(), &in_a, "của A"), (pw_b(), &in_b, "của B")] {
            let v = l.unlock(pw).unwrap().expect("opens with the new key");
            let mut out = Vec::new();
            v.read_item(id, &mut out).unwrap();
            assert_eq!(out, text.as_bytes());
        }
        assert!(matches!(
            Library::open_or_create(tmp.path(), FAST, old),
            Err(Error::WrongSecretKey)
        ));
    }

    #[test]
    fn a_forgotten_vault_is_listed_and_deleted_without_opening_it() {
        let tmp = tempfile::tempdir().unwrap();
        let l = Library::open_or_create(tmp.path(), FAST, sk()).unwrap();
        let a = l.create_vault("A", pw_a()).unwrap();
        let b = l.create_vault("B", pw_b()).unwrap();
        let (a_id, b_id) = (a.id.clone(), b.id.clone());
        drop((a, b));
        let slots = Library::vault_slots(tmp.path()).unwrap();
        assert_eq!(slots.len(), 2);
        assert!(slots
            .iter()
            .all(|s| s.has_password && !s.has_pin && s.size_bytes > 0));
        for bad in ["../x", "", &b_id.to_uppercase()] {
            assert!(Library::destroy_unopened(tmp.path(), bad).is_err());
        }
        Library::destroy_unopened(tmp.path(), &b_id).unwrap();
        let left = Library::vault_slots(tmp.path()).unwrap();
        assert_eq!(
            left.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(),
            [a_id.as_str()]
        );
        assert!(l.unlock(pw_b()).unwrap().is_none());
        assert!(l.unlock(pw_a()).unwrap().is_some());
    }

    fn id_of(dir: &Path) -> String {
        fs::read_dir(dir.join(VAULTS_DIR))
            .unwrap()
            .flatten()
            .next()
            .unwrap()
            .file_name()
            .to_string_lossy()
            .into_owned()
    }

    #[test]
    fn a_key_change_stopped_half_way_never_locks_the_vault_out() {
        let tmp = tempfile::tempdir().unwrap();
        let k0 = sk();
        let l = Library::open_or_create(tmp.path(), FAST, k0.clone()).unwrap();
        let v = l.create_vault("Két", pw_a()).unwrap();
        let lib_before = fs::read(tmp.path().join(LIBRARY_FILE)).unwrap();
        // The app stopped after the vault header, before the library header.
        let k1 = SecretKey::generate();
        assert!(l.change_secret_key(&v, pw_a(), &k1).unwrap());
        fs::write(tmp.path().join(LIBRARY_FILE), &lib_before).unwrap();
        drop(v);
        let l = Library::open_or_create(tmp.path(), FAST, k0.clone()).unwrap();
        let v = l.unlock(pw_a()).unwrap().expect("the old key still opens");
        // Trying again with another key works, and keeps the old way in until the end.
        let k2 = SecretKey::generate();
        assert!(l.change_secret_key(&v, pw_a(), &k2).unwrap());
        drop(v);
        assert!(Library::open_or_create(tmp.path(), FAST, k0)
            .unwrap()
            .unlock(pw_a())
            .unwrap()
            .is_some());
        // The lost k1 opens nothing.
        assert!(Library::open_or_create(tmp.path(), FAST, k1).is_err());
        let l = Library::open_or_create(tmp.path(), FAST, k2).unwrap();
        assert!(l.unlock(pw_a()).unwrap().is_some());
    }

    /// The app starts again: what the last run knew of its libraries is gone.
    fn start_again(dir: &Path) {
        let salt = read_library_header(dir).unwrap().salt;
        let salt = decode_array::<SALT_LEN>(&salt, "salt").unwrap();
        first_seen().remove(&(dir.to_path_buf(), salt));
    }

    fn opens(dir: &Path, key: &SecretKey, password: &str) -> bool {
        Library::open_or_create(dir, FAST, key.clone())
            .is_ok_and(|l| l.unlock(password).unwrap().is_some())
    }

    #[test]
    fn a_password_changed_after_a_key_change_that_never_arrived_is_the_only_one() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let (k0, k1) = (sk(), SecretKey::generate());
        let l = lib(dir);
        let v = l.create_vault("A", pw_a()).unwrap();
        let other = l.create_vault("B", pw_b()).unwrap();
        let change = l.change_secret_key_all(&[pw_a(), pw_b()], &k1).unwrap();
        assert_eq!(change, KeyChange::Changed);
        drop(other);
        // The app stopped before the new key was stored: the next run holds the old one.
        start_again(dir);
        let l = lib(dir);
        let header = fs::read(v.dir.join(HEADER_FILE)).unwrap();
        l.set_password(&v, pw_c()).unwrap();
        // Stopped before the vault's header: the old password still opens, and it can be
        // changed again.
        let done = fs::read(v.dir.join(HEADER_FILE)).unwrap();
        fs::write(v.dir.join(HEADER_FILE), header).unwrap();
        start_again(dir);
        assert!(opens(dir, &k0, pw_a()));
        fs::write(v.dir.join(HEADER_FILE), done).unwrap();
        // Done: only the new password, with the words the device has; the other vault
        // is as it was.
        for _ in 0..2 {
            assert!(!opens(dir, &k0, pw_a()));
            assert!(opens(dir, &k0, pw_c()));
            assert!(opens(dir, &k0, pw_b()));
            start_again(dir);
        }
        // A key change afterwards works for both.
        let k2 = SecretKey::generate();
        let change = lib(dir).change_secret_key_all(&[pw_c(), pw_b()], &k2);
        assert_eq!(change.unwrap(), KeyChange::Changed);
        assert!(opens(dir, &k2, pw_c()) && opens(dir, &k2, pw_b()));
        assert!(!opens(dir, &k0, pw_c()));
    }

    #[test]
    fn a_password_is_not_changed_while_the_new_key_may_be_stored_already() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let (k0, k1) = (sk(), SecretKey::generate());
        let l = lib(dir);
        let v = l.create_vault("A", pw_a()).unwrap();
        assert!(l.change_secret_key(&v, pw_a(), &k1).unwrap());
        // Stored or not, this run has not heard: nothing is wrapped with the old key.
        for l in [&l, &lib(dir)] {
            assert!(matches!(
                l.set_password(&v, pw_b()),
                Err(Error::KeyChangePending)
            ));
            // Nor does another change drop the wrap of the words it may have by now.
            assert!(matches!(
                l.change_secret_key(&v, pw_a(), &SecretKey::generate()),
                Err(Error::KeyChangePending)
            ));
        }
        // The same change tried again is fine.
        assert!(l.change_secret_key(&v, pw_a(), &k1).unwrap());
        assert!(opens(dir, &k0, pw_a()));
        // It was stored: the next run opens with it, and the password changes then.
        start_again(dir);
        assert!(opens(dir, &k1, pw_a()));
        Library::open_or_create(dir, FAST, k1.clone())
            .unwrap()
            .set_password(&v, pw_b())
            .unwrap();
        assert!(opens(dir, &k1, pw_b()) && !opens(dir, &k1, pw_a()));
        // The old key's library object, kept too long, changes nothing.
        assert!(matches!(
            l.set_password(&v, pw_c()),
            Err(Error::WrongSecretKey)
        ));
    }

    #[test]
    fn a_password_changed_after_a_key_change_cut_short_is_the_only_one() {
        // Stopped between the vault's header and the library's: the old wrap is kept
        // beside one no key opens.
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let l = lib(dir);
        let v = l.create_vault("A", pw_a()).unwrap();
        let before = fs::read(dir.join(LIBRARY_FILE)).unwrap();
        assert!(l
            .change_secret_key(&v, pw_a(), &SecretKey::generate())
            .unwrap());
        fs::write(dir.join(LIBRARY_FILE), before).unwrap();
        lib(dir).set_password(&v, pw_b()).unwrap();
        assert!(opens(dir, &sk(), pw_b()) && !opens(dir, &sk(), pw_a()));
    }

    #[test]
    fn the_end_of_a_key_change_keeps_a_wrap_it_cannot_vouch_for() {
        // What a version before the header named its key left behind.
        let unnamed = |v: &OpenVault| {
            let mut h = read_header(&v.dir).unwrap();
            h.secret_key = None;
            fs::write(v.dir.join(HEADER_FILE), h.to_json_pretty()).unwrap();
        };
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let (k0, k1) = (sk(), SecretKey::generate());
        let l = lib(dir);
        let v = l.create_vault("A", pw_a()).unwrap();
        assert!(l.change_secret_key(&v, pw_a(), &k1).unwrap());
        unnamed(&v);
        // A good change: the old wrap goes once the new key and the password opened it.
        let half = fs::read(v.dir.join(HEADER_FILE)).unwrap();
        let half_lib = fs::read(dir.join(LIBRARY_FILE)).unwrap();
        start_again(dir);
        let new = Library::open_or_create(dir, FAST, k1.clone()).unwrap();
        assert_eq!(fs::read(v.dir.join(HEADER_FILE)).unwrap(), half);
        assert!(new.unlock(pw_a()).unwrap().is_some());
        assert!(read_header(&v.dir)
            .unwrap()
            .prev_wrapped_master_key
            .is_empty());
        assert!(!opens(dir, &k0, pw_a()));
        // One whose password that version then changed under the old key: the new key
        // opens nothing, the old words still do.
        fs::write(dir.join(LIBRARY_FILE), half_lib).unwrap();
        let mut h = VaultHeader::from_json(&half).unwrap();
        let root = kdf::derive_root(pw_b().as_bytes(), &k0, &l.salt, FAST).unwrap();
        let kek = kdf::vault_kek(&root, &decode_array(&h.salt, "salt").unwrap());
        h.wrapped_master_key = crate::hex::encode(wrap::wrap_key(
            &kek,
            &v.master_key,
            &aad(&v.id, "master-key"),
        ));
        fs::write(v.dir.join(HEADER_FILE), h.to_json_pretty()).unwrap();
        start_again(dir);
        assert!(!opens(dir, &k1, pw_b()));
        start_again(dir);
        assert!(opens(dir, &k0, pw_b()));
        // And the old password went with that unlock.
        assert!(!opens(dir, &k0, pw_a()));
    }

    #[test]
    fn an_empty_library_can_start_again_with_a_new_key() {
        let tmp = tempfile::tempdir().unwrap();
        let old = SecretKey::from_slice(&[9u8; 32]).unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, old.clone())
            .unwrap()
            .create_vault("Cũ", pw_a())
            .unwrap();
        // Not while a vault is there.
        assert!(!Library::reset_if_empty(tmp.path()).unwrap());
        assert!(matches!(
            Library::open_or_create(tmp.path(), FAST, sk()),
            Err(Error::WrongSecretKey)
        ));
        v.destroy().unwrap();
        assert!(Library::reset_if_empty(tmp.path()).unwrap());
        let fresh = lib(tmp.path()).create_vault("Mới", pw_b()).unwrap();
        assert_eq!(
            lib(tmp.path()).unlock(pw_b()).unwrap().unwrap().id,
            fresh.id
        );
    }

    #[test]
    fn create_with_password_keeps_the_look() {
        let tmp = tempfile::tempdir().unwrap();
        let l = Library::open_or_create(tmp.path(), FAST, sk()).unwrap();
        let v = l
            .create_vault_with_password("lock", "teal", pw_c())
            .unwrap();
        assert_eq!((v.icon.as_str(), v.color.as_str()), ("lock", "teal"));
        assert!(v.has_password());
        let back = l.unlock(pw_c()).unwrap().unwrap();
        assert_eq!(
            (back.id, back.icon, back.color, back.name),
            (v.id.clone(), "lock".into(), "teal".into(), String::new())
        );
        assert!(matches!(
            l.create_vault_with_password("star", "red", pw_c()),
            Err(Error::PasswordInUse)
        ));
    }

    #[test]
    fn create_then_unlock() {
        let tmp = tempfile::tempdir().unwrap();
        assert!(!Library::has_vaults(tmp.path()));
        let v = lib(tmp.path()).create_vault("Cá nhân", pw_a()).unwrap();
        assert!(Library::has_vaults(tmp.path()));

        // A fresh Library instance, as after an app restart.
        let opened = lib(tmp.path())
            .unlock(pw_a())
            .unwrap()
            .expect("vault opens");
        assert_eq!(opened.id, v.id);
        assert_eq!(opened.name, "Cá nhân");
        assert!(lib(tmp.path()).unlock(pw_b()).unwrap().is_none());
    }

    #[test]
    fn password_picks_the_vault() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        let a = l.create_vault("A", pw_a()).unwrap();
        let b = l.create_vault("B", pw_b()).unwrap();
        assert_eq!(l.unlock(pw_a()).unwrap().unwrap().id, a.id);
        assert_eq!(l.unlock(pw_b()).unwrap().unwrap().id, b.id);
    }

    #[test]
    fn biometric_copy_opens_only_its_vault_and_moves_on_enable() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        let a = l.create_vault("A", pw_a()).unwrap();
        let b = l.create_vault("B", pw_b()).unwrap();
        assert!(!Library::has_biometric(tmp.path()));

        let ka = a.enable_biometric().unwrap();
        assert!(Library::has_biometric(tmp.path()));
        let opened = Library::unlock_biometric(tmp.path(), &ka).unwrap().unwrap();
        assert_eq!(
            (opened.id.as_str(), opened.name.as_str()),
            (a.id.as_str(), "A")
        );
        assert!(Library::unlock_biometric(tmp.path(), &Key::generate())
            .unwrap()
            .is_none());

        // Enabling on B turns A off: A's key no longer opens anything.
        let kb = b.enable_biometric().unwrap();
        assert!(!a.biometric_enabled());
        assert!(Library::unlock_biometric(tmp.path(), &ka)
            .unwrap()
            .is_none());
        assert_eq!(
            Library::unlock_biometric(tmp.path(), &kb)
                .unwrap()
                .unwrap()
                .id,
            b.id
        );

        Library::forget_biometric(tmp.path()).unwrap();
        assert!(!Library::has_biometric(tmp.path()));
        let kb = b.enable_biometric().unwrap();
        b.disable_biometric().unwrap();
        assert!(!Library::has_biometric(tmp.path()));
        assert!(Library::unlock_biometric(tmp.path(), &kb)
            .unwrap()
            .is_none());
    }

    #[test]
    fn opens_with_says_whether_a_password_opens_a_vault_without_opening_it() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        assert!(!l.opens_with(pw_a()).unwrap());
        l.create_vault("A", pw_a()).unwrap();
        assert!(l.opens_with(pw_a()).unwrap());
        assert!(!l.opens_with(pw_c()).unwrap());
    }

    #[test]
    fn same_password_twice_is_refused() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        l.create_vault("A", pw_a()).unwrap();
        assert!(matches!(
            l.create_vault("B", pw_a()),
            Err(Error::PasswordInUse)
        ));
    }

    #[test]
    fn short_password_and_empty_name_are_refused() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        assert!(matches!(
            l.create_vault("A", &pw_a()[..crate::passwords::MIN_PASSWORD_LEN - 1]),
            Err(Error::WeakPassword)
        ));
        assert!(matches!(
            l.create_vault("  ", pw_a()),
            Err(Error::EmptyName)
        ));
        assert!(!Library::has_vaults(tmp.path()));
    }

    #[test]
    fn only_the_test_vault_opens_with_its_fixed_weak_password() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        // The rules hold for every other way of making a vault.
        assert!(matches!(
            l.create_vault_with_password("home", "green", TEST_VAULT_PASSWORD),
            Err(Error::WeakPassword)
        ));
        let v = l.create_test_vault("bolt", "orange").unwrap();
        assert!(!v.top_secret);
        let id = v.id.clone();
        drop(v);
        assert_eq!(
            l.unlock(TEST_VAULT_PASSWORD).unwrap().map(|v| v.id),
            Some(id)
        );
    }

    #[test]
    fn nothing_on_disk_names_the_vault() {
        let tmp = tempfile::tempdir().unwrap();
        let v = lib(tmp.path())
            .create_vault("Hồ sơ thuế bí mật", pw_a())
            .unwrap();
        let header =
            fs::read_to_string(tmp.path().join(VAULTS_DIR).join(&v.id).join(HEADER_FILE)).unwrap();
        assert!(!header.contains("thuế") && !header.contains("Hồ sơ"));
    }

    #[test]
    fn another_secret_key_is_refused_up_front() {
        let tmp = tempfile::tempdir().unwrap();
        lib(tmp.path()).create_vault("A", pw_a()).unwrap();
        let other = SecretKey::generate();
        assert!(!Library::secret_key_fits(tmp.path(), &other));
        assert!(Library::secret_key_fits(tmp.path(), &sk()));
        assert!(matches!(
            Library::open_or_create(tmp.path(), FAST, other),
            Err(Error::WrongSecretKey)
        ));
    }

    #[test]
    fn a_library_without_a_fingerprint_records_it_on_open() {
        let tmp = tempfile::tempdir().unwrap();
        lib(tmp.path()).create_vault("A", pw_a()).unwrap();
        let mut h = read_library_header(tmp.path()).unwrap();
        h.secret_key = None;
        fs::write(tmp.path().join(LIBRARY_FILE), h.to_json_pretty()).unwrap();
        // Opening records the fingerprint; the vault still opens.
        assert!(Library::open_or_create(tmp.path(), FAST, sk())
            .unwrap()
            .unlock(pw_a())
            .unwrap()
            .is_some());
        assert!(!Library::secret_key_fits(
            tmp.path(),
            &SecretKey::generate()
        ));
    }

    #[test]
    fn damaged_header_does_not_block_other_vaults() {
        let tmp = tempfile::tempdir().unwrap();
        let l = lib(tmp.path());
        let a = l.create_vault("A", pw_a()).unwrap();
        l.create_vault("B", pw_b()).unwrap();
        fs::write(
            tmp.path().join(VAULTS_DIR).join(&a.id).join(HEADER_FILE),
            b"{not json",
        )
        .unwrap();
        assert!(l.unlock(pw_a()).unwrap().is_none());
        assert!(l.unlock(pw_b()).unwrap().is_some());
    }

    #[test]
    fn scores() {
        use crate::passwords::{strength, MIN_PASSWORD_SCORE};
        assert!(strength(pw_a()) >= MIN_PASSWORD_SCORE);
        assert!(strength(pw_b()) >= MIN_PASSWORD_SCORE);
    }

    #[test]
    fn destroy_removes_the_vault() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = Library::open_or_create(tmp.path(), FAST, sk()).unwrap();
        let a = lib.create_vault("A", pw_a()).unwrap();
        lib.create_vault("B", pw_b()).unwrap();
        a.destroy().unwrap();
        assert!(lib.unlock(pw_a()).unwrap().is_none());
        assert!(lib.unlock(pw_b()).unwrap().is_some());
    }

    #[test]
    fn a_library_with_a_lowered_argon2_cost_does_not_open() {
        let tmp = tempfile::tempdir().unwrap();
        lib(tmp.path()).create_vault("A", pw_a()).unwrap();
        let mut h = read_library_header(tmp.path()).unwrap();
        h.kdf.m_kib = KdfParams::ACCEPTED_FLOOR.m_kib / 2;
        fs::write(tmp.path().join(LIBRARY_FILE), h.to_json_pretty()).unwrap();
        assert!(matches!(
            Library::open_or_create(tmp.path(), FAST, sk()),
            Err(Error::Crypto(cs_crypto::Error::KdfTooWeak))
        ));
    }

    #[test]
    fn fingerprints_are_short_and_old_long_ones_still_open() {
        let tmp = tempfile::tempdir().unwrap();
        let v = lib(tmp.path()).create_vault("A", pw_a()).unwrap();
        let id = v.id.clone();
        drop(v);
        let header = read_library_header(tmp.path()).unwrap();
        assert_eq!(
            header.secret_key.as_deref(),
            Some(sk().fingerprint().as_str())
        );
        assert_eq!(sk().fingerprint().len(), cs_crypto::FINGERPRINT_HEX);

        // A library from 0.1.67: the same fingerprint, 16 hex long.
        let path = tmp.path().join(LIBRARY_FILE);
        let mut v: serde_json::Value = serde_json::from_slice(&fs::read(&path).unwrap()).unwrap();
        v["secret_key"] = serde_json::json!(format!("{}a1b2c3d4e5f6", sk().fingerprint()));
        fs::write(&path, serde_json::to_vec(&v).unwrap()).unwrap();
        assert!(Library::secret_key_fits(tmp.path(), &sk()));
        let opened = lib(tmp.path()).unlock(pw_a()).unwrap().unwrap();
        assert_eq!(opened.id, id);
        // Opening cut it to the 4 characters written now.
        let header = read_library_header(tmp.path()).unwrap();
        assert_eq!(
            header.secret_key.as_deref(),
            Some(sk().fingerprint().as_str())
        );
    }

    #[test]
    fn a_wrong_key_whose_fingerprint_matches_by_chance_still_opens_nothing() {
        let tmp = tempfile::tempdir().unwrap();
        lib(tmp.path()).create_vault("A", pw_a()).unwrap();
        // Find another key with the same 16 bits (about 65536 tries, no Argon2 involved).
        let other = (0u32..)
            .map(|i| {
                let mut b = [0u8; SECRET_KEY_LEN];
                b[..4].copy_from_slice(&i.to_be_bytes());
                b[31] = 1;
                SecretKey::from_bytes(b)
            })
            .find(|k| k.fingerprint() == sk().fingerprint())
            .unwrap();
        assert!(Library::secret_key_fits(tmp.path(), &other));
        let l = Library::open_or_create(tmp.path(), FAST, other).unwrap();
        assert!(l.unlock(pw_a()).unwrap().is_none(), "the unwrap decides");
    }
}
