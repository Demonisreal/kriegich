import '../../data/db.dart';
import '../../data/money.dart';
import '../../data/savings.dart';
import '../../data/savings_tables.dart';
import '../../src/rust/api/money.dart';
import '../../src/rust/api/savings.dart';
import '../money/amounts.dart';
import '../today/today.dart' show daysBefore, monthNames;

const savingsHeading = 'Sparen';
const savingsOff = 'Aus heißt: In „Geld“ steht nichts mehr von deinen Wünschen. Deine Einträge bleiben gespeichert.';

const goalIdeas = ['Kopfhörer', 'Fahrrad', 'Neues Handy', 'Ein Wochenende weg', 'Möbel', 'Kleidung'];
const goalPrices = [5000, 10000, 25000, 50000];
const smallSteps = [200, 500, 1000, 2000];
const keepIdeas = [0, 5000, 10000, 20000];
const monthIdeas = [30000, 50000, 70000, 90000];

const _oldPrice = 90;

// „150 €“ statt „150,00 €“
String price(int cents) => euros(cents).replaceFirst(',00\u00a0', '\u00a0');

String roughly(int cents) => price((cents / 100).round() * 100);

String aboutText(AboutDay about, String today) {
  final [year, month, _] = about.day.split('-');
  return [
    switch (about.part_) {
      MonthPart.start => 'Anfang',
      MonthPart.middle => 'Mitte',
      MonthPart.end => 'Ende',
    },
    monthNames[int.parse(month) - 1],
    // in einem Jahr heißt der Monat wieder so wie dieser
    if (month == today.substring(5, 7) && year != today.substring(0, 4)) year,
  ].join('\u00a0');
}

// der Name kommt von Mika, darum ohne Artikel
String? becauseText(MoneyDue? due, List<MoneyItem> items) =>
    switch (items.where((m) => m.id == due?.item).firstOrNull) {
      null => null,
      final item => 'Vorher geht noch ab: ${item.title}, ${price(item.cents)}.',
    };

// null, wenn etwas fehlt, das für alle Wünsche gilt
String? whenText(SaveWhen? when, MoneyPage money) => switch (when) {
  SaveWhen(kind: SaveWhenKind.now) => 'Das ist jetzt drin.',
  SaveWhen(kind: SaveWhenKind.from, :final from?, :final because) => [
    'Bezahlbar etwa ${aboutText(from, money.day)}.',
    ?becauseText(because, money.items),
  ].join(' '),
  SaveWhen(kind: SaveWhenKind.unseen) =>
    'Mit den Zahlen von heute sehe ich noch keinen Zeitpunkt. Der Wunsch bleibt stehen.',
  _ => null,
};

enum Lack { rule, money, balance, oldBalance, income }

Lack? lackOf(SavingsPage page) {
  if (page.open.any((w) => w.when == null)) return Lack.rule;
  final kinds = {for (final w in page.open) w.when!.kind};
  if (kinds.contains(SaveWhenKind.noBalance)) return page.money.prefs.moneyOn ? Lack.balance : Lack.money;
  if (kinds.contains(SaveWhenKind.oldBalance)) return Lack.oldBalance;
  return kinds.contains(SaveWhenKind.noIncome) ? Lack.income : null;
}

const lackText = {
  Lack.rule: 'Das ließ sich gerade nicht ausrechnen.',
  Lack.money: 'Damit ich sagen kann, wann etwas drin ist, brauche ich „Geld“.',
  Lack.balance: 'Trag in „Geld“ deinen Kontostand ein, dann rechne ich mit.',
  Lack.oldBalance: 'Mit einem neuen Kontostand kann ich wieder rechnen.',
  Lack.income: 'In „Geld“ fehlt noch, wann bei dir etwas reinkommt.',
};

// ohne Tageswert stimmt nur, was der Topf allein bezahlt
bool asksMonth(SavingsPage page) =>
    page.daily == null && lackOf(page) == null && page.open.any((w) => w.pot < w.goal.cents);

String? timeText(SavingsPage page, Wished w) =>
    page.daily == null && w.pot < w.goal.cents ? null : whenText(w.when, page.money);

String liesText(int cents, String rest) => '${price(cents)} ${cents == 100 ? 'liegt' : 'liegen'} $rest';

String readyText(String title, int cents) => liesText(cents, 'für $title bereit.');

String potText(int pot, int cents) => switch (cents - pot) {
  _ when pot == 0 => 'Noch nichts zurückgelegt.',
  0 => liesText(pot, 'bereit, das reicht genau.'),
  < 0 && final over => '${liesText(pot, 'bereit.')} ${price(-over)} sind übrig.',
  final missing => liesText(pot, 'bereit, ${price(missing)} ${missing == 100 ? 'fehlt' : 'fehlen'} noch.'),
};

// der erste Satz trägt dieselbe Zahl wie „Geld“
List<String> buyTexts(SaveBuy buy, SavingsPage page) {
  final account = buy.account;
  if (account == null) return const ['Das zahlt dein Topf. Auf dem Konto ändert sich nichts.'];
  final day = page.money.day;
  final before = account.leftEuros, after = account.leftAfterEuros;
  final left = leftText(page.money.outlook!.to, after, day);
  String whole(int euros) => price(euros.abs() * 100);
  final titles = {for (final w in page.open) w.goal.id: w.goal.title};
  return [
    before >= 0 && after < 0
        ? '$left Ohne den Kauf ${before == 1 ? 'bleibt' : 'bleiben'} ${whole(before)}.'
        : '${left.substring(0, left.length - 1)} statt ${whole(before)}.',
    // ohne Tageswert ist der Rest geraten
    if (page.daily != null) ...[
      switch (account.afterwards) {
        SaveAfter(kind: SaveAfterKind.tight, day: final until?) =>
          'Danach wird es eng, bis etwa ${aboutText(until, day)}.',
        SaveAfter(kind: SaveAfterKind.short, day: final on?, :final because) => [
          'Bis ${aboutText(on, day)} fehlen dann etwa ${whole(account.lowestEuros)}.',
          ?becauseText(because, page.money.items),
        ].join(' '),
        _ => 'Das reicht auch für die Zeit danach.',
      },
      for (final m in account.moved)
        '${titles[m.wish]}: dann ${_whenWord(m.after, day, about: true)} statt ${_whenWord(m.before, day)}.',
    ],
  ];
}

String _whenWord(SaveWhen when, String today, {bool about = false}) => switch (when) {
  SaveWhen(kind: SaveWhenKind.now) => 'jetzt',
  SaveWhen(:final from?) => '${about ? 'etwa ' : ''}${aboutText(from, today)}',
  _ => 'noch kein Zeitpunkt',
};

// Monat, wenn der Preis so alt ist, dass man nachsehen sollte
String? oldPriceMonth(SaveGoalRow goal, String today) => goal.priceDay.compareTo(daysBefore(today, _oldPrice)) < 0
    ? monthNames[int.parse(goal.priceDay.substring(5, 7)) - 1]
    : null;

bool sleptOnIt(SaveGoalRow goal, String today) => goal.askDay != null && goal.askDay!.compareTo(today) <= 0;

String stepText(GoalStep step, String goalId) {
  final SaveStepRow(:cents, :way, :toGoalId) = step.step;
  final sum = price(cents.abs());
  if (way == PotWay.transfer) {
    final other = step.other!.isEmpty ? 'Gelöschter Wunsch' : step.other!;
    return toGoalId == goalId ? 'Umgelegt von $other: $sum' : 'Umgelegt zu $other: $sum';
  }
  return cents < 0 ? 'Gebraucht: $sum' : 'Zurückgelegt: $sum';
}

String doneText(SaveGoalRow goal, String today) => switch (goal.state) {
  GoalState.gifted => 'Geschenkt bekommen am ${nearDay(goal.doneDay!, today)}',
  _ => 'Gekauft am ${nearDay(goal.doneDay!, today)}, ${price(goal.paidCents ?? goal.cents)}',
};

String wishCount(int n) => switch (n) {
  0 => 'Noch kein Wunsch',
  1 => '1 Wunsch',
  _ => '$n Wünsche',
};

// nur https, sonst öffnete ein Tipp beliebige Apps
String? linkOf(String typed) {
  final text = typed.trim();
  final link = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  return link != null && link.isScheme('https') && link.host.contains('.') ? '$link' : null;
}

// Stand der Kachel, nie ein Betrag oder Name
Future<String> savingsStatus(AppDb db) async {
  if (!(await db.prefs()).savingsOn) return 'Aus';
  return wishCount((await db.liveGoals()).where((g) => g.state == GoalState.open).length);
}
