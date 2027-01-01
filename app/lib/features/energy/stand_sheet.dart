import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/energy.dart';
import '../../data/money.dart';
import '../../src/rust/api/energy.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import 'energy.dart';
import 'form_parts.dart';

Future<Done?> showStandSheet(
  BuildContext context,
  AppDb db, {
  required MeterView view,
  required DateTime now,
  MeterReading? before,
  bool swap = false,
}) async {
  final others = <Done>[];
  final sheet = StandSheet(db: db, view: view, now: now, before: before, swap: swap, others: others);
  final done = await showEnergySheet(context, sheet);
  if (others.isEmpty) return done;
  return (
    text: (done ?? others.last).text,
    undo: () async {
      await done?.undo();
      for (final other in others.reversed) {
        await other.undo();
      }
    },
  );
}

class StandSheet extends StatefulWidget {
  const StandSheet({
    super.key,
    required this.db,
    required this.view,
    required this.now,
    this.before,
    this.swap = false,
    required this.others,
  });

  final AppDb db;
  final MeterView view;
  final DateTime now;
  final MeterReading? before;
  // gleich mit den Fragen zum neuen Zähler
  final bool swap;
  // im selben Zug geänderte andere Stände, sie gelten auch ohne „Speichern“ in diesem Blatt
  final List<Done> others;

  @override
  State<StandSheet> createState() => _StandSheetState();
}

class _StandSheetState extends State<StandSheet> with Saving {
  late final _today = calendarDay(widget.now);
  late final _stand = StandInput(high: widget.before?.high, low: widget.before?.low, unit: _meter.unit);
  late var _two = widget.before == null ? widget.view.meter.two : widget.before!.low != null;
  late var _day = widget.before?.day ?? _today;
  late var _view = widget.view;
  final _askLine = GlobalKey();
  late var _swap = widget.swap;
  late final _end = StandInput(unit: _meter.unit);
  late final _first = StandInput(high: 0, low: 0, unit: _meter.unit);
  String? _swapped;
  var _noDay = false;
  var _tried = false;
  // für diese Eingabe steht die Rückfrage schon da
  String? _asked;
  late final String _start = _shape();

  MeterRow get _meter => _view.meter;

  List<MeterReading> get _stands => _view.stands;

  @override
  void initState() {
    super.initState();
    _start;
    // „Ansehen“ führt hierher, dann steht gleich da, was nicht passt
    if (widget.view.odd.contains(widget.before?.day) && _doubt != null) _asked = _start;
    for (final input in [_stand, _end, _first]) {
      input.listen(() => setState(() {}));
    }
    _stand.highFocus.addListener(() {
      if (!_stand.highFocus.hasFocus && _doubt != null) setState(() => _asked = _shape());
    });
  }

  @override
  void dispose() {
    for (final input in [_stand, _end, _first]) {
      input.dispose();
    }
    super.dispose();
  }

  String _shape() => [
    _stand.shape(two: _two),
    _day,
    _swap,
    if (_swap) ...[_end.shape(two: _oldTwo), _first.shape(two: _two), _swapped, _noDay],
  ].join('\n');

  Iterable<MeterReading> get _rest => _stands.where((s) => s.id != widget.before?.id);

  TypedStand? get _now => switch (_stand.read(two: _two)) {
    null => null,
    (:final high, :final low) => (day: _day, high: high, low: low),
  };

  // solange der Stand von jetzt fehlt, gilt der neueste
  MeterReading? get _old => switch (_now) {
    null => _rest.where((s) => s.mark != ReadingMark.guessed && s.day.compareTo(_day) <= 0).firstOrNull,
    final now => lastOfOld(_rest, now),
  };

  // der alte Zähler kann ein anderes Zählwerk gehabt haben als der neue
  bool get _oldTwo => _old == null ? _two : _old!.low != null;

  // ab hier ist schon der neue abgelesen
  String get _newDay => switch (_now) {
    null => _day,
    final now => standsOfNew(_rest, now).lastOrNull?.day ?? _day,
  };

  MeterQuestion? get _doubt {
    final typed = _stand.read(two: _two);
    if (typed == null || _swap) return null;
    return triedRule(
      () => meterDoubt(
        meter: meterFact(_meter, _rest, const []),
        fresh: MeterStand(day: _day, high: typed.high, low: typed.low, mark: widget.before?.mark ?? ReadingMark.read),
      ),
    );
  }

  // die roten Stellen darf man weglassen
  static int _whole(int? n) => (n ?? 0) ~/ 1000;

  String? get _missing {
    if (_stand.missing(two: _two) case final missing?) return missing;
    if (!_swap) return null;
    if (_swapped == null && !_noDay) return 'Such noch aus, wann er getauscht wurde.';
    if (!_noDay) {
      final last = _old?.day;
      if (last != null && _swapped!.compareTo(last) < 0) {
        return 'Am ${nearDay(last, _today)} hast du noch den alten abgelesen.';
      }
      if (_swapped!.compareTo(_newDay) > 0) return 'Am ${nearDay(_newDay, _today)} hast du schon den neuen abgelesen.';
    }
    if (!_end.empty(two: _oldTwo) && _end.read(two: _oldTwo) == null) return _end.unclear(two: _oldTwo);
    final (end, old) = (_end.read(two: _oldTwo), _old);
    if (end != null && old != null && (_whole(end.high) < _whole(old.high) || _whole(end.low) < _whole(old.low))) {
      return 'Der alte stand am ${nearDay(old.day, _today)} schon auf ${standsText(old, _meter.unit)}.';
    }
    if (_noDay) return null;
    final first = _first.read(two: _two);
    if (first == null) return _first.unclear(two: _two);
    final now = _now!;
    bool over(int high, int? low) => first.high > high || (first.low ?? 0) > (low ?? 0);
    if (over(now.high, now.low)) return 'Der Anfang ist höher als der Stand jetzt.';
    final earliest = standsOfNew(_rest, now).where((s) => s.day != _day).lastOrNull;
    if (earliest != null && over(earliest.high, earliest.low)) {
      return 'Der Anfang ist höher als der Stand vom ${nearDay(earliest.day, _today)}.';
    }
    return null;
  }

  void _save({bool sure = false}) {
    if (_missing != null) {
      leaveField(_missing);
      return setState(() => _tried = true);
    }
    if (!sure && _doubt != null && _asked != _shape()) {
      setState(() => _asked = _shape());
      leadTo(_askLine);
      return;
    }
    final typed = _stand.read(two: _two)!;
    save('Zählerstand', () async {
      final undo = _swap
          ? await widget.db.swapMeter(
              _meter,
              swapped: _noDay ? null : _swapped,
              end: _end.read(two: _oldTwo),
              start: _first.read(two: _two) ?? (high: 0, low: _two ? 0 : null),
              stand: (day: _day, high: typed.high, low: typed.low),
              before: widget.before,
              now: widget.now,
            )
          : await widget.db.putReading(
              _meter,
              day: _day,
              high: typed.high,
              low: typed.low,
              before: widget.before,
              now: widget.now,
            );
      return (
        text: switch (widget.before) {
          _ when _swap => 'Neuer Zähler eingetragen.',
          null => 'Stand eingetragen: ${_meter.title}',
          _ => 'Stand geändert: ${_meter.title}',
        },
        undo: undo,
      );
    });
  }

  void _delete() => save('Zählerstand', () async {
    final undo = await widget.db.deleteReading(widget.before!);
    return (text: 'Stand vom ${nearDay(widget.before!.day, _today)} gelöscht.', undo: undo);
  });

  // der andere Stand liegt im Blatt darüber, danach geht es hier weiter
  Future<void> _openOther(MeterStand stand, {bool swap = false}) async {
    final row = _stands.where((s) => s.day == stand.day && s.high == stand.high && s.mark == stand.mark).firstOrNull;
    if (row == null) return;
    final done = await showStandSheet(context, widget.db, view: _view, now: widget.now, before: row, swap: swap);
    if (done == null || !mounted) return;
    widget.others.add(done);
    try {
      final page = await widget.db.energyPage(widget.now);
      final fresh = page.meters.where((v) => v.meter.id == _meter.id).firstOrNull;
      if (mounted && fresh != null) setState(() => _view = fresh);
    } catch (e) {
      logCause('Zählerstände nicht neu geladen', e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = _stands.where((s) => s.id != widget.before?.id && s.mark != ReadingMark.guessed).firstOrNull;
    final doubt = _asked == _shape() ? _doubt : null;
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return FormSheet(
      changed: _shape() != _start,
      busy: busy,
      failed: failed,
      foot: SheetFoot(missing: _tried ? _missing : null, word: 'Speichern', onPressed: busy ? null : _save),
      children: [
        SheetTitle(
          _swap
              ? 'Neuer Zähler für ${_meter.title}'
              : widget.before != null
              ? 'Stand ändern'
              : _meter.title,
        ),
        if (_swap)
          Heading(widget.before == null ? 'Stand jetzt' : 'Stand am neuen', padding: EdgeInsets.only(bottom: 8)),
        StandFields(about: 'Stand', input: _stand, two: _two, big: true),
        const SizedBox(height: 8),
        if (last != null && !_swap)
          Text(
            'Letzter Stand: ${standsText(last, _meter.unit)} am ${nearDay(last.day, _today)}',
            semanticsLabel: aloud('Letzter Stand: ${standsText(last, _meter.unit)} am ${nearDay(last.day, _today)}'),
            style: soft,
          ),
        // bei MWh wären das bis zu tausend Kilowattstunden
        if (_meter.unit != MeterUnit.mwh) Text('Die roten Stellen kannst du weglassen.', style: soft),
        if (_meter.kind == MeterKind.power) TwoSwitch(two: _two, onChanged: (two) => setState(() => _two = two)),
        const Heading('Wann hast du abgelesen?'),
        DayChips(
          day: _day,
          today: _today,
          help: 'Wann hast du abgelesen?',
          onChanged: (day) => setState(() => _day = day),
        ),
        if (_swap) ..._swapPart(),
        if (doubt != null) _question(doubt),
        if (widget.before != null) ...[
          const SizedBox(height: 12),
          QuietButton('Stand löschen', Icons.delete_outline_rounded, onPressed: busy ? null : _delete),
        ],
      ],
    );
  }

  Widget _question(MeterQuestion doubt) {
    final unit = unitNames[_meter.unit];
    final stand = doubt.stand;
    String there() => switch (stand!.low) {
      null => standText(stand.high),
      final low => 'HT ${standText(stand.high)} und NT ${standText(low)}',
    };
    final text = switch (doubt.doubt) {
      MeterDoubt.below => 'Am ${nearDay(stand!.day, _today)} stand er auf ${there()}. Zähler laufen nicht rückwärts.',
      MeterDoubt.above => 'Am ${nearDay(stand!.day, _today)} stand er erst auf ${there()}.',
      MeterDoubt.tooMuch =>
        'Das wären etwa ${perDayText(doubt.perDay!)}\u00a0$unit am Tag, sonst sind es etwa ${perDayText(doubt.usual!)}.',
    };
    return Padding(
      key: _askLine,
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(text, semanticsLabel: aloud(text), style: Theme.of(context).textTheme.bodyLarge),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (word, icon, onTap) in [
                if (doubt.doubt == MeterDoubt.tooMuch) ('Stimmt so', Icons.check_rounded, () => _save(sure: true)),
                ('Ändern', Icons.edit_rounded, _stand.highFocus.requestFocus),
                if (doubt.doubt == MeterDoubt.below)
                  ('Alten Stand ändern', Icons.history_rounded, () => _openOther(stand!)),
                if (doubt.doubt == MeterDoubt.above)
                  ('Späteren Stand ändern', Icons.update_rounded, () => _openOther(stand!)),
                if (doubt.doubt == MeterDoubt.below)
                  ('Neuer Zähler', Icons.swap_horiz_rounded, () => setState(() => _swap = true)),
                // hier ist der spätere Stand der erste vom neuen
                if (doubt.doubt == MeterDoubt.above)
                  ('Danach kam ein neuer', Icons.swap_horiz_rounded, () => _openOther(stand!, swap: true)),
              ])
                OutlinedButton.icon(
                  onPressed: busy ? null : onTap,
                  icon: Icon(icon, size: iconSize(context)),
                  label: Text(word),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _pickSwap() async {
    final picked = await pickPast(context, _swapped ?? _newDay, _newDay, 'Wann wurde er getauscht?', first: _old?.day);
    if (picked == null || !mounted) return;
    setState(() {
      _swapped = picked;
      _noDay = false;
    });
  }

  List<Widget> _swapPart() => [
    const Heading('Wann wurde er getauscht?'),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        PickChip(
          _swapped == null ? 'Tag auswählen' : nearDay(_swapped!, _today),
          mark: Icons.event_rounded,
          selected: _swapped != null && !_noDay,
          onSelected: (_) => _pickSwap(),
        ),
        PickChip('Weiß ich nicht', selected: _noDay, onSelected: (on) => setState(() => _noDay = on)),
      ],
    ),
    const Heading('Wo stand der alte am Schluss?'),
    StandFields(about: 'Alter Zähler am Schluss', input: _end, two: _oldTwo),
    const SizedBox(height: 8),
    Text(
      'Das darf leer bleiben.',
      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
    ),
    if (!_noDay) ...[
      const Heading('Womit fing der neue an?'),
      StandFields(about: 'Neuer Zähler am Anfang', input: _first, two: _two),
    ],
    if (!widget.swap) ...[
      const SizedBox(height: 8),
      QuietButton('Doch derselbe Zähler', Icons.undo_rounded, onPressed: () => setState(() => _swap = false)),
    ],
  ];
}
