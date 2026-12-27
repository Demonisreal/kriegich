import 'dart:convert';

import 'package:drift/drift.dart';

import '../features/today/today.dart' show calmOpenKey, daysBefore, nextDay, orderTitle;
import '../src/rust/api/signs.dart' show SignKind;
import 'db.dart';

const maxAsked = 3;

// der jüngste Tag einer Antwort, high nur für „Aufgedreht“
typedef LastAnswer = ({String? any, String? high});

// Tag der Antwort und was vorher da stand, für „Rückgängig“
typedef AskedBefore = ({String day, List<String> asked, List<SignDay> rows});

// was lief und ob die Aufgaben schon aufgeklappt waren
typedef Stopped = ({List<SmallView> views, bool open});

// die Aufgabe „Rezept holen“ bleibt auch in der kleineren Ansicht stehen und erinnert
bool isOrder(String title, Iterable<Med> meds) =>
    meds.any((m) => title == orderTitle(m) || title == orderTitle(m, dose: true));

extension SignsDb on AppDb {
  Future<List<Sign>> liveSigns() =>
      (select(signs)
            ..where((s) => s.deletedAt.isNull())
            ..orderBy([(s) => OrderingTerm.asc(s.id)]))
          .get();

  // geändert zählt es wieder erst ab heute, sonst käme der Hinweis direkt beim Einstellen
  Future<String> saveSign({String? id, required SignKind kind, int? bound, required int days, required String today}) =>
      transaction(() async {
        final written = SignsCompanion(
          kind: Value(kind),
          bound: Value(bound),
          days: Value(days),
          fromDay: Value(today),
          updatedAt: Value(DateTime.now()),
        );
        if (id != null) {
          await (update(signs)..where((s) => s.id.equals(id))).write(written);
          return id;
        }
        final fresh = newId();
        await into(signs).insert(written.copyWith(id: Value(fresh)));
        return fresh;
      });

  // toCompanion(false), sonst ließe drift das leere deletedAt weg und die Zeile bliebe gelöscht
  Future<void> restoreSign(Sign before) =>
      into(signs).insertOnConflictUpdate(before.copyWith(updatedAt: DateTime.now()).toCompanion(false));

  Future<void> deleteSign(String id) {
    final now = Value(DateTime.now());
    return (update(signs)..where((s) => s.id.equals(id))).write(SignsCompanion(deletedAt: now, updatedAt: now));
  }

  // false, wenn schon drei gefragt werden
  Future<bool> askSign(PlanItem own, {required bool on, required String today}) => transaction(() async {
    if (!on) {
      await deleteSign(own.id);
      return true;
    }
    final asked = (await liveSigns()).where((s) => s.kind == SignKind.own && s.id != own.id);
    if (asked.length >= maxAsked) return false;
    final earlier = await (select(signs)..where((s) => s.id.equals(own.id))).getSingleOrNull();
    await into(signs).insertOnConflictUpdate(
      SignsCompanion.insert(
        id: own.id,
        kind: SignKind.own,
        label: Value(own.body),
        days: earlier?.days ?? 4,
        fromDay: today,
        updatedAt: DateTime.now(),
        deletedAt: const Value(null),
      ),
    );
    return true;
  });

  Future<String> addOwnSign(String body, {required bool ask, required String today}) => transaction(() async {
    final id = await savePlanItem(stage: PlanStage.early, kind: PlanKind.sign, body: body);
    if (ask) {
      final own = await (select(planItems)..where((p) => p.id.equals(id))).getSingle();
      await askSign(own, on: true, today: today);
    }
    return id;
  });

  Future<void> renameOwnSign(String id, String body) => transaction(() async {
    await savePlanItem(id: id, stage: PlanStage.early, kind: PlanKind.sign, body: body);
    await (update(signs)..where((s) => s.id.equals(id))).write(
      SignsCompanion(label: Value(body.trim()), updatedAt: Value(DateTime.now())),
    );
  });

  Future<void> deleteOwnSign(String id) => transaction(() async {
    await deletePlanItem(id);
    await deleteSign(id);
  });

  Future<void> restoreOwnSign(String id, Sign? asked) => transaction(() async {
    await restorePlanItem(id);
    if (asked != null) await restoreSign(asked);
  });

  // vor fromDay gefragt, zählte die Antwort nicht
  Future<List<Sign>> askedSigns(String day) async => [
    for (final s in await liveSigns())
      if (s.kind == SignKind.own && s.fromDay.compareTo(day) <= 0) s,
  ];

  Future<List<SignDay>> signDaysFrom(String from) =>
      (select(signDays)..where((d) => d.deletedAt.isNull() & d.day.isBiggerOrEqualValue(from))).get();

  Future<List<SignDay>> signDaysOn(String day) =>
      (select(signDays)..where((d) => d.deletedAt.isNull() & d.day.equals(day))).get();

  // nicht angetippt heißt nein
  Future<AskedBefore> saveSignDays(String day, {required List<String> asked, required Set<String> yes}) =>
      transaction(() async {
        final rows = await signDaysOn(day);
        for (final id in asked) {
          await into(signDays).insertOnConflictUpdate(
            SignDaysCompanion.insert(
              signId: id,
              day: day,
              yes: yes.contains(id),
              updatedAt: DateTime.now(),
              deletedAt: const Value(null),
            ),
          );
        }
        return (day: day, asked: asked, rows: rows);
      });

  Future<void> restoreSignDays(AskedBefore before) => transaction(() async {
    final now = Value(DateTime.now());
    await (update(signDays)..where((d) => d.day.equals(before.day) & d.signId.isIn(before.asked))).write(
      SignDaysCompanion(deletedAt: now, updatedAt: now),
    );
    for (final row in before.rows) {
      await into(signDays).insertOnConflictUpdate(row.copyWith(updatedAt: now.value).toCompanion(false));
    }
  });

  Future<String> answerSigns(String day, List<String> signIds, SignAnswer answer) async {
    final id = newId();
    await into(signNotes).insert(
      SignNotesCompanion.insert(
        id: id,
        day: day,
        signIds: jsonEncode(signIds),
        answer: answer,
        updatedAt: DateTime.now(),
      ),
    );
    return id;
  }

  Future<void> undoAnswer(String id) {
    final now = Value(DateTime.now());
    return (update(signNotes)..where((n) => n.id.equals(id))).write(SignNotesCompanion(deletedAt: now, updatedAt: now));
  }

  Future<LastAnswer> lastAnswer() async {
    final notes =
        await (select(signNotes)
              ..where((n) => n.deletedAt.isNull())
              ..orderBy([(n) => OrderingTerm.desc(n.day)]))
            .get();
    // auch ein gelöschtes und neu gesetztes „Aufgedreht“ ist beantwortet
    final elevated = {
      for (final s in await (select(signs)..where((s) => s.kind.equalsValue(SignKind.elevated))).get()) s.id,
    };
    final high = notes.where((n) => (jsonDecode(n.signIds) as List).any(elevated.contains));
    return (any: notes.firstOrNull?.day, high: high.firstOrNull?.day);
  }

  // ändert sich mit jedem Eintrag vor heute, jedem Zeichen und jeder Antwort
  Future<String> signsStamp(String today) async {
    // die beiden ältesten Tabellen haben kein updated_at
    const stamps = {'completions': 'done_at', 'token_events': 'created_at'};
    final counts = [
      for (final MapEntry(key: table, value: tag) in traced.entries)
        'SELECT count(*) AS n, max(${switch (stamps[table]) {
          null => 'updated_at',
          final at => 'ifnull(deleted_at, $at)',
        }}) AS at FROM $table WHERE $tag < ?1',
      for (final table in ['signs', 'sign_notes', 'small_views', 'plan_items'])
        'SELECT count(*), max(updated_at) FROM $table',
      // traced lässt Nächte von der Uhr weg, die Regel rechnet sie mit
      for (final table in ['sleep', 'naps']) 'SELECT count(*), max(updated_at) FROM $table WHERE day < ?1',
    ];
    final row = await customSelect(
      "SELECT group_concat(n || ifnull(at, ''), ' ') AS stamp FROM (${counts.join(' UNION ALL ')})",
      variables: [Variable.withString(today)],
    ).getSingle();
    return row.read<String>('stamp');
  }

  Future<SmallView?> smallView(String today) async => (await _runningViews(today)).firstOrNull;

  // nach verstellter Uhr können zwei übereinander liegen, die längere steht vorn
  Future<List<SmallView>> _runningViews(String today) =>
      (select(smallViews)
            ..where(
              (v) =>
                  v.deletedAt.isNull() &
                  v.endedAt.isNull() &
                  v.fromDay.isSmallerOrEqualValue(today) &
                  v.toDay.isBiggerOrEqualValue(today),
            )
            ..orderBy([(v) => OrderingTerm.desc(v.toDay), (v) => OrderingTerm.asc(v.id)]))
          .get();

  // auch die noch kommenden Tage und der Tag des Beendens
  Future<List<String>> smallDays() async {
    final rows = await (select(smallViews)..where((v) => v.deletedAt.isNull())).get();
    return [
      for (final v in rows)
        for (var d = v.fromDay; d.compareTo(v.toDay) <= 0; d = nextDay(d)) d,
    ];
  }

  // läuft heute schon eine oder ist sie heute beendet worden, geht dieselbe Zeile weiter
  Future<({String id, List<SmallView> before, String until})> startSmallView(String today, int days) =>
      transaction(() async {
        final views =
            await (select(smallViews)
                  ..where((v) => v.deletedAt.isNull() & v.toDay.isBiggerOrEqualValue(today))
                  ..orderBy([(v) => OrderingTerm.asc(v.fromDay), (v) => OrderingTerm.asc(v.id)]))
                .get();
        final before = views.firstOrNull;
        for (final other in views.skip(1)) {
          if (other.endedAt == null) await endSmallView(other.id, today);
        }
        final until = daysBefore(today, 1 - days);
        final written = SmallViewsCompanion(
          // nach einer Reise nach Westen läge der alte Beginn in der Zukunft
          fromDay: Value(before == null || today.compareTo(before.fromDay) < 0 ? today : before.fromDay),
          toDay: Value(until),
          endedAt: const Value(null),
          updatedAt: Value(DateTime.now()),
        );
        if (before != null) {
          await (update(smallViews)..where((v) => v.id.equals(before.id))).write(written);
          return (id: before.id, before: views, until: until);
        }
        final id = newId();
        await into(smallViews).insert(written.copyWith(id: Value(id)));
        return (id: id, before: const <SmallView>[], until: until);
      });

  // kürzt nur, sonst schützte „Beenden“ auf einer alten Seite Tage nach ihrem Ende
  Future<void> endSmallView(String id, String today) => transaction(() async {
    final view = await (select(smallViews)..where((v) => v.id.equals(id))).getSingle();
    final now = DateTime.now();
    await (update(smallViews)..where((v) => v.id.equals(id))).write(
      SmallViewsCompanion(
        toDay: Value(today.compareTo(view.toDay) < 0 ? today : view.toDay),
        endedAt: Value(now),
        updatedAt: Value(now),
      ),
    );
  });

  // null, wenn heute keine läuft; der Tag bleibt geschützt, die Aufgaben stehen aber gleich wieder da
  Future<Stopped?> stopSmallView(String today) => transaction(() async {
    final views = await _runningViews(today);
    if (views.isEmpty) return null;
    final open = (await dismissedHints(today)).contains(calmOpenKey);
    for (final v in views) {
      await endSmallView(v.id, today);
    }
    await dismissHint(today, calmOpenKey);
    return (views: views, open: open);
  });

  // ausgeschaltet gäbe es kein „Beenden“ mehr
  Future<void> setSignsOn(bool on, {required String today}) => transaction(() async {
    await savePrefs(SettingsCompanion(signsOn: Value(on)));
    if (!on) await stopSmallView(today);
  });

  Future<void> resumeSmallView(Stopped before, String today) => transaction(() async {
    await restoreSmallViews(before.views);
    if (!before.open) await undoHint(today, calmOpenKey);
  });

  Future<void> undoSmallView(String id, List<SmallView> before) {
    if (before.isNotEmpty) return restoreSmallViews(before);
    final now = Value(DateTime.now());
    return (update(
      smallViews,
    )..where((v) => v.id.equals(id))).write(SmallViewsCompanion(deletedAt: now, updatedAt: now));
  }

  Future<void> restoreSmallViews(List<SmallView> before) => transaction(() async {
    for (final v in before) {
      await into(smallViews).insertOnConflictUpdate(v.copyWith(updatedAt: DateTime.now()).toCompanion(false));
    }
  });
}
