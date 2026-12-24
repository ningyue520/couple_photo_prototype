import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Warm the two immediate neighbors after settling. A permanent viewport
/// cache would build the next page on the last frame of every swipe.
class HomePageWindow extends StatefulWidget {
  const HomePageWindow({
    super.key,
    required this.controller,
    required this.physics,
    required this.itemCount,
    required this.itemBuilder,
    required this.onPageChanged,
    this.pagerKey,
  });

  final PageController controller;
  final ScrollPhysics physics;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ValueChanged<int> onPageChanged;
  final Key? pagerKey;

  @override
  State<HomePageWindow> createState() => _HomePageWindowState();
}

class _HomePageWindowState extends State<HomePageWindow> {
  final _retained = ValueNotifier<int?>(null);
  Timer? _timer;
  bool _warming = false;
  late SliverChildBuilderDelegate _pages;

  @override
  void initState() {
    super.initState();
    _updatePages();
    _schedule();
  }

  @override
  void didUpdateWidget(HomePageWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _updatePages();
    if (oldWidget.itemCount != widget.itemCount ||
        oldWidget.controller != widget.controller) {
      _schedule();
    }
  }

  void _updatePages() {
    _pages = SliverChildBuilderDelegate(
      (context, index) => _RetainedPage(
        index: index,
        retained: _retained,
        child: widget.itemBuilder(context, index),
      ),
      childCount: widget.itemCount,
    );
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 200), () {
      final controller = widget.controller;
      if (controller.positions.length != 1 ||
          !controller.position.haveDimensions ||
          controller.position.isScrollingNotifier.value ||
          widget.itemCount < 2) {
        return;
      }
      final page = controller.page!.round();
      _retained.value = page;
      setState(() => _warming = true);
      // Reuse the delegate when restoring the normal zero-cache viewport.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _warming = false);
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _retained.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollNotification>(
      onNotification: (event) {
        if (event.depth == 0 || event.metrics.axis == Axis.vertical) {
          if (event is ScrollStartNotification) _timer?.cancel();
          if (event is ScrollEndNotification &&
              (event.depth == 0 ||
                  _retained.value == null ||
                  widget.controller.positions.length == 1 &&
                      widget.controller.page?.round() != _retained.value)) {
            _schedule();
          }
        }
        return false;
      },
      child: PageView.custom(
        key: widget.pagerKey,
        controller: widget.controller,
        pageSnapping: false,
        physics: widget.physics,
        allowImplicitScrolling: _warming,
        onPageChanged: widget.onPageChanged,
        childrenDelegate: _pages,
      ),
    );
  }
}

class _RetainedPage extends StatefulWidget {
  const _RetainedPage({
    required this.index,
    required this.retained,
    required this.child,
  });

  final int index;
  final ValueListenable<int?> retained;
  final Widget child;

  @override
  State<_RetainedPage> createState() => _RetainedPageState();
}

class _RetainedPageState extends State<_RetainedPage>
    with AutomaticKeepAliveClientMixin {
  bool _keepAlive = false;

  bool get _inWindow {
    final page = widget.retained.value;
    return page != null && (page - widget.index).abs() <= 1;
  }

  @override
  bool get wantKeepAlive => _keepAlive;

  @override
  void initState() {
    super.initState();
    _keepAlive = _inWindow;
    widget.retained.addListener(_sync);
  }

  @override
  void didUpdateWidget(covariant _RetainedPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.retained != widget.retained) {
      oldWidget.retained.removeListener(_sync);
      widget.retained.addListener(_sync);
    }
    _sync();
  }

  @override
  void dispose() {
    widget.retained.removeListener(_sync);
    super.dispose();
  }

  void _sync() {
    final next = _inWindow;
    if (next == _keepAlive) return;
    _keepAlive = next;
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
