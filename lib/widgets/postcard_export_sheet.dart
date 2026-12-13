import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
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
import 'spring_pressable.dart';

/// 胶片明信片导出双版式：经典拍立得留白 / 杂志胶片长卡。
enum PostcardStyle {
  polaroid('经典拍立得'),
  editorialFilm('杂志胶片卡');

  const PostcardStyle(this.label);
  final String label;
}

/// 弹出「制作回忆明信片」双版式预览与保存/分享面板。
Future<void> showPostcardExportSheet(
  BuildContext context, {
  required LibraryPhotoEntry entry,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required AdaptivePhotoTheme theme,
  CoupleSpaceStore? coupleSpaceStore,
  bool isPaired = false,
  String? pairedSelfName,
  String? pairedPartnerName,
}) {
  V3HapticsBridge.trigger('light_tap');
  final bool effectivePaired = isPaired || (coupleSpaceStore?.isPaired == true);
  final String? effectiveSelfName =
      pairedSelfName ?? coupleSpaceStore?.space.me?.displayName;
  final String? effectivePartnerName =
      pairedPartnerName ?? coupleSpaceStore?.space.partner?.displayName;
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    maxHeightFactor: 0.92,
    contentPadding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) {
      return _PostcardExportSheetBody(
        entry: entry,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        coupleSpaceStore: coupleSpaceStore,
        theme: theme,
        isPaired: effectivePaired,
        pairedSelfName: effectiveSelfName,
        pairedPartnerName: effectivePartnerName,
      );
    },
  );
}

class _PostcardExportSheetBody extends StatefulWidget {
  const _PostcardExportSheetBody({
    required this.entry,
    required this.libraryStore,
    required this.interactionStore,
    required this.theme,
    required this.isPaired,
    this.coupleSpaceStore,
    this.pairedSelfName,
    this.pairedPartnerName,
  });

  final LibraryPhotoEntry entry;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final CoupleSpaceStore? coupleSpaceStore;
  final AdaptivePhotoTheme theme;
  final bool isPaired;
  final String? pairedSelfName;
  final String? pairedPartnerName;

  @override
  State<_PostcardExportSheetBody> createState() =>
      _PostcardExportSheetBodyState();
}

class _PostcardExportSheetBodyState extends State<_PostcardExportSheetBody> {
  final GlobalKey _boundaryKey = GlobalKey();
  PostcardStyle _style = PostcardStyle.polaroid;
  bool _includeWhispers = false;
  bool _includeVoiceStamp = false;
  PostcardVoiceStampData? _voiceStampData;
  int _voiceSyncGeneration = 0;
  bool _exporting = false;
  bool _imageFailed = false;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    widget.interactionStore.addListener(_handleVoiceSourceChanged);
    widget.coupleSpaceStore?.addListener(_handleVoiceSourceChanged);
    _syncAvailableVoiceStamp(notifyUi: false);
  }

  @override
  void didUpdateWidget(covariant _PostcardExportSheetBody oldWidget) {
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
        oldWidget.coupleSpaceStore != widget.coupleSpaceStore ||
        oldWidget.entry.photo.id != widget.entry.photo.id) {
      _syncAvailableVoiceStamp(notifyUi: true);
    }
  }

  @override
  void dispose() {
    widget.interactionStore.removeListener(_handleVoiceSourceChanged);
    widget.coupleSpaceStore?.removeListener(_handleVoiceSourceChanged);
    _voiceSyncGeneration += 1;
    super.dispose();
  }

  void _handleVoiceSourceChanged() {
    if (!mounted) return;
    _syncAvailableVoiceStamp(notifyUi: true);
  }

  bool _isSameVoiceIdentity(
    PostcardVoiceStampData? a,
    PostcardVoiceStampData? b,
  ) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.voiceFileName == b.voiceFileName &&
        a.durationMs == b.durationMs &&
        a.recordedAtMs == b.recordedAtMs &&
        a.voiceCipherSha256 == b.voiceCipherSha256;
  }

  /// 同步重算当前照片的有效留声状态；若录音已删除、撤回或双人空间解绑，立即收回过时印章。
  /// 返回 `true` 表示本次状态发生变化（需重绘画布）。
  bool _syncAvailableVoiceStamp({required bool notifyUi}) {
    final resolved = PostcardVoiceStampResolver.resolveForEntry(
      entry: widget.entry,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: widget.coupleSpaceStore,
    );
    final previous = _voiceStampData;
    final previousInclude = _includeVoiceStamp;

    if (resolved == null) {
      final changed = previous != null || previousInclude;
      _voiceSyncGeneration += 1;
      if (changed) {
        if (notifyUi && mounted) {
          setState(() {
            _voiceStampData = null;
            _includeVoiceStamp = false;
          });
        } else {
          _voiceStampData = null;
          _includeVoiceStamp = false;
        }
      }
      return changed;
    }

    if (_isSameVoiceIdentity(previous, resolved) &&
        (previous?.isFromNativeSample == true || !resolved.isFromNativeSample)) {
      // 同一份留声且无需覆盖已精修包络；若尚未精修则补一次异步采样
      if (previous != null && !previous.isFromNativeSample) {
        final gen = ++_voiceSyncGeneration;
        unawaited(_refineVoiceWaveform(previous, gen));
      }
      return false;
    }

    final gen = ++_voiceSyncGeneration;
    if (notifyUi && mounted) {
      setState(() => _voiceStampData = resolved);
    } else {
      _voiceStampData = resolved;
    }
    if (!resolved.isFromNativeSample) {
      unawaited(_refineVoiceWaveform(resolved, gen));
    }
    return true;
  }

  Future<void> _refineVoiceWaveform(
    PostcardVoiceStampData initial,
    int generation,
  ) async {
    final refined = await PostcardVoiceStampResolver.refineWithNativeExtractor(
      initial,
      coupleSpaceStore: widget.coupleSpaceStore,
    );
    if (!mounted || generation != _voiceSyncGeneration) return;
    // 异步采样完成后再次核验录音仍处于有效公开状态，防止竞态写回已撤回声纹
    final stillValid = PostcardVoiceStampResolver.resolveForEntry(
      entry: widget.entry,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: widget.coupleSpaceStore,
    );
    if (stillValid == null || !_isSameVoiceIdentity(stillValid, refined)) {
      _syncAvailableVoiceStamp(notifyUi: true);
      return;
    }
    if (_isSameVoiceIdentity(_voiceStampData, refined)) {
      setState(() => _voiceStampData = refined);
    }
  }

  /// 导出前再次强校验录音/配对状态，若在弹窗开启后录音被撤回或解绑则先同步刷新画布，杜绝过时声纹落盘。
  Future<void> _revalidateVoiceStampBeforeExport() async {
    final hadStampEnabled = _includeVoiceStamp && _voiceStampData != null;
    final changed = _syncAvailableVoiceStamp(notifyUi: true);
    if (changed && mounted) {
      if (hadStampEnabled && _voiceStampData == null) {
        GlassToast.show(
          context,
          '关联留声已移除，已按最新状态更新明信片画布',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  String get _effectiveProfileLabel => CoupleLabelParser.displayLabelForMode(
    widget.libraryStore.coupleLabel,
    isPaired: widget.isPaired,
    selfNameOverride: widget.pairedSelfName,
    partnerNameOverride: widget.pairedPartnerName,
    soloFallback: '我的回忆',
  );

  void _popSafely() {
    if (_popped || _exporting || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  String _describeSaveError(String? errorCode) {
    switch (errorCode) {
      case 'permission_denied':
      case 'permission_unavailable':
        return '请先授予相册保存权限后再试';
      case 'disk_full':
      case 'insufficient_space':
        return '设备存储空间不足，无法保存明信片';
      case 'busy':
        return '正在导出上一张明信片，请稍候';
      case 'invalid_image':
        return '明信片图像无效，请重试';
      case 'unsupported':
        return '当前环境不支持保存到系统相册';
      default:
        return '未能保存到系统相册，请稍后重试';
    }
  }

  Future<Uint8List?> _renderPngBytes() async {
    await _revalidateVoiceStampBeforeExport();
    if (!mounted) return null;
    final double logicalWidth = MediaQuery.sizeOf(context).width;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final photo = widget.entry.photo;
    final provider = PhotoImageProviders.stillForTier(
      photo.assetPath,
      tier: PhotoDecodeTier.fullHero,
      logicalScreenWidth: logicalWidth,
      devicePixelRatio: dpr,
      isAnimated: photo.isAnimatedImage,
    );
    _imageFailed = false;
    await precacheImage(
      provider,
      context,
      onError: (_, _) => _imageFailed = true,
    );
    if (!mounted) return null;
    if (_imageFailed) {
      GlassToast.show(
        context,
        '照片无法加载，请检查原照片后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
      return null;
    }
    // The controls are locked during export, so the selected transition can settle.
    await Future<void>.delayed(const Duration(milliseconds: 240));
    if (!mounted) return null;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return null;
    var boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null) return null;
    for (var attempt = 0; attempt < 2 && (boundary?.debugNeedsPaint ?? false); attempt++) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
      boundary =
          _boundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null) return null;
    }
    if (boundary == null || boundary.debugNeedsPaint) return null;
    final ui.Image image = await boundary.toImage(pixelRatio: 3.0);
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      return byteData?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  }

  Future<void> _handleSaveToGallery() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _renderPngBytes();
      if (bytes == null || bytes.isEmpty) {
        if (mounted && !_imageFailed) {
          GlassToast.show(
            context,
            '明信片渲染失败，请稍后重试',
            theme: widget.theme,
            icon: Icons.error_outline_rounded,
          );
        }
        return;
      }
      final ts = DateTime.now().millisecondsSinceEpoch;
      final savedResult = await MediaImportService.instance
          .savePostcardToGalleryDetailed(
            bytes,
            fileName: 'withyou_postcard_$ts.png',
          );
      if (!mounted) return;
      if (savedResult.label != null) {
        V3HapticsBridge.trigger('polaroid_drop');
        GlassToast.show(
          context,
          '已保存明信片到 ${savedResult.label}',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        GlassToast.show(
          context,
          _describeSaveError(savedResult.errorCode),
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '保存明信片时发生异常',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _handleShare() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _renderPngBytes();
      if (bytes == null || bytes.isEmpty) {
        if (mounted && !_imageFailed) {
          GlassToast.show(
            context,
            '明信片渲染失败，请稍后重试',
            theme: widget.theme,
            icon: Icons.error_outline_rounded,
          );
        }
        return;
      }
      final ts = DateTime.now().millisecondsSinceEpoch;
      final String shareText = <String>[
        _effectiveProfileLabel,
        widget.entry.photo.caption,
      ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');
      final ok = await MediaImportService.instance.sharePostcard(
        bytes,
        fileName: 'withyou_share_$ts.png',
        text: shareText,
      );
      if (!mounted) return;
      if (!ok) {
        GlassToast.show(
          context,
          '当前环境暂无可用的分享目标',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '发起分享时发生异常',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final double screenWidth = MediaQuery.sizeOf(context).width;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final whispers = widget.interactionStore.whispersFor(widget.entry.photo);

    return PopScope(
      canPop: !_exporting,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '制作回忆明信片',
                  style: ThemeTypography.titleStyle(
                    fontSize: 20,
                    color: theme.textPrimary,
                  ),
                ),
              ),
              IconButton(
                tooltip: '关闭',
                constraints: const BoxConstraints(
                  minWidth: 44,
                  minHeight: 44,
                ),
                onPressed: _exporting ? null : _popSafely,
                icon: Icon(
                  Icons.close_rounded,
                  color: _exporting
                      ? theme.textSecondary.withValues(alpha: 0.35)
                      : theme.textSecondary,
                ),
              ),
            ],
          ),
              // 版式分段切换 + 悄悄话开关（320dp 极窄屏大字限幅与紧凑内边距防截断）
              clampResponsiveTextScale(
                context: context,
                maxScale: 1.15,
                child: Builder(
                  builder: (innerCtx) {
                    final bool narrowSheet =
                        MediaQuery.sizeOf(innerCtx).width <= 350.0;
                    return Row(
                      children: <Widget>[
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.cardSurfaceBg,
                              border: Border.all(color: theme.cardBorderColor),
                            ),
                            child: Row(
                              children: PostcardStyle.values
                                  .map((style) {
                                    final active = _style == style;
                                    return Expanded(
                                      child: GestureDetector(
                                        onTap: () {
                                          if (!_exporting && _style != style) {
                                            V3HapticsBridge.trigger(
                                              'light_tap',
                                            );
                                            setState(() => _style = style);
                                          }
                                        },
                                        child: AnimatedContainer(
                                          duration: AppMotion.reduceMotionOf(
                                            innerCtx,
                                          )
                                              ? Duration.zero
                                              : AppMotion.quickSwitch,
                                          curve: AppMotion.switchCurve,
                                          padding: EdgeInsets.symmetric(
                                            horizontal: narrowSheet ? 4 : 6,
                                            vertical: 7,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            color: active
                                                ? theme.controlActiveBg
                                                : Colors.transparent,
                                          ),
                                          alignment: Alignment.center,
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            child: Text(
                                              style.label,
                                              maxLines: 1,
                                              softWrap: false,
                                              style: ThemeTypography.metaStyle(
                                                fontSize: narrowSheet
                                                    ? 11.6
                                                    : 12.5,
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
                                    );
                                  })
                                  .toList(growable: false),
                            ),
                          ),
                        ),
                        if (whispers.isNotEmpty) ...<Widget>[
                          SizedBox(width: narrowSheet ? 6 : 8),
                          GestureDetector(
                            onTap: () {
                              if (_exporting) return;
                              V3HapticsBridge.trigger('light_tap');
                              setState(
                                () => _includeWhispers = !_includeWhispers,
                              );
                            },
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: narrowSheet ? 9 : 11,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: _includeWhispers
                                    ? theme.controlActiveBg
                                    : theme.cardSurfaceBg,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                ),
                              ),
                              child: Text(
                                '悄悄话',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.metaStyle(
                                  fontSize: narrowSheet ? 11.4 : 12,
                                  fontWeight: FontWeight.w500,
                                  color: _includeWhispers
                                      ? theme.controlActiveFg
                                      : theme.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
              if (_voiceStampData != null) ...<Widget>[
                const SizedBox(height: 10),
                PostcardVoiceStampSwitchRow(
                  value: _includeVoiceStamp,
                  stampData: _voiceStampData!,
                  theme: theme,
                  enabled: !_exporting,
                  onChanged: (next) {
                    if (_exporting) return;
                    V3HapticsBridge.trigger('light_tap');
                    setState(() => _includeVoiceStamp = next);
                  },
                ),
              ],
              const SizedBox(height: 14),
              // 明信片 3:4 画布预览（展示用外阴影/圆角置放于 RepaintBoundary 外部展示台，
              // 导出版采用完整实底色铺满以彻底消除 PNG 四角透明缺角，内部绝不放 BackdropFilter）
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 320),
                      child: MediaQuery.withClampedTextScaling(
                        maxScaleFactor: 1.1,
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: _style == PostcardStyle.polaroid
                                  ? const Color(0x14241F1B)
                                  : Colors.white.withValues(alpha: 0.14),
                            ),
                            boxShadow: _style == PostcardStyle.polaroid
                                ? const <BoxShadow>[
                                    BoxShadow(
                                      color: Color(0x26241F1B),
                                      blurRadius: 22,
                                      offset: Offset(0, 10),
                                    ),
                                  ]
                                : const <BoxShadow>[
                                    BoxShadow(
                                      color: Color(0x4A000000),
                                      blurRadius: 24,
                                      offset: Offset(0, 12),
                                    ),
                                  ],
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(17.5),
                            child: RepaintBoundary(
                              key: _boundaryKey,
                              child: AspectRatio(
                                aspectRatio: 3 / 4,
                                child: AnimatedSwitcher(
                                  duration: AppMotion.reduceMotionOf(context)
                                      ? Duration.zero
                                      : AppMotion.quickSwitch,
                                  switchInCurve: AppMotion.switchCurve,
                                  switchOutCurve: AppMotion.switchCurve,
                                  child: _style == PostcardStyle.polaroid
                                      ? _PolaroidPostcardCanvas(
                                          key: const ValueKey<String>(
                                            'polaroid_card',
                                          ),
                                          entry: widget.entry,
                                          whispers: _includeWhispers
                                              ? whispers
                                              : const <WhisperNote>[],
                                          voiceStamp: _includeVoiceStamp
                                              ? _voiceStampData
                                              : null,
                                          coupleLabel: _effectiveProfileLabel,
                                          togetherDays: widget.isPaired
                                              ? widget.libraryStore.togetherDays
                                              : null,
                                          theme: theme,
                                          screenWidth: screenWidth,
                                          dpr: dpr,
                                        )
                                      : _EditorialFilmPostcardCanvas(
                                          key: const ValueKey<String>(
                                            'film_card',
                                          ),
                                          entry: widget.entry,
                                          whispers: _includeWhispers
                                              ? whispers
                                              : const <WhisperNote>[],
                                          voiceStamp: _includeVoiceStamp
                                              ? _voiceStampData
                                              : null,
                                          coupleLabel: _effectiveProfileLabel,
                                          togetherDays: widget.isPaired
                                              ? widget.libraryStore.togetherDays
                                              : null,
                                          theme: theme,
                                          screenWidth: screenWidth,
                                          dpr: dpr,
                                        ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              // 底部保存与分享双按钮
              Row(
                children: <Widget>[
                  Expanded(
                    child: SpringPressable(
                      onTap: _exporting ? null : _handleSaveToGallery,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        height: 46,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.cardSurfaceBg,
                          border: Border.all(color: theme.cardBorderColor),
                        ),
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.download_rounded,
                              size: 18,
                              color: theme.textPrimary,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _exporting ? '处理中…' : '保存到相册',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SpringPressable(
                      onTap: _exporting ? null : _handleShare,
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
                              Icons.ios_share_rounded,
                              size: 17,
                              color: theme.controlActiveFg,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _exporting ? '导出中…' : '分享给 TA',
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
    );
  }
}

class _PolaroidPostcardCanvas extends StatelessWidget {
  const _PolaroidPostcardCanvas({
    super.key,
    required this.entry,
    required this.whispers,
    this.voiceStamp,
    required this.coupleLabel,
    required this.togetherDays,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
  });

  final LibraryPhotoEntry entry;
  final List<WhisperNote> whispers;
  final PostcardVoiceStampData? voiceStamp;
  final String coupleLabel;
  final int? togetherDays;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;

  @override
  Widget build(BuildContext context) {
    final photo = entry.photo;
    final WhisperNote? featuredWhisper =
        whispers.isNotEmpty ? whispers.first : null;
    final String locationWeatherMeta = <String>[
      photo.location,
      photo.weatherTag,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');
    final String footerLeftMeta = <String>[
      coupleLabel,
      if (togetherDays != null) '相伴 $togetherDays 天' else entry.album.title,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');

    final bool hasBothWhisperAndVoice =
        featuredWhisper != null && voiceStamp != null;

    return ColoredBox(
      color: const Color(0xFFFCF9F4),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          hasBothWhisperAndVoice ? 12 : 16,
          16,
          hasBothWhisperAndVoice ? 10 : 14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    Image(
                      image: PhotoImageProviders.stillForTier(
                        photo.assetPath,
                        tier: PhotoDecodeTier.fullHero,
                        logicalScreenWidth: screenWidth,
                        devicePixelRatio: dpr,
                        isAnimated: photo.isAnimatedImage,
                      ),
                      fit: BoxFit.cover,
                      alignment: photo.smartAlignment,
                      errorBuilder: (_, _, _) => const SizedBox.expand(),
                      gaplessPlayback: true,
                    ),
                    if (locationWeatherMeta.isNotEmpty)
                      Positioned(
                        left: 8,
                        right: 8,
                        bottom: 8,
                        child: Align(
                          alignment: Alignment.bottomRight,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: const Color(0x99241F1B),
                            ),
                            child: Text(
                              locationWeatherMeta,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 9.5,
                                color: Colors.white,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            SizedBox(height: hasBothWhisperAndVoice ? 6 : (voiceStamp != null ? 8 : 12)),
            Text(
              photo.caption,
              key: const Key('postcard_polaroid_caption_text'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTheme.chapterQuoteStyle.copyWith(
                fontSize: 14.5,
                height: hasBothWhisperAndVoice ? 1.3 : 1.4,
                color: const Color(0xFF241F1B),
              ),
            ),
            if (featuredWhisper != null) ...<Widget>[
              SizedBox(height: hasBothWhisperAndVoice ? 4 : 6),
              Text(
                '“${featuredWhisper.text}” — ${featuredWhisper.author}',
                key: const Key('postcard_polaroid_whisper_text'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10.5,
                  height: hasBothWhisperAndVoice ? 1.28 : 1.38,
                  color: const Color(0xFF6B6158),
                  fontStyle: FontStyle.italic,
                ),
              ),
              if (whispers.length > 1) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  '等 ${whispers.length} 条悄悄话',
                  key: const Key('postcard_polaroid_whisper_count_text'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 9.5,
                    height: 1.25,
                    color: Color(0xFF8C8177),
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ],
            if (voiceStamp != null) ...<Widget>[
              SizedBox(height: hasBothWhisperAndVoice ? 5 : 7),
              PostcardVoiceWaveformStamp(
                data: voiceStamp!,
                accentColor: theme.accent,
                compact: featuredWhisper != null,
              ),
            ],
            SizedBox(height: hasBothWhisperAndVoice ? 6 : 10),
            Container(height: 0.6, color: const Color(0x18241F1B)),
            SizedBox(height: hasBothWhisperAndVoice ? 5 : 7),
          Row(
            children: <Widget>[
              Icon(Icons.favorite_rounded, size: 11, color: theme.accent),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  footerLeftMeta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10.5,
                    color: Color(0xFF524940),
                    letterSpacing: 0.4,
                  ),
                ),
              ),
              Text(
                photo.dateLabel,
                style: ThemeTypography.monoMetaStyle(
                  fontSize: 10,
                  color: const Color(0xFF786E65),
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

class _EditorialFilmPostcardCanvas extends StatelessWidget {
  const _EditorialFilmPostcardCanvas({
    super.key,
    required this.entry,
    required this.whispers,
    this.voiceStamp,
    required this.coupleLabel,
    required this.togetherDays,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
  });

  final LibraryPhotoEntry entry;
  final List<WhisperNote> whispers;
  final PostcardVoiceStampData? voiceStamp;
  final String coupleLabel;
  final int? togetherDays;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;

  @override
  Widget build(BuildContext context) {
    final photo = entry.photo;
    final firstWhisper = whispers.isNotEmpty ? whispers.first : null;
    final String topFilmMeta = <String>[
      'WITH YOU',
      photo.dateLabel,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');
    final String bottomLeftMeta = <String>[
      photo.location,
      photo.timeLabel,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');
    final String bottomRightMeta = <String>[
      coupleLabel,
      if (togetherDays != null) '$togetherDays 天',
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');

    final bool hasBothWhisperAndVoice =
        firstWhisper != null && voiceStamp != null;

    return ColoredBox(
      color: const Color(0xFF161513),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          14,
          hasBothWhisperAndVoice ? 11 : 14,
          14,
          hasBothWhisperAndVoice ? 11 : 14,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Flexible(
                  child: Text(
                    topFilmMeta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      fontSize: 9.5,
                      letterSpacing: 1.2,
                      color: theme.accent,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  FilmExifHelper.tagFor(photo),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: ThemeTypography.monoMetaStyle(
                    fontSize: 9,
                    color: const Color(0xFFA89E93),
                    letterSpacing: 0.4,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: hasBothWhisperAndVoice ? 7 : 10),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _FilmSprocketColumn(),
                const SizedBox(width: 8),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: theme.accent.withValues(alpha: 0.38),
                        width: 0.8,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(9),
                      child: Image(
                        image: PhotoImageProviders.stillForTier(
                          photo.assetPath,
                          tier: PhotoDecodeTier.fullHero,
                          logicalScreenWidth: screenWidth,
                          devicePixelRatio: dpr,
                          isAnimated: photo.isAnimatedImage,
                        ),
                        fit: BoxFit.cover,
                        alignment: photo.smartAlignment,
                        errorBuilder: (_, _, _) => const SizedBox.expand(),
                        gaplessPlayback: true,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _FilmSprocketColumn(),
              ],
            ),
          ),
          SizedBox(height: hasBothWhisperAndVoice ? 6 : (voiceStamp != null ? 8 : 10)),
          Text(
            photo.caption,
            key: const Key('postcard_film_caption_text'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: AppTheme.captionLightStyle.copyWith(
              fontSize: 14,
              height: hasBothWhisperAndVoice ? 1.28 : 1.38,
              color: const Color(0xFFFAF5F2),
            ),
          ),
          if (firstWhisper != null) ...<Widget>[
            SizedBox(height: hasBothWhisperAndVoice ? 4 : 6),
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: 10,
                vertical: hasBothWhisperAndVoice ? 4 : 6,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: Colors.white.withValues(alpha: 0.06),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '${firstWhisper.author}：${firstWhisper.text}',
                    key: const Key('postcard_film_whisper_text'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 10.5,
                      height: hasBothWhisperAndVoice ? 1.28 : 1.38,
                      color: const Color(0xFFD8D0C6),
                    ),
                  ),
                  if (whispers.length > 1) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      '等 ${whispers.length} 条悄悄话',
                      key: const Key('postcard_film_whisper_count_text'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 9.2,
                        height: 1.25,
                        color: Color(0xFFA89E93),
                        letterSpacing: 0.3,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (voiceStamp != null) ...<Widget>[
            SizedBox(height: hasBothWhisperAndVoice ? 5 : 6),
            PostcardVoiceWaveformStamp(
              data: voiceStamp!,
              accentColor: theme.accent,
              darkFilmStyle: true,
              compact: firstWhisper != null,
            ),
          ],
          SizedBox(height: hasBothWhisperAndVoice ? 6 : 10),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  bottomLeftMeta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 10,
                    color: Color(0xFFA89E93),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 118),
                child: Text(
                  bottomRightMeta,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 10.5, color: theme.accent),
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

class _FilmSprocketColumn extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 6,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: List<Widget>.generate(
          7,
          (_) => Container(
            width: 5,
            height: 8,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(1.5),
              color: Colors.white.withValues(alpha: 0.16),
            ),
          ),
        ),
      ),
    );
  }
}
