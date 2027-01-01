import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/wardrobe.dart';
import 'package:schritt/features/wardrobe/wardrobe.dart';
import 'package:schritt/src/rust/api/wardrobe.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/sync/api.dart' show GarmentResp;

import 'fakes.dart';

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
    await db.savePrefs(const SettingsCompanion(wardrobeOn: Value(true)));
  });
  tearDown(() => db.close());

  Future<String> add(String name) =>
      db.addCloth(clothFrom(clothIdea(name) ?? ownCloth(name, ClothPart.top), today: '2026-12-01'));

  Future<List<(String, String, ClothAct)>> log() async => [
    for (final e in await db.clothEvents()) (e.clothId, e.day, e.what),
  ];

  Future<Basket> basket() async => clothBasket(
    clothes: [for (final c in await db.liveClothes()) clothFact(c)],
    log: [for (final e in await db.clothEvents()) clothMark(e)],
  );

  test('Sachen melden sich für die Kachel, Getragenes nicht', () async {
    final shirt = await add('T-Shirt');
    var heard = 0;
    final told = db.entries.listen((_) => heard++);
    await db.wear([shirt], day);
    await pumpEventQueue();
    expect(heard, 0);
    await db.dropCloth(shirt);
    await pumpEventQueue();
    expect(heard, 1);
    await db.dropCloth(shirt, deleted: false);
    await pumpEventQueue();
    expect(heard, 2);
    await told.cancel();
  });

  test('ein Vorschlag bringt Art, Wärme, Tragetage und Regen gleich mit', () async {
    await add('Winterschuhe');
    final boots = (await db.liveClothes()).single;
    expect((boots.part, boots.warmth, boots.wears, boots.rain), (ClothPart.shoes, 3, 0, true));
    expect((boots.occasions, boots.many, boots.tone, boots.care), (3, false, null, null));
    expect({for (final i in clothesIdeas) i.name}, hasLength(clothesIdeas.length));
    expect({for (final i in clothesIdeas) i.part}, ClothPart.values.toSet());
  });

  test('„Ziehe ich an“ ersetzt das Outfit des Tages, Rückgängig holt das alte zurück', () async {
    final [shirt, jeans, hoodie] = [await add('T-Shirt'), await add('Jeans'), await add('Hoodie')];
    await db.wear([shirt, jeans], '2026-12-21');
    await db.wear([shirt, jeans], day);
    final undo = await db.wear([hoodie, jeans], day);
    expect((await log()).toSet(), {
      (shirt, '2026-12-21', ClothAct.worn),
      (jeans, '2026-12-21', ClothAct.worn),
      (hoodie, day, ClothAct.worn),
      (jeans, day, ClothAct.worn),
    });
    await undo();
    expect((await log()).where((e) => e.$2 == day).toSet(), {(shirt, day, ClothAct.worn), (jeans, day, ClothAct.worn)});
  });

  test('ein Teil für sich: der Rest des Tages bleibt, Rückgängig holt das ersetzte zurück', () async {
    final [shirt, top, jeans] = [await add('T-Shirt'), await add('Top'), await add('Jeans')];
    Future<Set<String>> worn() async => {for (final (id, _, _) in await log()) id};
    await db.wear([shirt, jeans], day);
    final undo = await db.wearPiece(top, day, instead: [shirt]);
    expect(await worn(), {top, jeans});
    await undo();
    expect(await worn(), {shirt, jeans});
    final on = await db.takeOff(jeans, day);
    expect(await worn(), {shirt});
    await on();
    expect(await worn(), {shirt, jeans});
  });

  test('alles an: was schon dasteht, bleibt mit seiner Uhrzeit, Gewaschenes bleibt sauber', () async {
    final [shirt, jeans, top] = [await add('T-Shirt'), await add('Jeans'), await add('Top')];
    Future<Map<String, String>> rows() async => {
      for (final e in await db.clothEvents())
        if (e.what == ClothAct.worn) e.clothId: e.id,
    };
    await db.wear([shirt, top], day);
    final before = await rows();
    await db.markClothes([shirt], day, ClothAct.washed);
    final undo = await db.wear([shirt, jeans], day);
    expect(await rows(), {shirt: before[shirt], jeans: isNotNull});
    final now = await basket();
    expect([
      ...now.alone,
      ...now.colorless,
      ...now.rest,
      for (final load in now.loads) ...load.ids,
    ], isNot(contains(shirt)));
    await undo();
    expect(await rows(), before);
  });

  test('inzwischen Gewaschenes bleibt sauber, wenn ein anderes Teil dazukommt', () async {
    final [shirt, jeans] = [await add('T-Shirt'), await add('Jeans')];
    await db.wearPiece(shirt, day);
    await db.markClothes([shirt], day, ClothAct.washed);
    await db.wearPiece(jeans, day);
    expect((await basket()).colorless, isEmpty);
  });

  test('„In die Wäsche“ zweimal steht einmal da, „Gewaschen“ mit Rückgängig für alle', () async {
    final [shirt, jeans] = [await add('T-Shirt'), await add('Jeans')];
    await db.markClothes([shirt], day, ClothAct.basket);
    await db.markClothes([shirt], day, ClothAct.basket);
    expect(await log(), hasLength(1));
    await db.markClothes([jeans], day, ClothAct.basket);
    expect((await basket()).colorless.toSet(), {shirt, jeans});
    final undo = await db.markClothes([shirt, jeans], day, ClothAct.washed);
    expect((await basket()).colorless, isEmpty);
    await undo();
    expect((await basket()).colorless.toSet(), {shirt, jeans});
  });

  test('gefundene Outfits: jedes nur einmal, auch ein abgelehntes; gefragt gelten alle als kombiniert', () async {
    final ids = [
      for (final name in ['Hemd', 'Jeans', 'Sneaker'])
        await db.addCloth(clothFrom(clothIdea(name)!, today: '2036-12-01')),
    ];
    final [a, b, c] = ids;
    expect(
      await db.keepMatches(ids, [
        (ids: [a, b], why: 'Eins.', style: null),
        (ids: [b, a], why: 'Zwei.', style: null),
      ]),
      1,
    );
    final first = (await db.liveMatches()).single;
    expect(matchPieces(first), [a, b]);
    expect((first.why, first.refused), ('Eins.', false));
    expect((await db.askedClothes()).keys, unorderedEquals(ids));

    final back = await db.refuseOutfit([a, b]);
    expect(
      await db.keepMatches(
        [a, b],
        [
          (ids: [a, b], why: 'Noch mal.', style: null),
          (ids: [a, b, c], why: 'Drei.', style: null),
        ],
      ),
      1,
    );
    expect({for (final m in await db.liveMatches()) m.why: m.refused}, {'Drei.': false, 'Eins.': true});
    await back();
    expect([for (final m in await db.liveMatches()) m.refused], [false, false]);
  });

  test('„Wie schick?“, Empfindliches und Note kommen bei der Regel an', () async {
    final shirt = await add('Hemd'), jeans = await add('Jeans');
    await db.changeCloth(shirt, const ClothesCompanion(tone: Value(Tone.light), delicate: Value(true)));
    await db.changeCloth(jeans, const ClothesCompanion(tone: Value(Tone.dark), formal: Value(3)));
    expect([for (final c in await db.liveClothes()) clothFact(c).formal], [4, 3]);
    await db.markClothes([shirt, jeans], day, ClothAct.basket);
    final dirty = await basket();
    expect(
      [dirty.alone, dirty.rest],
      [
        [shirt],
        [jeans],
      ],
    );

    await db.keepMatches(
      [shirt, jeans],
      [
        (ids: [shirt, jeans], why: 'Eins.', style: null),
      ],
    );
    await db.update(db.clothMatches).write(const ClothMatchesCompanion(style: Value(8)));
    expect(clothMatch((await db.liveMatches()).single).style, 8);
    expect([for (final o in Office.values) officeSpan(o)], [(2, 4), (3, 4), (4, 5)]);
  });

  test('ohne eigenen Wert zählt die Vorlage, Eigenes hat keinen', () {
    expect([for (final i in clothesIdeas) formalOf(i.name, null)], everyElement(isNotNull));
    expect(
      [formalOf(' hoodie ', null), formalOf('Hemd', 2), formalOf('Leinenhemd', null), formalOf('Neue Sache', null)],
      [2, 2, null, null],
    );
  });

  test('empfindlich sagt schon der Name, Baumwolle nicht', () async {
    for (final (name, tender) in [
      ('Wollpullover', true),
      ('Seidenbluse', true),
      ('Leinensakko', true),
      ('Baumwollhemd', false),
      ('Pullover aus Baumwolle', false),
      ('Baumwoll-Seide-Shirt', true),
      ('Kleid', false),
      for (final kind in ['Schlaf', 'Jogging', 'Trainings', 'Bade', 'Haus', 'Strampel']) ('${kind}anzug', false),
      ('Anzug', true),
      ('Schlafanzug aus Seide', true),
    ]) {
      await add(name);
      expect(clothFact((await db.liveClothes()).last).delicate, tender, reason: name);
    }
  });

  test('die Note gehört erst zu genau diesen Teilen, sonst zu dem Outfit der Regel, solange seine dastehen', () async {
    await db.keepMatches([], [
      (ids: ['hemd', 'jeans'], why: 'Zwei.', style: 7),
      (ids: ['hemd', 'jeans', 'schuhe'], why: 'Drei.', style: 9),
      (ids: ['hemd', 'jeans', 'jacke'], why: 'Mit Jacke.', style: 8),
    ]);
    final all = await db.liveMatches();
    String id(String why) => all.firstWhere((m) => m.why == why).id;
    String? told(Set<String> shown, String of, List<String> picked) =>
        matchFor(all, shown, matchId: id(of), picked: picked)?.why;
    expect(told({'hemd', 'jeans', 'schuhe'}, 'Zwei.', ['hemd', 'jeans', 'schuhe']), 'Drei.');
    expect(told({'hemd', 'jeans', 'stiefel'}, 'Zwei.', ['hemd', 'jeans', 'schuhe']), 'Zwei.');
    // warm genug ohne Jacke, sie fehlt dann nicht
    expect(told({'hemd', 'jeans', 'stiefel'}, 'Mit Jacke.', ['hemd', 'jeans', 'schuhe']), 'Mit Jacke.');
    expect(told({'hemd', 'rock', 'schuhe'}, 'Zwei.', ['hemd', 'jeans', 'schuhe']), isNull);
    await db.refuseOutfit(['hemd', 'jeans', 'schuhe']);
    final left = await db.liveMatches();
    expect(matchFor(left, {'hemd', 'jeans', 'schuhe'}, matchId: null, picked: ['hemd', 'jeans', 'schuhe']), isNull);
  });

  test('ein bekanntes Outfit bekommt Note und Satz, „Passt nicht“ bleibt', () async {
    final ids = [await add('Hemd'), await add('Jeans')];
    await db.keepMatches(ids, [(ids: ids, why: 'Alt.', style: null)]);
    await db.refuseOutfit(ids);
    expect(await db.keepMatches(ids, [(ids: ids.reversed.toList(), why: 'Neu.', style: 8)]), 0);
    // ein alter Server schickt keine Note, die vorhandene bleibt
    expect(await db.keepMatches(ids, [(ids: ids, why: 'Ohne.', style: null)]), 0);
    final m = (await db.liveMatches()).single;
    expect((m.why, m.style, m.refused), ('Neu.', 8, true));
  });

  test('„Behalten“ legt an oder hebt „Passt nicht“ auf, beides mit Rückgängig', () async {
    Future<List<Object?>> rows() async => [
      for (final m in await db.liveMatches()) (matchPieces(m).join(), m.why, m.style, m.refused),
    ];
    final gone = await db.keepOutfit(['a', 'b'], why: 'Eins.', style: 7);
    expect(await rows(), [('ab', 'Eins.', 7, false)]);
    await gone!();
    expect(await rows(), isEmpty);

    await db.keepOutfit(['a', 'b'], why: 'Eins.', style: 7);
    await db.refuseOutfit(['a', 'b']);
    final back = await db.keepOutfit(['b', 'a'], why: 'Zwei.', style: 9);
    expect(await rows(), [('ab', 'Zwei.', 9, false)]);
    await back!();
    expect(await rows(), [('ab', 'Eins.', 7, true)]);
  });

  group('Selbst gespeichert und „Passt nicht“', () {
    late String shirt, jeans, sneakers, boots;
    setUp(() async {
      [shirt, jeans, sneakers, boots] = [
        for (final name in ['Hemd', 'Jeans', 'Sneaker', 'Winterschuhe']) await add(name),
      ];
    });
    Future<Map<String, (String, int?, bool)>> rows() async => {
      for (final m in await db.liveMatches())
        [
          for (final id in matchPieces(m)) {shirt: 'h', jeans: 'j', sneakers: 's', boots: 'w'}[id],
        ].join(): (
          m.why,
          m.style,
          m.refused,
        ),
    };

    test('ohne Satz und Note gespeichert, ein zweites Mal passiert nichts', () async {
      expect(await db.keepOutfit([shirt, jeans]), isNotNull);
      expect(await rows(), {'hj': ('', null, false)});
      expect(await db.keepOutfit([jeans, shirt]), isNull);
      expect(await rows(), {'hj': ('', null, false)});
    });

    test('Claudes Urteil bleibt stehen, wenn Mika dasselbe selbst speichert', () async {
      await db.keepMatches([], [
        (ids: [shirt, jeans], why: 'Klar.', style: 8),
      ]);
      expect(await db.keepOutfit([shirt, jeans]), isNull);
      await db.refuseOutfit([shirt, jeans]);
      final back = await db.keepOutfit([shirt, jeans]);
      expect(await rows(), {'hj': ('Klar.', 8, false)});
      await back!();
      expect(await rows(), {'hj': ('Klar.', 8, true)});
    });

    test('Speichern hebt auch die Ablehnung mit anderen Schuhen auf', () async {
      await db.refuseOutfit([shirt, jeans, sneakers]);
      await db.keepMatches([], [
        (ids: [shirt, jeans, boots], why: 'Fest.', style: 7),
      ]);
      await db.refuseOutfit([shirt, jeans, boots]);
      expect(await rows(), {'hjs': ('', null, true), 'hjw': ('Fest.', 7, true)});

      final back = await db.keepOutfit([shirt, jeans]);
      // die reine Ablehnung ist weg, Claudes Outfit gilt wieder
      expect(await rows(), {'hj': ('', null, false), 'hjw': ('Fest.', 7, false)});
      await back!();
      expect(await rows(), {'hjs': ('', null, true), 'hjw': ('Fest.', 7, true)});
    });

    test('was von einem Outfit zählt, sieht die Regel genauso', () async {
      final all = {for (final c in await db.liveClothes()) c.id: c};
      final facts = [for (final c in all.values) clothFact(c)];
      final dress = await db.addCloth(clothFrom(clothIdea('Kleid')!, today: '2026-07-14'));
      all[dress] = (await db.liveClothes()).firstWhere((c) => c.id == dress);
      facts.add(clothFact(all[dress]!));
      final some = [
        [shirt, jeans],
        [shirt, jeans, sneakers],
        [shirt, jeans, boots],
        [dress],
        [dress, sneakers],
        [dress, boots],
      ];
      Set<String> look(List<String> ids) => {
        for (final c in lookOf([for (final id in ids) all[id]!])) c.id,
      };
      for (final a in some) {
        for (final b in some) {
          expect(
            setEquals(look(a), look(b)),
            clothSameLook(clothes: facts, a: a, b: b),
            reason: '$a $b',
          );
        }
      }
    });

    test('ein Outfit der Regel wird als abgelehnte Zeile gemerkt, mit Rückgängig', () async {
      final back = await db.refuseOutfit([shirt, jeans, sneakers]);
      expect(await rows(), {'hjs': ('', null, true)});
      await back();
      expect(await rows(), isEmpty);
    });
  });

  test('die Note nennt nur dann Namen, wenn Claude weniger kennt', () {
    expect(styleText(8), 'Passt zusammen: 8\u00a0von\u00a010');
    expect(styleText(8, ['Hemd', 'Jeans']), 'Passt zusammen: 8\u00a0von\u00a010 (Hemd und Jeans)');
    expect(styleText(8, ['Hemd', 'Jeans', 'Sneaker']), endsWith('(Hemd, Jeans und Sneaker)'));
  });

  test('vom Foto kommt eine ganze Sache oder keine', () {
    final hoodie = fromGarment(const GarmentResp(name: ' Hoodie ', part: 'layer', color: 'Grau', formal: 9))!;
    expect(
      (hoodie.name.value, hoodie.wears.value, hoodie.occasions.value, hoodie.tone.value, hoodie.formal.value),
      ('Hoodie', 3, 3, Tone.dark, null),
    );
    final silk = fromGarment(const GarmentResp(part: 'top', color: 'türkis', warmth: 1, formal: 4, delicate: true))!;
    expect(
      (silk.name.value, silk.color.value, silk.tone.value, silk.warmth.value, silk.formal.value, silk.delicate.value),
      ('Oberteil', null, null, 1, 4, true),
    );
    expect(fromGarment(const GarmentResp(name: 'Tasse')), isNull);
    expect(fromGarment(const GarmentResp(name: 'Jeans'))!.part.value, ClothPart.bottom);
  });

  test('der Satz fürs Büro lässt Schuhe, Jacken und Sachen mit Haken weg', () async {
    for (final (name, occasions) in [
      ('Hoodie', 3),
      ('Jogginghose', 3 | atOffice),
      ('Sandalen', 3),
      ('Hemd', 3),
      ('Leinenhemd', 3),
    ]) {
      await db.changeCloth(await add(name), ClothesCompanion(occasions: Value(occasions)));
    }
    final [hoodie, jogging, sandals, shirt, linen] = await db.liveClothes();
    expect(officeText([hoodie, jogging, sandals], Office.neat), 'Fürs Büro eher zu entspannt: Hoodie.');
    expect(officeText([hoodie, jogging, sandals], Office.easy), 'Passt fürs Büro.');
    expect(officeText([shirt, jogging], Office.smart), 'Passt fürs Büro.');
    expect(officeText([jogging, sandals, linen], Office.neat), isNull);
    final suit = shirt.copyWith(name: 'Anzug', formal: const Value(5));
    expect(officeText([suit], Office.neat), 'Fürs Büro eher zu schick: Anzug.');
  });

  test('Weggeben und zurück, die Einträge bleiben', () async {
    final id = await add('Jeans');
    await db.wear([id], day);
    await db.dropCloth(id);
    expect(await db.liveClothes(), isEmpty);
    await db.dropCloth(id, deleted: false);
    expect(await db.liveClothes(), hasLength(1));
    expect(await log(), hasLength(1));
  });

  test('Rückgängig nach „Ändern“ holt den Rest zurück, das neue Foto bleibt', () async {
    final id = await add('Jeans');
    final undo = await db.changeCloth(
      id,
      const ClothesCompanion(name: Value('Blaue Jeans'), photo: Value('photos/clothes/a.jpg')),
    );
    expect((await db.liveClothes()).single.name, 'Blaue Jeans');
    await undo();
    final back = (await db.liveClothes()).single;
    expect((back.name, back.photo), ('Jeans', 'photos/clothes/a.jpg'));
  });

  test('Rückgängig nach „Mehr angeben“ lässt ein danach gemachtes Foto stehen', () async {
    final id = await add('Jeans');
    final undo = await db.changeCloth(id, const ClothesCompanion(name: Value('Blaue Jeans')));
    await db.changeCloth(
      id,
      const ClothesCompanion(photo: Value('photos/clothes/b.jpg'), labelPhoto: Value('photos/clothes/c.jpg')),
    );
    await undo();
    final back = (await db.liveClothes()).single;
    expect((back.name, back.photo, back.labelPhoto), ('Jeans', 'photos/clothes/b.jpg', 'photos/clothes/c.jpg'));
  });

  test('lässt sich das alte Foto nicht löschen, ist die Änderung trotzdem gespeichert', () async {
    final dir = Directory.systemTemp.createTempSync('schritt_fest_');
    final folder = Directory('${dir.path}/photos/clothes');
    File('${folder.path}/alt.jpg').createSync(recursive: true);
    final own = await bareDb(dir: dir);
    addTearDown(() async {
      Process.runSync('chmod', ['755', folder.path]);
      await own.close();
      dir.deleteSync(recursive: true);
    });
    final id = await own.addCloth(
      clothFrom(clothIdea('Jeans')!, today: day).copyWith(photo: const Value('photos/clothes/alt.jpg')),
    );
    Process.runSync('chmod', ['555', folder.path]);
    await own.changeCloth(id, const ClothesCompanion(photo: Value('photos/clothes/neu.jpg')));
    expect((await own.liveClothes()).single.photo, 'photos/clothes/neu.jpg');
    expect(File('${folder.path}/alt.jpg').existsSync(), isTrue);
  });

  test('der Hinweis zum Ort bleibt für immer zu und räumt keine anderen Merker weg', () async {
    await db.dismissHint(day, 'week-row');
    expect(await db.placeHintOpen(), isTrue);
    await db.closePlaceHint();
    expect(await db.placeHintOpen(), isFalse);
    expect(await db.dismissedHints(day), {'week-row'});
    await db.dismissHint('2026-12-23', 'week-row');
    expect(await db.placeHintOpen(), isFalse);
  });

  test('Kachel: Wetter, sonst Anzahl, nie hervorgehoben', () async {
    Future<String> text([DaySky? sky]) async {
      final tile = await wardrobeStatus(db, sky: sky);
      expect(tile.due, isFalse);
      return tile.text;
    }

    const cool = (max: 8.9, min: null, rain: null);
    expect(await text(cool), 'Noch keine Sachen');
    await add('Jeans');
    expect(await text(), '1 Sache');
    await add('Hoodie');
    expect(await text((max: null, min: 3.0, rain: true)), '2 Sachen');
    expect(await text(cool), '8\u00a0°C, kühl');
    expect(await text((max: 7.9, min: null, rain: null)), '7\u00a0°C, kalt');
    expect(await text((max: -0.5, min: null, rain: null)), '-1\u00a0°C, kalt');
    await db.savePrefs(const SettingsCompanion(wardrobeOn: Value(false)));
    expect(await text(cool), 'Aus');
  });

  test('Sätze zu den Outfits', () {
    expect(freshText(1, 9), '1 neue Sache, noch nicht kombiniert.');
    expect(freshText(2, 0), '2 neue Sachen, noch nicht kombiniert.');
    expect(freshText(0, 0), 'Alle Sachen sind schon kombiniert.');
    expect(freshText(0, 1), '1 Outfit gespeichert.');
    expect(freshText(0, 9), '9 Outfits gespeichert.');
  });

  test('Sätze', () {
    expect(nothingClean([ClothPart.bottom]), 'Nichts Sauberes eingetragen: Hose oder Rock.');
    expect(nothingClean([ClothPart.top, ClothPart.jacket]), 'Nichts Sauberes eingetragen: Oberteil, Jacke.');
    expect(
      nothingClean([ClothPart.top, ClothPart.layer, ClothPart.bottom, ClothPart.jacket, ClothPart.shoes]),
      'Nichts Sauberes eingetragen: Oberteil, Pullover oder Strickjacke, Hose oder Rock, Jacke, Schuhe.',
    );
    expect(wornText(null, day), isNull);
    expect(wornText(day, day), 'heute getragen');
    expect(wornText('2026-12-21', day), 'zuletzt gestern');
    expect(wornText('2026-12-17', day), 'zuletzt vor 5 Tagen');
    expect(wornText('2026-12-01', day), 'zuletzt vor 3 Wochen');
    expect(wornText('2026-01-01', day), 'zuletzt vor 11 Monaten');
    expect(loadTitle(Tone.dark, Care.c30), 'Dunkel, 30 Grad');
  });
}
