import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../data/health.dart';
import '../../theme.dart';
import '../shell/own_photo.dart';
import 'fields.dart';
import 'health.dart';

const practiceStays = 'Zum Schließen tipp oben auf „Schließen“.';

Completer<void>? _showing;

// solange sie offen ist, legt sich nichts anderes darüber; null: nicht offen
Future<void>? get practiceDone => _showing?.future;

// liegt über allem, damit beim Herzeigen nichts anderes zu sehen ist
Future<void> showPractice(
  BuildContext context,
  AppDb db, {
  List<LabRow> labs = const [],
  List<Shot> shots = const [],
  List<Finding> findings = const [],
}) {
  // ein „Rückgängig“ von vorhin stünde sonst groß mit drauf
  ScaffoldMessenger.of(context).hideCurrentSnackBar();
  return Navigator.of(context, rootNavigator: true).push(
    MaterialPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) => PracticeScreen(db: db, labs: labs, shots: shots, findings: findings),
    ),
  );
}

class PracticeScreen extends StatefulWidget {
  const PracticeScreen({super.key, required this.db, required this.labs, required this.shots, required this.findings});

  final AppDb db;
  final List<LabRow> labs;
  final List<Shot> shots;
  final List<Finding> findings;

  @override
  State<PracticeScreen> createState() => _PracticeScreenState();
}

class _PracticeScreenState extends State<PracticeScreen> {
  final _done = Completer<void>();
  // zwei Finger auf einem Foto oder einer auf einem vergrößerten, dann steht die Seite still
  bool _still = false;

  @override
  void initState() {
    super.initState();
    _showing = _done;
  }

  @override
  void dispose() {
    if (_showing == _done) _showing = null;
    _done.complete();
    super.dispose();
  }

  void _close() {
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    final big = type.displaySmall!;
    final PracticeScreen(:db, :labs, :shots, :findings) = widget;
    final parts = <Widget>[
      for (final rows in byName(labs)) ...[
        _title(context, rows.first.value.name),
        for (final (:report, :value) in rows)
          _Entry(
            day: report.day,
            lines: [?rangeText(value)],
            child: Text(amountText(value), style: big),
          ),
      ],
      for (final f in findings) ...[
        _title(context, f.title),
        // ohne Notiz, die ist nur für einen selbst
        _Entry(day: f.day, lines: [if (f.place.isNotEmpty) f.place]),
        for (final (i, path) in findingPhotos(f).indexed)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: _Zoom(
              onHold: (held) => setState(() => _still = held),
              child: WholePhoto(dir: db.dir, path: path, label: 'Foto ${i + 1}', gone: photoGone, zoomed: true),
            ),
          ),
      ],
      if (shots.isNotEmpty) ...[
        _title(context, 'Impfungen'),
        for (final s in shots)
          _Entry(
            day: s.day,
            child: Text(s.name, style: type.titleLarge),
          ),
      ],
    ];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) snack(context, practiceStays);
      },
      child: Scaffold(
        appBar: AppBar(
          automaticallyImplyLeading: false,
          actions: [
            TextButton.icon(
              onPressed: _close,
              icon: Icon(Icons.close_rounded, size: iconSize(context)),
              label: const Text('Schließen'),
            ),
            const SizedBox(width: 8),
          ],
        ),
        body: ListView(
          physics: _still ? const NeverScrollableScrollPhysics() : null,
          padding:
              const EdgeInsets.fromLTRB(20, 0, 20, 32) +
              sideInset(context) +
              MediaQuery.paddingOf(context).copyWith(left: 0, right: 0, top: 0),
          children: parts,
        ),
      ),
    );
  }

  Widget _title(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Semantics(header: true, child: WholeWord(text, style: Theme.of(context).textTheme.titleLarge!)),
    ),
  );
}

// auf dem Handy ist ein ganzes Blatt sonst zu klein zum Lesen
class _Zoom extends StatefulWidget {
  const _Zoom({required this.onHold, required this.child});

  final ValueChanged<bool> onHold;
  final Widget child;

  @override
  State<_Zoom> createState() => _ZoomState();
}

class _ZoomState extends State<_Zoom> {
  final _view = TransformationController();
  final _fingers = <int>{};
  bool _held = false;

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  void _count() {
    final held = _fingers.length > 1 || _fingers.isNotEmpty && _view.value.getMaxScaleOnAxis() > 1;
    if (held == _held) return;
    widget.onHold(_held = held);
  }

  void _down(PointerDownEvent finger) {
    _fingers.add(finger.pointer);
    _count();
  }

  void _up(PointerEvent finger) {
    _fingers.remove(finger.pointer);
    _count();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerUp: _up,
    onPointerCancel: _up,
    child: InteractiveViewer(transformationController: _view, maxScale: 5, child: widget.child),
  );
}

class _Entry extends StatelessWidget {
  const _Entry({required this.day, this.lines = const [], this.child});

  final String day;
  final List<String> lines;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ?child,
            Text(fullDate(day), style: type.titleMedium),
            for (final line in lines) Text(line, style: type.bodyLarge),
          ],
        ),
      ),
    );
  }
}
