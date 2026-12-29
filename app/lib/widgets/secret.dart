import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import '../lock_guard.dart';
import '../lock_resume.dart';
import '../platform.dart';
import '../theme.dart';
import 'text_styles.dart';
import '../words_export.dart';

/// A secret shown for people (the Secret Key): hidden until "Show" is tapped, hidden again
/// after 30 seconds or when the app goes to the background, so a person or a camera
/// nearby does not catch it by chance (docs/security.md, secrets on screen).
class SecretText extends StatefulWidget {
  const SecretText({super.key, required this.text, required this.style, this.builder});
  final String text;
  final TextStyle style;
  /// Draws the secret itself, shown or masked (the Recovery Key's numbered words);
  /// without it, the text or a fixed row of dots.
  final Widget Function(BuildContext context, bool shown)? builder;

  @override
  State<SecretText> createState() => _SecretTextState();
}

class _SecretTextState extends State<SecretText> with WidgetsBindingObserver, VaultLockAware {
  static const _showFor = Duration(seconds: 30);
  bool _shown = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _hide?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _shown) _set(false);
  }

  /// Shown when the vault locked: hidden again behind the lock (the page stays).
  @override
  void vaultLocking() {
    if (_shown) _set(false);
  }

  void _set(bool shown) {
    _hide?.cancel();
    if (shown) _hide = Timer(_showFor, () => _set(false));
    if (mounted) setState(() => _shown = shown);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    // Same length and dashes, so the layout does not jump; every other character hidden.
    // Always the same dots, so the mask does not tell the key's length.
    const masked = '••••-••••-••••-••••';
    return Column(
      children: [
        if (widget.builder != null)
          widget.builder!(context, _shown)
        else if (_shown)
          CopyAware(child: SelectableText(widget.text, contextMenuBuilder: copyAwareMenu, textAlign: TextAlign.center, style: widget.style))
        else
          Text(masked, textAlign: TextAlign.center, style: widget.style.copyWith(color: c.muted)),
        const SizedBox(height: 8),
        TextButton.icon(
          key: const ValueKey('secret-show'),
          onPressed: () => _set(!_shown),
          icon: Icon(_shown ? Icons.visibility_off_rounded : Icons.visibility_rounded, size: 18),
          label: Text(_shown ? l.secretHide : l.secretShow),
        ),
      ],
    );
  }
}

/// A text field for a password or a key: hidden while typed, with an eye to show it.
class SecretField extends StatefulWidget {
  const SecretField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.errorText,
    this.enabled = true,
    this.capitalization = TextCapitalization.none,
    this.onChanged,
    this.onSubmitted,
    this.multiline = false,
    this.paste = false,
    this.openFile = true,
    this.shown,
    this.autofillHints,
    this.fieldKey,
    this.contextMenuBuilder,
  });

  /// The text menu (Copy through the secure clipboard for a secure item's secrets).
  final EditableTextContextMenuBuilder? contextMenuBuilder;

  /// With [paste], also the Open file button where the build has one (the 24 words).
  final bool openFile;

  /// Whether the secret shows in clear, when the page decides too (a generated password
  /// is shown at once); the eye flips it. Null: the field keeps its own.
  final ValueNotifier<bool>? shown;

  /// The text field's own key, for tests and mockups.
  final Key? fieldKey;

  /// For the system's password manager (ADR 0008): `newPassword` where a vault password
  /// is set, so it offers a strong one and saves it; `password` where one is typed to
  /// open. None for the 24 words, and none in a Top secret vault.
  final Iterable<String>? autofillHints;

  /// A Paste button (the 24 words come from a password manager or a note; the clipboard
  /// is emptied after, so the words do not linger there) and, in a build with
  /// [wordsExport], an Open file button (the .txt that build saves, owner 2026-10-29).
  final bool paste;

  /// Long secrets (24 words): once shown, the field grows to several lines.
  final bool multiline;

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? errorText;
  final bool enabled;
  final TextCapitalization capitalization;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<SecretField> createState() => _SecretFieldState();
}

/// The words from a file (the .txt "Save to a file" writes, or any text with the 24
/// words): numbered lines ("1. word") in order, otherwise the whole text. Null when none
/// was picked or the build keeps the words in the app ([wordsExport]).
Future<String?> openWordsFile() async {
  if (!wordsExport) return null;
  LockGuard.allowAway();
  XFile? file;
  try {
    file = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'text', extensions: ['txt'], mimeTypes: ['text/plain'], uniformTypeIdentifiers: ['public.plain-text']),
    ]);
  } finally {
    LockGuard.clear();
  }
  if (file == null) return null;
  final text = wordsFromText(await file.readAsString());
  // On phones the picker hands over its own copy in the app's temporary folder: it holds
  // the words in the clear, and goes now, not at the next sweep. On a computer the path
  // is the person's own file, and is left alone.
  if (Device.iOS || Device.android) {
    try {
      File(file.path).deleteSync();
    } catch (_) {}
  }
  return text.isEmpty ? null : text;
}

class _SecretFieldState extends State<SecretField> {
  bool _own = true;
  bool get _obscure => widget.shown == null ? _own : !widget.shown!.value;
  set _obscure(bool v) => widget.shown == null ? _own = v : widget.shown!.value = !v;

  @override
  void initState() {
    super.initState();
    widget.shown?.addListener(_changed);
  }

  @override
  void didUpdateWidget(SecretField old) {
    super.didUpdateWidget(old);
    if (old.shown != widget.shown) {
      old.shown?.removeListener(_changed);
      widget.shown?.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.shown?.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim();
    if (text == null || text.isEmpty || !mounted) return;
    widget.controller.text = text;
    widget.controller.selection = TextSelection.collapsed(offset: text.length);
    await Clipboard.setData(const ClipboardData(text: ''));
    widget.onChanged?.call(text);
  }

  Future<void> _openFile() async {
    final text = await openWordsFile();
    if (text == null || !mounted) return;
    widget.controller.text = text;
    widget.controller.selection = TextSelection.collapsed(offset: text.length);
    widget.onChanged?.call(text);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return TextField(
      key: widget.fieldKey,
      contextMenuBuilder: widget.contextMenuBuilder ?? _defaultMenu,
      controller: widget.controller,
      enabled: widget.enabled,
      obscureText: _obscure,
      minLines: 1,
      maxLines: _obscure || !widget.multiline ? 1 : 5,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textCapitalization: widget.capitalization,
      autofillHints: widget.autofillHints,
      decoration: InputDecoration(
        labelText: widget.label,
        hintText: widget.hint,
        errorText: widget.errorText,
        suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
          if (widget.paste)
            IconButton(
              key: const ValueKey('secret-paste'),
              tooltip: l.modePaste,
              icon: const Icon(Icons.content_paste_rounded),
              onPressed: widget.enabled ? _paste : null,
            ),
          if (widget.paste && widget.openFile && wordsExport)
            IconButton(
              key: const ValueKey('secret-open-file'),
              tooltip: l.wordsOpenFile,
              icon: const Icon(Icons.file_open_outlined),
              onPressed: widget.enabled ? _openFile : null,
            ),
          IconButton(
            tooltip: _obscure ? l.showPassword : l.hidePassword,
            icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ]),
      ),
      onChanged: widget.onChanged,
      onSubmitted: widget.onSubmitted,
    );
  }
}

Widget _defaultMenu(BuildContext context, EditableTextState state) =>
    AdaptiveTextSelectionToolbar.editableText(editableTextState: state);

/// The 24 words in a text: the numbered lines ("1. word") in order when there are any,
/// so the title and the note of the saved file are left out; otherwise the whole text.
String wordsFromText(String text) {
  final numbered = [
    for (final m in RegExp(r'^\s*\d+[.)]\s*(\S+)\s*$', multiLine: true).allMatches(text)) m.group(1)!,
  ];
  return numbered.isNotEmpty ? numbered.join(' ') : text.trim();
}
