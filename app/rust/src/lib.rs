pub mod api;
// The iOS AutoFill extension's C functions (its own copy of this library).
#[cfg(any(target_os = "ios", test))]
mod ext_ffi;
mod frb_generated;
mod plain_text;
mod slot;
#[cfg(any(target_os = "ios", test))]
mod totp;
