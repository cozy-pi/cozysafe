import 'package:cozysafe/l10n/app_localizations.dart';
import 'package:cozysafe/widgets/guide_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Settings steps a guide names stand out (guide_text.dart): which words are lit.
void main() {
  Future<List<String>> lit(WidgetTester t, Locale locale, String text, {List<String> also = const []}) async {
    late List<InlineSpan> spans;
    await t.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(builder: (context) {
        spans = guideSpans(context, text, const TextStyle(color: Colors.black), also: also);
        return const SizedBox();
      }),
    ));
    return [
      for (final s in spans.cast<TextSpan>())
        if (s.style?.fontWeight == FontWeight.w600) s.text!,
    ];
  }

  testWidgets('a path after the Settings word, up to the full stop', (t) async {
    expect(await lit(t, const Locale('vi'), 'Bật lại trong Cozy Safe: Cài đặt → Tự điền mật khẩu.'),
        ['Cài đặt → Tự điền mật khẩu']);
    expect(await lit(t, const Locale('en'), 'Open Settings → General → AutoFill & Passwords.'),
        ['Settings → General → AutoFill & Passwords']);
  });

  testWidgets('a lone Settings word, and a setting named in quotes', (t) async {
    expect(await lit(t, const Locale('en'), 'Change that in Settings.'), ['Settings']);
    expect(await lit(t, const Locale('vi'), 'Muốn tắt: “Làm mờ ảnh” ở Cài đặt → Hiện trên màn hình.', also: ['Làm mờ ảnh']),
        ['Làm mờ ảnh', 'Cài đặt → Hiện trên màn hình']);
  });

  testWidgets("another app's Settings word before an arrow", (t) async {
    expect(await lit(t, const Locale('es'), 'En Chrome, abre Configuración → Servicios de autocompletar, elige …'),
        ['Configuración → Servicios de autocompletar']);
  });

  testWidgets('nothing lit without a path', (t) async {
    expect(await lit(t, const Locale('en'), 'Your vault locks after a few minutes.'), isEmpty);
  });
}
