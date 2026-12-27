import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart' show momentText;
import '../history/scale_part.dart';
import '../shell/suggestions.dart';

// id des Eintrags, null wenn nichts gespeichert wurde; mit row wird er ergänzt
Future<String?> showSituationSheet(
  BuildContext context,
  AppDb db, {
  Situation? row,
  DateTime Function() now = DateTime.now,
}) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _SituationSheet(db: db, now: now(), row: row),
);

class _SituationSheet extends StatefulWidget {
  const _SituationSheet({required this.db, required this.now, required this.row});

  final AppDb db;
  final DateTime now;
  final Situation? row;

  @override
  State<_SituationSheet> createState() => _SituationSheetState();
}

class _SituationSheetState extends State<_SituationSheet> {
  late final _situation = TextEditingController(text: widget.row?.situation);
  late final _feeling = TextEditingController(text: widget.row?.feeling);
  late final _thought = TextEditingController(text: widget.row?.thought);
  late final _behavior = TextEditingController(text: widget.row?.behavior);
  late int? _strength = widget.row?.strength;
  late final When _now = (yesterday: false, time: TimeOfDay.fromDateTime(widget.now));
  late When _when = _now;
  var _busy = false;
  var _failed = false;
  var _asking = false;
  final _askLine = GlobalKey();

  List<TextEditingController> get _texts => [_situation, _feeling, _thought, _behavior];

  bool get _empty => _situation.text.trim().isEmpty;

  bool get _changed {
    final row = widget.row;
    final before = [row?.situation, row?.feeling, row?.thought, row?.behavior];
    return _texts.indexed.any((t) => t.$2.text != (before[t.$1] ?? '')) || _strength != row?.strength || _when != _now;
  }

  @override
  void initState() {
    super.initState();
    for (final c in _texts) {
      c.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final c in _texts) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_empty) {
      setState(() => _asking = true);
      return leadTo(_askLine);
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      var id = widget.row?.id;
      if (id == null) {
        id = await widget.db.addSituation(
          at: whenAt(widget.now, _when),
          situation: _situation.text,
          feeling: _feeling.text,
          strength: _strength,
          thought: _thought.text,
          behavior: _behavior.text,
        );
      } else {
        await widget.db.changeSituation(
          id,
          situation: _situation.text,
          feeling: _feeling.text,
          strength: _strength,
          thought: _thought.text,
          behavior: _behavior.text,
        );
      }
      if (mounted) closeRoute(context, id);
    } catch (e) {
      logCause('Situation nicht gespeichert', e);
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

    Widget field(String label, TextEditingController text, String hint, {bool long = true}) => Semantics(
      label: label,
      child: TextField(
        controller: text,
        maxLines: long ? null : 1,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(hintText: hint),
      ),
    );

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
          child: Text(widget.row == null ? 'Situation notieren' : 'Situation ergänzen', style: type.headlineSmall),
        ),
        const SizedBox(height: 4),
        Text(switch (widget.row) {
          null => 'Nötig ist nur die Situation.',
          final row => momentText(row.at),
        }, style: soft),
        const Heading('Situation'),
        if (_asking && _empty) AskLine('Was ist passiert?', key: _askLine),
        field('Situation', _situation, 'z. B. Streit am Telefon'),
        if (widget.row == null) ...[
          const Heading('Wann'),
          WhenRow(now: widget.now, when: _when, onChanged: (w) => setState(() => _when = w)),
        ],
        const Heading('Gefühl'),
        FillChips(names: feelings, text: _feeling),
        field('Gefühl', _feeling, 'Etwas anderes', long: false),
        const Heading('Stärke von 0 bis 10'),
        ScaleChips(about: 'Stärke', picked: _strength, onPick: (n) => setState(() => _strength = n)),
        const Heading('Gedanke'),
        field('Gedanke', _thought, 'Was ging dir durch den Kopf?'),
        const Heading('Verhalten'),
        field('Verhalten', _behavior, 'Was hast du gemacht?'),
      ],
    );
  }
}
