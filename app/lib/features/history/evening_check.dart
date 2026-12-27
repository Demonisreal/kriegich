import 'dart:math' show max;

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/signs.dart';
import '../../src/rust/api/therapy.dart' show Complaint, Rated, Substance;
import '../../theme.dart';
import '../help/hotlines.dart';
import '../meds/side_effect_sheet.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../therapy/diary_card.dart';
import '../therapy/questionnaires.dart' show asksElevated;
import '../therapy/ratings.dart';
import '../therapy/skills_screen.dart' show openSkills;
import '../today/today.dart' show daysBefore;
import 'check_fields.dart';
import 'form_sheet.dart';
import 'labels.dart' show afterQuestion, effectsAdded;
import 'scale_part.dart' show PickGrid, PickPill, pickGap;
import 'sleep_diary.dart';

const moodWords = ['sehr schwer', 'schwer', 'geht so', 'gut', 'sehr gut'];
const driveWords = ['kaum', 'wenig', 'etwas', 'gut', 'viel'];
const elevatedQuestion = 'Ungewöhnlich aufgedreht?';

// halbe Stunden, 14 = 7 h
String sleepText(int halves) => nightText(halves * 30);

String nightText(int minutes) =>
    minutes % 60 == 0 ? '${minutes ~/ 60} h' : '${minutes ~/ 60} h ${'${minutes % 60}'.padLeft(2, '0')}';

// ob der Abend-Check überhaupt etwas fragt
bool eveningOn(Setting p) =>
    p.moodOn || p.sleepOn || p.consumptionOn || p.symptomsOn || p.bodyOn || p.ratingsOn || p.dbtOn;

// öffnet sich nur auf Tipp, nie von selbst
Future<bool> showEveningCheck(BuildContext context, AppDb db, String day, {VoidCallback? onUndo}) async {
  final prefs = await db.prefs();
  // abgeschaltete Felder bleiben im Entwurf, sonst löschte „Fertig“ ihre Werte
  final start = (await db.dayLogBefore(day)).draft;
  final today = await db.today();
  final yesterday = day != today;
  final dayBefore = daysBefore(day, 1);
  final consumed = {for (final c in await db.consumptionBetween(dayBefore, dayBefore)) c.kind: c.amount};
  final elevated = prefs.moodOn && await asksElevated(db);
  final effects = await db.medsOn(today) && (await effectMeds(db, today)).isNotEmpty;
  // die Nachher-Frage gilt nur am selben App-Tag, beim Nachtragen von gestern also nie
  final open = prefs.activitiesOn && !yesterday ? await db.openActivities(day) : const <(ActivityRow, String)>[];
  final rated = prefs.ratingsOn ? await loadRatedEntries(db, day) : null;
  final card = prefs.dbtOn ? (fields: await db.liveDiaryFields(), skills: await db.liveSkills()) : null;
  final asked = prefs.signsOn ? await db.askedSigns(day) : const <Sign>[];
  final answers = asked.isEmpty ? const <SignDay>[] : await db.signDaysOn(day);
  if (!context.mounted) return false;

  (DayLogBefore, AskedBefore?)? saved;
  final draft = await showModalBottomSheet<DayLogDraft>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (sheet) => EveningCheck(
      yesterday: yesterday,
      onSideEffect: effects ? () => showSideEffectSheet(sheet, db, day: day) : null,
      onDropEffects: db.deleteSideEffects,
      onSleepDiary: () async {
        final gone = await showSleepDiary(sheet, db, day);
        return (night: (await db.dayLog(day)).$2, gone: gone);
      },
      onKeepNight: (night) => db.restoreSleep(day, night),
      moodOn: prefs.moodOn,
      sleepOn: prefs.sleepOn,
      askElevated: elevated,
      bodyOn: prefs.bodyOn,
      consumptionOn: prefs.consumptionOn,
      symptomsOn: prefs.symptomsOn,
      consumedBefore: consumed,
      open: open,
      ratings: rated?.entries,
      ratePick: rated?.pick,
      card: card,
      onSkills: () async {
        await openSkills(sheet, db);
        return db.liveSkills();
      },
      onHelp: () => openHotlines(sheet, db: db),
      signs: {for (final s in asked) s.id: s.label!},
      signDays: {for (final d in answers) d.signId: d.yes},
      start: start,
      onSave: (draft, yes) async => saved = await db.transaction(
        () async => (
          await db.saveDayLog(day, draft),
          asked.isEmpty ? null : await db.saveSignDays(day, asked: [for (final s in asked) s.id], yes: yes),
        ),
      ),
    ),
  );
  if (draft == null) return false;

  final (before, answered) = saved!;
  if (context.mounted) {
    final byWatch = before.draft.sleepFrom == SleepSource.watch && draft.sleepMin != start.sleepMin;
    snack(
      context,
      byWatch ? 'Eingetragen. Der Schlaf ist von der Uhr.' : 'Eingetragen.',
      undo: () async {
        await db.transaction(() async {
          await db.restoreDayLog(day, before);
          if (answered != null) await db.restoreSignDays(answered);
        });
        onUndo?.call();
      },
    );
  }
  return true;
}

class EveningCheck extends StatefulWidget {
  const EveningCheck({
    super.key,
    required this.start,
    required this.moodOn,
    required this.sleepOn,
    required this.onSave,
    this.askElevated = false,
    this.bodyOn = false,
    this.consumptionOn = false,
    this.symptomsOn = false,
    this.consumedBefore = const {},
    this.yesterday = false,
    this.onSideEffect,
    this.onDropEffects,
    this.onSleepDiary,
    this.onKeepNight,
    this.open = const [],
    this.ratings,
    this.ratePick,
    this.card,
    this.onSkills,
    this.onHelp,
    this.signs = const {},
    this.signDays = const {},
  });

  final DayLogDraft start;
  final bool moodOn;
  final bool sleepOn;
  // yes: eigene Zeichen, die zutrafen
  final Future<void> Function(DayLogDraft draft, Set<String> yes) onSave;
  final bool askElevated;
  final bool bodyOn;
  final bool consumptionOn;
  final bool symptomsOn;
  // Konsum am Tag davor
  final Map<Substance, int> consumedBefore;
  final bool yesterday;
  // nur mit Medikamenten; speichert sofort, unabhängig von „Fertig“
  final Future<List<String>?> Function()? onSideEffect;
  final Future<void> Function(List<String> ids)? onDropEffects;
  // öffnet das Schlaftagebuch; danach der Schlaf dieser Nacht und, falls dort gelöscht, die alte Zeile
  final Future<({SleepRow? night, SleepRow? gone})> Function()? onSleepDiary;
  final Future<void> Function(SleepRow night)? onKeepNight;
  // offene Aktivitäten von heute mit Namen
  final List<(ActivityRow, String)> open;
  // was sich an diesem Tag bewerten lässt; null heißt Bereich aus
  final List<RatedEntry>? ratings;
  final Rated? ratePick;
  // Tagebuchkarte; null heißt Bereich aus
  final DiaryForm? card;
  // öffnet die Skills, danach der neue Stand
  final Future<List<Skill>> Function()? onSkills;
  final VoidCallback? onHelp;
  // eigene Zeichen mit „Abends fragen“, dazu die Antworten, die für den Tag schon dastehen
  final Map<String, String> signs;
  final Map<String, bool> signDays;

  @override
  State<EveningCheck> createState() => _EveningCheckState();
}

class _EveningCheckState extends State<EveningCheck> {
  late int? _mood = widget.start.mood;
  late int? _drive = widget.start.drive;
  late final _word = TextEditingController(text: widget.start.word);
  late bool _wordOpen = widget.start.word != null;
  late bool? _elevated = widget.start.elevated;
  late int? _appetite = widget.start.appetite;
  late Map<Substance, int> _consumption = widget.start.consumption;
  late Map<Complaint, int> _symptoms = widget.start.symptoms;
  // nur zur Anzeige, wenn der Schlaf aus dem Tagebuch oder von der Uhr stammt
  late int? _night = widget.start.sleepMin;
  late SleepSource? _nightFrom = widget.start.sleepFrom;
  SleepRow? _goneNight;
  late int? _sleep = widget.start.sleepMin == null ? null : widget.start.sleepMin! ~/ 30;
  // krumme Werte bleiben stehen, bis jemand den Stepper anfasst
  var _sleepMoved = false;
  // was zusammen eingetragen wurde, geht auch zusammen zurück
  final _effects = <List<String>>[];
  final _after = <String, int>{};
  final _ratings = <Rated, Rating>{};
  late Diary _diary = widget.start.diary;
  late DiaryForm? _card = widget.card;
  late final _yes = {..._yesBefore};
  var _busy = false;
  var _failed = false;

  Iterable<String> get _yesBefore => widget.signs.keys.where((id) => widget.signDays[id] ?? false);

  @override
  void initState() {
    super.initState();
    _word.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _word.dispose();
    super.dispose();
  }

  Future<void> _dropEffect() async {
    final ids = _effects.removeLast();
    setState(() {});
    await widget.onDropEffects?.call(ids);
  }

  Future<void> _openDiary() async {
    final (:night, :gone) = await widget.onSleepDiary!();
    if (!mounted) return;
    setState(() {
      _night = night?.minutes;
      _nightFrom = night?.source;
      _goneNight = gone;
    });
  }

  Future<void> _keepNight() async {
    final night = _goneNight!;
    await widget.onKeepNight!(night);
    if (!mounted) return;
    setState(() {
      _night = night.minutes;
      _nightFrom = night.source;
      _goneNight = null;
    });
  }

  Future<void> _openSkills() async {
    final skills = await widget.onSkills!();
    if (mounted) setState(() => _card = (fields: _card!.fields, skills: skills));
  }

  Rating _loaded(Rated of) => widget.ratings!.firstWhere((e) => e.of == of).rating;

  void _rate(Rated of, Rating rating) => setState(() => _ratings[of] = rating);

  DayLogDraft get _draft {
    final word = _word.text.trim();
    return DayLogDraft(
      mood: _mood,
      drive: _drive,
      word: word.isEmpty ? null : word,
      sleepMin: !_sleepMoved ? widget.start.sleepMin : (_sleep == null ? null : _sleep! * 30),
      sleepFrom: widget.start.sleepFrom,
      elevated: _elevated,
      appetite: _appetite,
      consumption: _consumption,
      symptoms: _symptoms,
      after: {..._after},
      // zurück auf dem alten Stand ist keine Änderung
      ratings: {
        for (final MapEntry(key: of, value: rating) in _ratings.entries)
          if (rating != _loaded(of)) of: rating,
      },
      diary: _diary,
    );
  }

  Future<void> _done() async {
    final draft = _draft;
    // „Fertig“ ohne einen Tipp heißt bei den Zeichen nein, auch das ist eine Antwort
    final asked = widget.signs.keys.any((id) => widget.signDays[id] != _yes.contains(id));
    if (draft == widget.start && !asked) return Navigator.pop(context);
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onSave(draft, _yes);
      if (mounted) closeRoute(context, draft);
    } catch (e) {
      logCause('Abend-Check nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final rated = [
      for (final e in widget.ratings ?? const <RatedEntry>[])
        (of: e.of, name: e.name, rating: _ratings[e.of] ?? e.rating),
    ];
    // sonst stünde über „Fertig“ gar nichts
    final onlyRatings =
        widget.ratings != null &&
        rated.isEmpty &&
        _card == null &&
        widget.signs.isEmpty &&
        !(widget.moodOn || widget.sleepOn || widget.bodyOn || widget.consumptionOn || widget.symptomsOn);

    return FormSheet(
      changed: _draft != widget.start || !setEquals(_yes, {..._yesBefore}),
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _busy ? null : _done,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Fertig'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(widget.yesterday ? 'Wie war gestern?' : 'Wie war dein Tag?', style: type.headlineSmall),
        ),
        const SizedBox(height: 4),
        Text('Alles ist freiwillig.', style: soft),
        if (widget.moodOn) ...[
          const Heading('Stimmung'),
          MoodPills(words: moodWords, picked: _mood, onPick: (v) => setState(() => _mood = v)),
          const SizedBox(height: 8),
          if (_wordOpen) ...[
            if (widget.start.word == null) FillChips(names: dayWords, text: _word),
            Semantics(
              label: 'Ein Wort dazu',
              child: TextField(
                controller: _word,
                maxLength: 40,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hintText: 'Eigenes Wort', counterText: ''),
              ),
            ),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: MarkedChip(Icons.add_rounded, 'Ein Wort dazu', onPressed: () => setState(() => _wordOpen = true)),
            ),
          const Heading('Antrieb'),
          MoodPills(words: driveWords, picked: _drive, onPick: (v) => setState(() => _drive = v)),
          if (widget.askElevated) ...[
            const Heading(elevatedQuestion),
            MoodPills(
              about: elevatedQuestion,
              words: const ['ja', 'nein'],
              picked: switch (_elevated) {
                null => null,
                true => 1,
                false => 2,
              },
              onPick: (v) => setState(() => _elevated = v == null ? null : v == 1),
            ),
          ],
        ],
        if (widget.sleepOn) ...[
          Heading(widget.yesterday ? 'Schlaf die Nacht davor' : 'Schlaf letzte Nacht'),
          if (_goneNight != null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                Semantics(liveRegion: true, child: Text('Eintrag gelöscht.', style: soft)),
                TextButton(
                  onPressed: _keepNight,
                  child: const Text('Rückgängig', semanticsLabel: 'Gelöschten Schlaf zurückholen'),
                ),
              ],
            )
          else if (widget.start.sleepTimed && _night != null)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                Text(
                  '${nightText(_night!)} · ${_nightFrom == SleepSource.watch ? 'von der Uhr' : 'aus dem Schlaftagebuch'}',
                  style: type.bodyLarge,
                ),
                TextButton.icon(
                  onPressed: _openDiary,
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: const Text('Ändern', semanticsLabel: 'Schlaf ändern'),
                ),
              ],
            )
          else
            ClearableStepper(
              label: 'Schlaf',
              count: _sleep,
              max: 28,
              start: 14,
              text: sleepText,
              lessTip: 'Eine halbe Stunde weniger',
              moreTip: 'Eine halbe Stunde mehr',
              onChanged: (n) => setState(() {
                _sleep = n;
                _sleepMoved = true;
              }),
            ),
        ],
        if (widget.signs.isNotEmpty) ...[
          Heading(widget.yesterday ? 'Traf gestern etwas davon zu?' : 'Traf heute etwas davon zu?'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(key: id, value: label) in widget.signs.entries)
                PickChip(
                  label,
                  selected: _yes.contains(id),
                  onSelected: (on) => setState(() => on ? _yes.add(id) : _yes.remove(id)),
                ),
            ],
          ),
        ],
        if (widget.onSideEffect case final add?) ...[
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerLeft,
            child: MarkedChip(
              Icons.add_rounded,
              'Nebenwirkung',
              onPressed: () async {
                final ids = await add();
                if (ids != null && mounted) setState(() => _effects.add(ids));
              },
            ),
          ),
          // eine Snackbar läge unter diesem Sheet, darum steht Rückgängig hier
          if (_effects.isNotEmpty)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(effectsAdded(_effects.expand((ids) => ids).length), style: soft),
                ),
                TextButton(
                  onPressed: _dropEffect,
                  child: Text(
                    'Rückgängig',
                    semanticsLabel: switch (_effects.last.length) {
                      1 => 'Letzte Nebenwirkung zurücknehmen',
                      final n => 'Letzte $n Nebenwirkungen zurücknehmen',
                    },
                  ),
                ),
              ],
            ),
        ],
        for (final (row, name) in widget.open) ...[
          Heading(afterQuestion(name)),
          MoodPills(
            words: moodWords,
            picked: _after[row.id],
            onPick: (v) => setState(() => v == null ? _after.remove(row.id) : _after[row.id] = v),
          ),
        ],
        if ((widget.moodOn || widget.sleepOn || widget.open.isNotEmpty) &&
            (widget.bodyOn || widget.consumptionOn || widget.symptomsOn || rated.isNotEmpty || _card != null))
          const Heading('Weiteres', padding: EdgeInsets.only(top: 28, bottom: 4)),
        if (widget.bodyOn) AppetiteFold(level: _appetite, onChanged: (v) => setState(() => _appetite = v)),
        if (widget.consumptionOn)
          ConsumptionRow(
            amounts: _consumption,
            before: widget.consumedBefore,
            yesterday: widget.yesterday,
            onChanged: (amounts) => setState(() => _consumption = amounts),
          ),
        if (widget.symptomsOn) SymptomRow(strengths: _symptoms, onChanged: (felt) => setState(() => _symptoms = felt)),
        if (rated.isNotEmpty) DayRatings(entries: rated, pick: widget.ratePick, onChanged: _rate),
        if (_card case final form?)
          DiaryFold(
            form: form,
            diary: _diary,
            onChanged: (d) => setState(() => _diary = d),
            onSkills: _openSkills,
            onHelp: widget.onHelp!,
          ),
        if (onlyRatings) ...[const SizedBox(height: 12), Text('Zum Bewerten ist noch nichts da.', style: soft)],
      ],
    );
  }
}

// Werte 1 bis 5; noch mal tippen hebt die Wahl auf
class MoodPills extends StatelessWidget {
  const MoodPills({super.key, required this.words, required this.picked, required this.onPick, this.about});

  final List<String> words;
  final int? picked;
  final ValueChanged<int?> onPick;
  // liest TalkBack vor jedem Wort, wenn dieselben Wörter mehrmals im Formular stehen
  final String? about;

  // breitestes Einzelwort, so wie die Pille es setzt; im Raster bleiben links und rechts mindestens 5 frei
  double _widest(BuildContext context) {
    final painter = TextPainter(textDirection: TextDirection.ltr, textScaler: MediaQuery.textScalerOf(context));
    var widest = 0.0;
    for (final word in words.expand((w) => w.split(' '))) {
      painter
        ..text = TextSpan(text: word, style: ChipTheme.of(context).labelStyle)
        ..layout();
      widest = max(widest, painter.width);
    }
    painter.dispose();
    return widest;
  }

  @override
  Widget build(BuildContext context) {
    List<Widget> pills({required bool fill}) => [
      for (final (i, w) in words.indexed)
        PickPill(
          word: w,
          spoken: about == null ? null : '$about, $w',
          picked: picked == i + 1,
          onPick: (on) => onPick(on ? i + 1 : null),
          fill: fill,
        ),
    ];
    return LayoutBuilder(
      builder: (context, box) => _widest(context) + 10 > (box.maxWidth - 4 * pickGap) / 5
          ? Wrap(spacing: 8, runSpacing: 8, children: pills(fill: false))
          : PickGrid(columns: 5, pills: pills(fill: true)),
    );
  }
}
