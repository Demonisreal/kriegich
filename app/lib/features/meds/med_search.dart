import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import 'med_list.dart';

// erster Schritt beim neuen Medikament; onPick mit null übernimmt den getippten Namen
class MedSearch extends StatefulWidget {
  const MedSearch({super.key, required this.meds, required this.onPick});

  final List<KnownMed> meds;
  final void Function(KnownMed? med, String typed) onPick;

  @override
  State<MedSearch> createState() => _MedSearchState();
}

class _MedSearchState extends State<MedSearch> {
  final _typed = TextEditingController();

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final typed = _typed.text.trim();
    final found = searchMeds(widget.meds, typed);
    final often = typed.isEmpty
        ? [for (final name in oftenPicked) ...widget.meds.where((m) => m.name == name)]
        : const <KnownMed>[];

    Widget row(KnownMed m) => ListTile(
      contentPadding: EdgeInsets.zero,
      minTileHeight: 56,
      title: Text(m.name, style: type.titleMedium),
      subtitle: m.brands.isEmpty ? null : Text(m.brands.join(', '), style: type.bodySmall!.copyWith(color: p.inkSoft)),
      onTap: () => widget.onPick(m, typed),
    );

    return ListView(
      padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        Semantics(
          label: 'Medikament suchen',
          child: TextField(
            controller: _typed,
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: 'Wirkstoff oder Handelsname',
              counterText: '',
              prefixIcon: Icon(Icons.search_rounded, color: p.inkSoft, size: iconSize(context)),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: 8),
        // vor den Treffern, damit es auch über der Tastatur zu sehen ist
        ListTile(
          contentPadding: EdgeInsets.zero,
          minTileHeight: 56,
          leading: Icon(Icons.add_rounded, color: p.ink, size: iconSize(context, 24)),
          title: Text('Anderes Medikament', style: type.titleMedium),
          subtitle: Text(
            typed.isEmpty ? 'Name und Stärke selbst eintragen' : '„$typed“ übernehmen',
            style: type.bodySmall!.copyWith(color: p.inkSoft),
          ),
          onTap: () => widget.onPick(null, typed),
        ),
        if (often.isNotEmpty) ...[
          const Heading('Häufige Medikamente'),
          for (final m in often) row(m),
          const Heading('Alle von A bis Z'),
        ],
        if (found.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text('Nicht in der Liste.', style: type.bodyLarge!.copyWith(color: p.inkSoft)),
          ),
        for (final m in found)
          if (!often.contains(m)) row(m),
      ],
    );
  }
}
