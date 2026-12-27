import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/cause.dart';
import '../../data/db.dart' show floats;
import '../../data/photo_files.dart' show ownPhoto;
import '../../german.dart';
import '../../src/rust/frb_generated.dart';
import '../../theme.dart';
import '../../wake/wake.dart';
import 'ring_screen.dart';

const _wake = MethodChannel('schritt/wake');

// was Kotlin während des Klingelns meldet
@visibleForTesting
class RingSignals {
  final escape = ValueNotifier(false);
  // null: Kotlin konnte den Stand nicht nennen
  int? left = 0;
  // Ende der Pause in einer Reihe, null: es klingelt
  final quietUntil = ValueNotifier<int?>(null);
  final ended = ValueNotifier(false);

  void read(Map<String, Object?> ringing) {
    if (ringing['escapeOpen'] == true) escape.value = true;
    left = ringing['emergencyLeft'] as int;
    quietUntil.value = ringing['quietUntil'] as int?;
  }

  // ohne Angaben beide Ausgänge zeigen, ob sie schon gelten, prüft Kotlin
  void blind() {
    escape.value = true;
    left = null;
  }

  Future<void> on(MethodCall call) async {
    switch (call.method) {
      case 'escapeOpen':
        escape.value = true;
      // danach kann schon die nächste Reihe melden, die gehört nicht mehr zu diesem Bildschirm
      case 'ended':
        ended.value = true;
      case 'phase' when !ended.value:
        quietUntil.value = call.arguments as int?;
    }
  }
}

// eigene Engine über der Sperre: keine DB, nur targets.json, Vorschaubild, Kamera, check und stop
@pragma('vm:entry-point')
Future<void> ringMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  quietLog();
  final vision = RustVision();
  try {
    await RustLib.init();
    // das Modell lädt schon, während die Kamera startet; ein Fehler zeigt sich erst beim Prüfen
    vision.load().ignore();
  } catch (_) {
    // ohne Rust scheitert unten auch vision.model, dann klingelt es ohne Foto und mit Notausgang
  }
  final signals = RingSignals();
  _wake.setMethodCallHandler(signals.on);
  RingTarget? target;
  int? atMs;
  var escapeAt = DateTime.now();
  try {
    final ringing = await _wake.invokeMapMethod<String, Object?>('ringing');
    // null: nichts klingelt mehr, Kotlin schließt die Activity gleich selbst
    if (ringing == null) {
      runApp(const _Ring(child: SizedBox.shrink()));
      return;
    }
    signals.read(ringing);
    final startedAt = ringing['startedAt'] as int;
    atMs = ringing['atMs'] as int?;
    escapeAt = DateTime.fromMillisecondsSinceEpoch(startedAt + (ringing['escapeMin'] as int) * 60000);
    try {
      final file = File('${(await getApplicationSupportDirectory()).path}/wake/targets.json');
      target = await readTarget(file, ringing['targetId'] as String, vision.model, atMs ?? startedAt);
    } catch (_) {
      // kaputte targets.json darf den Bildschirm nicht leer lassen, dann eben ohne Foto
    }
  } catch (e) {
    logCause('Klingeln nicht gelesen', e);
    signals.blind();
  }
  runApp(
    _Ring(
      child: RingScreen(
        target: target,
        escape: signals.escape,
        emergencyLeft: signals.left,
        quietUntil: signals.quietUntil,
        ended: signals.ended,
        escapeAt: escapeAt,
        vision: vision,
        // nach ended träfe es schon die nächste Reihe
        stop: (how) async =>
            signals.ended.value || await _wake.invokeMethod<bool>('stop', {'how': how, 'atMs': atMs}) != false,
      ),
    ),
  );
}

// stammt die Datei von einem anderen Modell, passt heute kein Foto
@visibleForTesting
Future<RingTarget?> readTarget(File file, String id, String model, int atMs) async {
  if (!await file.exists()) return null;
  final saved = jsonDecode(await file.readAsString()) as Map<String, Object?>;
  if (saved['model'] != model) return null;
  final targets = (saved['targets'] as List).cast<Map<String, Object?>>();
  final t = ringTarget(targets, id, atMs);
  if (t == null) return null;
  return (
    name: t['name'] as String,
    threshold: (t['threshold'] as num).toDouble(),
    refs: [for (final r in (t['refs'] as List).cast<String>()) floats(base64Decode(r))],
    // ungeprüft, der Bildschirm soll auf kein Foto warten
    photos: [
      if (t['thumbs'] case final List<Object?> thumbs)
        for (final path in thumbs.whereType<String>().where(ownPhoto.hasMatch))
          File('${file.parent.parent.path}/$path'),
    ],
  );
}

// immer dunkel, um 06:30 soll nichts hell aufblitzen
class _Ring extends StatelessWidget {
  const _Ring({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return MaterialApp(
      title: 'Kriegich',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.dark, still: still),
      builder: (context, child) =>
          AnnotatedRegion<SystemUiOverlayStyle>(value: barsFor(Brightness.dark), child: child!),
      locale: const Locale('de'),
      supportedLocales: const [Locale('de')],
      localizationsDelegates: germanDelegates,
      home: child,
    );
  }
}
