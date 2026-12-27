import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/ideas.dart';
import 'package:schritt/features/ideas/ideas.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/ideas.dart';
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  late String day;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(ideasOn: Value(true)));
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<String> add(String title) =>
      db.saveIdea(ideaRow(ideaTemplates.where((t) => t.title == title).firstOrNull ?? ownIdea(IdeaKind.hobby, title)));

  test('Vorlagen: je Art, eindeutig, Werte im Rahmen', () {
    expect(ideaTemplates, hasLength(35));
    expect({for (final t in ideaTemplates) t.title.toLowerCase()}, hasLength(35));
    expect({for (final t in ideaTemplates) t.kind}, IdeaKind.values.toSet());
    for (final t in ideaTemplates) {
      expect(t.energy, inInclusiveRange(1, 3), reason: t.title);
      expect(t.span, inInclusiveRange(0, 2), reason: t.title);
      expect(t.cost, inInclusiveRange(0, 1), reason: t.title);
      expect(t.again, isTrue, reason: t.title);
    }
  });

  test('eigene Idee: ein Film gilt nach einmal als gesehen, Leute sind mit anderen', () {
    expect(ownIdea(IdeaKind.watch, ' Film ').again, isFalse);
    expect(ownIdea(IdeaKind.watch, ' Film ').title, 'Film');
    expect(ownIdea(IdeaKind.people, 'Grillen').company, isTrue);
    final own = ownIdea(IdeaKind.hobby, 'Stricken');
    expect((own.energy, own.span, own.cost, own.again, own.company), (2, 1, 0, true, false));
  });

  test('Stand der Kachel, nie fällig', () async {
    expect(await ideasStatus(db), (text: 'Noch keine', due: false));
    final id = await add('Lesen');
    expect(await ideasStatus(db), (text: '1 Idee', due: false));
    await add('Doku');
    expect((await ideasStatus(db)).text, '2 Ideen');
    await db.deleteIdeas([id]);
    expect((await ideasStatus(db)).text, '1 Idee');
    await db.deleteIdeas([id], deleted: false);
    await db.savePrefs(const SettingsCompanion(ideasOn: Value(false)));
    expect((await ideasStatus(db)).text, 'Aus');
  });

  test('Kraft aus dem Antrieb von heute, sonst von gestern', () async {
    Future<void> drive(String on, int? drive) => db
        .into(db.moods)
        .insertOnConflictUpdate(
          MoodsCompanion.insert(id: 'm$on', day: on, drive: Value(drive), updatedAt: DateTime.now()),
        );
    expect((await loadIdeas(db)).energy, 2);
    await drive(daysBefore(day, 1), 5);
    expect((await loadIdeas(db)).energy, 3);
    await drive(day, null);
    expect((await loadIdeas(db)).energy, 3);
    await drive(day, 1);
    expect((await loadIdeas(db)).energy, 1);
  });

  test('ein Eintrag je Tag und Idee, auch bei zwei Tipps zugleich', () async {
    final id = await add('Lesen');
    final both = await Future.wait([db.doIdea(id), db.doIdea(id)]);
    expect(both.nonNulls, hasLength(1));
    expect((await db.liveIdeaLog()).single.day, day);
    await db.undoIdea(both.nonNulls.single);
    expect(await db.liveIdeaLog(), isEmpty);
    expect(await db.doIdea(id), isNotNull);
  });

  test('Frage nur zum neuesten Eintrag, nicht zum eben gemachten und nicht zu gelöschten Ideen', () async {
    final read = await add('Lesen');
    final doc = await add('Doku');
    final first = (await db.doIdea(read))!;
    final second = (await db.doIdea(doc))!;
    Future<String?> asks([Set<String> made = const {}]) async => openQuestion(await loadIdeas(db), made)?.idea.title;

    expect(await asks(), 'Doku');
    expect(await asks({second}), isNull);
    await db.deleteIdeas([doc]);
    expect(await asks(), isNull);
    await db.deleteIdeas([doc], deleted: false);
    await db.rateIdea(second, 3);
    expect(await asks(), isNull);
    expect((await db.liveIdeaLog()).first.liked, 3);
    await db.rateIdea(second, null, asked: false);
    expect(await asks(), 'Doku');
    await db.rateIdea(second, null);
    expect(await asks(), isNull);
    expect((await db.liveIdeaLog()).last.id, first);
  });

  test('eigene Aktivitäten nur, wenn der Bereich an ist', () async {
    await db.addActivity('Stricken');
    expect((await loadIdeas(db)).activities, isEmpty);
    await db.savePrefs(const SettingsCompanion(activitiesOn: Value(true)));
    expect((await loadIdeas(db)).activities, ['Stricken']);
  });

  test('„zuletzt vor“', () {
    String? last(int ago) => lastDoneText('a', [
      IdeaDone(id: 'l', ideaId: 'a', day: daysBefore(day, ago), asked: true, updatedAt: DateTime(2026)),
    ], day);
    expect(
      [
        for (final n in [0, 1, 2, 13, 14, 21, 59, 60, 364, 365]) last(n),
      ],
      [
        'zuletzt heute',
        'zuletzt gestern',
        'zuletzt vor 2 Tagen',
        'zuletzt vor 13 Tagen',
        'zuletzt vor 2 Wochen',
        'zuletzt vor 3 Wochen',
        'zuletzt vor 8 Wochen',
        'zuletzt vor 2 Monaten',
        'zuletzt vor 12 Monaten',
        'zuletzt vor über einem Jahr',
      ],
    );
    expect(lastDoneText('a', const [], day), isNull);
  });

  test('eine neue Idee meldet sich bei der Kachel', () async {
    final heard = expectLater(db.entries, emits(anything));
    await add('Lesen');
    await heard.timeout(const Duration(seconds: 5));
  });

  test('eine gemachte Idee zählt als Spur des Tages', () async {
    expect(traced['idea_log'], 'day');
  });
}
