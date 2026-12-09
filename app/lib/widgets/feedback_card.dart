import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../links.dart';
import '../theme.dart';
import 'toast.dart';
import 'vault_bar.dart' show showCard;

/// Where feedback goes: the website's page, and the address it gives.
const feedbackEmail = 'support@cozypi.com';

/// Feedback from Settings or "Report a problem". A phone hands the website's page to the
/// browser; a computer cannot (the app has no browser door there, docs/security.md), so a
/// card gives the address and the page to copy (owner 2026-12-09: the row did nothing on
/// the Mac, Windows and Linux).
Future<void> openFeedback(BuildContext context) async {
  final loc = Localizations.localeOf(context);
  final url = Links.feedback(loc.scriptCode == 'Hant' ? 'zh_Hant' : loc.languageCode);
  if (Links.canOpen) {
    await Links.open(url);
    return;
  }
  final l = AppLocalizations.of(context);
  final c = CsColors.of(context);
  final copy = await showCard<String>(
    context,
    title: l.feedback,
    closeButton: true,
    builder: (context) => Padding(
      key: const ValueKey('feedback-card'),
      padding: const EdgeInsetsDirectional.fromSTEB(22, 0, 22, 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l.feedbackDesktop, style: const TextStyle(fontSize: CsType.subhead, height: 1.4)),
          const SizedBox(height: 14),
          SelectableText(feedbackEmail,
              key: const ValueKey('feedback-email'),
              style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          SelectableText(url, style: TextStyle(fontSize: CsType.footnote, height: 1.4, color: c.muted)),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  key: const ValueKey('feedback-copy-link'),
                  onPressed: () => Navigator.of(context).pop(url),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, Ui.circle), shape: const StadiumBorder()),
                  child: Text(l.copyLink),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const ValueKey('feedback-copy-email'),
                  onPressed: () => Navigator.of(context).pop(feedbackEmail),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, Ui.circle), shape: const StadiumBorder()),
                  child: Text(l.copyEmail),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
  if (copy == null) return;
  // Not a secret: no clearing timer (LockGuard.copied is for passwords and codes).
  await Clipboard.setData(ClipboardData(text: copy));
  if (context.mounted) showToast(context, l.detailsCopied, icon: Icons.check_rounded);
}
