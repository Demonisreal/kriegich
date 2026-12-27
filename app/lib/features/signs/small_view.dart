import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/signs.dart';
import '../../theme.dart';
import '../shell/suggestions.dart';
import '../today/calm.dart';
import '../today/today.dart' show calmOpenKey, weekdayOf;
import 'my_plan_screen.dart';
import 'signs.dart' show myPlan;

const smallHeading = 'Kleinere Ansicht';

Future<void> _undo(NavigatorState nav, Future<void> Function() back) async {
  try {
    await back();
  } catch (_) {
    if (nav.mounted) snack(nav.context, notSaved);
  }
}

Future<void> startSmall(BuildContext context, AppDb db, int days) async {
  final nav = Navigator.of(context);
  try {
    final today = await db.today();
    final (:id, :before, :until, :open) = await db.transaction(() async {
      final open = (await db.dismissedHints(today)).contains(calmOpenKey);
      final (:id, :before, :until) = await db.startSmallView(today, days);
      // „Doch etwas machen“ von vorhin ließe heute alles stehen
      await db.undoHint(today, calmOpenKey);
      return (id: id, before: before, until: until, open: open);
    });
    if (!nav.mounted) return;
    snack(
      nav.context,
      'Kleinere Ansicht bis ${weekdayOf(until)}.',
      undo: () => _undo(
        nav,
        () => db.transaction(() async {
          await db.undoSmallView(id, before);
          if (open) await db.dismissHint(today, calmOpenKey);
        }),
      ),
    );
  } catch (_) {
    if (nav.mounted) snack(nav.context, notSaved);
  }
}

Future<void> endSmall(BuildContext context, AppDb db) async {
  final nav = Navigator.of(context);
  try {
    final today = await db.today();
    final stopped = await db.stopSmallView(today);
    if (!nav.mounted) return;
    if (stopped == null) return snack(nav.context, 'Die kleinere Ansicht ist schon vorbei.');
    snack(
      nav.context,
      'Kleinere Ansicht beendet. Aufgaben erinnern ab morgen wieder.',
      undo: () => _undo(nav, () => db.resumeSmallView(stopped, today)),
    );
  } catch (_) {
    if (nav.mounted) snack(nav.context, notSaved);
  }
}

// steht auf „Heute“, wo sonst die Aufgaben stehen, solange die kleinere Ansicht läuft
class SmallDay extends StatelessWidget {
  const SmallDay({super.key, required this.db, required this.view, this.onUnfold, this.onHelp});

  final AppDb db;
  final SmallView view;
  // null, wenn die Aufgaben schon aufgeklappt sind
  final VoidCallback? onUnfold;
  final HelpOpener? onHelp;

  @override
  Widget build(BuildContext context) => CalmList(
    text: '$smallHeading bis ${weekdayOf(view.toDay)}',
    buttons: [
      TextButton.icon(
        onPressed: () => openMyPlan(Navigator.of(context), db, onHelp: onHelp),
        icon: Icon(planIcon, size: iconSize(context)),
        label: const Text(myPlan),
      ),
      if (onUnfold case final unfold?)
        TextButton.icon(
          onPressed: unfold,
          icon: Icon(Icons.unfold_more_rounded, size: iconSize(context)),
          label: const Text('Doch etwas machen'),
        ),
      _End(db),
    ],
  );
}

class _End extends StatefulWidget {
  const _End(this.db, {this.onDone});

  final AppDb db;
  // lief sie nicht mehr, meldet die Datenbank keine Änderung
  final VoidCallback? onDone;

  @override
  State<_End> createState() => _EndState();
}

class _EndState extends State<_End> {
  var _busy = false;

  Future<void> _tap() async {
    if (_busy) return;
    _busy = true;
    await endSmall(context, widget.db);
    _busy = false;
    widget.onDone?.call();
  }

  @override
  Widget build(BuildContext context) => TextButton.icon(
    onPressed: _tap,
    icon: Icon(Icons.stop_circle_outlined, size: iconSize(context)),
    label: const Text('Beenden', semanticsLabel: '$smallHeading beenden'),
  );
}

// der Abschnitt in „Mein Plan“
class SmallPart extends StatefulWidget {
  const SmallPart({super.key, required this.db});

  final AppDb db;

  @override
  State<SmallPart> createState() => _SmallPartState();
}

class _SmallPartState extends State<SmallPart> {
  SmallView? _view;
  var _loaded = false;
  var _busy = false;
  late final StreamSubscription<void> _changes;
  // über Nacht kann sie zu Ende gegangen sein
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _changes = widget.db.changes.listen((_) => _load());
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
    try {
      final view = await widget.db.smallView(await widget.db.today());
      if (!mounted) return;
      setState(() {
        _view = view;
        _loaded = true;
      });
    } catch (e) {
      // der Plan darüber bleibt lesbar, nur dieser Abschnitt fehlt
      logCause('Kleinere Ansicht nicht geladen', e);
    }
  }

  Future<void> _start(int days) async {
    if (_busy) return;
    _busy = true;
    await startSmall(context, widget.db, days);
    _busy = false;
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) return const SizedBox.shrink();
    final type = Theme.of(context).textTheme;
    final view = _view;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Heading(smallHeading, padding: EdgeInsets.only(top: 28, bottom: 8)),
        if (view == null) ...[
          Text(
            '„Heute“ räumt die Aufgaben weg. Medikamente, „Rezept holen“ und Hilfe bleiben. '
            'Erinnerungen an Aufgaben kommen so lange nicht, an Medikamente und Termine schon. '
            'Kein Tag zählt gegen dich, und die Ansicht endet von selbst.',
            style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final days in [3, 7])
                MarkedChip(
                  Icons.unfold_less_rounded,
                  '$days Tage',
                  spoken: '$smallHeading für $days Tage',
                  onPressed: () => _start(days),
                ),
            ],
          ),
        ] else ...[
          Text('Bis ${weekdayOf(view.toDay)}', style: type.bodyLarge),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: _End(widget.db, onDone: _load),
          ),
        ],
      ],
    );
  }
}
