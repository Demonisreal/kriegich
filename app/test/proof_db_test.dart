import 'dart:io';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/motivation.dart';
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

const day = '2026-12-23';
const zone = 'Europe/Berlin';

void main() {
  late AppDb db;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    for (final id in ['a', 'b']) {
      await db
          .into(db.tasks)
          .insert(
            TasksCompanion.insert(
              id: id,
              title: 'Lüften',
              repeatKind: RepeatKind.daily,
              startDay: '2026-12-01',
              updatedAt: DateTime(2026, 12),
            ),
          );
    }
  });
  tearDown(() => db.close());

  Future<Completion> tick([String task = 'a', String on = day]) =>
      (db.select(db.completions)..where((c) => c.taskId.equals(task) & c.localDay.equals(on))).getSingle();
  Future<List<ProofRow>> rows() => db.select(db.proofs).get();
  Future<List<ProofRow>> shown([String task = 'a']) => db.proofsOf(task);
  Future<void> run(String task, String on) => db
      .into(db.focusRuns)
      .insert(
        FocusRunsCompanion.insert(
          taskId: Value(task),
          localDay: on,
          startedAt: DateTime(2026, 12, 23, 14),
          endsAt: DateTime(2026, 12, 23, 14, 10),
          minutes: 10,
        ),
      );
  Future<int> runs() async => (await db.select(db.focusRuns).get()).length;

  test('Abhaken mit Notiz schreibt Abschluss und Nachweis, ohne Text nur den Abschluss', () async {
    await db.complete('a', day, zone, proof: ProofDraft.note('  Nur kurz '));
    await db.complete('b', day, zone, proof: ProofDraft.note('   '));
    expect((await tick()).proofType, Proof.note);
    expect((await shown()).single.note, 'Nur kurz');
    expect((await tick('b')).proofType, Proof.none);
    expect(await rows(), hasLength(1));
  });

  test('am selben Tag mit anderem Nachweis neu: nichts vom alten bleibt stehen', () async {
    await db.complete('a', day, zone, proof: ProofDraft.note('Nur kurz'));
    await db.undo('a', day);
    await db.complete('a', day, zone, proof: const ProofDraft.timer(10));
    final row = (await rows()).single;
    expect((row.kind, row.note, row.minutes, row.deletedAt), (Proof.timer, null, 10, null));
    expect((await tick()).proofType, Proof.timer);
  });

  test('zurückgenommen und wieder da, mit dem alten Zeitpunkt', () async {
    final at = DateTime(2026, 12, 23, 14, 10);
    await db.complete('a', day, zone, proof: const ProofDraft.photo('photos/proofs/a.jpg'), doneAt: at);
    await db.undo('a', day);
    expect((await tick()).deletedAt, isNotNull);
    expect((await rows()).single.deletedAt, isNotNull);
    expect(await shown(), isEmpty);
    await db.restoreDone('a', day);
    expect((await tick()).deletedAt, isNull);
    expect((await tick()).doneAt.isAtSameMomentAs(at), isTrue);
    expect((await shown()).single.photo, 'photos/proofs/a.jpg');
  });

  test('ohne Nachweis neu abgehakt: der alte kommt auch über Rückgängig nicht zurück', () async {
    await db.complete('a', day, zone, proof: ProofDraft.note('Nur kurz'));
    await db.undo('a', day);
    await db.complete('a', day, zone);
    expect(((await tick()).proofType, (await shown()).length), (Proof.none, 0));
    await db.undo('a', day);
    await db.restoreDone('a', day);
    expect((await tick()).deletedAt, isNull);
    expect((await rows()).single.deletedAt, isNotNull);

    await db.complete('b', day, zone, proof: ProofDraft.note('Nur kurz'));
    await db.complete('b', day, zone);
    expect((await rows()).map((p) => p.deletedAt), everyElement(isNotNull));
  });

  test('inzwischen neu abgehakt: Rückgängig ändert nichts mehr', () async {
    await db.complete('a', day, zone, proof: ProofDraft.note('Nur kurz'));
    final before = ((await tick()).toString(), (await rows()).toString());
    await db.restoreDone('a', day);
    expect(((await tick()).toString(), (await rows()).toString()), before);
  });

  test('ein Nachweis ohne passenden Abschluss zählt nicht doppelt und steht nirgends', () async {
    await db.complete('a', day, zone, proof: ProofDraft.note('Nur kurz'));
    await db.update(db.completions).write(const CompletionsCompanion(proofType: Value(Proof.none)));
    expect(await rows(), hasLength(1));
    expect(await shown(), isEmpty);
  });

  test('neueste zuerst, andere Aufgaben und Tage bleiben unberührt', () async {
    for (final on in ['2026-12-21', day, '2026-12-22']) {
      await db.complete('a', on, zone, proof: ProofDraft.note(on));
    }
    await db.complete('b', day, zone, proof: ProofDraft.note('b'));
    await db.undo('a', '2026-12-22');
    expect([for (final p in await shown()) p.localDay], [day, '2026-12-21']);
    expect(await shown('b'), hasLength(1));
  });

  test('scheitert der Nachweis, ist auch nicht abgehakt', () async {
    await db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END");
    await expectLater(db.complete('a', day, zone, proof: ProofDraft.note('Nur kurz')), throwsA(anything));
    expect(await db.select(db.completions).get(), isEmpty);
  });

  test('anders abgehakt oder gelöscht: die Sitzung geht mit, ein anderer Tag lässt sie laufen', () async {
    await run('a', day);
    await db.complete('b', day, zone);
    await db.complete('a', '2026-12-22', zone);
    expect(await runs(), 1);
    await db.complete('a', day, zone);
    expect(await runs(), 0);
    await run('a', day);
    await db.deleteTask('b');
    expect(await runs(), 1);
    await db.deleteTask('a');
    expect(await runs(), 0);
    await db.restoreTask('a');
    expect(await runs(), 0);
  });

  test('der Ort geht und kommt mit seiner Aufgabe', () async {
    for (final id in ['ort', 'anderer']) {
      await db
          .into(db.places)
          .insert(PlacesCompanion.insert(id: id, name: 'Sport', lat: 50, lon: 8, updatedAt: DateTime(2026, 12, 1)));
    }
    await (db.update(db.tasks)..where((t) => t.id.equals('a'))).write(const TasksCompanion(placeId: Value('ort')));
    await db.deleteTask('a');
    expect((await db.place('ort'), (await db.place('anderer'))?.id), (null, 'anderer'));
    await db.restoreTask('a');
    expect((await db.place('ort'))?.name, 'Sport');
  });

  Future<List<PlaceRow>> spots() => db.select(db.places).get();

  test('ein neuer Ort löst den alten erst beim Speichern ab, der alte bleibt als gelöschte Zeile', () async {
    final version = (await db.task('a')).version;
    final first = await db.savePlace('a', 'Sport', (lat: 50, lon: 8, accuracyM: 20));
    await db.complete('a', day, zone, proof: ProofDraft.place(first));
    expect(((await db.task('a')).placeId, (await db.place(first))!.lat), (first, 50));
    final second = await db.savePlace('a', 'Sport', (lat: 51, lon: 9, accuracyM: 20));
    expect((await db.place(first), (await db.place(second))!.lon), (null, 9));
    expect(((await db.task('a')).placeId, (await db.task('a')).version), (second, version + 2));
    expect(await spots(), hasLength(2));
    expect((await db.task('b')).placeId, isNull);
    expect((await shown()).single.placeId, first);
  });

  test('scheitert das Speichern des Orts, gilt der alte weiter', () async {
    final first = await db.savePlace('a', 'Sport', (lat: 50, lon: 8, accuracyM: 20));
    await db.customStatement("CREATE TRIGGER halt BEFORE UPDATE ON tasks BEGIN SELECT RAISE(ABORT, 'voll'); END");
    await expectLater(db.savePlace('a', 'Sport', (lat: 51, lon: 9, accuracyM: 20)), throwsA(anything));
    expect(((await db.task('a')).placeId, (await db.place(first))?.lat), (first, 50));
    expect(await spots(), hasLength(1));
  });

  test('Ort vergessen und zurück, ein inzwischen neu gemerkter gilt', () async {
    final first = await db.savePlace('a', 'Sport', (lat: 50, lon: 8, accuracyM: 20));
    final version = (await db.task('a')).version;
    var back = await db.forgetPlace('a');
    expect(((await db.task('a')).placeId, await db.place(first)), (null, null));
    expect((await db.task('a')).version, version + 1);
    await back();
    expect(((await db.task('a')).placeId, (await db.place(first))?.id), (first, first));
    back = await db.forgetPlace('a');
    final second = await db.savePlace('a', 'Sport', (lat: 51, lon: 9, accuracyM: 20));
    await back();
    expect(((await db.task('a')).placeId, await db.place(first)), (second, null));
    // ohne Ort gibt es nichts zurückzuholen
    await (await db.forgetPlace('b'))();
    expect((await db.task('b')).placeId, isNull);
  });

  group('Foto löschen', () {
    late Directory dir;
    late AppDb own;
    late String path;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nachweis');
      own = await bareDb(dir: dir);
      await own
          .into(own.tasks)
          .insert(
            TasksCompanion.insert(
              id: 'a',
              title: 'Lüften',
              repeatKind: RepeatKind.daily,
              startDay: '2026-12-01',
              updatedAt: DateTime(2026, 12),
            ),
          );
      await own.setGoal(1, day);
      path = await PhotoFiles(dir).save(proofPhotos, Uint8List.fromList([1, 2, 3]));
      await own.complete('a', day, zone, proof: ProofDraft.photo(path));
    });
    tearDown(() async {
      await own.close();
      await dir.delete(recursive: true);
    });

    File file() => File('${dir.path}/$path');
    Future<(Proof, String?)> proof() async {
      final row = (await own.proofsOf('a')).single;
      return (row.kind, row.photo);
    }

    Future<int> points() async => (await standing(input: (await motivationInput(own, day))!)).points;

    test('Datei weg, Nachweis und Punkte bleiben, Rückgängig bringt das Bild zurück', () async {
      expect(await points(), 2);
      final back = await own.dropProofPhoto('a', day);
      expect((await file().exists(), await proof(), await points()), (false, (Proof.photo, null), 2));
      expect((await own.select(own.completions).getSingle()).proofType, Proof.photo);
      await back();
      expect(await file().readAsBytes(), [1, 2, 3]);
      expect((await proof(), await points()), ((Proof.photo, path), 2));
    });

    test('ein fremder Pfad gilt als kein Foto: nichts wird gelöscht oder überschrieben', () async {
      for (final other in [
        'schritt.db',
        'photos/proofs/../../schritt.db',
        'photos/proofs/../clothes/a.jpg',
        'photos/proofs/alt/a.jpg',
        'photos/clothes/a.jpg',
        'photos/health/a.jpg',
      ]) {
        final foreign = File('${dir.path}/$other');
        await foreign.parent.create(recursive: true);
        await foreign.writeAsBytes([7]);
        await own.customStatement('UPDATE proofs SET photo = ?', [other]);
        final back = await own.dropProofPhoto('a', day);
        expect(await proof(), (Proof.photo, null), reason: other);
        expect(await foreign.exists(), isTrue, reason: other);
        await foreign.writeAsBytes([8]);
        await back();
        expect(await foreign.readAsBytes(), [8], reason: other);
      }
    });

    test('inzwischen neu abgehakt: Rückgängig lässt den neuen Nachweis in Ruhe und keine Datei liegen', () async {
      final back = await own.dropProofPhoto('a', day);
      final fresh = await PhotoFiles(dir).save(proofPhotos, Uint8List.fromList([4]));
      await own.complete('a', day, zone, proof: ProofDraft.photo(fresh));
      await back();
      expect((await proof(), await file().exists()), ((Proof.photo, fresh), false));
      expect(await File('${dir.path}/$fresh').exists(), isTrue);
    });

    test('scheitert das Schreiben, bleibt die Datei; fehlt sie, geht es trotzdem', () async {
      await own.customStatement("CREATE TRIGGER halt BEFORE UPDATE ON proofs BEGIN SELECT RAISE(ABORT, 'voll'); END");
      await expectLater(own.dropProofPhoto('a', day), throwsA(anything));
      expect(await file().exists(), isTrue);
      await own.customStatement('DROP TRIGGER halt');
      await file().delete();
      final back = await own.dropProofPhoto('a', day);
      expect(await proof(), (Proof.photo, null));
      await back();
      expect((await proof(), await file().exists()), ((Proof.photo, path), false));
    });
  });

  test('mit Nachweis zwei Punkte, ohne einen, nach Rückgängig keinen', () async {
    await db.setGoal(1, '2026-12-23');
    Future<(int, int)> counted() async {
      final s = await standing(input: (await motivationInput(db, day))!);
      return (s.points, s.doneToday);
    }

    await db.complete('a', day, zone);
    expect(await counted(), (1, 1));
    await db.complete('b', day, zone, proof: ProofDraft.note('Nur kurz'));
    expect(await counted(), (3, 2));
    await db.undo('b', day);
    expect(await counted(), (1, 1));
    await db.restoreDone('b', day);
    expect(await counted(), (3, 2));
    await db.complete('b', day, zone);
    expect(await counted(), (2, 2));
  });
}
