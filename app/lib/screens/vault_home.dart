import 'dart:math' as math;
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/gestures.dart';
import 'package:intl/intl.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../autofill.dart';
import '../biometric.dart';
import '../lock_resume.dart';
import '../l10n/app_localizations.dart';
import '../lock_guard.dart';
import '../platform.dart';
import '../secret_key_store.dart';
import '../src/rust/api/vault.dart' as rust;
import '../sync/awake.dart';
import '../theme.dart';
import '../build_info.dart';
import '../widgets/beta_tag.dart';
import '../temp_files.dart';
import '../test_login.dart';
import '../originals.dart';
import '../prefs.dart';
import '../privacy.dart';
import '../widgets/private_thumb.dart';
import '../widgets/brand.dart';
import '../widgets/identity.dart';
import '../widgets/vault_bar.dart';
import 'backup_password.dart';
import 'camera.dart';
import 'common.dart';
import 'emergency_kit.dart';
import 'kit_password.dart';
import 'change_key.dart';
import 'file_view.dart';
import 'welcome.dart';
import 'photo_viewer.dart';
import 'quick_look.dart';
import 'note.dart';
import 'recorder.dart';
import '../widgets/item_menu.dart';
import '../widgets/ask.dart';
import '../widgets/cs_switch.dart';
import '../widgets/confirm_delete.dart';
import '../widgets/drag_select.dart';
import '../widgets/selection_bar.dart';
import 'desk_table.dart';
import 'item_info.dart';
import '../widgets/native_bar.dart';
import 'overview.dart';
import 'search.dart';
import 'new_vault.dart' show wordsUncheckedPref;
import 'settings.dart';
import 'tour.dart';
import 'trash.dart';
import 'unlock.dart';
import 'video_view.dart';
import '../capture_name.dart';
import '../bulk_text.dart';
import '../send_names.dart';
import '../widgets/working_card.dart';
import '../hidden_features.dart';
import '../entries/entry.dart';
import '../item_kind.dart';
import '../widgets/edge_swipe_back.dart';
import '../widgets/selectable_row.dart';
import '../widgets/toast.dart';
import '../widgets/second_place.dart';
import '../sync/auto_sync.dart';
import '../sync/sync_screen.dart';
import '../sync/sync_status.dart';
import 'history.dart';
import '../open_guard.dart';
import '../vault_close.dart';
import 'wide_home.dart';
import '../widgets/readable.dart';
import '../top_secret_mode.dart';
import 'top_secret_page.dart';
import 'sealed_item.dart';
import '../file_kinds.dart';
import '../widgets/file_name.dart';
import 'plain_text_view.dart';
import 'entry_steps.dart';
import 'password_check.dart';
import 'password_import.dart';
import 'entry_page.dart';
import '../widgets/entry_row.dart';
import '../widgets/code_row.dart';
import '../widgets/guide_text.dart';

/// Inside an open vault (docs/ui.md, vault bar): a large title, the tags as a row of
/// chips, the content edge to edge, and floating glass at the bottom: the lock, the four
/// sections, and the main action above the lock. Locks on leaving the
/// app, after 2 minutes without a touch, or with the lock button.
class VaultHomeScreen extends StatefulWidget {
  /// For the mockup renders: the vault's icon shows after opening (off for still shots).
  static bool debugReveal = true;


  const VaultHomeScreen({super.key, required this.libraryDir, required this.vault, this.tour});

  final String libraryDir;
  final rust.VaultInfo vault;
  /// Just made or restored here: the quick tour shows once the vault has opened.
  final TourKind? tour;

  @override
  State<VaultHomeScreen> createState() => _VaultHomeScreenState();
}

class _VaultHomeScreenState extends State<VaultHomeScreen> with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late rust.VaultInfo _vault = widget.vault;
  bool _locked = false;
  /// An import stopped by the vault locking (files added, files picked), told at the
  /// next unlock.
  (int, int)? _importStopped;
  List<rust.ItemInfo>? _items;
  /// Decrypted previews, in memory only, dropped with this screen.
  final Map<String, Future<Uint8List>> _thumbnails = {};
  /// Thumbnails already read: a square scrolled back into view shows its picture on its
  /// first frame instead of an empty one (a flicker all over a fast scroll).
  final Map<String, Uint8List> _thumbReady = {};
  /// Photos per row; pinch to change, like Photos.
  /// Library columns (pinch), remembered across launches (owner 2026-10-22).
  /// Until pinched: four, five on a phone this wide or wider (iPhone Duo's inner
  /// display, 669 pt; owner 2026-11-17).
  int? _colsSet = _colSteps.contains(int.tryParse(Prefs.read('library-columns') ?? ''))
      ? int.parse(Prefs.read('library-columns')!)
      : null;
  int get _cols => _colsSet ?? (MediaQuery.sizeOf(context).width >= wideishPhone ? 5 : 4);
  void _setCols(int n) {
    Prefs.write('library-columns', '$n');
    setState(() => _colsSet = n);
  }
  static const _colSteps = [3, 4, 5, 7];
  double _scaleStart = 1;

  /// Tiles per row in the files' and the home page's grids, pinched like the library
  /// (owner 2026-10-31), each remembered (Prefs `<pref>`).
  static const _tileSteps = [2, 3, 4, 5];
  int _tileCols(String pref) {
    final n = int.tryParse(Prefs.read(pref) ?? '');
    return _tileSteps.contains(n) ? n! : 3;
  }

  /// [child] that a pinch makes hold more tiles a row (in) or fewer (out).
  Widget _pinchTiles(String pref, Widget child) => GestureDetector(
        onScaleStart: (_) => _scaleStart = 1,
        onScaleUpdate: (d) {
          if (d.pointerCount < 2) return;
          final now = _tileCols(pref);
          final at = _tileSteps.indexOf(now);
          int? next;
          if (d.scale < _scaleStart * .8 && at < _tileSteps.length - 1) next = _tileSteps[at + 1];
          if (d.scale > _scaleStart * 1.25 && at > 0) next = _tileSteps[at - 1];
          if (next == null) return;
          _scaleStart = d.scale;
          Prefs.write(pref, '$next');
          setState(() {});
        },
        child: child,
      );
  /// What the vault shows, picked in the bottom capsule.
  late VaultSection _section = startSection();
  /// A section opened from the add sheet stays offered while empty (a voice memo
  /// being recorded, a note being written), until another is picked.
  bool _keepSection = false;
  /// The vault's icon after unlocking: on unless turned off in Settings.
  late final bool _revealOn = VaultHomeScreen.debugReveal &&
      revealIconOn() &&
      // Reduced motion: no icon coming and going before the content.
      !WidgetsBinding.instance.platformDispatcher.accessibilityFeatures.disableAnimations;
  /// The + column is open; [_hover] is the way under a finger sliding up from +.
  bool _adding = false;
  /// The column stays on screen while it closes.
  bool _addShown = false;
  AddWhat? _hover;
  /// The way whose second choices the add card shows in place of the four ways.
  AddWhat? _addWay;
  ScrollController _addScroll = ScrollController();
  final _actionKey = GlobalKey();
  /// What the quick tour points at (tour.dart).
  final _settingsKey = GlobalKey();
  final _tabsKey = GlobalKey();
  final _barKey = GlobalKey();
  final _lockKey = GlobalKey();
  final _contentKey = GlobalKey();
  final _tilesKey = GlobalKey();
  /// Settings → Quick tour was tapped: the tour runs here once Settings has closed.
  bool _tourAgain = false;
  final _recorder = GlobalKey<RecorderViewState>();
  bool _recordingNow = false;
  static const _tintApp = false;

  /// The tag open on top of the sections ("Hộ chiếu"): every section then shows only
  /// what carries it. None: everything.
  String? _tagId;
  /// The chip picked over Passwords: one kind (`ItemKind.login`…), or null for all.
  String? _entryKind;
  /// The chip picked over Files.
  FileGroup _fileGroup = FileGroup.all;
  /// The chip picked over the Library: all, photos or videos.
  FileGroup _libraryGroup = FileGroup.all;
  /// A wide window (iPad, computer): three columns, and the item open beside the list.
  bool _wide = false;
  rust.ItemInfo? _focus;

  /// A wide window's right-hand column (owner 2026-10-28: two columns, not three): the
  /// list, an open item, Settings, Recently deleted and Sync all show here, the sidebar
  /// stays beside them.
  final _mainNav = GlobalKey<NavigatorState>();

  /// The sidebar's Add button and the wide window's body: the ways to add drop from
  /// just under the button.
  final _wideAddKey = GlobalKey();
  final _wideBodyKey = GlobalKey();

  Offset _wideAddDrop() {
    final button = _wideAddKey.currentContext?.findRenderObject() as RenderBox?;
    final body = _wideBodyKey.currentContext?.findRenderObject() as RenderBox?;
    if (button == null || body == null || !button.hasSize) return const Offset(16, 120);
    return body.globalToLocal(button.localToGlobal(Offset(0, button.size.height + 8)));
  }

  /// Where a page opens: the right-hand column on a wide window, else over everything.
  BuildContext get _pageContext => _wide ? (_mainNav.currentContext ?? context) : context;

  /// Back to the list in the right-hand column (a sidebar choice).
  /// Sync, from the home page's cloud, its nudge or the wide window's left column: in a
  /// wide window it opens on the right, the left column stays (owner 2026-10-29: the
  /// cloud opened it over the whole window).
  /// The sync banner comes and goes with the last automatic sync.
  void _syncFailedChanged() {
    if (mounted) setState(() {});
  }

  void _openSync() {
    if (_wide) setState(_mainBack);
    pushPage<void>(_pageContext,
        title: AppLocalizations.of(context).syncTitle,
        grouped: true,
        builder: (_) => SyncScreen(libraryDir: widget.libraryDir, onSynced: _reload));
  }

  void _mainBack() {
    _mainNav.currentState?.popUntil((r) => r.isFirst);
    _focus = null;
  }
  /// Library columns in a wide window: as many as fit.
  int _wideCols = 6;
  /// Long-press selection: ids picked for Delete / Send.
  final Set<String> _selected = {};
  /// Select mode, from the Select button: rows show their circles even with nothing
  /// chosen yet. A long press opens an item's menu instead (owner 2026-10-22).
  bool _selectMode = false;
  bool get _selecting => _selectMode || _selected.isNotEmpty;
  void _endSelect() {
    _selectMode = false;
    _selected.clear();
  }
  /// The items of the section on show, in their order, for a hold-and-drag selection.
  List<String> _dragOrder = const [];
  /// Hold an item, then drag across others: they are selected (lib/widgets/drag_select.dart).
  late final _drag = DragSelect(
    order: () => _dragOrder,
    selected: () => _selected,
    onBegin: () => setState(() => _selectMode = true),
    onChanged: (next) => setState(() => _selected
      ..clear()
      ..addAll(next)),
  );
  /// Note previews (second line on), decrypted on demand, in memory only.
  final Map<String, Future<String>> _previews = {};

  static final bool _desktop = Device.macOS || Device.windows || Device.linux;
  bool _canBio = false;
  bool _bioOn = false;
  Timer? _idleTimer;
  /// Out of the app with the vault still open: for a picker or the share sheet, or with
  /// "Lock as soon as I leave the app" off. Measured on [AwayClock].
  AwayClock? _away;
  /// Locks at the auto-lock time while away, if the app still runs then.
  Timer? _awayTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // What has been in Recently deleted for 30 days goes for good, then list.
    rust.purgeExpired(nowMs: nowMs()).catchError((_) => 0).whenComplete(_reload);
    // Google Drive kept up to date while the vault is open, when turned on.
    AutoSync.start(onSynced: _reload);
    AutoSync.failed.addListener(_syncFailedChanged);
    Settings.apply(); // screenshots allowed while a test build's test vault is open
    // A test build's test vault shows thumbnails clearly too (owner 2026-11-04).
    thumbsRevealed.value = false;
    TestLogin.isOpen().then((test) {
      if (test && mounted) thumbsRevealed.value = true;
    });
    _bioOn = rust.biometricEnabled();
    BiometricUnlock.available().then((k) {
      if (mounted) setState(() => _canBio = k != null);
    });
    LockGuard.onActivity = _touch;
    // From here on this page locks the vault; until now that was the guard of the opening.
    OpenGuard.handedOver();
    PinStore.vouch();
    // A vault opening here: pages another vault kept under the lock are gone.
    vaultLock.reset();
    // iOS says when a screenshot was taken (it can't stop one): blocked, it came out black,
    // so say why and how to allow one; not blocked, it sits in Photos unencrypted. A card in
    // the middle that stays until closed (owner 2026-10-22: the toast was small and quick).
    PrivacyCover.onScreenshot = () {
      if (mounted) _screenshotNotice();
    };
    // Design B (the whole app in the vault's colour) is off since 2026-10-20: it often
    // looked wrong. The palette code stays in theme.dart; turn it back on here.
    if (_tintApp) WidgetsBinding.instance.addPostFrameCallback((_) => vaultTint.value = _color);
    // Touches anywhere count, also on the note editor or viewer pushed above this screen.
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    _touch();
    if (_revealOn) _reveal.forward();
    if (widget.tour case final kind?) {
      // After the vault's icon has come and gone, so the tour opens on the vault itself.
      Future<void>.delayed(Duration(milliseconds: _revealOn ? 1500 : 400), () => _showTour(kind));
    }
  }

  /// The quick tour: tips over this page, each pointing at the real thing (owner
  /// 2026-10-26).
  Future<void> _showTour(TourKind kind) async {
    // The items first: an empty vault has the add tiles where the + would be.
    for (var i = 0; i < 20 && mounted && _items == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!mounted || _locked || _items == null) return;
    // Back on the vault's own page, out of whatever was open.
    if (_adding) _closeAdd();
    setState(() {
      _endSelect();
      _tagId = null;
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final tips = _tourTips(AppLocalizations.of(context), kind);
    // The User guide, and the first tour after a vault is made (owner 2026-10-29: it must
    // show the settings too, Sync and security), go on into Settings, counting on (6/9).
    final settings = kind != TourKind.restored;
    final end = await showCoachTour(context, tips, total: settings ? tips.length + SettingsScreen.guideTipCount : null);
    if (!mounted || _locked) return;
    if (end == TourEnd.done && settings) _openSettings(guideFrom: tips.length);
  }

  /// Where [key]'s widget is on screen, if it is.
  static Rect? _rectOf(GlobalKey key) => _boxRect(key.currentContext);

  static Rect? _boxRect(BuildContext? context) {
    final box = context?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// The first item showing in the content (a row, a tile), for "tap, hold, drag".
  Rect? _firstItemRect() {
    final area = _rectOf(_contentKey);
    final root = _contentKey.currentContext;
    if (area == null || root == null) return null;
    Rect? found;
    void visit(Element e) {
      if (found != null) return;
      final w = e.widget;
      if (w is OverviewRow || w is _MediaTile || w is _NoteRow || w is _FileRow || w is _FileTile) {
        final r = _boxRect(e);
        // Fully on screen and clear of the floating bar at the bottom.
        if (r != null && r.top >= area.top && r.bottom <= area.bottom - _bottomRoom) {
          found = r;
          return;
        }
      }
      e.visitChildren(visit);
    }
    root.visitChildElements(visit);
    return found;
  }

  /// The home tab in the bar, where holding locks.
  Rect? _homeTabRect() {
    Rect? found;
    void visit(Element e) {
      if (found != null) return;
      if (e.widget.key == const ValueKey('home-tab')) {
        found = _boxRect(e);
        return;
      }
      e.visitChildren(visit);
    }
    _barKey.currentContext?.visitChildElements(visit);
    return found;
  }

  List<TourTip> _tourTips(AppLocalizations l, TourKind kind) {
    final empty = _empty;
    Rect? tilesOr(GlobalKey key) => empty ? _rectOf(_tilesKey) : _rectOf(key);
    final tabs = _rectOf(_tabsKey) ?? (nativeBarOn() ? _rectOf(_barKey) : null);
    final lockButton = _rectOf(_lockKey);
    final holdHome = lockButton == null && _noLockButton() && !nativeBarOn() ? _homeTabRect() : null;
    return [
      TourTip(
          id: 'add', target: () => tilesOr(_actionKey), title: l.tipAddTitle, body: l.tipAddBody),
      TourTip(
          id: 'items',
          target: () => empty ? _rectOf(_tilesKey) : (_firstItemRect() ?? _rectOf(_contentKey)),
          title: l.tipItemsTitle,
          // Picking many is hidden for now (hidden_features.dart): the tip does not teach
          // it (2026-12-09 review: people tried, nothing happened).
          body: !selectShown ? l.tipItemsOpenBody : (empty ? l.tipItemsEmptyBody : l.tipItemsBody)),
      if (tabs != null)
        TourTip(
            id: 'tabs',
            target: () => _rectOf(_tabsKey) ?? _rectOf(_barKey),
            title: l.tipBarTitle,
            body: l.tipBarBody),
      TourTip(
          id: 'settings', target: () => _rectOf(_settingsKey), title: l.settings, body: l.tipSettingsBody),
      if (kind != TourKind.restored) ...[
        // The lock: its button, else the home tab that locks when held, else Settings
        // (where Auto-lock is). With "Lock as soon as I leave" off, leaving does not lock
        // at once: that tip points at Settings and says so.
        if (!Settings.lockOnLeave)
          TourTip(id: 'lock', target: () => _rectOf(_settingsKey), title: l.tipLockTitle, body: l.tipLockAwayBody)
        else if (lockButton != null)
          TourTip(id: 'lock', target: () => _rectOf(_lockKey), title: l.tipLockTitle, body: l.tipLockButtonBody)
        else if (holdHome != null)
          TourTip(id: 'lock', target: _homeTabRect, title: l.tipLockTitle, body: l.tipLockHoldBody)
        else
          TourTip(id: 'lock', target: () => _rectOf(_settingsKey), title: l.tipLockTitle, body: l.tipLockBody),
        // No "Set up sync now" button (owner 2026-10-29: it ended the tour half-read):
        // the tour goes on into Settings, to Sync first.
        TourTip(
          id: 'copy',
          target: () => _rectOf(_settingsKey),
          title: l.tourCopyTitle,
          body: l.tourCopyBody,
          note: l.tourSafeKeys,
        ),
      ],
    ];
  }

  /// Settings → User guide: Settings closes, the guide runs over this page, then on into
  /// Settings.
  void _replayTour() => _tourAgain = true;

  /// Which vault just opened: on the plain page, its icon comes in as the unlock effect
  /// ends, holds, fades; only then does the content show (docs/ui.md). Vaults have no name.
  late final AnimationController _reveal =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1300));

  @override
  void dispose() {
    AutoSync.failed.removeListener(_syncFailedChanged);
    AutoSync.stop();
    Settings.apply();
    PrivacyCover.onScreenshot = null;
    _drag.dispose();
    _addScroll.dispose();
    _reveal.dispose();
    _idleTimer?.cancel();
    _awayTimer?.cancel();
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    if (LockGuard.onActivity == _touch) LockGuard.onActivity = null;
    final mine = _color;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (vaultTint.value == mine) vaultTint.value = null;
    });
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _onPointer(PointerEvent e) {
    if (e is PointerDownEvent) _touch();
  }

  void _touch() {
    _idleTimer?.cancel();
    _idleTimer = Timer(Duration(minutes: Settings.autoLockMinutes), () {
      if (!mounted) return;
      // A sync waiting or running counts as use: nobody touches the phone while it works.
      if (Awake.busy) return _touch();
      // Allowed away (just copied a password): it counts as use, the wait starts again.
      if (LockGuard.away) return _touch();
      _lock();
    });
  }

  Duration get _awayLimit => Duration(minutes: Settings.autoLockMinutes);
  /// How long the app had allowed leaving for, as it left ([LockGuard.left]).
  Duration? _awayAllowed;
  /// The closing animation is under way: what locks once it covers the vault. Leaving the
  /// app stops the animation, so leaving runs it at once.
  VoidCallback? _closing;

  /// A computer's window hidden this long counts as leaving (see didChangeAppLifecycleState).
  static const _windowGrace = Duration(seconds: 3);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _closing?.call();
      if (_locked || _away != null) return;
      _awayAllowed = LockGuard.left;
      final leaveLocks = Settings.lockOnLeave;
      // Leaving locks at once (the default), unless the app itself sent the person out.
      // On a computer the window reports itself hidden for a moment while it is resized,
      // tiled or made full screen (owner 2026-10-28: every resize asked for the PIN): it
      // locks once hidden for [_windowGrace].
      if (leaveLocks && !LockGuard.away && !Device.desktop) return _lock(animate: false);
      _away = AwayClock.start();
      if (leaveLocks && !LockGuard.away) {
        _idleTimer?.cancel();
        _awayTimer?.cancel();
        _awayTimer = Timer(_windowGrace, () {
          if (mounted && _away != null) _lock(animate: false);
        });
        return;
      }
      // Sent out by the app (a picker, a copy): it locks when that time is up even if the
      // person never comes back, so the vault is not left open in the background.
      final allowed = _awayAllowed;
      if (leaveLocks && allowed != null) {
        _idleTimer?.cancel();
        _awayTimer?.cancel();
        _awayTimer = Timer(allowed, () {
          if (mounted && _away != null) _lock(animate: false);
        });
        return;
      }
      // "Lock as soon as I leave" off: the auto-lock time runs from now, not from the
      // last touch. The app switcher still shows the cover, not the vault.
      if (!leaveLocks) {
        _idleTimer?.cancel();
        _awayTimer?.cancel();
        _awayTimer = Timer(_awayLimit, () {
          if (mounted && _away != null) _lock(animate: false);
        });
      }
    } else if (state == AppLifecycleState.resumed && _away != null) {
      final gone = _away!.elapsed;
      _away = null;
      _awayTimer?.cancel();
      LockGuard.clear();
      // Back in time: the vault shows again. Too late: it locks before anything shows.
      // Sent out by the app itself (a picker, a copy): the time it was given counts, on a
      // computer too (its 3-second window grace is for resizing, not for a picker).
      final allowed = _awayAllowed;
      _awayAllowed = null;
      final late = allowed == null || gone > allowed;
      final tooLong = Settings.lockOnLeave
          ? (allowed != null ? late : gone > (Device.desktop ? _windowGrace : const Duration(seconds: 60)))
          : gone >= _awayLimit && late;
      if (tooLong) {
        _lock(animate: false);
      } else {
        _touch();
      }
    }
  }

  Future<void> _reload() async {
    try {
      final items = await rust.listItems();
      if (!mounted) return;
      // Hidden groups are left out of every list, chip and count here (hidden_features.dart).
      final first = _items == null;
      setState(() {
        _items = groupsShown ? items : items.where((i) => i.kind != ItemKind.tag).toList();
        // A vault with nothing in it opens on its welcome, whatever tab was used last.
        if (first && vaultSections().every((s) => s == VaultSection.home || _countIn(s) == 0)) {
          _section = VaultSection.home;
        }
      });
      AutoSync.seen(items); // a change here: a sync follows shortly
      Autofill.syncHints(_vault.id, items); // iOS keyboard suggestions
      _blurTip();
      _wordsTip();
      _autofillTip();
    } on rust.VaultError catch (e) {
      if (!mounted) return;
      if (e == rust.VaultError.locked) return _lock(animate: false);
      setState(() => _items = const []);
      _snack(vaultErrorText(AppLocalizations.of(context), e));
    }
  }

  Color get _color => colorById(_vault.color).color;

  /// Lock from the dock (or idle) plays the closing moment; leaving the app locks at once.
  void _lock({bool animate = true}) {
    if (_locked) return;
    _locked = true;
    _idleTimer?.cancel();
    _awayTimer?.cancel();
    _away = null;
    _awayAllowed = null;
    // Whatever leave the app had given ends with the lock.
    LockGuard.clear();
    forgetOwnerCheck();
    final nav = Navigator.of(context);
    var gone = false;
    void go() async {
      if (gone) return;
      gone = true;
      _closing = null;
      // First of all: nothing in the vault can be read from here on. Unsaved note text and
      // a recording in progress are still written, behind the lock screen: a sync at work
      // can hold those up for minutes, and the vault stayed on screen meanwhile. A failed
      // write is logged; locking goes on.
      final recorder = _recorder.currentState;
      final left = NoteScreen.lastSave;
      final saved = VaultClose.start([
        if (recorder != null)
          () async {
            LockGuard.filesSaving++;
            try {
              await recorder.stopAndSave();
            } finally {
              LockGuard.filesSaving--;
            }
          },
        // A note left a moment ago, its last words still being written.
        if (left != null) () => left,
      ]);
      // The pages kept under the lock let go first: players pause, typed passwords and
      // shown words go. A sync moving items goes on with its own hold on the vault, out of
      // the app's reach, and the lock screen shows how far it is.
      vaultLock.set(true);
      thumbsRevealed.value = false;
      Settings.apply();
      LockGuard.clearCopied();
      closeOpened(); // Quick Look or a share sheet showing a decrypted copy (iPhone), first
      // The video being played, and anything else decrypted for a moment; not yet while a
      // recording is being encrypted from there, then once it is in.
      if (LockGuard.filesSaving == 0) clearTemp();
      saved.then((_) {
        if (_locked) clearTemp();
      });
      _thumbnails.clear();
      _thumbReady.clear();
      _previews.clear(); // note text, decrypted
      dropDecodedPictures();
      // The lock covers the pages; what floats over them closes (as Cancel), and the item
      // names go until the vault opens again.
      nav.popUntil(keptOnLock);
      _mainNav.currentState?.popUntil(keptOnLock);
      if (mounted) setState(() => _items = null);
      final opened = await nav.push<rust.VaultInfo>(
        PageRouteBuilder<rust.VaultInfo>(
          transitionDuration: Duration.zero,
          pageBuilder: (_, _, _) =>
              UnlockScreen(libraryDir: widget.libraryDir, askBiometricNow: false, resumeVaultId: _vault.id),
        ),
      );
      // Another vault opened instead: this page is gone with the rest.
      if (opened == null || !mounted) return;
      setState(() {
        _vault = opened;
        _locked = false;
      });
      OpenGuard.handedOver();
      vaultLock.set(false);
      Settings.apply();
      _reload();
      _touch();
      // An import the lock cut short: how far it got.
      if (_importStopped case (final done, final total)?) {
        _importStopped = null;
        _snack(AppLocalizations.of(context).importStopped(done, total));
      }
    }

    if (animate) {
      _closing = go;
      playVaultSpin(context, opening: false, onCovered: go);
    } else {
      go();
    }
  }

  // ---------- adding ----------

  static bool get _hasCamera => Device.iOS || Device.android || debugCamera;

  /// The tabs of the bar: the overview and three kinds, held or not.
  List<VaultSection> get _bar => barSections(_countIn);

  /// The sections that hold something, in a fixed order (docs/ui.md, design language);
  /// and the one on show while it is empty, if it has a tab or was opened to add to.
  List<VaultSection> get _sections {
    final bar = _bar;
    final kinds = [
      for (final s in vaultSections())
        if (s != VaultSection.home && ((s == _section && (_keepSection || bar.contains(s))) || _countIn(s) > 0)) s,
    ];
    // The overview comes first whenever the vault holds anything.
    return kinds.isEmpty ? kinds : [VaultSection.home, ...kinds];
  }

  /// Nothing in the vault yet (tags alone do not count), and no empty section opened
  /// from the bar: the welcome with the add tiles, on the overview.
  bool get _empty => _items != null && _sections.isEmpty;

  /// The + in the middle (owner 2026-10-24): in notes, voice and files it does that
  /// section's one thing at once; in the library and on the overview it spreads a short
  /// row of ways. While recording it is the red stop (docs/ui.md, design language).
  Future<void> _mainAction() async {
    if (_recordingNow) return _recorder.currentState?.toggle();
    final direct = _directAdd;
    if (direct != null && !_adding) return _add(direct);
    setState(() {
      _adding = !_adding;
      if (_adding) _openAdd();
      _hover = null;
    });
  }

  /// Each opening starts with the nearest way by the button, the card on the four ways.
  void _openAdd() {
    if (!_addShown) {
      _addScroll.dispose();
      _addScroll = ScrollController();
    }
    _addShown = true;
    _addWay = null;
  }

  void _closeAdd() => setState(() {
        _adding = false;
        _hover = null;
      });

  /// A way picked in the add card, on a quick button or a tile: one with a second
  /// question shows its choices in the same card, where it is (owner 2026-11-07: never
  /// a second card or a page); the rest close the card and do it.
  void _pickAdd(AddWhat what) {
    if (hasSubChoices(what)) {
      HapticFeedback.selectionClick();
      setState(() {
        if (!_adding) {
          _adding = true;
          _openAdd();
        }
        _addWay = what;
        _hover = null;
      });
      return;
    }
    _closeAdd();
    _add(what);
  }

  /// ‹ in the add card: back to the four ways.
  void _addBack() => setState(() => _addWay = null);

  void _addGone() => setState(() {
        _addShown = false;
        _addWay = null;
      });

  /// One hand: keep the finger down from + and slide; the way level with it lights up.
  void _hoverAt(Offset at) {
    final found = AddColumn.wayAt(at);
    if (found != _hover) {
      if (found != null) HapticFeedback.selectionClick();
      setState(() => _hover = found);
    }
  }

  /// The quick buttons above +.
  List<(AddWhat, IconData, String)> _addWays() =>
      quickWays(AppLocalizations.of(context), _countIn, camera: _hasCamera);

  /// Every way, for the card above the quick buttons and the computer's Add.
  List<(AddWhat, IconData, String)> _allWays() =>
      addWays(AppLocalizations.of(context), camera: _hasCamera, voice: vaultSections().contains(VaultSection.audio));

  AddWhat? get _directAdd => addDirect(_section, camera: _hasCamera);

  /// How many items [s] holds, for ranking the bar's tabs and the quick buttons. Counted
  /// once each time the list changes (it is replaced, never changed in place): a build
  /// asks many times, and a big vault would walk every item for each ask.
  int _countIn(VaultSection s) {
    final items = _items ?? const <rust.ItemInfo>[];
    if (!identical(items, _countedItems)) {
      _countedItems = items;
      _counts = {
        for (final k in VaultSection.values) k: items.where((i) => _inSection(k, i)).length,
      };
    }
    return _counts[s] ?? 0;
  }

  List<rust.ItemInfo>? _countedItems;
  Map<VaultSection, int> _counts = const {};


  /// One way of adding, from the add card (its second choices answered there). The section
  /// it fills opens, and stays offered until something lands in it or another is picked.
  Future<void> _add(AddWhat way) async {
    // Photos / Files, Note / Voice and Password ask which in the add card ([_pickAdd]);
    // the camera opens on Photo, with Video one switch away inside it (owner 2026-11-07:
    // four ways, not seven).
    if (hasSubChoices(way)) return _pickAdd(way);
    final what = way == AddWhat.camera ? AddWhat.photo : way;
    final target = switch (what) {
      AddWhat.note => VaultSection.note,
      AddWhat.photo || AddWhat.video || AddWhat.photos => TopSecretMode.on ? VaultSection.file : VaultSection.library,
      AddWhat.voice => VaultSection.audio,
      AddWhat.file => VaultSection.file,
      AddWhat.password || AddWhat.login || AddWhat.otp || AddWhat.codes => VaultSection.password,
      AddWhat.camera || AddWhat.device || AddWhat.memo => _section,
    };
    setState(() {
      _section = target;
      _keepSection = true;
      _selected.clear();
    });
    switch (what) {
      case AddWhat.note:
        await _openNote(null);
      case AddWhat.photo:
        await _openCamera(video: false);
      case AddWhat.video:
        await _openCamera(video: true);
      case AddWhat.photos:
        await _import(photos: true);
      case AddWhat.file:
        await _import(photos: false);
      case AddWhat.login || AddWhat.otp || AddWhat.codes:
        await _newEntry(addEntryKind(what));
      case AddWhat.voice:
        WidgetsBinding.instance.addPostFrameCallback((_) => _recorder.currentState?.toggle());
        return; // stays open while recording; picking another section lets it go
      case AddWhat.camera || AddWhat.device || AddWhat.memo || AddWhat.password:
        return; // resolved above
    }
    if (_locked || !mounted) return;
    await _reload();
    if (mounted) setState(() => _keepSection = false);
  }

  Future<void> _openCamera({required bool video}) async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => CameraScreen(
        video: video,
        tagId: _tagId,
        onOpenLast: (item) => _openItem(item, [item]),
      ),
    ));
    if (!_locked) _reload();
  }

  /// A new secure item (ADR 0009): step by step, as a page (owner 2026-11-07), opening on
  /// the first step of the [kind] picked in the add card.
  Future<void> _newEntry(String? kind) {
    // Another kind than the chip chosen over Passwords: all of them, so the new one shows.
    if (_entryKind != null && kind != _entryKind) setState(() => _entryKind = null);
    return Navigator.of(_pageContext).push<rust.ItemInfo>(
      MaterialPageRoute(builder: (_) => Readable(child: EntryWizard(kind: kind, items: _items, tagId: _tagId))));
  }

  /// A login's password to the clipboard, from its menu: read now, copied as on its
  /// page (cleared after the set time).
  Future<void> _copyPassword(rust.ItemInfo item) async {
    final l = AppLocalizations.of(context);
    String password;
    try {
      password = Entry.decode(ItemKind.login, (await rust.entryJson(id: item.id)).json).password;
    } catch (e) {
      if (mounted) showToast(context, withCode(l, l.errorStorage, e), icon: Icons.error_outline_rounded);
      return;
    }
    if (!mounted || _locked) return;
    if (password.isEmpty) {
      showToast(context, l.copyPasswordNone, icon: Icons.info_outline_rounded);
      return;
    }
    await copySecret(context, password);
  }

  /// Logins from another password manager's CSV export (a review by two test users,
  /// 2026-12-11).
  Future<void> _importPasswords() async {
    await Navigator.of(_pageContext).push<int>(MaterialPageRoute(
        builder: (_) => Readable(child: PasswordImportScreen(items: _items ?? const [], tagId: _tagId))));
    if (mounted && !_locked) _reload();
  }

  /// Weak passwords and passwords used for several logins, found on this device.
  Future<void> _checkPasswords() async {
    await Navigator.of(_pageContext).push<void>(MaterialPageRoute(
        builder: (_) => Readable(child: PasswordCheckScreen(items: () => _items ?? const [], onOpen: _openEntry))));
  }

  /// A secure item opens as a page of its own, in Top secret too (ADR 0009): its rows,
  /// Edit and Delete. Never the preview over the page.
  Future<void> _openEntry(rust.ItemInfo item) async {
    final result = await Navigator.of(_pageContext).push<String>(MaterialPageRoute(
        builder: (_) => Readable(child: EntryScreen(item: item, menu: _viewerMenu, onChanged: _reload))));
    if (!mounted || _locked) return;
    _reload();
    if (result == EntryScreen.deleted) _trashed([item.id]);
  }

  Future<void> _openNote(rust.ItemInfo? item) async {
    NoteScreen.lastSave = null;
    NoteScreen.lastDeleted = null;
    final changed = await Navigator.of(context).push<bool>(MaterialPageRoute(
        builder: (_) => Readable(child: NoteScreen(item: item, tagId: item == null ? _tagId : null, vaultId: _vault.id))));
    // A swipe back pops null and saves behind the pop: wait for it, then reload.
    final pending = NoteScreen.lastSave;
    if (pending != null) {
      try {
        await pending;
      } catch (e) {
        if (mounted) showToast(context, withCode(AppLocalizations.of(context), AppLocalizations.of(context).errorStorage, e), icon: Icons.error_outline_rounded);
      }
    }
    final gone = NoteScreen.lastDeleted;
    if (!_locked && gone != null) _trashed([gone]);
    if (!_locked && changed != false) {
      _previews.clear();
      _reload();
    }
  }

  Future<void> _import({required bool photos}) async {
    final l = AppLocalizations.of(context);
    LockGuard.allowAway(LockGuard.forPicking);
    try {
      final picking = Stopwatch()..start();
      final batch = await Originals.pick(photos: photos);
      ImportStats.pickMs = picking.elapsedMilliseconds;
      if (batch.count == 0) return;
      if (!mounted) return await Originals.stopCopying();
      final done = ValueNotifier<int>(0);
      var cancel = false;
      final nav = Navigator.of(context);
      // The sheet's own route: locking closes it and puts the lock screen on top, and the
      // end of the import must not close that instead.
      Route<dynamic>? sheetRoute;
      final sheet = showModalBottomSheet<void>(
        context: context,
        isDismissible: false,
        enableDrag: false,
        builder: (context) {
          sheetRoute ??= ModalRoute.of(context);
          return _ImportSheet(total: batch.count, done: done, onCancel: () {
            cancel = true;
            Originals.stopCopying(); // what is still being copied is not wanted any more
          });
        },
      );
      final List<(rust.ItemInfo, String?)> picked;
      final tally = ImportTally();
      try {
        picked = await importPicked(batch, photos: photos, tally: tally, progress: (d, _) {
          done.value = d;
          LockGuard.activity(); // a long import is not idleness
        }, cancelled: () => cancel, realDates: true, mediaName: (kind, ext, at) => captureName(at, ext));
      } on rust.VaultError catch (e) {
        // Stopped by the lock: said once the vault is open again ([_lock]), not over
        // the lock screen.
        if (e == rust.VaultError.locked) _importStopped = (tally.files, batch.count);
        rethrow;
      } finally {
        final r = sheetRoute;
        if (r != null && r.isCurrent) {
          nav.pop();
        } else if (r != null && r.isActive) {
          nav.removeRoute(r);
        } else if (r == null && mounted && !_locked) {
          nav.pop(); // over before the sheet was even drawn
        }
        await sheet;
        done.dispose();
      }
      final added = [for (final p in picked) p.$1];
      // Added while a tag is open: they carry it.
      final tagId = _tagId;
      if (tagId != null && added.isNotEmpty) {
        await rust.setTag(itemIds: [for (final a in added) a.id], tagId: tagId, tagged: true);
      }
      // No "N added" message: the items appear at once, and the bar showed progress.
      if (mounted) _reload();
      // But files that did not go in are said (a file the phone could not hand over, one
      // the vault could not take): the person must not believe all of them are safe here.
      final missing = cancel ? 0 : batch.count - tally.files;
      if (missing > 0 && mounted && !_locked) {
        _snack(withCode(l, l.importNotAdded(missing, batch.count), tally.error ?? 'unreadable'));
      }
      // What went in (the first ones: a cancel only skips the rest) can be removed from
      // the phone, after asking here and then again by the system.
      final from = [for (final p in picked) ?p.$2];
      if (from.isNotEmpty && mounted) {
        await _offerDeleteOriginals(from, photos: photos);
      } else {
        await Originals.release();
      }
    } on rust.VaultError catch (e) {
      // Stopped by the lock: nothing to say over the lock screen.
      if (mounted && !_locked) _snack(vaultErrorText(l, e));
    } catch (e) {
      if (mounted && !_locked) _snack(withCode(l, l.errorStorage, e));
    } finally {
      LockGuard.clear();
    }
  }

  /// "Remove the originals from this phone?" after an import: the person decides here,
  /// then iOS or Android asks once more and does it.
  Future<void> _offerDeleteOriginals(List<String> ids, {required bool photos}) async {
    final l = AppLocalizations.of(context);
    // With no other device, no Drive and no backup file yet, removing the originals
    // leaves the vault as the only copy: the question says so.
    final onlyCopy = !await SecondPlaceNudge.exists();
    if (!mounted) return Originals.release();
    final yes = await showModalBottomSheet<bool>(
      context: context,
      builder: (context) => DeleteOriginalsSheet(count: ids.length, photos: photos, onlyCopy: onlyCopy),
    );
    if (yes != true) return Originals.release();
    LockGuard.allowAway(); // the system's own question takes the screen for a moment
    try {
      final r = await Originals.delete(ids, photos: photos);
      if (!mounted || r.cancelled) return;
      if (r.failed > 0) {
        _snack(withCode(l, l.originalsFailed(r.failed), 'delete-originals'));
      } else if (r.deleted > 0) {
        _snack(l.originalsDeleted(r.deleted));
      }
    } catch (e) {
      if (mounted) _snack(withCode(l, l.originalsFailed(ids.length), e));
    } finally {
      LockGuard.clear();
    }
  }

  // ---------- menu ----------

  /// The backup password is needed before the first backup: set it (with the
  /// Emergency Kit) right there, then carry on.
  Future<bool> _ensurePassword() async {
    if (_vault.hasPassword) return true;
    final info = await Navigator.of(context).push<rust.VaultInfo>(
      MaterialPageRoute(builder: (_) => Readable(child: BackupPasswordScreen(libraryDir: widget.libraryDir, change: false))),
    );
    if (info != null && mounted) setState(() => _vault = info);
    return info != null;
  }

  // Security settings (password, backup, Emergency Kit, biometrics) ask for the owner
  // first, wherever they are opened from (docs/security.md, security settings).
  Future<void> _password() async {
    if (!await confirmOwnerForSetting(AppLocalizations.of(context).ownerCheckSettings, context: context) || !mounted) return;
    final info = await Navigator.of(context).push<rust.VaultInfo>(
      MaterialPageRoute(builder: (_) => Readable(child: BackupPasswordScreen(libraryDir: widget.libraryDir, change: _vault.hasPassword))),
    );
    if (info != null && mounted) setState(() => _vault = info);
  }

  /// One encrypted file with the vaults that have a password. Desktop: save where the
  /// user picks. Phone: hand it to the share sheet (Files, Drive, AirDrop…), then remove
  /// the temp copy.
  Future<void> _backup() async {
    // One at a time: a second tap while the file is being written did it all again.
    if (_backingUp) return;
    _backingUp = true;
    try {
      await _backupOnce();
    } finally {
      _backingUp = false;
    }
  }

  bool _backingUp = false;

  Future<void> _backupOnce() async {
    final l = AppLocalizations.of(context);
    if (!await confirmOwnerForSetting(AppLocalizations.of(context).ownerCheckSettings, context: context) || !mounted) return;
    if (!await _ensurePassword() || !mounted) return;
    if (await _confirmBackup(l) != true || !mounted) return;
    final d = DateTime.now();
    final name = 'CozySafe-${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}.cozysafe';
    LockGuard.allowAway();
    try {
      if (_desktop) {
        final loc = await getSaveLocation(suggestedName: name);
        if (loc == null || !mounted) return;
        await whileWorking(context, l.backupWorking, () => rust.exportBackup(dir: widget.libraryDir, path: loc.path));
        _backedUp();
        if (mounted) _snack(l.backupDone);
        return;
      }
      final tmp = File('${(await privateTemp()).path}${Platform.pathSeparator}$name');
      if (!mounted) return;
      await whileWorking(context, l.backupWorking, () => rust.exportBackup(dir: widget.libraryDir, path: tmp.path));
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      final shared = await SharePlus.instance.share(ShareParams(
        files: [XFile(tmp.path, mimeType: 'application/octet-stream')],
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ));
      if (tmp.existsSync()) tmp.deleteSync();
      // Android reports "unavailable" for most targets; count it, only a cancel is not a backup.
      if (shared.status != ShareResultStatus.dismissed) _backedUp();
    } catch (e) {
      if (mounted) _snack(withCode(l, l.backupFailed, e));
    } finally {
      LockGuard.clear();
    }
  }

  static const _lastBackupKey = 'last-backup';

  void _backedUp() {
    Prefs.write(_lastBackupKey, '${DateTime.now().millisecondsSinceEpoch}');
    if (mounted) setState(() {});
  }

  /// The reminder to keep a copy somewhere else (owner 2026-12-09, before inviting real
  /// people): a vault in use for a few days, with a password (one without gets the
  /// password banner instead), and no backup file or Drive sync in the last month; one
  /// never copied anywhere, from its first item.
  /// "Later" quiets it for a week. Nearby sync leaves no date here, so it is not counted.
  static const _nudgeLaterKey = 'backup-nudge-later';
  static const _nudgeInUse = Duration(days: 3);
  static const _nudgeCopyAge = Duration(days: 30);
  static const _nudgeLater = Duration(days: 7);

  bool get _backupNudge {
    final items = _items;
    if (!_vault.hasPassword || items == null || items.isEmpty) return false;
    final now = DateTime.now().millisecondsSinceEpoch;
    final copies = [int.tryParse(Prefs.read(_lastBackupKey) ?? ''), AutoSync.lastOk.value?.millisecondsSinceEpoch];
    if (copies.any((ms) => ms != null && now - ms < _nudgeCopyAge.inMilliseconds)) return false;
    // Never copied anywhere: from the first item (2026-12-09 review: reinstalling the app
    // on day one lost everything; three days was too late). A copy grown old: once the
    // vault has been in use a while.
    final never = copies.every((ms) => ms == null);
    final oldest = items.map((i) => i.createdMs.toInt()).reduce(math.min);
    if (!never && now - oldest < _nudgeInUse.inMilliseconds) return false;
    final later = int.tryParse(Prefs.read(_nudgeLaterKey) ?? '');
    return later == null || now - later >= _nudgeLater.inMilliseconds;
  }

  void _backupNudgeLater() {
    Prefs.write(_nudgeLaterKey, '${DateTime.now().millisecondsSinceEpoch}');
    setState(() {});
  }

  String _lastBackupText(AppLocalizations l) {
    final ms = int.tryParse(Prefs.read(_lastBackupKey) ?? '');
    if (ms == null) return l.lastBackupNever;
    final days = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms)).inDays;
    return days == 0 ? l.lastBackupToday : l.lastBackupDays(days);
  }

  /// Always the same words, whatever vaults exist: the sheet must not reveal how many.
  Future<bool?> _confirmBackup(AppLocalizations l) => askSheet<bool>(
        context,
        title: l.backup,
        body: [l.backupWhatsIn, l.backupNeeds],
        actions: [AskAction.main(l.backupSave, true), AskAction.quiet(l.cancel, false)],
      );

  Future<void> _showKit() async {
    if (!await confirmOwnerForSetting(AppLocalizations.of(context).ownerCheckSettings, context: context, always: true) || !mounted) return;
    // Face ID, then the vault password too: the 24 words are half of what opens the vault
    // anywhere (owner 2026-10-24).
    String? password = await KitPasswordScreen.ask(context, widget.libraryDir);
    if (password == null || !mounted) return;
    final key = await SecretKeyStore.readOpen();
    if (key == null || !mounted) return;
    // The page stays under the lock, the password typed for it does not: a Recovery Key
    // change after that asks for it again.
    void drop() {
      if (vaultLock.locked) password = null;
    }
    vaultLock.addListener(drop);
    try {
      await _pushKit(key, () => password);
    } finally {
      vaultLock.removeListener(drop);
    }
  }

  Future<void> _pushKit(Uint8List key, String? Function() password) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (kit) => Readable(child: EmergencyKitScreen(
        keyText: rust.secretKeyText(key: key),
        confirm: false,
        // A new Recovery Key replaces this page (it would show the old one).
        onChange: () => Navigator.of(kit).pushReplacement(MaterialPageRoute<void>(
          builder: (_) => Readable(child: ChangeKeyScreen(libraryDir: widget.libraryDir, password: password(), onBackup: _backup)),
  )      )),
      ),
    ));
  }

  Future<void> _toggleBiometric() async {
    if (!await confirmOwnerForSetting(AppLocalizations.of(context).ownerCheckSettings, context: context) || !mounted) return;
    final l = AppLocalizations.of(context);
    final store = BiometricUnlock(promptTitle: l.biometricPrompt, promptCancel: l.cancel);
    // One vault per device opens with Face ID: taking it from another vault says so first
    // (owner 2026-10-31).
    if (!_bioOn && rust.hasBiometricUnlock(dir: widget.libraryDir) && !await _confirmBiometricMove(l)) return;
    if (_bioOn) {
      await turnOffBiometric(store);
    } else if (!await turnOnBiometric(store)) {
      if (mounted) _snack(withCode(l, l.biometricFailed, 'biometric-on'));
    }
    if (mounted) setState(() => _bioOn = rust.biometricEnabled());
  }

  Future<bool> _confirmBiometricMove(AppLocalizations l) async {
    final yes = await askCard<bool>(
      context,
      boxKey: const ValueKey('bio-move'),
      title: l.biometricMoveTitle,
      body: l.biometricMoveBody,
      actions: [
        AskAction.main(l.biometricMoveYes, true, key: const ValueKey('bio-move-yes')),
        AskAction.quiet(l.cancel, false),
      ],
    );
    return yes == true;
  }

  Future<void> _changeIdentity() async {
    var icon = vaultIcons.indexWhere((i) => i.id == _vault.icon);
    var color = vaultColors.indexWhere((c) => c.id == _vault.color);
    final picked = await showIdentityCard(context, icon: icon < 0 ? 0 : icon, color: color < 0 ? 0 : color);
    if (picked == null || !mounted) return;
    (icon, color) = picked;
    try {
      final info = await rust.setIdentity(icon: vaultIcons[icon].id, color: vaultColors[color].id);
      if (mounted) {
        setState(() => _vault = info);
        if (_tintApp) vaultTint.value = _color;
      }
    } on rust.VaultError catch (e) {
      if (mounted) _snack(vaultErrorText(AppLocalizations.of(context), e));
    }
  }

  Future<void> _openTrash() async {
    final changed = await Navigator.of(_pageContext).push<bool>(MaterialPageRoute(builder: (_) => Readable(child: const TrashScreen())));
    // A swipe back returns null: reload then too.
    if (!_locked && changed != false) _reload();
  }

  /// [guideFrom]: the User guide goes on in Settings after that many tips here.
  Future<void> _openSettings({SettingsSpot? focus, int? guideFrom}) async {
    final l = AppLocalizations.of(context);
    await Navigator.of(_pageContext).push(MaterialPageRoute<void>(
      builder: (_) => Readable(child: SettingsScreen(
        libraryDir: widget.libraryDir,
        vault: () => _vault,
        canBiometric: _canBio,
        biometricOn: () => _bioOn,
        onToggleBiometric: _toggleBiometric,
        onPassword: _password,
        onShowKit: _showKit,
        onBackup: _backup,
        lastBackup: () => _lastBackupText(l),
        onChangeIdentity: _changeIdentity,
        onOpenTrash: _openTrash,
        onNewVault: _newVault,
        onShowKind: (kind) {
          // Top secret has no Library: its photos and videos are among the files, on
          // their own chip (owner 2026-11-03: Videos in Storage opened every file).
          final group = switch (kind) {
            ItemKind.photo => FileGroup.photo,
            ItemKind.video => FileGroup.video,
            _ => FileGroup.all,
          };
          if (!TopSecretMode.on && group != FileGroup.all) {
            _libraryGroup = group;
          } else {
            _fileGroup = group;
          }
          _pickSection(switch (kind) {
            ItemKind.note => VaultSection.note,
            ItemKind.audio => VaultSection.audio,
            ItemKind.file => VaultSection.file,
            ItemKind.login || ItemKind.otp || ItemKind.codes => VaultSection.password,
            _ => TopSecretMode.on ? VaultSection.file : VaultSection.library,
          });
        },
        onSynced: _reload,
        focus: focus,
        guideFrom: guideFrom,
        onTour: _replayTour,
      )),
    ));
    if (!_locked) {
      _touch(); // the auto-lock time may have changed
      setState(() {}); // and the side of the main action
      if (_tourAgain) {
        _tourAgain = false;
        _showTour(TourKind.guide);
      }
    }
  }

  /// Creating another vault locks this one first (one open at a time). Only the phone's
  /// owner may: knowing this vault's PIN is not enough.
  Future<void> _newVault() async {
    if (!await confirmOwner(AppLocalizations.of(context).ownerCheckReason, context: context) || !mounted) return;
    _locked = true;
    _idleTimer?.cancel();
    rust.lock();
    thumbsRevealed.value = false;
    // As on a fresh install (owner 2026-11-01): the first screen, new or restored, fades in
    // over this page; once it covers the screen, the lock screen takes the place of
    // everything under it, so Back goes there. (Swapping to the lock screen first flashed
    // it for a moment.)
    final nav = Navigator.of(context);
    final libraryDir = widget.libraryDir;
    final route = fadeRoute<void>((_) => Readable(child: WelcomeScreen(libraryDir: libraryDir, adding: true)));
    nav.push(route);
    void swap(AnimationStatus s) {
      if (s != AnimationStatus.completed) return;
      route.animation?.removeStatusListener(swap);
      if (!route.isActive) return;
      final unlock = PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => UnlockScreen(libraryDir: libraryDir, askBiometricNow: false),
      );
      nav.replaceRouteBelow(anchorRoute: route, newRoute: unlock);
      while (!unlock.isFirst) {
        nav.removeRouteBelow(unlock);
      }
    }
    route.animation?.addStatusListener(swap);
  }

  void _snack(String text) => showToast(context, text, besideAction: _selected.isEmpty);

  /// What to say when the vault could not take a change (a rename, a group).
  String _failure(Object e) {
    final l = AppLocalizations.of(context);
    return e is rust.VaultError ? vaultErrorText(l, e) : withCode(l, l.errorStorage, e);
  }

  // ---------- content ----------

  /// At most this many thumbnails stay in memory (~30 KB each, ~25 MB), the ones seen
  /// longest ago dropped first and read again if scrolled back to (owner 2026-10-30:
  /// memory kept tight; a library of thousands of photos kept them all).
  static const _thumbCap = 800;

  Future<Uint8List> _thumbnail(String id) {
    // Top secret reads no thumbnail (ADR 0005): rows show the kind's icon.
    if (TopSecretMode.on) return Future.value(Uint8List(0));
    final had = _thumbnails.remove(id);
    if (had != null) return _thumbnails[id] = had; // now the most recent
    while (_thumbnails.length >= _thumbCap) {
      final oldest = _thumbnails.keys.first;
      _thumbnails.remove(oldest);
      _thumbReady.remove(oldest);
    }
    return _thumbnails[id] = rust.itemThumbnail(id: id)
      ..then<void>((b) {
        if (_thumbnails.containsKey(id)) _thumbReady[id] = b;
      }, onError: (_) {});
  }

  /// The note's text after its first line (the title), for the list's two-line preview.
  /// Kept by id and change time, so a note changed by sync or brought back from its
  /// history shows its new text; only the note's head is read (two lines need no more).
  Future<String> _preview(rust.ItemInfo item) =>
      _previews['${item.id}:${item.modifiedMs}'] ??= rust.itemContentHead(id: item.id, max: 4 << 10).then((bytes) {
        final text = utf8.decode(bytes, allowMalformed: true).replaceAll('\uFFFD', '').trimLeft();
        final nl = text.indexOf('\n');
        return (nl < 0 ? '' : text.substring(nl + 1)).trim().replaceAll(RegExp(r'\s+'), ' ');
      });

  bool _isMedia(rust.ItemInfo i) => i.kind == ItemKind.photo || i.kind == ItemKind.video;

  /// Whether a row draws the item's picture: never in Top secret (ADR 0005), where a
  /// photo or video row shows its kind, as a file does.
  bool _rowPicture(rust.ItemInfo i) => _isMedia(i) && !TopSecretMode.on;

  Future<void> _openItem(rust.ItemInfo item, List<rust.ItemInfo> media) async {
    if (_selecting) return _toggle(item.id);
    if (item.kind == ItemKind.tag) return setState(() => _tagId = item.id);
    if (ItemKind.isEntry(item.kind)) return _openEntry(item);
    // From a newer version: nothing to open here, only Delete (its menu).
    if (!ItemKind.isKnown(item.kind)) return _itemMenu(item, const []);
    // Top secret opens notes and secure items only (ADR 0005, 0009); anything else is a sealed row: its details
    // and Export, after the warning. No viewer, player or preview is ever built.
    if (TopSecretMode.on && item.kind != ItemKind.note) {
      // Plain text reads in the app, after the core's checks (owner 2026-11-01); anything
      // else, or text that fails them, stays sealed.
      if (opensAsPlainText(item)) {
        await showPlainText(context, item, onRefused: () => showSealedItem(context, item, vaultId: _vault.id));
      } else {
        await showSealedItem(context, item, vaultId: _vault.id);
      }
      return;
    }
    // A wide window opens it in the pane beside the list, not over the page.
    if (_wide) return setState(() => _focus = item);
    // Every kind opens the same way: big, over the page you are on, never a jump to
    // another tab (owner 2026-10-21, one design 2026-10-25). Open in its bar goes further:
    // full screen, the note's editor, the file's own page.
    // Photos and videos: the full-screen view swipes through both.
    final swipe = media.where((m) => m.kind == ItemKind.photo || VideoViewScreen.supported).toList();
    final String? result;
    final at = swipe.indexWhere((m) => m.id == item.id);
    if (at >= 0) {
      // Straight to full screen, as in Photos (owner 2026-10-29: one view, not a preview
      // first); a tap on a video there plays it.
      result = await Navigator.of(context).push<String>(PageRouteBuilder(
        opaque: false,
        pageBuilder: (_, _, _) => PhotoViewerScreen(items: swipe, initial: at, vaultId: _vault.id, menu: _viewerMenu),
        transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
      ));
    } else {
      result = await QuickLook.show(context, item, photos: swipe, vaultId: _vault.id, menu: _viewerMenu);
    }
    if (!mounted || _locked) return;
    // A box ticked in the preview: its write ends first (Edit reads the note), then the
    // list and the note's line under its title catch up.
    if (QuickLook.edited.remove(item.id)) {
      await QuickLook.lastSave?.catchError((Object _) {});
      if (!mounted || _locked) return;
      _previews.removeWhere((k, _) => k.startsWith('${item.id}:'));
      _reload();
    }
    if (result == QuickLook.editRequest) return _openNote(item);
    // ⋯ in a viewer: that item's menu (it may be another photo, swiped to).
    final target = QuickLook.menuTarget(result);
    if (target != null) {
      final it = (_items ?? const <rust.ItemInfo>[]).where((i) => i.id == target).firstOrNull;
      if (it != null) await _itemMenu(it, media);
      return;
    }
    if (result != null) {
      _reload();
      _trashed([result]);
    }
  }

  /// The pane's viewer is done with [item]: the same answers as when it is popped.
  Future<void> _paneResult(rust.ItemInfo item, String? result) async {
    if (QuickLook.edited.remove(item.id)) {
      await QuickLook.lastSave?.catchError((Object _) {});
      if (!mounted || _locked) return;
      _previews.removeWhere((k, _) => k.startsWith('${item.id}:'));
      _reload();
    }
    if (result == null) return;
    if (result == QuickLook.editRequest) return _openNote(item);
    final target = QuickLook.menuTarget(result);
    if (target != null) {
      final it = (_items ?? const <rust.ItemInfo>[]).where((i) => i.id == target).firstOrNull;
      if (it != null) await _itemMenu(it, const []);
      return;
    }
    setState(() => _focus = null);
    _reload();
    _trashed([result]);
  }

  /// Rename a photo, video, recording or file: the name is edited, its extension kept
  /// (owner 2026-10-22: the same Rename everywhere, from a long press). A note has no
  /// name of its own: its first line is its title.
  Future<void> _rename(rust.ItemInfo item) async {
    final l = AppLocalizations.of(context);
    final dot = item.name.lastIndexOf('.');
    final ext = dot > 0 && item.name.length - dot <= 6 ? item.name.substring(dot) : '';
    final name = await promptCard(
      context,
      title: l.rename,
      initial: ext.isEmpty ? item.name : item.name.substring(0, dot),
      fieldKey: const ValueKey('rename-field'),
    );
    if (name == null || name.isEmpty || '$name$ext' == item.name) return;
    try {
      await rust.renameItem(id: item.id, name: '$name$ext');
    } catch (e) {
      if (mounted && !_locked) _snack(_failure(e));
      return;
    }
    await _reload();
  }

  /// The one selected item, when it can be renamed (not a note, not a group).
  rust.ItemInfo? get _renamable {
    if (_selected.length != 1) return null;
    final it = (_items ?? const <rust.ItemInfo>[]).where((i) => i.id == _selected.first).firstOrNull;
    // A secure item is renamed in its editor.
    return it == null || it.kind == ItemKind.note || it.kind == ItemKind.tag || ItemKind.isEntry(it.kind) ? null : it;
  }

  /// A secure item is among the chosen: no Send (ADR 0009).
  bool get _selectedSecure =>
      (_items ?? const <rust.ItemInfo>[]).any((i) => _selected.contains(i.id) && (ItemKind.isEntry(i.kind) || !ItemKind.isKnown(i.kind)));

  Future<void> _renameSelected() async {
    final it = _renamable;
    if (it == null) return;
    await _rename(it);
    if (mounted) setState(_endSelect);
  }

  /// "Moved to Recently deleted · Undo". [failed] of them could not be moved: said too.
  void _trashed(List<String> ids, {int failed = 0}) {
    final l = AppLocalizations.of(context);
    showToast(
      context,
      trashedText(l, moved: ids.length, failed: failed),
      icon: failed > 0 ? Icons.error_outline_rounded : Icons.delete_outline_rounded,
      actionLabel: ids.isEmpty ? null : l.undo,
      besideAction: _selected.isEmpty,
      onAction: ids.isEmpty
          ? null
          : () async {
              var notBack = 0;
              for (final id in ids) {
                try {
                  await rust.restoreItem(id: id);
                } catch (_) {
                  notBack++;
                }
              }
              if (_locked || !mounted) return;
              _reload();
              final said = restoredText(l, restored: ids.length - notBack, failed: notBack);
              if (said != null) _snack(said);
            },
    );
  }

  // ---------- selection ----------

  void _toggle(String id) {
    HapticFeedback.selectionClick();
    setState(() => _selected.contains(id) ? _selected.remove(id) : _selected.add(id));
  }

  Future<void> _deleteSelected() async {
    final ids = _selected.toList();
    if (ids.isEmpty) return;
    final one = ids.length == 1 ? (_items ?? const <rust.ItemInfo>[]).where((i) => i.id == ids.first).firstOrNull : null;
    final l = AppLocalizations.of(context);
    if (!await confirmTrash(context, count: ids.length, name: one == null ? null : _shownName(l, one)) || !mounted) return;
    final now = nowMs();
    final moved = <String>[];
    for (final id in ids) {
      try {
        await rust.trashItem(id: id, nowMs: now);
        moved.add(id);
      } catch (_) {}
    }
    if (!mounted) return;
    setState(_endSelect);
    _reload();
    _trashed(moved, failed: ids.length - moved.length);
  }

  /// Every chosen item is a photo or video: they can go to the phone's photo library.
  bool get _selectedMedia =>
      Originals.canSave &&
      _selected.isNotEmpty &&
      (_items ?? const <rust.ItemInfo>[]).where((i) => _selected.contains(i.id)).every((i) => i.kind == ItemKind.photo || i.kind == ItemKind.video);

  /// The chosen photos and videos into the phone's photo library at once (a review on the
  /// App Store, 2026-12-17, wanted them back in Photos with one tap). One question first:
  /// the copies there are not encrypted, and the vault can let go of them in the same step
  /// (to Recently deleted, 30 days, as any deletion).
  Future<void> _saveSelected() async {
    final l = AppLocalizations.of(context);
    final items = (_items ?? const <rust.ItemInfo>[])
        .where((i) => _selected.contains(i.id) && (i.kind == ItemKind.photo || i.kind == ItemKind.video))
        .toList();
    if (items.isEmpty) return;
    var remove = false;
    final ok = await askSheet<bool>(
      context,
      boxKey: const ValueKey('save-photos-ask'),
      title: l.saveToPhotosTitle(items.length),
      body: [l.saveToPhotosBody],
      content: StatefulBuilder(
        builder: (context, set) => CsSwitchLine(
          key: const ValueKey('save-photos-remove'),
          title: l.saveToPhotosRemove,
          value: remove,
          onChanged: (v) => set(() => remove = v),
        ),
      ),
      actions: [AskAction.main(l.saveToPhotos, true, key: const ValueKey('save-photos-go')), AskAction.quiet(l.cancel, false)],
    );
    if (ok != true || !mounted) return;
    final fake = Originals.debugSave;
    final dir = fake == null ? await (await privateTemp()).createTemp('photos') : null;
    if (!mounted) return;
    LockGuard.allowAway(); // the system may ask for leave to add photos
    var saved = 0;
    try {
      final names = sendNames([for (final it in items) (name: it.name, note: false)]);
      final progress = ValueNotifier(l.savingToPhotos(0, items.length));
      try {
        await whileWorking(context, progress.value, live: progress, () async {
          if (fake != null || dir == null) {
            saved = await fake!(items.length);
            return;
          }
          final files = <({String path, bool video})>[];
          for (final (n, it) in items.indexed) {
            final path = '${dir.path}${Platform.pathSeparator}${names[n]}';
            await rust.exportItem(id: it.id, path: path);
            files.add((path: path, video: it.kind == ItemKind.video));
            progress.value = l.savingToPhotos(n + 1, items.length);
            LockGuard.activity();
          }
          saved = await Originals.saveToPhotos(files);
        });
      } finally {
        progress.dispose();
      }
    } on PlatformException catch (e) {
      if (mounted) _snack(e.code == 'denied' ? l.saveToPhotosDenied : withCode(l, l.errorStorage, e));
      return;
    } catch (e) {
      if (mounted) _snack(withCode(l, l.errorStorage, e));
      return;
    } finally {
      LockGuard.clear();
      try {
        dir?.deleteSync(recursive: true);
      } catch (_) {}
    }
    if (!mounted) return;
    // Only what reached Photos leaves the vault; a part saved keeps everything.
    if (remove && saved == items.length) {
      final now = nowMs();
      for (final it in items) {
        try {
          await rust.trashItem(id: it.id, nowMs: now);
        } catch (_) {}
      }
      if (!mounted) return;
      _reload();
    }
    setState(_endSelect);
    showToast(context, remove && saved == items.length ? l.savedToPhotosRemoved(saved) : l.savedToPhotos(saved),
        icon: Icons.check_circle_rounded);
  }

  /// Decrypted copies of the selection go to the share sheet, then the copies are wiped.
  Future<void> _sendSelected() async {
    final l = AppLocalizations.of(context);
    if (!await confirmShareOut(context, _vault.id) || !mounted) return;
    final items =
        (_items ?? const <rust.ItemInfo>[]).where((i) => _selected.contains(i.id) && i.kind != ItemKind.tag && !ItemKind.isEntry(i.kind) && ItemKind.isKnown(i.kind)).toList();
    if (items.isEmpty || !mounted) return;
    final dir = await (await privateTemp()).createTemp('send');
    if (!mounted) return;
    LockGuard.allowAway();
    try {
      final files = <XFile>[];
      // Two items with one name would land on one file: each gets its own ("a (2).jpg").
      final names = sendNames([for (final it in items) (name: it.name, note: it.kind == ItemKind.note)]);
      // Decrypting takes a while for many or large items: say how far it is.
      final progress = ValueNotifier(l.sendPreparing(0, items.length));
      try {
        await whileWorking(context, progress.value, live: progress, () async {
          for (final (n, it) in items.indexed) {
            final path = '${dir.path}${Platform.pathSeparator}${names[n]}';
            await rust.exportItem(id: it.id, path: path);
            files.add(XFile(path, mimeType: it.kind == ItemKind.note ? 'text/plain' : it.mime));
            progress.value = l.sendPreparing(n + 1, items.length);
            LockGuard.activity(); // a long preparation is not idleness
          }
        });
      } finally {
        progress.dispose();
      }
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(ShareParams(
        files: files,
        sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
      ));
      if (mounted) setState(_endSelect);
    } catch (e) {
      if (mounted) _snack(withCode(l, l.errorStorage, e));
    } finally {
      LockGuard.clear();
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  bool _shotCardOpen = false;

  /// After a screenshot (iOS, Android 14+). Blocked, it came out black: a card says why
  /// and how to allow one. Allowed, it sits outside the vault unencrypted: a card the first
  /// time, then a short line, or nothing once "Don't remind me again" is on (owner
  /// 2026-11-04). The test vault of a test build says nothing: testers send screenshots.
  Future<void> _screenshotNotice() async {
    if (_shotCardOpen) return; // a burst of screenshots: one card
    if (await TestLogin.isOpen() || !mounted) return;
    final l = AppLocalizations.of(context);
    final blocked = Settings.blockScreenshots;
    if (!blocked) {
      if (Prefs.read(_shotQuietPref) == '1') return;
      if (Prefs.read(_shotSeenPref) == '1') {
        showToast(context, l.shotToast, icon: Icons.warning_amber_rounded);
        return;
      }
      Prefs.write(_shotSeenPref, '1');
    }
    _shotCardOpen = true;
    final c = CsColors.of(context);
    var quiet = false;
    final go = await showCard<bool>(
      context,
      title: blocked ? l.shotBlockedTitle : l.shotSavedTitle,
      builder: (context) => StatefulBuilder(
        builder: (context, setCard) => Padding(
          key: const ValueKey('shot-card'),
          padding: const EdgeInsetsDirectional.fromSTEB(22, 4, 22, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(blocked ? Icons.visibility_off_rounded : Icons.warning_amber_rounded,
                  size: 40, color: blocked ? c.muted : recordRed(context)),
              const SizedBox(height: 12),
              Text(blocked ? l.shotBlockedBody : l.shotSavedBody, style: const TextStyle(fontSize: CsType.callout, height: 1.45)),
              if (blocked) ...[
                const SizedBox(height: 10),
                GuideText(l.shotBlockedHow(l.blockScreenshots, settingsPath(l, SettingsSpot.blockScreenshots)), also: [l.blockScreenshots], style: TextStyle(fontSize: CsType.subhead, height: 1.45, color: c.muted)),
              ] else ...[
                const SizedBox(height: 6),
                CsSwitchLine(
                  key: const ValueKey('shot-quiet'),
                  title: l.dontRemindAgain,
                  value: quiet,
                  onChanged: (v) => setCard(() => quiet = v),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                children: [
                  if (blocked)
                    Expanded(
                      child: OutlinedButton(
                        key: const ValueKey('shot-settings'),
                        onPressed: () => Navigator.of(context).pop(true),
                        style: OutlinedButton.styleFrom(minimumSize: const Size(0, Ui.circle), shape: const StadiumBorder()),
                        child: Text(l.settings),
                      ),
                    ),
                  if (blocked) const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton(
                      key: const ValueKey('shot-ok'),
                      onPressed: () => Navigator.of(context).pop(false),
                      style: FilledButton.styleFrom(minimumSize: const Size(0, Ui.circle), shape: const StadiumBorder()),
                      child: Text(l.gotIt),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    _shotCardOpen = false;
    if (quiet) Prefs.write(_shotQuietPref, '1');
    if (go == true && mounted && !_locked) _openSettings(focus: SettingsSpot.blockScreenshots);
  }

  static const _shotSeenPref = 'shot-notice-seen';
  static const _shotQuietPref = 'shot-notice-quiet';

  // ---------- one item's menu (long press) ----------

  /// Run [act] on [item] alone, as if it were the selection, then leave it unselected.
  Future<void> _onlyThis(rust.ItemInfo item, Future<void> Function() act) async {
    setState(() => _selected
      ..clear()
      ..add(item.id));
    await act();
    if (mounted) setState(_endSelect);
  }

  /// The actions for one item, at the finger (owner 2026-10-22, the iPhone's Files app):
  /// Open, Select, Rename, Group, Info, Send, Delete.
  ///
  /// [viewer]: ⋯ in an open item, the menu beside that button. Open, Select, Send and
  /// Delete are left out: the viewer's own bar has them, and Select means the grid.
  Future<void> _itemMenu(rust.ItemInfo item, List<rust.ItemInfo> media, {bool open = true, BuildContext? viewer}) async {
    if (_selecting && viewer == null) return _toggle(item.id);
    final l = AppLocalizations.of(context);
    final all = viewer == null;
    final secure = ItemKind.isEntry(item.kind);
    final delete = MenuEntry(Icons.delete_outline_rounded, l.delete, () async {
      if (!await confirmTrash(context, count: 1, name: _shownName(l, item)) || !mounted) return;
      await rust.trashItem(id: item.id, nowMs: nowMs());
      _reload();
      _trashed([item.id]);
    }, danger: true, key: const ValueKey('menu-delete'));
    // A kind from a newer version: Delete alone, nothing that reads or hands it out.
    if (!ItemKind.isKnown(item.kind)) {
      return showItemMenu(context, title: l.needsNewerVersion, from: viewer, entries: [delete]);
    }
    await showItemMenu(context, title: _shownName(l, item), from: viewer, entries: [
      if (open && all) MenuEntry(Icons.open_in_new_rounded, l.openItem, () => _openItem(item, media), key: const ValueKey('menu-open')),
      // A login's two copies without opening it (a review by two test users, 2026-12-11).
      // The password is read only when chosen, as its page reads it.
      if (item.kind == ItemKind.login && item.deletedMs == null) ...[
        if (item.account.isNotEmpty)
          MenuEntry(Icons.person_outline_rounded, l.copyAccount, () => copySecret(context, item.account), key: const ValueKey('menu-copy-account')),
        MenuEntry(Icons.key_outlined, l.copyPassword, () => _copyPassword(item), key: const ValueKey('menu-copy-password')),
      ],
      if (all && selectShown)
        MenuEntry(Icons.check_circle_outline_rounded, l.select, () => setState(() {
              _selectMode = true;
              _selected.add(item.id);
            }), key: const ValueKey('menu-select')),
      // A secure item's name is changed in its editor (Edit), with the rest of it.
      if (item.kind != ItemKind.note && !secure)
        MenuEntry(Icons.edit_outlined, l.rename, () => _rename(item), key: const ValueKey('menu-rename')),
      MenuEntry(item.isFavorite ? Icons.star_rounded : Icons.star_outline_rounded, item.isFavorite ? l.unfavorite : l.favorite,
          () => _toggleFavorite(item), key: const ValueKey('menu-favorite')),
      if (groupsShown)
        MenuEntry(Icons.sell_outlined, l.tagAction, () => _onlyThis(item, _tagSelected), key: const ValueKey('menu-group')),
      MenuEntry(Icons.info_outline_rounded, l.info, () => _info(item), key: const ValueKey('menu-info')),
      // Older versions of it, to look at or bring back (owner 2026-10-27). A secure
      // item's open on its own masked page (ADR 0009: old passwords are kept there).
      MenuEntry(Icons.history_rounded, l.versionHistory, () => _history(item), key: const ValueKey('menu-history')),
      if (all) ...[
        // A secure item is never handed to another app (ADR 0009).
        if (!secure)
          MenuEntry(Icons.ios_share, l.sendOut, () => _onlyThis(item, _sendSelected), key: const ValueKey('menu-send')),
        if ((item.kind == ItemKind.photo || item.kind == ItemKind.video) && Originals.canSave)
          MenuEntry(Icons.download_rounded, l.saveToPhotos, () => _onlyThis(item, _saveSelected), key: const ValueKey('menu-save-photos')),
        delete,
      ],
    ]);
  }

  /// ⋯ in an open item: its menu over the viewer, which stays (owner 2026-10-29: it
  /// used to close the viewer and open the grid's menu, somewhere else). The item as it
  /// is afterwards goes back to the viewer.
  Future<rust.ItemInfo?> _viewerMenu(BuildContext button, rust.ItemInfo item) async {
    await _itemMenu(item, const [], viewer: button);
    return (_items ?? const <rust.ItemInfo>[]).where((i) => i.id == item.id).firstOrNull;
  }

  /// A group's menu (long press on its chip): Open, Rename, Delete.
  Future<void> _tagMenu(rust.ItemInfo tag) async {
    final l = AppLocalizations.of(context);
    await showItemMenu(context, title: tag.name, entries: [
      MenuEntry(Icons.open_in_new_rounded, l.openItem, () => setState(() => _tagId = tag.id)),
      MenuEntry(Icons.edit_outlined, l.renameTag, () => _renameTag(tag), key: const ValueKey('menu-rename-tag')),
      MenuEntry(Icons.delete_outline_rounded, l.deleteTag, () => _deleteTag(tag), danger: true),
    ]);
  }

  String _shownName(AppLocalizations l, rust.ItemInfo it) => shownName(l, it);

  Future<void> _history(rust.ItemInfo item) => pushPage<void>(_pageContext,
      title: AppLocalizations.of(context).versionHistory,
      builder: (_) => HistoryScreen(item: item, onRestored: (_) => _reload()));

  /// What an item is: name, kind, size, when it was added, its length, its groups.
  Future<void> _info(rust.ItemInfo item) =>
      showItemInfo(context, item, groups: groupsShown ? ([for (final id in item.tagIds) ?_tags[id]?.name]..sort()) : null);

  // ---------- search ----------

  Future<void> _openSearch() async {
    final items = _items;
    if (items == null) return;
    final result = await Navigator.of(context).push<Object>(
      MaterialPageRoute(
          // From a section's page the search starts on that section; from the overview, on
          // everything (owner 2026-11-24).
          builder: (_) => Readable(child: SearchScreen(items: items, thumbnail: _thumbnail,
              // An empty section has nothing to narrow to.
              section: _section == VaultSection.home || _countIn(_section) == 0 ? null : _section))),
    );
    if (result == null || !mounted || _locked) return;
    // A long press on a result: its menu, over the vault.
    if (result is SearchMenu) {
      final it = result.item;
      return it.kind == ItemKind.tag ? _tagMenu(it) : _itemMenu(it, items.where(_isMedia).toList());
    }
    final picked = result as rust.ItemInfo;
    // A group found by its name opens like a chip in the vault.
    if (picked.kind == ItemKind.tag) return setState(() => _tagId = picked.id);
    _openItem(picked, items.where(_isMedia).toList());
  }

  String _dateGroup(BuildContext context, int ms) {
    final l = AppLocalizations.of(context);
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final diff = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
    if (diff <= 0) return l.today;
    if (diff == 1) return l.yesterday;
    if (diff < 7) return l.thisWeek;
    final m = MaterialLocalizations.of(context).formatMonthYear(d);
    return m.isEmpty ? m : m[0].toUpperCase() + m.substring(1); // "tháng 9" → "Tháng 9"
  }

  /// Room under the content for the floating bar (and the + above it when it floats on a
  /// side), so neither hides the last row, and no more: the last row rests just above
  /// the bar, as in Photos. A flat 150 left a bare strip under the photos, black in dark
  /// mode (owner 2026-10-29). A wide window has no bar.
  double get _bottomRoom {
    if (_wide) return 24;
    final top = actionSide() == ActionSide.center ? Ui.edge + Ui.bar + 8 : Ui.actionLift + Ui.primary;
    return MediaQuery.paddingOf(context).bottom + top + 12;
  }

  /// Library: photos and videos, by date, small squares like Photos.
  Widget _library(BuildContext context, List<rust.ItemInfo> media) {
    final l = AppLocalizations.of(context);
    if (media.isEmpty) {
      return _tagId != null
          ? _tagEmpty(context)
          : _Empty(icon: Icons.photo_library_rounded, title: l.emptyPhotosTitle, body: l.emptyPhotosBody);
    }
    final groups = <String, List<rust.ItemInfo>>{};
    // By size: one grid, no date titles.
    final bySize = _sort == ItemSort.size || _sort == ItemSort.smallest;
    for (final it in media) {
      groups.putIfAbsent(bySize ? '' : _dateGroup(context, it.createdMs.toInt()), () => []).add(it);
    }
    _dragOrder = [for (final g in groups.values) for (final it in g) it.id];
    return GestureDetector(
      // Pinch to fit more or fewer per row: 3, 4, 5 or 7.
      onScaleStart: (_) => _scaleStart = 1,
      onScaleUpdate: (d) {
        if (d.pointerCount < 2) return;
        final at = _colSteps.indexOf(_cols);
        if (d.scale < _scaleStart * .8 && at < _colSteps.length - 1) {
          _setCols(_colSteps[at + 1]);
          _scaleStart = d.scale;
        } else if (d.scale > _scaleStart * 1.25 && at > 0) {
          _setCols(_colSteps[at - 1]);
          _scaleStart = d.scale;
        }
      },
      child: Scrollbar(
        child: CustomScrollView(slivers: [
          for (final e in groups.entries) ...[
            if (e.key.isNotEmpty) SliverToBoxAdapter(child: _SectionTitle(e.key)),
            SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: _wide ? _wideCols : _cols,
                mainAxisSpacing: 1.5,
                crossAxisSpacing: 1.5,
              ),
              delegate: SliverChildBuilderDelegate(
                (context, i) {
                  final it = e.value[i];
                  return DragSelectItem(
                    key: ValueKey(it.id),
                    id: it.id,
                    drag: _drag,
                    onMenu: () => _itemMenu(it, media),
                    child: _MediaTile(
                      item: it,
                      thumbnail: _thumbnail(it.id),
                      ready: _thumbReady[it.id],
                      selected: _selected.contains(it.id),
                      selecting: _selecting,
                      onTap: () => _openItem(it, media),
                    ),
                  );
                },
                childCount: e.value.length,
              ),
            ),
          ],
          SliverToBoxAdapter(child: SizedBox(height: _bottomRoom)),
        ]),
      ),
    );
  }

  /// The open group has nothing in this section: say so, and offer the sections where
  /// it does have something, with their counts, one tap away.
  Widget _tagEmpty(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final items = _items ?? const <rust.ItemInfo>[];
    final elsewhere = [
      for (final s in vaultSections())
        if (s != _section) (s, items.where((i) => _inSection(s, i) && i.tagIds.contains(_tagId)).length),
    ].where((e) => e.$2 > 0).toList();
    return ListView(
      padding: const EdgeInsetsDirectional.fromSTEB(24, 56, 24, 24),
      children: [
        Icon(Icons.sell_rounded, size: 44, color: c.muted),
        const SizedBox(height: 12),
        Text(l.tagEmpty, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.callout)),
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (s, n) in elsewhere)
              ActionChip(
                key: ValueKey('tag-goto-${s.name}'),
                label: Text('${sectionLabel(l, s)} · $n', style: const TextStyle(fontWeight: FontWeight.w600)),
                avatar: const Icon(Icons.arrow_forward_rounded, size: 18),
                shape: const StadiumBorder(),
                onPressed: () => setState(() {
                  _section = s;
                  _keepSection = false;
                }),
              ),
          ],
        ),
      ],
    );
  }

  /// Notes or files: one neutral card of rows.
  static FileGroup _groupOf(rust.ItemInfo i) => switch (i.kind) {
        ItemKind.photo => FileGroup.photo,
        ItemKind.video => FileGroup.video,
        _ => fileGroupOf(fileKindOf(i.name, i.mime)),
      };

  /// Files with a row of chips over them, always all of them (owner 2026-11-03): All ·
  /// Photos · Videos · Documents · Other. None while Files is empty.
  Widget _files(BuildContext context, List<rust.ItemInfo> shown) {
    if (shown.isEmpty) return _list(context, shown, notes: false);
    final group = _fileGroup;
    final list = group == FileGroup.all ? shown : [for (final i in shown) if (_groupOf(i) == group) i];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _fileChips(context, FileGroup.values, group),
        Expanded(child: _list(context, list, notes: false)),
      ],
    );
  }

  /// The Library with All · Photos · Videos over it, always (as Files). None while empty.
  Widget _libraryWithChips(BuildContext context, List<rust.ItemInfo> shown) {
    if (shown.isEmpty) return _library(context, shown);
    final group = _libraryGroup;
    final list = group == FileGroup.all ? shown : [for (final i in shown) if (_groupOf(i) == group) i];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _fileChips(context, const [FileGroup.all, FileGroup.photo, FileGroup.video], group,
            onPick: (g) => setState(() => _libraryGroup = g)),
        Expanded(child: _library(context, list)),
      ],
    );
  }

  Widget _fileChips(BuildContext context, List<FileGroup> groups, FileGroup on, {ValueChanged<FileGroup>? onPick}) {
    final l = AppLocalizations.of(context);
    String label(FileGroup g) => switch (g) {
          FileGroup.all => l.searchAll,
          FileGroup.photo => l.kindPhotos,
          FileGroup.video => l.fileGroupVideos,
          FileGroup.document => l.fileGroupDocuments,
          FileGroup.other => l.fileGroupOther,
        };
    return _chipRow(context, 'file', [
      for (final g in groups) (g.name, label(g), g == on, () => onPick != null ? onPick(g) : setState(() => _fileGroup = g)),
    ]);
  }

  /// A row of chips to narrow a list, one chosen (Files, the Library, Passwords): each
  /// its key's name, its word, whether it is the chosen one, and its tap.
  Widget _chipRow(BuildContext context, String name, List<(String, String, bool, VoidCallback)> chips) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: Ui.chip + 12,
      child: ListView(
        key: ValueKey('$name-chips'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsetsDirectional.fromSTEB(14, 2, 6, 8),
        children: [
          for (final (id, word, on, tap) in chips)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Material(
                key: ValueKey('$name-chip-$id'),
                color: on ? cs.onSurface : cs.onSurface.withValues(alpha: .07),
                shape: const StadiumBorder(),
                child: InkWell(
                  customBorder: const StadiumBorder(),
                  onTap: tap,
                  child: Container(
                    height: Ui.chip,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    alignment: Alignment.center,
                    child: Text(word,
                        style: TextStyle(
                            fontSize: CsType.subhead, fontWeight: FontWeight.w600, color: on ? cs.surface : cs.onSurface)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// Passwords with a row of chips over them (owner 2026-11-24): All, then each kind
  /// the vault holds (Login · One-time code · Recovery codes). None with one kind only:
  /// there is nothing to narrow.
  Widget _passwords(BuildContext context, List<rust.ItemInfo> shown) {
    final held = [for (final k in const [ItemKind.login, ItemKind.otp, ItemKind.codes]) if (shown.any((i) => i.kind == k)) k];
    if (held.length < 2 || _tagId != null) return _list(context, shown, notes: false);
    final l = AppLocalizations.of(context);
    // The chosen kind's last item went: back to all of them.
    final kind = held.contains(_entryKind) ? _entryKind : null;
    final list = kind == null ? shown : [for (final i in shown) if (i.kind == kind) i];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _chipRow(context, 'entry', [
          ('all', l.searchAll, kind == null, () => setState(() => _entryKind = null)),
          for (final k in held) (k, entryKindLabel(l, k), kind == k, () => setState(() => _entryKind = k)),
        ]),
        Expanded(child: _list(context, list, notes: false)),
      ],
    );
  }

  Widget _list(BuildContext context, List<rust.ItemInfo> list, {required bool notes}) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    if (list.isEmpty) {
      if (_tagId != null) return _tagEmpty(context);
      if (_section == VaultSection.password) {
        return _Empty(
            icon: Icons.key_rounded,
            title: l.emptyPasswordsTitle,
            body: l.emptyPasswordsBody,
            // The add card, already on what kind of password.
            action: FilledButton.icon(
              key: const ValueKey('empty-add-password'),
              onPressed: () => _pickAdd(AddWhat.password),
              icon: const Icon(Icons.add_rounded),
              label: Text(l.newPassword),
            ));
      }
      return notes
          ? _Empty(icon: Icons.book_rounded, title: l.emptyNotesTitle, body: l.emptyNotesBody)
          : _Empty(icon: Icons.folder_rounded, title: l.emptyFilesTitle, body: l.emptyFilesBody);
    }
    _dragOrder = [for (final it in list) it.id];
    if (!notes && _filesAsGrid && _section == VaultSection.file) {
      return _pinchTiles('files-columns', Scrollbar(
        child: GridView.builder(
          key: const ValueKey('files-grid'),
          padding: EdgeInsetsDirectional.fromSTEB(12, 4, 12, _bottomRoom),
          // As many a row as pinched on a phone (three at first), as many as fit on a
          // computer (owner 2026-10-28: three tiles across a MacBook were each the size of
          // a page).
          gridDelegate: _wide
              ? const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 150, mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: .78)
              : SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _tileCols('files-columns'), mainAxisSpacing: 10, crossAxisSpacing: 10, childAspectRatio: .78),
          itemCount: list.length,
          itemBuilder: (context, i) {
            final it = list[i];
            return DragSelectItem(
              id: it.id,
              drag: _drag,
              onMenu: () => _itemMenu(it, list.where(_isMedia).toList()),
              child: _FileTile(
                item: it,
                selected: _selected.contains(it.id),
                selecting: _selecting,
                onTap: () => _openItem(it, list.where(_isMedia).toList()),
              ),
            );
          },
        ),
      ));
    }
    // Built row by row as the list scrolls (owner 2026-10-31: hundreds of thousands of
    // items must not be laid out at once); each row draws its part of the one card.
    final last = list.length - 1;
    return Scrollbar(
      child: ListView.builder(
        key: ValueKey('list-${_section.name}'),
        padding: EdgeInsetsDirectional.fromSTEB(12, 4, 12, _bottomRoom),
        itemCount: list.length,
        itemBuilder: (context, i) {
          final it = list[i];
          return Material(
            color: Theme.of(context).cardColor,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(i == 0 ? 14 : 0),
              bottom: Radius.circular(i == last ? 14 : 0),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                if (i > 0) Divider(height: 1, indent: notes ? 16 : 70, color: c.border.withValues(alpha: .6)),
                DragSelectItem(
                  id: it.id,
                  drag: _drag,
                  onMenu: () => _itemMenu(it, notes ? const [] : list.where(_isMedia).toList()),
                  // A one-time code shows in the list, a tap copies it (owner 2026-11-24);
                  // not in Top Secret Mode, where it is read on its page only.
                  child: it.kind == ItemKind.otp && !TopSecretMode.on
                      ? CodeRow(
                          item: it,
                          selected: _selected.contains(it.id),
                          selecting: _selecting,
                          onOpen: () => _openItem(it, const []),
                        )
                      : ItemKind.isEntry(it.kind)
                      ? EntryRow(
                          item: it,
                          selected: _selected.contains(it.id),
                          selecting: _selecting,
                          onTap: () => _openItem(it, const []),
                        )
                      : notes
                      ? _NoteRow(
                          item: it,
                          preview: notePreviews() ? _preview(it) : null,
                          selected: _selected.contains(it.id),
                          selecting: _selecting,
                          onTap: () => _openItem(it, const []),
                        )
                      : _FileRow(
                          item: it,
                          thumbnail: _rowPicture(it) ? _thumbnail(it.id) : null,
                          selected: _selected.contains(it.id),
                          selecting: _selecting,
                          onTap: () => _openItem(it, list.where(_isMedia).toList()),
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ---------- tags ("nhóm", docs/naming.md) ----------

  /// Every tag, by id.
  Map<String, rust.ItemInfo> get _tags =>
      {for (final i in _items ?? const <rust.ItemInfo>[]) if (i.kind == ItemKind.tag) i.id: i};

  rust.ItemInfo? get _openTag => _tagId == null ? null : _tags[_tagId];

  /// Item kinds each section shows.
  static bool _inSection(VaultSection s, rust.ItemInfo i) => switch (s) {
        VaultSection.home => false,
        VaultSection.note => i.kind == ItemKind.note,
        VaultSection.library => i.kind == ItemKind.photo || i.kind == ItemKind.video,
        VaultSection.audio => i.kind == ItemKind.audio,
        // Top secret has no Library: its photos and videos (camera shots, and those
        // from before the split) are files there.
        // A kind from a newer version is listed among the files, as a row that opens nothing.
        VaultSection.file => i.kind == ItemKind.file ||
            !ItemKind.isKnown(i.kind) ||
            (TopSecretMode.on && (i.kind == ItemKind.photo || i.kind == ItemKind.video)),
        VaultSection.password => ItemKind.isEntry(i.kind),
      };

  /// What the section on show holds, narrowed to the open tag.
  /// The open section's items in the chosen order, favourites first (the library keeps
  /// its date groups, so there they only carry a star).
  List<rust.ItemInfo> _shown(List<rust.ItemInfo> items) {
    final out = items
        .where((i) => _inSection(_section, i) && (_tagId == null || i.tagIds.contains(_tagId)))
        .toList();
    final sort = _sort;
    int by(rust.ItemInfo a, rust.ItemInfo b) => switch (sort) {
          ItemSort.newest => b.createdMs.compareTo(a.createdMs),
          ItemSort.oldest => a.createdMs.compareTo(b.createdMs),
          // Case and accents aside: "Đà Lạt" sorts with "da lat".
          ItemSort.name => fold(a.name).compareTo(fold(b.name)),
          ItemSort.size => b.sizeBytes.compareTo(a.sizeBytes),
          ItemSort.smallest => a.sizeBytes.compareTo(b.sizeBytes),
          ItemSort.edited => b.modifiedMs.compareTo(a.modifiedMs),
        };
    final pinFirst = _section != VaultSection.library;
    out.sort((a, b) {
      if (pinFirst && a.isFavorite != b.isFavorite) return a.isFavorite ? -1 : 1;
      final c = by(a, b);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    return out;
  }

  /// This section's order (Prefs `sort-<section>`): newest first unless changed.
  ItemSort get _sort {
    final saved = Prefs.read('sort-${_section.name}');
    // Passwords are looked up by name: A to Z unless changed.
    final sort = ItemSort.values.where((v) => v.name == saved).firstOrNull ??
        (_section == VaultSection.password ? ItemSort.name : ItemSort.newest);
    // The library is grouped by date, or one grid by size (owner 2026-10-28): name and
    // last edit mean nothing there.
    if (_section == VaultSection.library && (sort == ItemSort.name || sort == ItemSort.edited)) return ItemSort.newest;
    return sort;
  }

  /// Files as a grid of tiles instead of rows (Prefs `files-view`).
  bool get _filesAsGrid => Prefs.read('files-view') == 'grid';

  /// The home page's list of everything as a grid of tiles (Prefs `home-view`).
  bool get _homeAsGrid => Prefs.read('home-view') == 'grid';

  /// The pref that holds [section]'s view, where it has a choice (owner 2026-10-31: in
  /// ⋯, not in Sort; the home page too).
  static String? _viewPref(VaultSection section) => switch (section) {
        VaultSection.file => 'files-view',
        VaultSection.home => 'home-view',
        _ => null,
      };

  /// Sort, from ⋯ in the header.
  Future<void> _sortMenu() async {
    final l = AppLocalizations.of(context);
    final now = _sort;
    final options = switch (_section) {
      VaultSection.library => [ItemSort.newest, ItemSort.oldest, ItemSort.size, ItemSort.smallest],
      VaultSection.note => ItemSort.values,
      // Sizes mean nothing for a password.
      VaultSection.password => [ItemSort.newest, ItemSort.oldest, ItemSort.name, ItemSort.edited],
      _ => [ItemSort.newest, ItemSort.oldest, ItemSort.name, ItemSort.size, ItemSort.smallest],
    };
    String label(ItemSort s) => switch (s) {
          ItemSort.newest => l.sortNewest,
          ItemSort.oldest => l.sortOldest,
          ItemSort.name => l.sortName,
          ItemSort.size => l.sortSize,
          ItemSort.smallest => l.sortSmallest,
          ItemSort.edited => l.sortEdited,
        };
    await showItemMenu(context, title: l.sortBy, entries: [
      for (final o in options)
        MenuEntry(o == now ? Icons.check_rounded : null, label(o), () {
          Prefs.write('sort-${_section.name}', o.name);
          setState(() {});
        }, key: ValueKey('sort-${o.name}')),
    ]);
  }

  Future<void> _toggleFavorite(rust.ItemInfo item) async {
    try {
      await rust.setItemFavorite(id: item.id, isFavorite: !item.isFavorite);
      await _reload();
    } on rust.VaultError catch (e) {
      if (mounted) _snack(vaultErrorText(AppLocalizations.of(context), e));
    }
  }

  Future<String?> _askTagName({required String title, String name = ''}) {
    final l = AppLocalizations.of(context);
    return promptCard(context, title: title, initial: name, hint: l.tagName, allowEmpty: false);
  }

  Future<rust.ItemInfo?> _newTag() async {
    final l = AppLocalizations.of(context);
    final name = await _askTagName(title: l.newTag);
    if (name == null) return null;
    try {
      final tag = await rust.createTag(name: name, createdMs: nowMs());
      await _reload();
      return tag;
    } on rust.VaultError catch (e) {
      if (mounted) _snack(vaultErrorText(l, e));
      return null;
    }
  }

  Future<void> _renameTag(rust.ItemInfo tag) async {
    final l = AppLocalizations.of(context);
    final name = await _askTagName(title: l.renameTag, name: tag.name);
    if (name == null) return;
    try {
      await rust.renameTag(tagId: tag.id, name: name);
    } catch (e) {
      if (mounted && !_locked) _snack(_failure(e));
      return;
    }
    _reload();
  }

  Future<void> _deleteTag(rust.ItemInfo tag) async {
    final l = AppLocalizations.of(context);
    final ok = await confirmDelete(context,
        title: l.deleteTagTitle(tag.name), body: l.deleteTagBody, action: l.deleteTag, icon: Icons.sell_rounded);
    if (!ok || !mounted) return;
    try {
      await rust.deleteTag(tagId: tag.id);
    } catch (e) {
      if (mounted && !_locked) _snack(_failure(e));
      return;
    }
    if (!mounted) return;
    if (_tagId == tag.id) setState(() => _tagId = null);
    _reload();
  }

  /// Every tag in a sheet: open one, or make a new one.
  Future<void> _allTags() async {
    final l = AppLocalizations.of(context);
    final items = _items ?? const <rust.ItemInfo>[];
    final tags = _tags.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    const create = '+', menu = '?';
    final picked = await pushPage<String>(
      context,
      title: l.allTags,
      builder: (context) => ListView(
            children: [
              for (final t in tags)
                ListTile(
                  leading: const Icon(Icons.sell_rounded),
                  title: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: Text('${items.where((i) => i.tagIds.contains(t.id)).length}'),
                  onTap: () => Navigator.pop(context, t.id),
                  onLongPress: () => Navigator.pop(context, '$menu${t.id}'),
                ),
              ListTile(
                leading: const Icon(Icons.add),
                title: Text(l.newTag),
                onTap: () => Navigator.pop(context, create),
              ),
            ],
          ),
    );
    if (picked == null || !mounted) return;
    if (picked == create) {
      final t = await _newTag();
      if (t != null) setState(() => _tagId = t.id);
    } else if (picked.startsWith(menu)) {
      final t = _tags[picked.substring(menu.length)];
      if (t != null) await _tagMenu(t);
    } else {
      setState(() => _tagId = picked);
    }
  }

  /// Put the selection into tags, or take it out: one switch per tag, on when every
  /// selected item carries it.
  Future<void> _tagSelected() async {
    final l = AppLocalizations.of(context);
    final items = {for (final i in _items ?? const <rust.ItemInfo>[]) i.id: i};
    final ids = _selected.toList();
    final count = ids.length;
    final result = await pushPage<Map<String, bool>>(
      context,
      title: l.tagSelected(count),
      builder: (context) => _TagSheet(
        tags: _tags.values.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())),
        carried: (tagId) => ids.where((id) => items[id]?.tagIds.contains(tagId) ?? false).length,
        total: count,
        onNewTag: _newTag,
      ),
    );
    if (result == null || result.isEmpty || !mounted) return;
    try {
      for (final e in result.entries) {
        await rust.setTag(itemIds: ids, tagId: e.key, tagged: e.value);
      }
      setState(_endSelect);
      await _reload();
    } on rust.VaultError catch (e) {
      if (mounted) _snack(vaultErrorText(l, e));
    }
  }

  // ---------- a computer's window, as Finder (owner 2026-10-28) ----------

  /// A computer's wide window: small rows, a toolbar, a status line (not on an iPad,
  /// which is touched).
  bool get _desk => _wide && Device.desktop;

  bool get _deskSectionHasViews =>
      _section == VaultSection.library || _section == VaultSection.file || _section == VaultSection.note;

  /// List (columns) or icons, per section; files and notes start as a list, photos as icons.
  bool get _deskList {
    if (!_desk || !_deskSectionHasViews) return false;
    final saved = Prefs.read('desk-view-${_section.name}');
    return saved == null ? _section != VaultSection.library : saved == 'list';
  }

  void _setDeskList(bool list) => setState(() => Prefs.write('desk-view-${_section.name}', list ? 'list' : 'icons'));

  (DeskColumn, bool) get _deskSort {
    final saved = Prefs.read('desk-sort-${_section.name}')?.split(':');
    final col = DeskColumn.values.where((c) => c.name == saved?.first).firstOrNull ?? DeskColumn.date;
    return (col, saved != null && saved.length > 1 ? saved[1] == 'asc' : col == DeskColumn.name || col == DeskColumn.kind);
  }

  /// A header clicked: by that column, or the other way when it already is.
  void _deskSortBy(DeskColumn col) {
    final (now, asc) = _deskSort;
    final up = now == col ? !asc : col == DeskColumn.name || col == DeskColumn.kind;
    setState(() => Prefs.write('desk-sort-${_section.name}', '${col.name}:${up ? 'asc' : 'desc'}'));
  }

  Widget _deskTable(List<rust.ItemInfo> shown) {
    if (shown.isEmpty) return _list(context, shown, notes: _section == VaultSection.note);
    final l = AppLocalizations.of(context);
    final (col, asc) = _deskSort;
    final added = _section == VaultSection.library;
    int by(rust.ItemInfo a, rust.ItemInfo b) => switch (col) {
          DeskColumn.name => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
          DeskColumn.kind => itemKindLabel(l, a).compareTo(itemKindLabel(l, b)),
          DeskColumn.size => a.sizeBytes.compareTo(b.sizeBytes),
          DeskColumn.date => (added ? a.createdMs : a.modifiedMs).compareTo(added ? b.createdMs : b.modifiedMs),
        };
    final rows = [...shown]..sort((a, b) => asc ? by(a, b) : by(b, a));
    _dragOrder = [for (final it in rows) it.id];
    final media = rows.where(_isMedia).toList();
    return DeskTable(
      items: rows,
      thumbnail: (it) => _rowPicture(it) ? _thumbnail(it.id) : null,
      onOpen: (it) => _openItem(it, media),
      onMenu: (it) => _itemMenu(it, media),
      sortColumn: col,
      ascending: asc,
      onSort: _deskSortBy,
      selected: _selected,
      selecting: _selecting,
      onToggle: _toggle,
      dateIsAdded: added,
    );
  }

  /// One toolbar line (Finder's): the place, then the views, order, Select and Search.
  Widget _deskBar(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final open = _openTag;
    final any = _items != null && !_empty && _shown(_items!).isNotEmpty;
    Widget view(bool list, IconData icon, String tip) {
      final on = _deskList == list;
      return Tooltip(
        message: tip,
        child: InkWell(
          key: ValueKey(list ? 'desk-view-list' : 'desk-view-icons'),
          borderRadius: BorderRadius.circular(6),
          onTap: () => _setDeskList(list),
          child: Container(
            width: 32,
            height: 26,
            decoration: BoxDecoration(color: on ? ink.withValues(alpha: .12) : null, borderRadius: BorderRadius.circular(6)),
            child: Icon(icon, size: 18, color: on ? ink : c.muted),
          ),
        ),
      );
    }

    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: c.border))),
      child: Row(children: [
        if (open != null)
          Padding(padding: const EdgeInsetsDirectional.only(end: 8), child: RoundBack(size: 36, onTap: () => setState(() => _tagId = null))),
        Expanded(
          child: Text(
            open?.name ?? (_empty ? '' : sectionLabel(l, _section)),
            key: const ValueKey('vault-title'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w700),
          ),
        ),
        if (_deskSectionHasViews && any) ...[
          Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(color: ink.withValues(alpha: .05), borderRadius: BorderRadius.circular(8)),
            child: Row(children: [
              view(false, Icons.grid_view_rounded, l.viewGrid),
              view(true, Icons.view_list_rounded, l.viewList),
            ]),
          ),
          const SizedBox(width: 6),
        ],
        // Icons order with the menu; a list orders by its headers.
        if (any && !_deskList && _section != VaultSection.home)
          IconButton(key: const ValueKey('sort-button'), tooltip: l.sortBy, icon: const Icon(Icons.swap_vert_rounded, size: 20), onPressed: _sortMenu),
        if (selectShown && any && _section != VaultSection.home)
          TextButton(key: const ValueKey('select-button'), onPressed: () => setState(() => _selectMode = true), child: Text(l.select)),
        const SizedBox(width: 6),
        SizedBox(
          width: 220,
          height: 30,
          child: Material(
            color: ink.withValues(alpha: .06),
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              key: const ValueKey('desk-search'),
              borderRadius: BorderRadius.circular(8),
              onTap: _openSearch,
              child: Row(children: [
                const SizedBox(width: 8),
                Icon(Icons.search, size: 17, color: c.muted),
                const SizedBox(width: 6),
                Text(l.search, style: TextStyle(fontSize: CsType.footnote, color: c.muted)),
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  /// Finder's status line: how many, how big, of what is shown.
  Widget _deskStatus(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final shown = _items == null || _empty ? const <rust.ItemInfo>[] : _shown(_items!).where((i) => i.kind != ItemKind.tag).toList();
    final bytes = shown.fold<BigInt>(BigInt.zero, (a, i) => a + i.sizeBytes);
    return Container(
      key: const ValueKey('desk-status'),
      height: 26,
      alignment: Alignment.center,
      decoration: BoxDecoration(border: Border(top: BorderSide(color: c.border))),
      child: Text(shown.isEmpty ? '' : l.storageUsed(fileSize(bytes), shown.length),
          style: TextStyle(fontSize: CsType.caption1, color: c.muted)),
    );
  }

  Widget _content(BuildContext context) {
    final items = _items;
    if (items == null) return const Center(child: CircularProgressIndicator());
    if (_empty) {
      return _Welcome(
        vault: _vault,
        bottomPad: _bottomRoom,
        tiles: AddTiles(key: _tilesKey, camera: _hasCamera, voice: vaultSections().contains(VaultSection.audio), onPick: _pickAdd),
      );
    }
    final shown = _shown(items);
    if (_deskList) return _deskTable(shown);
    return switch (_section) {
      VaultSection.home => _home(context, items),
      VaultSection.note => _list(context, shown, notes: true),
      VaultSection.file => _files(context, shown),
      VaultSection.audio when _tagId != null && shown.isEmpty && !_recordingNow => _tagEmpty(context),
      VaultSection.audio => RecorderView(
          key: _recorder,
          items: shown,
          tagId: _tagId,
          bottomPad: _bottomRoom,
          onSaved: _reload,
          onRecordingChanged: (v) => setState(() => _recordingNow = v),
          selected: _selected,
          selecting: _selecting,
          onToggleSelect: _toggle,
          onOpen: (it) => _openItem(it, const []),
          onMenu: (it) => _itemMenu(it, const []),
          drag: _drag,
          onOrder: (ids) => _dragOrder = ids,
        ),
      VaultSection.library => _libraryWithChips(context, shown),
      VaultSection.password => _passwords(context, shown),
    };
  }

  /// The home tab: the overview (the sections, the groups, what was added last), each a
  /// tap away; Search is the header's round button, as on every tab.
  Widget _home(BuildContext context, List<rust.ItemInfo> items) {
    final things = items.where((i) => i.kind != ItemKind.tag).toList();
    return _pinchTiles('home-columns', VaultOverview(
      items: items,
      columns: _tileCols('home-columns'),
      thumbnail: _thumbnail,
      bottomPad: _bottomRoom,
      grid: _homeAsGrid,
      header: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 4),
          // Search is the round button in the header, as on every tab (owner 2026-11-07:
          // one look on every page); a computer has it in its toolbar.
          // Count, size and Google Drive are under the title now, as on every tab.
          const SizedBox(height: 8),
          if (things.isNotEmpty)
            SecondPlaceNudge(
              onAdd: _openSync,
            ),
        ],
      ),
      onKind: (s) => setState(() {
        _section = s;
        _keepSection = false;
        if (s == VaultSection.file) _fileGroup = FileGroup.all;
        if (s == VaultSection.password) _entryKind = null;
        Prefs.write('vault-section', s.name);
      }),
      onCategory: (k) => setState(() {
        final inLibrary = !TopSecretMode.on && (k == OverviewKind.photo || k == OverviewKind.video);
        final s = switch (k) {
          OverviewKind.note => VaultSection.note,
          OverviewKind.audio => VaultSection.audio,
          OverviewKind.password => VaultSection.password,
          _ when inLibrary => VaultSection.library,
          _ => VaultSection.file,
        };
        final group = switch (k) {
          OverviewKind.photo => FileGroup.photo,
          OverviewKind.video => FileGroup.video,
          OverviewKind.document => FileGroup.document,
          OverviewKind.other => FileGroup.other,
          _ => FileGroup.all,
        };
        if (inLibrary) {
          _libraryGroup = group;
        } else {
          _fileGroup = group;
        }
        _section = s;
        // Passwords show on the home page even with none (owner 2026-11-07): its empty
        // page stays open, offering to add one.
        _keepSection = _countIn(s) == 0;
        Prefs.write('vault-section', s.name);
      }),
      onGroup: (g) => setState(() {
        _tagId = g.id;
        // A group opens on the first section where it has something.
        _section = vaultSections().firstWhere(
          (s) => s != VaultSection.home && things.any((i) => _inSection(s, i) && i.tagIds.contains(g.id)),
          orElse: () => VaultSection.library,
        );
      }),
      onOpen: (it) => _openItem(it, things.where(_isMedia).toList()),
      onMenu: (it) => _itemMenu(it, things.where(_isMedia).toList()),
      onGroupMenu: _tagMenu,
    ));
  }

  /// Large title (the section, or the open tag with Back and a ⋯ menu); Search and
  /// Settings are glass circles on the right.
  Widget _header(BuildContext context) {
    final l = AppLocalizations.of(context);
    final open = _openTag;
    // Under the big title, on every tab alike: how many, how big, and where Google Drive
    // stands right after it (owner 2026-11-04; the count as the iPhone's Photos,
    // 2026-10-29). The home tab counts the whole vault.
    final List<rust.ItemInfo>? held = _items == null || _empty
        ? null
        : (_section == VaultSection.home && _tagId == null ? _items! : _shown(_items!)).where((i) => i.kind != ItemKind.tag).toList();
    final count = held?.length;
    final bytes = held?.fold<BigInt>(BigInt.zero, (a, i) => a + i.sizeBytes);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(Ui.side, 8, Ui.side, 4),
      child: Row(
        children: [
          // No vault icon here: it shows once when the vault opens; change it in Settings.
          if (open != null) ...[
            RoundBack(onTap: () => setState(() => _tagId = null)),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                // Inside a group, say so above its name: the page is narrowed to it.
                if (open != null)
                  Text('${l.tagAction} · ${sectionLabel(l, _section)}',
                      key: const ValueKey('group-label'),
                      style: TextStyle(fontSize: CsType.footnote, fontWeight: FontWeight.w600, color: CsColors.of(context).muted)),
                Row(children: [
                  Flexible(
                    child: Text(
                      open?.name ?? (_empty ? '' : sectionLabel(l, _section)),
                      key: const ValueKey('vault-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: open != null ? CsType.title1 : CsType.largeTitle, fontWeight: FontWeight.w700, letterSpacing: -.5),
                    ),
                  ),
                  // Cozy Safe Beta only: which of the two apps this is.
                  if (betaBuild) const Padding(padding: EdgeInsetsDirectional.only(start: 8), child: BetaTag()),
                ]),
                if (count != null && bytes != null)
                  Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(
                      child: Text('${l.itemsCount(count)} · ${fileSize(bytes)}',
                          key: const ValueKey('vault-count'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w600, color: CsColors.of(context).muted)),
                    ),
                    const SizedBox(width: 8),
                    HomeSyncIcon(dense: true, onTap: _openSync),
                  ]),
              ],
            ),
          ),
          // Select, sort and the group's own actions in one ⋯ (owner 2026-10-28: the
          // header had four buttons and a word; now Search, ⋯ and Settings at most).
          if (_moreEntries(l, open).isNotEmpty) ...[
            GlassButton(key: const ValueKey('more-button'), icon: Icons.more_horiz, tooltip: l.more, size: Ui.circle, onTap: () => _moreMenu(open)),
            const SizedBox(width: 8),
          ],
          // Every tab, the overview too (owner 2026-11-07: one look on every page).
          GlassButton(key: const ValueKey('search-button'), icon: Icons.search, tooltip: l.search, size: Ui.circle, onTap: _openSearch),
          // Inside a group the header is crowded; Settings is one Back away. A wide window
          // has it in the sidebar.
          if (open == null && !_wide) ...[
            const SizedBox(width: 8),
            KeyedSubtree(
              key: _settingsKey,
              // A red dot when automatic sync failed (owner 2026-10-27).
              child: SyncAlertBadge(
                child: _withTopSecretCorner(GlassButton(
                  key: const ValueKey('settings-button'),
                  icon: Icons.settings_rounded,
                  tooltip: l.settings,
                  size: Ui.circle,
                  onTap: _openSettings,
                )),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The mode shows as the page's red wash now ([TopSecretWash]), not on this button.
  Widget _withTopSecretCorner(Widget button) => button;

  /// What the header's ⋯ offers: Select, Sort, and inside a group its rename and delete.
  List<MenuEntry> _moreEntries(AppLocalizations l, rust.ItemInfo? open) {
    final shown = _items == null || _empty ? const <rust.ItemInfo>[] : _shown(_items!);
    return [
      if (selectShown && shown.isNotEmpty)
        MenuEntry(Icons.check_circle_outline_rounded, l.select, () => setState(() => _selectMode = true), key: const ValueKey('select-button')),
      if (_section != VaultSection.home && shown.length > 1)
        MenuEntry(Icons.swap_vert_rounded, l.sortBy, _sortMenu, key: const ValueKey('sort-button')),
      if (_viewPref(_section) case final pref?)
        Prefs.read(pref) == 'grid'
            ? MenuEntry(Icons.format_list_bulleted_rounded, l.viewList, () => setState(() => Prefs.write(pref, 'list')),
                key: const ValueKey('files-view'))
            : MenuEntry(Icons.grid_view_outlined, l.viewGrid, () => setState(() => Prefs.write(pref, 'grid')),
                key: const ValueKey('files-view')),
      if (_section == VaultSection.password && !_locked) ...[
        // Top Secret takes new items by camera and Paste only (ADR 0009): no file import.
        if (!TopSecretMode.on)
          MenuEntry(Icons.upload_file_outlined, l.importCsvTitle, _importPasswords, key: const ValueKey('csv-import-menu')),
        if ((_items ?? const <rust.ItemInfo>[]).any((i) => i.kind == ItemKind.login && i.deletedMs == null))
          MenuEntry(Icons.health_and_safety_outlined, l.passwordCheckTitle, _checkPasswords, key: const ValueKey('password-check-menu')),
      ],
      if (open != null) ...[
        MenuEntry(Icons.edit_outlined, l.renameTag, () => _renameTag(open), key: const ValueKey('rename-tag')),
        MenuEntry(Icons.delete_outline_rounded, l.deleteTag, () => _deleteTag(open), danger: true, key: const ValueKey('delete-tag')),
      ],
    ];
  }

  Future<void> _moreMenu(rust.ItemInfo? open) =>
      showItemMenu(context, entries: _moreEntries(AppLocalizations.of(context), open));

  /// Two columns (owner 2026-10-28, iPad and computer; three before): the sidebar, always
  /// there, and the main column, which shows the list, or the item opened from it, or
  /// Settings, Recently deleted or Sync. No bar at the bottom: the sidebar holds the
  /// sections, Add and Lock.
  Widget _wideLayout(BuildContext context, Widget header, Widget? banner, List<VaultSection> sections, bool empty) {
    final selecting = _selecting;
    final width = MediaQuery.sizeOf(context).width;
    final focus = _focus != null && (_items ?? const <rust.ItemInfo>[]).any((i) => i.id == _focus!.id) ? _focus : null;
    final listWidth = width - sidebarWidth - 1;
    _wideCols = (listWidth / 130).floor().clamp(3, 10);
    final items = _items ?? const <rust.ItemInfo>[];
    int count(String tagId) => items.where((i) => i.kind != ItemKind.tag && i.tagIds.contains(tagId)).length;
    final groups = [for (final t in _tags.values) (t, count(t.id))]
      ..sort((a, b) => a.$1.name.toLowerCase().compareTo(b.$1.name.toLowerCase()));
    final divider = VerticalDivider(width: 1, thickness: 1, color: CsColors.of(context).border);
    return MenuPointer(
      child: Scaffold(
        bottomNavigationBar: selecting
            ? _SelectionBar(
                enabled: _selected.isNotEmpty,
                onDone: () => setState(_endSelect),
                allSelected: _allShownSelected,
                onSelectAll: _toggleSelectAll,
                onSend: _selectedSecure ? null : _sendSelected,
                onSave: _selectedMedia ? _saveSelected : null,
                onTag: _tagSelected,
                onRename: _renamable == null ? null : _renameSelected,
                onDelete: _deleteSelected)
            : null,
        body: SafeArea(
          child: Stack(
            key: _wideBodyKey,
            children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: sidebarWidth,
                child: WideSidebar(
                  addKey: _wideAddKey,
                  vault: _vault,
                  sections: sections.isEmpty ? const [VaultSection.home] : sections,
                  section: _section,
                  groups: groups,
                  groupId: _tagId,
                  onSection: (s) => setState(() {
                    _mainBack();
                    _tagId = null;
                    _pickSection(s);
                  }),
                  onGroup: (id) => setState(() {
                    _mainBack();
                    _tagId = id;
                  }),
                  onAdd: () => setState(() {
                    _adding = true;
                    _openAdd();
                  }),
                  onSync: _openSync,
                  onTrash: () {
                    setState(_mainBack);
                    _openTrash();
                  },
                  onSettings: () {
                    setState(_mainBack);
                    _openSettings();
                  },
                  onLock: _lock,
                ),
              ),
              divider,
              Expanded(
                // Pages opened here (Settings, Recently deleted, Sync, and what they open)
                // stay in this column; the sidebar stays beside them.
                child: Navigator(
                  key: _mainNav,
                  onDidRemovePage: (_) {},
                  pages: [
                    MaterialPage<void>(
                      key: const ValueKey('vault-main'),
                      child: focus != null ? _wideItem(context, focus) : Stack(
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_desk) _deskBar(context) else header,
                        ?banner,
                        Expanded(
                          child: DragSelectArea(
                            key: _contentKey,
                            drag: _drag,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 150),
                              child: KeyedSubtree(
                                key: ValueKey('${_section.name}/$_tagId'),
                                // The overview reads as a page, not stretched across the window.
                                child: _section == VaultSection.home && _tagId == null
                                    ? Align(
                                        alignment: Alignment.topCenter,
                                        child: ConstrainedBox(
                                            constraints: const BoxConstraints(maxWidth: 760), child: _content(context)),
                                      )
                                    : _content(context),
                              ),
                            ),
                          ),
                        ),
                        if (_desk && _section != VaultSection.home) _deskStatus(context),
                      ],
                    ),
                  ],
                ),
                    ),
                  ],
                ),
              ),
            ],
          ),
              // The ways to add, dropping from under the sidebar's Add button.
              if (_addShown)
                Positioned.fill(
                  child: AddCardOverlay(
                    open: _adding,
                    onGone: _addGone,
                    ways: _allWays(),
                    bottom: 24,
                    dropFrom: _wideAddDrop(),
                    hovered: _hover,
                    way: _addWay,
                    onBack: _addBack,
                    onPick: _pickAdd,
                    onClose: _closeAdd,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// The item opened from the list, in the main column in place of the list (a wide
  /// window): Back returns to the list where it was.
  Widget _wideItem(BuildContext context, rust.ItemInfo item) {
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(8, 6, 8, 0),
            child: Row(children: [
              RoundBack(key: const ValueKey('wide-item-back'), onTap: () => setState(() => _focus = null)),
            ]),
          ),
          Expanded(
            child: CallbackShortcuts(
              bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => setState(() => _focus = null)},
              child: Focus(
                autofocus: true,
                child: QuickLook(
                  key: ValueKey('pane-${item.id}'),
                  item: item,
                  vaultId: _vault.id,
                  onResult: (r) => _paneResult(item, r),
                  menu: _viewerMenu,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A button for every group, then the groups that hold anything as chips (with their
  /// whole count; the open one first and marked), then "New group".
  Widget _tagChips(BuildContext context) {
    final l = AppLocalizations.of(context);
    final items = _items ?? const <rust.ItemInfo>[];
    // The whole group's count, the same in every section and in All groups (owner
    // 2026-10-21); a group with nothing in this section still shows, and opening it
    // offers the sections where it has something.
    int count(String tagId) => items.where((i) => i.kind != ItemKind.tag && i.tagIds.contains(tagId)).length;
    final all = _tags.values.toList();
    // The open tag first, then the others by name.
    final here = all.where((t) => t.id == _tagId || count(t.id) > 0).toList()
      ..sort((a, b) => a.id == _tagId
          ? -1
          : b.id == _tagId
              ? 1
              : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final primary = Theme.of(context).colorScheme.primary;
    Widget link(Key key, IconData icon, String text, VoidCallback onTap) => Semantics(
          button: true,
          child: InkWell(
            key: key,
            borderRadius: BorderRadius.circular(13),
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 19, color: primary),
                  const SizedBox(width: 6),
                  Text(text, style: TextStyle(color: primary, fontWeight: FontWeight.w700, fontSize: CsType.footnote)),
                ],
              ),
            ),
          ),
        );
    return SizedBox(
      height: Ui.chip + 14,
      child: ListView(
        // A new list per open tag: the row starts at the beginning again.
        key: ValueKey('tags-$_tagId'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsetsDirectional.fromSTEB(14, 6, 14, 8),
        children: [
          // Every group, always in reach at the start of the row (the sheet also makes new ones).
          if (all.isNotEmpty) ...[
            Tooltip(
              message: l.allTags,
              child: Semantics(
                button: true,
                label: l.allTags,
                child: Material(
                  key: const ValueKey('all-tags'),
                  color: Theme.of(context).cardColor,
                  borderRadius: BorderRadius.circular(13),
                  elevation: .5,
                  shadowColor: Colors.black26,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(13),
                    onTap: _allTags,
                    child: SizedBox(width: Ui.chip + 8, child: Icon(Icons.sell_rounded, size: 20, color: primary)),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          for (final t in here) ...[
            _TagChip(
              tag: t,
              count: count(t.id),
              open: t.id == _tagId,
              onTap: () => setState(() => _tagId = t.id == _tagId ? null : t.id),
              onLongPress: () => _tagMenu(t),
            ),
            const SizedBox(width: 8),
          ],
          link(const ValueKey('new-tag'), Icons.add, l.newTag, () async {
            final t = await _newTag();
            if (t != null && mounted) setState(() => _tagId = t.id);
          }),
        ],
      ),
    );
  }

  /// After the unlock spin (it ends ~0.45 s after this screen appears): fade in, hold,
  /// fade out. Taps go through; nothing waits for it.
  Widget _revealOverlay() => Positioned.fill(
        child: AnimatedBuilder(
          animation: _reveal,
          builder: (context, _) {
            // Off for still shots, and gone once it has played.
            if (!_revealOn || _reveal.isCompleted) return const SizedBox.shrink();
            final t = _reveal.value;
            double seg(double a, double b) => ((t - a) / (b - a)).clamp(0.0, 1.0);
            // The vault's content stays hidden under the page colour until the icon has come
            // and gone: icon in, hold, icon out, then the content shows (docs/ui.md).
            // The icon arrives sharp from the unlock (the dial left it there): hold it,
            // fade it, then the content.
            final icon = 1 - Curves.easeIn.transform(seg(.22, .55));
            final cover = 1 - Curves.easeOut.transform(seg(.5, 1));
            const scale = 1.0;
            // Nothing under the cover can be tapped while it is up.
            return AbsorbPointer(
              absorbing: cover > .5,
              child: Opacity(
                opacity: cover,
                child: ColoredBox(
                  color: Theme.of(context).scaffoldBackgroundColor,
                  child: Center(
                    child: Opacity(
                      opacity: icon,
                      child: Transform.scale(
                        scale: scale,
                        child: VaultBadge(icon: _vault.icon, color: _vault.color, size: 120),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      );

  void _pickSection(VaultSection k) {
    if (_recordingNow) return;
    setState(() {
      _section = k;
      _keepSection = false;
      _selected.clear();
    });
    _blurTip();
  }

  static const _blurTipPref = 'blur-tip-seen';
  bool _blurTipBusy = false;

  /// Once, the first time the Library shows blurred thumbnails: a tip on the first one
  /// saying why (owner 2026-11-04: blurred squares looked like a fault, and a button or a
  /// line for it crowded the header; a tour at the start is skipped and forgotten, so the
  /// tip comes where the thing is met).
  Future<void> _blurTip() async {
    if (_blurTipBusy || Prefs.read(_blurTipPref) == '1') return;
    bool ready() =>
        mounted &&
        !_locked &&
        !_adding &&
        !_selecting &&
        _section == VaultSection.library &&
        !TopSecretMode.on &&
        blurThumbnails() &&
        (ModalRoute.of(context)?.isCurrent ?? false) &&
        (_items ?? const <rust.ItemInfo>[]).any((i) => i.kind == ItemKind.photo || i.kind == ItemKind.video);
    if (!ready()) return;
    _blurTipBusy = true;
    try {
      // A test build's test vault shows thumbnails clearly: nothing to explain there.
      if (await TestLogin.isOpen()) return;
      // Let the blurred squares draw first.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      if (!ready()) return;
      final target = _firstItemRect();
      if (target == null || !mounted) return;
      Prefs.write(_blurTipPref, '1');
      final l = AppLocalizations.of(context);
      await showCoachTour(context, [
        TourTip(id: 'blur', target: () => _firstItemRect() ?? target, title: l.blurTipTitle,
            body: l.blurTipBody(l.blurThumbs, settingsPath(l, SettingsSpot.blurThumbs)), also: [l.blurThumbs],
            // As the screenshot card: Settings opens on the very row, lit.
            action: (l.settings, () {
              if (mounted && !_locked) _openSettings(focus: SettingsSpot.blurThumbs);
            })),
      ]);
    } finally {
      _blurTipBusy = false;
    }
  }

  bool _wordsTipBusy = false;

  /// Once, on a later open (not after the tour of a new vault), when the 24 words were not
  /// typed back as the vault was made (owner 2026-11-05: skippable, with a warning, and
  /// reminded later): a tip on Settings, whose button opens it on the check, lit.
  Future<void> _wordsTip() async {
    final id = widget.vault.id;
    if (_wordsTipBusy || widget.tour != null || Prefs.read(wordsUncheckedPref(id)) != '1') return;
    bool ready() => mounted && !_locked && !_adding && !_selecting && (ModalRoute.of(context)?.isCurrent ?? false);
    Rect? settingsRect() {
      final box = _settingsKey.currentContext?.findRenderObject() as RenderBox?;
      return box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size;
    }
    if (!ready()) return;
    _wordsTipBusy = true;
    try {
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (!ready()) return;
      final target = settingsRect();
      if (target == null || !mounted) return;
      Prefs.write(wordsUncheckedPref(id), '0');
      final l = AppLocalizations.of(context);
      await showCoachTour(context, [
        TourTip(id: 'words-unchecked', target: () => settingsRect() ?? target, title: l.wordsUncheckedTipTitle,
            body: l.wordsUncheckedTipBody(settingsPath(l, SettingsSpot.keyCheck)),
            action: (l.wordsCheckNow, () {
              if (mounted && !_locked) _openSettings(focus: SettingsSpot.keyCheck);
            })),
      ]);
    } finally {
      _wordsTipBusy = false;
    }
  }

  bool _autofillTipBusy = false;

  /// Once, the first time a vault has a login while filling is off (owner 2026-12-24, as
  /// Bitwarden and Proton Pass ask): an invitation to turn on AutoFill, whose button asks
  /// the system in one tap where it can (Autofill.turnOn). Not right after a new vault's
  /// tour, not in a Top Secret vault (its Settings has no Fill passwords row), never again
  /// once answered; Settings, Fill passwords stays for later.
  Future<void> _autofillTip() async {
    if (_autofillTipBusy || widget.tour != null || TopSecretMode.on || !Autofill.supported) return;
    if (Prefs.read(Autofill.invitePref) == '1') return;
    bool ready() =>
        mounted &&
        !_locked &&
        !_adding &&
        !_selecting &&
        (ModalRoute.of(context)?.isCurrent ?? false) &&
        (_items ?? const <rust.ItemInfo>[]).any((i) => i.kind == ItemKind.login && i.deletedMs == null);
    if (!ready()) return;
    _autofillTipBusy = true;
    try {
      if (await TestLogin.isOpen()) return;
      if (await Autofill.enabled()) {
        Prefs.write(Autofill.invitePref, '1'); // on already: nothing to invite to
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (!ready() || !mounted) return;
      Prefs.write(Autofill.invitePref, '1');
      final l = AppLocalizations.of(context);
      await showCoachTour(context, [
        TourTip(id: 'autofill-invite', target: () => null, title: l.autofillTipTitle,
            body: l.autofillTipBody('${l.settings} → ${l.autofillTitle}'),
            later: l.biometricOfferNo,
            action: (l.biometricOfferYes, () => Autofill.turnOn())),
      ]);
    } finally {
      _autofillTipBusy = false;
    }
  }

  /// Holding the home tab locks (on by default, Settings): no lock button.
  bool _noLockButton() => holdHomeLocks();
  void _holdHome() {
    if (_recordingNow) return;
    _lock();
  }

  Widget _actionButton(BuildContext context) {
    final l = AppLocalizations.of(context);
    // Where + does one thing at once, it shows that thing (owner's testers 2026-10-24: in
    // Voice a plain + that starts the microphone was a surprise).
    final (icon, tip) = _recordingNow
        ? (Icons.stop_rounded, l.stopRecording)
        : switch (_adding ? null : _directAdd) {
            AddWhat.note => (Icons.book_rounded, l.newNote),
            AddWhat.voice => (Icons.mic_rounded, l.startRecording),
            AddWhat.file => (Icons.folder_rounded, l.addFiles),
            AddWhat.photos => (Icons.add_photo_alternate_rounded, l.addFromDevice),
            _ => (Icons.add, _adding ? l.close : l.addToVault),
          };
    return ActionButton(
        key: _actionKey,
        icon: icon,
        tooltip: tip,
        onTap: _mainAction,
        turns: _adding && icon == Icons.add ? .125 : 0,
        solid: actionSide() == ActionSide.center,
        size: actionSide() == ActionSide.center ? centrePlusSize : Ui.primary,
        // Red where it records: the stop while recording, the microphone in Voice.
        color: _recordingNow || (!_adding && _directAdd == AddWhat.voice) ? recordRed(context) : null);
  }

  /// Everything on show is selected (Select all then reads Deselect all).
  bool get _allShownSelected {
    final items = _items;
    if (items == null) return false;
    final ids = _shown(items).map((i) => i.id).toSet();
    return ids.isNotEmpty && _selected.containsAll(ids);
  }

  void _toggleSelectAll() {
    final items = _items;
    if (items == null) return;
    final ids = _shown(items).map((i) => i.id).toSet();
    setState(() => _allShownSelected ? _selected.removeAll(ids) : _selected.addAll(ids));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final selecting = _selecting;
    final bottom = MediaQuery.paddingOf(context).bottom;
    final page = Theme.of(context).scaffoldBackgroundColor;
    // The section on show is always one that is offered (it may have just emptied).
    final sections = _sections;
    // (Not while the items load: nothing is offered yet, and the section must stay.)
    if (_items != null && !sections.contains(_section)) _section = VaultSection.home;
    final empty = _empty;
    // The + inside the bar's middle (Settings → Middle); the bar's centre, left of which a
    // lock button may sit.
    final centreMode = actionSide() == ActionSide.center;
    final lockShown = !_noLockButton() && !nativeBarOn();
    // Left of the bar: a lock button, and the vault's badge (the overview tab).
    final leftOfBar = (lockShown ? Ui.bar + 4 : 0);
    final barW = MediaQuery.sizeOf(context).width - 20 - leftOfBar;
    final centreX = 10 + leftOfBar + barW * centrePlusShare(_bar);

    // Selecting: only the count on top; Done and Select all sit in the bar at the bottom
    // with the actions (owner 2026-10-25: every button within the thumb's reach).
    final header = selecting
        ? Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(18, 10, 18, 10),
            child: SizedBox(
              height: Ui.tap,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(_selected.isEmpty ? l.selectItems : l.selectedCount(_selected.length),
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w700)),
              ),
            ),
          )
        : _header(context);

    final banner = !_vault.hasPassword && !selecting
        ? Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 8),
            // Says what is at stake, not how it works (docs/ui.md, review 1).
            child: Material(
              color: c.warnBg,
              borderRadius: BorderRadius.circular(Ui.groupRadius),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(l.passwordNudgeTitle, style: TextStyle(color: c.warnInk, fontSize: CsType.footnote, fontWeight: FontWeight.w700)),
                    Text(l.passwordNudge, style: TextStyle(color: c.warnInk, fontSize: CsType.footnote)),
                    const SizedBox(height: 8),
                    FilledButton(
                      onPressed: _password,
                      style: FilledButton.styleFrom(visualDensity: VisualDensity.compact),
                      child: Text(l.backupPasswordTitle),
                    ),
                  ],
                ),
              ),
            ),
          )
        // The last automatic sync failed: said in words, with why and the way to fix it
        // (a review by two test users, 2026-12-11: a red cloud and a red dot said nothing
        // to someone who does not know them). Same place and colours as the other banners.
        : !selecting && AutoSync.failed.value && AutoSync.enabled
            ? Padding(
                key: const ValueKey('sync-failed-banner'),
                padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 8),
                child: Material(
                  color: c.warnBg,
                  borderRadius: BorderRadius.circular(Ui.groupRadius),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.syncFailedBanner, style: TextStyle(color: c.warnInk, fontSize: CsType.footnote, fontWeight: FontWeight.w700)),
                        Text(
                          switch (AutoSync.failWhy) { 'drive-full' => l.syncDriveFull, 'sign-in' => l.syncSignInAgain, _ => l.syncFailedBannerLine },
                          style: TextStyle(color: c.warnInk, fontSize: CsType.footnote),
                        ),
                        const SizedBox(height: 8),
                        FilledButton(
                          key: const ValueKey('sync-failed-open'),
                          onPressed: _openSync,
                          style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 40)),
                          child: Text(l.syncFailedOpen),
                        ),
                      ],
                    ),
                  ),
                ),
              )
        : !selecting && _backupNudge
            ? Padding(
                key: const ValueKey('backup-nudge'),
                padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 8),
                // Same place and colours as the password banner: one banner at a time.
                child: Material(
                  color: c.warnBg,
                  borderRadius: BorderRadius.circular(Ui.groupRadius),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(14, 10, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                            int.tryParse(Prefs.read(_lastBackupKey) ?? '') == null ? l.backupNudgeTitle : _lastBackupText(l),
                            style: TextStyle(color: c.warnInk, fontSize: CsType.footnote, fontWeight: FontWeight.w700)),
                        Text(l.backupNudge, style: TextStyle(color: c.warnInk, fontSize: CsType.footnote)),
                        const SizedBox(height: 8),
                        Row(children: [
                          FilledButton(
                            key: const ValueKey('backup-nudge-now'),
                            onPressed: _backup,
                            // The theme's buttons fill the width; two side by side here.
                            style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 40)),
                            child: Text(l.backupNow),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            key: const ValueKey('backup-nudge-later'),
                            onPressed: _backupNudgeLater,
                            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, minimumSize: const Size(0, 40), foregroundColor: c.warnInk),
                            child: Text(l.backupNudgeLater),
                          ),
                        ]),
                      ],
                    ),
                  ),
                ),
              )
            : null;

    final inTag = _tagId != null;
    _wide = isWide(context);
    if (_wide) return _wideLayout(context, header, banner, sections, empty);
    return MenuPointer(child: PopScope(
      canPop: !selecting && !inTag && !_recordingNow && !_adding,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_adding) {
          _closeAdd();
        } else if (selecting) {
          setState(_endSelect);
        } else if (inTag) {
          setState(() => _tagId = null);
        }
      },
      // Inside a group the header's Back has no route to pop: a swipe from the left edge
      // does the same (docs/ui.md). The bottom of the edge stays free for the add column.
      child: EdgeSwipeBack(
      enabled: inTag && !selecting && !_adding && !_recordingNow,
      bottomGap: 220,
      onBack: () => setState(() => _tagId = null),
      child: Scaffold(
        // While selecting, the bar gives way to what can be done with the selection
        // (a real bottom bar, so messages float above it).
        bottomNavigationBar: selecting
            ? _SelectionBar(
                enabled: _selected.isNotEmpty,
                onDone: () => setState(_endSelect),
                allSelected: _allShownSelected,
                onSelectAll: _toggleSelectAll,
                onSend: _selectedSecure ? null : _sendSelected,
                onSave: _selectedMedia ? _saveSelected : null,
                onTag: _tagSelected,
                onRename: _renamable == null ? null : _renameSelected,
                onDelete: _deleteSelected)
            : null,
        body: Stack(
          children: [
            // Top Secret Mode: a faint red wash from the top of the page, enough to tell
            // which mode this vault is in without getting in the way (owner 2026-10-31: in
            // place of the shield on the Settings button).
            if (TopSecretMode.on) const Positioned.fill(child: IgnorePointer(child: TopSecretWash())),
            SafeArea(
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  // The home tab lists the groups itself.
                  if (groupsShown && !_recordingNow && !empty && (_section != VaultSection.home || _tagId != null)) _tagChips(context),
                  ?banner,
                  Expanded(
                    child: MediaQuery.removePadding(
                      context: context,
                      removeBottom: true,
                      // A short fade when the section or the open group changes.
                      child: DragSelectArea(
                        key: _contentKey,
                        drag: _drag,
                        child: AnimatedSwitcher(
                          duration: const Duration(milliseconds: 150),
                          child: KeyedSubtree(key: ValueKey('${_section.name}/$_tagId'), child: _content(context)),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (!selecting) ...[
              // The content fades out under the floating bar.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: bottom + 96,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [page.withValues(alpha: 0), page.withValues(alpha: .85)],
                      ),
                    ),
                  ),
                ),
              ),
              // iOS 26: the system's own bar (Liquid Glass), centred on the same line.
              if (nativeBarOn())
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: bottom + Ui.edge - 4 - NativeVaultBar.marginBottom,
                  child: NativeVaultBar(
                    key: _barKey,
                    section: _section,
                    sections: _bar,
                    onSection: _pickSection,
                    onLock: _lock,
                    showLock: !_noLockButton(),
                    onHoldHome: _noLockButton() ? _holdHome : null,
                  ),
                )
              else
              Positioned(
                // No wider than [barMaxWidth], centred under the + (iPhone Duo's inner
                // display: across its whole width the tabs drifted apart).
                left: math.max(10, (MediaQuery.sizeOf(context).width - barMaxWidth) / 2),
                right: math.max(10, (MediaQuery.sizeOf(context).width - barMaxWidth) / 2),
                bottom: bottom + Ui.edge,
                child: VaultBar(
                  key: _barKey,
                  tabsKey: _tabsKey,
                  section: _section,
                  sections: _bar,
                  home: VaultBadge(icon: _vault.icon, color: _vault.color, size: 28),
                  centre: centreMode ? const SizedBox(width: centrePlusSize, height: centrePlusSize) : null,
                  onSection: _pickSection,
                  // Just the lock, big: no vault icon, which would hint that the phone
                  // holds other vaults (owner 2026-10-21, after user testing).
                  // Holding the home tab locks: no lock button, the sections run the
                  // full width (owner 2026-10-22).
                  onHoldHome: _noLockButton() ? _holdHome : null,
                  lock: _noLockButton()
                      ? null
                      : KeyedSubtree(
                          key: _lockKey,
                          child: GlassButton(
                            key: const ValueKey('lock-button'),
                            tooltip: l.lockVault,
                            size: Ui.bar,
                            icon: null,
                            onTap: _lock,
                            child: LockGlyph(size: 26, color: Theme.of(context).colorScheme.onSurface),
                          ),
                        ),
                ),
              ),
              if (_addShown)
                Positioned.fill(
                  child: actionSide() == ActionSide.center
                      // In the middle: the ways side by side just above the + (owner
                      // 2026-10-24: the fan put them too far apart).
                      ? AddRow(
                          open: _adding,
                          onGone: _addGone,
                          ways: _addWays(),
                          bottom: bottom + actionLift() + Ui.primary + 10,
                          centreX: centreX,
                          hovered: _hover,
                          onPick: _pickAdd,
                          onClose: _closeAdd,
                        )
                      // On an edge: the card alone just above + (owner 2026-10-27: a column
                      // beside the card looked broken); its lines are the quick buttons.
                      : AddCardOverlay(
                          open: _adding,
                          onGone: _addGone,
                          ways: _allWays(),
                          bottom: bottom + actionLift() + Ui.primary + 10,
                          hovered: _hover,
                          way: _addWay,
                          onBack: _addBack,
                          onPick: _pickAdd,
                          onClose: _closeAdd,
                        ),
                ),
              // In the middle, above the quick buttons: every way with a line on what it
              // does (owner 2026-10-27).
              if (_addShown && actionSide() == ActionSide.center)
                Positioned(
                  left: 16,
                  right: 16,
                  top: MediaQuery.paddingOf(context).top + 12,
                  bottom: bottom + actionLift() + Ui.primary + 10 + Ui.bar + 40,
                  child: AddCard(
                    open: _adding,
                    ways: _allWays(),
                    way: _addWay,
                    onBack: _addBack,
                    onPick: _pickAdd,
                  ),
                ),
              // Above the lock (left thumb), on the right, or in the middle above the bar
              // (Settings). An empty vault has it too, under its add tiles (owner 2026-11-22).
              Positioned(
                // Keyed: the column appearing above must not rebuild the button mid-slide
                // (it would drop the finger's gesture). In the middle it floats exactly over
                // the gap the bar leaves for it, so it stays one widget throughout.
                key: const ValueKey('action-slot'),
                left: centreMode ? centreX - centrePlusSize / 2 : actionLeft(context),
                bottom: bottom + actionLift(),
                // Tap: open or close the column. Finger down and slide up: pick on release.
                // Only a tap, or a finger sliding UP from +, opens the ways: a sideways
                // swipe over the button belongs to the page (owner 2026-10-24: swiping the
                // library from the edge kept opening the column).
                child: GestureDetector(
                  onVerticalDragStart: _recordingNow || _directAdd != null
                      ? null
                      : (_) {
                          if (!_adding) {
                            HapticFeedback.mediumImpact();
                            setState(() {
                              _adding = true;
                              _openAdd();
                            });
                          }
                        },
                  onVerticalDragUpdate: _recordingNow ? null : (d) => _hoverAt(d.globalPosition),
                  onVerticalDragEnd: _recordingNow
                      ? null
                      : (_) {
                          final h = _hover;
                          if (h != null) _pickAdd(h);
                        },
                  // Taken away by the system: nothing stays lit as if under the finger.
                  onVerticalDragCancel: _recordingNow ? null : () => setState(() => _hover = null),
                  child: _actionButton(context),
                ),
              ),
            ],
            _revealOverlay(),
          ],
        ),
      ),
      ),
    ));
  }
}

/// A tag in the chip row: its name and how much of this section carries it.
class _TagChip extends StatelessWidget {
  const _TagChip({required this.tag, required this.count, required this.open, required this.onTap, this.onLongPress});
  final rust.ItemInfo tag;
  final int count;
  final bool open;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    // The open group stands out: filled (ink in light mode, a soft grey in dark mode,
    // never a white slab), a check before its name and × to leave it.
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = Theme.of(context).colorScheme.onSurface;
    final page = Theme.of(context).scaffoldBackgroundColor;
    final fill = dark ? Color.alphaBlend(Colors.white.withValues(alpha: .3), page) : ink;
    final onFill = dark ? Colors.white : page;
    final primary = open ? onFill : Theme.of(context).colorScheme.primary;
    return Semantics(
      button: true,
      selected: open,
      label: '${tag.name}, $count',
      child: Material(
        color: open ? fill : Theme.of(context).cardColor,
        borderRadius: BorderRadius.circular(13),
        elevation: open ? 0 : .5,
        shadowColor: Colors.black26,
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 11),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(open ? Icons.check_rounded : Icons.sell_rounded, size: 17, color: open ? primary : c.muted),
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 160),
                  child: Text(tag.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.w600, fontSize: CsType.footnote, color: open ? primary : null)),
                ),
                if (count > 0) ...[
                  const SizedBox(width: 6),
                  Text('$count', style: TextStyle(color: open ? onFill.withValues(alpha: .75) : c.muted, fontSize: CsType.footnote)),
                ],
                if (open) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.close_rounded, size: 16, color: onFill.withValues(alpha: .85)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Tags for the selection: a switch per tag (on, off, or "some" when only part of the
/// selection carries it), and "New group". Returns the switches that changed.
class _TagSheet extends StatefulWidget {
  const _TagSheet({
    required this.tags,
    required this.carried,
    required this.total,
    required this.onNewTag,
  });
  final List<rust.ItemInfo> tags;
  final int Function(String tagId) carried;
  final int total;
  final Future<rust.ItemInfo?> Function() onNewTag;

  @override
  State<_TagSheet> createState() => _TagSheetState();
}

class _TagSheetState extends State<_TagSheet> {
  late final List<rust.ItemInfo> _tags = [...widget.tags];
  final Map<String, bool> _changed = {};

  bool? _state(String tagId) {
    final set = _changed[tagId];
    if (set != null) return set;
    final n = widget.carried(tagId);
    return n == 0 ? false : (n == widget.total ? true : null);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    // A page now (its title in the app bar): the list, and Done at the bottom.
    return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                children: [
                  for (final t in _tags)
                    CheckboxListTile(
                      tristate: true,
                      value: _state(t.id),
                      title: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                      secondary: const Icon(Icons.sell_rounded),
                      // From "some", a tap puts it on all of them.
                      onChanged: (_) => setState(() => _changed[t.id] = _state(t.id) != true),
                    ),
                  ListTile(
                    key: const ValueKey('sheet-new-tag'),
                    leading: const Icon(Icons.add),
                    title: Text(l.newTag),
                    onTap: () async {
                      final t = await widget.onNewTag();
                      if (t == null || !mounted) return;
                      setState(() {
                        _tags.add(t);
                        _changed[t.id] = true;
                      });
                    },
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 16, 12),
              child: FilledButton(
                key: const ValueKey('sheet-done'),
                onPressed: () => Navigator.pop(context, _changed),
                child: Text(l.done),
              ),
            ),
          ],
        );
  }
}

/// While items are selected the dock gives way to what can be done with them.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.onDone,
    required this.onSelectAll,
    required this.allSelected,
    this.onSend,
    this.onSave,
    required this.onTag,
    required this.onDelete,
    this.onRename,
    this.enabled = true,
  });
  /// Leaves Select mode; first, on the left, where the back arrow would be.
  final VoidCallback onDone;
  final VoidCallback onSelectAll;
  /// Everything shown is selected: the button reads Deselect all.
  final bool allSelected;
  /// Nothing chosen yet (Select mode just opened): the actions wait, dimmed.
  final bool enabled;
  /// None while a secure item is among the chosen: those never leave the app.
  final VoidCallback? onSend;
  /// Only when every chosen item is a photo or video, on a phone: into its photo library.
  final VoidCallback? onSave;
  final VoidCallback onTag;
  /// Only with one item selected that has a name of its own.
  final VoidCallback? onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return SelectionBar(
      onDone: onDone,
      onSelectAll: onSelectAll,
      allSelected: allSelected,
      enabled: enabled,
      actions: [
        if (onSend case final send?) SelectionAction(Icons.ios_share, l.sendOut, send),
        if (onSave case final save?) SelectionAction(Icons.download_rounded, l.saveToPhotos, save, key: const ValueKey('select-save-photos')),
        if (groupsShown) SelectionAction(Icons.sell_rounded, l.tagAction, onTag, key: const ValueKey('select-group')),
        if (onRename case final rename?) SelectionAction(Icons.edit_rounded, l.rename, rename),
        SelectionAction(Icons.delete_rounded, l.delete, onDelete, color: recordRed(context), key: const ValueKey('select-delete')),
      ],
    );
  }
}

/// When a note was made, short: the time today, the weekday this week, else the date.
String _shortWhen(BuildContext context, DateTime d) {
  final ml = MaterialLocalizations.of(context);
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  if (days <= 0) return ml.formatTimeOfDay(TimeOfDay.fromDateTime(d), alwaysUse24HourFormat: true);
  if (days < 7) return DateFormat.EEEE(Localizations.localeOf(context).toLanguageTag()).format(d);
  return ml.formatShortDate(d);
}

/// A note: title, then the date and the first words on one line.
class _NoteRow extends StatelessWidget {
  const _NoteRow({
    required this.item,
    required this.preview,
    required this.selected,
    required this.selecting,
    required this.onTap,
  });
  final rust.ItemInfo item;
  /// null: the text stays hidden (Settings → Display).
  final Future<String>? preview;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final when = _shortWhen(context, dateOf(item.createdMs));
    return SelectableRow(
      selected: selected,
      selecting: selecting,
      onTap: onTap,
      // The long press is the [DragSelectItem]'s around it (menu, or drag to select).
      onLongPress: null,
      padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 12, 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          item.name.isEmpty ? l.untitledNote : item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w400),
                        ),
                      ),
                      if (item.isFavorite) ...[const SizedBox(width: 5), const FavoriteStar()],
                    ],
                  ),
                  const SizedBox(height: 3),
                  // One line, as in iPhone Notes: when, then the first words. Every row
                  // the same height, with no gap under a short note.
                  FutureBuilder<String>(
                    future: preview,
                    builder: (context, snap) => Text.rich(
                      TextSpan(children: [
                        TextSpan(
                          text: when,
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .75)),
                        ),
                        if ((snap.data ?? '').isNotEmpty) TextSpan(text: '   ${snap.data}'),
                      ]),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.muted, fontSize: CsType.footnote),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
    );
  }
}

/// A file: its kind, name, size and date.
class _FileRow extends StatelessWidget {
  const _FileRow({
    required this.item,
    this.thumbnail,
    required this.selected,
    required this.selecting,
    required this.onTap,
  });
  final rust.ItemInfo item;
  /// A photo's or video's preview, when one shows up among files.
  final Future<Uint8List>? thumbnail;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    final when = MaterialLocalizations.of(context).formatShortDate(dateOf(item.createdMs));
    return SelectableRow(
      selected: selected,
      selecting: selecting,
      onTap: onTap,
      // The long press is the [DragSelectItem]'s around it (menu, or drag to select).
      onLongPress: null,
        child: Row(
          children: [
            Container(
              width: 42,
              height: 48,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: c.soft, borderRadius: BorderRadius.circular(8)),
              child: thumbnail != null
                  ? FutureBuilder<Uint8List>(
                      future: thumbnail,
                      builder: (context, snap) => snap.hasData && snap.data!.isNotEmpty
                          ? PrivateThumb(snap.data!)
                          : const SizedBox.expand(),
                    )
                  : item.kind == ItemKind.note
                      ? Center(child: Icon(fileIcon(item), color: Theme.of(context).colorScheme.primary))
                      // Each kind of file its icon and colour (owner 2026-10-31).
                      : FileKindBadge(name: item.name, mime: item.mime),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(child: FileNameText(item.name, style: const TextStyle(fontSize: CsType.body))),
                      if (item.isFavorite) ...[const SizedBox(width: 5), const FavoriteStar()],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(ItemKind.isKnown(item.kind) ? '${fileSize(item.sizeBytes)} · $when' : AppLocalizations.of(context).needsNewerVersion,
                      key: ItemKind.isKnown(item.kind) ? null : const ValueKey('needs-newer'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.muted, fontSize: CsType.footnote)),
                ],
              ),
            ),
          ],
        ),
    );
  }
}

/// A file as a tile in the grid view (⇅ → Grid): its type, then its name.
class _FileTile extends StatelessWidget {
  const _FileTile({
    required this.item,
    required this.selected,
    required this.selecting,
    required this.onTap,
  });
  final rust.ItemInfo item;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return InkWell(
      onTap: onTap,
      // The long press is the [DragSelectItem]'s around it (menu, or drag to select).
      onLongPress: null,
      borderRadius: BorderRadius.circular(Ui.groupRadius),
      child: Container(
        decoration: BoxDecoration(
          color: selected ? primary.withValues(alpha: .12) : Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(Ui.groupRadius),
        ),
        padding: const EdgeInsetsDirectional.fromSTEB(10, 12, 10, 10),
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, box) =>
                        FileKindBadge(name: item.name, mime: item.mime, width: box.maxWidth, height: box.maxHeight, big: true),
                  ),
                ),
                const SizedBox(height: 8),
                // The extension is on the mark above (owner 2026-10-31).
                Text(ItemKind.isKnown(item.kind) ? nameWithoutExtension(item.name) : l.needsNewerVersion,
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: CsType.footnote, height: 1.25)),
                const SizedBox(height: 2),
                Text(fileSize(item.sizeBytes), style: TextStyle(color: c.muted, fontSize: CsType.caption1)),
              ],
            ),
            if (item.isFavorite) const PositionedDirectional(start: 4, top: 4, child: FavoriteStar(size: 16)),
            if (selecting) PositionedDirectional(end: 2, top: 2, child: SelectCircle(selected: selected)),
          ],
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 8),
        child: Text(text, style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w700)),
      );
}

/// What a mode looks like before it holds anything, and how to add the first one.
class _Empty extends StatelessWidget {
  const _Empty({required this.icon, required this.title, required this.body, this.action});
  final IconData icon;
  final String title;
  final String body;
  /// A button under the words (the empty Passwords: New password).
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 48, color: c.muted),
              const SizedBox(height: 14),
              Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              Text(body, textAlign: TextAlign.center, style: TextStyle(color: c.muted, height: 1.5)),
              if (action != null) ...[const SizedBox(height: 18), action!],
            ],
          ),
        ),
      ),
    );
  }
}

/// A square in the library: no corner radius, 1 px apart, like Photos. Videos show
/// their length; selected ones a tick.
class _MediaTile extends StatelessWidget {
  const _MediaTile({
    required this.item,
    required this.thumbnail,
    this.ready,
    required this.selected,
    required this.selecting,
    required this.onTap,
  });

  final rust.ItemInfo item;
  final Future<Uint8List> thumbnail;
  /// [thumbnail]'s bytes when already read.
  final Uint8List? ready;
  final bool selected;
  final bool selecting;
  final VoidCallback onTap;

  static String _length(int ms) {
    final s = (ms / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    final duration = item.durationMs;
    // Named for a screen reader: a tile is a picture with no text of its own.
    return Semantics(
      label: item.name,
      button: true,
      image: true,
      selected: selecting ? selected : null,
      child: GestureDetector(
      onTap: onTap,
      // The long press is the [DragSelectItem]'s around it (menu, or drag to select).
      onLongPress: null,
      child: ColoredBox(
        color: c.soft,
        child: Stack(
          fit: StackFit.expand,
          children: [
            FutureBuilder<Uint8List>(
              future: thumbnail,
              initialData: ready,
              builder: (context, snap) {
                final bytes = snap.data;
                if (bytes == null || bytes.isEmpty) {
                  return item.kind == ItemKind.video
                      ? const ColoredBox(color: Color(0xFF2A3133))
                      : const SizedBox.expand();
                }
                return PrivateThumb(bytes);
              },
            ),
            if (item.kind == ItemKind.video)
              PositionedDirectional(
                end: 5,
                bottom: 4,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.play_arrow_rounded, color: Colors.white, size: 15, shadows: [Shadow(blurRadius: 4)]),
                    if (duration != null)
                      Text(
                        _length(duration.toInt()),
                        style: const TextStyle(
                            color: Colors.white, fontSize: CsType.caption1, fontWeight: FontWeight.w600, shadows: [Shadow(blurRadius: 4)]),
                      ),
                  ],
                ),
              ),
            if (item.isFavorite) const PositionedDirectional(start: 5, bottom: 4, child: FavoriteStar(size: 17, onPhoto: true)),
            if (selecting)
              PositionedDirectional(
                end: 5,
                top: 5,
                child: Icon(
                  selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded,
                  color: Colors.white,
                  size: 22,
                  shadows: const [Shadow(blurRadius: 4)],
                ),
              ),
            if (selected) const ColoredBox(color: Color(0x33FFFFFF)),
          ],
        ),
      ),
      ),
    );
  }
}

/// "Encrypting 3 of 12", a bar and Cancel (docs/ui.md, review 12).
class _ImportSheet extends StatefulWidget {
  const _ImportSheet({required this.total, required this.done, required this.onCancel});
  final int total;
  final ValueNotifier<int> done;
  final VoidCallback onCancel;

  @override
  State<_ImportSheet> createState() => _ImportSheetState();
}

class _ImportSheetState extends State<_ImportSheet> {
  bool _cancelling = false;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PopScope(
      canPop: false,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(22, 10, 22, 18),
          child: ValueListenableBuilder<int>(
            valueListenable: widget.done,
            builder: (context, done, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(l.encryptingCount(done + (done < widget.total ? 1 : 0), widget.total),
                    style: const TextStyle(fontSize: CsType.body, fontWeight: FontWeight.w700)),
                const SizedBox(height: 12),
                LinearProgressIndicator(value: widget.total == 0 ? null : done / widget.total, minHeight: 6,
                    borderRadius: BorderRadius.circular(3)),
                const SizedBox(height: 12),
                Text(l.importNote, style: TextStyle(color: CsColors.of(context).muted, fontSize: CsType.footnote)),
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _cancelling
                      ? null
                      : () {
                          setState(() => _cancelling = true);
                          widget.onCancel();
                        },
                  child: Text(l.cancel),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// An empty vault: its badge, a line on what happens to what is added, and the ways to
/// add as big tiles (docs/ui.md, design language).
class _Welcome extends StatelessWidget {
  const _Welcome({required this.vault, required this.bottomPad, required this.tiles});
  final rust.VaultInfo vault;
  final double bottomPad;
  final Widget tiles;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return ListView(
      padding: EdgeInsetsDirectional.fromSTEB(16, 24, 16, math.max(24, bottomPad)),
      children: [
        Center(child: VaultBadge(icon: vault.icon, color: vault.color, size: 84)),
        const SizedBox(height: 18),
        Text(l.emptyVaultTitle, textAlign: TextAlign.center,
            style: const TextStyle(fontSize: CsType.title2, fontWeight: FontWeight.w800, letterSpacing: -.3)),
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Text(l.emptyVaultBody, textAlign: TextAlign.center, style: TextStyle(fontSize: CsType.subhead, color: c.muted, height: 1.35)),
        ),
        const SizedBox(height: 28),
        tiles,
      ],
    );
  }
}

/// After an import: remove the originals from the phone? (owner 2026-10-21: always ask).
class DeleteOriginalsSheet extends StatelessWidget {
  const DeleteOriginalsSheet({super.key, required this.count, required this.photos, this.onlyCopy = false});
  final int count;
  final bool photos;
  /// The vault is nowhere else yet (no sync, no backup file): one more sentence says the
  /// vault will then hold the only copy.
  final bool onlyCopy;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(22, 18, 22, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(photos ? Icons.photo_library_rounded : Icons.folder_rounded, size: 36, color: c.muted),
            const SizedBox(height: 10),
            Text(l.originalsTitle, textAlign: TextAlign.center,
                style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w800, letterSpacing: -.2)),
            const SizedBox(height: 8),
            Text(photos ? l.originalsBodyPhotos(count) : l.originalsBodyFiles(count),
                textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.45)),
            if (onlyCopy) ...[
              const SizedBox(height: 8),
              Text(l.originalsOnlyCopy,
                  key: const ValueKey('originals-only-copy'),
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: CsType.subhead, fontWeight: FontWeight.w600, height: 1.45)),
            ],
            const SizedBox(height: 18),
            FilledButton(
              key: const ValueKey('originals-delete'),
              style: FilledButton.styleFrom(backgroundColor: recordRed(context), foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.originalsDelete),
            ),
            const SizedBox(height: 10),
            // As big as Delete (2026-11-07 review: a small "Keep" under a big red button
            // scared people who only meant to keep their photos).
            FilledButton(
              key: const ValueKey('originals-keep'),
              style: FilledButton.styleFrom(backgroundColor: c.soft, foregroundColor: Theme.of(context).colorScheme.onSurface),
              onPressed: () => Navigator.pop(context, false),
              child: Text(l.originalsKeep),
            ),
          ],
        ),
      ),
    );
  }
}

/// How a section is ordered (the ⇅ menu). Saved per section.
enum ItemSort { newest, oldest, name, size, smallest, edited }

