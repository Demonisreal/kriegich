import 'dart:io';

import 'package:flutter/services.dart';

import '../../calendar/calendar.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/key.dart';
import '../../data/restore.dart';
import '../../data/swap.dart';
import '../../notify/planner.dart';
import '../../pair/pace.dart';
import '../../sync/pace.dart';

typedef WakeNear = ({bool soon, bool planned});

abstract class RestoreHost {
  // Name der Datei, null: nichts gewählt; wirft BackupRefused
  Future<String?> pick(File to);

  Future<WakeNear> wakes();

  // false: ein neuer Schlüssel steht vielleicht noch nicht auf der Platte
  Future<bool> keepKeys();

  // beendet die App und öffnet sie neu; false: gleich klingelt etwas, die App läuft weiter
  Future<bool> relaunch();
}

class PluginRestoreHost implements RestoreHost {
  const PluginRestoreHost();

  static const _backup = MethodChannel('schritt/backup');
  static const _wake = MethodChannel('schritt/wake');
  static const _system = MethodChannel('schritt/system');

  @override
  Future<String?> pick(File to) async {
    try {
      return await _backup.invokeMethod<String>('pick', to.path);
    } on PlatformException catch (e) {
      throw BackupRefused(BackupFault.values.asNameMap()[e.code] ?? BackupFault.unreadable);
    }
  }

  @override
  Future<WakeNear> wakes() async {
    final near = (await _wake.invokeMapMethod<String, bool>('soon'))!;
    return (soon: near['soon']!, planned: near['planned']!);
  }

  @override
  Future<bool> keepKeys() async => await _backup.invokeMethod<bool>('keepKeys') ?? false;

  @override
  Future<bool> relaunch() async => await _system.invokeMethod<bool>('relaunch') ?? false;
}

// db und Planer der laufenden App, auf einer Sackgasse gibt es beides nicht
typedef LiveApp = ({AppDb db, Replanner replanner, Calendars calendars});

class Restorer {
  const Restorer({
    this.host = const PluginRestoreHost(),
    this.live,
    this.pace,
    this.pairs,
    this.newKey = false,
    required this.reopen,
    required this.onReady,
  });

  final RestoreHost host;
  final LiveApp? live;
  // null: ohne eigenen Server gebaut
  final SyncPace? pace;
  final PairPace? pairs;
  // der alte Schlüssel fehlt, passt nicht oder ist unlesbar
  final bool newKey;
  // startet im selben Prozess, dort ist keine Datenbank offen
  final Future<void> Function() reopen;
  // alles ist vorbereitet, aber die App ließ sich noch nicht neu öffnen
  final VoidCallback onReady;

  Future<String?> pick() async {
    final file = await dbFile();
    await dropWork(file);
    final to = pickedFile(file);
    await to.parent.create();
    return host.pick(to);
  }

  Future<void> cancel() async => dropWork(await dbFile());

  Future<BackupLook> look(String typed) async => lookInto(await dbFile(), typed);

  // null: sie lässt sich gerade nicht lesen, mit einem neuen Schlüssel nie
  Future<HealthLook?> akte() async {
    if (newKey) return null;
    try {
      return await phoneHealth(await dbFile(), (await readDbKey())!);
    } catch (e) {
      logCause('Gesundheitsakte auf dem Handy nicht gelesen', e);
      return null;
    }
  }

  // false: gleich klingelt etwas, noch ist nichts passiert; wirft BackupRefused nur, solange die alten Einträge gelten
  // mit BackupFault.health liegt die Auswahl noch da, dann fehlt nur Mikas Wahl
  Future<bool> run(BackupLook backup, {HealthSide? health, required VoidCallback onSwitched}) async {
    if ((await host.wakes()).soon) return false;
    final file = await dbFile();
    try {
      if (newKey) {
        final (:name, :key) = await newDbKey();
        await prepareBackup(file, password: backup.password, key: key, rescue: true);
        await _notNow();
        await _switch(file, newKey: name);
        await switchKey(file, name, keep: host.keepKeys);
      } else {
        await prepareBackup(
          file,
          password: backup.password,
          key: (await readDbKey())!,
          rescue: live == null,
          health: health,
        );
        await live?.replanner.stop();
        await pace?.stop();
        await pairs?.stop();
        await _notNow();
        await _switch(file);
      }
    } catch (e) {
      logCause('Einspielen gescheitert', e);
      live?.replanner.resume();
      pace?.resume();
      pairs?.resume();
      final refused = refusal(e);
      if (refused.fault != BackupFault.health) await dropWork(file);
      throw refused;
    }
    onSwitched();
    if (newKey) {
      await reopen();
      return true;
    }
    if (live case final live?) await _close(live);
    if (!await _relaunch()) onReady();
    return true;
  }

  // für den Stand vom Server: finish legt freshFile fertig hin; wirft nur, solange die alten Einträge gelten
  Future<void> takeOver(Future<void> Function() finish, {required VoidCallback onSwitched}) async {
    final live = this.live!;
    final file = await dbFile();
    try {
      await live.replanner.stop();
      await pace?.stop();
      await pairs?.stop();
      await _notNow();
      await finish();
      await _switch(file);
    } catch (e) {
      logCause('Holen gescheitert', e);
      live.replanner.resume();
      pace?.resume();
      pairs?.resume();
      rethrow;
    }
    onSwitched();
    await _close(live);
    if (!await _relaunch()) onReady();
  }

  // erst zu, dann der langsame Kalender: was jetzt noch jemand einträgt, stünde nur in der abgelösten Datenbank
  Future<void> _close(LiveApp live) async {
    final events = await _ownEvents(live).timeout(const Duration(seconds: 5), onTimeout: () => const []);
    await live.db.close().timeout(const Duration(seconds: 5), onTimeout: () {});
    await _dropEvents(live, events).timeout(const Duration(seconds: 10), onTimeout: () {});
  }

  Future<List<String>> _ownEvents(LiveApp live) async {
    try {
      return [
        for (final link in await live.db.linksFrom(await live.db.today()))
          if (!link.gone) link.eventId,
      ];
    } catch (e) {
      logCause('Termine nicht gelesen', e);
      return const [];
    }
  }

  Future<bool> _relaunch() async {
    try {
      return await host.relaunch();
    } on PlatformException {
      return false;
    }
  }

  Future<void> _notNow() async {
    if ((await host.wakes()).soon) throw const BackupRefused(BackupFault.wakeSoon);
  }

  Future<void> _switch(File file, {String? newKey}) async {
    if (!await host.keepKeys()) throw const BackupRefused(BackupFault.failed, 'Schlüssel');
    await switchOver(file, newKey: newKey);
  }

  // nach dem Einspielen kennt sie niemand mehr; die alte Datenbank bleibt, wie sie ist
  Future<void> _dropEvents(LiveApp live, List<String> events) async {
    try {
      if (!await live.calendars.permitted()) return;
      for (final id in events) {
        try {
          await live.calendars.delete(id);
        } catch (e) {
          logCause('Termin nicht gelöscht', e);
        }
      }
    } catch (e) {
      logCause('Termine nicht gelöscht', e);
    }
  }
}
