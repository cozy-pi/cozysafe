import 'package:flutter/material.dart';
import '../widgets/steps.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../lock_resume.dart';
import '../password_tries.dart';
import '../secret_key_store.dart';
import '../src/rust/api/vault.dart' as rust;
import '../widgets/secret.dart';
import '../widgets/password_strength.dart';
import 'common.dart';
import 'emergency_kit.dart';
import '../widgets/readable.dart';

/// The backup password, set when it is needed (first backup, or the nudge in the
/// vault) and changed the same way. It is typed again once so it is really known (no
/// "Suggest a password": the owner removed it 2026-10-29, a password should be one's own). The first time, the Emergency
/// Kit follows. Pops with the updated vault info.
class BackupPasswordScreen extends StatefulWidget {
  const BackupPasswordScreen({super.key, required this.libraryDir, required this.change});

  final String libraryDir;
  /// The vault already has a password (this changes it; no Emergency Kit step).
  final bool change;

  @override
  State<BackupPasswordScreen> createState() => _BackupPasswordScreenState();
}

class _BackupPasswordScreenState extends State<BackupPasswordScreen> with VaultLockAware {
  final _pw = TextEditingController();
  final _again = TextEditingController();
  /// The open vault (ADR 0008): its code names the password in the system's password
  /// manager, which updates it on save. Nothing for a Top secret vault.
  late final _vault = rust.openVaultInfo();
  late final _account = TextEditingController(text: 'Cozy Safe ${_vault?.code ?? ''}');
  bool get _autofill => _vault != null && _vault.code.isNotEmpty && !_vault.topSecret;
  bool _busy = false;
  String? _error;

  /// The page stays under the lock; what was typed on it does not.
  @override
  void vaultLocking() => setState(() {
        _pw.clear();
        _again.clear();
        _error = null;
      });

  @override
  void dispose() {
    _pw.dispose();
    _again.dispose();
    _account.dispose();
    super.dispose();
  }

  void _changed() => setState(() => _error = null);

  /// Long enough, not a common password, hard to guess or four words (PasswordStrength).
  bool get _ready => !_busy && PasswordStrength.acceptable(_pw.text) && _pw.text == _again.text;

  Future<void> _save() async {
    final l = AppLocalizations.of(context);
    setState(() => _busy = true);
    try {
      // It may not be another vault's here, and saying so is a try at that one's.
      if (PinStore.vaultsHere().length > 1) {
        final wait = await PasswordTries.take(l);
        if (!mounted) return;
        if (wait != null) return setState(() => _error = wait);
      }
      final info = await rust.setPassword(dir: widget.libraryDir, password: _pw.text);
      // Before the fields empty: the password manager keeps what they hold now.
      TextInput.finishAutofillContext(shouldSave: _autofill);
      _pw.clear();
      _again.clear();
      if (!mounted) return;
      if (!widget.change) {
        final key = await SecretKeyStore.readOpen();
        if (key != null && mounted) {
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (kitContext) => Readable(child: EmergencyKitScreen(
              keyText: rust.secretKeyText(key: key),
              confirm: true,
              onDone: () => Navigator.of(kitContext).pop(),
            )),
          ));
        }
      }
      if (mounted) Navigator.of(context).pop(info);
    } on rust.VaultError catch (e) {
      if (mounted) setState(() => _error = vaultErrorText(l, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      body: AutofillGroup(
        onDisposeAction: AutofillContextAction.cancel,
        child: StepPage(
        title: widget.change ? l.changePasswordTitle : l.backupPasswordTitle,
        onBack: () => Navigator.of(context).maybePop(),
        actions: [
          StepMainButton(
            key: const ValueKey('backup-password-save'),
            label: l.save,
            busyLabel: _busy ? l.saving : null,
            onTap: _ready ? _save : null,
          ),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // The account the password manager keeps it under, never shown.
          if (_autofill)
            Offstage(
              child: ExcludeSemantics(
                child: TextField(controller: _account, autofillHints: const [AutofillHints.username], enableInteractiveSelection: false),
              ),
            ),
          SecretField(
            controller: _pw,
            enabled: !_busy,
            label: l.password,
            autofillHints: _autofill ? const [AutofillHints.newPassword] : null,
            onChanged: (_) => _changed(),
          ),
          const SizedBox(height: 8),
          PasswordStrength(password: _pw.text),
          const SizedBox(height: 12),
          SecretField(
            controller: _again,
            enabled: !_busy,
            label: l.typeAgain,
            autofillHints: _autofill ? const [AutofillHints.newPassword] : null,
            errorText: _again.text.isNotEmpty && _again.text != _pw.text ? l.passwordsDiffer : null,
            onChanged: (_) => setState(() {}),
          ),
          if (_error != null) StepError(_error!),
        ]),
      ),
      ),
    );
  }
}
