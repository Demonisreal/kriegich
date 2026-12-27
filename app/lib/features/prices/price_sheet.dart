import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/prices.dart';
import '../../data/receipts.dart';
import '../../data/shops.dart';
import '../../src/rust/api/gifts.dart' show giftPrice;
import '../../theme.dart';
import '../food/food.dart' show loadFoodIdeas;
import '../food/in_shop.dart' show shopChoices;
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/sheets.dart';
import '../savings/savings.dart' show price;
import '../savings/sheets.dart' show SumField;
import '../shell/suggestions.dart';

class PriceSheet extends StatefulWidget {
  const PriceSheet({super.key, required this.db, this.food, this.ideas = const []});

  final AppDb db;
  // null fragt auch nach der Sache
  final String? food;
  final List<String> ideas;

  @override
  State<PriceSheet> createState() => _PriceSheetState();
}

class _PriceSheetState extends State<PriceSheet> with Saving {
  late final _food = TextEditingController(text: widget.food);
  final _shop = TextEditingController();
  final _typed = TextEditingController();
  List<String> _shops = shopChoices(const []);
  bool _tried = false;

  List<TextEditingController> get _fields => [_food, _shop, _typed];

  @override
  void initState() {
    super.initState();
    for (final field in _fields) {
      field.addListener(() => setState(() {}));
    }
    _load();
  }

  @override
  void dispose() {
    for (final field in _fields) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final own = await widget.db.liveShops();
      final billed = [for (final r in await widget.db.liveReceipts()) r.shop];
      if (mounted) setState(() => _shops = shopChoices(own, billed: billed));
    } catch (e) {
      // die üblichen Läden stehen auch so da
      logCause('Läden nicht geladen', e);
    }
  }

  int get _cents => giftPrice(text: _typed.text) ?? 0;

  String? get _missing => switch (null) {
    _ when _food.text.trim().isEmpty => 'Tipp die Sache an oder schreib sie auf.',
    _ when _shop.text.trim().isEmpty => 'Tipp den Laden an oder schreib ihn auf.',
    _ when _cents == 0 => 'Schreib den Preis so: 1,89',
    _ => null,
  };

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final (food, shop, cents) = (_food.text.trim(), _shop.text.trim(), _cents);
    save('Preis', () async {
      final kind = (await loadFoodIdeas()).kindOf(food);
      return (
        text: '$food bei $shop: ${euros(cents)}',
        undo: await widget.db.notePriceIn(food, shop, cents, kind: kind),
      );
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _food.text != (widget.food ?? '') || _shop.text.isNotEmpty || _typed.text.isNotEmpty,
    busy: busy,
    failed: failed,
    foot: SheetFoot(word: 'Speichern', missing: _tried ? _missing : null, onPressed: _save),
    children: [
      Semantics(
        header: true,
        child: Text(widget.food ?? 'Preis eintragen', style: Theme.of(context).textTheme.headlineSmall),
      ),
      if (widget.food == null) ...[
        const Heading('Was?'),
        FillChips(names: widget.ideas, text: _food),
        _field(_food, 'Andere Sache'),
      ],
      const Heading('Wo?'),
      FillChips(names: _shops, text: _shop),
      _field(_shop, 'Anderer Laden'),
      const Heading('Preis für eine Packung'),
      AmountField(label: 'Preis für eine Packung', text: _typed, onDone: _save),
    ],
  );

  Widget _field(TextEditingController text, String label) => Semantics(
    label: label,
    child: TextField(
      controller: text,
      maxLength: 40,
      textCapitalization: TextCapitalization.sentences,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(hint: SilentHint(label), counterText: ''),
    ),
  );
}

const _worth = [300, 500, 1000, 0];

class SecondShopSheet extends StatefulWidget {
  const SecondShopSheet({super.key, required this.db, required this.cents});

  final AppDb db;
  // 0 heißt nie
  final int cents;

  @override
  State<SecondShopSheet> createState() => _SecondShopSheetState();
}

class _SecondShopSheetState extends State<SecondShopSheet> with Saving {
  late final _before = amountOf(widget.cents).replaceFirst(',00', '');
  late final _sum = TextEditingController(text: _before);
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _sum.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _sum.dispose();
    super.dispose();
  }

  void _save() {
    final cents = parseCents(_sum.text);
    if (cents == null) return setState(() => _tried = true);
    save('Zweiter Laden', () async {
      await widget.db.savePrefs(SettingsCompanion(secondShopCents: Value(cents)));
      return (text: 'Gemerkt: ${cents == 0 ? 'nie' : 'ab ${price(cents)}'}', undo: _back);
    });
  }

  Future<void> _back() => widget.db.savePrefs(SettingsCompanion(secondShopCents: Value(widget.cents)));

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _sum.text != _before,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      word: 'Speichern',
      missing: _tried && parseCents(_sum.text) == null ? 'Schreib den Betrag so: 5 oder 7,50' : null,
      onPressed: _save,
    ),
    children: [
      Semantics(header: true, child: Text(secondHeading, style: Theme.of(context).textTheme.headlineSmall)),
      const SizedBox(height: 16),
      SumField(label: 'Ab', text: _sum, sums: _worth, words: const {0: 'Nie'}, onDone: _save),
    ],
  );
}

const secondHeading = 'Ab wann lohnt sich ein zweiter Laden?';

String secondWorth(int cents) => cents == 0 ? 'Nie' : 'Ab ${price(cents)}';

Future<T?> showPriceSheet<T>(BuildContext context, Widget sheet) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);
