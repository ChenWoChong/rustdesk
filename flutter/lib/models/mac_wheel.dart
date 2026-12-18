import 'dart:math' show Point;

/// The wire carries integer units. Accumulate sub-unit motion separately
/// from a new wheel gesture in a different unit.
class MacWheel {
  double _x = 0, _y = 0;
  bool _precise = false;

  void reset() {
    _x = _y = 0;
  }

  Point<int> add(double x, double y, {required bool precise}) {
    if (_precise != precise) reset();
    _precise = precise;
    final limit = precise ? 2048 : 120;
    _x += x.clamp(-limit, limit);
    _y += y.clamp(-limit, limit);
    final delta = Point(_x.truncate(), _y.truncate());
    _x -= delta.x;
    _y -= delta.y;
    return delta;
  }
}
