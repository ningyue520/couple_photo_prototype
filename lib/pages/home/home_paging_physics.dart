import 'package:material_ui/material_ui.dart';

/// Full-width home pages use this in place of PageView's spring snap.
class HomePagingPhysics extends PageScrollPhysics {
  const HomePagingPhysics({
    this.albumGlide = false,
    super.parent = const BouncingScrollPhysics(),
  });

  final bool albumGlide;

  @override
  bool shouldUpdate(covariant HomePagingPhysics old) =>
      albumGlide != old.albumGlide || super.shouldUpdate(old);

  @override
  HomePagingPhysics applyTo(ScrollPhysics? ancestor) =>
      HomePagingPhysics(albumGlide: albumGlide, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final width = position.viewportDimension;
    if (width <= 0) return null;
    final start = position.pixels;
    if (position.outOfRange ||
        (start == position.minScrollExtent && velocity <= 0) ||
        (start == position.maxScrollExtent && velocity >= 0)) {
      return super.createBallisticSimulation(position, velocity);
    }

    // Match PageScrollPhysics' destination, including reverse flicks.
    final bias = velocity.abs() > toleranceFor(position).velocity
        ? velocity.sign * 0.5
        : 0.0;
    final target = ((start / width + bias).round() * width).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    final distance = target - start;
    if (distance == 0) return null;
    final remaining = distance.abs() / width;
    // A nearly complete drag should hand off to vertical scrolling promptly.
    // Give longer flights a gradual finish without changing the destination.
    final duration = albumGlide
        ? 0.16 +
              0.18 *
                  Curves.easeOutCubic.transform(
                    ((remaining - 0.24) / 0.60).clamp(0.0, 1.0),
                  )
        : 0.15 + 0.03 * remaining;
    return _PageSettle(start, distance, duration, velocity);
  }
}

/// Cubic Hermite interpolation with zero arrival velocity. Limiting the
/// starting tangent to three times average speed prevents overshoot.
class _PageSettle extends Simulation {
  _PageSettle(this.start, this.distance, this.duration, double velocity)
    : tangent = (velocity * duration / distance).clamp(0.0, 3.0);

  final double start;
  final double distance;
  final double duration;
  final double tangent;

  @override
  double x(double time) {
    final t = (time / duration).clamp(0.0, 1.0);
    final progress = t * t * (3 - 2 * t) + tangent * t * (1 - t) * (1 - t);
    return start + distance * progress;
  }

  @override
  double dx(double time) {
    final t = (time / duration).clamp(0.0, 1.0);
    return distance / duration * (1 - t) * (6 * t + tangent * (1 - 3 * t));
  }

  @override
  bool isDone(double time) => time >= duration;
}
