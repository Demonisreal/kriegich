import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show ByteData, CachingAssetBundle, MethodChannel, rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/climb.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/walks.dart';
import 'package:schritt/features/climb/climb.dart';
import 'package:schritt/features/climb/climb_screen.dart';
import 'package:schritt/features/climb/height_bar.dart';
import 'package:schritt/features/climb/origins_screen.dart';
import 'package:schritt/features/climb/peak_relief.dart';
import 'package:schritt/features/climb/peak_view.dart';
import 'package:schritt/features/climb/peaks_screen.dart';
import 'package:schritt/features/climb/steps_notice.dart';
import 'package:schritt/features/map/ways.dart';
import 'package:schritt/features/pulse/notice.dart';
import 'package:schritt/features/settings/area_row.dart';
import 'package:schritt/src/rust/api/climb.dart';
import 'package:schritt/src/rust/api/walks.dart' show NewWalk;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:schritt/watch/daily.dart';
import 'package:schritt/watch/watch.dart';

import 'fake_daily.dart';
import 'fakes.dart';
import 'pictures.dart';
import 'walker.dart';

final _now = DateTime.utc(2027, 1, 12, 14);

final _real = readMountains(File('assets/peaks/peaks.json').readAsStringSync());

PeakPhoto _photo(String title) => (
  file: '$title.webp',
  title: title,
  author: 'Test Person mit einem ziemlich langen Namen',
  notice: null,
  license: 'CC BY-SA 4.0',
  licenseUrl: Uri.https('creativecommons.org', '/licenses/by-sa/4.0/'),
  page: Uri.https('example.org', '/foto'),
);

List<Mountain> _with(PeakPhoto? Function(String title) photo) => [
  for (final m in _real)
    Mountain(
      id: m.id,
      name: m.name,
      on: m.on,
      to: m.to,
      line: m.line,
      stages: [
        for (final (i, s) in m.stages.indexed)
          (name: s.name, at: s.at, height: s.height, photo: photo('${m.id}$i'), halfway: null),
      ],
    ),
];

// die Berge ab dem 13. haben noch keine Fotos
final _plain = _with((_) => null);
final _withPhotos = _with(_photo);

final _reliefs = <String, PeakRelief>{};

// ohne Isolate, damit das Bild in jedem Test gleich da ist
Future<PeakRelief?> _relief(Mountain m) async => _reliefs[m.id] ??= readRelief(
  File('assets/peaks/relief-${m.id}.json').readAsStringSync(),
  [for (final s in m.stages) s.height],
);

// die Schritte kommen erst, wenn der Test es will
class _Steps extends FakeDaily {
  Completer<void>? slow;

  @override
  Future<({List<TallyDay> watch, List<TallyDay> all})> steps(TallySpan span) async {
    await slow?.future;
    return super.steps(span);
  }
}

class _Heads extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) =>
      rootBundle.load(key.startsWith('assets/peaks/') && key.endsWith('.webp') ? 'assets/heads/04.webp' : key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await dbOn('2027-01-12');
    await db.savePrefs(
      const SettingsCompanion(climbOn: Value(true), mapOn: Value(true), timeZone: Value('Europe/Berlin')),
    );
  });
  tearDown(() => db.close());
  setUp(() {
    final kept = <String, String>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final entry = call.arguments as Map;
        if (call.method == 'write') kept[entry['key'] as String] = entry['value'] as String;
        if (call.method == 'delete') kept.remove(entry['key']);
        return call.method == 'read' ? kept[entry['key']] : null;
      },
    );
  });

  Daily reader(FakeDaily source, [DateTime? at]) =>
      Daily(db, source, Watch(db, FakeHealth(), now: () => at ?? _now), now: () => at ?? _now);

  Future<void> show(
    WidgetTester tester, {
    List<Mountain>? mountains,
    Future<List<Mountain>> Function()? load,
    Future<PeakRelief?> Function(Mountain) relief = _relief,
    Ways? ways,
    Daily? daily,
    double scale = 1,
    Brightness look = Brightness.light,
    double width = 412,
    double height = 1500,
    DateTime? at,
    AssetBundle? bundle,
  }) async {
    tester.view
      ..physicalSize = Size(width, height) * 3
      ..devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: DefaultAssetBundle(
          bundle: bundle ?? _Heads(),
          child: MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: buildTheme(look),
            home: ClimbScreen(
              db: db,
              ways: ways,
              daily: daily,
              now: () => at ?? _now,
              mountains: load ?? () async => mountains ?? _plain,
              relief: relief,
            ),
          ),
        ),
      ),
    );
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(text).last);
    await settled(tester, db);
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    if (pictures != null) {
      for (final shot in find.byType(Image).evaluate()) {
        await tester.runAsync(() => precacheImage((shot.widget as Image).image, shot));
      }
      await tester.pumpAndSettle();
    }
    await takePicture(tester, name);
  }

  Future<void> choose(WidgetTester tester, String peak, {String on = '2027-01-01'}) =>
      tester.runAsync(() => db.choosePeak([for (final m in _plain) m.peak], peak, today: on));

  // 20 000 Schritte sind 230 Höhenmeter, ab dem Tag der Wahl
  Future<void> climb(WidgetTester tester, List<int> steps, {String month = '2027-01'}) => tester.runAsync(
    () => db.saveClimbDays([
      for (final (i, n) in steps.indexed) TallyDay(day: '$month-${'${i + 1}'.padLeft(2, '0')}', count: n),
    ]),
  );

  Future<void> walk(WidgetTester tester, String id) => tester.runAsync(
    () => db.addWalk(id, NewWalk(startedMs: _now.millisecondsSinceEpoch, line: '[[[51.0,9.5],[51.01259,9.5]]]')),
  );

  testWidgets('erster Besuch: drei Vorschläge, ein Tipp, und die Bergtour läuft', (tester) async {
    await show(tester);
    expect(find.text(noPeakYet), findsOneWidget);
    expect(find.text(whichPeak), findsOneWidget);
    expect(find.text('Brocken, 1141\u00a0m'), findsOneWidget);
    expect(find.text('Ein kurzer Anfang.'), findsOneWidget);
    expect(find.text('Oben gewesen'), findsNothing);
    await shoot(tester, 'berg-anfang');

    await tester.tap(find.text('Ein langer Weg.'));
    await tester.tap(find.text('Ein langer Weg.'));
    await settled(tester, db);
    expect(find.text('Du bist auf 670\u00a0m.'), findsOneWidget);
    expect(find.text('Als Nächstes: Watzmannhaus auf 1930\u00a0m.'), findsOneWidget);
    expect(find.text('Heute ist Hüttentag. Du bleibst auf 670\u00a0m.'), findsOneWidget);
    expect((await tester.runAsync(db.climbBook))!.picks, const [GoalPick(goal: 'watzmann', at: 0, on_: '2027-01-12')]);
  });

  testWidgets('ohne Fotos fehlt die Karte ganz, die Quelle bleibt', (tester) async {
    await choose(tester, 'watzmann');
    await climb(tester, [20000, 20000, 6000]);
    await show(tester);
    expect(find.text('Du bist auf 1290\u00a0m.'), findsOneWidget);
    expect(find.text('Fotos vom Weg'), findsNothing);
    expect(find.text('über das Watzmannhaus und das Hocheck'), findsOneWidget);
    expect(find.text('Ramsau, 670\u00a0m'), findsOneWidget);
    expect(find.text('Du bist hier, 1290\u00a0m'), findsOneWidget);
    expect(find.text(peakNote), findsOneWidget);
    expect(find.byType(HeightBar), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    await shoot(tester, 'berg-ohne-fotos');
    await tap(tester, 'Woher Höhen und Wege sind');
    expect(find.text('Die Höhen stimmen, Weg und Gelände sind vereinfacht.'), findsOneWidget);
    expect(find.text('Höhen: Wikidata, CC0'), findsOneWidget);
    expect(find.text('Wege: © OpenStreetMap-Mitwirkende'), findsOneWidget);
    expect(find.text(copernicusNotice), findsOneWidget);
    await shoot(tester, 'berg-quellen-ohne-fotos');
  });

  testWidgets('kein Gelände oder eine kaputte Datei: die Höhenleiste, sonst nichts', (tester) async {
    await choose(tester, 'watzmann');
    await climb(tester, [20000, 20000, 6000]);
    await show(tester, relief: (_) async => null);
    expect(find.byType(HeightBar), findsOneWidget);
    expect(find.text(peakNote), findsNothing);
    expect(find.text('670\u00a0m, erreicht'), findsOneWidget);
    expect(find.text('1930\u00a0m'), findsOneWidget);
    await shoot(tester, 'berg-leiste');
  });

  testWidgets('mit Fotos: nur Erreichtes, darunter Fotograf und Lizenz', (tester) async {
    await choose(tester, 'watzmann');
    await climb(tester, [20000, 20000, 6000]);
    await show(tester, mountains: _withPhotos, height: 1700);
    expect(find.text('Fotos vom Weg'), findsOneWidget);
    expect(find.text('Ramsau, 670\u00a0m'), findsNWidgets(2));
    // am Berg steht sie als Schild, ein Foto gibt es noch nicht
    expect(find.text('Watzmannhaus, 1930\u00a0m'), findsOneWidget);
    expect(
      find.text('Foto: Test Person mit einem ziemlich langen Namen, CC\u00a0BY-SA\u00a04.0, zugeschnitten'),
      findsOneWidget,
    );
    await shoot(tester, 'berg-mit-foto');
    await tap(tester, 'Fotos und Namen');
    expect(find.text('Zum Original'), findsWidgets);
    expect(find.textContaining('zugeschnitten und verkleinert'), findsWidgets);
    await shoot(tester, 'berg-quellen');
  });

  testWidgets('die echten Fotos: jedes lädt, mit Name und Lizenz darunter', (tester) async {
    await choose(tester, 'watzmann');
    await climb(tester, [for (var i = 0; i < 9; i++) 20000]);
    await show(tester, mountains: _real, height: 3600, bundle: rootBundle);
    for (final where in ['Ramsau, 670', 'Unterwegs, 1300', 'Watzmannhaus, 1930', 'Gipfel, 2713']) {
      expect(find.textContaining(where), findsWidgets, reason: where);
    }
    expect(find.textContaining('Foto: Bbb'), findsOneWidget);
    final shots = find.byWidgetPredicate((w) => w is Image && (w.semanticLabel ?? '').startsWith('Foto: '));
    expect(shots, findsNWidgets(4));
    for (final shot in shots.evaluate()) {
      await tester.runAsync(
        () => precacheImage((shot.widget as Image).image, shot, onError: (e, _) => fail('Foto lädt nicht: $e')),
      );
    }
    await tester.pumpAndSettle();
    await shoot(tester, 'berg-echte-fotos');
  });

  testWidgets('ein Weg bringt zur Hütte: das neue Foto steht oben und nur dort', (tester) async {
    await choose(tester, 'lusen');
    await climb(tester, [10000]);
    await walk(tester, 'a');
    await show(tester, mountains: _withPhotos, height: 2000);
    expect(find.text('Waldhäuser erreicht. Du bist auf 1012\u00a0m.'), findsOneWidget);
    expect(find.text('Heute etwa 80 Höhenmeter.'), findsOneWidget);
    expect(find.text('Waldhäuser, 955\u00a0m'), findsWidgets);
    expect(find.text('Als Nächstes: der Gipfel auf 1373\u00a0m.'), findsOneWidget);
    await shoot(tester, 'berg-etappe');
  });

  testWidgets('genau an der Hütte steht „am Watzmannhaus“', (tester) async {
    await choose(tester, 'watzmann');
    // 5 mal 230 und einmal 30 fehlen bis 1930, der Weg heute bringt 80
    await climb(tester, [20000, 20000, 20000, 20000, 20000, 750]);
    await walk(tester, 'a');
    await show(tester);
    expect(find.text('Du bist am Watzmannhaus. 1930\u00a0m.'), findsOneWidget);
  });

  testWidgets('wechseln fragt einmal, „Hier bleiben“ ändert nichts', (tester) async {
    await choose(tester, 'watzmann');
    await climb(tester, [20000]);
    await show(tester);
    await tap(tester, 'Anderer Berg');
    expect(find.text('Hier bist du gerade, auf 900\u00a0m.'), findsOneWidget);
    await shoot(tester, 'berg-alle');
    await tester.tap(find.text('Hier bist du gerade, auf 900\u00a0m.'));
    await settled(tester, db);
    expect(find.byType(PeaksScreen), findsOneWidget);

    await tap(tester, 'Mit Blick auf den Königssee.');
    expect(find.text('Zum Jenner wechseln?'), findsOneWidget);
    expect(find.text('Deine Höhe hier bleibt. Du kannst jederzeit zurück.'), findsOneWidget);
    await shoot(tester, 'berg-wechseln');
    await tap(tester, 'Hier bleiben');
    expect(find.text('Du bist auf 900\u00a0m.'), findsOneWidget);

    await tap(tester, 'Anderer Berg');
    await tap(tester, 'Mit Blick auf den Königssee.');
    await tap(tester, 'Zum Jenner');
    expect(find.text('Du bist auf 603\u00a0m.'), findsOneWidget);
    await tap(tester, 'Anderer Berg');
    expect(find.text('Du bist dort auf 900\u00a0m.'), findsOneWidget);
  });

  testWidgets('am letzten offenen Berg gibt es nichts auszusuchen, und nichts stürzt ab', (tester) async {
    await tester.runAsync(() async {
      final peaks = [for (final m in _plain) m.peak];
      var day = DateTime.utc(2025);
      for (final m in _plain) {
        await db.choosePeak(peaks, m.id, today: '$day'.substring(0, 10));
        if (m == _plain.last) break;
        while (!climbNow(peaks: peaks, book: await db.climbBook()).now!.top) {
          await db.saveClimbDays([TallyDay(day: '$day'.substring(0, 10), count: 20000)]);
          day = day.add(const Duration(days: 1));
        }
      }
    });
    // so hoch, dass die ganze Liste gebaut wird
    await show(tester, height: 3400);
    expect(find.text('Mount Everest'), findsOneWidget);
    await tap(tester, 'Anderer Berg');
    expect(find.text('Such du aus'), findsNothing);
    expect(find.text('Oben gewesen.'), findsNWidgets(43));
    expect(tester.takeException(), isNull);
  });

  testWidgets('alle Berge stehen nach Höhe', (tester) async {
    await show(tester, height: 3400);
    await tap(tester, 'Alle Berge');
    final tops = [for (final row in tester.widgetList<PeakRow>(find.byType(PeakRow))) row.mountain.top];
    expect(tops, hasLength(44));
    expect(tops, [...tops]..sort());
    expect(find.text('Der höchste Berg Deutschlands.'), findsOneWidget);
  });

  testWidgets('suchen findet Berg und Ort, sonst sagt ein Satz Bescheid', (tester) async {
    await show(tester);
    await tap(tester, 'Alle Berge');
    await tester.enterText(find.byType(TextField), 'tutz');
    await tester.pumpAndSettle();
    expect(find.byType(PeakRow), findsOneWidget);
    expect(find.text('Benediktenwand, 1800\u00a0m'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'kassel');
    await tester.pumpAndSettle();
    expect(find.text('Diesen Berg gibt es hier nicht.'), findsOneWidget);
  });

  testWidgets('oben: der Überschuss wartet als Satz, der nächste Berg fragt nicht nach', (tester) async {
    await choose(tester, 'brocken', on: '2027-01-01');
    await climb(tester, [20000, 20000, 20000]);
    await show(tester);
    expect(find.text('Du stehst auf dem Brocken. 1141\u00a0m.'), findsOneWidget);
    expect(find.text('Du bist schon weitergelaufen. Das zählt am nächsten Berg.'), findsOneWidget);
    expect(find.text('Januar 2027'), findsOneWidget);
    expect(find.text('Anderer Berg'), findsNothing);
    await shoot(tester, 'berg-gipfel');
    await tap(tester, 'Nächsten Berg aussuchen');
    expect(find.text('Oben gewesen.'), findsOneWidget);
    await tap(tester, 'Fichtelberg, 1215\u00a0m');
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Du bist auf 1080\u00a0m.'), findsOneWidget);
    expect(find.text('Oben gewesen'), findsOneWidget);
  });

  testWidgets('Uhr und Handy kommen dazu, einmal je Öffnen', (tester) async {
    await choose(tester, 'watzmann');
    final source = _Steps()
      ..watchSteps = const [TallyDay(day: '2027-01-12', count: 4000)]
      ..slow = Completer();
    await show(tester, daily: reader(source));
    expect(find.text('Schritte werden gelesen.'), findsOneWidget);
    expect(find.textContaining('Weg merken'), findsNothing);
    source.slow!.complete();
    await settled(tester, db);
    expect(find.text('Heute etwa 120 Höhenmeter.'), findsOneWidget);
    expect(find.text('Du bist auf 790\u00a0m.'), findsOneWidget);
    expect(source.stepSpans, hasLength(1));
    expect(find.byType(Notice), findsNothing);
  });

  testWidgets('gute Tage vor der Wahl bringen niemanden hinauf, und die Seite sagt, ab wann es zählt', (tester) async {
    await choose(tester, 'brocken', on: '2027-01-12');
    final source = _Steps()
      ..watchSteps = [
        for (var d = 5; d <= 11; d++) TallyDay(day: '2027-01-${'$d'.padLeft(2, '0')}', count: 9000),
        const TallyDay(day: '2027-01-12', count: 1000),
      ];
    await show(tester, daily: reader(source));
    expect(source.stepSpans, const [TallySpan(from: '2027-01-12', to: '2027-01-12')]);
    expect(find.text('Du bist auf 657\u00a0m.'), findsOneWidget);
    expect(find.text('Oben gewesen'), findsNothing);
    expect(find.text('Gezählt wird ab dem Tag deiner ersten Wahl, dem 12.\u00a0Januar.'), findsOneWidget);
  });

  testWidgets('im nächsten Jahr steht das Jahr der Wahl dabei', (tester) async {
    await choose(tester, 'brocken', on: '2026-12-25');
    await show(tester);
    expect(find.text('Gezählt wird ab dem Tag deiner ersten Wahl, dem 25.\u00a0Dezember 2026.'), findsOneWidget);
  });

  Future<GoalBook> book(WidgetTester tester) async => (await tester.runAsync(db.climbBook))!;

  testWidgets('die Uhr geht kurz nach: Schritte und Weg von damals ändern weder Wahl noch Tage', (tester) async {
    await choose(tester, 'watzmann', on: '2027-02-20');
    await walk(tester, 'a');
    await show(tester, daily: reader(_Steps()..watchSteps = const [TallyDay(day: '2027-01-12', count: 4000)]));
    expect((await book(tester)).picks.single.on_, '2027-02-20');
    expect((await book(tester)).days, isEmpty);

    // steht sie wieder richtig, war das kein Tag, auf den später jemand zurückgeht
    await show(tester, at: DateTime.utc(2027, 2, 21, 14));
    await show(tester, at: DateTime.utc(2027, 1, 20, 14));
    expect((await book(tester)).picks.single.on_, '2027-02-20');
  });

  testWidgets('die Uhr ging bei der Wahl vor: am dritten Tag zählt alles seit dem ersten', (tester) async {
    await choose(tester, 'watzmann', on: '2027-06-01');
    await tester.runAsync(() => db.saveClimbDays(const [TallyDay(day: '2027-06-01', count: 2000)]));
    final source = _Steps()
      ..watchSteps = const [
        TallyDay(day: '2027-01-10', count: 2000),
        TallyDay(day: '2027-01-11', count: 2000),
        TallyDay(day: '2027-01-12', count: 1000),
      ];
    for (final (day, start) in [(10, '2027-06-01'), (11, '2027-06-01'), (12, '2027-01-10')]) {
      final at = DateTime.utc(2027, 1, day, 14);
      await show(tester, daily: reader(source, at), at: at);
      expect((await book(tester)).picks.single.on_, start, reason: '$day');
    }
    expect((await book(tester)).days, [...source.watchSteps, const TallyDay(day: '2027-06-01', count: 2000)]);
    expect(find.text('Heute etwa 40 Höhenmeter.'), findsOneWidget);
  });

  testWidgets('je Tag zählt der größere Wert aus Uhr und Weg, nie die Summe', (tester) async {
    await choose(tester, 'watzmann');
    await walk(tester, 'a');
    await show(tester, daily: reader(_Steps()..watchSteps = const [TallyDay(day: '2027-01-12', count: 3500)]));
    expect((await tester.runAsync(db.climbBook))!.days, const [TallyDay(day: '2027-01-12', count: 3500)]);
    expect(find.text('Heute etwa 110 Höhenmeter.'), findsOneWidget);
  });

  testWidgets('scheitert die Uhr, zählen die Wege trotzdem, und „Noch mal versuchen“ holt sie nach', (tester) async {
    await choose(tester, 'watzmann');
    await walk(tester, 'a');
    final source = _Steps()
      ..watchSteps = const [TallyDay(day: '2027-01-12', count: 4000)]
      ..broken.add(DailyKind.steps);
    await show(tester, daily: reader(source));
    expect(find.text('Heute etwa 80 Höhenmeter.'), findsOneWidget);
    expect(find.text(stepsFailed), findsOneWidget);
    source.broken.clear();
    await tap(tester, 'Noch mal versuchen');
    expect(find.text('Heute etwa 120 Höhenmeter.'), findsOneWidget);
    expect(find.text(stepsFailed), findsNothing);
  });

  testWidgets('nie gefragt: ein Doppeltipp fragt einmal und nur nach Schritten, danach stehen sie da', (tester) async {
    await choose(tester, 'watzmann');
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(pulseOn: Value(true))));
    final source = _Steps()
      ..rights = {}
      ..grants = {DailyKind.steps}
      ..holdAsk = Completer()
      ..watchSteps = const [TallyDay(day: '2027-01-12', count: 4000)];
    await show(tester, daily: reader(source));
    expect(find.text(stepsInvite), findsOneWidget);
    expect(find.text('Heute ist Hüttentag. Du bleibst auf 670\u00a0m.'), findsOneWidget);
    await shoot(tester, 'berg-erlauben');
    await tester.tap(find.text('Schritte erlauben'));
    await tester.tap(find.text('Schritte erlauben'));
    source.holdAsk!.complete();
    await settled(tester, db);
    expect(source.asked, [
      {DailyKind.steps},
    ]);
    expect(find.text('Heute etwa 120 Höhenmeter.'), findsOneWidget);
    expect(find.byType(Notice), findsNothing);
  });

  testWidgets('Nein und noch mal Nein: erst „Erlauben“, dann der Weg über Android', (tester) async {
    await choose(tester, 'watzmann');
    final source = _Steps()..rights = {};
    await show(tester, daily: reader(source));
    await tap(tester, 'Schritte erlauben');
    expect(find.textContaining(stepsDenied), findsOneWidget);
    await tap(tester, 'Erlauben');
    expect(find.text('In Android öffnen'), findsOneWidget);
    expect(source.asked, [
      {DailyKind.steps},
      {DailyKind.steps},
    ]);
  });

  testWidgets('ohne Health Connect, zu alt, und erlaubt ohne Schritte', (tester) async {
    await choose(tester, 'watzmann');
    await walk(tester, 'a');
    await show(tester, daily: reader(_Steps()..phone = HealthState.missing));
    expect(find.text(stepsNowhere), findsOneWidget);
    await show(tester, daily: reader(_Steps()..phone = HealthState.outdated));
    expect(find.text('Im Play Store öffnen'), findsOneWidget);
    // der gemerkte Weg verdeckt nicht, dass von der Uhr nichts kommt
    await show(tester, daily: reader(_Steps()));
    expect(find.text(stepsEmpty), findsOneWidget);
    expect(find.text('Heute etwa 80 Höhenmeter.'), findsOneWidget);
    await shoot(tester, 'berg-keine-schritte');
  });

  testWidgets('ohne Schritte und „Deine Wege“ aus: beides steht da', (tester) async {
    await choose(tester, 'watzmann');
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(mapOn: Value(false))));
    await show(tester, daily: reader(_Steps()..rights = {}));
    expect(find.text(stepsInvite), findsOneWidget);
    expect(find.text('Deine Wege einschalten'), findsOneWidget);
    await show(tester, daily: reader(_Steps()..watchSteps = const [TallyDay(day: '2027-01-12', count: 900)]));
    expect(find.text('Deine Wege einschalten'), findsNothing);
  });

  testWidgets('gesperrt zurückgekommen: nach dem Entsperren liest die Seite von selbst, und nur einmal', (
    tester,
  ) async {
    await choose(tester, 'watzmann');
    final source = _Steps()..watchSteps = const [TallyDay(day: '2027-01-12', count: 4000)];
    final daily = reader(source)..held = true;
    await show(tester, daily: daily);
    expect(source.stepSpans, isEmpty);
    expect(find.text('Schritte werden gelesen.'), findsNothing);
    daily.held = false;
    unawaited(daily.refresh());
    await settled(tester, db);
    expect(find.text('Heute etwa 120 Höhenmeter.'), findsOneWidget);
    unawaited(daily.refresh());
    await settled(tester, db);
    expect(source.stepSpans, hasLength(1));
  });

  testWidgets('die Schritte reichen bis oben: der Punkt geht hinauf, das Bild bleibt dasselbe', (tester) async {
    await choose(tester, 'brocken', on: '2027-01-01');
    // genau bis oben: bleibt etwas übrig, füllt ein Satz die Lücke in der Karte
    await climb(tester, [20000, 20000]);
    final source = _Steps()
      ..watchSteps = const [TallyDay(day: '2027-01-12', count: 1600)]
      ..slow = Completer();
    await show(tester, daily: reader(source));
    final berg = tester.state(find.byType(PeakView));
    expect(find.textContaining('Als Nächstes'), findsOneWidget);
    source.slow!.complete();
    await settled(tester, db);
    expect(find.text('Nächsten Berg aussuchen'), findsOneWidget);
    expect(find.textContaining('weitergelaufen'), findsNothing);
    expect(tester.state(find.byType(PeakView)), same(berg));
  });

  testWidgets('Seite zu, während gelesen wird: gespeichert wird trotzdem', (tester) async {
    await choose(tester, 'watzmann');
    final source = _Steps()
      ..watchSteps = const [TallyDay(day: '2027-01-12', count: 4000)]
      ..slow = Completer();
    await show(tester, daily: reader(source));
    await tester.pumpWidget(const SizedBox());
    source.slow!.complete();
    await settled(tester, db);
    expect(tester.takeException(), isNull);
    expect((await tester.runAsync(db.climbBook))!.days, const [TallyDay(day: '2027-01-12', count: 4000)]);
  });

  testWidgets('laden scheitert, „Noch mal versuchen“ holt es nach', (tester) async {
    var broken = true;
    await show(tester, load: () async => broken ? throw StateError('weg') : _plain);
    expect(find.text('Noch mal versuchen'), findsOneWidget);
    broken = false;
    await tap(tester, 'Noch mal versuchen');
    expect(find.text('Noch mal versuchen'), findsNothing);
    expect(find.text(whichPeak), findsOneWidget);
  });

  testWidgets('aus: nur der Schalter, danach geht es genau dort weiter', (tester) async {
    await choose(tester, 'watzmann');
    await climb(tester, [2000]);
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(climbOn: Value(false))));
    await show(tester);
    expect(find.byType(AreaRow), findsOneWidget);
    expect(find.text('Watzmann'), findsNothing);
    await tester.tap(find.byType(Switch));
    await settled(tester, db);
    expect(find.text('Du bist auf 750\u00a0m.'), findsOneWidget);
  });

  testWidgets('„Deine Wege“ aus: ein Knopf schaltet sie ein', (tester) async {
    await choose(tester, 'watzmann');
    await tester.runAsync(() => db.savePrefs(const SettingsCompanion(mapOn: Value(false))));
    final ways = Ways(db, FakeWalker());
    await show(tester, ways: ways);
    expect(find.text('Es zählen gemerkte Wege. „Deine Wege“ ist gerade aus.'), findsOneWidget);
    await tap(tester, 'Deine Wege einschalten');
    expect(find.text('Zu deinen Wegen'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    ways.dispose();
    await settled(tester, db);
  });

  for (final (name, scale, look, width) in [
    ('klein', 1.0, Brightness.dark, 360.0),
    ('mittel', 1.5, Brightness.light, 360.0),
    ('gross', 2.0, Brightness.dark, 360.0),
  ]) {
    testWidgets('jeder Berg passt auf die Höhenleiste: $name', (tester) async {
      for (final (i, m) in _withPhotos.indexed) {
        await tester.runAsync(() => db.delete(db.climbPicks).go());
        await choose(tester, m.id, on: '2027-01-01');
        if (i == 0) await climb(tester, [20000]);
        await show(
          tester,
          mountains: _withPhotos,
          relief: (_) async => null,
          scale: scale,
          look: look,
          width: width,
          height: 2600,
        );
        expect(tester.takeException(), isNull, reason: m.id);
        expect(find.text('Du bist auf ${m.stages.first.height + 230}\u00a0m.'), findsOneWidget);
        for (final (a, b) in [for (var n = 1; n < m.stages.length; n++) (m.stages[n], m.stages[n - 1])]) {
          final [upper, lower] = [
            for (final s in [a, b]) tester.getRect(find.text(s.name).first),
          ];
          expect(upper.bottom, lessThan(lower.top), reason: '${m.id}, ${a.name}');
        }
        if (const {'watzmann', 'wendelstein'}.contains(m.id)) await shoot(tester, 'berg-${m.id}-$name');
      }
      await tap(tester, 'Anderer Berg');
      expect(tester.takeException(), isNull);
      await shoot(tester, 'berg-alle-$name');
    });
  }

  for (final (name, scale, look, width) in [
    ('hell', 1.0, Brightness.light, 412.0),
    ('dunkel', 1.0, Brightness.dark, 412.0),
    ('schmal', 1.3, Brightness.light, 360.0),
    ('gross', 2.0, Brightness.dark, 360.0),
  ]) {
    testWidgets('Seite mit Berg: $name', (tester) async {
      for (final id in const ['watzmann', 'wendelstein', 'brocken']) {
        await tester.runAsync(() => db.delete(db.climbPicks).go());
        await choose(tester, id, on: '2027-01-01');
        if (id == 'watzmann') await climb(tester, [20000, 20000]);
        await show(tester, scale: scale, look: look, width: width, height: 1100);
        expect(tester.takeException(), isNull);
        expect(find.byType(PeakView), findsOneWidget);
        expect(find.byType(StageList), scale < 1.6 ? findsNothing : findsOneWidget);
        await shoot(tester, 'berg-seite-$id-$name');
      }
    });
  }

  testWidgets('TalkBack: Überschrift, Etappe mit Stand, Zeile als Knopf', (tester) async {
    final semantics = tester.ensureSemantics();
    await show(tester);
    expect(
      tester.getSemantics(find.text('Brocken, 1141\u00a0m')),
      isSemantics(label: 'Brocken, 1141\u00a0m\nEin kurzer Anfang.', isButton: true, hasTapAction: true),
    );
    await tap(tester, 'Ein langer Weg.');
    expect(tester.getSemantics(find.text('Watzmann').last), isSemantics(label: 'Watzmann', isHeader: true));
    expect(find.semantics.byLabel('Ramsau\n670\u00a0m, erreicht'), findsOne);
    expect(find.semantics.byLabel('Watzmann. Du bist auf 670\u00a0m, in Ramsau. Von Norden gesehen.'), findsOne);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    semantics.dispose();
  });
}
