import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show setEquals;

import '../src/rust/api/wardrobe.dart';
import 'db.dart';
import 'photo_files.dart';

Cloth clothFact(ClothRow c) => Cloth(
  id: c.id,
  part_: c.part,
  warmth: c.warmth,
  wears: c.wears,
  rain: c.rain,
  occasions: c.occasions,
  many: c.many,
  tone: c.tone,
  care: c.care,
  formal: formalOf(c.name, c.formal),
  delicate: c.delicate || _tender.hasMatch(c.name.toLowerCase().replaceAll(_sturdy, '')),
);

final _sturdy = RegExp('baumwoll|(schlaf|jogging|trainings|bade|haus|strampel)anzug');
final _tender = RegExp('woll|merino|kaschmir|cashmere|seide|leder|daunen|samt|viskose|anzug|sakko|blazer');

const _formal = {
  1: ['jogginghose', 'leggings'],
  2: [
    't-shirt', 'top', 'langarmshirt', 'hoodie', 'fleecejacke', 'shorts', 'sandalen', 'regenjacke', 'sneaker', //
    'mütze', 'schal', 'handschuhe', 'winterschuhe', 'winterjacke', 'übergangsjacke',
  ],
  3: ['pullover', 'strickjacke', 'wollpullover', 'jeans', 'rollkragen', 'overall', 'rock', 'kleid'],
  4: ['hemd', 'bluse', 'stoffhose', 'halbschuhe'],
};

// ohne eigenen Wert gilt der Vorlage gleichen Namens, Eigenes hat dann keinen
int? formalOf(String name, int? own) {
  final plain = name.trim().toLowerCase();
  return own ?? _formal.entries.where((e) => e.value.contains(plain)).firstOrNull?.key;
}

ClothMark clothMark(ClothEvent e) =>
    ClothMark(clothId: e.clothId, day: e.day, atMs: e.at.millisecondsSinceEpoch, what: e.what);

ClothMatch clothMatch(MatchRow m) => ClothMatch(id: m.id, clothIds: matchPieces(m), style: m.style);

// von 1 sehr entspannt bis 5 sehr schick
(int, int) officeSpan(Office office) => switch (office) {
  Office.easy => (2, 4),
  Office.neat => (3, 4),
  Office.smart => (4, 5),
};

List<String> matchPieces(MatchRow m) => (jsonDecode(m.pieces) as List).cast<String>();

typedef OutfitFind = ({List<String> ids, String why, int? style});

// matchId und picked kommen von der Regel, shown steht nach dem Tauschen da
MatchRow? matchFor(
  List<MatchRow> matches,
  Set<String> shown, {
  required String? matchId,
  required List<String> picked,
}) {
  final open = matches.where((m) => !m.refused);
  return open.where((m) => setEquals(matchPieces(m).toSet(), shown)).firstOrNull ??
      open.where((m) => m.id == matchId && shown.containsAll(matchPieces(m).where(picked.contains))).firstOrNull;
}

enum ClothSend {
  photo('cloth-photo-told'),
  outfits('cloth-outfits-told'),
  check('cloth-check-told');

  const ClothSend(this.hint);

  final String hint;
}

extension Wardrobe on AppDb {
  Stream<void> get wardrobeChanges =>
      tableUpdates(TableUpdateQuery.onAllTables([clothes, clothesLog, clothMatches, clothesAsked, settings]));

  Future<List<ClothRow>> liveClothes() =>
      (select(clothes)
            ..where((c) => c.deletedAt.isNull())
            ..orderBy([(c) => OrderingTerm.asc(c.id)]))
          .get();

  Future<List<ClothEvent>> clothEvents() => (select(clothesLog)..where((e) => e.deletedAt.isNull())).get();

  Future<String> addCloth(ClothesCompanion cloth) async {
    final id = newId();
    await into(clothes).insert(cloth.copyWith(id: Value(id), updatedAt: Value(DateTime.now())));
    return id;
  }

  // ein ersetztes Foto ist gleich weg, das Rückgängig holt nur den Rest zurück
  Future<Future<void> Function()> changeCloth(String id, ClothesCompanion fields) async {
    Future<ClothRow> row() => (select(clothes)..where((c) => c.id.equals(id))).getSingle();
    final (before, after) = await transaction(() async {
      final before = await row();
      await (update(clothes)..where((c) => c.id.equals(id))).write(fields.copyWith(updatedAt: Value(DateTime.now())));
      return (before, await row());
    });
    await dropPhotos({?before.photo, ?before.labelPhoto}.difference({after.photo, after.labelPhoto}));
    return () => transaction(() async {
      final now = await row();
      await update(
        clothes,
      ).replace(before.copyWith(photo: Value(now.photo), labelPhoto: Value(now.labelPhoto), updatedAt: DateTime.now()));
    });
  }

  // nicht, wenn inzwischen jemand etwas daran geändert hat
  Future<void> fillCloth(ClothRow cloth, ClothesCompanion fields) =>
      (update(clothes)
            ..where((c) => c.id.equals(cloth.id) & c.updatedAt.equals(cloth.updatedAt) & c.deletedAt.isNull()))
          .write(fields.copyWith(updatedAt: Value(DateTime.now())));

  Future<void> dropCloth(String id, {bool deleted = true}) {
    final now = DateTime.now();
    return (update(clothes)..where((c) => c.id.equals(id))).write(
      ClothesCompanion(deletedAt: Value(deleted ? now : null), updatedAt: Value(now)),
    );
  }

  // ersetzt, was für den Tag dasteht; gleiche Teile behalten ihre Uhrzeit wie bei wearPiece
  Future<Future<void> Function()> wear(List<String> ids, String day) => transaction(() async {
    final before = await (select(
      clothesLog,
    )..where((e) => e.day.equals(day) & e.what.equalsValue(ClothAct.worn) & e.deletedAt.isNull())).get();
    final off = [
      for (final e in before)
        if (!ids.contains(e.clothId)) e.id,
    ];
    await _strike(off);
    final fresh = await _note(
      [
        for (final id in ids)
          if (!before.any((e) => e.clothId == id)) id,
      ],
      day,
      ClothAct.worn,
    );
    return () => transaction(() async {
      await _strike(fresh);
      await _strike(off, gone: false);
    });
  });

  // der Rest des Tages bleibt stehen, auch seine Uhrzeit, sonst käme Gewaschenes wieder in den Korb
  Future<Future<void> Function()> wearPiece(String id, String day, {List<String> instead = const []}) =>
      transaction(() async {
        final off = await _wornOn(day, [id, ...instead]);
        await _strike(off);
        final fresh = await _note([id], day, ClothAct.worn);
        return () => transaction(() async {
          await _strike(fresh);
          await _strike(off, gone: false);
        });
      });

  Future<Future<void> Function()> takeOff(String id, String day) => transaction(() async {
    final off = await _wornOn(day, [id]);
    await _strike(off);
    return () => _strike(off, gone: false);
  });

  Future<List<String>> _wornOn(String day, List<String> ids) async => [
    for (final e
        in await (select(clothesLog)..where(
              (e) => e.day.equals(day) & e.what.equalsValue(ClothAct.worn) & e.deletedAt.isNull() & e.clothId.isIn(ids),
            ))
            .get())
      e.id,
  ];

  // steht es schon so da, bleibt es bei einem Eintrag
  Future<Future<void> Function()> markClothes(List<String> ids, String day, ClothAct what) => transaction(() async {
    final last = <String, ClothEvent>{};
    for (final e in await (select(clothesLog)..where((e) => e.clothId.isIn(ids) & e.deletedAt.isNull())).get()) {
      final other = last[e.clothId];
      if (other == null || e.at.isAfter(other.at)) last[e.clothId] = e;
    }
    final fresh = await _note(
      [
        for (final id in ids)
          if (last[id]?.what != what) id,
      ],
      day,
      what,
    );
    return () => _strike(fresh);
  });

  Future<List<String>> _note(List<String> ids, String day, ClothAct what) async {
    final now = DateTime.now();
    final rows = [
      for (final id in ids)
        ClothesLogCompanion.insert(id: newId(), clothId: id, day: day, at: now, what: what, updatedAt: now),
    ];
    await batch((b) => b.insertAll(clothesLog, rows));
    return [for (final r in rows) r.id.value];
  }

  Future<void> _strike(List<String> events, {bool gone = true}) {
    final now = DateTime.now();
    return (update(clothesLog)..where((e) => e.id.isIn(events))).write(
      ClothesLogCompanion(deletedAt: Value(gone ? now : null), updatedAt: Value(now)),
    );
  }

  // auch die mit „Passt nicht“, die neuesten zuerst
  Future<List<MatchRow>> liveMatches() =>
      (select(clothMatches)
            ..where((m) => m.deletedAt.isNull())
            ..orderBy([(m) => OrderingTerm.desc(m.id)]))
          .get();

  Future<Map<String, DateTime>> askedClothes() async => {for (final a in await select(clothesAsked).get()) a.id: a.at};

  // gibt zurück, wie viele es noch nicht gab; bekannte bekommen Note und Satz, „Passt nicht“ bleibt
  Future<int> keepMatches(List<String> asked, List<OutfitFind> found) => transaction(() async {
    final now = DateTime.now();
    final known = await liveMatches();
    final fresh = <Set<String>>[];
    for (final (:ids, :why, :style) in found) {
      final pieces = ids.toSet();
      if (fresh.any((f) => setEquals(f, pieces))) continue;
      final before = known.where((m) => setEquals(matchPieces(m).toSet(), pieces)).toList();
      if (before.isEmpty) {
        fresh.add(pieces);
        await into(clothMatches).insert(_match(ids, why: why, style: style, now: now));
      } else if (style != null) {
        for (final m in before) {
          await update(clothMatches).replace(m.copyWith(why: why, style: Value(style), updatedAt: now));
        }
      }
    }
    await batch(
      (b) => b.insertAllOnConflictUpdate(clothesAsked, [
        for (final id in asked) ClothesAskedCompanion.insert(id: id, at: now, updatedAt: now),
      ]),
    );
    return fresh.length;
  });

  ClothMatchesCompanion _match(
    List<String> ids, {
    required String why,
    int? style,
    bool refused = false,
    required DateTime now,
  }) => ClothMatchesCompanion.insert(
    id: newId(),
    pieces: jsonEncode(ids),
    why: why,
    style: Value(style),
    refused: Value(refused),
    updatedAt: now,
  );

  // dieselben Teile, oder für eine Ablehnung nicht zu unterscheiden
  Future<List<MatchRow>> _alike(List<String> ids) async {
    final facts = [for (final c in await liveClothes()) clothFact(c)];
    return [
      for (final m in await liveMatches())
        if (_same(m, ids) || clothSameLook(clothes: facts, a: matchPieces(m), b: ids)) m,
    ];
  }

  static bool _same(MatchRow m, List<String> ids) => setEquals(matchPieces(m).toSet(), ids.toSet());

  Future<void> Function() _putBack(List<MatchRow> before, [ClothMatchesCompanion? fresh]) =>
      () => transaction(() async {
        final now = DateTime.now();
        for (final m in before) {
          await update(clothMatches).replace(m.copyWith(updatedAt: now));
        }
        if (fresh != null) {
          await (update(clothMatches)..where((m) => m.id.equals(fresh.id.value))).write(
            ClothMatchesCompanion(deletedAt: Value(now), updatedAt: Value(now)),
          );
        }
      });

  Future<void> judgeMatch(String id, {required String why, required int style}) =>
      (update(clothMatches)..where((m) => m.id.equals(id))).write(
        ClothMatchesCompanion(why: Value(why), style: Value(style), updatedAt: Value(DateTime.now())),
      );

  // hebt jedes „Passt nicht“ auf, das es träfe; null heißt, es ist schon genauso gespeichert
  Future<Future<void> Function()?> keepOutfit(List<String> ids, {String why = '', int? style}) => transaction(() async {
    final now = DateTime.now();
    final alike = await _alike(ids);
    final known = alike.any((m) => _same(m, ids));
    final before = [
      for (final m in alike)
        if (m.refused || style != null && _same(m, ids)) m,
    ];
    if (known && before.isEmpty) return null;
    for (final m in before) {
      final own = _same(m, ids);
      final judged = m.why.isNotEmpty || m.style != null;
      await update(clothMatches).replace(
        m.copyWith(
          why: own && style != null ? why : null,
          style: own && style != null ? Value(style) : const Value.absent(),
          refused: false,
          // eine reine Ablehnung stünde sonst als „Selbst gespeichert“ da
          deletedAt: own || judged ? const Value.absent() : Value(now),
          updatedAt: now,
        ),
      );
    }
    if (known) return _putBack(before);
    final fresh = _match(ids, why: why, style: style, now: now);
    await into(clothMatches).insert(fresh);
    return _putBack(before, fresh);
  });

  Future<Future<void> Function()> refuseOutfit(List<String> ids) => transaction(() async {
    final now = DateTime.now();
    final alike = await _alike(ids);
    for (final m in alike) {
      await update(clothMatches).replace(m.copyWith(refused: true, updatedAt: now));
    }
    if (alike.isNotEmpty) return _putBack(alike);
    final fresh = _match(ids, why: '', refused: true, now: now);
    await into(clothMatches).insert(fresh);
    return _putBack(const [], fresh);
  });

  // ob Mika schon gelesen hat, was dabei verschickt wird
  Future<bool> clothTold(ClothSend what) async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(what.hint))).get()).isNotEmpty;

  Future<void> noteClothTold(ClothSend what) =>
      into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: '9999-12-31', what: what.hint));

  static const _placeHint = 'wardrobe-place';
  static const _officeHint = 'wardrobe-office';

  Future<bool> placeHintOpen() => _hintOpen(_placeHint);

  // bis „Wie ist es bei dir im Büro?“ einmal beantwortet ist
  Future<bool> officeOpen() => _hintOpen(_officeHint);

  Future<void> closePlaceHint() => _closeHint(_placeHint);

  Future<void> closeOffice() => _closeHint(_officeHint);

  Future<bool> _hintOpen(String what) async =>
      (await (select(hintsDismissed)..where((h) => h.what.equals(what))).get()).isEmpty;

  // gilt für immer; nicht über dismissHint, das räumte mit diesem Tag alle anderen weg
  Future<void> _closeHint(String what) =>
      into(hintsDismissed).insertOnConflictUpdate(HintsDismissedCompanion.insert(day: '9999-12-31', what: what));
}
