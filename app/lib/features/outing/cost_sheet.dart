import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart' show calendarDay;
import '../../data/outing_pages.dart';
import '../../data/same_payment.dart';
import '../../data/savings.dart' show standToAsk;
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../money/amounts.dart';
import '../money/money.dart';
import '../money/same_question.dart';
import '../money/sheets.dart' show AmountField, Saving, SheetFoot;
import '../savings/sheets.dart' show InStand;
import '../shell/suggestions.dart';
import 'outing.dart' show wholeEuros;

const _amounts = [500, 1000, 1500, 2000];

Future<Done?> showCostSheet(BuildContext context, AppDb db, {required OutingPage page, required DateTime now}) =>
    showModalBottomSheet<Done>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => CostSheet(db: db, page: page, now: now),
    );

class CostSheet extends StatefulWidget {
  const CostSheet({super.key, required this.db, required this.page, required this.now});

  final AppDb db;
  final OutingPage page;
  final DateTime now;

  @override
  State<CostSheet> createState() => _CostSheetState();
}

class _CostSheetState extends State<CostSheet> with Saving {
  late final String _start = switch (widget.page.cost?.cents) {
    null => '',
    final cents => amountOf(cents),
  };
  late final _amount = TextEditingController(text: _start);
  SameSpend? _found;
  int? _same;
  int _looks = 0;
  bool _booked = false;
  var _tried = false;

  bool get _fresh => widget.page.cost == null;
  // solange die Zahlung noch in „Geld“ steht, ist klar, welche dazugehört
  bool get _asks => !(widget.page.cost?.there ?? false);
  String get _day => widget.page.outing.day;
  int? get _cents => parseCents(_amount.text);

  Balance? get _stand => _fresh && _same != 0 ? standToAsk(widget.page.stands, _day) : null;

  String? get _missing => switch (_cents) {
    null when _amount.text.trim().isNotEmpty => amountUnclear,
    null || 0 => amountMissing,
    _ => _found != null && _same == null ? 'Ist das dieselbe Zahlung?' : null,
  };

  @override
  void initState() {
    super.initState();
    _amount.addListener(() {
      setState(() {});
      _look();
    });
    _look();
  }

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    if (!_asks) return;
    final mine = ++_looks;
    final cents = _cents ?? 0;
    SameSpend? found;
    try {
      found = cents > 0 ? await widget.db.sameInMoney(cents, _day) : null;
    } catch (e) {
      logCause('Dieselbe Zahlung nicht gesucht', e);
    }
    if (!mounted || mine != _looks || found == _found) return;
    setState(() {
      _found = found;
      _same = null;
    });
  }

  Future<void> _save() async {
    // die Suche zum letzten Betrag kann noch laufen
    await _look();
    if (!mounted) return;
    if (_missing != null) return setState(() => _tried = true);
    final cents = _cents!;
    final stand = _stand;
    await save('Kosten am Ausflug', () async {
      final undo = await widget.db.payOuting(
        widget.page.outing.id,
        cents,
        now: widget.now,
        same: _same == 0 ? _found : null,
        answer: stand == null ? null : (stand: stand.id, done: _booked),
      );
      return (text: '${_fresh ? 'Eingetragen' : 'Geändert'}: ${euros(cents)}', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final today = calendarDay(widget.now);
    final last = widget.page.stand;
    return FormSheet(
      changed: _amount.text != _start,
      busy: busy,
      failed: failed,
      foot: SheetFoot(
        missing: _tried ? _missing : null,
        word: !_fresh
            ? 'Speichern'
            : widget.page.moneyOn
            ? 'Bei Geld eintragen'
            : 'Eintragen',
        onPressed: busy ? null : _save,
      ),
      children: [
        Semantics(
          header: true,
          child: Text('Was hat der Ausflug gekostet?', style: Theme.of(context).textTheme.headlineSmall),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final cents in _amounts)
              PickChip(
                wholeEuros(cents),
                selected: _cents == cents,
                onSelected: (on) => _amount.text = on ? amountOf(cents) : '',
              ),
          ],
        ),
        const SizedBox(height: 12),
        AmountField(label: 'Betrag', text: _amount, onDone: _save),
        if (_found case final found?)
          Question(
            sameText(found, today, part: _cents),
            answers: sameAnswers,
            picked: _same,
            onPick: (i) => setState(() => _same = i),
          ),
        if (_stand case final stand?)
          InStand(stand: stand, today: today, done: _booked, onPick: (done) => setState(() => _booked = done))
        else if (_fresh && _same != 0 && last != null && !outingPaidAt(_day, widget.now).isAfter(last.at)) ...[
          const SizedBox(height: 12),
          Text('Steckt schon in deinem Kontostand.', style: Theme.of(context).textTheme.bodyLarge),
        ],
      ],
    );
  }
}
