import 'dart:io';

import 'package:cozysafe/app_paths.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('paths'));
  tearDown(() => root.deleteSync(recursive: true));

  String p(String rel) => '${root.path}/$rel';

  test('moves every file and folder into the group once', () {
    Directory(p('own/library/v1')).createSync(recursive: true);
    File(p('own/library/v1/vault.db')).writeAsStringSync('db');
    File(p('own/autofill-save')).writeAsStringSync('0');
    expect(AppPaths.moveInto(p('own'), p('group/support')), p('group/support'));
    expect(File(p('group/support/library/v1/vault.db')).readAsStringSync(), 'db');
    expect(File(p('group/support/autofill-save')).readAsStringSync(), '0');
    expect(Directory(p('own')).listSync(), isEmpty);
    // Done once: a file the system puts back in the old folder later stays there.
    File(p('own/late')).writeAsStringSync('x');
    expect(AppPaths.moveInto(p('own'), p('group/support')), p('group/support'));
    expect(File(p('own/late')).existsSync(), isTrue);
  });

  test('a move stopped half-way goes on, keeping what already moved', () {
    Directory(p('group/support/library')).createSync(recursive: true);
    File(p('group/support/library/moved')).writeAsStringSync('new');
    Directory(p('own/library')).createSync(recursive: true);
    File(p('own/prefs')).writeAsStringSync('p');
    expect(AppPaths.moveInto(p('own'), p('group/support')), p('group/support'));
    expect(File(p('group/support/library/moved')).readAsStringSync(), 'new');
    expect(File(p('group/support/prefs')).readAsStringSync(), 'p');
  });

  test('nothing to move: the group folder is used from the start', () {
    expect(AppPaths.moveInto(p('none'), p('group/support')), p('group/support'));
    expect(Directory(p('group/support')).existsSync(), isTrue);
  });

  test('a group folder that cannot be made keeps the app folder, untouched', () {
    File(p('own/prefs')).createSync(recursive: true);
    File(p('blocked')).writeAsStringSync('a file where the folder should go');
    expect(AppPaths.moveInto(p('own'), p('blocked/support')), p('own'));
    expect(File(p('own/prefs')).existsSync(), isTrue);
  });
}
