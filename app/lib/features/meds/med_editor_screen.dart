import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/med_plan.dart';
import '../../src/rust/api/motivation.dart';
import '../../theme.dart';
import '../history/form_sheet.dart' show SaveScope;
import '../history/labels.dart' show doseStep, effectsAdded, strengthNames;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/count_stepper.dart';
import '../tasks/editor_screen.dart' show Edited;
import '../tasks/labels.dart';
import '../today/today.dart' show dayAndMonth;
import 'as_needed.dart';
import 'dose_sheet.dart';
import 'med_list.dart';
import 'med_search.dart';
import 'pack.dart';
import 'side_effect_sheet.dart';
import 'slot_times.dart';
import 'switch_sheet.dart';

// halbe Stück als ½, „1,5 Stück“ liest sich wie eine Rechnung
String pieces(double n) {
  final halves = (n * 2).round();
  if (halves.isEven) return '${halves ~/ 2}';
  return halves == 1 ? '½' : '${halves ~/ 2}½';
}

String pieceText(double n) => '${pieces(n)}\u00a0Stück';

String planText(MedPlan plan) => plan.map((e) => '${slotLabel(e.$1)}\u00a0${pieceText(e.$2)}').join(', ');

String stockLine(String name, Stock s) => switch (s) {
  Stock(left: <= 0) => '$name ist aufgebraucht',
  Stock(daysLeft: 0) => '$name reicht keinen ganzen Tag mehr',
  Stock(daysLeft: 1) => '$name reicht noch 1 Tag',
  _ => '$name reicht noch ${s.daysLeft} Tage',
};

String _decimal(double n) => '${n == n.truncate() ? n.truncate() : n}'.replaceFirst('.', ',');

double? _amount(String text) {
  final n = double.tryParse(text.trim().replaceAll(',', '.'));
  return n == null || !n.isFinite || n < 0 ? null : n;
}

class MedEditorScreen extends StatefulWidget {
  const MedEditorScreen({super.key, required this.db, this.med});

  final AppDb db;
  final Med? med;

  @override
  State<MedEditorScreen> createState() => _MedEditorScreenState();
}

class _MedEditorScreenState extends State<MedEditorScreen> {
  late final _name = TextEditingController(text: widget.med?.name ?? '');
  late final _dose = TextEditingController(text: widget.med?.dose ?? '');
  final _count = TextEditingController();
  late final _limit = TextEditingController(
    text: switch (widget.med?.maxIn24h) {
      null => '',
      final n => _decimal(n),
    },
  );
  final _nameFocus = FocusNode();
  late var _byNeed = widget.med?.asNeeded ?? false;
  // was neu ist, seit die Grenze deshalb leer wurde
  String? _limitGone;
  late var _halves = ((widget.med?.perIntake ?? 1) * 2).round();
  // halbe Stück je Uhrzeit, leer heißt überall _halves
  var _own = <int, int>{};
  MedPlan _savedPlan = const [];
  late var _warnDays = widget.med?.warnDays ?? 7;
  // wer keine feste Uhrzeit hat, soll keine erfinden müssen
  late var _slots = <int>[if (_isNew) wakeSlot];
  // nur vorausgewählt: die erste eigene Uhrzeit ersetzt es
  late var _guessed = _isNew;
  var _swapped = false;
  var _savedSlots = <int>[];
  Stock? _stock;
  // bei Bedarf gibt es keine Tage, nur die Stücke; leer, wenn eine Stückzahl fehlt
  double? _left;
  var _counted = false;
  var _effects = const <SideEffect>[];
  // neues Medikament: null, bis die Liste geladen ist
  List<KnownMed>? _list;
  late var _searching = _isNew;
  KnownMed? _known;
  MedForm? _form;
  var _otherDose = false;
  int? _fallback;
  bool _busy = false;
  bool _tried = false;
  // bis die Einnahmezeiten geladen sind, gibt es nichts zu verwerfen
  String? _start;

  bool get _isNew => widget.med == null;

  // nach „Wieder aufnehmen“ gibt es noch keinen Bestand, dann steht das Feld wie bei einem neuen da
  bool get _asksCount => _isNew || (widget.med!.restartOf != null && !_counted);

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    if (_isNew) {
      _start = _shape();
      loadKnownMeds().then((meds) {
        if (mounted) setState(() => _list = meds);
      });
    } else {
      _load();
    }
    widget.db.prefs().then((prefs) {
      if (mounted) setState(() => _fallback = (prefs.quietToMin + 60) % (24 * 60));
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _dose.dispose();
    _count.dispose();
    _limit.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final today = await widget.db.today();
    final slots = (await widget.db.medSlotsOn(today))[widget.med!.id] ?? const [];
    final facts = (await widget.db.medFacts()).firstWhere((f) => f.id == widget.med!.id);
    await _loadStock();
    final effects = await widget.db.sideEffectsOf(widget.med!.id);
    if (!mounted) return;
    setState(() {
      _slots = [...slots];
      _savedSlots = slots;
      _savedPlan = planOn(facts, today, slots);
      if (isSplit(_savedPlan)) {
        _own = {for (final (s, n) in _savedPlan) s: (n * 2).round()};
      } else {
        _halves = (onePieces(_savedPlan, widget.med!.perIntake) * 2).round();
      }
      _effects = effects;
      _start = _shape();
    });
  }

  Future<void> _loadEffects() async {
    final effects = await widget.db.sideEffectsOf(widget.med!.id);
    if (mounted) setState(() => _effects = effects);
  }

  Future<void> _addEffect() async {
    final ids = await showSideEffectSheet(context, widget.db, medId: widget.med!.id);
    if (ids == null) return;
    await _loadEffects();
    if (!mounted) return;
    snack(
      context,
      effectsAdded(ids.length),
      undo: () async {
        await widget.db.deleteSideEffects(ids);
        await _loadEffects();
      },
    );
  }

  Future<void> _deleteEffect(SideEffect e) async {
    await widget.db.deleteSideEffect(e.id);
    await _loadEffects();
    if (!mounted) return;
    snack(
      context,
      'Gelöscht: ${e.what}',
      undo: () async {
        await widget.db.deleteSideEffect(e.id, deleted: false);
        await _loadEffects();
      },
    );
  }

  Future<void> _loadStock() async {
    final facts = (await widget.db.medFacts()).firstWhere((f) => f.id == widget.med!.id);
    final now = DateTime.now().millisecondsSinceEpoch;
    final current = await stock(med: facts, nowMs: now, day: await widget.db.today());
    final left = await piecesLeft(med: facts, nowMs: now);
    if (!mounted) return;
    setState(() {
      _stock = current;
      _left = left;
      _counted = facts.counts.isNotEmpty;
    });
  }

  // der Bestand rechnet in Stück, darum zählt die Grenze auch in halben
  double? get _limitAmount => switch (_amount(_limit.text)) {
    final n? when n > 0 && n * 2 == (n * 2).round() => n,
    _ => null,
  };

  // die alte Grenze in Stück passt nicht zur neuen Stärke
  void _clearLimit(String what) {
    if (!_byNeed || _limit.text.trim().isEmpty) return;
    _limit.clear();
    _limitGone = what;
  }

  String? get _missing {
    if (_name.text.trim().isEmpty) return 'Gib dem Medikament noch einen Namen.';
    if (_byNeed) {
      if (_limit.text.trim().isNotEmpty && _limitAmount == null) return 'Die Grenze bitte in ganzen oder halben Stück.';
    } else if (_slots.isEmpty) {
      return 'Leg noch fest, wann du es nimmst.';
    }
    if (_count.text.trim().isNotEmpty && _amount(_count.text) == null) return 'Den Bestand bitte als Zahl, z. B. 28.';
    return null;
  }

  String _shape() => [
    _name.text.trim(),
    _dose.text.trim(),
    _halves,
    _own.values.join(','),
    _warnDays,
    _byNeed,
    _slots.join(','),
    _limit.text.trim(),
    _count.text.trim(),
  ].join('\n');

  void _pick(KnownMed? med, String typed) {
    setState(() {
      _searching = false;
      _known = med;
      _form = med != null && med.forms.length == 1 ? med.forms.single : null;
      _otherDose = false;
      _name.text = med?.name ?? typed;
      _dose.clear();
      _clearLimit('Das Medikament');
    });
    if (med == null) _nameFocus.requestFocus();
  }

  void _setDose(String dose, {bool other = false}) => setState(() {
    _otherDose = other;
    _dose.text = dose;
    _clearLimit('Die Stärke');
  });

  Future<void> _pickSlot([int? old]) async {
    final min = await pickSlotTime(context, old);
    if (min == null) return;
    setState(() {
      final moved = _own[old];
      _slots.remove(old);
      if (_guessed) _swapped = _slots.remove(wakeSlot);
      _guessed = false;
      if (!_slots.contains(min)) {
        if (moved != null) _own[min] = moved;
        _slots.add(min);
      }
      _fitOwn();
    });
  }

  // eine neue Zeit bekommt die Zahl der letzten, ab einer Zeit gibt es nur noch eine
  void _fitOwn() {
    _slots.sort(bySlot);
    if (_own.isEmpty) return;
    final last = _own[_own.keys.reduce((a, b) => bySlot(a, b) > 0 ? a : b)]!;
    _own = {for (final s in _slots) s: _own[s] ?? last};
    if (_own.length > 1) return;
    _halves = _own.values.firstOrNull ?? last;
    _own = {};
  }

  void _removeSlot(int min) => setState(() {
    _slots.remove(min);
    _fitOwn();
  });

  MedPlan get _plan => [
    if (!_byNeed)
      for (final s in _slots) (s, (_own[s] ?? _halves) / 2),
  ];

  Future<void> _trySave() async {
    if (_missing != null) {
      setState(() => _tried = true);
      if (_name.text.trim().isEmpty) _nameFocus.requestFocus();
      return;
    }
    // schon vor den Fragen, sonst speichert ein doppelter Tipp zweimal
    setState(() => _busy = true);
    try {
      await _askAndSave();
    } catch (e) {
      logCause('Medikament nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _askAndSave() async {
    final prefs = await widget.db.prefs();
    final quiet = [
      for (final s in _byNeed ? const <int>[] : _slots)
        if (s != wakeSlot && !_savedSlots.contains(s) && inQuiet(s, prefs)) s,
    ];
    if (quiet.isNotEmpty && mounted) {
      final save = await showDialog<bool>(
        context: context,
        animationStyle: modalMotion(context),
        builder: (dialog) => AlertDialog(
          title: Text('Einnahme um ${quiet.map(clock).join(' und ')}'),
          content: const Text('Liegt in deiner Ruhezeit. Die Erinnerung kommt leise.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Zeit ändern')),
            TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('So speichern')),
          ],
        ),
      );
      if (save != true) return;
    }
    final med = widget.med;
    final today = await widget.db.today();
    // am Starttag ist die Dosis noch frei änderbar
    if (med == null ||
        med.startDay.compareTo(today) >= 0 ||
        (_dose.text.trim() == med.dose && sameDose(_savedPlan, med.perIntake, _plan, _halves / 2, prefs.dayStartMin))) {
      return _save();
    }
    final changes = await widget.db.doseChangesOf(med.id);
    final (first, last) = doseDays(start: med.startDay, today: today, prev: changes.lastOrNull?.day, moving: false);
    if (!mounted) return;
    final answer = await askDoseDay(
      context,
      step: doseStep(
        from: med.dose,
        to: _dose.text.trim(),
        fromPieces: med.perIntake,
        toPieces: _halves / 2,
        fromPlan: _savedPlan,
        toPlan: _plan,
      ),
      first: first,
      last: last,
    );
    if (answer != null) await _save(doseFrom: answer.day);
  }

  Future<void> _save({String? doseFrom}) async {
    final med = MedsCompanion(
      id: _isNew ? const Value.absent() : Value(widget.med!.id),
      name: Value(_name.text.trim()),
      dose: Value(_dose.text.trim()),
      perIntake: Value(_plan.firstOrNull?.$2 ?? _halves / 2),
      warnDays: Value(_warnDays),
      startDay: _isNew ? Value(await widget.db.today()) : const Value.absent(),
      asNeeded: _isNew ? Value(_byNeed) : const Value.absent(),
      // bei festen Zeiten nicht mitgeben, dann leert eine neue Stärke sie
      maxIn24h: _byNeed ? Value(_limitAmount) : const Value.absent(),
    );
    final id = await widget.db.saveMed(
      med,
      _byNeed ? const [] : _slots,
      pieces: _byNeed ? null : [for (final (_, n) in _plan) n],
      count: _amount(_count.text),
      doseFrom: doseFrom,
    );
    if (mounted) closeRoute<Edited>(context, (id: id, deleted: false));
  }

  Future<void> _newPack() async {
    // schon vor dem Lesen, sonst öffnet ein doppelter Tipp zwei Dialoge
    if (_busy) return;
    setState(() => _busy = true);
    final med = widget.med!;
    Rest? rest;
    // der Rest gehört zur alten Stärke
    if (_dose.text.trim() == med.dose) {
      try {
        final facts = (await widget.db.medFacts()).firstWhere((f) => f.id == med.id);
        rest = await restOf(facts, DateTime.now());
      } catch (e) {
        logCause('Rest nicht gelesen', e);
      }
      if (!mounted) return;
    }
    final saved = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (_) =>
          PackDialog(title: 'Neue Packung', rest: rest, onSave: (amount) => widget.db.addCount(med.id, amount)),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (saved ?? false) await _loadStock();
  }

  Future<void> _switch() async {
    // das Umstellen legt einen neuen Eintrag aus dem gespeicherten an
    if (_shape() != _start) return snack(context, 'Speicher erst, was du geändert hast.');
    final med = widget.med!;
    final id = await showSwitchSheet(context, widget.db, med);
    if (id == null || !mounted) return;
    snack(context, 'Umgestellt auf ${med.asNeeded ? 'feste Zeiten' : 'Bedarf'}: ${med.name}');
    Navigator.pop<Edited>(context, (id: id, deleted: false));
  }

  Future<void> _stop() async {
    setState(() => _busy = true);
    try {
      await widget.db.stopMed(widget.med!.id);
      if (mounted) closeRoute<Edited>(context, (id: widget.med!.id, deleted: true));
    } catch (e) {
      logCause('Medikament nicht abgesetzt', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Future<void> _leave() async {
    final discard = await showDialog<bool>(
      context: context,
      animationStyle: modalMotion(context),
      builder: (dialog) => AlertDialog(
        title: const Text('Änderungen verwerfen?'),
        content: const Text('Was du hier geändert hast, ist noch nicht gespeichert.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Weiter bearbeiten')),
          TextButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Verwerfen')),
        ],
      ),
    );
    if (discard == true && mounted) Navigator.pop(context);
  }

  Widget _doseField() => Semantics(
    container: true,
    label: 'Dosis',
    child: TextField(
      controller: _dose,
      maxLength: 20,
      textInputAction: TextInputAction.done,
      decoration: const InputDecoration(hintText: 'z. B. 50 mg', counterText: ''),
      onChanged: (_) => setState(() => _clearLimit('Die Stärke')),
    ),
  );

  Widget _stepper(String label, int halves, ValueChanged<int> set) => CountStepper(
    label: label,
    count: halves,
    min: 1,
    max: 20,
    text: (n) => '${pieces(n / 2)} Stück',
    lessTip: 'Ein halbes weniger',
    moreTip: 'Ein halbes mehr',
    onChanged: (n) => setState(() => set(n)),
  );

  Widget _splitButton() {
    final split = _own.isNotEmpty;
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () => setState(() {
          if (split) _halves = _own[_slots.first]!;
          _own = {
            if (!split)
              for (final s in _slots) s: _halves,
          };
        }),
        // Symbol fluchtet mit den Texten der Karte
        style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
        icon: Icon(split ? Icons.drag_handle_rounded : Icons.tune_rounded, size: iconSize(context)),
        label: Text(split ? 'Überall gleich' : 'Je Uhrzeit verschieden'),
      ),
    );
  }

  List<Widget> _need(TextStyle note) => [
    Text('Kriegich erinnert dich nicht daran. Es steht nur unter „Medikamente“, nicht auf „Heute“.', style: note),
    const Heading('Höchstens in 24 Stunden, freiwillig', padding: EdgeInsets.only(top: 6)),
    Semantics(
      container: true,
      label: 'Höchstens in 24 Stunden',
      child: TextField(
        controller: _limit,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: const InputDecoration(hintText: 'Stück'),
        onChanged: (_) => setState(() {}),
      ),
    ),
    if (_limitGone case final what? when _limit.text.trim().isEmpty)
      Semantics(
        liveRegion: true,
        child: Text(
          '$what ist neu. Trag die Menge vom Medikationsplan noch einmal ein.',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ),
    Text(
      'Trag ein, was auf deinem Medikationsplan oder in der Packungsbeilage steht. Kriegich schlägt nichts vor.',
      style: note,
    ),
  ];

  List<Widget> _chosen(BuildContext context, KnownMed known) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final form = _form;
    return [
      SizedBox(
        width: double.infinity,
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Semantics(container: true, header: true, child: Text(known.name, style: type.headlineSmall)),
            TextButton.icon(
              onPressed: () => setState(() => _searching = true),
              icon: Icon(Icons.edit_rounded, size: iconSize(context)),
              label: const Text('Ändern', semanticsLabel: 'Anderes Medikament wählen'),
            ),
          ],
        ),
      ),
      if (known.forms.length > 1) ...[
        const Heading('Form', padding: EdgeInsets.only(top: 8, bottom: 8)),
        Wrap(
          spacing: 8,
          children: [
            for (final f in known.forms)
              ChoiceChip(
                label: Text(f.name, softWrap: true, maxLines: 2),
                selected: f == form,
                onSelected: (_) {
                  if (f == form) return;
                  _setDose('');
                  setState(() => _form = f);
                },
              ),
          ],
        ),
      ],
      if (form != null) ...[
        const Heading('Stärken, die es gibt', padding: EdgeInsets.only(top: 14, bottom: 8)),
        Wrap(
          spacing: 8,
          children: [
            for (final s in form.strengths)
              ChoiceChip(
                label: Text(s),
                selected: !_otherDose && _dose.text == doseOf(form, s),
                onSelected: (_) => _setDose(doseOf(form, s)),
              ),
            ChoiceChip(
              label: const Text('Andere Stärke'),
              selected: _otherDose,
              onSelected: (_) => _otherDose ? null : _setDose('', other: true),
            ),
          ],
        ),
        if (_otherDose) ...[const SizedBox(height: 8), _doseField()],
        const SizedBox(height: 8),
        Text(
          'Welche für dich gilt, steht auf deiner Packung oder im Medikationsplan.',
          style: type.bodySmall!.copyWith(color: p.inkSoft),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: p.inkSoft);
    if (_searching) {
      return PopScope<Edited>(
        // nach „Ändern“ geht Zurück wieder zum Medikament, nicht aus dem Editor
        canPop: _known == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _searching = false);
        },
        child: Scaffold(
          appBar: AppBar(title: const Text('Neues Medikament')),
          body: switch (_list) {
            null => null,
            final meds => MedSearch(meds: meds, onPick: _pick),
          },
        ),
      );
    }
    final missing = _tried ? _missing : null;

    return SaveScope(
      busy: _busy,
      changed: _start != null && _shape() != _start,
      onLeave: _leave,
      child: Scaffold(
        appBar: AppBar(title: Text(_isNew ? 'Neues Medikament' : 'Medikament bearbeiten')),
        body: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (rect) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.black, Colors.transparent],
            stops: [1 - 24 / rect.height, 1],
          ).createShader(rect),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sideInset(context),
            children: [
              if (_known case final known?)
                Panel(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: _chosen(context, known)),
                )
              else ...[
                SectionCard(
                  heading: 'Name',
                  children: [
                    Semantics(
                      label: 'Name',
                      child: TextField(
                        controller: _name,
                        focusNode: _nameFocus,
                        maxLength: 40,
                        textCapitalization: TextCapitalization.sentences,
                        textInputAction: TextInputAction.next,
                        decoration: const InputDecoration(hintText: 'z. B. Ibuprofen', counterText: ''),
                      ),
                    ),
                  ],
                ),
                SectionCard(heading: 'Dosis', children: [_doseField()]),
              ],
              SectionCard(
                heading: 'Wann nimmst du es?',
                children: [
                  if (_isNew || !_byNeed)
                    Wrap(
                      spacing: 8,
                      children: [
                        if (_isNew)
                          ChoiceChip(
                            label: const Text(needHeading),
                            selected: _byNeed,
                            onSelected: (on) => setState(() => _byNeed = on),
                          ),
                        if (!_byNeed)
                          FilterChip(
                            label: const Text('Nach dem Aufwachen'),
                            selected: _slots.contains(wakeSlot),
                            onSelected: (on) => setState(() {
                              _guessed = _swapped = false;
                              on ? _slots.add(wakeSlot) : _slots.remove(wakeSlot);
                              _fitOwn();
                            }),
                          ),
                      ],
                    )
                  else
                    Text(needHeading, style: type.bodyLarge),
                  if (_byNeed) ..._need(note),
                  if (_swapped && !_byNeed)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        '„Nach dem Aufwachen“ ist jetzt aus. Nimmst du es auch dann, tipp es wieder an.',
                        style: type.bodyLarge,
                      ),
                    ),
                  if (!_byNeed) SlotTimes(slots: _slots, onPick: _pickSlot, onRemove: _removeSlot),
                  if (!_byNeed && _slots.contains(wakeSlot))
                    if (_fallback case final at?)
                      Text(
                        'Erinnert dich 10 Minuten nach deinem Wecker oder nachdem du Kriegich geöffnet hast. '
                        'Ohne beides um ${clock(at)}.',
                        style: note,
                      ),
                  if (!_byNeed && _slots.any((s) => s != wakeSlot))
                    Text(
                      isSplit(_plan)
                          ? 'Pro Zeit eine Einnahme. Sind mehrere offen, wählst du beim Abhaken die Zeit.'
                          : 'Pro Zeit eine Einnahme. Abhaken nimmt immer die nächste offene.',
                      style: note,
                    ),
                  if (!_isNew && widget.med!.deletedAt == null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: _busy || _start == null ? null : _switch,
                        // Symbol fluchtet mit den Texten der Karte
                        style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                        icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
                        label: Text(switchTitle(toNeed: !_byNeed)),
                      ),
                    ),
                ],
              ),
              SectionCard(
                heading: 'Stück pro Einnahme',
                children: [
                  if (_byNeed || _own.isEmpty)
                    _stepper('Stück pro Einnahme', _halves, (n) {
                      _halves = n;
                      if (!_isNew) _clearLimit('Die Stückzahl');
                    })
                  else
                    for (final MapEntry(key: slot, value: halves) in _own.entries) ...[
                      Heading(slotTitle(slot), padding: EdgeInsets.only(top: slot == _slots.first ? 0 : 8)),
                      _stepper('Stück ${slotAt(slot)}', halves, (n) => _own[slot] = n),
                    ],
                  if (!_byNeed && _slots.length > 1) _splitButton(),
                ],
              ),
              SectionCard(
                heading: 'Bestand',
                children: [
                  if (_asksCount) ...[
                    Semantics(
                      container: true,
                      label: 'Bestand jetzt',
                      child: TextField(
                        controller: _count,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(hintText: 'Stück, z. B. 28'),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    Text(
                      _byNeed
                          ? 'Leer lassen, wenn du nicht zählen magst. Bei Bedarf kommt nie ein Hinweis, wenn es knapp wird.'
                          : 'Leer lassen, wenn du nicht zählen magst. Dann kommt auch kein Hinweis, wenn es knapp wird.',
                      style: note,
                    ),
                  ] else ...[
                    Text(switch (_stock) {
                      null when _byNeed && _counted => leftText(_left),
                      null => 'Noch kein Bestand gezählt.',
                      Stock(left: <= 0) => 'Laut Zählung ist nichts mehr da.',
                      final s =>
                        'Noch ${pieces(s.left)} Stück, das reicht ${switch (s.daysLeft) {
                          0 => 'keinen ganzen Tag mehr',
                          1 => '1 Tag',
                          final n => '$n Tage',
                        }}.',
                    }, style: type.bodyLarge),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _newPack,
                        icon: Icon(Icons.add_rounded, size: iconSize(context)),
                        label: const Text('Neue Packung'),
                      ),
                    ),
                  ],
                  // ohne Bestand gibt es nichts zu warnen
                  if (!_byNeed && (_asksCount ? _amount(_count.text) != null : _stock != null)) ...[
                    const Heading('Hinweis, wenn es knapp wird', padding: EdgeInsets.only(top: 8)),
                    CountStepper(
                      label: 'Hinweis ab',
                      count: _warnDays,
                      min: 1,
                      max: 30,
                      text: (n) => n == 1 ? 'ab 1 Tag Rest' : 'ab $n Tagen Rest',
                      lessTip: 'Ein Tag weniger',
                      moreTip: 'Ein Tag mehr',
                      onChanged: (n) => setState(() => _warnDays = n),
                    ),
                    Text('Dann steht es in Heute, und Kriegich erinnert dich einmal am Tag daran.', style: note),
                  ],
                ],
              ),
              if (!_isNew) ...[
                SectionCard(
                  heading: 'Nebenwirkungen',
                  children: [
                    for (final e in _effects)
                      Row(
                        key: ValueKey(e.id),
                        children: [
                          Expanded(
                            child: Text(
                              '${dayAndMonth(e.day)} · ${e.what}, ${strengthNames[e.strength - 1]}',
                              style: type.bodyLarge,
                            ),
                          ),
                          IconButton(
                            onPressed: () => _deleteEffect(e),
                            tooltip: '${e.what} löschen',
                            icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
                          ),
                        ],
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _busy || widget.med!.deletedAt != null ? null : _addEffect,
                        icon: Icon(Icons.add_rounded, size: iconSize(context)),
                        label: const Text('Nebenwirkung'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _stop,
                    icon: const Icon(Icons.remove_circle_outline_rounded),
                    label: const Text('Absetzen'),
                  ),
                ),
                Text('Ab heute ist es nicht mehr dran. Vergangene Tage bleiben, wie sie waren.', style: note),
              ],
            ],
          ),
        ),
        bottomNavigationBar: Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: SafeArea(
            left: false,
            right: false,
            minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            child: Padding(
              padding: sideInset(context),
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
}

// auch auf der Reiseseite; true, sobald die Zählung gespeichert ist
class PackDialog extends StatefulWidget {
  const PackDialog({super.key, required this.title, this.rest, required this.onSave});

  final String title;
  final Rest? rest;
  final Future<void> Function(double amount) onSave;

  @override
  State<PackDialog> createState() => _PackDialogState();
}

class _PackDialogState extends State<PackDialog> {
  late final _count = TextEditingController.fromValue(switch (widget.rest) {
    // ausgewählt, damit eine andere Zahl die vorgeschlagene ersetzt
    (:final left, size: final size?) => _marked(_decimal(left + size)),
    _ => TextEditingValue.empty,
  });
  var _busy = false;
  var _failed = false;

  static TextEditingValue _marked(String text) => TextEditingValue(
    text: text,
    selection: TextSelection(baseOffset: 0, extentOffset: text.length),
  );

  @override
  void dispose() {
    _count.dispose();
    super.dispose();
  }

  Future<void> _save(double amount) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await widget.onSave(amount);
      if (mounted) closeRoute(context, true);
    } catch (e) {
      logCause('Zählung nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final amount = _amount(_count.text);
    // sonst ginge der Dialog zu, bevor die Seite von der neuen Zahl weiß
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(widget.title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Wie viele Stück hast du jetzt? Zähl den Rest der alten Packung mit, wenn die Stärke gleich ist.',
            ),
            if (widget.rest case (:final left, :final size)) ...[
              const SizedBox(height: 8),
              Text(
                [
                  'Rest laut Zählung: ${pieceText(left)}.',
                  if (size != null) 'Mit einer Packung zu ${pieces(size)} sind es ${pieces(left + size)}.',
                ].join(' '),
              ),
            ],
            const SizedBox(height: 12),
            Semantics(
              label: 'Stück',
              child: TextField(
                controller: _count,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(hintText: 'z. B. 30'),
                onChanged: (_) => setState(() {}),
              ),
            ),
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(liveRegion: true, child: const Text(notSaved)),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Abbrechen')),
          TextButton(onPressed: amount == null || _busy ? null : () => _save(amount), child: const Text('Speichern')),
        ],
      ),
    );
  }
}
