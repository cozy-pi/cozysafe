import 'package:flutter/material.dart';

import '../biometric.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/entry_row.dart';
import '../widgets/identity.dart';

/// What opens when the person taps Save on Android's "Save to Cozy Safe?" after signing in
/// somewhere (owner 2026-12-20). Locked first: nothing is written before the fingerprint.
/// Then the login as the site gave it, the name and account can be changed, and Save
/// adds it to the vault. When the vault already has that account for the site, the
/// choice is to update its password or keep both.
class AutofillSave extends StatefulWidget {
  const AutofillSave({
    super.key,
    required this.host,
    required this.account,
    required this.password,
    this.name,
    required this.vault,
    required this.locked,
    required this.bioKind,
    this.existing,
    required this.onUnlock,
    required this.onSave,
    required this.onCancel,
  });

  /// The site or app the login came from (`github.com`).
  final String host;
  final String account;
  final String password;
  /// The app's own name when the login came from an app; else one is made from [host].
  final String? name;
  /// Null before the vault opens (which one opens is the fingerprint's).
  final rust.VaultInfo? vault;
  final bool locked;
  final BiometricKind? bioKind;
  /// The login already saved for this site and account, if there is one.
  final rust.ItemInfo? existing;
  final VoidCallback onUnlock;
  /// Save: [update] changes [existing]'s password, else a new login is added.
  final void Function({required String name, required String account, required bool update}) onSave;
  final VoidCallback onCancel;

  @override
  State<AutofillSave> createState() => _AutofillSaveState();
}

class _AutofillSaveState extends State<AutofillSave> {
  late final _name = TextEditingController(text: widget.name ?? _niceName(widget.host));
  late final _account = TextEditingController(text: widget.account);
  bool _shown = false;

  /// `github.com` → `GitHub`-like: the site's name without www. and the ending.
  static String _niceName(String host) {
    final parts = host.replaceFirst(RegExp(r'^www\.'), '').split('.');
    final main = parts.length >= 2 ? parts[parts.length - 2] : parts.first;
    return main.isEmpty ? host : main[0].toUpperCase() + main.substring(1);
  }

  @override
  void dispose() {
    _name.dispose();
    _account.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leadingWidth: 96,
        leading: TextButton(
          key: const ValueKey('autofill-save-cancel'),
          onPressed: widget.onCancel,
          child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body)),
        ),
        centerTitle: true,
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(l.autofillSaveTitle, style: const TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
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
          Text(l.autofillSaveLockedTitle(widget.host),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(l.autofillSaveLockedBody, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4)),
          const Spacer(flex: 2),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('autofill-save-unlock'),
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
    return SafeArea(
      child: Column(children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsetsDirectional.fromSTEB(Ui.groupSide, 4, Ui.groupSide, 24),
            children: [
              // Where it goes: the vault the fingerprint opened.
              if (vault != null)
                Padding(
                  key: const ValueKey('autofill-save-vault'),
                  padding: const EdgeInsetsDirectional.fromSTEB(4, 8, 4, 0),
                  child: Row(children: [
                    VaultBadge(icon: vault.icon, color: vault.color, size: 28),
                    const SizedBox(width: 10),
                    Expanded(child: Text(l.autofillSaveIn, style: TextStyle(color: c.muted, fontSize: CsType.subhead))),
                  ]),
                ),
              if (existing != null) ...[
                // Already there: the person sees which one before choosing.
                Container(
                  key: const ValueKey('autofill-save-exists'),
                  margin: const EdgeInsets.only(top: 16),
                  padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 14, 12),
                  decoration: BoxDecoration(
                    color: Theme.of(context).cardColor,
                    borderRadius: BorderRadius.circular(Ui.groupRadius),
                  ),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(Icons.info_rounded, color: c.muted, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(l.autofillSaveExists(existing.account, widget.host),
                          style: const TextStyle(fontSize: CsType.subhead, height: 1.35)),
                    ),
                  ]),
                ),
                label(l.autofillSaveSaved),
                Material(
                  color: Theme.of(context).cardColor,
                  borderRadius: BorderRadius.circular(Ui.groupRadius),
                  clipBehavior: Clip.antiAlias,
                  child: EntryRow(item: existing, selected: false, selecting: false, favorite: false, onTap: () {}),
                ),
              ] else ...[
                label(l.entryName),
                TextField(key: const ValueKey('autofill-save-name'), controller: _name),
                label(l.entryAccount),
                TextField(key: const ValueKey('autofill-save-account'), controller: _account),
              ],
              label(existing != null ? l.autofillSaveNewPassword : l.password),
              InputDecorator(
                decoration: InputDecoration(
                  suffixIcon: IconButton(
                    key: const ValueKey('autofill-save-show'),
                    tooltip: _shown ? l.hidePassword : l.showPassword,
                    icon: Icon(_shown ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                    onPressed: () => setState(() => _shown = !_shown),
                  ),
                ),
                child: Text(_shown ? widget.password : '•' * widget.password.length.clamp(8, 16),
                    style: const TextStyle(fontSize: CsType.body, fontFamily: 'monospace')),
              ),
              if (existing == null) ...[
                label(l.entryWebsites),
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 0),
                  child: Text(widget.host, key: const ValueKey('autofill-save-site'), style: const TextStyle(fontSize: CsType.body)),
                ),
              ],
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(Ui.side, 8, Ui.side, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            FilledButton(
              key: const ValueKey('autofill-save-go'),
              onPressed: () => widget.onSave(name: _name.text.trim(), account: _account.text.trim(), update: existing != null),
              child: Text(existing != null ? l.autofillSaveUpdate : l.save),
            ),
            if (existing != null)
              TextButton(
                key: const ValueKey('autofill-save-new'),
                onPressed: () => widget.onSave(name: _name.text.trim(), account: _account.text.trim(), update: false),
                child: Text(l.autofillSaveAsNew),
              ),
          ]),
        ),
      ]),
    );
  }
}
