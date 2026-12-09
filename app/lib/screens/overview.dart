import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../item_kind.dart';
import '../l10n/app_localizations.dart';
import '../platform.dart';
import '../src/rust/api/vault.dart' as rust;
import '../theme.dart';
import '../widgets/private_thumb.dart';
import '../widgets/selectable_row.dart';
import '../widgets/vault_bar.dart';
import 'search.dart' show MarkedText;
import '../top_secret_mode.dart';
import '../file_kinds.dart';
import '../widgets/file_name.dart';
import '../widgets/entry_row.dart';

/// The colour of each section, the same as the storage bar in Settings.
Color searchKindColor(VaultSection s) => sectionColor(s);

IconData searchKindIcon(VaultSection s) => switch (s) {
      VaultSection.home => Icons.home_rounded,
      VaultSection.note => Icons.book_rounded,
      VaultSection.library => Icons.photo_library_rounded,
      VaultSection.audio => Icons.mic_none_rounded,
      VaultSection.file => Icons.folder_rounded,
      VaultSection.password => Icons.key_rounded,
    };

VaultSection? sectionOf(rust.ItemInfo i) => switch (i.kind) {
      ItemKind.note => VaultSection.note,
      // Top secret has no Library (ADR 0005): its photos and videos are files.
      ItemKind.photo || ItemKind.video => TopSecretMode.on ? VaultSection.file : VaultSection.library,
      ItemKind.audio => VaultSection.audio,
      ItemKind.file => VaultSection.file,
      ItemKind.login || ItemKind.otp || ItemKind.codes => VaultSection.password,
      ItemKind.tag => null,
      // A kind from a newer version: among the files, opening nothing.
      _ => VaultSection.file,
    };


/// Everything in a vault at a glance (the home tab, and search before anything is
/// typed): the sections as tiles with their counts, the groups, and what was added
/// last. [header] sits on top (the home tab's search field and storage line).
class VaultOverview extends StatelessWidget {
  const VaultOverview({
    super.key,
    required this.items,
    required this.thumbnail,
    required this.onKind,
    this.onCategory,
    required this.onGroup,
    required this.onOpen,
    this.onMenu,
    this.onGroupMenu,
    this.header,
    this.bottomPad = 24,
    this.grid = false,
    this.columns = 3,
  });

  /// Everything in the vault, groups included.
  final List<rust.ItemInfo> items;
  final Future<Uint8List> Function(String id) thumbnail;
  final ValueChanged<VaultSection> onKind;
  /// The vault's own overview (owner 2026-11-03): one card, a row per kind of thing
  /// (photos, videos, notes, voice, documents, other files), each opening where it lives
  /// on its chip. None (search): the tiles by section.
  final ValueChanged<OverviewKind>? onCategory;
  final ValueChanged<rust.ItemInfo> onGroup;
  final ValueChanged<rust.ItemInfo> onOpen;
  /// A long press: the item's menu, or the group's (owner 2026-10-22).
  final ValueChanged<rust.ItemInfo>? onMenu;
  final ValueChanged<rust.ItemInfo>? onGroupMenu;
  final Widget? header;
  final double bottomPad;
  /// What was added last as a grid of tiles instead of rows (⋯ → View as grid).
  final bool grid;
  /// Tiles a row in the grid (pinched, 2 to 5).
  final int columns;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final things = items.where((i) => i.kind != ItemKind.tag).toList();
    int count(rust.ItemInfo tag) => things.where((i) => i.tagIds.contains(tag.id)).length;
    int held(VaultSection s) => things.where((i) => sectionOf(i) == s).length;
    // Most first, as the kinds below and the bar's tabs; a tie keeps the fixed order.
    final sections = [
      for (final s in VaultSection.values)
        if (held(s) > 0) s,
    ]..sort((a, b) => held(a) != held(b) ? held(b) - held(a) : a.index - b.index);
    // The kinds held; Passwords always (owner 2026-11-07: otherwise a vault without one
    // shows no way into Passwords), its count 0 until there is one.
    final kinds = [
      for (final k in OverviewKind.values)
        if (things.where((i) => overviewKindOf(i) == k).length case final n
            when n > 0 || (k == OverviewKind.password && vaultSections().contains(VaultSection.password)))
          (k, n),
    ]
      // Most first (owner 2026-11-07), as the bar ranks its tabs; a tie keeps the fixed
      // order of OverviewKind. Dart's sort is not stable, so the index breaks ties.
      ..sort((a, b) => a.$2 != b.$2 ? b.$2 - a.$2 : a.$1.index - b.$1.index);
    final recent = [...things]..sort((a, b) => b.createdMs.compareTo(a.createdMs));
    final groups = items.where((g) => g.kind == ItemKind.tag && count(g) > 0).toList();
    final favorites = recent.where((i) => i.isFavorite).toList();
    // A card of rows (favourites).
    Widget rows(List<rust.ItemInfo> list) => Material(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(Ui.groupRadius),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (final (i, it) in list.indexed) ...[
              if (i > 0) Divider(height: 1, indent: 70, color: c.border.withValues(alpha: .6)),
              OverviewRow(
                  item: it,
                  thumbnail: thumbnail,
                  onTap: () => onOpen(it),
                  onLongPress: onMenu == null ? null : () => onMenu!(it)),
            ],
          ]),
        );
    Widget title(String t) => Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(6, 18, 6, 10),
          child: Text(t, style: TextStyle(fontSize: CsType.footnote, fontWeight: FontWeight.w700, color: c.muted)),
        );
    return ListView(
      padding: EdgeInsetsDirectional.fromSTEB(Ui.groupSide, 0, Ui.groupSide, bottomPad),
      children: [
        ?header,
        if (onCategory != null && kinds.isNotEmpty) ...[
          title(l.searchKinds),
          KindCard(kinds: kinds, onTap: onCategory!),
        ] else if (sections.isNotEmpty) ...[
          title(l.searchKinds),
          // Two a row on a phone, all in one row on a computer, each as tall as on the
          // phone (owner 2026-10-28: on a MacBook four tiles stood 200 px tall, mostly empty).
          LayoutBuilder(builder: (context, box) => GridView(
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: box.maxWidth >= 560 ? sections.length.clamp(2, 4) : 2,
              mainAxisExtent: 76,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
            ),
            children: [
              for (final s in sections)
                KindTile(
                  key: ValueKey('search-kind-${s.name}'),
                  section: s,
                  label: sectionLabel(l, s),
                  count: things.where((i) => sectionOf(i) == s).length,
                  onTap: () => onKind(s),
                ),
            ],
          )),
        ],
        // What the person marked: always on the home page, all of it.
        if (favorites.isNotEmpty) ...[
          title(l.favorites),
          KeyedSubtree(key: const ValueKey('home-favorites'), child: rows(favorites)),
        ],
        if (groups.isNotEmpty) ...[
          title(l.searchGroups),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final g in groups) GroupChip(
                  name: g.name,
                  count: count(g),
                  onTap: () => onGroup(g),
                  onLongPress: onGroupMenu == null ? null : () => onGroupMenu!(g))],
          ),
        ],
        // Everything, newest first, as far as the person scrolls (owner 2026-10-31: not
        // only the last few). One child per row or row of tiles, so the list builds
        // only what is on screen.
        if (recent.isNotEmpty) title(l.searchRecent),
        if (grid)
          for (var r = 0; r < recent.length; r += columns)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(children: [
                for (var i = r; i < r + columns; i++) ...[
                  if (i > r) const SizedBox(width: 10),
                  Expanded(
                    child: i < recent.length
                        ? OverviewTile(
                            item: recent[i],
                            thumbnail: thumbnail,
                            onTap: () => onOpen(recent[i]),
                            onLongPress: onMenu == null ? null : () => onMenu!(recent[i]))
                        : const SizedBox.shrink(),
                  ),
                ],
              ]),
            )
        else
          for (final (i, it) in recent.indexed)
            Material(
              key: ValueKey('recent-${it.id}'),
              color: Theme.of(context).cardColor,
              borderRadius: BorderRadius.vertical(
                top: Radius.circular(i == 0 ? 14 : 0),
                bottom: Radius.circular(i == recent.length - 1 ? 14 : 0),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                if (i > 0) Divider(height: 1, indent: 70, color: c.border.withValues(alpha: .6)),
                OverviewRow(
                    item: it,
                    thumbnail: thumbnail,
                    onTap: () => onOpen(it),
                    onLongPress: onMenu == null ? null : () => onMenu!(it)),
              ]),
            ),
      ],
    );
  }
}

/// An item's mark, filling its box: the photo for a picture or video, the kind's icon
/// and colour for a file ([FileKindBadge]), the section's icon for a note or recording.
class ItemMark extends StatelessWidget {
  const ItemMark({super.key, required this.item, required this.thumbnail, this.big = false});
  final rust.ItemInfo item;
  final Future<Uint8List> Function(String id) thumbnail;
  final bool big;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    final s = sectionOf(item) ?? VaultSection.file;
    final color = searchKindColor(s);
    return LayoutBuilder(
      builder: (context, box) => s == VaultSection.library
          ? ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: FutureBuilder<Uint8List>(
                future: thumbnail(item.id),
                builder: (context, snap) =>
                    snap.hasData && snap.data!.isNotEmpty ? PrivateThumb(snap.data!) : ColoredBox(color: c.soft),
              ),
            )
          : s == VaultSection.file
              ? FileKindBadge(name: item.name, mime: item.mime, width: box.maxWidth, height: box.maxHeight, big: big)
              : s == VaultSection.password
              ? EntryBadge(kind: item.kind, width: box.maxWidth, height: box.maxHeight, big: big)
              : DecoratedBox(
                  decoration: BoxDecoration(color: color.withValues(alpha: .16), borderRadius: BorderRadius.circular(12)),
                  child: Icon(searchKindIcon(s), color: color, size: big ? 34 : 24),
                ),
    );
  }
}

/// An item as a tile in the home page's grid: its mark, then its name.
class OverviewTile extends StatelessWidget {
  const OverviewTile({super.key, required this.item, required this.thumbnail, required this.onTap, this.onLongPress});
  final rust.ItemInfo item;
  final Future<Uint8List> Function(String id) thumbnail;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final name = item.name.isEmpty
        ? l.untitledNote
        : item.kind == ItemKind.audio
            ? item.name.replaceAll(RegExp(r'\.m4a$'), '')
            : item.name;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      borderRadius: BorderRadius.circular(Ui.groupRadius),
      child: Container(
        decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(Ui.groupRadius)),
        padding: const EdgeInsetsDirectional.fromSTEB(8, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 1,
              child: Stack(fit: StackFit.expand, children: [
                ItemMark(item: item, thumbnail: thumbnail, big: true),
                // A picture's extension on its corner; a file's is in its mark already.
                if (sectionOf(item) == VaultSection.library)
                  PositionedDirectional(start: 6, bottom: 6, child: ExtensionTag(item.name)),
              ]),
            ),
            const SizedBox(height: 6),
            // The extension is on the mark (owner 2026-10-31): the name alone here.
            Text(!ItemKind.isKnown(item.kind)
                    ? AppLocalizations.of(context).needsNewerVersion
                    : item.kind == ItemKind.note || item.kind == ItemKind.audio ? name : nameWithoutExtension(name),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.footnote, height: 1.25)),
          ],
        ),
      ),
    );
  }
}

/// One item: its kind's tile (or the photo), its name and date.
class OverviewRow extends StatelessWidget {
  const OverviewRow({super.key, required this.item, required this.thumbnail, required this.onTap, this.onLongPress});
  final rust.ItemInfo item;
  final Future<Uint8List> Function(String id) thumbnail;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final name = item.name.isEmpty
        ? l.untitledNote
        : item.kind == ItemKind.audio
            ? item.name.replaceAll(RegExp(r'\.m4a$'), '')
            : item.name;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 12, 10),
        child: Row(
          children: [
            SizedBox.square(dimension: 46, child: ItemMark(item: item, thumbnail: thumbnail)),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: FileNameText(name, style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w400)),
                      ),
                      if (item.isFavorite) ...[const SizedBox(width: 5), const FavoriteStar()],
                    ],
                  ),
                  const SizedBox(height: 3),
                  // A secure item: its account and web site, as in its list.
                  Text(!ItemKind.isKnown(item.kind)
                          ? l.needsNewerVersion
                          : ItemKind.isEntry(item.kind) && entryLine(item).isNotEmpty
                          ? entryLine(item)
                          : MaterialLocalizations.of(context).formatShortDate(dateOf(item.createdMs)),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.muted, fontSize: CsType.footnote)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A section on the empty search screen: its colour, symbol, name and how many.
/// What the overview counts: each row is what a tap shows (Library or Files on a chip).
enum OverviewKind { photo, video, note, password, audio, document, other }

/// Where [i] is counted on the overview. In an everyday vault a photo or video file
/// (imported as a file) is a file, as Files lists it; in Top secret, with no Library,
/// it is a photo or a video.
OverviewKind? overviewKindOf(rust.ItemInfo i) => switch (i.kind) {
      ItemKind.photo => OverviewKind.photo,
      ItemKind.video => OverviewKind.video,
      ItemKind.note => OverviewKind.note,
      ItemKind.audio => OverviewKind.audio,
      ItemKind.login || ItemKind.otp || ItemKind.codes => OverviewKind.password,
      ItemKind.file => switch (fileGroupOf(fileKindOf(i.name, i.mime))) {
          FileGroup.photo when TopSecretMode.on => OverviewKind.photo,
          FileGroup.video when TopSecretMode.on => OverviewKind.video,
          FileGroup.document => OverviewKind.document,
          _ => OverviewKind.other,
        },
      ItemKind.tag => null,
      _ => OverviewKind.other,
    };

/// The kinds on the overview, small tiles in a grid: icon and count, the name under.
class KindCard extends StatelessWidget {
  const KindCard({super.key, required this.kinds, required this.onTap});
  final List<(OverviewKind, int)> kinds;
  final ValueChanged<OverviewKind> onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    (IconData, Color, String) look(OverviewKind k) => switch (k) {
          OverviewKind.photo => (Icons.photo_rounded, sectionColor(VaultSection.library), l.kindPhotos),
          OverviewKind.video => (FileKind.video.icon, FileKind.video.color, l.fileGroupVideos),
          OverviewKind.note => (Icons.book_rounded, sectionColor(VaultSection.note), l.kindNotes),
          OverviewKind.audio => (Icons.mic_rounded, sectionColor(VaultSection.audio), l.modeAudio),
          OverviewKind.document => (FileKind.document.icon, FileKind.document.color, l.fileGroupDocuments),
          OverviewKind.other => (Icons.folder_rounded, sectionColor(VaultSection.file), l.fileGroupOtherFiles),
          OverviewKind.password => (Icons.key_rounded, sectionColor(VaultSection.password), l.modePassword),
        };
    // Three a row on a phone (owner 2026-11-03: a row each took too much room), all in
    // one row on a wide window.
    return LayoutBuilder(builder: (context, box) => GridView(
      key: const ValueKey('kind-card'),
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: box.maxWidth >= 560 ? kinds.length.clamp(3, 6) : 3,
        mainAxisExtent: 84,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
      ),
      children: [
        for (final (k, n) in kinds)
          Material(
            key: ValueKey('kind-row-${k.name}'),
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.circular(Ui.radius - 6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => onTap(k),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(12, 12, 10, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(color: look(k).$2.withValues(alpha: .16), borderRadius: BorderRadius.circular(8)),
                      child: Icon(look(k).$1, color: look(k).$2, size: 18),
                    ),
                    const Spacer(),
                    // None yet: the count fainter, the tile the same.
                    Text('$n',
                        style: TextStyle(fontSize: CsType.subhead, color: n == 0 ? c.muted.withValues(alpha: .5) : c.muted)),
                  ]),
                  const Spacer(),
                  Text(look(k).$3,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w700)),
                ]),
              ),
            ),
          ),
      ],
    ));
  }
}

class KindTile extends StatelessWidget {
  const KindTile({super.key, required this.section, required this.label, required this.count, required this.onTap});
  final VaultSection section;
  final String label;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = searchKindColor(section);
    final c = CsColors.of(context);
    return Material(
      color: Theme.of(context).cardColor,
      borderRadius: BorderRadius.circular(Ui.radius),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: color.withValues(alpha: .16), borderRadius: BorderRadius.circular(12)),
                child: Icon(searchKindIcon(section), color: color, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.callout, fontWeight: FontWeight.w700)),
                    Text('$count', style: TextStyle(color: c.muted, fontSize: CsType.footnote)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A group: tap opens it in the vault, a long press shows its menu.
class GroupChip extends StatelessWidget {
  const GroupChip({super.key, required this.name, required this.count, required this.onTap, this.onLongPress, this.query = ''});
  final String name;
  final int count;
  final String query;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    return Material(
      color: Theme.of(context).cardColor,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          height: Ui.chip,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.sell_rounded, size: 18, color: c.muted),
              const SizedBox(width: 8),
              MarkedText(name, query, style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w600)),
              const SizedBox(width: 6),
              Text('$count', style: TextStyle(color: c.muted, fontSize: CsType.footnote)),
            ],
          ),
        ),
      ),
    );
  }
}

