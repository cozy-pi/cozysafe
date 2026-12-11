import 'totp.dart';

/// One login read from another password manager's CSV export.
class ImportedLogin {
  ImportedLogin({required this.name, this.username = '', this.password = '', this.urls = const [], this.notes = '', this.totp});
  final String name;
  final String username;
  final String password;
  final List<String> urls;
  final String notes;
  final Totp? totp;
}

/// What a CSV file gave: the logins, and how many rows were not logins (cards, notes,
/// identities) or held nothing to keep.
class CsvImport {
  const CsvImport(this.logins, this.skipped);
  final List<ImportedLogin> logins;
  final int skipped;
}

/// The rows of a CSV text (RFC 4180): fields split by commas, a field that starts with a
/// quote may hold commas, quotes ("") and line breaks. A byte order mark at the start is
/// dropped. Null when a quoted field never ends: the rest of the file would fall into one
/// field, a later row's password into a name shown on screen.
List<List<String>>? parseCsv(String text) {
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var quoted = false;
  var atStart = true;
  var i = 0;
  void endField() {
    row.add(field.toString());
    field.clear();
    atStart = true;
  }

  void endRow() {
    endField();
    // A blank line is not a row.
    if (!(row.length == 1 && row.single.isEmpty)) rows.add(row);
    row = <String>[];
  }

  while (i < text.length) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i += 2;
          continue;
        }
        quoted = false;
      } else {
        field.write(ch);
      }
      i++;
      continue;
    }
    switch (ch) {
      case '"' when atStart:
        quoted = true;
        atStart = false;
      case ',':
        endField();
      case '\r':
        if (i + 1 < text.length && text[i + 1] == '\n') i++;
        endRow();
      case '\n':
        endRow();
      default:
        field.write(ch);
        atStart = false;
    }
    i++;
  }
  if (quoted) return null;
  if (field.isNotEmpty || row.isNotEmpty) endRow();
  return rows;
}

/// The column names each export uses for a field (lower case). Chrome, Edge and Brave
/// (name, url, username, password, note), Bitwarden (login_uri, login_username,
/// login_password, login_totp), 1Password (Title, Url, Username, Password, OTPAuth),
/// Apple Passwords and Safari (Title, URL, Username, Password, Notes, OTPAuth), Firefox
/// (url, username, password), Proton Pass (name, url, email, username, password, note,
/// totp), KeePassXC (Title, Username, Password, URL, Notes, TOTP), Dashlane and LastPass.
const _names = {
  'name': ['name', 'title', 'account', 'item name'],
  'url': ['url', 'login_uri', 'website', 'web site', 'uri', 'urls', 'login url'],
  'username': ['username', 'login_username', 'user name', 'login', 'email', 'user', 'login name'],
  'password': ['password', 'login_password', 'pass'],
  'notes': ['notes', 'note', 'comments', 'comment', 'extra'],
  'totp': ['otpauth', 'totp', 'login_totp', 'otp', 'one-time password', 'otpsecret'],
  'type': ['type', 'kind'],
};

/// Logins from a password manager's CSV export. Null when the file is not one (no
/// password column in its first row).
CsvImport? readPasswordCsv(String text) {
  final rows = parseCsv(text);
  if (rows == null || rows.isEmpty) return null;
  final head = [for (final h in rows.first) h.trim().toLowerCase()];
  int? col(String field) {
    for (final n in _names[field]!) {
      final at = head.indexOf(n);
      if (at >= 0) return at;
    }
    return null;
  }

  final password = col('password');
  if (password == null) return null;
  final name = col('name'), url = col('url'), user = col('username'), notes = col('notes'), totp = col('totp'), type = col('type');
  // Proton Pass has both email and username: the username when there is one.
  final email = head.indexOf('email');
  final logins = <ImportedLogin>[];
  var skipped = 0;
  String at(List<String> r, int? i) => i == null || i >= r.length ? '' : r[i].trim();
  for (final r in rows.skip(1)) {
    // Bitwarden and Proton Pass list cards, notes and identities too.
    final t = at(r, type).toLowerCase();
    if (t.isNotEmpty && t != 'login' && t != 'password') {
      skipped++;
      continue;
    }
    var account = at(r, user);
    if (account.isEmpty && email >= 0 && email != user) account = at(r, email);
    final pass = r.length > password ? r[password] : '';
    final links = [
      for (final u in at(r, url).split(RegExp(r'[\n,]+')))
        if (u.trim().isNotEmpty && u.trim() != 'http://sn') u.trim(), // LastPass marks a secure note with http://sn
    ];
    final code = at(r, totp);
    final key = code.isEmpty ? null : Totp.parse(code);
    var title = at(r, name);
    if (title.isEmpty && links.isNotEmpty) title = siteName(links.first);
    if (title.isEmpty) title = account;
    if (pass.isEmpty && account.isEmpty && key == null) {
      skipped++;
      continue;
    }
    // A code this app cannot read is kept as written, in the notes: the person deletes
    // the CSV after, and the two-factor key would be gone otherwise.
    final note = at(r, notes);
    logins.add(ImportedLogin(
      name: title,
      username: account,
      password: pass,
      urls: links,
      notes: code.isNotEmpty && key == null ? [if (note.isNotEmpty) note, code].join('\n\n') : note,
      totp: key,
    ));
  }
  return CsvImport(logins, skipped);
}

/// A web address's site, as a login's name: "https://www.example.com/login" → "example.com".
String siteName(String url) {
  var u = url.trim();
  final scheme = u.indexOf('://');
  if (scheme >= 0) u = u.substring(scheme + 3);
  final end = u.indexOf(RegExp(r'[/?#:]'));
  if (end >= 0) u = u.substring(0, end);
  if (u.startsWith('www.')) u = u.substring(4);
  return u.toLowerCase();
}
