import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../sync/store.dart' show SyncPhase;
import '../../theme.dart';
import '../../update/update_run.dart';
import '../account/connect_screen.dart';
import '../account/server_scope.dart';
import '../restore/restore_screen.dart';
import '../restore/restorer.dart';
import '../tasks/labels.dart';
import '../tasks/task_sym.dart';
import '../tasks/templates.dart';
import 'track.dart';

const _suggested = [
  'Etwas essen',
  'Zähne putzen',
  '10 Minuten rausgehen',
  'Lüften',
  'Wasser trinken',
  'Wäsche waschen',
];

class Onboarding extends StatefulWidget {
  const Onboarding({super.key, required this.db, this.restorer, this.updates});

  final AppDb db;
  final Restorer? restorer;
  final UpdateRun? updates;

  @override
  State<Onboarding> createState() => _OnboardingState();
}

Future<void> startWith(AppDb db, Iterable<Template> picked, int goal, String day) => db.transaction(() async {
  for (final t in picked) {
    await t.addTo(db, day);
  }
  await db.setGoal(goal, day);
  // alles davon lässt sich unter „Bereiche“ einschalten
  await db.savePrefs(
    const SettingsCompanion(
      onboarded: Value(true),
      moodOn: Value(false),
      signsOn: Value(false),
      sleepOn: Value(false),
      sleepPlanOn: Value(false),
      healthOn: Value(false),
      pulseOn: Value(false),
    ),
  );
});

class _OnboardingState extends State<Onboarding> {
  List<Template> _offer = [];
  final _picked = <Template>{};
  var _goal = 1;
  bool _busy = false;
  // dann steht auf dem Server schon, was hier steht
  var _synced = false;
  late final _link = ServerScope.maybeOf(context)?.link;

  @override
  void initState() {
    super.initState();
    _readSync();
    loadTemplates().then((groups) {
      final all = {
        for (final g in groups)
          for (final t in g.templates) t.title: t,
      };
      if (mounted) setState(() => _offer = [for (final title in _suggested) ?all[title]]);
    });
  }

  Future<void> _finish() async {
    setState(() => _busy = true);
    try {
      await startWith(widget.db, _offer.where(_picked.contains), _goal, await widget.db.today());
    } catch (e) {
      logCause('Start nicht gespeichert', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Future<void> _readSync() async {
    final state = await _link?.syncer.store.state();
    if (mounted && state != null) setState(() => _synced = state.phase == SyncPhase.active);
  }

  Future<void> _fetch() async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const ConnectScreen(fetching: true)));
    await _readSync();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final sides = sideInset(context);
    final n = _picked.length;

    return Scaffold(
      body: SafeArea(
        bottom: false,
        left: false,
        right: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 16) + sides,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const ExcludeSemantics(
                    child: Cover(
                      apricot,
                      size: 72,
                      child: Padding(
                        padding: EdgeInsets.all(9),
                        child: Text(
                          'Kriegich',
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: onCover),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Semantics(header: true, child: Text('Fang klein an.', style: type.headlineSmall)),
                  const SizedBox(height: 4),
                  Text(
                    'Such dir zwei oder drei Sachen aus. Alles andere kannst du später anlegen.',
                    style: type.bodyLarge!.copyWith(color: p.inkSoft),
                  ),
                  if (widget.restorer case final restorer?) ...[
                    const SizedBox(height: 16),
                    Text(
                      'Du hattest Kriegich schon? Dann hol dir deine Einträge zurück.',
                      style: type.bodyLarge!.copyWith(color: p.inkSoft),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        if (_link != null && !_synced)
                          OutlinedButton.icon(
                            onPressed: _busy ? null : _fetch,
                            icon: Icon(Icons.cloud_download_rounded, size: iconSize(context)),
                            label: const Text('Vom Server holen'),
                          ),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : () => openRestore(context, restorer, updates: widget.updates),
                          icon: Icon(Icons.settings_backup_restore_rounded, size: iconSize(context)),
                          label: const Text('Sicherung einspielen'),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            for (final t in _offer)
              // ein TalkBack-Stopp pro Vorlage: Zeile und Ring tun dasselbe
              MergeSemantics(
                key: ValueKey(t.title),
                child: Semantics(
                  checked: _picked.contains(t),
                  child: TrackRow(
                    area: t.area,
                    sym: taskSym(t.title),
                    title: t.title,
                    meta: [
                      repeatLabel(t.rule),
                      if (t.steps.isNotEmpty) '${t.steps.length} kleine Schritte',
                    ].join(' · '),
                    onTap: () => _toggle(t),
                    trailing: ExcludeSemantics(
                      child: CheckRing(done: _picked.contains(t), label: t.title, onTap: () => _toggle(t)),
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text('Tagesziel', style: type.labelMedium!.copyWith(color: p.inkSoft)),
                  ),
                  const SizedBox(height: 4),
                  Text('Ein Tag zählt als geschafft ab', style: type.bodyLarge),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final g in [1, 2, 3])
                        ChoiceChip(
                          label: Text(g == 1 ? '1 Aufgabe' : '$g Aufgaben'),
                          selected: _goal == g,
                          onSelected: (_) => setState(() => _goal = g),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        left: false,
        right: false,
        minimum: const EdgeInsets.fromLTRB(20, 8, 20, 16),
        child: Padding(
          padding: sides,
          child: FilledButton.icon(
            onPressed: _busy ? null : _finish,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
            label: Text(switch (n) {
              0 => 'Ohne Vorlage starten',
              1 => 'Mit 1 Aufgabe starten',
              _ => 'Mit $n Aufgaben starten',
            }),
          ),
        ),
      ),
    );
  }

  void _toggle(Template t) => setState(() => _picked.contains(t) ? _picked.remove(t) : _picked.add(t));
}
