import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:schritt/features/today/track.dart' show Cover;
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/features/work/sight.dart';
import 'package:schritt/features/work/work_link.dart';
import 'package:schritt/features/work/work_main.dart';
import 'package:schritt/features/work/work_screen.dart';
import 'package:schritt/src/rust/api/work.dart';
import 'package:schritt/src/rust/frb_generated.dart';
import 'package:schritt/theme.dart';

import 'fakes.dart';
import 'pictures.dart';

const channel = MethodChannel('schritt/work');
const paths = MethodChannel('plugins.flutter.io/path_provider');

int ms(int hour, int min, [int sec = 0]) => DateTime(2026, 12, 24, hour, min, sec).millisecondsSinceEpoch;

// echt, damit Bilder und Test dasselbe Foto zeigen
final room = File('../crates/vision/tests/img/regal.jpg').readAsBytesSync();

// aus den Seitenköpfen, Herkunft in assets/heads/HERKUNFT.md
final day = File('assets/heads/14.webp').readAsBytesSync();
final night = File('assets/heads/31.webp').readAsBytesSync();

class RoomLens extends FakeLens {
  var photo = day;

  @override
  Widget view() => WholeFrame(
    ratio: 3 / 4,
    child: Image.memory(photo, key: FakeLens.picture, fit: BoxFit.cover, gaplessPlayback: true),
  );
}

WorkLook seen({bool dark = false, bool same = false, double? score}) =>
    WorkLook(emb: Float32List.fromList([1, 2]), dark: dark, same: same, score: score);

class FakeSight implements Sight {
  // Antworten der Reihe nach, danach passt jedes Foto
  final looks = <WorkLook>[];
  final lasts = <Float32List?>[];
  Completer<WorkLook>? pending;
  var missing = false;
  var loads = 0;
  var full = false;
  Object? fails;

  @override
  Future<void> load() async {
    loads++;
    if (missing) throw StateError('kein Modell');
  }

  @override
  Future<WorkLook> look(Uint8List jpeg, Float32List? last) async {
    lasts.add(last);
    if (fails case final fails?) throw fails;
    if (pending case final pending?) return pending.future;
    return looks.isEmpty ? seen() : looks.removeAt(0);
  }

  @override
  Future<Uint8List> shrink(Uint8List jpeg) async {
    if (full) throw const FileSystemException('kein Platz');
    return room;
  }
}

// die Runde, wie WorkPlan sie führt
class FakeRound {
  Map<String, Object?>? live;
  final calls = <MethodCall>[];
  // Antwort statt der Runde, wirft bei einer Exception
  final says = <String, Object?>{};
  var clock = ms(14, 22);
  var gapMin = 5;
  Completer<void>? gate;
  void Function()? onSkip;

  List<String> get acts => [
    for (final c in calls)
      if (c.method != 'now') c.method,
  ];

  void calm() {
    live!['endAt'] ??= clock + 30 * 60000;
    final endAt = live!['endAt']! as int;
    final next = clock + gapMin * 60000;
    live!['dueAt'] = next > endAt - 3 * 60000 ? endAt : next;
    live!['ringing'] = false;
    live!['misses'] = 0;
  }

  Future<Object?> answer(MethodCall call) async {
    calls.add(call);
    await gate?.future;
    if (says.containsKey(call.method)) {
      final said = says[call.method];
      if (said is Exception) throw said;
      return said;
    }
    final endAt = live?['endAt'] as int?;
    switch (call.method) {
      case 'now':
        return live;
      case 'miss':
        return live!['misses'] = (live!['misses']! as int) + 1;
      case 'shot':
        endAt != null && clock >= endAt - 60000 ? live = null : calm();
        return true;
      case 'skip':
        calm();
        onSkip?.call();
        return true;
      case 'over' || 'stop':
        live = null;
        return true;
    }
    return null;
  }
}

void main() {
  late Directory dir;
  late FakeLens lens;
  late FakeSight sight;
  late FakeRound round;

  setUpAll(() async {
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
    await loadFonts(always: true);
  });

  setUp(() {
    lensCloser.forget();
    dir = Directory.systemTemp.createTempSync('schritt_runde');
    lens = FakeLens();
    sight = FakeSight();
    round = FakeRound();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Map<String, Object?> live({
    int? dueAt,
    int? endAt,
    bool ringing = true,
    int misses = 0,
    Uint8List? last,
    String? latest,
  }) => {
    'id': 'r',
    'minutes': 30,
    'gapMin': 5,
    'dueAt': dueAt ?? ms(14, 22),
    'endAt': endAt,
    'ringing': ringing,
    'shots': 0,
    'misses': misses,
    'last': last,
    'latest': latest,
  };

  // Dateien laufen echt asynchron, dazwischen muss der Test Frames zeichnen
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  void phone(WidgetTester tester, Size size, {double text = 1}) {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  void plug(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (call) => round.answer(call))
      ..setMockMethodCallHandler(paths, (_) async => dir.path);
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(channel, null)
        ..setMockMethodCallHandler(paths, null);
    });
  }

  Future<void> show(
    WidgetTester tester,
    Map<String, Object?> state, {
    Lens Function()? make,
    // zwischen now und dem ersten Bild
    bool rings = false,
  }) async {
    round.live = state;
    plug(tester);
    // so groß wie ein übliches Handy
    if (tester.view.physicalSize == const Size(2400, 1800)) phone(tester, const Size(360, 780));
    final link = WorkLink();
    final now = (await link.now())!;
    if (rings) round.live = {...state, 'ringing': true};
    await tester.pumpWidget(
      RepaintBoundary(
        key: pictureFrame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.dark),
          home: WorkScreen(
            live: now,
            link: link,
            sight: sight,
            base: dir,
            lens: make ?? () => lens,
            now: () => DateTime.fromMillisecondsSinceEpoch(round.clock),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> kotlin(WidgetTester tester, String event) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(event)),
      (_) {},
    );
    await settle(tester);
  }

  void life(WidgetTester tester, List<AppLifecycleState> states) {
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    states.forEach(tester.binding.handleAppLifecycleStateChanged);
  }

  Future<void> shoot(WidgetTester tester) async {
    await tester.tap(find.byType(Shutter));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, String word) async {
    await tester.tap(find.text(word));
    await settle(tester);
  }

  void says(String line) => expect(find.byKey(ValueKey(line)), findsOneWidget, reason: line);

  final button = find.byWidgetPredicate((w) => w is ButtonStyleButton && w is! TextButton || w is TextButton);

  Set<String> words(WidgetTester tester) => {
    for (final b in button.evaluate())
      tester.widget<Text>(find.descendant(of: find.byWidget(b.widget), matching: find.byType(Text))).data!,
  };

  bool camera(WidgetTester tester) => find.byKey(FakeLens.picture).evaluate().isNotEmpty;

  Map<String, Object?> photoRings({int misses = 0, String? latest, Uint8List? last}) =>
      live(endAt: ms(14, 47), misses: misses, latest: latest, last: last);
  Map<String, Object?> calm() => live(dueAt: ms(14, 27), endAt: ms(14, 47), ringing: false);
  Map<String, Object?> ends() {
    round.clock = ms(14, 47, 5);
    return live(dueAt: ms(14, 47), endAt: ms(14, 47));
  }

  group('Sätze', () {
    testWidgets('Vorher-Foto, klingelnd und davor', (tester) async {
      await show(tester, live());
      says('Mach ein Foto, wie es jetzt aussieht.');
      expect(words(tester), {'Licht an', 'Kamera\nneu starten', 'Aufhören'});
      round.live!['ringing'] = false;
      await kotlin(tester, 'changed');
      says('Mach ein Foto, wie es jetzt aussieht.');
      await takePicture(tester, 'start');
    });

    testWidgets('Zwischenfoto klingelt', (tester) async {
      await show(tester, photoRings());
      says('Zeit für ein Foto. Eine Kleinigkeit reicht.');
      await takePicture(tester, 'faellig');
    });

    testWidgets('Foto vor der Zeit nennt die nächste, vor dem Schluss das Ende', (tester) async {
      await show(tester, calm());
      says('Nächstes Foto um 14:27. Jetzt geht auch.');
      round.live!['dueAt'] = ms(14, 47);
      await kotlin(tester, 'changed');
      says('Um 14:47 ist Schluss. Ein Foto geht jetzt auch.');
    });

    testWidgets('während der Prüfung bleibt der Platz des Satzes', (tester) async {
      await show(tester, photoRings());
      final at = tester.getRect(find.byKey(FakeLens.picture));
      sight.pending = Completer();
      await shoot(tester);
      says('Moment …');
      expect(tester.getRect(find.byKey(FakeLens.picture)), at);
      expect(tester.widget<Shutter>(find.byType(Shutter)).onPressed, isNull);
      await takePicture(tester, 'pruefung');
      sight.pending!.complete(seen());
      await settle(tester);
      says('Passt. Nächstes Foto um 14:27.');
    });

    testWidgets('Vorher-Foto angenommen', (tester) async {
      await show(tester, live());
      await shoot(tester);
      says('Gut. Fang mit einer Sache an.');
      expect(find.byType(Cover), findsOneWidget);
      expect(words(tester), {'Weiter aufräumen', 'Aufhören'});
      expect(lens.closed, greaterThan(0));
      await takePicture(tester, 'angenommen_start');
    });

    testWidgets('angenommen, danach ist Schluss', (tester) async {
      round.clock = ms(14, 42);
      await show(tester, live(dueAt: ms(14, 42), endAt: ms(14, 47)));
      sight.looks.add(seen(score: 0.912));
      await shoot(tester);
      says('Passt. Um 14:47 ist Schluss.');
      expect(find.text('Ähnlichkeit 0.912'), findsOneWidget);
      await takePicture(tester, 'angenommen');
    });

    testWidgets('fast gleich', (tester) async {
      sight.looks.add(seen(same: true, score: 0.981));
      await show(tester, photoRings());
      await shoot(tester);
      says('Sieht noch fast gleich aus. Geh etwas näher ran, wo du etwas gemacht hast.');
      expect(find.text('Trotzdem weiter'), findsNothing);
      expect(find.text('Ähnlichkeit 0.981'), findsOneWidget);
      expect(round.acts, ['miss']);
      expect(dir.listSync(), isEmpty);
    });

    testWidgets('zu dunkel, mit Licht ein anderer Rat', (tester) async {
      sight.looks.addAll([seen(dark: true), seen(dark: true)]);
      await show(tester, photoRings());
      await shoot(tester);
      says('Zu dunkel. Licht an?');
      await takePicture(tester, 'dunkel');
      await tap(tester, 'Licht an');
      expect(lens.torchOn, isTrue);
      expect(find.text('Licht aus'), findsOneWidget);
      await shoot(tester);
      says('Zu dunkel. Geh etwas näher ran.');
      await takePicture(tester, 'zweimal_dunkel');
    });

    testWidgets('Schluss, auch wenn das Klingeln erst darüber hinausläuft', (tester) async {
      round.clock = ms(14, 46, 58);
      await show(tester, live(dueAt: ms(14, 42), endAt: ms(14, 47), misses: 2));
      expect(find.text('Trotzdem weiter'), findsOneWidget);
      expect(find.text('Ausmachen'), findsNothing);
      round.clock = ms(14, 47);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      says('Die Zeit ist um. Du kannst aufhören.');
      expect(words(tester), {'Licht an', 'Kamera\nneu starten', 'Ausmachen', 'Aufhören'});
      await takePicture(tester, 'schluss');
    });

    testWidgets('nirgends Druck', (tester) async {
      sight.looks.addAll([for (var i = 0; i < 6; i++) seen(same: true)]);
      await show(tester, photoRings());
      for (var i = 0; i < 6; i++) {
        await shoot(tester);
        for (final w in ['nicht geschafft', 'abgebrochen', 'verpasst', '${i + 1}. ', 'Versuch ${i + 1}']) {
          expect(find.textContaining(w), findsNothing);
        }
      }
    });
  });

  group('Fotos', () {
    testWidgets('gespeichert wird im Ordner der Runde, der Vergleichswert geht als Bytes', (tester) async {
      await show(tester, photoRings(last: Uint8List.fromList([0, 0, 128, 63])));
      await shoot(tester);
      expect(sight.lasts.single, [1.0]);
      final said = round.calls.firstWhere((c) => c.method == 'shot').arguments as Map;
      expect(said['id'], 'r');
      expect(said['photo'], matches(RegExp(r'^work/[0-9a-f-]{36}\.jpg$')));
      expect(said['last'], [0, 0, 128, 63, 0, 0, 0, 64]);
      expect(File('${dir.path}/${said['photo']}').readAsBytesSync(), room);
    });

    testWidgets('abgelehnt: die Datei geht wieder, die Seite liest neu', (tester) async {
      round.says['shot'] = false;
      await show(tester, photoRings());
      round.live = null;
      await shoot(tester);
      expect(Directory('${dir.path}/work').listSync(), isEmpty);
      says('Deine Runde ist vorbei.');
      expect(words(tester), isEmpty);
      await takePicture(tester, 'vorbei');
    });

    testWidgets('Speicher voll', (tester) async {
      sight.full = true;
      await show(tester, photoRings());
      await shoot(tester);
      says('Das Foto ließ sich nicht speichern.');
      expect(round.acts, isEmpty);
      await tap(tester, 'Ohne Foto weiter');
      expect(round.acts, ['skip']);
    });

    testWidgets('in der letzten Minute ist danach Schluss', (tester) async {
      round.clock = ms(14, 46, 30);
      await show(tester, live(dueAt: ms(14, 47), endAt: ms(14, 47), ringing: false));
      await shoot(tester);
      says('Passt. Die Zeit ist um.');
      expect(words(tester), {'Ansehen', 'Schließen'});
      // ein now ohne Runde schlösse die Seite
      expect(round.calls.last.method, 'shot');
    });

    testWidgets('im Schluss-Klingeln passt jedes Foto', (tester) async {
      sight.looks.add(seen(same: true, dark: true));
      await show(tester, ends());
      await shoot(tester);
      expect(round.acts, ['shot']);
      says('Passt. Die Zeit ist um.');
    });

    testWidgets('das letzte Foto steht nur entsperrt da', (tester) async {
      Directory('${dir.path}/work').createSync();
      File('${dir.path}/work/a.jpg').writeAsBytesSync(room);
      await show(tester, photoRings());
      final last = find.bySemanticsLabel('Dein letztes Foto');
      final handle = tester.ensureSemantics();
      expect(last, findsNothing);
      round.live!['latest'] = 'work/a.jpg';
      await kotlin(tester, 'unlocked');
      expect(last, findsOneWidget);
      expect(tester.getSize(find.byType(Image)), const Size(64, 64));
      await takePicture(tester, 'letztes_foto');
      // hinter der Sperre steht es schon im ersten Bild nicht mehr da
      round.gate = Completer();
      life(tester, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await tester.pump();
      expect(last, findsNothing);
      round.gate!.complete();
      handle.dispose();
    });
  });

  group('Knöpfe', () {
    testWidgets('Trotzdem weiter nach zwei Ablehnungen', (tester) async {
      sight.looks.addAll([seen(same: true), seen(same: true)]);
      await show(tester, photoRings());
      await shoot(tester);
      expect(find.text('Trotzdem weiter'), findsNothing);
      await shoot(tester);
      expect(tester.takeAnnouncements().map((a) => a.message), ['„Trotzdem weiter“ ist jetzt da.']);
      await takePicture(tester, 'trotzdem');
      await tap(tester, 'Trotzdem weiter');
      says('Gut. Nächstes Foto um 14:27.');
      expect(find.byType(Cover), findsNothing);
      expect(round.acts, ['miss', 'miss', 'skip']);
    });

    testWidgets('gezählt wird in Kotlin, auch über einen Absturz der Seite hinweg', (tester) async {
      await show(tester, photoRings(misses: 2));
      expect(find.text('Trotzdem weiter'), findsOneWidget);
    });

    testWidgets('antwortet Kotlin beim Zählen nicht, kommt der Ausweg trotzdem', (tester) async {
      round.says['miss'] = PlatformException(code: 'work');
      sight.looks.addAll([seen(same: true), seen(same: true)]);
      await show(tester, photoRings());
      await shoot(tester);
      await shoot(tester);
      expect(find.text('Trotzdem weiter'), findsOneWidget);
    });

    testWidgets('ohne Vorher-Foto weiter', (tester) async {
      lens.allowed = false;
      await show(tester, live());
      await tap(tester, 'Ohne Foto weiter');
      says('Gut. Fang mit einer Sache an.');
      expect(find.byType(Cover), findsNothing);
      await takePicture(tester, 'ohne_foto');
    });

    testWidgets('Ausmachen, dann Ansehen', (tester) async {
      await show(tester, ends());
      await tap(tester, 'Ausmachen');
      expect(round.acts, ['over']);
      says('Die Zeit ist um.');
      expect(camera(tester), isFalse);
      expect(words(tester), {'Ansehen', 'Schließen'});
      await takePicture(tester, 'ansehen');
      await tester.pump(const Duration(milliseconds: 600));
      await tap(tester, 'Ansehen');
      expect(round.acts, ['over', 'result']);
    });

    testWidgets('Schließen und Zurück schließen nur die Seite', (tester) async {
      final pops = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') pops.add(call.method);
        return null;
      });
      await show(tester, calm());
      await tester.binding.handlePopRoute();
      expect(pops, hasLength(1));
      expect(round.acts, isEmpty);
      round.live = ends();
      await kotlin(tester, 'changed');
      await tap(tester, 'Ausmachen');
      await tap(tester, 'Schließen');
      expect(pops, hasLength(2));
      expect(round.acts, ['over']);
    });

    testWidgets('Weiter aufräumen schließt nur die Seite, nach einem Foto und ohne', (tester) async {
      final pops = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') pops.add(call.method);
        return null;
      });
      await show(tester, photoRings(misses: 2));
      await tap(tester, 'Trotzdem weiter');
      expect(find.widgetWithText(FilledButton, 'Weiter aufräumen'), findsOneWidget);
      round.live!['ringing'] = true;
      await kotlin(tester, 'changed');
      expect(find.text('Weiter aufräumen'), findsNothing);
      await shoot(tester);
      await tester.pump(const Duration(milliseconds: 600));
      await tap(tester, 'Weiter aufräumen');
      expect(pops, hasLength(1));
      expect(round.acts, ['skip', 'shot']);
    });

    testWidgets('Aufhören geht in jedem Zustand, auch mitten in der Prüfung', (tester) async {
      sight.pending = Completer();
      await show(tester, photoRings());
      await shoot(tester);
      await tap(tester, 'Aufhören');
      says('Ist okay. Bis später.');
      expect(words(tester), isEmpty);
      sight.pending!.complete(seen());
      await settle(tester);
      expect(round.acts, ['stop']);
      says('Ist okay. Bis später.');
      await takePicture(tester, 'aufhoeren');
    });

    testWidgets('doppelt getippt zählt einmal', (tester) async {
      round.gate = null;
      await show(tester, photoRings());
      round.gate = Completer();
      await tester.tap(find.text('Aufhören'));
      await tester.tap(find.text('Aufhören'), warnIfMissed: false);
      round.gate!.complete();
      await settle(tester);
      expect(round.acts, ['stop']);
    });

    testWidgets('klappt das Beenden nicht, geht es weiter wie vorher', (tester) async {
      round.says['stop'] = PlatformException(code: 'work');
      await show(tester, photoRings());
      await tap(tester, 'Aufhören');
      says('Zeit für ein Foto. Eine Kleinigkeit reicht.');
      expect(camera(tester), isTrue);
    });

    testWidgets('Licht und neu starten', (tester) async {
      final made = <FakeLens>[];
      await show(tester, photoRings(), make: () => (made..add(FakeLens())).last);
      await tap(tester, 'Licht an');
      expect(made.last.torchOn, isTrue);
      final before = made.last;
      await tester.tap(find.byType(RestartCamera));
      await settle(tester);
      expect(before.closed, 1);
      expect(find.text('Licht an'), findsOneWidget);
      expect(camera(tester), isTrue);
    });
  });

  group('nichts springt', () {
    testWidgets('der Auslöser bleibt stehen, wenn ein Knopf dazukommt', (tester) async {
      sight.looks.addAll([seen(dark: true), seen(same: true)]);
      await show(tester, photoRings(), make: RoomLens.new);
      final at = tester.getRect(find.byType(Shutter));
      final view = tester.getRect(find.byKey(FakeLens.picture));
      await shoot(tester);
      // ein kürzerer Satz schiebt auch das Bild nicht
      expect(tester.getRect(find.byKey(FakeLens.picture)), view);
      await shoot(tester);
      expect(find.text('Trotzdem weiter'), findsOneWidget);
      expect(tester.getRect(find.byType(Shutter)), at);
      round.clock = ms(14, 47);
      await tester.pump(const Duration(minutes: 25));
      await tester.pumpAndSettle();
      expect(find.text('Ausmachen'), findsOneWidget);
      expect(tester.getRect(find.byType(Shutter)), at);
    });

    for (final (size, text) in [
      (const Size(360, 780), 1.0),
      (const Size(360, 780), 2.0),
      (const Size(320, 640), 2.0),
    ]) {
      final where = '${size.width.round()} breit, Schrift $text';

      testWidgets('auf dem Auslöser landet kein Knopf, der weiterführt, $where', (tester) async {
        phone(tester, size, text: text);
        await show(tester, photoRings());
        final at = tester.getRect(find.byType(Shutter));
        await shoot(tester);
        expect(tester.getRect(find.widgetWithText(FilledButton, 'Weiter aufräumen')).overlaps(at), isFalse);
        expect(tester.getRect(find.widgetWithText(TextButton, 'Aufhören')).overlaps(at), isFalse);
        round.live = ends();
        await kotlin(tester, 'changed');
        expect(tester.getRect(find.byType(Shutter)), at);
        await shoot(tester);
        expect(tester.getRect(find.widgetWithText(FilledButton, 'Ansehen')).overlaps(at), isFalse);
        expect(tester.getRect(find.widgetWithText(TextButton, 'Schließen')).overlaps(at), isFalse);
      });

      testWidgets('startet die Kamera nicht, liegt dort „Noch mal versuchen“, $where', (tester) async {
        phone(tester, size, text: text);
        lens
          ..broken = true
          ..gate = Completer();
        await show(tester, live());
        final at = tester.getRect(find.byType(Shutter));
        lens.gate!.complete();
        await settle(tester);
        expect(tester.getRect(find.widgetWithText(FilledButton, 'Ohne Foto weiter')).overlaps(at), isFalse);
        expect(tester.getRect(find.widgetWithText(OutlinedButton, 'Noch mal versuchen')).contains(at.center), isTrue);
        await tester.tapAt(at.center);
        await settle(tester);
        expect(round.acts, isEmpty);
      });
    }

    testWidgets('ein Doppeltipp auf „Trotzdem weiter“ oder „Ausmachen“ geht nicht durch', (tester) async {
      final pops = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'SystemNavigator.pop') pops.add(call.method);
        return null;
      });
      Future<void> twice(String word) async {
        final at = tester.getCenter(find.text(word));
        await tester.tapAt(at);
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.tapAt(at);
        await settle(tester);
      }

      await show(tester, photoRings(misses: 2));
      await twice('Trotzdem weiter');
      expect(find.text('Weiter aufräumen'), findsOneWidget);
      expect(pops, isEmpty);
      round.live = ends();
      await kotlin(tester, 'changed');
      await twice('Ausmachen');
      expect(find.text('Ansehen'), findsOneWidget);
      expect(round.acts, ['skip', 'over']);
      await tester.pump(const Duration(milliseconds: 600));
      await tap(tester, 'Ansehen');
      expect(round.acts, ['skip', 'over', 'result']);
    });

    testWidgets('das Bild kommt genau dort, wo „Kamera startet …“ stand', (tester) async {
      final cam = RoomLens()..gate = Completer();
      await show(tester, photoRings(), make: () => cam);
      final pane = find.ancestor(of: find.text('Kamera startet …'), matching: find.byType(ColoredBox)).first;
      final at = tester.getRect(pane);
      cam.gate!.complete();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(tester.getRect(find.byKey(FakeLens.picture)), at);
      await settle(tester);
      expect(tester.getRect(find.byKey(FakeLens.picture)), at);
    });

    testWidgets('geht die Kamera nicht, ist „Ohne Foto weiter“ der Hauptknopf', (tester) async {
      lens.allowed = false;
      await show(tester, photoRings());
      expect(find.widgetWithText(FilledButton, 'Ohne Foto weiter'), findsOneWidget);
    });
  });

  group('Kamera', () {
    for (final (name, set) in [
      ('verweigert', () => lens.allowed = false),
      ('belegt', () => lens.broken = true),
      ('Modell fehlt', () => sight.missing = true),
    ]) {
      testWidgets('$name: sofort ohne Foto weiter', (tester) async {
        set();
        await show(tester, photoRings());
        says('Die Kamera geht gerade nicht.');
        expect(words(tester), {'Noch mal versuchen', 'Ohne Foto weiter', 'Aufhören'});
        expect(camera(tester), isFalse);
        await takePicture(tester, 'kamera_weg');
        lens
          ..allowed = true
          ..broken = false;
        sight.missing = false;
        await tap(tester, 'Noch mal versuchen');
        says('Zeit für ein Foto. Eine Kleinigkeit reicht.');
        expect(camera(tester), isTrue);
      });
    }

    testWidgets('belegt: dreimal still noch mal, der Satz bleibt dabei stehen', (tester) async {
      lens.broken = true;
      var opened = 0;
      lens.onOpen = () => opened++;
      await show(tester, photoRings());
      // eine echte braucht einen Moment, bis sie aufgibt
      lens.onOpen = () {
        opened++;
        Timer(const Duration(milliseconds: 300), (lens.gate = Completer()).complete);
      };
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        says('Die Kamera geht gerade nicht.');
        expect(find.text('Kamera startet …'), findsNothing);
      }
      expect(opened, 4);
    });

    testWidgets('startet noch', (tester) async {
      lens.gate = Completer();
      await show(tester, photoRings());
      expect(find.text('Kamera startet …'), findsOneWidget);
      expect(tester.widget<Shutter>(find.byType(Shutter)).onPressed, isNull);
      expect(find.byType(ProgressIndicator), findsNothing);
      await takePicture(tester, 'startet');
      lens.gate!.complete();
      await settle(tester);
      expect(camera(tester), isTrue);
    });

    testWidgets('ist die Runde vorbei, geht sie zu', (tester) async {
      await show(tester, photoRings());
      expect(lens.closed, 0);
      round.live = null;
      await kotlin(tester, 'changed');
      expect(lens.closed, 1);
      says('Deine Runde ist vorbei.');
      expect(camera(tester), isFalse);
      expect(words(tester), isEmpty);
    });

    testWidgets('endet die Runde während der Prüfung, bleibt kein Foto liegen', (tester) async {
      sight.pending = Completer();
      await show(tester, photoRings());
      await shoot(tester);
      round.live = null;
      await kotlin(tester, 'changed');
      sight.pending!.complete(seen());
      await settle(tester);
      expect(round.acts, isEmpty);
      expect(dir.listSync(), isEmpty);
      says('Deine Runde ist vorbei.');
    });

    testWidgets('schon inaktiv geht sie zu, zurück geht sie wieder auf', (tester) async {
      final made = <FakeLens>[];
      await show(tester, photoRings(), make: () => (made..add(FakeLens())).last);
      final first = made.last;
      life(tester, [AppLifecycleState.inactive]);
      expect(first.closed, 1);
      await settle(tester);
      expect(camera(tester), isFalse);
      life(tester, [AppLifecycleState.resumed]);
      await settle(tester);
      expect(camera(tester), isTrue);
    });

    testWidgets('die Frage nach dem Recht dreht sich nicht im Kreis', (tester) async {
      var asked = 0;
      lens
        ..allowed = false
        ..gate = Completer()
        ..onOpen = () => asked++;
      await show(tester, photoRings());
      life(tester, [AppLifecycleState.inactive]);
      expect(lens.closed, 0);
      lens.gate!.complete();
      await settle(tester);
      life(tester, [AppLifecycleState.resumed]);
      await settle(tester);
      expect(asked, 1);
      says('Die Kamera geht gerade nicht.');
      // aus den Einstellungen zurück
      lens.allowed = true;
      life(tester, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await settle(tester);
      expect(camera(tester), isTrue);
    });

    testWidgets('streikt sie beim Auslösen, ist das kein Fehlversuch', (tester) async {
      lens.jammed = true;
      await show(tester, photoRings());
      await shoot(tester);
      says('Das Foto hat nicht geklappt. Versuch es noch mal.');
      expect(round.acts, isEmpty);
      expect(find.text('Ohne Foto weiter'), findsOneWidget);
    });

    testWidgets('nach einem Foto bleibt sie aus, bis es wieder klingelt', (tester) async {
      await show(tester, photoRings());
      await shoot(tester);
      expect(camera(tester), isFalse);
      // Kotlin meldet auch das eigene Foto
      await kotlin(tester, 'changed');
      says('Passt. Nächstes Foto um 14:27.');
      expect(camera(tester), isFalse);
      round
        ..clock = ms(14, 27)
        ..live!['ringing'] = true;
      await kotlin(tester, 'changed');
      says('Zeit für ein Foto. Eine Kleinigkeit reicht.');
      expect(camera(tester), isTrue);
    });

    testWidgets('kommt Mika vor der Zeit zurück, geht ein Foto auch', (tester) async {
      await show(tester, photoRings());
      await shoot(tester);
      life(tester, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await settle(tester);
      says('Nächstes Foto um 14:27. Jetzt geht auch.');
      expect(camera(tester), isTrue);
    });
  });

  testWidgets('Entsperren lässt „Ansehen“ stehen', (tester) async {
    await show(tester, ends());
    await tap(tester, 'Ausmachen');
    round.calls.clear();
    await kotlin(tester, 'unlocked');
    // ohne Runde schlösse now die Seite
    expect(round.calls, isEmpty);
    expect(words(tester), {'Ansehen', 'Schließen'});
  });

  testWidgets('klingelt der Schluss gleich nach „Ohne Foto weiter“, ist „Ausmachen“ da', (tester) async {
    lens.allowed = false;
    round.clock = ms(14, 46, 59);
    await show(tester, live(dueAt: ms(14, 42), endAt: ms(14, 47)));
    round.onSkip = () {
      round
        ..clock = ms(14, 47)
        ..live!['ringing'] = true;
    };
    await tap(tester, 'Ohne Foto weiter');
    says('Die Zeit ist um. Du kannst aufhören.');
    expect(find.text('Ausmachen'), findsOneWidget);
  });

  testWidgets('klingelt es, während die Seite noch aufgeht, merkt sie es', (tester) async {
    await show(tester, calm(), rings: true);
    says('Zeit für ein Foto. Eine Kleinigkeit reicht.');
  });

  testWidgets('eine neue Runde ersetzt den alten Schluss', (tester) async {
    await show(tester, ends());
    await tap(tester, 'Ausmachen');
    round.live = live(dueAt: ms(14, 53))..['id'] = 's';
    await kotlin(tester, 'changed');
    says('Mach ein Foto, wie es jetzt aussieht.');
    expect(camera(tester), isTrue);
  });

  testWidgets('kennt Kotlin den Stand nicht, schließt sich die Seite', (tester) async {
    final pops = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') pops.add(call.method);
      return null;
    });
    await show(tester, photoRings());
    round.says['now'] = PlatformException(code: 'work');
    await kotlin(tester, 'changed');
    expect(pops, hasLength(1));
  });

  group('groß und schmal', () {
    late RoomLens cam;
    setUp(() => cam = RoomLens());
    WorkLook twice() => seen(same: true, score: 0.981);
    // wie es losgeht und was Mika dann tut
    final states = <String, (Map<String, Object?> Function(), Future<void> Function(WidgetTester)?)>{
      'start': (live, null),
      'faellig': (() => photoRings(latest: 'work/a.jpg'), null),
      'zu_dunkel': (
        () {
          cam.photo = night;
          sight.looks.add(seen(dark: true));
          return photoRings(latest: 'work/a.jpg');
        },
        shoot,
      ),
      'fast_gleich_trotzdem': (
        () {
          sight.looks.add(twice());
          return photoRings(misses: 1, latest: 'work/a.jpg');
        },
        shoot,
      ),
      'passt': (() => photoRings(latest: 'work/a.jpg'), shoot),
      'schluss': (ends, null),
      'kamera_geht_nicht': (
        () {
          cam.allowed = false;
          return photoRings(latest: 'work/a.jpg');
        },
        null,
      ),
    };
    for (final MapEntry(key: name, value: (state, act)) in states.entries) {
      for (final (size, text) in [
        (const Size(360, 780), 1.0),
        (const Size(360, 780), 2.0),
        (const Size(320, 640), 2.0),
        (const Size(780, 360), 1.0),
      ]) {
        testWidgets('$name, ${size.width.round()} breit, Schrift $text', (tester) async {
          Directory('${dir.path}/work').createSync();
          File('${dir.path}/work/a.jpg').writeAsBytesSync(day);
          phone(tester, size, text: text);
          final handle = tester.ensureSemantics();
          await show(tester, state(), make: () => cam);
          await act?.call(tester);
          await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          await expectLater(tester, meetsGuideline(textContrastGuideline));
          for (final e in button.evaluate()) {
            final box = tester.getRect(find.byWidget(e.widget));
            expect(box.bottom, lessThanOrEqualTo(size.height));
            expect(box.right, lessThanOrEqualTo(size.width));
          }
          if (camera(tester) && size.height > size.width) {
            // das ganze Bild, sonst sähe Mika nicht, was er aufnimmt
            final view = tester.getRect(find.byKey(FakeLens.picture));
            expect(view.bottom, lessThanOrEqualTo(tester.getRect(find.byType(CustomScrollView)).bottom));
            expect(view.height, greaterThan(90));
          }
          await takePicture(tester, '${name}_${size.width.round()}_${(text * 100).round()}');
          handle.dispose();
        });
      }
    }

    testWidgets('TalkBack liest Satz, Licht, Auslöser, Neustart, Aufhören', (tester) async {
      final handle = tester.ensureSemantics();
      await show(tester, photoRings());
      expect(tester.semantics.simulatedAccessibilityTraversal().map((n) => n.label).where((l) => l.isNotEmpty), [
        '14:22',
        'Zeit für ein Foto. Eine Kleinigkeit reicht.',
        'Licht an',
        'Foto aufnehmen',
        'Kamera neu starten',
        'Aufhören',
      ]);
      handle.dispose();
    });
  });

  group('workMain', () {
    Future<void> start(WidgetTester tester) async {
      plug(tester);
      await tester.runAsync(workMain);
      await settle(tester);
    }

    testWidgets('zeigt die Runde dunkel, ohne Kamera im Test mit Ausweg', (tester) async {
      round.live = live();
      await start(tester);
      expect(Theme.of(tester.element(find.byType(WorkScreen))).brightness, Brightness.dark);
      expect(find.text('Ohne Foto weiter'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('ohne Runde bleibt es leer, Kotlin schließt', (tester) async {
      await start(tester);
      expect(find.byType(WorkScreen), findsNothing);
    });
  });

  test('echtes Modell: dasselbe Foto ist gleich, ein anderes nicht, dunkel ist dunkel', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    Uint8List img(String name) => File('../crates/vision/tests/img/$name.jpg').readAsBytesSync();
    final sight = RustSight();
    final first = await sight.look(img('maschine_1'), null);
    expect((first.emb.length, first.same, first.dark, first.score), (2560, false, false, null));
    expect((await sight.look(img('maschine_1'), first.emb)).same, isTrue);
    expect((await sight.look(img('regal'), first.emb)).same, isFalse);
    expect((await sight.look(img('dunkel'), null)).dark, isTrue);
    expect((await sight.shrink(img('regal'))).length, greaterThan(1000));
  });
}
