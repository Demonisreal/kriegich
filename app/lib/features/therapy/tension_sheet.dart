import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../src/rust/api/therapy.dart' show skillBand;
import '../../symbols.dart';
import '../../theme.dart';
import '../help/hotlines.dart';
import '../history/form_sheet.dart';
import '../history/labels.dart';
import '../history/scale_part.dart';
import '../shell/suggestions.dart' show skillsHigh;
import 'skills_screen.dart';

Future<void> showTensionSheet(BuildContext context, AppDb db, {DateTime Function() now = DateTime.now}) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: modalMotion(context),
      builder: (_) => TensionSheet(db: db, now: now()),
    );

// nach dem Speichern stehen im selben Sheet die Skills der Stufe
class TensionSheet extends StatefulWidget {
  const TensionSheet({super.key, required this.db, required this.now});

  final AppDb db;
  final DateTime now;

  @override
  State<TensionSheet> createState() => _TensionSheetState();
}

class _TensionSheetState extends State<TensionSheet> {
  int? _tension;
  late final When _now = (yesterday: false, time: TimeOfDay.fromDateTime(widget.now));
  late var _when = _now;
  String? _saved;
  var _high = false;
  List<Skill> _skills = const [];
  var _busy = false;
  var _failed = false;

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final tension = _tension!;
      final threshold = (await widget.db.prefs()).tensionAt;
      final skills = await widget.db.liveSkills();
      final id = await widget.db.addTension(whenAt(widget.now, _when), tension);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _saved = id;
        _high = skillBand(value: tension, threshold: threshold);
        _skills = skills;
      });
    } catch (e) {
      logCause('Spannung nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  Future<void> _undo() async {
    final id = _saved!;
    setState(() {
      _saved = null;
      _failed = false;
    });
    try {
      await widget.db.deleteTension(id);
    } catch (e) {
      logCause('Spannung nicht zurückgenommen', e);
      if (!mounted) return;
      setState(() {
        _saved = id;
        _failed = true;
      });
    }
  }

  Future<void> _openSkills() async {
    await openSkills(context, widget.db);
    final skills = await widget.db.liveSkills();
    if (mounted) setState(() => _skills = skills);
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: p.inkSoft);
    final flat = TextButton.styleFrom(padding: const EdgeInsets.only(right: 12));
    const wide = Size.fromHeight(52);

    if (_saved == null) {
      return FormSheet(
        changed: _tension != null || _when != _now,
        busy: _busy,
        failed: _failed,
        foot: FilledButton.icon(
          onPressed: _tension == null || _busy ? null : _save,
          style: FilledButton.styleFrom(minimumSize: wide),
          icon: Icon(Icons.check_rounded, size: iconSize(context)),
          label: const Text('Speichern'),
        ),
        children: [
          Semantics(header: true, child: Text(addTensionText, style: type.headlineSmall)),
          const SizedBox(height: 4),
          Text('Nötig ist nur der Wert.', style: soft),
          const Heading('Spannung von 0 bis 100'),
          ScaleChips(
            about: tensionHeading,
            max: 100,
            step: 10,
            columns: 4,
            height: 56,
            picked: _tension,
            onPick: (n) => setState(() => _tension = n),
          ),
          const Heading('Wann'),
          WhenRow(now: widget.now, when: _when, onChanged: (w) => setState(() => _when = w)),
        ],
      );
    }

    final own = [
      for (final s in _skills)
        if (s.high == _high) s,
    ];
    final hints = own.isEmpty && _high;
    final links = Wrap(
      spacing: 12,
      children: [
        TextButton.icon(
          onPressed: _openSkills,
          style: flat,
          icon: Icon(Icons.list_rounded, size: iconSize(context)),
          label: Text(own.isEmpty ? 'Skills eintragen' : 'Alle Skills'),
        ),
        if (_high)
          TextButton.icon(
            onPressed: () => openHotlines(context, db: widget.db),
            style: flat,
            icon: Symbol(Sym.help, size: iconSize(context), ink: p.ink, spark: p.chip),
            label: const Text('Hilfe'),
          ),
      ],
    );
    return FormSheet(
      failed: _failed,
      foot: FilledButton.icon(
        onPressed: () => Navigator.pop(context),
        style: FilledButton.styleFrom(minimumSize: wide),
        icon: Icon(Icons.check_rounded, size: iconSize(context)),
        label: const Text('Fertig'),
      ),
      children: [
        Semantics(header: true, child: Text('$tensionHeading $_tension', style: type.headlineSmall)),
        // eine Snackbar läge unter diesem Sheet
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          children: [
            Semantics(liveRegion: true, child: Text('Eingetragen.', style: soft)),
            TextButton(
              onPressed: _undo,
              style: flat,
              child: const Text('Rückgängig', semanticsLabel: 'Eintrag zurücknehmen'),
            ),
          ],
        ),
        // unter den Vorschlägen rutschte „Hilfe“ bei großer Schrift aus dem Bild
        if (hints) links,
        const Heading('Das kann helfen', padding: EdgeInsets.only(top: 12, bottom: 4)),
        if (hints) ...[
          Text('Vorschläge, bis du eigene Skills einträgst.', style: soft),
          for (final name in skillsHigh.take(5))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Text(name, style: type.bodyLarge),
            ),
        ] else if (own.isEmpty)
          Text('Hier stehen deine Skills, sobald du welche eingetragen hast.', style: soft)
        else
          for (final s in own)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(s.name, style: type.titleLarge),
            ),
        const SizedBox(height: 12),
        if (!hints) links,
      ],
    );
  }
}
