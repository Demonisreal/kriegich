import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../calendar/day_load.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../data/visits.dart';
import '../../src/rust/api/food.dart';
import '../../src/rust/api/visit.dart';
import '../../src/rust/api/week.dart';
import '../../theme.dart';
import '../food/food.dart';
import '../history/form_sheet.dart';
import '../shell/pick_time.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart';
import '../therapy/name_list.dart';
import '../today/today.dart';
import 'visit.dart';
import 'visit_screen.dart' show StepSheet;

// zurück kommt das Rückgängig, null heißt nichts gespeichert
Future<Future<void> Function()?> showVisitSheet(
  BuildContext context,
  AppDb db,
  Calendars calendars, {
  required DateTime Function() now,
  Visit? visit,
  List<VisitStep> steps = const [],
}) => showModalBottomSheet<Future<void> Function()>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => VisitSheet(db: db, calendars: calendars, now: now, visit: visit, steps: steps),
);

class VisitSheet extends StatefulWidget {
  const VisitSheet({
    super.key,
    required this.db,
    required this.calendars,
    required this.now,
    this.visit,
    this.steps = const [],
  });

  final AppDb db;
  final Calendars calendars;
  final DateTime Function() now;
  final Visit? visit;
  final List<VisitStep> steps;

  @override
  State<VisitSheet> createState() => _VisitSheetState();
}

typedef _Stand = ({
  Setting prefs,
  String day,
  int? drive,
  List<Dish> dishes,
  List<Dish> ideas,
  List<(Visit, List<VisitStep>)> others,
});

class _VisitSheetState extends State<VisitSheet> {
  late final _who = TextEditingController(text: widget.visit?.who);
  late final _dish = TextEditingController();
  final _snack = TextEditingController();
  // ohne Besuch stellt _read auf morgen um 18:00
  late DateTime _at = widget.visit?.at.toLocal() ?? widget.now();
  late int _people = widget.visit?.people ?? 1;
  late Treat _serve = widget.visit?.serve ?? Treat.nothing;
  late bool? _must = widget.visit?.mustOnly;
  late String? _dishId = widget.visit?.dishId;
  final _snacks = <String>{};
  // selbst Dazugeschriebenes, erst nur im Vorschlag
  late final List<String> _extra;
  late final Set<String> _off;
  late final Map<String, int> _minutes;
  _Stand? _stand;
  FoodIdeas? _food;
  DayLoad? _load;
  VisitPlan? _plan;
  DishNeed? _need;
  bool _newDay = false;
  bool _changed = false;
  bool _failed = false;
  bool _loadFailed = false;
  bool _busy = false;

  AppDb get db => widget.db;

  bool get _repair => isRepair(_who.text);

  Treat get _treat => _repair ? Treat.nothing : _serve;

  String get _visitDay => appDayOf(_at, _stand!.prefs.dayStartMin);

  bool get _today => _visitDay == _stand!.day;

  bool get _mustOnly => _today || (_must ?? (_stand!.drive != null && _stand!.drive! <= 2));

  bool get _over => _at.isBefore(widget.now());

  // was für andere Besuche am selben Tag schon dran ist
  Set<String> get _have => {
    for (final (v, steps) in _stand!.others)
      if (appDayOf(v.at, _stand!.prefs.dayStartMin) == _visitDay)
        for (final s in steps)
          if (s.must || !v.mustOnly) s.title,
  };

  // das Nötige passt nicht mehr vor den Besuch
  bool get _tight {
    final left = _tasks.where((t) => t.must && !_off.contains(t.title)).fold(0, (sum, t) => sum + t.minutes);
    final begin = beginAt(atMs: _at.millisecondsSinceEpoch, minutes: left);
    return _today && !_over && begin < widget.now().millisecondsSinceEpoch;
  }

  bool get _cooks => _treat == Treat.meal && _stand!.prefs.foodOn;

  String get _ownDish => _cooks && _dishId == null ? _dish.text.trim() : '';

  // ist „Essen“ aus, bleibt das Gericht von vorher
  Dish? get _known {
    final own = _ownDish;
    return _stand!.dishes.where((d) => _dishId == null ? sameFood(d.name, own) : d.id == _dishId).firstOrNull;
  }

  String? get _planned => _treat == Treat.meal ? _dishId ?? _known?.id : null;

  List<VisitTask> get _tasks {
    final done = {
      for (final s in widget.steps)
        if (s.doneAt != null) s.title,
    };
    final usual = tasksFor(_treat, repair: _repair, have: _have);
    return [
      for (final t in [
        ...usual,
        for (final title in _extra)
          if (!usual.any((t) => nameKey(name: t.title) == nameKey(name: title)))
            VisitTask(title: title, minutes: ownStepMin, must: true, early: 1, late_: 0),
      ])
        if (!done.contains(t.title))
          VisitTask(
            title: t.title,
            minutes: _minutes[t.title] ?? t.minutes,
            must: t.must,
            early: t.early,
            late_: t.late_,
          ),
    ];
  }

  @override
  void initState() {
    super.initState();
    final had = {for (final s in widget.steps) s.title};
    final template = widget.visit == null
        ? const <String>{}
        : {for (final t in tasksFor(_treat, repair: _repair)) t.title};
    _extra = [
      for (final title in had)
        if (!template.contains(title)) title,
    ];
    // was Mika früher weggelassen hat, bleibt weg
    _off = template.difference(had);
    _minutes = {for (final s in widget.steps) s.title: s.minutes};
    for (final text in [_who, _dish, _snack]) {
      text.addListener(() => setState(() => _changed = true));
    }
    _read();
  }

  @override
  void dispose() {
    _who.dispose();
    _dish.dispose();
    _snack.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    try {
      final food = await loadFoodIdeas();
      final stand = await db.transaction(() async {
        final prefs = await db.prefs();
        final day = await db.today();
        final dishes = prefs.foodOn ? await db.liveDishes() : const <Dish>[];
        final moods = await db.moodsBetween(daysBefore(day, 7), day);
        final fitting = suggest(
          dishes: [
            if (prefs.foodOn)
              for (final d in await db.dishesToSuggest()) dishFact(d),
          ],
          meals: [
            if (prefs.foodOn)
              for (final m in await db.liveMeals()) mealFact(m),
          ],
          plan: const [],
          today: day,
          maxEffort: Effort.cook,
        );
        return (
          prefs: prefs,
          day: day,
          drive: [for (final m in moods) ?m.drive].lastOrNull,
          dishes: dishes,
          ideas: [for (final s in fitting.take(3)) dishes.firstWhere((d) => d.id == s.dishId)],
          others: [
            for (final v in await db.liveVisits())
              if (v.id != widget.visit?.id && !isOver(v, widget.now())) (v, await db.stepsOf(v.id)),
          ],
        );
      });
      if (!mounted) return;
      setState(() {
        final first = _stand == null;
        _loadFailed = false;
        _food = food;
        _stand = stand;
        // sonst bliebe ein gelöschtes Gericht unsichtbar gewählt
        if (stand.prefs.foodOn && !stand.dishes.any((d) => d.id == _dishId)) {
          _dishId = null;
          _need = null;
        }
        if (!first) return;
        if (widget.visit == null) _at = dayStart(nextDay(stand.day), 18 * 60);
        // was nur wegen eines anderen Besuchs fehlte, hat Mika nicht abgewählt
        final own = {for (final t in tasksFor(_treat, repair: _repair, have: _have)) t.title};
        _off.retainAll(own);
      });
    } catch (e) {
      logCause('Besuch nicht geladen', e);
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  void _set(VoidCallback change) => setState(() {
    _changed = true;
    change();
  });

  Future<void> _pickDay() async {
    final now = widget.now();
    final picked = await pickDate(
      context,
      from: _over ? now : _at,
      first: DateTime(now.year, now.month, now.day),
      last: DateTime(now.year + 1, now.month, now.day),
      help: 'Besuch am',
    );
    if (picked == null || !mounted) return;
    _set(() => _at = DateTime(picked.year, picked.month, picked.day, _at.hour, _at.minute));
  }

  Future<void> _pickTime() async {
    final picked = await pickTime(context, from: TimeOfDay.fromDateTime(_at), help: 'Besuch um');
    if (picked == null || !mounted) return;
    _set(() => _at = DateTime(_at.year, _at.month, _at.day, picked.hour, picked.minute));
  }

  // die übrigen Schritte plant Rust immer mit, `mustOnly` blendet sie nur aus
  void _propose() {
    final stand = _stand!;
    _plan = visitPlan(
      day: _visitDay,
      today: stand.day,
      load: loadFrom(drive: stand.drive),
      mustOnly: false,
      busy: _load?.busy ?? const [],
      tasks: _tasks,
    );
  }

  Future<void> _next() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    _takeSnack();
    final stand = _stand!;
    try {
      final load = await dayLoad(db, widget.calendars, stand.prefs, stand.day, _visitDay);
      final dish = _planned;
      final need = dish == null ? null : await db.dishNeed(dish, _visitDay, _people, was: widget.visit);
      if (!mounted) return;
      setState(() {
        _load = load;
        _need = need;
        _propose();
      });
    } catch (e) {
      logCause('Besuch nicht verteilt', e);
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // der Bogen lag über die Tagesgrenze offen
  Future<void> _again() async {
    await _read();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _newDay = !_over;
      if (_over) _plan = null;
    });
    if (!_over) await _next();
  }

  void _takeSnack() {
    final own = _snack.text.trim();
    if (own.isEmpty) return;
    if (!_snacks.any((s) => sameFood(s, own))) _snacks.add(own);
    _snack.clear();
  }

  Future<void> _minutesOf(VisitTask t) async {
    final minutes = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => StepSheet(title: t.title, minutes: t.minutes),
    );
    if (minutes == null || !mounted) return;
    _set(() {
      _minutes[t.title] = minutes;
      _propose();
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (_over || await db.today() != _stand!.day) return await _again();
      final tasks = {for (final t in _tasks) t.title: t};
      final own = _ownDish;
      PlannedStep step(String title, String day, {required bool spare}) =>
          (title: title, day: day, minutes: tasks[title]!.minutes, must: tasks[title]!.must, spare: spare);
      final back = await db.applyVisit(
        (
          who: _who.text.trim(),
          at: _at,
          people: _people,
          serve: _treat,
          mustOnly: _mustOnly,
          dishId: _planned,
          newDish: own.isEmpty || _known != null ? null : own,
          snacks: _shops ? _snacks.toList() : const [],
          steps: [
            for (final s in _plan!.steps)
              if (!_off.contains(s.title)) step(s.title, s.day, spare: false),
            for (final title in _plan!.spare)
              if (!_off.contains(title)) step(title, _visitDay, spare: true),
          ],
        ),
        _food!.kindOf,
        was: widget.visit,
      );
      if (mounted) closeRoute(context, back);
    } catch (e) {
      logCause('Besuch nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  bool get _shops => _stand!.prefs.foodOn && !_repair && _treat != Treat.nothing;

  @override
  Widget build(BuildContext context) {
    final wide = FilledButton.styleFrom(minimumSize: const Size.fromHeight(52));
    final size = iconSize(context);
    if (_stand == null) {
      return FormSheet(
        foot: const SizedBox.shrink(),
        children: [if (_loadFailed) LoadFailed(onRetry: _read) else const SizedBox(height: 120)],
      );
    }
    if (_plan == null) {
      return FormSheet(
        changed: _changed,
        busy: _busy,
        failed: _failed,
        foot: FilledButton.icon(
          onPressed: _over || _busy ? null : _next,
          style: wide,
          icon: Icon(Icons.arrow_forward_rounded, size: size),
          label: const Text('Vorschlag ansehen'),
        ),
        children: _form(),
      );
    }
    return FormSheet(
      changed: true,
      busy: _busy,
      failed: _failed,
      foot: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            style: wide,
            icon: Icon(Icons.check_rounded, size: size),
            label: const Text('Übernehmen'),
          ),
          const SizedBox(height: 4),
          TextButton.icon(
            onPressed: _busy
                ? null
                : () => setState(() {
                    _plan = null;
                    _newDay = false;
                  }),
            icon: Icon(Icons.arrow_back_rounded, size: size),
            label: const Text('Zurück'),
          ),
        ],
      ),
      children: _proposal(),
    );
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
  );

  Widget _picks(List<Widget> chips) => Wrap(spacing: 8, runSpacing: 8, children: chips);

  Widget _own(String label, String hint, TextEditingController text, {int max = 80}) => Semantics(
    label: label,
    child: TextField(
      controller: text,
      maxLength: max,
      textCapitalization: TextCapitalization.sentences,
      decoration: InputDecoration(hintText: hint, counterText: ''),
    ),
  );

  List<Widget> _form() {
    final type = Theme.of(context).textTheme;
    return [
      Semantics(
        header: true,
        child: Text(widget.visit == null ? 'Besuch kommt' : 'Besuch ändern', style: type.headlineSmall),
      ),
      const Heading('Wer kommt?'),
      FillChips(names: visitWho, text: _who),
      _own('Wer kommt?', 'Kann leer bleiben', _who, max: 40),
      const Heading('Wann?'),
      _picks([
        OutlinedButton.icon(
          onPressed: _pickDay,
          icon: Icon(Icons.event_rounded, size: iconSize(context)),
          label: Text(dateLabel(_calendarDay(_at))),
        ),
        OutlinedButton.icon(
          onPressed: _pickTime,
          icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
          label: Text(clock(_at.hour * 60 + _at.minute)),
        ),
      ]),
      if (_over) ...[
        const SizedBox(height: 8),
        _note('Der Zeitpunkt ist schon vorbei.'),
      ] else if (_today) ...[
        const SizedBox(height: 8),
        _note('Das ist bald. Ich nehme nur das Nötigste.'),
      ],
      if (!_over && !_repair && _have.contains(bathStep)) ...[
        const SizedBox(height: 8),
        _note('Geputzt ist dann schon.'),
      ],
      if (!_repair) ...[
        const Heading('Wie viele?'),
        CountStepper(
          label: 'Wie viele?',
          count: _people,
          min: 1,
          max: 20,
          text: guests,
          lessTip: 'Ein Gast weniger',
          moreTip: 'Ein Gast mehr',
          onChanged: (n) => _set(() => _people = n),
        ),
        const Heading('Was gibt es?'),
        _picks([
          for (final (treat, name) in const [
            (Treat.nothing, 'Nichts'),
            (Treat.coffee, 'Kaffee und Kuchen'),
            (Treat.meal, 'Essen'),
          ])
            PickChip(
              name,
              selected: _serve == treat || treat == Treat.meal && _serve == Treat.order,
              onSelected: (_) => _set(() => _serve = treat),
            ),
        ]),
        if (_serve == Treat.meal || _serve == Treat.order) ..._meal(),
        if (_shops) ..._shopping(),
      ],
      if (!_today) ...[
        const Heading('Wie viel ist drin?'),
        _picks([
          PickChip('Nur das Nötigste', selected: _mustOnly, onSelected: (_) => _set(() => _must = true)),
          PickChip('In Ruhe', selected: !_mustOnly, onSelected: (_) => _set(() => _must = false)),
        ]),
      ],
    ];
  }

  List<Widget> _meal() {
    final stand = _stand!;
    final order = _serve == Treat.order;
    final chosen = stand.dishes.where((d) => d.id == _dishId).firstOrNull;
    return [
      const SizedBox(height: 16),
      if (stand.prefs.foodOn && stand.dishes.isEmpty)
        _note('Noch keine Gerichte. Schreib eins dazu oder bestellt etwas.')
      else if (!order && _tight)
        _note(orderToo),
      _picks([
        if (stand.prefs.foodOn)
          for (final d in [?chosen, ...stand.ideas.where((d) => d.id != chosen?.id)])
            PickChip(
              d.name,
              selected: !order && _dishId == d.id,
              onSelected: (on) => _set(() {
                _serve = Treat.meal;
                _dishId = on ? d.id : null;
              }),
            ),
        PickChip(
          'Wir bestellen',
          selected: order,
          onSelected: (on) => _set(() => _serve = on ? Treat.order : Treat.meal),
        ),
      ]),
      if (stand.prefs.foodOn && !order && _dishId == null) ...[
        const SizedBox(height: 12),
        _own('Eigenes Gericht', 'Eigenes Gericht', _dish),
      ],
    ];
  }

  List<Widget> _shopping() => [
    const Heading('Auf die Einkaufsliste'),
    _picks([
      for (final name in {...visitSnacks, ..._snacks})
        FilterChip(
          label: Text(name),
          selected: _snacks.contains(name),
          onSelected: (on) => _set(() => on ? _snacks.add(name) : _snacks.remove(name)),
        ),
    ]),
    const SizedBox(height: 12),
    _own('Etwas anderes für die Einkaufsliste', 'Etwas anderes', _snack, max: 40),
  ];

  List<Widget> _proposal() {
    final type = Theme.of(context).textTheme;
    final plan = _plan!;
    final tasks = {for (final t in _tasks) t.title: t};
    final days = <String, List<VisitTask>>{};
    for (final s in plan.steps) {
      final t = tasks[s.title]!;
      if (t.must || !_mustOnly) days.putIfAbsent(s.day, () => []).add(t);
    }
    final spare = [
      if (!_mustOnly)
        for (final title in plan.spare) tasks[title]!,
    ];
    final need = _need?.lines.isEmpty ?? true ? null : _need;
    return [
      Semantics(header: true, child: Text('So könnte es gehen', style: type.headlineSmall)),
      const SizedBox(height: 4),
      Text('Nimm heraus, was du nicht brauchst.', style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
      if (_newDay) ...[const SizedBox(height: 8), Semantics(liveRegion: true, child: _note(newDayNote))],
      if (_load == null) ...[const SizedBox(height: 8), _note('Ohne Kalender rechne ich mit freien Tagen.')],
      for (final day in days.keys.toList()..sort()) ...[
        Heading(dayName(day, _stand!.day)),
        for (final t in days[day]!) _tick(t),
      ],
      if (spare.isNotEmpty) ...[const Heading('Wenn noch Luft ist'), for (final t in spare) _tick(t)],
      const SizedBox(height: 12),
      AddName(
        what: 'Etwas dazuschreiben',
        spoken: 'Schritt dazuschreiben',
        hint: 'Eigener Schritt',
        ideas: visitExtras,
        have: tasks.keys,
        onAdd: (title) {
          if (tasks.keys.any((t) => nameKey(name: t) == nameKey(name: title))) return;
          _set(() {
            _extra.add(title);
            _propose();
          });
        },
      ),
      if (_need?.unsure ?? false) ...[const SizedBox(height: 12), _note(listedNote(_known!.name))],
      if (need != null || _shops && _snacks.isNotEmpty) ...[
        const Heading('Kommt auf die Einkaufsliste'),
        if (need != null)
          Text(
            'Die Zutaten für ${_known!.name}, ${need.more ? 'noch ' : ''}${portions(need.portions.toDouble())}',
            style: type.bodyLarge,
          ),
        if (_shops && _snacks.isNotEmpty) Text(_snacks.join(', '), style: type.bodyLarge),
      ],
    ];
  }

  Widget _tick(VisitTask t) {
    final box = CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      value: !_off.contains(t.title),
      onChanged: (on) => _set(() => on! ? _off.remove(t.title) : _off.add(t.title)),
      title: Text(t.title, style: Theme.of(context).textTheme.titleMedium),
    );
    final minutes = TextButton.icon(
      onPressed: () => _minutesOf(t),
      icon: Icon(Icons.edit_rounded, size: iconSize(context, 18)),
      label: Text(minutesText(t.minutes), semanticsLabel: '${t.title}, ${minutesText(t.minutes)}, Dauer ändern'),
    );
    // nebeneinander brächen die Wörter bei großer Schrift mitten entzwei
    if (!roomForSymbol(context)) {
      return Column(
        key: ValueKey(t.title),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          box,
          Padding(padding: const EdgeInsets.only(left: 44), child: minutes),
        ],
      );
    }
    return Row(
      key: ValueKey(t.title),
      children: [
        Expanded(child: box),
        minutes,
      ],
    );
  }
}

String _calendarDay(DateTime at) => at.toIso8601String().substring(0, 10);
