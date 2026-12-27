import 'dart:io' show PathNotFoundException;

import 'package:material_ui/material_ui.dart';

import '../../sync/api.dart';
import '../../theme.dart';
import '../history/form_sheet.dart';

const byHand = 'Von Hand geht es trotzdem.';

// rest sagt, wie es ohne die KI weitergeht
String aiHint(Object e, {required String unreadable, String rest = byHand}) => switch (e) {
  Offline() => 'Gerade kein Netz, oder dein Server ist nicht zu erreichen. $rest',
  ApiError(code: 'internal' || ApiError.garbled) => 'Dein Server antwortet gerade nicht richtig. $rest',
  // ein älterer Server kennt den Weg noch nicht
  ApiError(code: 'not_found') => 'Das geht gerade nicht. $rest',
  ApiError(code: 'ai_off') => 'Die Fotoerkennung ist auf deinem Server aus. $rest',
  ApiError(code: 'ai_busy' || 'too_many') => 'Gerade ist zu viel los. Versuch es in ein paar Minuten noch mal. $rest',
  ApiError(code: 'ai_limit') =>
    'Für heute sind alle Anfragen an die KI verbraucht. Nach Mitternacht geht es wieder. $rest',
  ApiError(code: 'ai_unreadable') => '$unreadable $rest',
  PathNotFoundException() => 'Das Foto ist nicht mehr da. Mach ein neues. $rest',
  _ when signedOut(e) =>
    'Dein Server möchte eine neue Anmeldung. Die machst du in den Einstellungen unter „Server“. $rest',
  _ => 'Das hat nicht geklappt. $rest',
};

// mit diesem Foto hilft auch noch mal fragen nicht
bool photoSpent(Object e) => e is PathNotFoundException || e is ApiError && e.code == 'ai_unreadable';

bool signedOut(Object e) =>
    e is ApiError && const {'refresh_invalid', 'session_revoked', 'unauthorized'}.contains(e.code);

// null heißt: zugemacht, dann geht nichts raus
Future<bool?> showSent(BuildContext context, List<String> lines) => showModalBottomSheet<bool>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  sheetAnimationStyle: modalMotion(context),
  builder: (_) => _Sent(lines),
);

class _Sent extends StatelessWidget {
  const _Sent(this.lines);

  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final type = Theme.of(context).textTheme;
    return FormSheet(
      foot: FilledButton.icon(
        onPressed: () {
          // der zweite Tipp träfe sonst das Blatt darunter
          if (ModalRoute.of(context)!.isCurrent) Navigator.pop(context, true);
        },
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: Icon(Icons.arrow_forward_rounded, size: iconSize(context)),
        label: const Text('Weiter'),
      ),
      children: [
        Semantics(header: true, child: Text('Was verschickt wird', style: type.headlineSmall)),
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(line, style: type.bodyLarge),
          ),
      ],
    );
  }
}
