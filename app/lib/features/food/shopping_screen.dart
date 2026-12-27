import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/never.dart';
import '../../data/old_names.dart';
import '../../data/purchases.dart';
import '../../data/receipt_photos.dart';
import '../../data/receipts.dart';
import '../../pair/ledger.dart';
import '../../pair/together.dart' show PairTrouble;
import '../../src/rust/api/food.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/money.dart' show Done;
import '../pair/pair.dart' show onlyHere, sharedOrder;
import '../pair/pair_note.dart';
import '../pair/pair_scope.dart';
import '../pair/pair_screen.dart';
import '../prices/offers.dart';
import '../prices/flyer_screen.dart' show flyerWord, openFlyer;
import '../prices/prices.dart';
import '../prices/prices_screen.dart';
import '../prices/thing_prices.dart';
import '../purchases/purchases.dart';
import '../purchases/receipts_screen.dart';
import '../purchases/send_screen.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../today/track.dart';
import 'food.dart';
import 'in_shop.dart';
import 'in_shop_screen.dart';
import 'share_list.dart';

// so viele aus den Käufen stehen vor den Vorschlägen
const _oftenBought = 8;

class ShoppingScreen extends StatefulWidget {
  const ShoppingScreen({super.key, required this.db, this.ai, this.now = DateTime.now});

  final AppDb db;
  // null ohne eigenen Server
  final ReceiptAi? ai;
  final DateTime Function() now;

  @override
  State<ShoppingScreen> createState() => _ShoppingScreenState();
}

class _ShoppingScreenState extends State<ShoppingScreen> {
  final _more = TextEditingController();
  final _field = FocusNode();
  List<(ShopItem, Grocery)>? _list;
  // was schon einmal auf der Liste stand
  List<Grocery> _known = const [];
  // vom ersten Laden, sonst tauschten die Chips nach jedem Haken die Plätze
  List<String>? _bought;
  List<String>? _offer;
  int _drafts = 0;
  List<WaitingDraft> _waiting = const [];
  bool _signedIn = false;
  bool _foodOn = true;
  bool _shopOn = false;
  bool _scanOn = false;
  bool _flyersOn = false;
  // der Vergleich in einem Satz, null ohne günstigeren Laden
  String? _prices;
  Offers? _flyers;
  // je Zeile das Angebot, das darunter steht
  Map<String, ThingOffer> _offers = const {};
  int _packs = 1;
  FoodIdeas? _ideas;
  bool _failed = false;
  bool _leaving = false;
  // eben mit „Fertig“ aus dem Laden, dann liegt der Bon noch in der Hand
  int _justBought = 0;
  int _loads = 0;
  // die nächste Zeile rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final _scope = PairScope.maybeOf(context);
  StreamSubscription<void>? _pairs;
  PairRow? _pair;
  bool _pairOn = true;
  // Zeilen, die auf beiden Handys stehen
  Set<String> _shared = const {};
  (PairTrouble?, bool, bool, bool)? _note;
  // Abgehaktes von gestern soll nach der Rückkehr weg sein
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.foodChanges.listen((_) => _load());
    _pairs = _scope?.together.ledger.changes.listen((_) => _load());
    _scope?.together.addListener(_noted);
    _scope?.pace.watch();
    _life = AppLifecycleListener(onResume: _start);
    _more.addListener(() => setState(() => _packs = _more.text.isEmpty ? 1 : _packs));
    _start();
  }

  @override
  void dispose() {
    _changes.cancel();
    _pairs?.cancel();
    _scope?.together.removeListener(_noted);
    _scope?.pace.unwatch();
    _life.dispose();
    _more.dispose();
    _field.dispose();
    super.dispose();
  }

  // der Satz über der Liste rückt alle Zeilen
  void _noted() {
    final now = _scope!.together;
    final note = (now.trouble, now.newer, now.full || now.worn, now.fetched);
    if (note != _note) _taps.blocks('Zu zweit');
    _note = note;
  }

  Future<void> _start() async {
    await db.tidyShots(DateTime.now());
    try {
      await db.listLow();
    } catch (e) {
      logCause('Geht bald leer nicht ausgerechnet', e);
    }
    await _load();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final ideas = _ideas ?? await loadFoodIdeas();
      final bought = _bought ?? await db.foodsToSuggest(await db.mostBought());
      final offer = _offer ?? await db.foodsToSuggest(ideas.food);
      final signedIn = await widget.ai?.account.signedIn() ?? false;
      final ledger = _scope?.together.ledger;
      final (list, groceries, drafts, waiting, prefs, pair, rows) = await db.transaction(
        () async => (
          await db.shoppingList(),
          await db.liveGroceries(),
          await db.openDrafts(),
          await db.waitingDrafts(),
          await db.prefs(),
          await ledger?.pair(),
          await ledger?.rows() ?? const <PairItemRow>[],
        ),
      );
      if (!mounted || mine != _loads) return;
      final shared = {for (final row in rows) ?row.localId};
      // was von drüben kommt oder geht, schiebt die Liste unter dem Finger weg
      if (_list case final was? when !listEquals(sharedOrder(was, _shared), sharedOrder(list, shared))) {
        _taps.blocks('Von drüben');
      }
      setState(() {
        _failed = false;
        _ideas = ideas;
        _bought = bought;
        _offer = offer;
        _list = list;
        _known = groceries;
        _drafts = drafts.length;
        _waiting = waiting;
        _signedIn = signedIn;
        _foodOn = prefs.foodOn;
        _shopOn = prefs.shopOn;
        _scanOn = prefs.receiptsOn;
        _flyersOn = pricesShown(prefs);
        _pair = pair;
        _pairOn = prefs.togetherOn;
        _shared = shared;
      });
      final prices = await _compare(prefs, list);
      final known = await _loadOffers(prefs);
      if (!mounted || mine != _loads) return;
      // die Zeile schiebt die Liste unter dem Finger weg
      if ((prices == null) != (_prices == null)) _taps.blocks('Preise');
      final offers = known == null ? const <String, ThingOffer>{} : listOffers(known, list);
      if (!setEquals({...offers.keys}, {..._offers.keys})) _taps.blocks('Angebote');
      setState(() {
        _prices = prices;
        _flyers = known;
        _offers = offers;
      });
    } catch (e) {
      logCause('Einkaufsliste nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // scheitert der Vergleich, steht die Liste trotzdem da
  Future<String?> _compare(Setting prefs, List<(ShopItem, Grocery)> list) async {
    if (!pricesShown(prefs)) return null;
    try {
      return await shoppingLine(db, list);
    } catch (e) {
      logCause('Preise nicht verglichen', e);
      return null;
    }
  }

  Future<Offers?> _loadOffers(Setting prefs) async {
    if (!pricesShown(prefs)) return null;
    try {
      return await loadOffers(db, widget.now());
    } catch (e) {
      logCause('Angebote nicht geladen', e);
      return null;
    }
  }

  Future<void> _switchFood(bool on) => _switch(SettingsCompanion(foodOn: Value(on)));

  Future<void> _switchShop(bool on) => _switch(SettingsCompanion(shopOn: Value(on)));

  Future<void> _switch(SettingsCompanion area) async {
    try {
      await db.savePrefs(area);
      await _load();
    } catch (e) {
      logCause('Einkaufen nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _put(String line) async {
    _ideas ??= await loadFoodIdeas();
    final IngredientLine(:amount, :unit, :name) = ingredientLine(line: line);
    if (name.isEmpty) return;
    // „2 Klopapier“ sind zwei Packungen, „2 Stück“ bleiben Stück
    final packed = _kindOf(name, unit) == GroceryKind.household && bareCount(countOf(line, name))
        ? FoodUnit.pack
        : unit;
    await _enlist(name, amount: amount, unit: packed);
  }

  bool get _together => _pair?.state == PairState.open;

  Future<void> _enlist(String food, {double? amount, FoodUnit? unit}) async {
    final name = _foodOf(food, unit)?.name ?? food;
    if (_together && _pairOn && _pair!.addShared) return _enlistForBoth(name, amount: amount, unit: unit);
    final undo = await db.putOnList([(name: name, amount: amount, unit: unit, kind: _kindOf(name, unit), line: null)]);
    if (!mounted) return;
    if (undo == null) return snack(context, '$name steht schon auf der Liste.');
    snack(context, 'Auf der Liste: $name', undo: undo);
  }

  Future<void> _enlistForBoth(String name, {double? amount, FoodUnit? unit}) async {
    final added = await _scope!.together.add(name, amount: amount, unit: unit, kind: _kindOf(name, unit));
    if (!mounted) return;
    if (added == null) return snack(context, '$name steht schon auf der Liste.');
    snack(context, added.over ? onlyHere : 'Gemeinsam auf der Liste: $name', undo: added.undo);
  }

  Future<void> _chooseList(bool shared) async {
    try {
      await _scope!.together.change(addShared: shared);
    } catch (e) {
      logCause('Gemeinsam nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _share(ShopItem row, Grocery g, bool shared) => _change(row, () async {
    final together = _scope!.together;
    if (!shared) return (text: 'Nur für dich: ${g.name}', undo: await together.unshare(row.id));
    final sent = await together.share([row.id]);
    if (sent.over > 0) {
      if (mounted) snack(context, onlyHere);
      return null;
    }
    return (text: 'Gemeinsam: ${g.name}', undo: sent.undo);
  }, chosen: true);

  Grocery? _foodOf(String name, FoodUnit? unit) => foodNamed(
    _known,
    name,
    unit,
    open: {
      for (final (row, g) in _list ?? const <(ShopItem, Grocery)>[])
        if (row.doneAt == null) g.id,
    },
  );

  GroceryKind _kindOf(String name, [FoodUnit? unit]) => _foodOf(name, unit)?.kind ?? _ideas!.kindOf(name);

  // wer schon eine Menge tippt, braucht den Stepper nicht
  bool _packable(String name) =>
      _ideas != null &&
      ingredientLine(line: _more.text).amount == null &&
      name.isNotEmpty &&
      _kindOf(name) == GroceryKind.household;

  String _withPacks(String name) => _packs > 1 && _packable(name) ? '$_packs Packungen $name' : name;

  // scheitert es, steht das Getippte wieder im Feld
  Future<void> _putTyped(String line, String typed) async {
    try {
      await _put(line);
    } catch (e) {
      logCause('Nicht auf die Liste gesetzt', e);
      if (!mounted) return;
      if (_more.text.isEmpty) _more.text = typed;
      snack(context, notSaved);
    }
  }

  void _take() {
    final typed = _more.text.trim();
    if (typed.isEmpty) return;
    final line = _withPacks(typed);
    _more.clear();
    unawaited(_putTyped(line, typed));
  }

  // im Blatt rutscht nichts unter den Finger, dort zählt jede Wahl
  Future<void> _change(ShopItem row, Future<Done?> Function() write, {bool chosen = false}) async {
    if (_taps.blocks(row.id) && !chosen) return;
    try {
      final done = await write();
      if (done != null && mounted) showUndo(context, done);
    } catch (e) {
      logCause('Einkaufsliste nicht gespeichert', e);
      _taps.free(row.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _tick(ShopItem row, Grocery g) => _change(row, () async {
    await db.tickItem(row.id, done: row.doneAt == null);
    if (row.doneAt != null) return null;
    return (text: 'Abgehakt: ${g.name}', undo: () => db.tickItem(row.id, done: false));
  });

  Future<void> _remove(ShopItem row, Grocery g) =>
      _change(row, () async => (text: 'Von der Liste: ${g.name}', undo: await db.takeOff(row)));

  Future<void> _amount(ShopItem row, Grocery g) async {
    if (_leaving) return;
    _leaving = true;
    // was ohne Menge dasteht, ist im Haushalt eine Packung
    final unit = row.amount == null && g.kind == GroceryKind.household ? FoodUnit.pack : row.unit;
    try {
      final wish = await showModalBottomSheet<_Wish>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        sheetAnimationStyle: modalMotion(context),
        builder: (_) => _AmountSheet(
          name: g.name,
          amount: row.amount,
          unit: unit,
          // auch mit ausgeschaltetem Bereich lässt sich Gemeinsames zurücknehmen
          shared: _together && (_pairOn || _shared.contains(row.id)) ? _shared.contains(row.id) : null,
        ),
      );
      if (wish == null || !mounted) return;
      if (wish.shared case final shared?) return await _share(row, g, shared);
      final amount = wish.amount;
      if (amount == null || amount == row.amount) return;
      await _change(
        row,
        () async => (text: '${g.name}: ${amountText(amount, unit)}', undo: await db.setAmount(row, amount, unit)),
        chosen: true,
      );
    } finally {
      _leaving = false;
    }
  }

  Set<String> get _open => {
    for (final (row, g) in _list ?? const <(ShopItem, Grocery)>[])
      if (row.doneAt == null) nameKey(name: g.name),
  };

  List<(String, List<String>)> get _often {
    final bought = _bought!.take(_oftenBought).toList();
    bool fresh(String name) => !bought.any((b) => sameFood(b, name));
    return [
      ('Oft gebraucht', [...bought, ..._offer!.take(14).where(fresh)]),
      ('Für den Haushalt', _ideas!.household.where(fresh).toList()),
    ];
  }

  // die Menge davor darf schon dastehen: „2 kart“ findet Kartoffeln
  List<String> _matches() {
    final name = ingredientLine(line: _more.text).name;
    final typed = nameKey(name: name.replaceFirst(tinned, ''));
    final ideas = _ideas;
    if (typed.isEmpty || ideas == null) return const [];
    final canned = name.endsWith(tinned);
    final open = _open;
    final names = {
      for (final n in [for (final g in _known) g.name, ...ideas.food, ...ideas.household]) nameKey(name: n): n,
    };
    final hits = [
      for (final MapEntry(key: key, value: name) in names.entries)
        if (key.contains(typed) && key != typed && !open.contains(key) && (!canned || key.contains('dose'))) name,
    ];
    return (hits..sort((a, b) => _starts(b, typed) - _starts(a, typed))).take(4).toList();
  }

  int _starts(String name, String typed) => nameKey(name: name).startsWith(typed) ? 1 : 0;

  void _takeMatch(String name) {
    final typed = _more.text;
    final count = countOf(typed, ingredientLine(line: typed).name);
    final line = count.isEmpty ? _withPacks(name) : '$count$name';
    _more.clear();
    unawaited(_putTyped(line, typed));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final sides = sideInset(context);
    final list = _list;
    final typing = _more.text.trim().isNotEmpty;
    final matches = _matches();
    final packable = typing && [ingredientLine(line: _more.text).name, ...matches].any(_packable);
    return PopScope(
      // auch ohne Tipp auf das Plus geht Getipptes nicht verloren
      onPopInvokedWithResult: (popped, _) {
        if (popped) _take();
      },
      child: Scaffold(
        appBar: AppBar(title: const Text(shoppingHeading)),
        body: list == null
            ? (_failed ? LoadFailed(padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides, onRetry: _load) : null)
            : CustomScrollView(
                slivers: [
                  if (_scope case final scope?)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0) + sides,
                      sliver: SliverToBoxAdapter(
                        child: PairNote(
                          scope.together,
                          _pairOn ? _pair : null,
                          onAgain: () => _once(() => openPair(context)),
                        ),
                      ),
                    ),
                  if (list.isEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0) + sides,
                      sliver: const SliverToBoxAdapter(child: SoftNote('Die Liste ist leer.')),
                    ),
                  if (_justBought > 0)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 12) + sides,
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              liveRegion: true,
                              child: Text(boughtLine(_justBought), style: Theme.of(context).textTheme.titleMedium),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _send,
                              icon: Icon(Icons.photo_camera_rounded, size: iconSize(context)),
                              label: const Text('Bon einlesen'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_shopOn && list.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20) + sides,
                      sliver: SliverToBoxAdapter(
                        child: FilledButton.icon(
                          onPressed: _inShop,
                          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                          icon: Icon(Icons.shopping_cart_rounded, size: iconSize(context)),
                          label: const Text('Im Laden'),
                        ),
                      ),
                    ),
                  if (_prices case final line? when list.isNotEmpty)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 12) + sides,
                      sliver: SliverToBoxAdapter(child: _priceLine(line)),
                    ),
                  SliverPadding(
                    padding: sides,
                    sliver: SliverList.builder(
                      itemCount: list.length,
                      itemBuilder: (context, i) => _row(list[i].$1, list[i].$2),
                      // Abgehaktes rutscht ans Ende, ohne das verliert TalkBack dabei den Fokus
                      findChildIndexCallback: (key) {
                        final i = list.indexWhere((row) => ValueKey(row.$1.id) == key);
                        return i < 0 ? null : i;
                      },
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0) + sides,
                    sliver: SliverToBoxAdapter(child: Wrap(spacing: 8, runSpacing: 8, children: _extras)),
                  ),
                  if (!typing)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24) + sides,
                      sliver: SliverToBoxAdapter(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final (heading, names) in _often)
                              AddChips(
                                heading: Heading(heading),
                                names: names,
                                have: [
                                  for (final (row, g) in list)
                                    if (row.doneAt == null) g.name,
                                ],
                                onAdd: _enlist,
                              ),
                          ],
                        ),
                      ),
                    ),
                  if (!_foodOn || !_shopOn)
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24) + sides,
                      sliver: SliverToBoxAdapter(
                        child: _foodOn
                            ? AreaRow(name: shopHeading, off: shopOff, on: false, onChanged: _switchShop)
                            : AreaRow(name: foodHeading, off: foodOff, on: false, onChanged: _switchFood),
                      ),
                    ),
                ],
              ),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 8, 16),
            child: Padding(
              padding: sides,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (matches.isNotEmpty) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final name in matches)
                          MarkedChip(Icons.add_rounded, name, onPressed: () => _takeMatch(name)),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (_together && _pairOn) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        PickChip(
                          'Gemeinsam',
                          mark: Icons.group_rounded,
                          selected: _pair!.addShared,
                          onSelected: (_) => _chooseList(true),
                        ),
                        PickChip(
                          'Nur für mich',
                          mark: Icons.person_rounded,
                          selected: !_pair!.addShared,
                          onSelected: (_) => _chooseList(false),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (packable) ...[
                    CountStepper(
                      label: 'Packungen',
                      count: _packs,
                      min: 1,
                      max: 9,
                      text: packsText,
                      lessTip: 'Eine Packung weniger',
                      moreTip: 'Eine Packung mehr',
                      onChanged: (n) => setState(() => _packs = n),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          label: 'Dazu auf die Liste',
                          child: TextField(
                            controller: _more,
                            focusNode: _field,
                            maxLength: 80,
                            textCapitalization: TextCapitalization.sentences,
                            textInputAction: TextInputAction.done,
                            decoration: const InputDecoration(hintText: 'Dazu …', counterText: ''),
                            // die Tastatur bleibt offen, meist kommt gleich das Nächste
                            onEditingComplete: _take,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Auf die Liste',
                        onPressed: typing ? _take : null,
                        icon: Icon(Icons.add_rounded, size: iconSize(context, 24), color: typing ? p.ink : p.inkSoft),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _inShop() async {
    if (_leaving) return;
    _leaving = true;
    // was noch im Feld steht, gehört mit auf den Weg
    _take();
    try {
      final trip = await openInShop(context, db);
      if (!mounted || trip == null) return;
      if (_signedIn && _scanOn) {
        setState(() => _justBought = trip.bought);
      } else if (trip.bought > 0) {
        snack(context, boughtLine(trip.bought));
      }
      if (trip.more) _field.requestFocus();
    } finally {
      _leaving = false;
    }
  }

  // Teilen-Menü und Zwischenablage kommen von Android, ein zweiter Tipp öffnete sie doppelt
  Future<void> _once(Future<void> Function() open) async {
    if (_leaving) return;
    _leaving = true;
    // sonst springt die Tastatur beim Zurückkommen wieder auf
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      await open();
    } finally {
      _leaving = false;
    }
  }

  Future<void> _paste() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) return snack(context, 'Kopier zuerst den Text und komm dann hierher zurück.');
    await takeText(context, db, text);
  }

  List<Widget> get _extras {
    OutlinedButton button(IconData mark, String word, VoidCallback onPressed) => OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(mark, size: iconSize(context)),
      label: Text(word),
    );
    final today = calendarDay(DateTime.now());
    final open = [
      for (final (row, g) in _list!)
        if (row.doneAt == null) (row, g),
    ];
    return [
      if (_drafts > 0) button(Icons.receipt_long_rounded, draftsText(_drafts), _receipts),
      if (widget.ai != null)
        for (final d in _waiting) button(Icons.schedule_rounded, waitingText(d.until, today), () => _send(d.id)),
      if (_signedIn && _scanOn && _justBought == 0) button(Icons.photo_camera_rounded, 'Bon einlesen', _send),
      if (_signedIn && _flyersOn) button(Icons.photo_library_rounded, flyerWord, () => _once(_flyer)),
      if (open.isNotEmpty) button(Icons.share_rounded, 'Liste schicken', () => _once(() => sendList(context, open))),
      button(Icons.content_paste_rounded, 'Text einfügen', () => _once(_paste)),
    ];
  }

  Widget _priceLine(String line) {
    final soft = Palette.of(context).inkSoft;
    return Semantics(
      button: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: _toPrices,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(line, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: soft)),
                ),
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded, color: soft),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _toPrices() async {
    if (_leaving) return;
    _leaving = true;
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => PricesScreen(db: db, ai: widget.ai),
      ),
    );
    _leaving = false;
    await _load();
  }

  Widget _offerLine(ThingOffer one, Grocery g) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (:book, :prices) = _flyers!;
    final worth = worthText(prices, one.worth);
    void open() => _once(() => openThing(context, db, g, now: widget.now));
    return Semantics(
      container: true,
      button: true,
      label: [
        '${g.name}, im Angebot: ${offerText(one, book.day, spoken: true)}',
        ?worthText(prices, one.worth, spoken: true),
      ].join('. '),
      excludeSemantics: true,
      onTap: open,
      child: InkWell(
        onTap: open,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (roomForSymbol(context)) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(Icons.sell_rounded, size: iconSize(context, 16), color: p.inkSoft),
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(offerText(one, book.day), style: type.bodyMedium!.copyWith(color: p.inkSoft)),
                      if (worth != null) Text(worth, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _send([String? draftId]) async {
    await openSend(context, db, widget.ai!, draftId: draftId);
    if (!mounted) return;
    setState(() => _justBought = 0);
    await _load();
  }

  Future<void> _flyer() async {
    await openFlyer(context, db, widget.ai!.account);
    await _load();
  }

  Future<void> _receipts() async {
    await openReceipts(context, db);
    await _load();
  }

  Widget _row(ShopItem row, Grocery g) {
    final p = Palette.of(context);
    final done = row.doneAt != null;
    final amount = amountText(row.amount, row.unit);
    final shared = _together && _shared.contains(row.id);
    final spoken = [g.name, if (amount.isNotEmpty) amount, if (shared) 'gemeinsam'].join(', ');
    final low = row.origin == ShopOrigin.low && !done;
    final offer = done ? null : _offers[row.id];
    // neben Kreuz und Ring brächen lange Namen mitten im Wort
    final wide = !roomForSymbol(context);
    final track = TrackRow(
      area: Area.essen,
      sym: Sym.cart,
      cover: false,
      title: g.name,
      meta: [if (done && amount.isNotEmpty) amount, if (low) lowMeta].join(' · '),
      titleColor: done ? p.inkSoft : null,
      struck: done,
      onTap: () => _tick(row, g),
      under: done
          ? (shared ? const SharedMark() : null)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (offer != null && !wide) _offerLine(offer, g),
                Wrap(
                  spacing: 4,
                  children: [
                    TextButton.icon(
                      onPressed: () => _amount(row, g),
                      style: TextButton.styleFrom(
                        foregroundColor: p.inkSoft,
                        textStyle: Theme.of(context).textTheme.labelSmall,
                        padding: const EdgeInsets.only(top: 2, right: 12),
                        alignment: Alignment.topLeft,
                        shape: const RoundedRectangleBorder(borderRadius: cardRadius),
                      ),
                      iconAlignment: IconAlignment.end,
                      icon: Icon(Icons.edit_rounded, size: iconSize(context, 16)),
                      label: Text(
                        amount.isEmpty ? 'Menge' : amount,
                        semanticsLabel: [if (amount.isNotEmpty) amount, 'Menge von ${g.name} ändern'].join(', '),
                      ),
                    ),
                    if (shared) const SharedMark(),
                  ],
                ),
              ],
            ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '${g.name} von der Liste nehmen',
            onPressed: () => _remove(row, g),
            icon: Icon(Icons.close_rounded, size: iconSize(context, 20), color: p.inkSoft),
          ),
          CheckRing(
            done: done,
            label: done ? '$spoken, abgehakt. Zurücknehmen' : '$spoken abhaken',
            onTap: () => _tick(row, g),
          ),
        ],
      ),
    );
    return Column(
      key: ValueKey(row.id),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        track,
        if (offer != null && wide)
          Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: _offerLine(offer, g)),
        if (low)
          Padding(
            padding: const EdgeInsets.only(left: 8, bottom: 4),
            child: TextButton.icon(
              onPressed: () => _remove(row, g),
              icon: Icon(Icons.inventory_2_rounded, size: iconSize(context)),
              label: Text('Noch genug da', semanticsLabel: '${g.name}: noch genug da'),
            ),
          ),
      ],
    );
  }
}

typedef _Wish = ({double? amount, bool? shared});

class _AmountSheet extends StatefulWidget {
  const _AmountSheet({required this.name, required this.amount, required this.unit, required this.shared});

  final String name;
  final double? amount;
  final FoodUnit? unit;
  // null: mit niemandem verbunden
  final bool? shared;

  @override
  State<_AmountSheet> createState() => _AmountSheetState();
}

class _AmountSheetState extends State<_AmountSheet> {
  late final _steps = amountSteps(widget.amount, widget.unit);
  late int? _at = widget.amount == null ? null : _steps.indexOf(widget.amount!);

  @override
  Widget build(BuildContext context) => FormSheet(
    foot: FilledButton.icon(
      onPressed: () {
        closeRoute<_Wish>(context, (amount: _at == null ? null : _steps[_at!], shared: null));
      },
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: const Text('Fertig'),
    ),
    children: [
      Semantics(header: true, child: Text(widget.name, style: Theme.of(context).textTheme.headlineSmall)),
      const Heading('Menge'),
      CountStepper(
        label: 'Menge',
        count: _at,
        min: 0,
        max: _steps.length - 1,
        text: (n) => amountText(_steps[n], widget.unit),
        emptyText: 'Menge, noch keine eingetragen',
        lessTip: 'Weniger',
        moreTip: 'Mehr',
        onChanged: (n) => setState(() => _at = n),
      ),
      if (widget.shared case final shared?) ...[
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => closeRoute<_Wish>(context, (amount: null, shared: !shared)),
            icon: Icon(shared ? Icons.person_rounded : Icons.group_rounded, size: iconSize(context)),
            label: Text(shared ? 'Nur für mich' : 'Gemeinsam machen'),
          ),
        ),
      ],
    ],
  );
}
