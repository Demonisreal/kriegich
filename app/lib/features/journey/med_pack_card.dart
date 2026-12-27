import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../src/rust/api/journey.dart' show SupplyKind;
import '../../theme.dart';
import '../shell/section_page.dart';
import 'journey.dart';

const _calm = {SupplyKind.enough, SupplyKind.asNeeded, SupplyKind.areaOff};

// ein Mittel auf der Reiseseite: der Satz, der Rechenweg, und was sich tun lässt
class MedPackCard extends StatelessWidget {
  const MedPackCard({
    super.key,
    required this.med,
    required this.spare,
    required this.underWay,
    required this.onOrder,
    required this.onCount,
    required this.onTimes,
    required this.onOwn,
  });

  final JourneyMed med;
  final int spare;
  final bool underWay;
  final VoidCallback onOrder;
  final VoidCallback onCount;
  final VoidCallback onTimes;
  final VoidCallback onOwn;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final (:name, :pack, :slots, :ordered, med: _, order: _) = med;
    final supply = pack.supply;
    final due = !_calm.contains(supply.kind) || ownTooSmall(pack);
    final text = supplyText(pack, underWay: underWay);
    final how = reckoning(pack, dose: med.med.dose, slots: slots, spare: spare);
    final bold = type.bodyLarge!.copyWith(fontWeight: FontWeight.w800);
    // ohne ausgerechnete Zahl gibt die App keinen Rat
    final short = supply.kind == SupplyKind.missing && pack.need != null;
    final count =
        supply.kind == SupplyKind.recount ||
        supply.kind == SupplyKind.notCounted ||
        // das Rezept ist schon unterwegs oder es gibt keins, dann fehlt nur noch die neue Zählung
        (supply.kind == SupplyKind.missing && (!short || ordered || supply.open > 0 || supply.doseChanged));

    Widget button(IconData icon, String word, VoidCallback onTap) => OutlinedButton.icon(
      onPressed: onTap,
      icon: Icon(icon, size: iconSize(context)),
      label: Text(word, semanticsLabel: '$word, $name'),
    );

    return Panel(
      due: due,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text.rich(
            TextSpan(
              children: [
                TextSpan(text: text.isEmpty ? name : '$name:', style: bold),
                TextSpan(text: text.isEmpty ? ' ist bei Bedarf eingetragen.' : ' $text'),
              ],
            ),
            style: type.bodyLarge,
          ),
          if (how != null) ...[
            const SizedBox(height: 6),
            Text(how, style: type.bodyMedium!.copyWith(color: due ? p.playerSoft : p.inkSoft)),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (short && !ordered) button(Icons.add_rounded, 'Rezept holen', onOrder),
              if (count) button(Icons.tag_rounded, 'Zählen', onCount),
              if (supply.kind == SupplyKind.noTimes) button(Icons.edit_rounded, 'Eintragen', onTimes),
              button(Icons.edit_rounded, 'Eigene Stückzahl', onOwn),
            ],
          ),
        ],
      ),
    );
  }
}

// immer leer: eine Zahl im Feld sähe aus wie ein Vorschlag der App
class OwnPiecesDialog extends StatefulWidget {
  const OwnPiecesDialog({super.key, required this.name, required this.own, required this.onSave});

  final String name;
  final int? own;
  final Future<void> Function(int? count) onSave;

  @override
  State<OwnPiecesDialog> createState() => _OwnPiecesDialogState();
}

class _OwnPiecesDialogState extends State<OwnPiecesDialog> {
  final _count = TextEditingController();
  var _busy = false;
  String? _trouble;

  @override
  void dispose() {
    _count.dispose();
    super.dispose();
  }

  void _typed() {
    final count = int.tryParse(_count.text.trim());
    if (count == null || count < 0) return setState(() => _trouble = 'Schreib eine ganze Zahl.');
    _save(count);
  }

  Future<void> _save(int? count) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _trouble = null;
    });
    try {
      await widget.onSave(count);
      if (mounted) closeRoute(context);
    } catch (e) {
      logCause('Eigene Stückzahl nicht gespeichert', e);
      if (mounted) setState(() => _trouble = notSaved);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final own = widget.own;
    // sonst ginge der Dialog zu, bevor die Seite von der neuen Zahl weiß
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        title: const Text('Eigene Stückzahl'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${widget.name}: Wie viele packst du ein?${own == null ? '' : ' Bisher $own.'}'),
            const SizedBox(height: 12),
            Semantics(
              label: 'Stück',
              child: TextField(
                controller: _count,
                autofocus: true,
                maxLength: 4,
                keyboardType: TextInputType.number,
                // ein Minus oder Komma soll den Hinweis bringen statt still zu verschwinden
                inputFormatters: [FilteringTextInputFormatter.singleLineFormatter],
                decoration: InputDecoration(hintText: 'Anzahl', counterText: '', errorText: _trouble, errorMaxLines: 3),
                onSubmitted: (_) => _typed(),
              ),
            ),
            if (own != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: TextButton.icon(
                  onPressed: () => _save(null),
                  icon: Icon(Icons.close_rounded, size: iconSize(context)),
                  label: const Text('Ohne eigene Zahl'),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: const Text('Abbrechen')),
          TextButton(onPressed: _typed, child: const Text('Speichern')),
        ],
      ),
    );
  }
}
