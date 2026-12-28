import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../screens/common.dart' show oldDevicePath;
import '../platform.dart';
import '../theme.dart';
import 'progress.dart' show SyncLink;
import '../widgets/guide_text.dart';

/// Adding a device by a code (ADR 0003, point 11, 2026-11-01): the two devices find each
/// other on the Wi-Fi and make a key together (X-Wing, the new device committing to its
/// half first); the new device shows 8 digits drawn from that key and the person types
/// them on the old device (since 0.3.1; before, the other way round). The old device
/// compares them itself and never sends them, so it knows the new device is the one in
/// the person's hands: a device on the Wi-Fi that got there first shows its code to no
/// one. Someone in the middle holds two different keys, so the digits the new device
/// shows are not the ones the old device works out, however often they are typed. Once
/// they matched, the old device shows 4 digits of the same key and the person types them
/// on the new one, before it asks for the vault password: a device that answered in the
/// old one's place cannot make the old one show them. A
/// wrong code ends the try; three wrong codes, or three wrong passwords, end the session
/// (owner 2026-11-01: a typo should not mean starting again).

/// How many digits the code has, and how it is shown: "1234 - 5678".
const addCodeDigits = 8;

/// How many the old device shows back ("1234").
const addBackDigits = 4;

String addCodeText(String digits) =>
    digits.length == addCodeDigits ? '${digits.substring(0, 4)} - ${digits.substring(4)}' : digits;

/// The old device before the new one connected: what to do on the new one, and the time
/// left.
class AddCodeWaiting extends StatelessWidget {
  const AddCodeWaiting({super.key, required this.left});
  final String left;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Column(
      key: const ValueKey('add-code-waiting'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The two devices on every page of adding one (owner 2026-11-01: less bare).
        const SyncLink(),
        const SizedBox(height: 22),
        Text(l.addCodeWaitTitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 8),
        Text(l.addCodeWaitLead, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4)),
        const SizedBox(height: 14),
        Text(l.syncWaitLeft(left),
            textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, fontFeatures: const [FontFeature.tabularFigures()])),
      ],
    );
  }
}

/// The new device while it knocks on the Wi-Fi for the old one: what to do on the old
/// one, and after a while what usually stops them finding each other (2026-12-09
/// review: the page showed only a picture and Cancel).
class AddCodeSearching extends StatefulWidget {
  const AddCodeSearching({super.key});

  /// Mockups: the hints that come after [late].
  static bool debugLate = false;
  static const late = Duration(seconds: 20);

  @override
  State<AddCodeSearching> createState() => _AddCodeSearchingState();
}

class _AddCodeSearchingState extends State<AddCodeSearching> {
  Timer? _timer;
  bool _late = AddCodeSearching.debugLate;

  @override
  void initState() {
    super.initState();
    if (!_late) _timer = Timer(AddCodeSearching.late, () => mounted ? setState(() => _late = true) : null);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final hint = TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4);
    return Column(
      key: const ValueKey('add-code-searching'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const SyncLink(),
        const SizedBox(height: 22),
        Text(l.addCodeSearching,
            textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 8),
        GuideText(l.restoreFromDeviceInviteAt(oldDevicePath(l, invite: true)), key: const ValueKey('add-code-how'), textAlign: TextAlign.center, style: hint),
        if (_late) ...[
          const SizedBox(height: 14),
          Text(l.syncNearbyNone, key: const ValueKey('add-code-late'), textAlign: TextAlign.center, style: hint),
          if (Device.iOS) ...[
            const SizedBox(height: 6),
            GuideText(l.syncFindLocalNetwork, textAlign: TextAlign.center, style: hint),
          ],
        ],
      ],
    );
  }
}

/// A code to type on the other device: the new one's 8 digits once it found the old one,
/// then the 4 the old one shows back.
class AddCodeShown extends StatelessWidget {
  const AddCodeShown({super.key, required this.code});
  final String code;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      key: const ValueKey('add-code-shown'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SyncLink(moving: false),
        const SizedBox(height: 22),
        Text(l.addCodeShowTitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 18),
        Center(
          child: Container(
            key: const ValueKey('add-code-digits'),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
            decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(Ui.groupRadius)),
            child: Text(addCodeText(code),
                style: const TextStyle(fontSize: CsType.display, fontWeight: FontWeight.w800, letterSpacing: 2, fontFeatures: [FontFeature.tabularFigures()])),
          ),
        ),
      ],
    );
  }
}

/// The digits the other device shows, typed: the new one's 8 on the old device, then the
/// old one's 4 on the new device ([back]). [onCode] gets the digits alone.
class AddCodeEntry extends StatefulWidget {
  const AddCodeEntry({super.key, required this.onCode, this.left, this.back = false});
  final ValueChanged<String> onCode;
  /// After a wrong code: how many tries are left.
  final int? left;
  final bool back;

  @override
  State<AddCodeEntry> createState() => _AddCodeEntryState();
}

class _AddCodeEntryState extends State<AddCodeEntry> {
  final _text = TextEditingController();
  /// Sent once; a wrong code comes back as a new entry (keyed by the try).
  bool _sent = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _digits => _text.text.replaceAll(RegExp(r'\D'), '');
  int get _length => widget.back ? addBackDigits : addCodeDigits;
  bool get _ready => _digits.length == _length;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Column(
      key: const ValueKey('add-code-entry'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SyncLink(moving: false),
        const SizedBox(height: 22),
        Text(widget.back ? l.addCodeEnterBackTitle : l.addCodeEnterTitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 18),
        TextField(
          key: const ValueKey('add-code-field'),
          controller: _text,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.number,
          textAlign: TextAlign.center,
          inputFormatters: [_CodeFormatter(_length)],
          style: const TextStyle(fontSize: CsType.title1, fontWeight: FontWeight.w700, letterSpacing: 2, fontFeatures: [FontFeature.tabularFigures()]),
          decoration: InputDecoration(
            hintText: widget.back ? '0000' : '0000 - 0000',
            errorText: widget.left == null ? null : l.addCodeWrongLeft(widget.left!),
          ),
          // The last digit is the answer; no Next to tap (owner 2026-11-02).
          onChanged: (_) {
            if (_ready && !_sent) {
              _sent = true;
              widget.onCode(_digits);
            }
          },
        ),
      ],
    );
  }
}

/// Digits only, at most [length], shown as "1234 - 5678" (or "1234").
class _CodeFormatter extends TextInputFormatter {
  _CodeFormatter(this.length);
  final int length;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue value) {
    var d = value.text.replaceAll(RegExp(r'\D'), '');
    if (d.length > length) d = d.substring(0, length);
    final text = d.length > 4 ? '${d.substring(0, 4)} - ${d.substring(4)}' : d;
    return TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }
}

/// How adding a device ended when it did not: on either device, one message and nothing
/// to try again here (after three wrong codes or three wrong passwords).
enum AddCodeEnd { wrongCode, wrongPassword, alreadyHere }

class AddCodeEnded extends StatelessWidget {
  const AddCodeEnded({super.key, required this.end});
  final AddCodeEnd end;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final (title, lead) = switch (end) {
      AddCodeEnd.wrongCode => (l.addCodeWrong, l.addCodeWrongLead),
      AddCodeEnd.wrongPassword => (l.addPasswordWrong, l.addPasswordWrongLead),
      AddCodeEnd.alreadyHere => (l.restoreAlreadyHere, l.restoreAlreadyHereLead),
    };
    return Column(
      key: ValueKey('add-code-ended-${end.name}'),
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.gpp_bad_rounded, size: 64, color: Color(0xFFFF9500)),
        const SizedBox(height: 18),
        Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 8),
        Text(lead, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.4)),
      ],
    );
  }
}
