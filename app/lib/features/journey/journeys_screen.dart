import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/money.dart' show Undo;
import '../../src/rust/api/journey.dart' show SupplyKind;
import '../../theme.dart';
import '../../watch/watch.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../therapy/questionnaires.dart';
import 'journey.dart';
import 'journey_screen.dart';
import 'journey_sheet.dart';

class JourneysScreen extends StatefulWidget {
  const JourneysScreen({
    super.key,
    required this.db,
    this.boegen = loadQuestionnaires,
    this.watch,
    this.now = DateTime.now,
  });

  final AppDb db;
  final LoadBoegen boegen;
  final Watch? watch;
  final DateTime Function() now;

  @override
  State<JourneysScreen> createState() => _JourneysScreenState();
}

// short: die Reisen, für die Tabletten fehlen
typedef _Stand = ({bool on, String today, List<Journey> all, Set<String> short});

class _JourneysScreenState extends State<JourneysScreen> {
  _Stand? _stand;
  var _failed = false;
  var _opening = false;
  var _loads = 0;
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

  Future<_Stand> _read() => db.transaction(() async {
    final now = widget.now();
    final prefs = await db.prefs();
    final all = await db.liveJourneys();
    final (facts, switches) = (await db.medFacts(), await db.medsOnRows());
    return (
      on: prefs.journeyOn,
      today: await journeyDay(db, now),
      all: all,
      short: {
        for (final j in all)
          if (medPacks(j, facts, switches, prefs, now).any((m) => m.supply.kind == SupplyKind.missing)) j.id,
      },
    );
  });

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final stand = await _read();
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = stand;
      });
    } catch (e) {
      logCause('Reisen nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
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

  Future<void> _plan([Journey? again]) async {
    // bis das Sheet da ist, käme ein zweiter Tipp durch
    if (_opening) return;
    _opening = true;
    final saved = await showJourneySheet(context, db, today: _stand!.today, again: again);
    _opening = false;
    if (saved != null && mounted) _done('Angelegt: ${saved.title}', saved.undo);
  }

  void _show(Journey j) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => JourneyScreen(db: db, id: j.id, boegen: widget.boegen, watch: widget.watch, now: widget.now),
    ),
  );

  Future<void> _switchOn(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(journeyOn: Value(on)));
    } catch (e) {
      logCause('Bereich nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final ahead = [
      for (final j in stand?.all ?? const <Journey>[])
        if (!journeyOver(j, stand!.today)) j,
    ];
    final past = [
      for (final j in stand?.all.reversed ?? const <Journey>[])
        if (journeyOver(j, stand!.today)) j,
    ];
    return SectionPage(
      title: journeysHeading,
      photo: 'wegfahren',
      line: switch (stand) {
        null => null,
        (on: false, today: _, all: _, short: _) => 'Aus',
        _ => journeysLine(stand.all, stand.today),
      },
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.on)
          AreaRow(name: journeysHeading, off: journeysOff, on: false, onChanged: _switchOn),
        if (stand != null && stand.on) ...[
          if (ahead.isEmpty) const SoftNote(noJourney),
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 14),
              child: FilledButton.icon(
                onPressed: _plan,
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: const Text('Reise', semanticsLabel: 'Reise planen'),
              ),
            ),
          ),
          for (final j in ahead)
            _JourneyCard(key: ValueKey(j.id), journey: j, short: stand.short.contains(j.id), onTap: () => _show(j)),
          if (past.isNotEmpty)
            Folded(
              'Früher',
              key: const ValueKey('past'),
              children: [
                for (final j in past)
                  _JourneyCard(key: ValueKey(j.id), journey: j, onTap: () => _show(j), onAgain: () => _plan(j)),
              ],
            ),
        ],
      ],
    );
  }
}

class _JourneyCard extends StatelessWidget {
  const _JourneyCard({super.key, required this.journey, this.short = false, required this.onTap, this.onAgain});

  final Journey journey;
  final bool short;
  final VoidCallback onTap;
  final VoidCallback? onAgain;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final name = journeyName(journey);
    return Panel(
      due: short,
      padding: EdgeInsets.only(bottom: onAgain == null ? 0 : 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MergeSemantics(
            child: Semantics(
              button: true,
              child: InkWell(
                onTap: onTap,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 14, 12, onAgain == null ? 14 : 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(name, style: cardTitle(context)),
                            const SizedBox(height: 2),
                            Text(
                              spanText(journey),
                              style: type.bodySmall!.copyWith(color: short ? p.playerSoft : p.inkSoft),
                            ),
                            if (short) ...[const SizedBox(height: 6), Text(tabletsMissing, style: type.bodyLarge)],
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, color: short ? p.playerSoft : p.inkSoft),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (onAgain case final again?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: TextButton.icon(
                onPressed: again,
                icon: Icon(Icons.copy_rounded, size: iconSize(context)),
                label: Text('Noch mal so packen', semanticsLabel: 'Noch mal so packen, $name'),
              ),
            ),
        ],
      ),
    );
  }
}
