import 'db.dart';

// wofür Mika schon gelesen hat, was verschickt wird
enum AiTold {
  receipt('receipt-told'),
  recipe('recipe-told'),
  pack('pack-told'),
  fridge('fridge-told'),
  dishes('dishes-told'),
  flyer('flyer-told');

  const AiTold(this.hint);

  final String hint;
}

extension AiNotices on AppDb {
  Future<bool> told(AiTold what) async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(what.hint))).get()).isNotEmpty;

  // gilt für immer wie closePlaceHint
  Future<void> noteTold(AiTold what) =>
      into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: '9999-12-31', what: what.hint));
}
