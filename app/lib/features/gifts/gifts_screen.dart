import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/gifts.dart';
import '../../src/rust/api/gifts.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../savings/goal_editor.dart';
import '../settings/area_row.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'gift_sheets.dart';
import 'gifts.dart';

const _earlierAtOnce = 3;

Future<void> _shareText(String text) => SharePlus.instance.share(ShareParams(text: text));

class GiftsScreen extends StatefulWidget {
  const GiftsScreen({super.key, required this.db, required this.live, required this.kit, this.share = _shareText});

  final AppDb db;
  final ValueListenable<Today?> live;
  final PhotoKit kit;
  final Future<void> Function(String text) share;

  @override
  State<GiftsScreen> createState() => _GiftsScreenState();
}

class _GiftsScreenState extends State<GiftsScreen> {
  GiftStand? _stand;
  bool _failed = false;
  int _loads = 0;
  // Vorschläge für Personen bleiben nach dem ersten Tipp stehen, bis man die Seite verlässt
  bool _starting = false;
  bool _allEarlier = false;
  String? _day;
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.giftChanges.listen((_) => _load());
    _life = AppLifecycleListener(onResume: _load);
    _day = widget.live.value?.day;
    widget.live.addListener(_newDay);
    _load();
  }

  @override
  void dispose() {
    _changes.cancel();
    _life.dispose();
    widget.live.removeListener(_newDay);
    super.dispose();
  }

  void _newDay() {
    if (widget.live.value?.day == _day) return;
    _day = widget.live.value?.day;
    _load();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final stand = await loadGifts(db);
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
        _starting = _starting || stand.people.isEmpty;
      });
    } catch (e) {
      logCause('Geschenke nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(giftsOn: Value(on)));
    } catch (e) {
      logCause('Geschenke nicht umgeschaltet', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _addPerson(String name) async {
    final id = await db.saveGiftPerson(GiftPeopleCompanion(name: Value(name)));
    if (mounted) snack(context, 'Eingetragen: $name', undo: () => db.deleteGiftPerson(id));
  }

  Future<void> _mark(Gift g, GiftState state) async {
    if (_taps.blocks(g.id)) return;
    try {
      final undo = await db.markGift(g.id, state);
      if (!mounted) return;
      snack(context, '${state == GiftState.got ? 'Besorgt' : 'Verschenkt'}: ${g.what}', undo: undo);
    } catch (e) {
      logCause('Geschenk nicht abgehakt', e);
      _taps.free(g.id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _share(GiftStand stand) async {
    if (_taps.blocks('teilen')) return;
    try {
      await widget.share(wishText(stand.gifts));
    } catch (e) {
      logCause('Wünsche nicht geteilt', e);
      if (mounted) snack(context, 'Das Teilen hat nicht geklappt. Tipp noch mal.');
    }
  }

  void _gift(GiftStand stand, {Gift? gift, String? personId, bool own = false}) {
    // das Sheet ist noch nicht da, ein zweiter Tipp öffnete ein zweites
    if (_taps.blocks('sheet')) return;
    showGiftSheet(
      context,
      db,
      stand,
      gift: gift,
      personId: personId,
      own: own,
      onSave: (gift) => _saveFor(gift, stand.day),
    );
  }

  Future<void> _saveFor(Gift gift, String day) async {
    final entered = await Navigator.push(
      context,
      MaterialPageRoute<Entered>(
        builder: (_) => GoalEditor(db: db, kit: widget.kit, day: day, gift: gift),
      ),
    );
    if (entered != null && mounted) snack(context, 'Steht jetzt in „Sparen“.', undo: entered.change.undo);
  }

  void _person(GiftStand stand, [GiftPerson? person]) {
    if (_taps.blocks('sheet')) return;
    showPersonSheet(context, db, stand, person: person);
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return SectionPage(
      title: giftsHeading,
      photo: 'geschenke',
      line: stand == null ? null : giftsState(stand).text,
      children: [
        if (stand == null && _failed) LoadFailed(onRetry: _load),
        if (stand != null && !stand.on) AreaRow(name: giftsHeading, off: giftsOff, on: false, onChanged: _switch),
        if (stand != null && stand.on) ..._page(stand),
      ],
    );
  }

  List<Widget> _page(GiftStand stand) {
    final byId = {for (final p in stand.people) p.id: p};
    final given = [
      for (final g in stand.gifts)
        if (g.state == GiftState.given && byId.containsKey(g.personId)) g,
    ]..sort((a, b) => b.feastDay!.compareTo(a.feastDay!));
    final late = [
      for (final c in stand.cards)
        if (c.past != null) c,
    ];
    return [
      Padding(
        padding: const EdgeInsets.only(top: 4, bottom: 16),
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilledButton.icon(
              onPressed: () => _gift(stand),
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Idee', semanticsLabel: 'Geschenkidee eintragen'),
            ),
            OutlinedButton.icon(
              onPressed: () => _person(stand),
              icon: Icon(Icons.person_add_alt_rounded, size: iconSize(context)),
              label: const Text('Person', semanticsLabel: 'Person eintragen'),
            ),
          ],
        ),
      ),
      if (_starting)
        SectionCard(
          heading: 'Wem schenkst du etwas?',
          children: [
            AddChips(names: giftPeople, have: [for (final p in stand.people) p.name], onAdd: _addPerson),
          ],
        ),
      for (final c in [...late, ...stand.cards.where((c) => !late.contains(c))]) _card(stand, c, byId[c.personId]!),
      if (given.isNotEmpty) _earlier(stand, given, byId),
      _wishes(stand),
    ];
  }

  String _feast(Gift g) => [
    if (g.occasion == GiftDay.birthday) 'Geburtstag',
    if (g.occasion == GiftDay.christmas) 'Weihnachten',
    g.feastDay!.substring(0, 4),
  ].join(' ');

  Widget _card(GiftStand stand, GiftCard c, GiftPerson person) {
    final type = Theme.of(context).textTheme;
    final past = c.past;
    final due = stand.hint?.personIds.contains(person.id) ?? false;
    final own = [
      for (final state in [GiftState.got, GiftState.idea])
        for (final g in stand.gifts)
          if (g.personId == person.id && g.state == state) g,
    ];
    final money = switch (person.budgetCents) {
      null => null,
      final budget when c.spent == 0 => 'Budget: etwa ${euros(budget)}',
      final budget => '${euros(c.spent)} von etwa ${euros(budget)}',
    };
    return Panel(
      key: ValueKey(person.id),
      due: due,
      padding: const EdgeInsets.only(bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Line(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
            onTap: () => _person(stand, person),
            title: person.name,
            style: cardTitle(context),
            due: due,
            meta: switch (past) {
              GiftFeast(occasion: GiftDay.christmas) => 'Weihnachten ist vorbei. Schon verschenkt?',
              final feast? => 'Der Geburtstag war am ${dayAndMonth(feast.day)}. Schon verschenkt?',
              null => dateLine(person, c.next, stand.day),
            },
          ),
          if (money != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
              child: Text(
                money,
                style: type.bodySmall!.copyWith(
                  color: due ? Palette.of(context).playerSoft : Palette.of(context).inkSoft,
                ),
              ),
            ),
          for (final g in own)
            _Line(
              key: ValueKey(g.id),
              onTap: () => _gift(stand, gift: g),
              title: g.what,
              meta: [
                if (g.state == GiftState.got) 'Besorgt',
                // für ein anderes Jahr oder einen anderen Anlass als den, der oben steht
                if (g.feastDay case final feast? when feast != (past ?? c.next)?.day) _feast(g),
                if (g.cents case final cents?) euros(cents),
                if (g.note.isNotEmpty) g.note,
              ].join(' · '),
              below: _step(g, past: past != null && g.feastDay == past.day),
              due: due,
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => _gift(stand, personId: person.id),
                icon: Icon(Icons.add_rounded, size: iconSize(context)),
                label: Text('Idee', semanticsLabel: 'Idee für ${person.name}'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _step(Gift g, {required bool past}) {
    final got = g.state == GiftState.got;
    final word = got ? 'Verschenkt' : 'Besorgt';
    final icon = got
        ? Symbol(Sym.gift, size: iconSize(context), ink: Palette.of(context).ink, spark: Palette.of(context).ground)
        : Icon(Icons.check_rounded, size: iconSize(context));
    final label = Text(word, semanticsLabel: '$word, ${g.what}');
    void onPressed() => _mark(g, got ? GiftState.given : GiftState.got);
    return got && past
        ? OutlinedButton.icon(onPressed: onPressed, icon: icon, label: label)
        : TextButton.icon(onPressed: onPressed, icon: icon, label: label);
  }

  Widget _earlier(GiftStand stand, List<Gift> given, Map<String, GiftPerson> byId) {
    final shown = _allEarlier ? given : given.take(_earlierAtOnce);
    return Panel(
      key: const ValueKey('frueher'),
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Title('Früher geschenkt'),
          for (final g in shown)
            _Line(
              key: ValueKey(g.id),
              onTap: () => _gift(stand, gift: g),
              title: g.what,
              meta: [byId[g.personId]!.name, _feast(g)].join(' · '),
            ),
          if (given.length > _earlierAtOnce)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() => _allEarlier = !_allEarlier),
                  icon: Icon(
                    _allEarlier ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                    size: iconSize(context),
                  ),
                  label: Text(_allEarlier ? 'Weniger zeigen' : 'Alle ${given.length} zeigen'),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _wishes(GiftStand stand) {
    final wishes = [
      for (final g in stand.gifts)
        if (g.personId == null) g,
    ];
    return Panel(
      key: const ValueKey('wuensche'),
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _Title('Meine Wünsche'),
          for (final g in wishes)
            _Line(
              key: ValueKey(g.id),
              onTap: () => _gift(stand, gift: g),
              title: g.what,
              meta: g.note,
            ),
          if (wishes.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: Text(
                'Damit du etwas sagen kannst, wenn dich jemand fragt.',
                style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Wrap(
              children: [
                TextButton.icon(
                  onPressed: () => _gift(stand, own: true),
                  icon: Icon(Icons.add_rounded, size: iconSize(context)),
                  label: const Text('Wunsch', semanticsLabel: 'Eigenen Wunsch eintragen'),
                ),
                if (wishes.isNotEmpty)
                  TextButton.icon(
                    onPressed: () => _share(stand),
                    icon: Icon(Icons.share_rounded, size: iconSize(context)),
                    label: const Text('Teilen', semanticsLabel: 'Meine Wünsche teilen'),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
    child: Semantics(container: true, header: true, child: Text(text, style: cardTitle(context))),
  );
}

// antippbare Zeile, rechts ein Pfeil oder ein Knopf; der steht bei großer Schrift darunter
class _Line extends StatelessWidget {
  const _Line({
    super.key,
    required this.onTap,
    required this.title,
    required this.meta,
    this.style,
    this.below,
    this.due = false,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 12, 8),
  });

  final VoidCallback onTap;
  final String title;
  final String meta;
  final TextStyle? style;
  final Widget? below;
  final bool due;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final below = this.below;
    final p = Palette.of(context);
    final soft = due ? p.playerSoft : p.inkSoft;
    final text = Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: padding,
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: style ?? type.bodyLarge),
                      if (meta.isNotEmpty) Text(meta, style: type.bodySmall!.copyWith(color: soft)),
                    ],
                  ),
                ),
                if (below == null) Icon(Icons.chevron_right_rounded, color: soft),
              ],
            ),
          ),
        ),
      ),
    );
    if (below == null) return text;
    if (!roomForSymbol(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: double.infinity, child: text),
          Padding(
            padding: EdgeInsets.only(left: below is OutlinedButton ? 16 : 4),
            child: below,
          ),
        ],
      );
    }
    return Row(
      children: [
        Expanded(child: text),
        Padding(
          padding: EdgeInsets.only(right: below is OutlinedButton ? 12 : 4),
          child: below,
        ),
      ],
    );
  }
}
