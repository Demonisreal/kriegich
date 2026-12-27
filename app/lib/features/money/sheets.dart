import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/same_payment.dart';
import '../../src/rust/api/money.dart';
import '../../theme.dart';
import '../car/fill_sheet.dart' show openFill;
import '../history/form_sheet.dart';
import '../history/scale_part.dart' show PickGrid, PickPill;
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import 'amounts.dart';
import 'money.dart';
import 'same_question.dart';

Future<Done?> _show(BuildContext context, Widget sheet) => showModalBottomSheet<Done>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);

Future<Done?> showBalanceSheet(BuildContext context, AppDb db, {required MoneyPage page, required DateTime now}) =>
    _show(context, BalanceSheet(db: db, page: page, now: now));

Future<Done?> showExpenseSheet(BuildContext context, AppDb db, {required Balance? stand, required DateTime now}) =>
    _show(context, ExpenseSheet(db: db, stand: stand, now: now));

Future<Done?> showStartSheet(BuildContext context, AppDb db, int day) => _show(context, StartSheet(db: db, day: day));

Future<Done?> showEndSheet(BuildContext context, AppDb db, MoneyItem item, {required String ends}) =>
    _show(context, EndSheet(db: db, item: item, ends: ends));

class AmountField extends StatelessWidget {
  const AmountField({
    super.key,
    required this.label,
    required this.text,
    this.minus = false,
    this.autofocus = false,
    this.onDone,
  });

  final String label;
  final TextEditingController text;
  final bool minus;
  final bool autofocus;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label in Euro',
    child: TextField(
      controller: text,
      autofocus: autofocus,
      keyboardType: TextInputType.numberWithOptions(decimal: true, signed: minus),
      textInputAction: TextInputAction.done,
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(minus ? '[0-9.,−-]' : '[0-9.,]')),
        LengthLimitingTextInputFormatter(14),
      ],
      style: Theme.of(context).textTheme.headlineSmall!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      decoration: const InputDecoration(
        hintText: '0,00',
        suffixText: '€',
        floatingLabelBehavior: FloatingLabelBehavior.always,
      ),
      onSubmitted: onDone == null ? null : (_) => onDone!(),
    ),
  );
}

class DayButton extends StatelessWidget {
  const DayButton({super.key, required this.label, required this.text, required this.onTap});

  final String label;
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerLeft,
    child: OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(Icons.event_rounded, size: iconSize(context)),
      label: Text(text, semanticsLabel: '$label: $text, ändern'),
    ),
  );
}

// Knopf unten im Sheet, darüber steht, was noch fehlt
class SheetFoot extends StatelessWidget {
  const SheetFoot({super.key, this.missing, required this.word, required this.onPressed});

  final String? missing;
  final String word;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (missing case final missing?) ...[
        Semantics(liveRegion: true, child: Text(missing, style: Theme.of(context).textTheme.bodyLarge)),
        const SizedBox(height: 8),
      ],
      FilledButton.icon(
        onPressed: onPressed,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: Text(word),
      ),
    ],
  );
}

Widget _title(BuildContext context, String text) =>
    Semantics(header: true, child: Text(text, style: Theme.of(context).textTheme.headlineSmall));

String? _amountHint(String typed, int? cents, {bool zero = false}) {
  if (cents == null) return typed.trim().isEmpty ? amountMissing : amountUnclear;
  return cents == 0 && !zero ? amountMissing : null;
}

mixin Saving<T extends StatefulWidget> on State<T> {
  var busy = false;
  var failed = false;

  Future<void> save(String what, Future<Done> Function() write) async {
    if (busy) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final done = await write();
      if (mounted) closeRoute(context, done);
    } catch (e) {
      logCause('$what nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        busy = false;
        failed = true;
      });
    }
  }
}

class BalanceSheet extends StatefulWidget {
  const BalanceSheet({super.key, required this.db, required this.page, required this.now});

  final AppDb db;
  final MoneyPage page;
  final DateTime now;

  @override
  State<BalanceSheet> createState() => _BalanceSheetState();
}

class _BalanceSheetState extends State<BalanceSheet> with Saving {
  final _amount = TextEditingController();
  late final String _day = calendarDay(widget.now);
  late final _ask = moneyAsk(
    items: [
      for (final m in widget.page.items)
        if (realDay(m.anchorDay) != null && (m.endDay == null || realDay(m.endDay) != null)) factOf(m),
    ],
    spends: [
      for (final s in [...widget.page.spent, ...widget.page.saved]) spendOf(s),
    ],
    day: _day,
  );
  // was schon auf dem Konto angekommen ist
  late final _there = [
    for (final due in _ask.recent) due.day != _day || _wasEarly(due),
    for (final due in _ask.early) _wasEarly(due),
  ];
  late final _start = [..._there];
  // Karte braucht oft ein paar Tage bis zum Konto
  late final _spent = [
    for (final s in widget.page.spent)
      if (_ask.spends.contains(s.id)) s,
  ];
  late final _saved = [
    for (final s in widget.page.saved)
      if (_ask.spends.contains(s.id)) s,
  ];
  // Zurückgeholtes ist mit „schon da“ vorgewählt, so ist „Übrig“ nie zu hoch
  late final _gone = {
    for (final s in [..._spent, ..._saved]) s.id: s.day != _day || s.cents < 0,
  };
  late final _goneStart = {..._gone};
  var _tried = false;

  List<MoneyDue> get _dues => [..._ask.recent, ..._ask.early];

  bool _wasEarly(MoneyDue due) => switch (widget.page.stand) {
    null => false,
    final last => earlyOf(last).any((e) => e.item == due.item && e.day == due.day),
  };

  @override
  void initState() {
    super.initState();
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  String? get _missing => _amountHint(_amount.text, parseCents(_amount.text, minus: true), zero: true);

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final recent = _ask.recent.length;
    save('Kontostand', () async {
      final id = await widget.db.addBalance(
        widget.now,
        parseCents(_amount.text, minus: true)!,
        open: [
          for (final (i, due) in _ask.recent.indexed)
            if (!_there[i]) due,
        ],
        early: [
          for (final (i, due) in _ask.early.indexed)
            if (_there[recent + i]) due,
        ],
        openSpends: [
          for (final MapEntry(key: id, value: gone) in _gone.entries)
            if (!gone) id,
        ],
        doneSpends: [
          for (final MapEntry(key: id, value: gone) in _gone.entries)
            if (gone) id,
        ],
      );
      return (text: 'Kontostand eingetragen.', undo: () => widget.db.deleteBalance(id));
    });
  }

  @override
  Widget build(BuildContext context) {
    final items = {for (final m in widget.page.items) m.id: m};
    Widget row(String key, String name, int cents, String day, bool on, ValueChanged<bool> change) => SwitchListTile(
      key: ValueKey(key),
      contentPadding: EdgeInsets.zero,
      value: on,
      onChanged: (on) => setState(() => change(on)),
      title: Text(name, style: Theme.of(context).textTheme.titleMedium),
      subtitle: Text(
        '${euros(cents)}, ${dueWord(day, _day)}',
        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
      ),
    );
    Widget part(String heading, MoneyFlow flow, [List<Spent> spent = const []]) {
      final rows = [
        for (final (i, due) in _dues.indexed)
          if (items[due.item]! case final item when item.flow == flow)
            row('${due.item} ${due.day}', item.title, item.cents, due.day, _there[i], (on) => _there[i] = on),
        for (final s in spent) row(s.id, spentName(s), s.cents, s.day, _gone[s.id]!, (on) => _gone[s.id] = on),
        for (final s in _saved)
          if ((s.cents < 0) == (flow == MoneyFlow.income))
            row(
              s.id,
              savedName(s, named: widget.page.prefs.savingsOn),
              s.cents.abs(),
              s.day,
              _gone[s.id]!,
              (on) => _gone[s.id] = on,
            ),
      ];
      if (rows.isEmpty) return const SizedBox.shrink();
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Heading(heading), ...rows]);
    }

    return FormSheet(
      changed:
          _amount.text.isNotEmpty || _there.indexed.any((t) => t.$2 != _start[t.$1]) || !mapEquals(_gone, _goneStart),
      busy: busy,
      failed: failed,
      foot: SheetFoot(missing: _tried ? _missing : null, word: 'Speichern', onPressed: busy ? null : _save),
      children: [
        _title(context, 'Kontostand'),
        const SizedBox(height: 16),
        AmountField(label: 'Kontostand', text: _amount, minus: true, autofocus: true),
        part('Schon abgebucht?', MoneyFlow.cost, _spent),
        part('Schon da?', MoneyFlow.income),
      ],
    );
  }
}

class ExpenseSheet extends StatefulWidget {
  const ExpenseSheet({super.key, required this.db, required this.stand, required this.now});

  final AppDb db;
  final Balance? stand;
  final DateTime now;

  @override
  State<ExpenseSheet> createState() => _ExpenseSheetState();
}

class _ExpenseSheetState extends State<ExpenseSheet> with Saving {
  final _amount = TextEditingController();
  final _what = TextEditingController();
  var _yesterday = false;
  var _tried = false;
  var _carOn = false;
  PaidThere? _there;
  (int, String)? _looked;
  int? _same;
  var _opening = false;

  DateTime get _at {
    final now = widget.now;
    return _yesterday ? DateTime(now.year, now.month, now.day - 1, 12) : now;
  }

  @override
  void initState() {
    super.initState();
    _amount.addListener(() {
      setState(() {});
      _look();
    });
    _what.addListener(() => setState(() {}));
    widget.db.prefs().then((p) {
      if (mounted) setState(() => _carOn = p.carOn);
    }).ignore();
  }

  // steht die Zahlung schon beim Auto oder bei einem Wunsch?
  Future<void> _look() async {
    final asked = (parseCents(_amount.text) ?? 0, calendarDay(_at));
    if (asked == _looked) return;
    _looked = asked;
    if (_there != null) {
      setState(() {
        _there = null;
        _same = null;
      });
    }
    if (asked.$1 == 0) return;
    try {
      final there = await widget.db.paidThere(asked.$1, asked.$2);
      if (mounted && _looked == asked) setState(() => _there = there);
    } catch (e) {
      logCause('Dieselbe Zahlung nicht gesucht', e);
    }
  }

  Future<void> _withLiters() async {
    if (_opening) return;
    _opening = true;
    try {
      final done = await openFill(context, widget.db, now: widget.now, day: calendarDay(_at), typed: _amount.text);
      if (done != null && mounted) Navigator.pop(context, done);
    } finally {
      _opening = false;
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _what.dispose();
    super.dispose();
  }

  String? get _missing => _amountHint(_amount.text, parseCents(_amount.text));

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final cents = parseCents(_amount.text)!;
    save('Ausgabe', () async {
      final db = widget.db;
      final was = _same == 0 ? _there?.spend.id : null;
      if (was == null) {
        final id = await db.addExpense(_at, cents, what: _what.text.trim());
        return (text: 'Eingetragen: ${euros(cents)}', undo: () => db.deleteExpense(id));
      }
      final undo = await db.transaction(() async {
        final id = await db.addExpense(_at, cents, what: _what.text.trim());
        final back = await db.replaceSpend(was, id);
        return () => db.transaction(() async {
          await back();
          await db.deleteExpense(id);
        });
      });
      return (text: 'Eingetragen: ${euros(cents)}', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final stand = widget.stand;
    return FormSheet(
      changed: _amount.text.isNotEmpty || _what.text.isNotEmpty,
      busy: busy,
      failed: failed,
      foot: SheetFoot(missing: _tried ? _missing : null, word: 'Eintragen', onPressed: busy ? null : _save),
      children: [
        _title(context, 'Ausgabe'),
        const SizedBox(height: 16),
        AmountField(label: 'Betrag', text: _amount, autofocus: true, onDone: _save),
        const SizedBox(height: 8),
        Text('Bar Bezahltes musst du nicht eintragen.', style: soft),
        if (_there case final there?)
          Question(
            thereText([there], calendarDay(widget.now)),
            answers: sameAnswers,
            picked: _same,
            onPick: (i) => setState(() => _same = i),
          ),
        const Heading('Wann'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, yesterday) in const [('Heute', false), ('Gestern', true)])
              PickChip(
                word,
                selected: _yesterday == yesterday,
                onSelected: (_) {
                  setState(() => _yesterday = yesterday);
                  _look();
                },
              ),
          ],
        ),
        if (stand != null && !_at.isAfter(stand.at)) ...[
          const SizedBox(height: 8),
          Semantics(
            liveRegion: true,
            child: Text('Steckt schon in deinem Kontostand.', style: Theme.of(context).textTheme.bodyLarge),
          ),
        ],
        const Heading('Wofür, wenn du magst'),
        FillChips(names: spendIdeas, text: _what),
        if (_carOn && _what.text.trim() == 'Tanken')
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _withLiters,
              icon: Icon(Icons.local_gas_station_rounded, size: iconSize(context)),
              label: const Text('Mit Litern eintragen'),
            ),
          ),
        Semantics(
          label: 'Wofür',
          child: TextField(
            controller: _what,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
          ),
        ),
      ],
    );
  }
}

class StartSheet extends StatefulWidget {
  const StartSheet({super.key, required this.db, required this.day});

  final AppDb db;
  final int day;

  @override
  State<StartSheet> createState() => _StartSheetState();
}

class _StartSheetState extends State<StartSheet> with Saving {
  void _pick(int day) {
    final db = widget.db;
    if (day == widget.day) return Navigator.pop(context);
    Future<void> write(int day) => db.savePrefs(SettingsCompanion(moneyStartDay: Value(day)));
    save('Monatsbeginn', () async {
      await write(day);
      return (text: 'Dein Monat beginnt ${startText(day)}', undo: () => write(widget.day));
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    busy: busy,
    failed: failed,
    foot: const SizedBox.shrink(),
    children: [
      _title(context, 'Mein Monat beginnt'),
      const SizedBox(height: 4),
      Text(
        'Am besten an dem Tag, an dem dein Geld kommt.',
        style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
      ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerLeft,
        child: PickPill(word: 'Am letzten Tag', picked: widget.day == 31, onPick: (_) => _pick(31), fill: false),
      ),
      const Heading('Oder am'),
      PickGrid(
        columns: 5,
        pills: [
          for (var day = 1; day <= 28; day++)
            PickPill(word: '$day.', spoken: 'am $day.', picked: widget.day == day, onPick: (_) => _pick(day)),
        ],
      ),
    ],
  );
}

class EndSheet extends StatefulWidget {
  const EndSheet({super.key, required this.db, required this.item, required this.ends});

  final AppDb db;
  final MoneyItem item;
  final String ends;

  @override
  State<EndSheet> createState() => _EndSheetState();
}

class _EndSheetState extends State<EndSheet> with Saving {
  late var _ends = widget.ends;

  Future<void> _pickDay() async {
    final picked = await pickMoneyDay(context, _ends, 'Endet am');
    if (picked != null) setState(() => _ends = picked);
  }

  void _save() => save('Vertragsende', () async {
    final undo = await widget.db.endMoneyItem(widget.item, _ends);
    return (text: 'Gekündigt: ${widget.item.title}', undo: undo);
  });

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _ends != widget.ends,
    busy: busy,
    failed: failed,
    foot: SheetFoot(word: 'Speichern', onPressed: busy ? null : _save),
    children: [
      _title(context, 'Gekündigt'),
      const SizedBox(height: 4),
      Text(
        'Nimm den Tag aus deiner Bestätigung. Danach geht nichts mehr ab.',
        style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
      ),
      const Heading('Endet am'),
      DayButton(label: 'Endet am', text: fullDay(_ends), onTap: _pickDay),
    ],
  );
}

Future<String?> pickMoneyDay(BuildContext context, String day, String help, {String? from}) async {
  // ein beendeter Posten liegt vor dem ersten wählbaren Tag
  final start = DateTime.parse(from != null && day.compareTo(from) < 0 ? from : day);
  final picked = await pickDate(
    context,
    from: start,
    first: from == null ? DateTime(start.year - 10) : DateTime.parse(from),
    last: DateTime(start.year + 10),
    help: help,
  );
  return picked == null ? null : calendarDay(picked);
}
