import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/ideas.dart';
import '../../src/rust/api/ideas.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import '../therapy/name_list.dart';
import 'ideas.dart';

Future<T?> _open<T>(BuildContext context, Widget sheet) => showModalBottomSheet<T>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => sheet,
);

// ein Tipp auf einen Vorschlag trägt sofort ein, das Sheet bleibt für weitere offen
Future<void> showIdeaAdder(BuildContext context, AppDb db, IdeaStand stand) async {
  final made = <({String id, String title})>[];
  var failed = false;
  await _open<void>(
    context,
    StatefulBuilder(
      builder: (sheet, setState) => FormSheet(
        failed: failed,
        foot: FilledButton.icon(
          onPressed: () => Navigator.pop(sheet),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          icon: Icon(Icons.check_rounded, size: iconSize(sheet)),
          label: const Text('Fertig'),
        ),
        children: [
          Semantics(header: true, child: Text('Neue Ideen', style: Theme.of(sheet).textTheme.headlineSmall)),
          const SizedBox(height: 16),
          IdeaAdder(
            have: [for (final i in stand.ideas) i.title],
            activities: stand.activities,
            onAdd: (draft) async {
              try {
                made.add((id: await db.saveIdea(ideaRow(draft)), title: draft.title));
                failed = false;
              } catch (_) {
                failed = true;
                rethrow;
              } finally {
                if (sheet.mounted) setState(() {});
              }
            },
          ),
        ],
      ),
    ),
  );
  if (!context.mounted) return;
  // der Hinweis stand schon im Sheet
  if (failed) ScaffoldMessenger.of(context).hideCurrentSnackBar();
  if (made.isEmpty) return;
  snack(
    context,
    made.length == 1 ? 'Eingetragen: ${made.single.title}' : '${made.length} Ideen eingetragen',
    undo: () => db.deleteIdeas([for (final m in made) m.id]),
  );
}

// erst die Art, dann Vorschläge dazu und ein eigenes Feld
class IdeaAdder extends StatefulWidget {
  const IdeaAdder({super.key, required this.have, required this.activities, required this.onAdd});

  final List<String> have;
  final List<String> activities;
  final Future<void> Function(Draft draft) onAdd;

  @override
  State<IdeaAdder> createState() => _IdeaAdderState();
}

class _IdeaAdderState extends State<IdeaAdder> {
  IdeaKind _kind = IdeaKind.watch;
  // im Sheet kommt der neue Stand nicht von außen
  final _added = <String>[];

  String? _twin;

  Future<void> _add(Draft draft) async {
    final twin = [...widget.have, ..._added].where((t) => sameIdea(t, draft.title)).firstOrNull;
    setState(() => _twin = twin);
    if (twin != null) return;
    await widget.onAdd(draft);
    if (mounted) setState(() => _added.add(draft.title));
  }

  @override
  void didUpdateWidget(IdeaAdder old) {
    super.didUpdateWidget(old);
    // nach „Rückgängig“ soll der Vorschlag wieder frei sein
    if (old.have.length > widget.have.length) _added.clear();
  }

  @override
  Widget build(BuildContext context) {
    final templates = [
      for (final t in ideaTemplates)
        if (t.kind == _kind) t,
    ];
    final own = [
      if (_kind == IdeaKind.hobby)
        for (final a in widget.activities)
          if (!ideaTemplates.any((t) => sameIdea(t.title, a))) a,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final MapEntry(key: kind, value: label) in kindLabels.entries)
              PickChip(
                label,
                selected: _kind == kind,
                onSelected: (_) => setState(() {
                  _kind = kind;
                  _twin = null;
                }),
              ),
          ],
        ),
        const SizedBox(height: 20),
        AddChips(
          key: ValueKey(_kind),
          names: [for (final t in templates) t.title, ...own],
          have: [...widget.have, ..._added],
          onAdd: (title) => _add(templates.where((t) => t.title == title).firstOrNull ?? ownIdea(_kind, title)),
        ),
        const SizedBox(height: 12),
        AddName(
          key: ValueKey('eigene $_kind'),
          what: 'Eigene Idee',
          spoken: 'Eigene Idee eintragen',
          hint: switch (_kind) {
            IdeaKind.watch => 'Titel',
            IdeaKind.play => 'Welches Spiel?',
            IdeaKind.place => 'Wohin?',
            IdeaKind.people => 'Was mit wem?',
            IdeaKind.hobby => 'Was machst du gern?',
          },
          ideas: const [],
          have: const [],
          maxLength: 80,
          onAdd: (title) => _add(ownIdea(_kind, title)),
        ),
        if (_twin case final twin?)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Semantics(
              liveRegion: true,
              child: Text('$twin gibt es schon.', style: Theme.of(context).textTheme.bodyLarge),
            ),
          ),
      ],
    );
  }
}

typedef _Saved = ({String text, Future<void> Function() undo});

Future<void> showIdeaSheet(BuildContext context, AppDb db, Idea idea) async {
  final saved = await _open<_Saved>(context, IdeaSheet(db: db, idea: idea));
  if (saved != null && context.mounted) snack(context, saved.text, undo: saved.undo);
}

class IdeaSheet extends StatefulWidget {
  const IdeaSheet({super.key, required this.db, required this.idea});

  final AppDb db;
  final Idea idea;

  @override
  State<IdeaSheet> createState() => _IdeaSheetState();
}

class _IdeaSheetState extends State<IdeaSheet> {
  late final _title = TextEditingController(text: widget.idea.title);
  late Idea _idea = widget.idea;
  bool _busy = false;
  bool _failed = false;
  // der zweite Tipp auf die Zeile davor träfe sonst „Speichern“ oder „Löschen“
  bool _settling = true;
  late final Timer _settled;

  AppDb get db => widget.db;

  Idea get _edited => _idea.copyWith(title: _title.text.trim());

  @override
  void initState() {
    super.initState();
    _settled = Timer(const Duration(milliseconds: 400), () => _settling = false);
    _title.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _settled.cancel();
    _title.dispose();
    super.dispose();
  }

  Future<void> _finish(Future<_Saved> Function() write) async {
    if (_busy || _settling) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final saved = await write();
      if (mounted) closeRoute(context, saved);
    } catch (e) {
      logCause('Idee nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  Future<void> _save() => _finish(() async {
    final idea = _edited;
    await db.saveIdea(idea.toCompanion(false));
    return (text: 'Geändert: ${idea.title}', undo: () async => await db.saveIdea(widget.idea.toCompanion(false)));
  });

  Future<void> _delete() => _finish(() async {
    await db.deleteIdeas([widget.idea.id]);
    return (text: 'Gelöscht: ${widget.idea.title}', undo: () => db.deleteIdeas([widget.idea.id], deleted: false));
  });

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    Widget row<T>(Map<T, String> labels, T at, Idea Function(T) pick) => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final MapEntry(:key, value: label) in labels.entries)
          PickChip(label, selected: key == at, onSelected: (_) => setState(() => _idea = pick(key))),
      ],
    );
    Widget toggle(String label, bool on, Idea Function(bool) flip) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: on,
      onChanged: (on) => setState(() => _idea = flip(on)),
      title: Text(label, style: type.titleMedium),
    );
    return FormSheet(
      changed: _edited != widget.idea,
      busy: _busy,
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: _title.text.trim().isEmpty || _busy ? null : _save,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Speichern'),
      ),
      children: [
        Semantics(header: true, child: Text('Idee ändern', style: type.headlineSmall)),
        const SizedBox(height: 16),
        Semantics(
          label: 'Name der Idee',
          child: TextField(
            controller: _title,
            maxLength: 80,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(hintText: 'Ein Wort reicht', counterText: ''),
          ),
        ),
        const Heading('Was ist es?'),
        row(kindLabels, _idea.kind, (kind) => _idea.copyWith(kind: kind)),
        const Heading('Wie viel Kraft braucht es?'),
        row({for (final (i, l) in energyLabels.indexed) i + 1: l}, _idea.energy, (n) => _idea.copyWith(energy: n)),
        const Heading('Wie lange dauert es?'),
        row(spanLabels.asMap(), _idea.span, (n) => _idea.copyWith(span: n)),
        const Heading('Was kostet es?'),
        row(const {0: 'nichts', 1: 'wenig', 2: 'mehr'}, _idea.cost, (n) => _idea.copyWith(cost: n)),
        const SizedBox(height: 12),
        toggle('Nur wenn es trocken ist', _idea.dry, (on) => _idea.copyWith(dry: on)),
        toggle('Nur mit anderen', _idea.company, (on) => _idea.copyWith(company: on)),
        if (_idea.kind == IdeaKind.watch)
          toggle('Auch ein zweites Mal vorschlagen', _idea.again, (on) => _idea.copyWith(again: on)),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _busy ? null : _delete,
            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
            icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
            label: const Text('Löschen'),
          ),
        ),
      ],
    );
  }
}
