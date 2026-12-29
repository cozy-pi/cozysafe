import 'package:flutter/material.dart';

import '../autofill.dart';
import '../biometric.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/cs_switch.dart';
import 'settings.dart' show SettingsGroup, SettingsHue, SettingsRow;
import '../widgets/guide_text.dart';

/// Settings → Fill passwords (owner 2026-12-20): whether the device lists Cozy Safe as a
/// password provider, how to turn it on, and what this vault offers. The system owns the
/// switch itself; this page reads it again each time the app comes back.
class AutofillPage extends StatefulWidget {
  const AutofillPage({super.key, required this.vault, required this.bioKind});

  final rust.VaultInfo vault;
  final BiometricKind? bioKind;

  @override
  State<AutofillPage> createState() => _AutofillPageState();
}

class _AutofillPageState extends State<AutofillPage> with WidgetsBindingObserver {
  bool? _on;
  late bool _vaultOn = Autofill.vaultOn(widget.vault.id);
  bool _hints = Autofill.keyboardHints;
  bool _offerSave = Autofill.offerSave;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _read();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the device's settings: it may have been turned on there.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _read();
  }

  Future<void> _read() async {
    final on = await Autofill.enabled();
    if (mounted) setState(() => _on = on);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final android = Autofill.android;
    final on = _on ?? false;
    final unlock = widget.bioKind == BiometricKind.fingerprint ? l.autofillUnlockFinger : l.autofillUnlockFace;

    Widget note(String text, {Key? key}) => Padding(
          key: key,
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 0),
          child: GuideText(text, style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.4)),
        );

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(Ui.groupSide, 8, Ui.groupSide, 32),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(l.autofillLead, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4)),
        ),
        // 1. On or off, from the device's own settings.
        SettingsGroup(rows: [
          SettingsRow(
            key: const ValueKey('autofill-state'),
            icon: on ? Icons.check_rounded : Icons.power_settings_new_rounded,
            color: on ? SettingsHue.green : SettingsHue.grey,
            title: l.autofillState,
            value: _on == null ? '…' : (on ? l.autofillOn : l.autofillOff),
            chevron: false,
          ),
        ]),
        note(l.autofillPasskeyNote(android ? 'Android 14' : 'iOS 17'), key: const ValueKey('autofill-passkey-note')),
        if (!on) ...[
          const SizedBox(height: 16),
          FilledButton(
            key: const ValueKey('autofill-open'),
            onPressed: Autofill.openSettings,
            child: Text(android ? l.autofillTurnOnAndroid : l.autofillTurnOn),
          ),
          // The steps, as the device names them.
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 28, 4, 8),
            child: Text(l.autofillHowTitle, style: const TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
          ),
          for (final (i, step) in (android
                  ? [l.autofillStepAndroid1, l.autofillStepAndroid2, l.autofillStepAndroid3, l.autofillChromeNote]
                  : [l.autofillStepIos1, l.autofillStepIos2, l.autofillStepIos3])
              .indexed)
            Padding(
              key: ValueKey('autofill-step-$i'),
              padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 24, child: Text('${i + 1}.', style: const TextStyle(fontSize: CsType.body))),
                Expanded(child: GuideText(step, style: const TextStyle(fontSize: CsType.body, height: 1.35))),
              ]),
            ),
        ] else ...[
          // 2. What this vault offers.
          SettingsGroup(rows: [
            SettingsRow(
              key: const ValueKey('autofill-vault'),
              icon: Icons.key_rounded,
              color: SettingsHue.orange,
              title: l.autofillThisVault,
              trailing: CsSwitch(
                value: _vaultOn,
                onChanged: (v) {
                  setState(() => _vaultOn = v);
                  Autofill.setVaultOn(widget.vault.id, v);
                  Autofill.syncHints(widget.vault.id);
                },
              ),
            ),
            if (android)
              SettingsRow(
                key: const ValueKey('autofill-save-offer'),
                icon: Icons.save_alt_rounded,
                color: SettingsHue.blue,
                title: l.autofillSaveOffer,
                trailing: CsSwitch(
                  value: _offerSave,
                  onChanged: (v) {
                    setState(() => _offerSave = v);
                    Autofill.offerSave = v;
                  },
                ),
              ),
            if (!android)
              SettingsRow(
                key: const ValueKey('autofill-hints'),
                icon: Icons.keyboard_rounded,
                color: SettingsHue.blue,
                title: l.autofillHints,
                trailing: CsSwitch(
                  value: _hints,
                  onChanged: (v) {
                    setState(() => _hints = v);
                    Autofill.keyboardHints = v;
                    Autofill.syncHints(widget.vault.id);
                  },
                ),
              ),
          ]),
          if (!android) note(l.autofillHintsNote, key: const ValueKey('autofill-hints-note')),
          if (android) note(l.autofillSaveOfferNote, key: const ValueKey('autofill-save-offer-note')),
          // Chrome 135+ fills from another service only once this is on in Chrome itself.
          if (android) note(l.autofillChromeNote, key: const ValueKey('autofill-chrome-note')),
        ],
        // 3. What keeps it safe, always said.
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 28, 4, 8),
          child: Text(l.autofillSafeTitle, style: const TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
        ),
        for (final (i, line) in [unlock, l.autofillSafePick, l.autofillSafeVault].indexed)
          Padding(
            key: ValueKey('autofill-safe-$i'),
            padding: const EdgeInsetsDirectional.fromSTEB(4, 6, 4, 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsetsDirectional.only(top: 2, end: 10),
                child: Icon([Icons.lock_rounded, Icons.touch_app_rounded, Icons.shield_rounded][i], size: 20, color: c.muted),
              ),
              Expanded(child: Text(line, style: const TextStyle(fontSize: CsType.body, height: 1.35))),
            ]),
          ),
      ],
    );
  }
}
