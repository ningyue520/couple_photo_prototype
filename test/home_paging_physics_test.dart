import 'package:couple_photo_prototype/pages/home/home_paging_physics.dart';
import 'package:couple_photo_prototype/widgets/bounded_page_keep_alive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const physics = HomePagingPhysics();

  testWidgets(
    'warm neighbors once, reuse during drags and evict distant pages',
    (tester) async {
      final controller = PageController(initialPage: 1);
      addTearDown(controller.dispose);
      final built = <int>[];
      await tester.pumpWidget(
        MaterialApp(
          home: HomePageWindow(
            controller: controller,
            physics: physics,
            itemCount: 8,
            itemBuilder: (_, index) {
              built.add(index);
              return SizedBox.expand(key: ValueKey<int>(index));
            },
            onPageChanged: (_) {},
          ),
        ),
      );
      expect(built, [1]);
      Future<void> idle() async {
        await tester.pump(const Duration(milliseconds: 220));
        await tester.pump();
        await tester.pump();
      }

      await idle();
      expect(built, unorderedEquals([0, 1, 2]));
      final gesture = await tester.startGesture(const Offset(500, 230));
      await gesture.moveBy(const Offset(-50, 0));
      await gesture.moveBy(const Offset(-110, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(built, hasLength(3));
      await gesture.up();
      await tester.pumpAndSettle();
      controller.jumpToPage(5);
      await tester.pump();
      await idle();
      for (var index = 0; index < 8; index++) {
        final page = find.byKey(ValueKey<int>(index), skipOffstage: false);
        expect(page, (index - 5).abs() <= 1 ? findsOneWidget : findsNothing);
      }
      expect(controller.page, 5);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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

  test('album glide preserves momentum and settles without overshoot', () {
    const album = HomePagingPhysics(albumGlide: true);
    for (final (start, velocity, target) in [
      (220.0, 0.0, 390.0),
      (100.0, 900.0, 390.0),
      (680.0, -900.0, 390.0),
      (215.0, -1800.0, 0.0),
    ]) {
      final motion = album.createBallisticSimulation(
        position(start),
        velocity,
      )!;
      expect(motion.dx(0), closeTo(velocity, 0.001));
      expect(motion.isDone(0.18), isFalse);
      var previous = start;
      for (var ms = 8; ms <= 360; ms += 8) {
        final current = motion.x(ms / 1000);
        expect(
          (current - previous) * (target - start),
          greaterThanOrEqualTo(0),
        );
        expect(
          (target - current).abs(),
          lessThanOrEqualTo((target - previous).abs()),
        );
        previous = current;
      }
      expect(motion.isDone(0.36), isTrue);
      expect(motion.x(0.36), target);
      expect(motion.dx(0.36), 0);
    }
    final near = album.createBallisticSimulation(position(320), 0)!;
    expect(near.isDone(0.16), isTrue);
  });

  test('outer edges bounce back without changing pages', () {
    for (final (start, target) in [(-24.0, 0.0), (804.0, 780.0)]) {
      final bounce = physics.createBallisticSimulation(position(start), 0)!;
      expect(bounce.x(2), closeTo(target, 0.01));
    }
  });
}
