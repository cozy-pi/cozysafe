import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'biometric.dart' show forgetOwnerCheck;
import 'lock_guard.dart';
import 'lock_resume.dart';
import 'platform.dart';
import 'privacy.dart';
import 'screens/settings.dart' show Settings;
import 'screens/unlock.dart';
import 'src/rust/api/vault.dart' as rust;
import 'sync/awake.dart';
import 'vault_close.dart';

/// One vault open before its page is there ([OpenGuard.opened]).
class OpenStretch {
  OpenStretch._(this._onLock);
  final VoidCallback? _onLock;
  bool _locked = false;

  /// It was locked before its page came: whoever opened it must not go on into it.
  bool get locked => _locked;
}

/// Locks a vault that is open while its page is not there to do it. The vault screen has
/// its own rules for leaving the app and for no touches; but a vault is open before it:
/// during the opening animation, the Face ID question, the last step of a new vault, a
/// restore still bringing its items down. Left there, the phone kept it open with nothing
/// to lock it. Same rules here, and the same exceptions: a leave the app itself allowed, a
/// computer's window hidden for a moment, a sync under way (the auto-lock time then, not
/// at once, or a restore could never be left alone). The system's own Face ID prompt only
/// makes the app inactive, which is not leaving it.
abstract final class OpenGuard {
  static GlobalKey<NavigatorState>? _navigator;
  static String _libraryDir = '';
  static _Watch? _watch;
  static OpenStretch? _now;
  static AwayClock? _away;
  static Duration _limit = Duration.zero;
  static Timer? _awayTimer;
  static Timer? _idle;

  /// At start, once.
  static void start({required GlobalKey<NavigatorState> navigator, required String libraryDir}) {
    _navigator = navigator;
    _libraryDir = libraryDir;
    if (_watch != null) return;
    final watch = _watch = _Watch();
    WidgetsBinding.instance.addObserver(watch);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointer);
  }

  @visibleForTesting
  static void stop() {
    handedOver();
    if (_watch case final watch?) {
      WidgetsBinding.instance.removeObserver(watch);
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointer);
    }
    _watch = null;
    _navigator = null;
  }

  /// A vault just opened here and its page comes later. [onLock] runs in place of going to
  /// the lock screen (the lock screen itself is the one opening it).
  static OpenStretch opened({VoidCallback? onLock}) {
    final now = _now = OpenStretch._(onLock);
    _touch();
    // Opened after the app was left (a slow password check): away already.
    final state = WidgetsBinding.instance.lifecycleState;
    if (_watch != null && (state == AppLifecycleState.hidden || state == AppLifecycleState.paused)) _left();
    return now;
  }

  /// The vault's page is there (or the vault was locked otherwise): its own rules from
  /// here on.
  static void handedOver() {
    _now = null;
    _idle?.cancel();
    _back();
  }

  static void _back() {
    _away = null;
    _awayTimer?.cancel();
  }

  static void _pointer(PointerEvent e) {
    if (e is PointerDownEvent && _now != null) _touch();
  }

  static void _touch() {
    _idle?.cancel();
    if (_watch == null) return;
    _idle = Timer(Duration(minutes: Settings.autoLockMinutes), () {
      if (_now == null) return;
      if (Awake.busy || LockGuard.away) return _touch();
      _lock();
    });
  }

  /// A vault is open and no vault page watches over it.
  static bool get _exposed =>
      _now != null || ((LockGuard.onActivity == null || vaultLock.locked) && rust.openVaultInfo() != null);

  static void _left() {
    if (_away != null || !_exposed) return;
    final lockAfter = Duration(minutes: Settings.autoLockMinutes);
    var limit = LockGuard.left ??
        (Awake.busy
            ? lockAfter
            : PrivacyCover.asking // Android asks for the phone's passcode on a page of its own
                ? const Duration(minutes: 1)
                : Device.desktop
                    ? const Duration(seconds: 3)
                    : Duration.zero);
    if (!Settings.lockOnLeave && limit < lockAfter) limit = lockAfter;
    if (limit == Duration.zero) return _lock();
    _away = AwayClock.start();
    _limit = limit;
    _awayTimer?.cancel();
    _awayTimer = Timer(limit, () {
      if (_away != null && _exposed) _lock();
    });
  }

  static void _returned() {
    final away = _away;
    if (away == null) return;
    _back();
    if (_exposed && away.elapsed >= _limit) _lock();
  }

  static void _lock() {
    final now = _now;
    handedOver();
    now?._locked = true;
    LockGuard.clear();
    forgetOwnerCheck();
    VaultClose.start();
    if (now?._onLock case final onLock?) return onLock();
    // Over a vault's kept pages the lock screen is there already.
    if (vaultLock.locked) return;
    _navigator?.currentState?.pushAndRemoveUntil(
      PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => UnlockScreen(libraryDir: _libraryDir, askBiometricNow: false),
      ),
      (_) => false,
    );
  }
}

class _Watch with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden || state == AppLifecycleState.paused) {
      OpenGuard._left();
    } else if (state == AppLifecycleState.resumed) {
      OpenGuard._returned();
    }
  }
}
