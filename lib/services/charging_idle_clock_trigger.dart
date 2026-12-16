import 'dart:async';

import 'package:flutter/services.dart';

/// Counts idle time only while the caller's complete eligibility check holds.
class ChargingIdleClockTrigger {
  ChargingIdleClockTrigger({
    required this.canEnter,
    required this.enabled,
    required this.onEnter,
    Stream<dynamic>? chargingEvents,
  }) : _chargingEvents =
           chargingEvents ??
           const EventChannel('couple_photo_prototype/charging_state')
               .receiveBroadcastStream();

  final bool Function() canEnter;
  final bool Function() enabled;
  final void Function() onEnter;
  final Stream<dynamic> _chargingEvents;
  StreamSubscription<dynamic>? _subscription;
  Timer? _timer;
  Timer? _deadline;
  bool _charging = false;
  bool _resumed = true;

  void start() {
    update();
  }

  /// Poll the route only while charging and opted in.
  void update() {
    if (!_resumed || !enabled()) {
      _timer?.cancel();
      _timer = null;
      unawaited(_subscription?.cancel());
      _subscription = null;
      _charging = false;
      _cancelDeadline();
      return;
    }
    _subscription ??= _chargingEvents.listen(
      (value) {
        final charging = value == true;
        if (_charging == charging) return;
        _charging = charging;
        reset();
        update();
      },
      onError: (Object _) {
        _charging = false;
        reset();
        update();
      },
    );
    if (!_charging) {
      _timer?.cancel();
      _timer = null;
      _cancelDeadline();
    } else {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      _tick();
    }
  }

  void _tick() {
    if (!_resumed || !_charging || !canEnter()) {
      _cancelDeadline();
      return;
    }
    _deadline ??= Timer(const Duration(seconds: 180), () {
      _deadline = null;
      if (_resumed && _charging && enabled() && canEnter()) onEnter();
    });
  }

  void _cancelDeadline() {
    _deadline?.cancel();
    _deadline = null;
  }

  void reset() {
    _cancelDeadline();
    if (_resumed && _charging && enabled()) _tick();
  }

  void setResumed(bool resumed) {
    _resumed = resumed;
    _cancelDeadline();
    update();
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _cancelDeadline();
    unawaited(_subscription?.cancel());
    _subscription = null;
  }
}
