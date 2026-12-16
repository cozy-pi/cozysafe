import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import '../widgets/steps.dart';
import '../widgets/ask.dart';

import '../biometric.dart';
import '../debug_log.dart';
import '../l10n/app_localizations.dart';
import '../open_guard.dart';
import '../password_tries.dart';
import '../secret_key_store.dart';
import '../src/rust/api/run.dart' as run_api;
import '../src/rust/api/vault.dart' as rust;
import '../sync/drive_join.dart';
import '../sync/drive.dart' show driveOffered;
import '../sync/invite_page.dart';
import '../theme.dart';
import '../widgets/secret.dart';
import '../widgets/words_input.dart';
import '../widgets/toast.dart';
import 'common.dart';
import 'new_vault.dart';
import 'restore.dart';
import 'unlock.dart';
import 'tour.dart' show TourKind;
import 'vault_home.dart';
import 'welcome.dart';
import '../widgets/readable.dart';
import '../test_login.dart';
import '../top_secret_mode.dart';
import '../vault_close.dart';
import 'top_secret_page.dart' show restartForMode;

/// Where a restored vault goes: this device's library while it holds no vault, otherwise
/// a new library beside it, for the vault's own 24 words (api/run.rs).
String restoreTarget(String libraryDir) =>
    rust.libraryHasVaults(dir: libraryDir) ? (run_api.newLibraryDir() ?? libraryDir) : libraryDir;

/// For a vault just restored into [target], beside others: null when none of them opens
/// with its `password`; else what stops the restore: the same vault is here already, or
/// another vault uses that password (the password picks the vault, so only one of the two
/// would ever open). Asked only once the restored vault itself opened with that password,
/// and each time it costs a try at the passwords here ([PasswordTries]).
Future<String?> restoreClash(AppLocalizations l, String target, String words, String password) async {
  final wait = await PasswordTries.take(l);
  if (wait != null) return wait;
  final clash = await rust.passwordClash(dir: target, words: words, password: password);
  return switch (clash) {
    rust.PasswordClash.free => null,
    rust.PasswordClash.sameVault => '${l.restoreAlreadyHere} ${l.restoreAlreadyHereLead}',
    rust.PasswordClash.otherVault => l.errorPasswordInUse,
  };
}

/// Take back what a stopped restore put on this device, its words too (their copy in the
/// cloud, if any, stays: it was there before).
Future<void> dropRestored(String target) async {
  try {
    await rust.discardRestored(dir: target);
    await SecretKeyStore.delete(target, true);
  } catch (e) {
    DebugLog.add('restore: not taken back: $e');
  }
}

/// The vault is open here and its words kept: offer Face ID, go in.
Future<void> openRestored(BuildContext context, String libraryDir, rust.VaultInfo vault) async {
  final opening = OpenGuard.opened();
  await VaultClose.settle();
  TopSecretMode.opened(vault);
  if (!context.mounted || opening.locked) return;
  // The question failing (a fingerprint error) must not keep the person out of the vault.
  try {
    await offerBiometric(context);
  } catch (e) {
    DebugLog.add('restore: biometric offer failed: $e');
  }
  if (!context.mounted || opening.locked) return;
  await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
    MaterialPageRoute<void>(builder: (_) => VaultHomeScreen(libraryDir: libraryDir, vault: vault, tour: TourKind.restored)),
    (_) => false,
  );
}

/// Restore, step 1 (owner 2026-11-01: the source first): where the vault is, all choices
/// alike (none lit up). Another device: scan its code, then the password only. Google Drive or a backup file:
/// the 24 words and the password, then it goes. Works on a device that holds vaults too
/// (the restored one gets a library of its own).
class RestorePickScreen extends StatefulWidget {
  const RestorePickScreen({super.key, required this.libraryDir, this.offerNew = true});
  final String libraryDir;

  /// "Not kept anywhere else?", which leads to a new vault. Not from the lock screen: a
  /// vault is here already, and making another is not offered there.
  final bool offerNew;

  /// For the mockup renders: offer Google Drive on any platform.
  static bool debugDrive = false;

  @override
  State<RestorePickScreen> createState() => _RestorePickScreenState();
}

class _RestorePickScreenState extends State<RestorePickScreen> {
  /// The file first (owner 2026-11-01: the source before the secrets, as for another
  /// device), then the words and the password.
  Future<void> _file() async {
    final file = await openFile();
    if (file == null || !mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Readable(child: RestoreKeysScreen(libraryDir: widget.libraryDir, filePath: file.path, fileName: file.name)),
    ));
  }

  Future<void> _nothingLeft() async {
    final l = AppLocalizations.of(context);
    final fresh = await askCard<bool>(
      context,
      title: l.restoreNoneTitle,
      body: l.restoreNoneBody,
      actions: [
        AskAction.main(l.welcomeNew, true, key: const ValueKey('restore-none-new')),
        AskAction.quiet(l.cancel, false),
      ],
    );
    if (fresh != true || !mounted) return;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Readable(child: NewVaultScreen(libraryDir: widget.libraryDir, first: !rust.hasVaults(dir: widget.libraryDir))),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ChoicePage(
      title: l.welcomeRestore,
      lead: l.restoreChooseLead,
      back: true,
      choices: [
        BigChoice(
          key: const ValueKey('restore-device'),
          icon: Icons.devices_rounded,
          title: l.restoreFromDevice,
          note: l.restoreFromDeviceInviteAt(oldDevicePath(l, invite: true)),
          // The old device: Sync → Local network → Set up a new device (ADR 0003, 11).
          onTap: () async {
            final vault = await restoreByCode(context, libraryDir: widget.libraryDir, dir: restoreTarget(widget.libraryDir));
            if (vault != null && context.mounted) await openRestored(context, widget.libraryDir, vault);
          },
        ),
        // Where Drive sync is offered (phones; computers with the desktop client).
        if (RestorePickScreen.debugDrive || driveOffered)
          BigChoice(
            key: const ValueKey('restore-drive'),
            icon: Icons.cloud_download_rounded,
            title: l.restoreFromDrive,
            note: l.restoreFromDriveNote,
            // Signed in first, then the words and the password, on that page.
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => Readable(child: DriveJoinScreen(libraryDir: widget.libraryDir)),
            )),
          ),
        BigChoice(
          key: const ValueKey('restore-file'),
          icon: Icons.insert_drive_file_rounded,
          title: l.restoreFromFile,
          note: l.restoreFromFileNote,
          onTap: _file,
        ),
        if (widget.offerNew)
          TextButton(
            key: const ValueKey('restore-none'),
            onPressed: _nothingLeft,
            child: Text(l.restoreNoneLink),
          ),
      ],
    );
  }
}

/// Restore from a backup file, once it is chosen: the two secrets, pasted or typed; then
/// it goes.
class RestoreKeysScreen extends StatefulWidget {
  const RestoreKeysScreen({super.key, required this.libraryDir, required this.filePath, required this.fileName});
  final String libraryDir;
  final String filePath;
  /// Shown, so the person sees which file.
  final String fileName;

  @override
  State<RestoreKeysScreen> createState() => _RestoreKeysScreenState();
}

class _RestoreKeysScreenState extends State<RestoreKeysScreen> {
  final _words = TextEditingController();
  final _password = TextEditingController();
  String? _error;
  bool _busy = false;
  /// The words came from the iCloud Keychain or Block Store (the old phone kept them).
  bool _found = false;

  /// The person asks for the set kept in the cloud, and picks it when there are several.
  Future<void> _fromCloud() async {
    final picked = await pickCloudWords(context);
    if (picked == null || !mounted) return;
    setState(() {
      _words.text = rust.secretKeyText(key: picked.key);
      _found = true;
      _error = null;
    });
  }

  @override
  void dispose() {
    _words.dispose();
    _password.clear();
    _password.dispose();
    super.dispose();
  }

  void _next() {
    // Enter in the password field while a restore is under way must not start another.
    if (_busy) return;
    final l = AppLocalizations.of(context);
    if (rust.parseSecretKey(text: _words.text) == null) {
      setState(() => _error = l.secretKeyTypo);
      return;
    }
    _fromFile();
  }

  Future<void> _fromFile() async {
    final l = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      final others = rust.hasVaults(dir: widget.libraryDir);
      if (others) {
        if (await PasswordTries.waiting(l) case final wait?) {
          if (mounted) setState(() => _error = wait);
          return;
        }
      }
      final target = restoreTarget(widget.libraryDir);
      await rust.importBackup(path: widget.filePath, dir: target);
      final key = Uint8List.fromList(rust.parseSecretKey(text: _words.text)!);
      if (!mounted) return;
      if (!rust.secretKeyFits(dir: target, key: key)) {
        // The file is in; these words are not its own. Ask for them again.
        await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => Readable(child: RestoreScreen(libraryDir: widget.libraryDir))),
          (_) => false,
        );
        return;
      }
      await SecretKeyStore.write(key, target);
      rust.setSecretKey(dir: target, key: key);
      // With its own password only: another one is never tried on the vaults here.
      final opens = !others || await rust.libraryOpensWith(dir: target, password: _password.text);
      if (others && opens) {
        final clash = await restoreClash(l, target, _words.text, _password.text);
        if (clash != null) {
          await dropRestored(target);
          if (mounted) setState(() => _error = clash);
          return;
        }
      }
      final vault = opens ? await rust.unlock(dir: target, password: _password.text) : null;
      if (vault != null) await TestLogin.noteUnlocked(vault, _password.text);
      if (!mounted) return;
      if (vault == null) {
        // Right words, another password: the unlock screen asks for it, and is told why
        // it is there (it used to appear without a word, as if the restore had failed).
        showToast(context, l.restoredEnterPassword, icon: Icons.check_rounded);
        await Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
          MaterialPageRoute<void>(builder: (_) => UnlockScreen(libraryDir: widget.libraryDir)),
          (_) => false,
        );
        return;
      }
      await openRestored(context, widget.libraryDir, vault);
    } on rust.VaultError catch (e) {
      // Restored, but a Top secret vault cannot open after an everyday one in this run.
      if (e == rust.VaultError.restartForMode && mounted) return restartForMode(context);
      if (mounted) showToast(context, vaultErrorText(l, e));
    } catch (e) {
      if (mounted) showToast(context, withCode(l, l.errorBadBackup, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Scaffold(
      body: StepPage(
        title: l.restoreFromFile,
        lead: l.restoreKeysLead,
        onBack: () => Navigator.of(context).maybePop(),
        actions: [
          StepMainButton(
            key: const ValueKey('restore-next'),
            label: l.restoreContinue,
            busyLabel: _busy ? l.restoring : null,
            onTap: _busy || _words.text.trim().isEmpty || _password.text.isEmpty ? null : _next,
          ),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Icon(Icons.insert_drive_file_rounded, size: 18, color: c.muted),
            const SizedBox(width: 6),
            Expanded(child: Text(widget.fileName, key: const ValueKey('restore-file-name'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w600))),
          ]),
          const SizedBox(height: 16),
          RecoveryKeyInput(
            key: const ValueKey('restore-words'),
            controller: _words,
            cloud: cloudWordsAction(found: _found, onTap: _busy ? null : _fromCloud),
            onChanged: () => setState(() => _error = null),
          ),
          if (_found) const CloudWordsFound(),
          const SizedBox(height: 12),
          SecretField(
            key: const ValueKey('restore-password'),
            controller: _password,
            label: l.backupPasswordLabel,
            onChanged: (_) => setState(() => _error = null),
            onSubmitted: (_) => _next(),
          ),
          if (_error != null) StepError(_error!),
        ]),
      ),
    );
  }
}
