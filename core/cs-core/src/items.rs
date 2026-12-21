//! Items inside an open vault: photos, videos, notes, recordings, files and tags.
//!
//! ```text
//! items/<bucket>/<item>.meta   ItemRecord sealed with the Master Key (kind, name, size,
//!                              wrapped DEK)
//! items/<bucket>/<item>.data   content, STREAM-encrypted with the item's own random key
//! items/<bucket>/<item>.thumb  optional small preview, sealed with the same DEK
//! ```
//!
//! `<bucket>` is the last two hex digits of the item's id ([`crate::vault::bucket_of`]), so no
//! folder holds more than about 1/256 of the items. Versions up to 0.1.57 kept every
//! file flat in `items/`; opening the vault moves them (`move_into_buckets`), and until
//! that is done a file is read from either place.
//!
//! Every blob's associated data names the vault, the item and the blob's role, so
//! nothing can be swapped between items or vaults. The `.meta` file is written last:
//! an item exists only once its content is fully on disk.
//!
//! The vault index (`vault.db`, see [`crate::db`]) holds a copy of every `.meta` record
//! and is what lists and lookups read. An item exists while its `.meta` file does:
//! records are written to the file first and the index second, deleted from the file
//! first, and [`OpenVault::sync_index`] brings the index back in line on every unlock.

use std::fs;
use std::io::{Read, Write};
use std::path::PathBuf;

use cs_crypto::{stream, wrap, Key};
use zeroize::Zeroizing;

use crate::format::Summary;
use crate::vault::{write_atomic, OpenVault};
use crate::{Error, Result};

const ITEMS_DIR: &str = "items";
/// The files of an item, by extension.
pub const ITEM_EXTS: [&str; 3] = ["meta", "data", "thumb"];
const CONTENT_EXTS: [&str; 2] = ["data", "thumb"];
/// Index meta: the files of versions up to 0.1.57 are in their buckets.
pub const BUCKETS_DONE: &str = "items-in-buckets";

/// What Dart sees about an item. No key material. Names follow docs/naming.md.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ItemMeta {
    pub id: String,
    /// One of [`kind`]: photo, video, note, audio, file, tag, login, otp, codes.
    pub kind: String,
    pub name: String,
    pub mime: String,
    pub created_ms: i64,
    /// Size of the content in bytes (the encrypted file is a little larger).
    pub size_bytes: u64,
    /// When it was moved to Recently deleted; `None` for items in the vault.
    pub deleted_ms: Option<i64>,
    /// Length of a video or a recording, when known.
    pub duration_ms: Option<i64>,
    /// The tags (ids of items of kind `tag`) this item carries; empty for tags.
    pub tag_ids: Vec<String>,
    /// Marked as a favourite: shown first, and in Favourites on the home page.
    pub is_favorite: bool,
    /// Last change to the item (its content, name, tags…); its creation time for items
    /// not changed since the index came (0.1.31).
    pub modified_ms: i64,
    /// Secure items: the account and the web sites' host names (never a secret);
    /// empty for every other kind.
    pub account: String,
    pub hosts: Vec<String>,
    /// A login's passkeys, without their keys; empty for every other kind.
    pub passkeys: Vec<crate::format::PasskeyRef>,
    /// A one-time code item, or a login with a one-time code.
    pub has_otp: bool,
}

/// The item kinds. Use these, never the string literals.
pub mod kind {
    pub const PHOTO: &str = "photo";
    pub const VIDEO: &str = "video";
    pub const NOTE: &str = "note";
    pub const AUDIO: &str = "audio";
    pub const FILE: &str = "file";
    /// A tag ("group" in the app): an item with a name and no content, so it is
    /// encrypted, backed up and restored like everything else.
    pub const TAG: &str = "tag";
    /// Secure items (docs/adr/0009-secure-items.md): a JSON document as content, and a
    /// summary in the record ([`crate::entries`]).
    pub const LOGIN: &str = "login";
    /// A one-time code (TOTP) on its own; a login can carry one too.
    pub const OTP: &str = "otp";
    /// A service's recovery codes.
    pub const CODES: &str = "codes";
    /// The secure item kinds.
    pub const ENTRIES: [&str; 3] = [LOGIN, OTP, CODES];
    /// Every kind this version writes; anything else came from a newer version.
    pub const KNOWN: [&str; 9] = [PHOTO, VIDEO, NOTE, AUDIO, FILE, TAG, LOGIN, OTP, CODES];

    pub fn is_known(kind: &str) -> bool {
        KNOWN.contains(&kind)
    }

    pub fn is_entry(kind: &str) -> bool {
        ENTRIES.contains(&kind)
    }
    /// Format 1 only: folders, read back as tags (see `ItemRecord`).
    pub const LEGACY_FOLDER: &str = "folder";
}

/// How long Recently deleted keeps an item.
pub const TRASH_DAYS: i64 = 30;
const DAY_MS: i64 = 24 * 60 * 60 * 1000;

/// Current layout of `ItemRecord`.
pub(crate) const RECORD_FORMAT: u32 = 2;

pub use crate::format::ItemRecord;

/// What the vault does with an [`ItemRecord`] beyond reading and writing it.
pub trait RecordExt {
    fn upgraded(self) -> Self;
}

impl RecordExt for ItemRecord {
    /// Bring a format-1 record up to date in memory.
    fn upgraded(mut self) -> Self {
        if self.kind == kind::LEGACY_FOLDER {
            self.kind = kind::TAG.to_owned();
        } else if let Some(f) = self.legacy_folder_id.take() {
            if !self.tag_ids.contains(&f) {
                self.tag_ids.push(f);
            }
        }
        if self.kind == kind::TAG {
            self.tag_ids.clear();
        }
        self.legacy_folder_id = None;
        self.format = RECORD_FORMAT;
        self
    }
}

/// Milliseconds spent in each step of adding an item: reading and encrypting the
/// content, making it durable on disk, sealing the thumbnail, writing the record and
/// the index row.
#[derive(Clone, Copy, Debug, Default)]
pub struct AddTimings {
    pub encrypt_ms: u32,
    pub sync_ms: u32,
    pub thumbnail_ms: u32,
    pub record_ms: u32,
}

/// Content to store as a new item.
pub struct NewItem<'a, R: Read> {
    pub kind: &'a str,
    pub name: &'a str,
    pub mime: &'a str,
    pub created_ms: i64,
    pub content: R,
    pub thumbnail: Option<&'a [u8]>,
}

impl OpenVault {
    pub fn items_dir(&self) -> PathBuf {
        self.dir.join(ITEMS_DIR)
    }

    pub fn item_aad(&self, item: &str, role: &str) -> Vec<u8> {
        crate::vault::aad(&self.id, &format!("item/{item}/{role}"))
    }

    /// Where the item's file is written: in its bucket.
    pub fn path(&self, item: &str, ext: &str) -> Result<PathBuf> {
        // Item IDs come back from Dart: accept only our own format (no path tricks).
        let name = crate::vault::id_name(item).ok_or(Error::NoSuchItem)?;
        let bucket = crate::vault::bucket_of(&name).ok_or(Error::NoSuchItem)?;
        Ok(self.items_dir().join(bucket).join(format!("{name}.{ext}")))
    }

    /// [`Self::path`], with its bucket made.
    pub fn new_path(&self, item: &str, ext: &str) -> Result<PathBuf> {
        let path = self.path(item, ext)?;
        if let Some(dir) = path.parent() {
            fs::create_dir_all(dir)?;
        }
        Ok(path)
    }

    /// Where versions up to 0.1.57 kept it: flat in `items/`.
    pub fn flat_path(&self, item: &str, ext: &str) -> Result<PathBuf> {
        let name = crate::vault::id_name(item).ok_or(Error::NoSuchItem)?;
        Ok(self.items_dir().join(format!("{name}.{ext}")))
    }

    /// Where the item's file is read: its bucket, or flat in `items/` while the move into
    /// buckets is not finished (it stopped half-way).
    pub fn read_path(&self, item: &str, ext: &str) -> Result<PathBuf> {
        let path = self.path(item, ext)?;
        if !path.exists() {
            let flat = self.flat_path(item, ext)?;
            if flat.exists() {
                return Ok(flat);
            }
        }
        Ok(path)
    }

    /// Move the item files of versions up to 0.1.57 (flat in `items/`) into their
    /// buckets: one rename each, so a file is always in one place or the other and a
    /// move cut short goes on at the next open. A file already in its bucket is the
    /// newer one (written since): the flat copy goes. Done once, then remembered.
    pub fn move_into_buckets(&self) -> Result<()> {
        if self.index.meta_get(BUCKETS_DONE)?.as_deref() == Some("1") {
            return Ok(());
        }
        let mut flat = Vec::new();
        match fs::read_dir(self.items_dir()) {
            Ok(dir) => {
                for entry in dir {
                    let entry = entry?;
                    if !entry.file_type()?.is_file() {
                        continue;
                    }
                    let name = entry.file_name().to_string_lossy().into_owned();
                    if let Some((item, ext)) = name.split_once('.') {
                        if ITEM_EXTS.contains(&ext) && crate::vault::bucket_of(item).is_some() {
                            flat.push((item.to_owned(), ext.to_owned()));
                        }
                    }
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
        // Content before records: an item whose record has moved has its content too.
        flat.sort_by(|a, b| (a.1 == "meta", &a.0).cmp(&(b.1 == "meta", &b.0)));
        for (item, ext) in flat {
            let (from, to) = (self.flat_path(&item, &ext)?, self.new_path(&item, &ext)?);
            if to.exists() {
                crate::vault::remove_if_exists(&from)?;
            } else {
                fs::rename(&from, &to)?;
            }
        }
        self.index.meta_set(BUCKETS_DONE, "1")
    }

    /// Encrypt and store a new item; returns its metadata.
    pub fn add_item<R: Read>(&self, new: NewItem<'_, R>) -> Result<ItemMeta> {
        self.add_item_timed(new).map(|(m, _)| m)
    }

    /// [`Self::add_item`], and how long each step took (for the app's Debug page).
    pub fn add_item_timed<R: Read>(&self, new: NewItem<'_, R>) -> Result<(ItemMeta, AddTimings)> {
        self.add_item_with(new, None)
    }

    /// A new secure item (login, one-time code, recovery codes): `content` is its JSON
    /// document ([`crate::entries`]), refused unless it is one.
    pub fn add_entry(
        &self,
        kind: &str,
        name: &str,
        content: &[u8],
        created_ms: i64,
    ) -> Result<ItemMeta> {
        if !kind::is_entry(kind) {
            return Err(Error::BadEntry);
        }
        let summary = crate::entries::summary_of(kind, content)?;
        let new = NewItem {
            kind,
            name,
            mime: &entry_mime(kind),
            created_ms,
            content,
            thumbnail: None,
        };
        self.add_item_with(new, Some(summary)).map(|(m, _)| m)
    }

    /// Save an edited secure item: its new name and JSON document.
    pub fn replace_entry(&self, id: &str, name: &str, content: &[u8]) -> Result<ItemMeta> {
        let kind = self.record(id)?.kind;
        if !kind::is_entry(&kind) {
            return Err(Error::BadEntry);
        }
        let summary = crate::entries::summary_of(&kind, content)?;
        self.replace_with(id, name, content, Some(summary))
    }

    /// Read again the summary of secure items whose record lost it (an older app, which
    /// does not know the field, rewrote the record) or whose content changed without it
    /// (sync took the other side's content; a version was restored). Run on every unlock
    /// and after a sync; reads only records unless one needs it. The record is written
    /// as it is, no new revision: every device does the same from the same content.
    pub fn restore_summaries(&self) -> Result<usize> {
        let mut fixed = 0;
        let mut rows = self.index.rows(false)?;
        rows.extend(self.index.rows(true)?);
        for row in rows {
            let id = row.id;
            let Ok(mut record) = self.open_record(&id, &row.sealed_record) else {
                continue;
            };
            // A login's summary without `passkeys` was rewritten by an older app.
            let current = record.summary.as_ref().is_some_and(|s| {
                s.of == record.data_hash && (record.kind != kind::LOGIN || s.passkeys.is_some())
            });
            if !kind::is_entry(&record.kind) || current {
                continue;
            }
            let mut content = zeroize::Zeroizing::new(Vec::new());
            if self.read_item(&id, &mut *content).is_err() {
                continue;
            }
            // Content that is not an entry document still gets one, empty, so it is not
            // read again on every unlock.
            let summary = crate::entries::summary_of(&record.kind, &content).unwrap_or_default();
            record.summary = Some(Summary {
                of: record.data_hash.clone(),
                ..summary
            });
            self.store_record(&id, &record)?;
            fixed += 1;
        }
        Ok(fixed)
    }

    fn add_item_with<R: Read>(
        &self,
        new: NewItem<'_, R>,
        summary: Option<crate::format::Summary>,
    ) -> Result<(ItemMeta, AddTimings)> {
        let mut t = AddTimings::default();
        let mut clock = std::time::Instant::now();
        let mut lap = |slot: &mut u32| {
            *slot = clock.elapsed().as_millis() as u32;
            clock = std::time::Instant::now();
        };
        let id = crate::hex::encode(cs_crypto::generate_salt());
        let dek = Key::generate();

        let data_path = self.new_path(&id, "data")?;
        let tmp = data_path.with_extension("data.tmp");
        let (size_bytes, data_hash) = {
            let mut f = Hashing::new(fs::File::create(&tmp)?);
            let n = stream::encrypt(&dek, &self.item_aad(&id, "data"), new.content, &mut f)?;
            lap(&mut t.encrypt_ms);
            f.inner.sync_all()?;
            (n, f.hex())
        };
        fs::rename(&tmp, &data_path)?;
        lap(&mut t.sync_ms);

        let mut thumb_hash = String::new();
        if let Some(thumbnail) = new.thumbnail {
            let sealed = wrap::seal(&dek, thumbnail, &self.item_aad(&id, "thumb"));
            write_atomic(&self.new_path(&id, "thumb")?, &sealed)?;
            thumb_hash = sha256_hex(&sealed);
        }
        lap(&mut t.thumbnail_ms);

        let summary = summary.map(|s| Summary {
            of: data_hash.clone(),
            ..s
        });
        let record = ItemRecord {
            format: RECORD_FORMAT,
            kind: new.kind.to_owned(),
            name: new.name.to_owned(),
            mime: new.mime.to_owned(),
            created_ms: new.created_ms,
            size_bytes,
            has_thumbnail: new.thumbnail.is_some(),
            deleted_ms: None,
            duration_ms: None,
            tag_ids: Vec::new(),
            is_favorite: false,
            modified_ms: None,
            rev: String::new(),
            base_rev: None,
            hlc: 0,
            device: String::new(),
            data_rev: String::new(),
            data_hash,

            thumb_hash,
            summary,
            legacy_folder_id: None,
            extra: Vec::new(),
            wrapped_dek: crate::hex::encode(wrap::wrap_key(
                &self.master_key,
                &dek,
                &self.item_aad(&id, "dek"),
            )),
        };
        let record = self.write_record(&id, &record)?;
        lap(&mut t.record_ms);
        Ok((meta(id, record), t))
    }

    /// Replace an item's content and name (editing a note). Same item, same key; the
    /// new content is encrypted with a fresh nonce prefix and swapped in atomically.
    /// Secure items go through [`Self::replace_entry`], which keeps their summary right.
    pub fn replace_item<R: Read>(&self, id: &str, name: &str, content: R) -> Result<ItemMeta> {
        if kind::is_entry(&self.record(id)?.kind) {
            return Err(Error::BadEntry);
        }
        self.replace_with(id, name, content, None)
    }

    fn replace_with<R: Read>(
        &self,
        id: &str,
        name: &str,
        content: R,
        summary: Option<crate::format::Summary>,
    ) -> Result<ItemMeta> {
        let (mut record, dek) = self.record_and_key(id)?;
        let data_path = self.new_path(id, "data")?;
        let tmp = data_path.with_extension("data.tmp");
        let (size_bytes, data_hash) = {
            let mut f = Hashing::new(fs::File::create(&tmp)?);
            let n = stream::encrypt(&dek, &self.item_aad(id, "data"), content, &mut f)?;
            f.inner.sync_all()?;
            (n, f.hex())
        };
        self.keep_content(id)?;
        fs::rename(&tmp, &data_path)?;
        record.size_bytes = size_bytes;
        if let Some(s) = summary {
            record.summary = Some(Summary {
                of: data_hash.clone(),
                ..s
            });
        }
        record.data_hash = data_hash;
        record.name = name.to_owned();
        record.data_rev.clear(); // new content: this revision carries it
        let record = self.write_record(id, &record)?;
        Ok(meta(id.to_owned(), record))
    }

    /// Seal `record` into the item's `.meta` file, then into the index. Returns the
    /// record as stored (with its modification time). A new item's record is created
    /// unchanged: `modified_ms` stays empty until its first change.
    pub fn write_record(&self, id: &str, record: &ItemRecord) -> Result<ItemRecord> {
        let mut record = record.clone();
        if self.index.sealed_record(id)?.is_some() || self.read_path(id, "meta")?.exists() {
            record.modified_ms = Some(now_ms());
        }
        self.stamp(&mut record)?;
        self.store_record(id, &record)?;
        Ok(record)
    }

    /// A new revision of `record`, made here now. An empty `data_rev` means the content
    /// changed in this revision.
    pub fn stamp(&self, record: &mut ItemRecord) -> Result<()> {
        let rev = crate::hex::encode(cs_crypto::generate_salt());
        record.base_rev = (!record.rev.is_empty()).then(|| std::mem::take(&mut record.rev));
        record.hlc = crate::clock::next_hlc(&self.index, record.hlc)?;
        record.device = crate::clock::device_id(&self.index)?;
        if record.data_rev.is_empty() {
            record.data_rev = rev.clone();
        }
        record.rev = rev;
        Ok(())
    }

    /// Seal `record` as it is into `.meta` and the index (no new revision). The record
    /// it replaces goes into the version history ([`crate::history`]).
    pub fn store_record(&self, id: &str, record: &ItemRecord) -> Result<Vec<u8>> {
        let old = self.index.sealed_record(id)?;
        let json = record.to_json();
        let sealed = wrap::seal(&self.master_key, &json, &self.item_aad(id, "meta"));
        write_atomic(&self.new_path(id, "meta")?, &sealed)?;
        self.index.upsert(id, &columns(record), &sealed)?;
        // The record and its content agree again: what was set aside can go.
        for ext in CONTENT_EXTS {
            let _ = crate::vault::remove_if_exists(&self.aside_path(id, ext)?);
        }
        if let Some(old_sealed) = old {
            if let Ok(old_record) = self.open_record(id, &old_sealed) {
                self.keep_record(id, &old_record, &old_sealed, record)?;
            }
        }
        Ok(sealed)
    }

    /// The sealed `.meta` bytes of an item, as stored.
    pub fn sealed_record(&self, id: &str) -> Result<Option<Vec<u8>>> {
        self.path(id, "meta")?;
        self.index.sealed_record(id)
    }

    /// Bring the index in line with the `.meta` files: add what it misses (vaults from
    /// before the index, restored backups, an app stopped between the two writes) and
    /// drop what no longer exists. Reads only file names unless something is missing.
    /// Returns the items with content set aside ([`Self::settle_content`]).
    pub fn sync_index(&self) -> Result<Vec<String>> {
        let mut on_disk = std::collections::HashSet::new();
        let mut aside = Vec::new();
        // The buckets, and flat in `items/` (a move into buckets cut short).
        let mut dirs = vec![self.items_dir()];
        while let Some(at) = dirs.pop() {
            let top = at == self.items_dir();
            match fs::read_dir(&at) {
                Ok(dir) => {
                    for entry in dir {
                        let entry = entry?;
                        let name = entry.file_name().to_string_lossy().into_owned();
                        if top && is_bucket(&name) && entry.file_type()?.is_dir() {
                            dirs.push(entry.path());
                        } else if let Some((id, _)) = name
                            .strip_suffix(".old")
                            .and_then(|rest| rest.split_once('.'))
                        {
                            aside.push(id.to_owned());
                        } else if let Some(id) = name.strip_suffix(".meta") {
                            // Only item ids: any other name (a computer's `._x.meta`, a
                            // conflict copy, a file from a tampered backup) is not an
                            // item, and must not keep the vault from opening.
                            if crate::vault::id_name(id).is_some() {
                                on_disk.insert(id.to_owned());
                            }
                        }
                    }
                }
                Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
                Err(e) => return Err(e.into()),
            }
        }
        let indexed = self.index.ids()?;
        if on_disk == indexed {
            return Ok(aside);
        }
        self.index.transaction(|| {
            for id in indexed.difference(&on_disk) {
                self.index.remove(id)?;
            }
            for id in on_disk.difference(&indexed) {
                let Ok(sealed) = fs::read(self.read_path(id, "meta")?) else {
                    continue;
                };
                // Damaged entries are skipped, not fatal (as listing always did).
                if let Ok(record) = self.open_record(id, &sealed) {
                    self.index.upsert(id, &columns(&record), &sealed)?;
                }
            }
            Ok(())
        })?;
        Ok(aside)
    }

    /// Where the content about to be replaced waits until the record naming the new one is
    /// written: beside it, `<item>.data.old`. Content is swapped in first and the record
    /// second; stopped in between, the record would no longer match what is there.
    fn aside_path(&self, id: &str, ext: &str) -> Result<PathBuf> {
        Ok(self.path(id, ext)?.with_extension(format!("{ext}.old")))
    }

    /// Set the content and preview aside before they are replaced. [`Self::store_record`]
    /// drops them.
    pub(crate) fn set_content_aside(&self, id: &str) -> Result<()> {
        self.settle_content(id)?; // a replacement that failed half-way before this one
        for ext in CONTENT_EXTS {
            let from = self.read_path(id, ext)?;
            if from.exists() {
                crate::history::link_or_copy(&from, &self.aside_path(id, ext)?)?;
            }
        }
        Ok(())
    }

    /// After a replacement cut short: put back the content the record names. Only where
    /// nothing is replacing this item's content right now.
    pub(crate) fn settle_content(&self, id: &str) -> Result<()> {
        for (ext, aside) in [
            ("data", self.aside_path(id, "data")?),
            ("thumb", self.aside_path(id, "thumb")?),
        ] {
            if !aside.exists() {
                continue;
            }
            let record = self.record_or_held(id)?;
            let want = if ext == "data" {
                &record.data_hash
            } else {
                &record.thumb_hash
            };
            let there = self.read_path(id, ext)?;
            let right = |p: &std::path::Path| file_sha256_hex(p).is_ok_and(|h| h == *want);
            if !want.is_empty() && !right(&there) && right(&aside) {
                fs::rename(&aside, self.new_path(id, ext)?)?;
            } else {
                crate::vault::remove_if_exists(&aside)?;
            }
        }
        Ok(())
    }

    pub fn open_record(&self, id: &str, sealed: &[u8]) -> Result<ItemRecord> {
        let json = wrap::open(&self.master_key, sealed, &self.item_aad(id, "meta"))?;
        ItemRecord::from_json(&json)
            .map(ItemRecord::upgraded)
            .map_err(|_| Error::Corrupt("item meta"))
    }

    /// Move an item to Recently deleted. Still encrypted, still in the vault.
    pub fn trash_item(&self, id: &str, now_ms: i64) -> Result<()> {
        let mut record = self.record(id)?;
        record.deleted_ms = Some(now_ms);
        self.write_record(id, &record).map(|_| ())
    }

    /// A new tag with no items yet.
    pub fn create_tag(&self, name: &str, created_ms: i64) -> Result<ItemMeta> {
        self.add_item(NewItem {
            kind: kind::TAG,
            name,
            mime: "",
            created_ms,
            content: std::io::empty(),
            thumbnail: None,
        })
    }

    /// Rename a tag.
    pub fn rename_tag(&self, tag_id: &str, name: &str) -> Result<ItemMeta> {
        let mut record = self.tag_record(tag_id)?;
        record.name = name.to_owned();
        self.write_record(tag_id, &record)?;
        Ok(meta(tag_id.to_owned(), record))
    }

    /// Put `tag_id` on an item (`tagged`) or take it off. Tags cannot carry tags.
    pub fn set_tag(&self, item_id: &str, tag_id: &str, tagged: bool) -> Result<()> {
        self.tag_record(tag_id)?;
        let mut record = self.record(item_id)?;
        if record.kind == kind::TAG {
            return Err(Error::NoSuchItem);
        }
        if record.tag_ids.iter().any(|t| t == tag_id) == tagged {
            return Ok(());
        }
        if tagged {
            record.tag_ids.push(tag_id.to_owned());
        } else {
            record.tag_ids.retain(|t| t != tag_id);
        }
        self.write_record(item_id, &record).map(|_| ())
    }

    /// Delete a tag. It comes off every item; no item is deleted.
    pub fn delete_tag(&self, tag_id: &str) -> Result<()> {
        self.tag_record(tag_id)?;
        for m in self.all_items()? {
            if m.tag_ids.iter().any(|t| t == tag_id) {
                let mut r = self.record(&m.id)?;
                r.tag_ids.retain(|t| t != tag_id);
                self.write_record(&m.id, &r)?;
            }
        }
        self.delete_item(tag_id)
    }

    fn tag_record(&self, tag_id: &str) -> Result<ItemRecord> {
        let r = self.record(tag_id)?;
        if r.kind != kind::TAG {
            return Err(Error::NoSuchItem);
        }
        Ok(r)
    }

    /// Rename an item (a recording, a file); its content is untouched.
    pub fn rename_item(&self, id: &str, name: &str) -> Result<ItemMeta> {
        let mut record = self.record(id)?;
        record.name = name.to_owned();
        let record = self.write_record(id, &record)?;
        Ok(meta(id.to_owned(), record))
    }

    /// Mark or unmark an item as a favourite.
    pub fn set_favorite(&self, id: &str, is_favorite: bool) -> Result<()> {
        let mut record = self.record(id)?;
        record.is_favorite = is_favorite;
        self.write_record(id, &record).map(|_| ())
    }

    /// Record a video's or a recording's length (measured by the app).
    pub fn set_duration(&self, id: &str, duration_ms: i64) -> Result<()> {
        let mut record = self.record(id)?;
        record.duration_ms = Some(duration_ms);
        self.write_record(id, &record).map(|_| ())
    }

    /// Bring an item back from Recently deleted.
    pub fn restore_item(&self, id: &str) -> Result<()> {
        let mut record = self.record(id)?;
        record.deleted_ms = None;
        self.write_record(id, &record).map(|_| ())
    }

    /// Items in Recently deleted, most recently deleted first.
    pub fn trashed(&self) -> Result<Vec<ItemMeta>> {
        self.listed(true)
    }

    /// Delete for good what has been in Recently deleted for 30 days, held items too.
    /// Returns how many.
    pub fn purge_expired(&self, now_ms: i64) -> Result<usize> {
        let mut n = 0;
        for m in self.held()? {
            if m.deleted_ms
                .is_some_and(|d| now_ms - d >= TRASH_DAYS * DAY_MS)
            {
                self.purge_held(&m.id)?;
                n += 1;
            }
        }
        for m in self.trashed()? {
            if m.deleted_ms
                .is_some_and(|d| now_ms - d >= TRASH_DAYS * DAY_MS)
            {
                self.delete_item(&m.id)?;
                n += 1;
            }
        }
        self.prune_history(now_ms)?;
        Ok(n)
    }

    // ---------- held: deleted for good on another device, kept here ----------
    //
    // When a sync brings a deletion for good, the item is not removed here at once
    // (owner 2026-10-25: a trash emptied by mistake, or a phone in someone else's
    // hands, must not empty every device). Its record moves to `<id>.held`, sealed
    // under its own role so it can never pass for a live record, and its content stays.
    // To sync it is gone: no `.meta`, no index row, the deletion is known. It shows in
    // Recently deleted as "deleted on another device" for 30 days. Restoring it makes
    // a new revision, newer than the deletion, so it comes back on every device too.

    /// Move a live item to held (a sync applying a deletion for good from elsewhere).
    pub fn hold_item(&self, id: &str, now_ms: i64) -> Result<()> {
        let mut record = self.record(id)?;
        record.deleted_ms = Some(now_ms);
        let json = record.to_json();
        let sealed = wrap::seal(&self.master_key, &json, &self.item_aad(id, "held"));
        write_atomic(&self.new_path(id, "held")?, &sealed)?;
        // Content into the bucket beside it (a move into buckets cut short may have
        // left it flat), then the record goes: the item is no longer live.
        for ext in ["data", "thumb"] {
            let flat = self.flat_path(id, ext)?;
            if flat.exists() && !self.path(id, ext)?.exists() {
                fs::rename(&flat, self.path(id, ext)?)?;
            }
        }
        crate::vault::remove_if_exists(&self.flat_path(id, "meta")?)?;
        crate::vault::remove_if_exists(&self.path(id, "meta")?)?;
        self.index.remove(id)?;
        Ok(())
    }

    fn held_record(&self, id: &str) -> Result<ItemRecord> {
        let sealed = fs::read(self.path(id, "held")?).map_err(|_| Error::NoSuchItem)?;
        let json = wrap::open(&self.master_key, &sealed, &self.item_aad(id, "held"))?;
        ItemRecord::from_json(&json)
            .map(ItemRecord::upgraded)
            .map_err(|_| Error::Corrupt("item meta"))
    }

    /// Items deleted for good on another device and kept here, latest first. Their
    /// `deleted_ms` is when they arrived here.
    pub fn held(&self) -> Result<Vec<ItemMeta>> {
        let mut out = Vec::new();
        for b in fs::read_dir(self.items_dir())
            .into_iter()
            .flatten()
            .flatten()
        {
            let n = b.file_name().to_string_lossy().into_owned();
            if !is_bucket(&n) || !b.path().is_dir() {
                continue;
            }
            for e in fs::read_dir(b.path()).into_iter().flatten().flatten() {
                let name = e.file_name().to_string_lossy().into_owned();
                let Some(id) = name.strip_suffix(".held") else {
                    continue;
                };
                // Damaged entries are skipped, not fatal (as listing always did).
                if let Ok(record) = self.held_record(id) {
                    out.push(meta(id.to_owned(), record));
                }
            }
        }
        out.sort_by(|a, b| b.deleted_ms.cmp(&a.deleted_ms).then(a.id.cmp(&b.id)));
        Ok(out)
    }

    /// Bring a held item back: a new revision, newer than the deletion, so the other
    /// devices take it back too.
    pub fn restore_held(&self, id: &str) -> Result<()> {
        let mut record = self.held_record(id)?;
        record.deleted_ms = None;
        // After the deletion itself, however far ahead the clock of the device that made it.
        record.hlc = record.hlc.max(self.index.gone_hlc(id)?.unwrap_or(0));
        self.write_record(id, &record)?;
        self.index.forget_gone(id)?;
        crate::vault::remove_if_exists(&self.path(id, "held")?)?;
        Ok(())
    }

    /// Delete a held item here for good (Recently deleted → Delete now, or 30 days).
    pub fn purge_held(&self, id: &str) -> Result<()> {
        // The record first: content with no record is never shown.
        crate::vault::remove_if_exists(&self.path(id, "held")?)?;
        for ext in ["data", "thumb"] {
            crate::vault::remove_if_exists(&self.path(id, ext)?)?;
            crate::vault::remove_if_exists(&self.aside_path(id, ext)?)?;
            crate::vault::remove_if_exists(&self.flat_path(id, ext)?)?;
        }
        self.clear_history(id)
    }

    /// A newer revision of a held item came from elsewhere (edited there after the
    /// deletion): the live item replaces what was held.
    pub fn drop_held(&self, id: &str) -> Result<()> {
        crate::vault::remove_if_exists(&self.path(id, "held")?)
    }

    /// Items in the vault (not in Recently deleted), newest first.
    pub fn items(&self) -> Result<Vec<ItemMeta>> {
        self.listed(false)
    }

    /// Every item, including Recently deleted.
    fn all_items(&self) -> Result<Vec<ItemMeta>> {
        let mut out = self.listed(false)?;
        out.extend(self.listed(true)?);
        Ok(out)
    }

    /// One read of the index, then each sealed record opened in memory. Damaged
    /// entries are skipped, not fatal.
    fn listed(&self, deleted: bool) -> Result<Vec<ItemMeta>> {
        Ok(self
            .index
            .rows(deleted)?
            .into_iter()
            .filter_map(|row| {
                let record = self.open_record(&row.id, &row.sealed_record).ok()?;
                Some(meta(row.id, record))
            })
            .collect())
    }

    /// Decrypt an item's content into `out`. On error, discard what was written: content
    /// that is not the record's (an older version of it put back, which the item's key
    /// opens just as well) is only known once all of it is read.
    pub fn read_item<W: Write>(&self, id: &str, out: W) -> Result<u64> {
        let (record, dek) = self.record_and_key(id)?;
        self.read_content(id, &record, &dek, &self.read_path(id, "data")?, out)
    }

    /// Decrypt the content at `path`, checked against `record`: its hash is of the
    /// encrypted file, so it settles the size too. Records from before sync have none
    /// (until their first sync) and are read as they are.
    pub(crate) fn read_content<W: Write>(
        &self,
        id: &str,
        record: &ItemRecord,
        dek: &Key,
        path: &std::path::Path,
        out: W,
    ) -> Result<u64> {
        let mut f = HashingReader {
            inner: fs::File::open(path)?,
            hash: Default::default(),
        };
        let n = stream::decrypt(dek, &self.item_aad(id, "data"), &mut f, out)?;
        check_hash(&record.data_hash, || f.hex())?;
        Ok(n)
    }

    /// The decrypted preview, if the item has one.
    pub fn read_thumbnail(&self, id: &str) -> Result<Option<Zeroizing<Vec<u8>>>> {
        let (record, dek) = self.record_and_key(id)?;
        if !record.has_thumbnail {
            return Ok(None);
        }
        let sealed = fs::read(self.read_path(id, "thumb")?)?;
        check_hash(&record.thumb_hash, || sha256_hex(&sealed))?;
        let plain = wrap::open(&dek, &sealed, &self.item_aad(id, "thumb"))?;
        Ok(Some(plain))
    }

    /// Remove an item. The metadata goes first, so a crash midway never shows half an item.
    /// The other devices hear of it at the next sync.
    pub fn delete_item(&self, id: &str) -> Result<()> {
        let (hlc, rev) = self.record(id).map(|r| (r.hlc, r.rev)).unwrap_or_default();
        self.remove_item(id)?;
        // Its last revision here is older than the deletion: a place drops it unread.
        self.index
            .add_gone(id, crate::clock::next_hlc(&self.index, hlc)?, &rev)
    }

    /// [`Self::delete_item`] without telling the other devices (a sync applying theirs).
    pub fn remove_item(&self, id: &str) -> Result<()> {
        if !self.read_path(id, "meta")?.exists() {
            return Err(Error::NoSuchItem);
        }
        // The file decides that the item exists: it goes first (from both places a move
        // into buckets cut short may have left it), the index row second.
        crate::vault::remove_if_exists(&self.flat_path(id, "meta")?)?;
        crate::vault::remove_if_exists(&self.path(id, "meta")?)?;
        self.index.remove(id)?;
        for ext in ["data", "thumb"] {
            crate::vault::remove_if_exists(&self.path(id, ext)?)?;
            crate::vault::remove_if_exists(&self.aside_path(id, ext)?)?;
            crate::vault::remove_if_exists(&self.flat_path(id, ext)?)?;
        }
        self.clear_history(id)
    }

    pub fn record(&self, id: &str) -> Result<ItemRecord> {
        self.path(id, "meta")?; // rejects ids that are not ours
        match self.index.sealed_record(id)? {
            Some(sealed) => self.open_record(id, &sealed),
            None => Err(Error::NoSuchItem),
        }
    }

    fn record_and_key(&self, id: &str) -> Result<(ItemRecord, Key)> {
        let record = self.record_or_held(id)?;
        let dek = self.unwrap_dek(id, &record)?;
        Ok((record, dek))
    }

    /// A held item can still be looked at from Recently deleted.
    fn record_or_held(&self, id: &str) -> Result<ItemRecord> {
        match self.record(id) {
            Err(Error::NoSuchItem) => self.held_record(id),
            other => other,
        }
    }

    /// The item's own content key, from its record.
    pub fn unwrap_dek(&self, id: &str, record: &ItemRecord) -> Result<Key> {
        let wrapped = crate::hex::decode(&record.wrapped_dek).ok_or(Error::Corrupt("item key"))?;
        Ok(wrap::unwrap_key(
            &self.master_key,
            &wrapped,
            &self.item_aad(id, "dek"),
        )?)
    }
}

/// A bucket's name: two lowercase hex digits.
pub fn is_bucket(name: &str) -> bool {
    name.len() == 2 && name.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// The index's plain columns for a record.
fn columns(r: &ItemRecord) -> crate::db::Columns {
    crate::db::Columns {
        created_ms: r.created_ms,
        modified_ms: r.modified_ms.unwrap_or(r.created_ms),
        deleted_ms: r.deleted_ms,
        size_bytes: r.size_bytes,
    }
}

pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn meta(id: String, r: ItemRecord) -> ItemMeta {
    let summary = r.summary.unwrap_or_default();
    ItemMeta {
        account: summary.account,
        hosts: summary.hosts,
        // A one-time code item is one; a login says so in its summary.
        has_otp: r.kind == kind::OTP || summary.otp,
        passkeys: summary.passkeys.unwrap_or_default(),
        modified_ms: r.modified_ms.unwrap_or(r.created_ms),
        id,
        kind: r.kind,
        name: r.name,
        mime: r.mime,
        created_ms: r.created_ms,
        size_bytes: r.size_bytes,
        deleted_ms: r.deleted_ms,
        duration_ms: r.duration_ms,
        tag_ids: r.tag_ids,
        is_favorite: r.is_favorite,
    }
}

/// The media type of a secure item's content: no other app opens it as text, should an
/// older Cozy Safe, which does not know these kinds, hand it out.
pub fn entry_mime(kind: &str) -> String {
    format!("application/vnd.cozysafe.{kind}+json")
}

/// Hex SHA-256 of some bytes.
pub fn sha256_hex(bytes: &[u8]) -> String {
    use sha2::Digest;
    crate::hex::encode(sha2::Sha256::digest(bytes))
}

/// Hex SHA-256 of a file, read in pieces.
pub fn file_sha256_hex(path: &std::path::Path) -> Result<String> {
    use sha2::Digest;
    let mut h = sha2::Sha256::new();
    let mut f = fs::File::open(path)?;
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        h.update(&buf[..n]);
    }
    Ok(crate::hex::encode(h.finalize()))
}

/// Content that is not what its record says ([`ItemRecord::data_hash`], `thumb_hash`).
/// `want` empty: a record from before these, nothing to compare.
pub(crate) fn check_hash(want: &str, is: impl FnOnce() -> String) -> Result<()> {
    if want.is_empty() || is() == want {
        Ok(())
    } else {
        Err(Error::Corrupt("item content does not match its record"))
    }
}

/// A reader that hashes what goes through it (the encrypted content, as read).
struct HashingReader<R: Read> {
    inner: R,
    hash: sha2::Sha256,
}

impl<R: Read> HashingReader<R> {
    fn hex(self) -> String {
        use sha2::Digest;
        crate::hex::encode(self.hash.finalize())
    }
}

impl<R: Read> Read for HashingReader<R> {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        use sha2::Digest;
        let n = self.inner.read(buf)?;
        self.hash.update(&buf[..n]);
        Ok(n)
    }
}

/// A writer that hashes what goes through it (the encrypted content, as written).
pub struct Hashing<W: Write> {
    pub inner: W,
    hash: sha2::Sha256,
}

impl<W: Write> Hashing<W> {
    pub fn new(inner: W) -> Self {
        use sha2::Digest;
        Hashing {
            inner,
            hash: sha2::Sha256::new(),
        }
    }

    pub fn hex(self) -> String {
        use sha2::Digest;
        crate::hex::encode(self.hash.finalize())
    }
}

impl<W: Write> Write for Hashing<W> {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        use sha2::Digest;
        let n = self.inner.write(buf)?;
        self.hash.update(&buf[..n]);
        Ok(n)
    }

    fn flush(&mut self) -> std::io::Result<()> {
        self.inner.flush()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vault::Library;
    use cs_crypto::kdf::KdfParams;

    const FAST: KdfParams = KdfParams {
        m_kib: 64,
        t: 1,
        p: 1,
    };
    /// A vault password, random each run: none is written in the code.
    fn pw() -> &'static str {
        static P: std::sync::OnceLock<String> = std::sync::OnceLock::new();
        P.get_or_init(|| crate::hex::encode(cs_crypto::generate_salt()))
    }

    fn photo<'a>(content: &'a [u8], created_ms: i64) -> NewItem<'a, &'a [u8]> {
        NewItem {
            kind: kind::PHOTO,
            name: "IMG.jpg",
            mime: "image/jpeg",
            created_ms,
            content,
            thumbnail: Some(b"thumb"),
        }
    }

    #[test]
    fn older_content_put_back_under_an_item_is_refused() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let a = v.add_item(photo(b"one", 1)).unwrap();
        let data = v.path(&a.id, "data").unwrap();
        let first = fs::read(&data).unwrap();
        v.replace_item(&a.id, "n", &b"two"[..]).unwrap();
        let second = fs::read(&data).unwrap();
        // Same item, same key: it decrypts, and only the record tells.
        fs::write(&data, &first).unwrap();
        assert!(matches!(
            v.read_item(&a.id, Vec::new()),
            Err(Error::Corrupt("item content does not match its record"))
        ));
        // A preview sealed with the same key, not the one of this record.
        let (mut record, dek) = v.record_and_key(&a.id).unwrap();
        let other = wrap::seal(&dek, b"other", &v.item_aad(&a.id, "thumb"));
        fs::write(v.path(&a.id, "thumb").unwrap(), other).unwrap();
        assert!(matches!(
            v.read_thumbnail(&a.id),
            Err(Error::Corrupt("item content does not match its record"))
        ));
        // The version kept in the history is checked as well.
        let rev = v.history(&a.id).unwrap()[0].rev.clone();
        fs::write(&data, &second).unwrap();
        let mut out = Vec::new();
        v.read_history_item(&a.id, &rev, &mut out).unwrap();
        assert_eq!(out, b"one");
        for e in fs::read_dir(v.history_dir(&a.id).unwrap()).unwrap() {
            let p = e.unwrap().path();
            if p.extension().is_some_and(|e| e == "data") {
                fs::remove_file(&p).unwrap();
                fs::write(&p, &second).unwrap();
            }
        }
        assert!(v.read_history_item(&a.id, &rev, Vec::new()).is_err());
        assert!(v.restore_history(&a.id, &rev).is_err());
        out.clear();
        v.read_item(&a.id, &mut out).unwrap();
        assert_eq!(out, b"two");
        // A record from before hashes is read as it is.
        record.data_hash.clear();
        record.thumb_hash.clear();
        v.store_record(&a.id, &record).unwrap();
        v.read_item(&a.id, Vec::new()).unwrap();
        assert_eq!(v.read_thumbnail(&a.id).unwrap().unwrap()[..], b"other"[..]);
    }

    #[test]
    fn an_edit_stopped_before_its_record_leaves_the_item_readable() {
        for history_days in [30, 0] {
            let tmp = tempfile::tempdir().unwrap();
            let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
                .unwrap()
                .create_vault("A", pw())
                .unwrap();
            let mut limits = v.history_limits().unwrap();
            limits.days = history_days;
            v.set_history_limits(limits, 1).unwrap();
            let a = v.add_item(photo(b"one", 1)).unwrap();
            let data = v.path(&a.id, "data").unwrap();
            // As replace_item does it, up to the new content in place.
            let dek = v.record_and_key(&a.id).unwrap().1;
            let mut new = Vec::new();
            stream::encrypt(&dek, &v.item_aad(&a.id, "data"), &b"two"[..], &mut new).unwrap();
            fs::write(data.with_extension("data.tmp"), &new).unwrap();
            v.keep_content(&a.id).unwrap();
            fs::rename(data.with_extension("data.tmp"), &data).unwrap();
            assert!(v.read_item(&a.id, Vec::new()).is_err());
            drop(v);
            // The app starts again: the content the record names is back.
            crate::vault::tests::forget_settled(tmp.path());
            let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
                .unwrap()
                .unlock(pw())
                .unwrap()
                .unwrap();
            let mut out = Vec::new();
            v.read_item(&a.id, &mut out).unwrap();
            assert_eq!(out, b"one");
            assert_eq!(v.read_thumbnail(&a.id).unwrap().unwrap()[..], b"thumb"[..]);
            // An edit that ends leaves nothing aside.
            v.replace_item(&a.id, "n", &b"three"[..]).unwrap();
            assert!(v.sync_index().unwrap().is_empty());
        }
    }

    #[test]
    fn a_file_that_is_not_an_item_does_not_keep_the_vault_from_opening() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let a = v.add_item(photo(b"one", 1)).unwrap();
        // What a computer or a tampered backup can leave beside the items.
        let dir = v.items_dir();
        fs::write(dir.join("._x.meta"), b"x").unwrap();
        fs::write(dir.join(format!("{}.meta", a.id.to_uppercase())), b"x").unwrap();
        fs::write(dir.join("notes (conflict).meta"), b"x").unwrap();
        drop(v);
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .unlock(pw())
            .unwrap()
            .unwrap();
        let ids: Vec<_> = v.items().unwrap().into_iter().map(|m| m.id).collect();
        assert_eq!(ids, vec![a.id]);
    }

    #[test]
    fn add_list_read_delete() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let big = vec![7u8; 200_000];
        let a = v.add_item(photo(&big, 1)).unwrap();
        let b = v.add_item(photo(b"second", 2)).unwrap();

        // After a restart the items are still there, newest first.
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .unlock(pw())
            .unwrap()
            .unwrap();
        let ids: Vec<_> = v.items().unwrap().into_iter().map(|m| m.id).collect();
        assert_eq!(ids, vec![b.id.clone(), a.id.clone()]);

        let mut out = Vec::new();
        v.read_item(&a.id, &mut out).unwrap();
        assert_eq!(out, big);
        assert_eq!(v.read_thumbnail(&a.id).unwrap().unwrap()[..], b"thumb"[..]);

        v.delete_item(&a.id).unwrap();
        assert_eq!(v.items().unwrap().len(), 1);
        assert!(matches!(
            v.read_item(&a.id, Vec::new()),
            Err(Error::NoSuchItem)
        ));
    }

    #[test]
    fn nothing_readable_on_disk_and_no_cross_vault_reads() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk()).unwrap();
        let a = lib.create_vault("A", pw()).unwrap();
        let b = lib
            .create_vault("B", &crate::hex::encode(cs_crypto::generate_salt()))
            .unwrap();
        let secret = b"PLAINTEXT-MARKER-0123456789";
        let item = a.add_item(photo(secret, 1)).unwrap();

        let bucket = a
            .path(&item.id, "data")
            .unwrap()
            .parent()
            .unwrap()
            .to_owned();
        for e in fs::read_dir(bucket).unwrap() {
            let bytes = fs::read(e.unwrap().path()).unwrap();
            assert!(!bytes.windows(secret.len()).any(|w| w == secret));
            assert!(!bytes.windows(5).any(|w| w == b"photo"));
        }
        // Vault B cannot open A's item even if pointed at it.
        assert!(b.read_item(&item.id, Vec::new()).is_err());
    }

    #[test]
    fn secure_items_keep_a_summary_and_nothing_secret_in_their_record() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let doc = br#"{"v":1,"username":"kien","password":"hunter2-unique","urls":["https://github.com/x"]}"#;
        let it = v.add_entry(kind::LOGIN, "GitHub", doc, 1).unwrap();
        assert_eq!(
            (it.account.as_str(), it.hosts.clone()),
            ("kien", vec!["github.com".to_owned()])
        );
        assert_eq!(it.mime, "application/vnd.cozysafe.login+json");
        let record = v.record(&it.id).unwrap().to_json();
        assert!(!record.windows(14).any(|w| w == b"hunter2-unique"));

        // Edited: the summary follows the content; the generic path is refused.
        let doc2 = br#"{"v":1,"username":"kien2","password":"p","urls":[]}"#;
        let it = v.replace_entry(&it.id, "GitHub work", doc2).unwrap();
        assert_eq!(
            (it.name.as_str(), it.account.as_str(), it.hosts.len()),
            ("GitHub work", "kien2", 0)
        );
        assert!(matches!(
            v.replace_item(&it.id, "x", &b"{}"[..]),
            Err(Error::BadEntry)
        ));
        assert!(matches!(
            v.replace_entry(&it.id, "x", b"not json"),
            Err(Error::BadEntry)
        ));
        assert!(matches!(
            v.add_entry(kind::NOTE, "x", doc, 1),
            Err(Error::BadEntry)
        ));
        let mut out = Vec::new();
        v.read_item(&it.id, &mut out).unwrap();
        assert_eq!(out, doc2);
    }

    #[test]
    fn a_summary_an_older_app_dropped_comes_back() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let doc = br#"{"v":1,"account":"kien@example.com","secret":"JBSWY3DPEHPK3PXP"}"#;
        let it = v.add_entry(kind::OTP, "GitHub", doc, 1).unwrap();
        // An older app renames it: it writes back only the fields it knows.
        let mut r = v.record(&it.id).unwrap();
        r.summary = None;
        r.name = "GitHub 2FA".into();
        v.write_record(&it.id, &r).unwrap();
        assert_eq!(v.items().unwrap()[0].account, "");

        assert_eq!(v.restore_summaries().unwrap(), 1);
        let back = &v.items().unwrap()[0];
        assert_eq!(
            (back.name.as_str(), back.account.as_str()),
            ("GitHub 2FA", "kien@example.com")
        );
        assert_eq!(v.restore_summaries().unwrap(), 0);
    }

    #[test]
    fn a_logins_passkeys_are_in_its_summary_without_their_keys() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let doc = br#"{"v":1,"username":"kien","passkeys":[{"id":"Y3JlZA","rp":"github.com","user":"kien","handle":"dXNlcg","key":"secret-key-bytes","created":1},{"id":"","rp":"x.com"}]}"#;
        let it = v.add_entry(kind::LOGIN, "GitHub", doc, 1).unwrap();
        let want = vec![crate::format::PasskeyRef {
            rp: "github.com".into(),
            id: "Y3JlZA".into(),
            user: "kien".into(),
            handle: "dXNlcg".into(),
        }];
        assert_eq!(it.passkeys, want);
        let record = v.record(&it.id).unwrap().to_json();
        assert!(!record.windows(16).any(|w| w == b"secret-key-bytes"));
        // Always written for a login, empty or not.
        let plain = v
            .add_entry(kind::LOGIN, "Mail", br#"{"v":1,"username":"a"}"#, 1)
            .unwrap();
        let r = v.record(&plain.id).unwrap();
        assert_eq!(r.summary.unwrap().passkeys, Some(Vec::new()));
        assert!(!plain.has_otp);
        let coded = v
            .add_entry(
                kind::LOGIN,
                "Bank",
                br#"{"v":1,"otp":{"secret":"JBSWY3DPEHPK3PXP"}}"#,
                1,
            )
            .unwrap();
        assert!(coded.has_otp);

        // An older app rewrote the summary without `passkeys`: read again on unlock.
        let mut r = v.record(&it.id).unwrap();
        r.summary.as_mut().unwrap().passkeys = None;
        v.write_record(&it.id, &r).unwrap();
        assert_eq!(v.restore_summaries().unwrap(), 1);
        let back = v.items().unwrap();
        let back = back.iter().find(|i| i.id == it.id).unwrap();
        assert_eq!(back.passkeys, want);
        assert_eq!(v.restore_summaries().unwrap(), 0);
    }

    #[test]
    fn a_summary_follows_content_that_came_another_way() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let it = v
            .add_entry(kind::LOGIN, "Mail", br#"{"v":1,"username":"old"}"#, 1)
            .unwrap();
        v.replace_entry(&it.id, "Mail", br#"{"v":1,"username":"new"}"#)
            .unwrap();
        // The earlier content back from the version history, as sync or a restore does:
        // the record's summary still says "new" until it is read again.
        let rev = v.history(&it.id).unwrap()[0].rev.clone();
        v.restore_history(&it.id, &rev).unwrap();
        assert_eq!(v.restore_summaries().unwrap(), 1);
        assert_eq!(v.items().unwrap()[0].account, "old");
        // Written as it was, no new revision; nothing left to do.
        assert_eq!(v.restore_summaries().unwrap(), 0);
    }

    #[test]
    fn fields_from_a_newer_app_survive_an_edit_here() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let it = v
            .add_item(NewItem {
                kind: kind::NOTE,
                name: "N",
                mime: "text/plain",
                created_ms: 1,
                content: &b"x"[..],
                thumbnail: None,
            })
            .unwrap();
        // A newer app added two fields to the record.
        let mut r = v.record(&it.id).unwrap();
        let later = br#"{"pinned_ms":5,"links":[{"to":"ab","as":"scan"}]}"#;
        let Ok(crate::json::Value::Object(fields)) = crate::json::parse(later) else {
            panic!()
        };
        r.extra = fields.clone();
        v.write_record(&it.id, &r).unwrap();
        // This app renames and favours it: both fields are still there, as they were.
        v.rename_item(&it.id, "Renamed").unwrap();
        v.set_favorite(&it.id, true).unwrap();
        let back = v.record(&it.id).unwrap();
        assert_eq!(back.extra, fields);
        assert_eq!(
            ItemRecord::from_json(&back.to_json()).unwrap().extra,
            fields
        );
    }

    #[test]
    fn a_damaged_summary_never_hides_the_item() {
        let json = br#"{"format":2,"kind":"login","name":"x","mime":"m","created_ms":1,
            "size_bytes":1,"has_thumbnail":false,"wrapped_dek":"w","summary":{"hosts":7}}"#;
        let r = ItemRecord::from_json(json).unwrap();
        assert_eq!(r.summary, None);
    }

    #[test]
    fn notes_can_be_edited_in_place() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let n = v
            .add_item(NewItem {
                kind: kind::NOTE,
                name: "Wifi",
                mime: "text/plain",
                created_ms: 1,
                content: &b"first"[..],
                thumbnail: None,
            })
            .unwrap();
        let edited = v
            .replace_item(&n.id, "Wifi home", &b"second version"[..])
            .unwrap();
        assert_eq!(
            (edited.id.as_str(), edited.name.as_str(), edited.size_bytes),
            (n.id.as_str(), "Wifi home", 14)
        );
        let mut out = Vec::new();
        v.read_item(&n.id, &mut out).unwrap();
        assert_eq!(out, b"second version");
        assert_eq!(v.items().unwrap().len(), 1);
    }

    #[test]
    fn a_reader_reads_what_the_vault_writes_and_writes_nothing() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let r = v.reader().unwrap();
        // Written after the reader opened, seen by it at once.
        let a = v.add_item(photo(b"first", 1)).unwrap();
        assert_eq!(r.items().unwrap().len(), 1);
        let mut out = Vec::new();
        r.read_item(&a.id, &mut out).unwrap();
        assert_eq!(out, b"first");
        assert_eq!(r.read_thumbnail(&a.id).unwrap().unwrap()[..], b"thumb"[..]);
        // A write through it fails, and the index is as it was.
        assert!(r.add_item(photo(b"second", 2)).is_err());
        assert_eq!(v.items().unwrap().len(), 1);
    }

    #[test]
    fn rejects_path_like_ids() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        for bad in ["../header", "", "zz", "../../library.json"] {
            assert!(matches!(v.delete_item(bad), Err(Error::NoSuchItem)));
        }
    }

    #[test]
    fn recently_deleted() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("V", pw())
            .unwrap();
        let a = v.add_item(photo(b"a", 1)).unwrap();
        let b = v.add_item(photo(b"b", 2)).unwrap();
        v.trash_item(&a.id, 1_000).unwrap();
        assert_eq!(
            v.items().unwrap().iter().map(|m| &m.id).collect::<Vec<_>>(),
            vec![&b.id]
        );
        assert_eq!(v.trashed().unwrap()[0].deleted_ms, Some(1_000));
        v.restore_item(&a.id).unwrap();
        assert_eq!(v.items().unwrap().len(), 2);
        v.trash_item(&a.id, 1_000).unwrap();
        // Not yet 30 days: kept. After: gone for good.
        assert_eq!(
            v.purge_expired(1_000 + (TRASH_DAYS * DAY_MS) - 1).unwrap(),
            0
        );
        assert_eq!(v.purge_expired(1_000 + TRASH_DAYS * DAY_MS).unwrap(), 1);
        assert!(v.trashed().unwrap().is_empty());
        assert!(matches!(v.read_thumbnail(&a.id), Err(Error::NoSuchItem)));
    }

    #[test]
    fn tags() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("V", pw())
            .unwrap();
        let papers = v.create_tag("Giấy tờ", 1).unwrap();
        let passport = v.create_tag("Hộ chiếu", 2).unwrap();
        let p = v.add_item(photo(b"p", 3)).unwrap();
        v.set_tag(&p.id, &papers.id, true).unwrap();
        v.set_tag(&p.id, &passport.id, true).unwrap();
        v.set_tag(&p.id, &passport.id, true).unwrap(); // twice is once
        let find = |id: &str| v.items().unwrap().into_iter().find(|m| m.id == id).unwrap();
        assert_eq!(
            find(&p.id).tag_ids,
            vec![papers.id.clone(), passport.id.clone()]
        );
        assert_eq!(find(&papers.id).kind, kind::TAG);
        // Only tags can be put on items, and tags carry none.
        assert!(matches!(
            v.set_tag(&p.id, &p.id, true),
            Err(Error::NoSuchItem)
        ));
        assert!(matches!(
            v.set_tag(&papers.id, &passport.id, true),
            Err(Error::NoSuchItem)
        ));
        v.rename_tag(&passport.id, "Visa").unwrap();
        assert_eq!(find(&passport.id).name, "Visa");
        v.set_tag(&p.id, &papers.id, false).unwrap();
        assert_eq!(find(&p.id).tag_ids, vec![passport.id.clone()]);
        // Deleting a tag never deletes what carried it.
        v.delete_tag(&passport.id).unwrap();
        assert!(find(&p.id).tag_ids.is_empty());
        assert!(v.items().unwrap().iter().all(|m| m.id != passport.id));
    }

    /// Records written by 0.1.0–0.1.6 (format 1) still read: folders become tags.
    #[test]
    fn reads_format_1_records() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("V", pw())
            .unwrap();
        // A real item, so its key unwraps; its record is then overwritten in format 1.
        let real = v.add_item(photo(b"p", 3)).unwrap();
        let wrapped = v.record(&real.id).unwrap().wrapped_dek;
        let write_v1 = |id: &str, json: &str| {
            let sealed = wrap::seal(&v.master_key, json.as_bytes(), &v.item_aad(id, "meta"));
            write_atomic(&v.new_path(id, "meta").unwrap(), &sealed).unwrap();
        };
        let folder = "a".repeat(32);
        let sub = "b".repeat(32);
        write_v1(
            &folder,
            r#"{"kind":"folder","name":"Giấy tờ","mime":"","created_ms":1,"size":0,"has_thumb":false,"wrapped_dek":"00","color":"amber","space":"file"}"#,
        );
        write_v1(
            &sub,
            &format!(
                r#"{{"kind":"folder","name":"Hộ chiếu","mime":"","created_ms":2,"size":0,"has_thumb":false,"wrapped_dek":"00","folder":"{folder}","color":"blue"}}"#
            ),
        );
        write_v1(
            &real.id,
            &format!(
                r#"{{"kind":"photo","name":"IMG.jpg","mime":"image/jpeg","created_ms":3,"size":42,"has_thumb":true,"wrapped_dek":"{wrapped}","folder":"{sub}","duration_ms":5}}"#
            ),
        );
        // As a vault from before the index: no rows yet, built from the files on unlock.
        for id in v.index.ids().unwrap() {
            v.index.remove(&id).unwrap();
        }
        v.sync_index().unwrap();
        let items = v.items().unwrap();
        let get = |id: &str| items.iter().find(|m| m.id == id).unwrap();
        assert_eq!(get(&folder).kind, kind::TAG);
        assert!(get(&folder).tag_ids.is_empty());
        assert_eq!(get(&sub).kind, kind::TAG); // a nested folder is a tag of its own
        assert_eq!(get(&real.id).tag_ids, vec![sub.clone()]);
        assert_eq!(
            (get(&real.id).size_bytes, get(&real.id).duration_ms),
            (42, Some(5))
        );
        assert_eq!(
            v.read_thumbnail(&real.id).unwrap().unwrap()[..],
            b"thumb"[..]
        );
        // Rewritten in format 2 when it changes.
        v.rename_item(&real.id, "IMG2.jpg").unwrap();
        let sealed = fs::read(v.path(&real.id, "meta").unwrap()).unwrap();
        let json = wrap::open(&v.master_key, &sealed, &v.item_aad(&real.id, "meta")).unwrap();
        let text = String::from_utf8(json.to_vec()).unwrap();
        assert!(text.contains(r#""format":2"#));
        assert!(text.contains(r#""size_bytes":42"#) && text.contains(r#""has_thumbnail":true"#));
        assert!(text.contains(r#""tag_ids""#) && !text.contains(r#""folder""#));
    }

    #[test]
    fn favourite_is_stored_and_old_records_read_as_not() {
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let it = v.add_item(photo(b"x", 1)).unwrap();
        assert!(!v.items().unwrap()[0].is_favorite);
        v.set_favorite(&it.id, true).unwrap();
        assert!(v.items().unwrap()[0].is_favorite);
        v.set_favorite(&it.id, false).unwrap();
        assert!(!v.items().unwrap()[0].is_favorite);
        // A record as 0.1.30 wrote it (no is_favorite) reads as not a favourite.
        let old = ItemRecord::from_json(
            br#"{"format":2,"kind":"note","name":"n","mime":"text/plain","created_ms":1,
                "size_bytes":1,"has_thumbnail":false,"wrapped_dek":"x"}"#,
        )
        .unwrap();
        assert!(!old.is_favorite);
    }

    #[test]
    fn the_index_follows_the_files() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk()).unwrap();
        let v = lib.create_vault("A", pw()).unwrap();
        let a = v.add_item(photo(b"a", 1)).unwrap();
        let b = v.add_item(photo(b"b", 2)).unwrap();
        v.rename_item(&a.id, "renamed.jpg").unwrap();
        let renamed = v
            .items()
            .unwrap()
            .into_iter()
            .find(|m| m.id == a.id)
            .unwrap();
        assert!(
            renamed.modified_ms > renamed.created_ms,
            "a change sets modified_ms"
        );
        // The index is lost: the next unlock builds it again from the .meta files.
        drop(v);
        let db = tmp.path().join(crate::vault::VAULTS_DIR);
        let vault_dir = fs::read_dir(&db).unwrap().next().unwrap().unwrap().path();
        fs::remove_file(vault_dir.join(crate::db::INDEX_FILE)).unwrap();
        let v = lib.unlock(pw()).unwrap().unwrap();
        let names: Vec<_> = v.items().unwrap().into_iter().map(|m| m.name).collect();
        assert_eq!(names, vec!["IMG.jpg", "renamed.jpg"]);
        // A .meta file gone (the app stopped mid-delete): its row goes too.
        fs::remove_file(v.path(&b.id, "meta").unwrap()).unwrap();
        drop(v);
        let v = lib.unlock(pw()).unwrap().unwrap();
        assert_eq!(v.items().unwrap().len(), 1);
    }

    // ---------- buckets ----------

    /// Every item file of the vault: (folder name under items/, file name).
    fn files_of(v: &OpenVault) -> Vec<(String, String)> {
        let mut out = Vec::new();
        for e in fs::read_dir(v.items_dir()).unwrap().flatten() {
            let n = e.file_name().to_string_lossy().into_owned();
            if e.path().is_dir() {
                for f in fs::read_dir(e.path()).unwrap().flatten() {
                    out.push((n.clone(), f.file_name().to_string_lossy().into_owned()));
                }
            } else {
                out.push((String::new(), n));
            }
        }
        out.sort();
        out
    }

    /// The layout of 0.1.57: every item file flat in items/ (the `take`-th first only).
    fn flatten(v: &OpenVault, take: usize) {
        let mut n = 0;
        for (b, f) in files_of(v) {
            if !b.is_empty() && n < take {
                fs::rename(v.items_dir().join(&b).join(&f), v.items_dir().join(&f)).unwrap();
                n += 1;
            }
        }
        v.index.meta_set(BUCKETS_DONE, "0").unwrap();
    }

    #[test]
    fn the_bucket_is_the_last_two_hex_digits_of_the_item_id() {
        let id = format!("{}c7", "0".repeat(30));
        assert_eq!(crate::vault::bucket_of(&id), Some("c7"));
        for bad in [
            "",
            "c7",
            "../../00000000000000000000000000c7",
            &id.to_uppercase(),
        ] {
            assert_eq!(crate::vault::bucket_of(bad), None, "{bad}");
        }
        let tmp = tempfile::tempdir().unwrap();
        let v = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk())
            .unwrap()
            .create_vault("A", pw())
            .unwrap();
        let item = v.add_item(photo(b"p", 1)).unwrap();
        let bucket = crate::vault::bucket_of(&item.id).unwrap().to_owned();
        let want: Vec<(String, String)> = ["data", "meta", "thumb"]
            .iter()
            .map(|ext| (bucket.clone(), format!("{}.{ext}", item.id)))
            .collect();
        assert_eq!(files_of(&v), want);
    }

    #[test]
    fn files_of_earlier_versions_move_into_buckets_on_open() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk()).unwrap();
        let v = lib.create_vault("A", pw()).unwrap();
        let items: Vec<ItemMeta> = (0..6)
            .map(|i| {
                v.add_item(photo(format!("photo {i}").as_bytes(), i))
                    .unwrap()
            })
            .collect();
        let moved = files_of(&v);
        flatten(&v, usize::MAX);
        assert!(files_of(&v).iter().all(|(b, _)| b.is_empty()));
        drop(v);
        let v = lib.unlock(pw()).unwrap().unwrap();
        assert_eq!(files_of(&v), moved);
        assert_eq!(v.items().unwrap().len(), 6);
        for (i, m) in items.iter().enumerate() {
            let mut out = Vec::new();
            v.read_item(&m.id, &mut out).unwrap();
            assert_eq!(out, format!("photo {i}").as_bytes());
        }
        assert_eq!(
            v.index.meta_get(BUCKETS_DONE).unwrap().as_deref(),
            Some("1")
        );
    }

    #[test]
    fn a_move_into_buckets_cut_short_goes_on_and_reads_meanwhile() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = Library::open_or_create(tmp.path(), FAST, crate::vault::tests::sk()).unwrap();
        let v = lib.create_vault("A", pw()).unwrap();
        let items: Vec<ItemMeta> = (0..4)
            .map(|i| {
                v.add_item(photo(format!("photo {i}").as_bytes(), i))
                    .unwrap()
            })
            .collect();
        let all = files_of(&v);
        // Half the files back where 0.1.57 kept them, as if the move stopped half-way;
        // and one stale flat copy of a file that is also in its bucket.
        flatten(&v, all.len() / 2);
        let (b, f) = all.last().unwrap();
        fs::copy(v.items_dir().join(b).join(f), v.items_dir().join(f)).unwrap();
        let half = files_of(&v);
        assert!(half.iter().any(|(b, _)| b.is_empty()) && half.iter().any(|(b, _)| !b.is_empty()));
        // Meanwhile every item reads, lists and is deleted from either place.
        v.sync_index().unwrap();
        assert_eq!(v.items().unwrap().len(), 4);
        for (i, m) in items.iter().enumerate() {
            let mut out = Vec::new();
            v.read_item(&m.id, &mut out).unwrap();
            assert_eq!(out, format!("photo {i}").as_bytes());
            assert_eq!(v.read_thumbnail(&m.id).unwrap().unwrap()[..], b"thumb"[..]);
        }
        v.delete_item(&items[0].id).unwrap();
        assert!(!files_of(&v)
            .iter()
            .any(|(_, f)| f.starts_with(&items[0].id)));
        drop(v);
        // The next open finishes the move.
        let v = lib.unlock(pw()).unwrap().unwrap();
        let done = files_of(&v);
        assert!(done
            .iter()
            .all(|(b, f)| crate::vault::bucket_of(&f[..32]) == Some(b.as_str())));
        assert_eq!(done.len(), 3 * 3);
        assert_eq!(v.items().unwrap().len(), 3);
    }
}
