import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/postcard_batch_print_renderer.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import 'app_responsive_stage.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'postcard_voice_waveform_stamp.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';

/// 弹出 V12.1 C-08「批量导出 4×6 实体冲印卡」面板（支持经典拍立得留白版 / 4×6 标准相纸版、声纹印章与串行可取消进度）。
Future<BatchPrintSummary?> showPostcardBatchPrintSheet(
  BuildContext context, {
  required List<LibraryPhotoEntry> entries,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required AdaptivePhotoTheme theme,
  CoupleSpaceStore? coupleSpaceStore,
  BatchPrintSaveCardDelegate? saveDelegateForTest,
}) {
  if (entries.isEmpty) return Future<BatchPrintSummary?>.value(null);
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<BatchPrintSummary>(
    context: context,
    theme: theme,
    sheetKey: const Key('postcard_batch_print_sheet'),
    maxHeightFactor: 0.92,
    contentPadding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) {
      return _PostcardBatchPrintSheetBody(
        entries: entries,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        coupleSpaceStore: coupleSpaceStore,
        theme: theme,
        saveDelegateForTest: saveDelegateForTest,
      );
    },
  );
}

class _PostcardBatchPrintSheetBody extends StatefulWidget {
  const _PostcardBatchPrintSheetBody({
    required this.entries,
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    this.coupleSpaceStore,
    this.saveDelegateForTest,
  });

  final List<LibraryPhotoEntry> entries;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final AdaptivePhotoTheme theme;
  final BatchPrintSaveCardDelegate? saveDelegateForTest;

  @override
  State<_PostcardBatchPrintSheetBody> createState() =>
      _PostcardBatchPrintSheetBodyState();
}

class _PostcardBatchPrintSheetBodyState
    extends State<_PostcardBatchPrintSheetBody> {
  PostcardBatchPrintLayout _layout = PostcardBatchPrintLayout.standard4x6;
  bool _includeVoiceStamp = true;
  bool _running = false;
  BatchPrintCancelToken? _cancelToken;
  BatchPrintProgress? _progress;
  BatchPrintSummary? _lastSummary;

  late final List<LibraryPhotoEntry> _effectiveEntries;
  late final bool _wasTrimmedToCap;
  int _voiceCapableCount = 0;
  PostcardVoiceStampData? _previewVoiceStamp;
  int _previewVoiceGeneration = 0;

  @override
  void initState() {
    super.initState();
    if (widget.entries.length > PostcardBatchPrintRenderer.maxBatchCount) {
      _effectiveEntries = widget.entries.sublist(
        0,
        PostcardBatchPrintRenderer.maxBatchCount,
      );
      _wasTrimmedToCap = true;
    } else {
      _effectiveEntries = List<LibraryPhotoEntry>.of(
        widget.entries,
        growable: false,
      );
      _wasTrimmedToCap = false;
    }

    widget.interactionStore.addListener(_handleVoiceSourceChanged);
    widget.coupleSpaceStore?.addListener(_handleVoiceSourceChanged);
    _syncVoicePreviewState(notifyUi: false);
  }

  @override
  void didUpdateWidget(covariant _PostcardBatchPrintSheetBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.interactionStore != widget.interactionStore) {
      oldWidget.interactionStore.removeListener(_handleVoiceSourceChanged);
      widget.interactionStore.addListener(_handleVoiceSourceChanged);
    }
    if (oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      oldWidget.coupleSpaceStore?.removeListener(_handleVoiceSourceChanged);
      widget.coupleSpaceStore?.addListener(_handleVoiceSourceChanged);
    }
    if (oldWidget.interactionStore != widget.interactionStore ||
        oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      _syncVoicePreviewState(notifyUi: true);
    }
  }

  void _handleVoiceSourceChanged() {
    if (!mounted || _running) return;
    _syncVoicePreviewState(notifyUi: true);
  }

  void _syncVoicePreviewState({required bool notifyUi}) {
    var voiceCount = 0;
    PostcardVoiceStampData? firstStamp;
    for (final entry in _effectiveEntries) {
      final resolved = PostcardVoiceStampResolver.resolveForEntry(
        entry: entry,
        interactionStore: widget.interactionStore,
        coupleSpaceStore: widget.coupleSpaceStore,
      );
      if (resolved != null) {
        voiceCount += 1;
        firstStamp ??= resolved;
      }
    }
    final gen = ++_previewVoiceGeneration;
    if (notifyUi && mounted) {
      setState(() {
        _voiceCapableCount = voiceCount;
        _previewVoiceStamp = firstStamp;
        if (voiceCount == 0) {
          _includeVoiceStamp = false;
        }
      });
    } else {
      _voiceCapableCount = voiceCount;
      _previewVoiceStamp = firstStamp;
    }
    if (firstStamp != null && !firstStamp.isFromNativeSample) {
      unawaited(_refinePreviewVoice(firstStamp, gen));
    }
  }

  Future<void> _refinePreviewVoice(
    PostcardVoiceStampData initial,
    int generation,
  ) async {
    final refined = await PostcardVoiceStampResolver.refineWithNativeExtractor(
      initial,
      coupleSpaceStore: widget.coupleSpaceStore,
    );
    if (!mounted || generation != _previewVoiceGeneration) return;
    if (_previewVoiceStamp?.voiceFileName == refined.voiceFileName) {
      setState(() => _previewVoiceStamp = refined);
    }
  }

  @override
  void dispose() {
    widget.interactionStore.removeListener(_handleVoiceSourceChanged);
    widget.coupleSpaceStore?.removeListener(_handleVoiceSourceChanged);
    _previewVoiceGeneration += 1;
    _cancelToken?.cancel();
    super.dispose();
  }

  bool get _isPaired => widget.coupleSpaceStore?.isPaired == true;

  String get _effectiveCoupleLabel => CoupleLabelParser.displayLabelForMode(
    widget.libraryStore.coupleLabel,
    isPaired: _isPaired,
    selfNameOverride: widget.coupleSpaceStore?.space.me?.displayName,
    partnerNameOverride: widget.coupleSpaceStore?.space.partner?.displayName,
    soloFallback: '我的回忆',
  );

  void _closeSheet() {
    if (_running || !mounted) return;
    Navigator.of(context).pop(_lastSummary);
  }

  void _handleStopRunning() {
    if (!_running) return;
    V3HapticsBridge.trigger('light_tap');
    _cancelToken?.cancel();
    setState(() {});
  }

  String _describePrintError(String? code) {
    switch (code) {
      case 'permission_denied':
      case 'permission_unavailable':
        return '请先授予系统相册保存权限后再试';
      case 'disk_full':
      case 'insufficient_space':
        return '手机剩余存储空间不足，已停止后续冲印';
      default:
        return '部分照片未能读取原图，已自动跳过';
    }
  }

  Future<void> _startBatchExport() async {
    if (_running || _effectiveEntries.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    final token = BatchPrintCancelToken();
    setState(() {
      _running = true;
      _cancelToken = token;
      _lastSummary = null;
      _progress = BatchPrintProgress(
        currentIndex: 0,
        totalCount: _effectiveEntries.length,
        succeededCount: 0,
        failedCount: 0,
        isCancelled: false,
        isCompleted: false,
      );
    });

    final summary = await PostcardBatchPrintRenderer.exportBatchSerial(
      entries: _effectiveEntries,
      layout: _layout,
      includeVoiceStamp: _includeVoiceStamp && _voiceCapableCount > 0,
      coupleLabel: _effectiveCoupleLabel,
      togetherDays: _isPaired ? widget.libraryStore.togetherDays : null,
      theme: widget.theme,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: widget.coupleSpaceStore,
      cancelToken: token,
      saveDelegate: widget.saveDelegateForTest,
      onProgress: (p) {
        if (!mounted) return;
        setState(() => _progress = p);
      },
    );

    if (!mounted) return;
    setState(() {
      _running = false;
      _cancelToken = null;
      _lastSummary = summary;
    });

    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    if (summary.cancelled) {
      GlassToast.show(
        context,
        summary.succeededCount > 0
            ? '已停止冲印，前 ${summary.succeededCount} 张已保存在系统相册'
            : '已取消本次批量冲印',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    if (summary.succeededCount > 0) {
      V3HapticsBridge.trigger('polaroid_drop');
      final String suffix = summary.failedCount > 0
          ? '（跳过 ${summary.failedCount} 张不可读照片）'
          : '';
      GlassToast.show(
        context,
        '已冲印 ${summary.succeededCount} 张到 ${summary.savedLocationLabel ?? 'Pictures/WithYou'}$suffix',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
      if (summary.failedCount == 0 && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(summary);
      }
    } else {
      GlassToast.show(
        context,
        _describePrintError(summary.lastErrorCode),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final previewEntry = _effectiveEntries.first;
    final progress = _progress;
    final bool stopping = _running && (_cancelToken?.isCancelled == true);

    return PopScope(
      canPop: !_running,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '批量导出 4×6 冲印卡',
                        style: ThemeTypography.titleStyle(
                          fontSize: 20,
                          color: theme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '共 ${_effectiveEntries.length} 张 · 1200×1800 (2:3) 标准实体相纸',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          fontSize: 12,
                          color: theme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const Key('batch_print_close_btn'),
                  tooltip: '关闭',
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  onPressed: _running ? null : _closeSheet,
                  icon: Icon(
                    Icons.close_rounded,
                    color: _running
                        ? theme.textSecondary.withValues(alpha: 0.35)
                        : theme.textSecondary,
                  ),
                ),
              ],
            ),
            if (_wasTrimmedToCap) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                key: const Key('batch_print_cap_notice'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.12 : 0.20,
                  ),
                  border: Border.all(
                    color: theme.accent.withValues(alpha: 0.36),
                  ),
                ),
                child: Text(
                  '为保护高清渲染内存平稳，单次最多冲印 50 张，已自动选取前 50 张分批导出。',
                  style: ThemeTypography.metaStyle(
                    fontSize: 11.8,
                    color: theme.textPrimary,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            // 双版式切换胶囊
            clampResponsiveTextScale(
              context: context,
              maxScale: 1.15,
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.cardSurfaceBg,
                  border: Border.all(color: theme.cardBorderColor),
                ),
                child: Row(
                  children: PostcardBatchPrintLayout.values
                      .map((item) {
                        final active = _layout == item;
                        return Expanded(
                          child: GestureDetector(
                            key: Key('batch_print_layout_${item.name}'),
                            behavior: HitTestBehavior.opaque,
                            onTap: _running
                                ? null
                                : () {
                                    if (_layout != item) {
                                      V3HapticsBridge.trigger('light_tap');
                                      setState(() => _layout = item);
                                    }
                                  },
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 40),
                              child: AnimatedContainer(
                                duration: AppMotion.reduceMotionOf(context)
                                    ? Duration.zero
                                    : AppMotion.quickSwitch,
                                curve: AppMotion.switchCurve,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: active
                                      ? theme.controlActiveBg
                                      : Colors.transparent,
                                ),
                                alignment: Alignment.center,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Text(
                                    item.label,
                                    maxLines: 1,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 12.2,
                                      fontWeight: active
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                      color: active
                                          ? theme.controlActiveFg
                                          : theme.textPrimary,
                                    ),
                                  ),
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
            const SizedBox(height: 12),
            // 2:3 冲印卡实时比例缩略预览台
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 214),
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.08,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0x1F241F1B)),
                      boxShadow: const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x22241F1B),
                          blurRadius: 18,
                          offset: Offset(0, 8),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(13.5),
                      child: AspectRatio(
                        aspectRatio: 2 / 3,
                        child: _BatchPrintMiniPreviewCard(
                          entry: previewEntry,
                          layout: _layout,
                          coupleLabel: _effectiveCoupleLabel,
                          togetherDays: _isPaired
                              ? widget.libraryStore.togetherDays
                              : null,
                          voiceStamp:
                              (_includeVoiceStamp && _voiceCapableCount > 0)
                              ? _previewVoiceStamp
                              : null,
                          theme: theme,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            if (_voiceCapableCount > 0) ...<Widget>[
              const SizedBox(height: 12),
              GestureDetector(
                key: const Key('batch_print_voice_stamp_row'),
                behavior: HitTestBehavior.opaque,
                onTap: _running
                    ? null
                    : () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(
                          () => _includeVoiceStamp = !_includeVoiceStamp,
                        );
                      },
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: theme.cardSurfaceBg,
                      border: Border.all(color: theme.cardBorderColor),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.graphic_eq_rounded,
                          size: 17,
                          color: _includeVoiceStamp
                              ? theme.accent
                              : theme.textSecondary,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '含留声照片自动印上声波纹印章',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  fontSize: 12.6,
                                  fontWeight: FontWeight.w600,
                                  color: theme.textPrimary,
                                ),
                              ),
                              Text(
                                '已识别 $_voiceCapableCount 张带留声照片 · 附录音日期与时长铭牌',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  fontSize: 11,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        PureSwitch(
                          switchKey: const Key(
                            'batch_print_voice_stamp_switch',
                          ),
                          value: _includeVoiceStamp,
                          theme: theme,
                          semanticLabel: '含留声照片自动印上声波纹印章',
                          onChanged: _running
                              ? null
                              : (next) {
                                  V3HapticsBridge.trigger('light_tap');
                                  setState(() => _includeVoiceStamp = next);
                                },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
            if (_running && progress != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                key: const Key('batch_print_progress_card'),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  color: theme.cardSurfaceBg,
                  border: Border.all(color: theme.cardBorderColor),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            stopping
                                ? '正在安全停止并释放当前纹理…'
                                : '正在冲印第 ${(progress.currentIndex + 1).clamp(1, progress.totalCount)} / ${progress.totalCount} 张',
                            key: const Key('batch_print_progress_label'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              fontSize: 12.8,
                              fontWeight: FontWeight.w600,
                              color: theme.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${(progress.fraction * 100).round()}%',
                          style: ThemeTypography.monoMetaStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: theme.accent,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: LinearProgressIndicator(
                        minHeight: 5,
                        value: progress.fraction,
                        backgroundColor: theme.surfaceSecondary,
                        valueColor: AlwaysStoppedAnimation<Color>(theme.accent),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 14),
            // 底部开始冲印 / 随时停止按钮（热区 >= 44dp）
            Row(
              children: <Widget>[
                if (_running)
                  Expanded(
                    child: SpringPressable(
                      key: const Key('batch_print_cancel_btn'),
                      onTap: stopping ? null : _handleStopRunning,
                      borderRadius: 999,
                      rippleColor: theme.dangerColor,
                      child: Container(
                        height: 46,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.dangerColor.withValues(alpha: 0.14),
                          border: Border.all(
                            color: theme.dangerColor.withValues(alpha: 0.36),
                          ),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          stopping ? '正在停止…' : '停止冲印（保留已导出）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: theme.dangerColor,
                          ),
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: SpringPressable(
                      key: const Key('batch_print_start_btn'),
                      onTap: _startBatchExport,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        height: 46,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.print_outlined,
                              size: 18,
                              color: theme.controlActiveFg,
                            ),
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                '开始冲印 ${_effectiveEntries.length} 张到系统相册',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: theme.controlActiveFg,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _BatchPrintMiniPreviewCard extends StatelessWidget {
  const _BatchPrintMiniPreviewCard({
    required this.entry,
    required this.layout,
    required this.coupleLabel,
    required this.togetherDays,
    required this.voiceStamp,
    required this.theme,
  });

  final LibraryPhotoEntry entry;
  final PostcardBatchPrintLayout layout;
  final String coupleLabel;
  final int? togetherDays;
  final PostcardVoiceStampData? voiceStamp;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    final photo = entry.photo;
    final screenW = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isStandard = layout == PostcardBatchPrintLayout.standard4x6;

    return ColoredBox(
      color: isStandard ? const Color(0xFFFAF8F5) : const Color(0xFFFCF9F4),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          isStandard ? 8 : 11,
          isStandard ? 8 : 11,
          isStandard ? 8 : 11,
          9,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(isStandard ? 4 : 7),
                child: ColoredBox(
                  color: const Color(0xFFEBE5DC),
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      photo.assetPath,
                      tier: PhotoDecodeTier.editorialCard,
                      logicalScreenWidth: screenW,
                      devicePixelRatio: dpr,
                      isAnimated: photo.isAnimatedImage,
                      sha256: photo.sha256,
                    ),
                    fit: isStandard && photo.isLandscape
                        ? BoxFit.contain
                        : BoxFit.cover,
                    alignment: photo.smartAlignment,
                    errorBuilder: (_, _, _) => const SizedBox.expand(),
                    gaplessPlayback: true,
                  ),
                ),
              ),
            ),
            if (!isStandard && photo.caption.trim().isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                photo.caption.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF241F1B),
                ),
              ),
            ],
            if (voiceStamp != null) ...<Widget>[
              const SizedBox(height: 5),
              PostcardVoiceWaveformStamp(
                data: voiceStamp!,
                accentColor: theme.accent,
              ),
            ],
            const SizedBox(height: 5),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    togetherDays != null
                        ? '$coupleLabel · 相伴 $togetherDays 天'
                        : '$coupleLabel · ${entry.album.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 8.2,
                      color: Color(0xFF5A5047),
                    ),
                  ),
                ),
                Text(
                  photo.dateLabel,
                  style: ThemeTypography.monoMetaStyle(
                    fontSize: 8.0,
                    color: const Color(0xFF7D7268),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
