import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/signs.dart';
import '../../src/rust/api/signs.dart' show SignKind;
import '../../symbols.dart';
import '../../theme.dart';
import '../help/hotlines.dart';
import '../help/plan_screen.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import 'my_plan_edit.dart';
import 'signs.dart';
import 'signs_screen.dart';
import 'small_view.dart';

const planIcon = Icons.notes_rounded;
const highTitle = 'Wenn ich aufgedreht bin';
const earlyTitle = 'Wenn es kippt';
const helpPart = 'Das hilft mir';
const skipPart = 'Das lasse ich weg';

// öffnet die Hilfe-Seite; ohne ihn kommen die Nummern allein
typedef HelpOpener = void Function(BuildContext context);

const _route = 'my-plan';

Future<void> openMyPlan(NavigatorState nav, AppDb db, {bool high = false, HelpOpener? onHelp}) async {
  var open = false;
  nav.popUntil((top) {
    open = top.settings.name == _route;
    return true;
  });
  if (open) return;
  await nav.push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: _route),
      builder: (_) => MyPlanScreen(db: db, high: high, onHelp: onHelp),
    ),
  );
}

// Einstieg auf der Hilfe-Seite
class MyPlanRow extends StatefulWidget {
  const MyPlanRow(this.db, {super.key, required this.on, this.padding = EdgeInsets.zero, this.onHelp});

  final AppDb db;
  // ausgeschaltet nur, solange etwas im Plan steht
  final bool on;
  final EdgeInsets padding;
  final HelpOpener? onHelp;

  @override
  State<MyPlanRow> createState() => _MyPlanRowState();
}

class _MyPlanRowState extends State<MyPlanRow> {
  var _written = false;

  @override
  void initState() {
    super.initState();
    _look();
  }

  @override
  void didUpdateWidget(MyPlanRow old) {
    super.didUpdateWidget(old);
    if (old.on != widget.on) _look();
  }

  Future<void> _look() async {
    try {
      final written = [
        for (final stage in [PlanStage.early, PlanStage.high]) ...await widget.db.livePlanItems(stage),
      ].isNotEmpty;
      if (mounted) setState(() => _written = written);
    } catch (e) {
      logCause('Mein Plan nicht nachgesehen', e);
    }
  }

  @override
  Widget build(BuildContext context) => widget.on || _written
      ? Padding(
          padding: widget.padding,
          child: _DoorRow(myPlan, onTap: () => openMyPlan(Navigator.of(context), widget.db, onHelp: widget.onHelp)),
        )
      : const SizedBox.shrink();
}

class _DoorRow extends StatelessWidget {
  const _DoorRow(this.name, {required this.onTap});

  final String name;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    child: HelpCard(
      minHeight: 56,
      onTap: onTap,
      child: Row(
        children: [
          Expanded(child: Text(name, style: Theme.of(context).textTheme.titleMedium)),
          const SizedBox(width: 12),
          Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft, size: iconSize(context, 24)),
        ],
      ),
    ),
  );
}

typedef _Loaded = ({bool on, List<PlanItem> early, List<PlanItem> high, List<Sign> signs, bool elevated});

class MyPlanScreen extends StatefulWidget {
  const MyPlanScreen({super.key, required this.db, this.high = false, this.onHelp});

  final AppDb db;
  // kommt über den Hinweis zu „Aufgedreht“
  final bool high;
  final HelpOpener? onHelp;

  @override
  State<MyPlanScreen> createState() => _MyPlanScreenState();
}

class _MyPlanScreenState extends State<MyPlanScreen> {
  _Loaded? _plan;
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
      final prefs = await db.prefs();
      final loaded = (
        on: prefs.signsOn,
        early: await db.livePlanItems(PlanStage.early),
        high: await db.livePlanItems(PlanStage.high),
        signs: await db.liveSigns(),
        elevated: await elevatedAsked(db, prefs),
      );
      if (!mounted) return;
      setState(() {
        _plan = loaded;
        _failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.setSignsOn(on, today: await db.today());
      await _load();
    } catch (_) {
      if (mounted) snack(context, notSaved);
    }
  }

  void _edit() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MyPlanEditScreen(db: db)));

  void _editSigns() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SignsScreen(db: db)));

  void _help() => switch (widget.onHelp) {
    null => openHotlines(context, db: db),
    final open => open(context),
  };

  List<Widget> _lists(List<PlanItem> items) => [
    for (final (heading, kind) in [
      (helpPart, PlanKind.help),
      (skipPart, PlanKind.skip),
      (personHeading, PlanKind.person),
    ])
      if (items.any((e) => e.kind == kind)) ...[
        Heading(heading),
        for (final e in items)
          if (e.kind == kind)
            if (e.phone case final phone? when dialable(phone).isNotEmpty)
              CallCard(name: e.body, number: phone)
            else
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(e.body, style: Theme.of(context).textTheme.bodyLarge),
              ),
      ],
  ];

  // leer, solange nichts aufgeschrieben ist
  List<Widget> _written(_Loaded plan) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final early = _lists(plan.early);
    final high = _lists(plan.high);
    if (early.isEmpty && high.isEmpty) return const [];
    // Aufgeschriebenes steht immer da, nur der leere Abschnitt hängt an der Frage im Abend-Check
    final both = high.isNotEmpty || plan.elevated && widget.high;

    Widget title(String text) => Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Semantics(header: true, child: Text(text, style: cardTitle(context))),
    );

    final highPart = [
      title(highTitle),
      if (high.isEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text('Dafür steht noch nichts da.', style: soft),
        )
      else
        ...high,
    ];
    final earlyPart = [if (both && early.isNotEmpty) title(earlyTitle), ...early];

    return [
      const SizedBox(height: 16),
      Text('Das hast du dir für solche Tage aufgeschrieben.', style: type.bodyLarge),
      if (both && widget.high) ...highPart,
      ...earlyPart,
      if (both && !widget.high) ...highPart,
    ];
  }

  List<Widget> _content(_Loaded plan) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final written = _written(plan);

    return [
      if (written.isEmpty) ...[
        const SizedBox(height: 16),
        Text('Du hast noch nichts aufgeschrieben. Heute reicht eine Sache.', style: type.bodyLarge),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: FilledButton.icon(
            onPressed: _edit,
            icon: Icon(Icons.edit_rounded, size: iconSize(context)),
            label: const Text('Aufschreiben'),
          ),
        ),
      ] else
        ...written,
      const SizedBox(height: 12),
      Text('Hält das länger an, ist deine Praxis die richtige Stelle.', style: soft),
      SmallPart(db: db),
      ..._signs(plan),
    ];
  }

  // ausgeschaltet: was Mika aufgeschrieben hat, ohne Knöpfe und ohne gemessene Zeichen
  List<Widget> _readOnly(_Loaded plan) {
    final own = [
      for (final e in plan.early)
        if (e.kind == PlanKind.sign) e.body,
    ];
    return [
      ..._written(plan),
      if (own.isNotEmpty) const Heading(signHeading, padding: EdgeInsets.only(top: 28, bottom: 8)),
      for (final name in own)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(name, style: Theme.of(context).textTheme.bodyLarge),
        ),
    ];
  }

  List<Widget> _signs(_Loaded plan) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final asked = {
      for (final s in plan.signs)
        if (s.kind == SignKind.own) s.id: s,
    };
    final own = [
      for (final e in plan.early)
        if (e.kind == PlanKind.sign) (e.body, asked[e.id]),
    ];
    final measured = [
      for (final s in plan.signs)
        if (s.kind != SignKind.own) (nameOf(s), s),
    ];

    return [
      const Heading(signHeading, padding: EdgeInsets.only(top: 28, bottom: 8)),
      if (own.isEmpty && measured.isEmpty)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text('Noch keine Zeichen.', style: type.bodyLarge),
        ),
      for (final (name, sign) in [...own, ...measured])
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: type.bodyLarge),
                if (sign != null) Text(signLine(sign), style: soft),
              ],
            ),
          ),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: _editSigns,
          icon: Icon(Icons.tune_rounded, size: iconSize(context)),
          label: const Text('Zeichen bearbeiten'),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(
        title: const Text(myPlan),
        actions: [
          // wächst nur so weit wie der Titel daneben, sonst bliebe von ihm nichts übrig
          if (plan?.on ?? true)
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.34,
              child: Builder(
                builder: (context) => TextButton.icon(
                  onPressed: _edit,
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: const Text('Bearbeiten'),
                ),
              ),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24) + sideInset(context),
        children: [
          // anders als PlanRow auch dann, wenn sich nichts lesen lässt; die Nummern stehen immer dahinter
          _DoorRow(planRow, onTap: () => openPlan(Navigator.of(context), db)),
          if (_failed && plan == null)
            LoadFailed(padding: const EdgeInsets.only(top: 20), onRetry: _load)
          else if (plan != null && !plan.on) ...[
            AreaRow(name: myPlan, off: signsOff, on: false, onChanged: _switch),
            ..._readOnly(plan),
          ] else if (plan != null)
            ..._content(plan),
        ],
      ),
      bottomNavigationBar: HelpBar(onPressed: _help),
    );
  }
}

// steht fest unter der Seite, auch wenn sich darüber nichts lesen lässt
class HelpBar extends StatelessWidget {
  const HelpBar({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SafeArea(
      minimum: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 0) + sideInset(context),
        child: OutlinedButton.icon(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.chip),
          label: const Text('Hilfe'),
        ),
      ),
    );
  }
}
