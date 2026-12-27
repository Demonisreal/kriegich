import 'dart:convert';

import '../src/rust/api/motivation.dart' show MedFacts, piecesAt, piecesFor, samePieces;

// Stück je Einnahmezeit, in der Reihenfolge der Zeiten
typedef MedPlan = List<(int, double)>;

MedPlan evenPlan(List<int> slots, double pieces) => [for (final s in slots) (s, pieces)];

MedPlan planOf(List<int> slots, List<double> pieces) => [for (final (i, s) in slots.indexed) (s, pieces[i])];

MedPlan planOn(MedFacts med, String day, List<int> slots) => [
  for (final s in slots) (s, piecesAt(med: med, day: day, slotMin: s)),
];

// null bei einer Liste aus einer Sicherung, die nicht zu den Zeiten passt, wie in Rust
MedPlan? ownPlan(List<int> slots, String? json) {
  if (json == null) return null;
  final pieces = readPieces(json);
  return pieces.length == slots.length && pieces.every((n) => n > 0) ? planOf(slots, pieces) : null;
}

List<double> readPieces(String json) => [for (final n in jsonDecode(json) as List) (n as num).toDouble()];

MedPlan readPlan(String json) => [
  for (final pair in (jsonDecode(json) as List).cast<List<dynamic>>()) (pair[0] as int, (pair[1] as num).toDouble()),
];

String writePlan(MedPlan plan) => jsonEncode([
  for (final (slot, n) in plan) [slot, n],
]);

// die Zahl, wenn alle Zeiten dieselbe haben
double? evenPieces(MedPlan plan) => plan.isNotEmpty && plan.every((e) => e.$2 == plan.first.$2) ? plan.first.$2 : null;

// bei Bedarf und auf neuen Zeiten gilt nur eine Zahl; perIntake kann von einem älteren Plan stammen
double onePieces(MedPlan plan, double perIntake) =>
    plan.isEmpty || plan.any((e) => e.$2 == perIntake) ? perIntake : plan.first.$2;

bool isSplit(MedPlan plan) => plan.isNotEmpty && evenPieces(plan) == null;

bool sameNumbers(MedPlan a, MedPlan b, int dayStartMin) => switch ((evenPieces(a), evenPieces(b))) {
  (final a?, final b?) => a == b,
  _ => samePieces(old: a, new_: b, dayStartMin: dayStartMin),
};

// ohne Zeiten, also bei Bedarf, zählt nur die eine Zahl
bool sameDose(MedPlan old, double oldEach, MedPlan plan, double each, int dayStartMin) =>
    sameNumbers(old.isEmpty ? [(0, oldEach)] : old, plan.isEmpty ? [(0, each)] : plan, dayStartMin);

// each ist die Zahl, die ohne eigene gilt
String? writePieces(MedPlan plan, double each) =>
    plan.every((e) => e.$2 == each) ? null : jsonEncode([for (final (_, n) in plan) n]);

// die Zahlen aus plan für die Zeiten von was: dieselbe Zeit, sonst der Reihe nach, sonst bleibt die bisherige
MedPlan carried(MedPlan plan, MedPlan was, int dayStartMin) {
  final slots = [for (final (s, _) in was) s];
  final nth = plan.length == was.length ? piecesFor(slots: slots, plan: plan, dayStartMin: dayStartMin) : null;
  final own = {for (final (s, n) in plan) s: n};
  return [for (final (i, (s, n)) in was.indexed) (s, own[s] ?? nth?[i] ?? n)];
}
