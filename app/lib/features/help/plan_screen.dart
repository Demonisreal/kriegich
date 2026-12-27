import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import 'hotlines.dart';
import 'plan_edit.dart';

const planRow = 'Wenn es akut ist';
const signHeading = 'Daran merke ich es';
const helpHeading = 'Das hat schon geholfen';
const personHeading = 'Da rufe ich an';

const _route = 'plan';

// von der Sperre aus kann er schon oben liegen
Future<void> openPlan(NavigatorState nav, AppDb db) async {
  var open = false;
  nav.popUntil((top) {
    open = top.settings.name == _route;
    return true;
  });
  if (open) return;
  await nav.push(
    MaterialPageRoute<void>(
      settings: const RouteSettings(name: _route),
      builder: (_) => PlanScreen(db: db),
    ),
  );
}

// fehlt nur, wenn sich der Plan nicht lesen lässt
class PlanRow extends StatefulWidget {
  const PlanRow(this.db, {super.key});

  final AppDb db;

  @override
  State<PlanRow> createState() => _PlanRowState();
}

class _PlanRowState extends State<PlanRow> {
  var _readable = true;

  @override
  void initState() {
    super.initState();
    _probe();
  }

  Future<void> _probe() async {
    try {
      await widget.db.livePlanItems(PlanStage.crisis);
    } catch (_) {
      if (mounted) setState(() => _readable = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_readable) return const SizedBox.shrink();
    return Semantics(
      container: true,
      button: true,
      child: HelpCard(
        minHeight: 56,
        onTap: () => openPlan(Navigator.of(context), widget.db),
        child: Row(
          children: [
            Expanded(child: Text(planRow, style: Theme.of(context).textTheme.titleMedium)),
            const SizedBox(width: 12),
            Icon(Icons.chevron_right_rounded, color: Palette.of(context).inkSoft, size: iconSize(context, 24)),
          ],
        ),
      ),
    );
  }
}

class PlanScreen extends StatefulWidget {
  const PlanScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<PlanScreen> createState() => _PlanScreenState();
}

class _PlanScreenState extends State<PlanScreen> {
  List<PlanItem>? _plan;
  var _failed = false;
  late final StreamSubscription<void> _entries;

  @override
  void initState() {
    super.initState();
    // auch „Rückgängig“ kommt so an, wenn die Bearbeiten-Seite schon zu ist
    _entries = widget.db.entries.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final plan = await widget.db.livePlanItems(PlanStage.crisis);
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  void _edit() => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PlanEditScreen(db: widget.db)));

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final plan = _plan;

    List<Widget> part(String heading, PlanKind kind) {
      final own = [
        for (final e in plan!)
          if (e.kind == kind) e,
      ];
      return [
        if (own.isNotEmpty) Heading(heading, padding: const EdgeInsets.only(top: 28, bottom: 8)),
        for (final e in own)
          if (e.phone case final phone? when dialable(phone).isNotEmpty)
            CallCard(name: e.body, number: phone)
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(e.body, style: type.bodyLarge),
            ),
      ];
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Plan'),
        actions: [
          // wächst nur so weit wie der Titel daneben, sonst bliebe von ihm nichts übrig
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
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Hotlines(db: widget.db),
          if (_failed && plan == null)
            LoadFailed(padding: const EdgeInsets.only(top: 20), onRetry: _load)
          else if (plan != null && plan.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Text('Hier kannst du aufschreiben, was dir hilft.', style: soft),
            )
          else if (plan != null) ...[
            ...part(signHeading, PlanKind.sign),
            ...part(helpHeading, PlanKind.help),
            ...part(personHeading, PlanKind.person),
          ],
        ],
      ),
    );
  }
}
