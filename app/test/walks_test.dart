import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cipher.dart' show unlock;
import 'package:schritt/data/db.dart';
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/map/ways.dart';
import 'package:schritt/features/settings/export.dart';
import 'package:schritt/src/rust/api/climb.dart' show ClimbWalk, TallyDay, TallySpan, climbDaySteps;
import 'package:schritt/src/rust/api/walks.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/walk/walk.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'walker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  late FakeWalker walker;
  late Ways ways;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(mapOn: Value(true)));
    walker = FakeWalker();
    ways = Ways(db, walker);
  });
  tearDown(() async {
    ways.dispose();
    await db.close();
  });

  Future<List<Walk>> rows() => db.select(db.walks).get();

  Future<void> walked(List<(double, double)> along, {DateTime? at}) async {
    await ways.begin();
    walker.track = trackAlong(along, at: at);
    await ways.finish();
  }

  // für eine Linie zu kurz
  const short = [(0.01, 0.02), (0.01, 0.0202)];

  test('Ortung läuft vom ersten bis zum letzten Zuhörer und meldet sich nicht als Änderung', () async {
    const channel = MethodChannel('schritt/walk');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final asked = <String>[];
    var works = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      if (!works && call.method == 'spots') throw PlatformException(code: 'aus');
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> tell(String method, [Object? args]) =>
        messenger.handlePlatformMessage(channel.name, channel.codec.encodeMethodCall(MethodCall(method, args)), null);

    final android = AndroidWalker();
    var changes = 0;
    final changed = android.changes.listen((_) => changes++);
    addTearDown(changed.cancel);
    final spots = <Fix>[];
    final one = android.fixes().listen(spots.add);
    final two = android.fixes().listen((_) {});
    await tell('spot', Float64List.fromList([0.01, 0.02, 40]));
    await tell('changed');
    expect(spots, [(lat: 0.01, lon: 0.02, accuracyM: 40.0)]);
    expect(changes, 1);
    await one.cancel();
    expect(asked, ['spots']);
    await two.cancel();
    expect(asked, ['spots', 'spotsEnd']);

    works = false;
    await expectLater(android.fixes().first, throwsA(isA<PlatformException>()));
  });

  group('Einlesen', () {
    test('Zeile mit der ID der Aufnahme, Tag nach der Tagesgrenze, Rohdatei weg', () async {
      await ways.begin();
      final id = ways.running!;
      // 02:30 zählt noch zum Vortag
      walker.track = trackAlong(ahornweg, at: berlin('2026-12-20', 2, 30));
      await ways.finish();
      final walk = (await rows()).single;
      expect((walk.id, walk.day, walk.startedAt), (id, '2026-12-19', berlin('2026-12-20', 2, 30)));
      expect(jsonDecode(walk.line), [
        [
          [0.01, 0.02],
          [0.01, 0.0204],
        ],
      ]);
      expect(walker.raw, isEmpty);
    });

    test('die Zone vom Speichern bleibt am Weg, auch wenn danach eine andere gilt', () async {
      const line = '[[[51.0,9.5],[51.01259,9.5]]]';
      Future<void> live(String zone) => db.savePrefs(SettingsCompanion(timeZone: Value(zone)));
      Future<List<TallyDay>> steps() async => climbDaySteps(
        counted: const [],
        walks: [
          for (final w in await db.liveWalks())
            ClimbWalk(startedMs: w.startedAt.millisecondsSinceEpoch, timeZone: w.zone, line: w.line),
        ],
        span: const TallySpan(from: '2026-12-01', to: '2026-12-31'),
      );
      // 18:00 in Berlin ist in Bangkok schon Mitternacht
      await db.addWalk('hier', NewWalk(startedMs: berlin('2026-12-20', 18, 0).millisecondsSinceEpoch, line: line));
      final before = await steps();
      expect(before.map((d) => d.day), ['2026-12-20']);

      await live('Asia/Bangkok');
      expect(await steps(), before);
      await db.addWalk('dort', NewWalk(startedMs: berlin('2026-12-22', 18, 0).millisecondsSinceEpoch, line: line));
      expect({for (final w in await rows()) w.id: w.zone}, {'hier': 'Europe/Berlin', 'dort': 'Asia/Bangkok'});
      expect((await steps()).map((d) => d.day), ['2026-12-20', '2026-12-23']);

      // noch einmal eingelesen ändert auch die Zone nicht
      await db.addWalk('hier', NewWalk(startedMs: berlin('2026-12-20', 18, 0).millisecondsSinceEpoch, line: line));
      expect((await rows()).firstWhere((w) => w.id == 'hier').zone, 'Europe/Berlin');
    });

    test('Abbruch zwischen Zeile und Aufräumen: der nächste Start legt nichts doppelt an', () async {
      walker.raw['a'] = trackAlong(ahornweg);
      walker.broken.add('drop');
      await ways.refresh();
      expect((await rows()).length, 1);
      expect(walker.raw, isNotEmpty);
      expect(ways.failed, isTrue);
      walker.broken.clear();
      await ways.refresh();
      expect((await rows()).length, 1);
      expect(walker.raw, isEmpty);
      expect(ways.failed, isFalse);
    });

    test('ein gelöschter Weg kommt beim zweiten Einlesen nicht wieder', () async {
      walker.raw['a'] = trackAlong(ahornweg);
      await ways.refresh();
      await db.deleteWalk('a');
      walker.raw['a'] = trackAlong(amTeich);
      await ways.refresh();
      expect(await db.liveWalks(), isEmpty);
      expect((await rows()).single.deletedAt, isNotNull);
      expect(walker.raw, isEmpty);
      expect(ways.home, isNull);
    });

    test('unter 30 Metern bleibt keine Zeile, und die Datei nur, bis die Seite es gesagt hat', () async {
      await walked(short);
      expect(await rows(), isEmpty);
      expect(ways.home, isNull);
      expect(ways.lineless, {Ending.whole});
      expect(walker.raw, isNotEmpty);
      await ways.seen();
      expect(walker.raw, isEmpty);
      // solange die Seite offen ist, steht der Satz noch da
      await ways.refresh();
      expect(ways.lineless, {Ending.whole});
      ways.forget();
      await ways.refresh();
      expect(ways.lineless, isEmpty);
    });

    test('abgebrochen oder mit Lücke: es steht dabei und bleibt in der Zeile', () async {
      for (final (closing, along, text) in [
        ('ende', ahornweg, null),
        (null, ahornweg, 'Die Aufnahme hat unterwegs aufgehört. Bis dahin ist dein Weg da.'),
        ('luecke', ahornweg, 'Das Speichern hat unterwegs nicht geklappt. Auf der Karte kann ein Stück fehlen.'),
        ('abbruch,1796000000000000', ahornweg, 'Die Aufnahme hat unterwegs aufgehört. Bis dahin ist dein Weg da.'),
      ]) {
        walker.closing = closing;
        await walked(along);
        expect(homeMore(ways.home!.ending), text, reason: '$closing');
        expect(ways.home!.walk.partial, text != null, reason: '$closing');
        expect(walker.raw, isEmpty);
      }
    });

    test('ohne Linie übersteht der Hinweis einen Neustart, solange ihn keiner gesehen hat', () async {
      walker.raw['a'] = trackAlong(short);
      await ways.refresh();
      for (final left in [
        {Ending.broken},
        <Ending>{},
      ]) {
        ways.dispose();
        ways = Ways(db, walker);
        await ways.refresh();
        expect(ways.lineless, left);
        await ways.seen();
      }
      // die Seite ging zu, bevor sie es zeigen konnte
      walker.raw['b'] = trackAlong(short);
      await ways.refresh();
      ways.forget();
      await ways.begin();
      expect(ways.lineless, {Ending.broken});
      expect(walker.raw.keys, ['b']);
    });

    test('mehrere Aufnahmen auf einmal: keine nimmt der anderen den Hinweis', () async {
      final at = berlin('2026-12-20', 15);
      walker.raw
        ..['a'] = trackAlong(ahornweg, at: at)
        ..['b'] = trackAlong(short)
        ..['c'] = [...trackAlong(short), 'luecke']
        ..['d'] = [...trackAlong(amTeich, at: at.add(const Duration(hours: 1))), 'ende'];
      await ways.refresh();
      expect([for (final w in ways.walks) (w.id, w.partial)], [('a', true), ('d', false)]);
      expect(ways.home!.walk.id, 'd');
      expect(ways.lineless, {Ending.broken, Ending.gaps});
      await ways.seen();
      expect(walker.raw, isEmpty);
    });

    test('lässt sich die Datei nach dem Hinweis nicht löschen, kommt er wieder', () async {
      walker.raw['a'] = trackAlong(short);
      await ways.refresh();
      walker.broken.add('drop');
      await ways.seen();
      walker.broken.clear();
      ways.forget();
      await ways.refresh();
      expect(ways.lineless, {Ending.broken});
      await ways.seen();
      expect(walker.raw, isEmpty);
    });

    test('was nach dem Hinsetzen kam, ist nicht in der Linie', () async {
      final along = trackAlong([...ahornweg, amTeich.last]);
      final turn = along.indexWhere((row) => row.contains(',0.01,0.0204,'));
      walker.closing = 'ende,${along[turn].split(',').first}';
      await ways.begin();
      walker.track = along;
      await ways.finish();
      expect(ways.home!.ending, Ending.whole);
      expect(jsonDecode(ways.home!.walk.line), [
        [
          [0.01, 0.02],
          [0.01, 0.0204],
        ],
      ]);
    });

    test('eine unlesbare Aufnahme bleibt liegen und hält die anderen nicht auf', () async {
      walker.raw['alt'] = trackAlong(amTeich);
      walker.locked.add('alt');
      await ways.refresh();
      expect(ways.unread, {'alt'});
      expect((ways.failed, ways.home), (false, null));
      await walked(ahornweg);
      expect(ways.home?.walk, isNotNull);
      expect(walker.raw.keys, ['alt']);
      await ways.dropUnread();
      expect((walker.raw.isEmpty, ways.unread.isEmpty), (true, true));
      expect(await rows(), hasLength(1));
    });

    test('klemmt eine alte Datei, kommt der neue Weg trotzdem auf die Karte', () async {
      walker.raw['alt'] = trackAlong(amTeich);
      walker.jammed.add('alt');
      await walked(ahornweg);
      await ways.refresh();
      expect(ways.home?.walk, isNotNull);
      expect((ways.failed, walker.raw.keys.single), (true, 'alt'));
    });

    test('einen Tag nach dem Löschen ist die Linie leer, die Zeile bleibt als Marke', () async {
      for (final id in ['a', 'b', 'c']) {
        walker.raw[id] = trackAlong(ahornweg);
      }
      await ways.refresh();
      await db.deleteWalk('a');
      await db.deleteWalk('b');
      final now = DateTime.now();
      for (final (id, hours) in [('a', 25), ('b', 23)]) {
        await (db.update(
          db.walks,
        )..where((w) => w.id.equals(id))).write(WalksCompanion(deletedAt: Value(now.subtract(Duration(hours: hours)))));
      }
      await ways.refresh();
      final lines = {for (final w in await rows()) w.id: w.line.length > 2};
      expect(lines, {'a': false, 'b': true, 'c': true});
      walker.raw['a'] = trackAlong(ahornweg);
      await ways.refresh();
      expect([for (final w in await db.liveWalks()) w.id], ['c']);
      expect(ways.failed, isFalse);
    });

    test('klemmt eine Datei, kommen die anderen trotzdem und sie selbst bleibt', () async {
      walker.raw['a'] = trackAlong(ahornweg);
      walker.broken.add('read');
      await ways.refresh();
      expect(await rows(), isEmpty);
      expect(walker.raw.keys, ['a']);
      expect(ways.failed, isTrue);
      walker.broken.clear();
      walker.raw['b'] = ['Unsinn', '1,2'];
      await ways.refresh();
      expect((await rows()).single.id, 'a');
      expect(walker.raw.keys, ['b']);
    });

    test('kein Dank, solange der Weg noch nicht eingelesen ist', () async {
      await ways.begin();
      walker
        ..track = trackAlong(ahornweg)
        ..broken.add('read');
      await ways.finish();
      expect((ways.home, ways.failed), (null, true));
      walker.broken.clear();
      await ways.refresh();
      expect(ways.home?.walk, isNotNull);
    });

    test('mehrmals zugleich angestoßen wird nur einmal gelesen', () async {
      walker.raw['a'] = trackAlong(ahornweg);
      await Future.wait([ways.refresh(), ways.refresh(), ways.refresh()]);
      expect(walker.calls.where((c) => c == 'read'), hasLength(1));
      expect(await rows(), hasLength(1));
    });
  });

  group('Sperre', () {
    test('kommt sie beim Einlesen dazwischen, bleibt der Rest bis nach dem Entsperren liegen', () async {
      walker.raw
        ..['a'] = trackAlong(ahornweg)
        ..['b'] = trackAlong(amTeich);
      void lock() {
        if (ways.reading) ways.held = true;
      }

      ways.addListener(lock);
      await ways.refresh();
      expect(await rows(), isEmpty);
      expect((walker.raw.length, ways.reading), (2, false));
      ways
        ..removeListener(lock)
        ..held = false;
      await ways.refresh();
      expect((await rows()).length, 2);
      expect(walker.raw, isEmpty);
    });

    test('der Hinweis ohne Linie gilt darunter nicht als gesehen', () async {
      walker.raw['a'] = [...trackAlong(short), 'ende'];
      await ways.refresh();
      expect(ways.lineless, {Ending.whole});
      ways.held = true;
      await ways.seen();
      expect(walker.raw, hasLength(1));
      ways.held = false;
      await ways.seen();
      expect(walker.raw, isEmpty);
    });
  });

  group('Neu dabei', () {
    setUp(() => walker.net = sampleStreets());

    test('zählt nur, was vorher fehlte', () async {
      await walked(ahornweg);
      expect(homeText(ways.home!.fresh), 'Neu dabei: Ahornweg.');
      expect(ways.sketch!.walked, [0]);
      await walked([...ahornweg, amTeich.last]);
      expect(homeText(ways.home!.fresh), 'Neu dabei: Am Teich.');
      expect(ways.sketch!.walked, [0, 1, 2]);
      await walked(amTeich);
      expect(homeText(ways.home!.fresh), 'Schön, dass du draußen warst.');
    });

    test('gelöscht ist sofort auch aus der Zeichnung weg, Rückgängig holt ihn zurück', () async {
      await walked(ahornweg);
      final id = ways.home!.walk.id;
      await db.deleteWalk(id);
      await ways.refresh();
      expect(ways.sketch!.walked, isEmpty);
      expect(ways.home, isNull);
      await db.deleteWalk(id, deleted: false);
      await ways.refresh();
      expect(ways.sketch!.walked, [0]);
    });

    test('drei Namen, dann und weitere', () {
      String text(List<String> names, {bool more = false, bool any = true}) =>
          homeText(Fresh(any: any, names: names, more: more));
      expect(text(['Ahornweg', 'Am Teich']), 'Neu dabei: Ahornweg, Am Teich.');
      expect(text(['A', 'B', 'C'], more: true), 'Neu dabei: A, B, C und weitere.');
      expect(text([]), 'Neue Ecken sind dabei.');
      expect(text([], any: false), 'Schön, dass du draußen warst.');
      expect(homeText(null), 'Schön, dass du draußen warst.');
    });
  });

  test('auswärts zeigt die Zeichnung nur, solange die Karte danach steht', () async {
    walker.net = sampleStreets();
    await walked(ahornweg);
    await walked([(5.0, 5.0), (5.0, 5.002)]);
    expect(ways.sketch!.onStreets, isFalse);
    expect(ways.sketch!.own.counts, [2]);
    ways.forget();
    await ways.refresh();
    expect(ways.sketch!.onStreets, isTrue);
    expect(ways.sketch!.walked, [0]);
  });

  group('Straßendatei', () {
    test('lässt sie sich nicht lesen, geht das Merken trotzdem', () async {
      walker
        ..net = sampleStreets()
        ..broken.add('streets');
      await walked(ahornweg);
      expect((ways.loaded, ways.failed, ways.walks.length), (true, true, 1));
      expect(ways.sketch!.onStreets, isFalse);
      walker.broken.clear();
      await ways.refresh();
      expect((ways.failed, ways.sketch!.onStreets), (false, true));
    });

    test('laden, ersetzen, entfernen, jedes Mal mit Rückgängig', () async {
      walker.picked = sampleStreets();
      final back = (await ways.loadStreets())!;
      expect(ways.streets!.counts, [2, 2, 2]);
      final again = await ways.dropStreets();
      expect((ways.streets, walker.net), (null, null));
      await again();
      expect(ways.streets, isNotNull);
      await back();
      expect((ways.streets, walker.net), (null, null));
    });

    test('eine falsche Datei lässt die alte stehen', () async {
      walker.net = sampleStreets();
      await ways.refresh();
      for (final wrong in [
        utf8.encode('Einkaufszettel'),
        latin1.encode('KRGWEGE\t1\tä'),
        sampleStreets().sublist(0, 90),
      ]) {
        walker.picked = wrong;
        await expectLater(ways.loadStreets(), throwsA(isA<BadStreets>()));
      }
      expect(walker.net, sampleStreets());
      expect(ways.streets, isNotNull);
      walker.picked = null;
      expect(await ways.loadStreets(), isNull);
    });
  });

  group('Alle Wege löschen', () {
    test('keine Zeile und keine Rohdatei bleibt, auch nicht die laufende Aufnahme', () async {
      await walked(ahornweg);
      await walked(amTeich);
      await db.deleteWalk((await rows()).first.id);
      walker.net = sampleStreets();
      await ways.begin();
      walker.track = trackAlong(ahornweg);
      walker.raw['alt'] = trackAlong(amTeich);
      await Future.wait([ways.refresh(), ways.wipe()]);
      expect(await rows(), isEmpty);
      expect(walker.raw, isEmpty);
      expect(ways.walks, isEmpty);
      expect((walker.now, ways.running, ways.home), (null, null, null));
      // die Straßen sind keine Wege
      expect(walker.net, isNotNull);
    });

    test('lässt sich eine Rohdatei nicht löschen, meldet es sich', () async {
      await walked(ahornweg);
      walker.raw['b'] = trackAlong(amTeich);
      walker.broken.add('drop');
      await expectLater(ways.wipe(), throwsException);
      walker.broken.clear();
      await ways.wipe();
      expect(await rows(), isEmpty);
      expect(walker.raw, isEmpty);
    });

    test('auch in den freien Seiten der Datenbank steht nichts mehr', () async {
      final dir = Directory.systemTemp.createTempSync('wege');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/probe.db');
      final key = '0f' * 32;
      final disk = await AppDb.open(file, key);
      for (var i = 0; i < 6; i++) {
        // 6,6 kB je Linie, sie liegt damit auf eigenen Seiten
        await disk.addWalk(
          'w$i',
          NewWalk(startedMs: 1796000000000 + i, line: '[[[$i.654321,3.2],[$i.654321,3.3]]]' * 200),
        );
      }

      // ohne Schlüssel geschrieben steht jede Seite im Klartext da, auch die freien
      String plain() {
        final copy = file.copySync('${dir.path}/offen.db');
        final raw = sqlite3.open(copy.path);
        unlock(raw, key);
        raw
          ..execute("PRAGMA rekey = ''")
          ..close();
        return latin1.decode(copy.readAsBytesSync());
      }

      await disk.deleteWalk('w1');
      await disk.emptyOld(DateTime.now().add(const Duration(days: 2)));
      expect(plain(), allOf(contains('5.654321'), isNot(contains('1.654321'))));
      await disk.wipeWalks();
      await disk.close();
      expect(plain(), isNot(contains('.654321')));
    });
  });

  group('Aufnahme', () {
    test('fragt erst beim Tipp nach dem Recht und startet nur mit dem genauen Standort', () async {
      walker.right = WalkRight.denied;
      await ways.refresh();
      expect(walker.calls, isEmpty);
      for (final answer in [WalkRight.denied, WalkRight.coarse, WalkRight.off]) {
        walker
          ..right = WalkRight.denied
          ..answer = answer;
        await ways.begin();
        expect((ways.hitch, ways.running), (answer, null));
      }
      expect(walker.calls, isNot(contains('start')));
      // in Android erlaubt und zurück
      walker.right = WalkRight.ready;
      await ways.refresh();
      expect(ways.hitch, isNull);
      await ways.begin();
      expect(ways.running, isNotNull);
    });

    test('Dienst startet nicht: Fehler statt „läuft“', () async {
      walker.starts = false;
      await expectLater(ways.begin(), throwsA(isA<NotStarted>()));
      expect(ways.running, isNull);
    });

    test('über die Meldung beendet kommt der Weg von selbst an', () async {
      await ways.begin();
      walker.track = trackAlong(ahornweg);
      walker
        ..end()
        ..told.add(null);
      await pumpEventQueue();
      await ways.refresh();
      expect((ways.running, ways.home?.walk.day), (null, '2026-12-20'));
    });

    test('Bereich aus: die laufende Aufnahme endet, die Einträge bleiben', () async {
      await walked(ahornweg);
      await ways.begin();
      await ways.setOn(false);
      expect((ways.on, walker.now), (false, null));
      expect(await rows(), hasLength(1));
      expect(await mapStatus(db, walker), 'Aus');
    });

    test('Stand der Kachel', () async {
      expect(await mapStatus(db, walker), 'Noch kein Weg');
      await ways.begin();
      expect(await mapStatus(db, walker), 'Dein Weg wird gemerkt');
      walker.track = trackAlong(ahornweg);
      await ways.finish();
      expect(await mapStatus(db, walker), 'Hier warst du schon');
      await db.deleteWalk((await rows()).single.id);
      expect(await mapStatus(db, walker), 'Noch kein Weg');
    });
  });

  group('Privat', () {
    test('kein Fehlertext und kein Log nennt eine Koordinate', () async {
      final said = <String>[];
      final print = debugPrint;
      debugPrint = (text, {wrapWidth}) => said.add('$text');
      addTearDown(() => debugPrint = print);
      walker.raw['a'] = trackAlong(ahornweg);
      await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON walks BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await ways.refresh();
      expect(said, isNotEmpty);
      expect(said.join(), isNot(matches(RegExp(r'0\.0\d'))));
      expect(walker.raw, isNotEmpty);
    });

    test('nicht in den CSV-Dateien', () async {
      await walked(ahornweg);
      final texts = await exportCsvTexts(db, '2026-12-22', boegen: () async => const []);
      expect(texts.values.join(), isNot(contains('0.0204')));
    });

    test('zählt als Spur an seinem Tag', () async {
      await walked(ahornweg, at: berlin('2026-12-20', 15));
      expect(await db.traces('2026-12-20'), contains('2026-12-20'));
    });
  });
}
