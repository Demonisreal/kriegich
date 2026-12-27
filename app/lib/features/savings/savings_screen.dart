import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/savings.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../settings/area_row.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show daysBefore;
import '../today/track.dart' show TapPause;
import 'goal_editor.dart';
import 'savings.dart';
import 'sheets.dart';
import 'wish_parts.dart';
import 'wish_screen.dart';

const _doneAtOnce = 3;

class SavingsScreen extends StatefulWidget {
  const SavingsScreen({super.key, required this.db, required this.kit, this.now = DateTime.now});

  final AppDb db;
  final PhotoKit kit;
  final DateTime Function() now;

  @override
  State<SavingsScreen> createState() => _SavingsScreenState();
}

class _SavingsScreenState extends State<SavingsScreen> {
  SavingsPage? _page;
  bool _failed = false;
  bool _allDone = false;
  int _loads = 0;
  // bis die Seite oder das Sheet offen ist, käme ein zweiter Tipp durch
  bool _opening = false;
  // eben eingetragen, dafür steht einmal das Angebot zum Drüberschlafen da
  String? _offer;
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.savingsChanges.listen((_) => _load());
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
      final page = await db.savingsPage(widget.now());
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Sparen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _open(Future<Done?> Function() show) async {
    if (_opening) return;
    _opening = true;
    final done = await show();
    _opening = false;
    if (done != null && mounted) showDone(context, done);
  }

  void _add() => _open(() async {
    final entered = await Navigator.push(
      context,
      MaterialPageRoute<Entered>(
        builder: (_) => GoalEditor(db: db, kit: widget.kit, day: calendarDay(widget.now())),
      ),
    );
    if (entered != null && mounted) setState(() => _offer = entered.id);
    return entered?.change;
  });

  void _look(String id) => _open(
    () => Navigator.push(
      context,
      MaterialPageRoute<Done>(
        builder: (_) => WishScreen(db: db, kit: widget.kit, id: id, now: widget.now),
      ),
    ),
  );

  Future<void> _write(String what, SettingsCompanion prefs) async {
    try {
      await db.savePrefs(prefs);
    } catch (e) {
      logCause('$what nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _ask(SaveGoalRow goal, String? day, String text) async {
    if (_taps.blocks(goal.id)) return;
    try {
      final undo = await db.changeGoal(goal.id, SaveGoalsCompanion(askDay: Value(day)));
      if (!mounted) return;
      setState(() => _offer = null);
      showDone(context, (text: text, undo: undo));
    } catch (e) {
      logCause('Bedenkzeit nicht gespeichert', e);
      _taps.free(goal.id);
      if (mounted) snack(context, notSaved);
    }
  }

  void _drop(SaveGoalRow goal) => _open(() async {
    try {
      final done = (text: 'Gelöscht: ${goal.title}.', undo: await db.deleteGoal(goal.id));
      return mounted ? await askRest(context, db, goal, done, widget.now()) : null;
    } catch (e) {
      logCause('Wunsch nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
      return null;
    }
  });

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final on = page?.money.prefs.savingsOn ?? false;
    final lack = page == null || page.open.isEmpty ? null : lackOf(page);
    return SectionPage(
      title: savingsHeading,
      photo: 'sparen',
      line: page == null ? null : (on ? wishCount(page.open.length) : 'Aus'),
      children: [
        if (page == null && _failed) LoadFailed(onRetry: _load),
        if (page != null && !on)
          AreaRow(
            name: savingsHeading,
            off: savingsOff,
            on: false,
            onChanged: (on) => _write('Schalter', SettingsCompanion(savingsOn: Value(on))),
          ),
        if (page != null && on) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 18),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                onPressed: _add,
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Wunsch', semanticsLabel: 'Neuer Wunsch'),
              ),
            ),
          ),
          if (page.open.isEmpty) const SoftNote('Noch kein Wunsch. Worauf hättest du Lust, auch wenn es noch dauert?'),
          if (lack != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 18),
              child: LackNote(lack: lack, db: db, page: page, now: widget.now),
            ),
          if (asksMonth(page)) _month(page),
          for (final w in page.open) _wish(page, w),
          if (page.done.isNotEmpty || page.left.isNotEmpty) _done(page),
          if (page.open.isNotEmpty) _howTo(page),
        ],
      ],
    );
  }

  Widget _month(SavingsPage page) => SectionCard(
    key: const ValueKey('monat'),
    heading: 'Was geht bei dir neben Miete und Verträgen ungefähr im Monat weg?',
    children: [
      Text(
        'Dann kann ich sagen, wann etwas drin ist.',
        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
      ),
      PickWrap(
        children: [
          for (final cents in monthIdeas)
            PickChip(
              price(cents),
              spoken: spokenEuros(cents),
              selected: false,
              onSelected: (_) => _write('Monatsausgaben', SettingsCompanion(savingsMonthCents: Value(cents))),
            ),
          MarkedChip(
            Icons.edit_rounded,
            'Eigene Zahl',
            onPressed: () => _open(() => showMonthSheet(context, db, page)),
          ),
        ],
      ),
    ],
  );

  Widget _wish(SavingsPage page, Wished w) {
    final goal = w.goal;
    final type = Theme.of(context).textTheme;
    final time = timeText(page, w);
    final words = Semantics(
      container: true,
      label: [
        goal.title,
        spokenEuros(goal.cents),
        ?time,
        if (w.pot > 0) '${spokenEuros(w.pot)} liegen bereit',
      ].join(', '),
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(goal.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: cardTitle(context)),
          Text(price(goal.cents), style: type.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
          if (time != null) ...[const SizedBox(height: 6), Text(time, style: type.bodyLarge)],
          if (w.pot > 0) ...[
            const SizedBox(height: 2),
            Text(
              liesText(w.pot, 'dafür bereit.'),
              style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ],
        ],
      ),
    );
    return Panel(
      key: ValueKey(goal.id),
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (goal.photo case final photo?) WishPhoto(dir: db.dir, path: photo),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (goal.photo == null && roomForSymbol(context))
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      OwnPhoto(dir: db.dir, path: null, sym: Sym.jar),
                      const SizedBox(width: 14),
                      Expanded(child: words),
                    ],
                  )
                else
                  words,
                if (_offer == goal.id)
                  _question('Magst du ein paar Tage drüber schlafen?', [
                    (
                      '3 Tage',
                      Icons.bedtime_rounded,
                      () => _ask(goal, daysBefore(page.money.day, -3), 'In 3 Tagen steht hier eine Frage.'),
                    ),
                    (
                      '1 Woche',
                      Icons.bedtime_rounded,
                      () => _ask(goal, daysBefore(page.money.day, -7), 'In einer Woche steht hier eine Frage.'),
                    ),
                    ('Nein danke', Icons.close_rounded, () => setState(() => _offer = null)),
                  ])
                else if (sleptOnIt(goal, page.money.day))
                  _question('Die Bedenkzeit ist um. Magst du es noch?', [
                    ('Ja, immer noch', Icons.check_rounded, () => _ask(goal, null, 'Der Wunsch bleibt.')),
                    ('Nicht mehr so', Icons.close_rounded, () => _drop(goal)),
                  ]),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _open(
                        () => showSavingSheet(context, PutSheet(db: db, page: page, wish: w, now: widget.now())),
                      ),
                      icon: Icon(Icons.add_rounded, size: iconSize(context)),
                      label: Text('Zurücklegen', semanticsLabel: 'Zurücklegen für ${goal.title}'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _look(goal.id),
                      icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                      label: Text('Ansehen', semanticsLabel: '${goal.title} ansehen'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _question(String text, List<(String, IconData, VoidCallback)> answers) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                for (final (word, icon, onPressed) in answers)
                  TextButton.icon(
                    onPressed: onPressed,
                    icon: Icon(icon, size: iconSize(context)),
                    label: Text(word),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _done(SavingsPage page) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final rests = {for (final left in page.left) left.goalId: left};
    // wo noch etwas im Topf liegt, bleibt der Wunsch immer sichtbar
    final shown = [
      for (final (i, goal) in page.done.indexed)
        if (_allDone || i < _doneAtOnce || rests.containsKey(goal.id)) goal,
    ];
    final gone = [
      for (final left in page.left)
        if (!page.done.any((g) => g.id == left.goalId)) left,
    ];
    void rest(Leftover left, RestWay way) =>
        _open(() => showSavingSheet(context, RestSheet(db: db, page: page, left: left, now: widget.now(), to: way)));
    Widget inPot(Leftover left) => Padding(
      key: ValueKey('rest ${left.goalId}'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(liesText(left.cents, 'noch im Topf.'), style: type.bodyLarge),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => rest(left, RestWay.account),
                icon: Icon(Icons.undo_rounded, size: iconSize(context)),
                label: const Text('Aufs Konto'),
              ),
              if (page.open.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: () => rest(left, RestWay.goal),
                  icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
                  label: const Text('Umlegen'),
                ),
            ],
          ),
        ],
      ),
    );
    return Panel(
      key: const ValueKey('erfuellt'),
      padding: const EdgeInsets.only(top: 14, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Semantics(
              container: true,
              header: true,
              child: Text(page.done.isEmpty ? 'Noch im Topf' : 'Schon erfüllt', style: cardTitle(context)),
            ),
          ),
          for (final left in gone) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(left.title.isEmpty ? 'Gelöschter Wunsch' : left.title, style: type.titleMedium),
            ),
            inPot(left),
          ],
          for (final goal in shown) ...[
            Semantics(
              key: ValueKey(goal.id),
              button: true,
              child: InkWell(
                onTap: () => _look(goal.id),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
                  child: Row(
                    children: [
                      if (roomForSymbol(context)) ...[
                        OwnPhoto(dir: db.dir, path: goal.photo, sym: Sym.jar, size: 48),
                        const SizedBox(width: 14),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(goal.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: type.titleMedium),
                            Text(doneText(goal, page.money.day), style: soft),
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft),
                    ],
                  ),
                ),
              ),
            ),
            if (rests[goal.id] case final left?) inPot(left),
          ],
          if (shown.length < page.done.length || _allDone && page.done.length > _doneAtOnce)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _allDone = !_allDone),
                icon: Icon(_allDone ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: iconSize(context)),
                label: Text(_allDone ? 'Weniger zeigen' : 'Alle ${page.done.length} zeigen'),
              ),
            ),
        ],
      ),
    );
  }

  Widget _howTo(SavingsPage page) {
    final type = Theme.of(context).textTheme;
    Widget line(String text, String spoken, VoidCallback onPressed) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: type.bodyLarge),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: TextButton.icon(
            onPressed: onPressed,
            icon: Icon(Icons.edit_rounded, size: iconSize(context)),
            label: Text('Ändern', semanticsLabel: spoken),
          ),
        ),
      ],
    );
    return SectionCard(
      key: const ValueKey('rechnung'),
      heading: 'So rechne ich',
      children: [
        if (page.daily case final daily?)
          line(
            'Neben dem Festen gehen bei dir etwa ${roughly(daily)} am Tag weg.',
            'Ausgaben im Monat ändern',
            () => _open(() => showMonthSheet(context, db, page)),
          ),
        line(
          'Mindestens ${price(page.money.prefs.savingsKeepCents)} bleiben immer stehen.',
          'Rest auf dem Konto ändern',
          () => _open(() => showKeepSheet(context, db, page)),
        ),
        Text(
          'Zurücklegen macht einen Wunsch nicht früher bezahlbar. Es schützt das Geld nur vor dem Ausgeben.',
          style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
    );
  }
}
