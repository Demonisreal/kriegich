import 'package:drift/drift.dart';

import '../src/rust/api/ideas.dart';
import 'db.dart';

extension IdeaData on AppDb {
  Stream<void> get ideaChanges => tableUpdates(TableUpdateQuery.onAllTables([ideas, ideaLog, settings]));

  Future<List<Idea>> liveIdeas() =>
      (select(ideas)
            ..where((i) => i.deletedAt.isNull())
            ..orderBy([(i) => OrderingTerm.asc(i.id)]))
          .get();

  // die neuesten zuerst
  Future<List<IdeaDone>> liveIdeaLog() =>
      (select(ideaLog)
            ..where((d) => d.deletedAt.isNull())
            ..orderBy([(d) => OrderingTerm.desc(d.day), (d) => OrderingTerm.desc(d.id)]))
          .get();

  Future<String> saveIdea(IdeasCompanion idea) async {
    final row = idea.copyWith(id: idea.id.present ? idea.id : Value(newId()), updatedAt: Value(DateTime.now()));
    await into(ideas).insertOnConflictUpdate(row);
    return row.id.value;
  }

  Future<void> deleteIdeas(List<String> ids, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(ideas)..where((i) => i.id.isIn(ids))).write(
      IdeasCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // je Idee und Tag ein Eintrag; null, wenn sie heute schon dasteht
  Future<String?> doIdea(String ideaId) => transaction(() async {
    final day = await today();
    final there = await (select(
      ideaLog,
    )..where((d) => d.ideaId.equals(ideaId) & d.day.equals(day) & d.deletedAt.isNull())).get();
    if (there.isNotEmpty) return null;
    final id = newId();
    await into(ideaLog).insert(IdeaLogCompanion.insert(id: id, ideaId: ideaId, day: day, updatedAt: DateTime.now()));
    return id;
  });

  Future<void> undoIdea(String logId) => (update(ideaLog)..where((d) => d.id.equals(logId))).write(
    IdeaLogCompanion(deletedAt: Value(DateTime.now()), updatedAt: Value(DateTime.now())),
  );

  // ohne liked übersprungen, die Frage kommt dann nicht wieder
  Future<void> rateIdea(String logId, int? liked, {bool asked = true}) =>
      (update(ideaLog)..where((d) => d.id.equals(logId))).write(
        IdeaLogCompanion(liked: Value(liked), asked: Value(asked), updatedAt: Value(DateTime.now())),
      );
}

IdeaFact ideaFact(Idea i) => IdeaFact(
  id: i.id,
  kind: i.kind,
  energy: i.energy,
  span: i.span,
  cost: i.cost,
  dry: i.dry,
  company: i.company,
  again: i.again,
);

IdeaPast ideaPast(IdeaDone d) => IdeaPast(ideaId: d.ideaId, day: d.day, liked: d.liked);
