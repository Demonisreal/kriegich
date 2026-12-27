import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../recipe/recipe_site.dart';
import '../../src/rust/api/food.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';

// recipe fehlt, wenn die Seite keins hergab; text ist dann, was aus der Zwischenablage kam
// ohne page kam das Rezept aus einem Text
typedef FromLink = ({Uri? page, RecipeDraft? recipe, String text});

const _noLink = 'Das ist keine Adresse. Meist fängt sie mit https:// an.';
const _hitches = {
  RecipeHitch.offline: 'Gerade kein Netz, oder die Adresse stimmt nicht. Von Hand geht es trotzdem.',
  RecipeHitch.slow: 'Die Seite antwortet gerade nicht. Versuch es noch mal, oder trag es von Hand ein.',
  RecipeHitch.closed: 'Die Seite lässt sich hier nicht öffnen. Du kannst es von Hand eintragen.',
  RecipeHitch.umlaut: 'Seiten mit ä, ö oder ü im Namen kann ich nicht öffnen. Du kannst es von Hand eintragen.',
  RecipeHitch.noRecipe: 'Auf der Seite steht kein Rezept, das ich lesen kann. Du kannst es von Hand eintragen.',
};

Future<FromLink?> showLinkSheet(BuildContext context, RecipeSite recipes, {Uri? link, bool reads = false}) =>
    showModalBottomSheet<FromLink>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => LinkSheet(recipes: recipes, link: link, reads: reads),
    );

class LinkSheet extends StatefulWidget {
  const LinkSheet({super.key, required this.recipes, this.link, this.reads = false});

  final RecipeSite recipes;
  final Uri? link;
  // der eigene Server kann einen eingefügten Text lesen
  final bool reads;

  @override
  State<LinkSheet> createState() => _LinkSheetState();
}

class _LinkSheetState extends State<LinkSheet> {
  late final _address = TextEditingController(text: widget.link?.toString());
  String? _hint;
  bool _busy = false;
  // die Seite gab nichts her, dann geht es von Hand weiter
  bool _dry = false;
  // liegt ein zweites Sheet darüber, wartet das Rezept, bis dieses wieder oben ist
  FromLink? _found;

  @override
  void initState() {
    super.initState();
    _address.addListener(() => setState(() {}));
  }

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
    _address.dispose();
    super.dispose();
  }

  Future<String> _copied() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text?.trim() ?? '';

  Future<void> _pasteAddress() async {
    final link = linkIn(await _copied());
    if (!mounted) return;
    if (link != null) _address.text = '$link';
    setState(() {
      _hint = link == null
          ? 'In der Zwischenablage steht keine Adresse. Kopier sie im Browser oder tipp sie hier ein.'
          : null;
      _dry = false;
    });
  }

  Future<void> _fetch() async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    final page = linkIn(_address.text);
    setState(() {
      _dry = false;
      _busy = page != null;
      _hint = page == null ? _noLink : 'Holt das Rezept …';
    });
    if (page == null) return;
    try {
      final recipe = await widget.recipes.fetch(page);
      if (mounted) _close((page: page, recipe: recipe, text: ''));
    } on RecipeError catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _dry = true;
        _hint = widget.reads && e.hitch == RecipeHitch.noRecipe
            ? 'Auf der Seite steht kein Rezept, das ich lesen kann. Kopier den Text dort und füg ihn hier ein.'
            : _hitches[e.hitch];
      });
    }
  }

  // geht das Sheet schon zu, träfe ein zweites pop den Editor darunter
  void _close(FromLink from) {
    _found = from;
    if (ModalRoute.of(context)!.isCurrent) Navigator.pop(context, from);
  }

  void _byHand([String text = '']) {
    final page = linkIn(_address.text);
    if (page == null) {
      setState(() => _hint = _noLink);
    } else {
      _close((page: page, recipe: null, text: visibleText(text: text)));
    }
  }

  Future<void> _pasteText() async {
    final text = await _copied();
    if (!mounted) return;
    // meist liegt dort noch die Adresse von eben
    if (text.isEmpty || !text.contains(RegExp(r'\s'))) {
      setState(() => _hint = 'Kopier zuerst den Text auf der Seite und komm dann hierher zurück.');
    } else {
      _byHand(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);

    return FormSheet(
      // Zurück beim Laden bricht ab
      changed: !_busy && _address.text != (widget.link?.toString() ?? ''),
      foot: FilledButton.icon(
        onPressed: _busy || _address.text.trim().isEmpty ? null : _fetch,
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.download_rounded, size: iconSize(context)),
        label: const Text('Kochrezept laden'),
      ),
      children: [
        Semantics(header: true, child: Text('Rezept aus einem Link', style: type.headlineSmall)),
        const SizedBox(height: 8),
        // statt der Erklärung, bei großer Schrift läge die Meldung sonst unter dem Rand
        if (_hint case final hint?)
          Semantics(liveRegion: true, child: Text(hint, style: type.bodyLarge))
        else
          Text(
            'Kriegich liest die Seite einmal und füllt damit das Gericht aus, ohne Bilder. '
            'Die Seite sieht dabei deine IP-Adresse.',
            style: type.bodyLarge!.copyWith(color: p.inkSoft),
          ),
        if (_dry) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _byHand,
                icon: Icon(Icons.edit_rounded, size: iconSize(context)),
                label: const Text('Von Hand eintragen'),
              ),
              OutlinedButton.icon(
                onPressed: _pasteText,
                icon: Icon(Icons.notes_rounded, size: iconSize(context)),
                label: const Text('Text einfügen'),
              ),
            ],
          ),
        ],
        const SizedBox(height: 16),
        Semantics(
          label: 'Adresse der Seite',
          child: TextField(
            controller: _address,
            enabled: !_busy,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _fetch(),
            decoration: const InputDecoration(hintText: 'https://…'),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _busy ? null : _pasteAddress,
            icon: Icon(Icons.content_paste_rounded, size: iconSize(context)),
            label: const Text('Adresse einfügen'),
          ),
        ),
      ],
    );
  }
}
