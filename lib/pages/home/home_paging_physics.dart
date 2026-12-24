import 'package:material_ui/material_ui.dart';

/// Keep home page settling independent of the nested vertical lists.
class HomePagingPhysics extends BouncingScrollPhysics {
  const HomePagingPhysics({super.parent});

  @override
  HomePagingPhysics applyTo(ScrollPhysics? ancestor) =>
      HomePagingPhysics(parent: buildParent(ancestor));

  // PageView blocks child hits until the spring finishes. Critical damping
  // shortens the tail without letting taps through a moving page.
  static final _settle = SpringDescription.withDurationAndBounce(
    duration: const Duration(milliseconds: 110),
  );

  @override
  SpringDescription get spring => _settle;
}
