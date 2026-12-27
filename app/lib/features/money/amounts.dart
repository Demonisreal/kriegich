import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show dayAndMonth;

final _plain = RegExp(r'^(\d{1,7})(?:[.,](\d{1,2}))?$');
final _grouped = RegExp(r'^([1-9]\d{0,2}(?:\.\d{3}){1,2})(?:,(\d{1,2}))?$');

// Cent, null wenn es nicht eindeutig ist: „1,500“ kann beides heißen
int? parseCents(String typed, {bool minus = false}) {
  var text = typed.replaceAll(RegExp(r'[\s\u00a0€]'), '');
  final below = text.startsWith('-') || text.startsWith('−');
  if (below) {
    if (!minus) return null;
    text = text.substring(1);
  }
  final found = _plain.firstMatch(text) ?? _grouped.firstMatch(text);
  if (found == null) return null;
  final cents = int.parse(found[1]!.replaceAll('.', '')) * 100 + int.parse((found[2] ?? '').padRight(2, '0'));
  return below ? -cents : cents;
}

String thousands(int n) => '$n'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => '.');

// ohne Euro-Zeichen, so steht es auch im Feld
String amountOf(int cents) =>
    '${cents < 0 ? '−' : ''}${thousands(cents.abs() ~/ 100)},${'${cents.abs() % 100}'.padLeft(2, '0')}';

// geschützt, damit der Betrag nie umbricht
String euros(int cents) => '${amountOf(cents)}\u00a0€';

String spokenEuros(int cents) =>
    [if (cents < 0) 'minus', '${cents.abs() ~/ 100} Euro', if (cents % 100 != 0) '${cents.abs() % 100}'].join(' ');

String leftText(String to, int whole, String today) {
  final n = whole.abs();
  final verb = whole < 0 ? (n == 1 ? 'fehlt' : 'fehlen') : (n == 1 ? 'bleibt' : 'bleiben');
  return 'Bis ${nearDay(to, today)} $verb ungefähr ${thousands(n)}\u00a0€.';
}

// das Jahr nur, wenn der Tag sonst auch ein anderer sein könnte
String nearDay(String day, String today) {
  final clear = day.compareTo(today) < 0
      ? day.substring(0, 4) == today.substring(0, 4)
      : day.compareTo('${int.parse(today.substring(0, 4)) + 1}${today.substring(4)}') < 0;
  return clear ? dayAndMonth(day) : fullDay(day);
}

String dueWord(String day, String today) => switch (daysFrom(today, day)) {
  0 => 'heute',
  1 => 'morgen',
  _ => 'am ${nearDay(day, today)}',
};

String fullDay(String day) => '${dayAndMonth(day)} ${day.substring(0, 4)}';
