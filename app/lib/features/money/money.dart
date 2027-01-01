import 'package:material_ui/material_ui.dart';

import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/money.dart';
import '../../src/rust/api/money.dart';
import '../../theme.dart';
import '../tasks/labels.dart' show daysFrom;
import 'amounts.dart';

const moneyHeading = 'Geld';
const moneyOff =
    'Aus heißt: keine Kündigungsfrist in Heute und keine Erinnerung daran. Deine Einträge bleiben gespeichert.';

const itemIdeas = [
  'Miete',
  'Strom',
  'Gas',
  'Wasser',
  'Handy',
  'Internet',
  'Versicherung',
  'Gehalt',
  'Rundfunkbeitrag',
  'Fitnessstudio',
  'Streaming',
];
const spendIdeas = ['Einkauf', 'Drogerie', 'Kleidung', 'Essen gehen', 'Tanken', 'Geschenk', 'Reparatur'];

const rhythms = {1: 'Jeden Monat', 3: 'Alle 3 Monate', 6: 'Alle 6 Monate', 12: 'Jedes Jahr'};

String spentName(Spent s) => s.what.isNotEmpty ? s.what : (s.receipt ? 'Kassenbon' : 'Ausgabe');

// ist „Sparen“ aus, steht kein Wunsch da
String savedName(Spent s, {required bool named}) =>
    [s.cents < 0 ? 'Aus dem Topf' : 'Zurückgelegt', if (named && s.what.isNotEmpty) s.what].join(': ');

String lowerFirst(String text) => text[0].toLowerCase() + text.substring(1);

const inYourContract = 'Steht in deinem Vertrag.';
const amountMissing = 'Tipp noch einen Betrag ein, zum Beispiel 14,99.';
const amountUnclear = 'Den Betrag verstehe ich nicht ganz. Tipp ihn so: 14,99 oder 1.500,00.';

// Versicherungen nimmt das Gesetz von der kurzen Verlängerung aus
bool isInsurance(String title) => title.toLowerCase().contains('versicherung');

String contractText(CancelInfo? cancel, String today) => switch (cancel?.kind) {
  null => 'Frist fehlt noch',
  CancelKind.until => 'kündbar bis ${nearDay(cancel!.by!, today)}',
  CancelKind.anyTime => 'monatlich kündbar',
  CancelKind.ending => 'endet am ${nearDay(cancel!.ends!, today)}',
  CancelKind.ended => 'beendet',
};

String termText(CancelInfo? cancel, String today) => switch (cancel?.kind) {
  CancelKind.until => [
    'Kündigen geht bis ${nearDay(cancel!.by!, today)}.',
    if (daysFrom(today, cancel.by!) > 7) 'Eine Woche früher ist sicherer.',
  ].join(' '),
  CancelKind.anyTime =>
    'Kündigen geht jeden Monat. Kommt die Kündigung heute an, endet es am ${nearDay(cancel!.ends!, today)}.',
  _ => inYourContract,
};

String startText(int day) => day == 31 ? 'am letzten Tag' : 'am $day.';

// was getan ist und wie es wieder weggeht
typedef Done = ({String text, Undo undo});

void showDone(BuildContext context, Done done) => snack(
  context,
  done.text,
  undo: () async {
    try {
      await done.undo();
    } catch (e) {
      logCause('Geld nicht zurückgenommen', e);
      if (context.mounted) showDone(context, (text: notSaved, undo: done.undo));
    }
  },
);

// Stand der Kachel, ohne Betrag; hervorgehoben nur, solange „Heute“ nach einer Frist fragt
Future<({String text, bool due})> moneyStatus(AppDb db, {required DateTime now}) async {
  if (!(await db.prefs()).moneyOn) return (text: 'Aus', due: false);
  final today = calendarDay(now);
  if (await db.nextDeadline(now) case final next?) {
    return (text: 'Frist bis ${nearDay(next.cancel.by!, today)}', due: true);
  }
  return switch (await db.lastBalance()) {
    null => (text: 'Noch kein Stand', due: false),
    final stand => (text: 'Stand vom ${nearDay(stand.day, today)}', due: false),
  };
}
