import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/text_highlight_span.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'morandi_highlight_text.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';
import 'wax_envelope_reveal_dialog.dart';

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
  final Future<void> Function(ExchangeDiaryEntry entry)? onPlayVoiceEntry;
  final VoidCallback? onStopVoice;
  final Future<void> Function()? onRecordVoice;
  final List<WhisperNote> legacyWhispers;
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
        !widget.store.isPaired) {
      _highlightScope.clearFocus();
    }
  }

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
      await widget.store.appendExchangeDiary(
        photoId: widget.photoId,
        albumId: widget.albumId,
        text: text,
      );
      if (!mounted) return;
      _diaryCtrl.clear();
      GlassToast.show(
        context,
        '交换日记已落纸同步',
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
      await widget.store.appendExchangeDiary(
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
      GlassToast.show(
        context,
        '语音留声已贴上明信片背面',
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
      _rollbackDiaryHighlightUi(entryId, notice: '当前处于未配对只读态，无法修改双人高亮');
      return;
    }
    final String capturedPhotoId = widget.photoId;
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
            albumId: widget.albumId,
          );
          if (!mounted || widget.photoId != capturedPhotoId) break;
          if (op == null && !_pendingHighlightsByEntry.containsKey(entryId)) {
            final latest = widget.store.mergeEngine.diaryEntryById(entryId);
            final latestSpans = latest?.highlights ?? const <TextHighlightSpan>[];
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

    // 仅对伴侣发出的、且我尚未听过的语音留声补发已听邮戳回执
    final bool shouldAckListened =
        entry.authorMemberId != widget.store.myMemberId &&
        !entry.isListenedBy(widget.store.myMemberId);
    if (shouldAckListened) {
      try {
        await widget.store.acknowledgeDiaryReceipt(
          entryId: entry.entryId,
          isListened: true,
        );
      } catch (_) {
        // 回执异常不阻断本地音频播放，也不卡死高亮态
      }
    }
    if (!mounted || token != _playbackSessionToken) return;

    if (widget.onPlayVoiceEntry != null) {
      try {
        await widget.onPlayVoiceEntry!(entry);
      } catch (_) {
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
          if (playlist != null && _continuousPlaying) {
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
      if (playlist != null) {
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
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final entries = widget.store.mergeEngine.diaryEntriesForPhoto(
          widget.photoId,
        );
        final voiceEntries = entries
            .where((e) => e.hasVoiceNote)
            .toList(growable: false);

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
                          '明信片背面 · 双人交换日记',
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
              if (widget.legacyWhispers.isNotEmpty ||
                  widget.legacyVoiceNote != null) ...<Widget>[
                _buildLegacySoloMemorySection(),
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
              Row(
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

  Widget _buildLegacySoloMemorySection() {
    final legacyVoice = widget.legacyVoiceNote;
    final int totalWhispers = widget.legacyWhispers.length;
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
          if (widget.legacyWhispers.isNotEmpty) ...<Widget>[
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
                            widget.legacyWhispers[i].author,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (widget.legacyWhispers[i].timeLabel.isNotEmpty) ...<
                          Widget
                        >[
                          const SizedBox(width: 8),
                          Flexible(
                            flex: 0,
                            child: Text(
                              widget.legacyWhispers[i].timeLabel,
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
                      text: widget.legacyWhispers[i].text,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13,
                        height: 1.4,
                      ),
                      theme: widget.theme,
                      highlights: widget.legacyWhispers[i].highlights,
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
              if (postmarkLabel != null)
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
                final bool canEditHighlight = widget.store.isPaired;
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

  Widget _buildButton(BuildContext context, DualHeartState state) {
    final bool isMutual = state == DualHeartState.mutual;
    final bool isPartnerOnly = state == DualHeartState.partnerOnly;
    final bool isMineOnly = state == DualHeartState.mineOnly;

    final Color goldInk = widget.theme.warmGoldInk;
    final Color roseInk = widget.theme.roseInk;

    final Color bgColor = switch (state) {
      DualHeartState.mutual => goldInk.withValues(alpha: 0.16),
      DualHeartState.partnerOnly => roseInk.withValues(alpha: 0.14),
      DualHeartState.mineOnly => widget.theme.accentSoft,
      DualHeartState.none => widget.theme.cardSurfaceBg,
    };
    final Color borderColor = switch (state) {
      DualHeartState.mutual => goldInk.withValues(alpha: 0.65),
      DualHeartState.partnerOnly => roseInk.withValues(alpha: 0.50),
      DualHeartState.mineOnly => widget.theme.accent.withValues(alpha: 0.45),
      DualHeartState.none => widget.theme.cardBorderColor,
    };
    final Color labelColor = switch (state) {
      DualHeartState.mutual => goldInk,
      DualHeartState.partnerOnly => roseInk,
      DualHeartState.mineOnly => widget.theme.accent,
      DualHeartState.none => widget.theme.textSecondary,
    };

    final bool interactive = _canInteract && !_toggling;

    return Semantics(
      button: _canInteract,
      enabled: interactive,
      toggled: state.includesMine,
      label: state.label,
      child: SpringPressable(
        key: const Key('dual_favorite_heart_btn'),
        onTap: interactive ? () => _handleTap(state) : null,
        borderRadius: 999,
        feedbackStyle: isMutual || isPartnerOnly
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
              SizedBox(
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
                        color: isPartnerOnly
                            ? roseInk
                            : (isMineOnly
                                  ? widget.theme.accent
                                  : widget.theme.textSecondary),
                      ),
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
                      fontWeight: isMutual || isPartnerOnly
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

/// 呼出相册共管协作模式配置弹层（平等共管 / 策展人守护 / 惊喜盲盒筹备与一键火漆揭晓）。
Future<void> showAlbumCollabModeSheet(
  BuildContext context, {
  required CoupleSpaceStore store,
  required AdaptivePhotoTheme theme,
  required String albumId,
  required String albumTitle,
  Listenable? themeListenable,
  AdaptivePhotoTheme Function()? themeResolver,
}) {
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    themeListenable: themeListenable,
    themeResolver: themeResolver,
    title: '相册协作与空间隔离',
    subtitle: '为《$albumTitle》设定双方协作边界与惊喜揭晓仪式',
    sheetKey: const Key('album_collab_mode_sheet'),
    builder: (sheetCtx) => AlbumCollabModeSheetContent(
      store: store,
      theme: GalleryModalSheetScope.themeOf(sheetCtx) ?? theme,
      albumId: albumId,
      albumTitle: albumTitle,
    ),
  );
}

class AlbumCollabModeSheetContent extends StatefulWidget {
  const AlbumCollabModeSheetContent({
    super.key,
    required this.store,
    required this.theme,
    required this.albumId,
    required this.albumTitle,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String albumId;
  final String albumTitle;

  @override
  State<AlbumCollabModeSheetContent> createState() =>
      _AlbumCollabModeSheetContentState();
}

class _AlbumCollabModeSheetContentState
    extends State<AlbumCollabModeSheetContent> {
  late AlbumCollabMode _selectedMode;
  late final TextEditingController _teaserCtrl;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.store.mergeEngine.albums[widget.albumId];
    _selectedMode = existing?.collabMode ?? AlbumCollabMode.equal;
    _teaserCtrl = TextEditingController(
      text: existing?.surpriseTeaserTitle ?? '一份偷偷准备好的惊喜相册',
    );
  }

  @override
  void dispose() {
    _teaserCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveMode(AdaptivePhotoTheme activeTheme) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      final existing = widget.store.mergeEngine.albums[widget.albumId];
      final String trimmedTeaser =
          _selectedMode == AlbumCollabMode.surpriseBox
          ? _teaserCtrl.text.trim()
          : '';
      final bool unchanged =
          existing != null &&
          existing.collabMode == _selectedMode &&
          (existing.surpriseTeaserTitle == trimmedTeaser ||
              _selectedMode != AlbumCollabMode.surpriseBox);
      final MergeApplyResult res = await widget.store.configureAlbumCollab(
        albumId: widget.albumId,
        title: widget.albumTitle,
        mode: _selectedMode,
        surpriseTeaserTitle: trimmedTeaser,
      );
      if (!mounted) return;
      if (!res.didMutateState && !unchanged) {
        final String reason =
            res.outcome == MergeApplyOutcome.blockedByCuratorGuard
            ? '当前相册受策展人守护，仅策展人本人可修改协作模式'
            : (res.message.isNotEmpty ? res.message : '协作模式未能变更，请检查权限后重试');
        GlassToast.show(
          context,
          reason,
          theme: activeTheme,
          icon: Icons.shield_outlined,
        );
        return;
      }
      GlassToast.show(
        context,
        '已切换为「${_selectedMode.label}」',
        theme: activeTheme,
        icon: Icons.verified_outlined,
      );
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '标题或副标题包含受限字符，请修改后重试',
        theme: activeTheme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '保存协作模式失败，请稍后重试',
        theme: activeTheme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _revealSurprise(AdaptivePhotoTheme activeTheme) async {
    if (_submitting) return;
    setState(() => _submitting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
    try {
      final MergeApplyResult res = await widget.store.revealSurpriseAlbum(
        widget.albumId,
      );
      if (!mounted) return;
      if (!res.didMutateState) {
        GlassToast.show(
          context,
          res.message.isNotEmpty ? res.message : '该惊喜盲盒已揭晓或暂不可操作',
          theme: activeTheme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      GlassToast.show(
        context,
        '火漆已启封！惊喜盲盒相册已向 Ta 揭晓',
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
        '启封校验未通过，请稍后重试',
        theme: activeTheme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '惊喜盲盒揭晓失败，请稍后重试',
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
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final existing = widget.store.mergeEngine.albums[widget.albumId];
        final isSealedSurprise = existing?.isSealedSurprise == true;

        final modes = <({AlbumCollabMode mode, String desc, IconData icon})>[
          (
            mode: AlbumCollabMode.equal,
            desc: '双方平等添图、排序、点亮双心与续写明信片交换日记',
            icon: Icons.people_outline_rounded,
          ),
          (
            mode: AlbumCollabMode.curatorGuarded,
            desc: '伴侣可自由添图、双心与留声，删除或改排受策展人保护',
            icon: Icons.shield_outlined,
          ),
          (
            mode: AlbumCollabMode.surpriseBox,
            desc: '筹备期仅自己可见，绝不提前下发伴侣；就绪后一键火漆揭晓',
            icon: Icons.card_giftcard_outlined,
          ),
        ];

        return SingleChildScrollView(
          child: KeyboardAwareSheetWrapper(
            theme: activeTheme,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (isSealedSurprise) ...<Widget>[
                  OpticalSurfaceCard(
                    key: const Key('surprise_box_reveal_card'),
                    theme: activeTheme,
                    color: activeTheme.warmGoldInk.withValues(alpha: 0.12),
                    borderColor: activeTheme.warmGoldInk.withValues(
                      alpha: 0.45,
                    ),
                    showRim: false,
                    suppressShadow: true,
                    padding: const EdgeInsets.all(14),
                    child: Row(
                      children: <Widget>[
                        const WaxSealMedallionWidget(
                          style: WaxSealStyle.amberHearts,
                          size: 46,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '惊喜盲盒筹备中（伴侣不可见）',
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: activeTheme.textPrimary,
                                  fontSize: 14,
                                ),
                              ),
                              Text(
                                '准备好了吗？点击立刻破蜡揭晓并推送给 Ta',
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: activeTheme.textSecondary,
                                  fontSize: 11.6,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Semantics(
                          button: true,
                          enabled: !_submitting,
                          label: '火漆揭晓惊喜盲盒相册',
                          child: SpringPressable(
                            key: const Key('reveal_surprise_wax_btn'),
                            onTap: _submitting
                                ? null
                                : () => _revealSurprise(activeTheme),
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
                                color: activeTheme.warmGoldInk.withValues(
                                  alpha: _submitting ? 0.55 : 1.0,
                                ),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _submitting ? '启封中…' : '火漆揭晓',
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
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                for (final item in modes) ...<Widget>[
                  Semantics(
                    button: true,
                    selected: _selectedMode == item.mode,
                    label: '${item.mode.label}：${item.desc}',
                    child: SpringPressable(
                      key: Key('collab_mode_option_${item.mode.storageValue}'),
                      onTap: _submitting
                          ? null
                          : () {
                              unawaited(
                                HapticsService.instance.trigger(
                                  HapticCue.glassSwitch,
                                ),
                              );
                              setState(() => _selectedMode = item.mode);
                            },
                      borderRadius: 14,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: _selectedMode == item.mode
                              ? activeTheme.accentSoft
                              : activeTheme.surfaceSecondary.withValues(
                                  alpha: 0.45,
                                ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: _selectedMode == item.mode
                                ? activeTheme.accent
                                : activeTheme.cardBorderColor,
                            width: _selectedMode == item.mode ? 1.0 : 0.6,
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              item.icon,
                              size: 19,
                              color: _selectedMode == item.mode
                                  ? activeTheme.accent
                                  : activeTheme.textSecondary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    item.mode.label,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: activeTheme.textPrimary,
                                      fontSize: 14.2,
                                    ),
                                  ),
                                  Text(
                                    item.desc,
                                    style:
                                        ThemeTypography.editorialCaptionStyle(
                                          color: activeTheme.textSecondary,
                                          fontSize: 11.8,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (_selectedMode == AlbumCollabMode.surpriseBox) ...<Widget>[
                  const SizedBox(height: 4),
                  TextField(
                    key: const Key('surprise_teaser_field'),
                    controller: _teaserCtrl,
                    maxLength: 60,
                    style: ThemeTypography.bodyStyle(
                      color: activeTheme.textPrimary,
                      fontSize: 13.5,
                    ),
                    decoration: InputDecoration(
                      counterText: '',
                      labelText: '惊喜揭晓悬念副标题',
                      filled: true,
                      fillColor: activeTheme.surfaceSecondary.withValues(
                        alpha: 0.45,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(14),
                        borderSide: BorderSide(
                          color: activeTheme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Semantics(
                  button: true,
                  enabled: !_submitting,
                  label: '保存协作模式',
                  child: SpringPressable(
                    key: const Key('save_collab_mode_btn'),
                    onTap: _submitting ? null : () => _saveMode(activeTheme),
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
                        _submitting ? '正在保存…' : '保存协作模式',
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
      },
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
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final RemoteTimeCapsuleNotice capsule;
  final int Function()? nowMsProvider;
  final VoidCallback? onOpened;
  final VoidCallback? onTapRead;

  @override
  State<RemoteTimeCapsuleDeliveryCard> createState() =>
      _RemoteTimeCapsuleDeliveryCardState();
}

class _RemoteTimeCapsuleDeliveryCardState
    extends State<RemoteTimeCapsuleDeliveryCard> {
  bool _opening = false;

  Future<void> _handleOpenCapsule() async {
    if (_opening) return;
    setState(() => _opening = true);
    unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
    try {
      await widget.store.openRemoteTimeCapsule(widget.capsule.capsuleId);
      if (!mounted) return;
      widget.onOpened?.call();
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
    final remainDays = capsule.unlockAtMs <= nowMs
        ? 0
        : ((capsule.unlockAtMs - nowMs) / (24 * 60 * 60 * 1000)).ceil();

    return OpticalSurfaceCard(
      key: Key('remote_capsule_card_${capsule.capsuleId}'),
      theme: widget.theme,
      padding: const EdgeInsets.all(15),
      child: Row(
        children: <Widget>[
          WaxSealMedallionWidget(
            style: capsule.isOpened
                ? WaxSealStyle.pineStar
                : WaxSealStyle.crimsonSea,
            size: 52,
            brokenRemnant: capsule.isOpened,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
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
                      : (canOpen ? '已到启封日，随时破蜡开启' : '距火漆解锁还有 $remainDays 天'),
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
