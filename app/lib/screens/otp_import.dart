import 'package:flutter/material.dart';

import '../entries/entry.dart';
import '../entries/migration.dart';
import '../entries/qr.dart';
import '../entries/totp.dart';
import '../item_kind.dart';
import '../l10n/app_localizations.dart';
import '../lock_resume.dart';
import '../platform.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/entry_row.dart';
import '../widgets/steps.dart';
import '../widgets/symbols.dart';
import '../widgets/toast.dart';
import '../widgets/vault_bar.dart' show entryKindColor;
import 'common.dart';
import 'entry_page.dart' show EntryGroup;

/// Moving codes from Google Authenticator (owner 2026-12-03: import first): its
/// "Transfer accounts" QR codes, read with the same camera and photo reader as one setup
/// code ([QrCode]), each account a one-time code item. Many accounts come as several QR
/// codes: after each, the next one is asked for. Accounts already in the vault (same
/// service and account) start unticked. Pops how many were added.
///
/// The codes live only in this page's memory, and leave it when the vault locks.
class OtpImportScreen extends StatefulWidget {
  const OtpImportScreen({super.key, required this.items, this.tagId, this.first});

  /// The vault's items, to see which accounts it has already.
  final List<rust.ItemInfo> items;
  /// New items carry this group (the one open in the vault).
  final String? tagId;
  /// A QR code already read (scanned from the one-time code step): its list at once.
  final Migration? first;

  @override
  State<OtpImportScreen> createState() => _OtpImportScreenState();
}

class _OtpImportScreenState extends State<OtpImportScreen> with VaultLockAware {
  Migration? _batch;
  /// Ticked rows of [_batch], by position.
  final _picked = <int>{};
  /// Service and account of what the vault holds, and of what this page added.
  late final Set<String> _have = {
    for (final it in widget.items)
      if (it.kind == ItemKind.otp && it.deletedMs == null) _keyOf(it.name, it.account),
  };
  int _added = 0;
  /// The QR codes added so far, by their place in the export.
  final _doneBatches = <int>{};
  /// How many QR codes the export is (1 until one is read).
  int _total = 1;
  String? _problem;
  bool _busy = false;

  static String _keyOf(String service, String account) => '${service.trim().toLowerCase()}\n${account.trim().toLowerCase()}';

  String _nameOf(Totp t, AppLocalizations l) =>
      t.issuer.isNotEmpty ? t.issuer : (t.account.isNotEmpty ? t.account : entryKindLabel(l, ItemKind.otp));

  bool _already(Totp t, AppLocalizations l) => _have.contains(_keyOf(_nameOf(t, l), t.account));

  @override
  void initState() {
    super.initState();
    final first = widget.first;
    if (first != null) WidgetsBinding.instance.addPostFrameCallback((_) => _take(first));
  }

  @override
  void vaultLocking() {
    // The secrets leave the screen with the page.
    _batch = null;
    _picked.clear();
    if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop(_added);
  }

  bool get _here => mounted && !vaultLock.locked && (ModalRoute.of(context)?.isCurrent ?? false);

  void _take(Migration m) {
    if (!_here) return;
    final l = AppLocalizations.of(context);
    setState(() {
      _problem = null;
      _batch = m;
      _total = m.batchSize;
      _picked
        ..clear()
        ..addAll([for (final (i, t) in m.codes.indexed) if (!_already(t, l)) i]);
    });
  }

  void _result(QrResult? r) {
    if (r == null || !_here) return;
    final l = AppLocalizations.of(context);
    switch (r) {
      case QrMigration(:final migration):
        _take(migration);
      case QrTotp(:final totp):
        // One setup code: a list of one.
        _take(Migration(codes: [totp]));
      case QrNotTotp():
        setState(() => _problem = l.importGaNotExport);
      case QrNone():
        setState(() => _problem = l.qrNone);
      case QrNoCamera():
        setState(() => _problem = l.qrCameraFailed);
    }
  }

  Future<void> _scan() async {
    setState(() => _problem = null);
    QrResult? r;
    try {
      r = await QrCode.scan(context);
    } catch (_) {
      r = const QrNoCamera();
    }
    _result(r);
  }

  Future<void> _fromPhoto() async {
    setState(() => _problem = null);
    QrResult? r;
    try {
      r = await QrCode.readPhoto();
    } catch (_) {
      r = const QrNone();
    }
    _result(r);
  }

  Future<void> _add() async {
    final batch = _batch;
    if (batch == null || _busy) return;
    final l = AppLocalizations.of(context);
    setState(() => _busy = true);
    var added = 0;
    var failed = false;
    try {
      for (final i in _picked.toList()..sort()) {
        if (vaultLock.locked) break;
        final t = batch.codes[i];
        final e = Entry(ItemKind.otp)
          ..issuer = t.issuer
          ..account = t.account
          ..totp = t;
        final name = _nameOf(t, l);
        final saved = await rust.addEntry(kind: ItemKind.otp, name: name, json: e.encode(), createdMs: nowMs());
        final tagId = widget.tagId;
        if (tagId != null) await rust.setTag(itemIds: [saved.id], tagId: tagId, tagged: true);
        _have.add(_keyOf(name, t.account));
        added++;
      }
    } on rust.VaultError catch (e) {
      failed = true;
      if (mounted) showToast(context, vaultErrorText(l, e), icon: Icons.error_outline_rounded);
    } catch (e) {
      failed = true;
      if (mounted) showToast(context, withCode(l, l.errorStorage, e), icon: Icons.error_outline_rounded);
    }
    _added += added;
    if (!mounted) return;
    // A save that failed: the list stays, what was added unticked, to try again.
    if (failed) {
      setState(() {
        _busy = false;
        _picked.removeWhere((i) => _already(batch.codes[i], l));
      });
      return;
    }
    setState(() {
      _busy = false;
      _doneBatches.add(batch.batchIndex);
    });
    if (vaultLock.locked) return;
    // More QR codes in this export: ask for the next; otherwise done.
    if (_doneBatches.length < batch.batchSize) {
      setState(() {
        _batch = null;
        _picked.clear();
      });
    } else {
      if (_added > 0) showToast(context, l.importGaAdded(_added), icon: Icons.check_circle_rounded);
      Navigator.of(context).pop(_added);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final batch = _batch;
    final page = batch == null ? _guide(l) : _list(l, batch);
    return PopScope(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {},
      child: Scaffold(body: page),
    );
  }

  /// How to get the QR code out of Google Authenticator, then the ways to read it. After
  /// a first QR code of several: which one is next.
  Widget _guide(AppLocalizations l) {
    final c = CsColors.of(context);
    final color = entryKindColor(ItemKind.otp);
    final total = _total;
    final next = _doneBatches.isNotEmpty && total > 1;
    Widget step(int n, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: color.withValues(alpha: .15), shape: BoxShape.circle),
              child: Text('$n', style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: CsType.subhead)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(text, style: const TextStyle(fontSize: CsType.body, height: 1.35))),
          ]),
        );
    Widget card(String key, IconData icon, String title, String line, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: ChoiceCard(key: ValueKey(key), icon: icon, color: color, title: title, line: line, onTap: onTap),
        );
    return StepPage(
      key: const ValueKey('ga-guide'),
      title: next ? l.importGaNextTitle : l.importGaTitle,
      lead: next ? l.importGaNextLead(_doneBatches.length, total) : null,
      onBack: _busy ? null : () => Navigator.of(context).pop(_added),
      actions: [
        if (next) StepTextButton(key: const ValueKey('ga-finish'), label: l.done, onTap: () => Navigator.of(context).pop(_added)),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (!next) ...[
          step(1, l.importGaStep1),
          step(2, l.importGaStep2),
          step(3, l.importGaStep3),
          const SizedBox(height: 6),
        ],
        if (QrCode.canScan) card('ga-scan', Sym.qrCodeScanner, l.qrScan, l.importGaScanLine, _scan),
        if (QrCode.canReadPhoto)
          card('ga-photo', Sym.image, Theme.of(context).platform == TargetPlatform.macOS ? l.qrImageFile : l.qrPhoto,
              l.qrPhotoLine, _fromPhoto),
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_problem!,
                key: const ValueKey('ga-problem'),
                style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: CsType.subhead, fontWeight: FontWeight.w600)),
          ),
        if (!next)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(l.importGaPrivacy, style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
          ),
      ]),
    );
  }

  /// The accounts in one QR code, each ticked unless the vault has it already.
  Widget _list(AppLocalizations l, Migration batch) {
    final c = CsColors.of(context);
    final n = _picked.length;
    return StepPage(
      key: const ValueKey('ga-list'),
      title: l.importGaListTitle(batch.codes.length),
      lead: batch.batchSize > 1 ? l.importGaBatch(batch.batchIndex + 1, batch.batchSize) : null,
      // Opened on a scan from the one-time code step: Back goes back there; otherwise
      // to the guide, to read another QR code.
      onBack: _busy
          ? null
          : () => widget.first != null && _doneBatches.isEmpty
              ? Navigator.of(context).pop(_added)
              : setState(() {
                  _batch = null;
                  _picked.clear();
                }),
      actions: [
        StepMainButton(
          key: const ValueKey('ga-add'),
          label: l.importGaAdd(n),
          onTap: n > 0 && !_busy ? _add : null,
        ),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (batch.codes.isNotEmpty)
          EntryGroup(top: 0, children: [
            for (final (i, t) in batch.codes.indexed)
              _ImportRow(
                key: ValueKey('ga-row-$i'),
                title: _nameOf(t, l),
                account: t.issuer.isNotEmpty ? t.account : '',
                note: _already(t, l) ? l.importGaHave : null,
                picked: _picked.contains(i),
                onTap: _busy
                    ? null
                    : () => setState(() => _picked.contains(i) ? _picked.remove(i) : _picked.add(i)),
              ),
          ]),
        if (batch.skipped > 0)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 12, 4, 0),
            child: Text(l.importGaSkipped(batch.skipped),
                key: const ValueKey('ga-skipped'), style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
          ),
      ]),
    );
  }
}

/// One account to bring in: a round mark, its service, its account under it.
class _ImportRow extends StatelessWidget {
  const _ImportRow({super.key, required this.title, required this.account, this.note, required this.picked, this.onTap});
  final String title;
  final String account;
  /// "Already in the vault".
  final String? note;
  final bool picked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    final sub = [if (account.isNotEmpty) account, ?note].join(' · ');
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 58),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(6, 6, 16, 6),
          child: Row(children: [
            Checkbox(value: picked, onChanged: onTap == null ? null : (_) => onTap!()),
            const SizedBox(width: 4),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.body)),
                if (sub.isNotEmpty)
                  Text(sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.muted, fontSize: CsType.subhead)),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
