import 'dart:convert';

import 'package:flutter/services.dart';

import '../src/rust/api/remind.dart';

typedef PingText = ({String title, String body, String? more});

class PingTexts {
  PingTexts(this._kinds, this._more);

  factory PingTexts.parse(String json) {
    final all = jsonDecode(json) as Map<String, dynamic>;
    return PingTexts({
      for (final kind in PingKind.values)
        kind: [
          for (final t in (all[kind.name] as List).cast<Map<String, dynamic>>())
            (title: t['title'] as String, body: t['body'] as String),
        ],
    }, all['more'] as String);
  }

  final Map<PingKind, List<({String title, String body})>> _kinds;
  final String _more;

  static Future<PingTexts> load() async => PingTexts.parse(await rootBundle.loadString('assets/reminders/de.json'));

  // id ist App-Tag × 1000 + n, so wechselt die Variante von Tag zu Tag und innerhalb des Tages
  PingText of(Ping ping) {
    final variants = _kinds[ping.kind]!;
    final pick = variants[(ping.id ~/ 1000 + ping.id % 1000) % variants.length];
    return (
      title: pick.title,
      body: pick.body,
      more: ping.count > 1 ? _more.replaceAll('{n}', '${ping.count - 1}') : null,
    );
  }
}
