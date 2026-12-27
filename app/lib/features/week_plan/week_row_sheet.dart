import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';
import '../today/today.dart';

// genau eins davon ist gesetzt, keins heißt „Weglassen“
typedef RowChoice = ({String? day, String? other, String? own});

const RowChoice dropRow = (day: null, other: null, own: null);

class WeekRowSheet extends StatefulWidget {
  const WeekRowSheet({
    super.key,
    required this.title,
    required this.line,
    required this.days,
    required this.others,
    required this.dish,
  });

  final String title;
  // Tag und Raum
  final String line;
  final List<String> days;
  final List<({String id, String name})> others;
  final bool dish;

  @override
  State<WeekRowSheet> createState() => _WeekRowSheetState();
}

enum _Part { day, other }

class _WeekRowSheetState extends State<WeekRowSheet> {
  final _own = TextEditingController();
  _Part? _part;

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  void _take(RowChoice choice) {
    // ein Doppeltipp schlösse sonst auch die Seite darunter
    if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context, choice);
  }

  void _takeOwn() {
    final name = _own.text.trim();
    if (name.isNotEmpty) _take((day: null, other: null, own: name));
  }

  Widget _button(IconData icon, String word, VoidCallback onTap, {bool? open}) => Semantics(
    expanded: open,
    child: OutlinedButton.icon(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52), alignment: Alignment.centerLeft),
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word),
    ),
  );

  void _toggle(_Part part) => setState(() => _part = _part == part ? null : part);

  Widget _chips(List<Widget> chips) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 4),
    child: Wrap(spacing: 8, runSpacing: 8, children: chips),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return SaveScope(
      changed: _own.text.trim().isNotEmpty,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(header: true, child: Text(widget.title, style: type.headlineSmall)),
                Text(widget.line, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                const SizedBox(height: 16),
                if (widget.days.isNotEmpty) ...[
                  _button(Icons.event_rounded, 'Anderer Tag', () => _toggle(_Part.day), open: _part == _Part.day),
                  if (_part == _Part.day)
                    _chips([
                      for (final d in widget.days)
                        MarkedChip(
                          Icons.event_rounded,
                          weekdayOf(d),
                          onPressed: () => _take((day: d, other: null, own: null)),
                        ),
                    ]),
                  const SizedBox(height: 8),
                ],
                _button(Icons.shuffle_rounded, 'Etwas anderes', () => _toggle(_Part.other), open: _part == _Part.other),
                if (_part == _Part.other) ...[
                  if (widget.others.isEmpty && !widget.dish)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Text('Gerade passt nichts anderes.', style: type.bodyLarge!.copyWith(color: p.inkSoft)),
                    ),
                  if (widget.others.isNotEmpty)
                    _chips([
                      for (final o in widget.others)
                        MarkedChip(
                          Icons.swap_horiz_rounded,
                          o.name,
                          onPressed: () => _take((day: null, other: o.id, own: null)),
                        ),
                    ]),
                  if (widget.dish)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Semantics(
                        label: 'Eigenes Gericht',
                        child: TextField(
                          controller: _own,
                          maxLength: 80,
                          textCapitalization: TextCapitalization.sentences,
                          textInputAction: TextInputAction.done,
                          decoration: InputDecoration(hint: SilentHint('Eigenes Gericht'), counterText: ''),
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (_) => _takeOwn(),
                        ),
                      ),
                    ),
                  if (widget.dish)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _takeOwn,
                        icon: Icon(Icons.check_rounded, size: iconSize(context)),
                        label: const Text('Eintragen'),
                      ),
                    ),
                ],
                const SizedBox(height: 8),
                _button(Icons.remove_circle_outline_rounded, 'Weglassen', () => _take(dropRow)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
