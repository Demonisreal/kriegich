import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../src/rust/api/money.dart';
import '../../theme.dart';
import '../shell/editor_page.dart' show EditorPage;
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../today/today.dart' show daysBefore;
import 'amounts.dart';
import 'money.dart';
import 'same_question.dart';
import 'sheets.dart';

typedef _Notice = ({int count, NoticeUnit unit});

const _Notice _oneMonth = (count: 1, unit: NoticeUnit.months);
const _notices = <_Notice>[
  (count: 14, unit: NoticeUnit.days),
  (count: 4, unit: NoticeUnit.weeks),
  _oneMonth,
  (count: 6, unit: NoticeUnit.weeks),
  (count: 3, unit: NoticeUnit.months),
];
const _unitNames = {NoticeUnit.days: 'Tage', NoticeUnit.weeks: 'Wochen', NoticeUnit.months: 'Monate'};
const _unitMost = {NoticeUnit.days: 90, NoticeUnit.weeks: 26, NoticeUnit.months: 12};
const _renewals = {0: 'Jeden Monat kündbar', 6: '6 Monate mehr', 12: '12 Monate mehr', 24: '24 Monate mehr'};

String _noticeText(_Notice n) => switch (n) {
  (count: 1, unit: NoticeUnit.days) => '1 Tag',
  (count: 1, unit: NoticeUnit.weeks) => '1 Woche',
  (count: 1, unit: NoticeUnit.months) => '1 Monat',
  (:final count, :final unit) => '$count ${_unitNames[unit]}',
};

// was ein anderer Bereich für einen neuen Posten schon weiß
typedef ItemDraft = ({String title, String? carId});

Future<Done?> openMoneyItem(
  BuildContext context,
  AppDb db, {
  MoneyItem? item,
  Balance? stand,
  ItemDraft? draft,
  required DateTime now,
}) => Navigator.push(
  context,
  MaterialPageRoute<Done>(
    builder: (_) => MoneyEditor(db: db, item: item, stand: stand, draft: draft, now: now),
  ),
);

class MoneyEditor extends StatefulWidget {
  const MoneyEditor({super.key, required this.db, this.item, this.stand, this.draft, required this.now});

  final AppDb db;
  final MoneyItem? item;
  // der letzte Kontostand
  final Balance? stand;
  final ItemDraft? draft;
  final DateTime now;

  @override
  State<MoneyEditor> createState() => _MoneyEditorState();
}

class _MoneyEditorState extends State<MoneyEditor> {
  late final _title = TextEditingController(text: widget.item?.title ?? widget.draft?.title ?? '');
  late final _amount = TextEditingController(
    text: switch (widget.item) {
      null => '',
      final item => amountOf(item.cents),
    },
  );
  late final _day = calendarDay(widget.now);
  // von Hand gewählt, danach ändert kein Vorschlag mehr daran
  late MoneyFlow? _picked = widget.item?.flow;
  late int _every = widget.item?.everyMonths ?? (widget.draft?.carId == null ? 1 : 12);
  // der nächste Tag; beim Bearbeiten bleibt der alte Anker, bis man ihn antippt
  late String? _next = switch (widget.item) {
    final item? when realDay(item.anchorDay) != null =>
      triedRule(() => moneyNext(item: factOf(item), from: _day)) ?? item.anchorDay,
    _ => null,
  };
  late var _atEnd = widget.item?.anchorDay.endsWith('-31') ?? false;
  var _moved = false;
  // nur gefragt, wenn der Posten am Tag des Stands dran ist
  var _booked = false;
  late var _term = widget.item?.termEnd != null;
  late String? _termEnd = realDay(widget.item?.termEnd);
  late final _end = realDay(widget.item?.endDay);
  late var _termsPicked = widget.item?.termEnd != null;
  late _Notice? _notice = switch (widget.item) {
    MoneyItem(noticeCount: final count?, noticeUnit: final unit?) => (count: count, unit: unit),
    _ => null,
  };
  late int? _renew = widget.item?.renewMonths;
  late var _otherNotice = _notice != null && !_notices.contains(_notice);
  late final String _start = _shape();
  late var _ofCar = widget.draft?.carId != null || widget.item?.carId != null;
  int? _tillDecember;
  var _busy = false;
  var _failed = false;
  var _tried = false;

  bool get _isNew => widget.item == null;

  MoneyFlow get _flow => _picked ?? (_title.text.trim() == 'Gehalt' ? MoneyFlow.income : MoneyFlow.cost);

  bool get _contract => _term && _flow == MoneyFlow.cost;

  bool get _carInsurance => _ofCar && isInsurance(_title.text);

  bool get _guess => !_termsPicked && !isInsurance(_title.text);

  // der Stand enthält ihn vielleicht schon, das weiß nur Mika
  bool get _asksBooked => _moved && _next == widget.stand?.day;

  _Notice? get _noticeNow => _guess ? _oneMonth : _notice;

  int? get _renewNow => _guess ? 0 : _renew;

  @override
  void initState() {
    super.initState();
    _start;
    _title.addListener(() => setState(() {}));
    _amount.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _title.dispose();
    _amount.dispose();
    super.dispose();
  }

  String _shape() => [
    _title.text.trim(),
    _amount.text,
    _flow,
    _every,
    _next,
    _atEnd,
    _asksBooked && _booked,
    _ofCar,
    _contract,
    if (_contract) ...[_termEnd, _noticeNow, _renewNow],
  ].join('\n');

  String? get _missing {
    if (_title.text.trim().isEmpty) return 'Gib dem Posten noch einen Namen.';
    final cents = parseCents(_amount.text);
    if (cents == null && _amount.text.trim().isNotEmpty) return amountUnclear;
    if (cents == null || cents == 0) return amountMissing;
    if (_next == null) return 'Such noch aus, wann er das nächste Mal dran ist.';
    if (_contract && _termEnd == null) return 'Trag noch ein, bis wann der Vertrag läuft.';
    return null;
  }

  // die Vorgaben werden mit dem ersten eigenen Tipp zu eigenen Angaben
  void _setTerms(VoidCallback change) => setState(() {
    if (!_termsPicked) {
      _notice = _noticeNow;
      _renew = _renewNow;
      _termsPicked = true;
    }
    change();
  });

  void _setNext(String day, {bool atEnd = false}) => setState(() {
    _next = day;
    _atEnd = atEnd;
    _moved = true;
  });

  String _on(int day) {
    final d = DateTime.parse(_day);
    return calendarDay(DateTime(d.year, d.month + (d.day > day ? 1 : 0), day));
  }

  String get _monthEnd {
    final d = DateTime.parse(_day);
    return calendarDay(DateTime(d.year, d.month + 1, 0));
  }

  Future<void> _otherDay() async {
    final picked = await pickMoneyDay(context, _next ?? _day, 'Das nächste Mal am', from: _day);
    if (picked != null) _setNext(picked);
  }

  Future<void> _pickTermEnd() async {
    final picked = await pickMoneyDay(context, _termEnd ?? daysBefore(_day, -365), 'Vertrag läuft bis');
    if (picked != null) setState(() => _termEnd = picked);
  }

  void _askTerm(int? i) {
    _setTerms(() {
      _tillDecember = i;
      _term = i == 0 || i == 1;
      _termEnd = i == 0 ? '${_day.substring(0, 4)}-12-31' : null;
      if (i != 0) return;
      _notice = _oneMonth;
      _renew = 12;
      _otherNotice = false;
    });
    if (i == 1) _pickTermEnd();
  }

  String get _anchor {
    final item = widget.item;
    if (item != null && !_moved && _every == item.everyMonths) return item.anchorDay;
    return _atEnd ? moneyEndAnchor(due: _next!, everyMonths: _every) : _next!;
  }

  Future<void> _finish(String what, Future<Done> Function() write) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final done = await write();
      if (mounted) closeRoute(context, done);
    } catch (e) {
      logCause('Posten nicht $what', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  void _save() {
    if (_missing != null) return setState(() => _tried = true);
    final db = widget.db;
    final before = widget.item;
    final title = _title.text.trim();
    _finish('gespeichert', () async {
      final undo = await db.putMoneyItem(
        MoneyItemsCompanion(
          id: before == null ? const Value.absent() : Value(before.id),
          title: Value(title),
          flow: Value(_flow),
          cents: Value(parseCents(_amount.text)!),
          everyMonths: Value(_every),
          carId: Value(_ofCar ? widget.draft?.carId ?? before?.carId : null),
          anchorDay: Value(_anchor),
          termEnd: Value(_contract ? _termEnd : null),
          noticeCount: Value(_contract ? _noticeNow?.count : null),
          noticeUnit: Value(_contract ? _noticeNow?.unit : null),
          renewMonths: Value(_contract ? _renewNow : null),
          // ohne Vertrag gäbe es keinen Weg zurück aus „Gekündigt“
          endDay: Value(_contract ? _end : null),
        ),
        before: before,
        stand: widget.stand,
        open: _asksBooked ? !_booked : null,
        moved: before == null || _anchor == before.anchorDay ? null : (today: _day, next: _next!),
      );
      return (text: '${before == null ? 'Eingetragen' : 'Geändert'}: $title', undo: undo);
    });
  }

  void _delete() {
    final item = widget.item!;
    _finish('gelöscht', () async {
      await widget.db.deleteMoneyItem(item.id);
      return (text: 'Gelöscht: ${item.title}', undo: () => widget.db.deleteMoneyItem(item.id, deleted: false));
    });
  }

  Future<void> _cancelled(CancelInfo? cancel) async {
    if (_shape() != _start) return snack(context, 'Speicher erst, was du geändert hast.');
    final done = await showEndSheet(context, widget.db, widget.item!, ends: cancel?.ends ?? _termEnd!);
    if (done != null && mounted) Navigator.pop(context, done);
  }

  void _resume() {
    if (_shape() != _start) return snack(context, 'Speicher erst, was du geändert hast.');
    final item = widget.item!;
    _finish('zurückgeholt', () async {
      final undo = await widget.db.endMoneyItem(item, null);
      return (text: 'Läuft weiter: ${item.title}', undo: undo);
    });
  }

  @override
  Widget build(BuildContext context) {
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return EditorPage(
      title: _isNew ? 'Neuer Posten' : 'Posten bearbeiten',
      changed: _shape() != _start,
      missing: _failed
          ? notSaved
          : _tried
          ? _missing
          : null,
      onSave: _busy ? null : _save,
      children: [
        _what(),
        _howMuch(),
        _when(soft),
        if (_flow == MoneyFlow.cost) _terms(soft),
        if (!_isNew)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _delete,
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: const Text('Posten löschen'),
            ),
          ),
      ],
    );
  }

  Widget _what() => SectionCard(
    heading: 'Was ist es?',
    children: [
      FillChips(names: itemIdeas, text: _title),
      Semantics(
        label: 'Name',
        child: TextField(
          controller: _title,
          maxLength: 40,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: 'Etwas anderes', counterText: ''),
        ),
      ),
      if (widget.draft?.carId != null || widget.item?.carId != null)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _ofCar,
          onChanged: (on) => setState(() => _ofCar = on),
          title: Text('Gehört zum Auto', style: Theme.of(context).textTheme.titleMedium),
        ),
    ],
  );

  Widget _howMuch() => SectionCard(
    heading: 'Wie viel?',
    children: [
      AmountField(label: 'Betrag', text: _amount),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final (word, flow) in const [('Geht ab', MoneyFlow.cost), ('Kommt rein', MoneyFlow.income)])
            PickChip(word, selected: _flow == flow, onSelected: (_) => setState(() => _picked = flow)),
        ],
      ),
    ],
  );

  Widget _when(TextStyle soft) {
    final next = _next;
    final quick = [('Am 1.', _on(1), false), ('Am 15.', _on(15), false), ('Am letzten Tag', _monthEnd, true)];
    bool chosen(String day, bool atEnd) => next == day && _atEnd == atEnd;
    return SectionCard(
      heading: 'Wann?',
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: months, value: word) in rhythms.entries)
              PickChip(word, selected: _every == months, onSelected: (_) => setState(() => _every = months)),
          ],
        ),
        const Heading('Das nächste Mal', padding: EdgeInsets.only(top: 6)),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (word, day, atEnd) in quick)
              PickChip(
                word,
                selected: chosen(day, atEnd),
                onSelected: (_) => _setNext(day, atEnd: atEnd),
              ),
            PickChip(
              'Anderer Tag',
              selected: next != null && !quick.any((q) => chosen(q.$2, q.$3)),
              onSelected: (_) => _otherDay(),
            ),
          ],
        ),
        if (next != null) Text(fullDay(next), style: soft),
        if (_asksBooked)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _booked,
            onChanged: (on) => setState(() => _booked = on),
            title: Text(
              _flow == MoneyFlow.cost ? 'Schon abgebucht?' : 'Schon da?',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            subtitle: Text('An dem Tag hast du deinen Kontostand eingetragen.', style: soft),
          ),
      ],
    );
  }

  Widget _terms(TextStyle soft) {
    final type = Theme.of(context).textTheme;
    final item = widget.item;
    final notice = _noticeNow;
    final renew = _renewNow;
    final cancel = _contract && _termEnd != null
        ? moneyCancel(
            contract: ContractFact(
              termEnd: _termEnd,
              noticeCount: notice?.count,
              noticeUnit: notice?.unit,
              renewMonths: renew,
              end: _end,
            ),
            today: _day,
          )
        : null;
    return SectionCard(
      heading: 'Vertrag',
      children: [
        if (_isNew && _carInsurance)
          Question(
            'Läuft der Vertrag bis 31. Dezember?',
            answers: const ['Ja, bis 31. Dezember', 'Anderer Tag', 'Weiß ich nicht'],
            picked: _tillDecember,
            onPick: _askTerm,
          ),
        if (_tillDecember == 0) Text('Schau zur Sicherheit in deinen Vertrag.', style: soft),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _term,
          onChanged: (on) => setState(() => _term = on),
          title: Text('Hat eine Laufzeit', style: type.titleMedium),
          subtitle: Text('Dann sagt dir Kriegich, bis wann du kündigen kannst.', style: soft),
        ),
        if (_term) ...[
          const Heading('Läuft bis', padding: EdgeInsets.only(top: 6)),
          DayButton(
            label: 'Läuft bis',
            text: _termEnd == null ? 'Tag auswählen' : fullDay(_termEnd!),
            onTap: _pickTermEnd,
          ),
          const Heading('Kündigungsfrist', padding: EdgeInsets.only(top: 6)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final n in _notices)
                PickChip(
                  _noticeText(n),
                  selected: !_otherNotice && notice == n,
                  onSelected: (on) => _setTerms(() {
                    _notice = on ? n : null;
                    _otherNotice = false;
                  }),
                ),
              PickChip(
                'Andere Frist',
                selected: _otherNotice,
                onSelected: (on) => _setTerms(() {
                  _otherNotice = on;
                  _notice = on ? notice ?? _oneMonth : null;
                }),
              ),
            ],
          ),
          if (_otherNotice && notice != null) ...[
            CountStepper(
              label: 'Kündigungsfrist',
              count: notice.count,
              min: 1,
              max: _unitMost[notice.unit]!,
              text: (n) => _noticeText((count: n, unit: notice.unit)),
              lessTip: 'Kürzer',
              moreTip: 'Länger',
              onChanged: (n) => _setTerms(() => _notice = (count: n, unit: notice.unit)),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final MapEntry(key: unit, value: word) in _unitNames.entries)
                  PickChip(
                    word,
                    selected: notice.unit == unit,
                    onSelected: (_) =>
                        _setTerms(() => _notice = (count: notice.count.clamp(1, _unitMost[unit]!), unit: unit)),
                  ),
              ],
            ),
          ],
          const Heading('Wenn du nichts tust', padding: EdgeInsets.only(top: 6)),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final MapEntry(key: months, value: word) in _renewals.entries)
                PickChip(
                  word,
                  selected: renew == months,
                  onSelected: (on) => _setTerms(() => _renew = on ? months : null),
                ),
            ],
          ),
          if (_end case final end?)
            Text('Endet am ${fullDay(end)}.', style: type.bodyLarge)
          else
            Semantics(liveRegion: true, child: Text(termText(cancel, _day), style: type.bodyLarge)),
          if (_carInsurance)
            Text(
              'Wird sie teurer, kannst du auch zwischendurch kündigen, bis einen Monat nach dem Brief.',
              style: soft,
            ),
          if (item?.termEnd != null)
            Align(
              alignment: Alignment.centerLeft,
              child: _end == null
                  ? OutlinedButton.icon(
                      onPressed: _busy ? null : () => _cancelled(cancel),
                      icon: Icon(Icons.check_rounded, size: iconSize(context)),
                      label: const Text('Gekündigt'),
                    )
                  : OutlinedButton.icon(
                      onPressed: _busy ? null : _resume,
                      icon: Icon(Icons.undo_rounded, size: iconSize(context)),
                      label: const Text('Doch nicht gekündigt'),
                    ),
            ),
        ],
      ],
    );
  }
}
