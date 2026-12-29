import 'package:flutter/material.dart';
import 'app_paths.dart';

import 'appearance.dart';
import 'autofill.dart';
import 'biometric.dart';
import 'entries/entry.dart';
import 'item_kind.dart';
import 'l10n/app_localizations.dart';
import 'language.dart';
import 'passkey_flow.dart';
import 'main.dart' show loadSecretKey;
import 'platform.dart';
import 'prefs.dart';
import 'screens/autofill_picker.dart';
import 'screens/autofill_save.dart';
import 'screens/common.dart' show vaultErrorText;
import 'src/rust/api/vault.dart' as rust;
import 'src/rust/frb_generated.dart';
import 'theme.dart';
import 'top_secret_mode.dart';
import 'widgets/guide_text.dart';

/// Android's Autofill page (AutofillActivity, in a process of its own): another app's
/// login field asked, the person tapped "Cozy Safe". Unlocks with the fingerprint, lists
/// the logins with the site's on top, hands back the one picked and locks again. Nothing
/// is read before the vault opens, and only the picked login's password is ever read.
/// After Android's "Save to Cozy Safe?" the same page saves the login just sent
/// ([AutofillSaveFlow]).
Future<void> runAutofill() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final support = (path: await AppPaths.support());
  final libraryDir = TopSecretMode.start(support.path);
  Prefs.dir = support.path;
  await loadSecretKey(libraryDir);
  await AppLanguage.load();
  Appearance.load();
  Map<String, Object?> r = const {};
  try {
    r = await Autofill.channel.invokeMapMethod<String, Object?>('request') ?? const {};
  } catch (_) {}
  final host = (r['host'] as String?) ?? '';
  // A request this device cannot answer (a passkey Android left out, an older Android).
  if (r['mode'] == 'cancel') return Autofill.channel.invokeMethod<void>('cancel').catchError((_) {});
  final Widget home = r['mode'] == 'passkey-create'
      ? PasskeyMakeFlow(libraryDir: libraryDir, rp: host, user: (r['account'] as String?) ?? '', handle: (r['handle'] as String?) ?? '')
      : r['mode'] == 'passkey-get'
      ? PasskeySignFlow(
          libraryDir: libraryDir,
          rp: host,
          hash: [...?(r['hash'] as List<Object?>?)?.whereType<int>()],
          allowed: [...?(r['allowed'] as List<Object?>?)?.whereType<String>()],
        )
      : r['mode'] == 'save'
      ? AutofillSaveFlow(
          libraryDir: libraryDir,
          host: host,
          web: r['web'] == true,
          account: (r['account'] as String?) ?? '',
          password: (r['password'] as String?) ?? '',
          name: r['name'] as String?,
        )
      : AutofillFlow(libraryDir: libraryDir, host: host);
  runApp(_AutofillApp(home: home));
}

class _AutofillApp extends StatelessWidget {
  const _AutofillApp({required this.home});

  final Widget home;

  @override
  Widget build(BuildContext context) => MaterialApp(
        onGenerateTitle: (context) => AppLocalizations.of(context).appName,
        locale: AppLanguage.current.value,
        localeResolutionCallback: (device, supported) => resolveLocale(device, supported),
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        themeMode: Appearance.mode.value,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: home,
      );
}

class AutofillFlow extends StatefulWidget {
  const AutofillFlow({super.key, required this.libraryDir, required this.host});

  final String libraryDir;
  final String host;

  @override
  State<AutofillFlow> createState() => _AutofillFlowState();
}

class _AutofillFlowState extends State<AutofillFlow> with WidgetsBindingObserver {
  rust.VaultInfo? _vault;
  List<rust.ItemInfo> _logins = const [];
  BiometricKind? _bioKind;
  bool _bioOn = false;
  bool _busy = false;
  bool _answered = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bioOn = BiometricUnlock.platformSupported && rust.hasBiometricUnlock(dir: widget.libraryDir);
    BiometricUnlock.available().then((k) {
      if (!mounted) return;
      setState(() => _bioKind = k);
      if (_bioOn && k != null) _unlock();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Left for another app: the open vault locks and the page goes.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !_busy) _cancel();
  }

  Future<void> _unlock() async {
    final l = AppLocalizations.of(context);
    if (_busy) return;
    if (!_bioOn) return setState(() => _message = l.autofillNeedsBiometric);
    setState(() => _busy = true);
    try {
      final vault = await BiometricUnlock(promptTitle: l.biometricPrompt, promptCancel: l.cancel).unlock(widget.libraryDir);
      if (vault == null || !mounted) return;
      // Top Secret vaults fill too (owner 2026-12-21): passwords belong there most of all.
      if (!Autofill.vaultOn(vault.id)) {
        rust.lock();
        return setState(() => _message = l.autofillVaultOff);
      }
      final items = await rust.listItems();
      if (!mounted) return;
      setState(() {
        _vault = vault;
        _logins = [for (final i in items) if (i.kind == ItemKind.login && i.deletedMs == null) i];
      });
    } on BiometricKeyGone {
      if (mounted) setState(() => _message = l.biometricChanged);
    } catch (_) {
      // A cancelled prompt: the button asks again.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pick(rust.ItemInfo item) async {
    if (_answered) return;
    _answered = true;
    try {
      // A secure item is read through its document only (ADR 0009); raw content is refused.
      final entry = Entry.decode(item.kind, (await rust.entryJson(id: item.id)).json);
      rust.lock();
      await Autofill.channel.invokeMethod<void>('fill', {'username': entry.account, 'password': entry.password});
    } catch (_) {
      _answered = false;
      _cancel();
    }
  }

  void _cancel() {
    if (_answered) return;
    _answered = true;
    try {
      rust.lock();
    } catch (_) {}
    Autofill.channel.invokeMethod<void>('cancel').catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    if (_message case final m?) {
      final c = CsColors.of(context);
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leadingWidth: 96,
          leading: TextButton(onPressed: _cancel, child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body))),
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _cancel();
      },
      child: AutofillPicker(
        host: widget.host,
        vault: _vault,
        logins: _logins,
        locked: _vault == null,
        bioKind: _bioKind,
        onUnlock: _unlock,
        onPick: _pick,
        onCancel: _cancel,
      ),
    );
  }
}

/// Android's "Save to Cozy Safe?" answered Save: the login just sent elsewhere, saved only
/// once the fingerprint opens a vault (Top Secret ones too, owner 2026-12-21). When that
/// vault has the account for the site already, the person updates its password or keeps
/// both. The vault locks as soon as it is written or the page is left.
class AutofillSaveFlow extends StatefulWidget {
  const AutofillSaveFlow({
    super.key,
    required this.libraryDir,
    required this.host,
    required this.web,
    required this.account,
    required this.password,
    this.name,
  });

  final String libraryDir;
  /// A browser's site (`github.com`) when [web], else the app's package.
  final String host;
  final bool web;
  final String account;
  final String password;
  /// The app's name as the launcher shows it, when it came from an app.
  final String? name;

  @override
  State<AutofillSaveFlow> createState() => _AutofillSaveFlowState();
}

/// The login of [logins] that [account] on [host] already is, if one is (same site,
/// same account, case aside).
rust.ItemInfo? existingLogin(List<rust.ItemInfo> logins, String host, String account) {
  final a = account.trim().toLowerCase();
  if (a.isEmpty) return null;
  for (final i in logins) {
    if (i.kind == ItemKind.login && i.deletedMs == null && i.account.trim().toLowerCase() == a && hostMatches(host, i.hosts)) return i;
  }
  return null;
}

/// What a saved login keeps as its site: a web address, or the app as Android names it.
String savedUrl(String host, {required bool web}) => web ? 'https://$host' : 'androidapp://$host';

class _AutofillSaveFlowState extends State<AutofillSaveFlow> with WidgetsBindingObserver {
  rust.VaultInfo? _vault;
  rust.ItemInfo? _existing;
  BiometricKind? _bioKind;
  bool _bioOn = false;
  bool _busy = false;
  bool _answered = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bioOn = BiometricUnlock.platformSupported && rust.hasBiometricUnlock(dir: widget.libraryDir);
    BiometricUnlock.available().then((k) {
      if (!mounted) return;
      setState(() => _bioKind = k);
      if (_bioOn && k != null) _unlock();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !_busy) _cancel();
  }

  Future<void> _unlock() async {
    final l = AppLocalizations.of(context);
    if (_busy) return;
    if (!_bioOn) return setState(() => _message = l.autofillNeedsBiometric);
    setState(() => _busy = true);
    try {
      final vault = await BiometricUnlock(promptTitle: l.biometricPrompt, promptCancel: l.cancel).unlock(widget.libraryDir);
      if (vault == null || !mounted) return;
      final items = await rust.listItems();
      if (!mounted) return;
      setState(() {
        _vault = vault;
        _existing = existingLogin(items, widget.host, widget.account);
      });
    } on BiometricKeyGone {
      if (mounted) setState(() => _message = l.biometricChanged);
    } catch (_) {
      // A cancelled prompt: the button asks again.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save({required String name, required String account, required bool update}) async {
    if (_answered || _busy || _vault == null) return;
    setState(() => _busy = true);
    try {
      final existing = _existing;
      if (update && existing != null) {
        final doc = await rust.entryJson(id: existing.id);
        final entry = Entry.decode(existing.kind, doc.json)..password = widget.password;
        await rust.updateEntry(id: existing.id, name: existing.name, json: entry.encode(), rev: doc.rev);
      } else {
        final entry = Entry(ItemKind.login)
          ..account = account
          ..password = widget.password
          ..urls = [savedUrl(widget.host, web: widget.web)];
        await rust.addEntry(kind: ItemKind.login, name: name.isEmpty ? widget.host : name, json: entry.encode(), createdMs: nowMs());
      }
      _answered = true;
      rust.lock();
      await Autofill.channel.invokeMethod<void>('saved');
    } catch (e) {
      if (!mounted) return;
      final l = AppLocalizations.of(context);
      setState(() {
        _busy = false;
        _message = e is rust.VaultError ? vaultErrorText(l, e) : l.errorStorage;
      });
    }
  }

  void _cancel() {
    if (_answered) return;
    _answered = true;
    try {
      rust.lock();
    } catch (_) {}
    Autofill.channel.invokeMethod<void>('cancel').catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    if (_message case final m?) {
      final c = CsColors.of(context);
      return Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          leadingWidth: 96,
          leading: TextButton(onPressed: _cancel, child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body))),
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
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _cancel();
      },
      child: AutofillSave(
        host: widget.host,
        account: widget.account,
        password: widget.password,
        name: widget.name,
        vault: _vault,
        locked: _vault == null,
        bioKind: _bioKind,
        existing: _existing,
        onUnlock: _unlock,
        onSave: _save,
        onCancel: _cancel,
      ),
    );
  }
}
