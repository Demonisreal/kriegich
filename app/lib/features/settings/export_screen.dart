import 'package:drift/drift.dart' show TableInfo;
import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../theme.dart';
import 'export.dart';

enum _Step { ready, writing, failed, empty }

class ExportScreen extends StatefulWidget {
  const ExportScreen(this.db, {super.key});

  final AppDb db;

  @override
  State<ExportScreen> createState() => _ExportScreenState();
}

class _ExportScreenState extends State<ExportScreen> {
  var _format = ExportFormat.json;
  var _step = _Step.ready;
  var _hasPlan = false;

  @override
  void initState() {
    super.initState();
    _lookForPlan();
  }

  Future<void> _lookForPlan() async {
    final db = widget.db;
    for (final table in <TableInfo>[db.planItems, db.signs, db.signDays, db.signNotes, db.smallViews]) {
      // auch Gelöschtes, das steht mit in der Datei
      if ((await (db.select(table)..limit(1)).get()).isEmpty) continue;
      if (mounted) setState(() => _hasPlan = true);
      return;
    }
  }

  Future<void> _share() async {
    // ein zweiter Tipp kommt durch, bevor der Knopf ausgegraut ist
    if (_step == _Step.writing) return;
    setState(() => _step = _Step.writing);
    var next = _Step.ready;
    try {
      final files = await writeExport(widget.db, _format);
      // wer die Seite schon verlassen hat, will nichts mehr teilen
      if (!mounted) return await dropExport(files);
      if (files.isEmpty) {
        next = _Step.empty;
      } else {
        await shareExport(files);
      }
    } catch (_) {
      next = _Step.failed;
    }
    if (mounted) setState(() => _step = next);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final note = type.bodySmall!.copyWith(color: Palette.of(context).inkSoft);
    final writing = _step == _Step.writing;
    final hint = switch (_step) {
      _Step.ready => null,
      _Step.writing => 'Der Export wird geschrieben …',
      _Step.failed =>
        'Der Export hat nicht geklappt. Deine Einträge in Kriegich sind unverändert. Versuch es noch mal.',
      _Step.empty => 'Es gibt noch keine Einträge zum Exportieren.',
    };
    return Scaffold(
      appBar: AppBar(title: const Text('Export')),
      body: ListView(
        padding: EdgeInsets.fromLTRB(20, 8, 20, 24 + MediaQuery.paddingOf(context).bottom) + sideInset(context),
        children: [
          const Heading('Format', padding: EdgeInsets.zero),
          const SizedBox(height: 8),
          SegmentedButton<ExportFormat>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: ExportFormat.json, label: Text('JSON')),
              ButtonSegment(value: ExportFormat.csv, label: Text('CSV')),
            ],
            selected: {_format},
            onSelectionChanged: writing
                ? null
                : (now) => setState(() {
                    _format = now.single;
                    _step = _Step.ready;
                  }),
          ),
          const SizedBox(height: 8),
          Text(switch (_format) {
            ExportFormat.json =>
              'Eine Datei für andere Programme, auch mit Einstellungen, Weckern und Gelöschtem. '
                  'Es fehlen alle Fotos (Wecker, Kleidung, Pflanzen, Nachweise und Dein Monat), deine gemerkten Orte '
                  'und alles, was nur zu diesem Handy gehört, etwa die Verknüpfungen mit dem Kalender.',
            ExportFormat.csv => 'Tabellen mit deinen Einträgen, zum Beispiel für Excel. Mehr steht in JSON.',
          }, style: note),
          const SizedBox(height: 28),
          Text(switch (_format) {
            ExportFormat.json =>
              'Die Datei ist nicht verschlüsselt und enthält auch Diagnosen, Protokolle und deine Reisen.'
                  '${_hasPlan ? ' Darin stehen auch deine Pläne, Zeichen und Nummern.' : ''}',
            ExportFormat.csv => 'Die Dateien sind nicht verschlüsselt und enthalten auch Diagnosen und Protokolle.',
          }, style: type.bodyLarge),
          const SizedBox(height: 4),
          Text(
            'Verschlüsselt ist nur die Sicherung. Gesundheitsakte und Hausapotheke kommen nie in den Export.',
            style: note,
          ),
          const SizedBox(height: 16),
          if (hint != null) ...[
            Semantics(liveRegion: true, child: Text(hint, style: type.bodyLarge)),
            const SizedBox(height: 12),
          ],
          FilledButton.icon(
            onPressed: writing ? null : _share,
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            icon: Icon(Icons.share_rounded, size: iconSize(context)),
            label: const Text('Teilen'),
          ),
        ],
      ),
    );
  }
}
