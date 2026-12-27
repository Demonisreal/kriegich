import 'package:flutter/widgets.dart';

import '../../pair/pace.dart';
import '../../pair/together.dart';
import '../../wake/wake.dart';

// liegt über dem Navigator, die Einkaufsliste öffnet sich von vielen Seiten; fehlt ohne SCHRITT_SERVER
class PairScope extends InheritedWidget {
  const PairScope({super.key, required this.pace, required this.waker, required super.child});

  final PairPace pace;
  final Waker waker;

  Together get together => pace.together;

  // ändert sich nie, darum ohne Abhängigkeit und auch in initState erlaubt
  static PairScope? maybeOf(BuildContext context) => context.getInheritedWidgetOfExactType<PairScope>();

  @override
  bool updateShouldNotify(PairScope oldWidget) => false;
}
