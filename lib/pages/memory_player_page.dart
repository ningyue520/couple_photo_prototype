import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/memory_interaction_store.dart';
import '../services/sound_service.dart';
import '../services/tilt_sensor_service.dart';
import '../services/wakelock_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import '../widgets/liquid_glass.dart';
import '../widgets/spring_pressable.dart';

enum _PlaybackStage { intro, playing, ending }

enum MemoryStylePreset {
  warmFilm('暖光胶片'),
  liquidDream('液态梦境'),
  polaroid('复古拍立得');

  const MemoryStylePreset(this.label);
  final String label;
}

/// 放映模式 · 「播放回忆」（电影级多风格引擎 + 离线氛围声景）。
class MemoryPlayerPage extends StatefulWidget {
  const MemoryPlayerPage({
    super.key,
    required this.album,
    required this.store,
  });

  final AlbumModel album;
  final MemoryInteractionStore store;

  @override
  State<MemoryPlayerPage> createState() => _MemoryPlayerPageState();
}

class _MemoryPlayerPageState extends State<MemoryPlayerPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const int _introDurationMs = 1500;
  static const int _photoDurationMs = 4000;
  static const int _crossFadeMs = 520;

  late final Ticker _ticker;
  Duration? _lastTickElapsed;

  _PlaybackStage _stage = _PlaybackStage.intro;
  MemoryStylePreset _stylePreset = MemoryStylePreset.warmFilm;
  int _stageElapsedMs = 0;
  int _currentIndex = 0;
  int? _outgoingIndex;
  int _fadeElapsedMs = _crossFadeMs;

  bool _userPaused = false;
  bool _holdPaused = false;
  bool _backgroundPaused = false;

  bool get _isPaused => _userPaused || _holdPaused || _backgroundPaused;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    TiltSensorService.instance.attach();
    unawaited(WakelockService.enable());
    unawaited(SoundService.instance.startAmbient());
    _enterImmersiveMode();
    _ticker = createTicker(_onTick)..start();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _precachePhotoAt(0);
        if (widget.album.photos.length > 1) {
          _precachePhotoAt(1);
        }
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    TiltSensorService.instance.detach();
    _ticker.dispose();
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
        setState(() {
          _backgroundPaused = true;
          _userPaused = true;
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
      // 忽略
    }
  }

  void _restoreSystemUi() {
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 忽略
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
        }
      }
    });
  }

  void _playTransitionCue() {
    if (_stylePreset == MemoryStylePreset.polaroid) {
      unawaited(SoundService.instance.playSfx(AppSoundEffect.shutter));
    }
  }

  void _toggleUserPause() {
    setState(() {
      _userPaused = !_userPaused;
      _lastTickElapsed = null;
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
    HapticFeedback.selectionClick();
    unawaited(SoundService.instance.playSfx(AppSoundEffect.glassTap));
    setState(() {
      _stylePreset = preset;
    });
  }

  void _jumpRelative(int delta) {
    if (_stage != _PlaybackStage.playing) {
      return;
    }
    final nextIndex = _currentIndex + delta;
    if (nextIndex < 0 || nextIndex >= widget.album.photos.length) {
      return;
    }
    HapticFeedback.selectionClick();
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
    setState(() {
      _stage = _PlaybackStage.intro;
      _stageElapsedMs = 0;
      _currentIndex = 0;
      _outgoingIndex = null;
      _fadeElapsedMs = _crossFadeMs;
      _userPaused = false;
      _holdPaused = false;
      _backgroundPaused = false;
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
    final currentPhoto = photos[_currentIndex];
    final PhotoItem? outgoingPhoto =
        _outgoingIndex != null ? photos[_outgoingIndex!] : null;

    final double fadeProgress = _outgoingIndex == null
        ? 1.0
        : (_fadeElapsedMs / _crossFadeMs).clamp(0.0, 1.0);

    final PhotoItem ambientPhoto =
        _stage == _PlaybackStage.intro ? widget.album.coverPhoto : currentPhoto;
    final ambientProvider = PhotoImageProviders.fullScreen(
      ambientPhoto.assetPath,
      logicalScreenWidth: media.size.width,
      devicePixelRatio: media.devicePixelRatio,
    );

    return PopScope(
      canPop: true,
      child: Scaffold(
        backgroundColor: AppTheme.viewerBg,
        body: ValueListenableBuilder<Offset>(
          valueListenable: TiltSensorService.instance.tilt,
          builder: (context, tilt, _) {
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPressStart: (_) {
                if (_stage != _PlaybackStage.ending) {
                  setState(() {
                    _holdPaused = true;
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
                }
              },
              onLongPressCancel: () {
                if (_holdPaused) {
                  setState(() {
                    _holdPaused = false;
                    _lastTickElapsed = null;
                  });
                }
              },
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 1. 模糊氛围背景 + 昼夜情绪微调暗幕
                  Positioned.fill(
                    child: AnimatedSwitcher(
                      duration: Duration(milliseconds: reduceMotion ? 180 : 520),
                      child: SizedBox.expand(
                        key: ValueKey<String>('ambient_${ambientPhoto.id}'),
                        child: ImageFiltered(
                          imageFilter: ImageFilter.blur(sigmaX: 28, sigmaY: 28),
                          child: Image(
                            image: ambientProvider,
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            excludeFromSemantics: true,
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned.fill(
                    child: ColoredBox(
                      color: AppTheme.viewerBg.withValues(alpha: 0.70),
                    ),
                  ),

                  // 2. 风格化动态光斑氛围层（暖光胶片 / 液态梦境）
                  if (!reduceMotion && _stylePreset != MemoryStylePreset.polaroid)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: _BokehParticlesLayer(
                          paused: _isPaused || _stage == _PlaybackStage.ending,
                          tintColor: _stylePreset == MemoryStylePreset.warmFilm
                              ? AppTheme.accentGold
                              : AppTheme.accentRoseSoft,
                        ),
                      ),
                    ),

                  // 3. 主视觉演出层：片头 / 电影照片运镜与风格转场 / 收尾
                  if (_stage == _PlaybackStage.intro)
                    _IntroOverlay(
                      album: widget.album,
                      elapsedMs: _stageElapsedMs,
                      totalMs: _introDurationMs,
                      reduceMotion: reduceMotion,
                    )
                  else ...<Widget>[
                    if (outgoingPhoto != null)
                      Positioned.fill(
                        child: _buildTransitionLayer(
                          photo: outgoingPhoto,
                          index: _outgoingIndex!,
                          isIncoming: false,
                          fadeProgress: fadeProgress,
                          reduceMotion: reduceMotion,
                          tilt: tilt,
                        ),
                      ),
                    Positioned.fill(
                      child: _buildTransitionLayer(
                        photo: currentPhoto,
                        index: _currentIndex,
                        isIncoming: true,
                        fadeProgress: fadeProgress,
                        reduceMotion: reduceMotion,
                        tilt: tilt,
                      ),
                    ),

                    // 暖光胶片漏光闪白转场层 / 拍立得快门微闪层
                    if (!reduceMotion && _outgoingIndex != null)
                      Positioned.fill(
                        child: IgnorePointer(
                          child: _TransitionLightLeakOverlay(
                            stylePreset: _stylePreset,
                            fadeProgress: fadeProgress,
                          ),
                        ),
                      ),
                  ],

                  // 左右边缘轻点切换上一张/下一张（播放阶段生效，保留中间长按区域）
                  if (_stage == _PlaybackStage.playing) ...<Widget>[
                    Positioned(
                      left: 0,
                      top: 110,
                      bottom: 120,
                      width: 64,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => _jumpRelative(-1),
                      ),
                    ),
                    Positioned(
                      right: 0,
                      top: 110,
                      bottom: 120,
                      width: 64,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () => _jumpRelative(1),
                      ),
                    ),
                  ],

                  // 4. 底部轻字幕（非拍立得模式下展示，拍立得模式字幕直接写在相纸底边上）
                  if (_stage == _PlaybackStage.playing &&
                      _stylePreset != MemoryStylePreset.polaroid)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: <Color>[
                              AppTheme.viewerBg.withValues(alpha: 0.84),
                              AppTheme.viewerBg.withValues(alpha: 0.25),
                              Colors.transparent,
                            ],
                          ),
                        ),
                        child: SafeArea(
                          top: false,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(22, 26, 22, 22),
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 280),
                              child: Column(
                                key: ValueKey<String>(
                                  'caption_${currentPhoto.id}_${_stylePreset.name}',
                                ),
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  if (_stylePreset ==
                                      MemoryStylePreset.liquidDream)
                                    LiquidGlassContainer(
                                      borderRadius: 999,
                                      isDark: true,
                                      blurSigma: 14,
                                      tilt: tilt,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 18,
                                        vertical: 10,
                                      ),
                                      child: Text(
                                        '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                                        textAlign: TextAlign.center,
                                        style: AppTheme.captionLightStyle,
                                      ),
                                    )
                                  else
                                    Text(
                                      '${currentPhoto.timeLabel} · ${currentPhoto.caption}',
                                      textAlign: TextAlign.center,
                                      style: AppTheme.captionLightStyle.copyWith(
                                        fontSize: 14.5,
                                        letterSpacing: 0.3,
                                      ),
                                    ),
                                  if (_isPaused) ...<Widget>[
                                    const SizedBox(height: 8),
                                    Text(
                                      '已暂停',
                                      style: AppTheme.secondaryMetaStyle.copyWith(
                                        color: AppTheme.viewerFgMuted,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                  else if (_stage == _PlaybackStage.playing && _isPaused)
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 24,
                      child: SafeArea(
                        top: false,
                        child: Center(
                          child: Text(
                            '已暂停',
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              color: AppTheme.viewerFgMuted,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ),

                  // 5. 末张温柔收尾层
                  if (_stage == _PlaybackStage.ending)
                    _EndingOverlay(
                      closingLine: widget.album.closingLine,
                      totalHearts: widget.store.totalHearts(widget.album),
                      onReplay: _replay,
                      onClose: _closePlayer,
                    ),

                  // 6. 顶部进度条 + 风格切换胶囊 + 静音 / 暂停 / 关闭控制栏
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: SafeArea(
                      bottom: false,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 10, 12, 8),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _StoryProgressBar(
                              count: photos.length,
                              activeIndex: _stage == _PlaybackStage.intro
                                  ? -1
                                  : (_stage == _PlaybackStage.ending
                                      ? photos.length
                                      : _currentIndex),
                              activeProgress: _stage == _PlaybackStage.playing
                                  ? (_stageElapsedMs / _photoDurationMs)
                                      .clamp(0.0, 1.0)
                                  : 0.0,
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: _StylePresetBar(
                                      selected: _stylePreset,
                                      tilt: tilt,
                                      onChanged: _switchStyle,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                ValueListenableBuilder<bool>(
                                  valueListenable: SoundService.instance.isMuted,
                                  builder: (context, muted, _) {
                                    return Semantics(
                                      button: true,
                                      label: muted ? '开启氛围声景' : '静音氛围声景',
                                      child: IconButton(
                                        onPressed: () {
                                          HapticFeedback.selectionClick();
                                          unawaited(
                                            SoundService.instance.toggleMute(),
                                          );
                                        },
                                        style: IconButton.styleFrom(
                                          minimumSize: const Size(
                                            AppTheme.minTapTarget,
                                            AppTheme.minTapTarget,
                                          ),
                                          foregroundColor: AppTheme.viewerFg,
                                        ),
                                        icon: Icon(
                                          muted
                                              ? Icons.volume_off_rounded
                                              : Icons.volume_up_rounded,
                                          size: 20,
                                        ),
                                        tooltip: muted ? '取消静音' : '静音',
                                      ),
                                    );
                                  },
                                ),
                                if (_stage != _PlaybackStage.ending)
                                  Semantics(
                                    button: true,
                                    label: _userPaused ? '继续播放回忆' : '暂停播放回忆',
                                    child: IconButton(
                                      onPressed: _toggleUserPause,
                                      style: IconButton.styleFrom(
                                        minimumSize: const Size(
                                          AppTheme.minTapTarget,
                                          AppTheme.minTapTarget,
                                        ),
                                        foregroundColor: AppTheme.viewerFg,
                                      ),
                                      icon: Icon(
                                        _isPaused
                                            ? Icons.play_arrow_rounded
                                            : Icons.pause_rounded,
                                        size: 24,
                                      ),
                                      tooltip: _isPaused ? '继续' : '暂停',
                                    ),
                                  ),
                                Semantics(
                                  button: true,
                                  label: '关闭回忆放映，返回影集页',
                                  child: IconButton(
                                    onPressed: _closePlayer,
                                    style: IconButton.styleFrom(
                                      minimumSize: const Size(
                                        AppTheme.minTapTarget,
                                        AppTheme.minTapTarget,
                                      ),
                                      foregroundColor: AppTheme.viewerFg,
                                    ),
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 22,
                                    ),
                                    tooltip: '关闭',
                                  ),
                                ),
                              ],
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
      ),
    );
  }

  Widget _buildTransitionLayer({
    required PhotoItem photo,
    required int index,
    required bool isIncoming,
    required double fadeProgress,
    required bool reduceMotion,
    required Offset tilt,
  }) {
    final opacity = isIncoming ? fadeProgress : (1.0 - fadeProgress);
    final Widget slide = _CinematicSlideLayer(
      key: ValueKey<String>('slide_${photo.id}'),
      photo: photo,
      motionIndex: index,
      stylePreset: _stylePreset,
      paused: _isPaused,
      reduceMotion: reduceMotion,
      tilt: tilt,
      durationMs: _photoDurationMs + _crossFadeMs,
    );

    if (reduceMotion) {
      return Opacity(opacity: opacity, child: slide);
    }

    // 液态梦境模式采用拉焦景深模糊过渡；其余模式保留顺滑交叉淡化
    if (_stylePreset == MemoryStylePreset.liquidDream && _outgoingIndex != null) {
      final blurSigma = isIncoming
          ? (1.0 - fadeProgress) * 12.0
          : fadeProgress * 10.0;
      final scaleShift = isIncoming
          ? 1.03 - fadeProgress * 0.03
          : 1.0 + fadeProgress * 0.02;
      return Opacity(
        opacity: opacity,
        child: Transform.scale(
          scale: scaleShift,
          child: blurSigma > 0.4
              ? ImageFiltered(
                  imageFilter: ImageFilter.blur(
                    sigmaX: blurSigma,
                    sigmaY: blurSigma,
                  ),
                  child: slide,
                )
              : slide,
        ),
      );
    }

    return Opacity(opacity: opacity, child: slide);
  }
}

class _StylePresetBar extends StatelessWidget {
  const _StylePresetBar({
    required this.selected,
    required this.tilt,
    required this.onChanged,
  });

  final MemoryStylePreset selected;
  final Offset tilt;
  final ValueChanged<MemoryStylePreset> onChanged;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassContainer(
      borderRadius: 999,
      isDark: true,
      blurSigma: 12,
      tilt: tilt,
      padding: const EdgeInsets.all(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: MemoryStylePreset.values.map((preset) {
          final isSelected = preset == selected;
          return Semantics(
            button: true,
            selected: isSelected,
            label: '切换放映风格为${preset.label}',
            child: GestureDetector(
              onTap: () => onChanged(preset),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: isSelected
                      ? AppTheme.accentRose.withValues(alpha: 0.90)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  preset.label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                    color: isSelected
                        ? AppTheme.onAccent
                        : AppTheme.viewerFgMuted,
                  ),
                ),
              ),
            ),
          );
        }).toList(growable: false),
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
    final progress = (elapsedMs / totalMs).clamp(0.0, 1.0);
    final double opacity;
    if (reduceMotion) {
      opacity = 1.0;
    } else if (progress < 0.25) {
      opacity = (progress / 0.25).clamp(0.0, 1.0);
    } else if (progress > 0.80) {
      opacity = ((1.0 - progress) / 0.20).clamp(0.0, 1.0);
    } else {
      opacity = 1.0;
    }

    return Center(
      child: Opacity(
        opacity: opacity,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                album.coupleLabel,
                style: AppTheme.secondaryMetaStyle.copyWith(
                  color: AppTheme.viewerFgMuted,
                  letterSpacing: 1.8,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                album.title,
                textAlign: TextAlign.center,
                style: AppTheme.albumTitleStyle.copyWith(
                  color: AppTheme.viewerFg,
                  fontSize: 30,
                  letterSpacing: 2.2,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                album.date,
                style: AppTheme.albumDateStyle.copyWith(
                  color: AppTheme.viewerFgMuted,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                album.subtitle,
                textAlign: TextAlign.center,
                style: AppTheme.captionLightStyle.copyWith(
                  color: AppTheme.viewerFg.withValues(alpha: 0.88),
                  fontSize: 14.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 每张照片独立的电影多镜头层：确保旧图淡出期间绝不瞬间复位回弹。
class _CinematicSlideLayer extends StatefulWidget {
  const _CinematicSlideLayer({
    super.key,
    required this.photo,
    required this.motionIndex,
    required this.stylePreset,
    required this.paused,
    required this.reduceMotion,
    required this.tilt,
    required this.durationMs,
  });

  final PhotoItem photo;
  final int motionIndex;
  final MemoryStylePreset stylePreset;
  final bool paused;
  final bool reduceMotion;
  final Offset tilt;
  final int durationMs;

  @override
  State<_CinematicSlideLayer> createState() => _CinematicSlideLayerState();
}

class _CinematicSlideLayerState extends State<_CinematicSlideLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _motionController;

  @override
  void initState() {
    super.initState();
    _motionController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: widget.durationMs),
    );
    if (!widget.paused && !widget.reduceMotion) {
      _motionController.forward();
    }
  }

  @override
  void didUpdateWidget(covariant _CinematicSlideLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.reduceMotion) {
      if (_motionController.isAnimating) {
        _motionController.stop();
      }
      return;
    }
    if (widget.paused != oldWidget.paused) {
      if (widget.paused) {
        _motionController.stop();
      } else if (!_motionController.isCompleted) {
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
    final media = MediaQuery.of(context);
    final provider = PhotoImageProviders.fullScreen(
      widget.photo.assetPath,
      logicalScreenWidth: media.size.width,
      devicePixelRatio: media.devicePixelRatio,
    );

    if (widget.stylePreset == MemoryStylePreset.polaroid) {
      final tiltRad = widget.reduceMotion
          ? 0.0
          : ((widget.motionIndex.isEven ? -1.0 : 1.0) * 0.036 +
              widget.tilt.dx * 0.03);
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 76),
          child: AnimatedBuilder(
            animation: _motionController,
            builder: (context, child) {
              final t = widget.reduceMotion
                  ? 1.0
                  : Curves.easeOutCubic.transform(
                      (_motionController.value * 3.0).clamp(0.0, 1.0),
                    );
              final driftScale = widget.reduceMotion
                  ? 1.0
                  : 1.0 + 0.022 * _motionController.value;
              return Transform.rotate(
                angle: tiltRad * (0.65 + 0.35 * t),
                child: Transform.scale(
                  scale: (0.94 + 0.06 * t) * driftScale,
                  child: child,
                ),
              );
            },
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 18),
              decoration: BoxDecoration(
                color: AppTheme.cardSurface,
                borderRadius: BorderRadius.circular(8),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.44),
                    blurRadius: 28,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Flexible(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: Image(
                        image: provider,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        filterQuality: FilterQuality.medium,
                        semanticLabel:
                            '${widget.photo.timeLabel}，${widget.photo.caption}',
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    widget.photo.caption,
                    textAlign: TextAlign.center,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: 17,
                      letterSpacing: 0.6,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${widget.photo.timeLabel} · ${widget.photo.location}',
                    style: AppTheme.albumDateStyle.copyWith(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final Widget imageWidget = Center(
      child: Image(
        image: provider,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        semanticLabel: '${widget.photo.timeLabel}，${widget.photo.caption}',
      ),
    );

    if (widget.reduceMotion) {
      return imageWidget;
    }

    // 4 种电影运镜组合：缓推、缓拉、左摇推近、右摇推近
    final mode = widget.motionIndex % 4;
    return AnimatedBuilder(
      animation: _motionController,
      builder: (context, child) {
        final t = Curves.easeInOut.transform(_motionController.value);
        final double scale;
        final Offset pan;
        switch (mode) {
          case 0:
            scale = 1.0 + 0.065 * t;
            pan = Offset.zero;
          case 1:
            scale = 1.065 - 0.055 * t;
            pan = Offset(0, -4.0 * t);
          case 2:
            scale = 1.03 + 0.04 * t;
            pan = Offset(-10.0 + 20.0 * t, 0);
          default:
            scale = 1.03 + 0.04 * t;
            pan = Offset(10.0 - 20.0 * t, 0);
        }

        if (widget.stylePreset == MemoryStylePreset.liquidDream) {
          final matrix = Matrix4.identity()
            ..setEntry(3, 2, 0.001)
            ..rotateY((math.sin(t * math.pi) * 0.03) - widget.tilt.dx * 0.04)
            ..rotateX(widget.tilt.dy * 0.035);
          return Transform(
            transform: matrix,
            alignment: Alignment.center,
            child: Transform.translate(
              offset: pan,
              child: Transform.scale(scale: scale, child: child),
            ),
          );
        }

        return Transform.translate(
          offset: pan,
          child: Transform.scale(scale: scale, child: child),
        );
      },
      child: imageWidget,
    );
  }
}

/// 转场瞬间胶片漏光 / 快门闪光叠加。
class _TransitionLightLeakOverlay extends StatelessWidget {
  const _TransitionLightLeakOverlay({
    required this.stylePreset,
    required this.fadeProgress,
  });

  final MemoryStylePreset stylePreset;
  final double fadeProgress;

  @override
  Widget build(BuildContext context) {
    final peak = math.sin(fadeProgress * math.pi).clamp(0.0, 1.0);
    if (stylePreset == MemoryStylePreset.warmFilm) {
      return DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: Alignment(-0.8 + fadeProgress * 1.6, -0.5),
            radius: 1.25,
            colors: <Color>[
              const Color(0xFFFFC896).withValues(alpha: peak * 0.28),
              AppTheme.accentRoseSoft.withValues(alpha: peak * 0.14),
              Colors.transparent,
            ],
          ),
        ),
      );
    }
    if (stylePreset == MemoryStylePreset.polaroid) {
      return ColoredBox(
        color: Colors.white.withValues(alpha: peak * 0.20),
      );
    }
    return const SizedBox.shrink();
  }
}

/// 放映模式柔和漂浮焦外光斑层。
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
    return CustomPaint(
      painter: _BokehPainter(
        animation: _controller,
        tintColor: widget.tintColor,
      ),
    );
  }
}

class _BokehPainter extends CustomPainter {
  _BokehPainter({
    required this.animation,
    required this.tintColor,
  }) : super(repaint: animation);

  final Animation<double> animation;
  final Color tintColor;

  static const List<({double x, double y, double r, double speed, double alpha})>
      _orbs = <({double x, double y, double r, double speed, double alpha})>[
    (x: 0.15, y: 0.22, r: 24, speed: 1.0, alpha: 0.10),
    (x: 0.82, y: 0.18, r: 32, speed: 1.3, alpha: 0.08),
    (x: 0.38, y: 0.65, r: 20, speed: 0.9, alpha: 0.11),
    (x: 0.72, y: 0.74, r: 28, speed: 1.1, alpha: 0.09),
    (x: 0.54, y: 0.38, r: 16, speed: 1.4, alpha: 0.12),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
      return;
    }
    final t = animation.value * math.pi * 2;
    for (int i = 0; i < _orbs.length; i++) {
      final orb = _orbs[i];
      final dx = math.sin(t * orb.speed + i * 1.2) * 18.0;
      final dy = math.cos(t * orb.speed + i * 0.9) * 22.0;
      final center = Offset(orb.x * size.width + dx, orb.y * size.height + dy);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            tintColor.withValues(alpha: orb.alpha),
            tintColor.withValues(alpha: 0.0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: orb.r));
      canvas.drawCircle(center, orb.r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BokehPainter oldDelegate) {
    return oldDelegate.tintColor != tintColor;
  }
}

class _EndingOverlay extends StatelessWidget {
  const _EndingOverlay({
    required this.closingLine,
    required this.totalHearts,
    required this.onReplay,
    required this.onClose,
  });

  final String closingLine;
  final int totalHearts;
  final VoidCallback onReplay;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0.0, end: 1.0),
        duration: const Duration(milliseconds: 520),
        curve: Curves.easeOut,
        builder: (context, value, child) {
          return Opacity(opacity: value, child: child);
        },
        child: Container(
          color: AppTheme.viewerBg.withValues(alpha: 0.60),
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  closingLine,
                  textAlign: TextAlign.center,
                  style: AppTheme.albumTitleStyle.copyWith(
                    color: AppTheme.viewerFg,
                    fontSize: 22,
                    height: 1.5,
                    letterSpacing: 1.0,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '已收集 $totalHearts 颗心动微光',
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: AppTheme.accentGold,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 28),
                Semantics(
                  button: true,
                  label: '重播这段回忆短片',
                  child: SpringPressable(
                    onTap: onReplay,
                    borderRadius: 999,
                    child: ShimmerSweep(
                      borderRadius: 999,
                      child: Container(
                        width: 164,
                        height: AppTheme.minTapTarget,
                        decoration: BoxDecoration(
                          color: AppTheme.accentRose,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Icon(
                              Icons.replay_rounded,
                              size: 19,
                              color: AppTheme.onAccent,
                            ),
                            SizedBox(width: 6),
                            Text(
                              '重播',
                              style: TextStyle(
                                fontSize: 15,
                                letterSpacing: 1.2,
                                color: AppTheme.onAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextButton(
                  onPressed: onClose,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(120, AppTheme.minTapTarget),
                    foregroundColor: AppTheme.viewerFgMuted,
                  ),
                  child: const Text(
                    '回到影集',
                    style: TextStyle(fontSize: 14),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _StoryProgressBar extends StatelessWidget {
  const _StoryProgressBar({
    required this.count,
    required this.activeIndex,
    required this.activeProgress,
  });

  final int count;
  final int activeIndex;
  final double activeProgress;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: List<Widget>.generate(count, (index) {
        final double fill;
        if (index < activeIndex) {
          fill = 1.0;
        } else if (index == activeIndex) {
          fill = activeProgress;
        } else {
          fill = 0.0;
        }

        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: index == count - 1 ? 0 : 4),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                height: 2.5,
                child: Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    ColoredBox(
                      color: AppTheme.viewerFg.withValues(alpha: 0.22),
                    ),
                    FractionallySizedBox(
                      alignment: Alignment.centerLeft,
                      widthFactor: fill,
                      child: ColoredBox(
                        color: AppTheme.viewerFg.withValues(alpha: 0.88),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }
}
