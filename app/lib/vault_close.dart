import 'lock_guard.dart';
import 'src/rust/api/sync.dart' as sync;
import 'src/rust/api/vault.dart' as rust;

/// Locking with text that may not be written yet. A save waits for a sync working with
/// the vault, which can be minutes: the lock used to wait for it, with the vault readable
/// and on screen. Now the vault is out of reach at once ([rust.beginLock]: nothing reads or
/// changes it) and only what was typed before is still written, behind the lock screen;
/// then the vault goes ([rust.endLock]).
abstract final class VaultClose {
  static int _running = 0;
  static Future<void> _pending = Future.value();

  /// Something typed before a lock is still being written.
  static bool get saving => _running > 0;

  /// Lock now. Every save registered with [LockGuard.saveOnLock], and [more], starts here,
  /// before anything is cleared from the screens; the future ends once all are done.
  static Future<void> start([List<Future<void> Function()> more = const []]) {
    rust.beginLock();
    _running++;
    final done = LockGuard.saveBeforeLock(more).whenComplete(() {
      // Locked again meanwhile: the last one ends it, or it would cut the other's saves.
      if (--_running == 0) rust.endLock();
    });
    final before = _pending;
    _pending = Future.wait([before, done]);
    return done;
  }

  /// Another vault opened while text of the last one is still being written: the sync it
  /// waits for stops (Google Drive picks up later), the text goes where it belongs, and
  /// only then is the other vault shown, so nothing typed lands in the wrong one.
  static Future<void> settle() async {
    if (!saving) return;
    sync.p2PCancel();
    await _pending;
  }
}
