import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import 'clock_album_models.dart';
import 'clock_face_avoidance.dart';

/// 平板全屏电子时钟相册的底层高清照片轮播舞台。
///
/// 职责：
/// - 展示全屏高清首帧静图（复用 [PhotoImageProviders.stillFullScreen] 并收敛至离散桶
///   `[960, 1280, 1600]` 降显存、防分屏缓存分裂）并以慢淡交叉切换；
/// - 950ms 防抖静默预解码下一张邻图（[nextPhoto]），避开 900ms 全屏淡切窗口并带取消令牌；
/// - 对 `sync://` 双机同步照片局部订阅 [PhotoImageProviders.syncBlobRevision]，落盘即秒显；
/// - 当图库为空或图片加载失败时优雅回落主题暗幕丝绒渐变背景，并在空图库时展示轻提示；
/// - 依据 [ClockAvoidancePlan] 动态平滑调节单层 5-stop 上下渐隐暗角与无框表盘局部椭圆暗晕，
///   夜间护眼时段以零 `saveLayer` 颜色 alpha 柔和压暗 `0.34`。
class ClockBackdropStage extends StatefulWidget {
  const ClockBackdropStage({
    super.key,
    required this.photo,
    this.nextPhoto,
    required this.avoidancePlan,
    this.nightCareActive = false,
    this.reduceMotion = false,
    this.emptyHintText,
    this.suppressEmptyHint = false,
    this.palette,
    this.framelessClockScrim = false,
    this.emptyHintBurnInOffset,
    this.emptyHintBurnInMinuteNotifier,
    this.onImageAspectRatioResolved,
  });

  static const String defaultEmptyHintText = '导入照片后即可自动轮播';

  final PhotoItem? photo;
  final PhotoItem? nextPhoto;
  final ClockAvoidancePlan avoidancePlan;
  final bool nightCareActive;
  final bool reduceMotion;

  /// 无照片时顶部轻提示文案；为 `null` 或空白时默认展示 [defaultEmptyHintText]。
  final String? emptyHintText;

  /// 为 `true` 时临时隐藏顶部空态轻提示（例如控台展开或滑切表盘提示浮现期间防重叠）。
  final bool suppressEmptyHint;

  /// 可选主题暗幕色板；缺省时回落 [ClockThemePalette.warmDefault]。
  final ClockThemePalette? palette;

  /// 无框表盘（表盘 2/3/4）为 `true` 时，在表盘落位叠加柔和局部椭圆暗晕，
  /// 保证极亮白底照片下大字对比度 `>= 3.5:1`。
  final bool framelessClockScrim;

  /// 可选空态顶部轻提示防烧屏微移固定偏移；优先于 [emptyHintBurnInMinuteNotifier]。
  final Offset? emptyHintBurnInOffset;

  /// 可选空态顶部轻提示分钟级防烧屏监听（如 `hourMinuteNotifier` / `minuteNotifier`）；
  /// 未显式传入 [emptyHintBurnInOffset] 时，每分钟局部微移 `burnInOffsetForMinute(minute) * 0.35`。
  final ValueListenable<int>? emptyHintBurnInMinuteNotifier;

  /// 首帧图片解码完成后回传真实宽高比 `(photoId, width / height)`，
  /// 供外层精确驱动 `BoxFit.cover` 智能避脸。
  final void Function(String photoId, double aspectRatio)?
  onImageAspectRatioResolved;

  @override
  State<ClockBackdropStage> createState() => _ClockBackdropStageState();
}

class _ClockBackdropStageState extends State<ClockBackdropStage> {
  static const List<int> _decodeWidthBuckets = <int>[960, 1280, 1600];
  static const Duration _precacheDebounceDelay = Duration(milliseconds: 950);

  String? _lastPrecachedKey;
  Timer? _precacheTimer;
  int _precacheEpoch = 0;
  bool _listeningNextSyncBlob = false;

  @override
  void initState() {
    super.initState();
    _syncNextPhotoBlobListener();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _schedulePrecacheNext();
  }

  @override
  void didUpdateWidget(covariant ClockBackdropStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncNextPhotoBlobListener();
    if (oldWidget.nextPhoto?.assetPath != widget.nextPhoto?.assetPath ||
        oldWidget.photo?.id != widget.photo?.id) {
      _schedulePrecacheNext();
    }
  }

  @override
  void dispose() {
    _cancelPendingPrecache();
    if (_listeningNextSyncBlob) {
      PhotoImageProviders.syncBlobRevision.removeListener(
        _handleNextSyncBlobUpdated,
      );
      _listeningNextSyncBlob = false;
    }
    super.dispose();
  }

  static bool _isSyncBlobPath(String? rawPath) {
    if (rawPath == null) return false;
    return rawPath.trim().startsWith(PhotoImageProviders.syncBlobScheme);
  }

  static int _quantizeDecodeWidth(double logicalWidth, double dpr) {
    final double safeLogical =
        logicalWidth.isFinite && logicalWidth > 0 ? logicalWidth : 1280.0;
    final double safeDpr = dpr.isFinite && dpr > 0 ? dpr : 2.0;
    final double rawPx = safeLogical * safeDpr;
    for (final int bucket in _decodeWidthBuckets) {
      if (rawPx <= bucket) return bucket;
    }
    return _decodeWidthBuckets.last;
  }

  void _syncNextPhotoBlobListener() {
    final bool needsListener = _isSyncBlobPath(widget.nextPhoto?.assetPath);
    if (needsListener && !_listeningNextSyncBlob) {
      PhotoImageProviders.syncBlobRevision.addListener(
        _handleNextSyncBlobUpdated,
      );
      _listeningNextSyncBlob = true;
    } else if (!needsListener && _listeningNextSyncBlob) {
      PhotoImageProviders.syncBlobRevision.removeListener(
        _handleNextSyncBlobUpdated,
      );
      _listeningNextSyncBlob = false;
    }
  }

  void _handleNextSyncBlobUpdated() {
    if (!mounted) return;
    _schedulePrecacheNext();
  }

  void _cancelPendingPrecache() {
    _precacheTimer?.cancel();
    _precacheTimer = null;
    _precacheEpoch++;
  }

  void _schedulePrecacheNext() {
    _cancelPendingPrecache();

    final PhotoItem? candidate = widget.nextPhoto;
    if (candidate == null) return;
    final String path = candidate.assetPath.trim();
    if (path.isEmpty) return;
    // 跳过与当前展示图相同的路径，避免重复解码。
    if (widget.photo != null && widget.photo!.assetPath.trim() == path) {
      return;
    }

    final Size? viewportSize = MediaQuery.maybeSizeOf(context);
    final double? viewportDpr = MediaQuery.maybeDevicePixelRatioOf(context);
    if (viewportSize == null || viewportDpr == null) return;

    final int bucketWidth = _quantizeDecodeWidth(
      viewportSize.width,
      viewportDpr,
    );
    final String resolvedPath = _isSyncBlobPath(path)
        ? PhotoImageProviders.resolveEffectivePath(path, preferOriginal: true)
        : path;
    final String cacheKey = '$resolvedPath|$bucketWidth';
    if (_lastPrecachedKey == cacheKey) return;

    final int epoch = _precacheEpoch;
    _precacheTimer = Timer(_precacheDebounceDelay, () {
      _precacheTimer = null;
      if (!mounted || epoch != _precacheEpoch) return;
      _lastPrecachedKey = cacheKey;
      unawaited(_precacheSafely(path, bucketWidth, cacheKey, epoch));
    });
  }

  Future<void> _precacheSafely(
    String assetPath,
    int bucketWidth,
    String cacheKey,
    int epoch,
  ) async {
    if (!mounted || epoch != _precacheEpoch) {
      if (_lastPrecachedKey == cacheKey) {
        _lastPrecachedKey = null;
      }
      return;
    }
    bool failed = false;
    try {
      final ImageProvider provider = PhotoImageProviders.stillFullScreen(
        assetPath,
        logicalScreenWidth: bucketWidth.toDouble(),
        devicePixelRatio: 1.0,
      );
      await precacheImage(
        provider,
        context,
        onError: (Object _, StackTrace? _) {
          failed = true;
        },
      );
    } catch (_) {
      failed = true;
      // 缺图或测试环境无本地文件时静默兜底，绝不抛出未捕获异常。
    } finally {
      if (failed && _lastPrecachedKey == cacheKey) {
        _lastPrecachedKey = null;
      }
    }
  }

  Widget _buildPhotoSwitcherChild({
    required PhotoItem? photo,
    required int bucketWidth,
    required Duration chromeDuration,
    required ClockThemePalette effectivePalette,
  }) {
    if (photo == null || photo.assetPath.trim().isEmpty) {
      return const SizedBox.expand(
        key: ValueKey<String>('clock_backdrop_empty'),
      );
    }

    final String rawPath = photo.assetPath;
    if (_isSyncBlobPath(rawPath)) {
      return ValueListenableBuilder<int>(
        key: ValueKey<String>('clock_backdrop_sync_host_${photo.id}'),
        valueListenable: PhotoImageProviders.syncBlobRevision,
        builder: (BuildContext context, int _, Widget? _) {
          final String effectivePath =
              PhotoImageProviders.resolveEffectivePath(
                rawPath,
                preferOriginal: true,
              );
          final String layerKey = effectivePath == rawPath
              ? 'clock_backdrop_${photo.id}_$rawPath'
              : 'clock_backdrop_${photo.id}_${rawPath}_$effectivePath';
          return _AlignedClockPhotoLayer(
            key: ValueKey<String>(layerKey),
            photoId: photo.id,
            assetPath: rawPath,
            decodeBucketWidth: bucketWidth,
            alignment: widget.avoidancePlan.photoAlignment,
            alignDuration: chromeDuration,
            palette: effectivePalette,
            onAspectRatioResolved: widget.onImageAspectRatioResolved,
          );
        },
      );
    }

    return _AlignedClockPhotoLayer(
      key: ValueKey<String>('clock_backdrop_${photo.id}_$rawPath'),
      photoId: photo.id,
      assetPath: rawPath,
      decodeBucketWidth: bucketWidth,
      alignment: widget.avoidancePlan.photoAlignment,
      alignDuration: chromeDuration,
      palette: effectivePalette,
      onAspectRatioResolved: widget.onImageAspectRatioResolved,
    );
  }

  Widget _buildEmptyHintPill({
    required String text,
    required ClockThemePalette palette,
  }) {
    final Widget pill = DecoratedBox(
      key: const Key('clock_empty_library_hint'),
      decoration: BoxDecoration(
        color: palette.glassFillTop.withValues(alpha: 0.66),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: palette.glassBorder, width: 0.8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.editorialCaptionStyle(
            color: palette.textSecondary,
            fontSize: 12.0,
            letterSpacing: 0.3,
          ),
        ),
      ),
    );

    final Offset? fixedOffset = widget.emptyHintBurnInOffset;
    if (fixedOffset != null) {
      return Transform.translate(offset: fixedOffset, child: pill);
    }
    final ValueListenable<int>? minuteNotifier =
        widget.emptyHintBurnInMinuteNotifier;
    if (minuteNotifier != null) {
      return ValueListenableBuilder<int>(
        valueListenable: minuteNotifier,
        child: pill,
        builder: (BuildContext context, int minute, Widget? child) {
          return Transform.translate(
            offset: ClockFaceAvoidance.burnInOffsetForMinute(minute) * 0.35,
            child: child,
          );
        },
      );
    }
    return Transform.translate(offset: Offset.zero, child: pill);
  }

  @override
  Widget build(BuildContext context) {
    final Size viewportSize = MediaQuery.sizeOf(context);
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final int bucketWidth = _quantizeDecodeWidth(viewportSize.width, dpr);
    final ClockThemePalette effectivePalette =
        widget.palette ?? ClockThemePalette.warmDefault;

    final Duration switchDuration = widget.reduceMotion
        ? const Duration(milliseconds: 200)
        : const Duration(milliseconds: 900);
    final Duration chromeDuration = widget.reduceMotion
        ? const Duration(milliseconds: 160)
        : const Duration(milliseconds: 650);

    final PhotoItem? photo = widget.photo;
    final String trimmedEmptyHint = widget.emptyHintText?.trim() ?? '';
    final String effectiveEmptyHint = trimmedEmptyHint.isNotEmpty
        ? trimmedEmptyHint
        : ClockBackdropStage.defaultEmptyHintText;

    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          _VelvetBackdrop(palette: effectivePalette),
          AnimatedSwitcher(
            duration: switchDuration,
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            layoutBuilder:
                (Widget? currentChild, List<Widget> previousChildren) {
                  return Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ...previousChildren,
                      ?currentChild,
                    ],
                  );
                },
            child: _buildPhotoSwitcherChild(
              photo: photo,
              bucketWidth: bucketWidth,
              chromeDuration: chromeDuration,
              effectivePalette: effectivePalette,
            ),
          ),
          // 单层 5-stop 动态上下渐隐暗角（跟随避脸落位平滑强化时钟所在半区对比度）
          IgnorePointer(
            child: _DynamicClockScrimOverlay(
              topAlpha: widget.avoidancePlan.topScrimAlpha,
              bottomAlpha: widget.avoidancePlan.bottomScrimAlpha,
              scrimInk: effectivePalette.scrimInk,
              duration: chromeDuration,
            ),
          ),
          // 无框表盘（2/3/4）局部柔和椭圆暗晕，保障极亮白底照片下大字 CR >= 3.5:1
          if (widget.framelessClockScrim)
            IgnorePointer(
              child: _FramelessClockHaloScrim(
                clockAlignment: widget.avoidancePlan.clockAlignment,
                scrimInk: effectivePalette.scrimInk,
                duration: chromeDuration,
              ),
            ),
          // 夜间护眼时段（22:00 ~ 06:30）零 saveLayer 颜色 alpha 柔暗纱
          IgnorePointer(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: widget.nightCareActive ? 0.34 : 0.0),
              duration: chromeDuration,
              curve: Curves.easeInOutCubic,
              builder: (BuildContext context, double alpha, Widget? _) {
                if (alpha <= 0.001) {
                  return const SizedBox.shrink();
                }
                return ColoredBox(
                  key: const Key('clock_night_care_veil'),
                  color: Color.fromRGBO(10, 9, 8, alpha),
                );
              },
            ),
          ),
          // 空照片库顶部轻提示（不遮挡中央 5 款表盘，控台/切表盘提示显示时自动避让隐藏）
          if (photo == null && !widget.suppressEmptyHint)
            IgnorePointer(
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.15,
                child: SafeArea(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        top: 18,
                        left: 20,
                        right: 20,
                      ),
                      child: _buildEmptyHintPill(
                        text: effectiveEmptyHint,
                        palette: effectivePalette,
                      ),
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

class _AlignedClockPhotoLayer extends StatefulWidget {
  const _AlignedClockPhotoLayer({
    super.key,
    required this.photoId,
    required this.assetPath,
    required this.decodeBucketWidth,
    required this.alignment,
    required this.alignDuration,
    required this.palette,
    this.onAspectRatioResolved,
  });

  final String photoId;
  final String assetPath;
  final int decodeBucketWidth;
  final Alignment alignment;
  final Duration alignDuration;
  final ClockThemePalette palette;
  final void Function(String photoId, double aspectRatio)?
  onAspectRatioResolved;

  @override
  State<_AlignedClockPhotoLayer> createState() =>
      _AlignedClockPhotoLayerState();
}

class _AlignedClockPhotoLayerState extends State<_AlignedClockPhotoLayer> {
  late ImageProvider _provider;
  ImageStream? _aspectStream;
  ImageStreamListener? _aspectListener;
  ImageInfo? _pendingDisposeInfo;
  String? _reportedPhotoId;
  ImageProvider? _reportedProvider;
  int _resolveEpoch = 0;

  @override
  void initState() {
    super.initState();
    _provider = _createProvider();
    _syncAspectRatioListener();
  }

  @override
  void didUpdateWidget(covariant _AlignedClockPhotoLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool sourceChanged =
        oldWidget.assetPath != widget.assetPath ||
        oldWidget.decodeBucketWidth != widget.decodeBucketWidth;
    final bool photoChanged = oldWidget.photoId != widget.photoId;
    if (sourceChanged || photoChanged) {
      _resolveEpoch++;
      _detachAspectRatioStream();
      _disposePendingInfo();
      if (sourceChanged) {
        _provider = _createProvider();
      }
      _reportedPhotoId = null;
      _reportedProvider = null;
      _syncAspectRatioListener();
    } else if (oldWidget.onAspectRatioResolved !=
        widget.onAspectRatioResolved) {
      if (widget.onAspectRatioResolved == null) {
        _resolveEpoch++;
        _detachAspectRatioStream();
        _disposePendingInfo();
      } else if (_aspectStream == null &&
          (_reportedPhotoId != widget.photoId ||
              _reportedProvider != _provider)) {
        _syncAspectRatioListener();
      }
    }
  }

  @override
  void dispose() {
    _resolveEpoch++;
    _detachAspectRatioStream();
    _disposePendingInfo();
    super.dispose();
  }

  ImageProvider _createProvider() {
    return PhotoImageProviders.stillFullScreen(
      widget.assetPath,
      logicalScreenWidth: widget.decodeBucketWidth.toDouble(),
      devicePixelRatio: 1.0,
    );
  }

  void _disposePendingInfo() {
    final ImageInfo? info = _pendingDisposeInfo;
    _pendingDisposeInfo = null;
    info?.dispose();
  }

  void _detachAspectRatioStream() {
    final ImageStream? stream = _aspectStream;
    final ImageStreamListener? listener = _aspectListener;
    _aspectStream = null;
    _aspectListener = null;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
  }

  void _syncAspectRatioListener() {
    if (widget.onAspectRatioResolved == null) return;
    final String targetPhotoId = widget.photoId;
    if (targetPhotoId.isEmpty || widget.assetPath.trim().isEmpty) return;
    if (_reportedPhotoId == targetPhotoId && _reportedProvider == _provider) {
      return;
    }

    _detachAspectRatioStream();
    _disposePendingInfo();

    final int epoch = ++_resolveEpoch;
    final ImageProvider targetProvider = _provider;
    try {
      final ImageStream stream = targetProvider.resolve(
        ImageConfiguration.empty,
      );
      final ImageStreamListener listener = ImageStreamListener(
        (ImageInfo info, bool synchronousCall) {
          if (!mounted || epoch != _resolveEpoch) {
            info.dispose();
            return;
          }
          if (_reportedPhotoId == targetPhotoId &&
              _reportedProvider == targetProvider) {
            info.dispose();
            return;
          }
          if (info.debugLabel == PhotoImageProviders.pendingSyncImageLabel) {
            info.dispose();
            return;
          }
          final int width = info.image.width;
          final int height = info.image.height;
          final double ratio = (width > 0 && height > 0)
              ? width / height
              : double.nan;

          _reportedPhotoId = targetPhotoId;
          _reportedProvider = targetProvider;
          _disposePendingInfo();
          _pendingDisposeInfo = info;

          void finalizeAndNotify() {
            if (epoch != _resolveEpoch) return;
            _detachAspectRatioStream();
            _disposePendingInfo();
            if (!mounted || widget.photoId != targetPhotoId) return;
            if (ratio.isFinite && ratio > 0.0) {
              widget.onAspectRatioResolved?.call(targetPhotoId, ratio);
            }
          }

          if (synchronousCall) {
            // 同步命中缓存时正处于 initState/didUpdateWidget，推迟至本帧末等 Image 完成订阅后再退订与通知，
            // 既避免 build 期间触发外层 setState，又防止提前移除监听导致缓存项误回收。
            WidgetsBinding.instance.addPostFrameCallback((Duration _) {
              finalizeAndNotify();
            });
          } else {
            scheduleMicrotask(finalizeAndNotify);
          }
        },
        onError: (Object _, StackTrace? _) {
          if (epoch != _resolveEpoch) return;
          _detachAspectRatioStream();
          _disposePendingInfo();
        },
        reportErrors: false,
      );
      _aspectStream = stream;
      _aspectListener = listener;
      stream.addListener(listener);
    } catch (_) {
      _detachAspectRatioStream();
      _disposePendingInfo();
    }
  }

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Alignment>(
      tween: AlignmentTween(end: widget.alignment),
      duration: widget.alignDuration,
      curve: Curves.easeInOutCubic,
      builder: (BuildContext context, Alignment currentAlignment, Widget? _) {
        return Image(
          image: _provider,
          fit: BoxFit.cover,
          alignment: currentAlignment,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          frameBuilder:
              (
                BuildContext context,
                Widget child,
                int? frame,
                bool wasSynchronouslyLoaded,
              ) {
                if (wasSynchronouslyLoaded || frame != null) {
                  return child;
                }
                // 透明占位，避免在旧图淡出期间闪现不透明黑褐兜底断层
                return const SizedBox.expand();
              },
          errorBuilder:
              (BuildContext context, Object error, StackTrace? stackTrace) {
                return _VelvetBackdrop(palette: widget.palette);
              },
        );
      },
    );
  }
}

/// 单层 5-stop 动态上下渐隐暗角（砍半全屏像素填充率，消除双层透明区重复 overdraw）。
class _DynamicClockScrimOverlay extends StatelessWidget {
  const _DynamicClockScrimOverlay({
    required this.topAlpha,
    required this.bottomAlpha,
    required this.scrimInk,
    required this.duration,
  });

  final double topAlpha;
  final double bottomAlpha;
  final Color scrimInk;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final double clampedTop = topAlpha.clamp(0.0, 0.75);
    final double clampedBottom = bottomAlpha.clamp(0.0, 0.75);

    return TweenAnimationBuilder<Offset>(
      tween: Tween<Offset>(end: Offset(clampedTop, clampedBottom)),
      duration: duration,
      curve: Curves.easeInOutCubic,
      builder: (BuildContext context, Offset alphas, Widget? _) {
        final double topA = alphas.dx.clamp(0.0, 0.75);
        final double bottomA = alphas.dy.clamp(0.0, 0.75);
        if (topA <= 0.001 && bottomA <= 0.001) {
          return const SizedBox.shrink();
        }
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[
                scrimInk.withValues(alpha: topA),
                scrimInk.withValues(alpha: topA * 0.42),
                scrimInk.withValues(alpha: 0.0),
                scrimInk.withValues(alpha: bottomA * 0.42),
                scrimInk.withValues(alpha: bottomA),
              ],
              stops: const <double>[0.0, 0.30, 0.50, 0.70, 1.0],
            ),
          ),
        );
      },
    );
  }
}

/// 无框表盘（表盘 2/3/4）局部柔和椭圆暗晕：跟随时钟对齐平滑移动，
/// 中心 `rgba(12,10,9,0.44)` 向外柔化至 `0.0`，既保纯白照大字 CR >= 3.5:1 又不毁全图通透感。
class _FramelessClockHaloScrim extends StatelessWidget {
  const _FramelessClockHaloScrim({
    required this.clockAlignment,
    required this.scrimInk,
    required this.duration,
  });

  final Alignment clockAlignment;
  final Color scrimInk;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Alignment>(
      tween: AlignmentTween(end: clockAlignment),
      duration: duration,
      curve: Curves.easeInOutCubic,
      builder: (BuildContext context, Alignment currentAlignment, Widget? _) {
        return Align(
          alignment: currentAlignment,
          child: FractionallySizedBox(
            widthFactor: 0.92,
            heightFactor: 0.52,
            child: DecoratedBox(
              key: const Key('clock_frameless_local_scrim'),
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: Alignment.center,
                  radius: 0.5,
                  transform: const _OvalRadialTransform(),
                  colors: <Color>[
                    scrimInk.withValues(alpha: 0.44),
                    scrimInk.withValues(alpha: 0.24),
                    scrimInk.withValues(alpha: 0.0),
                  ],
                  stops: const <double>[0.0, 0.52, 1.0],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 将正圆径向渐变精准拉伸为内切矩形的椭圆渐变，确保边缘归零无硬边。
class _OvalRadialTransform extends GradientTransform {
  const _OvalRadialTransform();

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    if (bounds.width <= 0.0 || bounds.height <= 0.0) return null;
    final double minSide = math.min(bounds.width, bounds.height);
    final double sx = bounds.width / minSide;
    final double sy = bounds.height / minSide;
    final double cx = bounds.center.dx;
    final double cy = bounds.center.dy;
    return Matrix4.translationValues(cx, cy, 0.0)
      ..multiply(Matrix4.diagonal3Values(sx, sy, 1.0))
      ..multiply(Matrix4.translationValues(-cx, -cy, 0.0));
  }
}

/// 静谧主题暗幕丝绒渐变兜底背景（空照片库或图片解码失败时呈现，绝不黑屏或报错）。
class _VelvetBackdrop extends StatelessWidget {
  const _VelvetBackdrop({required this.palette});

  final ClockThemePalette palette;

  @override
  Widget build(BuildContext context) {
    final Color mid =
        Color.lerp(palette.backdropTop, palette.backdropBottom, 0.56) ??
        palette.backdropBottom;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          center: const Alignment(0.0, -0.18),
          radius: 1.25,
          colors: <Color>[palette.backdropTop, mid, palette.backdropBottom],
          stops: const <double>[0.0, 0.52, 1.0],
        ),
      ),
    );
  }
}

/// OLED 整分防烧屏微移容器：同时监听 [minuteNotifier] 与可选 [hourNotifier]，
/// 每逢整分（或跨整小时同分钟返回）单帧施加 `<= 0.42dp` 亚像素静态平移，
/// 0 补间、0 Ticker，彻底杜绝每分钟拖动上层 `BackdropFilter` 108 帧的 GPU 浪费。
class ClockBurnInShiftWrapper extends StatefulWidget {
  const ClockBurnInShiftWrapper({
    super.key,
    required this.minuteNotifier,
    this.hourNotifier,
    this.reduceMotion = false,
    required this.child,
  });

  final ValueListenable<int> minuteNotifier;
  final ValueListenable<int>? hourNotifier;
  final bool reduceMotion;
  final Widget child;

  @override
  State<ClockBurnInShiftWrapper> createState() =>
      _ClockBurnInShiftWrapperState();
}

class _ClockBurnInShiftWrapperState extends State<ClockBurnInShiftWrapper> {
  late int _lastMinute;
  late int _lastHour;
  late int _totalMinutes;

  @override
  void initState() {
    super.initState();
    _initClockTrackers();
    widget.minuteNotifier.addListener(_handleClockTick);
    widget.hourNotifier?.addListener(_handleClockTick);
  }

  @override
  void didUpdateWidget(covariant ClockBurnInShiftWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool minuteChanged = oldWidget.minuteNotifier != widget.minuteNotifier;
    final bool hourChanged = oldWidget.hourNotifier != widget.hourNotifier;
    if (minuteChanged) {
      oldWidget.minuteNotifier.removeListener(_handleClockTick);
      widget.minuteNotifier.addListener(_handleClockTick);
    }
    if (hourChanged) {
      oldWidget.hourNotifier?.removeListener(_handleClockTick);
      widget.hourNotifier?.addListener(_handleClockTick);
    }
    if (minuteChanged || hourChanged) {
      _initClockTrackers();
    }
  }

  @override
  void dispose() {
    widget.minuteNotifier.removeListener(_handleClockTick);
    widget.hourNotifier?.removeListener(_handleClockTick);
    super.dispose();
  }

  void _initClockTrackers() {
    _lastMinute = widget.minuteNotifier.value;
    _lastHour = widget.hourNotifier?.value ?? 0;
    _totalMinutes = _lastHour * 60 + _lastMinute;
  }

  void _handleClockTick() {
    final int nextMinute = widget.minuteNotifier.value;
    final int nextHour = widget.hourNotifier?.value ?? _lastHour;
    if (nextMinute == _lastMinute && nextHour == _lastHour) return;
    if (widget.hourNotifier != null) {
      _totalMinutes = nextHour * 60 + nextMinute;
    } else {
      final int delta = (nextMinute - _lastMinute + 60) % 60;
      _totalMinutes += delta == 0 ? 1 : delta;
    }
    _lastMinute = nextMinute;
    _lastHour = nextHour;
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final Offset targetOffset = ClockFaceAvoidance.burnInOffsetForMinute(
      _totalMinutes,
    );
    return RepaintBoundary(
      child: Transform.translate(offset: targetOffset, child: widget.child),
    );
  }
}
