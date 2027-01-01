import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/energy.dart';
import '../../src/rust/api/energy.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../shell/section_card.dart';
import 'bill_sheet.dart';
import 'energy.dart';
import 'form_parts.dart';
import 'lines.dart';
import 'meter_sheet.dart';
import 'stand_sheet.dart';

const _shown = 8;

Future<Done?> openStands(BuildContext context, AppDb db, String meterId, DateTime Function() now) => Navigator.push(
  context,
  MaterialPageRoute<Done>(
    builder: (_) => StandsScreen(db: db, meterId: meterId, now: now),
  ),
);

// alles zu einem Zähler: Stände, Preise, Name und Ende
class StandsScreen extends StatefulWidget {
  const StandsScreen({super.key, required this.db, required this.meterId, this.now = DateTime.now});

  final AppDb db;
  final String meterId;
  final DateTime Function() now;

  @override
  State<StandsScreen> createState() => _StandsScreenState();
}

class _StandsScreenState extends State<StandsScreen> {
  EnergyPage? _page;
  bool _failed = false;
  bool _all = false;
  int _loads = 0;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  bool _opening = false;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.energyChanges.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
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
      logCause('Zähler nicht geladen', e);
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
      logCause('Zähler nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _opening = false;
    }
  }

  // danach gibt es hier nichts mehr zu sehen, die Leiste mit „Rückgängig“ zeigt die Seite davor
  Future<void> _leave(Future<Done> Function() write) async {
    if (_opening) return;
    _opening = true;
    _changes.pause();
    try {
      final done = await write();
      if (mounted) closeRoute<Done>(context, done);
    } catch (e) {
      logCause('Zähler nicht geändert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _opening = false;
      _changes.resume();
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final view = page == null
        ? null
        : [...page.meters, ...page.gone].where((v) => v.meter.id == widget.meterId).firstOrNull;
    return Scaffold(
      appBar: AppBar(title: Text(view?.meter.title ?? 'Zähler')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32) + sideInset(context),
        children: [
          if (page == null && _failed) LoadFailed(onRetry: _load),
          if (page == null && !_failed) const SoftNote('Einen Moment.'),
          if (page != null && view == null) const SoftNote('Diesen Zähler gibt es nicht mehr.'),
          if (page != null && view != null) ...[_stands(view, page.day), _rates(view, page.day), ..._meter(view, page)],
        ],
      ),
    );
  }

  Widget _button(String word, IconData icon, VoidCallback onPressed) => OutlinedButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word),
  );

  Widget _none(String text) =>
      Text(text, style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft));

  Widget _stands(MeterView v, String today) => Lines(
    heading: 'Stände',
    top: [if (v.stands.isEmpty) _none('Noch kein Stand.')],
    rows: [for (final stand in _all ? v.stands : v.stands.take(_shown)) _stand(v, stand, today)],
    foot: [
      if (v.stands.length > _shown)
        QuietButton(
          _all ? 'Weniger zeigen' : 'Alle ${v.stands.length} zeigen',
          _all ? Icons.expand_less_rounded : Icons.expand_more_rounded,
          onPressed: () => setState(() => _all = !_all),
        ),
      if (v.meter.goneDay == null)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _button(
              'Stand eintragen',
              Icons.add_rounded,
              () => _open(() => showStandSheet(context, db, view: v, now: widget.now())),
            ),
            if (v.stands.isNotEmpty)
              _button(
                'Zähler wurde getauscht',
                Icons.swap_horiz_rounded,
                () => _open(() => showStandSheet(context, db, view: v, now: widget.now(), swap: true)),
              ),
          ],
        ),
    ],
  );

  Widget _stand(MeterView v, MeterReading stand, String today) {
    final reading = standsText(stand, v.meter.unit);
    final more = [
      nearDay(stand.day, today),
      if (stand.mark == ReadingMark.guessed) 'geschätzt',
      if (stand.mark == ReadingMark.fresh) 'neuer Zähler',
      if (stand.mark != ReadingMark.guessed && v.odd.contains(stand.day)) 'passt nicht dazu',
    ];
    return Line(
      key: ValueKey(stand.id),
      title: reading,
      meta: more.join(' · '),
      spoken: aloud([reading, ...more, 'ändern'].join(', ')),
      onTap: () => _open(() => showStandSheet(context, db, view: v, now: widget.now(), before: stand)),
    );
  }

  Widget _rates(MeterView v, String today) => Lines(
    heading: 'Preise',
    top: [if (v.rates.isEmpty) _none('Noch kein Preis. Er steht auf der letzten Rechnung.')],
    rows: [
      for (final rate in v.rates)
        Line(
          key: ValueKey(rate.id),
          title: rateText(rate, v.meter.kind),
          meta: [
            'gilt ab ${nearDay(rate.fromDay, today)}',
            if (rate.base > 0) 'Grundpreis ${sumText(rate.base)} im Jahr',
            if (rate.heatValue case final heat?) 'Brennwert ${partText(heat, 3)}',
          ].join(' · '),
          spoken: aloud('${rateText(rate, v.meter.kind)}, gilt ab ${nearDay(rate.fromDay, today)}, ändern'),
          onTap: () => _sheet(RateSheet(db: db, view: v, now: widget.now(), before: rate)),
        ),
    ],
    foot: [
      if (v.meter.goneDay == null)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _button('Neuer Preis', Icons.add_rounded, () => _sheet(RateSheet(db: db, view: v, now: widget.now()))),
            _button(
              'Von der Rechnung abtippen',
              Icons.receipt_long_rounded,
              () => _sheet(BillSheet(db: db, view: v, now: widget.now())),
            ),
          ],
        ),
    ],
  );

  void _sheet(Widget sheet) => _open(() => showEnergySheet(context, sheet));

  List<Widget> _meter(MeterView v, EnergyPage page) {
    final MeterRow(:title, :goneDay) = v.meter;
    return [
      for (final (word, icon, onTap) in [
        ('Name und Art ändern', Icons.edit_rounded, () => _sheet(MeterSheet(db: db, page: page, before: v.meter))),
        if (goneDay == null)
          (
            'Zähler gibt es nicht mehr',
            Icons.logout_rounded,
            () => _leave(
              () async =>
                  (text: '$title steht jetzt unter „Frühere Zähler“.', undo: await db.goneMeter(v.meter, widget.now())),
            ),
          )
        else
          (
            'Zähler gibt es doch noch',
            Icons.undo_rounded,
            () => _open(
              () async => (
                text: '$title ist wieder da.',
                undo: await db.changeMeter(v.meter, const MetersCompanion(goneDay: Value(null))),
              ),
            ),
          ),
        (
          'Zähler löschen',
          Icons.delete_outline_rounded,
          () => _leave(() async => (text: 'Gelöscht: $title', undo: await db.deleteMeter(v.meter))),
        ),
      ])
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: QuietButton(word, icon, onPressed: onTap),
        ),
    ];
  }
}
