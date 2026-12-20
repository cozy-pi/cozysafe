import 'package:flutter/material.dart';

import '../autofill.dart';
import '../biometric.dart';
import '../item_kind.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/entry_row.dart';
import '../widgets/identity.dart';

/// What another app or a web page shows when the person taps "Cozy Safe" at a login field
/// (owner 2026-12-20). Locked first: nothing is listed before Face ID or the fingerprint.
/// Then the logins for that site on top, the others under them, and a search; a tap fills
/// that one login and closes. Android opens this page itself; the iOS and macOS extension
/// draws the same layout natively (an extension's memory is too small for the app).
class AutofillPicker extends StatefulWidget {
  const AutofillPicker({
    super.key,
    required this.host,
    required this.vault,
    required this.logins,
    required this.locked,
    required this.bioKind,
    required this.onUnlock,
    required this.onPick,
    required this.onCancel,
  });

  /// The site or app asking, as the system names it (`github.com`).
  final String host;
  /// Null before the vault opens on Android (which one opens is the fingerprint's).
  final rust.VaultInfo? vault;
  /// The vault's logins, from their summary only: no password is read until one is picked.
  final List<rust.ItemInfo> logins;
  final bool locked;
  final BiometricKind? bioKind;
  final VoidCallback onUnlock;
  final ValueChanged<rust.ItemInfo> onPick;
  final VoidCallback onCancel;

  @override
  State<AutofillPicker> createState() => _AutofillPickerState();
}

class _AutofillPickerState extends State<AutofillPicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leadingWidth: 96,
        leading: TextButton(
          key: const ValueKey('autofill-cancel'),
          onPressed: widget.onCancel,
          child: Text(l.cancel, style: const TextStyle(fontSize: CsType.body)),
        ),
        centerTitle: true,
        title: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Cozy Safe', style: TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
          Text(widget.host, style: TextStyle(fontSize: CsType.footnote, color: c.muted)),
        ]),
      ),
      body: widget.locked ? _locked(context, l, c) : _list(context, l, c),
    );
  }

  Widget _locked(BuildContext context, AppLocalizations l, CsColors c) {
    final finger = widget.bioKind == BiometricKind.fingerprint;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Ui.side),
        child: Column(children: [
          const Spacer(),
          if (widget.vault case final v?)
            VaultBadge(icon: v.icon, color: v.color, size: 72)
          else
            Icon(Icons.lock_rounded, size: 64, color: c.muted),
          const SizedBox(height: 20),
          Text(l.autofillPickTitle(widget.host),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          Text(l.autofillPickBody, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4)),
          const Spacer(flex: 2),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('autofill-unlock'),
              onPressed: widget.onUnlock,
              icon: widget.bioKind == null
                  ? const Icon(Icons.lock_open_rounded)
                  // The button's own text colour, light or dark.
                  : Builder(builder: (context) => BiometricGlyph(kind: widget.bioKind!, size: 22, color: IconTheme.of(context).color)),
              label: Text(finger ? l.autofillUnlockWithFinger : l.autofillUnlockWithFace),
            ),
          ),
          const SizedBox(height: 12),
        ]),
      ),
    );
  }

  Widget _list(BuildContext context, AppLocalizations l, CsColors c) {
    final q = _query.trim().toLowerCase();
    bool shown(rust.ItemInfo i) =>
        q.isEmpty || i.name.toLowerCase().contains(q) || i.account.toLowerCase().contains(q) || i.hosts.any((h) => h.contains(q));
    final logins = widget.logins.where((i) => i.kind == ItemKind.login && i.deletedMs == null && shown(i)).toList();
    final mine = logins.where((i) => hostMatches(widget.host, i.hosts)).toList();
    final others = logins.where((i) => !mine.contains(i)).toList();

    Widget header(String text, {Key? key}) => Padding(
          key: key,
          padding: const EdgeInsetsDirectional.fromSTEB(16, 20, 16, 6),
          child: Text(text, style: TextStyle(color: c.muted, fontSize: CsType.footnote, fontWeight: FontWeight.w600)),
        );

    Widget group(List<rust.ItemInfo> items, String prefix) => Material(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(Ui.groupRadius),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (final (i, it) in items.indexed) ...[
              if (i > 0) Divider(height: 1, indent: 70, color: c.border.withValues(alpha: .6)),
              EntryRow(
                key: ValueKey('$prefix-${it.id}'),
                item: it,
                selected: false,
                selecting: false,
                favorite: false,
                onTap: () => widget.onPick(it),
              ),
            ],
          ]),
        );

    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(Ui.groupSide, 4, Ui.groupSide, 32),
      children: [
        TextField(
          key: const ValueKey('autofill-search'),
          onChanged: (v) => setState(() => _query = v),
          decoration: InputDecoration(prefixIcon: const Icon(Icons.search_rounded), hintText: l.autofillSearch),
        ),
        header(l.autofillForSite(widget.host), key: const ValueKey('autofill-for-site')),
        if (mine.isEmpty)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 16, 4),
            child: Text(l.autofillNoneForSite, style: TextStyle(color: c.muted, fontSize: CsType.subhead)),
          )
        else
          group(mine, 'autofill-match'),
        if (others.isNotEmpty) ...[
          header(l.autofillOthers),
          group(others, 'autofill-other'),
        ],
      ],
    );
  }
}
