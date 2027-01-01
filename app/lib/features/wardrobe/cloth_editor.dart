import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';
import '../../data/wardrobe.dart';
import '../../src/rust/api/wardrobe.dart';
import '../../sync/api.dart' show CareLabelResp, GarmentResp, ImageReq;
import '../../theme.dart';
import '../shell/ai_notice.dart' show byHand, photoSpent;
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/editor_page.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import 'cloth_agreed.dart';
import 'cut_outs.dart';
import 'outfit_picture.dart';
import 'wardrobe.dart';

const _noCloth = 'Auf dem Foto war keine Kleidung zu erkennen. Versuch es mit einem anderen.';
const _noLabel = 'Das Etikett war nicht sicher zu lesen. Wähl die Wäsche oben selbst aus.';

// was Mika selbst eingetragen hat, überschreibt kein Foto
enum _Own { name, part, warmth, wears, rain, color, tone, care, formal }

class ClothEditor extends StatefulWidget {
  const ClothEditor({
    super.key,
    required this.db,
    required this.kit,
    required this.cloth,
    required this.cuts,
    this.ai,
    this.more = false,
    this.partPicked = false,
  });

  final AppDb db;
  final PhotoKit kit;
  // ohne ID ist sie neu
  final ClothRow cloth;
  final CutOuts cuts;
  // null: ohne Anmeldung, dann füllt kein Foto etwas aus
  final AskAi? ai;
  // „Mehr angeben“ ist gleich offen
  final bool more;
  // bei einer neuen Sache: die Art hat Mika schon angetippt
  final bool partPicked;

  @override
  State<ClothEditor> createState() => _ClothEditorState();
}

class _ClothEditorState extends State<ClothEditor> {
  late final _name = TextEditingController(text: _shot ? '' : widget.cloth.name);
  late final _color = TextEditingController(text: widget.cloth.color ?? '');
  final _nameFocus = FocusNode();
  late var _part = widget.cloth.part;
  late var _warmth = widget.cloth.warmth;
  late var _wears = widget.cloth.wears;
  late var _rain = widget.cloth.rain;
  late var _occasions = _shot ? 1 | everyday : widget.cloth.occasions;
  late var _many = widget.cloth.many;
  late var _tone = widget.cloth.tone;
  late var _care = widget.cloth.care;
  late var _formal = widget.cloth.formal;
  late var _delicate = widget.cloth.delicate;
  late var _photo = widget.cloth.photo;
  late var _label = widget.cloth.labelPhoto;
  // null: im Schrank bleibt es so, wie das Freistellen es hinterlassen hat
  bool? _whole;
  // hier aufgenommen, ohne Speichern müssen sie wieder weg
  late final _fresh = <String>{if (_new) widget.cloth.photo!};
  late final _own = _ownFrom(widget.cloth);
  // diese Fotos sind gelesen oder unlesbar
  final _read = <String>{};
  // von selbst geht nur das erste Foto hinaus, und nur einmal
  bool _sent = false;
  late bool _more = widget.more;
  bool _busy = false;
  bool _tried = false;
  late final String _start;

  bool get _new => widget.cloth.id.isEmpty;
  // steht schon im Schrank, hat aber nur ihr Foto
  late final _shot = isShot(widget.cloth);

  @override
  void initState() {
    super.initState();
    _start = _shape();
    if (_new) widget.cuts.hold(_photo!).ignore();
    for (final field in [_name, _color]) {
      field.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _color.dispose();
    _nameFocus.dispose();
    // läuft noch ein Speichern, räumt _finish auf
    if (!_busy) _drop().ignore();
    super.dispose();
  }

  // erst loslassen, sonst behielte ein Ausschnitt, der gerade entsteht, seine Dateien
  Future<void> _drop() {
    widget.cuts.release(_fresh);
    return widget.db.dropPhotos(_fresh);
  }

  String _shape() => [
    _name.text.trim(),
    _color.text.trim(),
    _part,
    _warmth,
    _wears,
    _rain,
    _occasions,
    _many,
    _tone,
    _care,
    _formal,
    _delicate,
    _photo,
    _label,
    _whole,
  ].join('\u0000');

  // Name und Art kommen immer von Mika; ohne Farbe und mit der Wärme der Vorlage war er wohl nie in „Mehr angeben“
  Set<_Own> _ownFrom(ClothRow c) => _shot
      ? {}
      : _new
      ? {if (c.name.isNotEmpty) _Own.name, if (widget.partPicked) _Own.part}
      : {
          _Own.name,
          _Own.part,
          if (c.color != null || c.warmth != (clothIdea(c.name)?.warmth ?? 2)) _Own.warmth,
          if (c.color != null) _Own.color,
          if (c.tone != null) _Own.tone,
          if (c.care != null) _Own.care,
          if (c.formal != null) _Own.formal,
        };

  bool _free(_Own field) => !_own.contains(field);

  void _set(_Own field, VoidCallback change) => setState(() {
    _own.add(field);
    change();
    if ((_new || _shot) && field == _Own.part) _likeIdea();
  });

  // Tragetage und Regen verrät kein Foto, die kommen aus der Vorlage
  void _likeIdea() {
    final idea = switch (clothIdea(_name.text)) {
      final idea? when idea.part == _part => idea,
      _ => ownCloth(_name.text, _part),
    };
    if (_free(_Own.wears)) _wears = idea.wears;
    if (_free(_Own.rain)) _rain = idea.rain;
  }

  // noch einmal durchs Verkleinern, dabei gehen auch bei einem alten Foto alle Metadaten weg
  Future<ImageReq> _image(String path) async {
    final jpeg = await File('${widget.db.dir!.path}/$path').readAsBytes();
    return ImageReq(image: base64Encode(await widget.kit.shrink(jpeg, 1024)));
  }

  Future<T> _once<T>(String photo, Future<T> Function(ImageReq image) send) async {
    try {
      return await send(await _image(photo));
    } catch (e) {
      if (mounted && photoSpent(e)) setState(() => _read.add(photo));
      rethrow;
    }
  }

  String _fill(String photo, GarmentResp seen) {
    final part = ClothPart.values.asNameMap()[seen.part];
    final warmth = warmthLabels.containsKey(seen.warmth) ? seen.warmth : null;
    final color = clothesColors.containsKey(seen.color) ? seen.color : null;
    final told = <String>[];
    setState(() {
      _read.add(photo);
      if (seen.name?.trim() case final name? when name.isNotEmpty && (_free(_Own.name) || _name.text.trim().isEmpty)) {
        _name.text = name.characters.take(40).toString();
        told.add(_name.text);
      }
      if (part != null && _free(_Own.part)) {
        _part = part;
        told.add(partLabels[part]!);
      }
      if (color != null && (_free(_Own.color) || _color.text.trim().isEmpty)) {
        _color.text = color;
        if (_free(_Own.tone)) _tone = clothesColors[color];
        told.add(color);
      }
      if (warmth != null && _free(_Own.warmth)) {
        _warmth = warmth;
        told.add(warmthLabels[warmth]!);
      }
      if (formalLabels.containsKey(seen.formal) && _free(_Own.formal)) {
        _formal = seen.formal;
        told.add(formalLabels[_formal]!);
      }
      if ((seen.delicate ?? false) && !_delicate) told.add('empfindlich');
      _delicate = seen.delicate ?? _delicate;
      if (_new || _shot) _likeIdea();
    });
    if (seen.name == null && part == null && color == null && warmth == null) return '$_noCloth $byHand';
    if (told.isEmpty) return 'Es war schon alles eingetragen.';
    return 'Vom Foto: ${told.join(', ')}. Stimmt etwas nicht, ändere es.';
  }

  String _fillCare(String photo, CareLabelResp seen) {
    final care = Care.values.asNameMap()[seen.care];
    setState(() {
      _read.add(photo);
      if (care != null && (_care == null || _free(_Own.care))) {
        _care = care;
        _own.remove(_Own.care);
      }
    });
    if (care == null) return _noLabel;
    if (_care != care) return 'Auf dem Etikett steht wohl: ${careLabels[care]}. Deine Angabe bleibt stehen.';
    return 'Vom Etikett: ${careLabels[care]}. Bitte kurz mit dem Etikett vergleichen.';
  }

  Widget _readPhoto(AskAi ai, String photo) => AskLine(
    key: ValueKey(photo),
    agreed: (context) => clothAgreed(context, widget.db, ClothSend.photo),
    label: 'Vom Foto ausfüllen',
    icon: Icons.document_scanner_rounded,
    waiting: 'Kriegich schaut sich das Foto an …',
    unreadable: _noCloth,
    offer: !_read.contains(photo) && (_new || _free(_Own.color) || _free(_Own.formal)),
    now: _new && !_sent && photo == widget.cloth.photo,
    ask: (stop) async {
      _sent = true;
      return _once(photo, (image) => ai.account.authed((access) => ai.api.garment(access, image, stop: stop)));
    },
    onFound: (seen) => _fill(photo, seen),
  );

  Widget _readLabel(AskAi ai, String photo) => AskLine(
    key: ValueKey(photo),
    agreed: (context) => clothAgreed(context, widget.db, ClothSend.photo),
    label: 'Vom Etikett ausfüllen',
    icon: Icons.document_scanner_rounded,
    waiting: 'Kriegich liest das Etikett …',
    unreadable: _noLabel,
    offer: !_read.contains(photo),
    ask: (stop) => _once(photo, (image) => ai.account.authed((access) => ai.api.careLabel(access, image, stop: stop))),
    onFound: (seen) => _fillCare(photo, seen),
  );

  Future<void> _shoot({required bool label}) async {
    final path = await widget.kit.take(
      context,
      widget.db,
      title: label ? 'Etikett fotografieren' : 'Foto machen',
      note: label ? null : clothShotNote,
      folder: clothPhotos,
    );
    if (path == null) return;
    if (!mounted) return widget.db.dropPhotos([path]);
    setState(() {
      _fresh.add(path);
      if (label) {
        _label = path;
      } else {
        _photo = path;
        _whole = null;
        widget.cuts.hold(path).ignore();
      }
    });
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _tried = true);
      return _nameFocus.requestFocus();
    }
    final color = _color.text.trim();
    await _finish(() async {
      final fields = ClothesCompanion(
        name: Value(name),
        part: Value(_part),
        warmth: Value(_warmth),
        wears: Value(_wears),
        rain: Value(_rain),
        occasions: Value(_occasions),
        many: Value(_many),
        color: Value(color.isEmpty ? null : color),
        tone: Value(_tone),
        care: Value(_care),
        formal: Value(_formal),
        delicate: Value(_delicate),
        photo: Value(_photo),
        labelPhoto: Value(_label),
      );
      if (_new) {
        final id = await widget.db.addCloth(fields.copyWith(addedDay: Value(widget.cloth.addedDay)));
        _keepPhotos().ignore();
        return (text: 'Eingetragen: $name', undo: () => widget.db.dropCloth(id));
      }
      final undo = await widget.db.changeCloth(widget.cloth.id, fields);
      final kept = _keepPhotos()..ignore();
      final photo = _photo;
      final whole = photo == widget.cloth.photo ? _whole : null;
      return (
        text: 'Geändert: $name',
        undo: () async {
          await undo();
          if (photo == null || whole == null) return;
          await kept;
          await _lay(photo, whole: !whole);
        },
      );
    });
  }

  Future<void> _keepPhotos() async {
    _fresh.removeAll([_photo, _label]);
    final photo = _photo;
    if (photo == null) return;
    widget.cuts.release([photo]);
    // wartet auf ein laufendes Freistellen, die Seite muss das nicht
    if (_whole case final whole?) await _lay(photo, whole: whole);
  }

  Future<void> _lay(String photo, {required bool whole}) =>
      whole ? widget.cuts.takeWhole(photo) : widget.cuts.cutAgain(photo);

  Future<void> _give() => _finish(() async {
    await widget.db.dropCloth(widget.cloth.id);
    return (text: 'Weggegeben: ${widget.cloth.name}', undo: () => widget.db.dropCloth(widget.cloth.id, deleted: false));
  });

  Future<void> _finish(Future<Change> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final change = await write();
      await _drop();
      if (mounted) closeRoute<Change>(context, change);
    } catch (e) {
      logCause('Kleidung nicht gespeichert', e);
      if (!mounted) return _drop();
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  Widget _inCloset(String photo) {
    final cuts = widget.cuts;
    final whole = _whole ?? cuts.whole(photo);
    final line = switch (_whole) {
      true => wholeText,
      false => 'Nach dem Speichern stellt Kriegich es noch mal frei.',
      null => cuts.line(photo),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _Soft('So sieht sie im Schrank aus'),
        const SizedBox(height: 8),
        SizedBox(
          height: 180,
          child: whole || cuts.of(photo) == null
              ? Center(
                  child: OwnPhoto(dir: widget.db.dir, path: photo, sym: partSyms[_part]!, size: 135, whole: true),
                )
              : ClothPicture(
                  cloth: widget.cloth.copyWith(photo: Value(photo), part: _part),
                  cuts: cuts,
                  big: true,
                ),
        ),
        if (line != null) ...[const SizedBox(height: 8), _Soft(line)],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => _shoot(label: false),
              icon: Icon(Icons.photo_camera_rounded, size: iconSize(context)),
              label: const Text('Neues Foto'),
            ),
            OutlinedButton.icon(
              onPressed: () => setState(() => _whole = !whole == cuts.whole(photo) ? null : !whole),
              icon: Icon(whole ? Icons.content_cut_rounded : Icons.photo_rounded, size: iconSize(context)),
              label: Text(whole ? 'Doch freistellen' : 'Ganzes Foto nehmen'),
            ),
            TextButton.icon(
              onPressed: () => setState(() {
                _photo = null;
                _whole = null;
              }),
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: const Text('Foto entfernen'),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final photo = SectionCard(
      heading: 'Foto',
      children: [
        if (_photo case final photo?)
          ListenableBuilder(listenable: widget.cuts, builder: (context, _) => _inCloset(photo))
        else
          _PhotoPart(
            photo: OwnPhoto(dir: widget.db.dir, path: null, sym: partSyms[_part]!, size: 120),
            shot: false,
            take: 'Foto machen',
            drop: 'Foto entfernen',
            onTake: () => _shoot(label: false),
            onDrop: () {},
          ),
        if ((widget.ai, _photo) case (final ai?, final photo?)) _readPhoto(ai, photo),
      ],
    );
    return EditorPage(
      title: _new ? 'Neue Sache' : 'Sache ändern',
      changed: _new || _shape() != _start,
      missing: _tried && _name.text.trim().isEmpty ? 'Gib der Sache noch einen Namen.' : null,
      onSave: _busy ? null : _save,
      children: [
        if (_new) photo,
        SectionCard(
          heading: 'Was ist es?',
          children: [
            Semantics(
              label: 'Name',
              child: TextField(
                controller: _name,
                focusNode: _nameFocus,
                onChanged: (_) => _own.add(_Own.name),
                maxLength: 40,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hint: SilentHint('Name'), counterText: ''),
              ),
            ),
            _Chips(labels: partLabels, at: _part, onPicked: (part) => _set(_Own.part, () => _part = part)),
          ],
        ),
        if (!_new) photo,
        if (!_more)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _more = true),
              icon: Icon(Icons.expand_more_rounded, size: icon),
              label: const Text('Mehr angeben'),
            ),
          )
        else ...[
          SectionCard(
            heading: 'Etikett',
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(key: care, value: word) in careLabels.entries)
                    PickChip(word, selected: _care == care, onSelected: (_) => _set(_Own.care, () => _care = care)),
                  PickChip(
                    'Weiß ich nicht',
                    selected: _care == null,
                    onSelected: (_) => _set(_Own.care, () => _care = null),
                  ),
                ],
              ),
              _PhotoPart(
                photo: _label == null
                    ? null
                    : OwnPhoto(dir: widget.db.dir, path: _label, sym: partSyms[_part]!, size: 160, whole: true),
                shot: _label != null,
                take: 'Etikett fotografieren',
                drop: 'Etikettfoto entfernen',
                onTake: () => _shoot(label: true),
                onDrop: () => setState(() => _label = null),
              ),
              if ((widget.ai, _label) case (final ai?, final label?)) _readLabel(ai, label),
            ],
          ),
          SectionCard(
            heading: 'Wärme',
            children: [
              _Chips(labels: warmthLabels, at: _warmth, onPicked: (n) => _set(_Own.warmth, () => _warmth = n)),
              _Switch('Hält Regen ab', on: _rain, onChanged: (on) => _set(_Own.rain, () => _rain = on)),
            ],
          ),
          SectionCard(
            heading: 'Wofür',
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(key: bit, value: word) in occasionLabels.entries)
                    PickChip(
                      word,
                      selected: _occasions & bit != 0,
                      onSelected: (_) => setState(() => _occasions ^= bit),
                    ),
                ],
              ),
              if (_occasions == 0) const _Soft('Ohne Anlass schlägt Kriegich die Sache nicht vor.'),
            ],
          ),
          SectionCard(
            heading: 'Wie schick?',
            children: [
              _Chips(
                labels: formalLabels,
                at: formalOf(_name.text, _formal),
                onPicked: (n) => _set(_Own.formal, () => _formal = n),
              ),
              const _Soft('Danach sucht Kriegich fürs Büro aus.'),
            ],
          ),
          SectionCard(
            heading: 'Farbe',
            children: [
              FillChips(
                names: clothesColors.keys.toList(),
                text: _color,
                onPicked: () => _set(_Own.color, () => _tone = clothesColors[_color.text] ?? _tone),
              ),
              Semantics(
                container: true,
                label: 'Farbe',
                child: TextField(
                  controller: _color,
                  onChanged: (_) => _own.add(_Own.color),
                  maxLength: 40,
                  textCapitalization: TextCapitalization.sentences,
                  textInputAction: TextInputAction.done,
                  decoration: const InputDecoration(hintText: 'Eigene Farbe', counterText: ''),
                ),
              ),
              const _Soft('In der Wäsche zählt sie als'),
              _Chips(labels: toneLabels, at: _tone, onPicked: (tone) => _set(_Own.tone, () => _tone = tone)),
            ],
          ),
          SectionCard(
            heading: 'Wie oft tragen?',
            children: [
              _Switch('Davon habe ich mehrere', on: _many, onChanged: (on) => setState(() => _many = on)),
              if (_many)
                const _Soft('Sie kommt nur in den Korb, wenn du „In die Wäsche“ tippst.')
              else
                CountStepper(
                  label: 'In die Wäsche',
                  count: _wears,
                  min: 0,
                  max: 14,
                  text: (n) => switch (n) {
                    0 => 'nie von selbst',
                    1 => 'nach 1 Tag',
                    _ => 'nach $n Tagen',
                  },
                  lessTip: 'Früher in die Wäsche',
                  moreTip: 'Später in die Wäsche',
                  onChanged: (n) => _set(_Own.wears, () => _wears = n),
                ),
            ],
          ),
        ],
        if (!_new)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _give,
              icon: Icon(Icons.volunteer_activism_outlined, size: icon),
              label: const Text('Weggeben'),
            ),
          ),
      ],
    );
  }
}

class _Chips<T> extends StatelessWidget {
  const _Chips({required this.labels, required this.at, required this.onPicked});

  final Map<T, String> labels;
  // null: noch nichts gewählt
  final T? at;
  final ValueChanged<T> onPicked;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final MapEntry(:key, value: word) in labels.entries)
        PickChip(word, selected: at == key, onSelected: (_) => onPicked(key)),
    ],
  );
}

class _Soft extends StatelessWidget {
  const _Soft(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft));
}

class _Switch extends StatelessWidget {
  const _Switch(this.text, {required this.on, required this.onChanged});

  final String text;
  final bool on;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(text, style: Theme.of(context).textTheme.bodyLarge),
    value: on,
    onChanged: onChanged,
  );
}

class _PhotoPart extends StatelessWidget {
  const _PhotoPart({
    required this.photo,
    required this.shot,
    required this.take,
    required this.drop,
    required this.onTake,
    required this.onDrop,
  });

  final Widget? photo;
  final bool shot;
  final String take;
  final String drop;
  final VoidCallback onTake;
  final VoidCallback onDrop;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 14,
    runSpacing: 10,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      ?photo,
      Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          OutlinedButton.icon(
            onPressed: onTake,
            icon: Icon(Icons.photo_camera_rounded, size: iconSize(context)),
            label: Text(take),
          ),
          if (shot)
            TextButton.icon(
              onPressed: onDrop,
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: Text(drop),
            ),
        ],
      ),
    ],
  );
}
