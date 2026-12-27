import '../tasks/labels.dart' show clock;

const noteChips = ['Hat gut geklappt', 'Nur kurz', 'War anstrengend', 'Mit Musik'];

String minutesWord(int minutes) => minutes == 1 ? '1\u00a0Minute' : '$minutes\u00a0Minuten';

String untilText(DateTime end) => 'bis ${clock(end.hour * 60 + end.minute)}';

String runsText(DateTime end) => 'läuft ${untilText(end)}';

String focusOpenLabel(String title) => '$title, Timer läuft. Öffnen';

// grob, die Ortung ist es auch
String distanceText(int meters) {
  final near = (meters / 50).round() * 50;
  return near < 1000 ? 'etwa $near\u00a0m' : 'etwa ${(meters / 1000).round()}\u00a0km';
}
