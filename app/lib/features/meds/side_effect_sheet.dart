import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart' show medWithDose, strengthNames;
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../tasks/labels.dart' show slotLabel;
import '../today/today.dart' show dateLabel, dayAndMonth, daysBefore;
import 'med_list.dart';

const _stoppedDays = 42;

// auch gerade abgesetzte, Beschwerden können nach dem Absetzen kommen
Future<List<Med>> effectMeds(AppDb db, String today) async {
  final from = daysBefore(today, _stoppedDays);
  return [
    ...await db.liveMeds(),
    for (final m in await db.stoppedMeds())
      if (m.deletedDay case final day? when day.compareTo(from) >= 0) m,
  ];
}

// ids der neuen Einträge, null wenn nichts gespeichert wurde
Future<List<String>?> showSideEffectSheet(BuildContext context, AppDb db, {String? medId, String? day}) async {
  final (meds, slots, today) = await db.transaction(() async {
    final today = await db.today();
    return (await effectMeds(db, today), await db.medSlotsOn(today), today);
  });
  final known = await loadKnownMeds();
  if (!context.mounted) return null;
  return showModalBottomSheet<List<String>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) =>
        _SideEffectSheet(db: db, meds: meds, slots: slots, known: known, today: today, day: day, medId: medId),
  );
}

class _SideEffectSheet extends StatefulWidget {
  const _SideEffectSheet({
    required this.db,
    required this.meds,
    required this.slots,
    required this.known,
    required this.today,
    this.day,
    this.medId,
  });

  final AppDb db;
  final List<Med> meds;
  final Map<String, List<int>> slots;
  final List<KnownMed> known;
  final String today;
  final String? day;
  final String? medId;

  @override
  State<_SideEffectSheet> createState() => _SideEffectSheetState();
}

class _SideEffectSheetState extends State<_SideEffectSheet> {
  final _what = TextEditingController();
  late final _firstMed = widget.medId ?? (widget.meds.length == 1 ? widget.meds.single.id : null);
  late String? _med = _firstMed;
  var _picks = const <String>[];
  // je Wort kleingeschrieben, damit der Vorschlag die Stärke des Getippten behält
  final _strengths = <String, int>{};
  late final _firstDay = widget.day ?? widget.today;
  late String _day = _firstDay;
  var _busy = false;
  var _failed = false;
  var _asking = false;
  final _askLine = GlobalKey();
  var _typed = '';

  @override
  void initState() {
    super.initState();
    _what.addListener(() {
      final typed = _what.text.trim();
      bool picked(String word) => _picks.any((w) => sameWord(w, word));
      // nur beim Weiterschreiben geht die Stärke mit, die eines Chips bleibt, wie sie ist
      if (!sameWord(typed, _typed) && !picked(_typed)) {
        final strength = _strengths.remove(_typed.toLowerCase());
        if (strength != null && typed.toLowerCase().startsWith(_typed.toLowerCase())) {
          _strengths.update(typed.toLowerCase(), (old) => picked(typed) ? old : strength, ifAbsent: () => strength);
        }
      }
      setState(() => _typed = typed);
    });
  }

  @override
  void dispose() {
    _what.dispose();
    super.dispose();
  }

  List<String> _effectsOf(String? medId) => switch (widget.meds.where((m) => m.id == medId).firstOrNull) {
    final med? => effectsOf(widget.known, med.name),
    null => const [],
  };

  List<String> get _all => withTyped(_picks, _what.text);

  String? get _open => _all.where((what) => !_strengths.containsKey(what.toLowerCase())).firstOrNull;

  // Vorschläge gehören zum Mittel, selbst Geschriebenes bleibt stehen
  void _pickMed(String id) => setState(() {
    final (old, next) = (_effectsOf(_med), _effectsOf(id));
    _picks = [
      for (final w in _picks)
        if (!old.contains(w) || next.contains(w)) w,
    ];
    _med = id;
  });

  // zwei Mittel können gleich heißen, auch mit derselben Dosis
  String _nameOf(Med med) {
    final twins = widget.meds.where((m) => m.name == med.name);
    return [
      twins.length > 1 ? medWithDose(med.name, med.dose) : med.name,
      if (med.deletedDay case final day?)
        'abgesetzt am ${dayAndMonth(day)}'
      else if (twins.where((m) => m.dose == med.dose && m.deletedDay == null).length > 1)
        med.asNeeded ? 'bei Bedarf' : (widget.slots[med.id] ?? const []).map(slotLabel).join(', '),
    ].join(', ');
  }

  Future<void> _pickDay() async {
    final picked = await pickDate(
      context,
      from: DateTime.parse(_day),
      first: DateTime.parse(widget.today).subtract(const Duration(days: 365)),
      last: DateTime.parse(widget.today),
      help: 'Bemerkt am',
    );
    if (picked == null) return;
    setState(() => _day = picked.toIso8601String().substring(0, 10));
  }

  Future<void> _save() async {
    if (_med == null || _open != null) {
      setState(() => _asking = true);
      return leadTo(_askLine);
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final ids = await widget.db.addSideEffects(
        medId: _med!,
        day: _day,
        strengths: {for (final what in _all) what: _strengths[what.toLowerCase()]!},
      );
      if (mounted) closeRoute(context, ids);
    } catch (e) {
      logCause('Nebenwirkung nicht gespeichert', e);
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
    final p = Palette.of(context);
    final effects = _effectsOf(_med);
    final all = _all;
    final asked = _asking && _med != null ? _open : null;

    return FormSheet(
      changed: all.isNotEmpty || _med != _firstMed || _day != _firstDay,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: all.isEmpty || _busy ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Nebenwirkung', style: type.headlineSmall)),
        if (widget.meds.length > 1) ...[
          const Heading('Medikament'),
          if (_asking && _med == null) AskLine('Um welches geht es?', key: _askLine),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final m in widget.meds)
                PickChip(_nameOf(m), selected: _med == m.id, onSelected: (_) => _pickMed(m.id)),
            ],
          ),
        ] else if (widget.meds.isNotEmpty) ...[
          const Heading('Medikament'),
          Text(_nameOf(widget.meds.single), style: type.bodyLarge),
        ],
        const Heading('Was merkst du?'),
        if (effects.isNotEmpty) ...[
          Text(
            'Diese Beschwerden stehen in der Packungsbeilage. Nicht alle bekommen sie.',
            style: type.bodySmall!.copyWith(color: p.inkSoft),
          ),
          const SizedBox(height: 10),
        ],
        WordPicks(
          label: effects.isEmpty ? 'Was merkst du?' : 'Etwas anderes',
          names: effects,
          picked: _picks,
          text: _what,
          onPick: (word, on) => setState(() => _picks = toggled(_picks, word, on)),
          hint: effects.isEmpty ? 'z. B. Kopfschmerzen' : 'Etwas anderes',
          // mit Vorschlägen läge die Tastatur sonst gleich darüber
          autofocus: effects.isEmpty && _med != null,
        ),
        const Heading('Wie stark'),
        if (all.isEmpty)
          Text('Erst antippen, was du merkst.', style: type.bodyLarge!.copyWith(color: p.inkSoft))
        else
          for (final what in all) ...[
            if (what == asked)
              AskLine('Wie stark ist es?', about: what, key: _askLine)
            else ...[
              Text(what, style: type.titleMedium),
              const SizedBox(height: 6),
            ],
            Wrap(
              spacing: 8,
              children: [
                for (final (i, name) in strengthNames.indexed)
                  ChoiceChip(
                    label: Text(name, semanticsLabel: '$what: $name'),
                    selected: _strengths[what.toLowerCase()] == i + 1,
                    onSelected: (_) => setState(() => _strengths[what.toLowerCase()] = i + 1),
                  ),
              ],
            ),
            if (what != all.last) const SizedBox(height: 14),
          ],
        // hier kommt jeder vorbei, die Stärke ist Pflicht
        const SizedBox(height: 16),
        Text(
          'Ist etwas stark oder macht es dir Sorgen, ruf in deiner Praxis an. Bei Fieber oder Hautausschlag '
          'ruf sofort dort an, auch wenn es leicht ist. Bei Atemnot, Brustschmerzen, Ohnmacht oder einem '
          'Krampfanfall ruf die 112. Setz das Medikament nicht allein ab.',
          style: type.bodySmall!.copyWith(color: p.inkSoft),
        ),
        const Heading('Wann'),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(onPressed: _pickDay, child: Text(dateLabel(_day))),
        ),
      ],
    );
  }
}
