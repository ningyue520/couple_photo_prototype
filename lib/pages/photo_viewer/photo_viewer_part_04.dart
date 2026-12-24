part of '../photo_viewer_page.dart';

extension _PhotoViewerPart04 on _PhotoViewerPageState {

  Widget _buildViewerMainStageStack(
    BuildContext context, {
    required Size screenSize,
    required AdaptivePhotoTheme theme,
    required CoupleSpaceStore? coupleStore,
    required bool isCouplePaired,
    required bool isWideSpread,
    required bool showSpreadSidePane,
    required bool reduceMotion,
    required bool baseOverlayVisible,
    required String indexText,
    required bool canCoViewCurrent,
    required bool isCompactPhoneLandscape,
    required bool showCoViewOverlay,
    required Widget viewerCardLayer,
    required LibraryPhotoEntry currentEntry,
    required PhotoItem currentPhoto,
    required List<LibraryPhotoEntry> entries,
    required int safeIdx,
  }) {
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        // 1. 照片主舞台（零重影转场协调 + 下拉跟手缩回 + 3D 翻面）
        ValueListenableBuilder<bool>(
          valueListenable:
              widget.hideViewerPhotoNotifier ?? _PhotoViewerPageState._neverHideFallback,
          builder: (context, hideMainPhoto, child) {
            return Visibility(
              visible: reduceMotion || !hideMainPhoto,
              maintainState: true,
              maintainAnimation: true,
              maintainSize: true,
              child: child!,
            );
          },
          child: ValueListenableBuilder<_PullTransformState>(
            valueListenable: _pullState,
            builder: (context, pull, child) {
              return Transform.translate(
                offset: pull.offset,
                child: Transform.scale(
                  scale: pull.scale,
                  child: child,
                ),
              );
            },
            child: viewerCardLayer,
          ),
        ),

        // 2. 双人同屏（Co-View）浮层：位于照片之上、顶/底栏之下；
        // 顶部 34dp 细条紧贴顶栏下方零撞车；平板对开态将 3 枚涟漪轻胶囊并入顶条同行，
        // 彻底废除所有硬编码 bottomInset 偏移，且显式消费轻点发涟漪绝不透传底层。
        if (widget.coViewOverlayBuilder != null)
          Positioned.fill(
            child: widget.coViewOverlayBuilder!(
              context,
              currentEntry,
              !_showOverlay || _isPopping,
            ),
          )
        else if (showCoViewOverlay)
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final mediaPad = MediaQuery.paddingOf(context);
                final double coViewKb =
                    MediaQuery.viewInsetsOf(context).bottom;
                final bool hideTopBarForCompactKb =
                    screenSize.height < 460.0 && coViewKb > 0.0;
                final double coViewTopInset = baseOverlayVisible
                    ? mediaPad.top + 54.0
                    : 0.0;
                return ValueListenableBuilder<Rect?>(
                  valueListenable: _livePhotoContentRectNotifier,
                  builder: (context, _, _) {
                    final rect = _estimatePhotoContentRect(
                      constraints.biggest,
                      currentPhoto,
                    );
                    return ValueListenableBuilder<String>(
                      valueListenable: _selectedCoViewBubbleNotifier,
                      builder: (context, selectedBubble, _) {
                        return CoupleCoViewOverlay(
                          key: const Key('viewer_couple_co_view_overlay'),
                          store: coupleStore!,
                          voiceBar: _voiceSyncBar(theme,compact:true),
                          theme: theme,
                          activeAlbumId: currentEntry.album.albumId,
                          activePhotoId: currentPhoto.id,
                          sessionId:
                              coupleStore.coViewState?.sessionId ??
                              _coViewSessionId,
                          contentRect: rect,
                          topInset: coViewTopInset,
                          showTopBar: !hideTopBarForCompactKb,
                          showBottomMicroDock: false,
                          inlineMicroDockInTopBar: showSpreadSidePane,
                          avoidTopPinBanner: _pinNoteModeActive,
                          onHeartAt: (position) => _queueHeart(currentPhoto, position),
                          onBeforeTapRipple: () {
                            if (_danmakuFocusNode.hasFocus) {
                              _danmakuFocusNode.unfocus();
                              return true;
                            }
                            return false;
                          },
                          onInlineMicroBubbleEmit: (label) => unawaited(
                            _emitCoViewDanmaku(
                              currentEntry,
                              label,
                              styleTag:
                                  label == CoViewDanmakuStage.heartToken
                                  ? 'heart'
                                  : CoViewDanmaku.defaultStyleTag,
                            ),
                          ),
                          selectedMicroBubble: selectedBubble,
                          onSelectedMicroBubbleChanged: (nextBubble) {
                            if (_selectedCoViewBubbleNotifier.value !=
                                nextBubble) {
                              _selectedCoViewBubbleNotifier.value =
                                  nextBubble;
                            }
                          },
                          onExitCoView: () =>
                              _exitCoViewing(currentEntry),
                        );
                      },
                    );
                  },
                );
              },
            ),
          ),

        // 3. 角落微光批注叠层（消灭右下悬空常驻「📌 贴批注」，收进右上角 `…` 轻菜单；
        // 激活态顶部单行轻提示并严格拦截点击不透传底层，贴完自动退回普通态；已有批注按原逻辑展示）
        if (widget.pinNotesOverlayBuilder != null &&
            (isWideSpread || !_isFlipped))
          Positioned.fill(
            child: widget.pinNotesOverlayBuilder!(
              context,
              currentEntry,
              !_showOverlay || _isPopping,
            ),
          )
        else if (coupleStore != null && (isWideSpread || !_isFlipped))
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final mediaPad = MediaQuery.paddingOf(context);
                final double pinTopHintInset = baseOverlayVisible
                    ? mediaPad.top + (showCoViewOverlay ? 96.0 : 54.0)
                    : mediaPad.top + 8.0;
                final double pinTopReserve = baseOverlayVisible
                    ? mediaPad.top + (showCoViewOverlay ? 98.0 : 58.0)
                    : mediaPad.top + 12.0;
                final double pinBottomReserve = baseOverlayVisible
                    ? mediaPad.bottom +
                          (showSpreadSidePane
                              ? (entries.length > 1 ? 76.0 : 28.0)
                              : (isCompactPhoneLandscape
                                    ? 68.0
                                    : (entries.length > 1
                                          ? 156.0
                                          : 112.0))) +
                          (showCoViewOverlay ? 52.0 : 0.0)
                    : mediaPad.bottom + 16.0;
                return ValueListenableBuilder<Rect?>(
                  valueListenable: _livePhotoContentRectNotifier,
                  builder: (context, _, _) {
                    final rect = _estimatePhotoContentRect(
                      constraints.biggest,
                      currentPhoto,
                    );
                    return PhotoPinNotesOverlay(
                      key: const Key('viewer_couple_pin_notes_overlay'),
                      store: coupleStore,
                      theme: theme,
                      photoId: currentPhoto.id,
                      contentRect: rect,
                      isChromeVisible: _showOverlay && !_isPopping,
                      requireExplicitPinMode: true,
                      showFloatingTogglePill: false,
                      pinModeActive: _pinNoteModeActive,
                      onPinModeChanged: (nextActive) {
                        if (mounted && _pinNoteModeActive != nextActive) {
                          _applyState(() => _pinNoteModeActive = nextActive);
                        }
                      },
                      topHintInset: pinTopHintInset,
                      topOverlayReserve: pinTopReserve,
                      bottomOverlayReserve: pinBottomReserve,
                    );
                  },
                );
              },
            ),
          ),

        if (showCoViewOverlay && canCoViewCurrent && widget.coViewOverlayBuilder == null)
          Positioned.fill(
            child: IgnorePointer(
              child: LayoutBuilder(
                builder: (context, constraints) => ValueListenableBuilder<Rect?>(
                  valueListenable: _livePhotoContentRectNotifier,
                  builder: (context, _, _) => CoViewPinAndHeartBurst(
                    key: ValueKey(('co_view_reaction', currentPhoto.id)),
                    cue: _reaction,
                    contentRect: _estimatePhotoContentRect(constraints.biggest, currentPhoto),
                    theme: theme,
                  ),
                ),
              ),
            ),
          ),

        // 4. 顶部严格单行透明栏（手机与平板统一将方向锁与配对同屏圆钮收入单行，切纯净模式即刻 unmount）
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: ListenableBuilder(
            listenable: _dragOrPullHideListenable,
            builder: (context, _) {
              final bool isPulling = _isPullingDownNotifier.value;
              final bool dragging =
                  _isDraggingFlipUp || _isDraggingFlipDown;
              final bool mountTopExtras =
                  !_isPopping &&
                  baseOverlayVisible &&
                  !dragging &&
                  (isWideSpread || !_isFlipped);
              final List<Widget> topTrailingExtras = <Widget>[
                if (mountTopExtras)
                  ViewerOrientationLockPill(
                    key: const Key('viewer_orientation_lock_pill'),
                    buttonKey: const Key('viewer_orientation_lock_btn'),
                    lockMode: _orientationLockMode,
                    theme: theme,
                    compactIconOnly: !isWideSpread,
                    embeddedInTopBar: isWideSpread,
                    onTap: () => unawaited(_toggleOrientationLock(theme)),
                  ),
                if (mountTopExtras &&
                    isCouplePaired &&
                    (canCoViewCurrent || _coViewingEnabled))
                  Semantics(
                    button: true,
                    selected: _coViewingEnabled,
                    excludeSemantics: true,
                    label: _coViewingEnabled ? '退出同屏一起看' : '开启同屏一起看',
                    child: Tooltip(
                      message: _coViewingEnabled ? '退出同屏' : '双人同屏',
                      child: SpringPressable(
                        key: const Key('viewer_toggle_coview_btn'),
                        onTap: () => _toggleCoViewing(currentEntry),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        hapticCue: 'light_tap',
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            child: AnimatedContainer(
                              duration: reduceMotion
                                  ? Duration.zero
                                  : AppMotion.quickSwitch,
                              curve: AppMotion.switchCurve,
                              width: 36,
                              height: 36,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: _coViewingEnabled
                                    ? theme.controlActiveBg
                                    : theme.glassFillElevated,
                                border: Border.all(
                                  color: _coViewingEnabled
                                      ? theme.controlActiveBg
                                      : theme.cardBorderColor,
                                  width: 0.65,
                                ),
                              ),
                              child: Icon(
                                _coViewingEnabled
                                    ? Icons.group_rounded
                                    : Icons.group_outlined,
                                size: 17,
                                color: _coViewingEnabled
                                    ? theme.controlActiveFg
                                    : theme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (isWideSpread &&
                    _spreadSidePaneCollapsed &&
                    !_isPopping)
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '展开明信片与 EXIF 侧栏',
                    child: SpringPressable(
                      key: const Key('viewer_spread_expand_btn'),
                      onTap: () {
                        HapticsService.instance.trigger(
                          HapticCue.lightTap,
                        );
                        _applyState(() => _spreadSidePaneCollapsed = false);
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
                            height: 36,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.glassFillElevated,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons
                                      .keyboard_double_arrow_left_rounded,
                                  size: 15,
                                  color: theme.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '侧栏',
                                  style: ThemeTypography.metaStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ];
              return ViewerTopOverlayBar(
                visible: baseOverlayVisible && !isPulling,
                isFlipped: !isWideSpread && _isFlipped,
                indexText: indexText,
                liveMode: mountTopExtras && currentPhoto.isLivePhoto &&
                        currentPhoto.hasLocalMotionVideo
                    ? ListenableBuilder(
                        listenable: _motionPrefs,
                        builder: (context, _) {
                          final loop = _motionPrefs.looping;
                          return Tooltip(
                            message: loop ? '切换为单次原声' : '切换为柔滑循环微动',
                            child: GestureDetector(
                              key: const Key('viewer_live_mode'),
                              behavior: HitTestBehavior.opaque,
                              onTap: () => _changeLiveMode(currentPhoto),
                              child: Container(
                                height: 36,
                                padding: const EdgeInsets.only(right: 9),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(loop ? Icons.repeat_rounded : Icons.motion_photos_on_rounded,
                                        color: theme.accent, size: 15),
                                    const SizedBox(width: 3),
                                    Text('LIVE', style: TextStyle(
                                      color: theme.textPrimary, fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    )),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      )
                    : null,
                theme: theme,
                onBackTap: _exitViewerWithCurrentRect,
                onDarkroomInfoTap: showSpreadSidePane
                    ? null
                    : () => unawaited(
                        _openExifDarkroomSheet(
                          currentEntry,
                          theme,
                          isWideSpread: isWideSpread,
                        ),
                      ),
                extraTrailingActions: topTrailingExtras,
                moreButtonKey: _moreButtonKey,
                isMoreMenuOpen: _isMoreMenuOpen,
                onMoreTap: () => _openMoreActions(currentEntry, theme),
              );
            },
          ),
        ),

        // 5. 正面底部统一流式 Column（物理 0 重叠）：
        // 极净单行同屏弹幕输入条 -> 时光对比胶囊 -> 36dp 胶片条 -> 单卡一体玻璃信息岛（软键盘弹出时局部平滑抬起不重建看图页）
        if (isWideSpread || !_isFlipped)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Builder(
              builder: (context) {
                final double kb = MediaQuery.viewInsetsOf(context).bottom;
                final double safeTopPad =
                    MediaQuery.paddingOf(context).top;
                return ListenableBuilder(
                  listenable: _bottomDanmakuListenable,
                  builder: (context, _) {
                    final bool isPulling = _isPullingDownNotifier.value;
                    final bool overlayVisible =
                        baseOverlayVisible &&
                        !isPulling &&
                        !_isDraggingFlipUp &&
                        !_isDraggingFlipDown;
                    final PhotoItem? pairedOrigin =
                        _resolvePublicPairedOrigin(currentPhoto);
                    final bool showDanmakuBar =
                        showCoViewOverlay &&
                        canCoViewCurrent &&
                        widget.coViewOverlayBuilder == null &&
                        isCouplePaired &&
                        overlayVisible;
                    final bool danmakuKeyboardOpen =
                        showDanmakuBar && kb > 0.0;
                    final bool hideLowerForKeyboard = danmakuKeyboardOpen;
                    final double topSafeReserve =
                        safeTopPad +
                        (screenSize.height < 460.0 ? 12.0 : 96.0);
                    const double estimatedInputBarHeight = 56.0;
                    final double maxBottom = math.max(
                      0.0,
                      screenSize.height -
                          topSafeReserve -
                          estimatedInputBarHeight,
                    );
                    final double targetBottom = danmakuKeyboardOpen
                        ? math.min(kb + 6.0, maxBottom)
                        : 0.0;

                    return AnimatedPadding(
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 140),
                      curve: Curves.easeOutCubic,
                      padding: EdgeInsets.only(bottom: targetBottom),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (showDanmakuBar)
                            KeyedSubtree(
                              key: _danmakuInputZoneKey,
                              child: Padding(
                                padding: EdgeInsets.fromLTRB(
                                  isCompactPhoneLandscape ? 14 : 16,
                                  0,
                                  isCompactPhoneLandscape ? 14 : 16,
                                  showSpreadSidePane &&
                                          entries.length <= 1
                                      ? math.max(
                                          MediaQuery.paddingOf(
                                            context,
                                          ).bottom,
                                          10.0,
                                        )
                                      : 6.0,
                                ),
                                child: ValueListenableBuilder<String>(
                                  valueListenable:
                                      _selectedCoViewBubbleNotifier,
                                  builder: (context, selectedBubble, _) {
                                    final Widget inputBar =
                                        CoViewDanmakuInputBar(
                                          theme: theme,
                                          controller: _danmakuController,
                                          focusNode: _danmakuFocusNode,
                                          quickLabels: CoupleCoViewOverlay
                                              .microReactionBubbles,
                                          selectedQuickLabel:
                                              selectedBubble,
                                          showQuickLabels:
                                              !showSpreadSidePane,
                                          enableBackdropBlur: false,
                                          onQuickLabelTap: (label) =>
                                              _handleCoViewQuickReactionTap(
                                                currentEntry,
                                                label,
                                              ),
                                          onSendDanmaku: (text) =>
                                              _emitCoViewDanmaku(
                                                currentEntry,
                                                text,
                                              ),
                                        );
                                    return showSpreadSidePane
                                        ? Center(
                                            child: ConstrainedBox(
                                              constraints:
                                                  const BoxConstraints(
                                                    maxWidth: 440.0,
                                                  ),
                                              child: inputBar,
                                            ),
                                          )
                                        : inputBar;
                                  },
                                ),
                              ),
                            ),
                          if (!hideLowerForKeyboard &&
                              pairedOrigin != null)
                            IgnorePointer(
                              ignoring: !overlayVisible,
                              child: AnimatedOpacity(
                                opacity: overlayVisible ? 1.0 : 0.0,
                                duration: reduceMotion
                                    ? Duration.zero
                                    : const Duration(milliseconds: 180),
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    0,
                                    16,
                                    6,
                                  ),
                                  child: _buildTimeCurtainPill(
                                    theme: theme,
                                    currentPhoto: currentPhoto,
                                    originPhoto: pairedOrigin,
                                  ),
                                ),
                              ),
                            ),
                          if (!hideLowerForKeyboard &&
                              entries.length > 1 &&
                              !isCompactPhoneLandscape)
                            KeyedSubtree(
                              key: _filmstripZoneKey,
                              child: Padding(
                                padding: EdgeInsets.only(
                                  bottom: showSpreadSidePane
                                      ? math.max(
                                          MediaQuery.paddingOf(
                                            context,
                                          ).bottom,
                                          8.0,
                                        )
                                      : 4.0,
                                ),
                                child: ViewerFilmstripScrubber(
                                  key: const Key(
                                    'viewer_filmstrip_scrubber',
                                  ),
                                  entries: entries,
                                  currentIndex: safeIdx,
                                  theme: theme,
                                  visible: overlayVisible,
                                  sharedThumbWidth: _sharedFilmstripThumbWidth,
                                  pageListenable: _pageController,
                                  pageReader: () {
                                    if (_pageController
                                                .positions
                                                .length ==
                                            1 &&
                                        _pageController
                                            .position
                                            .haveDimensions) {
                                      return _pageController.page ??
                                          safeIdx.toDouble();
                                    }
                                    return safeIdx.toDouble();
                                  },
                                  onSelectIndex:
                                      (targetIdx, {required immediate}) {
                                        _jumpToIndexFromFilmstrip(
                                          targetIdx,
                                          immediate: immediate,
                                        );
                                      },
                                  onScrubStateChanged: (scrubbing) {
                                    _isScrubbingFilmstrip = scrubbing;
                                    if (scrubbing) {
                                      _postcardHighlightScope.clearFocus();
                                      _stopLivePhotoPlayback();
                                      _stopViewerVoiceSession();
                                    }
                                  },
                                  onPointerTouchChanged: (touching) {
                                    _isTouchingFilmstrip = touching;
                                  },
                                ),
                              ),
                            ),
                          // 平板横屏右侧明信片侧板已展开或弹幕键盘弹出时，左侧隐藏底部信息岛。
                          if (!hideLowerForKeyboard &&
                              !showSpreadSidePane)
                            ListenableBuilder(
                              listenable: _bottomBarInteractionListenable,
                              builder: (context, _) {
                                final isVoicePlaying =
                                    _isCurrentVoicePlayingNotifier.value;
                                final photoVoice = widget.interactionStore
                                    .voiceNoteFor(currentPhoto.id);
                                final bottomWhispers = widget
                                    .interactionStore
                                    .whispersFor(currentPhoto);
                                return ViewerBottomOverlayBar(
                                  visible: overlayVisible,
                                  photo: currentPhoto,
                                  whisperCount: bottomWhispers.length,
                                  theme: theme,
                                  flipHintAnimation: _peekController,
                                  hasVoiceNote: photoVoice != null,
                                  isVoicePlaying:
                                      photoVoice != null &&
                                      isVoicePlaying,
                                  showFlipHint: !isWideSpread,
                                  compactLandscape:
                                      isCompactPhoneLandscape,
                                  trailingFavoriteSlot:
                                      _buildUnifiedFavoriteHeartButton(
                                        photo: currentPhoto,
                                        theme: theme,
                                        coupleStore: coupleStore,
                                        albumId:
                                            currentEntry.album.albumId,
                                      ),
                                  onInfoCardTap: () => unawaited(
                                    _openExifDarkroomSheet(
                                      currentEntry,
                                      theme,
                                      isWideSpread: isWideSpread,
                                    ),
                                  ),
                                  onVoiceTap: photoVoice == null
                                      ? null
                                      : () => _toggleCurrentPhotoVoice(
                                          currentPhoto,
                                        ),
                                  onFlipToBackTap: isWideSpread
                                      ? () => _applyState(
                                          () =>
                                              _spreadSidePaneCollapsed =
                                                  false,
                                        )
                                      : () => _snapFlipTo(true),
                                );
                              },
                            ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),

        // 6. 独立方向锁胶囊：仅保留给纯净态物理旋屏瞬间 2.5s 轻提示（展开态已全部收入顶栏单行）
        if ((isWideSpread || !_isFlipped) &&
            !_isPopping &&
            !_showOverlay &&
            _showPureRotationHint)
          Positioned(
            top: MediaQuery.paddingOf(context).top + 10.0,
            right: 12,
            child: RepaintBoundary(
              child: ListenableBuilder(
                listenable: _dragOrPullHideListenable,
                builder: (context, _) {
                  if (_isPullingDownNotifier.value ||
                      _isDraggingFlipUp ||
                      _isDraggingFlipDown) {
                    return const SizedBox.shrink();
                  }
                  return ViewerOrientationLockPill(
                    key: const Key('viewer_orientation_lock_pill'),
                    buttonKey: const Key('viewer_orientation_lock_btn'),
                    lockMode: _orientationLockMode,
                    theme: theme,
                    onTap: () => unawaited(_toggleOrientationLock(theme)),
                  );
                },
              ),
            ),
          ),

        // 7. 真·绝对纯净模式：静止态零黑圆点；仅实况/留声播放瞬间居中柔和指示
        if ((isWideSpread || !_isFlipped) &&
            !_showOverlay &&
            !_isPopping)
          Positioned(
            left: 0,
            right: 0,
            bottom:
                math.max(MediaQuery.paddingOf(context).bottom, 16.0) +
                12.0,
            child: Center(
              child: RepaintBoundary(
                child: ListenableBuilder(
                  listenable: _dragOrPullHideListenable,
                  builder: (context, _) {
                    if (_isPullingDownNotifier.value ||
                        _isDraggingFlipUp ||
                        _isDraggingFlipDown) {
                      return const SizedBox.shrink();
                    }
                    return ListenableBuilder(
                      listenable: _purePlaybackListenable,
                      builder: (context, _) {
                        final motion = _motionState.value;
                        final bool isLiveActive =
                            currentPhoto.isMotion &&
                            motion.isLivePlaying &&
                            motion.photoId == currentPhoto.id;
                        final bool isVoiceActive =
                            widget.interactionStore.hasVoiceNote(
                              currentPhoto.id,
                            ) &&
                            _isCurrentVoicePlayingNotifier.value;
                        return ViewerPurePlaybackIndicator(
                          theme: theme,
                          isLivePlaying: isLiveActive,
                          isVoicePlaying: isVoiceActive,
                          onStopVoiceTap: () {
                            V3HapticsBridge.trigger('light_tap');
                            unawaited(
                              _toggleCurrentPhotoVoice(currentPhoto),
                            );
                          },
                        );
                      },
                    );
                  },
                ),
              ),
            ),
          ),

        if (_coViewingEnabled &&
            isCouplePaired &&
            _waitingSyncCoViewPhotoId != null &&
            !_isPopping)
          _buildCoViewWaitingOverlay(
            theme: theme,
            currentEntry: currentEntry,
            coupleStore: coupleStore!,
          ),
      ],
    );
  }

  Widget _buildViewerBackPostcard({
    required LibraryPhotoEntry currentEntry,
    required PhotoItem currentPhoto,
    required AdaptivePhotoTheme theme,
    required CoupleSpaceStore? coupleStore,
    required bool isPhotoSharedWithPartner,
    required bool isWideSpread,
    required bool isTabletPortraitCard,
    required bool showSpreadSidePane,
    required bool reduceMotion,
    bool embeddedSpreadMode = false,
  }) {
    return RepaintBoundary(
      child: Builder(
        builder: (backCtx) {
          final double keyboardBottom = MediaQuery.viewInsetsOf(
            backCtx,
          ).bottom;
          // 始终保持固定不变的 MediaQuery -> Padding -> 卡片树拓扑，
          // 防止键盘拉起时根节点类型切换触发 TextField 销毁重建导致输入法秒关。
          final authorOptions = _authorOptions();
          final effectiveAuthor = _resolvedActiveAuthor(authorOptions);
          final bool isPostcardPanelVisible = embeddedSpreadMode
              ? (_spreadSideTab == _ViewerSpreadSideTab.postcard &&
                    showSpreadSidePane)
              : (_isFlipped &&
                    !_isDraggingFlipDown &&
                    !_isDraggingFlipUp);
          final Widget backCard =
              widget.customPostcardBackBuilder?.call(
                backCtx,
                currentEntry,
                embeddedSpreadMode,
              ) ??
              (isPhotoSharedWithPartner
                  ? _buildCoupleExchangePostcard(
                      coupleStore: coupleStore!,
                      theme: theme,
                      entry: currentEntry,
                      photo: currentPhoto,
                      embeddedSpreadMode: embeddedSpreadMode,
                      isPanelVisible: isPostcardPanelVisible,
                    )
                  : ListenableBuilder(
                      listenable: widget.interactionStore,
                      builder: (context, _) {
                        final whispers = widget.interactionStore
                            .whispersFor(currentPhoto);
                        final history = widget.interactionStore.archivedExchangeDiaryFor(currentPhoto.id);
                        return FloatingCrystalPostcard(
                          voiceSyncBar: _coViewingEnabled && !embeddedSpreadMode ? _voiceSyncBar(theme) : null,
                          header: widget.coupleSpaceStore == null ? null : ViewerDeliveryPostmarkCard(
                            library:widget.libraryStore, store:widget.coupleSpaceStore!,rituals:widget.ritualsStore,
                            photoId:currentPhoto.id, theme:theme, letterId:widget.deliveryLetterId),
                          photo: currentPhoto,
                          whispers: whispers,
                          activeAuthor: effectiveAuthor,
                          authorOptions: authorOptions,
                          theme: theme,
                          tilt: Offset.zero,
                          textController: _whisperController,
                          focusNode: _whisperFocusNode,
                          scrollController: _whisperScrollController,
                          disableListScroll:
                              !embeddedSpreadMode &&
                              _isDraggingFlipDown,
                          embeddedSpreadMode: embeddedSpreadMode,
                          isPanelVisible: isPostcardPanelVisible,
                          highlightScopeController:
                              _postcardHighlightScope,
                          onAuthorChanged: (author) {
                            V3HapticsBridge.trigger('glass_switch');
                            _applyState(() => _activeAuthor = author);
                          },
                          onSubmit: () => _submitWhisper(currentPhoto),
                          onFlipBack: () => _snapFlipTo(false),
                          onDarkroomInfoTap: embeddedSpreadMode
                              ? null
                              : () => unawaited(
                                  _openExifDarkroomSheet(
                                    currentEntry,
                                    theme,
                                    isWideSpread: isWideSpread,
                                  ),
                                ),
                          onExportPostcard: () =>
                              showPostcardExportSheet(
                                context,
                                entry: currentEntry,
                                libraryStore: widget.libraryStore,
                                interactionStore:
                                    widget.interactionStore,
                                coupleSpaceStore: coupleStore,
                                theme: theme,
                              ),
                          onOpenExchangeHistory: history.isEmpty || coupleStore == null
                              ? null
                              : () => showDialog<void>(
                                  context: context,
                                  builder: (ctx) => Dialog(
                                    child: SingleChildScrollView(
                                      child: CouplePostcardExchangePanel(
                                        historyOnly: true,
                                        archivedEntries: history,
                                        photoId: currentPhoto.id,
                                        store: coupleStore,
                                        theme: theme,
                                        useSimulatedPlaybackFallback: false,
                                        onPlayVoiceEntry: (entry) => _handlePlayCoupleExchangeVoiceEntry(entry: entry, theme: theme),
                                        onStopVoice: () => unawaited(VoiceNoteService.instance.stopPlayback()),
                                      ),
                                    ),
                                  ),
                                ),
                          voiceNote: widget.interactionStore
                              .voiceNoteFor(currentPhoto.id),
                          voiceTargetKey: _voiceTargetKeyFor(
                            currentPhoto.id,
                          ),
                          onVoiceNoteSaved: (saved) =>
                              _handleSavePhotoVoiceNote(
                                currentPhoto,
                                saved,
                              ),
                          onVoiceNoteDeleted: () =>
                              _handleDeletePhotoVoiceNote(currentPhoto),
                          cardContainerKey: _backCardKey,
                          topHandleZoneKey: _backTopHandleKey,
                          voiceBarZoneKey: _backVoiceZoneKey,
                          inputBarZoneKey: _backInputZoneKey,
                          resolveHighlights: (note) => widget
                              .interactionStore
                              .whisperHighlightsFor(
                                currentPhoto.id,
                                note,
                              ),
                          onUpdateHighlights: (note, highlights) =>
                              widget.interactionStore
                                  .updateWhisperHighlights(
                                    photoId: currentPhoto.id,
                                    note: note,
                                    highlights: highlights,
                                  ),
                        );
                      },
                    ));
          final Widget boundedBackCard =
              (!embeddedSpreadMode && isTabletPortraitCard)
              ? Center(
                  child: ConstrainedBox(
                    key: const Key(
                      'viewer_tablet_portrait_postcard_bounds',
                    ),
                    constraints: const BoxConstraints(maxWidth: 560.0),
                    child: backCard,
                  ),
                )
              : backCard;
          final Widget paddedCard = MediaQuery.removePadding(
            context: backCtx,
            removeBottom: keyboardBottom > 0,
            child: Padding(
              padding: EdgeInsets.only(bottom: keyboardBottom),
              child: boundedBackCard,
            ),
          );
          if (embeddedSpreadMode || reduceMotion) {
            return paddedCard;
          }
          return ValueListenableBuilder<Offset>(
            valueListenable: TiltSensorService.instance.tilt,
            child: paddedCard,
            builder: (context, tilt, child) {
              if (tilt == Offset.zero || !_isFlipped) {
                return child!;
              }
              final double rx = (tilt.dy * 0.028).clamp(-0.035, 0.035);
              final double ry = (-tilt.dx * 0.028).clamp(-0.035, 0.035);
              final matrix = Matrix4.identity()
                ..setEntry(3, 2, 0.0008)
                ..rotateX(rx)
                ..rotateY(ry);
              return Transform(
                alignment: Alignment.center,
                transform: matrix,
                child: child,
              );
            },
          );
        },
      ),
    );
  }


  Widget _buildViewerCardLayer({
    required bool reduceMotion,
    required bool isWideSpread,
    required Widget frontPhotoLayer,
    required LibraryPhotoEntry currentEntry,
    required PhotoItem currentPhoto,
    required AdaptivePhotoTheme theme,
    required CoupleSpaceStore? coupleStore,
    required bool isPhotoSharedWithPartner,
    required bool isTabletPortraitCard,
    required bool showSpreadSidePane,
  }) {
    // Keep the near edge inside the viewport throughout the rotation.
    final perspective = .17 / math.max(1.0, MediaQuery.sizeOf(context).longestSide);
    Widget? cachedBackCard;
    Widget buildBackCard() => _buildViewerBackPostcard(
      currentEntry: currentEntry,
      currentPhoto: currentPhoto,
      theme: theme,
      coupleStore: coupleStore,
      isPhotoSharedWithPartner: isPhotoSharedWithPartner,
      isWideSpread: isWideSpread,
      isTabletPortraitCard: isTabletPortraitCard,
      showSpreadSidePane: showSpreadSidePane,
      reduceMotion: reduceMotion,
    );
    return reduceMotion
      ? Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _ViewerFaceVisibility(
              visible: isWideSpread || !_isFlipped,
              child: KeyedSubtree(
                key: const ValueKey<String>('viewer_front_reduced'),
                child: frontPhotoLayer,
              ),
            ),
            if (!isWideSpread)
              _ViewerFaceVisibility(
                visible: _isFlipped,
                child: KeyedSubtree(
                  key: const ValueKey<String>('viewer_back_reduced'),
                  child: buildBackCard(),
                ),
              ),
          ],
        )
      : AnimatedBuilder(
          animation: _flipController,
          child: frontPhotoLayer,
          builder: (context, frontChild) {
            final rawV = isWideSpread ? 0.0 : _flipController.value;
            final v = rawV.clamp(0.0, 1.0);
            final angleX = -rawV * math.pi;
            final angleY = math.sin(v * math.pi) * 0.08;
            final scale = 1.0 - 0.10 * math.sin(math.pi * v);
            final showBack = !isWideSpread && rawV > 0.5;
    
            final matrix = Matrix4.identity()
              ..setEntry(3, 2, perspective)
              ..scaleByDouble(scale, scale, 1.0, 1.0)
              ..rotateX(angleX)
              ..rotateY(angleY);
    
            return Transform(
              key: const ValueKey('viewer_flip_transform'),
              transform: matrix,
              alignment: Alignment.center,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  _ViewerFaceVisibility(
                    visible: !showBack,
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        frontChild!,
                        if (v > 0.01 && v < 0.5)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment(
                                      -0.6,
                                      1.2 - v * 3.8,
                                    ),
                                    end: Alignment(
                                      0.6,
                                      0.4 - v * 3.8,
                                    ),
                                    colors: <Color>[
                                      Colors.transparent,
                                      Colors.white.withValues(
                                        alpha:
                                            0.24 *
                                            math.sin(v * math.pi),
                                      ),
                                      theme.accent.withValues(
                                        alpha:
                                            0.16 *
                                            math.sin(v * math.pi),
                                      ),
                                      Colors.transparent,
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (!isWideSpread)
                    _ViewerFaceVisibility(
                      visible: showBack,
                      child: AnimatedBuilder(
                        animation: _flipDragListenable,
                        child: cachedBackCard ??= Transform(
                          alignment: Alignment.center,
                          transform: Matrix4.rotationX(math.pi),
                          child: buildBackCard(),
                        ),
                        builder: (context, child) {
                          return IgnorePointer(
                            ignoring:
                                !_isFlipped ||
                                _isDraggingFlipUp ||
                                _isDraggingFlipDown ||
                                rawV < 0.96,
                            child: child,
                          );
                        },
                      ),
                    ),
                ],
              ),
            );
          },
        );
  }
}

class _ViewerFaceVisibility extends StatelessWidget {
  const _ViewerFaceVisibility({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => Offstage(
    offstage: !visible,
    child: TickerMode(
      enabled: visible,
      child: ExcludeSemantics(
        excluding: !visible,
        child: IgnorePointer(ignoring: !visible, child: child),
      ),
    ),
  );
}
