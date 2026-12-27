import 'package:material_ui/material_ui.dart';

import '../../data/db.dart';
import '../../src/rust/api/questionnaire.dart';
import '../../symbols.dart';
import '../../theme.dart';
import '../settings/area_row.dart';
import '../settings/settings_group.dart';
import '../shell/section_page.dart';
import '../today/today.dart' show duePicks;
import 'bogen_screen.dart';
import 'questionnaire_screen.dart';
import 'questionnaires.dart';
import 'therapy_settings.dart';

// Bogen ist null, wenn seine Datei nicht mehr in der App liegt; Punkte null heißt, Rust konnte nicht rechnen
typedef _Curve = ({String id, Bogen? bogen, List<QPoint>? points});

class BoegenScreen extends StatefulWidget {
  const BoegenScreen({super.key, required this.db, this.boegen = loadQuestionnaires});

  final AppDb db;
  final LoadBoegen boegen;

  @override
  State<BoegenScreen> createState() => _BoegenScreenState();
}

class _BoegenScreenState extends State<BoegenScreen> {
  List<_Curve>? _curves;
  var _on = false;
  String? _due;
  var _filling = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final (prefs, rows) = await widget.db.transaction(
      () async => (await widget.db.prefs(), await widget.db.liveAnswers()),
    );
    final picked = pickedBoegen(prefs);
    final there = await widget.boegen();
    final curves = <_Curve>[
      for (final b in there)
        if (picked.contains(b.id)) (id: b.id, bogen: b, points: await _points(b, rows)),
      for (final id in picked)
        if (!there.any((b) => b.id == id)) (id: id, bogen: null, points: null),
    ];
    final day = await widget.db.today();
    final picks = await duePicks(widget.db, prefs, widget.boegen);
    if (!mounted) return;
    setState(() {
      _due = questionnaireDue(picks: picks, today: day, othersVisible: false);
      _curves = curves;
      _on = prefs.questionnairesOn;
    });
  }

  Future<void> _switch(bool on) async {
    await switchBoegen(widget.db, widget.boegen, on);
    await _load();
  }

  Future<void> _choose() async {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => TherapySettingsScreen(db: widget.db, boegen: widget.boegen),
      ),
    );
    await _load();
  }

  Future<List<QPoint>?> _points(Bogen b, List<QuestionnaireAnswer> rows) async {
    try {
      return await questionnaireSeries(
        json: b.json,
        answers: [
          for (final row in rows)
            if (row.bogenId == b.id) answerOf(row),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _fill(Bogen b) async {
    if (_filling) return;
    _filling = true;
    await openQuestionnaire(context, widget.db, b);
    _filling = false;
    await _load();
  }

  Future<void> _show(_Curve c) => Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => BogenScreen(
        bogen: c.bogen!,
        points: c.points,
        onFill: () async {
          await _fill(c.bogen!);
          return _curves!.firstWhere((now) => now.id == c.id).points;
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final curves = _on || _curves == null ? _curves : const <_Curve>[];
    final type = Theme.of(context).textTheme;
    final soft = type.bodyLarge!.copyWith(color: Palette.of(context).inkSoft);
    final due = curves?.where((c) => c.id == _due && c.bogen != null).firstOrNull;
    return SectionPage(
      title: 'Fragebögen',
      photo: 'boegen',
      line: switch (due) {
        _ when _curves == null => null,
        _ when !_on => 'Aus',
        null => 'Heute ist keiner dran',
        final c => 'Heute dran: ${c.bogen!.name}',
      },
      children: [
        if (curves != null) ...[
          if (!_on) AreaRow(name: 'Fragebögen', off: formsOff, on: false, onChanged: _switch),
          if (_on && curves.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              child: Text('Kein Fragebogen gewählt. Das geht unter „Auswahl und Diagnosen“.', style: soft),
            ),
          if (due != null) _DueBogen(curve: due, onOpen: () => _show(due), onFill: () => _fill(due.bogen!)),
          for (final c in curves)
            if (c.bogen == null)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                child: Text('${c.id.toUpperCase()} ist in dieser Version nicht dabei.', style: soft),
              )
            else if (c != due)
              _BogenRow(key: ValueKey(c.id), curve: c, onTap: () => _show(c)),
          SettingsGroup(
            'Einrichten',
            rows: [
              SettingsRow(
                sym: Sym.form,
                name: 'Auswahl und Diagnosen',
                status: switch (_curves?.length ?? 0) {
                  1 => '1 Fragebogen gewählt',
                  final n => '$n Fragebögen gewählt',
                },
                onTap: _choose,
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _DueBogen extends StatelessWidget {
  const _DueBogen({required this.curve, required this.onOpen, required this.onFill});

  final _Curve curve;
  final VoidCallback onOpen;
  final VoidCallback onFill;

  @override
  Widget build(BuildContext context) {
    final b = curve.bogen!;
    return Panel(
      due: true,
      onTap: onOpen,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Line(bogen: b, meta: '${b.items.length} Fragen · ${lastFilled(curve.points)}', due: true),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: onFill,
            icon: Icon(Icons.edit_rounded, size: iconSize(context)),
            label: Text('Ausfüllen', semanticsLabel: '${b.name} ausfüllen'),
          ),
        ],
      ),
    );
  }
}

class _BogenRow extends StatelessWidget {
  const _BogenRow({super.key, required this.curve, required this.onTap});

  final _Curve curve;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Semantics(
      button: true,
      child: Panel(
        onTap: onTap,
        child: _Line(bogen: curve.bogen!, meta: lastFilled(curve.points)),
      ),
    ),
  );
}

class _Line extends StatelessWidget {
  const _Line({required this.bogen, required this.meta, this.due = false});

  final Bogen bogen;
  final String meta;
  final bool due;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final type = Theme.of(context).textTheme;
    final soft = due ? p.playerSoft : p.inkSoft;
    return Row(
      children: [
        Symbol(bogen.sym, size: 38, ink: p.ink, spark: apricot),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                bogen.name,
                style: type.titleMedium!.copyWith(fontSize: 18, fontWeight: FontWeight.w800, height: 1.2),
              ),
              const SizedBox(height: 2),
              Text(meta, style: type.bodySmall!.copyWith(color: soft)),
            ],
          ),
        ),
        if (!due) Icon(Icons.chevron_right_rounded, color: p.inkSoft),
      ],
    );
  }
}
