import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../capture_name.dart';
import '../l10n/app_localizations.dart';
import '../lock_guard.dart';
import '../lock_resume.dart';
import '../platform.dart';
import '../widgets/vault_bar.dart';
import '../src/rust/api/vault.dart' as rust;
import 'common.dart';
import 'file_view.dart';
import 'glass.dart';
import '../widgets/take_kept.dart';
import '../widgets/toast.dart';
import '../theme.dart';
import '../top_secret_mode.dart';
import 'sealed_item.dart';

/// The camera, opened from the Library's + menu (docs/ui.md, vault bar): Photo | Video,
/// a shutter, the last shot, and flip. What it takes carries the tag open in the vault
/// ([tagId]), if any.
class CameraScreen extends StatefulWidget {
  const CameraScreen({super.key, required this.video, this.tagId, required this.onOpenLast});
  final bool video;
  final String? tagId;
  final void Function(rust.ItemInfo item) onOpenLast;

  @override
  State<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends State<CameraScreen> {
  final _view = GlobalKey<CameraViewState>();
  late bool _video = widget.video;
  bool _recording = false;
  DateTime? _since;
  Timer? _tick;

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  void _recordingChanged(bool on) {
    _tick?.cancel();
    if (!mounted) return;
    setState(() {
      _recording = on;
      _since = on ? DateTime.now() : null;
    });
    if (on) _tick = Timer.periodic(const Duration(milliseconds: 500), (_) => setState(() {}));
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final since = _since;
    final d = since == null ? Duration.zero : DateTime.now().difference(since);
    final ink = Theme.of(context).colorScheme.onSurface;
    final view = _view.currentState;
    final last = view?.lastShot;
    final lastThumbnail = view?.lastThumbnail;
    return PopScope(
      canPop: !_recording,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              // A grabber (swipe down closes), the title, and the timer while recording.
              // Close itself is in the bottom row, in thumb reach (docs/ui.md, camera).
              Container(
                width: 38,
                height: 5,
                margin: const EdgeInsets.only(top: 6),
                decoration: BoxDecoration(color: ink.withValues(alpha: .22), borderRadius: BorderRadius.circular(3)),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 6, 20, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _video ? l.recordVideo : l.takePhoto,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: CsType.title1, fontWeight: FontWeight.w800, letterSpacing: -.5),
                      ),
                    ),
                    if (_recording)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(color: recordRed(context), borderRadius: BorderRadius.circular(10)),
                        child: Text(
                          '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}',
                          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: CsType.subhead,
                              fontFeatures: [FontFeature.tabularFigures()]),
                        ),
                      ),
                  ],
                ),
              ),
              // The viewfinder, a rounded card inside the page; swipe down on it closes.
              // The last shot sits in its corner, small, until tapped.
              Expanded(
                child: GestureDetector(
                  onVerticalDragEnd: (e) {
                    if (!_recording && (e.primaryVelocity ?? 0) > 600) Navigator.of(context).maybePop();
                  },
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        ClipRRect(
                          borderRadius: BorderRadius.circular(28),
                          child: CameraView(
                            key: _view,
                            video: _video,
                            tagId: widget.tagId,
                            onSaved: (_) {},
                            onChanged: () {
                              if (mounted) setState(() {});
                            },
                            onRecordingChanged: _recordingChanged,
                          ),
                        ),
                        if (last != null && lastThumbnail != null && !_recording)
                          Positioned(
                            left: 14,
                            bottom: 14,
                            child: Semantics(
                              button: true,
                              label: l.openLastShot,
                              child: GestureDetector(
                                onTap: () => widget.onOpenLast(last),
                                child: Container(
                                  width: 60,
                                  height: 60,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: Colors.white, width: 2),
                                    boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 10)],
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(12),
                                    child: Image.memory(lastThumbnail, fit: BoxFit.cover),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              // Photo | Video, in the same glass capsule as the vault's sections.
              AnimatedOpacity(
                opacity: _recording ? 0 : 1,
                duration: const Duration(milliseconds: 150),
                child: IgnorePointer(
                  ignoring: _recording,
                  child: SizedBox(
                    width: 240,
                    child: Glass(
                      radius: Ui.chip / 2 + 4,
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Row(
                          children: [
                            for (final v in [false, true])
                              Expanded(
                                child: Semantics(
                                  button: true,
                                  selected: v == _video,
                                  child: GestureDetector(
                                    key: ValueKey(v ? 'camera-video' : 'camera-photo'),
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => setState(() => _video = v),
                                    child: AnimatedContainer(
                                      duration: const Duration(milliseconds: 160),
                                      height: Ui.chip,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: v == _video
                                            ? Theme.of(context).colorScheme.primary.withValues(alpha: .14)
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(Ui.chip / 2),
                                      ),
                                      child: Text(
                                        v ? l.cameraVideo : l.photo,
                                        style: TextStyle(
                                          fontSize: CsType.subhead,
                                          fontWeight: v == _video ? FontWeight.w700 : FontWeight.w600,
                                          color: v == _video
                                              ? Theme.of(context).colorScheme.primary
                                              : ink.withValues(alpha: .75),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              // Close · shutter · flip, all in thumb reach.
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(28, 0, 28, 16),
                child: Row(
                  children: [
                    SizedBox.square(
                      dimension: Ui.bar,
                      child: _recording
                          ? null
                          : GlassButton(
                              key: const ValueKey('camera-close'),
                              icon: Icons.close,
                              tooltip: l.close,
                              size: Ui.bar,
                              onTap: () => Navigator.of(context).maybePop(),
                            ),
                    ),
                    const Spacer(),
                    Semantics(
                      button: true,
                      label: _video ? (_recording ? l.stopRecording : l.recordVideo) : l.takePhoto,
                      child: GestureDetector(
                        key: const ValueKey('shutter'),
                        onTap: () => _view.currentState?.shoot(),
                        child: Container(
                          width: 80,
                          height: 80,
                          decoration: BoxDecoration(shape: BoxShape.circle, border: Border.all(color: ink, width: 4)),
                          padding: const EdgeInsets.all(5),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            // Photo: a full disc. Video: a smaller disc. Recording: a square.
                            margin: EdgeInsets.all(_recording ? 16 : (_video ? 9 : 0)),
                            decoration: BoxDecoration(
                              // Video (and recording) red, photo ink — as in the phone's camera.
                              color: _video ? recordRed(context) : ink,
                              borderRadius: BorderRadius.circular(_recording ? 6 : 40),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Spacer(),
                    SizedBox.square(
                      dimension: Ui.bar,
                      child: (view?.canFlip ?? false) && !_recording
                          ? Center(
                              child: GlassButton(
                                icon: Icons.cameraswitch_rounded,
                                tooltip: l.flipCamera,
                                size: Ui.bar,
                                onTap: () => _view.currentState?.flip(),
                              ),
                            )
                          : null,
                    ),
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

/// The live preview and what it saves.
///
/// Photos are taken by the camera itself (`takePicture`), at the sensor's full size with
/// its focus and exposure: the JPEG lands in the app's private temporary folder and is
/// encrypted into the vault and deleted at once, as a video is (owner 2026-11-19: shots
/// taken from the preview were soft, about a 2-megapixel frame). A Top secret vault keeps
/// the old way, where no file is ever written in the clear: the next frame of the preview
/// stream (memory), which Rust encodes and encrypts. Video always records to a file in
/// the app's private cache, encrypted into the vault and deleted as soon as recording
/// stops (and before the vault locks). Tap focuses there; two fingers zoom.
class CameraView extends StatefulWidget {
  const CameraView({
    super.key,
    required this.onSaved,
    this.video = false,
    this.tagId,
    this.onRecordingChanged,
    this.onChanged,
  });

  /// For the mockup renders (tool/mockup.sh): a still image instead of the camera.
  static Widget? debugPreview;
  /// For the mockup renders: a last shot to show in the corner.
  static (rust.ItemInfo, Uint8List)? debugLast;
  /// For the mockup renders: a zoom and a focus point, as if just set.
  static (double, Offset)? debugZoomFocus;

  final bool video;
  final String? tagId;
  final ValueChanged<bool>? onRecordingChanged;
  /// The last shot or the cameras changed: the screen redraws its controls.
  final VoidCallback? onChanged;

  /// A photo was encrypted into the vault.
  final void Function(rust.ItemInfo item) onSaved;
  @override
  State<CameraView> createState() => CameraViewState();
}

class CameraViewState extends State<CameraView> with VaultLockAware {
  CameraController? _controller;
  List<CameraDescription> _cameras = const [];
  int _camera = 0;
  bool _failed = false;
  /// Why the camera did not start, for the code under the message.
  Object _failure = 'no-camera';
  bool _wantShot = false;
  bool _saving = false;
  bool _flash = false;
  rust.ItemInfo? _last;
  Uint8List? _lastThumbnail;
  bool _recording = false;
  double _zoom = 1, _minZoom = 1, _maxZoom = 1, _zoomAtStart = 1;
  /// Where focus was last tapped, shown for a moment.
  Offset? _focusAt;
  Timer? _focusFade;
  /// Top secret: photos come from the preview stream, never a file ([CameraView]).
  bool get _fromStream => TopSecretMode.on;
  /// Set when recording starts (the context may be gone when it is saved on lock).
  String? _videoName;

  bool get ready => _controller != null && !_saving;
  rust.ItemInfo? get lastShot => _last;
  Uint8List? get lastThumbnail => _lastThumbnail;
  bool get canFlip => _cameras.length > 1 || CameraView.debugPreview != null;

  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _start();
    // The screen draws flip / last shot from this state: tell it once it exists.
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.onChanged?.call());
  }

  Future<void> _start() async {
    if (CameraView.debugPreview != null) {
      _last = CameraView.debugLast?.$1;
      _lastThumbnail = CameraView.debugLast?.$2;
      if (CameraView.debugZoomFocus case (final z, final at)?) {
        _zoom = z;
        _maxZoom = 10;
        _focusAt = at;
      }
      return;
    }
    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
        final back = _cameras.indexWhere((c) => c.lensDirection == CameraLensDirection.back);
        _camera = back < 0 ? 0 : back;
      }
      final c = CameraController(
        _cameras[_camera],
        // A photo the camera takes itself: its full size. The stream (Top secret) and
        // video stay at 1080p: a full-size frame thirty times a second is too much.
        widget.video || _fromStream ? ResolutionPreset.veryHigh : ResolutionPreset.max,
        enableAudio: widget.video,
        imageFormatGroup: Device.iOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420,
      );
      await c.initialize();
      await c.lockCaptureOrientation(DeviceOrientation.portraitUp);
      if (_fromStream && !widget.video) await c.startImageStream(_onFrame);
      try {
        _minZoom = await c.getMinZoomLevel();
        _maxZoom = math.min(await c.getMaxZoomLevel(), 10);
      } catch (_) {
        _minZoom = _maxZoom = 1;
      }
      _zoom = _minZoom;
      if (!mounted || vaultLock.locked) {
        await _stop(c);
        return;
      }
      setState(() => _controller = c);
      widget.onChanged?.call();
    } catch (e) {
      if (mounted) {
        setState(() {
          _failed = true;
          _failure = e;
        });
      }
    }
  }

  static Future<void> _stop(CameraController c) async {
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
    } catch (_) {}
    await c.dispose();
  }

  @override
  void didUpdateWidget(CameraView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Video needs the microphone on the controller: start it again with audio.
    if (oldWidget.video != widget.video && !_recording) _restart();
  }

  Future<void> _restart() async {
    final old = _controller;
    setState(() => _controller = null);
    if (old != null) await _stop(old);
    await _start();
  }

  /// Switch between the back and front camera.
  Future<void> flip() async {
    if (_cameras.length < 2 || _saving || _recording) return;
    final old = _controller;
    setState(() {
      _controller = null;
      _camera = (_camera + 1) % _cameras.length;
    });
    if (old != null) await _stop(old);
    await _start();
  }

  @override
  void dispose() {
    _focusFade?.cancel();
    final c = _controller;
    _controller = null;
    if (_recording && c != null) {
      unawaited(_finishVideo(c).whenComplete(() => _stop(c)));
    } else if (c != null) {
      _stop(c);
    }
    LockGuard.forgetOnLock(_saveBeforeLock);
    SystemChrome.setPreferredOrientations([]);
    super.dispose();
  }

  /// The shutter: a photo, or start / stop a video.
  void shoot() {
    if (widget.video) {
      _recording ? _stopVideo() : _startVideo();
      return;
    }
    final c = _controller;
    if (_saving || c == null) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _wantShot = _fromStream;
      _saving = true;
      _flash = true;
    });
    if (!_fromStream) unawaited(_takePhoto(c));
    Future<void>.delayed(const Duration(milliseconds: 120), () {
      if (mounted) setState(() => _flash = false);
    });
  }

  /// The video is being saved for the lock: the camera lets go after, not before.
  bool _savingForLock = false;

  Future<void> _saveBeforeLock() async {
    final c = _controller;
    if (_recording && c != null) {
      _savingForLock = true;
      LockGuard.filesSaving++;
      try {
        await _finishVideo(c);
      } finally {
        LockGuard.filesSaving--;
        _savingForLock = false;
      }
    }
    if (mounted && vaultLock.locked) _release();
  }

  /// The screen stays under the lock; the camera itself lets go (a recording is saved
  /// first, by [_saveBeforeLock]) and starts again when the vault opens.
  @override
  void vaultLocking() {
    if (_wantShot) {
      _wantShot = false;
      _saving = false;
    }
    if (!_recording && !_savingForLock) _release();
  }

  @override
  void vaultUnlocked() {
    if (_controller == null && !_failed && CameraView.debugPreview == null) _start();
  }

  void _release() {
    final c = _controller;
    if (c == null) return;
    setState(() => _controller = null);
    widget.onChanged?.call();
    _stop(c);
  }

  Future<void> _startVideo() async {
    final c = _controller;
    if (c == null || _saving) return;
    final l = AppLocalizations.of(context);
    final failed = l.videoSaveFailed;
    try {
      if (c.value.isStreamingImages) await c.stopImageStream();
      // The screen stays upright, but a video is made the way the phone is held: held
      // sideways, it plays wide (owner 2026-10-29: it came out tall).
      await c.lockCaptureOrientation(c.value.deviceOrientation);
      await c.startVideoRecording();
      _videoName = captureName(DateTime.now(), '.mp4');
      HapticFeedback.mediumImpact();
      LockGuard.saveOnLock(_saveBeforeLock);
      setState(() => _recording = true);
      widget.onRecordingChanged?.call(true);
    } catch (e) {
      _snack(withCode(l, failed, e));
    }
  }

  Future<void> _stopVideo() async {
    final c = _controller;
    if (c == null || !_recording) return;
    HapticFeedback.mediumImpact();
    setState(() => _saving = true);
    // What went wrong is said there, by its own name, and a video that could not be
    // encrypted is kept while the person chooses.
    final item = await _finishVideo(c, ask: true);
    if (!mounted) return;
    if (item != null && TopSecretMode.on) {
      // Top secret: nothing of the video is shown; it is named at once (ADR 0005).
      await nameNewItem(context, item);
      if (!mounted) return;
      widget.onChanged?.call();
      widget.onSaved(item);
    } else if (item != null) {
      final thumbnail = await rust.itemThumbnail(id: item.id).catchError((_) => Uint8List(0));
      if (!mounted) return;
      setState(() {
        _last = item;
        _lastThumbnail = thumbnail.isEmpty ? null : thumbnail;
      });
      widget.onChanged?.call();
      widget.onSaved(item);
    }
    setState(() => _saving = false);
    try {
      await c.lockCaptureOrientation(DeviceOrientation.portraitUp);
    } catch (_) {}
  }

  /// Stop the recording, encrypt it into the vault, delete the plain file. A failure is
  /// told here, by its own name (it used to be one fixed code, whatever went wrong).
  /// [ask]: the person stopped it and is there to answer, so a video that cannot be
  /// encrypted (no space left) is kept while a card offers Try Again or Discard
  /// ([retryOrDiscardTake]); it was deleted with the error before. Without [ask] (the
  /// vault is locking, the page is going) the plain file cannot stay: it goes.
  Future<rust.ItemInfo?> _finishVideo(CameraController c, {bool ask = false}) async {
    if (!_recording) return null;
    _recording = false;
    LockGuard.forgetOnLock(_saveBeforeLock);
    widget.onRecordingChanged?.call(false);
    final tagId = widget.tagId;
    XFile? file;
    rust.ItemInfo? item;
    // Runs again on Try Again: what went in the first time is not added twice.
    Future<void> save() async {
      final added = item ??= (await importFiles([file!], photos: true)).firstOrNull;
      if (added == null) throw 'save-video';
      if (tagId != null) await rust.setTag(itemIds: [added.id], tagId: tagId, tagged: true);
    }

    var kept = false;
    try {
      file = await c.stopVideoRecording();
      // The file itself takes the name: on a phone XFile's `name` is only the path's last
      // part (the camera's made-up one), whatever is passed (owner 2026-10-28: a video
      // made here showed a long code as its name).
      final recorded = File(file.path);
      final named = recorded.renameSync('${recorded.parent.path}${Platform.pathSeparator}${_videoName ?? 'Video.mp4'}');
      file = XFile(named.path, mimeType: 'video/mp4');
      await save();
      return item;
    } catch (e) {
      final path = file?.path;
      if (ask && mounted && path != null && File(path).existsSync()) {
        kept = true; // the card deletes it, saved or discarded
        final saved = await retryOrDiscardTake(context,
            path: path, error: e, sentence: AppLocalizations.of(context).videoSaveFailed, save: save);
        return saved ? item : null;
      }
      if (mounted) {
        final l = AppLocalizations.of(context);
        _snack(e is rust.VaultError ? vaultErrorText(l, e) : withCode(l, l.videoSaveFailed, e));
      }
      return null;
    } finally {
      if (!kept && file != null) {
        try {
          File(file.path).deleteSync();
        } catch (_) {}
      }
    }
  }

  Future<void> _onFrame(CameraImage image) async {
    if (!_wantShot) return;
    _wantShot = false;
    final l = AppLocalizations.of(context);
    try {
      final frame = rust.CameraFrame(
        width: image.width,
        height: image.height,
        format: Device.iOS ? rust.FrameFormat.bgra8888 : rust.FrameFormat.yuv420,
        // Copy now: the plugin reuses these buffers for the next frame.
        planes: [
          for (final p in image.planes)
            rust.FramePlane(
              bytes: Uint8List.fromList(p.bytes),
              bytesPerRow: p.bytesPerRow,
              bytesPerPixel: p.bytesPerPixel ?? 1,
            ),
        ],
        rotation: _rotationFor(image),
      );
      final item = await rust.addPhoto(
          frame: frame, name: captureName(DateTime.now(), '.jpg'), createdMs: nowMs());
      await _photoSaved(item);
    } on rust.VaultError catch (e) {
      _snack(vaultErrorText(l, e));
    } catch (e) {
      _snack(withCode(l, l.photoSaveFailed, e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// A photo by the camera itself: the JPEG it wrote is encrypted into the vault, then
  /// deleted whatever happened (a crash in between: [clearTemp] at the next start).
  Future<void> _takePhoto(CameraController c) async {
    final l = AppLocalizations.of(context);
    final name = captureName(DateTime.now(), '.jpg');
    String? path;
    try {
      final shot = File((await c.takePicture()).path);
      path = shot.path;
      // The file takes the name, as a video's does ([_finishVideo]).
      path = shot.renameSync('${shot.parent.path}${Platform.pathSeparator}$name').path;
      final item = (await importFiles([XFile(path, mimeType: 'image/jpeg')], photos: true)).firstOrNull;
      if (item == null) throw 'save-photo';
      await _photoSaved(item);
    } on rust.VaultError catch (e) {
      if (!vaultLock.locked) _snack(vaultErrorText(l, e));
    } catch (e) {
      // Locked mid-shot: the camera was let go; nothing to say over the lock screen.
      if (!vaultLock.locked) _snack(withCode(l, l.photoSaveFailed, e));
    } finally {
      if (path != null) {
        try {
          File(path).deleteSync();
        } catch (_) {} // already gone with the import
      }
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Tag it, then show it in the corner (or, Top secret, name it at once).
  Future<void> _photoSaved(rust.ItemInfo item) async {
    final tagId = widget.tagId;
    if (tagId != null) await rust.setTag(itemIds: [item.id], tagId: tagId, tagged: true);
    // Top secret: no thumbnail, nothing shown of the shot; it is named at once so it
    // can be found without opening it (ADR 0005).
    if (TopSecretMode.on) {
      if (!mounted) return;
      await nameNewItem(context, item);
      if (!mounted) return;
      widget.onChanged?.call();
      widget.onSaved(item);
      return;
    }
    final thumbnail = await rust.itemThumbnail(id: item.id);
    if (!mounted) return;
    setState(() {
      _last = item;
      _lastThumbnail = thumbnail;
    });
    widget.onChanged?.call();
    widget.onSaved(item);
  }

  /// Tap: focus and exposure on that spot of the preview, which is drawn to cover the
  /// view (cropped), so the spot is measured on the whole preview.
  void _focusOn(Offset at, Size view) {
    final c = _controller;
    if (c == null) return;
    final pw = c.value.previewSize?.height ?? 1080, ph = c.value.previewSize?.width ?? 1920;
    final s = math.max(view.width / pw, view.height / ph);
    final point = Offset(
      ((at.dx - (view.width - pw * s) / 2) / (pw * s)).clamp(0.0, 1.0),
      ((at.dy - (view.height - ph * s) / 2) / (ph * s)).clamp(0.0, 1.0),
    );
    try {
      if (c.value.focusPointSupported) unawaited(c.setFocusPoint(point).catchError((_) {}));
      if (c.value.exposurePointSupported) unawaited(c.setExposurePoint(point).catchError((_) {}));
    } catch (_) {}
    HapticFeedback.selectionClick();
    _focusFade?.cancel();
    setState(() => _focusAt = at);
    _focusFade = Timer(const Duration(milliseconds: 1100), () {
      if (mounted) setState(() => _focusAt = null);
    });
  }

  void _zoomTo(double z) {
    final c = _controller;
    final next = z.clamp(_minZoom, _maxZoom);
    if (c == null || next == _zoom) return;
    setState(() => _zoom = next);
    c.setZoomLevel(next).catchError((_) {});
  }

  /// The UI is held in portrait. A landscape frame is the sensor's native layout and
  /// needs turning: by the sensor's mounting angle on Android, a quarter turn on iOS.
  int _rotationFor(CameraImage image) {
    if (image.width <= image.height) return 0;
    if (Device.iOS) return 90;
    return _controller?.description.sensorOrientation ?? 90;
  }

  void _snack(String text) {
    if (!mounted) return;
    showToast(context, text);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final c = _controller;
    final still = CameraView.debugPreview;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (still != null)
            still
          else
            Center(
              child: _failed
                  ? Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        withCode(l, l.cameraUnavailable, _failure),
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white, height: 1.5),
                      ),
                    )
                  : c == null
                      ? const CircularProgressIndicator(color: Colors.white)
                      : LayoutBuilder(
                          builder: (context, box) => GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTapUp: (d) => _focusOn(d.localPosition, box.biggest),
                            onScaleStart: (_) => _zoomAtStart = _zoom,
                            onScaleUpdate: (d) {
                              if (d.pointerCount >= 2) _zoomTo(_zoomAtStart * d.scale);
                            },
                            child: ClipRect(
                              child: FittedBox(
                                fit: BoxFit.cover,
                                child: SizedBox(
                                  width: c.value.previewSize?.height ?? 1080,
                                  height: c.value.previewSize?.width ?? 1920,
                                  child: CameraPreview(c),
                                ),
                              ),
                            ),
                          ),
                        ),
            ),
          if (_focusAt case final at?)
            Positioned(
              key: const ValueKey('camera-focus'),
              left: at.dx - 36,
              top: at.dy - 36,
              child: IgnorePointer(
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white.withValues(alpha: .9), width: 1.5),
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
          // The zoom, once it is not the widest: tap goes back to it.
          if (_zoom > _minZoom + .05)
            Positioned(
              top: 14,
              left: 0,
              right: 0,
              child: Center(
                child: GestureDetector(
                  key: const ValueKey('camera-zoom'),
                  onTap: () => _zoomTo(_minZoom),
                  child: GlassPill(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Text(
                        '${_zoom.toStringAsFixed(1)}×',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600,
                            fontSize: CsType.subhead, fontFeatures: [FontFeature.tabularFigures()]),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: _flash ? 0.7 : 0,
              duration: const Duration(milliseconds: 90),
              child: const ColoredBox(color: Colors.white),
            ),
          ),
        ],
      ),
    );
  }
}
