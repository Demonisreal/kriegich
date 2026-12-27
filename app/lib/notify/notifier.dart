import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/timezone.dart' as tz;

import '../src/rust/api/remind.dart';
import 'texts.dart';

const eveningPayload = 'evening';
const prepPayload = 'prep:';
// setzt WakePreReceiver.kt
const wakePayload = 'wecker';
// setzt WalkService.kt
const walkPayload = 'wege';
// setzt WorkActivity.kt
const roundPayload = 'runde';
// setzt CookNotes.kt
const cookPayload = 'kochen';
// dahinter die Zeilen auf „Heute“, ein Mittel als med-<ID>
const rowPayload = 'row:';
const stockPayload = 'stock:';

// title und body nennen nie, worum es geht, das liest auch der Sperrbildschirm
typedef Notice = ({int id, DateTime at, String title, String body, ({String id, String name}) channel, String payload});

abstract class Notifier {
  Future<void> init();

  // nur geplante, eine sichtbare Einnahme-Benachrichtigung bleibt stehen
  Future<void> cancelPending();

  Future<void> schedule(Ping ping, PingText text, {required bool exact, String? payload});

  // was ein Bereich selbst rechnet, ohne plan() in Rust
  Future<void> scheduleNotice(Notice notice, {required bool exact});

  // nimmt die sichtbaren Einnahme-Benachrichtigungen dieses App-Tags aus der Leiste
  Future<void> clearIntakes(String day);

  // räumt frühere App-Tage aus der Leiste; prep, leave: Termin oder Losgehen von gestern steht noch bevor
  Future<void> clearPast(String day, {required bool prep, required bool leave});

  // der Ping zum Timer, sobald keiner mehr läuft
  Future<void> clearFocus();

  Future<bool> canExact();

  Future<bool> permitted();

  Future<bool> requestPermission();

  // Payload der Benachrichtigung, mit der die App gestartet wurde
  Future<String?> launchPayload();

  Stream<String?> get taps;

  Future<bool> ignoresBattery();

  Future<void> requestBattery();

  Future<void> openSettings();
}

// IDs wie im Planer: Tage seit 2026-01-01 × 1000, Einnahmen 900 bis 998, 999 ist der Bestandshinweis
int firstId(String day) => DateTime.parse('${day}T00:00:00Z').difference(DateTime.utc(2026)).inDays * 1000;

bool intakeOn(int id, String day) {
  final first = firstId(day);
  return id >= first + 900 && id < first + 999;
}

// nach dem Kanal, denn Wecker, Wegaufnahme und Update haben auch kleine Nummern
bool _past(int id, String? channel, String day, {required bool prep, required bool leave}) {
  final first = firstId(day);
  return switch (channel) {
    'reminders' || 'evening' || 'meds' || 'meds_quiet' || 'deadlines' || 'focus' => id < first,
    'prep' => id < (prep ? first - 1000 : first),
    // 870 sagt „Morgen hast du etwas vor“ und meint damit heute
    'trips' => id < (leave || id % 1000 == 870 ? first - 1000 : first),
    _ => false,
  };
}

// wohin ein Tipp führt; meds kommt aus pingMeds()
String? pingPayload(Ping ping, List<String> meds, {DateTime? appt}) {
  String? rows(String lead, List<String> ids) {
    // das Plugin schreibt alle Payloads bei jedem Setzen neu, darum nicht das ganze Bündel
    return ids.isEmpty ? null : '$lead${ids.take(10).join(',')}';
  }

  final own = [for (final id in meds) 'med-$id'];
  return switch (ping.kind) {
    // den Beginn liest ReminderBoot.kt
    PingKind.prep => '$prepPayload${ping.taskIds.first}${appt == null ? '' : '@${appt.millisecondsSinceEpoch}'}',
    PingKind.med || PingKind.medQuiet => rows(rowPayload, [...own, ...ping.taskIds]),
    _ when ping.evening => eveningPayload,
    PingKind.stock => rows(stockPayload, own),
    PingKind.task || PingKind.followup => rows(rowPayload, ping.taskIds),
    PingKind.evening || PingKind.sparse || PingKind.focus => null,
  };
}

// Kanal je Art; Einstellungen eines Kanals legt Android beim ersten Ping fest
AndroidNotificationDetails _details(PingKind kind, String? more) => switch (kind) {
  PingKind.task ||
  PingKind.followup ||
  PingKind.sparse => AndroidNotificationDetails('reminders', 'Erinnerungen', subText: more),
  PingKind.prep => AndroidNotificationDetails('prep', 'Termine', subText: more),
  PingKind.med || PingKind.stock => AndroidNotificationDetails(
    'meds',
    'Medikamente',
    importance: Importance.high,
    priority: Priority.high,
    subText: more,
  ),
  PingKind.medQuiet => AndroidNotificationDetails(
    'meds_quiet',
    'Medikamente leise',
    importance: Importance.low,
    priority: Priority.low,
    playSound: false,
    enableVibration: false,
    subText: more,
  ),
  PingKind.evening => AndroidNotificationDetails('evening', 'Abend', subText: more),
  PingKind.focus => AndroidNotificationDetails(
    'focus',
    'Fokus',
    importance: Importance.high,
    priority: Priority.high,
    subText: more,
  ),
};

class PluginNotifier implements Notifier {
  final _plugin = FlutterLocalNotificationsPlugin();
  final _taps = StreamController<String?>.broadcast();
  static const _system = MethodChannel('schritt/system');

  AndroidFlutterLocalNotificationsPlugin get _android =>
      _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()!;

  @override
  Future<void> init() async {
    await _plugin.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_stat_schritt')),
      onDidReceiveNotificationResponse: (tap) => _taps.add(tap.payload),
    );
  }

  @override
  Future<void> cancelPending() => _plugin.cancelAllPendingNotifications();

  @override
  Future<void> schedule(Ping ping, PingText text, {required bool exact, String? payload}) => _plugin.zonedSchedule(
    id: ping.id,
    scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, ping.atMs.toInt()),
    title: text.title,
    body: text.body,
    payload: payload,
    notificationDetails: NotificationDetails(android: _details(ping.kind, text.more)),
    androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
  );

  @override
  Future<void> scheduleNotice(Notice notice, {required bool exact}) => _plugin.zonedSchedule(
    id: notice.id,
    scheduledDate: tz.TZDateTime.fromMillisecondsSinceEpoch(tz.UTC, notice.at.millisecondsSinceEpoch),
    title: notice.title,
    body: notice.body,
    payload: notice.payload,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(notice.channel.id, notice.channel.name),
    ),
    androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
  );

  @override
  Future<void> clearIntakes(String day) async {
    for (final shown in await _plugin.getActiveNotifications()) {
      if (shown.id case final id? when intakeOn(id, day)) await _plugin.cancel(id: id);
    }
  }

  @override
  Future<void> clearPast(String day, {required bool prep, required bool leave}) async {
    for (final shown in await _plugin.getActiveNotifications()) {
      if (shown.id case final id? when _past(id, shown.channelId, day, prep: prep, leave: leave)) {
        await _plugin.cancel(id: id);
      }
    }
  }

  @override
  Future<void> clearFocus() async {
    for (final shown in await _plugin.getActiveNotifications()) {
      if (shown.id case final id? when shown.channelId == 'focus') await _plugin.cancel(id: id);
    }
  }

  @override
  Future<bool> canExact() async => await _android.canScheduleExactNotifications() ?? false;

  @override
  Future<bool> permitted() async => await _android.areNotificationsEnabled() ?? false;

  @override
  Future<bool> requestPermission() async => await _android.requestNotificationsPermission() ?? false;

  @override
  Future<String?> launchPayload() async {
    final launch = await _plugin.getNotificationAppLaunchDetails();
    return launch?.didNotificationLaunchApp == true ? launch!.notificationResponse?.payload : null;
  }

  @override
  Stream<String?> get taps => _taps.stream;

  @override
  Future<bool> ignoresBattery() async => await _system.invokeMethod<bool>('ignoresBattery') ?? false;

  @override
  Future<void> requestBattery() => _system.invokeMethod('requestBattery');

  @override
  Future<void> openSettings() => _system.invokeMethod('openNotificationSettings');
}
