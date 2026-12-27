import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../cook/bells.dart';
import '../../data/cause.dart';
import '../../theme.dart';
import '../settings/missing.dart';

String muteText(CookMute why) => switch (why) {
  CookMute.notes => 'Benachrichtigungen sind aus. Dann klingelt kein Kochtimer, die Restzeiten stehen nur im Ablauf.',
  CookMute.channel =>
    'Die Benachrichtigung „Kochtimer“ ist aus oder ohne Ton. Dann hörst du nicht, wenn etwas fertig ist.',
  CookMute.volume => 'Die Weckerlautstärke steht auf null. Dann hörst du den Kochtimer nicht.',
  CookMute.dnd =>
    '„Nicht stören“ lässt gerade keine Wecker durch, auch keinen Kochtimer. Erlaub dort Wecker als Ausnahme.',
  CookMute.dndUnsure => 'Sieh bei „Nicht stören“ nach, ob Wecker durchkommen. Sonst bleibt auch der Kochtimer still.',
};

class MutedNotes extends StatefulWidget {
  const MutedNotes(this.bells, {super.key});

  final CookBells? bells;

  @override
  State<MutedNotes> createState() => _MutedNotesState();
}

class _MutedNotesState extends State<MutedNotes> {
  List<CookMute> _why = const [];
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onResume: _look);
    unawaited(_look());
  }

  // die Seite baut jede Minute neu, dann fällt auch eine leiser gestellte Weckerlautstärke auf
  @override
  void didUpdateWidget(MutedNotes oldWidget) {
    super.didUpdateWidget(oldWidget);
    unawaited(_look());
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    try {
      final why = await widget.bells?.mute() ?? const <CookMute>[];
      if (mounted && !listEquals(why, _why)) setState(() => _why = why);
    } catch (e) {
      logCause('Ton des Kochtimers nicht geprüft', e);
    }
  }

  Future<void> _open(CookMute why) async {
    try {
      await widget.bells!.settings(why);
    } catch (e) {
      logCause('Einstellung für den Kochtimer nicht geöffnet', e);
      if (mounted) snack(context, 'Die Einstellung ließ sich nicht öffnen.');
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final why in _why)
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 16),
          child: Missing(text: muteText(why), onOpen: () => _open(why)),
        ),
    ],
  );
}
