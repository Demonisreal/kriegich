import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart' show Area;
import '../../src/rust/api/food.dart' show nameKey;
import '../../src/rust/api/wardrobe.dart' show ClothPart;
import '../../theme.dart';
import '../today/track.dart';
import 'section_card.dart';

typedef TickItem = ({
  String name,
  int? count,
  String? group,
  bool done,
  // so viele davon kommen aus dem Kleiderschrank
  ({ClothPart part, int count})? cloth,
});

List<TickItem> tickList(String json) => [
  for (final t in (jsonDecode(json) as List).cast<Map<String, dynamic>>())
    (
      name: t['name'] as String,
      count: t['count'] as int?,
      group: t['group'] as String?,
      done: t['done'] as bool,
      cloth: switch (t['cloth']) {
        {'part': final String part, 'count': final int count} => (part: ClothPart.values.byName(part), count: count),
        _ => null,
      },
    ),
];

String tickJson(List<TickItem> list) => jsonEncode([
  for (final t in list)
    {
      'name': t.name,
      'count': ?t.count,
      'group': ?t.group,
      'done': t.done,
      if (t.cloth case (:final part, :final count)) 'cloth': {'part': part.name, 'count': count},
    },
]);

bool sameTick(String a, String b) => nameKey(name: a) == nameKey(name: b);

// auf 0 steht, was schon ganz aus dem Kleiderschrank kommt; die Zeile merkt sich nur die Zahl
bool onList(TickItem t) => (t.count ?? 1) > 0;

String tickText(TickItem t) => t.count == null ? t.name : '${t.name}, ${t.count}';

// Liste zum Abhaken nach Gruppen; Abgehaktes bleibt an seinem Platz, sonst rückt beim Packen alles nach
class TickList extends StatefulWidget {
  const TickList({
    super.key,
    required this.list,
    this.groups = const [],
    required this.area,
    required this.onTick,
    required this.onDrop,
  });

  final List<TickItem> list;
  // in dieser Reihenfolge, was keine davon hat, steht ohne Überschrift am Ende
  final List<String> groups;
  final Area area;
  final ValueChanged<TickItem> onTick;
  // false heißt, es ließ sich nicht löschen und steht wieder da
  final Future<bool> Function(TickItem) onDrop;

  @override
  State<TickList> createState() => _TickListState();
}

class _TickListState extends State<TickList> {
  // weggewischt, aber noch nicht aus der Liste
  final _gone = <String>{};
  final _taps = TapPause(across: const Duration(milliseconds: 400));

  @override
  void didUpdateWidget(TickList old) {
    super.didUpdateWidget(old);
    _gone.removeWhere((name) => !widget.list.any((t) => t.name == name));
  }

  Future<void> _drop(TickItem t) async {
    setState(() => _gone.add(t.name));
    final dropped = await widget.onDrop(t);
    if (!dropped && mounted) setState(() => _gone.remove(t.name));
  }

  @override
  Widget build(BuildContext context) {
    final there = [
      for (final t in widget.list)
        if (!_gone.contains(t.name)) t,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in [...widget.groups, null])
          if (there.where((t) => (widget.groups.contains(t.group) ? t.group : null) == group).toList() case final rows
              when rows.isNotEmpty) ...[
            if (group != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Heading(group, padding: groupHeading),
              ),
            for (final t in rows) _row(context, t),
          ],
      ],
    );
  }

  Widget _row(BuildContext context, TickItem t) {
    final p = Palette.of(context);
    final text = tickText(t);
    return Dismissible(
      key: ValueKey('swipe-${t.name}'),
      onDismissed: (_) => _drop(t),
      child: TickRow(
        text: text,
        done: t.done,
        area: widget.area,
        onTap: () => widget.onTick(t),
        more: IconButton(
          tooltip: '${t.name} von der Liste nehmen',
          onPressed: () {
            if (!_taps.blocks('drop')) _drop(t);
          },
          icon: Icon(Icons.close_rounded, size: iconSize(context), color: p.inkSoft),
        ),
      ),
    );
  }
}

class TickRow extends StatelessWidget {
  const TickRow({
    super.key,
    required this.text,
    required this.done,
    required this.area,
    required this.onTap,
    this.more,
  });

  final String text;
  final bool done;
  final Area area;
  final VoidCallback onTap;
  final Widget? more;

  @override
  Widget build(BuildContext context) => TrackRow(
    area: area,
    cover: false,
    title: text,
    meta: '',
    titleColor: done ? Palette.of(context).inkSoft : null,
    struck: done,
    onTap: onTap,
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ?more,
        CheckRing(done: done, label: done ? '$text, abgehakt. Zurücknehmen' : '$text abhaken', onTap: onTap),
      ],
    ),
  );
}
