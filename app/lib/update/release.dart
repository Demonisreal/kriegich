import 'dart:convert';

class Release {
  const Release({
    required this.code,
    required this.name,
    required this.file,
    required this.size,
    required this.sha256,
    this.news = const [],
  });

  final int code;
  final String name;
  final String file;
  final int size;
  final String sha256;
  final List<String> news;

  int get mb => (size / (1 << 20)).ceil();
}

const maxStand = 64 << 10;
const _maxApk = 300 << 20;

// wirft FormatException, wenn etwas nicht genau so ist, wie es sein soll
Release readStand(List<int> bytes) {
  if (bytes.length > maxStand) throw const FormatException('stand.json ist zu groß');
  final stand = jsonDecode(utf8.decode(bytes));
  if (stand
      case {
        'code': final int code,
        'name': final String name,
        'file': final String file,
        'size': final int size,
        'sha256': final String sha,
      }
      when code > 0 &&
          RegExp(r'^\d{1,4}(\.\d{1,9}){1,3}$').hasMatch(name) &&
          file == 'schritt-$code.apk' &&
          size > 0 &&
          size <= _maxApk &&
          RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha)) {
    return Release(
      code: code,
      name: name,
      file: file,
      size: size,
      sha256: sha.toLowerCase(),
      news: _news((stand as Map<String, Object?>)['news']),
    );
  }
  throw const FormatException('stand.json passt nicht');
}

// an zu langen Neuigkeiten soll kein Update scheitern, darum kürzen statt ablehnen
List<String> _news(Object? raw) => [
  if (raw is List)
    for (final line in raw.whereType<String>().map((l) => l.trim()).where((l) => l.isNotEmpty).take(10))
      line.runes.length > 200 ? '${String.fromCharCodes(line.runes.take(199))}…' : line,
];
