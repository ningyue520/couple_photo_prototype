import 'package:couple_photo_prototype/pages/home/home_paging_physics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const physics = HomePagingPhysics();
  FixedScrollMetrics position(double pixels) => FixedScrollMetrics(
    minScrollExtent: 0,
    maxScrollExtent: 780,
    pixels: pixels,
    viewportDimension: 390,
    axisDirection: AxisDirection.right,
    devicePixelRatio: 3,
  );

  test('settles monotonically after drags, reversals and fast flicks', () {
    for (final (start, velocity, target) in [
      (80.0, 0.0, 0.0),
      (310.0, 0.0, 390.0),
      (320.0, -900.0, 0.0),
      (470.0, 900.0, 780.0),
      (395.0, -6000.0, 390.0),
      (772.0, 6000.0, 780.0),
    ]) {
      final motion = physics.createBallisticSimulation(
        position(start),
        velocity,
      )!;
      expect(motion.x(0), start);
      if (velocity.abs() <= 900) {
        expect(motion.dx(0), closeTo(velocity, 0.001));
      }
      var previous = start;
      for (var ms = 8; ms <= 184; ms += 8) {
        final current = motion.x(ms / 1000);
        expect(
          (target - current).abs(),
          lessThanOrEqualTo((target - previous).abs()),
        );
        expect(
          (current - previous) * (target - start),
          greaterThanOrEqualTo(0),
        );
        previous = current;
      }
      expect(motion.isDone(0.18), isTrue);
      expect(motion.x(0.18), target);
      expect(motion.dx(0.18), 0);
    }
  });

  test('outer edges bounce back without changing pages', () {
    for (final (start, target) in [(-24.0, 0.0), (804.0, 780.0)]) {
      final bounce = physics.createBallisticSimulation(position(start), 0)!;
      expect(bounce.x(2), closeTo(target, 0.01));
    }
  });
}
