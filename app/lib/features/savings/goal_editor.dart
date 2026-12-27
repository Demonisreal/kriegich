import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';
import '../../data/savings.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../money/amounts.dart';
import '../month/photo_pick.dart' show pickSavingPhoto;
import '../shell/camera_screen.dart' show PhotoKit;
import '../shell/editor_page.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import 'savings.dart';
import 'sheets.dart' show SumField;

// id ist der neue Wunsch, für das Angebot danach
typedef Entered = ({Change change, String? id});

class GoalEditor extends StatefulWidget {
  const GoalEditor({super.key, required this.db, required this.kit, required this.day, this.goal, this.gift});

  final AppDb db;
  final PhotoKit kit;
  // Kalendertag, von dem der Preis dann ist
  final String day;
  // null heißt neu
  final SaveGoalRow? goal;
  // eigener Wunsch aus „Geschenke“
  final Gift? gift;

  @override
  State<GoalEditor> createState() => _GoalEditorState();
}

class _GoalEditorState extends State<GoalEditor> {
  late final _title = TextEditingController(text: widget.goal?.title ?? widget.gift?.what);
  late final _note = TextEditingController(text: widget.goal?.note ?? widget.gift?.note);
  late final _link = TextEditingController(text: widget.goal?.link);
  final _sum = TextEditingController();
  final _titleFocus = FocusNode();
  late var _photo = widget.goal?.photo;
  // hier aufgenommen, ohne Speichern müssen sie wieder weg
  final _fresh = <String>{};
  List<Gift> _gifts = const [];
  late bool _more = _note.text.isNotEmpty || _link.text.isNotEmpty;
  bool _busy = false;
  bool _picking = false;
  bool _tried = false;
  late final String _start;

  AppDb get db => widget.db;
  bool get _new => widget.goal == null;

  @override
  void initState() {
    super.initState();
    _start = _shape();
    for (final field in [_title, _note, _link, _sum]) {
      field.addListener(() => setState(() {}));
    }
    if (_new) _loadGifts();
  }

  @override
  void dispose() {
    for (final field in [_title, _note, _link, _sum]) {
      field.dispose();
    }
    _titleFocus.dispose();
    // läuft noch ein Speichern, räumt _save auf
    if (!_busy) db.dropPhotos(_fresh).ignore();
    super.dispose();
  }

  String _shape() => [_title.text.trim(), _note.text.trim(), _link.text.trim(), _sum.text, _photo].join('\u0000');

  Future<void> _loadGifts() async {
    try {
      final gifts = await db.giftWishes();
      if (mounted) setState(() => _gifts = gifts);
    } catch (e) {
      logCause('Wünsche aus Geschenke nicht geladen', e);
    }
  }

  Future<void> _take(Future<String?> Function() shoot) async {
    if (_picking) return;
    _picking = true;
    String? path;
    try {
      path = await shoot();
    } catch (e) {
      logCause('Foto zum Wunsch nicht geholt', e);
      if (mounted) snack(context, 'Das Foto ließ sich nicht übernehmen. Versuch es noch mal.');
    } finally {
      _picking = false;
    }
    if (path == null) return;
    if (!mounted) return db.dropPhotos([path]);
    setState(() {
      _fresh.add(path!);
      _photo = path;
    });
  }

  String? get _missing => switch ((_title.text.trim(), parseCents(_sum.text) ?? 0)) {
    ('', _) => 'Schreib noch, was du dir wünschst.',
    (_, 0) when _new => 'Schreib noch, was es ungefähr kostet.',
    _ when _link.text.trim().isNotEmpty && linkOf(_link.text) == null =>
      'Den Link verstehe ich nicht. Er fängt mit https:// an.',
    _ => null,
  };

  Future<void> _save() async {
    if (_missing != null) {
      setState(() {
        _tried = true;
        _more = _more || _link.text.trim().isNotEmpty;
      });
      if (_title.text.trim().isEmpty) _titleFocus.requestFocus();
      return;
    }
    if (_busy) return;
    setState(() => _busy = true);
    final title = _title.text.trim();
    final fields = SaveGoalsCompanion(
      title: Value(title),
      note: Value(_note.text.trim()),
      link: Value(linkOf(_link.text)),
      photo: Value(_photo),
    );
    try {
      final Entered entered;
      if (widget.goal case final goal?) {
        entered = (change: (text: 'Geändert: $title', undo: await db.changeGoal(goal.id, fields)), id: null);
      } else {
        final gift = widget.gift ?? _gifts.where((g) => sameWord(g.what, title)).firstOrNull;
        final (:id, :undo) = await db.addGoal(
          fields.copyWith(cents: Value(parseCents(_sum.text)!), priceDay: Value(widget.day), giftId: Value(gift?.id)),
        );
        entered = (change: (text: 'Eingetragen: $title', undo: undo), id: id);
      }
      _fresh.remove(_photo);
      await db.dropPhotos(_fresh);
      if (mounted) closeRoute<Entered>(context, entered);
    } catch (e) {
      logCause('Wunsch nicht gespeichert', e);
      if (!mounted) return db.dropPhotos(_fresh);
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Widget _field(TextEditingController text, String label, String hint, {int max = 60, TextInputType? keyboard}) =>
      Semantics(
        container: true,
        label: label,
        child: TextField(
          controller: text,
          focusNode: text == _title ? _titleFocus : null,
          maxLength: max,
          maxLines: keyboard == TextInputType.multiline ? null : 1,
          keyboardType: keyboard,
          textCapitalization: keyboard == TextInputType.url ? TextCapitalization.none : TextCapitalization.sentences,
          textInputAction: keyboard == TextInputType.multiline ? null : TextInputAction.done,
          decoration: InputDecoration(hintText: hint, counterText: ''),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final own = [for (final g in _gifts) g.what];
    return EditorPage(
      title: _new ? 'Neuer Wunsch' : 'Wunsch ändern',
      changed: _shape() != _start,
      missing: _tried ? _missing : null,
      onSave: _busy ? null : _save,
      children: [
        SectionCard(
          heading: 'Was wünschst du dir?',
          children: [
            if (_new)
              FillChips(
                names: [
                  ...own,
                  for (final idea in goalIdeas)
                    if (!own.any((w) => sameWord(w, idea))) idea,
                ],
                text: _title,
              ),
            _field(_title, 'Wunsch', 'Etwas anderes'),
          ],
        ),
        if (_new)
          SectionCard(
            heading: 'Was kostet es ungefähr?',
            children: [SumField(label: 'Preis', text: _sum, sums: goalPrices)],
          ),
        SectionCard(
          heading: 'Bild, wenn du magst',
          children: [
            if (_photo != null)
              Align(
                alignment: Alignment.centerLeft,
                child: OwnPhoto(dir: db.dir, path: _photo, sym: Sym.jar, size: 120, whole: true),
              )
            else
              Text(
                'Ein Bildschirmfoto aus dem Laden geht auch.',
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: () =>
                      _take(() => widget.kit.take(context, db, title: 'Foto machen', folder: savingPhotos)),
                  icon: Icon(Icons.photo_camera_rounded, size: icon),
                  label: Text(_photo == null ? 'Foto machen' : 'Neues Foto'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _take(() => pickSavingPhoto(db)),
                  icon: Icon(Icons.photo_library_rounded, size: icon),
                  label: const Text('Aus der Galerie'),
                ),
                if (_photo != null)
                  TextButton.icon(
                    onPressed: () => setState(() => _photo = null),
                    icon: Icon(Icons.close_rounded, size: icon),
                    label: const Text('Ohne Bild'),
                  ),
              ],
            ),
          ],
        ),
        if (!_more)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _more = true),
              icon: Icon(Icons.expand_more_rounded, size: icon),
              label: const Text('Mehr dazu'),
            ),
          )
        else
          SectionCard(
            heading: 'Mehr dazu',
            children: [
              _field(_note, 'Notiz', 'Größe, Farbe, Laden', max: 300, keyboard: TextInputType.multiline),
              _field(_link, 'Link', 'https://', max: 500, keyboard: TextInputType.url),
            ],
          ),
      ],
    );
  }
}
