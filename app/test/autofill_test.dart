import 'package:cozysafe/autofill.dart';
import 'package:cozysafe/autofill_main.dart';
import 'package:cozysafe/item_kind.dart';
import 'package:cozysafe/src/rust/api/vault.dart';
import 'package:flutter_test/flutter_test.dart';

ItemInfo _login(String id, String account, List<String> hosts, {int? deleted, String kind = ItemKind.login}) => ItemInfo(
      id: id,
      kind: kind,
      name: id,
      mime: 'text/plain',
      createdMs: 0,
      sizeBytes: BigInt.zero,
      deletedMs: deleted,
      tagIds: const [],
      isFavorite: false,
      modifiedMs: 0,
      account: account,
      hosts: hosts, passkeys: const [], hasOtp: false,
    );

void main() {
  test('a login belongs to its site, its subdomains and its parent', () {
    expect(hostMatches('github.com', ['github.com']), isTrue);
    expect(hostMatches('gist.github.com', ['github.com']), isTrue);
    expect(hostMatches('google.com', ['accounts.google.com']), isTrue);
    expect(hostMatches('GitHub.com', ['github.COM']), isTrue);
  });

  test('a look-alike site gets nothing', () {
    expect(hostMatches('github.com.evil.io', ['github.com']), isFalse);
    expect(hostMatches('evilgithub.com', ['github.com']), isFalse);
    expect(hostMatches('github.co', ['github.com']), isFalse);
    expect(hostMatches('com', ['github.com']), isFalse);
    expect(hostMatches('github.com', ['']), isFalse);
  });

  test('keyboard suggestions: one per site of each live login, never a password', () {
    final rows = hintRows([
      _login('a', 'me@x.com', ['github.com', 'gist.github.com']),
      _login('b', 'old', ['old.com'], deleted: 1),
      _login('c', 'note', ['n.com'], kind: ItemKind.note),
      _login('d', '', ['', 'site.com']),
    ]);
    expect(rows, [
      {'id': 'a', 'host': 'github.com', 'user': 'me@x.com'},
      {'id': 'a', 'host': 'gist.github.com', 'user': 'me@x.com'},
      {'id': 'd', 'host': 'site.com', 'user': ''},
    ]);
  });

  group('saving a login from elsewhere', () {
    final logins = [
      _login('gone', 'kien@example.com', ['github.com'], deleted: 1),
      _login('gh', 'Kien@Example.com ', ['github.com']),
      _login('app', 'kien', ['com.example.bank']),
      _login('code', 'kien@example.com', ['github.com'], kind: ItemKind.otp),
    ];

    test('finds the same account on the same site, case and spaces aside', () {
      expect(existingLogin(logins, 'github.com', 'kien@example.com')?.id, 'gh');
      expect(existingLogin(logins, 'gist.github.com', ' KIEN@example.com')?.id, 'gh');
      expect(existingLogin(logins, 'com.example.bank', 'kien')?.id, 'app');
    });

    test('another account, another site, a deleted login or no account: a new login', () {
      expect(existingLogin(logins, 'github.com', 'other@example.com'), isNull);
      expect(existingLogin(logins, 'github.com.evil.io', 'kien@example.com'), isNull);
      expect(existingLogin(logins.sublist(0, 1), 'github.com', 'kien@example.com'), isNull);
      expect(existingLogin(logins, 'github.com', '  '), isNull);
    });

    test('keeps the site as a web address, an app as Android names it', () {
      expect(savedUrl('github.com', web: true), 'https://github.com');
      expect(savedUrl('com.example.bank', web: false), 'androidapp://com.example.bank');
    });
  });
}
