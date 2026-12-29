import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'platform.dart';
import 'prefs.dart';
import 'src/rust/api/vault.dart' as rust;

/// One set of 24 words kept in the cloud: the key, and the codes of the vaults that use it
/// (ADR 0008), so a new phone knows which set opens which vault.
class KeyCopy {
  const KeyCopy(this.key, this.vaults, [this.looks = const {}]);
  final Uint8List key;
  final List<String> vaults;
  /// A vault's icon and colour by its code (`icon/color`), when the device that kept the
  /// copy knew them: vaults have no name, so a new phone shows each code beside its badge.
  /// Absent in copies kept before 1.0.8.
  final Map<String, ({String icon, String color})> looks;
}

/// The 24 words kept in the person's iCloud Keychain too, as a synchronizable keychain
/// item that Apple encrypts end to end; on Android in Google Block Store (BlockStore.kt),
/// only when Google encrypts it end to end (the phone has a screen lock). A new phone
/// signed in to the same account finds the words and asks only for the vault password.
/// The trade: whoever takes over the account has the words, and still needs the password.
///
/// Offered when a vault is made, on by default for an everyday vault (owner 2026-11-05:
/// security first, not to the extreme); never for a Top secret one, and never for a set
/// a Top secret vault also uses. Each set is its own item, named by the key's public
/// fingerprint (`secret-key.<4 hex>`), holding the key and the codes of its vaults: a
/// device with several vaults or sets keeps one copy per set, none overwriting another.
/// Never the PIN's device key: that one stays in this phone's chip.
abstract final class KeyBackup {
  static const _prefix = 'secret-key.';
  /// Before ADR 0008 one copy, named only `secret-key`: still read on a new phone.
  static const _legacy = 'secret-key';
  static const _android = MethodChannel('cozysafe/blockstore');

  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accountName: 'cozysafe.secret-key.icloud',
      accessibility: KeychainAccessibility.first_unlock,
      synchronizable: true,
    ),
  );

  /// For tests and mockups.
  @visibleForTesting
  static bool? debugSupported;

  /// iPhone (iCloud Keychain) and Android (Block Store). Not on computers: no system
  /// store there that syncs end to end for a sandboxed or unsigned app.
  static bool get supported => debugSupported ?? (Device.iOS || Device.android);

  /// For tests and mockups: the Google wording on any platform.
  @visibleForTesting
  static bool? debugGoogle;

  /// Google Block Store (Android) rather than the iCloud Keychain.
  static bool get google => debugGoogle ?? Device.android;

  /// For tests: what the cloud holds, instead of the real store.
  @visibleForTesting
  static Map<String, String>? debugStore;

  static String _pref(String fp) => 'key-backup.$fp';
  static String _savedPref(String fp) => 'key-backup-ms.$fp';
  // What the copy last said of a vault: `<fingerprint>/<icon>/<color>`, so opening it
  // again reads nothing from the cloud.
  static String _namedPref(String code) => 'key-backup-named.$code';

  /// When this device last kept the set with this key there; null when not known (kept
  /// before 1.0.8, or by another device).
  static DateTime? savedAt(Uint8List key) {
    final ms = int.tryParse(Prefs.read(_savedPref(rust.secretKeyFingerprint(key: key))) ?? '');
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  /// This device put a copy of the set with this key there (and has not taken it out).
  static bool isOn(Uint8List key) => Prefs.read(_pref(rust.secretKeyFingerprint(key: key))) == '1';

  static Future<bool> _write(String name, String value) async {
    if (debugStore case final s?) {
      s[name] = value;
      return true;
    }
    if (Device.android) {
      return await _android.invokeMethod<bool>('store', {'key': name, 'bytes': Uint8List.fromList(utf8.encode(value))}) ?? false;
    }
    await _storage.write(key: name, value: value);
    return await _storage.read(key: name) == value;
  }

  static Future<String?> _read(String name) async {
    if (debugStore case final s?) return s[name];
    if (Device.android) {
      final b = await _android.invokeMethod<Uint8List>('find', {'key': name});
      return b == null ? null : utf8.decode(b, allowMalformed: true);
    }
    return _storage.read(key: name);
  }

  static Future<void> _delete(String name) async {
    if (debugStore case final s?) {
      s.remove(name);
      return;
    }
    if (Device.android) {
      await _android.invokeMethod<bool>('delete', {'key': name});
      return;
    }
    await _storage.delete(key: name);
  }

  static Future<List<String>> _names() async {
    if (debugStore case final s?) return s.keys.toList();
    if (Device.android) return (await _android.invokeListMethod<String>('keys')) ?? const [];
    return (await _storage.readAll()).keys.toList();
  }

  static KeyCopy? _parse(String? value) {
    if (value == null) return null;
    try {
      final j = jsonDecode(value) as Map<String, dynamic>;
      final looks = <String, ({String icon, String color})>{};
      // `looks` was added beside `vaults`, not inside it: an older app still reads the copy.
      if (j['looks'] case final Map<String, dynamic> m) {
        for (final MapEntry(key: code, :value) in m.entries) {
          if (value case final String v when v.contains('/')) {
            looks[code] = (icon: v.substring(0, v.indexOf('/')), color: v.substring(v.indexOf('/') + 1));
          }
        }
      }
      return KeyCopy(base64Decode(j['key'] as String), [for (final v in j['vaults'] as List) v as String], looks);
    } catch (_) {
      // Before ADR 0008 the value was the bare key in base 64.
      try {
        return KeyCopy(base64Decode(value), const []);
      } catch (_) {
        return null;
      }
    }
  }

  /// Keep the set with [key] there, adding [vault] (its code) to the vaults it names, with
  /// its [icon] and [color] when given; true once it reads back. False when the store keeps
  /// nothing (no screen lock on Android, signed out of iCloud).
  static Future<bool> save(Uint8List key, {String? vault, String? icon, String? color}) async {
    if (!supported) return false;
    final fp = rust.secretKeyFingerprint(key: key);
    if (fp.isEmpty) return false;
    try {
      final name = '$_prefix$fp';
      final had = _parse(await _read(name));
      // The same fingerprint for another key (one set in 65 536): keep both, the newer
      // under the same name would overwrite the other, so it is refused instead.
      if (had != null && !listEquals(had.key, key)) return false;
      final vaults = {...?had?.vaults, ?vault}.toList();
      final looks = {
        for (final MapEntry(key: code, value: look) in (had?.looks ?? const {}).entries) code: '${look.icon}/${look.color}',
        if (vault != null && (icon ?? '').isNotEmpty && (color ?? '').isNotEmpty) vault: '$icon/$color',
      };
      final ok = await _write(name, jsonEncode({'v': 1, 'key': base64Encode(key), 'vaults': vaults, if (looks.isNotEmpty) 'looks': looks}));
      if (ok) {
        Prefs.write(_pref(fp), '1');
        Prefs.write(_savedPref(fp), '${DateTime.now().millisecondsSinceEpoch}');
        _due({..._dueNow()}..remove(fp)); // kept again: no longer to be taken out
        if (vault != null) Prefs.write(_namedPref(vault), '$fp/${icon ?? ''}/${color ?? ''}');
      }
      return ok;
    } catch (_) {
      return false;
    }
  }

  /// A vault opened whose set is in the cloud: name it there, with its look, when the copy
  /// does not yet (a copy kept before 1.0.8 names no look, and the look can change), so a
  /// new phone shows its badge. Silent; nothing when the copy already says so.
  static Future<void> name(Uint8List key, {required String vault, required String icon, required String color}) async {
    if (!supported || vault.isEmpty || !isOn(key)) return;
    final fp = rust.secretKeyFingerprint(key: key);
    if (Prefs.read(_namedPref(vault)) == '$fp/$icon/$color') return;
    try {
      final had = _parse(await _read('$_prefix$fp'));
      if (had == null || !listEquals(had.key, key)) return;
      final look = had.looks[vault];
      if (had.vaults.contains(vault) && (icon.isEmpty || color.isEmpty || look == (icon: icon, color: color))) {
        Prefs.write(_namedPref(vault), '$fp/$icon/$color');
        return;
      }
    } catch (_) {
      return;
    }
    await save(key, vault: vault, icon: icon, color: color);
  }

  /// Take the set with [key] out (from every device signed in to the account), whatever
  /// this device remembers of it: another one, or an install before, may have put it there.
  /// True once nothing is found there any more, and only then does this device say "off".
  /// Not confirmed (offline, the store not answering): with [later] it is tried again at
  /// the next openings ([finishRemovals]).
  static Future<bool> remove(Uint8List key, {bool later = true}) async {
    if (!supported) return true;
    final fp = rust.secretKeyFingerprint(key: key);
    if (fp.isEmpty) return true;
    var gone = false;
    try {
      gone = await _take('$_prefix$fp', key);
      // The one copy of before ADR 0008, when it is this set.
      if (_parse(await _read(_legacy)) case final old? when listEquals(old.key, key)) {
        gone = await _take(_legacy, key) && gone;
      }
    } catch (_) {
      gone = false;
    }
    if (gone) {
      Prefs.write(_pref(fp), '0');
      _due({..._dueNow()}..remove(fp));
    } else if (later) {
      _due({..._dueNow(), fp});
    }
    return gone;
  }

  /// Delete [name] and look again. Another set under the same short name (one in 65 536)
  /// is not this one's to delete.
  static Future<bool> _take(String name, Uint8List? key) async {
    final had = await _read(name);
    if (had == null) return true;
    if (key != null) {
      if (_parse(had) case final copy? when !listEquals(copy.key, key)) return true;
    }
    await _delete(name);
    return await _read(name) == null;
  }

  static const _duePref = 'key-backup-due';
  static Set<String> _dueNow() => (Prefs.read(_duePref) ?? '').split(',').where((fp) => fp.isNotEmpty).toSet();
  static void _due(Set<String> fps) {
    if (!setEquals(fps, _dueNow())) Prefs.write(_duePref, fps.join(','));
  }

  /// Copies that had to go and were not confirmed gone: tried again. As a vault opens.
  static Future<void> finishRemovals() async {
    if (!supported) return;
    for (final fp in _dueNow()) {
      try {
        if (!await _take('$_prefix$fp', null)) continue;
        // Kept again meanwhile by the person: save() took it off the list.
        if (!_dueNow().contains(fp)) continue;
        Prefs.write(_pref(fp), '0');
        _due({..._dueNow()}..remove(fp));
      } catch (_) {} // still due
    }
  }

  /// On a new phone: every set kept there, the one-copy form of before ADR 0008 too.
  static Future<List<KeyCopy>> findAll() async {
    if (!supported) return const [];
    try {
      final out = <KeyCopy>[];
      for (final name in await _names()) {
        if (name != _legacy && !name.startsWith(_prefix)) continue;
        final copy = _parse(await _read(name));
        if (copy != null && !out.any((c) => listEquals(c.key, copy.key))) out.add(copy);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
