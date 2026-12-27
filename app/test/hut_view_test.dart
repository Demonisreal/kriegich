import 'dart:async';

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/hut/hut.dart';
import 'package:schritt/features/hut/hut_colors.dart';
import 'package:schritt/features/hut/hut_picture.dart';
import 'package:schritt/features/hut/hut_space.dart';
import 'package:schritt/features/hut/hut_view.dart';
import 'package:schritt/features/scene/pen.dart';
import 'package:schritt/src/rust/api/hut.dart' show HutLight, HutSeason, HutStage;
import 'package:schritt/theme.dart';

import 'pictures.dart';

final _winter = HutStand(
  done: [
    (HutPart.lantern, DateTime(2027, 1, 6)),
    (HutPart.woodpile, DateTime(2027, 1, 14)),
    (HutPart.stove, DateTime(2027, 2, 2)),
  ],
  building: HutPart.bench,
  begun: const {HutPart.bench: HutStage.half, HutPart.shutters: HutStage.started},
  next: const [HutPart.shutters, HutPart.flowerBox],
);

final _full = HutStand(whole: true, done: [for (final p in HutPart.values) (p, DateTime(2027, 2, 1 + p.index))]);

Future<List<Drawn>> _raise(HutScene scene) async => hutSpace(scene);

const _fresh = HutStand(building: HutPart.lantern, next: [HutPart.bench, HutPart.woodpile, HutPart.stove]);

void main() {
  setUpAll(() => loadFonts(always: true));

  late List<HutPart> chosen;
  late List<String?> named;
  late bool broken;
  Completer<void>? held;
  setUp(() {
    chosen = [];
    named = [];
    broken = false;
    held = null;
  });

  Future<void> show(
    WidgetTester tester,
    HutStand? hut, {
    HutSeason season = HutSeason.winter,
    bool night = false,
    bool quiet = false,
    bool failed = false,
    VoidCallback? onRetry,
    double scale = 1,
    Brightness look = Brightness.light,
    Size size = const Size(412, 915),
    HutRaise? raise,
  }) async {
    tester.view
      ..physicalSize = size * 3
      ..devicePixelRatio = 3
      ..padding = const FakeViewPadding(top: 84, bottom: 72);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    final page = HutView(
      hut: hut,
      failed: failed,
      onRetry: onRetry ?? () {},
      light: HutLight(season: season, night: night),
      onSwitch: (_) {},
      quiet: quiet,
      onChoose: (part) async => broken ? throw StateError('voll') : chosen.add(part),
      onName: (name) async => held != null
          ? await held!.future
          : broken
          ? throw StateError('voll')
          : named.add(name),
      raise: raise ?? _raise,
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(debugShowCheckedModeBanner: false, theme: buildTheme(look), home: page),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text));
    await tester.pumpAndSettle();
    await tester.tap(find.text(text));
    await tester.pumpAndSettle();
  }

  testWidgets('am Anfang: vier Wände, die Laterne ist dran', (tester) async {
    await show(tester, _fresh, season: HutSeason.summer);
    expect(find.text('Vier Wände und ein Dach.'), findsOneWidget);
    expect(find.text('Die Laterne ist dran.'), findsOneWidget);
    expect(find.text('Schon da'), findsNothing);
    expect(find.text('Hütte benennen'), findsOneWidget);
    await takePicture(tester, 'huette-anfang');
  });

  testWidgets('mittendrin: Stand in Worten, nirgends eine Zahl von Handgriffen', (tester) async {
    await show(tester, _winter);
    expect(find.text('Der Ofen steht.'), findsOneWidget);
    expect(find.text('Die Bank ist etwa zur Hälfte fertig.'), findsOneWidget);
    expect(find.text('Februar 2027'), findsOneWidget);
    expect(find.text('Januar 2027'), findsNWidgets(2));
    expect(find.textContaining('%'), findsNothing);
    expect(find.textContaining('Handgriff'), findsNothing);
    // zuletzt Fertiges steht oben
    expect(tester.getTopLeft(find.text('Ofen')).dy, lessThan(tester.getTopLeft(find.text('Laterne')).dy));
    await takePicture(tester, 'huette-winter');
  });

  testWidgets('alle sechs fertig, weitere Handgriffe warten ohne Anzeige', (tester) async {
    await show(tester, _full, season: HutSeason.autumn);
    expect(find.text('Alles steht. Neues kommt mit einem Update.'), findsOneWidget);
    expect(find.text('Wird gerade gebaut'), findsNothing);
    expect(find.text('Lieber etwas anderes?'), findsNothing);
    expect(find.text('Such du aus'), findsNothing);
    expect(find.text('Der Blumenkasten hängt.'), findsOneWidget);
    await takePicture(tester, 'huette-fertig');
  });

  testWidgets('ruhiger Tag: das Licht im Satz brennt auch im Bild', (tester) async {
    HutScene scene() => tester.widget<HutPicture>(find.byType(HutPicture)).scene;
    await show(tester, _winter);
    expect(scene().lit, isFalse);
    await show(tester, _winter, quiet: true);
    expect(find.text('Heute ist es ruhig hier. Im Fenster brennt Licht.'), findsOneWidget);
    expect(scene().lit, isTrue);
    expect(scene().parts, _winter.parts);
    await takePicture(tester, 'huette-ruhig');
  });

  testWidgets('nachts im dunklen Aussehen', (tester) async {
    await show(tester, _winter, night: true, quiet: true, look: Brightness.dark);
    await takePicture(tester, 'huette-nacht-dunkel');
    await show(tester, _winter, look: Brightness.dark);
    await takePicture(tester, 'huette-tag-dunkel');
  });

  testWidgets('ein Vorschlag wird mit einem Tipp gebaut, der zweite trifft nichts', (tester) async {
    await show(tester, _winter);
    await tester.ensureVisible(find.text('Fensterläden'));
    await tester.tap(find.text('Fensterläden'));
    await tester.tap(find.text('Blumenkasten'));
    await tester.pumpAndSettle();
    expect(chosen, [HutPart.shutters]);
  });

  testWidgets('„Such du aus“ nimmt etwas, das noch offen und nicht dran ist', (tester) async {
    await show(tester, _winter);
    await tap(tester, 'Such du aus');
    expect(chosen.single, isIn([HutPart.shutters, HutPart.flowerBox]));
  });

  testWidgets('„Alle Teile“ sagt zu jedem den Stand, Fertiges lässt sich nicht wählen', (tester) async {
    await show(tester, _winter);
    await tap(tester, 'Alle Teile');
    expect(find.text('Ist gerade dran, etwa zur Hälfte fertig'), findsOneWidget);
    expect(find.text('Angefangen'), findsOneWidget);
    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text('Schon da')), findsNWidgets(3));
    await takePicture(tester, 'huette-alle-teile');
    await tester.tap(find.descendant(of: sheet, matching: find.text('Ofen')));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    await tester.tap(find.descendant(of: sheet, matching: find.text('Blumenkasten')));
    await tester.pumpAndSettle();
    expect(chosen, [HutPart.flowerBox]);
    expect(sheet, findsNothing);
  });

  testWidgets('Name: Vorschlag, eigener und wieder keiner', (tester) async {
    await show(tester, _winter);
    await tap(tester, 'Hütte benennen');
    await tester.tap(find.text('Lärchenhütte'));
    await tester.pumpAndSettle();
    await takePicture(tester, 'huette-name');
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(named, ['Lärchenhütte']);

    await show(tester, HutStand(done: _winter.done, building: HutPart.bench, name: 'Lärchenhütte'));
    expect(find.text('Lärchenhütte'), findsOneWidget);
    await tap(tester, 'Namen ändern');
    await tester.enterText(find.byType(TextField), '  ');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(named.last, isNull);
  });

  testWidgets('Schreibfehler: ein Satz, danach geht es noch einmal', (tester) async {
    broken = true;
    await show(tester, _winter);
    await tap(tester, 'Fensterläden');
    expect(find.text(notSaved), findsOneWidget);
    broken = false;
    await tester.tap(find.text('Fensterläden'));
    await tester.pumpAndSettle();
    expect(chosen, [HutPart.shutters]);

    broken = true;
    await tap(tester, 'Hütte benennen');
    await tester.enterText(find.byType(TextField), 'Alm');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    final said = find.descendant(of: find.byType(BottomSheet), matching: find.text(notSaved));
    expect(said, findsOneWidget);

    held = Completer();
    await tester.tap(find.text('Speichern'));
    await tester.pump();
    expect(said, findsNothing);
    held!.complete();
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('beim Laden nur Himmel, beim Fehler „Noch mal versuchen“', (tester) async {
    await show(tester, null);
    expect(find.byType(HutPicture), findsNothing);
    expect(find.text('Hütte'), findsOneWidget);
    var again = 0;
    await show(tester, null, failed: true, onRetry: () => again++);
    await tap(tester, 'Noch mal versuchen');
    expect(again, 1);
    await takePicture(tester, 'huette-fehler');
  });

  testWidgets('drehen: mit dem Finger, mit den Knöpfen und wieder zurück', (tester) async {
    await show(tester, _full, season: HutSeason.summer);
    expect(find.text('Zurückdrehen').hitTestable(), findsNothing);
    await tester.drag(find.byType(HutPicture), const Offset(-200, 90));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(find.byType(Scrollable).first).position.pixels, 0);
    expect(find.text('Zurückdrehen').hitTestable(), findsOneWidget);
    await tap(tester, 'Drehen');
    await takePicture(tester, 'huette-gedreht');
    await tap(tester, 'Zurückdrehen');
    expect(find.text('Zurückdrehen').hitTestable(), findsNothing);
  });

  testWidgets('lässt sie sich nicht zeichnen, steht dort ein Satz statt der Knöpfe', (tester) async {
    await show(tester, _winter, raise: (_) async => throw StateError('kaputt'));
    expect(find.textContaining('nicht zeichnen'), findsOneWidget);
    expect(find.text('Drehen'), findsNothing);
    expect(find.text('Der Ofen steht.'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await takePicture(tester, 'huette-ohne-bild');
  });

  testWidgets('TalkBack: das Bild ist ein Satz, der Titel eine Überschrift', (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, _winter);
    expect(
      tester.getSemantics(
        find.bySemanticsLabel(
          'Deine Hütte im Winter. Fertig sind Laterne, Holzstapel und Ofen. Du siehst sie von vorn.',
        ),
      ),
      isSemantics(isImage: true),
    );
    expect(tester.getSemantics(find.text('Hütte')), isSemantics(isHeader: true));
    expect(tester.getSemantics(find.text('Die Bank ist etwa zur Hälfte fertig.')), isSemantics(isLiveRegion: true));
    expect(find.bySemanticsLabel('Jetzt die Fensterläden bauen'), findsOneWidget);
    expect(find.bySemanticsLabel('Ofen\nFebruar 2027'), findsOneWidget);
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    handle.dispose();
  });

  for (final (name, size) in [
    ('320', const Size(320, 700)),
    ('412', const Size(412, 915)),
    ('quer', const Size(915, 412)),
  ]) {
    for (final look in Brightness.values) {
      testWidgets('200 % Schrift, $name, ${look.name}', (tester) async {
        final hut = HutStand(
          done: _winter.done,
          building: HutPart.shutters,
          begun: const {HutPart.shutters: HutStage.half},
          next: const [HutPart.bench, HutPart.flowerBox],
          name: 'Unsere Hütte am Bergsee',
        );
        await show(tester, hut, scale: 2, size: Size(size.width, 2400), look: look, night: look == Brightness.dark);
        expect(tester.takeException(), isNull);
        final picture = tester.getRect(find.byType(HutPicture));
        // der Text steht unter dem Bild, nie darauf
        expect(tester.getTopLeft(find.text(hut.name!)).dy, greaterThanOrEqualTo(picture.bottom - 20));
        await takePicture(tester, 'huette-200-$name-${look.name}');
        await tap(tester, 'Alle Teile');
        expect(tester.takeException(), isNull);
        await takePicture(tester, 'huette-200-$name-${look.name}-teile');
      });
    }
  }

  testWidgets('der Pfeil ist auf dem Himmel lesbar, auch wenn Nacht und Aussehen nicht zusammenpassen', (tester) async {
    tester.view
      ..physicalSize = const Size(1236, 2745)
      ..devicePixelRatio = 3
      ..padding = const FakeViewPadding(top: 84, bottom: 72);
    addTearDown(tester.view.reset);
    for (final (night, look) in [(true, Brightness.light), (false, Brightness.dark)]) {
      await tester.pumpWidget(
        RepaintBoundary(
          key: pictureFrame,
          child: MaterialApp(
            key: ValueKey(look),
            debugShowCheckedModeBanner: false,
            theme: buildTheme(look),
            initialRoute: '/huette',
            routes: {
              '/': (_) => const SizedBox(),
              '/huette': (_) => HutView(
                hut: _winter,
                onRetry: () {},
                light: HutLight(season: HutSeason.winter, night: night),
                onSwitch: (_) {},
                onChoose: (_) async {},
                onName: (_) async {},
                raise: _raise,
              ),
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final arrow = IconTheme.of(tester.element(find.byType(BackButtonIcon))).color!;
      final (a, b) = (arrow.computeLuminance(), skyOf(HutSeason.winter, night: night).computeLuminance());
      expect((a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05)), greaterThan(4.5));
      await takePicture(tester, 'huette-pfeil-${night ? 'nacht' : 'tag'}');
    }
  });

  testWidgets('beim Scrollen wird das Bild nicht neu gezeichnet, die Leiste wird fest', (tester) async {
    await show(tester, _winter, size: const Size(412, 600));
    int painted() {
      final box = tester.renderObject<RenderRepaintBoundary>(
        find.descendant(of: find.byType(HutPicture), matching: find.byType(RepaintBoundary)),
      );
      return box.debugSymmetricPaintCount + box.debugAsymmetricPaintCount;
    }

    Color? leaf() => tester.widget<AppBar>(find.byType(AppBar)).backgroundColor;
    final before = painted();
    expect(leaf()!.a, 0);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(leaf()!.a, 1);
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('Hütte')), findsNothing);
    await takePicture(tester, 'huette-gescrollt');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
    await tester.pumpAndSettle();
    expect(find.descendant(of: find.byType(AppBar), matching: find.text('Hütte')), findsOneWidget);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 900));
    await tester.pumpAndSettle();
    expect(leaf()!.a, 0);
    expect(painted(), before);
  });
}
