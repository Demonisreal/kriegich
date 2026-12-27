import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/cause.dart';
import 'package:schritt/data/cipher.dart' show unlock;
import 'package:schritt/data/db.dart';
import 'package:schritt/features/start/locked_out_screen.dart';
import 'package:schritt/theme.dart';
import 'package:sqlite3/sqlite3.dart';

const keyA = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const keyB = 'ff0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

void main() {
  late Directory dir;
  late File file;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('schritt_db_');
    file = File('${dir.path}/schritt.db');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('cipherActive', () {
    expect(cipherActive(null), isFalse);
    expect(cipherActive(''), isFalse);
    expect(cipherActive('chacha20'), isTrue);
  });

  test('Datei ist verschlüsselt und öffnet mit demselben Schlüssel wieder', () async {
    final db = await AppDb.open(file, keyA);
    await db.setGoal(2, '2026-12-08');
    await db.close();

    expect(String.fromCharCodes(file.readAsBytesSync().take(15)), isNot('SQLite format 3'));

    final again = await AppDb.open(file, keyA);
    expect((await again.select(again.goals).getSingle()).goal, 2);
    await again.close();
  });

  test('x-Schreibweise ist der Rohschlüssel, nicht eine Passphrase', () async {
    await (await AppDb.open(file, keyA)).close();

    final raw = sqlite3.open(file.path)..execute("PRAGMA key = 'raw:$keyA'");
    expect(raw.select('SELECT count(*) AS n FROM sqlite_master').single['n'], greaterThan(0));
    raw.close();
  });

  test('falscher Schlüssel ergibt WrongKey', () async {
    await (await AppDb.open(file, keyA)).close();
    await expectLater(AppDb.open(file, keyB), throwsA(isA<WrongKey>()));
    // danach ist die Datei frei und öffnet mit dem richtigen Schlüssel
    await (await AppDb.open(file, keyA)).close();
  });

  test('scheitern die PRAGMAs, ist es nicht WrongKey, und der Schlüssel steht nirgends', () {
    for (final broken in ['PRAGMA cipher =', 'PRAGMA key']) {
      Object? thrown;
      try {
        unlock(_BrokenDb(broken), keyA);
      } catch (e) {
        thrown = e;
      }
      expect(thrown, isA<CipherBroken>());
      expect(causeOf(thrown!), 'CipherBroken 1');
      expect('$thrown', isNot(contains(keyA)));
    }
  });

  test('putAside benennt um und überschreibt nie', () async {
    for (final end in ['', '-wal', '-journal']) {
      File('${file.path}$end').writeAsStringSync('erste$end');
    }
    await putAside(file, await asideName(file));
    final now = DateTime.now();
    final day = '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    expect(file.existsSync(), isFalse);
    expect(File('${dir.path}/schritt-unlesbar-$day.db').readAsStringSync(), 'erste');
    expect(File('${dir.path}/schritt-unlesbar-$day.db-wal').readAsStringSync(), 'erste-wal');
    expect(File('${dir.path}/schritt-unlesbar-$day.db-journal').readAsStringSync(), 'erste-journal');

    file.writeAsStringSync('zweite');
    expect(await asideName(file), 'schritt-unlesbar-$day-2');
    await putAside(file, await asideName(file));
    expect(File('${dir.path}/schritt-unlesbar-$day.db').readAsStringSync(), 'erste');
    expect(File('${dir.path}/schritt-unlesbar-$day-2.db').readAsStringSync(), 'zweite');
  });

  testWidgets('Neu anfangen fragt einmal nach und lässt sich abbrechen', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: LockedOutScreen(onStartOver: () async => calls++),
      ),
    );
    expect(find.text('Deine Daten lassen sich gerade nicht öffnen.'), findsOneWidget);

    await tester.tap(find.text('Neu anfangen'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Deine Wecker und Erinnerungen sind danach aus, stell sie neu.'), findsOneWidget);
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(calls, 0);

    await tester.tap(find.text('Neu anfangen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Neu anfangen').last);
    await tester.pumpAndSettle();
    expect(calls, 1);
  });

  testWidgets('Hilfe zeigt die Nummern auch ohne Datenbank', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: buildTheme(Brightness.dark), home: const NoCipherScreen()));
    expect(find.text('Neu anfangen'), findsNothing);
    await tester.tap(find.text('Hilfe'));
    await tester.pumpAndSettle();
    expect(find.text('0800 111 0 111'), findsOneWidget);
    expect(find.text('112'), findsOneWidget);
  });

  testWidgets('scheitert Neu anfangen, steht da, was noch hilft, und der Knopf geht wieder', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: LockedOutScreen(onStartOver: () async => throw const FileSystemException('rename')),
      ),
    );
    expect(find.textContaining('Speicher lassen sich die Daten löschen'), findsNothing);
    await tester.tap(find.text('Neu anfangen'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Neu anfangen').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('Deine Daten sind noch da. Starte das Handy neu'), findsOneWidget);
    expect(find.textContaining('wird nichts gelöscht'), findsNothing);
    expect(find.textContaining('Das löscht alle Einträge auf diesem Handy endgültig'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Neu anfangen')).onPressed, isNotNull);
  });
}

class _BrokenDb implements Database {
  _BrokenDb(this.broken);

  final String broken;

  @override
  void execute(String sql, [List<Object?> parameters = const []]) {
    if (sql.startsWith(broken)) throw SqliteException(extendedResultCode: 1, message: 'nein', causingStatement: sql);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
