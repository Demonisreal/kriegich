import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../src/rust/api/health.dart';
import '../../theme.dart';
import '../account/secure.dart';
import '../settings/area_row.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/editor_page.dart' show Change;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show nextDay;
import 'checkup_editor.dart';
import 'day_sheet.dart';
import 'fields.dart';
import 'finding_editor.dart';
import 'finding_screen.dart';
import 'health.dart';
import 'lab_editor.dart';
import 'lab_screen.dart';
import 'practice_screen.dart';
import 'shot_editor.dart';

class HealthScreen extends StatefulWidget {
  const HealthScreen({super.key, required this.db, required this.kit});

  final AppDb db;
  final PhotoKit kit;

  @override
  State<HealthScreen> createState() => _HealthScreenState();
}

typedef _Stand = ({
  bool on,
  List<Checkup> all,
  List<LabRow> labs,
  List<Shot> shots,
  List<Finding> findings,
  String day,
});

bool _noted(_Stand s) => s.labs.isNotEmpty || s.shots.isNotEmpty || s.findings.isNotEmpty;

class _HealthScreenState extends State<HealthScreen> with Secure {
  _Stand? _stand;
  bool _failed = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.healthChanges.listen((_) => _load());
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
      final stand = await db.transaction(
        () async => (
          on: (await db.prefs()).healthOn,
          all: await db.liveCheckups(),
          labs: await db.labRows(),
          shots: await db.liveShots(),
          findings: await db.liveFindings(),
          day: await db.today(),
        ),
      );
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
      });
    } catch (e) {
      logCause('Gesundheitsakte nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(healthOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _ask(Future<Change?> Function() open) => tellChange(context, open);

  Future<void> _open(Widget editor) =>
      _ask(() => Navigator.push<Change>(context, MaterialPageRoute(builder: (_) => editor)));

  void _go(Widget page) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

  Future<void> _edit([Checkup? c]) => _open(CheckupEditor(db: db, checkup: c));

  Future<void> _wasThere(Checkup c) => _ask(
    () => showDaySheet(
      context,
      db,
      title: c.title,
      past: true,
      save: (day) async => (text: 'War dort: ${c.title}', undo: await db.wasThere(c.id, day)),
    ),
  );

  Future<void> _planned(Checkup c) => _ask(
    () => showDaySheet(
      context,
      db,
      title: c.title,
      past: false,
      save: (day) async {
        final until = nextDay(day);
        return (text: 'Ruhig bis ${fullDate(until)}', undo: await db.quietCheckup(c.id, until));
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: healthHeading,
      photo: 'gesundheitsakte',
      line: switch (stand) {
        null => null,
        _ when !stand.on => 'Aus',
        _ => healthLine(stand.all, stand.day, noted: _noted(stand)),
      },
      children: [
        if (_failed) LoadFailed(padding: const EdgeInsets.only(top: 4), onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: healthHeading, off: healthOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ..._content(stand),
      ],
    );
  }

  List<Widget> _content(_Stand stand) {
    final dues = {for (final c in stand.all) c.id: ?dueOn(checkup: checkupFact(c))};
    final dated = [
      for (final c in stand.all)
        if (dues.containsKey(c.id)) c,
    ]..sort((a, b) => dues[a.id]!.compareTo(dues[b.id]!));
    final next = dated.take(2).toList();
    final rest = [...dated.skip(2), ...stand.all.where((c) => !dues.containsKey(c.id))];
    Widget card(Checkup c) => _CheckupCard(
      key: ValueKey(c.id),
      checkup: c,
      due: dues[c.id],
      day: stand.day,
      onWasThere: () => _wasThere(c),
      onPlanned: () => _planned(c),
      onEdit: () => _edit(c),
    );
    final plus = Icon(Icons.add_rounded, size: iconSize(context));
    final (:labs, :shots, :findings, on: _, all: _, day: _) = stand;
    return [
      if (stand.all.isEmpty && !_noted(stand)) const SoftNote('Noch nichts eingetragen. Fang mit dem Zahnarzt an.'),
      Padding(
        key: const ValueKey('neu'),
        padding: const EdgeInsets.only(top: 4, bottom: 14),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: _edit,
              icon: plus,
              label: const Text('Vorsorge', semanticsLabel: 'Vorsorge eintragen'),
            ),
            for (final (word, editor) in [
              ('Blutwerte', () => LabEditor(db: db)),
              ('Impfung', () => ShotEditor(db: db)),
              ('Befund', () => FindingEditor(db: db, kit: widget.kit)),
            ])
              OutlinedButton.icon(
                onPressed: () => _open(editor()),
                icon: plus,
                label: Text(word, semanticsLabel: '$word eintragen'),
              ),
          ],
        ),
      ),
      const SoftNote(healthSaved),
      if (next.isNotEmpty) ...[const Heading('Als Nächstes', padding: groupHeading), for (final c in next) card(c)],
      if (rest.isNotEmpty) ...[
        Heading(next.isEmpty ? 'Einträge' : 'Weitere Einträge', padding: groupHeading),
        for (final c in rest) card(c),
      ],
      if (_noted(stand))
        Padding(
          padding: const EdgeInsets.only(top: 14),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => showPractice(context, db, labs: labs, shots: shots, findings: findings),
              icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
              label: const Text('In der Praxis zeigen'),
            ),
          ),
        ),
      if (labs.isNotEmpty) ...[
        const Heading('Blutwerte', padding: groupHeading),
        _Rows([
          for (final rows in byName(labs))
            if (rows.first case (:final report, :final value))
              (
                title: value.name,
                line: '${amountText(value)} · ${fullDate(report.day)}',
                onTap: () => _go(LabScreen(db: db, name: value.name)),
              ),
        ]),
        const SoftNote(labFoot),
      ],
      if (findings.isNotEmpty) ...[
        const Heading('Befunde', padding: groupHeading),
        _Rows([
          for (final f in findings)
            (
              title: f.title,
              line: findingLine(f),
              onTap: () => _go(FindingScreen(db: db, kit: widget.kit, finding: f)),
            ),
        ]),
      ],
      if (shots.isNotEmpty) ...[
        const Heading('Impfungen', padding: groupHeading),
        _Rows([
          for (final s in shots)
            (title: s.name, line: fullDate(s.day), onTap: () => _open(ShotEditor(db: db, shot: s))),
        ]),
      ],
    ];
  }
}

class _Rows extends StatelessWidget {
  const _Rows(this.rows);

  final List<({String title, String line, VoidCallback onTap})> rows;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    return Panel(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        children: [
          for (final (:title, :line, :onTap) in rows)
            MergeSemantics(
              child: Semantics(
                button: true,
                child: InkWell(
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              WholeWord(title, style: type.titleMedium!),
                              Text(line, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                            ],
                          ),
                        ),
                        if (roomForSymbol(context)) Icon(Icons.chevron_right_rounded, color: p.inkSoft),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CheckupCard extends StatelessWidget {
  const _CheckupCard({
    super.key,
    required this.checkup,
    required this.due,
    required this.day,
    required this.onWasThere,
    required this.onPlanned,
    required this.onEdit,
  });

  final Checkup checkup;
  final String? due;
  final String day;
  final VoidCallback onWasThere;
  final VoidCallback onPlanned;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final asks = nextCheckup(all: [checkupFact(checkup)], today: day) != null;
    final soft = type.bodySmall!.copyWith(color: asks ? p.playerSoft : p.inkSoft);
    return Panel(
      due: asks,
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(checkup.title, style: cardTitle(context)),
          const SizedBox(height: 2),
          Text(datesText(checkup, due), style: soft),
          if (due == null && checkup.lastDay != null) Text(noSpan, style: soft),
          if (isQuiet(checkup, day)) Text('Ruhig bis ${fullDate(checkup.quietUntil!)}', style: soft),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: onWasThere,
                icon: Icon(Icons.check_rounded, size: icon),
                label: Text('War dort', semanticsLabel: '${checkup.title}, war dort'),
              ),
              // ohne Datum meldet sich nichts, das ruhig sein könnte
              if (due != null)
                OutlinedButton.icon(
                  onPressed: onPlanned,
                  icon: Icon(Icons.event_rounded, size: icon),
                  label: Text('Termin steht', semanticsLabel: '${checkup.title}, Termin steht'),
                ),
            ],
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: TextButton.icon(
              onPressed: onEdit,
              icon: Icon(Icons.edit_rounded, size: icon),
              label: Text('Ändern', semanticsLabel: '${checkup.title} ändern'),
            ),
          ),
        ],
      ),
    );
  }
}
