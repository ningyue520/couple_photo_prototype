import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/voice_note_model.dart';
import 'diagnostic_log_service.dart';

/// 离线留声录音实时状态快照。
@immutable
class VoiceRecordState {
  const VoiceRecordState({
    this.isRecording = false,
    this.elapsedMs = 0,
    this.currentLevel = 0.0,
    this.liveBars = const <double>[],
    this.activeTargetKey,
    this.errorCode,
    this.autoStoppedNote,
  });

  static const VoiceRecordState idle = VoiceRecordState();

  final bool isRecording;
  final int elapsedMs;
  final double currentLevel;
  final List<double> liveBars;
  final String? activeTargetKey;
  final String? errorCode;

  /// 当满 60 秒由原生自动优雅停止录音并提交文件后，携带自动落盘的语音附件。
  final VoiceNoteAttachment? autoStoppedNote;

  VoiceRecordState copyWith({
    bool? isRecording,
    int? elapsedMs,
    double? currentLevel,
    List<double>? liveBars,
    String? activeTargetKey,
    bool clearActiveTargetKey = false,
    String? errorCode,
    bool clearErrorCode = false,
    VoiceNoteAttachment? autoStoppedNote,
    bool clearAutoStoppedNote = false,
  }) {
    return VoiceRecordState(
      isRecording: isRecording ?? this.isRecording,
      elapsedMs: elapsedMs ?? this.elapsedMs,
      currentLevel: currentLevel ?? this.currentLevel,
      liveBars: liveBars == null
          ? this.liveBars
          : List<double>.unmodifiable(liveBars),
      activeTargetKey: clearActiveTargetKey
          ? null
          : (activeTargetKey ?? this.activeTargetKey),
      errorCode: clearErrorCode ? null : (errorCode ?? this.errorCode),
      autoStoppedNote: clearAutoStoppedNote
          ? null
          : (autoStoppedNote ?? this.autoStoppedNote),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is VoiceRecordState &&
            other.isRecording == isRecording &&
            other.elapsedMs == elapsedMs &&
            other.currentLevel == currentLevel &&
            listEquals(other.liveBars, liveBars) &&
            other.activeTargetKey == activeTargetKey &&
            other.errorCode == errorCode &&
            other.autoStoppedNote == autoStoppedNote;
  }

  @override
  int get hashCode => Object.hash(
    isRecording,
    elapsedMs,
    currentLevel,
    Object.hashAll(liveBars),
    activeTargetKey,
    errorCode,
    autoStoppedNote,
  );
}

/// 离线留声播放实时状态快照。
@immutable
class VoicePlaybackState {
  const VoicePlaybackState({
    this.playingFileName,
    this.activeTargetKey,
    this.isPlaying = false,
    this.positionMs = 0,
    this.durationMs = 0,
  });

  static const VoicePlaybackState idle = VoicePlaybackState();

  final String? playingFileName;
  final String? activeTargetKey;
  final bool isPlaying;
  final int positionMs;
  final int durationMs;

  double get progress {
    if (durationMs <= 0) return 0.0;
    return (positionMs / durationMs).clamp(0.0, 1.0).toDouble();
  }

  VoicePlaybackState copyWith({
    String? playingFileName,
    bool clearPlayingFileName = false,
    String? activeTargetKey,
    bool clearActiveTargetKey = false,
    bool? isPlaying,
    int? positionMs,
    int? durationMs,
  }) {
    return VoicePlaybackState(
      playingFileName: clearPlayingFileName
          ? null
          : (playingFileName ?? this.playingFileName),
      activeTargetKey: clearActiveTargetKey
          ? null
          : (activeTargetKey ?? this.activeTargetKey),
      isPlaying: isPlaying ?? this.isPlaying,
      positionMs: positionMs ?? this.positionMs,
      durationMs: durationMs ?? this.durationMs,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is VoicePlaybackState &&
            other.playingFileName == playingFileName &&
            other.activeTargetKey == activeTargetKey &&
            other.isPlaying == isPlaying &&
            other.positionMs == positionMs &&
            other.durationMs == durationMs;
  }

  @override
  int get hashCode => Object.hash(
    playingFileName,
    activeTargetKey,
    isPlaying,
    positionMs,
    durationMs,
  );
}

/// 离线留声单次播放会话结束的终态分类。
enum VoicePlaybackTerminalKind {
  /// 尚无播放终态。
  none,

  /// 自然正常播放完毕（无报错、未被主动停止或中断）。
  completed,

  /// 被本机主动停止、切曲、音频失焦、退后台或暗室锁屏等中断。
  stopped,

  /// 播放过程中发生解码或底层播放器错误。
  error,
}

/// 离线留声单次播放会话结束后的终态快照。
@immutable
class VoicePlaybackOutcome {
  const VoicePlaybackOutcome({
    required this.kind,
    this.voiceFileName,
    this.activeTargetKey,
    this.positionMs = 0,
    this.durationMs = 0,
    this.errorCode,
    this.sequence = 0,
  });

  final VoicePlaybackTerminalKind kind;
  final String? voiceFileName;
  final String? activeTargetKey;
  final int positionMs;
  final int durationMs;
  final String? errorCode;
  final int sequence;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is VoicePlaybackOutcome &&
            other.kind == kind &&
            other.voiceFileName == voiceFileName &&
            other.activeTargetKey == activeTargetKey &&
            other.positionMs == positionMs &&
            other.durationMs == durationMs &&
            other.errorCode == errorCode &&
            other.sequence == sequence;
  }

  @override
  int get hashCode => Object.hash(
    kind,
    voiceFileName,
    activeTargetKey,
    positionMs,
    durationMs,
    errorCode,
    sequence,
  );
}

/// 可选测试/仿真委托接口，便于在纯 Dart / Widget 测试中无缝模拟录音与播放流程。
abstract class VoiceNoteServiceDelegate {
  Future<bool> checkPermission();
  Future<bool> requestPermission();
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    required int maxDurationMs,
  });
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({required String authorLabel});
  Future<void> cancelRecording();
  Future<bool> play(
    VoiceNoteAttachment note, {
    required String targetKey,
    int? startPositionMs,
    bool isVault = false,
    String? vaultId,
  });
  Future<void> pause();
  Future<void> seek(int positionMs);
  Future<void> stopPlayback();
  Future<bool> deleteVoiceFile(String voiceFileName);
  Future<int> pruneOrphanVoiceFiles(Set<String> referencedFileNames);
}

/// 离线语音留声原生通道桥接服务（`couple_photo_prototype/voice_note` + `voice_note_events`）。
///
/// 所有通道调用均安全捕获 [MissingPluginException] 与 [PlatformException]，
/// 确保在测试或无插件桌面环境下优雅降级且零崩溃。
class VoiceNoteService {
  VoiceNoteService({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  }) : _methodChannel = methodChannel ?? _defaultMethodChannel,
       _eventChannel = eventChannel ?? _defaultEventChannel,
       _isGlobalSingleton = false;

  VoiceNoteService._singleton()
    : _methodChannel = _defaultMethodChannel,
      _eventChannel = _defaultEventChannel,
      _isGlobalSingleton = true;

  bool Function(String file)? muteSharedVoice;

  Future<void> muteCoViewVoice(String file, bool muted) async {
    if (!VoiceNoteAttachment.isValidFileName(file)) return;
    try {
      await _methodChannel.invokeMethod<bool>('muteCoViewVoice', {'voiceFileName':file,'muted':muted});
    } on MissingPluginException {
      return;
    } on PlatformException catch (error) {
      _recordError('muteCoViewVoice',error.code);
    }
  }

  static const String methodChannelName = 'couple_photo_prototype/voice_note';
  static const String eventChannelName =
      'couple_photo_prototype/voice_note_events';

  static const MethodChannel _defaultMethodChannel = MethodChannel(
    methodChannelName,
  );
  static const EventChannel _defaultEventChannel = EventChannel(
    eventChannelName,
  );

  static final VoiceNoteService instance = VoiceNoteService._singleton();

  final MethodChannel _methodChannel;
  final EventChannel _eventChannel;
  final bool _isGlobalSingleton;
  bool _disposed = false;

  bool get isDisposed => _disposed;
  bool get isGlobalSingleton => _isGlobalSingleton;

  final ValueNotifier<VoiceRecordState> _recordStateNotifier =
      ValueNotifier<VoiceRecordState>(VoiceRecordState.idle);
  final ValueNotifier<VoicePlaybackState> _playbackStateNotifier =
      ValueNotifier<VoicePlaybackState>(VoicePlaybackState.idle);
  final ValueNotifier<VoicePlaybackOutcome?> _lastPlaybackOutcomeNotifier =
      ValueNotifier<VoicePlaybackOutcome?>(null);
  final StreamController<({String? targetKey, VoiceNoteAttachment note})>
  _autoStoppedController =
      StreamController<
        ({String? targetKey, VoiceNoteAttachment note})
      >.broadcast();

  StreamSubscription<Object?>? _eventSubscription;
  String _pendingAuthorLabel = '';
  int _playGeneration = 0;
  int _playbackOutcomeSeq = 0;
  int _recordSessionSeq = 0;
  int _playSessionSeq = 0;

  @visibleForTesting
  VoiceNoteServiceDelegate? testDelegate;

  ValueNotifier<VoiceRecordState> get recordStateNotifier =>
      _recordStateNotifier;

  ValueNotifier<VoicePlaybackState> get playbackStateNotifier =>
      _playbackStateNotifier;

  /// 最近一次语音播放会话结束的终态监听（在 `_playbackStateNotifier` 归零为 `idle` 前写入）。
  ValueNotifier<VoicePlaybackOutcome?> get lastPlaybackOutcomeNotifier =>
      _lastPlaybackOutcomeNotifier;

  /// 最近一次语音播放会话结束的终态快照。
  VoicePlaybackOutcome? get lastPlaybackOutcome =>
      _lastPlaybackOutcomeNotifier.value;

  void _recordPlaybackOutcome({
    required VoicePlaybackTerminalKind kind,
    String? voiceFileName,
    String? activeTargetKey,
    int positionMs = 0,
    int durationMs = 0,
    String? errorCode,
  }) {
    if (_disposed) return;
    final safeDuration = durationMs < 0 ? 0 : durationMs;
    final safePos = safeDuration > 0
        ? positionMs.clamp(0, safeDuration)
        : (positionMs < 0 ? 0 : positionMs);
    _lastPlaybackOutcomeNotifier.value = VoicePlaybackOutcome(
      kind: kind,
      voiceFileName: voiceFileName,
      activeTargetKey: activeTargetKey,
      positionMs: safePos,
      durationMs: safeDuration,
      errorCode: errorCode,
      sequence: ++_playbackOutcomeSeq,
    );
  }

  /// 当录制达到最大时长由原生自动结束时触发，供页面及时回存 [VoiceNoteAttachment]。
  Stream<({String? targetKey, VoiceNoteAttachment note})>
  get autoStoppedStream => _autoStoppedController.stream;

  void _ensureEventSubscription() {
    if (_disposed || _eventSubscription != null || testDelegate != null) return;
    try {
      _eventSubscription = _eventChannel.receiveBroadcastStream().listen(
        _handleNativeEvent,
        onError: (Object error) {
          if (error is PlatformException) {
            DiagnosticLogService.instance.record(
              module: 'voice_note',
              action: 'event_stream',
              code: DiagnosticLogService.sanitizeToken(
                error.code,
                fallback: 'stream_error',
              ),
            );
          }
        },
        cancelOnError: false,
      );
    } on MissingPluginException {
      _eventSubscription = null;
    } on PlatformException {
      _eventSubscription = null;
    } catch (_) {
      _eventSubscription = null;
    }
  }

  /// 检查麦克风权限状态（不触发系统弹窗）。
  Future<bool> checkPermission() async {
    final delegate = testDelegate;
    if (delegate != null) {
      return delegate.checkPermission();
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>('checkPermission');
      return _parseBoolResult(raw, mapKey: 'granted');
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordError('check_permission', error.code);
      return false;
    }
  }

  /// 按需向系统动态申请麦克风权限（`RECORD_AUDIO`）。
  Future<bool> requestPermission() async {
    final delegate = testDelegate;
    if (delegate != null) {
      return delegate.requestPermission();
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'requestPermission',
      );
      return _parseBoolResult(raw, mapKey: 'granted');
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordError('request_permission', error.code);
      return false;
    }
  }

  /// Starts recording and releases a successful start if its owner is no longer active.
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    int maxDurationMs = VoiceNoteAttachment.maxDurationMs,
    String authorLabel = '',
    bool Function()? isCurrent,
  }) async {
    if (_disposed || isCurrent?.call() == false) {
      return (ok: false, errorCode: 'cancelled');
    }
    final cleanTarget = targetKey.trim();
    final clampedMax = maxDurationMs.clamp(
      VoiceNoteAttachment.minDurationMs,
      VoiceNoteAttachment.maxDurationMs,
    );
    _pendingAuthorLabel = authorLabel.trim();

    _playGeneration++;
    if (_playbackStateNotifier.value.playingFileName != null ||
        _playbackStateNotifier.value.isPlaying) {
      await stopPlayback();
      if (_disposed || isCurrent?.call() == false) {
        return (ok: false, errorCode: 'cancelled');
      }
    }

    final recordSession = ++_recordSessionSeq;
    final recordSessionId = 'rec_${identityHashCode(this)}_$recordSession';
    final delegate = testDelegate;
    if (delegate != null) {
      final res = await delegate.startRecording(
        targetKey: cleanTarget,
        maxDurationMs: clampedMax,
      );
      if (_disposed || isCurrent?.call() == false) {
        if (res.ok && recordSession == _recordSessionSeq) {
          try {
            await delegate.cancelRecording();
          } catch (_) {}
        }
        return (ok: false, errorCode: 'cancelled');
      }
      if (res.ok) {
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: true,
          elapsedMs: 0,
          currentLevel: 0.0,
          liveBars: List<double>.unmodifiable(
            List<double>.filled(VoiceNoteAttachment.defaultBarCount, 0.08),
          ),
          activeTargetKey: cleanTarget,
        );
      } else {
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: false,
          activeTargetKey: cleanTarget,
          errorCode: res.errorCode ?? 'record_failed',
        );
      }
      return res;
    }

    _ensureEventSubscription();
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'startRecording',
        <String, dynamic>{
          'maxDurationMs': clampedMax,
          'sessionId': recordSessionId,
        },
      );
      final parsed = _parseOkAndError(raw, fallbackError: 'record_failed');
      if (_disposed || isCurrent?.call() == false) {
        if (parsed.ok) {
          unawaited(
            _methodChannel
                .invokeMethod<Object?>(
                  'cancelRecording',
                  <String, dynamic>{'sessionId': recordSessionId},
                )
                .catchError((Object _) => null),
          );
        }
        return (ok: false, errorCode: 'cancelled');
      }
      if (parsed.ok) {
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: true,
          elapsedMs: 0,
          currentLevel: 0.0,
          liveBars: List<double>.unmodifiable(
            List<double>.filled(VoiceNoteAttachment.defaultBarCount, 0.08),
          ),
          activeTargetKey: cleanTarget,
        );
        return (ok: true, errorCode: null);
      }
      _recordStateNotifier.value = VoiceRecordState(
        isRecording: false,
        activeTargetKey: cleanTarget,
        errorCode: parsed.errorCode,
      );
      return (ok: false, errorCode: parsed.errorCode);
    } on MissingPluginException {
      if (_disposed || isCurrent?.call() == false) {
        return (ok: false, errorCode: 'cancelled');
      }
      _recordStateNotifier.value = VoiceRecordState(
        isRecording: false,
        activeTargetKey: cleanTarget,
        errorCode: 'unsupported',
      );
      return (ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      if (_disposed || isCurrent?.call() == false) {
        return (ok: false, errorCode: 'cancelled');
      }
      final code = _sanitizeErrorCode(error.code, fallback: 'record_failed');
      _recordError('start_recording', code);
      _recordStateNotifier.value = VoiceRecordState(
        isRecording: false,
        activeTargetKey: cleanTarget,
        errorCode: code,
      );
      return (ok: false, errorCode: code);
    }
  }

  /// 结束当前录音并提交落盘，时长不足 1 秒时自动丢弃并返回 `errorCode: 'too_short'`。
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({String authorLabel = ''}) async {
    if (_disposed) return (ok: false, note: null, errorCode: 'cancelled');
    final resolvedAuthor = authorLabel.trim().isNotEmpty
        ? authorLabel.trim()
        : _pendingAuthorLabel;
    final previousTarget = _recordStateNotifier.value.activeTargetKey;

    final delegate = testDelegate;
    if (delegate != null) {
      final res = await delegate.stopRecording(authorLabel: resolvedAuthor);
      if (_disposed) {
        if (res.ok && res.note != null &&
            res.note!.durationMs < VoiceNoteAttachment.minDurationMs) {
          return (ok: false, note: null, errorCode: 'too_short');
        }
        return res;
      }
      if (res.ok && res.note != null) {
        if (res.note!.durationMs < VoiceNoteAttachment.minDurationMs) {
          _recordStateNotifier.value = VoiceRecordState(
            isRecording: false,
            activeTargetKey: previousTarget,
            errorCode: 'too_short',
          );
          return (ok: false, note: null, errorCode: 'too_short');
        }
        _recordStateNotifier.value = VoiceRecordState.idle;
        return res;
      }
      _recordStateNotifier.value = VoiceRecordState(
        isRecording: false,
        activeTargetKey: previousTarget,
        errorCode: res.errorCode ?? 'record_failed',
      );
      return (
        ok: false,
        note: null,
        errorCode: res.errorCode ?? 'record_failed',
      );
    }

    try {
      final raw = await _methodChannel.invokeMethod<Object?>('stopRecording');
      if (_disposed) {
        if (raw is Map && raw['ok'] == true) {
          final duration = raw['durationMs'];
          if (duration is num && duration.isFinite &&
              duration.toInt() < VoiceNoteAttachment.minDurationMs) {
            final strayName = raw['voiceFileName']?.toString() ?? '';
            if (VoiceNoteAttachment.isValidFileName(strayName)) {
              unawaited(deleteVoiceFile(strayName));
            }
            return (ok: false, note: null, errorCode: 'too_short');
          }
          final note = _parseAttachmentFromNativeMap(raw, authorLabel: resolvedAuthor);
          if (note != null) return (ok: true, note: note, errorCode: null);
        }
        return (ok: false, note: null, errorCode: 'cancelled');
      }
      if (raw is! Map) {
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: false,
          activeTargetKey: previousTarget,
          errorCode: 'invalid_response',
        );
        return (ok: false, note: null, errorCode: 'invalid_response');
      }
      final ok = raw['ok'] == true;
      if (!ok) {
        final code = _sanitizeErrorCode(
          raw['errorCode']?.toString(),
          fallback: 'record_failed',
        );
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: false,
          activeTargetKey: previousTarget,
          errorCode: code,
        );
        return (ok: false, note: null, errorCode: code);
      }

      final rawDuration = raw['durationMs'];
      if (rawDuration is num &&
          rawDuration.isFinite &&
          rawDuration.toInt() < VoiceNoteAttachment.minDurationMs) {
        final strayName = raw['voiceFileName']?.toString() ?? '';
        if (VoiceNoteAttachment.isValidFileName(strayName)) {
          unawaited(deleteVoiceFile(strayName));
        }
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: false,
          activeTargetKey: previousTarget,
          errorCode: 'too_short',
        );
        return (ok: false, note: null, errorCode: 'too_short');
      }

      final note = _parseAttachmentFromNativeMap(
        raw,
        authorLabel: resolvedAuthor,
      );
      if (note == null) {
        _recordStateNotifier.value = VoiceRecordState(
          isRecording: false,
          activeTargetKey: previousTarget,
          errorCode: 'invalid_recording',
        );
        return (ok: false, note: null, errorCode: 'invalid_recording');
      }

      _recordStateNotifier.value = VoiceRecordState.idle;
      return (ok: true, note: note, errorCode: null);
    } on MissingPluginException {
      if (_disposed) return (ok: false, note: null, errorCode: 'cancelled');
      _recordStateNotifier.value = VoiceRecordState(
        isRecording: false,
        activeTargetKey: previousTarget,
        errorCode: 'unsupported',
      );
      return (ok: false, note: null, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      if (_disposed) return (ok: false, note: null, errorCode: 'cancelled');
      final code = _sanitizeErrorCode(error.code, fallback: 'record_failed');
      _recordError('stop_recording', code);
      _recordStateNotifier.value = VoiceRecordState(
        isRecording: false,
        activeTargetKey: previousTarget,
        errorCode: code,
      );
      return (ok: false, note: null, errorCode: code);
    }
  }

  /// 取消当前录音并清理临时文件。
  Future<void> cancelRecording() async {
    if (_disposed) return;
    _recordStateNotifier.value = VoiceRecordState.idle;
    final delegate = testDelegate;
    if (delegate != null) {
      try {
        await delegate.cancelRecording();
      } catch (_) {}
      return;
    }
    try {
      await _methodChannel.invokeMethod<Object?>('cancelRecording');
    } on MissingPluginException {
      // 无插件环境安全忽略
    } on PlatformException catch (error) {
      _recordError('cancel_recording', error.code);
    }
  }

  /// 播放指定离线语音附件（支持公开 `user_voice/` 与暗室受控解密播放）。
  Future<bool> play(
    VoiceNoteAttachment note, {
    required String targetKey,
    int? startPositionMs,
    bool isVault = false,
    String? vaultId,
  }) async {
    if (_disposed) return false;
    if (!VoiceNoteAttachment.isValidFileName(note.voiceFileName)) {
      return false;
    }
    final cleanTarget = targetKey.trim();
    final cleanVaultId = vaultId?.trim();
    if (isVault && (cleanVaultId == null || cleanVaultId.isEmpty)) {
      return false;
    }
    if (_recordStateNotifier.value.isRecording) {
      return false;
    }

    final durationMs = note.durationMs < VoiceNoteAttachment.minDurationMs
        ? VoiceNoteAttachment.minDurationMs
        : note.durationMs;
    final positionMs = (startPositionMs ?? 0).clamp(0, durationMs);
    final playGen = ++_playGeneration;

    final delegate = testDelegate;
    if (delegate != null) {
      final started = await delegate.play(
        note,
        targetKey: cleanTarget,
        startPositionMs: positionMs,
        isVault: isVault,
        vaultId: cleanVaultId,
      );
      if (_disposed) return false;
      if (playGen != _playGeneration || _recordStateNotifier.value.isRecording) {
        if (started) {
          unawaited(delegate.stopPlayback().catchError((Object _) {}));
        }
        return false;
      }
      if (started) {
        final prev = _playbackStateNotifier.value;
        if (prev.playingFileName != null &&
            (prev.activeTargetKey != cleanTarget ||
                prev.playingFileName != note.voiceFileName)) {
          _recordPlaybackOutcome(
            kind: VoicePlaybackTerminalKind.stopped,
            voiceFileName: prev.playingFileName,
            activeTargetKey: prev.activeTargetKey,
            positionMs: prev.positionMs,
            durationMs: prev.durationMs,
          );
        }
        _playbackStateNotifier.value = VoicePlaybackState(
          playingFileName: note.voiceFileName,
          activeTargetKey: cleanTarget,
          isPlaying: true,
          positionMs: positionMs,
          durationMs: durationMs,
        );
      }
      return started;
    }

    _ensureEventSubscription();
    final playSessionId = 'play_${identityHashCode(this)}_${++_playSessionSeq}';
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'play',
        <String, dynamic>{
          'voiceFileName': note.voiceFileName,
          'positionMs': positionMs,
          if (!isVault && muteSharedVoice?.call(note.voiceFileName) == true) 'coViewMuted':true,
          'isVault': isVault,
          if (cleanVaultId != null && cleanVaultId.isNotEmpty)
            'vaultId': cleanVaultId,
          'sessionId': playSessionId,
        },
      );
      final ok = _parseBoolResult(raw, mapKey: 'ok');
      if (_disposed) return false;
      if (playGen != _playGeneration || _recordStateNotifier.value.isRecording) {
        if (ok) {
          unawaited(
            _methodChannel
                .invokeMethod<Object?>(
                  'stop',
                  <String, dynamic>{'sessionId': playSessionId},
                )
                .catchError((Object _) => null),
          );
        }
        return false;
      }
      if (ok) {
        final prev = _playbackStateNotifier.value;
        if (prev.playingFileName != null &&
            (prev.activeTargetKey != cleanTarget ||
                prev.playingFileName != note.voiceFileName)) {
          _recordPlaybackOutcome(
            kind: VoicePlaybackTerminalKind.stopped,
            voiceFileName: prev.playingFileName,
            activeTargetKey: prev.activeTargetKey,
            positionMs: prev.positionMs,
            durationMs: prev.durationMs,
          );
        }
        _playbackStateNotifier.value = VoicePlaybackState(
          playingFileName: note.voiceFileName,
          activeTargetKey: cleanTarget,
          isPlaying: true,
          positionMs: positionMs,
          durationMs: durationMs,
        );
      }
      return ok;
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordError('play', error.code);
      return false;
    }
  }

  /// 暂停当前留声播放。
  Future<void> pause() async {
    if (_disposed) return;
    _playGeneration++;
    final current = _playbackStateNotifier.value;
    if (current.playingFileName != null && current.isPlaying) {
      _playbackStateNotifier.value = current.copyWith(isPlaying: false);
    }
    final delegate = testDelegate;
    if (delegate != null) {
      try {
        await delegate.pause();
      } catch (_) {}
      return;
    }
    try {
      await _methodChannel.invokeMethod<Object?>('pause');
    } on MissingPluginException {
      // 无插件环境安全忽略
    } on PlatformException catch (error) {
      _recordError('pause', error.code);
    }
  }

  /// 跳转当前留声播放进度（毫秒）。
  Future<void> seek(int positionMs) async {
    if (_disposed) return;
    final current = _playbackStateNotifier.value;
    final clamped = current.durationMs > 0
        ? positionMs.clamp(0, current.durationMs)
        : (positionMs < 0 ? 0 : positionMs);
    if (current.playingFileName != null) {
      _playbackStateNotifier.value = current.copyWith(positionMs: clamped);
    }
    final delegate = testDelegate;
    if (delegate != null) {
      try {
        await delegate.seek(clamped);
      } catch (_) {}
      return;
    }
    try {
      await _methodChannel.invokeMethod<Object?>(
        'seek',
        <String, dynamic>{'positionMs': clamped},
      );
    } on MissingPluginException {
      // 无插件环境安全忽略
    } on PlatformException catch (error) {
      _recordError('seek', error.code);
    }
  }

  /// 停止留声播放并释放音频焦点与暗室临时解密缓存。
  Future<void> stopPlayback() async {
    if (_disposed) return;
    _playGeneration++;
    final current = _playbackStateNotifier.value;
    if (current.playingFileName != null || current.isPlaying) {
      _recordPlaybackOutcome(
        kind: VoicePlaybackTerminalKind.stopped,
        voiceFileName: current.playingFileName,
        activeTargetKey: current.activeTargetKey,
        positionMs: current.positionMs,
        durationMs: current.durationMs,
      );
    }
    _playbackStateNotifier.value = VoicePlaybackState.idle;
    final delegate = testDelegate;
    if (delegate != null) {
      try {
        await delegate.stopPlayback();
      } catch (_) {}
      return;
    }
    try {
      await _methodChannel.invokeMethod<Object?>('stop');
    } on MissingPluginException {
      // 无插件环境安全忽略
    } on PlatformException catch (error) {
      _recordError('stop', error.code);
    }
  }

  /// 读取指定合法白名单离线语音文件的原始音频字节（供双人同步端到端加密传输）。
  Future<Uint8List?> readVoiceFileBytes(String voiceFileName) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceFileName)) {
      return null;
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'readVoiceFileBytes',
        <String, dynamic>{'voiceFileName': voiceFileName},
      );
      if (raw is Uint8List && raw.isNotEmpty) return raw;
      if (raw is List && raw.isNotEmpty) {
        return Uint8List.fromList(raw.cast<int>());
      }
      if (raw is Map) {
        final bytes = raw['bytes'];
        if (bytes is Uint8List && bytes.isNotEmpty) return bytes;
        if (bytes is List && bytes.isNotEmpty) {
          return Uint8List.fromList(bytes.cast<int>());
        }
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      _recordError('read_voice_file_bytes', error.code);
      return null;
    }
  }

  /// 将端到端解密后的伴侣语音留声字节安全写入 `user_voice/` 白名单文件（供原生播放器回放）。
  Future<bool> writeVoiceFileBytes(
    String voiceFileName,
    Uint8List bytes,
  ) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceFileName) || bytes.isEmpty) {
      return false;
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'writeVoiceFileBytes',
        <String, dynamic>{'voiceFileName': voiceFileName, 'bytes': bytes},
      );
      return _parseBoolResult(raw, mapKey: 'ok');
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordError('write_voice_file_bytes', error.code);
      return false;
    }
  }

  /// 安全删除指定合法白名单语音文件（若正在播放该文件先自动停播）。
  Future<bool> deleteVoiceFile(String voiceFileName) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceFileName)) {
      return false;
    }
    if (_playbackStateNotifier.value.playingFileName == voiceFileName) {
      await stopPlayback();
    }
    final delegate = testDelegate;
    if (delegate != null) {
      try {
        return await delegate.deleteVoiceFile(voiceFileName);
      } catch (_) {
        return false;
      }
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'deleteVoiceFile',
        <String, dynamic>{'voiceFileName': voiceFileName},
      );
      return _parseBoolResult(raw, mapKey: 'ok');
    } on MissingPluginException {
      return false;
    } on PlatformException catch (error) {
      _recordError('delete_voice_file', error.code);
      return false;
    }
  }

  /// 纯离线提取指定公开留声文件的归一化振幅包络（默认 36 段 `[0.12..1.0]`，含原生 2 秒超时保护）。
  Future<List<double>?> extractVoiceWaveform(
    String voiceFileName, {
    int barCount = 36,
    int timeoutMs = 2000,
  }) async {
    final cleanName = voiceFileName.trim();
    if (cleanName.isEmpty ||
        cleanName.contains('..') ||
        cleanName.contains('/') ||
        cleanName.contains('\\')) {
      return null;
    }
    final safeBars = barCount.clamp(8, 64).toInt();
    final safeTimeout = timeoutMs.clamp(100, 5000).toInt();
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'extractWaveform',
        <String, dynamic>{
          'voiceFileName': cleanName,
          'barCount': safeBars,
          'timeoutMs': safeTimeout,
        },
      );
      if (raw is! Map || raw['ok'] != true) return null;
      final rawBars = raw['bars'];
      if (rawBars is! List || rawBars.isEmpty) return null;
      final parsed = <double>[];
      for (final item in rawBars) {
        if (item is num && item.isFinite) {
          parsed.add(item.toDouble().clamp(0.12, 1.0).toDouble());
        }
      }
      if (parsed.isEmpty) return null;
      return List<double>.unmodifiable(parsed);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      _recordError('extract_waveform', error.code);
      return null;
    } catch (_) {
      return null;
    }
  }

  /// 若 [voiceFileName] 不再被 [referencedFileNames] 引用，则安全删除其本地文件。
  Future<bool> deleteVoiceFileIfUnreferenced(
    String voiceFileName, {
    Set<String> referencedFileNames = const <String>{},
  }) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceFileName)) {
      return false;
    }
    if (referencedFileNames.contains(voiceFileName)) {
      return false;
    }
    return deleteVoiceFile(voiceFileName);
  }

  /// 清理 `user_voice/` 目录下未被 [referencedFileNames] 引用的孤儿语音文件，返回删除数。
  Future<int> pruneOrphanVoiceFiles(Set<String> referencedFileNames) async {
    final validRefs = referencedFileNames
        .where(VoiceNoteAttachment.isValidFileName)
        .toSet();
    final delegate = testDelegate;
    if (delegate != null) {
      try {
        return await delegate.pruneOrphanVoiceFiles(validRefs);
      } catch (_) {
        return 0;
      }
    }
    try {
      final raw = await _methodChannel.invokeMethod<Object?>(
        'pruneOrphanVoiceFiles',
        <String, dynamic>{
          'referencedFileNames': validRefs.toList(growable: false),
        },
      );
      if (raw is num && raw.isFinite && raw >= 0) {
        return raw.toInt();
      }
      if (raw is Map) {
        final count = raw['deletedCount'] ?? raw['count'];
        if (count is num && count.isFinite && count >= 0) {
          return count.toInt();
        }
      }
      return 0;
    } on MissingPluginException {
      return 0;
    } on PlatformException catch (error) {
      _recordError('prune_orphan_voice_files', error.code);
      return 0;
    }
  }

  @visibleForTesting
  void handleNativeEventForTesting(Object? rawEvent) {
    _handleNativeEvent(rawEvent);
  }

  void _handleNativeEvent(Object? rawEvent) {
    if (_disposed) return;
    if (rawEvent is! Map) return;
    final type = rawEvent['type']?.toString().trim() ?? '';
    switch (type) {
      case 'amplitude':
        final current = _recordStateNotifier.value;
        if (!current.isRecording) return;
        final rawLevel = rawEvent['level'];
        final level = rawLevel is num && rawLevel.isFinite
            ? rawLevel.toDouble().clamp(0.05, 1.0).toDouble()
            : 0.08;
        final rawElapsed = rawEvent['elapsedMs'];
        final elapsedMs = rawElapsed is num && rawElapsed.isFinite && rawElapsed >= 0
            ? rawElapsed.toInt()
            : current.elapsedMs;
        final nextBars = List<double>.of(current.liveBars);
        if (nextBars.length >= VoiceNoteAttachment.defaultBarCount) {
          nextBars.removeAt(0);
        }
        nextBars.add(level);
        while (nextBars.length < VoiceNoteAttachment.defaultBarCount) {
          nextBars.insert(0, 0.08);
        }
        _recordStateNotifier.value = current.copyWith(
          elapsedMs: elapsedMs,
          currentLevel: level,
          liveBars: nextBars,
          clearErrorCode: true,
        );
        break;
      case 'record_auto_stopped':
        final prevTarget = _recordStateNotifier.value.activeTargetKey;
        final note = _parseAttachmentFromNativeMap(
          rawEvent,
          authorLabel: _pendingAuthorLabel,
        );
        if (note != null) {
          _recordStateNotifier.value = VoiceRecordState(
            isRecording: false,
            elapsedMs: note.durationMs,
            currentLevel: 0.0,
            liveBars: note.waveformBars,
            activeTargetKey: prevTarget,
            autoStoppedNote: note,
          );
          if (!_autoStoppedController.isClosed) {
            _autoStoppedController.add((targetKey: prevTarget, note: note));
          }
        } else {
          final code = _sanitizeErrorCode(
            rawEvent['errorCode']?.toString(),
            fallback: 'record_failed',
          );
          _recordStateNotifier.value = VoiceRecordState(
            isRecording: false,
            activeTargetKey: prevTarget,
            errorCode: code,
          );
        }
        break;
      case 'record_cancelled':
        final rawReason = rawEvent['reason']?.toString().trim();
        final String? safeErrorCode =
            (rawReason != null &&
                rawReason.isNotEmpty &&
                rawReason != 'cancelled' &&
                rawReason != 'disposed' &&
                rawReason != 'host_paused')
            ? _sanitizeErrorCode(rawReason, fallback: 'record_cancelled')
            : null;
        _recordStateNotifier.value = safeErrorCode == null
            ? VoiceRecordState.idle
            : VoiceRecordState(
                isRecording: false,
                errorCode: safeErrorCode,
              );
        break;
      case 'playback_progress':
        final current = _playbackStateNotifier.value;
        if (current.playingFileName == null) return;
        final eventFile = rawEvent['voiceFileName']?.toString().trim();
        if (eventFile != null &&
            eventFile.isNotEmpty &&
            eventFile != current.playingFileName) {
          return;
        }
        final rawDuration = rawEvent['durationMs'];
        final durationMs =
            rawDuration is num && rawDuration.isFinite && rawDuration > 0
            ? rawDuration.toInt()
            : current.durationMs;
        final rawPos = rawEvent['positionMs'];
        final pos = rawPos is num && rawPos.isFinite && rawPos >= 0
            ? rawPos.toInt()
            : current.positionMs;
        final clampedPos = durationMs > 0 ? pos.clamp(0, durationMs) : pos;
        final rawPlaying = rawEvent['isPlaying'];
        final isPlaying = rawPlaying is bool ? rawPlaying : current.isPlaying;
        _playbackStateNotifier.value = current.copyWith(
          isPlaying: isPlaying,
          positionMs: clampedPos,
          durationMs: durationMs,
        );
        break;
      case 'playback_completed':
      case 'playback_stopped':
      case 'playback_error':
        final current = _playbackStateNotifier.value;
        final eventFile = rawEvent['voiceFileName']?.toString().trim();
        final currentFile = current.playingFileName;
        if (eventFile == null ||
            eventFile.isEmpty ||
            currentFile == null ||
            eventFile == currentFile) {
          final rawError = rawEvent['errorCode']?.toString().trim();
          final hasErrorCode = rawError != null && rawError.isNotEmpty;
          final rawReason = rawEvent['reason']?.toString().trim();
          final hasNonCompletedReason =
              rawReason != null &&
              rawReason.isNotEmpty &&
              rawReason != 'completed';
          final VoicePlaybackTerminalKind terminalKind;
          if (type == 'playback_error' || hasErrorCode) {
            terminalKind = VoicePlaybackTerminalKind.error;
          } else if (type == 'playback_stopped' || hasNonCompletedReason) {
            terminalKind = VoicePlaybackTerminalKind.stopped;
          } else {
            terminalKind = VoicePlaybackTerminalKind.completed;
          }
          final rawDuration = rawEvent['durationMs'];
          final durationMs =
              rawDuration is num && rawDuration.isFinite && rawDuration > 0
              ? rawDuration.toInt()
              : current.durationMs;
          final rawPos = rawEvent['positionMs'];
          final int positionMs;
          if (rawPos is num && rawPos.isFinite && rawPos >= 0) {
            positionMs = durationMs > 0
                ? rawPos.toInt().clamp(0, durationMs)
                : rawPos.toInt();
          } else if (terminalKind == VoicePlaybackTerminalKind.completed &&
              durationMs > 0) {
            positionMs = durationMs;
          } else {
            positionMs = current.positionMs;
          }
          final resolvedFileName =
              (eventFile != null && eventFile.isNotEmpty)
              ? eventFile
              : currentFile;
          final resolvedErrorCode =
              terminalKind == VoicePlaybackTerminalKind.error
              ? _sanitizeErrorCode(rawError, fallback: 'playback_failed')
              : null;
          _recordPlaybackOutcome(
            kind: terminalKind,
            voiceFileName: resolvedFileName,
            activeTargetKey: current.activeTargetKey,
            positionMs: positionMs,
            durationMs: durationMs,
            errorCode: resolvedErrorCode,
          );
          _playbackStateNotifier.value = VoicePlaybackState.idle;
        }
        break;
    }
  }

  /// 释放非全局独占实例的事件订阅、广播流与 Notifier。
  ///
  /// 全局共享单例 [VoiceNoteService.instance] 默认拒绝普通页面调用销毁，
  /// 防止单个页面退出后误伤其他页面的语音播放/录音状态；仅应用终结或受控测试可显式传 `allowSingleton: true`。
  Future<void> dispose({bool allowSingleton = false}) async {
    if (_disposed) return;
    if (_isGlobalSingleton && !allowSingleton) {
      return;
    }
    _disposed = true;
    _playGeneration++;
    final sub = _eventSubscription;
    _eventSubscription = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {
        // 取消原生事件订阅失败不阻断释放。
      }
    }
    if (!_autoStoppedController.isClosed) {
      await _autoStoppedController.close();
    }
    _recordStateNotifier.dispose();
    _playbackStateNotifier.dispose();
    _lastPlaybackOutcomeNotifier.dispose();
  }

  /// 重置内部状态、取消事件订阅并清除测试委托，仅用于单元测试隔离。
  @visibleForTesting
  void resetForTesting() {
    if (_disposed) return;
    unawaited(_eventSubscription?.cancel());
    _eventSubscription = null;
    testDelegate = null;
    _pendingAuthorLabel = '';
    _playGeneration++;
    _playbackOutcomeSeq = 0;
    _recordStateNotifier.value = VoiceRecordState.idle;
    _playbackStateNotifier.value = VoicePlaybackState.idle;
    _lastPlaybackOutcomeNotifier.value = null;
  }

  static VoiceNoteAttachment? _parseAttachmentFromNativeMap(
    Map<Object?, Object?> raw, {
    required String authorLabel,
  }) {
    final fileName = raw['voiceFileName']?.toString() ?? '';
    if (!VoiceNoteAttachment.isValidFileName(fileName)) return null;
    final rawDuration = raw['durationMs'];
    if (rawDuration is! num || !rawDuration.isFinite) return null;
    final durationMs = rawDuration.round();
    if (durationMs < VoiceNoteAttachment.minDurationMs) return null;
    final clampedDuration = durationMs.clamp(
      VoiceNoteAttachment.minDurationMs,
      VoiceNoteAttachment.maxDurationMs,
    );

    final rawBars = raw['waveformBars'];
    final numBars = <num>[];
    if (rawBars is List) {
      for (final item in rawBars) {
        if (item is num && item.isFinite) {
          numBars.add(item);
        }
      }
    }
    final waveformBars = VoiceNoteAttachment.normalizeWaveform(
      numBars,
      targetBars: VoiceNoteAttachment.defaultBarCount,
    );

    final rawRecordedAt = raw['recordedAtMs'];
    final recordedAtMs =
        rawRecordedAt is num && rawRecordedAt.isFinite && rawRecordedAt > 0
        ? rawRecordedAt.toInt()
        : DateTime.now().millisecondsSinceEpoch;

    final rawSha = raw['sha256']?.toString().trim() ?? '';
    final rawSize = raw['fileSizeBytes'];
    final fileSizeBytes =
        rawSize is num && rawSize.isFinite && rawSize >= 0
        ? rawSize.toInt()
        : 0;

    return VoiceNoteAttachment(
      voiceFileName: fileName,
      durationMs: clampedDuration,
      waveformBars: waveformBars,
      recordedAtMs: recordedAtMs,
      authorLabel: authorLabel.trim(),
      sha256: rawSha.isNotEmpty ? rawSha : null,
      fileSizeBytes: fileSizeBytes,
    );
  }

  static bool _parseBoolResult(Object? raw, {required String mapKey}) {
    if (raw is bool) return raw;
    if (raw is Map) {
      return raw[mapKey] == true || raw['ok'] == true;
    }
    return false;
  }

  static ({bool ok, String? errorCode}) _parseOkAndError(
    Object? raw, {
    required String fallbackError,
  }) {
    if (raw is bool) {
      return (ok: raw, errorCode: raw ? null : fallbackError);
    }
    if (raw is Map) {
      final ok = raw['ok'] == true;
      if (ok) return (ok: true, errorCode: null);
      return (
        ok: false,
        errorCode: _sanitizeErrorCode(
          raw['errorCode']?.toString(),
          fallback: fallbackError,
        ),
      );
    }
    return (ok: false, errorCode: fallbackError);
  }

  static String _sanitizeErrorCode(String? raw, {required String fallback}) {
    return DiagnosticLogService.sanitizeToken(raw ?? '', fallback: fallback);
  }

  static void _recordError(String action, String rawCode) {
    DiagnosticLogService.instance.record(
      module: 'voice_note',
      action: action,
      code: DiagnosticLogService.sanitizeToken(rawCode, fallback: 'io_error'),
    );
  }
}
