import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/money.dart' show Undo;
import '../../data/wardrobe.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../theme.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../shell/tick_list.dart';
import '../today/today.dart' show dateLabel;
import '../wardrobe/wardrobe.dart';
import 'journey.dart';
import 'packing.dart';

// undo null heißt, es stand schon alles auf der Liste
typedef OutfitsPacked = ({int count, Undo? undo});

String clothesText(int n) => n == 1 ? '1 Teil' : '$n Teile';

typedef _Stand = ({Journey journey, Map<String, ClothRow> clothes, List<ClothEvent> log, Office office});

// je Reisetag ein Vorschlag, gespeichert wird erst mit „Auf die Packliste“
class OutfitsScreen extends StatefulWidget {
  const OutfitsScreen({super.key, required this.db, required this.id, this.now = DateTime.now});

  final AppDb db;
  final String id;
  final DateTime Function() now;

  @override
  State<OutfitsScreen> createState() => _OutfitsScreenState();
}

class _OutfitsScreenState extends State<OutfitsScreen> {
  _Stand? _stand;
  // null, solange das Wetter fehlt
  List<TripDay>? _plan;
  final _skipped = <String>{};
  // dafür passt nichts anderes, als Tag und ID
  final _alone = <(String, String)>{};
  // die Antworten auf die Frage nach dem Wetter, null heißt noch nicht angetippt
  ClothFeel? _feel;
  late bool? _rain = _stand!.journey.rain;
  var _failed = false;
  var _busy = false;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final (journey, clothes, log, matches, prefs) = await db.transaction(
        () async => (
          (await db.journey(widget.id))!,
          await db.liveClothes(),
          await db.clothEvents(),
          await db.liveMatches(),
          await db.prefs(),
        ),
      );
      final stand = (journey: journey, clothes: {for (final c in clothes) c.id: c}, log: log, office: prefs.office);
      final ask = _askFor(journey, prefs.office);
      final plan = ask == null
          ? null
          : clothTrip(
              clothes: [for (final c in clothes) clothFact(c)],
              log: [for (final e in log) clothMark(e)],
              matches: [for (final m in wearable(matches, stand.clothes)) clothMatch(m)],
              ask: ask,
              endDay: journey.endDay,
            );
      if (!mounted) return;
      setState(() {
        _stand = stand;
        _plan = plan;
        _failed = false;
      });
    } catch (e) {
      logCause('Outfits für die Reise nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  // die Vorhersage gilt für zu Hause und nur bis morgen, für die Reise zählt, was dort angetippt ist
  ClothAsk? _askFor(Journey j, Office office) => switch (j.feel) {
    null => null,
    final feel => ClothAsk(
      feel: ClothFeel.values.byName(feel.name),
      rain: j.rain ?? false,
      occasion: everyday,
      today: j.startDay,
      turn: 0,
      officeFrom: officeSpan(office).$1,
      officeTo: officeSpan(office).$2,
    ),
  };

  Future<void> _write(Future<void> Function() change) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await change();
    } catch (e) {
      logCause('Outfits für die Reise nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _pickWeather({ClothFeel? feel, bool? rain}) {
    setState(() {
      _feel = feel ?? _feel;
      _rain = rain ?? _rain;
    });
    if ((_feel, _rain) case (final feel?, final rain?)) _keepWeather(Feel.values.byName(feel.name), rain);
  }

  Future<void> _keepWeather(Feel feel, bool rain) => _write(() async {
    final j = _stand!.journey;
    await db.changeJourney(
      j.id,
      JourneysCompanion(feel: Value(feel), rain: Value(rain)),
      packing: (now) => tickJson(refit(tickList(now), j, startDay: j.startDay, endDay: j.endDay, feel: feel)),
    );
    await _load();
  });

  Future<void> _take() => _write(() async {
    final days = _plan!.where((d) => !_skipped.contains(d.day));
    final pieces = tripPieces(days, _stand!.clothes);
    final undo = await db.changeTicks(widget.id, TickPart.packing, (list, j) => withPieces(list, pieces, j));
    if (mounted) closeRoute<OutfitsPacked>(context, (count: pieces.length, undo: undo));
  });

  void _swap(int at, String id) {
    final (:journey, :clothes, :log, :office) = _stand!;
    final plan = _plan!;
    final swapped = clothTripSwap(
      clothes: [for (final c in clothes.values) clothFact(c)],
      log: [for (final e in log) clothMark(e)],
      ask: _askFor(journey, office)!,
      plan: plan,
      at: at,
      id: id,
    );
    setState(() {
      if (swapped == null) {
        _alone.add((plan[at].day, id));
      } else {
        _plan = swapped;
        _alone.clear();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    final plan = _plan;
    return SectionPage(
      title: 'Outfits',
      photo: 'wegfahren',
      line: stand == null ? null : '${journeyName(stand.journey)}, ${spanText(stand.journey)}',
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (stand != null) ...[const SizedBox(height: 8), if (plan == null) _weather() else ..._days(stand, plan)],
      ],
    );
  }

  Widget _weather() => Panel(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Wie wird das Wetter dort?', style: cardTitle(context)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: feel, value: word) in feelLabels.entries)
              PickChip(
                word,
                selected: _feel == feel,
                onSelected: (_) => _pickWeather(feel: feel),
              ),
          ],
        ),
        const SizedBox(height: 14),
        Text('Und Regen?', style: cardTitle(context)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (rain, word) in const [(true, 'Regen'), (false, 'Kein Regen')])
              PickChip(
                word,
                selected: _rain == rain,
                onSelected: (_) => _pickWeather(rain: rain),
              ),
          ],
        ),
      ],
    ),
  );

  List<Widget> _days(_Stand stand, List<TripDay> plan) {
    final j = stand.journey;
    final shown = plan.where((d) => !_skipped.contains(d.day));
    final owned = {for (final c in stand.clothes.values) c.part};
    final never = {for (final d in shown) ...d.missing}.difference(owned).toList();
    final short = shown.any((d) => d.missing.any(owned.contains) || d.again);
    final empty = plan.every((d) => _skipped.contains(d.day) || d.ids.isEmpty);
    return [
      SoftNote(
        'Wetter: ${feelLabels[ClothFeel.values.byName(j.feel!.name)]!.toLowerCase()}${j.rain ?? false ? ', Regen' : ''}. Anlass: Alltag. '
        'Tauschst du Hose oder Schuhe, gilt das für alle Tage damit.',
      ),
      if (short) const SoftNote('Für alle Tage reicht das Saubere gerade nicht.'),
      if (never.isNotEmpty) SoftNote(notOwned(never)),
      for (final (at, d) in plan.indexed)
        _DayCard(
          key: ValueKey(d.day),
          db: db,
          day: d,
          clothes: stand.clothes,
          skipped: _skipped.contains(d.day),
          alone: {
            for (final (day, id) in _alone)
              if (day == d.day) id,
          },
          onSwap: (id) => _swap(at, id),
          onSkip: () => setState(() => _skipped.contains(d.day) ? _skipped.remove(d.day) : _skipped.add(d.day)),
        ),
      if (plan.last.day.compareTo(j.endDay) < 0) SoftNote('Das sind die ersten ${plan.length} Tage. Danach waschen.'),
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.icon(
          onPressed: empty || _busy ? null : _take,
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Auf die Packliste'),
        ),
      ),
    ];
  }
}

class _DayCard extends StatelessWidget {
  const _DayCard({
    super.key,
    required this.db,
    required this.day,
    required this.clothes,
    required this.skipped,
    required this.alone,
    required this.onSwap,
    required this.onSkip,
  });

  final AppDb db;
  final TripDay day;
  final Map<String, ClothRow> clothes;
  final bool skipped;
  final Set<String> alone;
  final ValueChanged<String> onSwap;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final name = dateLabel(day.day);
    final missing = [
      for (final part in day.missing)
        if (clothes.values.any((c) => c.part == part)) part,
    ];
    final twice = !day.again
        ? null
        : day.ids
              .map((id) => clothes[id]!)
              .firstWhere((c) => c.part == ClothPart.top || c.part == ClothPart.whole)
              .name;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(header: true, child: Text(name, style: cardTitle(context))),
          const SizedBox(height: 8),
          if (skipped)
            Text('Weggelassen', style: soft)
          else ...[
            for (final id in day.ids)
              _PieceRow(
                key: ValueKey(id),
                db: db,
                cloth: clothes[id]!,
                day: name,
                onSwap: alone.contains(id) ? null : () => onSwap(id),
              ),
            if (twice != null)
              Padding(
                padding: const EdgeInsets.only(top: 4, right: 8),
                child: Text('$twice kommt noch mal dran, mehr Sauberes ist nicht da.', style: soft),
              ),
            if (missing.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4, right: 8),
                child: Text(nothingLeft(missing), style: soft),
              ),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: Transform.translate(
              offset: const Offset(-12, 0),
              child: TextButton.icon(
                onPressed: onSkip,
                style: TextButton.styleFrom(foregroundColor: soft.color),
                icon: Icon(skipped ? Icons.undo_rounded : Icons.close_rounded, size: iconSize(context)),
                label: skipped
                    ? Text('Doch mitnehmen', semanticsLabel: '$name doch mitnehmen')
                    : Text('Weglassen', semanticsLabel: '$name weglassen'),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PieceRow extends StatelessWidget {
  const _PieceRow({super.key, required this.db, required this.cloth, required this.day, required this.onSwap});

  final AppDb db;
  final ClothRow cloth;
  final String day;
  // null, wenn dafür nichts anderes passt
  final VoidCallback? onSwap;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final swap = TextButton.icon(
      onPressed: onSwap,
      icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
      label: Text('Tauschen', semanticsLabel: '${cloth.name} tauschen, $day'),
    );
    // bei großer Schrift bliebe dem Namen neben dem Knopf kein Platz
    final beside = onSwap != null && roomForSymbol(context);
    return Padding(
      padding: EdgeInsets.only(top: 4, bottom: onSwap == null || beside ? 4 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              OwnPhoto(dir: db.dir, path: cloth.photo, sym: partSyms[cloth.part]!, size: 48),
              const SizedBox(width: 12),
              Expanded(child: Text(cloth.name, style: type.bodyLarge)),
              if (beside) swap,
            ],
          ),
          if (onSwap != null && !beside) swap,
          if (onSwap == null)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Dafür passt gerade nichts anderes.',
                  style: type.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
