import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/med_plan.dart';
import '../../src/rust/api/motivation.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../tasks/labels.dart';
import '../today/today.dart' show Today, dayAndMonth;
import '../today/track.dart';
import 'as_needed.dart';
import 'med_editor_screen.dart';

class MedsScreen extends StatefulWidget {
  const MedsScreen({super.key, required this.db, required this.live, this.now = DateTime.now});

  final AppDb db;
  // nur für die Hilfe-Seite
  final ValueListenable<Today?> live;
  final DateTime Function() now;

  @override
  State<MedsScreen> createState() => _MedsScreenState();
}

class _MedsScreenState extends State<MedsScreen> {
  bool? _on;
  List<Med> _meds = [];
  List<Needed> _needed = [];
  List<Med> _stopped = [];
  Map<String, MedPlan> _plans = {};
  // nur gezählte
  Map<String, Stock> _stock = {};
  var _restarting = false;
  var _loads = 0;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.changes.listen((_) => _load());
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
    final day = await db.today();
    final on = await db.medsOn(day);
    final meds = await db.liveMeds();
    final stopped = await db.stoppedMeds();
    final slots = await db.medSlotsOn(day);
    final all = await db.medFacts();
    final needed = await loadNeeded(db, all, widget.now());
    final facts = {for (final f in all) f.id: f};
    final left = <String, Stock>{};
    for (final m in meds.where((m) => !m.asNeeded)) {
      final s = await stock(med: facts[m.id]!, nowMs: widget.now().millisecondsSinceEpoch, day: day);
      if (s != null) left[m.id] = s;
    }
    if (!mounted || mine != _loads) return;
    setState(() {
      _on = on;
      _meds = [
        for (final m in meds)
          if (!m.asNeeded) m,
      ];
      _needed = needed;
      _stopped = stopped;
      _plans = {for (final MapEntry(:key, :value) in slots.entries) key: planOn(facts[key]!, day, value)};
      _stock = left;
    });
  }

  Future<void> _switch(bool on) async {
    setState(() => _on = on);
    await switchMeds(context, db, on, onUndo: _load);
  }

  Future<void> _open(Med? med) async {
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => MedEditorScreen(db: db, med: med),
      ),
    );
    await _load();
    if (edited != null && edited.deleted && mounted) {
      snack(context, 'Abgesetzt: ${med!.name}', undo: () => db.resumeMed(med.id));
    }
  }

  Future<void> _restart(Med old) async {
    if (_restarting) return;
    _restarting = true;
    // „Rückgängig“ vom Absetzen holte sonst auch den alten Eintrag zurück
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final med = await db.med(await db.restartMed(old.id));
    if (mounted) await _open(med);
    _restarting = false;
  }

  @override
  Widget build(BuildContext context) {
    final on = _on;
    final low = _stock.values.where((s) => s.low).length;

    return SectionPage(
      title: 'Medikamente',
      photo: 'medikamente',
      line: switch (on) {
        null => null,
        false => 'Aus',
        _ when low > 0 => low == 1 ? 'Bei einem wird der Bestand knapp' : 'Bei $low wird der Bestand knapp',
        _ => switch ((_meds.length, _needed.length)) {
          (0, 0) => 'Noch keins eingetragen',
          (0, 1) => 'Eins bei Bedarf',
          (0, final n) => '$n bei Bedarf',
          (final n, 0) => 'Du nimmst ${n == 1 ? 'eins' : n}',
          (final n, final more) => 'Du nimmst ${n == 1 ? 'eins' : n}, dazu ${more == 1 ? 'eins' : more} bei Bedarf',
        },
      },
      children: [
        if (on == false) AreaRow(name: 'Medikamente in Kriegich', off: medsOff, on: false, onChanged: _switch),
        if (on == true) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              child: FilledButton.icon(
                onPressed: () => _open(null),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Medikament'),
              ),
            ),
          ),
          if (_meds.isEmpty && _needed.isEmpty)
            const SoftNote('Such es aus der Liste aus oder trag es selbst ein. Kriegich erinnert dich dann daran.'),
          for (final m in _meds)
            _MedCard(
              key: ValueKey(m.id),
              med: m,
              plan: _plans[m.id] ?? const [],
              stock: _stock[m.id],
              onTap: () => _open(m),
            ),
          if (_needed.isNotEmpty) ...[
            const Heading(needHeading, padding: groupHeading),
            for (final n in _needed)
              NeededCard(
                key: ValueKey(n.med.id),
                db: db,
                needed: n,
                now: widget.now,
                live: widget.live,
                onOpen: () => _open(n.med),
              ),
          ],
          if (_stopped.isNotEmpty)
            Folded(
              'Abgesetzt',
              inset: 4,
              children: [for (final m in _stopped) _Stopped(key: ValueKey(m.id), med: m, onRestart: () => _restart(m))],
            ),
        ],
      ],
    );
  }
}

class _MedCard extends StatelessWidget {
  const _MedCard({super.key, required this.med, required this.plan, required this.stock, required this.onTap});

  final Med med;
  final MedPlan plan;
  final Stock? stock;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final low = stock?.low ?? false;
    final soft = type.bodySmall!.copyWith(color: low ? p.playerSoft : p.inkSoft);
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Panel(
          due: low,
          onTap: onTap,
          child: Row(
            children: [
              const ExcludeSemantics(child: AreaCover(Area.koerper, size: 52, sym: Sym.pill)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      med.name,
                      style: type.titleMedium!.copyWith(fontSize: 18, fontWeight: FontWeight.w800, height: 1.2),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        if (med.dose.isNotEmpty) med.dose,
                        isSplit(plan) ? planText(plan) : plan.map((e) => slotLabel(e.$1)).join(', '),
                      ].join(' · '),
                      style: soft,
                    ),
                    if (stock case final s?)
                      Text(
                        stockLine('Bestand', s),
                        style: low ? soft.copyWith(color: p.ink, fontWeight: FontWeight.w700) : soft,
                      ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: low ? p.playerSoft : p.inkSoft),
            ],
          ),
        ),
      ),
    );
  }
}

class _Stopped extends StatelessWidget {
  const _Stopped({super.key, required this.med, required this.onRestart});

  final Med med;
  final VoidCallback onRestart;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    // bei großer Schrift rutscht der Knopf unter den Namen
    return SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Semantics(
              container: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(med.name, style: type.titleMedium),
                  Text(
                    [if (med.dose.isNotEmpty) med.dose, 'abgesetzt am ${dayAndMonth(med.deletedDay!)}'].join(' · '),
                    style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                  ),
                ],
              ),
            ),
          ),
          TextButton(
            onPressed: onRestart,
            style: TextButton.styleFrom(padding: EdgeInsets.zero),
            child: Text('Wieder aufnehmen', semanticsLabel: '${med.name} wieder aufnehmen'),
          ),
        ],
      ),
    );
  }
}
