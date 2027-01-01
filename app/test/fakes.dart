import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, SocketException;
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Key, SizedBox, TextScaler, Widget;
import 'package:flutter_test/flutter_test.dart' show WidgetTester;

import 'package:device_calendar_plus/device_calendar_plus.dart'
    show Attendee, DeviceCalendarError, DeviceCalendarException, Event, EventAvailability, EventStatus;
import 'package:schritt/calendar/calendar.dart';
import 'package:schritt/data/db.dart';
import 'package:schritt/data/restore.dart' show BackupRefused;
import 'package:schritt/features/food/scanner.dart';
import 'package:schritt/features/restore/restorer.dart';
import 'package:schritt/features/therapy/dictation.dart';
import 'package:schritt/features/therapy/questionnaires.dart';
import 'package:schritt/food/open_food.dart';
import 'package:schritt/jam/jam.dart';
import 'package:schritt/lock/unlocker.dart';
import 'package:schritt/notify/notifier.dart';
import 'package:schritt/notify/texts.dart';
import 'package:schritt/recipe/recipe_site.dart';
import 'package:schritt/recipe/shared_text.dart';
import 'package:schritt/src/rust/api/food.dart' show RecipeDraft;
import 'package:schritt/src/rust/api/remind.dart';
import 'package:schritt/src/rust/api/shop.dart' show Aisle;
import 'package:schritt/sync/sealer.dart';
import 'package:schritt/update/release.dart';
import 'package:schritt/update/sha256.dart';
import 'package:schritt/update/updater.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:schritt/src/rust/api/wake.dart';
import 'package:schritt/features/wake/lens.dart';
import 'package:schritt/wake/wake.dart';
import 'package:schritt/src/rust/api/watch.dart';
import 'package:schritt/watch/watch.dart';
import 'package:schritt/weather/weather.dart';
import 'package:schritt/work/work.dart';

class FakeNotifier implements Notifier {
  final scheduled = <Ping>[];
  final notices = <Notice>[];
  final payloads = <int, String?>{};
  // sichtbare Benachrichtigungen in der Leiste
  final shown = <int>{};
  // die App-Tage, vor denen aufgeräumt wurde
  final cleared = <String>[];
  // was vom Vortag dabei stehen bleiben durfte
  var spared = (prep: false, leave: false);
  var failClear = false;
  final tapped = StreamController<String?>.broadcast();
  var runs = 0;
  var allowed = true;
  var battery = true;
  var asked = 0;
  var exact = true;
  var batteryAsked = 0;
  // hält cancelPending an, solange der Test es will
  Completer<void>? hold;
  var failCancel = false;
  bool Function(Ping ping)? failPing;
  bool Function(Notice notice)? failNotice;
  // alles in der Reihenfolge, in der es gestellt wurde
  final order = <int>[];

  @override
  Future<void> init() async {}

  @override
  Future<void> cancelPending() async {
    runs++;
    await hold?.future;
    if (failCancel) throw StateError('Plugin kaputt');
    scheduled.clear();
    notices.clear();
  }

  @override
  Future<void> schedule(Ping ping, PingText text, {required bool exact, String? payload}) async {
    if (failPing?.call(ping) ?? false) throw StateError('liegt in der Vergangenheit');
    payloads[ping.id] = payload;
    scheduled.add(ping);
    order.add(ping.id);
  }

  @override
  Future<void> scheduleNotice(Notice notice, {required bool exact}) async {
    if (failNotice?.call(notice) ?? false) throw StateError('liegt in der Vergangenheit');
    notices.add(notice);
    order.add(notice.id);
  }

  @override
  Future<void> clearIntakes(String day) async => shown.removeWhere((id) => intakeOn(id, day));

  @override
  Future<void> clearPast(String day, {required bool prep, required bool leave}) async {
    if (failClear) throw StateError('Leiste nicht lesbar');
    cleared.add(day);
    spared = (prep: prep, leave: leave);
  }

  // ist der Ping zum Timer in der Leiste zu sehen
  var focusShown = false;

  @override
  Future<void> clearFocus() async {
    if (failClear) throw StateError('Leiste nicht lesbar');
    focusShown = false;
  }

  @override
  Future<bool> canExact() async => exact;

  @override
  Future<bool> permitted() async => allowed;

  @override
  Future<bool> requestPermission() async {
    asked++;
    return allowed = true;
  }

  @override
  Future<String?> launchPayload() async => null;

  @override
  Stream<String?> get taps => tapped.stream;

  @override
  Future<bool> ignoresBattery() async => battery;

  @override
  Future<void> requestBattery() async => batteryAsked++;

  @override
  Future<void> openSettings() async {}
}

class FakeCalendars implements Calendars {
  var allowed = true;
  var asked = 0;
  final cals = <Cal>[];
  final stored = <CalEvent>[];
  // jedes Anlegen, Ändern und Löschen
  var writes = 0;
  var updates = 0;
  // Termine, an denen jeder Schreibzugriff scheitert
  final broken = <String>{};
  Future<void> Function()? onDelete;
  var _ids = 0;

  @override
  Future<bool> permitted() async => allowed;

  @override
  Future<bool> requestPermission() async {
    asked++;
    return allowed;
  }

  @override
  Future<void> openSettings() async {}

  @override
  Future<List<Cal>> list() async => [...cals];

  @override
  Future<List<CalEvent>> events(DateTime from, DateTime to, List<String> ids) async => [
    for (final e in stored)
      if (ids.contains(e.calendarId) && e.start.isBefore(to) && e.end.isAfter(from)) e,
  ];

  // eine Einladung, wie sie vom Gerät kommt; attendees null heißt ohne Teilnehmerliste
  void invite(String id, String title, DateTime start, DateTime end, List<Attendee>? attendees) => stored.add(
    calEvent(
      Event(
        eventId: id,
        instanceId: id,
        calendarId: 'g',
        title: title,
        startDate: start,
        endDate: end,
        isAllDay: false,
        availability: EventAvailability.busy,
        status: EventStatus.confirmed,
        isRecurring: false,
        attendees: attendees,
      ),
    ),
  );

  @override
  Future<CalEvent?> find(String eventId) async => stored.where((e) => e.id == eventId).firstOrNull;

  void _check(String eventId) {
    if (broken.contains(eventId)) {
      throw const DeviceCalendarException(errorCode: DeviceCalendarError.operationFailed, message: 'kaputt');
    }
  }

  @override
  Future<String> create(String calendarId, String title, DateTime start, DateTime end) async {
    writes++;
    final id = 'e${++_ids}';
    stored.add(CalEvent(id: id, calendarId: calendarId, title: title, start: start, end: end));
    return id;
  }

  @override
  Future<void> update(String eventId, String title, DateTime start, DateTime end) async {
    _check(eventId);
    writes++;
    updates++;
    final i = stored.indexWhere((e) => e.id == eventId);
    stored[i] = CalEvent(id: eventId, calendarId: stored[i].calendarId, title: title, start: start, end: end);
  }

  @override
  Future<void> delete(String eventId) async {
    await onDelete?.call();
    _check(eventId);
    writes++;
    stored.removeWhere((e) => e.id == eventId);
  }

  @override
  Future<String> createLocal() async {
    cals.add(const Cal(id: 'lokal-1', name: localName, account: 'local', writable: true, local: true));
    return 'lokal-1';
  }
}

class FakeUnlocker implements Unlocker {
  FakeUnlocker({this.on = false});

  @override
  bool on;
  // hat das Handy eine Displaysperre
  var device = true;
  var next = Unlock.done;
  var asked = 0;
  // Keystore kaputt: Speichern wirft
  var broken = false;

  @override
  Future<void> setOn(bool on) async {
    if (broken) throw PlatformException(code: 'keystore');
    this.on = on;
  }

  @override
  Future<bool> supported() async => device;

  @override
  Future<Unlock> unlock() async {
    asked++;
    return next;
  }
}

// ohne Angaben ein Einzelwecker, der noch nicht klingelt; over: die letzte Weckzeit läuft
Locked held(String alarmId, String targetId, int atMs, {int? nextMs, int? lastMs, bool over = false}) =>
    (alarmId: alarmId, targetId: targetId, atMs: atMs, nextMs: over ? null : nextMs ?? atMs, lastMs: lastMs ?? atMs);

class FakeWaker implements Waker {
  // jeder arm-Aufruf
  final armed = <List<WakeSlot>>[];
  // die Extra-Wecker beim letzten arm
  var extras = const <String>{};
  // Gegenstand je Termin beim letzten arm
  var names = <int, String?>{};
  // was in Kotlin noch unbestätigt liegt
  final log = <WakeLogCompanion>[];
  final acked = <String>[];
  // läuft vor dem Bestätigen, z. B. um nachzusehen, was schon in der DB steht
  Future<void> Function(List<String> ids)? onAck;
  // Bestätigung geht verloren, Kotlin liefert dieselben Einträge noch einmal
  var dropAcks = false;
  // Termine in der Sperrfrist, wie Kotlin sie meldet
  final frozen = <Locked>[];
  final gone = <Dropped>[];
  // was in den nächsten sechs Stunden klingelt
  final ahead = <Ahead>[];
  final released = <String?>[];
  // seine Uhrzeit ist schon da
  var late = false;
  var releaseFails = false;
  // Kotlins nächste Weckzeit; null: die erste aus Dart
  int? upcoming;
  final asked = <List<WakeSlot>>[];
  var emergencies = 2;
  // Kanal zu Kotlin klemmt beim Kontingent
  var quotaFails = false;
  var lockedFails = false;
  var armFails = false;
  var logFails = false;
  var month = 12;
  var camera = true;
  bool? dnd = true;
  var full = true;
  var overlay = true;
  var overlayAsked = 0;

  @override
  Future<void> arm(List<WakeSlot> slots, {String? Function(WakeSlot slot)? name, Set<String> extras = const {}}) async {
    if (armFails) throw PlatformException(code: 'weg');
    names = {for (final s in slots) s.atMs: name?.call(s)};
    armed.add(slots);
    this.extras = extras;
  }

  @override
  Future<List<WakeLogCompanion>> readLog() async {
    if (logFails) throw PlatformException(code: 'weg');
    return [...log];
  }

  @override
  Future<void> ackLog(List<String> ids) async {
    await onAck?.call(ids);
    acked.addAll(ids);
    if (!dropAcks) log.removeWhere((e) => ids.contains(e.id.value));
  }

  @override
  Future<({int left, int month})> emergencyLeft() async {
    if (quotaFails) throw PlatformException(code: 'weg');
    return (left: emergencies, month: month);
  }

  @override
  Future<List<Locked>> locked() async {
    if (lockedFails) throw MissingPluginException();
    return [...frozen];
  }

  @override
  Future<List<Dropped>> dropped() async => [...gone];

  @override
  Future<Near> near() async {
    if (lockedFails) throw MissingPluginException();
    return (rings: [...ahead], off: [...gone]);
  }

  final _off = <Dropped, Ahead>{};

  @override
  Future<bool> turnOff(Dropped slot) async {
    if (armFails) throw PlatformException(code: 'weg');
    final at = ahead.indexWhere((s) => s.alarmId == slot.alarmId && s.atMs == slot.atMs);
    if (late || at < 0) return false;
    _off[slot] = ahead.removeAt(at);
    gone.add(slot);
    return true;
  }

  @override
  Future<bool> turnOn(Dropped slot) async {
    if (late || !gone.remove(slot)) return false;
    ahead
      ..add(_off.remove(slot) ?? (alarmId: slot.alarmId, atMs: slot.atMs, lastMs: slot.atMs))
      ..sort((a, b) => a.atMs.compareTo(b.atMs));
    return true;
  }

  // ein laufender bleibt
  @override
  Future<void> release(String? alarmId) async {
    if (releaseFails) throw MissingPluginException();
    released.add(alarmId);
    // auch Ausgemachtes klingelt dann wieder, solange der Wecker selbst nicht gerade klingelt
    final back = gone.where(
      (d) => (alarmId == null || d.alarmId == alarmId) && !frozen.any((l) => l.alarmId == d.alarmId),
    );
    for (final d in back.toList()) {
      await turnOn(d);
    }
    frozen.removeWhere((l) => (alarmId == null || l.alarmId == alarmId) && l.nextMs == l.atMs);
  }

  @override
  Future<int?> nextRing(List<WakeSlot> slots, {Set<String> extras = const {}}) async {
    if (lockedFails) throw MissingPluginException();
    asked.add(slots);
    return upcoming ?? slots.where((s) => !gone.contains((alarmId: s.alarmId, atMs: s.atMs))).firstOrNull?.atMs;
  }

  final songs = <WakeTone>[];
  // was die nächste Auswahl liefert
  ({List<WakeTone> added, List<ToneMiss> failed}) picked = (added: const [], failed: const []);
  // das Kopieren dauert, bis der Test es beendet
  Completer<void>? copying;
  Completer<void>? removing;
  final _removed = <String, (int, WakeTone)>{};
  // aufgeräumt wird sonst erst nach zehn Minuten
  var tidied = false;
  var tonesFail = false;
  // nur die Liste klemmt, Hinzufügen geht
  var listFails = false;

  @override
  Future<List<WakeTone>> tones() async {
    if (tonesFail || listFails) throw PlatformException(code: 'failed');
    return [...songs];
  }

  // die Auswahl steht offen, bis der Test sie schließt
  Completer<void>? choosing;

  @override
  Future<int> pickTones() async {
    await choosing?.future;
    if (tonesFail) throw PlatformException(code: 'failed');
    return picked.added.length + picked.failed.length;
  }

  @override
  Future<({List<WakeTone> added, List<ToneMiss> failed})> addTones() async {
    await copying?.future;
    if (tonesFail) throw PlatformException(code: 'failed');
    songs.addAll(picked.added);
    return picked;
  }

  @override
  Future<void> removeTone(String id) async {
    await removing?.future;
    if (tonesFail) throw PlatformException(code: 'failed');
    final at = songs.indexWhere((t) => t.id == id);
    _removed[id] = (at, songs.removeAt(at));
  }

  @override
  Future<bool> restoreTone(String id) async {
    if (tidied) return false;
    final (at, tone) = _removed.remove(id)!;
    songs.insert(at, tone);
    return true;
  }

  // Wahl je Wecker, auch auf ein entferntes Lied wie in Kotlin
  final choices = <String, Set<String>>{};
  final _dropped = <String, Set<String>>{};
  var choicesFail = false;
  // das Schreiben hängt, bis der Test es beendet
  Completer<void>? stuck;
  // Reihenfolge der Schreibaufrufe, arm trägt der Test selbst ein
  final steps = <String>[];

  @override
  Future<Map<String, Set<String>>> toneChoices() async {
    if (choicesFail) throw PlatformException(code: 'failed');
    final known = {standardTone, for (final t in songs) t.id};
    return {
      for (final MapEntry(:key, :value) in choices.entries)
        if (value.any(known.contains)) key: value.intersection(known),
    };
  }

  @override
  Future<void> chooseTones(String alarmId, Set<String> tones) async {
    steps.add('choose ${tones.join(' ')}');
    await stuck?.future;
    if (choicesFail) throw PlatformException(code: 'failed');
    if (tones.isEmpty) {
      choices.remove(alarmId);
    } else {
      choices[alarmId] = tones;
    }
  }

  @override
  Future<void> dropChoice(String alarmId) async {
    if (choicesFail) throw PlatformException(code: 'failed');
    if (choices.remove(alarmId) case final tones?) _dropped[alarmId] = tones;
  }

  @override
  Future<void> restoreChoice(String alarmId) async {
    steps.add('restore');
    await stuck?.future;
    if (choicesFail) throw PlatformException(code: 'failed');
    if (_dropped.remove(alarmId) case final tones?) choices[alarmId] = tones;
  }

  // jedes angehörte Lied; wie in Kotlin läuft höchstens eins, das neue beendet das alte
  final heard = <String>[];
  Completer<Heard>? hearing;
  // antwortet sofort, etwa weil ein Wecker klingelt
  Heard? refuse;

  @override
  Future<Heard> hearTone(String id) async {
    heard.add(id);
    end();
    if (refuse case final heard?) return heard;
    return (hearing = Completer()).future;
  }

  void end([Heard how = Heard.over]) {
    hearing?.complete(how);
    hearing = null;
  }

  @override
  Future<void> hushTone() async => end();

  @override
  Future<bool> canFullScreen() async => full;

  @override
  Future<void> openFullScreenSettings() async {}

  @override
  Future<bool> canOverlay() async => overlay;

  @override
  Future<void> openOverlaySettings() async => overlayAsked++;

  @override
  Future<bool?> alarmsThroughDnd() async => dnd;

  @override
  Future<bool?> lockscreenNotifications() async => true;

  @override
  Future<bool> cameraAllowed() async => camera;

  @override
  Future<void> openAppSettings() async {}
}

// das Embedding ist das Vorschaubild selbst, Byte für Byte als Zahl
class FakeVision implements Vision {
  @override
  var model = 'mnv2-1';
  var threshold = 0.7;
  final embedded = <Uint8List>[];
  final likes = <Uint8List?>[];
  // Indizes, die calibrate als Ausreißer meldet
  var outliers = <int>[];
  // Antworten von check der Reihe nach, danach passt jedes Foto
  final checks = <WakeCheck>[];
  // die Prüfung dauert, bis der Test sie beendet
  Completer<WakeCheck>? pending;

  @override
  Future<void> load() async {}

  @override
  Future<Uint8List> thumb(Uint8List jpeg, {Uint8List? like}) async {
    likes.add(like);
    return jpeg;
  }

  @override
  Future<Float32List> embed(Uint8List thumb) async {
    embedded.add(thumb);
    return Float32List.fromList([for (final b in thumb) b.toDouble()]);
  }

  @override
  Future<WakeCalib> calibrate(List<Float32List> refs) async =>
      WakeCalib(threshold: threshold, outliers: Uint32List.fromList(outliers));

  @override
  Future<WakeCheck> check(Uint8List jpeg, List<Float32List> refs, double threshold) async => pending != null
      ? await pending!.future
      : checks.isEmpty
      ? const WakeCheck(pass: true, score: 0.9, dark: false)
      : checks.removeAt(0);
}

// Kamera ohne Gerät: jedes Foto sind ein paar fortlaufende Bytes
class FakeLens implements Lens {
  // false: keine Berechtigung
  var allowed = true;
  var broken = false;
  // Auslösen wirft, wie eine Kamera, die mittendrin hängt
  var jammed = false;
  var torchOn = false;
  var shots = 0;
  var closed = 0;
  void Function()? onOpen;
  // hält open fest, bis der Test es freigibt, und damit auch close
  Completer<void>? gate;
  // hält das Auslösen fest, bis der Test es freigibt oder jemand schließt
  Completer<void>? hold;
  Completer<Never>? _gone;
  // schwarzes Bild, ohne dass lost es meldet
  var blind = false;
  // geht diese endlich zu, nimmt sie der hier still das Bild, wie zwei Kameras in derselben Engine
  FakeLens? takes;
  // erst im Test angelegt, in setUp gehörte er zur falschen Zone und käme nie an
  late var _lost = Completer<void>();

  // als hätte eine andere Seite im selben Prozess alles freigegeben
  void lose() {
    _lost.complete();
    _lost = Completer();
  }

  @override
  Future<void> get lost => _lost.future;

  @override
  Future<bool> open() async {
    onOpen?.call();
    await gate?.future;
    if (broken) throw StateError('Kamera kaputt');
    blind = false;
    return allowed;
  }

  static const picture = Key('Kamerabild');

  @override
  Widget view() => const WholeFrame(
    ratio: 3 / 4,
    child: SizedBox.expand(key: picture),
  );

  @override
  Future<void> torch(bool on) async => torchOn = on;

  @override
  Future<Uint8List> shoot() async {
    if (hold case final hold?) await Future.any([hold.future, (_gone = Completer()).future]);
    if (jammed) throw StateError('Kamera hängt');
    shots++;
    return Uint8List.fromList([shots, shots + 1, shots + 2]);
  }

  @override
  Future<void> close() async {
    closed++;
    _gone?.completeError(StateError('Kamera zu'));
    _gone = null;
    await gate?.future;
    takes?.blind = true;
  }
}

// die Seite nimmt je Öffnen einen neuen Scanner, hier stehen alle
class FakeScanners {
  // false: keine Berechtigung
  var allowed = true;
  var broken = false;
  // hält open fest, bis der Test es freigibt
  Completer<void>? hold;
  Widget picture = const SizedBox.expand();
  final all = <FakeScanner>[];

  Scanner call() {
    final scanner = FakeScanner(this);
    all.add(scanner);
    return scanner;
  }

  Iterable<FakeScanner> get asked => all.where((s) => s.asked);
  Iterable<FakeScanner> get live => all.where((s) => s.live);

  void show(String digits) => all.last.seen.add(digits);
}

class FakeScanner implements Scanner {
  FakeScanner(this._all);

  final FakeScanners _all;
  final seen = StreamController<String>.broadcast(sync: true);
  var asked = false;
  var live = false;
  var closed = false;
  var torchOn = false;

  @override
  Future<bool> open() async {
    asked = true;
    await _all.hold?.future;
    if (_all.broken) throw StateError('Kamera kaputt');
    if (!_all.allowed) return false;
    live = !closed;
    return true;
  }

  @override
  Widget view() => _all.picture;

  @override
  Stream<String> get codes => seen.stream;

  @override
  Future<void> torch(bool on) async => torchOn = on;

  @override
  Future<void> close() async {
    closed = true;
    live = false;
  }
}

// ohne Netz und ohne Kanal, jeder Schritt gelingt, bis der Test etwas anderes sagt
class FakeUpdater implements Updater {
  Phone state = (code: 12, mayInstall: true, metered: false, wakeSoon: false);
  var release = const Release(code: 13, name: '1.0.13', file: 'schritt-13.apk', size: 48211002, sha256: 'ab');
  UpdateError? checkFails;
  Completer<void>? holdCheck;
  UpdateError? downloadFails;
  UpdateError? installFails;
  // hält Laden bzw. Installieren an, solange der Test es will
  Completer<void>? holdDownload;
  Completer<void>? holdInstall;
  void Function(int bytes)? progress;
  var onPhone = false;
  final calls = <String>[];
  final told = StreamController<UpdateError?>.broadcast();

  @override
  Stream<UpdateError?> get outcomes => told.stream;

  @override
  Future<Phone> phone() async => state;

  @override
  Future<Release> check() async {
    calls.add('check');
    await holdCheck?.future;
    if (checkFails != null) throw checkFails!;
    return release;
  }

  @override
  Future<bool> loaded(Release release) async => onPhone;

  @override
  Future<void> download(Release release, void Function(int bytes) onProgress) async {
    calls.add('download');
    progress = onProgress;
    await holdDownload?.future;
    if (downloadFails != null) throw downloadFails!;
    onPhone = true;
  }

  @override
  Future<void> install(Release release) async {
    calls.add('install');
    await holdInstall?.future;
    if (installFails != null) throw installFails!;
  }

  @override
  Future<void> openInstallSetting() async => calls.add('setting');
}

// ohne Netz; überall Nebel, bis der Test etwas anderes sagt
class FakeWeather implements WeatherService {
  Sky next = (code: 45, sun: const [], forecast: null, clouds: const []);
  var places = const <Place>[];
  // kein Netz, für Wetter und Suche
  var broken = false;
  // hält die Antwort an, solange der Test es will
  Completer<void>? hold;
  final asked = <Place>[];
  final searched = <String>[];

  @override
  Future<Sky> sky(Place place) async {
    asked.add(place);
    final reply = next;
    await hold?.future;
    if (broken) throw const SocketException('weg');
    return reply;
  }

  @override
  Future<List<Place>> find(String name) async {
    searched.add(name);
    final hits = places;
    await hold?.future;
    if (broken) throw const SocketException('weg');
    return hits;
  }
}

// ein fester Ort ohne Keystore
class PlacedWeather extends Weather {
  PlacedWeather([this._at]) : super(FakeWeather());

  Place? _at;

  @override
  Place? get place => _at;

  @override
  Future<void> get ready => Future.value();

  @override
  Future<void> setPlace(Place? place) async {
    _at = place;
    notifyListeners();
  }
}

class FakeJams implements JamService {
  var given = const <JamWay>[];
  var gives = 0;
  var stands = <String, JamStand>{};
  final looked = <List<String>>[];
  // was nach dem Nachsehen gilt
  void Function()? found;
  Completer<void>? hold;
  // der Kanal antwortet nicht
  var broken = false;
  // nur diese Übergabe scheitert
  bool Function()? failGive;
  final changed = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => changed.stream;

  @override
  Future<void> give(List<JamWay> ways) async {
    if (broken || (failGive?.call() ?? false)) throw PlatformException(code: 'weg');
    gives++;
    given = ways;
  }

  @override
  Future<Map<String, JamStand>> state() async {
    if (broken) throw PlatformException(code: 'weg');
    return {...stands};
  }

  @override
  Future<void> look(List<String> ids) async {
    looked.add(ids);
    await hold?.future;
    if (broken) throw PlatformException(code: 'weg');
    found?.call();
  }
}

// Health Connect mit Recht und ohne Schlaf, bis der Test etwas anderes sagt
class FakeHealth implements HealthSource {
  var now = HealthState.ready;
  // was Mika auf die Frage von Android antwortet
  var grants = false;
  var broken = false;
  var sleeps = <WatchSession>[];
  // halten die Antwort an, solange der Test es will
  Completer<void>? hold;
  Completer<void>? holdState;
  Completer<void>? holdAsk;
  final calls = <String>[];
  final asked = <(DateTime, DateTime)>[];

  @override
  Future<HealthState> state() async {
    await holdState?.future;
    return now;
  }

  @override
  Future<bool> ask() async {
    calls.add('ask');
    await holdAsk?.future;
    if (grants) now = HealthState.ready;
    return grants;
  }

  @override
  Future<List<WatchSession>> sessions(DateTime from, DateTime to) async {
    asked.add((from, to));
    await hold?.future;
    if (broken) throw PlatformException(code: 'unreadable');
    return sleeps;
  }

  @override
  Future<void> openSettings() async => calls.add('settings');

  @override
  Future<void> openStore() async => calls.add('store');
}

// von 23:20 bis 06:50 mit 17 Minuten wach, also 433 Minuten Schlaf
WatchSession watchNight(String day) {
  final up = berlin(day, 6, 50).millisecondsSinceEpoch;
  int before(int min) => up - min * 60000;
  return WatchSession(
    startMs: before(450),
    endMs: up,
    staged: true,
    awake: [WatchSpan(fromMs: before(300), toMs: before(283))],
  );
}

// 23:20 und 06:50 in Berlin, angezeigt wird die Zone des Geräts
(String, String) watchClock(String day) {
  final WatchSession(:startMs, :endMs) = watchNight(day);
  String clock(int ms) => DateTime.fromMillisecondsSinceEpoch(ms).toIso8601String().substring(11, 16);
  return (clock(startMs), clock(endMs));
}

// Uhrzeit in Berlin, sonst hinge der Test an der Zeitzone des Rechners
DateTime berlin(String day, int hour, [int min = 0]) {
  final d = DateTime.parse(day);
  final at = tz.TZDateTime(tz.getLocation('Europe/Berlin'), d.year, d.month, d.day, hour, min);
  return DateTime.fromMillisecondsSinceEpoch(at.millisecondsSinceEpoch);
}

class FakeRestoreHost implements RestoreHost {
  final calls = <String>[];
  // was „Datei wählen“ holt; null: nichts gewählt
  File? source;
  BackupRefused? refuses;
  // Antworten der Reihe nach, danach klingelt nichts
  final soon = <bool>[];
  var planned = false;
  var keeps = true;
  // Antworten der Reihe nach, danach keeps
  final kept = <bool>[];
  var leaves = true;

  @override
  Future<String?> pick(File to) async {
    calls.add('pick');
    if (refuses case final refuses?) throw refuses;
    source?.copySync(to.path);
    return source?.uri.pathSegments.last;
  }

  @override
  Future<WakeNear> wakes() async {
    calls.add('wakes');
    return (soon: soon.isNotEmpty && soon.removeAt(0), planned: planned);
  }

  @override
  Future<bool> keepKeys() async {
    calls.add('keepKeys');
    return kept.isEmpty ? keeps : kept.removeAt(0);
  }

  @override
  Future<bool> relaunch() async {
    calls.add('relaunch');
    return leaves;
  }
}

class FakeRecipes implements RecipeSite {
  FakeRecipes([this.draft]);

  RecipeDraft? draft;
  // ohne Entwurf scheitert der Abruf damit
  var hitch = RecipeHitch.noRecipe;
  Completer<void>? hold;
  final asked = <Uri>[];

  @override
  Future<RecipeDraft> fetch(Uri page) async {
    asked.add(page);
    await hold?.future;
    return draft ?? (throw RecipeError(hitch));
  }
}

class FakeOpenFood implements OpenFood {
  final known = <String, Packed>{};
  OffHitch? hitch;
  Completer<void>? hold;
  final asked = <String>[];

  @override
  Future<Packed?> look(String ean) async {
    asked.add(ean);
    await hold?.future;
    if (hitch case final hitch?) throw OffError(hitch);
    return known[ean];
  }
}

class FakeShare implements SharedText {
  String? waiting;

  @override
  Future<String?> take() async {
    final text = waiting;
    waiting = null;
    return text;
  }
}

class FakeDictation implements Dictation {
  var now = SpeechState.ready;
  var grants = true;
  var broken = false;
  // Antwort auf „Deutsch laden“, solange offen lädt es noch
  Completer<SpeechLoad>? loading;
  // hält die Frage nach dem Recht an, solange der Test es will
  Completer<void>? holdAsk;
  late StreamController<String> mic;
  final calls = <String>[];

  @override
  Future<SpeechState> state() async {
    if (broken) throw MissingPluginException();
    return now;
  }

  @override
  Future<bool> ask() async {
    calls.add('ask');
    await holdAsk?.future;
    return grants;
  }

  @override
  Future<SpeechLoad> load() {
    calls.add('load');
    return (loading = Completer()).future;
  }

  @override
  Stream<String> listen() {
    calls.add('listen');
    mic = StreamController(sync: true, onCancel: () => calls.add('off'));
    return mic.stream;
  }

  @override
  Future<void> finish() async => calls.add('finish');

  @override
  Future<void> openAppSettings() async => calls.add('settings');
}

class FakeRounds implements Rounds {
  var answer = RoundStart.ok;
  // der Kanal zu Kotlin klemmt
  var stateFails = false;
  var startFails = false;
  // die Runde ist schon gespeichert, erst danach scheitert der Start
  var startBreaks = false;
  LiveRound? live;
  DoneRound? done;
  RoundChoice? chosen;
  final started = <String>[];
  final opened = <String>[];
  final stopped = <String>[];
  final acked = <String>[];
  // läuft vor der Antwort, z. B. um nachzusehen, was schon in der DB steht
  Future<void> Function(String id)? onStart;
  final told = StreamController<void>.broadcast();

  @override
  Stream<void> get changes => told.stream;

  @override
  Future<RoundStart> start(String id, RoundChoice chosen) async {
    started.add(id);
    await onStart?.call(id);
    if (startFails) throw PlatformException(code: 'weg');
    if (answer != RoundStart.ok) return answer;
    // wie der echte Kanal in der Zone des Geräts
    final startAt = DateTime(2026, 12, 23, 14).add(Duration(minutes: chosen.leadMin));
    live = (
      id: id,
      startAt: startAt,
      minutes: chosen.minutes,
      gapMin: chosen.gapMin,
      dueAt: startAt,
      endAt: null,
      ringing: false,
      shots: 0,
    );
    done = null;
    this.chosen = chosen;
    if (startBreaks) throw PlatformException(code: 'weg');
    return answer;
  }

  @override
  Future<RoundState> state() async {
    if (stateFails) throw PlatformException(code: 'weg');
    return (live: live, done: done, chosen: chosen);
  }

  @override
  Future<bool> open(String id) async {
    opened.add(id);
    return live?.id == id;
  }

  @override
  Future<bool> stop(String id) async {
    stopped.add(id);
    if (live?.id != id) return false;
    live = null;
    return true;
  }

  @override
  Future<void> ack(String id) async {
    acked.add(id);
    if (done?.id == id) done = null;
  }
}

// ohne Rust, lesbar und je Schlüssel, Tabelle, ID und Löschmarke verschieden wie das Original
class FakeSealer implements Sealer {
  var _made = 0;

  static String _hash(String text) => (Sha256()..add(utf8.encode(text))).close();

  static Uint8List _bytes(String hex) =>
      Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

  static String _hex(Uint8List master) => [for (final b in master) b.toRadixString(16).padLeft(2, '0')].join();

  @override
  Uint8List newMaster() => _bytes(_hash('Schlüssel ${++_made}'));

  @override
  String recoveryText(Uint8List master) {
    final text = (_hex(master) + _hash(_hex(master)).substring(0, 4)).toUpperCase();
    return [for (var i = 0; i < text.length; i += 4) text.substring(i, i + 4)].join('-');
  }

  @override
  Uint8List parseRecovery(String text) {
    final typed = text.replaceAll(RegExp(r'[\s-]'), '').toLowerCase();
    if (!RegExp(r'^[0-9a-f]{68}$').hasMatch(typed)) throw const RecoveryError('format');
    final hex = typed.substring(0, 64);
    if (_hash(hex).substring(0, 4) != typed.substring(64)) throw const RecoveryError('typo');
    return _bytes(hex);
  }

  @override
  String keyCheck(Uint8List master) => base64Encode(_bytes(_hash('check|${_hex(master)}')));

  @override
  String tableTag(Uint8List master, String table) =>
      '~${base64UrlEncode(_bytes(_hash('tbl|${_hex(master)}|$table').substring(0, 24)))}';

  @override
  String keyId(Uint8List master, String table, List<Object> parts) {
    final h = _hash('id|${_hex(master)}|$table|${keyParts(parts).join('\u001f')}');
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-8${h.substring(13, 16)}-8${h.substring(17, 20)}-${h.substring(20, 32)}';
  }

  String _head(Uint8List master, SealItem row) =>
      'fake|${keyCheck(master)}|${row.table}|${row.id}|d${row.deleted ? 1 : 0}|';

  @override
  Future<List<String>> sealMany(Uint8List master, List<SealItem> items) async => [
    for (final row in items) base64Encode(utf8.encode(_head(master, row) + row.body)),
  ];

  @override
  Future<List<Opened>> openMany(Uint8List master, List<SealItem> items) async => [
    for (final row in items) _open(master, row),
  ];

  Opened _open(Uint8List master, SealItem row) {
    final head = _head(master, row);
    try {
      final text = utf8.decode(base64Decode(row.body));
      if (text.startsWith(head)) return Opened(ok: true, body: text.substring(head.length));
    } on FormatException {
      // kein Umschlag von hier
    }
    return const Opened(ok: false, body: '');
  }
}

// ab Android 14 wächst kleine Schrift voll und große kaum, die Testumgebung rechnet sonst überall gleich
class AndroidScaler extends TextScaler {
  const AndroidScaler(this.textScaleFactor);

  @override
  final double textScaleFactor;

  @override
  double scale(double size) {
    if (size <= 12) return size * textScaleFactor;
    if (size >= 100) return size;
    return 12 * textScaleFactor + (size - 12) / 88 * (100 - 12 * textScaleFactor);
  }
}

// mit festem App-Tag, solange `day` gesetzt ist
class DatedDb extends AppDb {
  DatedDb(super.e, {super.dir});

  String? day;

  @override
  Future<String> today() async => day ?? await super.today();
}

// ab Werk sind viele Bereiche an; hier alle aus, damit ein Test nur einschaltet, was er prüft
Future<DatedDb> bareDb({Directory? dir}) async {
  final db = DatedDb(NativeDatabase.memory(), dir: dir);
  await db.customStatement(
    'UPDATE settings SET sleep_diary_on = 0, consumption_on = 0, symptoms_on = 0, body_on = 0, appts_on = 0, '
    'anxiety_on = 0, activities_on = 0, session_on = 0, homework_on = 0, situations_on = 0, ratings_on = 0, '
    "dbt_on = 0, wake_on = 0, questionnaires_on = 0, household_on = 0, food_on = 0, "
    "trips_on = 0, sleep_plan_on = 0, money_on = 0, gifts_on = 0, ideas_on = 0, "
    "wardrobe_on = 0, plants_on = 0, health_on = 0, low_on = 0, stash_on = 0, shop_on = 0, receipts_on = 0, "
    "week_plan_on = 0, visit_on = 0, signs_on = 0, journey_on = 0, bath_on = 0, learn_on = 0, month_on = 0, "
    "map_on = 0, tv_on = 0, savings_on = 0, car_on = 0, climb_on = 0, hut_on = 0, batch_on = 0, outings_on = 0, "
    "makeover_on = 0, pulse_on = 0, ask_on = 0, fridge_on = 0, prices_on = 0, together_on = 0, "
    "cabinet_on = 0, sky_on = 0, energy_on = 0, "
    "questionnaires = '[]'",
  );
  await db.customStatement('DELETE FROM area_switches');
  await db.customStatement('DELETE FROM diary_fields');
  return db;
}

// die App bringt keine Bögen mit, diese hier haben nur Platzhalter als Text
Future<List<Bogen>> testBoegen() => loadQuestionnaires(dir: Directory('test/assets/questionnaires'));

Future<DatedDb> dbOn(String day) async => (await bareDb())..day = day;

// Montag bis Sonntag, der 12. ist ein Dienstag
const sevenDays = ['2027-01-11', '2027-01-12', '2027-01-13', '2027-01-14', '2027-01-15', '2027-01-16', '2027-01-17'];

// Zone, in der es gerade zwischen zwölf und eins ist, sonst kippen Tests zur Tagesgrenze kurz vor Mitternacht
String noonZone() {
  final ahead = 12 - DateTime.now().toUtc().hour;
  // Etc/GMT zählt andersherum
  return ahead == 0 ? 'Etc/GMT' : 'Etc/GMT${ahead > 0 ? '-' : '+'}${ahead.abs()}';
}

// ein Einkauf von damals mit seinen Haken, der Laden selbst bleibt, wie er ist
Future<void> walkedBefore(AppDb db, Shop shop, DateTime at, List<Aisle> aisles) => db.batch(
  (b) => b.insertAll(db.shopTicks, [
    for (final (i, aisle) in aisles.indexed)
      ShopTicksCompanion.insert(
        id: newId(),
        shopId: shop.id,
        visit: at.toUtc().toIso8601String(),
        aisle: aisle,
        at: at.add(Duration(minutes: i)),
        updatedAt: at,
      ),
  ]),
);

// jede Abfrage stellt sich hinten an, eine feste Wartezeit reicht unter Last nicht
Future<void> settled(WidgetTester tester, AppDb db) async {
  for (var i = 0; i < 5; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await db.customSelect('SELECT 1').get();
    });
    await tester.pump();
  }
  await tester.pumpAndSettle();
}
