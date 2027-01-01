import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/cabinet.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/fridge.dart';
import 'package:schritt/data/medical_words.dart';
import 'package:schritt/data/month.dart';
import 'package:schritt/data/never.dart';
import 'package:schritt/features/cabinet/cabinet.dart';
import 'package:schritt/features/food/food.dart';
import 'package:schritt/features/settings/export.dart';
import 'package:schritt/src/rust/api/cabinet.dart' show cabinetWord;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDb db;
  const day = '2027-03-10';

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn(day);
    await db.savePrefs(
      const SettingsCompanion(cabinetOn: Value(true), foodOn: Value(true), monthOn: Value(true), stashOn: Value(true)),
    );
  });
  tearDown(() => db.close());

  Future<CabinetRow> put(String name, {CabinetKind kind = CabinetKind.remedy, String? expires}) async {
    final had = {for (final c in await db.liveCabinet()) c.id};
    await db.saveCabinet((kind: kind, name: name, place: CabinetPlace.bath, placeName: '', expires: expires));
    return (await db.liveCabinet()).firstWhere((c) => !had.contains(c.id));
  }

  for (final (state, kind, after) in <(String, CabinetKind, Future<void> Function(CabinetRow))>[
    ('als Mittel', CabinetKind.remedy, (_) async {}),
    ('als Verband', CabinetKind.supply, (_) async {}),
    ('nach „Ist weg“', CabinetKind.remedy, (row) async => db.dropCabinet([row])),
    (
      'mit ausgeschaltetem Bereich',
      CabinetKind.remedy,
      (_) => db.savePrefs(const SettingsCompanion(cabinetOn: Value(false))),
    ),
  ]) {
    test('Lecktest $state: der Name geht nirgends hinaus', () async {
      const name = 'Quastelin';
      await after(await put(name, kind: kind, expires: '2026-11'));
      final ideas = await loadFoodIdeas();
      final input = await db.fridgeInput(ideas);
      expect(input.hidden, contains(name));
      // selbst mit Nährwerten und als Lebensmittel eingetragen
      await db.putOnList([(name: name, amount: null, unit: null, kind: GroceryKind.food, line: null)]);
      await db.update(db.groceries).write(const GroceriesCompanion(kcal100: Value(120)));
      expect((await db.foodToSend([name, 'Quark'], ideas, input)).send, ['Quark']);
      final drugs = await db.drugWords();
      expect(drugs.inName('Suppe mit $name'), isTrue);
      expect(drugs.inText('200 g Mehl\n1 $name'), name);
      expect((await db.medicalWords())('$name holen'), isTrue);

      await db.delete(db.shopping).go();
      await db.delete(db.groceries).go();
      final out = [
        await exportJsonText(db),
        ...(await exportCsvTexts(db, day)).values,
        await cabinetStatus(db),
        cabinetOver,
        for (final find in await db.monthFinds('2027-03-01', '2027-04-01')) '$find',
      ].join('\n');
      expect(out, isNot(contains(name)));
    });
  }

  test('die zwölf festen Wörter bleiben überall erlaubt', () async {
    for (final basic in CabinetBasic.values) {
      await put(cabinetWord(basic: basic), kind: CabinetKind.supply);
    }
    expect(await db.hiddenCabinet(), isEmpty);
  });

  // wer hier dazukommt, muss erst sagen, warum er Namen sehen darf
  test('nur diese Dateien lesen die Hausapotheke, und keine davon spricht mit einem Dienst', () {
    final readers = <String>{};
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') || file.path.contains('/rust/')) continue;
      final code = file.readAsStringSync();
      if (RegExp(r'liveCabinet\(|hiddenCabinet\(|cabinetItems\b').hasMatch(code)) readers.add(file.path);
    }
    expect(readers, {
      'lib/data/ask.dart',
      'lib/data/cabinet.dart',
      'lib/data/db.dart',
      'lib/data/db.g.dart',
      'lib/data/db.steps.dart',
      'lib/data/medical_words.dart',
      'lib/debug/sample_data.dart',
      'lib/features/ask/ask_answer.dart',
      'lib/features/cabinet/cabinet.dart',
      'lib/features/cabinet/cabinet_screen.dart',
    });
    for (final file in Directory('lib/features/cabinet').listSync().whereType<File>()) {
      expect(
        file.readAsStringSync(),
        isNot(anyOf(contains('open_food'), contains('sync/api.dart'), contains('account.dart'), contains('http'))),
      );
    }
  });

  test('„Rückgängig“ lässt die Zeile bis auf updatedAt, wie sie war', () async {
    final row = await put('Quastelin');
    Future<CabinetRow> now() => (db.select(db.cabinetItems)..where((c) => c.id.equals(row.id))).getSingle();
    for (final write in <Future<Future<void> Function()> Function()>[
      () => db.dropCabinet([row]),
      () => db.missCabinet(row),
      () => db.saveCabinet((
        kind: CabinetKind.supply,
        name: 'Anderes',
        place: CabinetPlace.other,
        placeName: 'Rucksack',
        expires: '2030-01',
      ), before: row),
    ]) {
      final undo = await write();
      expect((await now()).copyWith(updatedAt: row.updatedAt), isNot(row));
      await undo();
      expect((await now()).copyWith(updatedAt: row.updatedAt), row);
    }
  });

  test('ein zurückgenommener neuer Eintrag ist ganz weg und sperrt nichts', () async {
    final undo = await db.saveCabinet((
      kind: CabinetKind.remedy,
      name: 'Tippfehlr',
      place: null,
      placeName: '',
      expires: null,
    ));
    await undo();
    expect(await db.hiddenCabinet(), isEmpty);
  });

  test('„Heute“: Altes speichern macht ruhig, „Später“ 90 Tage, zurückgenommen steht die Zeile wieder da', () async {
    await put('Quastelin', expires: '2026-11');
    expect(await db.cabinetSpeaks(day), isFalse);
    await db.delete(db.hintsDismissed).go();
    expect(await db.cabinetSpeaks(day), isTrue);
    final (:until, :undo) = await db.quietCabinet(day);
    expect(until, '2027-06-08');
    expect(await db.cabinetSpeaks('2027-06-07'), isFalse);
    expect(await db.cabinetSpeaks('2027-06-08'), isTrue);
    // ein anderer weggetippter Hinweis räumt die Ruhe nicht weg
    await db.dismissHint(day, 'etwas');
    expect(await db.cabinetSpeaks(day), isFalse);
    await undo();
    expect(await db.cabinetSpeaks(day), isTrue);
    await db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
    expect(await db.cabinetSpeaks(day), isFalse);
  });

  test('Kachel: Aus, leer, einer, mehrere, nie „abgelaufen“', () async {
    expect(await cabinetStatus(db), 'Noch leer');
    await put('Quastelin', expires: '2026-11');
    expect(await cabinetStatus(db), '1\u00a0Eintrag');
    await put('Pflaster', kind: CabinetKind.supply);
    expect(await cabinetStatus(db), '2\u00a0Einträge');
    await db.savePrefs(const SettingsCompanion(cabinetOn: Value(false)));
    expect(await cabinetStatus(db), 'Aus');
  });
}
