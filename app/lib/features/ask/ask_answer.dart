import 'package:drift/drift.dart';

import '../../calendar/calendar.dart' show appDayOf, dayStart;
import '../../data/ask.dart';
import '../../data/ask_texts.dart';
import '../../data/cabinet.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/medical_words.dart';
import '../../data/money.dart';
import '../../data/naps.dart';
import '../../data/plants.dart';
import '../../data/stash.dart';
import '../../data/trips.dart';
import '../../src/rust/api/ask.dart';
import '../../src/rust/api/motivation.dart';
import '../../src/rust/api/plants.dart' show PlantAct;
import '../../symbols.dart';
import '../cabinet/cabinet.dart' show cabinetLine;
import '../food/food.dart' show amountText;
import '../history/labels.dart' show hoursText;
import '../meds/med_editor_screen.dart' show pieceText;
import '../money/amounts.dart' show euros, nearDay;
import '../stash/stash.dart' show stashMeta, stashTitle;
import '../tasks/labels.dart' show clock, slotTitle;
import '../today/today.dart' show medWithDose;
import 'ask_labels.dart';

typedef AskLine = ({String title, String meta, Sym sym, AskPlace? place});

class AskAnswer {
  const AskAnswer(this.big, {this.small = '', this.notes = const [], this.lines = const [], this.button});

  final String big;
  final String small;
  final List<String> notes;
  final List<AskLine> lines;
  final AskTopic? button;
}

const _nothing = AskAnswer(nothingFound);

// at nur bei Geplantem, das vorbeigehen kann, ohne dass jemand da war
typedef _Trace = ({String day, DateTime? at, String name, AskTopic topic, AskPage page, String? id, String? from});

class Answerer {
  Answerer(this.db, this.now, this.prefs, this.today, {required this.meds, required this.touchy});

  static Future<Answerer> of(AppDb db, DateTime now) async {
    final today = await db.today();
    return Answerer(db, now, await db.prefs(), today, meds: await db.medsOn(today), touchy: await db.medicalWords());
  }

  final AppDb db;
  final DateTime now;
  final Setting prefs;
  final String today;
  final bool meds;
  final MedicalCheck touchy;
  // Rust rechnet Geld nach dem Kalender, nicht ab vier Uhr
  late final _date = calendarDay(now);

  bool _on(AskTopic topic) => topicOn(topic, prefs, meds: meds);

  Future<AskAnswer> answer(Asked ask) => switch ((ask.topic, ask.want)) {
    (final topic, AskWant.whereabouts) => Future.value(_whereabouts(topic)),
    (AskTopic.barber, _) => _barber(ask),
    (AskTopic.tasks, AskWant.last) => _task(ask),
    (AskTopic.tasks, _) => _done(ask.span!),
    (AskTopic.meals, AskWant.last) => _meal(ask),
    (AskTopic.meals, _) => _eaten(ask.span!),
    (AskTopic.stash, _) => _stash(),
    (AskTopic.shopping, _) => _shopping(),
    (AskTopic.purchases, _) => _bought(ask),
    (AskTopic.foodMoney, _) => _food(ask),
    (AskTopic.spending, _) => _spent(ask),
    (AskTopic.meds, _) when _onlyCabinet(ask) => _shelved(ask),
    (AskTopic.meds, AskWant.stock) => _stock(ask),
    (AskTopic.meds, AskWant.taken) => _taken(ask),
    (AskTopic.meds, _) => _lastDose(ask),
    (AskTopic.appointments, _) => _appt(),
    (AskTopic.sleep, _) => _slept(ask),
    (AskTopic.plants, _) => _watered(ask),
    (AskTopic.journeys, _) => _away(ask),
    (final topic, _) => Future.value(_whereabouts(topic)),
  };

  AskAnswer _whereabouts(AskTopic topic) =>
      AskAnswer('Das findest du unter „${pageName(pageOf(topic))}“.', button: topic);

  Set<String> _ids(Asked ask) => {for (final n in ask.names) ...n.ids};

  bool _named(Asked ask, String name) => ask.names.any((n) => n.text.toLowerCase() == name.trim().toLowerCase());

  bool _within(AskSpan? span, String day) =>
      span == null || day.compareTo(span.from) >= 0 && day.compareTo(span.to) <= 0;

  String _names(Asked ask) => ask.names.first.text;

  AskAnswer _last(Asked ask, List<_Trace> all, String what) {
    final traces = [
      for (final t in all)
        if (_within(ask.span, t.day)) t,
    ];
    final turns = askLastAndNext(
      traces: [for (final t in traces) AskTrace(day: t.day, apptMs: t.at?.millisecondsSinceEpoch)],
      today: today,
      nowMs: now.millisecondsSinceEpoch,
    );
    final past = [for (final i in turns.past) traces[i]];
    final next = turns.next == null ? null : traces[turns.next!];
    final coming = next == null ? null : '${_nextWord(next)} ist am ${nearDay(next.day, today)}.';
    final last = past.firstOrNull;
    if (last == null) {
      return coming == null ? _nothing : AskAnswer(coming, small: what, lines: [_line(next!)]);
    }
    final ago = askDaysAgo(topic: ask.topic, day: last.day, today: today);
    // „Friseur vorbereiten“ ist auch abgehakt noch kein Besuch, darum steht der Titel da
    final said = last.topic == AskTopic.tasks && last.name != what ? '„${last.name}“ abgehakt' : what;
    final small = [said, if (ago != null) agoText(ago)].join(', ');
    final lines = [for (final t in past) _line(t), if (next != null) _line(next)];
    final notes = [?coming];
    if (last.at != null) {
      final word = last.page == AskPage.appts ? 'Dein Termin' : 'Dein Weg';
      return AskAnswer('$word „${last.name}“ war am ${nearDay(last.day, today)}.', notes: notes, lines: lines);
    }
    final big = switch (last.from) {
      final from? when from != last.day => capital(daysText(from, last.day, today)),
      _ => 'Am ${weekdayText(last.day, today)}',
    };
    return AskAnswer('$big.', small: small, notes: notes, lines: lines);
  }

  String _nextWord(_Trace t) => t.page == AskPage.appts ? 'Der nächste' : 'Das nächste Mal';

  AskLine _line(_Trace t) => (
    title: '${areaName(t.topic)}, ${nearDay(t.day, today)}',
    meta: t.name,
    sym: areaSym(t.topic),
    place: (page: t.page, id: t.id, day: t.day),
  );

  Future<AskAnswer> _barber(Asked ask) async {
    final word = RegExp('fris(eu|ö)r|haare schneiden', caseSensitive: false);
    final call = RegExp(
      'anruf|telefon|absag|verschieb|verleg|vereinbar|ausmach|buchen|termin.* (machen|holen)|nummer|schreib|nachricht|'
      'mail|(?<!be)such|find|meld|reservier|eintrag|bestätig|planen|frag|erinner|überleg|geld|gutschein',
      caseSensitive: false,
    );
    bool cut(String title) => word.hasMatch(title) && !call.hasMatch(title);
    final tasks = {
      for (final t in await db.liveTasks())
        if (cut(t.title)) t.id: t.title,
    };
    return _last(ask, [
      if (prefs.barberDay case final day? when _on(AskTopic.bath))
        (day: day, at: null, name: 'Friseur', topic: AskTopic.bath, page: AskPage.bath, id: null, from: null),
      for (final c in await _completions(tasks.keys)) _tick(c, tasks[c.taskId]!),
      if (_on(AskTopic.appointments))
        for (final a in await db.liveAppointments())
          if (cut(a.title)) _booked(a),
    ], 'Friseur');
  }

  _Trace _booked(Appointment a) => (
    day: appDayOf(a.at, prefs.dayStartMin),
    at: a.at,
    name: a.title,
    topic: AskTopic.appointments,
    page: AskPage.appts,
    id: a.id,
    from: null,
  );

  _Trace _tick(Completion c, String title) =>
      (day: c.localDay, at: null, name: title, topic: AskTopic.tasks, page: AskPage.day, id: null, from: null);

  Future<List<Completion>> _completions(Iterable<String> tasks) =>
      (db.select(db.completions)..where((c) => c.deletedAt.isNull() & c.taskId.isIn(tasks))).get();

  Future<AskAnswer> _task(Asked ask) async =>
      _last(ask, [for (final c in await _completions(_ids(ask))) _tick(c, _names(ask))], _names(ask));

  Future<AskAnswer> _done(AskSpan span) async {
    final tasks = {
      for (final t in await db.liveTasks())
        if (!delicateTask(t, touchy)) t.id: t.title,
    };
    final ticks =
        await (db.select(db.completions)
              ..where((c) => c.deletedAt.isNull() & c.localDay.isBetweenValues(span.from, span.to))
              ..orderBy([(c) => OrderingTerm.desc(c.localDay), (c) => OrderingTerm.desc(c.doneAt)]))
            .get();
    final byTask = <String, List<Completion>>{};
    for (final c in ticks) {
      if (tasks[c.taskId] case final title?) (byTask[title] ??= []).add(c);
    }
    const left = ['Gesundheit und Therapie sind nicht dabei.'];
    if (byTask.isEmpty) return const AskAnswer(nothingFound, notes: left);
    final sum = byTask.values.fold(0, (n, own) => n + own.length);
    return AskAnswer(
      sum == 1 ? 'Eine Sache geschafft.' : '$sum\u00a0Sachen geschafft.',
      small: capital(spanText(span, today)),
      notes: left,
      lines: [
        for (final MapEntry(key: title, value: own) in byTask.entries)
          (
            title: title,
            meta: own.length == 1
                ? weekdayText(own.first.localDay, today)
                : '${own.length}-mal, zuletzt ${nearDay(own.first.localDay, today)}',
            sym: Sym.tasks,
            place: (page: AskPage.day, id: null, day: own.first.localDay),
          ),
      ],
    );
  }

  Future<AskAnswer> _meal(Asked ask) async {
    final ids = _ids(ask);
    _Trace trace(String day, String name, AskTopic topic) =>
        (day: day, at: null, name: name, topic: topic, page: pageOf(topic), id: null, from: null);
    return _last(ask, [
      for (final m in await db.liveMeals())
        if (ids.contains(m.dishId) || _named(ask, m.name)) trace(m.day, m.name, AskTopic.meals),
      if (_on(AskTopic.calories))
        for (final p in await (db.select(db.pots)..where((p) => p.deletedAt.isNull())).get())
          if (ids.contains(p.dishId) || _named(ask, p.name)) trace(p.day, p.name, AskTopic.calories),
    ], _names(ask));
  }

  Future<AskAnswer> _eaten(AskSpan span) async {
    final all = await db.liveMeals();
    final meals = all.where((m) => _within(span, m.day)).toList().reversed.toList();
    if (meals.isEmpty) {
      return AskAnswer(nothingFound, notes: _since('Einträge gibt es', all.firstOrNull?.day, span, today));
    }
    final names = {for (final m in meals.reversed) m.name};
    return AskAnswer(
      names.length > 3 ? '${meals.length}\u00a0Mahlzeiten.' : '${_and(names)}.',
      small: capital(spanText(span, today)),
      lines: [
        for (final m in meals)
          (
            title: m.name,
            meta: weekdayText(m.day, today),
            sym: Sym.cutlery,
            place: (page: AskPage.eaten, id: null, day: m.day),
          ),
      ],
    );
  }

  String _and(Iterable<String> names) =>
      names.length < 2 ? names.join() : '${names.take(names.length - 1).join(', ')} und ${names.last}';

  // nur, wenn es mitten im gefragten Zeitraum oder erst danach losging
  List<String> _since(String what, String? first, AskSpan span, String today) => [
    if (first != null && first.compareTo(span.from) > 0) '$what seit dem ${nearDay(first, today)}.',
  ];

  Future<AskAnswer> _stash() async {
    final all = await db.stashed();
    if (all.isEmpty) return const AskAnswer('Im Vorrat steht gerade nichts.', button: AskTopic.stash);
    return AskAnswer(
      all.length == 1 ? 'Eine Sache ist noch da.' : '${all.length}\u00a0Sachen sind noch da.',
      small: 'Vorrat, das Älteste zuerst',
      lines: [
        for (final s in all)
          (
            title: stashTitle(s),
            meta: stashMeta(s, today),
            sym: Sym.fridge,
            place: (page: AskPage.stash, id: null, day: null),
          ),
      ],
    );
  }

  Future<AskAnswer> _shopping() async {
    final open = [
      for (final (item, grocery) in await db.shoppingList())
        if (item.doneAt == null) (item, grocery),
    ];
    if (open.isEmpty) return const AskAnswer('Auf der Einkaufsliste steht nichts.', button: AskTopic.shopping);
    return AskAnswer(
      open.length == 1 ? 'Eine Sache steht drauf.' : '${open.length}\u00a0Sachen stehen drauf.',
      small: 'Einkaufsliste',
      lines: [
        for (final (item, grocery) in open)
          (
            title: grocery.name,
            meta: amountText(item.amount, item.unit),
            sym: Sym.cart,
            place: (page: AskPage.shopping, id: null, day: null),
          ),
      ],
    );
  }

  Future<AskAnswer> _bought(Asked ask) async {
    final rows = await (db.select(db.purchases).join([
      leftOuterJoin(db.receiptLines, db.receiptLines.id.equalsExp(db.purchases.lineId)),
      leftOuterJoin(db.receipts, db.receipts.id.equalsExp(db.receiptLines.receiptId) & db.receipts.deletedAt.isNull()),
    ])..where(db.purchases.deletedAt.isNull() & db.purchases.groceryId.isIn(_ids(ask)))).get();
    return _last(ask, [
      for (final r in rows)
        if (_on(AskTopic.shops) ? r.readTableOrNull(db.receipts) : null case final bill?)
          (
            day: r.readTable(db.purchases).day,
            at: null,
            name: touchy(bill.shop) ? _names(ask) : bill.shop,
            topic: AskTopic.shops,
            page: AskPage.receipt,
            id: bill.id,
            from: null,
          )
        else
          (
            day: r.readTable(db.purchases).day,
            at: null,
            name: _names(ask),
            topic: AskTopic.purchases,
            page: AskPage.home,
            id: null,
            from: null,
          ),
    ], _names(ask));
  }

  String _sources(int receipts, int expenses) => [
    if (receipts > 0) '$receipts\u00a0${receipts == 1 ? 'Bon' : 'Bons'}',
    if (expenses > 0) '$expenses\u00a0${expenses == 1 ? 'Ausgabe' : 'Ausgaben'}',
  ].join(' und ');

  // die Summe darüber zählt alles, was heikel klingt, steht nur zusammen da
  List<AskLine> _spends(Iterable<Spent> all) {
    final hot = all.where((s) => touchy(s.what));
    return [
      for (final s in all)
        if (!touchy(s.what))
          (
            title: '${s.receipt ? 'Bon' : 'Ausgabe'}, ${nearDay(s.day, _date)}',
            meta: [if (s.what.isNotEmpty) s.what, euros(s.cents)].join(', '),
            sym: Sym.bill,
            place: (page: s.receipt ? AskPage.receipt : AskPage.money, id: s.receipt ? s.id : null, day: s.day),
          ),
      if (hot.isNotEmpty)
        (
          title: 'Weitere Ausgaben',
          meta: euros(hot.fold(0, (sum, s) => sum + s.cents)),
          sym: Sym.bill,
          place: (page: AskPage.money, id: null, day: null),
        ),
    ];
  }

  Future<AskAnswer> _food(Asked ask) async {
    final span = ask.span!;
    final all = await db.spentFrom('');
    final asked = all.where((s) => _within(span, s.day)).toList();
    final receipts = [
      for (final s in asked)
        if (s.receipt) s.id,
    ];
    final lines = await (db.select(db.receiptLines).join([
      leftOuterJoin(db.groceries, db.groceries.id.equalsExp(db.receiptLines.groceryId)),
    ])..where(db.receiptLines.deletedAt.isNull() & db.receiptLines.receiptId.isIn(receipts))).get();
    final bills = <String, List<AskBillLine>>{};
    for (final r in lines) {
      final l = r.readTable(db.receiptLines);
      final kind = r.readTableOrNull(db.groceries)?.kind;
      (bills[l.receiptId] ??= []).add(
        AskBillLine(
          position: l.position,
          kind: l.kind,
          food: kind == null ? null : kind == GroceryKind.food,
          cents: l.cents,
          forLine: l.forLine,
        ),
      );
    }
    AskFoodSpent sum(Iterable<Spent> of) => askFoodSpent(
      bills: [
        for (final s in of)
          if (s.receipt) bills[s.id] ?? const [],
      ],
      expenses: [
        for (final s in of)
          if (!s.receipt) AskExpense(what: s.what, cents: s.cents),
      ],
    );
    final spent = sum(asked);
    final unsorted = askAboutEuros(cents: spent.unsorted);
    final notes = [
      if (unsorted > 0) '$unsorted\u00a0€ auf Bons konnte ich nicht zuordnen.',
      ..._since(
        all.lastOrNull?.receipt ?? false ? 'Bons gibt es bei dir' : 'Einträge gibt es',
        all.lastOrNull?.day,
        span,
        _date,
      ),
    ];
    final button = ask.compared ? AskTopic.money : null;
    if (spent.receipts + spent.expenses == 0) return AskAnswer(nothingFound, notes: notes, button: button);
    return AskAnswer(
      'Etwa ${askAboutEuros(cents: spent.cents)}\u00a0€.',
      small: 'Lebensmittel ${spanText(span, _date)}, ${_sources(spent.receipts, spent.expenses)}',
      notes: notes,
      lines: _spends([
        for (final s in asked)
          if (sum([s]) case final own when own.receipts + own.expenses > 0) s,
      ]),
      button: button,
    );
  }

  Future<AskAnswer> _spent(Asked ask) async {
    final span = ask.span!;
    final all = await db.spentFrom('');
    final asked = all.where((s) => _within(span, s.day)).toList();
    final notes = _since('Einträge gibt es', all.lastOrNull?.day, span, _date);
    final button = ask.compared ? AskTopic.money : null;
    if (asked.isEmpty) return AskAnswer(nothingFound, notes: notes, button: button);
    final receipts = asked.where((s) => s.receipt).length;
    final cents = asked.fold(0, (sum, s) => sum + s.cents);
    return AskAnswer(
      'Etwa ${askAboutEuros(cents: cents)}\u00a0€.',
      small: '${capital(spanText(span, _date))}, ${_sources(receipts, asked.length - receipts)}',
      notes: notes,
      lines: _spends(asked),
      button: button,
    );
  }

  AskLine _med(Med m, String meta) =>
      (title: medWithDose(m), meta: meta, sym: Sym.pill, place: (page: AskPage.meds, id: m.id, day: null));

  // ohne eigenen Zweig gälte die Frage allen Medikamenten
  bool _onlyCabinet(Asked ask) {
    final ids = _ids(ask);
    return ids.isNotEmpty && ids.every((id) => id.startsWith(cabinetId));
  }

  Future<AskAnswer> _shelved(Asked ask) async {
    final ids = _ids(ask);
    final advice = ask.want != AskWant.stock && ask.want != AskWant.taken;
    return AskAnswer(
      advice ? noAdvice : 'Das steht nur in deiner Hausapotheke.',
      lines: [
        for (final c in await db.liveCabinet())
          if (ids.contains(shelfId(c)))
            (
              title: c.name,
              meta: ['Hausapotheke', c.missing ? 'Fehlt' : cabinetLine(c)].where((part) => part.isNotEmpty).join(' · '),
              sym: Sym.plaster,
              place: (page: AskPage.cabinet, id: null, day: null),
            ),
      ],
    );
  }

  Future<AskAnswer> _stock(Asked ask) async {
    final ids = _ids(ask);
    final live = [
      for (final m in await db.liveMeds())
        if (ids.isEmpty ? !m.asNeeded : ids.contains(m.id)) m,
    ];
    if (live.isEmpty) {
      return AskAnswer(ids.isEmpty ? nothingFound : 'Das ist bei dir abgesetzt.', button: AskTopic.meds);
    }
    final facts = {for (final f in await db.medFacts()) f.id: f};
    final texts = [for (final m in live) await _stockText(facts[m.id]!)];
    if (texts.every((t) => t == null)) {
      return const AskAnswer('Das weiß ich nicht, die Packung ist noch nicht gezählt.', button: AskTopic.meds);
    }
    if (live.length == 1) {
      return AskAnswer(texts.first!, small: medWithDose(live.first), lines: [_med(live.first, 'Medikamente')]);
    }
    return AskAnswer(
      'So viel ist noch da.',
      small: '${live.length}\u00a0Medikamente',
      lines: [for (final (i, m) in live.indexed) _med(m, texts[i] ?? 'Noch nicht gezählt.')],
    );
  }

  Future<String?> _stockText(MedFacts med) async {
    final nowMs = now.millisecondsSinceEpoch;
    final rest = await stock(med: med, nowMs: nowMs, day: today);
    final left = rest?.left ?? await piecesLeft(med: med, nowMs: nowMs);
    if (left == null) return null;
    if (left <= 0) return 'Nach deiner Zählung ist nichts mehr da.';
    return switch (rest?.daysLeft) {
      null => 'Noch ${pieceText(left)}.',
      0 => 'Noch ${pieceText(left)}, reicht keinen ganzen Tag mehr.',
      1 => 'Noch ${pieceText(left)}, reicht etwa 1\u00a0Tag.',
      final days => 'Noch ${pieceText(left)}, reicht etwa $days\u00a0Tage.',
    };
  }

  Future<AskAnswer> _taken(Asked ask) async {
    final (ids, day) = (_ids(ask), ask.span!.from);
    final facts = {for (final f in await db.medFacts()) f.id: f};
    final open = <int>{};
    final lines = <AskLine>[];
    var entered = 0;
    for (final m in await db.select(db.meds).get()) {
      if (ids.isNotEmpty && !ids.contains(m.id)) continue;
      final f = facts[m.id];
      if (f == null || m.startDay.compareTo(day) > 0 || (m.deletedDay ?? '9999').compareTo(day) <= 0) continue;
      final taken = f.intakes.where((t) => t.day == day).toList()..sort((a, b) => a.takenAtMs.compareTo(b.takenAtMs));
      final slots = m.asNeeded ? const <int>[] : openSlots(med: f, day: day, dayStartMin: prefs.dayStartMin);
      entered += taken.length;
      open.addAll(slots);
      if (m.asNeeded && taken.isEmpty && ids.isEmpty) continue;
      lines.add(
        _med(
          m,
          [
            for (final t in taken) m.asNeeded ? 'Eingetragen' : '${slotTitle(t.slotMin)} eingetragen',
            for (final slot in slots) '${slotTitle(slot)} noch nicht eingetragen',
            if (taken.isEmpty && slots.isEmpty) 'Nichts eingetragen',
          ].join(', '),
        ),
      );
    }
    if (lines.isEmpty) return const AskAnswer(nothingFound, button: AskTopic.meds);
    final late = open.toList()..sort();
    return AskAnswer(
      switch (late) {
        [] when entered == 0 => 'Dafür ist nichts eingetragen.',
        [] => 'Es ist alles eingetragen.',
        [final slot] => '${slotTitle(slot)} ist noch nicht eingetragen.',
        _ => '${_and(late.map(slotTitle))} sind noch nicht eingetragen.',
      },
      small: capital(spanText(ask.span!, today)),
      lines: lines,
    );
  }

  Future<AskAnswer> _lastDose(Asked ask) async {
    final ids = _ids(ask);
    final newest =
        await (db.select(db.intakes).join([innerJoin(db.meds, db.meds.id.equalsExp(db.intakes.medId))])
              ..where(db.intakes.deletedAt.isNull() & (ids.isEmpty ? const Constant(true) : db.intakes.medId.isIn(ids)))
              ..orderBy([OrderingTerm.desc(db.intakes.localDay), OrderingTerm.desc(db.intakes.takenAt)])
              ..limit(1))
            .getSingleOrNull();
    if (newest == null) return const AskAnswer(noAdvice);
    final t = newest.readTable(db.intakes);
    final at = t.takenAt.toLocal();
    final time = t.timeKnown ? ', ${clock(at.hour * 60 + at.minute)}' : '';
    return AskAnswer(
      noAdvice,
      lines: [_med(newest.readTable(db.meds), 'Zuletzt eingetragen: ${nearDay(t.localDay, today)}$time')],
    );
  }

  Future<AskAnswer> _appt() async {
    final notes = [
      if (prefs.calendarOn && prefs.readCalendarIds != '[]') 'Deinen Handy-Kalender kenne ich hier noch nicht.',
    ];
    final away = _on(AskTopic.leaving) ? await db.journeyTrips() : const <String>{};
    final coming = [
      for (final a in await db.liveAppointments())
        if (a.at.isAfter(now)) (at: a.at, name: delicateAppt(a, touchy) ? 'Ein Termin' : a.title, page: AskPage.appts),
      if (_on(AskTopic.leaving))
        for (final t in await db.tripsAfter(now))
          if (t.appointmentId == null && !away.contains(t.id))
            (at: t.at, name: touchy(t.title) ? 'Ein Termin' : t.title, page: AskPage.trips),
    ]..sort((a, b) => a.at.compareTo(b.at));
    if (coming.isEmpty) return AskAnswer('Bei mir steht kein Termin.', notes: notes);
    final next = coming.first;
    final at = next.at.toLocal();
    final day = calendarDay(at);
    return AskAnswer(
      'Am ${weekdayText(day, today)} um ${clock(at.hour * 60 + at.minute)}.',
      small: next.name,
      notes: notes,
      lines: [
        (
          title: '${next.page == AskPage.appts ? 'Termine' : 'Losgehen'}, ${nearDay(day, today)}',
          meta: next.name,
          sym: next.page == AskPage.appts ? Sym.appt : Sym.door,
          place: (page: next.page, id: null, day: null),
        ),
      ],
    );
  }

  Future<AskAnswer> _slept(Asked ask) async {
    final span = ask.span!;
    final slept = await db.sleptBetween(span.from, span.to);
    final button = ask.compared ? AskTopic.history : null;
    if (slept.isEmpty) return AskAnswer(nothingFound, button: button);
    AskLine line(SleptDay s) => (
      title: 'Schlaf, ${nearDay(s.day, today)}',
      meta: 'Etwa ${hoursText(s.minutes)}',
      sym: Sym.bed,
      place: (page: AskPage.sleep, id: null, day: s.day),
    );
    if (slept.length > 1) {
      return AskAnswer(
        '${slept.length}\u00a0Nächte.',
        small: capital(spanText(span, today)),
        lines: [for (final s in slept.reversed) line(s)],
        button: button,
      );
    }
    final s = slept.single;
    return AskAnswer(
      'Etwa ${hoursText(s.minutes)}.',
      small: '${s.night == null ? 'Nur Nickerchen am' : 'Die Nacht zum'} ${weekdayText(s.day, today)}',
      notes: [if (s.night != null && s.napped > 0) 'Davon ${hoursText(s.napped)} Nickerchen.'],
      lines: [line(s)],
      button: button,
    );
  }

  Future<AskAnswer> _watered(Asked ask) async {
    final ids = _ids(ask);
    return _last(ask, [
      for (final e in await db.plantEvents())
        if (e.what == PlantAct.watered && ids.contains(e.plantId))
          (
            day: e.day,
            at: null,
            name: 'Gegossen',
            topic: AskTopic.plants,
            page: AskPage.plants,
            id: e.plantId,
            from: null,
          ),
    ], _names(ask));
  }

  Future<AskAnswer> _away(Asked ask) async {
    final ids = _ids(ask);
    final away = await db.journeyTrips();
    return _last(ask, [
      if (prefs.journeyOn)
        for (final j in await db.liveJourneys())
          // eine geleerte Reise trägt keinen echten Tag
          if (ids.contains(j.id) && j.startDay != '1970-01-01') _journey(j),
      if (_on(AskTopic.leaving))
        for (final t in await db.tripsAfter(DateTime.utc(1970)))
          if ((ids.contains(t.id) || ids.contains(t.wayId)) && !away.contains(t.id))
            (
              day: appDayOf(t.at, prefs.dayStartMin),
              at: t.at,
              name: _names(ask),
              topic: AskTopic.leaving,
              page: AskPage.trips,
              id: null,
              from: null,
            ),
    ], _names(ask));
  }

  _Trace _journey(Journey j) {
    final begun = j.startDay.compareTo(today) <= 0;
    return (
      day: !begun
          ? j.startDay
          : j.endDay.compareTo(today) > 0
          ? today
          : j.endDay,
      at: begun ? null : dayStart(j.startDay, j.leaveMin ?? prefs.dayStartMin),
      name: j.place,
      topic: AskTopic.journeys,
      page: AskPage.journey,
      id: j.id,
      from: begun ? j.startDay : null,
    );
  }
}
