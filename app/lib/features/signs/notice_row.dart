import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/signs.dart';
import '../../src/rust/api/signs.dart' show NoticeKind;
import '../../theme.dart';
import 'my_plan_screen.dart';
import 'signs.dart';

// die Vorschlagszeile auf „Heute“; nach einer Antwort meldet sich db.entries und „Heute“ lädt neu
class SignsRow extends StatefulWidget {
  const SignsRow({super.key, required this.db, required this.day, required this.hint, this.onHelp});

  final AppDb db;
  final String day;
  final SignsHint hint;
  final HelpOpener? onHelp;

  @override
  State<SignsRow> createState() => _SignsRowState();
}

class _SignsRowState extends State<SignsRow> {
  // rückt die Zeile nach, träfe ein Doppeltipp auf die alte Frage sie mit
  final _settling = Timer(const Duration(milliseconds: 400), () {});
  var _busy = false;
  // steht noch da, bis „Heute“ neu geladen hat; ein zweiter Tipp soll keine zweite Antwort schreiben
  String? _note;

  bool get _ready => !_busy && !_settling.isActive;

  @override
  void dispose() {
    _settling.cancel();
    super.dispose();
  }

  Future<void> _plan() async {
    if (!_ready) return;
    _busy = true;
    final nav = Navigator.of(context);
    try {
      _note ??= await widget.db.answerSigns(widget.day, widget.hint.ids, SignAnswer.plan);
    } catch (e) {
      // der Plan geht trotzdem auf, die Zeile bleibt dann stehen
      logCause('Antwort nicht gespeichert', e);
    }
    _busy = false;
    if (nav.mounted) {
      await openMyPlan(nav, widget.db, high: widget.hint.kind == NoticeKind.high, onHelp: widget.onHelp);
    }
  }

  Future<void> _no() async {
    if (!_ready || _note != null) return;
    _busy = true;
    final nav = Navigator.of(context);
    try {
      final id = _note = await widget.db.answerSigns(widget.day, widget.hint.ids, SignAnswer.no);
      final rest = (await widget.db.prefs()).signsRest;
      if (!nav.mounted) return;
      snack(nav.context, 'Für $rest Tage ausgeblendet.', undo: () => _undo(nav, id));
    } catch (e) {
      logCause('Antwort nicht gespeichert', e);
      if (nav.mounted) snack(nav.context, notSaved);
    } finally {
      _busy = false;
    }
  }

  Future<void> _undo(NavigatorState nav, String id) async {
    try {
      await widget.db.undoAnswer(id);
      _note = null;
    } catch (_) {
      if (nav.mounted) snack(nav.context, notSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final text = widget.hint.text;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(text, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.inkSoft)),
        // Textknöpfe haben 12 Innenabstand, so fluchten sie mit dem Satz darüber
        Transform.translate(
          offset: const Offset(-12, 0),
          child: Wrap(
            children: [
              TextButton.icon(
                onPressed: _plan,
                icon: Icon(planIcon, size: iconSize(context)),
                label: Text(myPlan, semanticsLabel: '$myPlan, $text'),
              ),
              TextButton.icon(
                onPressed: _no,
                style: TextButton.styleFrom(foregroundColor: p.inkSoft),
                icon: Icon(Icons.close_rounded, size: iconSize(context)),
                label: Text('Nein danke', semanticsLabel: 'Nein danke, $text'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
