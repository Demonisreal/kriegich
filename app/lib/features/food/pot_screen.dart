import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/section_card.dart';
import '../today/today.dart';
import 'food.dart';
import 'kcal.dart';
import 'macros.dart';
import 'scan_kit.dart';
import 'worth_sheet.dart';

// was an dem Tag im Topf war; das Rezept bleibt, wie es ist
class PotScreen extends StatefulWidget {
  const PotScreen({super.key, required this.db, required this.live, required this.pot, this.scan});

  final AppDb db;
  final ValueListenable<Today?> live;
  final Pot pot;
  final ScanKit? scan;

  @override
  State<PotScreen> createState() => _PotScreenState();
}

class _PotScreenState extends State<PotScreen> {
  late var _pot = widget.pot;
  late final StreamSubscription<void> _changes;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.kcalChanges.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final pot = await db.potRow(widget.pot.id);
      if (mounted) setState(() => _pot = pot);
    } catch (e) {
      logCause('Topf nicht geladen', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    final parts = potParts(_pot);
    final gap = gapText(parts);
    return Scaffold(
      appBar: AppBar(title: const Text('Kalorien im Topf')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(potName(_pot, widget.live.value?.day ?? _pot.day), style: type.headlineSmall),
                ),
                if (totalText(potFact(_pot)) ?? (gap == null ? 'Kalorien sind noch unbekannt.' : null)
                    case final line?) ...[
                  const SizedBox(height: 4),
                  Text(line, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                ],
                if (portionLine(potFact(_pot)) case final line?) ...[
                  const SizedBox(height: 4),
                  Text(line, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                ],
              ],
            ),
          ),
          if (parts.isEmpty)
            const SoftNote('Zu diesem Topf stehen keine Zutaten da.')
          else
            SectionCard(
              heading: 'Zutaten',
              children: [
                for (final (at, part) in parts.indexed)
                  PartRow(
                    label: partName(part),
                    part: part,
                    onTap: () => fillWorth(
                      context,
                      db,
                      spot: PotSpot(_pot.id, at),
                      part: part,
                      label: partName(part),
                      scan: widget.scan,
                    ),
                  ),
                if (gap != null) Text(gap, style: type.bodySmall!.copyWith(color: p.inkSoft)),
              ],
            ),
          SectionCard(
            heading: 'Wiegen',
            children: [
              MergeSemantics(
                child: Semantics(
                  button: true,
                  child: InkWell(
                    onTap: () => weighPot(context, db, _pot),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('Gewicht vom Essen', style: type.bodyLarge),
                                Text(switch (_pot.weightG) {
                                  null => 'Noch nicht gewogen',
                                  final grams => amountText(grams.toDouble(), FoodUnit.g),
                                }, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                              ],
                            ),
                          ),
                          Icon(
                            _pot.weightG == null ? Icons.add_rounded : Icons.chevron_right_rounded,
                            color: p.inkSoft,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Text(
                'Nur nötig, wenn du in Gramm einträgst, was du gegessen hast.',
                style: type.bodySmall!.copyWith(color: p.inkSoft),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// null, wenn nichts gespeichert wurde; aus einem Sheet heraus läge die Snackbar darunter
Future<Filled?> askPotWeight(BuildContext context, AppDb db, Pot pot) => showModalBottomSheet<Filled>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _PotWeight(db, pot),
);

Future<void> weighPot(BuildContext context, AppDb db, Pot pot) async {
  final filled = await askPotWeight(context, db, pot);
  if (filled != null && context.mounted) snack(context, filled.text, undo: filled.undo);
}

class _PotWeight extends StatefulWidget {
  const _PotWeight(this.db, this.pot);

  final AppDb db;
  final Pot pot;

  @override
  State<_PotWeight> createState() => _PotWeightState();
}

class _PotWeightState extends State<_PotWeight> {
  late final _grams = TextEditingController(text: _start);
  bool _busy = false;
  bool _failed = false;

  String get _start => widget.pot.weightG?.toString() ?? '';

  // ganze Gramm; leer nimmt das alte Gewicht weg
  bool get _fits => switch (numberIn(_grams.text)?.round()) {
    null => _grams.text.trim().isEmpty,
    final grams => grams >= 1 && grams <= maxGrams,
  };

  @override
  void dispose() {
    _grams.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final undo = await widget.db.setPotWeight(widget.pot.id, numberIn(_grams.text)?.round());
      if (mounted) closeRoute<Filled>(context, (text: 'Gewicht gespeichert', undo: undo));
    } catch (e) {
      logCause('Topfgewicht nicht gespeichert', e);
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
    final ready = _fits && _grams.text.trim() != _start && !_busy;
    return FormSheet(
      changed: _grams.text.trim() != _start,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: ready ? _save : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Gewicht vom Essen', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(
          'Alles, was gekocht im Topf war, ohne den Topf selbst.',
          style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
        ),
        const Heading('In Gramm'),
        Semantics(
          label: 'Gewicht in Gramm',
          child: TextField(
            controller: _grams,
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'z. B. 1200'),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => ready ? _save() : null,
          ),
        ),
      ],
    );
  }
}
