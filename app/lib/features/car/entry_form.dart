import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/car.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/same_payment.dart';
import '../../src/rust/api/car.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/same_question.dart';
import '../money/sheets.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show daysBefore;
import 'car.dart';

Future<Done?> showCarSheet(BuildContext context, Widget sheet) => showModalBottomSheet<Done>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);

// was „Getankt“ und „Etwas anderes“ gemeinsam haben: Betrag, Tag, Kilometer und die Rückfragen dazu
mixin EntryForm<T extends StatefulWidget> on State<T>, Saving<T> {
  AppDb get db;
  CarPage get page;
  DateTime get now;
  CarLogRow? get before;

  late final amount = TextEditingController(
    text: switch (before?.cents) {
      null => '',
      final cents => amountOf(cents),
    },
  );
  late final km = TextEditingController(
    text: switch (before?.km) {
      null => '',
      final km => thousands(km),
    },
  );
  late var day = before?.day ?? page.day;
  SameSpend? _found;
  (int, String)? _looked;
  int? _same;
  int? _rightKm;

  DateTime get at {
    if (day == page.day) return now;
    final d = DateTime.parse(day);
    return DateTime(d.year, d.month, d.day, 12);
  }

  int? get cents => parseCents(amount.text);

  SameSpend? get same => _same == 0 ? _found : null;

  List<CarLogRow> get _others => [
    for (final l in page.log)
      if (l.id != before?.id && l.km != null) l,
  ];

  // der Eintrag, dessen Stand nicht zu diesem passt
  CarLogRow? get _clash {
    final mine = parseKm(km.text);
    if (mine == null) return null;
    final others = _others;
    final at = triedRule(
      () => carKmConflict(
        readings: kmsOf(others),
        reading: CarKm(day: day, km: mine),
      ),
    );
    return at == null ? null : others[at];
  }

  // was gespeichert wird, wenn die Rückfrage beantwortet ist
  int? get savedKm => _clash != null && _rightKm == 0 ? null : parseKm(km.text);

  Set<String> get wrongKm => {if (_rightKm == 1) ?_clash?.id};

  @override
  void initState() {
    super.initState();
    amount.addListener(() {
      setState(() {});
      _look();
    });
    km.addListener(() => setState(() => _rightKm = null));
  }

  @override
  void dispose() {
    amount.dispose();
    km.dispose();
    super.dispose();
  }

  // bei einem Eintrag mit Betrag ist längst klar, welche Zahlung dazugehört
  Future<void> _look() async {
    if (before?.cents != null) return;
    final asked = (cents ?? 0, day);
    if (asked == _looked) return;
    _looked = asked;
    if (_found != null) {
      setState(() {
        _found = null;
        _same = null;
      });
    }
    if (asked.$1 == 0) return;
    try {
      final found = await db.sameInMoney(asked.$1, asked.$2);
      if (mounted && _looked == asked) setState(() => _found = found);
    } catch (e) {
      logCause('Dieselbe Zahlung nicht gesucht', e);
    }
  }

  void _setDay(String picked) {
    setState(() {
      day = picked;
      _rightKm = null;
    });
    _look();
  }

  Future<void> _otherDay() async {
    final d = DateTime.parse(day);
    final picked = await pickDate(
      context,
      from: d,
      first: DateTime(now.year - 10),
      last: DateTime(now.year, now.month, now.day),
      help: 'Wann war das?',
    );
    if (picked != null && mounted) _setDay(calendarDay(picked));
  }

  Widget sheetTitle(String text) =>
      Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.headlineSmall));

  Widget? sameLine() => switch (_found) {
    null => null,
    final found => Question(
      sameText(found, page.day, part: cents),
      answers: sameAnswers,
      picked: _same,
      onPick: (i) => setState(() => _same = i),
    ),
  };

  List<Widget> dayPart() {
    final yesterday = daysBefore(page.day, 1);
    final stand = page.stand;
    return [
      const Heading('Wann'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (word, picked) in [('Heute', page.day), ('Gestern', yesterday)])
            PickChip(word, selected: day == picked, onSelected: (_) => _setDay(picked)),
          if (day == page.day || day == yesterday)
            PickChip('Anderer Tag', selected: false, onSelected: (_) => _otherDay())
          else
            PickChip(
              nearDay(day, page.day),
              spoken: '${nearDay(day, page.day)}, ändern',
              selected: true,
              onSelected: (_) => _otherDay(),
            ),
        ],
      ),
      if (page.prefs.moneyOn && before == null && stand != null && !at.isAfter(stand.at)) ...[
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text('Steckt schon in deinem Kontostand.', style: Theme.of(context).textTheme.bodyLarge),
        ),
      ],
    ];
  }

  List<Widget> kmPart(String heading, {Widget? doubt}) {
    final last = _others.firstOrNull?.km;
    final clash = _clash;
    final mine = parseKm(km.text);
    return [
      Heading(heading),
      KmField(label: 'Kilometerstand', text: km),
      if (last != null) ...[
        const SizedBox(height: 6),
        Text(
          'Zuletzt ${kmText(last)}',
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
      if (clash != null && mine != null)
        Question(
          'Welcher Stand stimmt?',
          answers: [
            '${kmText(clash.km!)} vom ${nearDay(clash.day, page.day)}',
            '${kmText(mine)} ${day == page.day ? 'von heute' : 'vom ${nearDay(day, page.day)}'}',
          ],
          picked: _rightKm,
          onPick: (i) => setState(() => _rightKm = i),
        )
      else
        ?doubt,
    ];
  }

  Widget? deleteButton() => before == null
      ? null
      : Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: TextButton.icon(
              onPressed: busy
                  ? null
                  : () => save('Auto-Eintrag', () async {
                      final undo = await db.deleteCarEntry(before!);
                      return (text: 'Gelöscht: ${entryTitle(before!)}', undo: undo);
                    }),
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: const Text('Eintrag löschen'),
            ),
          ),
        );
}

class KmField extends StatelessWidget {
  const KmField({super.key, required this.label, required this.text});

  final String label;
  final TextEditingController text;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label in Kilometern',
    child: TextField(
      controller: text,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp('[0-9.]')), LengthLimitingTextInputFormatter(9)],
      style: Theme.of(context).textTheme.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      // sonst steht die Einheit erst nach dem Antippen da
      decoration: const InputDecoration(suffixText: 'km', floatingLabelBehavior: FloatingLabelBehavior.always),
    ),
  );
}
