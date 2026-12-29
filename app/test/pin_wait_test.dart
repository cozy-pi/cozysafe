// Wrong-PIN waits (owner 2026-10-26): moving the phone's date cannot shorten them, and
// the PIN goes after 10 wrong tries in a row.

import 'dart:collection';

import 'package:cozysafe/secret_key_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Duration mono;
  late DateTime wall;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    mono = Duration.zero;
    wall = DateTime(2026, 10, 27, 9);
    TryWait.monotonic = () => mono;
    TryWait.wall = () => wall;
  });

  Future<Duration?> left() async => (await PinStore.waitUntil())?.difference(wall);

  Future<void> fail(int times) async {
    for (var i = 0; i < times; i++) {
      await PinStore.addFail();
    }
  }

  test('the fifth wrong PIN waits a minute, which passes with time', () async {
    await fail(5);
    expect(await left(), const Duration(minutes: 1));
    mono += const Duration(seconds: 40);
    wall = wall.add(const Duration(seconds: 40));
    expect(await left(), const Duration(seconds: 20));
    mono += const Duration(seconds: 25);
    wall = wall.add(const Duration(seconds: 25));
    expect(await left(), isNull);
  });

  test('moving the date forward does not shorten the wait', () async {
    await fail(6); // 5 minutes
    wall = wall.add(const Duration(days: 1));
    mono += const Duration(seconds: 10);
    expect(await left(), const Duration(minutes: 5) - const Duration(seconds: 10));
  });

  test('moving the date back does not lengthen it either', () async {
    await fail(5);
    wall = wall.subtract(const Duration(hours: 3));
    mono += const Duration(seconds: 30);
    expect(await left(), Duration.zero + const Duration(seconds: 60));
    // Only once both clocks moved on does time count.
    wall = wall.add(const Duration(seconds: 30));
    mono += const Duration(seconds: 30);
    expect(await left(), const Duration(seconds: 30));
  });

  test('a right PIN clears the wait; the wipe count is ten', () async {
    await fail(7);
    expect(await left(), isNotNull);
    await PinStore.resetFails();
    expect(await left(), isNull);
    expect(PinStore.wipeAt, 10);
  });

  test('wiping removes the PIN files and starts the count again', () async {
    await fail(10);
    String? forgot;
    await PinStore.wipe('/lib', ({required String dir}) async => forgot = dir);
    expect(forgot, '/lib');
    expect(await PinStore.fails(), 0);
    expect(await left(), isNull);
  });

  test('with no vault on the phone, old wrong tries are forgotten (reinstall)', () async {
    for (var i = 0; i < 12; i++) {
      await PinStore.addPasswordFail();
    }
    await fail(6);
    expect(await PinStore.passwordWaitUntil(), isNotNull);
    expect(await left(), isNotNull);
    await PinStore.forgetTriesWithoutVaults();
    expect(await PinStore.passwordWaitUntil(), isNull);
    expect(await left(), isNull);
    expect(await PinStore.fails(), 0);
    // The count starts again from nothing: the next miss is free.
    expect(await PinStore.addPasswordFail(), Duration.zero);
  });

  group('whose opening forgives wrong passwords', () {
    const store = FlutterSecureStorage();
    var here = <String>[];
    final real = PinStore.vaultsHere;
    setUp(() => PinStore.vaultsHere = () => here);
    tearDown(() => PinStore.vaultsHere = real);

    Future<void> guess(int times) async {
      for (var i = 0; i < times; i++) {
        await PinStore.addPasswordFail();
      }
    }

    Future<String?> count() => store.read(key: 'password-fails');
    void pass(Duration time) {
      mono += time;
      wall = wall.add(time);
    }

    test('the vault that was here does; one brought later only once an hour', () async {
      here = ['mine'];
      await PinStore.vouch();
      here = ['mine', 'theirs'];
      await PinStore.vouch(); // nothing new is taken in by looking
      await guess(9);
      await PinStore.opened('theirs');
      expect(await count(), '0', reason: 'a vault used every day with its password must not be locked out');
      await guess(9);
      await PinStore.opened('theirs');
      expect(await count(), '9', reason: 'not a second time within the hour');
      await guess(1);
      expect(await PinStore.passwordWaitUntil(), isNotNull);
      await PinStore.opened('theirs');
      expect(await PinStore.passwordWaitUntil(), isNotNull);
      // The owner's own vault opened: all forgotten, and the other one is known now.
      await PinStore.opened('mine');
      expect(await count(), '0');
      await guess(3);
      await PinStore.opened('theirs');
      expect(await count(), '0');
    });

    test('an hour of use later it forgives again; the date moved on does not', () async {
      here = ['mine'];
      await PinStore.vouch();
      here = ['mine', 'theirs'];
      await PinStore.opened('theirs');
      await guess(4);
      wall = wall.add(const Duration(days: 1));
      await PinStore.opened('theirs');
      expect(await count(), '4');
      pass(const Duration(minutes: 61));
      await PinStore.opened('theirs');
      expect(await count(), '0');
    });

    test('Face ID opening forgives, whichever vault it opens', () async {
      here = ['mine'];
      await PinStore.vouch();
      here = ['mine', 'other'];
      await PinStore.opened('other');
      await guess(9);
      await PinStore.opened('other', owner: true);
      expect(await count(), '0');
    });

    test('from before this rule, or the known vault deleted: the ones here are the owner\'s', () async {
      here = ['a', 'b'];
      await guess(5);
      await PinStore.opened('b');
      expect(await count(), '0');
      here = ['c'];
      await guess(5);
      await PinStore.opened('c');
      expect(await count(), '0');
    });
  });

  test('a keystore that cannot be read never lowers the count', () async {
    final store = _Flaky({'password-fails': '9', 'pin-fails': '4'});
    FlutterSecureStorage.setMockInitialValues(store);
    store.broken = true;
    expect(await PinStore.addPasswordFail(), Duration.zero);
    await PinStore.addFail();
    expect(store.data, {'password-fails': '9', 'pin-fails': '4'});
    store.broken = false;
    // The miss made meanwhile is added to the next one.
    expect(await PinStore.addPasswordFail(), greaterThan(Duration.zero));
    expect(store.data['password-fails'], '11');
    await PinStore.addFail();
    expect(store.data['pin-fails'], '6');
    // And a wait under way is kept while it cannot be read.
    store.broken = true;
    expect(await PinStore.passwordWaitUntil(), isNotNull);
  });
}

/// The keystore's entries; none can be read or written while [broken].
class _Flaky extends MapBase<String, String> {
  _Flaky(this.data);
  final Map<String, String> data;
  bool broken = false;
  Map<String, String> get _in => broken ? throw StateError('keystore') : data;
  @override
  String? operator [](Object? key) => _in[key];
  @override
  void operator []=(String key, String value) => _in[key] = value;
  @override
  void clear() => _in.clear();
  @override
  Iterable<String> get keys => _in.keys;
  @override
  String? remove(Object? key) => _in.remove(key);
}
