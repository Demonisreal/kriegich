import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/bath.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/bath.dart';
import '../../theme.dart';
import '../history/check_fields.dart' show FoldRow;
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../therapy/name_list.dart' show AddName;
import '../today/track.dart' show TapPause;

const bathLengths = {BathLength.long: 'Lang', BathLength.short: 'Kurz', BathLength.twoMin: 'Ganz kurz'};
const bathParts = {BathPart.shower: 'Duschen', BathPart.teeth: 'Zähne', BathPart.skin: 'Haut', BathPart.hair: 'Haare'};

// 20 Minuten, länger dauert keine Haarkur
const _most = 40;

bool _in(BathStepRow s, BathLength length) => switch (length) {
  BathLength.long => s.inLong,
  BathLength.short => s.inShort,
  BathLength.twoMin => s.inTwo,
};

String _time(int secs) {
  if (secs < 60) return '$secs\u00a0Sekunden';
  final halves = (secs / 30).round();
  if (halves == 2) return '1\u00a0Minute';
  return '${halves ~/ 2}${halves.isOdd ? '½' : ''}\u00a0Minuten';
}

// „Ganz kurz“ bricht sonst mittendrin um
String _listed(List<String> names) {
  final words = [for (final n in names) n.replaceAll(' ', '\u00a0')];
  return words.length < 2 ? words.join() : '${words.take(words.length - 1).join(', ')} und ${words.last}';
}

class BathStepsScreen extends StatefulWidget {
  const BathStepsScreen({super.key, required this.db, this.elapsed});

  final AppDb db;
  final Duration Function()? elapsed;

  @override
  State<BathStepsScreen> createState() => _BathStepsScreenState();
}

class _BathStepsScreenState extends State<BathStepsScreen> {
  List<BathStepRow>? _steps;
  var _failed = false;
  var _loads = 0;
  final _scroll = ScrollController();
  // nach Höher, Tiefer und Löschen liegt unter dem Finger etwas anderes
  late final _taps = TapPause(across: const Duration(milliseconds: 400), elapsed: widget.elapsed);
  late final StreamSubscription<void> _entries;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final steps = await db.openBathSteps();
      if (!mounted || mine != _loads) return;
      setState(() {
        _steps = steps;
        _failed = false;
      });
    } catch (e) {
      logCause('Bad-Schritte nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _steps == null);
    }
  }

  Future<bool> _save(Future<void> Function() write) async {
    try {
      await write();
      return true;
    } catch (e) {
      logCause('Bad-Schritt nicht gespeichert', e);
      if (mounted) {
        snack(context, notSaved);
        await _load();
      }
      return false;
    }
  }

  Future<void> _change(BathStepRow step, BathStepsCompanion change) {
    // ein noch laufendes Laden brächte den alten Wert zurück
    _loads++;
    setState(() => _steps = [for (final s in _steps!) s.id == step.id ? s.copyWithCompanion(change) : s]);
    return _save(() => db.changeBathStep(step.id, change));
  }

  void _pick(BathStepRow step, BathLength length, bool on) => _change(step, switch (length) {
    BathLength.long => BathStepsCompanion(inLong: Value(on)),
    BathLength.short => BathStepsCompanion(inShort: Value(on)),
    BathLength.twoMin => BathStepsCompanion(inTwo: Value(on)),
  });

  Future<void> _move(BuildContext row, BathStepRow step, {required bool up}) async {
    if (_taps.blocks(step.id, const Duration(milliseconds: 400))) return;
    double top() => (row.findRenderObject()! as RenderBox).localToGlobal(Offset.zero).dy;
    final before = top();
    if (!await _save(() => db.moveBathStep(step.id, up: up))) return;
    await _load();
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !row.mounted) return;
    // der Knopf bleibt unter dem Finger, die Liste rutscht darunter durch
    _scroll.jumpTo((_scroll.offset + top() - before).clamp(0, _scroll.position.maxScrollExtent));
  }

  Future<void> _drop(BathStepRow step) async {
    if (_taps.blocks(step.id, const Duration(milliseconds: 400))) return;
    late final Future<void> Function() undo;
    if (!await _save(() async => undo = await db.dropBathStep(step.id)) || !mounted) return;
    snack(context, '${step.name} gelöscht.', undo: () => _save(undo));
  }

  @override
  Widget build(BuildContext context) {
    final steps = _steps;
    final bare = [
      if (steps != null)
        for (final MapEntry(key: length, value: name) in bathLengths.entries)
          if (!steps.any((s) => _in(s, length))) '„$name“',
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Schritte ändern')),
      body: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24) + sideInset(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_failed) LoadFailed(onRetry: _load),
            if (steps != null)
              for (final MapEntry(key: part, value: name) in bathParts.entries)
                _part(name, part, [
                  for (final s in steps)
                    if (s.part == part) s,
                ]),
          ],
        ),
      ),
      // unten fest, sonst sieht man beim Abwählen nicht, dass eine Runde leer wird
      bottomNavigationBar: bare.isEmpty
          ? null
          : SafeArea(
              left: false,
              right: false,
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Padding(
                padding: sideInset(context),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    'Für ${_listed(bare)} bleibt gerade kein Schritt.',
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ),
              ),
            ),
    );
  }

  Widget _part(String name, BathPart part, List<BathStepRow> steps) => SectionCard(
    heading: name,
    children: [
      if (steps.isEmpty) const Text('Kein Schritt.'),
      for (final (i, s) in steps.indexed)
        Builder(
          key: ValueKey(s.id),
          builder: (row) => _StepRow(
            step: s,
            onChange: (change) => _change(s, change),
            onPick: (length, on) => _pick(s, length, on),
            onUp: i == 0 ? null : () => _move(row, s, up: true),
            onDown: i == steps.length - 1 ? null : () => _move(row, s, up: false),
            onDrop: () => _drop(s),
          ),
        ),
      AddName(
        what: 'Schritt',
        spoken: 'Neuer Schritt bei $name',
        hint: 'Eigener Schritt',
        ideas: bathSteps[part]!,
        have: [for (final s in steps) s.name],
        onAdd: (step) => db.addBathStep(part, step),
        // nichts blinkt, den Fokus zeigt der Rand
        showCursor: false,
      ),
    ],
  );
}

class _StepRow extends StatelessWidget {
  const _StepRow({
    required this.step,
    required this.onChange,
    required this.onPick,
    required this.onUp,
    required this.onDown,
    required this.onDrop,
  });

  final BathStepRow step;
  final ValueChanged<BathStepsCompanion> onChange;
  final void Function(BathLength, bool) onPick;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) {
    final name = step.name;
    final count = (step.secs / 30).round().clamp(1, _most);
    final rounds = [
      for (final MapEntry(key: length, value: word) in bathLengths.entries)
        if (_in(step, length)) word,
    ];
    return FoldRow(
      title: name,
      brief: '${_time(step.secs)}, ${rounds.isEmpty ? 'gerade in keiner Runde' : 'bei ${_listed(rounds)}'}',
      children: [
        CountStepper(
          label: '$name, Dauer',
          count: count,
          min: 1,
          max: _most,
          // Deo dauert ab Werk 20 Sekunden
          text: (n) => _time(n == count ? step.secs : n * 30),
          lessTip: '$name 30 Sekunden kürzer',
          moreTip: '$name 30 Sekunden länger',
          onChanged: (n) => onChange(BathStepsCompanion(secs: Value(n * 30))),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: length, value: word) in bathLengths.entries)
              PickChip(
                word,
                spoken: '$name bei $word',
                selected: _in(step, length),
                onSelected: (on) => onPick(length, on),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: onUp,
              icon: Icon(Icons.arrow_upward_rounded, size: iconSize(context)),
              label: Text('Höher', semanticsLabel: '$name höher'),
            ),
            OutlinedButton.icon(
              onPressed: onDown,
              icon: Icon(Icons.arrow_downward_rounded, size: iconSize(context)),
              label: Text('Tiefer', semanticsLabel: '$name tiefer'),
            ),
            TextButton.icon(
              onPressed: onDrop,
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: Text('Löschen', semanticsLabel: '$name löschen'),
            ),
          ],
        ),
      ],
    );
  }
}
