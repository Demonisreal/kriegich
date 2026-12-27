import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/late.dart' show inLast24H;
import '../../src/rust/api/motivation.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../help/help_screen.dart';
import '../history/form_sheet.dart';
import '../history/scale_part.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../tasks/count_stepper.dart';
import '../tasks/labels.dart';
import '../today/today.dart';
import '../today/track.dart';
import 'med_editor_screen.dart';

// nur Eingetragenes nennen, nie einen Rat, eine Menge oder eine nächste Zeit

const needHeading = 'Bei Bedarf';
const _overTitle = 'Damit liegst du über der Menge, die du eingetragen hast.';
const _unknownTitle =
    'Bei einer Einnahme fehlt die Stückzahl. Ob du über deiner eingetragenen Menge liegst, ist unklar.';
const _overText =
    'Zu viel genommen? Ruf den Giftnotruf an, bei Beschwerden sofort 112. '
    'Bei Fragen hilft deine Praxis oder Apotheke.';
// „Versuch es noch mal“ läse sich wie „nimm noch eine“
const _undoFailed = 'Das Zurücknehmen hat nicht geklappt. Tipp noch mal auf „Rückgängig“.';
const _notEntered = 'Das Eintragen hat nicht geklappt. Tipp noch mal auf den Knopf.';

String limitText(double max) => 'Deine eingetragene Grenze: ${pieceText(max)}.';

String leftText(double? left) => switch (left) {
  null => 'Bei einer Einnahme fehlt die Stückzahl, darum steht hier kein Rest.',
  <= 0 => 'Laut Zählung ist nichts mehr da.',
  _ => 'Laut Zählung noch ${pieceText(left)} in der Packung.',
};

String _clockOf(DateTime at) => clock(at.hour * 60 + at.minute);

// Kalendertag, nicht App-Tag: um 01:00 Uhr war 22:00 Uhr gestern
String takenWhen(DateTime at, DateTime now) {
  final t = at.toLocal();
  return '${_dayWord(t, now)}, ${_clockOf(t)}\u00a0Uhr';
}

String _dayWord(DateTime t, DateTime now) {
  final today = now.toLocal();
  final days = DateTime.utc(today.year, today.month, today.day).difference(DateTime.utc(t.year, t.month, t.day)).inDays;
  return switch (days) {
    0 => 'heute',
    1 => 'gestern',
    _ => 'am ${dayAndMonth(t.toIso8601String().substring(0, 10))}${t.year == today.year ? '' : ' ${t.year}'}',
  };
}

const noClock = 'Uhrzeit nicht bekannt';

String _lateWhen(String day, DateTime now) => '${_dayWord(DateTime.parse(day), now)}, $noClock';

String amountText(double n) => n > 0 ? pieceText(n) : 'eine Einnahme ohne Stückzahl';

String intakeText(IntakeRow t, DateTime now) =>
    '${amountText(t.amount)}, ${t.timeKnown ? takenWhen(t.takenAt, now) : _lateWhen(t.localDay, now)}';

String laterText(List<DateTime> times, DateTime now) =>
    '${times.length == 1 ? 'Eine Einnahme steht' : '${times.length} Einnahmen stehen'} mit späterer Uhrzeit da: '
    '${times.map((t) => takenWhen(t, now)).join(' und ')}.';

// der erste Eintrag der Kette, bei allen Nachfolgern derselbe
String rootOf(Med m, Map<String, Med> meds) {
  var first = m;
  while (first.restartOf != null) {
    first = meds[first.restartOf]!;
  }
  return first.id;
}

class Needed {
  const Needed(this.med, this.lines, {required this.erasable});

  final Med med;
  final List<String> lines;
  // „Eintrag löschen“ hätte etwas zu zeigen
  final bool erasable;
}

Future<List<Needed>> loadNeeded(AppDb db, List<MedFacts> facts, DateTime now) async {
  final meds = {for (final m in await db.select(db.meds).get()) m.id: m};
  final live = [
    for (final m in meds.values)
      if (m.asNeeded && m.deletedAt == null) m,
  ]..sort((a, b) => a.id.compareTo(b.id));
  if (live.isEmpty) return const [];

  final nowMs = now.millisecondsSinceEpoch;
  final yesterday = daysBefore(DateTime(now.year, now.month, now.day, 12).toIso8601String().substring(0, 10), 1);
  final changes = await db.doseChangesBetween(yesterday, '9999');
  final byId = {for (final f in facts) f.id: f};
  String root(Med m) => rootOf(m, meds);

  // dieselben 24 Stunden wie in Rust
  List<Intake> recent(Med m) => [
    for (final t in byId[m.id]!.intakes)
      if (inLast24H(intake: t, nowMs: nowMs)) t,
  ]..sort((a, b) => a.takenAtMs.compareTo(b.takenAtMs));

  List<DateTime> later(Med m) => [
    for (final t in byId[m.id]!.intakes)
      if (t.takenAtMs > nowMs) DateTime.fromMillisecondsSinceEpoch(t.takenAtMs),
  ]..sort();

  final cards = <Needed>[];
  for (final m in live) {
    final card = (await asNeeded(meds: facts, medId: m.id, nowMs: nowMs))!;
    final chain = [
      for (final other in meds.values)
        if (root(other) == root(m)) other,
    ];
    final oldStrength =
        changes.any((c) => c.fromDose != c.toDose && chain.any((o) => o.id == c.medId)) ||
        chain.any((o) => o.dose != m.dose && recent(o).isNotEmpty);
    final ahead = [for (final o in chain) ...later(o)]..sort();
    final last = switch (card) {
      AsNeeded(:final lastMs?) => takenWhen(DateTime.fromMillisecondsSinceEpoch(lastMs), now),
      AsNeeded(:final lastDay?) => _lateWhen(lastDay, now),
      _ => null,
    };
    String when(Intake t) =>
        t.spanMs == null ? takenWhen(DateTime.fromMillisecondsSinceEpoch(t.takenAtMs), now) : _lateWhen(t.day, now);
    String plain(Med med) => med.name.trim().toLowerCase();

    cards.add(
      Needed(m, [
        if (last != null) ...[
          'Zuletzt eingetragen: $last',
          switch (card.pieces) {
            null => 'In den letzten 24 Stunden fehlt bei einer Einnahme die Stückzahl, darum steht hier keine Summe.',
            0 => 'Eingetragen in den letzten 24 Stunden: nichts.',
            final sum => 'Eingetragen in den letzten 24 Stunden: ${pieceText(sum)}.',
          },
          if (oldStrength && card.pieces != 0) 'Darin können Stücke mit der alten Stärke sein.',
        ] else if (ahead.isEmpty)
          'Hier ist noch nichts eingetragen.'
        else
          'Eingetragen in den letzten 24 Stunden: nichts.',
        if (ahead.isNotEmpty)
          '${laterText(ahead, now)} ${ahead.length == 1 ? 'Sie fehlt' : 'Sie fehlen'} in der Summe.',
        if (card.reached ?? false)
          'Deine eingetragene Grenze ist erreicht.'
        else if (m.maxIn24h case final max?)
          limitText(max),
        for (final other in meds.values)
          if (plain(other) == plain(m) && !chain.contains(other))
            if ([...recent(other).map(when), ...later(other).map((t) => takenWhen(t, now))] case final times
                when times.isNotEmpty)
              'Unter dem ${other.deletedAt == null ? 'anderen' : 'alten'} Eintrag '
                  '${times.length == 1 ? 'steht noch eine Einnahme' : 'stehen noch Einnahmen'} von '
                  '${times.join(' und ')}.',
        'Zählt nur, was hier eingetragen ist. Andere Mittel mit demselben Wirkstoff zählen nicht mit.',
        if (byId[m.id]!.counts.isNotEmpty) leftText(await piecesLeft(med: byId[m.id]!, nowMs: nowMs)),
      ], erasable: last != null || ahead.isNotEmpty),
    );
  }
  return cards;
}

class NeededCard extends StatefulWidget {
  const NeededCard({
    super.key,
    required this.db,
    required this.needed,
    required this.now,
    required this.live,
    required this.onOpen,
  });

  final AppDb db;
  final Needed needed;
  final DateTime Function() now;
  final ValueListenable<Today?> live;
  final VoidCallback onOpen;

  @override
  State<NeededCard> createState() => _NeededCardState();
}

class _NeededCardState extends State<NeededCard> {
  final _taps = TapPause();
  var _busy = false;

  Med get med => widget.needed.med;

  Future<void> _once(Future<void> Function() then) async {
    if (_busy) return;
    _busy = true;
    try {
      await then();
    } finally {
      _busy = false;
    }
  }

  // wie auf „Heute“: ein Doppeltipp trägt nicht zwei ein
  Future<void> _take() => _once(() async {
    if (_taps.blocks('take', const Duration(seconds: 2))) return;
    if (!await _enter(med.perIntake)) _taps.free('take');
  });

  Future<void> _other() => _once(() async {
    final picked = await showModalBottomSheet<(DateTime, double)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => OtherIntakeSheet(med: med, now: widget.now),
    );
    if (picked case (final at, final amount) when mounted) await _enter(amount, chosen: at);
  });

  // ohne gewählte Zeit zählt der Moment, in dem Mika antwortet
  Future<bool> _enter(double amount, {DateTime? chosen}) async {
    final db = widget.db, now = widget.now, live = widget.live, med = this.med;
    // „Rückgängig“ steht noch da, wenn die Seite schon zu ist
    final root = Navigator.of(context).context;
    (String, DateTime)? entered;

    // Überschrift der Rückfrage, null heißt keine
    Future<String?> question(DateTime at) async {
      final fresh = await db.med(med.id);
      final over = await asNeededOver(
        meds: await db.medFacts(),
        medId: med.id,
        atMs: at.millisecondsSinceEpoch,
        amount: amount,
      );
      return switch (over) {
        true => _overTitle,
        null when fresh.maxIn24h != null => _unknownTitle,
        _ => null,
      };
    }

    Future<void> take(DateTime at) async => entered = (await db.takeAsNeeded(med.id, at, amount), at);
    String about(DateTime at) => '${pieceText(amount)}, ${takenWhen(at, now())}';

    try {
      final at = chosen ?? now();
      final title = await question(at);
      if (title == null) {
        await take(at);
      } else {
        if (!root.mounted) return false;
        await showDialog<void>(
          context: root,
          barrierDismissible: false,
          animationStyle: modalMotion(root),
          builder: (_) => _OverDialog(
            title: title,
            at: () => chosen ?? now(),
            about: about,
            onEnter: (at) async {
              final still = await question(at);
              await take(at);
              // liegt es inzwischen nicht mehr darüber, bleibt der Hinweis zum Giftnotruf trotzdem stehen
              return still ?? title;
            },
            onHelp: (dialog) => Navigator.push(
              dialog,
              MaterialPageRoute<void>(
                builder: (_) => HelpScreen(db: db, today: live),
              ),
            ),
          ),
        );
      }
    } catch (e) {
      logCause('Einnahme nicht eingetragen', e);
      if (root.mounted) snack(root, _notEntered);
      return false;
    }
    if (entered case (final id, final at)? when root.mounted) {
      snack(root, 'Eingetragen: ${about(at)}, ${med.name}', undo: () => _undo(root, db, id));
    }
    return entered != null;
  }

  Future<void> _erase() => _once(() async {
    final db = widget.db, now = widget.now;
    final root = Navigator.of(context).context;
    try {
      final rows = await db.erasableIntakes(med.id, now());
      if (!root.mounted) return;
      final picked = await showModalBottomSheet<(IntakeRow, Med)>(
        context: root,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        sheetAnimationStyle: modalMotion(root),
        builder: (_) => _EraseSheet(name: med.name, rows: rows, now: now()),
      );
      if (picked == null || !root.mounted) return;
      final (t, entry) = picked;
      final sure = await showDialog<bool>(
        context: root,
        animationStyle: modalMotion(root),
        builder: (_) => _EraseDialog(
          about: intakeText(t, now()),
          // so ein Eintrag ist hier immer schon abgelöst, sonst stünde keine Karte da
          slot: entry.asNeeded ? null : t.slotMin,
        ),
      );
      if (sure != true) return;
      final gone = await db.undoIntake(t.id);
      if (!root.mounted) return;
      if (!gone) return snack(root, 'Der Eintrag ist schon weg oder steht nach dem Umstellen woanders.');
      snack(root, 'Gelöscht: ${intakeText(t, now())}', undo: () => _restore(root, db, t.id));
    } catch (e) {
      logCause('Einnahme nicht gelöscht', e);
      if (root.mounted) snack(root, 'Das Löschen hat nicht geklappt. Tipp noch mal auf „Eintrag löschen“.');
    }
  });

  static Future<void> _restore(BuildContext root, AppDb db, String id) async {
    try {
      final back = await db.restoreIntake(id);
      if (!back && root.mounted) snack(root, 'Der Eintrag lässt sich nicht mehr zurückholen.');
    } catch (e) {
      logCause('Einnahme nicht zurückgeholt', e);
      if (root.mounted) snack(root, _undoFailed, undo: () => _restore(root, db, id));
    }
  }

  static Future<void> _undo(BuildContext root, AppDb db, String id) async {
    try {
      final gone = await db.undoIntake(id);
      if (!gone && root.mounted) {
        snack(
          root,
          'Rückgängig geht hier nicht mehr. Der Eintrag ist schon weg oder steht nach dem Umstellen woanders.',
        );
      }
    } catch (e) {
      logCause('Einnahme nicht zurückgenommen', e);
      if (root.mounted) snack(root, _undoFailed, undo: () => _undo(root, db, id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final about = [if (med.dose.isNotEmpty) med.dose, if (med.perIntake != 1) pieceText(med.perIntake)].join(' · ');

    return Panel(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MergeSemantics(
            child: Semantics(
              button: true,
              hint: 'Bearbeiten',
              child: InkWell(
                onTap: widget.onOpen,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 12, 6),
                  child: Row(
                    children: [
                      const ExcludeSemantics(child: AreaCover(Area.koerper, size: 52, sym: Sym.pill)),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(med.name, style: cardTitle(context)),
                            if (about.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(about, style: type.bodySmall!.copyWith(color: p.inkSoft)),
                            ],
                          ],
                        ),
                      ),
                      Icon(Icons.chevron_right_rounded, color: p.inkSoft),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final line in widget.needed.lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(line, style: type.bodyLarge),
                  ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: _take,
                      icon: Icon(Icons.check_rounded, size: iconSize(context)),
                      label: Text('Genommen', semanticsLabel: '${med.name} genommen'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _other,
                      icon: Icon(Icons.schedule_rounded, size: iconSize(context)),
                      label: Text('Andere Angabe', semanticsLabel: '${med.name}, andere Angabe'),
                    ),
                  ],
                ),
                if (widget.needed.erasable)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _erase,
                      // Symbol fluchtet mit den Texten der Karte
                      style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
                      icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
                      label: Text('Eintrag löschen', semanticsLabel: '${med.name}, Eintrag löschen'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OverDialog extends StatefulWidget {
  const _OverDialog({
    required this.title,
    required this.at,
    required this.about,
    required this.onEnter,
    required this.onHelp,
  });

  final String title;
  final DateTime Function() at;
  final String Function(DateTime) about;
  // trägt ein und gibt die Überschrift, die danach dasteht
  final Future<String> Function(DateTime) onEnter;
  final void Function(BuildContext) onHelp;

  @override
  State<_OverDialog> createState() => _OverDialogState();
}

class _OverDialogState extends State<_OverDialog> {
  late var _title = widget.title;
  late var _shown = widget.about(widget.at());
  late final Timer _clock;
  var _busy = false;
  var _entered = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    // liegt der Dialog offen da, steht sonst die Zeit vom ersten Tipp da
    _clock = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_busy || _entered) return;
      final now = widget.about(widget.at());
      if (now != _shown) setState(() => _shown = now);
    });
  }

  @override
  void dispose() {
    _clock.cancel();
    super.dispose();
  }

  Future<void> _enter() async {
    // ein Doppeltipp kommt noch vor dem Neuzeichnen
    if (_busy || _entered) return;
    final at = widget.at();
    setState(() => _busy = true);
    try {
      _title = await widget.onEnter(at);
      _shown = widget.about(at);
      _entered = true;
      _failed = false;
    } catch (e) {
      logCause('Einnahme nicht eingetragen', e);
      _failed = true;
    }
    _busy = false;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final size = iconSize(context);
    void close() => Navigator.pop(context);

    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: Text(_title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // der wichtigste Satz, nicht im Grau der übrigen Dialoge
            Text(_overText, style: TextStyle(color: p.ink)),
            const SizedBox(height: 12),
            Semantics(
              liveRegion: _entered,
              child: Text('${_entered ? 'Eingetragen' : 'Zum Eintragen'}: $_shown', style: TextStyle(color: p.ink)),
            ),
            if (_failed) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(_notEntered, style: TextStyle(color: p.ink)),
              ),
            ],
            const SizedBox(height: 20),
            // alle gleich, damit keine Antwort vorgewählt aussieht
            for (final (text, icon, onTap) in [
              if (!_entered) ...[
                ('Noch nicht genommen', Icon(Icons.close_rounded, size: size), _busy ? null : close),
                ('Schon genommen, eintragen', Icon(Icons.check_rounded, size: size), _busy ? null : _enter),
              ],
              (
                'Hilfe',
                Symbol(Sym.help, size: size, ink: p.ink, spark: p.chip),
                _busy ? null : () => widget.onHelp(context),
              ),
              if (_entered) ('Schließen', Icon(Icons.close_rounded, size: size), close),
            ])
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(onPressed: onTap, icon: icon, label: Text(text)),
              ),
          ],
        ),
      ),
    );
  }
}

class _EraseSheet extends StatefulWidget {
  const _EraseSheet({required this.name, required this.rows, required this.now});

  final String name;
  final List<(IntakeRow, Med)> rows;
  final DateTime now;

  @override
  State<_EraseSheet> createState() => _EraseSheetState();
}

class _EraseSheetState extends State<_EraseSheet> {
  var _done = false;

  void _pick((IntakeRow, Med) row) {
    // ein zweiter Tipp schlösse sonst auch die Seite darunter
    if (_done) return;
    _done = true;
    Navigator.pop(context, row);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text('Welcher Eintrag ist falsch?', style: type.headlineSmall)),
            const SizedBox(height: 4),
            Text(widget.name, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
            const SizedBox(height: 16),
            for (final row in widget.rows)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: OutlinedButton.icon(
                  onPressed: () => _pick(row),
                  style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft),
                  icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
                  label: Text(intakeText(row.$1, widget.now)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _EraseDialog extends StatelessWidget {
  const _EraseDialog({required this.about, required this.slot});

  final String about;
  // die feste Zeit, zu der sie vor dem Umstellen gehörte
  final int? slot;

  @override
  Widget build(BuildContext context) {
    final ink = TextStyle(color: Palette.of(context).ink);
    final size = iconSize(context);
    return AlertDialog(
      title: const Text('Diesen Eintrag löschen?'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(about, style: ink),
          const SizedBox(height: 12),
          Text(
            'Lösch ihn nur, wenn er falsch ist. Danach zählt er nirgends mehr mit. '
            'Stimmt nur die Zeit oder die Menge nicht, trag ihn danach unter „Andere Angabe“ neu ein.',
            style: ink,
          ),
          if (slot case final min?) ...[
            const SizedBox(height: 12),
            Text(
              'Sie gehört zur festen Zeit ${min == wakeSlot ? '„Nach dem Aufwachen“' : '${clock(min)}\u00a0Uhr'} '
              'von vor dem Umstellen. Auf „Heute“ steht sie danach nicht wieder offen. An dem Tag zählt sie nicht mehr '
              'als genommen, auch nicht für dein Tagesziel.',
              style: ink,
            ),
          ],
          const SizedBox(height: 20),
          for (final (text, icon, erase) in const [
            ('Nicht löschen', Icons.close_rounded, false),
            ('Löschen', Icons.delete_outline_rounded, true),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton.icon(
                onPressed: () => Navigator.pop(context, erase),
                icon: Icon(icon, size: size),
                label: Text(text),
              ),
            ),
        ],
      ),
    );
  }
}

class OtherIntakeSheet extends StatefulWidget {
  const OtherIntakeSheet({super.key, required this.med, required this.now});

  final Med med;
  final DateTime Function() now;

  @override
  State<OtherIntakeSheet> createState() => _OtherIntakeSheetState();
}

class _OtherIntakeSheetState extends State<OtherIntakeSheet> {
  late final _opened = widget.now();
  late final When _start = (yesterday: false, time: TimeOfDay.fromDateTime(_opened));
  late var _day = DateUtils.dateOnly(_opened);
  late var _when = _start;
  final _taps = TapPause();
  late var _halves = (widget.med.perIntake * 2).round();
  var _newDay = false;
  var _done = false;

  // bis Mitternacht, sonst machte whenAt aus einer späteren Uhrzeit stumm „jetzt“
  DateTime _dayEnd(DateTime now) => DateTime(now.year, now.month, now.day, 23, 59);

  // unverändert zählt der Moment selbst, im Oktober gibt es 02:30 zweimal
  DateTime _at(DateTime now) =>
      _when == _start && DateUtils.isSameDay(now, _opened) ? _opened : whenAt(_dayEnd(now), _when);

  void _enter() {
    // ein zweiter Tipp schlösse sonst auch die Seite darunter oder überspränge den Hinweis auf den neuen Tag
    if (_done || _taps.blocks('enter')) return;
    final now = widget.now();
    final at = _at(now);
    final today = DateUtils.dateOnly(now);
    if (today != _day) {
      // „Heute“ meint jetzt einen anderen Tag, als Mika gelesen hat
      return setState(() {
        _day = today;
        _newDay = true;
      });
    }
    if (at.isAfter(now)) return setState(() {});
    _done = true;
    Navigator.pop(context, (at, _halves / 2));
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final now = widget.now();
    final at = _at(now);
    final early = at.isAfter(now);

    return FormSheet(
      foot: FilledButton.icon(
        onPressed: early ? null : _enter,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.edit_rounded, size: iconSize(context)),
        label: const Text('Eintragen'),
      ),
      children: [
        Semantics(header: true, child: Text('Andere Angabe', style: type.headlineSmall)),
        const SizedBox(height: 4),
        Text(widget.med.name, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
        const Heading('Wann'),
        WhenRow(now: _dayEnd(now), when: _when, onChanged: (w) => setState(() => _when = w)),
        if (_newDay)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(
                'Ein neuer Tag hat begonnen. „Heute“ und „Gestern“ gelten ab jetzt. Prüf Tag und Uhrzeit.',
                style: type.titleMedium,
              ),
            ),
          ),
        if (early)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: Text(
                '${_clockOf(at)}\u00a0Uhr kommt heute erst noch. War es gestern, tipp „Gestern“ an.',
                style: type.bodyLarge,
              ),
            ),
          ),
        const Heading('Wie viel'),
        CountStepper(
          label: 'Eingenommen',
          count: _halves,
          min: 1,
          max: 20,
          text: (n) => '${pieces(n / 2)} Stück',
          lessTip: 'Ein halbes weniger',
          moreTip: 'Ein halbes mehr',
          onChanged: (n) => setState(() => _halves = n),
        ),
      ],
    );
  }
}
