import 'package:cozysafe/autofill.dart';
import 'package:flutter_test/flutter_test.dart';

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
}
