import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/med_plan.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../tasks/labels.dart';
import 'as_needed.dart';
import 'med_editor_screen.dart' show pieceText;
import 'slot_times.dart';

String switchTitle({required bool toNeed}) => toNeed ? 'Auf Bedarf umstellen' : 'Auf feste Zeiten umstellen';

// ID des neuen Eintrags, null heißt nicht umgestellt
Future<String?> showSwitchSheet(BuildContext context, AppDb db, Med med, {DateTime Function() now = DateTime.now}) =>
    showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => SwitchSheet(db: db, med: med, now: now),
    );

class SwitchSheet extends StatefulWidget {
  const SwitchSheet({super.key, required this.db, required this.med, this.now = DateTime.now});

  final AppDb db;
  final Med med;
  final DateTime Function() now;

  @override
  State<SwitchSheet> createState() => _SwitchSheetState();
}

class _SwitchSheetState extends State<SwitchSheet> {
  final _slots = <int>[];
  // was Mika vor dem Tipp liest, leer bis geladen
  var _facts = const <String>[];
  var _loads = 0;
  var _busy = false;
  // was nicht geklappt hat
  String? _trouble;
  var _unread = false;
  var _moved = false;
  // der Knopf wartet, bis die Vorschau zu den gewählten Zeiten passt
  var _ready = false;

  bool get _toNeed => !widget.med.asNeeded;

  @override
  void initState() {
    super.initState();
    _look();
  }

  String _names(Iterable<int> slots) =>
      slots.map((s) => s == wakeSlot ? '„Nach dem Aufwachen“' : '${clock(s)}\u00a0Uhr').join(', ');

  Future<List<String>> _read(DateTime at) async {
    final db = widget.db;
    final covers = await db.coveredBy(widget.med.id, _slots, at);
    final recent = [for (final (t, _) in await db.recentIntakes(widget.med.id, at)) t];
    final past = [
      for (final t in recent)
        if (!t.takenAt.isAfter(at)) t,
    ];
    final ahead = [
      for (final t in recent)
        if (t.takenAt.isAfter(at)) t.takenAt,
    ];
    final prefs = await db.prefs();
    final day = await db.today();
    final med = (await db.medFacts()).firstWhere((f) => f.id == widget.med.id);
    final counted = med.counts.isNotEmpty;
    final plan = planOn(med, day, (await db.medSlotsOn(day))[med.id] ?? const []);
    final each = pieceText(onePieces(plan, med.perIntake));
    final todays = {for (final (t, _) in covers) t.id};
    final now = past.where((t) => todays.contains(t.id));
    final begin = 'Er beginnt um ${clock(prefs.dayStartMin)}\u00a0Uhr.';
    final covered = {for (final (_, slot) in covers) ?slot};
    final open = _slots.where((s) => !covered.contains(s));
    final quiet = _slots.where((s) => s != wakeSlot && inQuiet(s, prefs));
    String listed(Iterable<IntakeRow> rows) => rows.map((t) => intakeText(t, at)).join(' und ');
    return [
      past.isEmpty
          ? 'In den letzten 24 Stunden ist nichts eingetragen.'
          : 'In den letzten 24 Stunden eingetragen: ${listed(past)}.',
      if (ahead.isNotEmpty) laterText(ahead, at),
      if (past.isNotEmpty && now.isEmpty)
        'Für den heutigen Tag gilt davon nichts. $begin'
      else if (now.length < past.length)
        'Für den heutigen Tag gilt davon nur: ${listed(now)}. $begin',
      if (_toNeed) ...[
        if (past.isNotEmpty) 'Das zählt danach bei den letzten 24 Stunden mit.',
        'Die festen Zeiten fallen weg. Kriegich erinnert dich nicht mehr, und auf „Heute“ steht es auch nicht mehr.',
        if (isSplit(plan)) 'Bei Bedarf trägst du dann $each ein. Ändern kannst du das danach beim Medikament.',
        switch (widget.med.maxIn24h) {
          null => 'Eine eigene Grenze kannst du danach eintragen.',
          final max => limitText(max),
        },
      ] else ...[
        if (_slots.length > 1) 'Je Einnahme gilt $each. Verschiedene Zahlen stellst du danach beim Medikament ein.',
        if (covered.isNotEmpty) 'Für heute gilt damit als genommen: ${_names(_slots.where(covered.contains))}.',
        if (open.isNotEmpty) 'Auf „Heute“ steht danach noch: ${_names(open)}.',
        if (open.isEmpty && _slots.isNotEmpty) 'Auf „Heute“ steht danach keine Einnahme mehr offen.',
        if (quiet.isNotEmpty) 'In deiner Ruhezeit kommt die Erinnerung leise: ${_names(quiet)}.',
        if (widget.med.maxIn24h != null) 'Bei festen Zeiten prüft Kriegich deine eingetragene Grenze nicht.',
      ],
      if (counted) 'Die gezählten Stücke in der Packung gehen nicht mit. Zähl danach neu, wenn du mitzählen magst.',
    ];
  }

  Future<void> _look() async {
    final mine = ++_loads;
    try {
      final facts = await _read(widget.now());
      if (mounted && mine == _loads) {
        setState(() {
          _facts = facts;
          _ready = true;
        });
      }
    } catch (e) {
      logCause('Umstellen nicht geladen', e);
      if (!mounted || mine != _loads) return;
      setState(() {
        _facts = const [];
        _unread = true;
        _trouble = 'Was sich ändert, ließ sich nicht laden.';
      });
    }
  }

  void _set(void Function() change) {
    setState(() {
      change();
      _slots.sort(bySlot);
      _moved = _unread = _ready = false;
      _trouble = null;
    });
    _look();
  }

  Future<void> _pick([int? old]) async {
    final min = await pickSlotTime(context, old);
    if (min == null || !mounted) return;
    _set(() {
      _slots.remove(old);
      if (!_slots.contains(min)) _slots.add(min);
    });
  }

  Future<void> _switch() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _trouble = null;
    });
    try {
      final at = widget.now();
      final facts = await _read(at);
      // inzwischen ist eine Zeit vorbei oder ein neuer Tag: erst lesen lassen, dann umstellen
      if (facts.join() != _facts.join()) {
        if (!mounted) return;
        return setState(() {
          _facts = facts;
          _moved = true;
          _busy = false;
        });
      }
      final id = await widget.db.switchMed(widget.med.id, asNeeded: _toNeed, slots: _slots, at: at);
      if (mounted) closeRoute(context, id);
    } catch (e) {
      logCause('Umstellen gescheitert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _trouble = 'Das Umstellen hat nicht geklappt. Tipp noch mal auf „Umstellen“.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final ready = !_busy && _ready && (_toNeed || _slots.isNotEmpty);

    return PopScope(
      canPop: !_busy,
      child: FormSheet(
        busy: _busy,
        foot: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_trouble case final trouble?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Semantics(liveRegion: true, child: Text(trouble, style: type.bodyLarge)),
              ),
            FilledButton.icon(
              onPressed: _unread
                  ? () => _set(() {})
                  : ready
                  ? _switch
                  : null,
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
              icon: Icon(_unread ? Icons.refresh_rounded : Icons.swap_horiz_rounded, size: iconSize(context)),
              label: Text(_unread ? 'Noch mal laden' : 'Umstellen'),
            ),
          ],
        ),
        children: [
          Semantics(
            header: true,
            child: Text(switchTitle(toNeed: _toNeed), style: type.headlineSmall),
          ),
          const SizedBox(height: 4),
          Text(widget.med.name, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
          if (!_toNeed) ...[
            const Heading('Wann nimmst du es?'),
            Align(
              alignment: Alignment.centerLeft,
              child: FilterChip(
                label: const Text('Nach dem Aufwachen'),
                selected: _slots.contains(wakeSlot),
                onSelected: (on) => _set(() => on ? _slots.add(wakeSlot) : _slots.remove(wakeSlot)),
              ),
            ),
            const SizedBox(height: 8),
            SlotTimes(slots: _slots, onPick: _pick, onRemove: (min) => _set(() => _slots.remove(min))),
          ],
          if (_facts.isNotEmpty) const Heading('Was sich ändert'),
          if (_moved)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Semantics(
                liveRegion: true,
                child: Text('Inzwischen gilt etwas anderes. Lies es noch einmal.', style: type.titleMedium),
              ),
            ),
          for (final fact in _facts)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(fact, style: type.bodyLarge),
            ),
        ],
      ),
    );
  }
}
