import 'package:material_ui/material_ui.dart';

import '../../symbols.dart';
import '../../theme.dart';

// alle Kachelfarben an einer Stelle: Grund, Stand und zweiter Ton im Symbol
(Color, Color, Color) _colors(Palette p, bool due) =>
    due ? (p.player, p.playerSoft, apricot) : (p.chip, p.inkSoft, apricot);

class MoreTile extends StatelessWidget {
  const MoreTile({
    super.key,
    required this.sym,
    required this.name,
    required this.status,
    required this.onTap,
    this.due = false,
    this.height = 112,
    this.symbol = 44,
    this.wide = false,
  });

  final Sym sym;
  final String name;
  // null, solange noch geladen wird; die Kachel öffnet ihre Seite trotzdem
  final String? status;
  final bool due;
  final double height;
  final double symbol;
  // Symbol links neben dem Text, wenn nur eine Spalte passt
  final bool wide;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (ground, soft, spark) = _colors(p, due);
    final size = wide ? 40.0 : symbol;
    // sonst stünde die Form rechts von der Textkante
    final icon = Transform.translate(
      offset: Offset(-sym.left * size / 48, 0),
      child: Symbol(sym, size: size, ink: p.ink, spark: spark),
    );
    final words = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // bei 200 % Schrift bräche „Gesundheitsakte“ sonst mitten im Wort
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            name,
            style: type.titleMedium!.copyWith(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(height: 1),
        // ganz ausgeschrieben, die Kachel daneben wächst mit
        Text(
          status ?? '',
          style: type.bodySmall!.copyWith(color: soft, fontWeight: due ? FontWeight.w600 : null, height: 1.2),
        ),
      ],
    );
    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Material(
          color: ground,
          borderRadius: const BorderRadius.all(Radius.circular(20)),
          child: InkWell(
            onTap: onTap,
            borderRadius: const BorderRadius.all(Radius.circular(20)),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: wide ? 72 : height),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(15, 12, 12, 12),
                child: wide
                    ? Row(
                        children: [
                          SizedBox(width: 40, child: icon),
                          const SizedBox(width: 12),
                          Expanded(child: words),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [icon, const SizedBox(height: 6), words],
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
