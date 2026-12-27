import 'package:drift/drift.dart' show Value;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/never.dart';
import '../../recipe/recipe_site.dart';
import '../../src/rust/api/food.dart';
import '../../sync/account.dart';
import '../../theme.dart';
import '../shell/editor_page.dart' show EditorPage;
import '../shell/section_card.dart';
import '../shell/suggestions.dart';
import '../tasks/count_stepper.dart';
import '../tasks/editor_screen.dart' show Edited;
import 'food.dart';
import 'link_sheet.dart';
import 'text_sheet.dart';

const _maxName = 80;
const _maxLines = 5000;
// mehr passt später nicht durch den Abgleich
const _maxSteps = 20000;
const _usualEffort = Effort.quick;
const _usualServings = 2;

Future<void> newDish(BuildContext context, AppDb db, RecipeSite recipes, {Uri? link, Account? account}) async {
  final edited = await Navigator.push<Edited>(
    context,
    MaterialPageRoute(
      builder: (_) => DishEditor(db: db, recipes: recipes, link: link, account: account),
    ),
  );
  if (edited == null || !context.mounted) return;
  final dish = await db.dish(edited.id);
  if (context.mounted) snack(context, 'Angelegt: ${dish.name}', undo: () => db.deleteDish(dish.id));
}

// ab sechs Namen liest das keiner mehr
String _listed(List<String> names) {
  final shown = names.length > 5 ? [...names.take(4), '${names.length - 4} weiteren'] : names;
  return shown.length < 2 ? shown.join() : '${shown.take(shown.length - 1).join(', ')} und ${shown.last}';
}

class DishEditor extends StatefulWidget {
  const DishEditor({
    super.key,
    required this.db,
    this.dish,
    this.lines = const [],
    this.recipes = const WebRecipes(),
    this.link,
    this.account,
  });

  final AppDb db;
  final Dish? dish;
  final List<DishLine> lines;
  final RecipeSite recipes;
  // geteilt aus einer anderen App, das Sheet dafür geht gleich auf
  final Uri? link;
  // null ohne eigenen Server
  final Account? account;

  @override
  State<DishEditor> createState() => _DishEditorState();
}

class _DishEditorState extends State<DishEditor> {
  late final _name = TextEditingController(text: widget.dish?.name ?? '');
  final _nameFocus = FocusNode();
  late final _lines = TextEditingController(text: [for (final i in widget.lines) i.raw].join('\n'));
  late final _steps = TextEditingController(text: widget.dish?.steps ?? '');
  late var _effort = widget.dish?.effort ?? _usualEffort;
  late var _servings = widget.dish?.servings ?? _usualServings;
  // von Hand gewählt, das ändert ein Link nicht mehr
  bool _ownEffort = false;
  bool _ownServings = false;
  FoodIdeas? _ideas;
  List<String> _names = const [];
  // was zuletzt aus einer Vorlage oder einem Link in die Zutaten kam; selbst Getipptes wird nie ersetzt
  var _filled = '';
  // dasselbe für Name und Schritte
  var _filledName = '';
  var _filledSteps = '';
  FromLink? _from;
  bool _asking = false;
  bool _signedIn = false;
  bool _cut = false;
  // die Seite nennt Mengen, aber nicht für wie viele
  bool _servingsOpen = false;
  // Mikas eigene Portionen, bis das Rezept andere nannte
  int? _replaced;
  // Zutaten, deren Menge die KI vielleicht falsch zugeordnet hat
  List<String> _unsure = const [];
  bool _busy = false;
  // erst nach dem ersten Tipp auf „Speichern“ sagen, was fehlt
  bool _tried = false;
  late final String _start;

  bool get _isNew => widget.dish == null;

  @override
  void initState() {
    super.initState();
    _start = _shape();
    for (final field in [_name, _lines, _steps]) {
      field.addListener(() => setState(() {}));
    }
    _loadIdeas();
    final asked = _isNew ? _askAccount() : null;
    if (widget.link != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await asked;
        if (mounted) await _askLink();
      });
    }
  }

  Future<void> _askLink() async {
    if (_asking) return;
    _asking = true;
    final from = await showLinkSheet(context, widget.recipes, link: _from?.page ?? widget.link, reads: _signedIn);
    _asking = false;
    if (from == null || !mounted) return;
    setState(() => _take(from));
    // bricht Mika dort ab, bleibt der Text wie ohne Server bei den Schritten
    if (_signedIn && from.text.isNotEmpty) await _askText(text: from.text, page: from.page);
  }

  Future<void> _askAccount() async {
    final signedIn = await widget.account?.signedIn() ?? false;
    if (mounted) setState(() => _signedIn = signedIn);
  }

  Future<void> _askText({String text = '', Uri? page}) async {
    if (_asking) return;
    _asking = true;
    final read = await showTextSheet(context, widget.db, widget.account!, text: text);
    _asking = false;
    if (read == null || !mounted) return;
    final (recipe, unsure) = read;
    setState(() {
      _take((page: page, recipe: recipe, text: ''));
      _unsure = unsure;
    });
  }

  void _take(FromLink from) {
    _unsure = const [];
    final recipe = from.recipe;
    // scheitert die zweite Seite, passt das Geholte der ersten nicht mehr zur Adresse
    final gone = recipe == null && _from != null && _from!.page != from.page;
    _cut = recipe?.cut ?? false;
    if (recipe != null || gone) {
      final own = _name.text.trim();
      if (own.isEmpty || own == _filledName) {
        _name.text = _filledName = (recipe?.name ?? '').characters.take(_maxName).string.trim();
      }
      _filled = _put(_lines, _filled, recipe?.ingredients ?? const [], _maxLines);
      if (!_ownEffort) _effort = recipe == null ? _usualEffort : Effort.cook;
      final named = recipe?.servings;
      _replaced = _ownServings && named != null && named != _servings ? _servings : null;
      _ownServings &= named == null;
      if (!_ownServings) _servings = recipe?.servings ?? _usualServings;
      _servingsOpen = recipe != null && recipe.servings == null && recipe.ingredients.isNotEmpty;
    }
    if (recipe != null || gone || from.text.isNotEmpty) {
      _filledSteps = _put(_steps, _filledSteps, recipe?.steps ?? from.text.split('\n'), _maxSteps);
    }
    _from = from;
  }

  // ersetzt Zeile für Zeile, was zuletzt so hineinkam; selbst Getipptes bleibt davor und dahinter stehen
  String _put(TextEditingController field, String last, List<String> fresh, int max) {
    final old = last.isEmpty ? <String>[] : last.split('\n');
    final before = <String>[];
    final after = <String>[];
    var own = before;
    for (final line in field.text.split('\n')) {
      if (!old.remove(line)) {
        own.add(line);
      } else if (line.isNotEmpty) {
        own = after;
      }
    }
    final around = [before.join('\n').trim(), after.join('\n').trim()];
    final text = fresh.join('\n').trim();
    final room = around.where((t) => t.isNotEmpty).fold(max, (left, t) => left - t.characters.length - 1);
    final piece = text.characters.take(room < 0 ? 0 : room).string.trim();
    _cut |= piece.length < text.length;
    field.text = [around.first, piece, around.last].where((t) => t.isNotEmpty).join('\n');
    return piece;
  }

  Future<void> _loadIdeas() async {
    final ideas = await loadFoodIdeas();
    final dishes = _isNew ? await widget.db.liveDishes() : const <Dish>[];
    final fits = await widget.db.ideasToSuggest(ideas);
    if (!mounted) return;
    setState(() {
      _ideas = ideas;
      _names = [
        for (final name in fits.starters())
          if (!dishes.any((d) => sameFood(d.name, name))) name,
      ];
    });
  }

  void _fill() {
    if (_lines.text.trim() != _filled) return;
    final idea = _ideas!.named(_name.text);
    if (_steps.text == _filledSteps) _steps.text = _filledSteps = idea?.steps ?? '';
    _filled = idea?.ingredients.join('\n') ?? '';
    _lines.text = _filled;
    if (idea != null) {
      _filledName = idea.name;
      _effort = idea.effort;
      _servings = idea.servings;
      _ownEffort = _ownServings = false;
      _replaced = null;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    _lines.dispose();
    _steps.dispose();
    super.dispose();
  }

  String _shape() =>
      [_name.text.trim(), _effort, _servings, _lines.text.trim(), _steps.text.trim(), _from?.page].join('\u0000');

  List<String> get _typedNames => [
    for (final line in _lines.text.split('\n'))
      if (line.trim().isNotEmpty) ingredientLine(line: line).name,
  ];

  void _addLine(String name) {
    final text = _lines.text.trimRight();
    _lines.text = text.isEmpty ? name : '$text\n$name';
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty) {
      setState(() => _tried = true);
      _nameFocus.requestFocus();
      return;
    }
    await _finish(() async {
      final id = await widget.db.saveDish(
        DishesCompanion(
          id: _isNew ? const Value.absent() : Value(widget.dish!.id),
          name: Value(_name.text.trim()),
          effort: Value(_effort),
          servings: Value(_servings),
          steps: Value(_steps.text.trim()),
          sourceUrl: Value.absentIfNull(_from?.page?.toString()),
        ),
        _lines.text,
      );
      return (id: id, deleted: false);
    });
  }

  Future<void> _delete() => _finish(() async {
    await widget.db.deleteDish(widget.dish!.id);
    return (id: widget.dish!.id, deleted: true);
  });

  Future<void> _finish(Future<Edited> Function() write) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final edited = await write();
      if (mounted) closeRoute<Edited>(context, edited);
    } catch (e) {
      logCause('Gericht nicht gespeichert', e);
      if (!mounted) return;
      setState(() => _busy = false);
      snack(context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;

    return EditorPage(
      title: _isNew ? 'Neues Gericht' : 'Gericht bearbeiten',
      changed: _shape() != _start,
      missing: _tried && _name.text.trim().isEmpty ? 'Gib dem Gericht noch einen Namen.' : null,
      onSave: _busy ? null : _save,
      children: [
        if (_isNew) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _busy ? null : _askLink,
                icon: Icon(Icons.link_rounded, size: iconSize(context)),
                label: const Text('Aus einem Link'),
              ),
              if (_signedIn)
                OutlinedButton.icon(
                  onPressed: _busy ? null : _askText,
                  icon: Icon(Icons.notes_rounded, size: iconSize(context)),
                  label: const Text('Aus einem Text'),
                ),
            ],
          ),
          const SizedBox(height: 12),
        ],
        if (_from case (:final page, :final recipe, text: _))
          Semantics(
            liveRegion: true,
            child: SoftNote(
              [
                if (recipe == null)
                  'Die Adresse von ${siteName(page!)} steht dann beim Gericht.'
                else
                  '${page == null ? 'Aus deinem Text' : 'Von ${siteName(page)}'}. '
                      'Schau drüber und ändere, was nicht passt.',
                if (_unsure.isNotEmpty)
                  'Bei ${_listed(_unsure)} bin ich mir mit der Menge nicht sicher. Vergleich sie mit deinem Text.',
                if (_cut) 'Der Text war zu lang, am Ende fehlt etwas.',
              ].join(' '),
            ),
          ),
        SectionCard(
          heading: 'Wie heißt es?',
          children: [
            if (_isNew && _from == null && _names.isNotEmpty) FillChips(names: _names, text: _name, onPicked: _fill),
            Semantics(
              label: 'Name',
              child: TextField(
                controller: _name,
                focusNode: _nameFocus,
                maxLength: _maxName,
                textCapitalization: TextCapitalization.sentences,
                // bricht in der Anzeige um, Enter schließt aber die Tastatur
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.done,
                maxLines: null,
                decoration: const InputDecoration(hintText: 'Der Name reicht schon', counterText: ''),
              ),
            ),
          ],
        ),
        SectionCard(
          heading: 'Wie viel Aufwand?',
          children: [
            EffortChips(
              at: _effort,
              onPicked: (e) => setState(() {
                _effort = e;
                _ownEffort = true;
              }),
            ),
            Text(
              'Es zählt nur, was du selbst tun musst, nicht die Zeit im Ofen. '
              'An schweren Tagen schlägt Kriegich nur vor, was wenig Aufwand macht.',
              style: type.bodySmall!.copyWith(color: p.inkSoft),
            ),
          ],
        ),
        SectionCard(
          heading: 'Zutaten',
          children: [
            Semantics(
              label: 'Zutaten, eine je Zeile',
              child: TextField(
                controller: _lines,
                minLines: 3,
                maxLines: null,
                maxLength: _maxLines,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  hintText: 'Eine je Zeile, zum Beispiel\n250 g Nudeln',
                  counterText: '',
                ),
              ),
            ),
            if (_ideas case final ideas?)
              AddChips(names: ideas.food.take(12).toList(), have: _typedNames, onAdd: _addLine),
            CountStepper(
              label: 'Portionen',
              count: _servings,
              min: 1,
              max: maxServings,
              text: (n) => 'für ${portions(n.toDouble())}',
              lessTip: 'Eine Portion weniger',
              moreTip: 'Eine Portion mehr',
              onChanged: (n) => setState(() {
                _servings = n;
                _ownServings = true;
                _servingsOpen = false;
                _replaced = null;
              }),
            ),
            if (_servingsOpen)
              Text(
                _from?.page == null
                    ? 'Im Text steht nicht klar, für wie viele Portionen die Mengen gelten.'
                    : 'Auf der Seite steht nicht, für wie viele Portionen die Mengen gelten.',
                style: type.bodySmall!.copyWith(color: p.inkSoft),
              ),
            if (_replaced case final own?)
              Text(
                'Du hattest ${portions(own.toDouble())} gewählt. Die Mengen gelten für $_servings, '
                'darum steht das jetzt hier.',
                style: type.bodySmall!.copyWith(color: p.inkSoft),
              ),
          ],
        ),
        SectionCard(
          heading: 'Schritte',
          children: [
            Semantics(
              label: 'Schritte, einer je Zeile',
              child: TextField(
                controller: _steps,
                minLines: 3,
                maxLines: null,
                maxLength: _maxSteps,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Einer je Zeile', counterText: ''),
              ),
            ),
          ],
        ),
        if (!_isNew)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : _delete,
              icon: Icon(Icons.delete_outline_rounded, size: iconSize(context)),
              label: const Text('Gericht löschen'),
            ),
          ),
      ],
    );
  }
}

class EffortChips extends StatelessWidget {
  const EffortChips({super.key, required this.at, required this.onPicked});

  final Effort at;
  final ValueChanged<Effort> onPicked;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final MapEntry(key: effort, value: label) in effortLabels.entries)
        PickChip(label, selected: at == effort, onSelected: (_) => onPicked(effort)),
    ],
  );
}
