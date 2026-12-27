import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/wake/ring_main.dart' show readTarget;
import 'package:schritt/notify/planner.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/wake/wake.dart';

import 'fakes.dart';

// Mittwoch, 09:30 in Berlin; der nächste Wecker um 06:30 ist Donnerstag 05:30 UTC
final wednesday = DateTime.utc(2026, 12, 9, 8, 30);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late FakeNotifier notifier;
  late FakeWaker waker;
  late FakeVision vision;
  late Directory dir;
  late Replanner replanner;
  late DateTime now;
  var photos = 0;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    now = wednesday;
    photos = 0;
    dir = await Directory.systemTemp.createTemp('schritt_wake');
    db = await bareDb(dir: dir);
    notifier = FakeNotifier();
    waker = FakeWaker();
    vision = FakeVision();
    replanner = Replanner(db, notifier, FakeCalendars(), waker: waker, vision: vision, dir: dir, now: () => now);
  });
  tearDown(() async {
    replanner.dispose();
    await db.close();
    await dir.delete(recursive: true);
  });

  // jedes Vorschaubild sind drei fortlaufende Bytes, FakeVision macht daraus das Embedding
  Future<RefDraft> photo({String model = 'mnv2-1', Float32List? embedding}) async {
    final id = newId();
    final path = 'wake/thumbs/$id.jpg';
    final bytes = Uint8List.fromList([for (var i = 0; i < 3; i++) photos++ % 256]);
    await File('${dir.path}/$path').create(recursive: true).then((f) => f.writeAsBytes(bytes));
    return RefDraft(
      id: id,
      thumbPath: path,
      embedding: embedding ?? Float32List.fromList([for (final b in bytes) b.toDouble()]),
      model: model,
    );
  }

  Future<String> target(String name, {int refs = 3, String model = 'mnv2-1', Float32List? embedding}) async =>
      db.saveTarget(
        name: name,
        refs: [for (var i = 0; i < refs; i++) await photo(model: model, embedding: embedding)],
        threshold: 0.7,
      );

  Future<String> alarm(String targetId, {int at = 6 * 60 + 30, bool on = true, bool shuffle = false}) => db.saveAlarm(
    AlarmsCompanion(
      timeMin: Value(at),
      weekdays: const Value(127),
      targetId: Value(targetId),
      on: Value(on),
      shuffle: Value(shuffle),
    ),
  );

  Map<String, dynamic> targetsJson() =>
      jsonDecode(File('${dir.path}/wake/targets.json').readAsStringSync()) as Map<String, dynamic>;

  Future<bool> wakeOn() async => (await db.prefs()).wakeOn;

  bool thumbThere(String path) => File('${dir.path}/$path').existsSync();

  test('Schalter aus: leerer Klingelplan, leere targets.json', () async {
    await alarm(await target('Kaffeemaschine'));
    await replanner.replan();
    expect(waker.armed.single.first.atMs, DateTime.utc(2026, 12, 10, 5, 30).millisecondsSinceEpoch);
    expect(targetsJson()['targets'], hasLength(1));

    await db.setWakeOn(false);
    await replanner.replan();
    expect(waker.armed, hasLength(2));
    expect(waker.armed.last, isEmpty);
    expect(targetsJson()['targets'], isEmpty);
  });

  test('eine Reihe ist ein Termin mit Anzahl und Abstand, alte Wecker bleiben einzeln', () async {
    final coffee = await target('Kaffeemaschine');
    await alarm(coffee, at: 7 * 60);
    final series = await alarm(coffee);
    await db.saveAlarm(AlarmsCompanion(id: Value(series), count: const Value(4), gapMin: const Value(10)));
    await replanner.replan();
    final plan = [for (final s in waker.armed.single.take(2)) (s.alarmId == series, s.atMs, s.count, s.gapMin)];
    expect(plan, [
      (true, DateTime.utc(2026, 12, 10, 5, 30).millisecondsSinceEpoch, 4, 10),
      (false, DateTime.utc(2026, 12, 10, 6).millisecondsSinceEpoch, 1, 5),
    ]);
    // nur der Abstand geändert: das muss Kotlin auch erfahren
    await db.saveAlarm(AlarmsCompanion(id: Value(series), gapMin: const Value(5)));
    await replanner.replan();
    expect(waker.armed.last.first.gapMin, 5);
  });

  test('ohne Tagesziel wird der Wecker trotzdem gestellt', () async {
    await alarm(await target('Kaffeemaschine'));
    await replanner.replan();
    expect(await db.firstDay(), isNull);
    expect(waker.armed.single, isNotEmpty);
  });

  test('wirft das Planen der Pings, steht der Wecker trotzdem', () async {
    await db.setGoal(1, '2026-12-01');
    await db.saveTask(
      const TasksCompanion(
        title: Value('Lüften'),
        repeatKind: Value(RepeatKind.daily),
        startDay: Value('2026-12-01'),
        reminderLevel: Value(Reminder.persistent),
      ),
      [],
    );
    await alarm(await target('Kaffeemaschine'));
    notifier.failCancel = true;
    await expectLater(replanner.replan(), throwsStateError);
    expect(waker.armed.single, isNotEmpty);
  });

  test('targets.json: nur Gegenstände aktiver Wecker, von den Fotos nur die Pfade', () async {
    final coffee = await target('Kaffeemaschine');
    await alarm(coffee);
    await alarm(await target('Kühlschrank'), on: false);
    await db.deleteAlarm(await alarm(await target('Waschbecken')));
    await replanner.replan();

    final json = targetsJson();
    expect(json['model'], 'mnv2-1');
    final targets = json['targets'] as List;
    expect(targets, hasLength(1));
    final t = targets.single as Map<String, dynamic>;
    expect(t.keys, unorderedEquals(['id', 'name', 'threshold', 'refs', 'thumbs']));
    expect(t['id'], coffee);
    expect(t['name'], 'Kaffeemaschine');
    expect(t['threshold'], 0.7);
    final refs = t['refs'] as List;
    expect(refs, hasLength(3));
    // f32 little endian, die ersten drei Bytes des ersten Vorschaubilds
    expect(floats(base64Decode(refs.first as String)), [0, 1, 2]);
    expect(t['thumbs'], [
      for (final r in (await db.liveTargets()).firstWhere((l) => l.$1.id == coffee).$2) r.thumbPath,
    ]);
  });

  test('Protokoll erst nach dem Schreiben bestätigt, dieselbe ID zweimal gibt einen Eintrag', () async {
    waker.log.add(
      WakeLogCompanion.insert(
        id: 'k1',
        alarmId: 'debug',
        startedAt: DateTime.utc(2026, 12, 9, 5, 30),
        endedAt: DateTime.utc(2026, 12, 9, 5, 36),
        how: RingEnd.escape,
      ),
    );
    waker.dropAcks = true;
    List<WakeLogData>? before;
    waker.onAck = (_) async => before = await db.select(db.wakeLog).get();

    await replanner.replan();
    expect(before!.map((e) => e.id), ['k1']);
    await replanner.replan();

    final rows = await db.select(db.wakeLog).get();
    expect(rows, hasLength(1));
    expect(rows.single.alarmId, 'debug');
    expect(rows.single.how, RingEnd.escape);
    expect(rows.single.endedAt.toUtc(), DateTime.utc(2026, 12, 9, 5, 36));
    expect(waker.acked, ['k1', 'k1']);
  });

  test('Kotlin kann den alten Klingelplan nicht lesen: die Wecker werden trotzdem gestellt', () async {
    await alarm(await target('Kaffeemaschine'));
    waker.lockedFails = true;
    await replanner.replan();
    expect(waker.armed.single, isNotEmpty);
  });

  test('Gegenstände lassen sich nicht schreiben: gestellt wird trotzdem, beim nächsten Mal auch geschrieben', () async {
    await alarm(await target('Kaffeemaschine'));
    final blocked = Directory('${dir.path}/wake/targets.json.tmp')..createSync(recursive: true);
    await replanner.replan();
    expect(waker.armed.single, isNotEmpty);
    expect(File('${dir.path}/wake/targets.json').existsSync(), isFalse);

    blocked.deleteSync();
    await replanner.replan();
    expect(File('${dir.path}/wake/targets.json').existsSync(), isTrue);
  });

  test('kaputte targets.json während der Sperrfrist hält die Wecker nicht auf', () async {
    final coffee = await target('Kaffeemaschine');
    await alarm(coffee);
    File('${dir.path}/wake/targets.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"model":');
    waker.frozen.add(held('a', coffee, 0));
    await replanner.replan();
    expect(waker.armed.single, isNotEmpty);
  });

  test('nach einem Fehler wird auch derselbe Plan wie davor wieder gestellt', () async {
    final id = await alarm(await target('Kaffeemaschine'));
    await replanner.replan();
    await db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(false)));
    waker.armFails = true;
    await replanner.replan();
    await db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(true)));
    waker.armFails = false;
    await replanner.replan();
    expect(waker.armed, hasLength(2));
    expect(waker.armed.last, isNotEmpty);
  });

  test('scheitert nur das Klingelprotokoll, gilt der Wecker als gestellt', () async {
    await alarm(await target('Kaffeemaschine'));
    waker.logFails = true;
    await replanner.replan();
    expect(waker.armed.single, isNotEmpty);
    expect(wakeFailed.value, isFalse);
  });

  test('wakeFailed gilt, bis das Stellen wieder klappt', () async {
    await alarm(await target('Kaffeemaschine'));
    waker.armFails = true;
    await replanner.replan();
    expect(wakeFailed.value, isTrue);
    waker.armFails = false;
    await replanner.replan();
    expect(wakeFailed.value, isFalse);
  });

  test('fremde Modell-Kennung: aus den Vorschaubildern neu gerechnet, neue Schwelle', () async {
    final coffee = await target('Kaffeemaschine', model: 'mnv1-alt', embedding: Float32List.fromList([9]));
    await alarm(coffee);
    vision.threshold = 0.66;
    await replanner.replan();

    final (t, refs) = (await db.liveTargets()).single;
    expect(t.threshold, closeTo(0.66, 1e-6));
    expect(refs.map((r) => r.model), everyElement('mnv2-1'));
    expect(
      [for (final r in refs) floats(r.embedding)],
      [
        [0, 1, 2],
        [3, 4, 5],
        [6, 7, 8],
      ],
    );
    expect(vision.embedded, hasLength(3));
    expect(targetsJson()['targets'].single['threshold'], closeTo(0.66, 1e-6));

    await replanner.replan();
    expect(vision.embedded, hasLength(3));
  });

  test('fremde Modell-Kennung und ein Vorschaubild fehlt: nur dieser Gegenstand bleibt ohne Foto', () async {
    final coffee = await target('Kaffeemaschine', model: 'mnv1-alt', embedding: Float32List.fromList([9]));
    final brush = await target('Zahnbürste', model: 'mnv1-alt', embedding: Float32List.fromList([9]));
    await alarm(coffee);
    await alarm(brush, at: 7 * 60);
    final (_, refs) = (await db.liveTargets()).firstWhere((t) => t.$1.id == coffee);
    File('${dir.path}/${refs.last.thumbPath}').deleteSync();
    await replanner.replan();

    expect({for (final s in waker.armed.last) s.targetId}, {coffee, brush});
    expect([for (final t in targetsJson()['targets'] as List) (t as Map)['name']], ['Zahnbürste']);
    final kept = {for (final (t, refs) in await db.liveTargets()) t.id: refs.map((r) => r.model).toSet()};
    expect(kept, {
      coffee: {'mnv1-alt'},
      brush: {'mnv2-1'},
    });
  });

  test('saveAlarm schaltet nur ein, wenn es vorher keinen Wecker gab', () async {
    final coffee = await target('Kaffeemaschine');
    expect(await wakeOn(), isFalse);
    final first = await alarm(coffee);
    expect(await wakeOn(), isTrue);

    await db.setWakeOn(false);
    await alarm(coffee, at: 7 * 60);
    await db.saveAlarm(AlarmsCompanion(id: Value(first), timeMin: const Value(6 * 60)));
    expect(await wakeOn(), isFalse);

    for (final a in await db.liveAlarms()) {
      await db.deleteAlarm(a.id);
    }
    await alarm(coffee);
    expect(await wakeOn(), isTrue);
  });

  test('genutzter Gegenstand und weniger als 3 Fotos: WakeRuleError', () async {
    final coffee = await target('Kaffeemaschine');
    await alarm(coffee, on: false);
    await expectLater(
      db.deleteTarget(coffee, model: 'mnv2-1'),
      throwsA(isA<WakeRuleError>().having((e) => e.message, 'message', contains('06:30'))),
    );

    final refs = (await db.liveTargets()).single.$2;
    await expectLater(db.deleteRef(refs.first.id, 0.7), throwsA(isA<WakeRuleError>()));
    expect(thumbThere(refs.first.thumbPath), isTrue);
    await expectLater(
      db.saveTarget(name: 'Kühlschrank', refs: [await photo(), await photo()], threshold: 0.7),
      throwsA(isA<WakeRuleError>()),
    );
    expect(await db.liveTargets(), hasLength(1));
  });

  test('ersetzte, gelöschte Fotos und gelöschte Gegenstände nehmen ihre Vorschaubilder mit', () async {
    final coffee = await target('Kaffeemaschine', refs: 4);
    var refs = (await db.liveTargets()).single.$2;

    await db.deleteRef(refs[0].id, 0.72);
    expect(thumbThere(refs[0].thumbPath), isFalse);
    expect((await db.liveTargets()).single.$1.threshold, 0.72);

    final fresh = await photo();
    await db.replaceRef(refs[1].id, fresh, 0.74);
    expect(thumbThere(refs[1].thumbPath), isFalse);
    expect(thumbThere(fresh.thumbPath), isTrue);
    final (t, left) = (await db.liveTargets()).single;
    expect(t.threshold, 0.74);
    expect(left.map((r) => r.id), unorderedEquals([refs[2].id, refs[3].id, fresh.id]));

    refs = left;
    await db.deleteTarget(coffee, model: 'mnv2-1');
    expect(await db.liveTargets(), isEmpty);
    expect(refs.map((r) => thumbThere(r.thumbPath)), everyElement(isFalse));
  });

  test('unveränderter Klingelplan: targets.json bleibt liegen, gestellt wird trotzdem', () async {
    // nach einer zurückgestellten Uhr fehlt der Termin sonst in Kotlin
    final coffee = await target('Kaffeemaschine');
    await alarm(coffee);
    await replanner.replan();
    final file = File('${dir.path}/wake/targets.json');
    final old = DateTime(2026, 12, 1);
    await file.setLastModified(old);
    now = now.add(const Duration(hours: 2));
    await replanner.replan();
    expect(waker.armed, hasLength(2));
    expect(waker.armed.last, waker.armed.first);
    expect(waker.names.values.toSet(), {'Kaffeemaschine'});
    expect(await file.lastModified(), old);

    await alarm(await target('Kühlschrank'), at: 7 * 60);
    await replanner.replan();
    expect(await file.lastModified(), isNot(old));
  });

  test('lässt sich ein altes Vorschaubild nicht löschen, ist die Änderung trotzdem gespeichert', () async {
    final coffee = await target('Kaffeemaschine', refs: 4);
    final refs = (await db.liveTargets()).single.$2;
    final thumbs = '${dir.path}/wake/thumbs';
    Process.runSync('chmod', ['555', thumbs]);
    addTearDown(() => Process.runSync('chmod', ['755', thumbs]));
    await db.saveTarget(
      id: coffee,
      name: 'Kanne',
      refs: [
        for (final r in refs.skip(1))
          RefDraft(id: r.id, thumbPath: r.thumbPath, embedding: floats(r.embedding), model: r.model),
      ],
      threshold: 0.7,
    );
    final (saved, kept) = (await db.liveTargets()).single;
    expect((saved.name, kept.length), ('Kanne', 3));
    expect(thumbThere(refs.first.thumbPath), isTrue);
    await db.deleteTarget(coffee, model: vision.model);
    expect(await db.liveTargets(), isEmpty);
  });

  group('Eigenes Foto beim Klingeln', () {
    final thursday = DateTime.utc(2026, 12, 10, 5, 30);
    late File file;
    setUp(() => file = File('${dir.path}/wake/targets.json'));

    Future<List<String>> shown(String targetId, DateTime at) async => [
      for (final f in (await readTarget(file, targetId, vision.model, at.millisecondsSinceEpoch))!.photos)
        f.path.substring(dir.path.length + 1),
    ];

    test('gehört zu dem Gegenstand, der für den Termin gewürfelt ist', () async {
      final things = {
        for (final name in ['Kaffeemaschine', 'Zahnbürste', 'Kühlschrank']) await target(name): name,
      };
      await alarm(things.keys.first, shuffle: true);
      await replanner.replan();
      final paths = {
        for (final (t, refs) in await db.liveTargets()) t.id: [for (final r in refs) r.thumbPath],
      };
      final slots = waker.armed.last;
      expect({for (final s in slots) s.targetId}, things.keys.toSet());
      for (final s in slots.take(12)) {
        final at = DateTime.fromMillisecondsSinceEpoch(s.atMs);
        expect(await shown(s.targetId, at), paths[s.targetId]);
        expect(waker.names[s.atMs], things[s.targetId]);
      }
    });

    test('Datei aus Version 16: das nächste Planen trägt die Fotos nach, auch für den gesperrten Termin', () async {
      final coffee = await target('Kaffeemaschine');
      final id = await alarm(coffee);
      await replanner.replan();
      final old = targetsJson();
      for (final t in old['targets'] as List) {
        (t as Map).remove('thumbs');
      }
      await file.writeAsString(jsonEncode(old));
      expect(await shown(coffee, thursday), isEmpty);

      waker.frozen.add(held(id, coffee, thursday.millisecondsSinceEpoch));
      final updated = Replanner(db, notifier, FakeCalendars(), waker: waker, vision: vision, dir: dir, now: () => now);
      addTearDown(updated.dispose);
      await updated.replan();
      final paths = [for (final r in (await db.liveTargets()).single.$2) r.thumbPath];
      expect(await shown(coffee, thursday), paths);
      // dieselbe Fassung steht nicht doppelt da
      expect(targetsJson()['targets'], hasLength(1));
    });

    test('ein Foto ersetzt: der gesperrte Termin zeigt eins, das noch da ist, der nächste die neuen', () async {
      final coffee = await target('Kaffeemaschine');
      final id = await alarm(coffee);
      await replanner.replan();
      waker.frozen.add(held(id, coffee, thursday.millisecondsSinceEpoch));
      final refs = (await db.liveTargets()).single.$2;
      final fresh = await photo();
      await db.replaceRef(refs.first.id, fresh, 0.7);
      await replanner.replan();
      final locked = await shown(coffee, thursday);
      expect(locked.map(thumbThere), [false, true, true]);
      final later = await shown(coffee, thursday.add(const Duration(days: 1)));
      expect(later, contains(fresh.thumbPath));
      expect(later.map(thumbThere), everyElement(isTrue));
    });

    test('Gegenstand gelöscht: sein Foto ist weg und steht nirgends mehr', () async {
      final coffee = await target('Kaffeemaschine');
      final gone = await target('Kühlschrank');
      await alarm(coffee, shuffle: true);
      await replanner.replan();
      final path = (await db.liveTargets()).firstWhere((t) => t.$1.id == gone).$2.first.thumbPath;
      expect(file.readAsStringSync(), contains(path));
      await db.deleteTarget(gone, model: vision.model);
      await replanner.replan();
      expect(thumbThere(path), isFalse);
      expect(file.readAsStringSync(), isNot(contains(path)));
    });

    test('kaputte oder fremde Pfade kosten nur das Foto', () async {
      final coffee = await target('Kaffeemaschine');
      await alarm(coffee);
      await replanner.replan();
      final saved = targetsJson();
      final entry = (saved['targets'] as List).single as Map<String, dynamic>;
      for (final (thumbs, count) in [
        ('kein Array', 0),
        ([null, 7, '../schritt.db', '/etc/hosts', 'wake/thumbs/a-1.jpg'], 1),
      ]) {
        entry['thumbs'] = thumbs;
        await file.writeAsString(jsonEncode(saved));
        final read = (await readTarget(file, coffee, vision.model, thursday.millisecondsSinceEpoch))!;
        expect((read.name, read.refs.length, read.photos.length), ('Kaffeemaschine', 3, count));
      }
    });
  });

  group('Name für die Benachrichtigung', () {
    final thursday = DateTime.utc(2026, 12, 10, 5, 30);

    test('kommt aus der Fassung, die der Klingel-Bildschirm zeigt', () async {
      final coffee = await target('Kaffeemaschine');
      final id = await alarm(coffee);
      await replanner.replan();
      final (thing, refs) = (await db.liveTargets()).single;
      waker.frozen.add(held(id, coffee, thursday.millisecondsSinceEpoch));
      await db.saveTarget(
        id: coffee,
        name: 'Kaffee in der Küche',
        refs: [
          for (final r in refs)
            RefDraft(id: r.id, thumbPath: r.thumbPath, embedding: floats(r.embedding), model: r.model),
        ],
        threshold: thing.threshold,
      );
      await replanner.replan();
      final file = File('${dir.path}/wake/targets.json');
      for (final s in waker.armed.last.take(3)) {
        expect(waker.names[s.atMs], (await readTarget(file, s.targetId, vision.model, s.atMs))!.name);
      }
      expect(waker.names[thursday.millisecondsSinceEpoch], 'Kaffeemaschine');
      expect(waker.names[thursday.add(const Duration(days: 1)).millisecondsSinceEpoch], 'Kaffee in der Küche');
    });

    test('ließ sich targets.json nicht schreiben, steht lieber keiner da', () async {
      await alarm(await target('Kaffeemaschine'));
      await Directory('${dir.path}/wake/targets.json.tmp').create(recursive: true);
      await replanner.replan();
      expect(waker.armed.last, isNotEmpty);
      expect(waker.names.values.toSet(), {null});
    });
  });

  test('Notabschaltung und beendeter Prozess landen im Protokoll', () async {
    for (final (id, how) in [('k1', RingEnd.emergency), ('k2', RingEnd.killed)]) {
      waker.log.add(
        WakeLogCompanion.insert(
          id: id,
          alarmId: 'debug',
          startedAt: DateTime.utc(2026, 12, 9, 5, 30),
          endedAt: DateTime.utc(2026, 12, 9, 5, 30),
          how: how,
        ),
      );
    }
    await replanner.replan();
    final rows = await db.select(db.wakeLog).get();
    expect({for (final r in rows) r.id: r.how}, {'k1': RingEnd.emergency, 'k2': RingEnd.killed});
    expect(waker.log, isEmpty);
  });

  group('Sperrfrist', () {
    // der erste Termin, Donnerstag 06:30 in Berlin
    final thursday = DateTime.utc(2026, 12, 10, 5, 30);
    late String coffee;
    late String first;
    late Map<String, dynamic> armed;

    List<Map<String, dynamic>> entries(String id) =>
        (targetsJson()['targets'] as List).cast<Map<String, dynamic>>().where((t) => t['id'] == id).toList();

    // was ringMain für einen Wecker liest, der zu dieser Zeit anfängt
    Map<String, Object?>? ringsWith(String id, DateTime at) =>
        pickTarget((targetsJson()['targets'] as List).cast<Map<String, Object?>>(), id, at.millisecondsSinceEpoch);

    setUp(() async {
      coffee = await target('Kaffeemaschine');
      first = await alarm(coffee);
      await replanner.replan();
      armed = entries(coffee).single;
      waker.frozen.add(held(first, coffee, thursday.millisecondsSinceEpoch));
    });

    test('neue Fotos gelten erst nach dem gesperrten Termin', () async {
      final refs = (await db.liveTargets()).single.$2;
      await db.replaceRef(refs.first.id, await photo(), 0.75);
      await replanner.replan();
      expect(entries(coffee), hasLength(2));
      final old = {...armed, 'until': thursday.millisecondsSinceEpoch};
      expect(ringsWith(coffee, thursday), old);
      // der Dienst startet ein paar Sekunden nach dem Termin
      expect(ringsWith(coffee, thursday.add(const Duration(seconds: 20))), old);
      expect(ringsWith(coffee, thursday.add(const Duration(days: 1)))!['threshold'], 0.75);

      waker.frozen.clear();
      now = thursday.add(const Duration(minutes: 1));
      await replanner.replan();
      expect(entries(coffee).single['threshold'], 0.75);
      expect(entries(coffee).single.containsKey('until'), isFalse);
      expect(entries(coffee).single['refs'], isNot(armed['refs']));
    });

    test('zweimal geändert: der gesperrte Termin behält die erste Fassung', () async {
      final refs = (await db.liveTargets()).single.$2;
      await db.replaceRef(refs.first.id, await photo(), 0.75);
      await replanner.replan();
      await db.replaceRef(refs.last.id, await photo(), 0.8);
      await replanner.replan();
      expect(entries(coffee), hasLength(2));
      expect(ringsWith(coffee, thursday)!['threshold'], armed['threshold']);
      expect(ringsWith(coffee, thursday.add(const Duration(days: 1)))!['threshold'], 0.8);
    });

    test('zweiter Termin rückt nach der Änderung in die Sperrfrist: jeder behält seine Fassung', () async {
      // 06:40 kommt erst später in die Stunde vor dem Klingeln
      final second = await alarm(coffee, at: 6 * 60 + 40);
      final later = thursday.add(const Duration(minutes: 10));
      await replanner.replan();
      final refs = (await db.liveTargets()).single.$2;
      await db.replaceRef(refs.first.id, await photo(), 0.75);
      await replanner.replan();

      waker.frozen.add(held(second, coffee, later.millisecondsSinceEpoch));
      await replanner.replan();
      expect(ringsWith(coffee, thursday), {...armed, 'until': thursday.millisecondsSinceEpoch});
      expect(ringsWith(coffee, later)!['threshold'], 0.75);

      // noch eine Änderung: 06:40 behält die Fassung von seinem Sperren, nicht die neueste
      await db.replaceRef(refs.last.id, await photo(), 0.8);
      await replanner.replan();
      expect(entries(coffee), hasLength(3));
      expect(ringsWith(coffee, thursday)!['threshold'], armed['threshold']);
      expect(ringsWith(coffee, later)!['threshold'], 0.75);
      expect(ringsWith(coffee, thursday.add(const Duration(days: 1)))!['threshold'], 0.8);
    });

    test('Foto dazu, zweiter Termin gesperrt, Foto wieder weg: der erste behält seine Fassung', () async {
      final second = await alarm(coffee, at: 7 * 60 + 20);
      final later = thursday.add(const Duration(minutes: 50));
      await replanner.replan();
      final before = [
        for (final r in (await db.liveTargets()).single.$2)
          RefDraft(id: r.id, thumbPath: r.thumbPath, embedding: floats(r.embedding), model: r.model),
      ];
      await db.saveTarget(id: coffee, name: 'Kaffeemaschine', refs: [...before, await photo()], threshold: 0.6);
      await replanner.replan();
      waker.frozen.add(held(second, coffee, later.millisecondsSinceEpoch));
      await replanner.replan();

      await db.saveTarget(id: coffee, name: 'Kaffeemaschine', refs: before, threshold: 0.7);
      await replanner.replan();
      // die neue Fassung ist wieder byte-gleich der alten von 06:30
      expect(entries(coffee).where((t) => !t.containsKey('until')).single, armed);
      expect(ringsWith(coffee, thursday.add(const Duration(seconds: 2)))!['refs'], armed['refs']);
      expect(ringsWith(coffee, later.add(const Duration(seconds: 2)))!['threshold'], 0.6);
    });

    // 06:30, 06:40, 06:50: Kissen dazu, 06:40 gesperrt, Kissen wieder weg, 06:50 gesperrt
    Future<(DateTime, DateTime)> pillowAndBack() async {
      final second = await alarm(coffee, at: 6 * 60 + 40);
      final third = await alarm(coffee, at: 6 * 60 + 50);
      final forty = thursday.add(const Duration(minutes: 10));
      final fifty = thursday.add(const Duration(minutes: 20));
      await replanner.replan();
      final before = [
        for (final r in (await db.liveTargets()).single.$2)
          RefDraft(id: r.id, thumbPath: r.thumbPath, embedding: floats(r.embedding), model: r.model),
      ];
      await db.saveTarget(id: coffee, name: 'Kaffeemaschine', refs: [...before, await photo()], threshold: 0.6);
      await replanner.replan();
      waker.frozen.add(held(second, coffee, forty.millisecondsSinceEpoch));
      await replanner.replan();
      await db.saveTarget(id: coffee, name: 'Kaffeemaschine', refs: before, threshold: 0.7);
      await replanner.replan();
      waker.frozen.add(held(third, coffee, fifty.millisecondsSinceEpoch));
      await replanner.replan();
      return (forty, fifty);
    }

    test('drei Termine, Änderung und Rücknahme: jeder Termin behält seine Fassung', () async {
      final (forty, fifty) = await pillowAndBack();
      final seconds = const Duration(seconds: 2);
      expect(ringsWith(coffee, thursday.add(seconds))!['refs'], armed['refs']);
      expect(ringsWith(coffee, forty.add(seconds))!['threshold'], 0.6);
      expect(ringsWith(coffee, fifty.add(seconds))!['refs'], armed['refs']);
    });

    test('drei Termine, Änderung, Rücknahme und noch eine Änderung', () async {
      final (forty, fifty) = await pillowAndBack();
      final refs = (await db.liveTargets()).single.$2;
      await db.replaceRef(refs.first.id, await photo(), 0.75);
      await replanner.replan();
      final seconds = const Duration(seconds: 2);
      expect(ringsWith(coffee, thursday.add(seconds))!['refs'], armed['refs']);
      expect(ringsWith(coffee, forty.add(seconds))!['threshold'], 0.6);
      expect(ringsWith(coffee, fifty.add(seconds))!['refs'], armed['refs']);
      expect(ringsWith(coffee, thursday.add(const Duration(days: 1)))!['threshold'], 0.75);
    });

    test('laufendes Klingeln meldet startedAt: until steht auf der vollen Minute', () async {
      waker.frozen
        ..clear()
        ..add(held(first, coffee, thursday.millisecondsSinceEpoch + 2000));
      final refs = (await db.liveTargets()).single.$2;
      await db.replaceRef(refs.first.id, await photo(), 0.75);
      await replanner.replan();
      expect(entries(coffee).singleWhere((t) => t.containsKey('until'))['until'], thursday.millisecondsSinceEpoch);
    });

    test('unverändert: nur eine Fassung, ohne until', () async {
      await replanner.replan();
      expect(entries(coffee), [armed]);
    });

    test('Wecker und Gegenstand gelöscht: der Gegenstand bleibt bis zum Termin in targets.json', () async {
      await db.deleteAlarm(first);
      await db.deleteTarget(coffee, model: 'mnv2-1');
      await replanner.replan();
      expect(waker.armed.last, isEmpty);
      expect(targetsJson()['targets'], [
        {...armed, 'until': thursday.millisecondsSinceEpoch},
      ]);
      expect(ringsWith(coffee, thursday.add(const Duration(days: 1))), isNull);
    });

    test('Schalter aus: der Gegenstand bleibt in targets.json', () async {
      await db.setWakeOn(false);
      await replanner.replan();
      expect(waker.armed.last, isEmpty);
      expect(targetsJson()['targets'], [
        {...armed, 'until': thursday.millisecondsSinceEpoch},
      ]);

      waker.frozen.clear();
      await replanner.replan();
      expect(targetsJson()['targets'], isEmpty);
    });

    test('neuer Gegenstand neben dem gesperrten kommt aus der DB', () async {
      final fridge = await target('Kühlschrank');
      await alarm(fridge, at: 7 * 60);
      await replanner.replan();
      expect(entries(coffee), [armed]);
      expect(entries(fridge).single['name'], 'Kühlschrank');
    });
  });

  group('Jedes Mal etwas anderes', () {
    // der erste Termin, Donnerstag 06:30 in Berlin
    final thursday = DateTime.utc(2026, 12, 10, 5, 30);

    Map<int, String> rolled() => {for (final s in waker.armed.last) s.atMs: s.targetId};

    Set<String> inFile() => {for (final t in targetsJson()['targets'] as List) (t as Map)['id'] as String};

    // der Prozess war weg, im Speicher steht nichts mehr
    void restart() {
      replanner.dispose();
      replanner = Replanner(db, notifier, FakeCalendars(), waker: waker, vision: vision, dir: dir, now: () => now);
    }

    void noRepeat(Iterable<String> ids) {
      final list = ids.toList();
      expect([
        for (var i = 1; i < list.length; i++)
          if (list[i] == list[i - 1]) i,
      ], isEmpty);
    }

    test('wechselt von Termin zu Termin, und die Datei kennt jeden Gegenstand', () async {
      final things = [
        for (final n in const ['Kaffeemaschine', 'Kühlschrank', 'Waschbecken']) await target(n),
      ];
      await alarm(things.first, shuffle: true);
      await replanner.replan();
      expect(waker.armed.single, hasLength(364));
      noRepeat(rolled().values);
      expect(rolled().values.toSet(), things.toSet());
      expect(inFile(), things.toSet());
    });

    test('eine Reihe ist ein Termin und hat einen Gegenstand', () async {
      await target('Kühlschrank');
      final id = await alarm(await target('Kaffeemaschine'), shuffle: true);
      await db.saveAlarm(AlarmsCompanion(id: Value(id), count: const Value(4)));
      await replanner.replan();
      expect(waker.armed.single, hasLength(364));
      expect({for (final s in waker.armed.single) s.count}, {4});
    });

    test('täglich neu geplant und nach jedem Neustart: kein Termin springt um', () async {
      for (final n in const ['Kaffeemaschine', 'Kühlschrank', 'Waschbecken']) {
        await target(n);
      }
      await alarm((await db.liveTargets()).first.$1.id, shuffle: true);
      await alarm((await db.liveTargets()).last.$1.id, at: 8 * 60, shuffle: true);
      await replanner.replan();
      final first = rolled();
      for (var day = 1; day <= 12; day++) {
        now = wednesday.add(Duration(days: day));
        if (day.isEven) restart();
        await replanner.replan();
        final again = rolled();
        expect(
          {for (final at in again.keys.where(first.containsKey)) at: first[at]},
          {
            for (final MapEntry(key: at, value: id) in again.entries)
              if (first.containsKey(at)) at: id,
          },
          reason: '$day',
        );
      }
    });

    test(
      'eine Woche nicht geöffnet, dann kommt ein Gegenstand dazu: der von gestern kommt nicht gleich wieder',
      () async {
        await target('Kaffeemaschine');
        await target('Kühlschrank');
        await alarm((await db.liveTargets()).first.$1.id, shuffle: true);
        await replanner.replan();
        final first = rolled();
        now = wednesday.add(const Duration(days: 7));
        restart();
        await target('Waschbecken');
        await replanner.replan();
        final yesterday = first.entries.lastWhere((e) => e.key <= now.millisecondsSinceEpoch).value;
        expect(rolled().values.first, isNot(yesterday));
        noRepeat(rolled().values);
      },
    );

    test('zum einzigen Gegenstand kommt ein zweiter: am nächsten Morgen ist es der neue', () async {
      final coffee = await target('Kaffeemaschine');
      await alarm(coffee, shuffle: true);
      await replanner.replan();
      expect(rolled().values.toSet(), {coffee});
      now = wednesday.add(const Duration(days: 1));
      final fridge = await target('Kühlschrank');
      await replanner.replan();
      expect(rolled().values.take(3), [fridge, coffee, fridge]);
    });

    test('Schalter aus und wieder an: der letzte bleibt gemerkt', () async {
      await target('Kaffeemaschine');
      await target('Kühlschrank');
      await alarm((await db.liveTargets()).first.$1.id, shuffle: true);
      await replanner.replan();
      final rang = rolled()[thursday.millisecondsSinceEpoch];
      now = wednesday.add(const Duration(days: 1));
      await db.setWakeOn(false);
      await replanner.replan();
      now = wednesday.add(const Duration(days: 3));
      restart();
      await replanner.replan();
      await db.setWakeOn(true);
      await replanner.replan();
      expect(rolled().values.first, isNot(rang));
    });

    test('gesperrt und gelöscht: der Termin behält seinen Gegenstand, der danach wiederholt ihn nicht', () async {
      final things = [
        for (final n in const ['Kaffeemaschine', 'Kühlschrank', 'Waschbecken']) await target(n),
      ];
      final id = await alarm(things.first, shuffle: true);
      await replanner.replan();
      final thing = rolled()[thursday.millisecondsSinceEpoch]!;
      now = thursday.subtract(const Duration(minutes: 20));
      waker.frozen.add(held(id, thing, thursday.millisecondsSinceEpoch));
      await db.deleteTarget(thing, model: 'mnv2-1');
      await replanner.replan();
      expect(rolled()[thursday.millisecondsSinceEpoch], thing);
      expect(rolled().values.skip(1).toSet(), {...things}..remove(thing));
      final kept = pickTarget(
        (targetsJson()['targets'] as List).cast<Map<String, Object?>>(),
        thing,
        thursday.millisecondsSinceEpoch,
      );
      expect(kept, isNotNull);
      noRepeat(rolled().values);
    });

    test('neuer Gegenstand kurz vor dem Klingeln: der gesperrte Termin bleibt', () async {
      final coffee = await target('Kaffeemaschine');
      final id = await alarm(coffee, shuffle: true);
      await replanner.replan();
      now = thursday.subtract(const Duration(minutes: 20));
      waker.frozen.add(held(id, coffee, thursday.millisecondsSinceEpoch));
      final fridge = await target('Kühlschrank');
      await replanner.replan();
      expect(rolled().values.take(3), [coffee, fridge, coffee]);
    });

    test('nach dem Update ist der nächste Termin noch der alte feste, danach wechselt es', () async {
      final coffee = await target('Kaffeemaschine');
      final fridge = await target('Kühlschrank');
      final id = await alarm(coffee, shuffle: true);
      // targets.json aus Version 9 hat keinen Plan
      File('${dir.path}/wake/targets.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"model":"mnv2-1","targets":[]}');
      now = thursday.subtract(const Duration(minutes: 20));
      waker.frozen.add(held(id, coffee, thursday.millisecondsSinceEpoch));
      await replanner.replan();
      expect(rolled().values.take(3), [coffee, fridge, coffee]);
    });

    test('kurzfristig gestellt zählt mit: danach kommt nicht noch einmal derselbe', () async {
      final coffee = await target('Kaffeemaschine');
      await target('Kühlschrank');
      final id = await alarm(coffee, shuffle: true);
      await replanner.replan();
      now = thursday.add(const Duration(hours: 1));
      final soon = await alarm(coffee, at: 8 * 60, shuffle: true);
      await replanner.replan();
      final rang = waker.armed.last.first;
      expect(rang.alarmId, soon);
      now = thursday.add(const Duration(hours: 3));
      restart();
      await db.deleteAlarm(soon);
      await replanner.replan();
      final next = waker.armed.last.first;
      expect((next.alarmId, next.targetId == rang.targetId), (id, false));
    });

    test('Sekunden vor der Zeit gestellt: der Termin geht noch raus, auch wenn das Planen danach kommt', () async {
      final coffee = await target('Kaffeemaschine');
      replanner.start();
      now = thursday.subtract(const Duration(milliseconds: 200));
      await alarm(coffee);
      await pumpEventQueue();
      now = thursday.add(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(waker.armed.last.first.atMs, thursday.millisecondsSinceEpoch);

      // auch wenn vorher noch ein langes Planen lief
      now = thursday.add(const Duration(minutes: 1, milliseconds: -200));
      await alarm(coffee, at: 6 * 60 + 31);
      await pumpEventQueue();
      now = now.add(const Duration(seconds: 50));
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(waker.armed.last.first.atMs, thursday.add(const Duration(minutes: 1)).millisecondsSinceEpoch);

      // ein Tipp in der Minute selbst meint morgen
      now = thursday.add(const Duration(minutes: 5, seconds: 20));
      await alarm(coffee, at: 6 * 60 + 35);
      await Future<void>.delayed(const Duration(milliseconds: 900));
      expect(waker.armed.last.first.atMs, thursday.add(const Duration(days: 1)).millisecondsSinceEpoch);
    });

    test('nach dem Speichern wird sofort gestellt, auch wenn noch ein Planen läuft', () async {
      final coffee = await target('Kaffeemaschine');
      replanner.start();
      notifier.hold = Completer();
      final planning = replanner.replan();
      await pumpEventQueue();
      final id = await alarm(coffee);
      expect(await replanner.arm(), isTrue);
      expect(waker.armed.last.first.alarmId, id);
      notifier.hold!.complete();
      await planning;
    });

    test('Stellen klappt nicht: arm() sagt es, und der Termin ist beim nächsten Mal noch dabei', () async {
      final coffee = await target('Kaffeemaschine');
      replanner.start();
      now = thursday.subtract(const Duration(seconds: 1));
      await alarm(coffee);
      await pumpEventQueue();
      waker.armFails = true;
      expect(await replanner.arm(), isFalse);
      waker.armFails = false;
      now = thursday.add(const Duration(seconds: 10));
      expect(await replanner.arm(), isTrue);
      expect(waker.armed.last.first.atMs, thursday.millisecondsSinceEpoch);
    });

    test('drei Wecker in derselben Minute, zwei stumm: der dritte wird gestellt', () async {
      final coffee = await target('Kaffeemaschine');
      final ids = [for (var i = 0; i < 3; i++) await alarm(coffee)];
      now = thursday.subtract(const Duration(minutes: 30));
      for (final id in ids.take(2)) {
        waker.gone.add((alarmId: id, atMs: thursday.millisecondsSinceEpoch));
      }
      await replanner.replan();
      expect([
        for (final s in waker.armed.last)
          if (s.atMs == thursday.millisecondsSinceEpoch) s.alarmId,
      ], unorderedEquals(ids));
    });

    test('ein abgelehnter Termin nimmt einem anderen Wecker zur selben Minute nicht den Platz weg', () async {
      final coffee = await target('Kaffeemaschine');
      final moved = await alarm(coffee);
      await replanner.replan();
      now = thursday.subtract(const Duration(minutes: 30));
      waker.frozen.add(held(moved, coffee, thursday.millisecondsSinceEpoch));
      await db.saveAlarm(AlarmsCompanion(id: Value(moved), timeMin: const Value(6 * 60 + 50)));
      final other = await alarm(coffee, at: 6 * 60 + 50);
      await replanner.replan();
      final at = thursday.add(const Duration(minutes: 20)).millisecondsSinceEpoch;
      expect([
        for (final s in waker.armed.last)
          if (s.atMs == at) s.alarmId,
      ], containsAll([moved, other]));
      expect(rolled()[at], coffee);
    });

    test('was Kotlin nicht annimmt, verschiebt nichts: neben einem gesperrten und vorab abgeschaltet', () async {
      final coffee = await target('Kaffeemaschine');
      final fridge = await target('Kühlschrank');
      final id = await alarm(coffee, shuffle: true);
      await replanner.replan();
      final thing = rolled()[thursday.millisecondsSinceEpoch]!;
      final other = thing == coffee ? fridge : coffee;
      now = thursday.subtract(const Duration(minutes: 30));
      waker.frozen.add(held(id, thing, thursday.millisecondsSinceEpoch));
      await db.saveAlarm(AlarmsCompanion(id: Value(id), timeMin: const Value(6 * 60 + 50)));
      await replanner.replan();
      final moved = thursday.add(const Duration(minutes: 20)).millisecondsSinceEpoch;
      expect(rolled().keys.first, moved);
      expect(rolled().values.elementAt(1), other);

      // nach dem Klingeln ist nichts mehr gesperrt, Kotlin merkt sich den abgelehnten
      waker.frozen.clear();
      waker.gone.add((alarmId: id, atMs: moved));
      now = thursday.add(const Duration(hours: 2));
      restart();
      await replanner.replan();
      expect(rolled().values.first, other);
    });

    test('nicht umrechenbarer Gegenstand kommt nicht dran, und wenn keiner geht, klingelt es trotzdem', () async {
      final coffee = await target('Kaffeemaschine', model: 'mnv1-alt');
      final fridge = await target('Kühlschrank');
      await alarm(coffee, shuffle: true);
      for (final r in (await db.liveTargets()).firstWhere((t) => t.$1.id == coffee).$2) {
        File('${dir.path}/${r.thumbPath}').deleteSync();
      }
      await replanner.replan();
      expect(rolled().values.toSet(), {fridge});
      await (db.update(
        db.wakeRefs,
      )..where((r) => r.targetId.equals(fridge))).write(const WakeRefsCompanion(model: Value('mnv1-alt')));
      for (final r in (await db.liveTargets()).firstWhere((t) => t.$1.id == fridge).$2) {
        File('${dir.path}/${r.thumbPath}').deleteSync();
      }
      await replanner.replan();
      // klingelt ohne Foto-Weg, mit Notausgang
      expect(rolled(), isNotEmpty);
    });

    test('kaputter Plan in targets.json hält weder den Wecker noch die gesperrte Fassung auf', () async {
      final coffee = await target('Kaffeemaschine');
      final id = await alarm(coffee, shuffle: true);
      await replanner.replan();
      final file = File('${dir.path}/wake/targets.json');
      file.writeAsStringSync(
        jsonEncode({
          ...targetsJson(),
          'plan': [
            {'atMs': 'gestern'},
          ],
        }),
      );
      waker.frozen.add(held(id, coffee, thursday.millisecondsSinceEpoch));
      await db.replaceRef((await db.liveTargets()).single.$2.first.id, await photo(), 0.75);
      restart();
      await replanner.replan();
      expect(waker.armed.last, isNotEmpty);
      expect(targetsJson()['targets'], hasLength(2));
    });

    test('mehrmals am selben Tag gestellt: jedes Mal ein anderer, und alle kommen dran', () async {
      final all = {
        for (final n in ['Kaffeemaschine', 'Kühlschrank', 'Waschbecken', 'Haustür']) await target(n),
      };
      final id = await alarm(all.first, shuffle: true);
      final rung = <String>[];
      for (var i = 0; i < 12; i++) {
        final at = DateTime.utc(2026, 12, 10, 9).add(Duration(minutes: 15 * i));
        now = at.subtract(const Duration(minutes: 5));
        // Berlin ist im Dezember eine Stunde weiter
        await db.saveAlarm(AlarmsCompanion(id: Value(id), timeMin: Value(at.hour * 60 + 60 + at.minute)));
        restart();
        await replanner.replan();
        rung.add(rolled()[at.millisecondsSinceEpoch]!);
        now = at.add(const Duration(minutes: 1));
        await replanner.replan();
      }
      expect(rung.toSet(), all);
      for (var i = 2; i < rung.length; i++) {
        expect({rung[i], rung[i - 1], rung[i - 2]}, hasLength(3), reason: '$rung');
      }
    });

    test('während eine Reihe klingelt, verdrängt häufiges Planen den Verlauf nicht', () async {
      final all = [
        for (final n in ['Kaffeemaschine', 'Kühlschrank', 'Waschbecken', 'Haustür', 'Regal']) await target(n),
      ];
      final id = await alarm(all.first, shuffle: true);
      await replanner.replan();
      final before = rolled().values.take(3).toList();
      for (var day = 1; day <= 2; day++) {
        now = thursday.add(Duration(days: day - 1, minutes: 5));
        await replanner.replan();
      }
      final at = thursday.add(const Duration(days: 2));
      now = at.add(const Duration(minutes: 5));
      waker.frozen.add(
        held(id, before.last, at.millisecondsSinceEpoch, lastMs: at.millisecondsSinceEpoch + 2 * 3600 * 1000),
      );
      for (var i = 0; i < 25; i++) {
        restart();
        await replanner.replan();
      }
      final times = [for (final p in targetsJson()['plan'] as List) (p as Map)['atMs']];
      expect(times.toSet(), hasLength(times.length));
      expect(before, isNot(contains(rolled().values.first)));
    });

    test('feste Wecker daneben: nur deren Gegenstände, solange keiner würfelt', () async {
      final coffee = await target('Kaffeemaschine');
      await target('Kühlschrank');
      await alarm(coffee);
      final id = await alarm(coffee, at: 8 * 60, shuffle: true, on: false);
      await replanner.replan();
      expect(inFile(), {coffee});
      await db.saveAlarm(AlarmsCompanion(id: Value(id), on: const Value(true)));
      await replanner.replan();
      expect(inFile(), hasLength(2));
      noRepeat(rolled().values);
    });

    test('der letzte brauchbare Gegenstand bleibt, alte Fotos zählen nicht mit', () async {
      final coffee = await target('Kaffeemaschine');
      final fridge = await target('Kühlschrank', model: 'mnv1-alt');
      await alarm(coffee, shuffle: true);
      await expectLater(
        db.deleteTarget(coffee, model: 'mnv2-1'),
        throwsA(
          isA<WakeRuleError>().having(
            (e) => e.message,
            'message',
            'Deine anderen Gegenstände gehen gerade nicht. Fotografier einen davon neu. '
                'Dein Wecker um 06:30 braucht ihn.',
          ),
        ),
      );
      await db.deleteTarget(fridge, model: 'mnv2-1');
      expect(await db.liveTargets(), hasLength(1));
      // geht gerade keiner, darf ein kaputter weg
      await target('Waschbecken', model: 'mnv1-alt');
      await db.deleteTarget(coffee, model: 'mnv9');
      expect((await db.liveTargets()).single.$1.name, 'Waschbecken');
    });

    test('der letzte Gegenstand bleibt, solange ein Wecker würfelt, auch ein ausgeschalteter', () async {
      final coffee = await target('Kaffeemaschine');
      final fridge = await target('Kühlschrank');
      final id = await alarm(coffee, shuffle: true, on: false);
      // der gespeicherte darf weg, es gibt noch einen
      await db.deleteTarget(coffee, model: 'mnv2-1');
      Matcher says(String text) => throwsA(isA<WakeRuleError>().having((e) => e.message, 'message', text));
      await expectLater(
        db.deleteTarget(fridge, model: 'mnv2-1'),
        says('Das ist dein einziger Gegenstand. Dein Wecker um 06:30 braucht ihn.'),
      );
      await alarm(fridge, at: 8 * 60, shuffle: true);
      await expectLater(
        db.deleteTarget(fridge, model: 'mnv2-1'),
        says('Das ist dein einziger Gegenstand. Deine Wecker um 06:30, 08:00 brauchen ihn.'),
      );
      expect((await db.liveAlarms()).firstWhere((a) => a.id == id).targetId, coffee);
      for (final a in await db.liveAlarms()) {
        await db.deleteAlarm(a.id);
      }
      await db.deleteTarget(fridge, model: 'mnv2-1');
      expect(await db.liveTargets(), isEmpty);
    });
  });

  test('pickTarget: alte Fassung nur in der Minute ihres Termins', () {
    final targets = <Map<String, Object?>>[
      {'id': 'a', 'name': 'neu'},
      {'id': 'a', 'name': 'alt', 'until': 960000},
      {'id': 'a', 'name': 'älter', 'until': 900000},
      {'id': 'b', 'name': 'anderer'},
    ];
    expect(pickTarget(targets, 'a', 960000)!['name'], 'alt');
    expect(pickTarget(targets, 'a', 1019999)!['name'], 'alt');
    expect(pickTarget(targets, 'a', 1020000)!['name'], 'neu');
    expect(pickTarget(targets, 'a', 902000)!['name'], 'älter');
    expect(pickTarget(targets, 'a', 930000)!['name'], 'älter');
    expect(pickTarget(targets, 'a', 899999)!['name'], 'neu');
    expect(pickTarget(targets, 'c', 960000), isNull);
  });
}
