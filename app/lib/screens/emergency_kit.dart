import 'package:flutter/material.dart';
import '../widgets/steps.dart';

import '../entries/secure_clipboard.dart';
import '../l10n/app_localizations.dart';
import '../lock_guard.dart';
import '../lock_resume.dart';
import '../theme.dart';
import '../widgets/recovery_words.dart' show RecoveryWordsCheck, WordsAction, numberedWords, pickFourWords, saveWordsFile, saveWordsPdf, wordsClipboardSeconds;
import '../widgets/secret.dart';
import '../widgets/words_awake.dart';
import '../words_export.dart';
import '../widgets/toast.dart';

/// The Secret Key, written for people. Shown once after the first vault (and later from
/// the vault menu). With `confirm`, four of the words must be typed back to go on (the
/// last 4 characters of an earlier key), so it has really been written down somewhere.
class EmergencyKitScreen extends StatefulWidget {
  const EmergencyKitScreen({super.key, required this.keyText, required this.confirm, this.onDone, this.onChange});

  final String keyText;
  final bool confirm;
  final VoidCallback? onDone;
  /// Settings only: change to a new Recovery Key (24 words; from an earlier key too).
  final VoidCallback? onChange;

  /// For the mockup renders: the same four words asked each time.
  static bool debugFixedWords = false;

  @override
  State<EmergencyKitScreen> createState() => _EmergencyKitScreenState();
}

class _EmergencyKitScreenState extends State<EmergencyKitScreen> with VaultLockAware {
  late final List<String> _words = widget.keyText.split(' ');
  /// To go on, four of the words, as when the vault was made (owner 2026-10-30: one was
  /// too few).
  late final List<int> _ask = pickFourWords(fixed: EmergencyKitScreen.debugFixedWords);
  bool _wordsOk = false;
  bool get _ok => !widget.confirm || _wordsOk;

  Future<void> _copy() async {
    if (!wordsExport) return;
    final l = AppLocalizations.of(context);
    final text = numberedWords(_words); // "1. word" per line, as Paste reads it back
    await SecureClipboard.copy(text, lasting: wordsClipboardSeconds); // as a password is copied
    LockGuard.copied(text); // wiped from the clipboard after 60 s and on lock
    if (mounted) showToast(context, l.kitCopied, icon: Icons.check_rounded);
  }

  /// The words as a real .txt file (recovery_words.dart).
  Future<void> _share(BuildContext buttonContext) async {
    if (!wordsExport) return;
    return saveWordsFile(buttonContext, _words);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Scaffold(
      body: WordsAwake(
        // The steps' frame (docs/design-language.md, Steps). Shown after the password is
        // first set ([confirm]), it has no Back: it ends with its own button.
        child: StepPage(
        title: l.kitTitle,
        lead: l.kitLead,
        onBack: widget.confirm ? null : () => Navigator.of(context).maybePop(),
        actions: [
          if (widget.confirm) StepMainButton(label: l.kitDone, onTap: _ok ? widget.onDone : null),
        ],
        body: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
            decoration: BoxDecoration(
              color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.circular(Ui.groupRadius),
              border: Border.all(color: c.border),
            ),
            child: SecretText(
              text: widget.keyText,
              builder: (context, shown) => WordGrid(words: _words, shown: shown),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: ['Menlo', 'Consolas', 'Roboto Mono'],
                fontSize: CsType.body,
                fontWeight: FontWeight.w700,
                letterSpacing: 1,
                height: 1.6,
              ),
            ),
          ),
          if (wordsExport) ...[
          const SizedBox(height: 12),
          // Three, the icon over a short word, as under the words when the vault is made.
          Row(
            children: [
              Expanded(child: WordsAction(icon: Icons.copy_rounded, label: l.kitCopy, onTap: _copy)),
              const SizedBox(width: 8),
              Expanded(
                child: Builder(
                  builder: (b) => WordsAction(icon: Icons.ios_share, label: l.wordsSave, onTap: () => _share(b)),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Builder(
                  builder: (b) => WordsAction(
                    key: const ValueKey('kit-print'),
                    icon: Icons.print_rounded,
                    label: l.kitPrint,
                    onTap: () => saveWordsPdf(b, _words),
                  ),
                ),
              ),
            ],
          ),
          ],
          const SizedBox(height: 16),
          Material(
            color: c.warnBg,
            borderRadius: BorderRadius.circular(Ui.groupRadius),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Text(l.kitWarning, style: TextStyle(color: c.warnInk, fontSize: CsType.subhead, height: 1.45)),
            ),
          ),
          if (widget.onChange != null) ...[
            const SizedBox(height: 16),
            OutlinedButton.icon(
              key: const ValueKey('kit-change'),
              onPressed: widget.onChange,
              icon: const Icon(Icons.autorenew_rounded, size: 18),
              label: Text(l.changeKeyButton),
            ),
          ],
          if (widget.confirm) ...[
            const SizedBox(height: 20),
            Text(l.wordsCheckLead, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.5)),
            const SizedBox(height: 8),
            RecoveryWordsCheck(
              key: const ValueKey('kit-confirm-words'),
              words: _words,
              ask: _ask,
              onValid: (ok) => setState(() => _wordsOk = ok),
            ),
          ],
        ]),
        ),
      ),
    );
  }
}

/// The 24 words, numbered, three to a row like a hardware wallet's card; dots while
/// hidden (always the same, so the mask tells nothing).
class WordGrid extends StatelessWidget {
  const WordGrid({super.key, required this.words, required this.shown});
  final List<String> words;
  final bool shown;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    return GridView.count(
      key: const ValueKey('recovery-words'),
      crossAxisCount: 3,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      // Without it the grid adds the screen's bottom inset (the home bar) under the
      // words: a wide gap above Show (owner 2026-11-18).
      padding: EdgeInsets.zero,
      childAspectRatio: 3.4,
      mainAxisSpacing: 6,
      crossAxisSpacing: 6,
      children: [
        for (final (i, w) in words.indexed)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(9)),
            child: Row(children: [
              SizedBox(
                width: 22,
                child: Text('${i + 1}', style: TextStyle(color: c.muted, fontSize: CsType.footnote, fontFeatures: const [FontFeature.tabularFigures()])),
              ),
              Expanded(
                child: Text(shown ? w : '•••••',
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w700, color: shown ? null : c.muted)),
              ),
            ]),
          ),
      ],
    );
  }
}
