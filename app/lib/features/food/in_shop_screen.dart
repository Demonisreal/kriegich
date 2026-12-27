import 'dart:async';

import 'package:flutter/semantics.dart' show OrdinalSortKey;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/prices.dart';
import '../../data/receipts.dart';
import '../../data/shops.dart';
import '../../src/rust/api/gifts.dart' show giftPrice;
import '../../src/rust/api/purchases.dart' show packsOf;
import '../../src/rust/api/receipt.dart' show shopKey;
import '../../src/rust/api/shop.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart' show amountOf, euros, spokenEuros;
import '../money/money.dart' show Done;
import '../money/sheets.dart' show AmountField, Saving, SheetFoot;
import '../pair/pair.dart' show sharedOrder;
import '../pair/pair_note.dart' show SharedMark;
import '../pair/pair_scope.dart';
import '../prices/offers.dart';
import '../prices/prices.dart' show pricesShown;
import '../purchases/purchases.dart' show showUndo;
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel, panelRadius;
import '../shell/suggestions.dart';
import '../today/track.dart';
import 'aisle_order_screen.dart';
import 'food.dart';
import 'in_shop.dart';

const screenChannel = MethodChannel('schritt/screen');

// more heißt: zurück zur Liste, dort steht das Feld zum Dazuschreiben
typedef ShopTrip = ({int bought, bool more});

Future<ShopTrip?> openInShop(BuildContext context, AppDb db) async {
  final Shop? shop;
  try {
    shop = await db.shopStillOpen(DateTime.now());
  } catch (e) {
    logCause('Laden nicht geladen', e);
    if (context.mounted) snack(context, notSaved);
    return null;
  }
  if (!context.mounted) return null;
  final there = shop ?? await askShop(context, db);
  if (there == null || !context.mounted) return null;
  return Navigator.push<ShopTrip>(
    context,
    MaterialPageRoute(
      builder: (_) => InShopScreen(db: db, shop: there),
    ),
  );
}

Future<Shop?> askShop(BuildContext context, AppDb db, {Shop? here}) => showModalBottomSheet<Shop>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => ShopSheet(db: db, here: here),
);

class ShopSheet extends StatefulWidget {
  const ShopSheet({super.key, required this.db, this.here});

  final AppDb db;
  // der Laden, in dem der Einkauf gerade läuft
  final Shop? here;

  @override
  State<ShopSheet> createState() => _ShopSheetState();
}

class _ShopSheetState extends State<ShopSheet> {
  final _name = TextEditingController();
  List<String> _names = shopChoices(const []);
  bool _tried = false;
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final own = await widget.db.liveShops();
      final billed = [for (final r in await widget.db.liveReceipts()) r.shop];
      if (!mounted) return;
      setState(() => _names = shopChoices(own, billed: billed));
      if (_name.text.isEmpty) _name.text = own.firstOrNull?.name ?? '';
    } catch (e) {
      // die üblichen Läden stehen auch so da
      logCause('Läden nicht geladen', e);
    }
  }

  Future<void> _open() async {
    if (_busy) return;
    if (_name.text.trim().isEmpty) return setState(() => _tried = true);
    final here = widget.here;
    if (here != null && shopKey(shop: here.name) == shopKey(shop: _name.text)) return Navigator.pop(context, here);
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final shop = await widget.db.enterShop(_name.text, DateTime.now());
      if (mounted) closeRoute(context, shop);
    } catch (e) {
      logCause('Laden nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    // ein angetippter Vorschlag ist gleich wieder da
    changed: _name.text.trim().isNotEmpty && !_names.contains(_name.text),
    busy: _busy,
    failed: _failed,
    foot: SheetFoot(
      word: 'Liste öffnen',
      missing: _tried && _name.text.trim().isEmpty ? 'Tipp den Laden an oder schreib ihn auf.' : null,
      onPressed: _open,
    ),
    children: [
      Semantics(
        header: true,
        child: Text('In welchem Laden bist du?', style: Theme.of(context).textTheme.headlineSmall),
      ),
      const SizedBox(height: 16),
      FillChips(names: _names, text: _name),
      Semantics(
        label: 'Anderer Laden',
        child: TextField(
          controller: _name,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hint: SilentHint('Anderer Laden'), counterText: ''),
        ),
      ),
    ],
  );
}

class InShopScreen extends StatefulWidget {
  const InShopScreen({super.key, required this.db, required this.shop, this.now = DateTime.now});

  final AppDb db;
  final Shop shop;
  final DateTime Function() now;

  @override
  State<InShopScreen> createState() => _InShopScreenState();
}

class _InShopScreenState extends State<InShopScreen> {
  late Shop _shop = widget.shop;
  List<ShopRow>? _list;
  FoodIdeas? _ideas;
  late KnownPrices _prices;
  Map<String, List<ThingOffer>> _offers = const {};
  BetterOrder? _better;
  bool _answering = false;
  // schon im Wagen, als die Ansicht aufging; was danach abgehakt wird, bleibt an seinem Platz
  Set<String> _cart = {};
  // beim nächsten Laden wandert alles Abgehakte in den Wagen
  bool _tidy = true;
  final _missing = <String>{};
  final _taps = TapPause();
  // hat sich eben etwas verschoben, träfe ein schneller Tipp die falsche Zeile
  Timer? _shifted;
  bool _failed = false;
  bool _busy = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final _scope = PairScope.maybeOf(context);
  StreamSubscription<void>? _pairs;
  // Zeilen, die auf beiden Handys stehen
  Set<String> _shared = const {};
  late final AppLifecycleListener _life;
  // beim Wechsel ist die alte Ansicht noch da, wenn die neue schon offen ist
  static int _shown = 0;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _shown++;
    _changes = db.foodChanges.listen((_) => _load());
    _pairs = _scope?.together.ledger.changes.listen((_) => _load());
    _scope?.pace.watch();
    _life = AppLifecycleListener(onResume: () => _load(tidy: true));
    unawaited(_keepOn(true));
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _pairs?.cancel();
    _scope?.pace.unwatch();
    _life.dispose();
    _shifted?.cancel();
    if (--_shown == 0) unawaited(_keepOn(false));
    super.dispose();
  }

  Future<void> _keepOn(bool on) async {
    try {
      await screenChannel.invokeMethod<void>('keepOn', on);
    } on Exception catch (e) {
      logCause('Bildschirm nicht angelassen', e);
    }
  }

  Future<void> _load({bool tidy = false}) async {
    final mine = ++_loads;
    if (tidy) _tidy = true;
    try {
      final ideas = _ideas ?? await loadFoodIdeas();
      final (list, shop, prices, better, shared) = await db.transaction(() async {
        final shop = (await db.liveShops()).where((s) => s.id == _shop.id).firstOrNull ?? _shop;
        final shared = await db.sharedRows();
        return (await db.shoppingList(), shop, await db.knownPrices(), await betterOrder(db, shop), shared);
      });
      // nach „Fertig“ zählt nichts mehr zu diesem Einkauf, die Zeilen verschwänden noch vor der Seite
      if (!mounted || mine != _loads || _busy) return;
      // mit der Frage rücken alle Zeilen
      if (_list != null && (better == null) != (_better == null)) _shift();
      if (_list case final was? when !listEquals(sharedOrder(was, _shared), sharedOrder(list, shared))) _shift();
      setState(() {
        _failed = false;
        _ideas = ideas;
        _list = list;
        _prices = prices;
        _shop = shop;
        _better = better;
        _shared = shared;
        if (_tidy) {
          _cart = {
            for (final (row, _) in list)
              if (row.doneAt != null) row.id,
          };
        }
        _tidy = false;
      });
      final offers = await _loadOffers(list, shop);
      if (!mounted || mine != _loads || _busy) return;
      if (!setEquals({...offers.keys}, {..._offers.keys})) _shift();
      setState(() => _offers = offers);
    } catch (e) {
      logCause('Liste im Laden nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // scheitert es, geht das Einkaufen trotzdem
  Future<Map<String, List<ThingOffer>>> _loadOffers(List<ShopRow> list, Shop shop) async {
    try {
      final known = pricesShown(await db.prefs()) ? await loadOffers(db, widget.now()) : null;
      return known == null ? const {} : offersHere(known, list, shopKey(shop: shop.name));
    } catch (e) {
      logCause('Angebote im Laden nicht geladen', e);
      return const {};
    }
  }

  void _shift() => _shifted = Timer(const Duration(milliseconds: 400), () {});

  Future<void> _tick(ShopItem row, Grocery g) async {
    if ((_shifted?.isActive ?? false) || _taps.blocks(row.id, const Duration(milliseconds: 500))) return;
    if (_cart.contains(row.id)) _shift();
    try {
      await db.tickInShop(_shop, row.id, _ideas!.aisleOf(g), done: row.doneAt == null);
      if (!mounted) return;
      setState(() {
        _missing.remove(row.id);
        _cart.remove(row.id);
      });
    } catch (e) {
      logCause('Haken nicht gespeichert', e);
      _taps.free(row.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _more(ShopItem row, Grocery g) async {
    final wish = await showModalBottomSheet<_Wish>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _MoreSheet(
        name: g.name,
        aisle: _ideas!.aisleOf(g),
        order: aislesOf(_shop),
        missing: _missing.contains(row.id),
        done: row.doneAt != null,
      ),
    );
    if (wish == null || !mounted) return;
    final aisle = wish.aisle;
    if (aisle == null) {
      return setState(() => _missing.contains(row.id) ? _missing.remove(row.id) : _missing.add(row.id));
    }
    try {
      final undo = await db.setAisle(g.id, aisle);
      if (mounted) showUndo(context, (text: '${g.name} steht jetzt bei ${aisleNames[aisle]}.', undo: undo));
    } catch (e) {
      logCause('Gang nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _price(Grocery g) async {
    final done = await showModalBottomSheet<Done>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => _PriceSheet(db: db, grocery: g, shop: _shop, prices: _prices),
    );
    if (done != null && mounted) showUndo(context, done);
  }

  Future<void> _elsewhere() async {
    final shop = await askShop(context, db, here: _shop);
    if (shop == null || !mounted || shop.id == _shop.id) return;
    setState(() {
      _shop = shop;
      _missing.clear();
    });
    await _load(tidy: true);
  }

  Future<void> _sort() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => AisleOrderScreen(db: db, shop: _shop),
    ),
  );

  Future<void> _answer(BetterOrder better, {required bool sort}) async {
    // ein Doppeltipp merkte sich fürs Rückgängig schon die neue Reihenfolge
    if (_answering) return;
    _answering = true;
    try {
      if (sort) {
        final undo = await db.sortAisles(_shop.id, better.order);
        if (mounted) showUndo(context, (text: 'Neue Reihenfolge für ${_shop.name}.', undo: undo));
      } else {
        await db.keepOrder(_shop.id, better.swap);
      }
      await _load();
    } catch (e) {
      logCause('Reihenfolge nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _answering = false;
    }
  }

  Future<void> _finish(int bought) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await db.leaveShop(_shop.id, DateTime.now());
      if (mounted) closeRoute<ShopTrip>(context, (bought: bought, more: false));
    } catch (e) {
      logCause('Einkauf nicht beendet', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sides = sideInset(context);
    final list = _list;
    if (list == null) {
      return Scaffold(
        appBar: AppBar(title: Text(_shop.name)),
        body: _failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null,
      );
    }
    final view = shopView(
      list,
      ideas: _ideas!,
      order: aislesOf(_shop),
      since: _shop.usedAt!,
      cart: _cart,
      missing: _missing,
    );
    final nothing = view.aisles.isEmpty && view.cart.isEmpty;
    return Scaffold(
      appBar: AppBar(title: Text(_shop.name)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 24) + sides,
        children: [
          if (nothing) _nothing() else if (_better case final better?) _question(better),
          for (final (:aisle, :rows) in view.aisles) _aisle(aisle, rows, here: aisle == view.at),
          if (view.cart.isNotEmpty) ...[
            _heading('Im Wagen', Palette.of(context).inkSoft),
            for (final (row, g) in view.cart) _row(row, g),
          ],
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Wrap(
              children: [
                if (!nothing)
                  TextButton.icon(
                    onPressed: _sort,
                    icon: Icon(Icons.sort_rounded, size: iconSize(context)),
                    label: const Text('Gänge sortieren'),
                  ),
                TextButton.icon(
                  onPressed: _elsewhere,
                  icon: Icon(Icons.storefront_rounded, size: iconSize(context)),
                  label: const Text('Anderer Laden'),
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: nothing ? null : _foot(view, sides),
    );
  }

  Widget _nothing() => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SoftNote('Auf der Liste steht nichts.'),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: () => Navigator.pop<ShopTrip>(context, (bought: 0, more: true)),
          icon: Icon(Icons.add_rounded, size: iconSize(context)),
          label: const Text('Etwas dazuschreiben'),
        ),
      ],
    ),
  );

  Widget _question(BetterOrder better) => Panel(
    due: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(better.text, style: cardTitle(context)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => _answer(better, sort: true),
              icon: Icon(Icons.sort_rounded, size: iconSize(context)),
              label: const Text('So sortieren'),
            ),
            TextButton.icon(
              onPressed: () => _answer(better, sort: false),
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Nein danke'),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _foot(ShopView view, EdgeInsets sides) => SafeArea(
    left: false,
    right: false,
    minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
    child: Padding(
      padding: sides,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              view.open > 0
                  ? 'Noch ${things(view.open)}'
                  : _missing.isEmpty
                  ? 'Alles im Wagen.'
                  : view.ticked == 0
                  ? 'Hier ist nichts mehr offen.'
                  : 'Alles andere ist im Wagen.',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            _sum(view),
            style: Theme.of(context).textTheme.bodyLarge!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: () => _finish(view.ticked),
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(56)),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: const Text('Fertig'),
          ),
        ],
      ),
    ),
  );

  String _sum(ShopView view) {
    final rows = [for (final a in view.aisles) ...a.rows, ...view.cart];
    final inCart = [
      for (final (row, g) in rows)
        if (row.doneAt != null)
          CartLine(
            cents: priceOf(_prices, g.id, _shop)?.cents,
            packs: packsOf(amount: row.amount, unit: row.unit),
          ),
    ];
    return cartText(
      cartTotal(lines: inCart),
      things: inCart.length,
      priced: rows.any((r) => priceOf(_prices, r.$2.id, _shop) != null),
    );
  }

  Widget _heading(String text, Color color, {bool here = false}) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
    child: Semantics(
      header: true,
      child: Row(
        children: [
          Flexible(
            child: Text(text, style: Theme.of(context).textTheme.labelLarge!.copyWith(color: color)),
          ),
          if (here) ...[
            const SizedBox(width: 4),
            // nicht höher als die Schrift, sonst rutschten die Zeilen darunter
            Icon(Icons.place_rounded, size: iconSize(context, 16), color: color, semanticLabel: 'hier geht es weiter'),
          ],
        ],
      ),
    ),
  );

  // hell und mit Zeichen steht der oberste Gang, in dem noch etwas fehlt
  Widget _aisle(Aisle aisle, List<ShopRow> rows, {required bool here}) {
    final p = Palette.of(context);
    return Padding(
      key: ValueKey(aisle),
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: here ? p.chip : p.ground,
        borderRadius: panelRadius,
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _heading(aisleNames[aisle]!, here ? p.ink : p.inkSoft, here: here),
            for (final (row, g) in rows) ...[
              _row(row, g),
              if (!roomForSymbol(context))
                for (final one in _offersOf(row))
                  Padding(padding: const EdgeInsets.fromLTRB(12, 0, 12, 8), child: _offer(one, g)),
            ],
          ],
        ),
      ),
    );
  }

  // nach dem Haken bleibt es stehen, sonst rutschten die Zeilen darunter
  List<ThingOffer> _offersOf(ShopItem row) {
    final gone = _cart.contains(row.id) || row.doneAt == null && _missing.contains(row.id);
    return gone ? const [] : _offers[row.id] ?? const [];
  }

  Widget _row(ShopItem row, Grocery g) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final done = row.doneAt != null;
    final missing = !done && _missing.contains(row.id);
    final amount = amountText(row.amount, row.unit);
    final meta = [if (amount.isNotEmpty) amount, if (missing) 'gibt es hier nicht'].join(' · ');
    final shared = _shared.contains(row.id);
    final spoken = [
      g.name,
      if (amount.isNotEmpty) amount,
      if (shared) 'gemeinsam',
      if (missing) 'gibt es hier nicht',
    ].join(', ');
    return Semantics(
      key: ValueKey(row.id),
      container: true,
      explicitChildNodes: true,
      child: InkWell(
        excludeFromSemantics: true,
        onTap: () => _tick(row, g),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // der Ring daneben sagt alles in einem
                      ExcludeSemantics(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              g.name,
                              style: cardTitle(context).copyWith(
                                color: done || missing ? p.inkSoft : null,
                                decoration: done ? TextDecoration.lineThrough : null,
                                decorationColor: p.inkSoft,
                              ),
                            ),
                            if (meta.isNotEmpty) Text(meta, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
                            if (shared) const SharedMark(),
                          ],
                        ),
                      ),
                      if (roomForSymbol(context))
                        for (final one in _offersOf(row)) _offer(one, g),
                      if (!missing) _priceButton(row, g),
                    ],
                  ),
                ),
                // TalkBack liest den Haken zuerst
                Semantics(
                  container: true,
                  sortKey: const OrdinalSortKey(1),
                  child: IconButton(
                    tooltip: 'Mehr zu ${g.name}',
                    onPressed: () => _more(row, g),
                    icon: Icon(Icons.more_vert_rounded, size: iconSize(context, 20), color: p.inkSoft),
                  ),
                ),
                Semantics(
                  container: true,
                  sortKey: const OrdinalSortKey(0),
                  child: CheckRing(
                    done: done,
                    label: done ? '$spoken, abgehakt. Zurücknehmen' : '$spoken abhaken',
                    onTap: () => _tick(row, g),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _offer(ThingOffer one, Grocery g) => Semantics(
    container: true,
    sortKey: const OrdinalSortKey(0.4),
    child: Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Text(
        hereText(one),
        semanticsLabel: '${g.name}, im ${hereText(one, spoken: true)}',
        style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
      ),
    ),
  );

  Widget _priceButton(ShopItem row, Grocery g) {
    final p = Palette.of(context);
    final price = priceOf(_prices, g.id, _shop);
    final (word, spoken) = switch (price) {
      null => ('Preis eintragen', 'Preis von ${g.name} eintragen'),
      ShelfPriceAt(:final cents, :final here) => (
        [
          euros(cents),
          if (packsOf(amount: row.amount, unit: row.unit) > 1) 'je Packung',
          if (!here) fromShop(_prices, price),
        ].join(' '),
        'Preis von ${g.name}: ${spokenEuros(cents)}${here ? '' : ' ${fromShop(_prices, price)}'}, ändern',
      ),
    };
    return Semantics(
      container: true,
      sortKey: const OrdinalSortKey(0.5),
      child: TextButton.icon(
        onPressed: () => _price(g),
        style: TextButton.styleFrom(
          foregroundColor: p.inkSoft,
          textStyle: Theme.of(context).textTheme.labelSmall,
          padding: const EdgeInsets.only(right: 12),
          alignment: Alignment.centerLeft,
          shape: const RoundedRectangleBorder(borderRadius: cardRadius),
        ),
        iconAlignment: IconAlignment.end,
        icon: Icon(Icons.edit_rounded, size: iconSize(context, 16)),
        label: Text(word, semanticsLabel: spoken),
      ),
    );
  }
}

// ohne Gang geht es um „Gibt es hier nicht“
typedef _Wish = ({Aisle? aisle});

class _MoreSheet extends StatelessWidget {
  const _MoreSheet({
    required this.name,
    required this.aisle,
    required this.order,
    required this.missing,
    required this.done,
  });

  final String name;
  final Aisle aisle;
  final List<Aisle> order;
  final bool missing;
  final bool done;

  @override
  Widget build(BuildContext context) => FormSheet(
    foot: done
        ? const SizedBox.shrink()
        : OutlinedButton.icon(
            onPressed: () => Navigator.pop<_Wish>(context, (aisle: null)),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(missing ? Icons.undo_rounded : Icons.remove_circle_outline_rounded, size: iconSize(context)),
            label: Text(missing ? 'Gibt es hier doch' : 'Gibt es hier nicht'),
          ),
    children: [
      Semantics(header: true, child: Text(name, style: Theme.of(context).textTheme.headlineSmall)),
      const Heading('Anderer Gang'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final a in order)
            PickChip(
              aisleNames[a]!,
              selected: a == aisle,
              onSelected: (_) => Navigator.pop<_Wish?>(context, a == aisle ? null : (aisle: a)),
            ),
        ],
      ),
    ],
  );
}

class _PriceSheet extends StatefulWidget {
  const _PriceSheet({required this.db, required this.grocery, required this.shop, required this.prices});

  final AppDb db;
  final Grocery grocery;
  final Shop shop;
  final KnownPrices prices;

  @override
  State<_PriceSheet> createState() => _PriceSheetState();
}

class _PriceSheetState extends State<_PriceSheet> with Saving {
  late final _known = priceOf(widget.prices, widget.grocery.id, widget.shop);
  late final _before = switch (_known) {
    ShelfPriceAt(:final cents, here: true) => amountOf(cents),
    _ => '',
  };
  late final _typed = TextEditingController(text: _before);
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _typed.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  int? get _cents => switch (giftPrice(text: _typed.text)) {
    0 => null,
    final cents => cents,
  };

  Future<void> _save() async {
    final cents = _cents;
    if (cents == null) return setState(() => _tried = true);
    final Grocery(:id, :name) = widget.grocery;
    await save(
      'Preis',
      () async => (text: '$name: ${euros(cents)}', undo: await widget.db.notePrice(id, widget.shop.id, cents)),
    );
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _typed.text != _before,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      word: 'Speichern',
      missing: _tried && _cents == null ? 'Schreib den Preis so: 1,89' : null,
      onPressed: _save,
    ),
    children: [
      Semantics(header: true, child: Text(widget.grocery.name, style: Theme.of(context).textTheme.headlineSmall)),
      const Heading('Preis für eine Packung'),
      AmountField(label: 'Preis für eine Packung', text: _typed, autofocus: true, onDone: _save),
      if (_known case final price? when !price.here) ...[
        const SizedBox(height: 8),
        Text(
          '${euros(price.cents)} ${fromShop(widget.prices, price)}.',
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
        ),
      ],
    ],
  );
}
