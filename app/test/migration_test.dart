import 'dart:convert';

import 'package:cozysafe/entries/migration.dart';
import 'package:cozysafe/entries/qr.dart';
import 'package:flutter_test/flutter_test.dart';

import 'ga_export.dart';

void main() {
  test("Google Authenticator's export: each TOTP account, its batch; HOTP and bad ones counted", () {
    final link = gaExport([
      (secret: [...'Hello!'.codeUnits, 0xde, 0xad, 0xbe, 0xef], name: 'alice@example.com', issuer: 'Example', algo: 1, digits: 1, type: 2),
      (secret: List.filled(20, 7), name: 'GitHub:na', issuer: '', algo: 2, digits: 2, type: 2),
      (secret: List.filled(10, 1), name: 'counter', issuer: 'Old', algo: 1, digits: 1, type: 1),
      (secret: [1, 2], name: 'short', issuer: 'Bad', algo: 1, digits: 1, type: 2),
    ], size: 3, index: 1, id: 42);
    final m = Migration.parse(link)!;
    expect(m.codes, hasLength(2));
    expect(m.skipped, 2, reason: 'HOTP, and a key under 80 bits');
    expect((m.batchIndex, m.batchSize, m.batchId), (1, 3, 42));
    expect(m.codes[0].issuer, 'Example');
    expect(m.codes[0].account, 'alice@example.com');
    expect(m.codes[0].secret, 'JBSWY3DPEHPK3PXP');
    expect((m.codes[0].algo, m.codes[0].digits, m.codes[0].period), ('SHA1', 6, 30));
    expect(m.codes[1].issuer, 'GitHub', reason: 'from "Issuer:account" when the issuer is empty');
    expect(m.codes[1].account, 'na');
    expect((m.codes[1].algo, m.codes[1].digits), ('SHA256', 8));
  });

  test('the link as Google Authenticator writes it: percent-encoded standard base 64', () {
    final link = gaExport([
      (secret: List.filled(10, 0xfb), name: 'x', issuer: 'Y', algo: 0, digits: 0, type: 0),
    ]);
    expect(link, contains('%'), reason: 'the test covers the encoded form');
    expect(Migration.parse(link)!.codes.single.secret, '7P57X6737P57X673');
  });

  test('anything else is not an export; never throws', () {
    for (final t in [
      'otpauth-migration://offline',
      'otpauth-migration://offline?data=',
      'otpauth-migration://offline?data=%%%',
      'otpauth-migration://offline?data=${base64.encode([0x0a, 0x50, 0x01])}',
      'otpauth://totp/A?secret=JBSWY3DPEHPK3PXP',
      'https://example.com',
    ]) {
      expect(Migration.parse(t), isNull, reason: t);
    }
    expect(QrCode.read('otpauth-migration://offline?data=%%%'), isA<QrNotTotp>());
    expect(QrCode.read(gaExport([(secret: List.filled(10, 1), name: 'a', issuer: 'B', algo: 1, digits: 1, type: 2)])),
        isA<QrMigration>());
  });
}
