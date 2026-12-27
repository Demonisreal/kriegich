import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/tag.dart';
import '../../theme.dart';
import '../../symbols.dart';
import '../history/form_sheet.dart';
import '../round/labels.dart' show roundWord;
import '../round/round_scope.dart';
import '../round/round_sheet.dart' show openRound;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/editor_screen.dart';
import '../tasks/labels.dart';
import '../tasks/task_sym.dart';
import '../therapy/name_list.dart';
import '../today/track.dart';
import 'minutes_field.dart';
import 'rooms.dart';
import 'setup_screen.dart';

Future<void> openHousehold(BuildContext context, AppDb db) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => HouseholdScreen(db: db)));

String roomCount(int n) => switch (n) {
  0 => 'Noch keine Räume',
  1 => '1 Raum',
  _ => '$n Räume',
};

class HouseholdScreen extends StatefulWidget {
  const HouseholdScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<HouseholdScreen> createState() => _HouseholdScreenState();
}

typedef _Stand = ({
  List<Room> rooms,
  Map<String, List<Task>> chores,
  Map<String, String> last,
  Setting prefs,
  String day,
});

class _HouseholdScreenState extends State<HouseholdScreen> {
  _Stand? _stand;
  RoomIdeas? _ideas;
  final _rings = TapPause();
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    final ideas = _ideas ?? await loadRoomIdeas();
    final (rooms, tasks, completions, prefs) = await db.transaction(
      () async => (await db.liveRooms(), await db.liveTasks(), await db.liveCompletions(), await db.prefs()),
    );
    final chores = <String, List<Task>>{};
    for (final t in tasks) {
      if (t.roomId case final room?) chores.putIfAbsent(room, () => []).add(t);
    }
    final day = todayLocal(timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
    final last = <String, String>{};
    for (final c in completions) {
      // nach einer Reise nach Westen kann schon ein Haken auf morgen liegen
      if (c.localDay.compareTo(day) > 0) continue;
      if (c.localDay.compareTo(last[c.taskId] ?? '') > 0) last[c.taskId] = c.localDay;
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _ideas = ideas;
      _stand = (rooms: rooms, chores: chores, last: last, prefs: prefs, day: day);
    });
  }

  Future<void> _ring(Task t, String day, {required bool done}) async {
    if (_rings.blocks(t.id)) return;
    if (!done) return _tick(t);
    // nach der Tagesgrenze gehört der Haken zu gestern und bleibt
    if (await db.today() != day) return _load();
    await db.undo(t.id, day);
  }

  Future<void> _tick(Task t) async {
    final prefs = await db.prefs();
    // der App-Tag kann seit dem Laden gewechselt haben
    final day = todayLocal(timeZone: prefs.timeZone, dayStartMin: prefs.dayStartMin);
    await db.complete(t.id, day, prefs.timeZone);
    if (mounted) snack(context, 'Erledigt: ${t.title}', undo: () => db.undo(t.id, day));
  }

  Future<void> _open(Task t) async {
    final steps = await db.steps(taskId: t.id);
    if (!mounted) return;
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => EditorScreen(db: db, prefs: _stand!.prefs, task: t, steps: steps),
      ),
    );
    if (edited == null || !edited.deleted || !mounted) return;
    snack(context, 'Gelöscht: ${t.title}', undo: () => db.restoreTask(t.id));
  }

  Future<void> _startRound() async {
    if (!_rings.blocks(roundWord)) await openRound(context, db);
  }

  Future<void> _change(Room room) async {
    final name = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _RoomSheet(room.name),
    );
    if (name == null || name == room.name) return;
    if (name.isNotEmpty) {
      final there = _named(name);
      if (there == null || there.id == room.id) return db.renameRoom(room.id, name);
      if (mounted) snack(context, '${there.name} gibt es schon.');
      return;
    }
    final inside = await db.deleteRoom(room.id);
    if (!mounted) return;
    snack(context, switch (inside.length) {
      0 => 'Gelöscht: ${room.name}',
      1 => 'Gelöscht: ${room.name} mit einer Sache',
      final n => 'Gelöscht: ${room.name} mit $n Sachen',
    }, undo: () => db.restoreRoom(room.id, inside));
  }

  Room? _named(String name) => _stand!.rooms.where((r) => sameName(r.name, name)).firstOrNull;

  Future<void> _addRoom(String name) async {
    final there = _named(name);
    if (there != null) return snack(context, '${there.name} gibt es schon.');
    await addRoom(db, name, _ideas!.named(name)?.chores ?? const []);
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: householdHeading,
      photo: 'haushalt',
      line: stand == null ? null : roomCount(stand.rooms.length),
      children: [
        if (stand != null && stand.rooms.isEmpty) ...[
          const SoftNote('Such dir aus, was dazugehört. In Heute steht dann ab und zu eine kleine Sache davon.'),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton.icon(
              onPressed: () => openSetup(context, db),
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Räume auswählen'),
            ),
          ),
        ],
        if (stand != null && stand.rooms.isNotEmpty) ...[
          if (RoundScope.maybeOf(context) != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 14),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _startRound,
                  icon: Symbol(
                    Sym.broom,
                    size: iconSize(context),
                    ink: Palette.of(context).ink,
                    spark: Palette.of(context).chip,
                  ),
                  label: const Text(roundWord),
                ),
              ),
            ),
          for (final room in stand.rooms) _roomCard(room, stand),
          Padding(
            key: const ValueKey('raum'),
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: AddName(
              what: 'Raum',
              spoken: 'Neuer Raum',
              hint: 'Eigener Raum',
              ideas: [for (final r in _ideas!.rooms) r.name],
              have: [for (final r in stand.rooms) r.name],
              onAdd: _addRoom,
            ),
          ),
        ],
      ],
    );
  }

  Widget _roomCard(Room room, _Stand stand) {
    final p = Palette.of(context);
    final chores = stand.chores[room.id] ?? const <Task>[];
    return Panel(
      key: ValueKey(room.id),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            container: true,
            button: true,
            header: true,
            label: '${room.name}, umbenennen oder löschen',
            excludeSemantics: true,
            onTap: () => _change(room),
            child: InkWell(
              onTap: () => _change(room),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 22, 4),
                  child: Row(
                    children: [
                      Expanded(child: Text(room.name, style: cardTitle(context))),
                      const SizedBox(width: 12),
                      Icon(Icons.edit_rounded, size: iconSize(context), color: p.inkSoft),
                    ],
                  ),
                ),
              ),
            ),
          ),
          for (final t in chores) _choreRow(t, stand),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 14),
            child: _AddChore(
              room: room.name,
              ideas: _ideas!.choresFor(room.name),
              have: [for (final t in chores) t.title],
              onAdd: (chore) => addChore(db, room.id, chore),
            ),
          ),
        ],
      ),
    );
  }

  Widget _choreRow(Task t, _Stand stand) {
    final last = stand.last[t.id];
    final done = last == stand.day;
    return TrackRow(
      key: ValueKey(t.id),
      area: t.area,
      sym: taskSym(t.title),
      // in der Karte bräche „Arbeitsfläche“ sonst mitten im Wort
      cover: roomForSymbol(context),
      title: t.title,
      meta: choreLine(t, last: last == null ? null : lastDone(last, stand.day, every: t.everyN)),
      titleColor: done ? Palette.of(context).inkSoft : null,
      struck: done,
      onTap: () => _open(t),
      trailing: CheckRing(
        done: done,
        label: done ? '${t.title}, erledigt. Zurücknehmen' : '${t.title} abhaken',
        onTap: () => _ring(t, stand.day, done: done),
      ),
    );
  }
}

class _AddChore extends StatefulWidget {
  const _AddChore({required this.room, required this.ideas, required this.have, required this.onAdd});

  final String room;
  final List<ChoreIdea> ideas;
  final List<String> have;
  final FutureOr<void> Function(ChoreIdea chore) onAdd;

  @override
  State<_AddChore> createState() => _AddChoreState();
}

class _AddChoreState extends State<_AddChore> {
  int? _minutes;

  ChoreIdea? _idea(String title) => widget.ideas.where((c) => sameName(c.title, title)).firstOrNull;

  Future<void> _own(String title) async {
    final idea = _idea(title);
    await widget.onAdd((title: idea?.title ?? title, every: idea?.every ?? 7, minutes: _minutes ?? idea?.minutes));
    if (mounted) setState(() => _minutes = null);
  }

  @override
  Widget build(BuildContext context) => AddName(
    what: 'Sache',
    spoken: 'Neue Sache für ${widget.room}',
    hint: 'Eigene Sache',
    ideas: [for (final c in widget.ideas) c.title],
    have: widget.have,
    onAdd: (title) => widget.onAdd(_idea(title)!),
    onOwn: _own,
    extra: MinutesField(minutes: _minutes, onChanged: (min) => setState(() => _minutes = min)),
  );
}

// gibt den neuen Namen zurück, leer heißt löschen
class _RoomSheet extends StatefulWidget {
  const _RoomSheet(this.name);

  final String name;

  @override
  State<_RoomSheet> createState() => _RoomSheetState();
}

class _RoomSheetState extends State<_RoomSheet> {
  late final _name = TextEditingController(text: widget.name);

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final name = _name.text.trim();
    return FormSheet(
      changed: name != widget.name,
      foot: FilledButton.icon(
        onPressed: name.isEmpty ? null : () => Navigator.pop(context, name),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Raum ändern', style: Theme.of(context).textTheme.headlineSmall)),
        const Heading('Name'),
        Semantics(
          label: 'Name',
          child: TextField(
            controller: _name,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Höchstens 40 Zeichen', counterText: ''),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => Navigator.pop(context, ''),
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
            label: const Text('Raum löschen'),
          ),
        ),
      ],
    );
  }
}
