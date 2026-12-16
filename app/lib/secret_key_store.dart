import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'hw_key.dart';
import 'key_backup.dart';
import 'src/rust/api/run.dart' as run_api;
import 'src/rust/api/vault.dart' as rust;

/// This device's Secret Key in the platform keystore (ADR 0001): Keychain on Apple
/// devices (this device only, readable after the first unlock since boot), the Android
/// Keystore, the Windows credential store, libsecret on Linux. Not synced while Cozy Safe
/// has no sync; the Emergency Kit is the copy that leaves the device.
///
/// One key per library (api/run.rs, owner 2026-11-01: a vault may have its own 24 words):
/// the run's folder keeps the name `secret-key`, a library beside it `<run folder>-<id>`
/// is kept as `secret-key-<id>`. A call without `dir` is the run's own library. Each set
/// can also have a copy in iCloud Keychain / Google ([KeyBackup], ADR 0008).
class SecretKeyStore {
  static const _name = 'secret-key';
  static final _beside = RegExp(r'-([0-9a-f]{16})$');

  static String _nameOf(String? dir) {
    final id = dir == null ? null : _beside.firstMatch(dir)?.group(1);
    return id == null ? _name : '$_name-$id';
  }

  /// The library folder of the open vault, or null when none is open.
  static String? get openLibrary {
    final dir = rust.openVaultInfo()?.libraryDir;
    return dir == null || dir.isEmpty ? null : dir;
  }

  /// The open vault's key (its 24 words).
  static Future<Uint8List?> readOpen() => read(openLibrary);

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: 'cozysafe.secret-key',
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
    // The legacy keychain needs no keychain-sharing entitlement, so Developer ID
    // builds run on any Mac.
    mOptions: MacOsOptions(
      accountName: 'cozysafe.secret-key',
      usesDataProtectionKeychain: false,
      synchronizable: false,
    ),
    aOptions: AndroidOptions(storageNamespace: 'cozysafe_secret', resetOnError: false),
  );

  /// The stored key, or null when there is none or the store cannot read it (for
  /// example data restored onto a new phone without its keystore).
  static Future<Uint8List?> read([String? dir]) async {
    try {
      final v = await _storage.read(key: _nameOf(dir));
      return v == null ? null : base64Decode(v);
    } catch (_) {
      return null;
    }
  }

  /// Store the key and read it back: callers delete other copies only after this.
  static Future<void> write(Uint8List key, [String? dir]) async {
    final name = _nameOf(dir);
    final old = await read(dir);
    await _storage.write(key: name, value: base64Encode(key));
    final back = await read(dir);
    if (back == null || !listEquals(back, key)) {
      throw StateError('The keystore did not keep the Secret Key');
    }
    // A new Recovery Key replaces its cloud copy, when the old one had one.
    if (old != null && !listEquals(old, key) && KeyBackup.isOn(old)) {
      await KeyBackup.remove(old);
      await KeyBackup.save(key);
    }
  }

  /// Forget the key (the last vault on this device was deleted): a new vault starts
  /// with new words, and backups of the old one cannot be opened with this device's copy.
  ///
  /// [keepCloudCopy]: leave the copy of the words in iCloud Keychain or Google Block Store.
  /// Deleting a vault from this device leaves its other copies (Google Drive unless that
  /// box was ticked, a backup file, another device), and those open only with these
  /// words: someone who never wrote them down would be locked out of a copy they chose
  /// to keep. The words alone open nothing.
  static Future<void> delete([String? dir, bool keepCloudCopy = false]) async {
    final name = _nameOf(dir);
    final old = await read(dir);
    await _storage.delete(key: name);
    if (await read(dir) != null) throw StateError('The keystore still holds the Secret Key');
    if (!keepCloudCopy && old != null && KeyBackup.isOn(old)) await KeyBackup.remove(old);
  }
}

/// The PIN's device half (ADR 0001): one random key, shared by every vault's PIN here,
/// kept wrapped by a key inside the phone's secure hardware ([HwKey]: Secure Enclave,
/// Android Keystore) so a copy of the keystore cannot be tried offline, plus the count
/// of wrong PINs. Wrong PINs make you wait longer and longer (1, 5, 15, 60 minutes); at
/// [wipeAt] the PIN goes when the vault has a password to fall back on.
class PinStore {
  /// The device key in the clear (before 0.1.76, or where there is no secure hardware).
  static const _key = 'pin-device-key';
  /// The device key wrapped by [HwKey].
  static const _wrapped = 'pin-device-key-hw';
  static const _fails = 'pin-fails';
  static const _until = 'pin-wait-until';

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: 'cozysafe.pin',
      accessibility: KeychainAccessibility.first_unlock_this_device,
      synchronizable: false,
    ),
    mOptions: MacOsOptions(accountName: 'cozysafe.pin', usesDataProtectionKeychain: false, synchronizable: false),
    aOptions: AndroidOptions(storageNamespace: 'cozysafe_pin', resetOnError: false),
  );

  static Future<Uint8List?> deviceKey() async {
    try {
      final wrapped = await _storage.read(key: _wrapped);
      if (wrapped != null) return await HwKey.unwrap(base64Decode(wrapped));
      final v = await _storage.read(key: _key);
      if (v == null) return null;
      final key = base64Decode(v);
      await _seal(key); // a key from before: into the hardware now
      return key;
    } catch (_) {
      return null;
    }
  }

  /// Keep [key] wrapped by the secure hardware and drop the clear copy, once the wrapped
  /// one reads back the same. False (the clear copy stays) where there is no hardware.
  static Future<bool> _seal(Uint8List key) async {
    final blob = await HwKey.wrap(key);
    if (blob == null) return false;
    final back = await HwKey.unwrap(blob);
    if (back == null || !listEquals(back, key)) return false;
    await _storage.write(key: _wrapped, value: base64Encode(blob));
    if (await _storage.read(key: _wrapped) != base64Encode(blob)) return false;
    await _storage.delete(key: _key);
    return true;
  }

  /// The device key, made once (from `random16`) the first time a PIN is set.
  static Future<Uint8List> deviceKeyOrCreate(Uint8List Function() random16) async {
    final existing = await deviceKey();
    if (existing != null) return existing;
    final key = random16();
    if (!await _seal(key)) await _storage.write(key: _key, value: base64Encode(key));
    final back = await deviceKey();
    if (back == null || !listEquals(back, key)) {
      throw StateError('The keystore did not keep the PIN key');
    }
    return back;
  }

  static Future<int> fails() async {
    try {
      return int.tryParse(await _storage.read(key: _fails) ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// When the pad opens again, or null when there is no wait.
  static Future<DateTime?> waitUntil() => TryWait.until(_storage, _until);

  /// Wrong PINs in a row after which the PIN copies are removed (owner 2026-10-26): the
  /// vault then opens with its password only, and a PIN can be set again.
  static const wipeAt = 10;

  /// Wait after this many wrong PINs in a row (4 free tries).
  static Duration waitFor(int fails) => switch (fails) {
        < 5 => Duration.zero,
        5 => const Duration(minutes: 1),
        6 => const Duration(minutes: 5),
        7 => const Duration(minutes: 15),
        _ => const Duration(hours: 1),
      };

  /// Record a wrong PIN; returns the wait it caused. At [wipeAt] in a row the caller
  /// removes the PIN ([wipe]).
  static Future<Duration> addFail() async {
    final wait = waitFor(await _oneMore(_fails));
    if (wait > Duration.zero) await TryWait.start(_storage, _until, wait);
    return wait;
  }

  /// Misses not in the keystore yet, per count: it could not be read or written.
  static final _unsaved = <String, int>{};

  /// One more miss in the count [name]; how many that makes, as far as is known. A count
  /// that cannot be read is never written over: read as none, one failed read gave every
  /// free try back. The miss is kept here and added once the keystore answers again.
  static Future<int> _oneMore(String name) async {
    final here = _unsaved[name] = (_unsaved[name] ?? 0) + 1;
    try {
      final n = (int.tryParse(await _storage.read(key: name) ?? '') ?? 0) + here;
      await _storage.write(key: name, value: '$n');
      _unsaved[name] = 0;
      return n;
    } catch (_) {
      return here;
    }
  }

  /// Too many wrong PINs: every PIN copy on this device goes (the vault keeps opening
  /// with its password), and the count starts again.
  static Future<void> wipe(String libraryDir, Future<void> Function({required String dir}) forgetPin) async {
    try {
      await forgetPin(dir: libraryDir);
    } catch (_) {}
    await resetFails();
  }

  // Wrong vault passwords (owner 2026-10-23: weak passwords are allowed, so guessing on
  // this phone must be slow). Only tries of a possible password (8 characters or more)
  // count; tries happen while typing, so the first 10 are free.
  static const _pwFails = 'password-fails';
  static const _pwUntil = 'password-wait-until';
  /// A password try made while typing is not settled yet ([quietTryOut]).
  static const _pwQuiet = 'password-quiet-try';

  static Duration passwordWaitFor(int fails) => fails < 10 ? Duration.zero : waitFor(fails - 5);

  static Future<DateTime?> passwordWaitUntil() => TryWait.until(_storage, _pwUntil);

  static Future<Duration> addPasswordFail() async {
    final wait = passwordWaitFor(await _oneMore(_pwFails));
    if (wait > Duration.zero) await TryWait.start(_storage, _pwUntil, wait);
    return wait;
  }

  // Whose opening forgives. The count is one for every vault here (a guess is aimed at all
  // of them), so "any vault opened" must not clear it: someone holding the phone could
  // restore a vault of their own, guess nine times, open theirs, and guess again.
  static const _pwVouched = 'password-vouched';
  static const _pwForgiven = 'password-forgive-wait';

  /// The vaults on this device, by id: the folders on disk, so a locked one counts too.
  static List<String> Function() vaultsHere = _vaultsHere;
  static List<String> _vaultsHere() {
    try {
      return [
        for (final dir in run_api.libraryDirs())
          if (Directory('$dir/vaults') case final vaults when vaults.existsSync())
            for (final v in vaults.listSync())
              if (v is Directory) v.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<Set<String>> _vouched() async =>
      (await _storage.read(key: _pwVouched) ?? '').split(',').where((id) => id.isNotEmpty).toSet();

  /// With none of the vaults noted before still here (the first one made, or an app from
  /// before this rule), the ones here now are the owner's. At start and as a vault shows.
  static Future<void> vouch() async {
    try {
      final here = vaultsHere();
      if (here.isEmpty || here.any((await _vouched()).contains)) return;
      await _storage.write(key: _pwVouched, value: here.join(','));
    } catch (_) {} // unreadable is not "none": left as it is
  }

  /// Vault [id] opened. Wrong passwords from before are forgotten when that says the owner
  /// is here: [owner] (Face ID or a fingerprint, the phone's own answer), or a vault
  /// that was here before. Either also takes in the vaults added since. A vault added later
  /// and only ever opened with its password forgives at most once an hour: enough for one
  /// used every day, too little to guess another one with.
  static Future<void> opened(String id, {bool owner = false}) async {
    try {
      final here = vaultsHere();
      final known = await _vouched();
      if (owner || known.contains(id) || !here.any(known.contains)) {
        if (here.isNotEmpty) await _storage.write(key: _pwVouched, value: here.join(','));
        return await resetPasswordFails();
      }
      await countQuietTryLeftBehind();
      if (await TryWait.until(_storage, _pwForgiven) != null) return;
      await resetPasswordFails();
      await TryWait.start(_storage, _pwForgiven, const Duration(hours: 1));
    } catch (_) {}
  }

  /// The open vault's own password typed right on a page inside it: as if it opened.
  static Future<void> openVaultProved() async {
    if (rust.openVaultInfo()?.id case final id?) await opened(id);
  }

  static Future<void> resetPasswordFails() async {
    _unsaved.remove(_pwFails);
    try {
      await _storage.write(key: _pwFails, value: '0');
      await _storage.delete(key: _pwQuiet);
      await TryWait.clear(_storage, _pwUntil);
    } catch (_) {}
  }

  /// A password is being tried while it is typed (the lock screen opens on the right one
  /// without Enter), and a miss is not counted yet. Written before the try, so closing
  /// the app after each miss gains nothing: [countQuietTryLeftBehind] counts it at the
  /// next start. Only that a try is out is kept, never its text.
  static Future<void> quietTryOut(bool out) async {
    try {
      if (out) {
        await _storage.write(key: _pwQuiet, value: '1');
      } else {
        await _storage.delete(key: _pwQuiet);
      }
    } catch (_) {}
  }

  /// A quiet try the last lock screen never settled (the app was closed on it): one
  /// wrong password.
  static Future<void> countQuietTryLeftBehind() async {
    try {
      if (await _storage.read(key: _pwQuiet) != '1') return;
      await _storage.delete(key: _pwQuiet);
    } catch (_) {
      return;
    }
    await addPasswordFail();
  }

  /// No vault on this phone (a fresh install, or every vault deleted): wrong tries from
  /// before are forgotten. They live in the Keychain, which outlives the app on iOS, so a
  /// reinstall found the old count and a new vault's first lock screen said "too many
  /// tries" before anything was typed (owner 2026-11-19). With no vault there is nothing
  /// to guess, so nothing is given away.
  static Future<void> forgetTriesWithoutVaults() async {
    await resetFails();
    await resetPasswordFails();
  }

  static Future<void> resetFails() async {
    _unsaved.remove(_fails);
    try {
      await _storage.write(key: _fails, value: '0');
      await TryWait.clear(_storage, _until);
    } catch (_) {}
  }

  /// The app no longer offers a PIN (decisions 2026-10-28): drop the PIN of every vault
  /// that opens with a password, then the device key once no PIN is left. A PIN-only
  /// vault (made before, never given a password) keeps its PIN and the key.
  static Future<void> retire(String libraryDir, {
    required int Function({required String dir}) forgetWithPassword,
    required List<int> Function({required String dir}) lengths,
  }) async {
    try {
      forgetWithPassword(dir: libraryDir);
      if (lengths(dir: libraryDir).isNotEmpty) return;
      await _storage.delete(key: _wrapped);
      await _storage.delete(key: _key);
      await resetFails();
    } catch (_) {} // tried again at the next lock screen
  }
}

/// A wait after wrong tries that changing the phone's date and time cannot shorten
/// (owner 2026-10-26). What is kept is the time left, not an end time: it goes down only
/// while the app runs, by the smaller of the wall clock and a monotonic clock, so moving
/// the date forward gains nothing and moving it back costs nothing. Time with the app
/// closed does not count.
abstract final class TryWait {
  static final _mono = Stopwatch()..start();
  /// Per wait, the monotonic reading at the last update in this run of the app.
  static final _seen = <String, Duration>{};

  @visibleForTesting
  static Duration Function() monotonic = () => _mono.elapsed;
  @visibleForTesting
  static DateTime Function() wall = DateTime.now;

  /// The wait as it was last known, for when the keystore does not answer.
  static final _left = <String, Duration>{};

  static Future<void> start(FlutterSecureStorage storage, String name, Duration wait) async {
    _seen[name] = monotonic();
    _left[name] = wait;
    try {
      await storage.write(key: name, value: '${wait.inMilliseconds}|${wall().millisecondsSinceEpoch}');
    } catch (_) {}
  }

  static Future<void> clear(FlutterSecureStorage storage, String name) async {
    _seen.remove(name);
    _left.remove(name);
    await storage.delete(key: name);
  }

  /// The end of the wait as the screen shows it (now plus what is left), or null.
  static Future<DateTime?> until(FlutterSecureStorage storage, String name) async {
    try {
      final parts = (await storage.read(key: name) ?? '').split('|');
      if (parts.length != 2) return null; // none, or an end time from before 0.1.76
      var left = Duration(milliseconds: int.tryParse(parts[0]) ?? 0);
      final stamp = DateTime.fromMillisecondsSinceEpoch(int.tryParse(parts[1]) ?? 0);
      final mono = monotonic();
      final before = _seen[name];
      if (before != null) {
        var gone = wall().difference(stamp);
        final monoGone = mono - before;
        if (monoGone < gone) gone = monoGone;
        if (gone > Duration.zero) left -= gone;
      }
      _seen[name] = mono;
      _left[name] = left;
      if (left <= Duration.zero) {
        await clear(storage, name);
        return null;
      }
      await storage.write(key: name, value: '${left.inMilliseconds}|${wall().millisecondsSinceEpoch}');
      return wall().add(left);
    } catch (_) {
      final known = _left[name];
      final seen = _seen[name];
      if (known == null || seen == null) return null;
      final left = known - (monotonic() - seen);
      return left > Duration.zero ? wall().add(left) : null;
    }
  }
}
