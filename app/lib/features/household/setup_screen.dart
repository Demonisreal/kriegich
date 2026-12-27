import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/tasks.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/section_card.dart';
import '../tasks/labels.dart';
import '../therapy/name_list.dart';
import '../today/today.dart' show ruleOf;
import 'rooms.dart';

Future<void> openSetup(BuildContext context, AppDb db) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SetupScreen(db: db)));

// Räume auswählen und vorhandene Aufgaben einem davon zuordnen, gespeichert wird erst mit „Fertig“
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  RoomIdeas? _ideas;
  List<Task> _tasks = const [];
  // Chips in dieser Reihenfolge, eigene Räume hängen hinten an
  final _names = <String>[];
  final _chosen = <String>{};
  final _into = <String, String>{};
  final _typed = TextEditingController();
  bool _busy = false;
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final ideas = await loadRoomIdeas();
    final tasks = await widget.db.liveTasks();
    if (!mounted) return;
    setState(() {
      _ideas = ideas;
      _tasks = [
        for (final t in tasks)
          if (t.area == Area.haushalt && t.repeatKind == RepeatKind.everyNDays) t,
      ];
      _names.addAll([
        for (final r in ideas.rooms)
          if (r.chores.isNotEmpty) r.name,
      ]);
    });
  }

  void _toggle(String name, bool on) => setState(() {
    if (on) {
      _chosen.add(name);
    } else {
      _chosen.remove(name);
      _into.removeWhere((_, room) => room == name);
    }
  });

  void _own(String name) => setState(() {
    final known = _names.where((n) => sameName(n, name)).firstOrNull;
    if (known == null) _names.add(name);
    _chosen.add(known ?? name);
  });

  Future<void> _leave() async {
    if (await askDiscard(context) && mounted) Navigator.pop(context);
  }

  Future<void> _save() async {
    final typed = _typed.text.trim();
    if (typed.isNotEmpty) {
      _own(typed);
      _typed.clear();
    }
    if (_chosen.isEmpty) return setState(() => _tried = true);
    setState(() => _busy = true);
    final db = widget.db;
    try {
      await db.transaction(() async {
        for (final name in _names.where(_chosen.contains)) {
          final moved = _tasks.where((t) => _into[t.id] == name);
          // neben einer umgezogenen Aufgabe stünde dieselbe Arbeit sonst zweimal da
          final room = await addRoom(db, name, moved.isEmpty ? _ideas!.named(name)?.chores ?? const [] : const []);
          for (final t in moved) {
            await moveInto(db, t, room);
          }
        }
      });
      if (mounted) closeRoute(context);
    } catch (e) {
      logCause('Räume nicht angelegt', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final sides = sideInset(context);
    final ideas = _ideas;
    final chosen = _names.where(_chosen.contains).toList();
    final soft = type.bodySmall!.copyWith(color: p.inkSoft);

    return SaveScope(
      busy: _busy,
      changed: _chosen.isNotEmpty,
      onLeave: _leave,
      child: Scaffold(
        appBar: AppBar(title: const Text('Haushalt einrichten')),
        body: ideas == null
            ? null
            // läuft unten aus wie der Editor
            : ShaderMask(
                blendMode: BlendMode.dstIn,
                shaderCallback: (rect) => LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: const [Colors.black, Colors.transparent],
                  stops: [1 - 24 / rect.height, 1],
                ).createShader(rect),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sides,
                  children: [
                    SectionCard(
                      heading: 'Was gehört zu deinem Haushalt?',
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final name in _names)
                              FilterChip(
                                label: Text(name),
                                selected: _chosen.contains(name),
                                onSelected: (on) => _toggle(name, on),
                              ),
                          ],
                        ),
                        AddName(
                          what: 'Raum',
                          spoken: 'Neuer Raum',
                          hint: 'Eigener Raum',
                          ideas: [
                            for (final r in ideas.rooms)
                              if (r.chores.isEmpty) r.name,
                          ],
                          have: _names,
                          onAdd: _own,
                          text: _typed,
                          // „Fertig“ steht schon unten und speichert alles
                          close: 'Zuklappen',
                        ),
                        Text('Passende Sachen schlägt Kriegich dir vor. Du kannst später alles ändern.', style: soft),
                      ],
                    ),
                    if (_tasks.isNotEmpty && chosen.isNotEmpty)
                      SectionCard(
                        heading: 'Diese Aufgaben hast du schon',
                        children: [
                          Text(
                            'In einem Raum haben sie keine Uhrzeit, keinen Kalendertermin und erinnern nicht mehr.',
                            style: soft,
                          ),
                          for (final t in _tasks) _Move(task: t, rooms: chosen, into: _into[t.id], onPicked: _assign),
                        ],
                      ),
                  ],
                ),
              ),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sides,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_tried && _chosen.isEmpty) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        'Such dir noch mindestens einen Raum aus.',
                        style: type.bodyLarge!.copyWith(color: p.inkSoft),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton.icon(
                    onPressed: _busy || ideas == null ? null : _save,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.check_rounded, size: iconSize(context)),
                    label: const Text('Fertig'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _assign(Task t, String? room) => setState(() => room == null ? _into.remove(t.id) : _into[t.id] = room);
}

class _Move extends StatelessWidget {
  const _Move({required this.task, required this.rooms, required this.into, required this.onPicked});

  final Task task;
  final List<String> rooms;
  final String? into;
  final void Function(Task task, String? room) onPicked;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(task.title, style: type.titleMedium),
          Text(repeatLabel(ruleOf(task)), style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final room in [null, ...rooms])
                ChoiceChip(
                  label: Text(
                    room ?? 'So lassen',
                    semanticsLabel: room == null ? '${task.title} so lassen' : '${task.title} in $room',
                  ),
                  selected: into == room,
                  onSelected: (_) => onPicked(task, room),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
