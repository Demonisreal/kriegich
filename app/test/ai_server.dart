import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'fakes.dart';

const place = 'GPS 1.2345 2.3456';
const taken = '2026:12:23 18:04:11';
// ein echtes Foto, hochkant gedreht, mit Ort und Zeit in den Metadaten
final photo = () {
  final jpeg = File('../crates/vision/tests/img/exif_6.jpg').readAsBytesSync();
  final note = ascii.encode('Exif\x00\x00$place $taken');
  return Uint8List.fromList([...jpeg.take(2), 0xff, 0xe1, 0, note.length + 2, ...note, ...jpeg.skip(2)]);
}();

class PhotoLens extends FakeLens {
  @override
  Future<Uint8List> shoot() async {
    await super.shoot();
    return photo;
  }
}

// so viel vom eigenen Server, wie ein Foto braucht
class AiServer {
  final asked = <http.Request>[];
  FutureOr<http.Response> Function() answer = () => http.Response('', 500);
  // die Antwort auf /v1/refresh
  http.Response Function()? refused;
  var turns = 0;

  void says(Map<String, Object?> json, [int status = 200]) => answer = () => reply(json, status);

  static http.Response reply(Map<String, Object?> json, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(json)), status);

  Future<http.Response> call(http.Request request) async {
    if (request.url.path == '/v1/refresh') {
      if (refused case final refused?) return refused();
      turns++;
      return reply({'access_token': 'a$turns', 'access_expires_in': 900, 'refresh_token': 'r$turns'});
    }
    asked.add(request);
    return answer();
  }

  Map<String, Object?> get body => jsonDecode(asked.last.body) as Map<String, Object?>;
}
