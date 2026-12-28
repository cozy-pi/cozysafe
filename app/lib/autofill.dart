import 'package:flutter/services.dart';

import 'app_paths.dart';
import 'item_kind.dart';
import 'platform.dart';
import 'prefs.dart';
import 'src/rust/api/vault.dart' as rust;

/// Filling logins into other apps and web sites (owner 2026-12-20, asked by many testers):
/// an AutoFill credential provider on iOS and macOS, an Autofill service on Android. The
/// system lists Cozy Safe once the person turns it on in the device's settings; the app
/// can only say whether it is on and open that page (channel "cozysafe/autofill").
///
/// Every fill unlocks with Face ID or the fingerprint first, and fills only the login the
/// person picks. Top Secret vaults fill and save too (owner 2026-12-21). On Android, a
/// sign-in elsewhere also offers "Save to Cozy Safe?" ([offerSave]).
abstract final class Autofill {
  /// Also AutofillActivity's: `request`, `fill`, `cancel` (lib/autofill_main.dart).
  static const channel = MethodChannel('cozysafe/autofill');

  /// The systems that let an app fill other apps' logins: Android, and iOS once the vault
  /// sits in the App Group shared with the AutoFill extension (app_paths.dart). Not macOS yet.
  static bool get supported => debugSupported ?? (Device.android || (Device.iOS && AppPaths.groupId != null));

  /// Whether the device's settings have Cozy Safe as a password provider.
  static Future<bool> enabled() async {
    if (debugEnabled case final on?) return on;
    if (!supported) return false;
    try {
      return await channel.invokeMethod<bool>('enabled') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// The device's page where a password provider is turned on: on Android its own
  /// request to be the Autofill service; on iOS the AutoFill & Passwords page.
  static Future<void> openSettings() async {
    try {
      await channel.invokeMethod<void>('openSettings');
    } on MissingPluginException {
      // An older build without the extension: nothing to open.
    }
  }

  /// Asks to become the password provider in as few taps as the system allows: iOS 18 shows
  /// its own "Turn on" prompt in the app; iOS 17 opens the AutoFill page of Settings;
  /// Android shows its own choice of Autofill service. True when it is on afterwards (on
  /// iOS 17 and Android the person is still on the system's page: [enabled] tells later).
  static Future<bool> turnOn() async {
    if (debugTurnOn case final f?) return f();
    try {
      return await channel.invokeMethod<bool>('turnOn') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      await openSettings();
      return false;
    }
  }

  static Future<bool> Function()? debugTurnOn;

  /// Once, when a vault first has a login and filling is off (owner 2026-12-24, as other
  /// password managers ask): the tip on the vault's page (vault_home.dart).
  static const invitePref = 'autofill-invite-seen';

  /// This vault's logins may be offered (on by default, Top Secret vaults too).
  static bool vaultOn(String vaultId) => Prefs.read('autofill-$vaultId') != '0';
  static void setVaultOn(String vaultId, bool on) => Prefs.write('autofill-$vaultId', on ? '1' : '0');

  /// iOS only: the sites and account names (never the passwords) handed to the system so
  /// that the keyboard can suggest a login before the vault is opened.
  static bool get keyboardHints => Prefs.read('autofill-hints') != '0';
  static set keyboardHints(bool on) => Prefs.write('autofill-hints', on ? '1' : '0');

  /// iOS: hands the open vault's [keyboardHints] to the system, or clears them when they
  /// or this vault's filling are off. Called whenever the vault's list is read
  /// (vault_home.dart) and when either switch changes; sends only when something changed.
  static Future<void> syncHints(String vaultId, [List<rust.ItemInfo>? items]) async {
    if (android || !supported) return;
    var rows = const <Map<String, String>>[];
    if (keyboardHints && vaultOn(vaultId)) {
      try {
        items ??= await rust.listItems();
      } on rust.VaultError {
        return;
      }
      rows = hintRows(items);
    }
    final sig = Object.hashAll(rows.map((r) => Object.hash(r['id'], r['host'], r['user'], r['cred'])));
    if (sig == _hintsSent) return;
    try {
      await channel.invokeMethod<void>('hints', rows);
      _hintsSent = sig;
    } on PlatformException {
      // Not the password provider, or iOS refused: the next read tries again.
    } on MissingPluginException {
      // An older build.
    }
  }

  static int? _hintsSent;

  /// Android: after a sign-in elsewhere, ask to save the login (on by default). The
  /// Autofill service reads this flag only; the vault is opened by AutofillActivity.
  static bool get offerSave => Prefs.read('autofill-save') != '0';
  static set offerSave(bool on) => Prefs.write('autofill-save', on ? '1' : '0');

  /// Android's words and steps (its Autofill service), else Apple's.
  static bool get android => debugAndroid ?? Device.android;

  /// Mockups.
  static bool? debugAndroid;
  static bool? debugSupported;
  static bool? debugEnabled;
}

/// One keyboard suggestion per site of each login in the vault: its id, the site and the
/// account name, never the password (the extension asks for Face ID before filling).
/// iOS 17 and later also get each passkey (`kind: passkey`): its site, account name,
/// credential id and user handle (base64url), never its key; iOS 18 and later each site
/// of a login with a one-time code (`kind: code`, its name as the label), never the code.
List<Map<String, String>> hintRows(Iterable<rust.ItemInfo> items) => [
  for (final i in items)
    if (i.kind == ItemKind.login && i.deletedMs == null) ...[
      for (final h in i.hosts)
        if (h.isNotEmpty) {'id': i.id, 'host': h, 'user': i.account},
      for (final p in i.passkeys)
        {'kind': 'passkey', 'id': i.id, 'host': p.rp, 'user': p.user, 'cred': p.id, 'handle': p.handle},
      if (i.hasOtp)
        for (final h in i.hosts)
          if (h.isNotEmpty) {'kind': 'code', 'id': i.id, 'host': h, 'user': i.name},
    ],
];

/// The logins that belong to [host]: the same site, or one of its subdomains or parents
/// (`accounts.google.com` and `google.com`), as a browser offers them.
bool hostMatches(String host, List<String> hosts) {
  final h = host.toLowerCase();
  if (!h.contains('.')) return false; // a bare suffix ("com") matches nothing
  for (final raw in hosts) {
    final s = raw.toLowerCase();
    if (s.isEmpty) continue;
    if (h == s || h.endsWith('.$s') || s.endsWith('.$h')) return true;
  }
  return false;
}
