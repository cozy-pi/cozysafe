import 'dart:typed_data';

import 'package:flutter/material.dart';
import '../widgets/steps.dart';

import '../error_log.dart';
import '../key_backup.dart';
import '../biometric.dart';
import '../l10n/app_localizations.dart';
import '../screens/common.dart';
import '../screens/restore_flow.dart' show dropRestored, restoreClash;
import '../screens/tour.dart' show TourKind;
import '../screens/vault_home.dart';
import '../open_guard.dart';
import '../password_tries.dart';
import '../secret_key_store.dart';
import '../src/rust/api/sync.dart' as sync;
import '../src/rust/api/run.dart' as run_api;
import '../src/rust/api/vault.dart' as rust;
import '../screens/top_secret_page.dart' show restartForMode;
import '../theme.dart';
import '../widgets/secret.dart';
import '../widgets/words_input.dart';
import 'consent.dart';
import 'drive.dart';
import 'progress.dart';
import '../widgets/readable.dart';
import '../top_secret_mode.dart';
import '../vault_close.dart';

/// A new device with no vault: open the one kept in Google Drive with the 24 words and
/// the vault password, no backup file (owner 2026-10-24). Sign in, allow the
/// connection, type the two secrets; the vault comes down sealed, opens here, then this
/// device is offered Face ID / Touch ID.
class DriveJoinScreen extends StatefulWidget {
  const DriveJoinScreen({super.key, required this.libraryDir, this.words, this.password});
  final String libraryDir;
  /// Typed on the step before (Restore): not asked again, the vault opens right after
  /// signing in.
  final String? words;
  final String? password;

  /// For the mockup renders: signed in as this account, nothing asked.
  static String? debugAccount;

  /// For tests: signed in already with this session.
  @visibleForTesting
  static DriveSession? debugSession;

  @override
  State<DriveJoinScreen> createState() => _DriveJoinScreenState();
}

class _DriveJoinScreenState extends State<DriveJoinScreen> {
  final _words = TextEditingController();
  final _password = TextEditingController();
  DriveSession? _session = DriveJoinScreen.debugSession;
  bool _busy = false;
  String? _error;
  String? _target;

  @override
  void initState() {
    super.initState();
    // A single set kept in the iCloud Keychain / Google Block Store fills the field; with
    // several, which one this Drive holds is not known before it is read (ADR 0008).
    if (widget.words == null) {
      KeyBackup.findAll().then((all) {
        if (all.length != 1 || !mounted || _words.text.isNotEmpty) return;
        setState(() => _words.text = rust.secretKeyText(key: all.single.key));
      });
    }
  }

  @override
  void dispose() {
    _words.dispose();
    _password.clear();
    _password.dispose();
    super.dispose();
  }

  String? get _account => DriveJoinScreen.debugAccount ?? _session?.email;

  Future<void> _signIn() async {
    final l = AppLocalizations.of(context);
    setState(() => _error = null);
    if (!driveReady) {
      setState(() => _error = l.driveSoon);
      return;
    }
    try {
      final s = await driveSignIn();
      if (s == null || !mounted) return;
      if (!await allowConnection(context, l.syncAllowDrive(s.email)) || !mounted) return;
      setState(() => _session = s);
      if (widget.words != null) await _open();
    } catch (e) {
      ErrorLog.add('drive-sign-in', driveErrorCode(e));
      if (mounted) setState(() => _error = withCode(l, l.driveSignInFailed, driveErrorCode(e)));
    }
  }

  Future<void> _open() async {
    final l = AppLocalizations.of(context);
    final session = _session;
    if (session == null || _busy) return;
    final words = widget.words ?? _words.text;
    final password = widget.password ?? _password.text;
    final parsed = rust.parseSecretKey(text: words);
    if (parsed == null) {
      setState(() => _error = l.secretKeyTypo);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final others = rust.hasVaults(dir: widget.libraryDir);
      if (others) {
        if (await PasswordTries.waiting(l) case final wait?) {
          if (mounted) setState(() => _error = wait);
          return;
        }
      }
      // This device's library while it holds no vault, else a new one for these words.
      final target = _target ??= rust.libraryHasVaults(dir: widget.libraryDir)
          ? (run_api.newLibraryDir() ?? widget.libraryDir)
          : widget.libraryDir;
      final r = await sync.driveJoin(dir: target, token: session.token, words: words, password: password);
      // It opened with its own words and password: only then are the vaults here asked.
      final opened = r.outcome == sync.JoinOutcome.joined || r.outcome == sync.JoinOutcome.restart;
      final opening = r.vault != null ? OpenGuard.opened() : null;
      if (opened && others) {
        final clash = await restoreClash(l, target, words, password);
        if (clash != null) {
          rust.lock();
          OpenGuard.handedOver();
          await dropRestored(target);
          _target = null;
          if (mounted) setState(() => _error = clash);
          return;
        }
      }
      if (!mounted) return;
      // In, but Top secret after an everyday vault in this run: keep its words, start again.
      if (r.outcome == sync.JoinOutcome.restart) {
        await SecretKeyStore.write(Uint8List.fromList(parsed), target);
        if (mounted) await restartForMode(context);
        return;
      }
      final vault = r.vault;
      if (r.outcome != sync.JoinOutcome.joined || vault == null) {
        setState(() => _error = switch (r.outcome) {
              sync.JoinOutcome.noVault => l.joinNoVault,
              sync.JoinOutcome.wrongWords => l.joinWrongWords,
              sync.JoinOutcome.wrongPassword => l.wrongPassword,
              sync.JoinOutcome.signIn => l.joinSignInAgain,
              final other => withCode(l, l.driveFailed, other.name),
            });
        if (r.outcome == sync.JoinOutcome.signIn) _session = null;
        return;
      }
      // This device keeps the words now, like a device that made the vault.
      await SecretKeyStore.write(Uint8List.fromList(parsed), vault.libraryDir);
      if (!mounted) return;
      // The items come down with progress on screen; stopping loses nothing.
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => Readable(child: Scaffold(
          appBar: AppBar(title: Text(l.restoreTitle), automaticallyImplyLeading: false),
          body: SafeArea(
            top: false,
            child: SyncProgress(
              place: SyncPlace.drive,
              events: sync.driveSync(token: session.token),
              retry: () => sync.driveSync(token: session.token),
              onSynced: () {},
            ),
          ),
        )),
      ));
      await VaultClose.settle();
      if (!mounted || (opening?.locked ?? false)) return;
      TopSecretMode.opened(vault);
      await offerBiometric(context);
      if (!mounted || (opening?.locked ?? false)) return;
      await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
        MaterialPageRoute<void>(
            builder: (_) => VaultHomeScreen(libraryDir: widget.libraryDir, vault: vault, tour: TourKind.restored)),
        (_) => false,
      );
    } catch (e) {
      // Which step, by name (owner 2026-11-01: a bare "check the Wi-Fi" told nothing).
      ErrorLog.add('drive-join', errorWord(e));
      if (mounted) setState(() => _error = withCode(l, l.driveFailed, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final account = _account;
    return Scaffold(
      body: StepPage(
        title: l.joinDriveTitle,
        lead: l.joinDriveLead,
        onBack: () => Navigator.of(context).maybePop(),
        actions: [
          if (account == null)
            StepMainButton(
              key: const ValueKey('join-sign-in'),
              icon: Icons.account_circle_rounded,
              label: l.joinSignIn,
              onTap: _signIn,
            )
          else
            StepMainButton(
              key: const ValueKey('join-open'),
              label: l.joinOpen,
              busyLabel: _busy ? l.restoring : null,
              onTap: _busy || (widget.words == null && (_words.text.trim().isEmpty || _password.text.isEmpty)) ? null : _open,
            ),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (account != null) ...[
            Row(children: [
              const Icon(Icons.cloud_done_rounded, size: 20, color: Color(0xFF34A853)),
              const SizedBox(width: 8),
              Expanded(child: Text(account, style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w600))),
            ]),
            if (widget.words == null) ...[
            const SizedBox(height: 16),
            RecoveryKeyInput(
              key: const ValueKey('join-words'),
              controller: _words,
              enabled: !_busy,
              onChanged: () => setState(() => _error = null),
            ),
            const SizedBox(height: 12),
            SecretField(
              key: const ValueKey('join-password'),
              controller: _password,
              enabled: !_busy,
              label: l.backupPasswordLabel,
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) => _open(),
            ),
            ],
          ],
          if (_error != null) StepError(_error!),
        ]),
      ),
    );
  }
}
