import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:schritt/data/db.dart';

const keyA = '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const keyB = 'ff0102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';

// dieselben Fälle wie test/db_open_test.dart, aber mit der SQLite-Bibliothek aus der APK
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late File file;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async {
    dir = await (await getTemporaryDirectory()).createTemp('db_open_');
    file = File('${dir.path}/schritt.db');
  });
  tearDown(() => dir.delete(recursive: true));

  test('Cipher ist im Build geladen', () async {
    final db = await AppDb.open(file, keyA);
    final cipher = await db.customSelect('PRAGMA cipher').getSingle();
    expect(cipherActive(cipher.data.values.first as String?), isTrue);
    await db.close();
  });

  test('Datei beginnt nicht mit SQLite format 3', () async {
    final db = await AppDb.open(file, keyA);
    await db.setGoal(2, '2026-12-08');
    await db.close();
    expect(String.fromCharCodes(file.readAsBytesSync().take(15)), isNot('SQLite format 3'));

    final again = await AppDb.open(file, keyA);
    expect((await again.select(again.goals).getSingle()).goal, 2);
    await again.close();
  });

  test('falscher Schlüssel ergibt WrongKey', () async {
    await (await AppDb.open(file, keyA)).close();
    await expectLater(AppDb.open(file, keyB), throwsA(isA<WrongKey>()));
  });
}
