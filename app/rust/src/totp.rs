//! One-time codes (TOTP, RFC 6238) for the iOS AutoFill extension (ext_ffi.rs): the code
//! is worked out here from the item's document, so the secret stays in this library. The
//! app's own pages use lib/entries/totp.dart; the two follow the same document fields
//! (docs/adr/0009-secure-items.md): `secret` (base 32), `algo`, `digits`, `period`.

use ring::hmac;

/// The code of `secret` at `now` (seconds), or None when the secret is not base 32 or a
/// setting is out of range.
pub(crate) fn code(secret: &str, algo: &str, digits: u32, period: u64, now: u64) -> Option<String> {
    if !(6..=10).contains(&digits) || period == 0 {
        return None;
    }
    let key = base32(secret)?;
    let alg = match algo.to_ascii_uppercase().as_str() {
        "SHA256" => hmac::HMAC_SHA256,
        "SHA512" => hmac::HMAC_SHA512,
        _ => hmac::HMAC_SHA1_FOR_LEGACY_USE_ONLY,
    };
    let tag = hmac::sign(&hmac::Key::new(alg, &key), &(now / period).to_be_bytes());
    let h = tag.as_ref();
    let i = (h[h.len() - 1] & 0x0f) as usize;
    let n = u32::from_be_bytes([h[i] & 0x7f, h[i + 1], h[i + 2], h[i + 3]]);
    let n = u64::from(n) % 10u64.pow(digits);
    Some(format!("{n:0width$}", width = digits as usize))
}

/// RFC 4648 base 32, any case, spaces and padding ignored.
fn base32(s: &str) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let (mut acc, mut bits) = (0u32, 0u32);
    for c in s.bytes().filter(|c| !matches!(c, b' ' | b'-' | b'=')) {
        let v = match c.to_ascii_uppercase() {
            c @ b'A'..=b'Z' => c - b'A',
            c @ b'2'..=b'7' => c - b'2' + 26,
            _ => return None,
        };
        acc = (acc << 5) | u32::from(v);
        bits += 5;
        if bits >= 8 {
            bits -= 8;
            out.push((acc >> bits) as u8);
            acc &= (1 << bits) - 1;
        }
    }
    (!out.is_empty()).then_some(out)
}

#[cfg(test)]
mod tests {
    use super::code;

    // RFC 6238 appendix B: the ASCII secrets "12345678901234567890" (and longer).
    const SHA1: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ";
    const SHA256: &str = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA";
    const SHA512: &str =
        "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA";

    #[test]
    fn rfc_6238_vectors() {
        assert_eq!(code(SHA1, "SHA1", 8, 30, 59).unwrap(), "94287082");
        assert_eq!(code(SHA256, "SHA256", 8, 30, 59).unwrap(), "46119246");
        assert_eq!(code(SHA512, "SHA512", 8, 30, 59).unwrap(), "90693936");
        assert_eq!(code(SHA1, "sha1", 8, 30, 1111111109).unwrap(), "07081804");
        assert_eq!(code(SHA1, "SHA1", 6, 30, 59).unwrap(), "287082");
        assert_eq!(
            code("jbsw y3dp ehpk 3pxp", "SHA1", 6, 30, 0).unwrap().len(),
            6
        );
        assert!(code("not base32!", "SHA1", 6, 30, 0).is_none());
        assert!(code(SHA1, "SHA1", 5, 30, 0).is_none());
    }
}
