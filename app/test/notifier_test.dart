import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:schritt/features/money/deadline.dart' show deadlineChannel;
import 'package:schritt/features/trips/trip_pings.dart' show tripChannel;
import 'package:schritt/notify/notifier.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const plugin = MethodChannel('dexterous.com/flutter/local_notifications');
  const day = '2026-12-23';
  final today = firstId(day);
  final yesterday = today - 1000;
  final before = today - 2000;

  // räumt auf und sagt, was noch in der Leiste steht
  Future<Set<(int, String)>> after(Set<(int, String)> shown, {bool prep = false, bool leave = false}) async {
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    messenger.setMockMethodCallHandler(plugin, (call) async {
      if (call.method == 'getActiveNotifications') {
        return [
          for (final (id, channel) in shown) {'id': id, 'channelId': channel},
        ];
      }
      expect(call.method, 'cancel');
      shown.removeWhere((s) => s.$1 == (call.arguments as Map)['id']);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(plugin, null));
    await PluginNotifier().clearPast(day, prep: prep, leave: leave);
    return shown;
  }

  test('Erinnerungen früherer App-Tage gehen aus der Leiste, die von heute bleiben', () async {
    const channels = ['reminders', 'evening', 'meds', 'meds_quiet', 'focus'];
    final own = {
      for (final (i, channel) in [...channels, deadlineChannel.id].indexed) (today + i, channel),
    };
    final gone = {
      for (final (i, channel) in [...channels, deadlineChannel.id].indexed) ...[
        (yesterday + i, channel),
        (before + i, channel),
      ],
    };
    expect(await after({...own, ...gone}), own);
  });

  test('von gestern bleibt „Morgen hast du etwas vor“, Termin und Losgehen nur, solange sie bevorstehen', () async {
    final pack = (yesterday + 870, tripChannel.id);
    final leave = (yesterday + 871, tripChannel.id);
    final prep = (yesterday + 880, 'prep');
    final own = {(today + 870, tripChannel.id), (today + 871, tripChannel.id), (today + 880, 'prep')};
    final old = {(before + 870, tripChannel.id), (before + 871, tripChannel.id), (before + 880, 'prep')};
    final all = {...own, ...old, pack, leave, prep};
    expect(await after({...all}), {...own, pack});
    expect(await after({...all}, prep: true), {...own, pack, prep});
    expect(await after({...all}, leave: true), {...own, pack, leave});
  });

  test('Wecker, Wegaufnahme und Update bleiben stehen', () async {
    final foreign = {
      (7001, 'wake'),
      (7002, 'wake_ahead'),
      (7003, 'wake'),
      (7004, 'update'),
      (7005, 'wake_ahead'),
      (7012, 'wake_ahead'),
      (7015, 'wake_ahead'),
      (7201, 'walk'),
      // JamNotes.kt
      (1000007301, 'trips'),
    };
    expect(await after({...foreign}), foreign);
  });
}
