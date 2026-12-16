import 'package:couple_photo_prototype/pages/viewer/flip_gesture.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Duration ms(int n) => Duration(milliseconds: n);
  test('a late reversal replaces initial momentum and a hold clears it', () {
    final drag = FlipGesture()
      ..begin(ms(0), 320)
      ..sample(ms(30), 80)
      ..sample(ms(50), 110);
    expect(drag.velocity(ms(55)), 1500);
    expect(FlipGesture.target(.76, false, drag.velocity(ms(55)), 320), false);
    expect(drag.velocity(ms(130)), 0);
    expect(FlipGesture.target(.76, false, 0, 320), true);
    drag.sample(ms(140), 112);
    expect(drag.velocity(ms(142)), 0);
  });
  test(
    'drag has direct middle travel, approach resistance and immediate reversal',
    () {
      expect(FlipGesture.drag(.25, .25), .5);
      final edge = FlipGesture.drag(.92, .12);
      expect(edge, inExclusiveRange(.92, 1));
      expect(FlipGesture.drag(edge, -.01), closeTo(edge - .01, 1e-8));
      expect(FlipGesture.drag(.62, 0), .62);
      expect(FlipGesture.travel(300), 114);
    },
  );
  test('settlement remains bounded, crosses once and reaches 1% by 240ms', () {
    for (final start in [.01, .31, .49, .51, .88, .99]) {
      for (final end in [0.0, 1.0]) {
        for (final v in [-6.0, 0.0, 6.0]) {
          final sim = FlipGesture.settle(start, end, v);
          int crossings = 0;
          bool back = start >= .5;
          for (var i = 0; i <= 60; i++) {
            final p = sim.x(i / 120);
            expect(p, inInclusiveRange(0, 1));
            if ((p >= .5) != back) crossings++;
            back = p >= .5;
          }
          expect(crossings, lessThanOrEqualTo(1));
          expect((sim.x(.24) - end).abs(), lessThan(.01));
        }
      }
    }
  });
}
