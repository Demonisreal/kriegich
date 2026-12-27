import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../shell/section_card.dart';
import 'food.dart';
import 'kcal.dart';

const macroNames = ['Eiweiß', 'Fett', 'Kohlenhydrate'];
const macrosUnknown = 'Eiweiß, Fett und Kohlenhydrate sind noch unbekannt.';

const _nothing = GramSum(min: 0, max: 0, unknown: 1);

// immer in der Reihenfolge von macroNames
List<KcalRange?> rangesOf(MacroRanges m) => [m.protein, m.fat, m.carbs];

MacroRanges rangesFrom(List<KcalRange?> three) => MacroRanges(protein: three[0], fat: three[1], carbs: three[2]);

List<double?> gramsOf(Macros m) => [m.protein, m.fat, m.carbs];

Macros gramsFrom(List<TextEditingController> fields) =>
    Macros(protein: numberIn(fields[0].text), fat: numberIn(fields[1].text), carbs: numberIn(fields[2].text));

List<(double?, double?)> storedGrams(Meal? m) => [
  (m?.proteinMin, m?.proteinMax),
  (m?.fatMin, m?.fatMax),
  (m?.carbsMin, m?.carbsMax),
];

KcalRange exactly(double grams) => KcalRange(min: grams, max: grams, atLeast: false);

// genauer weiß es keiner
double tenth(double grams) => (grams * 10).round() / 10;

MealsCompanion withMacros(MealsCompanion meal, MacroRanges m) => meal.copyWith(
  proteinMin: Value(_end(m.protein?.min)),
  proteinMax: Value(_end(m.protein?.max)),
  fatMin: Value(_end(m.fat?.min)),
  fatMax: Value(_end(m.fat?.max)),
  carbsMin: Value(_end(m.carbs?.min)),
  carbsMax: Value(_end(m.carbs?.max)),
);

double? _end(double? grams) => grams == null ? null : tenth(grams);

// wie estimate, jeder Wert für sich
MacroRanges estimateMacros(PotFact? recipe, double? share, ShareKind kind) {
  if (recipe == null || share == null) return const MacroRanges();
  return rangesFrom([
    for (final range in rangesOf(mealMacros(pot: recipe, share: share, kind: kind)))
      range == null || range.atLeast ? null : range,
  ]);
}

// unknown mit 0 heißt: von keiner Mahlzeit bekannt, oder nur von solchen ohne ein Gramm davon
String gramText(GramSum g) => switch (g) {
  GramSum(:final min, :final unknown) when unknown > 0 =>
    min == 0 ? 'unbekannt' : 'mindestens ${thousands(min)}\u00a0g',
  GramSum(:final min) => 'etwa ${thousands(min)}\u00a0g',
};

List<GramSum> _sums(MacroSums m) => [m.protein, m.fat, m.carbs];

bool anyMacro(MacroSums m) => _sums(m).any((g) => g.unknown == 0 || g.min > 0);

String macroLine(MacroSums m) => [for (final (i, g) in _sums(m).indexed) '${macroNames[i]} ${gramText(g)}'].join(' · ');

// null, solange von keinem der drei etwas bekannt ist
String? rangeLine(MacroRanges m) {
  final sums = dayMacros(meals: [m]);
  return anyMacro(sums) ? macroLine(sums) : null;
}

List<String> gramsEach(List<KcalRange?> three) => [
  for (final (i, g) in _sums(dayMacros(meals: [rangesFrom(three)])).indexed)
    if (three[i] != null) '${gramText(g)} ${macroNames[i]}',
];

String? portionLine(PotFact pot) {
  final line = rangeLine(mealMacros(pot: pot, share: 1, kind: ShareKind.portion));
  return line == null ? null : 'Je Portion: $line';
}

MacroSums? averageOf(Iterable<MacroSums> days) {
  final MacroAverages(:protein, :fat, :carbs) = macroAverage(days: days.toList());
  if (protein == null && fat == null && carbs == null) return null;
  GramSum sum(DayAverage? mean) => mean == null ? _nothing : GramSum(min: mean.min, max: mean.max, unknown: 0);
  return MacroSums(protein: sum(protein), fat: sum(fat), carbs: sum(carbs));
}

class MacroLines extends StatelessWidget {
  const MacroLines(this.macros, {super.key});

  final MacroSums macros;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme.bodyLarge!;
    final soft = type.copyWith(color: p.inkSoft);
    final strong = type.copyWith(fontWeight: FontWeight.w600);
    final rows = [for (final (i, g) in _sums(macros).indexed) (macroNames[i], gramText(g))];
    return Semantics(
      container: true,
      label: [for (final (name, grams) in rows) '$name $grams.'].join(' '),
      excludeSemantics: true,
      child: roomForSymbol(context)
          ? Table(
              columnWidths: const {0: IntrinsicColumnWidth(), 1: FlexColumnWidth()},
              children: [
                for (final (name, grams) in rows)
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(right: 16),
                        child: Text(name, style: soft),
                      ),
                      Text(grams, style: strong),
                    ],
                  ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (name, grams) in rows) ...[Text(name, style: soft), Text(grams, style: strong)],
              ],
            ),
    );
  }
}

class MacroFields extends StatelessWidget {
  const MacroFields({super.key, required this.fields, required this.of, required this.onChanged});

  final List<TextEditingController> fields;
  // worauf sich die Gramm beziehen, für TalkBack
  final String of;
  // welches der drei
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, room) {
      const gap = 8.0;
      // „Kohlenhydrate“ soll über seinem Feld in eine Zeile passen
      final three = (room.maxWidth - 2 * gap) / 3;
      return Wrap(
        spacing: gap,
        runSpacing: 12,
        children: [
          for (final (i, field) in fields.indexed)
            SizedBox(
              width: three >= withText(context, 92) ? three : room.maxWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ExcludeSemantics(
                    child: Text(
                      macroNames[i],
                      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Semantics(
                    label: '${macroNames[i]} in Gramm $of',
                    child: TextField(
                      controller: field,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: i == 2 ? TextInputAction.done : TextInputAction.next,
                      decoration: const InputDecoration(hintText: 'g'),
                      onChanged: (_) => onChanged(i),
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

String macrosHeading([FoodUnit unit = FoodUnit.g]) =>
    'Eiweiß, Fett und Kohlenhydrate je ${amountText(100, unit)}, freiwillig';
const tooManyGrams = 'Zusammen sind das mehr als 100 g. Stehen die Zahlen vielleicht für die ganze Packung?';

// gerundete Angaben kommen auf der Packung auch mal auf 101
bool tooManyIn(List<TextEditingController> fields) =>
    gramsOf(gramsFrom(fields)).fold(0.0, (sum, g) => sum + (g ?? 0)) > 101;

bool readable(List<TextEditingController> fields, {required num most}) => fields.every((field) {
  if (field.text.trim().isEmpty) return true;
  final grams = numberIn(field.text);
  return grams != null && grams <= most;
});

String shownGrams(double? grams) => grams == null ? '' : plainNumber(grams);
