import 'package:material_ui/material_ui.dart';

import '../../data/cabinet.dart';
import '../../data/cause.dart';
import '../../data/db.dart';
import '../../theme.dart';
import '../health/fields.dart' show tellChange;
import '../health/health.dart' show fullDate;
import '../history/labels.dart' show monthLabel;

const cabinetHeading = 'Hausapotheke';
const cabinetOff = 'Aus heißt: keine Zeile in „Heute“. Deine Einträge bleiben gespeichert.';
const cabinetSaved =
    'Die Hausapotheke steht in deiner Sicherungsdatei, sobald du eine speicherst. Auf deinen Server kommt sie nie.';
const cabinetEmpty = 'Noch nichts eingetragen. Fang mit dem an, was gerade vor dir liegt.';
const cabinetOver = 'In der Hausapotheke ist etwas abgelaufen.';
const cabinetToss =
    'Alte Mittel dürfen meist in den Hausmüll, so dass niemand drankommt. Nicht in die Toilette und nicht ins '
    'Waschbecken. Steht im Beipackzettel etwas anderes, gilt das.';

const cabinetPlaces = {
  CabinetPlace.bath: 'Bad',
  CabinetPlace.kitchen: 'Küche',
  CabinetPlace.bedroom: 'Schlafzimmer',
  CabinetPlace.hall: 'Flur',
  CabinetPlace.fridge: 'Kühlschrank',
  CabinetPlace.bag: 'Tasche',
};

const remedyIdeas = [
  'Ibuprofen', 'Paracetamol', 'Cetirizin', 'Loratadin', 'Nasenspray', 'Augentropfen', 'Wundsalbe', //
  'Halstabletten',
];

String cabinetLine(CabinetRow row) {
  final parts = [
    if (realMonth(row.expires) case final month?) 'bis Ende ${monthLabel(month)}',
    ?cabinetPlaces[row.place],
    if (row.placeName.isNotEmpty) row.placeName,
  ];
  if (parts.isEmpty) return '';
  final line = parts.join(', ');
  return line[0].toUpperCase() + line.substring(1);
}

String cabinetStand(int entries) => switch (entries) {
  0 => 'Noch leer',
  1 => '1\u00a0Eintrag',
  _ => '$entries\u00a0Einträge',
};

// nie ein Name und nie „abgelaufen“, die Kachel sieht jeder, der mit aufs Handy schaut
Future<String> cabinetStatus(AppDb db) async =>
    (await db.prefs()).cabinetOn ? cabinetStand((await db.liveCabinet()).length) : 'Aus';

// „Später“ auf „Heute“
Future<void> quietCabinetRow(BuildContext context, AppDb db) async {
  try {
    final (:until, :undo) = await db.quietCabinet(await db.today());
    if (context.mounted) await tellChange(context, () async => (text: 'Ruhig bis ${fullDate(until)}', undo: undo));
  } catch (e) {
    logCause('Hausapotheke nicht gespeichert', e);
    if (context.mounted) snack(context, notSaved);
  }
}
