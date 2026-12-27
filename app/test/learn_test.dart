import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/learn.dart';
import 'package:schritt/features/learn/learn_screen.dart';
import 'package:schritt/features/learn/packs.dart';
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

int words(String text) => text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(learnOn: Value(true)));
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone())));
    day = await db.today();
  });
  tearDown(() => db.close());

  group('Pakete', () {
    for (final pack in learnPacks) {
      for (final m in pack.morsels) {
        test('${pack.name}: ${m.title}', () {
          expect(words(m.body), inInclusiveRange(120, 200));
          expect(words(m.short), lessThanOrEqualTo(40));
          expect(m.title.length, lessThanOrEqualTo(80));
          expect(m.sources, isNotEmpty);
          for (final s in m.sources) {
            expect(Uri.parse(s.url).scheme, 'https');
          }
        });
      }
    }

    test('jede Quelle und jeder Titel steht in HERKUNFT.md', () {
      final origin = File('assets/learn/HERKUNFT.md').readAsStringSync();
      for (final m in learnPacks.expand((p) => p.morsels)) {
        expect(origin, contains(m.title));
        for (final s in m.sources) {
          expect(origin, contains(s.url), reason: m.title);
        }
      }
    });

    test('keine zwei Stücke mit demselben Titel', () {
      final titles = [for (final p in learnPacks) ...p.morsels.map((m) => m.title)];
      expect(titles.toSet(), hasLength(titles.length));
      expect([for (final p in learnPacks) p.morsels.length], [14, 8, 8]);
    });
  });

  final [space, animals, _] = learnPacks;

  Future<Learning> now({int? drive, bool quiet = false, String? on}) =>
      db.learning(on ?? day, drive: drive, quiet: quiet);

  test('ohne Thema gibt es nichts', () async {
    final none = await now();
    expect((none.topic, none.morsel, none.more), (null, null, false));
  });

  test('Anfangen, lesen, morgen das nächste', () async {
    await db.startTopic(space);
    expect((await now()).morsel!.id, 'weltraum-01');
    final undo = await db.readMorsel('weltraum-01');
    final read = await now();
    expect((read.morsel!.id, read.read), ('weltraum-01', true));
    expect((await now(on: daysBefore(day, -1))).morsel!.id, 'weltraum-02');
    await undo();
    expect((await now()).read, isFalse);
  });

  test('wenig Antrieb: kurz; ruhiger Tag: nichts', () async {
    await db.startTopic(space);
    expect((await now(drive: 2)).short, isTrue);
    expect((await now(drive: 3)).short, isFalse);
    final quiet = await now(quiet: true);
    expect((quiet.morsel, quiet.more), (null, true));
  });

  test('„Stimmt nicht“ nimmt das Stück weg, Rückgängig holt es zurück', () async {
    await db.startTopic(space);
    final undo = await db.flagMorsel('weltraum-01');
    expect((await now()).morsel!.id, 'weltraum-02');
    await undo();
    expect((await now()).morsel!.id, 'weltraum-01');
  });

  test('Wechseln: ein aktives Thema, kein zweites Stück am selben Tag, altes bleibt', () async {
    await db.startTopic(space);
    await db.readMorsel('weltraum-01');
    final undo = await db.startTopic(animals);
    expect(
      [
        for (final t in await db.liveTopics())
          if (t.active) t.id,
      ],
      ['tiere'],
    );
    expect((await now()).morsel!.id, 'weltraum-01');
    expect((await now(on: daysBefore(day, -1))).morsel!.id, 'tiere-01');
    await undo();
    expect((await now(on: daysBefore(day, -1))).morsel!.id, 'weltraum-02');
    await db.startTopic(space);
    expect(await db.select(db.morsels).get(), hasLength(22));
  });

  test('ein berichtigter Text kommt an, Gelesenes und „Stimmt nicht“ bleiben', () async {
    await db.startTopic(space);
    await db.readMorsel('weltraum-01');
    await db.flagMorsel('weltraum-02');
    await db.customStatement("UPDATE morsels SET updated_at = '2026-12-01T10:00:00.000Z'");
    final [first, second, ...rest] = space.morsels;
    const source = (title: 'Mond – Wikipedia', url: 'https://de.wikipedia.org/wiki/Mond');
    final corrected = (
      id: space.id,
      name: space.name,
      line: space.line,
      morsels: [
        (title: first.title, short: first.short, body: 'Berichtigt.', sources: [source]),
        (title: 'Neuer Titel', short: second.short, body: second.body, sources: second.sources),
        ...rest,
        (title: 'Noch eins', short: 'Kurz.', body: 'Lang.', sources: [source]),
      ],
    );
    await db.freshenPacks([corrected]);
    final rows = {for (final m in await db.select(db.morsels).get()) m.id: m};
    expect(rows, hasLength(15));
    final read = rows['weltraum-01']!;
    expect((read.body, read.readDay), ('Berichtigt.', day));
    expect(sourcesOf(read), [source]);
    // sonst gälte die alte Datenbank beim Einspielen als neuer
    expect(read.updatedAt.toUtc(), DateTime.utc(2026, 12, 1, 10));
    expect((rows['weltraum-02']!.title, rows['weltraum-02']!.flagged), ('Neuer Titel', true));
    expect((rows['weltraum-15']!.title, rows['weltraum-15']!.position), ('Noch eins', 15));
  });

  test('ohne Änderung am Paket wird nichts geschrieben, Eigenes bleibt unberührt', () async {
    await db.freshenPacks();
    expect(await db.select(db.morsels).get(), isEmpty);
    await db.startTopic(space);
    await db.customStatement(
      "UPDATE morsels SET id = 'eigenes', title = 'Selbst geholt', body = 'Eigener Text' WHERE id = 'weltraum-14'",
    );
    await db.freshenPacks();
    var writes = 0;
    final heard = db.entries.listen((_) => writes++);
    await db.freshenPacks();
    await pumpEventQueue();
    await heard.cancel();
    expect(writes, 0);
    final own = (await db.select(db.morsels).get()).where((m) => m.id == 'eigenes').single;
    expect((own.title, own.body), ('Selbst geholt', 'Eigener Text'));
  });

  test('die Kachel bringt den berichtigten Text mit', () async {
    await db.startTopic(space);
    await db.customStatement("UPDATE morsels SET title = 'Alter Titel' WHERE id = 'weltraum-01'");
    expect((await learnStatus(db, day, null)).text, 'Heute: Sonnenlicht ist acht Minuten alt');
  });

  test('alles gelesen', () async {
    await db.startTopic(animals);
    await db.customStatement("UPDATE morsels SET read_day = '${daysBefore(day, 3)}'");
    final done = await now();
    expect((done.morsel, done.more), (null, false));
    expect(await db.spentTopics(), {'tiere'});
  });

  test('Quellen überstehen das Speichern', () async {
    await db.startTopic(space);
    expect(sourcesOf((await now()).morsel!), space.morsels.first.sources);
  });

  test('Stand der Kachel', () async {
    Future<String> text() async => (await learnStatus(db, day, null)).text;
    expect(await text(), 'Such dir ein Thema');
    await db.startTopic(space);
    expect(await text(), 'Heute: Sonnenlicht ist acht Minuten alt');
    await db.readMorsel('weltraum-01');
    expect(await text(), 'Gelesen');
    await db.savePrefs(const SettingsCompanion(learnOn: Value(false)));
    expect(await text(), 'Aus');
  });
}
