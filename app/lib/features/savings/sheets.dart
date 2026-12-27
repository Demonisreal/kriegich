import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/same_payment.dart';
import '../../data/savings.dart';
import '../../data/savings_tables.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/same_question.dart' show sameText;
import '../money/sheets.dart';
import '../shell/pick_time.dart';
import '../shell/suggestions.dart';
import '../today/today.dart' show daysBefore;
import 'savings.dart';

Future<Done?> showSavingSheet(BuildContext context, Widget sheet) => showModalBottomSheet<Done>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);

// nach Kauf, Geschenk oder Löschen: liegt noch etwas im Topf, folgt die Frage, wohin damit
Future<Done> askRest(BuildContext context, AppDb db, SaveGoalRow goal, Done done, DateTime now) async {
  final SavingsPage page;
  try {
    page = await db.savingsPage(now);
  } catch (e) {
    // gespeichert ist schon, der Rest steht dann unter „Schon erfüllt“
    logCause('Rest im Topf nicht geladen', e);
    return done;
  }
  final left = page.left.where((l) => l.goalId == goal.id).firstOrNull;
  if (left == null || !context.mounted) return done;
  final moved = await showSavingSheet(context, RestSheet(db: db, page: page, left: left, now: now));
  if (moved == null) return done;
  return (
    text: '${done.text} ${moved.text}',
    undo: () => db.transaction(() async {
      await moved.undo();
      await done.undo();
    }),
  );
}

DateTime _at(String day, DateTime now) => day == calendarDay(now) ? now : DateTime.parse('${day}T12:00:00');

String? _sumHint(TextEditingController text, {bool zero = false}) => switch (parseCents(text.text)) {
  null => text.text.trim().isEmpty ? amountMissing : amountUnclear,
  0 when !zero => amountMissing,
  _ => null,
};

class _Title extends StatelessWidget {
  const _Title(this.text, {this.below});

  final String text;
  final String? below;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(header: true, child: Text(text, style: type.headlineSmall)),
        if (below case final below?) ...[
          const SizedBox(height: 4),
          Text(below, style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft)),
        ],
      ],
    );
  }
}

class PickWrap extends StatelessWidget {
  const PickWrap({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 8, runSpacing: 8, children: children);
}

// ein Tipp schreibt den Betrag in das Feld darunter
class SumField extends StatelessWidget {
  const SumField({
    super.key,
    required this.label,
    required this.text,
    required this.sums,
    this.words = const {},
    this.onDone,
  });

  final String label;
  final TextEditingController text;
  final List<int> sums;
  // „Alles“ statt der Zahl
  final Map<int, String> words;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ListenableBuilder(
        listenable: text,
        builder: (context, _) => PickWrap(
          children: [
            for (final cents in sums)
              PickChip(
                words[cents] ?? price(cents),
                spoken: words[cents] ?? spokenEuros(cents),
                selected: parseCents(text.text) == cents,
                onSelected: (on) {
                  FocusScope.of(context).unfocus();
                  text.text = on ? amountOf(cents).replaceFirst(',00', '') : '';
                },
              ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      AmountField(label: label, text: text, onDone: onDone),
    ],
  );
}

class DayPick extends StatelessWidget {
  const DayPick({super.key, required this.day, required this.today, required this.onPick});

  final String day;
  final String today;
  final ValueChanged<String> onPick;

  Future<void> _other(BuildContext context) async {
    final last = DateTime.parse(today);
    final picked = await pickDate(
      context,
      from: DateTime.parse(day),
      first: DateTime(last.year - 1, last.month, last.day),
      last: last,
      help: 'Wann',
    );
    if (picked != null) onPick(calendarDay(picked));
  }

  @override
  Widget build(BuildContext context) {
    final yesterday = daysBefore(today, 1);
    final other = day != today && day != yesterday;
    return PickWrap(
      children: [
        PickChip('Heute', selected: day == today, onSelected: (_) => onPick(today)),
        PickChip('Gestern', selected: day == yesterday, onSelected: (_) => onPick(yesterday)),
        PickChip(
          other ? nearDay(day, today) : 'Anderer Tag',
          spoken: other ? '${nearDay(day, today)}, ändern' : null,
          selected: other,
          onSelected: (_) => _other(context),
        ),
      ],
    );
  }
}

class InStand extends StatelessWidget {
  const InStand({super.key, required this.stand, required this.today, required this.done, required this.onPick});

  final Balance stand;
  final String today;
  final bool done;
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Heading('Steckt das schon im Kontostand?'),
      Text(
        'Stand vom ${nearDay(stand.day, today)}: ${euros(stand.cents)}',
        style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
      ),
      const SizedBox(height: 8),
      PickWrap(
        children: [
          for (final (word, yes) in const [('Ja', true), ('Nein', false)])
            PickChip(word, selected: done == yes, onSelected: (_) => onPick(yes)),
        ],
      ),
    ],
  );
}

class PutSheet extends StatefulWidget {
  const PutSheet({super.key, required this.db, required this.page, required this.wish, required this.now});

  final AppDb db;
  final SavingsPage page;
  final Wished wish;
  final DateTime now;

  @override
  State<PutSheet> createState() => _PutSheetState();
}

enum _From { account, cash, standing }

class _PutSheetState extends State<PutSheet> with Saving {
  final _sum = TextEditingController();
  late final _today = calendarDay(widget.now);
  late var _day = _today;
  var _from = _From.account;
  bool _booked = false;
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _sum.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _sum.dispose();
    super.dispose();
  }

  Balance? get _stand => _from == _From.account ? standToAsk(widget.page.stands, _day) : null;

  void _save() {
    if (_sumHint(_sum) != null) return setState(() => _tried = true);
    final goal = widget.wish.goal;
    final cents = parseCents(_sum.text)!;
    final stand = _stand;
    save('Zurückgelegtes', () async {
      final undo = await widget.db.addStep(
        goal.id,
        _at(_day, widget.now),
        cents,
        _from == _From.account ? PotWay.account : PotWay.other,
        answer: stand == null ? null : (stand: stand.id, done: _booked),
      );
      return (text: readyText(goal.title, widget.wish.pot + cents), undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return FormSheet(
      changed: _sum.text.isNotEmpty,
      busy: busy,
      failed: failed,
      foot: SheetFoot(missing: _tried ? _sumHint(_sum) : null, word: 'Zurücklegen', onPressed: busy ? null : _save),
      children: [
        _Title('Zurücklegen', below: 'Für ${widget.wish.goal.title}'),
        const SizedBox(height: 16),
        SumField(label: 'Betrag', text: _sum, sums: smallSteps),
        const Heading('Wann'),
        DayPick(day: _day, today: _today, onPick: (day) => setState(() => _day = day)),
        const Heading('Woher kommt es?'),
        PickWrap(
          children: [
            for (final (word, from) in const [
              ('Vom Konto', _From.account),
              ('Hatte ich bar', _From.cash),
              ('Steht schon in „Geld“', _From.standing),
            ])
              PickChip(word, selected: _from == from, onSelected: (_) => setState(() => _from = from)),
          ],
        ),
        const SizedBox(height: 8),
        Text(switch (_from) {
          _From.account => 'Überweisen oder abheben musst du selbst.',
          _From.cash => 'An deinem Kontostand ändert sich nichts.',
          _From.standing => 'Zum Beispiel ein Dauerauftrag, den du dort als Posten hast.',
        }, style: soft),
        if (_stand case final stand?)
          InStand(stand: stand, today: _today, done: _booked, onPick: (done) => setState(() => _booked = done)),
      ],
    );
  }
}

class TakeSheet extends StatefulWidget {
  const TakeSheet({super.key, required this.db, required this.page, required this.wish, required this.now});

  final AppDb db;
  final SavingsPage page;
  final Wished wish;
  final DateTime now;

  @override
  State<TakeSheet> createState() => _TakeSheetState();
}

class _TakeSheetState extends State<TakeSheet> with Saving {
  final _sum = TextEditingController();
  late final _today = calendarDay(widget.now);
  late final _asked = standToAsk(widget.page.stands, _today);
  bool _back = true;
  bool _booked = true;
  bool _tried = false;

  int get _pot => widget.wish.pot;

  @override
  void initState() {
    super.initState();
    _sum.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _sum.dispose();
    super.dispose();
  }

  String? get _missing =>
      _sumHint(_sum) ?? (parseCents(_sum.text)! > _pot ? 'So viel ist nicht im Topf, es sind ${price(_pot)}.' : null);

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final stand = _back ? _asked : null;
    save('Rausgenommenes', () async {
      final undo = await widget.db.addStep(
        widget.wish.goal.id,
        widget.now,
        -parseCents(_sum.text)!,
        _back ? PotWay.account : PotWay.other,
        answer: stand == null ? null : (stand: stand.id, done: _booked),
      );
      return (text: 'Gut, dass es da war.', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _sum.text.isNotEmpty,
    busy: busy,
    failed: failed,
    foot: SheetFoot(missing: _tried ? _missing : null, word: 'Rausnehmen', onPressed: busy ? null : _save),
    children: [
      _Title('Rausnehmen', below: readyText(widget.wish.goal.title, _pot)),
      const SizedBox(height: 16),
      SumField(
        label: 'Betrag',
        text: _sum,
        sums: [_pot, if (_pot > 1) _pot ~/ 2],
        words: {_pot ~/ 2: 'Die Hälfte', _pot: 'Alles'},
      ),
      const Heading('Wohin geht es?'),
      PickWrap(
        children: [
          for (final (word, back) in const [('Zurück aufs Konto', true), ('Bar ausgegeben', false)])
            PickChip(word, selected: _back == back, onSelected: (_) => setState(() => _back = back)),
        ],
      ),
      if (_asked case final stand? when _back)
        InStand(stand: stand, today: _today, done: _booked, onPick: (done) => setState(() => _booked = done)),
    ],
  );
}

class RestSheet extends StatefulWidget {
  const RestSheet({super.key, required this.db, required this.page, required this.left, required this.now, this.to});

  final AppDb db;
  final SavingsPage page;
  final Leftover left;
  final DateTime now;
  // vorgewählt
  final RestWay? to;

  @override
  State<RestSheet> createState() => _RestSheetState();
}

enum RestWay { goal, account, cash }

class _RestSheetState extends State<RestSheet> with Saving {
  late final _today = calendarDay(widget.now);
  late final _asked = standToAsk(widget.page.stands, _today);
  late RestWay? _way = widget.to;
  late String? _goal = widget.page.open.length == 1 ? widget.page.open.single.goal.id : null;
  bool _booked = true;
  bool _tried = false;

  String? get _missing => switch (_way) {
    null => 'Such noch aus, wohin es geht.',
    RestWay.goal when _goal == null => 'Such noch den Wunsch aus.',
    _ => null,
  };

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final cents = widget.left.cents;
    final stand = _way == RestWay.account ? _asked : null;
    save('Rest im Topf', () async {
      final undo = await widget.db.addStep(
        widget.left.goalId,
        widget.now,
        -cents,
        switch (_way!) {
          RestWay.goal => PotWay.transfer,
          RestWay.account => PotWay.account,
          RestWay.cash => PotWay.other,
        },
        to: _way == RestWay.goal ? _goal : null,
        answer: stand == null ? null : (stand: stand.id, done: _booked),
      );
      return (
        text: switch (_way!) {
          RestWay.goal =>
            '${price(cents)} umgelegt zu ${widget.page.open.firstWhere((w) => w.goal.id == _goal).goal.title}.',
          RestWay.account => '${price(cents)} zurück aufs Konto.',
          RestWay.cash => '${price(cents)} behältst du bar.',
        },
        undo: undo,
      );
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    busy: busy,
    failed: failed,
    foot: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SheetFoot(missing: _tried ? _missing : null, word: 'Fertig', onPressed: busy ? null : _save),
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: busy ? null : () => Navigator.pop(context),
          icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
          label: const Text('Später'),
        ),
      ],
    ),
    children: [
      _Title(
        'Wohin damit?',
        below: 'In deinem Topf ${widget.left.cents == 100 ? 'liegt' : 'liegen'} noch ${price(widget.left.cents)}.',
      ),
      const SizedBox(height: 16),
      PickWrap(
        children: [
          for (final (word, way) in [
            if (widget.page.open.isNotEmpty) ('Zu einem anderen Wunsch', RestWay.goal),
            ('Zurück aufs Konto', RestWay.account),
            ('Bar behalten', RestWay.cash),
          ])
            PickChip(word, selected: _way == way, onSelected: (_) => setState(() => _way = way)),
        ],
      ),
      if (_way == RestWay.goal) ...[
        const Heading('Zu welchem?'),
        PickWrap(
          children: [
            for (final w in widget.page.open)
              PickChip(
                w.goal.title,
                selected: _goal == w.goal.id,
                onSelected: (_) => setState(() => _goal = w.goal.id),
              ),
          ],
        ),
      ],
      if (_way == RestWay.account) ...[
        const SizedBox(height: 8),
        Text(
          'Überweisen oder einzahlen musst du selbst.',
          style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
        ),
        if (_asked case final stand?)
          InStand(stand: stand, today: _today, done: _booked, onPick: (done) => setState(() => _booked = done)),
      ],
    ],
  );
}

class BoughtSheet extends StatefulWidget {
  const BoughtSheet({super.key, required this.db, required this.page, required this.wish, required this.now});

  final AppDb db;
  final SavingsPage page;
  final Wished wish;
  final DateTime now;

  @override
  State<BoughtSheet> createState() => _BoughtSheetState();
}

class _BoughtSheetState extends State<BoughtSheet> with Saving {
  late final _sum = TextEditingController(text: amountOf(widget.wish.goal.cents));
  late final _start = _sum.text;
  late final _today = calendarDay(widget.now);
  late var _day = _today;
  bool _fromPot = true;
  bool _booked = false;
  SameSpend? _found;
  // null: noch nicht beantwortet
  bool? _same;
  int _looks = 0;
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _start;
    _sum.addListener(() {
      setState(() {});
      _look();
    });
    _look();
  }

  @override
  void dispose() {
    _sum.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    final mine = ++_looks;
    final cents = parseCents(_sum.text) ?? 0;
    SameSpend? found;
    try {
      found = cents > 0 ? await widget.db.sameInMoney(cents, _day) : null;
    } catch (e) {
      logCause('Gleiche Zahlung nicht gesucht', e);
    }
    if (!mounted || mine != _looks || found == _found) return;
    setState(() {
      _found = found;
      _same = null;
    });
  }

  // ein fester Posten geht ohnehin ganz vom Konto ab
  int get _share {
    if (_same == true && _found?.spend == null) return 0;
    return min(potOn(widget.page, widget.wish.goal.id, _day), parseCents(_sum.text) ?? 0);
  }

  // zahlt der Topf alles, ändert sich am Konto nichts
  Balance? get _stand {
    if (_same == true || (_fromPot && _share == (parseCents(_sum.text) ?? 0))) return null;
    return standToAsk(widget.page.stands, _day);
  }

  String? get _missing => _sumHint(_sum) ?? (_found != null && _same == null ? 'Ist das dieselbe Zahlung?' : null);

  Future<void> _save() async {
    // die Suche zum letzten Betrag kann noch laufen
    if (_sumHint(_sum) == null) await _look();
    if (!mounted) return;
    if (_missing != null) return setState(() => _tried = true);
    final goal = widget.wish.goal;
    final stand = _stand;
    await save('Kauf', () async {
      final undo = await widget.db.buyGoal(
        goal,
        _at(_day, widget.now),
        parseCents(_sum.text)!,
        fromPot: _fromPot ? _share : 0,
        same: _same == true ? _found : null,
        answer: stand == null ? null : (stand: stand.id, done: _booked),
      );
      return (text: 'Gekauft: ${goal.title}.', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cents = parseCents(_sum.text) ?? 0;
    final share = _share;
    return FormSheet(
      changed: _sum.text != _start || _day != _today,
      busy: busy,
      failed: failed,
      foot: SheetFoot(missing: _tried ? _missing : null, word: 'Gekauft', onPressed: busy ? null : _save),
      children: [
        _Title('Habe ich gekauft', below: widget.wish.goal.title),
        const Heading('Was hat es gekostet?'),
        AmountField(label: 'Preis', text: _sum),
        const Heading('Wann'),
        DayPick(
          day: _day,
          today: _today,
          onPick: (day) {
            setState(() => _day = day);
            _look();
          },
        ),
        if (_found != null) ...[
          const SizedBox(height: 16),
          Text(sameText(_found!, _today, part: cents), style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 8),
          PickWrap(
            children: [
              for (final (word, same) in const [('Ja, dieselbe', true), ('Nein', false)])
                PickChip(word, selected: _same == same, onSelected: (_) => setState(() => _same = same)),
            ],
          ),
        ],
        if (share > 0) ...[
          const Heading('Wie zahlst du?'),
          PickWrap(
            children: [
              PickChip(
                share == cents
                    ? '${price(share)} aus dem Topf'
                    : '${price(share)} aus dem Topf, ${price(cents - share)} vom Konto',
                selected: _fromPot,
                onSelected: (_) => setState(() => _fromPot = true),
              ),
              PickChip('Alles vom Konto', selected: !_fromPot, onSelected: (_) => setState(() => _fromPot = false)),
            ],
          ),
        ],
        if (_stand case final stand?)
          InStand(stand: stand, today: _today, done: _booked, onPick: (done) => setState(() => _booked = done)),
      ],
    );
  }
}

// eine Zahl mit Vorschlägen: Preis, Rest auf dem Konto, Ausgaben im Monat
class SumSheet extends StatefulWidget {
  const SumSheet({
    super.key,
    required this.title,
    required this.below,
    required this.sums,
    this.cents,
    this.zero = false,
    this.other,
    required this.write,
  });

  final String title;
  final String below;
  final List<int> sums;
  final int? cents;
  final bool zero;
  // statt einer eigenen Zahl
  final ({String word, Future<Done> Function() write})? other;
  final Future<Done> Function(int cents) write;

  @override
  State<SumSheet> createState() => _SumSheetState();
}

class _SumSheetState extends State<SumSheet> with Saving {
  late final _sum = TextEditingController(
    text: widget.cents == null ? '' : amountOf(widget.cents!).replaceFirst(',00', ''),
  );
  late final _start = _sum.text;
  bool _tried = false;

  @override
  void initState() {
    super.initState();
    _start;
    _sum.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _sum.dispose();
    super.dispose();
  }

  void _save() {
    if (_sumHint(_sum, zero: widget.zero) != null) return setState(() => _tried = true);
    save(widget.title, () => widget.write(parseCents(_sum.text)!));
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _sum.text != _start,
    busy: busy,
    failed: failed,
    foot: SheetFoot(
      missing: _tried ? _sumHint(_sum, zero: widget.zero) : null,
      word: 'Speichern',
      onPressed: busy ? null : _save,
    ),
    children: [
      _Title(widget.title, below: widget.below),
      const SizedBox(height: 16),
      SumField(label: 'Betrag', text: _sum, sums: widget.sums),
      if (widget.other case final other?)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: busy ? null : () => save(widget.title, other.write),
              icon: Icon(Icons.undo_rounded, size: iconSize(context)),
              label: Text(other.word),
            ),
          ),
        ),
    ],
  );
}

Future<Done?> showMonthSheet(BuildContext context, AppDb db, SavingsPage page) {
  final was = page.money.prefs.savingsMonthCents;
  Future<Done> put(int? cents, String text) async {
    await db.savePrefs(SettingsCompanion(savingsMonthCents: Value(cents)));
    return (text: text, undo: () => db.savePrefs(SettingsCompanion(savingsMonthCents: Value(was))));
  }

  return showSavingSheet(
    context,
    SumSheet(
      title: 'Was geht im Monat weg?',
      below: 'Ungefähr reicht. Miete und Verträge aus „Geld“ zählen schon.',
      sums: monthIdeas,
      cents: was,
      other: was == null || page.measured == null
          ? null
          : (word: 'Aus meinen Kontoständen', write: () => put(null, 'Kriegich nimmt deine Kontostände.')),
      write: (cents) => put(cents, 'Gemerkt: etwa ${price(cents)} im Monat.'),
    ),
  );
}

Future<Done?> showKeepSheet(BuildContext context, AppDb db, SavingsPage page) {
  final was = page.money.prefs.savingsKeepCents;
  Future<void> put(int cents) => db.savePrefs(SettingsCompanion(savingsKeepCents: Value(cents)));
  return showSavingSheet(
    context,
    SumSheet(
      title: 'Was soll immer stehen bleiben?',
      below: 'So viel bleibt mindestens auf dem Konto.',
      sums: keepIdeas,
      cents: was,
      zero: true,
      write: (cents) async {
        await put(cents);
        return (text: 'Mindestens ${price(cents)} bleiben stehen.', undo: () => put(was));
      },
    ),
  );
}

Future<Done?> showPriceSheet(BuildContext context, AppDb db, SaveGoalRow goal, DateTime now) => showSavingSheet(
  context,
  SumSheet(
    title: 'Was kostet es jetzt?',
    below: goal.title,
    sums: goalPrices,
    cents: goal.cents,
    write: (cents) async {
      final undo = await db.changeGoal(
        goal.id,
        SaveGoalsCompanion(cents: Value(cents), priceDay: Value(calendarDay(now))),
      );
      final page = await db.savingsPage(now);
      final wish = page.open.where((w) => w.goal.id == goal.id).firstOrNull;
      return (text: ['Jetzt ${price(cents)}.', if (wish != null) ?timeText(page, wish)].join(' '), undo: undo);
    },
  ),
);
