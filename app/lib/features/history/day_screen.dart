import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/late.dart';
import '../../src/rust/api/motivation.dart' show DayStatus;
import '../../theme.dart';
import '../meds/as_needed.dart' show amountText, noClock, takenWhen;
import '../meds/slot_sheet.dart' show pickOne;
import '../shell/section_card.dart';
import '../tasks/labels.dart' show clock, slotLabel;
import '../today/today.dart' show daysBefore, nextDay;
import '../today/track.dart' show TapPause;
import 'day.dart';
import 'day_grid.dart' show DayCell;
import 'evening_check.dart';
import 'labels.dart';

// ein Tag aus dem Verlauf; nur gestern lässt sich nachtragen
class DayScreen extends StatefulWidget {
  const DayScreen({super.key, required this.db, required this.day, this.onUndo, this.elapsed});

  final AppDb db;
  final String day;
  // „Rückgängig“ steht noch da, wenn die Seite schon zu ist
  final VoidCallback? onUndo;
  final Duration Function()? elapsed;

  @override
  State<DayScreen> createState() => _DayScreenState();
}

class _DayScreenState extends State<DayScreen> {
  late var _day = widget.day;
  DayView? _view;
  var _loaded = false;
  var _failed = false;
  var _unfolded = false;
  var _busy = false;
  var _loads = 0;
  // nach jedem Eintrag rückt die nächste Zeile unter den Finger
  late final _taps = TapPause(across: const Duration(milliseconds: 400), elapsed: widget.elapsed);

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    DayView? view;
    var failed = false;
    try {
      view = await loadDay(db, _day);
    } catch (e) {
      logCause('Tag nicht geladen', e);
      failed = true;
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _view = view;
      _loaded = true;
      _failed = failed;
    });
  }

  void _go(String day) {
    _day = day;
    _unfolded = false;
    _load();
  }

  Future<void> _once(String id, Future<void> Function() then) async {
    if (_busy || _taps.blocks(id)) return;
    _busy = true;
    try {
      await then();
    } catch (e) {
      logCause('Nicht nachgetragen', e);
      _taps.free(id);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _complete(String id, String title) => _once(id, () async {
    final day = _view!.day;
    final how = await db.completeYesterday(id, day);
    await _entered(how, title, () => db.undo(id, day));
  });

  Future<void> _take(OpenMed m) => _once('${m.med.id} ${m.slot}', () async {
    final day = _view!.day;
    final count = await db.countOn(m.med.id, day);
    bool? after;
    if (count != null) {
      if (!mounted) return;
      after = await pickOne<bool>(
        context,
        title: countQuestion,
        about: 'Gezählt: ${amountText(count.amount)}, ${takenWhen(count.countedAt, DateTime.now())}.',
        rows: const [(false, beforeCount, null), (true, afterCount, null)],
      );
      if (after == null) return;
    }
    final (how, id) = await db.takeLate(m.med.id, day, m.slot, m.amount, count: count, afterCount: after ?? false);
    await _entered(how, '${m.med.name}, ${slotLabel(m.slot)}', () => db.undoIntake(id!));
  });

  Future<void> _entered(LateEntry how, String name, Future<void> Function() undo) async {
    final root = Navigator.of(context).context;
    final was = _view!;
    // sonst klappte sich die Liste nach dem ersten Eintrag wieder zu
    _unfolded = true;
    await _load();
    if (!mounted || !root.mounted || how == LateEntry.there) return;
    if (how == LateEntry.newDay) return snack(context, lateNewDay);
    final notes = switch (_view) {
      final now? => _tokenNotes(was, now),
      null => const <String>[],
    };
    snack(
      root,
      notes.isEmpty ? lateEntered(name) : '${lateEntered(name)}. ${notes.join(' ')}',
      undo: () => _undo(root, undo),
      lines: 8,
    );
  }

  List<String> _tokenNotes(DayView was, DayView now) {
    final more = now.tokens - was.tokens;
    final back =
        const {DayStatus.rescued, DayStatus.rest}.contains(was.status) && now.status == DayStatus.reached && more > 0;
    return [
      if (back) tokenBack,
      if (was.restToday && !now.restToday)
        restGone(
          now.rescuedSince(was),
          pause: now.statuses.last == DayStatus.pause,
          // bei vollem Vorrat kommt es als Punkte zurück
          back: more > (back ? 1 : 0),
        ),
    ];
  }

  Future<void> _undo(BuildContext root, Future<void> Function() undo) async {
    try {
      await undo();
    } catch (e) {
      logCause('Nachgetragenes nicht zurückgenommen', e);
      if (root.mounted) snack(root, notSaved, undo: () => _undo(root, undo));
      return;
    }
    if (mounted) await _load();
    widget.onUndo?.call();
  }

  Future<void> _check() async {
    await showEveningCheck(context, db, _day, onUndo: _load);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final view = _view;
    final today = view?.today;
    return Scaffold(
      appBar: AppBar(title: Text(today == null ? '' : dayTitle(view!.day, today))),
      body: !_loaded
          ? null
          : ListView(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
              children: [
                if (_failed)
                  LoadFailed(onRetry: _load)
                else if (view == null)
                  const SoftNote(dayEmpty)
                else
                  ..._content(context, view),
              ],
            ),
    );
  }

  List<Widget> _content(BuildContext context, DayView view) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final named = view.isYesterday || view.day == view.today;
    final word = statusWord(view.status);
    final folded = view.quiet && view.hasOpen && !_unfolded;
    final open = view.hasOpen && !folded;

    return [
      if (named) Text(fullDay(view.day, view.today), style: soft),
      if (word != null)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              SizedBox.square(
                dimension: iconSize(context),
                child: ExcludeSemantics(child: DayCell(view.status)),
              ),
              const SizedBox(width: 10),
              Flexible(child: Text('${word[0].toUpperCase()}${word.substring(1)}', style: type.titleMedium)),
            ],
          ),
        ),
      const SizedBox(height: 16),
      if (view.done.isNotEmpty)
        SectionCard(
          heading: dayDone,
          children: [
            for (final (c, task) in view.done)
              _Line(
                title: task.title,
                action: view.isLate(c)
                    ? _back(task.title, () => _once(task.id, () => _undo(context, () => db.undo(task.id, view.day))))
                    : null,
              ),
          ],
        ),
      if (view.taken.isNotEmpty)
        SectionCard(
          heading: dayTaken,
          children: [
            for (final (:row, :med, :dose) in view.taken)
              _Line(
                title: medWithDose(med.name, dose),
                sub: [
                  if (!med.asNeeded) slotLabel(row.slotMin),
                  amountText(row.amount),
                  if (!row.timeKnown) noClock else if (med.asNeeded) 'um ${_clockOf(row.takenAt)}',
                ].join(' · '),
                action: view.isYesterday && !row.timeKnown
                    ? _back(
                        '${med.name}, ${slotLabel(row.slotMin)}',
                        () => _once('${med.id} ${row.slotMin}', () => _undo(context, () => db.undoIntake(row.id))),
                      )
                    : null,
              ),
          ],
        ),
      if (view.done.isEmpty && view.taken.isEmpty) const SoftNote(dayEmpty),
      if (folded)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _button(Icons.unfold_more_rounded, unfoldLate, () => setState(() => _unfolded = true)),
        ),
      if (open && view.openTasks.isNotEmpty)
        SectionCard(
          heading: alsoDone,
          children: [
            for (final t in view.openTasks)
              _Line(
                title: t.title,
                action: _button(
                  Icons.check_rounded,
                  doneYesterday,
                  () => _complete(t.id, t.title),
                  said: '${t.title}: $doneYesterday',
                ),
              ),
          ],
        ),
      if (open && view.openMeds.isNotEmpty)
        SectionCard(
          heading: alsoTaken,
          children: [
            Text(lateTakenHint, style: soft),
            for (final m in view.openMeds)
              _Line(
                title: medWithDose(m.med.name, m.dose),
                sub: '${slotLabel(m.slot)} · ${amountText(m.amount)}',
                note: m.today.isEmpty ? null : todayTaken(m.today),
                action: _button(
                  Icons.check_rounded,
                  takenYesterday,
                  () => _take(m),
                  said: '${m.med.name}, ${slotLabel(m.slot)}: $takenYesterday',
                ),
              ),
            Text(lateLeaflet, style: soft),
          ],
        ),
      if (view.checkOpen)
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 10),
          child: _button(
            Icons.edit_rounded,
            checkEntry(mood: view.prefs.moodOn, sleep: view.prefs.sleepOn),
            () => _once('check', _check),
          ),
        ),
      const SizedBox(height: 14),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (view.day.compareTo(view.first) > 0)
            _button(Icons.chevron_left_rounded, 'Tag davor', () => _go(daysBefore(view.day, 1))),
          if (view.day.compareTo(view.today) < 0)
            _button(Icons.chevron_right_rounded, 'Tag danach', () => _go(nextDay(view.day))),
        ],
      ),
    ];
  }

  Widget _button(IconData icon, String text, VoidCallback onPressed, {String? said}) => Align(
    alignment: Alignment.centerLeft,
    widthFactor: 1,
    child: OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: iconSize(context)),
      label: Text(text, semanticsLabel: said),
    ),
  );

  Widget _back(String name, VoidCallback onPressed) => TextButton.icon(
    onPressed: onPressed,
    icon: Icon(Icons.undo_rounded, size: iconSize(context)),
    label: Text('Zurücknehmen', semanticsLabel: '$name zurücknehmen'),
  );
}

String _clockOf(DateTime at) {
  final t = at.toLocal();
  return clock(t.hour * 60 + t.minute);
}

// kurze Namen teilen sich die Zeile mit dem Knopf, lange schieben ihn darunter
class _Line extends StatelessWidget {
  const _Line({required this.title, this.sub, this.note, this.action});

  final String title;
  final String? sub;
  final String? note;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft);
    return Padding(
      // unter einem Knopf mehr Luft, sonst wirkt der nächste Name wie seine Beschriftung
      padding: EdgeInsets.only(bottom: action == null ? 0 : 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 12,
        runSpacing: 6,
        children: [
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: type.titleMedium),
                if (sub case final sub?) Text(sub, style: soft),
                if (note case final note?) Text(note, style: type.bodyMedium),
              ],
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}
