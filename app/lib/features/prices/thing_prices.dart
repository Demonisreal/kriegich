import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/flyers.dart';
import '../../data/money.dart' show Undo;
import '../../data/prices.dart';
import '../../src/rust/api/flyer.dart' show FlyerOffer;
import '../../src/rust/api/prices.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart' show Done, showDone;
import '../purchases/receipt_parts.dart' show lineName;
import '../purchases/receipt_screen.dart';
import 'offers.dart';
import 'price_sheet.dart';
import 'prices.dart';

const _shown = 10;

// womit das Blatt zugeht: ein Bon zum Öffnen, ohne ihn „Preis eintragen“
typedef ThingNext = ({String? bill});

typedef _Buy = ({String id, String shop, Sight sight, String? bill, String name});

// das Blatt und was Mika darin wählt
Future<void> openThing(BuildContext context, AppDb db, Grocery food, {DateTime Function() now = DateTime.now}) async {
  final next = await showPriceSheet<ThingNext>(context, ThingPrices(db: db, food: food, now: now));
  if (next == null || !context.mounted) return;
  if (next.bill case final bill?) return openReceipt(context, db, bill, now: now);
  final done = await showPriceSheet<Done>(context, PriceSheet(db: db, food: food.name));
  if (done != null && context.mounted) showDone(context, done);
}

class ThingPrices extends StatefulWidget {
  const ThingPrices({super.key, required this.db, required this.food, this.now = DateTime.now});

  final AppDb db;
  final Grocery food;
  final DateTime Function() now;

  @override
  State<ThingPrices> createState() => _ThingPricesState();
}

class _ThingPricesState extends State<ThingPrices> {
  PriceBook? _book;
  // je Laden, was die Sache dort kostet
  Map<String, List<UsualPrice>> _usual = const {};
  // Preise vom Regal sind danach gelöscht und stehen nur noch da, solange das Blatt offen ist
  final _gone = <String, (_Buy, Undo)>{};
  Offers? _known;
  List<ThingOffer> _offers = const [];
  List<ThingOffer> _refused = const [];
  // was vor „Passt nicht“ galt, solange das Blatt offen ist
  final _before = <FlyerOffer, Undo>{};
  // aufgeklappte Läden, true zeigt auch die älteren Käufe
  final _open = <String, bool>{};
  bool _busy = false;
  bool _unread = false;
  bool _failed = false;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final (book, known) = await db.transaction(
        () async => (await db.priceBook(), await loadOffers(db, widget.now())),
      );
      if (!mounted) return;
      final id = widget.food.id;
      final sights = [...book.sights.where((s) => s.groceryId == id)];
      setState(() {
        _book = book;
        _known = known;
        _offers = known == null ? const [] : offersOf(known, widget.food);
        _refused = known == null ? const [] : offersOf(known, widget.food, no: true);
        _usual = {
          for (final shop in {for (final s in sights) s.shop})
            shop: usualPrices(sights: sights, groceryId: id, shop: shop, today: book.day),
        };
        _unread = false;
      });
    } catch (e) {
      logCause('Preise der Sache nicht geladen', e);
      if (mounted) setState(() => _unread = true);
    }
  }

  Future<void> _write(Future<void> Function() change) async {
    if (_busy) return;
    _busy = true;
    try {
      await change();
      _failed = false;
    } catch (e) {
      logCause('Preis nicht geändert', e);
      _failed = true;
    }
    await _load();
    _busy = false;
  }

  void _reject(_Buy buy) => _write(() async {
    final undo = await db.rejectPrice(_book!, buy.sight);
    if (buy.bill == null) _gone[buy.id] = (buy, undo);
  });

  void _back(_Buy buy) => _write(() async {
    if (lineOf(_book!, buy.sight) case final line?) return db.setWrong(line, false);
    await _gone[buy.id]!.$2();
    _gone.remove(buy.id);
  });

  void _misfit(ThingOffer one) => _write(() async {
    _before[one.offer] = await db.answerFit(widget.food.id, one.offer, fits: false);
  });

  void _refit(FlyerOffer offer) => _write(() async {
    final before = _before[offer];
    await (before == null ? db.forgetFit(widget.food.id, offer) : before());
    _before.remove(offer);
  });

  List<_Buy> _buys(PriceBook book) => [
    for (final s in book.sights.followedBy(book.rejected))
      if (s.groceryId == widget.food.id)
        switch (lineOf(book, s)) {
          null => (id: book.shelf[s.typed!].id, shop: s.shop, sight: s, bill: null, name: 'Selbst eingetragen'),
          final line => (
            id: line.id,
            shop: s.shop,
            sight: s,
            bill: line.receiptId,
            name: lineName(line.raw, line.cents),
          ),
        },
    for (final (buy, _) in _gone.values) buy,
  ]..sort((a, b) => a.sight.day != b.sight.day ? b.sight.day.compareTo(a.sight.day) : a.id.compareTo(b.id));

  @override
  Widget build(BuildContext context) {
    final book = _book;
    final type = Theme.of(context).textTheme;
    final buys = book == null ? const <_Buy>[] : _buys(book);
    final shops = {for (final b in buys) b.shop}.toList()..sort();
    return FormSheet(
      failed: _failed,
      foot: OutlinedButton.icon(
        onPressed: () => Navigator.pop<ThingNext>(context, (bill: null)),
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.add_rounded, size: iconSize(context)),
        label: const Text('Preis eintragen'),
      ),
      children: [
        Semantics(header: true, child: Text(widget.food.name, style: type.headlineSmall)),
        const SizedBox(height: 8),
        if (_unread)
          Text('Das ließ sich gerade nicht laden.', style: type.bodyLarge)
        else if (book != null && shops.isEmpty)
          Text('Was das kostet, weiß ich noch nicht.', style: type.bodyLarge),
        if (_known case final known? when _offers.isNotEmpty) ..._flyers(known),
        if (book != null)
          for (final shop in shops) _shop(book, shop, [...buys.where((b) => b.shop == shop)]),
        if (_known case final known? when _refused.isNotEmpty) ...[
          const Heading('Passt nicht', padding: EdgeInsets.only(top: 20)),
          for (final one in _refused) _offer(known, one, gone: true),
        ],
      ],
    );
  }

  List<Widget> _flyers(Offers known) => [
    const Heading('Angebote', padding: EdgeInsets.only(top: 12)),
    for (final one in _offers) _offer(known, one),
    if (_usual.isNotEmpty) const Heading('Was es sonst kostet', padding: EdgeInsets.only(top: 20)),
  ];

  Widget _offer(Offers known, ThingOffer one, {bool gone = false}) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (:offer, flyer: _, days: _, :worth) = one;
    final day = known.book.day;
    final soft = type.bodyMedium!.copyWith(color: p.inkSoft);
    final struck = gone
        ? TextStyle(color: p.inkSoft, decoration: TextDecoration.lineThrough, decorationColor: p.inkSoft)
        : null;
    final pack = packText(offer);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(offer.raw, style: type.titleMedium!.merge(struck)),
                Text(
                  whereText(one, day),
                  semanticsLabel: '${whereText(one, day, spoken: true)}${gone ? ', passt nicht' : ''}',
                  style: type.bodyLarge!.merge(struck),
                ),
                if (!gone) ...[
                  if (pack.isNotEmpty) Text(pack, style: soft),
                  if (offer.cardCents != null)
                    Text(
                      '${offer.cents == null ? 'Diesen' : 'Den kleineren'} Preis gibt es nur mit App, Karte oder Coupon.',
                      style: soft,
                    ),
                  Text(
                    worthText(known.prices, worth) ?? unsureText(worth),
                    semanticsLabel: worthText(known.prices, worth, spoken: true),
                    style: soft,
                  ),
                ],
              ],
            ),
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: gone
                ? TextButton.icon(
                    onPressed: () => _refit(offer),
                    icon: Icon(Icons.undo_rounded, size: iconSize(context)),
                    label: Text('Rückgängig', semanticsLabel: 'Rückgängig, ${offer.raw} passt nicht'),
                  )
                : TextButton.icon(
                    onPressed: () => _misfit(one),
                    icon: Icon(Icons.close_rounded, size: iconSize(context)),
                    label: Text('Passt nicht', semanticsLabel: 'Passt nicht, ${offer.raw}'),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _shop(PriceBook book, String shop, List<_Buy> buys) {
    final prices = _usual[shop] ?? const <UsualPrice>[];
    final open = _open.containsKey(shop);
    final all = _open[shop] ?? false;
    final name = shopOf(book, shop);
    return Padding(
      key: ValueKey(shop),
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (prices.isEmpty) Text('$name: weiß ich noch nicht.', style: Theme.of(context).textTheme.titleMedium),
          for (final p in prices.take(open ? prices.length : 1)) _price(book, p),
          Transform.translate(
            // bündig mit dem Text darüber
            offset: const Offset(-12, 0),
            child: Semantics(
              expanded: open,
              child: TextButton.icon(
                onPressed: () => setState(() => open ? _open.remove(shop) : _open[shop] = false),
                icon: Icon(open ? Icons.expand_less_rounded : Icons.more_horiz_rounded, size: iconSize(context)),
                label: Text(open ? 'Weniger' : 'Mehr', semanticsLabel: '${open ? 'Weniger' : 'Mehr'} zu $name'),
              ),
            ),
          ),
          if (open) ...[
            const Heading('Einzelne Käufe', padding: EdgeInsets.only(top: 4, bottom: 4)),
            for (final b in buys.take(all ? buys.length : _shown)) _buy(book, b),
            if (!all && buys.length > _shown)
              OutlinedButton.icon(
                onPressed: () => setState(() => _open[shop] = true),
                icon: Icon(Icons.expand_more_rounded, size: iconSize(context)),
                label: const Text('Ältere Käufe'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _price(PriceBook book, UsualPrice price) {
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(usualText(book, price), style: type.titleMedium),
            Text(lastText(book, price), style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft)),
          ],
        ),
      ),
    );
  }

  Widget _buy(PriceBook book, _Buy buy) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final gone = _gone.containsKey(buy.id) || (lineOf(book, buy.sight)?.wrong ?? false);
    final day = nearDay(buy.sight.day, book.day);
    final struck = gone
        ? TextStyle(color: p.inkSoft, decoration: TextDecoration.lineThrough, decorationColor: p.inkSoft)
        : null;
    return Padding(
      key: ValueKey(buy.id),
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$day, ${euros(buy.sight.cents)}${perKilo(buy.sight.pack)}',
                  semanticsLabel: gone ? '$day, ${spokenEuros(buy.sight.cents)}, zählt nicht mehr' : null,
                  style: type.bodyLarge!.merge(struck),
                ),
                Text(buy.name, style: type.bodySmall!.copyWith(color: p.inkSoft).merge(struck)),
              ],
            ),
          ),
          Transform.translate(
            offset: const Offset(-12, 0),
            child: Wrap(
              children: [
                if (gone)
                  TextButton.icon(
                    onPressed: () => _back(buy),
                    icon: Icon(Icons.undo_rounded, size: iconSize(context)),
                    label: Text('Rückgängig', semanticsLabel: 'Rückgängig, Preis vom $day zählt wieder'),
                  )
                else
                  TextButton.icon(
                    onPressed: () => _reject(buy),
                    icon: Icon(Icons.close_rounded, size: iconSize(context)),
                    label: Text('Stimmt nicht', semanticsLabel: 'Stimmt nicht, Preis vom $day'),
                  ),
                if (buy.bill case final bill?)
                  TextButton.icon(
                    onPressed: () => Navigator.pop<ThingNext>(context, (bill: bill)),
                    icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
                    label: Text('Zum Bon', semanticsLabel: 'Zum Bon vom $day'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
