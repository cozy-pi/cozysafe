// A restore beside a vault says when its password is another vault's here, so it could be
// used to guess that password. Now the vaults here are asked only once the restored one has
// opened with its own words and password, each time costs a try in the lock screen's
// count, and nothing is asked during its wait.

import 'dart:io';
import 'dart:typed_data';

import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/screens/backup_password.dart';
import 'package:cozysafe/screens/restore_flow.dart';
import 'package:cozysafe/screens/unlock.dart';
import 'package:cozysafe/secret_key_store.dart';
import 'package:cozysafe/src/rust/api/sync.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:cozysafe/src/rust/frb_generated.dart';
import 'package:cozysafe/sync/drive_join.dart';
import 'package:cozysafe/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _info = VaultInfo(code: '', libraryDir: '/new', id: 'v2', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false);

class _Fake implements RustLibApi {
  bool vaultHere = true;
  /// The restored vault opens with the password typed.
  bool opens = true;
  PasswordClash clash = PasswordClash.otherVault;
  final calls = <String>[];

  @override
  dynamic noSuchMethod(Invocation call) {
    final n = call.memberName.toString();
    bool log(String name) {
      if (!n.contains(name)) return false;
      calls.add(name);
      return true;
    }

    if (log('ImportBackup')) return Future<int>.value(1);
    if (log('PasswordClash')) return Future.value(clash);
    if (log('LibraryOpensWith')) return Future.value(opens);
    if (log('DiscardRestored')) return Future<void>.value();
    if (log('DriveJoin')) {
      return Future.value(opens
          ? const JoinResult(outcome: JoinOutcome.joined, vault: _info)
          : const JoinResult(outcome: JoinOutcome.wrongPassword));
    }
    if (log('SetPassword')) return Future<VaultInfo>.error(VaultError.passwordInUse);
    if (n.contains('HasVaults')) return vaultHere;
    if (n.contains('SecretKeyFits') || n.contains('SetSecretKey')) return true;
    if (n.contains('ParseSecretKey')) return Uint8List(32);
    if (n.contains('NewLibraryDir')) return '/new';
    if (n.contains('SecretKeyFingerprint')) return 'a1b2';
    if (n.contains('PinLengths')) return Uint32List(0);
    if (n.contains('ForgetPins')) return 0;
    if (n.contains('AnyPassword')) return true;
    if (n.contains('HasBiometricUnlock')) return false;
    if (n.contains('MinPasswordLength')) return 12;
    if (n.contains('MinPasswordScore')) return 3;
    if (n.contains('PasswordScore')) return 4;
    if (n.contains('PasswordProblem')) return PasswordProblem.none;
    if (log('UnlockWith')) return Future<VaultInfo?>.value();
    if (log('ApiVaultUnlock')) return Future<VaultInfo?>.error(VaultError.storage);
    return null;
  }
}

late _Fake _fake;
const _store = FlutterSecureStorage();

Future<void> _pump(WidgetTester t, Widget home) async {
  t.view.physicalSize = const Size(430, 932) * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    theme: buildTheme(Brightness.light),
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ));
  await t.pump();
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 300));
  }
}

Finder _field(String key) => find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField)).first;

Future<void> _file(WidgetTester t) async {
  await _pump(t, const RestoreKeysScreen(libraryDir: '/lib', filePath: '/b.cozysafe', fileName: 'b.cozysafe'));
  await t.enterText(_field('restore-words'), 'abandon ability');
  await t.enterText(_field('restore-password'), 'a guessed password');
  await t.pump();
  t.widget<TextField>(_field('restore-password')).onSubmitted!('');
  await _settle(t);
}

Future<void> _drive(WidgetTester t) async {
  DriveJoinScreen.debugSession = (email: 'a@example.com', token: 't');
  addTearDown(() => DriveJoinScreen.debugSession = null);
  await _pump(t, const DriveJoinScreen(libraryDir: '/lib'));
  await t.enterText(_field('join-words'), 'abandon ability');
  await t.enterText(_field('join-password'), 'a guessed password');
  await t.pump();
  t.widget<TextField>(_field('join-password')).onSubmitted!('');
  await _settle(t);
}

void main() {
  final l = lookupAppLocalizations(const Locale('en'));
  setUpAll(() => RustLib.initMock(api: _fake = _Fake()));
  setUp(() {
    Prefs.dir = Directory.systemTemp.createTempSync('prefs').path;
    FlutterSecureStorage.setMockInitialValues({});
    _fake
      ..vaultHere = true
      ..opens = true
      ..clash = PasswordClash.otherVault
      ..calls.clear();
  });
  tearDown(() => Prefs.dir = '');

  Future<String> fails() async => await _store.read(key: 'password-fails') ?? '0';

  testWidgets('a file whose password is another vault\'s here: one try, and nothing is left of it', (t) async {
    await _file(t);
    expect(_fake.calls, ['ImportBackup', 'LibraryOpensWith', 'PasswordClash', 'DiscardRestored']);
    expect(await fails(), '1');
    expect(find.textContaining(l.errorPasswordInUse), findsOneWidget);
    expect(await _store.read(key: 'secret-key'), isNull);
  });

  testWidgets('a password that does not open the backup itself says nothing of the vaults here', (t) async {
    _fake.opens = false;
    await _file(t);
    expect(_fake.calls, isNot(contains('PasswordClash')));
    expect(_fake.calls, isNot(contains('ApiVaultUnlock')));
    expect(await fails(), '0');
    expect(find.byType(UnlockScreen), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('the tenth try starts the wait, and then nothing is even read', (t) async {
    FlutterSecureStorage.setMockInitialValues({'password-fails': '9'});
    await _file(t);
    expect(await PinStore.passwordWaitUntil(), isNotNull);
    _fake.calls.clear();
    t.widget<TextField>(_field('restore-password')).onSubmitted!('');
    await _settle(t);
    expect(_fake.calls, isEmpty);
    expect(find.textContaining('Too many tries'), findsOneWidget);
  });

  testWidgets('with no vault here a restore costs nothing and waits for nothing', (t) async {
    FlutterSecureStorage.setMockInitialValues({'password-fails': '3'});
    _fake.vaultHere = false;
    await _file(t);
    expect(_fake.calls, ['ImportBackup', 'ApiVaultUnlock']);
    expect(await fails(), '3');
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('from Google Drive: the same', (t) async {
    await _drive(t);
    expect(_fake.calls, ['DriveJoin', 'PasswordClash', 'DiscardRestored']);
    expect(await fails(), '1');
    expect(find.textContaining(l.errorPasswordInUse), findsOneWidget);
    _fake
      ..opens = false
      ..calls.clear();
    t.widget<TextField>(_field('join-password')).onSubmitted!('');
    await _settle(t);
    expect(_fake.calls, ['DriveJoin']);
    expect(await fails(), '1');
  });

  testWidgets('a new password compared with another vault\'s here costs a try too', (t) async {
    final real = PinStore.vaultsHere;
    addTearDown(() => PinStore.vaultsHere = real);
    Future<void> save() async {
      await _pump(t, BackupPasswordScreen(key: UniqueKey(), libraryDir: '/lib', change: true));
      for (final f in [0, 1]) {
        await t.enterText(find.byType(TextField).at(f), 'a guessed password');
      }
      await t.pump();
      await t.tap(find.byKey(const ValueKey('backup-password-save')));
      await _settle(t);
    }

    PinStore.vaultsHere = () => ['one'];
    await save();
    expect(await fails(), '0', reason: 'no other vault to guess at');
    PinStore.vaultsHere = () => ['one', 'two'];
    await save();
    expect(await fails(), '1');
    expect(_fake.calls, ['SetPassword', 'SetPassword']);
  });
}
