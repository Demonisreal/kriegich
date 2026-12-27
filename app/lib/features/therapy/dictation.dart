import 'package:flutter/services.dart';

enum SpeechState { none, unloaded, loading, ready }

enum SpeechLoad { ready, later, failed }

enum MicOff implements Exception { busy, alarm, silent, away, failed }

abstract interface class Dictation {
  Future<SpeechState> state();

  Future<bool> ask();

  Future<SpeechLoad> load();

  Stream<String> listen();

  Future<void> finish();

  Future<void> openAppSettings();
}

class PhoneDictation implements Dictation {
  const PhoneDictation();

  static const _channel = MethodChannel('schritt/dictation');
  static const _said = EventChannel('schritt/dictation/said');
  static const _system = MethodChannel('schritt/system');

  @override
  Future<SpeechState> state() async => SpeechState.values.byName((await _channel.invokeMethod<String>('state'))!);

  @override
  Future<bool> ask() async => await _channel.invokeMethod<bool>('ask') ?? false;

  @override
  Future<SpeechLoad> load() async => SpeechLoad.values.byName((await _channel.invokeMethod<String>('load'))!);

  @override
  Stream<String> listen() => _said
      .receiveBroadcastStream()
      .map((said) => said! as String)
      .handleError((Object e) => throw MicOff.values.asNameMap()[(e as PlatformException).code] ?? MicOff.failed);

  @override
  Future<void> finish() => _channel.invokeMethod('finish');

  @override
  Future<void> openAppSettings() => _system.invokeMethod('openAppSettings');
}

final _spaceAtEnd = RegExp(r'\s$');
final _wordAtStart = RegExp(r'^[\p{L}\p{N}„"(]', unicode: true);

TextEditingValue withSaid(String lead, String said, String tail) {
  if (said.isEmpty) {
    return TextEditingValue(
      text: '$lead$tail',
      selection: TextSelection.collapsed(offset: lead.length),
    );
  }
  final before = lead.isEmpty || _spaceAtEnd.hasMatch(lead) ? '$lead$said' : '$lead $said';
  return TextEditingValue(
    text: _wordAtStart.hasMatch(tail) ? '$before $tail' : '$before$tail',
    selection: TextSelection.collapsed(offset: before.length),
  );
}
