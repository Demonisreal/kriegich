import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/month.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';
import '../shell/suggestions.dart';

const captionIdeas = [
  'Draußen',
  'Gutes Essen',
  'Mit jemandem',
  'Ein ruhiger Moment',
  'Selbst gemacht',
  'Das Licht war schön',
];

class CaptionSheet extends StatefulWidget {
  const CaptionSheet({super.key, required this.db, required this.photo});

  final AppDb db;
  final MonthPhoto photo;

  @override
  State<CaptionSheet> createState() => _CaptionSheetState();
}

class _CaptionSheetState extends State<CaptionSheet> {
  late final _text = TextEditingController(text: widget.photo.caption);
  var _busy = false;
  var _failed = false;

  @override
  void initState() {
    super.initState();
    _text.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await widget.db.captionMonthPhoto(widget.photo.id, _text.text.trim());
      if (!mounted) return;
      snack(context, 'Gespeichert.', undo: () => widget.db.captionMonthPhoto(widget.photo.id, widget.photo.caption));
      closeRoute(context);
    } catch (e) {
      logCause('Satz zum Foto nicht gespeichert', e);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    changed: _text.text.trim() != widget.photo.caption,
    busy: _busy,
    failed: _failed,
    foot: FilledButton.icon(
      onPressed: _busy ? null : _save,
      style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
      icon: Icon(Icons.check_rounded, size: iconSize(context)),
      label: const Text('Speichern'),
    ),
    children: [
      Semantics(header: true, child: Text('Ein Satz zum Foto', style: Theme.of(context).textTheme.headlineSmall)),
      const SizedBox(height: 16),
      FillChips(names: captionIdeas, text: _text),
      Semantics(
        label: 'Satz zum Foto',
        child: TextField(
          controller: _text,
          maxLength: 120,
          maxLines: null,
          keyboardType: TextInputType.text,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Eigener Satz', counterText: ''),
        ),
      ),
    ],
  );
}
