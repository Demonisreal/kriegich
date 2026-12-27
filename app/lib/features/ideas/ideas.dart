import 'package:drift/drift.dart' show Value;

import '../../data/db.dart';
import '../../data/ideas.dart';
import '../../src/rust/api/ideas.dart';
import '../../src/rust/api/outing.dart' show SpotWish;
import '../tasks/labels.dart' show daysFrom;
import '../today/today.dart' show daysBefore;

// auf der Kachel und unter „Bereiche“, die Seite selbst fragt „Was mache ich heute?“
const ideasHeading = 'Ideen für heute';
const ideasTitle = 'Was mache ich heute?';
const ideasOff = 'Aus heißt: keine Vorschläge für leere Tage. Deine Ideen bleiben gespeichert.';

const kindLabels = {
  IdeaKind.watch: 'Film oder Serie',
  IdeaKind.play: 'Spiel',
  IdeaKind.place: 'Ort',
  IdeaKind.people: 'Leute',
  IdeaKind.hobby: 'Hobby',
};
const energyLabels = ['wenig', 'etwas', 'viel'];
const spanLabels = ['kurz', '1 bis 2 Stunden', 'länger'];
const companyLabels = {Company.alone: 'allein', Company.together: 'mit anderen', Company.any: 'egal'};
// 1 eher nicht, 2 ging so, 3 gern
const ideaLiked = {3: 'gern', 2: 'ging so', 1: 'eher nicht'};

typedef Draft = ({String title, IdeaKind kind, int energy, int span, int cost, bool dry, bool company, bool again});

Draft _new(
  IdeaKind kind,
  String title,
  int energy,
  int span,
  int cost, {
  bool dry = false,
  bool company = false,
  bool again = true,
}) => (title: title, kind: kind, energy: energy, span: span, cost: cost, dry: dry, company: company, again: again);

final ideaTemplates = [
  _new(IdeaKind.watch, 'Lieblingsfilm noch mal', 1, 1, 0),
  _new(IdeaKind.watch, 'Eine Folge einer Serie', 1, 0, 0),
  _new(IdeaKind.watch, 'Doku', 1, 0, 0),
  _new(IdeaKind.watch, 'Film aus der Kindheit', 1, 1, 0),
  _new(IdeaKind.watch, 'Kino', 2, 2, 1),
  _new(IdeaKind.play, 'Handyspiel', 1, 0, 0),
  _new(IdeaKind.play, 'Konsole oder PC', 1, 1, 0),
  _new(IdeaKind.play, 'Puzzle', 1, 1, 0),
  _new(IdeaKind.play, 'Kartenspiel', 2, 1, 0, company: true),
  _new(IdeaKind.play, 'Brettspiel', 2, 2, 0, company: true),
  _new(IdeaKind.play, 'Kreuzworträtsel', 1, 0, 0),
  _new(IdeaKind.place, 'Runde um den Block', 1, 0, 0, dry: true),
  _new(IdeaKind.place, 'Park', 2, 1, 0, dry: true),
  _new(IdeaKind.place, 'Wald', 2, 2, 0, dry: true),
  _new(IdeaKind.place, 'Café', 2, 1, 1),
  _new(IdeaKind.place, 'Bücherei', 2, 1, 0),
  _new(IdeaKind.place, 'Museum', 3, 2, 1),
  _new(IdeaKind.place, 'Schwimmbad', 3, 2, 1),
  _new(IdeaKind.place, 'Flohmarkt', 3, 1, 1, dry: true),
  _new(IdeaKind.place, 'See oder Fluss', 2, 2, 0, dry: true),
  _new(IdeaKind.people, 'Jemandem schreiben', 1, 0, 0, company: true),
  _new(IdeaKind.people, 'Jemanden anrufen', 2, 0, 0, company: true),
  _new(IdeaKind.people, 'Zusammen kochen', 3, 2, 1, company: true),
  _new(IdeaKind.people, 'Spaziergang zu zweit', 2, 1, 0, dry: true, company: true),
  _new(IdeaKind.people, 'Familie besuchen', 3, 2, 0, company: true),
  _new(IdeaKind.hobby, 'Musik hören', 1, 0, 0),
  _new(IdeaKind.hobby, 'Hörbuch', 1, 0, 0),
  _new(IdeaKind.hobby, 'Lesen', 1, 0, 0),
  _new(IdeaKind.hobby, 'Malen oder Zeichnen', 1, 1, 0),
  _new(IdeaKind.hobby, 'Backen', 2, 1, 1),
  _new(IdeaKind.hobby, 'Fotos machen', 2, 1, 0),
  _new(IdeaKind.hobby, 'Instrument spielen', 2, 0, 0),
  _new(IdeaKind.hobby, 'Basteln', 2, 1, 0),
  _new(IdeaKind.hobby, 'Radfahren', 3, 1, 0, dry: true),
  _new(IdeaKind.hobby, 'Etwas reparieren', 3, 1, 0),
];

// was selbst getippt ist oder aus den eigenen Aktivitäten kommt; ein Film ist nach einmal gesehen
Draft ownIdea(IdeaKind kind, String title) =>
    _new(kind, title.trim(), 2, 1, 0, company: kind == IdeaKind.people, again: kind != IdeaKind.watch);

IdeasCompanion ideaRow(Draft d) => IdeasCompanion(
  title: Value(d.title),
  kind: Value(d.kind),
  energy: Value(d.energy),
  span: Value(d.span),
  cost: Value(d.cost),
  dry: Value(d.dry),
  company: Value(d.company),
  again: Value(d.again),
);

bool sameIdea(String a, String b) => a.trim().toLowerCase() == b.trim().toLowerCase();

typedef IdeaStand = ({
  String day,
  bool on,
  List<Idea> ideas,
  // die neuesten zuerst
  List<IdeaDone> log,
  int energy,
  List<String> activities,
  // Ausflug ist an
  bool outings,
});

Future<IdeaStand> loadIdeas(AppDb db) => db.transaction(() async {
  final prefs = await db.prefs();
  final day = await db.today();
  final yesterday = daysBefore(day, 1);
  final drive = {for (final m in await db.moodsBetween(yesterday, day)) m.day: m.drive};
  return (
    day: day,
    on: prefs.ideasOn,
    ideas: await db.liveIdeas(),
    log: await db.liveIdeaLog(),
    energy: ideaEnergy(today: drive[day], yesterday: drive[yesterday]),
    activities: [
      if (prefs.activitiesOn)
        for (final a in await db.liveActivities()) a.name,
    ],
    outings: prefs.outingsOn,
  );
});

// wozu es im Ausflug Ziele gibt; „Runde um den Block“ ist keiner
SpotWish? dayWish(Idea i) => i.kind != IdeaKind.place
    ? null
    : const {
        'park': SpotWish.garden,
        'wald': SpotWish.loop,
        'museum': SpotWish.museum,
        'see oder fluss': SpotWish.lake,
      }[i.title.trim().toLowerCase()];

String ideaCount(int n) => switch (n) {
  0 => 'Noch keine',
  1 => '1 Idee',
  _ => '$n Ideen',
};

String ideasState(IdeaStand stand) => stand.on ? ideaCount(stand.ideas.length) : 'Aus';

// nie fällig, das ist keine Aufgabe
Future<({String text, bool due})> ideasStatus(AppDb db) async => (text: ideasState(await loadIdeas(db)), due: false);

String ideaMeta(Idea i) => [
  if (i.dry) 'draußen',
  if (i.company) 'mit\u00a0anderen',
  // zusammen umbrechen, nicht „kostet“ von „nichts“ trennen
  spanLabels[i.span].replaceAll(' ', '\u00a0'),
  'kostet\u00a0${const ['nichts', 'wenig', 'mehr'][i.cost]}',
].join(' · ');

String? lastDoneText(String ideaId, List<IdeaDone> log, String today) {
  final last = log.where((d) => d.ideaId == ideaId).firstOrNull?.day;
  if (last == null) return null;
  return switch (daysFrom(last, today)) {
    <= 0 => 'zuletzt heute',
    1 => 'zuletzt gestern',
    final n when n < 14 => 'zuletzt vor $n Tagen',
    final n when n < 60 => 'zuletzt vor ${n ~/ 7} Wochen',
    final n when n < 365 => 'zuletzt vor ${n ~/ 30} Monaten',
    _ => 'zuletzt vor über einem Jahr',
  };
}

// nur der neueste Eintrag, damit sich nie Fragen stapeln; made entstand eben erst auf dieser Seite
({IdeaDone done, Idea idea})? openQuestion(IdeaStand stand, Set<String> made) {
  final done = stand.log.firstOrNull;
  if (done == null || done.asked || made.contains(done.id)) return null;
  final idea = stand.ideas.where((i) => i.id == done.ideaId).firstOrNull;
  return idea == null ? null : (done: done, idea: idea);
}
