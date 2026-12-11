// The quick tour after a vault is made: tips over the vault's own page show once the new
// vault opens, Next moves on, Skip closes it, and "Set up sync now" lands on the Sync page
// (through Settings, so Back goes there). Settings → User guide runs it again and
// goes on into Settings.
// The Rust core is a fake.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cozysafe/biometric.dart';
import 'package:cozysafe/platform.dart';
import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/screens/new_vault.dart';
import 'package:cozysafe/screens/settings.dart';
import 'package:cozysafe/screens/tour.dart';
import 'package:cozysafe/screens/vault_home.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:cozysafe/src/rust/frb_generated.dart';
import 'package:cozysafe/sync/sync_screen.dart';
import 'package:cozysafe/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

const _vault = VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'v1', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false);

class _Fake implements RustLibApi {
  int created = 0;

  @override
  dynamic noSuchMethod(Invocation call) {
    final name = call.memberName.toString();
    if (name.contains('MinPasswordLength')) return 12;
    if (name.contains('MinPinLength')) return 6;
    if (name.contains('MinPasswordScore')) return 3;
    if (name.contains('PasswordProblem')) return PasswordProblem.none;
    if (name.contains('PasswordScore')) return 4;
    if (name.contains('HasVaults')) return true;
    if (name.contains('PrepareVault')) return '7F3A-9K2Q';
    if (name.contains('CreateVaultWithPassword')) {
      created++;
      return Future<VaultInfo>.value(_vault);
    }
    if (name.contains('SetPassword') || name.contains('SetIdentity')) return Future<VaultInfo>.value(_vault);
    if (name.contains('ListItems') || name.contains('ListHeld') || name.contains('ListTrash')) {
      return Future<List<ItemInfo>>.value(const []);
    }
    if (name.contains('PurgeExpired')) return Future<int>.value(0);
    if (name.contains('NewSecretKey')) return Uint8List.fromList(List.filled(16, 3));
    if (name.contains('BiometricEnabled') || name.contains('HasBiometricUnlock')) return false;
    if (name.contains('PinLengths')) return Uint32List.fromList([6]);
    if (name.contains('PinEnabled') || name.contains('AnyPassword')) return true;
    return null;
  }
}

late _Fake _fake;

Widget _app(Widget home) => MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    );

/// The owner's phone (iPhone 15 Pro Max): Settings' Left | Middle | Right switch needs
/// its width in the test font.
Future<void> _pump(WidgetTester t, Widget app) async {
  t.view.physicalSize = const Size(430, 932) * 3;
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(app);
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 8; i++) {
    await t.pump(const Duration(milliseconds: 300));
  }
  await t.pumpAndSettle();
}

void main() {
  setUpAll(() => RustLib.initMock(api: _fake = _Fake()));

  setUp(() {
    _fake.created = 0;
    Prefs.dir = Directory.systemTemp.createTempSync('prefs').path;
    BiometricUnlock.debugKind = null;
    // A phone with no biometrics: the test host's own (a Mac's Touch ID) is never asked.
    Device.debugDesktop = false;
    VaultHomeScreen.debugReveal = false;
    NewVaultScreen.debugWords = List.filled(24, 'word').join(' ');
    SyncScreen.debugLog = const [];
    SettingsScreen.debugSyncLog = const [];
    FlutterSecureStorage.setMockInitialValues({
      'pin-device-key': base64Encode(List.filled(16, 7)),
      'pin-fails': '0',
    });
  });

  tearDown(() {
    Device.debugDesktop = null;
    NewVaultScreen.debugWords = null;
    VaultHomeScreen.debugReveal = true;
    SyncScreen.debugLog = null;
    SettingsScreen.debugSyncLog = null;
  });

  testWidgets('Private is chosen at first: Next goes on at once; Top secret is one tap', (t) async {
    await _pump(t, _app(const NewVaultScreen(libraryDir: 'lib', first: false)));
    await _settle(t);
    FilledButton next() => t.widget<FilledButton>(find.descendant(of: find.byKey(const ValueKey('mode-next')), matching: find.byType(FilledButton)));
    expect(next().onPressed, isNotNull);
    Icon mark(String key) => t.widget<Icon>(find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(Icon)).last);
    expect(mark('mode-everyday').icon, Icons.radio_button_checked_rounded);
    await t.tap(find.byKey(const ValueKey('mode-top-secret')));
    await t.pump();
    expect(mark('mode-top-secret').icon, Icons.radio_button_checked_rounded);
    expect(next().onPressed, isNotNull);
  });

  testWidgets('with Face ID, its own step comes right after the password', (t) async {
    BiometricUnlock.debugKind = BiometricKind.face;
    await _pump(t, _app(const NewVaultScreen(libraryDir: 'lib', first: false)));
    await _settle(t);
    // Every vault chooses its own mode (ADR 0007); none is chosen for the person.
    await t.tap(find.byKey(const ValueKey('mode-everyday')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('mode-next')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('look-next')));
    await _settle(t);
    // Another vault on this device: its 24 words (the device's set, as chosen).
    await t.tap(find.byKey(const ValueKey('keys-next')));
    await _settle(t);
    const password = 'orange kettle whispers at dawn';
    await t.enterText(find.descendant(of: find.byKey(const ValueKey('new-password')), matching: find.byType(TextField)), password);
    await t.enterText(
        find.descendant(of: find.byKey(const ValueKey('new-password-again')), matching: find.byType(TextField)), password);
    await t.pump();
    await t.tap(find.byKey(const ValueKey('password-next')));
    await _settle(t);
    // The review: "Create vault" makes it.
    await t.tap(find.byKey(const ValueKey('review-create')));
    await _settle(t);
    expect(_fake.created, 1);
    expect(find.byKey(const ValueKey('bio-yes')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('bio-no')));
    await _settle(t);
    // Not now is asked once more (2026-12-11): still not now.
    await t.tap(find.byKey(const ValueKey('bio-later-no')));
    await _settle(t);
    // No look to pick (owner 2026-11-05): straight into the vault.
    expect(find.byType(VaultHomeScreen), findsOneWidget);
  });

  testWidgets('the tour shows after a vault is made, and Skip closes it', (t) async {
    await _pump(t, _app(const NewVaultScreen(libraryDir: 'lib', first: false)));
    await _settle(t);
    // Its mode → its words (the device's set) → the password, which makes the vault and
    // goes in. No Face ID on this device, so no Face ID step; no look to pick.
    // Every vault chooses its own mode (ADR 0007); none is chosen for the person.
    await t.tap(find.byKey(const ValueKey('mode-everyday')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('mode-next')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('look-next')));
    await _settle(t);
    // Another vault on this device: its 24 words (the device's set, as chosen).
    await t.tap(find.byKey(const ValueKey('keys-next')));
    await _settle(t);
    const password = 'orange kettle whispers at dawn';
    await t.enterText(find.descendant(of: find.byKey(const ValueKey('new-password')), matching: find.byType(TextField)), password);
    await t.enterText(
        find.descendant(of: find.byKey(const ValueKey('new-password-again')), matching: find.byType(TextField)), password);
    await t.pump();
    await t.tap(find.byKey(const ValueKey('password-next')));
    await _settle(t);
    // The review: "Create vault" makes it.
    await t.tap(find.byKey(const ValueKey('review-create')));
    await _settle(t);
    expect(_fake.created, 1);
    expect(find.byKey(const ValueKey('bio-yes')), findsNothing);

    // The tips cover the vault that just opened, starting at the add tiles (it is empty).
    expect(find.byType(VaultHomeScreen), findsOneWidget);
    expect(find.byType(CoachTour), findsOneWidget);
    expect(find.byKey(const ValueKey('tip-add')), findsOneWidget);
    expect(find.text('1/11'), findsOneWidget); // six here, five in Settings
    // A tap on the dim does nothing.
    await t.tapAt(const Offset(20, 300));
    await _settle(t);
    expect(find.byKey(const ValueKey('tip-add')), findsOneWidget);
    // Next moves on; Skip closes the tour and leaves the vault open.
    await t.tap(find.byKey(const ValueKey('tip-next')));
    await _settle(t);
    expect(find.byKey(const ValueKey('tip-items')), findsOneWidget);
    expect(find.text('2/11'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('tip-skip')));
    await _settle(t);
    expect(find.byType(CoachTour), findsNothing);
    expect(find.byType(VaultHomeScreen), findsOneWidget);
  });

  testWidgets('the first tour goes on into Settings: Sync, security, back up', (t) async {
    await _pump(t, _app(const VaultHomeScreen(libraryDir: 'lib', vault: _vault, tour: TourKind.created)));
    await _settle(t);
    expect(find.byType(CoachTour), findsOneWidget);
    // Add → items → the bar's tabs → Settings → the lock → a second copy.
    for (final id in ['add', 'items', 'tabs', 'settings', 'lock']) {
      expect(find.byKey(ValueKey('tip-$id')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('tip-next')));
      await _settle(t);
    }
    expect(find.byKey(const ValueKey('tip-copy')), findsOneWidget);
    expect(find.text('6/11'), findsOneWidget);
    expect(find.byKey(const ValueKey('tip-action')), findsNothing);
    await t.tap(find.byKey(const ValueKey('tip-next')));
    await _settle(t);
    expect(find.byType(SettingsScreen), findsOneWidget);
    for (final (i, id) in ['sync', 'security', 'shield', 'backup', 'guide'].indexed) {
      expect(find.byKey(ValueKey('tip-$id')), findsOneWidget, reason: id);
      expect(find.text('${i + 7}/11'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('tip-next')));
      await _settle(t);
    }
    expect(find.byType(CoachTour), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('after a restore the tour is the short one, and Settings runs it again', (t) async {
    await _pump(t, _app(const VaultHomeScreen(libraryDir: 'lib', vault: _vault, tour: TourKind.restored)));
    await _settle(t);
    // Add → items → the bar's tabs (an empty vault has them too) → Settings, then Done.
    expect(find.byKey(const ValueKey('tip-add')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('tip-next')));
    await _settle(t);
    await t.tap(find.byKey(const ValueKey('tip-next')));
    await _settle(t);
    expect(find.byKey(const ValueKey('tip-tabs')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('tip-next')));
    await _settle(t);
    expect(find.byKey(const ValueKey('tip-settings')), findsOneWidget);
    expect(find.byKey(const ValueKey('tip-skip')), findsNothing);
    await t.tap(find.byKey(const ValueKey('tip-next')));
    await _settle(t);
    expect(find.byType(CoachTour), findsNothing);
    // Settings → User guide (near the top): Settings closes and the tips start again on
    // the vault, then go on into Settings, counting on.
    await t.tap(find.byKey(const ValueKey('settings-button')));
    await _settle(t);
    expect(find.byType(CoachTour), findsNothing); // opening Settings alone shows no tips
    // Help is near the end of Settings, on its one page (2026-10-31): scroll to it.
    await t.scrollUntilVisible(find.byKey(const ValueKey('guide-row')), 200, scrollable: find.byType(Scrollable).first);
    // Rows are taller at the iPhone's 17 pt: bring the row clear of the bottom bar.
    await t.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('guide-row')));
    await _settle(t);
    expect(find.byType(SettingsScreen), findsNothing);
    // Add → items → tabs → Settings → the lock → a second copy (no button: Sync comes next).
    for (final (i, id) in ['add', 'items', 'tabs', 'settings', 'lock', 'copy'].indexed) {
      expect(find.byKey(ValueKey('tip-$id')), findsOneWidget);
      expect(find.text('${i + 1}/11'), findsOneWidget);
      expect(find.byKey(const ValueKey('tip-action')), findsNothing);
      await t.tap(find.byKey(const ValueKey('tip-next')));
      await _settle(t);
    }
    // In Settings: Sync → the keys → locking and privacy → Back up → the guide's own row.
    expect(find.byType(SettingsScreen), findsOneWidget);
    for (final (i, id) in ['sync', 'security', 'shield', 'backup', 'guide'].indexed) {
      expect(find.byKey(ValueKey('tip-$id')), findsOneWidget, reason: id);
      expect(find.text('${i + 7}/11'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('tip-next')));
      await _settle(t);
    }
    expect(find.byType(CoachTour), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });

  testWidgets('Skip on the vault page does not go on into Settings', (t) async {
    await _pump(t, _app(const VaultHomeScreen(libraryDir: 'lib', vault: _vault)));
    await _settle(t);
    await t.tap(find.byKey(const ValueKey('settings-button')));
    await _settle(t);
    // Help is near the end of Settings, on its one page (2026-10-31): scroll to it.
    await t.scrollUntilVisible(find.byKey(const ValueKey('guide-row')), 200, scrollable: find.byType(Scrollable).first);
    // Rows are taller at the iPhone's 17 pt: bring the row clear of the bottom bar.
    await t.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('guide-row')));
    await _settle(t);
    expect(find.byKey(const ValueKey('tip-add')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('tip-skip')));
    await _settle(t);
    expect(find.byType(CoachTour), findsNothing);
    expect(find.byType(SettingsScreen), findsNothing);
  });

  testWidgets('with "Lock as soon as I leave" off, the lock tip says so', (t) async {
    Prefs.write('lock-on-leave', '0');
    await _pump(t, _app(const VaultHomeScreen(libraryDir: 'lib', vault: _vault, tour: TourKind.created)));
    await _settle(t);
    for (var i = 0; i < 4; i++) {
      await t.tap(find.byKey(const ValueKey('tip-next')));
      await _settle(t);
    }
    expect(find.byKey(const ValueKey('tip-lock')), findsOneWidget);
    expect(find.textContaining('also while you are away'), findsOneWidget);
  });
}
