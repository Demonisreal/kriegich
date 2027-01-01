import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/ai_told.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/medical_words.dart';
import '../../src/rust/api/food.dart';
import '../../sync/account.dart';
import '../../sync/api.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/ai_notice.dart';

// mehr nimmt der Server nicht an
const _maxText = 20000;

const _sent = [
  'Der Text geht an deinen Server. Der fragt damit Claude, eine KI der Firma Anthropic. Sonst geht nichts mit.',
  'Kriegich und dein Server heben die Anfrage nicht auf. Anthropic löscht sie nach eigenen Angaben nach spätestens '
      '30 Tagen, in Ausnahmen später.',
  'Am besten steht nur das Rezept im Text, keine Namen und keine Nachricht drumherum. Steht ein Medikament darin, '
      'fragt Kriegich vorher.',
];

// dazu die Zutaten, bei denen die Menge unsicher ist
typedef TextRecipe = (RecipeDraft, List<String>);

// text steht schon im Feld, verschickt wird er erst mit dem Knopf
Future<TextRecipe?> showTextSheet(BuildContext context, AppDb db, Account account, {String text = ''}) =>
    showModalBottomSheet<TextRecipe>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => TextSheet(db: db, account: account, text: text),
    );

class TextSheet extends StatefulWidget {
  const TextSheet({super.key, required this.db, required this.account, this.text = ''});

  final AppDb db;
  final Account account;
  final String text;

  @override
  State<TextSheet> createState() => _TextSheetState();
}

class _TextSheetState extends State<TextSheet> {
  late final _text = TextEditingController(text: widget.text);
  // solange der Server gefragt ist; complete() bricht ab
  Completer<void>? _asking;
  bool _open = false;
  String? _hint;
  // das Mittel im Text, wegen dem nichts verschickt wurde
  String? _drug;
  final _harmless = <String>{};
  // liegt etwas anderes darüber, wartet das Rezept, bis das Blatt wieder oben ist
  TextRecipe? _found;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.of(context)!.isCurrent && _found != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _close(_found!);
      });
    }
  }

  @override
  void dispose() {
    _asking?.complete();
    _text.dispose();
    super.dispose();
  }

  void _close(TextRecipe recipe) {
    _found = recipe;
    if (ModalRoute.of(context)!.isCurrent) Navigator.pop(context, recipe);
  }

  void _stop() {
    final asking = _asking;
    if (asking == null) return;
    setState(() => _asking = null);
    asking.complete();
  }

  Future<void> _paste() async {
    final copied = (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';
    if (!mounted) return;
    setState(() {
      _drug = null;
      _hint = copied.isEmpty ? 'In der Zwischenablage steht kein Text. Kopier zuerst das Rezept.' : null;
      if (copied.isNotEmpty) _text.text = [_text.text.trim(), copied].where((t) => t.isNotEmpty).join('\n');
    });
  }

  Future<bool> _agreed() async {
    if (await widget.db.told(AiTold.recipe)) return mounted;
    if (!mounted || await showSent(context, _sent) == null) return false;
    await widget.db.noteTold(AiTold.recipe);
    return mounted;
  }

  Future<void> _go() async {
    if (_open || _asking != null) return;
    final text = visibleText(text: _text.text).trim();
    if (text.characters.length > _maxText) {
      return setState(() {
        _drug = null;
        _hint = 'Der Text ist zu lang. Lass nur das Rezept stehen.';
      });
    }
    FocusScope.of(context).unfocus();
    _open = true;
    try {
      final drug = (await widget.db.drugWords()).inText(text, harmless: _harmless);
      if (!mounted) return;
      setState(() => _drug = drug);
      if (drug != null) return;
      if (!await _agreed()) return;
    } catch (e) {
      logCause('Hinweis zum Rezepttext ging nicht', e);
      if (mounted) setState(() => _hint = _hintFor(e));
      return;
    } finally {
      _open = false;
    }
    await _ask(text);
  }

  Future<void> _ask(String text) async {
    final asking = Completer<void>();
    setState(() {
      _asking = asking;
      _hint = null;
    });
    TextRecipe? recipe;
    String? hint;
    try {
      final read = await widget.account.recipe(RecipeReq(text: text), stop: asking.future);
      recipe = recipeFromAnswer(
        text: text,
        name: read.name,
        servings: read.servings,
        ingredients: [
          for (final (:amount, :unit, :name) in read.ingredients)
            ReadIngredient(amount: amount, unit: unit, name: name),
        ],
        steps: read.steps,
      );
      if (recipe == null) hint = _hintFor(const ApiError('ai_unreadable'));
    } catch (e) {
      if (!mounted || !identical(asking, _asking)) return;
      logCause('Rezepttext nicht gelesen', e);
      hint = _hintFor(e);
    }
    if (!mounted || !identical(asking, _asking)) return;
    setState(() {
      _asking = null;
      _hint = hint;
    });
    if (recipe != null) _close(recipe);
  }

  String _hintFor(Object e) => switch (e) {
    ApiError(code: 'ai_off') => 'Dein Server liest gerade keine Rezepte. $byHand',
    ApiError(code: 'too_large') => 'Der Text ist zu lang. Lass nur das Rezept stehen.',
    _ => aiHint(e, unreadable: 'In dem Text habe ich kein Rezept gefunden.'),
  };

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final icon = iconSize(context);
    final busy = _asking != null;
    return ValueListenableBuilder(
      valueListenable: _text,
      builder: (context, typed, field) => FormSheet(
        changed: typed.text.trim() != widget.text.trim(),
        foot: busy
            ? OutlinedButton.icon(
                onPressed: _stop,
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.close_rounded, size: icon),
                label: const Text('Abbrechen'),
              )
            : FilledButton.icon(
                onPressed: typed.text.trim().isEmpty ? null : _go,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.notes_rounded, size: icon),
                label: const Text('Rezept lesen'),
              ),
        children: [
          Semantics(header: true, child: Text('Rezept aus einem Text', style: type.headlineSmall)),
          const SizedBox(height: 8),
          if (busy)
            Semantics(liveRegion: true, child: Text('Kriegich liest das Rezept …', style: type.bodyLarge))
          else if (_drug case final drug?) ...[
            Semantics(
              liveRegion: true,
              child: Text(
                'Im Text steht „$drug“. Medikamente schickt Kriegich nicht an Claude. Nimm es heraus und tipp noch mal.',
                style: type.bodyLarge,
              ),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  _harmless.add(drug);
                  _go();
                },
                icon: Icon(Icons.check_rounded, size: icon),
                label: const Text('Das ist kein Medikament'),
              ),
            ),
          ] else if (_hint case final hint?)
            Semantics(liveRegion: true, child: Text(hint, style: type.bodyLarge))
          else
            Text(
              'Füg den kopierten Text ein. Kriegich füllt damit Zutaten, Portionen und Schritte aus.',
              style: type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft),
            ),
          const SizedBox(height: 16),
          field!,
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: busy ? null : _paste,
              icon: Icon(Icons.content_paste_rounded, size: icon),
              label: const Text('Text einfügen'),
            ),
          ),
        ],
      ),
      child: Semantics(
        label: 'Text vom Rezept',
        child: TextField(
          controller: _text,
          enabled: !busy,
          minLines: 4,
          maxLines: 10,
          keyboardType: TextInputType.multiline,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Zutaten und Schritte, so wie du sie kopiert hast'),
        ),
      ),
    );
  }
}
