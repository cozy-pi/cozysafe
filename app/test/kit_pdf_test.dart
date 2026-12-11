import 'dart:io';

import 'package:cozysafe/kit_pdf.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the Recovery Key page is a one-page PDF', (t) async {
    final words = List.generate(24, (i) => 'word${i + 1}');
    final pdf = await t.runAsync(() => recoveryKitPdf(
          words,
          const KitPdfText(
            brand: 'Cozy Safe',
            title: 'Recovery Key',
            date: '11 December 2026',
            lead: 'Keep it apart from your password.',
            warning: 'Without these 24 words and your password, nobody can open this vault, not even us.',
            keep: 'Keep this paper somewhere safe.',
            direction: TextDirection.ltr,
          ),
        ));
    expect(String.fromCharCodes(pdf!.take(8)), '%PDF-1.4');
    expect(String.fromCharCodes(pdf.skip(pdf.length - 6)), '%%EOF\n');
    // To look at it: KIT_PDF=/some/path.pdf flutter test test/kit_pdf_test.dart
    final out = Platform.environment['KIT_PDF'];
    if (out != null) File(out).writeAsBytesSync(pdf);
  });
}
