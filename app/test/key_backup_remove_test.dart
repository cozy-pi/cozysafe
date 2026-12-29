// Taking the 24 words out of iCloud Keychain / Google Block Store (ADR 0008): "off" is
// said only once nothing is found there, what could not be taken out is tried again, and a
// Top secret vault's set goes whatever this device remembers of it.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cozysafe/key_backup.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/secret_key_store.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:cozysafe/src/rust/frb_generated.dart';
import 'package:cozysafe/top_secret_mode.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Fake implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation call) =>
      call.memberName.toString().contains('SecretKeyFingerprint') ? 'a1b2' : null;
}

/// A store that does not delete while [stuck].
class _Cloud implements Map<String, String> {
  final held = <String, String>{};
  bool stuck = false;
  @override
  String? operator [](Object? key) => held[key];
  @override
  void operator []=(String key, String value) => held[key] = value;
  @override
  String? remove(Object? key) => stuck ? null : held.remove(key);
  @override
  Iterable<String> get keys => held.keys;
  @override
  dynamic noSuchMethod(Invocation call) => super.noSuchMethod(call);
}

void main() {
  final key = Uint8List.fromList(List.filled(32, 9));
  late _Cloud cloud;

  setUpAll(() => RustLib.initMock(api: _Fake()));
  setUp(() async {
    Prefs.dir = Directory.systemTemp.createTempSync('prefs').path;
    KeyBackup.debugSupported = true;
    KeyBackup.debugStore = cloud = _Cloud();
    FlutterSecureStorage.setMockInitialValues({});
    await SecretKeyStore.write(key);
  });
  tearDown(() {
    KeyBackup.debugSupported = null;
    KeyBackup.debugStore = null;
    TopSecretMode.on = false;
    Prefs.dir = '';
  });

  VaultInfo vault({required bool topSecret}) => VaultInfo(
      code: '', libraryDir: '', id: 'v', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: topSecret);

  test('a copy that did not go is still said to be there, and goes at a later opening', () async {
    expect(await KeyBackup.save(key), isTrue);
    cloud.stuck = true;
    expect(await KeyBackup.remove(key), isFalse);
    expect(KeyBackup.isOn(key), isTrue);
    TopSecretMode.opened(vault(topSecret: false));
    await pumpEventQueue();
    expect(cloud.held, hasLength(1));
    cloud.stuck = false;
    TopSecretMode.opened(vault(topSecret: false));
    await pumpEventQueue();
    expect(cloud.held, isEmpty);
    expect(KeyBackup.isOn(key), isFalse);
  });

  test('kept again by the person, it is no longer taken out', () async {
    await KeyBackup.save(key);
    cloud.stuck = true;
    await KeyBackup.remove(key);
    cloud.stuck = false;
    expect(await KeyBackup.save(key), isTrue);
    await KeyBackup.finishRemovals();
    expect(cloud.held, hasLength(1));
  });

  test('a Top secret vault opening takes its set out, kept by this device or not', () async {
    await KeyBackup.save(key);
    cloud.held['secret-key'] = base64Encode(key); // the one copy of before ADR 0008
    Prefs.write('key-backup.a1b2', '0'); // another device, or an install before, kept it
    TopSecretMode.opened(vault(topSecret: true));
    await pumpEventQueue();
    expect(cloud.held, isEmpty);
  });

  test('another set under the same short name stays', () async {
    cloud.held['secret-key.a1b2'] = jsonEncode({'v': 1, 'key': base64Encode(List.filled(32, 1)), 'vaults': <String>[]});
    expect(await KeyBackup.remove(key), isTrue);
    expect(cloud.held, hasLength(1));
  });
}
