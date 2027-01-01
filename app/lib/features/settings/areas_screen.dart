import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/signs.dart';
import '../../theme.dart';
import '../../watch/watch.dart';
import '../ask/ask_labels.dart' show askHeading, askOff;
import '../bath/bath_screen.dart' show bathHeading, bathOff;
import '../car/car.dart' show carHeading, carOff;
import '../climb/climb.dart' show climbHeading, climbOff;
import '../food/batch.dart' show batchHeading, batchOff;
import '../food/food.dart' show foodHeading, foodOff;
import '../food/in_shop.dart' show shopHeading, shopOff;
import '../fridge/fridge.dart' show fridgeHeading, fridgeOff;
import '../gifts/gifts.dart' show giftsHeading, giftsOff;
import '../health/health.dart' show healthHeading, healthOff;
import '../history/labels.dart' hide monthHeading;
import '../household/rooms.dart';
import '../household/setup_screen.dart';
import '../hut/hut.dart' show hutHeading, hutOff;
import '../ideas/ideas.dart' show ideasHeading, ideasOff;
import '../journey/journey.dart' show journeysHeading, journeysOff;
import '../learn/learn_screen.dart' show learnHeading, learnOff;
import '../makeover/makeover.dart' show makeoverHeading, makeoverOff;
import '../map/ways.dart' show mapHeading, mapOff;
import '../money/money.dart' show moneyHeading, moneyOff;
import '../month/month_screen.dart' show monthHeading, monthOff;
import '../outing/outing.dart' show outingHeading, outingOff;
import '../pair/pair.dart' show pairHeading, pairOff;
import '../plants/plants.dart' show plantsHeading, plantsOff;
import '../prices/prices.dart' show pricesHeading, pricesOff;
import '../pulse/labels.dart' show beatName, beatOff, moveHeading, pulseOff;
import '../purchases/purchases.dart' show lowHeading, lowOff, scanHeading, scanOff;
import '../cabinet/cabinet.dart' show cabinetHeading, cabinetOff;
import '../energy/energy.dart' show energyHeading, energyOff;
import '../sky/sky.dart' show skyHeading, skyOff;
import '../savings/savings.dart' show savingsHeading, savingsOff;
import '../shell/suggestions.dart';
import '../signs/signs.dart' show myPlan, signsOff;
import '../sleep/labels.dart' show sleepPlanName, sleepPlanOff;
import '../stash/stash.dart' show stashHeading, stashOff;
import '../therapy/questionnaires.dart';
import '../trips/trips.dart' show tripsHeading, tripsOff;
import '../tv/tv.dart' show tvHeading, tvOff;
import '../visit/visit.dart' show visitHeading, visitNote, visitOff;
import '../wardrobe/wardrobe.dart' show wardrobeHeading, wardrobeOff;
import '../week_plan/week_plan.dart' show weekPlanHeading, weekPlanNote, weekPlanOff;
import 'area_row.dart';
import 'watch_panel.dart';

class AreasScreen extends StatefulWidget {
  const AreasScreen({super.key, required this.db, required this.boegen, this.watch});

  final AppDb db;
  final LoadBoegen boegen;
  final Watch? watch;

  @override
  State<AreasScreen> createState() => _AreasScreenState();
}

typedef _Area = ({String name, String off, String? note, bool on, SettingsCompanion Function(bool on) change});

const _diary = 'Schlaftagebuch am Morgen';
const watchName = 'Schlaf von der Uhr';
const _inset = {_diary, watchName, beatName};
// steht einmal über der Gruppe, die Zeilen sagen nur noch das Übrige
const _checkOff = 'Aus heißt: Der Abend-Check fragt nicht danach.';

// alle außer Medikamenten und Bögen, geordnet wie „Mehr“; daraus entstehen die Seite und „x von y an“
Map<String, List<_Area>> _groups(Setting p) => {
  'Nachsehen': [
    (name: askHeading, off: askOff, note: null, on: p.askOn, change: (on) => SettingsCompanion(askOn: Value(on))),
  ],
  'Zuhause': [
    (
      name: weekPlanHeading,
      off: weekPlanOff,
      note: weekPlanNote,
      on: p.weekPlanOn,
      change: (on) => SettingsCompanion(weekPlanOn: Value(on)),
    ),
    (
      name: householdHeading,
      off: householdOff,
      note: null,
      on: p.householdOn,
      change: (on) => SettingsCompanion(householdOn: Value(on)),
    ),
    (name: foodHeading, off: foodOff, note: null, on: p.foodOn, change: (on) => SettingsCompanion(foodOn: Value(on))),
    if (p.foodOn) ...[
      (name: shopHeading, off: shopOff, note: null, on: p.shopOn, change: (on) => SettingsCompanion(shopOn: Value(on))),
      (name: lowHeading, off: lowOff, note: null, on: p.lowOn, change: (on) => SettingsCompanion(lowOn: Value(on))),
      (
        name: scanHeading,
        off: scanOff,
        note: null,
        on: p.receiptsOn,
        change: (on) => SettingsCompanion(receiptsOn: Value(on)),
      ),
      (
        name: batchHeading,
        off: batchOff,
        note: null,
        on: p.batchOn,
        change: (on) => SettingsCompanion(batchOn: Value(on)),
      ),
      (
        name: fridgeHeading,
        off: fridgeOff,
        note: null,
        on: p.fridgeOn,
        change: (on) => SettingsCompanion(fridgeOn: Value(on)),
      ),
    ],
    (
      name: stashHeading,
      off: stashOff,
      note: null,
      on: p.stashOn,
      change: (on) => SettingsCompanion(stashOn: Value(on)),
    ),
    if (p.foodOn)
      (
        name: pricesHeading,
        off: pricesOff,
        note: null,
        on: p.pricesOn,
        change: (on) => SettingsCompanion(pricesOn: Value(on)),
      ),
    (
      name: moneyHeading,
      off: moneyOff,
      note: null,
      on: p.moneyOn,
      change: (on) => SettingsCompanion(moneyOn: Value(on)),
    ),
    (
      name: energyHeading,
      off: energyOff,
      note: null,
      on: p.energyOn,
      change: (on) => SettingsCompanion(energyOn: Value(on)),
    ),
    (
      name: savingsHeading,
      off: savingsOff,
      note: null,
      on: p.savingsOn,
      change: (on) => SettingsCompanion(savingsOn: Value(on)),
    ),
    (
      name: plantsHeading,
      off: plantsOff,
      note: null,
      on: p.plantsOn,
      change: (on) => SettingsCompanion(plantsOn: Value(on)),
    ),
    (
      name: wardrobeHeading,
      off: wardrobeOff,
      note: null,
      on: p.wardrobeOn,
      change: (on) => SettingsCompanion(wardrobeOn: Value(on)),
    ),
    (
      name: makeoverHeading,
      off: makeoverOff,
      note: null,
      on: p.makeoverOn,
      change: (on) => SettingsCompanion(makeoverOn: Value(on)),
    ),
  ],
  'Unterwegs und Leute': [
    (
      name: tripsHeading,
      off: tripsOff,
      note: null,
      on: p.tripsOn,
      change: (on) => SettingsCompanion(tripsOn: Value(on)),
    ),
    (
      name: outingHeading,
      off: outingOff,
      note: null,
      on: p.outingsOn,
      change: (on) => SettingsCompanion(outingsOn: Value(on)),
    ),
    (
      name: journeysHeading,
      off: journeysOff,
      note: null,
      on: p.journeyOn,
      change: (on) => SettingsCompanion(journeyOn: Value(on)),
    ),
    (name: mapHeading, off: mapOff, note: null, on: p.mapOn, change: (on) => SettingsCompanion(mapOn: Value(on))),
    (
      name: climbHeading,
      off: climbOff,
      note: null,
      on: p.climbOn,
      change: (on) => SettingsCompanion(climbOn: Value(on)),
    ),
    (name: hutHeading, off: hutOff, note: null, on: p.hutOn, change: (on) => SettingsCompanion(hutOn: Value(on))),
    (
      name: visitHeading,
      off: visitOff,
      note: visitNote,
      on: p.visitOn,
      change: (on) => SettingsCompanion(visitOn: Value(on)),
    ),
    (
      name: pairHeading,
      off: pairOff,
      note: null,
      on: p.togetherOn,
      change: (on) => SettingsCompanion(togetherOn: Value(on)),
    ),
    (
      name: giftsHeading,
      off: giftsOff,
      note: null,
      on: p.giftsOn,
      change: (on) => SettingsCompanion(giftsOn: Value(on)),
    ),
    (name: carHeading, off: carOff, note: null, on: p.carOn, change: (on) => SettingsCompanion(carOn: Value(on))),
  ],
  'Für dich': [
    (
      name: ideasHeading,
      off: ideasOff,
      note: null,
      on: p.ideasOn,
      change: (on) => SettingsCompanion(ideasOn: Value(on)),
    ),
    (
      name: activitiesHeading,
      off: activitiesOff,
      note: null,
      on: p.activitiesOn,
      change: (on) => SettingsCompanion(activitiesOn: Value(on)),
    ),
    (name: tvHeading, off: tvOff, note: null, on: p.tvOn, change: (on) => SettingsCompanion(tvOn: Value(on))),
    (
      name: learnHeading,
      off: learnOff,
      note: null,
      on: p.learnOn,
      change: (on) => SettingsCompanion(learnOn: Value(on)),
    ),
    (
      name: monthHeading,
      off: monthOff,
      note: null,
      on: p.monthOn,
      change: (on) => SettingsCompanion(monthOn: Value(on)),
    ),
    (name: skyHeading, off: skyOff, note: null, on: p.skyOn, change: (on) => SettingsCompanion(skyOn: Value(on))),
    (
      name: 'Wochenrückblick',
      off: weekReviewOff,
      note: null,
      on: p.weekReviewOn,
      change: (on) => SettingsCompanion(weekReviewOn: Value(on)),
    ),
  ],
  'Abend-Check': [
    (
      name: 'Stimmung',
      off: 'Aus heißt: keine Frage nach der Stimmung, kein Zusammenhang im Verlauf.',
      note: 'Auch der Zusammenhang im Verlauf',
      on: p.moodOn,
      change: (on) => SettingsCompanion(moodOn: Value(on)),
    ),
    (
      name: 'Schlaf',
      off: 'Aus heißt: keine Frage nach dem Schlaf.',
      note: '',
      on: p.sleepOn,
      change: (on) => SettingsCompanion(sleepOn: Value(on)),
    ),
    if (p.sleepOn)
      (
        name: _diary,
        off: 'Aus heißt: keine Frage nach der Nacht in Heute.',
        note: null,
        on: p.sleepDiaryOn,
        change: (on) => SettingsCompanion(sleepDiaryOn: Value(on)),
      ),
    if (p.sleepOn)
      (
        name: watchName,
        off: 'Kommt über Samsung Health und Health Connect und bleibt auf diesem Handy. Aus heißt: Du trägst ihn selbst ein.',
        note: null,
        on: p.watchOn,
        change: (on) => SettingsCompanion(watchOn: Value(on)),
      ),
    (
      name: consumptionHeading,
      off: 'Aus heißt: keine Frage nach Koffein, Alkohol und Nikotin.',
      note: 'Koffein, Alkohol, Nikotin',
      on: p.consumptionOn,
      change: (on) => SettingsCompanion(consumptionOn: Value(on)),
    ),
    (
      name: symptomsHeading,
      off: 'Aus heißt: keine Frage nach Kopf, Magen, Herzrasen und Zittern.',
      note: 'Kopf, Magen, Herzrasen, Zittern',
      on: p.symptomsOn,
      change: (on) => SettingsCompanion(symptomsOn: Value(on)),
    ),
    (
      name: bodyHeading,
      off: 'Aus heißt: keine Frage nach dem Appetit, kein Gewicht im Verlauf.',
      note: 'Auch das Gewicht im Verlauf',
      on: p.bodyOn,
      change: (on) => SettingsCompanion(bodyOn: Value(on)),
    ),
  ],
  'Gesundheit': [
    (
      name: apptsHeading,
      off: apptsOff,
      note: null,
      on: p.apptsOn,
      change: (on) => SettingsCompanion(apptsOn: Value(on)),
    ),
    (
      name: sleepPlanName,
      off: sleepPlanOff,
      note: null,
      on: p.sleepPlanOn,
      change: (on) => SettingsCompanion(sleepPlanOn: Value(on)),
    ),
    (name: bathHeading, off: bathOff, note: null, on: p.bathOn, change: (on) => SettingsCompanion(bathOn: Value(on))),
    (
      name: moveHeading,
      off: pulseOff,
      note: null,
      on: p.pulseOn,
      change: (on) => SettingsCompanion(pulseOn: Value(on)),
    ),
    if (p.pulseOn)
      (
        name: beatName,
        off: beatOff,
        note: null,
        on: p.pulseShown,
        change: (on) => SettingsCompanion(pulseShown: Value(on)),
      ),
    (name: myPlan, off: signsOff, note: null, on: p.signsOn, change: (on) => SettingsCompanion(signsOn: Value(on))),
    (
      name: healthHeading,
      off: healthOff,
      note: null,
      on: p.healthOn,
      change: (on) => SettingsCompanion(healthOn: Value(on)),
    ),
    (
      name: cabinetHeading,
      off: cabinetOff,
      note: null,
      on: p.cabinetOn,
      change: (on) => SettingsCompanion(cabinetOn: Value(on)),
    ),
    (
      name: 'Angst-Protokoll',
      off: 'Aus heißt: kein Eintrag auf der Hilfe-Seite.',
      note: null,
      on: p.anxietyOn,
      change: (on) => SettingsCompanion(anxietyOn: Value(on)),
    ),
  ],
  'Therapie': [
    // ohne Termine gibt es keine Stunde
    if (p.apptsOn)
      (
        name: sessionHeading,
        off: 'Aus heißt: keine Frage, wie die Stunde war.',
        note: null,
        on: p.sessionOn,
        change: (on) => SettingsCompanion(sessionOn: Value(on)),
      ),
    (
      name: homeworkHeading,
      off: 'Aus heißt: Hausaufgaben sind Aufgaben wie alle anderen.',
      note: null,
      on: p.homeworkOn,
      change: (on) => SettingsCompanion(homeworkOn: Value(on)),
    ),
    (
      name: situationsHeading,
      off: 'Aus heißt: keine Situationen unter Therapie.',
      note: null,
      on: p.situationsOn,
      change: (on) => SettingsCompanion(situationsOn: Value(on)),
    ),
    (
      name: ratingsHeading,
      off: 'Nur für Hausaufgaben und Aktivitäten. Aus heißt: keine Frage danach im Abend-Check.',
      note: null,
      on: p.ratingsOn,
      change: (on) => SettingsCompanion(ratingsOn: Value(on)),
    ),
    (name: dbtName, off: dbtOff, note: null, on: p.dbtOn, change: (on) => SettingsCompanion(dbtOn: Value(on))),
  ],
};

Future<(int, int)> areasOn(AppDb db, Setting prefs, LoadBoegen boegen) async {
  final all = [
    await db.medsOn(await db.today()),
    if ((await boegen()).isNotEmpty) prefs.questionnairesOn,
    for (final areas in _groups(prefs).values)
      for (final a in areas) a.on,
  ];
  return (all.where((on) => on).length, all.length);
}

class _AreasScreenState extends State<AreasScreen> {
  Setting? _prefs;
  var _medsOn = false;
  // Bögen liegen keine bei, eigene kommen nach assets/questionnaires
  var _anyForms = false;
  // wer aus Health Connect zurückkommt, soll den neuen Stand sehen
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
    widget.watch?.refresh();
    _life = AppLifecycleListener(onResume: () => widget.watch?.refresh(soon: true));
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await db.prefs();
    final medsOn = await db.medsOn(await db.today());
    final forms = await widget.boegen();
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _medsOn = medsOn;
      _anyForms = forms.isNotEmpty;
    });
  }

  Future<void> _switchMeds(bool on) async {
    setState(() => _medsOn = on);
    await switchMeds(context, db, on, onUndo: _load);
  }

  void _switchForms(bool on) {
    setState(() => _prefs = _prefs!.copyWith(questionnairesOn: on));
    switchBoegen(db, widget.boegen, on);
  }

  Future<void> _save(SettingsCompanion change) async {
    setState(() => _prefs = _prefs!.copyWithCompanion(change));
    if (change.dbtOn.present) return db.setDbtOn(change.dbtOn.value);
    if (change.signsOn.present) return db.setSignsOn(change.signsOn.value, today: await db.today());
    if ((widget.watch, change.watchOn) case (final watch?, Value(present: true, value: final on))) {
      return watch.setOn(on);
    }
    await db.savePrefs(change);
    // mit „Schlaf“ geht auch die Uhr an oder aus
    unawaited(widget.watch?.refresh());
    if (change.householdOn == const Value(true) && (await db.liveRooms()).isEmpty && mounted) {
      await openSetup(context, db);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Bereiche')),
      body: switch (_prefs) {
        null => null,
        final prefs => ListView(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
          children: [
            for (final MapEntry(key: group, value: areas) in _groups(prefs).entries) ...[
              Heading(group, padding: EdgeInsets.only(top: group == 'Nachsehen' ? 8 : 28, bottom: 4)),
              if (group == 'Gesundheit') ...[
                AreaRow(name: 'Medikamente in Kriegich', off: medsOff, on: _medsOn, onChanged: _switchMeds),
                if (_anyForms)
                  AreaRow(name: 'Fragebögen', off: formsOff, on: prefs.questionnairesOn, onChanged: _switchForms),
              ],
              if (group == 'Abend-Check')
                Text(
                  _checkOff,
                  style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
                ),
              for (final a in areas) ...[
                Padding(
                  key: ValueKey(a.name),
                  // gehört zum Schalter darüber; bei großer Schrift braucht das Wort die ganze Breite
                  padding: EdgeInsets.only(
                    left: _inset.contains(a.name) && MediaQuery.textScalerOf(context).scale(10) < 15 ? 16 : 0,
                  ),
                  child: AreaRow(
                    name: a.name,
                    off: a.off,
                    note: a.note,
                    on: a.on,
                    onChanged: (on) => _save(a.change(on)),
                  ),
                ),
                if ((a.name, a.on, widget.watch) case (watchName, true, final watch?)) WatchPanel(watch),
              ],
            ],
            const Heading('Belohnungen', padding: EdgeInsets.only(top: 28, bottom: 4)),
            _Rewards(db: db),
          ],
        ),
      },
    );
  }
}

// je Grenze ein Feld, gespeichert beim Verlassen wie die Stichwörter
class _Rewards extends StatefulWidget {
  const _Rewards({required this.db});

  final AppDb db;

  @override
  State<_Rewards> createState() => _RewardsState();
}

class _RewardsState extends State<_Rewards> {
  final _fields = {for (final t in milestoneTotals) t: TextEditingController()};
  final _saved = <int, String>{};
  late final _focus = {for (final t in milestoneTotals) t: FocusNode()..addListener(() => _leave(t))};

  @override
  void initState() {
    super.initState();
    widget.db.milestoneRows().then((rows) {
      if (!mounted) return;
      for (final MapEntry(key: t, value: row) in rows.entries) {
        _saved[t] = row.reward;
        _fields[t]?.text = row.reward;
      }
    });
  }

  @override
  void dispose() {
    for (final t in milestoneTotals) {
      _save(t);
      _fields[t]!.dispose();
      _focus[t]!.dispose();
    }
    super.dispose();
  }

  void _leave(int total) {
    if (!_focus[total]!.hasFocus) _save(total);
  }

  void _save(int total) {
    final reward = _fields[total]!.text.trim();
    if (reward == (_saved[total] ?? '')) return;
    _saved[total] = reward;
    widget.db.saveReward(total, reward);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final t in milestoneTotals) ...[
          const SizedBox(height: 12),
          Text('Belohnung bei $t Tagen', style: type.titleMedium),
          const SizedBox(height: 8),
          FillChips(names: rewardIdeas[t]!, text: _fields[t]!, onPicked: () => _save(t)),
          Semantics(
            label: 'Belohnung bei $t Tagen',
            child: TextField(
              controller: _fields[t],
              focusNode: _focus[t],
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(hintText: 'Etwas anderes'),
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text('Steht da, wenn du so viele Tage geschafft hast.', style: note),
      ],
    );
  }
}
