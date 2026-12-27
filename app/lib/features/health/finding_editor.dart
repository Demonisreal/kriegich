import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/health.dart';
import '../../data/photo_files.dart' show PhotoRows, healthPhotos;
import '../../symbols.dart';
import '../../theme.dart';
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/editor_page.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'fields.dart';
import 'health.dart';

class FindingEditor extends StatefulWidget {
  const FindingEditor({super.key, required this.db, required this.kit, this.finding});

  final AppDb db;
  final PhotoKit kit;
  // null heißt neu
  final Finding? finding;

  @override
  State<FindingEditor> createState() => _FindingEditorState();
}

class _FindingEditorState extends State<FindingEditor> with HealthSaving {
  late final _title = TextEditingController(text: widget.finding?.title);
  late final _place = TextEditingController(text: widget.finding?.place);
  late final _note = TextEditingController(text: widget.finding?.note);
  final _titleFocus = FocusNode();
  late String? _day = widget.finding?.day;
  late final _photos = [if (widget.finding case final f?) ...findingPhotos(f)];
  // hier aufgenommen, ohne Speichern müssen sie wieder weg
  final _fresh = <String>{};
  bool _tried = false;
  late final String _start;

  @override
  void initState() {
    super.initState();
    _start = _shape();
    for (final f in [_title, _place, _note]) {
      f.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _place.dispose();
    _note.dispose();
    _titleFocus.dispose();
    if (!busy) widget.db.dropPhotos(_fresh).ignore();
    super.dispose();
  }

  String _shape() => [_title.text.trim(), _place.text.trim(), _note.text.trim(), _day, ..._photos].join('\u0000');

  String? _gap() => _title.text.trim().isEmpty
      ? 'Schreib noch dazu, was es ist.'
      : _day == null
      ? 'Wähl noch den Tag.'
      : null;

  Future<void> _shoot() async {
    final path = await widget.kit.take(
      context,
      widget.db,
      title: 'Befund fotografieren',
      folder: healthPhotos,
      // ein ganzes Blatt soll lesbar bleiben
      side: 2048,
    );
    if (path == null) return;
    if (!mounted) return widget.db.dropPhotos([path]);
    setState(() {
      _fresh.add(path);
      _photos.add(path);
    });
  }

  Future<void> _save() async {
    if (_gap() != null) {
      setState(() => _tried = true);
      if (_title.text.trim().isEmpty) _titleFocus.requestFocus();
      return;
    }
    final title = _title.text.trim();
    await finish(() async {
      final undo = await widget.db.saveFinding(
        id: widget.finding?.id,
        day: _day!,
        title: title,
        place: _place.text.trim(),
        note: _note.text.trim(),
        photos: _photos,
      );
      _fresh.removeAll(_photos);
      await widget.db.dropPhotos(_fresh);
      return (text: '${widget.finding == null ? 'Eingetragen' : 'Geändert'}: $title', undo: undo);
    });
  }

  Future<void> _remove() => finish(() async {
    final undo = await widget.db.dropFinding(widget.finding!.id);
    await widget.db.dropPhotos(_fresh);
    return (text: 'Gelöscht: ${widget.finding!.title}', undo: undo);
  });

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return EditorPage(
      title: widget.finding == null ? 'Neuer Befund' : 'Befund ändern',
      changed: _shape() != _start,
      missing: _tried ? _gap() : null,
      onSave: busy ? null : _save,
      children: [
        SectionCard(
          heading: 'Was ist es?',
          children: [
            FillChips(names: findingTitles, text: _title),
            HealthField(label: 'Titel', captioned: false, text: _title, focus: _titleFocus, hint: 'Etwas anderes'),
          ],
        ),
        SectionCard(
          heading: 'Wann und wo?',
          children: [
            DayChoice(db: widget.db, day: _day, help: 'Tag des Befunds', onDay: (day) => setState(() => _day = day)),
            HealthField(label: 'Praxis', text: _place, hint: 'Freiwillig'),
          ],
        ),
        SectionCard(
          heading: 'Fotos',
          children: [
            Text('Bis zu $mostPhotos Fotos vom Papier. Sie kommen nur in deine Sicherungsdatei.', style: soft),
            for (final (i, path) in _photos.indexed)
              Row(
                children: [
                  OwnPhoto(dir: widget.db.dir, path: path, sym: Sym.doctor, size: 72),
                  const SizedBox(width: 8),
                  Flexible(
                    child: TextButton.icon(
                      onPressed: () => setState(() => _photos.remove(path)),
                      icon: Icon(Icons.close_rounded, size: icon),
                      label: Text('Foto entfernen', semanticsLabel: 'Foto ${i + 1} entfernen'),
                    ),
                  ),
                ],
              ),
            if (_photos.length < mostPhotos)
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: busy ? null : _shoot,
                  icon: Icon(Icons.photo_camera_rounded, size: icon),
                  label: Text(_photos.isEmpty ? 'Foto machen' : 'Noch ein Foto'),
                ),
              ),
          ],
        ),
        SectionCard(
          heading: 'Notiz',
          children: [
            HealthField(label: 'Notiz', captioned: false, text: _note, hint: 'Freiwillig', maxLength: 1000, lines: 6),
          ],
        ),
        if (widget.finding != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy ? null : _remove,
              icon: Icon(Icons.delete_outline_rounded, size: icon),
              label: const Text('Befund löschen'),
            ),
          ),
      ],
    );
  }
}
