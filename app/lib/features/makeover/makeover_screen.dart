import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/makeover.dart';
import '../../src/rust/api/makeover.dart';
import '../../src/rust/api/motivation.dart' show DayStatus;
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';
import '../today/track.dart' show TapPause;
import 'makeover.dart';
import 'when_sheet.dart';

const _budgets = [0, 20, 50];

class MakeoverScreen extends StatefulWidget {
  const MakeoverScreen({super.key, required this.db, required this.live, this.rooms = loadRooms});

  final AppDb db;
  final ValueListenable<Today?> live;
  final Future<List<SketchRoom>> Function() rooms;

  @override
  State<MakeoverScreen> createState() => _MakeoverScreenState();
}

class _MakeoverScreenState extends State<MakeoverScreen> {
  MakeoverStand? _stand;
  List<SketchRoom>? _rooms;
  bool _failed = false;
  int _loads = 0;
  int _at = 0;
  int _euros = 0;
  bool _noDrill = true;
  bool _noPaint = false;
  // je Raum die Stelle in der Reihe
  final _further = <int, int>{};
  bool _asking = false;
  final _taps = TapPause();
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  bool get _quiet => widget.live.value?.standing?.quietToday ?? false;

  @override
  void initState() {
    super.initState();
    _changes = db.makeoverChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    // bringt auch den neuen Tag und den Ruhetag
    widget.live.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.live.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final rooms = _rooms ?? await widget.rooms();
      final stand = await loadMakeover(db);
      if (!mounted || mine != _loads) return;
      setState(() {
        _rooms = rooms;
        _stand = stand;
        _failed = false;
      });
    } catch (e) {
      logCause('Zimmer nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(makeoverOn: Value(on)));
    } catch (e) {
      logCause('Zimmer nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  void _filter(VoidCallback set) => setState(() {
    set();
    _further.clear();
  });

  void _next(int further) {
    // die Karte ändert ihre Höhe, der zweite Tipp träfe „Machen“
    if (_taps.blocks('next', const Duration(milliseconds: 400))) return;
    setState(() => _further[_at] = further);
  }

  Future<void> _start(RoomSketch sketch) async {
    if (_asking) return;
    _asking = true;
    final laid = await showWhenSheet(
      context,
      db,
      sketch,
      day: _stand!.day,
      later: _quiet || widget.live.value?.standing?.today == DayStatus.reached,
    );
    _asking = false;
    if (laid != null && mounted) snack(context, laid.text, undo: () => _undo(laid.undo));
  }

  Future<void> _undo(Future<void> Function() undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Rückgängig ging nicht', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: makeoverTitle,
      photo: 'zimmer',
      line: stand == null ? null : makeoverLine(stand),
      children: [
        if (_failed) LoadFailed(padding: const EdgeInsets.only(top: 4), onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: makeoverHeading, off: makeoverOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ..._content(stand, _rooms!),
      ],
    );
  }

  List<Widget> _content(MakeoverStand stand, List<SketchRoom> rooms) {
    final room = rooms[_at];
    RoomPick? pick(RoomLimits limits) =>
        sketchFor(room, stand, limits: limits, quiet: _quiet, further: _further[_at] ?? 0);
    final picked = pick(RoomLimits(cents: _euros * 100, noDrill: _noDrill, noPaint: _noPaint));
    final running = [
      for (final s in stand.started)
        if (s.running) s.title,
    ];
    return [
      const Heading('Welcher Raum?', padding: EdgeInsets.fromLTRB(4, 0, 4, 8)),
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (i, r) in rooms.indexed)
              PickChip(r.name, selected: i == _at, onSelected: (_) => setState(() => _at = i)),
          ],
        ),
      ),
      if (picked != null)
        _SketchCard(
          sketch: room.ideas.firstWhere((i) => i.title == picked.id),
          onStart: _start,
          onNext: switch (picked.next) {
            final next? => () => _next(next),
            null => null,
          },
        )
      else
        _nothing(
          dearer: pick(RoomLimits(cents: _budgets.last * 100, noDrill: _noDrill, noPaint: _noPaint)) != null,
          left: pick(RoomLimits(cents: _budgets.last * 100, noDrill: false, noPaint: false)) != null,
        ),
      if (running.isNotEmpty) SoftNote(runningText(running)),
      const Heading('Was darf es kosten?', padding: groupHeading),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final euros in _budgets)
            PickChip(
              euros == 0 ? '0\u00a0€' : 'bis $euros\u00a0€',
              selected: euros == _euros,
              onSelected: (_) => _filter(() => _euros = euros),
            ),
        ],
      ),
      const Heading('Mietwohnung?', padding: groupHeading),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          PickChip('Ohne Bohren', selected: _noDrill, onSelected: (on) => _filter(() => _noDrill = on)),
          PickChip('Ohne Streichen', selected: _noPaint, onSelected: (on) => _filter(() => _noPaint = on)),
        ],
      ),
    ];
  }

  // „Ohne Bohren“ und „Ohne Streichen“ stellt nur Mika selbst um
  Widget _nothing({required bool dearer, required bool left}) => Panel(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(switch ((dearer, left)) {
          (true, _) => 'Dafür passt gerade keine Idee.',
          (_, true) => 'Hier gibt es nur noch Ideen mit Bohren oder Streichen.',
          _ => 'Die Ideen für diesen Raum hast du alle schon angelegt.',
        }, style: Theme.of(context).textTheme.bodyLarge),
        if (dearer) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => _filter(() => _euros = _budgets.last),
            icon: Icon(Icons.visibility_outlined, size: iconSize(context)),
            label: const Text('Alles zeigen'),
          ),
        ],
      ],
    ),
  );
}

class _SketchCard extends StatelessWidget {
  const _SketchCard({required this.sketch, required this.onStart, required this.onNext});

  final RoomSketch sketch;
  final ValueChanged<RoomSketch> onStart;
  // null, wenn es keine andere gibt
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    final icon = iconSize(context);
    return Panel(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(liveRegion: true, header: true, child: Text(sketch.title, style: cardTitle(context))),
          const SizedBox(height: 4),
          Text(sketch.effect, style: type.bodyLarge),
          const SizedBox(height: 6),
          Text(sketchMeta(sketch).join(roomForSymbol(context) ? ' · ' : '\n'), style: soft),
          const SizedBox(height: 14),
          for (final (i, s) in sketch.plan.indexed) _Step(number: i + 1, step: s),
          if (sketch.buys.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(sketch.buys.length == 1 ? 'Der Preis ist geschätzt.' : 'Die Preise sind geschätzt.', style: soft),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: () => onStart(sketch),
                icon: Icon(Icons.add_rounded, size: icon),
                label: Text('Machen', semanticsLabel: '${sketch.title} machen'),
              ),
              if (onNext case final next?)
                OutlinedButton.icon(
                  onPressed: next,
                  icon: Icon(Icons.refresh_rounded, size: icon),
                  label: const Text('Andere Idee'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({required this.number, required this.step});

  final int number;
  final SketchStep step;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: withText(context, 30),
              child: Text('$number.', style: type.titleMedium),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(step.text, style: type.bodyLarge),
                  Text(
                    step.euros == null ? minutesText(step.minutes!) : eurosText([step.euros!]),
                    style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
