import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../../calendar/calendar.dart' show appDayOf, dayStart;
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/pulse.dart';
import '../../src/rust/api/therapy.dart' show ApptKind;
import '../../theme.dart';
import '../today/today.dart' show dayAndMonth, daysBefore;
import 'labels.dart';
import 'pdf_parts.dart';
import 'pdf_view.dart';

Future<Uint8List> buildPdf(PdfData shown, {DateTime? made}) async {
  // Figtree eingebettet, sonst fehlen im PDF die Umlaute
  final regular = pw.Font.ttf(await rootBundle.load('assets/fonts/Figtree-Regular.ttf'));
  final bold = pw.Font.ttf(await rootBundle.load('assets/fonts/Figtree-Bold.ttf'));
  final now = made ?? DateTime.now();
  final day = '${now.year}-${_two(now.month)}-${_two(now.day)}';

  final theme = pw.ThemeData.withFont(base: regular, bold: bold);
  final doc = pw.Document(theme: theme, title: 'Kriegich ${shown.from} bis ${shown.to}');
  doc.addPage(switch (shown.template) {
    PdfTemplate.history => pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(48),
      build: (context) => historyParts(shown, bold, day),
    ),
    PdfTemplate.psychiatry => pw.Page(
      pageFormat: PdfPageFormat.a4,
      margin: psychMargin,
      // pw.Page lässt still weg, was unten nicht mehr passt, darum notfalls die ganze Seite verkleinern
      build: (context) => pw.FittedBox(
        fit: pw.BoxFit.scaleDown,
        alignment: pw.Alignment.topLeft,
        child: pw.SizedBox(
          width: PdfPageFormat.a4.width - psychMargin.horizontal,
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.stretch,
            children: psychParts(shown, bold, day, cut: psychCutFor(shown, theme, bold, day)),
          ),
        ),
      ),
    ),
    PdfTemplate.therapy => pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(48),
      maxPages: 200,
      build: (context) => therapyParts(shown, bold, day),
    ),
  });
  return doc.save();
}

String _two(int n) => n.toString().padLeft(2, '0');

// die Datei bleibt bis zum nächsten Start liegen, die empfangende App liest sie womöglich später
Future<void> sharePdf(Uint8List bytes, String name) async {
  final dir = await getTemporaryDirectory();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes, flush: true);
  await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'application/pdf')]));
}

// PDF und Export; Sicherungen räumt clearBackups weg
final _shared = RegExp(r'^([Kk]riegich|schritt)-.*\.(pdf|json|csv)$');

// rekursiv, weil share_plus eine Kopie in cache/share_plus anlegt und erst beim nächsten Teilen löscht
Future<void> clearShared({Future<Directory> Function() dir = getTemporaryDirectory}) async {
  try {
    await sweep(await dir(), _shared);
  } catch (_) {
    // läuft beim Start nebenher, ohne Cache-Ordner gibt es nichts zu löschen
  }
}

// was sich nicht lesen oder löschen lässt, bleibt bis zum nächsten Mal liegen
Future<void> sweep(Directory dir, RegExp names) async {
  await for (final f in dir.list(recursive: true).handleError((_) {})) {
    if (f is! File || !names.hasMatch(f.uri.pathSegments.last)) continue;
    try {
      await f.delete();
    } on FileSystemException {
      continue;
    }
  }
}

// Beginn für „seit dem letzten Termin“: der letzte vergangene dieser Art, sonst einer beliebigen
Future<String?> lastApptDay(AppDb db, {String? before, ApptKind? kind, DateTime? until}) async {
  final start = (await db.prefs()).dayStartMin;
  // das PDF endet gestern, ein Termin von heute ließe keinen Zeitraum übrig
  until ??= dayStart(await db.today(), start);
  final last =
      await db.previousAppointment(before, kind: kind, until: until) ??
      await db.previousAppointment(before, until: until);
  return last == null ? null : appDayOf(last.at, start);
}

enum PdfRange { since, twoWeeks, month, quarter, custom }

const _rangeNames = {
  PdfRange.since: 'seit dem letzten Termin',
  PdfRange.twoWeeks: 'letzte 2 Wochen',
  PdfRange.month: 'letzter Monat',
  PdfRange.quarter: 'letzte 3 Monate',
  PdfRange.custom: 'frei wählen',
};

const _templateNames = {
  PdfTemplate.psychiatry: 'Für den Psychiater',
  PdfTemplate.therapy: 'Für die Psychotherapie',
  PdfTemplate.history: 'Verlauf',
};

ApptKind? _kindOf(PdfTemplate template, Appointment? appt) => switch (template) {
  PdfTemplate.psychiatry => ApptKind.psychiatry,
  PdfTemplate.therapy => ApptKind.therapy,
  PdfTemplate.history => appt?.kind,
};

typedef PdfLoader = Future<PdfData> Function(
  AppDb db,
  PdfTemplate template,
  String from,
  String to, {
  required String today,
  required bool diagnoses,
  required bool pulse,
});

Future<void> showPdfSheet(
  BuildContext context,
  AppDb db, {
  required PdfTemplate template,
  Appointment? appt,
  PdfLoader load = loadPdfData,
}) async {
  final (today, first, since, diagnoses, notes, cards) = await db.transaction(() async {
    final prefs = await db.prefs();
    final today = await db.today();
    return (
      today,
      await db.firstDay(),
      {
        if (prefs.apptsOn)
          for (final t in _templateNames.keys) t: await lastApptDay(db, before: appt?.id, kind: _kindOf(t, appt)),
      },
      (await db.liveDiagnoses()).isNotEmpty,
      prefs.apptsOn && (await db.openNotes()).isNotEmpty,
      [
        if (prefs.dbtOn)
          for (final card in await db.diaryCardsBetween('', today))
            // genutzte Skills allein kommen nicht ins PDF
            if (diaryOf(card) case (:final values, :final acted, skills: _) when values.isNotEmpty || acted.isNotEmpty)
              card.day,
      ],
    );
  });
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    sheetAnimationStyle: modalMotion(context),
    builder: (_) => _PdfSheet(
      db: db,
      today: today,
      first: first,
      template: template,
      since: since,
      diagnoses: diagnoses,
      notes: notes,
      cards: cards,
      load: load,
    ),
  );
}

class _PdfSheet extends StatefulWidget {
  const _PdfSheet({
    required this.db,
    required this.today,
    required this.first,
    required this.template,
    required this.since,
    required this.diagnoses,
    required this.notes,
    required this.cards,
    required this.load,
  });

  final AppDb db;
  final String today;
  final String? first;
  final PdfTemplate template;
  // je Vorlage der Tag des letzten Termins
  final Map<PdfTemplate, String?> since;
  // sind welche eingetragen
  final bool diagnoses;
  // steht etwas unter „Ansprechen“
  final bool notes;
  // Tage mit Tagebuchkarte
  final List<String> cards;
  final PdfLoader load;

  @override
  State<_PdfSheet> createState() => _PdfSheetState();
}

class _PdfSheetState extends State<_PdfSheet> {
  late var _template = widget.template;
  PdfRange? _picked;
  DateTimeRange? _custom;
  var _diagnoses = false;
  var _pulse = false;
  // Zeitraum, für den es Puls im Schlaf gibt
  (String, String)? _beatSpan;
  var _busy = false;

  String? get _since => widget.since[_template];

  // „seit dem letzten Termin“ kann mit der anderen Vorlage fehlen
  PdfRange get _range => switch (_picked) {
    null || PdfRange.since => _since == null ? PdfRange.month : PdfRange.since,
    final picked => picked,
  };

  String get _yesterday => daysBefore(widget.today, 1);

  (String, String) get _span {
    final (from, to) = switch (_range) {
      PdfRange.since => (_since!, _yesterday),
      PdfRange.twoWeeks => (daysBefore(widget.today, 14), _yesterday),
      PdfRange.month => (daysBefore(widget.today, 30), _yesterday),
      PdfRange.quarter => (daysBefore(widget.today, 90), _yesterday),
      PdfRange.custom => (_dayOf(_custom!.start), _dayOf(_custom!.end)),
    };
    // vor dem ersten Tag gibt es nichts, Rust rechnet ebenso
    return (from.compareTo(widget.first!) < 0 ? widget.first! : from, to);
  }

  bool get _hasCards {
    final (from, to) = _span;
    final until = effectsUntil(to, widget.today);
    return widget.cards.any((day) => day.compareTo(from) >= 0 && day.compareTo(until) <= 0);
  }

  bool get _empty => widget.first == null || _yesterday.compareTo(widget.first!) < 0;

  @override
  void initState() {
    super.initState();
    _findBeat();
  }

  Future<void> _findBeat() async {
    if (_empty) return;
    final span = _span;
    try {
      final beat = await widget.db.beatAsleep(span.$1, span.$2);
      if (beat != null && mounted && span == _span) setState(() => _beatSpan = span);
    } catch (e) {
      logCause('Puls fürs PDF nicht gelesen', e);
    }
  }

  void _pick(VoidCallback change) {
    setState(change);
    _findBeat();
  }

  bool get _hasBeat => _template == PdfTemplate.psychiatry && _beatSpan == _span;

  static String _dayOf(DateTime d) => d.toIso8601String().substring(0, 10);

  Future<void> _pickCustom() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime.parse(widget.first!),
      lastDate: DateTime.parse(_yesterday),
      initialDateRange: _custom,
      helpText: 'Zeitraum für das PDF',
    );
    if (picked == null || !mounted) return;
    _pick(() {
      _custom = picked;
      _picked = PdfRange.custom;
    });
  }

  Future<bool> _shareNow(Uint8List bytes, String name) async {
    await sharePdf(bytes, name);
    return true;
  }

  Future<bool> _look(Uint8List bytes, String name) async =>
      await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => PdfViewScreen(pdf: bytes, onShare: () => sharePdf(bytes, name)),
        ),
      ) ??
      false;

  // `then` sagt, ob geteilt wurde, dann ist das Blatt fertig
  Future<void> _make(Future<bool> Function(Uint8List bytes, String name) then) async {
    setState(() => _busy = true);
    final (from, to) = _span;
    try {
      final loaded = await widget.load(
        widget.db,
        _template,
        from,
        to,
        today: widget.today,
        diagnoses: _diagnoses,
        pulse: _pulse && _hasBeat,
      );
      final bytes = await buildPdf(loaded);
      if (!mounted) return;
      if (await then(bytes, 'Kriegich-$from-$to.pdf') && mounted) closeRoute(context);
    } catch (_) {
      if (mounted) snack(context, pdfFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final p = Palette.of(context);
    // am ersten Tag ist noch kein Tag abgeschlossen
    final empty = _empty;
    final span = empty ? null : _span;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(header: true, child: Text('PDF teilen', style: type.headlineSmall)),
            if (empty) ...[
              const SizedBox(height: 12),
              Text(pdfTomorrow, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
            ] else ...[
              const Heading('Vorlage'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final MapEntry(key: t, value: name) in _templateNames.entries)
                    ChoiceChip(
                      label: Text(name),
                      selected: _template == t,
                      onSelected: (_) => _pick(() => _template = t),
                    ),
                ],
              ),
              if (_template == PdfTemplate.therapy) ...[
                const SizedBox(height: 12),
                Text(
                  [pdfTherapyHint, if (_hasCards) pdfDiaryHint].join(' '),
                  style: type.bodyLarge!.copyWith(color: p.inkSoft),
                ),
              ],
              if (_template == PdfTemplate.psychiatry && widget.notes) ...[
                const SizedBox(height: 12),
                Text(pdfNotesHint, style: type.bodyLarge!.copyWith(color: p.inkSoft)),
              ],
              const Heading('Zeitraum'),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in PdfRange.values)
                    if (r != PdfRange.since || _since != null)
                      ChoiceChip(
                        label: Text(_rangeNames[r]!),
                        selected: _range == r,
                        onSelected: (_) => r == PdfRange.custom ? _pickCustom() : _pick(() => _picked = r),
                      ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                '${dayAndMonth(span!.$1)} bis ${dayAndMonth(span.$2)}',
                style: type.bodyLarge!.copyWith(color: p.inkSoft),
              ),
              if (widget.diagnoses && _template != PdfTemplate.history) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _diagnoses,
                  onChanged: (on) => setState(() => _diagnoses = on),
                  title: Text('Diagnosen aufnehmen', style: type.titleMedium),
                ),
              ],
              if (_hasBeat) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _pulse,
                  onChanged: (on) => setState(() => _pulse = on),
                  title: Text('Puls im Schlaf aufnehmen', style: type.titleMedium),
                ),
              ],
              const SizedBox(height: 28),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _make(_look),
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.visibility_rounded, size: iconSize(context)),
                label: const Text('Ansehen'),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: _busy ? null : () => _make(_shareNow),
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                icon: Icon(Icons.share_rounded, size: iconSize(context)),
                label: const Text('Teilen'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
