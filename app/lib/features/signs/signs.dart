import '../../data/cause.dart';
import '../../data/db.dart';
import '../../data/signs.dart';
import '../../src/rust/api/signs.dart';
import '../history/evening_check.dart' show driveWords, eveningOn, moodWords, nightText;
import '../history/history.dart' show statsInput;
import '../therapy/questionnaires.dart' show asksElevated;
import '../today/today.dart' show daysBefore, weekdayOf;

const myPlan = 'Mein Plan';
const signsHeading = 'Zeichen im Plan';
const signsOff = 'Aus heißt: keine Zeichen und kein Hinweis in Heute. Was du aufgeschrieben hast, bleibt lesbar.';

const withdrawal = 'Rückzug';
const brooding = 'Ich grüble viel';

// ohne „Aufgedreht“, das hängt an der Frage im Abend-Check
const measuredKinds = [
  SignKind.left,
  SignKind.anxious,
  SignKind.driveLow,
  SignKind.moodLow,
  SignKind.sleepShort,
  SignKind.sleepLong,
  SignKind.silent,
];

String chipOf(SignKind kind) => switch (kind) {
  SignKind.own => 'Eigenes',
  SignKind.left => 'Alltag bleibt liegen',
  SignKind.anxious => 'Mehr Angst',
  SignKind.driveLow => 'Wenig Antrieb',
  SignKind.moodLow => 'Schwere Stimmung',
  SignKind.sleepShort => 'Wenig Schlaf',
  SignKind.sleepLong => 'Viel Schlaf',
  SignKind.elevated => 'Aufgedreht',
  SignKind.silent => 'Nichts eingetragen',
};

String nameOf(Sign sign) => sign.label ?? chipOf(sign.kind);

String _inNotice(Sign sign) => switch (sign.kind) {
  SignKind.left => 'volle Tage, an denen wenig ging',
  SignKind.anxious => 'mehr Angst',
  SignKind.driveLow => 'wenig Antrieb',
  SignKind.moodLow => 'schwere Stimmung',
  SignKind.sleepShort => 'kurze Nächte',
  SignKind.sleepLong => 'lange Nächte',
  _ => nameOf(sign),
};

// Schritte des Steppers, beim Schlaf halbe Stunden
typedef Bound = ({int start, int min, int max, int step, String label, String Function(int) text});

Bound? boundOf(SignKind kind) => switch (kind) {
  SignKind.anxious => (start: 5, min: 1, max: 10, step: 1, label: 'Stärke', text: (n) => 'ab Stärke $n'),
  SignKind.driveLow => (
    start: 2,
    min: 1,
    max: 4,
    step: 1,
    label: 'Antrieb',
    text: (n) => n == 1 ? '„${driveWords[0]}“' : 'höchstens „${driveWords[n - 1]}“',
  ),
  SignKind.moodLow => (
    start: 2,
    min: 1,
    max: 4,
    step: 1,
    label: 'Stimmung',
    text: (n) => n == 1 ? '„${moodWords[0]}“' : 'höchstens „${moodWords[n - 1]}“',
  ),
  SignKind.sleepShort => (
    start: 300,
    min: 120,
    max: 540,
    step: 30,
    label: 'Schlaf',
    text: (n) => 'unter ${nightText(n)}',
  ),
  SignKind.sleepLong => (
    start: 600,
    min: 420,
    max: 840,
    step: 30,
    label: 'Schlaf',
    text: (n) => 'über ${nightText(n)}',
  ),
  _ => null,
};

({int start, int min, int max}) daysOf(SignKind kind) => switch (kind) {
  SignKind.silent => (start: 5, min: 3, max: 14),
  SignKind.elevated => (start: 2, min: 2, max: 7),
  _ => (start: 4, min: 2, max: 7),
};

String daysText(SignKind kind, int days) =>
    kind == SignKind.silent ? 'nach $days leeren Tagen' : 'an $days von 7 Tagen';

String signLine(Sign sign) => [
  if ((sign.bound, boundOf(sign.kind)) case (final at?, final bound?))
    sign.kind == SignKind.anxious ? bound.text(at) : '${bound.label} ${bound.text(at)}',
  daysText(sign.kind, sign.days),
].join(', ');

// warum ein Zeichen gerade nicht zählt, null heißt es zählt
String? restsBecause(SignKind kind, Setting prefs, {required bool elevated}) => switch (kind) {
  SignKind.own when !eveningOn(prefs) => 'Der Abend-Check ist unter „Bereiche“ aus. Dieses Zeichen ruht.',
  SignKind.anxious when !prefs.anxietyOn => 'Das Angst-Protokoll ist unter „Bereiche“ aus. Dieses Zeichen ruht.',
  SignKind.driveLow || SignKind.moodLow when !prefs.moodOn => 'Stimmung ist unter „Bereiche“ aus. Dieses Zeichen ruht.',
  SignKind.sleepShort ||
  SignKind.sleepLong when !prefs.sleepOn => 'Schlaf ist unter „Bereiche“ aus. Dieses Zeichen ruht.',
  SignKind.elevated when !elevated => 'Der Abend-Check fragt gerade nicht danach. Dieses Zeichen ruht.',
  _ => null,
};

// die Kachel sagt nie, was im Plan steht
Future<String> planStatus(AppDb db, String today) async {
  if (!(await db.prefs()).signsOn) return 'Aus';
  if (await db.smallView(today) case final view?) return 'Kleinere Ansicht bis ${weekdayOf(view.toDay)}';
  for (final stage in [PlanStage.early, PlanStage.high]) {
    if ((await db.livePlanItems(stage)).any((e) => e.kind != PlanKind.sign)) return 'Für schwere Tage';
  }
  return 'Noch leer';
}

// wie in „Mein Plan“: eigene, auch ohne Abendfrage, und gemessene
Future<int> signCount(AppDb db) async =>
    (await db.livePlanItems(PlanStage.early)).where((e) => e.kind == PlanKind.sign).length +
    (await db.liveSigns()).where((s) => s.kind != SignKind.own).length;

Future<List<Sign>> countedSigns(AppDb db, Setting prefs) async {
  final all = await db.liveSigns();
  final elevated = await elevatedAsked(db, prefs);
  return [
    for (final s in all)
      if (restsBecause(s.kind, prefs, elevated: elevated) == null) s,
  ];
}

Future<bool> elevatedAsked(AppDb db, Setting prefs) async => prefs.moodOn && await asksElevated(db);

Future<SignInput?> signInput(AppDb db, Setting prefs, String today, List<Sign> counted) async {
  final from = counted.fold(daysBefore(today, 90), (from, s) => s.fromDay.compareTo(from) < 0 ? s.fromDay : from);
  final stats = await statsInput(db, today, from);
  if (stats == null) return null;
  return SignInput(
    stats: stats,
    // die Antwort auf den Wiedereinstieg ist auch ein Lebenszeichen, sonst hieße es morgen „seit 8 Tagen nichts“
    traces: {...await db.traces(from), ?prefs.backDay}.toList(),
    asked: [for (final d in await db.signDaysFrom(from)) SignAsked(signId: d.signId, day: d.day, yes: d.yes)],
    signs: [
      for (final s in counted) SignRule(id: s.id, kind: s.kind, bound: s.bound, days: s.days, fromDay: s.fromDay),
    ],
  );
}

String noticeText(SignNotice shown, List<Sign> signs, {bool highPlan = false}) {
  final names = [for (final id in shown.ids) _inNotice(signs.firstWhere((s) => s.id == id))];
  return switch (shown.kind) {
    NoticeKind.high =>
      'In den letzten 7 Tagen hast du öfter „aufgedreht“ eingetragen.'
          '${highPlan ? ' Dafür hast du dir etwas aufgeschrieben.' : ''}',
    NoticeKind.silent =>
      'Seit ${shown.days} Tagen steht hier nichts. Das kann alles Mögliche heißen. '
          'Dein Plan ist da, falls du ihn brauchst.',
    NoticeKind.together => switch (names) {
      [final one] => 'In den letzten 7 Tagen kam eines deiner Zeichen öfter vor: $one.',
      [final one, final two] => 'In den letzten 7 Tagen kamen zwei deiner Zeichen zusammen: $one und $two.',
      _ => 'In den letzten 7 Tagen kamen mehrere deiner Zeichen zusammen.',
    },
  };
}

typedef SignsHint = ({String text, NoticeKind kind, List<String> ids});

// hält den Hinweis im Speicher; neu gerechnet wird nur, wenn sich etwas vor heute, an den Zeichen oder Schaltern ändert
class SignsHints {
  SignsHints(this.db);

  final AppDb db;
  Object? _for;
  SignsHint? _hint;

  // comeback: heute steht der Wiedereinstieg da oder ist schon beantwortet
  Future<SignsHint?> load(String today, {required bool comeback}) async {
    try {
      final prefs = await db.prefs();
      if (!prefs.signsOn) return null;
      final counted = await countedSigns(db, prefs);
      if (counted.isEmpty) return null;
      final now = (
        today,
        prefs.signsNeed,
        prefs.signsRest,
        prefs.backDay,
        [for (final s in counted) s.id].join(' '),
        await db.signsStamp(today),
      );
      if (_for != now) {
        _hint = await _read(prefs, today, counted);
        _for = now;
      }
      if (_hint?.kind == NoticeKind.silent && (comeback || (await db.traces(today)).contains(today))) return null;
      return _hint;
    } catch (e) {
      logCause('Zeichen nicht geprüft', e);
      return null;
    }
  }

  Future<SignsHint?> _read(Setting prefs, String today, List<Sign> counted) async {
    final input = await signInput(db, prefs, today, counted);
    if (input == null) return null;
    final last = await db.lastAnswer();
    final shown = await signNotice(
      input: input,
      need: prefs.signsNeed,
      rest: prefs.signsRest,
      answered: last.any,
      answeredHigh: last.high,
    );
    if (shown == null) return null;
    final highPlan = shown.kind == NoticeKind.high && (await db.livePlanItems(PlanStage.high)).isNotEmpty;
    return (text: noticeText(shown, counted, highPlan: highPlan), kind: shown.kind, ids: shown.ids);
  }
}

String triesText(SignTries tries, List<Sign> signs) {
  final thin = [
    for (final s in signs)
      if (tries.thin.contains(s.id)) '„${nameOf(s)}“',
  ];
  return switch (tries.count) {
    null => 'Für ${_listed(thin)} gibt es noch zu wenig Einträge.',
    0 => 'In den letzten 90 Tagen wäre der Hinweis nicht gekommen.',
    final n => 'In den letzten 90 Tagen wäre der Hinweis $n-mal gekommen.',
  };
}

String _listed(List<String> names) => switch (names) {
  [...final first, final last] when first.isNotEmpty => '${first.join(', ')} und $last',
  _ => names.join(),
};
