import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../shell/suggestions.dart';

// Vorschläge zum Antippen, darunter ein eigenes Feld; null, solange nichts Brauchbares da steht
class NumberPicks extends StatefulWidget {
  const NumberPicks({
    super.key,
    required this.label,
    required this.names,
    required this.min,
    required this.max,
    required this.value,
    required this.onChanged,
    this.unit = '',
  });

  final String label;
  final Map<int, String> names;
  final int min;
  final int max;
  final int? value;
  final ValueChanged<int?> onChanged;
  final String unit;

  @override
  State<NumberPicks> createState() => _NumberPicksState();
}

class _NumberPicksState extends State<NumberPicks> {
  late final _own = TextEditingController(
    text: widget.value == null || widget.names.containsKey(widget.value) ? '' : '${widget.value}',
  );
  var _off = false;

  @override
  void dispose() {
    _own.dispose();
    super.dispose();
  }

  void _pick(int n) {
    FocusScope.of(context).unfocus();
    _own.clear();
    setState(() => _off = false);
    widget.onChanged(n);
  }

  void _typed(String text) {
    final n = int.tryParse(text);
    final fits = n != null && n >= widget.min && n <= widget.max;
    setState(() => _off = text.isNotEmpty && !fits);
    widget.onChanged(fits ? n : null);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final MapEntry(key: n, value: name) in widget.names.entries)
            PickChip(
              name,
              spoken: '${widget.label}: $name',
              selected: _own.text.isEmpty && widget.value == n,
              onSelected: (_) => _pick(n),
            ),
        ],
      ),
      const SizedBox(height: 10),
      Semantics(
        label: '${widget.label}, eigene Zahl',
        child: TextField(
          controller: _own,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly, LengthLimitingTextInputFormatter(3)],
          decoration: InputDecoration(
            hint: const SilentHint('Andere Zahl'),
            suffixText: widget.unit.isEmpty ? null : widget.unit,
            helperText: _off ? 'Das geht von ${widget.min} bis ${widget.max}.' : null,
            helperMaxLines: 3,
          ),
          onChanged: _typed,
        ),
      ),
    ],
  );
}
