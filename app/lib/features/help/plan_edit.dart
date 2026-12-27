import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../therapy/name_list.dart';
import 'hotlines.dart';
import 'plan_screen.dart';

const _maxBody = 200;
const _lead = 'Am besten füllst du das mit deiner Therapie aus. Kriegich liest nicht mit und ruft niemanden an.';

// jeder Tipp ist gleich gespeichert, wie bei den Skills
class PlanEditScreen extends StatefulWidget {
  const PlanEditScreen({super.key, required this.db});

  final AppDb db;

  @override
  State<PlanEditScreen> createState() => _PlanEditScreenState();
}

class _PlanEditScreenState extends State<PlanEditScreen> {
  List<PlanItem>? _plan;
  List<String> _skills = const [];
  var _failed = false;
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
    try {
      final plan = await db.livePlanItems(PlanStage.crisis);
      final skills = (await db.prefs()).dbtOn ? await db.liveSkills() : const <Skill>[];
      if (!mounted) return;
      setState(() {
        _plan = plan;
        _skills = [for (final s in skills) s.name];
        _failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  // die Bearbeiten-Seite kann bei „Rückgängig“ schon zu sein, der Navigator bleibt
  Future<void> _try(NavigatorState nav, Future<void> Function() write) async {
    try {
      await write();
    } catch (_) {
      if (nav.mounted) snack(nav.context, notSaved);
    }
  }

  Future<void> _order(List<String> ids) async {
    // sofort umsortiert zeigen, sonst springt die Zeile beim Loslassen kurz zurück
    setState(() {
      final moved = {for (final e in _plan!) e.id: e};
      _plan = [
        for (final e in _plan!)
          if (!ids.contains(e.id)) e,
        for (final id in ids) moved[id]!,
      ];
    });
    await _try(Navigator.of(context), () => db.sortPlanItems(ids));
    // scheitert das Schreiben, meldet sich entries nicht
    await _load();
  }

  Future<void> _edit(PlanKind kind, [String? id]) async {
    final entry = id == null ? null : _plan!.firstWhere((e) => e.id == id);
    final gone = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => PlanEntrySheet(db: db, stage: PlanStage.crisis, kind: kind, entry: entry),
    );
    if (gone != true || !mounted) return;
    final nav = Navigator.of(context);
    snack(context, 'Gelöscht: ${entry!.body}', undo: () => _try(nav, () => db.restorePlanItem(entry.id)));
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final soft = Theme.of(context).textTheme.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);

    List<Widget> part(String heading, PlanKind kind, Widget add) {
      final own = [
        for (final e in plan!)
          if (e.kind == kind) e,
      ];
      return [
        Heading(heading, padding: const EdgeInsets.only(top: 28, bottom: 4)),
        NameList(
          names: [
            for (final e in own) (id: e.id, name: [e.body, ?e.phone].join('\n')),
          ],
          onOrder: _order,
          icon: Icons.edit_rounded,
          word: 'Ändern',
          tip: (name) => '${name.replaceAll('\n', ', ')} ändern',
          onButton: (id) => _edit(kind, id),
        ),
        const SizedBox(height: 8),
        add,
      ];
    }

    Widget adder(PlanKind kind, String what, String spoken, List<String> ideas) => AddName(
      key: ValueKey(kind),
      what: what,
      spoken: spoken,
      hint: 'In deinen Worten',
      ideas: ideas,
      have: [
        for (final e in plan!)
          if (e.kind == kind) e.body,
      ],
      maxLength: _maxBody,
      onAdd: (body) async {
        await db.savePlanItem(stage: PlanStage.crisis, kind: kind, body: body);
      },
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Plan bearbeiten')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Text(_lead, style: soft),
          if (_failed && plan == null)
            LoadFailed(padding: const EdgeInsets.only(top: 20), onRetry: _load)
          else if (plan != null) ...[
            ...part(signHeading, PlanKind.sign, adder(PlanKind.sign, 'Zeichen', 'Neues Zeichen', planSigns)),
            ...part(
              helpHeading,
              PlanKind.help,
              adder(PlanKind.help, 'Was hilft', 'Neuer Eintrag: Was hilft', [
                ...planHelp,
                for (final s in _skills)
                  if (!planHelp.any((h) => h.toLowerCase() == s.toLowerCase())) s,
              ]),
            ),
            ...part(
              personHeading,
              PlanKind.person,
              Align(
                alignment: Alignment.centerLeft,
                child: MarkedChip(
                  Icons.add_rounded,
                  'Person oder Stelle',
                  spoken: 'Neue Person oder Stelle',
                  onPressed: () => _edit(PlanKind.person),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// schließt mit true nach dem Löschen, mit false nach dem Speichern
class PlanEntrySheet extends StatefulWidget {
  const PlanEntrySheet({
    super.key,
    required this.db,
    required this.stage,
    required this.kind,
    this.entry,
    this.people = planPeople,
    this.note,
    this.onSave,
    this.onDelete,
  });

  final AppDb db;
  final PlanStage stage;
  final PlanKind kind;
  final PlanItem? entry;
  final List<String> people;
  // steht unter dem Feld
  final Widget? note;
  // schreibt selbst, wenn an dem Eintrag noch mehr hängt
  final Future<void> Function(String body)? onSave;
  final Future<void> Function()? onDelete;

  @override
  State<PlanEntrySheet> createState() => _PlanEntrySheetState();
}

class _PlanEntrySheetState extends State<PlanEntrySheet> {
  late final _body = TextEditingController(text: widget.entry?.body);
  late final _phone = TextEditingController(text: widget.entry?.phone);
  final _bodyFocus = FocusNode();
  var _busy = false;
  var _failed = false;
  // erst nach dem ersten Tipp auf „Speichern“ sagen, was fehlt
  var _tried = false;

  bool get _person => widget.kind == PlanKind.person;

  @override
  void initState() {
    super.initState();
    for (final field in [_body, _phone]) {
      field.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _body.dispose();
    _phone.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  void _save() {
    if (_body.text.trim().isEmpty) {
      setState(() => _tried = true);
      _bodyFocus.requestFocus();
      return;
    }
    _write(delete: false);
  }

  Future<void> _write({required bool delete}) async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (delete) {
        await (widget.onDelete?.call() ?? widget.db.deletePlanItem(widget.entry!.id));
      } else if (widget.onSave case final save?) {
        await save(_body.text);
      } else {
        await widget.db.savePlanItem(
          id: widget.entry?.id,
          stage: widget.stage,
          kind: widget.kind,
          body: _body.text,
          phone: _phone.text,
        );
      }
      if (mounted) closeRoute(context, delete);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final entry = widget.entry;
    final body = _body.text.trim();
    final phone = _phone.text.trim();
    final number = dialable(phone);

    return FormSheet(
      changed: body != (entry?.body ?? '') || phone != (entry?.phone ?? ''),
      busy: _busy,
      failed: _failed,
      foot: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_person && _tried && body.isEmpty) ...[
            Semantics(liveRegion: true, child: Text('Schreib noch dazu, wer das ist.', style: soft)),
            const SizedBox(height: 8),
          ],
          FilledButton.icon(
            onPressed: _busy || (body.isEmpty && !_person) ? null : _save,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.check_rounded, size: iconSize(context)),
            label: const Text('Speichern'),
          ),
        ],
      ),
      children: [
        Semantics(
          header: true,
          child: Text(_person ? 'Person oder Stelle' : 'Eintrag ändern', style: type.headlineSmall),
        ),
        if (_person) const Heading('Wer') else const SizedBox(height: 12),
        if (_person && entry == null) FillChips(names: widget.people, text: _body),
        Semantics(
          label: _person ? 'Wer' : 'Eintrag',
          child: TextField(
            controller: _body,
            focusNode: _bodyFocus,
            maxLength: _maxBody,
            maxLines: null,
            keyboardType: TextInputType.text,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(hintText: _person ? 'Name' : 'In deinen Worten', counterText: ''),
          ),
        ),
        if (_person) ...[
          const Heading('Nummer'),
          Semantics(
            label: 'Nummer',
            child: TextField(
              controller: _phone,
              maxLength: 40,
              keyboardType: TextInputType.phone,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                hintText: 'Eine Nummer, wenn du magst',
                hintMaxLines: 2,
                counterText: '',
              ),
            ),
          ),
          if (phone.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                number.isEmpty ? 'Darin steht keine Nummer zum Anrufen.' : 'Gewählt wird $number.',
                style: soft,
              ),
            ),
        ],
        ?widget.note,
        if (entry != null) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : () => _write(delete: true),
              style: TextButton.styleFrom(padding: const EdgeInsets.only(right: 12)),
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: const Text('Löschen'),
            ),
          ),
        ],
      ],
    );
  }
}
