import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/learn.dart';
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../today/today.dart';
import 'earlier_screen.dart';
import 'morsel_text.dart';
import 'packs.dart';

const learnHeading = 'Etwas Neues';
const learnOff = 'Aus heißt: kein kleines Stück zum Lesen. Was du gelesen hast, bleibt gespeichert.';

bool _quiet(Today? today) => today?.standing?.quietToday ?? false;

Future<Learning> _learning(AppDb db, String day, {required bool quiet}) async {
  await db.freshenPacks();
  final moods = await db.moodsBetween(daysBefore(day, 1), day);
  // heute, sonst gestern
  return db.learning(day, drive: moods.reversed.map((m) => m.drive).nonNulls.firstOrNull, quiet: quiet);
}

// für die Kachel unter „Mehr“
Future<({String text, bool due})> learnStatus(AppDb db, String day, Today? today) async {
  if (!(await db.prefs()).learnOn) return (text: 'Aus', due: false);
  final now = await _learning(db, day, quiet: _quiet(today));
  return (
    text: switch (now) {
      (read: true, topic: _, morsel: _, short: _, more: _) => 'Gelesen',
      (morsel: final morsel?, topic: _, short: _, read: _, more: _) => 'Heute: ${morsel.title}',
      (more: true, topic: _, morsel: _, short: _, read: _) => 'Heute nichts Neues',
      _ => 'Such dir ein Thema',
    },
    due: false,
  );
}

class LearnScreen extends StatefulWidget {
  const LearnScreen({super.key, required this.db, required this.live});

  final AppDb db;
  final ValueListenable<Today?> live;

  @override
  State<LearnScreen> createState() => _LearnScreenState();
}

class _LearnScreenState extends State<LearnScreen> {
  Learning? _now;
  var _on = true;
  // davon ist alles gelesen
  Set<String> _spent = const {};
  var _any = false;
  var _failed = false;
  var _busy = false;
  // der ruhige Tag, an dem „Trotzdem lesen“ galt
  String? _anyway;
  String? _whole;
  var _loads = 0;
  late final StreamSubscription<void> _entries;
  late final StreamSubscription<void> _changes;
  late final AppLifecycleListener _life;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _entries = db.entries.listen((_) => _load());
    _changes = db.changes.listen((_) => _load());
    widget.live.addListener(_load);
    _life = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _entries.cancel();
    _changes.cancel();
    widget.live.removeListener(_load);
    _life.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final mine = ++_loads;
    try {
      final on = (await db.prefs()).learnOn;
      final day = await db.today();
      final now = await _learning(db, day, quiet: _quiet(widget.live.value) && _anyway != day);
      final spent = await db.spentTopics();
      final any = (await db.readMorsels()).isNotEmpty;
      if (!mounted || mine != _loads) return;
      setState(() {
        _on = on;
        _now = now;
        _spent = spent;
        _any = any;
        _failed = false;
      });
    } catch (e) {
      logCause('Etwas Neues nicht geladen', e);
      if (mounted && mine == _loads) setState(() => _failed = _now == null);
    }
  }

  Future<void> _do(Future<Future<void> Function()> Function() change, {String? said}) async {
    if (_busy) return;
    _busy = true;
    try {
      final undo = await change();
      if (said != null && mounted) snack(context, said, undo: undo);
    } catch (e) {
      logCause('Etwas Neues nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _turnOn(bool on) async {
    try {
      await db.savePrefs(SettingsCompanion(learnOn: Value(on)));
    } catch (e) {
      logCause('Schalter nicht gespeichert', e);
      if (mounted) snack(context, notSaved);
    }
  }

  Future<void> _start(LearnPack pack) => _do(() => db.startTopic(pack), said: 'Thema: ${pack.name}');

  Future<void> _switch() async {
    final pack = await showModalBottomSheet<LearnPack>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text('Was willst du wissen?', style: Theme.of(context).textTheme.headlineSmall),
              ),
              const SizedBox(height: 12),
              ..._topics(context, (pack) => Navigator.pop(context, pack)),
            ],
          ),
        ),
      ),
    );
    if (pack != null && pack.id != _now?.topic?.id) await _start(pack);
  }

  List<Widget> _topics(BuildContext context, void Function(LearnPack) onPick) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    return [
      for (final pack in learnPacks)
        Semantics(
          button: true,
          selected: pack.id == _now?.topic?.id,
          child: Panel(
            onTap: () => onPick(pack),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(pack.name, style: cardTitle(context)),
                      const SizedBox(height: 2),
                      Text(
                        _spent.contains(pack.id) ? 'Alles gelesen' : pack.line,
                        style: type.bodySmall!.copyWith(color: p.inkSoft),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(pack.id == _now?.topic?.id ? Icons.check_rounded : Icons.chevron_right_rounded, color: p.inkSoft),
              ],
            ),
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final now = _now;
    return SectionPage(
      title: learnHeading,
      photo: 'neues',
      line: switch (now) {
        null => null,
        _ when !_on => 'Aus',
        (topic: final topic?, morsel: _, short: _, read: _, more: _) => topic.name,
        _ => 'Ein kleines Stück am Tag',
      },
      children: [
        if (_failed) LoadFailed(onRetry: _load),
        if (now != null && !_on) AreaRow(name: learnHeading, off: learnOff, on: false, onChanged: _turnOn),
        if (now != null && _on) ..._body(context, now),
        if (_any && _on)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => EarlierMorsels(db: db))),
              icon: Icon(Icons.history_rounded, size: iconSize(context)),
              label: const Text('Früher gelesen'),
            ),
          ),
      ],
    );
  }

  List<Widget> _body(BuildContext context, Learning now) {
    final change = Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _switch,
        icon: Icon(Icons.swap_horiz_rounded, size: iconSize(context)),
        label: const Text('Thema wechseln'),
      ),
    );
    if (now.morsel case final morsel?) {
      return [
        if (now.read) SoftNote(now.more ? 'Für heute war es das. Morgen kommt das nächste.' : _over),
        _card(context, morsel, now),
        change,
      ];
    }
    if (now.topic != null && now.more) {
      return [
        const SoftNote('Heute nichts Neues. Es läuft dir nicht weg.'),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () async {
              _anyway = await db.today();
              await _load();
            },
            icon: Icon(Icons.menu_book_rounded, size: iconSize(context)),
            label: const Text('Trotzdem lesen'),
          ),
        ),
      ];
    }
    return [
      if (now.topic != null) SoftNote(_over),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Semantics(
          header: true,
          child: Text('Was willst du wissen?', style: Theme.of(context).textTheme.headlineSmall),
        ),
      ),
      if (now.topic == null) const SoftNote('Such dir eins aus. Wechseln geht jederzeit.'),
      ..._topics(context, _start),
    ];
  }

  String get _over => _spent.length == learnPacks.length
      ? 'Das war alles, was dabei ist. Unter „Früher gelesen“ kannst du nachlesen.'
      : 'Das war alles zu diesem Thema. Such dir das nächste.';

  Widget _card(BuildContext context, MorselRow morsel, Learning now) {
    final short = now.short && _whole != morsel.id;
    return Panel(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MorselText(morsel: morsel, short: short),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!now.read)
                FilledButton.icon(
                  onPressed: () => _do(() => db.readMorsel(morsel.id), said: 'Gelesen: ${morsel.title}'),
                  icon: Icon(Icons.check_rounded, size: iconSize(context)),
                  label: const Text('Gelesen'),
                ),
              if (short)
                OutlinedButton.icon(
                  onPressed: () => setState(() => _whole = morsel.id),
                  icon: Icon(Icons.unfold_more_rounded, size: iconSize(context)),
                  label: const Text('Ganz lesen'),
                ),
              TextButton.icon(
                onPressed: () => _do(() => db.flagMorsel(morsel.id), said: 'Kommt nicht wieder: ${morsel.title}'),
                icon: Icon(Icons.flag_outlined, size: iconSize(context)),
                label: const Text('Stimmt nicht'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
