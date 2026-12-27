import 'package:flutter/widgets.dart';

import '../../lock/unlocker.dart';
import '../../sync/link.dart';
import '../../update/update_run.dart';

// liegt über dem Navigator, damit jede Seite an den Abgleich kommt; fehlt ohne SCHRITT_SERVER
class ServerScope extends InheritedWidget {
  const ServerScope({super.key, required this.link, required this.unlocker, this.updates, required super.child});

  final Link link;
  final Unlocker unlocker;
  final UpdateRun? updates;

  // ändert sich nie, darum ohne Abhängigkeit und auch in initState erlaubt
  static ServerScope? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<ServerScope>();

  static ServerScope of(BuildContext context) => maybeOf(context)!;

  @override
  bool updateShouldNotify(ServerScope oldWidget) => false;
}
