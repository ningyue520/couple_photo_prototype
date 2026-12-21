import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/text_highlight_span.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../pages/couple_co_manage_center_page.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'gallery_page_route.dart';
import 'glass_toast.dart';
import 'morandi_highlight_text.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';
import 'settings/settings_sync_cache_budget_tile.dart';
import 'wax_envelope_reveal_dialog.dart';

/// 双人交换日记语音留声触发「已听」回执的最短真实播放达标阈值（毫秒）。
///
/// 判定口径：
/// 1. 常规时长音频：真实播放进度推进至至少 `1500ms`（`kExchangeVoiceListenedMinMs`）；
/// 2. 极短音频：达标阈值为 `min(1500ms, (durationMs * 0.5).round())`，即至少真实播放满 50%
///    或收到无报错的自然播放完成终态（`VoicePlaybackTerminalKind.completed`）；
/// 3. 若因文件缺失、远端拉取失败、播放报错（`error`）或达标前主动取消/停播（`stopped`）终止，
///    绝不发送「已听」回执。
const int kExchangeVoiceListenedMinMs = 1500;

/// 计算交换日记语音留声触发「已听」回执的最低真实播放时长（毫秒）。
int computeExchangeVoiceListenedThresholdMs(int durationMs) {
  if (durationMs <= 0) return kExchangeVoiceListenedMinMs;
  final int halfDurationMs = (durationMs * 0.5).round();
  final int threshold = math.min(kExchangeVoiceListenedMinMs, halfDurationMs);
  return math.max(1, threshold);
}

/// 根据双人空间配对、照片共享隔离层、出站离线队列与实时通道状态，
/// 诚实返回交换日记或语音留声保存后的同步反馈文案（严禁离线虚报“已同步”）。
String resolveExchangeDiarySaveNotice({
  required CoupleSpaceStore store,
  required String photoId,
  String? albumId,
  String? opId,
  bool isVoice = false,
  bool voiceUploadPending = false,
}) {
  final String subject = isVoice ? '语音留声' : '交换日记';
  final bool deliverable =
      store.isPaired &&
      store.isPhotoDeliverableToPartner(photoId: photoId, albumId: albumId);
  if (!deliverable) {
    return '$subject已保存到本地';
  }
  if (isVoice && voiceUploadPending) {
    return '语音已保存到本地，音频待同步；日记信息将单独同步';
  }
  final String cleanOpId = (opId ?? '').trim();
  if (isVoice && cleanOpId.isEmpty) {
    return '语音已保存，日记信息与音频的同步状态待确认';
  }
  final bool pendingOutbound =
      (cleanOpId.isNotEmpty && store.isOpPendingOutbound(cleanOpId)) ||
      store.syncStatus == CoupleSyncStatus.pendingOfflineQueue ||
      (cleanOpId.isEmpty && store.hasPendingOfflineQueue);
  if (pendingOutbound) {
    return '$subject已本地保存，待连接后同步';
  }
  if (store.hasLiveConnectedPeer) {
    return isVoice ? '语音留声已贴上明信片并同步' : '交换日记已落纸同步';
  }
  return '$subject已本地保存，待连接后同步';
}

/// V11.0 明信片背面「双人实时交换日记 + 语音留声连播 + 温柔已阅/已听邮戳微印」组件。
class CouplePostcardExchangePanel extends StatefulWidget {
  const CouplePostcardExchangePanel({
    super.key,
    required this.store,
    required this.theme,
    required this.photoId,
    this.albumId,
    this.onPlayVoiceEntry,
    this.onStopVoice,
    this.onRecordVoice,
    this.legacyWhispers = const <WhisperNote>[],
    this.archivedEntries = const <ExchangeDiaryEntry>[],
    this.historyOnly = false,
    this.legacyVoiceNote,
    this.onToggleLegacyVoice,
    this.isLegacyVoicePlaying = false,
    this.isRecordingVoice = false,
    this.useSimulatedPlaybackFallback = true,
    this.embeddedSpreadMode = false,
    this.isPanelVisible = true,
    this.highlightScopeController,
    this.inputBarZoneKey,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String photoId;
  final String? albumId;
  /// 播放单条语音留声的外部回调：
  /// - 推荐返回 `Future<bool>`，`true` 表示真实播放已达 [kExchangeVoiceListenedMinMs] 阈值或自然正常播完，
  ///   `false` 表示缺文件、拉取失败、播放报错或未达标即停止/切走（绝不发「已听」回执且中止连播）；
  /// - 向后兼容历史返回 `Future<void>` 的测试回调（仅在正常返回且未被取消时视为完成）。
  final Future<Object?> Function(ExchangeDiaryEntry entry)? onPlayVoiceEntry;
  final VoidCallback? onStopVoice;
  final Future<void> Function()? onRecordVoice;
  final List<WhisperNote> legacyWhispers;
  final List<ExchangeDiaryEntry> archivedEntries;
  final bool historyOnly;
  final VoiceNoteAttachment? legacyVoiceNote;
  final VoidCallback? onToggleLegacyVoice;
  final bool isLegacyVoicePlaying;
  final bool isRecordingVoice;
  final bool useSimulatedPlaybackFallback;
  final bool embeddedSpreadMode;
  final bool isPanelVisible;
  final MorandiHighlightScopeController? highlightScopeController;
  final GlobalKey? inputBarZoneKey;

  @override
  State<CouplePostcardExchangePanel> createState() =>
      _CouplePostcardExchangePanelState();
}

class _CouplePostcardExchangePanelState
    extends State<CouplePostcardExchangePanel> {
  static const int _maxDiaryLength = 500;
  static const int _collapsedLegacyWhisperLimit = 2;
  static const int _diaryPageSize = 12;

  final TextEditingController _diaryCtrl = TextEditingController();
  final FocusNode _diaryFocusNode = FocusNode();
  MorandiHighlightScopeController? _ownedHighlightScope;
  final Set<String> _ackingEntryIds = <String>{};
  final Map<String, List<TextHighlightSpan>> _pendingHighlightsByEntry =
      <String, List<TextHighlightSpan>>{};
  final Set<String> _savingHighlightEntryIds = <String>{};
  final Map<String, int> _highlightRollbackRev = <String, int>{};
  String? _playingEntryId;
  bool _continuousPlaying = false;
  bool _sendingDiary = false;
  bool _recordingActionBusy = false;
  bool _legacyExpanded = false;
  int _visibleDiaryLimit = _diaryPageSize;
  Timer? _playbackTimer;
  int _playbackSessionToken = 0;

  MorandiHighlightScopeController get _highlightScope =>
      widget.highlightScopeController ??
      (_ownedHighlightScope ??= MorandiHighlightScopeController());

  @override
  void initState() {
    super.initState();
    _highlightScope.bindFocusNode(_diaryFocusNode);
  }

  @override
  void didUpdateWidget(covariant CouplePostcardExchangePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldHighlightScope =
        oldWidget.highlightScopeController ?? _ownedHighlightScope;
    if (!identical(
      oldWidget.highlightScopeController,
      widget.highlightScopeController,
    )) {
      oldHighlightScope?.unbindFocusNode(_diaryFocusNode);
      if (widget.highlightScopeController != null &&
          _ownedHighlightScope != null) {
        _ownedHighlightScope!.dispose();
        _ownedHighlightScope = null;
      }
      _highlightScope.bindFocusNode(_diaryFocusNode);
    }
    if (oldWidget.photoId != widget.photoId) {
      if (_playingEntryId != null || _continuousPlaying) {
        _stopActivePlayback(updateState: false);
        _playingEntryId = null;
        _continuousPlaying = false;
      }
      _diaryCtrl.clear();
      _ackingEntryIds.clear();
      _pendingHighlightsByEntry.clear();
      _savingHighlightEntryIds.clear();
      _highlightRollbackRev.clear();
      _legacyExpanded = false;
      _visibleDiaryLimit = _diaryPageSize;
      _highlightScope.resetForScope();
    } else if ((oldWidget.isPanelVisible && !widget.isPanelVisible) ||
        !_canEditDiaryHighlights) {
      _highlightScope.clearFocus();
    }
  }

  bool get _canEditDiaryHighlights =>
      widget.store.isPaired &&
      widget.store.isPhotoDeliverableToPartner(
        photoId: widget.photoId,
        albumId: widget.albumId,
      );

  @override
  void dispose() {
    _playbackSessionToken += 1;
    _playbackTimer?.cancel();
    _playbackTimer = null;
    _highlightScope.unbindFocusNode(_diaryFocusNode);
    _ownedHighlightScope?.dispose();
    _ownedHighlightScope = null;
    _diaryFocusNode.dispose();
    _diaryCtrl.dispose();
    super.dispose();
  }

  String _memberName(String memberId) {
    if (memberId == widget.store.myMemberId) {
      return widget.store.space.me?.displayName ?? '我';
    }
    return widget.store.space.findMember(memberId)?.displayName ??
        widget.store.space.partner?.displayName ??
        'Ta';
  }

  String _formatDuration(int durationMs) {
    final secs = math.max(1, (durationMs / 1000).round());
    final m = (secs ~/ 60).toString().padLeft(2, '0');
    final s = (secs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _sendDiaryText() async {
    if (_sendingDiary) return;
    _highlightScope.clearFocus();
    final text = _diaryCtrl.text.trim();
    if (text.isEmpty) {
      GlassToast.show(
        context,
        '请先写一句悄悄话再落笔',
        theme: widget.theme,
        icon: Icons.edit_outlined,
      );
      return;
    }
    setState(() => _sendingDiary = true);
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      final MergeApplyResult res = await widget.store.appendExchangeDiary(
        photoId: widget.photoId,
        albumId: widget.albumId,
        text: text,
      );
      if (!mounted) return;
      _diaryCtrl.clear();
      final String saveNotice = resolveExchangeDiarySaveNotice(
        store: widget.store,
        photoId: widget.photoId,
        albumId: widget.albumId,
        opId: res.opId,
      );
      GlassToast.show(
        context,
        saveNotice,
        theme: widget.theme,
        icon: Icons.edit_note_rounded,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '日记内容包含受限词或异常字符，请修改后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '交换日记保存暂未成功，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _sendingDiary = false);
      }
    }
  }

  Future<void> _handleAddVoiceEntry() async {
    if (_recordingActionBusy) return;
    _highlightScope.clearFocus();
    setState(() => _recordingActionBusy = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      if (widget.onRecordVoice != null) {
        await widget.onRecordVoice!();
        return;
      }
      if (!widget.useSimulatedPlaybackFallback) {
        if (!mounted) return;
        GlassToast.show(
          context,
          '请在照片查看页的完整视图中使用语音留声',
          theme: widget.theme,
          icon: Icons.mic_none_rounded,
        );
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final MergeApplyResult res = await widget.store.appendExchangeDiary(
        photoId: widget.photoId,
        albumId: widget.albumId,
        text: '留下一段轻声悄悄话',
        voiceBlobHash: 'voice_blob_${now.toRadixString(16)}',
        voiceDurationMs: 8000,
        waveformBars: const <double>[
          0.32,
          0.58,
          0.84,
          0.46,
          0.72,
          0.91,
          0.54,
          0.38,
          0.66,
          0.42,
        ],
      );
      if (!mounted) return;
      final String voiceNotice = resolveExchangeDiarySaveNotice(
        store: widget.store,
        photoId: widget.photoId,
        albumId: widget.albumId,
        opId: res.opId,
        isVoice: true,
      );
      GlassToast.show(
        context,
        voiceNotice,
        theme: widget.theme,
        icon: Icons.graphic_eq_rounded,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '语音内容校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '语音留声操作暂未成功，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _recordingActionBusy = false);
      }
    }
  }

  Future<void> _handleAckReadEntry(ExchangeDiaryEntry entry) async {
    if (_ackingEntryIds.contains(entry.entryId)) return;
    _highlightScope.clearFocus();
    setState(() => _ackingEntryIds.add(entry.entryId));
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      await widget.store.acknowledgeDiaryReceipt(
        entryId: entry.entryId,
        isListened: false,
      );
    } on SyncSecurityViolationException {
      if (mounted) {
        GlassToast.show(
          context,
          '已阅邮戳校验失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.shield_outlined,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '轻印已阅暂未同步成功，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _ackingEntryIds.remove(entry.entryId));
      }
    }
  }

  void _stopActivePlayback({bool updateState = true}) {
    _playbackSessionToken += 1;
    _playbackTimer?.cancel();
    _playbackTimer = null;
    widget.onStopVoice?.call();
    if (updateState && mounted) {
      setState(() {
        _playingEntryId = null;
        _continuousPlaying = false;
      });
    }
  }

  Future<void> _handleDiaryHighlightsChanged(
    String entryId,
    List<TextHighlightSpan> nextSpans,
  ) async {
    if (!widget.store.isPaired) {
      _rollbackDiaryHighlightUi(
        entryId,
        notice: '当前处于未配对只读态，无法修改双人高亮',
      );
      return;
    }
    if (!widget.store.isPhotoDeliverableToPartner(
      photoId: widget.photoId,
      albumId: widget.albumId,
    )) {
      _rollbackDiaryHighlightUi(
        entryId,
        notice: '当前照片处于私享或未揭晓隔离态，无法同步双人高亮',
      );
      return;
    }
    final String capturedPhotoId = widget.photoId;
    final String? capturedAlbumId = widget.albumId;
    _pendingHighlightsByEntry[entryId] = List<TextHighlightSpan>.unmodifiable(
      nextSpans,
    );
    if (_savingHighlightEntryIds.contains(entryId)) return;
    _savingHighlightEntryIds.add(entryId);
    try {
      while (_pendingHighlightsByEntry.containsKey(entryId)) {
        final List<TextHighlightSpan> spansToSave =
            _pendingHighlightsByEntry.remove(entryId)!;
        if (!mounted || widget.photoId != capturedPhotoId) break;
        try {
          final op = await widget.store.updateExchangeDiaryHighlights(
            photoId: capturedPhotoId,
            entryId: entryId,
            highlights: spansToSave,
            albumId: capturedAlbumId,
          );
          if (!mounted || widget.photoId != capturedPhotoId) break;
          if (op == null && !_pendingHighlightsByEntry.containsKey(entryId)) {
            final latest = widget.store.mergeEngine.diaryEntryById(entryId);
            final latestSpans =
                latest?.highlights ?? const <TextHighlightSpan>[];
            final bool diverged =
                latest == null ||
                !_highlightListsEqual(latestSpans, spansToSave);
            if (diverged) {
              _rollbackDiaryHighlightUi(
                entryId,
                notice: '高亮未同步（可能已解绑、受隔离保护或内容已更新），已恢复最新状态',
              );
            }
          }
        } on SyncSecurityViolationException {
          _pendingHighlightsByEntry.remove(entryId);
          if (mounted && widget.photoId == capturedPhotoId) {
            _rollbackDiaryHighlightUi(
              entryId,
              notice: '高亮标记安全校验未通过，已恢复原状',
              icon: Icons.shield_outlined,
            );
          }
          break;
        } catch (_) {
          _pendingHighlightsByEntry.remove(entryId);
          if (mounted && widget.photoId == capturedPhotoId) {
            _rollbackDiaryHighlightUi(
              entryId,
              notice: '高亮同步暂未成功，已恢复原状，请稍后重试',
              icon: Icons.error_outline_rounded,
            );
          }
          break;
        }
      }
    } finally {
      _savingHighlightEntryIds.remove(entryId);
    }
  }

  static bool _highlightListsEqual(
    List<TextHighlightSpan> a,
    List<TextHighlightSpan> b,
  ) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].start != b[i].start ||
          a[i].end != b[i].end ||
          a[i].colorId != b[i].colorId) {
        return false;
      }
    }
    return true;
  }

  void _rollbackDiaryHighlightUi(
    String entryId, {
    required String notice,
    IconData icon = Icons.info_outline_rounded,
  }) {
    if (!mounted) return;
    _highlightScope.clearFocus();
    setState(() {
      _highlightRollbackRev[entryId] =
          (_highlightRollbackRev[entryId] ?? 0) + 1;
    });
    GlassToast.show(context, notice, theme: widget.theme, icon: icon);
  }

  Future<void> _ackListenedIfNeeded(
    ExchangeDiaryEntry entry,
    int sessionToken,
  ) async {
    if (!mounted || sessionToken != _playbackSessionToken) return;
    if (_isLocalHistory(entry)) return;
    final ExchangeDiaryEntry latestEntry =
        widget.store.mergeEngine.diaryEntryById(entry.entryId) ?? entry;
    final bool shouldAckListened =
        latestEntry.authorMemberId != widget.store.myMemberId &&
        !latestEntry.isListenedBy(widget.store.myMemberId);
    if (!shouldAckListened) return;
    try {
      await widget.store.acknowledgeDiaryReceipt(
        entryId: latestEntry.entryId,
        isListened: true,
      );
    } catch (_) {
      // 回执异常不阻断本地音频播放收尾，也不卡死高亮态
    }
  }

  Future<void> _completeSimulatedVoicePlayback(
    ExchangeDiaryEntry entry,
    int token, {
    List<ExchangeDiaryEntry>? playlist,
  }) async {
    if (!mounted || token != _playbackSessionToken) return;
    await _ackListenedIfNeeded(entry, token);
    if (!mounted || token != _playbackSessionToken) return;
    if (playlist != null && _continuousPlaying) {
      final idx = playlist.indexWhere((e) => e.entryId == entry.entryId);
      if (idx >= 0 && idx + 1 < playlist.length) {
        unawaited(_playVoiceEntry(playlist[idx + 1], playlist: playlist));
        return;
      }
    }
    setState(() {
      _playingEntryId = null;
      _continuousPlaying = false;
    });
  }

  Future<void> _playVoiceEntry(
    ExchangeDiaryEntry entry, {
    List<ExchangeDiaryEntry>? playlist,
  }) async {
    _highlightScope.clearFocus();
    _playbackTimer?.cancel();
    _playbackTimer = null;

    if (_playingEntryId == entry.entryId && playlist == null) {
      _stopActivePlayback();
      return;
    }

    final int token = ++_playbackSessionToken;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    setState(() {
      _playingEntryId = entry.entryId;
      _continuousPlaying = playlist != null;
    });

    if (widget.onPlayVoiceEntry != null) {
      bool shouldContinuePlaylist = false;
      try {
        final Object? rawOutcome = await widget.onPlayVoiceEntry!(entry);
        if (!mounted || token != _playbackSessionToken) {
          return;
        }
        final bool playbackQualified = rawOutcome is bool ? rawOutcome : true;
        shouldContinuePlaylist = playbackQualified;
        if (playbackQualified) {
          await _ackListenedIfNeeded(entry, token);
        }
      } catch (_) {
        shouldContinuePlaylist = false;
        if (mounted && token == _playbackSessionToken) {
          GlassToast.show(
            context,
            '语音播放暂未就绪，请稍后重试',
            theme: widget.theme,
            icon: Icons.volume_off_rounded,
          );
        }
      } finally {
        if (mounted && token == _playbackSessionToken) {
          if (shouldContinuePlaylist &&
              playlist != null &&
              _continuousPlaying) {
            final idx = playlist.indexWhere((e) => e.entryId == entry.entryId);
            if (idx >= 0 && idx + 1 < playlist.length) {
              unawaited(_playVoiceEntry(playlist[idx + 1], playlist: playlist));
            } else {
              setState(() {
                _playingEntryId = null;
                _continuousPlaying = false;
              });
            }
          } else {
            setState(() {
              _playingEntryId = null;
              _continuousPlaying = false;
            });
          }
        }
      }
      return;
    }

    if (!widget.useSimulatedPlaybackFallback) {
      if (mounted && token == _playbackSessionToken) {
        setState(() {
          _playingEntryId = null;
          _continuousPlaying = false;
        });
      }
      return;
    }

    _playbackTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted || token != _playbackSessionToken) return;
      unawaited(
        _completeSimulatedVoicePlayback(entry, token, playlist: playlist),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final byId = <String, ExchangeDiaryEntry>{
          for (final entry in widget.archivedEntries) entry.entryId: entry,
          if (!widget.historyOnly)
            for (final entry in widget.store.mergeEngine.diaryEntriesForPhoto(widget.photoId))
              entry.entryId: entry,
        };
        final entries = byId.values.toList()..sort((a, b) {
          final byTime = a.createdAtMs.compareTo(b.createdAtMs);
          return byTime != 0 ? byTime : a.entryId.compareTo(b.entryId);
        });
        final exchangeEntryIds = entries.map((entry) => entry.entryId).toSet();
        final legacyWhispers = widget.legacyWhispers
            .where((note) => !exchangeEntryIds.contains(note.noteId))
            .toList(growable: false);
        final voiceEntries = entries
            .where((e) => e.hasVoiceNote)
            .toList(growable: false);
        final legacyVoice = widget.legacyVoiceNote;
        final visibleLegacyVoice = legacyVoice != null &&
                VoiceNoteAttachment.isValidFileName(legacyVoice.voiceFileName) &&
                voiceEntries.any(
                  (entry) =>
                      entry.photoId == widget.photoId &&
                      entry.voiceBlobHash.trim() == legacyVoice.voiceFileName,
                )
            ? null
            : legacyVoice;

        final int hiddenEarlierCount = math.max(
          0,
          entries.length - _visibleDiaryLimit,
        );
        final List<ExchangeDiaryEntry> visibleEntries = hiddenEarlierCount > 0
            ? entries.sublist(hiddenEarlierCount)
            : entries;

        final Widget body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.25,
                child: LayoutBuilder(
                  builder: (headerCtx, headerConstraints) {
                    final Widget titleColumn = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.historyOnly ? '历史交换日记' : '明信片背面 · 双人交换日记',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 15.5,
                          ),
                        ),
                        Text(
                          '双方交替落笔永不覆盖 · 温柔已阅与已听邮戳',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                            fontSize: 11.4,
                          ),
                        ),
                      ],
                    );

                    final Widget actionsGroup = Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        MorandiHighlightDoneButton(
                          controller: _highlightScope,
                          theme: widget.theme,
                        ),
                        if (voiceEntries.isNotEmpty)
                          Semantics(
                            button: true,
                            excludeSemantics: true,
                            label: _continuousPlaying
                                ? '停止留声连播'
                                : '连播全部 ${voiceEntries.length} 条语音留声',
                            child: SpringPressable(
                              key: const Key('postcard_voice_playlist_btn'),
                              onTap: () {
                                _highlightScope.clearFocus();
                                if (_continuousPlaying) {
                                  _stopActivePlayback();
                                } else {
                                  unawaited(
                                    _playVoiceEntry(
                                      voiceEntries.first,
                                      playlist: voiceEntries,
                                    ),
                                  );
                                }
                              },
                              borderRadius: 999,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 8,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _continuousPlaying
                                          ? widget.theme.controlActiveBg
                                          : widget.theme.accentSoft,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Icon(
                                          _continuousPlaying
                                              ? Icons.stop_rounded
                                              : Icons.play_arrow_rounded,
                                          size: 14,
                                          color: _continuousPlaying
                                              ? widget.theme.controlActiveFg
                                              : widget.theme.accent,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          _continuousPlaying
                                              ? '停止连播'
                                              : '留声连播(${voiceEntries.length})',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style:
                                              ThemeTypography.editorialCaptionStyle(
                                                color: _continuousPlaying
                                                    ? widget
                                                          .theme
                                                          .controlActiveFg
                                                    : widget.theme.accent,
                                                fontSize: 11.4,
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    );

                    final bool stackHeader = headerConstraints.maxWidth < 310;
                    if (stackHeader) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          titleColumn,
                          const SizedBox(height: 6),
                          Align(
                            alignment: Alignment.centerRight,
                            child: actionsGroup,
                          ),
                        ],
                      );
                    }
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: <Widget>[
                        Expanded(child: titleColumn),
                        const SizedBox(width: 6),
                        actionsGroup,
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 12),
              if (legacyWhispers.isNotEmpty ||
                  visibleLegacyVoice != null) ...<Widget>[
                _buildLegacySoloMemorySection(legacyWhispers, visibleLegacyVoice),
                const SizedBox(height: 12),
              ],
              if (entries.isEmpty)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: widget.theme.surfaceSecondary.withValues(
                      alpha: 0.45,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    '这张照片背面还留着大片空白，写下此刻的心事或录一段留声寄给 Ta 吧。',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 12.2,
                    ),
                  ),
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    if (hiddenEarlierCount > 0) ...<Widget>[
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '展开更早 $hiddenEarlierCount 条交换日记',
                        child: SpringPressable(
                          key: const Key('postcard_diary_load_earlier_btn'),
                          onTap: () {
                            _highlightScope.clearFocus();
                            unawaited(
                              HapticsService.instance.trigger(
                                HapticCue.lightTap,
                              ),
                            );
                            setState(() {
                              _visibleDiaryLimit += _diaryPageSize;
                            });
                          },
                          borderRadius: 12,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 44),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: widget.theme.surfaceSecondary.withValues(
                                alpha: 0.48,
                              ),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: widget.theme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              '展开更早 $hiddenEarlierCount 条交换日记',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.accent,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    for (final entry in visibleEntries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: RepaintBoundary(
                          child: _buildDiaryEntryCard(entry),
                        ),
                      ),
                  ],
                ),
              if (widget.isRecordingVoice) ...<Widget>[
                const SizedBox(height: 6),
                Container(
                  key: const Key('postcard_recording_status_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.dangerColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: widget.theme.dangerColor.withValues(alpha: 0.35),
                      width: 0.6,
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: widget.theme.dangerColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '正在录制语音留声 · 再次轻点红色停止按钮保存并同步',
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.dangerColor,
                            fontSize: 11.4,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              if (!widget.historyOnly) Row(
                key: widget.inputBarZoneKey,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const Key('postcard_diary_input'),
                      controller: _diaryCtrl,
                      focusNode: _diaryFocusNode,
                      maxLength: _maxDiaryLength,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _sendDiaryText(),
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13.5,
                      ),
                      decoration: InputDecoration(
                        counterText: '',
                        isDense: true,
                        hintText: '在明信片背面续写一句悄悄话…',
                        filled: true,
                        fillColor: widget.theme.surfaceSecondary.withValues(
                          alpha: 0.45,
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 11,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: widget.theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: widget.theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide(
                            color: widget.theme.accent,
                            width: 1.0,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    enabled: !_recordingActionBusy,
                    label: widget.isRecordingVoice ? '停止并保存语音留声' : '录制语音留声',
                    child: SpringPressable(
                      key: const Key('postcard_record_voice_btn'),
                      onTap: _recordingActionBusy ? null : _handleAddVoiceEntry,
                      borderRadius: 12,
                      child: Container(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: widget.isRecordingVoice
                              ? widget.theme.dangerColor
                              : widget.theme.surfaceSecondary.withValues(
                                  alpha: 0.65,
                                ),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: widget.isRecordingVoice
                                ? Colors.transparent
                                : widget.theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Icon(
                          widget.isRecordingVoice
                              ? Icons.stop_rounded
                              : Icons.mic_none_rounded,
                          size: 19,
                          color: widget.isRecordingVoice
                              ? widget.theme.onDanger
                              : widget.theme.accent,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    enabled: !_sendingDiary,
                    label: '发送交换日记',
                    child: SpringPressable(
                      key: const Key('postcard_send_diary_btn'),
                      onTap: _sendingDiary ? null : _sendDiaryText,
                      borderRadius: 12,
                      child: Container(
                        constraints: const BoxConstraints(
                          minWidth: 48,
                          minHeight: 44,
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: widget.theme.controlActiveBg.withValues(
                            alpha: _sendingDiary ? 0.55 : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          _sendingDiary ? '同步中' : '落笔',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.controlActiveFg,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );

        final Widget panelContent = widget.embeddedSpreadMode
            ? Padding(
                key: const Key('postcard_exchange_panel'),
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                child: body,
              )
            : OpticalSurfaceCard(
                key: const Key('postcard_exchange_panel'),
                theme: widget.theme,
                padding: const EdgeInsets.all(16),
                child: body,
              );

        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            if (_highlightScope.isFocusing) {
              _highlightScope.clearFocus();
            }
          },
          child: panelContent,
        );
      },
    );
  }

  Widget _buildLegacySoloMemorySection(
    List<WhisperNote> legacyWhispers,
    VoiceNoteAttachment? legacyVoice,
  ) {
    final int totalWhispers = legacyWhispers.length;
    final bool canCollapse = totalWhispers > _collapsedLegacyWhisperLimit;
    final int visibleCount = (!canCollapse || _legacyExpanded)
        ? totalWhispers
        : _collapsedLegacyWhisperLimit;

    return Container(
      key: const Key('postcard_legacy_memories_section'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.36),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.history_edu_outlined,
                size: 14,
                color: widget.theme.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '配对前单人记忆',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Text(
                '完整珍藏',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 10.6,
                ),
              ),
            ],
          ),
          if (legacyWhispers.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (var i = 0; i < visibleCount; i++) ...<Widget>[
              if (i > 0) const SizedBox(height: 6),
              Container(
                key: Key('postcard_legacy_whisper_$i'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: widget.theme.cardSurfaceBg.withValues(alpha: 0.85),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            legacyWhispers[i].author,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (legacyWhispers[i].timeLabel.isNotEmpty) ...<
                          Widget
                        >[
                          const SizedBox(width: 8),
                          Flexible(
                            flex: 0,
                            child: Text(
                              legacyWhispers[i].timeLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                color: widget.theme.textSecondary,
                                fontSize: 10.2,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    MorandiHighlightText(
                      key: ValueKey<String>(
                        'postcard_legacy_whisper_highlight_${widget.photoId}_$i',
                      ),
                      text: legacyWhispers[i].text,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13,
                        height: 1.4,
                      ),
                      theme: widget.theme,
                      highlights: legacyWhispers[i].highlights,
                      interactive: false,
                    ),
                  ],
                ),
              ),
            ],
            if (canCollapse) ...<Widget>[
              const SizedBox(height: 6),
              Semantics(
                button: true,
                excludeSemantics: true,
                label: _legacyExpanded
                    ? '收起配对前单人记忆'
                    : '展开全部 $totalWhispers 条配对前单人记忆',
                child: SpringPressable(
                  key: const Key('postcard_legacy_toggle_expand_btn'),
                  onTap: () {
                    _highlightScope.clearFocus();
                    unawaited(
                      HapticsService.instance.trigger(HapticCue.lightTap),
                    );
                    setState(() => _legacyExpanded = !_legacyExpanded);
                  },
                  borderRadius: 10,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.cardSurfaceBg.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: widget.theme.cardBorderColor,
                        width: 0.5,
                      ),
                    ),
                    child: Text(
                      _legacyExpanded
                          ? '收起单人记忆'
                          : '展开剩余 ${totalWhispers - _collapsedLegacyWhisperLimit} 条单人记忆（共 $totalWhispers 条）',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.accent,
                        fontSize: 11.4,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
          if (legacyVoice != null) ...<Widget>[
            const SizedBox(height: 8),
            Semantics(
              button: true,
              enabled: widget.onToggleLegacyVoice != null,
              label: widget.isLegacyVoicePlaying
                  ? '暂停播放配对前单人留声'
                  : '播放配对前单人留声（${_formatDuration(legacyVoice.durationMs)}）',
              child: SpringPressable(
                key: const Key('postcard_legacy_voice_play_btn'),
                onTap: widget.onToggleLegacyVoice,
                borderRadius: 12,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.cardSurfaceBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: widget.isLegacyVoicePlaying
                          ? widget.theme.accent
                          : widget.theme.cardBorderColor,
                      width: widget.isLegacyVoicePlaying ? 0.9 : 0.6,
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        widget.isLegacyVoicePlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_outline_rounded,
                        size: 20,
                        color: widget.theme.accent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SizedBox(
                          height: 16,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: _normalizeBars(legacyVoice.waveformBars)
                                .map((v) {
                                  return Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 1.5,
                                      ),
                                      child: Container(
                                        height: (4 + 12 * v).clamp(4.0, 16.0),
                                        decoration: BoxDecoration(
                                          color: widget.isLegacyVoicePlaying
                                              ? widget.theme.accent
                                              : widget.theme.textSecondary
                                                    .withValues(alpha: 0.45),
                                          borderRadius: BorderRadius.circular(
                                            99,
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                })
                                .toList(growable: false),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatDuration(legacyVoice.durationMs),
                        style: ThemeTypography.monoMetaStyle(
                          color: widget.theme.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  bool _isLocalHistory(ExchangeDiaryEntry entry) => widget.historyOnly ||
      (widget.archivedEntries.any((saved) => saved.entryId == entry.entryId) &&
          widget.store.mergeEngine.diaryEntryById(entry.entryId) == null);

  Widget _buildDiaryEntryCard(ExchangeDiaryEntry entry) {
    final isMine = entry.authorMemberId == widget.store.myMemberId;
    final author = _memberName(entry.authorMemberId);
    final isPlaying = _playingEntryId == entry.entryId;
    final isAcking = _ackingEntryIds.contains(entry.entryId);

    final partnerRead = entry.readReceipts.keys.any(
      (id) => id != entry.authorMemberId,
    );
    final partnerListened = entry.listenedReceipts.keys.any(
      (id) => id != entry.authorMemberId,
    );
    final iReadIt = entry.isReadBy(widget.store.myMemberId);
    final iListenedIt = entry.isListenedBy(widget.store.myMemberId);

    final String? postmarkLabel;
    if (isMine) {
      if (entry.hasVoiceNote && partnerListened) {
        postmarkLabel = 'Ta 已听';
      } else if (partnerRead) {
        postmarkLabel = 'Ta 已阅';
      } else {
        postmarkLabel = '静候拆阅';
      }
    } else {
      if (entry.hasVoiceNote && iListenedIt) {
        postmarkLabel = '我已听';
      } else if (iReadIt) {
        postmarkLabel = '我已阅';
      } else {
        postmarkLabel = null;
      }
    }

    return Container(
      key: Key('diary_entry_${entry.entryId}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isMine
            ? widget.theme.surfaceSecondary.withValues(alpha: 0.42)
            : widget.theme.accentSoft.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isMine ? widget.theme.roseInk : widget.theme.accent,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  author,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              if (_isLocalHistory(entry))
                const Text('历史')
              else if (postmarkLabel != null)
                _GentlePostmarkStamp(
                  key: Key('diary_postmark_${entry.entryId}'),
                  theme: widget.theme,
                  label: postmarkLabel,
                  highlighted: postmarkLabel.contains('已'),
                )
              else
                Semantics(
                  button: true,
                  excludeSemantics: true,
                  enabled: !isAcking,
                  label: '轻印已阅',
                  child: SpringPressable(
                    key: Key('diary_ack_read_${entry.entryId}'),
                    onTap: isAcking ? null : () => _handleAckReadEntry(entry),
                    borderRadius: 999,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.cardSurfaceBg,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: widget.theme.cardBorderColor,
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            isAcking ? '盖章中…' : '轻印已阅',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.accent,
                              fontSize: 10.8,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (entry.text.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Builder(
              builder: (context) {
                final int rollbackRev = _highlightRollbackRev[entry.entryId] ?? 0;
                final bool canEditHighlight = !_isLocalHistory(entry) && _canEditDiaryHighlights;
                return MorandiHighlightText(
                  key: ValueKey<String>(
                    rollbackRev == 0
                        ? 'diary_highlight_text_${entry.entryId}'
                        : 'diary_highlight_text_${entry.entryId}_r$rollbackRev',
                  ),
                  text: entry.text,
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 13.6,
                  ),
                  theme: widget.theme,
                  highlights: entry.highlights,
                  scopeController: _highlightScope,
                  itemId: 'diary_${entry.entryId}',
                  interactive: canEditHighlight,
                  onHighlightsChanged: canEditHighlight
                      ? (nextSpans) => unawaited(
                            _handleDiaryHighlightsChanged(
                              entry.entryId,
                              nextSpans,
                            ),
                          )
                      : null,
                );
              },
            ),
          ],
          if (entry.hasVoiceNote) ...<Widget>[
            const SizedBox(height: 8),
            Semantics(
              button: true,
              label: isPlaying
                  ? '暂停播放 $author 的语音留声'
                  : '播放 $author 的语音留声（${_formatDuration(entry.voiceDurationMs)}）',
              child: SpringPressable(
                key: Key('diary_voice_play_${entry.entryId}'),
                onTap: () => _playVoiceEntry(entry),
                borderRadius: 12,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.cardSurfaceBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: isPlaying
                          ? widget.theme.accent
                          : widget.theme.cardBorderColor,
                      width: isPlaying ? 0.9 : 0.6,
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        isPlaying
                            ? Icons.pause_circle_filled_rounded
                            : Icons.play_circle_outline_rounded,
                        size: 20,
                        color: widget.theme.accent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: SizedBox(
                          height: 16,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: _normalizeBars(entry.waveformBars).map((
                              v,
                            ) {
                              return Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 1.5,
                                  ),
                                  child: Container(
                                    height: (4 + 12 * v).clamp(4.0, 16.0),
                                    decoration: BoxDecoration(
                                      color: isPlaying
                                          ? widget.theme.accent
                                          : widget.theme.textSecondary
                                                .withValues(alpha: 0.45),
                                      borderRadius: BorderRadius.circular(99),
                                    ),
                                  ),
                                ),
                              );
                            }).toList(growable: false),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        _formatDuration(entry.voiceDurationMs),
                        style: ThemeTypography.monoMetaStyle(
                          color: widget.theme.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<double> _normalizeBars(List<double> raw) {
    if (raw.isEmpty) {
      return const <double>[0.35, 0.7, 0.5, 0.85, 0.45, 0.75, 0.6, 0.4];
    }
    return raw.take(12).toList(growable: false);
  }
}

class _GentlePostmarkStamp extends StatelessWidget {
  const _GentlePostmarkStamp({
    super.key,
    required this.theme,
    required this.label,
    required this.highlighted,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final color = highlighted ? theme.warmGoldInk : theme.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.55), width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            highlighted ? Icons.verified_outlined : Icons.schedule_rounded,
            size: 10.5,
            color: color,
          ),
          const SizedBox(width: 3),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: color,
              fontSize: 10.4,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

/// 三态双心情感收藏按钮（单心 / Ta 偷偷喜欢 / 金色叠心双人挚爱）。
class DualFavoriteHeartButton extends StatefulWidget {
  const DualFavoriteHeartButton({
    super.key,
    required this.theme,
    this.store,
    this.photoId,
    this.stateOverride,
    this.onToggle,
    this.showLabel = true,
  }) : assert(
         stateOverride != null || (store != null && photoId != null),
         '必须提供 stateOverride 或 (store + photoId)',
       );

  final AdaptivePhotoTheme theme;
  final CoupleSpaceStore? store;
  final String? photoId;
  final DualHeartState? stateOverride;
  final VoidCallback? onToggle;
  final bool showLabel;

  @override
  State<DualFavoriteHeartButton> createState() =>
      _DualFavoriteHeartButtonState();
}

class _DualFavoriteHeartButtonState extends State<DualFavoriteHeartButton> {
  bool _toggling = false;

  bool get _canInteract =>
      widget.onToggle != null ||
      (widget.store != null && widget.photoId != null);

  Future<void> _handleTap(DualHeartState state) async {
    if (!_canInteract || _toggling) return;
    if (widget.onToggle != null) {
      widget.onToggle!();
      return;
    }
    final CoupleSpaceStore? targetStore = widget.store;
    final String? targetPhotoId = widget.photoId;
    if (targetStore == null || targetPhotoId == null) return;

    setState(() => _toggling = true);
    final nextLiked = !state.includesMine;
    final willBecomeMutual = nextLiked && state.includesPartner;
    unawaited(
      HapticsService.instance.trigger(
        willBecomeMutual ? HapticCue.sparkleCharge : HapticCue.lightTap,
      ),
    );
    try {
      await targetStore.toggleDualHeart(
        photoId: targetPhotoId,
        liked: nextLiked,
      );
      if (mounted && willBecomeMutual) {
        GlassToast.show(
          context,
          '达成金色双人挚爱 · 已开启防误删保护锁',
          theme: widget.theme,
          icon: Icons.auto_awesome_rounded,
        );
      }
    } on SyncSecurityViolationException {
      if (mounted) {
        GlassToast.show(
          context,
          '双心收藏校验未通过，请稍后重试',
          theme: widget.theme,
          icon: Icons.shield_outlined,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '双心收藏暂未同步成功，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _toggling = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final CoupleSpaceStore? targetStore = widget.store;
    if (targetStore == null) {
      return _buildButton(context, widget.stateOverride ?? DualHeartState.none);
    }
    return AnimatedBuilder(
      animation: targetStore,
      builder: (context, _) {
        final state =
            widget.stateOverride ??
            (widget.photoId != null
                ? targetStore.dualHeartStateOf(widget.photoId!)
                : DualHeartState.none);
        return _buildButton(context, state);
      },
    );
  }

  static const Color _roseFavoriteColor = Color(0xFFE05263);

  Widget _buildButton(BuildContext context, DualHeartState state) {
    final bool isMutual = state == DualHeartState.mutual;
    final bool isPartnerOnly = state == DualHeartState.partnerOnly;
    final bool isMineOnly = state == DualHeartState.mineOnly;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);

    final Color goldInk = widget.theme.warmGoldInk;
    final Color roseInk = _roseFavoriteColor;

    final Color bgColor = switch (state) {
      DualHeartState.mutual => goldInk.withValues(alpha: 0.16),
      DualHeartState.partnerOnly => roseInk.withValues(alpha: 0.12),
      DualHeartState.mineOnly => roseInk.withValues(alpha: 0.14),
      DualHeartState.none => widget.theme.cardSurfaceBg,
    };
    final Color borderColor = switch (state) {
      DualHeartState.mutual => goldInk.withValues(alpha: 0.65),
      DualHeartState.partnerOnly => roseInk.withValues(alpha: 0.45),
      DualHeartState.mineOnly => roseInk.withValues(alpha: 0.52),
      DualHeartState.none => widget.theme.cardBorderColor,
    };
    final Color labelColor = switch (state) {
      DualHeartState.mutual => goldInk,
      DualHeartState.partnerOnly => roseInk,
      DualHeartState.mineOnly => roseInk,
      DualHeartState.none => widget.theme.textSecondary,
    };

    final bool interactive = _canInteract && !_toggling;

    final Widget heartIcon = SizedBox(
      key: ValueKey<String>('heart_state_${state.name}'),
      width: isMutual ? 24 : 18,
      height: 18,
      child: isMutual
          ? Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Positioned(
                  left: 0,
                  top: 1,
                  child: Icon(
                    Icons.favorite_rounded,
                    size: 16,
                    color: roseInk,
                  ),
                ),
                Positioned(
                  left: 8,
                  top: 0,
                  child: Icon(
                    Icons.favorite_rounded,
                    size: 17,
                    color: goldInk,
                  ),
                ),
              ],
            )
          : Icon(
              isMineOnly
                  ? Icons.favorite_rounded
                  : Icons.favorite_border_rounded,
              size: 17,
              color: (isMineOnly || isPartnerOnly)
                  ? roseInk
                  : widget.theme.textSecondary,
            ),
    );

    return Semantics(
      button: _canInteract,
      enabled: interactive,
      toggled: state.includesMine,
      label: state.label,
      child: SpringPressable(
        key: const Key('dual_favorite_heart_btn'),
        onTap: interactive ? () => _handleTap(state) : null,
        borderRadius: 999,
        feedbackStyle: isMutual || isMineOnly || isPartnerOnly
            ? SpringFeedbackStyle.ritual
            : SpringFeedbackStyle.subtle,
        child: Container(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          padding: EdgeInsets.symmetric(
            horizontal: widget.showLabel ? 12 : 10,
            vertical: 8,
          ),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: borderColor, width: 0.7),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              reduceMotion
                  ? heartIcon
                  : AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutBack,
                      switchOutCurve: Curves.easeInCubic,
                      transitionBuilder: (child, anim) =>
                          ScaleTransition(scale: anim, child: child),
                      child: heartIcon,
                    ),
              if (widget.showLabel) ...<Widget>[
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    state.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: labelColor,
                      fontSize: 12,
                      fontWeight: isMutual || isMineOnly || isPartnerOnly
                          ? FontWeight.w600
                          : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 呼出 V11.5 极简相册共享与协作卡（打开即平铺 3 张大白话模式卡、点选即生效、零工程黑话）。
///
/// - 手机竖屏：居中精致浮卡（外圆角 `28dp`，左右留白 `16dp`，`SingleChildScrollView` 防极窄大字溢出）；
/// - 平板横/竖屏：居中 `440dp` 限宽精装浮窗，背景静态半透明柔罩轻暗；
/// - 完整适配 6 套 `GalleryThemePack` 深浅主题与 `AppMotion.reduceMotionOf(context)`。
Future<void> showAlbumCollabModeSheet(
  BuildContext context, {
  required CoupleSpaceStore store,
  required AdaptivePhotoTheme theme,
  required String albumId,
  required String albumTitle,
  CoupleLibraryBridge? coupleLibraryBridge,
  Listenable? themeListenable,
  AdaptivePhotoTheme Function()? themeResolver,
  VoidCallback? onCopyEncryptedToken,
  VoidCallback? onSendWaxInvite,
  VoidCallback? onManageCoupleSpace,
}) {
  final AppWindowSpec spec = AppWindowSpec.of(context);
  final bool reduceMotion = AppMotion.reduceMotionOf(context);
  final Color barrierColor = theme.pack.opticalShadowInk.withValues(
    alpha: theme.isLight ? 0.28 : 0.50,
  );
  final GallerySheetPresentation resolvedPresentation = spec.isTabletDevice
      ? GallerySheetPresentation.dialog
      : GallerySheetPresentation.bottomSheet;

  Widget wrapLiveTheme(
    Widget Function(AdaptivePhotoTheme activeTheme) buildShell,
  ) {
    if (themeListenable == null || themeResolver == null) {
      return GalleryModalSheetScope(
        presentation: resolvedPresentation,
        theme: theme,
        child: buildShell(theme),
      );
    }
    return AnimatedBuilder(
      animation: themeListenable,
      builder: (ctx, _) {
        final AdaptivePhotoTheme activeTheme = themeResolver();
        return GalleryModalSheetScope(
          presentation: resolvedPresentation,
          theme: activeTheme,
          child: buildShell(activeTheme),
        );
      },
    );
  }

  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '共享《$albumTitle》',
    barrierColor: barrierColor,
    transitionDuration: reduceMotion ? Duration.zero : AppMotion.quickSwitch,
    pageBuilder: (dialogCtx, _, _) {
      return wrapLiveTheme(
        (activeTheme) => _AlbumCollabShareCardDialogShell(
          theme: activeTheme,
          albumTitle: albumTitle,
          child: AlbumCollabModeSheetContent(
            store: store,
            theme: activeTheme,
            albumId: albumId,
            albumTitle: albumTitle,
            coupleLibraryBridge: coupleLibraryBridge,
            onCopyEncryptedToken: onCopyEncryptedToken,
            onSendWaxInvite: onSendWaxInvite,
            onManageCoupleSpace: onManageCoupleSpace,
            onClose: () => Navigator.of(dialogCtx).maybePop(),
          ),
        ),
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      if (reduceMotion) return child;
      return _AlbumCollabCardTransition(animation: animation, child: child);
    },
  );
}

class _AlbumCollabCardTransition extends StatefulWidget {
  const _AlbumCollabCardTransition({
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  State<_AlbumCollabCardTransition> createState() =>
      _AlbumCollabCardTransitionState();
}

class _AlbumCollabCardTransitionState extends State<_AlbumCollabCardTransition> {
  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.94,
    end: 1.0,
  );

  late CurvedAnimation _curved;
  late Animation<double> _scale;

  void _initAnimations(Animation<double> parent) {
    _curved = CurvedAnimation(
      parent: parent,
      curve: AppMotion.switchCurve,
      reverseCurve: Curves.easeInCubic,
    );
    _scale = _scaleTween.animate(_curved);
  }

  @override
  void initState() {
    super.initState();
    _initAnimations(widget.animation);
  }

  @override
  void didUpdateWidget(covariant _AlbumCollabCardTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curved.dispose();
      _initAnimations(widget.animation);
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: <Widget>[
        // 静态半透明暖黑柔罩配合 FadeTransition，消除入场期逐帧全屏实时模糊卷积开销
        Positioned.fill(
          child: IgnorePointer(
            child: FadeTransition(
              opacity: _curved,
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: Alignment.center,
                    radius: 1.05,
                    colors: <Color>[
                      Color(0x16161412),
                      Color(0x4412100E),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        FadeTransition(
          opacity: _curved,
          child: ScaleTransition(scale: _scale, child: widget.child),
        ),
      ],
    );
  }
}

class _AlbumCollabShareCardDialogShell extends StatelessWidget {
  const _AlbumCollabShareCardDialogShell({
    required this.theme,
    required this.albumTitle,
    required this.child,
  });

  static const double tabletCardMaxWidth = 440.0;
  static const double cardCornerRadius = 28.0;

  final AdaptivePhotoTheme theme;
  final String albumTitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets safePadding = MediaQuery.paddingOf(context);
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final AppWindowSpec spec = AppWindowSpec.fromSize(screenSize);
    final bool isTablet = spec.isTabletDevice;
    final double horizontalMargin = isTablet ? 24.0 : 16.0;
    final double maxCardWidth = isTablet
        ? math.min(
            tabletCardMaxWidth,
            math.max(240.0, screenSize.width - 48.0),
          )
        : (spec.isPhoneLandscape
              ? math.min(
                  tabletCardMaxWidth,
                  math.max(240.0, screenSize.width - 32.0),
                )
              : math.max(240.0, screenSize.width - horizontalMargin * 2));
    final double verticalTop = math.max(16.0, safePadding.top + 12.0);
    final double verticalBottom = math.max(
      math.max(16.0, safePadding.bottom + 12.0),
      keyboardInset + 12.0,
    );
    final double maxCardHeight = math.max(
      200.0,
      screenSize.height - verticalTop - verticalBottom,
    );

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: '共享《$albumTitle》',
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          horizontalMargin,
          verticalTop,
          horizontalMargin,
          verticalBottom,
        ),
        child: MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: Center(
            child: RepaintBoundary(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxCardWidth,
                  maxHeight: maxCardHeight,
                ),
                child: Container(
                  key: const Key('album_collab_mode_sheet'),
                  decoration: BoxDecoration(
                    color: theme.glassFillElevated,
                    borderRadius: BorderRadius.circular(cardCornerRadius),
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.6,
                    ),
                    boxShadow: theme.opticalCardShadows(elevation: 1.35),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(cardCornerRadius),
                    child: OpticalRimOverlay(
                      theme: theme,
                      borderRadius: cardCornerRadius,
                      strokeWidth: 0.65,
                      child: Material(
                        type: MaterialType.transparency,
                        child: child,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class AlbumCollabModeSheetContent extends StatefulWidget {
  const AlbumCollabModeSheetContent({
    super.key,
    required this.store,
    required this.theme,
    required this.albumId,
    required this.albumTitle,
    this.coupleLibraryBridge,
    this.onCopyEncryptedToken,
    this.onSendWaxInvite,
    this.onManageCoupleSpace,
    this.onClose,
    this.initiallyExpanded = true,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String albumId;
  final String albumTitle;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final VoidCallback? onCopyEncryptedToken;
  final VoidCallback? onSendWaxInvite;
  final VoidCallback? onManageCoupleSpace;
  final VoidCallback? onClose;
  final bool initiallyExpanded;

  @override
  State<AlbumCollabModeSheetContent> createState() =>
      _AlbumCollabModeSheetContentState();
}

class _AlbumCollabModeSheetContentState
    extends State<AlbumCollabModeSheetContent> {
  late AlbumCollabMode _selectedMode;
  late final TextEditingController _teaserCtrl;
  bool _submitting = false;
  bool _syncing = false;
  String? _queuedTeaserText;

  @override
  void initState() {
    super.initState();
    final existing = widget.store.mergeEngine.albums[widget.albumId];
    _selectedMode = existing?.collabMode ?? AlbumCollabMode.equal;
    _teaserCtrl = TextEditingController(
      text: existing?.surpriseTeaserTitle.isNotEmpty == true
          ? existing!.surpriseTeaserTitle
          : '一份偷偷准备好的惊喜相册',
    );
  }

  @override
  void dispose() {
    _teaserCtrl.dispose();
    super.dispose();
  }

  void _closeSheet() {
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    if (widget.onClose != null) {
      widget.onClose!();
      return;
    }
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).maybePop();
    }
  }

  static String _friendlyModeTitle(AlbumCollabMode mode) => switch (mode) {
    AlbumCollabMode.equal => '一起管理',
    AlbumCollabMode.curatorGuarded => '我来整理',
    AlbumCollabMode.surpriseBox => '偷偷准备惊喜',
  };

  static String _friendlyModeDesc(AlbumCollabMode mode) => switch (mode) {
    AlbumCollabMode.equal => '双方都能加照片、排序和删除',
    AlbumCollabMode.curatorGuarded => 'Ta 可以加照片和留言，只有我能删改',
    AlbumCollabMode.surpriseBox => '先藏着不给 Ta 看，挑好后一键送出',
  };

  static IconData _modeIcon(AlbumCollabMode mode) => switch (mode) {
    AlbumCollabMode.equal => Icons.people_outline_rounded,
    AlbumCollabMode.curatorGuarded => Icons.shield_outlined,
    AlbumCollabMode.surpriseBox => Icons.card_giftcard_outlined,
  };

  Future<void> _selectAndSaveMode(
    AlbumCollabMode targetMode,
    AdaptivePhotoTheme activeTheme,
  ) async {
    if (_submitting) return;
    final AlbumCollabMode previousMode = _selectedMode;
    unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    setState(() {
      _selectedMode = targetMode;
      _submitting = true;
    });

    try {
      final existing = widget.store.mergeEngine.albums[widget.albumId];
      final String trimmedTeaser = targetMode == AlbumCollabMode.surpriseBox
          ? _teaserCtrl.text.trim()
          : '';
      final bool unchanged =
          existing != null &&
          existing.collabMode == targetMode &&
          (existing.surpriseTeaserTitle == trimmedTeaser ||
              targetMode != AlbumCollabMode.surpriseBox);

      final MergeApplyResult res = await widget.store.configureAlbumCollab(
        albumId: widget.albumId,
        title: widget.albumTitle,
        mode: targetMode,
        surpriseTeaserTitle: trimmedTeaser,
      );
      if (!mounted) return;
      if (!res.didMutateState && !unchanged) {
        setState(() {
          _selectedMode = existing?.collabMode ?? previousMode;
        });
        final String reason =
            res.outcome == MergeApplyOutcome.blockedByCuratorGuard
            ? '当前相册由对方整理，仅对方可修改权限设置'
            : (res.message.isNotEmpty ? res.message : '权限设置未能生效，请稍后重试');
        GlassToast.show(
          context,
          reason,
          theme: activeTheme,
          icon: Icons.shield_outlined,
        );
        return;
      }

      final String toastMsg = targetMode == AlbumCollabMode.surpriseBox
          ? '已设为「偷偷准备惊喜」，挑好后可一键送给 Ta'
          : '已切换为「${_friendlyModeTitle(targetMode)}」';
      GlassToast.show(
        context,
        toastMsg,
        theme: activeTheme,
        icon: Icons.check_circle_outline_rounded,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      setState(() {
        _selectedMode =
            widget.store.mergeEngine.albums[widget.albumId]?.collabMode ??
            previousMode;
      });
      GlassToast.show(
        context,
        '预告文案包含受限字符，请修改后重试',
        theme: activeTheme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _selectedMode =
            widget.store.mergeEngine.albums[widget.albumId]?.collabMode ??
            previousMode;
      });
      GlassToast.show(
        context,
        '切换共享方式失败，请稍后重试',
        theme: activeTheme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
      final String? pendingTeaser = _queuedTeaserText;
      if (pendingTeaser != null &&
          mounted &&
          _selectedMode == AlbumCollabMode.surpriseBox) {
        _queuedTeaserText = null;
        unawaited(_persistSurpriseTeaser(pendingTeaser, activeTheme));
      }
    }
  }

  Future<void> _persistSurpriseTeaser(
    String rawText,
    AdaptivePhotoTheme activeTheme,
  ) async {
    if (_selectedMode != AlbumCollabMode.surpriseBox) return;
    if (_submitting) {
      _queuedTeaserText = rawText;
      return;
    }
    final existing = widget.store.mergeEngine.albums[widget.albumId];
    final String trimmed = rawText.trim();
    if (existing != null &&
        existing.collabMode == AlbumCollabMode.surpriseBox &&
        existing.surpriseTeaserTitle == trimmed) {
      return;
    }
    _submitting = true;
    try {
      await widget.store.configureAlbumCollab(
        albumId: widget.albumId,
        title: widget.albumTitle,
        mode: AlbumCollabMode.surpriseBox,
        surpriseTeaserTitle: trimmed,
      );
    } catch (_) {
      // 悬念语实时保存失败不打断输入体验，点击「现在送给 Ta」时会再兜底提交一次。
    } finally {
      _submitting = false;
      final String? next = _queuedTeaserText;
      if (next != null && next != rawText && mounted) {
        _queuedTeaserText = null;
        unawaited(_persistSurpriseTeaser(next, activeTheme));
      } else {
        _queuedTeaserText = null;
      }
    }
  }

  Future<void> _revealSurprise(AdaptivePhotoTheme activeTheme) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
    try {
      // 揭晓前确保用户刚输入的最新悬念语已写入。
      final existing = widget.store.mergeEngine.albums[widget.albumId];
      final String trimmedTeaser = _teaserCtrl.text.trim();
      if (existing == null ||
          existing.collabMode != AlbumCollabMode.surpriseBox ||
          existing.surpriseTeaserTitle != trimmedTeaser) {
        await widget.store.configureAlbumCollab(
          albumId: widget.albumId,
          title: widget.albumTitle,
          mode: AlbumCollabMode.surpriseBox,
          surpriseTeaserTitle: trimmedTeaser,
        );
      }

      bool revealed = false;
      String failReason = '';
      if (widget.coupleLibraryBridge != null) {
        revealed = await widget.coupleLibraryBridge!
            .revealSurpriseAlbumAndSync(widget.albumId);
      } else if (widget.store.onRevealSurpriseAlbum != null) {
        revealed = await widget.store.onRevealSurpriseAlbum!(widget.albumId);
      } else {
        final MergeApplyResult res = await widget.store.revealSurpriseAlbum(
          widget.albumId,
        );
        revealed = res.didMutateState;
        failReason = res.message;
        if (revealed) {
          unawaited(
            widget.store.syncNow().then((_) {}, onError: (Object _) {}),
          );
        }
      }

      if (!mounted) return;
      if (!revealed) {
        GlassToast.show(
          context,
          failReason.isNotEmpty ? failReason : '这份惊喜已经送给 Ta 啦',
          theme: activeTheme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      GlassToast.show(
        context,
        '惊喜已送给 Ta！相册与照片正在加密同步',
        theme: activeTheme,
        icon: Icons.auto_awesome_rounded,
      );
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '揭晓校验未通过，请稍后重试',
        theme: activeTheme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '送出惊喜暂未成功，请稍后重试',
        theme: activeTheme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _handleSyncAlbumNow(AdaptivePhotoTheme activeTheme) async {
    if (_syncing || _submitting) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    setState(() => _syncing = true);
    try {
      if (widget.coupleLibraryBridge != null) {
        // 严禁传 force: true 导致重复造 opId 塞爆同步队列，仅执行幂等增量同步。
        await widget.coupleLibraryBridge!.triggerInitialBackfillIfNeeded();
      } else {
        widget.store.onRequestBackfill?.call();
      }
      final summary = await widget.store.syncNow();
      if (!mounted) return;
      if (summary.executed || widget.store.hasLiveConnectedPeer) {
        GlassToast.show(
          context,
          '已开始同步《${widget.albumTitle}》给 Ta',
          theme: activeTheme,
          icon: Icons.sync_rounded,
        );
      } else {
        GlassToast.show(
          context,
          '已加入同步队列，双方连上同一 Wi-Fi 后将自动同步',
          theme: activeTheme,
          icon: Icons.wifi_tethering_rounded,
        );
      }
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '同步请求暂未完成，稍后联网会自动重试',
        theme: activeTheme,
        icon: Icons.info_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
      }
    }
  }

  void _openCoupleSpacePage(AdaptivePhotoTheme activeTheme) {
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    if (widget.onManageCoupleSpace != null) {
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
      widget.onManageCoupleSpace!();
      return;
    }
    final NavigatorState navigator = Navigator.of(context);
    if (ModalRoute.of(context)?.isCurrent == true) {
      navigator.pop();
    }
    unawaited(
      navigator.push<void>(
        GalleryPageRoute<void>(
          builder: (_) => CoupleCoManageCenterPage(
            store: widget.store,
            theme: activeTheme,
            initialTab: CoupleCoManageTab.space,
            albumId: widget.albumId,
            albumTitle: widget.albumTitle,
            coupleLibraryBridge: widget.coupleLibraryBridge,
          ),
        ),
      ),
    );
  }

  static String _avatarInitial(String name, {required String fallback}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return fallback;
    return String.fromCharCode(trimmed.runes.first);
  }

  static String _resolvePartnerName(CoupleMember? partner, String myName) {
    final String raw = partner?.displayName.trim() ?? '';
    if (raw.isEmpty || (raw == '我' && myName == '我')) {
      final String devName = partner?.devices.isNotEmpty == true
          ? partner!.devices.first.deviceName.trim()
          : '';
      if (devName.isNotEmpty && devName != '我的手机' && devName != '我的平板') {
        return devName;
      }
      return 'Ta';
    }
    return raw;
  }

  static String _formatDevicesSummary(
    CoupleMember? member, {
    required bool isMe,
  }) {
    if (member == null || member.devices.isEmpty) {
      return isMe ? '我的设备' : '已配对设备';
    }
    final devices = member.devices;
    final bool hasPhone = devices.any(
      (d) => d.formFactor == DeviceFormFactor.phone,
    );
    final bool hasTablet = devices.any(
      (d) => d.formFactor == DeviceFormFactor.tablet,
    );
    final bool hasFoldable = devices.any(
      (d) => d.formFactor == DeviceFormFactor.foldable,
    );
    if (hasPhone && hasTablet) {
      if (devices.length == 2) {
        return isMe ? '我的手机与平板' : '手机与平板';
      }
      return isMe
          ? '手机与平板等 ${devices.length} 台'
          : '手机与平板 · ${devices.length} 台';
    }
    if (devices.length == 1) {
      final first = devices.first;
      final cleanName = first.deviceName.trim();
      if (cleanName.isNotEmpty && cleanName.length <= 12) {
        return cleanName;
      }
      return isMe ? '我的${first.formFactor.label}' : first.formFactor.label;
    }
    if (hasTablet && !hasPhone) {
      return '${isMe ? "我的" : ""}平板 · ${devices.length} 台';
    }
    if (hasFoldable) {
      return '${isMe ? "我的" : ""}折叠屏 · ${devices.length} 台';
    }
    return '${isMe ? "我的" : ""}设备 · ${devices.length} 台';
  }

  static String _resolveFriendlySyncStatus(CoupleSpaceStore store) {
    if (!store.isPaired || store.isSoloOffline) {
      return '尚未连线伴侣';
    }
    if (store.hasLiveConnectedPeer) {
      return '已连线 · 自动加密同步';
    }
    if (store.hasPendingOfflineQueue) {
      return '待同步 ${store.pendingOfflineOpCount} 项 · 连同 Wi-Fi 自动传';
    }
    return '等待同 Wi-Fi 自动同步';
  }

  @override
  Widget build(BuildContext context) {
    final activeTheme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final double textScale = MediaQuery.textScalerOf(context).scale(14.0) / 14.0;

    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final SharedAlbumMeta? existing =
            widget.store.mergeEngine.albums[widget.albumId];
        final bool isPaired = widget.store.isPaired;
        final CoupleSpace space = widget.store.space;
        final CoupleMember? me = space.me;
        final CoupleMember? partner = space.partner;

        final AlbumCollabMode activeMode =
            existing?.collabMode ?? _selectedMode;
        final bool showSurpriseControls =
            _selectedMode == AlbumCollabMode.surpriseBox ||
            existing?.isSealedSurprise == true;
        final bool isSealedSurprise = existing?.isSealedSurprise == true;

        final String effectiveCuratorId =
            (existing != null && existing.curatorMemberId.isNotEmpty)
            ? existing.curatorMemberId
            : widget.store.myMemberId;
        final bool iAmCurator = effectiveCuratorId == widget.store.myMemberId;
        final bool blockedByPartnerCurator =
            existing != null &&
            !existing.canMutateStructure(widget.store.myMemberId);

        final String meDisplayName =
            me != null && me.displayName.trim().isNotEmpty
            ? me.displayName.trim()
            : '我';
        final String partnerDisplayName = _resolvePartnerName(
          partner,
          meDisplayName,
        );

        final String myRoleLabel = iAmCurator
            ? (activeMode == AlbumCollabMode.curatorGuarded ? '整理者' : '一起管理')
            : (activeMode == AlbumCollabMode.curatorGuarded ? '可加图留言' : '一起管理');
        final String partnerRoleLabel = !isPaired
            ? '未连线'
            : (activeMode == AlbumCollabMode.surpriseBox && isSealedSurprise
                  ? '惊喜保密中'
                  : (!iAmCurator &&
                            partner != null &&
                            effectiveCuratorId == partner.memberId
                        ? '整理者'
                        : (activeMode == AlbumCollabMode.curatorGuarded
                              ? '可加图留言'
                              : '一起管理')));

        final String meSummary =
            '$meDisplayName · ${_formatDevicesSummary(me, isMe: true)}';
        final String partnerSummary = isPaired && partner != null
            ? '$partnerDisplayName · ${_formatDevicesSummary(partner, isMe: false)}'
            : '等待另一半加入';
        final String transportLabel = _resolveFriendlySyncStatus(widget.store);

        final Color pillSurface = activeTheme.surfaceSecondary;
        final Color innerWhitePill = activeTheme.isLight
            ? activeTheme.cardSurfaceBg
            : Color.alphaBlend(
                activeTheme.textPrimary.withValues(alpha: 0.08),
                activeTheme.cardSurfaceBg,
              );
        final Color meAvatarBg = activeTheme.isLight
            ? activeTheme.controlActiveBg
            : activeTheme.accent.withValues(alpha: 0.30);
        final Color meAvatarFg = activeTheme.isLight
            ? activeTheme.controlActiveFg
            : activeTheme.textPrimary;
        final Color partnerAvatarBg = isPaired
            ? (activeTheme.isLight
                  ? activeTheme.accent
                  : activeTheme.roseInk.withValues(alpha: 0.28))
            : pillSurface;
        final Color partnerAvatarFg = isPaired
            ? (activeTheme.isLight
                  ? activeTheme.onAccent
                  : activeTheme.textPrimary)
            : activeTheme.textSecondary;
        final bool isLiveSync = widget.store.hasLiveConnectedPeer;
        final Color syncAvatarBg = isLiveSync
            ? activeTheme.successColor.withValues(
                alpha: activeTheme.isLight ? 0.13 : 0.22,
              )
            : pillSurface;
        final Color syncAvatarFg = isLiveSync
            ? activeTheme.successColor
            : activeTheme.textSecondary;

        return LayoutBuilder(
          builder: (context, constraints) {
            final double availW = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 358.0;
            final bool compactCard = availW < 330.0;
            final double cardPad = compactCard ? 14.0 : 18.0;
            final double innerW = math.max(180.0, availW - cardPad * 2);
            final bool stackMemberMeta =
                innerW < 268.0 && textScale >= 1.30;
            final bool stackRevealButton =
                innerW < 280.0 || (textScale >= 1.35 && innerW < 320.0);

            final Widget headerRow = Row(
              children: <Widget>[
                Expanded(
                  child: Container(
                    key: const Key('album_collab_header_pill'),
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: pillSurface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: activeTheme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.people_outline_rounded,
                          size: 17,
                          color: activeTheme.textPrimary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '共享《${widget.albumTitle}》',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: activeTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (widget.coupleLibraryBridge case final bridge?)
                          if (bridge.canPin(widget.albumId))
                            AlbumCacheStar(bridge: bridge, albumId: widget.albumId, theme: activeTheme),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Semantics(
                  button: true,
                  label: '关闭共享设置',
                  child: SpringPressable(
                    key: const Key('album_collab_close_btn'),
                    onTap: _closeSheet,
                    borderRadius: 999,
                    feedbackStyle: SpringFeedbackStyle.subtle,
                    child: Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: pillSurface,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: activeTheme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: Icon(
                        Icons.close_rounded,
                        size: 19,
                        color: activeTheme.textPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            );

            // 未配对态：温暖直白的 1 步连线引导卡
            if (!isPaired) {
              return SingleChildScrollView(
                padding: EdgeInsets.all(cardPad),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    headerRow,
                    const SizedBox(height: 16),
                    Container(
                      key: const Key('album_collab_unpaired_guide'),
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: pillSurface.withValues(
                          alpha: activeTheme.isLight ? 0.65 : 0.72,
                        ),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(
                          color: activeTheme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Container(
                                width: 38,
                                height: 38,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: activeTheme.accentSoft,
                                ),
                                child: Icon(
                                  Icons.favorite_rounded,
                                  size: 19,
                                  color: activeTheme.accent,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  '连上另一半，一起珍藏这本相册',
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: activeTheme.textPrimary,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Text(
                            '扫码一步连线后，这本相册就会端到端加密同步给 Ta。你们可以自由选择「一起管理」「我来整理」或「偷偷准备惊喜」。',
                            style: ThemeTypography.bodyStyle(
                              color: activeTheme.textSecondary,
                              fontSize: 13.0,
                              height: 1.5,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: <Widget>[
                              for (final mode in AlbumCollabMode.values)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: innerWhitePill,
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: activeTheme.cardBorderColor,
                                      width: 0.6,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Icon(
                                        _modeIcon(mode),
                                        size: 13,
                                        color: activeTheme.accent,
                                      ),
                                      const SizedBox(width: 5),
                                      Text(
                                        _friendlyModeTitle(mode),
                                        style:
                                            ThemeTypography.editorialCaptionStyle(
                                              color: activeTheme.textPrimary,
                                              fontSize: 11.6,
                                              fontWeight: FontWeight.w500,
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
                    const SizedBox(height: 16),
                    _buildBottomActionPill(
                      buttonKey: const Key('album_collab_go_pair_btn'),
                      activeTheme: activeTheme,
                      icon: Icons.favorite_outline_rounded,
                      label: '一键去连线另一半',
                      backgroundColor: activeTheme.controlActiveBg,
                      foregroundColor: activeTheme.controlActiveFg,
                      hasBorder: false,
                      disabled: false,
                      onTap: () => _openCoupleSpacePage(activeTheme),
                    ),
                  ],
                ),
              );
            }

            // 已配对态：默认平铺 3 张大白话模式卡（点选即自动保存，0 保存确认钮）
            final Widget surpriseSection = showSurpriseControls
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        TextField(
                          key: const Key('surprise_teaser_field'),
                          controller: _teaserCtrl,
                          maxLength: 60,
                          onChanged: (value) => unawaited(
                            _persistSurpriseTeaser(value, activeTheme),
                          ),
                          onSubmitted: (value) => unawaited(
                            _persistSurpriseTeaser(value, activeTheme),
                          ),
                          style: ThemeTypography.bodyStyle(
                            color: activeTheme.textPrimary,
                            fontSize: 13.2,
                          ),
                          decoration: InputDecoration(
                            counterText: '',
                            labelText: '给 Ta 的惊喜预告（选填）',
                            hintText: '例如：偷偷攒了一整年的海边日落',
                            isDense: true,
                            filled: true,
                            fillColor: innerWhitePill,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: activeTheme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: activeTheme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: BorderSide(
                                color: activeTheme.accent,
                                width: 1.0,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        _buildSurpriseRevealCard(
                          activeTheme: activeTheme,
                          stackButton: stackRevealButton,
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(
                    key: ValueKey<String>('surprise_controls_hidden'),
                  );

            return SingleChildScrollView(
              padding: EdgeInsets.all(cardPad),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  headerRow,
                  const SizedBox(height: 14),

                  // 1. 默认平铺 3 张大白话共享方式卡片（点选即自动生效，零保存钮）
                  Container(
                    key: const Key('album_collab_mode_expanded_panel'),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: pillSurface.withValues(
                        alpha: activeTheme.isLight ? 0.65 : 0.72,
                      ),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: activeTheme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
                          child: Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '这本相册怎么共享',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: activeTheme.textSecondary,
                                    fontSize: 12.2,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              Text(
                                '点选即生效',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: activeTheme.accent,
                                  fontSize: 11.4,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (blockedByPartnerCurator) ...<Widget>[
                          Container(
                            key: const Key('collab_curator_guard_notice'),
                            margin: const EdgeInsets.only(bottom: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: activeTheme.warmGoldInk.withValues(
                                alpha: 0.12,
                              ),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: activeTheme.warmGoldInk.withValues(
                                  alpha: 0.35,
                                ),
                                width: 0.6,
                              ),
                            ),
                            child: Row(
                              children: <Widget>[
                                Icon(
                                  Icons.shield_outlined,
                                  size: 15,
                                  color: activeTheme.warmGoldInk,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '当前由 $partnerDisplayName 负责整理，仅对方可修改共享权限',
                                    style:
                                        ThemeTypography.editorialCaptionStyle(
                                          color: activeTheme.textPrimary,
                                          fontSize: 11.4,
                                        ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        for (final mode in AlbumCollabMode.values) ...<Widget>[
                          _buildModeOptionCard(
                            activeTheme: activeTheme,
                            innerWhitePill: innerWhitePill,
                            mode: mode,
                            title: _friendlyModeTitle(mode),
                            desc: _friendlyModeDesc(mode),
                            icon: _modeIcon(mode),
                            reduceMotion: reduceMotion,
                          ),
                          if (mode != AlbumCollabMode.values.last)
                            const SizedBox(height: 6),
                        ],
                        if (reduceMotion)
                          surpriseSection
                        else
                          AnimatedSize(
                            duration: AppMotion.quickSwitch,
                            curve: AppMotion.switchCurve,
                            alignment: Alignment.topCenter,
                            child: surpriseSection,
                          ),
                      ],
                    ),
                  ),

                  const SizedBox(height: 16),

                  // 2. 空间成员与同步状态
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Text(
                      '共享成员与状态',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: activeTheme.textSecondary,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  _buildMemberOrTransportRow(
                    rowKey: const Key('collab_member_row_me'),
                    activeTheme: activeTheme,
                    avatarBg: meAvatarBg,
                    avatarChild: Text(
                      _avatarInitial(meDisplayName, fallback: '我'),
                      style: ThemeTypography.sectionHeadingStyle(
                        color: meAvatarFg,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    primaryText: meSummary,
                    trailingText: myRoleLabel,
                    useMonoTrailing: false,
                    stackTrailing: stackMemberMeta,
                  ),
                  const SizedBox(height: 10),
                  _buildMemberOrTransportRow(
                    rowKey: const Key('collab_member_row_partner'),
                    activeTheme: activeTheme,
                    avatarBg: partnerAvatarBg,
                    avatarChild: partner != null
                        ? Text(
                            _avatarInitial(partnerDisplayName, fallback: 'Ta'),
                            style: ThemeTypography.sectionHeadingStyle(
                              color: partnerAvatarFg,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                          )
                        : Icon(
                            Icons.person_outline_rounded,
                            size: 18,
                            color: partnerAvatarFg,
                          ),
                    primaryText: partnerSummary,
                    trailingText: partnerRoleLabel,
                    useMonoTrailing: false,
                    stackTrailing: stackMemberMeta,
                  ),
                  const SizedBox(height: 10),
                  _buildMemberOrTransportRow(
                    rowKey: const Key('collab_sync_transport_row'),
                    activeTheme: activeTheme,
                    avatarBg: syncAvatarBg,
                    avatarChild: Icon(
                      isLiveSync
                          ? Icons.verified_user_outlined
                          : Icons.wifi_tethering_rounded,
                      size: 18,
                      color: syncAvatarFg,
                    ),
                    primaryText: '同步状态',
                    trailingText: transportLabel,
                    useMonoTrailing: false,
                    stackTrailing: stackMemberMeta,
                  ),

                  const SizedBox(height: 16),

                  // 3. 底部纯粹单主钮：立即同步本相册（彻底清除串台的复制设备码与离线包按钮）
                  _buildBottomActionPill(
                    buttonKey: const Key('album_collab_sync_now_btn'),
                    activeTheme: activeTheme,
                    icon: Icons.sync_rounded,
                    label: _syncing ? '正在同步本相册…' : '立即同步本相册',
                    backgroundColor: activeTheme.controlActiveBg,
                    foregroundColor: activeTheme.controlActiveFg,
                    hasBorder: false,
                    disabled: _syncing || _submitting,
                    onTap: () => unawaited(_handleSyncAlbumNow(activeTheme)),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSurpriseRevealCard({
    required AdaptivePhotoTheme activeTheme,
    required bool stackButton,
  }) {
    final Widget revealButton = Semantics(
      button: true,
      enabled: !_submitting,
      label: '现在送给 Ta，揭晓惊喜相册并立即同步',
      child: SpringPressable(
        key: const Key('reveal_surprise_wax_btn'),
        onTap: _submitting ? null : () => _revealSurprise(activeTheme),
        borderRadius: 999,
        child: Container(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 40),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
          decoration: BoxDecoration(
            color: activeTheme.warmGoldInk.withValues(
              alpha: _submitting ? 0.55 : 1.0,
            ),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            _submitting ? '送出中…' : '现在送给 Ta',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: activeTheme.onWarmGold,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );

    final Widget titleAndDesc = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          '惊喜筹备中 · Ta 暂时看不到',
          style: ThemeTypography.sectionHeadingStyle(
            color: activeTheme.textPrimary,
            fontSize: 13.5,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '挑好照片了吗？点击立刻揭晓并同步给 Ta',
          style: ThemeTypography.editorialCaptionStyle(
            color: activeTheme.textSecondary,
            fontSize: 11.4,
          ),
        ),
      ],
    );

    return OpticalSurfaceCard(
      key: const Key('surprise_box_reveal_card'),
      theme: activeTheme,
      borderRadius: 18,
      color: activeTheme.warmGoldInk.withValues(alpha: 0.11),
      borderColor: activeTheme.warmGoldInk.withValues(alpha: 0.42),
      borderWidth: 0.6,
      showRim: false,
      suppressShadow: true,
      padding: const EdgeInsets.all(12),
      child: stackButton
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const WaxSealMedallionWidget(
                      style: WaxSealStyle.amberHearts,
                      size: 38,
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: titleAndDesc),
                  ],
                ),
                const SizedBox(height: 10),
                revealButton,
              ],
            )
          : Row(
              children: <Widget>[
                const WaxSealMedallionWidget(
                  style: WaxSealStyle.amberHearts,
                  size: 40,
                ),
                const SizedBox(width: 10),
                Expanded(child: titleAndDesc),
                const SizedBox(width: 8),
                revealButton,
              ],
            ),
    );
  }

  Widget _buildModeOptionCard({
    required AdaptivePhotoTheme activeTheme,
    required Color innerWhitePill,
    required AlbumCollabMode mode,
    required String title,
    required String desc,
    required IconData icon,
    required bool reduceMotion,
  }) {
    final bool selected = _selectedMode == mode;
    final Widget checkIndicator = AnimatedScale(
      scale: selected ? 1.0 : 0.01,
      duration: reduceMotion ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutBack,
      child: selected
          ? Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: activeTheme.accent,
              ),
              child: Icon(
                Icons.check_rounded,
                size: 13.5,
                color: activeTheme.controlActiveFg,
              ),
            )
          : const SizedBox(width: 20, height: 20),
    );

    return Semantics(
      button: true,
      selected: selected,
      label: '$title：$desc',
      child: SpringPressable(
        key: Key('collab_mode_option_${mode.storageValue}'),
        onTap: _submitting
            ? null
            : () => unawaited(_selectAndSaveMode(mode, activeTheme)),
        borderRadius: 14,
        feedbackStyle: SpringFeedbackStyle.subtle,
        child: Container(
          constraints: const BoxConstraints(minHeight: 50),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? innerWhitePill
                : innerWhitePill.withValues(alpha: 0.48),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? activeTheme.accent.withValues(alpha: 0.78)
                  : activeTheme.cardBorderColor,
              width: selected ? 1.0 : 0.6,
            ),
            boxShadow: selected
                ? activeTheme.opticalCardShadows(compact: true, elevation: 0.45)
                : const <BoxShadow>[],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  icon,
                  size: 18,
                  color: selected
                      ? activeTheme.accent
                      : activeTheme.textSecondary,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: activeTheme.textPrimary,
                              fontSize: 13.8,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        checkIndicator,
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      desc,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: activeTheme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMemberOrTransportRow({
    required Key rowKey,
    required AdaptivePhotoTheme activeTheme,
    required Color avatarBg,
    required Widget avatarChild,
    required String primaryText,
    required String trailingText,
    required bool useMonoTrailing,
    required bool stackTrailing,
  }) {
    final TextStyle trailingStyle = useMonoTrailing
        ? ThemeTypography.monoMetaStyle(
            color: activeTheme.textSecondary,
            fontSize: 12.2,
            letterSpacing: 0.15,
            fontWeight: FontWeight.w500,
          )
        : ThemeTypography.editorialCaptionStyle(
            color: activeTheme.textSecondary,
            fontSize: 12.6,
            fontWeight: FontWeight.w500,
          );

    return Row(
      key: rowKey,
      children: <Widget>[
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: avatarBg, shape: BoxShape.circle),
          child: avatarChild,
        ),
        const SizedBox(width: 11),
        Expanded(
          child: stackTrailing
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      primaryText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: activeTheme.textPrimary,
                        fontSize: 13.8,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      trailingText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: trailingStyle,
                    ),
                  ],
                )
              : Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        primaryText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: activeTheme.textPrimary,
                          fontSize: 13.8,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      flex: 0,
                      child: Text(
                        trailingText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.right,
                        style: trailingStyle,
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildBottomActionPill({
    required Key buttonKey,
    required AdaptivePhotoTheme activeTheme,
    required IconData icon,
    required String label,
    required Color backgroundColor,
    required Color foregroundColor,
    required bool hasBorder,
    required bool disabled,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      enabled: !disabled,
      label: label,
      child: SpringPressable(
        key: buttonKey,
        onTap: disabled ? null : onTap,
        borderRadius: 999,
        feedbackStyle: hasBorder
            ? SpringFeedbackStyle.subtle
            : SpringFeedbackStyle.ritual,
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: backgroundColor.withValues(alpha: disabled ? 0.55 : 1.0),
            borderRadius: BorderRadius.circular(999),
            border: hasBorder
                ? Border.all(color: activeTheme.cardBorderColor, width: 0.6)
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 16, color: foregroundColor),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: foregroundColor,
                    fontSize: 13.4,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 远端火漆时间胶囊投递状态卡。
class RemoteTimeCapsuleDeliveryCard extends StatefulWidget {
  const RemoteTimeCapsuleDeliveryCard({
    super.key,
    required this.store,
    required this.theme,
    required this.capsule,
    this.nowMsProvider,
    this.onOpened,
    this.onTapRead,
    this.sealStyle,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final RemoteTimeCapsuleNotice capsule;
  final int Function()? nowMsProvider;
  final VoidCallback? onOpened;
  final VoidCallback? onTapRead;
  final WaxSealStyle? sealStyle;

  @override
  State<RemoteTimeCapsuleDeliveryCard> createState() =>
      _RemoteTimeCapsuleDeliveryCardState();
}

class _RemoteTimeCapsuleDeliveryCardState
    extends State<RemoteTimeCapsuleDeliveryCard> {
  static const String _sealedCapsuleV2Prefix = 'v2_enc:';

  bool _opening = false;
  WaxSealStyle? _resolvedSealStyle;
  String? _resolvedStyleCipherKey;

  @override
  void initState() {
    super.initState();
    _resolveRealSealStyleIfNeeded();
  }

  @override
  void didUpdateWidget(covariant RemoteTimeCapsuleDeliveryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.capsule.capsuleId != widget.capsule.capsuleId ||
        oldWidget.capsule.sealedCiphertextB64 !=
            widget.capsule.sealedCiphertextB64 ||
        oldWidget.sealStyle != widget.sealStyle) {
      _resolveRealSealStyleIfNeeded();
    }
  }

  void _resolveRealSealStyleIfNeeded() {
    if (widget.sealStyle != null) {
      _resolvedSealStyle = widget.sealStyle;
      return;
    }
    final raw = widget.capsule.sealedCiphertextB64.trim();
    if (raw.isEmpty) return;
    final key = '${widget.capsule.capsuleId}:$raw';
    if (_resolvedStyleCipherKey == key) return;
    _resolvedStyleCipherKey = key;
    unawaited(_decodeSealStyleAsync(widget.capsule.capsuleId, raw, key));
  }

  Future<void> _decodeSealStyleAsync(
    String capsuleId,
    String raw,
    String expectedKey,
  ) async {
    try {
      Map<Object?, Object?>? parsed;
      if (raw.startsWith(_sealedCapsuleV2Prefix)) {
        final b64 = raw.substring(_sealedCapsuleV2Prefix.length);
        final encrypted = Uint8List.fromList(
          base64Url.decode(base64Url.normalize(b64)),
        );
        final plain = await widget.store.decryptMediaBlob(
          blobHash: 'capsule:$capsuleId',
          encryptedBytes: encrypted,
        );
        if (plain != null && plain.isNotEmpty) {
          final obj = jsonDecode(utf8.decode(plain));
          if (obj is Map) parsed = obj;
        }
      } else {
        final obj = jsonDecode(
          utf8.decode(base64Url.decode(base64Url.normalize(raw))),
        );
        if (obj is Map) parsed = obj;
      }
      final rawStyle = parsed?['sealStyle']?.toString().trim() ?? '';
      if (rawStyle.isEmpty || !mounted || _resolvedStyleCipherKey != expectedKey) {
        return;
      }
      final nextStyle = WaxSealStyle.fromStorage(rawStyle);
      if (nextStyle != _resolvedSealStyle) {
        setState(() => _resolvedSealStyle = nextStyle);
      }
    } catch (_) {}
  }

  static String _formatPreciseCountdown(int unlockAtMs, int nowMs) {
    final diffMs = unlockAtMs - nowMs;
    if (diffMs <= 0) return '已到启封日，随时破蜡开启';
    final totalSecs = (diffMs / 1000).ceil();
    if (totalSecs < 60) {
      return totalSecs <= 10 ? '距火漆解锁不到 1 分钟' : '距火漆解锁还有 $totalSecs 秒';
    }
    final totalMins = (totalSecs / 60).ceil();
    if (totalMins < 60) {
      return '距火漆解锁还有 $totalMins 分钟';
    }
    final totalHours = totalMins ~/ 60;
    final remMins = totalMins % 60;
    if (totalHours < 24) {
      return remMins == 0
          ? '距火漆解锁还有 $totalHours 小时'
          : '距火漆解锁还有 $totalHours 小时 $remMins 分钟';
    }
    final days = totalHours ~/ 24;
    final remHours = totalHours % 24;
    return remHours == 0
        ? '距火漆解锁还有 $days 天'
        : '距火漆解锁还有 $days 天 $remHours 小时';
  }

  Future<void> _handleOpenCapsule() async {
    if (_opening) return;
    // 当存在 onOpened 宿主接管时（如时光胶囊馆完整破蜡仪式），绝不抢先调用 openRemoteTimeCapsule
    // 或抢弹「已启封」Toast，统一由破蜡完成回调单次落盘并同步回执，彻底杜绝双写入队与吞仪式。
    if (widget.onOpened != null) {
      unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
      widget.onOpened!.call();
      return;
    }

    setState(() => _opening = true);
    unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
    try {
      await widget.store.openRemoteTimeCapsule(widget.capsule.capsuleId);
      if (!mounted) return;
      GlassToast.show(
        context,
        '火漆时间胶囊已启封',
        theme: widget.theme,
        icon: Icons.mark_email_read_outlined,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '胶囊安全校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '胶囊启封暂未成功，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final nowMs =
        widget.nowMsProvider?.call() ?? DateTime.now().millisecondsSinceEpoch;
    final capsule = widget.capsule;
    final canOpen = !capsule.isOpened && capsule.canOpenAt(nowMs);
    final isFromMe = capsule.senderMemberId == widget.store.myMemberId;
    final senderLabel = isFromMe
        ? '我远程投递给 Ta'
        : '${widget.store.space.partner?.displayName ?? "Ta"} 寄来的未拆封火漆胶囊';
    final effectiveSealStyle =
        _resolvedSealStyle ??
        widget.sealStyle ??
        (capsule.isOpened ? WaxSealStyle.pineStar : WaxSealStyle.crimsonSea);

    return OpticalSurfaceCard(
      key: Key('remote_capsule_card_${capsule.capsuleId}'),
      theme: widget.theme,
      padding: const EdgeInsets.all(15),
      child: Row(
        children: <Widget>[
          WaxSealMedallionWidget(
            style: effectiveSealStyle,
            size: 52,
            brokenRemnant: capsule.isOpened,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  capsule.title.isNotEmpty ? '《${capsule.title}》' : '未拆封火漆时间胶囊',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  senderLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.8,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  capsule.isOpened
                      ? '已于启封日拆阅'
                      : _formatPreciseCountdown(capsule.unlockAtMs, nowMs),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: capsule.isOpened
                        ? widget.theme.successColor
                        : (canOpen
                              ? widget.theme.warmGoldInk
                              : widget.theme.textSecondary),
                    fontSize: 11.2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (canOpen)
            Semantics(
              button: true,
              enabled: !_opening,
              label: '启封时间胶囊',
              child: SpringPressable(
                key: Key('remote_capsule_open_btn_${capsule.capsuleId}'),
                onTap: _opening ? null : _handleOpenCapsule,
                borderRadius: 999,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.controlActiveBg.withValues(
                      alpha: _opening ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _opening ? '启封中…' : '启封',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.controlActiveFg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            )
          else if (capsule.isOpened && widget.onTapRead != null)
            Semantics(
              button: true,
              label: '重读时间胶囊信笺',
              child: SpringPressable(
                key: Key('remote_capsule_read_btn_${capsule.capsuleId}'),
                onTap: widget.onTapRead,
                borderRadius: 999,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.accentSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '重读信笺',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.accent,
                      fontSize: 11.6,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: widget.theme.surfaceSecondary,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                capsule.isOpened ? '已启封' : '火漆封存',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11.2,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 双视角 100 事感言并排卡（双方感言独立并集存储，永不互相覆盖）。
class BucketDualPerspectiveCard extends StatefulWidget {
  const BucketDualPerspectiveCard({
    super.key,
    required this.store,
    required this.theme,
    required this.bucketItemId,
    required this.itemNumber,
    required this.title,
    this.onPerspectiveSaved,
    this.themeListenable,
    this.themeResolver,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String bucketItemId;
  final int itemNumber;
  final String title;
  final Future<void> Function(String note)? onPerspectiveSaved;
  final Listenable? themeListenable;
  final AdaptivePhotoTheme Function()? themeResolver;

  @override
  State<BucketDualPerspectiveCard> createState() =>
      _BucketDualPerspectiveCardState();
}

class _BucketDualPerspectiveCardState extends State<BucketDualPerspectiveCard> {
  bool _editorOpen = false;

  Future<void> _openEditMyPerspective(String initialNote) async {
    if (_editorOpen) return;
    _editorOpen = true;
    try {
      await showGalleryModalSheet<void>(
        context: context,
        theme: widget.theme,
        themeListenable: widget.themeListenable,
        themeResolver: widget.themeResolver,
        title: '写下我的视角感言',
        subtitle:
            'NO.${widget.itemNumber.toString().padLeft(2, '0')} · ${widget.title}（与 Ta 的感言并排珍藏，绝不覆盖）',
        sheetKey: const Key('bucket_perspective_editor_sheet'),
        builder: (sheetCtx) => _BucketPerspectiveEditorSheetBody(
          store: widget.store,
          theme: GalleryModalSheetScope.themeOf(sheetCtx) ?? widget.theme,
          bucketItemId: widget.bucketItemId,
          initialNote: initialNote,
          hostContext: context,
          onPerspectiveSaved: widget.onPerspectiveSaved,
        ),
      );
    } finally {
      _editorOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final record = widget.store.mergeEngine.bucketRecords[widget.bucketItemId];
        final myNote = record?.notesByMember[widget.store.myMemberId];
        final partnerId = widget.store.space.partner?.memberId;
        BucketMemberNote? partnerNote;
        if (record != null) {
          if (partnerId != null && record.notesByMember.containsKey(partnerId)) {
            partnerNote = record.notesByMember[partnerId];
          } else {
            for (final e in record.notesByMember.entries) {
              if (e.key != widget.store.myMemberId) {
                partnerNote = e.value;
                break;
              }
            }
          }
        }

        final myName = widget.store.space.me?.displayName ?? '我';
        final partnerName = widget.store.space.partner?.displayName ?? 'Ta';

        return OpticalSurfaceCard(
          key: Key('bucket_dual_card_${widget.bucketItemId}'),
          theme: widget.theme,
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    'NO.${widget.itemNumber.toString().padLeft(2, '0')}',
                    style: ThemeTypography.monoMetaStyle(
                      color: widget.theme.warmGoldInk,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 15.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Semantics(
                    button: true,
                    label: myNote == null ? '写我的视角感言' : '编辑我的视角感言',
                    child: SpringPressable(
                      key: Key('bucket_edit_my_note_${widget.bucketItemId}'),
                      onTap: () => _openEditMyPerspective(myNote?.note ?? ''),
                      borderRadius: 999,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 7,
                            ),
                            decoration: BoxDecoration(
                              color: widget.theme.surfaceSecondary,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              myNote == null ? '写我的感言' : '编辑感言',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.textPrimary,
                                fontSize: 11.4,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LayoutBuilder(
                builder: (context, constraints) {
                  final Widget myCol = _PerspectiveColumn(
                    theme: widget.theme,
                    roleTitle: '$myName的视角',
                    accent: widget.theme.roseInk,
                    noteText: myNote?.note,
                    moodTag: myNote?.moodTag ?? '',
                    emptyHint: '等你补上这一刻的感受',
                  );
                  final Widget partnerCol = _PerspectiveColumn(
                    theme: widget.theme,
                    roleTitle: '$partnerName的视角',
                    accent: widget.theme.accent,
                    noteText: partnerNote?.note,
                    moodTag: partnerNote?.moodTag ?? '',
                    emptyHint: '静候 $partnerName 写下视角',
                  );
                  final double textScale = MediaQuery.textScalerOf(
                    context,
                  ).scale(1.0);
                  final bool stackVertically =
                      constraints.maxWidth < 290 ||
                      (constraints.maxWidth < 340 && textScale >= 1.35);
                  if (stackVertically) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        myCol,
                        const SizedBox(height: 10),
                        partnerCol,
                      ],
                    );
                  }
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(child: myCol),
                      const SizedBox(width: 10),
                      Expanded(child: partnerCol),
                    ],
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }
}

class _PerspectiveColumn extends StatelessWidget {
  const _PerspectiveColumn({
    required this.theme,
    required this.roleTitle,
    required this.accent,
    required this.noteText,
    required this.moodTag,
    required this.emptyHint,
  });

  final AdaptivePhotoTheme theme;
  final String roleTitle;
  final Color accent;
  final String? noteText;
  final String moodTag;
  final String emptyHint;

  @override
  Widget build(BuildContext context) {
    final hasText = noteText != null && noteText!.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: hasText
              ? accent.withValues(alpha: 0.35)
              : theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  roleTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.textSecondary,
                    fontSize: 11.4,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (moodTag.trim().isNotEmpty) ...<Widget>[
                const SizedBox(width: 4),
                Flexible(
                  flex: 0,
                  child: Text(
                    moodTag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: accent,
                      fontSize: 10.6,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          Text(
            hasText ? noteText! : emptyHint,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.bodyStyle(
              color: hasText ? theme.textPrimary : theme.textSecondary,
              fontSize: 12.8,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }
}

class _BucketPerspectiveEditorSheetBody extends StatefulWidget {
  const _BucketPerspectiveEditorSheetBody({
    required this.store,
    required this.theme,
    required this.bucketItemId,
    required this.initialNote,
    required this.hostContext,
    this.onPerspectiveSaved,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String bucketItemId;
  final String initialNote;
  final BuildContext hostContext;
  final Future<void> Function(String note)? onPerspectiveSaved;

  @override
  State<_BucketPerspectiveEditorSheetBody> createState() =>
      _BucketPerspectiveEditorSheetBodyState();
}

class _BucketPerspectiveEditorSheetBodyState
    extends State<_BucketPerspectiveEditorSheetBody> {
  static const int _maxPerspectiveLength = 400;

  late final TextEditingController _ctrl;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialNote);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _submit(AdaptivePhotoTheme activeTheme) async {
    if (_submitting) return;
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      GlassToast.show(
        context,
        '请先写下你的视角感言再保存',
        theme: activeTheme,
        icon: Icons.edit_outlined,
      );
      return;
    }
    setState(() => _submitting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      await widget.store.upsertBucketPerspective(
        bucketItemId: widget.bucketItemId,
        note: text,
        completed: true,
      );
      if (widget.onPerspectiveSaved != null) {
        await widget.onPerspectiveSaved!(text);
      }
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          '已保存你的视角感言',
          theme: activeTheme,
          icon: Icons.auto_stories_outlined,
        );
      }
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '感言内容包含受限字符，请修改后重试',
        theme: activeTheme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '保存视角感言失败，请稍后重试',
        theme: activeTheme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeTheme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    return SingleChildScrollView(
      child: KeyboardAwareSheetWrapper(
        theme: activeTheme,
        maxLength: _maxPerspectiveLength,
        currentLength: _ctrl.text.runes.length,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              key: const Key('bucket_my_note_field'),
              controller: _ctrl,
              maxLines: 3,
              maxLength: _maxPerspectiveLength,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => _submit(activeTheme),
              style: ThemeTypography.bodyStyle(color: activeTheme.textPrimary),
              decoration: InputDecoration(
                counterText: '',
                hintText: '写下那一刻你眼里的光影与心情…',
                filled: true,
                fillColor: activeTheme.surfaceSecondary.withValues(alpha: 0.45),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.accent,
                    width: 1.0,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Semantics(
              button: true,
              enabled: !_submitting,
              label: '保存并点亮这件小事',
              child: SpringPressable(
                key: const Key('bucket_save_note_btn'),
                onTap: _submitting ? null : () => _submit(activeTheme),
                borderRadius: 14,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 46),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: activeTheme.controlActiveBg.withValues(
                      alpha: _submitting ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    _submitting ? '正在保存…' : '保存并点亮这件小事',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: activeTheme.controlActiveFg,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
