import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart' show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/signs.dart';
import 'package:schritt/features/signs/my_plan_edit.dart' show planIdeas;
import 'package:schritt/features/signs/signs.dart';
import 'package:schritt/features/today/today.dart' show calmOpenKey, daysBefore, nextDay, orderTitle;
import 'package:schritt/src/rust/api/comeback.dart';
import 'package:schritt/src/rust/api/signs.dart';
import 'package:schritt/src/rust/api/tasks.dart' show RepeatKind;
import 'package:schritt/src/rust/api/watch.dart' show WatchNight;
import 'package:schritt/src/rust/frb_generated.dart';

import 'fakes.dart';

void main() {
  late AppDb db;
  late String today;
  late SignsHints hints;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await RustLib.init(externalLibrary: ExternalLibrary.open('../target/debug/libapp_bridge.so'));
  });
  setUp(() async {
    db = await bareDb();
    await db.savePrefs(const SettingsCompanion(signsOn: Value(true)));
    today = await db.today();
    await db.setGoal(1, daysBefore(today, 60));
    hints = SignsHints(db);
  });
  tearDown(() => db.close());

  String ago(int n) => daysBefore(today, n);
  Future<SignsHint?> hint({bool comeback = false}) => hints.load(today, comeback: comeback);
  Future<String> sign(SignKind kind, {int? bound, int? days, int since = 60}) => db.saveSign(
    kind: kind,
    bound: bound ?? boundOf(kind)?.start,
    days: days ?? daysOf(kind).start,
    today: ago(since),
  );
  Future<void> drive(int level, Iterable<int> back) async {
    for (final n in back) {
      await db.saveDayLog(ago(n), DayLogDraft(drive: level));
    }
  }

  group('Zeichen', () {
    test('von jeder gemessenen Art eines, eigene mehrere, Entferntes macht Platz', () async {
      final first = await sign(SignKind.anxious);
      await expectLater(sign(SignKind.anxious), throwsA(anything));
      await db.deleteSign(first);
      await sign(SignKind.anxious);
      await db.addOwnSign('Rückzug', ask: true, today: today);
      await db.addOwnSign('Ich grüble viel', ask: true, today: today);
      expect([for (final s in await db.liveSigns()) s.kind], [SignKind.anxious, SignKind.own, SignKind.own]);
    });

    test('geändert zählt es ab heute, „Rückgängig“ holt auch den alten Beginn zurück', () async {
      final id = await sign(SignKind.driveLow);
      final before = (await db.liveSigns()).single;
      await db.saveSign(id: id, kind: SignKind.driveLow, bound: 1, days: 3, today: today);
      final changed = (await db.liveSigns()).single;
      expect((changed.bound, changed.days, changed.fromDay), (1, 3, today));
      await db.restoreSign(before);
      final back = (await db.liveSigns()).single;
      expect((back.bound, back.days, back.fromDay), (2, 4, ago(60)));
    });

    test('höchstens drei fragt der Abend-Check, ohne Schalter steht es nur im Plan', () async {
      final ids = [
        for (final body in ['a', 'b', 'c']) await db.addOwnSign(body, ask: true, today: today),
      ];
      final fourth = await db.addOwnSign('d', ask: false, today: today);
      final plan = {for (final e in await db.livePlanItems(PlanStage.early)) e.id: e};
      expect(plan, hasLength(4));
      expect(await db.askSign(plan[fourth]!, on: true, today: today), isFalse);
      expect([for (final s in await db.askedSigns(today)) s.label], ['a', 'b', 'c']);
      expect(await db.askSign(plan[ids[0]]!, on: false, today: today), isTrue);
      expect(await db.askSign(plan[fourth]!, on: true, today: today), isTrue);
      expect([for (final s in await db.askedSigns(today)) s.label], ['b', 'c', 'd']);
      // vor dem Einschalten wird nicht gefragt, die Antwort zählte nicht
      expect(await db.askedSigns(ago(1)), isEmpty);
    });

    test('umbenannt, gelöscht und zurückgeholt bleiben Plan und Frage beieinander', () async {
      final id = await db.addOwnSign('Rückzug', ask: true, today: ago(5));
      await db.renameOwnSign(id, ' Ich sage ab ');
      expect((await db.livePlanItems(PlanStage.early)).single.body, 'Ich sage ab');
      final asked = (await db.liveSigns()).single;
      expect((asked.label, asked.fromDay), ('Ich sage ab', ago(5)));
      await db.deleteOwnSign(id);
      expect(await db.liveSigns(), isEmpty);
      expect(await db.livePlanItems(PlanStage.early), isEmpty);
      await db.restoreOwnSign(id, asked);
      expect((await db.liveSigns()).single.fromDay, ago(5));
      expect(await db.livePlanItems(PlanStage.early), hasLength(1));
    });

    test('nicht angetippt heißt nein, „Rückgängig“ lässt die alten Antworten stehen', () async {
      final a = await db.addOwnSign('a', ask: true, today: today);
      final b = await db.addOwnSign('b', ask: true, today: today);
      Future<Map<String, bool>> answers() async => {for (final d in await db.signDaysOn(today)) d.signId: d.yes};
      final empty = await db.saveSignDays(today, asked: [a], yes: {a});
      expect(await answers(), {a: true});
      final before = await db.saveSignDays(today, asked: [a, b], yes: {b});
      expect(await answers(), {a: false, b: true});
      await db.restoreSignDays(before);
      expect(await answers(), {a: true});
      await db.restoreSignDays(empty);
      expect(await answers(), isEmpty);
      expect(await db.traces(''), isEmpty);
    });
  });

  group('Hinweis', () {
    test('ab vier von sieben Tagen, heute zählt nicht mit', () async {
      await sign(SignKind.driveLow);
      await drive(1, [0, 1, 2, 3]);
      expect(await hint(), isNull);
      await drive(1, [7]);
      expect((await hint())!.text, 'In den letzten 7 Tagen kam eines deiner Zeichen öfter vor: wenig Antrieb.');
    });

    test('zwei zusammen, eines allein reicht nicht', () async {
      await sign(SignKind.driveLow);
      final own = await db.addOwnSign('Rückzug', ask: true, today: ago(20));
      await drive(1, [1, 2, 3, 4]);
      expect(await hint(), isNull);
      for (final n in [1, 2, 3, 4, 5]) {
        await db.saveSignDays(ago(n), asked: [own], yes: {own});
      }
      final shown = (await hint())!;
      expect(shown.text, 'In den letzten 7 Tagen kamen zwei deiner Zeichen zusammen: Rückzug und wenig Antrieb.');
      expect(shown.ids.first, own);
    });

    test('Tage ohne Eintrag sind nie ein Zeichen', () async {
      for (final kind in measuredKinds.where((k) => k != SignKind.silent)) {
        await sign(kind, days: 2);
      }
      await db.addOwnSign('Rückzug', ask: true, today: ago(20));
      await db.savePrefs(const SettingsCompanion(signsNeed: Value(1), anxietyOn: Value(true)));
      expect(await hint(), isNull);
    });

    test('nach einer Antwort 14 Tage Abstand, „Rückgängig“ holt ihn zurück', () async {
      final id = await sign(SignKind.driveLow);
      await drive(1, [1, 2, 3, 4]);
      final shown = (await hint())!;
      final note = await db.answerSigns(today, shown.ids, SignAnswer.no);
      expect(await hint(), isNull);
      await db.undoAnswer(note);
      expect((await hint())!.ids, [id]);
      final old = await db.answerSigns(ago(13), shown.ids, SignAnswer.plan);
      expect(await hint(), isNull);
      await db.undoAnswer(old);
      await db.answerSigns(ago(14), shown.ids, SignAnswer.plan);
      expect(await hint(), isNotNull);
      await db.savePrefs(const SettingsCompanion(signsRest: Value(15)));
      expect(await hint(), isNull);
    });

    test('„Aufgedreht“ zählt eigene Antworten, auch nach neu gesetztem Zeichen', () async {
      final high = await sign(SignKind.elevated);
      await db.answerSigns(ago(3), [high], SignAnswer.plan);
      await db.answerSigns(ago(1), ['anderes'], SignAnswer.no);
      await db.deleteSign(high);
      await sign(SignKind.elevated);
      expect(await db.lastAnswer(), (any: ago(1), high: ago(3)));
    });

    test('ein ruhendes Zeichen zählt nicht, der Bereich aus zeigt nichts', () async {
      await sign(SignKind.driveLow);
      await drive(1, [1, 2, 3, 4]);
      expect(await hint(), isNotNull);
      await db.savePrefs(const SettingsCompanion(moodOn: Value(false)));
      expect(await hint(), isNull);
      await db.savePrefs(const SettingsCompanion(moodOn: Value(true), signsOn: Value(false)));
      expect(await hint(), isNull);
    });

    test('nachgetragen und berichtigt rechnet er neu', () async {
      await sign(SignKind.driveLow);
      await drive(1, [2, 3, 4]);
      expect(await hint(), isNull);
      await drive(1, [1]);
      expect(await hint(), isNotNull);
      await drive(4, [1]);
      expect(await hint(), isNull);
    });

    test('nachgereichte und berichtigte Nächte der Uhr rechnen ihn neu', () async {
      await db.savePrefs(const SettingsCompanion(sleepOn: Value(true)));
      WatchNight night(int n, int minutes) {
        final up = DateTime.parse('${ago(n)} 08:00');
        return WatchNight(
          day: ago(n),
          bedAtMs: up.subtract(Duration(minutes: minutes)).millisecondsSinceEpoch,
          upAtMs: up.millisecondsSinceEpoch,
          minutes: minutes,
          awakeMin: 0,
        );
      }

      await sign(SignKind.sleepShort, days: 2);
      await drive(3, [1, 2, 3]);
      await db.saveWatchNights([night(1, 240)]);
      expect(await hint(), isNull);
      await db.saveWatchNights([night(2, 240)]);
      expect(await hint(), isNotNull);
      await db.saveWatchNights([night(2, 480)]);
      expect(await hint(), isNull);
    });

    test('ein kaputter Eintrag lässt nur den Hinweis weg', () async {
      await sign(SignKind.driveLow);
      await drive(1, [1, 2, 3, 4]);
      await db.customStatement("UPDATE signs SET from_day = 'neulich'");
      expect(await hint(), isNull);
    });

    test('nach fünf leeren Tagen, bis heute etwas dasteht', () async {
      await sign(SignKind.silent);
      await drive(3, [6]);
      expect(
        (await hint())!.text,
        'Seit 5 Tagen steht hier nichts. Das kann alles Mögliche heißen. Dein Plan ist da, falls du ihn brauchst.',
      );
      expect(await hint(comeback: true), isNull);
      await drive(3, [0]);
      expect(await hint(), isNull);
    });

    test('die Antwort auf den Wiedereinstieg ist eine Spur', () async {
      await sign(SignKind.silent);
      await drive(3, [9]);
      expect(await hint(), isNotNull);
      await db.setBackDay(ago(1));
      expect(await hint(), isNull);
    });

    test('Sätze für ein, zwei, drei Zeichen und „Aufgedreht“', () {
      Sign made(String id, SignKind kind, [String? label]) =>
          Sign(id: id, kind: kind, label: label, days: 4, fromDay: today, updatedAt: DateTime(2026));
      final signs = [
        made('l', SignKind.left),
        made('a', SignKind.anxious),
        made('o', SignKind.own, 'Rückzug'),
        made('s', SignKind.sleepShort),
      ];
      String text(NoticeKind kind, List<String> ids, {bool plan = false}) => noticeText(
        SignNotice(kind: kind, ids: ids),
        signs,
        highPlan: plan,
      );
      expect(
        text(NoticeKind.together, ['l']),
        'In den letzten 7 Tagen kam eines deiner Zeichen öfter vor: volle Tage, an denen wenig ging.',
      );
      expect(
        text(NoticeKind.together, ['a', 'o']),
        'In den letzten 7 Tagen kamen zwei deiner Zeichen zusammen: mehr Angst und Rückzug.',
      );
      expect(
        text(NoticeKind.together, ['a', 'o', 's']),
        'In den letzten 7 Tagen kamen mehrere deiner Zeichen zusammen.',
      );
      signs.add(made('h', SignKind.elevated));
      const high = 'In den letzten 7 Tagen hast du öfter „aufgedreht“ eingetragen.';
      expect(text(NoticeKind.high, ['h']), high);
      expect(text(NoticeKind.high, ['h'], plan: true), '$high Dafür hast du dir etwas aufgeschrieben.');
    });
  });

  test('Probe: Zahl oder das Zeichen mit zu wenig Einträgen', () {
    Sign made(String id, SignKind kind) => Sign(id: id, kind: kind, days: 4, fromDay: today, updatedAt: DateTime(2026));
    final signs = [made('a', SignKind.anxious), made('d', SignKind.driveLow), made('m', SignKind.moodLow)];
    String text(int? count, [List<String> thin = const []]) => triesText(SignTries(count: count, thin: thin), signs);
    expect(text(0), 'In den letzten 90 Tagen wäre der Hinweis nicht gekommen.');
    expect(text(2), 'In den letzten 90 Tagen wäre der Hinweis 2-mal gekommen.');
    expect(text(null, ['a']), 'Für „Mehr Angst“ gibt es noch zu wenig Einträge.');
    expect(
      text(null, ['a', 'd', 'm']),
      'Für „Mehr Angst“, „Wenig Antrieb“ und „Schwere Stimmung“ gibt es noch zu wenig Einträge.',
    );
  });

  group('Kleinere Ansicht', () {
    test('läuft drei Tage mit heute und endet von selbst', () async {
      await db.startSmallView(ago(2), 3);
      expect((await db.smallView(ago(2)))!.toDay, today);
      expect(await db.smallView(today), isNotNull);
      expect(await db.smallView(nextDay(today)), isNull);
      expect(await db.smallDays(), [ago(2), ago(1), today]);
    });

    test('beendet: sofort weg, der Tag bleibt geschützt; noch mal gestartet geht dieselbe Zeile weiter', () async {
      final (:id, before: _, until: _) = await db.startSmallView(ago(1), 7);
      final running = (await db.smallView(today))!;
      await db.endSmallView(id, today);
      expect(await db.smallView(today), isNull);
      expect(await db.smallDays(), [ago(1), today]);
      final again = await db.startSmallView(today, 3);
      expect(again.id, id);
      expect(await db.smallDays(), hasLength(4));
      await db.undoSmallView(id, again.before);
      expect(await db.smallView(today), isNull);
      await db.restoreSmallViews([running]);
      expect((await db.smallView(today))!.toDay, daysBefore(today, -5));
    });

    test('„Rückgängig“ nach dem Start lässt nichts zurück', () async {
      final (:id, :before, until: _) = await db.startSmallView(today, 3);
      await db.undoSmallView(id, before);
      expect(await db.smallView(today), isNull);
      expect(await db.smallDays(), isEmpty);
    });

    test('über die Zeitumstellung fehlt kein Tag und keiner kommt doppelt', () async {
      await db.startSmallView('2027-03-26', 7);
      final days = [for (var d = 26; d <= 31; d++) '2027-03-$d', '2027-04-01'];
      expect(await db.smallDays(), days);
      expect(await db.traces(''), days);
    });

    test('jeder ihrer Tage ist eine Spur, danach kommt kein Wiedereinstieg', () async {
      await drive(3, [9]);
      expect(comeback(today: today, traces: await db.traces('')), isTrue);
      await db.startSmallView(ago(8), 7);
      expect(comeback(today: today, traces: await db.traces('')), isFalse);
    });

    test('beim Ausschalten des Bereichs endet sie, geschützte Tage bleiben geschützt', () async {
      await db.startSmallView(ago(2), 7);
      await db.setSignsOn(false, today: today);
      expect((await db.prefs()).signsOn, isFalse);
      expect(await db.smallView(today), isNull);
      expect(await db.smallDays(), [ago(2), ago(1), today]);
      expect(await db.dismissedHints(today), contains(calmOpenKey));
      await db.setSignsOn(true, today: today);
      expect((await db.prefs()).signsOn, isTrue);
      expect(await db.smallView(today), isNull);
    });

    test('ohne laufende Ansicht ändert der Schalter nur sich selbst', () async {
      await db.setSignsOn(false, today: today);
      expect((await db.prefs()).signsOn, isFalse);
      expect(await db.dismissedHints(today), isEmpty);
    });

    test('nach Westen gereist: gestern liegt der Beginn in der Zukunft, sie startet trotzdem', () async {
      await db.startSmallView(nextDay(today), 3);
      expect(await db.smallView(today), isNull);
      await db.startSmallView(today, 3);
      expect((await db.smallView(today))!.fromDay, today);
      expect(await db.smallDays(), [today, nextDay(today), nextDay(nextDay(today))]);
    });

    // Dezember 2036, damit keine Zeile von heute dazwischenkommt
    String dec(int day) => '2036-12-$day';
    List<String> decs(int from, int to) => [for (var d = from; d <= to; d++) dec(d)];

    for (final ended in [true, false]) {
      test('Uhr zurück, ${ended ? 'beendet und ' : ''}neu gestartet: nie zwei an einem Tag', () async {
        await db.startSmallView(dec(10), 3);
        await db.startSmallView(dec(13), 3);
        // wieder der 12., die erste läuft noch einmal
        expect((await db.smallView(dec(12)))!.toDay, dec(12));
        if (ended) await db.stopSmallView(dec(12));
        await db.startSmallView(dec(12), 3);
        for (final day in decs(12, 14)) {
          expect((await db.smallView(day))!.toDay, dec(14), reason: day);
        }
        expect(await db.smallView(dec(15)), isNull);
        expect((await db.smallDays())..sort(), decs(10, 14));
        // vergangene Tage bleiben nach „Beenden“ geschützt
        await db.stopSmallView(dec(13));
        expect(await db.smallView(dec(13)), isNull);
        expect(await db.smallView(dec(14)), isNull);
        expect((await db.smallDays())..sort(), decs(10, 13));
      });
    }

    Future<void> overlapping() async {
      for (final (id, from, to) in [('a', 10, 14), ('b', 13, 15)]) {
        await db
            .into(db.smallViews)
            .insert(
              SmallViewsCompanion.insert(id: id, fromDay: dec(from), toDay: dec(to), updatedAt: DateTime(2036, 12, 10)),
            );
      }
    }

    test('liegen schon zwei übereinander, gilt die längere, „Beenden“ beendet beide', () async {
      await overlapping();
      expect((await db.smallView(dec(13)))!.toDay, dec(15));
      final stopped = (await db.stopSmallView(dec(13)))!;
      expect([for (final day in decs(13, 15)) await db.smallView(day)], everyElement(isNull));
      expect((await db.smallDays()).toSet(), {...decs(10, 13)});
      await db.resumeSmallView(stopped, dec(13));
      expect((await db.smallView(dec(13)))!.toDay, dec(15));
      expect((await db.smallDays()).toSet(), {...decs(10, 15)});
    });

    test('„Rückgängig“ nach dem Start holt auch die beendete andere zurück', () async {
      await overlapping();
      final (:id, :before, until: _) = await db.startSmallView(dec(13), 7);
      expect((await db.smallDays()).toSet(), {...decs(10, 19)});
      await db.undoSmallView(id, before);
      expect((await db.smallDays()).toSet(), {...decs(10, 15)});
      expect((await db.smallView(dec(15)))!.id, 'b');
    });

    test('auch das Ausschalten beendet beide', () async {
      await overlapping();
      await db.setSignsOn(false, today: dec(13));
      expect([for (final day in decs(13, 15)) await db.smallView(day)], everyElement(isNull));
      expect((await db.smallDays()).toSet(), {...decs(10, 13)});
    });

    test('nach ihrem Ende beendet, wird kein Tag nachträglich geschützt', () async {
      final (:id, before: _, until: _) = await db.startSmallView(ago(6), 3);
      await db.endSmallView(id, today);
      expect(await db.smallDays(), [ago(6), ago(5), ago(4)]);
    });

    test('vor ihrem Beginn beendet, bleibt keine Spur in der Zukunft', () async {
      final (:id, before: _, until: _) = await db.startSmallView(nextDay(today), 3);
      await db.endSmallView(id, today);
      expect(await db.smallDays(), isEmpty);
      expect(await db.traces(''), isEmpty);
    });

    test('„Rezept holen“ ist nur die Aufgabe zu einem vorhandenen Medikament', () async {
      final med = Med(
        id: 'm',
        name: 'Beispiel',
        dose: '',
        startDay: today,
        perIntake: 1,
        warnDays: 7,
        asNeeded: false,
        updatedAt: DateTime(2026),
      );
      expect(isOrder(orderTitle(med), [med]), isTrue);
      expect(isOrder(orderTitle(med), const []), isFalse);
      expect(isOrder('Lüften', [med]), isFalse);
      // die Reiseseite schreibt die Stärke dazu, wenn zwei gleich heißen
      expect(isOrder('Rezept holen: Beispiel 50 mg', [med.copyWith(dose: '50 mg')]), isTrue);
    });

    test('ihre Tage gelten nicht als liegen geblieben', () async {
      await db.saveTask(
        TasksCompanion(
          title: const Value('Lüften'),
          repeatKind: const Value(RepeatKind.daily),
          startDay: Value(ago(30)),
        ),
        [],
      );
      await sign(SignKind.left);
      await drive(3, [1, 2, 3, 4]);
      expect((await hint())!.text, contains('volle Tage, an denen wenig ging'));
      await db.startSmallView(ago(2), 1);
      expect(await hint(), isNull);
    });
  });

  test('Antworten im Abend-Check laden „Heute“ neu', () async {
    final own = await db.addOwnSign('Rückzug', ask: true, today: ago(5));
    final heard = expectLater(db.entries, emits(anything));
    await db.saveSignDays(ago(1), asked: [own], yes: {own});
    await heard.timeout(const Duration(seconds: 5));
  });

  test('kein Vorschlag lädt zum Absagen oder Absetzen ein', () {
    final ideas = [for (final lists in planIdeas.values) ...lists.values.expand((names) => names)];
    expect(ideas, containsAll(['Mir weniger vornehmen', 'Schlagzeilen lesen', 'Meine Praxis', 'Kaffee am Nachmittag']));
    expect(ideas.where((i) => RegExp('alkohol|termin|absetzen', caseSensitive: false).hasMatch(i)), isEmpty);
  });

  test('keine Benachrichtigung, keine Diagnosewörter', () {
    for (final dir in ['lib/notify', 'lib/calendar', 'lib/watch']) {
      for (final file in Directory(dir).listSync(recursive: true).whereType<File>()) {
        for (final name in ['noticeText', 'SignsHint', 'liveSigns', 'signLine', 'livePlanItems']) {
          expect(file.readAsStringSync(), isNot(contains(name)), reason: '${file.path}: $name');
        }
      }
    }
    final forbidden = RegExp(
      'depress|rückfall|risiko|warnung|warnzeichen|achtung|gefahr|schlimm|alkohol',
      caseSensitive: false,
    );
    for (final file in Directory('lib/features/signs').listSync().whereType<File>()) {
      expect(file.readAsStringSync(), isNot(contains(forbidden)), reason: file.path);
    }
  });
}
