//! Cryptographic core of Cozy Safe. See `docs/adr/0001-encryption.md`.
//!
//! - [`kdf`]: password + Secret Key → root key (Argon2id), root → per-vault KEK (HKDF).
//! - [`wrap`]: small sealed values (wrapped keys, headers, metadata).
//! - [`stream`]: chunked STREAM encryption for files of any size in constant memory.
//!
//! This crate does no I/O of its own beyond the `Read`/`Write` it is handed,
//! and every key type wipes itself on drop.

// No unsafe Rust in the core: the compiler refuses it (docs/supply-chain.md).
#![forbid(unsafe_code)]

pub mod kdf;
mod secret_key_text;
pub use secret_key_text::recovery_word_list;

/// SHA-256 of `data` (for fingerprints and table lookups, not for keys: those go
/// through [`kdf`]).
pub fn sha256(data: &[u8]) -> [u8; 32] {
    use sha2::Digest;
    sha2::Sha256::digest(data).into()
}
pub mod stream;
pub mod wrap;

use chacha20poly1305::aead::rand_core::RngCore;
use chacha20poly1305::aead::OsRng;
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, ZeroizeOnDrop};

/// Length of every symmetric key, in bytes.
pub const KEY_LEN: usize = 32;
/// Length of a new Secret Key, in bytes (256 bits, shown as 24 BIP39 words).
pub const SECRET_KEY_LEN: usize = 32;
/// Length of every salt, in bytes.
pub const SALT_LEN: usize = 16;

#[derive(Debug)]
pub enum Error {
    /// Wrong key, wrong password, or data that was modified, truncated or reordered.
    /// Deliberately carries no detail.
    Decrypt,
    Format(&'static str),
    Version(u8),
    KdfParams,
    /// Argon2 cost below [`kdf::KdfParams::ACCEPTED_FLOOR`]: refused, never derived with.
    KdfTooWeak,
    Io(std::io::Error),
}

// Written by hand: no error-derive crate in the Top secret core (docs/supply-chain.md).
impl std::fmt::Display for Error {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Error::Decrypt => f.write_str("decryption failed"),
            Error::Format(what) => write!(f, "invalid format: {what}"),
            Error::Version(v) => write!(f, "unsupported format version {v}"),
            Error::KdfParams => f.write_str("key derivation parameters out of range"),
            Error::KdfTooWeak => f.write_str("key derivation cost below the minimum"),
            Error::Io(e) => e.fmt(f),
        }
    }
}

impl std::error::Error for Error {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            Error::Io(e) => e.source(),
            _ => None,
        }
    }
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Error::Io(e)
    }
}

pub type Result<T> = std::result::Result<T, Error>;

/// A 256-bit symmetric key. Never printed, wiped on drop.
#[derive(Clone)]
pub struct Key([u8; KEY_LEN]);

// Compared in constant time: how long it takes says nothing about where two keys differ.
impl PartialEq for Key {
    fn eq(&self, other: &Self) -> bool {
        self.0.ct_eq(&other.0).into()
    }
}
impl Eq for Key {}

// Wiping written by hand: no zeroize-derive macro in the Top secret core.
impl Drop for Key {
    fn drop(&mut self) {
        self.0.zeroize();
    }
}
impl ZeroizeOnDrop for Key {}

impl Key {
    /// A fresh random key from the OS CSPRNG.
    pub fn generate() -> Self {
        let mut k = Key([0u8; KEY_LEN]);
        OsRng.fill_bytes(&mut k.0);
        k
    }

    pub fn from_bytes(bytes: [u8; KEY_LEN]) -> Self {
        Key(bytes)
    }

    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

impl std::fmt::Debug for Key {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Key(<redacted>)")
    }
}

/// The Secret Key mixed into every unlock (people see it as the Recovery Key): 256 bits,
/// shown as 24 words. Never printed, wiped on drop. (128-bit keys from before 2026-10-21
/// are no longer read: owner 2026-11-02, nobody uses them.)
#[derive(Clone)]
pub struct SecretKey {
    bytes: [u8; SECRET_KEY_LEN],
}

// In constant time, like [`Key`].
impl PartialEq for SecretKey {
    fn eq(&self, other: &Self) -> bool {
        self.bytes.ct_eq(&other.bytes).into()
    }
}
impl Eq for SecretKey {}

impl Drop for SecretKey {
    fn drop(&mut self) {
        self.bytes.zeroize();
    }
}
impl ZeroizeOnDrop for SecretKey {}

impl SecretKey {
    /// A fresh 256-bit key.
    pub fn generate() -> Self {
        let mut k = SecretKey {
            bytes: [0u8; SECRET_KEY_LEN],
        };
        OsRng.fill_bytes(&mut k.bytes);
        k
    }

    pub fn from_bytes(bytes: [u8; SECRET_KEY_LEN]) -> Self {
        SecretKey { bytes }
    }

    /// A key read back from storage: 32 bytes.
    pub fn from_slice(b: &[u8]) -> Option<Self> {
        let bytes: [u8; SECRET_KEY_LEN] = b.try_into().ok()?;
        Some(SecretKey { bytes })
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.bytes
    }

    /// A short public fingerprint stored beside the library, so a wrong Secret Key
    /// (typed from an Emergency Kit, or a mix-up between libraries) is told apart from
    /// a wrong password. 16 bits of a one-way function of the random key: enough to
    /// catch a mix-up, too little to confirm a guessed key. It is a hint, never a check:
    /// opening is the AEAD unwrap, which a wrong key that matches by chance still fails.
    pub fn fingerprint(&self) -> String {
        let hk = hkdf::Hkdf::<sha2::Sha256>::new(None, self.as_bytes());
        // Libraries before 0.1.68 kept 8 bytes; these two are their first two.
        let mut out = [0u8; FINGERPRINT_HEX / 2];
        hk.expand(b"cozysafe/v1/secret-key-fingerprint", &mut out)
            .expect("2 bytes is a valid HKDF output length");
        out.iter().map(|b| format!("{b:02x}")).collect()
    }

    /// Whether `stored` (a fingerprint from a library, lock or backup) is this key's:
    /// the 16-hex ones from before 0.1.68 are compared by their first 4 characters.
    pub fn fingerprint_matches(&self, stored: &str) -> bool {
        stored.len() >= FINGERPRINT_HEX
            && stored.is_char_boundary(FINGERPRINT_HEX)
            && stored[..FINGERPRINT_HEX].eq_ignore_ascii_case(&self.fingerprint())
    }
}

/// Hex characters of a Secret Key fingerprint ([`SecretKey::fingerprint`]).
pub const FINGERPRINT_HEX: usize = 4;

impl std::fmt::Debug for SecretKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("SecretKey(<redacted>)")
    }
}

/// A random u32 from the OS CSPRNG.
pub fn rand_u32() -> u32 {
    OsRng.next_u32()
}

/// A fresh random salt.
pub fn generate_salt() -> [u8; SALT_LEN] {
    let mut s = [0u8; SALT_LEN];
    OsRng.fill_bytes(&mut s);
    s
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_are_equal_only_when_every_byte_is() {
        for at in [0, 15, 31] {
            let mut other = [7; KEY_LEN];
            other[at] ^= 1;
            assert_ne!(Key::from_bytes([7; KEY_LEN]), Key::from_bytes(other));
            assert_ne!(
                SecretKey::from_bytes([7; KEY_LEN]),
                SecretKey::from_bytes(other)
            );
        }
        assert_eq!(Key::from_bytes([7; KEY_LEN]), Key::from_bytes([7; KEY_LEN]));
        assert_eq!(
            SecretKey::from_bytes([7; KEY_LEN]),
            SecretKey::from_bytes([7; KEY_LEN])
        );
    }

    #[test]
    fn fingerprints_are_four_hex_and_old_long_ones_still_match() {
        let k = SecretKey::from_bytes([7; SECRET_KEY_LEN]);
        let fp = k.fingerprint();
        assert_eq!(fp.len(), FINGERPRINT_HEX);
        assert!(fp.bytes().all(|b| b.is_ascii_hexdigit()));
        // What 0.1.67 stored: 8 bytes of the same HKDF output.
        let hk = hkdf::Hkdf::<sha2::Sha256>::new(None, k.as_bytes());
        let mut long = [0u8; 8];
        hk.expand(b"cozysafe/v1/secret-key-fingerprint", &mut long)
            .unwrap();
        let long: String = long.iter().map(|b| format!("{b:02x}")).collect();
        assert!(long.starts_with(&fp));
        assert!(k.fingerprint_matches(&long));
        assert!(k.fingerprint_matches(&fp));
        assert!(k.fingerprint_matches(&fp.to_uppercase()));
        assert!(!k.fingerprint_matches(&fp[..3]));
        assert!(!k.fingerprint_matches(""));
        assert!(!SecretKey::from_bytes([8; SECRET_KEY_LEN]).fingerprint_matches(&long));
    }
}
