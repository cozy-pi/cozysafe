import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import '../prefs.dart';
import '../src/rust/api/sync.dart' as sync;
import '../theme.dart';

/// A vault kept only on this device is lost with it (owner 2026-10-24): until it is also
/// somewhere else (another device, Google Drive, a backup file), the home page says so
/// once, with a way to fix it. Closing it hides it for 30 days.
class SecondPlaceNudge extends StatefulWidget {
  const SecondPlaceNudge({super.key, required this.onAdd});

  /// Opens the ways to keep a second copy (Sync).
  final VoidCallback onAdd;

  static const _hiddenKey = 'second-place-hidden';
  static const _hideFor = Duration(days: 30);

  /// For the mockup renders: show it whatever the log says.
  static bool debugShow = false;

  /// Whether the open vault is known to be somewhere else too: a backup file made, or
  /// any sync that went through (another device, Google Drive). [unknown] is the answer
  /// when the connection log cannot be read.
  static Future<bool> exists({bool unknown = false}) async {
    if (Prefs.read('last-backup') != null) return true;
    try {
      final log = await sync.connectionLog();
      return log.any((line) => line.split('|').elementAtOrNull(3) == 'ok');
    } catch (_) {
      return unknown;
    }
  }

  @override
  State<SecondPlaceNudge> createState() => _SecondPlaceNudgeState();
}

class _SecondPlaceNudgeState extends State<SecondPlaceNudge> {
  bool _show = false;

  @override
  void initState() {
    super.initState();
    _check();
  }

  Future<void> _check() async {
    if (SecondPlaceNudge.debugShow) {
      setState(() => _show = true);
      return;
    }
    final hidden = int.tryParse(Prefs.read(SecondPlaceNudge._hiddenKey) ?? '');
    if (hidden != null &&
        DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(hidden)) < SecondPlaceNudge._hideFor) {
      return;
    }
    // No log to read: say nothing rather than nag.
    if (await SecondPlaceNudge.exists(unknown: true)) return;
    if (mounted) setState(() => _show = true);
  }

  void _hide() {
    Prefs.write(SecondPlaceNudge._hiddenKey, '${DateTime.now().millisecondsSinceEpoch}');
    setState(() => _show = false);
  }

  @override
  Widget build(BuildContext context) {
    if (!_show) return const SizedBox.shrink();
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    const amber = Color(0xFFFF9F0A);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Material(
        key: const ValueKey('second-place'),
        color: Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(Ui.groupRadius),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 12, 4, 12),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(color: amber.withValues(alpha: .16), borderRadius: BorderRadius.circular(12)),
              child: const Icon(Icons.phonelink_erase_rounded, color: amber),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(l.secondPlaceTitle, style: const TextStyle(fontSize: CsType.callout, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                Text(l.secondPlaceBody, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.35)),
                const SizedBox(height: 6),
                TextButton(
                  key: const ValueKey('second-place-add'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, 36)),
                  onPressed: widget.onAdd,
                  child: Text(l.secondPlaceAdd, style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
            IconButton(
              key: const ValueKey('second-place-hide'),
              tooltip: l.close,
              icon: Icon(Icons.close_rounded, color: c.muted, size: 20),
              onPressed: _hide,
            ),
          ]),
        ),
      ),
    );
  }
}
