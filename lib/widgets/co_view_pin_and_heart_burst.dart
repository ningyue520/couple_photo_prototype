import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../services/sync/lan_coview_back_cue_codec.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';

/// Displays ephemeral reactions without modifying the underlying photo data.
class CoViewPinAndHeartBurst extends StatefulWidget {
  const CoViewPinAndHeartBurst({
    super.key,
    required this.cue,
    required this.contentRect,
    required this.theme,
  });

  final ValueListenable<CoViewBackCue?> cue;
  final Rect contentRect;
  final AdaptivePhotoTheme theme;

  @override
  State<CoViewPinAndHeartBurst> createState() => _CoViewPinAndHeartBurstState();
}

class _Reaction {
  _Reaction(this.cue, this.count, this.age);
  final CoViewBackCue cue;
  final int count;
  double age;
  Timer? expiry;
}

class _CoViewPinAndHeartBurstState extends State<CoViewPinAndHeartBurst>
    with SingleTickerProviderStateMixin {
  static const _duration = Duration(milliseconds: 2000);
  final _reactions = <_Reaction>[];
  late final AnimationController _controller;
  Timer? _staticTimer;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: _duration)
      ..addStatusListener(_onStatus);
    widget.cue.addListener(_onCue);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reactions.isNotEmpty && AppMotion.reduceMotionOf(context)) {
      _controller.stop();
      _staticTimer?.cancel();
      _staticTimer = Timer(_duration, _clear);
    }
  }

  @override
  void didUpdateWidget(covariant CoViewPinAndHeartBurst oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cue != widget.cue) {
      oldWidget.cue.removeListener(_onCue);
      _clear(notify: false);
      widget.cue.addListener(_onCue);
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) _clear();
  }

  void _clear({bool notify = true}) {
    _staticTimer?.cancel();
    _staticTimer = null;
    _controller.stop();
    for (final reaction in _reactions) {
      reaction.expiry?.cancel();
    }
    _reactions.clear();
    if (notify && mounted) setState(() {});
  }

  void _onCue() {
    final cue = widget.cue.value;
    if (cue == null) {
      _clear();
      return;
    }
    if (!cue.isReaction ||
        !cue.x.isFinite ||
        !cue.y.isFinite ||
        cue.x < 0 ||
        cue.x > 1 ||
        cue.y < 0 ||
        cue.y > 1) {
      return;
    }
    final elapsed = _controller.value * _duration.inMilliseconds;
    for (final reaction in _reactions) {
      reaction.age += elapsed;
    }
    _removeWhere((reaction) => reaction.age >= _duration.inMilliseconds);
    if (cue.noteId.isNotEmpty) {
      _removeWhere((reaction) => reaction.cue.noteId == cue.noteId);
      _reactions.add(_Reaction(cue, 0, 0));
    } else {
      var available =
          24 - _reactions.fold<int>(0, (sum, item) => sum + item.count);
      while (available <= 0 && _reactions.any((item) => item.count > 0)) {
        final oldest = _reactions.indexWhere((item) => item.count > 0);
        final removed = _reactions.removeAt(oldest);
        removed.expiry?.cancel();
        available += removed.count;
      }
      _reactions.add(_Reaction(cue, math.min(cue.deltaCount, available), 0));
    }
    // A bounded list prevents remote messages from retaining an unbounded UI tree.
    while (_reactions.length > 24) {
      _reactions.removeAt(0).expiry?.cancel();
    }
    final added = _reactions.last;
    added.expiry = Timer(_duration, () {
      if (!mounted || !_reactions.remove(added)) return;
      if (_reactions.isEmpty) _controller.stop();
      setState(() {});
    });
    _controller.stop();
    _controller.value = 0;
    _staticTimer?.cancel();
    if (AppMotion.reduceMotionOf(context)) {
      _staticTimer = Timer(_duration, _clear);
    } else {
      _controller.forward();
    }
    setState(() {});
  }

  void _removeWhere(bool Function(_Reaction) predicate) {
    _reactions.removeWhere((reaction) {
      if (!predicate(reaction)) return false;
      reaction.expiry?.cancel();
      return true;
    });
  }

  @override
  void dispose() {
    widget.cue.removeListener(_onCue);
    _staticTimer?.cancel();
    for (final reaction in _reactions) {
      reaction.expiry?.cancel();
    }
    _controller.dispose();
    super.dispose();
  }

  Color _pinColor(String tag) => switch (tag) {
    'warm_gold' => widget.theme.warmGoldInk,
    'rose_mist' => widget.theme.roseInk,
    'pine_sage' => widget.theme.successColor,
    _ => widget.theme.accent,
  };

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final elapsed = _controller.value * _duration.inMilliseconds;
            final reduced = AppMotion.reduceMotionOf(context);
            return LayoutBuilder(
              builder: (context, bounds) {
                final pins = _reactions.where(
                  (item) =>
                      item.count == 0 &&
                      item.age + elapsed < _duration.inMilliseconds,
                );
                return Stack(
                  children: [
                    Positioned.fill(
                      child: CustomPaint(
                        key: const ValueKey('coview_reaction_heart_canvas'),
                        painter: CoViewReactionPainter(
                          particles: [
                            for (final item in _reactions.where(
                              (item) => item.count > 0,
                            ))
                              for (var i = 0; i < item.count; i++)
                                CoViewHeartParticle(
                                  item.cue.x,
                                  item.cue.y,
                                  i,
                                  reduced
                                      ? 0.0
                                      : (item.age + elapsed) /
                                            _duration.inMilliseconds,
                                ),
                          ],
                          contentRect: widget.contentRect,
                          color: widget.theme.roseInk,
                        ),
                      ),
                    ),
                    for (final item in pins)
                      Positioned(
                        left:
                            (widget.contentRect.left +
                                    item.cue.x * widget.contentRect.width -
                                    12)
                                .clamp(
                                  0.0,
                                  math.max(0.0, bounds.maxWidth - 176),
                                ),
                        top:
                            (widget.contentRect.top +
                                    item.cue.y * widget.contentRect.height -
                                    14)
                                .clamp(
                                  0.0,
                                  math.max(0.0, bounds.maxHeight - 56),
                                ),
                        child: Container(
                          key: ValueKey(
                            'coview_reaction_pin_${item.cue.noteId}',
                          ),
                          constraints: BoxConstraints(
                            maxWidth: math.min(176, bounds.maxWidth),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.surfacePrimary.withValues(
                              alpha: .93,
                            ),
                            borderRadius: BorderRadius.circular(14),
                            boxShadow: [
                              BoxShadow(
                                color: _pinColor(item.cue.colorTag)
                                    .withValues(alpha: .25),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.auto_awesome,
                                size: 13,
                                color: _pinColor(item.cue.colorTag),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  item.cue.text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: widget.theme.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}

class CoViewHeartParticle {
  const CoViewHeartParticle(this.x, this.y, this.index, this.progress);
  final double x, y;
  final int index;
  final double progress;
}

class CoViewReactionPainter extends CustomPainter {
  CoViewReactionPainter({
    required this.particles,
    required this.contentRect,
    required this.color,
  });
  final List<CoViewHeartParticle> particles;
  final Rect contentRect;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    for (final particle in particles) {
      final t = particle.progress.clamp(0.0, 1.0);
      if (t >= 1) continue;
      final row = particle.index ~/ 5;
      final lane = const [0, -1, 1, -2, 2][particle.index % 5];
      final spread = Curves.easeOut.transform((t * 3).clamp(0.0, 1.0));
      final x =
          contentRect.left +
          particle.x * contentRect.width +
          (lane * (16 + row * 2) + (row.isOdd ? 7 : 0)) * spread;
      final y =
          contentRect.top +
          particle.y * contentRect.height -
          (12 + row * 16 - lane.abs() * 4) * spread -
          t * 56;
      final radius = 4.0 + particle.index % 3;
      final path = Path()
        ..moveTo(x, y + radius)
        ..cubicTo(
          x - radius * 2,
          y - radius * .4,
          x - radius,
          y - radius * 1.8,
          x,
          y - radius * .6,
        )
        ..cubicTo(
          x + radius,
          y - radius * 1.8,
          x + radius * 2,
          y - radius * .4,
          x,
          y + radius,
        )
        ..close();
      canvas.drawPath(
        path,
        Paint()..color = color.withValues(alpha: (1 - t) * .86),
      );
    }
  }

  @override
  bool shouldRepaint(covariant CoViewReactionPainter oldDelegate) => true;
}
