import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../entries/csv_import.dart';
import '../entries/entry.dart';
import '../item_kind.dart';
import '../l10n/app_localizations.dart';
import '../lock_guard.dart';
import '../lock_resume.dart';
import '../platform.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/ask.dart';
import '../widgets/steps.dart';
import '../widgets/toast.dart';
import '../widgets/vault_bar.dart' show entryKindColor;
import 'common.dart';
import 'entry_page.dart' show EntryGroup;
import 'otp_import.dart' show ImportRow;
import '../widgets/guide_text.dart';

/// Moving logins from another password manager (a review by two test users, 2026-12-11:
/// typing fifty logins by hand is where a switch stops): its CSV export, read here, each
/// row a login item, its one-time code kept when the export has one. Logins already in
/// the vault (same name and account) start unticked. After adding, the CSV is a plain
/// copy of every password: the page says to delete it. Pops how many were added.
///
/// The rows live only in this page's memory and leave it when the vault locks.
class PasswordImportScreen extends StatefulWidget {
  const PasswordImportScreen({super.key, required this.items, this.tagId, this.debugFile});

  /// The vault's items, to see which logins it has already.
  final List<rust.ItemInfo> items;
  /// New items carry this group (the one open in the vault).
  final String? tagId;
  /// For the mockup renders: a file already read.
  final CsvImport? debugFile;

  @override
  State<PasswordImportScreen> createState() => _PasswordImportScreenState();
}

class _PasswordImportScreenState extends State<PasswordImportScreen> with VaultLockAware {
  CsvImport? _file;
  final _picked = <int>{};
  late final Set<String> _have = {
    for (final it in widget.items)
      if (it.kind == ItemKind.login && it.deletedMs == null) _keyOf(it.name, it.account),
  };
  int _added = 0;
  String? _problem;
  bool _busy = false;

  static String _keyOf(String name, String account) => '${name.trim().toLowerCase()}\n${account.trim().toLowerCase()}';

  bool _already(ImportedLogin x) => _have.contains(_keyOf(x.name, x.username));

  @override
  void initState() {
    super.initState();
    final f = widget.debugFile;
    if (f != null) _take(f);
  }

  @override
  void vaultLocking() {
    _file = null;
    _picked.clear();
    if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop(_added);
  }

  bool get _here => mounted && !vaultLock.locked && (ModalRoute.of(context)?.isCurrent ?? false);

  void _take(CsvImport f) {
    _file = f;
    _problem = null;
    _picked
      ..clear()
      ..addAll([for (final (i, x) in f.logins.indexed) if (!_already(x)) i]);
  }

  Future<void> _pick() async {
    final l = AppLocalizations.of(context);
    setState(() => _problem = null);
    XFile? file;
    LockGuard.allowAway();
    try {
      file = await openFile(acceptedTypeGroups: const [
        XTypeGroup(label: 'CSV', extensions: ['csv'], mimeTypes: ['text/csv', 'text/comma-separated-values'], uniformTypeIdentifiers: ['public.comma-separated-values-text']),
      ]);
    } catch (_) {
      file = null;
    } finally {
      LockGuard.clear();
    }
    if (file == null) return;
    CsvImport? read;
    try {
      if (!_here) return;
      final bytes = await File(file.path).readAsBytes();
      read = readPasswordCsv(utf8.decode(bytes, allowMalformed: true));
    } catch (_) {
      read = null;
    } finally {
      // On a phone the picker hands over its own copy, in this app's temporary folder:
      // every password in plain text. Gone at once (as openWordsFile does), not at lock.
      if (Device.iOS || Device.android) {
        try {
          File(file.path).deleteSync();
        } catch (_) {}
      }
    }
    if (!_here) return;
    setState(() {
      if (read == null || read.logins.isEmpty) {
        _problem = l.importCsvNone;
      } else {
        _take(read);
      }
    });
  }

  Future<void> _add() async {
    final f = _file;
    if (f == null || _busy) return;
    final l = AppLocalizations.of(context);
    setState(() => _busy = true);
    var added = 0;
    var failed = false;
    try {
      for (final i in _picked.toList()..sort()) {
        if (vaultLock.locked) break;
        final x = f.logins[i];
        final e = Entry(ItemKind.login)
          ..account = x.username
          ..password = x.password
          ..urls = x.urls
          ..notes = x.notes
          ..totp = x.totp;
        final saved = await rust.addEntry(kind: ItemKind.login, name: x.name, json: e.encode(), createdMs: nowMs());
        final tagId = widget.tagId;
        if (tagId != null) await rust.setTag(itemIds: [saved.id], tagId: tagId, tagged: true);
        _have.add(_keyOf(x.name, x.username));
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
    if (failed) {
      setState(() {
        _busy = false;
        _picked.removeWhere((i) => _already(f.logins[i]));
      });
      return;
    }
    setState(() => _busy = false);
    if (vaultLock.locked) return;
    // The CSV holds every password in plain text: say so before leaving.
    await askCard<bool>(
      context,
      boxKey: const ValueKey('csv-delete-file'),
      title: l.importCsvDoneTitle(_added),
      body: l.importCsvDeleteFile,
      actions: [AskAction.main(l.gotIt, true)],
    );
    if (mounted && !vaultLock.locked) Navigator.of(context).pop(_added);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final f = _file;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(body: f == null ? _guide(l) : _list(l, f)),
    );
  }

  /// Where each app keeps its export, then the file to pick.
  Widget _guide(AppLocalizations l) {
    final c = CsColors.of(context);
    final color = entryKindColor(ItemKind.login);
    Widget where(String app, String path) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: '$app  ', style: const TextStyle(fontWeight: FontWeight.w600)),
              ...guideSpans(context, path, TextStyle(color: c.muted)),
            ]),
            style: const TextStyle(fontSize: CsType.subhead, height: 1.35),
          ),
        );
    return StepPage(
      key: const ValueKey('csv-guide'),
      title: l.importCsvTitle,
      lead: l.importCsvLead,
      onBack: _busy ? null : () => Navigator.of(context).pop(_added),
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // App names stay as they are in every language; the menu paths are the apps' own
        // English ones, which their users see in their own language.
        Container(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(Ui.groupRadius)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            where('Chrome', 'chrome://password-manager/settings → Download file'),
            where('Apple Passwords', 'File → Export All Passwords'),
            where('1Password', 'File → Export → CSV'),
            where('Bitwarden', 'Tools → Export vault → .csv'),
            where('Proton Pass, Firefox, KeePassXC', l.importCsvOthers),
          ]),
        ),
        const SizedBox(height: 16),
        ChoiceCard(
          key: const ValueKey('csv-pick'),
          icon: Icons.upload_file_rounded,
          color: color,
          title: l.importCsvPick,
          line: l.importCsvPickLine,
          onTap: _pick,
        ),
        if (_problem != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(_problem!,
                key: const ValueKey('csv-problem'),
                style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: CsType.subhead, fontWeight: FontWeight.w600)),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(l.importCsvPrivacy, style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
        ),
      ]),
    );
  }

  Widget _list(AppLocalizations l, CsvImport f) {
    final c = CsColors.of(context);
    final n = _picked.length;
    return StepPage(
      key: const ValueKey('csv-list'),
      title: l.importCsvListTitle(f.logins.length),
      onBack: _busy ? null : () => setState(() {
            _file = null;
            _picked.clear();
          }),
      actions: [
        StepMainButton(key: const ValueKey('csv-add'), label: l.importCsvAdd(n), busyLabel: _busy ? l.importCsvAdding : null, onTap: n > 0 && !_busy ? _add : null),
      ],
      body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        EntryGroup(top: 0, children: [
          for (final (i, x) in f.logins.indexed)
            ImportRow(
              key: ValueKey('csv-row-$i'),
              title: x.name,
              account: [x.username, if (x.totp != null) l.importCsvHasCode].where((s) => s.isNotEmpty).join(' · '),
              note: _already(x) ? l.importGaHave : null,
              picked: _picked.contains(i),
              onTap: _busy ? null : () => setState(() => _picked.contains(i) ? _picked.remove(i) : _picked.add(i)),
            ),
        ]),
        if (f.skipped > 0)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(4, 12, 4, 0),
            child: Text(l.importCsvSkipped(f.skipped),
                key: const ValueKey('csv-skipped'), style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
          ),
      ]),
    );
  }
}
