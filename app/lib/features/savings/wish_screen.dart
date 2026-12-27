import 'dart:async';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/photo_files.dart';
import '../../data/savings.dart';
import '../../data/savings_tables.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel, panelRadius;
import '../today/track.dart' show TapPause;
import 'goal_editor.dart';
import 'savings.dart';
import 'sheets.dart';
import 'wish_parts.dart';

const _stepsAtOnce = 4;

typedef _Seen = ({SavingsPage page, List<GoalStep> steps, bool photo});

class WishScreen extends StatefulWidget {
  const WishScreen({super.key, required this.db, required this.kit, required this.id, required this.now});

  final AppDb db;
  final PhotoKit kit;
  final String id;
  final DateTime Function() now;

  @override
  State<WishScreen> createState() => _WishScreenState();
}

class _WishScreenState extends State<WishScreen> {
  _Seen? _seen;
  bool _failed = false;
  bool _allSteps = false;
  int _loads = 0;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  bool _opening = false;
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
      final steps = await db.goalSteps(widget.id);
      final path = _goalOf(page)?.photo;
      final photo = path != null && db.dir != null && File('${db.dir!.path}/$path').existsSync();
      if (!mounted || mine != _loads) return;
      setState(() {
        _seen = (page: page, steps: steps, photo: photo);
        _failed = false;
      });
    } catch (e) {
      logCause('Wunsch nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  SaveGoalRow? _goalOf(SavingsPage page) =>
      [for (final w in page.open) w.goal, ...page.done].where((g) => g.id == widget.id).firstOrNull;

  Future<void> _open(Future<Done?> Function() show) async {
    if (_opening) return;
    _opening = true;
    final done = await show();
    _opening = false;
    if (done != null && mounted) showDone(context, done);
  }

  Future<void> _run(String what, Future<void> Function() write) async {
    if (_taps.blocks(what)) return;
    try {
      await write();
    } catch (e) {
      logCause('$what nicht gespeichert', e);
      _taps.free(what);
      if (mounted) snack(context, notSaved);
    }
  }

  // der Wunsch ist weg oder erfüllt: erst die Frage nach dem Topf, dann zurück zur Liste
  Future<void> _finish(SaveGoalRow goal, Future<Done?> Function() write) async {
    if (_opening) return;
    _opening = true;
    _changes.pause();
    try {
      final done = await write();
      if (done == null || !mounted) return;
      final all = await askRest(context, db, goal, done, widget.now());
      if (mounted) closeRoute<Done>(context, all);
    } catch (e) {
      logCause('Wunsch nicht geändert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _opening = false;
      _changes.resume();
    }
  }

  void _changePrice(SaveGoalRow goal) => _open(() => showPriceSheet(context, db, goal, widget.now()));

  void _edit(SaveGoalRow goal) => _open(() async {
    final entered = await Navigator.push(
      context,
      MaterialPageRoute<Entered>(
        builder: (_) => GoalEditor(db: db, kit: widget.kit, day: calendarDay(widget.now()), goal: goal),
      ),
    );
    return entered?.change;
  });

  void _shoot(SaveGoalRow goal) => _open(() async {
    final path = await widget.kit.take(context, db, title: 'Foto machen', folder: savingPhotos);
    if (path == null) return null;
    try {
      return (text: 'Bild gespeichert.', undo: await db.changeGoal(goal.id, SaveGoalsCompanion(photo: Value(path))));
    } catch (e) {
      logCause('Bild zum Wunsch nicht gespeichert', e);
      await db.dropPhotos([path]);
      if (mounted) snack(context, notSaved);
      return null;
    }
  });

  Future<void> _browse(String link) async {
    var opened = false;
    try {
      opened = await launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication);
    } on PlatformException {
      // ohne Browser, gleich gesagt
    }
    if (!opened && mounted) snack(context, 'Die Seite ließ sich nicht öffnen.');
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final seen = _seen;
    final goal = seen == null ? null : _goalOf(seen.page);
    final wish = seen?.page.open.where((w) => w.goal.id == widget.id).firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('Wunsch')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32) + sides,
        children: [
          if (seen == null && _failed) LoadFailed(onRetry: _load),
          if (seen != null && goal == null) const SoftNote('Diesen Wunsch gibt es nicht mehr.'),
          if (seen != null && goal != null) ...[
            _about(seen, goal),
            if (wish == null) ...[
              _button('Doch noch offen', Icons.undo_rounded, () => _reopen(goal)),
              _button('Wunsch löschen', Icons.delete_outline_rounded, () => _delete(goal)),
            ] else ...[
              _buy(seen.page, wish),
              _pot(seen, wish),
              ..._changesTo(seen.page, wish),
            ],
          ],
        ],
      ),
    );
  }

  Future<void> _reopen(SaveGoalRow goal) => _run('Wieder offen', () async {
    final (:stays, :undo) = await db.reopenGoal(goal);
    if (!mounted) return;
    showDone(context, (
      text: 'Wieder offen: ${goal.title}.${stays ? ' Die Zahlung bleibt in „Geld“.' : ''}',
      undo: undo,
    ));
  });

  Future<void> _delete(SaveGoalRow goal) =>
      _finish(goal, () async => (text: 'Gelöscht: ${goal.title}.', undo: await db.deleteGoal(goal.id)));

  Widget _button(String word, IconData icon, VoidCallback onPressed) => Align(
    alignment: Alignment.centerLeft,
    child: TextButton.icon(
      onPressed: onPressed,
      style: roomForSymbol(context)
          ? null
          : TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10)),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word),
    ),
  );

  Widget _about(_Seen seen, SaveGoalRow goal) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final day = seen.page.money.day;
    final open = goal.state == GoalState.open;
    final month = open ? oldPriceMonth(goal, day) : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (seen.photo) ...[
            ClipRRect(
              borderRadius: panelRadius,
              child: ColoredBox(
                color: Palette.of(context).chip,
                child: WishPhoto(dir: db.dir, path: goal.photo!, whole: true),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Semantics(header: true, child: Text(goal.title, style: type.headlineSmall)),
          const SizedBox(height: 4),
          if (open) ...[
            Text(
              price(goal.cents),
              semanticsLabel: spokenEuros(goal.cents),
              style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
            Text('Preis vom ${nearDay(goal.priceDay, day)}', style: soft),
          ] else
            Text(doneText(goal, day), style: type.bodyLarge),
          if (goal.note.isNotEmpty) ...[const SizedBox(height: 12), Text(goal.note, style: type.bodyLarge)],
          if (goal.link case final link?) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => _browse(link),
              icon: Icon(Icons.open_in_new_rounded, size: iconSize(context)),
              label: const Text('Im Browser öffnen'),
            ),
          ],
          if (month != null) ...[
            const SizedBox(height: 16),
            Text('Der Preis ist vom $month. Stimmt er noch?', style: type.bodyLarge),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () =>
                      _run('Preis', () => db.changeGoal(goal.id, SaveGoalsCompanion(priceDay: Value(day)))),
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Stimmt noch'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _changePrice(goal),
                  icon: Icon(Icons.sell_rounded, size: iconSize(context)),
                  label: const Text('Preis ändern'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buy(SavingsPage page, Wished wish) {
    final type = Theme.of(context).textTheme;
    final buy = buyToday(page, wish.goal.id);
    final lack = buy == null ? lackOf(page) ?? Lack.rule : null;
    return SectionCard(
      heading: 'Wenn du es heute kaufst',
      children: [
        if (lack != null) LackNote(lack: lack, db: db, page: page, now: widget.now),
        if (buy != null) ...[
          for (final line in buyTexts(buy, page)) Text(line, style: type.bodyLarge),
          if (buy.account != null && page.daily == null)
            OutlinedButton.icon(
              onPressed: () => _open(() => showMonthSheet(context, db, page)),
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: const Text('Ausgaben im Monat angeben'),
            ),
        ],
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: () => _finish(
              wish.goal,
              () => showSavingSheet(context, BoughtSheet(db: db, page: page, wish: wish, now: widget.now())),
            ),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: const Text('Habe ich gekauft'),
          ),
        ),
      ],
    );
  }

  Widget _pot(_Seen seen, Wished wish) {
    final type = Theme.of(context).textTheme;
    final page = seen.page;
    final shown = _allSteps ? seen.steps : seen.steps.take(_stepsAtOnce);
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 4, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(container: true, header: true, child: Text('Zurückgelegt', style: cardTitle(context))),
          const SizedBox(height: 10),
          Text(potText(wish.pot, wish.goal.cents), style: type.bodyLarge),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () =>
                    _open(() => showSavingSheet(context, PutSheet(db: db, page: page, wish: wish, now: widget.now()))),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Zurücklegen'),
              ),
              if (wish.pot > 0)
                OutlinedButton.icon(
                  onPressed: () => _open(
                    () => showSavingSheet(context, TakeSheet(db: db, page: page, wish: wish, now: widget.now())),
                  ),
                  icon: Icon(Icons.remove_rounded, size: iconSize(context)),
                  label: const Text('Rausnehmen'),
                ),
            ],
          ),
          if (seen.steps.isNotEmpty) const SizedBox(height: 8),
          for (final s in shown) _step(s, page.money.day),
          if (seen.steps.length > _stepsAtOnce)
            _button(
              _allSteps ? 'Weniger zeigen' : 'Alle ${seen.steps.length} zeigen',
              _allSteps ? Icons.expand_less_rounded : Icons.expand_more_rounded,
              () => setState(() => _allSteps = !_allSteps),
            ),
        ],
      ),
    );
  }

  Widget _step(GoalStep s, String today) {
    final type = Theme.of(context).textTheme;
    final text = stepText(s, widget.id);
    final day = s.step.day == today ? 'Heute' : nearDay(s.step.day, today);
    return ConstrainedBox(
      key: ValueKey(s.step.id),
      constraints: const BoxConstraints(minHeight: 52),
      child: Row(
        children: [
          Expanded(
            child: MergeSemantics(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(text, style: type.bodyLarge),
                    Text(day, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
                  ],
                ),
              ),
            ),
          ),
          // umgelegt hängt an zwei Töpfen, das geht nur gleich danach zurück
          if (s.other == null)
            IconButton(
              onPressed: () => _run('Eintrag', () async {
                await db.deleteStep(s.step.id);
                if (!mounted) return;
                showDone(context, (text: 'Gelöscht: $text', undo: () => db.deleteStep(s.step.id, deleted: false)));
              }),
              tooltip: '$text, $day, löschen',
              icon: Icon(Icons.close_rounded, size: iconSize(context), color: Palette.of(context).inkSoft),
            ),
        ],
      ),
    );
  }

  List<Widget> _changesTo(SavingsPage page, Wished wish) {
    final goal = wish.goal;
    final at = page.open.indexOf(wish);
    final day = page.money.day;
    return [
      _button(
        'Habe ich geschenkt bekommen',
        Icons.redeem_rounded,
        () => _finish(
          goal,
          () async => (
            text: 'Geschenkt bekommen: ${goal.title}.',
            undo: await db.changeGoal(
              goal.id,
              SaveGoalsCompanion(state: const Value(GoalState.gifted), doneDay: Value(day)),
            ),
          ),
        ),
      ),
      // sonst steht der Knopf schon oben bei der Frage
      if (oldPriceMonth(goal, day) == null) _button('Preis ändern', Icons.sell_rounded, () => _changePrice(goal)),
      if (_seen?.photo == false) _button('Foto machen', Icons.photo_camera_rounded, () => _shoot(goal)),
      _button('Name, Bild oder Notiz ändern', Icons.edit_rounded, () => _edit(goal)),
      if (at > 0)
        _button('Weiter nach oben', Icons.arrow_upward_rounded, () => _run('Platz', () => db.shiftGoal(goal.id, -1))),
      if (at < page.open.length - 1)
        _button('Weiter nach unten', Icons.arrow_downward_rounded, () => _run('Platz', () => db.shiftGoal(goal.id, 1))),
      _button('Wunsch löschen', Icons.delete_outline_rounded, () => _delete(goal)),
    ];
  }
}
