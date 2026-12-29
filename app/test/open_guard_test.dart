// A vault open before its own page is there (a new one at its last step, a restore still
// bringing its items down, the Face ID question) locks by the same rules as the vault
// screen: leaving the app, or no touch for the auto-lock time.

import 'dart:io';
import 'dart:typed_data';

import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/lock_guard.dart';
import 'package:cozysafe/open_guard.dart';
import 'package:cozysafe/platform.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/privacy.dart';
import 'package:cozysafe/screens/unlock.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:cozysafe/src/rust/frb_generated.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Fake implements RustLibApi {
  bool open = false;
  int locks = 0;
  @override
  dynamic noSuchMethod(Invocation call) {
    final n = call.memberName.toString();
    if (n.contains('OpenVaultInfo')) {
      return open
          ? const VaultInfo(code: '', libraryDir: '', id: 'v', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false)
          : null;
    }
    if (n.contains('BeginLock')) {
      locks++;
      open = false;
      return null;
    }
    if (n.contains('PinLengths')) return Uint32List(0);
    if (n.contains('ForgetPins')) return 0;
    if (n.contains('AnyPassword')) return true;
    if (n.contains('HasBiometricUnlock')) return false;
    return null;
  }
}

late _Fake _fake;

void main() {
  setUpAll(() => RustLib.initMock(api: _fake = _Fake()));
  final nav = GlobalKey<NavigatorState>();
  setUp(() {
    Device.debugDesktop = false;
    Prefs.dir = Directory.systemTemp.createTempSync('prefs').path;
    FlutterSecureStorage.setMockInitialValues({});
    LockGuard.clear();
    _fake
      ..open = true
      ..locks = 0;
    OpenGuard.start(navigator: nav, libraryDir: '/lib');
  });
  tearDown(() {
    OpenGuard.stop();
    Device.debugDesktop = null;
    Prefs.dir = '';
  });

  Future<void> page(WidgetTester t) => t.pumpWidget(MaterialApp(
        navigatorKey: nav,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: Text('restoring')),
      ));

  void leave(WidgetTester t) {
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
  }

  Future<void> comeBack(WidgetTester t) async {
    for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pump();
    await t.pump();
  }

  testWidgets('left: locked at once, and the lock screen is there on return', (t) async {
    await page(t);
    final opening = OpenGuard.opened();
    leave(t);
    expect(_fake.locks, 1);
    expect(opening.locked, isTrue);
    await comeBack(t);
    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(find.text('restoring'), findsNothing);
  });

  testWidgets('left with a vault open and nobody having said so: locked too', (t) async {
    await page(t);
    leave(t);
    expect(_fake.locks, 1);
    await comeBack(t);
  });

  testWidgets('the system asking for Face ID or the passcode does not lock it', (t) async {
    await page(t);
    OpenGuard.opened();
    await PrivacyCover.whileAsking(() async {
      leave(t); // Android's passcode page
      await comeBack(t);
    });
    expect(_fake.locks, 0);
    expect(find.text('restoring'), findsOneWidget);
    OpenGuard.handedOver();
  });

  testWidgets('no touch for the auto-lock time locks it; a touch starts the time again', (t) async {
    await page(t);
    OpenGuard.opened();
    await t.pump(const Duration(seconds: 100));
    await t.tap(find.text('restoring'));
    await t.pump(const Duration(seconds: 100));
    expect(_fake.locks, 0);
    await t.pump(const Duration(seconds: 30));
    expect(_fake.locks, 1);
    await t.pump();
    expect(find.byType(UnlockScreen), findsOneWidget);
  });

  testWidgets('no vault open, or its page there: leaving is none of its business', (t) async {
    await page(t);
    _fake.open = false;
    leave(t);
    await comeBack(t);
    expect(_fake.locks, 0);
    _fake.open = true;
    LockGuard.onActivity = () {}; // the vault screen
    addTearDown(() => LockGuard.onActivity = null);
    leave(t);
    await comeBack(t);
    expect(_fake.locks, 0);
  });
}
