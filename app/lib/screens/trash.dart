import 'package:flutter/material.dart';
import '../file_kinds.dart';
import 'package:flutter/services.dart';

import '../hidden_features.dart';
import '../item_kind.dart';
import '../l10n/app_localizations.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/private_thumb.dart';
import '../widgets/confirm_delete.dart';
import '../widgets/drag_select.dart';
import '../widgets/item_menu.dart';
import '../widgets/selectable_row.dart';
import '../widgets/selection_bar.dart';
import '../widgets/toast.dart';
import '../widgets/vault_bar.dart';
import 'common.dart';
import '../bulk_text.dart';
import '../widgets/entry_row.dart' show entryIcon;
import 'file_view.dart';
import 'item_info.dart';
import 'quick_look.dart';
import '../top_secret_mode.dart';
import '../sync/auto_sync.dart';

/// Recently deleted (owner 2026-10-26, "cho tử tế"): items stay here, still encrypted, for
/// 30 days, then go for good. Laid out like the vault: photos and videos as a grid of
/// thumbnails, then notes, recordings and files as rows, each with the days it has left;
/// items deleted for good on another device carry a mark. A tap shows the item, a long
/// press opens its menu (Restore · Info · Delete for good, the same as the preview's bar),
/// or turns into a drag that selects. Select (at the bottom) picks several, and the
/// selection bar acts on the selection only: there is no "Restore all" or "Delete all"
/// (owner: too dangerous). Deleting for good always asks first. The vault reloads when it
/// closes.
class TrashScreen extends StatefulWidget {
  const TrashScreen({super.key});

  @override
  State<TrashScreen> createState() => _TrashScreenState();
}

/// The kinds, in the order they show (the vault's sections).
const _sections = [VaultSection.library, VaultSection.note, VaultSection.password, VaultSection.audio, VaultSection.file];

/// Top secret reads no thumbnail (ADR 0005): photos and videos are rows with their kind's
/// icon among the files, as in the vault, not a grid of empty squares (owner 2026-11-01).
VaultSection _sectionOf(rust.ItemInfo it) => switch (it.kind) {
      ItemKind.photo || ItemKind.video => TopSecretMode.on ? VaultSection.file : VaultSection.library,
      ItemKind.note => VaultSection.note,
      ItemKind.audio => VaultSection.audio,
      ItemKind.login || ItemKind.otp || ItemKind.codes => VaultSection.password,
      _ => VaultSection.file,
    };

class _TrashScreenState extends State<TrashScreen> {
  List<rust.ItemInfo>? _items;
  /// Items another device deleted for good, held here (not synced, owner 2026-10-25).
  Set<String> _held = const {};
  final Map<String, Future<Uint8List>> _thumbnails = {};
  final Set<String> _picked = {};
  bool _selectMode = false;
  bool get _selecting => _selectMode || _picked.isNotEmpty;
  void _endSelect() {
    _selectMode = false;
    _picked.clear();
  }

  /// The items in the order they show, for a hold-and-drag selection.
  List<String> _order = const [];
  late final _drag = DragSelect(
    order: () => _order,
    selected: () => _picked,
    onBegin: () => setState(() => _selectMode = true),
    onChanged: (next) => setState(() => _picked
      ..clear()
      ..addAll(next)),
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _drag.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await rust.listTrash();
      final held = await rust.listHeld();
      final all = [...items, ...held]..sort((a, b) => (b.deletedMs?.toInt() ?? 0).compareTo(a.deletedMs?.toInt() ?? 0));
      if (mounted) {
        setState(() {
          _items = all;
          _held = {for (final h in held) h.id};
          _picked.removeWhere((id) => !all.any((i) => i.id == id));
        });
      }
    } catch (e) {
      // Not "nothing deleted": the list could not be read, and says so.
      if (!mounted) return;
      setState(() => _items = const []);
      final l = AppLocalizations.of(context);
      showToast(context, e is rust.VaultError ? vaultErrorText(l, e) : withCode(l, l.errorOpen, e), icon: Icons.error_outline_rounded);
    }
  }

  List<rust.ItemInfo> get _chosen => (_items ?? const <rust.ItemInfo>[]).where((i) => _picked.contains(i.id)).toList();

  /// What was deleted, before deciding: the same preview as in the vault (the picture,
  /// the video, the note's first lines, the recording, the file), with Restore, Info and
  /// Delete for good, and how long it stays.
  Future<void> _preview(rust.ItemInfo it) async {
    // Top secret previews nothing but notes (ADR 0005): the details only; Restore and
    // Delete for good stay in the long-press menu.
    // A secure item: its details too; it is never shown outside its own page (ADR 0009).
    // A kind from a newer version: the details only, nothing to show.
    if ((TopSecretMode.on && it.kind != ItemKind.note) || ItemKind.isEntry(it.kind) || !ItemKind.isKnown(it.kind)) {
      return showItemInfo(context, it, held: _held.contains(it.id));
    }
    final pick = await QuickLook.show(context, it,
        vaultId: '', trash: TrashLook(daysLeft: trashDaysLeft(it), held: _held.contains(it.id)));
    if (!mounted) return;
    if (pick == QuickLook.restoreRequest) await _restore([it], asked: true);
    // Asked in the preview already.
    if (pick == QuickLook.purgeRequest) await _deleteForGood([it], asked: true);
  }

  void _open(rust.ItemInfo it) => _selecting ? _toggle(it) : _preview(it);

  /// Restoring asks first too ([asked]: the preview did), owner 2026-10-27.
  Future<void> _restore(List<rust.ItemInfo> items, {bool asked = false}) async {
    if (items.isEmpty) return;
    if (!asked) {
      final name = items.length == 1 ? items.first.name : null;
      if (!await confirmRestore(context, count: items.length, name: name, held: items.any((i) => _held.contains(i.id))) ||
          !mounted) {
        return;
      }
    }
    var failed = 0;
    for (final it in items) {
      try {
        _held.contains(it.id) ? await rust.restoreHeld(id: it.id) : await rust.restoreItem(id: it.id);
      } catch (_) {
        failed++;
      }
    }
    if (!mounted) return;
    setState(_endSelect);
    await _load();
    if (!mounted) return;
    // All back: the list shows it. Some not: said, with both counts.
    final said = restoredText(AppLocalizations.of(context), restored: items.length - failed, failed: failed);
    if (said != null) showToast(context, said, icon: Icons.error_outline_rounded);
  }

  /// Deleting for good always asks first ([asked]: the preview did).
  Future<void> _deleteForGood(List<rust.ItemInfo> items, {bool asked = false}) async {
    if (items.isEmpty) return;
    if (!asked) {
      final ok = await confirmDeleteForGood(context,
          count: items.length,
          name: items.length == 1 ? shownName(AppLocalizations.of(context), items.first) : null,
          othersKeep: !items.every((i) => _held.contains(i.id)));
      if (!ok || !mounted) return;
    }
    var failed = 0;
    for (final it in items) {
      try {
        _held.contains(it.id) ? await rust.purgeHeld(id: it.id) : await rust.deleteItem(id: it.id);
        _thumbnails.remove(it.id);
      } catch (_) {
        failed++;
      }
    }
    AutoSync.changedOutOfList();
    if (!mounted) return;
    setState(_endSelect);
    await _load();
    if (!mounted) return;
    final said = deletedForGoodText(AppLocalizations.of(context), deleted: items.length - failed, failed: failed);
    if (said != null) showToast(context, said, icon: Icons.error_outline_rounded);
  }

  /// A long press: the same actions, icons and order as the preview's bar (owner
  /// 2026-10-26). In Select mode it selects, as in the vault.
  Future<void> _menu(rust.ItemInfo it) async {
    if (_selecting) return _toggle(it);
    final l = AppLocalizations.of(context);
    await showItemMenu(context, title: shownName(l, it), entries: [
      MenuEntry(Icons.restore_from_trash_outlined, l.restore, () => _restore([it]), key: const ValueKey('menu-restore')),
      MenuEntry(Icons.info_outline_rounded, l.info, () => showItemInfo(context, it, held: _held.contains(it.id)),
          key: const ValueKey('menu-info')),
      MenuEntry(Icons.delete_forever_outlined, l.deleteForGoodShort, () => _deleteForGood([it]),
          danger: true, key: const ValueKey('menu-purge')),
    ]);
  }

  void _toggle(rust.ItemInfo it) {
    HapticFeedback.selectionClick();
    setState(() => _picked.contains(it.id) ? _picked.remove(it.id) : _picked.add(it.id));
  }

  Future<Uint8List> _thumb(String id) =>
      // Top secret reads no thumbnail (ADR 0005).
      TopSecretMode.on ? Future.value(Uint8List(0)) : _thumbnails[id] ??= rust.itemThumbnail(id: id);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final items = _items;
    // Two parts (owner 2026-10-27): what you deleted (synced, as everything else), then
    // what another device deleted for good, kept only here and no longer synced. Each
    // by kind, as the vault.
    List<rust.ItemInfo> kind(VaultSection s, bool held) => [
          for (final it in items ?? const <rust.ItemInfo>[])
            if (_sectionOf(it) == s && _held.contains(it.id) == held) it,
        ];
    final mine = {for (final s in _sections) s: kind(s, false)};
    final held = {for (final s in _sections) s: kind(s, true)};
    final hasHeld = held.values.any((v) => v.isNotEmpty);
    final hasMine = mine.values.any((v) => v.isNotEmpty);
    _order = [
      for (final part in [mine, held])
        for (final s in _sections)
          for (final it in part[s]!) it.id,
    ];
    List<Widget> part(Map<VaultSection, List<rust.ItemInfo>> by) => [
          for (final s in _sections)
            if (by[s]!.isNotEmpty) ...[
              SliverToBoxAdapter(child: _SectionTitle(sectionLabel(l, s), by[s]!.length)),
              if (s == VaultSection.library) _grid(by[s]!) else _rows(by[s]!),
            ],
        ];
    final all = items != null && items.isNotEmpty && _picked.length == items.length;
    // Swipe back pops null and the vault reloads anyway. While selecting, Back ends the
    // selection first, as in the vault.
    return MenuPointer(
      child: PopScope(
        canPop: !_selecting,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(_endSelect);
        },
        child: Scaffold(
          appBar: AppBar(
            title: Text(!_selecting
                ? l.recentlyDeleted
                : _picked.isEmpty
                    ? l.selectItems
                    : l.selectedCount(_picked.length)),
            // Select in the header's ⋯, as in the vault's sections (docs/design-language.md).
            actions: [
              // Select is its only entry: none while selecting is hidden (hidden_features.dart).
              if (selectShown && !_selecting && items != null && items.isNotEmpty)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: Ui.side - 4),
                  child: GlassButton(
                    key: const ValueKey('trash-more'),
                    icon: Icons.more_horiz,
                    tooltip: l.more,
                    onTap: () => showItemMenu(context, entries: [
                      MenuEntry(Icons.check_circle_outline_rounded, l.select, () => setState(() => _selectMode = true),
                          key: const ValueKey('trash-select')),
                    ]),
                  ),
                ),
            ],
          ),
          body: items == null
              ? const Center(child: CircularProgressIndicator())
              : items.isEmpty
                  ? const _Empty()
                  : DragSelectArea(
                      drag: _drag,
                      child: Scrollbar(
                        child: CustomScrollView(
                          key: const ValueKey('trash-list'),
                          slivers: [
                            SliverToBoxAdapter(child: _Summary(items)),
                            const SliverToBoxAdapter(child: _Lead()),
                            if (hasMine && hasHeld)
                              SliverToBoxAdapter(child: _PartTitle(l.trashMineTitle, key: const ValueKey('trash-part-mine'))),
                            ...part(mine),
                            if (hasHeld) ...[
                              SliverToBoxAdapter(
                                child: _PartTitle(l.trashHeldTitle, note: l.trashHeldNote, key: const ValueKey('trash-part-held')),
                              ),
                              ...part(held),
                            ],
                            const SliverToBoxAdapter(child: SizedBox(height: 24)),
                          ],
                        ),
                      ),
                    ),
          // While selecting, the
          // vault's selection bar with Restore and Delete for good (red), acting on the
          // selection only.
          bottomNavigationBar: (items == null || items.isEmpty)
              ? null
              : _selecting
                  ? SelectionBar(
                      enabled: _picked.isNotEmpty,
                      onDone: () => setState(_endSelect),
                      allSelected: all,
                      onSelectAll: () => setState(() {
                        all ? _picked.clear() : _picked.addAll(items.map((i) => i.id));
                      }),
                      actions: [
                        SelectionAction(Icons.restore_from_trash_rounded, l.restore, () => _restore(_chosen),
                            key: const ValueKey('trash-restore')),
                        SelectionAction(Icons.delete_forever_rounded, l.deleteForGoodShort, () => _deleteForGood(_chosen),
                            color: recordRed(context), key: const ValueKey('trash-purge')),
                      ],
                    )
                  : null,
        ),
      ),
    );
  }

  /// Photos and videos: squares 2 px apart, inside the page's one gutter with the cards'
  /// rounded corners (owner 2026-10-26: one left edge for the whole page).
  Widget _grid(List<rust.ItemInfo> media) {
    final l = AppLocalizations.of(context);
    const cols = 3;
    final n = media.length;
    final rows = (n + cols - 1) ~/ cols;
    const r = Radius.circular(_cardRadius);
    // The block's outer corners, on the tiles that make them.
    BorderRadius corners(int i) {
      final row = i ~/ cols, col = i % cols;
      return BorderRadius.only(
        topLeft: i == 0 ? r : Radius.zero,
        topRight: row == 0 && (col == cols - 1 || i == n - 1) ? r : Radius.zero,
        bottomLeft: row == rows - 1 && col == 0 ? r : Radius.zero,
        bottomRight: i == n - 1 || (row == rows - 2 && col == cols - 1 && n % cols != 0) ? r : Radius.zero,
      );
    }
    return SliverPadding(
      padding: const EdgeInsetsDirectional.fromSTEB(_gutter, 0, _gutter, 4),
      sliver: SliverGrid(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: cols, mainAxisSpacing: 2, crossAxisSpacing: 2),
      delegate: SliverChildBuilderDelegate(
        (context, i) {
          final it = media[i];
          return DragSelectItem(
            key: ValueKey('trash-${it.id}'),
            id: it.id,
            drag: _drag,
            onMenu: () => _menu(it),
            child: ClipRRect(
              borderRadius: corners(i),
              child: _Tile(
              item: it,
              thumbnail: _thumb(it.id),
              days: l.daysLeft(trashDaysLeft(it)),
              held: _held.contains(it.id),
              selected: _picked.contains(it.id),
              selecting: _selecting,
              onTap: () => _open(it),
            ),
            ),
          );
        },
        childCount: media.length,
      ),
      ),
    );
  }

  /// Notes, recordings or files: one card of rows, as in the vault.
  Widget _rows(List<rust.ItemInfo> list) {
    final c = CsColors.of(context);
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(_gutter, 0, _gutter, 4),
        child: Material(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(_cardRadius),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final (i, it) in list.indexed) ...[
                if (i > 0) Divider(height: 1, indent: 70, color: c.border.withValues(alpha: .6)),
                DragSelectItem(
                  key: ValueKey('trash-${it.id}'),
                  id: it.id,
                  drag: _drag,
                  onMenu: () => _menu(it),
                  child: _Row(
                    item: it,
                    held: _held.contains(it.id),
                    selected: _picked.contains(it.id),
                    selecting: _selecting,
                    onTap: () => _open(it),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The page's one left edge (as the vault's lists): the lead, the titles, the grid and
/// the cards all start here.
const _gutter = 12.0;
const _cardRadius = 14.0;

/// How many and how big, as under every vault tab's title (owner 2026-11-04). No Drive
/// cloud: the part kept only on this device is not synced.
class _Summary extends StatelessWidget {
  const _Summary(this.items);

  final List<rust.ItemInfo> items;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final bytes = items.fold<BigInt>(BigInt.zero, (a, i) => a + i.sizeBytes);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(_gutter, 0, _gutter, 8),
      child: Text('${l.itemsCount(items.length)} · ${fileSize(bytes)}',
          key: const ValueKey('trash-count'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w600, color: CsColors.of(context).muted)),
    );
  }
}

/// The line on top: the 30-day rule, in a few words (owner 2026-10-26).
class _Lead extends StatelessWidget {
  const _Lead();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(_gutter, 4, _gutter, 0),
      child: Row(
        children: [
          Icon(Icons.auto_delete_rounded, size: 18, color: c.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              key: const ValueKey('trash-lead'),
              l.trashNote,
              style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.3),
            ),
          ),
        ],
      ),
    );
  }
}

/// One of the page's two parts: what you deleted, what another device deleted for good.
class _PartTitle extends StatelessWidget {
  const _PartTitle(this.text, {super.key, this.note});
  final String text;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(_gutter, 26, _gutter, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          if (note != null) ...[Icon(Icons.devices_rounded, size: 20, color: c.muted), const SizedBox(width: 8)],
          Expanded(child: Text(text, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w800, letterSpacing: -.2))),
        ]),
        if (note != null) ...[
          const SizedBox(height: 4),
          Text(note!, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.35)),
        ],
      ]),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text, this.count);
  final String text;
  final int count;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(_gutter, 18, _gutter, 8),
        child: Text.rich(
          TextSpan(children: [
            TextSpan(text: text),
            TextSpan(text: '  $count', style: TextStyle(color: CsColors.of(context).muted, fontWeight: FontWeight.w600)),
          ]),
          style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w700),
        ),
      );
}

/// Nothing deleted: say what this place is for.
class _Empty extends StatelessWidget {
  const _Empty();

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            key: const ValueKey('trash-empty'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.delete_outline_rounded, size: 48, color: c.muted),
              const SizedBox(height: 14),
              Text(l.trashEmptyTitle, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(l.trashEmptyBody, textAlign: TextAlign.center, style: TextStyle(color: c.muted, height: 1.5)),
            ],
          ),
        ),
      ),
    );
  }
}

/// A deleted photo or video: its thumbnail, the days it has left, a video's play mark and
/// length, a mark when it was deleted on another device, the selection circle.
class _Tile extends StatelessWidget {
  const _Tile({
    required this.item,
    required this.thumbnail,
    required this.days,
    required this.held,
    required this.selected,
    required this.selecting,
    required this.onTap,
  });
  final rust.ItemInfo item;
  final Future<Uint8List> thumbnail;
  final String days;
  final bool held;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;

  static const _shadow = [Shadow(color: Color(0x88000000), blurRadius: 6)];

  static String _length(int ms) {
    final s = (ms / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    final video = item.kind == ItemKind.video;
    final duration = item.durationMs;
    return Semantics(
      label: item.name,
      button: true,
      image: true,
      child: GestureDetector(
      onTap: onTap,
      child: ColoredBox(
        color: c.soft,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<Uint8List>(
              future: thumbnail,
              builder: (context, snap) {
                final bytes = snap.data;
                if (bytes == null || bytes.isEmpty) {
                  // No preview stored (an old video): its kind, as in the vault.
                  return video
                      ? const ColoredBox(color: Color(0xFF2A3133), child: Icon(Icons.movie_rounded, color: Colors.white54))
                      : const SizedBox.expand();
                }
                return PrivateThumb(bytes);
              },
            ),
            // A light shade at the foot so the white marks read on any picture.
            const Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: 34,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00000000), Color(0x55000000)],
                    ),
                  ),
                ),
              ),
            ),
            PositionedDirectional(start: 5, bottom: 4, child: _DaysLeft(days)),
            if (video)
              PositionedDirectional(
                end: 5,
                bottom: 5,
                child: Row(
                  key: const ValueKey('trash-video-mark'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 15, shadows: _shadow),
                    if (duration != null)
                      Text(_length(duration.toInt()),
                          style: const TextStyle(color: Colors.white, fontSize: CsType.caption1, fontWeight: FontWeight.w600, shadows: _shadow)),
                  ],
                ),
              ),
            // Deleted on another device: a mark, so it is told apart.
            if (held)
              const PositionedDirectional(
                start: 5,
                top: 5,
                child: Icon(Icons.devices_rounded, key: ValueKey('trash-held'), size: 18, color: Colors.white, shadows: _shadow),
              ),
            if (selected) const ColoredBox(color: Color(0x40FFFFFF)),
            if (selecting)
              PositionedDirectional(
                top: 5,
                end: 5,
                child: Icon(selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                    size: 22, color: Colors.white, shadows: _shadow),
              ),
          ],
        ),
      ),
      ),
    );
  }
}

/// A deleted note, recording or file: its kind, name, and the days it has left (and that
/// another device deleted it, when it did).
class _Row extends StatelessWidget {
  const _Row({required this.item, required this.held, required this.selected, required this.selecting, required this.onTap});
  final rust.ItemInfo item;
  final bool held;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    final icon = switch (item.kind) {
      ItemKind.login || ItemKind.otp || ItemKind.codes => entryIcon(item.kind),
      ItemKind.note => Icons.book_rounded,
      ItemKind.audio => Icons.mic_none_rounded,
      _ => fileIcon(item),
    };
    final days = l.daysLeft(trashDaysLeft(item));
    return SelectableRow(
      selected: selected,
      selecting: selecting,
      onTap: onTap,
      // The long press is the [DragSelectItem]'s around it (menu, or drag to select).
      onLongPress: null,
      child: Row(
        children: [
          // A file wears its kind's badge, as in the Files list (FileKindBadge).
          if (item.kind == ItemKind.file)
            FileKindBadge(name: item.name, mime: item.mime)
          else
            Container(
              width: 42,
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: c.soft, borderRadius: BorderRadius.circular(8)),
              child: Icon(icon, color: primary),
            ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(shownName(l, item), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.body)),
                const SizedBox(height: 2),
                Row(
                  children: [
                    if (held) ...[
                      Icon(Icons.devices_rounded, key: const ValueKey('trash-held'), size: 14, color: c.muted),
                      const SizedBox(width: 4),
                    ],
                    Flexible(
                      child: Text(
                        held
                            ? '${l.trashHeldLabel} · $days'
                            : '${ItemKind.isKnown(item.kind) ? fileSize(item.sizeBytes) : l.needsNewerVersion} · $days',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.muted, fontSize: CsType.footnote),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DaysLeft extends StatelessWidget {
  const _DaysLeft(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => DecoratedBox(
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(8)),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          child: Text(text, style: const TextStyle(color: Colors.white, fontSize: CsType.caption2, fontWeight: FontWeight.w700)),
        ),
      );
}
