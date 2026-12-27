import 'package:flutter/widgets.dart';

import '../../notify/notifier.dart';
import '../../work/photo_runs.dart';
import '../shell/camera_screen.dart' show PhotoKit;

// liegt über dem Navigator, gestartet wird von „Heute“, aus dem Editor und aus „Haushalt“
class RoundScope extends InheritedWidget {
  const RoundScope({super.key, required this.runs, required this.notifier, required this.kit, required super.child});

  // eine Instanz für die ganze App, eine zweite nähme ihr am Kanal die Meldungen weg
  final PhotoRuns runs;
  final Notifier notifier;
  final PhotoKit kit;

  // ändert sich nie, darum ohne Abhängigkeit und auch in initState erlaubt
  static RoundScope? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<RoundScope>();

  @override
  bool updateShouldNotify(RoundScope oldWidget) => false;
}
