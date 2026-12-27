import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/bath.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/features/bath/bath_device.dart';
import 'package:schritt/features/bath/bath_screen.dart';
import 'package:schritt/features/bath/round_screen.dart';
import 'package:schritt/features/shell/suggestions.dart' show MarkedChip;
import 'package:schritt/features/today/today.dart' show dayAndMonth, daysBefore, nextDay;
import 'package:schritt/src/rust/api/bath.dart';
import 'package:schritt/src/rust/api/purchases.dart' show MarkKind;
import 'package:schritt/src/rust/api/tasks.dart';
import 'package:schritt/src/rust/api/therapy.dart' show ApptKind;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

class FakeBath implements BathDevice {
  FakeBath([this.answer = BathSound.playing]);

  BathSound answer;
  final calls = <String>[];
  final _songs = StreamController<String?>.broadcast();

  void sing(String? name) => _songs.add(name);

  @override
  Stream<String?> get songs => _songs.stream;

  @override
  Future<void> stayAwake(bool on) async => calls.add(on ? 'an' : 'aus');

  @override
  Future<BathSound> start() async {
    calls.add('start');
    return answer;
  }

  @override
  Future<BathSound> next() async {
    calls.add('next');
    return answer;
  }

  @override
  Future<void> pause() async => calls.add('pause');

  @override
  Future<void> stop() async => calls.add('stop');
}

// der Titel steht auf dem Foto des Tages, das jeden Tag ein anderes ist
final belowHead = CustomMinimumContrastGuideline(
  finder: find.byWidgetPredicate(
    // „Auf die Liste“ ist aus, solange nichts im Feld steht
    (w) => w is Text && w.style?.color != Colors.white && w.data != 'Auf die Liste',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DatedDb db;
  late String day;
  // die Uhr der Tippsperre
  var pace = Duration.zero;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });
  setUp(() async {
    rootBundle.clear();
    db = await bareDb();
    await db.savePrefs(
      SettingsCompanion(
        timeZone: Value(noonZone()),
        foodOn: const Value(true),
        apptsOn: const Value(true),
        bathOn: const Value(true),
      ),
    );
    day = await db.today();
  });
  tearDown(() => db.close());

  Future<String> task(String title, {String? from}) => db.saveTask(
    TasksCompanion(
      title: Value(title),
      repeatKind: const Value(RepeatKind.daily),
      startDay: Value(from ?? daysBefore(day, 20)),
    ),
    const [],
  );

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          key: UniqueKey(),
          debugShowCheckedModeBanner: false,
          theme: buildTheme(look),
          home: const Scaffold(body: Text('drunter')),
        ),
      ),
    );
    tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(builder: (_) => page));
    await settled(tester, db);
  }

  Future<void> tap(WidgetTester tester, Finder f, {bool scroll = true}) async {
    if (scroll) await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    pace += const Duration(seconds: 1);
    await tester.tap(f);
    await settled(tester, db);
  }

  Future<T> ask<T>(WidgetTester tester, Future<T> Function() what) async => (await tester.runAsync(what)) as T;

  Future<void> next(WidgetTester tester, [String word = 'Weiter']) => tap(tester, find.text(word));

  // ohne Pause dazwischen, wie mit nassen Fingern
  Future<void> twice(WidgetTester tester, Finder f) async {
    final at = tester.getCenter(f);
    pace += const Duration(seconds: 1);
    await tester.tapAt(at);
    await settled(tester, db);
    pace += const Duration(milliseconds: 150);
    await tester.tapAt(at);
    await settled(tester, db);
  }

  BathScreen page({BathDevice? device, Future<void> Function(BuildContext)? onPickSongs}) =>
      BathScreen(db: db, device: device, onPickSongs: onPickSongs, elapsed: () => pace);

  Future<RoundScreen> round(
    WidgetTester tester,
    BathLength length, {
    BathDevice? device,
    bool music = false,
    Future<void> Function(BuildContext)? onPickSongs,
  }) async {
    final steps = await ask(tester, db.openBathSteps);
    return RoundScreen(
      db: db,
      steps: [
        for (final s in steps)
          if (switch (length) {
            BathLength.long => s.inLong,
            BathLength.short => s.inShort,
            BathLength.twoMin => s.inTwo,
          })
            s,
      ],
      length: length,
      mark: RoundMark(),
      device: device,
      music: music,
      onPickSongs: onPickSongs,
      elapsed: () => pace,
    );
  }

  Future<bool> recorded(WidgetTester tester) => ask(tester, () => db.bathDone(day));

  group('Runde', () {
    testWidgets('ganz kurz: ein Schritt, dann abgehakt, Rückgängig nimmt es zurück', (tester) async {
      final id = await ask(tester, () => task('Duschen'));
      await ask(tester, () async {
        // hier fragt auch eine Aufgabe mit Nachweis nicht
        await (db.update(db.tasks)..where((t) => t.id.equals(id))).write(
          const TasksCompanion(proofMode: Value(Proof.note), timerMin: Value(10)),
        );
        await db.savePrefs(SettingsCompanion(bathTaskId: Value(id)));
      });
      await show(tester, page());
      expect(find.text('Lang, etwa 21 Minuten'), findsOneWidget);
      expect(find.text('Kurz, etwa 8 Minuten'), findsOneWidget);
      await tap(tester, find.text('Ganz kurz, etwa 2 Minuten'));
      expect(find.text('Schritt 1 von 1'), findsOneWidget);
      expect(find.text('Danach: Fertig'), findsOneWidget);
      expect(find.text('Reicht für heute'), findsNothing);
      await next(tester);
      expect(find.text('Fertig. Schön, dass du dich gekümmert hast.'), findsOneWidget);
      expect(find.text('‚Duschen‘ ist abgehakt.'), findsOneWidget);
      expect(await recorded(tester), isTrue);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Rückgängig gemacht. Nichts ist eingetragen.'), findsOneWidget);
      expect(await recorded(tester), isFalse);
      await tap(tester, find.text('Zur Übersicht'));
      expect(find.text('Bad-Runde'), findsOneWidget);
    });

    testWidgets('halb reicht: nach einem Schritt „Reicht für heute“', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      expect(find.text('Schritt 1 von 7'), findsOneWidget);
      expect(find.text('Wasser an und abbrausen'), findsOneWidget);
      expect(find.text('Danach: Kurz einseifen'), findsOneWidget);
      await next(tester, 'Überspringen');
      expect(find.text('Reicht für heute'), findsNothing);
      await next(tester);
      await tap(tester, find.text('Reicht für heute'));
      expect(find.text('Fertig. Schön, dass du dich gekümmert hast.'), findsOneWidget);
      expect(await recorded(tester), isTrue);
    });

    testWidgets('„Zurück“ nimmt den Schritt wieder heraus', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      await next(tester);
      expect(find.text('Reicht für heute'), findsOneWidget);
      await tap(tester, find.text('Zurück'));
      expect(find.text('Schritt 1 von 7'), findsOneWidget);
      expect(find.text('Reicht für heute'), findsNothing);
    });

    testWidgets('zwei schnelle Tipps überspringen keinen Schritt', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      await twice(tester, find.text('Weiter'));
      expect(find.text('Schritt 2 von 7'), findsOneWidget);
      await next(tester);
      expect(find.text('Schritt 3 von 7'), findsOneWidget);
    });

    testWidgets('Doppeltipp auf „Zurück“ geht nur einen Schritt zurück', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      await next(tester);
      await next(tester);
      await twice(tester, find.text('Zurück'));
      expect(find.text('Schritt 2 von 7'), findsOneWidget);
      expect(find.text('Reicht für heute'), findsOneWidget);
    });

    testWidgets('Doppeltipp auf das letzte „Weiter“ lässt das Endbild stehen', (tester) async {
      await show(tester, await round(tester, BathLength.twoMin));
      await twice(tester, find.text('Weiter'));
      expect(find.text('Fertig. Schön, dass du dich gekümmert hast.'), findsOneWidget);
      // auch genau auf dem Knopf, der eben erst dazukam
      await tester.tap(find.text('Zur Übersicht'));
      await settled(tester, db);
      expect(find.text('drunter'), findsNothing);
      await tap(tester, find.text('Zur Übersicht'));
      expect(find.text('drunter'), findsOneWidget);
    });

    for (final by in ['Aufhören', 'Zurück-Geste']) {
      testWidgets('$by aus Versehen: „Weitermachen“ holt Schritt und Auswahl zurück', (tester) async {
        await show(tester, page());
        await tap(tester, find.text('Haare'));
        await tap(tester, find.text('Kurz, etwa 7 Minuten'));
        await next(tester);
        await next(tester);
        if (by == 'Aufhören') {
          await tap(tester, find.text('Aufhören'));
        } else {
          await tester.binding.handlePopRoute();
          await settled(tester, db);
        }
        expect(find.byType(RoundScreen), findsNothing);
        expect(await recorded(tester), isFalse);
        await tap(tester, find.text('Weitermachen'));
        expect(find.text('Schritt 3 von 6'), findsOneWidget);
        await tap(tester, find.text('Reicht für heute'));
        expect(await recorded(tester), isTrue);
        await tester.binding.handlePopRoute();
        await settled(tester, db);
        expect(find.byType(RoundScreen), findsNothing);
        expect(find.text('Weitermachen'), findsNothing);
      });
    }

    testWidgets('„Weitermachen“ gleich nach „Aufhören“: Musik und Display gehören der neuen Runde', (tester) async {
      final bath = FakeBath();
      await show(tester, page(device: bath));
      await tap(tester, find.text('Ganz kurz, etwa 2 Minuten'));
      bath.calls.clear();
      pace += const Duration(seconds: 1);
      await tester.tap(find.text('Aufhören'));
      // der alte Übergang läuft noch
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      tester.widget<SnackBarAction>(find.byType(SnackBarAction)).onPressed();
      await settled(tester, db);
      expect(find.text('Schritt 1 von 1'), findsOneWidget);
      expect(bath.calls.toSet(), {'aus', 'stop', 'an', 'start'});
      expect(bath.calls.lastIndexOf('aus'), lessThan(bath.calls.indexOf('an')));
      expect(bath.calls.lastIndexOf('stop'), lessThan(bath.calls.indexOf('start')));
      bath.sing('Testlied');
      await settled(tester, db);
      expect(find.textContaining('Testlied'), findsOneWidget);
    });

    testWidgets('„Reicht für heute“ aus Versehen: Rückgängig, dann „Weitermachen“', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      await next(tester);
      await next(tester);
      await tap(tester, find.text('Reicht für heute'));
      expect(find.text('Weitermachen'), findsNothing);
      await twice(tester, find.text('Rückgängig'));
      expect(find.text('Rückgängig gemacht. Nichts ist eingetragen.'), findsOneWidget);
      await tap(tester, find.text('Weitermachen'));
      expect(find.text('Schritt 3 von 7'), findsOneWidget);
      expect(find.text('Reicht für heute'), findsOneWidget);
      await tap(tester, find.text('Reicht für heute'));
      expect(find.text('Rückgängig'), findsOneWidget);
      expect(await recorded(tester), isTrue);
    });

    testWidgets('letztes „Überspringen“ aus Versehen: „Zurück“ führt wieder zum Schritt', (tester) async {
      await show(tester, await round(tester, BathLength.twoMin));
      await next(tester, 'Überspringen');
      await tap(tester, find.text('Zurück'));
      expect(find.text('Schritt 1 von 1'), findsOneWidget);
      await next(tester);
      expect(await recorded(tester), isTrue);
    });

    testWidgets('Runde über 04:00 zählt für den neuen Tag', (tester) async {
      db.day = '2026-12-22';
      await show(tester, page());
      await tap(tester, find.text('Ganz kurz, etwa 2 Minuten'));
      db.day = '2026-12-23';
      await next(tester);
      expect(
        [
          for (final d in ['2026-12-22', '2026-12-23']) await ask(tester, () => db.bathDone(d)),
        ],
        [false, true],
      );
    });

    testWidgets('„Aufhören“ und Zurück-Geste tragen nichts ein und fragen nicht', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      await next(tester);
      await tap(tester, find.text('Aufhören'));
      expect(find.text('drunter'), findsOneWidget);
      expect(await recorded(tester), isFalse);
      await show(tester, await round(tester, BathLength.short));
      await next(tester);
      await tester.binding.handlePopRoute();
      await settled(tester, db);
      expect(find.text('drunter'), findsOneWidget);
      expect(await recorded(tester), isFalse);
    });

    testWidgets('alles übersprungen: nichts eingetragen', (tester) async {
      await show(tester, await round(tester, BathLength.twoMin));
      await next(tester, 'Überspringen');
      expect(find.text('Heute nichts davon. Das ist in Ordnung.'), findsOneWidget);
      expect(find.text('Rückgängig'), findsNothing);
      expect(await recorded(tester), isFalse);
    });

    testWidgets('Aufgabe heute nicht dran', (tester) async {
      final id = await ask(tester, () => task('Duschen', from: nextDay(day)));
      await ask(tester, () => db.savePrefs(SettingsCompanion(bathTaskId: Value(id))));
      await show(tester, await round(tester, BathLength.twoMin));
      await next(tester);
      expect(find.text('‚Duschen‘ steht erst morgen an. Die Runde zählt trotzdem.'), findsOneWidget);
    });

    testWidgets('Sätze zu verschobener, weggelegter und für die Woche fertiger Aufgabe', (tester) async {
      db.day = '2026-12-22';
      Future<void> says(String id, String text) async {
        await ask(tester, () => db.savePrefs(SettingsCompanion(bathTaskId: Value(id))));
        await show(tester, await round(tester, BathLength.twoMin));
        await next(tester);
        expect(find.text(text), findsOneWidget);
      }

      final id = await ask(tester, () => task('Duschen', from: '2026-12-01'));
      await ask(tester, () => db.shiftTask(id, '2026-12-28'));
      await says(id, '‚Duschen‘ steht erst am ${dayAndMonth('2026-12-28')} an. Die Runde zählt trotzdem.');
      await ask(tester, () => db.shiftTask(id, null));
      await says(id, 'Heute war ‚Duschen‘ nicht dran. Die Runde zählt trotzdem.');
      final weekly = await ask(
        tester,
        () => db.saveTask(
          const TasksCompanion(
            title: Value('Haare waschen'),
            repeatKind: Value(RepeatKind.perWeek),
            perWeek: Value(1),
            startDay: Value('2026-12-01'),
          ),
          const [],
        ),
      );
      await ask(tester, () => db.complete(weekly, '2026-12-21', 'Europe/Berlin'));
      await says(weekly, '‚Haare waschen‘ ist für diese Woche schon geschafft. Die Runde zählt trotzdem.');
    });

    testWidgets('Speichern scheitert: der Schritt bleibt, noch mal geht', (tester) async {
      await show(tester, await round(tester, BathLength.twoMin));
      await ask(
        tester,
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON bath_rounds BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await next(tester);
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Schritt 1 von 1'), findsOneWidget);
      await ask(tester, () => db.customStatement('DROP TRIGGER voll'));
      await next(tester);
      expect(find.text('Fertig. Schön, dass du dich gekümmert hast.'), findsOneWidget);
    });

    testWidgets('der Satz zum Fehler geht mit dem nächsten Schritt weg', (tester) async {
      await show(tester, await round(tester, BathLength.short));
      await next(tester);
      await ask(
        tester,
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON bath_rounds BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await tap(tester, find.text('Reicht für heute'));
      expect(find.text(notSaved), findsOneWidget);
      await next(tester);
      expect(find.text(notSaved), findsNothing);
      await tap(tester, find.text('Reicht für heute'));
      expect(find.text(notSaved), findsOneWidget);
      await tap(tester, find.text('Zurück'));
      expect(find.text(notSaved), findsNothing);
    });

    testWidgets('Zähneputzen: höchstens alle 30 Sekunden neu, keine laufende Zahl', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const Scaffold(body: BrushTime(secs: 120)),
        ),
      );
      expect(find.text('noch etwa 2 Minuten'), findsOneWidget);
      await tester.pump(const Duration(seconds: 29));
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pump(const Duration(seconds: 31));
      expect(find.text('noch etwa 1 Minute'), findsOneWidget);
      await tester.pump(const Duration(seconds: 60));
      expect(find.text('Fertig geputzt, wann du magst.'), findsOneWidget);
      await tester.pump(const Duration(minutes: 5));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });

  group('Musik und Display', () {
    testWidgets('Display bleibt an, bis die Runde zu ist', (tester) async {
      final phone = FakeBath();
      await show(tester, await round(tester, BathLength.short, device: phone));
      expect(phone.calls, ['an']);
      await tap(tester, find.text('Aufhören'));
      expect(phone.calls, ['an', 'aus']);
    });

    testWidgets('Lied, Pause, nächstes, von außen angehalten', (tester) async {
      final phone = FakeBath();
      await show(tester, await round(tester, BathLength.short, device: phone, music: true));
      phone.sing('Sommerlied.mp3');
      await tester.pumpAndSettle();
      expect(find.text('Sommerlied'), findsOneWidget);
      await tap(tester, find.text('Nächstes Lied'));
      await tap(tester, find.text('Pause'));
      expect(phone.calls, ['an', 'start', 'next', 'pause']);
      expect(find.text('Sommerlied'), findsNothing);
      await tap(tester, find.text('Musik an'));
      phone.sing('Sommerlied');
      await tester.pumpAndSettle();
      phone.sing(null);
      await tester.pumpAndSettle();
      expect(find.text('Musik an'), findsOneWidget);
      await tap(tester, find.text('Aufhören'));
      expect(phone.calls.last, anyOf('stop', 'aus'));
      expect(phone.calls, contains('stop'));
    });

    for (final (sound, text) in [
      (BathSound.noSongs, 'Noch keine Lieder gewählt.'),
      (BathSound.alarm, 'Solange der Wecker läuft, bleibt die Musik aus.'),
      (BathSound.failed, 'Die Musik geht gerade nicht.'),
    ]) {
      testWidgets('$sound: die Runde geht trotzdem', (tester) async {
        await show(tester, await round(tester, BathLength.short, device: FakeBath(sound), music: true));
        expect(find.text(text), findsOneWidget);
        await next(tester);
        expect(find.text('Schritt 2 von 7'), findsOneWidget);
      });
    }

    testWidgets('nach „Lieder wählen“ geht die Musik in derselben Runde an', (tester) async {
      final phone = FakeBath(BathSound.noSongs);
      await show(
        tester,
        await round(
          tester,
          BathLength.short,
          device: phone,
          music: true,
          onPickSongs: (context) => Navigator.push(
            context,
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(appBar: AppBar(title: const Text('Weckmusik'))),
            ),
          ),
        ),
      );
      await next(tester);
      await tap(tester, find.text('Lieder wählen'));
      expect(phone.calls, ['an', 'start']);
      phone.answer = BathSound.playing;
      await tester.pageBack();
      await settled(tester, db);
      expect(find.text('Schritt 2 von 7'), findsOneWidget);
      expect(find.text('Noch keine Lieder gewählt.'), findsNothing);
      expect(phone.calls, ['an', 'start', 'start']);
      phone.sing('Sommerlied');
      await tester.pumpAndSettle();
      expect(find.text('Pause'), findsOneWidget);
    });

    testWidgets('ohne Gerät kein Schalter', (tester) async {
      await show(tester, page());
      expect(find.text('Mit Musik'), findsNothing);
      await show(tester, page(device: FakeBath()));
      await tap(tester, find.text('Mit Musik'));
      expect((await ask(tester, db.prefs)).bathMusic, isFalse);
    });
  });

  group('Seite', () {
    testWidgets('Teil abgewählt: neue Minuten, ohne Schritt bleibt der Knopf aus', (tester) async {
      await show(tester, page());
      await tap(tester, find.text('Duschen'));
      expect(find.text('Lang, etwa 12 Minuten'), findsOneWidget);
      expect(find.text('Kurz, etwa 4 Minuten'), findsOneWidget);
      await tap(tester, find.text('Zähne'));
      expect(find.text('Dafür bleibt gerade kein Schritt.'), findsOneWidget);
      await tap(tester, find.text('Ganz kurz'));
      expect(find.byType(RoundScreen), findsNothing);
    });

    testWidgets('Aufgabe verbinden, ändern, gelöschte fällt weg', (tester) async {
      final id = await ask(tester, () => task('Duschen'));
      await show(tester, page());
      await tap(tester, find.text('Mit einer Aufgabe verbinden'));
      await tap(tester, find.widgetWithText(ListTile, 'Duschen'));
      expect(find.text('Zählt für: Duschen'), findsWidgets);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Mit einer Aufgabe verbinden'), findsOneWidget);
      await ask(tester, () => db.savePrefs(SettingsCompanion(bathTaskId: Value(id))));
      await settled(tester, db);
      expect(find.text('Ändern'), findsOneWidget);
      await ask(tester, () => db.deleteTask(id));
      await settled(tester, db);
      expect(find.text('Mit einer Aufgabe verbinden'), findsOneWidget);
    });

    testWidgets('Nachkaufen: Chip, noch mal, eigenes Feld, Rückgängig', (tester) async {
      await show(tester, page());
      await tap(tester, find.text('Shampoo'));
      expect(find.text('Shampoo steht auf der Liste.'), findsOneWidget);
      final chip = find.widgetWithText(MarkedChip, 'Shampoo');
      expect(find.descendant(of: chip, matching: find.byIcon(Icons.check_rounded)), findsOneWidget);
      expect(find.bySemanticsLabel('Shampoo, auf der Liste'), findsOneWidget);
      await tap(tester, find.text('Shampoo'));
      expect(find.text('Steht schon auf der Liste.'), findsOneWidget);
      final field = find.byType(TextField);
      expect(tester.widget<TextField>(field).showCursor, isFalse);
      // ein Hinweis im Knoten des Felds ginge auf Android verloren
      expect(tester.getSemantics(find.textContaining('Tipp an, was leer ist.')).flagsCollection.isTextField, isFalse);
      expect(tester.getSemantics(field).flagsCollection.isTextField, isTrue);
      expect(tester.getSemantics(field).label, 'Etwas anderes');
      await tester.enterText(field, 'Waschlappen');
      await tester.pump();
      await tap(tester, find.text('Auf die Liste'));
      expect(tester.widget<TextField>(field).controller!.text, '');
      expect([for (final (_, food) in await ask(tester, db.shoppingList)) food.name], ['Shampoo', 'Waschlappen']);
      await tap(tester, find.text('Rückgängig'));
      expect([for (final (_, food) in await ask(tester, db.shoppingList)) food.name], ['Shampoo']);
      await ask(tester, () async => db.deleteItem((await db.shoppingList()).single.$1.id));
      await settled(tester, db);
      expect(find.bySemanticsLabel('Shampoo auf die Liste'), findsOneWidget);
    });

    testWidgets('Nachkaufen: kennt die App die Sache, merkt sich der Chip auch, dass sie leer ist', (tester) async {
      await ask(tester, () async {
        await db.putOnList([(name: 'Shampoo', amount: null, unit: null, kind: GroceryKind.household, line: null)]);
        await db.deleteItem((await db.shoppingList()).single.$1.id);
      });
      await show(tester, page());
      Future<List<MarkKind>> marks() async => [
        for (final m in await (db.select(db.groceryMarks)..where((m) => m.deletedAt.isNull())).get()) m.kind,
      ];
      await tap(tester, find.text('Shampoo'));
      expect(find.text('Shampoo steht auf der Liste.'), findsOneWidget);
      expect(await ask(tester, marks), [MarkKind.empty]);
      expect((await ask(tester, db.shoppingList)).single.$1.origin, ShopOrigin.empty);
      await tap(tester, find.text('Rückgängig'));
      expect(await ask(tester, marks), isEmpty);
      expect(await ask(tester, db.shoppingList), isEmpty);
    });

    testWidgets('Nachkaufen: Speichern scheitert, das Getippte bleibt', (tester) async {
      await show(tester, page());
      await ask(
        tester,
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE INSERT ON shopping BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tester.enterText(find.byType(TextField), 'Waschlappen');
      await tester.pump();
      await tap(tester, find.text('Auf die Liste'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Waschlappen'), findsOneWidget);
    });

    testWidgets('Essen aus: Satz und Einschalten', (tester) async {
      await ask(tester, () => db.savePrefs(const SettingsCompanion(foodOn: Value(false))));
      await show(tester, page());
      expect(find.text('Die Einkaufsliste gehört zu Essen, das ist aus.'), findsOneWidget);
      await tap(tester, find.text('Einschalten'));
      expect(find.text('Shampoo'), findsOneWidget);
    });

    testWidgets('Friseur: heute, Rückgängig, Abstand, Termin mit Titel', (tester) async {
      await show(tester, page());
      expect(find.text('Noch kein Besuch eingetragen.'), findsOneWidget);
      await tap(tester, find.text('War heute da'));
      expect(find.text('Zuletzt heute'), findsOneWidget);
      expect(find.text('War heute da'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Noch kein Besuch eingetragen.'), findsOneWidget);
      await tap(tester, find.byTooltip('Eine Woche mehr'));
      expect((await ask(tester, db.prefs)).barberWeeks, 7);
      await tap(tester, find.text('Termin eintragen'));
      expect(find.widgetWithText(TextField, 'Friseur'), findsOneWidget);
    });

    testWidgets('Tageswechsel bei offener Seite: es gilt der neue Tag', (tester) async {
      db.day = '2026-12-22';
      await show(tester, page());
      db.day = '2026-12-23';
      await tap(tester, find.text('War heute da'));
      expect((await ask(tester, db.prefs)).barberDay, '2026-12-23');
    });

    testWidgets('Friseur: Doppeltipp auf „War heute da“, Rückgängig kennt den alten Tag noch', (tester) async {
      final old = daysBefore(day, 20);
      await ask(tester, () => db.savePrefs(SettingsCompanion(barberDay: Value(old))));
      await show(tester, page());
      final button = find.text('War heute da');
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.tap(button);
      await settled(tester, db);
      expect((await ask(tester, db.prefs)).barberDay, day);
      await tap(tester, find.text('Rückgängig'));
      expect((await ask(tester, db.prefs)).barberDay, old);
    });

    testWidgets('Friseur: „Gerade nicht“ nimmt „Wäre jetzt dran“ für 30 Tage weg', (tester) async {
      db.day = '2026-12-22';
      await ask(tester, () => db.savePrefs(const SettingsCompanion(barberDay: Value('2026-10-01'))));
      await show(tester, page());
      expect(find.text('Wäre jetzt dran.'), findsOneWidget);
      await tap(tester, find.text('Gerade nicht'));
      expect(find.text('Wäre jetzt dran.'), findsNothing);
      expect(find.text('Gerade nicht'), findsNothing);
      expect(find.text('Ruhig bis ${dayAndMonth('2027-01-21')}.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(find.text('Wäre jetzt dran.'), findsOneWidget);
      await ask(
        tester,
        () =>
            db.customStatement("CREATE TRIGGER voll BEFORE UPDATE ON settings BEGIN SELECT RAISE(ABORT, 'voll'); END"),
      );
      await tap(tester, find.text('Gerade nicht'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('Wäre jetzt dran.'), findsOneWidget);
    });

    testWidgets('Friseur: Termine aus, kein „Termin eintragen“', (tester) async {
      await ask(tester, () => db.savePrefs(const SettingsCompanion(apptsOn: Value(false))));
      await show(tester, page());
      expect(find.text('Anderer Tag'), findsOneWidget);
      expect(find.text('Termin eintragen'), findsNothing);
    });

    testWidgets('Friseur: Frage nach dem Termin', (tester) async {
      final past = DateTime.now().subtract(const Duration(days: 3));
      await ask(tester, () => db.saveAppointment(title: 'Friseur', at: past, kind: ApptKind.other));
      await show(tester, page());
      expect(find.textContaining('Warst du am'), findsOneWidget);
      await tap(tester, find.text('Nein'));
      expect(find.textContaining('Warst du am'), findsNothing);
      await tap(tester, find.text('Rückgängig'));
      await tap(tester, find.text('Ja'));
      expect(find.textContaining('Zuletzt am'), findsOneWidget);
    });

    testWidgets('Laden scheitert: Satz und noch mal versuchen', (tester) async {
      await ask(tester, () => db.customStatement('ALTER TABLE bath_rounds RENAME TO weg'));
      await show(tester, page());
      expect(find.textContaining('Das ließ sich gerade nicht laden'), findsOneWidget);
      await ask(tester, () => db.customStatement('ALTER TABLE weg RENAME TO bath_rounds'));
      await tap(tester, find.text('Noch mal versuchen'));
      expect(find.text('Lang, etwa 21 Minuten'), findsOneWidget);
    });

    for (final scale in [1.0, 2.0]) {
      testWidgets('„Etwas ist leer“ springt zu Nachkaufen, ohne vorher zu scrollen, Schrift $scale', (tester) async {
        await show(tester, page(), size: const Size(360, 780), scale: scale);
        expect(find.text('Nachkaufen'), findsNothing);
        await tap(tester, find.textContaining('Ganz kurz'), scroll: scale > 1);
        await next(tester);
        await tap(tester, find.text('Etwas ist leer'));
        expect(tester.getTopLeft(find.text('Nachkaufen')).dy, inInclusiveRange(0, 779));
        expect(find.text('Zahnpasta').hitTestable(), findsOneWidget);
      });
    }
  });

  group('Aussehen', () {
    for (final (name, look, scale) in [
      ('hell', Brightness.light, 1.0),
      ('dunkel', Brightness.dark, 1.0),
      ('200', Brightness.light, 2.0),
    ]) {
      testWidgets('$name: Kontrast, Tippflächen, Namen, nichts läuft über', (tester) async {
        final handle = tester.ensureSemantics();
        final id = await ask(tester, () => task('Morgens in Ruhe duschen und danach die Haare föhnen'));
        await ask(
          tester,
          () => db.savePrefs(SettingsCompanion(bathTaskId: Value(id), barberDay: Value(daysBefore(day, 60)))),
        );
        Future<void> check(String shot) async {
          expect(tester.takeException(), isNull);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(belowHead));
          await takePicture(tester, 'bad-$shot-$name');
        }

        await show(
          tester,
          page(device: FakeBath()),
          scale: scale,
          look: look,
          size: Size(360, scale == 1 ? 1700 : 3400),
        );
        await tester.runAsync(
          () => precacheImage(const AssetImage('assets/heads/01.webp'), pictureFrame.currentContext!),
        );
        await check('seite');

        final phone = FakeBath();
        await show(
          tester,
          await round(tester, BathLength.long, device: phone, music: true),
          scale: scale,
          look: look,
          size: const Size(360, 720),
        );
        phone.sing('Ein ziemlich langer Liedname, der sicher nicht in eine Zeile passt');
        await tester.pumpAndSettle();
        await next(tester);
        await check('runde');
        await tap(tester, find.text('Reicht für heute'));
        await check('ende');
        await tap(tester, find.text('Rückgängig'));
        await check('zurueckgenommen');
        handle.dispose();
      });
    }

    test('kein Wort über Aussehen, Geruch oder Körper', () {
      final words = RegExp(
        r'riech|geruch|stink|körper|aussehen|gepflegt|hübsch|schmutz|dreck|ungepflegt',
        caseSensitive: false,
      );
      for (final file in Directory('lib/features/bath').listSync().whereType<File>()) {
        for (final line in file.readAsLinesSync().where((l) => l.contains("'"))) {
          expect(words.hasMatch(line), isFalse, reason: line);
        }
      }
    });
  });
}
