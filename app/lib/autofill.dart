import 'package:flutter/services.dart';

import 'platform.dart';
import 'prefs.dart';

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

  /// The systems that let an app fill other apps' logins. Android for now; the iOS and
  /// macOS credential provider extension needs an App Group shared with the app first.
  static bool get supported => debugSupported ?? Device.android;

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

  /// This vault's logins may be offered (on by default, Top Secret vaults too).
  static bool vaultOn(String vaultId) => Prefs.read('autofill-$vaultId') != '0';
  static void setVaultOn(String vaultId, bool on) => Prefs.write('autofill-$vaultId', on ? '1' : '0');

  /// iOS only: the sites and account names (never the passwords) handed to the system so
  /// that the keyboard can suggest a login before the vault is opened.
  static bool get keyboardHints => Prefs.read('autofill-hints') != '0';
  static set keyboardHints(bool on) => Prefs.write('autofill-hints', on ? '1' : '0');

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
