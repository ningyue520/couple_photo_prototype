part of '../photo_viewer_page.dart';

extension _PhotoViewerPart06 on _PhotoViewerPageState {

  /// V11.0 已配对双人明信片交换日记面板容器（单人未配对或私享/未揭晓惊喜图不调用，保持原明信片零改动）。
  Widget _buildCoupleExchangePostcard({
    required CoupleSpaceStore coupleStore,
    required AdaptivePhotoTheme theme,
    required LibraryPhotoEntry entry,
    required PhotoItem photo,
    required bool embeddedSpreadMode,
    required bool isPanelVisible,
  }) {
    final double topPad = embeddedSpreadMode
        ? 8.0
        : MediaQuery.paddingOf(context).top + 10.0;
    final recTargetKey = _exchangeVoiceRecordTargetKey(photo.id);
    final legacyVoiceTargetKey = _voiceTargetKeyFor(photo.id);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () {
        if (_postcardHighlightScope.isFocusing) {
          _postcardHighlightScope.clearFocus();
        }
      },
      child: Container(
        key: const Key('viewer_couple_exchange_postcard'),
        color: theme.surfacePrimary,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (!embeddedSpreadMode)
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.25,
                child: Padding(
                  key: _backTopHandleKey,
                  // Keep the separate 44 dp viewer back button clear of the title.
                  padding: EdgeInsets.fromLTRB(60, topPad, 16, 4),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '双人交换明信片',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '导出精装明信片',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            _postcardHighlightScope.clearFocus();
                            showPostcardExportSheet(
                              context,
                              entry: entry,
                              libraryStore: widget.libraryStore,
                              interactionStore: widget.interactionStore,
                              coupleSpaceStore: widget.coupleSpaceStore,
                              theme: theme,
                            );
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '导出明信片',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '翻回照片正面',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _snapFlipTo(false),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '翻回照片',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textPrimary,
                                    fontSize: 11.5,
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
              )
            else
              MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.25,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                  child: Row(
                    children: <Widget>[
                      const Spacer(),
                      Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: '导出精装明信片',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            _postcardHighlightScope.clearFocus();
                            showPostcardExportSheet(
                              context,
                              entry: entry,
                              libraryStore: widget.libraryStore,
                              interactionStore: widget.interactionStore,
                              coupleSpaceStore: widget.coupleSpaceStore,
                              theme: theme,
                            );
                          },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '导出明信片',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w500,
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
            Expanded(
              child: ValueListenableBuilder<bool>(
                valueListenable: _isDraggingFlipDownNotifier,
                builder: (context, draggingFlipDown, scrollBody) {
                  return SingleChildScrollView(
                    controller: embeddedSpreadMode
                        ? null
                        : _whisperScrollController,
                    physics: !embeddedSpreadMode && draggingFlipDown
                        ? const NeverScrollableScrollPhysics()
                        : const BouncingScrollPhysics(
                            parent: AlwaysScrollableScrollPhysics(),
                          ),
                    padding: embeddedSpreadMode
                        ? EdgeInsets.only(
                            bottom: MediaQuery.paddingOf(context).bottom,
                          )
                        : EdgeInsets.fromLTRB(
                            14,
                            6,
                            14,
                            MediaQuery.paddingOf(context).bottom + 20,
                          ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_coViewingEnabled && !embeddedSpreadMode) _voiceSyncBar(theme),
                        ViewerDeliveryPostmarkCard(
                          library: widget.libraryStore, store: coupleStore, rituals: widget.ritualsStore,
                          photoId: photo.id, theme: theme, letterId: widget.deliveryLetterId),
                        scrollBody!,
                      ],
                    ),
                  );
                },
                child: AnimatedBuilder(
                  animation: _exchangePostcardListenable,
                  builder: (context, _) {
                    final legacyWhispers =
                        widget.interactionStore.whispersFor(photo);
                    final legacyVoice =
                        widget.interactionStore.voiceNoteFor(photo.id);
                    final pb =
                        VoiceNoteService.instance.playbackStateNotifier.value;
                    final rec =
                        VoiceNoteService.instance.recordStateNotifier.value;
                    final bool isLegacyPlaying =
                        legacyVoice != null &&
                        pb.isPlaying &&
                        pb.activeTargetKey == legacyVoiceTargetKey &&
                        pb.playingFileName == legacyVoice.voiceFileName;
                    final bool isRecordingExchangeVoice =
                        rec.isRecording && rec.activeTargetKey == recTargetKey;

                    return CouplePostcardExchangePanel(
                      key: const Key('viewer_couple_exchange_panel'),
                      store: coupleStore,
                      theme: theme,
                      photoId: photo.id,
                      albumId: entry.album.albumId,
                      embeddedSpreadMode: embeddedSpreadMode,
                      isPanelVisible: isPanelVisible,
                      highlightScopeController: _postcardHighlightScope,
                      inputBarZoneKey: _backInputZoneKey,
                      legacyWhispers: legacyWhispers,
                      archivedEntries: widget.interactionStore.archivedExchangeDiaryFor(photo.id),
                      legacyVoiceNote: legacyVoice,
                      isLegacyVoicePlaying: isLegacyPlaying,
                      onToggleLegacyVoice: legacyVoice == null
                          ? null
                          : () => unawaited(_toggleCurrentPhotoVoice(photo)),
                      isRecordingVoice: isRecordingExchangeVoice,
                      useSimulatedPlaybackFallback: false,
                      onRecordVoice: () =>
                          _handleToggleCoupleExchangeVoiceRecord(
                            coupleStore: coupleStore,
                            theme: theme,
                            photo: photo,
                            albumId: entry.album.albumId,
                          ),
                      onPlayVoiceEntry: (voiceEntry) =>
                          _handlePlayCoupleExchangeVoiceEntry(
                            entry: voiceEntry,
                            theme: theme,
                          ),
                      onStopVoice: () =>
                          unawaited(VoiceNoteService.instance.stopPlayback()),
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// V11.0 平板横屏右侧纯色对开侧板：顶部轻切换「明信片手记 / EXIF 参数」，支持一键收起。
  Widget _buildWideSpreadSidePanel({
    required AdaptivePhotoTheme theme,
    required LibraryPhotoEntry entry,
    required Widget postcardChild,
  }) {
    final double topInset = MediaQuery.paddingOf(context).top;
    return DecoratedBox(
      key: const Key('viewer_wide_spread_side_panel'),
      decoration: BoxDecoration(
        color: theme.surfacePrimary,
        border: Border(
          left: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 原生暗房检查器顶栏：最小高度 topInset + 54.0 与左侧 ViewerTopOverlayBar 中心齐平，
          // 限幅文本缩放并解除死高防止 1.5x–2.0x 大字溢出，收起按钮外热区达标 44×44dp。
          MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.2,
            child: Container(
              constraints: BoxConstraints(minHeight: topInset + 54.0),
              padding: EdgeInsets.fromLTRB(18, topInset + 5, 10, 5),
              color: theme.surfacePrimary,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Container(
                        padding: const EdgeInsets.all(2.5),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.cardSurfaceBg,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _buildSpreadSideTabChip(
                              key: const Key('viewer_spread_tab_postcard'),
                              label: '明信片手记',
                              active:
                                  _spreadSideTab ==
                                  _ViewerSpreadSideTab.postcard,
                              theme: theme,
                              onTap: () {
                                if (_spreadSideTab ==
                                    _ViewerSpreadSideTab.postcard) {
                                  return;
                                }
                                HapticsService.instance.trigger(
                                  HapticCue.lightTap,
                                );
                                _applyState(
                                  () => _spreadSideTab =
                                      _ViewerSpreadSideTab.postcard,
                                );
                              },
                            ),
                            _buildSpreadSideTabChip(
                              key: const Key('viewer_spread_tab_exif'),
                              label: 'EXIF 参数',
                              active:
                                  _spreadSideTab == _ViewerSpreadSideTab.exif,
                              theme: theme,
                              onTap: () {
                                if (_spreadSideTab ==
                                    _ViewerSpreadSideTab.exif) {
                                  return;
                                }
                                _postcardHighlightScope.clearFocus();
                                HapticsService.instance.trigger(
                                  HapticCue.lightTap,
                                );
                                _applyState(() {
                                  _spreadSideTab = _ViewerSpreadSideTab.exif;
                                  _hasOpenedSpreadExifTab = true;
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  _buildUnifiedFavoriteHeartButton(
                    photo: entry.photo,
                    theme: theme,
                    coupleStore: widget.coupleSpaceStore,
                    albumId: entry.album.albumId,
                  ),
                  const SizedBox(width: 4),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '收起侧栏',
                    child: SpringPressable(
                      key: const Key('viewer_spread_collapse_btn'),
                      onTap: () {
                        _postcardHighlightScope.clearFocus();
                        HapticsService.instance.trigger(HapticCue.lightTap);
                        _applyState(() => _spreadSidePaneCollapsed = true);
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: theme.surfaceSecondary.withValues(
                                alpha: theme.isLight ? 0.65 : 0.72,
                              ),
                            ),
                            child: Center(
                              child: Icon(
                                Icons.keyboard_double_arrow_right_rounded,
                                size: 18,
                                color: theme.textSecondary,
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
          Expanded(
            child: IndexedStack(
              index: _spreadSideTab == _ViewerSpreadSideTab.postcard ? 0 : 1,
              children: <Widget>[
                postcardChild,
                if (_hasOpenedSpreadExifTab ||
                    _spreadSideTab == _ViewerSpreadSideTab.exif)
                  KeyedSubtree(
                    key: const Key('viewer_spread_exif_panel'),
                    child: ListenableBuilder(
                      listenable: widget.interactionStore,
                      builder: (context, _) {
                        return ViewerExifDarkroomSheet(
                          key: ValueKey<String>(entry.photo.id),
                          entry: entry,
                          theme: theme,
                          whispers: widget.interactionStore.whispersFor(
                            entry.photo,
                          ),
                          voiceNote: widget.interactionStore.voiceNoteFor(
                            entry.photo.id,
                          ),
                          hdrActive:
                              ViewerDisplayController.currentColorMode !=
                              'default',
                          embeddedSpreadMode: true,
                          coupleSpaceStore: widget.coupleSpaceStore,
                          coupleLibraryBridge: widget.coupleLibraryBridge,
                          onApplyDateCity: widget.libraryStore.batchUpdatePhotoDateAndCity,
                          onCalibrateTakenAt: (calibratedDateTime) =>
                              _handleCalibratePhotoTakenAt(
                                entry,
                                theme,
                                calibratedDateTime,
                              ),
                          onColorSwatchTap: (swatch) =>
                              _handleDarkroomColorSwatchTap(swatch, theme),
                        );
                      },
                    ),
                  )
                else
                  const SizedBox.shrink(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSpreadSideTabChip({
    required Key key,
    required String label,
    required bool active,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    return Semantics(
      button: true,
      selected: active,
      excludeSemantics: true,
      label: label,
      child: GestureDetector(
        key: key,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active ? theme.controlActiveBg : Colors.transparent,
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.metaStyle(
              fontSize: 11.8,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              color: active ? theme.controlActiveFg : theme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }

  /// 仅在公开活跃相册中查找配对原图（按库版本缓存），天然排除回收站与隐私暗室照片。
  PhotoItem? _resolvePublicPairedOrigin(PhotoItem photo) {
    final String? originId = photo.pairedOriginPhotoId?.trim();
    if (originId == null || originId.isEmpty || originId == photo.id) {
      return null;
    }
    final int libRev = widget.libraryStore.libraryRevision;
    if (_pairedOriginLibraryRev == libRev &&
        _pairedOriginPhotoId == photo.id &&
        _pairedOriginTargetId == originId) {
      return _cachedPairedOrigin;
    }
    PhotoItem? found;
    for (final candidate in widget.libraryStore.orderedPhotoEntries) {
      if (candidate.photo.id == originId) {
        found = candidate.photo;
        break;
      }
    }
    _pairedOriginLibraryRev = libRev;
    _pairedOriginPhotoId = photo.id;
    _pairedOriginTargetId = originId;
    _cachedPairedOrigin = found;
    return found;
  }

  Widget _buildTimeCurtainPill({
    required AdaptivePhotoTheme theme,
    required PhotoItem currentPhoto,
    required PhotoItem originPhoto,
  }) {
    final Color shadowInk = theme.pack.opticalShadowInk;
    return Semantics(
      button: true,
      label: '拉开时光对比',
      child: GestureDetector(
        key: const Key('viewer_time_curtain_pill'),
        behavior: HitTestBehavior.opaque,
        onTap: () async {
          V3HapticsBridge.trigger('light_tap');
          _stopLivePhotoPlayback(
            clearAutoPlayMark: true,
            resetAnimatedImagePause: true,
          );
          _stopViewerVoiceSession();
          await openTimeCurtainComparePage(
            context,
            theme: theme,
            currentPhoto: currentPhoto,
            originPhoto: originPhoto,
          );
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: theme.paperFrameBg.withValues(
              alpha: theme.isLight ? 0.94 : 0.90,
            ),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(
                  alpha: theme.isLight ? 0.08 : 0.28,
                ),
                blurRadius: 14,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.compare_rounded,
                size: 15,
                color: theme.accent,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  '拉开时光对比',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.captionLightStyle.copyWith(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: theme.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 3),
              Icon(
                Icons.chevron_right_rounded,
                size: 15,
                color: theme.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFrontPhotoPageView(
    Size screenSize,
    double devicePixelRatio,
    bool reduceMotion,
    List<LibraryPhotoEntry> entries,
    PhotoItem currentPhoto,
    AdaptivePhotoTheme theme,
  ) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTapUp: (details) => _handleSurfaceTapUp(details, currentPhoto),
      onDoubleTapDown: (details) => _doubleTapGlobalPos = details.globalPosition,
      onDoubleTap: () => _handleDoubleTap(
        null,
        _doubleTapGlobalPos ??
            _fallbackGlobalCenterForState(
              _gestureKeys[currentPhoto.id]?.currentState,
            ),
        currentPhoto,
      ),
      onLongPressStart: (details) =>
          _handleLongPressStart(details, currentPhoto),
      onLongPressMoveUpdate: _handleLongPressMove,
      onLongPressEnd: (_) => _handleLongPressEnd(),
      onLongPressCancel: _handleLongPressEnd,
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.horizontal) {
            if (notification is ScrollStartNotification) {
              _cancelScheduledPrecache();
              _stopLivePhotoPlayback(clearAutoPlayMark: true);
            } else if (notification is ScrollEndNotification) {
              _schedulePrecacheNeighbors(_currentIndex, immediate: true);
              _scheduleAutoPlayCurrentLivePhoto();
            }
          }
          return false;
        },
        child: ExtendedImageGesturePageView.builder(
          controller: _pageController,
          itemCount: entries.length,
          scrollDirection: Axis.horizontal,
          onPageChanged: (index) {
            _postcardHighlightScope.resetForScope();
            _pruneGestureKeysWindow(entries, index);
            final delta = index - _currentIndex;
            if (delta != 0) {
              _lastPageDirection = delta > 0 ? 1 : -1;
            }
            _cancelDoubleTapZoomAnimation();
            _doubleTapGlobalPos = null;
            _liveRetryAttemptedPhotoId = null;
            _stopLivePhotoPlayback(
              clearAutoPlayMark: true,
              pauseBeforeDispose: true,
              resetAnimatedImagePause: true,
            );
            _stopViewerVoiceSession();
            _isZoomedNotifier.value = false;
            _isHighZoomNotifier.value = false;
            _livePhotoContentRectNotifier.value = null;
            if (_isPullingDown || _isPullResetting || !_pullState.value.isZero) {
              _cancelPullReset();
              _isPullingDown = false;
              _isPullingDownNotifier.value = false;
              _pullState.value = _PullTransformState.zero;
            }
            if (!_isPopping &&
                widget.hiddenSourcePhotoIdNotifier?.value != null) {
              widget.hiddenSourcePhotoIdNotifier!.value = null;
            }
            _applyState(() {
              _currentIndex = index;
              if (_pinNoteModeActive) {
                _pinNoteModeActive = false;
              }
            });
            MediaReferenceGuard.viewed(entries[index].photo.assetPath);
            _syncZoomHandle(index);
            _syncCurrentVoicePlaying();
            _schedulePrecacheNeighbors(index);
            _scheduleAutoPlayCurrentLivePhoto();
            final coupleStore = widget.coupleSpaceStore;
            if (_coViewingEnabled &&
                coupleStore != null &&
                coupleStore.isPaired &&
                !coupleStore.isOutboundSyncBlocked &&
                index >= 0 &&
                index < entries.length) {
              final nextEntry = entries[index];
              if (_applyingRemoteCoViewPhotoId == nextEntry.photo.id) {
                _applyingRemoteCoViewPhotoId = null;
              } else if (_isEntryCoViewDeliverable(coupleStore, nextEntry)) {
                final existingCoState = coupleStore.coViewState;
                final bool isCurrentLeader =
                    existingCoState == null ||
                    !existingCoState.isFollowing ||
                    existingCoState.leaderDeviceId == coupleStore.myDeviceId;
                if (isCurrentLeader) {
                  unawaited(
                    coupleStore.broadcastCoViewState(
                      sessionId: existingCoState?.sessionId ?? _coViewSessionId,
                      activeAlbumId: nextEntry.album.albumId,
                      activePhotoId: nextEntry.photo.id,
                    ),
                  );
                }
              }
            }
          },
          itemBuilder: (context, index) {
            final photo = entries[index].photo;
            final thumbProvider = widget.thumbnailProviders[photo.id];
            final gestureKey = _gestureKeys.putIfAbsent(
              photo.id,
              () => GlobalKey<ExtendedImageGestureState>(),
            );

            final bool isSyncBlob =
                PhotoImageProviders.extractSyncBlobKey(photo.assetPath) != null;

            Widget buildExtendedImage(
              ImageProvider imageProvider, {
              int replayGen = 0,
              FilterQuality filterQuality = FilterQuality.medium,
              String syncBlobKey = '',
            }) {
              final bool blobPending =
                  isSyncBlob &&
                  PhotoImageProviders.resolveEffectivePath(
                    photo.assetPath,
                  ).startsWith(PhotoImageProviders.syncBlobScheme);
              return ExtendedImage(
                key: ValueKey<String>(
                  replayGen == 0 && syncBlobKey.isEmpty
                      ? 'viewer_img_${photo.id}'
                      : 'viewer_img_${photo.id}_${replayGen}_$syncBlobKey',
                ),
                extendedImageGestureKey: gestureKey,
                image: imageProvider,
                fit: BoxFit.contain,
                mode: ExtendedImageMode.gesture,
                enableSlideOutPage: false,
                gaplessPlayback: true,
                clearMemoryCacheWhenDispose: false,
                filterQuality: filterQuality,
                semanticLabel: '${photo.timeLabel}，${photo.caption}',
                // V11.5：跟随 `viewerDoubleTapZooms`（默认 true：落点 1.0x ↔ 2.5x 精准缩放）
                onDoubleTap: (state) => _handleDoubleTap(
                  state,
                  state.pointerDownPosition ??
                      _fallbackGlobalCenterForState(state),
                  photo,
                ),
                initGestureConfigHandler: (state) {
                  return GestureConfig(
                    minScale: 0.78,
                    maxScale: 3.0,
                    initialScale: 1.0,
                    speed: 1.0,
                    inertialSpeed: 100.0,
                    inPageView: true,
                    initialAlignment: InitialAlignment.center,
                    gestureDetailsIsChanged: (details) =>
                        _handleGestureDetailsChanged(photo.id, details),
                  );
                },
                loadStateChanged: (state) {
                  switch (state.extendedImageLoadState) {
                    case LoadState.loading:
                      if (thumbProvider != null && !blobPending) {
                        return Image(
                          image: thumbProvider,
                          fit: BoxFit.contain,
                          gaplessPlayback: true,
                          excludeFromSemantics: true,
                        );
                      }
                      return Center(
                        child: SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: theme.accent,
                          ),
                        ),
                      );
                    case LoadState.completed:
                      return null;
                    case LoadState.failed:
                      if (blobPending) {
                        return Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: theme.accent,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                '正在同步原图…',
                                style: AppTheme.captionLightStyle.copyWith(
                                  color: theme.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        );
                      }
                      return Center(
                        child: Text(
                          '照片暂时无法显示',
                          style: AppTheme.captionLightStyle.copyWith(
                            color: theme.textPrimary,
                          ),
                        ),
                      );
                  }
                },
              );
            }

            Widget buildImageForCurrentRevision(String syncBlobKey) {
              if (photo.isAnimatedImage) {
                return ListenableBuilder(
                  listenable: _motionControlListenable,
                  builder: (context, _) {
                    final activeIdx = _currentIndex.clamp(0, entries.length - 1);
                    final bool shouldAnimate = _shouldPlayAnimatedImage(
                      photo,
                      index: index,
                      activeIndex: activeIdx,
                      isPulling: _isPullingDownNotifier.value,
                      isZoomed: _isZoomedNotifier.value,
                      isRouteHiding: _isRouteHidingNotifier.value,
                      isAppResumed: _isAppResumedNotifier.value,
                      isPausedByUser: _motionState.value.isAnimatedImagePaused,
                      reduceMotion: reduceMotion,
                    );
                    final provider = shouldAnimate
                        ? PhotoImageProviders.fullScreen(
                            photo.assetPath,
                            logicalScreenWidth: screenSize.width,
                            devicePixelRatio: devicePixelRatio,
                          )
                        : PhotoImageProviders.stillFullScreen(
                            photo.assetPath,
                            logicalScreenWidth: screenSize.width,
                            devicePixelRatio: devicePixelRatio,
                          );
                    return buildExtendedImage(
                      provider,
                      replayGen: shouldAnimate ? _animatedImageReplayGen : 0,
                      syncBlobKey: syncBlobKey,
                    );
                  },
                );
              }
              final baseImage = RepaintBoundary(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _isHighZoomNotifier,
                  builder: (context, isHighZoom, _) {
                    final bool useSharpZoom =
                        isHighZoom && index == _currentIndex;
                    final ImageProvider provider = useSharpZoom
                        ? PhotoImageProviders.fullZoomable(
                            photo.assetPath,
                            logicalScreenWidth: screenSize.width,
                            devicePixelRatio: devicePixelRatio,
                          )
                        : PhotoImageProviders.fullScreen(
                            photo.assetPath,
                            logicalScreenWidth: screenSize.width,
                            devicePixelRatio: devicePixelRatio,
                          );
                    return buildExtendedImage(
                      provider,
                      filterQuality: useSharpZoom
                          ? FilterQuality.high
                          : FilterQuality.medium,
                      syncBlobKey: syncBlobKey,
                    );
                  },
                ),
              );
              if (photo.isLivePhoto && photo.hasLocalMotionVideo) {
                return Stack(
                  fit: StackFit.expand,
                  children: <Widget>[
                    baseImage,
                    ValueListenableBuilder<_MotionPlaybackState>(
                      valueListenable: _motionState,
                      builder: (context, motion, _) {
                        if (!motion.mountTexture ||
                            motion.textureId == null ||
                            motion.photoId != photo.id ||
                            index != _currentIndex) {
                          return const SizedBox.shrink();
                        }
                        final double aspect =
                            motion.videoAspectRatio ??
                            _resolvedAspects[photo.id] ??
                            PhotoZoomRoute.resolvePhotoAspect(photo);
                        return Positioned.fill(
                          child: _MotionTextureFadeOverlay(
                            key: ValueKey<int>(motion.textureId!),
                            textureId: motion.textureId!,
                            aspectRatio: aspect,
                            visible:
                                motion.isLivePlaying && motion.hasFirstFrame,
                            reduceMotion: reduceMotion,
                          ),
                        );
                      },
                    ),
                  ],
                );
              }
              return baseImage;
            }

            final Widget imageWidget = isSyncBlob
                ? ValueListenableBuilder<int>(
                    valueListenable: PhotoImageProviders.syncBlobRevision,
                    builder: (context, _, _) {
                      final String effectivePath =
                          PhotoImageProviders.resolveEffectivePath(
                            photo.assetPath,
                          );
                      final bool pendingBlob = effectivePath.startsWith(
                        PhotoImageProviders.syncBlobScheme,
                      );
                      final String stableBlobKey = pendingBlob
                          ? 'pending'
                          : effectivePath;
                      return AnimatedSwitcher(
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOutCubic,
                        child: KeyedSubtree(
                          key: ValueKey<String>(
                            'viewer_sync_blob_${photo.id}_$stableBlobKey',
                          ),
                          child: buildImageForCurrentRevision(stableBlobKey),
                        ),
                      );
                    },
                  )
                : buildImageForCurrentRevision('');

            if (reduceMotion) {
              return KeyedSubtree(
                key: ValueKey<String>(photo.id),
                child: imageWidget,
              );
            }

            return KeyedSubtree(
              key: ValueKey<String>(photo.id),
              child: ClipRect(
                child: AnimatedBuilder(
                animation: _pageController,
                builder: (context, child) {
                  final double page =
                      (_pageController.positions.length == 1 &&
                          _pageController.position.haveDimensions)
                      ? (_pageController.page ?? _currentIndex.toDouble())
                      : _currentIndex.toDouble();
                  final double delta = index - page;
                  if (delta >= 0.0 || delta <= -1.0) {
                    return child!;
                  }
                  final double lagDx = -delta * screenSize.width * 0.40;
                  final double scale = (1.0 + delta * 0.06).clamp(0.92, 1.0);
                  return Transform.translate(
                    offset: Offset(lagDx, 0),
                    child: Transform.scale(
                      scale: scale,
                      child: child,
                    ),
                  );
                },
                child: imageWidget,
              ),
            ),
            );
          },
        ),
      ),
    );
  }
}
