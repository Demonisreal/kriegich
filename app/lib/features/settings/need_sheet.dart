import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../food/kcal.dart';
import '../food/worth_sheet.dart' show Filled;
import '../history/day_fields.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart' show kiloText;
import '../shell/suggestions.dart';

// das untere Ende der PAL-Spannen der DGE, nur 1,5 ist das obere der ersten
const _moves = [
  (1.4, 'Fast nur sitzen'),
  (1.5, 'Viel sitzen, ab und zu gehen'),
  (1.6, 'Sitzen und gehen im Wechsel'),
  (1.8, 'Viel gehen und stehen'),
  (2.0, 'Körperlich schwere Arbeit'),
];

const _aims = [
  (Aim.keep, 'Gewicht halten', 'Halten'),
  (Aim.lose, 'Abnehmen', 'Abnehmen'),
  (Aim.gain, 'Zunehmen', 'Zunehmen'),
];

// ohne Gewicht erst das; null, wenn sich nichts geändert hat
Future<Filled?> askNeed(BuildContext context, AppDb db) async {
  try {
    final body = await db.needInput();
    if (!context.mounted) return null;
    UndoPart? weighed;
    if (body.weightKg == null) {
      weighed = await _weigh(context, db);
      if (weighed == null || !context.mounted) return null;
    }
    final (now, prefs) = (await db.needInput(), await db.prefs());
    if (!context.mounted) return null;
    final taken = await showModalBottomSheet<({int goal, UndoPart part})>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => NeedSheet(
        db: db,
        body: now,
        prefs: prefs,
        // das neueste zuerst, dazwischen kann ein neuer Tag angefangen haben
        onWeighed: (next) {
          final before = weighed;
          weighed = (
            now: next.now,
            back: () async {
              await next.back();
              await before?.back();
            },
          );
        },
      ),
    );
    if (taken == null && weighed == null) return null;
    return (
      text: taken == null ? 'Gewicht gespeichert' : 'Ziel: ${thousands(taken.goal)} kcal',
      undo: db.undoAll([?taken?.part, ?weighed]),
    );
  } catch (e) {
    logCause('Bedarf nicht geschätzt', e);
    if (context.mounted) snack(context, notSaved);
    return null;
  }
}

// gilt für heute
Future<UndoPart?> _weigh(BuildContext context, AppDb db) async {
  final grams = (await askWeight(context, null))?.grams;
  return grams == null ? null : db.weigh(await db.today(), grams);
}

class NeedSheet extends StatefulWidget {
  const NeedSheet({super.key, required this.db, required this.body, required this.prefs, required this.onWeighed});

  final AppDb db;
  final NeedInput body;
  final Setting prefs;
  final ValueChanged<UndoPart> onWeighed;

  @override
  State<NeedSheet> createState() => _NeedSheetState();
}

class _NeedSheetState extends State<NeedSheet> {
  late double? _kilos = widget.body.weightKg;
  late final _height = TextEditingController(text: widget.prefs.heightCm?.toString());
  late final _birth = TextEditingController(text: widget.prefs.birthYear?.toString());
  late var _formula = widget.prefs.formula;
  late var _activity = widget.prefs.activity;
  // steht nirgends gespeichert, nur das Ziel verrät es
  late final _firstAim = aimOf(goal: widget.prefs.kcalGoal, body: widget.body);
  late var _picked = _firstAim;
  bool _busy = false;
  bool _failed = false;

  AppDb get db => widget.db;

  @override
  void dispose() {
    _height.dispose();
    _birth.dispose();
    super.dispose();
  }

  static int? _between(String text, int least, int most) {
    final n = int.tryParse(text.trim());
    return n == null || n < least || n > most ? null : n;
  }

  int? get _cm => _between(_height.text, 100, 250);

  int? get _year => _between(_birth.text, 1900, DateTime.now().year);

  NeedInput get _body => NeedInput(
    weightKg: _kilos,
    heightCm: _cm,
    age: _year == null ? null : DateTime.now().year - _year!,
    formula: _formula,
    activity: _activity,
  );

  // mit einem neuen Gewicht kann Abnehmen wegfallen
  Aim get _aim => _picked == Aim.lose && !mayLose(body: _body) ? Aim.keep : _picked;

  Future<void> _newWeight() async {
    try {
      final weighed = await _weigh(context, db);
      if (weighed == null) return;
      widget.onWeighed(weighed);
      final kilos = (await db.needInput()).weightKg;
      if (mounted) setState(() => _kilos = kilos);
    } catch (e) {
      logCause('Gewicht nicht gespeichert', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _take(int goal) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final part = await db.takeNeed(
        goal: goal,
        heightCm: _cm,
        birthYear: _year,
        formula: _formula,
        activity: _activity,
      );
      if (mounted) closeRoute(context, (goal: goal, part: part));
    } catch (e) {
      logCause('Bedarf nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final was = widget.prefs;
    final daily = need(body: _body).daily;
    final goal = aimGoal(body: _body, aim: _aim);
    final soft = type.bodySmall!.copyWith(color: p.inkSoft);
    final missing = [
      if (_cm == null) 'Größe',
      if (_year == null) 'Geburtsjahr',
      if (_formula == null) 'Formel',
      if (_activity == null) 'Bewegung',
    ];
    return FormSheet(
      changed:
          _height.text != (was.heightCm?.toString() ?? '') ||
          _birth.text != (was.birthYear?.toString() ?? '') ||
          _formula != was.formula ||
          _activity != was.activity ||
          _picked != _firstAim,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: goal == null || _busy ? null : () => _take(goal.kcal),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Als Ziel nehmen'),
      ),
      children: [
        Semantics(header: true, child: Text('Bedarf schätzen', style: type.headlineSmall)),
        const SizedBox(height: 4),
        // oben, bei großer Schrift läge es sonst unter dem Rand
        Semantics(
          liveRegion: true,
          child: goal == null || daily == null
              ? Text('Dafür fehlt noch: ${missing.join(', ')}.', style: type.bodyLarge!.copyWith(color: p.inkSoft))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Dein Körper braucht geschätzt etwa ${thousands(daily)}\u00a0kcal am Tag.',
                      style: type.bodyLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Ziel zum ${_aims.firstWhere((a) => a.$1 == _aim).$3}: etwa ${thousands(goal.kcal)}\u00a0kcal',
                      style: type.titleMedium,
                    ),
                    if (goal.floored)
                      Text('Tiefer geht das Ziel nicht. Weniger rechnet Kriegich nicht.', style: type.bodyLarge),
                  ],
                ),
        ),
        const SizedBox(height: 8),
        Text(
          'Das ist eine Schätzung, dein echter Bedarf kann abweichen. '
          'Genauer zeigt es dein Gewicht über ein paar Wochen.',
          style: soft,
        ),
        const Heading('Was möchtest du?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (aim, word, _) in _aims)
              if (aim != Aim.lose || mayLose(body: _body))
                PickChip(word, selected: _aim == aim, onSelected: (_) => setState(() => _picked = aim)),
          ],
        ),
        if (!mayLose(body: _body)) ...[
          const SizedBox(height: 8),
          Text('Abnehmen gibt es hier bei deinem Gewicht und deiner Größe nicht.', style: soft),
        ],
        const Heading('Gewicht'),
        Wrap(
          spacing: 16,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (_kilos case final kilos?) Text(kiloText((kilos * 1000).round()), style: type.bodyLarge),
            OutlinedButton.icon(
              onPressed: _busy ? null : _newWeight,
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: const Text('Neues Gewicht'),
            ),
          ],
        ),
        const Heading('Größe in Zentimetern'),
        _number('Größe in Zentimetern', _height, 'z. B. 175'),
        const Heading('Geburtsjahr'),
        _number('Geburtsjahr', _birth, 'z. B. 1990'),
        const Heading('Formel'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (formula, word) in const [(Formula.m, 'Männlich'), (Formula.f, 'Weiblich')])
              ChoiceChip(
                label: Text(word),
                selected: _formula == formula,
                onSelected: (_) => setState(() => _formula = formula),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text('Die Formel kennt nur diese zwei. Nimm die, die eher zu deinem Körper passt.', style: soft),
        const Heading('Wie viel bewegst du dich?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (activity, word) in _moves)
              PickChip(word, selected: _activity == activity, onSelected: (_) => setState(() => _activity = activity)),
          ],
        ),
      ],
    );
  }

  Widget _number(String label, TextEditingController field, String hint) => Semantics(
    label: label,
    child: TextField(
      controller: field,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      decoration: InputDecoration(hintText: hint),
      onChanged: (_) => setState(() {}),
    ),
  );
}
