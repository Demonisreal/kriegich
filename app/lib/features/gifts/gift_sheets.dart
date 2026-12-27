import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/gifts.dart';
import '../../data/savings.dart';
import '../../src/rust/api/gifts.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import 'gifts.dart';

const _budgetStep = 500;

const priceUnclear = 'Den Preis verstehe ich nicht. Schreib ihn so: 14,99';
const birthdayUnclear = 'Den Tag verstehe ich nicht. Schreib ihn so: 1.5.';

typedef _Saved = ({String text, Future<void> Function() undo});

bool _same(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();

Future<void> _open(BuildContext context, Widget sheet) async {
  final saved = await showModalBottomSheet<_Saved>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => sheet,
  );
  if (saved != null && context.mounted) snack(context, saved.text, undo: saved.undo);
}

// ohne gift neu; personId wählt vor, own heißt eigener Wunsch
Future<void> showGiftSheet(
  BuildContext context,
  AppDb db,
  GiftStand stand, {
  Gift? gift,
  String? personId,
  bool own = false,
  ValueChanged<Gift>? onSave,
}) async {
  var saving = false;
  await _open(
    context,
    GiftSheet(
      db: db,
      stand: stand,
      gift: gift,
      personId: gift?.personId ?? personId,
      own: own,
      onSave: onSave == null ? null : () => saving = true,
    ),
  );
  if (saving) onSave!(gift!);
}

Future<void> showPersonSheet(BuildContext context, AppDb db, GiftStand stand, {GiftPerson? person}) =>
    _open(context, PersonSheet(db: db, stand: stand, person: person));

mixin _Saving<T extends StatefulWidget> on State<T> {
  bool busy = false;
  bool failed = false;
  // der zweite Tipp auf den Knopf davor träfe sonst „Speichern“ oder „Löschen“
  bool settling = true;
  late final Timer _settled;

  @override
  void initState() {
    super.initState();
    _settled = Timer(const Duration(milliseconds: 400), () => settling = false);
  }

  @override
  void dispose() {
    _settled.cancel();
    super.dispose();
  }

  // scheitert es, bleibt alles stehen und der nächste Tipp versucht es noch mal
  Future<void> finish(AppDb db, String cause, Future<_Saved> Function() write) async {
    if (busy || settling) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final saved = await db.transaction(write);
      if (mounted) closeRoute(context, saved);
    } catch (e) {
      logCause(cause, e);
      if (!mounted) return;
      setState(() {
        busy = false;
        failed = true;
      });
    }
  }
}

class GiftSheet extends StatefulWidget {
  const GiftSheet({
    super.key,
    required this.db,
    required this.stand,
    this.gift,
    this.personId,
    this.own = false,
    this.onSave,
  });

  final AppDb db;
  final GiftStand stand;
  final Gift? gift;
  final String? personId;
  final bool own;
  // „Darauf sparen“, das Sheet geht danach zu
  final VoidCallback? onSave;

  @override
  State<GiftSheet> createState() => _GiftSheetState();
}

enum _For { me, person, fresh }

class _GiftSheetState extends State<GiftSheet> with _Saving {
  late final _what = TextEditingController(text: widget.gift?.what);
  late final _price = TextEditingController(
    text: switch (widget.gift?.cents) {
      null => '',
      final cents => euros(cents).replaceAll('\u00a0€', ''),
    },
  );
  late final _note = TextEditingController(text: widget.gift?.note);
  final _name = TextEditingController();
  late String? _personId = widget.personId;
  late _For? _for = _personId != null
      ? _For.person
      : widget.own || widget.gift != null
      ? _For.me
      // ohne Person gleich das Feld für die erste
      : widget.stand.people.isEmpty
      ? _For.fresh
      : null;
  late GiftState _state = widget.gift?.state ?? GiftState.idea;
  late bool _more = widget.gift != null;
  bool _asked = false;
  // „Sparen“ ist an und kennt den Wunsch noch nicht
  bool _savable = false;
  late final String _start = _shape();

  AppDb get db => widget.db;
  bool get _own => _for == _For.me;

  @override
  void initState() {
    super.initState();
    _start;
    for (final field in [_what, _price, _note, _name]) {
      field.addListener(_typed);
    }
    if (widget.onSave != null && widget.gift != null && widget.gift!.personId == null) _lookSavings();
  }

  Future<void> _lookSavings() async {
    try {
      if (!(await db.prefs()).savingsOn) return;
      final open = await db.giftWishes();
      if (mounted) setState(() => _savable = open.any((g) => g.id == widget.gift!.id));
    } catch (e) {
      logCause('Sparen zum Wunsch nicht nachgesehen', e);
    }
  }

  @override
  void dispose() {
    for (final field in [_what, _price, _note, _name]) {
      field.dispose();
    }
    super.dispose();
  }

  void _typed() => setState(() {});

  String _shape() => [_what.text, _price.text, _note.text, _name.text, _personId, _for, _state].join('\n');

  bool get _priceBad => !_own && _price.text.trim().isNotEmpty && giftPrice(text: _price.text) == null;

  bool get _ready =>
      _what.text.trim().isNotEmpty &&
      switch (_for) {
        null => false,
        _For.fresh => _name.text.trim().isNotEmpty,
        _ => true,
      };

  Future<void> _save() async {
    setState(() => _asked = true);
    if (_priceBad) return;
    await finish(db, 'Geschenk nicht gespeichert', () async {
      final gift = widget.gift;
      final what = _what.text.trim();
      String? made;
      final personId = switch (_for!) {
        _For.me => null,
        _For.person => _personId,
        _For.fresh =>
          (await db.liveGiftPeople()).where((p) => _same(p.name, _name.text)).firstOrNull?.id ??
              (made = await db.saveGiftPerson(GiftPeopleCompanion(name: Value(_name.text.trim())))),
      };
      final moved = gift != null && gift.personId != personId;
      final id = await db.saveGift(
        GiftsCompanion(
          id: gift == null ? const Value.absent() : Value(gift.id),
          personId: Value(personId),
          what: Value(what),
          note: Value(_note.text.trim()),
          cents: Value(_own ? null : giftPrice(text: _price.text)),
          state: moved ? const Value(GiftState.idea) : const Value.absent(),
          occasion: moved ? const Value(null) : const Value.absent(),
          feastDay: moved ? const Value(null) : const Value.absent(),
        ),
      );
      final stateNow = gift == null || moved ? GiftState.idea : gift.state;
      if (!_own && _state != stateNow) await db.markGift(id, _state);
      return (
        text: gift == null ? 'Eingetragen: $what' : 'Geändert: $what',
        undo: () => db.transaction(() async {
          await (gift == null ? db.deleteGift(id) : db.saveGift(gift.toCompanion(false)));
          if (made case final person?) await db.deleteGiftPerson(person);
        }),
      );
    });
  }

  Future<void> _delete() => finish(db, 'Geschenk nicht gelöscht', () async {
    final gift = widget.gift!;
    await db.deleteGift(gift.id);
    return (text: 'Gelöscht: ${gift.what}', undo: () => db.deleteGift(gift.id, deleted: false));
  });

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return FormSheet(
      changed: _shape() != _start,
      busy: busy,
      failed: failed,
      foot: FilledButton.icon(
        onPressed: _ready && !busy ? _save : null,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(switch ((_own, widget.gift)) {
            (true, null) => 'Neuer Wunsch',
            (true, _) => 'Wunsch ändern',
            (false, null) => 'Neue Idee',
            (false, _) => 'Geschenk ändern',
          }, style: type.headlineSmall),
        ),
        const Heading('Für wen?'),
        _people(),
        const Heading('Was?'),
        FillChips(names: _own ? ownWishes : giftIdeas, text: _what),
        _field(_what, 'Was?', 'Eigene Idee', max: 80),
        if (widget.gift != null && !_own) ...[
          const Heading('Wie weit bist du?'),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (state, word) in [
                (GiftState.idea, 'Nur eine Idee'),
                (GiftState.got, 'Besorgt'),
                (GiftState.given, 'Verschenkt'),
              ])
                PickChip(word, selected: _state == state, onSelected: (_) => setState(() => _state = state)),
            ],
          ),
        ],
        if (!_more)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _more = true),
                style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: Text(_own ? 'Notiz' : 'Preis oder Notiz'),
              ),
            ),
          )
        else ...[
          if (!_own) ...[
            const Heading('Was kostet es etwa?'),
            _field(
              _price,
              'Was kostet es etwa?',
              'z. B. 14,99',
              max: 12,
              keyboard: const TextInputType.numberWithOptions(decimal: true),
            ),
            if (_asked && _priceBad) const _Unclear(priceUnclear),
          ],
          const Heading('Notiz'),
          _field(_note, 'Notiz', 'Größe, Farbe, Laden', max: 300, keyboard: TextInputType.multiline),
          if (_own) const _Read('Wird mit geteilt.'),
        ],
        if (_savable && _shape() == _start)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy
                    ? null
                    : () {
                        if (settling) return;
                        widget.onSave!();
                        closeRoute(context);
                      },
                style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                icon: Symbol(Sym.jar, size: iconSize(context), ink: Palette.of(context).ink, spark: apricot),
                label: const Text('Darauf sparen'),
              ),
            ),
          ),
        if (widget.gift != null) _Delete(onPressed: busy ? null : _delete),
      ],
    );
  }

  Widget _people() {
    final names = [for (final p in widget.stand.people) p.name];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final p in widget.stand.people)
              PickChip(
                p.name,
                selected: _for == _For.person && _personId == p.id,
                onSelected: (_) => setState(() {
                  _for = _For.person;
                  _personId = p.id;
                }),
              ),
            PickChip('Für mich', selected: _own, onSelected: (_) => setState(() => _for = _For.me)),
            PickChip('Neue Person', selected: _for == _For.fresh, onSelected: (_) => setState(() => _for = _For.fresh)),
          ],
        ),
        if (_for == _For.fresh) ...[
          const SizedBox(height: 16),
          FillChips(
            names: [
              for (final n in giftPeople)
                if (!names.any((have) => _same(have, n))) n,
            ],
            text: _name,
          ),
          _field(_name, 'Name der Person', 'Name', max: 40),
        ],
      ],
    );
  }
}

class PersonSheet extends StatefulWidget {
  const PersonSheet({super.key, required this.db, required this.stand, this.person});

  final AppDb db;
  final GiftStand stand;
  final GiftPerson? person;

  @override
  State<PersonSheet> createState() => _PersonSheetState();
}

class _PersonSheetState extends State<PersonSheet> with _Saving {
  late final _name = TextEditingController(text: widget.person?.name);
  late final _date = TextEditingController(
    text: switch (widget.person) {
      GiftPerson(:final birthDay?, :final birthMonth?, :final birthYear) => '$birthDay.$birthMonth.${birthYear ?? ''}',
      _ => '',
    },
  );
  late bool _christmas = widget.person?.christmas ?? false;
  late int? _fives = switch (widget.person?.budgetCents) {
    null => null,
    final cents => cents ~/ _budgetStep,
  };
  bool _asked = false;
  late final String _start = _shape();

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _start;
    _name.addListener(_typed);
    _date.addListener(_typed);
  }

  @override
  void dispose() {
    _name.dispose();
    _date.dispose();
    super.dispose();
  }

  void _typed() => setState(() {});

  String _shape() => [_name.text, _date.text, _christmas, _fives].join('\n');

  Birthday? get _birthday => birthdayOf(_date.text, widget.stand.day);

  bool get _dateBad => _date.text.trim().isNotEmpty && _birthday == null;

  GiftPerson? get _twin =>
      widget.stand.people.where((p) => p.id != widget.person?.id && _same(p.name, _name.text)).firstOrNull;

  Future<void> _save() async {
    setState(() => _asked = true);
    if (_dateBad || _twin != null) return;
    await finish(db, 'Person nicht gespeichert', () async {
      final person = widget.person;
      final name = _name.text.trim();
      final date = _birthday;
      final sameFeasts =
          person != null &&
          person.birthMonth == date?.month &&
          person.birthDay == date?.day &&
          person.christmas == _christmas;
      final row = GiftPeopleCompanion(
        id: person == null ? const Value.absent() : Value(person.id),
        name: Value(name),
        birthMonth: Value(date?.month),
        birthDay: Value(date?.day),
        birthYear: Value(date?.year),
        christmas: Value(_christmas),
        budgetCents: Value(_fives == null ? null : _fives! * _budgetStep),
        // „Nein danke“ galt dem alten Anlass
        quietUntil: sameFeasts ? const Value.absent() : const Value(null),
      );
      if (person != null) return (text: 'Geändert: $name', undo: await db.changeGiftPerson(person, row));
      final id = await db.saveGiftPerson(row);
      return (text: 'Eingetragen: $name', undo: () async => await db.deleteGiftPerson(id));
    });
  }

  Future<void> _delete() => finish(db, 'Person nicht gelöscht', () async {
    final person = widget.person!;
    final own = await db.deleteGiftPerson(person.id);
    return (text: 'Gelöscht: ${person.name}', undo: () => db.restoreGiftPerson(person.id, own));
  });

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final date = _birthday;
    return FormSheet(
      changed: _shape() != _start,
      busy: busy,
      failed: failed,
      foot: FilledButton.icon(
        onPressed: _name.text.trim().isEmpty || busy ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(
          header: true,
          child: Text(widget.person == null ? 'Neue Person' : 'Person ändern', style: type.headlineSmall),
        ),
        const Heading('Wer?'),
        if (widget.person == null)
          FillChips(
            names: [
              for (final n in giftPeople)
                if (!widget.stand.people.any((p) => _same(p.name, n))) n,
            ],
            text: _name,
          ),
        _field(_name, 'Wer?', 'Name', max: 40),
        if (_asked && _twin != null) _Unclear('${_twin!.name} gibt es schon.'),
        const Heading('Geburtstag'),
        _field(_date, 'Geburtstag', 'z. B. 1.5. oder 1.5.1980', max: 24, keyboard: TextInputType.datetime),
        if (date != null)
          _Read(
            dateLine(
              GiftPerson(
                id: '',
                name: '',
                birthMonth: date.month,
                birthDay: date.day,
                birthYear: date.year,
                christmas: false,
                updatedAt: DateTime(0),
              ),
              GiftFeast(
                day: nextBirthday(month: date.month, day: date.day, today: widget.stand.day)!,
                occasion: GiftDay.birthday,
              ),
              widget.stand.day,
            ),
          )
        else if (_asked && _dateBad)
          const _Unclear(birthdayUnclear),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _christmas,
          onChanged: (on) => setState(() => _christmas = on),
          title: Text('Auch zu Weihnachten', style: type.titleMedium),
        ),
        const Heading('Budget'),
        ClearableStepper(
          label: 'Budget',
          count: _fives,
          min: 1,
          max: 100,
          start: 4,
          text: (n) => euros(n * _budgetStep),
          lessTip: '5 € weniger',
          moreTip: '5 € mehr',
          onChanged: (n) => setState(() => _fives = n),
        ),
        if (widget.person != null) _Delete(onPressed: busy ? null : _delete),
      ],
    );
  }
}

Widget _field(
  TextEditingController text,
  String spoken,
  String hint, {
  required int max,
  TextInputType keyboard = TextInputType.text,
}) => Semantics(
  label: spoken,
  child: TextField(
    controller: text,
    maxLength: max,
    maxLines: keyboard == TextInputType.multiline ? null : 1,
    keyboardType: keyboard,
    textCapitalization: TextCapitalization.sentences,
    textInputAction: keyboard == TextInputType.multiline ? null : TextInputAction.done,
    decoration: InputDecoration(hintText: hint, counterText: '', hintMaxLines: 2),
  ),
);

class _Unclear extends StatelessWidget {
  const _Unclear(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Semantics(liveRegion: true, child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
  );
}

class _Read extends StatelessWidget {
  const _Read(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft)),
  );
}

class _Delete extends StatelessWidget {
  const _Delete({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: onPressed,
        style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
        icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
        label: const Text('Löschen'),
      ),
    ),
  );
}
