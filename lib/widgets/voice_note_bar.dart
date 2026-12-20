import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/voice_note_model.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'spring_pressable.dart';

/// 极净纯色留声录音与 28 柱声波播放条（用于明信片背面悄悄话与时光胶囊双入口）。
///
/// - 严格遵循 60-30-10 纯色美学、0.6px 细描边与 `ThemeTypography.monoMetaStyle` 等宽时长；
/// - 覆盖未录态 / 录制态（实时 28 柱呼吸声波 + 倒计时）/ 已录态（逐根点亮 + 拖拽 Seek）/ 权限拒绝温润降级；
/// - `320×568 @1.5x` 极端窄屏与大字号下自适应单/双行布局，确保零溢出。
class VoiceNoteRecorderPlayerBar extends StatefulWidget {
  const VoiceNoteRecorderPlayerBar({
    super.key,
    required this.theme,
    required this.targetKey,
    this.note,
    this.readOnly = false,
    this.compact = false,
    this.isVault = false,
    this.vaultId,
    this.authorLabel = '',
    this.emptyHint = '录一段留声（最长 60 秒）',
    this.service,
    this.onSaved,
    this.onDeleted,
    this.onRequestRerecord,
    this.delegateRecordingToParent = false,
  });

  final AdaptivePhotoTheme theme;
  final String targetKey;
  final VoiceNoteAttachment? note;
  final bool readOnly;
  final bool compact;
  final bool isVault;
  final String? vaultId;
  final String authorLabel;
  final String emptyHint;
  final VoiceNoteService? service;
  final ValueChanged<VoiceNoteAttachment>? onSaved;
  final VoidCallback? onDeleted;

  /// 当父级接管统一录音入口（如明信片底部小按钮）时，点击「重录」交由父级启动录音。
  final VoidCallback? onRequestRerecord;

  /// 当为 `true` 时，本组件仅展示已录留声播放条并把录音状态机与自动保存全权交由父级控制，
  /// 避免与父级紧凑录音条重复弹出录音面板或重复触发 `onSaved`。
  final bool delegateRecordingToParent;

  @override
  State<VoiceNoteRecorderPlayerBar> createState() =>
      _VoiceNoteRecorderPlayerBarState();
}

enum _VoiceBarNoticeKind { permissionDenied, tooShort, error }

class _VoiceNoteRecorderPlayerBarState extends State<VoiceNoteRecorderPlayerBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  VoiceNoteService get _service => widget.service ?? VoiceNoteService.instance;

  bool _busy = false;
  int _recordOwnerGeneration = 0;
  bool _pendingRerecord = false;
  _VoiceBarNoticeKind? _noticeKind;
  String? _noticeText;
  String? _lastHandledAutoFileName;
  StreamSubscription<({String? targetKey, VoiceNoteAttachment note})>?
  _autoStoppedSub;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    _attachService(_service);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulseForRecordState(_service.recordStateNotifier.value);
  }

  void _attachService(VoiceNoteService service) {
    service.recordStateNotifier.addListener(_onRecordStateChanged);
    if (!widget.delegateRecordingToParent) {
      _autoStoppedSub = service.autoStoppedStream.listen((event) {
        if (!mounted) return;
        if (event.targetKey == widget.targetKey) {
          handleAutoCompletedNote(event.note);
        }
      });
    }
  }

  void _detachService(VoiceNoteService service) {
    service.recordStateNotifier.removeListener(_onRecordStateChanged);
    unawaited(_autoStoppedSub?.cancel());
    _autoStoppedSub = null;
  }

  @override
  void didUpdateWidget(covariant VoiceNoteRecorderPlayerBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldService = oldWidget.service ?? VoiceNoteService.instance;
    final nextService = _service;
    if (!identical(oldService, nextService) ||
        oldWidget.targetKey != widget.targetKey) {
      _recordOwnerGeneration++;
    }
    if (!identical(oldService, nextService) ||
        oldWidget.delegateRecordingToParent !=
            widget.delegateRecordingToParent) {
      _detachService(oldService);
      _attachService(nextService);
    }
    if (oldWidget.targetKey != widget.targetKey) {
      if (oldService.playbackStateNotifier.value.activeTargetKey ==
          oldWidget.targetKey) {
        unawaited(oldService.stopPlayback());
      }
      if (!widget.delegateRecordingToParent &&
          oldService.recordStateNotifier.value.isRecording &&
          oldService.recordStateNotifier.value.activeTargetKey ==
              oldWidget.targetKey) {
        unawaited(oldService.cancelRecording());
      }
      _pendingRerecord = false;
      _noticeKind = null;
      _noticeText = null;
      _lastHandledAutoFileName = null;
    }
    _syncPulseForRecordState(_service.recordStateNotifier.value);
  }

  @override
  void dispose() {
    _recordOwnerGeneration++;
    _detachService(_service);
    if (!widget.delegateRecordingToParent &&
        _service.recordStateNotifier.value.isRecording &&
        _service.recordStateNotifier.value.activeTargetKey ==
            widget.targetKey) {
      unawaited(_service.cancelRecording());
    }
    if (_service.playbackStateNotifier.value.activeTargetKey ==
        widget.targetKey) {
      unawaited(_service.stopPlayback());
    }
    _pulseCtrl.dispose();
    super.dispose();
  }

  void _onRecordStateChanged() {
    if (!mounted) return;
    final state = _service.recordStateNotifier.value;
    _syncPulseForRecordState(state);
    if (widget.delegateRecordingToParent) return;
    if (state.activeTargetKey == widget.targetKey && !state.isRecording) {
      final autoNote = state.autoStoppedNote;
      if (autoNote != null) {
        handleAutoCompletedNote(autoNote);
        return;
      }
      if (state.errorCode == 'permission_denied') {
        _showNotice(
          _VoiceBarNoticeKind.permissionDenied,
          '未开启麦克风权限，你仍可写下文字悄悄话或信件',
        );
      } else if (state.errorCode == 'too_short') {
        _showNotice(_VoiceBarNoticeKind.tooShort, '按住或录制满 1 秒即可留存');
      }
    }
  }

  void _syncPulseForRecordState(VoiceRecordState state) {
    final bool recordingSelf =
        !widget.delegateRecordingToParent &&
        state.isRecording &&
        state.activeTargetKey == widget.targetKey;
    final bool reduceMotion = mounted && AppMotion.reduceMotionOf(context);
    if (recordingSelf && !reduceMotion) {
      if (!_pulseCtrl.isAnimating) {
        _pulseCtrl.repeat(reverse: true);
      }
    } else if (_pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
      _pulseCtrl.value = 0.0;
    }
  }

  void _showNotice(_VoiceBarNoticeKind kind, String text) {
    if (!mounted) return;
    setState(() {
      _noticeKind = kind;
      _noticeText = text;
    });
  }

  void _clearNotice() {
    if (_noticeKind == null && _noticeText == null) return;
    if (!mounted) return;
    setState(() {
      _noticeKind = null;
      _noticeText = null;
    });
  }

  Future<void> _startRecording({bool isRerecord = false}) async {
    if (_busy || widget.readOnly) return;
    final ownerGeneration = _recordOwnerGeneration;
    final service = _service;
    final targetKey = widget.targetKey;
    _clearNotice();
    _lastHandledAutoFileName = null;
    setState(() {
      _busy = true;
      _pendingRerecord = isRerecord;
    });
    try {
      V3HapticsBridge.trigger('light_tap');
      await service.stopPlayback();
      if (!mounted || ownerGeneration != _recordOwnerGeneration) return;
      final granted = await service.requestPermission();
      if (!mounted || ownerGeneration != _recordOwnerGeneration) return;
      if (!granted) {
        _pendingRerecord = false;
        _showNotice(
          _VoiceBarNoticeKind.permissionDenied,
          '未开启麦克风权限，你仍可写下文字悄悄话或信件',
        );
        return;
      }
      final res = await service.startRecording(
        targetKey: targetKey,
        maxDurationMs: VoiceNoteAttachment.maxDurationMs,
        authorLabel: widget.authorLabel.trim(),
        isCurrent: () => mounted && ownerGeneration == _recordOwnerGeneration,
      );
      if (!mounted || ownerGeneration != _recordOwnerGeneration) return;
      if (!res.ok) {
        _pendingRerecord = false;
        if (res.errorCode == 'permission_denied') {
          _showNotice(
            _VoiceBarNoticeKind.permissionDenied,
            '未开启麦克风权限，你仍可写下文字悄悄话或信件',
          );
        } else {
          _showNotice(
            _VoiceBarNoticeKind.error,
            '当前暂无法启动麦克风，你仍可写下文字悄悄话或信件',
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _stopRecording() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      final res = await _service.stopRecording(
        authorLabel: widget.authorLabel.trim(),
      );
      if (!mounted) return;
      _pendingRerecord = false;
      if (res.ok && res.note != null) {
        _clearNotice();
        _lastHandledAutoFileName = res.note!.voiceFileName;
        widget.onSaved?.call(res.note!);
      } else if (res.errorCode == 'too_short') {
        _showNotice(_VoiceBarNoticeKind.tooShort, '按住或录制满 1 秒即可留存');
      } else if (res.errorCode == 'permission_denied') {
        _showNotice(
          _VoiceBarNoticeKind.permissionDenied,
          '未开启麦克风权限，你仍可写下文字悄悄话或信件',
        );
      } else {
        _showNotice(_VoiceBarNoticeKind.error, '留声保存未完成，请再试一次');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _cancelRecording() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _pendingRerecord = false;
    });
    try {
      V3HapticsBridge.trigger('light_tap');
      await _service.cancelRecording();
      if (mounted) _clearNotice();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _togglePlayback(
    VoiceNoteAttachment note,
    VoicePlaybackState playback,
  ) async {
    V3HapticsBridge.trigger('light_tap');
    final bool isActiveTarget =
        playback.activeTargetKey == widget.targetKey &&
        playback.playingFileName == note.voiceFileName;
    if (isActiveTarget && playback.isPlaying) {
      await _service.pause();
      return;
    }
    final int? resumePos =
        (isActiveTarget &&
            playback.positionMs > 0 &&
            playback.positionMs <
                (playback.durationMs > 0 ? playback.durationMs : note.durationMs) -
                    200)
        ? playback.positionMs
        : null;
    await _service.play(
      note,
      targetKey: widget.targetKey,
      startPositionMs: resumePos,
      isVault: widget.isVault,
      vaultId: widget.vaultId,
    );
  }

  Future<void> _seekToFraction(
    VoiceNoteAttachment note,
    VoicePlaybackState playback,
    double fraction,
  ) async {
    final clamped = fraction.clamp(0.0, 1.0);
    final totalMs =
        (playback.activeTargetKey == widget.targetKey &&
            playback.durationMs > 0)
        ? playback.durationMs
        : note.durationMs;
    final targetMs = (totalMs * clamped).round().clamp(0, totalMs);
    final bool isActiveTarget =
        playback.activeTargetKey == widget.targetKey &&
        playback.playingFileName == note.voiceFileName;
    if (isActiveTarget) {
      await _service.seek(targetMs);
    } else {
      await _service.play(
        note,
        targetKey: widget.targetKey,
        startPositionMs: targetMs,
        isVault: widget.isVault,
        vaultId: widget.vaultId,
      );
    }
  }

  Future<void> _handleRerecordTap() async {
    if (_busy || widget.readOnly) return;
    if (widget.onRequestRerecord != null) {
      V3HapticsBridge.trigger('light_tap');
      final pb = _service.playbackStateNotifier.value;
      if (pb.activeTargetKey == widget.targetKey ||
          (widget.note != null &&
              pb.playingFileName == widget.note!.voiceFileName)) {
        await _service.stopPlayback();
      }
      _clearNotice();
      widget.onRequestRerecord!.call();
      return;
    }
    await _startRecording(isRerecord: true);
  }

  Future<void> _handleDelete() async {
    if (_busy || widget.readOnly) return;
    V3HapticsBridge.trigger('light_tap');
    final pb = _service.playbackStateNotifier.value;
    if (pb.activeTargetKey == widget.targetKey ||
        (widget.note != null &&
            pb.playingFileName == widget.note!.voiceFileName)) {
      await _service.stopPlayback();
    }
    _lastHandledAutoFileName = null;
    _clearNotice();
    widget.onDeleted?.call();
  }

  void handleAutoCompletedNote(VoiceNoteAttachment note) {
    if (!mounted) return;
    if (_lastHandledAutoFileName == note.voiceFileName) return;
    _lastHandledAutoFileName = note.voiceFileName;
    _pendingRerecord = false;
    _clearNotice();
    final withAuthor =
        note.authorLabel.trim().isEmpty && widget.authorLabel.trim().isNotEmpty
        ? note.copyWith(authorLabel: widget.authorLabel.trim())
        : note;
    widget.onSaved?.call(withAuthor);
  }

  static String _formatClockMs(int ms, {bool floorAtZero = false}) {
    final clamped = ms < 0 ? 0 : ms;
    final totalSecs = floorAtZero
        ? (clamped ~/ 1000)
        : math.max(1, clamped ~/ 1000);
    final mins = totalSecs ~/ 60;
    final secs = totalSecs % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<VoiceRecordState>(
      valueListenable: _service.recordStateNotifier,
      builder: (context, recordState, _) {
        final bool isRecordingSelf =
            recordState.isRecording &&
            recordState.activeTargetKey == widget.targetKey;
        final note = widget.note;

        if (widget.delegateRecordingToParent) {
          if (note == null) {
            return const SizedBox.shrink();
          }
          final playbackBar = ValueListenableBuilder<VoicePlaybackState>(
            valueListenable: _service.playbackStateNotifier,
            builder: (context, playbackState, _) {
              return _buildPlaybackCard(context, note, playbackState);
            },
          );
          if (isRecordingSelf) {
            return IgnorePointer(
              child: Opacity(opacity: 0.48, child: playbackBar),
            );
          }
          return playbackBar;
        }

        if (widget.readOnly && note == null && !isRecordingSelf) {
          return const SizedBox.shrink();
        }

        final Widget primaryBar;
        if (isRecordingSelf) {
          primaryBar = _buildRecordingCard(context, recordState);
        } else if (note != null && !_pendingRerecord) {
          primaryBar = ValueListenableBuilder<VoicePlaybackState>(
            valueListenable: _service.playbackStateNotifier,
            builder: (context, playbackState, _) {
              return _buildPlaybackCard(context, note, playbackState);
            },
          );
        } else {
          primaryBar = _buildEmptyRecordPill(context);
        }

        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            primaryBar,
            if (_noticeText != null && _noticeKind != null) ...<Widget>[
              const SizedBox(height: 8),
              _buildNoticeBanner(context, _noticeKind!, _noticeText!),
            ],
          ],
        );
      },
    );
  }

  Widget _buildEmptyRecordPill(BuildContext context) {
    final theme = widget.theme;
    final compact = widget.compact;
    return Semantics(
      button: true,
      label: widget.emptyHint,
      child: SpringPressable(
        key: const Key('voice_note_record_btn'),
        onTap: _busy ? null : () => _startRecording(isRerecord: false),
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 12 : 14,
            vertical: compact ? 8 : 9.5,
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                Icons.mic_none_rounded,
                size: compact ? 15 : 16,
                color: theme.accent,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  widget.emptyHint,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textPrimary,
                    fontSize: compact ? 11.8 : 12.4,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRecordingCard(BuildContext context, VoiceRecordState state) {
    final theme = widget.theme;
    final compact = widget.compact;
    final elapsedText = _formatClockMs(state.elapsedMs, floorAtZero: true);
    const maxText = '01:00';
    final List<double> bars = state.liveBars.isNotEmpty
        ? VoiceNoteAttachment.normalizeWaveform(
            state.liveBars,
            targetBars: VoiceNoteAttachment.defaultBarCount,
          )
        : List<double>.filled(
            VoiceNoteAttachment.defaultBarCount,
            state.currentLevel.clamp(0.08, 1.0),
          );

    return Container(
      key: const Key('voice_note_recording_panel'),
      padding: EdgeInsets.fromLTRB(
        compact ? 11 : 13,
        compact ? 9 : 11,
        compact ? 11 : 13,
        compact ? 9 : 10,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.52),
          width: 0.6,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _pulseCtrl,
                  builder: (context, _) {
                    final alpha = 0.45 + 0.55 * _pulseCtrl.value;
                    return Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.dangerColor.withValues(alpha: alpha),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: compact ? 22 : 26,
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: VoiceWaveformPainter(
                        bars: bars,
                        progress: 1.0,
                        activeColor: theme.accent,
                        inactiveColor: theme.textSecondary.withValues(
                          alpha: 0.24,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$elapsedText / $maxText',
                maxLines: 1,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textPrimary,
                  fontSize: compact ? 10.6 : 11.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  state.elapsedMs < VoiceNoteAttachment.minDurationMs
                      ? '录制满 1 秒即可留存'
                      : '正在留声…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: compact ? 10.6 : 11.2,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SpringPressable(
                key: const Key('voice_note_cancel_btn'),
                onTap: _busy ? null : _cancelRecording,
                borderRadius: 999,
                rippleColor: theme.textSecondary,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 10 : 12,
                    vertical: 5.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.surfaceSecondary,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.6,
                    ),
                  ),
                  child: Text(
                    '取消',
                    maxLines: 1,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: compact ? 11.2 : 11.8,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              SpringPressable(
                key: const Key('voice_note_stop_btn'),
                onTap: _busy ? null : _stopRecording,
                borderRadius: 999,
                rippleColor: theme.onAccent,
                child: Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 11 : 14,
                    vertical: 5.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.controlActiveBg,
                  ),
                  child: Text(
                    '完成',
                    maxLines: 1,
                    style: ThemeTypography.metaStyle(
                      color: theme.controlActiveFg,
                      fontSize: compact ? 11.2 : 11.8,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildPlaybackCard(
    BuildContext context,
    VoiceNoteAttachment note,
    VoicePlaybackState playback,
  ) {
    final theme = widget.theme;
    final compact = widget.compact;
    final bool isActiveTarget =
        playback.activeTargetKey == widget.targetKey &&
        playback.playingFileName == note.voiceFileName;
    final bool isPlaying = isActiveTarget && playback.isPlaying;
    final double progress = isActiveTarget
        ? playback.progress.clamp(0.0, 1.0)
        : 0.0;
    final String timeLabel = (isActiveTarget && playback.positionMs > 0)
        ? _formatClockMs(playback.positionMs, floorAtZero: true)
        : note.formattedDuration;
    final bars = note.waveformBars.length == VoiceNoteAttachment.defaultBarCount
        ? note.waveformBars
        : VoiceNoteAttachment.normalizeWaveform(
            note.waveformBars,
            targetBars: VoiceNoteAttachment.defaultBarCount,
          );

    return LayoutBuilder(
      builder: (context, constraints) {
        final bool stackEditRow =
            !widget.readOnly && (compact || constraints.maxWidth < 332);
        return Container(
          key: const Key('voice_note_player_panel'),
          padding: EdgeInsets.fromLTRB(
            compact ? 10 : 12,
            compact ? 8.5 : 10,
            compact ? 10 : 12,
            stackEditRow ? (compact ? 2.5 : 4) : (compact ? 8.5 : 10),
          ),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: isPlaying
                  ? theme.accent.withValues(alpha: 0.45)
                  : theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: isPlaying ? '暂停留声' : '播放留声',
                    onTap: () => _togglePlayback(note, playback),
                    child: SpringPressable(
                      key: const Key('voice_note_play_btn'),
                      onTap: () => _togglePlayback(note, playback),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        width: compact ? 30 : 34,
                        height: compact ? 30 : 34,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isPlaying
                              ? theme.accent
                              : theme.surfaceSecondary,
                          border: Border.all(
                            color: isPlaying
                                ? theme.accent
                                : theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Icon(
                          isPlaying
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: compact ? 17 : 19,
                          color: isPlaying ? theme.onAccent : theme.accent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: _InteractiveWaveformScrubber(
                      bars: bars,
                      progress: progress,
                      height: compact ? 22 : 26,
                      activeColor: theme.accent,
                      inactiveColor: theme.textSecondary.withValues(
                        alpha: 0.26,
                      ),
                      onSeekFraction: (frac) =>
                          _seekToFraction(note, playback, frac),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    timeLabel,
                    maxLines: 1,
                    style: ThemeTypography.monoMetaStyle(
                      color: isPlaying ? theme.accent : theme.textSecondary,
                      fontSize: compact ? 10.8 : 11.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!widget.readOnly && !stackEditRow) ...<Widget>[
                    const SizedBox(width: 6),
                    _buildInlineActionIcon(
                      key: const Key('voice_note_rerecord_btn'),
                      icon: Icons.mic_none_rounded,
                      tooltip: '重录留声',
                      color: theme.textSecondary,
                      onTap: _handleRerecordTap,
                    ),
                    const SizedBox(width: 10),
                    _buildInlineActionIcon(
                      key: const Key('voice_note_delete_btn'),
                      icon: Icons.delete_outline_rounded,
                      tooltip: '删除留声',
                      color: theme.dangerColor,
                      onTap: _handleDelete,
                    ),
                  ],
                ],
              ),
              if (stackEditRow) ...<Widget>[
                const SizedBox(height: 2),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        note.authorLabel.trim().isNotEmpty
                            ? '留声 · ${note.authorLabel.trim()}'
                            : '已留存一段声音',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 10.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Semantics(
                      button: true,
                      excludeSemantics: true,
                      label: '重录留声',
                      onTap: _handleRerecordTap,
                      child: GestureDetector(
                        key: const Key('voice_note_rerecord_btn'),
                        behavior: HitTestBehavior.opaque,
                        onTap: _handleRerecordTap,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 40,
                            minHeight: 40,
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Text(
                                '重录',
                                maxLines: 1,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Semantics(
                      button: true,
                      excludeSemantics: true,
                      label: '删除留声',
                      onTap: _handleDelete,
                      child: GestureDetector(
                        key: const Key('voice_note_delete_btn'),
                        behavior: HitTestBehavior.opaque,
                        onTap: _handleDelete,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 40,
                            minHeight: 40,
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                              ),
                              child: Text(
                                '删除',
                                maxLines: 1,
                                style: ThemeTypography.metaStyle(
                                  color: theme.dangerColor,
                                  fontSize: 10.8,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ] else if (widget.readOnly &&
                  note.authorLabel.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 5),
                Text(
                  '留声 · ${note.authorLabel.trim()}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.6,
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildInlineActionIcon({
    required Key key,
    required IconData icon,
    required String tooltip,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: tooltip,
        onTap: onTap,
      child: Tooltip(
        message: tooltip,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: 40,
            height: 40,
            child: Center(
              child: Icon(icon, size: 16, color: color),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNoticeBanner(
    BuildContext context,
    _VoiceBarNoticeKind kind,
    String text,
  ) {
    final theme = widget.theme;
    final Key bannerKey = switch (kind) {
      _VoiceBarNoticeKind.permissionDenied => const Key(
        'voice_note_permission_banner',
      ),
      _VoiceBarNoticeKind.tooShort => const Key('voice_note_short_notice'),
      _VoiceBarNoticeKind.error => const Key('voice_note_error_notice'),
    };
    final IconData icon = switch (kind) {
      _VoiceBarNoticeKind.permissionDenied => Icons.mic_off_outlined,
      _VoiceBarNoticeKind.tooShort => Icons.schedule_rounded,
      _VoiceBarNoticeKind.error => Icons.info_outline_rounded,
    };

    return Container(
      key: bannerKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.surfaceSecondary,
        border: Border.all(
          color: theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Icon(icon, size: 14, color: theme.accent),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textPrimary,
                fontSize: 11.2,
                height: 1.35,
              ),
            ),
          ),
          const SizedBox(width: 4),
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _clearNotice,
            child: Padding(
              padding: const EdgeInsets.all(3),
              child: Icon(
                Icons.close_rounded,
                size: 14,
                color: theme.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InteractiveWaveformScrubber extends StatelessWidget {
  const _InteractiveWaveformScrubber({
    required this.bars,
    required this.progress,
    required this.height,
    required this.activeColor,
    required this.inactiveColor,
    required this.onSeekFraction,
  });

  final List<double> bars;
  final double progress;
  final double height;
  final Color activeColor;
  final Color inactiveColor;
  final ValueChanged<double> onSeekFraction;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '留声播放进度',
      value: '${(progress * 100).round()}%',
      increasedValue: '${((progress + .1).clamp(0.0, 1.0) * 100).round()}%',
      decreasedValue: '${((progress - .1).clamp(0.0, 1.0) * 100).round()}%',
      onIncrease: () => onSeekFraction((progress + .1).clamp(0.0, 1.0)),
      onDecrease: () => onSeekFraction((progress - .1).clamp(0.0, 1.0)),
      child: LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite && constraints.maxWidth > 1
            ? constraints.maxWidth
            : 120.0;
        return GestureDetector(
          key: const Key('voice_note_waveform_scrubber'),
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) {
            final frac = (details.localPosition.dx / width).clamp(0.0, 1.0);
            onSeekFraction(frac);
          },
          onHorizontalDragUpdate: (details) {
            final frac = (details.localPosition.dx / width).clamp(0.0, 1.0);
            onSeekFraction(frac);
          },
          child: SizedBox(
            height: height,
            width: double.infinity,
            child: RepaintBoundary(
              child: CustomPaint(
                painter: VoiceWaveformPainter(
                  bars: bars,
                  progress: progress,
                  activeColor: activeColor,
                  inactiveColor: inactiveColor,
                ),
              ),
            ),
          ),
        );
      },
      ),
    );
  }
}

/// 28 柱圆角声波画笔（供留声播放条与明信片底部实时声波紧凑条共同复用）。
class VoiceWaveformPainter extends CustomPainter {
  const VoiceWaveformPainter({
    required this.bars,
    required this.progress,
    required this.activeColor,
    required this.inactiveColor,
  });

  final List<double> bars;
  final double progress;
  final Color activeColor;
  final Color inactiveColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || bars.isEmpty) return;
    final int count = bars.length;
    final double slotWidth = size.width / count;
    final double barWidth = (slotWidth * 0.52).clamp(1.6, 3.2);
    final double centerY = size.height * 0.5;
    final double minBarH = math.max(3.0, size.height * 0.14);
    final double maxBarH = math.max(minBarH + 2.0, size.height * 0.92);
    final int litCount = progress <= 0.001
        ? 0
        : (progress >= 0.999
              ? count
              : (progress * count).ceil().clamp(1, count));

    final activePaint = Paint()
      ..color = activeColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final inactivePaint = Paint()
      ..color = inactiveColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (var i = 0; i < count; i++) {
      final double level = bars[i].clamp(0.05, 1.0);
      final double h = minBarH + (maxBarH - minBarH) * level;
      final double x = i * slotWidth + (slotWidth - barWidth) * 0.5;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, centerY - h * 0.5, barWidth, h),
        Radius.circular(barWidth * 0.5),
      );
      canvas.drawRRect(rect, i < litCount ? activePaint : inactivePaint);
    }
  }

  @override
  bool shouldRepaint(covariant VoiceWaveformPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.activeColor != activeColor ||
        oldDelegate.inactiveColor != inactiveColor ||
        oldDelegate.bars != bars;
  }
}
