import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'platform.dart';

/// Where the app keeps its libraries and preferences ("support").
///
/// On iOS that is a folder in the App Group shared with the AutoFill extension
/// (app/ios/AutoFill, 2026-12-21), which cannot see the app's own container: the
/// extension opens a vault from the same files, with the Face ID key both share. Every
/// other system keeps the app's Application Support folder.
abstract final class AppPaths {
  static const _device = MethodChannel('cozysafe/device');

  /// The marker written once everything is in the group folder.
  static const _moved = '.moved-from-app';

  /// Tests: stands in for the App Group folder (null: none).
  static String? debugGroupDir;

  /// The App Group in use on iOS (its id doubles as the Keychain group the extension
  /// reads the Face ID key from); null elsewhere or when this build has none.
  static String? groupId;

  /// The support folder, moving the app's files into the App Group the first time on
  /// iOS. Anything wrong (no group in this build, a move that fails) keeps the app's own
  /// folder, with every file back where it was: the app works as before, without filling.
  static Future<String> support() async {
    final own = (await getApplicationSupportDirectory()).path;
    if (!Device.iOS && debugGroupDir == null) return own;
    String? group = debugGroupDir;
    String? id;
    if (group == null) {
      try {
        final r = await _device.invokeMapMethod<String, String>('group');
        group = r?['dir'];
        id = r?['id'];
      } catch (_) {}
    }
    if (group == null || group.isEmpty) return own;
    final use = moveInto(own, '$group${Platform.pathSeparator}support');
    if (use != own) groupId = id;
    return use;
  }

  /// Move what [from] holds into [to], once; returns the folder to use. Each item is
  /// renamed (same volume: nothing is copied, a crash leaves each item whole on one
  /// side). A failure puts back what was moved and keeps [from].
  static String moveInto(String from, String to) {
    final sep = Platform.pathSeparator;
    final target = Directory(to);
    final marker = File('$to$sep$_moved');
    if (marker.existsSync()) return to;
    final moved = <(String, String)>[];
    try {
      target.createSync(recursive: true);
      final source = Directory(from);
      if (source.existsSync()) {
        for (final e in source.listSync(followLinks: false)) {
          final name = e.path.substring(e.path.lastIndexOf(sep) + 1);
          final dest = '$to$sep$name';
          // Left by an earlier try that stopped half-way: that one is the copy in use.
          final there = FileSystemEntity.typeSync(dest, followLinks: false) != FileSystemEntityType.notFound;
          if (there) continue;
          e.renameSync(dest);
          moved.add((dest, e.path));
        }
      }
      marker.writeAsStringSync('');
      return to;
    } catch (_) {
      for (final (now, was) in moved.reversed) {
        try {
          FileSystemEntity.typeSync(now) == FileSystemEntityType.directory
              ? Directory(now).renameSync(was)
              : File(now).renameSync(was);
        } catch (_) {}
      }
      return from;
    }
  }
}
