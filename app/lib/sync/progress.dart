import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../error_log.dart';
import 'add_code.dart';
import '../l10n/app_localizations.dart';
import '../lock_resume.dart';
import '../platform.dart';
import '../screens/file_view.dart' show fileSize;
import '../src/rust/api/sync.dart' as sync;
import '../theme.dart';
import '../widgets/confirm_delete.dart';
import '../widgets/toast.dart';
import 'awake.dart';
import 'auto_sync.dart';
import 'status.dart';
import '../widgets/drive_logo.dart';

/// The live part of a session: [waiting] until the other device proves it holds this
/// vault, then the number to compare while it syncs, then the result. Leaving before
/// the end cancels. The vault locking in the app does not stop a run under way: it goes
/// on behind the lock screen, which shows how far it is (lib/sync/status.dart). A Google
/// Drive run stopped while the app was away (phone locked) continues by itself when the
/// person comes back, and one stopped by leaving the app continues once the vault opens
/// again; a session with another device cannot wait, and says so.
/// Who is on the other end, to draw and name it.
enum SyncPlace { drive, device }

class SyncProgress extends StatefulWidget {
  const SyncProgress({
    super.key,
    required this.events,
    required this.onSynced,
    this.waiting,
    this.retry,
    this.place = SyncPlace.device,
    this.restoring = false,
  });
  final Stream<sync.SyncEvent> events;
  final SyncPlace place;

  /// For the mockup renders: a steady speed (bytes and items a second).
  static (double, double)? debugRate;
  /// After an interruption: a fresh run (Google Drive), shown by "Continue".
  final Stream<sync.SyncEvent> Function()? retry;
  /// The vault changed: the screens behind reload.
  final VoidCallback onSynced;
  final Widget? waiting;
  /// This device restores with the 24 words: the other one must allow it first.
  final bool restoring;

  @override
  State<SyncProgress> createState() => _SyncProgressState();
}

class _SyncProgressState extends State<SyncProgress>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin, VaultLockAware {
  StreamSubscription<sync.SyncEvent>? _sub;
  sync.SyncEvent? _last;
  int? _check;
  /// A device with another vault tried while this one waits (it keeps waiting).
  bool _rejected = false;
  /// A device has just connected and is proving the vault (host only).
  bool _knock = false;
  /// The person answered "Allow this new device?" or "Sync with …?": the buttons stop
  /// (after Sync, the card waits for the other device).
  bool _answered = false;
  /// The other device's name (after it proved the vault), for the cards.
  String _name = '';
  /// Devices with this vault seen while looking: names (empty until known) and ids.
  List<String> _peers = const [];
  List<String> _peerIds = const [];
  /// The person picked one of several: it is connecting.
  bool _picked = false;
  /// Seconds left before "Sync with …?" or "Let … restore?" answers itself (owner
  /// 2026-10-26: the number shows, the sync starts on its own, Cancel stops it). Safety
  /// is in the handshake, not in the tap: only a device with the 24 words gets the lock,
  /// and only one that proves the Master Key gets an item (ADR 0003).
  static const autoSeconds = 5;
  int _left = 0;
  Timer? _auto;
  /// Came by an invite: the vault password, typed here and checked by the other device.
  final _password = TextEditingController();
  /// Sent: waiting for the other device to check it.
  bool _passwordSent = false;

  static const _running = {
    sync.SyncStep.askRestore,
    sync.SyncStep.invited,
    sync.SyncStep.askPassword,
    sync.SyncStep.confirm,
    sync.SyncStep.connected,
    sync.SyncStep.checking,
    sync.SyncStep.preparing,
    sync.SyncStep.repairing,
    sync.SyncStep.tidying,
    sync.SyncStep.receiving,
    sync.SyncStep.sending,
    sync.SyncStep.removing,
    sync.SyncStep.driveListing,
    sync.SyncStep.driveFolders,
    sync.SyncStep.driveMoving,
  };

  /// Getting Google Drive ready before the sync: reading it, making folders, moving the
  /// files of an earlier layout into them.
  static const _driveSetup = {
    sync.SyncStep.driveListing,
    sync.SyncStep.driveFolders,
    sync.SyncStep.driveMoving,
  };

  bool get _over => _last != null && !_running.contains(_last!.kind);

  /// Ends that are not errors: no error code under them.
  static const _notErrors = {
    // A mistyped password or word on the other device is the person's slip, not a fault
    // to report: no code (a review by two test users, 2026-12-11: "peerWrongPassword"
    // read as a programmer's word).
    sync.SyncStep.peerWrongPassword,
    sync.SyncStep.peerWrongWords,
    sync.SyncStep.done,
    sync.SyncStep.cancelled,
    sync.SyncStep.peerCancelled,
    sync.SyncStep.expired,
    sync.SyncStep.locked,
    sync.SyncStep.restoredRestart,
    // Waiting on a code (shown on one device, typed on the other): nothing went wrong
    // (owner 2026-11-02: "error code: askCode" with Copy details under the field).
    sync.SyncStep.addCode,
    sync.SyncStep.askCode,
    // A wrong code or password, two devices waiting: the person's doing, said in words.
    sync.SyncStep.addWrongCode,
    sync.SyncStep.addWrongPassword,
    sync.SyncStep.addSeveral,
    sync.SyncStep.alreadyHere,
  };

  bool get _canContinue => _over && _last?.kind == sync.SyncStep.interrupted && widget.retry != null;

  /// Moving items (or about to, the person having said Sync): what goes on behind the
  /// lock screen when the vault locks.
  static const _moving = {
    sync.SyncStep.connected,
    sync.SyncStep.checking,
    sync.SyncStep.preparing,
    sync.SyncStep.repairing,
    sync.SyncStep.tidying,
    sync.SyncStep.receiving,
    sync.SyncStep.sending,
    sync.SyncStep.removing,
    sync.SyncStep.driveListing,
    sync.SyncStep.driveFolders,
    sync.SyncStep.driveMoving,
  };

  /// The run keeps going when the vault locks in the app: all of a Google Drive run; a
  /// session with another device once it moves items, not while it still waits for the
  /// other device or for an answer only this screen can give.
  bool get _keepsGoing {
    if (widget.restoring || _over) return false;
    if (widget.place == SyncPlace.drive) return true;
    final k = _last?.kind;
    if (k == null) return false;
    return _moving.contains(k) || (_answered && (k == sync.SyncStep.confirm || k == sync.SyncStep.askRestore));
  }

  bool _started = false;
  /// The run was stopped by the vault locking as the app was left (or by leaving it
  /// while it went on behind the lock), or was cut behind the lock: it continues once
  /// the same vault opens again.
  bool _stoppedByLock = false;
  /// The app left the screen (phone locked, another app) since the last automatic
  /// Continue; iOS stops a sync soon after.
  bool _wasAway = false;
  /// When the app last came back to the screen.
  DateTime? _backAt;
  DateTime? _notifiedAt;
  sync.SyncStep? _notifiedKind;
  /// The dots running between the two ends.
  late final AnimationController _flow = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400))..repeat();
  /// Recent (time, bytes, items) of the step under way, for the speed.
  final _samples = <(DateTime, int, int)>[];

  @override
  void initState() {
    super.initState();
    AutoSync.hold();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Here rather than initState: the notification text needs the language.
    if (_started) return;
    _started = true;
    _listen(widget.events);
  }

  void _listen(Stream<sync.SyncEvent> events) {
    Awake.set(true);
    _notify(null);
    _sub?.cancel();
    _sub = events.listen((e) {
      if (!mounted) return;
      if (e.kind == sync.SyncStep.found) {
        setState(() {
          _peers = e.peers;
          _peerIds = e.peerIds;
          if (_peers.length < 2) _picked = false;
        });
        return;
      }
      if (e.kind == sync.SyncStep.rejected || e.kind == sync.SyncStep.knock) {
        setState(() {
          _knock = e.kind == sync.SyncStep.knock;
          if (!_knock) _rejected = true;
        });
        return;
      }
      setState(() {
        if (_last?.kind != e.kind) _samples.clear();
        final asks = (e.kind == sync.SyncStep.askRestore || e.kind == sync.SyncStep.confirm) && _last?.kind != e.kind;
        if (e.kind != sync.SyncStep.askRestore && e.kind != sync.SyncStep.confirm) _stopCountDown();
        _last = e;
        if (e.kind == sync.SyncStep.askPassword) _passwordSent = false;
        if (e.kind == sync.SyncStep.connected || e.kind == sync.SyncStep.invited || e.kind == sync.SyncStep.askRestore || e.kind == sync.SyncStep.confirm) {
          _check = e.check;
          _name = e.name;
        }
        if (asks) {
          _answered = false;
          _countDown();
        }
        _samples.add((DateTime.now(), e.bytes.toInt(), e.done));
        // A few seconds back is enough for a steady figure.
        final from = DateTime.now().subtract(const Duration(seconds: 4));
        while (_samples.length > 2 && _samples.first.$1.isBefore(from)) {
          _samples.removeAt(0);
        }
      });
      if (_over) {
        Awake.set(false);
      } else {
        _notify(e);
      }
      _publish();
      if (e.kind == sync.SyncStep.done) widget.onSynced();
      if (e.kind == sync.SyncStep.interrupted) _interrupted();
    }, onError: (Object _) {
      // The stream itself broke (the app was suspended mid-way): the same as an
      // interruption, which the engine's journal makes safe to continue.
      if (!mounted) return;
      setState(() => _last = _step(sync.SyncStep.interrupted));
      Awake.set(false);
      _publish();
      _interrupted();
    });
  }

  /// Cut behind the lock: it continues once the vault opens again; else as on return.
  void _interrupted() {
    if (vaultLock.locked && widget.retry != null) {
      _stoppedByLock = true;
      return;
    }
    _autoContinue();
  }

  /// What the lock screen shows of this run: how far it is while it runs, and "Up to
  /// date" when it finished behind the lock; nothing otherwise.
  void _publish() {
    final e = _last;
    if (e == null || widget.restoring) return;
    final show = !_over || (e.kind == sync.SyncStep.done && vaultLock.locked);
    syncStatus.value = show
        ? SyncStatus(
            drive: widget.place == SyncPlace.drive,
            kind: e.kind,
            done: e.done,
            total: e.total,
            bytes: e.bytes.toInt(),
            bytesTotal: e.bytesTotal.toInt(),
          )
        : null;
  }

  static sync.SyncEvent _step(sync.SyncStep kind) => sync.SyncEvent(kind: kind, check: 0, name: '', peers: const [], peerIds: const [], received: 0, sent: 0, removed: 0, copies: 0, done: 0, total: 0, bytes: BigInt.zero, bytesTotal: BigInt.zero, moved: 0, repaired: 0, unrepaired: 0, code: '');

  /// The page stays under the lock. Locked in the app (idle, Hold Home…) with items
  /// moving: the run keeps going behind the lock screen, the screen stays on, and the
  /// vault, out of the app's reach, stays with the run until it ends (docs/security.md).
  /// Locked by leaving the app, or still waiting for the other device: stopped, as the
  /// system would suspend it anyway.
  @override
  void vaultLocking() {
    if (_over) return;
    final state = WidgetsBinding.instance.lifecycleState;
    final leaving = state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    if (_keepsGoing && !leaving) return _publish();
    _stopForLock();
  }

  /// Stop the run for the lock. Google Drive picks up after, from the engine's journal;
  /// a session with another device ends ("open it and try again").
  void _stopForLock() {
    _sub?.cancel();
    _sub = null;
    sync.p2PCancel();
    Awake.set(false);
    final again = widget.retry != null;
    syncStatus.value = null;
    setState(() {
      _stoppedByLock = again;
      _knock = false;
      _last = _step(again ? sync.SyncStep.interrupted : sync.SyncStep.locked);
    });
  }

  @override
  void vaultUnlocked() {
    // Finished behind the lock: this page tells the rest now.
    if (_over) syncStatus.value = null;
    if (!_stoppedByLock || widget.retry == null) return;
    _stoppedByLock = false;
    _wasAway = false;
    _continue();
  }

  void _continue() {
    setState(() => _last = null);
    _listen(widget.retry!());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      _wasAway = true;
      // Going on behind the lock, then the app is left: stopped as if it had locked now.
      if (vaultLock.locked && !_over && _sub != null) _stopForLock();
    } else if (state == AppLifecycleState.resumed) {
      _backAt = DateTime.now();
      _autoContinue();
    }
  }

  /// Back from being away and the run was interrupted (on return, or just after it, as
  /// the dropped connection surfaces): Continue once without a tap. The button stays
  /// for any other interruption.
  void _autoContinue() {
    final back = _backAt;
    if (!mounted || !_wasAway || !_canContinue || back == null || vaultLock.locked) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) return;
    if (DateTime.now().difference(back) > const Duration(seconds: 30)) return;
    _wasAway = false;
    _continue();
  }

  /// The Android notification (lib/sync/awake.dart): at most about twice a second, and
  /// at once when the step changes.
  void _notify(sync.SyncEvent? e) {
    final now = DateTime.now();
    final last = _notifiedAt;
    if (e != null && e.kind == _notifiedKind && last != null && now.difference(last) < const Duration(milliseconds: 500)) return;
    _notifiedAt = now;
    _notifiedKind = e?.kind;
    final l = AppLocalizations.of(context);
    Awake.progress(
      title: l.syncNotifyTitle,
      text: e == null ? l.syncWorking : _title(l, e),
      channel: l.syncNotifyChannel,
      done: e?.done ?? 0,
      total: e?.total ?? 0,
    );
  }

  @override
  void dispose() {
    AutoSync.release();
    WidgetsBinding.instance.removeObserver(this);
    _flow.dispose();
    _auto?.cancel();
    _password.clear();
    _password.dispose();
    // Left while a code is shown or typed (Back is the way out there): end the session too.
    if (!_over || _last?.kind == sync.SyncStep.askCode || _last?.kind == sync.SyncStep.addCode) sync.p2PCancel();
    Awake.set(false);
    _sub?.cancel();
    // Not now: the lock screen listening must not rebuild while the tree is torn down.
    final shown = syncStatus.value;
    if (shown != null) {
      Future.microtask(() {
        if (identical(syncStatus.value, shown)) syncStatus.value = null;
      });
    }
    super.dispose();
  }

  static String _title(AppLocalizations l, sync.SyncEvent e) => switch (e.kind) {
    sync.SyncStep.receiving => l.syncReceiving(e.done.toString(), e.total.toString()),
    sync.SyncStep.sending => l.syncSending(e.done.toString(), e.total.toString()),
    sync.SyncStep.checking => l.syncChecking,
    sync.SyncStep.preparing => l.syncPreparing,
    sync.SyncStep.repairing => l.syncRepairing,
    sync.SyncStep.tidying => l.syncTidying,
    sync.SyncStep.removing => l.syncRemoving,
    sync.SyncStep.driveListing => l.syncDriveListing,
    sync.SyncStep.driveFolders => l.syncDriveFolders,
    sync.SyncStep.driveMoving => l.syncDriveMoving,
    _ => l.syncWorking,
  };

  /// A new device restoring with the 24 words asks to come in (host): its name and the
  /// number its screen shows; it goes on by itself after [autoSeconds] unless cancelled.
  /// The number both screens show, to compare.
  String get _number => (_check ?? 0).toString().padLeft(3, '0');

  void _countDown() {
    _auto?.cancel();
    _left = autoSeconds;
    _auto = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      if (_left <= 1) {
        t.cancel();
        _answer(true);
      } else {
        setState(() => _left--);
      }
    });
  }

  void _stopCountDown() {
    _auto?.cancel();
    _auto = null;
  }

  void _answer(bool yes) {
    _stopCountDown();
    setState(() => _answered = true);
    try {
      sync.p2PAnswer(yes: yes);
    } catch (_) {} // the mockup renders run without the Rust side
  }

  Widget _allowCard(AppLocalizations l, CsColors c) {
    return Column(
      key: const ValueKey('sync-allow-card'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.phonelink_lock_rounded, size: 44, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 14),
        Text(_name.isEmpty ? l.syncRestoreAllowTitle : l.syncConnectedTo(_name),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
        const SizedBox(height: 18),
        _Number(key: const ValueKey('sync-allow-check'), text: l.syncConfirmNumber(_number)),
        const SizedBox(height: 8),
        Text(l.syncConfirmHint, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.35)),
        if (!_answered) _autoLine(l, c),
        if (_answered) ...[
          const SizedBox(height: 24),
          const SizedBox(width: 160, child: LinearProgressIndicator()),
        ],
      ],
    );
  }

  /// Connected to a device that proved this vault: its name and the number both screens
  /// show; the sync starts by itself after [autoSeconds], Cancel at the bottom stops it.
  Widget _confirmCard(AppLocalizations l, CsColors c) {
    final name = _name.isEmpty ? 'Cozy Safe' : _name;
    return Column(
      key: const ValueKey('sync-confirm-card'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(deviceIcon(_name), size: 52, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 14),
        Text(_answered ? l.syncConfirmWaiting(name) : l.syncConnectedTo(name),
            key: const ValueKey('sync-confirm-title'), textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title2, fontWeight: FontWeight.w700, height: 1.25)),
        const SizedBox(height: 22),
        _Number(key: const ValueKey('sync-check'), text: l.syncConfirmNumber(_number)),
        const SizedBox(height: 12),
        if (!_answered) ...[
          Text(l.syncConfirmHint, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.35)),
          _autoLine(l, c),
          // Why three digits are enough (ADR 0003, P2P point 1; a review by two test users,
          // 2026-12-11: a careful person took the number for the only guard).
          const SizedBox(height: 14),
          Text(l.syncConfirmWhy,
              key: const ValueKey('sync-confirm-why'),
              textAlign: TextAlign.center,
              style: TextStyle(color: c.muted, fontSize: CsType.footnote, height: 1.35)),
        ],
        if (_answered) ...[
          const SizedBox(height: 24),
          const SizedBox(width: 160, child: LinearProgressIndicator()),
        ],
      ],
    );
  }

  Future<void> _copyDetails(sync.SyncEvent e) async {
    final l = AppLocalizations.of(context);
    var version = '';
    try {
      final p = await PackageInfo.fromPlatform();
      version = '${p.version} (${p.buildNumber})';
    } catch (_) {}
    final where = widget.place == SyncPlace.drive ? 'Google Drive' : 'nearby';
    await Clipboard.setData(ClipboardData(text: ErrorLog.report(version: version, now: '$where ${e.kind.name} ${e.code}')));
    if (mounted) showToast(context, l.detailsCopied, icon: Icons.check_rounded);
  }

  /// "Syncing in 5 s", counting down.
  Widget _autoLine(AppLocalizations l, CsColors c) => Padding(
        padding: const EdgeInsets.only(top: 20),
        child: Text(l.syncAutoIn(_left), key: const ValueKey('sync-auto'),
            style: TextStyle(fontSize: CsType.callout, fontWeight: FontWeight.w600, color: Theme.of(context).colorScheme.primary)),
      );

  /// Several devices with this vault: the person picks one (names come from a sealed
  /// handshake with each; "Another device with this vault" until then).
  Widget _pickList(AppLocalizations l, CsColors c) {
    return Column(
      key: const ValueKey('sync-pick'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.devices_rounded, size: 48, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 14),
        Text(l.syncFoundPick(_peers.length), textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        const SizedBox(height: 18),
        Material(
          color: Theme.of(context).cardColor,
          borderRadius: BorderRadius.circular(Ui.groupRadius),
          clipBehavior: Clip.antiAlias,
          child: Column(children: [
            for (var i = 0; i < _peers.length; i++) ...[
              if (i > 0) Divider(height: 1, thickness: 1, indent: 56, color: c.border.withValues(alpha: .6)),
              ListTile(
                key: ValueKey('sync-pick-$i'),
                enabled: !_picked,
                leading: Icon(deviceIcon(_peers[i])),
                title: Text(_peers[i].isEmpty ? l.syncAnotherDevice : _peers[i], style: const TextStyle(fontSize: CsType.callout)),
                trailing: Icon(Icons.chevron_right, color: c.muted),
                onTap: () {
                  setState(() => _picked = true);
                  try {
                    sync.p2PPick(id: _peerIds[i]);
                  } catch (_) {} // the mockup renders run without the Rust side
                },
              ),
            ],
          ]),
        ),
        if (_picked) ...[
          const SizedBox(height: 18),
          Text(l.syncKnock, style: TextStyle(color: c.muted)),
        ],
      ],
    );
  }

  /// Bytes and items a second over the recent samples, or null before there is enough.
  (double, double)? get _rate {
    if (SyncProgress.debugRate != null) return SyncProgress.debugRate;
    if (_samples.length < 2) return null;
    final (t0, b0, i0) = _samples.first;
    final (t1, b1, i1) = _samples.last;
    final secs = t1.difference(t0).inMilliseconds / 1000;
    if (secs < 1) return null;
    return ((b1 - b0) / secs, (i1 - i0) / secs);
  }

  /// Reading Google Drive, making its folders, moving files into them: no count (owner
  /// 2026-10-28: people count their items; how Drive keeps them is not theirs to know).
  Widget _driveSetupBody(AppLocalizations l, CsColors c, sync.SyncEvent e) {
    final title = switch (e.kind) {
      sync.SyncStep.driveFolders => l.syncDriveFolders,
      sync.SyncStep.driveMoving => l.syncDriveMoving,
      _ => l.syncDriveListing,
    };
    return _meter(
      c,
      direction: e.kind == sync.SyncStep.driveListing ? 0 : 1,
      title: title,
      value: e.total > 0 ? (e.done / e.total).clamp(0, 1) : null,
    );
  }

  /// The running screen, laid out the same whatever is known yet: every line keeps its
  /// place, empty until it has something to say, so nothing moves as figures come and go
  /// (owner 2026-10-27: the sync screen kept growing and shrinking).
  Widget _meter(
    CsColors c, {
    required int direction,
    required String title,
    required double? value,
    String? items,
    String? bytes,
    String? speed,
    String? left,
  }) {
    final small = TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.3, fontFeatures: const [FontFeature.tabularFigures()]);
    Widget line(String? text, Key key) => text == null ? Text(' ', style: small) : Text(text, key: key, style: small);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      _Ends(flow: _flow, place: widget.place, direction: direction),
      const SizedBox(height: 26),
      // Room for two lines: a longer title in another language does not push the rest.
      SizedBox(
        height: 52,
        child: Center(
          child: Text(title,
              key: const ValueKey('sync-progress'),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: CsType.title3, height: 1.25, fontWeight: FontWeight.w700)),
        ),
      ),
      const SizedBox(height: 16),
      LinearProgressIndicator(
        value: value,
        minHeight: 8,
        // The black-and-white theme would draw track and bar alike.
        backgroundColor: c.border,
        borderRadius: BorderRadius.circular(4),
      ),
      const SizedBox(height: 10),
      Row(children: [
        line(items, const ValueKey('sync-items')),
        const Spacer(),
        line(bytes, const ValueKey('sync-bytes')),
      ]),
      const SizedBox(height: 4),
      Row(children: [
        line(speed, const ValueKey('sync-speed')),
        const Spacer(),
        line(left, const ValueKey('sync-left')),
      ]),
      // Android keeps going with the phone locked (a notification shows it, when that service
      // is on); iOS does not.
      if (Device.iOS || (Device.android && !Awake.androidSyncService)) ...[
        const SizedBox(height: 18),
        Text(AppLocalizations.of(context).syncKeepOpen, key: const ValueKey('sync-keep-open'), textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead)),
      ],
    ]);
  }

  Widget _runningBody(AppLocalizations l, CsColors c, sync.SyncEvent e) {
    if (_driveSetup.contains(e.kind)) return _driveSetupBody(l, c, e);
    final drive = widget.place == SyncPlace.drive;
    final title = switch (e.kind) {
      sync.SyncStep.sending => drive ? l.syncSendingDrive : l.syncSendingDevice,
      sync.SyncStep.receiving => drive ? l.syncReceivingDrive : l.syncReceivingDevice,
      sync.SyncStep.removing => drive ? l.syncRemovingDrive : l.syncRemovingDevice,
      // A first sync reads every item before the first one goes (owner 2026-10-27).
      sync.SyncStep.preparing => l.syncPreparing,
      sync.SyncStep.repairing => drive ? l.syncRepairingDrive : l.syncRepairing,
      sync.SyncStep.tidying => drive ? l.syncTidyingDrive : l.syncTidying,
      _ => drive ? l.syncCheckingDrive : l.syncCheckingDevice,
    };
    final bytes = e.bytes.toInt();
    final bytesTotal = e.bytesTotal.toInt();
    final rate = _rate;
    String? left;
    if (rate != null) {
      final secs = bytesTotal > 0 && rate.$1 > 0
          ? (bytesTotal - bytes) / rate.$1
          : rate.$2 > 0
              ? (e.total - e.done) / rate.$2
              : null;
      if (secs != null) left = secs < 60 ? l.syncLeftUnderMinute : l.syncLeftMinutes((secs / 60).ceil());
    }
    final showBytes = e.kind != sync.SyncStep.removing && e.kind != sync.SyncStep.preparing && e.kind != sync.SyncStep.tidying;
    return _meter(
      c,
      // Toward this phone when bringing in, away from it when sending.
      direction: switch (e.kind) {
        sync.SyncStep.receiving => -1,
        sync.SyncStep.sending || sync.SyncStep.removing => 1,
        _ => 0,
      },
      title: title,
      value: bytesTotal > 0 ? (bytes / bytesTotal).clamp(0, 1) : (e.total > 0 ? e.done / e.total : null),
      // Only items are counted, never files, folders or change lists (owner 2026-10-28):
      // while looking, no figure at all.
      items: e.kind == sync.SyncStep.checking || (e.total == 0 && e.done == 0)
          ? null
          : e.total > 0
              ? l.syncItems(e.done, e.total)
              : l.syncItemsSoFar(e.done),
      bytes: !showBytes
          ? null
          : bytesTotal > 0
              ? '${fileSize(BigInt.from(bytes))} / ${fileSize(BigInt.from(bytesTotal))}'
              : bytes > 0
                  ? fileSize(BigInt.from(bytes))
                  : null,
      speed: rate != null && showBytes && rate.$1 > 0 ? '${fileSize(BigInt.from(rate.$1.round()))}/s' : null,
      left: left,
    );
  }

  /// Came by an invite: the vault password, which the other device checks before it sends
  /// anything (ADR 0003, point 11).
  /// [left]: after a wrong password, the tries left (three in all, ADR 0003 point 11).
  Widget _passwordCard(AppLocalizations l, CsColors c, {required bool wrong, int left = 0}) {
    void send() {
      if (_password.text.isEmpty || _passwordSent) return;
      sync.p2PInvitePassword(password: _password.text);
      _password.clear();
      setState(() => _passwordSent = true);
    }

    return Column(
      key: const ValueKey('invite-password'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SyncLink(moving: false),
        const SizedBox(height: 22),
        Text(_name.isEmpty ? l.syncConnected : l.syncConnectedTo(_name),
            textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
        const SizedBox(height: 18),
        if (_passwordSent)
          const Center(child: SizedBox(width: 160, child: LinearProgressIndicator()))
        else ...[
          TextField(
            key: const ValueKey('invite-password-field'),
            controller: _password,
            obscureText: true,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => send(),
            decoration: InputDecoration(
              hintText: l.backupPasswordLabel,
              errorText: wrong ? l.addPasswordWrongLeft(left) : null,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton(key: const ValueKey('invite-password-send'), onPressed: send, child: Text(l.pinNext)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = CsColors.of(context);
    final e = _last;
    Widget body;
    if (e == null) {
      body = Column(mainAxisSize: MainAxisSize.min, children: [
        if (_knock)
          _Status(icon: null, title: l.syncKnock)
        else if (_peers.length >= 2)
          _pickList(l, c)
        else if (_peers.length == 1)
          _Status(key: const ValueKey('sync-found-one'), icon: null, title: l.syncFoundOne)
        else
          widget.waiting ?? _Status(icon: null, title: l.syncWorking),
        if (_rejected) ...[
          const SizedBox(height: 16),
          Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.warning_amber_rounded, size: 20, color: Color(0xFFFF9500)),
            const SizedBox(width: 8),
            Flexible(child: Text(l.syncRejected, key: const ValueKey('sync-rejected'), style: const TextStyle(fontSize: CsType.subhead, height: 1.3))),
          ]),
        ],
      ]);
    } else {
      body = switch (e.kind) {
        sync.SyncStep.askRestore => _allowCard(l, c),
        sync.SyncStep.invited => Column(
            key: const ValueKey('invite-connected'),
            mainAxisSize: MainAxisSize.min,
            children: [
              const SyncLink(moving: false),
              const SizedBox(height: 22),
              Text(_name.isEmpty ? l.syncConnected : l.syncConnectedTo(_name),
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
              const SizedBox(height: 28),
              const SizedBox(width: 160, child: LinearProgressIndicator()),
            ],
          ),
        sync.SyncStep.askPassword => _passwordCard(l, c, wrong: e.check > 0, left: e.check),
        // Adding a device by its codes (ADR 0003, point 11): the new device's typed on
        // the old one, then the old one's typed on the new one; each compares what is
        // typed on it.
        sync.SyncStep.addCode => AddCodeShown(code: e.name),
        sync.SyncStep.askCode => KeyedSubtree(
            key: ValueKey('add-code-try-${e.check}'),
            child: AddCodeEntry(
              left: e.check < 3 ? e.check : null,
              back: widget.restoring,
              onCode: (c) => sync.p2PAddCode(code: c),
            ),
          ),
        sync.SyncStep.addWrongCode => const AddCodeEnded(end: AddCodeEnd.wrongCode),
        sync.SyncStep.addWrongPassword => const AddCodeEnded(end: AddCodeEnd.wrongPassword),
        sync.SyncStep.alreadyHere => const AddCodeEnded(end: AddCodeEnd.alreadyHere),
        sync.SyncStep.addSeveral => _Status(icon: Icons.devices_rounded, color: const Color(0xFFFF9500), title: l.addCodeSeveral),
        sync.SyncStep.restoredRestart => _Status(icon: Icons.check_circle_rounded, color: const Color(0xFF34C759), title: l.restoredRestart),
        sync.SyncStep.confirm => _confirmCard(l, c),
        sync.SyncStep.peerCancelled => _Status(icon: Icons.cancel_rounded, color: const Color(0xFFFF9500), title: l.syncPeerCancelled),
        sync.SyncStep.connected => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_name.isEmpty ? l.syncConnected : l.syncConnectedTo(_name),
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700)),
              const SizedBox(height: 18),
              _Number(key: const ValueKey('sync-check'), text: l.syncConfirmNumber(_number)),
              const SizedBox(height: 8),
              Text(l.syncConfirmHint, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.35)),
              const SizedBox(height: 28),
              const SizedBox(width: 160, child: LinearProgressIndicator()),
              if (!widget.restoring) ...[
                const SizedBox(height: 10),
                Text(l.syncWorking, style: TextStyle(color: c.muted)),
              ],
            ],
          ),
        sync.SyncStep.done => _Status(
            icon: Icons.check_circle_rounded,
            color: const Color(0xFF34C759),
            title: l.syncDone,
            lines: [
              if (e.received == 0 && e.sent == 0 && e.removed == 0)
                l.syncNothingNew
              else if (e.received > 0 || e.sent > 0)
                l.syncDoneCounts(e.received.toString(), e.sent.toString()),
              if (e.removed > 0) l.syncDoneHeld(e.removed),
              if (e.moved > 0) l.syncDriveMoved(e.moved),
              if (e.copies > 0) l.syncDoneCopies(e.copies.toString()),
              // Drive's own checksums found files it lost or damaged (owner 2026-10-26:
              // say so).
              if (e.repaired > 0) l.syncDriveRepaired(e.repaired),
              if (e.unrepaired > 0) l.syncDriveUnrepaired(e.unrepaired),
            ],
          ),
        sync.SyncStep.expired => _Status(icon: Icons.timer_off_rounded, title: l.syncExpired),
        sync.SyncStep.cancelled => _Status(icon: Icons.close_rounded, title: l.syncCancelled),
        sync.SyncStep.locked => _Status(icon: Icons.lock_outline_rounded, title: l.syncLocked),
        sync.SyncStep.otherVault => _Status(icon: Icons.no_encryption_gmailerrorred_rounded, color: const Color(0xFFFF9500), title: l.syncOtherVault),
        sync.SyncStep.unreachable => _Status(icon: Icons.wifi_off_rounded, color: recordRed(context), title: l.syncUnreachable),
        // Adding a device between 0.2.28+ and an older app (ADR 0010): say what to do.
        // A newer version raised the place's level (docs/data-model.md): update, not retry.
        sync.SyncStep.failed when e.code == 'sync-needs-newer-app' =>
          _Status(icon: Icons.system_update_rounded, color: const Color(0xFFFF9500), title: l.syncNeedsNewerApp),
        sync.SyncStep.failed when e.code == 'p2p-add-old-version' =>
          _Status(icon: Icons.system_update_rounded, color: const Color(0xFFFF9500), title: l.syncPeerOldVersion),
        // Google Drive is not "the same Wi-Fi, both devices".
        sync.SyncStep.failed => _Status(icon: Icons.error_outline_rounded, color: recordRed(context),
            title: widget.place == SyncPlace.drive ? l.driveFailed : l.syncFailed),
        sync.SyncStep.signIn => _Status(icon: Icons.account_circle_rounded, color: const Color(0xFFFF9500), title: l.syncSignInAgain),
        sync.SyncStep.peerWrongWords => _Status(icon: Icons.key_off_rounded, color: const Color(0xFFFF9500), title: l.syncPeerWrongWords),
        sync.SyncStep.peerWrongPassword => _Status(icon: Icons.password_rounded, color: const Color(0xFFFF9500), title: l.syncPeerWrongPassword),
        sync.SyncStep.driveFull => _Status(icon: Icons.cloud_off_rounded, color: const Color(0xFFFF9500), title: l.syncDriveFull),
        sync.SyncStep.peerStopped => _Status(icon: Icons.stop_circle_rounded, color: const Color(0xFFFF9500), title: l.syncPeerStopped),
        sync.SyncStep.wrongWords => _Status(icon: Icons.key_off_rounded, color: const Color(0xFFFF9500), title: l.restoreWrongWords),
        sync.SyncStep.wrongPassword => _Status(icon: Icons.password_rounded, color: const Color(0xFFFF9500), title: l.wrongPassword),
        sync.SyncStep.interrupted => _Status(icon: Icons.pause_circle_outline_rounded, color: const Color(0xFFFF9500), title: l.syncInterrupted),
        sync.SyncStep.checking ||
        sync.SyncStep.preparing ||
        sync.SyncStep.repairing ||
        sync.SyncStep.tidying ||
        sync.SyncStep.receiving ||
        sync.SyncStep.sending ||
        sync.SyncStep.removing ||
        sync.SyncStep.driveListing ||
        sync.SyncStep.driveFolders ||
        sync.SyncStep.driveMoving =>
          _runningBody(l, c, e),
        // Never the last word (handled above); kept for an exhaustive switch.
        sync.SyncStep.rejected || sync.SyncStep.knock || sync.SyncStep.found => _Status(icon: null, title: l.syncWorking),
      };
      // What went wrong, as a code to copy (owner 2026-10-26: errors nobody could tell;
      // 2026-11-01: every error has one, the step's name when nothing more is known).
      final code = e.code.isNotEmpty ? e.code : (_notErrors.contains(e.kind) ? '' : e.kind.name);
      if (_over && code.isNotEmpty) {
        body = Column(mainAxisSize: MainAxisSize.min, children: [
          body,
          const SizedBox(height: 18),
          Text(l.errorCode(code), key: const ValueKey('sync-error-code'), style: TextStyle(color: c.muted, fontSize: CsType.footnote)),
          TextButton.icon(
            key: const ValueKey('sync-copy-details'),
            onPressed: () => _copyDetails(e),
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: Text(l.copyDetails),
          ),
        ]);
      }
    }
    // While it runs, Back asks first, as Cancel does (owner 2026-11-01: it left at once).
    return PopScope(
      canPop: _over,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _stop();
      },
      child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(24, 12, 24, 16),
      child: Column(
        children: [
          Expanded(child: Center(child: SingleChildScrollView(child: body))),
          // A code shown or being typed: Back leaves; no button under it (owner
          // 2026-11-02).
          if (e?.kind == sync.SyncStep.askCode || e?.kind == sync.SyncStep.addCode)
            const SizedBox.shrink()
          else if ((e?.kind == sync.SyncStep.askRestore || e?.kind == sync.SyncStep.confirm) && !_answered)
            // It goes on by itself; Cancel is the one button, within the thumb's reach.
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                key: const ValueKey('sync-confirm-no'),
                onPressed: () => _answer(false),
                child: Text(l.cancel),
              ),
            )
          else
          SizedBox(
            width: double.infinity,
            child: _canContinue
                ? FilledButton(
                    key: const ValueKey('sync-continue'),
                    onPressed: _continue,
                    child: Text(l.syncContinue),
                  )
                : _over
                ? FilledButton(
                    key: const ValueKey('sync-close'),
                    onPressed: () => Navigator.of(context).pop(),
                    child: Text(l.close),
                  )
                : OutlinedButton(
                    key: const ValueKey('sync-cancel'),
                    onPressed: _stop,
                    child: Text(l.cancel),
                  ),
          ),
        ],
      ),
      ),
    );
  }

  /// Cancel or Back while it runs: stop only once the person says so.
  Future<void> _stop() async {
    final l = AppLocalizations.of(context);
    final yes = await confirmDelete(
      context,
      title: l.syncStopTitle,
      body: l.syncStopBody,
      action: l.syncStopAction,
      icon: Icons.stop_circle_outlined,
      color: const Color(0xFFFF9500),
      keep: l.syncStopKeep,
    );
    if (!yes || !mounted || _over) return;
    sync.p2PCancel();
    Navigator.of(context).pop();
  }
}

class _Status extends StatelessWidget {
  const _Status({super.key, required this.icon, this.color, required this.title, this.lines = const []});
  final IconData? icon;
  final Color? color;
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon == null) const CircularProgressIndicator() else Icon(icon, size: 64, color: color ?? c.muted),
        const SizedBox(height: 18),
        Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: CsType.title3, fontWeight: FontWeight.w700, height: 1.3)),
        for (final s in lines) ...[
          const SizedBox(height: 8),
          Text(s, textAlign: TextAlign.center, style: TextStyle(color: c.muted, fontSize: CsType.subhead, height: 1.35)),
        ],
      ],
    );
  }
}

/// This phone and the other end (Google Drive or another device), with dots running
/// the way the items go.
class _Ends extends StatelessWidget {
  const _Ends({required this.flow, required this.place, required this.direction, this.still = false});
  final Animation<double> flow;
  /// Drawn at rest (no light, no breathing).
  final bool still;
  final SyncPlace place;
  /// 1: from this phone to the other end; -1: back; 0: looking (both ends breathe).
  final int direction;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    const blue = Color(0xFF0A84FF);
    const green = Color(0xFF30D158);
    // This phone blue, the other end green (owner 2026-10-25: black looked dull); what
    // travels takes the colour of the side sending it.
    const mine = blue;
    const theirs = green;
    final packets = direction > 0 ? mine : theirs;
    final still = this.still || MediaQuery.disableAnimationsOf(context);
    Widget end(IconData icon, Color color, double scale, double ring, {Widget? logo}) => Transform.scale(
          scale: scale,
          child: Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: color.withValues(alpha: .14),
              shape: BoxShape.circle,
              // A ring that flares as something lands.
              border: Border.all(color: color.withValues(alpha: .55 * ring), width: 2.5),
            ),
            child: Center(child: logo ?? Icon(icon, size: 38, color: color)),
          ),
        );
    return AnimatedBuilder(
      animation: flow,
      builder: (context, _) {
        final t = still ? 0.0 : flow.value;
        // How freshly a packet landed on the receiving end (1 just now, fading).
        var land = 0.0;
        if (direction != 0 && !still) {
          for (var i = 0; i < _FlowPainter.packets; i++) {
            final phase = (t + i / _FlowPainter.packets) % 1.0;
            if (phase < .18) land = math.max(land, 1 - phase / .18);
          }
        }
        final breathe = direction == 0 && !still ? math.sin(t * 2 * math.pi) : 0.0;
        final here = direction < 0 ? land : 0.0;
        final there = direction > 0 ? land : 0.0;
        return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          end(Icons.smartphone_rounded, mine, 1 + .05 * here + .025 * breathe, here),
          SizedBox(
            width: 112,
            height: 64,
            // The lock sits on top of the arch and the packets pass behind it: encrypted
            // on the way (owner 2026-10-26: a picture instead of a sentence).
            child: Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(child: CustomPaint(painter: _FlowPainter(t: t, direction: direction, color: packets, track: c.border, still: this.still))),
              Positioned(
                left: 56 - _PathLock.size / 2,
                top: 64 * _FlowPainter.top - _PathLock.size / 2,
                child: const _PathLock(key: ValueKey('sync-path-lock')),
              ),
            ]),
          ),
          end(place == SyncPlace.drive ? Icons.cloud_rounded : Icons.phone_android_rounded, theirs,
              1 + .05 * there - .025 * breathe, there,
              logo: place == SyncPlace.drive ? const DriveLogo(size: 38) : null),
        ]);
      },
    );
  }
}

/// A closed padlock in a circle, on the way between the two ends.
class _PathLock extends StatelessWidget {
  const _PathLock({super.key});
  static const size = 30.0;

  @override
  Widget build(BuildContext context) {
    final c = CsColors.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        // The page's own colour, so the packets disappear behind it.
        color: Theme.of(context).scaffoldBackgroundColor,
        shape: BoxShape.circle,
        border: Border.all(color: c.border, width: 1.5),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: dark ? .5 : .12), blurRadius: 6, offset: const Offset(0, 1.5))],
      ),
      child: Icon(Icons.lock_rounded, size: 16, color: dark ? const Color(0xFFFFD60A) : const Color(0xFFE5A100)),
    );
  }
}

/// This device and the other end with the lock between them, moving on its own: for the
/// screens around a session (the Sync screen, while waiting).
class SyncLink extends StatefulWidget {
  const SyncLink({super.key, this.place = SyncPlace.device, this.moving = true});
  final SyncPlace place;
  /// False: still (a picture), true: looking (a light runs along the way).
  final bool moving;

  @override
  State<SyncLink> createState() => _SyncLinkState();
}

class _SyncLinkState extends State<SyncLink> with SingleTickerProviderStateMixin {
  late final AnimationController _flow = AnimationController(vsync: this, duration: const Duration(milliseconds: 1400));

  @override
  void initState() {
    super.initState();
    if (widget.moving) _flow.repeat();
  }

  @override
  void dispose() {
    _flow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _Ends(flow: _flow, place: widget.place, direction: 0, still: !widget.moving);
}

/// The way between the two ends: a dotted arch, and small sealed packets travelling along
/// it in the direction of the sync, in from nothing and out as they land. While looking,
/// a light runs back and forth along the arch instead.
class _FlowPainter extends CustomPainter {
  _FlowPainter({required this.t, required this.direction, required this.color, required this.track, this.still = false});
  final bool still;
  static const packets = 3;
  /// The top of the arch, as a share of the height (where the lock sits).
  static const top = .24;
  final double t;
  final int direction;
  final Color color;
  final Color track;

  Offset _at(Size size, double p) =>
      Offset(size.width * p, size.height * .62 - math.sin(math.pi * p) * size.height * .38);

  @override
  void paint(Canvas canvas, Size size) {
    final dot = Paint()..color = track;
    for (var i = 0; i <= 10; i++) {
      canvas.drawCircle(_at(size, i / 10), 1.6, dot);
    }
    if (still) return;
    if (direction == 0) {
      // Back and forth, eased: looking for what changed.
      final at = _at(size, Curves.easeInOut.transform(1 - (t * 2 - 1).abs()));
      canvas.drawCircle(
          at,
          6,
          Paint()
            ..color = color.withValues(alpha: .35)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5));
      canvas.drawCircle(at, 3.5, Paint()..color = color);
      return;
    }
    for (var i = 0; i < packets; i++) {
      final phase = (t + i / packets) % 1.0;
      final eased = Curves.easeInOutCubic.transform(phase);
      final p = direction > 0 ? eased : 1 - eased;
      final at = _at(size, p);
      final fade = math.sin(math.pi * phase).clamp(0.0, 1.0);
      canvas.save();
      canvas.translate(at.dx, at.dy);
      // Tilted along the arch.
      canvas.rotate((direction > 0 ? 1 : -1) * (.5 - p) * .7);
      canvas.scale(.7 + .3 * fade);
      final card = RRect.fromRectAndRadius(const Rect.fromLTWH(-6, -7.5, 12, 15), const Radius.circular(3));
      canvas.drawRRect(
          card.shift(const Offset(0, 1.5)),
          Paint()
            ..color = color.withValues(alpha: .25 * fade)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
      canvas.drawRRect(card, Paint()..color = color.withValues(alpha: fade));
      // Two lines of content, sealed.
      final line = Paint()
        ..color = Colors.white.withValues(alpha: .9 * fade)
        ..strokeWidth = 1.4
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(const Offset(-3, -2.5), const Offset(3, -2.5), line);
      canvas.drawLine(const Offset(-3, 1), const Offset(1.5, 1), line);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_FlowPainter old) =>
      old.t != t || old.direction != direction || old.color != color || old.track != track || old.still != still;
}

/// The number both screens show, big, to compare at a glance.
class _Number extends StatelessWidget {
  const _Number({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
        decoration: BoxDecoration(color: Theme.of(context).cardColor, borderRadius: BorderRadius.circular(Ui.groupRadius)),
        child: Text(text,
            style: const TextStyle(fontSize: CsType.display, fontWeight: FontWeight.w800, letterSpacing: 3, fontFeatures: [FontFeature.tabularFigures()])),
      );
}

/// A picture for a device by its name ("iPad", "Mac", "Windows PC"…).
IconData deviceIcon(String name) {
  final n = name.toLowerCase();
  if (n.contains('ipad') || n.contains('tab')) return Icons.tablet_mac_rounded;
  if (n == 'mac' || n.contains('windows') || n.contains('linux')) return Icons.laptop_mac_rounded;
  return Icons.smartphone_rounded;
}
