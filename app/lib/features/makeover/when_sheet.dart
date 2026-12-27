import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/makeover.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/section_card.dart' show roomForSymbol;
import '../shell/suggestions.dart';
import '../tasks/labels.dart';
import '../today/today.dart';
import 'makeover.dart';

typedef Laid = ({String text, Future<void> Function() undo});

Future<Laid?> showWhenSheet(
  BuildContext context,
  AppDb db,
  RoomSketch sketch, {
  required String day,
  required bool later,
}) => showModalBottomSheet<Laid>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => WhenSheet(db: db, sketch: sketch, day: day, later: later),
);

class WhenSheet extends StatefulWidget {
  const WhenSheet({super.key, required this.db, required this.sketch, required this.day, required this.later});

  final AppDb db;
  final RoomSketch sketch;
  final String day;
  // heute ist geschafft oder ruhig und soll es bleiben
  final bool later;

  @override
  State<WhenSheet> createState() => _WhenSheetState();
}

class _WhenSheetState extends State<WhenSheet> {
  // Tage ab heute; null, sobald ein fester Tag gewählt ist
  late int? _ahead = widget.later ? 1 : 0;
  String? _on;
  bool _busy = false;
  bool _failed = false;

  // ab Freitag wäre Samstag schon „Morgen“ oder „Heute“
  late final _saturday = switch (DateTime.parse(widget.day).weekday) {
    final weekday when weekday < DateTime.friday => daysBefore(widget.day, weekday - DateTime.saturday),
    _ => null,
  };

  bool get _other => _on != null && _on != _saturday;

  void _pick({int? ahead, String? on}) => setState(() {
    _ahead = ahead;
    _on = on;
  });

  Future<void> _otherDay() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime.parse(_on ?? nextDay(widget.day)),
      firstDate: DateTime.parse(widget.day),
      lastDate: DateTime.parse(daysBefore(widget.day, -365)),
      helpText: 'An welchem Tag?',
    );
    if (picked == null || !mounted) return;
    _pick(on: picked.toIso8601String().substring(0, 10));
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      // um 04:00 kann „Morgen“ ein anderer Tag geworden sein
      final today = await widget.db.today();
      final day = switch (_ahead) {
        final ahead? => daysBefore(today, -ahead),
        null => _on!.compareTo(today) < 0 ? today : _on!,
      };
      final undo = await widget.db.startSketch(widget.sketch, day: day, minutes: sketchMinutes(widget.sketch));
      if (mounted) closeRoute(context, (text: 'Angelegt: ${widget.sketch.title}', undo: undo));
    } catch (e) {
      logCause('Zimmer-Idee nicht angelegt', e);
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
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _busy ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: roomForSymbol(context) ? Icon(Icons.add_rounded, size: iconSize(context)) : null,
        label: const Text('Aufgabe anlegen'),
      ),
      children: [
        Semantics(header: true, child: Text('Wann passt es?', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(widget.sketch.title, style: soft),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PickChip('Heute', selected: _ahead == 0, onSelected: (_) => _pick(ahead: 0)),
            PickChip('Morgen', selected: _ahead == 1, onSelected: (_) => _pick(ahead: 1)),
            if (_saturday case final saturday?)
              PickChip(
                'Am Wochenende',
                selected: _on == saturday,
                onSelected: (_) => _pick(on: saturday),
              ),
            PickChip(_other ? shortDay(_on!) : 'Anderer Tag', selected: _other, onSelected: (_) => _otherDay()),
          ],
        ),
        if (widget.sketch.buys.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text('Der Einkauf steht als Schritt mit in der Aufgabe.', style: soft),
        ],
      ],
    );
  }
}
