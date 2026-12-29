// Renders the real screens to PNG, every one in dark and light. This is also how UI
// mockups are made (docs/ui.md, mockups): change the code, then run tool/mockup.sh,
// which runs this file and builds test/preview/index.html from manifest.json.
// Off by default:
//   flutter test test/preview_test.dart --update-goldens --dart-define=PREVIEW=true
// Output: test/preview/*.png (not committed). Rust is a fake with sample items.
import 'dart:async' show Completer, unawaited;
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PictureRecorder, ImageByteFormat;

import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;

import 'package:cozysafe/links.dart';
import 'package:cozysafe/widgets/private_thumb.dart';
import 'package:cozysafe/widgets/selectable_row.dart';
import 'package:cozysafe/widgets/code_row.dart';
import 'package:cozysafe/entries/totp.dart';
import 'package:cozysafe/biometric.dart';
import 'package:cozysafe/bulk_text.dart';
import 'package:cozysafe/secret_key_store.dart';
import 'package:cozysafe/widgets/take_kept.dart';
import 'package:cozysafe/widgets/working_card.dart';
import 'package:cozysafe/platform.dart';
import 'package:cozysafe/test_login.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64Util;
import 'package:cozysafe/item_kind.dart';
import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/screens/camera.dart';
import 'package:cozysafe/screens/common.dart' show withCode;
import 'package:cozysafe/screens/backup_password.dart';
import 'package:cozysafe/screens/emergency_kit.dart';
import 'package:cozysafe/screens/password_check.dart';
import 'package:cozysafe/screens/password_import.dart';
import 'package:cozysafe/entries/csv_import.dart';
import 'package:cozysafe/screens/kit_password.dart';
import 'package:cozysafe/screens/change_key.dart';
import 'package:cozysafe/screens/debug.dart';
import 'package:cozysafe/screens/delete_vault.dart';
import 'package:cozysafe/screens/file_view.dart';
import 'package:cozysafe/screens/new_vault.dart';
import 'package:cozysafe/screens/note.dart';
import 'package:cozysafe/screens/entry_page.dart';
import 'package:cozysafe/entries/qr.dart';
import 'package:cozysafe/screens/entry_steps.dart';
import 'package:cozysafe/entries/secure_clipboard.dart';
import 'package:cozysafe/screens/search.dart';
import 'package:cozysafe/screens/security_info.dart';
import 'package:cozysafe/key_backup.dart';
import 'package:cozysafe/screens/error_report.dart';
import 'package:cozysafe/screens/key_check.dart';
import 'package:cozysafe/screens/reopen_vault.dart';
import 'package:cozysafe/autofill.dart';
import 'package:cozysafe/originals.dart';
import 'package:cozysafe/screens/autofill_page.dart';
import 'package:cozysafe/screens/autofill_picker.dart';
import 'package:cozysafe/screens/autofill_save.dart';
import 'package:cozysafe/screens/passkey_save.dart';
import 'package:cozysafe/screens/settings.dart';
import 'package:cozysafe/screens/tour.dart';
import 'package:cozysafe/screens/trash.dart';
import 'package:cozysafe/screens/unlock.dart';
import 'package:cozysafe/screens/quick_look.dart';
import 'package:cozysafe/screens/vault_home.dart';
import 'package:cozysafe/screens/welcome.dart';
import 'package:cozysafe/screens/restore_flow.dart';
import 'package:cozysafe/screens/vault_manager.dart';
import 'package:cozysafe/widgets/second_place.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:cozysafe/src/rust/api/sync.dart';
import 'package:cozysafe/sync/auto_sync.dart';
import 'package:cozysafe/widgets/words_input.dart';
import 'package:cozysafe/sync/drive_check.dart';
import 'package:cozysafe/sync/sync_log.dart';
import 'package:cozysafe/sync/drive_join.dart';
import 'package:cozysafe/sync/join_page.dart';
import 'package:cozysafe/sync/invite_page.dart';
import 'package:cozysafe/sync/add_code.dart';
import 'package:cozysafe/sync/nearby_page.dart';
import 'package:cozysafe/sync/progress.dart';
import 'package:cozysafe/sync/qr_view.dart';
import 'package:cozysafe/sync/status.dart';
import 'package:cozysafe/sync/sync_screen.dart';
import 'package:cozysafe/src/rust/frb_generated.dart';
import 'package:cozysafe/theme.dart';
import 'package:cozysafe/hidden_features.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/privacy.dart';
import 'package:cozysafe/screens/overview.dart';
import 'package:cozysafe/widgets/brand.dart';
import 'package:cozysafe/widgets/identity.dart';
import 'package:cozysafe/widgets/readable.dart';
import 'package:cozysafe/build_info.dart';
import 'package:cozysafe/widgets/vault_bar.dart';
import 'package:cozysafe/widgets/toast.dart';
import 'package:cozysafe/widgets/countdown.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cozysafe/screens/history.dart';
import 'package:cozysafe/src/rust/api/history.dart' show HistoryVersion;
import 'package:cozysafe/screens/sealed_item.dart';
import 'package:cozysafe/widgets/file_name.dart';
import 'package:cozysafe/screens/top_secret_page.dart';
import 'package:cozysafe/top_secret_mode.dart';

const _enabled = bool.fromEnvironment('PREVIEW');
final _now = DateTime.now().millisecondsSinceEpoch;

ItemInfo _item(String id, String kind, String name, int sizeBytes,
        {int ago = 0, int? deleted, int? duration, List<String> tags = const [], bool fav = false,
        String account = '', List<String> hosts = const []}) =>
    ItemInfo(
      id: id.padRight(32, '_'),
      kind: kind,
      name: name,
      mime: switch (kind) {
        ItemKind.photo => 'image/jpeg',
        ItemKind.audio => 'audio/mp4',
        ItemKind.file => mimeOf(name),
        _ => 'text/plain',
      },
      createdMs: _now - ago,
      sizeBytes: BigInt.from(sizeBytes),
      deletedMs: deleted,
      durationMs: duration,
      tagIds: [for (final t in tags) t.padRight(32, '_')],
      isFavorite: fav,
      modifiedMs: _now - ago,
      account: account,
      hosts: hosts, passkeys: const [], hasOtp: false,
    );

/// Secure items (ADR 0009): a few logins, one with its one-time code, a one-time code
/// on its own and a service's recovery codes. Listed from their summary only.
final _entries = [
  _item('pw1', ItemKind.login, 'Google', 420, ago: 3600000, account: 'nguyenvana@gmail.com', hosts: ['accounts.google.com'], fav: true),
  _item('pw2', ItemKind.login, 'GitHub', 380, ago: _day, account: 'nguyenvana', hosts: ['github.com']),
  _item('pw3', ItemKind.login, 'Vietcombank', 300, ago: _day * 4, account: '0912 345 678', hosts: ['vcbdigibank.vietcombank.com.vn']),
  _item('pw4', ItemKind.login, 'Wifi nhà bà ngoại', 120, ago: _day * 9),
  _item('pw5', ItemKind.otp, 'Facebook', 160, ago: _day * 2, account: 'nguyenvana@gmail.com'),
  _item('pw6', ItemKind.codes, 'GitHub · mã dự phòng', 400, ago: _day * 20, account: 'nguyenvana'),
];

/// More one-time codes, to show the list as an authenticator app's.
final _codes = [
  _item('otp1', ItemKind.otp, 'Google', 160, ago: _day, account: 'nguyenvana@gmail.com', fav: true),
  _item('otp2', ItemKind.otp, 'GitHub', 160, ago: _day * 3, account: 'nguyenvana'),
  _item('otp3', ItemKind.otp, 'Binance', 160, ago: _day * 5, account: 'an.nguyen@proton.me'),
  _item('otp4', ItemKind.otp, 'Shopee', 160, ago: _day * 6, account: '0912 345 678'),
];

/// What the vault refuses in one shot: ids it will not restore or delete for good, ids
/// whose content cannot be read, and notes still being read (a search not done yet).
Set<String> _stuck = const {};
Set<String> _contentFails = const {};
bool _contentWaits = false;

/// What changed in a round, outlined on the mockup page: a card over the page, a message.
// ignore: unused_element
Finder _card() => find.byKey(const ValueKey('card'));
// ignore: unused_element
Finder _toast() => find.byWidgetPredicate((w) => w.runtimeType.toString() == '_Toast');
// ignore: unused_element
Finder _titleBar() => find.byKey(const ValueKey('step-title'));

/// A document shown in place of [_entryDocs] in one shot.
Map<String, Map<String, Object?>> _entryOverride = const {};

const _totpKey = {'secret': 'JBSWY3DPEHPK3PXP', 'algo': 'SHA1', 'digits': 6, 'period': 30};
const _entryDocs = <String, Map<String, Object?>>{
  'pw1': {'v': 1, 'username': 'nguyenvana@gmail.com', 'password': 'k7Rq-2mXv!pL9wZe_4Hs', 'urls': ['https://accounts.google.com'], 'otp': _totpKey,
    'notes': 'Số điện thoại khôi phục: 0912 345 678'},
  'pw2': {'v': 1, 'username': 'nguyenvana', 'password': 'Gh!8qPz2-vNw4Ls', 'urls': ['https://github.com/login'],
      'passkeys': [{'id': 'pk1', 'rp': 'github.com', 'user': 'nguyenvana', 'created': 1797811200000}]},
  'pw3': {'v': 1, 'username': '0912 345 678', 'password': 'Vcb#2026-an', 'urls': ['https://vcbdigibank.vietcombank.com.vn']},
  'pw4': {'v': 1, 'password': 'hoaMai2024@', 'notes': 'Mạng 5G: TP-Link_5G_BaNgoai'},
  'pw5': {'v': 1, ..._totpKey, 'issuer': 'Facebook', 'account': 'nguyenvana@gmail.com'},
  'otp1': {'v': 1, 'secret': 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ', 'algo': 'SHA1', 'digits': 6, 'period': 30, 'issuer': 'Google', 'account': 'nguyenvana@gmail.com'},
  'otp2': {'v': 1, 'secret': 'MFRGGZDFMZTWQ2LKNNWG23TPOBYXE43U', 'algo': 'SHA1', 'digits': 6, 'period': 30, 'issuer': 'GitHub', 'account': 'nguyenvana'},
  'otp3': {'v': 1, 'secret': 'KRSXG5CTMVRXEZLUKN2XAZLSKNSWG4TF', 'algo': 'SHA1', 'digits': 6, 'period': 30, 'issuer': 'Binance', 'account': 'an.nguyen@proton.me'},
  'otp4': {'v': 1, 'secret': 'ONSWG4TFORPXGZLDOJSXIX3TMVRXEZLU', 'algo': 'SHA1', 'digits': 6, 'period': 30, 'issuer': 'Shopee', 'account': '0912 345 678'},
  'pw6': {'v': 1, 'account': 'nguyenvana', 'codes': [
    {'code': '4f2a-91c7', 'used': true}, {'code': '8b3e-07d4'}, {'code': 'c61f-5a28'}, {'code': '29de-b083'},
    {'code': 'e7a5-3c19'}, {'code': '0d84-f6b2'}, {'code': '73c0-a9e5'}, {'code': 'b5f9-2d61'},
  ], 'notes': 'Dùng khi mất điện thoại.'},
};

const _day = 86400000;

/// Realistic content: what people actually keep in a vault, in groups that cross
/// sections ("Hộ chiếu": a photo, a scan, a note).
/// What the vault holds in this shot (null: [_items]).
List<ItemInfo>? _itemsNow;

final _items = [
  _item('t1', ItemKind.tag, 'Giấy tờ tùy thân', 0),
  _item('t2', ItemKind.tag, 'Hộ chiếu', 0),
  _item('t3', ItemKind.tag, 'Du lịch', 0),
  _item('t4', ItemKind.tag, 'Gia đình', 0),
  _item('t5', ItemKind.tag, 'Sức khoẻ', 0),
  _item('t6', ItemKind.tag, 'Nhà cửa', 0),
  _item('t7', ItemKind.tag, 'Mật khẩu', 0),
  _item('t8', ItemKind.tag, 'Công việc', 0),
  for (var i = 0; i < 5; i++)
    _item('p$i', ItemKind.photo, 'IMG_${4810 + i}.HEIC', 2400000 + i * 90000, ago: i * 600000,
        tags: i == 2 ? ['t1', 't2'] : (i < 2 ? ['t4'] : [])),
  _item('v1', ItemKind.video, 'Sinh nhật bé Na.MOV', 38400000, ago: 3600000, duration: 42000, tags: ['t4']),
  for (var i = 5; i < 9; i++) _item('p$i', ItemKind.photo, 'IMG_${4790 + i}.HEIC', 2100000, ago: _day + i * 300000),
  _item('v2', ItemKind.video, 'Đi biển Quy Nhơn.MOV', 126000000, ago: _day * 2, duration: 3 * 60000 + 17000, tags: ['t3', 't4']),
  for (var i = 9; i < 16; i++)
    _item('p$i', ItemKind.photo, 'IMG_${4700 + i}.HEIC', 1900000, ago: _day * (20 + i), tags: i < 13 ? ['t3'] : []),
  _item('a1', ItemKind.audio, 'Cuộc họp với luật sư.m4a', 6100000, ago: 7200000, duration: 768000, tags: ['t8']),
  _item('a2', ItemKind.audio, 'Bác sĩ dặn về thuốc của mẹ.m4a', 1500000, ago: _day, duration: 185000, tags: ['t5']),
  _item('a3', ItemKind.audio, 'Thoả thuận đặt cọc nhà.m4a', 11600000, ago: _day * 8, duration: 1450000, tags: ['t6']),
  _item('n1', ItemKind.note, 'Wifi nhà bà ngoại', 120, tags: ['t7']),
  _item('n2', ItemKind.note, 'Tài khoản ngân hàng', 640, ago: _day, fav: true),
  _item('n3', ItemKind.note, 'Thuốc của mẹ', 420, ago: _day * 3, tags: ['t5']),
  _item('n4', ItemKind.note, 'Hộ chiếu và visa', 260, ago: _day * 9, tags: ['t1', 't2', 't3']),
  _item('n5', ItemKind.note, 'Mật khẩu router và camera an ninh', 300, ago: _day * 15, tags: ['t7', 't6']),
  _item('n6', ItemKind.note, 'Danh sách quà Tết', 90, ago: _day * 30, tags: ['t4']),
  _item('n7', ItemKind.note, 'Mã két sắt', 40, ago: _day * 60, tags: ['t7', 't6']),
  _item('n8', ItemKind.note, 'Thông tin bảo hiểm xe', 520, ago: _day * 75),
  _item('g1', ItemKind.file, 'Ho-chieu-scan.pdf', 2300000, ago: _day * 220, tags: ['t1', 't2'], fav: true),
  _item('g2', ItemKind.file, 'Giay-khai-sinh-Na.pdf', 640000, ago: _day * 290, tags: ['t1', 't4']),
  _item('g3', ItemKind.file, 'Bang-lai-xe.pdf', 1100000, ago: _day * 72, tags: ['t1']),
  _item('f1', ItemKind.file, 'Hop-dong-thue-nha-2026.pdf', 1240000, tags: ['t6']),
  _item('f2', ItemKind.file, 'So-do-nha-scan.pdf', 4870000, ago: _day * 2, tags: ['t6']),
  _item('f3', ItemKind.file, 'Chi tieu gia dinh 2026.xlsx', 86000, ago: _day * 4, tags: ['t4']),
  _item('f4', ItemKind.file, 'Ket qua xet nghiem mau thang 9 - Benh vien Bach Mai.pdf', 732000, ago: _day * 11, tags: ['t5']),
  _item('f5', ItemKind.file, 'Di-chuc-nhap.docx', 42000, ago: _day * 20),
  _item('f6', ItemKind.file, 'CCCD-mat-truoc.jpg', 1840000, ago: _day * 33, tags: ['t1']),
  _item('f7', ItemKind.file, 'Ho-so-xin-viec.zip', 15600000, ago: _day * 50, tags: ['t8']),
  _item('f8', ItemKind.file, 'Ghi-am-cuoc-hop.m4a', 9300000, ago: _day * 64, tags: ['t8']),
];

/// A note with Markdown marks (format bar, checklist, links), shown only in its own shots.
final _formatted = _item('n9', ItemKind.note, 'Chuẩn bị đi Đà Lạt', 400, ago: 60000);

const _noteText = {
  'n9': 'Chuẩn bị đi Đà Lạt\n## Hành lý\n- [x] **Hộ chiếu** và căn cước\n- [x] Sạc dự phòng\n- [ ] Áo khoác ấm\n- [ ] Thuốc say xe\n## Đặt chỗ\nKhách sạn: *nhận phòng sau 14h*, mã đặt **DL-58213**\nVé xe: https://vexere.com/vi-VN/ve-xe-sai-gon-da-lat\nBản đồ: www.google.com/maps.\nQuà cho bạn: https://bücher.de/geschenke',
  'j1': '{"router":{"ssid":"TP-Link_5G_BaNgoai","password":"hoaMai2024@","channel":36},"camera":{"app":"EZVIZ","device":"F7K2Q9","admin":true}}',
  'm1': '# Gia hạn hộ chiếu\n\nMang theo **bản gốc** và nộp ở *Phòng Quản lý xuất nhập cảnh*.\n\n## Giấy tờ\n\n- Hộ chiếu cũ\n- Căn cước công dân\n- 2 ảnh 4x6 nền trắng\n- Tờ khai `TK01` điền sẵn\n\n## Lệ phí\n\n1. Nộp 200.000 đ tại quầy\n2. Giữ biên lai để nhận hộ chiếu\n\n> Hẹn lấy sau 8 ngày làm việc.\n\n```\nSĐT tổng đài: 1900 1234\nMã hồ sơ: HC-2026-55821\n```',
  'tx1': 'Wifi nhà ngoại đổi mật khẩu ngày 12/10.\n\nMạng 5G: TP-Link_5G_BaNgoai\nMật khẩu mới: hoaMai2024@\n\nNếu camera cổng mất kết nối thì rút điện 10 giây rồi cắm lại, đợi đèn xanh.',
  'n1': 'Wifi nhà bà ngoại\nTên mạng: TP-Link_5G_BaNgoai\nMật khẩu: hoaMai2024@',
  'x5': 'Mật khẩu wifi cũ\nTên mạng: TP-Link_BaNgoai\nMật khẩu: matKhauCu2023',
  'n2': 'Tài khoản ngân hàng\nVietcombank 0011 0023 4567 — Nguyễn Văn A, chi nhánh Hoàn Kiếm.\nTechcombank 1903 2211 4455 66 — tài khoản phụ, chỉ nhận lương.\nMB 0909 123 456 — tài khoản tiết kiệm của con.',
  'n3': 'Thuốc của mẹ\nSáng: Amlodipine 5mg sau ăn.\nTối: Metformin 500mg sau ăn.\nTái khám ngày 3/11, mang sổ khám và kết quả xét nghiệm lần trước.',
  'n4': 'Hộ chiếu và visa\nHộ chiếu C1234567, cấp 12/3/2021, hết hạn 12/3/2031.\nVisa Nhật Bản nhiều lần, hết hạn 5/2027.',
  'n5': 'Mật khẩu router và camera an ninh\nRouter: admin / Zx9!kq2Lm\nCamera cổng: app EZVIZ, mã thiết bị F7K2Q9',
  'n6': 'Danh sách quà Tết\nÔng bà nội: chè Thái, bánh. Bố mẹ vợ: rượu vang, hoa quả. Cô giáo của Na: hộp trà.',
  'n7': 'Mã két sắt\n4 vòng trái dừng 27, 2 vòng phải dừng 9.',
  'n8': 'Thông tin bảo hiểm xe\nBảo Việt, số hợp đồng BV-2026-118834, hết hạn 31/12/2026. Hotline giám định 1900 558 899.',
};

/// Recently deleted: every kind, a video with its thumbnail, and items deleted for good on
/// another device (held here).
final _trash = [
  _item('x1', ItemKind.photo, 'IMG_4721.HEIC', 2300000, ago: _day * 40, deleted: _now - _day),
  _item('x2', ItemKind.video, 'Đi chợ Tết.MOV', 48000000, ago: _day * 60, duration: 64000, deleted: _now - 3 * _day),
  _item('x3', ItemKind.photo, 'IMG_4702.HEIC', 2100000, ago: _day * 90, deleted: _now - 18 * _day),
  _item('x5', ItemKind.note, 'Mật khẩu wifi cũ', 180, ago: _day * 70, deleted: _now - 5 * _day),
  _item('x6', ItemKind.audio, 'Ghi âm 12-10-2026 09.14.22.m4a', 1400000, ago: _day * 14, duration: 95000, deleted: _now - 9 * _day),
  _item('t3', ItemKind.file, 'Bao-gia-sua-nha.pdf', 300000, ago: _day * 120, deleted: _now - 27 * _day),
];
final _trashHeld = [
  _item('x4', ItemKind.photo, 'IMG_4655.HEIC', 1900000, ago: _day * 100, deleted: _now - 2 * _day),
  _item('t4', ItemKind.file, 'Hop-dong-thue-nha-cu.pdf', 420000, ago: _day * 200, deleted: _now - 2 * _day),
];
/// Recently deleted is empty in this shot.
bool _noTrash = false;
/// Which sample photo each deleted photo or video shows.
const _trashPictures = {'x1': 5, 'x2': 6, 'x3': 7, 'x4': 2};

final Map<int, Uint8List> _photos = {};

/// Small solid-colour PNGs stand in for photo thumbnails.
final _thumbnails = <int, Uint8List>{};

/// A real pairing code (192.168.1.37:51234) and its QR, from the Rust encoder.
const _qrText = 'cozysafe:p2p:2:60N00JBJ120XDWG3A2';
const _qrBits = '1111111000011001111010111111110000010000000000110001000001101110101000101010110010111011011101011100000111000101110110111010100101110000101011101100000101010111110100010000011111111010101010101010111111100000000110111010001000000000101111100111001101110011111001110110001011001100010101010110001010010010000110011011000001001011100001010100110110110110111110010000011011010111100101100100011110001001110001100000110001011100100100011000000110101001100001000001100110101011010100111000110100101101100000011100001010010100111000111011010001101001101100010110100110100110011111011001101001100111100100011111101100000000010000111101010001101111111110001111111000101010100100000101011110000111000110001011101011101011100011111011010111010111011000000010101011101110101010001111000011110101000001000100100100110000001011111110110110010000011001100';

/// As the vault's rule: 12 characters, 5 different ones, not a common password.
PasswordProblem _passwordProblem(String pw) {
  if (pw.length < 12) return PasswordProblem.tooShort;
  if (pw.toLowerCase().split('').toSet().length < 5) return PasswordProblem.guessable;
  // A common one with a year added, for the "password refused" mockup.
  if (pw.toLowerCase().startsWith('sunshine')) return PasswordProblem.common;
  return PasswordProblem.none;
}

/// The set the mockup's iCloud Keychain holds (restore-keys-cloud).
const _cloudWords = 'bounce announce episode wreck engine define poet hand figure slide beef confirm frown notice actor mom surround nurse feature ski gadget volume cousin cancel';

class _Fake implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation call) {
    final n = call.memberName.toString();
    if (n.contains('MinPasswordScore')) return 3;
    // A one-time code added (moving from Google Authenticator): kept for the shot only.
    if (n.contains('AddEntry')) {
      final kind = call.namedArguments[#kind] as String;
      final now = _itemsNow ?? _items;
      final it = _item('new${now.length}', kind, call.namedArguments[#name] as String, 160);
      _itemsNow = [...now, it];
      return Future<ItemInfo>.value(it);
    }
    if (n.contains('MinPasswordLength')) return 12;
    if (n.contains('MinPinLength')) return 6;
    if (n.contains('PasswordProblem')) return _passwordProblem(call.namedArguments[#password] as String);
    if (n.contains('PasswordScore')) {
      // As the vault's strength(): under 8 none, refused one bar, accepted three, 16+ four.
      final pw = call.namedArguments[#password] as String;
      if (pw.length < 8) return 0;
      if (_passwordProblem(pw) != PasswordProblem.none) return 1;
      return pw.length >= 16 ? 4 : 3;
    }
    if (n.contains('HasVaults')) return true;
    if (n.contains('AddNote')) return Future<ItemInfo>.value(_items.first);
    if (n.contains('ChooseMode')) return true;
    if (n.contains('QrMatrix')) return QrMatrix(size: 29, dark: [for (final c in _qrBits.split('')) c == '1']);
    if (n.contains('P2PCodeAddress')) return '192.168.1.37';
    if (n.contains('ListVaults')) return Future<List<VaultSlot>>.value(const []);
    if (n.contains('ListItems')) return Future<List<ItemInfo>>.value(_itemsNow ?? _items);
    if (n.contains('ListHeld')) return Future<List<ItemInfo>>.value(_noTrash ? const [] : _trashHeld);
    if (n.contains('ListTrash')) return Future<List<ItemInfo>>.value(_noTrash ? const [] : _trash);
    if (n.contains('PurgeExpired')) return Future<int>.value(0);
    if (n.contains('EntryJson')) {
      final id = (call.namedArguments[#id] as String).replaceAll('_', '');
      if (_entryOverride[id] case final d?) return Future<EntryDoc>.value(EntryDoc(json: jsonEncode(d), rev: '1'));
      return Future<EntryDoc>.value(EntryDoc(json: jsonEncode(_entryDocs[id] ?? const {'v': 1}), rev: '1'));
    }
    if (_stuck.isNotEmpty && (n.contains('RestoreItem') || n.contains('DeleteItem'))) {
      final id = (call.namedArguments[#id] as String).replaceAll('_', '');
      return _stuck.contains(id) ? Future<void>.error(VaultError.storage) : Future<void>.value();
    }
    if (n.contains('ItemContent')) {
      final full = call.namedArguments[#id] as String;
      if (_contentFails.contains(full.replaceAll('_', ''))) return Future<Uint8List>.error(VaultError.storage);
      if (_contentWaits) return Completer<Uint8List>().future;
      final media = _items.where((x) => x.kind == 'photo' || x.kind == 'video').toList();
      final m = media.indexWhere((x) => x.id == full);
      if (m >= 0) return Future<Uint8List>.value((_photos.isEmpty ? null : _photos[m % _photos.length]) ?? _thumbnails[m % 4]!);
      final id = full.replaceAll('_', '');
      // Deleted photos and videos, and a picture added from Files.
      final picture = {..._trashPictures, 'f6': 3}[id];
      if (picture != null) return Future<Uint8List>.value(_photos[picture] ?? _thumbnails[1]);
      return Future<Uint8List>.value(Uint8List.fromList(utf8.encode(_noteText[id] ?? '')));
    }
    if (n.contains('ItemThumbnail')) {
      final id = call.namedArguments[#id] as String;
      final bare = id.replaceAll('_', '');
      // Recently deleted: photos and videos (held ones too) have their thumbnails.
      if (_trashPictures[bare] case final p?) return Future<Uint8List>.value(_photos[p] ?? _thumbnails[p % 4]);
      final it = _items.where((x) => x.id == id).firstOrNull;
      if (it == null || (it.kind != 'photo' && it.kind != 'video')) return Future<Uint8List>.value(Uint8List(0));
      final media = _items.where((x) => x.kind == 'photo' || x.kind == 'video').toList();
      return Future<Uint8List>.value((_photos.isEmpty ? null : _photos[media.indexOf(it) % _photos.length]) ?? _thumbnails[media.indexOf(it) % 4]!);
    }
    if (n.contains('PinLengths')) return Uint32List(0); // no PIN since 2026-10-28
    if (n.contains('ForgetPinsWithPassword')) return 0;
    if (n.contains('PrepareVault')) return '7F3A-9K2Q';
    if (n.contains('SecretKeyFingerprint')) {
      final k = call.namedArguments[#key] as Uint8List?;
      return k == null || k.isEmpty ? 'a1b2' : k.take(2).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    }
    if (n.contains('SecretKeyText')) return _cloudWords;
    if (n.contains('CreateVaultWithPassword')) {
      return Future<VaultInfo>.value(const VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'v', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false));
    }
    if (n.contains('AnyPassword')) return true;
    if (n.contains('HasBiometricUnlock')) return true;
    if (n.contains('BiometricEnabled')) return true;
    if (n.contains('PinEnabled')) return true;
    if (n.contains('Unlock')) return Future<VaultInfo?>.value(null);
    return null;
  }
}

Future<void> _loadFonts() async {
  final dir = Directory('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  Future<ByteData> bytes(File f) async => ByteData.view((await f.readAsBytes()).buffer);
  // The iPhone's own font (SF Pro): the app sets none, so on an iPhone its text is SF.
  // The Mac's copy stands in; Roboto only where it is missing.
  final sf = File('/System/Library/Fonts/SFNS.ttf');
  final roboto = FontLoader('Roboto');
  if (sf.existsSync()) {
    roboto.addFont(bytes(sf));
    // The names Flutter gives the iPhone's system font when the platform is iOS.
    for (final name in ['CupertinoSystemDisplay', 'CupertinoSystemText']) {
      await (FontLoader(name)..addFont(bytes(sf))).load();
    }
  } else {
    for (final f in dir.listSync().whereType<File>()) {
      final n = f.uri.pathSegments.last;
      if (n.startsWith('Roboto-') && n.endsWith('.ttf')) roboto.addFont(bytes(f));
    }
  }
  await roboto.load();
  await (FontLoader('MaterialIcons')..addFont(bytes(File('${dir.path}/MaterialIcons-Regular.otf')))).load();
  // The app's own subset of Material Symbols (lib/widgets/symbols.dart).
  await (FontLoader('MaterialSymbolsRounded')..addFont(bytes(File('assets/fonts/MaterialSymbolsRounded.ttf')))).load();
  // `monospace` (the Secret Key): the Mac's SF Mono stands in for the phone's.
  final mono = File('/System/Library/Fonts/SFNSMono.ttf');
  if (mono.existsSync()) await (FontLoader('monospace')..addFont(bytes(mono))).load();
}

Future<void> _thumbnailsReady() async {
  const colors = [Color(0xFF7FA79A), Color(0xFFD9A07A), Color(0xFF9CC4DE), Color(0xFFA77FB0)];
  for (var i = 0; i < colors.length; i++) {
    final rec = PictureRecorder();
    Canvas(rec).drawRect(const Rect.fromLTWH(0, 0, 32, 32), Paint()..color = colors[i]);
    final img = await rec.endRecording().toImage(32, 32);
    _thumbnails[i] = (await img.toByteData(format: ImageByteFormat.png))!.buffer.asUint8List();
  }
}

/// The owner's phone, the default for every shot.
const _phone = Size(430, 932);

Future<List<List<double>>> _shot(WidgetTester t, String file, Widget home, {Brightness b = Brightness.light,
    Future<void> Function(WidgetTester)? act, int after = 6, List<Finder Function()> marks = const [],
    Size size = _phone}) async {
  t.view.physicalSize = size * 2; // iPhone 15 Pro Max, the owner's phone, unless a bigger screen
  t.view.devicePixelRatio = 2;
  // The phone's safe areas (status bar with the Dynamic Island, home indicator), so
  // content sits where it does on the device; the mockup page draws the frame on top.
  // An iPad or a computer window: a thin status bar on top only.
  final (top, bottom) = size == _phone ? (59.0, 34.0) : (24.0, 0.0);
  t.view.padding = FakeViewPadding(top: top * 2, bottom: bottom * 2);
  t.view.viewPadding = FakeViewPadding(top: top * 2, bottom: bottom * 2);
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    debugShowCheckedModeBanner: false,
    locale: const Locale('vi'),
    // The app-wide vault colour is off (docs/ui.md); `vault` is kept for when it returns.
    theme: buildTheme(b),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: home,
  ));
  for (var i = 0; i < 8; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 100));
  }
  if (act != null) {
    await act(t);
    for (var i = 0; i < after; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20))); // decode new images
      await t.pump(const Duration(milliseconds: 100));
    }
  }
  // Where the changed parts are, in points, for the page to outline (docs/ui.md, mockups).
  final rects = [
    for (final m in marks)
      for (final e in m().evaluate())
        if (e.renderObject case final RenderBox box when box.hasSize)
          [for (final v in [box.localToGlobal(Offset.zero).dx, box.localToGlobal(Offset.zero).dy, box.size.width, box.size.height]) v],
  ];
  await expectLater(find.byType(MaterialApp), matchesGoldenFile('preview/$file.png'));
  return rects;
}

/// Tap a chip in the horizontal row, scrolling it into view first.
Future<void> _tapChip(WidgetTester t, String label) async {
  final row = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right).first;
  await t.scrollUntilVisible(find.text(label), 120, scrollable: row);
  await t.pump();
  await t.tap(find.text(label).first);
}

/// The screens, in the order the mockup page shows them: (file name, caption).
final _manifest = <Map<String, Object>>[];

/// One screen, rendered dark and light (`<name>-dark.png`, `<name>-light.png`).
/// [change] says what is new on this screen, [marks] finds the parts to outline.
const _wideAll = bool.fromEnvironment('WIDE');

/// The Settings sub-page each older shot of a setting is on.
const _settingsPages = {
  'security': ['autolock-menu', 'autolock-menu-away', 'key-backup-ask', 'key-backup-off', 'key-backup-failed', 'key-backup-ask-google', 'settings-backup',
      'settings-display', 'settings-keys', 'settings-keys-google', 'settings-lock-on-leave-off', 'settings-security',
      'settings-security-group'],
  'help': ['settings-about', 'settings-debug-on', 'settings-debug-taps'],
  'look': ['settings-appearance', 'settings-language'],
};

/// Shots in Top Secret Mode (ADR 0006): every name starting with `ts-`.
bool _topSecretShot(String name) => name.startsWith('ts-');

SyncEvent _named(SyncStep k, String name, int check) =>
    SyncEvent(kind: k, check: check, name: name, peers: const [], peerIds: const [], received: 0, sent: 0, removed: 0, copies: 0, done: 0, total: 0, bytes: BigInt.zero, bytesTotal: BigInt.zero, moved: 0, repaired: 0, unrepaired: 0, code: '');

void _screen(String name, String caption, Widget Function() home,
    {String? section, Future<void> Function(WidgetTester)? act, int after = 6, void Function()? setup,
    String? change, List<Finder Function()> marks = const [], Size size = _phone}) {
  // --dart-define=WIDE=true: every phone screen on a MacBook window instead, to look
  // for pages left empty on a computer.
  if (_wideAll && size == _phone) size = const Size(1440, 900);
  final entry = <String, Object>{'name': name, 'caption': caption, 'change': ?change};
  // An iPad or computer screen is drawn in its own frame, at its own shape.
  if (size != _phone) entry['size'] = [size.width, size.height];
  _manifest.add(entry);
  for (final b in [Brightness.dark, Brightness.light]) {
    testWidgets('$name ${b.name}', skip: !_enabled, (t) async {
      Prefs.dir = Directory.systemTemp.createTempSync('prefs').path;
      AutoSync.failed.value = false; // a screen's sync state never spills into the next
      AutoSync.lastOk.value = null;
      AutoSync.moving.value = false;
      AutoSync.pending.value = false;
      AutoSync.waiting.value = null;
      EmergencyKitScreen.debugFixedWords = true;
      if (section != null) Prefs.write('vault-section', section);
      Prefs.write('add-column-hint', '3'); // the drag hint has been seen; no mid-nudge shots
      Prefs.write('blur-tip-seen', '1'); // the Library's one-off tip too (its own shot: blur-tip)
      Prefs.write(Autofill.invitePref, '1'); // and the AutoFill invitation (autofill-invite)
      Prefs.write('last-backup', '$_now'); // backed up today: no backup reminder (its own shots: backup-nudge*)
      Links.debugCanOpen = true; // phone links; mac-feedback turns it off
      AddCodeSearching.debugLate = false;
      debugCamera = false;
      CameraView.debugPreview = null;
      CameraView.debugLast = null;
      CameraView.debugZoomFocus = null;
      QuickLook.debugVideo = null;
      NewVaultScreen.debugWords = null;
      NewVaultScreen.debugSkipMode = false;
      // A phone: the 24 words can have a copy in the iCloud Keychain (ADR 0008).
      KeyBackup.debugSupported = true;
      KeyBackup.debugGoogle = null;
      KeyBackup.debugStore = {};
      ReopenVaultScreen.debugFacts = null;
      DebugScreen.debugNetworkBlocked = null;
      DebugScreen.debugSyncNow = null;
      _itemsNow = null;
      _entryOverride = const {};
      EntryScreen.debugVersionJson = null;
      _noTrash = false;
      _stuck = const {};
      _contentFails = const {};
      _contentWaits = false;
      QrCameraScreen.debugPreview = null;
      SyncScreen.debugLog = null;
      SettingsScreen.debugSyncLog = null;
      SyncScreen.debugAddress = null;
      SyncScreen.debugDrive = false;
      SyncScreen.debugAccount = null;
      SyncScreen.debugSession = null;
      ErrorReportScreen.debugEntries = null;
      HistoryScreen.debugVersions = null;
      HistoryScreen.debugContent = null;
      HistoryScreen.debugDays = null;
      HistorySettingsScreen.debugState = null;
      SettingsScreen.debugHistoryBytes = null;
      // Settings' rows live on sub-pages since 2026-10-31: a shot of one opens its page.
      SettingsScreen.debugPage = _settingsPages.entries.where((e) => e.value.contains(name)).firstOrNull?.key;
      syncStatus.value = null;
      KeyCheckScreen.debugResults = null;
      SyncProgress.debugRate = null;
      syncStatus.value = null;
      SecondPlaceNudge.debugShow = false;
      debugHoldToasts = true;
      VaultManagerScreen.debugSlots = null;
      VaultManagerScreen.debugItems = null;
      VaultManagerScreen.debugOpen = null;
      VaultManagerScreen.debugDrive = null;
      DeleteVaultScreen.debugDrive = false;
      TestLogin.debugShown = false;
      TestLogin.debugVaultId = null;
      TestLogin.debugOpen = null;
      TopSecretMode.debugClosesItself = null;
      NewVaultScreen.debugBiometricStep = false;
      Device.debugDesktop = null;
      EditableText.debugDeterministicCursor = false;
      RestorePickScreen.debugDrive = false;
      InvitePage.debugSeconds = null;
      InvitePage.debugEvents = null;
      DriveJoinScreen.debugAccount = null;
      NearbyPage.debugHosting = null;
      NearbyPage.debugEvents = null;
      NearbyPage.debugQr = false;
      NearbyPage.debugNothingYet = false;
      ChangeKeyScreen.debugWords = null;
      ChangeKeyScreen.debugStep = null;
      ScanCodePage.debugPreview = null;
      VaultHomeScreen.debugReveal = false;
      Originals.debugSave = null;
      Autofill.debugSupported = null;
      Autofill.debugEnabled = null;
      Autofill.debugAndroid = null;
      thumbsRevealed.value = false;
      QuickLook.debugStillAudio = false;
      QuickLook.debugPdfPage = null;
      CoachTour.debugStart = 0;
      debugBeta = name.startsWith('beta-');
      TopSecretMode.on = _topSecretShot(name);
      // One-time codes at a fixed moment: 19 seconds left, or 4 where the code is about to change.
      codeClock = () => DateTime.fromMillisecondsSinceEpoch(1795000000000 + (name == 'codes-ending' ? 16000 : 1000));
      NewVaultScreen.debugSkipMode = false;
      TopSecretMode.debugClosesItself = false; // the owner's iPhone
      BiometricUnlock.debugKind = BiometricKind.face; // a screen that wants a fingerprint sets it
      // A MacBook or Windows frame is a computer: Finder-style rows and toolbar.
      if (size.width >= 1280) Device.debugDesktop = true;
      setup?.call();
      // Real shadows: tests otherwise draw every elevation as a solid black outline.
      debugDisableShadows = false;
      // A phone is the owner's iPhone: its back button, switches and title bar.
      if (size == _phone) debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final rects = await _shot(t, '$name-${b.name}', home(), b: b, act: act, after: after, marks: marks, size: size);
        if (rects.isNotEmpty) entry['marks'] = rects;
        await t.pump(const Duration(seconds: 2)); // let an animation started by `act` end
      } finally {
        debugDisableShadows = true;
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}

/// Select and Sort live in the header's ⋯ (owner 2026-10-28).
Future<void> _viaMore(WidgetTester t, String key) async {
  await t.tap(find.byKey(const ValueKey('more-button')));
  await t.pumpAndSettle();
  await t.tap(find.byKey(ValueKey(key)));
  await t.pumpAndSettle();
}


void main() {
  setUpAll(() async {
    RustLib.initMock(api: _Fake());
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
        appName: 'Cozy Safe', packageName: 'com.cozypi.cozysafe', version: '0.1.8', buildNumber: '1100', buildSignature: '');
    debugVoice = true;
    BiometricUnlock.debugKind = BiometricKind.face; // the owner's iPhone
    Links.debugCanOpen = true;
    Settings.debugIOS = true;
    debugOwnerConfirmed = true; // Face ID prompts pass in the renders (debug builds only)
    await _loadFonts();
  });

  setUp(() async {
    if (_thumbnails.isEmpty) await _thumbnailsReady();
    // Free sample photos (picsum.photos / Unsplash), kept out of git.
    final dir = Directory('test/preview_assets');
    if (_photos.isEmpty && dir.existsSync()) {
      final files = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.jpg')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final (i, f) in files.indexed) {
        _photos[i] = f.readAsBytesSync();
      }
    }
  });

  tearDownAll(() {
    if (!_enabled) return;
    File('test/preview/manifest.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(_manifest));
  });

  const vault = VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'v', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false);
  Widget settings(VaultInfo v, {int? guideFrom}) => Readable(child: SettingsScreen(
        libraryDir: '',
        vault: () => v,
        canBiometric: true,
        biometricOn: () => true,
        onToggleBiometric: () async {},
        onPassword: () async {},
        onShowKit: () async {},
        onBackup: () async {},
        lastBackup: () => 'Lần cuối: 12 ngày trước',
        onChangeIdentity: () async {},
        onOpenTrash: () async {},
        onNewVault: () async {},
        onTour: () {},
        guideFrom: guideFrom,
      ));
  Widget home() => const VaultHomeScreen(libraryDir: '', vault: vault);
  Widget lock() => const UnlockScreen(libraryDir: '', askBiometricNow: false);

  _screen('lock', 'Màn khoá', lock);
  _screen('beta-lock', 'Cozy Safe Beta · màn khoá', lock);
  _screen('beta-home', 'Cozy Safe Beta · Tổng quan', home, section: 'home');
  _screen('beta-library', 'Cozy Safe Beta · Thư viện', home, section: 'library');
  _screen('lock-typing', 'Màn khoá · đang gõ mật khẩu', lock, act: (t) async {
    await t.enterText(find.byType(TextField).first, 'matkhau');
    await t.pump();
  });
  _screen('mac-lock', 'MacBook · màn khoá', lock,
      size: const Size(1440, 900), setup: () {
    Device.debugDesktop = true;
    EditableText.debugDeterministicCursor = true; // the caret drawn, not mid-blink
    BiometricUnlock.debugKind = BiometricKind.fingerprint;
  });
  // Cold start: the first frames hand over from the system launch screen (dial alone).
  for (final (ms, what) in [(0, 'khung đầu, y như màn khởi động của máy'), (220, 'mặt khoá thu nhỏ, mờ dần'), (420, 'màn khoá hiện ra')]) {
    _screen('launch-$ms', 'Mở app · $ms ms · $what', () => LaunchHandoff(child: lock()), after: 0,
        setup: () {
          LaunchHandoff.debugReset();
          LaunchHandoff.debugHold = true;
        },
        act: (t) async {
      LaunchHandoff.debugGo();
      await t.pump();
      if (ms > 0) await t.pump(Duration(milliseconds: ms));
      LaunchHandoff.debugHold = false;
    });
  }
  // Review 2026-11-14: the wait shows while it lasts; a forgotten password has a way in.
  _screen('lock-wrong-twice', 'Màn khoá · nhập sai mật khẩu lần thứ hai (máy có Face ID)', change: 'Chữ “Cài đặt” trong gợi ý quên mật khẩu tô màu đỏ đậm', lock,
      setup: () => BiometricUnlock.debugKind = BiometricKind.face,
      act: (t) async {
    for (final wrong in ['mat khau sai mot', 'mat khau sai hai']) {
      await t.enterText(find.byType(TextField).first, wrong);
      await t.testTextInput.receiveAction(TextInputAction.done);
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 300));
      }
    }
  });
  _screen('lock-wrong-twice-nobio', 'Màn khoá · sai mật khẩu lần thứ hai, máy không có/không bật Face ID (Windows, Linux…)', lock,
      setup: () => BiometricUnlock.debugKind = null,
      act: (t) async {
    for (final wrong in ['mat khau sai mot', 'mat khau sai hai']) {
      await t.enterText(find.byType(TextField).first, wrong);
      await t.testTextInput.receiveAction(TextInputAction.done);
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(milliseconds: 300));
      }
    }
  });
  _screen('lock-wait', 'Màn khoá · sai quá nhiều lần: thời gian chờ hiện suốt, kể cả khi đang gõ', lock,
      setup: () => FlutterSecureStorage.setMockInitialValues({'password-fails': '12'}),
      act: (t) async {
    await t.enterText(find.byType(TextField).first, 'mat khau sai');
    await t.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 4; i++) {
      await t.pump(const Duration(milliseconds: 300));
    }
    await t.enterText(find.byType(TextField).first, 'dang go tiep');
    await t.pump();
  });
  _screen('lock-fingerprint', 'Màn khoá · máy dùng vân tay', lock,
      setup: () => BiometricUnlock.debugKind = BiometricKind.fingerprint);
  _screen('lock-menu', 'Màn khoá · nút ⋯', lock,
      act: (t) => t.tap(find.byKey(const ValueKey('more-button'))));
  for (final bio in [true, false]) {
    _screen(bio ? 'lock-forgot' : 'lock-forgot-nobio',
        bio ? 'Màn khoá · ⋯ → Quên mật khẩu? (máy có Face ID)' : 'Màn khoá · ⋯ → Quên mật khẩu? (không bật Face ID)', lock, setup: bio ? null : () => BiometricUnlock.debugKind = null, act: (t) async {
      await t.tap(find.byKey(const ValueKey('more-button')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('lock-forgot')));
      await t.pumpAndSettle();
    });
  }
  // A sync that went on as the vault locked (owner 2026-10-26): how far it is.
  _screen('lock-sync-drive', 'Màn khoá · đồng bộ Google Drive vẫn chạy (40%)', lock,
      setup: () => syncStatus.value = const SyncStatus(drive: true, kind: SyncStep.receiving, done: 12, total: 30, bytes: 40, bytesTotal: 100));
  _screen('lock-sync-nearby', 'Màn khoá · đồng bộ với máy bên cạnh vẫn chạy (75%)', lock,
      setup: () => syncStatus.value = const SyncStatus(drive: false, kind: SyncStep.sending, done: 3, total: 4));
  _screen('lock-sync-done', 'Màn khoá · đồng bộ xong sau khi khoá', lock,
      setup: () => syncStatus.value = const SyncStatus(drive: true, kind: SyncStep.done));
  // The unlock animation (playVaultSpin), frozen at four moments of its 1.15 s: the vault's
  // icon behind the dial, blurred at first, sharp when the dial has gone.
  for (final (ms, what) in [(250, 'mặt khoá hiện'), (520, 'đang xoay, màu két hắt quanh mép'), (950, 'cửa két mở vụt qua, biểu tượng hiện'), (1100, 'biểu tượng nét')]) {
    _screen('unlock-$ms', 'Mở khoá · $ms ms · $what', lock, after: 0,
        act: (t) async {
      playVaultSpin(t.element(find.byType(UnlockScreen)), opening: true, onCovered: () {},
          behind: const VaultBadge(icon: 'home', color: 'green', size: 120), glow: colorById('green').color);
      await t.pump();
      await t.pump(Duration(milliseconds: ms));
    });
  }
  // After the spin: the same icon, already sharp, holds, fades, then the content.
  for (final (ms, what) in [(100, 'biểu tượng nét, nối tiếp từ cửa két'), (500, 'biểu tượng mờ dần'), (1000, 'nội dung hiện ra')]) {
    _screen('reveal-$ms', 'Vừa mở · $ms ms · $what', home, section: 'library', after: 0,
        setup: () => VaultHomeScreen.debugReveal = true, act: (t) async {
      await t.pump(Duration(milliseconds: ms));
    });
  }
  _screen('library', 'Thư viện (mặc định: nút + ở giữa thanh)', home, section: 'library',
);
  _screen('blur-tip', 'Thư viện · lần đầu thấy ảnh bị làm mờ', change: 'Đường dẫn Cài đặt và tên mục cài đặt tô màu đỏ đậm', home, section: 'library', after: 0,
      setup: () => Prefs.write('blur-tip-seen', '0'),
      act: (t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(milliseconds: 400));
  });
  _screen('blur-tip-settings', 'Mẹo ảnh mờ · bấm Cài đặt', home, section: 'library', after: 0,
      setup: () => Prefs.write('blur-tip-seen', '0'),
      act: (t) async {
    for (var i = 0; i < 12; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(milliseconds: 400));
    await t.tap(find.byKey(const ValueKey('tip-action')));
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  });
  _screen('lock-button', 'Thư viện · tắt “Giữ nút trang chủ để khoá” (có nút khoá)', home, section: 'library',
      setup: () => Prefs.write('hold-home-lock', '0'));
  _screen('add-library', 'Thư viện · nút bên trái · bấm +', home, section: 'library', setup: _leftCamera, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  for (final (ms, what) in [(90, 'mục gần nhất vừa bật ra'), (200, 'các mục lần lượt nảy lên'), (320, 'gần xong, + đã xoay thành ×')]) {
    _screen('add-pop-$ms', 'Bấm + · $ms ms · $what', home, section: 'library', setup: _leftCamera, after: 0,
        act: (t) async {
      await t.tap(find.byKey(const ValueKey('vault-action')));
      await t.pump();
      await t.pump(Duration(milliseconds: ms));
    });
  }
  _screen('add-slide', 'Tổng quan · nút bên trái · giữ + rồi vuốt tới “Máy ảnh”', home, section: 'home', setup: _leftCamera, act: (t) async {
    final g = await t.startGesture(t.getCenter(find.byKey(const ValueKey('vault-action'))));
    await g.moveBy(const Offset(0, -30));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100)); // let the ways finish popping out
    }
    await g.moveTo(t.getCenter(find.byKey(const ValueKey('add-card-camera'))));
    await t.pump(const Duration(milliseconds: 200));
  });
  void only(bool Function(ItemInfo) keep) => _itemsNow = _items.where((i) => i.kind == ItemKind.tag || keep(i)).toList();
  _screen('empty', 'Két trống · thanh dưới đã đủ 4 mục + nút +', home, section: 'library',
      setup: () {
    debugCamera = true;
    _itemsNow = const [];
  });
  _screen('empty-add', 'Két trống · bấm +', home, section: 'home',
      setup: () {
    debugCamera = true;
    _itemsNow = const [];
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('action-slot')));
    await t.pump(const Duration(milliseconds: 600));
  });
  _screen('empty-tab-note', 'Két trống · bấm mục Ghi chú', home, section: 'home',
      setup: () {
    debugCamera = true;
    _itemsNow = const [];
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('tab-note')));
    await t.pump(const Duration(milliseconds: 600));
  });
  _screen('empty-tab-library', 'Két trống · bấm mục Thư viện', home, section: 'home',
      setup: () {
    debugCamera = true;
    _itemsNow = const [];
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('tab-library')));
    await t.pump(const Duration(milliseconds: 600));
  });
  _screen('empty-left', 'Két trống · nút + đặt bên trái (Cài đặt)', home, section: 'home',
      setup: () {
    _leftCamera();
    _itemsNow = const [];
  });
  _screen('empty-lock-button', 'Két trống · tắt “Giữ nút trang chủ để khoá” (có nút khoá)', home, section: 'home',
      setup: () {
    debugCamera = true;
    Prefs.write('hold-home-lock', '0');
    _itemsNow = const [];
  });
  _screen('one-type', 'Chỉ có ghi chú · thanh vẫn đủ 4 mục', home, section: 'note',
      setup: () => only((i) => i.kind == ItemKind.note));
  _screen('two-types', 'Có ảnh và ghi chú · thanh vẫn đủ 4 mục', home, section: 'home',
      setup: () => only((i) => i.kind == ItemKind.note || i.kind == ItemKind.photo));
  _screen('ts-empty', 'Két Tuyệt mật trống (không có Thư viện)', home, section: 'home',
      setup: () => _itemsNow = const []);
  _screen('note-editor', 'Sửa ghi chú', () => NoteScreen(item: _items.firstWhere((i) => i.kind == ItemKind.note)));
  _screen('note-new', 'Ghi chú mới', () => const NoteScreen());
  if (groupsShown) _screen('tag', 'Thư viện · trong nhóm "Du lịch"', home, section: 'library', act: (t) => _tapChip(t, 'Du lịch'));
  if (groupsShown) _screen('tag-empty', 'Trong nhóm "Hộ chiếu" · mục Ghi âm', home, section: 'audio', act: (t) => _tapChip(t, 'Hộ chiếu'));
  Widget camera({required bool video}) => CameraScreen(video: video, onOpenLast: (_) {});
  void still() {
    CameraView.debugPreview =
        _photos.isEmpty ? const ColoredBox(color: Colors.black) : Image.memory(_photos[3]!, fit: BoxFit.cover);
    CameraView.debugLast = (_items.firstWhere((i) => i.kind == ItemKind.photo), _photos[0] ?? _thumbnails[0]!);
  }
  _screen('camera', 'Chụp / Quay → máy ảnh, mở ở Ảnh', () => camera(video: false), setup: still);
  _screen('camera-video', 'Quay video', () => camera(video: true), setup: still);
  _screen('camera-zoom', 'Máy ảnh · chạm để lấy nét, chụm hai ngón để zoom', () => camera(video: false),
      setup: () {
    still();
    CameraView.debugZoomFocus = (2.0, const Offset(150, 260));
  });
  void drive({bool failed = false, bool moving = false, bool pending = false, SyncWait? waiting}) {
    Prefs.write('drive-account', 'ban.do@gmail.com');
    Prefs.write(AutoSync.pref, '1');
    AutoSync.failed.value = failed;
    AutoSync.moving.value = moving;
    AutoSync.pending.value = pending;
    AutoSync.waiting.value = waiting;
    AutoSync.lastOk.value = DateTime.now().subtract(const Duration(minutes: 5));
  }
  _screen('home', 'Trang chủ · chưa cài đồng bộ', home,
      section: 'home');
  _screen('home-tap-video', 'Tổng quan → chạm Video: mở Thư viện, chip Video bật sẵn', home, section: 'home', act: (t) async {
    await t.tap(find.byKey(const ValueKey('kind-row-video')));
    await t.pumpAndSettle();
  });
  _screen('home-tap-documents', 'Tổng quan → chạm Tài liệu: mở Tệp, chip Tài liệu bật sẵn', home, section: 'home', act: (t) async {
    await t.tap(find.byKey(const ValueKey('kind-row-document')));
    await t.pumpAndSettle();
  });
  _screen('home-synced', 'Trang chủ · đã đồng bộ', home,
      section: 'home', setup: drive);
  _screen('home-syncing', 'Trang chủ · đang gửi / nhận mục', home,
      section: 'home', setup: () => drive(moving: true));
  _screen('home-sync-pending', 'Trang chủ · vừa thêm ảnh, chưa gửi lên', home,
      section: 'home', setup: () => drive(pending: true));
  _screen('home-sync-wifi', 'Trang chủ · có thay đổi, đang dùng 4G mà chỉ cho đồng bộ qua Wi-Fi', home,
      section: 'home', setup: () => drive(pending: true, waiting: SyncWait.wifi));
  _screen('home-sync-offline', 'Trang chủ · mất mạng giữa chừng, sẽ tự thử lại', home,
      section: 'home', setup: () => drive(pending: true, waiting: SyncWait.network));
  _screen('home-sync-failed', 'Trang chủ · đồng bộ lỗi / Drive đầy / cần đăng nhập lại', home,
      section: 'home', setup: () => drive(failed: true));
  // iPad and computer (owner 2026-10-27): three columns, the sync always in sight.
  const ipad = Size(1180, 820), ipadUp = Size(820, 1180), mac = Size(1440, 900), win = Size(1280, 800);
  _screen('wide-ipad-home', 'iPad ngang · Tổng quan: thanh bên (mục, nhóm, đồng bộ, Thêm), nội dung rộng', home,
      section: 'home', size: ipad, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3']);
  _screen('wide-ipad-library', 'iPad ngang · Thư viện: lưới nhiều cột theo bề ngang', home,
      section: 'library', size: ipad, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3']);
  _screen('wide-ipad-photo', 'iPad ngang · chạm một ảnh', home,
      section: 'library', size: ipad, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
      act: (t) async {
        await t.tap(find.byType(PrivateThumb).first);
        await t.pump();
      });
  _screen('wide-ipad-portrait', 'iPad dọc · hai cột: thanh bên + nội dung (mục mở ra như trên điện thoại)', home,
      section: 'note', size: ipadUp, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3']);
  _screen('wide-mac-note', 'MacBook · mở một ghi chú', home,
      section: 'note', size: mac, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
      act: (t) async {
        await t.tap(find.text('Thuốc của mẹ').first);
        await t.pump();
      });
  _screen('wide-win-files', 'Cửa sổ Windows · Tệp', home,
      section: 'file', size: win, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3']);
  for (final (key, name, what) in [
    ('wide-settings', 'mac-side-settings', 'Cài đặt'),
    ('wide-trash', 'mac-side-trash', 'Đã xoá gần đây'),
    ('wide-sync', 'mac-side-sync', 'Đồng bộ'),
  ]) {
    _screen(name, 'MacBook · $what', home,
        section: 'library', size: mac, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
        act: (t) async {
          await t.tap(find.byKey(ValueKey(key)));
          await t.pumpAndSettle();
        });
  }
  _screen('mac-add', 'MacBook · bấm Thêm vào két', home,
      section: 'library', size: mac, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('wide-add')));
        await t.pumpAndSettle();
      });
  _screen('wide-ipad-add', 'iPad · bấm Thêm vào két ở thanh bên', home,
      section: 'library', size: ipad, setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('wide-add')));
        await t.pump();
      });
  _screen('home-nudge', 'Trang chủ: két chỉ ở máy này', home, section: 'home',
      setup: () => SecondPlaceNudge.debugShow = true);
  _screen('shot-blocked', 'Vừa chụp màn hình · đang bật chặn (két Tuyệt mật mặc định, hoặc tự bật)', change: 'Đường dẫn Cài đặt và tên mục “Chặn chụp màn hình” tô màu đỏ đậm', home, section: 'library',
      setup: () => Prefs.write('block-screenshots', '1'), act: (t) async {
    PrivacyCover.onScreenshot?.call();
    await t.pumpAndSettle();
  });
  _screen('shot-saved', 'Vừa chụp màn hình lần đầu · không chặn (mặc định)', home, section: 'library', act: (t) async {
    PrivacyCover.onScreenshot?.call();
    await t.pumpAndSettle();
  });
  _screen('shot-toast', 'Vừa chụp màn hình lần sau · không chặn', home, section: 'library',
      setup: () => Prefs.write('shot-notice-seen', '1'), act: (t) async {
    PrivacyCover.onScreenshot?.call();
    await t.pump(const Duration(milliseconds: 600));
  });
  _screen('settings-page-screen', 'Cài đặt → Hiện trên màn hình', () => settings(vault),
      setup: () {
    Settings.debugIOS = true;
    SettingsScreen.debugPage = 'screen';
  });
  _screen('settings-page-screen-test', 'Cài đặt → Hiện trên màn hình · két thử nghiệm (bản build thử nghiệm)', () => settings(vault),
      setup: () {
    Settings.debugIOS = true;
    SettingsScreen.debugPage = 'screen';
    TestLogin.debugOpen = true;
    Prefs.write('block-screenshots', '1'); // turned on before: still shows off here
  });
  _screen('settings-page-screen-test-tap', 'Két thử nghiệm · bấm vào "Chặn chụp màn hình"', () => settings(vault),
      setup: () {
    Settings.debugIOS = true;
    SettingsScreen.debugPage = 'screen';
    TestLogin.debugOpen = true;
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('screenshots-row')));
    await t.pump(const Duration(milliseconds: 400));
  });
  _screen('home-recording', 'Trang chủ · chạm một bản ghi âm', home, section: 'home',
      setup: () {
        QuickLook.debugStillAudio = true;
        // Recordings and notes only, so a recording is among the newest on home.
        _itemsNow = _items.where((i) => i.kind == ItemKind.audio || i.kind == ItemKind.note || i.kind == ItemKind.tag).toList();
      },
      act: (t) async {
        final row = find.text('Cuộc họp với luật sư', skipOffstage: false).first;
        await t.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
        await t.drag(find.byType(Scrollable).first, const Offset(0, -260));
        await t.pump();
        await t.tap(row);
        await t.pump(const Duration(milliseconds: 400));
      });
  Widget homeIn(String code) => Builder(
      builder: (context) => Localizations.override(context: context, locale: Locale(code), child: home()));
  _screen('tabs-fr', 'Thanh dưới · tiếng Pháp (chữ dài)', () => homeIn('fr'), section: 'note');
  _screen('tabs-fr-file', 'Thanh dưới · tiếng Pháp · đang ở Fichiers', () => homeIn('fr'), section: 'file');
  _screen('tabs-vi', 'Thanh dưới · tiếng Việt', home, section: 'note');
  // Every language: the overview in each (the test machine may lack an Indic, Arabic or
  // Hebrew font: boxes there are the machine, not the app).
  Widget inLang(String code, Widget Function() screen) => Builder(
      builder: (context) => Localizations.override(context: context, locale: Locale(code), child: screen()));
  for (final (code, name) in const [
    ('nl', 'tiếng Hà Lan'), ('sv', 'tiếng Thuỵ Điển'), ('pl', 'tiếng Ba Lan'), ('cs', 'tiếng Séc'),
    ('ro', 'tiếng Romania'), ('hu', 'tiếng Hungary'), ('el', 'tiếng Hy Lạp'), ('uk', 'tiếng Ukraina'),
    ('hi', 'tiếng Hindi'), ('ms', 'tiếng Malay'),
  ]) {
    _screen('lang-$code', 'Tổng quan · $name', () => homeIn(code), section: 'home');
  }
  // The twenty of 1.1.4.
  for (final (code, name) in const [
    ('ca', 'tiếng Catalan'), ('da', 'tiếng Đan Mạch'), ('nb', 'tiếng Na Uy'), ('fi', 'tiếng Phần Lan'),
    ('sk', 'tiếng Slovakia'), ('sl', 'tiếng Slovenia'), ('hr', 'tiếng Croatia'), ('fil', 'tiếng Filipino'),
    ('ar', 'tiếng Ả Rập (phải sang trái)'), ('he', 'tiếng Do Thái (phải sang trái)'), ('ur', 'tiếng Urdu (phải sang trái)'),
    ('mr', 'tiếng Marathi'), ('bn', 'tiếng Bengali'), ('pa', 'tiếng Punjab'), ('gu', 'tiếng Gujarat'), ('or', 'tiếng Odia'),
    ('ta', 'tiếng Tamil'), ('te', 'tiếng Telugu'), ('kn', 'tiếng Kannada'), ('ml', 'tiếng Malayalam'),
  ]) {
    _screen('lang-$code', 'Tổng quan · $name', () => homeIn(code), section: 'home');
  }
  // Right to left: the layout mirrors (back arrow, tile corners, rows, the bar).
  for (final (code, name) in const [('ar', 'tiếng Ả Rập'), ('he', 'tiếng Do Thái'), ('ur', 'tiếng Urdu')]) {
    _screen('rtl-$code-library', 'Thư viện · $name', () => homeIn(code), section: 'library');
    _screen('rtl-$code-note', 'Ghi chú · $name', () => homeIn(code), section: 'note');
    _screen('rtl-$code-settings', 'Cài đặt · $name', () => inLang(code, () => settings(vault)));
    _screen('rtl-$code-lock', 'Màn khoá · $name', () => inLang(code, lock));
  }
  _screen('home-scrolled', 'Trang chủ · kéo xuống', home, section: 'home', act: (t) async {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -500));
    await t.pumpAndSettle();
  });
  _screen('add-library-center', 'Thư viện · bấm +: đủ mọi loại, 3 ô mỗi hàng', home, section: 'library', setup: () {
    debugCamera = true;
    Prefs.write('action-side', 'center');
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  _screen('home-add-center', 'Trang chủ · nút ở giữa · bấm +', home, section: 'home', setup: () {
    debugCamera = true;
    Prefs.write('action-side', 'center');
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  _screen('home-add', 'Trang chủ · nút bên trái (Cài đặt) · bấm +', home, section: 'home',
      setup: () {
    debugCamera = true;
    Prefs.write('action-side', 'left');
  },
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  _screen('notes', 'Ghi chú', home, section: 'note');
  // Secure items (ADR 0009).
  ItemInfo entry(String id) => _entries.firstWhere((i) => i.id.startsWith(id));
  void withEntries() => _itemsNow = [..._items, ..._entries];
  _screen('passwords', 'Mật khẩu · danh sách', home, section: 'password', setup: withEntries);
  _screen('password-login', 'Mật khẩu · mở một đăng nhập', () => EntryScreen(item: entry('pw1')));
  _screen('password-copied', 'Mật khẩu · vừa chép mật khẩu', () => EntryScreen(item: entry('pw1')),
      act: (t) async {
    // The toast a copy shows (copying itself leaves a 90-second timer behind the shot).
    final at = t.element(find.byType(EntryScreen));
    showToast(at, AppLocalizations.of(at).entryCopied(SecureClipboard.standard), icon: Icons.copy_rounded);
    await t.pump(const Duration(milliseconds: 400));
  });
  // Adding a password step by step (owner 2026-11-07), and QR codes for 2FA.
  void qrMock() {
    QrCode.debugAvailable = (camera: true, photo: true);
    QrCode.debugScan = () async => 'otpauth://totp/GitHub:nguyenvana?secret=JBSWY3DPEHPK3PXP&issuer=GitHub';
    addTearDown(() {
      QrCode.debugAvailable = null;
      QrCode.debugScan = null;
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        QrCode.channel, (_) async => 'otpauth://totp/GitHub:nguyenvana?secret=JBSWY3DPEHPK3PXP&issuer=GitHub');
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(QrCode.channel, null));
  }
  void clipboardHolds(String text) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform,
        (call) async => call.method == 'Clipboard.getData' ? {'text': text} : null);
    addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }
  Widget wizard() => const EntryWizard(debugPassword: 'k7Rq-2mXv!pL9wZe_4Hs');
  Future<void> tapStep(WidgetTester t, String key) async {
    await t.tap(find.byKey(ValueKey(key)).first);
    await t.pumpAndSettle();
  }
  // No built-in site list: a site not in the vault is typed, then used.
  Future<void> pickSite(WidgetTester t, String site) async {
    await t.enterText(find.byKey(const ValueKey('steps-site-search')), site);
    await t.pump();
    await tapStep(t, 'steps-site-typed');
  }
  Future<void> toLogin(WidgetTester t, {int steps = 0}) async {
    await tapStep(t, 'steps-kind-login');
    if (steps > 0) await pickSite(t, 'github.com');
    if (steps > 1) await tapStep(t, 'steps-account-0');
    if (steps > 2) {
      await tapStep(t, 'steps-password-make');
      await tapStep(t, 'steps-password-use');
    }
    if (steps > 3) await tapStep(t, 'steps-qr-scan');
  }
  for (final narrow in [false, true]) {
    _screen(narrow ? 'steps-chooser-393' : 'steps-chooser',
        '${narrow ? 'iPhone 393 pt · ' : ''}Mật khẩu → Thêm gì? (bước 0)', wizard,
        size: narrow ? const Size(393, 852) : _phone,
        setup: withEntries);
  }
  for (final narrow in [false, true]) {
    _screen(narrow ? 'steps-site-393' : 'steps-site', '${narrow ? 'iPhone 393 pt · ' : ''}Đăng nhập · bước 1: trang web nào?', wizard,
        size: narrow ? const Size(393, 852) : _phone,
        setup: withEntries,
        act: toLogin);
  }
  _screen('steps-account', 'Đăng nhập · bước 2: tài khoản nào?', wizard, setup: withEntries,
      act: (t) => toLogin(t, steps: 1));
  _screen('steps-password', 'Đăng nhập · bước 3: mật khẩu', wizard, setup: withEntries,
      act: (t) => toLogin(t, steps: 2));
  _screen('steps-2fa', 'Đăng nhập · bước 4: mã xác minh (không bắt buộc)', wizard, setup: () {
    withEntries();
    qrMock();
  }, act: (t) => toLogin(t, steps: 3));
  _screen('steps-qr-wrong', 'Mã xác minh · quét phải mã QR không phải otpauth', wizard, setup: () {
    withEntries();
    qrMock();
    QrCode.debugScan = () async => 'https://shopee.vn/khuyen-mai';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(QrCode.channel, (_) async => 'https://shopee.vn/khuyen-mai');
  }, act: (t) async {
    await tapStep(t, 'steps-kind-otp');
    await tapStep(t, 'steps-qr-scan');
  });
  _screen('steps-review', 'Đăng nhập · bước 5: xem lại và lưu', wizard, setup: () {
    withEntries();
    qrMock();
  }, act: (t) => toLogin(t, steps: 4));
  _screen('steps-key-confirm', 'Mã xác minh · dán khoá trần: xem mã trước khi nhận', wizard,
      setup: () => clipboardHolds('JBSW Y3DP EHPK 3PXP'), act: (t) async {
    await tapStep(t, 'steps-kind-otp');
    await tapStep(t, 'steps-qr-paste');
    await t.pump(const Duration(milliseconds: 300));
  });
  _screen('steps-otp-review', 'Mã xác minh · sau khi quét: xem lại', wizard, setup: qrMock, act: (t) async {
    await tapStep(t, 'steps-kind-otp');
    await tapStep(t, 'steps-qr-scan');
    await t.pump(const Duration(milliseconds: 300));
  });
  // Moving codes from Google Authenticator (owner 2026-12-03).
  String gaLink(int index, int size, List<(String, String)> accounts, {bool hotp = false}) {
    List<int> v(int x) => [for (; x >= 0x80; x >>= 7) (x & 0x7f) | 0x80, x];
    List<int> b(int f, List<int> d) => [...v(f << 3 | 2), ...v(d.length), ...d];
    List<int> n(int f, int x) => [...v(f << 3), ...v(x)];
    List<int> acct(String issuer, String name, int i, {int type = 2}) => b(1, [
          ...b(1, List.generate(20, (j) => (i * 31 + j * 7) & 0xff)),
          ...b(2, utf8.encode(name)),
          ...b(3, utf8.encode(issuer)),
          ...n(4, 1), ...n(5, 1), ...n(6, type),
        ]);
    final data = [
      for (final (i, (issuer, name)) in accounts.indexed) ...acct(issuer, name, i + index * 10),
      if (hotp) ...acct('Ngân hàng cũ', 'an', 99, type: 1),
      ...n(2, 1), ...n(3, size), ...n(4, index), ...n(5, 5),
    ];
    return 'otpauth-migration://offline?data=${Uri.encodeQueryComponent(base64.encode(data))}';
  }
  void gaMock() {
    _itemsNow = [..._items, ..._entries, ..._codes];
    QrCode.debugAvailable = (camera: true, photo: true);
    QrCode.debugScan = () async => gaLink(0, 2, [
          ('GitHub', 'nguyenvana'),
          ('Microsoft', 'nguyenvana@outlook.com'),
          ('Dropbox', 'nguyenvana@gmail.com'),
          ('Amazon Web Services', 'root · an-prod'),
          ('Discord', 'an#2026'),
          ('Coinbase', 'an.nguyen@proton.me'),
        ], hotp: true);
    addTearDown(() {
      QrCode.debugAvailable = null;
      QrCode.debugScan = null;
    });
  }
  _screen('steps-otp-source', 'Mã xác minh · bước 1: lấy mã từ đâu', wizard, setup: qrMock,
      act: (t) async {
    await tapStep(t, 'steps-kind-otp');
  });
  _screen('ga-guide', 'Chuyển từ Google Authenticator · hướng dẫn 3 bước', wizard, setup: gaMock,
      act: (t) async {
    await tapStep(t, 'steps-kind-otp');
    await tapStep(t, 'steps-ga-import');
  });
  for (final narrow in [false, true]) {
    _screen(narrow ? 'ga-list-393' : 'ga-list', '${narrow ? 'iPhone 393 pt · ' : ''}Chuyển từ Google Authenticator · sau khi quét mã QR 1/2', wizard,
        setup: gaMock, size: narrow ? const Size(393, 852) : _phone,
        act: (t) async {
      await tapStep(t, 'steps-kind-otp');
      await tapStep(t, 'steps-qr-scan');
    });
  }
  _screen('ga-next', 'Chuyển từ Google Authenticator · đã thêm mã QR 1, chờ mã QR 2', wizard, setup: gaMock,
      act: (t) async {
    await tapStep(t, 'steps-kind-otp');
    await tapStep(t, 'steps-qr-scan');
    await tapStep(t, 'ga-add');
    await t.pump(const Duration(milliseconds: 300));
  });
  _screen('steps-codes', 'Mã dự phòng · bước 2: dán mã', wizard, setup: () => clipboardHolds('7f3a-9k2q\n4mxv-2pl9\nwz8e-hs4r\nq2k7-rt5n\nb6cd-1zx8\nv9pl-3mn2\nt4ty-8ws1\nh5jk-6yu7'),
      act: (t) async {
    await tapStep(t, 'steps-kind-codes');
    await pickSite(t, 'google.com');
    await tapStep(t, 'steps-codes-paste');
  });
  void withCodes() => _itemsNow = [..._items, ..._entries, ..._codes];
  _screen('codes-list', 'Mật khẩu · danh sách có nhiều mã xác minh', home, section: 'password', setup: withCodes);
  _screen('codes-chip-otp', 'Mật khẩu · bấm chip “Mã xác minh”', home, section: 'password', setup: withCodes,
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('entry-chip-otp')));
    await t.pumpAndSettle();
  });
  _screen('codes-chip-login', 'Mật khẩu · bấm chip “Đăng nhập”', home, section: 'password', setup: withCodes,
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('entry-chip-login')));
    await t.pumpAndSettle();
  });
  _screen('codes-ending', 'Mật khẩu · mã còn 4 giây', home, section: 'password', setup: withCodes);
  _screen('codes-search', 'Mật khẩu · bấm kính lúp', home, section: 'password', setup: withCodes,
      act: (t) async {
    await t.tap(find.byIcon(Icons.search).first);
    await t.pumpAndSettle();
  });
  _screen('codes-search-typed', 'Mật khẩu · tìm “git”', home, section: 'password', setup: withCodes,
      act: (t) async {
    await t.tap(find.byIcon(Icons.search).first);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('search-field')), 'git');
    await t.pumpAndSettle();
  });
  _screen('codes-search-notes', 'Ghi chú · bấm kính lúp', home, section: 'note',
      act: (t) async {
    await t.tap(find.byIcon(Icons.search).first);
    await t.pumpAndSettle();
  });
  _screen('codes-copied', 'Mật khẩu · chạm vào một dòng mã', home, section: 'password', setup: withCodes,
      act: (t) async {
    // The toast a copy shows (copying itself leaves a 90-second timer behind the shot).
    final at = t.element(find.byType(VaultHomeScreen));
    showToast(at, AppLocalizations.of(at).entryCopied(SecureClipboard.standard), icon: Icons.copy_rounded);
    await t.pump(const Duration(milliseconds: 400));
  });
  _screen('codes-menu', 'Mật khẩu · giữ lâu một dòng mã', home, section: 'password', setup: withCodes,
      act: (t) async {
    await t.longPress(find.byType(CodeRow).first);
    await t.pumpAndSettle();
  });
  _screen('ts-codes-list', 'Két Tuyệt mật · Mật khẩu: mã không hiện trong danh sách', home, section: 'password', setup: withCodes);
  // A review by two test users (2026-12-11): moving in, checking, copying, hiding codes.
  _screen('passwords-more-menu', 'Mật khẩu · bấm ⋯', home, section: 'password', setup: withCodes, act: (t) async {
    await t.tap(find.byKey(const ValueKey('more-button')));
    await t.pumpAndSettle();
  });
  _screen('login-menu', 'Mật khẩu · giữ lâu một đăng nhập', home, section: 'password', setup: withEntries, act: (t) async {
    await t.longPress(find.text('GitHub').first);
    await t.pumpAndSettle();
  });
  _screen('codes-hidden', 'Mật khẩu · bật Che mã xác minh trong danh sách', home, section: 'password',
      setup: () {
    withCodes();
    Prefs.write(hideCodesPref, '1');
  });
  final csvSample = CsvImport([
    ImportedLogin(name: 'Google', username: 'nguyenvana@gmail.com', password: 'x'),
    ImportedLogin(name: 'Facebook', username: 'nguyenvana', password: 'x', totp: Totp(secret: 'JBSWY3DPEHPK3PXP')),
    ImportedLogin(name: 'Shopee', username: '0912 345 678', password: 'x'),
    ImportedLogin(name: 'Tiki', username: 'nguyenvana@gmail.com', password: 'x'),
    ImportedLogin(name: 'Zalo', username: '0912 345 678', password: 'x'),
    ImportedLogin(name: 'netflix.com', username: 'nguyenvana@gmail.com', password: 'x'),
  ], 2);
  _screen('csv-guide', 'Nhập mật khẩu · lấy tệp CSV ở app cũ', () => PasswordImportScreen(items: _entries));
  _screen('csv-list', 'Nhập mật khẩu · đọc xong tệp', () => PasswordImportScreen(items: _entries, debugFile: csvSample));
  _screen('password-check', 'Kiểm tra mật khẩu · có mục cần đổi', () => PasswordCheckScreen(
          items: () => _entries, onOpen: (_) async {}, debugResult: PasswordCheck(reused: [_entries[0], _entries[1]], weak: [_entries[3]], checked: 4)));
  _screen('password-check-clean', 'Kiểm tra mật khẩu · không có gì phải đổi', () => PasswordCheckScreen(
          items: () => _entries, onOpen: (_) async {}, debugResult: const PasswordCheck(reused: [], weak: [], checked: 4)));
  _screen('password-otp', 'Mật khẩu · mã xác minh', () => EntryScreen(item: entry('pw5')));
  _screen('password-codes', 'Mật khẩu · mã dự phòng', () => EntryScreen(item: entry('pw6')));
  _screen('password-codes-shown', 'Mật khẩu · mã dự phòng · bấm mắt', () => EntryScreen(item: entry('pw6')),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('entry-codes-reveal')));
    await t.pump();
  });
  _screen('password-version', 'Mật khẩu · ⋯ → Lịch sử phiên bản → một phiên bản cũ', () => EntryScreen(
        item: entry('pw2'),
        version: HistoryVersion(rev: 'r1', replacedMs: _now - 3 * _day, item: entry('pw2'), thisDevice: true, hasContent: true, sameContent: false)),
      setup: () => EntryScreen.debugVersionJson = (_) => jsonEncode({'v': 1, 'username': 'nguyenvana', 'password': 'MatKhauCu-2025', 'urls': ['https://github.com/login']}));
  _screen('password-newer', 'Mật khẩu · mục tạo bằng bản app mới hơn', () => EntryScreen(item: entry('pw3')),
      setup: () => _entryOverride = {'pw3': {'v': 2, 'username': '0912 345 678', 'password': 'Vcb#2026-an', 'urls': ['https://vcbdigibank.vietcombank.com.vn']}});
  // Adding in place (owner 2026-11-07): a way's second choices replace the four ways in
  // the same card, by +, nothing dimmed on top; Passwords always on the home page.
  void addSetup() {
    debugCamera = true;
    Prefs.write('action-side', 'center');
  }
  Future<void> openWay(WidgetTester t, String way) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('add-card-$way')));
    await t.pumpAndSettle();
  }
  _screen('add-four', 'Tổng quan · bấm +: bốn cách thêm', home, section: 'home', setup: addSetup, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  for (final narrow in [false, true]) {
    _screen(narrow ? 'add-password-choice-393' : 'add-password-choice',
        '${narrow ? 'iPhone 393 pt · ' : ''}Bấm + → Mật khẩu: ba loại ngay trong thẻ', home,
        section: 'home', size: narrow ? const Size(393, 852) : _phone, setup: addSetup, act: (t) => openWay(t, 'password'));
  }
  _screen('add-device-choice', 'Bấm + → Ảnh / Tệp: hỏi tiếp ngay trong thẻ', home, section: 'home', setup: addSetup,
      act: (t) => openWay(t, 'device'));
  _screen('add-memo-choice', 'Bấm + → Ghi chú / Ghi âm: hỏi tiếp ngay trong thẻ', home, section: 'home', setup: addSetup,
      act: (t) => openWay(t, 'memo'));
  _screen('steps-login-direct', 'Bấm + → Mật khẩu → Đăng nhập: mở thẳng bước 1', home, section: 'home', setup: () {
    addSetup();
    withEntries();
  }, act: (t) async {
    await openWay(t, 'password');
    await t.tap(find.byKey(const ValueKey('add-choice-login')));
    await t.pumpAndSettle();
  });
  _screen('home-passwords-0', 'Tổng quan · két chưa có mật khẩu: vẫn có ô Mật khẩu', home, section: 'home');
  _screen('passwords-empty', 'Tổng quan → ô Mật khẩu (0): mục trống có nút Mật khẩu mới', home, section: 'home',
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('kind-row-password')));
    await t.pumpAndSettle();
  });
  _screen('ts-passwords', 'Két Tuyệt mật · Mật khẩu: mở ngay trong app', () => EntryScreen(item: entry('pw2')));
  _screen('more-menu', 'Ghi chú · bấm ⋯', home, section: 'note', act: (t) async {
    await t.tap(find.byKey(const ValueKey('more-button')));
    await t.pumpAndSettle();
  });
  _screen('sort-menu', 'Ghi chú · bấm ⇅', home, section: 'note', act: (t) async {
    await _viaMore(t, 'sort-button');
    await t.pumpAndSettle();
  });
  _screen('notes-select', 'Ghi chú · bấm giữ một dòng', home, section: 'note',
      act: (t) async {
    await t.longPress(find.byType(SelectableRow).first);
    await t.pumpAndSettle();
  });
  Future<void> tapThumb(WidgetTester t, int n) async {
    await t.tap(find.byType(PrivateThumb).at(n));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }
  _screen('add-library-right', 'Thư viện · nút bên phải · bấm +', home, section: 'library', setup: () {
    debugCamera = true;
    Prefs.write('action-side', 'right');
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  _screen('home-add-right', 'Trang chủ · nút bên phải · bấm +', home, section: 'home', setup: () {
    debugCamera = true;
    Prefs.write('action-side', 'right');
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  _screen('library-left', 'Thư viện · nút + bên trái (chọn trong Cài đặt)', home, section: 'library',
      setup: () {
    Prefs.write('action-side', 'left');
  });
  _screen('quick-photo', 'Thư viện · chạm vào một ảnh → toàn màn hình (ảnh nhỏ đang che)',
      home, section: 'library', act: (t) => tapThumb(t, 2));
  _screen('photo-strip-clear', 'Ảnh toàn màn hình · tắt che ảnh nhỏ', home, section: 'library',
      setup: () => Prefs.write(blurThumbsPref, '0'), act: (t) => tapThumb(t, 2));
  _screen('quick-video', 'Thư viện · chạm vào một video → toàn màn hình', home, section: 'library',
      act: (t) => tapThumb(t, 5));
  _screen('quick-photo-info', 'Ảnh toàn màn hình · bấm ⓘ', home, section: 'library', act: (t) async {
    await tapThumb(t, 2);
    await t.tap(find.byKey(const ValueKey('photo-info')));
    await t.pumpAndSettle();
  });
  _screen('photo-full-menu', 'Ảnh toàn màn · bấm ⋯ (góc trên phải)', home, section: 'library', act: (t) async {
    await tapThumb(t, 2);
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.tap(find.byKey(const ValueKey('photo-more')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  });
  _screen('photo-swipe', 'Ảnh toàn màn hình · đang vuốt sang ảnh kế', home, section: 'library', act: (t) async {
    await tapThumb(t, 2);
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    final g = await t.startGesture(t.getCenter(find.byType(PageView).last));
    await g.moveBy(const Offset(40, 0)); // a quick flick's first move
    await g.moveBy(const Offset(160, 0));
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
  }, after: 0);
  _screen('photo-drag', 'Ảnh toàn màn hình · đang kéo xuống để đóng', home, section: 'library', act: (t) async {
    await tapThumb(t, 2);
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    final g = await t.startGesture(t.getCenter(find.byType(PageView).last));
    await g.moveBy(const Offset(0, 30));
    await g.moveBy(const Offset(30, 150));
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
  }, after: 0);
  _screen('audio', 'Ghi âm', home, section: 'audio');
  _screen('audio-select', 'Ghi âm · bấm giữ một bản ghi', home, section: 'audio',
      act: (t) async {
    await t.longPress(find.text('Cuộc họp với luật sư'));
    await t.pumpAndSettle();
  });
  _screen('audio-open', 'Ghi âm · chạm vào một bản ghi', home, section: 'audio',
      setup: () => QuickLook.debugStillAudio = true,
      act: (t) => t.tap(find.text('Cuộc họp với luật sư')));
  Future<void> openRow(WidgetTester t, String text) async {
    // A file's name is drawn by FileNameText (the name and its extension apart).
    final row = find.byWidgetPredicate(
        (w) => (w is Text && w.data == text) || (w is FileNameText && w.name == text),
        skipOffstage: false).first;
    await t.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
    await t.pump();
    await t.tap(row);
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }
  _screen('quick-note', 'Ghi chú · chạm một ghi chú (đang bật “Ẩn nội dung ghi chú”)', home, section: 'note',
      act: (t) => openRow(t, 'Thuốc của mẹ'));
  _screen('note-format', 'Ghi chú có định dạng · chạm để xem trước', home, section: 'note',
      setup: () {
        Prefs.write('note-previews', '1');
        _itemsNow = [..._items, _formatted];
      },
      act: (t) => openRow(t, 'Chuẩn bị đi Đà Lạt'));
  _screen('note-link-card', 'Ghi chú · chạm một liên kết', home, section: 'note',
      setup: () {
        Prefs.write('note-previews', '1');
        _itemsNow = [..._items, _formatted];
      },
      act: (t) async {
        await openRow(t, 'Chuẩn bị đi Đà Lạt');
        _tapLink(t, 'https://vexere.com/vi-VN/ve-xe-sai-gon-da-lat');
        await t.pumpAndSettle();
      });
  _screen('note-link-idn', 'Ghi chú · liên kết tên miền quốc tế', home, section: 'note',
      setup: () {
        Prefs.write('note-previews', '1');
        _itemsNow = [..._items, _formatted];
      },
      act: (t) async {
        await openRow(t, 'Chuẩn bị đi Đà Lạt');
        _tapLink(t, 'https://bücher.de/geschenke');
        await t.pumpAndSettle();
      });
  _screen('note-format-bar', 'Sửa ghi chú · thanh định dạng trên bàn phím',
      () => _FakeKeyboard(child: NoteScreen(item: _formatted)),
      act: (t) async {
        // The keyboard is up: it covers the home indicator's room, as on the phone.
        t.view.viewInsets = const FakeViewPadding(bottom: 336 * 2);
        t.view.padding = const FakeViewPadding(top: 59 * 2);
        await t.pump();
        // The cursor on "Áo khoác ấm".
        final r = t.getRect(find.byType(TextField));
        await t.tapAt(r.topLeft + const Offset(150, 108));
        await t.pump();
      });
  // iPhone 15/16 width (393 pt): nine buttons were cut in half here (owner 2026-11-05).
  for (final more in [false, true]) {
    _screen(more ? 'note-format-bar-393-more' : 'note-format-bar-393',
        more ? 'iPhone 393 pt · bấm Aa: Tiêu đề · Danh sách · Link · Ẩn bàn phím, ‹ quay lại' : 'iPhone 393 pt · thanh định dạng khi gõ',
        () => _FakeKeyboard(child: NoteScreen(item: _formatted)),
        size: const Size(393, 852),
        act: (t) async {
          t.view.viewInsets = const FakeViewPadding(bottom: 336 * 2);
          t.view.padding = const FakeViewPadding(top: 59 * 2);
          await t.pump();
          final r = t.getRect(find.byType(TextField));
          await t.tapAt(r.topLeft + const Offset(150, 108));
          await t.pump();
          if (more) {
            await t.tap(find.byKey(const ValueKey('format-more')));
            await t.pump();
          }
        });
  }
  _screen('quick-note-shown', 'Ghi chú · chạm một ghi chú (tắt “Ẩn nội dung ghi chú”)', home, section: 'note',
      setup: () => Prefs.write('note-previews', '1'),
      act: (t) => openRow(t, 'Thuốc của mẹ'));
  _screen('quick-pdf', 'Tệp · chạm một PDF', home, section: 'file',
      setup: () => QuickLook.debugPdfPage = const _FakePdfPage(),
      act: (t) => openRow(t, 'Hop-dong-thue-nha-2026.pdf'));
  _screen('quick-pdf-icon', 'Tệp · chạm một PDF lớn (chỉ biểu tượng)', home, section: 'file',
      act: (t) => openRow(t, 'So-do-nha-scan.pdf'));
  _screen('quick-file', 'Tệp · chạm một tệp .docx', home, section: 'file',
      act: (t) => openRow(t, 'Di-chuc-nhap.docx'));
  _screen('quick-image-file', 'Tệp · chạm một ảnh thêm từ Tệp', home, section: 'file',
      act: (t) => openRow(t, 'CCCD-mat-truoc.jpg'));
  _screen('quick-text', 'Tệp · chạm một tệp .md', () => FileViewScreen(item: _item('m1', ItemKind.file, 'gia-han-ho-chieu.md', 420), vaultId: 'v'),
      act: (t) async {
    QuickLook.show(t.element(find.byType(FileViewScreen)), _item('m1', ItemKind.file, 'gia-han-ho-chieu.md', 420), vaultId: 'v');
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
  });
  _screen('files', 'Tệp', home, section: 'file');
  _screen('files-video-empty', 'Tệp · chạm chip Video khi chưa có tệp video', home, section: 'file', act: (t) async {
    await t.tap(find.byKey(const ValueKey('file-chip-video')));
    await t.pumpAndSettle();
  });
  _screen('files-documents', 'Tệp · chạm chip Tài liệu', home, section: 'file', act: (t) async {
    await t.tap(find.byKey(const ValueKey('file-chip-document')));
    await t.pumpAndSettle();
  });
  _screen('files-grid', 'Tệp · dạng lưới', home, section: 'file', setup: () => Prefs.write('files-view', 'grid'));
  _screen('files-more', 'Tệp · bấm ⋯: Chọn · Sắp xếp · Dạng lưới', home, section: 'file',
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('more-button')));
    await t.pumpAndSettle();
  });
  _screen('home-more', 'Tổng quan · bấm ⋯', home, section: 'home',
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('more-button')));
    await t.pumpAndSettle();
  });
  _screen('home-all', 'Tổng quan · cuộn xuống: Gần đây hiện tất cả, cuộn tới đâu hiện tới đó', home, section: 'home',
      act: (t) async {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -1100));
    await t.pumpAndSettle();
  });
  _screen('home-grid-5', 'Tổng quan · dạng lưới, chụm hai ngón: 5 ô một hàng', home, section: 'home',
      setup: () {
    Prefs.write('home-view', 'grid');
    Prefs.write('home-columns', '5');
  }, act: (t) async {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -700));
    await t.pumpAndSettle();
  });
  _screen('files-grid-2', 'Tệp · dạng lưới, kéo dãn: 2 ô một hàng', home, section: 'file',
      setup: () {
    Prefs.write('files-view', 'grid');
    Prefs.write('files-columns', '2');
  });
  _screen('home-grid', 'Tổng quan · dạng lưới, cuộn xuống', home, section: 'home',
      setup: () => Prefs.write('home-view', 'grid'),
      act: (t) async {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await t.pumpAndSettle();
  });
  _screen('files-select', 'Tệp · bấm giữ một dòng', home, section: 'file',
      act: (t) async {
    await t.longPress(find.byType(SelectableRow).first);
    await t.pumpAndSettle();
  });
  _screen('info', 'Tệp · bấm giữ → Thông tin', home, section: 'file',
      act: (t) async {
    await t.longPress(find.byType(SelectableRow).first);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-info')));
    await t.pumpAndSettle();
  });
  _screen('rename', 'Tệp · bấm giữ → Đổi tên', home, section: 'file',
      act: (t) async {
    await t.longPress(find.byType(SelectableRow).first);
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-rename')));
    await t.pumpAndSettle();
  });
  if (groupsShown) _screen('tag-files', 'Tệp · trong nhóm "Hộ chiếu"', home, section: 'file', act: (t) => _tapChip(t, 'Hộ chiếu'));
  if (groupsShown) {
    _screen('tag-notes', 'Ghi chú · cùng nhóm "Hộ chiếu"', home, section: 'file', act: (t) async {
    await _tapChip(t, 'Hộ chiếu');
    await t.pump();
    await t.tap(find.byKey(const ValueKey('tab-note')));
  });
  }
  if (groupsShown) _screen('all-tags', 'Tất cả nhóm', home, section: 'audio', act: (t) => t.tap(find.byKey(const ValueKey('all-tags'))));
  if (selectShown) {
    _screen('select-mode', 'Thư viện · bấm Chọn', home, section: 'library', act: (t) async {
    await _viaMore(t, 'select-button');
    await t.pump();
  });
  }
  if (selectShown) {
    Future<void> pickTwo(WidgetTester t) async {
      await _viaMore(t, 'select-button');
      await t.pump();
      await t.tap(find.byType(PrivateThumb).at(2));
      await t.pump();
      await t.tap(find.byType(PrivateThumb).at(4));
      await t.pump();
    }
    void canSave() => Originals.debugSave = (n) async => n;
    _screen('select', 'Thư viện · chọn 2 ảnh', home, section: 'library', setup: canSave, act: pickTwo);
    _screen('select-save-ask', 'Chọn 2 ảnh → Lưu vào Ảnh: hỏi trước', home, section: 'library', setup: canSave, act: (t) async {
      await pickTwo(t);
      await t.tap(find.byKey(const ValueKey('select-save-photos')));
      await t.pumpAndSettle();
    });
    _screen('select-save-done', 'Lưu xong (đã bật Xoá khỏi két)', home, section: 'library', setup: canSave, after: 0, act: (t) async {
      await pickTwo(t);
      await t.tap(find.byKey(const ValueKey('select-save-photos')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('save-photos-remove')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('save-photos-go')));
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    });
  }
  _screen('photo-menu', 'Thư viện · bấm giữ một ảnh', home, section: 'library', setup: () => Originals.debugSave = (n) async => n, act: (t) async {
    await t.longPress(find.byType(PrivateThumb).at(2));
    await t.pumpAndSettle();
  });
  _screen('home-menu', 'Trang chủ · bấm giữ một mục mới thêm', home, section: 'home', act: (t) async {
    final row = find.byType(OverviewRow).first;
    await t.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, -200));
    await t.pump();
    await t.longPress(row);
    await t.pumpAndSettle();
  });
  if (groupsShown) {
    _screen('chip-menu', 'Bấm giữ chip nhóm', home, section: 'library', act: (t) async {
    await t.longPress(find.text('Du lịch').first);
    await t.pumpAndSettle();
  });
  }
  if (groupsShown) {
    _screen('tag-sheet', 'Chọn 2 ảnh → Nhóm', home, section: 'library',
      act: (t) async {
    await _viaMore(t, 'select-button');
    await t.pump();
    await t.tap(find.byType(PrivateThumb).at(1));
    await t.pump();
    await t.tap(find.byType(PrivateThumb).at(2));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('select-group')));
  });
  }
  _screen('message', 'Thông báo nổi', home, section: 'library', act: (t) async {
    showToast(t.element(find.byType(VaultHomeScreen)), 'Đã chuyển vào Đã xoá gần đây',
        icon: Icons.delete_outline_rounded, actionLabel: 'Hoàn tác', besideAction: true, onAction: () {});
  });
  Widget search() => SearchScreen(items: _items, thumbnail: (id) async => _photos.isEmpty ? _thumbnails[0]! : _photos.values.elementAt(id.hashCode % _photos.length));
  Future<void> typeSearch(WidgetTester t, String text) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await t.enterText(find.byType(TextField), text);
    await t.pump();
  }
  _screen('search-empty', 'Tìm kiếm · chưa gõ gì', search);
  _screen('search', 'Tìm kiếm · gõ “thuoc”', search,
      act: (t) => typeSearch(t, 'thuoc'));
  _screen('search-kind', 'Tìm kiếm · chạm ô Thư viện', search,
      act: (t) async {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
    await t.tap(find.byKey(const ValueKey('search-kind-library')));
    await t.pump();
  });
  _screen('search-none', 'Tìm kiếm · không có kết quả', search,
      act: (t) => typeSearch(t, 'xyzw'));
  _screen('text-json', 'Tệp · mở wifi-config.json', () => FileViewScreen(item: _item('j1', ItemKind.file, 'wifi-config.json', 180), vaultId: 'v'));
  _screen('text-md', 'Tệp · mở gia-han-ho-chieu.md', () => FileViewScreen(item: _item('m1', ItemKind.file, 'gia-han-ho-chieu.md', 420), vaultId: 'v'));
  _screen('file-other', 'Tệp · mở hop-dong.docx', () => FileViewScreen(item: _item('d1', ItemKind.file, 'hop-dong.docx', 48000), vaultId: 'v'));
  _screen('text-txt', 'Tệp · mở ghi-chu-wifi.txt', () => FileViewScreen(item: _item('tx1', ItemKind.file, 'ghi-chu-wifi.txt', 240), vaultId: 'v'));
  _screen('settings-vaults', 'Cài đặt · dòng Quản lý két (dưới Lịch sử phiên bản)', () => settings(vault), act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('vaults-row')), 300, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
  });
  _screen('settings-clipboard', 'Cài đặt · tự xoá mật khẩu đã chép', () => settings(vault),
      act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('clipboard-row')), 300, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, -120));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('clipboard-row')));
    await t.pumpAndSettle();
  });
  _screen('settings', 'Cài đặt · màn chính: thẻ két + các dòng mở trang con', () => settings(vault),
      setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3']);
  for (final (i, dy) in [(2, 700.0), (3, 1400.0)]) {
    _screen('settings-all-$i', 'Cài đặt · trang chính, cuộn xuống ($i/3)', () => settings(vault),
        setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
        act: (t) async {
      await t.drag(find.byType(Scrollable).first, Offset(0, -dy));
      await t.pumpAndSettle();
    });
  }
  for (final (name, page, what) in [
    ('settings-sub-screen', 'screen', 'Chặn chụp màn hình · Làm mờ ảnh thu nhỏ · Ẩn nội dung ghi chú'),
    ('settings-sub-look', 'look', 'Giao diện · Ngôn ngữ · Vị trí nút thêm · Hiện biểu tượng khi mở két'),
    ('settings-sub-about', 'help', 'Phiên bản · Ngày build · Mã nguồn · Giấy phép'),
  ]) {
    _screen(name, 'Cài đặt → trang con: $what', () => settings(vault), setup: () => SettingsScreen.debugPage = page);
  }
  _screen('settings-sync-failed', 'Cài đặt · lần tự động đồng bộ gần nhất bị lỗi', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'];
    Prefs.write('drive-account', 'ban.do@gmail.com');
    Prefs.write(AutoSync.pref, '1');
    AutoSync.failed.value = true;
  });
  _screen('storage', 'MỚI · bấm thẻ dung lượng: từng phần (ảnh, video, ghi chú, ghi âm, tệp, Đã xoá gần đây, Lịch sử) với số mục + dung lượng, lớn nhất trên cùng; bấm một dòng → tới đúng chỗ quản lý (mục đó / Thùng rác / cài đặt Lịch sử)', () => settings(vault),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('storage-card')));
        await t.pumpAndSettle();
      });
  _screen('sort-menu-library', 'Thư viện · bấm ⇅', home, section: 'library', act: (t) async {
    await _viaMore(t, 'sort-button');
    await t.pumpAndSettle();
  });
  _screen('library-by-size', 'Thư viện · Lớn nhất trước: một lưới, không chia theo ngày', home, section: 'library',
      setup: () => Prefs.write('sort-library', 'size'));
  _screen('mac-settings', 'MacBook · Cài đặt: một cột giữa (trước: kéo căng hết bề ngang)', () => settings(vault), size: const Size(1440, 900),
      setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3']);
  _screen('mac-trash', 'MacBook · Đã xoá gần đây: một cột giữa, ảnh nhỏ lại', () => const Readable(child: TrashScreen()), size: const Size(1440, 900));
  _screen('mac-home', 'MacBook · Tổng quan', home, section: 'home', size: const Size(1440, 900));
  _screen('mac-files-list', 'MacBook · Tệp dạng danh sách (mặc định)', home, section: 'file', size: const Size(1440, 900));
  _screen('mac-notes-list', 'MacBook · Ghi chú dạng danh sách', home, section: 'note', size: const Size(1440, 900),
      act: (t) async {
        await t.tap(find.text('Thuốc của mẹ').first);
        await t.pump();
      });
  _screen('mac-library-list', 'MacBook · Thư viện dạng danh sách', home, section: 'library', size: const Size(1440, 900),
      setup: () => Prefs.write('desk-view-library', 'list'));
  _screen('mac-files-grid', 'MacBook · Tệp dạng biểu tượng', home, section: 'file', size: const Size(1440, 900),
      setup: () { Prefs.write('files-view', 'grid'); Prefs.write('desk-view-file', 'icons'); });

  // The whole page in one tall shot, to compare the order (owner 2026-10-27).
  _screen('settings-all', 'Cài đặt · cả trang (ảnh dài): quan trọng lên trên, cùng loại một nhóm', () => settings(vault),
      setup: () => SettingsScreen.debugSyncLog = ['${_now - 5 * 60000}|join|192.168.1.21|ok|12|3'],
      act: (t) async {
    t.view.physicalSize = const Size(430, 2560) * 2;
    await t.pumpAndSettle();
  });
  Widget modePage(Widget body) =>
      Readable(child: Builder(builder: (context) => Scaffold(appBar: pageBar(context, 'Chế độ tuyệt mật'), body: SafeArea(top: false, child: body))));
  _screen('ts-files', 'Két Tuyệt mật · Tệp: ảnh, video thành dòng như tệp', home, section: 'file');
  _screen('ts-files-video', 'Két Tuyệt mật · Tệp · chạm chip Video', home, section: 'file', act: (t) async {
    await t.tap(find.byKey(const ValueKey('file-chip-video')));
    await t.pumpAndSettle();
  });
  _screen('ts-sealed', 'Két Tuyệt mật · chạm một ảnh: không mở, chỉ thông tin + Mở bằng app khác', home, section: 'file',
      act: (t) => openRow(t, 'Sinh nhật bé Na.MOV'));
  _screen('ts-add', 'Két Tuyệt mật · Tổng quan · bấm +', home, section: 'home',
      setup: () {
    debugCamera = true;
    debugVoice = true;
    Prefs.write('action-side', 'center');
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-action')));
    await t.pumpAndSettle();
  });
  _screen('plus-notes-tab', 'Tab Ghi chú · nút + là Ghi chú mới', home, section: 'note');
  _screen('ts-name-photo', 'Két Tuyệt mật · vừa chụp ảnh: đặt tên ngay', home, section: 'file',
      act: (t) async {
    unawaited(nameNewItem(t.element(find.byType(VaultHomeScreen)), _items.firstWhere((i) => i.kind == ItemKind.photo)));
    await t.pumpAndSettle();
  });
  _screen('ts-place-settings', 'Chế độ tuyệt mật · khiên đỏ nhỏ ở góc nút Cài đặt', home, section: 'home');
  _screen('ts-home', 'Két Tuyệt mật · Tổng quan', home, section: 'home');
  _screen('settings-mode-off', 'Cài đặt · thẻ Chế độ tuyệt mật (đang tắt)', () => settings(vault),);
  _screen('ts-settings', 'Cài đặt · thẻ Chế độ tuyệt mật (đang bật)', () => settings(vault),);
  _screen('settings-mode-page', 'Cài đặt → Chế độ tuyệt mật (đang tắt): giải thích + so sánh + nút bật',
      () => modePage(TopSecretModePage(verify: () async => true)));
  _screen('ts-mode-page', 'Cài đặt → Chế độ tuyệt mật (đang bật): nút tắt',
      () => modePage(TopSecretModePage(verify: () async => true)));
  _screen('ts-close-app-vault', 'Mở két Tuyệt mật sau két Riêng tư (Android: có nút Đóng)', () => const CloseAppPage(on: true, forVault: true),
      setup: () => TopSecretMode.debugClosesItself = true);
  _screen('ts-close-app', 'iPhone/iPad sau khi bật: đóng app rồi mở lại', () => const CloseAppPage(on: true));
  _screen('new-vault-mode', 'Tạo két đầu tiên · bước 1: chọn chế độ, "đổi được sau"',
      () => const NewVaultScreen(libraryDir: '', first: true),
      setup: () => NewVaultScreen.debugWords = List.filled(24, 'word').join(' '),);
  _screen('new-vault-mode-ts', 'Tạo két đầu tiên · chọn Tuyệt mật', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: () => NewVaultScreen.debugWords = List.filled(24, 'word').join(' '),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('mode-top-secret')));
    await t.pumpAndSettle();
  });
  _screen('settings-swipe-back', 'Cài đặt → Bảo mật, vuốt từ mép trái: về trang chính', () => settings(vault),
      setup: () => SettingsScreen.debugPage = 'security',
      act: (t) async {
    final g = await t.startGesture(const Offset(4, 400));
    await g.moveBy(const Offset(200, 0));
    await g.up();
    await t.pumpAndSettle();
  });
  _screen('settings-page-security', 'Cài đặt → Bảo mật', () => settings(vault),
      setup: () => SettingsScreen.debugPage = 'security');
  _screen('settings-page-look', 'Cài đặt → Giao diện và ngôn ngữ', () => settings(vault),
      setup: () => SettingsScreen.debugPage = 'look');
  _screen('settings-backup', 'Cài đặt · Sao lưu và Bảo mật', () => settings(vault),
      act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('kit-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 200));
    await t.pumpAndSettle();
  });
  // As pushPage: a readable column on a computer.
  Widget page(String title, Widget body) =>
      Readable(child: Builder(builder: (context) => Scaffold(appBar: pageBar(context, title), body: SafeArea(top: false, child: body))));
  final syncLog = [
    '${_now - 3600000}|nearby|iPhone 15 Pro Max|ok|12|3',
    '${_now - 86400000}|nearby|iPad|cancelled|0|0',
    '${_now - 2 * 86400000}|join|192.168.1.21|ok|0|5',
  ];
  _screen('sync', 'Đồng bộ: nhóm không tên — máy gần đây · Google Drive (email tài khoản, Gỡ tài khoản) · Các lần kết nối gần đây (một dòng, bấm mới mở)', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
    SyncScreen.debugAccount = 'ban.do@gmail.com';
    Prefs.write(AutoSync.pref, '1');
  });
  _screen('sync-drive-page', 'Đồng bộ · bấm Google Drive (đã có tài khoản): Đồng bộ ngay · email + Tự động đồng bộ + Chỉ khi có Wi‑Fi · Gỡ tài khoản', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
    SyncScreen.debugAccount = 'ban.do@gmail.com';
    Prefs.write(AutoSync.pref, '1');
    AutoSync.lastOk.value = DateTime.fromMillisecondsSinceEpoch(_now - 2 * 3600000);
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-drive')));
    await t.pumpAndSettle();
  });
  _screen('sync-drive-page-full', 'Đồng bộ · Google Drive khi lần tự động gần nhất gặp Drive đầy', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
    SyncScreen.debugAccount = 'ban.do@gmail.com';
    Prefs.write('drive-account', 'ban.do@gmail.com');
    Prefs.write(AutoSync.pref, '1');
    Prefs.write('drive-auto-failed', 'drive-full');
    AutoSync.failed.value = true;
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-drive')));
    await t.pumpAndSettle();
  });
  _screen('sync-failed-dot', 'Đồng bộ · lần tự động đồng bộ gần nhất bị lỗi', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
    SyncScreen.debugAccount = 'ban.do@gmail.com';
    Prefs.write('drive-account', 'ban.do@gmail.com');
    Prefs.write(AutoSync.pref, '1');
    AutoSync.failed.value = true;
  });
  _screen('sync-drive-add', 'Đồng bộ · lần đầu thêm Google Drive: hộp cho phép kèm công tắc Tự động đồng bộ (bật sẵn)', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugDrive = true;
    SyncScreen.debugSession = (email: 'ban.do@gmail.com', token: '');
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-drive')));
    await t.pumpAndSettle();
  });
  _screen('sync-log', 'Đồng bộ · bấm Các lần kết nối gần đây: danh sách + một dòng giải thích (chỉ tên máy, không địa chỉ IP)', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-log')));
    await t.pumpAndSettle();
  });
  _screen('sync-drive-remove', 'Đồng bộ · Google Drive · bấm Gỡ tài khoản: hỏi lại, tệp trên Drive vẫn còn', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
    SyncScreen.debugAccount = 'ban.do@gmail.com';
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-drive')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('sync-drive-remove')));
    await t.pumpAndSettle();
  });
  _screen('sync-local-row', 'Đồng bộ: Google Drive · Mạng nội bộ · Các lần kết nối', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})), setup: () => SyncScreen.debugDrive = true,
);
  _screen('sync-local', 'Đồng bộ → Mạng nội bộ: Đồng bộ với két trên máy khác · Thiết lập máy mới', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
 act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-local')));
    await t.pumpAndSettle();
  });
  // Adding a device by an 8-digit code instead of a QR (owner 2026-11-01): the real
  // pages, fed the events the core sends.
  Widget invite() => page('Thiết lập máy mới', InvitePage(address: '192.168.1.37', mirror: '', onSynced: () {}));
  Widget added(List<SyncEvent> events) => page('Từ máy khác', SyncProgress(restoring: true, events: Stream.fromIterable(events), onSynced: () {}, waiting: const AddCodeSearching()));
  _screen('add-code-waiting', 'Máy cũ · Thiết lập máy mới: chờ máy mới tìm tới (2 phút)', invite, setup: () => InvitePage.debugSeconds = 107);
  _screen('add-code-searching', 'Máy mới · Khôi phục → Từ máy khác: tìm máy cũ trên Wi-Fi', () => added(const []),
 setup: () => AddCodeSearching.debugLate = false);
  _screen('add-code-searching-late', 'Máy mới · tìm máy cũ đã 20 giây chưa thấy', () => added(const []),
 setup: () => AddCodeSearching.debugLate = true);
  _screen('add-code-shown', 'Máy mới · đã tìm thấy máy cũ: hiện mã 8 số để gõ trên máy cũ', () => added([_named(SyncStep.addCode, '12345678', 0)]));
  _screen('add-code-entry', 'Máy cũ · máy mới đã nối: gõ 8 số máy mới đang hiện', invite,
      setup: () {
    InvitePage.debugSeconds = 107;
    InvitePage.debugEvents = Stream.value(_named(SyncStep.askCode, '', 3));
  }, act: (t) async {
    // 7 digits: the 8th would be checked (no device in a render).
    await t.enterText(find.byKey(const ValueKey('add-code-field')), '1234567');
    await t.pump();
  });
  _screen('add-code-entry-wrong', 'Máy cũ · gõ nhầm mã: còn 2 lần', invite,
      setup: () {
    InvitePage.debugSeconds = 107;
    InvitePage.debugEvents = Stream.value(_named(SyncStep.askCode, '', 2));
  });
  _screen('add-code-back-shown', 'Máy cũ · mã 8 số đã khớp: hiện 4 số để gõ lại trên máy mới', invite, setup: () {
    InvitePage.debugSeconds = 107;
    InvitePage.debugEvents = Stream.value(_named(SyncStep.addCode, '4821', 0));
  });
  _screen('add-code-back-entry', 'Máy mới · gõ 4 số máy cũ đang hiện, rồi mới tới mật khẩu két', () => added([_named(SyncStep.askCode, '', 3)]));
  _screen('add-code-closed', 'Máy cũ · gõ sai mã 3 lần: mã không khớp, đóng kết nối', invite,
      setup: () {
    InvitePage.debugSeconds = 107;
    InvitePage.debugEvents = Stream.value(_named(SyncStep.addWrongCode, '', 0));
  });
  _screen('add-code-wrong', 'Máy mới · mã bị gõ sai 3 lần trên máy cũ: đóng kết nối', () => added([_named(SyncStep.addWrongCode, '', 0)]),);
  _screen('invite-connected', 'Máy cũ · mã khớp, chờ nhập mật khẩu két trên máy mới', invite, setup: () {
    InvitePage.debugSeconds = 107;
    InvitePage.debugEvents = Stream.value(_named(SyncStep.invited, 'Google Pixel 8', 0));
  });
  _screen('add-password-wrong', 'Máy mới · sai mật khẩu két 3 lần: máy cũ đóng kết nối', () => added([_named(SyncStep.addWrongPassword, '', 0)]),);
  _screen('add-code-several', 'Máy mới · hai máy cùng đang chờ trên Wi-Fi này', () => added([_named(SyncStep.addSeveral, '', 0)]),);
  _screen('sync-scan', 'Máy kia: quét mã bằng camera (hoặc nhập mã)', () => page('Quét mã', ScanCodePage(onSynced: () {})),
      setup: () => ScanCodePage.debugPreview = const ColoredBox(color: Color(0xFF2A2F36), child: Center(child: QrView(text: _qrText, size: 170))));
  SyncEvent ev(SyncStep k, {int check = 0, int received = 0, int sent = 0, int copies = 0, int done = 0, int total = 0, int bytes = 0, int bytesTotal = 0, int moved = 0}) =>
      SyncEvent(kind: k, check: check, name: '', peers: const [], peerIds: const [], received: received, sent: sent, removed: 0, copies: copies, done: done, total: total, bytes: BigInt.from(bytes), bytesTotal: BigInt.from(bytesTotal), moved: moved, repaired: 0, unrepaired: 0, code: '');
  _screen('sync-stop-confirm', 'Đang đồng bộ Google Drive · bấm Huỷ (hoặc Back) → hỏi lại', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.sending, done: 2, total: 5, bytes: 35 << 20, bytesTotal: 120 << 20)), onSynced: () {})),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('sync-cancel')));
    await t.pump(const Duration(milliseconds: 400));
  });
  _screen('sync-drive-listing', 'Google Drive: đang đọc những gì có trên Drive', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.driveListing, done: 3000)), onSynced: () {})));
  _screen('sync-drive-folders', 'Google Drive: tạo thư mục (bản cập nhật thư mục, lần đầu)', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.driveFolders, done: 212, total: 517)), onSynced: () {})));
  _screen('sync-drive-moving', 'Google Drive: dời tệp cũ vào thư mục', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.driveMoving, done: 1400, total: 2986)), onSynced: () {})));
  _screen('sync-drive-done-moved', 'Google Drive: xong, đã sắp xếp lại tệp, không có gì mới', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.done, moved: 2986)), onSynced: () {})));
  // A first sync (owner 2026-10-27): it said "Looking at Google Drive" while it read
  // every item and while the first big file went up.
  _screen('sync-drive-preparing', 'Đồng bộ lần đầu: đang chuẩn bị từng mục để gửi (có đếm), thay vì “Đang xem Google Drive”',
      () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.preparing, done: 86, total: 340)), onSynced: () {})));
  _screen('sync-drive-start', 'Vừa bắt đầu gửi: chưa có byte nào, chưa có tốc độ — các dòng vẫn giữ chỗ (so với màn kế bên)',
      () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.sending, done: 0, total: 340, bytesTotal: 131 << 20)), onSynced: () {})));
  _screen('sync-drive-first-file', 'Tệp đầu tiên đang lên: đã là “Đang gửi lên Google Drive”, số byte chạy mỗi giây',
      () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.sending, done: 0, total: 340, bytes: 38 << 20, bytesTotal: 131 << 20)), onSynced: () {})),
      setup: () => SyncProgress.debugRate = (2.4 * (1 << 20), 6));
  _screen('sync-drive-repairing', 'Gửi lại tệp bị thiếu/hỏng trên Google Drive: có tên riêng và đếm, không còn là “Đang xem”',
      () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.repairing, done: 1, total: 3, bytes: 4 << 20)), onSynced: () {})),
      setup: () => SyncProgress.debugRate = (1.8 * (1 << 20), 2));
  _screen('sync-drive-tidying', 'Dọn bản cũ trên Google Drive (mỗi ngày một lần): tên riêng, không lẫn với “xoá mục đã xoá”',
      () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.tidying, done: 12, total: 40)), onSynced: () {})));
  _screen('sync-drive-progress', 'Google Drive: đang gửi lên', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.sending, done: 128, total: 340, bytes: 52 << 20, bytesTotal: 131 << 20)), onSynced: () {})),
      setup: () => SyncProgress.debugRate = (2.4 * (1 << 20), 6));
  _screen('sync-drive-receiving', 'Google Drive: đang tải về', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.receiving, done: 40, total: 212, bytes: 18 << 20)), onSynced: () {})),
      setup: () => SyncProgress.debugRate = (3.1 * (1 << 20), 7));
  _screen('sync-drive-removing', 'Google Drive: xoá các mục đã xoá', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(ev(SyncStep.removing, done: 312, total: 700)), onSynced: () {})));
  _screen('sync-device-progress', 'Máy gần đây: đang nhận', () => page('Đồng bộ với máy gần đây', SyncProgress(events: Stream.value(ev(SyncStep.receiving, done: 64, total: 90, bytes: 210 << 20)), onSynced: () {})),
      setup: () => SyncProgress.debugRate = (9.8 * (1 << 20), 3));
  _screen('sync-interrupted', 'Bị gián đoạn (máy ngủ, mất mạng): bấm Tiếp tục', () => page('Đồng bộ', SyncProgress(events: Stream.value(ev(SyncStep.interrupted)), onSynced: () {}, retry: () => const Stream.empty())));
  const hosting = Hosting(qr: _qrText, findable: true, seconds: 274);
  Widget nearby() => page('Đồng bộ với máy gần đây', NearbyPage(address: '192.168.1.37', mirror: '', onSynced: () {}));
  SyncEvent named(SyncStep k, String name, int check) =>
      SyncEvent(kind: k, check: check, name: name, peers: const [], peerIds: const [], received: 0, sent: 0, removed: 0, copies: 0, done: 0, total: 0, bytes: BigInt.zero, bytesTotal: BigInt.zero, moved: 0, repaired: 0, unrepaired: 0, code: '');
  SyncEvent found(List<String> names) =>
      SyncEvent(kind: SyncStep.found, check: 0, name: '', peers: names, peerIds: [for (var i = 0; i < names.length; i++) 'a$i'], received: 0, sent: 0, removed: 0, copies: 0, done: 0, total: 0, bytes: BigInt.zero, bytesTotal: BigInt.zero, moved: 0, repaired: 0, unrepaired: 0, code: '');
  _screen('sync-nearby-waiting', 'Máy gần đây: cả hai máy mở màn hình này và chờ — tự tìm nhau, không cần nhập mã', nearby,
      setup: () => NearbyPage.debugHosting = hosting);
  _screen('sync-nearby-none', 'Máy gần đây: chờ một lúc chưa thấy máy nào — gợi ý cách sửa', nearby, setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugNothingYet = true;
  });
  _screen('sync-nearby-found-one', 'Máy gần đây: đã thấy máy kia, đang kết nối', nearby, setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugEvents = Stream.value(found(['']));
  });
  _screen('sync-nearby-confirm', 'Hai máy đã kết nối: tên máy + mã 472, tự đồng bộ sau 5 giây, chỉ còn nút Huỷ', nearby,
      setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugEvents = Stream.value(named(SyncStep.confirm, 'iPhone 15 Pro Max', 472));
  });
  _screen('sync-nearby-confirm-waiting', 'Hết 5 giây: máy này đã sẵn sàng, chờ máy kia', nearby, setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugEvents = Stream.value(named(SyncStep.confirm, 'iPhone 15 Pro Max', 472));
  }, act: (t) async {
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(seconds: 1));
    }
    await t.pump(const Duration(milliseconds: 300));
  });
  _screen('sync-nearby-pick', 'Thấy hai máy có két này: chọn máy muốn đồng bộ', nearby,
      setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugEvents = Stream.value(found(['iPad', 'Google Pixel 8']));
  });
  _screen('sync-peer-cancelled', 'Máy kia bấm Huỷ: máy này báo ngay', () => page('Đồng bộ', SyncProgress(events: Stream.value(named(SyncStep.peerCancelled, '', 0)), onSynced: () {})));
  _screen('sync-nearby-qr', 'Mạng chặn tìm nhau: bấm "Dùng mã QR" → hiện mã của máy này + nút Quét mã', nearby, setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugQr = true;
  }, act: (t) async {
    await t.drag(find.byType(Scrollable).first, const Offset(0, -400));
    await t.pump();
  });
  _screen('sync-allow-restore', 'Máy cũ (đang chờ đồng bộ, không cần bật gì): iPhone 16 khôi phục — tên máy + mã, tự tiếp tục sau 5 giây, có nút Huỷ', nearby,
      setup: () {
    NearbyPage.debugHosting = hosting;
    NearbyPage.debugEvents = Stream.value(named(SyncStep.askRestore, 'iPhone 16', 318));
  });
  _screen('restore-nearby-looking', 'Máy mới (khôi phục): đang tìm máy cũ trên Wi‑Fi', () => page('Từ máy khác', SyncProgress(
        restoring: true,
        events: const Stream.empty(),
        onSynced: () {},
        waiting: Builder(builder: (context) => NearbyLooking(lead: AppLocalizations.of(context).restoreNearbyLead, restoring: true, onScan: () {})),
      )));
  _screen('sync-restore-connected', 'Máy mới (khôi phục): đã kết nối với máy cũ, cùng mã — không phải bấm gì', () => page('Khôi phục', SyncProgress(restoring: true, events: Stream.value(named(SyncStep.connected, 'iPhone 15 Pro Max', 318)), onSynced: () {})));
  _screen('sync-peer-wrong-password', 'Máy cũ: máy mới nhập sai mật khẩu — máy cũ dừng, chỉ mới gửi ổ khoá của két', () => page('Đồng bộ với máy gần đây', SyncProgress(events: Stream.value(ev(SyncStep.peerWrongPassword)), onSynced: () {})));
  _screen('restore-already-here', 'Khôi phục một két đã có trên máy này (cùng 24 từ + mật khẩu)',
      () => page('Khôi phục', SyncProgress(restoring: true, events: Stream.value(ev(SyncStep.alreadyHere)), onSynced: () {})));
  _screen('restore-wrong-password', 'Máy mới: sai mật khẩu', () => page('Khôi phục', SyncProgress(restoring: true, events: Stream.value(ev(SyncStep.wrongPassword)), onSynced: () {})));
  _screen('sync-device-sending', 'Máy gần đây: đang gửi — ổ khoá trên đường truyền', () => page('Đồng bộ với máy gần đây', SyncProgress(events: Stream.value(ev(SyncStep.sending, done: 21, total: 90, bytes: 64 << 20, bytesTotal: 230 << 20)), onSynced: () {})),
      setup: () => SyncProgress.debugRate = (9.8 * (1 << 20), 3));
  _screen('sync-done', 'Xong', () => page('Đồng bộ', SyncProgress(events: Stream.value(ev(SyncStep.done, received: 12, sent: 3, copies: 1)), onSynced: () {})));
  _screen('sync-other-vault', 'Máy kia có két khác', () => page('Đồng bộ', SyncProgress(events: Stream.value(ev(SyncStep.otherVault)), onSynced: () {})));
  _screen('sync-unreachable', 'Không tới được máy kia', () => page('Đồng bộ', SyncProgress(events: Stream.value(ev(SyncStep.unreachable)), onSynced: () {})));
  _screen('sync-signin', 'Google Drive: phiên đăng nhập hết hạn', () => page('Đồng bộ', SyncProgress(events: Stream.value(ev(SyncStep.signIn)), onSynced: () {})));
  _screen('sync-failed', 'Không kết nối được', () => page('Đồng bộ', SyncProgress(events: Stream.value(ev(SyncStep.failed)), onSynced: () {})));
  SyncEvent failed(SyncStep k, String code) => SyncEvent(kind: k, check: 0, name: '', peers: const [], peerIds: const [], received: 0, sent: 0, removed: 0, copies: 0, done: 0, total: 0, bytes: BigInt.zero, bytesTotal: BigInt.zero, moved: 0, repaired: 0, unrepaired: 0, code: code);
  _screen('sync-drive-full', 'Google Drive đầy: nói rõ, kèm mã lỗi và Sao chép chi tiết', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(failed(SyncStep.driveFull, 'drive-full')), onSynced: () {})));
  _screen('sync-drive-repaired', 'Google Drive: đồng bộ xong, phát hiện 3 tệp trên Drive bị thiếu/hỏng (theo mã băm của chính Google) và đã gửi lại', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(SyncEvent(kind: SyncStep.done, check: 0, name: '', peers: const [], peerIds: const [], received: 2, sent: 1, removed: 0, copies: 0, done: 0, total: 0, bytes: BigInt.zero, bytesTotal: BigInt.zero, moved: 0, repaired: 3, unrepaired: 0, code: '')), onSynced: () {})));
  _screen('sync-drive-failed-code', 'Google Drive lỗi khác: mã lỗi để gửi kèm góp ý', () => page('Đồng bộ với Google Drive', SyncProgress(place: SyncPlace.drive, events: Stream.value(failed(SyncStep.failed, 'drive-rate-limited')), onSynced: () {})));
  _screen('settings-keys', 'Cài đặt · nhóm khoá của két: thêm Kiểm tra 24 từ và mật khẩu, Giữ 24 từ trong iCloud Keychain (tắt mặc định)', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    KeyBackup.debugSupported = true;
  }, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-backup-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 220));
    await t.pumpAndSettle();
  });
  _screen('key-backup-ask', 'Bật Giữ 24 từ trong iCloud Keychain: hỏi lại, nói rõ đánh đổi', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    KeyBackup.debugSupported = true;
  }, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-backup-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const ValueKey('key-backup-row')), matching: find.byType(Switch)));
    await t.pumpAndSettle();
  });
  // Android: the same through Google Block Store (owner 2026-10-27).
  _screen('settings-keys-google', 'Android · Cài đặt: Giữ 24 từ trong tài khoản Google (Block Store, tắt mặc định)', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    KeyBackup.debugSupported = true;
    KeyBackup.debugGoogle = true;
  }, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-backup-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 220));
    await t.pumpAndSettle();
  });
  _screen('key-backup-ask-google', 'Android · Bật Giữ 24 từ trong tài khoản Google: hỏi lại, nói rõ đánh đổi + cần khoá màn hình', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    KeyBackup.debugSupported = true;
    KeyBackup.debugGoogle = true;
  }, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-backup-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const ValueKey('key-backup-row')), matching: find.byType(Switch)));
    await t.pumpAndSettle();
  });
  _screen('key-check', 'Kiểm tra 24 từ và mật khẩu: chỉ so khớp, không hiện, không lưu', () => page('Kiểm tra 24 từ và mật khẩu', const KeyCheckScreen(libraryDir: '', hasPassword: true)), setup: () => KeyCheckScreen.debugResults = (words: true, password: false));
  // Version history (owner 2026-10-27): every item, on this device, 30 days / 1 GB unless changed.
  final wifi = _item('n1', ItemKind.note, 'Wifi nhà bà ngoại', 120, tags: ['t7']);
  HistoryVersion ver(String rev, int ago, {String? name, bool here = true, bool same = false, bool gone = false, int size = 96}) =>
      HistoryVersion(rev: rev, replacedMs: _now - ago, item: _item('n1', ItemKind.note, name ?? 'Wifi nhà bà ngoại', size),
          thisDevice: here, hasContent: !gone, sameContent: same);
  void history() {
    HistoryScreen.debugVersions = [
      ver('a1', 3600000),
      ver('a2', _day * 2, here: false),
      ver('a3', _day * 6, name: 'Wifi nhà ngoại', same: true),
      ver('a4', _day * 19, size: 64),
      ver('a5', _day * 27, gone: true),
    ];
    HistoryScreen.debugContent = (rev) => Uint8List.fromList(utf8.encode(switch (rev) {
          'a1' => 'Tên mạng: Nha Ba Ngoai 5G\nMật khẩu: đổi ngày 20/10, ghi trong sổ đỏ\n\nModem để trên tủ lạnh.',
          _ => 'Tên mạng: Nha Ba Ngoai\nMật khẩu: ghi trong sổ đỏ',
        }));
    HistoryScreen.debugDays = 30;
  }
  _screen('item-menu-history', 'Ghi chú · bấm giữ: thêm "Lịch sử phiên bản" cho mọi mục', home, section: 'note',
      act: (t) async {
    await t.longPress(find.byType(SelectableRow).first);
    await t.pumpAndSettle();
  });
  _screen('history-list', 'Lịch sử phiên bản của một ghi chú: giờ thay đổi, máy nào sửa, cỡ; bản đã bị dọn để tiết kiệm chỗ thì mờ', () => page('Lịch sử phiên bản', HistoryScreen(item: wifi)), setup: history);
  _screen('history-version', 'Mở một bản cũ: xem nội dung, "Khôi phục bản này" (bản hiện tại được giữ lại, nên hoàn tác được)', () => page('Lịch sử phiên bản', HistoryScreen(item: wifi)),
      setup: history, act: (t) async {
    await t.tap(find.byKey(const ValueKey('history-a2')));
    await t.pumpAndSettle();
  });
  _screen('history-empty', 'Chưa có bản cũ nào', () => page('Lịch sử phiên bản', HistoryScreen(item: wifi)),
      setup: () {
    HistoryScreen.debugVersions = const [];
    HistoryScreen.debugDays = 30;
  });
  _screen('history-settings', 'Cài đặt → Lịch sử phiên bản: giữ bao lâu (Tắt · 7 · 30 · 90 ngày), tối đa bao nhiêu (500 MB · 1 GB · 5 GB · Không giới hạn), Xoá toàn bộ', () => page('Lịch sử phiên bản', const HistorySettingsScreen()),
      setup: () => HistorySettingsScreen.debugState = (30, BigInt.from(1 << 30), BigInt.from(186) * BigInt.from(1 << 20)));
  _screen('settings-history', 'Cài đặt: dòng Lịch sử phiên bản; thanh dung lượng có thêm phần Lịch sử (xám)', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    SettingsScreen.debugHistoryBytes = BigInt.from(186) * BigInt.from(1 << 20);
  });
  _screen('lock-sync', 'Két tự khoá giữa lúc đồng bộ Google Drive: màn khoá như thường, thêm dòng "Đang đồng bộ 40%", màn hình vẫn sáng, đồng bộ chạy tiếp', lock,
      setup: () => syncStatus.value = const SyncStatus(drive: true, kind: SyncStep.receiving, done: 40, total: 100));
  _screen('report-problem', 'Cài đặt → Báo lỗi: các lỗi gần đây (chỉ mã và giờ), Góp ý, Sao chép chi tiết', () => page('Báo lỗi', const ErrorReportScreen()),
      setup: () => ErrorReportScreen.debugEntries = [
            (DateTime.fromMillisecondsSinceEpoch(_now - 600000), 'crash-ui', 'stateerror'),
            (DateTime.fromMillisecondsSinceEpoch(_now - 3600000), 'sync', 'drive-rate-limited'),
            (DateTime.fromMillisecondsSinceEpoch(_now - 3700000), 'sync', 'drive-server-error'),
            (DateTime.fromMillisecondsSinceEpoch(_now - 86400000), 'drive-sign-in', 'canceled'),
            (DateTime.fromMillisecondsSinceEpoch(_now - 2 * 86400000), 'vault', 'io-timed-out'),
          ]);
  _screen('mac-feedback', 'MacBook · Báo lỗi → Góp ý', () => page('Báo lỗi', const ErrorReportScreen()), size: const Size(1440, 900), setup: () => Links.debugCanOpen = false, act: (t) async {
    await t.tap(find.byKey(const ValueKey('error-feedback')));
    await t.pumpAndSettle();
  });
  _screen('backup-nudge', 'Tổng quan · két chưa sao lưu lần nào, không đồng bộ', home, section: 'home',
 setup: () => Prefs.write('last-backup', ''));
  _screen('backup-nudge-old', 'Thư viện · lần sao lưu cuối đã 45 ngày, không đồng bộ', home, section: 'library',
      setup: () => Prefs.write('last-backup', '${_now - 45 * 86400000}'));
  _screen('mac-backup-nudge', 'MacBook · Tổng quan · chưa sao lưu lần nào', home, section: 'home', size: const Size(1440, 900), setup: () => Prefs.write('last-backup', ''));
  _screen('settings-vault-code', 'Cài đặt · nhóm khoá: dòng Mở lại két này', () => settings(vault),
      act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('reopen-row')), 200, scrollable: find.byType(Scrollable).first);
    await Scrollable.ensureVisible(t.element(find.byKey(const ValueKey('reopen-row'))), alignment: .5);
    await t.pumpAndSettle();
  });
  Widget reopen({bool cloud = true}) => Builder(
      builder: (context) => Scaffold(
            appBar: AppBar(title: Text(AppLocalizations.of(context).reopenTitle)),
            body: ReopenVaultScreen(
              vault: const VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'preview', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false),
              mainLibrary: '',
              cloudOn: cloud,
              onShowWords: () {},
              onPassword: () {},
            ),
          ));
  void reopenFacts() {
    KeyBackup.debugSupported = true;
    ReopenVaultScreen.debugFacts = (set: 'A1B2', vaults: 2, savedAt: DateTime(2026, 11, 18));
  }
  _screen('reopen-vault', 'Cài đặt → Mở lại két này (bản sao iCloud đang bật)', reopen,
      setup: reopenFacts);
  _screen('reopen-vault-steps', 'Cài đặt → Mở lại két này · cuộn xuống: mã két và các bước trên máy mới', reopen,
      setup: reopenFacts,
      act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('reopen-step-2')), 200, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
  });
  _screen('reopen-vault-off', 'Cài đặt → Mở lại két này (không có bản sao trên mây)', () => reopen(cloud: false),
      setup: reopenFacts);
  // Filling passwords into other apps (owner 2026-12-20).
  void autofill({bool on = false, bool android = false}) {
    Autofill.debugSupported = true;
    Autofill.debugEnabled = on;
    if (android) {
      Autofill.debugAndroid = true;
      BiometricUnlock.debugKind = BiometricKind.fingerprint;
    }
  }
  Widget autofillPage({bool finger = false}) => Builder(
      builder: (context) => Scaffold(
            appBar: AppBar(title: Text(AppLocalizations.of(context).autofillTitle)),
            body: AutofillPage(vault: vault, bioKind: finger ? BiometricKind.fingerprint : BiometricKind.face),
          ));
  _screen('settings-autofill-row', 'Cài đặt · dòng Tự điền mật khẩu (dưới Xoá mật khẩu đã chép)', () => settings(vault),
      setup: autofill, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('autofill-row')), 200, scrollable: find.byType(Scrollable).first);
    await Scrollable.ensureVisible(t.element(find.byKey(const ValueKey('autofill-row'))), alignment: .5);
    await t.pumpAndSettle();
  });
  _screen('autofill-off', 'Cài đặt → Tự điền mật khẩu · iPhone, chưa bật', change: 'Bước “Cài đặt → Cài đặt chung → …” tô màu đỏ đậm', autofillPage, setup: autofill);
  _screen('autofill-on', 'Cài đặt → Tự điền mật khẩu · iPhone, đã bật', autofillPage, setup: () => autofill(on: true),
      marks: [() => find.byKey(const ValueKey('autofill-passkey-note'))]);
  _screen('autofill-android-off', 'Cài đặt → Tự điền mật khẩu · Android, chưa bật', change: 'Câu Chrome viết lại gọn hơn, đường dẫn tô màu đỏ đậm', () => autofillPage(finger: true),
      setup: () => autofill(android: true));
  _screen('autofill-android-on', 'Cài đặt → Tự điền mật khẩu · Android, đã bật', () => autofillPage(finger: true),
      setup: () => autofill(on: true, android: true),
      marks: [() => find.byKey(const ValueKey('autofill-passkey-note'))]);
  Widget picker(String host, {bool locked = false, bool finger = false}) => AutofillPicker(
        host: host,
        vault: vault,
        logins: _entries,
        locked: locked,
        bioKind: finger ? BiometricKind.fingerprint : BiometricKind.face,
        onUnlock: () {},
        onPick: (_) {},
        onCancel: () {},
      );
  _screen('autofill-site-ios', 'Trang web khác (Safari, iPhone) · chạm ô đăng nhập: gợi ý Cozy Safe trên bàn phím',
      () => const _FakeSite(host: 'github.com', android: false));
  _screen('autofill-site-android', 'Trang web khác (Chrome, Android) · chạm ô đăng nhập: gợi ý Cozy Safe',
      () => const _FakeSite(host: 'github.com', android: true));
  _screen('autofill-pick-locked', 'Chạm Cozy Safe ở trang web: mở khoá trước', () => picker('github.com', locked: true));
  _screen('autofill-pick', 'Đã mở khoá: mật khẩu của trang lên đầu', () => picker('github.com'));
  _screen('autofill-pick-none', 'Trang chưa có mật khẩu nào (shopee.vn)', () => picker('shopee.vn'));
  _screen('autofill-pick-android', 'Android · mở khoá bằng vân tay', () => picker('github.com', locked: true, finger: true),
      setup: () => BiometricUnlock.debugKind = BiometricKind.fingerprint);
  Widget saver({bool locked = false, ItemInfo? existing}) => AutofillSave(
        host: 'github.com',
        account: 'nguyenvana',
        password: 'Hn7#kLq2-xWm9Rt',
        vault: locked ? null : vault,
        locked: locked,
        bioKind: BiometricKind.fingerprint,
        existing: existing,
        onUnlock: () {},
        onSave: ({required name, required account, required update}) {},
        onCancel: () {},
      );
  _screen('autofill-save-ask', 'Chrome (Android) · đăng nhập xong: Android hỏi lưu vào Cozy Safe',
      () => const _FakeSite(host: 'github.com', android: true, save: true),
      setup: () => autofill(on: true, android: true));
  _screen('autofill-save-locked', 'Bấm Lưu: Cozy Safe mở ra, quét vân tay trước', () => saver(locked: true),
      setup: () => autofill(on: true, android: true));
  _screen('autofill-save', 'Đã mở khoá: xem lại rồi Lưu', () => saver(),
      setup: () => autofill(on: true, android: true));
  _screen('autofill-save-update', 'Tài khoản này ở github.com đã có: cập nhật mật khẩu', () => saver(existing: _entries.firstWhere((e) => e.id.startsWith('pw2'))),
      setup: () => autofill(on: true, android: true));
  // Passkeys (owner 2026-12-21: "làm passkey luôn").
  Widget passkeySaver({bool locked = false, String host = 'github.com', ItemInfo? existing}) => PasskeySave(
        host: host,
        account: 'nguyenvana',
        vault: locked ? null : vault,
        locked: locked,
        bioKind: BiometricKind.face,
        existing: existing,
        onUnlock: () {},
        onSave: ({required attach}) {},
        onCancel: () {},
      );
  _screen('passkey-ask', 'Trang web mời tạo passkey (minh hoạ, bảng do iOS/Android vẽ) · chọn Cozy Safe',
      () => const _FakeSite(host: 'github.com', android: false, save: true, passkey: true));
  _screen('passkey-save-locked', 'Chọn Cozy Safe: mở khoá trước', () => passkeySaver(locked: true),
      marks: [() => find.byKey(const ValueKey('passkey-save-unlock'))]);
  _screen('passkey-save-attach', 'Đã có mật khẩu GitHub cùng tài khoản: gắn passkey vào đó', () => passkeySaver(existing: _entries.firstWhere((e) => e.id.startsWith('pw2'))),
      marks: [() => find.byKey(const ValueKey('passkey-save-attach')), () => find.byKey(const ValueKey('passkey-save-go'))]);
  _screen('passkey-save-new', 'Trang chưa có gì trong két (shopee.vn): tạo mục mới', () => passkeySaver(host: 'shopee.vn'),
      marks: [() => find.byKey(const ValueKey('passkey-save-what'))]);
  _screen('password-passkey', 'Mật khẩu · mở GitHub: có passkey', () => EntryScreen(item: entry('pw2')),
      marks: [() => find.byKey(const ValueKey('entry-passkey-0'))]);
  _screen('settings-security', 'Cài đặt · Bảo mật (iPhone)', () => settings(vault),
      act: (t) async {
    await t.scrollUntilVisible(find.text('Tự khoá'), 200, scrollable: find.byType(Scrollable).first);
    await t.pump();
  });
  _screen('identity-card', 'Cài đặt · Đổi biểu tượng và màu', () => Builder(builder: (context) {
        WidgetsBinding.instance.addPostFrameCallback((_) => showIdentityCard(context, icon: 0, color: 3));
        return settings(vault);
      }));
  _screen('settings-display', 'Cài đặt · Hiển thị', () => settings(vault),
      act: (t) async {
        await t.scrollUntilVisible(find.byKey(const ValueKey('hold-home-row')), 200, scrollable: find.byType(Scrollable).first);
        await t.drag(find.byType(Scrollable).first, const Offset(0, 500));
        await t.pump();
      });
  _screen('settings-appearance', 'Cài đặt · Giao diện', () => settings(vault),
      act: (t) async {
    await t.scrollUntilVisible(find.text('Giao diện'), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 250));
    await t.pumpAndSettle();
    await t.tap(find.text('Giao diện'));
    await t.pumpAndSettle();
  });
  _screen('settings-language', 'Cài đặt · Ngôn ngữ', () => settings(vault),
      act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('language-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 250));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('language-row')));
    await t.pumpAndSettle();
  });
  Future<void> toAbout(WidgetTester t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('about-version')), 300, scrollable: find.byType(Scrollable).first);
    await t.pump();
  }
  _screen('settings-about', 'Cài đặt · Thông tin', () => settings(vault), act: toAbout);
  // The quick tour (owner 2026-10-26): tips over the real vault page, after a vault is
  // made (it is empty then), again from Settings (a vault with things in it), and the
  // shorter one after a restore.
  Future<void> tourOpen(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }
  const madeTips = [
    ('add', 'các ô thêm (két còn trống)'),
    ('items', 'chạm mở · giữ ra menu'),
    ('settings', 'nút Cài đặt'),
    ('lock', 'nút khoá: rời app là két tự khoá'),
    ('copy', 'bản thứ hai + 24 từ và mật khẩu · Tiếp sang Cài đặt'),
  ];
  for (final (i, (name, caption)) in madeTips.indexed) {
    _screen('tip-made-${i + 1}-$name', 'Hướng dẫn nhanh sau khi tạo két · ${i + 1}/10: $caption',
        () => const VaultHomeScreen(libraryDir: '', vault: vault, tour: TourKind.created),
        section: 'library',
        setup: () {
          CoachTour.debugStart = i;
          debugCamera = true; // a phone: Take photo and Record video are offered
          _itemsNow = const [];
        },
        act: tourOpen);
  }
  const fullTips = [
    ('add', 'nút +'),
    ('items', 'một mục: chạm mở · giữ ra menu · giữ rồi kéo'),
    ('tabs', 'các thẻ ở thanh dưới'),
    ('settings', 'nút Cài đặt'),
    ('lock', 'thẻ Tổng quan: giữ để khoá ngay'),
    ('copy', 'bản thứ hai + 24 từ và mật khẩu, không có nút: bấm Tiếp sang Cài đặt'),
  ];
  for (final (i, (name, caption)) in fullTips.indexed) {
    _screen('tip-guide-${i + 1}-$name', 'Hướng dẫn sử dụng (Cài đặt → Hướng dẫn sử dụng, két đã có đồ) · ${i + 1}/11: $caption',
        () => const VaultHomeScreen(libraryDir: '', vault: vault, tour: TourKind.guide),
        setup: () => CoachTour.debugStart = i,
        act: tourOpen);
  }
  _screen('tip-restored-1-add', 'Sau khi khôi phục: bản ngắn 4 gợi ý (thêm, mở, các thẻ, Cài đặt)',
      () => const VaultHomeScreen(libraryDir: '', vault: vault, tour: TourKind.restored),
      act: tourOpen);
  // User guide (owner 2026-10-26): near the top of Settings; it runs the vault tips, then
  // goes on in Settings, counting on.
  _screen('settings-top', 'Cài đặt · đầu trang: nhóm Trợ giúp (Hướng dẫn sử dụng, Góp ý) ngay dưới Đồng bộ',
      () => settings(vault),
      setup: () => SettingsScreen.debugSyncLog = const []);
  _screen('settings-security-group', 'Cài đặt · nhóm khoá của két',
      () => settings(vault),
      setup: () => SettingsScreen.debugSyncLog = const [],
      act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('lock-on-leave-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 260));
    await t.pumpAndSettle();
  });
  _screen('settings-lock-on-leave-off', 'Cài đặt · tắt “Khoá ngay khi rời ứng dụng” (máy hỏi Face ID/mật mã trước, như mọi cài đặt bảo mật)',
      () => settings(vault),
      setup: () => SettingsScreen.debugSyncLog = const [],
      act: (t) async {
    final row = find.byKey(const ValueKey('lock-on-leave-row'));
    await t.scrollUntilVisible(row, 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 200));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: row, matching: find.byType(Switch)));
    await t.pumpAndSettle();
  });
  _screen('autolock-menu-away', 'Cài đặt · Tự khoá khi đã tắt “Khoá ngay khi rời ứng dụng”', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    Prefs.write('lock-on-leave', '0');
  }, act: (t) async {
    await t.scrollUntilVisible(find.text('Tự khoá'), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 300));
    await t.pumpAndSettle();
    await t.tap(find.text('Tự khoá'));
  });
  _screen('tip-lock-away', 'Gợi ý Tự khoá khi đã tắt “Khoá ngay khi rời ứng dụng”: chỉ vào Cài đặt', change: 'Chữ “Cài đặt” tô màu đỏ đậm',
      () => const VaultHomeScreen(libraryDir: '', vault: vault, tour: TourKind.guide),
      setup: () {
    CoachTour.debugStart = 4;
    Prefs.write('lock-on-leave', '0');
  }, act: tourOpen);
  const settingsTips = [
    ('sync', 'nhóm Đồng bộ'),
    ('security', 'nhóm khoá: cách mở, mật khẩu, 24 từ'),
    ('shield', 'MỚI: nhóm tự khoá + che (chụp màn hình, ảnh thu nhỏ, ghi chú)'),
    ('backup', 'Sao lưu ra tệp'),
    ('guide', 'dòng Hướng dẫn sử dụng: xem lại bất cứ lúc nào'),
  ];
  for (final (i, (name, caption)) in settingsTips.indexed) {
    _screen('tip-guide-${i + 7}-$name', 'Hướng dẫn sử dụng trong Cài đặt · ${i + 7}/11: $caption',
        () => settings(vault, guideFrom: 6),
        setup: () {
          CoachTour.debugStart = i;
          SettingsScreen.debugSyncLog = const [];
        },
        act: tourOpen);
  }
  // The first tour after a vault is made goes on into Settings too (owner 2026-10-29).
  for (final (i, (name, caption)) in settingsTips.indexed) {
    _screen('tip-made-${i + 6}-$name', 'Hướng dẫn nhanh sau khi tạo két, tiếp trong Cài đặt · ${i + 6}/10: $caption',
        () => settings(vault, guideFrom: 5),
        setup: () {
          CoachTour.debugStart = i;
          SettingsScreen.debugSyncLog = const [];
        },
        act: tourOpen);
  }
  _screen('settings-debug-taps', 'Cài đặt · chạm 5 lần vào Phiên bản', () => settings(vault), act: (t) async {
    await toAbout(t);
    for (var i = 0; i < 5; i++) {
      await t.tap(find.byKey(const ValueKey('about-version')));
      await t.pump(const Duration(milliseconds: 120));
    }
  });
  _screen('settings-debug-on', 'Cài đặt · đã bật gỡ lỗi', () => settings(vault), setup: () => Prefs.write('debug-mode', '1'), act: toAbout);
  void debugSetup() {
    DebugScreen.debugNetworkBlocked = true;
    DebugScreen.debugSyncNow = 'Sending · 1/2 · 35/120 MB · 84 s';
    Prefs.write('debug-mode', '1');
    for (final (k, v) in [('run', 'start-open'), ('run', 'done-r2-s0-x0-4100ms'), ('look', 'same'), ('look', 'same'), ('run', 'start-change'), ('run', 'done-r0-s1-x0-2300ms')]) {
      SyncLog.add(k, v);
    }
  }
  _screen('debug', 'Trang gỡ lỗi', () => const DebugScreen(), setup: debugSetup);
  _screen('debug-more', 'Trang gỡ lỗi · cuộn xuống', () => const DebugScreen(), setup: debugSetup, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('debug-off')), 200, scrollable: find.byType(Scrollable).first);
    await t.pump();
  });
  _screen('debug-sync-log', 'Gỡ lỗi · Sổ đồng bộ', () => const DebugScreen(), setup: debugSetup, act: (t) async {
    await t.tap(find.byKey(const ValueKey('debug-sync-log')));
    await t.pumpAndSettle();
  });
  Widget driveCheckPage() => Builder(builder: (context) => groupedPage(context, Builder(builder: (context) =>
      Scaffold(appBar: AppBar(title: const Text('Kiểm tra Google Drive')), body: const DriveCheckScreen()))));
  _screen('drive-check', 'Gỡ lỗi · Kiểm tra Google Drive (chưa chạy)', driveCheckPage, setup: () {
    Prefs.write('drive-account', 'ban.do@gmail.com');
    DriveCheckScreen.debugResult = null;
  });
  _screen('drive-check-junk', 'Gỡ lỗi · Kiểm tra Google Drive: có tệp rác', driveCheckPage, setup: () {
    Prefs.write('drive-account', 'ban.do@gmail.com');
    DriveCheckScreen.debugResult = const DriveCounts(items: 98, folders: 172, current: 290, currentBytes: 1240000000, old: 214, oldBytes: 96000000,
        journal: 141, junk: 37, junkBytes: 81000000, unknown: 0, summary: '');
  });
  _screen('drive-check-clean', 'Gỡ lỗi · Kiểm tra Google Drive: không có rác', driveCheckPage, setup: () {
    Prefs.write('drive-account', 'ban.do@gmail.com');
    DriveCheckScreen.debugResult = const DriveCounts(items: 98, folders: 172, current: 290, currentBytes: 1240000000, old: 214, oldBytes: 96000000,
        journal: 141, junk: 0, junkBytes: 0, unknown: 0, summary: '');
  });
  _screen('autolock-menu', 'Cài đặt · Tự khoá', () => settings(vault), act: (t) async {
    await t.tap(find.text('Tự khoá'));
  });
  Widget sheetOver(Widget sheet) => Builder(builder: (context) {
        WidgetsBinding.instance.addPostFrameCallback((_) => showModalBottomSheet<bool>(context: context, builder: (_) => sheet));
        return home();
      });
  _screen('originals-photos', 'Vừa cất 5 ảnh vào két', () => sheetOver(const DeleteOriginalsSheet(count: 5, photos: true)),
      section: 'library');
  _screen('originals-files', 'Vừa cất 2 tệp vào két', () => sheetOver(const DeleteOriginalsSheet(count: 2, photos: false)),
      section: 'file');
  _screen('blur', 'Thư viện · làm mờ ảnh thu nhỏ (mặc định)', home, section: 'library');
  _screen('security-info', 'Cách két được bảo vệ · đầu trang', () => const SecurityInfoScreen());
  _screen('security-info-2', 'Cách két được bảo vệ · giữa trang', () => const SecurityInfoScreen(), act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('sec-4')), 300, scrollable: find.byType(Scrollable).first);
    await t.pump();
  });
  _screen('security-info-3', 'Cách két được bảo vệ · cuối trang', () => const SecurityInfoScreen(), act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('sec-tech')), 300, scrollable: find.byType(Scrollable).first);
    await t.scrollUntilVisible(find.textContaining('kiểm toán'), 300, scrollable: find.byType(Scrollable).first);
  });
  Future<void> showInTrash(WidgetTester t, String text) =>
      t.scrollUntilVisible(find.text(text), 200, scrollable: find.byType(Scrollable).first);
  Future<void> settleTrash(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
  }
  _screen('trash', 'Đã xoá gần đây', () => const Readable(child: TrashScreen()));
  _screen('ts-trash', 'Chế độ tuyệt mật · Đã xoá gần đây: ảnh, video thành dòng có biểu tượng (không ô trống)', () => const Readable(child: TrashScreen()));
  if (selectShown) {
    _screen('trash-select', 'Đã xoá · bấm Chọn rồi chạm 2 mục', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('trash-more')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('trash-select')));
        await t.pump();
        await t.tap(find.byType(PrivateThumb).first);
        await t.pump();
        await t.tap(find.text('Mật khẩu wifi cũ'));
        await t.pump();
      });
  }
  if (selectShown) {
    _screen('trash-drag', 'Đã xoá · bấm giữ 1 ảnh rồi quẹt sang mục khác', () => const Readable(child: TrashScreen()),
      act: (t) async {
        final from = t.getCenter(find.byType(PrivateThumb).first);
        final g = await t.startGesture(from);
        await t.pump(kLongPressTimeout + const Duration(milliseconds: 50));
        await g.moveBy(const Offset(40, 0));
        await t.pump();
        await g.moveTo(t.getCenter(find.byType(PrivateThumb).last));
        await t.pump();
        await g.up();
      });
  }
  _screen('trash-preview', 'Đã xoá · chạm 1 ảnh', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.tap(find.byType(PrivateThumb).first);
        await settleTrash(t);
      });
  _screen('trash-preview-video', 'Đã xoá · chạm 1 video (có ảnh nhỏ)', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('trash-video-mark')));
        await settleTrash(t);
      });
  _screen('trash-preview-file', 'Đã xoá · chạm tệp bị xoá ở máy khác', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await showInTrash(t, 'Hop-dong-thue-nha-cu.pdf');
        await t.pump();
        await t.tap(find.text('Hop-dong-thue-nha-cu.pdf'));
        await settleTrash(t);
      });
  _screen('trash-menu', 'Đã xoá · bấm giữ 1 ảnh', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.longPress(find.byType(PrivateThumb).first);
        await t.pumpAndSettle();
      });
  _screen('trash-info', 'Đã xoá · bấm giữ → Thông tin', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await showInTrash(t, 'Hop-dong-thue-nha-cu.pdf');
        await t.pump();
        await t.longPress(find.text('Hop-dong-thue-nha-cu.pdf'));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('menu-info')));
        await t.pumpAndSettle();
      });
  if (selectShown) {
    _screen('trash-purge-confirm', 'Đã xoá · chọn 2 mục → Xoá vĩnh viễn', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('trash-more')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('trash-select')));
        await t.pump();
        await t.tap(find.byType(PrivateThumb).first);
        await t.tap(find.text('Mật khẩu wifi cũ'));
        await t.pump();
        await t.tap(find.byKey(const ValueKey('trash-purge')));
        await t.pumpAndSettle();
      });
  }
  // Owner 2026-10-27: two parts, and Restore asks first with a clearer icon.
  _screen('trash-held-part', 'Đã xoá · phần thứ hai: “Đã xoá hẳn trên máy khác”, chỉ còn trên máy này, không đồng bộ nữa',
      () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.scrollUntilVisible(find.byKey(const ValueKey('trash-part-held')), 200, scrollable: find.byType(Scrollable).first);
        await t.drag(find.byType(Scrollable).first, const Offset(0, -120));
        await t.pumpAndSettle();
      });
  _screen('trash-restore-confirm', 'Đã xoá · bấm giữ 1 ảnh → Khôi phục: hỏi trước', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.longPress(find.byType(PrivateThumb).first);
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('menu-restore')));
        await t.pumpAndSettle();
      });
  _screen('trash-empty', 'Đã xoá gần đây · trống', () => const Readable(child: TrashScreen()), setup: () => _noTrash = true);
  _screen('delete-confirm-one', 'Thư viện · bấm giữ 1 ảnh → Xoá', home, section: 'library', act: (t) async {
    await t.longPress(find.byType(PrivateThumb).at(2));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-delete')));
    await t.pumpAndSettle();
  });
  if (selectShown) {
    _screen('delete-confirm-many', 'Thư viện · chọn 3 ảnh → Xoá', home, section: 'library', act: (t) async {
    await _viaMore(t, 'select-button');
    await t.pump();
    for (final i in [1, 2, 4]) {
      await t.tap(find.byType(PrivateThumb).at(i));
      await t.pump();
    }
    await t.tap(find.byKey(const ValueKey('select-delete')));
    await t.pumpAndSettle();
  });
  }
  _screen('delete-confirm-note', 'Sửa ghi chú · bấm Xoá', () => NoteScreen(item: _items.firstWhere((i) => i.kind == ItemKind.note)),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('note-delete')));
    await t.pumpAndSettle();
  });
  if (groupsShown) {
    _screen('delete-confirm-tag', 'Bấm giữ chip nhóm → Xoá nhóm', home, section: 'library', act: (t) async {
    await t.longPress(find.text('Du lịch').first);
    await t.pumpAndSettle();
    await t.tap(find.text('Xoá nhóm'));
    await t.pumpAndSettle();
  });
  }
  if (selectShown) {
    _screen('drag-select', 'Thư viện · bấm giữ 1 ảnh rồi quẹt qua 6 ảnh', home, section: 'library', act: (t) async {
    final g = await t.startGesture(t.getCenter(find.byType(PrivateThumb).at(1)));
    await t.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await g.moveBy(const Offset(30, 0));
    await t.pump();
    await g.moveTo(t.getCenter(find.byType(PrivateThumb).at(4)));
    await t.pump();
    await g.moveTo(t.getCenter(find.byType(PrivateThumb).at(6)));
    await t.pump();
    await g.up();
  });
  }
  const words = 'bounce announce episode wreck engine define poet hand figure slide beef confirm frown notice actor mom surround nurse feature ski gadget volume cousin cancel';
  _screen('kit-password', 'Khoá khôi phục: sau Face ID còn phải nhập mật khẩu két', () => const KitPasswordScreen(libraryDir: ''));
  _screen('kit', 'Khoá khôi phục: 24 từ che sẵn, có nút Đổi khoá khôi phục', () => EmergencyKitScreen(keyText: words, confirm: false, onChange: () {}));
  _screen('kit-print-ask', 'Khoá khôi phục · bấm In ra', () => const EmergencyKitScreen(keyText: words, confirm: false), act: (t) async {
    await t.tap(find.byKey(const ValueKey('kit-print')));
    await t.pumpAndSettle();
  });
  Widget change(int step) => ChangeKeyScreen(libraryDir: '', password: '', onBackup: () async {});
  for (final (i, name, what) in [
    (0, 'intro', 'giải thích: dữ liệu giữ nguyên, PIN/Face ID dùng tiếp, bản sao lưu cũ cần khoá cũ'),
    (1, 'words', '24 từ mới'),
    (2, 'check', 'gõ lại 4 từ'),
    (3, 'done', 'xong, nhắc sao lưu lại'),
  ]) {
    _screen('change-key-$name', 'Đổi khoá khôi phục · $what', () => change(i), setup: () {
      ChangeKeyScreen.debugWords = words;
      ChangeKeyScreen.debugStep = i;
    });
  }
  _screen('kit-shown', 'Khoá khôi phục: sau khi bấm Xem', () => const EmergencyKitScreen(keyText: words, confirm: false),
      act: (t) => t.tap(find.byKey(const ValueKey('secret-show'))));
  _screen('kit-confirm', 'Khoá khôi phục lần đầu (sau khi đặt mật khẩu sao lưu): gõ lại 4 từ', () => const EmergencyKitScreen(keyText: words, confirm: true), act: (t) async {
    await t.ensureVisible(find.byKey(const ValueKey('kit-confirm-words')));
    await t.enterText(find.byKey(const ValueKey('words-field-2')), 'epis');
    await t.pumpAndSettle();
  });
  _screen('backup-password', 'Mật khẩu sao lưu: ô nhập che sẵn', () => const BackupPasswordScreen(libraryDir: '', change: false),
      act: (t) async {
    await t.enterText(find.byType(TextField).first, 'orange kettle whispers at dawn');
  });
  _screen('password-common', 'Mật khẩu: bị từ chối vì quá phổ biến (kể cả thêm số)', () => const BackupPasswordScreen(libraryDir: '', change: false),
      act: (t) async {
    await t.enterText(find.byType(TextField).first, 'Sunshine2024!');
    await t.pump();
  });
  _screen('password-guessable', 'Mật khẩu: bị từ chối vì quá ít ký tự khác nhau', () => const BackupPasswordScreen(libraryDir: '', change: false),
      act: (t) async {
    await t.enterText(find.byType(TextField).first, 'abababababab');
    await t.pump();
  });
  _screen('change-password', 'Đổi mật khẩu', () => const BackupPasswordScreen(libraryDir: '', change: true));
  void useWords() {
    NewVaultScreen.debugWords = words;
    NewVaultScreen.debugSkipMode = true; // these shots are of the later steps
  }
  Future<void> tapKey(WidgetTester t, String key) async {
    await t.ensureVisible(find.byKey(ValueKey(key)));
    await t.pump();
    await t.tap(find.byKey(ValueKey(key)));
    await t.pump(const Duration(milliseconds: 300));
  }





  _screen('delete-countdown', 'Xoá két · 10 giây đếm ngược', () => const Scaffold(body: SizedBox.expand(key: ValueKey('host'))),
      act: (t) async {
    confirmCountdown(t.element(find.byKey(const ValueKey('host'))), title: 'Xoá vĩnh viễn két này?');
    await t.pump();
    await t.pump(const Duration(milliseconds: 3200));
  });
  List<VaultSlot> slots() => [
        VaultSlot(libraryDir: '', id: 'e0a966aed6bec8151ebb59139e5aa773', sizeBytes: BigInt.from(1843 << 20), hasPassword: true, hasPin: false, hasBiometric: true, isOpen: true,
            createdMs: PlatformInt64Util.from(_now - 40 * Duration.millisecondsPerDay)),
        VaultSlot(libraryDir: '-3fa9', id: '3fa9c1d2e4b5a6978877665544332211', sizeBytes: BigInt.from(37 << 20), hasPassword: true, hasPin: false, hasBiometric: false, isOpen: false,
            createdMs: PlatformInt64Util.from(_now - 12 * Duration.millisecondsPerDay)),
        VaultSlot(libraryDir: '', id: '9b3ad0e1f2c4475a8e61d39b2f0c18d3',
            sizeBytes: BigInt.from(212 << 10),
            hasPassword: true,
            hasPin: false,
            hasBiometric: false,
            isOpen: false,
            createdMs: PlatformInt64Util.from(_now - 90 * Duration.millisecondsPerDay),
            deleteAtMs: PlatformInt64Util.from(_now + 5 * Duration.millisecondsPerDay)),
      ];
  _screen('vault-manager', 'Cài đặt → Quản lý két', () => VaultManagerScreen(libraryDir: '', onNewVault: () async {}),
      setup: () => VaultManagerScreen.debugSlots = slots());
  _screen('vault-manager-menu', 'Quản lý két · chạm một két đang khoá (bộ 24 từ riêng)', () => const VaultManagerScreen(libraryDir: ''),
      setup: () => VaultManagerScreen.debugSlots = slots(),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-slot-3fa9c1d2e4b5a6978877665544332211')));
    await t.pumpAndSettle();
  });
  _screen('vault-manager-test', 'Quản lý két · chạm két thử nghiệm (bản test kín)', () => const VaultManagerScreen(libraryDir: ''),
      setup: () {
    VaultManagerScreen.debugSlots = slots();
    TestLogin.debugVaultId = '3fa9c1d2e4b5a6978877665544332211';
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-slot-3fa9c1d2e4b5a6978877665544332211')));
    await t.pumpAndSettle();
  });
  _screen('vault-manager-deleting', 'Quản lý két · chạm két đang chờ xoá (quên mật khẩu)', () => const VaultManagerScreen(libraryDir: ''),
      setup: () => VaultManagerScreen.debugSlots = slots(),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-slot-9b3ad0e1f2c4475a8e61d39b2f0c18d3')));
    await t.pumpAndSettle();
  });
  _screen('vault-manager-open', 'Quản lý két · chạm két đang mở', () => VaultManagerScreen(libraryDir: '', onNewVault: () async {}, onReopen: () async {}),
      setup: () {
    Prefs.write('vault-code.e0a966aed6bec8151ebb59139e5aa773', '7F3A-9K2Q');
    VaultManagerScreen.debugSlots = slots();
    VaultManagerScreen.debugItems = 342;
    VaultManagerScreen.debugOpen = const VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'e0a966aed6bec8151ebb59139e5aa773', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false);
    VaultManagerScreen.debugDrive = 'ban.do@gmail.com';
  },
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-slot-e0a966aed6bec8151ebb59139e5aa773')));
    await t.pumpAndSettle();
  });
  _screen('vault-manager-keep', 'Két trên máy này · chạm két đang hẹn xoá', () => const VaultManagerScreen(libraryDir: ''),
      setup: () => VaultManagerScreen.debugSlots = slots(),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('vault-slot-9b3ad0e1f2c4475a8e61d39b2f0c18d3')));
    await t.pumpAndSettle();
  });
  _screen('vault-delete-other', 'Quản lý két · Xoá két đang khoá: thông tin két + mật khẩu của két', () => DeleteVaultScreen(libraryDir: '', otherId: '3fa9c1d2e4b5a6978877665544332211', sizeText: '37 MB', slot: slots()[1]),
      setup: () => DeleteVaultScreen.debugDrive = true);
  _screen('vault-delete-pending', 'Quản lý két · Xoá két đang chờ xoá: giờ yêu cầu + giờ xoá, nút Giữ két lại', () => DeleteVaultScreen(libraryDir: '', otherId: '9b3ad0e1f2c4475a8e61d39b2f0c18d3', sizeText: '212 KB', slot: slots()[2], deleteAtMs: _now + 5 * Duration.millisecondsPerDay));
  _screen('vault-delete-open', 'Cài đặt → Quản lý két → két đang mở → Xoá két', () => DeleteVaultScreen(libraryDir: '', vault: const VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'e0a966aed6bec8151ebb59139e5aa773', name: '', icon: 'home', color: 'green', hasPassword: true, topSecret: false), sizeText: '1.8 GB · 342 mục', slot: slots()[0]),
      setup: () {
    DeleteVaultScreen.debugDrive = true;
    VaultManagerScreen.debugItems = 342;
    VaultManagerScreen.debugDrive = 'ban.do@gmail.com';
  });
  _screen('welcome', 'Màn đầu tiên: Tạo két mới · Khôi phục két', () => const WelcomeScreen(libraryDir: ''));
  _screen('welcome-adding', 'Quản lý két → Tạo két mới: về màn đầu như lúc mới cài, có nút quay lại', () => const WelcomeScreen(libraryDir: '', adding: true));
  _screen('welcome-test', 'Màn đầu tiên · bản test kín Android: thêm Đăng nhập thử nghiệm', () => const WelcomeScreen(libraryDir: ''),
      setup: () => TestLogin.debugShown = true);
  _screen('lock-test', 'Màn khoá · bản test kín: nút Đăng nhập thử nghiệm ngay trên màn', lock,
      setup: () => TestLogin.debugShown = true);
  _screen('restore-keys', 'Khôi phục · 1. Nhập 24 từ và mật khẩu', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'));
  _screen('restore-keys-pick', 'Khôi phục · bấm iCloud, tài khoản có 3 bộ 24 từ: chọn bộ nào (ghi két mỗi bộ mở)', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'),
      setup: () => KeyBackup.debugStore = {
            'secret-key.a1': jsonEncode({'v': 1, 'key': base64Encode(List.filled(32, 161)), 'vaults': ['7F3A-9K2Q'], 'looks': {'7F3A-9K2Q': 'home/green'}}),
            'secret-key.b2': jsonEncode({'v': 1, 'key': base64Encode(List.filled(32, 178)), 'vaults': ['K8M2-4TXQ', 'P3RA-77ZD'], 'looks': {'K8M2-4TXQ': 'love/red', 'P3RA-77ZD': 'work/night'}}),
            'secret-key': base64Encode(List.filled(32, 0xc4)),
          },
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('restore-cloud')));
        await t.pumpAndSettle();
      });
  _screen('restore-keys-cloud', 'Khôi phục · đã chọn bộ từ iCloud: 24 từ điền vào, nút iCloud sáng xanh, chỉ còn gõ mật khẩu', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'),
      setup: () {
        RecoveryWords.makesKey = (w) => w == _cloudWords;
        KeyBackup.debugStore = {'secret-key.a1': jsonEncode({'v': 1, 'key': base64Encode(List.filled(32, 161)), 'vaults': ['7F3A-9K2Q']})};
      },
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('restore-cloud')));
        await t.pumpAndSettle();
      });
  _screen('restore-keys-google', 'Khôi phục · Android: nút thứ ba là Google', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'),
      setup: () => KeyBackup.debugGoogle = true);
  _screen('restore-keys-typing', 'Khôi phục · đang gõ: 2 từ đã xong (chấm + ✓), 1 từ sai (viền đỏ), đang gõ ô 4', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'), act: (t) async {
    await t.enterText(find.byKey(const ValueKey('words-field-0')), 'boun');
    await t.enterText(find.byKey(const ValueKey('words-field-1')), 'announce');
    await t.enterText(find.byKey(const ValueKey('words-field-2')), 'episod3');
    await t.enterText(find.byKey(const ValueKey('words-field-3')), 'wre');
    await t.pump();
  });
  _screen('restore-keys-wrong-order', 'Khôi phục · đủ 24 từ có thật nhưng hai từ đổi chỗ', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'), setup: () => RecoveryWords.makesKey = (w) => w == words, act: (t) async {
    final w = words.split(' ');
    final first = w[0];
    w[0] = w[1];
    w[1] = first;
    await t.enterText(find.byKey(const ValueKey('words-field-0')), w.join(' '));
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const ValueKey('words-no-key')));
    await t.pumpAndSettle();
  });
  _screen('restore-source', 'Khôi phục · 1. Két đang ở đâu? (chọn nguồn trước)', () => const RestorePickScreen(libraryDir: ''),
      setup: () => RestorePickScreen.debugDrive = true);
  _screen('restore-keys-file', 'Khôi phục từ tệp sao lưu · đã chọn tệp → 24 từ + mật khẩu', () => const RestoreKeysScreen(libraryDir: '', filePath: '', fileName: 'Cozy Safe 2026-10-31.cozysafe'));
  _screen('restore-drive-first', 'Khôi phục từ Google Drive · đăng nhập Drive trước, rồi 24 từ + mật khẩu', () => const DriveJoinScreen(libraryDir: ''),
      setup: () => DriveJoinScreen.debugAccount = 'ban.do@gmail.com');
  _screen('invite-password', 'Máy mới · đã nối với máy cũ, nhập mật khẩu két', () => page('Từ máy khác', SyncProgress(restoring: true, events: Stream.fromIterable([_named(SyncStep.connected, 'iPhone 15 Pro Max', 0), _named(SyncStep.askPassword, '', 0)]), onSynced: () {})),);
  _screen('invite-password-wrong', 'Máy mới · sai mật khẩu két: còn 2 lần', () => page('Từ máy khác', SyncProgress(restoring: true, events: Stream.fromIterable([_named(SyncStep.connected, 'iPhone 15 Pro Max', 0), _named(SyncStep.askPassword, '', 2)]), onSynced: () {})),);
  _screen('restore-none', 'Khôi phục · không còn nơi nào giữ két', () => const RestorePickScreen(libraryDir: ''),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('restore-none')));
    await t.pumpAndSettle();
  });
  _screen('restore-drive', 'Khôi phục · Google Drive (24 từ đã nhập ở bước 1)', () => const DriveJoinScreen(libraryDir: '', words: 'fake', password: 'fake'),
      setup: () => DriveJoinScreen.debugAccount = 'me@example.com');
  _screen('new-vault-biometric', 'Tạo két · Face ID: Bật hoặc Để sau (sau mật khẩu)', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: () {
    useWords();
    NewVaultScreen.debugBiometricStep = true;
  });
  _screen('new-vault-bio-later', 'Tạo két · Face ID: bấm Để sau', () => const NewVaultScreen(libraryDir: '', first: true), setup: () {
    useWords();
    NewVaultScreen.debugBiometricStep = true;
  }, act: (t) async {
    await t.tap(find.byKey(const ValueKey('bio-no')));
    await t.pumpAndSettle();
  });
  // A vault in a few taps (owner 2026-11-05): the words with their cloud copy, then the
  // password last, which makes the vault.
  _screen('new-vault-words', 'Tạo két · 24 từ, bản sao iCloud Keychain bật sẵn', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords);
  _screen('new-vault-words-google', 'Tạo két · Android: bản sao với Google', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: () {
    useWords();
    KeyBackup.debugGoogle = true;
  });
  _screen('new-vault-words-shown', 'Tạo két · 24 từ sau khi chạm Xem', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords, act: (t) => tapKey(t, 'secret-show'));
  Future<void> cloudOff(WidgetTester t) async {
    await tapKey(t, 'words-cloud');
    await t.pumpAndSettle();
  }
  _screen('new-vault-words-off', 'Tạo két · tắt bản sao: nút thành "Tôi đã ghi lại"', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords,
      act: cloudOff);
  _screen('new-vault-check', 'Tạo két · gõ lại 4 từ, có "Bỏ qua, kiểm sau"', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords,
      act: (t) async {
    await cloudOff(t);
    await tapKey(t, 'words-done');
    await t.pumpAndSettle();
  });
  _screen('new-vault-check-cloud', 'Tạo két · bật iCloud: vẫn gõ lại 4 từ, Bỏ qua là đi tiếp luôn (không cảnh báo)', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords,
      act: (t) async {
    await tapKey(t, 'words-done');
    await t.pumpAndSettle();
  });
  _screen('new-vault-check-skip', 'Tạo két · bấm Bỏ qua: cảnh báo trước', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords,
      act: (t) async {
    await cloudOff(t);
    await tapKey(t, 'words-done');
    await t.pumpAndSettle();
    await tapKey(t, 'check-skip');
    await t.pumpAndSettle();
  });
  _screen('new-vault', 'Tạo két · mật khẩu, rồi sang bước Xem lại', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords,
      act: (t) async {
    await tapKey(t, 'words-done');
    await t.pumpAndSettle();
    // With the cloud copy on, the check of four words comes first; Skip goes straight on.
    await tapKey(t, 'check-skip');
    await t.pumpAndSettle();
  });
  Future<void> toReview(WidgetTester t) async {
    await tapKey(t, 'words-done');
    await t.pumpAndSettle();
    // With the cloud copy on, the check of four words comes first; Skip goes straight on.
    await tapKey(t, 'check-skip');
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('new-password')).first, 'orange kettle whispers at dawn');
    await t.enterText(find.byKey(const ValueKey('new-password-again')).first, 'orange kettle whispers at dawn');
    await t.pump();
    await tapKey(t, 'password-next');
    await t.pumpAndSettle();
  }
  _screen('new-vault-review', 'Tạo két · bước cuối: Xem lại, nút Tạo két', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords,
      act: toReview);
  _screen('new-vault-look', 'Tạo két · bước 2: Biểu tượng và màu (sau Chế độ)', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: () => NewVaultScreen.debugWords = words,
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('mode-everyday')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('mode-next')));
    await t.pumpAndSettle();
  });
  _screen('new-vault-password', 'Tạo két · mật khẩu: đang gõ', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords, act: (t) async {
    await tapKey(t, 'words-done');
    await t.pumpAndSettle();
    // With the cloud copy on, the check of four words comes first; Skip goes straight on.
    await tapKey(t, 'check-skip');
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const ValueKey('new-password')).first, 'sunflower');
    await t.pump();
  });
  _screen('new-vault-second', 'Tạo két (máy đã có két) · vào thẳng chọn chế độ', () => const NewVaultScreen(libraryDir: '', first: false),
      setup: () => NewVaultScreen.debugWords = words,
      );
  Future<void> toKeys(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('mode-everyday')));
    await t.pump();
    await t.tap(find.byKey(const ValueKey('mode-next')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('look-next')));
    await t.pumpAndSettle();
  }
  _screen('new-vault-keys', 'Tạo két (máy đã có két) · chọn bộ 24 từ: dùng bộ của máy', () => const NewVaultScreen(libraryDir: '', first: false),
      setup: () => NewVaultScreen.debugWords = words,
      act: toKeys);
  _screen('new-vault-keys-new', 'Tạo két · chọn Tạo bộ mới → tiếp theo là 24 từ mới', () => const NewVaultScreen(libraryDir: '', first: false),
      setup: () => NewVaultScreen.debugWords = words,
      act: (t) async {
    await toKeys(t);
    await t.tap(find.byKey(const ValueKey('keys-new')));
    await t.pumpAndSettle();
  });
  // Once, on a later open, when the four words were skipped.
  _screen('words-unchecked-tip', 'Mở két lần sau · 24 từ chưa kiểm: mẹo một lần', change: 'Câu viết lại gọn hơn, “Cài đặt” tô màu đỏ đậm', home,
      setup: () => Prefs.write(wordsUncheckedPref('v'), '1'),
      act: (t) async {
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(milliseconds: 400));
  });

  // Once, when a vault has a login and AutoFill is off (2026-12-24).
  _screen('autofill-invite', 'MỚI: két có mật khẩu, Tự điền đang tắt · lời mời một lần', home, section: 'password',
      change: 'MỚI: lời mời bật Tự điền, chỉ hiện một lần. Lời viết lại, đường dẫn Cài đặt tô màu đỏ đậm. Bật: iOS 18 hiện bảng hỏi của Apple ngay trong app, iOS 17 mở trang Tự điền, Android hiện bảng chọn dịch vụ',
      marks: [() => find.byKey(const ValueKey('tip-action'))],
      setup: () {
        withEntries();
        Prefs.write(Autofill.invitePref, '0');
        Autofill.debugSupported = true;
        Autofill.debugEnabled = false;
      },
      act: (t) async {
    for (var i = 0; i < 14; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.pump(const Duration(milliseconds: 400));
  });

  // Every action button at the bottom, within the thumb's reach (2026-10-25).
  _screen('bottom-note', 'Sửa ghi chú · bàn phím đóng: Xong · Gửi · Xoá ở dưới',
      () => NoteScreen(item: _items.firstWhere((i) => i.kind == ItemKind.note)));
  _screen('bottom-note-typing', 'Sửa ghi chú · bàn phím mở: định dạng + ẩn bàn phím',
      () => _FakeKeyboard(child: NoteScreen(item: _formatted)),
      act: (t) async {
        t.view.viewInsets = const FakeViewPadding(bottom: 336 * 2);
        t.view.padding = const FakeViewPadding(top: 59 * 2);
        await t.pump();
        final r = t.getRect(find.byType(TextField));
        await t.tapAt(r.topLeft + const Offset(150, 108));
        await t.pump();
      });
  _screen('bottom-file-image', 'Tệp · mở CCCD-mat-truoc.jpg', () => FileViewScreen(item: _items.firstWhere((i) => i.name == 'CCCD-mat-truoc.jpg'), vaultId: 'v'));
  _screen('bottom-file-other', 'Tệp · mở hop-dong.docx', () => FileViewScreen(item: _item('d1', ItemKind.file, 'hop-dong.docx', 48000), vaultId: 'v'));
  _screen('bottom-trash', 'Đã xoá gần đây · Chọn ở thanh dưới', () => const Readable(child: TrashScreen()));
  if (selectShown) {
    _screen('bottom-trash-select', 'Đã xoá · bấm Chọn', () => const Readable(child: TrashScreen()),
      act: (t) async {
        await t.tap(find.byKey(const ValueKey('trash-more')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('trash-select')));
        await t.pump();
        await t.tap(find.byKey(ValueKey('trash-${'x1'.padRight(32, '_')}')));
        await t.pump();
      });
  }
  if (selectShown) {
    _screen('bottom-select', 'Thư viện · đang chọn: Xong và Chọn tất cả ở thanh dưới', home, section: 'library', act: (t) async {
    await _viaMore(t, 'select-button');
    await t.pump();
  });
  }
  _screen('bottom-icons', 'Tạo két · ⋯ biểu tượng: nút Đóng ở dưới, bỏ ×', () => Builder(builder: (context) {
        WidgetsBinding.instance.addPostFrameCallback((_) => showAllIcons(context, 0));
        return const Scaffold();
      }));
  _screen('bottom-search', 'Tìm kiếm · ô tìm ở dưới, trên bàn phím',
      () => _FakeKeyboard(child: SearchScreen(items: _items, thumbnail: (_) async => _thumbnails[0]!)),
      act: (t) async {
        t.view.viewInsets = const FakeViewPadding(bottom: 336 * 2);
        t.view.padding = const FakeViewPadding(top: 59 * 2);
        await t.pump();
        await t.enterText(find.byKey(const ValueKey('search-field')), 'thuoc');
        await t.pump();
      });
  _screen('bottom-lock-password', 'Màn khoá · mật khẩu: Mở khoá ở dưới', lock);
  _screen('bottom-backup-password', 'Mật khẩu sao lưu · Lưu ở dưới, bàn phím mở',
      () => const _FakeKeyboard(child: BackupPasswordScreen(libraryDir: '', change: false)),
      act: (t) async {
        t.view.viewInsets = const FakeViewPadding(bottom: 336 * 2);
        t.view.padding = const FakeViewPadding(top: 59 * 2);
        await t.pump();
      });
  _screen('bottom-kit-password', 'Khoá khôi phục · nhập mật khẩu: nút ở dưới', () => const KitPasswordScreen(libraryDir: ''));
  _screen('bottom-delete-vault', 'Xoá két',
      () => const DeleteVaultScreen(libraryDir: '', vault: vault, sizeText: '214 MB · 86 mục'),
      setup: () => DeleteVaultScreen.debugDrive = true);
  _screen('bottom-new-vault-password', 'Tạo két · 1. Mật khẩu: Tiếp ở hàng dưới', () => const NewVaultScreen(libraryDir: '', first: true),
      setup: useWords);

  // 0.3.1: nothing lost quietly, slow work shows, what failed is said.
  Future<void> over(WidgetTester t, Type on, void Function(BuildContext) show) async {
    show(t.element(find.byType(on)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }
  Future<void> never() => Completer<void>().future;
  _screen('take-kept', 'Ghi âm xong nhưng không lưu được vào két (hết chỗ): Thử lại · Bỏ', home, section: 'audio',
      act: (t) => over(t, VaultHomeScreen, (c) => unawaited(retryOrDiscardTake(c, path: '/nowhere/take.m4a', error: VaultError.storage, sentence: '', save: never))));
  _screen('send-progress', 'Thư viện · gửi 12 mục: đang chuẩn bị, đếm từng mục', home, section: 'library',
      act: (t) => over(t, VaultHomeScreen,
          (c) => unawaited(whileWorking(c, '', never, live: ValueNotifier(AppLocalizations.of(c).sendPreparing(3, 12))))));
  _screen('backup-working', 'Cài đặt · bấm Sao lưu ngay: đang tạo bản sao lưu', () => settings(vault),
      act: (t) => over(t, SettingsScreen, (c) => unawaited(whileWorking(c, AppLocalizations.of(c).backupWorking, never))));
  _screen('sync-finishing', 'Đồng bộ · bấm đồng bộ khi lần tự động đang chạy: chờ lần đó xong', () => page('Đồng bộ', SyncScreen(libraryDir: '', onSynced: () {})),
      setup: () {
    SyncScreen.debugLog = syncLog;
    SyncScreen.debugDrive = true;
    SyncScreen.debugAccount = 'ban.do@gmail.com';
  }, act: (t) => over(t, SyncScreen, (c) => unawaited(whileWorking(c, AppLocalizations.of(c).syncFinishing, never))));
  final wordsKey = Uint8List.fromList(List.filled(32, 9));
  _screen('key-backup-off', 'Tắt Giữ 24 từ trong iCloud Keychain: hỏi lại, mời kiểm tra 24 từ trước',
      () => FutureBuilder<void>(
          future: SecretKeyStore.write(wordsKey),
          builder: (_, s) => s.connectionState == ConnectionState.done ? settings(vault) : const SizedBox()),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    KeyBackup.debugSupported = true;
    Prefs.write('key-backup.a1b2', '1'); // this device put a copy there (the fake's fingerprint)
    addTearDown(() => SecretKeyStore.delete(null, true));
  }, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-backup-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const ValueKey('key-backup-row')), matching: find.byType(Switch)));
    await t.pumpAndSettle();
  });
  _screen('key-backup-failed', 'iPhone · bật Giữ 24 từ nhưng iCloud Keychain đang tắt: nói rõ', () => settings(vault),
      setup: () {
    SettingsScreen.debugSyncLog = const [];
    KeyBackup.debugSupported = true;
  }, act: (t) async {
    await t.scrollUntilVisible(find.byKey(const ValueKey('key-backup-row')), 200, scrollable: find.byType(Scrollable).first);
    await t.drag(find.byType(Scrollable).first, const Offset(0, 220));
    await t.pumpAndSettle();
    await over(t, SettingsScreen, (c) {
      final l = AppLocalizations.of(c);
      showToast(c, withCode(l, l.keyBackupFailed, 'key-backup-icloud'), icon: Icons.error_outline_rounded);
    });
  });
  _screen('history-off-confirm', 'Cài đặt → Lịch sử phiên bản · chọn Tắt: hỏi lại trước khi xoá mọi bản cũ', () => page('Lịch sử phiên bản', const HistorySettingsScreen()),
      setup: () => HistorySettingsScreen.debugState = (30, BigInt.from(1 << 30), BigInt.from(186) * BigInt.from(1 << 20)),
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('history-days-0')));
    await t.pumpAndSettle();
  });
  _screen('lock-restore', 'Màn khoá · ⋯ → Khôi phục từ bản sao lưu: chọn nguồn, ngay cạnh két đang có', lock,
      setup: () => RestorePickScreen.debugDrive = true,
      act: (t) async {
    await t.tap(find.byKey(const ValueKey('more-button')));
    for (var i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.tap(find.byKey(const ValueKey('lock-restore')));
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
  });
  Future<void> trashMenu(WidgetTester t, String key) async {
    await t.longPress(find.text('Mật khẩu wifi cũ'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey(key)));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('confirm-delete-go')));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await t.pump(const Duration(milliseconds: 300));
    }
  }
  _screen('trash-restore-failed', 'Đã xoá · khôi phục 1 ghi chú nhưng két không làm được: báo rõ, mục vẫn ở đó', () => const Readable(child: TrashScreen()),
      setup: () => _stuck = {'x5'},
      act: (t) => trashMenu(t, 'menu-restore'));
  _screen('trash-purge-failed', 'Đã xoá · xoá hẳn 1 ghi chú nhưng két không làm được: báo rõ', () => const Readable(child: TrashScreen()),
      setup: () => _stuck = {'x5'},
      act: (t) => trashMenu(t, 'menu-purge'));
  _screen('delete-some-failed', 'Thư viện · xoá 3 ảnh, 1 ảnh không chuyển được: báo cả hai con số', home, section: 'library',
      act: (t) => over(t, VaultHomeScreen, (c) {
            final l = AppLocalizations.of(c);
            showToast(c, trashedText(l, moved: 2, failed: 1), icon: Icons.error_outline_rounded, actionLabel: l.undo, besideAction: true, onAction: () {});
          }));
  _screen('biometric-not-on', 'Vừa tạo két · Face ID bị huỷ hoặc lỗi: két vẫn mở, có lời báo', home, section: 'home',
      act: (t) => over(t, VaultHomeScreen, (c) => showToast(c, AppLocalizations.of(c).biometricNotOn, icon: Icons.info_outline_rounded)));
  _screen('new-vault-cloud-saved', 'Vừa tạo két · bản sao 24 từ đã vào iCloud Keychain: báo một lần', home, section: 'home',
      act: (t) => over(t, VaultHomeScreen, (c) {
            final l = AppLocalizations.of(c);
            showToast(c, l.keyBackupSavedFor('A1B2', '7F3A-9K2Q', 'iCloud Keychain', '${l.settings} → ${l.reopenTitle}'),
                icon: Icons.cloud_done_rounded);
          }));
  _screen('note-failed', 'Ghi chú · không đọc được nội dung: hiện lỗi kèm mã', () => NoteScreen(item: _items.firstWhere((i) => i.name == 'Thuốc của mẹ')),
      setup: () => _contentFails = {'n3'});
  _screen('search-searching', 'Tìm kiếm · gõ “hoaMai” khi ghi chú chưa đọc xong', search,
      setup: () => _contentWaits = true,
      act: (t) => typeSearch(t, 'hoaMai'));
  _screen('originals-only-copy', 'Vừa cất 5 ảnh vào két · két chưa có bản thứ hai ở đâu', () => sheetOver(const DeleteOriginalsSheet(count: 5, photos: true, onlyCopy: true)),
      section: 'library');
  _screen('qr-scan', 'Mã xác minh · quét mã QR bằng camera', () => const QrCameraScreen(),
      setup: () => QrCameraScreen.debugPreview = const ColoredBox(color: Color(0xFF2A2F36), child: Center(child: QrView(text: _qrText, size: 170))));
}

void _leftCamera() {
  debugCamera = true;
  Prefs.write('action-side', 'left');
}

/// A PDF's first page for the renders (tests have no PDF engine): a white sheet with a
/// heading and lines of text.
/// Taps the link whose text is [text] in the rich text on screen.
void _tapLink(WidgetTester t, String text) {
  for (final rich in t.widgetList<RichText>(find.byType(RichText))) {
    TapGestureRecognizer? hit;
    rich.text.visitChildren((span) {
      if (span is TextSpan && span.text == text && span.recognizer is TapGestureRecognizer) {
        hit = span.recognizer as TapGestureRecognizer;
        return false;
      }
      return true;
    });
    if (hit != null) return hit!.onTap!();
  }
  throw StateError('no link "$text"');
}

/// A keyboard's place at the bottom, for the editor shots (a grey board with keys).
class _FakeKeyboard extends StatelessWidget {
  const _FakeKeyboard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final h = MediaQuery.viewInsetsOf(context).bottom;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final key = dark ? const Color(0xFF6B6B6B) : Colors.white;
    return Stack(
      children: [
        child,
        if (h > 0)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: h,
            child: ColoredBox(
              color: dark ? const Color(0xFF2B2B2B) : const Color(0xFFD1D3D9),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 10, 4, 40),
                child: Column(
                  children: [
                    for (final n in [10, 9, 9, 5])
                      Expanded(
                        child: Row(
                          children: [
                            for (var i = 0; i < n; i++)
                              Expanded(
                                flex: n == 5 && i == 2 ? 5 : 1,
                                child: Container(
                                  margin: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(color: key, borderRadius: BorderRadius.circular(6)),
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _FakePdfPage extends StatelessWidget {
  const _FakePdfPage();

  @override
  Widget build(BuildContext context) => AspectRatio(
        aspectRatio: 1 / 1.414,
        child: ColoredBox(
          color: Colors.white,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(34, 40, 34, 30),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Center(
                  child: Text('HỢP ĐỒNG THUÊ NHÀ',
                      style: TextStyle(color: Colors.black, fontSize: 17, fontWeight: FontWeight.w800, letterSpacing: .5)),
                ),
                const SizedBox(height: 6),
                const Center(child: Text('Số: 18/2026/HĐTN', style: TextStyle(color: Colors.black54, fontSize: 11))),
                const SizedBox(height: 22),
                for (final w in const [1.0, .96, .9, .98, .7, 0.0, 1.0, .93, .97, .88, .6, 0.0, 1.0, .95, .91, .99, .8, .5])
                  w == 0
                      ? const SizedBox(height: 14)
                      : FractionallySizedBox(
                          widthFactor: w,
                          child: Container(height: 5, margin: const EdgeInsets.symmetric(vertical: 4), color: const Color(0x22000000)),
                        ),
              ],
            ),
          ),
        ),
      );
}

/// A web page's login in another app (Safari or Chrome), to show where Cozy Safe appears:
/// the system draws that part, so this is a sketch, not the app.
class _FakeSite extends StatelessWidget {
  const _FakeSite({required this.host, required this.android, this.save = false, this.passkey = false});
  final String host;
  final bool android;
  /// With [save]: the system's "make a passkey" sheet (iOS 17+, Android 14+).
  final bool passkey;
  /// Signed in: Android's own "Save to Cozy Safe?" sheet instead of the keyboard.
  final bool save;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final c = CsColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final page = dark ? const Color(0xFF0D1117) : Colors.white;
    final field = dark ? const Color(0xFF161B22) : const Color(0xFFF6F8FA);
    final keyColor = dark ? const Color(0xFF6B6B6B) : Colors.white;
    final board = dark ? const Color(0xFF2B2B2B) : const Color(0xFFD1D3D9);
    Widget input(String label, {bool focused = false}) => Container(
          height: 44,
          margin: const EdgeInsets.only(top: 6, bottom: 14),
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.centerLeft,
          decoration: BoxDecoration(
            color: field,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: focused ? const Color(0xFF2F81F7) : c.border, width: focused ? 2 : 1),
          ),
          child: focused ? Container(width: 2, height: 22, color: const Color(0xFF2F81F7)) : null,
        );
    final keyboard = Container(
      color: board,
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 34),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        // iOS: the QuickType bar holds the suggested login, with the key for Passwords.
        if (!android)
          SizedBox(
            height: 46,
            child: Row(children: [
              const SizedBox(width: 12),
              Icon(Icons.key_rounded, color: ink, size: 22),
              Container(width: 1, height: 24, margin: const EdgeInsets.symmetric(horizontal: 12), color: c.border),
              Expanded(
                child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Text('nguyenvana', style: TextStyle(color: ink, fontSize: 16, fontWeight: FontWeight.w600)),
                  Text('Cozy Safe', style: TextStyle(color: c.muted, fontSize: 12)),
                ]),
              ),
              const SizedBox(width: 48),
            ]),
          )
        else
          const SizedBox(height: 10),
        for (final n in [10, 9, 9, 5])
          SizedBox(
            height: 50,
            child: Row(children: [
              for (var i = 0; i < n; i++)
                Expanded(
                  flex: n == 5 && i == 2 ? 5 : 1,
                  child: Container(
                    margin: const EdgeInsets.all(3),
                    decoration: BoxDecoration(color: keyColor, borderRadius: BorderRadius.circular(6)),
                  ),
                ),
            ]),
          ),
      ]),
    );
    final vi = Localizations.localeOf(context).languageCode == 'vi';
    // Android's save sheet (drawn by the system, in its language).
    final sheet = Material(
      color: dark ? const Color(0xFF2B2B2B) : Colors.white,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 34),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(
              width: 36, height: 36,
              decoration: BoxDecoration(color: const Color(0xFF2F6F5E), borderRadius: BorderRadius.circular(9)),
              child: const Icon(Icons.lock_rounded, color: Colors.white, size: 20),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                  passkey
                      ? (vi ? 'Tạo passkey cho $host?' : 'Create a passkey for $host?')
                      : (vi ? 'Lưu mật khẩu vào Cozy Safe?' : 'Save password to Cozy Safe?'),
                  style: TextStyle(color: ink, fontSize: 20, fontWeight: FontWeight.w500)),
            ),
          ]),
          const SizedBox(height: 12),
          Text(passkey ? (vi ? 'nguyenvana · lưu vào Cozy Safe' : 'nguyenvana · saved in Cozy Safe') : 'nguyenvana · $host',
              style: TextStyle(color: c.muted, fontSize: 14)),
          const SizedBox(height: 20),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(style: TextButton.styleFrom(minimumSize: const Size(64, 40)), onPressed: () {}, child: Text(vi ? 'Không, cảm ơn' : 'No thanks')),
            const SizedBox(width: 8),
            FilledButton(style: FilledButton.styleFrom(minimumSize: const Size(88, 40)), onPressed: () {},
                child: Text(passkey ? (vi ? 'Tiếp tục' : 'Continue') : (vi ? 'Lưu' : 'Save'))),
          ]),
        ]),
      ),
    );
    if (save) {
      return Scaffold(
        backgroundColor: page,
        body: Column(children: [
          SafeArea(
            bottom: false,
            child: Container(
              height: 44,
              margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
              alignment: Alignment.center,
              decoration: BoxDecoration(color: field, borderRadius: BorderRadius.circular(22)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.lock_rounded, size: 14, color: c.muted),
                const SizedBox(width: 6),
                Text(host, style: TextStyle(color: ink, fontSize: 15)),
              ]),
            ),
          ),
          Expanded(
            child: Stack(children: [
              // The site after signing in, faded behind the sheet.
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 0),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(vi ? 'Chào nguyenvana' : 'Welcome, nguyenvana', style: TextStyle(color: ink, fontSize: 22, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 20),
                  for (final w in [1.0, .8, .9, .6, .85])
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: w,
                      child: Container(height: 14, margin: const EdgeInsets.only(bottom: 14), decoration: BoxDecoration(color: field, borderRadius: BorderRadius.circular(7))),
                    ),
                ]),
              ),
              Positioned.fill(child: ColoredBox(color: Colors.black.withValues(alpha: .32))),
              Positioned(left: 0, right: 0, bottom: 0, child: sheet),
            ]),
          ),
        ]),
      );
    }
    return Scaffold(
      backgroundColor: page,
      body: Column(children: [
        SafeArea(
          bottom: false,
          child: Container(
            height: 44,
            margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: field, borderRadius: BorderRadius.circular(22)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.lock_rounded, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Text(host, style: TextStyle(color: ink, fontSize: 15)),
            ]),
          ),
        ),
        Expanded(
          child: Stack(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 32, 24, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Text('Sign in', textAlign: TextAlign.center, style: TextStyle(color: ink, fontSize: 24, fontWeight: FontWeight.w300)),
                const SizedBox(height: 24),
                Text('Username or email', style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w600)),
                input('user', focused: true),
                Text('Password', style: TextStyle(color: ink, fontSize: 14, fontWeight: FontWeight.w600)),
                input('password'),
              ]),
            ),
            // Android: the Autofill service's suggestion drops down under the field.
            if (android)
              Positioned(
                left: 24,
                right: 24,
                top: 32 + 29 + 24 + 20 + 6 + 44 + 4,
                child: Material(
                  elevation: 6,
                  color: dark ? const Color(0xFF2B2B2B) : Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(children: [
                      Icon(Icons.lock_rounded, color: ink, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Cozy Safe', style: TextStyle(color: ink, fontSize: 16, fontWeight: FontWeight.w600)),
                          Text(AppLocalizations.of(context).autofillPickTitle(host), style: TextStyle(color: c.muted, fontSize: 13)),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        ),
        keyboard,
      ]),
    );
  }
}
