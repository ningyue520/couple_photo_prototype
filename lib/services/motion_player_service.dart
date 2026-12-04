import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 原生单实例纹理播放器准备完成后的会话元信息。
@immutable
class MotionPlayerSession {
  const MotionPlayerSession({
    required this.textureId,
    required this.width,
    required this.height,
    required this.durationMs,
  });

  final int textureId;
  final int width;
  final int height;
  final int durationMs;

  double? get aspectRatio => width > 0 && height > 0 ? width / height : null;

  static MotionPlayerSession? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final textureId = raw['textureId'];
    if (textureId is! num) return null;
    final width = raw['width'];
    final height = raw['height'];
    final durationMs = raw['durationMs'];
    return MotionPlayerSession(
      textureId: textureId.toInt(),
      width: width is num ? width.toInt() : 0,
      height: height is num ? height.toInt() : 0,
      durationMs: durationMs is num ? durationMs.toInt() : 0,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MotionPlayerSession &&
        other.textureId == textureId &&
        other.width == width &&
        other.height == height &&
        other.durationMs == durationMs;
  }

  @override
  int get hashCode => Object.hash(textureId, width, height, durationMs);

  @override
  String toString() =>
      'MotionPlayerSession(textureId: $textureId, width: $width, '
      'height: $height, durationMs: $durationMs)';
}

/// 原生纹理播放器事件类型。
enum MotionPlayerEventType {
  firstFrame('first_frame'),
  completed('completed'),
  error('error');

  const MotionPlayerEventType(this.wireValue);
  final String wireValue;

  static MotionPlayerEventType? fromWire(Object? raw) {
    if (raw is! String) return null;
    return switch (raw.trim()) {
      'first_frame' || 'firstFrame' => MotionPlayerEventType.firstFrame,
      'completed' => MotionPlayerEventType.completed,
      'error' => MotionPlayerEventType.error,
      _ => null,
    };
  }
}

/// 原生纹理播放器推送的生命周期事件。
@immutable
class MotionPlayerEvent {
  const MotionPlayerEvent({
    required this.textureId,
    required this.type,
    this.width,
    this.height,
    this.durationMs,
    this.message,
  });

  final int textureId;
  final MotionPlayerEventType type;
  final int? width;
  final int? height;
  final int? durationMs;
  final String? message;

  static MotionPlayerEvent? fromEvent(Object? raw) {
    if (raw is! Map) return null;
    final textureId = raw['textureId'];
    final type = MotionPlayerEventType.fromWire(raw['type']);
    if (textureId is! num || type == null) return null;
    final width = raw['width'];
    final height = raw['height'];
    final durationMs = raw['durationMs'];
    final message = raw['message'];
    return MotionPlayerEvent(
      textureId: textureId.toInt(),
      type: type,
      width: width is num ? width.toInt() : null,
      height: height is num ? height.toInt() : null,
      durationMs: durationMs is num ? durationMs.toInt() : null,
      message: message is String ? message : null,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is MotionPlayerEvent &&
        other.textureId == textureId &&
        other.type == type &&
        other.width == width &&
        other.height == height &&
        other.durationMs == durationMs &&
        other.message == message;
  }

  @override
  int get hashCode =>
      Object.hash(textureId, type, width, height, durationMs, message);

  @override
  String toString() =>
      'MotionPlayerEvent(textureId: $textureId, type: $type, '
      'width: $width, height: $height, durationMs: $durationMs, '
      'message: $message)';
}

/// 原生单实例纹理播放服务：封装 `MediaPlayer` + `SurfaceTexture` 通道，
/// 在测试与无插件环境下安全降级不崩溃。
class MotionPlayerService {
  MotionPlayerService({
    MethodChannel? channel,
    EventChannel? eventChannel,
  }) : _channel = channel ?? _defaultChannel,
       _eventChannel = eventChannel ?? _defaultEventChannel;

  static const MethodChannel _defaultChannel = MethodChannel(
    'couple_photo_prototype/motion_player',
  );
  static const EventChannel _defaultEventChannel = EventChannel(
    'couple_photo_prototype/motion_player_events',
  );

  static final MotionPlayerService instance = MotionPlayerService();

  final MethodChannel _channel;
  final EventChannel _eventChannel;
  Stream<MotionPlayerEvent>? _events;

  Stream<MotionPlayerEvent> get events => _events ??= _eventChannel
      .receiveBroadcastStream()
      .map(MotionPlayerEvent.fromEvent)
      .where((event) => event != null)
      .cast<MotionPlayerEvent>()
      .handleError(
        (Object _) {},
        test: (error) =>
            error is PlatformException || error is MissingPluginException,
      );

  int _ownerSeq = 0;
  int? _activeOwnerToken;

  int acquireOwnerToken() {
    final token = ++_ownerSeq;
    _activeOwnerToken = token;
    return token;
  }

  Future<MotionPlayerSession?> prepare(
    String path, {
    required bool muted,
    bool looping = false,
    int? ownerToken,
  }) async {
    if (path.isEmpty || path.startsWith('assets/')) return null;
    if (ownerToken != null &&
        _activeOwnerToken != null &&
        ownerToken != _activeOwnerToken) {
      return null;
    }
    if (ownerToken == null) {
      _activeOwnerToken = ++_ownerSeq;
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'prepare',
        <String, dynamic>{
          'path': path,
          'muted': muted,
          'looping': looping,
        },
      );
      return MotionPlayerSession.fromMap(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<bool> play(int textureId) => _invokeBool(
    'play',
    <String, dynamic>{'textureId': textureId},
  );

  Future<bool> pause(int textureId) => _invokeBool(
    'pause',
    <String, dynamic>{'textureId': textureId},
  );

  Future<bool> seekTo(int textureId, int positionMs) => _invokeBool(
    'seekTo',
    <String, dynamic>{
      'textureId': textureId,
      'positionMs': positionMs < 0 ? 0 : positionMs,
    },
  );

  Future<bool> setMuted(int textureId, bool muted) => _invokeBool(
    'setMuted',
    <String, dynamic>{
      'textureId': textureId,
      'muted': muted,
    },
  );

  Future<bool> disposeTexture([int? textureId, int? ownerToken]) {
    if (ownerToken != null &&
        _activeOwnerToken != null &&
        ownerToken != _activeOwnerToken) {
      return Future<bool>.value(false);
    }
    return _invokeBool(
      'dispose',
      <String, dynamic>{'textureId': ?textureId},
    );
  }

  Future<bool> _invokeBool(
    String method,
    Map<String, dynamic> arguments,
  ) async {
    try {
      return await _channel.invokeMethod<bool>(method, arguments) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }
}
