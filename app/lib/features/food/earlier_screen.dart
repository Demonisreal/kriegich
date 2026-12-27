import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import '../today/today.dart';
import 'food_screen.dart' show MealRow;
import 'meal_sheet.dart';
import 'scan_kit.dart';

// alle Mahlzeiten vor heute, nach Tagen, ohne Summen
class EarlierScreen extends StatefulWidget {
  const EarlierScreen({super.key, required this.db, required this.live, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final ScanKit? scan;

  @override
  State<EarlierScreen> createState() => _EarlierScreenState();
}

class _EarlierScreenState extends State<EarlierScreen> {
  // Tage als Überschrift zwischen den Mahlzeiten
  List<Object>? _rows;
  bool _failed = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  @override
  void initState() {
    super.initState();
    _changes = widget.db.foodChanges.listen((_) => _load());
    widget.live.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    widget.live.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final today = await widget.db.today();
      final byDay = <String, List<Meal>>{};
      for (final m in (await widget.db.liveMeals()).reversed) {
        if (m.day.compareTo(today) < 0) byDay.putIfAbsent(m.day, () => []).insert(0, m);
      }
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _rows = [
          for (final MapEntry(key: day, value: meals) in byDay.entries) ...[_label(day, today), ...meals],
        ];
      });
    } catch (e) {
      logCause('Früheres Essen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  String _label(String day, String today) {
    if (day == daysBefore(today, 1)) return 'Gestern';
    final year = day.substring(0, 4);
    return [dateLabel(day), if (year != today.substring(0, 4)) year].join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final rows = _rows;
    return Scaffold(
      appBar: AppBar(title: const Text('Früher gegessen')),
      body: switch (rows) {
        null when _failed => LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load),
        null => null,
        [] => Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
          child: const SoftNote('Hier ist noch nichts eingetragen.'),
        ),
        _ => ListView.builder(
          padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sides,
          itemCount: rows.length,
          itemBuilder: (context, i) => switch (rows[i]) {
            final Meal m => MealRow(
              key: ValueKey(m.id),
              meal: m,
              onTap: () => showMealSheet(context, widget.db, widget.live, meal: m, scan: widget.scan),
            ),
            final day => Heading('$day', padding: EdgeInsets.fromLTRB(20, i == 0 ? 4 : 20, 20, 2)),
          },
        ),
      },
    );
  }
}
