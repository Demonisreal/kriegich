import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/car.dart';
import '../../data/car_tables.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../src/rust/api/car.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/item_editor.dart';
import '../money/money.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import 'about_sheets.dart';
import 'car.dart';
import 'entry_form.dart';
import 'fill_sheet.dart';
import 'job_sheet.dart';

const _shown = 5;
const _notWorked = 'Das ließ sich gerade nicht ausrechnen.';

class CarScreen extends StatefulWidget {
  const CarScreen({super.key, required this.db, this.now = DateTime.now});

  final AppDb db;
  final DateTime Function() now;

  @override
  State<CarScreen> createState() => _CarScreenState();
}

class _CarScreenState extends State<CarScreen> {
  CarPage? _page;
  bool _failed = false;
  int _loads = 0;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  bool _opening = false;
  bool _parts = false;
  bool _all = false;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.carChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final page = await db.carPage(widget.now());
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Auto nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _open(Future<Done?> Function() show) async {
    if (_opening) return;
    _opening = true;
    try {
      final done = await show();
      if (done != null && mounted) showDone(context, done);
    } catch (e) {
      logCause('Auto nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _opening = false;
    }
  }

  void _sheet(Widget sheet) => _open(() => showCarSheet(context, sheet));

  void _item(MoneyItem item, CarPage page) =>
      _open(() => openMoneyItem(context, db, item: item, stand: page.stand, now: widget.now()));

  void _edit(CarLogRow entry, CarPage page) => _open(
    () => entry.kind == CarEntry.fuel
        ? showFillSheet(context, db, page: page, now: widget.now(), before: entry)
        : showJobSheet(context, db, page: page, now: widget.now(), before: entry),
  );

  void _costs(CarPage page) => _open(() async {
    final items = await db.liveMoneyItems();
    if (!mounted) return null;
    final pick = await pickCost(context, items, carId: page.car?.id);
    if (pick == null) return null;
    final carId = (await db.carNow()).id;
    if (pick.item case final item?) {
      return (text: '${item.title} zählt jetzt beim Auto mit.', undo: await db.linkItem(item, carId));
    }
    if (!mounted) return null;
    return openMoneyItem(context, db, stand: page.stand, draft: (title: pick.title!, carId: carId), now: widget.now());
  });

  void _changed(CarTires tires) => _open(() async {
    final winter = tires == CarTires.winter;
    final undo = await db.changeCar(CarsCompanion(winterOn: Value(winter)));
    return (text: '${winter ? 'Winterreifen' : 'Sommerreifen'} sind drauf.', undo: undo);
  });

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(carOn: Value(on)));
    } catch (e) {
      logCause('Auto nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return SectionPage(
      title: carHeading,
      photo: 'auto',
      line: switch (page) {
        null => null,
        _ when !page.prefs.carOn => 'Aus',
        _ when blank(page) => 'Noch nichts eingetragen',
        _ => switch (page.car) {
          CarRow(:final title, :final fuel?) when title.isNotEmpty => '$title, ${fuelNames[fuel]}',
          CarRow(:final title) when title.isNotEmpty => title,
          CarRow(:final fuel?) => fuelNames[fuel],
          _ => page.log.length == 1 ? '1 Eintrag' : '${page.log.length} Einträge',
        },
      },
      children: [
        if (page == null && _failed) LoadFailed(onRetry: _load),
        if (page != null && !page.prefs.carOn) AreaRow(name: carHeading, off: carOff, on: false, onChanged: _switch),
        if (page != null && page.prefs.carOn) ...[
          _buttons(page),
          if (blank(page)) const SoftNote('Noch nichts eingetragen. Die nächste Tankfüllung reicht für den Anfang.'),
          if (page.month == null || page.usage == null) const SoftNote(_notWorked),
          ?_month(page),
          ?_usage(page),
          ?_due(page),
          if (page.log.isNotEmpty) _recent(page),
          _about(page),
          for (final gone in page.gone) _gone(gone, page.day),
        ],
      ],
    );
  }

  Widget _buttons(CarPage page) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 4, 4, 18),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          onPressed: () => _open(() => showFillSheet(context, db, page: page, now: widget.now())),
          icon: Icon(Icons.local_gas_station_rounded, size: iconSize(context)),
          label: const Text('Getankt', semanticsLabel: 'Getankt, eintragen'),
        ),
        OutlinedButton.icon(
          onPressed: () => _open(() => showJobSheet(context, db, page: page, now: widget.now())),
          icon: Icon(Icons.add_rounded, size: iconSize(context)),
          label: const Text('Etwas anderes', semanticsLabel: 'Etwas anderes eintragen'),
        ),
      ],
    ),
  );

  TextStyle get _soft => Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);

  Widget? _month(CarPage page) {
    final month = page.month;
    if (month == null || (month.about == null && month.fixed == 0)) return null;
    final names = {for (final m in page.items) m.id: m.title};
    String whole(int cents) => '${thousands((cents + 50) ~/ 100)}\u00a0€';
    return SectionCard(
      heading: 'Im Monat',
      children: [
        if (month.about case final about?)
          Text('Dein Auto kostet etwa ${whole(about)} im Monat.', style: Theme.of(context).textTheme.titleMedium)
        else
          Text(
            'Festes: etwa ${whole(month.fixed)} im Monat. '
            'Tanken kommt dazu, sobald etwa zwei Monate eingetragen sind.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        if (month.about != null)
          Text(
            [
              if (month.centsPerKm case final cents?) 'Etwa $cents\u00a0Cent je Kilometer.',
              'Ohne den Wertverlust.',
            ].join(' '),
            style: _soft,
          ),
        if (month.unpriced > 0)
          Text(
            month.unpriced == 1
                ? 'Bei einer Füllung fehlt der Betrag, sie zählt nicht mit.'
                : 'Bei ${month.unpriced} Füllungen fehlt der Betrag, sie zählen nicht mit.',
            style: _soft,
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: Transform.translate(
            offset: const Offset(-12, 0),
            child: Semantics(
              expanded: _parts,
              child: TextButton.icon(
                onPressed: () => setState(() => _parts = !_parts),
                icon: Icon(_parts ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: iconSize(context)),
                label: const Text('Woraus besteht das?'),
              ),
            ),
          ),
        ),
        if (_parts) ...[
          for (final part in month.parts)
            MergeSemantics(
              child: SizedBox(
                width: double.infinity,
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  children: [
                    Text(switch (part.kind) {
                      CarCostKind.fixed => names[part.item] ?? 'Festes',
                      CarCostKind.fuel => 'Tanken',
                      CarCostKind.job => entryNames[CarEntry.values.byName(part.work!.name)]!,
                    }, style: Theme.of(context).textTheme.bodyLarge),
                    Text(whole(part.cents), softWrap: false, style: _figures),
                  ],
                ),
              ),
            ),
          Text(
            'Jährliches ist auf Monate verteilt. In „Geld“ steht es an dem Tag, an dem es abgeht.',
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ],
      ],
    );
  }

  TextStyle get _figures =>
      Theme.of(context).textTheme.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]);

  Widget? _usage(CarPage page) {
    final usage = page.usage;
    if (usage == null || !page.log.any((l) => l.kind == CarEntry.fuel)) return null;
    return SectionCard(
      heading: 'Verbrauch',
      children: [
        if (usage.averageDl case final average?)
          Text(
            'Etwa ${perHundred(average)}\u00a0Liter auf 100\u00a0km.',
            style: Theme.of(context).textTheme.titleMedium,
          )
        else if (usage.lastDl != null)
          Text('Für den Schnitt fehlen noch ein paar Kilometer.', style: _soft)
        else if (usage.oddKm.isEmpty)
          Text('Den Verbrauch weiß ich, wenn du zweimal vollgetankt hast.', style: _soft),
        if (usage.lastDl case final last?)
          Text('Letzte Strecke: ${perHundred(last)}\u00a0Liter auf 100\u00a0km', style: _soft),
        if (usage.oddKm.isNotEmpty)
          Text(
            usage.oddKm.length == 1
                ? 'Bei einer Strecke passen Liter und Kilometer nicht zusammen, sie zählt nicht mit.'
                : 'Bei ${usage.oddKm.length} Strecken passen Liter und Kilometer nicht zusammen, sie zählen nicht mit.',
            style: _soft,
          ),
      ],
    );
  }

  String? _serviceText(CarPage page) => switch (page) {
    CarPage(service: CarService(:final day)) when day.compareTo(page.day) < 0 =>
      'war etwa ${roughly(day, page.day)} dran',
    CarPage(service: CarService(:final day, :final hint)) => '${hint ? 'bald, ' : ''}etwa ${roughly(day, page.day)}',
    CarPage(car: CarRow(serviceKm: final km?)) => 'bei ${kmText(km)}',
    _ => null,
  };

  Widget? _due(CarPage page) {
    final CarPage(:car, :inspection, :tires, :day) = page;
    final service = _serviceText(page);
    final terms = [
      for (final (item, cancel) in page.contracts) (item, contractText(cancel, day)),
      for (final item in page.items)
        if (item.termEnd == null && isInsurance(item.title)) (item, contractText(null, day)),
    ];
    final rows = [
      if (inspection != null)
        _Line(
          title: 'TÜV',
          meta: plaqueText(inspection),
          onTap: () => _sheet(PlaqueSheet(db: db, page: page)),
        ),
      if (service != null)
        _Line(
          title: 'Service',
          meta: service,
          onTap: () => _sheet(ServiceSheet(db: db, page: page)),
        ),
      for (final (item, text) in terms)
        _Line(key: ValueKey(item.id), title: item.title, meta: text, onTap: () => _item(item, page)),
      if (tires != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(tiresAsk(tires), style: Theme.of(context).textTheme.bodyLarge),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () => _changed(tires),
                icon: Icon(Icons.check_rounded, size: iconSize(context)),
                label: const Text('Sind drauf'),
              ),
            ],
          ),
        )
      else if (car?.seasonTires == true && car?.winterOn != null)
        _Line(
          title: 'Reifen',
          meta: tiresText(car!),
          onTap: () => _sheet(TiresSheet(db: db, page: page)),
        ),
    ];
    return rows.isEmpty ? null : _Lines(heading: 'Steht an', rows: rows);
  }

  Widget _entry(CarLogRow entry, String today, {VoidCallback? onTap}) => _Line(
    key: ValueKey(entry.id),
    title: entryTitle(entry),
    meta: [
      entry.day == today ? 'Heute' : nearDay(entry.day, today),
      if (entry.km case final km?) kmText(km),
    ].join(' · '),
    side: entry.cents == null ? null : Text(euros(entry.cents!), softWrap: false, style: _figures),
    spoken: entrySpoken(entry, today),
    onTap: onTap,
  );

  Widget _recent(CarPage page) => _Lines(
    heading: 'Zuletzt',
    rows: [
      for (final entry in _all ? page.log : page.log.take(_shown))
        _entry(entry, page.day, onTap: () => _edit(entry, page)),
      if (page.log.length > _shown)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _all = !_all),
              icon: Icon(_all ? Icons.expand_less_rounded : Icons.expand_more_rounded, size: iconSize(context)),
              label: Text(_all ? 'Weniger zeigen' : 'Alle zeigen'),
            ),
          ),
        ),
    ],
  );

  Widget _about(CarPage page) {
    final car = page.car;
    final named = [
      if (car != null && car.title.isNotEmpty) car.title,
      if (car?.fuel case final fuel?) fuelNames[fuel]!,
    ].join(', ');
    Widget row(String title, String? meta, VoidCallback onTap, {String again = 'Ändern'}) => _Line(
      title: title,
      meta: meta ?? 'Noch nicht eingetragen',
      action: meta == null ? 'Eintragen' : again,
      onTap: onTap,
    );
    return _Lines(
      heading: 'Dein Auto',
      note: 'Trag ein, was du gerade weißt. Alles geht auch später.',
      rows: [
        row('Name und Kraftstoff', named.isEmpty ? null : named, () => _sheet(NameSheet(db: db, page: page))),
        row(
          'TÜV',
          page.inspection == null ? null : plaqueText(page.inspection!),
          () => _sheet(PlaqueSheet(db: db, page: page)),
        ),
        row(
          'Versicherung und Steuer',
          page.items.isEmpty ? null : page.items.map((m) => m.title).join(', '),
          () => _costs(page),
          again: 'Ergänzen',
        ),
        row('Reifen', car?.seasonTires == null ? null : tiresText(car!), () => _sheet(TiresSheet(db: db, page: page))),
        row('Service', _serviceText(page), () => _sheet(ServiceSheet(db: db, page: page))),
      ],
    );
  }

  Widget _gone(GoneCar gone, String today) => Folded(
    'Früher: ${gone.car.title.isEmpty ? 'dein altes Auto' : gone.car.title}',
    children: [
      if (gone.log.isEmpty) const SoftNote('Keine Einträge.'),
      for (final entry in gone.log) _entry(entry, today),
    ],
  );
}

class _Lines extends StatelessWidget {
  const _Lines({required this.heading, this.note, required this.rows});

  final String heading;
  final String? note;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) => Panel(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Semantics(container: true, header: true, child: Text(heading, style: cardTitle(context))),
        ),
        const SizedBox(height: 4),
        if (note case final note?)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              note,
              style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
            ),
          ),
        ...rows,
      ],
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line({super.key, required this.title, required this.meta, this.side, this.action, this.spoken, this.onTap});

  final String title;
  final String meta;
  final Widget? side;
  // „Eintragen“ oder „Ändern“, die ganze Zeile ist der Knopf
  final String? action;
  final String? spoken;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    // bei großer Schrift bliebe neben dem Betrag kein Platz für den Namen
    final beside = roomForSymbol(context);
    final end = switch (action) {
      null => side,
      final word => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(word == 'Ändern' ? Icons.edit_rounded : Icons.add_rounded, size: iconSize(context, 18)),
          const SizedBox(width: 6),
          Flexible(child: Text(word, style: type.titleMedium)),
        ],
      ),
    };
    return Semantics(
      container: true,
      button: onTap != null,
      label: spoken ?? [title, meta, ?action].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: type.titleMedium),
                      Text(meta, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                      if (!beside && end != null) Padding(padding: const EdgeInsets.only(top: 4), child: end),
                    ],
                  ),
                ),
                if (beside && end != null) Padding(padding: const EdgeInsets.only(left: 12), child: end),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
