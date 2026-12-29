import 'package:flutter/material.dart';

import 'autofill.dart';
import 'biometric.dart';
import 'item_kind.dart';
import 'l10n/app_localizations.dart';
import 'platform.dart';
import 'screens/common.dart' show vaultErrorText;
import 'screens/passkey_save.dart';
import 'src/rust/api/passkey.dart' as pk;
import 'src/rust/api/vault.dart' as rust;
import 'theme.dart';
import 'widgets/guide_text.dart';

/// Android 14+ Credential Manager in AutofillActivity (CozyCredentialService): a site or
/// app asks to make a passkey ([PasskeyMakeFlow]) or to sign in with one
/// ([PasskeySignFlow]). Both open the vault with the fingerprint first; the key is made,
/// kept and used by Rust (api/passkey.rs) and never reaches Dart.

/// The login the passkey goes with by default: same site, same account (case aside).
rust.ItemInfo? passkeyHome(List<rust.ItemInfo> items, String rp, String user) {
  final a = user.trim().toLowerCase();
  if (a.isEmpty) return null;
  for (final i in items) {
    if (i.kind == ItemKind.login && i.deletedMs == null && i.account.trim().toLowerCase() == a && hostMatches(rp, i.hosts)) {
      return i;
    }
  }
  return null;
}

/// The passkeys of [items] that sign in to [rp], limited to [allowed] credential ids
/// when the site names some.
List<(rust.ItemInfo, rust.PasskeyInfo)> passkeysFor(List<rust.ItemInfo> items, String rp, List<String> allowed) => [
      for (final i in items)
        if (i.kind == ItemKind.login && i.deletedMs == null)
          for (final p in i.passkeys)
            if (p.rp == rp && (allowed.isEmpty || allowed.contains(p.id))) (i, p),
    ];

/// `github.com` → `Github`: a new login's name from its site.
String passkeyName(String rp) {
  final parts = rp.replaceFirst(RegExp(r'^www\.'), '').split('.');
  final main = parts.length >= 2 ? parts[parts.length - 2] : parts.first;
  return main.isEmpty ? rp : main[0].toUpperCase() + main.substring(1);
}

/// Shared by both pages: the fingerprint, then the vault's items.
mixin _Unlocking<T extends StatefulWidget> on State<T>, WidgetsBindingObserver {
  String get libraryDir;
  rust.VaultInfo? vault;
  List<rust.ItemInfo> items = const [];
  BiometricKind? bioKind;
  bool bioOn = false;
  bool busy = false;
  bool answered = false;
  String? message;

  void opened();

  void start() {
    WidgetsBinding.instance.addObserver(this);
    bioOn = BiometricUnlock.platformSupported && rust.hasBiometricUnlock(dir: libraryDir);
    BiometricUnlock.available().then((k) {
      if (!mounted) return;
      setState(() => bioKind = k);
      if (bioOn && k != null) unlock();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !busy) cancel();
  }

  Future<void> unlock() async {
    final l = AppLocalizations.of(context);
    if (busy) return;
    if (!bioOn) return setState(() => message = l.autofillNeedsBiometric);
    setState(() => busy = true);
    try {
      final v = await BiometricUnlock(promptTitle: l.biometricPrompt, promptCancel: l.cancel).unlock(libraryDir);
      if (v == null || !mounted) return;
      if (!Autofill.vaultOn(v.id)) {
        rust.lock();
        return setState(() => message = l.autofillVaultOff);
      }
      final list = await rust.listItems();
      if (!mounted) return;
      setState(() {
        vault = v;
        items = list;
      });
      opened();
    } on BiometricKeyGone {
      if (mounted) setState(() => message = l.biometricChanged);
    } catch (_) {
      // A cancelled prompt: the button asks again.
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void cancel() {
    if (answered) return;
    answered = true;
    try {
      rust.lock();
    } catch (_) {}
    Autofill.channel.invokeMethod<void>('cancel').catchError((_) {});
  }

  void failed(Object e) {
    if (!mounted) return;
    final l = AppLocalizations.of(context);
    setState(() {
      busy = false;
      message = e is rust.VaultError ? vaultErrorText(l, e) : l.errorStorage;
    });
  }

  Widget messagePage(BuildContext context, String m) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leadingWidth: 96,
        leading: TextButton(onPressed: cancel, child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body))),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Ui.side),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.lock_rounded, size: 56, color: c.muted),
            const SizedBox(height: 16),
            GuideText(m, key: const ValueKey('autofill-message'), textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.body, height: 1.4)),
          ]),
        ),
      ),
    );
  }

  Widget guarded(Widget child) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) cancel();
        },
        child: child,
      );
}

/// A site asks to make a passkey: the fingerprint, then where it goes (the login with the
/// same site and account by default), then Rust makes and keeps it and Android gets the
/// public part (`passkeyMade`).
class PasskeyMakeFlow extends StatefulWidget {
  const PasskeyMakeFlow({super.key, required this.libraryDir, required this.rp, required this.user, required this.handle});

  final String libraryDir;
  final String rp;
  final String user;
  /// The site's user handle, base64url.
  final String handle;

  @override
  State<PasskeyMakeFlow> createState() => _PasskeyMakeFlowState();
}

class _PasskeyMakeFlowState extends State<PasskeyMakeFlow> with WidgetsBindingObserver, _Unlocking<PasskeyMakeFlow> {
  rust.ItemInfo? _home;

  @override
  String get libraryDir => widget.libraryDir;

  @override
  void initState() {
    super.initState();
    start();
  }

  @override
  void opened() => setState(() => _home = passkeyHome(items, widget.rp, widget.user));

  Future<void> _save({required bool attach}) async {
    if (answered || busy || vault == null) return;
    setState(() => busy = true);
    try {
      final made = await pk.passkeyCreate(
        loginId: attach ? _home?.id : null,
        name: passkeyName(widget.rp),
        rpId: widget.rp,
        user: widget.user,
        userHandle: widget.handle,
        nowMs: nowMs(),
      );
      answered = true;
      rust.lock();
      await Autofill.channel.invokeMethod<void>('passkeyMade', {
        'credentialId': made.credentialId,
        'attestationObject': made.attestationObject,
        'authenticatorData': made.authenticatorData,
        'publicKey': made.publicKey,
      });
    } catch (e) {
      failed(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (message case final m?) return messagePage(context, m);
    return guarded(PasskeySave(
      host: widget.rp,
      account: widget.user,
      vault: vault,
      locked: vault == null,
      bioKind: bioKind,
      existing: _home,
      onUnlock: unlock,
      onSave: _save,
      onCancel: cancel,
    ));
  }
}

/// Sign in with a passkey: the fingerprint, then every passkey of the vault for the site is
/// signed over the request's client data hash and handed to Android, which lists them
/// (`passkeysSigned`); nothing to pick here.
class PasskeySignFlow extends StatefulWidget {
  const PasskeySignFlow({super.key, required this.libraryDir, required this.rp, required this.hash, required this.allowed});

  final String libraryDir;
  final String rp;
  /// SHA-256 of the client data JSON.
  final List<int> hash;
  /// Credential ids the site accepts (empty: any).
  final List<String> allowed;

  @override
  State<PasskeySignFlow> createState() => _PasskeySignFlowState();
}

class _PasskeySignFlowState extends State<PasskeySignFlow> with WidgetsBindingObserver, _Unlocking<PasskeySignFlow> {
  @override
  String get libraryDir => widget.libraryDir;

  @override
  void initState() {
    super.initState();
    start();
  }

  @override
  Future<void> opened() async {
    if (answered) return;
    try {
      final signed = <Map<String, String>>[];
      for (final (item, key) in passkeysFor(items, widget.rp, widget.allowed)) {
        final a = await pk.passkeyAssert(itemId: item.id, credentialId: key.id, rpId: widget.rp, clientDataHash: widget.hash);
        signed.add({
          'name': item.name,
          'user': key.user.isEmpty ? item.account : key.user,
          'credentialId': a.credentialId,
          'authenticatorData': a.authenticatorData,
          'signature': a.signature,
          'userHandle': a.userHandle,
        });
      }
      answered = true;
      rust.lock();
      if (signed.isEmpty && mounted) {
        answered = false;
        return setState(() => message = AppLocalizations.of(context).passkeyNoneForSite(widget.rp));
      }
      await Autofill.channel.invokeMethod<void>('passkeysSigned', signed);
    } catch (e) {
      answered = false;
      failed(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    if (message case final m?) return messagePage(context, m);
    final c = CsColors.of(context);
    final finger = bioKind == BiometricKind.fingerprint;
    return guarded(Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leadingWidth: 96,
        leading: TextButton(onPressed: cancel, child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body))),
        centerTitle: true,
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(l.passkey, style: const TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
          Text(widget.rp, style: TextStyle(fontSize: CsType.footnote, color: c.muted)),
        ]),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Ui.side),
          child: Column(children: [
            const Spacer(),
            Icon(Icons.vpn_key_rounded, size: 64, color: c.muted),
            const SizedBox(height: 20),
            Text(l.passkeySignTitle(widget.rp),
                textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
            const Spacer(flex: 2),
            if (vault == null)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('passkey-sign-unlock'),
                  onPressed: unlock,
                  icon: bioKind == null
                      ? const Icon(Icons.lock_open_rounded)
                      : Builder(builder: (context) => BiometricGlyph(kind: bioKind!, size: 22, color: IconTheme.of(context).color)),
                  label: Text(finger ? l.autofillUnlockWithFinger : l.autofillUnlockWithFace),
                ),
              ),
            const SizedBox(height: 12),
          ]),
        ),
      ),
    ));
  }
}
