import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../cook/bells.dart';
import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../src/rust/api/batch.dart';
import '../../theme.dart';
import '../money/money.dart' show Done;
import '../purchases/purchases.dart' show showUndo;
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../today/track.dart' show TapPause;
import 'batch.dart';
import 'batch_muted.dart';
import 'batch_share_sheet.dart';
import 'batch_times_screen.dart';
import 'in_shop_screen.dart' show screenChannel;

const _more = Duration(minutes: 5);

Future<void> openCookRun(BuildContext context, AppDb db) =>
    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => BatchRunScreen(db: db)));

// ohne die Gerichte, deren Schritte inzwischen fehlen
Future<List<SharePart>> cookParts(AppDb db, CookDayRow row, List<TimedDish> timed) async => [
  for (final pick in picksOf(row))
    if (cookDish(await db.dish(pick.dish), await db.dishLines(pick.dish), timed) case final dish?)
      (pick: pick, dish: dish),
];

// gleicht Kotlin mit dem Ablauf ab und nennt die Timer, die trotzdem nicht klingeln
Future<Set<String>> ringWaits(AppDb db, CookBells bells, DateTime Function() now) async {
  List<CookWait> running(CookRunRow? run) => [
    if (run != null)
      for (final wait in waitsOf(run))
        if (wait.leftMin(now()) > 0) wait,
  ];
  try {
    // zuerst Kotlin: ein Timer, der dazwischen dazukommt, sähe sonst überzählig aus
    final ends = await bells.ends();
    final run = await db.cookRun();
    if (run == null) {
      if (ends.isNotEmpty) await bells.clear();
      return const {};
    }
    await db.moveWaits(ends);
    final old = ends.keys.toSet().difference({for (final wait in waitsOf(run)) wait.id});
    if (old.isNotEmpty) await bells.stop(old);
    final lost = [
      for (final wait in running(run))
        if (!ends.containsKey(wait.id)) wait,
    ];
    if (lost.isEmpty) return const {};
    final picks = picksOf((await db.cookDay(run.cookDayId))!);
    final timed = await loadCookTimes();
    for (final wait in lost) {
      final dish = await db.dish(picks[wait.dish].dish);
      final read = cookDish(dish, await db.dishLines(dish.id), timed);
      final name = read == null ? dish.name : potWord(read, stepNow(read, wait.step, wait.key) ?? wait.step);
      await bells.start(wait.id, name, wait.leftMin(now()), off: wait.off);
    }
    return const {};
  } catch (e) {
    logCause('Kochtimer nicht abgeglichen', e);
    return {for (final wait in running(await db.cookRun().onError((_, _) => null))) wait.id};
  }
}

class BatchRunScreen extends StatefulWidget {
  const BatchRunScreen({super.key, required this.db, this.now = DateTime.now});

  final AppDb db;
  final DateTime Function() now;

  static bool get open => _BatchRunScreenState._shown > 0;

  @override
  State<BatchRunScreen> createState() => _BatchRunScreenState();
}

typedef _Run = ({CookDayRow row, List<SharePart> parts, Stove stove, List<TimedDish> timed, BatchPlanned planned});

class _BatchRunScreenState extends State<BatchRunScreen> with WidgetsBindingObserver {
  // beim Wechsel liegen kurz zwei Seiten übereinander
  static var _shown = 0;

  _Run? _run;
  bool _over = false;
  bool _failed = false;
  // Schritte fehlen, die Nummern im Ablauf stimmen nicht mehr
  bool _stale = false;
  bool _awake = false;
  Set<String> _deaf = const {};
  bool _busy = false;
  int _loads = 0;
  Timer? _tick;
  Map<String, String> _told = const {};
  BatchStep? _held;
  String? _heldText;
  Set<String> _heldBy = const {};
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  StreamSubscription<void>? _changes;
  StreamSubscription<void>? _rung;
  late final CookBells? _bells = CookScope.maybeOf(context);

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _shown++;
    WidgetsBinding.instance.addObserver(this);
    _changes = db.foodChanges.listen((_) => _load());
    _rung = _bells?.changes.listen((_) => _resume());
    unawaited(_resume());
  }

  @override
  void dispose() {
    _tick?.cancel();
    _changes?.cancel();
    _rung?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (--_shown == 0) unawaited(_keepOn(false));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_resume());
  }

  Future<void> _keepOn(bool on) async {
    if (on == _awake) return;
    _awake = on;
    try {
      await screenChannel.invokeMethod<void>('keepOn', on);
    } on Exception catch (e) {
      logCause('Bildschirm beim Kochen nicht angelassen', e);
    }
  }

  Future<void> _resume() async {
    await _ring();
    await _load();
  }

  Future<void> _ring() async {
    final bells = _bells;
    if (bells == null) return;
    final deaf = await ringWaits(db, bells, widget.now);
    if (mounted && !setEquals(deaf, _deaf)) setState(() => _deaf = deaf);
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final run = await db.cookRun();
      final row = run == null ? null : await db.cookDay(run.cookDayId);
      if (run == null || row == null) {
        // ohne seinen Kochtag käme man sonst nie wieder heraus
        if (run != null) await db.endCookRun();
        if (!mounted || mine != _loads) return;
        setState(() => _over = true);
        return await _keepOn(false);
      }
      final timed = _run?.timed ?? await loadCookTimes();
      final parts = await cookParts(db, row, timed);
      final stove = stoveOf(run, row, [for (final part in parts) part.dish]);
      if (stove == null) {
        if (!mounted || mine != _loads) return;
        setState(() {
          _run = null;
          _stale = true;
          _over = false;
          _failed = false;
        });
        return await _keepOn(false);
      }
      final planned = await _replanned(parts, stove);
      if (!mounted || mine != _loads) return;
      setState(() {
        _run = (row: row, parts: parts, stove: stove, timed: timed, planned: planned);
        _hold();
        _stale = false;
        _over = false;
        _failed = false;
      });
      unawaited(_keepOn(true));
      _tell();
      _wind();
    } catch (e) {
      logCause('Ablauf nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<BatchPlanned> _replanned(List<SharePart> parts, Stove stove) {
    final dishes = [for (final part in parts) part.dish];
    return batchPlan(
      dishes: [for (final part in parts) part.dish.batch],
      underway: underway(stove, dishes, widget.now()),
    );
  }

  // der Schritt in der Hand bleibt stehen, bis er fertig ist oder etwas anderes klingelt
  void _hold() {
    final steps = _run!.planned.plan?.steps ?? const <BatchStep>[];
    final ended = _ended;
    final kept = _held == null || !setEquals(ended, _heldBy)
        ? null
        : steps
              .where((s) => s.act == _held!.act && s.dish == _held!.dish && s.step == _held!.step)
              // im geänderten Rezept kann unter der Nummer etwas anderes stehen
              .where((s) => stepText(s, _run!.parts) == _heldText)
              .firstOrNull;
    _heldBy = ended;
    final first = steps.firstOrNull;
    // eine Pause und das Warten rechnet der Plan jedes Mal neu
    _held = kept ?? (first == null || first.act == BatchAct.break_ || first.startMin > 0 ? null : first);
    _heldText = _held == null ? null : stepText(_held!, _run!.parts);
  }

  // zur nächsten vollen Minute einer Restzeit
  void _wind() {
    _tick?.cancel();
    final now = widget.now();
    var next = const Duration(minutes: 1);
    for (final wait in _run!.stove.waits) {
      final left = wait.end.difference(now);
      if (left <= Duration.zero) continue;
      final part = Duration(milliseconds: left.inMilliseconds % 60000 + 50);
      if (part < next) next = part;
    }
    // klingelt einer nicht, versucht es die Seite jede Minute neu
    _tick = Timer(next, _deaf.isEmpty ? _load : _resume);
  }

  // je Timer der erste Handgriff, der danach kommt
  void _tell() {
    final (row: _, :parts, :stove, timed: _, :planned) = _run!;
    final now = widget.now();
    final steps = planned.plan?.steps ?? const <BatchStep>[];
    final next = <String, String>{};
    for (final wait in stove.waits) {
      final left = wait.leftMin(now);
      final after = steps.where((s) => s.act != BatchAct.break_ && s.dish == wait.dish && s.startMin >= left);
      if (after.isNotEmpty) next[wait.id] = stepText(after.first, parts);
    }
    if (next.toString() == _told.toString()) return;
    _told = next;
    _bells?.then(next).catchError((Object e) => logCause('Nächster Schritt nicht an die Meldung', e));
  }

  // was beim Klingeln stehen blieb, ist mit dem nächsten Tipp gesehen
  Set<String> get _ended => {
    for (final wait in _run!.stove.waits)
      if (wait.leftMin(widget.now()) == 0) wait.id,
  };

  Future<void> _mark(CookMark mark, {CookWait? wait, Set<String> drop = const {}, String? told}) async {
    if (_busy || _taps.blocks('fertig')) return;
    setState(() => _busy = true);
    final gone = {..._ended, ...drop};
    try {
      final undo = await db.markCook(mark, wait: wait, drop: gone);
      if (undo != null) await _ring();
      await _load();
      if (undo != null && told != null && mounted) {
        final text = [
          told,
          if (wait != null)
            _deaf.contains(wait.id)
                ? 'Der Timer klingelt nicht.'
                : 'Der Timer läuft, ${minutes(wait.leftMin(mark.at))}.',
        ].join(' ');
        snack(context, text, stay: const Duration(seconds: 10), undo: () => _undo(undo));
      }
    } catch (e) {
      logCause('Haken beim Kochen nicht gespeichert', e);
      _taps.free('fertig');
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo(Future<void> Function() undo) async {
    _held = null;
    if (mounted) setState(() => _busy = true);
    try {
      await undo();
      await _ring();
    } catch (e) {
      logCause('Haken beim Kochen nicht zurückgenommen', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ein stummer Timer darf den Haken nicht aufhalten, die Restzeit steht weiter hier
  Future<void> _bell(Future<void> Function(CookBells bells) ring) async {
    final bells = _bells;
    if (bells == null) return;
    try {
      await ring(bells);
    } catch (e) {
      logCause('Kochtimer nicht gestellt', e);
    }
  }

  Future<void> _done(BatchStep step) {
    final now = widget.now();
    final (dish, nth) = (step.dish!, step.step);
    if (nth == null) {
      return _mark(
        CookMark(dish: dish, at: now),
        told: '${_nameOf(dish)} ist abgefüllt.',
      );
    }
    final key = stepKey(step: _run!.parts[dish].dish.steps[nth].text);
    return _mark(
      CookMark(dish: dish, step: nth, key: key, at: now),
      wait: step.waitMin == 0
          ? null
          : CookWait(
              dish: dish,
              step: nth,
              key: key,
              end: now.add(Duration(minutes: step.waitMin)),
              off: step.plateOff == PlateOff.atBell,
            ),
      told: ['Fertig.', if (step.plateOff == PlateOff.now) 'Platte jetzt aus.'].join(' '),
    );
  }

  String _nameOf(int dish) => _run!.parts[dish].dish.dish.name;

  Future<void> _shift(CookWait wait, DateTime end) async {
    if (_taps.blocks(wait.id)) return;
    try {
      await db.moveWaits({wait.id: end});
      await _bell((bells) => end.isAfter(widget.now()) ? bells.longer(wait.id) : bells.stop([wait.id]));
      await _ring();
    } catch (e) {
      logCause('Timer nicht verschoben', e);
      _taps.free(wait.id);
      if (mounted) snack(context, notSaved);
    }
  }

  void _longer(CookWait wait) {
    final now = widget.now();
    unawaited(_shift(wait, (wait.end.isAfter(now) ? wait.end : now).add(_more)));
  }

  List<int> get _unfilled => [
    for (var dish = 0; dish < _run!.parts.length; dish++)
      if (!_run!.stove.marks.any((mark) => mark.dish == dish && mark.step == null)) dish,
  ];

  Future<void> _stop() async {
    final stand = _run;
    if (stand == null) return _quit();
    final open = _unfilled;
    final choice = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _StopSheet(dishes: open.length > 1 ? {for (final dish in open) dish: _nameOf(dish)} : const {}),
    );
    if (!mounted) return;
    switch (choice) {
      case _Stop.away:
        Navigator.pop(context);
      case _Stop.enough:
        await _share(early: true);
      case final int dish:
        await _mark(
          CookMark(dish: dish, out: true, at: widget.now()),
          drop: {
            for (final wait in stand.stove.waits)
              if (wait.dish == dish) wait.id,
          },
          told: '${_nameOf(dish)} ist weggelassen. Schau, ob die Platte aus ist.',
        );
    }
  }

  // ohne lesbaren Ablauf lässt sich nichts verteilen
  Future<void> _quit() async {
    try {
      final run = await db.cookRun();
      if (run == null) return await _load();
      final undo = await db.stopCook((await db.cookDay(run.cookDayId))!);
      await _bell((bells) => bells.clear());
      if (mounted) _leave((text: 'Der Kochtag ist abgehakt. Schau noch, ob Herd und Ofen aus sind.', undo: undo));
    } catch (e) {
      logCause('Ablauf nicht beendet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _share({bool early = false}) async {
    final (:row, :parts, :stove, timed: _, planned: _) = _run!;
    final ready = {
      for (final mark in stove.marks)
        if (mark.step == null && !mark.out) ?mark.dish,
    };
    final done = await shareOut(context, db, row, [
      for (final (i, (:pick, :dish)) in parts.indexed)
        if (early || ready.contains(i)) (pick: ready.contains(i) ? pick : pick.copyWith(portions: 0), dish: dish),
    ], early: early);
    if (done == null) return;
    await _bell((bells) => bells.clear());
    if (mounted) _leave(done);
  }

  void _leave(Done done) {
    final (db, bells, now) = (widget.db, _bells, widget.now);
    showUndo(context, (
      text: done.text,
      undo: () async {
        await done.undo();
        if (bells != null) await ringWaits(db, bells, now);
      },
    ));
    closeRoute(context);
  }

  Future<void> _replan() async {
    try {
      final undo = await db.resetCook();
      await _bell((bells) => bells.clear());
      if (mounted) _leave((text: 'Der Kochtag ist wieder offen.', undo: undo));
    } catch (e) {
      logCause('Ablauf nicht zurückgesetzt', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final stand = _run;
    return Scaffold(
      appBar: AppBar(
        actions: [
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.34,
            child: Builder(
              builder: (context) => TextButton.icon(
                onPressed: _over || (stand == null && !_stale && !_failed) ? null : _stop,
                icon: Icon(Icons.stop_rounded, size: iconSize(context)),
                label: const Text('Aufhören'),
              ),
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: _over
          ? Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
              child: const SoftNote('Hier läuft gerade nichts.'),
            )
          : _stale
          ? ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24) + sides,
              children: [
                _Turn(
                  title: 'Das Rezept hat sich geändert',
                  meta: 'Der Ablauf passt nicht mehr dazu. Schau noch kurz, ob Herd und Ofen aus sind.',
                  word: 'Neu planen',
                  mark: Icons.refresh_rounded,
                  onTap: _replan,
                ),
              ],
            )
          : stand == null
          ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 24) + sides,
              children: [
                MutedNotes(_bells),
                _now(stand),
                if (stand.stove.waits.isNotEmpty) _beside(stand),
                _all(stand),
              ],
            ),
    );
  }

  Widget _now(_Run stand) {
    final plan = stand.planned.plan;
    if (plan == null) {
      return _Turn(
        title: 'Hier fehlen noch Zeiten',
        meta: 'Das Rezept hat sich geändert.',
        word: 'Zeiten eintragen',
        mark: Icons.schedule_rounded,
        onTap: () => askTimes(context, db, [
          for (final part in stand.parts)
            if (part.dish.gap) part.dish,
        ]),
      );
    }
    if (plan.longBreak) {
      return _Turn(
        title: 'Weiterkochen oder neu planen?',
        meta: 'Gekochtes soll nach ein bis zwei Stunden im Kühlschrank sein, Reis möglichst nach einer.',
        word: 'Weiterkochen',
        mark: Icons.play_arrow_rounded,
        onTap: () => _mark(CookMark(at: widget.now())),
        other: ('Neu planen', _replan),
      );
    }
    final step = _held ?? plan.steps.firstOrNull;
    if (step == null) {
      return _Turn(
        title: 'Alles ist gekocht',
        meta: 'Schau noch kurz, ob Herd und Ofen aus sind.',
        word: 'Portionen verteilen',
        mark: Icons.inventory_2_rounded,
        onTap: _share,
      );
    }
    if (_held == null) {
      final ahead = step.act == BatchAct.break_ ? step.handsMin : step.startMin;
      return _Turn(
        title: 'Setz dich kurz hin',
        meta: 'In etwa ${minutes(ahead)} geht es weiter.',
        word: 'Weiter',
        mark: Icons.play_arrow_rounded,
        // ohne Pause im Plan gibt es noch nichts, womit es weiterginge
        onTap: step.act == BatchAct.break_ ? () => _mark(CookMark(at: widget.now())) : null,
      );
    }
    final fill = step.act == BatchAct.fill;
    final dish = stand.parts[step.dish!].dish;
    return _Turn(
      key: ValueKey((step.dish, step.step)),
      title: stepText(step, stand.parts),
      meta: fill ? 'Etwa ${minutes(step.handsMin)}' : '${dish.dish.name}, etwa ${minutes(step.handsMin)}',
      note: [
        if (fill) coolText(rice: dish.batch.rice),
        ?switch (step.plateOff) {
          PlateOff.now => 'Danach gleich die Platte aus.',
          PlateOff.atBell => 'Platte aus, wenn es klingelt.',
          null => null,
        },
      ].join(' '),
      word: 'Fertig',
      mark: Icons.check_rounded,
      // solange _busy gilt, übergeht _mark den Tipp; ohne onTap verschwände der Knopf kurz
      onTap: () => _done(step),
    );
  }

  Widget _beside(_Run stand) {
    final now = widget.now();
    final waits = [...stand.stove.waits]..sort((a, b) => a.end.compareTo(b.end));
    return SectionCard(
      heading: 'Läuft nebenbei',
      children: [
        for (final wait in waits)
          _WaitRow(
            key: ValueKey(wait.id),
            name: potWord(stand.parts[wait.dish].dish, wait.step),
            step: stand.parts[wait.dish].dish.steps[wait.step].text,
            left: wait.leftMin(now),
            off: wait.off,
            deaf: _deaf.contains(wait.id),
            onLonger: () => _longer(wait),
            onReady: () => _shift(wait, now),
          ),
      ],
    );
  }

  Widget _all(_Run stand) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final marks = stand.stove.marks.where((mark) => mark.dish != null);
    Widget line(IconData sign, String text, String meta) => MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              sign,
              size: iconSize(context),
              color: p.inkSoft,
              semanticLabel: sign == Icons.check_rounded ? 'Erledigt' : 'Offen',
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(text, style: type.bodyLarge),
                  Text(meta, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return Folded(
      'Alle Schritte',
      children: [
        for (final CookMark(:dish, :step, :out) in marks)
          if (out)
            line(Icons.check_rounded, '${_nameOf(dish!)} weggelassen', '')
          else if (step == null)
            line(Icons.check_rounded, '${_nameOf(dish!)} abfüllen', _nameOf(dish))
          else
            line(Icons.check_rounded, stand.parts[dish!].dish.steps[step].text, _nameOf(dish)),
        for (final step in stand.planned.plan?.steps ?? const <BatchStep>[])
          if (step.act == BatchAct.break_)
            line(Icons.radio_button_unchecked_rounded, 'Pause', 'Etwa ${minutes(step.handsMin)}')
          else
            line(
              Icons.radio_button_unchecked_rounded,
              stepText(step, stand.parts),
              '${_nameOf(step.dish!)}, etwa ${minutes(step.handsMin)}',
            ),
      ],
    );
  }
}

// der eine Schritt, der gerade dran ist
class _Turn extends StatelessWidget {
  const _Turn({
    super.key,
    required this.title,
    required this.meta,
    this.note = '',
    required this.word,
    required this.mark,
    required this.onTap,
    this.other,
  });

  final String title;
  final String meta;
  final String note;
  final String word;
  final IconData mark;
  final VoidCallback? onTap;
  final (String, VoidCallback)? other;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return Panel(
      due: true,
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(liveRegion: true, header: true, child: Text(title, style: type.headlineSmall)),
          const SizedBox(height: 6),
          Text(meta, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
          if (note.isNotEmpty) ...[const SizedBox(height: 10), Text(note, style: type.bodyLarge)],
          if (onTap != null) ...[
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: onTap,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(mark, size: iconSize(context)),
              label: Text(word),
            ),
          ],
          if (other case (final word, final tap)?) ...[
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: tap,
              icon: Icon(Icons.refresh_rounded, size: iconSize(context)),
              label: Text(word),
            ),
          ],
        ],
      ),
    );
  }
}

class _WaitRow extends StatelessWidget {
  const _WaitRow({
    super.key,
    required this.name,
    required this.step,
    required this.left,
    required this.off,
    required this.deaf,
    required this.onLonger,
    required this.onReady,
  });

  final String name;
  final String step;
  final int left;
  final bool off;
  final bool deaf;
  final VoidCallback onLonger;
  final VoidCallback onReady;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final over = left == 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                over ? '$name, die Zeit ist um' : '$name, noch ${minutes(left)}',
                style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              if (over && off) Text('Platte aus.', style: type.bodyLarge),
              if (deaf) Text('Dieser Timer klingelt nicht. Die Restzeit steht nur hier.', style: type.bodyLarge),
              Text(step, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onLonger,
              icon: Icon(Icons.more_time_rounded, size: iconSize(context)),
              label: Text('5\u00a0Minuten länger', semanticsLabel: '$name, 5 Minuten länger'),
            ),
            if (!over)
              TextButton.icon(
                onPressed: onReady,
                icon: Icon(Icons.check_rounded, size: iconSize(context)),
                label: Text('Ist schon so weit', semanticsLabel: '$name ist schon so weit'),
              ),
          ],
        ),
        const SizedBox(height: 4),
      ],
    );
  }
}

enum _Stop { away, enough }

// gibt _Stop zurück oder die Nummer des Gerichts, das wegfällt
class _StopSheet extends StatefulWidget {
  const _StopSheet({required this.dishes});

  final Map<int, String> dishes;

  @override
  State<_StopSheet> createState() => _StopSheetState();
}

class _StopSheetState extends State<_StopSheet> {
  bool _which = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    Widget choice(IconData sign, String word, String? about, VoidCallback onTap) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (about != null) ...[
            Text(about, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            onPressed: onTap,
            icon: Icon(sign, size: iconSize(context)),
            label: Text(word),
          ),
        ],
      ),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              header: true,
              child: Text(_which ? 'Welches fällt weg?' : 'Aufhören?', style: type.headlineSmall),
            ),
            if (_which)
              for (final MapEntry(key: dish, value: name) in widget.dishes.entries)
                choice(Icons.close_rounded, name, null, () => Navigator.pop(context, dish))
            else ...[
              choice(
                Icons.directions_walk_rounded,
                'Nur kurz weg',
                'Die Timer laufen weiter.',
                () => Navigator.pop(context, _Stop.away),
              ),
              if (widget.dishes.isNotEmpty)
                choice(
                  Icons.remove_rounded,
                  'Ein Gericht weglassen',
                  'Das andere kochst du zu Ende.',
                  () => setState(() => _which = true),
                ),
              choice(
                Icons.stop_rounded,
                'Für heute gut so',
                'Mach bitte Herd und Ofen aus.',
                () => Navigator.pop(context, _Stop.enough),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
