import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/visits.dart';
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show Today;
import 'visit.dart';
import 'visit_screen.dart';
import 'visit_sheet.dart';

Future<void> openVisits(BuildContext context, AppDb db, ValueListenable<Today?> live, Calendars calendars) =>
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => VisitsScreen(db: db, live: live, calendars: calendars),
      ),
    );

class VisitsScreen extends StatefulWidget {
  const VisitsScreen({
    super.key,
    required this.db,
    required this.live,
    required this.calendars,
    this.now = DateTime.now,
  });

  final AppDb db;
  // braucht das Rezept
  final ValueListenable<Today?> live;
  final Calendars calendars;
  final DateTime Function() now;

  @override
  State<VisitsScreen> createState() => _VisitsScreenState();
}

class _VisitsScreenState extends State<VisitsScreen> {
  ({bool on, List<Visit> visits, String day, int dayStartMin})? _stand;
  bool _failed = false;
  bool _open = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.entries.listen((_) => _load());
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
      final stand = await db.transaction(() async {
        final prefs = await db.prefs();
        return (
          on: prefs.visitOn,
          visits: await db.liveVisits(),
          day: await db.today(),
          dayStartMin: prefs.dayStartMin,
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = stand;
      });
    } catch (e) {
      logCause('Besuche nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(visitOn: Value(on)));
      await _load();
    } catch (e) {
      logCause('Besuch nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _add() async {
    if (_open) return;
    _open = true;
    try {
      final saved = await showVisitSheet(context, db, widget.calendars, now: widget.now);
      if (saved != null && mounted) offerUndo(context, 'Der Plan steht.', saved);
    } finally {
      _open = false;
    }
  }

  void _show(Visit v) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => VisitScreen(db: db, live: widget.live, calendars: widget.calendars, id: v.id, now: widget.now),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final now = widget.now();
    final visits = stand?.visits ?? const <Visit>[];
    final next = [
      for (final v in visits)
        if (!isOver(v, now)) v,
    ];
    final before = [
      for (final v in visits.reversed)
        if (isOver(v, now)) v,
    ];
    return SectionPage(
      title: visitHeading,
      photo: 'besuch',
      line: stand == null
          ? null
          : !stand.on
          ? 'Aus'
          : next.isEmpty
          ? 'Nichts geplant'
          : visitWhen(next.first.at, stand.day, stand.dayStartMin),
      children: [
        if (stand == null) ...[
          if (_failed) LoadFailed(onRetry: _load),
        ] else if (!stand.on)
          AreaRow(name: visitHeading, off: visitOff, on: false, onChanged: _switch)
        else ...[
          if (next.isEmpty) const SoftNote(noVisit),
          Align(
            key: const ValueKey('neu'),
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              child: FilledButton.icon(
                onPressed: _add,
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Besuch', semanticsLabel: 'Besuch eintragen'),
              ),
            ),
          ),
          for (final v in next) _card(v, stand.day, stand.dayStartMin),
          if (before.isNotEmpty)
            Folded(
              'Früher',
              key: const ValueKey('früher'),
              children: [for (final v in before) _card(v, stand.day, stand.dayStartMin)],
            ),
        ],
      ],
    );
  }

  Widget _card(Visit v, String day, int dayStartMin) {
    final p = Palette.of(context);
    final when = visitWhen(v.at, day, dayStartMin);
    return MergeSemantics(
      key: ValueKey(v.id),
      child: Semantics(
        button: true,
        child: Panel(
          onTap: () => _show(v),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(v.who.isEmpty ? when : v.who, style: cardTitle(context)),
                    const SizedBox(height: 2),
                    Text(
                      [if (v.who.isNotEmpty) when, v.canceledAt == null ? guests(v.people) : 'Abgesagt'].join(' · '),
                      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: p.inkSoft),
            ],
          ),
        ),
      ),
    );
  }
}
