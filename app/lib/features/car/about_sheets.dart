import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/car.dart';
import '../../data/db.dart';
import '../../src/rust/api/money.dart' show MoneyFlow;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import 'car.dart';
import 'job_sheet.dart';

Widget _title(BuildContext context, String text) =>
    Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.headlineSmall));

// jedes Blatt schreibt ein paar Felder von Cars
abstract class _CarPart extends StatefulWidget {
  const _CarPart({super.key, required this.db, required this.page});

  final AppDb db;
  final CarPage page;
}

mixin _Put<T extends _CarPart> on State<T>, Saving<T> {
  void put(CarsCompanion change, String text) =>
      save('Auto', () async => (text: text, undo: await widget.db.changeCar(change)));

  Widget sheet(
    String title, {
    required bool changed,
    required VoidCallback? onSave,
    String? missing,
    required List<Widget> children,
  }) => FormSheet(
    changed: changed,
    busy: busy,
    failed: failed,
    foot: SheetFoot(missing: missing, word: 'Speichern', onPressed: busy ? null : onSave),
    children: [_title(context, title), const SizedBox(height: 16), ...children],
  );
}

class NameSheet extends _CarPart {
  const NameSheet({super.key, required super.db, required super.page});

  @override
  State<NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<NameSheet> with Saving, _Put {
  late final _name = TextEditingController(text: widget.page.car?.title ?? '');
  late var _fuel = widget.page.car?.fuel;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _gone() => save('Auto', () async {
    final undo = await widget.db.changeCar(CarsCompanion(goneDay: Value(widget.page.day)));
    return (text: 'Das alte Auto steht jetzt unter „Früher“.', undo: undo);
  });

  @override
  Widget build(BuildContext context) {
    final car = widget.page.car;
    return sheet(
      'Dein Auto',
      changed: _name.text.trim() != (car?.title ?? '') || _fuel != car?.fuel,
      onSave: () => put(CarsCompanion(title: Value(_name.text.trim()), fuel: Value(_fuel)), 'Auto gespeichert.'),
      children: [
        const Heading('Was tankt es?', padding: EdgeInsets.only(bottom: 8)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: fuel, value: word) in fuelNames.entries)
              PickChip(word, selected: _fuel == fuel, onSelected: (on) => setState(() => _fuel = on ? fuel : null)),
          ],
        ),
        const Heading('Wie heißt es bei dir?'),
        FillChips(names: carNames, text: _name),
        Semantics(
          label: 'Name',
          child: TextField(
            controller: _name,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
          ),
        ),
        if (!blank(widget.page)) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : _gone,
              icon: Icon(Icons.logout_rounded, size: iconSize(context)),
              label: const Text('Ich habe es nicht mehr'),
            ),
          ),
        ],
      ],
    );
  }
}

class PlaqueSheet extends _CarPart {
  const PlaqueSheet({super.key, required super.db, required super.page});

  @override
  State<PlaqueSheet> createState() => _PlaqueSheetState();
}

class _PlaqueSheetState extends State<PlaqueSheet> with Saving, _Put {
  late final _was = widget.page.car?.inspection;
  late String? _month = _was;

  @override
  Widget build(BuildContext context) => sheet(
    'Welcher Monat steht auf der Plakette?',
    changed: _month != _was,
    onSave: () => put(CarsCompanion(inspection: Value(_month)), 'TÜV gespeichert.'),
    children: [
      Text(
        'Oben auf der Plakette steht der Monat, in der Mitte das Jahr.',
        style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
      ),
      const SizedBox(height: 16),
      MonthPick(month: _month, today: widget.page.day, onChanged: (month) => setState(() => _month = month)),
    ],
  );
}

class ServiceSheet extends _CarPart {
  const ServiceSheet({super.key, required super.db, required super.page});

  @override
  State<ServiceSheet> createState() => _ServiceSheetState();
}

class _ServiceSheetState extends State<ServiceSheet> with Saving, _Put {
  late final ServiceDue _was = (day: widget.page.car?.serviceDay, km: widget.page.car?.serviceKm, unclear: false);
  late var _next = _was;
  var _tried = false;

  @override
  Widget build(BuildContext context) => sheet(
    'Wann ist der nächste Service?',
    changed: _next != _was,
    missing: _tried && _next.unclear ? kmUnclear : null,
    onSave: () => _next.unclear
        ? setState(() => _tried = true)
        : put(CarsCompanion(serviceDay: Value(_next.day), serviceKm: Value(_next.km)), 'Service gespeichert.'),
    children: [
      NextService(
        from: widget.page.day,
        km: widget.page.log.where((l) => l.km != null).firstOrNull?.km,
        start: _was,
        onChanged: (next) => setState(() => _next = next),
      ),
    ],
  );
}

class TiresSheet extends _CarPart {
  const TiresSheet({super.key, required super.db, required super.page});

  @override
  State<TiresSheet> createState() => _TiresSheetState();
}

class _TiresSheetState extends State<TiresSheet> with Saving, _Put {
  late final _car = widget.page.car;
  late bool? _season = _car?.seasonTires;
  late bool? _winter = _car?.winterOn;

  @override
  Widget build(BuildContext context) => sheet(
    'Reifen',
    changed: _season != _car?.seasonTires || _winter != _car?.winterOn,
    onSave: () => put(
      CarsCompanion(seasonTires: Value(_season), winterOn: Value(_season == true ? _winter : null)),
      'Reifen gespeichert.',
    ),
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (word, season) in const [('Ganzjahresreifen', false), ('Sommer und Winter', true)])
            PickChip(
              word,
              selected: _season == season,
              onSelected: (on) => setState(() => _season = on ? season : null),
            ),
        ],
      ),
      if (_season == true) ...[
        const Heading('Welche sind gerade drauf?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, winter) in const [('Winterreifen', true), ('Sommerreifen', false)])
              PickChip(
                word,
                selected: _winter == winter,
                onSelected: (on) => setState(() => _winter = on ? winter : null),
              ),
          ],
        ),
      ],
    ],
  );
}

final _carWords = RegExp('auto|kfz|kasko|versicherung|steuer', caseSensitive: false);

// einen Posten aus „Geld“ nehmen oder einen neuen anlegen; item und title sind nie beide da
typedef CostPick = ({MoneyItem? item, String? title});

Future<CostPick?> pickCost(BuildContext context, List<MoneyItem> items, {String? carId}) {
  final fitting = [
    for (final m in items)
      if (m.flow == MoneyFlow.cost && (carId == null || m.carId != carId) && _carWords.hasMatch(m.title)) m,
  ];
  return showModalBottomSheet<CostPick>(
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
            _title(sheet, 'Versicherung und Steuer'),
            const SizedBox(height: 4),
            Text(
              'Beides steht als Posten in „Geld“. Hier rechnet es nur mit.',
              style: Theme.of(sheet).textTheme.bodyLarge!.copyWith(color: Palette.of(sheet).inkSoft),
            ),
            if (fitting.isNotEmpty) ...[
              const Heading('Aus „Geld“ nehmen'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final m in fitting)
                    MarkedChip(
                      Icons.link_rounded,
                      m.title,
                      spoken: '${m.title} aus „Geld“ nehmen',
                      onPressed: () => Navigator.pop(sheet, (item: m, title: null)),
                    ),
                ],
              ),
              const Heading('Neu'),
            ] else
              const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final (word, title) in const [
                  ('Versicherung eintragen', 'Autoversicherung'),
                  ('Steuer eintragen', 'Kfz-Steuer'),
                ])
                  MarkedChip(
                    Icons.add_rounded,
                    word,
                    onPressed: () => Navigator.pop(sheet, (item: null, title: title)),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
