import '../../data/key.dart';
import '../../sync/account.dart';
import '../../sync/link.dart';
import '../../sync/store.dart';
import 'link_labels.dart';

typedef ServerStand = ({
  LinkState link,
  // für die Fotos vom Essen, das geht auch ohne Abgleich
  bool signedIn,
  String? email,
  // hier lief der Abgleich schon, etwa vor dem Einspielen einer Sicherung
  bool before,
  int waiting,
  int stuck,
  List<Waiting> open,
  String today,
});

Future<ServerStand> standOf(Link link, Account account) async {
  final store = link.syncer.store;
  final state = await store.state();
  final (:waiting, :stuck) = await store.open();
  return (
    link: state,
    signedIn: await account.signedIn(),
    email: state.email ?? await readSyncEmail(),
    before: state.phase == SyncPhase.none && state.slot == null && await _hadKey(),
    waiting: waiting,
    stuck: stuck,
    open: await store.waiting(),
    today: await store.db.today(),
  );
}

Future<bool> _hadKey() async {
  try {
    return (await syncSlots()).isNotEmpty;
  } on KeyUnreadable {
    return false;
  }
}

// solange das so ist, weiß niemand, ob alles gesichert ist
bool comparing(LinkState link, DateTime now) => notCompared(link) || !link.checkDue.isAfter(now);

// die Zeile „Server“ in den Einstellungen
String serverLine(ServerStand stand, DateTime now) {
  final last = stand.link.lastOkAt;
  final open = stand.waiting + stand.stuck;
  return switch (stand.link.phase) {
    SyncPhase.none when stand.before => 'Abgleich ist aus',
    SyncPhase.none when stand.signedIn => 'Angemeldet',
    SyncPhase.none => stand.email == null ? 'Nicht angemeldet' : 'Nicht mehr angemeldet',
    final phase => [
      if (phase == SyncPhase.signedOut) 'Nicht mehr angemeldet',
      if (phase == SyncPhase.moved) 'Läuft auf einem anderen Handy',
      last == null || stand.link.clearing ? 'Noch nicht ganz gesichert' : 'Zuletzt gesichert: ${moment(last, now)}',
      if (open > 0) unsaved(open).replaceFirst(RegExp(r'\.$'), ''),
      if (phase == SyncPhase.active && comparing(stand.link, now)) 'Wird noch verglichen',
    ].join(' · '),
  };
}
