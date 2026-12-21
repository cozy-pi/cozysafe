//! C functions for the iOS AutoFill extension (app/ios/AutoFill). An extension gets about
//! 120 MB: no Flutter, and no password key derivation (128 MiB), so it opens a vault only
//! with the Face ID key the app shares through the App Group, and reads logins one at a
//! time, as the Android page does (lib/autofill_main.dart). Built for iOS only, into the
//! extension's own copy of this library (the app's copy is linked into the app).
//!
//! Strings go in as UTF-8 C strings and come out as JSON the caller frees with
//! [`cs_ext_free`], which wipes them first: a login's document holds its password.

use std::ffi::{c_char, CStr, CString};

use zeroize::Zeroize;

use crate::api::{passkey, run, vault};

fn out(s: String) -> *mut c_char {
    CString::new(s)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `p` is null or a NUL-terminated string that outlives the call.
unsafe fn arg(p: *const c_char) -> Option<String> {
    if p.is_null() {
        return None;
    }
    CStr::from_ptr(p).to_str().ok().map(str::to_owned)
}

/// A JSON string literal.
fn esc(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            '\n' => o.push_str("\\n"),
            '\r' => o.push_str("\\r"),
            '\t' => o.push_str("\\t"),
            c if (c as u32) < 0x20 => o.push_str(&format!("\\u{:04x}", c as u32)),
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

/// Open the vault that `key` (the Face ID key, `len` bytes) unlocks among the libraries in
/// `library_dir`'s folder: `{"id","name","topSecret"}`, or null when none opens.
///
/// # Safety
/// `library_dir` as in [`arg`]; `key` points to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn cs_ext_open(
    library_dir: *const c_char,
    key: *const u8,
    len: usize,
) -> *mut c_char {
    let Some(dir) = arg(library_dir) else {
        return std::ptr::null_mut();
    };
    if key.is_null() {
        return std::ptr::null_mut();
    }
    let key = std::slice::from_raw_parts(key, len).to_vec();
    run::start_run(run::RunMode::TopSecret, dir.clone());
    match vault::unlock_with_biometric(dir, key) {
        Ok(Some(v)) => out(format!(
            r#"{{"id":{},"name":{},"topSecret":{}}}"#,
            esc(&v.id),
            esc(&v.name),
            v.top_secret
        )),
        _ => std::ptr::null_mut(),
    }
}

/// The open vault's logins from their summary (no password, no key):
/// `[{"id","kind","name","account","hosts":[…],"passkeys":[{"rp","id","user","handle"}],
/// "otp"}]` (logins, and one-time code items), or null when no vault is open.
#[no_mangle]
pub extern "C" fn cs_ext_logins() -> *mut c_char {
    let Ok(items) = vault::list_items() else {
        return std::ptr::null_mut();
    };
    let rows: Vec<String> = items
        .iter()
        .filter(|i| (i.kind == "login" || i.kind == "otp") && i.deleted_ms.is_none())
        .map(|i| {
            let hosts: Vec<String> = i.hosts.iter().map(|h| esc(h)).collect();
            let keys: Vec<String> = i
                .passkeys
                .iter()
                .map(|p| {
                    format!(
                        r#"{{"rp":{},"id":{},"user":{},"handle":{}}}"#,
                        esc(&p.rp),
                        esc(&p.id),
                        esc(&p.user),
                        esc(&p.handle)
                    )
                })
                .collect();
            format!(
                r#"{{"id":{},"kind":{},"name":{},"account":{},"hosts":[{}],"passkeys":[{}],"otp":{}}}"#,
                esc(&i.id),
                esc(&i.kind),
                esc(&i.name),
                esc(&i.account),
                hosts.join(","),
                keys.join(","),
                i.has_otp
            )
        })
        .collect();
    out(format!("[{}]", rows.join(",")))
}

/// One login's document (`{"v":1,"username","password",…}`), or null.
///
/// # Safety
/// `id` as in [`arg`].
#[no_mangle]
pub unsafe extern "C" fn cs_ext_login(id: *const c_char) -> *mut c_char {
    let Some(id) = arg(id) else {
        return std::ptr::null_mut();
    };
    match vault::entry_json(id) {
        Ok(doc) => out(doc.json),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Make a passkey for `rp` and keep it in the login `login_id` (null: a new login named
/// `name`): `{"itemId","credentialId","attestationObject"}` (base64url), or null. The
/// private key stays in the vault (api/passkey.rs).
///
/// # Safety
/// Every pointer as in [`arg`]; `login_id` may be null.
#[no_mangle]
pub unsafe extern "C" fn cs_ext_passkey_create(
    login_id: *const c_char,
    name: *const c_char,
    rp: *const c_char,
    user: *const c_char,
    handle: *const c_char,
) -> *mut c_char {
    let (Some(name), Some(rp), Some(user), Some(handle)) =
        (arg(name), arg(rp), arg(user), arg(handle))
    else {
        return std::ptr::null_mut();
    };
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    match passkey::passkey_create(arg(login_id), name, rp, user, handle, now) {
        Ok(c) => out(format!(
            r#"{{"itemId":{},"credentialId":{},"attestationObject":{}}}"#,
            esc(&c.item_id),
            esc(&c.credential_id),
            esc(&c.attestation_object)
        )),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Sign in to `rp` with passkey `credential_id` of login `item_id`, over the system's
/// client data hash (`len` bytes): `{"authenticatorData","signature","userHandle"}`
/// (base64url), or null.
///
/// # Safety
/// Strings as in [`arg`]; `hash` points to `len` readable bytes.
#[no_mangle]
pub unsafe extern "C" fn cs_ext_passkey_assert(
    item_id: *const c_char,
    credential_id: *const c_char,
    rp: *const c_char,
    hash: *const u8,
    len: usize,
) -> *mut c_char {
    let (Some(item), Some(cred), Some(rp)) = (arg(item_id), arg(credential_id), arg(rp)) else {
        return std::ptr::null_mut();
    };
    if hash.is_null() {
        return std::ptr::null_mut();
    }
    let hash = std::slice::from_raw_parts(hash, len).to_vec();
    match passkey::passkey_assert(item, cred, rp, hash) {
        Ok(a) => out(format!(
            r#"{{"authenticatorData":{},"signature":{},"userHandle":{}}}"#,
            esc(&a.authenticator_data),
            esc(&a.signature),
            esc(&a.user_handle)
        )),
        Err(_) => std::ptr::null_mut(),
    }
}

/// The one-time code of item `id` now (a login's `otp`, or a one-time code item's own
/// fields): `{"code"}`, or null. The secret stays here.
///
/// # Safety
/// `id` as in [`arg`].
#[no_mangle]
pub unsafe extern "C" fn cs_ext_code(id: *const c_char) -> *mut c_char {
    use cs_vault::json::{self, Value};
    let Some(id) = arg(id) else {
        return std::ptr::null_mut();
    };
    let Ok(doc) = vault::entry_json(id) else {
        return std::ptr::null_mut();
    };
    let doc = zeroize::Zeroizing::new(doc.json);
    let Ok(Value::Object(top)) = json::parse(doc.as_bytes()) else {
        return std::ptr::null_mut();
    };
    let field =
        |o: &[(String, Value)], k: &str| o.iter().find(|(n, _)| n == k).map(|(_, v)| v.clone());
    // A login keeps it under "otp"; a one-time code item at the top.
    let otp = match field(&top, "otp") {
        Some(Value::Object(o)) => o,
        _ => top,
    };
    let text = |k| match field(&otp, k) {
        Some(Value::String(s)) => s,
        _ => String::new(),
    };
    let num = |k, d: u64| match field(&otp, k) {
        Some(Value::Int(n)) if n > 0 => n as u64,
        _ => d,
    };
    let secret = zeroize::Zeroizing::new(text("secret"));
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let digits = u32::try_from(num("digits", 6)).unwrap_or(6);
    match crate::totp::code(&secret, &text("algo"), digits, num("period", 30), now) {
        Some(c) => out(format!(r#"{{"code":{}}}"#, esc(&c))),
        None => std::ptr::null_mut(),
    }
}

/// A login's document with `password` set: `doc` (an existing login's, its other fields
/// untouched), or a new one with the account and the site.
fn with_password(doc: Option<&[u8]>, user: &str, password: &str, host: &str) -> Option<Vec<u8>> {
    use cs_vault::json::{self, Value};
    let mut doc = match doc {
        Some(raw) => json::parse(raw).ok()?,
        None => {
            let mut fields = vec![
                ("v".into(), Value::Int(1)),
                ("username".into(), Value::String(user.into())),
            ];
            if !host.is_empty() {
                fields.push((
                    "urls".into(),
                    Value::Array(vec![Value::String(format!("https://{host}"))]),
                ));
            }
            Value::Object(fields)
        }
    };
    let Value::Object(fields) = &mut doc else {
        return None;
    };
    match fields.iter_mut().find(|(k, _)| k == "password") {
        Some((_, v)) => *v = Value::String(password.into()),
        None => fields.push(("password".into(), Value::String(password.into()))),
    }
    Some(json::to_vec(&doc))
}

/// Save a password a site's form had (iOS 26.2): into the login `login_id` (its other
/// fields untouched), or a new login named `name` for `host`: `{"itemId"}`, or null.
///
/// # Safety
/// Every pointer as in [`arg`]; `login_id` may be null.
#[no_mangle]
pub unsafe extern "C" fn cs_ext_save_password(
    login_id: *const c_char,
    name: *const c_char,
    user: *const c_char,
    password: *const c_char,
    host: *const c_char,
) -> *mut c_char {
    use cs_vault::items::kind;
    use zeroize::Zeroizing;
    let (Some(name), Some(user), Some(password), Some(host)) =
        (arg(name), arg(user), arg(password), arg(host))
    else {
        return std::ptr::null_mut();
    };
    let password = Zeroizing::new(password);
    let login_id = arg(login_id);
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0);
    let saved = vault::save_open(|v| {
        if let Some(id) = &login_id {
            let record = v.record(id)?;
            if record.kind != kind::LOGIN {
                return Err(vault::VaultError::Storage);
            }
            let mut raw = Zeroizing::new(Vec::new());
            v.read_item(id, &mut *raw)?;
            let out = Zeroizing::new(
                with_password(Some(&raw), &user, &password, &host)
                    .ok_or(vault::VaultError::Storage)?,
            );
            v.replace_entry(id, &record.name, &out)?;
            Ok(id.clone())
        } else {
            let out = Zeroizing::new(
                with_password(None, &user, &password, &host).ok_or(vault::VaultError::Storage)?,
            );
            Ok(v.add_entry(kind::LOGIN, &name, &out, now)?.id)
        }
    });
    match saved {
        Ok(id) => out(format!(r#"{{"itemId":{}}}"#, esc(&id))),
        Err(_) => std::ptr::null_mut(),
    }
}

/// Close the open vault and wipe its keys.
#[no_mangle]
pub extern "C" fn cs_ext_lock() {
    vault::lock();
}

/// Free a string this library returned, wiping it first.
///
/// # Safety
/// `s` is null or a pointer returned by this library, not freed yet.
#[no_mangle]
pub unsafe extern "C" fn cs_ext_free(s: *mut c_char) {
    if !s.is_null() {
        CString::from_raw(s).into_bytes().zeroize();
    }
}

#[cfg(test)]
mod tests {
    use super::{esc, with_password};

    #[test]
    fn strings_are_json() {
        assert_eq!(esc(r#"a"b\c"#), r#""a\"b\\c""#);
        assert_eq!(esc("x\ny\u{1}"), "\"x\\ny\\u0001\"");
        assert_eq!(esc("Kiên"), "\"Kiên\"");
    }

    #[test]
    fn a_saved_password_keeps_the_rest_of_a_login() {
        let old = br#"{"v":1,"username":"kien","password":"old","notes":"n","passkeys":[]}"#;
        let new = with_password(Some(old), "x", "new", "github.com").unwrap();
        assert_eq!(
            String::from_utf8(new).unwrap(),
            r#"{"v":1,"username":"kien","password":"new","notes":"n","passkeys":[]}"#
        );
        let made = with_password(None, "kien", "pw", "github.com").unwrap();
        assert_eq!(
            String::from_utf8(made).unwrap(),
            r#"{"v":1,"username":"kien","urls":["https://github.com"],"password":"pw"}"#
        );
        assert!(with_password(Some(b"[]"), "a", "b", "c").is_none());
    }
}
