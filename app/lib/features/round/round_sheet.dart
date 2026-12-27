import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/focus.dart';
import '../../src/rust/api/tag.dart' show dayAt;
import '../../theme.dart';
import '../../work/work.dart';
import '../history/form_sheet.dart';
import '../proof/labels.dart' show minutesWord;
import '../proof/proof_sheet.dart' show ProofTitle;
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../trips/trip_row.dart' show EachMinute;
import '../wake/lens.dart';
import 'labels.dart';
import 'round_done_screen.dart';
import 'round_scope.dart';

const RoundChoice firstChoice = (leadMin: 15, minutes: 30, gapMin: 5);

// ein Ergebnis von vorhin kommt zuerst, eine neue Runde löschte seine Fotos
Future<void> openRound(BuildContext context, AppDb db, {Task? task, DateTime Function() now = DateTime.now}) async {
  final scope = RoundScope.maybeOf(context)!;
  final RoundState round;
  String? timer;
  try {
    round = await scope.runs.state();
    if (round.done case final done?) {
      if (!context.mounted || await showRoundDone(context, db, done) != RoundEnd.closed) return;
    }
    final ticked = await db.finishFocus(now(), (await db.prefs()).timeZone);
    if (ticked != null && context.mounted) snack(context, 'Erledigt: ${ticked.title}', undo: ticked.undo);
    if ((await db.focusRun())?.taskId case final id?) timer = (await db.task(id)).title;
  } catch (e) {
    logCause('Runde nicht vorbereitet', e);
    if (context.mounted) snack(context, notSaved);
    return;
  }
  if (!context.mounted) return;
  final startAt = await showModalBottomSheet<DateTime>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => RoundSheet(
      title: task?.title ?? roundHeading,
      chosen: round.chosen ?? firstChoice,
      runs: round.live != null,
      timer: timer,
      start: (chosen) async {
        await _askRights(scope);
        final at = now();
        final prefs = await db.prefs();
        // abgehakt wird für den Tag, an dem sie anfängt, nicht für den des Tipps
        final day = dayAt(
          atMs: at.add(Duration(minutes: chosen.leadMin)).millisecondsSinceEpoch,
          timeZone: prefs.timeZone,
          dayStartMin: prefs.dayStartMin,
        );
        return scope.runs.start(chosen, taskId: task?.id, day: day, now: at);
      },
      openSettings: scope.notifier.openSettings,
      now: now,
    ),
  );
  if (startAt != null && context.mounted) snack(context, ringsAt(startAt));
}

// beim Klingeln über der Sperre ließe sich nicht mehr fragen
Future<void> _askRights(RoundScope scope) async {
  if (!await scope.notifier.permitted()) await scope.notifier.requestPermission();
  if (await scope.kit.waker.cameraAllowed()) return;
  final lens = scope.kit.lens();
  try {
    await lens.open();
  } catch (e) {
    logCause('Kamera vor der Runde nicht gefragt', e);
  } finally {
    await lensCloser.close(lens);
  }
}

// gibt zurück, wann es klingelt; null, wenn es gleich losgeht oder nichts gestartet ist
class RoundSheet extends StatefulWidget {
  const RoundSheet({
    super.key,
    required this.title,
    required this.chosen,
    this.runs = false,
    this.timer,
    required this.start,
    required this.openSettings,
    this.now = DateTime.now,
  });

  final String title;
  final RoundChoice chosen;
  final bool runs;
  // Titel der Aufgabe, für die ein stiller Timer läuft
  final String? timer;
  final Future<RoundStart> Function(RoundChoice chosen) start;
  final Future<void> Function() openSettings;
  final DateTime Function() now;

  @override
  State<RoundSheet> createState() => _RoundSheetState();
}

class _RoundSheetState extends State<RoundSheet> {
  static const _leads = [0, 15, 30];
  static const _lengths = [15, 30, 60];

  late var _leadMin = widget.chosen.leadMin;
  late var _minutes = widget.chosen.minutes;
  late var _gapMin = widget.chosen.gapMin;
  late var _ownLead = !_leads.contains(_leadMin);
  late var _ownLength = !_lengths.contains(_minutes);
  var _busy = false;
  RoundStart? _answer;

  Future<void> _start() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _answer = null;
    });
    RoundStart answer;
    try {
      answer = await widget.start((leadMin: _leadMin, minutes: _minutes, gapMin: _gapMin));
    } catch (e) {
      logCause('Runde nicht gestartet', e);
      answer = RoundStart.failed;
    }
    if (!mounted) return;
    if (answer == RoundStart.ok) {
      return closeRoute(context, _leadMin == 0 ? null : widget.now().add(Duration(minutes: _leadMin)));
    }
    setState(() {
      _busy = false;
      _answer = answer;
    });
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final blocked = widget.runs || _answer == RoundStart.busy
        ? roundRuns
        : widget.timer == null
        ? null
        : 'Gerade läuft schon ein Timer für „${widget.timer}“.';
    if (blocked != null) {
      return FormSheet(
        foot: OutlinedButton.icon(
          onPressed: () => closeRoute<DateTime>(context),
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Icon(Icons.close_rounded, size: icon),
          label: const Text('Schließen'),
        ),
        children: [
          ProofTitle(widget.title),
          const SizedBox(height: 8),
          Semantics(liveRegion: true, child: Text(blocked, style: type.bodyLarge)),
        ],
      );
    }
    final trouble = switch (_answer) {
      RoundStart.alarm => 'Gerade läuft ein Wecker. Danach geht es.',
      RoundStart.timer => 'Gerade läuft schon ein Timer. Danach geht es.',
      RoundStart.muted => 'Kriegich darf gerade nichts melden, dann hörst du die Runde nicht.',
      _ => null,
    };
    return FormSheet(
      busy: _busy,
      failed: _answer == RoundStart.failed,
      foot: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (trouble != null) ...[
            Semantics(liveRegion: true, child: Text(trouble, style: type.bodyLarge)),
            if (_answer == RoundStart.muted)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: widget.openSettings,
                  style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                  icon: Icon(Icons.open_in_new_rounded, size: icon),
                  label: const Text('In Android öffnen'),
                ),
              ),
            const SizedBox(height: 8),
          ],
          FilledButton.icon(
            onPressed: _busy ? null : _start,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.play_arrow_rounded, size: icon),
            label: const Text(roundWord),
          ),
        ],
      ),
      children: [
        ProofTitle(widget.title),
        const SizedBox(height: 8),
        EachMinute(
          now: widget.now,
          builder: (_, now) => Text(
            _leadMin == 0
                ? 'Du machst zuerst ein Foto, wie es jetzt aussieht.'
                : '${ringsAt(now.add(Duration(minutes: _leadMin)))} Du machst zuerst ein Foto, wie es dann aussieht.',
            style: type.bodyLarge,
          ),
        ),
        const Heading('Anfangen'),
        _picks([
          for (final min in _leads)
            PickChip(
              min == 0 ? 'gleich' : '$min\u00a0min',
              spoken: 'Anfangen ${leadText(min)}',
              selected: !_ownLead && _leadMin == min,
              onSelected: (_) => setState(() {
                _leadMin = min;
                _ownLead = false;
              }),
            ),
          _own('Anfangen', _ownLead, () => _ownLead = true),
        ]),
        if (_ownLead)
          _stepper(
            label: 'Anfangen',
            minutes: _leadMin,
            from: 0,
            text: leadText,
            less: 'Früher',
            more: 'Später',
            onChanged: (min) => _leadMin = min,
          ),
        const Heading('Dauer'),
        _picks([
          for (final min in _lengths)
            PickChip(
              '$min\u00a0min',
              spoken: 'Dauer ${minutesWord(min)}',
              selected: !_ownLength && _minutes == min,
              onSelected: (_) => setState(() {
                _minutes = min;
                _ownLength = false;
              }),
            ),
          _own('Dauer', _ownLength, () => _ownLength = true),
        ]),
        if (_ownLength)
          _stepper(
            label: 'Dauer',
            minutes: _minutes,
            from: 10,
            text: minutesWord,
            less: 'Kürzer',
            more: 'Länger',
            onChanged: (min) => _minutes = min,
          ),
        const Heading('Foto alle'),
        _picks([
          for (final min in const [5, 10, 15])
            PickChip(
              '$min\u00a0min',
              spoken: 'Foto alle ${minutesWord(min)}',
              selected: _gapMin == min,
              onSelected: (_) => setState(() => _gapMin = min),
            ),
        ]),
        const SizedBox(height: 20),
        Text(
          'Aufhören geht jederzeit. Die Fotos bleiben auf dem Handy.',
          style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
    );
  }

  Widget _picks(List<Widget> chips) => Wrap(spacing: 8, runSpacing: 8, children: chips);

  Widget _own(String label, bool selected, VoidCallback pick) =>
      PickChip('Andere', spoken: '$label, andere Zeit', selected: selected, onSelected: (_) => setState(pick));

  // in Schritten von fünf Minuten, bis zwei Stunden
  Widget _stepper({
    required String label,
    required int minutes,
    required int from,
    required String Function(int min) text,
    required String less,
    required String more,
    required void Function(int min) onChanged,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: CountStepper(
      label: label,
      count: minutes ~/ 5,
      min: from ~/ 5,
      max: 24,
      text: (n) => text(n * 5),
      lessTip: less,
      moreTip: more,
      onChanged: (n) => setState(() => onChanged(n * 5)),
    ),
  );
}
