import 'dart:convert';
import 'dart:typed_data';

import 'totp.dart';

/// What one "Transfer accounts" QR code from Google Authenticator holds: an
/// `otpauth-migration://offline?data=…` link whose data is a protobuf message (base 64):
///
///     MigrationPayload { repeated OtpParameters otp_parameters = 1; int32 version = 2;
///                        int32 batch_size = 3; int32 batch_index = 4; int32 batch_id = 5; }
///     OtpParameters    { bytes secret = 1; string name = 2; string issuer = 3;
///                        Algorithm algorithm = 4; DigitCount digits = 5; OtpType type = 6;
///                        int64 counter = 7; }
///
/// Decoded here, in memory, with nothing kept but the codes; only time-based codes (TOTP)
/// are taken, as for a single setup code (HOTP is counted in [skipped]). Many accounts
/// come as several QR codes: [batchIndex] of [batchSize], the same [batchId] on each.
class Migration {
  const Migration({required this.codes, this.skipped = 0, this.batchIndex = 0, this.batchSize = 1, this.batchId = 0});

  final List<Totp> codes;
  /// Accounts that could not be taken (counter-based, an unknown algorithm, a bad key).
  final int skipped;
  final int batchIndex;
  final int batchSize;
  final int batchId;

  static bool isLink(String text) => text.trim().toLowerCase().startsWith('otpauth-migration://');

  /// Null when [text] is not such a link or its data cannot be read. Never throws.
  static Migration? parse(String text) {
    try {
      final t = text.trim();
      if (!isLink(t)) return null;
      final uri = Uri.parse(t);
      var data = uri.queryParameters['data'];
      if (data == null || data.isEmpty) return null;
      // Base 64, standard or URL-safe, with or without padding.
      data = data.replaceAll(' ', '+').replaceAll('-', '+').replaceAll('_', '/');
      data = data.padRight((data.length + 3) ~/ 4 * 4, '=');
      return _payload(base64.decode(data));
    } catch (_) {
      return null;
    }
  }

  static Migration? _payload(Uint8List bytes) {
    final codes = <Totp>[];
    var skipped = 0, batchSize = 1, batchIndex = 0, batchId = 0, any = false;
    for (final (field, value) in _fields(bytes)) {
      switch (field) {
        case 1 when value is Uint8List:
          any = true;
          final totp = _otp(value);
          totp == null ? skipped++ : codes.add(totp);
        case 3 when value is int:
          batchSize = value;
        case 4 when value is int:
          batchIndex = value;
        case 5 when value is int:
          batchId = value;
      }
    }
    if (!any) return null;
    if (batchSize < 1) batchSize = 1;
    if (batchIndex < 0 || batchIndex >= batchSize) batchIndex = 0;
    return Migration(codes: codes, skipped: skipped, batchIndex: batchIndex, batchSize: batchSize, batchId: batchId);
  }

  static Totp? _otp(Uint8List bytes) {
    Uint8List? secret;
    var name = '', issuer = '';
    var algo = 1, digits = 1, type = 2;
    for (final (field, value) in _fields(bytes)) {
      switch (field) {
        case 1 when value is Uint8List:
          secret = value;
        case 2 when value is Uint8List:
          name = utf8.decode(value, allowMalformed: true).trim();
        case 3 when value is Uint8List:
          issuer = utf8.decode(value, allowMalformed: true).trim();
        case 4 when value is int:
          algo = value;
        case 5 when value is int:
          digits = value;
        case 6 when value is int:
          type = value;
      }
    }
    // 0 is "unspecified": Google Authenticator's own default (SHA1, 6 digits, TOTP).
    if (type != 0 && type != 2) return null;
    final algoName = switch (algo) { 0 || 1 => 'SHA1', 2 => 'SHA256', 3 => 'SHA512', _ => null };
    final digitCount = switch (digits) { 0 || 1 => 6, 2 => 8, _ => null };
    if (secret == null || algoName == null || digitCount == null) return null;
    final key = Totp.normalize(_base32(secret));
    if (key == null) return null;
    // The name is "Issuer:account" or the account alone, as in an otpauth link's label.
    var account = name;
    final colon = name.indexOf(':');
    if (colon >= 0) {
      if (issuer.isEmpty) issuer = name.substring(0, colon).trim();
      account = name.substring(colon + 1).trim();
    }
    return Totp(secret: key, algo: algoName, digits: digitCount, issuer: issuer, account: account);
  }

  static String _base32(Uint8List bytes) {
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    final out = StringBuffer();
    var buffer = 0, bits = 0;
    for (final b in bytes) {
      buffer = (buffer << 8) | b;
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        out.write(alphabet[(buffer >> bits) & 31]);
      }
      buffer &= (1 << bits) - 1;
    }
    if (bits > 0) out.write(alphabet[(buffer << (5 - bits)) & 31]);
    return out.toString();
  }

  /// A protobuf message's fields, in order: varints as int, length-delimited as bytes;
  /// fixed-width fields are skipped. Throws on a message cut short.
  static Iterable<(int, Object)> _fields(Uint8List b) sync* {
    var i = 0;
    int varint() {
      var result = 0, shift = 0;
      while (true) {
        if (i >= b.length || shift > 63) throw const FormatException('varint');
        final byte = b[i++];
        result |= (byte & 0x7f) << shift;
        if (byte < 0x80) return result;
        shift += 7;
      }
    }

    while (i < b.length) {
      final tag = varint();
      final field = tag >> 3;
      switch (tag & 7) {
        case 0:
          yield (field, varint());
        case 1:
          i += 8;
        case 2:
          final len = varint();
          if (len < 0 || i + len > b.length) throw const FormatException('length');
          yield (field, Uint8List.sublistView(b, i, i + len));
          i += len;
        case 5:
          i += 4;
        default:
          throw const FormatException('wire type');
      }
      if (i > b.length) throw const FormatException('cut short');
    }
  }
}
