import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/energy.dart';
import '../../data/money.dart' show calendarDay;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show monthNames;
import 'energy.dart';
import 'form_parts.dart';

// Beginn und letzter Tag der laufenden Abrechnung
class PeriodSheet extends StatefulWidget {
  const PeriodSheet({super.key, required this.db, required this.deal, required this.now});

  final AppDb db;
  final EnergyDeal deal;
  final DateTime now;

  @override
  State<PeriodSheet> createState() => _PeriodSheetState();
}

class _PeriodSheetState extends State<PeriodSheet> with Saving {
  late var _start = widget.deal.startDay;
  late var _end = widget.deal.endDay;
  var _tried = false;

  String? get _missing => switch ((_start, _end)) {
    (null, _) => 'Such noch den ersten Tag aus.',
    (final start?, final end?) when end.compareTo(start) <= 0 => 'Der letzte Tag muss nach dem ersten liegen.',
    _ => null,
  };

  Future<void> _pick(String? day, String help, ValueChanged<String> onPicked) async {
    final picked = await pickMoneyDay(context, day ?? _start ?? calendarDay(widget.now), help);
    if (picked != null && mounted) setState(() => onPicked(picked));
  }

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    save('Abrechnung', () async {
      final undo = await widget.db.changeDeal(
        widget.deal,
        EnergyDealsCompanion(startDay: Value(_start), endDay: Value(_end)),
      );
      return (text: 'Abrechnung gespeichert.', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _start != widget.deal.startDay || _end != widget.deal.endDay,
    busy: busy,
    failed: failed,
    foot: SheetFoot(missing: _tried ? _missing : null, word: 'Speichern', onPressed: busy ? null : _save),
    children: [
      const SheetTitle(
        'Seit wann läuft die Abrechnung?',
        under: 'Der Tag nach „Abgerechnet bis“ auf der letzten Rechnung.',
      ),
      const Heading('Erster Tag', padding: EdgeInsets.only(bottom: 8)),
      DayField(label: 'Erster Tag', day: _start, onTap: () => _pick(_start, 'Erster Tag', (day) => _start = day)),
      const Heading('Wie lange läuft sie?'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          PickChip('Ein Jahr', selected: _end == null, onSelected: (_) => setState(() => _end = null)),
          PickChip(
            _end == null ? 'Bis zu einem Tag' : 'Bis ${fullDay(_end!)}',
            mark: Icons.event_rounded,
            selected: _end != null,
            onSelected: (_) => _pick(_end, 'Letzter Tag', (day) => _end = day),
          ),
        ],
      ),
    ],
  );
}

class FreeMonthSheet extends StatefulWidget {
  const FreeMonthSheet({super.key, required this.db, required this.deal});

  final AppDb db;
  final EnergyDeal deal;

  @override
  State<FreeMonthSheet> createState() => _FreeMonthSheetState();
}

class _FreeMonthSheetState extends State<FreeMonthSheet> with Saving {
  late var _month = widget.deal.freeMonth;

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _month != widget.deal.freeMonth,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      word: 'Speichern',
      onPressed: busy
          ? null
          : () => save('Abschlag', () async {
              final undo = await widget.db.changeDeal(widget.deal, EnergyDealsCompanion(freeMonth: Value(_month)));
              return (text: 'Abschläge gespeichert.', undo: undo);
            }),
    ),
    children: [
      const SheetTitle(
        'In welchem Monat wird nichts abgebucht?',
        under: 'Manche buchen nur elfmal im Jahr. Dein Vertrag oder die Rechnung nennt die Abschläge.',
      ),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          PickChip(
            'In jedem wird abgebucht',
            selected: _month == null,
            onSelected: (_) => setState(() => _month = null),
          ),
          for (final (i, name) in monthNames.indexed)
            PickChip(name, selected: _month == i + 1, onSelected: (_) => setState(() => _month = i + 1)),
        ],
      ),
    ],
  );
}

final _energyWords = RegExp('strom|gas|wasser|wärme|heiz|energie|stadtwerk|abschlag', caseSensitive: false);

// einen Posten aus „Geld“ nehmen; item fehlt bei „Neu in Geld eintragen“
typedef AdvancePick = ({MoneyItem? item});

Future<AdvancePick?> pickAdvance(BuildContext context, EnergyPage page) {
  final taken = {for (final d in page.deals) d.item?.id};
  final free = page.costs.where((m) => !taken.contains(m.id));
  final fitting = [
    for (final m in free)
      if (_energyWords.hasMatch(m.title)) m,
  ];
  final others = [
    for (final m in free)
      if (!fitting.contains(m)) m,
  ];
  return _pickSheet<AdvancePick>(
    context,
    'Welcher Abschlag gehört dazu?',
    'Er bleibt in „Geld“. Hier rechnet er nur mit.',
    (chip) => [
      if (fitting.isNotEmpty) _chips([for (final m in fitting) chip(m.title, sumText(m.cents), (item: m))]),
      if (others.isNotEmpty) ...[
        Heading(
          fitting.isEmpty ? 'Aus „Geld“' : 'Andere Kosten',
          padding: EdgeInsets.only(top: fitting.isEmpty ? 0 : 20, bottom: 8),
        ),
        _chips([for (final m in others) chip(m.title, sumText(m.cents), (item: m))]),
      ],
      const SizedBox(height: 16),
      Builder(
        builder: (sheet) => OutlinedButton.icon(
          onPressed: () => Navigator.pop(sheet, (item: null)),
          icon: Icon(Icons.add_rounded, size: iconSize(sheet)),
          label: const Text('Neu in „Geld“ eintragen'),
        ),
      ),
    ],
  );
}

Future<MeterView?> pickMeter(BuildContext context, List<MeterView> others) => _pickSheet<MeterView>(
  context,
  'Welcher Zähler gehört dazu?',
  'Bei Stadtwerken steckt oft mehreres in einem Abschlag.',
  (chip) => [
    _chips([for (final v in others) chip(v.meter.title, null, v)]),
  ],
);

Widget _chips(List<Widget> chips) => Wrap(spacing: 8, runSpacing: 8, children: chips);

typedef _Chip<T> = Widget Function(String word, String? more, T pick);

Future<T?> _pickSheet<T>(
  BuildContext context,
  String title,
  String under,
  List<Widget> Function(_Chip<T> chip) parts,
) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SheetTitle(title, under: under),
          ...parts(
            (word, more, pick) => MarkedChip(
              Icons.link_rounded,
              [word, ?more].join(', '),
              spoken: '${[word, ?more].join(', ')} nehmen',
              onPressed: () => Navigator.pop(sheet, pick),
            ),
          ),
        ],
      ),
    ),
  ),
);
