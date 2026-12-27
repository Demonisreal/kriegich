import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/cause.dart';
import '../data/db.dart';
import '../src/rust/api/wake.dart';

typedef WakeTone = ({String id, String name, int bytes});

enum ToneFault { unplayable, tooShort, noSpace, unreadable }

typedef ToneMiss = ({String name, ToneFault why});

// wie Tones.STANDARD, steht immer allein; sonst stehen bei einem Wecker die ids seiner Lieder
const standardTone = 'standard';

// wie das Vorhören zu Ende ging; busy: Android gibt den Ton gerade nicht her, etwa im Anruf
enum Heard { over, alarm, busy, failed }

abstract class Waker {
  // name steht erst beim Klingeln in der Benachrichtigung; null: unbekannt
  Future<void> arm(List<WakeSlot> slots, {String? Function(WakeSlot slot)? name, Set<String> extras = const {}});

  // räumt in Kotlin zuerst ein abgebrochenes Klingeln auf
  Future<List<WakeLogCompanion>> readLog();

  Future<void> ackLog(List<String> ids);

  // month aus Kotlin, damit der Monatswechsel dieselbe Zeitzone nimmt wie das Kontingent
  Future<({int left, int month})> emergencyLeft();

  // Termine in der Sperrfrist, an denen keine Änderung mehr etwas ändert
  Future<List<Locked>> locked();

  // Termine, die trotz Datenbank nicht klingeln, etwa vorher ausgemachte
  Future<List<Dropped>> dropped();

  // was in den nächsten sechs Stunden klingelt und was davon schon ausgemacht ist
  Future<Near> near();

  // false: klingelt schon oder ist vorbei
  Future<bool> turnOff(Dropped slot);

  Future<bool> turnOn(Dropped slot);

  // vor einer geänderten Zeit: beim nächsten arm gilt sie auch in der Sperrfrist; null gibt alle frei
  Future<void> release(String? alarmId);

  // nächste Weckzeit, falls niemand etwas beendet; slots sind vielleicht noch nicht gestellt
  Future<int?> nextRing(List<WakeSlot> slots, {Set<String> extras = const {}});

  // Weckmusik in der Reihenfolge, in der sie klingelt
  Future<List<WakeTone>> tones();

  // öffnet Androids Auswahl; so viele sind gewählt, abgebrochen 0
  Future<int> pickTones();

  // kopiert das Gewählte und kommt zurück, wenn alles fertig ist
  Future<({List<WakeTone> added, List<ToneMiss> failed})> addTones();

  Future<void> removeTone(String id);

  // false: die Datei ist schon weggeräumt
  Future<bool> restoreTone(String id);

  // welche Lieder ein Wecker spielt, nach alarmId; fehlt er, spielt er alle im Wechsel
  Future<Map<String, Set<String>>> toneChoices();

  // leer: alle im Wechsel; ein gesperrter Termin klingelt noch mit der alten Wahl
  Future<void> chooseTones(String alarmId, Set<String> tones);

  // für gelöschte Wecker, restoreChoice nimmt es zurück
  Future<void> dropChoice(String alarmId);

  Future<void> restoreChoice(String alarmId);

  // kommt erst zurück, wenn nichts mehr zu hören ist
  Future<Heard> hearTone(String id);

  Future<void> hushTone();

  Future<bool> canFullScreen();

  Future<void> openFullScreenSettings();

  Future<bool> canOverlay();

  Future<void> openOverlaySettings();

  // null: ließ sich nicht lesen
  Future<bool?> alarmsThroughDnd();

  Future<bool?> lockscreenNotifications();

  Future<bool> cameraAllowed();

  Future<void> openAppSettings();
}

class PluginWaker implements Waker {
  static const _wake = MethodChannel('schritt/wake');
  static const _system = MethodChannel('schritt/system');

  @override
  Future<void> arm(List<WakeSlot> slots, {String? Function(WakeSlot slot)? name, Set<String> extras = const {}}) =>
      _wake.invokeMethod('arm', _plan(slots, extras, name));

  static List<Map<String, Object>> _plan(
    List<WakeSlot> slots,
    Set<String> extras, [
    String? Function(WakeSlot slot)? name,
  ]) => [
    for (final s in slots)
      {
        'alarmId': s.alarmId,
        'targetId': s.targetId,
        'atMs': s.atMs,
        'escapeMin': s.escapeMin,
        'count': s.count,
        'gapMin': s.gapMin,
        'name': ?name?.call(s),
        if (extras.contains(s.alarmId)) 'extra': true,
      },
  ];

  @override
  Future<List<WakeLogCompanion>> readLog() async => [
    for (final e in await _wake.invokeListMethod<Map<Object?, Object?>>('readLog') ?? const <Map<Object?, Object?>>[])
      WakeLogCompanion.insert(
        id: e['id'] as String,
        alarmId: e['alarmId'] as String,
        startedAt: DateTime.fromMillisecondsSinceEpoch(e['startedAt'] as int),
        endedAt: DateTime.fromMillisecondsSinceEpoch(e['endedAt'] as int),
        how: RingEnd.values.byName(e['how'] as String),
      ),
  ];

  @override
  Future<void> ackLog(List<String> ids) => _wake.invokeMethod('ackLog', ids);

  @override
  Future<({int left, int month})> emergencyLeft() async {
    final quota = (await _wake.invokeMapMethod<String, Object?>('emergencyLeft'))!;
    return (left: quota['left'] as int, month: quota['month'] as int);
  }

  @override
  Future<List<Locked>> locked() async => [
    for (final e in await _wake.invokeListMethod<Map<Object?, Object?>>('locked') ?? const <Map<Object?, Object?>>[])
      (
        alarmId: e['alarmId'] as String,
        targetId: e['targetId'] as String,
        atMs: e['atMs'] as int,
        nextMs: (e.containsKey('nextMs') ? e['nextMs'] : e['atMs']) as int?,
        lastMs: (e['lastMs'] ?? e['atMs']) as int,
      ),
  ];

  @override
  Future<List<Dropped>> dropped() async => [
    for (final e in await _wake.invokeListMethod<Map<Object?, Object?>>('dropped') ?? const <Map<Object?, Object?>>[])
      (alarmId: e['alarmId'] as String, atMs: e['atMs'] as int),
  ];

  @override
  Future<Near> near() async {
    final near = (await _wake.invokeMapMethod<String, List<Object?>>('near'))!;
    return (
      rings: [
        for (final e in near['rings']!.cast<Map<Object?, Object?>>())
          (alarmId: e['alarmId'] as String, atMs: e['atMs'] as int, lastMs: e['lastMs'] as int),
      ],
      off: [
        for (final e in near['off']!.cast<Map<Object?, Object?>>())
          (alarmId: e['alarmId'] as String, atMs: e['atMs'] as int),
      ],
    );
  }

  @override
  Future<bool> turnOff(Dropped slot) async =>
      await _wake.invokeMethod<bool>('turnOff', {'alarmId': slot.alarmId, 'atMs': slot.atMs}) ?? false;

  @override
  Future<bool> turnOn(Dropped slot) async =>
      await _wake.invokeMethod<bool>('turnOn', {'alarmId': slot.alarmId, 'atMs': slot.atMs}) ?? false;

  @override
  Future<void> release(String? alarmId) => _wake.invokeMethod('release', alarmId);

  @override
  Future<int?> nextRing(List<WakeSlot> slots, {Set<String> extras = const {}}) =>
      _wake.invokeMethod<int>('nextRing', _plan(slots, extras));

  @override
  Future<List<WakeTone>> tones() async =>
      _tones(await _wake.invokeListMethod<Map<Object?, Object?>>('tones') ?? const <Map<Object?, Object?>>[]);

  static List<WakeTone> _tones(List<Object?> rows) => [
    for (final t in rows.cast<Map<Object?, Object?>>())
      (id: t['id'] as String, name: t['name'] as String, bytes: t['bytes'] as int),
  ];

  @override
  Future<int> pickTones() async => await _wake.invokeMethod<int>('pickTones') ?? 0;

  @override
  Future<({List<WakeTone> added, List<ToneMiss> failed})> addTones() async {
    final picked = (await _wake.invokeMapMethod<String, Object?>('addTones'))!;
    return (
      added: _tones(picked['added'] as List<Object?>),
      failed: [
        for (final f in (picked['failed'] as List<Object?>).cast<Map<Object?, Object?>>())
          (name: f['name'] as String, why: ToneFault.values.byName(f['why'] as String)),
      ],
    );
  }

  @override
  Future<void> removeTone(String id) => _wake.invokeMethod('removeTone', id);

  @override
  Future<bool> restoreTone(String id) async => await _wake.invokeMethod<bool>('restoreTone', id) ?? false;

  @override
  Future<Map<String, Set<String>>> toneChoices() async => {
    for (final MapEntry(:key, :value)
        in (await _wake.invokeMapMethod<String, List<Object?>>('toneChoices') ?? const {}).entries)
      key: {...value.cast<String>()},
  };

  @override
  Future<void> chooseTones(String alarmId, Set<String> tones) =>
      _wake.invokeMethod('chooseTones', {'alarmId': alarmId, 'tones': tones.toList()});

  @override
  Future<void> dropChoice(String alarmId) => _wake.invokeMethod('dropChoice', alarmId);

  @override
  Future<void> restoreChoice(String alarmId) => _wake.invokeMethod('restoreChoice', alarmId);

  @override
  Future<Heard> hearTone(String id) async => Heard.values.byName((await _wake.invokeMethod<String>('hearTone', id))!);

  @override
  Future<void> hushTone() => _wake.invokeMethod('hushTone');

  @override
  Future<bool> canFullScreen() async => await _system.invokeMethod<bool>('canFullScreen') ?? false;

  @override
  Future<void> openFullScreenSettings() => _system.invokeMethod('openFullScreenSettings');

  @override
  Future<bool> canOverlay() async => await _system.invokeMethod<bool>('canOverlay') ?? false;

  @override
  Future<void> openOverlaySettings() => _system.invokeMethod('openOverlaySettings');

  @override
  Future<bool?> alarmsThroughDnd() => _system.invokeMethod<bool>('alarmsThroughDnd');

  @override
  Future<bool?> lockscreenNotifications() => _system.invokeMethod<bool>('lockscreenNotifications');

  @override
  Future<bool> cameraAllowed() async => await _system.invokeMethod<bool>('cameraAllowed') ?? false;

  @override
  Future<void> openAppSettings() => _system.invokeMethod('openAppSettings');
}

abstract class Vision {
  String get model;

  Future<void> load();

  Future<Uint8List> thumb(Uint8List jpeg, {Uint8List? like});

  Future<Float32List> embed(Uint8List thumb);

  Future<WakeCalib> calibrate(List<Float32List> refs);

  Future<WakeCheck> check(Uint8List jpeg, List<Float32List> refs, double threshold);
}

class RustVision implements Vision {
  Future<void>? _loaded;

  @override
  String get model => wakeModel();

  // fast 14 MB, darum erst, wenn wirklich gerechnet wird
  @override
  Future<void> load() => _loaded ??= rootBundle
      .load('assets/models/$model.onnx')
      .then((onnx) => wakeLoad(model: onnx.buffer.asUint8List(onnx.offsetInBytes, onnx.lengthInBytes)));

  @override
  Future<Uint8List> thumb(Uint8List jpeg, {Uint8List? like}) => wakeThumb(jpeg: jpeg, like: like);

  @override
  Future<Float32List> embed(Uint8List thumb) async {
    await load();
    return wakeEmbed(thumb: thumb);
  }

  @override
  Future<WakeCalib> calibrate(List<Float32List> refs) => wakeCalibrate(refs: refs);

  @override
  Future<WakeCheck> check(Uint8List jpeg, List<Float32List> refs, double threshold) async {
    await load();
    return wakeCheck(jpeg: jpeg, refs: refs, threshold: threshold);
  }
}

// atMs ist die erste Weckzeit und kann vorbei sein; nextMs null: die letzte klingelt schon
typedef Locked = ({String alarmId, String targetId, int atMs, int? nextMs, int lastMs});

typedef Dropped = ({String alarmId, int atMs});

typedef Ahead = ({String alarmId, int atMs, int lastMs});

typedef Near = ({List<Ahead> rings, List<Dropped> off});

WakeAlarm wakeAlarm(AlarmRow a) => WakeAlarm(
  id: a.id,
  targetId: a.targetId,
  timeMin: a.timeMin,
  weekdays: a.weekdays,
  escapeMin: a.escapeMin,
  count: a.count,
  gapMin: a.gapMin,
  on_: a.on,
  only: a.onlyDay,
);

// Kalendertag eines Extra-Weckers; mit unlesbarem Datum klingelt er wie in Rust am Wochentag
DateTime? extraDay(AlarmRow a) => dayOnly(a.onlyDay);

DateTime? dayOnly(String? only) {
  final day = DateTime.tryParse(only ?? '');
  return day != null && day.toIso8601String().startsWith('${only}T') ? day : null;
}

Set<String> extraIds(Iterable<AlarmRow> alarms) => {
  for (final a in alarms)
    if (extraDay(a) != null) a.id,
};

// Sperrfrist: ein gesperrter Gegenstand kann mehrfach in targets.json stehen, alte Fassungen mit until
Map<String, Object?>? pickTarget(List<Map<String, Object?>> targets, String id, int atMs) {
  final mine = targets.where((t) => t['id'] == id);
  // until ist die Minute des gesperrten Termins; der Wecker feuert ein paar Sekunden danach
  final minute = atMs - atMs % 60000;
  return mine.where((t) => t['until'] == minute).firstOrNull ?? mine.where((t) => t['until'] == null).firstOrNull;
}

// was der Klingel-Bildschirm zeigt; fehlt der Gegenstand, etwa weil beim Planen der Speicher voll war, tut es ein anderer
Map<String, Object?>? ringTarget(List<Map<String, Object?>> targets, String id, int atMs) =>
    pickTarget(targets, id, atMs) ?? targets.where((t) => t['until'] == null).firstOrNull;

// steht auf dem Wecker-Bildschirm, sonst zeigt der einen Wecker, der nicht gestellt ist
final wakeFailed = ValueNotifier(false);

// so lange vorher stehen Gegenstand und Fotos fest, und ohne release auch die Zeit, wie Guard.LOCK_MS
const lockTime = Duration(hours: 1);

// so lange vorher lässt sich ein Termin für heute ausmachen, wie Guard.OFF_MS
const offTime = Duration(hours: 6);

// diese Termine nimmt Guard.freeze nicht an: ihr Wecker hat in der Stunde schon einen gesperrten
bool isSilent(WakeSlot s, List<Locked> frozen, List<Dropped> dropped, DateTime now) {
  if (dropped.any((d) => d.alarmId == s.alarmId && d.atMs == s.atMs)) return true;
  final own = frozen.where((l) => l.alarmId == s.alarmId);
  return own.isNotEmpty && s.atMs <= now.add(lockTime).millisecondsSinceEpoch && !own.any((l) => l.atMs == s.atMs);
}

// was zuletzt an Kotlin und in targets.json ging
typedef Armed = ({List<WakeSlot> slots, String targets, List<WakePick> plan});

List<WakePick> _readPlan(Object? plan) => [
  for (final p in (plan as List? ?? const []).cast<Map<String, Object?>>())
    WakePick(atMs: p['atMs'] as int, targetId: p['targetId'] as String),
];

// nur ausgeblendet hielte er seinen Gegenstand für immer fest
Future<void> _dropSpent(AppDb db, Waker waker, String timeZone, DateTime now) async {
  try {
    final before = now.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    Future<List<String>> spent() async =>
        wakeSpent(alarms: [for (final a in await db.liveAlarms()) wakeAlarm(a)], nowMs: before, timeZone: timeZone);
    if ((await spent()).isEmpty) return;
    final held = {for (final l in await waker.locked()) l.alarmId};
    final gone = await db.transaction(() async {
      final ids = (await spent()).where((id) => !held.contains(id)).toList();
      for (final id in ids) {
        await db.deleteAlarm(id);
      }
      return ids;
    });
    for (final id in gone) {
      await waker.dropChoice(id);
    }
  } catch (e) {
    logCause('Abgelaufener Extra-Wecker nicht gelöscht', e);
  }
}

Future<Armed?> armWake(
  AppDb db,
  Waker waker,
  Vision vision,
  Directory dir,
  Setting prefs,
  DateTime now, {
  // Zeitpunkt der Änderung; Kotlin nimmt einen gerade fälligen Termin noch an
  DateTime? since,
  Armed? last,
}) async {
  final model = vision.model;
  for (final (target, refs) in await db.liveTargets()) {
    if (refs.every((r) => r.model == model)) continue;
    try {
      final drafts = [
        for (final r in refs)
          RefDraft(
            id: r.id,
            thumbPath: r.thumbPath,
            model: model,
            embedding: r.model == model
                ? floats(r.embedding)
                : await vision.embed(await File('${dir.path}/${r.thumbPath}').readAsBytes()),
          ),
      ];
      final calib = await vision.calibrate([for (final d in drafts) d.embedding]);
      await db.saveTarget(id: target.id, name: target.name, refs: drafts, threshold: calib.threshold);
    } catch (e) {
      // ein Vorschaubild fehlt oder ist kaputt: dieser Gegenstand klingelt ohne Foto, alle Wecker bleiben
      logCause('Gegenstand nicht umgerechnet', e);
    }
  }

  final active = await db.activeWake();
  final extras = extraIds(active.alarms);
  final nowMs = now.millisecondsSinceEpoch;
  Future<List<WakeSlot>> slotsFor(Iterable<AlarmRow> alarms, {int days = 365}) => wakeNextSlots(
    alarms: [for (final a in alarms) wakeAlarm(a)],
    nowMs: (since ?? now).millisecondsSinceEpoch,
    timeZone: prefs.timeZone,
    days: days,
    max: 4000,
  );
  final planned = await slotsFor(active.alarms);
  // Sperrfrist: gesperrte Termine klingeln mit der Fassung, die zuletzt für sie in der Datei stand
  final out = File('${dir.path}/wake/targets.json');
  var frozen = const <Locked>[];
  var silent = const <WakeSlot>[];
  try {
    frozen = await waker.locked();
    final dropped = await waker.dropped();
    List<WakeSlot> mute() => [
      for (final s in planned)
        if (isSilent(s, frozen, dropped, now)) s,
    ];
    silent = mute();
    // next_slots lässt je Minute und Art nur einen Wecker übrig, ein stummer verdrängte sonst einen, der klingeln soll
    for (final (at, extra) in {for (final s in silent) (s.atMs, extras.contains(s.alarmId))}) {
      bool rival(WakeSlot s) => s.atMs == at && extras.contains(s.alarmId) == extra;
      while (planned.where(rival).every(silent.contains)) {
        final tried = {for (final s in planned.where(rival)) s.alarmId};
        final others = await slotsFor(active.alarms.where((a) => !tried.contains(a.id)), days: 9);
        final next = others.where(rival).firstOrNull;
        if (next == null) break;
        planned.add(next);
        silent = mute();
      }
    }
    planned.sort((a, b) => a.atMs.compareTo(b.atMs));
  } catch (e) {
    // der alte Klingelplan ist unlesbar, arm() ersetzt ihn
    logCause('Sperrfrist nicht gelesen', e);
  }
  var old = const <Map<String, Object?>>[];
  var plan = last?.plan ?? const <WakePick>[];
  if ((last == null || frozen.isNotEmpty) && await out.exists()) {
    try {
      final before = jsonDecode(await out.readAsString()) as Map<String, Object?>;
      // mit anderem Modell passen die alten Embeddings nicht mehr zu ringMain
      if (before['model'] == model) old = (before['targets'] as List).cast();
      if (last == null) plan = _readPlan(before['plan']);
    } catch (e) {
      logCause('Alte Gegenstände nicht gelesen', e);
    }
  }
  final fresh = [
    for (final (t, refs) in active.targets)
      // Embeddings eines anderen Modells vergleicht ringMain sonst mit dem falschen Maß
      if (refs.every((r) => r.model == model))
        {
          'id': t.id,
          'name': t.name,
          'threshold': t.threshold,
          'refs': [for (final r in refs) base64Encode(r.embedding)],
          // das erste lesbare steht beim Klingeln neben der Uhr
          'thumbs': [for (final r in refs) r.thumbPath],
        },
  ];
  // ältere Dateien kennen noch keine Fotos
  final thumbs = {for (final t in fresh) t['id']: t['thumbs']};
  // ein Eintrag je gesperrtem Termin, Fassung und Minute als Schlüssel
  final kept = <String, Map<String, Object?>>{};
  for (final l in frozen) {
    final t = pickTarget(old, l.targetId, l.atMs);
    if (t == null) continue;
    // alte Markierungen ohne atMs melden startedAt, darum nur die Minute
    final entry = {...t, 'thumbs': ?(t['thumbs'] ?? thumbs[t['id']]), 'until': l.atMs - l.atMs % 60000};
    kept[jsonEncode(entry)] = entry;
  }

  // die letzten vergangenen Termine und die gesperrten, was darin vorkam, pausiert
  // eine laufende Reihe steht in beiden, doppelt gezählt verdrängte sie bei jedem Planen einen älteren
  final past = plan.where((p) => p.atMs <= nowMs && !frozen.any((l) => l.atMs == p.atMs)).toList()
    ..sort((a, b) => a.atMs.compareTo(b.atMs));
  final known = [
    ...past.skip(max(0, past.length - 20)),
    for (final l in frozen) WakePick(atMs: l.atMs, targetId: l.targetId),
  ];
  final slots = await wakeShuffle(
    slots: planned,
    shuffled: [
      for (final a in active.alarms)
        if (a.shuffle) a.id,
    ],
    targets: [for (final t in fresh) t['id']! as String],
    known: known,
    silent: silent,
    timeZone: prefs.timeZone,
  );
  final settled = {for (final p in known) p.atMs};
  final next = [
    ...known,
    for (final s in slots)
      if (!settled.contains(s.atMs) && !silent.any((m) => m.atMs == s.atMs && m.alarmId == s.alarmId))
        WakePick(atMs: s.atMs, targetId: s.targetId),
  ];

  final same = {for (final t in fresh) jsonEncode(t)};
  // sind alle alten Fassungen eines Gegenstands gleich der neuen, reicht die neue
  final needed = {
    for (final t in kept.values)
      if (!same.contains(jsonEncode({...t}..remove('until')))) t['id'],
  };
  final things = [
    ...fresh,
    for (final t in kept.values)
      if (needed.contains(t['id'])) t,
  ];
  final ringing = {'model': model, 'targets': things};
  final targets = jsonEncode(ringing);

  // Kotlin wirft vergangene Termine selbst weg, die zählen also nicht als Änderung
  final left = last?.slots.where((s) => s.atMs > nowMs).toList();
  var written = true;
  if (left == null || last!.targets != targets || !listEquals(left, slots)) {
    try {
      await out.parent.create(recursive: true);
      final tmp = File('${out.path}.tmp');
      await tmp.writeAsString(
        jsonEncode({
          ...ringing,
          'plan': [
            for (final p in next) {'atMs': p.atMs, 'targetId': p.targetId},
          ],
        }),
        flush: true,
      );
      await tmp.rename(out.path);
    } on FileSystemException catch (e) {
      // Speicher voll: klingeln muss es trotzdem, zur Not ohne Foto
      logCause('Gegenstände nicht geschrieben', e);
      written = false;
    }
  }
  // auch unverändert: nach einer zurückgestellten Uhr fehlt der Termin sonst in Kotlin
  String? name(WakeSlot s) => written ? (ringTarget(things, s.targetId, s.atMs)?['name'] as String?) : null;
  await waker.arm(slots, name: name, extras: extras);

  // erst bestätigen, wenn es in der DB steht, sonst ginge bei einem Absturz dazwischen ein Eintrag verloren
  try {
    final log = await waker.readLog();
    if (log.isNotEmpty) {
      await db.addWakeLog(log);
      await waker.ackLog([for (final e in log) e.id.value]);
    }
    await _dropSpent(db, waker, prefs.timeZone, now);
  } catch (e) {
    logCause('Klingelprotokoll nicht übernommen', e);
  }
  // null: beim nächsten Planen noch mal schreiben
  return written ? (slots: slots, targets: targets, plan: next) : null;
}
