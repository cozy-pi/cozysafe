//! Where the open vault lives in memory, and the handle a sync keeps on it through a
//! lock (owner 2026-10-26: "even if the vault locks, the sync must keep running").
//!
//! The UI reaches the vault only through the slot. Locking empties the slot at once,
//! even while a sync works with the vault: the sync keeps its own [`Hold`], which no UI
//! call can reach, and the vault is dropped (its keys wiped) the moment that hold ends.
//! Opening the same vault again while the sync still runs puts the held one back, so
//! there is never a second copy writing the same index.
//!
//! Locking comes in two steps, so that text not written yet is not lost and nothing
//! stays readable meanwhile: [`Slot::begin_close`] takes the vault out of the UI's reach at
//! once (no read, no change) and leaves only [`Slot::save`] a way to it, for what was
//! typed before the lock; [`Slot::end_close`] ends that. A save already under way keeps
//! the vault until it is written, as a sync does.

use std::sync::{Arc, Mutex, MutexGuard, Weak};

/// What the slot needs to know of the vault it keeps.
pub(crate) trait Kept {
    /// What the UI reads without waiting for a sync to let go: plain facts, no secrets.
    type Glance: Clone;
    fn id(&self) -> &str;
    fn glance(&self) -> Self::Glance;
    /// A second handle on the same vault that only reads, for the UI to open and list
    /// items while a sync works with the vault; None if it cannot be made (the UI then
    /// waits for the vault as before).
    fn reader(&self) -> Option<Self>
    where
        Self: Sized;
}

struct Entry<V: Kept> {
    id: String,
    vault: Arc<Mutex<V>>,
    /// [`Kept::reader`] of `vault`, dropped (keys wiped) with the entry on lock.
    reader: Option<Arc<Mutex<V>>>,
    glance: V::Glance,
}

pub(crate) struct Slot<V: Kept> {
    /// The vault the UI may use; empty while locked.
    open: Mutex<Option<Entry<V>>>,
    /// The vault being locked: only [`Slot::save`] reaches it ([`Slot::begin_close`]).
    closing: Mutex<Option<Arc<Mutex<V>>>>,
    /// The vaults a running sync or save holds (their ids), to hand back if one opens
    /// again meanwhile.
    held: Mutex<Held<V>>,
}

type Held<V> = Vec<(String, Weak<Mutex<V>>)>;

fn lock<T>(m: &Mutex<T>) -> MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|p| p.into_inner())
}

impl<V: Kept> Slot<V> {
    pub(crate) const fn new() -> Self {
        Slot {
            open: Mutex::new(None),
            closing: Mutex::new(None),
            held: Mutex::new(Vec::new()),
        }
    }

    /// Put a vault just opened in the UI's reach. If a sync still running behind the lock
    /// holds this same vault, that one comes back instead and `vault` is dropped.
    pub(crate) fn put(&self, vault: V) -> V::Glance {
        let glance = vault.glance();
        let id = vault.id().to_owned();
        let reader = vault.reader().map(|r| Arc::new(Mutex::new(r)));
        let held = lock(&self.held)
            .iter()
            .filter(|(held_id, _)| *held_id == id)
            .find_map(|(_, w)| w.upgrade());
        let vault = match held {
            Some(shared) => {
                drop(vault);
                shared
            }
            None => Arc::new(Mutex::new(vault)),
        };
        let old = lock(&self.open).replace(Entry {
            id,
            vault,
            reader,
            glance: glance.clone(),
        });
        drop(old);
        glance
    }

    /// Lock: the UI can no longer reach the vault. Nobody else holding it, it is dropped
    /// now; a running sync's [`Hold`] keeps it until the sync ends.
    pub(crate) fn clear(&self) {
        let old = lock(&self.open).take();
        drop(old);
    }

    /// Lock, first step: no read and no change reaches the vault from here on, only
    /// [`Slot::save`], until [`Slot::end_close`].
    pub(crate) fn begin_close(&self) {
        // The slot stays taken until the vault is in `closing`: a save asked for meanwhile
        // must find it in one or the other.
        let mut open = lock(&self.open);
        let Some(old) = open.take() else {
            return;
        };
        self.note_held(&old.id, &old.vault);
        let before = lock(&self.closing).replace(old.vault);
        drop(open);
        // The reader goes now, its keys wiped.
        drop(old.reader);
        drop(before);
    }

    /// Lock, last step: what was typed before the lock is written (or failed). The vault
    /// is dropped unless a sync or a save under way still holds it, or it is open again.
    pub(crate) fn end_close(&self) {
        let old = lock(&self.closing).take();
        drop(old);
    }

    /// Run `f`, a write of what the person made, with the vault being locked if there is
    /// one, else the open one. Unlike [`Slot::with`], a call that waited for a sync and
    /// finds the vault locked meanwhile still writes: the vault stays, out of the UI's
    /// reach, until it has.
    pub(crate) fn save<T>(&self, f: impl FnOnce(&V) -> T) -> Option<T> {
        let shared = {
            let open = lock(&self.open);
            let closing = lock(&self.closing).clone();
            match (closing, open.as_ref()) {
                (Some(v), _) => v,
                (None, Some(e)) => {
                    self.note_held(&e.id, &e.vault);
                    e.vault.clone()
                }
                (None, None) => return None,
            }
        };
        let v = lock(&shared);
        Some(f(&v))
    }

    /// Remember that `vault` may outlive the lock; the ones gone are forgotten.
    fn note_held(&self, id: &str, vault: &Arc<Mutex<V>>) {
        let mut held = lock(&self.held);
        held.retain(|(_, w)| w.strong_count() > 0 && !std::ptr::eq(w.as_ptr(), Arc::as_ptr(vault)));
        held.push((id.to_owned(), Arc::downgrade(vault)));
    }

    /// Whether vault `id` is open now or still held by a running sync behind the lock: it
    /// must not be deleted then.
    pub(crate) fn in_use(&self, id: &str) -> bool {
        self.open_id().as_deref() == Some(id)
            || lock(&self.held)
                .iter()
                .any(|(held, w)| held == id && w.strong_count() > 0)
    }

    /// The id of the vault open now.
    pub(crate) fn open_id(&self) -> Option<String> {
        lock(&self.open).as_ref().map(|e| e.id.clone())
    }

    fn current(&self) -> Option<Arc<Mutex<V>>> {
        lock(&self.open).as_ref().map(|e| e.vault.clone())
    }

    fn is_current(&self, shared: &Arc<Mutex<V>>) -> bool {
        lock(&self.open)
            .as_ref()
            .is_some_and(|e| Arc::ptr_eq(&e.vault, shared))
    }

    /// Run `f` with the open vault; None when locked. A call that waited for a sync to
    /// let go and finds the vault locked meanwhile gets None too.
    pub(crate) fn with<T>(&self, f: impl FnOnce(&V) -> T) -> Option<T> {
        let shared = self.current()?;
        let v = lock(&shared);
        if !self.is_current(&shared) {
            return None;
        }
        Some(f(&v))
    }

    /// [`Slot::with`] for a call that only reads: through the reader, so it does not wait
    /// for a sync working with the vault. Without a reader it is [`Slot::with`].
    pub(crate) fn read<T>(&self, f: impl FnOnce(&V) -> T) -> Option<T> {
        let reader = lock(&self.open).as_ref()?.reader.clone();
        let Some(reader) = reader else {
            return self.with(f);
        };
        let r = lock(&reader);
        // Locked (or another vault opened) while it waited for another read.
        let still = lock(&self.open)
            .as_ref()
            .and_then(|e| e.reader.as_ref())
            .is_some_and(|cur| Arc::ptr_eq(cur, &reader));
        if !still {
            return None;
        }
        Some(f(&r))
    }

    /// [`Slot::with`] for a change to what [`Kept::glance`] shows (PIN, Face ID, name…).
    pub(crate) fn change<T>(&self, f: impl FnOnce(&mut V) -> T) -> Option<T> {
        let shared = self.current()?;
        let mut v = lock(&shared);
        if !self.is_current(&shared) {
            return None;
        }
        let out = f(&mut v);
        let glance = v.glance();
        if let Some(e) = lock(&self.open)
            .as_mut()
            .filter(|e| Arc::ptr_eq(&e.vault, &shared))
        {
            e.glance = glance;
        }
        Some(out)
    }

    /// What the UI shows of the open vault, without waiting: fresh when the vault is
    /// free, as of its last change while a sync works with it.
    pub(crate) fn glance(&self) -> Option<V::Glance> {
        let (shared, cached) = {
            let g = lock(&self.open);
            let e = g.as_ref()?;
            (e.vault.clone(), e.glance.clone())
        };
        let fresh = shared.try_lock().ok().map(|v| v.glance());
        Some(fresh.unwrap_or(cached))
    }

    /// A handle on the open vault for a sync, from its start to its end, that the lock
    /// does not take away. None when locked.
    pub(crate) fn hold(&self) -> Option<Hold<'_, V>> {
        let (id, vault) = {
            let g = lock(&self.open);
            let e = g.as_ref()?;
            (e.id.clone(), e.vault.clone())
        };
        self.note_held(&id, &vault);
        Some(Hold {
            vault,
            slot: std::marker::PhantomData,
        })
    }
}

/// A running sync's own handle on the vault (see the module). Dropping it ends the hold;
/// the vault goes with it unless it is open in the UI.
pub(crate) struct Hold<'a, V: Kept> {
    vault: Arc<Mutex<V>>,
    slot: std::marker::PhantomData<&'a Slot<V>>,
}

impl<V: Kept> Hold<'_, V> {
    /// Run `f` with the held vault, locked or not.
    pub(crate) fn with<T>(&self, f: impl FnOnce(&V) -> T) -> T {
        f(&lock(&self.vault))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc;
    use std::thread;

    /// A stand-in vault that counts how many copies are alive and what was written.
    struct Fake {
        id: String,
        alive: Arc<AtomicUsize>,
        writes: Arc<AtomicUsize>,
        /// Whether it gives a reader (a copy counted in `alive` too).
        reads: bool,
    }

    impl Fake {
        fn new(id: &str, alive: &Arc<AtomicUsize>, writes: &Arc<AtomicUsize>) -> Self {
            alive.fetch_add(1, Ordering::SeqCst);
            Fake {
                id: id.to_owned(),
                alive: alive.clone(),
                writes: writes.clone(),
                reads: false,
            }
        }
        fn reading(mut self) -> Self {
            self.reads = true;
            self
        }
        fn write(&self) {
            self.writes.fetch_add(1, Ordering::SeqCst);
        }
    }

    impl Drop for Fake {
        fn drop(&mut self) {
            self.alive.fetch_sub(1, Ordering::SeqCst);
        }
    }

    impl Kept for Fake {
        type Glance = String;
        fn id(&self) -> &str {
            &self.id
        }
        fn glance(&self) -> String {
            self.id.clone()
        }
        fn reader(&self) -> Option<Self> {
            self.reads
                .then(|| Fake::new(&self.id, &self.alive, &self.writes))
        }
    }

    fn counters() -> (Arc<AtomicUsize>, Arc<AtomicUsize>) {
        (Arc::new(AtomicUsize::new(0)), Arc::new(AtomicUsize::new(0)))
    }

    /// A sync on another thread: holds the vault, writes once, waits for `go`, writes
    /// again, ends.
    fn sync_thread(
        slot: &'static Slot<Fake>,
        started: mpsc::Sender<()>,
        go: mpsc::Receiver<()>,
    ) -> thread::JoinHandle<bool> {
        thread::spawn(move || {
            let Some(hold) = slot.hold() else {
                return false;
            };
            hold.with(Fake::write);
            started.send(()).unwrap();
            go.recv().unwrap();
            hold.with(Fake::write);
            true
        })
    }

    #[test]
    fn a_sync_finishes_behind_the_lock_and_the_vault_goes_with_it() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        let (started_tx, started) = mpsc::channel();
        let (go, go_rx) = mpsc::channel();
        let sync = sync_thread(&SLOT, started_tx, go_rx);
        started.recv().unwrap();

        SLOT.clear();
        // Locked for the UI: nothing reads, nothing changes, nothing to glance at.
        assert!(SLOT.with(|_| ()).is_none());
        assert!(SLOT.change(|_| ()).is_none());
        assert!(SLOT.glance().is_none());
        assert!(SLOT.open_id().is_none());
        assert!(SLOT.hold().is_none());
        // ...but the sync still has it.
        assert_eq!(alive.load(Ordering::SeqCst), 1);

        go.send(()).unwrap();
        assert!(sync.join().unwrap());
        assert_eq!(
            writes.load(Ordering::SeqCst),
            2,
            "the sync wrote after the lock"
        );
        assert_eq!(alive.load(Ordering::SeqCst), 0, "dropped as the sync ended");
        assert!(!SLOT.in_use("v1"));
    }

    #[test]
    fn opening_the_same_vault_during_the_sync_reuses_the_held_one() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        let (started_tx, started) = mpsc::channel();
        let (go, go_rx) = mpsc::channel();
        let sync = sync_thread(&SLOT, started_tx, go_rx);
        started.recv().unwrap();
        SLOT.clear();

        // The person opens it again: a second copy comes from disk and is let go at once.
        assert_eq!(SLOT.put(Fake::new("v1", &alive, &writes)), "v1");
        assert_eq!(alive.load(Ordering::SeqCst), 1, "one copy, the held one");
        let held = lock(&SLOT.held)
            .iter()
            .find_map(|(_, w)| w.upgrade())
            .unwrap();
        assert!(SLOT.is_current(&held));
        drop(held);

        go.send(()).unwrap();
        assert!(sync.join().unwrap());
        // Open again for the UI, still the one vault.
        assert_eq!(alive.load(Ordering::SeqCst), 1);
        assert_eq!(SLOT.with(|v| v.writes.load(Ordering::SeqCst)), Some(2));
        SLOT.clear();
        assert_eq!(alive.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn another_vault_opened_during_the_sync_is_its_own() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        let (started_tx, started) = mpsc::channel();
        let (go, go_rx) = mpsc::channel();
        let sync = sync_thread(&SLOT, started_tx, go_rx);
        started.recv().unwrap();
        SLOT.clear();

        SLOT.put(Fake::new("v2", &alive, &writes));
        assert_eq!(alive.load(Ordering::SeqCst), 2);
        go.send(()).unwrap();
        assert!(sync.join().unwrap());
        assert_eq!(
            alive.load(Ordering::SeqCst),
            1,
            "the held one went, v2 stays"
        );
        assert_eq!(SLOT.open_id().as_deref(), Some("v2"));
        SLOT.clear();
    }

    #[test]
    fn a_ui_call_waiting_on_the_sync_finds_the_vault_locked() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        let hold = SLOT.hold().unwrap();
        let (busy_tx, busy) = mpsc::channel();
        let (go, go_rx) = mpsc::channel::<()>();
        let (asked_tx, asked) = mpsc::channel();
        // The sync works with the vault (its lock taken) while the UI asks for it.
        let held = &hold;
        let ui = thread::scope(|s| {
            s.spawn(move || {
                held.with(|_| {
                    busy_tx.send(()).unwrap();
                    go_rx.recv().unwrap();
                })
            });
            busy.recv().unwrap();
            let ui = s.spawn(move || {
                asked_tx.send(()).unwrap();
                SLOT.with(Fake::write)
            });
            asked.recv().unwrap();
            // While it waits, the glance does not block.
            assert_eq!(SLOT.glance().as_deref(), Some("v1"));
            SLOT.clear();
            go.send(()).unwrap();
            ui.join().unwrap()
        });
        assert!(ui.is_none());
        assert_eq!(writes.load(Ordering::SeqCst), 0);
        drop(hold);
        assert_eq!(alive.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn a_read_does_not_wait_for_the_sync_and_the_reader_goes_on_lock() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes).reading());
        assert_eq!(alive.load(Ordering::SeqCst), 2, "the vault and its reader");
        let hold = SLOT.hold().unwrap();
        let (busy_tx, busy) = mpsc::channel();
        let (go, go_rx) = mpsc::channel::<()>();
        let held = &hold;
        thread::scope(|s| {
            // The sync works with the vault, its lock taken, until told to stop.
            s.spawn(move || {
                held.with(|_| {
                    busy_tx.send(()).unwrap();
                    go_rx.recv().unwrap();
                })
            });
            busy.recv().unwrap();
            // A read meanwhile comes back at once, from the reader.
            assert_eq!(SLOT.read(|v| v.id.clone()).as_deref(), Some("v1"));
            SLOT.clear();
            assert!(SLOT.read(|_| ()).is_none(), "locked: nothing reads");
            assert_eq!(alive.load(Ordering::SeqCst), 1, "the reader went on lock");
            go.send(()).unwrap();
        });
        drop(hold);
        assert_eq!(alive.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn without_a_reader_a_read_is_a_with() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        assert_eq!(SLOT.read(|v| v.id.clone()).as_deref(), Some("v1"));
        SLOT.clear();
        assert!(SLOT.read(|_| ()).is_none());
        assert_eq!(alive.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn locking_refuses_reads_at_once_and_still_writes_what_was_typed() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes).reading());
        let hold = SLOT.hold().unwrap();
        let (busy_tx, busy) = mpsc::channel();
        let (go, go_rx) = mpsc::channel::<()>();
        let held = &hold;
        thread::scope(|s| {
            s.spawn(move || {
                held.with(|_| {
                    busy_tx.send(()).unwrap();
                    go_rx.recv().unwrap();
                })
            });
            busy.recv().unwrap();
            SLOT.begin_close();
            // Locked for every read and change, with the sync still at work.
            assert!(SLOT.read(|_| ()).is_none());
            assert!(SLOT.with(|_| ()).is_none());
            assert!(SLOT.change(|_| ()).is_none());
            assert!(SLOT.glance().is_none());
            assert_eq!(alive.load(Ordering::SeqCst), 1, "the reader went");
            assert!(SLOT.in_use("v1"));
            // A save asked for after that still lands, once the sync lets go.
            let save = s.spawn(|| SLOT.save(Fake::write));
            go.send(()).unwrap();
            assert!(save.join().unwrap().is_some());
        });
        assert_eq!(writes.load(Ordering::SeqCst), 1);
        drop(hold);
        assert_eq!(alive.load(Ordering::SeqCst), 1, "kept for more saves");
        SLOT.end_close();
        assert_eq!(alive.load(Ordering::SeqCst), 0);
        assert!(SLOT.save(|_| ()).is_none(), "locked: no more saves");
        assert!(!SLOT.in_use("v1"));
    }

    #[test]
    fn a_save_waiting_on_a_sync_outlives_the_whole_lock() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        let hold = SLOT.hold().unwrap();
        let (busy_tx, busy) = mpsc::channel();
        let (go, go_rx) = mpsc::channel::<()>();
        let held = &hold;
        thread::scope(|s| {
            s.spawn(move || {
                held.with(|_| {
                    busy_tx.send(()).unwrap();
                    go_rx.recv().unwrap();
                })
            });
            busy.recv().unwrap();
            let save = s.spawn(|| SLOT.save(Fake::write));
            // The save holds the vault (the slot, the hold and it) before the lock comes.
            while Arc::strong_count(&held.vault) < 3 {
                thread::yield_now();
            }
            SLOT.clear();
            go.send(()).unwrap();
            assert!(save.join().unwrap().is_some());
        });
        assert_eq!(writes.load(Ordering::SeqCst), 1);
        drop(hold);
        assert_eq!(alive.load(Ordering::SeqCst), 0);
    }

    #[test]
    fn opened_again_while_closing_it_is_the_same_vault_and_another_takes_no_late_save() {
        static SLOT: Slot<Fake> = Slot::new();
        let (alive, writes) = counters();
        let (_, other_writes) = counters();
        SLOT.put(Fake::new("v1", &alive, &writes));
        SLOT.begin_close();
        SLOT.put(Fake::new("v1", &alive, &writes));
        assert_eq!(alive.load(Ordering::SeqCst), 1, "never a second copy");
        SLOT.end_close();
        assert!(
            SLOT.with(|_| ()).is_some(),
            "ending the lock leaves it open"
        );

        // Another vault opened before the first one's text is written: it goes to the first.
        SLOT.begin_close();
        SLOT.put(Fake::new("v2", &alive, &other_writes));
        SLOT.save(Fake::write);
        assert_eq!(writes.load(Ordering::SeqCst), 1);
        assert_eq!(other_writes.load(Ordering::SeqCst), 0);
        SLOT.end_close();
        SLOT.save(Fake::write);
        assert_eq!(other_writes.load(Ordering::SeqCst), 1);
        SLOT.clear();
        assert_eq!(alive.load(Ordering::SeqCst), 0);
    }
}
