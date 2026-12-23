part of '../photo_viewer_page.dart';

extension _PhotoViewerPart01 on _PhotoViewerPageState {

  void _cancelPendingAspectStreams() {
    if (_pendingAspectStreams.isEmpty) return;
    final pending =
        List<({ImageStream stream, ImageStreamListener listener})>.of(
          _pendingAspectStreams,
        );
    _pendingAspectStreams.clear();
    for (final item in pending) {
      item.stream.removeListener(item.listener);
    }
  }

  void _cancelPendingPrecacheStreams() {
    if (_pendingPrecacheStreams.isEmpty) {
      _activePrecacheCount = 0;
      return;
    }
    final pending =
        List<({ImageStream stream, ImageStreamListener listener})>.of(
          _pendingPrecacheStreams,
        );
    _pendingPrecacheStreams.clear();
    _activePrecacheCount = 0;
    for (final item in pending) {
      item.stream.removeListener(item.listener);
    }
  }
  bool get _isDraggingFlipUp => _isDraggingFlipUpNotifier.value;
  set _isDraggingFlipUp(bool value) => _isDraggingFlipUpNotifier.value = value;
  bool get _isDraggingFlipDown => _isDraggingFlipDownNotifier.value;
  set _isDraggingFlipDown(bool value) =>
      _isDraggingFlipDownNotifier.value = value;

  bool _resolveFollowRelocatedEntries() {
    if (widget.followRelocatedEntries != null) {
      return widget.followRelocatedEntries!;
    }
    if (widget.entries.length <= 1) {
      return true;
    }
    final firstAlbumId = widget.entries.first.album.albumId;
    final allSameAlbum = widget.entries.every(
      (e) => e.album.albumId == firstAlbumId,
    );
    return !allSameAlbum;
  }

  List<LibraryPhotoEntry> get _liveEntries {
    final int libRev = widget.libraryStore.libraryRevision;
    final List<LibraryPhotoEntry> sourceEntries =
        _coViewCrossAlbumEntries ?? widget.entries;
    final List<LibraryPhotoEntry>? cached = _liveEntriesCache;
    if (cached != null &&
        _liveEntriesCacheRev == libRev &&
        identical(_liveEntriesSourceRef, sourceEntries) &&
        _liveEntriesFollowCache == _followRelocatedEntries) {
      return cached;
    }
    // 跟随仓库同步最新元数据、移册与删除变化
    final List<LibraryPhotoEntry> synced = <LibraryPhotoEntry>[];
    Map<String, LibraryPhotoEntry>? globalByPhotoId;
    // Keep single-photo lookups cheap. Index an album only on a repeat
    // lookup, and only for this revision's reconciliation pass.
    final byAlbum = <String, Map<String, PhotoItem>?>{};
    for (final entry in sourceEntries) {
      final latestAlbum = widget.libraryStore.albumById(entry.album.albumId);
      if (latestAlbum != null) {
        final albumId = latestAlbum.albumId;
        final id = entry.photo.id;
        PhotoItem? match;
        if (!byAlbum.containsKey(albumId)) {
          byAlbum[albumId] = null;
          final index = latestAlbum.photos.indexWhere((p) => p.id == id);
          if (index >= 0) match = latestAlbum.photos[index];
        } else {
          var photos = byAlbum[albumId];
          if (photos == null) {
            photos = byAlbum[albumId] = <String, PhotoItem>{};
            for (final photo in latestAlbum.photos) {
              photos[photo.id] ??= photo;
            }
          }
          match = photos[id];
        }
        if (match != null) {
          synced.add(LibraryPhotoEntry(album: latestAlbum, photo: match));
          continue;
        }
      }
      if (!_followRelocatedEntries) {
        continue;
      }
      // 跨相册时间线或单图入口移册后从全库回查最新所属相册并刷新 entry.album，
      // 防止照片从看图流凭空消失或单图入口误退出。
      globalByPhotoId ??= <String, LibraryPhotoEntry>{
        for (final candidate in widget.libraryStore.orderedPhotoEntries)
          candidate.photo.id: candidate,
      };
      final relocated = globalByPhotoId[entry.photo.id];
      if (relocated != null) {
        synced.add(relocated);
      }
    }
    final List<LibraryPhotoEntry> result = List<LibraryPhotoEntry>.unmodifiable(
      synced,
    );
    _liveEntriesCache = result;
    _liveEntriesCacheRev = libRev;
    _liveEntriesSourceRef = sourceEntries;
    _liveEntriesFollowCache = _followRelocatedEntries;
    return result;
  }

  AdaptivePhotoTheme _resolveViewerTheme(PhotoItem photo) {
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: widget.libraryStore.effectiveGalleryTheme(),
      photo: photo,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  ({bool isPaired, bool hasUnboundNotice, String? coViewSessionId})
  _readCoupleModeSnapshot() {
    final coupleStore = widget.coupleSpaceStore;
    return (
      isPaired: coupleStore?.isPaired ?? false,
      hasUnboundNotice: coupleStore?.hasUnreadPartnerUnboundNotice ?? false,
      coViewSessionId: coupleStore?.coViewState?.sessionId,
    );
  }

  void _rebuildCachedListenables() {
    _viewerRootListenable = Listenable.merge(<Listenable>[
      widget.libraryStore,
      _coupleModeNotifier,
    ]);
    _favoriteHeartListenable = Listenable.merge(<Listenable>[
      widget.interactionStore,
      if (widget.coupleSpaceStore != null) widget.coupleSpaceStore!,
    ]);
    _bottomBarInteractionListenable = Listenable.merge(<Listenable>[
      _isCurrentVoicePlayingNotifier,
      widget.interactionStore,
      if (widget.coupleSpaceStore != null) widget.coupleSpaceStore!,
    ]);
    _exchangePostcardListenable = Listenable.merge(<Listenable>[
      widget.interactionStore,
      VoiceNoteService.instance.playbackStateNotifier,
      VoiceNoteService.instance.recordStateNotifier,
    ]);
    _purePlaybackListenable = Listenable.merge(<Listenable>[
      _motionState,
      _isCurrentVoicePlayingNotifier,
      widget.interactionStore,
    ]);
  }

  void _attachRouteEntranceObserver() {
    final Animation<double>? routeAnim = ModalRoute.of(context)?.animation;
    if (!identical(_trackedRouteAnimation, routeAnim)) {
      _trackedRouteAnimation?.removeStatusListener(_onRouteAnimationStatus);
      _trackedRouteAnimation = routeAnim;
      routeAnim?.addStatusListener(_onRouteAnimationStatus);
    }
    if (!_routeEntranceCompleted &&
        (routeAnim == null ||
            routeAnim.status == AnimationStatus.completed ||
            AppMotion.reduceMotionOf(context))) {
      _completeRouteEntrance(scheduleRebuild: false);
    }
  }

  void _onRouteAnimationStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed && !_routeEntranceCompleted) {
      _completeRouteEntrance(scheduleRebuild: true);
    }
  }

  void _completeRouteEntrance({required bool scheduleRebuild}) {
    if (_routeEntranceCompleted) return;
    _routeEntranceCompleted = true;
    if (!_hdrAcquired) {
      _hdrAcquired = true;
      unawaited(ViewerDisplayController.acquireHdrColorMode(mode: 'hdr'));
    }
    if (!_landscapeSupportAcquired) {
      _landscapeSupportAcquired = true;
      unawaited(ViewerDisplayController.acquireLandscapeSupport());
    }
    if (scheduleRebuild && mounted) {
      _applyState(() {});
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _isPopping) return;
      _startDeferredPostEntranceWork();
    });
  }

  void _startDeferredPostEntranceWork() {
    if (!mounted || _isPopping || _deferredPostEntranceStarted) return;
    if (!_mediaLeaseConfirmed) {
      _pendingDeferredWorkAfterLease = true;
      return;
    }
    _deferredPostEntranceStarted = true;
    _syncZoomHandle(_currentIndex, resolveAspect: true);
    _schedulePrecacheNeighbors(_currentIndex, immediate: true);
    _scheduleFlipPeekIfNeeded();
    _scheduleAutoPlayCurrentLivePhoto();
  }

  void _triggerPureRotationHint({
    Duration duration = const Duration(milliseconds: 2500),
  }) {
    _pureRotationHintTimer?.cancel();
    if (mounted && !_showPureRotationHint) {
      _applyState(() => _showPureRotationHint = true);
    }
    _pureRotationHintTimer = Timer(duration, () {
      _pureRotationHintTimer = null;
      if (mounted && _showPureRotationHint) {
        _applyState(() => _showPureRotationHint = false);
      }
    });
  }

  void _syncBackTiltSensorSubscription() {
    final bool reduceMotion =
        mounted && AppMotion.reduceMotionOf(context);
    final bool wideSpread = mounted && AppWindowSpec.of(context).useLeftNavRail;
    final bool shouldAttach =
        mounted &&
        !_isPopping &&
        _isFlipped &&
        !wideSpread &&
        _isAppResumedNotifier.value &&
        !_isRouteHidingNotifier.value &&
        !reduceMotion;
    if (shouldAttach && !_backTiltSensorAttached) {
      _backTiltSensorAttached = true;
      TiltSensorService.instance.attach();
    } else if (!shouldAttach && _backTiltSensorAttached) {
      _backTiltSensorAttached = false;
      TiltSensorService.instance.detach();
    }
  }

  void _onLibraryStoreUpdatedForCoView() {
    if (!mounted || !_coViewingEnabled || _isPopping) return;
    if (_waitingSyncCoViewPhotoId == null) return;
    final coupleStore = widget.coupleSpaceStore;
    final coState = coupleStore?.coViewState;
    if (coupleStore == null ||
        !coupleStore.isPaired ||
        coState == null ||
        !coState.isFollowing ||
        coState.leaderDeviceId == coupleStore.myDeviceId) {
      return;
    }
    _followRemoteCoViewTarget(coState, coupleStore);
  }

  bool _isPhotoHiddenForMe(CoupleSpaceStore? coupleStore, String photoId) {
    if (coupleStore == null || !coupleStore.isPaired) return false;
    final canonical = coupleStore.mergeEngine.resolveCanonicalPhotoId(photoId);
    final rec = coupleStore.mergeEngine.photos[canonical];
    return rec != null && rec.hiddenByMemberIds.contains(coupleStore.myMemberId);
  }

  bool _isEntryCoViewDeliverable(
    CoupleSpaceStore? coupleStore,
    LibraryPhotoEntry entry,
  ) {
    if (coupleStore == null || !coupleStore.isPaired) return false;
    if (TimeCapsuleEntry.isForbiddenVaultPath(entry.photo.assetPath)) {
      return false;
    }
    if (_isPhotoHiddenForMe(coupleStore, entry.photo.id)) {
      return false;
    }
    return coupleStore.isPhotoDeliverableToPartner(
      photoId: entry.photo.id,
      albumId: entry.album.albumId,
    );
  }

  void _clearCoViewWaitingState({bool updateState = true}) {
    _coViewSyncWaitTimer?.cancel();
    _coViewSyncWaitTimer = null;
    if (_waitingSyncCoViewPhotoId == null && !_coViewSyncTimedOut) return;
    if (updateState && mounted) {
      _applyState(() {
        _waitingSyncCoViewPhotoId = null;
        _coViewSyncTimedOut = false;
      });
    } else {
      _waitingSyncCoViewPhotoId = null;
      _coViewSyncTimedOut = false;
    }
  }

  void _startCoViewWaitingForPhoto(String targetId, {bool forceRestart = false}) {
    if (!mounted) return;
    if (!forceRestart &&
        _waitingSyncCoViewPhotoId == targetId &&
        !_coViewSyncTimedOut &&
        _coViewSyncWaitTimer != null) {
      return;
    }
    _coViewSyncWaitTimer?.cancel();
    _applyState(() {
      _waitingSyncCoViewPhotoId = targetId;
      _coViewSyncTimedOut = false;
    });
    _coViewSyncWaitTimer = Timer(const Duration(seconds: 8), () {
      _coViewSyncWaitTimer = null;
      if (!mounted ||
          !_coViewingEnabled ||
          _waitingSyncCoViewPhotoId != targetId) {
        return;
      }
      _applyState(() => _coViewSyncTimedOut = true);
    });
  }

  void _pruneGestureKeysWindow(List<LibraryPhotoEntry> entries, int centerIndex) {
    if (_gestureKeys.length <= 7 || entries.isEmpty) return;
    final int minIdx = math.max(0, centerIndex - 3);
    final int maxIdx = math.min(entries.length - 1, centerIndex + 3);
    final Set<String> keepIds = <String>{
      for (int i = minIdx; i <= maxIdx; i++) entries[i].photo.id,
    };
    _gestureKeys.removeWhere((id, _) => !keepIds.contains(id));
  }

  void _onCoupleCoViewUpdated() {
    if (!mounted) return;
    final prevMode = _coupleModeNotifier.value;
    final nextMode = _readCoupleModeSnapshot();
    if (prevMode.isPaired != nextMode.isPaired) {
      _postcardHighlightScope.resetForScope();
    }
    if (prevMode != nextMode) {
      _coupleModeNotifier.value = nextMode;
    }
    if (!_coViewingEnabled || _isPopping) return;
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) {
      _resetCueSession();
      // R2-P1-APP-04: 看图同屏期间遭遇主动或伴侣解绑，立即安全复位同屏态、停计时器并失焦弹幕输入。
      if (_danmakuFocusNode.hasFocus) {
        _danmakuFocusNode.unfocus();
      }
      _clearCoViewWaitingState(updateState: false);
      _applyState(() {
        _coViewingEnabled = false;
        _waitingSyncCoViewPhotoId = null;
        _coViewSyncTimedOut = false;
      });
      return;
    }
    final coState = coupleStore.coViewState;
    if (_pendingFlip?.photoId != coState?.activePhotoId) _clearPendingFlip();
    if (coState == null || !coState.isFollowing || coState.sessionId != _cueSession) {
      _resetCueSession();
      _cueSession = coState?.sessionId;
    }
    if (coState == null ||
        !coState.isFollowing ||
        coState.activePhotoId.trim().isEmpty) {
      _clearCoViewWaitingState();
      return;
    }
    if ((_heartPhoto != null && _heartPhoto != coState.activePhotoId) ||
        (_reaction.value != null && _reaction.value!.photoId != coState.activePhotoId)) {
      _clearReactions();
    }
    final reaction = coState.backCue;
    if (reaction != null && reaction.isReaction) {
      _receiveBackCue(reaction);
      return;
    }
    // 只跟随伴侣发出的翻页信令（不自激回环）
    if (coState.leaderDeviceId == coupleStore.myDeviceId) {
      _clearCoViewWaitingState();
      return;
    }
    if (coState.backCue != null) {
      _receiveBackCue(coState.backCue!);
      return;
    }
    _followRemoteCoViewTarget(coState, coupleStore);
  }

  bool _matchesCoViewPhotoId(
    CoupleSpaceStore coupleStore,
    String candidatePhotoId,
    String targetActivePhotoId,
  ) {
    if (candidatePhotoId == targetActivePhotoId) return true;
    final canonicalCandidate = coupleStore.mergeEngine.resolveCanonicalPhotoId(
      candidatePhotoId,
    );
    if (canonicalCandidate == targetActivePhotoId) return true;
    final canonicalTarget = coupleStore.mergeEngine.resolveCanonicalPhotoId(
      targetActivePhotoId,
    );
    return canonicalCandidate == canonicalTarget;
  }

  void _followRemoteCoViewTarget(
    CoViewState coState,
    CoupleSpaceStore coupleStore,
  ) {
    final targetId = coState.activePhotoId.trim();
    if (targetId.isEmpty) return;

    // 严禁远端跟看信令强行翻出本机「仅对我隐藏」或私享/暗室照片
    if (_isPhotoHiddenForMe(coupleStore, targetId)) {
      _clearCoViewWaitingState();
      return;
    }

    final entries = _liveEntries;
    if (entries.isNotEmpty) {
      final safeIdx = _currentIndex.clamp(0, entries.length - 1);
      if (_matchesCoViewPhotoId(coupleStore, entries[safeIdx].photo.id, targetId)) {
        _clearCoViewWaitingState();
        return;
      }
      final localIdx = entries.indexWhere(
        (e) =>
            _matchesCoViewPhotoId(coupleStore, e.photo.id, targetId) &&
            _isEntryCoViewDeliverable(coupleStore, e),
      );
      if (localIdx >= 0) {
        _clearCoViewWaitingState();
        if (!_pageController.hasClients) {
          if (_currentIndex != localIdx && mounted) {
            _applyState(() => _currentIndex = localIdx);
          }
          return;
        }
        final targetPhotoId = entries[localIdx].photo.id;
        _applyingRemoteCoViewPhotoId = targetPhotoId;
        final duration = AppMotion.reduceMotionOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 240);
        unawaited(
          _pageController
              .animateToPage(
                localIdx,
                duration: duration,
                curve: Curves.easeOutCubic,
              )
              .whenComplete(() {
                if (_applyingRemoteCoViewPhotoId == targetPhotoId) {
                  _applyingRemoteCoViewPhotoId = null;
                }
              }),
        );
        return;
      }
    }

    // 当前相册未命中 -> 跨相册扫描全库公开共享相册，严格跳过本机已隐藏与 personal 层相册
    LibraryPhotoEntry? crossEntry;
    bool blockedByLocalIsolation = false;
    if (coState.activeAlbumId.trim().isNotEmpty) {
      final hintedAlbum = widget.libraryStore.albumById(coState.activeAlbumId);
      if (hintedAlbum != null) {
        for (final p in hintedAlbum.photos) {
          if (_matchesCoViewPhotoId(coupleStore, p.id, targetId)) {
            final candidate = LibraryPhotoEntry(album: hintedAlbum, photo: p);
            if (_isEntryCoViewDeliverable(coupleStore, candidate)) {
              crossEntry = candidate;
            } else {
              blockedByLocalIsolation = true;
            }
            break;
          }
        }
      }
    }
    if (crossEntry == null && !blockedByLocalIsolation) {
      for (final candidate in widget.libraryStore.orderedPhotoEntries) {
        if (_matchesCoViewPhotoId(coupleStore, candidate.photo.id, targetId)) {
          if (_isEntryCoViewDeliverable(coupleStore, candidate)) {
            crossEntry = candidate;
          } else {
            blockedByLocalIsolation = true;
          }
          break;
        }
      }
    }

    if (blockedByLocalIsolation) {
      _clearCoViewWaitingState();
      return;
    }

    if (crossEntry != null) {
      final targetAlbum = crossEntry.album;
      final nextEntries = targetAlbum.photos
          .where((p) => !_isPhotoHiddenForMe(coupleStore, p.id))
          .map((p) => LibraryPhotoEntry(album: targetAlbum, photo: p))
          .toList(growable: false);
      final targetIdx = nextEntries.indexWhere(
        (e) => e.photo.id == crossEntry!.photo.id,
      );
      if (targetIdx >= 0 && mounted) {
        final targetPhotoId = nextEntries[targetIdx].photo.id;
        _applyingRemoteCoViewPhotoId = targetPhotoId;
        _liveEntriesCacheRev = -1;
        _coViewSyncWaitTimer?.cancel();
        _coViewSyncWaitTimer = null;
        _applyState(() {
          _coViewCrossAlbumEntries = nextEntries;
          _currentIndex = targetIdx;
          _waitingSyncCoViewPhotoId = null;
          _coViewSyncTimedOut = false;
        });
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(targetIdx);
          }
          if (_applyingRemoteCoViewPhotoId == targetPhotoId) {
            _applyingRemoteCoViewPhotoId = null;
          }
          _syncZoomHandle(targetIdx);
          _syncCurrentVoicePlaying();
        });
        return;
      }
    }

    // 伴侣正在看的照片尚未同步落盘到本地 -> 居中给温和进度提示（含 8s 超时回退），等待同步到达后自动跳入
    _startCoViewWaitingForPhoto(targetId);
  }

  Rect _estimatePhotoContentRect(Size stageSize, PhotoItem photo) {
    if (stageSize.isEmpty) return Offset.zero & stageSize;
    final Rect? liveRect = _livePhotoContentRectNotifier.value;
    if (liveRect != null &&
        !liveRect.isEmpty &&
        liveRect.width.isFinite &&
        liveRect.height.isFinite) {
      return liveRect;
    }
    final gestureDetails = _gestureKeys[photo.id]?.currentState?.gestureDetails;
    final Rect? destRect = gestureDetails?.destinationRect;
    if (destRect != null &&
        !destRect.isEmpty &&
        destRect.width.isFinite &&
        destRect.height.isFinite) {
      return destRect;
    }
    return PhotoZoomRoute.computeContainedPhotoRect(
      screenSize: stageSize,
      photo: photo,
      aspectOverride: _resolvedAspects[photo.id],
    );
  }

  List<String> _authorOptions() {
    final paired = widget.coupleSpaceStore?.isPaired ?? false;
    if (!paired) {
      final self = CoupleLabelParser.primarySender(
        widget.libraryStore.coupleLabel,
      );
      return <String>[self];
    }
    return CoupleLabelParser.authorOptions(widget.libraryStore.coupleLabel);
  }

  String _extractFirstAuthor(String coupleLabel) {
    return CoupleLabelParser.primarySender(coupleLabel);
  }

  String _resolvedActiveAuthor(List<String> options) {
    if (options.contains(_activeAuthor)) {
      return _activeAuthor;
    }
    return options.first;
  }

  void _scheduleFlipPeekIfNeeded() {
    _flipPeekTimer?.cancel();
    _flipPeekTimer = null;
    if (widget.interactionStore.hasDiscoveredFlip ||
        AppMotion.reduceMotionOf(context)) {
      return;
    }
    _flipPeekTimer = Timer(const Duration(milliseconds: 900), () async {
      _flipPeekTimer = null;
      if (!mounted ||
          _isFlipped ||
          _isPopping ||
          _isDraggingFlipUp ||
          _isDraggingFlipDown ||
          _isPullingDown ||
          widget.interactionStore.hasDiscoveredFlip) {
        return;
      }
      try {
        await _peekController.forward();
        if (mounted) {
          await _peekController.reverse();
        }
      } catch (_) {
        // 忽略中断
      }
    });
  }

  void _setPureMode(bool pure) {
    if (pure) {
      _postcardHighlightScope.clearFocus();
    }
    _pureRotationHintTimer?.cancel();
    _pureRotationHintTimer = null;
    final nextShowOverlay = !pure;
    if (_showOverlay != nextShowOverlay ||
        _showPureRotationHint ||
        (pure && _pinNoteModeActive)) {
      _applyState(() {
        _showOverlay = nextShowOverlay;
        _showPureRotationHint = false;
        if (pure) {
          _pinNoteModeActive = false;
        }
      });
    }
    _setSystemImmersive(pure);
  }

  void _setSystemImmersive(bool immersive) {
    if (_isPureModeImmersive == immersive) return;
    _isPureModeImmersive = immersive;
    final SystemUiMode targetMode = immersive
        ? SystemUiMode.immersiveSticky
        : SystemUiMode.edgeToEdge;
    if (_PhotoViewerPageState._lastAppliedSystemUiMode == targetMode) return;
    _PhotoViewerPageState._lastAppliedSystemUiMode = targetMode;
    try {
      SystemChrome.setEnabledSystemUIMode(targetMode);
    } catch (_) {
      // 测试环境忽略
    }
  }

  void _restoreSystemUi() {
    _isPureModeImmersive = false;
    if (_PhotoViewerPageState._lastAppliedSystemUiMode == SystemUiMode.edgeToEdge) return;
    _PhotoViewerPageState._lastAppliedSystemUiMode = SystemUiMode.edgeToEdge;
    try {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } catch (_) {
      // 忽略异常
    }
  }

  String _voiceTargetKeyFor(String photoId) => 'photo_$photoId';

  void _syncCurrentVoicePlaying() {
    if (!mounted) return;
    if (_coViewingEnabled) _syncVoiceCue();
    final photo = _currentPhotoOrNull();
    bool playing = false;
    if (photo != null) {
      final note = widget.interactionStore.voiceNoteFor(photo.id);
      if (note != null) {
        final pb = VoiceNoteService.instance.playbackStateNotifier.value;
        playing =
            pb.isPlaying &&
            pb.activeTargetKey == _voiceTargetKeyFor(photo.id) &&
            pb.playingFileName == note.voiceFileName;
      }
    }
    if (_isCurrentVoicePlayingNotifier.value != playing) {
      _isCurrentVoicePlayingNotifier.value = playing;
    }
  }

  void _stopViewerVoiceSession() {
    _exchangeVoiceOwnerGeneration++;
    final service = VoiceNoteService.instance;
    final pbTarget = service.playbackStateNotifier.value.activeTargetKey;
    // 无条件中止看图态语音（覆盖 play() 异步返回前的飞行窗口 pbTarget == null）
    if (pbTarget == null ||
        pbTarget.startsWith('photo_') ||
        _viewerVoiceSessionRequested) {
      unawaited(service.stopPlayback());
    }
    _viewerVoiceSessionRequested = false;
    final recState = service.recordStateNotifier.value;
    if (recState.isRecording &&
        (recState.activeTargetKey == null ||
            recState.activeTargetKey!.startsWith('photo_'))) {
      unawaited(service.cancelRecording());
    }
    _isLongPressPlayingVoice = false;
    if (_isCurrentVoicePlayingNotifier.value) {
      _isCurrentVoicePlayingNotifier.value = false;
    }
  }

  Future<void> _toggleCurrentPhotoVoice(
    PhotoItem photo, {
    bool forceStart = false,
  }) async {
    final note = widget.interactionStore.voiceNoteFor(photo.id);
    if (note == null) return;
    final service = VoiceNoteService.instance;
    final targetKey = _voiceTargetKeyFor(photo.id);
    final pb = service.playbackStateNotifier.value;
    final bool isPlayingSelf =
        pb.isPlaying &&
        pb.activeTargetKey == targetKey &&
        pb.playingFileName == note.voiceFileName;
    if (isPlayingSelf && !forceStart) {
      _viewerVoiceSessionRequested = false;
      await service.stopPlayback();
      _syncCurrentVoicePlaying();
      return;
    }
    if (_motionState.value.isLivePlaying) {
      _stopLivePhotoPlayback();
    }
    _viewerVoiceSessionRequested = true;
    await service.play(note, targetKey: targetKey);
    _syncCurrentVoicePlaying();
  }

  void _handleSavePhotoVoiceNote(PhotoItem photo, VoiceNoteAttachment saved) {
    final previous = widget.interactionStore.voiceNoteFor(photo.id);
    if (previous != null && previous.voiceFileName != saved.voiceFileName) {
      final pb = VoiceNoteService.instance.playbackStateNotifier.value;
      if (pb.activeTargetKey == _voiceTargetKeyFor(photo.id) ||
          pb.playingFileName == previous.voiceFileName) {
        unawaited(VoiceNoteService.instance.stopPlayback());
      }
      final externalRefs = widget.ritualsStore?.allCapsuleVoiceFileNames;
      if (externalRefs != null &&
          externalRefs.contains(previous.voiceFileName)) {
        // 旧语音仍被时光胶囊共享引用时先解绑但不删文件，避免 setVoiceNote 内部误删共享文件。
        widget.interactionStore.removeVoiceNote(
          photo.id,
          deleteFileIfUnreferenced: false,
        );
      }
    }
    widget.interactionStore.setVoiceNote(photo.id, saved);
    _syncCurrentVoicePlaying();
  }

  void _handleDeletePhotoVoiceNote(PhotoItem photo) {
    final existing = widget.interactionStore.voiceNoteFor(photo.id);
    if (existing != null) {
      final pb = VoiceNoteService.instance.playbackStateNotifier.value;
      if (pb.activeTargetKey == _voiceTargetKeyFor(photo.id) ||
          pb.playingFileName == existing.voiceFileName) {
        unawaited(VoiceNoteService.instance.stopPlayback());
      }
    }
    widget.interactionStore.removeVoiceNote(
      photo.id,
      externalReferencedVoiceFileNames:
          widget.ritualsStore?.allCapsuleVoiceFileNames,
    );
    _syncCurrentVoicePlaying();
  }

  void _reconcileEntriesAfterMutation() {
    if (!mounted) return;
    _postcardHighlightScope.resetForScope();
    final remaining = _liveEntries;
    if (remaining.isEmpty) {
      widget.hiddenSourcePhotoIdNotifier?.value = null;
      if (!_isPopping) {
        _isPopping = true;
        final route = ModalRoute.of(context);
        if (route != null && route.isCurrent) {
          Navigator.of(context).pop();
        } else if (route != null && route.isActive) {
          Navigator.of(context).removeRoute(route);
        }
      }
      return;
    }
    final aliveIds = remaining.map((e) => e.photo.id).toSet();
    _gestureKeys.removeWhere((id, _) => !aliveIds.contains(id));
    final int stableIdx = _lastActivePhotoId == null
        ? -1
        : remaining.indexWhere((e) => e.photo.id == _lastActivePhotoId);
    final int resolvedIndex = stableIdx >= 0
        ? stableIdx
        : _currentIndex.clamp(0, remaining.length - 1);
    final currentPhotoId = remaining[resolvedIndex].photo.id;
    final bool photoReplaced =
        _lastActivePhotoId != null && _lastActivePhotoId != currentPhotoId;
    if (photoReplaced && !aliveIds.contains(_lastActivePhotoId)) {
      _whisperController.clear();
    }
    _lastActivePhotoId = currentPhotoId;
    _isZoomedNotifier.value = _currentImageScale() > 1.04;
    if (widget.hiddenSourcePhotoIdNotifier?.value != null) {
      widget.hiddenSourcePhotoIdNotifier!.value = null;
    }
    if (_currentIndex != resolvedIndex) {
      _applyState(() {
        _currentIndex = resolvedIndex;
      });
    } else {
      _applyState(() {});
    }
    if (_pageController.hasClients &&
        _pageController.page?.round() != resolvedIndex) {
      _pageController.jumpToPage(resolvedIndex);
    }
    _syncZoomHandle(resolvedIndex);
    _syncCurrentVoicePlaying();
    _scheduleAutoPlayCurrentLivePhoto();
  }

  void _syncZoomHandle(int index, {bool resolveAspect = true}) {
    if (!_mediaLeaseConfirmed) return;
    final entries = _liveEntries;
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    final photo = entries[index].photo;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final provider = photo.isAnimatedImage
        ? PhotoImageProviders.stillFullScreen(
            photo.assetPath,
            logicalScreenWidth: screenSize.width,
            devicePixelRatio: dpr,
          )
        : PhotoImageProviders.fullScreen(
            photo.assetPath,
            logicalScreenWidth: screenSize.width,
            devicePixelRatio: dpr,
          );
    if (widget.zoomHandle != null) {
      widget.zoomHandle!.activePhoto = photo;
      widget.zoomHandle!.activeProvider = provider;
      widget.zoomHandle!.activeAspectRatio = _resolvedAspects[photo.id];
    }
    if (resolveAspect) {
      _resolvePhotoAspect(photo, provider);
    }
  }

  void _resolvePhotoAspect(PhotoItem photo, ImageProvider provider) {
    if (_resolvedAspects.containsKey(photo.id)) return;
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    late final ({ImageStream stream, ImageStreamListener listener}) record;
    listener = ImageStreamListener(
      (ImageInfo info, bool sync) {
        _pendingAspectStreams.remove(record);
        stream.removeListener(listener);
        try {
          final ui.Image img = info.image;
          if (img.width > 0 && img.height > 0 && mounted) {
            final ratio = img.width / img.height;
            _resolvedAspects[photo.id] = ratio;
            while (_resolvedAspects.length >
                _PhotoViewerPageState._maxResolvedAspectsCache) {
              final oldestKey = _resolvedAspects.keys.first;
              if (oldestKey == photo.id && _resolvedAspects.length > 1) {
                _resolvedAspects.remove(_resolvedAspects.keys.elementAt(1));
              } else {
                _resolvedAspects.remove(oldestKey);
              }
            }
            if (widget.zoomHandle?.activePhoto.id == photo.id) {
              widget.zoomHandle!.activeAspectRatio = ratio;
            }
          }
        } finally {
          info.dispose();
        }
      },
      onError: (_, _) {
        _pendingAspectStreams.remove(record);
        stream.removeListener(listener);
      },
    );
    record = (stream: stream, listener: listener);
    _pendingAspectStreams.add(record);
    stream.addListener(listener);
  }

  void _cancelScheduledPrecache() {
    _precacheSettleTimer?.cancel();
    _precacheSettleTimer = null;
    _precacheEpoch++;
    _precacheQueue.clear();
    _cancelPendingPrecacheStreams();
  }

  /// O-07：滑动停稳后按内存预算预热左右相邻图片；快速连续翻页期间主动防抖并取消无效预热。
  void _schedulePrecacheNeighbors(int index, {bool immediate = false}) {
    if (!mounted || !_mediaLeaseConfirmed) return;
    _cancelScheduledPrecache();
    if (immediate &&
        _isPageSettled() &&
        _activePointers == 0 &&
        !_isScrubbingFilmstrip) {
      _precacheNeighbors(index);
      return;
    }
    final int scheduledEpoch = _precacheEpoch;
    _precacheSettleTimer = Timer(_PhotoViewerPageState._precacheSettleDelay, () {
      _precacheSettleTimer = null;
      if (!mounted ||
          scheduledEpoch != _precacheEpoch ||
          _isPopping ||
          _activePointers != 0 ||
          _isScrubbingFilmstrip ||
          !_isPageSettled()) {
        return;
      }
      _precacheNeighbors(_currentIndex);
    });
  }

  void _precacheNeighbors(int index) {
    if (!_mediaLeaseConfirmed || !mounted) return;
    final ImageCache cache = PaintingBinding.instance.imageCache;
    if (_isLowMemoryPressure &&
        cache.maximumSizeBytes > 0 &&
        cache.currentSizeBytes < cache.maximumSizeBytes * 0.5) {
      _isLowMemoryPressure = false;
    }
    final budget = PhotoViewerPage.computeNeighborPrecacheBudget(
      currentSizeBytes: cache.currentSizeBytes,
      maximumSizeBytes: cache.maximumSizeBytes,
      currentSize: cache.currentSize,
      maximumSize: cache.maximumSize,
      lowMemoryPressure: _isLowMemoryPressure,
    );
    if (budget.maxNeighbors <= 0 || budget.maxConcurrency <= 0) {
      return;
    }

    final double logicalWidth = MediaQuery.sizeOf(context).width;
    final double devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final entries = _liveEntries;
    if (entries.isEmpty) return;

    _precacheEpoch++;
    _precacheQueue.clear();
    _cancelPendingPrecacheStreams();
    final int dir = _lastPageDirection >= 0 ? 1 : -1;
    final List<int> candidateIndices = budget.maxNeighbors == 1
        ? <int>[index + dir]
        : <int>[index + dir, index - dir];
    final Set<int> queued = <int>{};
    for (final neighborIndex in candidateIndices) {
      if (neighborIndex < 0 ||
          neighborIndex >= entries.length ||
          neighborIndex == index ||
          !queued.add(neighborIndex)) {
        continue;
      }
      final photo = entries[neighborIndex].photo;
      final provider = photo.isAnimatedImage
          ? PhotoImageProviders.stillFullScreen(
              photo.assetPath,
              logicalScreenWidth: logicalWidth,
              devicePixelRatio: devicePixelRatio,
            )
          : PhotoImageProviders.fullScreen(
              photo.assetPath,
              logicalScreenWidth: logicalWidth,
              devicePixelRatio: devicePixelRatio,
            );
      _precacheQueue.add((epoch: _precacheEpoch, provider: provider));
    }
    _pumpPrecacheQueue(maxConcurrency: budget.maxConcurrency);
  }

  void _pumpPrecacheQueue({int maxConcurrency = 2}) {
    if (!mounted) return;
    final ImageConfiguration config = createLocalImageConfiguration(context);
    while (_activePrecacheCount < maxConcurrency && _precacheQueue.isNotEmpty) {
      final task = _precacheQueue.removeAt(0);
      if (task.epoch != _precacheEpoch) continue;
      final ImageStream stream = task.provider.resolve(config);
      var finished = false;
      var inSyncAdd = true;
      late final ImageStreamListener listener;
      late final ({ImageStream stream, ImageStreamListener listener}) record;
      void finish() {
        if (finished) return;
        finished = true;
        _pendingPrecacheStreams.remove(record);
        stream.removeListener(listener);
        if (task.epoch == _precacheEpoch) {
          _activePrecacheCount = math.max(0, _activePrecacheCount - 1);
        }
        if (!inSyncAdd && mounted && task.epoch == _precacheEpoch) {
          _pumpPrecacheQueue(maxConcurrency: maxConcurrency);
        }
      }

      listener = ImageStreamListener(
        (ImageInfo info, bool _) {
          info.dispose();
          finish();
        },
        onError: (Object _, StackTrace? _) {
          finish();
        },
      );
      record = (stream: stream, listener: listener);
      _activePrecacheCount++;
      _pendingPrecacheStreams.add(record);
      stream.addListener(listener);
      inSyncAdd = false;
    }
  }

  double _currentImageScale() {
    final photoId = _currentPhotoOrNull()?.id;
    if (photoId == null) return 1.0;
    final state = _gestureKeys[photoId]?.currentState;
    return state?.gestureDetails?.totalScale ?? 1.0;
  }

  PhotoItem? _currentPhotoOrNull() {
    final entries = _liveEntries;
    if (entries.isEmpty) return null;
    final safeIdx = _currentIndex.clamp(0, entries.length - 1);
    return entries[safeIdx].photo;
  }

  bool _isPageSettled() {
    if (!_pageController.hasClients ||
        !_pageController.position.haveDimensions) {
      return true;
    }
    final double? page = _pageController.page;
    if (page == null) return true;
    return (page - _currentIndex).abs() <= 0.02;
  }

  bool _canPlayLivePhotoNow(
    PhotoItem photo, {
    required bool ignoreReduceMotion,
  }) {
    if (!_mediaLeaseConfirmed || !mounted || !photo.isLivePhoto || !photo.hasLocalMotionVideo) {
      return false;
    }
    if (!ignoreReduceMotion && AppMotion.reduceMotionOf(context)) {
      return false;
    }
    if (_isRouteHidingNotifier.value || !_isAppResumedNotifier.value) {
      return false;
    }
    if (_isPopping ||
        _isFlipped ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown ||
        _isPullingDown ||
        _isPullResetting ||
        !_pullState.value.isZero) {
      return false;
    }
    if (_currentImageScale() > 1.04 || _isZoomedNotifier.value) {
      return false;
    }
    if (ModalRoute.isCurrentOf(context) == false ||
        (_pageController.hasClients && _pageController.position.isScrollingNotifier.value) ||
        !_isPageSettled()) {
      return false;
    }
    return true;
  }

  bool _shouldPlayAnimatedImage(
    PhotoItem photo, {
    required int index,
    required int activeIndex,
    required bool isPulling,
    required bool isZoomed,
    required bool isRouteHiding,
    required bool isAppResumed,
    required bool isPausedByUser,
    required bool reduceMotion,
  }) {
    if (!photo.isAnimatedImage) return false;
    if (index != activeIndex) return false;
    if (reduceMotion ||
        isPausedByUser ||
        isRouteHiding ||
        !isAppResumed ||
        isPulling ||
        isZoomed ||
        _isPopping ||
        _isFlipped ||
        _isDraggingFlipUp ||
        _isDraggingFlipDown) {
      return false;
    }
    return true;
  }

  void _applyRouteHidingState(bool hiding) {
    if (_isRouteHidingNotifier.value != hiding) {
      _isRouteHidingNotifier.value = hiding;
      if (hiding) {
        _clearReactions();
        _stopLivePhotoPlayback();
      } else {
        _scheduleAutoPlayCurrentLivePhoto();
      }
    }
    _syncBackTiltSensorSubscription();
  }

  void _onHideViewerPhotoChanged() {
    if (!mounted) return;
    final bool hiding = widget.hideViewerPhotoNotifier?.value ?? false;
    _applyRouteHidingState(hiding);
  }

  void _scheduleAutoPlayCurrentLivePhoto() {
    final restGeneration = ++_previewRestGeneration;
    final photo = _currentPhotoOrNull();
    if (photo == null || !photo.hasLocalMotionVideo ||
        _autoPlayedLivePhotoId == photo.id) {
      return;
    }
    final generation = _motionSessionGen;
    _motionGovernor.afterRest(() async {
      await _motionPrefs.load();
      if (!mounted || generation != _motionSessionGen ||
          restGeneration != _previewRestGeneration ||
          !_motionPrefs.autoPreview || _activePointers != 0 ||
          _isScrubbingFilmstrip || _isTouchingFilmstrip ||
          _autoPlayedLivePhotoId == photo.id ||
          _currentPhotoOrNull()?.id != photo.id) {
        return;
      }
      await _startLivePhotoPlayback(photo, isManualReplay: false,
          loop: _motionPrefs.looping);
    });
  }

  void _changeLiveMode(PhotoItem photo) {
    final loop = !_motionPrefs.looping;
    unawaited(_motionPrefs.setLooping(loop));
    unawaited(_startLivePhotoPlayback(photo, isManualReplay: !loop, loop: loop));
  }

  Future<void> _startLivePhotoPlayback(
    PhotoItem photo, {
    required bool isManualReplay,
    bool loop = false,
  }) async {
    if (!mounted || !photo.isLivePhoto || !photo.hasLocalMotionVideo) return;
    if (!_canPlayLivePhotoNow(photo, ignoreReduceMotion: isManualReplay)) {
      return;
    }

    _motionGovernor.cancel();
    _loopingLive = loop;
    _previewLive = !isManualReplay && !loop;
    _loopSleeping = false;
    _motionOwnerToken = MotionPlayerService.instance.acquireOwnerToken();
    _motionFirstFrameFallbackTimer?.cancel();
    _motionFirstFrameFallbackTimer = null;
    _motionFadeDisposeTimer?.cancel();
    _motionFadeDisposeTimer = null;

    final int? prevTextureId = _motionState.value.textureId;
    if (prevTextureId != null) {
      unawaited(MotionPlayerService.instance.pause(prevTextureId));
      unawaited(MotionPlayerService.instance.disposeTexture(prevTextureId));
    }

    final int gen = ++_motionSessionGen;
    if (_autoPlayedLivePhotoId != photo.id) {
      _liveRetryAttemptedPhotoId = null;
    }
    _autoPlayedLivePhotoId = photo.id;

    // 新播前先收起旧纹理展示，确保零残影且顶部胶囊即时进入播放态
    _motionState.value = _MotionPlaybackState(
      photoId: photo.id,
      isLivePlaying: true,
      isAnimatedImagePaused: _motionState.value.isAnimatedImagePaused,
    );

    // A stalled prepare must not retain the application's only surface.
    _motionFirstFrameFallbackTimer = Timer(const Duration(seconds: 5), () {
      if (mounted && gen == _motionSessionGen) _stopLivePhotoPlayback();
    });
    final session = await MotionPlayerService.instance.prepare(
      photo.motionVideoPath!,
      muted: !isManualReplay,
      looping: loop,
      ownerToken: _motionOwnerToken,
      motionWidth: photo.motionWidth,
      motionHeight: photo.motionHeight,
      motionRotation: photo.motionRotation,
    );

    if (gen == _motionSessionGen) {
      _motionFirstFrameFallbackTimer?.cancel();
    }
    if (!mounted ||
        gen != _motionSessionGen ||
        _currentPhotoOrNull()?.id != photo.id ||
        !_canPlayLivePhotoNow(photo, ignoreReduceMotion: isManualReplay)) {
      if (session != null) {
        unawaited(MotionPlayerService.instance.pause(session.textureId));
        unawaited(MotionPlayerService.instance.disposeTexture(session.textureId));
      }
      if (mounted && gen == _motionSessionGen) {
        _motionState.value = _motionState.value.copyWith(
          clearTexture: true,
          clearPhotoId: true,
          clearAspectRatio: true,
          isLivePlaying: false,
          hasFirstFrame: false,
          mountTexture: false,
        );
      }
      return;
    }

    if (session == null) {
      _recoverLivePhoto();
      return;
    }

    // 先登记活跃 textureId，保证先于 play() 返回到达的 first_frame 事件不会丢失
    _motionState.value = _motionState.value.copyWith(
      textureId: session.textureId,
      photoId: photo.id,
      videoAspectRatio: session.aspectRatio,
      isLivePlaying: true,
      hasFirstFrame: false,
      mountTexture: false,
    );

    final started = await MotionPlayerService.instance.play(session.textureId);
    if (!mounted ||
        gen != _motionSessionGen ||
        _currentPhotoOrNull()?.id != photo.id ||
        !_canPlayLivePhotoNow(photo, ignoreReduceMotion: isManualReplay)) {
      unawaited(MotionPlayerService.instance.pause(session.textureId));
      unawaited(MotionPlayerService.instance.disposeTexture(session.textureId));
      return;
    }
    if (!started) {
      _recoverLivePhoto();
      return;
    }

    if (!_motionState.value.isLivePlaying) return;
    // Keep the still visible until the platform confirms actual rendering.
    if (!_motionState.value.hasFirstFrame) {
      _motionFirstFrameFallbackTimer = Timer(const Duration(seconds: 2), () {
        if (mounted && gen == _motionSessionGen) _recoverLivePhoto();
      });
    }
    if (!isManualReplay) {
      _motionGovernor.limit(
        looping: loop,
        durationMs: session.durationMs,
        stop: () {
          if (!mounted || gen != _motionSessionGen) return;
          _loopSleeping = loop;
          unawaited(MotionPlayerService.instance.pause(session.textureId));
          _onMotionPlayerEvent(MotionPlayerEvent(
            textureId: session.textureId,
            type: MotionPlayerEventType.completed,
          ));
        },
      );
    }
  }
}
