import 'dart:math';
import 'package:flutter_hbb/models/mac_wheel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('preserves signed line and pixel amounts on both axes', () {
    final wheel = MacWheel();
    for (final n in [1, 3, 6]) {
      expect(wheel.add(-n.toDouble(), n.toDouble(), precise: false),
          Point(-n, n));
    }
    for (final n in [2, 12, 48]) {
      expect(wheel.add(n.toDouble(), -n.toDouble(), precise: true),
          Point(n, -n));
    }
  });

  test('accumulates fractional motion without leaking across units or focus', () {
    final wheel = MacWheel();
    expect(wheel.add(0.5, -0.5, precise: true), const Point(0, 0));
    expect(wheel.add(0.5, -0.5, precise: true), const Point(1, -1));
    wheel.add(0, 0.75, precise: true);
    expect(wheel.add(0, 0.5, precise: false).y, 0);
    wheel.reset();
    expect(wheel.add(0, 0.5, precise: false).y, 0);
  });

  test('bounds an extreme event without replaying excess on the next one', () {
    final wheel = MacWheel();
    expect(wheel.add(-9999, 9999, precise: false), const Point(-120, 120));
    expect(wheel.add(0, 1, precise: false), const Point(0, 1));
    expect(wheel.add(9999, -9999, precise: true), const Point(2048, -2048));
  });
}
