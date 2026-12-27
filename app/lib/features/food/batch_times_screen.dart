import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/cook.dart';
import '../../data/db.dart';
import '../../src/rust/api/batch.dart';
import '../../src/rust/api/food.dart' show CookStep;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/sheets.dart' show SheetFoot;
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart';
import 'batch.dart';
import 'own_number.dart';

const tooLong =
    'Das dauert länger als zehn Stunden. Mach das am besten am Tag vorher und trag hier nur ein, '
    'was am Kochtag noch zu tun ist.';

// true, wenn alle Zeiten bestätigt und gespeichert sind
Future<bool> askTimes(BuildContext context, AppDb db, List<CookDish> dishes) async =>
    await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => BatchTimesScreen(db: db, dishes: dishes),
      ),
    ) ??
    false;

class BatchTimesScreen extends StatefulWidget {
  const BatchTimesScreen({super.key, required this.db, required this.dishes});

  final AppDb db;
  final List<CookDish> dishes;

  @override
  State<BatchTimesScreen> createState() => _BatchTimesScreenState();
}

typedef _Spot = ({int dish, int step});

class _BatchTimesScreenState extends State<BatchTimesScreen> {
  late final _times = [
    for (final dish in widget.dishes) [...dish.times],
  ];
  // die Reihenfolge bleibt beim Ausfüllen stehen, sonst sprängen die Zeilen unter dem Finger weg
  late final List<_Spot> _open = [
    for (final (d, dish) in widget.dishes.indexed)
      for (final (s, time) in dish.times.indexed)
        if (time.missing) (dish: d, step: s),
  ];
  final _changed = <_Spot>{};
  bool _tried = false;
  bool _busy = false;
  bool _failed = false;

  int get _missing => _times.expand((own) => own).where((time) => time.missing).length;

  Future<void> _change(_Spot spot) async {
    final time = await showModalBottomSheet<StepTime>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) =>
          StepTimeSheet(step: widget.dishes[spot.dish].steps[spot.step], time: _times[spot.dish][spot.step]),
    );
    if (time == null || !mounted) return;
    setState(() {
      _times[spot.dish][spot.step] = time;
      _changed.add(spot);
    });
  }

  Future<void> _save() async {
    if (_busy) return;
    if (_missing > 0) return setState(() => _tried = true);
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.db.transaction(() async {
        for (final (d, dish) in widget.dishes.indexed) {
          final hand = {
            for (final spot in _changed)
              if (spot.dish == d) spot.step,
          };
          await widget.db.saveTiming(dish.dish, timingJson(dish.steps, _times[d], hand: hand));
        }
      });
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('Zeiten nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final several = widget.dishes.length > 1;
    final missing = _missing;
    return SaveScope(
      busy: _busy,
      changed: _changed.isNotEmpty,
      child: Scaffold(
        appBar: AppBar(),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24) + sides,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
              child: Semantics(
                header: true,
                child: Text('Wie lange dauert das?', style: Theme.of(context).textTheme.headlineSmall),
              ),
            ),
            const SoftNote('So habe ich das Rezept gelesen. Tipp an, was nicht stimmt.'),
            if (_open.isNotEmpty) ...[
              const _Heading('Hier fehlt die Zeit'),
              for (final spot in _open) _row(spot, about: several),
            ],
            for (final (d, dish) in widget.dishes.indexed)
              if (_rest(d) case final rest when rest.isNotEmpty) ...[
                _Heading(several || _open.isEmpty ? dish.dish.name : 'Die anderen Schritte'),
                for (final step in rest) _row((dish: d, step: step)),
              ],
          ],
        ),
        bottomNavigationBar: SafeArea(
          left: false,
          right: false,
          minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
          child: Padding(
            padding: sides,
            child: SheetFoot(
              missing: _failed
                  ? notSaved
                  : _tried && missing > 0
                  ? (missing == 1
                        ? 'Bei einem Schritt fehlt noch die Zeit.'
                        : 'Bei $missing Schritten fehlt noch die Zeit.')
                  : null,
              word: 'Passt so',
              onPressed: _busy ? null : _save,
            ),
          ),
        ),
      ),
    );
  }

  List<int> _rest(int d) => [
    for (final (s, step) in widget.dishes[d].steps.indexed)
      if (step.number != null && !_open.contains((dish: d, step: s))) s,
  ];

  Widget _row(_Spot spot, {bool about = false}) {
    final dish = widget.dishes[spot.dish];
    return StepTimeRow(
      key: ValueKey((spot.dish, spot.step)),
      step: dish.steps[spot.step],
      time: _times[spot.dish][spot.step],
      about: about ? dish.dish.name : null,
      onTap: () => _change(spot),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: groupHeading,
    child: Semantics(header: true, child: Text(text, style: cardTitle(context))),
  );
}

class StepTimeRow extends StatelessWidget {
  const StepTimeRow({super.key, required this.step, required this.time, this.about, required this.onTap});

  final CookStep step;
  final StepTime time;
  final String? about;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        hint: 'Zeit ändern',
        child: Panel(
          due: time.missing,
          onTap: onTap,
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (about case final about?) Text(about, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                    Text('${step.number}. ${step.text}', style: type.bodyLarge),
                    const SizedBox(height: 4),
                    Text(
                      [timeText(time), if (time.guessed && !time.missing) 'geschätzt'].join(' · '),
                      style: time.missing ? type.titleMedium : type.bodyMedium!.copyWith(color: p.inkSoft),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.edit_rounded, size: iconSize(context), color: p.inkSoft),
            ],
          ),
        ),
      ),
    );
  }
}

class StepTimeSheet extends StatefulWidget {
  const StepTimeSheet({super.key, required this.step, required this.time});

  final CookStep step;
  final StepTime time;

  @override
  State<StepTimeSheet> createState() => _StepTimeSheetState();
}

class _StepTimeSheetState extends State<StepTimeSheet> {
  // bei fehlender Zeit stehen dort nur Platzhalter
  late int? _hands = widget.time.missing || widget.time.handsMin == 0 ? null : widget.time.handsMin;
  late int? _wait = widget.time.missing ? null : widget.time.waitMin;
  late CookPlace _place = widget.time.place;
  late int? _heat = widget.time.heat;
  bool _tried = false;

  bool get _hot => _place != CookPlace.oven || _heat != null;

  bool get _touched {
    final was = widget.time;
    return _place != was.place ||
        _heat != was.heat ||
        !was.missing && (_hands ?? 0, _wait) != (was.handsMin, was.waitMin);
  }

  void _take() {
    final (hands, wait) = (_hands, _wait);
    if (hands == null || wait == null || !_hot) return setState(() => _tried = true);
    final was = widget.time;
    Navigator.pop(
      context,
      StepTime(
        handsMin: hands,
        waitMin: wait,
        place: _place,
        heat: _place == CookPlace.oven ? _heat : null,
        needs: was.needs,
        aheadMin: was.aheadMin,
        rice: was.rice,
        guessed: false,
        missing: false,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    Widget question(String text) => Padding(
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Semantics(header: true, child: Text(text, style: type.titleMedium)),
    );
    return FormSheet(
      changed: _touched,
      foot: SheetFoot(
        missing: !_tried
            ? null
            : _hands == null
            ? 'Wie lange hast du dabei zu tun?'
            : _wait == null
            ? 'Und wie lange wartest du danach?'
            : _hot
            ? null
            : 'Wie heiß soll der Ofen sein?',
        word: 'Übernehmen',
        onPressed: _take,
      ),
      children: [
        Semantics(header: true, child: Text(widget.step.text, style: type.titleLarge)),
        if (widget.time.missing && widget.time.waitMin == 600)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(tooLong, style: type.bodyLarge),
          ),
        question('So lange hast du zu tun'),
        NumberPicks(
          label: 'Arbeit',
          names: {
            for (final n in const [1, 3, 5, 10, 15]) n: minutes(n),
          },
          min: 1,
          max: 60,
          unit: 'Minuten',
          value: _hands,
          onChanged: (n) => setState(() => _hands = n),
        ),
        question('So lange wartest du danach'),
        NumberPicks(
          label: 'Warten',
          names: {
            0: 'Gar nicht',
            for (final n in const [10, 15, 30, 45, 60]) n: minutes(n),
          },
          min: 0,
          max: 600,
          unit: 'Minuten',
          value: _wait,
          onChanged: (n) => setState(() => _wait = n),
        ),
        question('Wo?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (place, word) in const [
              (CookPlace.plate, 'Herd'),
              (CookPlace.oven, 'Ofen'),
              (CookPlace.none, 'Ohne beides'),
            ])
              PickChip(word, selected: _place == place, onSelected: (_) => setState(() => _place = place)),
          ],
        ),
        if (_place == CookPlace.oven) ...[
          question('Wie heiß?'),
          NumberPicks(
            label: 'Hitze',
            names: {
              for (final n in const [160, 180, 200, 220]) n: '$n\u00a0Grad',
            },
            min: 50,
            max: 280,
            unit: 'Grad',
            value: _heat,
            onChanged: (n) => setState(() => _heat = n),
          ),
        ],
      ],
    );
  }
}
