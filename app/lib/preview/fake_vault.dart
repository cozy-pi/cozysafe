// A pretend vault for trying the interface in a browser (lib/preview_main.dart):
// realistic sample content, no encryption, nothing saved. Not used by the app itself.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show PlatformInt64;

import '../platform.dart';
import '../src/rust/api/vault.dart';
import '../src/rust/frb_generated.dart';
import '../item_kind.dart';

const previewPin = '1234';
const _day = 86400000;

class FakeVault implements RustLibApi {
  FakeVault(this.photos) {
    final now = DateTime.now().millisecondsSinceEpoch;
    ItemInfo it(String id, String kind, String name, int sizeBytes,
            {int ago = 0, int? duration, List<String> tags = const [], String mime = ''}) =>
        ItemInfo(
          id: id,
          kind: kind,
          name: name,
          mime: mime.isNotEmpty
              ? mime
              : kind == ItemKind.photo
                  ? 'image/jpeg'
                  : kind == ItemKind.video
                      ? 'video/quicktime'
                      : name.endsWith('.pdf')
                          ? 'application/pdf'
                          : 'application/octet-stream',
          createdMs: i64(now - ago),
          sizeBytes: BigInt.from(sizeBytes),
          deletedMs: null,
          durationMs: duration == null ? null : i64(duration),
          tagIds: tags,
          isFavorite: false,
          modifiedMs: i64(now - ago), account: '', hosts: const [], passkeys: const [], hasOtp: false,
        );
    _items.addAll([
      it('t1', ItemKind.tag, 'Giấy tờ tùy thân', 0),
      it('t2', ItemKind.tag, 'Hộ chiếu', 0),
      it('t3', ItemKind.tag, 'Du lịch', 0),
      it('t4', ItemKind.tag, 'Gia đình', 0),
      it('t5', ItemKind.tag, 'Sức khoẻ', 0),
      it('t6', ItemKind.tag, 'Nhà cửa', 0),
      it('t7', ItemKind.tag, 'Mật khẩu', 0),
      it('t8', ItemKind.tag, 'Công việc', 0),
      for (var i = 0; i < 5; i++)
        it('p$i', ItemKind.photo, 'IMG_${4810 + i}.HEIC', 2400000, ago: i * 600000,
            tags: i == 2 ? ['t1', 't2'] : (i < 2 ? ['t4'] : [])),
      it('v1', ItemKind.video, 'Sinh nhật bé Na.MOV', 38400000, ago: 3600000, duration: 42000, tags: ['t4']),
      for (var i = 5; i < 9; i++) it('p$i', ItemKind.photo, 'IMG_${4790 + i}.HEIC', 2100000, ago: _day + i * 300000),
      it('v2', ItemKind.video, 'Đi biển Quy Nhơn.MOV', 126000000, ago: _day * 2, duration: 197000, tags: ['t3', 't4']),
      for (var i = 9; i < 16; i++)
        it('p$i', ItemKind.photo, 'IMG_${4700 + i}.HEIC', 1900000, ago: _day * (20 + i), tags: i < 13 ? ['t3'] : []),
      it('a1', ItemKind.audio, 'Cuộc họp với luật sư.m4a', 6100000, ago: 7200000, duration: 768000, mime: 'audio/mp4', tags: ['t8']),
      it('a2', ItemKind.audio, 'Bác sĩ dặn về thuốc của mẹ.m4a', 1500000, ago: _day, duration: 185000, mime: 'audio/mp4', tags: ['t5']),
      it('a3', ItemKind.audio, 'Thoả thuận đặt cọc nhà.m4a', 11600000, ago: _day * 8, duration: 1450000, mime: 'audio/mp4', tags: ['t6']),
      it('n1', ItemKind.note, 'Wifi nhà bà ngoại', 120, tags: ['t7']),
      it('n2', ItemKind.note, 'Tài khoản ngân hàng', 640, ago: _day),
      it('n3', ItemKind.note, 'Thuốc của mẹ', 420, ago: _day * 3, tags: ['t5']),
      it('n4', ItemKind.note, 'Hộ chiếu và visa', 260, ago: _day * 9, tags: ['t1', 't2', 't3']),
      it('n5', ItemKind.note, 'Mật khẩu router và camera an ninh', 300, ago: _day * 15, tags: ['t7', 't6']),
      it('n6', ItemKind.note, 'Danh sách quà Tết', 90, ago: _day * 30, tags: ['t4']),
      it('g1', ItemKind.file, 'Ho-chieu-scan.pdf', 2300000, ago: _day * 220, tags: ['t1', 't2']),
      it('g2', ItemKind.file, 'Giay-khai-sinh-Na.pdf', 640000, ago: _day * 290, tags: ['t1', 't4']),
      it('g3', ItemKind.file, 'So-do-nha-scan.pdf', 4870000, ago: _day * 2, tags: ['t6']),
      it('f1', ItemKind.file, 'Hop-dong-thue-nha-2026.pdf', 1240000, tags: ['t6']),
      it('f3', ItemKind.file, 'Chi tieu gia dinh 2026.xlsx', 86000, ago: _day * 4, tags: ['t4']),
      it('f4', ItemKind.file, 'Ket qua xet nghiem mau thang 9 - Benh vien Bach Mai.pdf', 732000, ago: _day * 11, tags: ['t5']),
      it('f5', ItemKind.file, 'Di-chuc-nhap.docx', 42000, ago: _day * 20),
      it('f7', ItemKind.file, 'Ho-so-xin-viec.zip', 15600000, ago: _day * 50, tags: ['t8']),
    ]);
  }

  final List<Uint8List> photos;
  final List<ItemInfo> _items = [];
  var _vault = const VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'preview', name: '', icon: 'home', color: 'green', hasPassword: false, topSecret: false);
  bool _open = false;
  int _next = 100;

  final Map<String, String> _text = {
    'n1': 'Wifi nhà bà ngoại\nTên mạng: TP-Link_5G_BaNgoai\nMật khẩu: hoaMai2024@',
    'n2': 'Tài khoản ngân hàng\nVietcombank 0011 0023 4567 — Nguyễn Văn A, chi nhánh Hoàn Kiếm.\nTechcombank 1903 2211 4455 66 — tài khoản phụ, chỉ nhận lương.',
    'n3': 'Thuốc của mẹ\nSáng: Amlodipine 5mg sau ăn.\nTối: Metformin 500mg sau ăn.\nTái khám ngày 3/11.',
    'n4': 'Hộ chiếu và visa\nHộ chiếu C1234567, hết hạn 12/3/2031.\nVisa Nhật Bản nhiều lần, hết hạn 5/2027.',
    'n5': 'Mật khẩu router và camera an ninh\nRouter: admin / Zx9!kq2Lm\nCamera cổng: app EZVIZ, mã thiết bị F7K2Q9',
    'n6': 'Danh sách quà Tết\nÔng bà nội: chè Thái, bánh. Bố mẹ vợ: rượu vang, hoa quả.',
  };

  /// Secure items' documents by id, with their revision.
  final Map<String, (String, int)> _docs = {};

  ItemInfo _entryInfo(String id, String kind, String name, PlatformInt64 created) {
    final d = jsonDecode(_docs[id]?.$1 ?? '{}') as Map<String, Object?>;
    final urls = d['urls'] is List ? [for (final u in d['urls'] as List) if (u is String) u] : const <String>[];
    return ItemInfo(
      id: id, kind: kind, name: name, mime: 'application/vnd.cozysafe.$kind+json',
      createdMs: created, sizeBytes: BigInt.from(_docs[id]?.$1.length ?? 0),
      deletedMs: null, durationMs: null, tagIds: const [], isFavorite: false, modifiedMs: created,
      account: '${d[kind == ItemKind.login ? 'username' : 'account'] ?? ''}',
      hosts: [for (final u in urls) Uri.tryParse(u.contains('://') ? u : 'https://$u')?.host ?? u], passkeys: const [], hasOtp: false,
    );
  }

  ItemInfo _copy(ItemInfo i,
          {String? name, List<String>? tagIds, PlatformInt64? deleted, bool restore = false, bool? favorite}) =>
      ItemInfo(
        id: i.id,
        kind: i.kind,
        name: name ?? i.name,
        mime: i.mime,
        createdMs: i.createdMs,
        sizeBytes: i.sizeBytes,
        deletedMs: restore ? null : (deleted ?? i.deletedMs),
        durationMs: i.durationMs,
        tagIds: tagIds ?? i.tagIds,
        isFavorite: favorite ?? i.isFavorite,
        modifiedMs: i.modifiedMs,
        account: i.account,
        hosts: i.hosts, passkeys: const [], hasOtp: false,
      );

  void _replace(String id, ItemInfo Function(ItemInfo) f) {
    final at = _items.indexWhere((x) => x.id == id);
    if (at >= 0) _items[at] = f(_items[at]);
  }

  List<ItemInfo> _live() => [
        for (final i in _items)
          if (i.deletedMs == null) i
      ]..sort((a, b) => b.createdMs.toInt().compareTo(a.createdMs.toInt()));

  Future<T> _f<T>(T v) => Future<T>.value(v);

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final call = invocation;
    final m = call.memberName.toString().split('"')[1].replaceFirst('crateApiVault', '');
    T a<T>(String n) => call.namedArguments[Symbol(n)] as T;
    switch (m) {
      case 'HasVaults':
        return true;
      case 'PinLengths':
        return Uint32List.fromList([previewPin.length]);
      case 'PinLength':
        return previewPin.length;
      case 'AnyPassword':
      case 'HasBiometricUnlock':
      case 'BiometricEnabled':
        return false;
      case 'PinEnabled':
        return true;
      case 'MinPasswordScore':
        return 3;
      case 'PasswordProblem':
        final pw = a<String>('password');
        return pw.length < 12 ? PasswordProblem.tooShort : PasswordProblem.none;
      case 'PasswordScore':
        // As cs_core::passwords::strength: under 8 none, refused 1, accepted 3, 16+ 4.
        final n = a<String>('password').length;
        return n < 8 ? 0 : n < 12 ? 1 : n < 16 ? 3 : 4;
      case 'SuggestPassphrase':
        return 'mây-tháng-mười-rơi-phố-cổ';
      case 'SetSecretKey':
        return true;
      case 'UnlockWithPin':
        _open = a<String>('pin') == previewPin;
        return _f<VaultInfo?>(_open ? _vault : null);
      case 'Unlock':
      case 'UnlockWithBiometric':
        return _f<VaultInfo?>(null);
      case 'Lock':
        _open = false;
        return null;
      case 'ListItems':
        return _f(_live());
      case 'ListTrash':
        return _f([
          for (final i in _items)
            if (i.deletedMs != null) i
        ]);
      case 'PurgeExpired':
        return _f(0);
      case 'ItemThumbnail':
        final id = a<String>('id');
        final media = _items.where((x) => x.kind == ItemKind.photo || x.kind == ItemKind.video).toList();
        final at = media.indexWhere((x) => x.id == id);
        return _f(at < 0 || photos.isEmpty ? Uint8List(0) : photos[at % photos.length]);
      case 'ItemContent':
        final id = a<String>('id');
        final item = _items.where((x) => x.id == id).firstOrNull;
        if (item?.kind == ItemKind.photo) return _f(photos.isEmpty ? Uint8List(0) : photos[_items.indexOf(item!) % photos.length]);
        return _f(Uint8List.fromList(utf8.encode(_text[id] ?? '')));
      case 'AddNote':
        final id = 'n${_next++}';
        final text = a<String>('text');
        _text[id] = text;
        final item = ItemInfo(
          id: id, kind: ItemKind.note, name: a<String>('title'), mime: 'text/plain',
          createdMs: a<PlatformInt64>('createdMs'), sizeBytes: BigInt.from(text.length),
          deletedMs: null, durationMs: null, tagIds: const [],
          isFavorite: false, modifiedMs: a<PlatformInt64>('createdMs'), account: '', hosts: const [], passkeys: const [], hasOtp: false,
        );
        _items.add(item);
        return _f(item);
      // Secure items (ADR 0009): the document as JSON with a revision, the summary
      // (account, hosts) from it, as the core keeps them.
      case 'AddEntry':
        final id = 'e${_next++}';
        _docs[id] = (a<String>('json'), 1);
        final item = _entryInfo(id, a<String>('kind'), a<String>('name'), a<PlatformInt64>('createdMs'));
        _items.add(item);
        return _f(item);
      case 'UpdateEntry':
        final id = a<String>('id');
        final had = _docs[id];
        if (had == null || a<String>('rev') != '${had.$2}') throw VaultError.changed;
        _docs[id] = (a<String>('json'), had.$2 + 1);
        final old = _items.firstWhere((x) => x.id == id);
        _items[_items.indexOf(old)] = _entryInfo(id, old.kind, a<String>('name'), old.createdMs);
        return _f(_items.firstWhere((x) => x.id == id));
      case 'EntryJson':
        final d = _docs[a<String>('id')] ?? ('{"v":1}', 0);
        return _f(EntryDoc(json: d.$1, rev: '${d.$2}'));
      case 'UpdateNote':
        final id = a<String>('id');
        _text[id] = a<String>('text');
        _replace(id, (i) => _copy(i, name: a<String>('title')));
        return _f(_items.firstWhere((x) => x.id == id));
      case 'TrashItem':
        _replace(a<String>('id'), (i) => _copy(i, deleted: a<PlatformInt64>('nowMs')));
        return _f<void>(null);
      case 'RestoreItem':
        _replace(a<String>('id'), (i) => _copy(i, restore: true));
        return _f<void>(null);
      case 'DeleteItem':
        _items.removeWhere((x) => x.id == a<String>('id'));
        return _f<void>(null);
      case 'CreateTag':
        final t = ItemInfo(
          id: 't${_next++}', kind: ItemKind.tag, name: a<String>('name'), mime: '',
          createdMs: a<PlatformInt64>('createdMs'), sizeBytes: BigInt.zero, deletedMs: null, durationMs: null,
          tagIds: const [], isFavorite: false, modifiedMs: a<PlatformInt64>('createdMs'), account: '', hosts: const [], passkeys: const [], hasOtp: false,
        );
        _items.add(t);
        return _f(t);
      case 'RenameTag':
        _replace(a<String>('tagId'), (i) => _copy(i, name: a<String>('name')));
        return _f(_items.firstWhere((x) => x.id == a<String>('tagId')));
      case 'SetTag':
        final tagId = a<String>('tagId');
        final tagged = a<bool>('tagged');
        for (final id in a<List<String>>('itemIds')) {
          _replace(id, (i) => _copy(i, tagIds: [...i.tagIds.where((t) => t != tagId), if (tagged) tagId]));
        }
        return _f<void>(null);
      case 'DeleteTag':
        final tagId = a<String>('tagId');
        for (final i in [..._items]) {
          if (i.tagIds.contains(tagId)) _replace(i.id, (x) => _copy(x, tagIds: [...x.tagIds.where((t) => t != tagId)]));
        }
        _items.removeWhere((x) => x.id == tagId);
        return _f<void>(null);
      case 'SetIdentity':
        _vault = VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: _vault.id, name: '', icon: a<String>('icon'), color: a<String>('color'), hasPassword: _vault.hasPassword, topSecret: _vault.topSecret);
        return _f(_vault);
      case 'SecretKeyText':
        return 'bounce announce episode wreck engine define poet hand figure slide beef confirm frown notice actor mom surround nurse feature ski gadget volume cousin cancel';
      case 'SecretKeyFits':
        return true;
      case 'NewSecretKey':
        return Uint8List(16);
      case 'CreateVaultWithPin':
        _vault = VaultInfo(code: '7F3A-9K2Q', libraryDir: '', id: 'preview2', name: '', icon: a<String>('icon'), color: a<String>('color'), hasPassword: false, topSecret: false);
        return _f(_vault);
      case 'RenameItem':
        _replace(a<String>('id'), (i) => _copy(i, name: a<String>('name')));
        return _f(_items.firstWhere((x) => x.id == a<String>('id')));
      case 'SetItemFavorite':
        _replace(a<String>('id'), (i) => _copy(i, favorite: a<bool>('isFavorite')));
        return _f<void>(null);
      case 'SetDebugLog':
        return _f<void>(null);
      case 'TakeDebugLog':
        return _f<List<String>>(const []);
      case 'EnablePin':
      case 'SetItemDuration':
        return _f<void>(null);
      default:
        return Future<Never>.error(VaultError.storage);
    }
  }
}
