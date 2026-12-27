import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/bath.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/bath.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../settings/area_row.dart';
import '../shell/suggestions.dart';
import 'barber_card.dart';
import 'bath_device.dart';
import 'restock_card.dart';
import 'round_screen.dart';
import 'steps_screen.dart';

const bathHeading = 'Bad';
const bathOff =
    'Aus heißt: keine Bad-Runde, kein Friseur, kein Nachkaufen. Was du eingetragen hast, bleibt gespeichert.';

// für die Kachel unter „Mehr“, auf „Heute“ steht vom Friseur nichts
Future<({String text, bool due})> bathStatus(AppDb db, String day) async {
  if (!(await db.prefs()).bathOn) return (text: 'Aus', due: false);
  if (await db.bathDone(day)) return (text: 'Heute gemacht', due: false);
  final barber = await db.barber(day);
  final due = barber.care.kind == CareKind.due && barber.quiet == null;
  return (text: due ? 'Friseur wäre dran' : 'So viel, wie heute geht', due: due);
}

class BathScreen extends StatefulWidget {
  const BathScreen({super.key, required this.db, this.device, this.onPickSongs, this.elapsed});

  final AppDb db;
  // ohne fehlt „Mit Musik“
  final BathDevice? device;
  final Future<void> Function(BuildContext)? onPickSongs;
  final Duration Function()? elapsed;

  @override
  State<BathScreen> createState() => _BathScreenState();
}

typedef _Stand = ({
  Setting prefs,
  String day,
  List<BathStepRow> steps,
  bool done,
  Task? task,
  Barber barber,
  Set<String> listed,
});

class _BathScreenState extends State<BathScreen> {
  _Stand? _stand;
  var _failed = false;
  final _chosen = {...BathPart.values};
  final _restock = GlobalKey();
  var _loads = 0;
  late final StreamSubscription<void> _changes;
  late final StreamSubscription<void> _entries;
  // was auf der Einkaufsliste steht, melden die beiden anderen nicht
  late final StreamSubscription<void> _food;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _load());
    _entries = db.entries.listen((_) => _load());
    _food = db.foodChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _entries.cancel();
    _food.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      // eigens, denn zurückgerollt meldet das Anlegen trotzdem eine Änderung und lädt endlos neu
      final steps = await db.openBathSteps();
      final stand = await db.transaction(() async {
        final prefs = await db.prefs();
        final day = await db.today();
        return (
          prefs: prefs,
          day: day,
          steps: steps,
          done: await db.bathDone(day),
          task: (await db.bathTasks()).where((t) => t.id == prefs.bathTaskId).firstOrNull,
          barber: await db.barber(day),
          listed: {
            for (final (line, food) in await db.shoppingList())
              if (line.doneAt == null) nameKey(name: food.name),
          },
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
      });
    } catch (e) {
      logCause('Bad nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _stand == null);
    }
  }

  List<BathStep> _asked(List<BathStepRow> steps) => [
    for (final s in steps)
      BathStep(
        id: s.id,
        part_: s.part,
        secs: s.secs,
        long: s.inLong,
        short: s.inShort,
        two: s.inTwo,
        position: s.position,
      ),
  ];

  Future<void> _start(BathLength length) async {
    final stand = _stand!;
    final rows = {for (final s in stand.steps) s.id: s};
    final ids = bathRound(steps: _asked(stand.steps), length: length, parts: [..._chosen]);
    await _round(
      RoundScreen(
        db: db,
        steps: [for (final id in ids) rows[id]!],
        length: length,
        mark: RoundMark(),
        device: widget.device,
        music: stand.prefs.bathMusic,
        onPickSongs: widget.onPickSongs,
        elapsed: widget.elapsed,
      ),
    );
  }

  Future<void> _round(RoundScreen round) async {
    final route = MaterialPageRoute<RoundEnd>(builder: (_) => round);
    final end = await Navigator.push(context, route);
    if (!mounted) return;
    // die Auswahl gilt nur für diese Runde
    setState(() => _chosen.addAll(BathPart.values));
    if (end == RoundEnd.restock) return _toRestock();
    // mit nassen Fingern ist „Aufhören“ schnell getroffen
    if (!round.mark.over) snack(context, 'Runde beendet.', word: 'Weitermachen', undo: () => _resume(route, round));
  }

  // beim Abbau schaltet die alte Runde Musik und Display ab, das träfe sonst die neue
  Future<void> _resume(TransitionRoute<RoundEnd> left, RoundScreen round) async {
    await left.completed;
    if (mounted) await _round(round);
  }

  void _steps() => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => BathStepsScreen(db: db, elapsed: widget.elapsed),
    ),
  );

  Future<void> _toRestock() async {
    // „Weitermachen“ geht auch noch über „Schritte ändern“
    final here = ModalRoute.of(context);
    Navigator.popUntil(context, (route) => route == here);
    final scroll = PrimaryScrollController.of(context);
    // so weit unten ist noch nichts gebaut, und das Ende der Liste bis dahin geschätzt
    while (_restock.currentContext == null && scroll.offset < scroll.position.maxScrollExtent) {
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final card = _restock.currentContext;
    if (card != null && card.mounted) await Scrollable.ensureVisible(card);
  }

  Future<void> _link() async {
    final tasks = await db.bathTasks();
    if (!mounted) return;
    final before = _stand!.task;
    final picked = await showModalBottomSheet<({Task? task})>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _TaskSheet(tasks: tasks, now: before),
    );
    if (picked == null || picked.task?.id == before?.id) return;
    try {
      await db.savePrefs(SettingsCompanion(bathTaskId: Value(picked.task?.id)));
      if (!mounted) return;
      snack(
        context,
        picked.task == null ? 'Zählt für keine Aufgabe mehr.' : 'Zählt für: ${picked.task!.title}',
        undo: () => db.savePrefs(SettingsCompanion(bathTaskId: Value(before?.id))),
      );
    } catch (e) {
      logCause('Verbindung nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(bathOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _music(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(bathMusic: Value(on)));
    } catch (e) {
      logCause('Musik nicht umgestellt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: bathHeading,
      photo: 'bad',
      line: stand == null
          ? null
          : !stand.prefs.bathOn
          ? 'Aus'
          : stand.done
          ? 'Heute gemacht'
          : 'So viel, wie heute geht',
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.prefs.bathOn)
          AreaRow(name: bathHeading, off: bathOff, on: false, onChanged: _switch),
        if (stand != null && stand.prefs.bathOn) ...[
          _rounds(context, stand),
          BarberCard(
            db: db,
            barber: stand.barber,
            today: stand.day,
            apptsOn: stand.prefs.apptsOn,
            elapsed: widget.elapsed,
          ),
          RestockCard(anchor: _restock, db: db, foodOn: stand.prefs.foodOn, listed: stand.listed),
        ],
      ],
    );
  }

  Widget _rounds(BuildContext context, _Stand stand) {
    final type = Theme.of(context).textTheme;
    final steps = _asked(stand.steps);
    final minutes = {
      for (final l in bathLengths.keys) l: bathMinutes(steps: steps, length: l, parts: [..._chosen]),
    };
    final task = stand.task;
    return SectionCard(
      heading: 'Bad-Runde',
      children: [
        for (final MapEntry(key: length, value: name) in bathLengths.entries)
          OutlinedButton.icon(
            onPressed: minutes[length] == 0 ? null : () => _start(length),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(60), alignment: Alignment.centerLeft),
            icon: Icon(Icons.play_arrow_rounded, size: iconSize(context, 24)),
            label: Text(switch (minutes[length]!) {
              0 => name,
              1 => '$name, etwa 1 Minute',
              final n => '$name, etwa $n Minuten',
            }),
          ),
        if (minutes.values.contains(0)) Text('Dafür bleibt gerade kein Schritt.', style: type.bodyLarge),
        const SizedBox(height: 4),
        Text('Heute dabei', style: type.labelMedium!.copyWith(color: Palette.of(context).inkSoft)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: part, value: name) in bathParts.entries)
              PickChip(
                name,
                selected: _chosen.contains(part),
                onSelected: (on) => setState(() => on ? _chosen.add(part) : _chosen.remove(part)),
              ),
          ],
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _steps,
            icon: Icon(Icons.checklist_rounded, size: iconSize(context)),
            label: const Text('Schritte ändern'),
          ),
        ),
        if (widget.device != null)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: stand.prefs.bathMusic,
            onChanged: _music,
            title: const Text('Mit Musik'),
          ),
        if (task != null) Text('Zählt für: ${task.title}', style: type.bodyLarge),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _link,
            icon: Icon(task == null ? Icons.link_rounded : Icons.edit_rounded, size: iconSize(context)),
            label: Text(task == null ? 'Mit einer Aufgabe verbinden' : 'Ändern'),
          ),
        ),
      ],
    );
  }
}

class _TaskSheet extends StatelessWidget {
  const _TaskSheet({required this.tasks, required this.now});

  final List<Task> tasks;
  final Task? now;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    Widget row(String title, Task? task) {
      final picked = task?.id == now?.id;
      return Semantics(
        selected: picked,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          minTileHeight: 56,
          title: Text(title, style: type.titleMedium),
          trailing: picked ? const Icon(Icons.check_rounded) : null,
          onTap: () => Navigator.pop(context, (task: task)),
        ),
      );
    }

    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Semantics(header: true, child: Text('Wofür zählt die Runde?', style: type.headlineSmall)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              tasks.isEmpty
                  ? 'Du hast noch keine Aufgabe, die dazu passt.'
                  : 'Nach jeder Runde ist die Aufgabe abgehakt, auch nach der ganz kurzen.',
              style: type.bodyLarge,
            ),
          ),
          row('Keine', null),
          for (final t in tasks) row(t.title, t),
        ],
      ),
    );
  }
}
