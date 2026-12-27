import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show LengthLimitingTextInputFormatter, TextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/proofs.dart';
import '../../src/rust/api/tag.dart';
import '../../src/rust/api/tasks.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../household/minutes_field.dart';
import '../household/rooms.dart';
import '../proof/labels.dart' show minutesWord;
import '../proof/proofs_screen.dart';
import '../round/labels.dart' show roundWord;
import '../round/round_scope.dart';
import '../round/round_sheet.dart' show openRound;
import '../shell/pick_time.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart';
import '../today/today.dart' show askedProof, ruleOf;
import '../today/track.dart';
import 'count_stepper.dart';
import 'labels.dart';
import 'shift_sheet.dart';
import 'templates.dart';

class _Step {
  _Step(String title, {this.id, this.from}) : ctrl = TextEditingController(text: title);

  final String? id;
  // so stand er in der Vorlage, null bei eigenen
  final String? from;
  final TextEditingController ctrl;
  final key = UniqueKey();
}

final _cueLimit = TextInputFormatter.withFunction((old, typed) {
  // wer das „Wenn“ weglöscht, verlöre sonst hinten Text
  if (typed.text.length <= old.text.length) return typed;
  final lead = typed.text.characters.length - withoutWenn(typed.text).characters.length;
  return LengthLimitingTextInputFormatter(maxCue + lead).formatEditUpdate(old, typed);
});

typedef Edited = ({String id, bool deleted});

class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key, required this.db, required this.prefs, this.task, this.steps = const []});

  final AppDb db;
  final Setting prefs;
  final Task? task;
  final List<Subtask> steps;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  late final _title = TextEditingController(text: widget.task?.title ?? '');
  final _titleFocus = FocusNode();
  final _newStep = TextEditingController();
  late final _cue = TextEditingController(text: widget.task?.cue ?? '');
  late var _area = widget.task?.area ?? Area.sonstiges;
  // ohne Raum wird aus „bei Gelegenheit“ wieder „alle … Tage“
  late var _kind = switch (widget.task?.repeatKind) {
    null => RepeatKind.daily,
    RepeatKind.loose => RepeatKind.everyNDays,
    final kind => kind,
  };
  late var _weekdays = widget.task?.weekdays ?? 0;
  // tägliche Aufgaben tragen perWeek 0, umgestellt auf „Pro Woche“ wäre sie sonst nie fällig
  late var _perWeek = (widget.task?.perWeek ?? 0).clamp(1, 7);
  late var _everyN = switch (widget.task?.everyN) {
    null || 0 => 7,
    final n => n,
  };
  late var _time = widget.task?.timeMin;
  late var _sync = widget.task?.calendarSync ?? false;
  late var _reminder = widget.task?.reminderLevel ?? widget.prefs.reminderLevel;
  late final Proof _asked = switch (widget.task) {
    null => Proof.none,
    final task => askedProof(task),
  };
  late var _proof = _asked;
  late var _timerMin = widget.task?.timerMin ?? 10;
  var _hasProofs = false;
  final _rounds = TapPause();
  var _hasPlace = false;
  late var _homework = widget.task?.homework ?? false;
  late var _room = widget.task?.roomId;
  late var _minutes = widget.task?.minutes;
  List<Room> _rooms = const [];
  late var _steps = [for (final s in widget.steps) _Step(s.title, id: s.id)];
  List<TemplateGroup> _groups = [];
  bool _busy = false;
  // erst nach dem ersten Tipp auf „Speichern“ sagen, was fehlt
  bool _tried = false;
  late final String _start;
  DueInfo? _due;
  // „Weggelegt“ oder „Wieder dran am …“, null ohne Verschieben
  String? _away;
  StreamSubscription<void>? _changes;
  // „Wieder dran am …“ hängt am App-Tag, der über Nacht wechseln kann
  AppLifecycleListener? _life;

  bool get _isNew => widget.task == null;

  String? get _inRoom => _area == Area.haushalt ? _room : null;

  RepeatRule get _rule => RepeatRule(
    kind: _inRoom == null ? _kind : RepeatKind.loose,
    weekdays: _inRoom == null && _kind == RepeatKind.weekdays ? _weekdays : 0,
    perWeek: _inRoom == null && _kind == RepeatKind.perWeek ? _perWeek : 0,
    everyN: _inRoom != null || _kind == RepeatKind.everyNDays ? _everyN : 0,
  );

  bool get _newRule => !_isNew && _rule != ruleOf(widget.task!);

  @override
  void initState() {
    super.initState();
    _start = _shape();
    _title.addListener(() => setState(() {}));
    _cue.addListener(() => setState(() {}));
    if (_isNew) loadTemplates(db: widget.db).then((g) => mounted ? setState(() => _groups = g) : null);
    if (widget.prefs.householdOn) widget.db.liveRooms().then((r) => mounted ? setState(() => _rooms = r) : null);
    if (_isNew) return;
    _changes = widget.db.changes.listen((_) {
      _loadDue();
      _loadPlace();
    });
    _life = AppLifecycleListener(onResume: _loadDue);
    _loadDue();
    _loadProofs();
    _loadPlace();
  }

  Future<void> _loadPlace() async {
    try {
      final id = (await widget.db.task(widget.task!.id)).placeId;
      final place = id == null ? null : await widget.db.place(id);
      if (mounted) setState(() => _hasPlace = place != null);
    } catch (e) {
      logCause('Ort nicht geladen', e);
    }
  }

  // schreibt sofort, wie das Verschieben
  Future<void> _forgetPlace() async {
    if (!_hasPlace) return;
    setState(() => _hasPlace = false);
    try {
      final back = await widget.db.forgetPlace(widget.task!.id);
      if (mounted) snack(context, 'Ort vergessen.', undo: back);
    } catch (e) {
      logCause('Ort nicht vergessen', e);
      if (!mounted) return;
      setState(() => _hasPlace = true);
      snack(context, notSaved);
    }
  }

  Future<void> _loadProofs() async {
    try {
      final proofs = await widget.db.proofsOf(widget.task!.id);
      if (mounted && proofs.isNotEmpty) setState(() => _hasProofs = true);
    } catch (e) {
      logCause('Nachweise nicht geladen', e);
    }
  }

  @override
  void dispose() {
    _changes?.cancel();
    _life?.dispose();
    _title.dispose();
    _titleFocus.dispose();
    _newStep.dispose();
    _cue.dispose();
    for (final s in _steps) {
      s.ctrl.dispose();
    }
    super.dispose();
  }

  String? get _missing {
    if (_title.text.trim().isEmpty) return 'Gib der Aufgabe noch einen Namen.';
    final noDay = _kind == RepeatKind.weekdays && _weekdays == 0;
    if (_inRoom == null && noDay) return 'Such dir noch mindestens einen Tag aus.';
    return null;
  }

  // alles, was beim Zurück verloren ginge
  String _shape() => [
    _title.text.trim(),
    cueText(_cue.text),
    _area,
    _kind,
    _weekdays,
    _perWeek,
    _everyN,
    _time,
    _sync,
    _reminder,
    _proof,
    if (_proof == Proof.timer) _timerMin,
    _homework,
    _inRoom,
    _minutes,
    for (final s in _steps) '${s.id}:${s.ctrl.text.trim()}',
    _newStep.text.trim(),
  ].join('\n');

  void _apply(Template t) {
    // Eigenes und Geändertes bleibt, nur der unberührte Rest der vorigen Vorlage geht
    final old = [
      for (final s in _steps)
        if (s.from == s.ctrl.text || s.ctrl.text.trim().isEmpty) s,
    ];
    final kept = [
      for (final s in _steps)
        if (!old.contains(s)) s,
    ];
    final have = {for (final s in kept) s.ctrl.text.trim().toLowerCase()};
    // die TextFields hängen noch bis zum nächsten Frame an den alten Controllern
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final s in old) {
        s.ctrl.dispose();
      }
    });
    setState(() {
      _title.text = t.title;
      _area = t.area;
      _kind = t.rule.kind;
      _weekdays = t.rule.weekdays;
      _perWeek = t.rule.perWeek == 0 ? 1 : t.rule.perWeek;
      if (t.rule.everyN != 0) _everyN = t.rule.everyN;
      _reminder = t.reminder;
      _proof = t.proof;
      _steps = [
        ...kept,
        for (final s in t.steps)
          if (!have.contains(s.toLowerCase())) _Step(s, from: s),
      ];
    });
  }

  Future<void> _pickTime() async {
    final min = _time;
    final picked = await pickTime(
      context,
      from: min == null ? TimeOfDay.now() : TimeOfDay(hour: min ~/ 60, minute: min % 60),
    );
    if (picked != null) setState(() => _time = picked.hour * 60 + picked.minute);
  }

  void _addStep() {
    final text = _newStep.text.trim();
    if (text.isEmpty) return;
    setState(() => _steps.add(_Step(text)));
    _newStep.clear();
  }

  void _removeStep(_Step s) {
    setState(() => _steps.remove(s));
    WidgetsBinding.instance.addPostFrameCallback((_) => s.ctrl.dispose());
  }

  Future<void> _loadDue() async {
    final db = widget.db, task = widget.task!;
    final (completions, aways, day) = await db.transaction(
      () async => (await db.liveCompletions(), (await db.aways())[task.id] ?? const <Away>[], await db.today()),
    );
    if (!mounted) return;
    final due = dueInfo(
      rule: ruleOf(task),
      start: task.startDay,
      day: day,
      done: [
        for (final c in completions)
          if (c.taskId == task.id) c.localDay,
      ],
      aways: aways,
    );
    setState(() {
      _due = due;
      _away = awayText(due, aways, day);
    });
  }

  Future<void> _shift() async {
    // sonst klappt nach dem Sheet die Tastatur wieder auf
    FocusScope.of(context).unfocus();
    final Setting(:timeZone, :dayStartMin) = widget.prefs;
    final day = todayLocal(timeZone: timeZone, dayStartMin: dayStartMin);
    final to = await showShiftSheet(context, day: day, putAway: _due!.putAway);
    if (to == null) return;
    final db = widget.db;
    await _move(() async {
      final (day: until, :done) = to(await db.today());
      return (done, await db.shiftTask(widget.task!.id, until));
    });
  }

  void _openProofs() {
    FocusScope.of(context).unfocus();
    final db = widget.db;
    final Task(:id, :title) = widget.task!;
    final Setting(:timeZone, :dayStartMin) = widget.prefs;
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ProofsScreen(
          title: title,
          today: todayLocal(timeZone: timeZone, dayStartMin: dayStartMin),
          dir: db.dir,
          load: () async => [
            for (final p in await db.proofsOf(id))
              (day: p.localDay, kind: p.kind, note: p.note, photo: p.photo, minutes: p.minutes),
          ],
          changes: db.entries,
          dropPhoto: (day) => db.dropProofPhoto(id, day),
        ),
      ),
    );
  }

  Future<void> _fetchBack() => _move(() async => ('Zurückgeholt.', await widget.db.fetchBack(widget.task!.id)));

  // schreibt sofort, was sonst im Editor geändert ist, wartet weiter auf „Speichern“
  Future<void> _move(Future<(String, Future<void> Function()?)> Function() write) async {
    try {
      final (done, undo) = await write();
      if (undo != null && mounted) snack(context, done, undo: undo);
    } catch (e) {
      logCause('Aufgabe nicht verschoben', e);
      if (mounted) snack(context, notSaved);
    }
  }

  void _trySave() {
    if (_missing == null) {
      _save();
      return;
    }
    setState(() => _tried = true);
    if (_title.text.trim().isEmpty) _titleFocus.requestFocus();
  }

  Future<void> _leave() async {
    if (await askDiscard(context) && mounted) Navigator.pop(context);
  }

  Future<void> _save() async {
    _addStep();
    // mit einer neuen Wiederholung täte „Rückgängig“ vom Verschieben nichts mehr
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() => _busy = true);
    final newProof = _proof != _asked || (_proof == Proof.timer && _timerMin != widget.task!.timerMin);
    try {
      final plain = TasksCompanion(
        id: _isNew ? const Value.absent() : Value(widget.task!.id),
        title: Value(_title.text.trim()),
        area: Value(_area),
        repeatKind: Value(_kind),
        weekdays: Value(_rule.weekdays),
        perWeek: Value(_rule.perWeek),
        everyN: Value(_rule.everyN),
        timeMin: Value(_time),
        cue: Value(cueText(_cue.text)),
        // ohne Uhrzeit gibt es nichts einzutragen
        calendarSync: Value(_time != null && _sync),
        // erst hier holen: wer kurz vor Tagesende öffnet, legt sonst für gestern an
        startDay: _isNew ? Value(await widget.db.today()) : const Value.absent(),
        // unberührt bleibt, was die Vorlage mitgebracht hat
        proofMode: newProof ? Value(_proof) : const Value.absent(),
        timerMin: newProof ? Value(_timerMin) : const Value.absent(),
        reminderLevel: Value(_reminder),
        homework: Value(_homework),
        roomId: const Value(null),
        minutes: const Value(null),
      );
      final room = _inRoom;
      final task = room == null ? plain : inRoom(plain, room, every: _everyN, minutes: _minutes);
      final steps = [
        for (final s in _steps)
          if (s.ctrl.text.trim().isNotEmpty) StepDraft(s.ctrl.text.trim(), id: s.id),
      ];
      final id = await widget.db.saveTask(task, steps);
      if (!mounted) return;
      if (room != null && widget.prefs.remindersOn && (widget.task?.reminderLevel ?? Reminder.off) != Reminder.off) {
        snack(context, 'Erinnert ab jetzt nicht mehr.');
      }
      closeRoute<Edited>(context, (id: id, deleted: false));
    } catch (e) {
      _failed('Aufgabe nicht gespeichert', e);
    }
  }

  void _failed(String what, Object e) {
    logCause(what, e);
    if (!mounted) return;
    setState(() => _busy = false);
    snack(context, notSaved);
  }

  Future<void> _startRound() async {
    if (!_rounds.blocks(roundWord)) await openRound(context, widget.db, task: widget.task);
  }

  Future<void> _delete() async {
    setState(() => _busy = true);
    try {
      await widget.db.deleteTask(widget.task!.id);
      if (mounted) closeRoute<Edited>(context, (id: widget.task!.id, deleted: true));
    } catch (e) {
      _failed('Aufgabe nicht gelöscht', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final sides = sideInset(context);
    final missing = _tried ? _missing : null;
    final chore = _inRoom != null;

    return SaveScope(
      busy: _busy,
      changed: _shape() != _start,
      onLeave: _leave,
      child: Scaffold(
        appBar: AppBar(title: Text(_isNew ? 'Neue Aufgabe' : 'Aufgabe bearbeiten')),
        // was unter „Speichern“ verschwindet, läuft aus, statt halb abgeschnitten zu hängen
        body: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.black, Colors.transparent],
            stops: [1 - 24 / rect.height, 1],
          ).createShader(rect),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sides,
            children: [
              if (_groups.isNotEmpty) ...[
                const Heading('Vorlagen'),
                for (final g in _groups)
                  // läuft bis an den Rand, damit klar ist, dass es seitlich weitergeht
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    clipBehavior: Clip.none,
                    child: Row(
                      children: [
                        for (final t in g.templates)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ActionChip(
                              avatar: AreaDot(areaColors[g.area]!),
                              label: Text(t.title),
                              onPressed: () => _apply(t),
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 12),
              ],
              ?_shiftPart(type),
              SectionCard(
                heading: 'Was steht an?',
                children: [
                  Semantics(
                    label: 'Titel',
                    child: TextField(
                      controller: _title,
                      focusNode: _titleFocus,
                      textCapitalization: TextCapitalization.sentences,
                      // bricht in der Anzeige um, Enter schließt aber die Tastatur statt eine Zeile anzufangen
                      keyboardType: TextInputType.text,
                      textInputAction: TextInputAction.done,
                      maxLines: null,
                      decoration: const InputDecoration(hintText: 'z. B. Pflanzen gießen'),
                    ),
                  ),
                ],
              ),
              SectionCard(
                heading: 'Bereich',
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final area in Area.values)
                        ChoiceChip(
                          avatar: AreaDot(areaColors[area]!),
                          label: Text(areaLabels[area]!),
                          selected: _area == area,
                          onSelected: (_) => setState(() => _area = area),
                        ),
                    ],
                  ),
                  if (widget.prefs.homeworkOn) ...[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _homework,
                      onChanged: (on) => setState(() {
                        _homework = on;
                        // nur Vorschlag, ein schon gewählter Bereich bleibt
                        if (on && _isNew && _area == Area.sonstiges) _area = Area.kontakt;
                      }),
                      title: Text('Therapie-Hausaufgabe', style: type.titleMedium),
                    ),
                  ],
                ],
              ),
              if (_area == Area.haushalt && _rooms.isNotEmpty)
                SectionCard(
                  heading: 'Raum',
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('Kein Raum'),
                          selected: _room == null,
                          onSelected: (_) => setState(() => _room = null),
                        ),
                        for (final r in _rooms)
                          ChoiceChip(
                            label: Text(r.name),
                            selected: _room == r.id,
                            onSelected: (_) => setState(() => _room = r.id),
                          ),
                      ],
                    ),
                  ],
                ),
              if (chore)
                _choreCard(type.bodySmall!.copyWith(color: p.inkSoft))
              else
                SectionCard(
                  heading: 'Wie oft?',
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final (kind, label) in const [
                          (RepeatKind.once, 'Einmal'),
                          (RepeatKind.daily, 'Täglich'),
                          (RepeatKind.weekdays, 'An bestimmten Tagen'),
                          (RepeatKind.perWeek, 'Pro Woche'),
                          (RepeatKind.everyNDays, 'Alle … Tage'),
                        ])
                          ChoiceChip(
                            label: Text(label),
                            selected: _kind == kind,
                            onSelected: (_) => setState(() => _kind = kind),
                          ),
                      ],
                    ),
                    if (_kind == RepeatKind.weekdays) ...[
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (var i = 0; i < 7; i++)
                            FilterChip(
                              label: Text(dayShort[i]),
                              showCheckmark: false,
                              selected: _weekdays & (1 << i) != 0,
                              onSelected: (_) => setState(() => _weekdays ^= 1 << i),
                            ),
                        ],
                      ),
                    ],
                    if (_kind == RepeatKind.perWeek) ...[
                      CountStepper(
                        label: 'Wie oft',
                        count: _perWeek,
                        min: 1,
                        max: 7,
                        text: (n) => '$n× pro Woche',
                        lessTip: 'Seltener',
                        moreTip: 'Öfter',
                        onChanged: (n) => setState(() => _perWeek = n),
                      ),
                      Text(
                        'Bleibt jeden Tag stehen, bis du sie diese Woche oft genug geschafft hast.',
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                    if (_kind == RepeatKind.everyNDays) ...[
                      CountStepper(
                        label: 'Wie oft',
                        count: _everyN,
                        min: 2,
                        max: 90,
                        text: (n) => 'alle $n Tage',
                        lessTip: 'Ein Tag weniger',
                        moreTip: 'Ein Tag mehr',
                        onChanged: (n) => setState(() => _everyN = n),
                      ),
                      Text(
                        'Zählt ab dem Tag, an dem du sie zuletzt erledigt hast.',
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                    ?_backNote(type.bodySmall!.copyWith(color: p.inkSoft)),
                  ],
                ),
              if (!chore)
                SectionCard(
                  heading: 'Uhrzeit',
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        ChoiceChip(
                          label: const Text('Ohne Uhrzeit'),
                          selected: _time == null,
                          onSelected: (_) => setState(() => _time = null),
                        ),
                        // auch ausgewählt noch antippbar, sonst ließe sich die Zeit nicht ändern
                        ChoiceChip(
                          label: Text(_time == null ? 'Uhrzeit wählen' : clock(_time!)),
                          tooltip: _time == null ? null : 'Uhrzeit ändern',
                          selected: _time != null,
                          onSelected: (_) => _pickTime(),
                        ),
                      ],
                    ),
                    if (_time != null && widget.prefs.calendarOn) ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _sync,
                        onChanged: (on) => setState(() => _sync = on),
                        title: Text('Im Kalender eintragen', style: type.titleMedium),
                        subtitle: widget.prefs.targetCalendarId == null
                            ? Text(
                                'Such dir dafür in den Einstellungen unter „Kalender“ noch einen aus.',
                                style: type.bodySmall!.copyWith(color: p.inkSoft),
                              )
                            : null,
                      ),
                    ],
                    if (widget.prefs.remindersOn && _reminder != Reminder.off && _time == null) ...[
                      Text(
                        'Ohne Uhrzeit erinnert Kriegich eine Stunde nach dem Ende deiner Ruhezeit.',
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                  ],
                ),
              if (!chore) _cueCard(type.bodyLarge!, type.bodySmall!.copyWith(color: p.inkSoft)),
              // was vor dem Umzug schon dastand, bleibt sichtbar
              if (!chore || _steps.isNotEmpty)
                SectionCard(
                  heading: 'Teilschritte',
                  children: [
                    ReorderableListView(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      buildDefaultDragHandles: false,
                      proxyDecorator: (child, _, _) => Material(
                        color: p.chip,
                        borderRadius: const BorderRadius.all(Radius.circular(12)),
                        child: child,
                      ),
                      onReorderItem: (from, to) => setState(() => _steps.insert(to, _steps.removeAt(from))),
                      children: [
                        for (final (i, s) in _steps.indexed)
                          Padding(
                            key: s.key,
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Row(
                              children: [
                                ReorderableDragStartListener(
                                  index: i,
                                  // TalkBack verschiebt über die Aktionen der Liste, der Griff ist nur fürs Ziehen
                                  child: ExcludeSemantics(
                                    child: SizedBox.square(
                                      dimension: 48,
                                      child: Icon(Icons.drag_handle_rounded, color: p.inkSoft),
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: Semantics(
                                    label: 'Teilschritt ${i + 1} von ${_steps.length}',
                                    child: TextField(
                                      controller: s.ctrl,
                                      textCapitalization: TextCapitalization.sentences,
                                      onChanged: (_) => setState(() {}),
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Teilschritt entfernen',
                                  onPressed: () => _removeStep(s),
                                  icon: Icon(Icons.close_rounded, color: p.inkSoft),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    Row(
                      children: [
                        const SizedBox(width: 48),
                        Expanded(
                          child: Semantics(
                            label: 'Neuer Teilschritt',
                            child: TextField(
                              controller: _newStep,
                              textCapitalization: TextCapitalization.sentences,
                              decoration: const InputDecoration(hintText: 'Kleiner Schritt'),
                              onChanged: (_) => setState(() {}),
                              onSubmitted: (_) => _addStep(),
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Teilschritt hinzufügen',
                          onPressed: _addStep,
                          icon: const Icon(Icons.add_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    AddChips(
                      names: stepIdeas,
                      have: [for (final s in _steps) s.ctrl.text],
                      onAdd: (text) => setState(() => _steps.add(_Step(text))),
                    ),
                  ],
                ),
              if (!chore && widget.prefs.remindersOn)
                SectionCard(
                  heading: 'Erinnerung',
                  children: [
                    _Choice(
                      values: Reminder.values,
                      labels: reminderLabels,
                      selected: _reminder,
                      onSelected: (r) => setState(() => _reminder = r),
                    ),
                  ],
                ),
              if (!chore) _proofCard(type.bodySmall!.copyWith(color: p.inkSoft)),
              if (!_isNew) ...[
                const SizedBox(height: 8),
                if (_area == Area.haushalt && RoundScope.maybeOf(context) != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _startRound,
                      icon: Symbol(Sym.broom, size: iconSize(context), ink: p.ink, spark: p.ground),
                      label: const Text(roundWord),
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _delete,
                    icon: const Icon(Icons.delete_outline_rounded),
                    label: const Text('Aufgabe löschen'),
                  ),
                ),
              ],
            ],
          ),
        ),
        // sitzt über der Tastatur, sonst ist „Speichern“ beim Tippen nicht erreichbar
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sides,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (missing != null) ...[
                    Semantics(
                      liveRegion: true,
                      child: Text(missing, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                    ),
                    const SizedBox(height: 8),
                  ],
                  FilledButton.icon(
                    onPressed: _busy ? null : _trySave,
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                    icon: Icon(Icons.check_rounded, size: iconSize(context)),
                    label: const Text('Speichern'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // saveTask holt sie mit einer anderen Wiederholung zurück
  Widget? _backNote(TextStyle soft) => _away == null || !_newRule
      ? null
      : Text('Speicherst du das so, ist sie nicht mehr ${_due!.putAway ? 'weggelegt' : 'verschoben'}.', style: soft);

  Widget? _shiftPart(TextTheme type) {
    final due = _due;
    if (due == null) return null;
    final size = iconSize(context);
    final shift = canShift(rule: ruleOf(widget.task!))
        ? OutlinedButton.icon(
            onPressed: _shift,
            icon: Icon(Icons.event_rounded, size: size),
            label: const Text('Verschieben'),
          )
        : null;
    if (_away case final away?) {
      return Panel(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(away, style: type.titleMedium),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _fetchBack,
                  icon: Icon(Icons.undo_rounded, size: size),
                  label: const Text('Zurückholen'),
                ),
                ?shift,
              ],
            ),
          ],
        ),
      );
    }
    if (due.due != DueState.open || shift == null) return null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Align(alignment: Alignment.centerLeft, child: shift),
    );
  }

  Widget _cueCard(TextStyle plain, TextStyle soft) {
    final cue = cueText(_cue.text);
    final title = _title.text.trim();
    return SectionCard(
      heading: 'Wenn-dann',
      children: [
        Text('Häng die Aufgabe an etwas, das du sowieso machst.', style: soft),
        FillChips(names: cueIdeas, text: _cue),
        // ohne eigene Knoten läse TalkBack Feld, Satz und Erklärung in einem
        Semantics(
          container: true,
          label: 'Wenn',
          child: TextField(
            controller: _cue,
            inputFormatters: [_cueLimit],
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            maxLines: null,
            decoration: const InputDecoration(hintText: 'Wenn …'),
          ),
        ),
        if (cue.isNotEmpty)
          Semantics(
            container: true,
            child: Text(
              title.isEmpty
                  ? 'Wenn $cue, dann …'
                  : 'Wenn $cue, dann: $title${RegExp(r'[.!?…]$').hasMatch(title) ? '' : '.'}',
              style: plain,
            ),
          ),
      ],
    );
  }

  Widget _proofCard(TextStyle soft) => SectionCard(
    heading: 'Nachweis',
    children: [
      _Choice(
        values: Proof.values,
        labels: proofLabels,
        selected: _proof,
        onSelected: (kind) => setState(() => _proof = kind),
      ),
      if (_proof == Proof.timer) ...[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final min in const [5, 10, 15, 25, 45])
              PickChip(
                '$min\u00a0min',
                spoken: minutesWord(min),
                selected: _timerMin == min,
                onSelected: (_) => setState(() => _timerMin = min),
              ),
          ],
        ),
        CountStepper(
          label: 'Dauer',
          count: _timerMin,
          min: 1,
          max: 120,
          text: minutesWord,
          lessTip: 'Eine Minute weniger',
          moreTip: 'Eine Minute mehr',
          onChanged: (min) => setState(() => _timerMin = min),
        ),
      ],
      if (_proof == Proof.place && _hasPlace)
        Wrap(
          spacing: 16,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text('Ort gemerkt', style: Theme.of(context).textTheme.bodyLarge),
            TextButton.icon(
              onPressed: _forgetPlace,
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Ort vergessen'),
            ),
          ],
        ),
      if (_proof != Proof.none) Text('Beim Abhaken fragt Kriegich danach. Ohne geht es immer auch.', style: soft),
      if (_hasProofs)
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _openProofs,
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
            label: const Text('Nachweise ansehen'),
          ),
        ),
    ],
  );

  // ist der Bereich aus, bleibt der Rhythmus nur lesbar
  Widget _choreCard(TextStyle soft) => SectionCard(
    heading: 'Wie oft?',
    children: widget.prefs.householdOn
        ? [
            CountStepper(
              label: 'Wie oft',
              count: _everyN,
              min: 2,
              max: 90,
              text: roughly,
              lessTip: 'Ein Tag weniger',
              moreTip: 'Ein Tag mehr',
              onChanged: (n) => setState(() => _everyN = n),
            ),
            Text('Danach kommt sie wieder als Vorschlag in Heute. Überfällig wird sie nie.', style: soft),
            MinutesField(minutes: _minutes, onChanged: (min) => setState(() => _minutes = min)),
            ?_backNote(soft),
          ]
        : [
            Text(
              repeatLabel(RepeatRule(kind: RepeatKind.loose, weekdays: 0, perWeek: 0, everyN: _everyN)),
              style: Theme.of(context).textTheme.bodyLarge,
            ),
          ],
  );
}

class _Choice<T> extends StatelessWidget {
  const _Choice({required this.values, required this.labels, required this.selected, required this.onSelected});

  final List<T> values;
  final Map<T, String> labels;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final v in values)
          ChoiceChip(label: Text(labels[v]!), selected: v == selected, onSelected: (_) => onSelected(v)),
      ],
    );
  }
}
