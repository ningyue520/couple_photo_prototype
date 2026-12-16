part of '../photo_viewer_page.dart';

extension _ViewerBackCues on _PhotoViewerPageState {
  CoViewState? _cueState() {
    final store = widget.coupleSpaceStore;
    final state = store?.coViewState;
    if (!mounted ||
        !_coViewingEnabled ||
        _isPopping ||
        !_isAppResumedNotifier.value ||
        _isRouteHidingNotifier.value ||
        store == null ||
        !store.isPaired ||
        state == null ||
        !state.isFollowing ||
        _liveEntries.isEmpty ||
        ModalRoute.isCurrentOf(context) == false) {
      return null;
    }
    final entry = _liveEntries[_currentIndex.clamp(0, _liveEntries.length - 1)];
    if (!_isEntryCoViewDeliverable(store, entry) ||
        entry.album.albumId != state.activeAlbumId ||
        !_matchesCoViewPhotoId(store, entry.photo.id, state.activePhotoId)) {
      return null;
    }
    return state;
  }

  void _cancelHeartWindow() {
    _heartWindow?.cancel();
    _heartWindow = null;
    _heartCount = 0;
    _heartPhoto = null;
  }

  void _clearReactions() {
    _cancelHeartWindow();
    _reaction.value = null;
  }

  bool get _canReact => !_isFlipped && !_isDraggingFlipDown &&
      !_isDraggingFlipUp && !_isPullingDown && !_isPopping &&
      !_pinNoteModeActive && _waitingSyncCoViewPhotoId == null;

  bool _queueHeart(PhotoItem photo, Offset? position, {bool localFeedback = true}) {
    final state = _cueState();
    if (state == null || !_canReact || _currentPhotoOrNull()?.id != photo.id) {
      return false;
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return false;
    final size = Size(_frontStageWidth, box.size.height);
    final rect = _estimatePhotoContentRect(size, photo);
    final visible = rect.intersect(Offset.zero & size);
    if (visible.isEmpty || !visible.isFinite) return false;
    final point = position ?? visible.center;
    if (!visible.contains(point)) return false;
    if (localFeedback) {
      widget.interactionStore.addHearts(photo.id);
      if (!AppMotion.reduceMotionOf(context)) {
        _sparkleController.burstHeartAt(box.localToGlobal(point),
            heartColor: _resolveViewerTheme(photo).roseInk, sparkleCount: 4);
      }
    }
    final normalized = CoViewState.screenToNormalized(
      localX: point.dx, localY: point.dy, contentLeft: rect.left,
      contentTop: rect.top, contentWidth: rect.width, contentHeight: rect.height,
    );
    if (_heartPhoto != state.activePhotoId) _cancelHeartWindow();
    _heartPhoto = state.activePhotoId;
    _heartAnchor = Offset(normalized.nx, normalized.ny);
    _heartCount++;
    _heartWindow ??= Timer(const Duration(milliseconds: 200), () {
      final count = _heartCount;
      final anchor = _heartAnchor;
      _cancelHeartWindow();
      final current = _cueState();
      if (current == null || !_canReact || current.sessionId != state.sessionId ||
          current.activeAlbumId != state.activeAlbumId ||
          current.activePhotoId != state.activePhotoId) {
        return;
      }
      unawaited(widget.coupleSpaceStore!.sendBackCue(CoViewBackCue.hearts(
        current.activePhotoId, deltaCount: count, x: anchor.dx, y: anchor.dy,
      )));
    });
    return true;
  }

  void _broadcastFlip(bool back) {
    final state = _cueState();
    final store = widget.coupleSpaceStore;
    if (state == null ||
        store == null ||
        state.leaderDeviceId != store.myDeviceId) {
      return;
    }
    unawaited(store.sendBackCue(CoViewBackCue.flip(state.activePhotoId, back)));
  }

  Iterable<ExchangeDiaryEntry> _sharedNotes(String id) sync* {
    final engine = widget.coupleSpaceStore!.mergeEngine;
    for (final e in engine.diaryEntriesForPhoto(id)) {
      if (e.hasVoiceNote &&
          e.voiceDurationMs <= VoiceNoteAttachment.maxDurationMs &&
          engine.diaryLayerById(e.entryId) == SpaceIsolationLayer.shared &&
          VoiceNoteAttachment.isValidFileName(e.voiceBlobHash)) {
        yield e;
      }
    }
  }

  String _voiceId(ExchangeDiaryEntry entry) =>
      SyncCryptoHelper.sha256Hex(entry.entryId);

  void _syncVoiceCue() {
    final state = _cueState();
    if (state == null) return;
    final pb = VoiceNoteService.instance.playbackStateNotifier.value;
    final file = pb.playingFileName;
    final note =
        file == null || pb.activeTargetKey?.startsWith('photo_') != true
        ? null
        : _sharedNotes(state.activePhotoId)
              .where((e) => e.voiceBlobHash == file)
              .firstOrNull;
    _sharedVoicePlaying.value = note == null ? null : pb.isPlaying;
    final store = widget.coupleSpaceStore!;
    if (state.leaderDeviceId != store.myDeviceId) return;
    final id = note == null ? null : _voiceId(note);
    if (id == _sentVoiceId && (id == null || _sentPlaying == pb.isPlaying)) {
      return;
    }
    final previous = _sentVoiceId;
    _sentVoiceId = id;
    _sentPlaying = pb.isPlaying;
    if (id == null && previous == null) return;
    unawaited(
      store.sendBackCue(
        CoViewBackCue.voice(
          state.activePhotoId,
          id ?? previous!,
          id == null
              ? 'stop'
              : pb.isPlaying
              ? 'play'
              : 'pause',
          pb.positionMs.clamp(0, 60000),
        ),
      ),
    );
  }

  void _clearPendingFlip() {
    _pendingFlipTimer?.cancel();
    _pendingFlipTimer = null;
    _pendingFlip = null;
  }

  bool _consumePendingFlip() {
    final cue = _pendingFlip;
    _clearPendingFlip();
    if (cue == null || cue.isBack == _isFlipped || _wideSpreadSnapshot) return false;
    final state = _cueState();
    if (state == null || state.sessionId != _cueSession ||
        state.activePhotoId != cue.photoId ||
        state.leaderDeviceId == widget.coupleSpaceStore?.myDeviceId) {
      return false;
    }
    _setFlippedState(cue.isBack!, remote: true);
    return true;
  }

  void _receiveBackCue(CoViewBackCue cue) {
    if (cue.signalId == _lastCueId) return;
    _lastCueId = cue.signalId;
    final state = _cueState();
    if (state == null ||
        cue.photoId != state.activePhotoId ||
        state.sessionId != _cueSession) {
      return;
    }
    if (cue.isReaction) {
      // Presentation only. The sender already recorded the local interaction.
      if (_canReact && _showOverlay) _reaction.value = cue;
      return;
    }
    final back = cue.isBack;
    if (back != null) {
      _clearPendingFlip();
      if (AppWindowSpec.of(context).useLeftNavRail || cue.remainingMs <= 0) return;
      if (_isDraggingFlipUp || _isDraggingFlipDown ||
          (_pointerInterruptedFlip && _trackingPointer != null)) {
        _pendingFlip = cue;
        _pendingFlipTimer = Timer(Duration(milliseconds: cue.remainingMs), _clearPendingFlip);
      } else if (back != _isFlipped) {
        _setFlippedState(back, remote: true);
      }
      return;
    }
    final note = _sharedNotes(cue.photoId)
        .where((e) => _voiceId(e) == cue.voiceId)
        .firstOrNull;
    if (note == null || cue.positionMs > note.voiceDurationMs) return;
    final service = VoiceNoteService.instance;
    if (cue.action == 'play') {
      if (service.recordStateNotifier.value.isRecording) return;
      _stopLivePhotoPlayback();
      _remoteVoiceFile = note.voiceBlobHash;
      _viewerVoiceSessionRequested = true;
      unawaited(
        service.play(
          VoiceNoteAttachment(
            voiceFileName: note.voiceBlobHash,
            durationMs: note.voiceDurationMs,
            waveformBars: note.waveformBars,
            recordedAtMs: note.createdAtMs,
          ),
          targetKey: 'photo_exchange_play_${note.entryId}',
          startPositionMs: cue.positionMs,
        ),
      );
    } else if (_remoteVoiceFile == note.voiceBlobHash) {
      final active = service.playbackStateNotifier.value.playingFileName;
      if (active != null && active != _remoteVoiceFile) return;
      if (cue.action == 'pause') {
        unawaited(service.pause());
      } else {
        _remoteVoiceFile = null;
        unawaited(service.stopPlayback());
      }
    }
  }

  bool _shouldMute(String file) {
    if (!_coViewMuted) return false;
    final state = _cueState();
    return state != null &&
        _sharedNotes(state.activePhotoId).any((e) => e.voiceBlobHash == file);
  }

  void _resetCueSession() {
    _clearReactions();
    _clearPendingFlip();
    final service = VoiceNoteService.instance;
    if (service.muteSharedVoice == _muteCallback) {
      service.muteSharedVoice = null;
      final file = service.playbackStateNotifier.value.playingFileName;
      if (file != null && _coViewMuted) {
        unawaited(service.muteCoViewVoice(file, false));
      }
    }
    _cueSession = null;
    _coViewMuted = false;
    _sentVoiceId = null;
    _lastCueId = null;
    _remoteVoiceFile = null;
    _sharedVoicePlaying.value = null;
  }

  void _toggleSharedVoice() {
    final state = _cueState();
    if (state == null ||
        state.leaderDeviceId != widget.coupleSpaceStore?.myDeviceId) {
      return;
    }
    final service = VoiceNoteService.instance;
    final pb = service.playbackStateNotifier.value;
    final note = _sharedNotes(state.activePhotoId)
        .where((e) => e.voiceBlobHash == pb.playingFileName)
        .firstOrNull;
    if (note == null || pb.activeTargetKey == null) return;
    if (pb.isPlaying) {
      unawaited(service.pause());
    } else {
      unawaited(
        service.play(
          VoiceNoteAttachment(
            voiceFileName: note.voiceBlobHash,
            durationMs: note.voiceDurationMs,
            waveformBars: note.waveformBars,
            recordedAtMs: note.createdAtMs,
          ),
          targetKey: pb.activeTargetKey!,
          startPositionMs: pb.positionMs,
        ),
      );
    }
  }

  Widget _voiceSyncBar(AdaptivePhotoTheme theme, {bool compact = false}) =>
      ValueListenableBuilder<bool?>(
        valueListenable: _sharedVoicePlaying,
        builder: (context, playing, _) => CoViewVoiceSyncBar(
          theme: theme,
          compact: compact,
          playing: playing == true,
          onPauseResume:
              !compact &&
                  playing != null &&
                  widget.coupleSpaceStore?.coViewState?.leaderDeviceId ==
                      widget.coupleSpaceStore?.myDeviceId
              ? _toggleSharedVoice
              : null,
          muted: _coViewMuted,
          onToggle: () {
            final service = VoiceNoteService.instance;
            final file = service.playbackStateNotifier.value.playingFileName;
            final wasMuted = file != null && _shouldMute(file);
            _applyState(() {
              _cueSession = widget.coupleSpaceStore?.coViewState?.sessionId;
              _coViewMuted = !_coViewMuted;
              service.muteSharedVoice = _coViewMuted ? _muteCallback : null;
            });
            if (file != null && (wasMuted || _shouldMute(file))) {
              unawaited(service.muteCoViewVoice(file, _coViewMuted));
            }
          },
        ),
      );
}
