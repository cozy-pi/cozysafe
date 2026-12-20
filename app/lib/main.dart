import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'appearance.dart';
import 'autofill_main.dart';
import 'debug_log.dart';
import 'error_log.dart';
import 'l10n/app_localizations.dart';
import 'language.dart';
import 'offline.dart';
import 'open_guard.dart';
import 'platform.dart' show nowMs;
import 'screens/settings.dart';
import 'screens/restore.dart';
import 'screens/unlock.dart';
import 'secret_key_store.dart';
import 'src/rust/api/run.dart' as run_api;
import 'src/rust/api/vault.dart' as rust;
import 'src/rust/frb_generated.dart';
import 'theme.dart';
import 'widgets/brand.dart';
import 'widgets/native_bar.dart';
import 'prefs.dart';
import 'privacy.dart';
import 'screens/welcome.dart';
import 'temp_files.dart';
import 'top_secret_mode.dart';

Future<void> main() async {
  installNetworkGuard(); // before any plugin or library code runs
  WidgetsFlutterBinding.ensureInitialized();
  // Decoded pictures kept for reuse: 64 MB, not Flutter's 100 MB (owner 2026-10-30:
  // memory kept tight). Thumbnails are ~0.5 MB decoded, a full photo ~20 MB.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 64 << 20;
  await RustLib.init();
  final support = await getApplicationSupportDirectory();
  // Each vault has its own mode (ADR 0007); the run is Top secret until one opens.
  final libraryDir = TopSecretMode.start(support.path);
  Prefs.dir = support.path;
  ErrorLog.watchUncaught(); // needs Prefs.dir: the log is a file beside the preferences
  Settings.apply(); // Android: honour "block screenshots" off
  PrivacyCover.listen(); // iOS: screenshots taken (they cannot be stopped there)
  await clearTemp(); // plain copies a crash or a kill left: an import, a share, a video
  // Vaults set to go seven days after their password was forgotten (Settings → Vaults on
  // this device), once their time came.
  try {
    await rust.purgeDueVaults(dir: libraryDir, nowMs: nowMs());
  } catch (_) {}
  final hasKey = await loadSecretKey(libraryDir);
  try {
    final dirs = {libraryDir, ...run_api.libraryDirs()};
    if (!dirs.any((d) => rust.libraryHasVaults(dir: d))) await PinStore.forgetTriesWithoutVaults();
    await PinStore.vouch();
  } catch (_) {}
  await AppLanguage.load();
  await NativeBar.probe(); // iOS 26: the system's own bottom bar
  DebugLog.sync(); // keep debug lines only if debug mode is on
  Appearance.load();
  OpenGuard.start(navigator: _navigator, libraryDir: libraryDir);
  runApp(CozySafeApp(libraryDir: libraryDir, hasSecretKey: hasKey));
}

/// Android's Autofill page (AutofillActivity starts this instead of [main]).
@pragma('vm:entry-point')
Future<void> autofillMain() => runAutofill();

final _navigator = GlobalKey<NavigatorState>();

/// Hand this device's Secret Key to Rust.
Future<bool> loadSecretKey(String libraryDir) async {
  final key = await SecretKeyStore.read();
  var ok = key != null && rust.setSecretKey(dir: libraryDir, key: key);
  // The libraries beside this one (their own 24 words): each key from its own entry.
  for (final dir in run_api.libraryDirs().skip(1)) {
    try {
      // One left without a vault (a new vault or a restore given up half-way, the last
      // vault deleted): it goes, with its key.
      if (!rust.libraryHasVaults(dir: dir)) {
        if (await rust.resetEmptyLibrary(dir: dir)) await SecretKeyStore.delete(dir);
        continue;
      }
      final other = await SecretKeyStore.read(dir);
      // A vault with its words kept is enough for the lock screen, whichever library it
      // is in (owner 2026-11-03: the first vault deleted, its words went with it, and the
      // others were left behind the "type your 24 words" page).
      if (other != null && rust.setSecretKey(dir: dir, key: other)) ok = true;
    } catch (_) {} // tried again next start
  }
  return ok;
}

class CozySafeApp extends StatelessWidget {
  const CozySafeApp({super.key, required this.libraryDir, required this.hasSecretKey, this.locale});

  final String libraryDir;
  final bool hasSecretKey;
  /// Null follows the system language (the browser preview pins Vietnamese).
  final Locale? locale;

  @override
  Widget build(BuildContext context) {
    // The open vault's colour themes every screen above it (design B).
    return ListenableBuilder(
      listenable: Listenable.merge([vaultTint, AppLanguage.current, Appearance.mode]),
      builder: (context, _) => MaterialApp(
      navigatorKey: _navigator,
      onGenerateTitle: (context) => AppLocalizations.of(context).appName,
      // From the system launch screen to the first screen without a jump.
      builder: (context, child) => LaunchHandoff(child: child ?? const SizedBox.shrink()),
      // Settings → Language (or the system's per-app language), else the device's.
      locale: locale ?? AppLanguage.current.value,
      localeResolutionCallback: (device, supported) => resolveLocale(device, supported),
      theme: buildTheme(Brightness.light, vault: vaultTint.value),
      darkTheme: buildTheme(Brightness.dark, vault: vaultTint.value),
      themeMode: Appearance.mode.value,
      // Follow the system language; English when the device language is unsupported.
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: !rust.hasVaults(dir: libraryDir)
          ? WelcomeScreen(libraryDir: libraryDir)
          : hasSecretKey
              ? UnlockScreen(libraryDir: libraryDir)
              // Vaults are here but this device has no Secret Key (reinstall,
              // restored phone): ask for the Emergency Kit.
              : RestoreScreen(libraryDir: libraryDir),
      ),
    );
  }
}
