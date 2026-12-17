import 'dart:async';

/// Timers belong to the current viewer. MotionPlayerService owns the single
/// native player and supersedes earlier sessions across routes.
class MotionLoopGovernor {
  static const settle = Duration(milliseconds: 350);
  static const preview = Duration(milliseconds: 1200);
  static const idle = Duration(seconds: 5);
  Timer? _settle;
  Timer? _limit;
  void Function()? _restartLoop;

  void afterRest(void Function() start) {
    _settle?.cancel();
    _settle = Timer(settle, start);
  }

  void cancelRest() {
    _settle?.cancel();
    _settle = null;
  }

  void limit({
    required bool looping,
    required int durationMs,
    required void Function() stop,
  }) {
    _limit?.cancel();
    final rounds = Duration(milliseconds: durationMs * 3);
    final timeout = durationMs > 0 && rounds < idle ? rounds : idle;
    _restartLoop = looping ? () => _limit = Timer(timeout, stop) : null;
    _limit = Timer(looping ? timeout : preview, stop);
  }

  void touch() {
    if (_restartLoop == null || _limit?.isActive != true) return;
    _limit?.cancel();
    _restartLoop!();
  }

  void cancel() {
    _restartLoop = null;
    _settle?.cancel();
    _limit?.cancel();
  }
}
