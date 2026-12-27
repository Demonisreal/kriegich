import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/cause.dart';
import '../../german.dart';
import '../../src/rust/frb_generated.dart';
import '../../theme.dart';
import 'sight.dart';
import 'work_link.dart';
import 'work_screen.dart';

// eigene Engine im Prozess :work, ohne DB
Future<void> workMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  quietLog();
  final sight = RustSight();
  try {
    await RustLib.init();
    // lädt schon, während die Kamera startet; ob es klappt, fragt der Bildschirm selbst noch einmal
    sight.load().ignore();
  } catch (e) {
    logCause('Rust nicht geladen', e);
  }
  final link = WorkLink();
  final WorkNow? live;
  final Directory base;
  try {
    base = await getApplicationSupportDirectory();
    live = await link.now();
  } on Exception catch (e) {
    // ohne Seite kommt das Banner mit „Aufhören“ wieder
    logCause('Runde nicht gelesen', e);
    return SystemNavigator.pop();
  }
  runApp(
    _Work(
      child: live == null ? const SizedBox.shrink() : WorkScreen(live: live, link: link, sight: sight, base: base),
    ),
  );
}

// immer dunkel wie der Klingel-Bildschirm
class _Work extends StatelessWidget {
  const _Work({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Kriegich',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.dark, still: MediaQuery.disableAnimationsOf(context)),
    builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(value: barsFor(Brightness.dark), child: child!),
    locale: const Locale('de'),
    supportedLocales: const [Locale('de')],
    localizationsDelegates: germanDelegates,
    home: child,
  );
}
