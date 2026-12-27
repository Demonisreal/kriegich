import 'package:material_ui/material_ui.dart';

import '../../notify/notifier.dart' show rowPayload, stockPayload;
import '../../theme.dart';
import 'today.dart';

const spotGone = 'Das steht heute nicht mehr an.';

bool isRow(String? payload) =>
    (payload?.startsWith(rowPayload) ?? false) || (payload?.startsWith(stockPayload) ?? false);

// die Zeile auf „Heute“ zu einer Meldung; was noch offen ist, geht vor
String? rowOf(Today today, String payload) {
  final stock = payload.startsWith(stockPayload);
  final rows = {
    for (final m in today.meds) 'med-${m.med.id}': stock ? m.canOrder : !m.done,
    for (final t in today.open) t.task.id: true,
    for (final t in today.done) t.task.id: false,
  };
  final ids = payload.substring(payload.indexOf(':') + 1).split(',').where(rows.containsKey);
  return ids.where((id) => rows[id]!).firstOrNull ?? ids.firstOrNull;
}

// rahmt die Zeile, zu der ein Tipp auf eine Meldung geführt hat
class Spot extends StatelessWidget {
  const Spot({super.key, required this.lit, required this.child});

  final bool lit;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ink = Palette.of(context).ink;
    return Stack(
      children: [
        child,
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              opacity: lit ? 1 : 0,
              duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 200),
              curve: easeOutStrong,
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 8),
                // eine Fläche nähme dem Titel in „now“ den Kontrast
                decoration: BoxDecoration(
                  border: Border.all(color: ink, width: 2),
                  borderRadius: const BorderRadius.all(Radius.circular(14)),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

Element? litRow(BuildContext root) => _below(root as Element, (w) => w is Spot && w.lit);

// die Zeile selbst, nicht ihr Haken und nicht der Satz zum Vorrat
Element? rowTap(Element row) => _below(row, (w) => w is InkWell);

Element? _below(Element root, bool Function(Widget) wanted) {
  Element? found;
  void look(Element at) {
    if (found != null) return;
    wanted(at.widget) ? found = at : at.visitChildElements(look);
  }

  look(root);
  return found;
}
