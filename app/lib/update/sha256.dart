import 'dart:typed_data';

const _k = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, //
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, //
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, //
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, //
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, //
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, //
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, //
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2, //
];

// stückweise beim Laden; dart:io bringt keine mit, und der Update-Teil soll ohne Rust auskommen
class Sha256 {
  final _h = Uint32List.fromList(const [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19, //
  ]);
  final _w = Uint32List(64);
  final _block = Uint8List(64);
  var _fill = 0;
  var _total = 0;

  void add(List<int> bytes) {
    _total += bytes.length;
    for (final b in bytes) {
      _block[_fill++] = b;
      if (_fill == 64) _mix();
    }
  }

  String close() {
    final bits = _total * 8;
    add(const [0x80]);
    while (_fill != 56) {
      add(const [0]);
    }
    add([for (var shift = 56; shift >= 0; shift -= 8) bits >> shift & 0xff]);
    return [for (final word in _h) word.toRadixString(16).padLeft(8, '0')].join();
  }

  static int _rot(int x, int n) => (x >>> n | x << (32 - n)) & 0xffffffff;

  void _mix() {
    _fill = 0;
    for (var i = 0; i < 16; i++) {
      final at = i * 4;
      _w[i] = _block[at] << 24 | _block[at + 1] << 16 | _block[at + 2] << 8 | _block[at + 3];
    }
    for (var i = 16; i < 64; i++) {
      final x = _w[i - 15], y = _w[i - 2];
      _w[i] = _w[i - 16] + (_rot(x, 7) ^ _rot(x, 18) ^ x >>> 3) + _w[i - 7] + (_rot(y, 17) ^ _rot(y, 19) ^ y >>> 10);
    }
    var a = _h[0], b = _h[1], c = _h[2], d = _h[3], e = _h[4], f = _h[5], g = _h[6], h = _h[7];
    for (var i = 0; i < 64; i++) {
      final t1 = h + (_rot(e, 6) ^ _rot(e, 11) ^ _rot(e, 25)) + (e & f ^ ~e & g) + _k[i] + _w[i];
      final t2 = (_rot(a, 2) ^ _rot(a, 13) ^ _rot(a, 22)) + (a & b ^ a & c ^ b & c);
      h = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    _h[0] += a;
    _h[1] += b;
    _h[2] += c;
    _h[3] += d;
    _h[4] += e;
    _h[5] += f;
    _h[6] += g;
    _h[7] += h;
  }
}
