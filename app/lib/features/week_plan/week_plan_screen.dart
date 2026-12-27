import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../calendar/day_load.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../data/signs.dart';
import '../../data/week_plan.dart';
import '../../recipe/recipe_site.dart' show WebRecipes;
import '../../src/rust/api/food.dart';
import '../../src/rust/api/household.dart';
import '../../src/rust/api/week.dart';
import '../../theme.dart';
import '../account/server_scope.dart';
import '../food/dish_editor.dart';
import '../food/food.dart';
import '../household/household_screen.dart';
import '../household/rooms.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../signs/small_view.dart' show smallHeading;
import '../shell/suggestions.dart';
import '../tasks/labels.dart' show choreLine, dayShort;
import '../tasks/task_sym.dart';
import '../today/today.dart';
import '../today/track.dart';
import '../visit/visit.dart' show newDayNote;
import 'week_plan.dart';
import 'week_row_sheet.dart';

const notApplied = 'Das ließ sich nicht speichern. Es wurde nichts geändert.';
const noCalendar = 'Ohne Kalender rechne ich mit freien Tagen.';

typedef _Stand = ({
  Setting prefs,
  String day,
  bool accepted,
  int? drive,
  List<Task> chores,
  Map<String, String> rooms,
  List<Chore> facts,
  List<Dish> dishes,
  // ohne die, die Mika nie isst
  List<Dish> fits,
  List<Meal> meals,
  List<(WeekItem, Task)> items,
  List<(PlanDay, Dish)> planned,
  List<Completion> ticks,
  List<DishList> unlisted,
  // Tage der kleineren Ansicht, dort schlägt er nichts vor
  Set<String> small,
});

// item oder plan heißt: steht schon in der Datenbank
class _Row {
  const _Row({required this.day, this.task, this.dish, this.item, this.plan, this.entry, this.done = false});

  final String day;
  final Task? task;
  final Dish? dish;
  final WeekItem? item;
  final PlanDay? plan;
  final WeekEntry? entry;
  final bool done;

  String get title => task?.title ?? dish!.name;
}

class WeekPlanScreen extends StatefulWidget {
  const WeekPlanScreen({
    super.key,
    required this.db,
    required this.live,
    required this.calendars,
    required this.onAreas,
  });

  final AppDb db;
  final ValueListenable<Today?> live;
  final Calendars calendars;
  final VoidCallback onAreas;

  @override
  State<WeekPlanScreen> createState() => _WeekPlanScreenState();
}

class _WeekPlanScreenState extends State<WeekPlanScreen> {
  _Stand? _stand;
  // null heißt: Kalender nicht lesbar
  DayLoad? _busyDays;
  FoodIdeas? _food;
  RoomIdeas? _rooms;
  // Vorschlag, noch nicht übernommen
  List<WeekEntry> _draft = const [];
  // eigene Gerichte daraus, gespeichert werden sie erst mit „Übernehmen“
  final _made = <Dish>[];
  String _from = '';
  String _to = '';
  bool _touched = false;
  Load? _picked;
  bool _offerChores = false;
  bool _failed = false;
  bool _notApplied = false;
  bool _busy = false;
  int _loads = 0;
  bool _reread = false;
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final List<StreamSubscription<void>> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = [
      for (final stream in [db.changes, db.entries, db.foodChanges]) stream.listen((_) => _load()),
    ];
    _life = AppLifecycleListener(onResume: () => _load(calendar: true));
    _load(calendar: true);
  }

  @override
  void dispose() {
    for (final c in _changes) {
      c.cancel();
    }
    _life.dispose();
    super.dispose();
  }

  Load _loadOf(_Stand stand) =>
      _picked ?? (stand.drive == null ? stand.prefs.weekLoad : null) ?? loadFrom(drive: stand.drive);

  Future<void> _load({bool calendar = false}) async {
    final mine = ++_loads;
    // bleibt stehen, bis ein Laden wirklich durchkommt
    _reread |= calendar;
    try {
      final food = _food ?? await loadFoodIdeas();
      final rooms = _rooms ?? await loadRoomIdeas();
      final stand = await db.transaction(() async {
        final prefs = await db.prefs();
        final day = await db.today();
        final to = weekEnd(day);
        final from = daysBefore(to, 6);
        final chores = [
          if (prefs.householdOn)
            for (final t in await db.liveTasks())
              if (t.roomId != null) t,
        ];
        final ticks = await db.liveCompletions();
        final days = <String, List<String>>{};
        for (final c in ticks) {
          days.putIfAbsent(c.taskId, () => []).add(c.localDay);
        }
        final moods = await db.moodsBetween(daysBefore(day, 7), day);
        final accepted = await db.weekAccepted(to);
        final meals = prefs.foodOn ? await db.liveMeals() : const <Meal>[];
        return (
          prefs: prefs,
          day: day,
          accepted: accepted,
          drive: [for (final m in moods) ?m.drive].lastOrNull,
          chores: chores,
          rooms: {for (final r in await db.liveRooms()) r.id: r.name},
          facts: [
            for (final t in chores)
              Chore(id: t.id, every: t.everyN, minutes: t.minutes, start: t.startDay, done: days[t.id] ?? const []),
          ],
          dishes: prefs.foodOn ? await db.liveDishes() : const <Dish>[],
          fits: prefs.foodOn ? await db.dishesToSuggest() : const <Dish>[],
          meals: meals,
          items: prefs.householdOn ? await db.weekItemsBetween(from, to) : const <(WeekItem, Task)>[],
          planned: prefs.foodOn ? await db.planBetween(from, to) : const <(PlanDay, Dish)>[],
          ticks: ticks,
          unlisted: [
            if (accepted && prefs.foodOn)
              // sonntags läuft schon die neue Woche, der Tag selbst gehört noch zur alten
              for (final l in await db.unlisted(day.compareTo(from) < 0 ? from : day, to))
                if (!meals.any((m) => m.day == l.row.day && m.dishId == l.dish.id)) l,
          ],
          small: {...await db.smallDays()},
        );
      });
      final to = weekEnd(stand.day);
      final reread = _reread || to != _to;
      final busy = reread ? await dayLoad(db, widget.calendars, stand.prefs, daysBefore(to, 6), to) : _busyDays;
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _food = food;
        _rooms = rooms;
        // die Chips bleiben stehen, auch wenn der erste schon eingetragen ist
        _offerChores |= stand.prefs.householdOn && stand.chores.isEmpty;
        // was für gestern gelegt war, wäre sonst unsichtbar noch dabei
        if (stand.day != _stand?.day) _touched = false;
        if (reread) _reread = false;
        _stand = stand;
        _busyDays = busy;
        _to = to;
        _propose(stand);
      });
    } catch (e) {
      logCause('Woche nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  void _propose(_Stand stand) {
    final load = _loadOf(stand);
    final plan = weekPlan(
      ask: WeekAsk(
        today: stand.day,
        quiet: widget.live.value?.standing?.quietToday ?? false,
        load: load,
        free: stand.prefs.weekFree,
        busy: _busyDays?.busy ?? const [],
        chores: stand.facts,
        dishes: [for (final d in _wishes(stand, load)) d.id],
        planned: [for (final (row, _) in stand.planned) row.day],
        small: [...stand.small],
      ),
    );
    _from = plan.from;
    if (stand.accepted) {
      _draft = const [];
      _touched = false;
    } else if (!_touched) {
      _draft = plan.entries;
    } else {
      // was inzwischen gelöscht wurde, fällt heraus, der Rest bleibt, wie Mika ihn gelegt hat
      _draft = [
        for (final e in _draft)
          if (e.day.compareTo(_from) >= 0 && !stand.small.contains(e.day))
            if (stand.chores.any((t) => t.id == e.chore) || _dishes(stand).any((d) => d.id == e.dish)) e,
      ];
    }
  }

  List<Dish> _dishes(_Stand stand) => [...stand.dishes, ..._made];

  List<Dish> _wishes(_Stand stand, Load load) => [
    for (final s in suggest(
      dishes: [for (final d in stand.fits) dishFact(d)],
      meals: [for (final m in stand.meals) mealFact(m)],
      plan: [for (final (row, _) in stand.planned) DishDay(day: row.day, dishId: row.dishId)],
      today: stand.day,
      maxEffort: load == Load.little ? Effort.quick : Effort.cook,
    ))
      stand.dishes.firstWhere((d) => d.id == s.dishId),
  ];

  List<_Row> _rowsOn(_Stand stand, String day) {
    final rows = [
      for (final (item, task) in stand.items)
        if (item.day == day) _Row(day: day, task: task, item: item, done: stand.ticks.any((c) => settles(c, item))),
      for (final e in _draft)
        if (e.day == day)
          if (stand.chores.where((t) => t.id == e.chore).firstOrNull case final task?)
            _Row(day: day, task: task, entry: e),
      for (final (plan, dish) in stand.planned)
        if (plan.day == day)
          _Row(day: day, dish: dish, plan: plan, done: stand.meals.any((m) => m.day == day && m.dishId == dish.id)),
      for (final e in _draft)
        if (e.day == day)
          if (_dishes(stand).where((d) => d.id == e.dish).firstOrNull case final dish?)
            _Row(day: day, dish: dish, entry: e),
    ];
    // vergangene Tage zeigen nur, was geschafft ist
    return day.compareTo(stand.day) < 0
        ? [
            for (final r in rows)
              if (r.done) r,
          ]
        : rows;
  }

  Future<void> _undo(Future<void> Function() back) async {
    try {
      await back();
    } catch (e) {
      logCause('Woche nicht zurückgenommen', e);
      if (mounted) snack(context, notSaved);
    }
  }

  void _pick(Load load) {
    // das Rückgängig der letzten Änderung passt nicht mehr zum neuen Vorschlag
    if (_touched) ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() {
      _picked = load;
      _touched = false;
      _propose(_stand!);
    });
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(weekPlanOn: Value(on)));
      await _load();
    } catch (e) {
      logCause('Woche nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _rest(int day) async {
    final was = _stand!.prefs.weekFree;
    if (was == day) return;
    _touched = false;
    try {
      await db.savePrefs(SettingsCompanion(weekFree: Value(day)));
    } catch (e) {
      logCause('Ruhetag nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
      return;
    }
    if (!mounted) return;
    snack(
      context,
      day == 0 ? 'Kein Ruhetag im Plan' : 'Ruhetag im Plan: ${_dayWord(day)}',
      undo: () => _undo(() => db.savePrefs(SettingsCompanion(weekFree: Value(was)))),
    );
  }

  Future<void> _turned() async {
    await _load(calendar: true);
    if (!mounted) return;
    snack(context, _failed ? notApplied : (_stand!.accepted ? planTurned : newDayNote));
  }

  Future<void> _apply() async {
    if (_busy) return;
    final stand = _stand!;
    setState(() => _busy = true);
    try {
      // über die Tagesgrenze liegen geblieben: erst neu verteilen
      if (await db.today() != stand.day) return await _turned();
      final draft = _draft;
      final touched = _touched;
      final back = await db.transaction(() async {
        final saved = <String, String>{};
        for (final d in _made) {
          if (draft.any((e) => e.dish == d.id)) saved[d.id] = await _saveOwn(d.name);
        }
        final undo = await db.acceptWeek(
          to: _to,
          load: _loadOf(stand),
          items: [
            for (final e in draft)
              if (e.chore case final id?) (day: e.day, taskId: id),
          ],
          dishes: [
            for (final e in draft)
              if (e.dish case final id?) (day: e.day, dishId: saved[id] ?? id, listedAt: null),
          ],
        );
        return () => db.transaction(() async {
          await undo();
          for (final id in saved.values) {
            await db.deleteDish(id);
          }
        });
      });
      _notApplied = false;
      if (!mounted) return;
      snack(
        context,
        'Die Woche steht.',
        undo: () => _undo(() async {
          await back();
          if (!mounted) return;
          _draft = draft;
          _touched = touched;
          await _load();
        }),
      );
      await _load();
    } catch (e) {
      logCause('Woche nicht übernommen', e);
      _notApplied = true;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _list(_Stand stand) async {
    if (_taps.blocks('zutaten')) return;
    final names = {for (final l in stand.unlisted) l.dish.name};
    try {
      final back = await db.listDishes(stand.unlisted, _food!.kindOf);
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      snack(
        context,
        back == null ? 'Steht alles schon auf der Liste.' : 'Auf der Liste: Zutaten für ${names.join(', ')}',
        undo: back == null ? null : () => _undo(back),
      );
    } catch (e) {
      logCause('Zutaten nicht auf der Liste', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _noList(_Stand stand) async {
    if (_taps.blocks('zutaten')) return;
    try {
      final back = await db.refuseLists(_to, {for (final l in stand.unlisted) l.dish.id});
      if (!mounted) return;
      await _load();
      if (!mounted) return;
      snack(
        context,
        'Die Einkaufsliste bleibt, wie sie ist.',
        undo: () => _undo(() async {
          await back();
          _taps.free('zutaten');
          if (mounted) await _load();
        }),
      );
    } catch (e) {
      _taps.free('zutaten');
      logCause('Zutaten nicht abgelehnt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _open(_Row row) async {
    final stand = _stand!;
    final load = _loadOf(stand);
    final rows = [
      for (var day = daysBefore(_to, 6); day.compareTo(_to) <= 0; day = nextDay(day)) ..._rowsOn(stand, day),
    ];
    final others = row.task != null
        ? [
            for (final id in weekOthers(chores: stand.facts, load: load, by: _to))
              if (!rows.any((r) => r.task?.id == id))
                if (stand.chores.firstWhere((t) => t.id == id) case final t)
                  (id: id, name: _twice(stand, t) ? '${t.title} (${stand.rooms[t.roomId]})' : t.title),
          ]
        : [
            for (final d in _wishes(stand, load))
              if (!rows.any((r) => r.dish?.id == d.id)) (id: d.id, name: d.name),
          ];
    // sonntags liegt die übernommene Woche ganz vor uns
    final start = stand.accepted ? daysBefore(_to, 6) : _from;
    final first = stand.day.compareTo(start) > 0 ? stand.day : start;
    bool same(_Row r) => r.task?.id == row.task?.id && r.dish?.id == row.dish?.id;
    final choice = await showModalBottomSheet<RowChoice>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => WeekRowSheet(
        title: row.title,
        line: [weekdayOf(row.day), ?stand.rooms[row.task?.roomId]].join(' · '),
        days: [
          for (var day = first; day.compareTo(_to) <= 0; day = nextDay(day))
            if (day != row.day && !stand.small.contains(day) && !rows.any((r) => r.day == day && same(r))) day,
        ],
        others: others.take(5).toList(),
        dish: row.dish != null,
      ),
    );
    if (choice == null || !mounted) return;
    try {
      // der Bogen lag über die Tagesgrenze offen, seine Tage stimmen nicht mehr
      if (await db.today() != stand.day) return await _turned();
      if (row.entry != null && !_draft.contains(row.entry)) {
        if (mounted) snack(context, planGone);
        return;
      }
      await _change(row, choice);
    } catch (e) {
      logCause('Plan nicht geändert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  bool _twice(_Stand stand, Task task) => stand.chores.where((t) => sameName(t.title, task.title)).length > 1;

  // Aufwand unbekannt: als „Kochen“ kommt es an schweren Tagen nicht ungefragt
  Future<String> _saveOwn(String name) =>
      db.saveDish(DishesCompanion(name: Value(name), effort: const Value(Effort.cook)), '');

  Future<void> _change(_Row row, RowChoice choice) async {
    final stand = _stand!;
    final drop = choice == dropRow;
    final day = choice.day ?? row.day;
    var id = choice.other ?? row.task?.id ?? row.dish!.id;
    String? made;
    if (choice.own case final name?) {
      final known = row.entry == null ? stand.dishes : _dishes(stand);
      if (known.where((d) => sameFood(d.name, name)).firstOrNull case final dish?) {
        id = dish.id;
      } else {
        made = name;
      }
    }
    final text = drop
        ? 'Weggelassen: ${row.title}'
        : choice.day != null
        ? 'Auf ${weekdayOf(day)} gelegt: ${row.title}'
        : 'Dafür jetzt: ${choice.own ?? _nameOf(id)}';

    Future<void> Function() back;
    if (row.entry case final entry?) {
      final was = _draft;
      final wasTouched = _touched;
      if (made != null) {
        id = newId();
        _made.add(Dish(id: id, name: made, effort: Effort.cook, servings: 2, steps: '', updatedAt: DateTime.now()));
      }
      setState(() {
        _touched = true;
        _draft = [
          for (final e in was)
            if (e != entry)
              e
            else if (!drop)
              WeekEntry(day: day, chore: row.task == null ? null : id, dish: row.dish == null ? null : id),
        ];
      });
      back = () async {
        if (mounted) {
          setState(() {
            _draft = was;
            _touched = wasTouched;
          });
        }
      };
    } else {
      back = await db.transaction(() async {
        final own = made == null ? null : await _saveOwn(made);
        final changed = await db.changeWeek(
          item: row.item?.id,
          planned: row.plan?.id,
          items: [if (!drop && row.task != null) (day: day, taskId: id)],
          dishes: [
            // die Zutaten stehen schon auf der Liste, auch wenn es das Gericht an einem anderen Tag gibt
            if (!drop && row.dish != null)
              (day: day, dishId: own ?? id, listedAt: choice.day == null ? null : row.plan!.listedAt),
          ],
        );
        return () => db.transaction(() async {
          await changed();
          if (own != null) await db.deleteDish(own);
        });
      });
    }
    if (!mounted) return;
    snack(context, text, undo: () => _undo(back));
  }

  String _nameOf(String id) =>
      _stand!.chores.where((t) => t.id == id).firstOrNull?.title ?? _stand!.dishes.firstWhere((d) => d.id == id).name;

  Future<void> _addIdea(String title) async {
    final ideas = _rooms!;
    final room = ideas.rooms.firstWhere((r) => r.chores.any((c) => c.title == title));
    await db.transaction(() async {
      final there = (await db.liveRooms()).where((r) => sameName(r.name, room.name)).firstOrNull;
      await addChore(db, there?.id ?? await db.addRoom(room.name), room.chores.firstWhere((c) => c.title == title));
    });
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: weekPlanHeading,
      photo: 'woche',
      line: switch (stand) {
        null => null,
        _ when !stand.prefs.weekPlanOn => 'Aus',
        _ => stand.accepted ? 'Bis Sonntag geplant' : 'Noch kein Plan',
      },
      children: [
        if (stand == null) ...[
          if (_failed) LoadFailed(onRetry: () => _load(calendar: true)),
        ] else if (!stand.prefs.weekPlanOn)
          AreaRow(name: weekPlanHeading, off: weekPlanOff, on: false, onChanged: _switch)
        else if (!stand.prefs.householdOn && !stand.prefs.foodOn) ...[
          const SoftNote('Zum Planen brauche ich Haushalt oder Essen.'),
          _button(Icons.tune_rounded, 'Bereiche öffnen', widget.onAreas),
        ] else if (stand.chores.isEmpty && stand.dishes.isEmpty)
          ..._empty(stand)
        else
          ..._week(stand),
      ],
    );
  }

  Widget _button(IconData icon, String word, VoidCallback onTap) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: OutlinedButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: iconSize(context)),
        label: Text(word),
      ),
    ),
  );

  List<Widget> _empty(_Stand stand) => [
    const SoftNote('Trag zuerst ein Gericht oder eine Haushaltssache ein.'),
    if (stand.prefs.foodOn)
      _button(
        Icons.add_rounded,
        'Gericht',
        () => newDish(context, db, const WebRecipes(), account: ServerScope.maybeOf(context)?.link.syncer.account),
      ),
    if (stand.prefs.householdOn) ...[
      _button(Icons.arrow_forward_rounded, 'Haushalt öffnen', () => openHousehold(context, db)),
      _ideaChips(stand),
    ],
  ];

  Widget _ideaChips(_Stand stand) => SectionCard(
    key: const ValueKey('sachen'),
    heading: 'Zum Antippen',
    children: [
      AddChips(
        // von jedem Raum die ersten zwei
        names: [
          for (final r in _rooms!.rooms)
            for (final c in r.chores.take(2)) c.title,
        ],
        have: [for (final t in stand.chores) t.title],
        onAdd: _addIdea,
      ),
    ],
  );

  List<Widget> _week(_Stand stand) {
    final load = _loadOf(stand);
    final days = [
      for (var day = stand.accepted ? daysBefore(_to, 6) : _from; day.compareTo(_to) <= 0; day = nextDay(day)) day,
    ];
    final full = days.where((d) => DateTime.parse(d).weekday != stand.prefs.weekFree).every(_isFull);
    final small = days.any(stand.small.contains);
    return [
      if (!stand.accepted) ...[
        _chips('Wie viel ist drin?', [
          for (final MapEntry(key: l, value: name) in loadNames.entries)
            PickChip(name, selected: l == load, onSelected: (_) => _pick(l)),
        ]),
        if (_busyDays == null) const SoftNote(noCalendar),
        if (small) const SoftNote(smallNote),
        if (_draft.isEmpty && !days.every(stand.small.contains))
          SoftNote(full ? 'Die Woche ist voll. Ich schlage nichts dazu vor.' : 'Gerade ist nichts dran.'),
      ],
      if (stand.unlisted.isNotEmpty) _askList(stand),
      for (final day in days)
        if (_rowsOn(stand, day) case final rows when rows.isNotEmpty || day.compareTo(stand.day) >= 0)
          _dayCard(stand, day, rows),
      if (_offerChores) _ideaChips(stand),
      if (!stand.accepted) ...[
        _chips('Ruhetag', [
          PickChip('Keiner', selected: stand.prefs.weekFree == 0, onSelected: (_) => _rest(0)),
          for (var d = 1; d <= 7; d++)
            ChoiceChip(
              // breiter als 48, sonst stehen die Pillen in der zweiten Zeile eingerückt
              label: SizedBox(
                width: withText(context, 24),
                child: Text(dayShort[d - 1], textAlign: TextAlign.center, semanticsLabel: _dayWord(d)),
              ),
              selected: stand.prefs.weekFree == d,
              onSelected: (_) => _rest(d),
            ),
        ]),
        if (_draft.isNotEmpty) ...[
          if (_notApplied) Semantics(liveRegion: true, child: const SoftNote(notApplied)),
          FilledButton.icon(
            onPressed: _busy ? null : _apply,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(_notApplied ? Icons.refresh_rounded : Icons.check_rounded, size: iconSize(context)),
            label: Text(_notApplied ? 'Noch mal versuchen' : 'Übernehmen'),
          ),
        ],
      ],
    ];
  }

  // ab hier gibt `room` in Rust null Minuten
  bool _isFull(String day) => (_busyDays?.busy ?? const []).any((b) => b.day == day && b.minutes >= 240);

  Widget _chips(String heading, List<Widget> chips) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 6, 4, 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Heading(heading, padding: const EdgeInsets.only(bottom: 8)),
        Wrap(spacing: 8, runSpacing: 8, children: chips),
      ],
    ),
  );

  Widget _askList(_Stand stand) => Panel(
    key: const ValueKey('zutaten'),
    due: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Zutaten auf die Einkaufsliste?', style: cardTitle(context)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => _list(stand),
              icon: Icon(Icons.playlist_add_rounded, size: iconSize(context)),
              label: const Text('Auf die Liste'),
            ),
            TextButton.icon(
              onPressed: () => _noList(stand),
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Nein danke'),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _dayCard(_Stand stand, String day, List<_Row> rows) {
    final p = Palette.of(context);
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft);
    final appts = _busyDays?.count[day] ?? 0;
    return Panel(
      key: ValueKey(day),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text('${weekdayOf(day)}, ${dayAndMonth(day)}', style: cardTitle(context)),
                ),
                if (appts > 0) Text(appts == 1 ? '1 Termin' : '$appts Termine', style: soft),
                if (stand.small.contains(day)) Text(smallHeading, style: soft),
              ],
            ),
          ),
          if (rows.isEmpty && appts == 0 && !stand.small.contains(day))
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: Text('Frei', style: soft),
            ),
          for (final r in rows)
            // vor dem Übernehmen ist nur der Vorschlag änderbar, nicht was schon gilt
            if (r.done || r.entry == null && !stand.accepted case final fixed)
              TrackRow(
                area: r.task == null ? Area.essen : Area.haushalt,
                sym: taskSym(r.title),
                cover: roomForSymbol(context),
                title: r.title,
                meta: r.task != null
                    ? choreLine(r.task!, room: stand.rooms[r.task!.roomId])
                    : [
                        effortLabels[r.dish!.effort]!,
                        if (r.plan != null && !stand.accepted) 'steht schon im Essensplan',
                      ].join(' · '),
                titleColor: r.done ? p.inkSoft : null,
                struck: r.done,
                onTap: fixed ? null : () => _open(r),
                trailing: fixed
                    ? null
                    : Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Icon(Icons.edit_rounded, size: iconSize(context), color: p.inkSoft),
                      ),
              ),
          if (rows.isNotEmpty || appts > 0 || stand.small.contains(day)) SizedBox(height: rows.isEmpty ? 10 : 6),
        ],
      ),
    );
  }
}

String _dayWord(int weekday) => weekdayOf('2026-06-0$weekday');
