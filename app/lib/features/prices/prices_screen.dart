import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../food/food.dart' show foodHeading, foodOff, loadFoodIdeas;
import '../food/in_shop.dart' show shoppingHeading;
import '../food/shopping_screen.dart';
import '../money/money.dart' show Done, showDone;
import '../purchases/receipts_screen.dart';
import '../purchases/send_screen.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import 'flyer_card.dart';
import 'flyer_screen.dart';
import 'list_prices.dart';
import 'offers.dart';
import 'price_sheet.dart';
import 'prices.dart';
import 'thing_prices.dart';

const _changesShown = 3;
const _ideasShown = 8;

class PricesScreen extends StatefulWidget {
  const PricesScreen({super.key, required this.db, this.ai, this.now = DateTime.now});

  final AppDb db;
  // null ohne eigenen Server
  final ReceiptAi? ai;
  final DateTime Function() now;

  @override
  State<PricesScreen> createState() => _PricesScreenState();
}

class _PricesScreenState extends State<PricesScreen> {
  final _typed = TextEditingController();
  PricesPage? _page;
  OffersCard? _offers;
  bool _signedIn = false;
  bool _failed = false;
  bool _opening = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _typed.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    _typed.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final signedIn = await widget.ai?.account.signedIn() ?? false;
      final page = await pricesPage(db);
      final offers = pricesShown(page.prefs) ? await _loadOffers() : null;
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _offers = offers;
        _signedIn = signedIn;
        _failed = false;
      });
    } catch (e) {
      logCause('Preise nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // scheitert es, stehen die Preise trotzdem da
  Future<OffersCard?> _loadOffers() async {
    try {
      return await offersCard(db, widget.now());
    } catch (e) {
      logCause('Angebote nicht geladen', e);
      return null;
    }
  }

  // ein zweiter Tipp öffnete sonst dasselbe noch einmal
  Future<void> _go(Future<void> Function() show) async {
    if (_opening) return;
    _opening = true;
    try {
      await show();
    } finally {
      _opening = false;
    }
    if (mounted) await _load();
  }

  Future<void> _sheet(Widget sheet) async {
    final done = await showPriceSheet<Done>(context, sheet);
    if (done != null && mounted) showDone(context, done);
  }

  void _thing(Grocery food) => _go(() async {
    FocusScope.of(context).unfocus();
    await openThing(context, db, food, now: widget.now);
  });

  void _enter(PricesPage page) => _go(() async {
    final often = [for (final g in page.often) g.name];
    final ideas = often.isEmpty ? (await loadFoodIdeas()).food : often;
    if (mounted) await _sheet(PriceSheet(db: db, ideas: [...ideas.take(_ideasShown)]));
  });

  void _shopping() => _go(
    () => Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ShoppingScreen(db: db, ai: widget.ai),
      ),
    ),
  );

  Future<void> _switch(SettingsCompanion area) async {
    try {
      await db.savePrefs(area);
      await _load();
    } catch (e) {
      logCause('Preise nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final on = page == null || pricesShown(page.prefs);
    // sonst käme man an „Rückgängig“ nicht mehr heran
    final empty = page != null && page.book.sights.isEmpty && page.book.rejected.isEmpty;
    return SectionPage(
      title: pricesHeading,
      photo: 'preise',
      line: page == null ? null : (on ? priceCount(page.sized) : 'Aus'),
      children: [
        if (page == null && _failed) LoadFailed(onRetry: _load),
        if (page != null && !on) _off(page.prefs),
        if (page != null && on && empty) _empty(page),
        if (on) ?_flyers(),
        if (page != null && on && !empty) ...[
          _list(page),
          if (page.changes.any((c) => page.names.containsKey(c.groceryId))) _changed(page),
        ],
        if (on && !empty && !(page == null && _failed)) _lookUp(page),
      ],
    );
  }

  Widget? _flyers() {
    final offers = _offers;
    if (offers == null || !_signedIn && offers.flyers.isEmpty && offers.waiting.isEmpty) return null;
    return FlyerCard(
      key: const ValueKey('angebote'),
      db: db,
      offers: offers,
      onRead: _signedIn ? () => _go(() => openFlyer(context, db, widget.ai!.account, now: widget.now)) : null,
      onLook: (id) => _go(() async {
        final flyer = offers.waiting.firstWhere((waiting) => waiting.id == id);
        await openWaitingFlyer(context, db, flyer, now: widget.now);
      }),
    );
  }

  Widget _off(Setting prefs) => prefs.foodOn
      ? AreaRow(
          name: pricesHeading,
          off: pricesOff,
          on: false,
          onChanged: (on) => _switch(SettingsCompanion(pricesOn: Value(on))),
        )
      : AreaRow(
          name: foodHeading,
          off: foodOff,
          on: false,
          onChanged: (on) => _switch(SettingsCompanion(foodOn: Value(on))),
        );

  Widget _empty(PricesPage page) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SoftNote(page.billed ? noBillPrices : noPrices),
      if (page.nameless) const SoftNote(namelessBills),
      if (page.uneven) const SoftNote(unevenBills),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (widget.ai case final ai? when _signedIn && page.prefs.receiptsOn)
              FilledButton.icon(
                onPressed: () => _go(() => openSend(context, db, ai, now: widget.now)),
                icon: Icon(Icons.photo_camera_rounded, size: iconSize(context)),
                label: const Text('Bon einlesen'),
              ),
            if (page.nameless)
              OutlinedButton.icon(
                onPressed: () => _go(() => openReceipts(context, db, now: widget.now)),
                icon: Icon(Icons.receipt_long_rounded, size: iconSize(context)),
                label: const Text('Zu den Bons'),
              ),
            OutlinedButton.icon(
              onPressed: () => _enter(page),
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Preis eintragen'),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _list(PricesPage page) {
    final type = Theme.of(context).textTheme;
    final list = page.list;
    if (list == null) {
      return SectionCard(
        heading: 'Deine Liste',
        children: [Text('Das ließ sich gerade nicht ausrechnen.', style: type.bodyLarge)],
      );
    }
    final note = listNote(page.book, list.all);
    return SectionCard(
      heading: 'Deine Liste',
      children: [
        if (note != null) Text(note, style: type.bodyLarge),
        if (list.all.of == 0)
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _shopping,
              icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
              label: const Text('Zur $shoppingHeading'),
            ),
          ),
        if (note == null)
          for (final vs in list.all.others)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: MergeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(versusText(page.book, list.all, vs), style: type.bodyLarge),
                    for (final s in list.second)
                      if (s.shop == vs.shop)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            secondText(s, page.names),
                            style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
                          ),
                        ),
                  ],
                ),
              ),
            ),
        if (oneShopDo(list)) Text('Ein Laden reicht.', style: type.titleMedium),
        if (note == null) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _go(() => _sheet(ListPricesSheet(book: page.book, names: page.names, list: list))),
              icon: Icon(Icons.list_rounded, size: iconSize(context)),
              label: const Text('Alle Sachen ansehen'),
            ),
          ),
          _second(page.prefs.secondShopCents),
        ],
      ],
    );
  }

  Widget _second(int cents) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => _go(() => _sheet(SecondShopSheet(db: db, cents: cents))),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(secondHeading, style: type.bodyLarge),
                      Text(secondWorth(cents), style: type.bodyMedium!.copyWith(color: soft)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, color: soft),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _changed(PricesPage page) {
    final type = Theme.of(context).textTheme;
    final known = page.changes.where((c) => page.names.containsKey(c.groceryId));
    return SectionCard(
      heading: 'Hat sich geändert',
      children: [
        for (final (:text, :spoken, :dearer) in known.take(_changesShown).map((c) => changeText(page, c)))
          Semantics(
            container: true,
            label: spoken,
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(text, style: type.bodyLarge),
                  Row(
                    children: [
                      Icon(
                        dearer ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded,
                        size: iconSize(context, 18),
                      ),
                      const SizedBox(width: 4),
                      Text(dearer ? 'teurer' : 'günstiger', style: type.titleSmall),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _lookUp(PricesPage? page) {
    final type = Theme.of(context).textTheme;
    final typing = _typed.text.trim().isNotEmpty;
    final foods = page == null ? const <Grocery>[] : (typing ? lookUp(page.foods, _typed.text) : page.often);
    return SectionCard(
      key: const ValueKey('nachschlagen'),
      heading: 'Nachschlagen',
      children: [
        Semantics(
          label: 'Sache suchen',
          child: TextField(
            controller: _typed,
            maxLength: 40,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hint: const SilentHint('Sache suchen'),
              counterText: '',
              prefixIcon: Icon(Icons.search_rounded, size: iconSize(context)),
            ),
          ),
        ),
        if (typing && page != null && foods.isEmpty)
          Semantics(liveRegion: true, child: Text('Das kenne ich noch nicht.', style: type.bodyLarge)),
        if (foods.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final g in foods)
                MarkedChip(Icons.sell_rounded, g.name, key: ValueKey(g.id), onPressed: () => _thing(g)),
            ],
          ),
        if (page != null && page.sized.all > 0) _sized(page),
      ],
    );
  }

  Widget _sized(PricesPage page) => Text(
    sizedText(page.sized),
    style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
  );
}
