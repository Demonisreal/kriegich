import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../history/form_sheet.dart' show FormSheet;
import '../shell/editor_page.dart' show Change;
import '../shell/pick_time.dart';
import '../today/today.dart' show daysBefore;
import 'health.dart';

// auch falsche Tage lassen sich wählen, sonst wüsste niemand, warum sie grau sind
Future<String?> pickDay(
  BuildContext context, {
  required String day,
  required String today,
  required String help,
}) async {
  final picked = await pickDate(
    context,
    from: DateTime.parse(day),
    first: DateTime(1950),
    last: DateTime.parse(daysBefore(today, -20 * 365)),
    // vor vier Uhr früh ist noch gestern
    today: DateTime.parse(today),
    help: help,
  );
  return picked?.toIso8601String().substring(0, 10);
}

const futureDay = 'Der Tag liegt noch vor dir.';
const pastDay = 'Der Tag ist schon vorbei.';

// „War dort“ und „Termin steht“, gespeichert wird mit dem Tipp auf den Tag
Future<Change?> showDaySheet(
  BuildContext context,
  AppDb db, {
  required String title,
  required bool past,
  required Future<Change> Function(String day) save,
}) => showModalBottomSheet<Change>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _DaySheet(db: db, title: title, past: past, save: save),
);

class _DaySheet extends StatefulWidget {
  const _DaySheet({required this.db, required this.title, required this.past, required this.save});

  final AppDb db;
  final String title;
  final bool past;
  final Future<Change> Function(String day) save;

  @override
  State<_DaySheet> createState() => _DaySheetState();
}

class _DaySheetState extends State<_DaySheet> {
  String? _day;
  String? _problem;
  bool _failed = false;
  bool _busy = false;

  Future<void> _take(Future<String?> Function(String today) pick) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final day = await pick(await widget.db.today());
      if (day == null || !mounted) return;
      // der Kalender kann über die Tagesgrenze offen gestanden haben
      final today = await widget.db.today();
      final order = day.compareTo(today);
      if (!mounted) return;
      setState(() {
        _day = day;
        _failed = false;
        _problem = switch (order) {
          > 0 when widget.past => futureDay,
          < 0 when !widget.past => pastDay,
          _ => null,
        };
      });
      if (_problem != null) return;
      final change = await widget.save(day);
      if (mounted) closeRoute(context, change);
    } catch (e) {
      logCause('Vorsorge nicht gespeichert', e);
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _other() =>
      _take((today) => pickDay(context, day: _day ?? today, today: today, help: widget.past ? _asked : _planned));

  static const _asked = 'Wann warst du dort?';
  static const _planned = 'An welchem Tag?';

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    return FormSheet(
      busy: _busy,
      failed: _failed,
      foot: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (_failed)
            FilledButton.icon(
              onPressed: _busy ? null : () => _take((_) async => _day),
              icon: Icon(Icons.refresh_rounded, size: icon),
              label: const Text('Noch mal versuchen'),
            )
          else if (widget.past)
            FilledButton.icon(
              onPressed: _busy ? null : () => _take((today) async => today),
              icon: Icon(Icons.check_rounded, size: icon),
              label: const Text('Heute'),
            ),
          OutlinedButton.icon(
            onPressed: _busy ? null : _other,
            icon: Icon(Icons.event_rounded, size: icon),
            label: Text(widget.past || _day != null ? 'Anderer Tag' : 'Tag wählen'),
          ),
        ],
      ),
      children: [
        Semantics(header: true, child: Text(widget.past ? _asked : _planned, style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(widget.title, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
        if (_day case final day? when _failed || _problem != null) ...[
          const SizedBox(height: 16),
          Text(fullDate(day), style: type.titleMedium),
        ],
        if (_problem case final problem?) Semantics(liveRegion: true, child: Text(problem, style: type.bodyLarge)),
      ],
    );
  }
}
