import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/memory_interaction_store.dart';
import '../services/photo_warmup_service.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../services/wakelock_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/silk_shader_canvas.dart';
import '../widgets/spring_pressable.dart';

enum _PlaybackStage { intro, playing, ending }

enum MemoryStylePreset {
  warmFilm('暖光胶片'),
  liquidDream('液态梦境'),
  polaroid('复古拍立得');

  const MemoryStylePreset(this.label);
  final String label;
}

/// 放映模式 · V3 双模式电影剧场：
/// - 宽银幕电影（Speed-Ramp 变速运镜 + 2.35:1 遮幅黑边 + 逐字柔焦显影字幕）
/// - 复古拍立得桌面剧场（弧线飞入落桌堆叠 + 第 9 张播完展开 3×3 拍立得回忆墙）
class MemoryPlayerPage extends StatefulWidget {
  const MemoryPlayerPage({
    super.key,
    required this.album,
    required this.store,
    this.originOffset,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;
  final Offset? originOffset;

  @override
  State<MemoryPlayerPage> createState() => _MemoryPlayerPageState();
}

class _MemoryPlayerPageState extends State<MemoryPlayerPage>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  static const int _introDurationMs = 1500;
  static const int _photoDurationMs = 4000;
  static const int _crossFadeMs = 520;

  late final Ticker _ticker;
  late final AnimationController _revealController;
  Duration? _lastTickElapsed;
  Timer? _hudHideTimer;

  _PlaybackStage _stage = _PlaybackStage.intro;
  MemoryStylePreset _stylePreset = MemoryStylePreset.warmFilm;
  int _stageElapsedMs = 0;
  int _currentIndex = 0;
  int? _outgoingIndex;
  int _fadeElapsedMs = _crossFadeMs;
  int _replayEpoch = 0;

  bool _userPaused = false;
  bool _holdPaused = false;
  bool _backgroundPaused = false;
  bool _hudVisible = true;

  bool get _isPaused => _userPaused || _holdPaused || _backgroundPaused;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TiltSensorService.instance.attach();
    unawaited(WakelockService.enable());
    unawaited(SoundService.instance.startAmbient());
    _enterImmersiveMode();

    _revealController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 420),
    );
    _ticker = createTicker(_onTick)..start();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      if (MediaQuery.disableAnimationsOf(context)) {
        _revealController.value = 1.0;
      } else {
        _revealController.forward();
      }
      _precachePhotoAt(0);
      if (widget.album.photos.length > 1) {
        _precachePhotoAt(1);
      }
      unawaited(PhotoWarmupService.warmupPolaroidTheater(context, widget.album));
    });
  }

  @override
  void dispose() {
    _hudHideTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    TiltSensorService.instance.detach();
    _ticker.dispose();
    _revealController.dispose();
    unawaited(SoundService.instance.stopAmbient());
    unawaited(WakelockService.disable());
    _restoreSystemUi();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      unawaited(SoundService.instance.pauseAmbient());
      if (!_backgroundPaused && _stage != _PlaybackStage.ending) {
        _hudHideTimer?.cancel();
        setState(() {
          _backgroundPaused = true;
          _userPaused = true;
          _hudVisible = true;
          _lastTickElapsed = null;
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!_isPaused) {
        unawaited(SoundService.instance.resumeAmbient());
      }
      if (_backgroundPaused) {
        setState(() {
          _backgroundPaused = false;
        });
      }
    }
  }

  void _enterImmersiveMode() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } catch (_) {
      // 测试环境忽略
    }
  }

  void _restoreSystemUi() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 忽略异常
    }
  }

  void _precachePhotoAt(int index) {
    if (index < 0 || index >= widget.album.photos.length || !mounted) {
      return;
    }
    final media = MediaQuery.of(context);
    final provider = PhotoImageProviders.fullScreen(
      widget.album.photos[index].assetPath,
      logicalScreenWidth: media.size.width,
      devicePixelRatio: media.devicePixelRatio,
    );
    unawaited(precacheImage(provider, context));
  }

  void _scheduleHudAutoHide({int delayMs = 2000}) {
    _hudHideTimer?.cancel();
    if (_stage != _PlaybackStage.playing || _isPaused) {
      return;
    }
    _hudHideTimer = Timer(Duration(milliseconds: delayMs), () {
      if (mounted && _stage == _PlaybackStage.playing && !_isPaused) {
        setState(() => _hudVisible = false);
      }
    });
  }

  void _wakeHud() {
    if (!_hudVisible) {
      setState(() => _hudVisible = true);
    }
    _scheduleHudAutoHide(delayMs: 3000);
  }

  void _onTick(Duration elapsed) {
    if (!mounted) {
      return;
    }
    if (_isPaused || _stage == _PlaybackStage.ending) {
      _lastTickElapsed = elapsed;
      return;
    }

    final previous = _lastTickElapsed;
    _lastTickElapsed = elapsed;
    if (previous == null) {
      return;
    }

    final deltaMs = (elapsed - previous).inMilliseconds.clamp(0, 2000);
    if (deltaMs <= 0) {
      return;
    }

    setState(() {
      _stageElapsedMs += deltaMs;

      if (_stage == _PlaybackStage.intro) {
        if (_stageElapsedMs >= _introDurationMs) {
          _stage = _PlaybackStage.playing;
          _stageElapsedMs = 0;
          _currentIndex = 0;
          _outgoingIndex = null;
          _fadeElapsedMs = _crossFadeMs;
          _playTransitionCue();
          _precachePhotoAt(1);
          _scheduleHudAutoHide(delayMs: 2000);
        }
        return;
      }

      if (_outgoingIndex != null) {
        _fadeElapsedMs += deltaMs;
        if (_fadeElapsedMs >= _crossFadeMs) {
          _outgoingIndex = null;
          _fadeElapsedMs = _crossFadeMs;
        }
      }

      if (_stage == _PlaybackStage.playing &&
          _stageElapsedMs >= _photoDurationMs) {
        if (_currentIndex + 1 < widget.album.photos.length) {
          _outgoingIndex = _currentIndex;
          _currentIndex += 1;
          _stageElapsedMs = 0;
          _fadeElapsedMs = 0;
          _playTransitionCue();
          _precachePhotoAt(_currentIndex + 1);
        } else {
          _outgoingIndex = null;
          _fadeElapsedMs = _crossFadeMs;
          _stage = _PlaybackStage.ending;
          _stageElapsedMs = 0;
          _hudHideTimer?.cancel();
          _hudVisible = true;
        }
      }
    });
  }

  void _playTransitionCue() {
    if (_stylePreset == MemoryStylePreset.polaroid) {
      unawaited(SoundService.instance.playSfx(AppSoundEffect.shutter));
      V3HapticsBridge.trigger('polaroid_drop');
    }
  }

  void _toggleUserPause() {
    setState(() {
      _userPaused = !_userPaused;
      _lastTickElapsed = null;
      if (_userPaused) {
        _hudVisible = true;
        _hudHideTimer?.cancel();
      } else {
        _scheduleHudAutoHide(delayMs: 2200);
      }
    });
    if (_isPaused) {
      unawaited(SoundService.instance.pauseAmbient());
    } else {
      unawaited(SoundService.instance.resumeAmbient());
    }
  }

  void _switchStyle(MemoryStylePreset preset) {
    if (_stylePreset == preset) {
      return;
    }
    V3HapticsBridge.trigger('glass_switch');
    unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    setState(() {
      _stylePreset = preset;
      _hudVisible = true;
    });
    _scheduleHudAutoHide(delayMs: 3000);
  }

  void _jumpRelative(int delta) {
    if (_stage != _PlaybackStage.playing) {
      return;
    }
    final nextIndex = _currentIndex + delta;
    if (nextIndex < 0 || nextIndex >= widget.album.photos.length) {
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _outgoingIndex = _currentIndex;
      _currentIndex = nextIndex;
      _stageElapsedMs = 0;
      _fadeElapsedMs = 0;
      _lastTickElapsed = null;
    });
    _playTransitionCue();
    _precachePhotoAt(nextIndex + 1);
  }

  void _replay() {
    V3HapticsBridge.trigger('glass_switch');
    _hudHideTimer?.cancel();
    setState(() {
      _stage = _PlaybackStage.intro;
      _stageElapsedMs = 0;
      _currentIndex = 0;
      _outgoingIndex = null;
      _fadeElapsedMs = _crossFadeMs;
      _userPaused = false;
      _holdPaused = false;
      _backgroundPaused = false;
      _hudVisible = true;
      _replayEpoch += 1;
      _lastTickElapsed = null;
    });
    unawaited(SoundService.instance.resumeAmbient());
  }

  void _closePlayer() {
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final reduceMotion = media.disableAnimations;
    final photos = widget.album.photos;
    if (photos.isEmpty) {
      return Scaffold(
        backgroundColor: AppTheme.obsidianDeep,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                '这本相册里还没有照片可以放映',
                style: AppTheme.chapterQuoteStyle.copyWith(
                  color: AppTheme.textPrimary,
                ),
              ),
              const SizedBox(height: 16),
              TextButton(
                onPressed: _closePlayer,
                child: const Text('返回相册'),
              ),
            ],
          ),
        ),
      );
    }

    final currentPhoto = photos[_currentIndex.clamp(0, photos.length - 1)];
    final PhotoItem? outgoingPhoto =
        (_outgoingIndex != null && _outgoingIndex! < photos.length)
            ? photos[_outgoingIndex!]
            : null;

    final double fadeProgress = _outgoingIndex == null
        ? 1.0
        : (_fadeElapsedMs / _crossFadeMs).clamp(0.0, 1.0);

    final PhotoItem ambientPhoto = _stage == _PlaybackStage.intro
        ? (widget.album.coverPhotoOrNull ?? currentPhoto)
        : currentPhoto;
    final theme = AdaptivePhotoTheme.fromPhoto(ambientPhoto);
    final bool showHud = _stage == _PlaybackStage.intro ||
        _stage == _PlaybackStage.ending ||
        _isPaused ||
        _hudVisible;

    return PopScope(
      canPop: true,
      child: AnimatedBuilder(
        animation: _revealController,
        builder: (context, child) {
          final double revealT = reduceMotion
              ? 1.0
              : Curves.easeOutCubic.transform(_revealController.value);
          if (revealT >= 0.995) {
            return child!;
          }
          final origin = widget.originOffset ??
              Offset(media.size.width * 0.85, media.size.height * 0.55);
          return ClipPath(
            clipper: _CircularRevealClipper(
              center: origin,
              progress: revealT,
            ),
            child: child,
          );
        },
        child: Scaffold(
          backgroundColor: AppTheme.obsidianDeep,
          body: ValueListenableBuilder<Offset>(
            valueListenable: TiltSensorService.instance.tilt,
            builder: (context, tilt, _) {
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _wakeHud,
                onLongPressStart: (_) {
                  if (_stage != _PlaybackStage.ending) {
                    _hudHideTimer?.cancel();
                    setState(() {
                      _holdPaused = true;
                      _hudVisible = true;
                      _lastTickElapsed = null;
                    });
                  }
                },
                onLongPressEnd: (_) {
                  if (_holdPaused) {
                    setState(() {
                      _holdPaused = false;
                      _lastTickElapsed = null;
                    });
                    _scheduleHudAutoHide(delayMs: 2000);
                  }
                },
                onLongPressCancel: () {
                  if (_holdPaused) {
                    setState(() {
                      _holdPaused = false;
                      _lastTickElapsed = null;
                    });
                    _scheduleHudAutoHide(delayMs: 2000);
                  }
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    // 1. V4 随图自适应 GPU 流光丝绸底布
                    SilkShaderCanvas(
                      theme: theme,
                      tilt: tilt,
                      tyndallIntensity:
                          _stylePreset == MemoryStylePreset.warmFilm
                              ? 0.72
                              : 0.45,
                    ),

                    // 2. 暖光/液态梦境浮动光斑氛围
                    if (!reduceMotion &&
                        _stylePreset != MemoryStylePreset.polaroid)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: _BokehParticlesLayer(
                            paused:
                                _isPaused || _stage == _PlaybackStage.ending,
                            tintColor: theme.accent,
                          ),
                        ),
                      ),

                    // 3. 主剧场舞台：片头 / 宽银幕剧场 / 拍立得剧场与 3×3 拼墙收尾
                    if (_stage == _PlaybackStage.intro)
                      _IntroOverlay(
                        album: widget.album,
                        elapsedMs: _stageElapsedMs,
                        totalMs: _introDurationMs,
                        reduceMotion: reduceMotion,
                      )
                    else if (_stylePreset == MemoryStylePreset.polaroid)
                      Positioned.fill(
                        child: _PolaroidTheaterStage(
                          photos: photos,
                          currentIndex: _currentIndex,
                          stageElapsedMs: _stageElapsedMs,
                          isEnding: _stage == _PlaybackStage.ending,
                          reduceMotion: reduceMotion,
                          logicalWidth: media.size.width,
                          devicePixelRatio: media.devicePixelRatio,
                          replayEpoch: _replayEpoch,
                        ),
                      )
                    else
                      ..._buildWidescreenLayers(
                        media: media,
                        currentPhoto: currentPhoto,
                        outgoingPhoto: outgoingPhoto,
                        fadeProgress: fadeProgress,
                        reduceMotion: reduceMotion,
                        tilt: tilt,
                      ),

                    // 2.35:1 电影上下遮幅黑边（仅宽银幕模式）
                    if (_stage != _PlaybackStage.intro &&
                        _stylePreset != MemoryStylePreset.polaroid) ...<Widget>[
                      _LetterboxBar(
                        alignment: Alignment.topCenter,
                        height: _stage == _PlaybackStage.ending
                            ? media.size.height * 0.08
                            : media.size.height * 0.11,
                        reduceMotion: reduceMotion,
                      ),
                      _LetterboxBar(
                        alignment: Alignment.bottomCenter,
                        height: _stage == _PlaybackStage.ending
                            ? media.size.height * 0.08
                            : media.size.height * 0.11,
                        reduceMotion: reduceMotion,
                      ),
                    ],

                    // 左右边缘轻点切换上一张/下一张
                    if (_stage == _PlaybackStage.playing) ...<Widget>[
                      Positioned(
                        left: 0,
                        top: 110,
                        bottom: 120,
                        width: 60,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () => _jumpRelative(-1),
                        ),
                      ),
                      Positioned(
                        right: 0,
                        top: 110,
                        bottom: 120,
                        width: 60,
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () => _jumpRelative(1),
                        ),
                      ),
                    ],

                    // 4. 宽银幕逐字柔焦显影字幕
                    if (_stage == _PlaybackStage.playing &&
                        _stylePreset != MemoryStylePreset.polaroid)
                      Positioned(
                        left: 24,
                        right: 24,
                        bottom: media.size.height * 0.12 + 12,
                        child: IgnorePointer(
                          child: Center(
                            child: _FocusRevealSubtitle(
                              key: ValueKey<String>(
                                'sub_${currentPhoto.id}_$_replayEpoch',
                              ),
                              text:
                                  '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                              elapsedMs: _stageElapsedMs,
                              reduceMotion: reduceMotion,
                            ),
                          ),
                        ),
                      ),

                    // 5. 收尾遮罩、总诗句与晶莹圆形重播按钮
                    if (_stage == _PlaybackStage.ending)
                      _EndingOverlay(
                        album: widget.album,
                        totalHearts: widget.store.totalHearts(widget.album),
                        onReplay: _replay,
                        onClose: _closePlayer,
                        reduceMotion: reduceMotion,
                      ),

                    // 6. 顶部 2 秒自动隐栏控制条
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        ignoring: !showHud,
                        child: AnimatedOpacity(
                          opacity: showHud ? 1.0 : 0.0,
                          duration: Duration(milliseconds: reduceMotion ? 80 : 280),
                          child: SafeArea(
                            bottom: false,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: LiquidGlassContainer(
                                        borderRadius: 999,
                                        isDark: true,
                                        blurSigma: 14,
                                        tilt: tilt,
                                        padding: const EdgeInsets.all(4),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: MemoryStylePreset.values
                                              .map((preset) {
                                            final selected =
                                                _stylePreset == preset;
                                            return GestureDetector(
                                              onTap: () =>
                                                  _switchStyle(preset),
                                              child: AnimatedContainer(
                                                duration: const Duration(
                                                  milliseconds: 200,
                                                ),
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 9,
                                                  vertical: 5,
                                                ),
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                    999,
                                                  ),
                                                  gradient: selected
                                                      ? LinearGradient(
                                                          colors: <Color>[
                                                            theme.accent
                                                                .withValues(
                                                              alpha: 0.78,
                                                            ),
                                                            theme.accentSoft
                                                                .withValues(
                                                              alpha: 0.45,
                                                            ),
                                                          ],
                                                        )
                                                      : null,
                                                ),
                                                child: Text(
                                                  preset.label,
                                                  style: TextStyle(
                                                    fontSize: 11.5,
                                                    color: selected
                                                        ? AppTheme.textPrimary
                                                        : AppTheme.textSecondary,
                                                  ),
                                                ),
                                              ),
                                            );
                                          }).toList(growable: false),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  ValueListenableBuilder<bool>(
                                    valueListenable:
                                        SoundService.instance.isMuted,
                                    builder: (context, muted, _) {
                                      return _HudIconButton(
                                        tooltip: muted ? '取消静音' : '静音',
                                        icon: muted
                                            ? Icons.volume_off_rounded
                                            : Icons.volume_up_rounded,
                                        onPressed: () {
                                          SoundService.instance.toggleMute();
                                          _wakeHud();
                                        },
                                      );
                                    },
                                  ),
                                  const SizedBox(width: 4),
                                  if (_stage == _PlaybackStage.playing) ...<Widget>[
                                    _HudIconButton(
                                      tooltip: _userPaused ? '继续' : '暂停',
                                      icon: _userPaused
                                          ? Icons.play_arrow_rounded
                                          : Icons.pause_rounded,
                                      onPressed: _toggleUserPause,
                                    ),
                                    const SizedBox(width: 4),
                                  ],
                                  _HudIconButton(
                                    tooltip: '关闭回忆放映',
                                    icon: Icons.close_rounded,
                                    onPressed: _closePlayer,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    if (_isPaused && _stage == _PlaybackStage.playing)
                      Positioned(
                        top: media.padding.top + 64,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: LiquidGlassContainer(
                            borderRadius: 999,
                            isDark: true,
                            blurSigma: 12,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            child: const Text(
                              '已暂停',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.viewerFg,
                                letterSpacing: 1.5,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  List<Widget> _buildWidescreenLayers({
    required MediaQueryData media,
    required PhotoItem currentPhoto,
    required PhotoItem? outgoingPhoto,
    required double fadeProgress,
    required bool reduceMotion,
    required Offset tilt,
  }) {
    final fadeCurve = Curves.easeInOut.transform(fadeProgress);
    final List<Widget> layers = <Widget>[];

    if (outgoingPhoto != null) {
      layers.add(
        Positioned.fill(
          key: ValueKey<String>(
            'out_${outgoingPhoto.id}_$_replayEpoch',
          ),
          child: Opacity(
            opacity: (1.0 - fadeCurve).clamp(0.0, 1.0),
            child: _SpeedRampCinemaLayer(
              key: ValueKey<String>(
                'cinema_${outgoingPhoto.id}_$_replayEpoch',
              ),
              photo: outgoingPhoto,
              index: _outgoingIndex!,
              stylePreset: _stylePreset,
              paused: _isPaused,
              reduceMotion: reduceMotion,
              tilt: tilt,
              logicalWidth: media.size.width,
              devicePixelRatio: media.devicePixelRatio,
            ),
          ),
        ),
      );
    }

    layers.add(
      Positioned.fill(
        key: ValueKey<String>(
          'in_${currentPhoto.id}_$_replayEpoch',
        ),
        child: Opacity(
          opacity: outgoingPhoto != null ? fadeCurve : 1.0,
          child: _SpeedRampCinemaLayer(
            key: ValueKey<String>(
              'cinema_${currentPhoto.id}_$_replayEpoch',
            ),
            photo: currentPhoto,
            index: _currentIndex,
            stylePreset: _stylePreset,
            paused: _isPaused,
            reduceMotion: reduceMotion,
            tilt: tilt,
            logicalWidth: media.size.width,
            devicePixelRatio: media.devicePixelRatio,
          ),
        ),
      ),
    );

    if (!reduceMotion && outgoingPhoto != null) {
      layers.add(
        Positioned.fill(
          child: IgnorePointer(
            child: _WarmLightLeakTransition(
              stylePreset: _stylePreset,
              fadeProgress: fadeProgress,
            ),
          ),
        ),
      );
    }

    return layers;
  }
}

class _CircularRevealClipper extends CustomClipper<Path> {
  const _CircularRevealClipper({
    required this.center,
    required this.progress,
  });

  final Offset center;
  final double progress;

  @override
  Path getClip(Size size) {
    final maxDx = math.max(center.dx, size.width - center.dx);
    final maxDy = math.max(center.dy, size.height - center.dy);
    final maxRadius = math.sqrt(maxDx * maxDx + maxDy * maxDy);
    final radius = 28.0 + (maxRadius - 28.0) * progress;
    return Path()..addOval(Rect.fromCircle(center: center, radius: radius));
  }

  @override
  bool shouldReclip(covariant _CircularRevealClipper oldClipper) {
    return oldClipper.progress != progress || oldClipper.center != center;
  }
}

class _LetterboxBar extends StatelessWidget {
  const _LetterboxBar({
    required this.alignment,
    required this.height,
    required this.reduceMotion,
  });

  final Alignment alignment;
  final double height;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: IgnorePointer(
        child: AnimatedContainer(
          duration: Duration(milliseconds: reduceMotion ? 80 : 420),
          curve: Curves.easeOutCubic,
          width: double.infinity,
          height: height,
          color: const Color(0xFF070509),
        ),
      ),
    );
  }
}

class _HudIconButton extends StatelessWidget {
  const _HudIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(
        minimumSize: const Size(36, 36),
        fixedSize: const Size(36, 36),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: Colors.black.withValues(alpha: 0.34),
        foregroundColor: AppTheme.viewerFg,
      ),
      icon: Icon(icon, size: 18),
    );
  }
}

/// 宽银幕 Speed-Ramp 电影变速运镜层：
/// 保留独立 AnimationController，淡出退场时持续稳定运行绝不回弹。
class _SpeedRampCinemaLayer extends StatefulWidget {
  const _SpeedRampCinemaLayer({
    super.key,
    required this.photo,
    required this.index,
    required this.stylePreset,
    required this.paused,
    required this.reduceMotion,
    required this.tilt,
    required this.logicalWidth,
    required this.devicePixelRatio,
  });

  final PhotoItem photo;
  final int index;
  final MemoryStylePreset stylePreset;
  final bool paused;
  final bool reduceMotion;
  final Offset tilt;
  final double logicalWidth;
  final double devicePixelRatio;

  @override
  State<_SpeedRampCinemaLayer> createState() => _SpeedRampCinemaLayerState();
}

class _SpeedRampCinemaLayerState extends State<_SpeedRampCinemaLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motionController;

  @override
  void initState() {
    super.initState();
    _motionController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 4200),
    );
    if (!widget.reduceMotion && !widget.paused) {
      _motionController.forward();
    } else if (widget.reduceMotion) {
      _motionController.value = 1.0;
    }
  }

  @override
  void didUpdateWidget(covariant _SpeedRampCinemaLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reduceMotion) {
      _motionController.value = 1.0;
      return;
    }
    if (widget.paused != oldWidget.paused) {
      if (widget.paused) {
        _motionController.stop();
      } else if (_motionController.value < 1.0) {
        _motionController.forward();
      }
    }
  }

  @override
  void dispose() {
    _motionController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = PhotoImageProviders.fullScreen(
      widget.photo.assetPath,
      logicalScreenWidth: widget.logicalWidth,
      devicePixelRatio: widget.devicePixelRatio,
    );

    return AnimatedBuilder(
      animation: _motionController,
      builder: (context, child) {
        final double t = _motionController.value;
        // 前 400ms (0.0..0.10): 快切对焦 (1.10 -> 1.02 + blur 8 -> 0)
        // 随后 3.6s (0.10..1.0): 柔缓慢推 (1.02 -> 1.08 + 轻摇曳)
        double scale = 1.02;
        double blurSigma = 0.0;
        double driftX = 0.0;
        double driftY = 0.0;
        double lightLeakAlpha = 0.0;

        if (!widget.reduceMotion) {
          if (t < 0.10) {
            final snapT = Curves.easeOutCubic.transform((t / 0.10).clamp(0.0, 1.0));
            scale = 1.10 - 0.08 * snapT;
            blurSigma = 7.5 * (1.0 - snapT);
            lightLeakAlpha = (1.0 - snapT) * 0.24;
          } else {
            final slowT = Curves.easeInOut.transform(
              ((t - 0.10) / 0.90).clamp(0.0, 1.0),
            );
            scale = 1.02 + 0.065 * slowT;
            final dir = widget.index.isEven ? 1.0 : -1.0;
            driftX = dir * 12.0 * slowT + widget.tilt.dx * 10.0;
            driftY = -8.0 * slowT + widget.tilt.dy * 6.0;
          }
        }

        Widget frame = SizedBox.expand(
          child: Image(
            image: provider,
            fit: widget.photo.isLandscape ? BoxFit.cover : BoxFit.contain,
            gaplessPlayback: true,
          ),
        );

        if (blurSigma > 0.12) {
          frame = ImageFiltered(
            imageFilter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
            child: frame,
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Positioned.fill(
              child: Transform.translate(
                offset: Offset(driftX, driftY),
                child: Transform.scale(
                  scale: scale,
                  child: frame,
                ),
              ),
            ),
            if (widget.stylePreset == MemoryStylePreset.warmFilm)
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: const Alignment(0.0, -0.1),
                        radius: 1.05,
                        colors: <Color>[
                          AppTheme.accentGold.withValues(
                            alpha: 0.06 + lightLeakAlpha,
                          ),
                          Colors.black.withValues(alpha: 0.34),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            else
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        radius: 1.1,
                        colors: <Color>[
                          AppTheme.accentRoseGlow.withValues(alpha: 0.08),
                          Colors.black.withValues(alpha: 0.36),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 逐字柔焦显影字幕（前 1.1s 依次从香槟虚影聚焦成雾白衬线字）。
class _FocusRevealSubtitle extends StatelessWidget {
  const _FocusRevealSubtitle({
    super.key,
    required this.text,
    required this.elapsedMs,
    required this.reduceMotion,
  });

  final String text;
  final int elapsedMs;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final baseStyle = AppTheme.captionLightStyle.copyWith(
      fontSize: 15.5,
      letterSpacing: 1.0,
    );

    if (reduceMotion || elapsedMs >= 1100) {
      return Text(
        text,
        textAlign: TextAlign.center,
        style: baseStyle,
      );
    }

    final chars = text.characters.toList();
    final totalChars = math.max(1, chars.length);
    final progress = (elapsedMs / 1100.0).clamp(0.0, 1.0);

    return Text.rich(
      TextSpan(
        children: <InlineSpan>[
          for (int i = 0; i < chars.length; i++)
            () {
              final start = (i / totalChars) * 0.72;
              final localT = ((progress - start) / 0.28).clamp(0.0, 1.0);
              final ease = Curves.easeOutCubic.transform(localT);
              final blurGlow = (1.0 - ease) * 6.0;
              return TextSpan(
                text: chars[i],
                style: baseStyle.copyWith(
                  color: AppTheme.viewerFg.withValues(alpha: ease),
                  shadows: ease > 0.05 && ease < 0.98
                      ? <Shadow>[
                          Shadow(
                            color: AppTheme.accentGold.withValues(
                              alpha: (1.0 - ease) * 0.72,
                            ),
                            blurRadius: blurGlow,
                          ),
                        ]
                      : null,
                ),
              );
            }(),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }
}

/// 复古拍立得桌面剧场 + 收尾 3×3 错落拍立得回忆照片墙。
class _PolaroidTheaterStage extends StatelessWidget {
  const _PolaroidTheaterStage({
    required this.photos,
    required this.currentIndex,
    required this.stageElapsedMs,
    required this.isEnding,
    required this.reduceMotion,
    required this.logicalWidth,
    required this.devicePixelRatio,
    required this.replayEpoch,
  });

  final List<PhotoItem> photos;
  final int currentIndex;
  final int stageElapsedMs;
  final bool isEnding;
  final bool reduceMotion;
  final double logicalWidth;
  final double devicePixelRatio;
  final int replayEpoch;

  static const List<double> _angles = <double>[
    -0.075,
    0.052,
    -0.044,
    0.068,
    -0.058,
    0.046,
    -0.062,
    0.055,
    -0.036,
  ];

  static const List<Offset> _scatterOffsets = <Offset>[
    Offset(-34, -46),
    Offset(32, -32),
    Offset(-24, 22),
    Offset(36, 28),
    Offset(-40, -14),
    Offset(26, -54),
    Offset(-22, 42),
    Offset(34, 12),
    Offset(0, 0),
  ];

  @override
  Widget build(BuildContext context) {
    final visibleCount = isEnding ? photos.length : (currentIndex + 1);

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final h = constraints.maxHeight;
        final double centerCardW = (w * 0.72).clamp(220.0, 310.0);
        final double centerCardH = centerCardW * 1.24;
        final double gridGap = 10.0;
        final double gridCellW =
            ((w - 40 - gridGap * 2) / 3.0).clamp(84.0, 126.0);
        final double gridCellH = gridCellW * 1.24;
        final double totalGridW = gridCellW * 3 + gridGap * 2;
        final double totalGridH = gridCellH * 3 + gridGap * 2;
        final double gridStartX = (w - totalGridW) / 2;
        final double gridStartY = ((h - totalGridH) / 2 - 18).clamp(56.0, h);

        return Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            for (int i = 0; i < visibleCount; i++)
              () {
                final photo = photos[i];
                final bool isCurrent = !isEnding && i == currentIndex;
                final double baseAngle = _angles[i % _angles.length];

                double targetLeft;
                double targetTop;
                double targetW;
                double targetH;
                double targetScale;
                double targetOpacity;
                double targetAngle = baseAngle;

                if (isEnding) {
                  final col = i % 3;
                  final row = i ~/ 3;
                  targetW = gridCellW;
                  targetH = gridCellH;
                  targetLeft = gridStartX + col * (gridCellW + gridGap);
                  targetTop = gridStartY + row * (gridCellH + gridGap);
                  targetScale = 1.0;
                  targetOpacity = 0.94;
                  targetAngle = baseAngle * 0.75;
                } else if (isCurrent) {
                  final flyT = reduceMotion
                      ? 1.0
                      : Curves.easeOutBack.transform(
                          (stageElapsedMs / 520.0).clamp(0.0, 1.0),
                        );
                  final arcDy = (1.0 - flyT) * (h * 0.42);
                  targetW = centerCardW;
                  targetH = centerCardH;
                  targetLeft = (w - centerCardW) / 2;
                  targetTop = (h - centerCardH) / 2 - 10 + arcDy;
                  targetScale = 1.0 + (1.0 - flyT) * 0.08;
                  targetOpacity = 1.0;
                } else {
                  final scatter = _scatterOffsets[i % _scatterOffsets.length];
                  targetW = centerCardW;
                  targetH = centerCardH;
                  targetLeft = (w - centerCardW) / 2 + scatter.dx;
                  targetTop = (h - centerCardH) / 2 - 14 + scatter.dy;
                  targetScale = 0.84;
                  targetOpacity = 0.62;
                }

                return AnimatedPositioned(
                  key: ValueKey<String>('polaroid_${photo.id}_$replayEpoch'),
                  duration: Duration(
                    milliseconds: reduceMotion
                        ? 80
                        : (isEnding ? 720 : (isCurrent ? 90 : 480)),
                  ),
                  curve: isEnding ? Curves.easeOutCubic : Curves.easeOut,
                  left: targetLeft,
                  top: targetTop,
                  width: targetW,
                  height: targetH,
                  child: AnimatedOpacity(
                    duration: Duration(milliseconds: reduceMotion ? 60 : 380),
                    opacity: targetOpacity,
                    child: Transform.scale(
                      scale: targetScale,
                      child: Transform.rotate(
                        angle: targetAngle,
                        child: _PolaroidPaperCard(
                          photo: photo,
                          compact: isEnding,
                          provider: PhotoImageProviders.forTier(
                            photo.assetPath,
                            tier: PhotoDecodeTier.polaroidStage,
                            logicalScreenWidth: logicalWidth,
                            devicePixelRatio: devicePixelRatio,
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }(),
          ],
        );
      },
    );
  }
}

class _PolaroidPaperCard extends StatelessWidget {
  const _PolaroidPaperCard({
    required this.photo,
    required this.compact,
    required this.provider,
  });

  final PhotoItem photo;
  final bool compact;
  final ImageProvider provider;

  @override
  Widget build(BuildContext context) {
    final double pad = compact ? 5.0 : 12.0;
    final double bottomPad = compact ? 14.0 : 48.0;

    return Container(
      padding: EdgeInsets.fromLTRB(pad, pad, pad, bottomPad),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F2EA),
        borderRadius: BorderRadius.circular(compact ? 4 : 6),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: Colors.black.withValues(alpha: compact ? 0.40 : 0.52),
            blurRadius: compact ? 14 : 26,
            offset: Offset(0, compact ? 6 : 14),
          ),
        ],
      ),
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: Image(
              image: provider,
              fit: BoxFit.cover,
              gaplessPlayback: true,
            ),
          ),
          if (!compact)
            Positioned(
              left: 2,
              right: 2,
              bottom: -36,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '${photo.timeLabel} · ${photo.caption}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.chapterQuoteStyle.copyWith(
                      fontSize: 13.5,
                      color: AppTheme.textInkDark,
                    ),
                  ),
                  Text(
                    '${photo.location} · ${FilmExifHelper.tagFor(photo)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10.5,
                      color: AppTheme.textInkMuted,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _IntroOverlay extends StatelessWidget {
  const _IntroOverlay({
    required this.album,
    required this.elapsedMs,
    required this.totalMs,
    required this.reduceMotion,
  });

  final AlbumModel album;
  final int elapsedMs;
  final int totalMs;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    final t = reduceMotion ? 1.0 : (elapsedMs / totalMs).clamp(0.0, 1.0);
    final fadeIn = Curves.easeOut.transform((t / 0.45).clamp(0.0, 1.0));

    return Center(
      child: Opacity(
        opacity: fadeIn,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                album.date,
                style: AppTheme.eyebrowStyle.copyWith(
                  fontSize: 13,
                  letterSpacing: 3.0,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                album.title,
                textAlign: TextAlign.center,
                style: AppTheme.albumTitleStyle.copyWith(fontSize: 36),
              ),
              const SizedBox(height: 10),
              Text(
                album.subtitle,
                textAlign: TextAlign.center,
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 14.5,
                  color: AppTheme.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EndingOverlay extends StatelessWidget {
  const _EndingOverlay({
    required this.album,
    required this.totalHearts,
    required this.onReplay,
    required this.onClose,
    required this.reduceMotion,
  });

  final AlbumModel album;
  final int totalHearts;
  final VoidCallback onReplay;
  final VoidCallback onClose;
  final bool reduceMotion;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: reduceMotion ? 1.0 : 0.0, end: 1.0),
        duration: Duration(milliseconds: reduceMotion ? 60 : 620),
        curve: Curves.easeOutCubic,
        builder: (context, t, child) {
          return Opacity(
            opacity: t,
            child: ColoredBox(
              color: AppTheme.obsidianDeep.withValues(alpha: 0.56 * t),
              child: child,
            ),
          );
        },
        child: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    '✦  ${album.coupleLabel}  ·  心动 $totalHearts',
                    style: AppTheme.eyebrowStyle.copyWith(
                      fontSize: 11.5,
                      letterSpacing: 2.0,
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    album.closingLine,
                    textAlign: TextAlign.center,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: 26,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 28),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Semantics(
                        button: true,
                        label: '重播回忆',
                        child: SpringPressable(
                          onTap: onReplay,
                          borderRadius: 999,
                          rippleColor: AppTheme.accentGold,
                          hapticCue: 'glass_switch',
                          playGlassSound: true,
                          child: LiquidGlassContainer(
                            borderRadius: 999,
                            blurSigma: 20,
                            isDark: true,
                            fillColor: const Color(0x66A84E68),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 12,
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.replay_rounded,
                                  size: 19,
                                  color: AppTheme.onAccent,
                                ),
                                SizedBox(width: 8),
                                Text(
                                  '重播',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    color: AppTheme.onAccent,
                                    letterSpacing: 1.4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      SpringPressable(
                        onTap: onClose,
                        borderRadius: 999,
                        rippleColor: AppTheme.accentGold,
                        hapticCue: 'light_tap',
                        child: LiquidGlassContainer(
                          borderRadius: 999,
                          blurSigma: 18,
                          isDark: true,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 12,
                          ),
                          child: const Text(
                            '返回画册',
                            style: TextStyle(
                              fontSize: 14,
                              color: AppTheme.textSecondary,
                              letterSpacing: 1.0,
                            ),
                          ),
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
    );
  }
}

class _WarmLightLeakTransition extends StatelessWidget {
  const _WarmLightLeakTransition({
    required this.stylePreset,
    required this.fadeProgress,
  });

  final MemoryStylePreset stylePreset;
  final double fadeProgress;

  @override
  Widget build(BuildContext context) {
    final peak = math.sin(fadeProgress * math.pi).clamp(0.0, 1.0);
    if (peak <= 0.02) {
      return const SizedBox.shrink();
    }
    final Color tint = stylePreset == MemoryStylePreset.warmFilm
        ? AppTheme.accentGold
        : AppTheme.accentRoseGlow;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: const Alignment(-0.9, -0.7),
          end: const Alignment(0.8, 0.8),
          colors: <Color>[
            tint.withValues(alpha: peak * 0.22),
            Colors.transparent,
          ],
        ),
      ),
    );
  }
}

class _BokehParticlesLayer extends StatefulWidget {
  const _BokehParticlesLayer({
    required this.paused,
    required this.tintColor,
  });

  final bool paused;
  final Color tintColor;

  @override
  State<_BokehParticlesLayer> createState() => _BokehParticlesLayerState();
}

class _BokehParticlesLayerState extends State<_BokehParticlesLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    );
    if (!widget.paused) {
      _controller.repeat();
    }
  }

  @override
  void didUpdateWidget(covariant _BokehParticlesLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.paused != oldWidget.paused) {
      if (widget.paused) {
        _controller.stop();
      } else {
        _controller.repeat();
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return CustomPaint(
          painter: _BokehPainter(
            progress: _controller.value,
            tint: widget.tintColor,
          ),
        );
      },
    );
  }
}

class _BokehPainter extends CustomPainter {
  _BokehPainter({
    required this.progress,
    required this.tint,
  });

  final double progress;
  final Color tint;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final paint = Paint()..blendMode = BlendMode.plus;
    for (int i = 0; i < 8; i++) {
      final phase = (progress + i * 0.13) % 1.0;
      final x = size.width * ((0.12 + i * 0.11 + math.sin(phase * 6.28) * 0.05));
      final y = size.height * (1.05 - phase * 1.15);
      final r = 18.0 + (i % 3) * 14.0;
      final alpha = math.sin(phase * math.pi) * 0.12;
      paint.shader = RadialGradient(
        colors: <Color>[
          tint.withValues(alpha: alpha),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(center: Offset(x, y), radius: r));
      canvas.drawCircle(Offset(x, y), r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BokehPainter oldDelegate) {
    return oldDelegate.progress != progress || oldDelegate.tint != tint;
  }
}
