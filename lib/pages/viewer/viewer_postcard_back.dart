import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../models/text_highlight_span.dart';
import '../../models/voice_note_model.dart';
import '../../services/voice_note_service.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/morandi_highlight_text.dart';
import '../../widgets/spring_pressable.dart';
import '../../widgets/voice_note_bar.dart';

enum _PostcardVoiceNoticeKind { permissionDenied, tooShort, error }

/// 背面「悬浮磨砂水晶明信片」：自适应明暗 + 顶部下拉翻回引导 + 杂志引文体悄悄话 + 细下划线输入栏。
///
/// 采用固定拓扑 `Column(Expanded(CustomScrollView) + BottomInputZone)`，确保软键盘弹起/收起或
/// 切换留声录制态时 `TextField` 所在子树永不卸载重建，彻底杜绝键盘秒关丢焦点；
/// 留声入口精简收拢至底部输入栏圆形小按钮（点一下开始录音、再点一下停止保存），未录态信纸中央保持纯净留白。
class FloatingCrystalPostcard extends StatefulWidget {
  const FloatingCrystalPostcard({
    super.key,
    required this.photo,
    required this.whispers,
    required this.activeAuthor,
    required this.authorOptions,
    required this.theme,
    required this.tilt,
    required this.textController,
    required this.scrollController,
    this.focusNode,
    this.disableListScroll = false,
    required this.onAuthorChanged,
    required this.onSubmit,
    required this.onFlipBack,
    required this.onExportPostcard,
    this.onDarkroomInfoTap,
    this.voiceNote,
    this.voiceTargetKey,
    this.voiceNoteService,
    this.onVoiceNoteSaved,
    this.onVoiceNoteDeleted,
    this.cardContainerKey,
    this.topHandleZoneKey,
    this.voiceBarZoneKey,
    this.inputBarZoneKey,
    this.embeddedSpreadMode = false,
    this.isPanelVisible = true,
    this.highlightScopeController,
    this.resolveHighlights,
    this.onUpdateHighlights,
    this.extraHeartListenable,
    this.onHeartTap,
    this.heartButtonKey,
  });

  final PhotoItem photo;
  final List<WhisperNote> whispers;
  final String activeAuthor;
  final List<String> authorOptions;
  final AdaptivePhotoTheme theme;
  final Offset tilt;
  final TextEditingController textController;
  final ScrollController scrollController;
  final FocusNode? focusNode;
  final bool disableListScroll;
  final ValueChanged<String> onAuthorChanged;
  final VoidCallback onSubmit;
  final VoidCallback onFlipBack;
  final VoidCallback onExportPostcard;
  final VoidCallback? onDarkroomInfoTap;
  final VoiceNoteAttachment? voiceNote;
  final String? voiceTargetKey;
  final VoiceNoteService? voiceNoteService;
  final ValueChanged<VoiceNoteAttachment>? onVoiceNoteSaved;
  final VoidCallback? onVoiceNoteDeleted;
  final GlobalKey? cardContainerKey;
  final GlobalKey? topHandleZoneKey;
  final GlobalKey? voiceBarZoneKey;
  final GlobalKey? inputBarZoneKey;
  final bool embeddedSpreadMode;
  final bool isPanelVisible;
  final MorandiHighlightScopeController? highlightScopeController;
  final List<TextHighlightSpan> Function(WhisperNote note)? resolveHighlights;
  final void Function(WhisperNote note, List<TextHighlightSpan> highlights)?
  onUpdateHighlights;
  final ValueListenable<int>? extraHeartListenable;
  final VoidCallback? onHeartTap;
  final GlobalKey? heartButtonKey;

  @override
  State<FloatingCrystalPostcard> createState() =>
      _FloatingCrystalPostcardState();
}

class _FloatingCrystalPostcardState extends State<FloatingCrystalPostcard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;
  MorandiHighlightScopeController? _ownedHighlightScope;
  StreamSubscription<({String? targetKey, VoiceNoteAttachment note})>?
  _autoStoppedSub;
  Timer? _noticeDismissTimer;

  bool _busy = false;
  _PostcardVoiceNoticeKind? _noticeKind;
  String? _noticeText;
  String? _lastHandledAutoFileName;

  MorandiHighlightScopeController get _highlightScope =>
      widget.highlightScopeController ??
      (_ownedHighlightScope ??= MorandiHighlightScopeController());

  VoiceNoteService get _service =>
      widget.voiceNoteService ?? VoiceNoteService.instance;

  String get _resolvedTargetKey =>
      widget.voiceTargetKey ?? 'photo_${widget.photo.id}';

  bool get _canRecordVoice => widget.onVoiceNoteSaved != null;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 960),
    );
    _highlightScope.bindFocusNode(widget.focusNode);
    _attachService(_service);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulseForRecordState(_service.recordStateNotifier.value);
  }

  void _attachService(VoiceNoteService service) {
    service.recordStateNotifier.addListener(_onRecordStateChanged);
    _autoStoppedSub = service.autoStoppedStream.listen((event) {
      if (!mounted || !_canRecordVoice) return;
      if (event.targetKey == _resolvedTargetKey) {
        _handleAutoCompletedNote(event.note);
      }
    });
  }

  void _detachService(VoiceNoteService service) {
    service.recordStateNotifier.removeListener(_onRecordStateChanged);
    unawaited(_autoStoppedSub?.cancel());
    _autoStoppedSub = null;
  }

  @override
  void didUpdateWidget(covariant FloatingCrystalPostcard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldService = oldWidget.voiceNoteService ?? VoiceNoteService.instance;
    final nextService = _service;
    final oldTargetKey =
        oldWidget.voiceTargetKey ?? 'photo_${oldWidget.photo.id}';
    final nextTargetKey = _resolvedTargetKey;

    final oldHighlightScope =
        oldWidget.highlightScopeController ?? _ownedHighlightScope;
    if (!identical(
      oldWidget.highlightScopeController,
      widget.highlightScopeController,
    )) {
      oldHighlightScope?.unbindFocusNode(oldWidget.focusNode);
      if (widget.highlightScopeController != null &&
          _ownedHighlightScope != null) {
        _ownedHighlightScope!.dispose();
        _ownedHighlightScope = null;
      }
      _highlightScope.bindFocusNode(widget.focusNode);
    } else if (!identical(oldWidget.focusNode, widget.focusNode)) {
      _highlightScope.unbindFocusNode(oldWidget.focusNode);
      _highlightScope.bindFocusNode(widget.focusNode);
    }
    if (oldWidget.photo.id != widget.photo.id) {
      _highlightScope.resetForScope();
    } else if ((!oldWidget.disableListScroll && widget.disableListScroll) ||
        (oldWidget.isPanelVisible && !widget.isPanelVisible)) {
      _highlightScope.clearFocus();
    }
    if (!identical(oldService, nextService)) {
      _detachService(oldService);
      _attachService(nextService);
    }
    if (oldTargetKey != nextTargetKey) {
      if (oldService.playbackStateNotifier.value.activeTargetKey ==
          oldTargetKey) {
        unawaited(oldService.stopPlayback());
      }
      if (oldService.recordStateNotifier.value.isRecording &&
          oldService.recordStateNotifier.value.activeTargetKey ==
              oldTargetKey) {
        unawaited(oldService.cancelRecording());
      }
      _noticeDismissTimer?.cancel();
      _noticeDismissTimer = null;
      _noticeKind = null;
      _noticeText = null;
      _lastHandledAutoFileName = null;
    }
    _syncPulseForRecordState(_service.recordStateNotifier.value);
  }

  @override
  void dispose() {
    _noticeDismissTimer?.cancel();
    _noticeDismissTimer = null;
    _highlightScope.unbindFocusNode(widget.focusNode);
    _ownedHighlightScope?.dispose();
    _ownedHighlightScope = null;
    _detachService(_service);
    final rec = _service.recordStateNotifier.value;
    if (rec.isRecording && rec.activeTargetKey == _resolvedTargetKey) {
      unawaited(_service.cancelRecording());
    }
    if (_service.playbackStateNotifier.value.activeTargetKey ==
        _resolvedTargetKey) {
      unawaited(_service.stopPlayback());
    }
    _pulseCtrl.dispose();
    super.dispose();
  }

  void _onRecordStateChanged() {
    if (!mounted) return;
    final state = _service.recordStateNotifier.value;
    _syncPulseForRecordState(state);
    if (!_canRecordVoice) return;
    if (state.activeTargetKey == _resolvedTargetKey && !state.isRecording) {
      final autoNote = state.autoStoppedNote;
      if (autoNote != null) {
        _handleAutoCompletedNote(autoNote);
        return;
      }
      if (state.errorCode == 'permission_denied') {
        _showNotice(
          _PostcardVoiceNoticeKind.permissionDenied,
          '未开启麦克风权限，你仍可写下文字悄悄话',
        );
      } else if (state.errorCode == 'too_short') {
        _showNotice(
          _PostcardVoiceNoticeKind.tooShort,
          '录制满 1 秒即可留存',
          autoDismissAfter: const Duration(seconds: 3),
        );
      }
    }
  }

  void _syncPulseForRecordState(VoiceRecordState state) {
    final bool recordingSelf =
        state.isRecording && state.activeTargetKey == _resolvedTargetKey;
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

  void _showNotice(
    _PostcardVoiceNoticeKind kind,
    String text, {
    Duration? autoDismissAfter,
  }) {
    if (!mounted) return;
    _noticeDismissTimer?.cancel();
    _noticeDismissTimer = null;
    setState(() {
      _noticeKind = kind;
      _noticeText = text;
    });
    if (autoDismissAfter != null) {
      _noticeDismissTimer = Timer(autoDismissAfter, () {
        _noticeDismissTimer = null;
        if (mounted && _noticeKind == kind && _noticeText == text) {
          _clearNotice();
        }
      });
    }
  }

  void _clearNotice() {
    _noticeDismissTimer?.cancel();
    _noticeDismissTimer = null;
    if (_noticeKind == null && _noticeText == null) return;
    if (!mounted) return;
    setState(() {
      _noticeKind = null;
      _noticeText = null;
    });
  }

  void _handleAutoCompletedNote(VoiceNoteAttachment note) {
    if (!mounted) return;
    if (_lastHandledAutoFileName == note.voiceFileName) return;
    _lastHandledAutoFileName = note.voiceFileName;
    _clearNotice();
    final withAuthor =
        note.authorLabel.trim().isEmpty && widget.activeAuthor.trim().isNotEmpty
        ? note.copyWith(authorLabel: widget.activeAuthor.trim())
        : note;
    widget.onVoiceNoteSaved?.call(withAuthor);
  }

  Future<void> _handleVoiceToggleTap() async {
    if (_busy || !_canRecordVoice) return;
    final state = _service.recordStateNotifier.value;
    final bool isRecordingSelf =
        state.isRecording && state.activeTargetKey == _resolvedTargetKey;
    if (isRecordingSelf) {
      await _stopAndSaveRecording();
    } else {
      await _startRecording();
    }
  }

  Future<void> _handleRequestRerecord() async {
    if (_busy || !_canRecordVoice) return;
    _highlightScope.clearFocus();
    final state = _service.recordStateNotifier.value;
    if (state.isRecording && state.activeTargetKey == _resolvedTargetKey) {
      return;
    }
    await _startRecording();
  }

  Future<void> _startRecording() async {
    if (_busy || !_canRecordVoice) return;
    _highlightScope.clearFocus();
    _clearNotice();
    _lastHandledAutoFileName = null;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _busy = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      await _service.stopPlayback();
      final prevRec = _service.recordStateNotifier.value;
      if (prevRec.isRecording && prevRec.activeTargetKey != _resolvedTargetKey) {
        await _service.cancelRecording();
      }
      final granted = await _service.requestPermission();
      if (!mounted) return;
      if (!granted) {
        _showNotice(
          _PostcardVoiceNoticeKind.permissionDenied,
          '未开启麦克风权限，你仍可写下文字悄悄话',
        );
        return;
      }
      final res = await _service.startRecording(
        targetKey: _resolvedTargetKey,
        maxDurationMs: VoiceNoteAttachment.maxDurationMs,
        authorLabel: widget.activeAuthor.trim(),
      );
      if (!mounted) return;
      if (!res.ok) {
        if (res.errorCode == 'permission_denied') {
          _showNotice(
            _PostcardVoiceNoticeKind.permissionDenied,
            '未开启麦克风权限，你仍可写下文字悄悄话',
          );
        } else {
          _showNotice(
            _PostcardVoiceNoticeKind.error,
            '当前暂无法启动麦克风，你仍可写下文字悄悄话',
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _stopAndSaveRecording() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      final res = await _service.stopRecording(
        authorLabel: widget.activeAuthor.trim(),
      );
      if (!mounted) return;
      if (res.ok && res.note != null) {
        _clearNotice();
        _lastHandledAutoFileName = res.note!.voiceFileName;
        widget.onVoiceNoteSaved?.call(res.note!);
      } else if (res.errorCode == 'too_short') {
        _showNotice(
          _PostcardVoiceNoticeKind.tooShort,
          '录制满 1 秒即可留存',
          autoDismissAfter: const Duration(seconds: 3),
        );
      } else if (res.errorCode == 'permission_denied') {
        _showNotice(
          _PostcardVoiceNoticeKind.permissionDenied,
          '未开启麦克风权限，你仍可写下文字悄悄话',
        );
      } else {
        _showNotice(
          _PostcardVoiceNoticeKind.error,
          '留声保存未完成，请再试一次',
          autoDismissAfter: const Duration(seconds: 3),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _cancelRecording() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      await _service.cancelRecording();
      if (mounted) {
        _clearNotice();
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _handleVoiceNoteDeleted() {
    _lastHandledAutoFileName = null;
    _clearNotice();
    widget.onVoiceNoteDeleted?.call();
  }

  static String _formatClockMs(int ms) {
    final clamped = ms < 0 ? 0 : ms;
    final totalSecs = clamped ~/ 1000;
    final mins = totalSecs ~/ 60;
    final secs = totalSecs % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double keyboardBottom = MediaQuery.viewInsetsOf(context).bottom;
    final theme = widget.theme;
    final bool shortLandscape =
        screenSize.height < 520.0 && screenSize.width > screenSize.height;
    final bool tightKeyboardLandscape = shortLandscape && keyboardBottom > 0;
    final bool compactViewport =
        screenSize.height < 640 || screenSize.width <= 340;
    final bool hasRecordedVoice = widget.voiceNote != null;
    final String nextAuthor = widget.authorOptions.length >= 2
        ? (widget.activeAuthor == widget.authorOptions[0]
              ? widget.authorOptions[1]
              : widget.authorOptions[0])
        : (widget.activeAuthor == '我' ? '你' : '我');

    final String dateMetaLine = <String>[
      if (widget.photo.dateLabel.trim().isNotEmpty)
        widget.photo.dateLabel.trim(),
      if (widget.photo.timeLabel.trim().isNotEmpty)
        widget.photo.timeLabel.trim(),
      if (widget.photo.weatherTag.trim().isNotEmpty)
        widget.photo.weatherTag.trim(),
    ].join(' · ');

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: compactViewport ? 1.15 : 1.25,
      child: SafeArea(
        top: !widget.embeddedSpreadMode,
        left: !widget.embeddedSpreadMode,
        child: Center(
          child: ConstrainedBox(
            constraints: widget.embeddedSpreadMode
                ? const BoxConstraints()
                : const BoxConstraints(maxWidth: 560.0),
            child: Padding(
              padding: widget.embeddedSpreadMode
                  ? EdgeInsets.only(bottom: keyboardBottom > 0 ? 6 : 0)
                  : EdgeInsets.fromLTRB(
                      compactViewport ? 14 : 20,
                      tightKeyboardLandscape
                          ? 6
                          : (shortLandscape
                                ? 46
                                : (compactViewport ? 54 : 58)),
                      compactViewport ? 14 : 20,
                      tightKeyboardLandscape
                          ? 4
                          : math.max(
                              shortLandscape
                                  ? 8
                                  : (compactViewport ? 10 : 14),
                              keyboardBottom > 0
                                  ? 6
                                  : (shortLandscape
                                        ? 8
                                        : (compactViewport ? 14 : 24)),
                            ),
                    ),
              child: Container(
              key: widget.cardContainerKey,
              decoration: widget.embeddedSpreadMode
                  ? BoxDecoration(color: theme.surfacePrimary)
                  : BoxDecoration(
                      borderRadius: BorderRadius.circular(24),
                      color: theme.paperFrameBg,
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: theme.subtleShadowColor,
                          blurRadius: 24,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
              padding: widget.embeddedSpreadMode
                  ? const EdgeInsets.fromLTRB(18, 12, 18, 14)
                  : EdgeInsets.fromLTRB(
                      compactViewport ? 16 : 22,
                      tightKeyboardLandscape
                          ? 6
                          : (compactViewport ? 10 : 12),
                      compactViewport ? 16 : 22,
                      tightKeyboardLandscape
                          ? 6
                          : (compactViewport ? 12 : 16),
                    ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (_highlightScope.isFocusing) {
                          _highlightScope.clearFocus();
                        }
                      },
                      child: CustomScrollView(
                        controller: widget.scrollController,
                        scrollCacheExtent: AppWindowSpec.of(
                          context,
                        ).scrollCacheExtentSpec,
                        physics: widget.disableListScroll
                            ? const NeverScrollableScrollPhysics()
                            : const BouncingScrollPhysics(),
                        slivers: <Widget>[
                        SliverToBoxAdapter(
                          child: Column(
                            key: widget.topHandleZoneKey,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (widget.embeddedSpreadMode)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Row(
                                    children: <Widget>[
                                      Container(
                                        width: 14,
                                        height: 1.5,
                                        color: theme.accent,
                                      ),
                                      const SizedBox(width: 7),
                                      Expanded(
                                        child: Text(
                                          '明信片背面 · 悄悄话与留声',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.monoMetaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 10.5,
                                            letterSpacing: 0.9,
                                          ),
                                        ),
                                      ),
                                      MorandiHighlightDoneButton(
                                        controller: _highlightScope,
                                        theme: theme,
                                      ),
                                    ],
                                  ),
                                )
                              else
                                Center(
                                  child: Semantics(
                                    button: true,
                                    excludeSemantics: true,
                                    label: '下拉翻回正面',
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTap: () {
                                        _highlightScope.clearFocus();
                                        widget.onFlipBack();
                                      },
                                      child: Padding(
                                        padding: EdgeInsets.only(
                                          bottom: compactViewport ? 6 : 10,
                                        ),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Container(
                                              width: 34,
                                              height: 3,
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(99),
                                                color: theme.accent.withValues(
                                                  alpha: 0.45,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(height: 5),
                                            Text(
                                              '下拉翻回正面',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTheme.secondaryMetaStyle
                                                  .copyWith(
                                                    fontSize: 10.5,
                                                    letterSpacing: 1.0,
                                                    color: theme.textSecondary
                                                        .withValues(alpha: 0.72),
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        if (dateMetaLine.isNotEmpty) ...<Widget>[
                                          Text(
                                            dateMetaLine,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.monoMetaStyle(
                                              color: theme.accent,
                                              fontSize: 11,
                                              letterSpacing: 1.0,
                                            ),
                                          ),
                                          SizedBox(
                                            height: compactViewport ? 4 : 6,
                                          ),
                                        ],
                                        Text(
                                          widget.photo.location,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.albumTitleStyle
                                              .copyWith(
                                                fontSize: compactViewport
                                                    ? 19
                                                    : 22,
                                                letterSpacing: 1.2,
                                                color: theme.textPrimary,
                                              ),
                                        ),
                                        SizedBox(
                                          height: compactViewport ? 3 : 4,
                                        ),
                                        Text(
                                          FilmExifHelper.tagFor(widget.photo),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.monoMetaStyle(
                                            color: theme.accent.withValues(
                                              alpha: 0.80,
                                            ),
                                            fontSize: 11,
                                            letterSpacing: 0.55,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  if (!widget.embeddedSpreadMode)
                                    MorandiHighlightDoneButton(
                                      controller: _highlightScope,
                                      theme: theme,
                                    ),
                                  if (widget.embeddedSpreadMode &&
                                      widget.onHeartTap != null) ...<Widget>[
                                    _buildSpreadHeartActionButton(theme),
                                    const SizedBox(width: 2),
                                  ],
                                  if (widget.onDarkroomInfoTap != null) ...<Widget>[
                                    Semantics(
                                      button: true,
                                      excludeSemantics: true,
                                      label: '查看照片暗房参数与色票',
                                      child: Tooltip(
                                        message: '暗房参数',
                                        child: SpringPressable(
                                          key: const Key(
                                            'viewer_back_darkroom_info_btn',
                                          ),
                                          onTap: () {
                                            _highlightScope.clearFocus();
                                            widget.onDarkroomInfoTap?.call();
                                          },
                                          borderRadius: 999,
                                          rippleColor: theme.accent,
                                          child: SizedBox(
                                            width: 44,
                                            height: 44,
                                            child: Center(
                                              child: Container(
                                                width: 32,
                                                height: 32,
                                                alignment: Alignment.center,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: theme.accent
                                                      .withValues(
                                                        alpha: theme.isLight
                                                            ? 0.08
                                                            : 0.16,
                                                      ),
                                                  border: Border.all(
                                                    color: theme.accent
                                                        .withValues(
                                                          alpha: 0.24,
                                                        ),
                                                    width: 0.65,
                                                  ),
                                                ),
                                                child: Icon(
                                                  Icons.info_outline_rounded,
                                                  size: 15.5,
                                                  color: theme.textPrimary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 2),
                                  ],
                                  Semantics(
                                    button: true,
                                    excludeSemantics: true,
                                    label: '导出明信片',
                                    child: SpringPressable(
                                      onTap: () {
                                        _highlightScope.clearFocus();
                                        widget.onExportPostcard();
                                      },
                                      borderRadius: 999,
                                      rippleColor: theme.accent,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minWidth: 44,
                                          minHeight: 44,
                                        ),
                                        child: Center(
                                          child: Container(
                                            padding: EdgeInsets.symmetric(
                                              horizontal: compactViewport
                                                  ? 9
                                                  : 11,
                                              vertical: 7,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              color: theme.accent.withValues(
                                                alpha: theme.isLight
                                                    ? 0.10
                                                    : 0.18,
                                              ),
                                              border: Border.all(
                                                color: theme.accent.withValues(
                                                  alpha: 0.28,
                                                ),
                                                width: 0.7,
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: <Widget>[
                                                Icon(
                                                  Icons
                                                      .auto_awesome_mosaic_outlined,
                                                  size: 15,
                                                  color: theme.accent,
                                                ),
                                                if (!compactViewport) ...<Widget>[
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    '明信片',
                                                    style: ThemeTypography
                                                        .metaStyle(
                                                          color:
                                                              theme.textPrimary,
                                                          fontSize: 11,
                                                          fontWeight:
                                                              FontWeight.w500,
                                                        ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              SizedBox(height: compactViewport ? 10 : 14),
                              Container(
                                height: 0.75,
                                color: theme.dividerColor,
                              ),
                              SizedBox(height: compactViewport ? 8 : 12),
                            ],
                          ),
                        ),
                        if (widget.whispers.isEmpty)
                          hasRecordedVoice
                              ? SliverToBoxAdapter(
                                  child: Padding(
                                    padding: EdgeInsets.symmetric(
                                      vertical: compactViewport ? 14 : 24,
                                    ),
                                    child: Center(
                                      child: Text(
                                        '写下这一刻想告诉对方的话吧',
                                        style: AppTheme.secondaryMetaStyle
                                            .copyWith(
                                              fontStyle: FontStyle.italic,
                                              color: theme.textSecondary,
                                            ),
                                      ),
                                    ),
                                  ),
                                )
                              : SliverFillRemaining(
                                  hasScrollBody: false,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    child: Center(
                                      child: Text(
                                        '写下这一刻想告诉对方的话吧',
                                        style: AppTheme.secondaryMetaStyle
                                            .copyWith(
                                              fontStyle: FontStyle.italic,
                                              color: theme.textSecondary,
                                            ),
                                      ),
                                    ),
                                  ),
                                )
                        else
                          SliverPadding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            sliver: SliverList.separated(
                              itemCount: widget.whispers.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 18),
                              itemBuilder: (context, index) {
                                final note = widget.whispers[index];
                                final spans =
                                    widget.resolveHighlights?.call(note) ??
                                    note.highlights;
                                final String trimmedNoteId = note.noteId.trim();
                                final String stableNoteId =
                                    trimmedNoteId.isNotEmpty
                                    ? trimmedNoteId
                                    : '${index}_${note.isUserCreated}_${note.timeLabel}_${note.text.hashCode}';
                                return Container(
                                  padding: const EdgeInsets.only(left: 14),
                                  decoration: BoxDecoration(
                                    border: Border(
                                      left: BorderSide(
                                        width: 1.5,
                                        color: index.isEven
                                            ? theme.accent.withValues(
                                                alpha: 0.80,
                                              )
                                            : theme.textSecondary.withValues(
                                                alpha: 0.55,
                                              ),
                                      ),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      KeyedSubtree(
                                        key: ValueKey<String>(
                                          'whisper_highlight_text_$index',
                                        ),
                                        child: MorandiHighlightText(
                                          key: ValueKey<String>(
                                            'whisper_highlight_text_${widget.photo.id}_$index',
                                          ),
                                          text: note.text,
                                          style: AppTheme.chapterQuoteStyle
                                              .copyWith(
                                                fontSize: 15,
                                                height: 1.6,
                                                color: theme.textPrimary,
                                              ),
                                          theme: theme,
                                          highlights: spans,
                                          scopeController: _highlightScope,
                                          itemId:
                                              'whisper_${widget.photo.id}_$stableNoteId',
                                          interactive:
                                              widget.onUpdateHighlights != null,
                                          onHighlightsChanged:
                                              widget.onUpdateHighlights == null
                                              ? null
                                              : (next) => widget
                                                    .onUpdateHighlights!(
                                                  note,
                                                  next,
                                                ),
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: Text(
                                          '—— ${note.author} · ${note.timeLabel}',
                                          style: ThemeTypography.monoMetaStyle(
                                            color: theme.accent.withValues(
                                              alpha: 0.88,
                                            ),
                                            fontSize: 11.5,
                                            letterSpacing: 0.3,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        if (hasRecordedVoice)
                          SliverToBoxAdapter(
                            child: Padding(
                              key: widget.voiceBarZoneKey,
                              padding: EdgeInsets.only(
                                top: compactViewport ? 12 : 16,
                                bottom: 6,
                              ),
                              child: VoiceNoteRecorderPlayerBar(
                                key: const Key('viewer_postcard_voice_bar'),
                                theme: theme,
                                targetKey: _resolvedTargetKey,
                                note: widget.voiceNote,
                                readOnly: !_canRecordVoice,
                                compact: compactViewport,
                                authorLabel: widget.activeAuthor,
                                service: _service,
                                onSaved: widget.onVoiceNoteSaved,
                                onDeleted: _handleVoiceNoteDeleted,
                                onRequestRerecord: _canRecordVoice
                                    ? _handleRequestRerecord
                                    : null,
                                delegateRecordingToParent: _canRecordVoice,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 固定底部操作区拓扑（录音实时声波紧凑条/提示条 + 输入栏），保障软键盘焦点稳定
                  Column(
                    key: widget.inputBarZoneKey,
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      _buildBottomVoiceOverlaySlot(
                        context,
                        compactViewport:
                            compactViewport || tightKeyboardLandscape,
                        ultraCompact: tightKeyboardLandscape,
                      ),
                      SizedBox(
                        height: tightKeyboardLandscape
                            ? 4
                            : (compactViewport ? 6 : 10),
                      ),
                      Container(
                        padding: EdgeInsets.fromLTRB(
                          6,
                          tightKeyboardLandscape ? 2 : 3,
                          6,
                          tightKeyboardLandscape ? 2 : 3,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(24),
                          color: theme.surfaceSecondary.withValues(
                            alpha: theme.isLight ? 0.65 : 0.72,
                          ),
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            Semantics(
                              button: true,
                              excludeSemantics: true,
                              label:
                                  '切换悄悄话作者，当前 ${widget.activeAuthor}，轻点切换为 $nextAuthor',
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () {
                                  _highlightScope.clearFocus();
                                  widget.onAuthorChanged(nextAuthor);
                                },
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minWidth: 44,
                                    minHeight: 44,
                                  ),
                                  child: Center(
                                    widthFactor: 1.0,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxWidth: compactViewport ? 60 : 72,
                                      ),
                                      child: Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compactViewport ? 8 : 9,
                                          vertical: 5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color: theme.accent.withValues(
                                            alpha: theme.isLight ? 0.10 : 0.18,
                                          ),
                                        ),
                                        child: Text(
                                          widget.activeAuthor,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.eyebrowStyle.copyWith(
                                            fontSize: 11.5,
                                            letterSpacing: 1.0,
                                            color: theme.accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            SizedBox(width: compactViewport ? 4 : 6),
                            Expanded(
                              child: TextField(
                                key: const Key('viewer_whisper_input'),
                                controller: widget.textController,
                                focusNode: widget.focusNode,
                                style: AppTheme.bodyStyle.copyWith(
                                  fontSize: 14,
                                  color: theme.textPrimary,
                                ),
                                cursorColor: theme.accent,
                                textInputAction: TextInputAction.send,
                                onSubmitted: (_) {
                                  _highlightScope.clearFocus();
                                  widget.onSubmit();
                                },
                                decoration: InputDecoration(
                                  isDense: true,
                                  border: InputBorder.none,
                                  hintText: '写一句此刻想说的话…',
                                  hintStyle: AppTheme.secondaryMetaStyle
                                      .copyWith(
                                        fontSize: 13,
                                        color: theme.textSecondary.withValues(
                                          alpha: 0.65,
                                        ),
                                      ),
                                ),
                              ),
                            ),
                            if (_canRecordVoice) ...<Widget>[
                              _buildVoiceToggleButton(context),
                              SizedBox(width: compactViewport ? 2 : 4),
                            ],
                            Semantics(
                              button: true,
                              excludeSemantics: true,
                              label: '记下悄悄话',
                              child: SpringPressable(
                                key: const Key('viewer_whisper_submit_btn'),
                                onTap: () {
                                  _highlightScope.clearFocus();
                                  widget.onSubmit();
                                },
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                hapticCue: 'light_tap',
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minWidth: 44,
                                    minHeight: 44,
                                  ),
                                  child: Center(
                                    widthFactor: 1.0,
                                    child: Container(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: compactViewport ? 10 : 12,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        color: theme.accent,
                                      ),
                                      child: Text(
                                        '记下',
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w500,
                                          color: theme.onAccent,
                                          letterSpacing: 1.0,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVoiceToggleButton(BuildContext context) {
    final theme = widget.theme;
    final Color onDanger = theme.onDanger;

    return ValueListenableBuilder<VoiceRecordState>(
      valueListenable: _service.recordStateNotifier,
      builder: (context, recordState, _) {
        final bool isRecordingSelf =
            recordState.isRecording &&
            recordState.activeTargetKey == _resolvedTargetKey;
        final String semanticLabel = isRecordingSelf
            ? '停止并保存留声'
            : (widget.voiceNote == null ? '开始录制留声' : '重新录制留声');

        return Semantics(
          button: true,
          excludeSemantics: true,
          label: semanticLabel,
          child: SpringPressable(
            key: const Key('viewer_postcard_voice_toggle_btn'),
            onTap: _busy ? null : _handleVoiceToggleTap,
            borderRadius: 999,
            rippleColor: isRecordingSelf ? theme.dangerColor : theme.accent,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: isRecordingSelf
                    ? RepaintBoundary(
                        child: AnimatedBuilder(
                          animation: _pulseCtrl,
                          builder: (context, child) {
                            final ringAlpha = 0.14 + 0.18 * _pulseCtrl.value;
                            return Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.dangerColor.withValues(
                                  alpha: ringAlpha,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: child,
                            );
                          },
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.dangerColor,
                              border: Border.all(
                                color: theme.dangerColor,
                                width: 0.6,
                              ),
                            ),
                            child: Icon(
                              Icons.stop_rounded,
                              size: 16,
                              color: onDanger,
                            ),
                          ),
                        ),
                      )
                    : Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: widget.voiceNote != null
                                ? theme.accent.withValues(alpha: 0.42)
                                : theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Icon(
                          Icons.mic_none_rounded,
                          size: 17,
                          color: theme.accent,
                        ),
                      ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSpreadHeartActionButton(AdaptivePhotoTheme theme) {
    final ValueListenable<int>? listenable = widget.extraHeartListenable;
    Widget buildChip(int extraHearts) {
      final int total = widget.photo.initialHearts + extraHearts;
      final bool liked = extraHearts > 0;
      return Semantics(
        button: true,
        excludeSemantics: true,
        label: '给这张照片心动点赞，当前 $total 次心动',
        child: Tooltip(
          message: '心动',
          child: SpringPressable(
            key: const Key('viewer_spread_heart_btn'),
            onTap: widget.onHeartTap,
            borderRadius: 999,
            rippleColor: theme.roseInk,
            hapticCue: 'light_tap',
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Center(
                child: Container(
                  key: widget.heartButtonKey,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: (liked ? theme.roseInk : theme.accent).withValues(
                      alpha: theme.isLight ? 0.10 : 0.18,
                    ),
                    border: Border.all(
                      color: (liked ? theme.roseInk : theme.accent).withValues(
                        alpha: 0.28,
                      ),
                      width: 0.7,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        liked
                            ? Icons.favorite_rounded
                            : Icons.favorite_border_rounded,
                        size: 14,
                        color: liked ? theme.roseInk : theme.accent,
                      ),
                      if (total > 0) ...<Widget>[
                        const SizedBox(width: 4),
                        Text(
                          '$total',
                          maxLines: 1,
                          style: ThemeTypography.monoMetaStyle(
                            color: theme.textPrimary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (listenable == null) {
      return buildChip(0);
    }
    return ValueListenableBuilder<int>(
      valueListenable: listenable,
      builder: (context, extra, _) => buildChip(extra),
    );
  }

  Widget _buildBottomVoiceOverlaySlot(
    BuildContext context, {
    required bool compactViewport,
    bool ultraCompact = false,
  }) {
    if (!_canRecordVoice) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<VoiceRecordState>(
      valueListenable: _service.recordStateNotifier,
      builder: (context, recordState, _) {
        final bool isRecordingSelf =
            recordState.isRecording &&
            recordState.activeTargetKey == _resolvedTargetKey;

        if (isRecordingSelf) {
          return Padding(
            padding: EdgeInsets.only(
              top: ultraCompact ? 2 : (compactViewport ? 6 : 8),
            ),
            child: _buildCompactRecordingStrip(
              context,
              recordState,
              compactViewport: compactViewport,
              ultraCompact: ultraCompact,
            ),
          );
        }

        if (_noticeText != null && _noticeKind != null) {
          return Padding(
            padding: EdgeInsets.only(
              top: ultraCompact ? 2 : (compactViewport ? 6 : 8),
            ),
            child: _buildCompactNoticeBanner(
              context,
              _noticeKind!,
              _noticeText!,
              compactViewport: compactViewport,
            ),
          );
        }

        return const SizedBox.shrink();
      },
    );
  }

  Widget _buildCompactRecordingStrip(
    BuildContext context,
    VoiceRecordState state, {
    required bool compactViewport,
    bool ultraCompact = false,
  }) {
    final theme = widget.theme;
    final elapsedText = _formatClockMs(state.elapsedMs);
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
      key: const Key('viewer_postcard_recording_strip'),
      padding: EdgeInsets.fromLTRB(
        compactViewport ? 10 : 12,
        ultraCompact ? 4 : (compactViewport ? 7 : 8),
        compactViewport ? 10 : 12,
        ultraCompact ? 4 : (compactViewport ? 6 : 7),
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.45),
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
              const SizedBox(width: 7),
              Expanded(
                child: SizedBox(
                  height: ultraCompact ? 14 : (compactViewport ? 18 : 22),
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
                  fontSize: compactViewport ? 10.2 : 10.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '再点麦克风即保存',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: compactViewport ? 10.4 : 11.0,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                excludeSemantics: true,
                label: '取消录音',
                child: SpringPressable(
                  key: const Key('viewer_postcard_voice_cancel_btn'),
                  onTap: _busy ? null : _cancelRecording,
                  borderRadius: 999,
                  rippleColor: theme.textSecondary,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Center(
                      widthFactor: 1.0,
                      child: Container(
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(
                          horizontal: compactViewport ? 10 : 12,
                          vertical: 4.5,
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
                            fontSize: compactViewport ? 10.6 : 11.2,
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
        ],
      ),
    );
  }

  Widget _buildCompactNoticeBanner(
    BuildContext context,
    _PostcardVoiceNoticeKind kind,
    String text, {
    required bool compactViewport,
  }) {
    final theme = widget.theme;
    final IconData icon = switch (kind) {
      _PostcardVoiceNoticeKind.permissionDenied => Icons.mic_off_outlined,
      _PostcardVoiceNoticeKind.tooShort => Icons.schedule_rounded,
      _PostcardVoiceNoticeKind.error => Icons.info_outline_rounded,
    };

    return Container(
      key: const Key('viewer_postcard_voice_notice'),
      padding: EdgeInsets.symmetric(
        horizontal: compactViewport ? 10 : 11,
        vertical: compactViewport ? 6.5 : 7.5,
      ),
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
                fontSize: compactViewport ? 10.8 : 11.2,
                height: 1.32,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Semantics(
            button: true,
            excludeSemantics: true,
            label: '关闭提示',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _clearNotice,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    Icons.close_rounded,
                    size: 15,
                    color: theme.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
