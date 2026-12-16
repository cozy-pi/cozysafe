//! The vault index: one SQLite file per vault (`vaults/<id>/vault.db`), so listing,
//! sorting and filtering read one file instead of opening every `<item>.meta`
//! (docs/adr/0002-vault-index.md).
//!
//! Like 1Password's local store, nothing secret reaches SQLite in the clear: each row
//! holds the item's record exactly as sealed in `<item>.meta` (Master Key,
//! XChaCha20-Poly1305), next to columns that are no secret today either (the files on
//! disk already show when an item was written and how big it is). The `.meta` files
//! stay, byte for byte the same, as each item's rescue copy: a missing or damaged
//! index is rebuilt from them, and backups carry them, not the index.

use std::collections::HashSet;
use std::path::Path;

use rusqlite::{params, Connection, OptionalExtension};

use crate::{Error, Result};

pub const INDEX_FILE: &str = "vault.db";
/// `PRAGMA user_version` of the schema below; each new version gets one migration.
pub(crate) const SCHEMA_VERSION: i32 = 4;

pub(crate) const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS items (
    id            TEXT    PRIMARY KEY CHECK (length(id) = 32),
    created_ms    INTEGER NOT NULL,
    modified_ms   INTEGER NOT NULL,
    deleted_ms    INTEGER,
    size_bytes    INTEGER NOT NULL CHECK (size_bytes >= 0),
    sealed_record BLOB    NOT NULL
) STRICT;
-- The vault, newest first.
CREATE INDEX IF NOT EXISTS idx_items_created
    ON items (created_ms DESC, id) WHERE deleted_ms IS NULL;
-- Recently deleted, latest first, and the 30-day purge.
CREATE INDEX IF NOT EXISTS idx_items_deleted
    ON items (deleted_ms DESC) WHERE deleted_ms IS NOT NULL;
-- Sync (docs/adr/0003-sync.md), version 2. Local only: never in backups or the cloud.
-- This device's id, its clock, its journal number, and how far it has read each other
-- device's journal ('cursor:<device>').
CREATE TABLE IF NOT EXISTS sync_meta (
    key   TEXT PRIMARY KEY,
    value TEXT NOT NULL
) STRICT;
-- Per place synced with (the cloud, a nearby device) and item, the revision both last
-- agreed on.
CREATE TABLE IF NOT EXISTS sync_items (
    remote     TEXT NOT NULL,
    id         TEXT NOT NULL CHECK (length(id) = 32),
    synced_rev TEXT NOT NULL,
    PRIMARY KEY (remote, id)
) STRICT;
-- Items deleted for good, to tell every place synced with. `rev` (version 3) is the
-- last revision this device had, older than the deletion: its record in a place is
-- removed without being read back ('' when not known).
CREATE TABLE IF NOT EXISTS sync_gone (
    id  TEXT PRIMARY KEY CHECK (length(id) = 32),
    hlc INTEGER NOT NULL,
    rev TEXT NOT NULL DEFAULT ''
) STRICT;
-- Which places have been told about a deletion.
CREATE TABLE IF NOT EXISTS sync_gone_sent (
    remote TEXT NOT NULL,
    id     TEXT NOT NULL,
    PRIMARY KEY (remote, id)
) STRICT;
-- Version 4: the clock and content of an item's older revisions in a place, once read,
-- so the daily look for old revisions reads each record once.
CREATE TABLE IF NOT EXISTS sync_rev_clock (
    remote   TEXT    NOT NULL,
    id       TEXT    NOT NULL CHECK (length(id) = 32),
    rev      TEXT    NOT NULL,
    hlc      INTEGER NOT NULL,
    data_rev TEXT    NOT NULL,
    PRIMARY KEY (remote, id, rev)
) STRICT;
";

/// What the index knows about an item without opening it.
pub struct Row {
    pub id: String,
    pub sealed_record: Vec<u8>,
}

/// The plain columns of a row, taken from the item's record.
pub struct Columns {
    pub created_ms: i64,
    pub modified_ms: i64,
    pub deleted_ms: Option<i64>,
    pub size_bytes: u64,
}

/// A deletion for good: the item, its clock reading, and the last revision this device
/// had before it ('' when not known).
pub type Gone = (String, i64, String);

pub struct Index {
    db: Connection,
}

/// Why [`Index::open_at`] failed.
enum OpenError {
    /// The file is no index this version can use: damaged, or from a newer one.
    Unusable,
    /// Anything else: the file may be perfectly good.
    Failed(Error),
}

impl From<rusqlite::Error> for OpenError {
    fn from(e: rusqlite::Error) -> Self {
        use rusqlite::ErrorCode::{DatabaseCorrupt, NotADatabase};
        match e.sqlite_error_code() {
            Some(DatabaseCorrupt | NotADatabase) => OpenError::Unusable,
            _ => OpenError::Failed(sql(e)),
        }
    }
}

impl Index {
    /// Open the vault's index, creating it if missing. A file that is not a usable
    /// index (damaged, or from a future schema) is replaced by an empty one; the caller
    /// fills it from the `.meta` files. Any other failure (busy, no space, a disk error)
    /// is returned and the file left alone: it also holds what no `.meta` file has, the
    /// deletions other devices have not heard of and this device's settings.
    pub fn open(vault_dir: &Path) -> Result<Index> {
        let path = vault_dir.join(INDEX_FILE);
        match Self::open_at(&path) {
            Ok(index) => Ok(index),
            Err(OpenError::Failed(e)) => Err(e),
            Err(OpenError::Unusable) => {
                for suffix in ["", "-wal", "-shm"] {
                    let _ = std::fs::remove_file(format!("{}{suffix}", path.display()));
                }
                Self::open_at(&path).map_err(|e| match e {
                    OpenError::Failed(e) => e,
                    OpenError::Unusable => Error::Corrupt("vault index"),
                })
            }
        }
    }

    /// A second connection to an index already open, that can only read. WAL lets it read
    /// while the other one writes (a sync), seeing each write once it is committed.
    pub fn open_reader(vault_dir: &Path) -> Result<Index> {
        use rusqlite::OpenFlags;
        let db = Connection::open_with_flags(
            vault_dir.join(INDEX_FILE),
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )
        .map_err(sql)?;
        db.execute_batch(
            "PRAGMA query_only = ON;
             PRAGMA temp_store = MEMORY;",
        )
        .map_err(sql)?;
        db.busy_timeout(std::time::Duration::from_secs(2))
            .map_err(sql)?;
        Ok(Index { db })
    }

    fn open_at(path: &Path) -> std::result::Result<Index, OpenError> {
        let db = Connection::open(path)?;
        db.execute_batch(
            "PRAGMA journal_mode = WAL;
             PRAGMA synchronous = NORMAL;
             PRAGMA secure_delete = ON;
             PRAGMA temp_store = MEMORY;",
        )?;
        let version: i32 = db.query_row("PRAGMA user_version", [], |r| r.get(0))?;
        if version > SCHEMA_VERSION {
            return Err(OpenError::Unusable);
        }
        db.execute_batch(SCHEMA)?;
        // Version 3: an index from before has `sync_gone` without `rev` (CREATE TABLE IF
        // NOT EXISTS leaves it as it is).
        let has_rev: bool = db.query_row(
            "SELECT count(*) FROM pragma_table_info('sync_gone') WHERE name = 'rev'",
            [],
            |r| r.get::<_, i64>(0),
        )? > 0;
        if !has_rev {
            db.execute_batch("ALTER TABLE sync_gone ADD COLUMN rev TEXT NOT NULL DEFAULT ''")?;
        }
        db.pragma_update(None, "user_version", SCHEMA_VERSION)?;
        Ok(Index { db })
    }

    pub fn upsert(&self, id: &str, c: &Columns, sealed_record: &[u8]) -> Result<()> {
        self.db
            .execute(
                "INSERT INTO items (id, created_ms, modified_ms, deleted_ms, size_bytes, sealed_record)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                 ON CONFLICT (id) DO UPDATE SET
                     created_ms = excluded.created_ms,
                     modified_ms = excluded.modified_ms,
                     deleted_ms = excluded.deleted_ms,
                     size_bytes = excluded.size_bytes,
                     sealed_record = excluded.sealed_record",
                params![id, c.created_ms, c.modified_ms, c.deleted_ms, c.size_bytes as i64, sealed_record],
            )
            .map_err(sql)?;
        Ok(())
    }

    pub fn sealed_record(&self, id: &str) -> Result<Option<Vec<u8>>> {
        self.db
            .query_row("SELECT sealed_record FROM items WHERE id = ?1", [id], |r| {
                r.get(0)
            })
            .optional()
            .map_err(sql)
    }

    pub fn remove(&self, id: &str) -> Result<()> {
        self.db
            .execute("DELETE FROM items WHERE id = ?1", [id])
            .map_err(sql)?;
        self.db
            .execute("DELETE FROM sync_rev_clock WHERE id = ?1", [id])
            .map_err(sql)?;
        Ok(())
    }

    /// The older revisions of `id` in `remote` read so far: (rev, hlc, data_rev).
    pub fn rev_clocks(&self, remote: &str, id: &str) -> Result<Vec<(String, i64, String)>> {
        let mut q = self
            .db
            .prepare_cached(
                "SELECT rev, hlc, data_rev FROM sync_rev_clock WHERE remote = ?1 AND id = ?2",
            )
            .map_err(sql)?;
        let rows = q
            .query_map([remote, id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map_err(sql)?;
        rows.collect::<std::result::Result<_, _>>().map_err(sql)
    }

    pub fn set_rev_clock(
        &self,
        remote: &str,
        id: &str,
        rev: &str,
        hlc: i64,
        data_rev: &str,
    ) -> Result<()> {
        self.db
            .execute(
                "INSERT OR REPLACE INTO sync_rev_clock (remote, id, rev, hlc, data_rev)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
                params![remote, id, rev, hlc, data_rev],
            )
            .map_err(sql)?;
        Ok(())
    }

    /// The revision is no longer in the place (or is the item's current one).
    pub fn forget_rev_clock(&self, remote: &str, id: &str, rev: &str) -> Result<()> {
        self.db
            .execute(
                "DELETE FROM sync_rev_clock WHERE remote = ?1 AND id = ?2 AND rev = ?3",
                [remote, id, rev],
            )
            .map_err(sql)?;
        Ok(())
    }

    /// Items in the vault (`deleted` false, newest first) or in Recently deleted
    /// (`deleted` true, latest deletion first).
    pub fn rows(&self, deleted: bool) -> Result<Vec<Row>> {
        let query = if deleted {
            "SELECT id, sealed_record FROM items
             WHERE deleted_ms IS NOT NULL ORDER BY deleted_ms DESC, id"
        } else {
            "SELECT id, sealed_record FROM items
             WHERE deleted_ms IS NULL ORDER BY created_ms DESC, id"
        };
        let mut stmt = self.db.prepare_cached(query).map_err(sql)?;
        let rows = stmt
            .query_map([], |r| {
                Ok(Row {
                    id: r.get(0)?,
                    sealed_record: r.get(1)?,
                })
            })
            .map_err(sql)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(sql)
    }

    pub fn ids(&self) -> Result<HashSet<String>> {
        let mut stmt = self.db.prepare("SELECT id FROM items").map_err(sql)?;
        let ids = stmt.query_map([], |r| r.get(0)).map_err(sql)?;
        ids.collect::<rusqlite::Result<HashSet<_>>>().map_err(sql)
    }

    pub fn meta_get(&self, key: &str) -> Result<Option<String>> {
        self.db
            .query_row("SELECT value FROM sync_meta WHERE key = ?1", [key], |r| {
                r.get(0)
            })
            .optional()
            .map_err(sql)
    }

    pub fn meta_set(&self, key: &str, value: &str) -> Result<()> {
        self.db
            .execute(
                "INSERT INTO sync_meta (key, value) VALUES (?1, ?2)
                 ON CONFLICT (key) DO UPDATE SET value = excluded.value",
                params![key, value],
            )
            .map_err(sql)?;
        Ok(())
    }

    pub fn meta_del(&self, key: &str) -> Result<()> {
        self.db
            .execute("DELETE FROM sync_meta WHERE key = ?1", [key])
            .map_err(sql)?;
        Ok(())
    }

    /// Every sync meta entry whose key starts with `prefix`, sorted by key.
    pub fn meta_prefixed(&self, prefix: &str) -> Result<Vec<(String, String)>> {
        let mut st = self
            .db
            .prepare("SELECT key, value FROM sync_meta WHERE substr(key, 1, ?2) = ?1 ORDER BY key")
            .map_err(sql)?;
        let rows = st
            .query_map(params![prefix, prefix.chars().count() as i64], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .map_err(sql)?;
        rows.collect::<std::result::Result<Vec<_>, _>>()
            .map_err(sql)
    }

    pub fn synced_rev(&self, remote: &str, id: &str) -> Result<Option<String>> {
        self.db
            .query_row(
                "SELECT synced_rev FROM sync_items WHERE remote = ?1 AND id = ?2",
                [remote, id],
                |r| r.get(0),
            )
            .optional()
            .map_err(sql)
    }

    pub fn set_synced(&self, remote: &str, id: &str, rev: &str) -> Result<()> {
        self.db
            .execute(
                "INSERT INTO sync_items (remote, id, synced_rev) VALUES (?1, ?2, ?3)
                 ON CONFLICT (remote, id) DO UPDATE SET synced_rev = excluded.synced_rev",
                params![remote, id, rev],
            )
            .map_err(sql)?;
        Ok(())
    }

    /// A deletion for good, to tell every place synced with. `rev`: the last revision
    /// this device had, made before the deletion ('' when not known).
    pub fn add_gone(&self, id: &str, hlc: i64, rev: &str) -> Result<()> {
        self.db
            .execute(
                "INSERT INTO sync_gone (id, hlc, rev) VALUES (?1, ?2, ?3)
                 ON CONFLICT (id) DO UPDATE SET hlc = excluded.hlc, rev = excluded.rev",
                params![id, hlc, rev],
            )
            .map_err(sql)?;
        self.db
            .execute("DELETE FROM sync_items WHERE id = ?1", [id])
            .map_err(sql)?;
        self.db
            .execute("DELETE FROM sync_gone_sent WHERE id = ?1", [id])
            .map_err(sql)?;
        Ok(())
    }

    pub fn gone_hlc(&self, id: &str) -> Result<Option<i64>> {
        self.db
            .query_row("SELECT hlc FROM sync_gone WHERE id = ?1", [id], |r| {
                r.get(0)
            })
            .optional()
            .map_err(sql)
    }

    /// Every deletion kept here.
    pub fn all_gone(&self) -> Result<Vec<Gone>> {
        let mut stmt = self
            .db
            .prepare("SELECT id, hlc, rev FROM sync_gone ORDER BY id")
            .map_err(sql)?;
        let rows = stmt
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map_err(sql)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(sql)
    }

    /// Deletions `remote` has not been told about.
    pub fn gone_unsent(&self, remote: &str) -> Result<Vec<Gone>> {
        let mut stmt = self
            .db
            .prepare(
                "SELECT id, hlc, rev FROM sync_gone WHERE id NOT IN
                 (SELECT id FROM sync_gone_sent WHERE remote = ?1) ORDER BY id",
            )
            .map_err(sql)?;
        let rows = stmt
            .query_map([remote], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))
            .map_err(sql)?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(sql)
    }

    pub fn gone_sent(&self, remote: &str, id: &str) -> Result<()> {
        self.db
            .execute(
                "INSERT OR IGNORE INTO sync_gone_sent (remote, id) VALUES (?1, ?2)",
                [remote, id],
            )
            .map_err(sql)?;
        Ok(())
    }

    /// The item came back (edited elsewhere after the deletion): forget the deletion.
    pub fn forget_gone(&self, id: &str) -> Result<()> {
        self.db
            .execute("DELETE FROM sync_gone WHERE id = ?1", [id])
            .map_err(sql)?;
        self.db
            .execute("DELETE FROM sync_gone_sent WHERE id = ?1", [id])
            .map_err(sql)?;
        Ok(())
    }

    /// The place behind `remote` was emptied: from here on this device writes a new journal
    /// there, `journal`, from entry 1. The old one's numbers are never used again, as the
    /// other devices remember how far they read it. Everything is told again, deletions
    /// too (`<remote>:resend`, taken away once that is done). What was read there, and the
    /// revisions last agreed on, stay.
    pub fn restart_journal(&self, remote: &str, journal: &str) -> Result<()> {
        self.transaction(|| {
            for table in ["sync_gone_sent", "sync_rev_clock"] {
                self.db
                    .execute(&format!("DELETE FROM {table} WHERE remote = ?1"), [remote])
                    .map_err(sql)?;
            }
            for k in ["seq", "head", "heads-seen", "gc-at", "gone-swept"] {
                self.meta_del(&format!("{remote}:{k}"))?;
            }
            self.meta_set(&format!("{remote}:journal"), journal)?;
            self.meta_set(&format!("{remote}:resend"), "1")
        })
    }

    /// Forget what was agreed with `remote` (it is a new, empty place, which no other
    /// device has read yet; one that others have read: [`Index::restart_journal`]).
    pub fn forget_remote(&self, remote: &str) -> Result<()> {
        self.db
            .execute("DELETE FROM sync_items WHERE remote = ?1", [remote])
            .map_err(sql)?;
        self.db
            .execute("DELETE FROM sync_gone_sent WHERE remote = ?1", [remote])
            .map_err(sql)?;
        self.db
            .execute("DELETE FROM sync_rev_clock WHERE remote = ?1", [remote])
            .map_err(sql)?;
        // Its journal number, read positions and heads (`<remote>:seq`, `:cursor…`,
        // `:head`, `:heads-seen`, `:gc-at`): an empty place starts them over.
        let prefix = format!("{remote}:");
        let keys: Vec<String> = {
            let mut q = self.db.prepare("SELECT key FROM sync_meta").map_err(sql)?;
            let rows = q.query_map([], |r| r.get::<_, String>(0)).map_err(sql)?;
            rows.filter_map(|r| r.ok())
                .filter(|k| k.starts_with(&prefix))
                .collect()
        };
        for k in keys {
            self.db
                .execute("DELETE FROM sync_meta WHERE key = ?1", [k])
                .map_err(sql)?;
        }
        Ok(())
    }

    /// Run `f` in one transaction: all of it lands, or none.
    pub fn transaction<T>(&self, f: impl FnOnce() -> Result<T>) -> Result<T> {
        let tx = self.db.unchecked_transaction().map_err(sql)?;
        let out = f()?;
        tx.commit().map_err(sql)?;
        Ok(out)
    }
}

fn sql(e: rusqlite::Error) -> Error {
    Error::Index(e.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn cols(created_ms: i64, deleted_ms: Option<i64>) -> Columns {
        Columns {
            created_ms,
            modified_ms: created_ms,
            deleted_ms,
            size_bytes: 1,
        }
    }

    #[test]
    fn a_reader_reads_during_a_write_and_sees_it_once_committed() {
        let dir = tempfile::tempdir().unwrap();
        let a = "a".repeat(32);
        let b = "b".repeat(32);
        let ix = Index::open(dir.path()).unwrap();
        ix.upsert(&a, &cols(1, None), b"A").unwrap();
        let r = Index::open_reader(dir.path()).unwrap();
        // A sync's write under way: the reader neither waits nor sees it.
        ix.db.execute_batch("BEGIN IMMEDIATE").unwrap();
        ix.upsert(&b, &cols(2, None), b"B").unwrap();
        assert_eq!(r.rows(false).unwrap().len(), 1);
        ix.db.execute_batch("COMMIT").unwrap();
        assert_eq!(r.rows(false).unwrap().len(), 2);
        assert!(r.upsert(&a, &cols(1, None), b"X").is_err(), "reads only");
    }

    #[test]
    fn rows_come_back_in_order_and_survive_reopening() {
        let dir = tempfile::tempdir().unwrap();
        let a = "a".repeat(32);
        let b = "b".repeat(32);
        let c = "c".repeat(32);
        {
            let ix = Index::open(dir.path()).unwrap();
            ix.upsert(&a, &cols(1, None), b"A").unwrap();
            ix.upsert(&b, &cols(3, None), b"B").unwrap();
            ix.upsert(&c, &cols(2, Some(9)), b"C").unwrap();
            ix.upsert(&a, &cols(1, None), b"A2").unwrap(); // update in place
        }
        let ix = Index::open(dir.path()).unwrap();
        let live: Vec<_> = ix.rows(false).unwrap().into_iter().map(|r| r.id).collect();
        assert_eq!(live, vec![b.clone(), a.clone()]);
        assert_eq!(ix.rows(true).unwrap()[0].id, c);
        assert_eq!(ix.sealed_record(&a).unwrap().as_deref(), Some(&b"A2"[..]));
        ix.remove(&a).unwrap();
        assert!(ix.sealed_record(&a).unwrap().is_none());
        assert_eq!(ix.ids().unwrap().len(), 2);
    }

    #[test]
    fn a_damaged_index_is_replaced() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(INDEX_FILE), b"not a database at all").unwrap();
        let ix = Index::open(dir.path()).unwrap();
        assert!(ix.ids().unwrap().is_empty());
    }

    #[test]
    fn an_index_that_cannot_be_opened_now_is_kept() {
        let dir = tempfile::tempdir().unwrap();
        let gone = "a".repeat(32);
        Index::open(dir.path())
            .unwrap()
            .add_gone(&gone, 7, "r")
            .unwrap();
        // Another connection holds it for itself: busy, not damaged.
        let other = Connection::open(dir.path().join(INDEX_FILE)).unwrap();
        other
            .execute_batch(
                "PRAGMA locking_mode = EXCLUSIVE; BEGIN EXCLUSIVE;
                 INSERT INTO sync_meta (key, value) VALUES ('k', 'v'); COMMIT;",
            )
            .unwrap();
        assert!(matches!(Index::open(dir.path()), Err(Error::Index(_))));
        drop(other);
        let ix = Index::open(dir.path()).unwrap();
        assert_eq!(ix.all_gone().unwrap().len(), 1);
        drop(ix);
        // Something in its place that is no file: an error too, and it stays.
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join(INDEX_FILE)).unwrap();
        assert!(matches!(Index::open(dir.path()), Err(Error::Index(_))));
        assert!(dir.path().join(INDEX_FILE).is_dir());
    }

    #[test]
    fn an_index_from_version_2_keeps_its_deletions_and_gains_their_revision() {
        let dir = tempfile::tempdir().unwrap();
        let a = "a".repeat(32);
        {
            // Version 2's sync_gone, with one deletion in it.
            let db = Connection::open(dir.path().join(INDEX_FILE)).unwrap();
            db.execute_batch(
                "CREATE TABLE sync_gone (
                     id  TEXT PRIMARY KEY CHECK (length(id) = 32),
                     hlc INTEGER NOT NULL
                 ) STRICT;",
            )
            .unwrap();
            db.execute("INSERT INTO sync_gone (id, hlc) VALUES (?1, 7)", [&a])
                .unwrap();
            db.pragma_update(None, "user_version", 2).unwrap();
        }
        let ix = Index::open(dir.path()).unwrap();
        assert_eq!(ix.all_gone().unwrap(), vec![(a.clone(), 7, String::new())]);
        ix.add_gone(&a, 9, "r1").unwrap();
        drop(ix);
        // Opened again: no second migration.
        let ix = Index::open(dir.path()).unwrap();
        assert_eq!(ix.all_gone().unwrap(), vec![(a, 9, "r1".to_owned())]);
    }

    #[test]
    fn an_index_from_a_newer_version_is_replaced() {
        let dir = tempfile::tempdir().unwrap();
        {
            let db = Connection::open(dir.path().join(INDEX_FILE)).unwrap();
            db.pragma_update(None, "user_version", SCHEMA_VERSION + 1)
                .unwrap();
        }
        let ix = Index::open(dir.path()).unwrap();
        assert!(ix.ids().unwrap().is_empty());
    }
}
