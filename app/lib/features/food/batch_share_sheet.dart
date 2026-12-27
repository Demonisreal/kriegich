import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../src/rust/api/batch.dart';
import '../../src/rust/api/food.dart' show ShareKind, mealKcal;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/money.dart' show Done;
import '../tasks/count_stepper.dart';
import '../today/today.dart' show daysBefore, weekdayOf;
import 'batch.dart';
import 'food.dart';
import 'kcal.dart' show kcalText, recipeFact;

const _mostPortions = 20;

String coolText({required bool rice}) => [
  rice
      ? 'Den Reis flach in Dosen füllen und gleich in den Kühlschrank stellen, nicht erst nach einer Stunde.'
      : 'In flache Dosen füllen, dann wird es schneller kalt. '
            'Nach etwa einer Stunde in den Kühlschrank, unten hinten.',
  'Einfrieren, wenn es kalt ist. Name und Datum auf die Dose.',
].join(' ');

typedef SharePart = ({CookPick pick, CookDish dish});

String stepText(BatchStep step, List<SharePart> parts) => switch (step.act) {
  BatchAct.fill => '${parts[step.dish!].dish.dish.name} abfüllen',
  _ => parts[step.dish!].dish.steps[step.step!].text,
};

// null, wenn nichts eingetragen wurde
Future<Done?> shareOut(BuildContext context, AppDb db, CookDayRow row, List<SharePart> parts, {bool early = false}) =>
    showModalBottomSheet<Done>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => BatchShareSheet(db: db, row: row, parts: parts, early: early),
    );

class BatchShareSheet extends StatefulWidget {
  const BatchShareSheet({super.key, required this.db, required this.row, required this.parts, this.early = false});

  final AppDb db;
  final CookDayRow row;
  final List<SharePart> parts;
  // vor dem Ende aufgehört, dann darf auch gar nichts übrig sein
  final bool early;

  @override
  State<BatchShareSheet> createState() => _BatchShareSheetState();
}

class _BatchShareSheetState extends State<BatchShareSheet> {
  late final _counts = [for (final part in widget.parts) part.pick.portions];
  // null, solange die gerechnete Zahl gilt
  late final List<int?> _frozen = [for (final _ in widget.parts) null];
  Map<String, String> _kcal = const {};
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (!kcalShown(await widget.db.prefs())) return;
      final each = <String, String>{};
      for (final (:pick, :dish) in widget.parts) {
        final fact = await recipeFact(widget.db, dish.dish);
        final kcal = kcalText(mealKcal(pot: fact, share: 1, kind: ShareKind.portion).range);
        if (kcal != null) each[pick.dish] = kcal;
      }
      if (mounted) setState(() => _kcal = each);
    } catch (e) {
      logCause('Kalorien je Portion nicht geladen', e);
    }
  }

  BatchShare get _share => shareOf(
    [
      for (final (i, (:pick, :dish)) in widget.parts.indexed)
        pick.copyWith(portions: _counts[i], kinds: pick.kinds ?? dish.kinds),
    ],
    days: widget.row.days,
    perDay: widget.row.perDay,
  );

  int _freezes(int i, BatchShare share) => (_frozen[i] ?? share.splits[i].freeze).clamp(0, _counts[i]);

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final share = _share;
    try {
      final undo = await widget.db.shareCook(widget.row, [
        for (final (i, (:pick, dish: _)) in widget.parts.indexed)
          (pick: pick.copyWith(portions: _counts[i]), freeze: _freezes(i, share)),
      ]);
      final names = and([
        for (final (i, (pick: _, :dish)) in widget.parts.indexed)
          if (_counts[i] > 0) dish.dish.name,
      ]);
      if (!mounted) return;
      closeRoute(
        context,
        undo == null ? null : (text: names.isEmpty ? 'Für heute ist Schluss.' : 'Eingetragen: $names', undo: undo),
      );
    } catch (e) {
      logCause('Portionen nicht eingetragen', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  // „1 für heute, 1 in den Kühlschrank, für Sonntag, 2 einfrieren“
  String _split(int i, BatchShare share) {
    final freeze = _freezes(i, share);
    final left = _counts[i] - freeze;
    final today = share.splits[i].today.clamp(0, left);
    final days = {
      for (final serving in share.servings)
        if (serving.dish == i && serving.day > 0 && !serving.frozen)
          weekdayOf(daysBefore(widget.row.day, -serving.day)),
    };
    final fridge = left - today;
    return [
      if (today > 0) '$today für heute',
      if (fridge > 0) '$fridge in den Kühlschrank${_frozen[i] == null && days.isNotEmpty ? ' für ${and(days)}' : ''}',
      if (freeze > 0) '$freeze einfrieren',
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final share = _share;
    final none = _counts.every((n) => n == 0);
    final rice = widget.parts.any((part) => part.dish.batch.rice);
    return FormSheet(
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: none && !widget.early ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(none ? Icons.check_rounded : Icons.inventory_2_rounded, size: iconSize(context)),
        label: Text(none ? 'Nichts übrig' : 'So ist es verteilt'),
      ),
      children: [
        Semantics(header: true, child: Text('Abfüllen', style: type.headlineSmall)),
        const SizedBox(height: 4),
        if (widget.early)
          Text(
            'Was ist fertig geworden? Was nicht, bleibt auf null.',
            style: type.bodyLarge!.copyWith(color: p.inkSoft),
          )
        else
          Text(
            coolText(rice: rice),
            style: type.bodyLarge!.copyWith(color: p.inkSoft),
          ),
        for (final (i, (:pick, :dish)) in widget.parts.indexed) ...[
          const SizedBox(height: 24),
          Semantics(
            header: true,
            child: Text('${dish.dish.name}: ${portions(_counts[i].toDouble())}', style: type.titleLarge),
          ),
          const SizedBox(height: 4),
          if (_counts[i] > 0) Text(_split(i, share), style: type.bodyLarge),
          if (_kcal[pick.dish] case final kcal?)
            Text('$kcal je Portion', style: type.bodyMedium!.copyWith(color: p.inkSoft)),
          const SizedBox(height: 12),
          CountStepper(
            label: 'Portionen ${dish.dish.name}',
            count: _counts[i],
            min: 0,
            max: _mostPortions > pick.portions ? _mostPortions : pick.portions,
            text: (n) => portions(n.toDouble()),
            lessTip: 'Eine Portion weniger',
            moreTip: 'Eine Portion mehr',
            onChanged: (n) => setState(() => _counts[i] = n),
          ),
          const SizedBox(height: 8),
          if (keepFor(kinds: pick.kinds ?? dish.kinds).freezerWeeks == null)
            Text('Das lässt sich nicht gut einfrieren.', style: type.bodyMedium!.copyWith(color: p.inkSoft))
          else if (_counts[i] > 0)
            CountStepper(
              key: ValueKey('frost-$i-${_counts[i]}'),
              label: '${dish.dish.name} einfrieren',
              count: _freezes(i, share),
              min: 0,
              max: _counts[i],
              text: (n) => n == 0 ? 'nichts einfrieren' : '$n einfrieren',
              lessTip: 'Eine weniger einfrieren',
              moreTip: 'Eine mehr einfrieren',
              onChanged: (n) => setState(() => _frozen[i] = n),
            ),
        ],
      ],
    );
  }
}
