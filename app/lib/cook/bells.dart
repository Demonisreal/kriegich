import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

// die Namen kommen aus CookNotes.kt
enum CookMute { notes, channel, volume, dnd, dndUnsure }

// die Kochtimer in Kotlin; jede Antwort nennt alle laufenden mit ihrem Ende und wirft, wenn kein Alarm gestellt ist
abstract class CookBells {
  Future<Map<String, DateTime>> ends();

  // off: beim Klingeln kommt die Platte aus
  Future<Map<String, DateTime>> start(String id, String name, int minutes, {bool off = false});

  Future<Map<String, DateTime>> longer(String id);

  Future<Map<String, DateTime>> stop(Iterable<String> ids);

  // was nach dem Klingeln drankommt, je Timer ein Satz
  Future<void> then(Map<String, String> next);

  Future<void> clear();

  // warum gerade nichts zu hören wäre
  Future<List<CookMute>> mute();

  Future<void> settings(CookMute why);

  // „Fertig“ oder „5 Minuten länger“ in der Meldung
  Stream<void> get changes;
}

class PluginBells implements CookBells {
  PluginBells() {
    _cook.setMethodCallHandler((call) async => _changed.add(null));
  }

  static const _cook = MethodChannel('schritt/cook');
  final _changed = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => _changed.stream;

  Future<Map<String, DateTime>> _ask(String what, [Object? about]) async => {
    for (final MapEntry(key: id, value: ms) in (await _cook.invokeMapMethod<String, int>(what, about))!.entries)
      id: DateTime.fromMillisecondsSinceEpoch(ms),
  };

  @override
  Future<Map<String, DateTime>> ends() => _ask('ends');

  @override
  Future<Map<String, DateTime>> start(String id, String name, int minutes, {bool off = false}) =>
      _ask('start', {'id': id, 'name': name, 'minutes': minutes, 'off': off});

  @override
  Future<Map<String, DateTime>> longer(String id) => _ask('longer', id);

  @override
  Future<Map<String, DateTime>> stop(Iterable<String> ids) => _ask('stop', [...ids]);

  @override
  Future<void> then(Map<String, String> next) => _cook.invokeMethod('then', next);

  @override
  Future<void> clear() => _cook.invokeMethod('clear');

  @override
  Future<List<CookMute>> mute() async => [
    for (final why in (await _cook.invokeListMethod<String>('mute'))!) CookMute.values.byName(why),
  ];

  @override
  Future<void> settings(CookMute why) => _cook.invokeMethod('settings', why.name);
}

class CookScope extends InheritedWidget {
  const CookScope({super.key, required this.bells, required super.child});

  // eine Instanz für die ganze App, eine zweite nähme ihr am Kanal die Meldungen weg
  final CookBells bells;

  static CookBells? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<CookScope>()?.bells;

  @override
  bool updateShouldNotify(CookScope oldWidget) => false;
}
