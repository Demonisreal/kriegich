import 'dart:async' show unawaited;

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/journeys.dart';
import '../../data/money.dart' show Undo;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../shell/tick_list.dart';
import '../tasks/labels.dart';
import '../today/today.dart' show daysBefore;
import 'packing.dart';

typedef JourneySaved = ({String title, Undo undo});

// again: neue Reise mit den Listen einer früheren
Future<JourneySaved?> showJourneySheet(
  BuildContext context,
  AppDb db, {
  required String today,
  Journey? journey,
  Journey? again,
}) => showModalBottomSheet<JourneySaved>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => JourneySheet(db: db, today: today, journey: journey, again: again),
);

const alsoInTrips = 'Steht dann auch unter „Losgehen“.';
const tripsAreOff = '„Losgehen“ ist aus, es kommt keine Meldung.';

const _feels = {Feel.cold: 'Kalt', Feel.cool: 'Kühl', Feel.mild: 'Mild', Feel.warm: 'Warm'};

class JourneySheet extends StatefulWidget {
  const JourneySheet({super.key, required this.db, required this.today, this.journey, this.again});

  final AppDb db;
  final String today;
  final Journey? journey;
  final Journey? again;

  @override
  State<JourneySheet> createState() => _JourneySheetState();
}

class _JourneySheetState extends State<JourneySheet> {
  Journey? get _old => widget.journey;
  Journey? get _like => _old ?? widget.again;

  late final _place = TextEditingController(text: _like?.place);
  late String? _start = _old?.startDay;
  late String? _end = _old?.endDay;
  late String _kind = _like?.kind ?? '';
  late Feel? _feel = _old?.feel;
  late bool _rain = _old?.rain ?? false;
  late int? _leave = _old?.leaveMin;
  late final _first = _shape();
  var _busy = false;
  var _failed = false;
  bool? _tripsOn;

  Object _shape() => (_place.text.trim(), _start, _end, _kind, _feel, _rain, _leave);

  @override
  void initState() {
    super.initState();
    _first;
    _place.addListener(() => setState(() {}));
    unawaited(_readTrips());
  }

  Future<void> _readTrips() async {
    try {
      final on = (await widget.db.prefs()).tripsOn;
      if (mounted) setState(() => _tripsOn = on);
    } catch (e) {
      logCause('Schalter für „Losgehen“ nicht gelesen', e);
    }
  }

  @override
  void dispose() {
    _place.dispose();
    super.dispose();
  }

  // null, wenn die Tage passen oder noch fehlen
  String? get _wrong {
    final (start, end) = (_start, _end);
    if (start == null || end == null) return null;
    if (end.compareTo(start) < 0) return 'Die Rückreise liegt vor der Abreise.';
    if (_old == null && end.compareTo(widget.today) < 0) return 'Die Reise ist schon vorbei.';
    return null;
  }

  Future<void> _pickDay({required bool start}) async {
    final today = widget.today;
    final (from, to) = (daysBefore(today, 365), daysBefore(today, -730));
    final day = (start ? _start : _end ?? _start) ?? today;
    final picked = await pickDate(
      context,
      from: DateTime.parse(day.compareTo(from) < 0 ? from : day),
      first: DateTime.parse(from),
      last: DateTime.parse(to),
      help: start ? 'Von' : 'Bis',
    );
    if (picked == null || !mounted) return;
    final chosen = picked.toIso8601String().substring(0, 10);
    setState(() => start ? _start = chosen : _end = chosen);
  }

  Future<void> _pickLeave() async {
    final min = _leave ?? 9 * 60;
    final picked = await pickTime(
      context,
      from: TimeOfDay(hour: min ~/ 60, minute: min % 60),
      help: 'Los um',
    );
    if (picked != null && mounted) setState(() => _leave = picked.hour * 60 + picked.minute);
  }

  Future<Undo> _write(String place, String start, String end) {
    final entry = JourneysCompanion(
      place: Value(place),
      startDay: Value(start),
      endDay: Value(end),
      leaveMin: Value(_leave),
      kind: Value(_kind),
      feel: Value(_feel),
      rain: Value(_rain ? true : null),
    );
    Value<String> fitted(Journey from, String packing, {bool fresh = false}) {
      final list = refit(tickList(packing), from, startDay: start, endDay: end, feel: _feel);
      return Value(tickJson(fresh ? unticked(list) : list));
    }

    final db = widget.db;
    if (_old case final old?) {
      return db.changeJourney(old.id, entry, packing: (now) => fitted(old, now).value);
    }
    final again = widget.again;
    if (again == null) return db.addJourney(entry);
    return db.addJourney(
      entry.copyWith(
        spareDays: Value(again.spareDays),
        packing: fitted(again, again.packing, fresh: true),
        leaving: Value(tickJson(unticked(tickList(again.leaving)))),
      ),
    );
  }

  Future<void> _save() async {
    final (start, end) = (_start, _end);
    if (_busy || start == null || end == null || _wrong != null) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final place = _place.text.trim();
    try {
      final undo = await _write(place, start, end);
      if (mounted) closeRoute<JourneySaved>(context, (title: place.isEmpty ? 'Reise' : place, undo: undo));
    } catch (e) {
      logCause('Reise nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  Widget _day(String word, String? day, {required bool start}) => OutlinedButton.icon(
    onPressed: () => _pickDay(start: start),
    icon: Icon(Icons.event_rounded, size: iconSize(context)),
    label: Text(day == null ? word : '$word ${shortDay(day)}', semanticsLabel: day == null ? '$word wählen' : null),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final wrong = _wrong;
    final ready = _start != null && _end != null && wrong == null;
    return FormSheet(
      changed: _shape() != _first,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: ready && !_busy ? _save : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text(_old == null ? 'Reise' : 'Reise ändern', style: type.titleLarge)),
        const Heading('Wohin?'),
        FillChips(names: journeyPlaces, text: _place),
        Semantics(
          label: 'Wohin?',
          child: TextField(
            controller: _place,
            enableIMEPersonalizedLearning: false,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'z. B. Hamburg', counterText: ''),
          ),
        ),
        const Heading('Von und Bis'),
        Wrap(spacing: 8, runSpacing: 8, children: [_day('Von', _start, start: true), _day('Bis', _end, start: false)]),
        const SizedBox(height: 8),
        Semantics(
          liveRegion: true,
          child: Text(
            wrong ?? 'Mehr muss nicht sein.',
            style: wrong == null ? type.bodyMedium!.copyWith(color: p.inkSoft) : type.bodyLarge,
          ),
        ),
        const Heading('Was für eine?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final kind in journeyKinds)
              PickChip(kind, selected: _kind == kind, onSelected: (on) => setState(() => _kind = on ? kind : '')),
          ],
        ),
        const Heading('Wie wird das Wetter?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: feel, value: word) in _feels.entries)
              PickChip(word, selected: _feel == feel, onSelected: (on) => setState(() => _feel = on ? feel : null)),
            PickChip('Regen', selected: _rain, onSelected: (on) => setState(() => _rain = on)),
          ],
        ),
        const Heading('Wann musst du los?'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _pickLeave,
              icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
              label: Text(_leave == null ? 'Uhrzeit wählen' : '${clock(_leave!)}\u00a0Uhr'),
            ),
            if (_leave != null)
              TextButton.icon(
                onPressed: () => setState(() => _leave = null),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: const Text('Ohne Uhrzeit'),
              ),
          ],
        ),
        if ((_leave, _tripsOn) case (_?, final on?)) ...[
          const SizedBox(height: 8),
          Text(on ? alsoInTrips : tripsAreOff, style: type.bodyMedium!.copyWith(color: p.inkSoft)),
        ],
      ],
    );
  }
}
