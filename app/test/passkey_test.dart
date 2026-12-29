import 'package:cozysafe/autofill.dart';
import 'package:cozysafe/entries/entry.dart';
import 'package:cozysafe/item_kind.dart';
import 'package:cozysafe/passkey_flow.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:flutter_test/flutter_test.dart';

ItemInfo _login(String id, String account, List<String> hosts, {List<PasskeyInfo> keys = const [], int? deleted, bool otp = false}) => ItemInfo(
      id: id,
      kind: ItemKind.login,
      name: id,
      mime: 'text/plain',
      createdMs: 0,
      sizeBytes: BigInt.zero,
      deletedMs: deleted,
      tagIds: const [],
      isFavorite: false,
      modifiedMs: 0,
      account: account,
      hosts: hosts,
      passkeys: keys, hasOtp: otp,
    );

PasskeyInfo _key(String rp, String id, {String user = 'me'}) => PasskeyInfo(rp: rp, id: id, user: user, handle: 'aGFuZGxl');

void main() {
  test('a new passkey goes with the login of the same site and account', () {
    final items = [
      _login('a', 'Me@x.com', ['github.com']),
      _login('b', 'other', ['github.com']),
      _login('c', 'me@x.com', ['gitlab.com']),
    ];
    expect(passkeyHome(items, 'github.com', 'me@x.com')?.id, 'a');
    expect(passkeyHome(items, 'shopee.vn', 'me@x.com'), isNull);
    expect(passkeyHome(items, 'github.com', ''), isNull);
  });

  test('signing in offers the passkeys of the site, only the ones it accepts', () {
    final items = [
      _login('a', 'me', ['github.com'], keys: [_key('github.com', 'k1'), _key('gitlab.com', 'k2')]),
      _login('b', 'you', [], keys: [_key('github.com', 'k3')]),
      _login('c', 'gone', [], keys: [_key('github.com', 'k4')], deleted: 1),
    ];
    expect([for (final (_, k) in passkeysFor(items, 'github.com', const [])) k.id], ['k1', 'k3']);
    expect([for (final (i, _) in passkeysFor(items, 'github.com', const ['k3'])) i.id], ['b']);
    expect(passkeysFor(items, 'example.com', const []), isEmpty);
  });

  test('a login made for a passkey is named after its site', () {
    expect(passkeyName('github.com'), 'Github');
    expect(passkeyName('www.shopee.vn'), 'Shopee');
    expect(passkeyName('localhost'), 'Localhost');
  });

  test('keyboard suggestions carry passkeys without their keys', () {
    final rows = hintRows([_login('a', 'me', ['github.com'], keys: [_key('github.com', 'k1', user: 'octo')])]);
    expect(rows, [
      {'id': 'a', 'host': 'github.com', 'user': 'me'},
      {'kind': 'passkey', 'id': 'a', 'host': 'github.com', 'user': 'octo', 'cred': 'k1', 'handle': 'aGFuZGxl'},
    ]);
    expect(rows.any((r) => r.containsKey('key')), isFalse);
    // A login with a one-time code: one code suggestion per site, labelled with its name.
    expect(hintRows([_login('b', 'me', ['bank.vn'], otp: true)]).last, {'kind': 'code', 'id': 'b', 'host': 'bank.vn', 'user': 'b'});
  });

  test('a login lists its passkeys, never their keys', () {
    final e = Entry.decode(ItemKind.login,
        '{"v":1,"passkeys":[{"id":"k1","rp":"github.com","user":"me","handle":"h","key":"SECRET","created":5},{"id":"x"}]}');
    expect(e.passkeys.length, 1);
    expect((e.passkeys.single.rp, e.passkeys.single.user, e.passkeys.single.createdMs), ('github.com', 'me', 5));
    // Edited elsewhere in the page, the key stays as it was.
    e.password = 'new';
    expect(e.encode(), contains('"key":"SECRET"'));
  });
}
