import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import 'form_sheet.dart';
import 'labels.dart' show momentText, wordsOf;
import 'scale_part.dart';

// id des Eintrags, null wenn nichts gespeichert wurde; mit row wird er ergänzt
Future<String?> showAnxietySheet(
  BuildContext context,
  AppDb db, {
  AnxietyRow? row,
  DateTime Function() now = DateTime.now,
}) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => AnxietySheet(db: db, now: now(), row: row),
);

class AnxietySheet extends StatefulWidget {
  const AnxietySheet({super.key, required this.db, required this.now, this.row});

  final AppDb db;
  final DateTime now;
  final AnxietyRow? row;

  @override
  State<AnxietySheet> createState() => _AnxietySheetState();
}

class _AnxietySheetState extends State<AnxietySheet> {
  final _trigger = TextEditingController();
  final _helped = TextEditingController();
  late final _triggersBefore = wordsOf(widget.row?.trigger);
  late final _helpBefore = wordsOf(widget.row?.helped);
  late var _triggers = _triggersBefore;
  late var _help = _helpBefore;
  late int? _strength = widget.row?.strength;
  late int? _after = widget.row?.after;
  // Fünf-Minuten-Schritte, null heißt ohne Dauer
  late final _fivesBefore = switch (widget.row?.minutes) {
    null => null,
    final min => min ~/ 5,
  };
  late int? _fives = _fivesBefore;
  late final When _now = (yesterday: false, time: TimeOfDay.fromDateTime(widget.now));
  late When _when = _now;
  var _busy = false;
  var _failed = false;
  var _asking = false;
  final _askLine = GlobalKey();

  @override
  void initState() {
    super.initState();
    for (final c in [_trigger, _helped]) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _trigger.dispose();
    _helped.dispose();
    super.dispose();
  }

  bool get _changed =>
      !listEquals(withTyped(_triggers, _trigger.text), _triggersBefore) ||
      !listEquals(withTyped(_help, _helped.text), _helpBefore) ||
      _strength != widget.row?.strength ||
      _after != widget.row?.after ||
      _fives != _fivesBefore ||
      _when != _now;

  Future<void> _save() async {
    if (_strength == null) {
      setState(() => _asking = true);
      return leadTo(_askLine);
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final minutes = _fives == null ? null : _fives! * 5;
      final trigger = withTyped(_triggers, _trigger.text).join('\n');
      final helped = withTyped(_help, _helped.text).join('\n');
      var id = widget.row?.id;
      if (id == null) {
        id = await widget.db.addAnxiety(
          at: whenAt(widget.now, _when),
          strength: _strength!,
          minutes: minutes,
          trigger: trigger,
          helped: helped,
          after: _after,
        );
      } else {
        await widget.db.changeAnxiety(
          id,
          strength: _strength!,
          minutes: minutes,
          trigger: trigger,
          helped: helped,
          after: _after,
        );
      }
      if (mounted) closeRoute(context, id);
    } catch (e) {
      logCause('Angst nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);

    return FormSheet(
      changed: _changed,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: !_changed || _busy ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(widget.row == null ? 'Angst notieren' : 'Eintrag ergänzen', style: type.headlineSmall),
        ),
        const SizedBox(height: 4),
        Text(switch (widget.row) {
          null => 'Nötig ist nur die Stärke.',
          final row => momentText(row.at),
        }, style: soft),
        const Heading('Stärke von 0 bis 10'),
        if (_asking && _strength == null) AskLine('Wie stark war die Angst?', key: _askLine),
        ScaleChips(about: 'Stärke', picked: _strength, onPick: (n) => setState(() => _strength = n)),
        if (widget.row == null) ...[
          const Heading('Wann'),
          WhenRow(now: widget.now, when: _when, onChanged: (w) => setState(() => _when = w)),
        ],
        const Heading('Wie lange'),
        Row(
          children: [
            Expanded(
              child: CountStepper(
                label: 'Dauer',
                count: _fives,
                min: 1,
                max: 48,
                start: 3,
                text: (n) => '${n * 5} min',
                emptyText: 'Dauer, noch nicht eingetragen',
                lessTip: 'Fünf Minuten weniger',
                moreTip: 'Fünf Minuten mehr',
                onChanged: (n) => setState(() => _fives = n),
              ),
            ),
            TextButton(
              onPressed: _fives == null ? null : () => setState(() => _fives = null),
              child: const Text('Leeren', semanticsLabel: 'Dauer leeren'),
            ),
          ],
        ),
        const Heading('Auslöser'),
        WordPicks(
          label: 'Auslöser',
          names: anxietyTriggers,
          picked: _triggers,
          text: _trigger,
          onPick: (word, on) => setState(() => _triggers = toggled(_triggers, word, on)),
        ),
        const Heading('Was hat geholfen?'),
        WordPicks(
          label: 'Was hat geholfen?',
          names: anxietyHelp,
          picked: _help,
          text: _helped,
          onPick: (word, on) => setState(() => _help = toggled(_help, word, on)),
        ),
        const Heading('Stärke danach'),
        ScaleChips(about: 'Stärke danach', picked: _after, onPick: (n) => setState(() => _after = n)),
      ],
    );
  }
}
