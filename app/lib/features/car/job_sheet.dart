import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/car.dart';
import '../../data/car_tables.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay, triedRule;
import '../../src/rust/api/car.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/sheets.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../today/today.dart' show daysBefore, monthNames;
import 'car.dart';
import 'entry_form.dart';

// darunter lohnt die Frage nicht, wie lange es hält
const _lastingFrom = 10000;
const _serviceKm = 15000;

Future<Done?> showJobSheet(
  BuildContext context,
  AppDb db, {
  required CarPage page,
  required DateTime now,
  CarLogRow? before,
}) => showCarSheet(context, JobSheet(db: db, page: page, now: now, before: before));

class JobSheet extends StatefulWidget {
  const JobSheet({super.key, required this.db, required this.page, required this.now, this.before});

  final AppDb db;
  final CarPage page;
  final DateTime now;
  final CarLogRow? before;

  @override
  State<JobSheet> createState() => _JobSheetState();
}

class _JobSheetState extends State<JobSheet> with Saving, EntryForm {
  late var _kind = before?.kind;
  late final _what = TextEditingController(text: before?.what ?? '');
  late var _months = before?.lastsMonths;
  late var _otherTime = _months != null && !_times.containsKey(_months);
  // null heißt: der vorgeschlagene Monat
  String? _plaque;
  var _pickPlaque = false;
  var _plaqueLater = false;
  // null, solange niemand etwas zum nächsten Service angetippt hat
  ServiceDue? _next;
  var _tried = false;
  late final String _start;

  static const _times = {12: '1 Jahr', 24: '2 Jahre', 48: '4 Jahre'};

  @override
  AppDb get db => widget.db;
  @override
  CarPage get page => widget.page;
  @override
  DateTime get now => widget.now;
  @override
  CarLogRow? get before => widget.before;

  @override
  void initState() {
    super.initState();
    _what.addListener(() => setState(() {}));
    _start = _shape();
  }

  @override
  void dispose() {
    _what.dispose();
    super.dispose();
  }

  String _shape() => [_kind, amount.text, _what.text, km.text, day, _months, _plaque, _plaqueLater, _next].join('\n');

  bool get _lasting => (cents ?? 0) >= _lastingFrom;

  String? get _suggested => triedRule(() => carNextPlaque(inspected: day));

  // ein nachgetragener Eintrag sagt nichts über den nächsten Termin, wenn es einen neueren gibt
  bool get _newest => !page.log.any((l) => l.kind == _kind && l.day.compareTo(day) > 0);

  bool get _newPlaque => _newest && (page.car?.inspection ?? '').compareTo(_suggested ?? '') <= 0;

  // vor längerer Zeit gemacht: der eingetragene Termin kann schon von danach sein
  bool get _keepsService => day.compareTo(daysBefore(page.day, 1)) < 0 && _service != _noService;

  ServiceDue get _service => (day: page.car?.serviceDay, km: page.car?.serviceKm, unclear: false);

  String? get _missing {
    if (_kind == null) return 'Tipp noch an, was es war.';
    if (amount.text.trim().isNotEmpty && cents == null) return amountUnclear;
    if (km.text.trim().isNotEmpty && parseKm(km.text) == null) return kmUnclear;
    if (_kind == CarEntry.service && _newest && (_next?.unclear ?? false)) return kmUnclear;
    return null;
  }

  CarsCompanion? get _car => switch (_kind) {
    _ when before != null => null,
    CarEntry.inspection when !_plaqueLater && _newPlaque => CarsCompanion(inspection: Value(_plaque ?? _suggested)),
    CarEntry.service when _newest && (_next != null || !_keepsService) => CarsCompanion(
      // ohne Antwort ist der alte Termin mit diesem Service erledigt
      serviceDay: Value(_next?.day),
      serviceKm: Value(_next?.km),
    ),
    _ => null,
  };

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final kind = _kind!;
    final what = _what.text.trim();
    final sum = cents == 0 ? null : cents;
    save('Auto-Eintrag', () async {
      final undo = await db.putCarEntry(
        CarLogCompanion(
          kind: Value(kind),
          cents: Value(sum),
          km: Value(savedKm),
          what: Value(what),
          lastsMonths: Value(_lasting ? _months : null),
        ),
        before: before,
        at: at,
        spendName: kind != CarEntry.other
            ? entryNames[kind]!
            : what.isEmpty
            ? carHeading
            : what,
        same: same,
        wrongKm: wrongKm,
        car: _car,
      );
      final about = sum == null ? entryNames[kind]! : euros(sum);
      return (text: '${before == null ? 'Eingetragen' : 'Geändert'}: $about', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _shape() != _start,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      missing: _tried ? _missing : null,
      word: before == null ? 'Eintragen' : 'Speichern',
      onPressed: busy ? null : _save,
    ),
    children: [
      sheetTitle('Was war mit dem Auto?'),
      const SizedBox(height: 16),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: kind, value: word) in entryNames.entries)
            if (kind != CarEntry.fuel)
              PickChip(word, selected: _kind == kind, onSelected: (_) => setState(() => _kind = kind)),
        ],
      ),
      if (before == null && _kind == CarEntry.inspection)
        if (_newPlaque)
          ..._plaquePart()
        else if (page.inspection case final plaque?)
          _stays('Die Plakette bleibt: ${plaqueText(plaque)}.'),
      if (before == null && _kind == CarEntry.service && _newest) ...[
        const Heading('Wann ist der nächste?'),
        NextService(
          from: day,
          km: parseKm(km.text) ?? page.log.where((l) => l.km != null).firstOrNull?.km,
          start: _next ?? _noService,
          later: _next != null || !_keepsService,
          onChanged: (next) => setState(() => _next = next),
        ),
        if (_next == null && _keepsService) _stays('Ohne Antwort bleibt der Termin, der schon dasteht.'),
      ],
      const Heading('Was hat es gekostet?'),
      AmountField(label: 'Betrag', text: amount),
      ?sameLine(),
      if (_lasting) ..._timePart(),
      ...dayPart(),
      const Heading('Ein Wort dazu, wenn du magst'),
      FillChips(names: jobIdeas, text: _what),
      Semantics(
        label: 'Ein Wort dazu',
        child: TextField(
          controller: _what,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
        ),
      ),
      ...kmPart('Kilometerstand, wenn du magst'),
      ?deleteButton(),
    ],
  );

  Widget _stays(String text) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
  );

  List<Widget> _timePart() => [
    const Heading('Wie lange hält das etwa?'),
    Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final MapEntry(key: months, value: word) in _times.entries)
          PickChip(
            word,
            selected: !_otherTime && _months == months,
            onSelected: (on) => setState(() {
              _months = on ? months : null;
              _otherTime = false;
            }),
          ),
        PickChip(
          'Andere Zeit',
          selected: _otherTime,
          onSelected: (on) => setState(() {
            _months = on ? 36 : null;
            _otherTime = on;
          }),
        ),
      ],
    ),
    if (_otherTime) ...[
      const SizedBox(height: 8),
      CountStepper(
        label: 'Hält etwa',
        count: _months! ~/ 12,
        min: 1,
        max: 15,
        text: (n) => n == 1 ? '1 Jahr' : '$n Jahre',
        lessTip: 'Kürzer',
        moreTip: 'Länger',
        onChanged: (n) => setState(() => _months = n * 12),
      ),
    ],
  ];

  List<Widget> _plaquePart() {
    final suggested = _suggested;
    return [
      const Heading('Was steht jetzt auf der Plakette?'),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          if (suggested != null)
            PickChip(
              fullMonth('$suggested-01'),
              selected: !_pickPlaque && !_plaqueLater,
              onSelected: (_) => setState(() {
                _plaque = null;
                _pickPlaque = false;
                _plaqueLater = false;
              }),
            ),
          PickChip(
            'Anderer Monat',
            selected: _pickPlaque,
            onSelected: (_) => setState(() {
              _plaque = suggested;
              _pickPlaque = true;
              _plaqueLater = false;
            }),
          ),
          PickChip(
            'Trag ich später ein',
            selected: _plaqueLater,
            onSelected: (_) => setState(() {
              _plaque = null;
              _pickPlaque = false;
              _plaqueLater = true;
            }),
          ),
        ],
      ),
      if (_pickPlaque) ...[
        const SizedBox(height: 12),
        MonthPick(month: _plaque, today: page.day, onChanged: (month) => setState(() => _plaque = month)),
      ],
    ];
  }
}

// Monat und Jahr zum Antippen, JJJJ-MM
class MonthPick extends StatelessWidget {
  const MonthPick({super.key, required this.month, required this.today, required this.onChanged});

  final String? month;
  final String today;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.parse(today);
    final picked = month == null ? null : DateTime.parse('$month-01');
    void set(int year, int month) => onChanged('$year-${'$month'.padLeft(2, '0')}');
    return MonthChips(
      month: picked?.month,
      year: picked?.year,
      from: now.year - 1,
      to: now.year + 3,
      onMonth: (month) => set(picked?.year ?? _year(month), month),
      onYear: (year) => set(year, picked?.month ?? now.month),
    );
  }

  // der nächste Monat dieses Namens, eine Plakette ist selten schon abgelaufen
  int _year(int month) {
    final now = DateTime.parse(today);
    return month < now.month ? now.year + 1 : now.year;
  }
}

// Monat und Jahr einzeln, was noch fehlt, entscheidet der Aufrufer
class MonthChips extends StatelessWidget {
  const MonthChips({
    super.key,
    required this.month,
    required this.year,
    required this.from,
    required this.to,
    required this.onMonth,
    required this.onYear,
  });

  final int? month;
  // steht auch da, wenn es außerhalb von from und to liegt
  final int? year;
  final int from;
  final int to;
  final ValueChanged<int> onMonth;
  final ValueChanged<int> onYear;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (i, name) in monthNames.indexed)
            PickChip(name, selected: month == i + 1, onSelected: (_) => onMonth(i + 1)),
        ],
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final y in {?year, for (var y = from; y <= to; y++) y}.toList()..sort())
            PickChip('$y', selected: year == y, onSelected: (_) => onYear(y)),
        ],
      ),
    ],
  );
}

// unclear: im Feld steht etwas, das kein Kilometerstand ist
typedef ServiceDue = ({String? day, int? km, bool unclear});

const ServiceDue _noService = (day: null, km: null, unclear: false);

// Tag, Kilometerstand oder beides, der frühere zählt
class NextService extends StatefulWidget {
  const NextService({
    super.key,
    required this.from,
    this.km,
    required this.start,
    this.later = true,
    required this.onChanged,
  });

  final String from;
  // letzter bekannter Stand
  final int? km;
  final ServiceDue start;
  // ohne Tag und Kilometer gilt „später“ als gewählt
  final bool later;
  final ValueChanged<ServiceDue> onChanged;

  @override
  State<NextService> createState() => _NextServiceState();
}

class _NextServiceState extends State<NextService> {
  late String? _day = widget.start.day;
  late final _km = TextEditingController(
    text: switch (widget.start.km) {
      null => '',
      final km => thousands(km),
    },
  );

  @override
  void initState() {
    super.initState();
    var typed = _km.text;
    _km.addListener(() {
      // auch der Cursor meldet sich hier
      if (_km.text == typed) return;
      typed = _km.text;
      _tell();
    });
  }

  @override
  void dispose() {
    _km.dispose();
    super.dispose();
  }

  void _tell() {
    final km = parseKm(_km.text);
    widget.onChanged((day: _day, km: km, unclear: km == null && _km.text.isNotEmpty));
  }

  void _setDay(String? day) {
    setState(() => _day = day);
    _tell();
  }

  Future<void> _otherDay() async {
    final picked = await pickMoneyDay(context, _day ?? widget.from, 'Nächster Service');
    if (picked != null && mounted) _setDay(picked);
  }

  @override
  Widget build(BuildContext context) {
    final from = DateTime.parse(widget.from);
    final inYear = calendarDay(DateTime(from.year + 1, from.month, from.day));
    final far = widget.km == null ? null : widget.km! + _serviceKm;
    final day = _day;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            PickChip('In einem Jahr', selected: day == inYear, onSelected: (on) => _setDay(on ? inYear : null)),
            if (far != null)
              PickChip(
                'In ${kmText(_serviceKm)}',
                selected: parseKm(_km.text) == far,
                onSelected: (on) => setState(() => _km.text = on ? thousands(far) : ''),
              ),
            PickChip(
              day == null || day == inYear ? 'Anderer Tag' : fullDay(day),
              selected: day != null && day != inYear,
              onSelected: (_) => _otherDay(),
            ),
            PickChip(
              'Steht im Serviceheft, später',
              selected: widget.later && day == null && _km.text.isEmpty,
              onSelected: (_) {
                _km.clear();
                _setDay(null);
              },
            ),
          ],
        ),
        const Heading('Oder bei Kilometerstand', padding: EdgeInsets.only(top: 12, bottom: 8)),
        KmField(label: 'Nächster Service bei', text: _km),
      ],
    );
  }
}
