import 'package:material_ui/material_ui.dart';

import '../../theme.dart';
import '../shell/section_card.dart';
import '../shell/suggestions.dart' show SilentHint;
import 'climb.dart';

const whichPeak = 'Welcher Berg soll es sein?';

// gibt den gewählten Berg zurück
class PeaksScreen extends StatefulWidget {
  const PeaksScreen({super.key, required this.stand});

  final ClimbStand stand;

  @override
  State<PeaksScreen> createState() => _PeaksScreenState();
}

class _PeaksScreenState extends State<PeaksScreen> {
  var _words = '';
  // spielt für jeden Berg alle Tage nach, darum nicht bei jedem Buchstaben
  late final _open = widget.stand.allOpen();
  late final _byHeight = [...widget.stand.mountains]..sort((a, b) => a.top.compareTo(b.top));

  void _pick(Mountain m) => closeRoute(context, m);

  @override
  Widget build(BuildContext context) {
    final stand = widget.stand;
    final words = _words.trim().toLowerCase();
    final found = [
      for (final m in _byHeight)
        if ([m.name, for (final s in m.stages) s.name].any((name) => name.toLowerCase().contains(words))) m,
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Alle Berge')),
      body: ListView(
        padding: EdgeInsets.only(bottom: 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Semantics(
              label: 'Berg oder Ort suchen',
              child: TextField(
                autocorrect: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hint: const SilentHint('Berg oder Ort suchen'),
                  prefixIcon: Icon(Icons.search_rounded, color: Palette.of(context).inkSoft, size: iconSize(context)),
                ),
                onChanged: (words) => setState(() => _words = words),
              ),
            ),
          ),
          // am letzten Berg ist keiner mehr offen
          if (words.isEmpty && _open.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => _pick(anyOf(_open)),
                  icon: Icon(Icons.shuffle_rounded, size: iconSize(context)),
                  label: const Text('Such du aus'),
                ),
              ),
            ),
          if (found.isEmpty)
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: SoftNote('Diesen Berg gibt es hier nicht.'),
            ),
          for (final m in found)
            PeakRow(key: ValueKey(m.id), mountain: m, stand: stand, onTap: _open.contains(m) ? () => _pick(m) : null),
        ],
      ),
    );
  }
}

class PeakRow extends StatelessWidget {
  const PeakRow({super.key, required this.mountain, required this.stand, required this.onTap});

  final Mountain mountain;
  final ClimbStand stand;
  final VoidCallback? onTap;

  String get _line {
    final now = stand.climb.now;
    if (now?.peak == mountain.id && !now!.top) return 'Hier bist du gerade, auf ${metersOf(now.height)}.';
    for (final b in stand.climb.begun) {
      if (b.peak == mountain.id) return 'Du bist dort auf ${metersOf(b.height)}.';
    }
    if (stand.summited(mountain)) return 'Oben gewesen.';
    final valley = mountain.stages.first;
    return mountain.line ?? 'Los geht es ${valley.at ?? 'in ${valley.name}'}.';
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final soft = Palette.of(context).inkSoft;
    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 60),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${mountain.name}, ${metersOf(mountain.top)}', style: type.titleMedium),
                        Text(_line, style: type.bodySmall!.copyWith(color: soft)),
                      ],
                    ),
                  ),
                  if (onTap != null) Icon(Icons.chevron_right_rounded, color: soft),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
