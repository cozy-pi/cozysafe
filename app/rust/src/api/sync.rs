//! Sync with a nearby device over the Wi-Fi (docs/adr/0003-sync.md). Dart asks the
//! person first, every time, naming the address; only then does it call these, and each
//! call makes the one [`Permit`] it needs. Nothing here runs unless called.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::{Condvar, Mutex};
use std::time::{Duration, Instant};

use cs_net::drive::{self, DrivePhase, DriveRemote, DriveSetup, GoogleDrive};
use cs_net::p2p::{self, PairCode};
use cs_net::Permit;
use cs_vault::sync::SyncReport;
use cs_vault::{LibraryJoin, VaultAudit, VaultSync};

use super::vault::{hold_for_sync, with_open, SyncHold, VaultError};
use crate::frb_generated::StreamSink;

/// What a session tells the screen as it goes (a flat struct: no generated Dart
/// classes needed).
pub struct SyncEvent {
    pub kind: SyncStep,
    /// [`SyncStep::Confirm`], [`SyncStep::AskRestore`], [`SyncStep::Connected`]: the
    /// number to compare on both screens.
    pub check: u16,
    /// [`SyncStep::Confirm`], [`SyncStep::AskRestore`], [`SyncStep::Connected`]: the other
    /// device's name, as it said it once proven (may be empty).
    pub name: String,
    /// [`SyncStep::Found`]: the devices with this vault seen on the Wi-Fi: their names
    /// (empty until known, only when there are several) and ids for [`p2p_pick`].
    pub peers: Vec<String>,
    pub peer_ids: Vec<String>,
    /// [`SyncStep::Done`]: items brought in, sent, deleted here, notes kept as copies.
    pub received: u32,
    pub sent: u32,
    pub removed: u32,
    pub copies: u32,
    /// While under way: items done so far and in all.
    pub done: u32,
    pub total: u32,
    /// While under way: bytes moved in this step so far, and (sending) in all, or 0.
    pub bytes: u64,
    pub bytes_total: u64,
    /// [`SyncStep::Done`] of a Google Drive sync: files of an earlier layout moved into
    /// place in Drive first (0 elsewhere).
    pub moved: u32,
    /// [`SyncStep::Done`] of a Google Drive sync: files Drive had lost or damaged (by its
    /// own checksums), sent again; and items with no good copy here to send.
    pub repaired: u32,
    pub unrepaired: u32,
    /// A failure: a short fixed code saying what went wrong ("drive-rate-limited",
    /// "io-timed-out"), for the error log and "Copy details". Never names, paths or
    /// network data. Empty otherwise.
    pub code: String,
}

#[derive(Debug)]
pub enum SyncStep {
    /// Restoring: the other device proved it takes these words (its person allows next).
    Connected,
    /// Waiting: the devices with this vault seen on the Wi-Fi changed (see `peers`).
    Found,
    /// Connected to `name`, which proved this vault: ask "Sync with …?" next to `check`.
    /// Answer with [`p2p_answer`]; both devices must say yes.
    Confirm,
    /// The person on the other device tapped Cancel.
    PeerCancelled,
    Done,
    /// By Cancel.
    Cancelled,
    /// The wait ran out before the devices paired.
    Expired,
    /// The other side is not this vault, or the connection broke (no details that
    /// could help someone guess).
    Failed,
    /// The vault locked meanwhile.
    Locked,
    /// The other device holds a different vault (it could not prove this one, or this
    /// device could not prove it to the other).
    OtherVault,
    /// The other device could not be reached (another network, gone, code closed).
    Unreachable,
    /// Host only, not the end: a device with a different vault tried and was turned away.
    Rejected,
    /// Host only, not the end: a device has just connected and is proving the vault.
    Knock,
    /// Adding a device, not the end: both codes matched; the new device's (`name`) person
    /// types the vault password next. Cancel with [`p2p_cancel`].
    Invited,
    /// Being added, not the end: type the vault password and give it with
    /// [`p2p_invite_password`]; `check` is the tries left after a wrong one (0 at first).
    AskPassword,
    /// Show the digits in `name` for the person to type on the other device (ADR 0003,
    /// point 11), not the end. Being added: 8, once the old device was found. Adding a
    /// device: 4, once the new device's 8 were typed here and matched.
    AddCode,
    /// Type the digits the other device shows and give them with [`p2p_add_code`], not
    /// the end; `check` is the tries left (3 at first). Adding a device: the new one's 8,
    /// once it connected. Being added: the old one's 4, once it took the 8.
    AskCode,
    /// Adding a device ended, on either device: a code was typed wrong three times (or
    /// someone was in the middle, or in the other device's place). Nothing crossed.
    AddWrongCode,
    /// Being added: two devices on this Wi-Fi are adding one; close one of them.
    AddSeveral,
    /// Being added: the vault password was wrong three times; the old device closed.
    AddWrongPassword,
    /// Not restored: a vault on this device already opens with that password (likely the
    /// same vault, restored before). Two vaults with one password: only one would open.
    AlreadyHere,
    /// Restored, its words kept; a Top secret vault after an everyday one in this run, so
    /// the app starts again before it opens.
    RestoredRestart,
    /// Waiting, not the end: a new device restoring with the 24 words (`name`) asks to be
    /// let in; `check` is the number its screen shows. Answer with [`p2p_answer`].
    AskRestore,
    /// Google Drive refused the sign-in (expired or withdrawn): sign in again.
    SignIn,
    /// Under way: reading the place, bringing items in, sending (see `done`, `total`).
    Checking,
    /// Before sending on a first sync: fingerprinting items that never went anywhere
    /// (`done`, `total` items).
    Preparing,
    /// Sending again files the place lost or damaged (`done`, `total` items).
    Repairing,
    /// Taking old revisions off the place, at most once a day (`done`, `total`).
    Tidying,
    Receiving,
    Sending,
    /// Taking the files of items deleted for good off the place.
    Removing,
    /// The connection dropped mid-way (the phone slept, the network went): what was
    /// done is kept, the next sync goes on from there.
    Interrupted,
    /// Restoring: the other device does not take these 24 words.
    WrongWords,
    /// Restoring: the words are right, the vault password is not.
    WrongPassword,
    /// Host: the phone restoring typed 24 words that are not this vault's.
    PeerWrongWords,
    /// Host: the phone restoring typed the wrong vault password.
    PeerWrongPassword,
    /// Host: the other phone stopped (an error or Cancel there).
    PeerStopped,
    /// Google Drive has no room left for the files to send.
    DriveFull,
    /// Google Drive, before the sync: listing what is there (`done` so far, no total).
    DriveListing,
    /// Google Drive, before the sync: making the folders files move into (`done`,
    /// `total`).
    DriveFolders,
    /// Google Drive, before the sync: moving files of an earlier layout into their
    /// folders (`done`, `total`).
    DriveMoving,
}

fn step(kind: SyncStep) -> SyncEvent {
    SyncEvent {
        kind,
        check: 0,
        name: String::new(),
        peers: Vec::new(),
        peer_ids: Vec::new(),
        received: 0,
        sent: 0,
        removed: 0,
        copies: 0,
        done: 0,
        total: 0,
        bytes: 0,
        bytes_total: 0,
        moved: 0,
        repaired: 0,
        unrepaired: 0,
        code: String::new(),
    }
}

/// A short fixed code for an error ([`SyncEvent::code`]): the core's own fixed words, or
/// the kind of an I/O error; never text that came from the network or the disk.
pub(crate) fn error_code(e: &cs_vault::Error) -> String {
    use cs_vault::Error as E;
    let code = match e {
        E::Corrupt(what) => what.to_string(),
        E::Io(io) => format!("io {:?}", io.kind()),
        E::Crypto(_) => "crypto".into(),
        E::Index(_) => "index".into(),
        E::NoSuchItem => "no such item".into(),
        E::BadBackup => "bad backup".into(),
        E::WrongSecretKey => "wrong secret key".into(),
        E::KeyChangePending => "key change pending".into(),
        _ => "other".into(),
    };
    // "io TimedOut" -> "io-timed-out"
    let mut out = String::new();
    for (i, c) in code.chars().enumerate() {
        if c == ' ' {
            out.push('-');
        } else if c.is_ascii_uppercase() {
            if i > 0 && !out.ends_with('-') {
                out.push('-');
            }
            out.push(c.to_ascii_lowercase());
        } else if c.is_ascii_alphanumeric() {
            out.push(c);
        }
    }
    out
}

/// What the waiting device shows.
pub struct Hosting {
    /// The QR's text, for networks where the other device cannot find this one.
    pub qr: String,
    /// Whether the other device can find this one on the Wi-Fi (else the QR only).
    pub findable: bool,
    pub seconds: u32,
}

/// The sealed copy the waiting host serves, removed when the session ends.
static MIRROR: Mutex<Option<PathBuf>> = Mutex::new(None);
/// What Cancel sets for one run. Each run has its own, so a run cancelled stays cancelled
/// when the next one starts (one flag for all was cleared by that start, and the run
/// before it, still on its way out, went on waiting with the vault held).
type Stop = std::sync::Arc<AtomicBool>;
static RUNS: Mutex<Vec<std::sync::Weak<AtomicBool>>> = Mutex::new(Vec::new());

/// The flag of a run starting now.
fn new_run() -> Stop {
    let stop = Stop::default();
    let mut runs = RUNS.lock().unwrap_or_else(|p| p.into_inner());
    runs.retain(|r| r.strong_count() > 0);
    runs.push(std::sync::Arc::downgrade(&stop));
    stop
}

/// Cancel: every run under way stops.
fn stop_runs() {
    let mut runs = RUNS.lock().unwrap_or_else(|p| p.into_inner());
    for run in runs.drain(..).filter_map(|r| r.upgrade()) {
        run.store(true, Ordering::Relaxed);
    }
}
/// Files a join moved into place in Drive (no screen of its own shows progress), told
/// with the result of the sync that follows it.
static JOIN_MOVED: AtomicU32 = AtomicU32::new(0);

fn report(r: SyncReport) -> SyncEvent {
    if r.waiting > 0 {
        // The sync worked, but the place did not show everything it was told to hold.
        super::errors::note("sync", "records-waiting");
        let n = r.waiting;
        super::vault::debug_line(|| format!("sync: {n} records told of are not there yet"));
    }
    SyncEvent {
        received: r.received,
        sent: r.sent,
        removed: r.removed,
        copies: r.copies,
        repaired: r.repaired,
        unrepaired: r.unrepaired,
        ..step(SyncStep::Done)
    }
}

fn progress_event(p: cs_vault::sync::SyncProgress) -> SyncEvent {
    use cs_vault::sync::SyncPhase;
    SyncEvent {
        done: p.done,
        total: p.total,
        bytes: p.bytes,
        bytes_total: p.bytes_total,
        ..step(match p.phase {
            SyncPhase::Checking => SyncStep::Checking,
            SyncPhase::Preparing => SyncStep::Preparing,
            SyncPhase::Repairing => SyncStep::Repairing,
            SyncPhase::Tidying => SyncStep::Tidying,
            SyncPhase::Receiving => SyncStep::Receiving,
            SyncPhase::Sending => SyncStep::Sending,
            SyncPhase::Removing => SyncStep::Removing,
        })
    }
}

fn setup_event(s: DriveSetup) -> SyncEvent {
    SyncEvent {
        done: s.done,
        total: s.total,
        ..step(match s.phase {
            DrivePhase::Listing => SyncStep::DriveListing,
            DrivePhase::Folders => SyncStep::DriveFolders,
            DrivePhase::Moving => SyncStep::DriveMoving,
        })
    }
}

fn failure(e: cs_vault::Error, stop: &AtomicBool) -> SyncEvent {
    let code = error_code(&e);
    let kind = match e {
        _ if stop.load(Ordering::Relaxed) => SyncStep::Cancelled,
        cs_vault::Error::Corrupt("p2p code expired") => SyncStep::Expired,
        cs_vault::Error::Corrupt("p2p cancelled") => SyncStep::Cancelled,
        cs_vault::Error::Corrupt("p2p peer cancelled") => SyncStep::PeerCancelled,
        cs_vault::Error::Corrupt("vault locked") => SyncStep::Locked,
        // The person turned the restoring device away.
        cs_vault::Error::Corrupt("p2p restore declined") => SyncStep::Cancelled,
        cs_vault::Error::Corrupt("drive not signed in") => SyncStep::SignIn,
        cs_vault::Error::Corrupt("drive full") => SyncStep::DriveFull,
        cs_vault::Error::Corrupt("p2p restore wrong words") => SyncStep::PeerWrongWords,
        cs_vault::Error::Corrupt("p2p restore wrong password") => SyncStep::PeerWrongPassword,
        cs_vault::Error::Corrupt("p2p peer stopped") => SyncStep::PeerStopped,
        cs_vault::Error::Corrupt("p2p add wrong code") => SyncStep::AddWrongCode,
        cs_vault::Error::Corrupt("p2p add several") => SyncStep::AddSeveral,
        cs_vault::Error::Corrupt("p2p invite wrong password") => SyncStep::AddWrongPassword,
        cs_vault::Error::Corrupt(
            "p2p host not proven" | "p2p joiner not proven" | "p2p too many failed tries",
        ) => SyncStep::OtherVault,
        cs_vault::Error::Io(e)
            if matches!(
                e.kind(),
                std::io::ErrorKind::ConnectionRefused
                    | std::io::ErrorKind::TimedOut
                    | std::io::ErrorKind::HostUnreachable
                    | std::io::ErrorKind::NetworkUnreachable
                    | std::io::ErrorKind::WouldBlock
            ) =>
        {
            SyncStep::Unreachable
        }
        _ => SyncStep::Failed,
    };
    // The code only where the person may want to tell us what happened.
    let told = !matches!(
        kind,
        SyncStep::Cancelled | SyncStep::PeerCancelled | SyncStep::Expired | SyncStep::Locked
    );
    if told {
        super::errors::note("sync", &code);
    }
    SyncEvent {
        code: if told { code } else { String::new() },
        ..step(kind)
    }
}

/// One line in the vault's connection log: through the sync's own hold when it has one
/// (the vault may have locked meanwhile), else through the open vault.
fn record(hold: Option<&SyncHold>, line: String) {
    match hold {
        Some(h) => {
            let _ = h.with(|v| v.log_connection(&line));
        }
        None => {
            let _ = with_open(|v| v.log_connection(&line).map_err(Into::into));
        }
    }
}

fn now_ms() -> u128 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0)
}

/// Whether this device may wait on `ip` (a home or office network address).
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_local_address(ip: String) -> bool {
    p2p::local_address(&ip)
}

/// The vault for the moments a session needs it, through the session's own hold: the
/// vault locking on this device does not stop a session under way.
#[flutter_rust_bridge::frb(ignore)]
struct Held<'a>(&'a SyncHold);

impl p2p::Access for Held<'_> {
    fn with(
        &self,
        f: &mut dyn FnMut(&cs_vault::OpenVault) -> cs_vault::Result<()>,
    ) -> cs_vault::Result<()> {
        self.0.with(|v| f(v))
    }
}

/// The device waiting now, from [`p2p_wait_start`] to [`p2p_wait_run`].
static PENDING: Mutex<Option<(p2p::Waiting, Stop)>> = Mutex::new(None);

/// The person allowed looking for their other device on the Wi-Fi where this device has
/// `ip`. Copies the vault, sealed, into `mirror` (a private folder, emptied first) and
/// opens the listener; [`p2p_wait_run`] then waits and looks. `name` is this device's
/// ("iPhone 15 Pro Max"), told to the other only once it proved the vault. A new device
/// restoring with the 24 words may ask to join; the person allows it or not
/// ([`SyncStep::AskRestore`]), and it gets the lock only until it proves the Master Key.
pub fn p2p_wait_start(ip: String, mirror: String, name: String) -> Result<Hosting, VaultError> {
    let stop = new_run();
    let permit = Permit::listen_on(&ip).ok_or(VaultError::Storage)?;
    let dir = Path::new(&mirror);
    let _ = std::fs::remove_dir_all(dir);
    std::fs::create_dir_all(dir).map_err(|_| VaultError::Storage)?;
    // With the library's words, a device restoring this vault may ask to join as well.
    let secret = super::vault::open_secret().ok();
    let prepared = with_open(|v| Ok(p2p::host_prepare(v, secret.as_ref(), &name, dir)?))?;
    *MIRROR.lock().unwrap_or_else(|p| p.into_inner()) = Some(dir.to_path_buf());
    let waiting = p2p::wait(prepared, permit, p2p::PORT)?;
    let shown = Hosting {
        qr: waiting.code.qr(),
        findable: waiting.findable(),
        seconds: p2p::WAIT_LIFETIME.as_secs() as u32,
    };
    *PENDING.lock().unwrap_or_else(|p| p.into_inner()) = Some((waiting, stop));
    Ok(shown)
}

/// "Set up a new device" (ADR 0003, point 11): like [`p2p_wait_start`], but this device
/// waits for a new device alone and answers nothing else. When one connects, it shows a
/// code and this device asks for it ([`SyncStep::AskCode`]) and compares it here, then
/// shows one to type there ([`SyncStep::AddCode`]); then the vault password is typed
/// there, and only all of it right makes this device send the 24
/// words ([`p2p_wait_run`] runs it). Returns the seconds it waits.
pub fn p2p_add_start(ip: String, mirror: String, name: String) -> Result<u32, VaultError> {
    let stop = new_run();
    *ADD_CODE.lock().unwrap_or_else(|p| p.into_inner()) = None;
    let permit = Permit::listen_on(&ip).ok_or(VaultError::Storage)?;
    let dir = Path::new(&mirror);
    let _ = std::fs::remove_dir_all(dir);
    std::fs::create_dir_all(dir).map_err(|_| VaultError::Storage)?;
    let secret = super::vault::open_secret()?;
    let prepared = with_open(|v| Ok(p2p::host_add(v, &secret, &name, dir)?))?;
    *MIRROR.lock().unwrap_or_else(|p| p.into_inner()) = Some(dir.to_path_buf());
    let waiting = p2p::wait(prepared, permit, p2p::PORT)?;
    *PENDING.lock().unwrap_or_else(|p| p.into_inner()) = Some((waiting, stop));
    Ok(p2p::ADD_LIFETIME.as_secs() as u32)
}

fn forget_mirror() {
    if let Some(dir) = MIRROR.lock().unwrap_or_else(|p| p.into_inner()).take() {
        // The copy was sealed, but it has done its job.
        let _ = std::fs::remove_dir_all(dir);
    }
}

/// The person's answer to [`SyncStep::Confirm`] or [`SyncStep::AskRestore`].
static ANSWER: Mutex<Option<bool>> = Mutex::new(None);
static ANSWERED: Condvar = Condvar::new();
/// The device the person picked among several ([`SyncStep::Found`]).
static PICK: Mutex<Option<p2p::Token>> = Mutex::new(None);

/// Sync (true) or Cancel (false); for a restoring device, Allow or Don't allow.
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_answer(yes: bool) {
    *ANSWER.lock().unwrap_or_else(|p| p.into_inner()) = Some(yes);
    ANSWERED.notify_all();
}

/// The person picked this device (an id from [`SyncEvent::peer_ids`]).
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_pick(id: String) {
    *PICK.lock().unwrap_or_else(|p| p.into_inner()) = p2p::token_from_text(&id);
}

fn picked() -> Option<p2p::Token> {
    PICK.lock().unwrap_or_else(|p| p.into_inner()).take()
}

/// Show `event` and wait for the person's answer: no answer in `limit`, Cancel, or the
/// other device saying no (`gone`) is no.
fn ask(
    sink: &StreamSink<SyncEvent>,
    stop: &AtomicBool,
    event: SyncEvent,
    limit: Duration,
    gone: &dyn Fn() -> bool,
) -> bool {
    let mut answer = ANSWER.lock().unwrap_or_else(|p| p.into_inner());
    *answer = None;
    let _ = sink.add(event);
    let until = Instant::now() + limit;
    loop {
        if let Some(a) = answer.take() {
            return a;
        }
        if stop.load(Ordering::Relaxed) || Instant::now() > until || gone() {
            return false;
        }
        answer = ANSWERED
            .wait_timeout(answer, Duration::from_millis(200))
            .unwrap_or_else(|p| p.into_inner())
            .0;
    }
}

fn found_event(peers: &[p2p::Peer]) -> SyncEvent {
    SyncEvent {
        peers: peers
            .iter()
            .map(|p| p.name.clone().unwrap_or_default())
            .collect(),
        peer_ids: peers.iter().map(|p| p2p::token_text(&p.token)).collect(),
        ..step(SyncStep::Found)
    }
}

fn named(kind: SyncStep, name: &str, check: u16) -> SyncEvent {
    SyncEvent {
        name: name.to_owned(),
        check,
        ..step(kind)
    }
}

/// Run `f` with the questions and news of a pairing going to `sink`; the other device's
/// name, once known, goes to the log.
fn with_ask<T>(
    sink: &StreamSink<SyncEvent>,
    stop: &AtomicBool,
    peer: &Mutex<String>,
    invited: bool,
    password: &dyn Fn(&str) -> bool,
    f: impl FnOnce(&p2p::Ask) -> T,
) -> T {
    let remember = |name: &str| *peer.lock().unwrap_or_else(|p| p.into_inner()) = name.to_owned();
    let confirm = |name: &str, check: u16, gone: &dyn Fn() -> bool| {
        remember(name);
        ask(
            sink,
            stop,
            named(SyncStep::Confirm, name, check),
            p2p::CONFIRM_WAIT,
            gone,
        )
    };
    let allow = |name: &str, check: u16| {
        remember(name);
        // The code typed here matched the new device's, so the person is looking at
        // both: named, and on to its password at once, no second question (Cancel ends
        // it, the socket being live).
        if invited {
            let _ = sink.add(named(SyncStep::Invited, name, 0));
            return true;
        }
        ask(
            sink,
            stop,
            named(SyncStep::AskRestore, name, check),
            p2p::ALLOW_WAIT,
            &|| false,
        )
    };
    let a = p2p::Ask {
        seen: &|seen| {
            let _ = sink.add(step(match seen {
                p2p::Seen::Knock => SyncStep::Knock,
                p2p::Seen::Rejected => SyncStep::Rejected,
            }));
        },
        found: &|peers| {
            let _ = sink.add(found_event(peers));
        },
        picked: &picked,
        confirm: &confirm,
        allow: &allow,
        password,
        code: &|left, gone| typed_code(sink, stop, left, gone),
        back: &|digits| {
            let _ = sink.add(named(SyncStep::AddCode, digits, 0));
        },
        progress: &|p| {
            let _ = sink.add(progress_event(p));
        },
    };
    f(&a)
}

/// Wait for the other device and look for it on the Wi-Fi where this device has `ip`,
/// then (both people said Sync) sync with it. The vault stays free while waiting, asking
/// and serving; the session holds it to the end, so a lock meanwhile does not cut it.
pub fn p2p_wait_run(ip: String, sink: StreamSink<SyncEvent>) {
    *PICK.lock().unwrap_or_else(|p| p.into_inner()) = None;
    let waiting = PENDING.lock().unwrap_or_else(|p| p.into_inner()).take();
    let hold = hold_for_sync();
    let peer = Mutex::new(String::new());
    let event = match (waiting, &hold) {
        (None, _) => step(SyncStep::Expired),
        (Some(_), None) => step(SyncStep::Locked),
        (Some((w, stop)), Some(h)) => {
            let invited = w.adding();
            // An invited device's password: does it open this very vault (ADR 0003, 11)?
            let opens = |pw: &str| {
                let mut yes = false;
                let _ = h.with(|v| {
                    yes = super::vault::password_opens(v, pw);
                    Ok::<_, VaultError>(())
                });
                yes
            };
            let paired = with_ask(&sink, &stop, &peer, invited, &opens, |a| {
                w.run(&Held(h), &|| Permit::scan_on(&ip), a, &stop)
            });
            match paired {
                Ok(p) => {
                    *peer.lock().unwrap_or_else(|p| p.into_inner()) = p.name.clone();
                    report(p.report)
                }
                Err(e) => failure(e, &stop),
            }
        }
    };
    forget_mirror();
    let name = peer.into_inner().unwrap_or_else(|p| p.into_inner());
    log_event(hold.as_ref(), "nearby", Some(&name), &event);
    // Locked meanwhile: the vault goes now, before the screen hears the end.
    drop(hold);
    let _ = sink.add(event);
}

/// The address a scanned code points at (for the question to the person), or none if
/// it is not a code for a device on a local network.
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_code_address(code: String) -> Option<String> {
    let c = PairCode::parse(&code)?;
    c.is_local().then(|| c.ip_text())
}

/// The person allowed connecting to the device whose QR they scanned (`name`: this
/// device's). Both people then say Sync, as when the devices find each other.
pub fn p2p_join(code: String, name: String, sink: StreamSink<SyncEvent>) {
    let stop = new_run();
    let Some(c) = PairCode::parse(&code) else {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    };
    let Some(hold) = hold_for_sync() else {
        let _ = sink.add(step(SyncStep::Locked));
        return;
    };
    let peer = Mutex::new(String::new());
    let joined = with_ask(&sink, &stop, &peer, false, &|_| false, |a| {
        p2p::join_code(&Held(&hold), Permit::connect_for(&c), &c, &name, a, &stop)
    });
    let event = match joined {
        Ok(p) => {
            *peer.lock().unwrap_or_else(|p| p.into_inner()) = p.name.clone();
            report(p.report)
        }
        Err(e) => failure(e, &stop),
    };
    let name = peer.into_inner().unwrap_or_else(|p| p.into_inner());
    log_event(Some(&hold), "nearby", Some(&name), &event);
    drop(hold);
    let _ = sink.add(event);
}

/// What came of a restore: the vault opened here the usual way, or why not.
fn restored(
    dir: &Path,
    key: cs_crypto::SecretKey,
    password: &str,
    r: cs_vault::Result<bool>,
    stop: &AtomicBool,
) -> SyncEvent {
    match r {
        // Opened the usual way, from this device's folder with the two secrets.
        Ok(true) => {
            super::vault::use_secret(dir, key);
            match super::vault::unlock(dir.to_string_lossy().into_owned(), password.to_owned()) {
                Ok(Some(_)) => step(SyncStep::Done),
                // Top secret, and this run opened an everyday vault: in, and the app starts
                // again before it opens (it said Failed before 0.2.10).
                Err(VaultError::RestartForMode) => step(SyncStep::RestoredRestart),
                _ => step(SyncStep::Failed),
            }
        }
        Ok(false) => step(SyncStep::WrongPassword),
        Err(cs_vault::Error::WrongSecretKey) => step(SyncStep::WrongWords),
        Err(e) => failure(e, stop),
    }
}

/// A new device with no vault: look on the Wi-Fi where it has `ip` (the person allowed
/// it) for a device that takes these 24 words and whose person turned "Help a new device
/// restore" on; restore its vault with the words and the vault password, once that
/// person allowed it, then sync the items in. On Done the vault is open here
/// (`open_vault_info`) and the key in use; Dart then keeps it in the keystore.
pub fn p2p_restore_nearby(
    dir: String,
    ip: String,
    words: String,
    password: String,
    name: String,
    sink: StreamSink<SyncEvent>,
) {
    let stop = new_run();
    *PICK.lock().unwrap_or_else(|p| p.into_inner()) = None;
    let password = zeroize::Zeroizing::new(password);
    let words = zeroize::Zeroizing::new(words);
    let Some(key) = cs_crypto::SecretKey::from_text(&words) else {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    };
    let Ok(dir) = super::run::library_dir(&dir) else {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    };
    if cs_vault::Library::reset_if_empty(dir).is_err() {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    }
    let peer = Mutex::new(String::new());
    let connected = |n: &str, check: u16| {
        *peer.lock().unwrap_or_else(|p| p.into_inner()) = n.to_owned();
        let _ = sink.add(named(SyncStep::Connected, n, check));
    };
    let ask = p2p::RestoreAsk {
        found: &|peers| {
            let _ = sink.add(found_event(peers));
        },
        picked: &picked,
        connected: &connected,
        progress: &|p| {
            let _ = sink.add(progress_event(p));
        },
    };
    let r = p2p::restore_nearby(
        dir,
        &|| Permit::scan_on(&ip),
        key.clone(),
        &password,
        &name,
        &ask,
        &stop,
    );
    let event = restored(dir, key, &password, r, &stop);
    // Half a restore (lock opened, items cut short) is still a vault here; the next sync
    // goes on. Nothing is left when the words or password were wrong.
    let name = peer.into_inner().unwrap_or_else(|p| p.into_inner());
    log_event(None, "restore", Some(&name), &event);
    let _ = sink.add(event);
}

/// [`p2p_restore_nearby`] with the QR of the old device (the person allowed connecting
/// to the address it names).
pub fn p2p_restore(
    dir: String,
    code: String,
    words: String,
    password: String,
    name: String,
    sink: StreamSink<SyncEvent>,
) {
    let stop = new_run();
    let password = zeroize::Zeroizing::new(password);
    let words = zeroize::Zeroizing::new(words);
    let (Some(c), Some(key)) = (
        PairCode::parse(&code),
        cs_crypto::SecretKey::from_text(&words),
    ) else {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    };
    let Ok(dir) = super::run::library_dir(&dir) else {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    };
    if cs_vault::Library::reset_if_empty(dir).is_err() {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    }
    let peer = Mutex::new(String::new());
    let r = p2p::restore(
        dir,
        Permit::connect_for(&c),
        &c,
        key.clone(),
        &password,
        &name,
        &|n, check| {
            *peer.lock().unwrap_or_else(|p| p.into_inner()) = n.to_owned();
            let _ = sink.add(named(SyncStep::Connected, n, check));
        },
        &|p| {
            let _ = sink.add(progress_event(p));
        },
    );
    let event = restored(dir, key, &password, r, &stop);
    let name = peer.into_inner().unwrap_or_else(|p| p.into_inner());
    log_event(None, "restore", Some(&name), &event);
    let _ = sink.add(event);
}

/// The password typed for [`SyncStep::AskPassword`] (None: the person stopped).
static INVITE_PASSWORD: Mutex<Option<Option<String>>> = Mutex::new(None);
static INVITE_TYPED: Condvar = Condvar::new();
/// The 24 words an invite brought, until Dart keeps them in the keystore.
static INVITE_KEY: Mutex<Option<zeroize::Zeroizing<Vec<u8>>>> = Mutex::new(None);

/// The digits typed for [`SyncStep::AskCode`] (None: the person stopped).
static ADD_CODE: Mutex<Option<Option<String>>> = Mutex::new(None);
static ADD_TYPED: Condvar = Condvar::new();

/// Ask for the code the other device shows ([`SyncStep::AskCode`], `left` tries) and wait
/// for [`p2p_add_code`]. None: the person stopped, the wait ran out, or the other device
/// went (`gone`).
fn typed_code(
    sink: &StreamSink<SyncEvent>,
    stop: &AtomicBool,
    left: u32,
    gone: &dyn Fn() -> bool,
) -> Option<zeroize::Zeroizing<String>> {
    let mut slot = ADD_CODE.lock().unwrap_or_else(|p| p.into_inner());
    *slot = None;
    let _ = sink.add(SyncEvent {
        check: left as u16,
        ..step(SyncStep::AskCode)
    });
    let until = Instant::now() + p2p::ALLOW_WAIT;
    loop {
        if let Some(answer) = slot.take() {
            return answer.map(zeroize::Zeroizing::new);
        }
        if stop.load(Ordering::Relaxed) || Instant::now() > until || gone() {
            return None;
        }
        slot = ADD_TYPED
            .wait_timeout(slot, Duration::from_millis(200))
            .unwrap_or_else(|p| p.into_inner())
            .0;
    }
}

/// The answer to [`SyncStep::AskCode`]: the digits typed, compared on this device and
/// never sent.
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_add_code(code: Option<String>) {
    *ADD_CODE.lock().unwrap_or_else(|p| p.into_inner()) = Some(code);
    ADD_TYPED.notify_all();
}

/// The answer to [`SyncStep::AskPassword`].
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_invite_password(password: Option<String>) {
    *INVITE_PASSWORD.lock().unwrap_or_else(|p| p.into_inner()) = Some(password);
    INVITE_TYPED.notify_all();
}

/// After [`p2p_add_restore`] ended Done: the 24 words it brought, once, for the
/// keystore (under the library the vault went into).
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_invite_key() -> Option<Vec<u8>> {
    INVITE_KEY
        .lock()
        .unwrap_or_else(|p| p.into_inner())
        .take()
        .map(|k| k.to_vec())
}

/// A new device with no vault in `dir` is added: it looks on the Wi-Fi where it has `ip`
/// for the device adding one, shows the code for the person to type there
/// ([`SyncStep::AddCode`]), asks for the one shown back there ([`SyncStep::AskCode`]),
/// then the vault password ([`SyncStep::AskPassword`]), and once the old device took it, gets the 24 words and the vault. On Done the vault is
/// open here and [`p2p_invite_key`] holds the words.
pub fn p2p_add_restore(dir: String, ip: String, name: String, sink: StreamSink<SyncEvent>) {
    let stop = new_run();
    *ADD_CODE.lock().unwrap_or_else(|p| p.into_inner()) = None;
    *INVITE_PASSWORD.lock().unwrap_or_else(|p| p.into_inner()) = None;
    *INVITE_KEY.lock().unwrap_or_else(|p| p.into_inner()) = None;
    let Ok(dir) = super::run::library_dir(&dir) else {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    };
    if cs_vault::Library::reset_if_empty(dir).is_err() {
        let _ = sink.add(step(SyncStep::Failed));
        return;
    }
    let peer = Mutex::new(String::new());
    // The last password typed: the vault is opened with it the usual way afterwards.
    let typed: Mutex<Option<zeroize::Zeroizing<String>>> = Mutex::new(None);
    // The password typed opens a vault here already: stopped before anything comes in.
    let clash = std::sync::atomic::AtomicBool::new(false);
    let code = |digits: &str| {
        let _ = sink.add(named(SyncStep::AddCode, digits, 0));
    };
    let back = |left: u32, gone: &dyn Fn() -> bool| typed_code(&sink, &stop, left, gone);
    let password = |left: u32| {
        let mut slot = INVITE_PASSWORD.lock().unwrap_or_else(|p| p.into_inner());
        *slot = None;
        let _ = sink.add(SyncEvent {
            check: left as u16,
            ..step(SyncStep::AskPassword)
        });
        let until = Instant::now() + p2p::ALLOW_WAIT;
        loop {
            if let Some(answer) = slot.take() {
                let pw = answer.map(zeroize::Zeroizing::new);
                if pw
                    .as_deref()
                    .is_some_and(|pw| super::vault::password_on_device(pw))
                {
                    clash.store(true, Ordering::Relaxed);
                    return None;
                }
                *typed.lock().unwrap_or_else(|p| p.into_inner()) = pw.clone();
                return pw;
            }
            if stop.load(Ordering::Relaxed) || Instant::now() > until {
                return None;
            }
            slot = INVITE_TYPED
                .wait_timeout(slot, Duration::from_millis(200))
                .unwrap_or_else(|p| p.into_inner())
                .0;
        }
    };
    let connected = |n: &str| {
        *peer.lock().unwrap_or_else(|p| p.into_inner()) = n.to_owned();
        let _ = sink.add(named(SyncStep::Connected, n, 0));
    };
    let ask = p2p::AddAsk {
        code: &code,
        back: &back,
        connected: &connected,
        password: &password,
        progress: &|p| {
            let _ = sink.add(progress_event(p));
        },
    };
    let r = p2p::restore_add(dir, &|| Permit::scan_on(&ip), &name, &ask, &stop);
    let event = match r {
        // Opened the usual way, from this device's folder with the two secrets.
        Ok(Some(key)) => {
            // The vault is here now: its words are kept whatever happens next, or it could
            // never be opened again.
            *INVITE_KEY.lock().unwrap_or_else(|p| p.into_inner()) =
                Some(zeroize::Zeroizing::new(key.as_bytes().to_vec()));
            let pw = typed.lock().unwrap_or_else(|p| p.into_inner()).take();
            super::vault::use_secret(dir, key);
            let opened = match pw {
                Some(pw) => {
                    super::vault::unlock(dir.to_string_lossy().into_owned(), pw.to_string())
                }
                None => Ok(None),
            };
            match opened {
                Ok(Some(_)) => step(SyncStep::Done),
                // Top secret, and this run opened an everyday vault: in, but the app starts
                // again before it opens (owner 2026-11-01: the screen said a network error).
                Err(VaultError::RestartForMode) => step(SyncStep::RestoredRestart),
                Ok(None) => SyncEvent {
                    code: "restored-not-opened".into(),
                    ..step(SyncStep::Failed)
                },
                Err(e) => SyncEvent {
                    code: format!("restored-open-{}", super::vault::error_word(&e)),
                    ..step(SyncStep::Failed)
                },
            }
        }
        Ok(None) if clash.load(Ordering::Relaxed) => step(SyncStep::AlreadyHere),
        Ok(None) => step(SyncStep::Cancelled),
        // The password refused here ends the run on the old device's side as well.
        Err(_) if clash.load(Ordering::Relaxed) => step(SyncStep::AlreadyHere),
        Err(e) => failure(e, &stop),
    };
    let name = peer.into_inner().unwrap_or_else(|p| p.into_inner());
    log_event(None, "restore", Some(&name), &event);
    let _ = sink.add(event);
}

/// The person allowed syncing with their Google Drive; `token` is the access token from
/// their sign-in on this device (scope `drive.file`). The run keeps its own hold on the
/// vault from start to end, so the vault locking meanwhile does not stop it; the vault
/// itself stays free while Drive is listed.
pub fn drive_sync(token: String, sink: StreamSink<SyncEvent>) {
    // One run with Drive at a time: a check for junk running waits for this, and this
    // for it.
    let _run = DRIVE_RUN.lock().unwrap_or_else(|p| p.into_inner());
    let stop = new_run();
    let token = zeroize::Zeroizing::new(token);
    let Some(hold) = hold_for_sync() else {
        let _ = sink.add(step(SyncStep::Locked));
        return;
    };
    let _ = sink.add(step(SyncStep::Checking));
    let live = DriveNow::start();
    // How long each step takes, in Debug's log (owner 2026-10-26: "Looking at Google
    // Drive" was slow after a while without syncing; the log says where the time goes).
    let started = std::time::Instant::now();
    let last = Mutex::new(String::new());
    let mark = |what: String| {
        let mut l = last.lock().unwrap_or_else(|p| p.into_inner());
        if *l != what {
            let ms = started.elapsed().as_millis();
            super::vault::debug_line(|| format!("drive: {what} from {ms} ms"));
            *l = what;
        }
    };
    let remote = GoogleDrive::new(Permit::google_drive(), token.to_string())
        .and_then(|api| {
            DriveRemote::open_with(api, &|s| {
                let e = setup_event(s);
                live.step(&e);
                mark(format!("{:?}", e.kind));
                let _ = sink.add(e);
            })
        })
        .map(|r| r.stop_on(stop.clone()));
    mark("opened".into());
    let event = match remote {
        Err(e) => drive_failure(e, &stop),
        Ok(remote) => match hold.with(|v| {
            let r = v.sync_with(&remote, &|p| {
                let e = progress_event(p);
                live.step(&e);
                mark(format!("{:?}", e.kind));
                let _ = sink.add(e);
            })?;
            // What Drive said of the heads on open, before the journals were read: kept
            // only now that the sync worked, for drive_changed to compare with.
            let _ = v.remember_heads(drive::PLACE_KEY, &remote.heads_seen(&v.id));
            Ok(r)
        }) {
            Ok(r) => SyncEvent {
                moved: remote.moved() + JOIN_MOVED.swap(0, Ordering::Relaxed),
                ..report(r)
            },
            Err(e) => drive_failure(e, &stop),
        },
    };
    mark(format!("end {:?}", event.kind));
    log_event(Some(&hold), "drive", Some("Google Drive"), &event);
    // Locked meanwhile: the vault goes now, before the screen hears the end.
    drop(hold);
    let _ = sink.add(event);
}

/// Whether another device may have written to Google Drive since the last Drive sync
/// that worked here, so the caller knows if a full [`drive_sync`] is worth running: one
/// small request listing the devices' heads (a few more the first time, or when the
/// folder moved), instead of listing the whole Drive tree. `token` as for [`drive_sync`].
///
/// `true` ("sync") on any doubt: no sync yet, the vault locked, no network, Google
/// refusing the sign-in, anything unexpected; the full sync then says what is wrong.
/// A wrong `true` only costs a sync. `false` only when every other device's head is as
/// it was before the last sync read the journals. Devices on 0.1.80 and older write no
/// head: their changes are not seen here, only by a full sync (on open and unlock, and
/// now and then). The vault is held only for two short reads, not over the network.
pub fn drive_changed(token: String) -> bool {
    let token = zeroize::Zeroizing::new(token);
    let started = Instant::now();
    let changed = (|| -> Option<bool> {
        let (vault, known) =
            with_open(|v| Ok((v.id.clone(), v.heads_seen(drive::PLACE_KEY)?))).ok()?;
        let known = known?;
        let now = GoogleDrive::new(Permit::google_drive(), token.to_string())
            .and_then(|api| drive::head_versions(&api, &vault, known.folder_id.as_deref()))
            .ok()?;
        with_open(|v| {
            if v.id != vault {
                return Ok(true); // another vault opened meanwhile
            }
            Ok(v.heads_changed(drive::PLACE_KEY, now.as_ref())?)
        })
        .ok()
    })()
    .unwrap_or(true);
    let ms = started.elapsed().as_millis();
    super::vault::debug_line(|| format!("drive: check changed={changed} in {ms} ms"));
    changed
}

/// Held by [`drive_sync`], [`drive_audit`] and [`drive_clean`] while they run: a check
/// never sees a sync half-way (files going up, the index changing), and never removes
/// a file a sync is about to rely on. Each waits for the other to end.
static DRIVE_RUN: Mutex<()> = Mutex::new(());

/// The Drive sync under way: when it started and its last step, for the Debug page to
/// show at any moment (owner 2026-11-01: a sync ran a long time and the logs, written
/// as it ends or only while debug mode was on, said nothing).
static DRIVE_NOW: Mutex<Option<(std::time::Instant, Step)>> = Mutex::new(None);

/// A [`SyncEvent`]'s step and counts, as [`drive_sync_now`] shows them.
#[flutter_rust_bridge::frb(ignore)]
#[derive(Default)]
struct Step {
    kind: String,
    done: u32,
    total: u32,
    bytes: u64,
    bytes_total: u64,
}

/// Ends [`DRIVE_NOW`] however the sync ends.
#[flutter_rust_bridge::frb(ignore)]
struct DriveNow;

impl DriveNow {
    fn start() -> DriveNow {
        *DRIVE_NOW.lock().unwrap_or_else(|p| p.into_inner()) = Some((
            std::time::Instant::now(),
            Step {
                kind: format!("{:?}", SyncStep::Checking),
                ..Step::default()
            },
        ));
        DriveNow
    }
    fn step(&self, e: &SyncEvent) {
        if let Some((_, now)) = DRIVE_NOW.lock().unwrap_or_else(|p| p.into_inner()).as_mut() {
            *now = Step {
                kind: format!("{:?}", e.kind),
                done: e.done,
                total: e.total,
                bytes: e.bytes,
                bytes_total: e.bytes_total,
            };
        }
    }
}

impl Drop for DriveNow {
    fn drop(&mut self) {
        *DRIVE_NOW.lock().unwrap_or_else(|p| p.into_inner()) = None;
    }
}

/// The Drive sync under way in one technical line ("Sending 1/2 · 35/120 MB · 84 s"),
/// or empty when none runs.
#[flutter_rust_bridge::frb(sync)]
pub fn drive_sync_now() -> String {
    let now = DRIVE_NOW.lock().unwrap_or_else(|p| p.into_inner());
    let Some((started, e)) = now.as_ref() else {
        return String::new();
    };
    let mut parts = vec![e.kind.clone()];
    if e.total > 0 {
        parts.push(format!("{}/{}", e.done, e.total));
    }
    const MB: u64 = 1 << 20;
    if e.bytes_total > 0 {
        parts.push(format!("{}/{} MB", e.bytes / MB, e.bytes_total / MB));
    } else if e.bytes > 0 {
        parts.push(format!("{} MB", e.bytes / MB));
    }
    parts.push(format!("{} s", started.elapsed().as_secs()));
    parts.join(" · ")
}

/// What the vault's folder in Google Drive holds, counted by what each file is (see
/// `cs_vault::audit::classify`); counts and bytes only, no ids or names.
pub struct DriveAudit {
    /// Items in the vault, and in Recently deleted (held ones included).
    pub items_live: u32,
    pub items_trash: u32,
    /// The vault's folders in Drive, its own included.
    pub folders: u32,
    /// Records and content of the items' current revisions.
    pub current_files: u32,
    pub current_bytes: u64,
    /// Records of older revisions (kept 30 days after they were superseded) and content
    /// only they use.
    pub old_files: u32,
    pub old_bytes: u64,
    /// Journal entries (`log/`), heads (`head/`), the lock (`lock/`).
    pub journal_files: u32,
    pub journal_bytes: u64,
    pub head_files: u32,
    pub lock_files: u32,
    /// Junk nothing can use: what [`drive_clean`] removes.
    pub orphan_files: u32,
    pub orphan_bytes: u64,
    /// Not junk for sure (an item another device made that this one has not taken yet,
    /// content being sent right now, a second copy of a file): never removed.
    pub unknown_files: u32,
    pub unknown_bytes: u64,
    /// Files of items deleted for good here that the next sync removes.
    pub deleting_files: u32,
    pub deleting_bytes: u64,
    /// The counts as one line for a log: "items 98 (3 in trash) · folders 170 · current
    /// 290 (1.2 GB) · old 210 (4.1 MB) · journal 140 · heads 2 · locks 1 · orphans 37
    /// (80.0 MB) · unknown 0 · deleting 0".
    pub summary: String,
}

impl From<&cs_vault::audit::PlaceAudit> for DriveAudit {
    fn from(a: &cs_vault::audit::PlaceAudit) -> Self {
        DriveAudit {
            items_live: a.items_live,
            items_trash: a.items_trash,
            folders: a.folders,
            current_files: a.current.files,
            current_bytes: a.current.bytes,
            old_files: a.old.files,
            old_bytes: a.old.bytes,
            journal_files: a.journal.files,
            journal_bytes: a.journal.bytes,
            head_files: a.heads.files,
            lock_files: a.locks.files,
            orphan_files: a.orphans.files,
            orphan_bytes: a.orphans.bytes,
            unknown_files: a.unknown.files,
            unknown_bytes: a.unknown.bytes,
            deleting_files: a.deleting.files,
            deleting_bytes: a.deleting.bytes,
            summary: a.summary(),
        }
    }
}

/// The open vault's id and what it knows of its items in Drive: one short look, the
/// vault is not held over the network.
fn drive_knowledge() -> Result<(String, cs_vault::audit::PlaceKnowledge), VaultError> {
    with_open(|v| Ok((v.id.clone(), v.place_knowledge(drive::PLACE_KEY)?)))
}

/// Check the open vault's folder in Google Drive for junk: one listing of the app's
/// files (names, sizes, when made), nothing downloaded, nothing changed. `token` as for
/// [`drive_sync`]; the person allowed Drive for the app already. Waits for a sync with
/// Drive running here to end first. Errors: [`VaultError::Locked`] when no vault is
/// open, [`VaultError::Storage`] for Drive or the network (the error log says which).
pub fn drive_audit(token: String) -> Result<DriveAudit, VaultError> {
    let _run = DRIVE_RUN.lock().unwrap_or_else(|p| p.into_inner());
    let token = zeroize::Zeroizing::new(token);
    let started = Instant::now();
    let (vault, known) = drive_knowledge()?;
    let api = GoogleDrive::new(Permit::google_drive(), token.to_string())?;
    let checked = drive::check_vault(&api, &vault, &known, now_ms() as i64)?;
    let audit = DriveAudit::from(&checked.audit);
    let ms = started.elapsed().as_millis();
    super::vault::debug_line(|| format!("drive: check {} in {ms} ms", audit.summary));
    Ok(audit)
}

/// Remove from Google Drive what [`drive_audit`] counts as orphans, and nothing else:
/// worked out again here from a fresh listing (never from a list handed in), then
/// deleted in batches. How many files went. Waits for a sync with Drive running here to
/// end first; errors as for [`drive_audit`].
pub fn drive_clean(token: String) -> Result<u32, VaultError> {
    let _run = DRIVE_RUN.lock().unwrap_or_else(|p| p.into_inner());
    let token = zeroize::Zeroizing::new(token);
    let started = Instant::now();
    let (vault, known) = drive_knowledge()?;
    let api = GoogleDrive::new(Permit::google_drive(), token.to_string())?;
    let removed = drive::clean_vault(&api, &vault, &known, now_ms() as i64)?;
    let ms = started.elapsed().as_millis();
    super::vault::debug_line(|| format!("drive: cleaned {removed} files in {ms} ms"));
    Ok(removed)
}

/// Delete every file of vault `vault_id` from Google Drive (the person chose to, when
/// deleting the vault here or from Sync). How many files went. Another device that still
/// holds the vault may send it up again. Waits for a sync with Drive running here to end
/// first. Errors: [`VaultError::Storage`] for Drive or the network.
pub fn drive_delete_vault(token: String, vault_id: String) -> Result<u32, VaultError> {
    let _run = DRIVE_RUN.lock().unwrap_or_else(|p| p.into_inner());
    let token = zeroize::Zeroizing::new(token);
    let api = GoogleDrive::new(Permit::google_drive(), token.to_string())?;
    let removed = drive::delete_vault(&api, &vault_id)?;
    // Syncing again later sends everything, in a new journal numbered from 1: a device
    // joining from Drive gets the whole vault, and one that read the old journal does not
    // take the new entries for ones it has read. (A vault not open here finds out at its
    // next sync that its journal is gone.)
    let _ = with_open(|v| {
        if v.id == vault_id {
            v.restart_journal(drive::PLACE_KEY)?;
        }
        Ok(())
    });
    super::vault::debug_line(|| format!("drive: deleted a vault, {removed} files"));
    Ok(removed)
}

/// A dropped connection mid-way is an interruption (nothing lost), not a failure.
fn drive_failure(e: cs_vault::Error, stop: &AtomicBool) -> SyncEvent {
    match e {
        cs_vault::Error::Corrupt("drive cancelled") => step(SyncStep::Cancelled),
        cs_vault::Error::Io(_) => step(SyncStep::Interrupted),
        e => failure(e, stop),
    }
}

/// What came of joining a vault from Google Drive on this device.
pub enum JoinOutcome {
    /// The vault is open here, its items synced in.
    Joined,
    /// Nothing of Cozy Safe in this Google account's Drive.
    NoVault,
    /// The 24 words are not this vault's (or are not 24 valid words).
    WrongWords,
    WrongPassword,
    /// Google asks to sign in again.
    SignIn,
    /// The network or Drive failed.
    Failed,
    /// In, its words to keep; a Top secret vault after an everyday one in this run, so
    /// the app starts again before it opens (and syncs its items in then).
    Restart,
}

pub struct JoinResult {
    pub outcome: JoinOutcome,
    pub vault: Option<super::vault::VaultInfo>,
}

fn join_result(outcome: JoinOutcome) -> JoinResult {
    JoinResult {
        outcome,
        vault: None,
    }
}

/// A new device with no vault: open the one kept in this Google account's Drive with
/// the 24 words and the vault password (no backup file), then sync its items in. The
/// person allowed the connection; `token` comes from their sign-in. On success the key
/// is in use here; Dart then keeps it in the keystore.
pub fn drive_join(dir: String, token: String, words: String, password: String) -> JoinResult {
    let password = zeroize::Zeroizing::new(password);
    let words = zeroize::Zeroizing::new(words);
    let token = zeroize::Zeroizing::new(token);
    let Some(key) = cs_crypto::SecretKey::from_text(&words) else {
        return join_result(JoinOutcome::WrongWords);
    };
    // Its screen shows a busy button, not steps: what opening moved is told with the
    // result of the sync that follows.
    JOIN_MOVED.store(0, Ordering::Relaxed);
    let remote = match GoogleDrive::new(Permit::google_drive(), token.to_string())
        .and_then(|api| DriveRemote::open_with(api, &|_| {}))
    {
        Ok(r) => r,
        Err(cs_vault::Error::Corrupt("drive not signed in")) => {
            return join_result(JoinOutcome::SignIn)
        }
        Err(_) => return join_result(JoinOutcome::Failed),
    };
    let ids = remote.vault_ids();
    if ids.is_empty() {
        return join_result(JoinOutcome::NoVault);
    }
    let Ok(dir) = super::run::library_dir(&dir) else {
        return join_result(JoinOutcome::Failed);
    };
    if cs_vault::Library::reset_if_empty(dir).is_err() {
        return join_result(JoinOutcome::Failed);
    }
    let empty = super::vault::empty_before(dir);
    // Several vaults may share the Drive folder: the two secrets say which one.
    match cs_vault::Library::join_any(dir, &remote, &ids, key.clone(), &password) {
        Ok(Some(_)) => {}
        Ok(None) => return join_result(JoinOutcome::WrongPassword),
        Err(cs_vault::Error::WrongSecretKey) => return join_result(JoinOutcome::WrongWords),
        Err(_) => return join_result(JoinOutcome::Failed),
    }
    // Opened the usual way, from this device's folder with the two secrets; the items
    // come next, through drive_sync, with progress on screen.
    super::vault::use_secret(dir, key);
    if empty {
        super::vault::note_restored(dir);
    }
    match super::vault::unlock(dir.to_string_lossy().into_owned(), password.to_string()) {
        Ok(Some(vault)) => {
            JOIN_MOVED.store(remote.moved(), Ordering::Relaxed);
            JoinResult {
                outcome: JoinOutcome::Joined,
                vault: Some(vault),
            }
        }
        Err(VaultError::RestartForMode) => join_result(JoinOutcome::Restart),
        _ => join_result(JoinOutcome::Failed),
    }
}

/// Stop waiting, or end the session under way.
#[flutter_rust_bridge::frb(sync)]
pub fn p2p_cancel() {
    stop_runs();
    PENDING.lock().unwrap_or_else(|p| p.into_inner()).take();
    forget_mirror();
    p2p::cancel_live();
}

/// One log line: `<ms>|<nearby|restore|drive>|<the other device's name, or ->|<ok|cancelled|expired|failed|…>|<received>|<sent>`.
/// Lines from before 0.1.73 say `host` or `join` and an address.
fn log_event(hold: Option<&SyncHold>, side: &str, peer: Option<&str>, event: &SyncEvent) {
    // A name from the other device: cleaned (no `|`, no control characters) again here.
    let peer = peer.map(p2p::clean_name).filter(|p| !p.is_empty());
    let peer = peer.as_deref().unwrap_or("-");
    let outcome = match event.kind {
        SyncStep::Done => "ok",
        SyncStep::Cancelled => "cancelled",
        SyncStep::Expired => "expired",
        SyncStep::PeerCancelled => "cancelled",
        SyncStep::Connected
        | SyncStep::Found
        | SyncStep::Confirm
        | SyncStep::Rejected
        | SyncStep::Knock
        | SyncStep::AskRestore
        | SyncStep::Invited
        | SyncStep::AskPassword
        | SyncStep::AddCode
        | SyncStep::AskCode
        | SyncStep::Checking
        | SyncStep::Preparing
        | SyncStep::Repairing
        | SyncStep::Tidying
        | SyncStep::Receiving
        | SyncStep::Sending
        | SyncStep::Removing
        | SyncStep::DriveListing
        | SyncStep::DriveFolders
        | SyncStep::DriveMoving => return,
        SyncStep::Interrupted => "interrupted",
        SyncStep::OtherVault => "othervault",
        SyncStep::AddWrongCode => "wrongcode",
        SyncStep::AddSeveral => "several",
        SyncStep::AddWrongPassword => "wrongpassword",
        SyncStep::AlreadyHere => "alreadyhere",
        SyncStep::RestoredRestart => "ok",
        SyncStep::Unreachable => "unreachable",
        SyncStep::SignIn
        | SyncStep::Failed
        | SyncStep::Locked
        | SyncStep::WrongWords
        | SyncStep::WrongPassword
        | SyncStep::PeerWrongWords
        | SyncStep::PeerWrongPassword
        | SyncStep::PeerStopped
        | SyncStep::DriveFull => "failed",
    };
    let (received, sent) = (event.received, event.sent);
    record(
        hold,
        format!("{}|{side}|{peer}|{outcome}|{received}|{sent}", now_ms()),
    );
}

/// The connections this vault made, newest first, in [`log_event`]'s format.
pub fn connection_log() -> Result<Vec<String>, VaultError> {
    with_open(|v| Ok(v.connection_log()?))
}

/// A QR code as rows of dark (true) and light modules, `size` × `size`.
pub struct QrMatrix {
    pub size: u32,
    pub dark: Vec<bool>,
}

#[flutter_rust_bridge::frb(sync)]
pub fn qr_matrix(text: String) -> Option<QrMatrix> {
    let code =
        qrcode::QrCode::with_error_correction_level(text.as_bytes(), qrcode::EcLevel::M).ok()?;
    let size = code.width() as u32;
    let dark = code
        .to_colors()
        .into_iter()
        .map(|c| c == qrcode::Color::Dark)
        .collect();
    Some(QrMatrix { size, dark })
}

/// Read a QR from a camera frame's brightness plane (`width` × `height`, `stride` bytes
/// a row). Only Cozy Safe pairing codes come back.
pub fn qr_read(luma: Vec<u8>, width: u32, height: u32, stride: u32) -> Option<String> {
    let (w, h, stride) = (width as usize, height as usize, stride as usize);
    if luma.len() < stride * h.saturating_sub(1) + w {
        return None;
    }
    let mut img = rqrr::PreparedImage::prepare_from_greyscale(w, h, |x, y| luma[y * stride + x]);
    img.detect_grids()
        .into_iter()
        .filter_map(|g| g.decode().ok().map(|(_, text)| text))
        .find(|t| PairCode::parse(t).is_some())
}

/// Read a two-factor setup QR code (ADR 0009) from a brightness plane (a camera frame,
/// or a picked picture turned to grey in memory): an `otpauth://` link when one is seen,
/// else the first QR code's text, so the screen can say it is not a setup code. Nothing
/// is kept.
pub fn qr_read_text(luma: Vec<u8>, width: u32, height: u32, stride: u32) -> Option<String> {
    let (w, h, stride) = (width as usize, height as usize, stride as usize);
    if w == 0 || h == 0 || stride < w || luma.len() < stride * (h - 1) + w {
        return None;
    }
    let mut img = rqrr::PreparedImage::prepare_from_greyscale(w, h, |x, y| luma[y * stride + x]);
    let texts: Vec<String> = img
        .detect_grids()
        .into_iter()
        .filter_map(|g| g.decode().ok().map(|(_, text)| text))
        .collect();
    let otp = texts.iter().position(|t| {
        t.get(..10)
            .is_some_and(|p| p.eq_ignore_ascii_case("otpauth://"))
    });
    otp.or(if texts.is_empty() { None } else { Some(0) })
        .map(|i| texts[i].clone())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// `text` drawn as a camera would see it: 4 pixels a module, a light margin.
    fn photo(text: &str) -> (Vec<u8>, u32) {
        let m = qr_matrix(text.to_owned()).expect("fits a QR");
        let (scale, margin) = (4usize, 16usize);
        let side = m.size as usize * scale + 2 * margin;
        let mut luma = vec![255u8; side * side];
        for y in 0..m.size as usize {
            for x in 0..m.size as usize {
                if m.dark[y * m.size as usize + x] {
                    for dy in 0..scale {
                        let row = (margin + y * scale + dy) * side;
                        for dx in 0..scale {
                            luma[row + margin + x * scale + dx] = 0;
                        }
                    }
                }
            }
        }
        (luma, side as u32)
    }

    #[test]
    fn the_camera_reads_pairing_codes_only() {
        let code = PairCode::parse("4K9M2Q-7XWB3H-NTD8RF").map(|c| c.qr());
        // The QR invite of 0.2.2–0.2.7: no longer taken.
        let invite = "cozysafe:invite:1:R2M021DTSW0G40R40M3GE1R70W3GE1R70W3GE1R70W3G".to_owned();
        let (luma, side) = photo(&invite);
        assert_eq!(qr_read(luma, side, side, side), None);
        for text in code.iter() {
            let (luma, side) = photo(text);
            assert_eq!(
                qr_read(luma, side, side, side).as_deref(),
                Some(text.as_str())
            );
        }
        let (luma, side) = photo("https://example.com");
        assert_eq!(qr_read(luma, side, side, side), None);
    }

    #[test]
    fn a_two_factor_qr_is_read_as_text() {
        let link = "otpauth://totp/Acme:na@example.com?secret=JBSWY3DPEHPK3PXP&issuer=Acme";
        let (luma, side) = photo(link);
        assert_eq!(qr_read_text(luma, side, side, side).as_deref(), Some(link));
        // Anything else comes back too, for the screen to say it is not a setup code.
        let (luma, side) = photo("https://example.com");
        assert_eq!(
            qr_read_text(luma, side, side, side).as_deref(),
            Some("https://example.com")
        );
        // A blank picture, a short buffer, a bad stride: nothing.
        assert_eq!(qr_read_text(vec![255; 64 * 64], 64, 64, 64), None);
        assert_eq!(qr_read_text(vec![0; 10], 64, 64, 64), None);
        assert_eq!(qr_read_text(vec![0; 64 * 64], 64, 64, 10), None);
        assert_eq!(qr_read_text(Vec::new(), 0, 0, 0), None);
    }

    #[test]
    fn error_codes_are_short_fixed_words() {
        let io = |k| cs_vault::Error::Io(std::io::Error::from(k));
        // lib/sync/progress.dart tells the person to update both devices on this one.
        assert_eq!(
            error_code(&cs_vault::Error::Corrupt("p2p add old version")),
            "p2p-add-old-version"
        );
        assert_eq!(
            error_code(&cs_vault::Error::Corrupt("sync needs newer app")),
            "sync-needs-newer-app"
        );
        assert_eq!(
            error_code(&cs_vault::Error::Corrupt("drive rate limited")),
            "drive-rate-limited"
        );
        assert_eq!(
            error_code(&io(std::io::ErrorKind::TimedOut)),
            "io-timed-out"
        );
        assert_eq!(
            error_code(&io(std::io::ErrorKind::ConnectionRefused)),
            "io-connection-refused"
        );
        assert_eq!(
            error_code(&cs_vault::Error::Index("a path /x/y".into())),
            "index"
        );
        assert_eq!(
            error_code(&cs_vault::Error::Corrupt(
                "another vault uses this Recovery Key"
            )),
            "another-vault-uses-this-recovery-key"
        );
    }

    #[test]
    fn a_full_drive_is_its_own_step_with_its_code() {
        let e = failure(
            cs_vault::Error::Corrupt("drive full"),
            &AtomicBool::new(false),
        );
        assert!(matches!(e.kind, SyncStep::DriveFull));
        assert_eq!(e.code, "drive-full");
        // A cancel is not a fault: no code.
        assert!(failure(
            cs_vault::Error::Corrupt("p2p cancelled"),
            &AtomicBool::new(false)
        )
        .code
        .is_empty());
    }

    #[test]
    fn a_cancelled_run_stays_cancelled_when_another_starts() {
        let first = new_run();
        stop_runs();
        let second = new_run();
        assert!(first.load(Ordering::Relaxed));
        assert!(!second.load(Ordering::Relaxed));
        stop_runs();
        assert!(second.load(Ordering::Relaxed));
    }
}
