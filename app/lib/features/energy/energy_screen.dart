import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/energy.dart';
import '../../data/money.dart';
import '../../src/rust/api/energy.dart';
import '../../src/rust/api/money.dart' show MoneyFlow;
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/item_editor.dart';
import '../money/money.dart';
import '../money/sheets.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import 'bill_sheet.dart';
import 'deal_sheets.dart';
import 'energy.dart';
import 'form_parts.dart';
import 'lines.dart';
import 'meter_sheet.dart';
import 'stand_sheet.dart';
import 'stands_screen.dart';

class EnergyScreen extends StatefulWidget {
  const EnergyScreen({super.key, required this.db, this.now = DateTime.now});

  final AppDb db;
  final DateTime Function() now;

  @override
  State<EnergyScreen> createState() => _EnergyScreenState();
}

class _EnergyScreenState extends State<EnergyScreen> {
  EnergyPage? _page;
  bool _failed = false;
  int _loads = 0;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  bool _opening = false;
  // zu diesem Zähler kam gerade eine Rechnung
  String? _billed;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.energyChanges.listen((_) => _load());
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
      final page = await db.energyPage(widget.now());
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Strom und Heizung nicht geladen', e);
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
      logCause('Strom und Heizung nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _opening = false;
    }
  }

  void _sheet(Widget sheet) => _open(() => showEnergySheet(context, sheet));

  void _add(EnergyPage page) => _sheet(MeterSheet(db: db, page: page));

  void _read(MeterView v) => _open(() => showStandSheet(context, db, view: v, now: widget.now()));

  void _look(MeterView v) => _open(() => openStands(context, db, v.meter.id, widget.now));

  void _bill(MeterView v) => _open(() async {
    final done = await showEnergySheet(context, BillSheet(db: db, view: v, now: widget.now()));
    if (done != null && mounted) setState(() => _billed = v.meter.id);
    return done;
  });

  void _paid(EnergyPage page) => _open(() async {
    final done = await showExpenseSheet(context, db, stand: page.stand, now: widget.now());
    if (done != null && mounted) setState(() => _billed = null);
    return done;
  });

  void _link(DealView deal, EnergyPage page) => _open(() async {
    final pick = await pickAdvance(context, page);
    if (pick == null || !mounted) return null;
    if (pick.item case final item?) {
      return (text: '${item.title} zählt jetzt als Abschlag.', undo: await db.linkDeal(deal.deal, item));
    }
    final known = {for (final m in await db.liveMoneyItems()) m.id};
    if (!mounted) return null;
    final done = await openMoneyItem(
      context,
      db,
      stand: page.stand,
      draft: (title: deal.meters.first.meter.title, carId: null),
      now: widget.now(),
    );
    final fresh = (await db.liveMoneyItems()).where((m) => !known.contains(m.id)).firstOrNull;
    if (done == null || fresh == null || fresh.flow != MoneyFlow.cost) return done;
    final unlink = await db.linkDeal(deal.deal, fresh);
    return (
      text: done.text,
      undo: () async {
        await unlink();
        await done.undo();
      },
    );
  });

  void _join(DealView deal, EnergyPage page) => _open(() async {
    final others = [
      for (final v in page.meters)
        if (v.meter.dealId != deal.deal.id) v,
    ];
    final picked = await pickMeter(context, others);
    if (picked == null) return null;
    return (text: '${picked.meter.title} zählt jetzt hier mit.', undo: await db.joinDeal(picked.meter, deal.deal));
  });

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(energyOn: Value(on)));
    } catch (e) {
      logCause('Strom und Heizung nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return SectionPage(
      title: energyHeading,
      photo: 'energie',
      line: switch (page) {
        null => null,
        _ when !page.prefs.energyOn => 'Aus',
        _ => standLine(page),
      },
      children: [
        if (page == null && _failed) LoadFailed(onRetry: _load),
        if (page == null && !_failed) const SoftNote('Einen Moment.'),
        if (page != null && !page.prefs.energyOn)
          AreaRow(name: energyHeading, off: energyOff, on: false, onChanged: _switch),
        if (page != null && page.prefs.energyOn) ...[
          if (page.meters.isEmpty) ...[
            const SoftNote('Trag einen Zähler ein. Danach reicht ab und zu ein Stand.'),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 18),
                child: FilledButton.icon(
                  onPressed: () => _add(page),
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Zähler anlegen'),
                ),
              ),
            ),
          ],
          for (final v in page.meters) _meter(v, page),
          if (page.prefs.moneyOn)
            for (final d in page.deals) ?_deal(d, page),
          if (page.meters.isNotEmpty) ...[
            _reading(page),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 18),
                child: OutlinedButton.icon(
                  onPressed: () => _add(page),
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Noch ein Zähler'),
                ),
              ),
            ),
          ],
          if (page.gone.isNotEmpty)
            Folded(
              'Frühere Zähler',
              children: [
                for (final v in page.gone)
                  Line(
                    title: v.meter.title,
                    meta: 'bis ${nearDay(v.meter.goneDay!, page.day)}',
                    edit: false,
                    onTap: () => _look(v),
                  ),
              ],
            ),
        ],
      ],
    );
  }

  TextStyle get _soft => Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);

  Widget _say(String text, {TextStyle? style}) =>
      Text(text, semanticsLabel: aloud(text), style: style ?? Theme.of(context).textTheme.bodyLarge);

  Widget _button(String word, IconData icon, VoidCallback onPressed) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget _wrap(List<Widget> buttons) => Padding(
    padding: const EdgeInsets.only(top: 4),
    child: Wrap(spacing: 8, runSpacing: 8, children: buttons),
  );

  Widget _meter(MeterView v, EnergyPage page) {
    final why = v.month?.quiet?.why;
    final last = v.stands.where((s) => s.mark != ReadingMark.guessed).firstOrNull;
    final ask = switch (why) {
      EnergyWhy.odd => ('Ansehen', Icons.visibility_rounded, () => _look(v)),
      EnergyWhy.noPrice ||
      EnergyWhy.latePrice ||
      EnergyWhy.noHeatValue => ('Von der Rechnung abtippen', Icons.receipt_long_rounded, () => _bill(v)),
      _ => null,
    };
    final change = v.change;
    return SectionCard(
      heading: v.meter.title,
      children: [
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _say(
                monthText(v, page.day),
                style: v.month?.cents == null ? null : Theme.of(context).textTheme.titleMedium,
              ),
              if (last != null) ...[
                const SizedBox(height: 4),
                _say(
                  'Letzter Stand ${standsText(last, v.meter.unit)} am ${nearDay(last.day, page.day)}.',
                  style: _soft,
                ),
              ],
            ],
          ),
        ),
        if (change != null) ...[
          _say(changeText(v, change, page.day)),
          QuietButton(
            'Ist gut so',
            Icons.check_rounded,
            onPressed: () => _open(
              () async => (
                text: 'Gemerkt. Das ist jetzt das neue „sonst“.',
                undo: await db.changeMeter(v.meter, MetersCompanion(fineDay: Value(page.day))),
              ),
            ),
          ),
        ],
        _wrap([
          if (page.meters.length == 1)
            FilledButton.icon(
              onPressed: () => _read(v),
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: const Text('Stand eintragen'),
            )
          else
            _button('Stand eintragen', Icons.edit_rounded, () => _read(v)),
          if (ask case (final word, final icon, final onTap)) _button(word, icon, onTap),
        ]),
        QuietButton('Stände und Preise', Icons.list_rounded, onPressed: () => _look(v)),
        if (_billed == v.meter.id && page.prefs.moneyOn) ...[
          const SizedBox(height: 4),
          _say('Kam eine Nachzahlung? Die gehört in „Geld“.'),
          _wrap([
            _button('In „Geld“ eintragen', Icons.add_rounded, () => _paid(page)),
            _button('Nein', Icons.close_rounded, () => setState(() => _billed = null)),
          ]),
        ],
      ],
    );
  }

  // ohne eine Zahl für wenigstens einen Zähler gibt es zum Abschlag nichts zu sagen
  Widget? _deal(DealView d, EnergyPage page) {
    final quiet = d.outcome?.quiet;
    final over = quiet?.why == EnergyWhy.periodOver;
    final mixed = quiet?.why == EnergyWhy.endFirst;
    // die erste von mehreren Rechnungen setzt schon den neuen Beginn
    bool billed(MeterView v) => v.stands.any((s) => s.day == d.deal.startDay);
    final unbilled = [
      if (!over && d.meters.any(billed))
        for (final v in d.meters)
          if (!billed(v)) v,
    ];
    if (!over && !mixed && unbilled.isEmpty && !d.meters.any((v) => v.month?.cents != null)) return null;
    final started = realDay(d.deal.startDay) != null;
    void period() => _sheet(PeriodSheet(db: db, deal: d.deal, now: widget.now()));
    final settled = d.outcome?.settled;
    final others = page.meters.any((v) => v.meter.dealId != d.deal.id);
    return Lines(
      heading: 'Abschlag ${sheetNames(d.meters)}',
      top: [
        if (!started) ...[
          _say('Seit wann läuft die Abrechnung? Das steht auf der letzten Rechnung.'),
          _wrap([_button('Beginn eintragen', Icons.event_rounded, period)]),
        ] else if (d.item == null) ...[
          _say(d.deal.itemId == null ? 'Welcher Abschlag gehört dazu?' : 'Den Abschlag gibt es in „Geld“ nicht mehr.'),
          _wrap([
            _button(
              d.deal.itemId == null ? 'Abschlag wählen' : 'Anderen wählen',
              Icons.link_rounded,
              () => _link(d, page),
            ),
          ]),
        ] else if (settled != null)
          _say(settledText(settled), style: Theme.of(context).textTheme.titleMedium)
        else if (quiet?.why == EnergyWhy.askAdvance)
          ..._askAdvance(d, quiet!.cents!, page.day)
        else ...[
          _say(quiet == null ? notWorked : waitText(d, quiet, page.day)),
          if (mixed) _wrap([_button('Tage ändern', Icons.event_rounded, period)]),
          if (quiet?.why == EnergyWhy.cancelled)
            _wrap([_button('Anderen wählen', Icons.link_rounded, () => _link(d, page))]),
          if (over)
            _wrap([
              for (final v in d.meters)
                _button(
                  d.meters.length == 1 ? 'Von der Rechnung abtippen' : 'Rechnung für ${v.meter.title}',
                  Icons.receipt_long_rounded,
                  () => _bill(v),
                ),
            ]),
          if (quiet case EnergyQuiet(why: EnergyWhy.gap || EnergyWhy.latePrice, :final meter?))
            _wrap([_button('Stände und Preise', Icons.list_rounded, () => _look(d.meters[meter]))]),
        ],
      ],
      rows: [
        if (started) Line(title: 'Abrechnung', meta: _periodText(d, page.day), onTap: period),
        if (settled != null)
          Line(
            title: 'Abschläge',
            meta: countText(settled, d.item!.cents),
            onTap: () => _sheet(FreeMonthSheet(db: db, deal: d.deal)),
          ),
        if (d.item case final item? when item.termEnd != null)
          Line(
            title: 'Vertrag',
            meta: contractText(d.cancel, page.day),
            edit: false,
            onTap: () => _open(() => openMoneyItem(context, db, item: item, stand: page.stand, now: widget.now())),
          ),
      ],
      foot: [
        for (final v in unbilled)
          QuietButton('Rechnung für ${v.meter.title}', Icons.receipt_long_rounded, onPressed: () => _bill(v)),
        if (others) QuietButton('Zähler dazunehmen', Icons.add_rounded, onPressed: () => _join(d, page)),
      ],
    );
  }

  String _periodText(DealView d, String today) => [
    // neben dem Tag der Kündigung stünde sonst zweimal derselbe
    'läuft bis ${d.outcome?.quiet?.why == EnergyWhy.cancelled ? fullDay(d.until!) : nearDay(d.until!, today)}',
    if (d.until == d.item?.endDay) 'Abschlag gekündigt',
  ].join(' · ');

  List<Widget> _askAdvance(DealView d, int cents, String today) {
    Future<Done> note({String? from}) async =>
        (text: 'Abschlag gemerkt: ${sumText(cents)}', undo: await db.noteAdvance(d.deal, cents, from: from));
    return [
      _say('Der Abschlag steht jetzt auf ${sumText(cents)}. Ab wann?'),
      _wrap([
        for (final day in bookedDays(d.item!, d.deal, today))
          MarkedChip(Icons.event_rounded, 'Ab ${nearDay(day, today)}', onPressed: () => _open(() => note(from: day))),
        MarkedChip(Icons.history_rounded, 'War schon immer so', onPressed: () => _open(note)),
      ]),
    ];
  }

  Widget _reading(EnergyPage page) => SectionCard(
    heading: 'Ablesen',
    children: [
      Text('Alle drei Monate ein Stand reicht.', style: Theme.of(context).textTheme.bodyLarge),
      if (page.planned)
        Text('Steht bei deinen Aufgaben.', style: _soft)
      else
        Align(
          alignment: Alignment.centerLeft,
          child: _button(
            'Als Aufgabe anlegen',
            Icons.add_task_rounded,
            () => _open(() async => (text: '„$readingTask“ steht bei deinen Aufgaben.', undo: await db.planReading())),
          ),
        ),
    ],
  );
}
