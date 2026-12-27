import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/signs.dart';
import '../../src/rust/api/signs.dart' show SignKind, signTries;
import '../../theme.dart';
import '../help/hotlines.dart';
import '../help/plan_edit.dart';
import '../help/plan_screen.dart' show signHeading;
import '../history/evening_check.dart' show elevatedQuestion;
import '../shell/section_card.dart';
import '../shell/section_page.dart' show Panel;
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../therapy/name_list.dart';
import 'my_plan_edit.dart';
import 'my_plan_screen.dart';
import 'signs.dart';

typedef _Loaded = ({
  Setting prefs,
  bool elevated,
  // eigene Zeichen in Worten, gefragt oder nicht
  List<PlanItem> own,
  List<Sign> signs,
});

class SignsScreen extends StatefulWidget {
  const SignsScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<SignsScreen> createState() => _SignsScreenState();
}

class _SignsScreenState extends State<SignsScreen> {
  _Loaded? _at;
  var _failed = false;
  String? _tries;
  // eine Probe von vorhin darf die neue nicht überschreiben
  var _round = 0;
  // solange geschrieben wird, zeigt ein Neuladen den alten Stand und verschluckt den nächsten Tipp
  var _writing = 0;
  // Stand vor einer Reihe schneller Tipps auf denselben Stepper, dahin führt „Rückgängig“
  ({Sign before, DateTime last})? _series;
  ({Setting before, DateTime last})? _prefsSeries;
  late final StreamSubscription<void> _entries;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _load());
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_writing > 0) return;
    try {
      final prefs = await db.prefs();
      final loaded = (
        prefs: prefs,
        elevated: await elevatedAsked(db, prefs),
        own: [
          for (final e in await db.livePlanItems(PlanStage.early))
            if (e.kind == PlanKind.sign) e,
        ],
        signs: await db.liveSigns(),
      );
      if (!mounted || _writing > 0) return;
      setState(() {
        _at = loaded;
        _failed = false;
      });
      await _probe(loaded);
    } catch (e) {
      logCause('Zeichen nicht geladen', e);
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _probe(_Loaded at) async {
    final round = ++_round;
    String? text;
    try {
      final counted = await countedSigns(db, at.prefs);
      if (counted.isNotEmpty) {
        final input = await signInput(db, at.prefs, await db.today(), counted);
        if (input != null) {
          final tries = await signTries(input: input, need: at.prefs.signsNeed, rest: at.prefs.signsRest);
          text = [triesText(tries, counted), if (tries.count != null) 'Das zählt nur, was eingetragen war.'].join(' ');
        }
      }
    } catch (e) {
      logCause('Probe nicht gerechnet', e);
      text = 'Das ließ sich gerade nicht prüfen.';
    }
    if (mounted && round == _round) setState(() => _tries = text);
  }

  Future<bool> _write(Future<void> Function() write) async {
    final nav = Navigator.of(context);
    _writing++;
    try {
      await write();
      return true;
    } catch (_) {
      if (nav.mounted) snack(nav.context, notSaved);
      return false;
    } finally {
      _writing--;
      if (mounted) await _load();
    }
  }

  // „Rückgängig“ geht auch noch, wenn die Seite schon zu ist
  VoidCallback _back(Future<void> Function() write) {
    final nav = Navigator.of(context);
    return () async {
      try {
        await write();
      } catch (_) {
        if (nav.mounted) snack(nav.context, notSaved);
      }
    };
  }

  // sonst holte es ein Zeichen zurück, für das inzwischen ein neues dasteht
  void _dropUndo() => ScaffoldMessenger.of(context).hideCurrentSnackBar();

  // für die Vorschläge: wirft weiter, die Chips melden den Fehler selbst
  Future<void> _take(String name) async {
    final today = await db.today();
    final at = _at!;
    _dropUndo();
    final kind = [...measuredKinds, SignKind.elevated].where((k) => chipOf(k) == name).firstOrNull;
    if (kind != null) {
      await db.saveSign(kind: kind, bound: boundOf(kind)?.start, days: daysOf(kind).start, today: today);
    } else {
      final free = at.signs.where((s) => s.kind == SignKind.own).length < maxAsked;
      await db.addOwnSign(name, ask: name == withdrawal && free, today: today);
    }
  }

  Future<void> _change(Sign sign, {int? bound, int? days}) async {
    final now = DateTime.now();
    final series = _series;
    final before = series != null && series.before.id == sign.id && now.difference(series.last).inSeconds < 6
        ? series.before
        : sign;
    _series = (before: before, last: now);

    final at = _at!;
    final next = sign.copyWith(bound: bound == null ? const Value.absent() : Value(bound), days: days);
    setState(
      () => _at = (
        prefs: at.prefs,
        elevated: at.elevated,
        own: at.own,
        signs: [for (final s in at.signs) s.id == sign.id ? next : s],
      ),
    );
    final saved = await _write(() async {
      await db.saveSign(id: sign.id, kind: sign.kind, bound: next.bound, days: next.days, today: await db.today());
    });
    if (saved && mounted) {
      snack(
        context,
        'Geändert. ${nameOf(sign)} zählt ab heute neu.',
        undo: _back(() {
          _series = null;
          return db.restoreSign(before);
        }),
      );
    }
  }

  Future<void> _remove(Sign sign) async {
    if (await _write(() => db.deleteSign(sign.id)) && mounted) {
      snack(context, 'Entfernt: ${nameOf(sign)}', undo: _back(() => db.restoreSign(sign)));
    }
  }

  Future<void> _ask(PlanItem own, Sign? asked, bool on) async {
    var room = true;
    final saved = await _write(() async => room = await db.askSign(own, on: on, today: await db.today()));
    if (!saved || !room || !mounted) return;
    snack(
      context,
      on ? 'Der Abend-Check fragt jetzt danach.' : 'Der Abend-Check fragt nicht mehr danach.',
      undo: _back(() => asked == null ? db.deleteSign(own.id) : db.restoreSign(asked)),
    );
  }

  Future<void> _editOwn(PlanItem own, Sign? asked) async {
    final gone = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => PlanEntrySheet(
        db: db,
        stage: PlanStage.early,
        kind: PlanKind.sign,
        entry: own,
        note: Padding(padding: const EdgeInsets.only(top: 12), child: NotRead(db)),
        onSave: (body) => db.renameOwnSign(own.id, body),
        onDelete: () => db.deleteOwnSign(own.id),
      ),
    );
    if (gone != true || !mounted) return;
    snack(context, 'Gelöscht: ${own.body}', undo: _back(() => db.restoreOwnSign(own.id, asked)));
  }

  Widget _days(Sign sign) {
    final (start: _, :min, :max) = daysOf(sign.kind);
    return CountStepper(
      label: 'Wie oft',
      count: sign.days,
      min: min,
      max: max,
      text: (n) => daysText(sign.kind, n),
      lessTip: 'Ein Tag weniger, ${nameOf(sign)}',
      moreTip: 'Ein Tag mehr, ${nameOf(sign)}',
      onChanged: (n) => _change(sign, days: n),
    );
  }

  Widget _card(String id, String name, List<Widget> children) => Panel(
    key: ValueKey(id),
    padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text(name, style: cardTitle(context))),
        ...children,
      ],
    ),
  );

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.only(top: 4, bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: Palette.of(context).inkSoft)),
  );

  Widget _wordButton(IconData icon, String word, String spoken, VoidCallback onTap) => Align(
    alignment: Alignment.centerLeft,
    child: Transform.translate(
      offset: const Offset(-12, 0),
      child: TextButton.icon(
        onPressed: onTap,
        icon: Icon(icon, size: iconSize(context)),
        label: Text(word, semanticsLabel: spoken),
      ),
    ),
  );

  Widget _measured(_Loaded at, Sign sign) {
    final bound = boundOf(sign.kind);
    final about = switch (sign.kind) {
      SignKind.left =>
        'Zählt Tage, an denen du etwas eingetragen hast und keine Aufgabe erledigt ist. '
            'Ruhetage und freie Tage zählen nicht.',
      SignKind.anxious => 'Zählt Tage mit einem Eintrag im Angst-Protokoll ab dieser Stärke.',
      SignKind.elevated =>
        'Zählt Tage, an denen du „$elevatedQuestion“ mit „ja“ beantwortet hast. '
            'Dieses Zeichen reicht allein für den Hinweis und hat einen eigenen Teil im Plan.',
      SignKind.silent => 'Zählt Tage ganz ohne Eintrag bis gestern. Dieses Zeichen reicht allein für den Hinweis.',
      _ => null,
    };
    return _card(sign.id, nameOf(sign), [
      if (restsBecause(sign.kind, at.prefs, elevated: at.elevated) case final why?) _note(why),
      if (about != null) _note(about),
      if (bound != null)
        CountStepper(
          label: bound.label,
          count: sign.bound! ~/ bound.step,
          min: bound.min ~/ bound.step,
          max: bound.max ~/ bound.step,
          text: (n) => bound.text(n * bound.step),
          lessTip: '${bound.label} niedriger, ${nameOf(sign)}',
          moreTip: '${bound.label} höher, ${nameOf(sign)}',
          onChanged: (n) => _change(sign, bound: n * bound.step),
        ),
      if (bound != null) const SizedBox(height: 8),
      _days(sign),
      _wordButton(Icons.remove_circle_outline_rounded, 'Entfernen', '${nameOf(sign)} entfernen', () => _remove(sign)),
    ]);
  }

  Widget _own(_Loaded at, PlanItem own) {
    final asked = at.signs.where((s) => s.id == own.id).firstOrNull;
    final full = asked == null && at.signs.where((s) => s.kind == SignKind.own).length >= maxAsked;
    return _card(own.id, own.body, [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: asked != null,
        onChanged: full ? null : (on) => _ask(own, asked, on),
        title: Text(
          'Abends fragen',
          semanticsLabel: 'Abends fragen, ${own.body}',
          style: Theme.of(context).textTheme.bodyLarge,
        ),
      ),
      if (full)
        _note('Der Abend-Check fragt schon nach drei Zeichen. Dieses steht nur in deinem Plan.')
      else if (asked == null)
        _note('Steht nur in deinem Plan und zählt nicht mit.')
      else ...[
        _note(
          restsBecause(SignKind.own, at.prefs, elevated: at.elevated) ??
              'Der Abend-Check fragt, ob es zutraf. Ohne Abend-Check zählt der Tag nicht mit.',
        ),
        _days(asked),
      ],
      _wordButton(Icons.edit_rounded, 'Ändern', '${own.body} ändern', () => _editOwn(own, asked)),
    ]);
  }

  Widget _when(_Loaded at) {
    final (:prefs, :elevated, own: _, :signs) = at;
    final type = Theme.of(context).textTheme;
    // „Aufgedreht“ und „Nichts eingetragen“ wirken allein
    final together = [
      for (final s in signs)
        if (s.kind != SignKind.elevated && s.kind != SignKind.silent) s,
    ];
    final counting = together.where((s) => restsBecause(s.kind, prefs, elevated: elevated) == null).length;
    // der Stepper liest seinen Namen selbst vor
    Widget caption(String text) => Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: ExcludeSemantics(child: Text(text, style: type.bodyLarge)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        caption('So viele Zeichen zugleich'),
        CountStepper(
          label: 'So viele Zeichen zugleich',
          count: prefs.signsNeed,
          min: 1,
          max: 3,
          text: (n) => n == 1 ? '1 Zeichen' : '$n Zeichen',
          lessTip: 'Ein Zeichen weniger',
          moreTip: 'Ein Zeichen mehr',
          onChanged: (n) => _prefs(SettingsCompanion(signsNeed: Value(n)), prefs.copyWith(signsNeed: n)),
        ),
        const SizedBox(height: 12),
        caption('Abstand zwischen Hinweisen'),
        CountStepper(
          label: 'Abstand zwischen Hinweisen',
          count: prefs.signsRest,
          min: 7,
          max: 30,
          text: (n) => '$n Tage',
          lessTip: 'Ein Tag weniger Abstand',
          moreTip: 'Ein Tag mehr Abstand',
          onChanged: (n) => _prefs(SettingsCompanion(signsRest: Value(n)), prefs.copyWith(signsRest: n)),
        ),
        if (counting > 0 && counting < prefs.signsNeed)
          _note(
            counting == 1
                ? 'Gerade reicht ein Zeichen für den Hinweis.'
                : 'Gerade reichen zwei Zeichen für den Hinweis.',
          ),
        if (_tries case final tries?)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(tries, style: type.bodyLarge),
          ),
      ],
    );
  }

  Future<void> _prefs(SettingsCompanion written, Setting next) async {
    final at = _at!;
    setState(() => _at = (prefs: next, elevated: at.elevated, own: at.own, signs: at.signs));
    final now = DateTime.now();
    final series = _prefsSeries;
    final before = series != null && now.difference(series.last).inSeconds < 6 ? series.before : at.prefs;
    _prefsSeries = (before: before, last: now);
    if (!await _write(() => db.savePrefs(written)) || !mounted) return;
    snack(
      context,
      'Geändert.',
      undo: _back(() async {
        _prefsSeries = null;
        await db.savePrefs(SettingsCompanion(signsNeed: Value(before.signsNeed), signsRest: Value(before.signsRest)));
        if (mounted) await _load();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    final soft = Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    const wide = EdgeInsets.only(top: 28, bottom: 8);

    return Scaffold(
      appBar: AppBar(title: const Text(signsHeading)),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24) + sideInset(context),
        children: [
          Text(
            'Kriegich sieht nur, was du einträgst. Kommt kein Hinweis, heißt das nicht, dass alles gut ist.',
            style: soft,
          ),
          if (_failed && at == null)
            LoadFailed(padding: const EdgeInsets.only(top: 20), onRetry: _load)
          else if (at != null) ...[
            const Heading(signHeading, padding: wide),
            for (final e in at.own) _own(at, e),
            for (final s in at.signs)
              if (s.kind != SignKind.own) _measured(at, s),
            const SizedBox(height: 6),
            AddChips(
              names: [
                withdrawal,
                for (final kind in measuredKinds) chipOf(kind),
                if (at.elevated) chipOf(SignKind.elevated),
                brooding,
              ],
              have: [
                for (final e in at.own) e.body,
                for (final s in at.signs)
                  if (s.kind != SignKind.own) nameOf(s),
              ],
              onAdd: _take,
            ),
            const SizedBox(height: 8),
            AddName(
              what: 'Eigenes',
              spoken: 'Eigenes Zeichen',
              hint: 'In deinen Worten',
              ideas: const [],
              have: const [],
              maxLength: 80,
              extra: NotRead(db),
              onAdd: (body) async {
                _dropUndo();
                await db.addOwnSign(body, ask: false, today: await db.today());
              },
            ),
            if (at.signs.isNotEmpty) ...[const Heading('Wann ein Hinweis kommt', padding: wide), _when(at)],
            const Heading('Das hilft mir dann', padding: wide),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: () =>
                    Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MyPlanEditScreen(db: db))),
                icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                label: const Text('Aufschreiben'),
              ),
            ),
          ],
        ],
      ),
      bottomNavigationBar: HelpBar(onPressed: () => openHotlines(context, db: db)),
    );
  }
}
