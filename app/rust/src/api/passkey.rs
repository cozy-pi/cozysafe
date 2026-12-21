//! Passkeys (WebAuthn) kept in a login (docs/data-model.md, "A login's passkeys"): Cozy
//! Safe acts as the authenticator the system hands a site's request to (iOS 17+ through
//! the AutoFill extension, Android 14+ through Credential Manager).
//!
//! A passkey is a P-256 key pair (ES256, COSE algorithm -7) made here with `ring`, which
//! the tree already has for TLS. Its private key goes into the login's encrypted
//! document as PKCS#8 DER; nothing here keeps it. Attestation is "none" with a zero
//! AAGUID, and the signature counter stays 0, as for every synced passkey: a site cannot
//! tell which app made it, and a copy on another device is not seen as a clone.
//!
//! Strings in and out are base64url without padding, as WebAuthn's JSON uses them.

use ring::rand::{SecureRandom, SystemRandom};
use ring::signature::{EcdsaKeyPair, KeyPair, ECDSA_P256_SHA256_ASN1_SIGNING};
use zeroize::Zeroizing;

use cs_vault::items::kind;
use cs_vault::json::{self, Value};

use crate::api::vault::{read_open, save_open, VaultError};

/// User present, user verified (Face ID or the fingerprint opened the vault), backup
/// eligible and backed up (the vault syncs).
const FLAGS: u8 = 0x01 | 0x04 | 0x08 | 0x10;
/// [`FLAGS`] with attested credential data (registration only).
const FLAGS_MADE: u8 = FLAGS | 0x40;

/// A new passkey, before it is written to the vault.
pub(crate) struct PasskeyMade {
    /// The credential id (16 random bytes), base64url.
    pub(crate) id: String,
    /// The private key as PKCS#8 DER, base64url: goes into the login's document only.
    pub(crate) key: String,
    /// CBOR `{"fmt":"none","attStmt":{},"authData":…}`, base64url.
    pub(crate) attestation_object: String,
    pub(crate) authenticator_data: String,
    /// The public key as SubjectPublicKeyInfo DER, base64url (Android's response wants it).
    pub(crate) public_key: String,
}

/// An assertion: what the site checks against the public key it was given.
pub(crate) struct PasskeySigned {
    pub(crate) authenticator_data: String,
    /// ECDSA P-256 SHA-256, ASN.1 DER, over authenticator data then the client data hash.
    pub(crate) signature: String,
}

/// A new key pair for `rp_id` (the site, `github.com`).
pub(crate) fn passkey_new(rp_id: String) -> Result<PasskeyMade, VaultError> {
    let rng = SystemRandom::new();
    let pkcs8 = EcdsaKeyPair::generate_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &rng)
        .map_err(|_| VaultError::Storage)?;
    let pkcs8 = Zeroizing::new(pkcs8.as_ref().to_vec());
    let pair = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &pkcs8, &rng)
        .map_err(|_| VaultError::Storage)?;
    let mut id = [0u8; 16];
    rng.fill(&mut id).map_err(|_| VaultError::Storage)?;
    let public = pair.public_key().as_ref(); // 0x04 || x || y
    if public.len() != 65 {
        return Err(VaultError::Storage);
    }
    let auth = made_auth_data(&rp_id, &id, public);
    Ok(PasskeyMade {
        id: b64url(&id),
        key: b64url(&pkcs8),
        attestation_object: b64url(&attestation_object(&auth)),
        authenticator_data: b64url(&auth),
        public_key: b64url(&spki(public)),
    })
}

/// Sign in to `rp_id` with the passkey whose PKCS#8 key is `key`; `client_data_hash` is
/// the SHA-256 of the client data JSON, from the system or the page asking.
pub(crate) fn passkey_sign(
    key: String,
    rp_id: String,
    client_data_hash: Vec<u8>,
) -> Result<PasskeySigned, VaultError> {
    let key = Zeroizing::new(key);
    let der = Zeroizing::new(from_b64url(&key).ok_or(VaultError::Storage)?);
    if client_data_hash.len() != 32 {
        return Err(VaultError::Storage);
    }
    let rng = SystemRandom::new();
    let pair = EcdsaKeyPair::from_pkcs8(&ECDSA_P256_SHA256_ASN1_SIGNING, &der, &rng)
        .map_err(|_| VaultError::Storage)?;
    let mut auth = rp_hash(&rp_id).to_vec();
    auth.push(FLAGS);
    auth.extend_from_slice(&[0, 0, 0, 0]);
    let mut signed = auth.clone();
    signed.extend_from_slice(&client_data_hash);
    let sig = pair.sign(&rng, &signed).map_err(|_| VaultError::Storage)?;
    Ok(PasskeySigned {
        authenticator_data: b64url(&auth),
        signature: b64url(sig.as_ref()),
    })
}

/// What the site is sent back after a passkey is made (base64url).
pub struct PasskeyCreated {
    /// The login it went into.
    pub item_id: String,
    pub credential_id: String,
    pub attestation_object: String,
    pub authenticator_data: String,
    pub public_key: String,
}

/// What a site checks to sign someone in (base64url).
pub struct PasskeyAssertion {
    pub credential_id: String,
    pub authenticator_data: String,
    pub signature: String,
    pub user_handle: String,
}

/// Make a passkey for `rp_id` and keep it in the open vault: in the login `login_id`
/// (its other fields untouched), or in a new login named `name` with the account and
/// the site. The private key never leaves this library.
pub fn passkey_create(
    login_id: Option<String>,
    name: String,
    rp_id: String,
    user: String,
    user_handle: String,
    now_ms: i64,
) -> Result<PasskeyCreated, VaultError> {
    let made = passkey_new(rp_id.clone())?;
    let entry = Value::Object(vec![
        ("id".into(), Value::String(made.id.clone())),
        ("rp".into(), Value::String(rp_id.clone())),
        ("user".into(), Value::String(user.clone())),
        ("handle".into(), Value::String(user_handle)),
        ("key".into(), Value::String(made.key.clone())),
        ("created".into(), Value::Int(now_ms)),
    ]);
    let item_id = save_open(|v| {
        if let Some(id) = &login_id {
            let record = v.record(id)?;
            if record.kind != kind::LOGIN {
                return Err(VaultError::Storage);
            }
            let mut raw = Zeroizing::new(Vec::new());
            v.read_item(id, &mut *raw)?;
            let mut doc = json::parse(&raw).map_err(|_| VaultError::Storage)?;
            let Value::Object(fields) = &mut doc else {
                return Err(VaultError::Storage);
            };
            match fields.iter_mut().find(|(k, _)| k == "passkeys") {
                Some((_, Value::Array(list))) => list.push(entry),
                Some((_, other)) => *other = Value::Array(vec![entry]),
                None => fields.push(("passkeys".into(), Value::Array(vec![entry]))),
            }
            let out = Zeroizing::new(json::to_vec(&doc));
            v.replace_entry(id, &record.name, &out)?;
            Ok(id.clone())
        } else {
            let doc = Value::Object(vec![
                ("v".into(), Value::Int(1)),
                ("username".into(), Value::String(user)),
                (
                    "urls".into(),
                    Value::Array(vec![Value::String(format!("https://{rp_id}"))]),
                ),
                ("passkeys".into(), Value::Array(vec![entry])),
            ]);
            let out = Zeroizing::new(json::to_vec(&doc));
            Ok(v.add_entry(kind::LOGIN, &name, &out, now_ms)?.id)
        }
    })?;
    Ok(PasskeyCreated {
        item_id,
        credential_id: made.id,
        attestation_object: made.attestation_object,
        authenticator_data: made.authenticator_data,
        public_key: made.public_key,
    })
}

/// Sign in to `rp_id` with the passkey `credential_id` of the login `item_id`; refused
/// when that passkey is not there or belongs to another site.
pub fn passkey_assert(
    item_id: String,
    credential_id: String,
    rp_id: String,
    client_data_hash: Vec<u8>,
) -> Result<PasskeyAssertion, VaultError> {
    let (key, handle) = read_open(|v| {
        let mut raw = Zeroizing::new(Vec::new());
        v.read_item(&item_id, &mut *raw)?;
        let doc = json::parse(&raw).map_err(|_| VaultError::Storage)?;
        let Value::Object(fields) = &doc else {
            return Err(VaultError::Storage);
        };
        let Some((_, Value::Array(list))) = fields.iter().find(|(k, _)| k == "passkeys") else {
            return Err(VaultError::Storage);
        };
        let s = |p: &[(String, Value)], k: &str| match p.iter().find(|(n, _)| n == k) {
            Some((_, Value::String(x))) => x.clone(),
            _ => String::new(),
        };
        for p in list {
            if let Value::Object(p) = p {
                if s(p, "id") == credential_id && s(p, "rp") == rp_id {
                    return Ok((Zeroizing::new(s(p, "key")), s(p, "handle")));
                }
            }
        }
        Err(VaultError::Storage)
    })?;
    let signed = passkey_sign(key.to_string(), rp_id, client_data_hash)?;
    Ok(PasskeyAssertion {
        credential_id,
        authenticator_data: signed.authenticator_data,
        signature: signed.signature,
        user_handle: handle,
    })
}

fn rp_hash(rp_id: &str) -> [u8; 32] {
    let d = ring::digest::digest(&ring::digest::SHA256, rp_id.as_bytes());
    let mut out = [0u8; 32];
    out.copy_from_slice(d.as_ref());
    out
}

/// rpIdHash, flags, counter, then AAGUID (zero), the id and the COSE public key.
fn made_auth_data(rp_id: &str, id: &[u8], public: &[u8]) -> Vec<u8> {
    let mut a = rp_hash(rp_id).to_vec();
    a.push(FLAGS_MADE);
    a.extend_from_slice(&[0, 0, 0, 0]);
    a.extend_from_slice(&[0u8; 16]);
    a.extend_from_slice(&(id.len() as u16).to_be_bytes());
    a.extend_from_slice(id);
    a.extend_from_slice(&cose_key(public));
    a
}

/// `{1: 2 (EC2), 3: -7 (ES256), -1: 1 (P-256), -2: x, -3: y}`, in CTAP's canonical order.
fn cose_key(public: &[u8]) -> Vec<u8> {
    let mut c = vec![0xa5, 0x01, 0x02, 0x03, 0x26, 0x20, 0x01, 0x21, 0x58, 0x20];
    c.extend_from_slice(&public[1..33]);
    c.extend_from_slice(&[0x22, 0x58, 0x20]);
    c.extend_from_slice(&public[33..65]);
    c
}

fn attestation_object(auth: &[u8]) -> Vec<u8> {
    let mut o = vec![0xa3];
    cbor_text(&mut o, "fmt");
    cbor_text(&mut o, "none");
    cbor_text(&mut o, "attStmt");
    o.push(0xa0);
    cbor_text(&mut o, "authData");
    cbor_head(&mut o, 0x40, auth.len());
    o.extend_from_slice(auth);
    o
}

fn cbor_text(o: &mut Vec<u8>, s: &str) {
    cbor_head(o, 0x60, s.len());
    o.extend_from_slice(s.as_bytes());
}

fn cbor_head(o: &mut Vec<u8>, major: u8, len: usize) {
    match len {
        0..=23 => o.push(major | len as u8),
        24..=0xff => o.extend_from_slice(&[major | 24, len as u8]),
        _ => {
            o.push(major | 25);
            o.extend_from_slice(&(len as u16).to_be_bytes());
        }
    }
}

/// SubjectPublicKeyInfo for an uncompressed P-256 point.
fn spki(public: &[u8]) -> Vec<u8> {
    const HEAD: [u8; 26] = [
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08,
        0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
    ];
    let mut s = HEAD.to_vec();
    s.extend_from_slice(public);
    s
}

const B64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

pub(crate) fn b64url(data: &[u8]) -> String {
    let mut out = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let n = chunk
            .iter()
            .enumerate()
            .fold(0u32, |n, (i, b)| n | (u32::from(*b) << (16 - 8 * i)));
        for i in 0..=chunk.len() {
            out.push(B64[((n >> (18 - 6 * i)) & 63) as usize] as char);
        }
    }
    out
}

/// Base64url, padded or not; standard base64 is taken too. None if it is neither.
pub(crate) fn from_b64url(s: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(s.len() * 3 / 4);
    let (mut acc, mut bits) = (0u32, 0u32);
    for c in s.trim_end_matches('=').bytes() {
        let v = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'-' | b'+' => 62,
            b'_' | b'/' => 63,
            _ => return None,
        };
        acc = (acc << 6) | u32::from(v);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use ring::signature::{UnparsedPublicKey, ECDSA_P256_SHA256_ASN1};

    #[test]
    fn base64url_both_ways() {
        for (raw, enc) in [
            (&b""[..], ""),
            (b"f", "Zg"),
            (b"fo", "Zm8"),
            (b"foo", "Zm9v"),
            (b"\xfb\xff", "-_8"),
        ] {
            assert_eq!(b64url(raw), enc);
            assert_eq!(from_b64url(enc).unwrap(), raw);
        }
        assert_eq!(from_b64url("Zm8=").unwrap(), b"fo");
        assert!(from_b64url("a b").is_none());
    }

    #[test]
    fn a_new_passkey_signs_what_a_site_checks() {
        let Ok(made) = passkey_new("github.com".into()) else {
            panic!("made")
        };
        let auth = from_b64url(&made.authenticator_data).unwrap();
        assert_eq!(&auth[..32], &rp_hash("github.com"));
        assert_eq!(auth[32], 0x5d);
        assert_eq!(&auth[53..55], &[0, 16]);
        assert_eq!(b64url(&auth[55..71]), made.id);
        // The attestation object carries the same authenticator data.
        let att = from_b64url(&made.attestation_object).unwrap();
        assert!(att.ends_with(&auth));
        assert_eq!(&att[..5], &[0xa3, 0x63, b'f', b'm', b't']);

        let hash = ring::digest::digest(&ring::digest::SHA256, b"{\"type\":\"webauthn.get\"}");
        let Ok(signed) = passkey_sign(
            made.key.clone(),
            "github.com".into(),
            hash.as_ref().to_vec(),
        ) else {
            panic!("signed")
        };
        let a = from_b64url(&signed.authenticator_data).unwrap();
        assert_eq!((a.len(), a[32]), (37, 0x1d));
        let mut msg = a.clone();
        msg.extend_from_slice(hash.as_ref());
        let spki = from_b64url(&made.public_key).unwrap();
        let public = UnparsedPublicKey::new(&ECDSA_P256_SHA256_ASN1, &spki[26..]);
        public
            .verify(&msg, &from_b64url(&signed.signature).unwrap())
            .unwrap();
        // The COSE key in the attested data is the same point.
        let cose = &auth[71..];
        assert_eq!(&cose[10..42], &spki[27..59]);
        assert_eq!(&cose[45..77], &spki[59..91]);

        assert!(passkey_sign(made.key, "github.com".into(), vec![0; 31]).is_err());
        assert!(passkey_sign("not a key".into(), "x".into(), vec![0; 32]).is_err());
    }
}
