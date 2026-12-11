import 'package:flutter/material.dart';

import '../entries/entry.dart';
import '../item_kind.dart';
import '../l10n/app_localizations.dart';
import '../lock_resume.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/entry_row.dart';
import '../widgets/vault_bar.dart' show entryKindColor;
import 'entry_page.dart' show EntryGroup;
import 'top_secret_page.dart' show privateGreen;

/// What [checkPasswords] found: the logins whose password another login uses too, and
/// those whose password is weak. Ids only: no password is kept once the check is done.
class PasswordCheck {
  const PasswordCheck({required this.reused, required this.weak, required this.checked});
  final List<rust.ItemInfo> reused;
  final List<rust.ItemInfo> weak;
  final int checked;
  bool get clean => reused.isEmpty && weak.isEmpty;
}

/// Reads every login's password on this device, one by one (a review by two test users,
/// 2026-12-11: other password managers say which passwords to change). Weak: refused by
/// the vault's own rule for its password (common, too few kinds of letters) or scored
/// 0–1 by it. Nothing is looked up online: the app has no network for that
/// (docs/supply-chain.md).
Future<PasswordCheck> checkPasswords(List<rust.ItemInfo> items) async {
  final logins = [for (final it in items) if (it.kind == ItemKind.login && it.deletedMs == null) it];
  final byPassword = <String, List<rust.ItemInfo>>{};
  final weak = <rust.ItemInfo>[];
  var checked = 0;
  for (final it in logins) {
    if (vaultLock.locked) break;
    String password;
    try {
      password = Entry.decode(ItemKind.login, (await rust.entryJson(id: it.id)).json).password;
    } catch (_) {
      continue;
    }
    if (password.isEmpty) continue;
    checked++;
    (byPassword[password] ??= []).add(it);
    final problem = rust.passwordProblem(password: password);
    if (problem != rust.PasswordProblem.none || rust.passwordScore(password: password) <= 1) weak.add(it);
  }
  final reused = [for (final group in byPassword.values) if (group.length > 1) ...group];
  byPassword.clear();
  return PasswordCheck(reused: reused, weak: weak, checked: checked);
}

/// The check's page: logins to change, grouped by why, each opening its own page.
class PasswordCheckScreen extends StatefulWidget {
  const PasswordCheckScreen({super.key, required this.items, required this.onOpen, this.debugResult});
  /// The vault's items as they are now: read again after a login is opened (it may have
  /// been changed or deleted there).
  final List<rust.ItemInfo> Function() items;
  final Future<void> Function(rust.ItemInfo) onOpen;
  final PasswordCheck? debugResult;

  @override
  State<PasswordCheckScreen> createState() => _PasswordCheckScreenState();
}

class _PasswordCheckScreenState extends State<PasswordCheckScreen> with VaultLockAware {
  PasswordCheck? _result;

  @override
  void initState() {
    super.initState();
    _result = widget.debugResult;
    if (_result == null) _run();
  }

  @override
  void vaultLocking() {
    if (mounted && ModalRoute.of(context)?.isCurrent == true) Navigator.of(context).pop();
  }

  Future<void> _run() async {
    final r = await checkPasswords(widget.items());
    if (mounted) setState(() => _result = r);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final r = _result;
    Widget header(String text, String line) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 24, 4, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(text, style: const TextStyle(fontSize: CsType.headline, fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(line, style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
          ]),
        );
    Widget rows(List<rust.ItemInfo> list, String prefix) => EntryGroup(top: 0, children: [
          for (final it in list)
            ListTile(
              key: ValueKey('$prefix-${it.id}'),
              leading: Icon(entryIcon(ItemKind.login), color: entryKindColor(ItemKind.login)),
              title: Text(it.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.body)),
              subtitle: it.account.isEmpty
                  ? null
                  : Text(it.account, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: c.muted, fontSize: CsType.subhead)),
              trailing: Icon(Icons.chevron_right_rounded, color: c.muted),
              onTap: () async {
                await widget.onOpen(it);
                if (mounted && !vaultLock.locked && widget.debugResult == null) _run();
              },
            ),
        ]);
    return Scaffold(
      appBar: AppBar(title: Text(l.passwordCheckTitle)),
      body: r == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              key: const ValueKey('password-check'),
              padding: const EdgeInsets.fromLTRB(Ui.groupSide, 8, Ui.groupSide, 32),
              children: [
                Row(children: [
                  Icon(r.clean ? Icons.verified_rounded : Icons.error_outline_rounded,
                      size: 32, color: r.clean ? privateGreen : c.warnInk),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      r.clean ? l.passwordCheckClean(r.checked) : l.passwordCheckFound(r.reused.length + r.weak.length),
                      style: const TextStyle(fontSize: CsType.body, height: 1.35),
                    ),
                  ),
                ]),
                if (r.reused.isNotEmpty) ...[
                  header(l.passwordCheckReused, l.passwordCheckReusedLine),
                  rows(r.reused, 'check-reused'),
                ],
                if (r.weak.isNotEmpty) ...[
                  header(l.passwordCheckWeak, l.passwordCheckWeakLine),
                  rows(r.weak, 'check-weak'),
                ],
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(4, 20, 4, 0),
                  child: Text(l.passwordCheckPrivacy, style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
                ),
              ],
            ),
    );
  }
}
