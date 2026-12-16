import 'package:couple_photo_prototype/services/motion_loop_governor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('50 rapid changes only prepare the final settled photo', (
    tester,
  ) async {
    final governor = MotionLoopGovernor();
    final started = <int>[];
    for (var i = 0; i < 50; i++) {
      governor.afterRest(() => started.add(i));
      await tester.pump(const Duration(milliseconds: 60));
    }
    await tester.pump(const Duration(milliseconds: 289));
    expect(started, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(started, [49]);
    governor.afterRest(() => started.add(50));
    governor.cancel();
    await tester.pump(const Duration(seconds: 1));
    expect(started, [49]);
  });

  testWidgets(
    'preview, three short rounds and idle ceiling have distinct deadlines',
    (tester) async {
      final governor = MotionLoopGovernor();
      var stops = 0;
      for (final (loop, length, end) in [
        (false, 3000, 1200),
        (true, 800, 2400),
        (true, 2200, 5000),
        (true, 0, 5000),
      ]) {
        stops = 0;
        governor.limit(looping: loop, durationMs: length, stop: () => stops++);
        await tester.pump(Duration(milliseconds: end - 1));
        expect(stops, 0);
        governor.touch();
        if (loop) {
          await tester.pump(Duration(milliseconds: end - 1));
          expect(stops, 0);
        }
        await tester.pump(const Duration(milliseconds: 1));
        expect(stops, 1);
      }
      governor.limit(looping: true, durationMs: 900, stop: () => stops++);
      governor.cancel();
      governor.touch();
      await tester.pump(const Duration(seconds: 6));
      expect(stops, 1);
    },
  );
}
