import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/tag.dart';
import '../../src/rust/api/tasks.dart';
import '../../theme.dart';
import '../history/labels.dart' show homeworkHeading;
import '../household/household_screen.dart';
import '../household/rooms.dart' show householdHeading;
import '../shell/section_page.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'editor_screen.dart';
import 'labels.dart';
import 'task_sym.dart';

const _groupTop = EdgeInsets.fromLTRB(20, 20, 20, 8);

// doneOn nur bei erledigten einmaligen, sie sind nie wieder dran
typedef _Entry = ({Task task, String meta, bool putAway, String? doneOn});

// Auch Aufgaben, die heute nicht dran sind, müssen sich bearbeiten lassen.
class AllTasksScreen extends StatefulWidget {
  const AllTasksScreen({super.key, required this.db, required this.live, required this.selected});

  final AppDb db;
  final ValueListenable<Today?> live;
  final bool selected;

  @override
  State<AllTasksScreen> createState() => _AllTasksScreenState();
}

class _AllTasksScreenState extends State<AllTasksScreen> {
  List<_Entry>? _tasks;
  Setting? _prefs;
  int _rooms = 0;
  late final StreamSubscription<void> _changes;
  // „in 5 Tagen“ hängt am App-Tag, der über Nacht wechseln kann
  late final AppLifecycleListener _life;
  String? _day;
  var _showDone = false;
  // nach dem Zurückholen rückt eine andere Zeile unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));

  @override
  void initState() {
    super.initState();
    _changes = widget.db.changes.listen((_) {
      if (widget.selected) _load();
    });
    _day = widget.live.value?.day;
    widget.live.addListener(_newDay);
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void didUpdateWidget(AllTasksScreen old) {
    super.didUpdateWidget(old);
    if (widget.selected && !old.selected) _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    widget.live.removeListener(_newDay);
    _life.dispose();
    super.dispose();
  }

  void _newDay() {
    final day = widget.live.value?.day;
    if (day == _day) return;
    _day = day;
    if (widget.selected) _load();
  }

  Future<void> _load() async {
    final db = widget.db;
    final (tasks, completions, aways, prefs, rooms) = await db.transaction(
      () async =>
          (await db.liveTasks(), await db.liveCompletions(), await db.aways(), await db.prefs(), await db.liveRooms()),
    );
    final day = todayLocal(timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
    final doneDays = <String, List<String>>{};
    for (final c in completions) {
      doneDays.putIfAbsent(c.taskId, () => []).add(c.localDay);
    }
    final rows = <_Entry>[];
    // Haushaltssachen stehen bei ihrem Raum, nur Hausaufgaben auch hier
    for (final t in tasks.where((t) => t.roomId == null || (prefs.homeworkOn && t.homework))) {
      final due = dueInfo(
        rule: ruleOf(t),
        start: t.startDay,
        day: day,
        done: doneDays[t.id] ?? const [],
        aways: aways[t.id] ?? const [],
      );
      final doneOn = t.repeatKind == RepeatKind.once ? due.lastDone : null;
      rows.add((
        task: t,
        meta: doneOn == null
            ? metaLine(t, due, day)
            : '${areaLabels[t.area]} · ${doneOn == day ? 'heute erledigt' : 'erledigt am ${shortDay(doneOn)}'}',
        putAway: due.putAway,
        doneOn: doneOn,
      ));
    }
    if (!mounted) return;
    setState(() {
      _tasks = rows;
      _prefs = prefs;
      _rooms = rooms.length;
    });
  }

  Future<void> _open(Task? t) async {
    if (_taps.blocks(t?.id ?? '', Duration.zero)) return;
    final steps = t == null ? const <Subtask>[] : await widget.db.steps(taskId: t.id);
    if (!mounted) return;
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => EditorScreen(db: widget.db, prefs: _prefs!, task: t, steps: steps),
      ),
    );
    if (edited == null || !edited.deleted || !mounted) return;
    snack(context, 'Gelöscht: ${t!.title}', undo: () => widget.db.restoreTask(t.id));
  }

  Future<void> _fetchBack(Task t) async {
    if (_taps.blocks(t.id)) return;
    try {
      final undo = await widget.db.fetchBack(t.id);
      if (undo != null && mounted) snack(context, 'Zurückgeholt: ${t.title}', undo: undo);
    } catch (e) {
      logCause('Aufgabe nicht zurückgeholt', e);
      _taps.free(t.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Widget _row(_Entry e) => TrackRow(
    key: ValueKey(e.task.id),
    area: e.task.area,
    sym: taskSym(e.task.title),
    title: e.task.title,
    meta: e.meta,
    onTap: () => _open(e.task),
  );

  @override
  Widget build(BuildContext context) {
    final tasks = _tasks;
    final homework = _prefs?.homeworkOn ?? false;
    final usual = <_Entry>[], therapy = <_Entry>[], away = <_Entry>[], done = <_Entry>[];
    for (final e in tasks ?? const <_Entry>[]) {
      (e.doneOn != null
              ? done
              : e.putAway
              ? away
              : homework && e.task.homework
              ? therapy
              : usual)
          .add(e);
    }
    done.sort((a, b) => b.doneOn!.compareTo(a.doneOn!));

    return SectionPage(
      title: 'Aufgaben',
      photo: 'aufgaben',
      line: switch (tasks == null ? null : tasks.length - done.length) {
        null => null,
        0 => done.isEmpty ? 'Noch keine Aufgaben' : 'Keine offenen Aufgaben',
        1 => '1 Aufgabe',
        final n => '$n Aufgaben',
      },
      inset: 0,
      children: [
        if (tasks != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: () => _open(null),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Aufgabe'),
              ),
            ),
          ),
        if (_prefs?.householdOn ?? false)
          TrackRow(
            key: const ValueKey('haushalt'),
            area: Area.haushalt,
            title: householdHeading,
            meta: roomCount(_rooms),
            onTap: () => openHousehold(context, widget.db),
            trailing: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
            ),
          ),
        for (final e in usual) _row(e),
        if (therapy.isNotEmpty) const Heading(homeworkHeading, padding: _groupTop),
        for (final e in therapy) _row(e),
        if (away.isNotEmpty) const Heading('Weggelegt', padding: _groupTop),
        for (final e in away)
          Column(
            key: ValueKey(e.task.id),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _row(e),
              Padding(
                // fluchtet mit dem Titel wie unter der Haushaltszeile auf „Heute“
                padding: const EdgeInsets.fromLTRB(86 - 12, 0, 8, 8),
                child: TextButton.icon(
                  onPressed: () => _fetchBack(e.task),
                  icon: Icon(Icons.undo_rounded, size: iconSize(context)),
                  label: Text('Zurückholen', semanticsLabel: '${e.task.title} zurückholen'),
                ),
              ),
            ],
          ),
        if (done.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(20 - 12, 12, 20, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _showDone = !_showDone),
                icon: Icon(_showDone ? Icons.unfold_less_rounded : Icons.unfold_more_rounded, size: iconSize(context)),
                label: Text(_showDone ? 'Erledigte einklappen' : 'Erledigte zeigen'),
              ),
            ),
          ),
        if (_showDone)
          for (final e in done) _row(e),
      ],
    );
  }
}
