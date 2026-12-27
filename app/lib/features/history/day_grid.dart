import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/motivation.dart' show DayStatus;
import '../../theme.dart';
import '../today/today.dart';
import 'day.dart' show loadStatuses;
import 'day_screen.dart';
import 'labels.dart';

String mondayOf(String day) => daysBefore(day, DateTime.parse(day).weekday - 1);

int _between(String from, String to) =>
    DateTime.parse('${to}T00:00:00Z').difference(DateTime.parse('${from}T00:00:00Z')).inDays;

// statuses beginnt am ersten Tag und endet heute, wie Rust sie liefert
List<DayStatus?> weekOf(List<DayStatus> statuses, String first, String monday) => [
  for (var i = 0; i < 7; i++)
    if (_between(first, daysBefore(monday, -i)) case final n when n >= 0 && n < statuses.length) statuses[n] else null,
];

// Spalte von heute in der Woche ab monday, sonst null
int? todayIn(String monday, String today) => switch (_between(monday, today)) {
  final n when n >= 0 && n < 7 => n,
  _ => null,
};

class Weekdays extends StatelessWidget {
  const Weekdays({super.key});

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return ExcludeSemantics(
      child: Row(
        children: [
          for (final d in weekdayShort)
            Expanded(
              child: Text(d, textAlign: TextAlign.center, style: small),
            ),
        ],
      ),
    );
  }
}

// eine Zeile Kästchen, null vor dem ersten Tag und nach heute
class WeekCells extends StatelessWidget {
  const WeekCells({super.key, required this.monday, required this.days, this.today, this.onDay});

  final String monday;
  final List<DayStatus?> days;
  final int? today;
  // null heißt nur ansehen, dann ist die Woche für TalkBack ein Satz
  final ValueChanged<String>? onDay;

  @override
  Widget build(BuildContext context) {
    final onDay = this.onDay;
    if (onDay == null) {
      // eigener Knoten, sonst hängt TalkBack den Monatsnamen davor in denselben Satz
      return Semantics(
        container: true,
        label: weekLabel(monday, days),
        excludeSemantics: true,
        child: Row(children: [for (final (i, d) in days.indexed) Expanded(child: _cell(i, d))]),
      );
    }
    return Row(
      children: [
        for (final (i, d) in days.indexed)
          Expanded(
            child: d == null
                ? _cell(i, d)
                : Semantics(
                    button: true,
                    label: dayLabel(daysBefore(monday, -i), d),
                    excludeSemantics: true,
                    onTap: () => onDay(daysBefore(monday, -i)),
                    // die Lücke zwischen den Kästchen gehört zur Tippfläche
                    child: InkResponse(
                      radius: 28,
                      onTap: () => onDay(daysBefore(monday, -i)),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Center(heightFactor: 1, child: _cell(i, d)),
                      ),
                    ),
                  ),
          ),
      ],
    );
  }

  Widget _cell(int i, DayStatus? d) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 3),
    child: AspectRatio(aspectRatio: 1, child: DayCell(d, today: i == today)),
  );
}

class DayCell extends StatelessWidget {
  const DayCell(this.status, {super.key, this.today = false});

  final DayStatus? status;
  final bool today;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    const radius = BorderRadius.all(Radius.circular(6));
    Widget dot(Color color, double size) => Center(
      child: FractionallySizedBox(
        widthFactor: size,
        heightFactor: size,
        child: DecoratedBox(
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
      ),
    );
    final mark = switch (status) {
      DayStatus.reached => const DecoratedBox(
        decoration: BoxDecoration(color: apricot, borderRadius: radius),
      ),
      DayStatus.rescued => DecoratedBox(
        decoration: const BoxDecoration(color: apricot, borderRadius: radius),
        child: dot(onCover, 0.26),
      ),
      DayStatus.rest || DayStatus.pause => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(color: p.ring, width: 1.5),
        ),
      ),
      DayStatus.free => dot(p.ring, 0.2),
      _ => const SizedBox.expand(),
    };
    if (!today) return mark;
    // heute rahmt das Kästchen, das Zeichen sitzt etwas eingerückt darin
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: p.ink, width: 2),
      ),
      child: Padding(padding: const EdgeInsets.all(4), child: mark),
    );
  }
}

// eine Woche gehört zum Monat ihres Donnerstags, wie bei ISO-Wochen
String _monthOf(String monday) => daysBefore(monday, -3).substring(0, 7);

// alle Tage seit dem ersten, neueste Woche unten und beim Öffnen sichtbar
class GridScreen extends StatefulWidget {
  const GridScreen({super.key, required this.db, required this.statuses, required this.today, this.onUndo});

  final AppDb db;
  final List<DayStatus> statuses;
  final String today;
  final VoidCallback? onUndo;

  @override
  State<GridScreen> createState() => _GridScreenState();
}

class _GridScreenState extends State<GridScreen> {
  late var _statuses = widget.statuses;
  late var _today = widget.today;

  Future<void> _open(String day) async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => DayScreen(
          db: widget.db,
          day: day,
          onUndo: () {
            _reload();
            widget.onUndo?.call();
          },
        ),
      ),
    );
    await _reload();
  }

  Future<void> _reload() async {
    try {
      final fresh = await loadStatuses(widget.db);
      if (fresh == null || !mounted) return;
      setState(() {
        _statuses = fresh.$1;
        _today = fresh.$2;
      });
    } catch (e) {
      logCause('Rückblick nicht neu geladen', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final (statuses, today) = (_statuses, _today);
    final first = daysBefore(today, statuses.length - 1);
    final last = mondayOf(today);
    final weeks = _between(mondayOf(first), last) ~/ 7 + 1;
    // liegt der Donnerstag der ältesten Woche vor dem ersten Tag, zählt sie zum Monat des ersten Tags
    String shown(int i) {
      final monday = daysBefore(last, 7 * i);
      return i == weeks - 1 && daysBefore(monday, -3).compareTo(first) < 0 ? first.substring(0, 7) : _monthOf(monday);
    }

    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final pad = const EdgeInsets.symmetric(horizontal: 17) + sideInset(context);
    // kleine Kästchen, damit Monate als Fläche lesbar sind; die Wochenansicht nutzt die volle Breite
    Widget narrow(Widget child) => Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 7 * 40),
        child: child,
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text(lookBackHeading)),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: const EdgeInsets.fromLTRB(3, 0, 3, 12) + pad, child: const _Legend()),
          Padding(padding: pad, child: narrow(const Weekdays())),
          const SizedBox(height: 6),
          Expanded(
            child: ListView.builder(
              reverse: true,
              padding: EdgeInsets.only(bottom: 16 + MediaQuery.paddingOf(context).bottom) + pad,
              itemCount: weeks,
              itemBuilder: (context, i) {
                final monday = daysBefore(last, 7 * i);
                final month = shown(i);
                final start = i == weeks - 1 || month != shown(i + 1) ? '$month-01' : null;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (start != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(3, 16, 3, 6),
                        child: Semantics(
                          header: true,
                          child: Text(monthLabel(start), style: type.labelMedium!.copyWith(color: p.inkSoft)),
                        ),
                      ),
                    narrow(
                      WeekCells(
                        monday: monday,
                        days: weekOf(statuses, first, monday),
                        today: todayIn(monday, today),
                        onDay: _open,
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend();

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    const marks = [DayStatus.reached, DayStatus.rescued, DayStatus.rest, DayStatus.free];
    return ExcludeSemantics(
      child: Wrap(
        spacing: 14,
        runSpacing: 6,
        children: [
          for (final (i, m) in marks.indexed)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox.square(dimension: 14, child: DayCell(m)),
                const SizedBox(width: 6),
                Text(cellNames[i], style: small),
              ],
            ),
        ],
      ),
    );
  }
}
