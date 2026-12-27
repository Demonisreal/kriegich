import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/photo_files.dart';
import '../../data/plants.dart';
import '../../src/rust/api/plants.dart';
import '../../symbols.dart';
import '../../sync/api.dart' show PlantMode, PlantReq, PlantResp;
import '../../theme.dart';
import '../shell/ai_notice.dart';
import '../shell/ask_line.dart';
import '../shell/camera_screen.dart';
import '../shell/editor_page.dart';
import '../shell/own_photo.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../today/today.dart' show dayAndMonth;
import 'plants.dart';

const _sent = [
  'Das Foto geht verkleinert und ohne Ort und Zeit an deinen Server. Der fragt damit Claude, eine KI der Firma '
      'Anthropic. Dazu geht nur mit, ob du die Art wissen willst oder was der Pflanze fehlt.',
  'Dein Server hebt das Foto nicht auf. Anthropic löscht es nach eigenen Angaben nach spätestens 30 Tagen, in '
      'Ausnahmen später.',
  'Am besten ist nur die Pflanze im Bild, kein Mensch.',
];
const _noPlant = 'Auf dem Foto war keine Art zu erkennen. Versuch es mit einem anderen.';
const _noTrouble = 'Auf dem Foto war nichts Genaues zu erkennen.';
const _byChip = 'Du kannst auch oben antippen, was du siehst.';

class PlantEditor extends StatefulWidget {
  const PlantEditor({
    super.key,
    required this.db,
    required this.kit,
    required this.kinds,
    required this.day,
    this.plant,
    this.log = const [],
    this.ai,
  });

  final AppDb db;
  final PhotoKit kit;
  final PlantKinds kinds;
  final String day;
  // null heißt neu
  final Plant? plant;
  // Einträge dieser Pflanze, die ältesten zuerst
  final List<PlantEvent> log;
  // null: ohne Anmeldung, dann bestimmt kein Foto die Art
  final AskAi? ai;

  @override
  State<PlantEditor> createState() => _PlantEditorState();
}

class _PlantEditorState extends State<PlantEditor> {
  late final _plant = widget.plant;
  late final _name = TextEditingController(text: _plant?.name);
  late final _place = TextEditingController(text: _plant?.place);
  final _nameFocus = FocusNode();
  late final _saved = switch (_plant) {
    null => null,
    final plant => widget.kinds.guessOf(plant),
  };
  late var _kind = _saved?.kind ?? widget.kinds.named(_plant?.species);
  late final String? _savedArt;
  late var _summer = _plant?.summerDays ?? 7;
  late var _winter = _plant?.winterDays ?? 14;
  // selbst eingestellte Tage überschreibt eine andere Art nicht
  late bool _ownSummer;
  late bool _ownWinter;
  late var _water = _plant?.water;
  // hier angetippt, dann überschreibt es kein Foto
  bool _ownWater = false;
  var _watered = LastWatered.unknown;
  late var _photo = _plant?.photo;
  // hier aufgenommen, ohne Speichern müssen sie wieder weg
  final _fresh = <String>{};
  late String? _trouble = widget.log.where((e) => e.what == PlantAct.trouble && e.day == widget.day).lastOrNull?.note;
  // was auf dem Foto sein könnte, und was Mika davon gewählt hat
  var _found = <PlantGuess>[];
  PlantGuess? _picked;
  // stand vor der Auswahl im Namensfeld
  var _nameBefore = '';
  var _checks = <String>[];
  // darauf war nichts zu erkennen oder es fehlt, der nächste Tipp macht ein neues
  final _blank = <String>{};
  // zählt neue Fotos, die Frage zum alten ist dann hinfällig
  int _round = 0;
  bool _more = false;
  bool _busy = false;
  bool _tried = false;
  late final String _start;

  @override
  void initState() {
    super.initState();
    // ohne Art können die Tage noch von einer früheren sein
    final (summer, winter) = switch (_kind) {
      final kind? => (kind.summer, kind.winter),
      null => (_saved?.days?.summer ?? 7, _saved?.days?.winter ?? 14),
    };
    final once = _art == null && widget.kinds.kinds.any((k) => (k.summer, k.winter) == (_summer, _winter));
    _ownSummer = _plant != null && !once && _summer != summer;
    _ownWinter = _plant != null && !once && _winter != winter;
    _savedArt = _art;
    _start = _shape();
    _name.addListener(() => setState(_match));
    _place.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _place.dispose();
    _nameFocus.dispose();
    // läuft noch ein Speichern, räumt _finish auf
    if (!_busy) widget.db.dropPhotos(_fresh).ignore();
    super.dispose();
  }

  String _shape() => [
    _name.text.trim(),
    _place.text.trim(),
    _art,
    _guess == null,
    _light,
    _water,
    _summer,
    _winter,
    _watered,
    _photo,
  ].join('\u0000');

  // die Art vom Foto, eben gewählt oder gespeichert; tippt Mika selbst eine andere, gilt die
  PlantGuess? get _guess {
    if (_picked != null) return _picked;
    final typed = widget.kinds.named(_name.text);
    return typed == null || typed == _saved?.kind ? _saved : null;
  }

  String? get _art => _guess?.name ?? _kind?.name;

  // die Art gibt es in der Liste vielleicht nicht mehr, dann bleibt das Licht der Zeile
  String get _light {
    if (_guess case final guess?) return guess.light ?? '';
    final kept = widget.kinds.named(_plant?.species) == null && _saved == null ? _plant?.light : null;
    return _kind?.light ?? kept ?? '';
  }

  void _match() {
    final typed = widget.kinds.named(_name.text);
    if (typed != null && typed != _picked?.kind) _picked = null;
    final guess = _guess;
    _kind = guess == null ? widget.kinds.renamed(_name.text, was: _saved == null ? _plant?.species : null) : guess.kind;
    if (!_ownWater) _water = _art == _savedArt ? _plant?.water ?? _picked?.water : _picked?.water;
    if (!_ownSummer) _summer = _kind?.summer ?? guess?.days?.summer ?? _plant?.summerDays ?? 7;
    if (!_ownWinter) _winter = _kind?.winter ?? guess?.days?.winter ?? _plant?.winterDays ?? 14;
  }

  // ein eigener Name wie „Fensterpflanze“ bleibt, eine andere Art im Feld nicht
  void _pick(PlantGuess guess, bool on) => setState(() {
    if (!on) return _unpick();
    final name = _name.text.trim();
    if (_picked == null) _nameBefore = _name.text;
    final fill = name.isEmpty || name == _picked?.name || widget.kinds.named(name) != null;
    _picked = guess;
    if (fill) _name.text = guess.name;
    _match();
  });

  void _unpick() {
    final filled = _picked != null && _name.text.trim() == _picked!.name;
    _picked = null;
    if (filled) _name.text = _nameBefore;
    _match();
  }

  Future<bool> _agreed(BuildContext context) async {
    if (await widget.db.plantTold()) return context.mounted;
    if (!context.mounted || await showSent(context, _sent) == null) return false;
    await widget.db.notePlantTold();
    return context.mounted;
  }

  Future<(String, PlantResp)> _ask(AskAi ai, PlantMode mode, Future<void> stop) async {
    final photo = _photo!;
    try {
      // auch bei einem alten Foto gehen beim Verkleinern alle Metadaten weg
      final jpeg = await File('${widget.db.dir!.path}/$photo').readAsBytes();
      final req = PlantReq(image: base64Encode(await widget.kit.shrink(jpeg, 1024)), mode: mode);
      return (photo, await ai.account.authed((access) => ai.api.plant(access, req, stop: stop)));
    } catch (e) {
      if (photoSpent(e)) _blank.add(photo);
      rethrow;
    }
  }

  Widget _identify(AskAi ai) => AskLine(
    key: ValueKey(('art', _round)),
    agreed: _agreed,
    first: () async => _photo != null && !_blank.contains(_photo) || await _shoot(),
    label: 'Mit Foto bestimmen',
    icon: Icons.image_search_rounded,
    waiting: 'Kriegich schaut sich das Foto an …',
    unreadable: _noPlant,
    offer: _found.isEmpty,
    ask: (stop) => _ask(ai, PlantMode.identify, stop),
    onFound: (seen) {
      final found = widget.kinds.guesses(seen.$2.species);
      setState(() => found.isEmpty ? _blank.add(seen.$1) : _found = found);
      return found.isEmpty ? '$_noPlant $byHand' : 'Das könnte sie sein. Tipp an, was stimmt.';
    },
  );

  Widget _whatIsWrong(AskAi ai) => AskLine(
    key: ValueKey(('fehlt', _round)),
    agreed: _agreed,
    // ein altes Foto zeigt nicht, wie es ihr heute geht
    first: () async => _fresh.contains(_photo) && !_blank.contains(_photo) || await _shoot(),
    label: 'Was fehlt der Pflanze?',
    icon: Icons.troubleshoot_rounded,
    waiting: 'Kriegich schaut sich das Foto an …',
    unreadable: _noTrouble,
    rest: _byChip,
    offer: _checks.isEmpty,
    ask: (stop) => _ask(ai, PlantMode.trouble, stop),
    onFound: (seen) {
      final checks = seen.$2.checks.take(3).toList();
      setState(() => checks.isEmpty ? _blank.add(seen.$1) : _checks = checks);
      return checks.isEmpty ? '$_noTrouble $_byChip' : 'Könnte sein:';
    },
  );

  Future<bool> _shoot() async {
    final path = await widget.kit.take(context, widget.db, title: 'Foto machen', folder: plantPhotos);
    if (path == null) return false;
    if (!mounted) {
      await widget.db.dropPhotos([path]);
      return false;
    }
    setState(() {
      _fresh.add(path);
      _photo = path;
    });
    return true;
  }

  Future<void> _retake() async {
    if (!await _shoot() || !mounted) return;
    setState(() {
      _round++;
      if (_picked != null) _unpick();
      _found = [];
      _checks = [];
    });
  }

  // gilt sofort, noch ein Tipp nimmt es zurück
  Future<void> _pickTrouble(String word) async {
    final before = _trouble;
    final note = before == word ? null : word;
    setState(() => _trouble = note);
    try {
      await widget.db.noteTrouble(_plant!.id, widget.day, note);
    } catch (e) {
      logCause('Pflanze nicht gespeichert', e);
      if (!mounted) return;
      setState(() => _trouble = before);
      snack(context, notSaved);
    }
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _tried = true);
      return _nameFocus.requestFocus();
    }
    final db = widget.db;
    final fields = PlantsCompanion(
      name: Value(name),
      species: Value(_kind?.name),
      place: Value(_place.text.trim()),
      light: Value(_light),
      water: Value(_water),
      fromPhoto: Value(_guess?.toJson()),
      summerDays: Value(_summer),
      winterDays: Value(_winter),
      photo: Value(_photo),
    );
    await _finish(() async {
      final day = await db.today();
      final Change change;
      if (_plant case final plant?) {
        change = (text: 'Geändert: $name', undo: await db.changePlant(plant.id, fields, day));
      } else {
        final id = await db.addPlant(
          fields.copyWith(addedDay: Value(day)),
          watered: firstWatered(when: _watered, today: day),
        );
        change = (text: 'Eingetragen: $name', undo: () => db.dropPlant(id));
      }
      _fresh.remove(_photo);
      return change;
    });
  }

  Future<void> _remove() => _finish(() async {
    await widget.db.dropPlant(_plant!.id);
    return (text: 'Gelöscht: ${_plant.name}', undo: () => widget.db.dropPlant(_plant.id, deleted: false));
  });

  Future<void> _finish(Future<Change> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final change = await write();
      await widget.db.dropPhotos(_fresh);
      if (mounted) closeRoute<Change>(context, change);
    } catch (e) {
      logCause('Pflanze nicht gespeichert', e);
      if (!mounted) return widget.db.dropPhotos(_fresh);
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = iconSize(context);
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final identify = [
      if (widget.ai case final ai?) _identify(ai),
      if (_found.isNotEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final guess in _found)
              PickChip(guess.name, selected: _picked?.name == guess.name, onSelected: (on) => _pick(guess, on)),
          ],
        ),
      if (_picked case final picked?)
        Semantics(
          liveRegion: true,
          child: Text(
            guessText(picked, water: _water, days: (summer: _summer, winter: _winter), own: _ownSummer || _ownWinter),
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
    ];
    return EditorPage(
      title: _plant == null ? 'Neue Pflanze' : 'Pflanze ändern',
      changed: _shape() != _start,
      missing: _tried && _name.text.trim().isEmpty ? 'Gib der Pflanze noch einen Namen.' : null,
      onSave: _busy ? null : _save,
      children: [
        SectionCard(
          heading: 'Welche Pflanze?',
          children: [
            if (_plant == null) ...identify,
            if (_plant == null && _picked == null) ...[
              if (_found.isNotEmpty) Text('Oder aus der Liste:', style: Theme.of(context).textTheme.bodyLarge),
              FillChips(names: [for (final k in widget.kinds.kinds) k.name], text: _name),
            ],
            Semantics(
              container: true,
              label: 'Name',
              child: TextField(
                controller: _name,
                focusNode: _nameFocus,
                maxLength: 40,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(hintText: _plant == null ? 'Eigener Name' : 'Name', counterText: ''),
              ),
            ),
            if (_name.text.trim().isNotEmpty)
              Text(widget.kinds.toxicFor(_name.text, _kind, _guess).join(' '), style: soft),
            if (_plant != null) ...identify,
          ],
        ),
        if (_plant == null)
          SectionCard(
            heading: 'Zuletzt gegossen?',
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(key: ago, value: word) in lastWateredLabels.entries)
                    PickChip(word, selected: _watered == ago, onSelected: (_) => setState(() => _watered = ago)),
                ],
              ),
            ],
          ),
        SectionCard(heading: 'Foto', children: [_photos(icon)]),
        if (_plant != null)
          SectionCard(
            heading: 'Sieht nicht gut aus',
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final word in plantTroubles.keys)
                    PickChip(word, selected: _trouble == word, onSelected: (_) => _pickTrouble(word)),
                ],
              ),
              if (troubleHelp(_trouble, kind: _kind?.name, day: widget.day) case final help?)
                Semantics(liveRegion: true, child: Text(help, style: Theme.of(context).textTheme.bodyLarge)),
              if (widget.ai case final ai?) _whatIsWrong(ai),
              for (final check in _checks) Text(check, style: Theme.of(context).textTheme.bodyLarge),
            ],
          ),
        SectionCard(
          heading: 'Standort',
          children: [
            FillChips(names: plantPlaces, text: _place),
            Semantics(
              container: true,
              label: 'Standort',
              child: TextField(
                controller: _place,
                maxLength: 40,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(hintText: 'Eigener Standort', counterText: ''),
              ),
            ),
          ],
        ),
        if (!_more)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() => _more = true),
              icon: Icon(Icons.expand_more_rounded, size: icon),
              label: const Text('Wie oft gießen'),
            ),
          )
        else
          SectionCard(
            heading: 'Wie oft gießen',
            children: [
              Text('Kriegich lernt den Abstand mit der Zeit aus deinen Einträgen.', style: soft),
              _days('Im Sommer', _summer, (n) {
                _ownSummer = true;
                _summer = n;
              }),
              _days('Im Winter', _winter, (n) {
                _ownWinter = true;
                _winter = n;
              }),
              Text('Wasserbedarf', style: Theme.of(context).textTheme.titleMedium),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final need in [...plantWaters.keys, null])
                    PickChip(
                      plantWaters[need] ?? 'Weiß ich nicht',
                      selected: _water == need,
                      onSelected: (_) => setState(() {
                        _ownWater = true;
                        _water = need;
                      }),
                    ),
                ],
              ),
            ],
          ),
        if (_plant != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _remove,
              icon: Icon(Icons.delete_outline_rounded, size: icon),
              label: const Text('Pflanze löschen'),
            ),
          ),
      ],
    );
  }

  // das neue neben den zwei letzten, damit sich vergleichen lässt
  Widget _photos(double icon) {
    final shots = [
      for (final e in widget.log)
        if (e.photo case final path?) (path: path, when: dayAndMonth(e.day)),
    ];
    final old = shots.length > 2 ? shots.sublist(shots.length - 2) : shots;
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (old.isNotEmpty || _photo != null) ...[
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final shot in [...old, if (_fresh.contains(_photo)) (path: _photo!, when: 'Neu')])
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    OwnPhoto(dir: widget.db.dir, path: shot.path, sym: Sym.plant, size: 120, whole: true),
                    const SizedBox(height: 4),
                    Text(shot.when, semanticsLabel: 'Foto: ${shot.when}', style: style),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        OutlinedButton.icon(
          onPressed: _retake,
          icon: Icon(Icons.photo_camera_rounded, size: icon),
          label: Text(_photo == null ? 'Foto machen' : 'Neues Foto'),
        ),
      ],
    );
  }

  Widget _days(String label, int days, ValueChanged<int> put) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 4),
      CountStepper(
        label: label,
        count: days,
        min: 1,
        max: 90,
        text: everyDays,
        lessTip: '$label öfter',
        moreTip: '$label seltener',
        onChanged: (n) => setState(() => put(n)),
      ),
    ],
  );
}
