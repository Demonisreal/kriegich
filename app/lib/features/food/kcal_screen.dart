import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/kcal_days.dart';
import '../../recipe/recipe_site.dart';
import '../../src/rust/api/food.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../account/server_screen.dart';
import '../history/charts.dart';
import '../history/history.dart' show HistoryRange;
import '../history/labels.dart' show rangeNames;
import '../settings/food_settings_screen.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'dish_editor.dart';
import 'eat_sheet.dart';
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'meal_sheet.dart';
import 'scan_kit.dart';

// ab so vielen Tagen mit Werten braucht niemand mehr die Wege dorthin
const _enough = 3;

class KcalScreen extends StatefulWidget {
  const KcalScreen({super.key, required this.db, required this.live, required this.recipes, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final RecipeSite recipes;
  final ScanKit? scan;

  @override
  State<KcalScreen> createState() => _KcalScreenState();
}

// signedIn ist null, wenn kein Server eingerichtet ist
typedef _Stand = ({String day, bool on, Map<String, KcalDay> days, int? goal, bool? signedIn});

class _KcalScreenState extends State<KcalScreen> {
  _Stand? _stand;
  var _range = HistoryRange.week;
  bool _failed = false;
  int _loads = 0;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.kcalChanges.listen((_) => _load());
    widget.live.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    widget.live.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final signedIn = await widget.scan?.plates?.account.signedIn();
      final stand = await db.transaction(() async {
        final day = await db.today();
        return (
          day: day,
          on: kcalShown(await db.prefs()),
          days: await db.kcalDays(daysBefore(day, 29), day),
          goal: await db.kcalGoal(),
          signedIn: signedIn,
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _failed = false;
        _stand = stand;
      });
    } catch (e) {
      logCause('Kalorien nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  void _push(Widget page) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return Scaffold(
      appBar: AppBar(title: const Text('Kalorien')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 4, 16, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          if (_failed) LoadFailed(padding: const EdgeInsets.only(bottom: 14), onRetry: _load),
          if (stand == null)
            const SizedBox()
          else if (!stand.on) ...[
            const SoftNote('Kalorien sind ausgeschaltet. Was du eingetragen hast, bleibt gespeichert.'),
            Align(alignment: Alignment.centerLeft, child: _settings()),
          ] else
            ..._parts(stand),
        ],
      ),
    );
  }

  Widget _settings() => TextButton.icon(
    onPressed: () => _push(FoodSettingsScreen(db: db)),
    icon: Symbol(Sym.gear, size: iconSize(context), ink: Palette.of(context).ink, spark: Palette.of(context).ground),
    label: const Text('Einstellungen'),
  );

  List<Widget> _parts(_Stand stand) {
    final span = _range == HistoryRange.week ? 7 : 30;
    final from = daysBefore(stand.day, span - 1);
    final shown = {
      for (final MapEntry(key: day, value: kcal) in stand.days.entries)
        if (day.compareTo(from) >= 0) day: kcal,
    };
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        // oben neben dem Titel bliebe bei großer Schrift von „Kalorien“ nichts übrig
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          runSpacing: 4,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final r in const [HistoryRange.week, HistoryRange.month])
                  ChoiceChip(
                    label: Text(rangeNames[r]!),
                    selected: r == _range,
                    onSelected: (_) => setState(() => _range = r),
                  ),
              ],
            ),
            _settings(),
          ],
        ),
      ),
      if (shown.isEmpty)
        SoftNote('In dieser Zeit ist nichts eingetragen.${stand.days.isEmpty ? '' : ' Wähl oben eine längere.'}')
      else if (!shown.values.any((d) => anyKnown(d.sum)))
        const SoftNote('Die Kalorien aus dieser Zeit sind noch unbekannt.')
      // lauter Nullen ergäben ein leeres Diagramm
      else if (shown.values.any((d) => d.sum.max > 0))
        _Curve(first: from, last: stand.day, days: shown, goal: stand.goal),
      if (shown.values.any((d) => anyKnown(d.sum) || anyMacro(d.macros))) _Grams(last: stand.day, days: shown),
      if (stand.days.values.where((d) => d.sum.max > 0).length < _enough) _ways(stand.signedIn),
      if (shown.isNotEmpty) ...[
        const Heading('Tage', padding: groupHeading),
        Panel(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              for (final MapEntry(key: day, value: kcal) in shown.entries.toList().reversed)
                _DayTile(
                  key: PageStorageKey(day),
                  name: _name(day, stand.day),
                  kcal: kcal,
                  onMeal: (m) => showMealSheet(context, db, widget.live, meal: m, scan: widget.scan),
                ),
            ],
          ),
        ),
      ],
    ];
  }

  String _name(String day, String today) =>
      day.compareTo(daysBefore(today, 1)) >= 0 ? dayName(day, today) : dateLabel(day);

  // danach neu lesen, dort kann er sich an- oder abgemeldet haben
  Future<void> _photo(bool signedIn) async {
    if (signedIn) {
      await showMealSheet(context, db, widget.live, scan: widget.scan);
    } else {
      final page = ServerScreen(widget.scan!.plates!.account, foodOn: true);
      await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => page));
    }
    if (mounted) await _load();
  }

  Widget _ways(bool? signedIn) => SectionCard(
    heading: 'So kommen Werte dazu',
    children: [
      if (signedIn != null)
        _Way(
          icon: Icon(Icons.photo_camera_rounded, size: iconSize(context)),
          word: 'Foto vom Essen',
          note: signedIn
              ? 'Beim Eintragen ganz oben, mit „Foto“ oder „Aus der Galerie“.'
              : 'Dafür musst du dich an deinem Server anmelden.',
          onTap: () => _photo(signedIn),
        ),
      _Way(
        icon: Symbol(Sym.pot, size: iconSize(context), ink: Palette.of(context).ink, spark: Palette.of(context).ground),
        word: 'Gericht anlegen',
        note: 'Aus Zutaten und Mengen rechnet Kriegich, was eine Portion hat.',
        onTap: () => newDish(context, db, widget.recipes, account: widget.scan?.plates?.account),
      ),
      if (widget.scan case final kit?)
        _Way(
          icon: Icon(Icons.qr_code_scanner_rounded, size: iconSize(context)),
          word: 'Packung scannen',
          note: 'Strichcode lesen und sagen, wie viel du gegessen hast.',
          onTap: () => scanMeal(context, db, kit),
        ),
      _Way(
        icon: Icon(Icons.edit_rounded, size: iconSize(context)),
        word: 'Zahl eintragen',
        note: 'Beim Eintragen ganz unten, unter „Kalorien der ganzen Mahlzeit“.',
        onTap: () => showMealSheet(context, db, widget.live, scan: widget.scan),
      ),
    ],
  );
}

class _Way extends StatelessWidget {
  const _Way({required this.icon, required this.word, required this.note, required this.onTap});

  final Widget icon;
  final String word;
  final String note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      OutlinedButton.icon(onPressed: onTap, icon: icon, label: Text(word)),
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 8),
        child: Text(note, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
      ),
    ],
  );
}

class _Curve extends StatelessWidget {
  const _Curve({required this.first, required this.last, required this.days, required this.goal});

  final String first;
  final String last;
  final Map<String, KcalDay> days;
  final int? goal;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft);
    final sums = [for (var d = first; d.compareTo(last) <= 0; d = nextDay(d)) days[d]?.sum];
    // der angefangene Tag zöge den Schnitt herunter
    final mean = dayAverage(
      days: [
        for (final MapEntry(key: day, value: kcal) in days.entries)
          if (day != last) kcal.sum,
      ],
    );
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (mean != null) ...[
            Text(
              'Im Schnitt ${sumText(DaySum(min: mean.min, max: mean.max, unknown: 0))} am Tag',
              style: cardTitle(context),
            ),
            const SizedBox(height: 2),
            Text(
              'Aus ${mean.days} Tagen, an denen alles bekannt ist.'
              '${days.containsKey(last) ? ' Heute zählt noch nicht mit.' : ''}',
              style: small,
            ),
            const SizedBox(height: 14),
          ],
          Semantics(
            key: const ValueKey('kalorien-diagramm'),
            container: true,
            label: _spoken(sums),
            child: Bars(
              first: first,
              last: last,
              height: 128,
              values: [for (final s in sums) s?.min],
              open: {
                for (final (i, s) in sums.indexed)
                  if (s != null && s.unknown > 0) i,
              },
              goal: goal,
            ),
          ),
          const SizedBox(height: 4),
          if (goal case final goal?) ChartKey(ChartMark.goal, 'Ziel ${thousands(goal)}\u00a0kcal'),
          if (sums.any((s) => s != null && s.unknown > 0 && s.min > 0))
            const ChartKey(ChartMark.open, 'Nur der Umriss: Da fehlt noch etwas.'),
        ],
      ),
    );
  }

  String _spoken(List<DaySum?> sums) {
    String count(int n) => n == 1 ? '1 Tag' : '$n Tage';
    final known = [
      for (final s in sums)
        if (s != null && s.max > 0) s,
    ];
    final gaps = sums.where((s) => s != null && s.unknown > 0).length;
    final (low, high) = (known.map((s) => s.min).reduce(min), known.map((s) => s.max).reduce(max));
    return [
      'Diagramm der letzten ${sums.length} Tage.',
      'Mit Werten: ${count(known.length)}, ${low == high ? '' : 'von '}'
          'etwa ${low == high ? '' : '${thousands(low)} bis '}${thousands(high)}\u00a0kcal.',
      if (gaps > 0) 'An ${gaps == 1 ? '1 Tag' : '$gaps Tagen'} fehlt noch etwas.',
      if (goal case final goal?) 'Das Ziel liegt bei ${thousands(goal)}\u00a0kcal.',
      'Darunter stehen die Tage einzeln.',
    ].join(' ');
  }
}

class _Grams extends StatelessWidget {
  const _Grams({required this.last, required this.days});

  final String last;
  final Map<String, KcalDay> days;

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final mean = averageOf([
      for (final MapEntry(key: day, value: kcal) in days.entries)
        if (day != last) kcal.macros,
    ]);
    return SectionCard(
      key: const ValueKey('gramm-im-schnitt'),
      heading: 'Eiweiß, Fett und Kohlenhydrate',
      children: [
        if (mean == null)
          Text('Für einen Schnitt müssen zwei Tage vor heute ganz bekannt sein.', style: small)
        else ...[
          MacroLines(mean),
          Text(
            'Im Schnitt am Tag, je Wert aus den Tagen, an denen er ganz bekannt ist.'
            '${days.containsKey(last) ? ' Heute zählt noch nicht mit.' : ''}',
            style: small,
          ),
        ],
      ],
    );
  }
}

class _DayTile extends StatelessWidget {
  const _DayTile({super.key, required this.name, required this.kcal, required this.onMeal});

  final String name;
  final KcalDay kcal;
  final ValueChanged<Meal> onMeal;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final gaps = {for (final m in kcal.meals) ?gapOf(m)};
    return ExpansionTile(
      tilePadding: const EdgeInsets.fromLTRB(20, 0, 16, 0),
      shape: const Border(),
      collapsedShape: const Border(),
      iconColor: p.inkSoft,
      collapsedIconColor: p.inkSoft,
      expansionAnimationStyle: modalMotion(context),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: Text(name, style: type.titleMedium),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(anyKnown(kcal.sum) ? sumText(kcal.sum) : 'Kalorien unbekannt', style: type.bodyLarge),
          if (anyMacro(kcal.macros)) Text(macroLine(kcal.macros), style: type.bodySmall!.copyWith(color: p.inkSoft)),
          if (gaps.isNotEmpty) Text('Es fehlt: ${gaps.join(', ')}', style: type.bodySmall!.copyWith(color: p.inkSoft)),
        ],
      ),
      children: [
        for (final m in kcal.meals)
          TrackRow(
            area: Area.essen,
            cover: false,
            title: m.meal.name,
            meta: [
              if (m.meal.share case final share?) shareText(share, m.meal.shareKind, pot: m.pot != null),
              kcalText(m.kcal.range) ?? 'Kalorien unbekannt',
            ].join(' · '),
            onTap: () => onMeal(m.meal),
          ),
      ],
    );
  }
}
