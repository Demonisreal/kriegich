import '../../data/db.dart';
import '../../data/key.dart' show KeyUnreadable;
import '../../pair/ledger.dart';
import '../../pair/together.dart';
import '../../sync/api.dart';
import '../../theme.dart' show notSaved;

const pairHeading = 'Zu zweit';
const pairOff =
    'Aus heißt: Nichts geht hinaus, nichts kommt an. Nur ein begonnenes Löschen auf dem Server läuft zu Ende. Was du an Gemeinsamem änderst, folgt erst, wenn du es wieder einschaltest.';

const badCode = 'Dieser Code gilt nicht. Lass dir einen neuen zeigen.';
const listFull = 'Mehr passt gerade nicht auf die gemeinsame Liste.';
const onlyHere = '$listFull Der Eintrag steht nur bei dir.';

String pairLine(PairRow? pair) => switch (pair) {
  null => 'Noch niemand verbunden',
  PairRow(state: PairState.ended) => 'Verbindung beendet',
  PairRow(state: PairState.waiting, place: 1) => 'Einladung noch offen',
  PairRow(state: PairState.waiting) => 'Fast fertig',
  PairRow(:final label) => 'Verbunden: $label',
};

const _unreachable = 'Der Server ist gerade nicht erreichbar. Versuch es später noch mal.';

// fürs Einladen und Beitreten; die Ursache steht im Log
String pairRefusal(Object e) => switch (e) {
  InviteInvalid() => badCode,
  PairOver() => 'Die Verbindung wurde beendet.',
  NoAnswer() || Untrusted() => _unreachable,
  Offline() => 'Kein Netz. Versuch es noch mal, sobald du wieder verbunden bist.',
  ApiError(code: 'unauthorized' || 'refresh_invalid' || 'session_revoked') =>
    'Zum Einladen brauchst du dein Konto am Server. Melde dich dort neu an.',
  ApiError(code: 'taken_over') => 'Dein Konto sichert gerade von einem anderen Handy. Lade von dort ein.',
  KeyUnreadable() => 'Der sichere Speicher ist gerade nicht lesbar. Starte das Handy neu und versuch es noch mal.',
  ApiError() => _unreachable,
  _ => notSaved,
};

// ändert sich das, rücken auf der Liste Zeilen nach
List<(String, bool)> sharedOrder(List<(ShopItem, Grocery)> list, Set<String> shared) => [
  for (final (row, _) in list)
    if (shared.contains(row.id)) (row.id, row.doneAt != null),
];

Future<String> pairStatus(AppDb db) async =>
    (await db.prefs()).togetherOn ? pairLine(await PairLedger(db).pair()) : 'Aus';
