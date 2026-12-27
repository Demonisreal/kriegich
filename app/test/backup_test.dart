import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show PlatformException, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/backup.dart';
import 'package:schritt/data/cipher.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/pair_tables.dart' show PairState;
import 'package:schritt/data/passwords.dart';
import 'package:schritt/data/proofs.dart';
import 'package:schritt/features/settings/backup_sheet.dart';
import 'package:schritt/pair/together.dart';
import 'package:schritt/pair/vault.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind, Complaint, Rated, Substance;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/account.dart';
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/theme.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fake_server.dart';
import 'keystore.dart';

const key = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Directory cache;
  late AppDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    dir = Directory.systemTemp.createTempSync('schritt_backup_');
    cache = Directory('${dir.path}/cache')..createSync();
    db = await AppDb.open(File('test/assets/db/schritt-v1.db').copySync('${dir.path}/schritt.db'), key);
  });
  tearDown(() async {
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<File> write(String password) => writeBackup(db, password, readKey: () async => key, dir: () async => cache);

  Database open(File f, String password) {
    final raw = sqlite3.open(f.path, mode: OpenMode.readOnly);
    addTearDown(raw.close);
    unlockWith(raw, password);
    return raw;
  }

  Map<String, List<List<Object?>>> rows(Database raw) => {
    for (final t in raw.select("SELECT name FROM sqlite_master WHERE type = 'table'"))
      t['name'] as String: [for (final row in raw.select('SELECT * FROM "${t['name']}"')) row.values],
  };

  test('öffnet nur mit dem Passwort, enthält jede Zeile und ist kein Klartext', () async {
    final photo = Uint8List.fromList([255, 216, 1, 2, 3]);
    Directory('${dir.path}/wake/thumbs').createSync(recursive: true);
    File('${dir.path}/wake/thumbs/a.jpg').writeAsBytesSync(photo);
    await db.saveTarget(
      name: 'Kaffeemaschine',
      threshold: 0.7,
      refs: [
        for (final id in ['a', 'weg', 'auch-weg'])
          RefDraft(id: id, thumbPath: 'wake/thumbs/$id.jpg', embedding: Float32List(2), model: 'm'),
      ],
    );

    final today = DateTime.now().toIso8601String().substring(0, 10);
    await db.saveDayLog(
      today,
      const DayLogDraft(
        elevated: true,
        consumption: {Substance.alcohol: 2},
        symptoms: {Complaint.tremor: 1},
        appetite: 4,
      ),
    );
    await db.saveWeight(today, 81400);
    final task = (await db.liveTasks()).first.id;
    await db.saveTaskNote(task, today, 'Ging gut');
    await db.rate(Rated(taskId: task, day: today), (mastery: 3, pleasure: null));
    await db.addSituation(at: DateTime.now(), situation: 'Anruf');
    final now = DateTime.now();
    await db
        .into(db.meds)
        .insert(
          MedsCompanion.insert(
            id: 'm',
            name: 'Mittel A',
            dose: const Value(''),
            perIntake: 1,
            startDay: today,
            updatedAt: now,
          ),
        );
    await db
        .into(db.medSlots)
        .insert(
          MedSlotsCompanion.insert(
            id: 's',
            medId: 'm',
            fromDay: today,
            slots: '[480,1200]',
            pieces: const Value('[1.0,2.0]'),
            updatedAt: now,
          ),
        );
    final session = await db.saveAppointment(title: 'Therapie', at: DateTime.now(), kind: ApptKind.therapy);
    await db.saveSessionReview(session, overall: 4);

    const password = 'anker-birke-dose-eule-fluss-garten';
    final file = await write(password);
    final day = DateTime.now().toIso8601String().substring(0, 10);
    expect(file.path, '${cache.path}/Kriegich-sicherung-$day.db');
    expect(cache.listSync(), hasLength(1));

    final raw = open(file, password);
    final saved = rows(raw);
    // die Vorschaubilder kommen dazu, ein fehlendes stört nicht
    expect(saved.remove(backupThumbs), [
      ['wake/thumbs/a.jpg', photo],
    ]);
    final live = sqlite3.open('${dir.path}/schritt.db', mode: OpenMode.readOnly);
    unlock(live, key);
    final there = rows(live);
    expect(saved, there);
    expect(saved['checkups'], isNotEmpty);
    live.close();
    for (final table in [
      'tasks',
      'consumption',
      'symptoms',
      'appetite',
      'weights',
      'session_reviews',
      'task_notes',
      'task_ratings',
      'situations',
    ]) {
      expect(saved[table], isNotEmpty, reason: table);
    }
    expect(raw.select('SELECT pieces FROM med_slots WHERE pieces IS NOT NULL').single.columnAt(0), '[1.0,2.0]');
    expect(raw.userVersion, db.schemaVersion);
    expect(raw.select('PRAGMA application_id').single.columnAt(0), backupId);

    for (final wrong in ['', 'anker-birke-dose-eule-fluss-gartem']) {
      expect(() => open(file, wrong), throwsA(isA<WrongKey>()));
    }
    final withDbKey = sqlite3.open(file.path);
    expect(() => unlock(withDbKey, key), throwsA(isA<WrongKey>()));
    withDbKey.close();

    final bytes = latin1.decode(file.readAsBytesSync());
    for (final plain in ['SQLite format 3', 'CREATE TABLE', 'Kaffeemaschine', password, 'anker', key]) {
      expect(bytes, isNot(contains(plain)));
    }
    // die laufende Datenbank behält ihren Schlüssel
    expect(await db.liveTasks(), isNotEmpty);
  });

  test('Notiz, Foto-Nachweis und Ort sind darin, das Foto selbst und ein laufender Timer nicht', () async {
    final [first, second, ...] = [for (final t in await db.liveTasks()) t.id];
    File('${dir.path}/photos/proofs/a.jpg')
      ..createSync(recursive: true)
      ..writeAsBytesSync([255, 216, 1]);
    await db.complete(first, '2026-12-22', 'Europe/Berlin', proof: ProofDraft.note('Mit Musik'));
    await db.complete(second, '2026-12-22', 'Europe/Berlin', proof: const ProofDraft.photo('photos/proofs/a.jpg'));
    final at = DateTime(2026, 12, 23, 14);
    await db.into(db.places).insert(PlacesCompanion.insert(id: 'ort', name: 'Sport', lat: 50, lon: 8, updatedAt: at));
    await db
        .into(db.focusRuns)
        .insert(
          FocusRunsCompanion.insert(
            taskId: Value(first),
            localDay: '2026-12-23',
            startedAt: at,
            endsAt: at,
            minutes: 10,
          ),
        );
    const password = 'anker-birke-dose-eule-fluss-garten';
    final saved = rows(open(await write(password), password));
    expect(saved['proofs'], hasLength(2));
    expect('${saved['proofs']}', contains('Mit Musik'));
    expect(saved['places'], hasLength(1));
    expect(saved['focus_runs'], isEmpty);
    expect(saved[backupThumbs], isEmpty);
    // der Timer läuft weiter
    expect(await db.select(db.focusRuns).get(), hasLength(1));
  });

  test('von „Zu zweit“ kommt nur die Verbindung mit, sie fängt drüben von vorn an', () async {
    final now = DateTime.now();
    await db
        .into(db.pairs)
        .insert(
          PairsCompanion.insert(
            id: 'v',
            label: 'Zuhause',
            place: 1,
            cursor: const Value(7),
            state: PairState.open,
            updatedAt: now,
          ),
        );
    await db.into(db.pairItems).insert(PairItemsCompanion.insert(id: 'brot', pairId: 'v'));
    const password = 'anker-birke-dose-eule-fluss-garten';
    final raw = open(await write(password), password);
    expect(raw.select('SELECT label, cursor FROM pairs').single.values, ['Zuhause', 0]);
    expect(raw.select('SELECT * FROM pair_items'), isEmpty);
    expect(await db.select(db.pairItems).get(), hasLength(1));
  });

  test('Schlüssel und Marke der Verbindung stehen nicht in der Sicherung', () async {
    final store = Keystore()..plugIn();
    addTearDown(store.unplug);
    final server = FakeServer();
    final account = Account(server);
    await account.login('', '');
    await Together(db, server, const RustSealer(), account: account).invite(label: 'Zuhause', sameHome: true, ids: []);
    final now = (await readSecrets())!;
    const password = 'anker-birke-dose-eule-fluss-garten';
    final saved = '${rows(open(await write(password), password))}';
    expect(saved, contains('Zuhause'));
    for (final secret in [base64.encode(now.key), markOf(now.key), now.mark, hashOf(now.mark)]) {
      expect(saved, isNot(contains(secret)));
    }
  });

  test('Hochkommas, Umlaute und alles, was wie SQL aussieht', () async {
    for (final password in ["Mika's '' Müsli; DROP", '"; PRAGMA rekey = \'\'; --', "'''''''''''''''"]) {
      final file = await write(password);
      expect(open(file, password).select('SELECT count(*) FROM tasks').single.columnAt(0), greaterThan(0));
      expect(() => open(file, ''), throwsA(isA<WrongKey>()));
    }
  });

  test('leere und kurze Passwörter werden abgewiesen, es entsteht keine Datei', () async {
    for (final password in ['', ' ' * 20, 'kurz', 'a' * 14]) {
      await expectLater(write(password), throwsArgumentError);
    }
    expect(cache.listSync(), isEmpty);
  });

  test('Leerzeichen am Rand zählen nicht', () async {
    final file = await write('  fünfzehn Zeichen  ');
    expect(open(file, 'fünfzehn Zeichen').userVersion, db.schemaVersion);
  });

  test('ein Fehler nennt weder Passwort noch SQL und lässt nichts liegen', () async {
    const password = 'geheim-geheim-geheim';
    Object? error;
    try {
      // der Schlüssel passt nicht, das Umschlüsseln scheitert
      await writeBackup(db, password, readKey: () async => key.replaceFirst('00', 'ff'), dir: () async => cache);
    } catch (e, s) {
      error = e;
      expect('$e$s', isNot(contains(password)));
      expect('$e$s', isNot(contains('PRAGMA')));
    }
    expect(error, isA<BackupFailed>());
    expect(cache.listSync(), isEmpty);
  });

  test('Reste löscht ein Start ab dem Tag danach, auch die Kopie von share_plus', () async {
    final yesterday = DateTime.now().subtract(const Duration(hours: 25));
    for (final name in [
      'Kriegich-sicherung-2026-12-01.db',
      'Kriegich-sicherung-2026-12-01.db.part',
      'schritt-13.apk',
    ]) {
      File('${cache.path}/$name')
        ..writeAsStringSync('x')
        ..setLastModifiedSync(yesterday);
    }
    File('${cache.path}/share_plus/Kriegich-sicherung-2026-12-01.db')
      ..createSync(recursive: true)
      ..setLastModifiedSync(yesterday);
    File('${cache.path}/Kriegich-sicherung-2026-12-02.db').writeAsStringSync('lädt noch hoch');
    await clearBackups(dir: () async => cache);
    expect(
      {for (final f in cache.listSync(recursive: true).whereType<File>()) f.uri.pathSegments.last},
      {'schritt-13.apk', 'Kriegich-sicherung-2026-12-02.db'},
    );
  });

  test('Wortliste: mindestens 1024 verschiedene, kurz und ohne Umlaute', () async {
    final words = await loadWords();
    expect(words.toSet(), hasLength(words.length));
    expect(words.length, greaterThanOrEqualTo(1024));
    for (final word in words) {
      expect(word, matches(RegExp(r'^[a-z]{3,8}$')));
    }
    final password = newPassword(words);
    expect(password.split('-'), hasLength(6));
    // als Menge, ein Wort darf doppelt gezogen werden
    expect(words, containsAll(password.split('-').toSet()));
    expect(longEnough(password), isTrue);
    expect(newPassword(words), isNot(password));
  });

  group('Blatt', () {
    final asked = <String>[];
    var shared = true;
    Object? fails;
    late _Keeper keeper;

    setUp(() {
      asked.clear();
      keeper = _Keeper();
      shared = true;
      fails = null;
      rootBundle.clear();
    });

    Future<void> show(WidgetTester tester, {double scale = 1}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.dark),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showBackupSheet(
                  context,
                  db,
                  write: (_, password) async {
                    asked.add(password);
                    if (fails != null) throw fails!;
                    return File('x');
                  },
                  share: (_) async => shared,
                  passwords: keeper,
                ),
                child: const Text('auf'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('auf'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }

    String words(WidgetTester tester) => tester.widget<SelectableText>(find.byType(SelectableText)).data!;

    testWidgets('sechs Wörter stehen da, bis Mika sie notiert hat', (tester) async {
      await show(tester);
      final password = words(tester);
      expect(password.split('-'), hasLength(6));
      expect(find.textContaining('Ohne das Passwort lässt sich die Sicherung nicht öffnen.'), findsOneWidget);

      await tester.runAsync(() => db.setGoal(1, '2026-01-01'));
      shared = false;
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(find.text('Speichern'), findsOneWidget);
      final due = await tester.runAsync(() async => db.backupDue(await db.today()));
      expect(due, isTrue);

      shared = true;
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(asked, [password, password]);
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      final later = await tester.runAsync(() async => db.backupDue(await db.today()));
      expect(later, isFalse);
      expect(words(tester), password);
      expect(find.textContaining('Das Passwort steht nur jetzt hier'), findsOneWidget);
      await tester.tap(find.text('Notiert'));
      await tester.pumpAndSettle();
      expect(find.text('Sicherung speichern'), findsNothing);
    });

    testWidgets('eigenes Passwort erst ab 15 Zeichen', (tester) async {
      await show(tester);
      await tester.tap(find.text('Eigenes Passwort nehmen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(find.text('Dein Passwort braucht mindestens 15 Zeichen.'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'nur 14 Zeichen');
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(asked, isEmpty);

      await tester.enterText(find.byType(TextField), 'jetzt sind es genug');
      await tester.pump();
      expect(find.text('Dein Passwort braucht mindestens 15 Zeichen.'), findsNothing);
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(asked, ['jetzt sind es genug']);
    });

    testWidgets('ein Fehler nennt keine Einzelheiten und lässt sich wiederholen', (tester) async {
      await show(tester);
      fails = SqliteException(
        extendedResultCode: 1,
        message: 'x',
        causingStatement: "PRAGMA rekey = '${words(tester)}'",
      );
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Die Sicherung hat nicht geklappt.'), findsOneWidget);
      expect(find.textContaining('PRAGMA'), findsNothing);
      fails = null;
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(find.text('Notiert'), findsOneWidget);
    });

    testWidgets('Passwort geht in den Passwortmanager oder in die Zwischenablage', (tester) async {
      await show(tester);
      final password = words(tester);
      await tester.tap(find.text('Im Passwortmanager speichern'));
      await tester.pumpAndSettle();
      expect(keeper.saved.values, [password]);
      expect(keeper.saved.keys.single, matches(r'^Sicherung \d{4}-\d\d-\d\d \d\d:\d\d:\d\d$'));
      expect(find.text('Das Passwort liegt im Passwortmanager.'), findsOneWidget);

      await tester.tap(find.text('Kopieren'));
      await tester.pumpAndSettle();
      expect(keeper.copied, [password]);
      expect(find.text('Kopiert.'), findsOneWidget);
    });

    testWidgets('abgebrochen sagt nichts, ohne Passwortmanager steht da, was noch geht', (tester) async {
      await show(tester);
      keeper.answer = false;
      await tester.tap(find.text('Im Passwortmanager speichern'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Passwort liegt'), findsNothing);

      keeper.fails = PlatformException(code: 'x');
      await tester.tap(find.text('Im Passwortmanager speichern'));
      await tester.pumpAndSettle();
      expect(find.textContaining('nicht angenommen. Kopier es'), findsOneWidget);
    });

    testWidgets('solange der Passwortmanager offen ist, geht nichts anderes', (tester) async {
      await show(tester);
      keeper.open = Completer();
      await tester.tap(find.text('Im Passwortmanager speichern'));
      await tester.pump();
      await tester.tap(find.text('Im Passwortmanager speichern'));
      await tester.tap(find.text('Eigenes Passwort nehmen'));
      await tester.tap(find.text('Speichern'));
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      expect(asked, isEmpty);
      keeper.open!.complete();
      await tester.pumpAndSettle();
      expect(keeper.saves, 1);
      expect(find.text('Das Passwort liegt im Passwortmanager.'), findsOneWidget);
    });

    testWidgets('ein zu kurzes eigenes Passwort wird nicht weggelegt', (tester) async {
      await show(tester);
      await tester.tap(find.text('Eigenes Passwort nehmen'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'zu kurz');
      await tester.tap(find.text('Kopieren'));
      await tester.pumpAndSettle();
      expect(keeper.copied, isEmpty);
      expect(find.text('Dein Passwort braucht mindestens 15 Zeichen.'), findsOneWidget);
    });

    testWidgets('Schrift 200 % und schmal', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final semantics = tester.ensureSemantics();
      await show(tester, scale: 2);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      semantics.dispose();
    });
  });
}

class _Keeper extends Passwords {
  final saved = <String, String>{};
  final copied = <String>[];
  var answer = true;
  PlatformException? fails;
  Completer<void>? open;
  var saves = 0;

  @override
  Future<bool> save(String name, String password) async {
    saves++;
    await open?.future;
    if (fails != null) throw fails!;
    if (answer) saved[name] = password;
    return answer;
  }

  @override
  Future<void> copy(String password) async => copied.add(password);
}
