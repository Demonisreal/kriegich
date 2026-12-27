import 'dart:async';
import 'dart:convert';
import 'dart:io' show HandshakeException, HttpDate, HttpException, HttpStatus, IOException;
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:http/http.dart' as http;

import '../src/rust/api/food.dart' show Effort;
import '../src/rust/api/fridge.dart' show FridgeIdea, PhotoFood;

const serverUrl = String.fromEnvironment('SCHRITT_SERVER');

// null: ohne Adresse gebaut, dann gibt es keinen Abgleich
Uri? serverBase(String url, {bool debug = kDebugMode}) {
  if (url.isEmpty) return null;
  final base = Uri.parse(url.endsWith('/') ? url : '$url/');
  return base.isScheme('https') || debug && base.isScheme('http') ? base : null;
}

// keine Antwort bekommen; ob die Anfrage noch ankam, weiß niemand
class Offline implements Exception {
  const Offline();
}

// die Zeit ist um, das Netz kann trotzdem da sein
class NoAnswer extends Offline {
  const NoAnswer();
}

// das Zertifikat gilt nicht, oft geht nur die Uhr des Handys falsch
class Untrusted extends Offline {
  const Untrusted();
}

// die Codes aus crates/api_types, auch solche, die diese Version noch nicht kennt
class ApiError implements Exception {
  const ApiError(this.code, [this.retryAfter, this.at]);

  // eine Antwort, die nicht vom Server der App stammt oder abgeschnitten ist
  static const garbled = 'garbled';

  final String code;
  final Duration? retryAfter;
  // die Uhr des Servers bei dieser Antwort
  final DateTime? at;

  @override
  String toString() => 'ApiError $code';
}

class LoginReq {
  const LoginReq({required this.email, required this.password, this.code, this.recoveryCode});

  factory LoginReq.fromJson(Object? json) => switch (json) {
    {'email': final String email, 'password': final String password} => LoginReq(
      email: email,
      password: password,
      code: _maybe(json['code']),
      recoveryCode: _maybe(json['recovery_code']),
    ),
    _ => throw const FormatException('LoginReq'),
  };

  final String email;
  final String password;
  final String? code;
  final String? recoveryCode;

  Map<String, Object?> toJson() => {
    'email': email,
    'password': password,
    'code': ?code,
    'recovery_code': ?recoveryCode,
  };
}

class Tokens {
  const Tokens({required this.accessToken, required this.accessExpiresIn, required this.refreshToken});

  factory Tokens.fromJson(Object? json) => switch (json) {
    {
      'access_token': final String access,
      'access_expires_in': final int seconds,
      'refresh_token': final String refresh,
    } =>
      Tokens(accessToken: access, accessExpiresIn: seconds, refreshToken: refresh),
    _ => throw const FormatException('Tokens'),
  };

  final String accessToken;
  // Sekunden
  final int accessExpiresIn;
  final String refreshToken;

  Map<String, Object?> toJson() => {
    'access_token': accessToken,
    'access_expires_in': accessExpiresIn,
    'refresh_token': refreshToken,
  };
}

class SessionResp {
  const SessionResp({required this.userId, required this.keyCheck, required this.epoch, required this.tokens});

  factory SessionResp.fromJson(Object? json) => switch (json) {
    {'user_id': final String userId, 'epoch': final String epoch, 'tokens': final Object tokens} => SessionResp(
      userId: userId,
      keyCheck: _maybe(json['key_check']),
      epoch: epoch,
      tokens: Tokens.fromJson(tokens),
    ),
    _ => throw const FormatException('SessionResp'),
  };

  final String userId;
  // null: zu diesem Konto liegt noch kein Schlüssel vor
  final String? keyCheck;
  final String epoch;
  final Tokens tokens;

  Map<String, Object?> toJson() => {
    'user_id': userId,
    'key_check': ?keyCheck,
    'epoch': epoch,
    'tokens': tokens.toJson(),
  };
}

// was der Passwortmanager unterschreiben soll
class PasskeyTask {
  const PasskeyTask({required this.ticket, required this.options});

  factory PasskeyTask.fromJson(Object? json) => switch (json) {
    {'ticket': final String ticket, 'options': final Map<String, Object?> options} => PasskeyTask(
      ticket: ticket,
      options: options,
    ),
    _ => throw const FormatException('PasskeyTask'),
  };

  // gilt 5 Minuten und nur einmal
  final String ticket;
  final Map<String, Object?> options;

  Map<String, Object?> toJson() => {'ticket': ticket, 'options': options};
}

class PasskeyAnswer {
  const PasskeyAnswer({required this.ticket, required this.credential});

  factory PasskeyAnswer.fromJson(Object? json) => switch (json) {
    {'ticket': final String ticket, 'credential': final Map<String, Object?> credential} => PasskeyAnswer(
      ticket: ticket,
      credential: credential,
    ),
    _ => throw const FormatException('PasskeyAnswer'),
  };

  final String ticket;
  final Map<String, Object?> credential;

  Map<String, Object?> toJson() => {'ticket': ticket, 'credential': credential};
}

// SessionResp und auf derselben Ebene die E-Mail, getippt hat sie ja niemand
class PasskeySessionResp {
  const PasskeySessionResp({required this.session, required this.email});

  factory PasskeySessionResp.fromJson(Object? json) => switch (json) {
    {'email': final String email} => PasskeySessionResp(session: SessionResp.fromJson(json), email: email),
    _ => throw const FormatException('PasskeySessionResp'),
  };

  final SessionResp session;
  final String email;

  Map<String, Object?> toJson() => {...session.toJson(), 'email': email};
}

class RefreshReq {
  const RefreshReq({required this.refreshToken});

  factory RefreshReq.fromJson(Object? json) => switch (json) {
    {'refresh_token': final String refresh} => RefreshReq(refreshToken: refresh),
    _ => throw const FormatException('RefreshReq'),
  };

  final String refreshToken;

  Map<String, Object?> toJson() => {'refresh_token': refreshToken};
}

class KeyCheckReq {
  const KeyCheckReq({required this.keyCheck});

  factory KeyCheckReq.fromJson(Object? json) => switch (json) {
    {'key_check': final String keyCheck} => KeyCheckReq(keyCheck: keyCheck),
    _ => throw const FormatException('KeyCheckReq'),
  };

  final String keyCheck;

  Map<String, Object?> toJson() => {'key_check': keyCheck};
}

class Change {
  const Change({
    required this.tbl,
    required this.id,
    required this.base,
    required this.keyed,
    required this.deleted,
    required this.sealed,
  });

  factory Change.fromJson(Object? json) => switch (json) {
    {
      'tbl': final String tbl,
      'id': final String id,
      'base': final int base,
      'keyed': final bool keyed,
      'deleted': final bool deleted,
      'sealed': final String sealed,
    } =>
      Change(tbl: tbl, id: id, base: base, keyed: keyed, deleted: deleted, sealed: sealed),
    _ => throw const FormatException('Change'),
  };

  // Blindmarke, nicht der Name der Tabelle
  final String tbl;
  final String id;
  final int base;
  final bool keyed;
  final bool deleted;
  final String sealed;

  Map<String, Object?> toJson() => {
    'tbl': tbl,
    'id': id,
    'base': base,
    'keyed': keyed,
    'deleted': deleted,
    'sealed': sealed,
  };
}

class PushReq {
  const PushReq({required this.epoch, required this.keyCheck, required this.changes});

  factory PushReq.fromJson(Object? json) => switch (json) {
    {'epoch': final String epoch, 'key_check': final String keyCheck, 'changes': final List<Object?> changes} =>
      PushReq(epoch: epoch, keyCheck: keyCheck, changes: [for (final one in changes) Change.fromJson(one)]),
    _ => throw const FormatException('PushReq'),
  };

  final String epoch;
  final String keyCheck;
  final List<Change> changes;

  Map<String, Object?> toJson() => {
    'epoch': epoch,
    'key_check': keyCheck,
    'changes': [for (final change in changes) change.toJson()],
  };
}

enum PushStatus { ok, rejected }

enum Reason { deleted, invalid }

class Record {
  const Record({
    required this.tbl,
    required this.id,
    required this.version,
    required this.seq,
    required this.deleted,
    required this.sealed,
  });

  factory Record.fromJson(Object? json) => switch (json) {
    {
      'tbl': final String tbl,
      'id': final String id,
      'version': final int version,
      'seq': final int seq,
      'deleted': final bool deleted,
      'sealed': final String sealed,
    } =>
      Record(tbl: tbl, id: id, version: version, seq: seq, deleted: deleted, sealed: sealed),
    _ => throw const FormatException('Record'),
  };

  final String tbl;
  final String id;
  final int version;
  final int seq;
  final bool deleted;
  final String sealed;

  Map<String, Object?> toJson() => {
    'tbl': tbl,
    'id': id,
    'version': version,
    'seq': seq,
    'deleted': deleted,
    'sealed': sealed,
  };
}

class PushResult {
  const PushResult({required this.id, required this.status, this.version, this.reason, this.current});

  factory PushResult.fromJson(Object? json) => switch (json) {
    {'id': final String id, 'status': final String status} => PushResult(
      id: id,
      status: switch (status) {
        'ok' => PushStatus.ok,
        'rejected' => PushStatus.rejected,
        _ => throw const FormatException('PushStatus'),
      },
      version: _maybe(json['version']),
      reason: switch (json['reason']) {
        null => null,
        'deleted' => Reason.deleted,
        // ein Grund, den diese Version nicht kennt, lässt auch nur diesen Eintrag liegen
        _ => Reason.invalid,
      },
      current: switch (json['current']) {
        null => null,
        final current => Record.fromJson(current),
      },
    ),
    _ => throw const FormatException('PushResult'),
  };

  final String id;
  final PushStatus status;
  // nur bei ok
  final int? version;
  // nur bei rejected
  final Reason? reason;
  // nur bei Reason.deleted
  final Record? current;

  Map<String, Object?> toJson() => {
    'id': id,
    'status': status.name,
    'version': ?version,
    'reason': ?reason?.name,
    'current': ?current?.toJson(),
  };
}

class PushResp {
  const PushResp({required this.results});

  factory PushResp.fromJson(Object? json) => switch (json) {
    {'results': final List<Object?> results} => PushResp(
      results: [for (final one in results) PushResult.fromJson(one)],
    ),
    _ => throw const FormatException('PushResp'),
  };

  // in der Reihenfolge der gesendeten Änderungen
  final List<PushResult> results;

  Map<String, Object?> toJson() => {
    'results': [for (final one in results) one.toJson()],
  };
}

class PullReq {
  const PullReq({required this.epoch, required this.keyCheck, required this.cursor, this.limit});

  factory PullReq.fromJson(Object? json) => switch (json) {
    {'epoch': final String epoch, 'key_check': final String keyCheck, 'cursor': final int cursor} => PullReq(
      epoch: epoch,
      keyCheck: keyCheck,
      cursor: cursor,
      limit: _maybe(json['limit']),
    ),
    _ => throw const FormatException('PullReq'),
  };

  final String epoch;
  final String keyCheck;
  final int cursor;
  // ohne Angabe 500, höchstens 1000
  final int? limit;

  Map<String, Object?> toJson() => {'epoch': epoch, 'key_check': keyCheck, 'cursor': cursor, 'limit': ?limit};
}

class PullResp {
  const PullResp({
    required this.epoch,
    required this.epochSeq,
    required this.cursor,
    required this.more,
    required this.records,
  });

  factory PullResp.fromJson(Object? json) => switch (json) {
    {
      'epoch': final String epoch,
      'epoch_seq': final int epochSeq,
      'cursor': final int cursor,
      'more': final bool more,
      'records': final List<Object?> records,
    } =>
      PullResp(
        epoch: epoch,
        epochSeq: epochSeq,
        cursor: cursor,
        more: more,
        records: [for (final one in records) Record.fromJson(one)],
      ),
    _ => throw const FormatException('PullResp'),
  };

  final String epoch;
  final int epochSeq;
  final int cursor;
  // nur hieran erkennt man die letzte Seite, eine Seite kann kürzer als limit sein
  final bool more;
  final List<Record> records;

  Map<String, Object?> toJson() => {
    'epoch': epoch,
    'epoch_seq': epochSeq,
    'cursor': cursor,
    'more': more,
    'records': [for (final one in records) one.toJson()],
  };
}

class ClaimReq {
  const ClaimReq({required this.epoch, required this.keyCheck, required this.cursor});

  factory ClaimReq.fromJson(Object? json) => switch (json) {
    {'epoch': final String epoch, 'key_check': final String keyCheck, 'cursor': final int cursor} => ClaimReq(
      epoch: epoch,
      keyCheck: keyCheck,
      cursor: cursor,
    ),
    _ => throw const FormatException('ClaimReq'),
  };

  final String epoch;
  final String keyCheck;
  final int cursor;

  Map<String, Object?> toJson() => {'epoch': epoch, 'key_check': keyCheck, 'cursor': cursor};
}

class ClaimResp {
  const ClaimResp({required this.epoch});

  factory ClaimResp.fromJson(Object? json) => switch (json) {
    {'epoch': final String epoch} => ClaimResp(epoch: epoch),
    _ => throw const FormatException('ClaimResp'),
  };

  final String epoch;

  Map<String, Object?> toJson() => {'epoch': epoch};
}

class MealReq {
  const MealReq({required this.image, required this.pots});

  factory MealReq.fromJson(Object? json) => switch (json) {
    {'image': final String image, 'pots': final List<Object?> pots} => MealReq(
      image: image,
      pots: [for (final one in pots) SentPot.fromJson(one)],
    ),
    _ => throw const FormatException('MealReq'),
  };

  // JPEG in Base64
  final String image;
  // höchstens 20
  final List<SentPot> pots;

  Map<String, Object?> toJson() => {
    'image': image,
    'pots': [for (final pot in pots) pot.toJson()],
  };
}

class SentPot {
  const SentPot({required this.ref, required this.name, required this.servings, required this.ingredients});

  factory SentPot.fromJson(Object? json) => switch (json) {
    {
      'ref': final int ref,
      'name': final String name,
      'servings': final num servings,
      'ingredients': final List<Object?> ingredients,
    } =>
      SentPot(
        ref: ref,
        name: name,
        servings: servings.toDouble(),
        ingredients: [for (final one in ingredients) _must(one)],
      ),
    _ => throw const FormatException('Pot'),
  };

  // laufende Nummer in dieser Anfrage, nicht die ID
  final int ref;
  final String name;
  final double servings;
  // nur die Namen
  final List<String> ingredients;

  Map<String, Object?> toJson() => {'ref': ref, 'name': name, 'servings': servings, 'ingredients': ingredients};
}

typedef PlatePart = ({String name, int? count, int grams, int kcal});

class MealResp {
  const MealResp({
    required this.name,
    this.ref,
    this.portions,
    this.kcalLow,
    this.kcalHigh,
    this.protein,
    this.fat,
    this.carbs,
    this.parts = const [],
  });

  factory MealResp.fromJson(Object? json) => switch (json) {
    {'name': final String name} => MealResp(
      name: name,
      ref: _maybe(json['ref']),
      portions: _maybe<num>(json['portions'])?.toDouble(),
      kcalLow: _maybe(json['kcal_low']),
      kcalHigh: _maybe(json['kcal_high']),
      protein: _span(json['protein']),
      fat: _span(json['fat']),
      carbs: _span(json['carbs']),
      parts: [
        for (final part in _maybe<List<Object?>>(json['parts']) ?? const [])
          switch (part) {
            {'name': final String name, 'grams': final int grams, 'kcal': final int kcal} => (
              name: name,
              count: _maybe(part['count']),
              grams: grams,
              kcal: kcal,
            ),
            _ => throw const FormatException('MealResp'),
          },
      ],
    ),
    _ => throw const FormatException('MealResp'),
  };

  final String name;
  // null: keiner der Töpfe passt
  final int? ref;
  final double? portions;
  // nur ohne ref, und dann beide oder keins
  final int? kcalLow;
  final int? kcalHigh;
  // Gramm, jedes für sich
  final ({int low, int high})? protein;
  final ({int low, int high})? fat;
  final ({int low, int high})? carbs;
  // woraus sich die Schätzung zusammensetzt
  final List<PlatePart> parts;

  Map<String, Object?> toJson() => {
    'ref': ?ref,
    'portions': ?portions,
    'name': name,
    'kcal_low': ?kcalLow,
    'kcal_high': ?kcalHigh,
    'protein': ?_spanJson(protein),
    'fat': ?_spanJson(fat),
    'carbs': ?_spanJson(carbs),
    if (parts.isNotEmpty)
      'parts': [
        for (final p in parts) {'name': p.name, 'count': ?p.count, 'grams': p.grams, 'kcal': p.kcal},
      ],
  };

  static ({int low, int high})? _span(Object? json) => switch (json) {
    null => null,
    {'low': final int low, 'high': final int high} => (low: low, high: high),
    _ => throw const FormatException('MealResp'),
  };

  static Map<String, int>? _spanJson(({int low, int high})? span) =>
      span == null ? null : {'low': span.low, 'high': span.high};
}

class RecipeReq {
  const RecipeReq({required this.text});

  factory RecipeReq.fromJson(Object? json) => switch (json) {
    {'text': final String text} => RecipeReq(text: text),
    _ => throw const FormatException('RecipeReq'),
  };

  // höchstens 20.000 Zeichen
  final String text;

  Map<String, Object?> toJson() => {'text': text};
}

class RecipeResp {
  const RecipeResp({required this.name, this.servings, required this.ingredients, required this.steps});

  factory RecipeResp.fromJson(Object? json) => switch (json) {
    {'name': final String name, 'ingredients': final List<Object?> ingredients, 'steps': final List<Object?> steps} =>
      RecipeResp(
        name: name,
        servings: _maybe(json['servings']),
        ingredients: [
          for (final one in ingredients)
            switch (one) {
              {'name': final String name} => (
                amount: _maybe<num>(one['amount'])?.toDouble(),
                unit: _maybe<String>(one['unit']),
                name: name,
              ),
              _ => throw const FormatException('RecipeResp'),
            },
        ],
        steps: [for (final one in steps) _must(one)],
      ),
    _ => throw const FormatException('RecipeResp'),
  };

  final String name;
  final int? servings;
  final List<({double? amount, String? unit, String name})> ingredients;
  final List<String> steps;

  Map<String, Object?> toJson() => {
    'name': name,
    'servings': ?servings,
    'ingredients': [
      for (final (:amount, :unit, :name) in ingredients) {'amount': ?amount, 'unit': ?unit, 'name': name},
    ],
    'steps': steps,
  };
}

class ReceiptReq {
  const ReceiptReq({required this.images});

  factory ReceiptReq.fromJson(Object? json) => switch (json) {
    {'images': final List<Object?> images} => ReceiptReq(images: [for (final one in images) _must(one)]),
    _ => throw const FormatException('ReceiptReq'),
  };

  // 1 bis 3 JPEG in Base64, von oben nach unten
  final List<String> images;

  Map<String, Object?> toJson() => {'images': images};
}

// was nicht zu lesen war, fehlt
class ReceiptResp {
  const ReceiptResp({
    required this.readable,
    this.shop,
    this.date,
    this.time,
    this.number,
    this.totalCents,
    required this.dropped,
    required this.lines,
  });

  factory ReceiptResp.fromJson(Object? json) => switch (json) {
    {'readable': final bool readable, 'dropped': final int dropped, 'lines': final List<Object?> lines} => ReceiptResp(
      readable: readable,
      shop: _maybe(json['shop']),
      date: _maybe(json['date']),
      time: _maybe(json['time']),
      number: _maybe(json['number']),
      totalCents: _maybe(json['total_cents']),
      dropped: dropped,
      lines: [for (final one in lines) ReadLine.fromJson(one)],
    ),
    _ => throw const FormatException('ReceiptResp'),
  };

  final bool readable;
  final String? shop;
  final String? date;
  final String? time;
  final String? number;
  final int? totalCents;
  // weggelassene Medikamente
  final int dropped;
  final List<ReadLine> lines;

  Map<String, Object?> toJson() => {
    'readable': readable,
    'shop': ?shop,
    'date': ?date,
    'time': ?time,
    'number': ?number,
    'total_cents': ?totalCents,
    'dropped': dropped,
    'lines': [for (final line in lines) line.toJson()],
  };
}

class FridgeResp {
  const FridgeResp({required this.foods, required this.other});

  factory FridgeResp.fromJson(Object? json) => switch (json) {
    {'foods': final List<Object?> foods, 'other': final bool other} => FridgeResp(
      foods: [
        for (final one in foods)
          switch (one) {
            {'name': final String name, 'sure': final bool sure} => PhotoFood(
              name: name,
              also: _maybe(one['also']),
              sure: sure,
            ),
            _ => throw const FormatException('FridgeResp'),
          },
      ],
      other: other,
    ),
    _ => throw const FormatException('FridgeResp'),
  };

  // höchstens 40; also ist der Oberbegriff, bei Gouda also Käse
  final List<PhotoFood> foods;
  // auf den Fotos war auch etwas, das kein Essen ist
  final bool other;

  Map<String, Object?> toJson() => {
    'foods': [
      for (final PhotoFood(:name, :also, :sure) in foods) {'name': name, 'also': ?also, 'sure': sure},
    ],
    'other': other,
  };
}

// nur Namen, food_only hat sie vorher geprüft
class DishesReq {
  const DishesReq({required this.foods, required this.first, required this.never, required this.effort});

  factory DishesReq.fromJson(Object? json) => switch (json) {
    {
      'foods': final List<Object?> foods,
      'first': final List<Object?> first,
      'never': final List<Object?> never,
      'effort': final String effort,
    } =>
      DishesReq(
        foods: [for (final one in foods) _must(one)],
        first: [for (final one in first) _must(one)],
        never: [for (final one in never) _must(one)],
        effort: _effort(effort),
      ),
    _ => throw const FormatException('DishesReq'),
  };

  final List<String> foods;
  final List<String> first;
  final List<String> never;
  final Effort effort;

  Map<String, Object?> toJson() => {'foods': foods, 'first': first, 'never': never, 'effort': effort.name};
}

class DishesResp {
  const DishesResp({required this.dishes});

  factory DishesResp.fromJson(Object? json) => switch (json) {
    {'dishes': final List<Object?> dishes} => DishesResp(
      dishes: [
        for (final one in dishes)
          switch (one) {
            {
              'name': final String name,
              'effort': final String effort,
              'uses': final List<Object?> uses,
              'missing': final List<Object?> missing,
              'ingredients': final List<Object?> ingredients,
              'steps': final List<Object?> steps,
            } =>
              FridgeIdea(
                name: name,
                effort: _effort(effort),
                uses: [for (final u in uses) _must(u)],
                missing: [for (final m in missing) _must(m)],
                ingredients: [for (final line in ingredients) _must(line)],
                steps: [for (final step in steps) _must(step)],
              ),
            _ => throw const FormatException('DishesResp'),
          },
      ],
    ),
    _ => throw const FormatException('DishesResp'),
  };

  // höchstens drei
  final List<FridgeIdea> dishes;

  Map<String, Object?> toJson() => {
    'dishes': [
      for (final d in dishes)
        {
          'name': d.name,
          'effort': d.effort.name,
          'uses': d.uses,
          'missing': d.missing,
          'ingredients': d.ingredients,
          'steps': d.steps,
        },
    ],
  };
}

Effort _effort(String name) => Effort.values.asNameMap()[name] ?? (throw const FormatException('effort'));

class ReadLine {
  const ReadLine({
    required this.raw,
    required this.kind,
    this.qty,
    this.unitCents,
    this.weightG,
    required this.cents,
    this.forLine,
    this.guess,
    this.household,
  });

  factory ReadLine.fromJson(Object? json) => switch (json) {
    {'raw': final String raw, 'kind': final String kind, 'cents': final int cents} => ReadLine(
      raw: raw,
      kind: kind,
      qty: _maybe(json['qty']),
      unitCents: _maybe(json['unit_cents']),
      weightG: _maybe(json['weight_g']),
      cents: cents,
      forLine: _maybe(json['for_line']),
      guess: _maybe(json['guess']),
      household: _maybe(json['household']),
    ),
    _ => throw const FormatException('ReceiptLine'),
  };

  final String raw;
  final String kind;
  final int? qty;
  final int? unitCents;
  final int? weightG;
  final int cents;
  // Stelle in lines, ab 0
  final int? forLine;
  final String? guess;
  final bool? household;

  Map<String, Object?> toJson() => {
    'raw': raw,
    'kind': kind,
    'qty': ?qty,
    'unit_cents': ?unitCents,
    'weight_g': ?weightG,
    'cents': cents,
    'for_line': ?forLine,
    'guess': ?guess,
    'household': ?household,
  };
}

class FlyerReq {
  const FlyerReq({required this.images});

  factory FlyerReq.fromJson(Object? json) => switch (json) {
    {'images': final List<Object?> images} => FlyerReq(images: [for (final one in images) FlyerShot.fromJson(one)]),
    _ => throw const FormatException('FlyerReq'),
  };

  final List<FlyerShot> images;

  Map<String, Object?> toJson() => {
    'images': [for (final shot in images) shot.toJson()],
  };
}

class FlyerShot {
  const FlyerShot({required this.image, required this.part, required this.jpeg});

  factory FlyerShot.fromJson(Object? json) => switch (json) {
    {'image': final int image, 'part': final int part, 'jpeg': final String jpeg} => FlyerShot(
      image: image,
      part: part,
      jpeg: jpeg,
    ),
    _ => throw const FormatException('FlyerShot'),
  };

  final int image;
  final int part;
  final String jpeg;

  Map<String, Object?> toJson() => {'image': image, 'part': part, 'jpeg': jpeg};
}

class FlyerResp {
  const FlyerResp({required this.pages, required this.offers});

  factory FlyerResp.fromJson(Object? json) => switch (json) {
    {'pages': final List<Object?> pages, 'offers': final List<Object?> offers} => FlyerResp(
      pages: [for (final one in pages) FlyerPage.fromJson(one)],
      offers: [for (final one in offers) FlyerRead.fromJson(one)],
    ),
    _ => throw const FormatException('FlyerResp'),
  };

  final List<FlyerPage> pages;
  final List<FlyerRead> offers;

  Map<String, Object?> toJson() => {
    'pages': [for (final page in pages) page.toJson()],
    'offers': [for (final offer in offers) offer.toJson()],
  };
}

class FlyerPage {
  const FlyerPage({required this.image, required this.readable, this.shop, this.from, this.until});

  factory FlyerPage.fromJson(Object? json) => switch (json) {
    {'image': final int image, 'readable': final bool readable} => FlyerPage(
      image: image,
      readable: readable,
      shop: _maybe(json['shop']),
      from: DayMonth.maybe(json['from']),
      until: DayMonth.maybe(json['until']),
    ),
    _ => throw const FormatException('FlyerPage'),
  };

  final int image;
  final bool readable;
  final String? shop;
  final DayMonth? from;
  final DayMonth? until;

  Map<String, Object?> toJson() => {
    'image': image,
    'readable': readable,
    'shop': ?shop,
    'from': ?from?.toJson(),
    'until': ?until?.toJson(),
  };
}

class DayMonth {
  const DayMonth({required this.day, required this.month});

  factory DayMonth.fromJson(Object? json) => switch (json) {
    {'day': final int day, 'month': final int month} => DayMonth(day: day, month: month),
    _ => throw const FormatException('DayMonth'),
  };

  static DayMonth? maybe(Object? json) => json == null ? null : DayMonth.fromJson(json);

  final int day;
  final int month;

  Map<String, Object?> toJson() => {'day': day, 'month': month};
}

enum FlyerPer { pack, kilo, g100, other }

enum FlyerUnit { g, kg, ml, l, piece }

enum FlyerBase { kilo, g100, litre, ml100, piece }

enum FlyerWeekday { monday, tuesday, wednesday, thursday, friday, saturday, sunday }

class FlyerRead {
  const FlyerRead({
    required this.image,
    required this.raw,
    this.brand,
    required this.name,
    this.also,
    this.cents,
    this.cardCents,
    required this.startsAt,
    required this.forPacks,
    required this.minPacks,
    required this.per,
    this.count,
    this.size,
    this.unit,
    this.baseCents,
    this.basePer,
    this.wasCents,
    required this.sure,
    this.from,
    this.until,
    this.fromWeekday,
  });

  factory FlyerRead.fromJson(Object? json) => switch (json) {
    {
      'image': final int image,
      'raw': final String raw,
      'name': final String name,
      'starts_at': final bool startsAt,
      'for_packs': final int forPacks,
      'min_packs': final int minPacks,
      'per': final String per,
      'sure': final bool sure,
    } =>
      FlyerRead(
        image: image,
        raw: raw,
        brand: _maybe(json['brand']),
        name: name,
        also: _maybe(json['also']),
        cents: _maybe(json['cents']),
        cardCents: _maybe(json['card_cents']),
        startsAt: startsAt,
        forPacks: forPacks,
        minPacks: minPacks,
        per: _named(FlyerPer.values, per),
        count: _maybe(json['count']),
        size: _maybe<num>(json['size'])?.toDouble(),
        unit: _maybeNamed(FlyerUnit.values, json['unit']),
        baseCents: _maybe(json['base_cents']),
        basePer: _maybeNamed(FlyerBase.values, json['base_per']),
        wasCents: _maybe(json['was_cents']),
        sure: sure,
        from: DayMonth.maybe(json['from']),
        until: DayMonth.maybe(json['until']),
        fromWeekday: _maybeNamed(FlyerWeekday.values, json['from_weekday']),
      ),
    _ => throw const FormatException('FlyerRead'),
  };

  final int image;
  final String raw;
  final String? brand;
  final String name;
  final String? also;
  final int? cents;
  final int? cardCents;
  final bool startsAt;
  final int forPacks;
  final int minPacks;
  final FlyerPer per;
  final int? count;
  final double? size;
  final FlyerUnit? unit;
  final int? baseCents;
  final FlyerBase? basePer;
  final int? wasCents;
  final bool sure;
  final DayMonth? from;
  final DayMonth? until;
  final FlyerWeekday? fromWeekday;

  Map<String, Object?> toJson() => {
    'image': image,
    'raw': raw,
    'brand': ?brand,
    'name': name,
    'also': ?also,
    'cents': ?cents,
    'card_cents': ?cardCents,
    'starts_at': startsAt,
    'for_packs': forPacks,
    'min_packs': minPacks,
    'per': per.name,
    'count': ?count,
    'size': ?size,
    'unit': ?unit?.name,
    'base_cents': ?baseCents,
    'base_per': ?basePer?.name,
    'was_cents': ?wasCents,
    'sure': sure,
    'from': ?from?.toJson(),
    'until': ?until?.toJson(),
    'from_weekday': ?fromWeekday?.name,
  };
}

T _named<T extends Enum>(List<T> all, String name) => all.asNameMap()[name] ?? (throw FormatException('$T'));

T? _maybeNamed<T extends Enum>(List<T> all, Object? json) => json == null ? null : _named(all, _must<String>(json));

class ImageReq {
  const ImageReq({required this.image});

  factory ImageReq.fromJson(Object? json) => switch (json) {
    {'image': final String image} => ImageReq(image: image),
    _ => throw const FormatException('ImageReq'),
  };

  // JPEG in Base64
  final String image;

  Map<String, Object?> toJson() => {'image': image};
}

// was nicht zu erkennen war, fehlt
class GarmentResp {
  const GarmentResp({this.name, this.part, this.warmth, this.color, this.formal, this.delicate});

  factory GarmentResp.fromJson(Object? json) => switch (json) {
    final Map<String, Object?> seen => GarmentResp(
      name: _maybe(seen['name']),
      part: _maybe(seen['part']),
      warmth: _maybe(seen['warmth']),
      color: _maybe(seen['color']),
      formal: _maybe(seen['formal']),
      delicate: _maybe(seen['delicate']),
    ),
    _ => throw const FormatException('GarmentResp'),
  };

  final String? name;
  final String? part;
  final int? warmth;
  final String? color;
  // 1 sehr entspannt bis 5 sehr schick
  final int? formal;
  final bool? delicate;

  Map<String, Object?> toJson() => {
    'name': ?name,
    'part': ?part,
    'warmth': ?warmth,
    'color': ?color,
    'formal': ?formal,
    'delicate': ?delicate,
  };
}

class CareLabelResp {
  const CareLabelResp({this.care});

  factory CareLabelResp.fromJson(Object? json) => switch (json) {
    final Map<String, Object?> seen => CareLabelResp(care: _maybe(seen['care'])),
    _ => throw const FormatException('CareLabelResp'),
  };

  // null: nicht sicher zu lesen
  final String? care;

  Map<String, Object?> toJson() => {'care': ?care};
}

// was nicht zu lesen war, fehlt
class PackResp {
  const PackResp({
    this.name,
    required this.table,
    this.kcal100,
    this.protein100,
    this.fat100,
    this.carbs100,
    this.packAmount,
    this.packUnit,
    this.pieceG,
    this.pieceWord,
  });

  factory PackResp.fromJson(Object? json) => switch (json) {
    {'table': final bool table} => PackResp(
      name: _maybe(json['name']),
      table: table,
      kcal100: _maybe<num>(json['kcal100'])?.toDouble(),
      protein100: _maybe<num>(json['protein100'])?.toDouble(),
      fat100: _maybe<num>(json['fat100'])?.toDouble(),
      carbs100: _maybe<num>(json['carbs100'])?.toDouble(),
      packAmount: _maybe<num>(json['pack_amount'])?.toDouble(),
      packUnit: _maybe(json['pack_unit']),
      pieceG: _maybe<num>(json['piece_g'])?.toDouble(),
      pieceWord: _maybe(json['piece_word']),
    ),
    _ => throw const FormatException('PackResp'),
  };

  final String? name;
  // false: die Nährwerte sind geschätzt
  final bool table;
  final double? kcal100;
  final double? protein100;
  final double? fat100;
  final double? carbs100;
  final double? packAmount;
  // g oder ml
  final String? packUnit;
  final double? pieceG;
  // Einzahl, etwa „Riegel“
  final String? pieceWord;

  Map<String, Object?> toJson() => {
    'name': ?name,
    'table': table,
    'kcal100': ?kcal100,
    'protein100': ?protein100,
    'fat100': ?fat100,
    'carbs100': ?carbs100,
    'pack_amount': ?packAmount,
    'pack_unit': ?packUnit,
    'piece_g': ?pieceG,
    'piece_word': ?pieceWord,
  };
}

enum PlantMode { identify, trouble }

class PlantReq {
  const PlantReq({required this.image, required this.mode});

  factory PlantReq.fromJson(Object? json) => switch (json) {
    {'image': final String image, 'mode': final String mode} => PlantReq(
      image: image,
      mode: PlantMode.values.asNameMap()[mode] ?? (throw const FormatException('PlantMode')),
    ),
    _ => throw const FormatException('PlantReq'),
  };

  final String image;
  final PlantMode mode;

  Map<String, Object?> toJson() => {'image': image, 'mode': mode.name};
}

class PlantResp {
  const PlantResp({required this.species, required this.checks});

  factory PlantResp.fromJson(Object? json) => switch (json) {
    {'species': final List<Object?> species, 'checks': final List<Object?> checks} => PlantResp(
      species: [for (final one in species) Species.fromJson(one)],
      checks: [for (final one in checks) one is String ? one : throw const FormatException('PlantResp')],
    ),
    _ => throw const FormatException('PlantResp'),
  };

  // bei identify höchstens drei, die wahrscheinlichste zuerst
  final List<Species> species;
  // bei trouble höchstens drei
  final List<String> checks;

  Map<String, Object?> toJson() => {
    'species': [for (final one in species) one.toJson()],
    'checks': checks,
  };
}

class Species {
  const Species({required this.name, this.botanical, this.light, this.water, this.summerDays, this.winterDays});

  factory Species.fromJson(Object? json) => switch (json) {
    {'name': final String name} => Species(
      name: name,
      botanical: _maybe(json['botanical']),
      light: _maybe(json['light']),
      water: _maybe(json['water']),
      summerDays: _maybe(json['summer_days']),
      winterDays: _maybe(json['winter_days']),
    ),
    _ => throw const FormatException('Species'),
  };

  final String name;
  final String? botanical;
  final String? light;
  final String? water;
  final int? summerDays;
  final int? winterDays;

  Map<String, Object?> toJson() => {
    'name': name,
    'botanical': ?botanical,
    'light': ?light,
    'water': ?water,
    'summer_days': ?summerDays,
    'winter_days': ?winterDays,
  };
}

class OutfitsReq {
  const OutfitsReq({required this.pieces, required this.avoid});

  factory OutfitsReq.fromJson(Object? json) => switch (json) {
    {'pieces': final List<Object?> pieces, 'avoid': final List<Object?> avoid} => OutfitsReq(
      pieces: [for (final one in pieces) SentPiece.fromJson(one)],
      avoid: [for (final one in avoid) _numbers(one)],
    ),
    _ => throw const FormatException('OutfitsReq'),
  };

  // 2 bis 40
  final List<SentPiece> pieces;
  // höchstens 50
  final List<List<int>> avoid;

  Map<String, Object?> toJson() => {
    'pieces': [for (final piece in pieces) piece.toJson()],
    'avoid': avoid,
  };
}

class SentPiece {
  const SentPiece({required this.number, required this.part, required this.name, this.color, this.image});

  factory SentPiece.fromJson(Object? json) => switch (json) {
    {'number': final int number, 'part': final String part, 'name': final String name} => SentPiece(
      number: number,
      part: part,
      name: name,
      color: _maybe(json['color']),
      image: _maybe(json['image']),
    ),
    _ => throw const FormatException('Piece'),
  };

  // laufende Nummer in dieser Anfrage, nicht die ID
  final int number;
  final String part;
  final String name;
  final String? color;
  final String? image;

  Map<String, Object?> toJson() => {'number': number, 'part': part, 'name': name, 'color': ?color, 'image': ?image};
}

class OutfitsResp {
  const OutfitsResp({required this.outfits});

  factory OutfitsResp.fromJson(Object? json) => switch (json) {
    {'outfits': final List<Object?> outfits} => OutfitsResp(
      outfits: [
        for (final one in outfits)
          switch (one) {
            {'numbers': final Object? numbers, 'why': final String why} => (
              numbers: _numbers(numbers),
              why: why,
              style: _maybe<int>(one['style']),
            ),
            _ => throw const FormatException('OutfitsResp'),
          },
      ],
    ),
    _ => throw const FormatException('OutfitsResp'),
  };

  // style von 1 bis 10, ein alter Server schickt keine
  final List<({List<int> numbers, String why, int? style})> outfits;

  Map<String, Object?> toJson() => {
    'outfits': [
      for (final (:numbers, :why, :style) in outfits) {'numbers': numbers, 'why': why, 'style': ?style},
    ],
  };
}

class OutfitCheckReq {
  const OutfitCheckReq({required this.pieces, required this.occasion});

  factory OutfitCheckReq.fromJson(Object? json) => switch (json) {
    {'pieces': final List<Object?> pieces, 'occasion': final String occasion} => OutfitCheckReq(
      pieces: [for (final one in pieces) SentPiece.fromJson(one)],
      occasion: occasion,
    ),
    _ => throw const FormatException('OutfitCheckReq'),
  };

  // 2 bis 8
  final List<SentPiece> pieces;
  // home, everyday, office, smart oder sport
  final String occasion;

  Map<String, Object?> toJson() => {
    'pieces': [for (final piece in pieces) piece.toJson()],
    'occasion': occasion,
  };
}

class OutfitCheckResp {
  const OutfitCheckResp({required this.style, required this.why});

  factory OutfitCheckResp.fromJson(Object? json) => switch (json) {
    {'style': final int style, 'why': final String why} => OutfitCheckResp(style: style, why: why),
    _ => throw const FormatException('OutfitCheckResp'),
  };

  final int style;
  final String why;

  Map<String, Object?> toJson() => {'style': style, 'why': why};
}

// ein Datensatz des Paars, sealed ist der Umschlag in Base64
class PairRecord {
  const PairRecord({
    required this.id,
    required this.version,
    required this.seq,
    required this.deleted,
    required this.sealed,
  });

  factory PairRecord.fromJson(Object? json) => switch (json) {
    {
      'id': final String id,
      'version': final int version,
      'seq': final int seq,
      'deleted': final bool deleted,
      'sealed': final String sealed,
    } =>
      PairRecord(id: id, version: version, seq: seq, deleted: deleted, sealed: sealed),
    _ => throw const FormatException('PairRecord'),
  };

  final String id;
  final int version;
  final int seq;
  final bool deleted;
  final String sealed;

  Map<String, Object?> toJson() => {'id': id, 'version': version, 'seq': seq, 'deleted': deleted, 'sealed': sealed};
}

class PairChange {
  const PairChange({required this.id, required this.base, required this.deleted, required this.sealed});

  factory PairChange.fromJson(Object? json) => switch (json) {
    {'id': final String id, 'base': final int base, 'deleted': final bool deleted, 'sealed': final String sealed} =>
      PairChange(id: id, base: base, deleted: deleted, sealed: sealed),
    _ => throw const FormatException('PairChange'),
  };

  final String id;
  // die Fassung, auf der die Änderung beruht
  final int base;
  final bool deleted;
  final String sealed;

  Map<String, Object?> toJson() => {'id': id, 'base': base, 'deleted': deleted, 'sealed': sealed};
}

class PairPushReq {
  const PairPushReq({required this.changes});

  factory PairPushReq.fromJson(Object? json) => switch (json) {
    {'changes': final List<Object?> changes} => PairPushReq(
      changes: [for (final one in changes) PairChange.fromJson(one)],
    ),
    _ => throw const FormatException('PairPushReq'),
  };

  // höchstens 50
  final List<PairChange> changes;

  Map<String, Object?> toJson() => {
    'changes': [for (final change in changes) change.toJson()],
  };
}

enum PairStatus { ok, conflict, full, invalid }

class PairResult {
  const PairResult({required this.id, required this.status, this.version, this.current});

  factory PairResult.fromJson(Object? json) => switch (json) {
    {'id': final String id, 'status': final String status} => PairResult(
      id: id,
      status: PairStatus.values.asNameMap()[status] ?? (throw const FormatException('PairStatus')),
      version: _maybe(json['version']),
      current: json['current'] == null ? null : PairRecord.fromJson(json['current']),
    ),
    _ => throw const FormatException('PairResult'),
  };

  final String id;
  final PairStatus status;
  // bei ok
  final int? version;
  // bei conflict
  final PairRecord? current;

  Map<String, Object?> toJson() => {
    'id': id,
    'status': status.name,
    'version': ?version,
    'current': ?current?.toJson(),
  };
}

class PairPushResp {
  const PairPushResp({required this.results});

  factory PairPushResp.fromJson(Object? json) => switch (json) {
    {'results': final List<Object?> results} => PairPushResp(
      results: [for (final one in results) PairResult.fromJson(one)],
    ),
    _ => throw const FormatException('PairPushResp'),
  };

  final List<PairResult> results;

  Map<String, Object?> toJson() => {
    'results': [for (final one in results) one.toJson()],
  };
}

class PairPullResp {
  const PairPullResp({required this.cursor, required this.more, required this.joined, required this.records});

  factory PairPullResp.fromJson(Object? json) => switch (json) {
    {
      'cursor': final int cursor,
      'more': final bool more,
      'joined': final bool joined,
      'records': final List<Object?> records,
    } =>
      PairPullResp(
        cursor: cursor,
        more: more,
        joined: joined,
        records: [for (final one in records) PairRecord.fromJson(one)],
      ),
    _ => throw const FormatException('PairPullResp'),
  };

  final int cursor;
  final bool more;
  // ob der zweite Platz belegt ist
  final bool joined;
  final List<PairRecord> records;

  Map<String, Object?> toJson() => {
    'cursor': cursor,
    'more': more,
    'joined': joined,
    'records': [for (final record in records) record.toJson()],
  };
}

List<int> _numbers(Object? json) => [for (final one in _must<List<Object?>>(json)) _must(one)];

class ErrorResp {
  const ErrorResp({required this.error, this.retryAfter});

  factory ErrorResp.fromJson(Object? json) => switch (json) {
    // was nicht wie ein Code aussieht, könnte etwas aus der Anfrage wiederholen und stünde dann im Log
    {'error': final String error} when _codeLook.hasMatch(error) => ErrorResp(
      error: error,
      retryAfter: switch (json['retry_after']) {
        final int seconds => seconds,
        _ => null,
      },
    ),
    _ => throw const FormatException('ErrorResp'),
  };

  final String error;
  // Sekunden
  final int? retryAfter;

  Map<String, Object?> toJson() => {'error': error, 'retry_after': ?retryAfter};
}

final _codeLook = RegExp(r'^[a-z][a-z_]{1,39}$');

T _must<T>(Object? field) => field is T ? field : throw const FormatException('Feld passt nicht');

T? _maybe<T>(Object? field) => field is T? ? field : throw const FormatException('Feld passt nicht');

// eine Seite pull hat bis 4 MiB Umschläge, in Base64 ein Drittel mehr
const _maxReply = 8 << 20;

// jeder Aufruf wirft ApiError oder Offline, sonst nichts
class ApiClient {
  ApiClient(
    this._base, {
    this._client = http.Client.new,
    this._within = const Duration(seconds: 20),
    this._syncWithin = const Duration(seconds: 60),
    this._aiWithin = const Duration(seconds: 75),
    this._longAiWithin = const Duration(seconds: 135),
  });

  final Uri _base;
  final http.Client Function() _client;
  // für die ganze Anfrage, nicht je Schritt
  final Duration _within;
  // bis 2 MiB hinauf oder 6 MiB herunter, auch über eine schlechte Verbindung
  final Duration _syncWithin;
  // der Server gibt der KI 60 Sekunden
  final Duration _aiWithin;
  // und 120 für einen Kassenbon, einen Prospekt oder bis zu 40 Fotos
  final Duration _longAiWithin;

  Future<SessionResp> login(LoginReq req) => _ask('POST', 'v1/login', SessionResp.fromJson, body: req.toJson());

  Future<Tokens> refresh(String refreshToken) =>
      _ask('POST', 'v1/refresh', Tokens.fromJson, body: RefreshReq(refreshToken: refreshToken).toJson());

  Future<void> logout(String access) => _ask('POST', 'v1/logout', null, access: access);

  Future<void> putKeyCheck(String access, String keyCheck) => _ask(
    'PUT',
    'v1/key_check',
    null,
    access: access,
    body: KeyCheckReq(keyCheck: keyCheck).toJson(),
  );

  Future<PasskeyTask> passkeyNew(String access) => _ask('POST', 'v1/passkey/new', PasskeyTask.fromJson, access: access);

  Future<void> passkeySave(String access, PasskeyAnswer proof) =>
      _ask('POST', 'v1/passkey/save', null, access: access, body: proof.toJson());

  Future<PasskeyTask> passkeyAsk() => _ask('POST', 'v1/passkey/ask', PasskeyTask.fromJson);

  Future<PasskeySessionResp> passkeyLogin(PasskeyAnswer proof) =>
      _ask('POST', 'v1/passkey/login', PasskeySessionResp.fromJson, body: proof.toJson());

  Future<PushResp> push(String access, PushReq req) =>
      _ask('POST', 'v1/sync/push', PushResp.fromJson, access: access, body: req.toJson(), within: _syncWithin);

  Future<PullResp> pull(String access, PullReq req) =>
      _ask('POST', 'v1/sync/pull', PullResp.fromJson, access: access, body: req.toJson(), within: _syncWithin);

  Future<ClaimResp> claim(String access, ClaimReq req) =>
      _ask('POST', 'v1/sync/claim', ClaimResp.fromJson, access: access, body: req.toJson());

  // die Hashes sind SHA-256 in Base64, mark ist die Marke dieses Handys
  Future<void> pairNew(String access, {required String markHash}) =>
      _ask('POST', 'v1/pair/new', null, access: access, body: {'token_hash': markHash});

  Future<void> pairInvite(String mark, {required String secretHash}) =>
      _ask('POST', 'v1/pair/invite', null, access: mark, body: {'secret_hash': secretHash});

  Future<void> pairJoin({required String secret, required String markHash}) =>
      _ask('POST', 'v1/pair/join', null, body: {'secret': secret, 'token_hash': markHash});

  Future<PairPushResp> pairPush(String mark, PairPushReq req) =>
      _ask('POST', 'v1/pair/push', PairPushResp.fromJson, access: mark, body: req.toJson());

  Future<PairPullResp> pairPull(String mark, int cursor) =>
      _ask('POST', 'v1/pair/pull', PairPullResp.fromJson, access: mark, body: {'cursor': cursor});

  Future<void> pairLeave(String mark) => _ask('POST', 'v1/pair/leave', null, access: mark);

  // stop bricht ab, auch mitten im Hochladen; das ist dann Offline
  Future<MealResp> meal(String access, MealReq req, {Future<void>? stop}) =>
      _ask('POST', 'v1/ai/meal', MealResp.fromJson, access: access, body: req.toJson(), within: _aiWithin, stop: stop);

  Future<RecipeResp> recipe(String access, RecipeReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/recipe',
    RecipeResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _aiWithin,
    stop: stop,
  );

  Future<ReceiptResp> receipt(String access, ReceiptReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/receipt',
    ReceiptResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _longAiWithin,
    stop: stop,
  );

  // Fotos wie beim Bon, ein bis drei
  Future<FridgeResp> fridge(String access, ReceiptReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/fridge',
    FridgeResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _longAiWithin,
    stop: stop,
  );

  Future<DishesResp> dishes(String access, DishesReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/dishes',
    DishesResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _longAiWithin,
    stop: stop,
  );

  Future<FlyerResp> flyer(String access, FlyerReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/flyer',
    FlyerResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _longAiWithin,
    stop: stop,
  );

  Future<GarmentResp> garment(String access, ImageReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/garment',
    GarmentResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _aiWithin,
    stop: stop,
  );

  Future<CareLabelResp> careLabel(String access, ImageReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/care-label',
    CareLabelResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _aiWithin,
    stop: stop,
  );

  Future<PackResp> pack(String access, ImageReq req, {Future<void>? stop}) =>
      _ask('POST', 'v1/ai/pack', PackResp.fromJson, access: access, body: req.toJson(), within: _aiWithin, stop: stop);

  Future<PlantResp> plant(String access, PlantReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/plant',
    PlantResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _aiWithin,
    stop: stop,
  );

  Future<OutfitsResp> outfits(String access, OutfitsReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/outfits',
    OutfitsResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _longAiWithin,
    stop: stop,
  );

  Future<OutfitCheckResp> outfitCheck(String access, OutfitCheckReq req, {Future<void>? stop}) => _ask(
    'POST',
    'v1/ai/outfit-check',
    OutfitCheckResp.fromJson,
    access: access,
    body: req.toJson(),
    within: _longAiWithin,
    stop: stop,
  );

  // ohne read zählt nur, dass es geklappt hat
  Future<T> _ask<T>(
    String method,
    String path,
    T Function(Object? json)? read, {
    String? access,
    Map<String, Object?>? body,
    Duration? within,
    Future<void>? stop,
  }) async {
    final request = http.AbortableRequest(method, _base.resolve(path), abortTrigger: stop)..followRedirects = false;
    if (access != null) request.headers['Authorization'] = 'Bearer $access';
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.bodyBytes = utf8.encode(jsonEncode(body));
    }
    final web = _client();
    try {
      final (reply, bytes) = await _load(web, request).timeout(within ?? _within);
      if (reply.statusCode < 200 || reply.statusCode >= 300) throw _refusal(reply, bytes);
      return read == null ? null as T : read(jsonDecode(utf8.decode(bytes)));
    } on FormatException {
      throw const ApiError(ApiError.garbled);
    } on TimeoutException {
      throw const NoAnswer();
    } on HandshakeException catch (e) {
      throw '$e'.contains('CERTIFICATE_VERIFY_FAILED') ? const Untrusted() : const Offline();
    } on IOException {
      throw const Offline();
    } on http.ClientException {
      throw const Offline();
    } finally {
      // bricht auch ab, was nach der Zeitgrenze noch käme
      web.close();
    }
  }
}

Future<(http.StreamedResponse, List<int>)> _load(http.Client web, http.Request request) async {
  final reply = await web.send(request);
  final bytes = BytesBuilder(copy: false);
  await for (final piece in reply.stream) {
    bytes.add(piece);
    if (bytes.length > _maxReply) throw const ApiError(ApiError.garbled);
  }
  return (reply, bytes.takeBytes());
}

ApiError _refusal(http.StreamedResponse reply, List<int> bytes) {
  ErrorResp? told;
  try {
    told = ErrorResp.fromJson(jsonDecode(utf8.decode(bytes)));
  } on FormatException {
    // dann hat ein Server davor geantwortet, etwa der Proxy
  }
  final code = switch (reply.statusCode) {
    _ when told != null => told.error,
    HttpStatus.requestEntityTooLarge => 'too_large',
    HttpStatus.tooManyRequests => 'too_many',
    >= HttpStatus.internalServerError => 'internal',
    _ => ApiError.garbled,
  };
  final seconds = told?.retryAfter ?? int.tryParse(reply.headers['retry-after'] ?? '');
  return ApiError(
    code,
    seconds == null || seconds < 0 ? null : Duration(seconds: seconds),
    _dateOf(reply.headers['date']),
  );
}

DateTime? _dateOf(String? header) {
  if (header == null) return null;
  try {
    return HttpDate.parse(header);
  } on HttpException {
    return null;
  }
}
