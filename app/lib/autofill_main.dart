import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'appearance.dart';
import 'autofill.dart';
import 'biometric.dart';
import 'entries/entry.dart';
import 'item_kind.dart';
import 'l10n/app_localizations.dart';
import 'language.dart';
import 'main.dart' show loadSecretKey;
import 'prefs.dart';
import 'screens/autofill_picker.dart';
import 'src/rust/api/vault.dart' as rust;
import 'src/rust/frb_generated.dart';
import 'theme.dart';
import 'top_secret_mode.dart';

/// Android's Autofill page (AutofillActivity, in a process of its own): another app's
/// login field asked, the person tapped "Cozy Safe". Unlocks with the fingerprint, lists
/// the logins with the site's on top, hands back the one picked and locks again. Nothing
/// is read before the vault opens, and only the picked login's password is ever read.
Future<void> runAutofill() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  final support = await getApplicationSupportDirectory();
  final libraryDir = TopSecretMode.start(support.path);
  Prefs.dir = support.path;
  await loadSecretKey(libraryDir);
  await AppLanguage.load();
  Appearance.load();
  var host = '';
  try {
    final r = await Autofill.channel.invokeMapMethod<String, Object?>('request');
    host = (r?['host'] as String?) ?? '';
  } catch (_) {}
  runApp(_AutofillApp(libraryDir: libraryDir, host: host));
}

class _AutofillApp extends StatelessWidget {
  const _AutofillApp({required this.libraryDir, required this.host});

  final String libraryDir;
  final String host;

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
        home: AutofillFlow(libraryDir: libraryDir, host: host),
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
      if (vault.topSecret || !Autofill.vaultOn(vault.id)) {
        rust.lock();
        return setState(() => _message = vault.topSecret ? l.autofillSafeTopSecret : l.autofillVaultOff);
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
      final bytes = await rust.itemContent(id: item.id);
      final entry = Entry.decode(item.kind, utf8.decode(bytes));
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
              Text(m, key: const ValueKey('autofill-message'), textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.body, height: 1.4)),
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
