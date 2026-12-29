import 'package:flutter/material.dart';

import '../biometric.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/entry_row.dart';
import '../widgets/identity.dart';

/// What opens when a site asks to make a passkey and the person picks Cozy Safe (iOS 17+,
/// Android 14+). Locked first: no key is made before Face ID or the fingerprint. Then
/// where it goes: onto the login already saved for that site and account (the default),
/// or as a login of its own. The key is made and kept in the vault by Rust; the app
/// never shows it.
class PasskeySave extends StatefulWidget {
  const PasskeySave({
    super.key,
    required this.host,
    required this.account,
    required this.vault,
    required this.locked,
    required this.bioKind,
    this.existing,
    required this.onUnlock,
    required this.onSave,
    required this.onCancel,
  });

  /// The site asking (`github.com`).
  final String host;
  /// The account name the site gave.
  final String account;
  /// Null before the vault opens.
  final rust.VaultInfo? vault;
  final bool locked;
  final BiometricKind? bioKind;
  /// The login already saved for this site and account, if there is one.
  final rust.ItemInfo? existing;
  final VoidCallback onUnlock;
  /// Save: [attach] puts the passkey on [existing], else a new login is added.
  final void Function({required bool attach}) onSave;
  final VoidCallback onCancel;

  @override
  State<PasskeySave> createState() => _PasskeySaveState();
}

class _PasskeySaveState extends State<PasskeySave> {
  late bool _attach = widget.existing != null;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leadingWidth: 96,
        leading: TextButton(
          key: const ValueKey('passkey-save-cancel'),
          onPressed: widget.onCancel,
          child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body)),
        ),
        centerTitle: true,
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(l.passkeySaveTitle, style: const TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
          Text(widget.host, style: TextStyle(fontSize: CsType.footnote, color: c.muted)),
        ]),
      ),
      body: widget.locked ? _locked(context, l, c) : _form(context, l, c),
    );
  }

  Widget _locked(BuildContext context, AppLocalizations l, CsColors c) {
    final finger = widget.bioKind == BiometricKind.fingerprint;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Ui.side),
        child: Column(children: [
          const Spacer(),
          Icon(Icons.lock_rounded, size: 64, color: c.muted),
          const SizedBox(height: 20),
          Text(l.passkeySaveLockedTitle(widget.host),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(l.passkeySaveLockedBody, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4)),
          const Spacer(flex: 2),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('passkey-save-unlock'),
              onPressed: widget.onUnlock,
              icon: widget.bioKind == null
                  ? const Icon(Icons.lock_open_rounded)
                  : Builder(builder: (context) => BiometricGlyph(kind: widget.bioKind!, size: 22, color: IconTheme.of(context).color)),
              label: Text(finger ? l.autofillUnlockWithFinger : l.autofillUnlockWithFace),
            ),
          ),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  Widget _form(BuildContext context, AppLocalizations l, CsColors c) {
    final vault = widget.vault;
    final existing = widget.existing;
    Widget label(String text) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 18, 4, 6),
          child: Text(text, style: TextStyle(color: c.muted, fontSize: CsType.footnote, fontWeight: FontWeight.w600)),
        );
    Widget card(Widget child, {Key? key}) => Material(
          key: key,
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(Ui.groupRadius),
          clipBehavior: Clip.antiAlias,
          child: child,
        );
    Widget choice(bool attach, String title, {Widget? below}) => InkWell(
          key: ValueKey(attach ? 'passkey-save-attach' : 'passkey-save-new'),
          onTap: () => setState(() => _attach = attach),
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(_attach == attach ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded,
                    color: _attach == attach ? Theme.of(context).colorScheme.primary : c.muted),
                const SizedBox(width: 10),
                Expanded(child: Text(title, style: const TextStyle(fontSize: CsType.body))),
              ]),
              if (below != null) Padding(padding: const EdgeInsetsDirectional.only(start: 24, top: 6), child: below),
            ]),
          ),
        );
    return SafeArea(
      child: Column(children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(Ui.groupSide, 4, Ui.groupSide, 24),
            children: [
              if (vault != null)
                Padding(
                  key: const ValueKey('passkey-save-vault'),
                  padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 4, 0),
                  child: Row(children: [
                    VaultBadge(icon: vault.icon, color: vault.color, size: 28),
                    const SizedBox(width: 10),
                    Expanded(child: Text(l.autofillSaveIn, style: TextStyle(color: c.muted, fontSize: CsType.subhead))),
                  ]),
                ),
              // What it is, in plain words.
              Padding(
                padding: const EdgeInsets.only(top: 16),
                child: card(
                  key: const ValueKey('passkey-save-what'),
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 14, 14),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(Icons.vpn_key_rounded, size: 28, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(widget.account.isEmpty ? widget.host : widget.account,
                              style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text(l.passkeySaveWhat(widget.host),
                              style: TextStyle(fontSize: CsType.subhead, color: c.muted, height: 1.35)),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ),
              if (existing != null) ...[
                label(l.passkeySaveWhere),
                card(Column(children: [
                  choice(
                    true,
                    l.passkeySaveAttach,
                    below: EntryRow(item: existing, selected: false, selecting: false, favorite: false, onTap: () => setState(() => _attach = true)),
                  ),
                  Divider(height: 1, indent: 48, color: c.border.withValues(alpha: .6)),
                  choice(false, l.passkeySaveSeparate),
                ])),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Ui.side, 8, Ui.side, 12),
          child: FilledButton(
            key: const ValueKey('passkey-save-go'),
            onPressed: () => widget.onSave(attach: existing != null && _attach),
            child: Text(l.passkeySaveGo),
          ),
        ),
      ]),
    );
  }
}
