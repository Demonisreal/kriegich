import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/therapy.dart' show Rated;
import '../../theme.dart';
import '../settings/area_row.dart';
import '../shell/section_card.dart';
import '../shell/section_page.dart';
import '../shell/suggestions.dart';
import '../therapy/ratings.dart';
import 'evening_check.dart' show MoodPills, moodWords;
import 'labels.dart';

// vorher beim Antippen, nachher oben oder im Abend-Check
class ActivitiesScreen extends StatefulWidget {
  const ActivitiesScreen({super.key, required this.db, this.start});

  final AppDb db;
  // Name des Vorschlags auf „Heute“, steht dann oben und ist aufgeklappt
  final String? start;

  @override
  State<ActivitiesScreen> createState() => _ActivitiesScreenState();
}

class _ActivitiesScreenState extends State<ActivitiesScreen> {
  final _name = TextEditingController();
  List<Activity>? _list;
  List<(ActivityRow, String)> _open = const [];
  // die Aktivität, unter der gerade „Wie geht es dir jetzt?“ steht
  String? _asking;
  var _adding = false;
  var _ratingsOn = false;
  // hier beantwortete bleiben stehen, damit sich danach noch bewerten lässt
  final _after = <String, int>{};
  final _ratings = <String, Rating>{};
  var _on = true;

  AppDb get db => widget.db;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final (prefs, list, open) = await db.transaction(
      () async => (await db.prefs(), await db.liveActivities(), await db.openActivities(await db.today())),
    );
    if (!mounted) return;
    setState(() {
      if (_list == null && widget.start != null) {
        _asking = list.where((a) => a.name == widget.start).firstOrNull?.id;
        // noch nicht angelegt, dann fehlt nur „Anlegen“
        if (_adding = _asking == null) _name.text = widget.start!;
      }
      _on = prefs.activitiesOn;
      _list = [
        for (final a in list)
          if (a.name == widget.start) a,
        for (final a in list)
          if (a.name != widget.start) a,
      ];
      _ratingsOn = prefs.ratingsOn;
      _open = [
        for (final o in _open)
          if (_after.containsKey(o.$1.id) && list.any((a) => a.id == o.$1.activityId)) o,
        ...open,
      ];
    });
  }

  Future<void> _switch(bool on) async {
    await db.savePrefs(SettingsCompanion(activitiesOn: Value(on)));
    await _load();
  }

  Future<void> _add() async {
    final name = _name.text.trim();
    if (name.isEmpty) return;
    _name.clear();
    setState(() => _adding = false);
    await _addIdea(name);
  }

  Future<void> _addIdea(String name) async {
    final id = await db.addActivity(name);
    if (name == widget.start) _asking = id;
    await _load();
  }

  Future<void> _start(Activity a, int before) async {
    // sofort zuklappen, sonst trägt ein zweiter Tipp die Aktivität doppelt ein
    if (_asking != a.id) return;
    setState(() => _asking = null);
    final id = await db.startActivity(a.id, before);
    await _load();
    if (mounted) snack(context, 'Eingetragen.', undo: () => db.deleteActivityRow(id).then((_) => _load()));
  }

  Future<void> _finish(ActivityRow row, int after) async {
    final before = _after[row.id];
    await db.setAfter(row.id, after);
    if (_ratingsOn) _after[row.id] = after;
    await _load();
    if (!mounted) return;
    snack(
      context,
      'Eingetragen.',
      undo: () async {
        await db.setAfter(row.id, before);
        before == null ? _after.remove(row.id) : _after[row.id] = before;
        await _load();
      },
    );
  }

  void _rate(ActivityRow row, Rating rating) {
    setState(() => _ratings[row.id] = rating);
    db.rate(Rated(logId: row.id), rating);
  }

  Future<void> _delete(Activity a) async {
    await db.deleteActivity(a.id);
    await _load();
    if (!mounted) return;
    snack(context, 'Gelöscht: ${a.name}', undo: () => db.deleteActivity(a.id, deleted: false).then((_) => _load()));
  }

  @override
  Widget build(BuildContext context) {
    final list = _list;
    final waiting = _open.where((o) => !_after.containsKey(o.$1.id)).length;

    return SectionPage(
      title: activitiesHeading,
      photo: 'aktivitaeten',
      line: switch (list?.length) {
        null => null,
        _ when !_on => 'Aus',
        _ when waiting == 1 => 'Eine Frage ist noch offen',
        _ when waiting > 1 => '$waiting Fragen sind noch offen',
        0 => 'Noch keine angelegt',
        1 => '1 Aktivität',
        final n => '$n Aktivitäten',
      },
      children: [
        if (list != null && !_on) AreaRow(name: activitiesHeading, off: activitiesOff, on: false, onChanged: _switch),
        if (list != null && _on) ...[
          Padding(padding: const EdgeInsets.only(top: 4, bottom: 14), child: _adding ? _field(list) : _addButton()),
          for (final (row, name) in _open) ...[
            Panel(
              due: !_after.containsKey(row.id),
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(afterQuestion(name), style: cardTitle(context)),
                  const SizedBox(height: 12),
                  MoodPills(
                    words: moodWords,
                    picked: _after[row.id],
                    onPick: (v) {
                      if (v != null) _finish(row, v);
                    },
                  ),
                ],
              ),
            ),
            if (_ratingsOn)
              Panel(
                padding: const EdgeInsets.fromLTRB(16, 2, 12, 2),
                child: RatingFold(
                  key: ValueKey('rate-${row.id}'),
                  name: name,
                  rating: _ratings[row.id] ?? (mastery: row.mastery, pleasure: row.pleasure),
                  onChanged: (r) => _rate(row, r),
                ),
              ),
          ],
          SoftNote(list.isEmpty ? noActivities : activitiesHint),
          for (final a in list)
            _Row(
              key: ValueKey(a.id),
              activity: a,
              asking: _asking == a.id,
              onTap: () => setState(() => _asking = _asking == a.id ? null : a.id),
              onPick: (v) => _start(a, v),
              onDelete: () => _delete(a),
            ),
        ],
      ],
    );
  }

  Widget _addButton() => Align(
    alignment: Alignment.centerLeft,
    child: FilledButton.icon(
      onPressed: () => setState(() => _adding = true),
      icon: Icon(Icons.add_rounded, size: iconSize(context)),
      label: const Text('Aktivität'),
    ),
  );

  Widget _field(List<Activity> list) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AddChips(names: activityIdeas, have: [for (final a in list) a.name], onAdd: _addIdea),
      const SizedBox(height: 12),
      Semantics(
        label: 'Neue Aktivität',
        child: TextField(
          controller: _name,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.done,
          decoration: const InputDecoration(hintText: 'Eigene Aktivität'),
          onSubmitted: (_) => _add(),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          ListenableBuilder(
            listenable: _name,
            builder: (context, _) => FilledButton.icon(
              onPressed: _name.text.trim().isEmpty ? null : _add,
              icon: Icon(Icons.add_rounded, size: iconSize(context)),
              label: const Text('Anlegen'),
            ),
          ),
          TextButton.icon(
            onPressed: () => _name.text.trim().isEmpty ? setState(() => _adding = false) : _add(),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: const Text('Fertig'),
          ),
        ],
      ),
    ],
  );
}

class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.activity,
    required this.asking,
    required this.onTap,
    required this.onPick,
    required this.onDelete,
  });

  final Activity activity;
  final bool asking;
  final VoidCallback onTap;
  final ValueChanged<int> onPick;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;

    return Panel(
      padding: const EdgeInsets.only(right: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  expanded: asking,
                  hint: asking ? null : 'vorher eintragen',
                  child: InkWell(
                    onTap: onTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 60),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
                        child: Row(
                          children: [
                            Expanded(child: Text(activity.name, style: cardTitle(context))),
                            Icon(asking ? Icons.expand_less_rounded : Icons.expand_more_rounded, color: p.inkSoft),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              IconButton(
                onPressed: onDelete,
                tooltip: '${activity.name} löschen',
                icon: Icon(Icons.close_rounded, color: p.inkSoft, size: 20),
              ),
            ],
          ),
          if (asking)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(nowQuestion, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                  const SizedBox(height: 8),
                  MoodPills(
                    words: moodWords,
                    picked: null,
                    onPick: (v) {
                      if (v != null) onPick(v);
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
