import 'dart:math' as math;

class Dice {
  Dice(int seed) {
    _state[0] = 19650218;
    for (var i = 1; i < _n; i++) {
      _state[i] = (1812433253 * (_state[i - 1] ^ (_state[i - 1] >> 30)) + i) & _word;
    }
    var i = 1;
    void next() {
      if (++i < _n) return;
      _state[0] = _state[_n - 1];
      i = 1;
    }

    for (var k = 0; k < _n; k++) {
      _state[i] = ((_state[i] ^ ((_state[i - 1] ^ (_state[i - 1] >> 30)) * 1664525)) + seed) & _word;
      next();
    }
    for (var k = 1; k < _n; k++) {
      _state[i] = ((_state[i] ^ ((_state[i - 1] ^ (_state[i - 1] >> 30)) * 1566083941)) - i) & _word;
      next();
    }
    _state[0] = 0x80000000;
  }

  static const _n = 624;
  static const _word = 0xFFFFFFFF;

  final _state = List.filled(_n, 0);
  var _at = _n;
  double? _spare;

  int _bits(int count) {
    if (_at == _n) {
      for (var i = 0; i < _n; i++) {
        final y = (_state[i] & 0x80000000) | (_state[(i + 1) % _n] & 0x7FFFFFFF);
        _state[i] = _state[(i + 397) % _n] ^ (y >> 1) ^ (y.isOdd ? 0x9908B0DF : 0);
      }
      _at = 0;
    }
    var y = _state[_at++];
    y ^= y >> 11;
    y ^= (y << 7) & 0x9D2C5680;
    y ^= (y << 15) & 0xEFC60000;
    y ^= y >> 18;
    return y >> (32 - count);
  }

  double roll() {
    final high = _bits(27);
    return (high * 67108864 + _bits(26)) / 9007199254740992;
  }

  double from(double a, double b) => a + (b - a) * roll();

  int below(int n) {
    int got;
    do {
      got = _bits(n.bitLength);
    } while (got >= n);
    return got;
  }

  T pick<T>(List<T> of) => of[below(of.length)];

  double around(double middle, double spread) {
    var z = _spare;
    _spare = null;
    if (z == null) {
      final turn = roll() * 2 * math.pi;
      final far = math.sqrt(-2 * math.log(1 - roll()));
      z = math.cos(turn) * far;
      _spare = math.sin(turn) * far;
    }
    return middle + z * spread;
  }
}
