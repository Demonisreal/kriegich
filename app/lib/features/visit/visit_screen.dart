import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/visits.dart';
import '../../src/rust/api/visit.dart';
import '../../theme.dart';
import '../../wake/wake.dart' show PluginWaker;
import '../account/server_scope.dart';
import '../food/dish_screen.dart' show openDish;
import '../food/food.dart' show dayName;
import '../food/shopping_screen.dart';
import '../history/form_sheet.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart';
import '../tasks/task_sym.dart';
import '../therapy/name_list.dart';
import '../today/today.dart' show Today;
import '../today/track.dart';
import 'visit.dart';
import 'visit_sheet.dart';

const canceledNote = 'Absagen ist in Ordnung.';
const canceledDish = 'Das Gericht bleibt im Essensplan, die Einkäufe auf der Liste.';

class VisitScreen extends StatefulWidget {
  const VisitScreen({
    super.key,
    required this.db,
    required this.live,
    required this.calendars,
    required this.id,
    this.now = DateTime.now,
  });

  final AppDb db;
  final ValueListenable<Today?> live;
  final Calendars calendars;
  final String id;
  final DateTime Function() now;

  @override
  State<VisitScreen> createState() => _VisitScreenState();
}

typedef _Stand = ({
  Visit visit,
  List<VisitStep> steps,
  String day,
  String visitDay,
  int dayStartMin,
  // steht an dem Tag im Essensplan
  Dish? dish,
  bool foodOn,
});

class _VisitScreenState extends State<VisitScreen> {
  _Stand? _stand;
  bool _failed = false;
  bool _open = false;
  int _loads = 0;
  // abgehakt rückt die nächste Zeile nach
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.entries.listen((_) => _load());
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
    try {
      final stand = await db.transaction(() async {
        final visit = (await db.liveVisits()).where((v) => v.id == widget.id).firstOrNull;
        if (visit == null) return null;
        final prefs = await db.prefs();
        final start = prefs.dayStartMin;
        final visitDay = appDayOf(visit.at, start);
        return (
          visit: visit,
          steps: await db.stepsOf(visit.id),
          day: await db.today(),
          visitDay: visitDay,
          dayStartMin: start,
          dish: [
            for (final (_, d) in await db.planBetween(visitDay, visitDay))
              if (d.id == visit.dishId) d,
          ].firstOrNull,
          foodOn: prefs.foodOn,
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = stand ?? _stand;
      });
    } catch (e) {
      logCause('Besuch nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // schreibt und bietet danach „Rückgängig“ an
  Future<bool> _do(String key, String text, Future<Future<void> Function()> Function() write) async {
    if (_taps.blocks(key)) return false;
    try {
      final back = await write();
      if (mounted) offerUndo(context, text, back);
      return true;
    } catch (e) {
      _taps.free(key);
      logCause('Besuch nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
      return false;
    }
  }

  Future<void> _ring(VisitStep s) {
    final done = s.doneAt == null;
    final text = done ? 'Erledigt: ${s.title}' : 'Wieder offen: ${s.title}';
    return _do(s.id, text, () => db.tickStep(s.id, done: done));
  }

  Future<void> _step(VisitStep s) async {
    final minutes = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => StepSheet(title: s.title, minutes: s.minutes, drop: true),
    );
    if (minutes == null || minutes == s.minutes || !mounted) return;
    if (minutes == 0) {
      await _do('weg', 'Weggelassen: ${s.title}', () async {
        await db.dropStep(s.id);
        return () => db.dropStep(s.id, deleted: false);
      });
      return;
    }
    await _do('min', '${s.title}: ${minutesText(minutes)}', () async {
      await db.setStepMinutes(s.id, minutes);
      return () => db.setStepMinutes(s.id, s.minutes);
    });
  }

  Future<void> _edit(Visit v, List<VisitStep> steps) async {
    if (_open) return;
    _open = true;
    try {
      final back = await showVisitSheet(context, db, widget.calendars, now: widget.now, visit: v, steps: steps);
      if (back != null && mounted) offerUndo(context, 'Der Plan steht.', back);
    } finally {
      _open = false;
    }
  }

  Future<void> _cancel(_Stand stand) =>
      _do('absagen', [canceledNote, if (stand.dish != null) canceledDish].join(' '), () async {
        await db.cancelVisit(stand.visit.id);
        return () => db.cancelVisit(stand.visit.id, canceled: false);
      });

  Future<void> _delete(Visit v) async {
    final text = 'Gelöscht: ${v.who.isEmpty ? visitHeading : v.who}';
    final gone = await _do('löschen', text, () => db.deleteVisit(v.id));
    if (gone && mounted) closeRoute(context);
  }

  // null, wenn nichts mehr offen ist oder die Zeit schon läuft; dann wäre der Satz nur Druck
  String? _begin(_Stand stand, List<VisitStep> open) {
    final left = open.where((s) => !s.spare).fold(0, (sum, s) => sum + s.minutes);
    if (stand.day != stand.visitDay || left == 0) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(beginAt(atMs: stand.visit.at.millisecondsSinceEpoch, minutes: left));
    if (at.isBefore(widget.now())) return null;
    return 'Fang gegen ${clock(at.hour * 60 + at.minute)} an, dann passt es.';
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final v = stand?.visit;
    return SectionPage(
      title: visitHeading,
      photo: 'besuch',
      line: stand == null
          ? null
          : [
              if (v!.who.isNotEmpty) v.who,
              visitWhen(v.at, stand.day, stand.dayStartMin),
              if (v.canceledAt != null) 'Abgesagt',
            ].join(' · '),
      children: [
        if (stand == null) ...[
          if (_failed) LoadFailed(onRetry: _load),
        ] else if (isOver(v!, widget.now()))
          ..._over(stand)
        else
          ..._plan(stand),
      ],
    );
  }

  List<Widget> _over(_Stand stand) {
    final done = [
      for (final s in stand.steps)
        if (s.doneAt != null) s,
    ];
    final canceled = stand.visit.canceledAt != null;
    return [
      if (canceled) const SoftNote(canceledNote),
      if (done.isNotEmpty && !canceled) _group(stand, 'Erledigt', done, fixed: true),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _delete(stand.visit),
          icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
          label: const Text('Löschen'),
        ),
      ),
    ];
  }

  List<Widget> _plan(_Stand stand) {
    final v = stand.visit;
    final shown = [
      for (final s in stand.steps)
        if (s.must || !v.mustOnly) s,
    ];
    final open = [
      for (final s in shown)
        if (s.doneAt == null) s,
    ];
    final rest = stand.steps.any((s) => !s.must);
    final groups = <String, List<VisitStep>>{};
    for (final s in shown) {
      if (s.spare) continue;
      // was von gestern offen ist, steht ohne ein Wort bei heute
      final day = s.doneAt == null && s.day.compareTo(stand.day) < 0 ? stand.day : s.day;
      groups.putIfAbsent(day, () => []).add(s);
    }
    final spare = [
      for (final s in shown)
        if (s.spare) s,
    ];
    return [
      if (_begin(stand, open) case final line?) SoftNote(line),
      if (open.isEmpty) const SoftNote('Mehr brauchst du nicht zu machen.'),
      if (rest || open.isNotEmpty)
        Padding(
          key: const ValueKey('knoepfe'),
          padding: const EdgeInsets.only(bottom: 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (rest)
                OutlinedButton.icon(
                  onPressed: () =>
                      _do('nötig', v.mustOnly ? 'Alles ist wieder da.' : 'Nur noch das Nötigste.', () async {
                        await db.onlyMust(v.id, !v.mustOnly);
                        return () => db.onlyMust(v.id, v.mustOnly);
                      }),
                  icon: Icon(v.mustOnly ? Icons.unfold_more_rounded : Icons.filter_1_rounded, size: iconSize(context)),
                  label: Text(v.mustOnly ? 'Alles zeigen' : 'Nur das Nötigste'),
                ),
              if (open.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => _do('reicht', 'Das reicht so.', () => db.dropOpenSteps(v.id)),
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Reicht so'),
                ),
            ],
          ),
        ),
      for (final day in groups.keys.toList()..sort()) _group(stand, dayName(day, stand.day), groups[day]!),
      if (spare.isNotEmpty) _group(stand, 'Wenn noch Luft ist', spare),
      Padding(
        key: const ValueKey('dazu'),
        padding: const EdgeInsets.fromLTRB(4, 6, 4, 14),
        child: AddName(
          what: 'Etwas dazuschreiben',
          spoken: 'Schritt dazuschreiben',
          hint: 'Eigener Schritt',
          ideas: visitExtras,
          have: [for (final s in stand.steps) s.title],
          onAdd: (title) => db.addStep(v.id, title, stand.visitDay),
        ),
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _edit(v, stand.steps),
            icon: Icon(Icons.edit_rounded, size: iconSize(context)),
            label: const Text('Ändern'),
          ),
          TextButton.icon(
            onPressed: () => _cancel(stand),
            icon: Icon(Icons.event_busy_rounded, size: iconSize(context)),
            label: const Text('Besuch absagen'),
          ),
        ],
      ),
    ];
  }

  Widget _group(_Stand stand, String heading, List<VisitStep> steps, {bool fixed = false}) => Panel(
    key: ValueKey(heading),
    padding: EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
          child: Semantics(header: true, child: Text(heading, style: cardTitle(context))),
        ),
        for (final s in steps) ...[
          _row(s, stand.dish?.name, fixed: fixed),
          if (!fixed && s.doneAt == null && stand.foodOn)
            if (s.title == shopStep)
              _button(Icons.shopping_cart_rounded, 'Einkaufsliste', _shop)
            else if (stand.dish case final dish? when s.title == cookStep)
              _button(Icons.menu_book_rounded, 'Rezept', () => openDish(context, db, widget.live, dish)),
        ],
        const SizedBox(height: 6),
      ],
    ),
  );

  Future<void> _shop() {
    final account = ServerScope.maybeOf(context)?.link.syncer.account;
    return Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ShoppingScreen(
          db: db,
          ai: account == null ? null : (account: account, photos: PhotoKit(waker: PluginWaker())),
        ),
      ),
    );
  }

  // bündig mit dem Text der Zeile darüber
  Widget _button(IconData icon, String word, VoidCallback onTap) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: EdgeInsets.only(left: roomForSymbol(context) ? 70 : 8, bottom: 4),
      child: TextButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: iconSize(context)),
        label: Text(word),
      ),
    ),
  );

  Widget _row(VisitStep s, String? dish, {required bool fixed}) {
    final done = s.doneAt != null;
    return TrackRow(
      key: ValueKey(s.id),
      area: stepArea(s.title),
      sym: taskSym(s.title),
      cover: roomForSymbol(context),
      title: s.title,
      meta: [if (s.title == cookStep) ?dish, minutesText(s.minutes)].join(' · '),
      titleColor: done ? Palette.of(context).inkSoft : null,
      struck: done,
      onTap: fixed || done ? null : () => _step(s),
      trailing: fixed
          ? null
          : CheckRing(
              done: done,
              label: done ? '${s.title}, erledigt. Zurücknehmen' : '${s.title} abhaken',
              onTap: () => _ring(s),
            ),
    );
  }
}

void offerUndo(BuildContext context, String text, Future<void> Function() back) {
  // die Snackbar steht noch da, wenn diese Seite schon zu ist
  final below = Navigator.of(context).context;
  snack(
    context,
    text,
    undo: () async {
      try {
        await back();
      } catch (e) {
        logCause('Besuch nicht zurückgenommen', e);
        if (below.mounted) snack(below, notSaved);
      }
    },
  );
}

// gibt die Minuten zurück, 0 heißt „Weglassen“
class StepSheet extends StatefulWidget {
  const StepSheet({super.key, required this.title, required this.minutes, this.drop = false});

  final String title;
  final int minutes;
  final bool drop;

  @override
  State<StepSheet> createState() => _StepSheetState();
}

class _StepSheetState extends State<StepSheet> {
  late var _fives = widget.minutes ~/ 5;

  void _close(int minutes) {
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context, minutes);
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    foot: FilledButton.icon(
      onPressed: () => _close(_fives * 5),
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: const Text('Fertig'),
    ),
    children: [
      Semantics(header: true, child: Text(widget.title, style: Theme.of(context).textTheme.headlineSmall)),
      const Heading('Dauer'),
      CountStepper(
        label: 'Dauer',
        count: _fives,
        min: 1,
        max: 24,
        text: (n) => minutesText(n * 5),
        lessTip: 'Kürzer',
        moreTip: 'Länger',
        onChanged: (n) => setState(() => _fives = n),
      ),
      if (widget.drop) ...[
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _close(0),
            icon: Icon(Icons.remove_circle_outline_rounded, size: iconSize(context)),
            label: const Text('Weglassen'),
          ),
        ),
      ],
    ],
  );
}
