import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';

import 'fakes.dart';

void main() {
  late AppDb db;

  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  setUp(() async => db = await bareDb());
  tearDown(() => db.close());

  Future<List<String>> bodies([PlanStage stage = PlanStage.crisis]) async => [
    for (final p in await db.livePlanItems(stage)) p.body,
  ];

  test('anlegen, ändern, sortieren, löschen und zurückholen', () async {
    Future<String> add(String body) => db.savePlanItem(stage: PlanStage.crisis, kind: PlanKind.help, body: body);
    final music = await add(' Musik hören ');
    final out = await add('Rausgehen');
    final shower = await add('Kalt duschen');
    expect(await bodies(), ['Musik hören', 'Rausgehen', 'Kalt duschen']);

    expect(await db.savePlanItem(id: out, stage: PlanStage.crisis, kind: PlanKind.help, body: 'Spazieren'), out);
    expect(await bodies(), ['Musik hören', 'Spazieren', 'Kalt duschen']);

    await db.sortPlanItems([shower, music, out]);
    expect(await bodies(), ['Kalt duschen', 'Musik hören', 'Spazieren']);

    await db.deletePlanItem(music);
    expect(await bodies(), ['Kalt duschen', 'Spazieren']);
    await db.restorePlanItem(music);
    expect(await bodies(), ['Kalt duschen', 'Musik hören', 'Spazieren']);

    // ans Ende, auch wenn der letzte gelöscht ist
    await db.deletePlanItem(out);
    await add('Nicht allein bleiben');
    await db.restorePlanItem(out);
    expect(await bodies(), ['Kalt duschen', 'Musik hören', 'Spazieren', 'Nicht allein bleiben']);
  });

  test('Nummer nur, wenn eine dasteht, und jede Stufe für sich', () async {
    final id = await db.savePlanItem(
      stage: PlanStage.crisis,
      kind: PlanKind.person,
      body: 'Meine Praxis',
      phone: ' 0000 1234 ',
    );
    await db.savePlanItem(stage: PlanStage.early, kind: PlanKind.sign, body: 'Früh', phone: '  ');
    expect((await db.livePlanItems(PlanStage.crisis)).single.phone, '0000 1234');
    expect((await db.livePlanItems(PlanStage.early)).single.phone, isNull);
    expect(await bodies(PlanStage.high), isEmpty);
    await db.savePlanItem(id: id, stage: PlanStage.crisis, kind: PlanKind.person, body: 'Meine Praxis');
    expect((await db.livePlanItems(PlanStage.crisis)).single.phone, isNull);
  });

  test('lädt „Heute“ neu, plant aber keine Erinnerungen neu', () async {
    var planned = 0;
    final sub = db.changes.listen((_) => planned++);
    final heard = expectLater(db.entries, emits(anything));
    await db.savePlanItem(stage: PlanStage.crisis, kind: PlanKind.help, body: 'Rausgehen');
    await heard;
    expect(planned, 0);
    await sub.cancel();
  });

  test('Bundesland setzen und wieder leeren', () async {
    await db.setRegion('nw');
    expect((await db.prefs()).region, 'nw');
    await db.setRegion(null);
    expect((await db.prefs()).region, isNull);
  });
}
