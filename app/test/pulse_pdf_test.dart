import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/calendar/calendar.dart' show dayStart;
import 'package:schritt/data/db.dart';
import 'package:schritt/debug/sample_data.dart';
import 'package:schritt/features/history/pdf_export.dart';
import 'package:schritt/features/history/pdf_parts.dart';
import 'package:schritt/features/pulse/labels.dart' show pdfBeatAsleep;
import 'package:schritt/features/today/today.dart' show daysBefore;
import 'package:schritt/src/rust/api/pulse.dart' show UsualBeat;
import 'package:schritt/src/rust/api/therapy.dart' show SleepTimes;
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

const _switch = 'Puls im Schlaf aufnehmen';

void main() {
  late AppDb db;
  late String today;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = AppDb(NativeDatabase.memory());
    today = await db.today();
    await fillSample(db, today: today);
    await db.delete(db.pulseHours).go();
  });
  tearDown(() => db.close());

  // vier Nächte von 00 bis 06 Uhr mit 55, 56, 57 und 58
  Future<void> beats() async {
    for (var back = 2; back <= 5; back++) {
      final d = daysBefore(today, back);
      final bed = dayStart(d, 0).millisecondsSinceEpoch;
      await db.saveSleepDiary(d, SleepTimes(bedAtMs: bed, upAtMs: bed + 6 * 3600000, minutes: 340));
      await db.batch(
        (b) => b.insertAllOnConflictUpdate(db.pulseHours, [
          for (var h = 0; h < 6; h++) PulseHour(hour: bed ~/ 3600000 + h, bpm: 53 + back),
        ]),
      );
    }
  }

  Future<PdfData> load(PdfTemplate template, {bool pulse = false}) => loadPdfData(
    db,
    template,
    daysBefore(today, 30),
    daysBefore(today, 1),
    today: today,
    diagnoses: false,
    pulse: pulse,
  );

  // das Paket pdf schreibt Uhrzeit und Zufalls-ID in jede Datei
  Future<String> file(PdfData shown) async => latin1
      .decode(await buildPdf(shown, made: DateTime(2026, 12, 9)))
      .replaceAll(RegExp(r'/CreationDate\([^)]*\)|/ID\[[^\]]*\]'), '');

  test('eine Zeile, nur beim Psychiater und nur mit Haken', () async {
    await beats();
    final beat = (await load(PdfTemplate.psychiatry, pulse: true)).beat!;
    expect(pdfBeatAsleep(beat), 'Puls im Schlaf meist etwa 57 (Uhr, aus 4 Nächten)');
    expect((await load(PdfTemplate.psychiatry)).beat, isNull);
    for (final other in [PdfTemplate.therapy, PdfTemplate.history]) {
      expect((await load(other, pulse: true)).beat, isNull);
    }
  });

  test('ohne Haken steht nichts vom Puls in der Datei', () async {
    await beats();
    final off = await file(await load(PdfTemplate.psychiatry));
    final on = await file(await load(PdfTemplate.psychiatry, pulse: true));
    await db.delete(db.pulseHours).go();
    await db.delete(db.oxygenNights).go();
    await db.delete(db.workouts).go();
    final never = await file(await load(PdfTemplate.psychiatry));
    expect((off == never, on == never), (true, false));
  });

  test('ausgeblendete Zahlen und ein abgeschalteter Bereich gelten auch fürs PDF', () async {
    await beats();
    for (final off in const [
      SettingsCompanion(pulseShown: Value(false)),
      SettingsCompanion(pulseShown: Value(true), pulseOn: Value(false)),
    ]) {
      await db.savePrefs(off);
      expect((await load(PdfTemplate.psychiatry, pulse: true)).beat, isNull);
    }
  });

  test('mit der Zeile bleibt es bei einer Seite', () async {
    await beats();
    final shown = await load(PdfTemplate.psychiatry, pulse: true);
    expect(RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(await buildPdf(shown))), hasLength(1));
    expect(shown.beat, isA<UsualBeat>());
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('der Haken ist bei jedem Teilen wieder aus', (tester) async {
    await tester.runAsync(beats);
    final asked = <bool>[];
    Future<PdfData> note(
      AppDb _,
      PdfTemplate _,
      String _,
      String _, {
      required String today,
      required bool diagnoses,
      required bool pulse,
    }) async {
      asked.add(pulse);
      throw StateError('hier wird nichts geteilt');
    }

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        supportedLocales: const [Locale('de')],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showPdfSheet(context, db, template: PdfTemplate.psychiatry, load: note),
              child: const Text('auf'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.pumpAndSettle();
      await tester.tap(f);
      await settle(tester);
    }

    final pulse = find.widgetWithText(SwitchListTile, _switch);
    for (var i = 0; i < 2; i++) {
      await tap(find.text('auf'));
      expect(tester.widget<SwitchListTile>(pulse).value, isFalse);
      await tap(find.text('Teilen'));
      await tap(pulse);
      await tap(find.text('Teilen'));
      await tap(find.text('Verlauf'));
      expect(pulse, findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester);
    }
    expect(asked, [false, true, false, true]);
  });

  testWidgets('ohne Werte gibt es den Haken nicht', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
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
    expect(find.text('PDF teilen'), findsOneWidget);
    expect(find.text(_switch), findsNothing);
  });
}
