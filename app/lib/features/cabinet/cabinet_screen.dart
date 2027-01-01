import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cabinet.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/cabinet.dart' show cabinetBasic, cabinetShelf, cabinetWord;
import '../../theme.dart';
import '../account/secure.dart';
import '../health/fields.dart' show tellChange;
import '../meds/med_list.dart';
import '../money/money.dart' show Done;
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../today/track.dart';
import 'cabinet.dart';
import 'cabinet_sheet.dart';

class CabinetScreen extends StatefulWidget {
  const CabinetScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<CabinetScreen> createState() => _CabinetScreenState();
}

typedef _Stand = ({Setting prefs, Map<String, CabinetRow> rows, CabinetShelf shelf, CabinetChoice choice});

class _CabinetScreenState extends State<CabinetScreen> with Secure {
  _Stand? _stand;
  bool _failed = false;
  int _loads = 0;
  bool _quieted = false;
  // die nächste Zeile rückt unter den Finger
  final _taps = TapPause(across: const Duration(milliseconds: 400));
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _changes = db.cabinetChanges.listen((_) => _load());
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
      final known = await loadKnownMeds();
      final stand = await db.transaction(() async {
        final day = await db.today();
        final rows = await db.liveCabinet();
        final own = await db.medsOn(day) ? await db.liveMeds() : const <Med>[];
        return (
          prefs: await db.prefs(),
          rows: {for (final r in rows) r.id: r},
          shelf: cabinetShelf(items: cabinetFacts(rows), today: day),
          choice: (day: day, own: {for (final m in own) m.name}.toList(), known: known),
        );
      });
      if (!mounted || mine != _loads) return;
      setState(() {
        _stand = stand;
        _failed = false;
      });
      if (stand.prefs.cabinetOn && stand.shelf.over.isNotEmpty) await _quiet(stand.choice.day);
    } catch (e) {
      logCause('Hausapotheke nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = true);
    }
  }

  // gesehen ist gesehen, „Heute“ fragt dann erst in 90 Tagen wieder
  Future<void> _quiet(String day) async {
    if (_quieted) return;
    _quieted = true;
    try {
      await db.quietCabinet(day);
    } catch (e) {
      logCause('Hausapotheke nicht gespeichert', e);
    }
  }

  Future<void> _switch(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(cabinetOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _add([CabinetBasic? basic]) {
    final rows = _stand!.rows;
    // die ids wachsen mit der Zeit
    final last = rows.isEmpty ? null : rows[rows.keys.reduce((a, b) => a.compareTo(b) > 0 ? a : b)];
    return _sheet((
      kind: basic == null ? last?.kind ?? CabinetKind.remedy : CabinetKind.supply,
      name: basic == null ? '' : cabinetWord(basic: basic),
      place: last?.place,
      placeName: last?.placeName ?? '',
      expires: null,
    ));
  }

  Future<void> _edit(CabinetRow r) => _sheet((
    kind: r.kind,
    name: r.name,
    place: r.place,
    placeName: r.placeName,
    expires: realMonth(r.expires),
  ), before: r);

  Future<void> _sheet(CabinetEntry start, {CabinetRow? before}) =>
      tellChange(context, () => showCabinetSheet(context, db, choice: _stand!.choice, start: start, before: before));

  Future<void> _tap(String id, Future<Done> Function() write) async {
    if (_taps.blocks(id)) return;
    try {
      final done = await write();
      if (mounted) await tellChange(context, () async => done);
    } catch (e) {
      logCause('Hausapotheke nicht gespeichert', e);
      _taps.free(id);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _gone(List<CabinetRow> rows) => _tap(
    rows.first.id,
    () async => (
      text: rows.length == 1 ? 'Weg: ${rows.single.name}' : '${rows.length}\u00a0Einträge sind weg',
      undo: await db.dropCabinet(rows),
    ),
  );

  Future<void> _list(CabinetBasic basic) async {
    if (_taps.blocks(basic.name)) return;
    try {
      final undo = await db.listBasic(basic);
      if (!mounted) return;
      if (undo == null) return snack(context, 'Steht schon auf der Liste.');
      await tellChange(context, () async => (text: 'Auf der Liste: ${cabinetWord(basic: basic)}', undo: undo));
    } catch (e) {
      logCause('Einkaufsliste nicht gespeichert', e);
      _taps.free(basic.name);
      if (mounted) snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final stand = _stand;
    return PopScope(
      // außerhalb der Seite ist der Bildschirm nicht mehr geschützt, in der Snackbar steht aber ein Name
      onPopInvokedWithResult: (gone, _) {
        if (gone) ScaffoldMessenger.of(context).hideCurrentSnackBar();
      },
      child: SectionPage(
        title: cabinetHeading,
        photo: 'hausapotheke',
        line: stand == null
            ? null
            : stand.prefs.cabinetOn
            ? cabinetStand(stand.rows.length)
            : 'Aus',
        children: [
          if (stand == null)
            _failed ? LoadFailed(onRetry: _load) : const SizedBox.shrink()
          else if (!stand.prefs.cabinetOn)
            AreaRow(name: cabinetHeading, off: cabinetOff, on: false, onChanged: _switch)
          else
            ..._cards(stand),
        ],
      ),
    );
  }

  List<Widget> _cards(_Stand stand) {
    final (:rows, :shelf, prefs: _, choice: _) = stand;
    List<CabinetRow> of(List<String> ids) => [for (final id in ids) rows[id]!];
    final over = of(shelf.over);
    final empty = rows.isEmpty;
    final often = [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final basic in shelf.open)
            if (cabinetWord(basic: basic) case final word)
              MarkedChip(Icons.add_rounded, word, spoken: '$word eintragen', onPressed: () => _add(basic)),
        ],
      ),
      const SizedBox(height: 12),
      const SoftNote('Aus der Checkliste der Apotheken. Du brauchst nicht alles davon.'),
    ];
    return [
      if (empty) const SoftNote(cabinetEmpty),
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: FilledButton.icon(
          onPressed: _add,
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Icon(Icons.add_rounded, size: iconSize(context)),
          label: const Text('Eintragen'),
        ),
      ),
      if (over.isNotEmpty)
        _Shelf('Abgelaufen', [
          for (final r in over) _overRow(r),
          if (over.length > 1)
            _Inset(
              child: Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => _gone(over),
                  icon: Icon(Icons.done_all_rounded, size: iconSize(context)),
                  label: Text(over.length == 2 ? 'Beide sind weg' : 'Alle ${over.length} sind weg'),
                ),
              ),
            ),
          if (over.any((r) => r.kind == CabinetKind.remedy))
            _Inset(
              child: Text(
                cabinetToss,
                style: Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
              ),
            ),
        ]),
      if (shelf.remedies.isNotEmpty) _Shelf('Mittel', [for (final r in of(shelf.remedies)) _row(r)]),
      if (shelf.supplies.isNotEmpty) _Shelf('Verband und Geräte', [for (final r in of(shelf.supplies)) _row(r)]),
      if (shelf.missing.isNotEmpty)
        _Shelf('Fehlt', [for (final r in of(shelf.missing)) _missingRow(r, food: stand.prefs.foodOn)]),
      if (shelf.open.isNotEmpty)
        if (empty) ...[const Heading(_often, padding: groupHeading), ...often] else Folded(_often, children: often),
      const Padding(padding: EdgeInsets.only(top: 8), child: SoftNote(cabinetSaved)),
    ];
  }

  Widget _row(CabinetRow r, {Widget? trailing}) => TrackRow(
    key: ValueKey(r.id),
    area: Area.koerper,
    cover: false,
    title: r.name,
    meta: cabinetLine(r),
    onTap: () => _edit(r),
    trailing: trailing,
  );

  Widget _overRow(CabinetRow r) {
    final button = _knob(Icons.check_rounded, 'Ist weg', '${r.name} ist weg', () => _gone([r]));
    if (roomForSymbol(context)) return _row(r, trailing: button);
    return _under(r, [button]);
  }

  Widget _missingRow(CabinetRow r, {required bool food}) => _under(r, [
    _knob(Icons.check_rounded, 'Ist wieder da', '${r.name} ist wieder da', () => _edit(r)),
    if (food)
      if (cabinetBasic(name: r.name) case final basic?)
        _knob(
          Icons.add_shopping_cart_rounded,
          'Auf die Einkaufsliste',
          '${r.name} auf die Einkaufsliste',
          () => _list(basic),
        ),
  ]);

  Widget _under(CabinetRow r, List<Widget> knobs) => Column(
    key: ValueKey(r.id),
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _row(r),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Wrap(children: knobs),
      ),
    ],
  );

  Widget _knob(IconData icon, String word, String spoken, VoidCallback onPressed) => TextButton.icon(
    onPressed: onPressed,
    icon: Icon(icon, size: iconSize(context)),
    label: Text(word, semanticsLabel: spoken),
  );
}

const _often = 'Was oft dazugehört';

class _Inset extends StatelessWidget {
  const _Inset({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(20, 4, 20, 8), child: child);
}

// Karte mit Zeilen bis an den Rand, wie ein Raum im Haushalt
class _Shelf extends StatelessWidget {
  const _Shelf(this.heading, this.rows);

  final String heading;
  final List<Widget> rows;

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
        ...rows,
      ],
    ),
  );
}
