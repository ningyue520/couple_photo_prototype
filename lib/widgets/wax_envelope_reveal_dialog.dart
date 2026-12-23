import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/text_highlight_span.dart';
import '../models/time_capsule_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/media_import_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/voice_note_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/ambient_repeat_guard.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import 'glass_toast.dart';
import 'morandi_highlight_text.dart';
import 'spring_pressable.dart';
import 'voice_note_bar.dart';

/// 展示「火漆时光胶囊信 · 奢侈品实体开箱级 2150ms 五拍 120Hz 动效与阅读画布」：
/// - 待拆态：信封 ±3px 呼吸微悬浮 + 45° 纸面丝绸斜光 + 有机融蜡火漆 45° 镜面高光扫光；
/// - 0–280ms：受压微缩（1.0 -> 0.92 -> 1.04）+ 树枝状发光裂纹极速蔓延；
/// - 280–650ms：双 `ClipPath` 沿锯齿裂口物理一分为二旋转弹飞 + 暖金双层光晕冲击波 + 42 枚分层立体粒子（带影蜡片 / 四角星芒 / 微光金尘）；
/// - 650–1200ms：顶部 3D 三角封口绕上折痕轴 `0° -> -178°` 翻开 + 实时角度投影软阴影 + 烫金几何菱格定制内衬与开口暖光；
/// - 1200–1850ms：高定信纸与斜插拍立得完全独立（`opacity = 1.0` 绝不随信封淡出）从信封口真实抽出展开，空信封独立向下方沉隐淡出；
/// - 1850–2150ms+：无缝定格为完整阅读画布 + 45° 纸面收尾微光 + 纸角有机融蜡破蜡残印；
/// - `AppMotion.reduceMotionOf(context)` 下优雅淡入直达阅读画布。
Future<bool> showTimeCapsuleRevealExperience(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required TimeCapsuleEntry capsule,
  AlbumLibraryStore? libraryStore,
  bool isReplay = false,
  bool isEarlyOpen = false,
  bool skipEnvelopeToLetter = false,
  DateTime? openedAtOverride,
  VoidCallback? onOpened,
  Future<void> Function()? onOpenedAsync,
  VoidCallback? onLater,
  MediaImportService? mediaService,
  bool isPaired = false,
  String? pairedSelfName,
  String? pairedPartnerName,
  RitualsStore? ritualsStore,
}) async {
  final reduceMotion = AppMotion.reduceMotionOf(context);
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: isReplay || skipEnvelopeToLetter,
    barrierLabel: '时光胶囊信',
    barrierColor: const Color(0xA6141210),
    transitionDuration: Duration(milliseconds: reduceMotion ? 140 : 280),
    pageBuilder: (dialogCtx, _, _) {
      return _WaxEnvelopeRevealOverlay(
        theme: theme,
        capsule: capsule,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        isReplay: isReplay,
        isEarlyOpen: isEarlyOpen,
        skipEnvelopeToLetter: skipEnvelopeToLetter,
        openedAtOverride: openedAtOverride,
        onOpened: onOpened,
        onOpenedAsync: onOpenedAsync,
        onLater: onLater,
        mediaService: mediaService ?? MediaImportService.instance,
        isPaired: isPaired,
        pairedSelfName: pairedSelfName,
        pairedPartnerName: pairedPartnerName,
      );
    },
    transitionBuilder: (ctx, animation, _, child) {
      return FadeTransition(
        opacity: CurveTween(curve: Curves.easeOutCubic).animate(animation),
        child: child,
      );
    },
  );
  return result == true;
}

/// 立体火漆锯齿劈裂裁剪模式。
enum WaxSealSplitHalf { whole, left, right }

/// 可复用的「真实融蜡立体火漆印章」组件：
/// - 多谐波二次贝塞尔有机融蜡溢边 + 立体厚唇高光/暗影 + 内凹印盘双细线环 + 精致双层浮雕纹样；
/// - 支持 45° 镜面高光扫光（[shimmerPhase]）、树枝状发光裂纹（[crackProgress]）与半透明破蜡残印（[brokenRemnant]）。
class WaxSealMedallionWidget extends StatelessWidget {
  const WaxSealMedallionWidget({
    super.key,
    required this.style,
    this.size = 64,
    this.crackProgress = 0.0,
    this.brokenRemnant = false,
    this.shimmerPhase = -1.0,
    this.splitHalf = WaxSealSplitHalf.whole,
    this.opacity = 1.0,
  });

  final WaxSealStyle style;
  final double size;
  final double crackProgress;
  final bool brokenRemnant;

  /// `0.0..1.0` 时在蜡面掠过一道 45° 镜面扫光；负值关闭。
  final double shimmerPhase;
  final WaxSealSplitHalf splitHalf;

  /// 整体颜色 alpha 倍率（直接写入画笔颜色 alpha，避免外层裸 `Opacity` 触发 `saveLayer`）。
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final core = SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _WaxSealPainter(
          style: style,
          crackProgress: crackProgress,
          brokenRemnant: brokenRemnant,
          shimmerPhase: shimmerPhase,
          showSplitEdgeGlow: splitHalf != WaxSealSplitHalf.whole,
          opacity: opacity,
        ),
      ),
    );
    if (splitHalf == WaxSealSplitHalf.whole) return core;
    return ClipPath(
      clipper: _WaxJaggedSplitClipper(isLeft: splitHalf == WaxSealSplitHalf.left),
      child: core,
    );
  }
}

/// 可复用的「物理受压 -> 树枝裂纹 -> 一分为二锯齿劈裂弹飞 + 暖金光晕冲击波 + 42 枚分层立体粒子」动效组件。
/// 供时光胶囊开封与百事志满百启封共享顶级实体破蜡质感。
class WaxBreakAnimationStage extends StatelessWidget {
  const WaxBreakAnimationStage({
    super.key,
    required this.style,
    required this.sealSize,
    required this.pressAndCrackT,
    required this.splitAndBurstT,
    required this.ambientPulse,
    required this.shimmerPhase,
    required this.particles,
    this.sealTapKey,
    this.onTap,
    this.onLongPress,
  });

  final WaxSealStyle style;
  final double sealSize;

  /// `0..1`：蓄压微缩（0..0.45）+ 回弹与树枝状发光裂纹蔓延（0.25..1.0）。
  final double pressAndCrackT;

  /// `0..1`：一分为二锯齿劈裂旋转弹飞 + 暖金光晕冲击波 + 42 枚分层立体粒子迸散。
  final double splitAndBurstT;

  final double ambientPulse;
  final double shimmerPhase;
  final List<WaxBurstParticle> particles;
  final Key? sealTapKey;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final bool isSplit = splitAndBurstT > 0.001;
    final bool isActive = pressAndCrackT > 0.001 || isSplit;

    // 0..0.42 受压微缩至 0.92，随后回弹至 1.04
    final double pressScale;
    if (!isActive) {
      pressScale = 1.0 + ambientPulse * 0.018;
    } else if (pressAndCrackT < 0.45) {
      final p = Curves.easeOut.transform(pressAndCrackT / 0.45);
      pressScale = ui.lerpDouble(1.0, 0.92, p)!;
    } else {
      final p = Curves.easeOutBack.transform(
        ((pressAndCrackT - 0.45) / 0.55).clamp(0.0, 1.0),
      );
      pressScale = ui.lerpDouble(0.92, 1.04, p)!;
    }

    final crackValue = ((pressAndCrackT - 0.12) / 0.88).clamp(0.0, 1.0);
    final splitEase = Curves.easeOutCubic.transform(splitAndBurstT);
    final splitFade = (1.0 - Curves.easeIn.transform(
      ((splitAndBurstT - 0.25) / 0.75).clamp(0.0, 1.0),
    )).clamp(0.0, 1.0);

    // 物理分离向量（左右两半向两侧偏下方旋转弹飞）
    final leftOffset = Offset(
      -splitEase * (sealSize * 0.92),
      splitEase * (sealSize * 0.34) + splitAndBurstT * splitAndBurstT * 18.0,
    );
    final rightOffset = Offset(
      splitEase * (sealSize * 0.98),
      splitEase * (sealSize * 0.42) + splitAndBurstT * splitAndBurstT * 22.0,
    );
    final leftAngle = -splitEase * 0.68;
    final rightAngle = splitEase * 0.76;

    return Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: <Widget>[
        // 未破蜡态呼吸暖光环
        if (!isActive)
          Container(
            width: sealSize + 10 + ambientPulse * 16,
            height: sealSize + 10 + ambientPulse * 16,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: <Color>[
                  style.waxHighlight.withValues(alpha: 0.28 + ambientPulse * 0.16),
                  style.waxColor.withValues(alpha: 0.0),
                ],
              ),
            ),
          ),

        // 破蜡瞬间：暖金双层径向光晕冲击波 + 42 枚分层立体粒子
        if (isSplit)
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _WaxShockwaveAndParticlePainter(
                  particles: particles,
                  progress: splitAndBurstT,
                  waxColor: style.waxColor,
                  highlightColor: style.waxHighlight,
                  shadowColor: style.waxShadow,
                  emblemColor: style.emblemColor,
                ),
              ),
            ),
          ),

        // 未劈裂前：完整有机立体火漆（蓄压 + 树枝状裂纹 + 镜面扫光）
        if (!isSplit)
          Transform.scale(
            scale: pressScale,
            child: GestureDetector(
              key: sealTapKey,
              onTap: onTap,
              onLongPress: onLongPress,
              child: WaxSealMedallionWidget(
                style: style,
                size: sealSize,
                crackProgress: crackValue,
                shimmerPhase: isActive ? -1.0 : shimmerPhase,
              ),
            ),
          )
        else if (splitFade > 0.01) ...<Widget>[
          // 物理劈裂左半片（走 FadeTransition + RepaintBoundary 硬件合成层）
          Transform.translate(
            offset: leftOffset,
            child: Transform.rotate(
              angle: leftAngle,
              child: Transform.scale(
                scale: (1.02 - 0.22 * splitEase).clamp(0.5, 1.1),
                child: FadeTransition(
                  opacity: AlwaysStoppedAnimation<double>(splitFade),
                  child: RepaintBoundary(
                    child: WaxSealMedallionWidget(
                      style: style,
                      size: sealSize,
                      crackProgress: 1.0,
                      splitHalf: WaxSealSplitHalf.left,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 物理劈裂右半片
          Transform.translate(
            offset: rightOffset,
            child: Transform.rotate(
              angle: rightAngle,
              child: Transform.scale(
                scale: (1.02 - 0.22 * splitEase).clamp(0.5, 1.1),
                child: FadeTransition(
                  opacity: AlwaysStoppedAnimation<double>(splitFade),
                  child: RepaintBoundary(
                    child: WaxSealMedallionWidget(
                      style: style,
                      size: sealSize,
                      crackProgress: 1.0,
                      splitHalf: WaxSealSplitHalf.right,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 分层粒子种类：立体多边形蜡片 / 闪烁四角星芒 / 微光金尘。
enum WaxParticleKind { waxChip, fourPointStar, goldDust }

class WaxBurstParticle {
  const WaxBurstParticle({
    required this.angle,
    required this.speed,
    required this.radius,
    required this.spin,
    required this.gravity,
    required this.drag,
    required this.kind,
    required this.twinklePhase,
    required this.shadeMix,
  });

  final double angle;
  final double speed;
  final double radius;
  final double spin;
  final double gravity;
  final double drag;
  final WaxParticleKind kind;
  final double twinklePhase;
  final double shadeMix;

  static List<WaxBurstParticle> generate(int seed, {int count = 42}) {
    final rng = math.Random(seed);
    return List<WaxBurstParticle>.generate(count, (i) {
      final WaxParticleKind kind;
      if (i < 14) {
        kind = WaxParticleKind.waxChip;
      } else if (i < 26) {
        kind = WaxParticleKind.fourPointStar;
      } else {
        kind = WaxParticleKind.goldDust;
      }
      final baseAngle = (i / count) * math.pi * 2;
      final jitter = (rng.nextDouble() - 0.5) * 0.45;
      return WaxBurstParticle(
        angle: baseAngle + jitter,
        speed: switch (kind) {
          WaxParticleKind.waxChip => 76.0 + rng.nextDouble() * 98.0,
          WaxParticleKind.fourPointStar => 64.0 + rng.nextDouble() * 116.0,
          WaxParticleKind.goldDust => 40.0 + rng.nextDouble() * 92.0,
        },
        radius: switch (kind) {
          WaxParticleKind.waxChip => 3.6 + rng.nextDouble() * 4.4,
          WaxParticleKind.fourPointStar => 4.2 + rng.nextDouble() * 4.2,
          WaxParticleKind.goldDust => 1.4 + rng.nextDouble() * 2.2,
        },
        spin: (rng.nextDouble() - 0.5) * 9.0,
        gravity: switch (kind) {
          WaxParticleKind.waxChip => 190.0 + rng.nextDouble() * 80.0,
          WaxParticleKind.fourPointStar => 36.0 + rng.nextDouble() * 24.0,
          WaxParticleKind.goldDust => 14.0 + rng.nextDouble() * 18.0,
        },
        drag: switch (kind) {
          WaxParticleKind.waxChip => 0.85,
          WaxParticleKind.fourPointStar => 0.72,
          WaxParticleKind.goldDust => 0.62,
        },
        kind: kind,
        twinklePhase: rng.nextDouble() * math.pi * 2,
        shadeMix: rng.nextDouble(),
      );
    }, growable: false);
  }
}

class _WaxEnvelopeRevealOverlay extends StatefulWidget {
  const _WaxEnvelopeRevealOverlay({
    required this.theme,
    required this.capsule,
    this.libraryStore,
    required this.isReplay,
    required this.isEarlyOpen,
    required this.skipEnvelopeToLetter,
    required this.mediaService,
    this.ritualsStore,
    this.openedAtOverride,
    this.onOpened,
    this.onOpenedAsync,
    this.onLater,
    this.isPaired = false,
    this.pairedSelfName,
    this.pairedPartnerName,
  });

  final AdaptivePhotoTheme theme;
  final TimeCapsuleEntry capsule;
  final AlbumLibraryStore? libraryStore;
  final RitualsStore? ritualsStore;
  final bool isReplay;
  final bool isEarlyOpen;
  final bool skipEnvelopeToLetter;
  final DateTime? openedAtOverride;
  final VoidCallback? onOpened;
  final Future<void> Function()? onOpenedAsync;
  final VoidCallback? onLater;
  final MediaImportService mediaService;
  final bool isPaired;
  final String? pairedSelfName;
  final String? pairedPartnerName;

  @override
  State<_WaxEnvelopeRevealOverlay> createState() =>
      _WaxEnvelopeRevealOverlayState();
}

class _WaxEnvelopeRevealOverlayState extends State<_WaxEnvelopeRevealOverlay>
    with TickerProviderStateMixin {
  /// 电影五拍总时长 2150ms：
  /// - 0..280ms   (0.000..0.130): 蓄压微缩 + 树枝状发光裂纹
  /// - 280..650ms (0.130..0.302): 物理双半劈裂弹飞 + 暖金光晕冲击波 + 42 枚分层立体粒子
  /// - 650..1200ms (0.302..0.558): 顶部 3D 封口 0° -> -178° 翻开 + 实时软阴影 + 烫金菱格内衬
  /// - 1200..1850ms (0.558..0.860): 独立信纸与斜插拍立得真实抽出展开，空信封沉退淡出
  /// - 1850..2150ms (0.860..1.000): 无缝定格为阅读画布 + 45° 纸面收尾微光
  static const Duration _totalRevealDuration = Duration(milliseconds: 2150);

  late final AnimationController _revealCtrl;
  late final AnimationController _ambientCtrl;
  late final Listenable _stageAnimation;
  final GlobalKey _letterBoundaryKey = GlobalKey();
  final MorandiHighlightScopeController _highlightScope =
      MorandiHighlightScopeController();
  late List<TextHighlightSpan> _capsuleHighlights;
  late List<TextHighlightSpan> _lastPersistedHighlights;
  late List<({int start, int end, String text})> _cachedParagraphs;
  late List<List<TextHighlightSpan>> _cachedParagraphHighlights;
  Future<void>? _openPersistenceFuture;
  Future<void> _highlightSaveChain = Future<void>.value();
  int _highlightSaveSeq = 0;

  bool _startedReveal = false;
  bool _interactiveReadingReady = false;
  bool _hasNotifiedOpen = false;
  bool _openPersistenceSucceeded = false;
  bool _exportingLetter = false;
  bool _importingPhotos = false;
  Timer? _crackHapticTimer;
  Timer? _flapHapticTimer;

  late final List<WaxBurstParticle> _particles;
  late final AmbientRepeatGuard _ambientGuard;
  bool _ambientAllowed = false;

  @override
  void initState() {
    super.initState();
    _revealCtrl = AnimationController(
      vsync: this,
      duration: _totalRevealDuration,
    )..addStatusListener(_onRevealStatus);
    _ambientCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 3400),
    );
    _ambientGuard = AmbientRepeatGuard(
      idleTimeout: const Duration(seconds: 5),
      onPlaybackAllowedChanged: (allowed) {
        if (!mounted || _ambientAllowed == allowed) return;
        _ambientAllowed = allowed;
        _syncAmbient();
      },
    );
    _stageAnimation = Listenable.merge(<Listenable>[
      _revealCtrl,
      _ambientCtrl,
    ]);
    _particles = WaxBurstParticle.generate(
      widget.capsule.id.hashCode ^ 0x5A17,
      count: 42,
    );
    final latestCapsule = widget.ritualsStore?.timeCapsuleById(
      widget.capsule.id,
    );
    _capsuleHighlights = TextHighlightSpan.normalizeForText(
      latestCapsule?.highlights ?? widget.capsule.highlights,
      widget.capsule.body,
    );
    _lastPersistedHighlights = _capsuleHighlights;
    _rebuildParagraphHighlightCache(rebuildParagraphs: true);

    if (widget.skipEnvelopeToLetter) {
      _startedReveal = true;
      _interactiveReadingReady = true;
      _revealCtrl.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant _WaxEnvelopeRevealOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.capsule.id != widget.capsule.id ||
        oldWidget.capsule.body != widget.capsule.body) {
      if (oldWidget.capsule.id != widget.capsule.id) {
        _openPersistenceFuture = null;
      }
      _highlightSaveSeq++;
      final latestCapsule = widget.ritualsStore?.timeCapsuleById(
        widget.capsule.id,
      );
      _capsuleHighlights = TextHighlightSpan.normalizeForText(
        latestCapsule?.highlights ?? widget.capsule.highlights,
        widget.capsule.body,
      );
      _lastPersistedHighlights = _capsuleHighlights;
      _rebuildParagraphHighlightCache(rebuildParagraphs: true);
      _highlightScope.resetForScope();
    } else if (oldWidget.ritualsStore != null && widget.ritualsStore == null) {
      _highlightScope.clearFocus();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ambientGuard.updateFromContext(context, externalEnabled: !_startedReveal);
    _syncAmbient();
  }

  void _syncAmbient() {
    if (!mounted) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    if (!reduceMotion && !_startedReveal && _ambientAllowed) {
      if (!_ambientCtrl.isAnimating) {
        _ambientCtrl.repeat();
      }
    } else if (_ambientCtrl.isAnimating) {
      _ambientCtrl.stop();
    }
  }

  @override
  void dispose() {
    _ambientGuard.dispose();
    unawaited(VoiceNoteService.instance.stopPlayback());
    _crackHapticTimer?.cancel();
    _flapHapticTimer?.cancel();
    _revealCtrl.removeStatusListener(_onRevealStatus);
    _revealCtrl.dispose();
    _ambientCtrl.dispose();
    _highlightScope.dispose();
    super.dispose();
  }

  void _onRevealStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      _notifyOpenedOnce();
      setState(() => _interactiveReadingReady = _openPersistenceSucceeded);
    }
  }

  void _notifyOpenedOnce() {
    if (_hasNotifiedOpen) return;
    _hasNotifiedOpen = true;
    widget.onOpened?.call();
    final asyncCallback = widget.onOpenedAsync;
    if (asyncCallback == null) {
      _openPersistenceSucceeded = true;
      return;
    }
    _openPersistenceFuture = Future<void>.sync(asyncCallback).then<void>(
      (_) {
        if (!mounted) return;
        setState(() {
          _openPersistenceSucceeded = true;
          _interactiveReadingReady = _revealCtrl.isCompleted;
        });
      },
      onError: (Object _, StackTrace _) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(false);
        }
      },
    );
  }

  void _scheduleThreeStageHaptics() {
    _crackHapticTimer?.cancel();
    _flapHapticTimer?.cancel();
    // 1) 0ms 受压轻震
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    // 2) 280ms 脆裂主震 + 脆裂轻音
    _crackHapticTimer = Timer(const Duration(milliseconds: 280), () {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    });
    // 3) 650ms 掀盖微震 + 星光轻音
    _flapHapticTimer = Timer(const Duration(milliseconds: 650), () {
      unawaited(HapticsService.instance.trigger(HapticCue.polaroidDrop));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.sparkle));
    });
  }

  void _triggerUnseal() {
    if (_startedReveal) return;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() => _startedReveal = true);
    _ambientGuard.setExternalEnabled(false);
    _ambientCtrl.stop();
    // 破蜡一经触发立即持久化，杜绝动效未满 2150ms 时按返回键漏调 onOpened
    _notifyOpenedOnce();
    _scheduleThreeStageHaptics();

    if (reduceMotion) {
      _revealCtrl.value = 1.0;
      setState(() => _interactiveReadingReady = _openPersistenceSucceeded);
      return;
    }

    _revealCtrl.forward(from: 0.0);
  }

  void _replayAnimation() {
    _highlightScope.clearFocus();
    unawaited(VoiceNoteService.instance.stopPlayback());
    final reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() {
      _interactiveReadingReady = false;
      _startedReveal = true;
    });
    _scheduleThreeStageHaptics();
    if (reduceMotion) {
      _revealCtrl.value = 1.0;
      setState(() => _interactiveReadingReady = true);
      return;
    }
    _revealCtrl.forward(from: 0.0);
  }

  String _resolveSignatureLabel(TimeCapsuleEntry capsule) {
    final rawSender = capsule.senderLabel.trim();
    final coupleLabel = widget.libraryStore?.coupleLabel ?? '';
    if (rawSender.isNotEmpty) {
      if (!widget.isPaired &&
          (rawSender ==
                  '${CoupleLabelParser.defaultSelfName} ${CoupleLabelParser.defaultConnector} ${CoupleLabelParser.defaultPartnerName}' ||
              rawSender == '小满 & 阿泽')) {
        return coupleLabel.isNotEmpty
            ? CoupleLabelParser.soloNameOf(coupleLabel)
            : '我';
      }
      return rawSender;
    }
    if (coupleLabel.isEmpty) {
      if (widget.isPaired) {
        final self = widget.pairedSelfName?.trim() ?? '';
        final partner = widget.pairedPartnerName?.trim() ?? '';
        if (self.isNotEmpty && partner.isNotEmpty) {
          return '$self & $partner';
        }
        if (self.isNotEmpty) return self;
      }
      return '我';
    }
    return CoupleLabelParser.displayLabelForMode(
      coupleLabel,
      isPaired: widget.isPaired,
      selfNameOverride: widget.pairedSelfName,
      partnerNameOverride: widget.pairedPartnerName,
      soloFallback: CoupleLabelParser.soloNameOf(coupleLabel),
    );
  }

  List<String> get _safePhotoPaths {
    return widget.capsule.attachedPhotoPaths
        .where((p) {
          final lower = p.trim().replaceAll('\\', '/').toLowerCase();
          return lower.isNotEmpty &&
              !lower.contains('/private_vault/') &&
              !lower.contains('/vault_media/') &&
              !lower.contains('/vault_thumbs/') &&
              !lower.endsWith('.wyv') &&
              !lower.endsWith('.wyvm');
        })
        .toList(growable: false);
  }

  Future<void> _saveAttachedPhotosToPublicAlbum() async {
    final store = widget.libraryStore;
    if (_importingPhotos || store == null) return;
    final paths = _safePhotoPaths;
    if (paths.isEmpty) return;
    setState(() => _importingPhotos = true);
    try {
      V3HapticsBridge.trigger('light_tap');
      final existingCapsuleAlbum = store.albums
          .where((a) => a.title == '时光胶囊珍藏')
          .firstOrNull;
      final AlbumModel targetAlbum = existingCapsuleAlbum ??
          store.createAlbum(
            title: '时光胶囊珍藏',
            subtitle: '来自跨越时光的信笺附图',
            category: '纪念日',
          );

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

    final dir = await MediaImportService.instance.resolveExportCacheDirectory();
    final ts = DateTime.now().millisecondsSinceEpoch;
    final outFile = File(
      '${dir.path}${Platform.pathSeparator}withyou_capsule_letter_$ts.png',
    );
    await outFile.writeAsBytes(bytes, flush: true);
    return outFile.path;
  }

  Future<void> _exportLongLetter({required bool share}) async {
    if (_exportingLetter) return;
    _highlightScope.clearFocus();
    setState(() => _exportingLetter = true);
    String? tempPath;
    try {
      V3HapticsBridge.trigger('light_tap');
      // 等待一帧让导出纯净态（隐藏交互提示与音频播放器）落盘后再截图
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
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
    _highlightScope.clearFocus();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    showDialog<void>(
      context: context,
      barrierColor: const Color(0xD80E0D0C),
      builder: (dCtx) {
        void closePreview() {
          if (ModalRoute.of(dCtx)?.isCurrent != true) return;
          Navigator.of(dCtx).pop();
        }

        return GestureDetector(
          onTap: closePreview,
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
                    top: 8,
                    right: 12,
                    child: Semantics(
                      button: true,
                      excludeSemantics: true,
                      label: '关闭大图预览',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: closePreview,
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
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
    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets mediaPadding = MediaQuery.paddingOf(context);
    final screenWidth = screenSize.width;
    final compact = screenWidth <= 345;
    final compactHeight = screenSize.height < 660 || compact;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          _highlightScope.clearFocus();
          return;
        }
        if (ModalRoute.of(context)?.isCurrent != true) return;
        if (_highlightScope.isFocusing) {
          _highlightScope.clearFocus();
          return;
        }
        _highlightScope.clearFocus();
        if (_startedReveal || widget.skipEnvelopeToLetter) {
          Navigator.of(context)
              .pop(_openPersistenceSucceeded || widget.skipEnvelopeToLetter);
        } else {
          if (!widget.isReplay) {
            widget.onLater?.call();
          }
          Navigator.of(context).pop(false);
        }
      },
      child: Scaffold(
        key: const Key('wax_envelope_reveal_dialog'),
        backgroundColor: Colors.transparent,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            // 轻量静谧暖黑柔罩，避免全屏实时 BackdropFilter 卷积开销
            const Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: Alignment.center,
                      radius: 1.05,
                      colors: <Color>[
                        Color(0x22161412),
                        Color(0x6612100E),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () {
                if (_highlightScope.isFocusing) {
                  _highlightScope.clearFocus();
                }
              },
              child: SafeArea(
                child: AnimatedBuilder(
                animation: _stageAnimation,
                child: RepaintBoundary(
                  child: _buildReadingCanvas(theme, compact),
                ),
                builder: (context, cachedReadingCanvas) {
                  final t = _revealCtrl.value; // 0..1 -> 0..2150ms
                  // 1850ms (t=0.860) 后阅读画布开始无缝融合就位，带 45° 纸面收尾微光
                  final letterSettleT =
                      ((t - 0.80) / 0.20).clamp(0.0, 1.0);
                  final showFullCanvas =
                      _interactiveReadingReady ||
                      (_openPersistenceSucceeded && t >= 0.80);

                  return Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      // 舞台层：待拆信封 + 物理破蜡 + 3D 掀封口 + 独立不透明信纸抽出 + 空信封沉退淡出
                      if (!_interactiveReadingReady)
                        _buildUnifiedUnboxingStage(
                          theme: theme,
                          compact: compact,
                          compactHeight: compactHeight,
                          t: t,
                          ambientPhase: _ambientCtrl.value,
                        ),

                      // 阅读画布层：在 1720ms..2150ms 无缝衔接承接已完全展开的信纸，零断层跳切！
                      // 提升至 AnimatedBuilder.child 外复用，第 5 拍 52 帧全程 0 次重建阅读画布与段落；
                      // 过渡期外包 IgnorePointer(ignoring: !_interactiveReadingReady) 阻止中途误触高亮。
                      if (showFullCanvas)
                        IgnorePointer(
                          ignoring: !_interactiveReadingReady,
                          child: FadeTransition(
                            opacity: AlwaysStoppedAnimation<double>(
                              _interactiveReadingReady
                                  ? 1.0
                                  : Curves.easeOutCubic.transform(
                                      letterSettleT,
                                    ),
                            ),
                            child: Transform.translate(
                              offset: Offset(
                                0,
                                _interactiveReadingReady
                                    ? 0.0
                                    : (1.0 -
                                              Curves.easeOutCubic.transform(
                                                letterSettleT,
                                              )) *
                                          16.0,
                              ),
                              child: cachedReadingCanvas!,
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
              ),
            ),

            // 未破蜡态「稍后在拾光启封」：窄矮屏置右上安全区防与中央启封按钮重叠，标准屏置右下安全区
            if (!_startedReveal && !widget.skipEnvelopeToLetter)
              Positioned(
                top: compactHeight ? mediaPadding.top + 10 : null,
                right: compactHeight ? 14 : 16,
                bottom: compactHeight ? null : mediaPadding.bottom + 18,
                child: Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: widget.isReplay ? '关闭重播' : '稍后在拾光启封',
                  child: SpringPressable(
                    key: const Key('wax_envelope_later_btn'),
                    onTap: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      V3HapticsBridge.trigger('light_tap');
                      widget.onLater?.call();
                      Navigator.of(context).pop(false);
                    },
                    borderRadius: 999,
                    rippleColor: Colors.white,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        widthFactor: 1.0,
                        heightFactor: 1.0,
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
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 统一五拍实体开箱舞台（关键解耦：信封沉退透明度绝不包裹信纸！）
  Widget _buildUnifiedUnboxingStage({
    required AdaptivePhotoTheme theme,
    required bool compact,
    required bool compactHeight,
    required double t,
    required double ambientPhase,
  }) {
    final style = widget.capsule.sealStyle;
    final Size screenSize = MediaQuery.sizeOf(context);
    final bool isShortLandscape = screenSize.height < 520.0;
    final double rawEnvWidth = (screenSize.width - (compact ? 34.0 : 52.0))
        .clamp(256.0, 364.0);
    final double envWidth = isShortLandscape
        ? math.min(
            rawEnvWidth,
            (screenSize.height * 0.54).clamp(196.0, 264.0),
          )
        : rawEnvWidth;
    final envHeight = envWidth * 0.65;
    final double stageExtraH = isShortLandscape ? 76.0 : 136.0;
    final double sealSize = isShortLandscape ? 60.0 : 76.0;
    final daysSpanned = widget.capsule.daysSpannedAt();
    final safePhotos = _safePhotoPaths;
    final reduceMotion = AppMotion.reduceMotionOf(context);

    // 呼吸微悬浮 ±3px 与 45° 丝绸斜光（未破蜡时极轻呼吸）
    final double floatY = (!_startedReveal && !reduceMotion)
        ? math.sin(ambientPhase * math.pi * 2) * 3.0
        : 0.0;
    final double ambientPulse = (!_startedReveal && !reduceMotion)
        ? 0.5 + 0.5 * math.sin(ambientPhase * math.pi * 2)
        : 0.0;
    final double paperSilkPhase = (!_startedReveal && !reduceMotion)
        ? ((ambientPhase - 0.15) / 0.45).clamp(-1.0, 1.0)
        : -1.0;
    final double sealShimmerPhase = (!_startedReveal && !reduceMotion)
        ? ((ambientPhase - 0.35) / 0.42).clamp(-1.0, 1.0)
        : -1.0;

    // 5 拍归一化进度（0..1 -> 0..2150ms）
    // Beat 1 (0..280ms): 0.000..0.1302 -> 蓄压微缩 + 树枝裂纹
    final pressCrackT = (t / 0.1302).clamp(0.0, 1.0);
    // Beat 2 (280..650ms): 0.1302..0.3023 -> 双半劈裂弹飞 + 光环 + 42 粒子
    final splitBurstT = ((t - 0.1302) / 0.25).clamp(0.0, 1.0);
    // Beat 3 (650..1200ms): 0.3023..0.5581 -> 3D 掀封口 0° -> -178°
    final flapRaw = ((t - 0.3023) / 0.2558).clamp(0.0, 1.0);
    final flapT = Curves.easeInOutCubic.transform(flapRaw);
    // Beat 4 (1200..1850ms): 0.5581..0.8605 -> 信纸独立抽出展开 + 空信封独立沉退
    final pullRaw = ((t - 0.5581) / 0.3023).clamp(0.0, 1.0);
    final pullT = Curves.easeOutCubic.transform(pullRaw);
    // Beat 5 (1850..2150ms): 0.8605..1.000 -> 信纸预览平滑淡交完整画布
    final handoffFadeOut = (1.0 - ((t - 0.80) / 0.14).clamp(0.0, 1.0))
        .clamp(0.0, 1.0);

    // 仅空信封沉退淡出（信纸绝不受此透明度影响！）
    final envelopeSinkY = pullT * 84.0;
    final envelopeOpacity =
        (1.0 - Curves.easeInCubic.transform(pullRaw)).clamp(0.0, 1.0);

    // 3D 封口旋转角 0° -> -178°
    final flapAngleRad = -flapT * (178.0 * math.pi / 180.0);
    final flapPast90 = flapT > 0.5;
    final flapHeight = envHeight * 0.57;

    // 独立信纸的抽出位姿（始终 opacity = 1.0，只在进入完整画布交接时平滑交棒）
    final bool letterVisible = flapT > 0.32;
    final double letterIntroLift = ((flapT - 0.32) / 0.68).clamp(0.0, 1.0);
    // 抽出前藏在信封内部（+22px），随掀盖微露（0px），再从开口垂直抽出向上居中展开（-envHeight * 0.42）
    final double letterOffsetY =
        22.0 * (1.0 - letterIntroLift) - pullT * (envHeight * 0.36);
    final double letterScale = 0.90 + 0.04 * letterIntroLift + 0.12 * pullT;
    // 抽出前半段（pullT < 0.42）裁切底边于信封开口处，抽出后完全释放裁切实现真正“抽离信封”
    final bool clipLetterInsidePocket = pullT < 0.42;

    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          compactHeight ? 58 : 18,
          16,
          compactHeight ? 24 : 88,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            // 顶部胶囊信提示头（点击破蜡后柔和退场，且阻止透明态点击/无障碍焦点）
            IgnorePointer(
              ignoring: _startedReveal,
              child: ExcludeSemantics(
                excluding: _startedReveal,
                child: AnimatedOpacity(
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 240),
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
                              : ((widget.isEarlyOpen ||
                                        widget.capsule.isOpenedEarly)
                                    ? '提前启封时光胶囊信 · 跨越 $daysSpanned 天'
                                    : (widget.capsule.isFromPartner
                                          ? '来自 TA 的时光胶囊信 · 跨越 $daysSpanned 天'
                                          : '时光胶囊信已到期 · 跨越 $daysSpanned 天')),
                          style: ThemeTypography.metaStyle(
                            color: Colors.white.withValues(alpha: 0.94),
                            fontSize: 11.4,
                            fontWeight: FontWeight.w500,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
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
                        ).copyWith(
                          fontFeatures: ThemeTypography.tabularFigures,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(height: isShortLandscape ? 12 : 22),

            // 实体 3D 舞台（信封层与独立信纸层严格分离，零穿帮）
            Transform.translate(
              offset: Offset(0, floatY),
              child: SizedBox(
                width: envWidth + 32,
                height: envHeight + stageExtraH,
                child: Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    // === LAYER 1：空信封背板 + 定制烫金菱格内衬 + 开口暖光（独立受 envelopeOpacity 控制）===
                    if (envelopeOpacity > 0.01)
                      Transform.translate(
                        offset: Offset(0, envelopeSinkY + 14),
                        child: FadeTransition(
                          opacity: AlwaysStoppedAnimation<double>(
                            envelopeOpacity,
                          ),
                          child: SizedBox(
                            width: envWidth,
                            height: envHeight,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: <Widget>[
                                Positioned.fill(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(14),
                                      boxShadow: <BoxShadow>[
                                        BoxShadow(
                                          color: Colors.black.withValues(
                                            alpha: 0.36,
                                          ),
                                          blurRadius: 30,
                                          offset: const Offset(0, 16),
                                        ),
                                      ],
                                    ),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(14),
                                      child: CustomPaint(
                                        painter: _EnvelopeInnerLinerPainter(
                                          linerColor: style.linerColor,
                                          goldColor: style.waxHighlight,
                                          warmGlowStrength:
                                              flapT * (1.0 - pullT * 0.4),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                // LAYER 2：翻过 90° 后的顶部三角封口内衬面（位于信纸背后）
                                if (flapPast90)
                                  Positioned(
                                    top: 0,
                                    left: 0,
                                    right: 0,
                                    height: flapHeight,
                                    child: _build3DFlap(
                                      width: envWidth,
                                      height: flapHeight,
                                      angleRad: flapAngleRad,
                                      flapT: flapT,
                                      style: style,
                                      showingInnerLiner: true,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),

                    // === LAYER 3：完全独立的高定信纸 + 斜插拍立得（绝不随信封淡出！）===
                    if (letterVisible && handoffFadeOut > 0.01)
                      Transform.translate(
                        offset: Offset(0, 14),
                        child: SizedBox(
                          width: envWidth,
                          height: envHeight,
                          child: clipLetterInsidePocket
                              ? ClipRect(
                                  clipper: _EnvelopeMouthClipper(
                                    extraTop: 180,
                                    bottomInset: 10,
                                  ),
                                  child: _buildIndependentExtractedLetter(
                                    theme: theme,
                                    style: style,
                                    firstPhotoPath: safePhotos.firstOrNull,
                                    offsetY: letterOffsetY,
                                    scale: letterScale,
                                    pullT: pullT,
                                    handoffOpacity: handoffFadeOut,
                                  ),
                                )
                              : _buildIndependentExtractedLetter(
                                  theme: theme,
                                  style: style,
                                  firstPhotoPath: safePhotos.firstOrNull,
                                  offsetY: letterOffsetY,
                                  scale: letterScale,
                                  pullT: pullT,
                                  handoffOpacity: handoffFadeOut,
                                ),
                        ),
                      ),

                    // === LAYER 4：空信封前侧左右/底折翼口袋 + 双线压凹工艺框 + 封口实时软阴影（随空信封独立沉退）===
                    if (envelopeOpacity > 0.01)
                      Transform.translate(
                        offset: Offset(0, envelopeSinkY + 14),
                        child: FadeTransition(
                          opacity: AlwaysStoppedAnimation<double>(
                            envelopeOpacity,
                          ),
                          child: SizedBox(
                            width: envWidth,
                            height: envHeight,
                            child: IgnorePointer(
                              child: CustomPaint(
                                painter: _EnvelopeFrontPocketPainter(
                                  paperColor: style.envelopeTint,
                                  borderColor: style.waxShadow.withValues(
                                    alpha: 0.18,
                                  ),
                                  goldTrimColor: style.waxHighlight.withValues(
                                    alpha: 0.28,
                                  ),
                                  flapOpenProgress: flapT,
                                  silkSheenPhase: paperSilkPhase,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),

                    // === LAYER 5：未翻过 90° 的顶部 3D 三角封口正面（随空信封沉退）===
                    if (envelopeOpacity > 0.01 && !flapPast90)
                      Transform.translate(
                        offset: Offset(0, envelopeSinkY + 14),
                        child: FadeTransition(
                          opacity: AlwaysStoppedAnimation<double>(
                            envelopeOpacity,
                          ),
                          child: SizedBox(
                            width: envWidth,
                            height: envHeight,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: <Widget>[
                                Positioned(
                                  top: 0,
                                  left: 0,
                                  right: 0,
                                  height: flapHeight,
                                  child: _build3DFlap(
                                    width: envWidth,
                                    height: flapHeight,
                                    angleRad: flapAngleRad,
                                    flapT: flapT,
                                    style: style,
                                    showingInnerLiner: false,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),

                    // === LAYER 6：中央真实融蜡火漆 + 锯齿双半劈裂弹飞 + 暖金光晕冲击波 + 42 枚分层立体粒子 ===
                    if (flapT < 0.35)
                      Positioned(
                        left: 0,
                        right: 0,
                        top: (envHeight + stageExtraH) / 2 - envHeight / 2 + 14 +
                            envHeight * 0.53 - 92,
                        height: 184,
                        child: WaxBreakAnimationStage(
                          style: style,
                          sealSize: sealSize,
                          pressAndCrackT: pressCrackT,
                          splitAndBurstT: splitBurstT,
                          ambientPulse: ambientPulse,
                          shimmerPhase: sealShimmerPhase,
                          particles: _particles,
                          sealTapKey: const Key('wax_envelope_seal_tap_target'),
                          onTap: _triggerUnseal,
                          onLongPress: _triggerUnseal,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),

            // 底部破蜡行动按钮（破蜡启动后立刻禁用点击与无障碍节点，防止透明态误触）
            IgnorePointer(
              ignoring: _startedReveal,
              child: ExcludeSemantics(
                excluding: _startedReveal,
                child: AnimatedOpacity(
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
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
                          color: style.waxHighlight.withValues(alpha: 0.65),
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
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIndependentExtractedLetter({
    required AdaptivePhotoTheme theme,
    required WaxSealStyle style,
    required String? firstPhotoPath,
    required double offsetY,
    required double scale,
    required double pullT,
    required double handoffOpacity,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final openedMs = widget.capsule.openedAtMs ??
        (widget.openedAtOverride ?? DateTime.now()).millisecondsSinceEpoch;
    final createdDot = TimeCapsuleEntry.formatDotDate(widget.capsule.createdAtMs);
    final openedDot = TimeCapsuleEntry.formatDotDate(openedMs);
    final daysSpanned = widget.capsule.daysSpannedAt(
      DateTime.fromMillisecondsSinceEpoch(openedMs),
    );
    // 拍立得伴随抽出从微斜 0.14 rad 舒展至 0.05 rad
    final polaroidAngle = ui.lerpDouble(0.14, 0.05, pullT)!;
    final polaroidSlideX = ui.lerpDouble(4.0, 14.0, pullT)!;
    final polaroidLiftY = ui.lerpDouble(-6.0, -18.0, pullT)!;

    final Color polaroidFrameBg = theme.isLight
        ? const Color(0xFFFCFBF8)
        : const Color(0xFF2C2926);
    final Color polaroidBorderColor = theme.isLight
        ? const Color(0x221C1917)
        : Colors.white.withValues(alpha: 0.12);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      child: Transform.translate(
        offset: Offset(0, offsetY),
        child: Transform.scale(
          scale: scale,
          child: FadeTransition(
            opacity: AlwaysStoppedAnimation<double>(handoffOpacity),
            child: Stack(
              clipBehavior: Clip.none,
              children: <Widget>[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    color: theme.paperFrameBg,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.18),
                        blurRadius: 22,
                        offset: const Offset(0, 10),
                      ),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '封存于 $createdDot · 启封于 $openedDot · 跨越 $daysSpanned 天',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 10.2,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.capsule.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.albumTitleStyle.copyWith(
                          fontSize: 16.5,
                          color: theme.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Divider(height: 1, color: theme.dividerColor),
                      const SizedBox(height: 7),
                      Text(
                        widget.capsule.body.trim().isNotEmpty
                            ? widget.capsule.body.trim()
                            : '把这一刻的温柔稳稳封存，待时光替我们拆开。',
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.bodyStyle.copyWith(
                          fontSize: 12.2,
                          color: theme.textSecondary,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),

                // 斜插在信纸一角的实体拍立得相纸（露白边一角，随抽出微微展开角度）
                if (firstPhotoPath != null)
                  Positioned(
                    right: -polaroidSlideX,
                    top: polaroidLiftY,
                    child: Transform.rotate(
                      angle: polaroidAngle,
                      child: Container(
                        width: 64,
                        height: 76,
                        padding: const EdgeInsets.fromLTRB(5, 5, 5, 14),
                        decoration: BoxDecoration(
                          color: polaroidFrameBg,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: polaroidBorderColor,
                            width: 0.6,
                          ),
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: Colors.black.withValues(alpha: 0.22),
                              blurRadius: 12,
                              offset: const Offset(0, 5),
                            ),
                          ],
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(2),
                          child: Image(
                            image: PhotoImageProviders.stillForTier(
                              firstPhotoPath,
                              tier: PhotoDecodeTier.microGrid,
                              logicalScreenWidth: screenWidth * 0.22,
                              devicePixelRatio: dpr,
                            ),
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) =>
                                ColoredBox(color: style.linerColor),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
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
          goldTrimColor: style.waxHighlight,
          sheenProgress: flapT,
          isInner: showingInnerLiner,
          borderColor: style.waxShadow.withValues(alpha: 0.20),
        ),
      ),
    );
  }

  static List<({int start, int end, String text})> _splitBodyParagraphs(
    String rawBody,
  ) {
    final trimmed = rawBody.trim();
    if (trimmed.isEmpty) {
      return const <({int start, int end, String text})>[];
    }
    final result = <({int start, int end, String text})>[];
    var lineStart = 0;
    for (var i = 0; i <= rawBody.length; i++) {
      final isEnd = i == rawBody.length || rawBody.codeUnitAt(i) == 0x000A;
      if (!isEnd) continue;
      var s = lineStart;
      var e = i;
      if (e > s && rawBody.codeUnitAt(e - 1) == 0x000D) {
        e--;
      }
      final segment = rawBody.substring(s, e);
      if (segment.trim().isNotEmpty) {
        result.add((start: s, end: e, text: segment));
      }
      lineStart = i + 1;
    }
    if (result.isEmpty) {
      final start = rawBody.indexOf(trimmed);
      final safeStart = start < 0 ? 0 : start;
      result.add((
        start: safeStart,
        end: safeStart + trimmed.length,
        text: trimmed,
      ));
    }
    return result;
  }

  void _rebuildParagraphHighlightCache({required bool rebuildParagraphs}) {
    if (rebuildParagraphs) {
      _cachedParagraphs = _splitBodyParagraphs(widget.capsule.body);
    }
    if (_cachedParagraphs.isEmpty) {
      _cachedParagraphHighlights = const <List<TextHighlightSpan>>[];
      return;
    }
    _cachedParagraphHighlights = List<List<TextHighlightSpan>>.unmodifiable(
      _cachedParagraphs.map((para) {
        if (_capsuleHighlights.isEmpty) {
          return const <TextHighlightSpan>[];
        }
        final local = <TextHighlightSpan>[];
        for (final span in _capsuleHighlights) {
          final s = math.max(span.start, para.start);
          final e = math.min(span.end, para.end);
          if (e > s) {
            local.add(
              span.copyWith(start: s - para.start, end: e - para.start),
            );
          }
        }
        return local.isEmpty
            ? const <TextHighlightSpan>[]
            : TextHighlightSpan.normalizeForText(local, para.text);
      }),
    );
  }

  void _updateParagraphHighlights(
    int paraStart,
    int paraEnd,
    List<TextHighlightSpan> nextLocalSpans,
  ) {
    final store = widget.ritualsStore;
    if (store == null || !_interactiveReadingReady || _exportingLetter) return;
    final body = widget.capsule.body;
    if (body.isEmpty) return;
    final preserved = <TextHighlightSpan>[];
    for (final span in _capsuleHighlights) {
      if (span.end <= paraStart || span.start >= paraEnd) {
        preserved.add(span);
      } else {
        if (span.start < paraStart) {
          preserved.add(span.copyWith(end: paraStart));
        }
        if (span.end > paraEnd) {
          preserved.add(span.copyWith(start: paraEnd));
        }
      }
    }
    for (final local in nextLocalSpans) {
      preserved.add(
        local.copyWith(
          start: local.start + paraStart,
          end: local.end + paraStart,
        ),
      );
    }
    final normalized = TextHighlightSpan.normalizeForText(preserved, body);
    final capsuleId = widget.capsule.id;
    final seq = ++_highlightSaveSeq;
    setState(() {
      _capsuleHighlights = normalized;
      _rebuildParagraphHighlightCache(rebuildParagraphs: false);
    });

    _highlightSaveChain = _highlightSaveChain.then((_) async {
      if (widget.capsule.id == capsuleId && seq != _highlightSaveSeq) {
        return;
      }
      var saved = false;
      try {
        final openFuture = _openPersistenceFuture;
        if (openFuture != null) {
          await openFuture;
        }
        if (widget.capsule.id == capsuleId && seq != _highlightSaveSeq) {
          return;
        }
        saved = await store.updateCapsuleHighlights(capsuleId, normalized);
      } catch (_) {
        saved = false;
      }

      if (!mounted || widget.capsule.id != capsuleId) return;
      if (saved) {
        _lastPersistedHighlights = normalized;
        return;
      }
      if (seq != _highlightSaveSeq) return;
      final rollback = TextHighlightSpan.normalizeForText(
        _lastPersistedHighlights,
        widget.capsule.body,
      );
      setState(() {
        _capsuleHighlights = rollback;
        _rebuildParagraphHighlightCache(rebuildParagraphs: false);
      });
      GlassToast.show(
        context,
        '高亮保存未完成，已恢复原样，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    });
  }

  Widget _buildCapsuleLetterBody(
    AdaptivePhotoTheme theme,
    TimeCapsuleEntry capsule,
  ) {
    final paragraphs = _cachedParagraphs;
    final bodyStyle = AppTheme.bodyStyle.copyWith(
      color: theme.textPrimary,
      fontSize: 14.8,
      height: 1.75,
    );
    if (paragraphs.isEmpty) {
      return Text(
        '这封跨越时光的信没有多言，只想提醒你：当时按下火漆的那一刻，心里装满了对我们的笃定与偏爱。',
        style: bodyStyle,
      );
    }

    final bool canEditHighlights =
        _interactiveReadingReady &&
        !_exportingLetter &&
        widget.ritualsStore != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (var i = 0; i < paragraphs.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(height: 10),
          MorandiHighlightText(
            key: ValueKey<String>('capsule_highlight_paragraph_$i'),
            text: paragraphs[i].text,
            style: bodyStyle,
            theme: theme,
            highlights: _cachedParagraphHighlights[i],
            scopeController: _highlightScope,
            itemId: 'capsule_${capsule.id}_p$i',
            interactive: canEditHighlights,
            onHighlightsChanged: canEditHighlights
                ? (nextLocal) => _updateParagraphHighlights(
                    paragraphs[i].start,
                    paragraphs[i].end,
                    nextLocal,
                  )
                : null,
          ),
        ],
      ],
    );
  }

  /// 第 5 拍：完整阅读画布（含独立局部 45° 收尾纸面微光 + 右下角有机融蜡破蜡残印 + 实体相纸大图与长信图导出）
  Widget _buildReadingCanvas(
    AdaptivePhotoTheme theme,
    bool compact,
  ) {
    final capsule = widget.capsule;
    final style = capsule.sealStyle;
    final safePhotos = _safePhotoPaths;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final double effectiveCanvasW = math.min(screenWidth, 580.0);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final openedMs = capsule.openedAtMs ??
        (widget.openedAtOverride ?? DateTime.now()).millisecondsSinceEpoch;
    final createdDot = TimeCapsuleEntry.formatDotDate(capsule.createdAtMs);
    final openedDot = TimeCapsuleEntry.formatDotDate(openedMs);
    final daysSpanned = capsule.daysSpannedAt(
      DateTime.fromMillisecondsSinceEpoch(openedMs),
    );
    final int voiceSeconds = capsule.voiceNote != null
        ? math.max(1, (capsule.voiceNote!.durationMs / 1000.0).round())
        : 1;

    return Column(
      key: const Key('time_capsule_reading_canvas'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 顶栏工具条：平板/宽屏统一限宽 580dp 与信纸对齐
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: Row(
                children: <Widget>[
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '重播火漆开封动画',
                    child: SpringPressable(
                      key: const Key('capsule_reading_replay_btn'),
                      onTap: _replayAnimation,
                      borderRadius: 999,
                      rippleColor: Colors.white,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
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
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (!_exportingLetter)
                    AnimatedBuilder(
                      animation: _highlightScope,
                      builder: (context, _) {
                        if (!_highlightScope.isFocusing) {
                          return const SizedBox.shrink();
                        }
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: Semantics(
                            button: true,
                            excludeSemantics: true,
                            label: '完成莫兰迪高亮标记',
                            child: SpringPressable(
                              key: const Key('morandi_highlight_done_btn'),
                              onTap: () {
                                unawaited(
                                  HapticsService.instance.trigger(
                                    HapticCue.lightTap,
                                  ),
                                );
                                _highlightScope.clearFocus();
                              },
                              borderRadius: 999,
                              rippleColor: Colors.white,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  heightFactor: 1.0,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 6.5,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: const Color(0x881F1D1B),
                                      border: Border.all(
                                        color: Colors.white.withValues(
                                          alpha: 0.22,
                                        ),
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Text(
                                      '完成',
                                      style: ThemeTypography.metaStyle(
                                        color: Colors.white.withValues(
                                          alpha: 0.94,
                                        ),
                                        fontSize: 11.6,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '关闭时光胶囊信',
                    child: SpringPressable(
                      key: const Key('capsule_reading_close_btn'),
                      onTap: () {
                        if (ModalRoute.of(context)?.isCurrent != true) return;
                        _highlightScope.clearFocus();
                        Navigator.of(context).pop(true);
                      },
                      borderRadius: 999,
                      rippleColor: Colors.white,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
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
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),

        // 可滚动高定信纸（平板/宽屏统一限宽 580dp 防拉爆，包裹 RepaintBoundary 供导出纪念长信图）
        Expanded(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 580),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: Stack(
                    children: <Widget>[
                      RepaintBoundary(
                        key: _letterBoundaryKey,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () {
                            if (_highlightScope.isFocusing) {
                              _highlightScope.clearFocus();
                            }
                          },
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
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Stack(
                                children: <Widget>[
                                  // 右下角永久淡雅「有机融蜡已破蜡火漆残印」（直接按颜色 alpha 绘制，零 saveLayer）
                                  Positioned(
                                    right: 0,
                                    bottom: 0,
                                    child: IgnorePointer(
                                      child: WaxSealMedallionWidget(
                                        key: const Key(
                                          'capsule_broken_wax_remnant',
                                        ),
                                        style: style,
                                        size: 58,
                                        brokenRemnant: true,
                                        opacity: 0.26,
                                      ),
                                    ),
                                  ),
                                  Column(
                                    crossAxisAlignment: CrossAxisAlignment.stretch,
                                    children: <Widget>[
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
                                          if (capsule.isOpenedEarly ||
                                              widget.isEarlyOpen)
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
                                      _buildCapsuleLetterBody(theme, capsule),
                                      if (safePhotos.isNotEmpty) ...<Widget>[
                                        const SizedBox(height: 18),
                                        Text(
                                          _exportingLetter
                                              ? '随信装裱的实体相纸'
                                              : '随信装裱的实体相纸（轻点看大图）',
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 11.2,
                                          ),
                                        ),
                                        const SizedBox(height: 10),
                                        Wrap(
                                          spacing: 10,
                                          runSpacing: 10,
                                          children: List<Widget>.generate(
                                            safePhotos.length,
                                            (idx) {
                                              final p = safePhotos[idx];
                                              final tileW = safePhotos.length == 1
                                                  ? (effectiveCanvasW - 90).clamp(
                                                      160.0,
                                                      260.0,
                                                    )
                                                  : ((effectiveCanvasW - 102) / 2)
                                                      .clamp(100.0, 160.0);
                                              return GestureDetector(
                                                key: ValueKey<String>(
                                                  'capsule_letter_photo_$idx',
                                                ),
                                                onTap: () =>
                                                    _openFullImagePreview(p),
                                                child: Container(
                                                  width: tileW,
                                                  padding: const EdgeInsets.fromLTRB(
                                                    6,
                                                    6,
                                                    6,
                                                    16,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: theme.isLight
                                                        ? theme.cardSurfaceBg
                                                        : const Color(0xFF2C2926),
                                                    borderRadius:
                                                        BorderRadius.circular(8),
                                                    border: Border.all(
                                                      color: theme.isLight
                                                          ? theme.cardBorderColor
                                                          : Colors.white.withValues(
                                                              alpha: 0.12,
                                                            ),
                                                      width: theme.cardBorderWidth,
                                                    ),
                                                    boxShadow: <BoxShadow>[
                                                      BoxShadow(
                                                        color: Colors.black
                                                            .withValues(
                                                          alpha: theme.isLight
                                                              ? 0.08
                                                              : 0.28,
                                                        ),
                                                        blurRadius: 10,
                                                        offset: const Offset(0, 4),
                                                      ),
                                                    ],
                                                  ),
                                                  child: AspectRatio(
                                                    aspectRatio: 4 / 3,
                                                    child: ClipRRect(
                                                      borderRadius:
                                                          BorderRadius.circular(4),
                                                      child: Image(
                                                        image: PhotoImageProviders
                                                            .stillForTier(
                                                          p,
                                                          tier: PhotoDecodeTier
                                                              .editorialCard,
                                                          logicalScreenWidth: tileW,
                                                          devicePixelRatio: dpr,
                                                        ),
                                                        fit: BoxFit.cover,
                                                        gaplessPlayback: true,
                                                        errorBuilder: (_, _, _) =>
                                                            ColoredBox(
                                                          color: theme
                                                              .surfaceSecondary,
                                                          child: Icon(
                                                            Icons.photo_outlined,
                                                            color:
                                                                theme.textSecondary,
                                                          ),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 22),
                                      Row(
                                        children: <Widget>[
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: <Widget>[
                                                Text(
                                                  '署名 · ${_resolveSignatureLabel(capsule)}',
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
                              if (capsule.hasVoiceNote) ...<Widget>[
                                const SizedBox(height: 16),
                                Divider(height: 1, color: theme.dividerColor),
                                const SizedBox(height: 14),
                                if (_exportingLetter)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(12),
                                      color: theme.surfaceSecondary,
                                      border: Border.all(
                                        color: theme.cardBorderColor,
                                        width: theme.cardBorderWidth,
                                      ),
                                    ),
                                    child: Row(
                                      children: <Widget>[
                                        Icon(
                                          Icons.graphic_eq_rounded,
                                          size: 16,
                                          color: theme.accent,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            '含一段 $voiceSeconds 秒留声珍藏',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  )
                                else
                                  VoiceNoteRecorderPlayerBar(
                                    key: const Key('capsule_reveal_voice_bar'),
                                    theme: theme,
                                    targetKey: 'capsule_${capsule.id}',
                                    note: capsule.voiceNote,
                                    readOnly: true,
                                    compact: compact,
                                  ),
                              ],
                            ],
                          ),
                        ),
                        ),
                      ),

                      // 第 5 拍收尾 45° 纸面轻掠柔光（独立极轻动画层，绝不触发阅读画布与正文重绘）
                      Positioned.fill(
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation: _revealCtrl,
                            builder: (context, _) {
                              if (_interactiveReadingReady) {
                                return const SizedBox.shrink();
                              }
                              final double sheenT =
                                  ((_revealCtrl.value - 0.86) / 0.14).clamp(
                                    0.0,
                                    1.0,
                                  );
                              if (sheenT <= 0.01 || sheenT >= 0.99) {
                                return const SizedBox.shrink();
                              }
                              return CustomPaint(
                                painter: _DiagonalSilkSheenPainter(
                                  progress: sheenT,
                                  tintColor: theme.isLight
                                      ? Colors.white
                                      : style.waxHighlight,
                                  peakAlpha: theme.isLight ? 0.24 : 0.14,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),

        // 底栏操作：收录附图 / 导出纪念长信图 / 分享（统一限宽 580dp 与信纸对齐）
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
              child: Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: <Widget>[
              if (safePhotos.isNotEmpty && widget.libraryStore != null)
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

/// 抽出前半段裁切器：允许信纸向上方自由伸出信封口，但绝不穿透信封底边。
class _EnvelopeMouthClipper extends CustomClipper<Rect> {
  const _EnvelopeMouthClipper({
    required this.extraTop,
    required this.bottomInset,
  });

  final double extraTop;
  final double bottomInset;

  @override
  Rect getClip(Size size) {
    return Rect.fromLTRB(
      -36,
      -extraTop,
      size.width + 36,
      size.height - bottomInset,
    );
  }

  @override
  bool shouldReclip(covariant _EnvelopeMouthClipper oldClipper) {
    return oldClipper.extraTop != extraTop ||
        oldClipper.bottomInset != bottomInset;
  }
}

/// 沿中心锯齿裂口将火漆印章物理一分为二。
class _WaxJaggedSplitClipper extends CustomClipper<Path> {
  const _WaxJaggedSplitClipper({required this.isLeft});

  final bool isLeft;

  @override
  Path getClip(Size size) {
    final w = size.width;
    final h = size.height;
    final seam = <Offset>[
      Offset(w * 0.54, 0),
      Offset(w * 0.44, h * 0.24),
      Offset(w * 0.56, h * 0.48),
      Offset(w * 0.45, h * 0.72),
      Offset(w * 0.53, h),
    ];
    final path = Path();
    if (isLeft) {
      path.moveTo(0, 0);
      for (final p in seam) {
        path.lineTo(p.dx, p.dy);
      }
      path.lineTo(0, h);
    } else {
      path.moveTo(w, 0);
      for (final p in seam) {
        path.lineTo(p.dx, p.dy);
      }
      path.lineTo(w, h);
    }
    path.close();
    return path;
  }

  @override
  bool shouldReclip(covariant _WaxJaggedSplitClipper oldClipper) =>
      oldClipper.isLeft != isLeft;
}

/// 暖金双层光晕冲击波 + 42 枚分层立体粒子（带阴影多边形蜡片 / 闪烁四角星芒 / 微光金尘）。
class _WaxShockwaveAndParticlePainter extends CustomPainter {
  const _WaxShockwaveAndParticlePainter({
    required this.particles,
    required this.progress,
    required this.waxColor,
    required this.highlightColor,
    required this.shadowColor,
    required this.emblemColor,
  });

  final List<WaxBurstParticle> particles;
  final double progress;
  final Color waxColor;
  final Color highlightColor;
  final Color shadowColor;
  final Color emblemColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (progress <= 0.0 || progress >= 1.0) return;
    final center = Offset(size.width / 2, size.height / 2);

    // 1) 暖金双层径向光晕冲击波
    final ringT = Curves.easeOutCubic.transform(
      (progress / 0.72).clamp(0.0, 1.0),
    );
    final ringFade = (1.0 - ringT).clamp(0.0, 1.0);
    if (ringFade > 0.01) {
      final glowRadius = 24.0 + ringT * 88.0;
      canvas.drawCircle(
        center,
        glowRadius,
        Paint()
          ..shader = RadialGradient(
            colors: <Color>[
              emblemColor.withValues(alpha: 0.34 * ringFade),
              highlightColor.withValues(alpha: 0.16 * ringFade),
              highlightColor.withValues(alpha: 0.0),
            ],
            stops: const <double>[0.0, 0.55, 1.0],
          ).createShader(Rect.fromCircle(center: center, radius: glowRadius)),
      );
      canvas.drawCircle(
        center,
        22.0 + ringT * 74.0,
        Paint()
          ..color = emblemColor.withValues(alpha: 0.58 * ringFade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (2.6 * ringFade).clamp(0.5, 2.6),
      );
      canvas.drawCircle(
        center,
        14.0 + ringT * 48.0,
        Paint()
          ..color = highlightColor.withValues(alpha: 0.42 * ringFade)
          ..style = PaintingStyle.stroke
          ..strokeWidth = (1.4 * ringFade).clamp(0.4, 1.4),
      );
    }

    // 2) 42 枚分层立体粒子
    final fade = (1.0 - Curves.easeIn.transform(
      ((progress - 0.18) / 0.82).clamp(0.0, 1.0),
    )).clamp(0.0, 1.0);

    for (final p in particles) {
      final tDrag = 1.0 - math.pow(1.0 - progress, 2.0 + p.drag).toDouble();
      final dx = math.cos(p.angle) * p.speed * tDrag;
      final dy = math.sin(p.angle) * p.speed * tDrag +
          0.5 * p.gravity * progress * progress;
      final pos = center + Offset(dx, dy);

      canvas.save();
      canvas.translate(pos.dx, pos.dy);

      switch (p.kind) {
        case WaxParticleKind.waxChip:
          canvas.rotate(p.spin * progress);
          final r = p.radius * (1.0 - 0.15 * progress);
          final poly = Path()
            ..moveTo(-r, -r * 0.45)
            ..lineTo(r * 0.65, -r * 0.92)
            ..lineTo(r * 1.05, r * 0.35)
            ..lineTo(r * 0.12, r * 0.96)
            ..lineTo(-r * 0.84, r * 0.52)
            ..close();
          // 微阴影增加立体厚度
          canvas.save();
          canvas.translate(1.2, 2.0);
          canvas.drawPath(
            poly,
            Paint()..color = shadowColor.withValues(alpha: 0.34 * fade),
          );
          canvas.restore();
          final chipColor = Color.lerp(waxColor, highlightColor, p.shadeMix * 0.6)!;
          canvas.drawPath(
            poly,
            Paint()..color = chipColor.withValues(alpha: fade),
          );
        case WaxParticleKind.fourPointStar:
          final twinkle =
              0.55 + 0.45 * math.sin(progress * math.pi * 6 + p.twinklePhase);
          canvas.rotate(p.spin * 0.35 * progress);
          final r = p.radius * (0.75 + 0.35 * twinkle);
          final inner = r * 0.26;
          final star = Path()
            ..moveTo(0, -r)
            ..quadraticBezierTo(inner, -inner, r, 0)
            ..quadraticBezierTo(inner, inner, 0, r)
            ..quadraticBezierTo(-inner, inner, -r, 0)
            ..quadraticBezierTo(-inner, -inner, 0, -r)
            ..close();
          canvas.drawPath(
            star,
            Paint()
              ..color = Color.lerp(emblemColor, highlightColor, 0.35)!
                  .withValues(alpha: fade * twinkle),
          );
        case WaxParticleKind.goldDust:
          final twinkle =
              0.6 + 0.4 * math.cos(progress * math.pi * 5 + p.twinklePhase);
          canvas.drawCircle(
            Offset.zero,
            p.radius * (1.0 - 0.3 * progress),
            Paint()
              ..color = emblemColor.withValues(alpha: fade * twinkle * 0.9),
          );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(covariant _WaxShockwaveAndParticlePainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

/// 信封定制内衬（几何菱格烫金细纹 + 掀开后由暗渐亮的开口暖光）。
class _EnvelopeInnerLinerPainter extends CustomPainter {
  const _EnvelopeInnerLinerPainter({
    required this.linerColor,
    required this.goldColor,
    required this.warmGlowStrength,
  });

  final Color linerColor;
  final Color goldColor;
  final double warmGlowStrength;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color.lerp(linerColor, Colors.black, 0.08)!,
            linerColor,
          ],
        ).createShader(Offset.zero & size),
    );

    // 极淡几何菱格烫金暗纹
    final patternPaint = Paint()
      ..color = goldColor.withValues(alpha: 0.16)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.65;
    const step = 18.0;
    for (double x = -size.height; x < size.width + size.height; x += step) {
      canvas.drawLine(
        Offset(x, 0),
        Offset(x + size.height, size.height),
        patternPaint,
      );
      canvas.drawLine(
        Offset(x + size.height, 0),
        Offset(x, size.height),
        patternPaint,
      );
    }

    // 掀盖后开口内部透出的暖金信纸光晕
    if (warmGlowStrength > 0.02) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(0.0, -0.55),
            radius: 0.85,
            colors: <Color>[
              goldColor.withValues(alpha: 0.28 * warmGlowStrength),
              Colors.white.withValues(alpha: 0.14 * warmGlowStrength),
              Colors.transparent,
            ],
          ).createShader(Offset.zero & size),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _EnvelopeInnerLinerPainter oldDelegate) {
    return oldDelegate.warmGlowStrength != warmGlowStrength ||
        oldDelegate.linerColor != linerColor;
  }
}

/// 高定信封前侧口袋：左右/底折翼 + 实时角度驱动的顶部封口投影软阴影 + 极细双线压凹工艺框 + 45° 丝绸斜光。
class _EnvelopeFrontPocketPainter extends CustomPainter {
  const _EnvelopeFrontPocketPainter({
    required this.paperColor,
    required this.borderColor,
    required this.goldTrimColor,
    required this.flapOpenProgress,
    required this.silkSheenPhase,
  });

  final Color paperColor;
  final Color borderColor;
  final Color goldTrimColor;
  final double flapOpenProgress;
  final double silkSheenPhase;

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
    final sideColor = Color.lerp(paperColor, Colors.black, 0.032)!;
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

    // 底部大三角折翼（柔和渐变纸感）
    final bottomFlap = Path()
      ..moveTo(0, h)
      ..lineTo(w * 0.5, h * 0.45)
      ..lineTo(w, h)
      ..close();
    canvas.drawPath(
      bottomFlap,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color.lerp(paperColor, Colors.white, 0.14)!,
            paperColor,
          ],
        ).createShader(Rect.fromLTWH(0, h * 0.45, w, h * 0.55)),
    );

    // 实时角度驱动的顶部封口投射软阴影（三层无模糊渐变叠加，0 MaskFilter.blur，120Hz 满帧）
    final shadowAlpha = (1.0 - flapOpenProgress * 1.45).clamp(0.0, 1.0);
    if (shadowAlpha > 0.01) {
      final dropOffset = 4.0 + flapOpenProgress * 14.0;
      for (final (double expand, double factor) in const <(double, double)>[
        (0.0, 0.085),
        (4.5, 0.045),
        (9.5, 0.02),
      ]) {
        final shadowPath = Path()
          ..moveTo(0, 0)
          ..lineTo(w, 0)
          ..lineTo(w * 0.5, h * 0.56 + dropOffset + expand)
          ..close();
        canvas.drawPath(
          shadowPath,
          Paint()..color = Colors.black.withValues(alpha: factor * shadowAlpha),
        );
      }
    }

    // 细腻折痕线
    final creasePaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75;
    canvas.drawLine(Offset(0, h), Offset(w * 0.5, h * 0.45), creasePaint);
    canvas.drawLine(Offset(w, h), Offset(w * 0.5, h * 0.45), creasePaint);

    // 极细内压凹双线工艺边框
    final innerInset = RRect.fromRectAndRadius(
      Rect.fromLTWH(6, 6, w - 12, h - 12),
      const Radius.circular(10),
    );
    canvas.drawRRect(
      innerInset,
      Paint()
        ..color = goldTrimColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6,
    );

    // 未破蜡态 45° 纸面丝绸斜光慢掠
    if (silkSheenPhase >= 0.0 && silkSheenPhase <= 1.0) {
      _paintDiagonalSheen(
        canvas,
        size,
        progress: silkSheenPhase,
        tintColor: Colors.white,
        peakAlpha: 0.18,
      );
    }

    canvas.restore();

    // 外描边与顶部微高光
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = borderColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.85,
    );
  }

  @override
  bool shouldRepaint(covariant _EnvelopeFrontPocketPainter oldDelegate) {
    return oldDelegate.flapOpenProgress != flapOpenProgress ||
        oldDelegate.silkSheenPhase != silkSheenPhase ||
        oldDelegate.paperColor != paperColor;
  }
}

/// 顶部 3D 三角封口（正面纸面压凹细线 + 内面几何烫金菱格纹 + 动态折痕光）。
class _EnvelopeTopFlapPainter extends CustomPainter {
  const _EnvelopeTopFlapPainter({
    required this.paperColor,
    required this.goldTrimColor,
    required this.sheenProgress,
    required this.isInner,
    required this.borderColor,
  });

  final Color paperColor;
  final Color goldTrimColor;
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
      ..lineTo(w * 0.535, h * 0.93)
      ..quadraticBezierTo(w * 0.5, h, w * 0.465, h * 0.93)
      ..close();

    if (!isInner) {
      canvas.drawShadow(path, Colors.black.withValues(alpha: 0.24), 7, false);
    }

    canvas.save();
    canvas.clipPath(path);
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color.lerp(paperColor, Colors.white, isInner ? 0.04 : 0.16)!,
            paperColor,
          ],
        ).createShader(Offset.zero & size),
    );

    // 翻过 90° 后在内面绘制精致烫金斜纹内衬
    if (isInner) {
      final linePaint = Paint()
        ..color = goldTrimColor.withValues(alpha: 0.22)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.65;
      for (double x = -h; x < w + h; x += 16) {
        canvas.drawLine(Offset(x, 0), Offset(x + h, h), linePaint);
        canvas.drawLine(Offset(x + h, 0), Offset(x, h), linePaint);
      }
    } else {
      // 正面极细 V 形工艺压线
      final trim = Path()
        ..moveTo(10, 6)
        ..lineTo(w - 10, 6)
        ..lineTo(w * 0.5, h * 0.87)
        ..close();
      canvas.drawPath(
        trim,
        Paint()
          ..color = goldTrimColor.withValues(alpha: 0.30)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6,
      );
    }

    // 翻盖过程折痕流光
    if (sheenProgress > 0.02 && sheenProgress < 0.98) {
      final sheenAlpha = math.sin(sheenProgress * math.pi) * 0.26;
      canvas.drawPath(
        path,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              Colors.white.withValues(alpha: sheenAlpha),
              Colors.transparent,
              Colors.black.withValues(alpha: sheenAlpha * 0.35),
            ],
          ).createShader(Offset.zero & size),
      );
    }
    canvas.restore();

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

void _paintDiagonalSheen(
  Canvas canvas,
  Size size, {
  required double progress,
  required Color tintColor,
  required double peakAlpha,
}) {
  final bandCenter = ui.lerpDouble(-0.5, 1.5, progress)!;
  final paint = Paint()
    ..shader = LinearGradient(
      begin: Alignment(bandCenter - 0.42, -1.0),
      end: Alignment(bandCenter + 0.42, 1.0),
      colors: <Color>[
        tintColor.withValues(alpha: 0.0),
        tintColor.withValues(alpha: peakAlpha),
        tintColor.withValues(alpha: 0.0),
      ],
      stops: const <double>[0.0, 0.5, 1.0],
    ).createShader(Offset.zero & size);
  canvas.drawRect(Offset.zero & size, paint);
}

class _DiagonalSilkSheenPainter extends CustomPainter {
  const _DiagonalSilkSheenPainter({
    required this.progress,
    required this.tintColor,
    required this.peakAlpha,
  });

  final double progress;
  final Color tintColor;
  final double peakAlpha;

  @override
  void paint(Canvas canvas, Size size) {
    _paintDiagonalSheen(
      canvas,
      size,
      progress: progress,
      tintColor: tintColor,
      peakAlpha: peakAlpha,
    );
  }

  @override
  bool shouldRepaint(covariant _DiagonalSilkSheenPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}

/// 真实手压融蜡立体火漆画笔（多谐波二次贝塞尔有机溢边 + 厚唇斜角 + 内凹印盘双环 + 立体浮雕纹样 + 45° 镜面扫光 + 树枝状发光裂纹）。
class _WaxSealPainter extends CustomPainter {
  const _WaxSealPainter({
    required this.style,
    required this.crackProgress,
    required this.brokenRemnant,
    required this.shimmerPhase,
    required this.showSplitEdgeGlow,
    this.opacity = 1.0,
  });

  final WaxSealStyle style;
  final double crackProgress;
  final bool brokenRemnant;
  final double shimmerPhase;
  final bool showSplitEdgeGlow;
  final double opacity;

  Color _tint(Color color, [double alphaMultiplier = 1.0]) {
    return color.withValues(
      alpha: (color.a * alphaMultiplier * opacity).clamp(0.0, 1.0),
    );
  }

  Path _buildOrganicWaxPath(Offset center, double baseRadius) {
    const sampleCount = 24;
    final pts = <Offset>[];
    for (var i = 0; i < sampleCount; i++) {
      final theta = (i / sampleCount) * math.pi * 2;
      final organic = 1.0 +
          0.056 * math.sin(theta * 3 + 0.55) +
          0.038 * math.cos(theta * 5 - 0.72) +
          0.022 * math.sin(theta * 7 + 1.15) +
          0.015 * math.cos(theta * 2 + 0.3);
      final r = baseRadius * organic;
      pts.add(
        Offset(
          center.dx + math.cos(theta) * r,
          center.dy + math.sin(theta) * r,
        ),
      );
    }
    // 二次贝塞尔中点平滑闭合，呈现出真正融化蜡液的自然厚唇曲率
    final path = Path();
    final firstMid = Offset(
      (pts.last.dx + pts.first.dx) / 2,
      (pts.last.dy + pts.first.dy) / 2,
    );
    path.moveTo(firstMid.dx, firstMid.dy);
    for (var i = 0; i < sampleCount; i++) {
      final cur = pts[i];
      final next = pts[(i + 1) % sampleCount];
      final mid = Offset((cur.dx + next.dx) / 2, (cur.dy + next.dy) / 2);
      path.quadraticBezierTo(cur.dx, cur.dy, mid.dx, mid.dy);
    }
    path.close();
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.shortestSide * 0.44;
    final waxPath = _buildOrganicWaxPath(center, radius);

    // 残印模式裁去一角保留真实有机碎边
    if (brokenRemnant) {
      canvas.save();
      final clip = Path()
        ..addRect(Offset.zero & size)
        ..addOval(
          Rect.fromCircle(
            center: center + Offset(radius * 0.58, -radius * 0.46),
            radius: radius * 0.50,
          ),
        );
      clip.fillType = PathFillType.evenOdd;
      canvas.clipPath(clip);
    }

    // 1) 实体落地软阴影（低透明残印跳过落地阴影避免叠影）
    if (opacity >= 0.5) {
      canvas.drawShadow(
        waxPath,
        _tint(style.waxShadow, 0.62),
        6.5,
        false,
      );
    }

    // 2) 外层厚唇融蜡基底（立体径向光照）
    canvas.drawPath(
      waxPath,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.38, -0.38),
          radius: 1.05,
          colors: <Color>[
            _tint(Color.lerp(style.waxHighlight, Colors.white, 0.24)!),
            _tint(style.waxHighlight),
            _tint(style.waxColor),
            _tint(style.waxShadow),
          ],
          stops: const <double>[0.0, 0.26, 0.68, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius * 1.15)),
    );

    // 3) 融蜡外沿高光唇线（左上亮、右下暗）
    canvas.drawPath(
      waxPath,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            _tint(Colors.white, 0.42),
            Colors.transparent,
            _tint(style.waxShadow, 0.55),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius * 1.1))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6,
    );

    // 4) 内凹印盘（铜章压印出的下沉质感）
    final discRadius = radius * 0.72;
    canvas.drawCircle(
      center,
      discRadius,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(0.28, 0.28),
          radius: 0.95,
          colors: <Color>[
            _tint(Color.lerp(style.waxColor, style.waxHighlight, 0.25)!),
            _tint(style.waxColor),
            _tint(Color.lerp(style.waxColor, style.waxShadow, 0.48)!),
          ],
          stops: const <double>[0.0, 0.62, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: discRadius)),
    );

    // 双线凹环斜角高光与暗影
    canvas.drawCircle(
      center,
      discRadius,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            _tint(style.waxShadow, 0.65),
            Colors.transparent,
            _tint(style.waxHighlight, 0.65),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: discRadius))
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.8,
    );
    canvas.drawCircle(
      center,
      discRadius * 0.87,
      Paint()
        ..color = _tint(style.emblemColor, 0.32)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.7,
    );

    // 5) 双层立体浮雕纹样（暗影底托 + 主高光浮雕）
    canvas.save();
    canvas.translate(0.7, 0.9);
    _drawEmblem(
      canvas,
      center,
      radius * 0.39,
      _tint(style.waxShadow, 0.55),
      1.8,
    );
    canvas.restore();
    _drawEmblem(
      canvas,
      center,
      radius * 0.39,
      _tint(style.emblemColor, 0.92),
      1.55,
    );

    // 6) 45° 镜面高光扫光（严格裁切在有机蜡边内部）
    if (shimmerPhase >= 0.0 && shimmerPhase <= 1.0) {
      canvas.save();
      canvas.clipPath(waxPath);
      _paintDiagonalSheen(
        canvas,
        size,
        progress: shimmerPhase,
        tintColor: Colors.white,
        peakAlpha: 0.34 * opacity,
      );
      canvas.restore();
    }

    // 7) 树枝状发光裂纹蔓延（含核心劈裂线 + 次级分叉）
    final effectiveCrack = brokenRemnant ? 0.88 : crackProgress;
    if (effectiveCrack > 0.02) {
      final glowPaint = Paint()
        ..color = _tint(style.emblemColor, 0.42 * effectiveCrack)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.6
        ..strokeCap = StrokeCap.round;
      final crackPaint = Paint()
        ..color = _tint(style.waxShadow, 0.94)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.65
        ..strokeCap = StrokeCap.round;
      final coreLightPaint = Paint()
        ..color = _tint(Colors.white, 0.72 * effectiveCrack)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..strokeCap = StrokeCap.round;

      final branches = <List<Offset>>[
        // 主竖向锯齿劈裂主干（对齐 _WaxJaggedSplitClipper）
        <Offset>[
          center,
          center + Offset(-radius * 0.14, -radius * 0.48),
          center + Offset(radius * 0.09, -radius * 0.96),
        ],
        <Offset>[
          center,
          center + Offset(-radius * 0.12, radius * 0.44),
          center + Offset(radius * 0.06, radius * 0.96),
        ],
        // 左右分叉树枝裂纹
        <Offset>[
          center + Offset(-radius * 0.08, -radius * 0.22),
          center + Offset(-radius * 0.45, -radius * 0.32),
          center + Offset(-radius * 0.84, -radius * 0.18),
        ],
        <Offset>[
          center + Offset(radius * 0.06, -radius * 0.10),
          center + Offset(radius * 0.46, -radius * 0.24),
          center + Offset(radius * 0.86, -radius * 0.42),
        ],
        <Offset>[
          center + Offset(-radius * 0.04, radius * 0.24),
          center + Offset(-radius * 0.44, radius * 0.42),
          center + Offset(-radius * 0.78, radius * 0.62),
        ],
        <Offset>[
          center + Offset(radius * 0.04, radius * 0.18),
          center + Offset(radius * 0.42, radius * 0.36),
          center + Offset(radius * 0.74, radius * 0.56),
        ],
      ];

      for (final pts in branches) {
        final seg1 = (effectiveCrack * 1.9).clamp(0.0, 1.0);
        final seg2 = ((effectiveCrack - 0.38) / 0.62).clamp(0.0, 1.0);
        final p1 = Offset.lerp(pts[0], pts[1], seg1)!;
        final p2 = Offset.lerp(pts[1], pts[2], seg2)!;
        final path = Path()
          ..moveTo(pts[0].dx, pts[0].dy)
          ..lineTo(p1.dx, p1.dy);
        if (seg2 > 0.0) {
          path.lineTo(p2.dx, p2.dy);
        }
        if (!brokenRemnant) {
          canvas.drawPath(path, glowPaint);
        }
        canvas.drawPath(path, crackPaint);
        if (!brokenRemnant || showSplitEdgeGlow) {
          canvas.drawPath(path, coreLightPaint);
        }
      }
    }

    if (brokenRemnant) {
      canvas.restore();
    }
  }

  void _drawEmblem(
    Canvas canvas,
    Offset c,
    double r,
    Color color,
    double strokeWidth,
  ) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (style) {
      case WaxSealStyle.amberHearts:
        _drawMiniHeart(canvas, c + Offset(-r * 0.22, 0), r * 0.56, stroke);
        _drawMiniHeart(canvas, c + Offset(r * 0.24, 0), r * 0.56, stroke);
      case WaxSealStyle.crimsonSea:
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
        oldDelegate.brokenRemnant != brokenRemnant ||
        oldDelegate.shimmerPhase != shimmerPhase ||
        oldDelegate.showSplitEdgeGlow != showSplitEdgeGlow ||
        oldDelegate.opacity != opacity;
  }
}
