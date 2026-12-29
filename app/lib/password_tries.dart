import 'l10n/app_localizations.dart';
import 'secret_key_store.dart';

/// A password compared with the vaults on this device outside the lock screen: a restored
/// vault, a new one or a changed password may not use one that opens another vault here
/// (the password picks the vault). That answer says whether a password is right, so it
/// costs a try in the lock screen's own count, taken before the answer: the app closed on
/// it gains nothing, and neither does bringing a backup of one's own.
abstract final class PasswordTries {
  /// What to say when no password may be tried now, or null.
  static Future<String?> waiting(AppLocalizations l) async {
    final until = await PinStore.passwordWaitUntil();
    if (until == null) return null;
    final m = (until.difference(DateTime.now()).inSeconds / 60).ceil();
    return l.pinWait(m < 1 ? 1 : m);
  }

  /// Take one try; null when it may go ahead.
  static Future<String?> take(AppLocalizations l) async {
    final wait = await waiting(l);
    if (wait == null) await PinStore.addPasswordFail();
    return wait;
  }
}
