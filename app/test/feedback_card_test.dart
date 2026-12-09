// Feedback on a computer (owner 2026-12-09): the row did nothing there; now a card gives
// the address and the page to copy.

import 'dart:io';

import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/platform.dart';
import 'package:cozysafe/prefs.dart';
import 'package:cozysafe/screens/error_report.dart';
import 'package:cozysafe/theme.dart';
import 'package:cozysafe/widgets/feedback_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUp(() {
    Prefs.dir = Directory.systemTemp.createTempSync('fb').path;
    Device.debugDesktop = true;
  });
  tearDown(() => Device.debugDesktop = null);

  testWidgets('on a computer, Feedback shows the address and copies it', (t) async {
    String? copied;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    ErrorReportScreen.debugEntries = const [];
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(Brightness.light),
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(body: ErrorReportScreen()),
    ));
    await t.tap(find.byKey(const ValueKey('error-feedback')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('feedback-card')), findsOneWidget);
    expect(find.text(feedbackEmail), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('feedback-copy-email')));
    await t.pumpAndSettle();
    expect(copied, feedbackEmail);
    expect(find.byKey(const ValueKey('feedback-card')), findsNothing);
  });
}
