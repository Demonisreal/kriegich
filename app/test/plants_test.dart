import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/plants.dart';
import 'package:schritt/features/plants/plants.dart';
import 'package:schritt/src/rust/api/plants.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/api.dart' show Species;

import 'fakes.dart';

final kinds = PlantKinds.read(File('assets/plants/de.json').readAsStringSync());

void main() {
  late AppDb db;
  const day = '2026-12-22';

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(plantsOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> add(String name, {String? watered, String? photo, String added = '2026-12-01'}) => db.addPlant(
    PlantsCompanion(name: Value(name), addedDay: Value(added), photo: Value(photo)),
    watered: watered,
  );

  Future<List<(String, PlantAct)>> log() async => [for (final e in await db.plantEvents()) (e.day, e.what)];

  test('anlegen schreibt den letzten Gießtag und das Foto mit, sonst nichts', () async {
    await add('Monstera');
    expect(await log(), isEmpty);
    await add('Efeu', watered: '2026-12-19', photo: 'photos/plants/a.jpg');
    expect(await log(), [('2026-12-01', PlantAct.photo), ('2026-12-19', PlantAct.watered)]);
  });

  test('zweimal „Gegossen“ am Tag ist ein Eintrag, Rückgängig nimmt nur den eigenen zurück', () async {
    final [monstera, ivy] = [await add('Monstera'), await add('Efeu')];
    await db.markPlants([monstera], day, PlantAct.watered);
    final undo = await db.markPlants([monstera, ivy], day, PlantAct.watered);
    expect(await log(), hasLength(2));
    await undo();
    final left = await db.plantEvents();
    expect([for (final e in left) e.plantId], [monstera]);
  });

  test('neues Foto kommt dazu, Rückgängig zeigt wieder das alte', () async {
    final id = await add('Monstera', photo: 'photos/plants/alt.jpg');
    final undo = await db.changePlant(id, const PlantsCompanion(photo: Value('photos/plants/neu.jpg')), day);
    expect([for (final e in await db.plantEvents()) e.photo], ['photos/plants/alt.jpg', 'photos/plants/neu.jpg']);
    // dieselbe Datei noch einmal gespeichert ist kein neues Foto
    await db.changePlant(id, const PlantsCompanion(photo: Value('photos/plants/neu.jpg')), day);
    expect(await db.plantEvents(), hasLength(2));
    await undo();
    expect((await db.livePlants()).single.photo, 'photos/plants/alt.jpg');
    expect(await db.plantEvents(), hasLength(1));
  });

  test('„Sieht nicht gut aus“ steht je Tag einmal da und lässt sich abwählen', () async {
    final id = await add('Monstera');
    await db.noteTrouble(id, '2026-12-20', 'Gelbe Blätter');
    await db.noteTrouble(id, day, 'Gelbe Blätter');
    await db.noteTrouble(id, day, 'Kleine Fliegen');
    expect(
      [for (final e in await db.plantEvents()) (e.day, e.note)],
      [('2026-12-20', 'Gelbe Blätter'), (day, 'Kleine Fliegen')],
    );
    await db.noteTrouble(id, day, null);
    expect(await db.plantEvents(), hasLength(1));
  });

  group('Heute und Kachel', () {
    Future<(String, bool)> tile() async {
      final t = await plantsStatus(db, day);
      return (t.text, t.due);
    }

    test('nichts eingetragen, versorgt, eine, mehrere, abgelehnt, aus', () async {
      expect((await tile(), await plantAsk(db, day)), (('Noch keine', false), null));
      final id = await add('Monstera', watered: '2026-12-20');
      expect((await tile(), await plantAsk(db, day)), (('Alle versorgt', false), null));

      await add('Efeu');
      expect(await tile(), ('Mal nach dem Efeu schauen', true));
      expect((await plantAsk(db, day))!.text, 'Fühl mal bei dem Efeu, ob die Erde trocken ist.');

      await db.dropPlant(id);
      for (var i = 0; i < 6; i++) {
        await add('Topf $i');
      }
      expect(await tile(), ('Mal bei den Pflanzen fühlen', true));
      expect((await plantAsk(db, day))!.text, '7 Pflanzen könnten Wasser brauchen.');

      await db.dismissHint(day, plantRowKey);
      expect(await plantAsk(db, day), isNull);
      expect(await tile(), ('Mal bei den Pflanzen fühlen', false));
      expect(await plantAsk(db, '2026-12-23'), isNotNull);

      await db.savePrefs(const SettingsCompanion(plantsOn: Value(false)));
      expect((await tile(), await plantAsk(db, '2026-12-23')), (('Aus', false), null));
    });

    test('drei Wochen später steht dieselbe ruhige Zeile da', () async {
      await add('Monstera', watered: '2026-12-01');
      final text = (await plantAsk(db, day))!.text;
      expect(text, 'Fühl mal bei der Monstera, ob die Erde trocken ist.');
      expect((await plantAsk(db, '2027-01-12'))!.text, text);
    });

    test('jede Art aus der Liste hat ihren Artikel, eigene Namen stehen in Anführungszeichen', () {
      for (final k in kinds.kinds) {
        expect((count: 1, name: k.name).text, matches('bei (der|dem) ${k.name},'), reason: k.name);
      }
      expect((count: 1, name: 'Fensterpflanze').text, 'Fühl mal bei „Fensterpflanze“, ob die Erde trocken ist.');
    });
  });

  group('Art', () {
    test('nur bei gleichem Namen', () {
      expect(kinds.named(' monstera ')!.name, 'Monstera');
      expect(kinds.named('Efeutute')!.name, 'Efeutute');
      for (final own in ['Monstera Küche', 'Mein Efeu', 'Kakteen', '', null]) {
        expect(kinds.named(own), isNull, reason: own);
      }
    });

    test('beim Umbenennen bleibt sie, solange ihr Name noch drinsteht', () {
      expect(kinds.renamed('Monstera Küche', was: 'Monstera')!.name, 'Monstera');
      expect(kinds.renamed('kleiner Efeu', was: 'Efeu')!.name, 'Efeu');
      expect(kinds.renamed('Efeutute', was: 'Efeu')!.name, 'Efeutute');
      expect(kinds.renamed('Efeutüte groß', was: 'Efeu'), isNull);
      expect(kinds.renamed('Fensterpflanze', was: 'Monstera'), isNull);
      expect(kinds.renamed('Monstera Küche', was: null), isNull);
      expect(kinds.renamed('Monstera und Efeu', was: 'Monstera'), isNull);
      expect(kinds.renamed('Monstera neben Efeutute', was: 'Efeutute'), isNull);
    });

    test('vom Foto: die Liste gilt vor der KI, auch über den botanischen Namen, nichts doppelt', () {
      final found = kinds.guesses(const [
        Species(name: 'Fensterblatt', botanical: 'monstera deliciosa', light: 'sonnig', summerDays: 3, winterDays: 3),
        Species(name: 'Monstera', water: 'viel'),
        Species(name: 'Flamingoblume', light: 'hell', summerDays: 200, winterDays: 0),
        Species(name: ' '),
        Species(name: 'Zyperngras', summerDays: 2),
        Species(name: 'Kentiapalme'),
      ]);
      expect([for (final g in found) g.name], ['Monstera', 'Flamingoblume', 'Zyperngras']);
      expect((found[0].kind!.name, found[0].light, found[0].days), ('Monstera', 'hell', (summer: 7, winter: 14)));
      expect((found[1].kind, found[1].light, found[1].days), (null, 'hell', (summer: 90, winter: 1)));
      expect(found[2].days, isNull);
    });
  });

  group('Giftig', () {
    test('vom Foto: Warnung ohne Wenn, „nicht giftig“ nur mit Vorbehalt, im Zweifel nicht belegt', () {
      const open = ['Ob sie giftig ist, ist nicht belegt.'];
      const yes = ['Giftig für Katzen, Hunde und Menschen.'];
      List<String> of(String name, String art) {
        final kind = kinds.named(art);
        return kinds.toxicFor(name, kind, PlantGuess(name: art, kind: kind));
      }

      expect(of('Calathea Bad', 'Calathea'), [
        'Stimmt die Art Calathea, ist sie laut Quelle nicht giftig für Katzen, Hunde und Menschen. '
            'Ein Foto kann täuschen.',
      ]);
      expect(of('Basilikum Küche', 'Basilikum'), [
        'Stimmt die Art Basilikum, ist sie laut Quelle nicht giftig für Katzen und Hunde. Ein Foto kann täuschen.',
        'Ob sie für Menschen giftig ist, ist nicht belegt.',
      ]);
      for (final name in ['Fensterpflanze', 'Dieffenbachie', 'Grünlilie im Bad']) {
        expect(of(name, 'Calathea'), open, reason: name);
      }
      for (final name in ['Fensterpflanze', 'Dieffenbachie', 'Grünlilie im Bad']) {
        expect(of(name, 'Einblatt'), yes, reason: name);
      }
      expect(of('Calathea neben Efeu', 'Calathea'), yes);
      expect(of('Fensterpflanze', 'Flamingoblume'), open);
    });

    test('Sätze je Lebewesen', () {
      expect(toxicLines(kinds.named('Monstera')!.toxic), ['Giftig für Katzen, Hunde und Menschen.']);
      expect(toxicLines(kinds.named('Grünlilie')!.toxic), ['Laut Quelle nicht giftig für Katzen, Hunde und Menschen.']);
      expect(toxicLines(kinds.named('Basilikum')!.toxic), [
        'Laut Quelle nicht giftig für Katzen und Hunde.',
        'Ob sie für Menschen giftig ist, ist nicht belegt.',
      ]);
      for (final open in [kinds.named('Kaktus')!.toxic, null]) {
        expect(toxicLines(open), ['Ob sie giftig ist, ist nicht belegt.']);
      }
    });

    test('jede Angabe steht genauso in HERKUNFT.md', () {
      final proof = {
        for (final line in File('assets/plants/HERKUNFT.md').readAsLinesSync())
          if (line.split('|') case [_, final name, _, final cat, final dog, final human, _])
            name.trim(): [
              for (final cell in [cat, dog, human]) cell.trim().split(': '),
            ],
      };
      const words = {true: 'giftig', false: 'nicht giftig', null: 'unknown'};
      for (final k in kinds.kinds) {
        final cells = proof[k.name]!;
        expect(
          [for (final c in cells) c.first],
          [
            for (final toxic in [k.toxic.cat, k.toxic.dog, k.toxic.human]) words[toxic],
          ],
          reason: k.name,
        );
        for (final [word, source] in cells) {
          expect(source, word == 'unknown' ? 'kein Beleg' : contains('](https://'), reason: k.name);
        }
      }
    });
  });

  group('Sieht nicht gut aus', () {
    String? help(String word, {String? kind, String on = day}) => troubleHelp(word, kind: kind, day: on);

    test('ohne Ausnahme gilt für jede Art der allgemeine Satz', () {
      for (final MapEntry(key: word, value: text) in plantTroubles.entries) {
        expect((help(word), help(word, kind: 'Monstera')), (text, text));
      }
      expect(troubleHelp(null, day: day), isNull);
    });

    test('Kaktus: im Winter kaum Wasser, sonst wie alle', () {
      const word = 'Hängende Blätter';
      for (final month in ['11', '12', '01', '02']) {
        expect(
          help(word, kind: 'Kaktus', on: '2026-$month-15'),
          'Im Winter braucht er kaum Wasser. Ist die Erde noch feucht, gieß gar nicht.',
        );
      }
      for (final month in ['03', '10']) {
        expect(help(word, kind: 'Kaktus', on: '2026-$month-15'), plantTroubles[word]);
      }
    });

    test('die Arten mit eigenem Rat heißen in der Liste genauso', () {
      const own = [
        ('Kaktus', 'Hängende Blätter'),
        ('Orchidee', 'Hängende Blätter'),
        ('Calathea', 'Kleine Fliegen'),
        ('Calathea', 'Wächst nicht'),
        ('Basilikum', 'Kleine Fliegen'),
      ];
      for (final (name, word) in own) {
        final kind = kinds.kinds.where((k) => k.name == name).firstOrNull?.name;
        expect(kind, isNotNull, reason: name);
        expect(help(word, kind: kind), isNot(plantTroubles[word]), reason: name);
      }
    });

    test('Orchidee, Calathea und Basilikum', () {
      expect(
        help('Hängende Blätter', kind: 'Orchidee'),
        'Schau nach den Wurzeln. Sind sie braun und weich, war es zu nass.',
      );
      expect(help('Wächst nicht', kind: 'Calathea'), '${plantTroubles['Wächst nicht']} Direkte Sonne mag sie nicht.');
      for (final kind in ['Calathea', 'Basilikum']) {
        expect(help('Kleine Fliegen', kind: kind), contains('nur die Oberfläche antrocknen, nie den ganzen Ballen'));
      }
    });
  });

  test('der Schalter verspricht nichts über „Mehr“, die Kachel bleibt dort stehen', () {
    expect(plantsOff, 'Aus heißt: keine Pflanzen in Heute. Deine Pflanzen bleiben gespeichert.');
  });

  test('Datum statt Tageszahl', () {
    expect(wateredText(day, day), 'heute gegossen');
    expect(wateredText('2026-12-18', day), 'zuletzt gegossen am 18.\u00a0Dezember');
    expect(wateredText('2025-12-18', day), 'zuletzt gegossen am 18.\u00a0Dezember 2025');
    expect((moreText(4), moreText(9), moreText(10)), ('und 4 weitere', 'und 9 weitere', 'und weitere'));
  });
}
