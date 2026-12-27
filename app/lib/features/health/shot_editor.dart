import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/health.dart';
import '../../src/rust/api/health.dart';
import '../../theme.dart';
import '../shell/editor_page.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'day_sheet.dart';
import 'fields.dart';
import 'health.dart';

class ShotEditor extends StatefulWidget {
  const ShotEditor({super.key, required this.db, this.shot});

  final AppDb db;
  // null heißt neu
  final Shot? shot;

  @override
  State<ShotEditor> createState() => _ShotEditorState();
}

class _ShotEditorState extends State<ShotEditor> with HealthSaving {
  late final _name = TextEditingController(text: widget.shot?.name);
  final _nameFocus = FocusNode();
  late String? _day = widget.shot?.day;
  String? _next;
  bool _tried = false;
  List<Checkup>? _checkups;

  @override
  void initState() {
    super.initState();
    _name.addListener(() => setState(() {}));
    _loadCheckups();
  }

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  Future<void> _loadCheckups() async {
    try {
      final all = await widget.db.liveCheckups();
      if (mounted) setState(() => _checkups = all);
    } catch (e) {
      logCause('Vorsorge nicht geladen', e);
    }
  }

  // sonst legte ein umbenannter Eintrag still einen zweiten an
  String? _goesTo() {
    final all = _checkups;
    final name = _name.text.trim();
    if (all == null || _next == null || name.isEmpty) return null;
    final (:title, :preset) = boosterFor(name);
    final there = sameBooster(all, title, preset);
    return there == null
        ? 'Neuer Eintrag in der Vorsorge: „$title“'
        : 'Ändert den Eintrag in der Vorsorge: „${there.title}“';
  }

  String? _gap() {
    if (_name.text.trim().isEmpty) return 'Schreib noch dazu, welche Impfung es war.';
    if (_day == null) return 'Wähl noch den Tag.';
    return switch (_next?.compareTo(_day!)) {
      null || > 0 => null,
      0 => 'Impfung und Auffrischung haben denselben Tag.',
      _ => 'Die Auffrischung liegt vor der Impfung.',
    };
  }

  Future<void> _pickNext() async {
    final String today;
    try {
      today = await widget.db.today();
    } catch (e) {
      logCause('Tag nicht gelesen', e);
      if (mounted) snack(context, notSaved);
      return;
    }
    if (!mounted) return;
    final day = await pickDay(context, day: _next ?? today, today: today, help: 'Nächste Auffrischung');
    if (day != null && mounted) setState(() => _next = day);
  }

  Future<void> _save() async {
    if (_gap() != null) {
      setState(() => _tried = true);
      if (_name.text.trim().isEmpty) _nameFocus.requestFocus();
      return;
    }
    final name = _name.text.trim();
    await finish(() async {
      final (:title, :preset) = boosterFor(name);
      final undo = await widget.db.saveShot(
        id: widget.shot?.id,
        name: name,
        day: _day!,
        booster: _next == null ? null : (title: title, preset: preset, day: _next!),
      );
      final done = '${widget.shot == null ? 'Eingetragen' : 'Geändert'}: $name';
      if (_next case final next?) return (text: '$done, Auffrischung ab ${fullDate(next)}', undo: undo);
      return (text: '$done${await _still(name, since: _day)}', undo: undo);
    });
  }

  Future<void> _remove() => finish(() async {
    final Shot(:id, :name) = widget.shot!;
    final undo = await widget.db.dropShot(id);
    return (text: 'Gelöscht: $name${await _still(name)}', undo: undo);
  });

  // since: ist die Vorsorge schon auf diesem Stand, gibt es nichts zu sagen
  Future<String> _still(String name, {String? since}) async {
    final (:title, :preset) = boosterFor(name);
    try {
      final there = await widget.db.boosterOf(title, preset);
      if (there == null || dueOn(checkup: checkupFact(there)) == null) return '';
      if (since != null && (there.lastDay ?? '').compareTo(since) >= 0) return '';
      return '. Weiter oben steht noch die Auffrischung „${there.title}“.';
    } catch (e) {
      // die Impfung ist schon gespeichert, noch mal tippen legte sie doppelt an
      logCause('Vorsorge nicht gelesen', e);
      return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final old = widget.shot;
    final goesTo = _goesTo();
    return EditorPage(
      title: old == null ? 'Neue Impfung' : 'Impfung ändern',
      changed: (_name.text.trim(), _day, _next) != (old?.name ?? '', old?.day, null),
      missing: _tried ? _gap() : null,
      onSave: busy ? null : _save,
      children: [
        SectionCard(
          heading: 'Welche Impfung?',
          children: [
            FillChips(names: [...shotNames.keys], text: _name),
            HealthField(
              label: 'Name',
              captioned: false,
              text: _name,
              focus: _nameFocus,
              hint: 'Etwas anderes',
              // mit „Impfung: “ davor passt er noch in die Vorsorge
              maxLength: 31,
            ),
          ],
        ),
        SectionCard(
          heading: 'Wann war das?',
          children: [
            DayChoice(db: widget.db, day: _day, help: 'Tag der Impfung', onDay: (day) => setState(() => _day = day)),
          ],
        ),
        SectionCard(
          heading: 'Nächste Auffrischung',
          children: [
            Text('Nur, wenn ein Datum im Impfpass steht. Es kommt in die Vorsorge.', style: soft),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _pickNext,
                  icon: Icon(Icons.event_rounded, size: icon),
                  label: Text(
                    _next == null ? 'Tag wählen' : fullDate(_next!),
                    semanticsLabel: 'Nächste Auffrischung ${_next == null ? 'Tag wählen' : fullDate(_next!)}',
                  ),
                ),
                if (_next != null)
                  TextButton.icon(
                    onPressed: () => setState(() => _next = null),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Leeren', semanticsLabel: 'Nächste Auffrischung leeren'),
                  ),
              ],
            ),
            if (goesTo != null) Text(goesTo, style: soft),
          ],
        ),
        if (old != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : _remove,
              icon: Icon(Icons.delete_outline_rounded, size: icon),
              label: const Text('Impfung löschen'),
            ),
          ),
      ],
    );
  }
}
