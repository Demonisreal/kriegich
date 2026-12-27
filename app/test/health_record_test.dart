import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/health.dart';
import 'package:schritt/data/photo_files.dart';
import 'package:schritt/features/food/in_shop_screen.dart' show screenChannel;
import 'package:schritt/features/health/health.dart';
import 'package:schritt/features/health/health_screen.dart';
import 'package:schritt/features/health/practice_screen.dart';
import 'package:schritt/features/shell/camera_screen.dart' show PhotoKit;
import 'package:schritt/features/today/today.dart' show daysBefore, nextDay;
import 'package:schritt/features/wake/lens.dart' show Shutter, lensCloser;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';
import 'package:timezone/data/latest.dart' as tzdata;

import 'fakes.dart';
import 'pictures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory home;
  late AppDb db;
  late String day;
  final sides = <int>[];

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    tzdata.initializeTimeZones();
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    lensCloser.forget();
    sides.clear();
    home = Directory.systemTemp.createTempSync('schritt_akte_');
    db = await bareDb(dir: home);
    await db.savePrefs(SettingsCompanion(timeZone: Value(noonZone()), healthOn: const Value(true)));
    day = await db.today();
  });
  tearDown(() async {
    await db.close();
    home.deleteSync(recursive: true);
  });

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Future<void> open(
    WidgetTester tester, {
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(360, 2600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(look),
        locale: const Locale('de'),
        supportedLocales: const [Locale('de')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        builder: (_, page) => RepaintBoundary(key: pictureFrame, child: page),
        home: HealthScreen(
          db: db,
          kit: PhotoKit(
            waker: FakeWaker(),
            lens: FakeLens.new,
            shrink: (jpeg, side) async {
              sides.add(side);
              return jpeg;
            },
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    if (f.evaluate().isEmpty) await tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await settle(tester);
  }

  Future<void> typeDay(WidgetTester tester, String to) async {
    await tester.tap(find.byIcon(Icons.edit_outlined));
    await tester.pumpAndSettle();
    final [y, m, d] = to.split('-');
    await tester.enterText(find.byType(TextField).last, '$d.$m.$y');
    await tester.tap(find.text('OK'));
    await settle(tester);
  }

  Finder field(String label, [int at = 0]) => find
      .descendant(
        of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label),
        matching: find.byType(TextField),
      )
      .at(at);

  Future<void> type(WidgetTester tester, String label, String text, [int at = 0]) async {
    await tester.ensureVisible(field(label, at));
    await tester.enterText(field(label, at), text);
    await tester.pumpAndSettle();
  }

  Finder pill(String word) => find.widgetWithText(OutlinedButton, word);

  Future<List<LabRow>> labs(WidgetTester tester) async => (await tester.runAsync(db.labRows))!;

  Future<void> lab(WidgetTester tester, String on, String name, String raw, {String unit = '', String high = ''}) =>
      tester.runAsync(
        () => db.saveLab(
          day: on,
          lab: 'Labor am Markt',
          note: '',
          lines: [(name: name, raw: raw, unit: unit, refLow: '', refHigh: high)],
        ),
      );

  group('Blutwerte', () {
    testWidgets('eintragen mit Chips, Rückgängig nimmt alles zurück', (tester) async {
      await open(tester);
      await tap(tester, pill('Blutwerte'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Wähl noch den Tag.'), findsOneWidget);
      await tap(tester, pill('Heute'));
      expect(find.text('Trag noch einen Wert ein.'), findsOneWidget);
      await type(tester, 'Name', 'vita');
      expect(find.byType(ChoiceChip), findsNWidgets(2 + labUnits.length));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Vitamin D'));
      expect(find.text('Bei „Vitamin D“ fehlt noch der Wert.'), findsOneWidget);
      await type(tester, 'Wert', '42');
      await tap(tester, find.widgetWithText(ChoiceChip, 'ng/ml'));
      expect(find.byType(ChoiceChip), findsNothing);
      await type(tester, 'Von', '30');
      await type(tester, 'Bis', '100');
      await tap(tester, find.text('Noch ein Wert'));
      // ein schon eingetragener Name wird nicht noch einmal vorgeschlagen
      expect(find.widgetWithText(ChoiceChip, 'Vitamin D'), findsNothing);
      await type(tester, 'Name', 'Ferritin', 1);
      await type(tester, 'Wert', '<0,5', 1);
      await takePicture(tester, 'werte_editor');
      await tap(tester, find.text('Speichern'));

      final [vitamin, ferritin] = await labs(tester);
      expect((vitamin.report.day, vitamin.value.value, vitamin.value.unit), (day, 42.0, 'ng/ml'));
      expect((vitamin.value.refLow, vitamin.value.refHigh, ferritin.value.raw), ('30', '100', '<0,5'));
      expect(find.text('42\u00a0ng/ml · ${fullDate(day)}'), findsOneWidget);
      expect(find.text(labFoot), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await labs(tester), isEmpty);
      expect(find.text(labFoot), findsNothing);
    });

    testWidgets('„1.200“ fragt nach, beide Chips setzen ihre Zahl, das Zeichen davor bleibt', (tester) async {
      for (final (typed, chip, saved) in [
        ('1.200', '1200', '1200'),
        ('1.200', '1,2', '1,2'),
        ('<1.200', '1,2', '<1,2'),
      ]) {
        await open(tester);
        await tap(tester, pill('Blutwerte'));
        await tap(tester, pill('Heute'));
        await type(tester, 'Name', 'Thrombozyten');
        await type(tester, 'Wert', typed);
        expect(find.text('Meinst du 1200 oder 1,2?'), findsOneWidget);
        await tap(tester, find.text('Speichern'));
        expect(find.text('Bei „Thrombozyten“ ist noch offen, welche Zahl gemeint ist.'), findsOneWidget);
        await tap(tester, find.widgetWithText(ChoiceChip, chip));
        expect(find.textContaining('Meinst du'), findsNothing);
        await tap(tester, find.text('Speichern'));
        final row = (await labs(tester)).single;
        expect(row.value.raw, saved);
        await tester.runAsync(() => db.dropLab(row.report.id));
      }
    });

    testWidgets('„negativ“ wird als Text gespeichert', (tester) async {
      await open(tester);
      await tap(tester, pill('Blutwerte'));
      await tap(tester, pill('Heute'));
      await type(tester, 'Name', 'CRP');
      await type(tester, 'Wert', 'negativ');
      await tap(tester, find.text('Speichern'));
      final value = (await labs(tester)).single.value;
      expect((value.raw, value.value, value.sign), ('negativ', null, null));
      expect(find.text('negativ · ${fullDate(day)}'), findsOneWidget);
    });

    testWidgets('ein Wert: neueste oben, Medikamente nur daneben, ohne ein Wort dazu, was er heißt', (tester) async {
      await lab(tester, '2026-01-10', 'Vitamin D', '30', unit: 'ng/ml', high: '100');
      await lab(tester, '2026-07-14', 'vitamin  d', '142', unit: 'ng/ml', high: '100');
      await lab(tester, '2026-07-14', 'Vitamin D3', '7');
      await tester.runAsync(() async {
        const med = MedsCompanion(
          name: Value('Mittel A'),
          dose: Value('50 mg'),
          perIntake: Value(1),
          startDay: Value('2025-01-10'),
        );
        final id = await db.saveMed(med, [480]);
        await db.saveMed(med.copyWith(id: Value(id), dose: const Value('100 mg')), [480], doseFrom: '2026-05-02');
      });
      await open(tester);
      await tap(tester, find.text('vitamin  d'));
      final lines = [
        '${fullDate('2026-07-14')}: 142\u00a0ng/ml',
        '${fullDate('2026-05-02')}: Mittel A von 50\u00a0mg auf 100\u00a0mg',
        '${fullDate('2026-01-10')}: 30\u00a0ng/ml',
      ];
      expect(
        [...lines]..sort((a, b) => tester.getTopLeft(find.text(a)).dy.compareTo(tester.getTopLeft(find.text(b)).dy)),
        lines,
      );
      expect(find.text(medsBeside), findsOneWidget);
      expect(find.text('Auf dem Befund: bis 100'), findsNWidgets(2));
      expect(find.text(labFoot), findsOneWidget);
      expect(find.textContaining('begonnen'), findsNothing);
      final said = tester.widgetList<Text>(find.byType(Text)).map((t) => t.data ?? '').join(' ').toLowerCase();
      expect(find.textContaining('begonnen'), findsNothing);
      for (final word in ['hoch', 'niedrig', 'auffällig', 'normal', 'über dem', 'unter dem']) {
        expect(said, isNot(contains(word)));
      }
      // über und im Bereich sehen gleich aus
      Color? shade(String text) => tester.widget<Text>(find.text(text)).style!.color;
      expect(shade(lines.first), shade(lines.last));
      await takePicture(tester, 'wert_verlauf');
    });

    testWidgets('zwei Einheiten stehen in getrennten Listen, eine Medikamenten-Änderung nur einmal', (tester) async {
      await lab(tester, '2026-01-10', 'Eisen', '80', unit: 'µg/dl');
      await lab(tester, '2026-07-14', 'Eisen', '14', unit: 'µmol/l');
      await lab(tester, '2026-06-10', 'Eisen', '90', unit: 'µg/dl');
      await tester.runAsync(
        () => db.saveMed(
          const MedsCompanion(
            name: Value('Mittel A'),
            dose: Value('50 mg'),
            perIntake: Value(1),
            startDay: Value('2026-05-02'),
          ),
          [480],
        ),
      );
      await open(tester);
      await tap(tester, find.text('Eisen'));
      double at(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(at('${fullDate('2026-07-14')}: 14\u00a0µmol/l'), lessThan(at('Mit anderer Einheit eingetragen')));
      expect(at('Mit anderer Einheit eingetragen'), lessThan(at('${fullDate('2026-01-10')}: 80\u00a0µg/dl')));
      expect(find.text('${fullDate('2026-05-02')}: Mittel A eingetragen'), findsOneWidget);
    });

    testWidgets('ändern öffnet den ganzen Befund, löschen und zurück', (tester) async {
      await tester.runAsync(
        () => db.saveLab(
          day: '2026-07-14',
          lab: '',
          note: '',
          lines: [
            for (final name in ['Eisen', 'Ferritin']) (name: name, raw: '50', unit: '', refLow: '', refHigh: ''),
          ],
        ),
      );
      await open(tester);
      await tap(tester, find.text('Eisen'));
      await tap(tester, find.text('Ändern'));
      expect(find.text('Wert 2'), findsOneWidget);
      await tap(tester, find.byType(BackButton));
      expect(find.text('Änderungen verwerfen?'), findsNothing);
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.bySemanticsLabel('Wert 2 entfernen'));
      await type(tester, 'Wert', '51');
      await tap(tester, find.text('Speichern'));
      expect([for (final r in await labs(tester)) (r.value.name, r.value.raw)], [('Eisen', '51')]);
      await tap(tester, find.text('Ändern'));
      await tap(tester, find.text('Blutwerte löschen'));
      expect(await labs(tester), isEmpty);
      expect(find.text('Zu diesem Wert steht nichts mehr da.'), findsOneWidget);
      await tap(tester, find.text('Rückgängig'));
      expect(await labs(tester), hasLength(1));
    });

    testWidgets('scheitert das Speichern, bleibt alles stehen', (tester) async {
      await open(tester);
      await tap(tester, pill('Blutwerte'));
      await tap(tester, pill('Heute'));
      await type(tester, 'Name', 'Eisen');
      await type(tester, 'Wert', '80');
      await tester.runAsync(
        () => db.customStatement(
          "CREATE TRIGGER voll BEFORE INSERT ON lab_values BEGIN SELECT RAISE(ABORT, 'voll'); END",
        ),
      );
      await tap(tester, find.text('Speichern'));
      expect(find.text(notSaved), findsOneWidget);
      expect(find.text('80'), findsOneWidget);
      expect(await tester.runAsync(() => db.select(db.labReports).get()), isEmpty);
      await tester.runAsync(() => db.customStatement('DROP TRIGGER voll'));
      await tap(tester, find.text('Speichern'));
      expect(await labs(tester), hasLength(1));
    });

    testWidgets('jeder Hinweis neben einem Feld ist ein eigener Knoten', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      await tap(tester, pill('Blutwerte'));
      await type(tester, 'Wert', '1.200');
      final asked = tester.getSemantics(find.text('Meinst du 1200 oder 1,2?'));
      expect((asked.flagsCollection.isTextField, asked.flagsCollection.isLiveRegion), (false, true));
      expect(tester.getSemantics(field('Name')).label, 'Name\nZum Beispiel Vitamin D');
      expect(tester.getSemantics(field('Von')).label, 'Von\nFreiwillig');
      for (final f in tester.widgetList<TextField>(find.byType(TextField))) {
        expect((f.enableSuggestions, f.autocorrect, f.enableIMEPersonalizedLearning), (false, false, false));
      }
      semantics.dispose();
    });
  });

  group('Impfung', () {
    testWidgets('die Auffrischung kommt in die Vorsorge, Rückgängig nimmt beides zurück', (tester) async {
      await open(tester);
      await tap(tester, pill('Impfung'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Grippe'));
      await tap(tester, pill('Heute'));
      await tap(tester, pill('Tag wählen'));
      final next = daysBefore(day, -365);
      await typeDay(tester, next);
      await takePicture(tester, 'impfung_editor');
      await tap(tester, find.text('Speichern'));
      expect(find.text('Eingetragen: Grippe, Auffrischung ab ${fullDate(next)}'), findsOneWidget);
      final flu = (await tester.runAsync(() => db.checkupLike('flu')))!;
      expect((flu.title, flu.lastDay, flu.nextDay), ('Grippe-Impfung', day, next));
      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(() => db.checkupLike('flu')), isNull);
      expect(await tester.runAsync(db.liveShots), isEmpty);
    });

    testWidgets('umbenannt in der Vorsorge: die Seite sagt vorher, dass ein zweiter Eintrag entsteht', (tester) async {
      final next = daysBefore(day, -365);
      await tester.runAsync(
        () => db.saveShot(
          name: 'Masern',
          day: '2026-07-14',
          booster: (title: 'Impfung: Masern', preset: null, day: next),
        ),
      );
      Future<void> again() async {
        await open(tester);
        await tap(tester, find.text('Masern'));
        await tap(tester, pill('Tag wählen'));
        await typeDay(tester, next);
      }

      await again();
      expect(find.text('Ändert den Eintrag in der Vorsorge: „Impfung: Masern“'), findsOneWidget);
      await type(tester, 'Name', 'Masern, zweite');
      expect(find.text('Neuer Eintrag in der Vorsorge: „Impfung: Masern, zweite“'), findsOneWidget);

      final entry = (await tester.runAsync(db.liveCheckups))!.firstWhere((c) => c.title == 'Impfung: Masern');
      await tester.runAsync(() => db.changeCheckup(entry.id, const CheckupsCompanion(title: Value('Masernschutz'))));
      await again();
      expect(find.text('Neuer Eintrag in der Vorsorge: „Impfung: Masern“'), findsOneWidget);
    });

    testWidgets('steht die alte Auffrischung noch, sagt es die Leiste', (tester) async {
      const still = 'Weiter oben steht noch die Auffrischung „Grippe-Impfung“.';
      await tester.runAsync(
        () => db.saveShot(
          name: 'Grippe',
          day: '2025-10-14',
          booster: (title: 'Grippe-Impfung', preset: 'flu', day: '2026-10-01'),
        ),
      );
      await open(tester);
      await tap(tester, pill('Impfung'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Grippe'));
      await tap(tester, pill('Heute'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Eingetragen: Grippe. $still'), findsOneWidget);
      expect((await tester.runAsync(() => db.checkupLike('flu')))!.nextDay, '2026-10-01');
      await tap(tester, find.text('Grippe').first);
      await tap(tester, find.text('Impfung löschen'));
      expect(find.text('Gelöscht: Grippe. $still'), findsOneWidget);
      expect((await tester.runAsync(() => db.checkupLike('flu')))!.nextDay, '2026-10-01');
    });

    testWidgets('geht die Vorsorge danach nicht zu lesen, ist die Impfung trotzdem gespeichert', (tester) async {
      await open(tester);
      await tap(tester, pill('Impfung'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Grippe'));
      await tap(tester, pill('Heute'));
      await tester.runAsync(() => db.customStatement('ALTER TABLE checkups RENAME TO weg'));
      await tap(tester, find.text('Speichern'));
      expect(find.text(notSaved), findsNothing);
      expect(find.text('Eingetragen: Grippe'), findsOneWidget);
      expect(await tester.runAsync(db.liveShots), hasLength(1));
      await tester.runAsync(() => db.customStatement('ALTER TABLE weg RENAME TO checkups'));
    });

    testWidgets('was fehlt oder nicht passt, steht über „Speichern“', (tester) async {
      await open(tester);
      await tap(tester, pill('Impfung'));
      await tap(tester, find.text('Speichern'));
      expect(find.text('Schreib noch dazu, welche Impfung es war.'), findsOneWidget);
      await type(tester, 'Name', 'Gelbfieber');
      expect(find.text('Wähl noch den Tag.'), findsOneWidget);
      await tap(tester, pill('Tag wählen').first);
      await typeDay(tester, nextDay(day));
      expect(find.text('Der Tag liegt noch vor dir.'), findsOneWidget);
      await tap(tester, pill('Heute'));
      expect(find.text('Der Tag liegt noch vor dir.'), findsNothing);
      await tap(tester, pill('Tag wählen'));
      await typeDay(tester, day);
      expect(find.text('Impfung und Auffrischung haben denselben Tag.'), findsOneWidget);
      await tap(tester, find.byIcon(Icons.event_rounded).last);
      await typeDay(tester, daysBefore(day, 1));
      expect(find.text('Die Auffrischung liegt vor der Impfung.'), findsOneWidget);
      await tap(tester, find.text('Leeren'));
      await tap(tester, find.text('Speichern'));
      expect((await tester.runAsync(db.liveShots))!.single.name, 'Gelbfieber');
      expect(await tester.runAsync(db.liveCheckups), hasLength(1));
      await tap(tester, find.text('Gelbfieber'));
      await tap(tester, find.text('Impfung löschen'));
      expect(await tester.runAsync(db.liveShots), isEmpty);
    });
  });

  group('Befund', () {
    File shot(String path) => File('${home.path}/$path');

    // ein echtes kleines Bild, sonst stünde überall der Satz vom fehlenden Foto
    Future<String> photo(WidgetTester tester, String name) async {
      final path = 'photos/health/$name.jpg';
      await tester.runAsync(() async {
        shot(path).createSync(recursive: true);
        File('../crates/vision/tests/img/exif_6.jpg').copySync(shot(path).path);
      });
      return path;
    }

    Future<void> shoot(WidgetTester tester) async {
      await tester.runAsync(() async {
        await tester.tap(find.byType(Shutter));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await settle(tester);
    }

    Future<Finding> finding(WidgetTester tester, List<String> photos) async {
      await tester.runAsync(
        () => db.saveFinding(day: '2026-07-14', title: 'EKG', place: 'Praxis am Markt', note: '', photos: photos),
      );
      return (await tester.runAsync(db.liveFindings))!.first;
    }

    testWidgets('eintragen mit Foto, nach dem fünften gibt es keinen Knopf mehr', (tester) async {
      await open(tester);
      await tap(tester, pill('Befund'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'Arztbrief'));
      await tap(tester, pill('Heute'));
      for (var i = 0; i < 5; i++) {
        await tap(tester, pill(i == 0 ? 'Foto machen' : 'Noch ein Foto'));
        await shoot(tester);
      }
      expect(pill('Noch ein Foto'), findsNothing);
      expect(sides, List.filled(5, 2048));
      await tap(tester, find.bySemanticsLabel('Foto 2 entfernen'));
      expect(pill('Noch ein Foto'), findsOneWidget);
      await tap(tester, find.text('Speichern'));
      final made = (await tester.runAsync(db.liveFindings))!.single;
      expect((made.title, made.day, findingPhotos(made).length), ('Arztbrief', day, 4));
      expect(Directory('${home.path}/photos/health').listSync(), hasLength(4));
      expect(find.text('${fullDate(day)} · 4\u00a0Fotos'), findsOneWidget);
    });

    testWidgets('verworfen: das neue Foto bleibt nicht liegen', (tester) async {
      await open(tester);
      await tap(tester, pill('Befund'));
      await tap(tester, pill('Foto machen'));
      await shoot(tester);
      expect(Directory('${home.path}/photos/health').listSync(), hasLength(1));
      await tap(tester, find.byType(BackButton));
      await tap(tester, find.text('Verwerfen'));
      // die Seite räumt erst auf, wenn sie ganz weg ist
      await tester.pumpAndSettle();
      await settle(tester);
      expect(Directory('${home.path}/photos/health').listSync(), isEmpty);
    });

    testWidgets('eingetragen und rückgängig: das neue Foto bleibt nicht liegen', (tester) async {
      await open(tester);
      await tap(tester, pill('Befund'));
      await tap(tester, find.widgetWithText(ChoiceChip, 'EKG'));
      await tap(tester, pill('Heute'));
      await tap(tester, pill('Foto machen'));
      await shoot(tester);
      await tap(tester, find.text('Speichern'));
      expect(Directory('${home.path}/photos/health').listSync(), hasLength(1));
      await tap(tester, find.text('Rückgängig'));
      expect(await tester.runAsync(db.liveFindings), isEmpty);
      expect(Directory('${home.path}/photos/health').listSync(), isEmpty);
    });

    testWidgets('Änderung mit neuem Foto rückgängig: das alte bleibt, das neue geht', (tester) async {
      final (old, fresh) = (await photo(tester, 'a'), await photo(tester, 'b'));
      final before = await finding(tester, [old]);
      await tester.runAsync(() async {
        final undo = await db.saveFinding(
          id: before.id,
          day: before.day,
          title: before.title,
          place: '',
          note: '',
          photos: [old, fresh],
        );
        await undo();
      });
      expect((shot(old).existsSync(), shot(fresh).existsSync()), (true, false));
    });

    testWidgets('gelöscht und App weggewischt: der nächste Start räumt trotz Reserve auf', (tester) async {
      final path = await photo(tester, 'a');
      final gone = await finding(tester, [path]);
      File('${home.path}/schritt-vor-v14.db').createSync();
      final later = DateTime.now().add(const Duration(minutes: 1));
      await tester.runAsync(() async {
        await PhotoFiles(home).sweep(await db.photoRows(), later);
        expect(shot(path).existsSync(), isTrue);
        await db.dropFinding(gone.id);
        await PhotoFiles(home).sweep(await db.photoRows(), later);
      });
      expect(shot(path).existsSync(), isFalse);
    });

    testWidgets('fehlt ein Foto, sagt die Seite es, der Eintrag bleibt', (tester) async {
      await finding(tester, ['photos/health/weg.jpg']);
      await open(tester);
      await tap(tester, find.text('EKG'));
      expect(find.text('Das Foto ist nicht mehr da.'), findsOneWidget);
      expect(find.text('Praxis am Markt'), findsOneWidget);
      expect(await tester.runAsync(db.liveFindings), hasLength(1));
    });

    testWidgets('gelöscht: mit Rückgängig ist das Foto noch da, ohne geht es mit', (tester) async {
      final path = await photo(tester, 'a');
      await finding(tester, [path]);
      for (final back in [true, false]) {
        await open(tester);
        await tap(tester, find.text('EKG'));
        await tap(tester, find.text('Ändern'));
        await tap(tester, find.text('Befund löschen'));
        expect(find.text('Diesen Befund gibt es nicht mehr.'), findsOneWidget);
        expect(shot(path).existsSync(), isTrue);
        if (back) {
          await tap(tester, find.text('Rückgängig'));
          expect(find.text('Praxis am Markt'), findsOneWidget);
        } else {
          await tester.pump(const Duration(seconds: 10));
          await tester.pumpAndSettle();
          await settle(tester);
        }
        expect(shot(path).existsSync(), back);
      }
    });
  });

  group('In der Praxis zeigen', () {
    Future<void> fill(WidgetTester tester) async {
      await lab(tester, '2026-07-14', 'Vitamin D', '42', unit: 'ng/ml', high: '100');
      await lab(tester, '2026-01-10', 'Vitamin D', '30', unit: 'ng/ml', high: '100');
      await tester.runAsync(() async {
        await db.saveShot(name: 'Grippe', day: '2026-10-14');
        await db.saveFinding(day: '2026-07-14', title: 'EKG', place: 'Praxis am Markt', note: '', photos: const []);
      });
    }

    testWidgets('verdeckt alles andere bis zum Schließen, ohne Knöpfe außer „Schließen“', (tester) async {
      await fill(tester);
      await open(tester);
      await tap(tester, find.text('In der Praxis zeigen'));
      expect(find.byType(HealthScreen), findsNothing);
      expect(find.byType(PracticeScreen), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is ButtonStyleButton || w is IconButton || w is InkWell),
        findsNWidgets(2),
      );
      for (final text in ['Vitamin D', '42\u00a0ng/ml', '30\u00a0ng/ml', 'EKG', 'Grippe']) {
        expect(find.text(text), findsOneWidget, reason: text);
      }
      for (final text in ['Zahnarzt', healthSaved, 'Ändern', labFoot]) {
        expect(find.text(text), findsNothing, reason: text);
      }
      await takePicture(tester, 'praxis');
      await tap(tester, find.text('Schließen'));
      expect(find.byType(HealthScreen), findsOneWidget);
      expect(find.byType(PracticeScreen), findsNothing);
    });

    testWidgets('ein „Rückgängig“ steht nicht mit drauf, Zurück schließt nicht', (tester) async {
      await fill(tester);
      await open(tester);
      await tap(tester, find.text('Grippe'));
      await tap(tester, find.text('Impfung löschen'));
      expect(find.text('Rückgängig'), findsOneWidget);
      await tap(tester, find.text('In der Praxis zeigen'));
      expect(find.text('Rückgängig'), findsNothing);
      for (var i = 0; i < 2; i++) {
        await tester.binding.handlePopRoute();
        await settle(tester);
        await tester.pumpAndSettle();
        expect(find.byType(PracticeScreen), findsOneWidget);
        expect(find.text(practiceStays), findsOneWidget);
      }
      await tap(tester, find.text('Schließen'));
      expect(find.byType(HealthScreen), findsOneWidget);
      expect(find.text(practiceStays), findsNothing);
    });

    testWidgets('die Notiz zum Befund steht nicht mit drauf', (tester) async {
      await tester.runAsync(
        () => db.saveFinding(day: '2026-07-14', title: 'EKG', place: '', note: 'Nur für mich', photos: const []),
      );
      await open(tester);
      await tap(tester, find.text('In der Praxis zeigen'));
      expect(find.text('EKG'), findsOneWidget);
      expect(find.text('Nur für mich'), findsNothing);
    });

    testWidgets('ein Finger schiebt das vergrößerte Foto, sonst die Seite', (tester) async {
      File('${home.path}/photos/health/a.jpg').createSync(recursive: true);
      File('../crates/vision/tests/img/exif_6.jpg').copySync('${home.path}/photos/health/a.jpg');
      await tester.runAsync(
        () => db.saveFinding(day: '2026-07-14', title: 'EKG', place: '', note: '', photos: ['photos/health/a.jpg']),
      );
      // darunter genug, damit die Seite scrollt
      await tester.runAsync(() async {
        for (final name in ['Polio', 'Masern', 'Corona', 'FSME', 'Grippe']) {
          await db.saveShot(name: name, day: '2026-10-14');
        }
      });
      await open(tester, size: const Size(360, 480));
      // in der Testzeit würde das Bild nie fertig geladen
      await tester.runAsync(
        () => precacheImage(
          FileImage(File('${home.path}/photos/health/a.jpg')),
          tester.element(find.byType(HealthScreen)),
        ),
      );
      await tap(tester, find.text('In der Praxis zeigen'));
      final paper = find.byType(InteractiveViewer);
      expect(tester.getSize(paper).height, greaterThan(200));
      double page() => tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      double zoom() => tester.widget<InteractiveViewer>(paper).transformationController!.value.getMaxScaleOnAxis();
      double shifted() => tester.widget<InteractiveViewer>(paper).transformationController!.value.getTranslation().y;

      Future<void> swipe(Offset by) async {
        final finger = await tester.startGesture(tester.getCenter(paper));
        await tester.pump(const Duration(milliseconds: 16));
        for (var i = 0; i < 8; i++) {
          await finger.moveBy(by / 8);
          await tester.pump(const Duration(milliseconds: 16));
        }
        await finger.up();
        await tester.pumpAndSettle();
      }

      await swipe(const Offset(0, -80));
      expect(page(), greaterThan(0));
      final before = page();

      // zwei Finger übereinander, so vergrößert man ein Blatt
      final mid = tester.getCenter(paper);
      final upper = await tester.startGesture(mid - const Offset(0, 20), pointer: 11);
      final lower = await tester.startGesture(mid + const Offset(0, 20), pointer: 12);
      await tester.pump(const Duration(milliseconds: 16));
      for (var i = 0; i < 6; i++) {
        await upper.moveBy(const Offset(0, -10));
        await lower.moveBy(const Offset(0, 10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await upper.up();
      await lower.up();
      await tester.pumpAndSettle();
      expect(zoom(), greaterThan(1.5));
      expect(page(), before);

      final at = shifted();
      await swipe(const Offset(0, -60));
      expect(shifted(), lessThan(at));
      expect(page(), before);
    });

    testWidgets('von einem Wert aus steht nur dieser da', (tester) async {
      await fill(tester);
      await lab(tester, '2026-07-14', 'Eisen', '80');
      await open(tester);
      await tap(tester, find.text('Vitamin D'));
      await tap(tester, find.text('In der Praxis zeigen'));
      expect(find.text('42\u00a0ng/ml'), findsOneWidget);
      for (final text in ['Eisen', 'EKG', 'Grippe']) {
        expect(find.text(text), findsNothing, reason: text);
      }
    });
  });

  testWidgets('die ganze Akte ist vor Bildschirmfotos geschützt, bis man sie verlässt', (tester) async {
    final asked = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(screenChannel, (call) async {
      if (call.method == 'secure') asked.add(call.arguments);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(screenChannel, null));
    await lab(tester, '2026-07-14', 'Eisen', '80');
    await tester.runAsync(() => db.saveFinding(day: '2026-07-14', title: 'EKG', place: '', note: '', photos: const []));
    await open(tester);
    for (final (way, back) in [
      (find.text('In der Praxis zeigen'), find.text('Schließen')),
      (find.text('Eisen'), find.byType(BackButton)),
      (pill('Impfung'), find.byType(BackButton)),
      (find.text('EKG'), find.byType(BackButton)),
    ]) {
      await tap(tester, way);
      await tap(tester, back);
      await tester.pumpAndSettle();
    }
    expect(asked, [true]);
    await tester.pumpWidget(const SizedBox());
    expect(asked, [true, false]);
  });

  for (final (name, look, scale) in [
    ('hell', Brightness.light, 1.0),
    ('dunkel', Brightness.dark, 1.0),
    ('gross', Brightness.light, 2.0),
  ]) {
    testWidgets('alle Seiten passen auf 360 dp, $name', (tester) async {
      await lab(tester, '2026-07-14', 'Vitamin D', '42', unit: 'ng/ml', high: '100');
      await lab(tester, '2026-01-10', 'Vitamin D', '75', unit: 'nmol/l');
      await lab(tester, '2026-07-14', 'Medikamentenspiegel', '0,8', unit: 'µmol/l', high: '1,2');
      await tester.runAsync(() async {
        await db.saveShot(
          name: 'Tetanus und Diphtherie',
          day: '2026-10-14',
          booster: (title: 'Tetanus und Diphtherie', preset: 'tetanus', day: '2036-10-14'),
        );
        await db.saveFinding(
          day: '2026-07-14',
          title: 'Krankenhaus',
          place: 'Klinikum am Rand der Stadt',
          note: 'Kontrolle in einem Jahr',
          photos: const ['photos/health/weg.jpg'],
        );
      });
      final size = Size(360, scale > 1 ? 5200 : 2600);
      Future<void> start() => open(tester, look: look, scale: scale, size: size);
      await start();
      await takePicture(tester, 'uebersicht_$name');
      await tap(tester, find.text('In der Praxis zeigen'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await takePicture(tester, 'praxis_$name');
      for (final (word, picture) in [('Blutwerte', 'werte'), ('Impfung', 'impfung'), ('Befund', 'befund')]) {
        await start();
        await tap(tester, pill(word));
        if (word == 'Blutwerte') await type(tester, 'Wert', '1.200');
        await takePicture(tester, '${picture}_neu_$name');
      }
      await start();
      await tap(tester, find.text('Tetanus und Diphtherie').last);
      await tap(tester, find.text('Impfung löschen'));
      await takePicture(tester, 'geloescht_$name');
      for (final (row, picture) in [('Vitamin D', 'wert'), ('Krankenhaus', 'befund')]) {
        await start();
        await tap(tester, find.text(row));
        await takePicture(tester, '${picture}_$name');
      }
    });
  }
}
