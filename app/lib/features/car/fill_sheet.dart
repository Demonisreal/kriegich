import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/car.dart';
import '../../data/car_tables.dart';
import '../../data/db.dart';
import '../../data/money.dart' show triedRule;
import '../../src/rust/api/car.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/same_question.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import 'car.dart';
import 'entry_form.dart';

const _usual = [4000, 5000, 6000];

// aus „Geld“ heraus, dort kennt niemand die Seite
Future<Done?> openFill(
  BuildContext context,
  AppDb db, {
  required DateTime now,
  required String day,
  required String typed,
}) async {
  final page = await db.carPage(now);
  if (!context.mounted) return null;
  return showFillSheet(context, db, page: page, now: now, day: day, typed: typed);
}

Future<Done?> showFillSheet(
  BuildContext context,
  AppDb db, {
  required CarPage page,
  required DateTime now,
  CarLogRow? before,
  String? day,
  String typed = '',
}) => showCarSheet(context, FillSheet(db: db, page: page, now: now, before: before, day: day, typed: typed));

class FillSheet extends StatefulWidget {
  const FillSheet({
    super.key,
    required this.db,
    required this.page,
    required this.now,
    this.before,
    this.day,
    this.typed = '',
  });

  final AppDb db;
  final CarPage page;
  final DateTime now;
  final CarLogRow? before;
  // schon in „Geld“ gewählt und getippt
  final String? day;
  final String typed;

  @override
  State<FillSheet> createState() => _FillSheetState();
}

class _FillSheetState extends State<FillSheet> with Saving, EntryForm {
  late final _size = TextEditingController(
    text: switch (before?.ml) {
      null => '',
      final ml => liters(ml),
    },
  );
  // im Feld steht der Preis je Liter statt der Liter
  var _byPrice = false;
  late var _full = before?.full ?? true;
  late var _gap = before?.gap ?? false;
  // „Nein, stimmt so“
  var _noGap = false;
  var _kmLater = false;
  var _tried = false;
  late final String _start;

  @override
  AppDb get db => widget.db;
  @override
  CarPage get page => widget.page;
  @override
  DateTime get now => widget.now;
  @override
  CarLogRow? get before => widget.before;

  @override
  void initState() {
    super.initState();
    _size.addListener(() => setState(() {}));
    _start = _shape();
    if (widget.day case final picked?) day = picked;
    if (widget.typed.isNotEmpty) amount.text = widget.typed;
  }

  @override
  void dispose() {
    _size.dispose();
    super.dispose();
  }

  String _shape() => [amount.text, _size.text, _byPrice, km.text, _full, _gap, day].join('\n');

  int? get _ml {
    final typed = parseMilli(_size.text);
    if (typed == null || typed == 0) return null;
    // unverändert bleiben die gespeicherten Milliliter
    if (!_byPrice) return before?.ml != null && _size.text == liters(before!.ml!) ? before!.ml : typed;
    final sum = cents;
    return sum == null ? null : triedRule(() => carMlOrPrice(cents: sum, priceOrMl: typed));
  }

  String? get _missing {
    final sum = cents;
    if (sum == null) return amount.text.trim().isEmpty ? amountMissing : amountUnclear;
    if (sum == 0) return amountMissing;
    if (_size.text.trim().isNotEmpty && parseMilli(_size.text) == null) {
      return _byPrice
          ? 'Den Preis verstehe ich nicht ganz. Tipp ihn so: 1,799.'
          : 'Die Liter verstehe ich nicht ganz. Tipp sie so: 34,68.';
    }
    if (km.text.trim().isNotEmpty && parseKm(km.text) == null) return kmUnclear;
    return null;
  }

  CarDoubtKind? get _doubt {
    final mine = CarFill(id: before?.id ?? '', day: day, km: savedKm, ml: _ml, full: _full, gapBefore: false);
    return triedRule(() => carDoubt(fills: fillsOf(page.log), fill: mine, today: page.day))?.kind;
  }

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final sum = cents!;
    save('Füllung', () async {
      final undo = await db.putCarEntry(
        CarLogCompanion(
          kind: const Value(CarEntry.fuel),
          cents: Value(sum),
          ml: Value(_ml),
          km: Value(savedKm),
          full: Value(_full),
          gap: Value(_gap),
        ),
        before: before,
        at: at,
        spendName: 'Tanken',
        same: same,
        wrongKm: wrongKm,
      );
      return (text: '${before == null ? 'Eingetragen' : 'Geändert'}: ${euros(sum)}', undo: undo);
    });
  }

  String? get _worked {
    final (sum, typed) = (cents, parseMilli(_size.text));
    if (sum == null || sum == 0 || typed == null || typed == 0) return null;
    final other = triedRule(() => carMlOrPrice(cents: sum, priceOrMl: typed));
    if (other == null) return null;
    return _byPrice ? 'Das sind ${liters(other)}\u00a0Liter.' : 'Das sind ${priceText(other)}\u00a0€ je Liter.';
  }

  @override
  Widget build(BuildContext context) {
    final doubt = _doubt;
    final last = page.log.where((l) => l.kind == CarEntry.fuel && l.cents != null).firstOrNull?.cents;
    return FormSheet(
      changed: _shape() != _start,
      busy: busy,
      failed: failed,
      foot: SheetFoot(
        missing: _tried ? _missing : null,
        word: before == null ? 'Eintragen' : 'Speichern',
        onPressed: busy ? null : _save,
      ),
      children: [
        sheetTitle('Getankt'),
        const SizedBox(height: 16),
        AmountField(label: 'Betrag', text: amount, autofocus: before == null && widget.typed.isEmpty),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final sum in {..._usual, ?last})
              PickChip(
                sum % 100 == 0 ? '${sum ~/ 100}\u00a0€' : euros(sum),
                selected: cents == sum,
                onSelected: (on) => amount.text = on ? amountOf(sum) : '',
              ),
          ],
        ),
        ?sameLine(),
        const Heading('Wie viel, wenn du magst'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, byPrice) in const [('Liter', false), ('Preis je Liter', true)])
              PickChip(
                word,
                selected: _byPrice == byPrice,
                onSelected: (_) => setState(() {
                  if (_byPrice != byPrice) _size.clear();
                  _byPrice = byPrice;
                }),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Semantics(
          label: _byPrice ? 'Preis je Liter in Euro' : 'Menge in Litern',
          child: TextField(
            controller: _size,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp('[0-9.,]')),
              LengthLimitingTextInputFormatter(7),
            ],
            style: Theme.of(context).textTheme.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            decoration: InputDecoration(
              suffixText: _byPrice ? '€ je Liter' : 'l',
              floatingLabelBehavior: FloatingLabelBehavior.always,
            ),
          ),
        ),
        if (_worked case final worked?) ...[
          const SizedBox(height: 8),
          Semantics(liveRegion: true, child: Text(worked, style: Theme.of(context).textTheme.bodyLarge)),
        ],
        if (_kmLater) const Heading('Kilometerstand') else ...kmPart('Kilometerstand', doubt: _odd(doubt)),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: PickChip(
            'Weiß ich gerade nicht',
            selected: _kmLater,
            onSelected: (on) => setState(() {
              _kmLater = on;
              km.clear();
            }),
          ),
        ),
        const Heading('Voll getankt?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, full) in const [('Ja, voll', true), ('Nicht ganz', false)])
              PickChip(word, selected: _full == full, onSelected: (_) => setState(() => _full = full)),
          ],
        ),
        ...dayPart(),
        if (doubt == CarDoubtKind.gapBefore)
          Question(
            'Das war sehr wenig für die Strecke. Fehlt davor eine Füllung?',
            answers: const ['Ja, eine fehlt', 'Nein, stimmt so'],
            picked: _gap
                ? 0
                : _noGap
                ? 1
                : null,
            onPick: (i) => setState(() {
              _gap = i == 0;
              _noGap = i == 1;
            }),
          )
        else
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PickChip(
                'Davor fehlt eine Füllung',
                mark: _gap ? Icons.check_rounded : null,
                selected: _gap,
                onSelected: (on) => setState(() => _gap = on),
              ),
            ),
          ),
        ?deleteButton(),
      ],
    );
  }

  Widget? _odd(CarDoubtKind? doubt) => doubt != CarDoubtKind.oddKm
      ? null
      : Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Semantics(
            liveRegion: true,
            child: Text(
              'Liter und Kilometer passen nicht zusammen. Stimmt der Kilometerstand?',
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ),
        );
}
