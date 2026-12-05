import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/time_capsule_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/media_import_service.dart';
import '../services/sound_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// 展示「火漆时光胶囊信 · 4 阶段实体信封开封动效与阅读画布」：
/// - 0–450ms：点击破蜡（双段触感 + 脆裂轻音 + 火漆裂纹蔓延 + 立体蜡屑星尘粒子迸散）；
/// - 450–950ms：顶部三角封口绕上折痕轴 `Matrix4` 3D 旋转 `0° → -175°` 翻开 + 动态内衬阴影与折痕光；
/// - 950–1550ms：高定折纸夹拍立得附图优雅上滑抽出，信封沉隐，信纸展开阅读画布；
/// - 1550ms+：阅读画布（封存/启封/跨越天数信头、实体相纸附图看大图与一键收录进公开相册、导出纪念长信图至 `shared_postcards/`、纸角永久淡雅「已破蜡火漆残印」）；
/// - `AppMotion.reduceMotionOf(context)` 下优雅淡入直接展开；
/// - 返回 `true` 表示完成破蜡启封，返回 `false` 表示点击「稍后在拾光启封」或提前退出。
Future<bool> showTimeCapsuleRevealExperience(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required TimeCapsuleEntry capsule,
  required AlbumLibraryStore libraryStore,
  bool isReplay = false,
  bool skipEnvelopeToLetter = false,
  DateTime? openedAtOverride,
  VoidCallback? onOpened,
  VoidCallback? onLater,
  MediaImportService? mediaService,
}) async {
  final reduceMotion = AppMotion.reduceMotionOf(context);
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: isReplay || skipEnvelopeToLetter,
    barrierLabel: '时光胶囊信',
    barrierColor: const Color(0x99161412),
    transitionDuration: Duration(milliseconds: reduceMotion ? 140 : 280),
    pageBuilder: (dialogCtx, _, _) {
      return _WaxEnvelopeRevealOverlay(
        theme: theme,
        capsule: capsule,
        libraryStore: libraryStore,
        isReplay: isReplay,
        skipEnvelopeToLetter: skipEnvelopeToLetter,
        openedAtOverride: openedAtOverride,
        onOpened: onOpened,
        onLater: onLater,
        mediaService: mediaService ?? MediaImportService.instance,
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      return FadeTransition(
        opacity: CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
        child: child,
      );
    },
  );
  return result == true;
}

/// 可复用的高定立体火漆印章组件（支持 4 套蜡色纹样 + 裂纹/残印态）。
class WaxSealMedallionWidget extends StatelessWidget {
  const WaxSealMedallionWidget({
    super.key,
    required this.style,
    this.size = 64,
    this.crackProgress = 0.0,
    this.brokenRemnant = false,
  });

  final WaxSealStyle style;
  final double size;
  final double crackProgress;
  final bool brokenRemnant;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _WaxSealPainter(
          style: style,
          crackProgress: crackProgress,
          brokenRemnant: brokenRemnant,
        ),
      ),
    );
  }
}

class _WaxEnvelopeRevealOverlay extends StatefulWidget {
  const _WaxEnvelopeRevealOverlay({
    required this.theme,
    required this.capsule,
    required this.libraryStore,
    required this.isReplay,
    required this.skipEnvelopeToLetter,
    required this.mediaService,
    this.openedAtOverride,
    this.onOpened,
    this.onLater,
  });

  final AdaptivePhotoTheme theme;
  final TimeCapsuleEntry capsule;
  final AlbumLibraryStore libraryStore;
  final bool isReplay;
  final bool skipEnvelopeToLetter;
  final DateTime? openedAtOverride;
  final VoidCallback? onOpened;
  final VoidCallback? onLater;
  final MediaImportService mediaService;

  @override
  State<_WaxEnvelopeRevealOverlay> createState() =>
      _WaxEnvelopeRevealOverlayState();
}

class _WaxEnvelopeRevealOverlayState extends State<_WaxEnvelopeRevealOverlay>
    with TickerProviderStateMixin {
  static const Duration _totalRevealDuration = Duration(milliseconds: 1550);

  late final AnimationController _revealCtrl;
  late final AnimationController _pulseCtrl;
  final GlobalKey _letterBoundaryKey = GlobalKey();

  bool _startedReveal = false;
  bool _showLetterCanvas = false;
  bool _hasNotifiedOpen = false;
  bool _exportingLetter = false;
  bool _importingPhotos = false;
  Timer? _secondHapticTimer;

  late final List<_WaxDebrisParticle> _particles;

  @override
  void initState() {
    super.initState();
    _revealCtrl = AnimationController(
      vsync: this,
      duration: _totalRevealDuration,
    )..addStatusListener(_onRevealStatus);
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    );

    final rng = math.Random(widget.capsule.id.hashCode ^ 0x5A17);
    _particles = List<_WaxDebrisParticle>.generate(24, (i) {
      final angle = (i / 24) * math.pi * 2 + (rng.nextDouble() - 0.5) * 0.32;
      final speed = 58.0 + rng.nextDouble() * 98.0;
      final isStardust = i % 3 == 0;
      return _WaxDebrisParticle(
        angle: angle,
        speed: speed,
        radius: isStardust ? (1.8 + rng.nextDouble() * 2.4) : (3.2 + rng.nextDouble() * 4.5),
        spin: (rng.nextDouble() - 0.5) * 7.5,
        isStardust: isStardust,
        gravity: isStardust ? 30.0 : 145.0,
      );
    }, growable: false);

    if (widget.skipEnvelopeToLetter) {
      _startedReveal = true;
      _showLetterCanvas = true;
      _revealCtrl.value = 1.0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduceMotion = AppMotion.reduceMotionOf(context);
    if (!reduceMotion && !_startedReveal && !_pulseCtrl.isAnimating) {
      _pulseCtrl.repeat(reverse: true);
    } else if (reduceMotion && _pulseCtrl.isAnimating) {
      _pulseCtrl.stop();
    }
  }

  @override
  void dispose() {
    _secondHapticTimer?.cancel();
    _revealCtrl.removeStatusListener(_onRevealStatus);
    _revealCtrl.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  void _onRevealStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _showLetterCanvas = true);
      _notifyOpenedOnce();
    }
  }

  void _notifyOpenedOnce() {
    if (_hasNotifiedOpen) return;
    _hasNotifiedOpen = true;
    widget.onOpened?.call();
  }

  void _triggerUnseal() {
    if (_startedReveal) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() => _startedReveal = true);
    _pulseCtrl.stop();

    // 阶段 1：双段触感 + 脆裂轻音
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    _secondHapticTimer?.cancel();
    _secondHapticTimer = Timer(const Duration(milliseconds: 150), () {
      unawaited(HapticsService.instance.trigger(HapticCue.polaroidDrop));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.sparkle));
    });

    if (reduceMotion) {
      _revealCtrl.value = 1.0;
      setState(() => _showLetterCanvas = true);
      _notifyOpenedOnce();
      return;
    }

    _revealCtrl.forward(from: 0.0);
  }

  void _replayAnimation() {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() {
      _showLetterCanvas = false;
      _startedReveal = true;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    if (reduceMotion) {
      _revealCtrl.value = 1.0;
      setState(() => _showLetterCanvas = true);
      return;
    }
    _revealCtrl.forward(from: 0.0);
  }

  List<String> get _safePhotoPaths {
    return widget.capsule.attachedPhotoPaths
        .where((p) {
          final lower = p.trim().replaceAll('\\', '/').toLowerCase();
          return lower.isNotEmpty &&
              !lower.contains('/private_vault/') &&
              !lower.contains('/vault_media/') &&
              !lower.contains('/vault_thumbs/') &&
              !lower.endsWith('.wyv');
        })
        .toList(growable: false);
  }

  Future<void> _saveAttachedPhotosToPublicAlbum() async {
    if (_importingPhotos) return;
    final paths = _safePhotoPaths;
    if (paths.isEmpty) return;
    setState(() => _importingPhotos = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      final store = widget.libraryStore;
      AlbumModel targetAlbum;
      final existingCapsuleAlbum = store.albums
          .where((a) => a.title == '时光胶囊珍藏')
          .firstOrNull;
      if (existingCapsuleAlbum != null) {
        targetAlbum = existingCapsuleAlbum;
      } else if (store.albums.isNotEmpty) {
        targetAlbum = store.albums.first;
      } else {
        targetAlbum = store.createAlbum(
          title: '时光胶囊珍藏',
          subtitle: '来自跨越时光的信笺附图',
          category: '纪念日',
        );
      }

      final existingPaths = store
          .allPhotoEntries()
          .map((e) => e.photo.assetPath)
          .toSet();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final dotDate = TimeCapsuleEntry.formatDotDate(
        widget.capsule.openedAtMs ?? nowMs,
      );
      final toAdd = <PhotoItem>[];
      for (var i = 0; i < paths.length; i++) {
        final p = paths[i];
        if (existingPaths.contains(p)) continue;
        toAdd.add(
          PhotoItem(
            id: 'capsule_photo_${nowMs}_$i',
            assetPath: p,
            timeLabel: '12:00',
            dateLabel: dotDate,
            caption: '摘自时光胶囊《${widget.capsule.title}》',
            aspectHint: 'portrait',
            createdAtMs: nowMs + i,
          ),
        );
      }

      if (toAdd.isEmpty) {
        if (mounted) {
          GlassToast.show(
            context,
            '信中附图已在你的公开相册里啦',
            theme: widget.theme,
            icon: Icons.check_circle_outline_rounded,
          );
        }
        return;
      }

      store.addPhotoItemsToAlbum(targetAlbum.albumId, toAdd);
      if (mounted) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已将 ${toAdd.length} 张附图收录进「${targetAlbum.title}」',
          theme: widget.theme,
          icon: Icons.photo_library_outlined,
        );
      }
    } finally {
      if (mounted) setState(() => _importingPhotos = false);
    }
  }

  Future<String?> _renderLongLetterToTempPng() async {
    final boundary =
        _letterBoundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null) return null;
    if (boundary.debugNeedsPaint) {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return null;
    }

    final size = boundary.size;
    final maxSide = math.max(size.width, size.height).clamp(1.0, 4000.0);
    final double pixelRatio = (2200.0 / maxSide).clamp(1.5, 2.5);
    final ui.Image image = await boundary.toImage(pixelRatio: pixelRatio);
    Uint8List? bytes;
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      bytes = data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
    if (bytes == null || bytes.isEmpty) return null;

    final dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}shared_postcards',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(
      '${dir.path}${Platform.pathSeparator}withyou_capsule_letter_$ts.png',
    );
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
  }

  Future<void> _exportLongLetter({required bool share}) async {
    if (_exportingLetter) return;
    setState(() => _exportingLetter = true);
    String? tempPath;
    try {
      V3HapticsBridge.trigger('light_tap');
      tempPath = await _renderLongLetterToTempPng();
      if (!mounted) return;
      if (tempPath == null || tempPath.isEmpty) {
        GlassToast.show(
          context,
          '生成纪念长信图失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }
      final fileName =
          'withyou_capsule_letter_${DateTime.now().millisecondsSinceEpoch}.png';
      final res = share
          ? await widget.mediaService.shareFile(
              tempPath,
              mimeType: 'image/png',
              fileName: fileName,
              text: '与你同框 · 时光胶囊《${widget.capsule.title}》',
            )
          : await widget.mediaService.saveFileToGallery(
              tempPath,
              displayName: fileName,
              mimeType: 'image/png',
            );
      if (!mounted) return;
      if (res.ok) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          share ? '已调起系统分享' : '纪念长信图已保存至 ${res.label ?? '系统相册'}',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      } else {
        GlassToast.show(
          context,
          share ? '打开分享失败，请重试' : '保存长信图失败，请检查权限',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '导出长信图异常，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (!share && tempPath != null) {
        try {
          final file = File(tempPath);
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
      if (mounted) setState(() => _exportingLetter = false);
    }
  }

  void _openFullImagePreview(String path) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    showDialog<void>(
      context: context,
      barrierColor: const Color(0xD80E0D0C),
      builder: (dCtx) {
        return GestureDetector(
          onTap: () => Navigator.of(dCtx).pop(),
          child: Scaffold(
            backgroundColor: Colors.transparent,
            body: SafeArea(
              child: Stack(
                children: <Widget>[
                  Center(
                    child: InteractiveViewer(
                      minScale: 1.0,
                      maxScale: 3.5,
                      child: Image(
                        image: PhotoImageProviders.stillForTier(
                          path,
                          tier: PhotoDecodeTier.fullZoomable,
                          logicalScreenWidth: screenWidth,
                          devicePixelRatio: dpr,
                        ),
                        fit: BoxFit.contain,
                        errorBuilder: (_, _, _) => const Icon(
                          Icons.broken_image_outlined,
                          color: Colors.white54,
                          size: 40,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 12,
                    right: 16,
                    child: GestureDetector(
                      onTap: () => Navigator.of(dCtx).pop(),
                      child: Container(
                        width: 36,
                        height: 36,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: Color(0x881C1917),
                        ),
                        child: const Icon(
                          Icons.close_rounded,
                          color: Colors.white,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final media = MediaQuery.of(context);
    final screenWidth = media.size.width;
    final compact = screenWidth <= 345;

    return Scaffold(
      key: const Key('wax_envelope_reveal_dialog'),
      backgroundColor: Colors.transparent,
      body: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (!reduceMotion)
            BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
              child: const SizedBox.expand(),
            ),
          SafeArea(
            child: AnimatedSwitcher(
              duration: Duration(milliseconds: reduceMotion ? 160 : 320),
              switchInCurve: Curves.easeOutCubic,
              switchOutCurve: Curves.easeInCubic,
              child: _showLetterCanvas
                  ? _buildReadingCanvas(theme, compact)
                  : _buildEnvelopeStage(theme, compact),
            ),
          ),
          // 未破蜡态右下角「稍后在拾光启封」不挡路
          if (!_startedReveal && !widget.skipEnvelopeToLetter)
            Positioned(
              right: 16,
              bottom: media.padding.bottom + 18,
              child: SpringPressable(
                key: const Key('wax_envelope_later_btn'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  widget.onLater?.call();
                  Navigator.of(context).pop(false);
                },
                borderRadius: 999,
                rippleColor: Colors.white,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: const Color(0x881F1D1B),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.22),
                      width: 0.6,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: Colors.white.withValues(alpha: 0.85),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        widget.isReplay ? '关闭' : '稍后在拾光启封',
                        style: ThemeTypography.metaStyle(
                          color: Colors.white.withValues(alpha: 0.92),
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 阶段 0–3：立体火漆信封 + 450ms 破蜡裂纹与粒子迸散 + 450–950ms 3D 掀封口 + 950–1550ms 信纸拍立得抽出
  Widget _buildEnvelopeStage(AdaptivePhotoTheme theme, bool compact) {
    final style = widget.capsule.sealStyle;
    final media = MediaQuery.of(context);
    final envWidth = (media.size.width - (compact ? 36.0 : 56.0)).clamp(
      260.0,
      360.0,
    );
    final envHeight = envWidth * 0.66;
    final daysSpanned = widget.capsule.daysSpannedAt();
    final safePhotos = _safePhotoPaths;

    return Center(
      key: const ValueKey<String>('envelope_stage'),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 72),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // 顶部胶囊信提示头
            AnimatedOpacity(
              duration: const Duration(milliseconds: 240),
              opacity: _startedReveal ? 0.0 : 1.0,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 4.5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: Colors.white.withValues(alpha: 0.14),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.24),
                        width: 0.6,
                      ),
                    ),
                    child: Text(
                      widget.isReplay
                          ? '重播火漆开封仪式'
                          : (widget.capsule.isFromPartner
                                ? '来自 TA 的时光胶囊信 · 跨越 $daysSpanned 天'
                                : '时光胶囊信已到期 · 跨越 $daysSpanned 天'),
                      style: ThemeTypography.metaStyle(
                        color: Colors.white.withValues(alpha: 0.94),
                        fontSize: 11.4,
                        fontWeight: FontWeight.w500,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    widget.capsule.title,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: compact ? 20 : 23,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '封存于 ${TimeCapsuleEntry.formatDotDate(widget.capsule.createdAtMs)}'
                    '${widget.capsule.linkedAnniversaryTitle != null ? ' · ${widget.capsule.linkedAnniversaryTitle}' : ''}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: Colors.white.withValues(alpha: 0.72),
                      fontSize: 11.6,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 26),

            // 实体 3D 信封舞台
            AnimatedBuilder(
              animation: Listenable.merge(<Listenable>[_revealCtrl, _pulseCtrl]),
              builder: (context, _) {
                final t = _revealCtrl.value; // 0..1 对应 0..1550ms
                // 阶段 1: 0–450ms -> 0.0..0.2903
                final crackT = (t / 0.2903).clamp(0.0, 1.0);
                // 阶段 2: 450–950ms -> 0.2903..0.6129
                final flapRaw = ((t - 0.2903) / 0.3226).clamp(0.0, 1.0);
                final flapT = Curves.easeInOutCubic.transform(flapRaw);
                // 阶段 3: 950–1550ms -> 0.6129..1.0
                final pullRaw = ((t - 0.6129) / 0.3871).clamp(0.0, 1.0);
                final pullT = Curves.easeOutCubic.transform(pullRaw);

                // 信封在阶段 3 轻缓下沉并淡出
                final envelopeSinkY = pullT * 52.0;
                final envelopeOpacity = (1.0 - pullT * 0.85).clamp(0.0, 1.0);
                // 信封封口旋转角度 0° -> -175°
                final flapAngleRad = -flapT * (175.0 * math.pi / 180.0);
                final flapFlippedPast90 = flapT > 0.5;
                // 呼吸泛光
                final pulse = _startedReveal ? 0.0 : _pulseCtrl.value;
                // 阶段 1 火漆微震
                final sealShake = crackT > 0.0 && crackT < 0.85
                    ? math.sin(crackT * math.pi * 8) * (1.0 - crackT) * 2.4
                    : 0.0;
                // 阶段 3 折纸与拍立得上滑抽出
                final letterRiseY = -pullT * (envHeight * 0.68);
                final letterOpacity = flapT > 0.4
                    ? ((flapT - 0.4) / 0.6).clamp(0.0, 1.0)
                    : 0.0;

                return SizedBox(
                  width: envWidth + 32,
                  height: envHeight + 110,
                  child: Stack(
                    alignment: Alignment.center,
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      // 信封本体（后层 + 内衬 + 信纸抽出 + 前三角口袋）
                      Transform.translate(
                        offset: Offset(0, envelopeSinkY + 12),
                        child: Opacity(
                          opacity: envelopeOpacity,
                          child: SizedBox(
                            width: envWidth,
                            height: envHeight,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: <Widget>[
                                // 1) 信封背板与柔和阴影
                                Positioned.fill(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(14),
                                      color: style.linerColor,
                                      boxShadow: <BoxShadow>[
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: 0.34,
                                          ),
                                          blurRadius: 28,
                                          offset: const Offset(0, 14),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),

                                // 2) 翻过 90° 后的顶部三角盖（位于信纸背后）
                                if (flapFlippedPast90)
                                  Positioned(
                                    top: 0,
                                    left: 0,
                                    right: 0,
                                    height: envHeight * 0.56,
                                    child: _build3DFlap(
                                      width: envWidth,
                                      height: envHeight * 0.56,
                                      angleRad: flapAngleRad,
                                      flapT: flapT,
                                      style: style,
                                      showingInnerLiner: true,
                                    ),
                                  ),

                                // 3) 阶段 3 抽出的高定折纸与拍立得附图卡
                                Positioned(
                                  left: 14,
                                  right: 14,
                                  top: 10,
                                  bottom: 12,
                                  child: Transform.translate(
                                    offset: Offset(0, letterRiseY),
                                    child: Transform.scale(
                                      scale: 0.94 + 0.08 * pullT,
                                      child: Opacity(
                                        opacity: letterOpacity,
                                        child: _buildSlidingPaperPreview(
                                          theme: theme,
                                          style: style,
                                          firstPhotoPath: safePhotos.firstOrNull,
                                          pullT: pullT,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // 4) 信封前侧左右与底部折翼口袋
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: CustomPaint(
                                      painter: _EnvelopeFrontPocketPainter(
                                        paperColor: style.envelopeTint,
                                        borderColor: style.waxShadow.withValues(
                                          alpha: 0.16,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),

                                // 5) 未翻过 90° 的顶部三角封口盖（位于最前层）
                                if (!flapFlippedPast90)
                                  Positioned(
                                    top: 0,
                                    left: 0,
                                    right: 0,
                                    height: envHeight * 0.56,
                                    child: _build3DFlap(
                                      width: envWidth,
                                      height: envHeight * 0.56,
                                      angleRad: flapAngleRad,
                                      flapT: flapT,
                                      style: style,
                                      showingInnerLiner: false,
                                    ),
                                  ),

                                // 6) 中央立体火漆印章（点击破蜡触发）
                                if (flapT < 0.25)
                                  Positioned(
                                    left: (envWidth - 76) / 2 + sealShake,
                                    top: envHeight * 0.52 - 38,
                                    child: Opacity(
                                      opacity: (1.0 - flapT * 4.0).clamp(
                                        0.0,
                                        1.0,
                                      ),
                                      child: GestureDetector(
                                        key: const Key(
                                          'wax_envelope_seal_tap_target',
                                        ),
                                        onTap: _triggerUnseal,
                                        child: Stack(
                                          alignment: Alignment.center,
                                          children: <Widget>[
                                            if (!_startedReveal)
                                              Container(
                                                width: 76 + pulse * 14,
                                                height: 76 + pulse * 14,
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: style.waxHighlight
                                                      .withValues(
                                                        alpha:
                                                            0.14 + pulse * 0.16,
                                                      ),
                                                ),
                                              ),
                                            WaxSealMedallionWidget(
                                              style: style,
                                              size: 72,
                                              crackProgress: crackT,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),

                                // 7) 阶段 1 立体蜡屑与星尘迸散粒子层
                                if (crackT > 0.04 && pullT < 0.5)
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: CustomPaint(
                                        painter: _WaxDebrisParticlePainter(
                                          particles: _particles,
                                          origin: Offset(
                                            envWidth / 2,
                                            envHeight * 0.52,
                                          ),
                                          progress:
                                              ((t - 0.02) / 0.55).clamp(
                                                0.0,
                                                1.0,
                                              ),
                                          waxColor: style.waxColor,
                                          highlightColor: style.waxHighlight,
                                          emblemColor: style.emblemColor,
                                        ),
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
                );
              },
            ),
            const SizedBox(height: 14),

            // 底部破蜡行动提示
            AnimatedOpacity(
              duration: const Duration(milliseconds: 220),
              opacity: _startedReveal ? 0.0 : 1.0,
              child: SpringPressable(
                key: const Key('wax_envelope_break_btn'),
                onTap: _triggerUnseal,
                borderRadius: 999,
                rippleColor: style.waxHighlight,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: style.waxColor,
                    border: Border.all(
                      color: style.waxHighlight.withValues(alpha: 0.6),
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.auto_awesome_rounded,
                        size: 15,
                        color: style.emblemColor,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '轻触火漆 · 破蜡启封',
                        style: ThemeTypography.bodyStyle(
                          color: style.emblemColor,
                          fontSize: 13.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _build3DFlap({
    required double width,
    required double height,
    required double angleRad,
    required double flapT,
    required WaxSealStyle style,
    required bool showingInnerLiner,
  }) {
    final matrix = Matrix4.identity()
      ..setEntry(3, 2, 0.0018)
      ..rotateX(angleRad);
    return Transform(
      alignment: Alignment.topCenter,
      transform: matrix,
      child: CustomPaint(
        size: Size(width, height),
        painter: _EnvelopeTopFlapPainter(
          paperColor: showingInnerLiner ? style.linerColor : style.envelopeTint,
          sheenProgress: flapT,
          isInner: showingInnerLiner,
          borderColor: style.waxShadow.withValues(alpha: 0.18),
        ),
      ),
    );
  }

  Widget _buildSlidingPaperPreview({
    required AdaptivePhotoTheme theme,
    required WaxSealStyle style,
    required String? firstPhotoPath,
    required double pullT,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.14),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                widget.capsule.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.albumTitleStyle.copyWith(
                  fontSize: 15,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.capsule.body,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyStyle.copyWith(
                  fontSize: 11.8,
                  color: theme.textSecondary,
                  height: 1.45,
                ),
              ),
            ],
          ),
          if (firstPhotoPath != null)
            Positioned(
              right: -4,
              top: -10 - pullT * 6,
              child: Transform.rotate(
                angle: 0.08,
                child: Container(
                  width: 58,
                  height: 68,
                  padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(4),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.16),
                        blurRadius: 8,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  child: Image(
                    image: PhotoImageProviders.stillForTier(
                      firstPhotoPath,
                      tier: PhotoDecodeTier.microGrid,
                      logicalScreenWidth: screenWidth * 0.2,
                      devicePixelRatio: dpr,
                    ),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) =>
                        ColoredBox(color: style.linerColor),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 阶段 4（1550ms+）：高定阅读画布（信头日期与跨越天数 + 实体相纸附图 + 纸角永久淡雅已破蜡火漆残印 + 导出长信图）
  Widget _buildReadingCanvas(AdaptivePhotoTheme theme, bool compact) {
    final capsule = widget.capsule;
    final style = capsule.sealStyle;
    final safePhotos = _safePhotoPaths;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final openedMs = capsule.openedAtMs ??
        (widget.openedAtOverride ?? DateTime.now()).millisecondsSinceEpoch;
    final createdDot = TimeCapsuleEntry.formatDotDate(capsule.createdAtMs);
    final openedDot = TimeCapsuleEntry.formatDotDate(openedMs);
    final daysSpanned = capsule.daysSpannedAt(
      DateTime.fromMillisecondsSinceEpoch(openedMs),
    );

    return Column(
      key: const Key('time_capsule_reading_canvas'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 顶栏工具条：重播 4 阶动效 + 关闭
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: Row(
            children: <Widget>[
              SpringPressable(
                key: const Key('capsule_reading_replay_btn'),
                onTap: _replayAnimation,
                borderRadius: 999,
                rippleColor: Colors.white,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: const Color(0x881F1D1B),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.22),
                      width: 0.6,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.replay_rounded,
                        size: 14,
                        color: Colors.white.withValues(alpha: 0.9),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '重播开封',
                        style: ThemeTypography.metaStyle(
                          color: Colors.white.withValues(alpha: 0.92),
                          fontSize: 11.6,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const Spacer(),
              SpringPressable(
                key: const Key('capsule_reading_close_btn'),
                onTap: () => Navigator.of(context).pop(true),
                borderRadius: 999,
                rippleColor: Colors.white,
                child: Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0x881F1D1B),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.22),
                      width: 0.6,
                    ),
                  ),
                  child: const Icon(
                    Icons.close_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),

        // 可滚动高定信纸（同时包裹 RepaintBoundary 用于导出纪念长信图）
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: RepaintBoundary(
              key: _letterBoundaryKey,
              child: Container(
                padding: EdgeInsets.fromLTRB(
                  compact ? 18 : 22,
                  20,
                  compact ? 18 : 22,
                  22,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(22),
                  color: theme.paperFrameBg,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Stack(
                  children: <Widget>[
                    // 右下角永久淡雅「已破蜡火漆残印」
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Opacity(
                        opacity: 0.24,
                        child: WaxSealMedallionWidget(
                          key: const Key('capsule_broken_wax_remnant'),
                          style: style,
                          size: 56,
                          brokenRemnant: true,
                        ),
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        // 信头元数据：封存于 · 启封于 · 跨越 N 天
                        Text(
                          '封存于 $createdDot · 启封于 $openedDot · 跨越 $daysSpanned 天',
                          key: const Key('capsule_letter_header_meta'),
                          style: ThemeTypography.metaStyle(
                            color: theme.accent,
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: <Widget>[
                            if (capsule.linkedAnniversaryTitle != null)
                              _buildMetaBadge(
                                theme,
                                '关联纪念日 · ${capsule.linkedAnniversaryTitle}',
                              ),
                            if (capsule.isFromPartner)
                              _buildMetaBadge(theme, '来自 TA 的火漆信'),
                            if (capsule.isOpenedEarly)
                              _buildMetaBadge(
                                theme,
                                '已刻录 · 提前启封印记',
                                isAccent: true,
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          capsule.title,
                          style: AppTheme.albumTitleStyle.copyWith(
                            fontSize: compact ? 20 : 23,
                            color: theme.textPrimary,
                            height: 1.3,
                          ),
                        ),
                        const SizedBox(height: 12),
                        Divider(height: 1, color: theme.dividerColor),
                        const SizedBox(height: 14),
                        Text(
                          capsule.body.trim().isNotEmpty
                              ? capsule.body.trim()
                              : '这封跨越时光的信没有多言，只想提醒你：当时按下火漆的那一刻，心里装满了对我们的笃定与偏爱。',
                          style: AppTheme.bodyStyle.copyWith(
                            color: theme.textPrimary,
                            fontSize: 14.8,
                            height: 1.75,
                          ),
                        ),
                        if (safePhotos.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 18),
                          Text(
                            '随信装裱的实体相纸（轻点看大图）',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.2,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: List<Widget>.generate(safePhotos.length, (
                              idx,
                            ) {
                              final p = safePhotos[idx];
                              final tileW = safePhotos.length == 1
                                  ? (screenWidth - 90).clamp(160.0, 260.0)
                                  : ((screenWidth - 102) / 2).clamp(
                                      100.0,
                                      150.0,
                                    );
                              return GestureDetector(
                                key: ValueKey<String>(
                                  'capsule_letter_photo_$idx',
                                ),
                                onTap: () => _openFullImagePreview(p),
                                child: Container(
                                  width: tileW,
                                  padding: const EdgeInsets.fromLTRB(
                                    6,
                                    6,
                                    6,
                                    16,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.cardSurfaceBg,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: AspectRatio(
                                    aspectRatio: 4 / 3,
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(4),
                                      child: Image(
                                        image: PhotoImageProviders.stillForTier(
                                          p,
                                          tier: PhotoDecodeTier.editorialCard,
                                          logicalScreenWidth: tileW,
                                          devicePixelRatio: dpr,
                                        ),
                                        fit: BoxFit.cover,
                                        gaplessPlayback: true,
                                        errorBuilder: (_, _, _) => ColoredBox(
                                          color: theme.surfaceSecondary,
                                          child: Icon(
                                            Icons.photo_outlined,
                                            color: theme.textSecondary,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            }),
                          ),
                        ],
                        const SizedBox(height: 22),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    capsule.senderLabel.isNotEmpty
                                        ? '署名 · ${capsule.senderLabel}'
                                        : '署名 · ${widget.libraryStore.coupleLabel}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textPrimary,
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '与你同框 · ${style.label}火漆珍藏',
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textSecondary,
                                      fontSize: 10.8,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 58),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),

        // 底栏操作：收录附图 / 导出纪念长信图 / 分享
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: <Widget>[
              if (safePhotos.isNotEmpty)
                SpringPressable(
                  key: const Key('capsule_save_photos_to_album_btn'),
                  onTap: _importingPhotos
                      ? null
                      : _saveAttachedPhotosToPublicAlbum,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.paperFrameBg,
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.photo_library_outlined,
                          size: 14,
                          color: theme.accent,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _importingPhotos ? '收录中…' : '收录附图进相册',
                          style: ThemeTypography.metaStyle(
                            color: theme.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              SpringPressable(
                key: const Key('capsule_export_long_letter_btn'),
                onTap: _exportingLetter
                    ? null
                    : () => _exportLongLetter(share: false),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.controlActiveBg,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.download_outlined,
                        size: 14,
                        color: theme.controlActiveFg,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        _exportingLetter ? '生成中…' : '导出纪念长信图',
                        style: ThemeTypography.metaStyle(
                          color: theme.controlActiveFg,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SpringPressable(
                key: const Key('capsule_share_long_letter_btn'),
                onTap: _exportingLetter
                    ? null
                    : () => _exportLongLetter(share: true),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.paperFrameBg,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.ios_share_rounded,
                        size: 14,
                        color: theme.accent,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '分享长信',
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMetaBadge(
    AdaptivePhotoTheme theme,
    String text, {
    bool isAccent = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: isAccent
            ? theme.accent.withValues(alpha: theme.isLight ? 0.12 : 0.22)
            : theme.surfaceSecondary,
        border: Border.all(
          color: isAccent
              ? theme.accent.withValues(alpha: 0.36)
              : theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Text(
        text,
        style: ThemeTypography.metaStyle(
          color: isAccent ? theme.accent : theme.textSecondary,
          fontSize: 10.6,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _WaxDebrisParticle {
  const _WaxDebrisParticle({
    required this.angle,
    required this.speed,
    required this.radius,
    required this.spin,
    required this.isStardust,
    required this.gravity,
  });

  final double angle;
  final double speed;
  final double radius;
  final double spin;
  final bool isStardust;
  final double gravity;
}

class _WaxDebrisParticlePainter extends CustomPainter {
  const _WaxDebrisParticlePainter({
    required this.particles,
    required this.origin,
    required this.progress,
    required this.waxColor,
    required this.highlightColor,
    required this.emblemColor,
  });

  final List<_WaxDebrisParticle> particles;
  final Offset origin;
  final double progress;
  final Color waxColor;
  final Color highlightColor;
  final Color emblemColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.0 || progress >= 1.0) return;
    final fade = (1.0 - Curves.easeIn.transform(progress)).clamp(0.0, 1.0);
    final t = Curves.easeOutCubic.transform(progress);

    for (final p in particles) {
      final dx = math.cos(p.angle) * p.speed * t;
      final dy = math.sin(p.angle) * p.speed * t + 0.5 * p.gravity * t * t;
      final center = origin + Offset(dx, dy);

      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(p.spin * t);
      if (p.isStardust) {
        final paint = Paint()
          ..color = emblemColor.withValues(alpha: fade * 0.92);
        canvas.drawCircle(Offset.zero, p.radius * (1.0 - 0.3 * t), paint);
      } else {
        final paint = Paint()
          ..color = Color.lerp(waxColor, highlightColor, 0.35)!.withValues(
            alpha: fade,
          );
        final r = p.radius;
        final path = Path()
          ..moveTo(-r, -r * 0.5)
          ..lineTo(r * 0.8, -r * 0.9)
          ..lineTo(r, r * 0.6)
          ..lineTo(-r * 0.6, r * 0.8)
          ..close();
        canvas.drawPath(path, paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _WaxDebrisParticlePainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.origin != origin;
  }
}

class _EnvelopeFrontPocketPainter extends CustomPainter {
  const _EnvelopeFrontPocketPainter({
    required this.paperColor,
    required this.borderColor,
  });

  final Color paperColor;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(14),
    );
    canvas.save();
    canvas.clipRRect(rrect);

    // 左右折翼
    final sideColor = Color.lerp(paperColor, Colors.black, 0.03)!;
    final sidePaint = Paint()..color = sideColor;
    final leftFlap = Path()
      ..moveTo(0, 0)
      ..lineTo(w * 0.52, h * 0.52)
      ..lineTo(0, h)
      ..close();
    final rightFlap = Path()
      ..moveTo(w, 0)
      ..lineTo(w * 0.48, h * 0.52)
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(leftFlap, sidePaint);
    canvas.drawPath(rightFlap, sidePaint);

    // 底部大三角折翼
    final bottomFlap = Path()
      ..moveTo(0, h)
      ..lineTo(w * 0.5, h * 0.45)
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(bottomFlap, Paint()..color = paperColor);

    // 极细腻折痕线
    final creasePaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.8;
    canvas.drawLine(Offset(0, h), Offset(w * 0.5, h * 0.45), creasePaint);
    canvas.drawLine(Offset(w, h), Offset(w * 0.5, h * 0.45), creasePaint);
    canvas.restore();

    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
  }

  @override
  bool shouldRepaint(covariant _EnvelopeFrontPocketPainter oldDelegate) {
    return oldDelegate.paperColor != paperColor ||
        oldDelegate.borderColor != borderColor;
  }
}

class _EnvelopeTopFlapPainter extends CustomPainter {
  const _EnvelopeTopFlapPainter({
    required this.paperColor,
    required this.sheenProgress,
    required this.isInner,
    required this.borderColor,
  });

  final Color paperColor;
  final double sheenProgress;
  final bool isInner;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final path = Path()
      ..moveTo(0, 12)
      ..quadraticBezierTo(0, 0, 12, 0)
      ..lineTo(w - 12, 0)
      ..quadraticBezierTo(w, 0, w, 12)
      ..lineTo(w * 0.53, h * 0.94)
      ..quadraticBezierTo(w * 0.5, h, w * 0.47, h * 0.94)
      ..close();

    // 柔和投影
    if (!isInner) {
      canvas.drawShadow(path, Colors.black.withValues(alpha: 0.25), 8, false);
    }

    final basePaint = Paint()..color = paperColor;
    canvas.drawPath(path, basePaint);

    // 纸面折痕动态高光
    if (sheenProgress > 0.02 && sheenProgress < 0.98) {
      final sheenAlpha = math.sin(sheenProgress * math.pi) * 0.22;
      final sheenPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.white.withValues(alpha: sheenAlpha),
            Colors.transparent,
            Colors.black.withValues(alpha: sheenAlpha * 0.4),
          ],
        ).createShader(Offset.zero & size);
      canvas.drawPath(path, sheenPaint);
    }

    canvas.drawPath(
      path,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );
  }

  @override
  bool shouldRepaint(covariant _EnvelopeTopFlapPainter oldDelegate) {
    return oldDelegate.sheenProgress != sheenProgress ||
        oldDelegate.isInner != isInner ||
        oldDelegate.paperColor != paperColor;
  }
}

class _WaxSealPainter extends CustomPainter {
  const _WaxSealPainter({
    required this.style,
    required this.crackProgress,
    required this.brokenRemnant,
  });

  final WaxSealStyle style;
  final double crackProgress;
  final bool brokenRemnant;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.46;

    // 蜡滴不规则边缘路径
    final waxPath = Path();
    const lobes = 14;
    for (var i = 0; i <= lobes; i++) {
      final theta = (i / lobes) * math.pi * 2;
      final wobble = 1.0 + 0.055 * math.sin(theta * 5 + 0.4) + 0.03 * math.cos(theta * 3);
      final r = radius * wobble;
      final pt = Offset(
        center.dx + math.cos(theta) * r,
        center.dy + math.sin(theta) * r,
      );
      if (i == 0) {
        waxPath.moveTo(pt.dx, pt.dy);
      } else {
        waxPath.lineTo(pt.dx, pt.dy);
      }
    }
    waxPath.close();

    // 残印模式裁去一角
    if (brokenRemnant) {
      canvas.save();
      final clip = Path()
        ..addRect(Offset.zero & size)
        ..addOval(
          Rect.fromCircle(
            center: center + Offset(radius * 0.55, -radius * 0.45),
            radius: radius * 0.52,
          ),
        );
      clip.fillType = PathFillType.evenOdd;
      canvas.clipPath(clip);
    }

    // 阴影与径向蜡体高光
    canvas.drawShadow(waxPath, style.waxShadow.withValues(alpha: 0.55), 5, false);
    final bodyPaint = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.35, -0.35),
        radius: 0.95,
        colors: <Color>[
          style.waxHighlight,
          style.waxColor,
          style.waxShadow,
        ],
        stops: const <double>[0.0, 0.58, 1.0],
      ).createShader(Rect.fromCircle(center: center, radius: radius * 1.1));
    canvas.drawPath(waxPath, bodyPaint);

    // 内圈浮雕凹槽
    final ringRadius = radius * 0.72;
    canvas.drawCircle(
      center,
      ringRadius,
      Paint()
        ..color = style.waxShadow.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    canvas.drawCircle(
      center,
      ringRadius - 1.2,
      Paint()
        ..color = style.waxHighlight.withValues(alpha: 0.5)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // 4 种专属纹样浮雕
    _drawEmblem(canvas, center, radius * 0.40);

    // 裂纹蔓延（破蜡或残印）
    final effectiveCrack = brokenRemnant ? 0.85 : crackProgress;
    if (effectiveCrack > 0.02) {
      final crackPaint = Paint()
        ..color = style.waxShadow.withValues(alpha: 0.88)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round;
      final glowPaint = Paint()
        ..color = style.emblemColor.withValues(alpha: 0.55 * effectiveCrack)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8;

      final branches = <List<Offset>>[
        <Offset>[
          center,
          center + Offset(-radius * 0.25, -radius * 0.35),
          center + Offset(-radius * 0.72, -radius * 0.52),
        ],
        <Offset>[
          center,
          center + Offset(radius * 0.32, -radius * 0.14),
          center + Offset(radius * 0.78, -radius * 0.26),
        ],
        <Offset>[
          center,
          center + Offset(radius * 0.16, radius * 0.38),
          center + Offset(radius * 0.42, radius * 0.82),
        ],
        <Offset>[
          center,
          center + Offset(-radius * 0.34, radius * 0.24),
          center + Offset(-radius * 0.74, radius * 0.44),
        ],
      ];

      for (final pts in branches) {
        final p1 = Offset.lerp(pts[0], pts[1], (effectiveCrack * 2).clamp(0.0, 1.0))!;
        final p2 = Offset.lerp(
          pts[1],
          pts[2],
          ((effectiveCrack - 0.4) / 0.6).clamp(0.0, 1.0),
        )!;
        final crackPath = Path()
          ..moveTo(pts[0].dx, pts[0].dy)
          ..lineTo(p1.dx, p1.dy);
        if (effectiveCrack > 0.4) {
          crackPath.lineTo(p2.dx, p2.dy);
        }
        canvas.drawPath(crackPath, crackPaint);
        canvas.drawPath(crackPath, glowPaint);
      }
    }

    if (brokenRemnant) {
      canvas.restore();
    }
  }

  void _drawEmblem(Canvas canvas, Offset c, double r) {
    final stroke = Paint()
      ..color = style.emblemColor.withValues(alpha: 0.88)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (style) {
      case WaxSealStyle.amberHearts:
        // 双心交叠
        _drawMiniHeart(canvas, c + Offset(-r * 0.22, 0), r * 0.56, stroke);
        _drawMiniHeart(canvas, c + Offset(r * 0.24, 0), r * 0.56, stroke);
      case WaxSealStyle.crimsonSea:
        // 山海潮汐
        final mountain = Path()
          ..moveTo(c.dx - r * 0.85, c.dy + r * 0.2)
          ..lineTo(c.dx - r * 0.2, c.dy - r * 0.58)
          ..lineTo(c.dx + r * 0.22, c.dy + r * 0.02)
          ..lineTo(c.dx + r * 0.52, c.dy - r * 0.35)
          ..lineTo(c.dx + r * 0.85, c.dy + r * 0.2);
        canvas.drawPath(mountain, stroke);
        final wave = Path()
          ..moveTo(c.dx - r * 0.78, c.dy + r * 0.52)
          ..quadraticBezierTo(
            c.dx - r * 0.3,
            c.dy + r * 0.28,
            c.dx,
            c.dy + r * 0.52,
          )
          ..quadraticBezierTo(
            c.dx + r * 0.35,
            c.dy + r * 0.74,
            c.dx + r * 0.78,
            c.dy + r * 0.52,
          );
        canvas.drawPath(wave, stroke);
      case WaxSealStyle.pineStar:
        // 弯月繁星
        final moon = Path()
          ..moveTo(c.dx + r * 0.15, c.dy - r * 0.65)
          ..arcToPoint(
            Offset(c.dx + r * 0.15, c.dy + r * 0.65),
            radius: Radius.circular(r * 0.68),
            clockwise: false,
          )
          ..arcToPoint(
            Offset(c.dx + r * 0.15, c.dy - r * 0.65),
            radius: Radius.circular(r * 0.52),
            clockwise: true,
          );
        canvas.drawPath(moon, stroke);
        final starC = c + Offset(r * 0.36, -r * 0.18);
        canvas.drawLine(
          starC + Offset(0, -r * 0.24),
          starC + Offset(0, r * 0.24),
          stroke,
        );
        canvas.drawLine(
          starC + Offset(-r * 0.24, 0),
          starC + Offset(r * 0.24, 0),
          stroke,
        );
      case WaxSealStyle.terracottaFrame:
        // 双人取景框
        final rect = Rect.fromCenter(center: c, width: r * 1.4, height: r * 1.15);
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(3)),
          stroke,
        );
        canvas.drawCircle(c + Offset(-r * 0.22, -r * 0.1), r * 0.16, stroke);
        canvas.drawCircle(c + Offset(r * 0.22, -r * 0.1), r * 0.16, stroke);
        canvas.drawArc(
          Rect.fromCenter(
            center: c + Offset(0, r * 0.35),
            width: r * 0.82,
            height: r * 0.36,
          ),
          math.pi,
          math.pi,
          false,
          stroke,
        );
    }
  }

  void _drawMiniHeart(Canvas canvas, Offset c, double s, Paint paint) {
    final path = Path()
      ..moveTo(c.dx, c.dy + s * 0.55)
      ..cubicTo(
        c.dx - s * 0.9,
        c.dy - s * 0.05,
        c.dx - s * 0.55,
        c.dy - s * 0.8,
        c.dx,
        c.dy - s * 0.22,
      )
      ..cubicTo(
        c.dx + s * 0.55,
        c.dy - s * 0.8,
        c.dx + s * 0.9,
        c.dy - s * 0.05,
        c.dx,
        c.dy + s * 0.55,
      );
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _WaxSealPainter oldDelegate) {
    return oldDelegate.style != style ||
        oldDelegate.crackProgress != crackProgress ||
        oldDelegate.brokenRemnant != brokenRemnant;
  }
}
