part of '../photo_viewer_page.dart';

extension _PhotoViewerPart05 on _PhotoViewerPageState {

  Widget _buildCoViewWaitingOverlay({
    required AdaptivePhotoTheme theme,
    required LibraryPhotoEntry currentEntry,
    required CoupleSpaceStore coupleStore,
  }) {
    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !_coViewSyncTimedOut,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Container(
              key: const Key('viewer_coview_syncing_hint'),
              padding: _coViewSyncTimedOut
                  ? const EdgeInsets.fromLTRB(16, 14, 16, 12)
                  : const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(
                  _coViewSyncTimedOut ? 20 : 999,
                ),
                color: theme.glassFillElevated,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: 0.7,
                ),
                boxShadow: theme.opticalCardShadows(compact: true),
              ),
              child: _coViewSyncTimedOut
                  ? ConstrainedBox(
                      constraints: const BoxConstraints(
                        maxWidth: 320,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.cloud_off_rounded,
                                size: 16,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  '照片传输较慢或伴侣已离线',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textPrimary,
                                    fontSize: 12.6,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.center,
                            children: <Widget>[
                              Semantics(
                                button: true,
                                excludeSemantics: true,
                                label: '重新同步伴侣照片',
                                child: SpringPressable(
                                  key: const Key(
                                    'viewer_coview_retry_sync_btn',
                                  ),
                                  onTap: () {
                                    if (coupleStore
                                        .isOutboundSyncBlocked) {
                                      return;
                                    }
                                    final waitingId =
                                        _waitingSyncCoViewPhotoId;
                                    if (waitingId == null) return;
                                    _startCoViewWaitingForPhoto(
                                      waitingId,
                                      forceRestart: true,
                                    );
                                    unawaited(
                                      coupleStore
                                          .syncNow()
                                          .catchError(
                                            (Object _) =>
                                                const CoupleSyncRunSummary(
                                                  executed: false,
                                                ),
                                          ),
                                    );
                                    final latestCoState =
                                        coupleStore.coViewState;
                                    if (latestCoState != null &&
                                        latestCoState.isFollowing &&
                                        latestCoState
                                                .leaderDeviceId !=
                                            coupleStore
                                                .myDeviceId) {
                                      _followRemoteCoViewTarget(
                                        latestCoState,
                                        coupleStore,
                                      );
                                    }
                                  },
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(
                                          minHeight: 40,
                                        ),
                                    child: Container(
                                      alignment: Alignment.center,
                                      padding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 8,
                                          ),
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(
                                              999,
                                            ),
                                        color:
                                            theme.controlActiveBg,
                                      ),
                                      child: Text(
                                        '重新同步',
                                        style:
                                            ThemeTypography.metaStyle(
                                              color: theme
                                                  .controlActiveFg,
                                              fontSize: 12.2,
                                              fontWeight:
                                                  FontWeight.w600,
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                excludeSemantics: true,
                                label: '退出同屏继续自主浏览',
                                child: SpringPressable(
                                  key: const Key(
                                    'viewer_coview_continue_solo_btn',
                                  ),
                                  onTap: () => _exitCoViewing(
                                    currentEntry,
                                  ),
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(
                                          minHeight: 40,
                                        ),
                                    child: Container(
                                      alignment: Alignment.center,
                                      padding:
                                          const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 8,
                                          ),
                                      decoration: BoxDecoration(
                                        borderRadius:
                                            BorderRadius.circular(
                                              999,
                                            ),
                                        color:
                                            theme.surfaceSecondary,
                                        border: Border.all(
                                          color:
                                              theme.cardBorderColor,
                                          width: 0.7,
                                        ),
                                      ),
                                      child: Text(
                                        '继续自主浏览',
                                        style:
                                            ThemeTypography.metaStyle(
                                              color:
                                                  theme.textPrimary,
                                              fontSize: 12.2,
                                              fontWeight:
                                                  FontWeight.w500,
                                            ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    )
                  : Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: theme.accent,
                          ),
                        ),
                        const SizedBox(width: 9),
                        Text(
                          '正在同步 Ta 正在看的照片…',
                          style: ThemeTypography.metaStyle(
                            color: theme.textPrimary,
                            fontSize: 12.2,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildViewerRootShell({
    required AdaptivePhotoTheme theme,
    required Size screenSize,
    required int safeIdx,
    required List<LibraryPhotoEntry> entries,
    required Widget mainStageStack,
    required bool isWideSpread,
    required bool showSpreadSidePane,
    required bool reduceMotion,
    required double spreadRightWidth,
    required bool mountSpreadSideContent,
    required LibraryPhotoEntry currentEntry,
    required PhotoItem currentPhoto,
    required CoupleSpaceStore? coupleStore,
    required bool isPhotoSharedWithPartner,
    required bool isTabletPortraitCard,
  }) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        statusBarBrightness: theme.isLight
            ? Brightness.light
            : Brightness.dark,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          // 自适应流光背景（独立底层隔离 + 随滑图插值 + 局部下拉淡出，零前景整页重建）
          Positioned.fill(
            child: RepaintBoundary(
              child: ValueListenableBuilder<_PullTransformState>(
                valueListenable: _pullState,
                builder: (context, pull, bgChild) {
                  final double pullFade = pull.offset.dy <= 0.5
                      ? 1.0
                      : (1.0 - pull.offset.dy / (screenSize.height * 0.45))
                          .clamp(0.0, 1.0);
                  return FadeTransition(
                    opacity: AlwaysStoppedAnimation<double>(pullFade),
                    child: bgChild,
                  );
                },
                child: AnimatedBuilder(
                  animation: _pageController,
                  builder: (context, _) {
                    final double livePage =
                        (_pageController.positions.length == 1 &&
                            _pageController.position.haveDimensions)
                        ? (_pageController.page ?? safeIdx.toDouble())
                        : safeIdx.toDouble();
                    final int firstIdx =
                        livePage.floor().clamp(0, entries.length - 1);
                    final int nextIdx =
                        livePage.ceil().clamp(0, entries.length - 1);
                    final double frac =
                        (livePage - firstIdx).clamp(0.0, 1.0);
                    final AdaptivePhotoTheme liveBgTheme =
                        firstIdx == nextIdx
                        ? _resolveViewerTheme(entries[firstIdx].photo)
                        : AdaptivePhotoTheme.lerp(
                            _resolveViewerTheme(entries[firstIdx].photo),
                            _resolveViewerTheme(entries[nextIdx].photo),
                            frac,
                          );
                    final bool isActivelyPaging =
                        (livePage - livePage.round()).abs() > 0.002 ||
                        _isScrubbingFilmstrip;
                    // 翻页/滑条期间停跑全屏 GLSL，改用零开销原生渐变底确保 120Hz 零掉帧；
                    // 静止态保留质感流光且彻底停用 30Hz 陀螺仪重绘（tiltListenable: null）。
                    if (isActivelyPaging) {
                      return DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              liveBgTheme.canvasBase,
                              liveBgTheme.surfaceSecondary,
                            ],
                          ),
                        ),
                      );
                    }
                    return SilkShaderCanvas(
                      theme: liveBgTheme,
                      animate: false,
                      tiltListenable: null,
                      tyndallIntensity: _isFlipped ? 0.56 : 0.42,
                    );
                  },
                ),
              ),
            ),
          ),

        Listener(
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUpOrCancel,
          onPointerCancel: _onPointerUpOrCancel,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            resizeToAvoidBottomInset: false,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                // 恒定单槽位 Row 拓扑：横竖屏或折叠屏展开/合盖切换时，
                // mainStageStack 永不卸载重挂，彻底避免 ExtendedPageController 多客户端异常与丢页码。
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(child: mainStageStack),
                    if (isWideSpread)
                      TweenAnimationBuilder<double>(
                        tween: Tween<double>(
                          begin: showSpreadSidePane ? 1.0 : 0.0,
                          end: showSpreadSidePane ? 1.0 : 0.0,
                        ),
                        duration: reduceMotion
                            ? Duration.zero
                            : (showSpreadSidePane
                                  ? const Duration(milliseconds: 240)
                                  : const Duration(milliseconds: 210)),
                        curve: Curves.easeOutCubic,
                        builder: (context, widthFactor, sideChild) {
                          if (widthFactor <= 0.01) {
                            return const SizedBox.shrink();
                          }
                          return ClipRect(
                            child: Align(
                              alignment: Alignment.centerLeft,
                              widthFactor: widthFactor,
                              child: sideChild,
                            ),
                          );
                        },
                        child: SizedBox(
                          key: _wideSpreadBackKey,
                          width: spreadRightWidth,
                          child: mountSpreadSideContent
                              ? _buildWideSpreadSidePanel(
                                  theme: theme,
                                  entry: currentEntry,
                                  postcardChild: _buildViewerBackPostcard(
                                    currentEntry: currentEntry,
                                    currentPhoto: currentPhoto,
                                    theme: theme,
                                    coupleStore: coupleStore,
                                    isPhotoSharedWithPartner: isPhotoSharedWithPartner,
                                    isWideSpread: isWideSpread,
                                    isTabletPortraitCard: isTabletPortraitCard,
                                    showSpreadSidePane: showSpreadSidePane,
                                    reduceMotion: reduceMotion,
                                    embeddedSpreadMode: true,
                                  ),
                                )
                              : DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: theme.surfacePrimary,
                                    border: Border(
                                      left: BorderSide(
                                        color: theme.cardBorderColor,
                                        width: theme.cardBorderWidth,
                                      ),
                                    ),
                                  ),
                                ),
                        ),
                      ),
                    if (isWideSpread)
                      const SizedBox.shrink(
                        key: Key('viewer_wide_spread_layout'),
                      ),
                  ],
                ),
                Positioned.fill(
                  child: SparkleBurstOverlay(
                    controller: _sparkleController,
                  ),
                ),
              ],
            ),
          ),
        ),
        ],
      ),
    );
  }

  Future<bool> _emitCoViewDanmaku(
    LibraryPhotoEntry entry,
    String text, {
    String styleTag = CoViewDanmaku.defaultStyleTag,
  }) async {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null ||
        !coupleStore.isPaired ||
        !_isEntryCoViewDeliverable(coupleStore, entry)) {
      return false;
    }
    if (styleTag == 'heart' && text == CoViewDanmakuStage.heartToken &&
        _queueHeart(entry.photo, null)) {
      return true;
    }
    return coupleStore.emitCoViewDanmaku(
      text: text,
      photoId: entry.photo.id,
      albumId: entry.album.albumId,
      styleTag: styleTag,
    );
  }

  void _handleCoViewQuickReactionTap(LibraryPhotoEntry entry, String label) {
    if (_selectedCoViewBubbleNotifier.value != label) {
      _selectedCoViewBubbleNotifier.value = label;
    }
    unawaited(
      _emitCoViewDanmaku(
        entry,
        label,
        styleTag: label == CoViewDanmakuStage.heartToken
            ? 'heart'
            : CoViewDanmaku.defaultStyleTag,
      ),
    );
  }

  void _exitCoViewing(LibraryPhotoEntry entry) {
    if (_danmakuFocusNode.hasFocus) {
      _danmakuFocusNode.unfocus();
    }
    _clearCoViewWaitingState(updateState: false);
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore != null &&
        coupleStore.isPaired &&
        !coupleStore.isOutboundSyncBlocked) {
      final CoViewState? existingState = coupleStore.coViewState;
      final bool isFollowerOfPartnerSession =
          existingState != null &&
          existingState.isFollowing &&
          existingState.leaderDeviceId.trim().isNotEmpty &&
          existingState.leaderDeviceId != coupleStore.myDeviceId;
      if (isFollowerOfPartnerSession) {
        unawaited(coupleStore.leaveCoViewAsFollower());
      } else {
        unawaited(
          coupleStore.broadcastCoViewState(
            sessionId: existingState?.sessionId ?? _coViewSessionId,
            activeAlbumId: entry.album.albumId,
            activePhotoId: entry.photo.id,
            isFollowing: false,
          ),
        );
      }
    }
    if (mounted) {
      _applyState(() {
        _resetCueSession();
        _coViewingEnabled = false;
        _waitingSyncCoViewPhotoId = null;
        _coViewSyncTimedOut = false;
      });
    }
  }

  void _toggleCoViewing(LibraryPhotoEntry entry) {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) return;
    if (coupleStore.isOutboundSyncBlocked) {
      if (mounted) {
        GlassToast.show(
          context,
          coupleStore.isCurrentDeviceRevoked
              ? '此设备的同步授权已被移除，暂无法发起双人同屏'
              : '设备授权状态尚未确认，暂无法发起双人同屏',
          theme: _resolveViewerTheme(entry.photo),
          icon: Icons.block_rounded,
        );
      }
      return;
    }
    HapticsService.instance.trigger(HapticCue.lightTap);
    final next = !_coViewingEnabled;
    if (!next) {
      _exitCoViewing(entry);
      return;
    }

    // 第 5 刀：若检测到伴侣已有活跃同屏，默认以 Follower 加入并自动跨相册定位到对方当前照片，绝不无条件抢占 Leader！
    final CoViewState? existing = coupleStore.coViewState;
    final bool partnerHasActiveSession =
        existing != null &&
        existing.isFollowing &&
        existing.activePhotoId.trim().isNotEmpty &&
        existing.leaderDeviceId.trim().isNotEmpty &&
        existing.leaderDeviceId != coupleStore.myDeviceId;

    if (!partnerHasActiveSession &&
        !_isEntryCoViewDeliverable(coupleStore, entry)) {
      if (mounted) {
        GlassToast.show(
          context,
          '私享、暗室或已隐藏照片暂不支持双人同屏',
          theme: _resolveViewerTheme(entry.photo),
          icon: Icons.lock_outline_rounded,
        );
      }
      return;
    }

    _applyState(() {
      _coViewingEnabled = true;
      if (!_showOverlay) {
        _showOverlay = true;
      }
    });

    if (partnerHasActiveSession) {
      _followRemoteCoViewTarget(existing, coupleStore);
      // P1-6: Follower 加入伴侣同屏会话时主动回发参与信号，让 Leader 端实时显示「2 人同屏」。
      unawaited(coupleStore.joinCoViewAsFollower(existing));
      return;
    }

    unawaited(
      coupleStore.broadcastCoViewState(
        sessionId: existing?.sessionId ?? _coViewSessionId,
        activeAlbumId: entry.album.albumId,
        activePhotoId: entry.photo.id,
        isFollowing: true,
      ),
    );
  }

  String _exchangeVoiceRecordTargetKey(String photoId) =>
      'photo_exchange_rec_$photoId';

  Future<void> _handleToggleCoupleExchangeVoiceRecord({
    required CoupleSpaceStore coupleStore,
    required AdaptivePhotoTheme theme,
    required PhotoItem photo,
    String? albumId,
  }) async {
    if (_exchangeVoiceBusy) return;
    _exchangeVoiceBusy = true;
    final ownerGeneration = _exchangeVoiceOwnerGeneration;
    try {
      final service = VoiceNoteService.instance;
      final recKey = _exchangeVoiceRecordTargetKey(photo.id);
      final recState = service.recordStateNotifier.value;
      final myName = coupleStore.space.me?.displayName.trim().isNotEmpty == true
          ? coupleStore.space.me!.displayName.trim()
          : widget.libraryStore.soloDisplayName();

      if (recState.isRecording && recState.activeTargetKey == recKey) {
        final stopRes = await service.stopRecording(authorLabel: myName);
        if (!mounted) return;
        if (!stopRes.ok || stopRes.note == null) {
          final message = switch (stopRes.errorCode) {
            'too_short' => '留声不足 1 秒，请多说一句再保存',
            'unsupported' => '当前环境暂不支持离线留声录制',
            _ => '留声保存未完成，请重试',
          };
          GlassToast.show(
            context,
            message,
            theme: theme,
            icon: Icons.mic_off_outlined,
          );
          return;
        }
        final savedNote = stopRes.note!;
        _handleSavePhotoVoiceNote(photo, savedNote);
        final resolvedAlbumId = (albumId ?? '').trim();
        String? savedOpId;
        // P1-1: 优先走 CoupleLibraryBridge.attachVoiceNoteAndSync 统一完成加密上传/离线补传队列与交换日记写入。
        if (coupleStore.onAttachVoiceNoteAndSync != null &&
            resolvedAlbumId.isNotEmpty) {
          await coupleStore.onAttachVoiceNoteAndSync!(
            albumId: resolvedAlbumId,
            photoId: photo.id,
            voiceFileName: savedNote.voiceFileName,
            durationMs: savedNote.durationMs,
            waveformBars: savedNote.waveformBars,
            recordedAtMs: savedNote.recordedAtMs,
            authorLabel: savedNote.authorLabel,
          );
        } else {
          final diaryRes = await coupleStore.appendExchangeDiary(
            photoId: photo.id,
            albumId: albumId,
            text: '',
            voiceBlobHash: savedNote.voiceFileName,
            voiceDurationMs: savedNote.durationMs,
            waveformBars: savedNote.waveformBars,
          );
          savedOpId = diaryRes.opId;
        }
        if (!mounted) return;
        final String voiceNotice = resolveExchangeDiarySaveNotice(
          store: coupleStore,
          photoId: photo.id,
          albumId: albumId,
          opId: savedOpId,
          isVoice: true,
          voiceUploadPending:
              coupleStore.onIsVoiceUploadPending?.call(
                savedNote.voiceFileName,
              ) ??
              true,
        );
        GlassToast.show(
          context,
          voiceNotice,
          theme: theme,
          icon: Icons.graphic_eq_rounded,
        );
        return;
      }

      if (recState.isRecording) {
        await service.cancelRecording();
      }
      if (!mounted || ownerGeneration != _exchangeVoiceOwnerGeneration) return;
      if (_motionState.value.isLivePlaying) {
        _stopLivePhotoPlayback();
      }
      var granted = await service.checkPermission();
      if (!granted) {
        if (!mounted || ownerGeneration != _exchangeVoiceOwnerGeneration) return;
        granted = await service.requestPermission();
      }
      if (!mounted || ownerGeneration != _exchangeVoiceOwnerGeneration) return;
      if (!granted) {
        GlassToast.show(
          context,
          '请先授予麦克风权限后再录制语音留声',
          theme: theme,
          icon: Icons.mic_off_outlined,
        );
        return;
      }
      final startRes = await service.startRecording(
        targetKey: recKey,
        authorLabel: myName,
        isCurrent: () =>
            mounted && ownerGeneration == _exchangeVoiceOwnerGeneration,
      );
      if (!mounted || ownerGeneration != _exchangeVoiceOwnerGeneration) return;
      if (!startRes.ok) {
        final msg = startRes.errorCode == 'unsupported'
            ? '当前环境暂不支持离线留声录制'
            : '无法启动麦克风录音，请稍后重试';
        GlassToast.show(
          context,
          msg,
          theme: theme,
          icon: Icons.mic_off_outlined,
        );
        return;
      }
      GlassToast.show(
        context,
        '开始录音 · 再次点击停止按钮保存并同步',
        theme: theme,
        icon: Icons.mic_rounded,
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '语音留声操作未完成，请稍后重试',
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _exchangeVoiceBusy = false;
    }
  }

  Future<bool> _handlePlayCoupleExchangeVoiceEntry({
    required ExchangeDiaryEntry entry,
    required AdaptivePhotoTheme theme,
  }) async {
    final service = VoiceNoteService.instance;
    final fileName = entry.voiceBlobHash.trim();
    if (!VoiceNoteAttachment.isValidFileName(fileName)) {
      if (mounted) {
        GlassToast.show(
          context,
          '这段远端留声音频暂未落盘，稍后同步完成即可聆听',
          theme: theme,
          icon: Icons.graphic_eq_rounded,
        );
      }
      return false;
    }

    if (_motionState.value.isLivePlaying) {
      _stopLivePhotoPlayback();
    }
    final targetKey = 'photo_exchange_play_${entry.entryId}';
    // P1-1: 播放远端交换日记语音前，若本地尚未落盘则先触发桥接层下载并解密远端语音 Blob。
    final existingLocalBytes = await service.readVoiceFileBytes(fileName);
    if (!mounted) return false;
    if ((existingLocalBytes == null || existingLocalBytes.isEmpty) &&
        widget.coupleSpaceStore?.onEnsureSyncedVoiceNoteLocal != null) {
      final cipherSha = entry.voiceCipherSha256.trim();
      final bool fetchedLocal =
          await widget.coupleSpaceStore!.onEnsureSyncedVoiceNoteLocal!(
            voiceFileName: fileName,
            voiceCipherSha256: cipherSha.isNotEmpty ? cipherSha : null,
          );
      if (!mounted) return false;
      if (!fetchedLocal) {
        GlassToast.show(
          context,
          '这段远端留声音频暂未同步到本地，请确认双方已连线后重试',
          theme: theme,
          icon: Icons.volume_off_outlined,
        );
        return false;
      }
    }
    final attachment = VoiceNoteAttachment(
      voiceFileName: fileName,
      durationMs: entry.voiceDurationMs,
      waveformBars: VoiceNoteAttachment.normalizeWaveform(entry.waveformBars),
      recordedAtMs: entry.createdAtMs,
    );
    _viewerVoiceSessionRequested = true;
    final int baselineOutcomeSeq = service.lastPlaybackOutcome?.sequence ?? 0;
    final started = await service.play(attachment, targetKey: targetKey);
    if (!started) {
      if (mounted) {
        GlassToast.show(
          context,
          '这段远端留声音频暂未同步到本地，请确认双方已连线后重试',
          theme: theme,
          icon: Icons.volume_off_outlined,
        );
      }
      return false;
    }

    final prevCompleter = _activeExchangeVoiceCompleter;
    if (prevCompleter != null && !prevCompleter.isCompleted) {
      prevCompleter.complete(false);
    }
    final completer = Completer<bool>();
    _activeExchangeVoiceCompleter = completer;

    int maxObservedPositionMs = 0;
    int effectiveDurationMs = math.max(0, entry.voiceDurationMs);
    bool listenedQualified = false;
    bool terminatedWithError = false;
    Timer? guardTimer;

    int currentThresholdMs() =>
        computeExchangeVoiceListenedThresholdMs(effectiveDurationMs);

    void completeOnce(bool qualified) {
      if (!completer.isCompleted) {
        completer.complete(qualified);
      }
    }

    bool matchesThisSessionOutcome(VoicePlaybackOutcome? outcome) {
      if (outcome == null || outcome.sequence <= baselineOutcomeSeq) {
        return false;
      }
      final String? outcomeTarget = outcome.activeTargetKey?.trim();
      if (outcomeTarget != null &&
          outcomeTarget.isNotEmpty &&
          outcomeTarget != targetKey) {
        return false;
      }
      final String? outcomeFile = outcome.voiceFileName?.trim();
      if (outcomeFile != null &&
          outcomeFile.isNotEmpty &&
          outcomeFile != fileName) {
        return false;
      }
      return true;
    }

    void consumeOutcomeIfMatched() {
      if (completer.isCompleted) return;
      final outcome = service.lastPlaybackOutcomeNotifier.value;
      if (!matchesThisSessionOutcome(outcome)) return;
      final VoicePlaybackOutcome matched = outcome!;
      if (matched.durationMs > 0) {
        effectiveDurationMs = matched.durationMs;
      }
      if (matched.positionMs > maxObservedPositionMs) {
        maxObservedPositionMs = matched.positionMs;
      }
      switch (matched.kind) {
        case VoicePlaybackTerminalKind.error:
          terminatedWithError = true;
          listenedQualified = false;
          if (mounted) {
            GlassToast.show(
              context,
              '语音播放异常，请稍后重试',
              theme: theme,
              icon: Icons.volume_off_outlined,
            );
          }
          completeOnce(false);
          break;
        case VoicePlaybackTerminalKind.completed:
          if (!terminatedWithError &&
              (matched.errorCode == null || matched.errorCode!.isEmpty)) {
            listenedQualified = true;
          }
          completeOnce(!terminatedWithError && listenedQualified);
          break;
        case VoicePlaybackTerminalKind.stopped:
          if (!terminatedWithError &&
              maxObservedPositionMs >= currentThresholdMs()) {
            listenedQualified = true;
          }
          completeOnce(!terminatedWithError && listenedQualified);
          break;
        case VoicePlaybackTerminalKind.none:
          break;
      }
    }

    void onPlaybackUpdate() {
      if (completer.isCompleted) return;
      consumeOutcomeIfMatched();
      if (completer.isCompleted) return;

      final pb = service.playbackStateNotifier.value;
      final bool isSameSession =
          pb.activeTargetKey == targetKey && pb.playingFileName == fileName;
      if (isSameSession) {
        if (pb.durationMs > 0) {
          effectiveDurationMs = pb.durationMs;
        }
        if (pb.positionMs > maxObservedPositionMs) {
          maxObservedPositionMs = pb.positionMs;
        }
        if (!terminatedWithError &&
            maxObservedPositionMs >= currentThresholdMs()) {
          listenedQualified = true;
        }
      }
      if (!mounted || (!pb.isPlaying && !_coViewingEnabled) || !isSameSession) {
        completeOnce(!terminatedWithError && listenedQualified);
      }
    }

    service.lastPlaybackOutcomeNotifier.addListener(consumeOutcomeIfMatched);
    service.playbackStateNotifier.addListener(onPlaybackUpdate);
    final timeoutMs = math.max(2500, entry.voiceDurationMs + 2500);
    guardTimer = Timer(Duration(milliseconds: timeoutMs), () {
      completeOnce(!terminatedWithError && listenedQualified);
    });
    onPlaybackUpdate();
    try {
      return await completer.future;
    } finally {
      guardTimer.cancel();
      service.lastPlaybackOutcomeNotifier.removeListener(
        consumeOutcomeIfMatched,
      );
      service.playbackStateNotifier.removeListener(onPlaybackUpdate);
      if (identical(_activeExchangeVoiceCompleter, completer)) {
        _activeExchangeVoiceCompleter = null;
      }
      _syncCurrentVoicePlaying();
    }
  }
}
