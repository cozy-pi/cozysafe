// Renders the real screens on several devices for safe.cozypi.com, in English and
// Vietnamese, light and dark. Rust is a fake holding sample items; photos come from
// test/preview_assets (free photos, not in git). Off by default:
//   flutter test test/website_shots_test.dart --update-goldens --dart-define=SHOTS=true
// Output: test/website/<device>-<screen>-<lang>-<light|dark>.png (not committed);
// website/shots.sh turns them into the site's WebP files.
// The same screens in the sizes the stores ask for (add --dart-define=STORE=true):
//   test/store/<device>-<screen>-<lang>-light.png (not committed): the screen on a device,
//   under a headline (store_frame.dart); the bare screens stay in test/store_raw.
//   iphone 1206x2622 (App Store 6.3"), ipad 2064x2752 (App Store 13"), play 1080x1920 (Google Play, 9:16),
//   mac 2880x1800 (Mac App Store), windows 1920x1080 (Microsoft Store), since 2026-12-08.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PictureRecorder, ImageByteFormat;

import 'package:cozysafe/biometric.dart';
import 'package:cozysafe/item_kind.dart';
import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/screens/settings.dart';
import 'package:cozysafe/screens/unlock.dart';
import 'package:cozysafe/screens/vault_home.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:cozysafe/src/rust/frb_generated.dart';
import 'package:cozysafe/sync/auto_sync.dart';
import 'package:cozysafe/sync/sync_screen.dart';
import 'package:cozysafe/theme.dart';
import 'package:cozysafe/widgets/private_thumb.dart';
import 'package:cozysafe/widgets/readable.dart';
import 'package:cozysafe/widgets/vault_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'store_frame.dart';

const _enabled = bool.fromEnvironment('SHOTS');
final _now = DateTime.now().millisecondsSinceEpoch;
const _day = 86400000;

/// The sample photos (tools/sample-photos) in the order the Library shows them.
const _photoOrder = [
  '20', '13', '15', '14', '16', '18', '24', '19', '17', '23', '02', '21', '05', '22', '03', '04', '11', '01', //
  '31', '30', '35', '33', '25', '28', '36', '32', '27', '29', '26', '34', '10', '08', '09', '06', '07',
];

/// The photo the `photo` screen opens, counted in the Library.
const _openedPhoto = 3;

const _store = bool.fromEnvironment('STORE');

/// Window size in points, the system bars' safe areas (top, bottom), pixels per point.
const _devices = _store
    ? {
        'iphone': (Size(402, 874), 62.0, 34.0, 3.0),
        'ipad': (Size(1032, 1376), 24.0, 20.0, 2.0),
        // iPhone Duo (App Store, 2026-11): outer display 1398x2034, inner 2007x2853 px.
        'duo-outer': (Size(466, 678), 54.0, 34.0, 3.0),
        'duo-inner': (Size(669, 951), 54.0, 34.0, 3.0),
        'play': (Size(360, 640), 24.0, 16.0, 3.0),
        'mac': (Size(1440, 900), 0.0, 0.0, 2.0),
        'windows': (Size(1920, 1080), 0.0, 0.0, 1.0),
      }
    : {
        'iphone': (Size(390, 844), 47.0, 34.0, 2.0),
        'android': (Size(412, 915), 32.0, 24.0, 2.0),
        'ipad': (Size(820, 1180), 24.0, 20.0, 2.0),
        'mac': (Size(1200, 760), 0.0, 0.0, 2.0),
      };

ItemInfo _item(String id, String kind, String name, int sizeBytes,
        {int ago = 0, int? duration, List<String> tags = const [], String account = '', bool fav = false}) =>
    ItemInfo(
      id: id.padRight(32, '_'),
      kind: kind,
      name: name,
      mime: kind == ItemKind.photo ? 'image/jpeg' : (name.endsWith('.pdf') ? 'application/pdf' : 'text/plain'),
      createdMs: _now - ago,
      sizeBytes: BigInt.from(sizeBytes),
      durationMs: duration,
      tagIds: [for (final t in tags) t.padRight(32, '_')],
      isFavorite: fav,
      modifiedMs: _now - ago, account: account, hosts: const [], passkeys: const [], hasOtp: false,
    );

/// What people keep in a vault, named in each language: (en, vi).
List<ItemInfo> _items(String lang) {
  String n((String, String) p) => lang == 'vi' ? p.$2 : p.$1;
  return [
    _item('t1', ItemKind.tag, n(('ID documents', 'Giấy tờ tùy thân')), 0),
    _item('t2', ItemKind.tag, n(('Passport', 'Hộ chiếu')), 0),
    _item('t3', ItemKind.tag, n(('Travel', 'Du lịch')), 0),
    _item('t4', ItemKind.tag, n(('Family', 'Gia đình')), 0),
    _item('t5', ItemKind.tag, n(('Health', 'Sức khoẻ')), 0),
    _item('t6', ItemKind.tag, n(('Home', 'Nhà cửa')), 0),
    _item('t7', ItemKind.tag, n(('Passwords', 'Mật khẩu')), 0),
    _item('t8', ItemKind.tag, n(('Work', 'Công việc')), 0),
    // Full rows of four in the Library, the stores' first picture: 8 today, 4 yesterday.
    for (var i = 0; i < 7; i++)
      _item('p$i', ItemKind.photo, 'IMG_${4810 + i}.HEIC', 2400000 + i * 90000, ago: i * 600000,
          tags: i == 2 ? ['t1', 't2'] : (i < 2 ? ['t4'] : [])),
    _item('v1', ItemKind.video, n(('Birthday party.MOV', 'Sinh nhật bé Na.MOV')), 38400000, ago: 3600000, duration: 42000, tags: ['t4']),
    for (var i = 7; i < 10; i++) _item('p$i', ItemKind.photo, 'IMG_${4790 + i}.HEIC', 2100000, ago: _day + i * 300000),
    _item('v2', ItemKind.video, n(('Beach trip.MOV', 'Đi biển Quy Nhơn.MOV')), 126000000, ago: _day + 3600000, duration: 197000, tags: ['t3', 't4']),
    for (var i = 10; i < 16; i++)
      _item('p$i', ItemKind.photo, 'IMG_${4700 + i}.HEIC', 1900000, ago: _day * (20 + i), tags: i < 13 ? ['t3'] : []),
    // A wider grid needs more to look full: 12 today, 6 yesterday, 12 last month.
    if (_wide) ...[
      for (var i = 16; i < 20; i++) _item('p$i', ItemKind.photo, 'IMG_${4830 + i}.HEIC', 2000000, ago: 4200000 + i * 60000),
      for (var i = 20; i < 22; i++) _item('p$i', ItemKind.photo, 'IMG_${4780 + i}.HEIC', 2000000, ago: _day + 4200000 + i * 60000),
      for (var i = 22; i < 28; i++) _item('p$i', ItemKind.photo, 'IMG_${4690 + i}.HEIC', 2000000, ago: _day * 37 + i * 60000),
    ],
    _item('a1', ItemKind.audio, n(('Meeting with the lawyer.m4a', 'Cuộc họp với luật sư.m4a')), 6100000, ago: 7200000, duration: 768000, tags: ['t8']),
    _item('a2', ItemKind.audio, n(('Doctor on Mum\'s medicine.m4a', 'Bác sĩ dặn về thuốc của mẹ.m4a')), 1500000, ago: _day, duration: 185000, tags: ['t5']),
    _item('a3', ItemKind.audio, n(('House deposit agreement.m4a', 'Thoả thuận đặt cọc nhà.m4a')), 11600000, ago: _day * 8, duration: 1450000, tags: ['t6']),
    _item('a4', ItemKind.audio, n(('Ideas for the garden.m4a', 'Ý tưởng làm vườn.m4a')), 900000, ago: _day * 19, duration: 96000),
    _item('n1', ItemKind.note, n(('Wi-Fi at Grandma\'s', 'Wifi nhà bà ngoại')), 120, tags: ['t7']),
    _item('n2', ItemKind.note, n(('Bank accounts', 'Tài khoản ngân hàng')), 640, ago: _day),
    _item('n3', ItemKind.note, n(('Mum\'s medicine', 'Thuốc của mẹ')), 420, ago: _day * 3, tags: ['t5']),
    _item('n4', ItemKind.note, n(('Passport and visa', 'Hộ chiếu và visa')), 260, ago: _day * 9, tags: ['t1', 't2', 't3']),
    _item('n5', ItemKind.note, n(('Router and security camera', 'Mật khẩu router và camera an ninh')), 300, ago: _day * 15, tags: ['t7', 't6']),
    _item('n6', ItemKind.note, n(('Holiday gift list', 'Danh sách quà Tết')), 90, ago: _day * 30, tags: ['t4']),
    _item('n7', ItemKind.note, n(('Safe combination', 'Mã két sắt')), 40, ago: _day * 60, tags: ['t7', 't6']),
    _item('n8', ItemKind.note, n(('Car insurance', 'Thông tin bảo hiểm xe')), 520, ago: _day * 75),
    _item('n9', ItemKind.note, n(('Recovery codes', 'Mã khôi phục tài khoản')), 210, ago: _day * 90, tags: ['t7']),
    _item('g1', ItemKind.file, n(('Passport-scan.pdf', 'Ho-chieu-scan.pdf')), 2300000, ago: _day * 220, tags: ['t1', 't2']),
    _item('g2', ItemKind.file, n(('Birth-certificate.pdf', 'Giay-khai-sinh-Na.pdf')), 640000, ago: _day * 290, tags: ['t1', 't4']),
    _item('g3', ItemKind.file, n(('Driving-licence.pdf', 'Bang-lai-xe.pdf')), 1100000, ago: _day * 72, tags: ['t1']),
    _item('f1', ItemKind.file, n(('Lease-2026.pdf', 'Hop-dong-thue-nha-2026.pdf')), 1240000, tags: ['t6']),
    _item('f2', ItemKind.file, n(('House-deed-scan.pdf', 'So-do-nha-scan.pdf')), 4870000, ago: _day * 2, tags: ['t6']),
    _item('f3', ItemKind.file, n(('Family budget 2026.xlsx', 'Chi tieu gia dinh 2026.xlsx')), 86000, ago: _day * 4, tags: ['t4']),
    _item('f4', ItemKind.file, n(('Blood test results - September.pdf', 'Ket qua xet nghiem mau thang 9.pdf')), 732000, ago: _day * 11, tags: ['t5']),
    _item('f5', ItemKind.file, n(('Will-draft.docx', 'Di-chuc-nhap.docx')), 42000, ago: _day * 20),
    _item('f6', ItemKind.file, n(('ID-card-front.jpg', 'CCCD-mat-truoc.jpg')), 1840000, ago: _day * 33, tags: ['t1']),
    _item('f7', ItemKind.file, n(('Job-application.zip', 'Ho-so-xin-viec.zip')), 15600000, ago: _day * 50, tags: ['t8']),
    // Secure items: logins and one-time codes. No real service's name, in the stores' pictures.
    _item('k1', ItemKind.login, n(('Email', 'Email')), 420, ago: 3600000, account: n(('anna@example.com', 'lan@example.com')), fav: true),
    _item('k2', ItemKind.login, n(('Online banking', 'Ngân hàng trực tuyến')), 300, ago: _day * 4, account: n(('anna.miller', 'lan.nguyen'))),
    _item('k3', ItemKind.login, n(('School portal', 'Cổng thông tin trường của con')), 260, ago: _day * 6, account: n(('miller.family', 'phuhuynh.na'))),
    _item('k4', ItemKind.login, n(('Electricity bill', 'Tiền điện')), 240, ago: _day * 12, account: n(('anna@example.com', 'lan@example.com'))),
    _item('o1', ItemKind.otp, n(('Email', 'Email')), 160, ago: _day, account: n(('anna@example.com', 'lan@example.com'))),
    _item('o2', ItemKind.otp, n(('Work account', 'Tài khoản công ty')), 160, ago: _day * 3, account: n(('anna@work.example', 'lan@congty.example'))),
    _item('o3', ItemKind.otp, n(('Online shop', 'Mua sắm online')), 160, ago: _day * 5, account: n(('anna.miller', 'lan.nguyen'))),
    _item('c1', ItemKind.codes, n(('Email · backup codes', 'Email · mã dự phòng')), 400, ago: _day * 20, account: n(('anna@example.com', 'lan@example.com'))),
  ];
}

/// Made-up keys of the one-time codes above.
const _otpKeys = {
  'o1': 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ',
  'o2': 'MFRGGZDFMZTWQ2LKNNWG23TPOBYXE43U',
  'o3': 'KRSXG5CTMVRXEZLUKN2XAZLSKNSWG4TF',
};

String _lang = 'en';
bool _biometrics = true;
bool _wide = false;
final Map<int, Uint8List> _photos = {};
final _thumbnails = <int, Uint8List>{};

class _Fake implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation call) {
    final n = call.memberName.toString();
    final items = _items(_lang);
    final media = items.where((x) => x.kind == 'photo' || x.kind == 'video').toList();
    if (n.contains('MinPasswordScore')) return 3;
    if (n.contains('MinPasswordLength')) return 12;
    if (n.contains('MinPinLength')) return 6;
    if (n.contains('PasswordProblem')) return PasswordProblem.none;
    if (n.contains('PasswordScore')) return 4;
    if (n.contains('HasVaults')) return true;
    if (n.contains('ListItems')) return Future<List<ItemInfo>>.value(items);
    if (n.contains('ListHeld')) return Future<List<ItemInfo>>.value(const []);
    if (n.contains('ListTrash')) return Future<List<ItemInfo>>.value(const []);
    if (n.contains('PurgeExpired')) return Future<int>.value(0);
    if (n.contains('EntryJson')) {
      final key = _otpKeys[(call.namedArguments[#id] as String).replaceAll('_', '')];
      final doc = {'v': 1, if (key != null) ...{'secret': key, 'algo': 'SHA1', 'digits': 6, 'period': 30}};
      return Future<EntryDoc>.value(EntryDoc(json: jsonEncode(doc), rev: '1'));
    }
    if (n.contains('ItemContent')) {
      final id = call.namedArguments[#id] as String;
      final m = media.indexWhere((x) => x.id == id);
      if (m >= 0) return Future<Uint8List>.value(_photos[m % _photos.length] ?? _thumbnails[0]);
      return Future<Uint8List>.value(Uint8List.fromList(utf8.encode('')));
    }
    if (n.contains('ItemThumbnail')) {
      final id = call.namedArguments[#id] as String;
      final m = media.indexWhere((x) => x.id == id);
      if (m < 0) return Future<Uint8List>.value(Uint8List(0));
      return Future<Uint8List>.value(_photos[m % _photos.length] ?? _thumbnails[0]);
    }
    if (n.contains('PinLengths')) return Uint32List.fromList([]);
    if (n.contains('AnyPassword')) return true;
    if (n.contains('HasBiometricUnlock')) return true;
    if (n.contains('BiometricEnabled')) return true;
    if (n.contains('PinEnabled')) return false; // PINs are retired: the lock asks for the vault password
    if (n.contains('Unlock')) return Future<VaultInfo?>.value(null);
    return null;
  }
}

Future<void> _loadFonts() async {
  final dir = Directory('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  Future<ByteData> bytes(File f) async => ByteData.view((await f.readAsBytes()).buffer);
  final roboto = FontLoader('Roboto');
  for (final f in dir.listSync().whereType<File>()) {
    final n = f.uri.pathSegments.last;
    if (n.startsWith('Roboto-') && n.endsWith('.ttf')) roboto.addFont(bytes(f));
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(bytes(File('${dir.path}/MaterialIcons-Regular.otf')))).load();
  await (FontLoader('MaterialSymbolsRounded')..addFont(bytes(File('assets/fonts/MaterialSymbolsRounded.ttf')))).load();
}

/// Waits until every picture on screen is drawn: a slow machine (CI) took the Library with
/// empty squares (1.1.8). A picture still missing after 30 seconds fails the run.
Future<void> _photosDrawn(WidgetTester t) async {
  bool missing() =>
      find.byType(RawImage).evaluate().any((e) => (e.widget as RawImage).image == null) ||
      find.byType(PrivateThumb).evaluate().any((e) => find.descendant(of: find.byWidget(e.widget), matching: find.byType(RawImage)).evaluate().isEmpty);
  for (var i = 0; missing(); i++) {
    if (i == 600) fail('A picture on screen was never drawn');
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await t.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUpAll(() async {
    RustLib.initMock(api: _Fake());
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
        appName: 'Cozy Safe', packageName: 'com.cozypi.cozysafe', version: '0.1.14', buildNumber: '1200', buildSignature: '');
    debugOwnerConfirmed = true;
    await _loadFonts();
    const colors = [Color(0xFF7FA79A), Color(0xFFD9A07A)];
    for (var i = 0; i < colors.length; i++) {
      final rec = PictureRecorder();
      Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 32, 32), Paint()..color = colors[i]);
      final img = await rec.endRecording().toImage(32, 32);
      _thumbnails[i] = (await img.toByteData(format: ImageByteFormat.png))!.buffer.asUint8List();
    }
    final dir = Directory('test/preview_assets');
    if (dir.existsSync()) {
      final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.jpg')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      // The liveliest first; whatever else is there follows.
      int rank(File f) {
        final at = _photoOrder.indexOf(f.uri.pathSegments.last.split('-').first);
        return at < 0 ? _photoOrder.length : at;
      }

      files.sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : a.path.compareTo(b.path));
      for (final (i, f) in files.indexed) {
        _photos[i] = f.readAsBytesSync();
      }
    }
  });

  const vault = VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'v', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false);
  Widget home() => const VaultHomeScreen(libraryDir: '', vault: vault);
  Widget lock() => const UnlockScreen(libraryDir: '', askBiometricNow: false);
  Widget settings() => SettingsScreen(
        libraryDir: '',
        vault: () => vault,
        canBiometric: _biometrics,
        biometricOn: () => true,
        onToggleBiometric: () async {},
        onPassword: () async {},
        onShowKit: () async {},
        onBackup: () async {},
        lastBackup: () => _lang == 'vi' ? 'Lần cuối: hôm qua' : 'Last backup: yesterday',
        onChangeIdentity: () async {},
        onOpenTrash: () async {},
        onNewVault: () async {},
      );

  // The Sync page, with a Google Drive account and automatic sync on.
  Widget sync() => Readable(
        child: Builder(
          builder: (context) => Scaffold(
            appBar: pageBar(context, AppLocalizations.of(context).syncTitle),
            body: SafeArea(top: false, child: SyncScreen(libraryDir: '', onSynced: () {})),
          ),
        ),
      );
  Future<void> openPhoto(WidgetTester t) async {
    await t.tap(find.byType(PrivateThumb).at(_openedPhoto));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }

  final screens = <String, (Widget Function(), String?, Future<void> Function(WidgetTester)?)>{
    'lock': (lock, null, null),
    'library': (home, 'library', null),
    'notes': (home, 'note', null),
    'voice': (home, 'audio', null),
    'files': (home, 'file', null),
    // No 'group' screen: groups are hidden in the app (lib/hidden_features.dart).
    'settings': (settings, null, null),
    // The stores' pictures only (store/README.md): the site does not show these.
    if (_store) ...{
      'blur': (home, 'library', null), // the Library as it is by default: thumbnails blurred
      'home': (home, 'home', null),
      'passwords': (home, 'password', null),
      'photo': (home, 'library', openPhoto),
      'sync': (sync, null, null),
    },
  };

  for (final MapEntry(key: device, value: (size, top, bottom, ratio)) in _devices.entries) {
    for (final MapEntry(key: name, value: (screen, section, act)) in screens.entries) {
      for (final lang in ['en', 'vi']) {
        for (final b in [Brightness.light, if (!_store) Brightness.dark]) {
          testWidgets('$device $name $lang ${b.name}', skip: !_enabled, (t) async {
            _lang = lang;
            _wide = _store && (device == 'ipad' || device == 'mac' || device == 'windows');
            Prefs.dir = Directory.systemTemp.createTempSync('prefs').path;
            if (section != null) Prefs.write('vault-section', section);
            Prefs.write('add-column-hint', '3');
            // The photos themselves, as after a tap on the eye, and no first-time tip over them.
            Prefs.write(blurThumbsPref, name == 'blur' ? '1' : '0');
            Prefs.write('blur-tip-seen', '1');
            Prefs.write('last-backup', '${DateTime.now().millisecondsSinceEpoch}'); // no backup reminder
            SyncScreen.debugDrive = name == 'sync';
            SyncScreen.debugAccount = name == 'sync' ? (lang == 'vi' ? 'lan@example.com' : 'anna@example.com') : null;
            SyncScreen.debugLog = name == 'sync' ? const [] : null;
            if (name == 'sync') Prefs.write(AutoSync.pref, '1');
            // One-time codes turn red when they are about to change: early in their 30 seconds.
            if (name == 'passwords') {
              final s = DateTime.now().second % 30;
              if (s > 12) await t.runAsync(() => Future<void>.delayed(Duration(seconds: 31 - s)));
            }
            VaultHomeScreen.debugReveal = false;
            debugVoice = device != 'mac' && device != 'windows'; // voice memos: phones and tablets only
            // What each device has: Face ID, a fingerprint, Touch ID on a Mac; none on Windows.
            BiometricUnlock.debugKind = switch (device) {
              'android' || 'play' || 'mac' => BiometricKind.fingerprint,
              'windows' => null,
              _ => BiometricKind.face,
            };
            MacBioKey.debug = device == 'mac'
                ? (available: () async => true, wrap: (k) async => k, unwrap: (blob, reason) async => blob)
                : null;
            _biometrics = device != 'windows';
            debugDisableShadows = false;
            try {
              t.view.physicalSize = size * ratio;
              t.view.devicePixelRatio = ratio;
              t.view.padding = FakeViewPadding(top: top * ratio, bottom: bottom * ratio);
              t.view.viewPadding = FakeViewPadding(top: top * ratio, bottom: bottom * ratio);
              addTearDown(t.view.reset);
              await t.pumpWidget(MaterialApp(
                debugShowCheckedModeBanner: false,
                locale: Locale(lang),
                theme: buildTheme(b),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: screen(),
              ));
              for (var i = 0; i < 8; i++) {
                await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
                await t.pump(const Duration(milliseconds: 100));
              }
              if (act != null) {
                await act(t);
                for (var i = 0; i < 6; i++) {
                  await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
                  await t.pump(const Duration(milliseconds: 100));
                }
              }
              await _photosDrawn(t);
              await expectLater(find.byType(MaterialApp), matchesGoldenFile('${_store ? 'store_raw' : 'website'}/$device-$name-$lang-${b.name}.png'));
              await t.pump(const Duration(seconds: 2));
            } finally {
              debugDisableShadows = true;
            }
          });
        }
      }
    }
  }

  // Then each bare screen on its device, under its headline.
  for (final MapEntry(key: device, value: (size, top, _, ratio)) in _devices.entries) {
    for (final name in storeCaptions.keys) {
      for (final lang in ['en', 'vi']) {
        testWidgets('framed $device $name $lang', skip: !_enabled || !_store, (t) async {
          final raw = File('test/store_raw/$device-$name-$lang-light.png');
          // Voice memos: phones and tablets only.
          if (!raw.existsSync() || (name == 'voice' && (device == 'mac' || device == 'windows'))) return;
          debugDisableShadows = false;
          try {
            t.view.physicalSize = size * ratio;
            t.view.devicePixelRatio = ratio;
            addTearDown(t.view.reset);
            final image = MemoryImage(raw.readAsBytesSync());
            await t.pumpWidget(StoreFrame(device: device, screen: name, lang: lang, size: size, top: top, image: image));
            await t.runAsync(() => precacheImage(image, t.element(find.byType(StoreFrame))));
            await t.pump();
            await expectLater(find.byType(StoreFrame), matchesGoldenFile('store/$device-$name-$lang-light.png'));
          } finally {
            debugDisableShadows = true;
          }
        });
      }
    }
  }
}
