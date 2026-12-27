import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/receipts.dart';
import '../../src/rust/api/food.dart' show nameKey;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart' show Done, amountMissing, amountUnclear;
import '../money/sheets.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import 'purchases.dart';

Future<Done?> _show(BuildContext context, Widget sheet) => showModalBottomSheet<Done>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);

Future<Done?> showPickSheet(BuildContext context, PickSheet sheet) => _show(context, sheet);

Future<Done?> showFixSheet(BuildContext context, FixSheet sheet) => _show(context, sheet);

// was eine Zeile auf dem Bon ist
class PickSheet extends StatefulWidget {
  const PickSheet({
    super.key,
    required this.raw,
    required this.cents,
    required this.groceries,
    this.ideas = const [],
    this.name = '',
    this.household = false,
    required this.write,
    required this.drop,
  });

  final String raw;
  final int cents;
  final List<Grocery> groceries;
  final List<Grocery> ideas;
  // steht schon im Feld
  final String name;
  final bool household;
  final Future<Done> Function(Pick pick) write;
  final Future<Done> Function() drop;

  @override
  State<PickSheet> createState() => _PickSheetState();
}

class _PickSheetState extends State<PickSheet> with Saving {
  late final _name = TextEditingController(text: widget.name);
  late var _household = widget.household;
  var _tried = false;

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

  String get _typed => nameKey(name: _name.text);

  Grocery? get _known => widget.groceries.where((g) => nameKey(name: g.name) == _typed).lastOrNull;

  List<Grocery> get _hits {
    final typed = _typed;
    if (typed.isEmpty || _name.text == widget.name) {
      return (widget.ideas.isEmpty ? widget.groceries : widget.ideas).take(6).toList();
    }
    final hits = [
      for (final g in widget.groceries)
        if (nameKey(name: g.name) case final key when key.contains(typed) && key != typed) g,
    ];
    int starts(Grocery g) => nameKey(name: g.name).startsWith(typed) ? 0 : 1;
    return (hits..sort((a, b) => starts(a) - starts(b))).take(6).toList();
  }

  void _write(Pick pick) => save('Bonzeile', () => widget.write(pick));

  void _take() {
    if (_typed.isEmpty) return setState(() => _tried = true);
    final known = _known;
    _write(known == null ? pickNew(_name.text.trim(), household: _household) : pickKnown(known));
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    final hits = _hits;
    Widget aside(IconData icon, String word, String why, VoidCallback onPressed) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        OutlinedButton.icon(
          onPressed: busy ? null : onPressed,
          icon: Icon(icon, size: iconSize(context)),
          label: Text(word),
        ),
        const SizedBox(height: 4),
        Text(why, style: type.bodySmall!.copyWith(color: soft)),
        const SizedBox(height: 16),
      ],
    );
    return FormSheet(
      changed: _name.text != widget.name,
      busy: busy,
      failed: failed,
      foot: SheetFoot(
        missing: _tried && _typed.isEmpty ? 'Tipp noch einen Namen ein.' : null,
        word: 'Übernehmen',
        onPressed: busy ? null : _take,
      ),
      children: [
        Semantics(header: true, child: Text(widget.raw, style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(euros(widget.cents), style: type.bodyLarge!.copyWith(color: soft)),
        const Heading('Was ist das?'),
        if (hits.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final g in hits)
                MarkedChip(Icons.add_rounded, g.name, onPressed: busy ? () {} : () => _write(pickKnown(g))),
            ],
          ),
          const SizedBox(height: 12),
        ],
        Semantics(
          label: 'Was ist das?',
          child: TextField(
            controller: _name,
            maxLength: 80,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
            onSubmitted: (_) => _take(),
          ),
        ),
        if (_typed.isNotEmpty && _known == null) ...[
          const Heading('Das ist neu. Gehört es zu'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (word, household) in const [('Lebensmittel', false), ('Haushalt', true)])
                PickChip(
                  word,
                  selected: _household == household,
                  onSelected: (_) => setState(() => _household = household),
                ),
            ],
          ),
        ],
        const SizedBox(height: 24),
        aside(
          Icons.close_rounded,
          'Nicht merken',
          'Steht dann nicht unter „Zuhause“, und ich frage nicht mehr danach. Der Text bleibt auf dem Bon.',
          () => _write(skipLine),
        ),
        aside(
          Icons.visibility_off_rounded,
          'Medikament, weglassen',
          'Die Zeile wird samt Text gelöscht, auch auf deinen anderen Bons. Die Summe vom Bon bleibt.',
          () => save('Bonzeile', widget.drop),
        ),
      ],
    );
  }
}

// Laden, Tag und Summe, falls etwas falsch gelesen ist
class FixSheet extends StatefulWidget {
  const FixSheet({
    super.key,
    required this.shop,
    required this.day,
    required this.cents,
    required this.last,
    required this.write,
  });

  final String shop;
  final String day;
  final int? cents;
  // später kann der Bon nicht gedruckt sein
  final DateTime last;
  final Future<Done> Function(ReceiptFix fix) write;

  @override
  State<FixSheet> createState() => _FixSheetState();
}

class _FixSheetState extends State<FixSheet> with Saving {
  late final _shop = TextEditingController(text: widget.shop);
  late final String _was = widget.cents == null ? '' : amountOf(widget.cents!);
  late final _sum = TextEditingController(text: _was);
  late var _day = widget.day;
  var _tried = false;

  @override
  void initState() {
    super.initState();
    _shop.addListener(() => setState(() {}));
    _sum.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _shop.dispose();
    _sum.dispose();
    super.dispose();
  }

  int? get _cents => parseCents(_sum.text, minus: true);

  Future<void> _pickDay() async {
    final first = DateTime(widget.last.year - 10);
    final day = DateTime.parse(_day);
    final picked = await pickDate(
      context,
      // ein falsch gelesenes Jahr liegt außerhalb
      from: day.isAfter(widget.last) || day.isBefore(first) ? widget.last : day,
      first: first,
      last: widget.last,
      help: 'Tag auf dem Bon',
    );
    if (picked != null && mounted) setState(() => _day = calendarDay(picked));
  }

  void _save() {
    final cents = _cents;
    if (cents == null) return setState(() => _tried = true);
    save('Bon', () => widget.write((shop: _shop.text.trim(), day: _day, totalCents: cents)));
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _shop.text != widget.shop || _sum.text != _was || _day != widget.day,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      missing: _tried && _cents == null ? (_sum.text.trim().isEmpty ? amountMissing : amountUnclear) : null,
      word: 'Speichern',
      onPressed: busy ? null : _save,
    ),
    children: [
      Semantics(header: true, child: Text('Bon ändern', style: Theme.of(context).textTheme.headlineSmall)),
      const Heading('Summe'),
      AmountField(label: 'Summe', text: _sum, minus: true),
      const Heading('Tag'),
      DayButton(label: 'Tag', text: fullDay(_day), onTap: _pickDay),
      const Heading('Laden'),
      FillChips(names: shops, text: _shop),
      Semantics(
        label: 'Laden',
        child: TextField(
          controller: _shop,
          maxLength: 40,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: 'Anderer Laden', counterText: ''),
        ),
      ),
    ],
  );
}
