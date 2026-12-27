import 'package:material_ui/material_ui.dart';

import '../../calendar/calendar.dart';
import '../../data/db.dart';
import '../../notify/notifier.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import '../../watch/watch.dart';

// kurz für die Kachel „Einstellungen“ und die Zeilen dahinter; der ganze Satz steht auf der Unterseite
Future<String?> remindersMissing(Notifier notifier) async {
  if (!await notifier.permitted()) return 'Benachrichtigungen sind aus';
  return await notifier.ignoresBattery() ? null : 'Android darf Kriegich anhalten';
}

Future<String?> calendarMissing(Calendars calendars, Setting prefs) async =>
    prefs.calendarOn && !await calendars.permitted() ? 'Kalender ist nicht erlaubt' : null;

// Stand der letzten Übernahme, aus oder ohne Uhr heißt null
String? watchMissing(Watch? watch) => switch (watch?.state) {
  HealthState.denied => 'Schlaf von der Uhr ist nicht erlaubt',
  HealthState.missing || HealthState.outdated => 'Health Connect fehlt',
  _ => null,
};

// null heißt: ließ sich nicht lesen
typedef WakeRights = ({
  bool? notify,
  bool? full,
  bool? overlay,
  bool? battery,
  bool? dnd,
  bool? lockscreen,
  bool? camera,
});

Future<WakeRights> wakeRights(Notifier notifier, Waker waker) async => (
  notify: await notifier.permitted(),
  full: await waker.canFullScreen(),
  overlay: await waker.canOverlay(),
  battery: await notifier.ignoresBattery(),
  dnd: await waker.alarmsThroughDnd(),
  lockscreen: await waker.lockscreenNotifications(),
  camera: await waker.cameraAllowed(),
);

Future<String?> wakeMissing(AppDb db, Setting prefs, Notifier notifier, Waker waker) async =>
    await wakeWarning(db, prefs, notifier, waker) == null ? null : 'Recht fehlt, siehe „Wecker“';

// was ohne das Recht passiert, das Schlimmste zuerst
Future<String?> wakeWarning(AppDb db, Setting prefs, Notifier notifier, Waker waker) async {
  if (!prefs.wakeOn || !(await db.liveAlarms()).any((a) => a.on)) return null;
  final r = await wakeRights(notifier, waker);
  if (r.battery == false || r.dnd == false) return 'Deinem Wecker fehlt ein Recht. Vielleicht klingelt er dann nicht.';
  if (r.notify == false) return 'Benachrichtigungen sind aus. Klingelt dein Wecker, öffne Kriegich zum Ausschalten.';
  if (r.camera == false) return 'Ohne Kamera geht dein Wecker nur über „Geht heute nicht“ aus.';
  if (r.full == false || r.lockscreen == false) {
    return 'Dein Wecker darf noch nicht alles. Vielleicht siehst du ihn dann nicht.';
  }
  if (r.overlay == false) return 'Benutzt du dein Handy gerade, hörst du deinen Wecker nur. Ihm fehlt noch ein Recht.';
  return null;
}

// ein Knoten für TalkBack, sonst hört man zweimal nur „In Android öffnen“ ohne Bezug
class Missing extends StatelessWidget {
  const Missing({super.key, required this.text, required this.onOpen, this.help});

  final String text;
  // steht unter dem Knopf, falls es dort nicht weitergeht
  final String? help;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: Theme.of(context).textTheme.bodyLarge),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: onOpen, child: const Text('In Android öffnen')),
          if (help case final help?) ...[
            const SizedBox(height: 8),
            Text(help, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: Palette.of(context).playerSoft)),
          ],
        ],
      ),
    );
  }
}
