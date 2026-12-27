import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../help/hotlines.dart';
import '../help/plan_edit.dart';
import '../help/plan_screen.dart' show personHeading;
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../therapy/name_list.dart';
import 'my_plan_screen.dart';
import 'signs.dart';

const _maxBody = 200;

// Vorschläge ohne Quelle, am besten mit der Behandlung durchgehen
const planIdeas = {
  PlanStage.early: {
    PlanKind.help: ['Kurz rausgehen', 'Etwas Warmes essen', 'Eine Sache am Tag reicht', 'Musik hören'],
    PlanKind.skip: ['Schlagzeilen lesen', 'Neue Verpflichtungen'],
    PlanKind.person: ['Meine Praxis', 'Jemand aus der Familie', 'Ein Freund'],
  },
  PlanStage.high: {
    PlanKind.help: [
      'Abends früh runterfahren',
      'Feste Schlafenszeit',
      'Mir weniger vornehmen',
      'Ruhiger Raum, wenig Licht',
    ],
    PlanKind.skip: ['Kaffee am Nachmittag', 'Große Käufe', 'Wichtige Entscheidungen', 'Neue Projekte anfangen'],
    PlanKind.person: ['Meine Praxis', 'Jemand, der mich gut kennt'],
  },
};

// gehört an jedes Feld zum Aufschreiben
class NotRead extends StatelessWidget {
  const NotRead(this.db, {super.key});

  final AppDb db;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Kriegich liest das nicht mit. Wenn es akut ist, ist Hilfe hier.',
          style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: p.inkSoft),
        ),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: TextButton.icon(
            onPressed: () => openHotlines(context, db: db),
            icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: Theme.of(context).colorScheme.surface),
            label: const Text('Hilfe'),
          ),
        ),
      ],
    );
  }
}

// jeder Tipp ist gleich gespeichert, wie beim Sicherheitsplan
class MyPlanEditScreen extends StatefulWidget {
  const MyPlanEditScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<MyPlanEditScreen> createState() => _MyPlanEditScreenState();
}

class _MyPlanEditScreenState extends State<MyPlanEditScreen> {
  Map<PlanStage, List<PlanItem>>? _plan;
  var _failed = false;
  late final StreamSubscription<void> _entries;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final high = await db.livePlanItems(PlanStage.high);
      final plan = {
        PlanStage.early: await db.livePlanItems(PlanStage.early),
        if (high.isNotEmpty || await elevatedAsked(db, await db.prefs())) PlanStage.high: high,
      };
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _try(NavigatorState nav, Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {
      if (nav.mounted) snack(nav.context, notSaved);
    }
  }

  Future<void> _order(PlanStage stage, List<String> ids) async {
    // sofort umsortiert zeigen, sonst springt die Zeile beim Loslassen kurz zurück
    setState(() {
      final moved = {for (final e in _plan![stage]!) e.id: e};
      _plan![stage] = [
        for (final e in _plan![stage]!)
          if (!ids.contains(e.id)) e,
        for (final id in ids) moved[id]!,
      ];
    });
    await _try(Navigator.of(context), () => db.sortPlanItems(ids));
    await _load();
  }

  Future<void> _edit(PlanStage stage, PlanKind kind, [String? id]) async {
    final entry = id == null ? null : _plan![stage]!.firstWhere((e) => e.id == id);
    final gone = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => PlanEntrySheet(
        db: db,
        stage: stage,
        kind: kind,
        entry: entry,
        people: planIdeas[stage]![PlanKind.person]!,
        note: Padding(padding: const EdgeInsets.only(top: 12), child: NotRead(db)),
      ),
    );
    if (gone != true || !mounted) return;
    final nav = Navigator.of(context);
    snack(context, 'Gelöscht: ${entry!.body}', undo: () => _try(nav, () => db.restorePlanItem(entry.id)));
  }

  List<Widget> _stage(PlanStage stage, List<PlanItem> items) {
    List<PlanItem> own(PlanKind kind) => [
      for (final e in items)
        if (e.kind == kind) e,
    ];

    List<Widget> part(String heading, PlanKind kind, Widget add) => [
      Heading(heading, padding: const EdgeInsets.only(top: 24, bottom: 4)),
      NameList(
        names: [
          for (final e in own(kind)) (id: e.id, name: [e.body, ?e.phone].join('\n')),
        ],
        onOrder: (ids) => _order(stage, ids),
        icon: Icons.edit_rounded,
        word: 'Ändern',
        tip: (name) => '${name.replaceAll('\n', ', ')} ändern',
        onButton: (id) => _edit(stage, kind, id),
      ),
      const SizedBox(height: 8),
      add,
    ];

    Widget adder(PlanKind kind, String what) => AddName(
      key: ValueKey((stage, kind)),
      what: what,
      spoken: 'Neuer Eintrag: $what',
      hint: 'In deinen Worten',
      ideas: planIdeas[stage]![kind]!,
      have: [for (final e in own(kind)) e.body],
      maxLength: _maxBody,
      extra: NotRead(db),
      onAdd: (body) async {
        await db.savePlanItem(stage: stage, kind: kind, body: body);
      },
    );

    return [
      ...part(helpPart, PlanKind.help, adder(PlanKind.help, 'Was hilft')),
      ...part(skipPart, PlanKind.skip, adder(PlanKind.skip, 'Was ich weglasse')),
      ...part(
        personHeading,
        PlanKind.person,
        Align(
          alignment: Alignment.centerLeft,
          child: MarkedChip(
            Icons.add_rounded,
            'Person oder Stelle',
            spoken: 'Neue Person oder Stelle',
            onPressed: () => _edit(stage, PlanKind.person),
          ),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;

    Widget title(String text) => Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Semantics(header: true, child: Text(text, style: cardTitle(context))),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Plan bearbeiten')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          NotRead(db),
          if (_failed && plan == null)
            LoadFailed(padding: const EdgeInsets.only(top: 12), onRetry: _load)
          else if (plan != null) ...[
            if (plan.containsKey(PlanStage.high)) title(earlyTitle),
            ..._stage(PlanStage.early, plan[PlanStage.early]!),
            if (plan[PlanStage.high] case final high?) ...[title(highTitle), ..._stage(PlanStage.high, high)],
          ],
        ],
      ),
    );
  }
}
