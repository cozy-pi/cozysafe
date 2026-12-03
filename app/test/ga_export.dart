import 'dart:convert';

/// A Google Authenticator "Transfer accounts" link, encoded as that app does (protobuf,
/// standard base 64, percent-encoded), for tests and mockups.
String gaExport(
  List<({List<int> secret, String name, String issuer, int algo, int digits, int type})> accounts, {
  int size = 1,
  int index = 0,
  int id = 7,
}) {
  List<int> varint(int v) {
    final out = <int>[];
    while (v >= 0x80) {
      out.add((v & 0x7f) | 0x80);
      v >>= 7;
    }
    return out..add(v);
  }

  List<int> bytes(int field, List<int> b) => [...varint(field << 3 | 2), ...varint(b.length), ...b];
  List<int> number(int field, int v) => [...varint(field << 3), ...varint(v)];
  final payload = <int>[
    for (final a in accounts)
      ...bytes(1, [
        ...bytes(1, a.secret),
        ...bytes(2, utf8.encode(a.name)),
        if (a.issuer.isNotEmpty) ...bytes(3, utf8.encode(a.issuer)),
        ...number(4, a.algo),
        ...number(5, a.digits),
        ...number(6, a.type),
      ]),
    ...number(2, 1),
    ...number(3, size),
    ...number(4, index),
    ...number(5, id),
  ];
  return 'otpauth-migration://offline?data=${Uri.encodeQueryComponent(base64.encode(payload))}';
}
