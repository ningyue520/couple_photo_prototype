part of '../photo_viewer_page.dart';

extension _PhotoViewerPart02 on _PhotoViewerPageState {

  void _onMotionPlayerEvent(MotionPlayerEvent event) {
    if (!mounted) return;
    final current = _motionState.value;
    if (current.textureId == null || event.textureId != current.textureId) {
      return;
    }
    if (event.pausedByLifecycle) {
      _stopLivePhotoPlayback();
      return;
    }
    switch (event.type) {
      case MotionPlayerEventType.firstFrame:
        _motionFirstFrameFallbackTimer?.cancel();
        _motionFirstFrameFallbackTimer = null;
        final activePhoto = _currentPhotoOrNull();
        final bool isManualAudio = !_previewLive && !_loopingLive;
        if (!current.isLivePlaying ||
            activePhoto == null ||
            current.photoId != activePhoto.id ||
            !_canPlayLivePhotoNow(
              activePhoto,
              ignoreReduceMotion: isManualAudio,
            )) {
          _stopLivePhotoPlayback(pauseBeforeDispose: true);
          return;
        }
        final double? eventAspect =
            (event.width != null &&
                    event.height != null &&
                    event.width! > 0 &&
                    event.height! > 0)
                ? event.width! / event.height!
                : current.videoAspectRatio;
        _motionState.value = current.copyWith(
          videoAspectRatio: eventAspect,
          hasFirstFrame: true,
          mountTexture: true,
        );
      case MotionPlayerEventType.completed:
        _motionGovernor.cancel();
        _motionFirstFrameFallbackTimer?.cancel();
        _motionFirstFrameFallbackTimer = null;
        final int completedTextureId = event.textureId;
        final int gen = _motionSessionGen;
        _motionState.value = current.copyWith(
          isLivePlaying: false,
          hasFirstFrame: false,
        );
        _motionFadeDisposeTimer?.cancel();
        _motionFadeDisposeTimer = Timer(const Duration(milliseconds: 180), () {
          _motionFadeDisposeTimer = null;
          if (!mounted || gen != _motionSessionGen) return;
          final latest = _motionState.value;
          if (latest.textureId == completedTextureId && !latest.isLivePlaying) {
            _motionState.value = latest.copyWith(
              clearTexture: true,
              clearPhotoId: true,
              clearAspectRatio: true,
              hasFirstFrame: false,
              mountTexture: false,
            );
          }
          unawaited(
            MotionPlayerService.instance.disposeTexture(completedTextureId),
          );
        });
      case MotionPlayerEventType.error:
        _recoverLivePhoto();
    }
  }

  void _recoverLivePhoto() {
    final photo = _currentPhotoOrNull();
    final retry =
        _loopingLive &&
        photo != null &&
        photo.id == _motionState.value.photoId &&
        _liveRetryAttemptedPhotoId != photo.id;
    _stopLivePhotoPlayback(pauseBeforeDispose: true);
    // A failed silent loop can retry once, never with unsolicited audio.
    if (retry) {
      _liveRetryAttemptedPhotoId = photo.id;
      unawaited(_startLivePhotoPlayback(photo, isManualReplay: false));
    }
  }

  void _stopLivePhotoPlayback({
    bool clearAutoPlayMark = false,
    bool pauseBeforeDispose = false,
    bool resetAnimatedImagePause = false,
  }) {
    _motionGovernor.cancel();
    _loopSleeping = false;
    _loopingLive = false;
    _previewLive = false;
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFirstFrameFallbackTimer = null;
    _motionFadeDisposeTimer?.cancel();
    _motionFadeDisposeTimer = null;
    _motionSessionGen += 1;
    if (clearAutoPlayMark) {
      _autoPlayedLivePhotoId = null;
    }
    final prev = _motionState.value;
    final int? prevTextureId = prev.textureId;
    final bool nextAnimPaused =
        resetAnimatedImagePause ? false : prev.isAnimatedImagePaused;
    if (prev.textureId != null ||
        prev.photoId != null ||
        prev.isLivePlaying ||
        prev.hasFirstFrame ||
        prev.mountTexture ||
        prev.isAnimatedImagePaused != nextAnimPaused) {
      _motionState.value = _MotionPlaybackState(
        isAnimatedImagePaused: nextAnimPaused,
      );
    }
    if (prev.isLivePlaying && prevTextureId == null) {
      unawaited(MotionPlayerService.instance.disposeTexture(null, _motionOwnerToken));
    }
    if (prevTextureId != null) {
      if (pauseBeforeDispose) {
        unawaited(MotionPlayerService.instance.pause(prevTextureId));
      }
      unawaited(MotionPlayerService.instance.disposeTexture(prevTextureId));
    }
  }

  void _handleGestureDetailsChanged(String photoId, GestureDetails? details) {
    if (!mounted || photoId != _currentPhotoOrNull()?.id) return;
    final Rect? destRect = details?.destinationRect;
    final Rect? nextLiveRect = (destRect != null &&
            !destRect.isEmpty &&
            destRect.width.isFinite &&
            destRect.height.isFinite)
        ? destRect
        : null;
    final double scale = details?.totalScale ?? 1.0;
    final bool zoomed = scale > 1.04;
    final bool highZoom = scale > 1.35;
    if (zoomed) {
      _stopLivePhotoPlayback();
    }
    final bool rectChanged = _livePhotoContentRectNotifier.value != nextLiveRect;
    if (!rectChanged &&
        _isZoomedNotifier.value == zoomed &&
        _isHighZoomNotifier.value == highZoom) {
      return;
    }
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      if (rectChanged) {
        _livePhotoContentRectNotifier.value = nextLiveRect;
      }
      if (_isZoomedNotifier.value != zoomed) {
        _isZoomedNotifier.value = zoomed;
      }
      if (_isHighZoomNotifier.value != highZoom) {
        _isHighZoomNotifier.value = highZoom;
      }
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_livePhotoContentRectNotifier.value != nextLiveRect) {
          _livePhotoContentRectNotifier.value = nextLiveRect;
        }
        final double latestScale = _currentImageScale();
        final latestZoomed = latestScale > 1.04;
        final latestHighZoom = latestScale > 1.35;
        if (_isZoomedNotifier.value != latestZoomed) {
          _isZoomedNotifier.value = latestZoomed;
        }
        if (_isHighZoomNotifier.value != latestHighZoom) {
          _isHighZoomNotifier.value = latestHighZoom;
        }
      });
    }
  }

  void _handleLongPressStart(
    LongPressStartDetails details,
    PhotoItem currentPhoto,
  ) {
    if (_isFlipped || _isDraggingFlipUp || _isPullingDown || _isPopping) {
      return;
    }
    _cancelDoubleTapZoomAnimation();
    if (currentPhoto.isMotion) {
      _stopViewerVoiceSession();
      _isLongPressReplayingMotion = true;
      V3HapticsBridge.trigger('light_tap');
      if (_currentImageScale() > 1.04 || _isZoomedNotifier.value) {
        _gestureKeys[currentPhoto.id]?.currentState?.reset();
        _isZoomedNotifier.value = false;
      }
      if (currentPhoto.isLivePhoto && currentPhoto.hasLocalMotionVideo) {
        unawaited(_startLivePhotoPlayback(currentPhoto, isManualReplay: true));
      } else if (currentPhoto.isAnimatedImage) {
        _motionState.value = _motionState.value.copyWith(
          isAnimatedImagePaused: false,
        );
        _applyState(() {
          _animatedImageReplayGen += 1;
        });
      }
      return;
    }
    if (widget.interactionStore.hasVoiceNote(currentPhoto.id)) {
      final note = widget.interactionStore.voiceNoteFor(currentPhoto.id);
      final pb = VoiceNoteService.instance.playbackStateNotifier.value;
      final bool alreadyPlayingCurrentVoice =
          note != null &&
          pb.isPlaying &&
          pb.activeTargetKey == _voiceTargetKeyFor(currentPhoto.id) &&
          pb.playingFileName == note.voiceFileName;
      if (alreadyPlayingCurrentVoice) {
        _isLongPressReplayingMotion = false;
        _isLongPressPlayingVoice = false;
        return;
      }
      _isLongPressReplayingMotion = false;
      _isLongPressPlayingVoice = true;
      V3HapticsBridge.trigger('light_tap');
      unawaited(_toggleCurrentPhotoVoice(currentPhoto, forceStart: true));
      return;
    }
    _isLongPressReplayingMotion = false;
    _isLongPressPlayingVoice = false;
    // 极净手势契约：静态普通照片长按不触发魔杖光尘过载。
  }

  void _handleLongPressMove(LongPressMoveUpdateDetails details) {
    // 极净手势契约：仅限实况图/动图与有留声照片按住播放，无静态图魔杖光尘拖尾。
  }

  void _handleLongPressEnd() {
    if (_isLongPressReplayingMotion) {
      _isLongPressReplayingMotion = false;
      return;
    }
    if (_isLongPressPlayingVoice) {
      _isLongPressPlayingVoice = false;
      unawaited(VoiceNoteService.instance.stopPlayback());
      return;
    }
  }

  Rect _currentDisplayImageRect(PhotoItem photo) {
    final size = MediaQuery.sizeOf(context);
    final Size stageSize = _frontStageWidth > 0 && _frontStageWidth < size.width
        ? Size(_frontStageWidth, size.height)
        : size;
    final baseRect = PhotoZoomRoute.computeContainedPhotoRect(
      screenSize: stageSize,
      photo: photo,
      aspectOverride: _resolvedAspects[photo.id],
    );
    final pull = _pullState.value;
    if (!_isPullingDown && pull.offset == Offset.zero && pull.scale == 1.0) {
      return baseRect;
    }
    final center = baseRect.center + pull.offset;
    return Rect.fromCenter(
      center: center,
      width: baseRect.width * pull.scale,
      height: baseRect.height * pull.scale,
    );
  }

  void _handleDoubleTap(
    ExtendedImageGestureState? gestureState,
    Offset origin,
    PhotoItem photo,
  ) {
    if (widget.libraryStore.viewerDoubleTapZooms) {
      _handleDoubleTapZoomAt(gestureState, origin, photo);
    } else {
      _handleDoubleTapHeartAt(origin, photo);
    }
  }

  void _handleDoubleTapHeartAt(Offset origin, PhotoItem photo) {
    if (_isFlipped || _isPopping) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastDoubleTapHeartMs < 180) return;
    _lastDoubleTapHeartMs = nowMs;
    V3HapticsBridge.trigger('sparkle_charge');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    widget.interactionStore.addHearts(photo.id);
    if (_coViewingEnabled) {
      final box = context.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        _queueHeart(photo, box.globalToLocal(origin), localFeedback: false);
      }
    }
    final theme = _resolveViewerTheme(photo);
    _sparkleController.burstHeartAt(
      origin,
      heartColor: theme.accent,
    );
  }

  void _cancelDoubleTapZoomAnimation() {
    _doubleTapZoomGen += 1;
    if (_doubleTapZoomListener != null) {
      _doubleTapZoomController.removeListener(_doubleTapZoomListener!);
      _doubleTapZoomListener = null;
    }
    if (_doubleTapZoomController.isAnimating) {
      _doubleTapZoomController.stop();
    }
  }

  Rect? _resolveGlobalBoundsForGestureState(
    ExtendedImageGestureState targetState,
  ) {
    final Rect? destRect = targetState.gestureDetails?.destinationRect;
    final renderObj = targetState.context.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize || !renderObj.attached) {
      return (destRect != null && !destRect.isEmpty) ? destRect : null;
    }
    final Offset topLeft = renderObj.localToGlobal(Offset.zero);
    final Rect widgetGlobalRect = topLeft & renderObj.size;
    if (destRect == null || destRect.isEmpty) {
      return widgetGlobalRect;
    }
    // ExtendedImage.destinationRect 位于图片组件局部坐标，映射到全局后与组件边界求交。
    final Rect globalDest = destRect.shift(topLeft);
    final Rect intersection = globalDest.intersect(widgetGlobalRect);
    return intersection.isEmpty ? widgetGlobalRect : intersection;
  }

  Offset _fallbackGlobalCenterForState(ExtendedImageGestureState? state) {
    if (state != null && state.mounted) {
      final renderObj = state.context.findRenderObject();
      if (renderObj is RenderBox && renderObj.hasSize && renderObj.attached) {
        return renderObj.localToGlobal(renderObj.size.center(Offset.zero));
      }
    }
    final Size screenSize = MediaQuery.sizeOf(context);
    final double stageW =
        _frontStageWidth > 0 && _frontStageWidth < screenSize.width
        ? _frontStageWidth
        : screenSize.width;
    return Offset(stageW * 0.5, screenSize.height * 0.5);
  }

  void _handleDoubleTapZoomAt(
    ExtendedImageGestureState? gestureState,
    Offset globalOrigin,
    PhotoItem photo,
  ) {
    if (_isFlipped ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown ||
        _isPullingDown ||
        _isPopping ||
        _isLongPressReplayingMotion ||
        _isLongPressPlayingVoice ||
        _doubleTapZoomCooldown ||
        photo.id != _currentPhotoOrNull()?.id) {
      return;
    }
    _doubleTapZoomCooldown = true;
    _doubleTapZoomCooldownTimer?.cancel();
    _doubleTapZoomCooldownTimer = Timer(const Duration(milliseconds: 80), () {
      _doubleTapZoomCooldown = false;
    });
    final ExtendedImageGestureState? targetState =
        gestureState ?? _gestureKeys[photo.id]?.currentState;
    if (targetState == null || !targetState.mounted) return;

    final double beginScale =
        (targetState.gestureDetails?.totalScale ?? 1.0).clamp(0.85, 3.0);
    final double endScale = beginScale > 1.08 ? 1.0 : 2.5;
    final bool isResetting = endScale <= 1.001;
    final Offset safeGlobalOrigin = PhotoViewerPage.clampDoubleTapFocalPoint(
      globalOrigin,
      _resolveGlobalBoundsForGestureState(targetState),
    );
    _stopLivePhotoPlayback(pauseBeforeDispose: true);
    HapticsService.instance.trigger(HapticCue.lightTap);

    _cancelDoubleTapZoomAnimation();
    final int animGen = _doubleTapZoomGen;

    if (AppMotion.reduceMotionOf(context)) {
      if (isResetting) {
        targetState.reset();
      } else {
        targetState.handleDoubleTap(
          scale: endScale,
          doubleTapPosition: safeGlobalOrigin,
        );
      }
      _isZoomedNotifier.value = endScale > 1.04;
      _isHighZoomNotifier.value = endScale > 1.35;
      return;
    }

    _doubleTapZoomListener = () {
      if (!mounted ||
          animGen != _doubleTapZoomGen ||
          !targetState.mounted ||
          _isFlipped ||
          _isPopping ||
          _currentPhotoOrNull()?.id != photo.id) {
        return;
      }
      final double t = _doubleTapZoomController.value;
      final double nextScale =
          (beginScale + (endScale - beginScale) * t).clamp(0.85, 3.0);
      targetState.handleDoubleTap(
        scale: nextScale,
        doubleTapPosition: safeGlobalOrigin,
      );
      final bool zoomed = nextScale > 1.04;
      final bool highZoom = nextScale > 1.35;
      if (_isZoomedNotifier.value != zoomed) {
        _isZoomedNotifier.value = zoomed;
      }
      if (_isHighZoomNotifier.value != highZoom) {
        _isHighZoomNotifier.value = highZoom;
      }
    };
    _doubleTapZoomController
      ..value = 0.0
      ..addListener(_doubleTapZoomListener!);
    final simulation = SpringSimulation(
      AppMotion.flipSnapSpring,
      0.0,
      1.0,
      0.0,
    );
    _doubleTapZoomController.animateWith(simulation).whenComplete(() {
      if (!mounted ||
          animGen != _doubleTapZoomGen ||
          !targetState.mounted ||
          _isFlipped ||
          _isPopping ||
          _currentPhotoOrNull()?.id != photo.id) {
        return;
      }
      if (isResetting) {
        targetState.reset();
      } else {
        targetState.handleDoubleTap(
          scale: endScale,
          doubleTapPosition: safeGlobalOrigin,
        );
      }
      _isZoomedNotifier.value = endScale > 1.04;
      _isHighZoomNotifier.value = endScale > 1.35;
    });
  }

  Future<void> _toggleOrientationLock(AdaptivePhotoTheme theme) async {
    final currentOrientation = MediaQuery.orientationOf(context);
    final nextMode = await ViewerDisplayController.toggleOrientationLock(
      currentOrientation: currentOrientation,
    );
    if (!mounted) return;
    _applyState(() {
      _orientationLockMode = nextMode;
    });
    if (!_showOverlay && _showPureRotationHint) {
      _triggerPureRotationHint(duration: const Duration(milliseconds: 1800));
    }
    HapticsService.instance.trigger(HapticCue.detentSnap);
    GlassToast.show(
      context,
      switch (nextMode) {
        ViewerOrientationLockMode.unlocked => '已恢复重力自动旋转',
        ViewerOrientationLockMode.lockedPortrait => '已锁定竖屏方向',
        ViewerOrientationLockMode.lockedLandscape => '已锁定横屏方向',
      },
      theme: theme,
      icon: nextMode.isLocked
          ? Icons.screen_lock_rotation_rounded
          : Icons.screen_rotation_rounded,
    );
  }

  void _jumpToIndexFromFilmstrip(int targetIndex, {required bool immediate}) {
    final entries = _liveEntries;
    if (entries.isEmpty) return;
    final clamped = targetIndex.clamp(0, entries.length - 1);
    if (!_pageController.hasClients) {
      if (_currentIndex != clamped) {
        _applyState(() => _currentIndex = clamped);
      }
      return;
    }
    if (immediate || AppMotion.reduceMotionOf(context)) {
      _pageController.jumpToPage(clamped);
    } else {
      unawaited(
        _pageController.animateToPage(
          clamped,
          duration: AppMotion.quickSwitch,
          curve: AppMotion.swapCurve,
        ),
      );
    }
  }

  Future<void> _handleCalibratePhotoTakenAt(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
    DateTime calibratedDateTime,
  ) async {
    final ok = widget.libraryStore.updatePhotoTakenAt(
      entry.album.albumId,
      entry.photo.id,
      calibratedDateTime.millisecondsSinceEpoch,
    );
    if (!mounted) return;
    if (ok) {
      HapticsService.instance.trigger(HapticCue.detentSnap);
      GlassToast.show(
        context,
        '已校准拍摄时间',
        theme: theme,
        icon: Icons.schedule_rounded,
      );
    }
  }

  void _handleDarkroomColorSwatchTap(
    DarkroomColorSwatch swatch,
    AdaptivePhotoTheme theme,
  ) {
    if (!mounted) return;
    _postcardHighlightScope.clearFocus();
    unawaited(
      showMemorySearchSheet(
        context,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        theme: theme,
        initialColorToneKey: swatch.toneKey,
        coupleSpaceStore: widget.coupleSpaceStore,
        onOpenAlbum: (album) {
          if (!mounted) return;
          final latest = widget.libraryStore.albumById(album.albumId) ?? album;
          if (latest.photos.isEmpty) {
            GlassToast.show(
              context,
              '《${latest.title}》暂无可查看的照片',
              theme: theme,
              icon: Icons.photo_album_outlined,
            );
            return;
          }
          final albumEntries = latest.photos
              .map((photo) => LibraryPhotoEntry(album: latest, photo: photo))
              .toList(growable: false);
          Navigator.of(context).push<void>(
            GalleryPageRoute<void>(
              builder: (_) => PhotoViewerPage(
                entries: albumEntries,
                initialIndex: 0,
                interactionStore: widget.interactionStore,
                libraryStore: widget.libraryStore,
                thumbnailProviders: const <String, ImageProvider>{},
                ritualsStore: widget.ritualsStore,
                coupleSpaceStore: widget.coupleSpaceStore,
              ),
            ),
          );
        },
        onOpenPhoto: (searchEntries, searchIndex) {
          if (!mounted || searchEntries.isEmpty) return;
          final safeTarget = searchIndex.clamp(
            0,
            searchEntries.length - 1,
          );
          final target = searchEntries[safeTarget];
          final localIdx = _liveEntries.indexWhere(
            (e) => _sameThumbnailMedia(e, target),
          );
          if (localIdx >= 0) {
            _jumpToIndexFromFilmstrip(localIdx, immediate: true);
            return;
          }
          Navigator.of(context).push<void>(
            GalleryPageRoute<void>(
              builder: (_) => PhotoViewerPage(
                entries: searchEntries,
                initialIndex: safeTarget,
                interactionStore: widget.interactionStore,
                libraryStore: widget.libraryStore,
                thumbnailProviders: const <String, ImageProvider>{},
                ritualsStore: widget.ritualsStore,
                coupleSpaceStore: widget.coupleSpaceStore,
              ),
            ),
          );
        },
      ),
    );
  }

  KeyEventResult _handleViewerKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _isPopping) {
      return KeyEventResult.ignored;
    }
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    final FocusNode? primary = FocusManager.instance.primaryFocus;
    final BuildContext? primaryCtx = primary?.context;
    final bool editingText =
        _whisperFocusNode.hasFocus ||
        _danmakuFocusNode.hasFocus ||
        (primary != null &&
            primary != _keyboardFocusNode &&
            primaryCtx != null &&
            (primaryCtx.widget is EditableText ||
                primaryCtx.findAncestorWidgetOfExactType<EditableText>() !=
                    null));
    if (editingText) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        primary?.unfocus();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        _postcardHighlightScope.isFocusing) {
      _postcardHighlightScope.clearFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape && _pinNoteModeActive) {
      _applyState(() => _pinNoteModeActive = false);
      return KeyEventResult.handled;
    }
    if (_isFlipped) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        _snapFlipTo(false);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_isZoomedNotifier.value &&
        (event.logicalKey == LogicalKeyboardKey.arrowLeft ||
            event.logicalKey == LogicalKeyboardKey.arrowRight)) {
      return KeyEventResult.ignored;
    }
    final entries = _liveEntries;
    if (entries.isEmpty) return KeyEventResult.ignored;
    final int safeIdx = _currentIndex.clamp(0, entries.length - 1);
    final PhotoItem currentPhoto = entries[safeIdx].photo;

    if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
      if (safeIdx > 0) {
        _jumpToIndexFromFilmstrip(safeIdx - 1, immediate: false);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
      if (safeIdx < entries.length - 1) {
        _jumpToIndexFromFilmstrip(safeIdx + 1, immediate: false);
      }
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _exitViewerWithCurrentRect();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.space) {
      if (currentPhoto.isMotion) {
        final motion = _motionState.value;
        final bool playing =
            motion.isLivePlaying && motion.photoId == currentPhoto.id;
        if (playing) {
          _stopLivePhotoPlayback(
            clearAutoPlayMark: true,
            resetAnimatedImagePause: false,
          );
        } else {
          unawaited(
            _startLivePhotoPlayback(currentPhoto, isManualReplay: true),
          );
        }
        return KeyEventResult.handled;
      }
      if (widget.interactionStore.hasVoiceNote(currentPhoto.id)) {
        unawaited(_toggleCurrentPhotoVoice(currentPhoto));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _openExifDarkroomSheet(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme, {
    required bool isWideSpread,
  }) async {
    if (_isPopping) return;
    _postcardHighlightScope.clearFocus();
    if (isWideSpread) {
      _stopLivePhotoPlayback();
      _stopViewerVoiceSession();
      if (mounted) {
        _applyState(() {
          _showOverlay = true;
          _spreadSidePaneCollapsed = false;
          _spreadSideTab = _ViewerSpreadSideTab.exif;
          _hasOpenedSpreadExifTab = true;
        });
      }
      return;
    }
    if (_darkroomSheetOpen) return;
    _darkroomSheetOpen = true;
    _stopLivePhotoPlayback();
    _stopViewerVoiceSession();
    try {
      final whispers = widget.interactionStore.whispersFor(entry.photo);
      final voiceNote = widget.interactionStore.voiceNoteFor(entry.photo.id);
      await showViewerExifDarkroomSheet(
        context,
        entry: entry,
        theme: theme,
        whispers: whispers,
        voiceNote: voiceNote,
        hdrActive: ViewerDisplayController.currentColorMode != 'default',
        coupleSpaceStore: widget.coupleSpaceStore,
        coupleLibraryBridge: widget.coupleLibraryBridge,
        onApplyDateCity: widget.libraryStore.batchUpdatePhotoDateAndCity,
        onCalibrateTakenAt: (calibratedDateTime) =>
            _handleCalibratePhotoTakenAt(entry, theme, calibratedDateTime),
        onColorSwatchTap: (swatch) =>
            _handleDarkroomColorSwatchTap(swatch, theme),
        onFlipToPostcardTap: _isFlipped ? null : () => _snapFlipTo(true),
      );
    } finally {
      _darkroomSheetOpen = false;
    }
  }

  void _snapFlipTo(bool flipToBack, {double velocityY = 0.0}) =>
      _setFlippedState(flipToBack,velocityY:velocityY);

  void _setFlippedState(bool flipToBack, {double velocityY = 0.0, bool remote = false}) {
    _clearPendingFlip();
    if (_isFlipped != flipToBack) {
      if (!remote) _broadcastFlip(flipToBack);
      _stopViewerVoiceSession();
      if (flipToBack) {
        _clearReactions();
        _stopLivePhotoPlayback();
        widget.interactionStore.markFlipDiscovered();
        _setSystemImmersive(false);
      } else {
        _postcardHighlightScope.clearFocus();
      }
      V3HapticsBridge.trigger(flipToBack ? 'magnetic_snap' : 'glass_switch');
      SoundService.instance.playSfx(AppSoundEffect.shutter);
      FocusManager.instance.primaryFocus?.unfocus();
      _applyState(() {
        _isFlipped = flipToBack;
        if (_isFlipped) _showOverlay = true;
      });
      _syncBackTiltSensorSubscription();
    }
    final double target = flipToBack ? 1.0 : 0.0;
    if (AppMotion.reduceMotionOf(context)) {
      _flipController.value = target;
      return;
    }
    final velocity = (-velocityY / _flipTravel).clamp(-6.0, 6.0);
    _flipController.animateWith(FlipGesture.settle(
      _flipController.value.clamp(0.0, 1.0), target, velocity,
    ));
  }

  double get _flipTravel => FlipGesture.travel(
    context.size?.height ?? MediaQuery.sizeOf(context).height,
  );

  void _dragFlip(PointerMoveEvent event) {
    final previous = _flipDragAnchorPos ?? event.position;
    _flipDragAnchorPos = event.position;
    _flipController.value = FlipGesture.drag(
      _flipController.value.clamp(0.0, 1.0),
      (previous.dy - event.position.dy) / _flipTravel,
    );
  }

  void _releaseFlip(PointerEvent event) {
    final velocity = _flipGesture.velocity(event.timeStamp);
    final back = event is PointerCancelEvent ? _isFlipped : FlipGesture.target(
      _flipController.value, _flipDragStartedOnBack, velocity, _flipTravel,
    );
    _isDraggingFlipUp = false;
    _isDraggingFlipDown = false;
    if (back == _isFlipped && _consumePendingFlip()) return;
    _snapFlipTo(back, velocityY: event is PointerCancelEvent ? 0 : velocity);
  }

  void _onPullResetTick() {
    if (!mounted || !_isPullResetting) return;
    final factor = _pullResetController.value;
    _pullState.value = _PullTransformState(
      _pullResetStart.offset * factor,
      1.0 + (_pullResetStart.scale - 1.0) * factor,
    );
  }

  void _cancelPullReset() {
    _pullResetGeneration += 1;
    _isPullResetting = false;
    if (_pullResetController.isAnimating) {
      _pullResetController.stop();
    }
  }

  void _recoverInterruptedGesturesIfNeeded() {
    if (_isPopping) return;
    if (_consumePendingFlip()) return;
    if (!_isPullingDown &&
        !_isPullResetting &&
        (!_pullState.value.isZero || _isPullingDownNotifier.value)) {
      _springBackPull();
    }
    final double restFlip = _isFlipped ? 1.0 : 0.0;
    if (!_isDraggingFlipUp &&
        !_isDraggingFlipDown &&
        !_flipController.isAnimating &&
        (_flipController.value - restFlip).abs() > 0.001) {
      _snapFlipTo(_isFlipped);
    }
  }

  Rect? _globalRectOf(GlobalKey key, {double inflate = 0.0}) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    final topLeft = box.localToGlobal(Offset.zero);
    final rect = topLeft & box.size;
    return inflate == 0.0 ? rect : rect.inflate(inflate);
  }

  /// 背面下拉翻面安全守卫：
  /// - 录音期间严禁触发下拉翻面（避免中断底部一键留声录音）；
  /// - 已有留声波形条时，指针落在留声条区域严禁劫持横向波形拖拽 Seek 与重录/删除点击；
  /// - 指针落在底部输入操作区（含提示条/麦克风小按钮/输入框/记下按钮）时严禁劫持手势；
  /// - 其余背面区域放行进入 `_onPointerMove`（配合 `listAtTop` 守卫支持顺滑下拉翻回正面）。
  bool _canStartBackFlipDownAt(Offset globalPos) {
    if (VoiceNoteService.instance.recordStateNotifier.value.isRecording) {
      return false;
    }
    final currentPhoto = _currentPhotoOrNull();
    final bool hasActiveVoiceBar =
        currentPhoto != null &&
        widget.interactionStore.hasVoiceNote(currentPhoto.id);
    if (hasActiveVoiceBar) {
      final voiceRect = _globalRectOf(_backVoiceZoneKey, inflate: 8.0);
      if (voiceRect != null && voiceRect.contains(globalPos)) {
        return false;
      }
    }
    final inputRect = _globalRectOf(_backInputZoneKey, inflate: 8.0);
    if (inputRect != null && inputRect.contains(globalPos)) {
      return false;
    }
    return true;
  }

  void _onPointerDown(PointerDownEvent event) {
    _activePointers += 1;
    _previewRestGeneration++;
    _motionGovernor.cancelRest();
    if ((_previewLive || _loopingLive) &&
        _motionState.value.isLivePlaying &&
        _motionState.value.textureId == null) {
      _stopLivePhotoPlayback(clearAutoPlayMark: true);
    }
    if (_loopingLive) _motionGovernor.touch();
    if (_activePointers == 1 && !_isPopping) {
      if (_pinNoteModeActive || _darkroomSheetOpen || _isScrubbingFilmstrip || _isTouchingFilmstrip) {
        _trackingPointer = null;
        return;
      }
      final filmstripRect = _globalRectOf(_filmstripZoneKey, inflate: 12.0);
      if (filmstripRect != null && filmstripRect.contains(event.position)) {
        _trackingPointer = null;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        return;
      }
      final danmakuInputRect = _globalRectOf(
        _danmakuInputZoneKey,
        inflate: 8.0,
      );
      if (danmakuInputRect != null &&
          danmakuInputRect.contains(event.position)) {
        _trackingPointer = null;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        return;
      }
      if (_wideSpreadSnapshot) {
        final spreadBackRect = _globalRectOf(_wideSpreadBackKey, inflate: 2.0);
        if (spreadBackRect != null && spreadBackRect.contains(event.position)) {
          _trackingPointer = null;
          _isDraggingFlipUp = false;
          _isDraggingFlipDown = false;
          _isPullingDown = false;
          return;
        }
      }
      _cancelPullReset();
      final bool midFlip =
          _flipController.isAnimating ||
          (_flipController.value > 0.02 && _flipController.value < 0.98);
      if (midFlip) {
        _flipController.stop();
      }
      final double liveFlipVal = _flipController.value.clamp(0.0, 1.0);
      final bool effectiveOnBack = midFlip ? liveFlipVal > 0.5 : _isFlipped;
      if (effectiveOnBack && !midFlip && !_canStartBackFlipDownAt(event.position)) {
        _trackingPointer = null;
        _flipDragStartedOnBack = false;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        return;
      }
      if (!effectiveOnBack && !midFlip && _currentImageScale() > 1.04) {
        _trackingPointer = null;
        _isDraggingFlipUp = false;
        _isDraggingFlipDown = false;
        _isPullingDown = false;
        if (!_pullState.value.isZero || _isPullingDownNotifier.value) {
          _springBackPull();
        }
        return;
      }
      _trackingPointer = event.pointer;
      _horizontalPageDrag = false;
      _pointerStartPos = event.position;
      _flipDragAnchorPos = event.position;
      _flipGesture.begin(event.timeStamp, event.position.dy);
      _flipDragStartedOnBack = effectiveOnBack;
      _pointerInterruptedFlip = midFlip;
      _velocityTracker = VelocityTracker.withKind(event.kind)
        ..addPosition(event.timeStamp, event.position);
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      _pinchStartedUnzoomed = false;
      _pinchMinScaleReached = 1.0;
    } else if (_activePointers == 2 && !_isFlipped && !_isPopping) {
      _cancelDoubleTapZoomAnimation();
      final bool wasPulling =
          _isPullingDown ||
          _isPullResetting ||
          !_pullState.value.isZero ||
          _isPullingDownNotifier.value;
      final bool wasDraggingFlip = _isDraggingFlipUp || _isDraggingFlipDown;
      _trackingPointer = null;
      _velocityTracker = null;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      if (wasPulling) {
        _pinchStartedUnzoomed = false;
        _pinchMinScaleReached = 1.0;
        _springBackPull();
      } else if (wasDraggingFlip) {
        _pinchStartedUnzoomed = false;
        _pinchMinScaleReached = 1.0;
        _snapFlipTo(_isFlipped);
      } else {
        _pinchStartedUnzoomed = _currentImageScale() <= 1.04;
        _pinchMinScaleReached = _currentImageScale();
      }
    } else {
      final bool wasPulling =
          _isPullingDown ||
          _isPullResetting ||
          !_pullState.value.isZero ||
          _isPullingDownNotifier.value;
      final bool wasDraggingFlip = _isDraggingFlipUp || _isDraggingFlipDown;
      _trackingPointer = null;
      _velocityTracker = null;
      _isDraggingFlipUp = false;
      _isDraggingFlipDown = false;
      _isPullingDown = false;
      if (wasPulling) {
        _springBackPull();
      }
      if (wasDraggingFlip) {
        _snapFlipTo(_isFlipped);
      }
    }
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer == _trackingPointer) {
      _flipGesture.sample(event.timeStamp, event.position.dy);
    }
    if (_flipDragStartedOnBack) {
      if (VoiceNoteService.instance.recordStateNotifier.value.isRecording) {
        return;
      }
      if (_activePointers != 1 ||
          event.pointer != _trackingPointer ||
          _pointerStartPos == null ||
          _isPopping) {
        return;
      }
      _velocityTracker?.addPosition(event.timeStamp, event.position);

      final totalDelta = event.position - _pointerStartPos!;
      if (!_isDraggingFlipDown) {
        final bool listAtTop = !_whisperScrollController.hasClients ||
            _whisperScrollController.offset <= 2.0;
        if ((_pointerInterruptedFlip ? totalDelta.dy.abs() : totalDelta.dy) > 12.0 &&
            totalDelta.dy.abs() > totalDelta.dx.abs() * 1.35 &&
            listAtTop) {
          _flipDragAnchorPos = _pointerStartPos!.translate(
            0, totalDelta.dy.sign * 12.0,
          );
          _isDraggingFlipDown = true;
        } else {
          return;
        }
      }

      _dragFlip(event);
      return;
    }

    if (_activePointers >= 2 && _pinchStartedUnzoomed && !_isPopping) {
      final scaleNow = _currentImageScale();
      if (scaleNow > 1.04) {
        _stopLivePhotoPlayback();
        if (!_isZoomedNotifier.value) {
          _isZoomedNotifier.value = true;
        }
      }
      if (scaleNow < _pinchMinScaleReached) {
        _pinchMinScaleReached = scaleNow;
      }
      return;
    }

    if (_activePointers != 1 ||
        event.pointer != _trackingPointer ||
        _pointerStartPos == null ||
        _isPopping ||
        _isScrubbingFilmstrip ||
        _isTouchingFilmstrip ||
        _sparkleController.isWandActive ||
        (!_isDraggingFlipUp &&
            _flipController.value <= 0.02 &&
            _currentImageScale() > 1.04)) {
      return;
    }

    _velocityTracker?.addPosition(event.timeStamp, event.position);

    final totalDelta = event.position - _pointerStartPos!;

    // 2. 上推 3D 掀卡翻面（支持翻面中途无缝顺滑反推回正，零角度跳变）
    if (_isDraggingFlipUp) {
      _dragFlip(event);
      return;
    }

    // Keep a curved page swipe on the paging axis until the next contact.
    if (_horizontalPageDrag) return;
    if (!_isPullingDown && !_pointerInterruptedFlip &&
        totalDelta.dx.abs() >= 14 &&
        totalDelta.dx.abs() >= totalDelta.dy.abs()) {
      _horizontalPageDrag = true;
      return;
    }

    // Allow a short curved lead-in without delaying an interrupted flip.
    if (!_isPullingDown &&
        totalDelta.dy.abs() > (_pointerInterruptedFlip ? 18.0 : 30.0) &&
        totalDelta.dy.abs() > totalDelta.dx.abs() * 1.85) {
      if (totalDelta.dy > 0 &&
          !_pointerInterruptedFlip &&
          _flipController.value <= 0.02) {
        final entries = _liveEntries;
        if (entries.isNotEmpty && _currentIndex < entries.length) {
          final photoId = entries[_currentIndex].photo.id;
          widget.zoomHandle?.touchedPhotoIds.add(photoId);
          widget.hiddenSourcePhotoIdNotifier?.value = photoId;
        }
        _stopLivePhotoPlayback();
        _stopViewerVoiceSession();
        _isPullingDown = true;
        _isPullingDownNotifier.value = true;
      } else if (!_wideSpreadSnapshot) {
        _stopLivePhotoPlayback();
        _stopViewerVoiceSession();
        _flipDragAnchorPos = _pointerStartPos!.translate(
          0, totalDelta.dy.sign * 18.0,
        );
        _isDraggingFlipUp = true;
        _dragFlip(event);
      }
    }

    if (_isPullingDown) {
      final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
      final clampedDy = totalDelta.dy.clamp(0.0, screenH * 0.75);
      final nextScale = (1.0 - clampedDy / (screenH * 1.35)).clamp(0.66, 1.0);
      _pullState.value = _PullTransformState(
        Offset(totalDelta.dx * 0.45, clampedDy),
        nextScale,
      );
      return;
    }
  }

  void _onPointerUpOrCancel(PointerEvent event) {
    _activePointers = (_activePointers - 1).clamp(0, 10);
    if (_activePointers == 0) _scheduleAutoPlayCurrentLivePhoto();

    // 双指捏合缩小退出判定
    if (_activePointers == 0 && _pinchStartedUnzoomed) {
      final minReached = _pinchMinScaleReached;
      _pinchStartedUnzoomed = false;
      _pinchMinScaleReached = 1.0;
      if (minReached < 0.88 && !_isFlipped && !_isPopping) {
        _velocityTracker = null;
        _exitViewerWithCurrentRect();
        return;
      }
    }

    if (event.pointer != _trackingPointer) {
      if (_activePointers == 0) {
        _recoverInterruptedGesturesIfNeeded();
      }
      return;
    }
    _trackingPointer = null;
    final Offset releaseVelocity =
        _velocityTracker?.getVelocity().pixelsPerSecond ?? Offset.zero;
    final double releaseVelocityY = releaseVelocity.dy;
    _velocityTracker = null;

    if (_isDraggingFlipDown || _isDraggingFlipUp) {
      _releaseFlip(event);
      return;
    }

    if (_isPullingDown) {
      final pull = _pullState.value;
      final bool shouldDismiss = event is! PointerCancelEvent &&
          (pull.offset.dy > 84.0 || releaseVelocityY > 460.0);
      if (shouldDismiss) {
        _exitViewerWithCurrentRect(departureVelocity: releaseVelocity);
      } else {
        _springBackPull(velocityY: releaseVelocityY);
      }
      return;
    }

    if (_activePointers == 0) {
      _recoverInterruptedGesturesIfNeeded();
    }
  }

  void _springBackPull({double velocityY = 0.0}) {
    final startState = _pullState.value;
    final screenH = MediaQuery.sizeOf(context).height.clamp(420.0, 1400.0);
    _isPullingDown = false;
    _isPullingDownNotifier.value = false;
    _cancelPullReset();

    if (startState.isZero || AppMotion.reduceMotionOf(context)) {
      _pullState.value = _PullTransformState.zero;
      if (mounted && !_isPopping) {
        widget.hiddenSourcePhotoIdNotifier?.value = null;
      }
      return;
    }

    final double normalizedVel =
        (velocityY / math.max(140.0, startState.offset.dy.abs() + screenH * 0.25))
            .clamp(-4.0, 4.0);

    _pullResetStart = startState;
    _isPullResetting = true;
    final int generation = _pullResetGeneration;
    _pullResetController.value = 1.0;

    final simulation = SpringSimulation(
      AppMotion.pullBackSpring,
      1.0,
      0.0,
      normalizedVel,
    );
    _pullResetController.animateWith(simulation).then<void>((_) {
      if (!mounted || _pullResetGeneration != generation) return;
      _isPullResetting = false;
      _pullState.value = _PullTransformState.zero;
      if (!_isPopping) {
        widget.hiddenSourcePhotoIdNotifier?.value = null;
      }
    });
  }

  void _handleSurfaceTapUp(TapUpDetails details, PhotoItem currentPhoto) {
    if (_isFlipped ||
        _isPullingDown ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown ||
        _isPopping ||
        _pinNoteModeActive) {
      return;
    }
    // 极净手势契约：同屏态单击专用于发射指尖涟漪，不切纯净模式、不误退看图页。
    if (_coViewingEnabled && (widget.coupleSpaceStore?.isPaired ?? false)) {
      return;
    }
    // 极净手势契约：单击照片（含上下留白）一律仅切换纯净模式，禁止点击留白直接退出看图页。
    if (_loopSleeping && _motionPrefs.looping) {
      unawaited(_startLivePhotoPlayback(currentPhoto, isManualReplay: false, loop: true));
    }
    _setPureMode(_showOverlay);
  }

  void _exitViewerWithCurrentRect({Offset? departureVelocity}) {
    _postcardHighlightScope.clearFocus();
    if (_isFlipped) {
      _snapFlipTo(false);
      return;
    }
    if (_isPopping) return;
    _stopLivePhotoPlayback();
    _stopViewerVoiceSession();
    _restoreSystemUi();
    _cancelPullReset();

    final entries = _liveEntries;
    if (entries.isNotEmpty && _currentIndex < entries.length) {
      final activePhoto = entries[_currentIndex].photo;
      _syncZoomHandle(_currentIndex);
      if (widget.zoomHandle != null) {
        widget.zoomHandle!.departureVisualRect =
            _currentDisplayImageRect(activePhoto);
        widget.zoomHandle!.departureVelocity = departureVelocity;
      }
      if (!AppMotion.reduceMotionOf(context)) {
        widget.zoomHandle?.touchedPhotoIds.add(activePhoto.id);
        widget.hiddenSourcePhotoIdNotifier?.value = activePhoto.id;
      } else {
        widget.hiddenSourcePhotoIdNotifier?.value = null;
      }
    } else {
      widget.hiddenSourcePhotoIdNotifier?.value = null;
    }

    _applyState(() {
      _isPopping = true;
      _isPullingDown = false;
    });
    _isPullingDownNotifier.value = false;
    Navigator.of(context).pop();
  }

  DualHeartState _resolveEffectiveFavoriteState(
    PhotoItem photo,
    CoupleSpaceStore? coupleStore, {
    String? albumId,
  }) {
    final bool localFav = widget.interactionStore.isFavorite(photo.id);
    if (coupleStore != null &&
        coupleStore.isPaired &&
        coupleStore.isPhotoDeliverableToPartner(
          photoId: photo.id,
          albumId: albumId,
        )) {
      final DualHeartState coupleState = coupleStore.dualHeartStateOf(photo.id);
      final bool mineLiked =
          _localFavoriteIntent[photo.id] ??
          (coupleState.includesMine || localFav);
      final bool partnerLiked = coupleState.includesPartner;
      if (mineLiked && partnerLiked) return DualHeartState.mutual;
      if (mineLiked) return DualHeartState.mineOnly;
      if (partnerLiked) return DualHeartState.partnerOnly;
      return DualHeartState.none;
    }
    return localFav ? DualHeartState.mineOnly : DualHeartState.none;
  }
}
