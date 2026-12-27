import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/savings.dart';
import '../../src/rust/api/money.dart';
import '../../theme.dart';
import '../purchases/receipt_screen.dart';
import '../savings/savings.dart' show price;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import 'amounts.dart';
import 'item_editor.dart';
import 'money.dart';
import 'sheets.dart';

class MoneyScreen extends StatefulWidget {
  const MoneyScreen({super.key, required this.db, this.now = DateTime.now});

  final AppDb db;
  final DateTime Function() now;

  @override
  State<MoneyScreen> createState() => _MoneyScreenState();
}

class _MoneyScreenState extends State<MoneyScreen> {
  MoneyPage? _page;
  bool _failed = false;
  int _loads = 0;
  // bis das Sheet offen ist, käme ein zweiter Tipp durch
  bool _opening = false;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.moneyChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final page = await db.moneyPage(widget.now());
      if (!mounted || mine != _loads) return;
      setState(() {
        _page = page;
        _failed = false;
      });
    } catch (e) {
      logCause('Geld nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _open(Future<Done?> Function() show) async {
    if (_opening) return;
    _opening = true;
    final done = await show();
    _opening = false;
    if (done != null && mounted) showDone(context, done);
  }

  void _edit([MoneyItem? item]) =>
      _open(() => openMoneyItem(context, db, item: item, stand: _page?.stand, now: widget.now()));

  Future<void> _deleteExpense(Spent e) async {
    final Undo back;
    try {
      back = await db.transaction(() async {
        final back = await db.letPaymentGo(e.id);
        await db.deleteExpense(e.id);
        return back;
      });
    } catch (e) {
      logCause('Ausgabe nicht gelöscht', e);
      if (mounted) snack(context, notSaved);
      return;
    }
    if (!mounted) return;
    showDone(context, (
      text: 'Gelöscht: ${euros(e.cents)}',
      undo: () => db.transaction(() async {
        await db.deleteExpense(e.id, deleted: false);
        await back();
      }),
    ));
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(moneyOn: Value(on)));
    } catch (e) {
      logCause('Geld nicht eingeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    return SectionPage(
      title: moneyHeading,
      photo: 'geld',
      line: switch (page) {
        null => null,
        _ when !page.prefs.moneyOn => 'Aus',
        MoneyPage(stand: null) => 'Noch kein Stand',
        // der Stand selbst steht gleich darunter
        MoneyPage(items: []) => 'Noch keine Posten',
        MoneyPage(:final items) => '${items.length} Posten',
      },
      children: [
        if (page == null && _failed) LoadFailed(onRetry: _load),
        if (page != null && !page.prefs.moneyOn)
          AreaRow(name: moneyHeading, off: moneyOff, on: false, onChanged: _switch),
        if (page != null && page.prefs.moneyOn) ...[
          _Left(page: page),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 18),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () => _open(() => showBalanceSheet(context, db, page: page, now: widget.now())),
                  icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                  label: const Text('Kontostand eintragen'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _open(() => showExpenseSheet(context, db, stand: page.stand, now: widget.now())),
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Ausgabe', semanticsLabel: 'Ausgabe eintragen'),
                ),
              ],
            ),
          ),
          ..._coming(page),
          if (page.spent.isNotEmpty) _spent(page),
          if (page.contracts.isNotEmpty) _contracts(page),
          _items(page),
          _start(page.prefs.moneyStartDay),
        ],
      ],
    );
  }

  List<Widget> _coming(MoneyPage page) {
    final items = {for (final m in page.items) m.id: m};
    final due = [for (final due in page.outlook?.coming ?? const <MoneyDue>[]) (due.day, items[due.item]!)];
    bool past(String day) => day.compareTo(page.day) < 0;
    if (due.isEmpty) return const [];
    return [
      _Lines(
        key: const ValueKey('kommt'),
        heading: 'Kommt noch',
        rows: [
          for (final (day, item) in due)
            _Line(
              title: item.title,
              meta: switch (dueWord(day, page.day)) {
                _ when past(day) => '${nearDay(day, page.day)}, noch nicht im Stand',
                'heute' => 'Heute',
                'morgen' => 'Morgen',
                _ => nearDay(day, page.day),
              },
              amount: _signed(item),
              spoken: past(day)
                  ? '${item.title}, ${spokenEuros(item.cents)}, vom ${nearDay(day, page.day)}, noch nicht im Stand'
                  : item.flow == MoneyFlow.income
                  ? '${item.title}, ${spokenEuros(item.cents)}, kommt ${dueWord(day, page.day)}'
                  : '${item.title}, ${spokenEuros(item.cents)}, geht ${dueWord(day, page.day)} ab',
            ),
        ],
      ),
    ];
  }

  Widget _spent(MoneyPage page) => _Lines(
    key: const ValueKey('ausgaben'),
    heading: page.stand == null ? 'Ausgaben' : 'Ausgaben seit dem Stand',
    rows: [
      for (final s in page.spent)
        _Line(
          key: ValueKey(s.id),
          title: spentName(s),
          meta: [s.day == page.day ? 'Heute' : nearDay(s.day, page.day), if (s.receipt) 'Kassenbon'].join(' · '),
          amount: euros(s.cents),
          spoken: [
            spentName(s),
            spokenEuros(s.cents),
            s.day == page.day ? 'heute' : nearDay(s.day, page.day),
            if (s.receipt) 'Kassenbon',
          ].join(', '),
          // gelöscht wird ein Bon nur dort, wo auch seine Käufe stehen
          onTap: s.receipt ? () => openReceipt(context, db, s.id) : null,
          trailing: s.receipt
              ? null
              : IconButton(
                  onPressed: () => _deleteExpense(s),
                  tooltip: '${spentName(s)}, ${spokenEuros(s.cents)}, löschen',
                  icon: Icon(Icons.close_rounded, size: iconSize(context), color: Palette.of(context).inkSoft),
                ),
        ),
    ],
  );

  Widget _contracts(MoneyPage page) => _Lines(
    key: const ValueKey('vertraege'),
    heading: 'Verträge',
    rows: [
      for (final (item, cancel) in page.contracts)
        _Line(
          key: ValueKey(item.id),
          title: item.title,
          meta: contractText(cancel, page.day),
          spoken: '${item.title}, ${contractText(cancel, page.day)}',
          onTap: () => _edit(item),
        ),
    ],
  );

  Widget _items(MoneyPage page) => _Lines(
    key: const ValueKey('posten'),
    heading: 'Alle Posten',
    rows: [
      if (page.items.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
          child: Text(
            'Noch keine festen Posten. Miete und Strom machen am meisten aus.',
            style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
          ),
        ),
      for (final m in page.items)
        _Line(
          key: ValueKey(m.id),
          title: m.title,
          meta: rhythms[m.everyMonths]!,
          amount: _signed(m),
          spoken:
              '${m.title}, ${spokenEuros(m.cents)}, ${m.flow == MoneyFlow.income ? 'kommt rein' : 'geht ab'}, '
              '${lowerFirst(rhythms[m.everyMonths]!)}',
          onTap: () => _edit(m),
        ),
    ],
    foot: MarkedChip(Icons.add_rounded, 'Posten', spoken: 'Neuer Posten', onPressed: _edit),
  );

  Widget _start(int day) {
    final p = Palette.of(context);
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Panel(
          padding: const EdgeInsets.fromLTRB(20, 14, 16, 14),
          onTap: () => _open(() => showStartSheet(context, db, day)),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Mein Monat', style: cardTitle(context)),
                    Text(
                      'Beginnt ${startText(day)}',
                      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.inkSoft),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: p.inkSoft),
            ],
          ),
        ),
      ),
    );
  }
}

String _signed(MoneyItem m) => '${m.flow == MoneyFlow.income ? '+' : ''}${euros(m.cents)}';

class _Left extends StatelessWidget {
  const _Left({required this.page});

  final MoneyPage page;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final MoneyPage(:day, :stand, :outlook) = page;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final from = stand == null ? null : 'Stand vom ${nearDay(stand.day, day)}: ${euros(stand.cents)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stand == null)
            Text('Trag deinen Kontostand ein, dann rechnet Kriegich aus, was übrig bleibt.', style: type.bodyLarge)
          else if (outlook == null) ...[
            Text('Das ließ sich gerade nicht ausrechnen.', style: type.bodyLarge),
            const SizedBox(height: 4),
            Text(from!, style: soft),
          ] else if (outlook.euros case final whole?) ...[
            Text(leftText(outlook.to, whole, day), style: type.headlineSmall),
            const SizedBox(height: 4),
            Text(from!, style: soft),
            if (page.prefs.savingsOn)
              if (page.saved.fold(0, (sum, s) => sum + s.cents) case final cents when cents > 0)
                Text('${price(cents)} hast du seitdem zurückgelegt.', style: soft),
          ] else
            Text(
              'Dein letzter Stand ist vom ${nearDay(stand.day, day)}. Mit einem neuen stimmt die Rechnung wieder.',
              style: type.bodyLarge,
            ),
        ],
      ),
    );
  }
}

class _Lines extends StatelessWidget {
  const _Lines({super.key, required this.heading, required this.rows, this.foot});

  final String heading;
  final List<Widget> rows;
  final Widget? foot;

  @override
  Widget build(BuildContext context) => Panel(
    padding: const EdgeInsets.only(top: 14, bottom: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Semantics(container: true, header: true, child: Text(heading, style: cardTitle(context))),
        ),
        const SizedBox(height: 4),
        ...rows,
        if (foot case final foot?)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
            child: Align(alignment: Alignment.centerLeft, child: foot),
          ),
      ],
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line({
    super.key,
    required this.title,
    required this.meta,
    this.amount,
    required this.spoken,
    this.onTap,
    this.trailing,
  });

  final String title;
  final String meta;
  final String? amount;
  // ein Knoten je Zeile, der Knopf daneben ist ein eigener
  final String spoken;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final sum = switch (amount) {
      null => null,
      final amount => Text(
        amount,
        softWrap: false,
        style: type.titleMedium!.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
    };
    // bei großer Schrift bliebe neben dem Betrag kein Platz für den Namen
    final beside = roomForSymbol(context);
    final words = Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: type.titleMedium),
              Text(meta, style: type.bodySmall!.copyWith(color: Palette.of(context).inkSoft)),
              if (!beside && sum != null) FittedBox(fit: BoxFit.scaleDown, child: sum),
            ],
          ),
        ),
        if (beside && sum != null) Padding(padding: const EdgeInsets.only(left: 12), child: sum),
      ],
    );
    return InkWell(
      onTap: onTap,
      excludeFromSemantics: true,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              container: true,
              button: onTap != null,
              label: spoken,
              onTap: onTap,
              excludeSemantics: true,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 56),
                child: Padding(padding: EdgeInsets.fromLTRB(20, 7, trailing == null ? 20 : 0, 7), child: words),
              ),
            ),
          ),
          if (trailing case final trailing?) Padding(padding: const EdgeInsets.only(right: 6), child: trailing),
        ],
      ),
    );
  }
}
