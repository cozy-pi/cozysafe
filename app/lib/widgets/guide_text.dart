import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

/// Where to go in Settings stands out in the text that says it (owner 2026-12-24: "the
/// steps in another colour, so they are easy to see"): the word Settings, and the steps
/// after it written as `Settings → Sync → Sync now`, in deep red (owner 2026-12-24) and a
/// little bolder. [also] lights other words: a setting's name in quotes ("Blur thumbnails").
///
/// Found by the words themselves, so a text needs no markup: every guide writes its steps
/// with arrows after the Settings word (docs/design-language.md, "Where to go").
List<InlineSpan> guideSpans(BuildContext context, String text, TextStyle base, {List<String> also = const []}) {
  final l = AppLocalizations.of(context);
  final words = <String>{l.settings, ...also.where((w) => w.trim().isNotEmpty)}.toList()
    // The longest first, so "Settings → Fill passwords" wins over a lone "Settings".
    ..sort((a, b) => b.length.compareTo(a.length));
  // A step runs to the next punctuation (any script's), quote or arrow.
  const stop = r'.,;:!?()\n“”"«»„「」→、。，：；！？،؛؟।';
  const step = '[^$stop]+';
  // A path is the Settings word (or [also]) with any steps after it, or any word right
  // before an arrow: another app's Settings, in its own word (Chrome's "Configuración").
  final pattern = RegExp(
    '(?:${words.map(RegExp.escape).join('|')}|[\\p{L}\\p{M}]+(?=\\s*→))(?:\\s*→\\s*$step)*',
    unicode: true,
  );
  final lit = base.copyWith(color: guideColor(context), fontWeight: FontWeight.w600);
  final spans = <InlineSpan>[];
  var at = 0;
  for (final m in pattern.allMatches(text)) {
    // A step's trailing spaces stay plain.
    final shown = text.substring(m.start, m.end).trimRight();
    if (m.start > at) spans.add(TextSpan(text: text.substring(at, m.start)));
    spans.add(TextSpan(text: shown, style: lit));
    at = m.start + shown.length;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return spans;
}

/// The red: deep in light mode, the system's brighter red in dark mode, so it reads at
/// 4.5:1 on either page (by the mode, not the text's own colour: grey text is dark-ish
/// in both).
Color guideColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFFF453A) : const Color(0xFFB3261E);

/// A [Text] whose Settings steps stand out ([guideSpans]).
class GuideText extends StatelessWidget {
  const GuideText(this.text, {super.key, this.style, this.also = const [], this.textAlign, this.maxLines, this.overflow});

  final String text;
  final TextStyle? style;
  final List<String> also;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(context).style.merge(style);
    return Text.rich(
      TextSpan(style: style, children: guideSpans(context, text, base, also: also)),
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: overflow,
    );
  }
}
