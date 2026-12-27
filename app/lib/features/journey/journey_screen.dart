import 'dart:async';

import 'package:flutter/services.dart' show PlatformException;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/money.dart' show Undo;
import '../../src/rust/api/journey.dart';
import '../../src/rust/api/motivation.dart' show DayStatus;
import '../../theme.dart';
import '../../watch/watch.dart';
import '../meds/med_editor_screen.dart';
import '../settings/areas_screen.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../shell/tick_list.dart';
import '../tasks/count_stepper.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../therapy/name_list.dart';
import '../therapy/questionnaires.dart';
import '../today/today.dart' show loadToday;
import '../today/track.dart';
import 'journey.dart';
import 'journey_sheet.dart';
import 'med_pack_card.dart';
import 'outfits_screen.dart';
import 'packing.dart';

class JourneyScreen extends StatefulWidget {
  const JourneyScreen({
    super.key,
    required this.db,
    required this.id,
    this.boegen = loadQuestionnaires,
    this.watch,
    this.now = DateTime.now,
  });

  final AppDb db;
  final String id;
  // beides braucht die Seite „Bereiche“
  final LoadBoegen boegen;
  final Watch? watch;
  final DateTime Function() now;

  @override
  State<JourneyScreen> createState() => _JourneyScreenState();
}

class _JourneyScreenState extends State<JourneyScreen> {
  JourneyStand? _stand;
  var _failed = false;
  var _opening = false;
  var _loads = 0;
  final _rings = TapPause();
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.journeyChanges.listen((_) => _load());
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
    final JourneyStand? stand;
    try {
      stand = await loadJourney(db, widget.id, widget.now());
    } catch (e) {
      logCause('Reise nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
      return;
    }
    if (!mounted || mine != _loads) return;
    // gelöscht oder das Anlegen zurückgenommen
    if (stand == null) {
      if (ModalRoute.of(context) case final route? when route.isActive && !route.isFirst) {
        Navigator.of(context).removeRoute(route);
      }
      return;
    }
    setState(() {
      _failed = false;
      _stand = stand;
    });
  }

  Future<bool> _write(Future<void> Function() change) async {
    try {
      await change();
      return true;
    } catch (e) {
      logCause('Reise nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
      return false;
    }
  }

  // scheitert „Rückgängig“, steht es wieder da
  void _done(String text, Undo undo) => snack(
    context,
    text,
    undo: () async {
      try {
        await undo();
      } catch (e) {
        logCause('Reise nicht zurückgenommen', e);
        if (mounted) _done(notSaved, undo);
      }
    },
  );

  // bis Sheet oder Dialog da ist, käme ein zweiter Tipp durch
  Future<void> _open(Future<void> Function() show) async {
    if (_opening) return;
    _opening = true;
    try {
      await _write(show);
    } finally {
      _opening = false;
    }
  }

  Future<void> _edit() => _open(() async {
    final stand = _stand!;
    final saved = await showJourneySheet(context, db, today: stand.today, journey: stand.journey);
    if (saved != null && mounted) _done('Geändert: ${saved.title}', saved.undo);
  });

  Future<void> _drop() => _open(() async {
    final undo = await db.dropJourney(widget.id);
    // die Snackbar bleibt stehen, auch wenn die Seite darunter zugeht
    if (mounted) _done('Gelöscht: ${journeyName(_stand!.journey)}', undo);
  });

  Future<void> _order(JourneyMed m) => _open(() async {
    final today = _stand!.today;
    // heute fällig wäre der geschaffte Tag wieder offen
    final later = (await loadToday(db, today, now: widget.now)).standing?.today == DayStatus.reached;
    final id = await db.orderMed(m.med.id, m.order, today: today, later: later);
    if (id != null && mounted) {
      _done('${later ? 'Für morgen angelegt' : 'Angelegt'}: Rezept holen', () => db.deleteTask(id));
    }
    // bis dahin steht der Knopf noch da
    await _load();
  });

  Future<void> _count(JourneyMed m) => _open(() async {
    Undo? undo;
    await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (_) => PackDialog(title: 'Zählen', onSave: (amount) async => undo = await db.countMed(m.med.id, amount)),
    );
    if (undo case final undo? when mounted) _done('Gezählt: ${m.name}', undo);
  });

  Future<void> _own(JourneyMed m) => _open(() async {
    final had = ownPieces(_stand!.journey)[m.med.id];
    Undo? undo;
    int? chosen;
    await showDialog<void>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (_) => OwnPiecesDialog(
        name: m.name,
        own: had,
        onSave: (count) async {
          chosen = count;
          undo = await db.setOwnPieces(widget.id, m.med.id, count);
        },
      ),
    );
    if (undo case final undo? when mounted) {
      _done(chosen == null ? 'Ohne eigene Zahl: ${m.name}' : 'Eigene Zahl für ${m.name}: $chosen', undo);
    }
  });

  Future<void> _times(JourneyMed m) => _open(() async {
    final edited = await Navigator.push<Edited>(
      context,
      MaterialPageRoute(
        builder: (_) => MedEditorScreen(db: db, med: m.med),
      ),
    );
    if (edited != null && edited.deleted && mounted) _done('Abgesetzt: ${m.name}', () => db.resumeMed(m.med.id));
  });

  Future<void> _areas() => _open(() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => AreasScreen(db: db, boegen: widget.boegen, watch: widget.watch),
      ),
    );
    await _load();
  });

  Future<void> _outfits() => _open(() async {
    final packed = await Navigator.push<OutfitsPacked>(
      context,
      MaterialPageRoute(
        builder: (_) => OutfitsScreen(db: db, id: widget.id, now: widget.now),
      ),
    );
    if (packed == null || !mounted) return;
    final (:count, :undo) = packed;
    undo == null
        ? snack(context, 'Steht schon alles auf der Liste.')
        : _done('Auf der Packliste: ${clothesText(count)}', undo);
  });

  Future<void> _bfarm() async {
    var opened = false;
    try {
      opened = await launchUrl(abroadPage, mode: LaunchMode.externalApplication);
    } on PlatformException {
      // ohne Browser, gleich gesagt
    }
    if (!opened && mounted) snack(context, 'Die Seite ließ sich nicht öffnen.');
  }

  Future<void> _accept(TickPart part, List<TickItem> list) => _open(() async {
    final undo = await db.acceptTicks(widget.id, part, list);
    if (mounted) _done('Übernommen', undo);
  });

  Future<void> _tick(TickPart part, TickItem t) async {
    final key = '${part.name} ${t.name}';
    if (_rings.blocks(key)) return;
    if (!await _write(() => db.tick(widget.id, part, t.name, done: !t.done))) _rings.free(key);
  }

  Future<void> _packMeds({required bool done}) async {
    if (_rings.blocks('meds')) return;
    if (!await _write(() => db.packMeds(widget.id, done: done))) _rings.free('meds');
  }

  Future<bool> _remove(TickPart part, TickItem t) => _write(() async {
    final undo = await db.dropTick(widget.id, part, t.name);
    if (mounted) _done('Von der Liste: ${t.name}', undo);
  });

  // wirft weiter, dann bleibt das Getippte im Feld
  Future<void> _add(TickPart part, String name, String? group) async {
    final undo = await db.addTick(widget.id, part, (name: name, count: null, group: group, done: false, cloth: null));
    if (!mounted) return;
    undo == null ? snack(context, '$name steht schon auf der Liste.') : _done('Auf der Liste: $name', undo);
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    if (stand == null) {
      return SectionPage(
        title: 'Reise',
        photo: 'wegfahren',
        children: [if (_failed) LoadFailed(onRetry: _load)],
      );
    }
    final j = stand.journey;
    final over = journeyOver(j, stand.today);
    final name = journeyName(j);
    // der Titel wird auf eine Zeile verkleinert, ein langer Ort wäre kaum zu lesen
    final long = name.length > 20;
    return SectionPage(
      title: long ? 'Reise' : name,
      photo: 'wegfahren',
      line: long ? '$name, ${spanText(j)}' : spanText(j),
      // die Zeilen zum Abhaken reichen bis an den Rand
      inset: 0,
      children: [
        // die Zahlen darunter sind dann von vorher
        if (_failed) _Inset(child: LoadFailed(onRetry: _load)),
        if (!over)
          for (final part in _meds(stand)) _Inset(key: part.key, child: part),
        ..._packing(stand, over: over),
        ..._leaving(j),
        _Inset(
          child: Padding(
            padding: const EdgeInsets.only(top: 24),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _edit,
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: const Text('Ändern'),
                ),
                TextButton.icon(
                  onPressed: _drop,
                  style: TextButton.styleFrom(foregroundColor: Palette.of(context).inkSoft),
                  icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
                  label: const Text('Reise löschen'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _meds(JourneyStand stand) {
    final j = stand.journey;
    final off = !stand.medsOn;
    final counted = !off && stand.meds.any((m) => m.pack.need != null);
    return [
      const Heading('Medikamente', padding: groupHeading),
      if (off) ...[
        const SoftNote(medsAreaOff),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _areas,
            icon: Icon(Icons.tune_rounded, size: iconSize(context)),
            label: const Text('Bereiche öffnen'),
          ),
        ),
      ] else ...[
        for (final m in stand.meds)
          MedPackCard(
            key: ValueKey(m.med.id),
            med: m,
            spare: j.spareDays,
            underWay: j.startDay.compareTo(stand.today) <= 0,
            onOrder: () => _order(m),
            onCount: () => _count(m),
            onTimes: () => _times(m),
            onOwn: () => _own(m),
          ),
        if (counted)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
            child: CountStepper(
              label: 'Reserve',
              count: j.spareDays,
              min: 0,
              max: 14,
              text: (n) => n == 0 ? 'Keine Reserve' : '${spareText(n)} Reserve',
              lessTip: 'Weniger Reserve',
              moreTip: 'Mehr Reserve',
              onChanged: (n) => _write(() => db.moreSpare(j.id, n - j.spareDays)),
            ),
          ),
        if (stand.stopped.isNotEmpty)
          SoftNote(stoppedText(stand.stopped))
        else if (stand.meds.isEmpty)
          const SoftNote(noMedsThere),
        if (counted) ...[const SoftNote(medsChange), const SoftNote(notDaily)],
      ],
      _Abroad(onMore: _bfarm),
    ];
  }

  List<Widget> _packing(JourneyStand stand, {required bool over}) {
    final j = stand.journey;
    final list = tickList(j.packing).where(onList).toList();
    final short = stand.meds.any((m) => m.pack.supply.kind == SupplyKind.missing);
    return [
      const _Inset(child: Heading('Packliste', padding: groupHeading)),
      if (short)
        _Inset(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
            child: Text(tabletsMissing, style: Theme.of(context).textTheme.bodyLarge),
          ),
        ),
      if (stand.anyMeds && !over)
        TickRow(
          text: 'Medikamente',
          done: stand.packed,
          area: Area.koerper,
          onTap: () => _packMeds(done: !stand.packed),
        ),
      if (list.isEmpty)
        _Inset(
          child: _Proposal(list: packProposal(j), onAccept: (list) => _accept(TickPart.packing, list)),
        )
      else ...[
        if (stand.outfits)
          _Inset(
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _outfits,
                  icon: Icon(Icons.checkroom_rounded, size: iconSize(context)),
                  label: const Text('Outfits aussuchen'),
                ),
              ),
            ),
          ),
        TickList(
          key: const ValueKey('packing'),
          list: list,
          groups: packGroups,
          area: Area.sonstiges,
          onTick: (t) => _tick(TickPart.packing, t),
          onDrop: (t) => _remove(TickPart.packing, t),
        ),
        _Inset(
          key: const ValueKey('more-packing'),
          child: AddName(
            what: 'Etwas dazuschreiben',
            spoken: 'Etwas auf die Packliste dazuschreiben',
            hint: 'z. B. Geschenk',
            ideas: packIdeas,
            have: [for (final t in list) t.name],
            onAdd: (name) => _add(TickPart.packing, name, groupOf(name)),
          ),
        ),
      ],
      if (clothCount(startDay: j.startDay, endDay: j.endDay, feel: j.feel).wash)
        const _Inset(
          child: Padding(padding: EdgeInsets.only(top: 8), child: SoftNote('Einmal waschen einplanen')),
        ),
    ];
  }

  List<Widget> _leaving(Journey j) {
    final list = tickList(j.leaving);
    return [
      const _Inset(child: Heading('Bevor du gehst', padding: groupHeading)),
      if (list.isEmpty)
        _Inset(
          child: _Proposal(
            list: leaveProposal(),
            // schwarz ist immer nur der nächste Schritt
            next: tickList(j.packing).isNotEmpty,
            onAccept: (list) => _accept(TickPart.leaving, list),
          ),
        )
      else ...[
        TickList(
          key: const ValueKey('leaving'),
          list: list,
          area: Area.haushalt,
          onTick: (t) => _tick(TickPart.leaving, t),
          onDrop: (t) => _remove(TickPart.leaving, t),
        ),
        _Inset(
          key: const ValueKey('more-leaving'),
          child: AddName(
            what: 'Etwas dazuschreiben',
            spoken: 'Etwas für den Aufbruch dazuschreiben',
            hint: 'z. B. Licht aus',
            ideas: leaveHome,
            have: [for (final t in list) t.name],
            onAdd: (name) => _add(TickPart.leaving, name, null),
          ),
        ),
      ],
    ];
  }
}

class _Inset extends StatelessWidget {
  const _Inset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.symmetric(horizontal: 16), child: child);
}

// noch nicht zum Abhaken, damit klar ist, dass erst „Übernehmen“ etwas anlegt
class _Proposal extends StatelessWidget {
  const _Proposal({required this.list, this.next = true, required this.onAccept});

  final List<TickItem> list;
  final bool next;
  final ValueChanged<List<TickItem>> onAccept;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final groups = {for (final t in list) t.group};
    final icon = Icon(Icons.check_rounded, size: iconSize(context));
    const label = Text('Übernehmen');
    void take() => onAccept(list);
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Das wäre mein Vorschlag', style: cardTitle(context)),
          for (final group in <String?>[null, ...packGroups].where(groups.contains)) ...[
            const SizedBox(height: 10),
            if (group != null) Text(group, style: type.labelMedium!.copyWith(color: p.inkSoft)),
            Text(
              [
                for (final t in list)
                  if (t.group == group) tickText(t),
              ].join(' · '),
              style: type.bodyLarge,
            ),
          ],
          const SizedBox(height: 14),
          next
              ? FilledButton.icon(onPressed: take, icon: icon, label: label)
              : OutlinedButton.icon(onPressed: take, icon: icon, label: label),
        ],
      ),
    );
  }
}

class _Abroad extends StatelessWidget {
  const _Abroad({required this.onMore});

  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(horizontal: 4),
      childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      shape: const Border(),
      collapsedShape: const Border(),
      iconColor: p.inkSoft,
      collapsedIconColor: p.inkSoft,
      expansionAnimationStyle: modalMotion(context),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text('Ins Ausland?', style: type.titleMedium),
      children: [
        Text(abroad, style: type.bodyLarge),
        const SizedBox(height: 4),
        Transform.translate(
          offset: const Offset(-12, 0),
          child: TextButton.icon(
            onPressed: onMore,
            icon: Icon(Icons.open_in_new_rounded, size: iconSize(context)),
            label: const Text('Mehr dazu im Netz'),
          ),
        ),
      ],
    );
  }
}
