import 'package:flutter/services.dart';

/// 轻量级放映防息屏控制（Android 原生 Window Flag 封装）。
class WakelockService {
  WakelockService._();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/wakelock',
  );
  static int _leases = 0;
  static bool get wakelockActive => _leases > 0 || _activeSessionToken != null;

  static Future<void> _toggle(bool active) async {
    try {
      await _channel.invokeMethod<void>(active ? 'enable' : 'disable');
    } on MissingPluginException {
      // Unsupported platforms do not expose a window flag.
    } on PlatformException {
      // Keep transfers usable if the activity is being recreated.
    }
  }

  static int _sessionSeq = 0;
  static int? _activeSessionToken;

  static int acquireSession() {
    final token = ++_sessionSeq;
    _activeSessionToken = token;
    return token;
  }

  static Future<void> enable({int? sessionToken}) async {
    _activeSessionToken = sessionToken ?? ++_sessionSeq;
    await _toggle(true);
  }

  static Future<void> disable({int? sessionToken}) async {
    if (sessionToken != null && sessionToken != _activeSessionToken) {
      return;
    }
    _activeSessionToken = null;
    if (_leases == 0) await _toggle(false);
  }
}

/// A window lease can be ended by either route disposal or operation completion.
class MigrationScreenLease {
  bool _active = false;

  Future<T> run<T>(Future<T> Function() work) async {
    if (_active) throw StateError('Migration already active');
    _active = true;
    try {
      if (++WakelockService._leases == 1) await WakelockService._toggle(true);
      if (!_active) throw StateError('Migration cancelled');
      return await work();
    } finally {
      await release();
    }
  }

  Future<void> release() async {
    if (!_active) return;
    _active = false;
    if (--WakelockService._leases == 0 &&
        WakelockService._activeSessionToken == null) {
      await WakelockService._toggle(false);
    }
  }
}
