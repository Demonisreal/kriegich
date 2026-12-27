import 'package:material_ui/material_ui.dart';

import '../../symbols.dart';
import '../../theme.dart';

class SettingsGroup extends StatelessWidget {
  const SettingsGroup(this.name, {super.key, required this.rows});

  final String name;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Heading(name, padding: const EdgeInsets.fromLTRB(4, 14, 4, 7)),
        Material(
          color: p.chip,
          borderRadius: const BorderRadius.all(Radius.circular(18)),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Column(
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0)
                    Divider(height: 1, thickness: 1, indent: 14, endIndent: 14, color: p.ring.withValues(alpha: 0.35)),
                  row,
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class SettingsRow extends StatelessWidget {
  const SettingsRow({super.key, required this.sym, required this.name, required this.status, required this.onTap});

  final Sym sym;
  final String name;
  // null, solange noch geladen wird
  final String? status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            child: Row(
              children: [
                SizedBox(
                  width: 32,
                  child: Center(
                    child: Symbol(sym, size: 27, ink: p.ink, spark: p.chip),
                  ),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: type.titleMedium),
                      Text(status ?? '', style: type.bodySmall!.copyWith(color: p.inkSoft)),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right_rounded, size: 18, color: p.inkSoft),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
