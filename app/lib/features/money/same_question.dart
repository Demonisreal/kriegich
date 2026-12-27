import 'package:material_ui/material_ui.dart';

import '../../data/same_payment.dart';
import '../shell/suggestions.dart';
import 'amounts.dart';
import 'money.dart' show lowerFirst;

const sameAnswers = ['Ja, dieselbe', 'Nein, eine andere'];

// part ist der getippte Betrag, wenn er nur ein Teil des Bons sein kann
String sameText(SameSpend found, String today, {int? part}) =>
    'In „Geld“ stehen schon ${euros(found.cents)} vom ${nearDay(found.day, today)}'
    '${found.what.isEmpty ? '' : ', „${found.what}“'}'
    '${part == null || part == found.cents ? '' : ', darin ${euros(part)}'}. Ist das dieselbe Zahlung?';

String _sums(Iterable<PaidThere> paid, String today) {
  final days = <String, List<String>>{};
  for (final PaidThere(:spend, :outing) in paid) {
    (days[spend.day] ??= []).add('${euros(spend.cents)}${outing == null ? '' : ' für „$outing“'}');
  }
  return [
    for (final MapEntry(key: day, value: sums) in days.entries) '${sums.join(' und ')} vom ${nearDay(day, today)}',
  ].join(' und ');
}

String thereText(List<PaidThere> there, String today) {
  final places = [
    for (final (place, paid) in [
      ('Beim Auto', there.where((p) => p.car)),
      ('Bei deinen Wünschen', there.where((p) => !p.car && p.outing == null)),
      ('Beim Ausflug', there.where((p) => !p.car && p.outing != null)),
    ])
      if (paid.isNotEmpty) (place, _sums(paid, today)),
  ];
  final (first, sums) = places.first;
  final more = [for (final (place, sums) in places.skip(1)) ', ${lowerFirst(place)} $sums'].join();
  return '$first stehen schon $sums$more. Ist das ${there.length > 1 ? 'zusammen ' : ''}dieselbe Zahlung?';
}

// Rückfrage mitten im Formular; nur der Ausflug verlangt eine Antwort
class Question extends StatelessWidget {
  const Question(this.text, {super.key, required this.answers, required this.picked, required this.onPick});

  final String text;
  final List<String> answers;
  final int? picked;
  final ValueChanged<int?> onPick;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (i, word) in answers.indexed)
              PickChip(word, selected: picked == i, onSelected: (on) => onPick(on ? i : null)),
          ],
        ),
      ],
    ),
  );
}
