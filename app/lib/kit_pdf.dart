import 'dart:io' show ZLibCodec;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// The Recovery Key as a page to print (a review by two test users, 2026-12-11: the save
/// question said "Best: print it" and there was nothing to print). A4, drawn with the
/// phone's own fonts so every language and script prints as on screen, kept in the PDF
/// as one picture: no PDF or font library is added for it (docs/supply-chain.md).
class KitPdfText {
  const KitPdfText({
    required this.brand,
    required this.title,
    required this.date,
    required this.lead,
    required this.warning,
    required this.keep,
    required this.direction,
  });
  final String brand;
  final String title;
  final String date;
  final String lead;
  final String warning;
  final String keep;
  final TextDirection direction;
}

/// A4 in points.
const _pageW = 595.28, _pageH = 841.89;
/// 200 dots per inch: sharp on paper, a few hundred kilobytes once compressed.
const _scale = 200 / 72;

Future<Uint8List> recoveryKitPdf(List<String> words, KitPdfText t) async {
  final w = (_pageW * _scale).round(), h = (_pageH * _scale).round();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec)..scale(_scale);
  canvas.drawRect(const Rect.fromLTWH(0, 0, _pageW, _pageH), Paint()..color = const Color(0xFFFFFFFF));
  const ink = Color(0xFF111111), muted = Color(0xFF666666), line = Color(0xFFCCCCCC);
  const side = 48.0, width = _pageW - 2 * side;
  var y = 44.0;

  double text(String s, double size, {Color color = ink, FontWeight weight = FontWeight.w400, double top = 0, double x = side, double max = width, TextDirection? dir}) {
    final p = TextPainter(
      text: TextSpan(text: s, style: TextStyle(fontSize: size, color: color, fontWeight: weight, height: 1.35)),
      textDirection: dir ?? t.direction,
      textAlign: (dir ?? t.direction) == TextDirection.rtl ? TextAlign.right : TextAlign.left,
    )..layout(minWidth: max, maxWidth: max);
    p.paint(canvas, Offset(x, y + top));
    return p.height;
  }

  y += text(t.brand, 12, color: muted);
  y += text(t.title, 28, weight: FontWeight.w700, top: 2) + 2;
  y += text(t.date, 12, color: muted) + 14;
  y += text(t.lead, 13) + 18;

  // The words: three columns, numbered, left to right in every language (the words are
  // English, BIP39).
  const cols = 3, gap = 10.0, cellH = 38.0;
  final cellW = (width - gap * (cols - 1)) / cols;
  final border = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1
    ..color = line;
  for (var i = 0; i < words.length; i++) {
    final cx = side + (i % cols) * (cellW + gap), cy = y + (i ~/ cols) * (cellH + 8);
    canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(cx, cy, cellW, cellH), const Radius.circular(8)), border);
    final n = TextPainter(
      text: TextSpan(text: '${i + 1}', style: const TextStyle(fontSize: 11, color: muted)),
      textDirection: TextDirection.ltr,
    )..layout();
    n.paint(canvas, Offset(cx + 10, cy + (cellH - n.height) / 2));
    final wd = TextPainter(
      text: TextSpan(text: words[i], style: const TextStyle(fontSize: 17, color: ink, fontWeight: FontWeight.w700)),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: cellW - 42);
    wd.paint(canvas, Offset(cx + 34, cy + (cellH - wd.height) / 2));
  }
  y += (words.length / cols).ceil() * (cellH + 8) + 14;

  // The warning in a grey box, then how to keep the sheet.
  final warn = TextPainter(
    text: TextSpan(text: t.warning, style: const TextStyle(fontSize: 13, color: ink, height: 1.4, fontWeight: FontWeight.w600)),
    textDirection: t.direction,
    textAlign: t.direction == TextDirection.rtl ? TextAlign.right : TextAlign.left,
  )..layout(minWidth: width - 28, maxWidth: width - 28);
  canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(side, y, width, warn.height + 24), const Radius.circular(10)),
      Paint()..color = const Color(0xFFF2F2F5));
  warn.paint(canvas, Offset(side + 14, y + 12));
  y += warn.height + 24 + 16;
  y += text(t.keep, 12, color: muted);

  final pic = rec.endRecording();
  final img = await pic.toImage(w, h);
  pic.dispose();
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  img.dispose();
  final rgba = data!.buffer.asUint8List();
  // RGB for the PDF: the page is opaque.
  final rgb = Uint8List(w * h * 3);
  for (var i = 0, j = 0; i < rgba.length; i += 4, j += 3) {
    rgb[j] = rgba[i];
    rgb[j + 1] = rgba[i + 1];
    rgb[j + 2] = rgba[i + 2];
  }
  try {
    return pdfOfImage(rgb, w, h);
  } finally {
    // The page's pixels spell the 24 words: not left for the collector to find.
    rgba.fillRange(0, rgba.length, 0);
    rgb.fillRange(0, rgb.length, 0);
  }
}

/// A one-page PDF holding one RGB picture over the whole A4 page.
Uint8List pdfOfImage(Uint8List rgb, int w, int h) {
  final body = ZLibCodec(level: 9).encode(rgb);
  final out = BytesBuilder(copy: false);
  final offsets = <int>[];
  void ascii(String s) => out.add(s.codeUnits);
  void obj(String head, [List<int>? stream]) {
    offsets.add(out.length);
    ascii('${offsets.length} 0 obj\n$head\n');
    if (stream != null) {
      ascii('stream\n');
      out.add(stream);
      ascii('\nendstream\n');
    }
    ascii('endobj\n');
  }

  ascii('%PDF-1.4\n%\xE2\xE3\xCF\xD3\n');
  obj('<< /Type /Catalog /Pages 2 0 R >>');
  obj('<< /Type /Pages /Kids [3 0 R] /Count 1 >>');
  obj('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 $_pageW $_pageH] /Resources << /XObject << /Im1 4 0 R >> >> /Contents 5 0 R >>');
  obj('<< /Type /XObject /Subtype /Image /Width $w /Height $h /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length ${body.length} >>',
      body);
  final draw = 'q $_pageW 0 0 $_pageH 0 0 cm /Im1 Do Q'.codeUnits;
  obj('<< /Length ${draw.length} >>', draw);
  final xref = out.length;
  ascii('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final o in offsets) {
    ascii('${o.toString().padLeft(10, '0')} 00000 n \n');
  }
  ascii('trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n');
  return out.takeBytes();
}
