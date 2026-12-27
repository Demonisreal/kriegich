import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter/services.dart' show PlatformException, TextInputAction, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/history/appointments_screen.dart';
import 'package:schritt/features/history/labels.dart';
import 'package:schritt/features/history/pdf_export.dart';
import 'package:schritt/features/history/pdf_parts.dart' show PdfData, PdfTemplate;
import 'package:schritt/features/history/pdf_view.dart';
import 'package:schritt/features/history/prep_screen.dart';
import 'package:schritt/features/meds/med_list.dart';
import 'package:schritt/features/meds/side_effect_sheet.dart';
import 'package:schritt/features/today/today.dart';
import 'package:schritt/src/rust/api/therapy.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadFonts(always: true);
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });

  setUp(() async {
    // der Cache hält die Liste aus dem vorigen Test
    rootBundle.clear();
    db = AppDb(NativeDatabase.memory());
    today = await db.today();
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) => settled(tester, db);

  Widget app(Widget home) => MaterialApp(
    theme: buildTheme(Brightness.light),
    locale: const Locale('de'),
    supportedLocales: const [Locale('de')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: home,
  );

  Future<void> show(WidgetTester tester, String id) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2.7;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(PrepScreen(db: db, id: id)));
    // Rust rechnet im Thread-Pool, bis dahin ist der Bildschirm leer
    for (var i = 0; i < 50 && find.text('PDF teilen').evaluate().isEmpty; i++) {
      await settle(tester);
    }
  }

  Future<Appointment> appt(int daysAhead) async => (await db.liveAppointments()).singleWhere(
    (a) => a.title == 'Dr. Berg' && appDayOf(a.at, 240) == daysBefore(today, -daysAhead),
  );

  test('App-Tag eines Termins: 01:00 bei Grenze 04:00 gehört zum Vortag', () {
    expect(appDayOf(DateTime(2026, 12, 9, 1), 240), '2026-12-08');
    expect(appDayOf(DateTime(2026, 12, 9, 4), 240), '2026-12-09');
    expect(appDayOf(DateTime(2026, 12, 9, 23, 59), 0), '2026-12-09');
  });

  test('App-Tag bei der Zeitumstellung folgt der Wanduhr', () {
    expect(appDayOf(DateTime(2027, 3, 28, 3, 59), 240), '2027-03-27');
    expect(appDayOf(DateTime(2027, 3, 28, 4, 30), 240), '2027-03-28');
    expect(appDayOf(DateTime(2027, 10, 31, 3, 30), 240), '2027-10-30');
    expect(appDayOf(DateTime(2027, 10, 31, 4), 240), '2027-10-31');
  });

  testWidgets('offene Notizen oben, heute abgehakte ausgegraut am Ende, gestern abgehakte weg', (tester) async {
    final id = (await tester.runAsync(() async {
      final prefs = await db.prefs();
      final at = dayStart(today, prefs.dayStartMin);
      Future<void> checked(String body, DateTime doneAt) => db
          .into(db.appointmentNotes)
          .insert(
            AppointmentNotesCompanion.insert(
              id: newId(),
              body: body,
              doneAt: Value(doneAt),
              createdAt: doneAt,
              updatedAt: doneAt,
            ),
          );
      await checked('Heute besprochen', at.add(const Duration(minutes: 1)));
      await checked('Gestern besprochen', at.subtract(const Duration(minutes: 1)));
      await db.addNote('Rezept');
      await db.addNote('Schlaf');
      return db.saveAppointment(
        kind: ApptKind.psychiatry,
        title: 'Dr. Berg',
        at: DateTime.now().add(const Duration(days: 2)),
      );
    }))!;
    await show(tester, id);

    expect(find.text('Gestern besprochen'), findsNothing);
    final rows = [
      for (final t in ['Rezept', 'Schlaf', 'Heute besprochen']) tester.getTopLeft(find.text(t)).dy,
    ];
    expect(rows, orderedEquals([...rows]..sort()));
    final done = tester.widget<Text>(find.text('Heute besprochen'));
    expect(done.style!.decoration, TextDecoration.lineThrough);
    expect(find.bySemanticsLabel('Rezept als besprochen abhaken'), findsOneWidget);
    expect(find.byTooltip('Rezept löschen'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Blutbild');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect((await tester.runAsync(db.openNotes))!.map((n) => n.body), ['Rezept', 'Schlaf', 'Blutbild']);

    await tester.tap(find.bySemanticsLabel('Rezept als besprochen abhaken'));
    await settle(tester);
    expect(find.bySemanticsLabel('Rezept, besprochen. Zurücknehmen'), findsOneWidget);
  });

  testWidgets('Notiz per Knopf, und Text ohne Enter geht beim Zurück nicht verloren', (tester) async {
    final id = (await tester.runAsync(
      () => db.saveAppointment(
        kind: ApptKind.psychiatry,
        title: 'Dr. Berg',
        at: DateTime.now().add(const Duration(days: 2)),
      ),
    ))!;
    tester.view.physicalSize = const Size(1080, 3000);
    tester.view.devicePixelRatio = 2.7;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(onPressed: () => openPrep(context, db, id), child: const Text('auf')),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await settle(tester);

    final button = find.widgetWithText(OutlinedButton, 'Notieren');
    expect(tester.widget<OutlinedButton>(button).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'Rezept');
    await tester.pump();
    await tester.tap(button);
    await settle(tester);
    expect(find.text('Rezept'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Blutbild ');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(PrepScreen), findsNothing);
    expect((await tester.runAsync(db.openNotes))!.map((n) => n.body), ['Rezept', 'Blutbild']);
  });

  for (final (width, scale) in [(400.0, 1.0), (320.0, 2.0)]) {
    testWidgets('jeder Knopf hat Symbol und Wort: ${width.round()} dp, Schrift $scale', (tester) async {
      final id = (await tester.runAsync(
        () => db.saveAppointment(
          title: 'Sozialpsychiatrischer Dienst, Vorbereitungsgespräch mit Frau Kranz',
          at: DateTime.now().add(const Duration(days: 2)),
          kind: ApptKind.other,
        ),
      ))!;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      tester.view
        ..physicalSize = Size(width, 2400)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: app(PrepScreen(db: db, id: id)),
        ),
      );
      for (var i = 0; i < 50 && find.text('PDF teilen').evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(tester.takeException(), isNull);
      for (final (word, icon) in [
        ('Notieren', Icons.edit_note_rounded),
        ('PDF teilen', Icons.share_rounded),
        ('Bearbeiten', Icons.edit_rounded),
      ]) {
        final button = find.ancestor(
          of: find.text(word),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expect(
          find.descendant(of: button, matching: find.byIcon(icon)),
          findsOneWidget,
          reason: word,
        );
        expect(tester.getRect(button).right, lessThanOrEqualTo(width), reason: word);
      }
      await takePicture(tester, 'termin-$scale');
      await tester.tap(find.text('Bearbeiten'));
      await settle(tester);
      expect(find.text('Termin ändern'), findsOneWidget);
    });
  }

  testWidgets('„Seit dem letzten Termin“ ab dem vorigen Termin, ohne ihn „Letzter Monat“', (tester) async {
    await tester.runAsync(() => fillSample(db, today: today));
    final coming = (await tester.runAsync(() => appt(3)))!;
    await show(tester, coming.id);
    expect(find.widgetWithText(Heading, sinceHeading), findsOneWidget);
    // der vorige Termin liegt 12 Tage zurück, die Übelkeit vor 30 Tagen gehört nicht mehr dazu
    expect(find.textContaining('Kopfschmerzen, mittel'), findsOneWidget);
    expect(find.textContaining('Müdigkeit, leicht'), findsOneWidget);
    expect(find.textContaining('Übelkeit'), findsNothing);
    expect(find.textContaining(RegExp(r'^Metoprolol 100 mg: \d+ von \d+ Einnahmen abgehakt$')), findsOneWidget);
    // die Pause endete vor 11 Tagen, reicht also noch in den Zeitraum
    final pause = 'Pause ${dayAndMonth(daysBefore(today, 30))} bis ${dayAndMonth(daysBefore(today, 11))}';
    expect(find.textContaining(RegExp('^Captopril 25 mg, $pause: \\d+ von 10 Einnahmen abgehakt\$')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    final first = (await tester.runAsync(db.liveAppointments))!.first;
    await show(tester, first.id);
    expect(find.widgetWithText(Heading, monthHeading), findsOneWidget);
    expect(find.widgetWithText(Heading, sinceHeading), findsNothing);
    expect(find.textContaining('Übelkeit, leicht'), findsOneWidget);
    expect(find.textContaining('Captopril 25 mg, $pause: '), findsOneWidget);
  });

  Future<String> add(String title, int back) => db.saveAppointment(
    title: title,
    at: DateTime.now().subtract(Duration(days: back)),
    kind: apptKind(title: title),
  );

  test('letzter Termin: gleiche Art zuerst, sonst eine beliebige, nie ein kommender', () async {
    await add('Zahnarzt', 50);
    await add('Psychiater', 30);
    await add('Therapie', 7);
    await add('Therapie', -1);
    final second = await add('Therapie', -8);
    final psych = await add('Psychiater', -9);
    final other = await add('Physiotherapie', -10);
    expect(await lastApptDay(db), daysBefore(today, 7));
    expect(await lastApptDay(db, kind: ApptKind.psychiatry), daysBefore(today, 30));
    expect(await lastApptDay(db, before: psych, kind: ApptKind.psychiatry), daysBefore(today, 30));
    expect(await lastApptDay(db, before: second, kind: ApptKind.therapy), daysBefore(today, 7));
    expect(await lastApptDay(db, before: other, kind: ApptKind.other), daysBefore(today, 50));
    final first = (await db.liveAppointments())[1];
    expect(await lastApptDay(db, before: first.id, kind: first.kind), daysBefore(today, 50));
  });

  testWidgets('Vorbereitung: ein Termin von heute zählt als letzter, ein Dosiswechsel ohne Wiederaufnahme steht da', (
    tester,
  ) async {
    late String coming;
    await tester.runAsync(() async {
      await fillSample(db, today: today);
      // dienstags steht in den Testdaten eine Stunde, bis Donnerstag läge sie sonst nach dem Dosiswechsel
      for (final a in await db.liveAppointments()) {
        final day = appDayOf(a.at, 240);
        if (day.compareTo(daysBefore(today, 2)) >= 0 && day.compareTo(today) <= 0) await db.deleteAppointment(a.id);
      }
      final med = (await db.liveMeds()).singleWhere((m) => m.name == 'Metoprolol');
      await db.saveMed(MedsCompanion(id: Value(med.id), dose: const Value('150 mg')), [
        8 * 60,
        20 * 60,
      ], doseFrom: daysBefore(today, 2));
      coming = await add('Neurologe', -20);
    });
    // die letzten Termine aus den Testdaten liegen vor der Änderung
    await show(tester, coming);
    expect(
      find.textContaining('Metoprolol 150 mg (100 mg bis ${dayAndMonth(daysBefore(today, 3))}): '),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox());
    // die Datenbank speichert ganze Sekunden
    await tester.runAsync(
      () => db.saveAppointment(
        title: 'Neurologe',
        at: DateTime.now().subtract(const Duration(seconds: 2)),
        kind: ApptKind.other,
      ),
    );
    expect(
      await tester.runAsync(() => lastApptDay(db, before: coming, kind: ApptKind.other, until: DateTime.now())),
      today,
    );
    expect(await tester.runAsync(() => lastApptDay(db, before: coming, kind: ApptKind.other)), isNot(today));
    await show(tester, coming);
    expect(find.widgetWithText(Heading, sinceHeading), findsNothing);
  });

  bool picked(WidgetTester tester, String chip) =>
      tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, chip)).selected;

  String span(int back) => '${dayAndMonth(daysBefore(today, back))} bis ${dayAndMonth(daysBefore(today, 1))}';

  testWidgets('PDF aus dem Psychiater-Termin: Vorlage und Zeitraum vorgewählt, Diagnosen aus', (tester) async {
    final id = (await tester.runAsync(() async {
      await db.setGoal(1, daysBefore(today, 60));
      await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
      await db.saveDiagnose(
        const DiagnosesCompanion(key: Value('depression'), label: Value('Depression'), suspected: Value(false)),
      );
      await add('Psychiater Dr. Berg', 30);
      await add('Therapie', 14);
      await add('Therapie', 7);
      return add('Psychiater Dr. Berg', -2);
    }))!;
    await show(tester, id);
    await tester.tap(find.text('PDF teilen'));
    await settle(tester);

    expect(picked(tester, 'Für den Psychiater'), isTrue);
    expect(picked(tester, 'Für die Psychotherapie'), isFalse);
    expect(picked(tester, 'seit dem letzten Termin'), isTrue);
    expect(find.text(span(30)), findsOneWidget);
    final diagnoses = find.widgetWithText(SwitchListTile, 'Diagnosen aufnehmen');
    expect(tester.widget<SwitchListTile>(diagnoses).value, isFalse);
    await tester.tap(diagnoses);
    await tester.pump();
    expect(tester.widget<SwitchListTile>(diagnoses).value, isTrue);

    expect(find.text(pdfTherapyHint), findsNothing);
    await tester.tap(find.text('Für die Psychotherapie'));
    await tester.pump();
    expect(find.text(pdfTherapyHint), findsOneWidget);
    await tester.tap(find.text('Verlauf'));
    await tester.pump();
    expect(diagnoses, findsNothing);
  });

  testWidgets('„Diagnosen aufnehmen“ kommt beim Laden an, aus wie an', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, daysBefore(today, 60));
      await db.saveDiagnose(
        const DiagnosesCompanion(key: Value('depression'), label: Value('Depression'), suspected: Value(false)),
      );
    });
    final asked = <(PdfTemplate, String, String, String, bool)>[];
    Future<PdfData> load(
      AppDb _,
      PdfTemplate template,
      String from,
      String to, {
      required String today,
      required bool diagnoses,
      required bool pulse,
    }) async {
      asked.add((template, from, to, today, diagnoses));
      throw StateError('ohne path_provider lässt sich hier nichts teilen');
    }

    await tester.pumpWidget(
      app(
        Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPdfSheet(context, db, template: PdfTemplate.psychiatry, load: load),
              child: const Text('auf'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await settle(tester);
    await tester.tap(find.text('Teilen'));
    await settle(tester);
    await tester.tap(find.widgetWithText(SwitchListTile, 'Diagnosen aufnehmen'));
    await tester.pump();
    await tester.tap(find.text('Teilen'));
    await settle(tester);
    final (from, to) = (daysBefore(today, 30), daysBefore(today, 1));
    expect(asked, [(PdfTemplate.psychiatry, from, to, today, false), (PdfTemplate.psychiatry, from, to, today, true)]);
  });

  testWidgets('PDF ohne Termin: der Zeitraum folgt der Vorlage', (tester) async {
    await tester.runAsync(() async {
      await db.setGoal(1, daysBefore(today, 60));
      await db.savePrefs(const SettingsCompanion(apptsOn: Value(true)));
      await add('Psychiater Dr. Berg', 30);
      await add('Therapie', 7);
    });
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showPdfSheet(context, db, template: PdfTemplate.history),
            child: const Text('auf'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    await settle(tester);
    expect(find.text(span(7)), findsOneWidget);
    await tester.tap(find.text('Für den Psychiater'));
    await tester.pump();
    expect(find.text(span(30)), findsOneWidget);
    // ohne eingetragene Diagnose gibt es nichts aufzunehmen
    expect(find.text('Diagnosen aufnehmen'), findsNothing);
    await tester.tap(find.text('letzte 2 Wochen'));
    await tester.pump();
    await tester.tap(find.text('Verlauf'));
    await tester.pump();
    expect(find.text(span(14)), findsOneWidget);
  });

  testWidgets('Termin-Formular: die Art folgt dem Titel, bis Mika sie wählt', (tester) async {
    Future<void> open(Appointment? appt) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAppointmentSheet(context, db, appt: appt),
                child: const Text('auf'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('auf'));
      await settle(tester);
    }

    Future<void> title(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.pump();
    }

    Future<Appointment> save() async {
      await tester.ensureVisible(find.text('Speichern'));
      await tester.tap(find.text('Speichern'));
      await settle(tester);
      return (await tester.runAsync(db.liveAppointments))!.single;
    }

    await open(null);
    expect(picked(tester, 'Sonstiges'), isTrue);
    await title('Dr. Meier Psychiatrie');
    expect(picked(tester, 'Psychiater'), isTrue);
    await title('Dr. Meier');
    expect(picked(tester, 'Sonstiges'), isTrue);
    await tester.tap(find.text('Psychotherapie'));
    await tester.pump();
    await title('Dr. Meier Psychiatrie');
    expect(picked(tester, 'Psychotherapie'), isTrue);
    final saved = await save();
    expect(saved.kind, ApptKind.therapy);

    // die gespeicherte Art bleibt, auch wenn der Titel etwas anderes sagt
    await open(saved);
    await title('Psychiater');
    expect(picked(tester, 'Psychotherapie'), isTrue);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Sonstiges'));
    await tester.pump();
    expect((await save()).kind, ApptKind.other);
  });

  testWidgets('ohne Medikamente kein Abschnitt dazu', (tester) async {
    await tester.runAsync(() async {
      await fillSample(db, today: today);
      await db.setMedsOn(false, today);
    });
    final coming = (await tester.runAsync(() => appt(3)))!;
    await show(tester, coming.id);
    expect(find.widgetWithText(Heading, notesHeading), findsOneWidget);
    expect(find.widgetWithText(Heading, sinceHeading), findsNothing);
    expect(find.textContaining('Kopfschmerzen'), findsNothing);
  });

  testWidgets('Nebenwirkung: ein aktives Medikament ist vorausgewählt', (tester) async {
    final med = (await tester.runAsync(
      () => db.saveMed(
        MedsCompanion(name: const Value('Metoprolol'), perIntake: const Value(1), startDay: Value(today)),
        [8 * 60],
      ),
    ))!;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(onPressed: () => showSideEffectSheet(context, db), child: const Text('auf')),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    for (var i = 0; i < 40 && find.text('Was merkst du?').evaluate().isEmpty; i++) {
      await settle(tester);
    }

    expect(find.text('Metoprolol'), findsOneWidget);
    final known = (await tester.runAsync(loadKnownMeds))!;
    expect(find.byType(ChoiceChip), findsNWidgets(effectsOf(known, 'Metoprolol').length));
    final save = find.widgetWithText(FilledButton, 'Speichern');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'Ohrensausen');
    await tester.pump();
    await tester.ensureVisible(find.text('mittel'));
    await tester.tap(find.text('mittel'));
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.tap(save);
    await settle(tester);

    final saved = (await tester.runAsync(() => db.sideEffectsOf(med)))!.single;
    expect((saved.what, saved.strength, saved.day), ('Ohrensausen', 2, today));
  });

  testWidgets('Nebenwirkung: mehrere mit eigener Stärke, ein Wechsel nimmt nur fremde Vorschläge weg', (tester) async {
    tester.view.physicalSize = const Size(1110, 5000);
    addTearDown(tester.view.reset);
    Future<String> med(String name) =>
        db.saveMed(MedsCompanion(name: Value(name), perIntake: const Value(1), startDay: Value(today)), [8 * 60]);
    final meto = (await tester.runAsync(() => med('Concor 20 mg')))!;
    final other = (await tester.runAsync(() => med('Hausmittel')))!;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(onPressed: () => showSideEffectSheet(context, db), child: const Text('auf')),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    for (var i = 0; i < 40 && find.text('Was merkst du?').evaluate().isEmpty; i++) {
      await settle(tester);
    }
    bool picked(String what) => tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, what)).selected;
    Finder spoken(String label) => find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label);
    Finder chip(String label) => find.ancestor(of: spoken(label), matching: find.byType(ChoiceChip));

    expect(find.text('Übelkeit'), findsNothing);
    await tester.tap(find.text('Concor 20 mg'));
    await tester.pump();
    await tester.tap(find.text('Übelkeit'));
    await tester.pump();
    expect(picked('Übelkeit'), isTrue);
    await tester.tap(spoken('Übelkeit: leicht'));
    await tester.enterText(find.byType(TextField), 'Ohren');
    await tester.pump();
    final save = find.widgetWithText(FilledButton, 'Speichern');
    // beim Weiterschreiben und als Chip behält es seine Stärke
    await tester.tap(spoken('Ohren: stark'));
    await tester.enterText(find.byType(TextField), 'Ohrensausen');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect((picked('Übelkeit'), picked('Ohrensausen')), (true, true));
    expect(tester.widget<ChoiceChip>(chip('Ohrensausen: stark')).selected, isTrue);

    await tester.tap(find.text('Hausmittel'));
    await tester.pump();
    expect(find.text('Übelkeit'), findsNothing);
    expect(picked('Ohrensausen'), isTrue);

    await tester.tap(find.text('Concor 20 mg'));
    await tester.pump();
    expect(picked('Übelkeit'), isFalse);
    await tester.tap(find.text('Übelkeit'));
    await tester.pump();
    await tester.ensureVisible(save);
    await tester.tap(save);
    for (var i = 0; i < 40 && save.evaluate().isNotEmpty; i++) {
      await settle(tester);
    }
    final saved = (await tester.runAsync(() => db.sideEffectsOf(meto)))!;
    expect({for (final e in saved) e.what: e.strength}, {'Ohrensausen': 3, 'Übelkeit': 1});
    expect(await tester.runAsync(() => db.sideEffectsOf(other)), isEmpty);
  });

  group('Nebenwirkung: Stärke', () {
    Finder spoken(String label) => find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label);
    bool on(WidgetTester tester, String label) =>
        tester.widget<ChoiceChip>(find.ancestor(of: spoken(label), matching: find.byType(ChoiceChip))).selected;
    // jede Beschwerde hat ihre Stärke
    bool ready(WidgetTester tester) {
      final names = find.byWidgetPredicate(
        (w) => w is Text && (w.semanticsLabel ?? '').contains(RegExp(r': (leicht|mittel|stark)$')),
      );
      final chips = tester.widgetList<ChoiceChip>(find.ancestor(of: names, matching: find.byType(ChoiceChip)));
      return chips.isNotEmpty && chips.where((c) => c.selected).length * 3 == chips.length;
    }

    Future<void> type(WidgetTester tester, String word, {bool done = false}) async {
      await tester.enterText(find.byType(TextField), word);
      await tester.pump();
      if (done) await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
    }

    Future<void> open(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1110, 5000);
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        for (final (name, slots) in [
          ('Concor', [8 * 60]),
          ('Hausmittel', [8 * 60]),
          ('Hausmittel', [14 * 60, 20 * 60]),
        ]) {
          await db.saveMed(MedsCompanion(name: Value(name), perIntake: const Value(1), startDay: Value(today)), slots);
        }
      });
      await tester.pumpWidget(
        app(
          Builder(
            builder: (context) =>
                TextButton(onPressed: () => showSideEffectSheet(context, db), child: const Text('auf')),
          ),
        ),
      );
      await tester.tap(find.text('auf'));
      for (var i = 0; i < 40 && find.text('Was merkst du?').evaluate().isEmpty; i++) {
        await settle(tester);
      }
    }

    testWidgets('gelöschter Text nimmt seine Stärke mit', (tester) async {
      await open(tester);
      await tester.tap(find.text('Concor'));
      await type(tester, 'Kopf');
      await tester.tap(spoken('Kopf: stark'));
      // Rücktaste und Tastatur ändern je einen Buchstaben
      for (final word in ['Kop', 'Ko', 'K', 'Kr', 'Kribbeln']) {
        await type(tester, word);
      }
      expect(on(tester, 'Kribbeln: stark'), isFalse);
      expect(ready(tester), isFalse);
      // auch nach „Fertig“ kommt nichts vom Chip zurück
      await tester.tap(spoken('Kribbeln: mittel'));
      await type(tester, 'Kribbeln', done: true);
      await type(tester, 'Schwindel');
      expect((on(tester, 'Kribbeln: mittel'), on(tester, 'Schwindel: mittel')), (true, false));
    });

    testWidgets('klein getippt wird es der Vorschlag und blockiert nach dem Wechsel nichts', (tester) async {
      await open(tester);
      await tester.tap(find.text('Concor'));
      await type(tester, 'übelkeit');
      await tester.tap(spoken('übelkeit: leicht'));
      await type(tester, 'übelkeit', done: true);
      expect((on(tester, 'Übelkeit: leicht'), ready(tester)), (true, true));
      await type(tester, 'Kribbeln', done: true);
      await tester.tap(spoken('Kribbeln: mittel'));
      await tester.tap(find.text('Hausmittel, 08:00'));
      await tester.pump();
      expect(find.text('Hausmittel, 14:00, 20:00'), findsOneWidget);
      expect(spoken('Übelkeit: leicht'), findsNothing);
      expect(ready(tester), isTrue);
    });

    testWidgets('die am Chip gewählte bleibt, auch wenn dasselbe Wort getippt wird', (tester) async {
      await open(tester);
      await tester.tap(find.text('Concor'));
      await tester.pump();
      await tester.tap(find.text('Übelkeit'));
      await tester.pump();
      await tester.tap(spoken('Übelkeit: leicht'));
      await type(tester, 'Übelkei');
      await tester.tap(spoken('Übelkei: stark'));
      await type(tester, 'Übelkeit');
      expect((on(tester, 'Übelkeit: leicht'), on(tester, 'Übelkeit: stark')), (true, false));
    });
  });

  testWidgets('Nebenwirkung: gerade abgesetzte stehen dabei, gleiche Namen sind zu unterscheiden', (tester) async {
    tester.view.physicalSize = const Size(1110, 5000);
    addTearDown(tester.view.reset);
    Future<String> med(String name, String dose, {int? stopped, String? after}) => db.saveMed(
      MedsCompanion(
        name: Value(name),
        dose: Value(dose),
        perIntake: const Value(1),
        startDay: Value(daysBefore(today, 100)),
        restartOf: Value(after),
        deletedDay: Value(stopped == null ? null : daysBefore(today, stopped)),
        deletedAt: Value(stopped == null ? null : DateTime.now()),
      ),
      [8 * 60],
    );
    final gone = (await tester.runAsync(() async {
      await med('Mittel A', '50 mg');
      await med('Mittel A', '100 mg');
      await med('Mittel B', '', stopped: 43);
      // wieder aufgenommen, dann zählt nur der neue Eintrag
      await med('Mittel C', '', after: await med('Mittel C', '', stopped: 5));
      return med('Mittel D', '', stopped: 42);
    }))!;
    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(onPressed: () => showSideEffectSheet(context, db), child: const Text('auf')),
        ),
      ),
    );
    await tester.tap(find.text('auf'));
    for (var i = 0; i < 40 && find.text('Was merkst du?').evaluate().isEmpty; i++) {
      await settle(tester);
    }
    final stopped = 'Mittel D, abgesetzt am ${dayAndMonth(daysBefore(today, 42))}';
    final chips = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip));
    expect(chips.where((c) => c.selected), isEmpty);
    expect(chips, hasLength(4));
    for (final name in ['Mittel A 50 mg', 'Mittel A 100 mg', 'Mittel C', stopped]) {
      expect(find.text(name), findsOneWidget, reason: name);
    }
    await tester.tap(find.text(stopped));
    await tester.enterText(find.byType(TextField), 'Kribbeln');
    await tester.pump();
    await tester.tap(find.text('mittel'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
    await settle(tester);
    expect((await tester.runAsync(() => db.sideEffectsOf(gone)))!.single.what, 'Kribbeln');
  });

  group('PDF ansehen', () {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
    );
    tearDown(() => messenger.setMockMethodCallHandler(pdfChannel, null));

    Future<void> open(WidgetTester tester) async {
      await tester.runAsync(() => fillSample(db, today: today));
      await tester.pumpWidget(
        app(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPdfSheet(context, db, template: PdfTemplate.psychiatry),
                child: const Text('auf'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('auf'));
      await settle(tester);
      expect(find.text(pdfNotesHint), findsOneWidget);
      await tester.ensureVisible(find.text('Ansehen'));
      await tester.tap(find.text('Ansehen'));
      for (var i = 0; i < 80 && find.byType(PdfViewScreen).evaluate().isEmpty; i++) {
        await settle(tester);
      }
      await settle(tester);
    }

    testWidgets('zeigt das PDF, das geteilt würde, zurück bleibt die Auswahl stehen', (tester) async {
      final asked = <Map<Object?, Object?>>[];
      messenger.setMockMethodCallHandler(pdfChannel, (call) async {
        asked.add(call.arguments as Map<Object?, Object?>);
        return {'count': 2, 'png': png};
      });
      await open(tester);
      expect(find.bySemanticsLabel('Seite 1 von 2'), findsOneWidget);
      expect(latin1.decode(asked.first['pdf']! as Uint8List), startsWith('%PDF'));
      expect(asked.first['page'], 0);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(PdfViewScreen), findsNothing);
      expect(tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Ansehen')).onPressed, isNotNull);
    });

    testWidgets('lässt es sich nicht zeichnen, bleibt „Teilen“', (tester) async {
      messenger.setMockMethodCallHandler(pdfChannel, (call) async => throw PlatformException(code: 'unreadable'));
      await open(tester);
      expect(find.text(pdfUnseen), findsOneWidget);
      // ohne path_provider scheitert das Teilen im Test
      await tester.tap(find.widgetWithText(FilledButton, 'Teilen'));
      await settle(tester);
      expect(find.text(pdfFailed), findsOneWidget);
      expect(find.byType(PdfViewScreen), findsOneWidget);
    });
  });
}
