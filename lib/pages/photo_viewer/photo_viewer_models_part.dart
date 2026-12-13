part of '../photo_viewer_page.dart';

class _PullTransformState {
  const _PullTransformState(this.offset, this.scale);

  static const zero = _PullTransformState(Offset.zero, 1.0);

  final Offset offset;
  final double scale;

  bool get isZero => offset == Offset.zero && scale == 1.0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _PullTransformState &&
          other.offset == offset &&
          other.scale == scale;

  @override
  int get hashCode => Object.hash(offset, scale);
}

class _MotionPlaybackState {
  const _MotionPlaybackState({
    this.textureId,
    this.photoId,
    this.videoAspectRatio,
    this.isLivePlaying = false,
    this.hasFirstFrame = false,
    this.mountTexture = false,
    this.isAnimatedImagePaused = false,
  });

  static const idle = _MotionPlaybackState();

  final int? textureId;
  final String? photoId;
  final double? videoAspectRatio;
  final bool isLivePlaying;
  final bool hasFirstFrame;
  final bool mountTexture;
  final bool isAnimatedImagePaused;

  _MotionPlaybackState copyWith({
    int? textureId,
    bool clearTexture = false,
    String? photoId,
    bool clearPhotoId = false,
    double? videoAspectRatio,
    bool clearAspectRatio = false,
    bool? isLivePlaying,
    bool? hasFirstFrame,
    bool? mountTexture,
    bool? isAnimatedImagePaused,
  }) {
    return _MotionPlaybackState(
      textureId: clearTexture ? null : (textureId ?? this.textureId),
      photoId: clearPhotoId ? null : (photoId ?? this.photoId),
      videoAspectRatio: clearAspectRatio
          ? null
          : (videoAspectRatio ?? this.videoAspectRatio),
      isLivePlaying: isLivePlaying ?? this.isLivePlaying,
      hasFirstFrame: hasFirstFrame ?? this.hasFirstFrame,
      mountTexture: mountTexture ?? this.mountTexture,
      isAnimatedImagePaused:
          isAnimatedImagePaused ?? this.isAnimatedImagePaused,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _MotionPlaybackState &&
          other.textureId == textureId &&
          other.photoId == photoId &&
          other.videoAspectRatio == videoAspectRatio &&
          other.isLivePlaying == isLivePlaying &&
          other.hasFirstFrame == hasFirstFrame &&
          other.mountTexture == mountTexture &&
          other.isAnimatedImagePaused == isAnimatedImagePaused;

  @override
  int get hashCode => Object.hash(
    textureId,
    photoId,
    videoAspectRatio,
    isLivePlaying,
    hasFirstFrame,
    mountTexture,
    isAnimatedImagePaused,
  );
}

/// 实况视频首帧淡入与播完淡出纹理覆层：
/// 仅在收到原生 `first_frame` 事件后挂载，彻底杜绝首帧黑闪，
/// 并通过 120ms `AnimatedOpacity` 与底层高清静帧自然衔接。
class _MotionTextureFadeOverlay extends StatefulWidget {
  const _MotionTextureFadeOverlay({
    super.key,
    required this.textureId,
    required this.aspectRatio,
    required this.visible,
    required this.reduceMotion,
  });

  final int textureId;
  final double aspectRatio;
  final bool visible;
  final bool reduceMotion;

  @override
  State<_MotionTextureFadeOverlay> createState() =>
      _MotionTextureFadeOverlayState();
}

class _MotionTextureFadeOverlayState extends State<_MotionTextureFadeOverlay> {
  late double _opacity;

  @override
  void initState() {
    super.initState();
    if (widget.reduceMotion) {
      _opacity = widget.visible ? 1.0 : 0.0;
    } else {
      _opacity = 0.0;
      if (widget.visible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && widget.visible && _opacity != 1.0) {
            setState(() => _opacity = 1.0);
          }
        });
      }
    }
  }

  @override
  void didUpdateWidget(covariant _MotionTextureFadeOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible ||
        widget.reduceMotion != oldWidget.reduceMotion) {
      final double target = widget.visible ? 1.0 : 0.0;
      if (_opacity != target) {
        _opacity = target;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final double safeAspect = widget.aspectRatio.isFinite
        ? widget.aspectRatio.clamp(0.15, 6.0)
        : 1.0;
    return IgnorePointer(
      child: AnimatedOpacity(
        opacity: _opacity,
        duration: widget.reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 120),
        curve: Curves.easeOut,
        child: Center(
          child: AspectRatio(
            aspectRatio: safeAspect,
            child: Texture(
              textureId: widget.textureId,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
      ),
    );
  }
}
