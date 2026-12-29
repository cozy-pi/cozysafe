//! The vault's clock for sync (docs/adr/0003-sync.md): this device's id and a hybrid
//! logical clock, both kept in the vault index.

use crate::db::Index;
use crate::Result;

/// This device's id in the vault's sync, made the first time it is asked for.
pub fn device_id(index: &Index) -> Result<String> {
    if let Some(id) = index.meta_get("device")? {
        return Ok(id);
    }
    let id = crate::hex::encode(&cs_crypto::generate_salt()[..8]);
    index.meta_set("device", &id)?;
    Ok(id)
}

/// How far past this device's own time another device's reading may move its clock: a
/// year. A clock set wrong by hours or months is followed, as before; one near the end of
/// time would otherwise leave every device's clock stuck there.
const MAX_AHEAD_MS: i64 = 365 * 24 * 60 * 60 * 1000;

/// The clock as kept here. One kept far past [`MAX_AHEAD_MS`] by an earlier version, which
/// followed anything, comes back within it.
fn last_hlc(index: &Index) -> Result<i64> {
    let last: i64 = index
        .meta_get("hlc")?
        .and_then(|v| v.parse().ok())
        .unwrap_or(0);
    // Twice: this device's own steps from the furthest allowed go on counting up.
    let far = last > furthest().saturating_add(MAX_AHEAD_MS);
    Ok(if far { furthest() } else { last })
}

fn furthest() -> i64 {
    now_ms().saturating_add(MAX_AHEAD_MS)
}

/// The next hybrid-logical-clock reading: after the wall clock, after everything this
/// device has written or seen, and after `seen` (a record being changed or merged), so a
/// phone whose clock is wrong cannot make its edits always win or always lose. A `seen`
/// too far ahead is still passed (the change must be newer than what it changes), but
/// this device's clock does not stay there.
pub fn next_hlc(index: &Index, seen: i64) -> Result<i64> {
    let own = now_ms().max(last_hlc(index)?.saturating_add(1));
    let next = own.max(seen.saturating_add(1));
    index.meta_set("hlc", &next.min(furthest()).max(own).to_string())?;
    Ok(next)
}

/// Move the clock past `seen` (a record read from another device), at most
/// [`MAX_AHEAD_MS`] ahead of this device's time.
pub fn observe_hlc(index: &Index, seen: i64) -> Result<()> {
    let seen = seen.min(furthest());
    if seen > last_hlc(index)? {
        index.meta_set("hlc", &seen.to_string())?;
    }
    Ok(())
}

pub fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    const DAY: i64 = 24 * 60 * 60 * 1000;

    #[test]
    fn a_reading_from_the_end_of_time_neither_overflows_nor_stays() {
        let dir = tempfile::tempdir().unwrap();
        let ix = Index::open(dir.path()).unwrap();
        observe_hlc(&ix, i64::MAX).unwrap();
        assert_eq!(next_hlc(&ix, i64::MAX).unwrap(), i64::MAX);
        // Other items go on with a sane clock, always moving forward.
        let a = next_hlc(&ix, 0).unwrap();
        let b = next_hlc(&ix, 0).unwrap();
        assert!(a < b && b <= furthest() + 5, "{a} {b}");
        // As kept by a version that followed anything.
        ix.meta_set("hlc", &i64::MAX.to_string()).unwrap();
        assert!(next_hlc(&ix, 0).unwrap() <= furthest() + 5);
    }

    #[test]
    fn a_clock_moderately_ahead_is_followed() {
        let dir = tempfile::tempdir().unwrap();
        let ix = Index::open(dir.path()).unwrap();
        let ahead = now_ms() + 40 * DAY;
        observe_hlc(&ix, ahead).unwrap();
        assert_eq!(next_hlc(&ix, 0).unwrap(), ahead + 1);
    }
}
