part of '../photo_viewer_page.dart';

extension _PhotoViewerPart03 on _PhotoViewerPageState {

  Future<void> _togglePhotoFavorite(
    PhotoItem photo, {
    required AdaptivePhotoTheme theme,
    required DualHeartState currentState,
    String? albumId,
  }) async {
    if (_togglingFavoritePhotoIds.contains(photo.id)) return;
    _togglingFavoritePhotoIds.add(photo.id);
    try {
      final bool nextLiked = !currentState.includesMine;
      final bool willBecomeMutual = nextLiked && currentState.includesPartner;
      unawaited(
        HapticsService.instance.trigger(
          willBecomeMutual ? HapticCue.sparkleCharge : HapticCue.lightTap,
        ),
      );
      // 0 延迟同步落盘本地布尔收藏（单/双人态均立即生效）
      widget.interactionStore.setFavorite(photo.id, nextLiked);
      final coupleStore = widget.coupleSpaceStore;
      if (coupleStore != null &&
          coupleStore.isPaired &&
          coupleStore.isPhotoDeliverableToPartner(
            photoId: photo.id,
            albumId: albumId,
          )) {
        _applyState(() => _localFavoriteIntent[photo.id] = nextLiked);
        try {
          await coupleStore.toggleDualHeart(
            photoId: photo.id,
            liked: nextLiked,
          );
          if (mounted) {
            _applyState(() => _localFavoriteIntent.remove(photo.id));
            if (willBecomeMutual) {
              GlassToast.show(
                context,
                '达成金色双人挚爱 · 已开启防误删保护锁',
                theme: theme,
                icon: Icons.auto_awesome_rounded,
              );
            }
          }
        } catch (_) {
          if (mounted) {
            _applyState(() => _localFavoriteIntent.remove(photo.id));
          }
        }
      }
    } finally {
      _togglingFavoritePhotoIds.remove(photo.id);
    }
  }

  Widget _buildUnifiedFavoriteHeartButton({
    required PhotoItem photo,
    required AdaptivePhotoTheme theme,
    required CoupleSpaceStore? coupleStore,
    String? albumId,
  }) {
    return ListenableBuilder(
      listenable: _favoriteHeartListenable,
      builder: (context, _) {
        final effectiveState = _resolveEffectiveFavoriteState(
          photo,
          coupleStore,
          albumId: albumId,
        );
        return DualFavoriteHeartButton(
          key: const Key('viewer_dual_favorite_heart_btn'),
          theme: theme,
          stateOverride: effectiveState,
          showLabel: false,
          onToggle: () => unawaited(
            _togglePhotoFavorite(
              photo,
              theme: theme,
              currentState: effectiveState,
              albumId: albumId,
            ),
          ),
        );
      },
    );
  }

  void _submitWhisper(PhotoItem currentPhoto) {
    final text = _whisperController.text.trim();
    if (text.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    SoundService.instance.playSfx(AppSoundEffect.sparkle);
    final options = _authorOptions();
    final effectiveAuthor = _resolvedActiveAuthor(options);
    widget.interactionStore.addWhisper(
      photoId: currentPhoto.id,
      author: effectiveAuthor,
      text: text,
    );
    _whisperController.clear();
    FocusManager.instance.primaryFocus?.unfocus();
    final box = context.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && box.attached) {
      _sparkleController.burstAt(
        box.localToGlobal(Offset(box.size.width * 0.5, box.size.height * 0.65)),
        count: 18,
      );
    }
  }

  Future<void> _openClockAlbumForPhoto(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_openingClockAlbum || !mounted) return;
    _openingClockAlbum = true;
    try {
      V3HapticsBridge.trigger('light_tap');
      _stopLivePhotoPlayback(
        clearAutoPlayMark: true,
        resetAnimatedImagePause: true,
      );
      _stopViewerVoiceSession();
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          enableSwipeBack: false,
          builder: (_) => TabletClockAlbumPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            theme: theme,
            coupleSpaceStore: widget.coupleSpaceStore,
            initialPhotoId: entry.photo.id,
            openDockOnEnter: true,
          ),
        ),
      );
    } finally {
      _openingClockAlbum = false;
    }
  }

  Future<void> _openMoreActions(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_isMoreMenuOpen || _isPopping || !mounted) return;
    _postcardHighlightScope.clearFocus();
    V3HapticsBridge.trigger('light_tap');
    _applyState(() => _isMoreMenuOpen = true);
    try {
      final bool showTabletClockEntry = AppWindowSpec.of(context).useLeftNavRail;
      final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
      final Color photoPrimary = entry.photo.primaryAuraColor;
      final double fallbackPhotoLum = entry.photo.isLightTone != null
          ? (entry.photo.isLightTone!
                ? math.max(0.64, photoPrimary.computeLuminance())
                : math.min(0.32, photoPrimary.computeLuminance()))
          : photoPrimary.computeLuminance().clamp(0.18, 0.82);
      final LiquidGlassBackdropMetrics initialPhotoBackdrop =
          LiquidGlassBackdropMetrics(
            luminance: fallbackPhotoLum,
            contrastStdDev: _wideSpreadSnapshot ? 0.22 : 0.16,
            tintColor: photoPrimary,
          );
      final LiquidGlassBackdropMetrics? wideCanvasBackdrop = _wideSpreadSnapshot
          ? LiquidGlassBackdropMetrics(
              luminance: theme.surfacePrimary.computeLuminance(),
              contrastStdDev: 0.04,
              tintColor: theme.surfacePrimary,
            )
          : null;

      await showViewerMoreActionsMenu(
        context: context,
        theme: theme,
        anchorKey: _moreButtonKey,
        entry: entry,
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        ritualsStore: widget.ritualsStore,
        coupleSpaceStore: coupleStore,
        wideSpreadSnapshot: _wideSpreadSnapshot,
        showTabletClockEntry: showTabletClockEntry,
        pinNoteModeActive: _pinNoteModeActive,
        coViewingEnabled: _coViewingEnabled,
        canToggleCoView: coupleStore != null &&
            coupleStore.isPaired &&
            (_isEntryCoViewDeliverable(coupleStore, entry) ||
                _coViewingEnabled),
        initialPhotoBackdrop: initialPhotoBackdrop,
        wideCanvasBackdrop: wideCanvasBackdrop,
        onStopMediaAndVoice: () {
          _stopLivePhotoPlayback(
            clearAutoPlayMark: true,
            resetAnimatedImagePause: true,
          );
          _stopViewerVoiceSession();
        },
        onPrepareGuestShowcase: () {
          _stopLivePhotoPlayback(
            clearAutoPlayMark: true,
            resetAnimatedImagePause: true,
          );
          _stopViewerVoiceSession();
          if (_coViewingEnabled) _exitCoViewing(entry);
        },
        onTogglePinNoteMode: () {
          if (!mounted) return;
          HapticsService.instance.trigger(HapticCue.lightTap);
          _applyState(() {
            _pinNoteModeActive = !_pinNoteModeActive;
            if (_pinNoteModeActive && !_showOverlay) {
              _showOverlay = true;
            }
          });
        },
        onToggleCoViewing: () {
          if (!mounted) return;
          _toggleCoViewing(entry);
        },
        onOpenExifDarkroom: () {
          if (!mounted) return;
          unawaited(
            _openExifDarkroomSheet(
              entry,
              theme,
              isWideSpread: _wideSpreadSnapshot,
            ),
          );
        },
        onOpenClockAlbum: () {
          if (!mounted) return;
          unawaited(_openClockAlbumForPhoto(entry, theme));
        },
        onRequestEditPhoto: widget.onRequestEditPhoto,
        onRequestMovePhoto: widget.onRequestMovePhoto,
        onReconcileAfterMove: () {
          if (!mounted) return;
          _reconcileEntriesAfterMutation();
        },
        onMoveToVault: () => _movePhotoToVault(entry, theme),
        onSoftDelete: () => _softDeleteCurrentPhoto(entry, theme),
      );
    } finally {
      if (mounted && _isMoreMenuOpen) {
        _applyState(() => _isMoreMenuOpen = false);
      }
    }
  }

  Future<void> _movePhotoToVault(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_deletingPhoto || _isTrashBusy) return;
    _postcardHighlightScope.clearFocus();
    _stopLivePhotoPlayback(
      clearAutoPlayMark: true,
      resetAnimatedImagePause: true,
    );
    _stopViewerVoiceSession();
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore == null) {
      GlassToast.show(
        context,
        '当前环境暂未启用隐私暗室',
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    if (!vaultStore.isUnlocked) {
      V3HapticsBridge.trigger('light_tap');
      await Navigator.of(context).push<bool>(
        GalleryPageRoute<bool>(
          builder: (_) => VaultGatePage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            vaultStore: vaultStore,
            popOnUnlock: true,
          ),
        ),
      );
      if (!mounted || !vaultStore.isUnlocked) return;
    }
    if (_coViewingEnabled) {
      _exitCoViewing(entry);
    }
    _deletingPhoto = true;
    try {
      final result = await vaultStore.movePhotosToVaultDetailed(
        libraryStore: widget.libraryStore,
        interactionStore: widget.interactionStore,
        sourceAlbumId: entry.album.albumId,
        photoIds: <String>[entry.photo.id],
      );
      if (!mounted) return;
      if (result.isFailed) {
        final errorText =
            (result.errorCode != null && result.errorCode!.trim().isNotEmpty)
            ? DiagnosticLogService.describeStructuredError(result.errorCode)
            : (result.message.trim().isNotEmpty
                  ? result.message.trim()
                  : '移入隐私暗室失败，请稍后重试');
        GlassToast.show(
          context,
          errorText,
          theme: theme,
          icon: Icons.lock_outline_rounded,
        );
        return;
      }
      if (result.isCompleted && result.count == 0) {
        GlassToast.show(
          context,
          '仅支持将本机导入的照片移入隐私暗室',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      if (result.isInProgress) {
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '迁移尚在处理，将在重试或解锁后自动完成',
          theme: theme,
          icon: Icons.hourglass_top_rounded,
          duration: const Duration(milliseconds: 2400),
        );
      } else {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已移入隐私暗室',
          theme: theme,
          icon: Icons.lock_rounded,
        );
      }
      _reconcileEntriesAfterMutation();
    } on VaultException catch (error) {
      if (!mounted) return;
      GlassToast.show(
        context,
        error.code == 'busy'
            ? '暗室操作正在进行，请稍候'
            : DiagnosticLogService.describeStructuredError(error.code),
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      final last = vaultStore.lastTransferResult;
      final errorText =
          (last?.errorCode != null && last!.errorCode!.trim().isNotEmpty)
          ? DiagnosticLogService.describeStructuredError(last.errorCode)
          : (last != null && last.message.trim().isNotEmpty
                ? last.message.trim()
                : '移入隐私暗室未完成，原照片已完整保留');
      GlassToast.show(
        context,
        errorText,
        theme: theme,
        icon: Icons.lock_outline_rounded,
      );
    } finally {
      _deletingPhoto = false;
      if (mounted && _liveEntries.isEmpty && !_isPopping) {
        _reconcileEntriesAfterMutation();
      }
    }
  }

  String _describeTrashFailure(Object error, {required String fallback}) {
    if (error is AlbumDeletionException) {
      if (error.message != null && error.message!.trim().isNotEmpty) {
        return error.message!.trim();
      }
      final cause = error.cause;
      if (cause is String && cause.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause);
      }
      if (cause is StorageFreezeException &&
          cause.errorCode != null &&
          cause.errorCode!.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause.errorCode);
      }
      return error.displayMessage;
    }
    if (error is StorageFreezeException &&
        error.errorCode != null &&
        error.errorCode!.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(error.errorCode);
    }
    return fallback;
  }

  Future<void> _softDeleteCurrentPhoto(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    if (_deleteFlowBusy || _isTrashBusy || _deletingPhoto) return;
    _postcardHighlightScope.clearFocus();
    _deleteFlowBusy = true;
    try {
      final coupleStore = widget.coupleSpaceStore;
      if (coupleStore != null && coupleStore.isPaired) {
        final dualState = coupleStore.dualHeartStateOf(entry.photo.id);
        if (dualState == DualHeartState.mutual ||
            dualState == DualHeartState.partnerOnly) {
          final action = await showGalleryModalSheet<String>(
            context: context,
            theme: theme,
            presentation: GallerySheetPresentation.centeredDialog,
            title: dualState == DualHeartState.mutual
                ? '这是一张双人共同挚爱'
                : '伴侣点亮了这张照片',
            subtitle: '建议优先仅在你的视野中隐藏，不打扰对方的珍藏',
            builder: (sheetCtx) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SpringPressable(
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop('hide_mine');
                  },
                  borderRadius: 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: theme.controlActiveBg,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '仅在我这里隐藏（推荐）',
                      style: ThemeTypography.bodyStyle(
                        color: theme.controlActiveFg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SpringPressable(
                  onTap: () {
                    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                    Navigator.of(sheetCtx).pop('trash_both');
                  },
                  borderRadius: 14,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: theme.surfaceSecondary,
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '仍移入 30 天共同回收站',
                      style: ThemeTypography.bodyStyle(
                        color: theme.dangerColor,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
          if (!mounted || action == null) return;
          if (action == 'hide_mine') {
            if (_coViewingEnabled) {
              _exitCoViewing(entry);
            }
            await coupleStore.hidePhotoForMeOnly(
              photoId: entry.photo.id,
              hidden: true,
            );
            if (!mounted) return;
            GlassToast.show(
              context,
              '已仅在你的视野中隐藏，伴侣端完整保留',
              theme: theme,
              icon: Icons.visibility_off_outlined,
            );
            return;
          }
        }
      }
      if (_isTrashBusy || _deletingPhoto) return;
      if (_coViewingEnabled) {
        _exitCoViewing(entry);
      }
      _isTrashBusy = true;
      _deletingPhoto = true;
      _stopLivePhotoPlayback(
        clearAutoPlayMark: true,
        resetAnimatedImagePause: true,
      );
      _stopViewerVoiceSession();
      try {
        final batchId = await widget.libraryStore.softDeletePhotos(
          albumId: entry.album.albumId,
          photoIds: <String>[entry.photo.id],
        );
        if (!mounted) return;
        if (batchId == null) {
          GlassToast.show(
            context,
            '照片列表已变化，请稍后重试',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        V3HapticsBridge.trigger('glass_switch');
        _showTrashUndoBar(
          hostContext: context,
          theme: theme,
          message: '已移入 30 天回收站',
          batchId: batchId,
        );
        _reconcileEntriesAfterMutation();
      } catch (error) {
        if (!mounted) return;
        GlassToast.show(
          context,
          _describeTrashFailure(
            error,
            fallback: '移入回收站失败，原照片已保留，请重试',
          ),
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      } finally {
        _deletingPhoto = false;
        _isTrashBusy = false;
        if (mounted && _liveEntries.isEmpty && !_isPopping) {
          _reconcileEntriesAfterMutation();
        }
      }
    } finally {
      _deleteFlowBusy = false;
    }
  }

  void _showTrashUndoBar({
    required BuildContext hostContext,
    required AdaptivePhotoTheme theme,
    required String message,
    required String batchId,
  }) {
    if (!hostContext.mounted) return;
    var undoRunning = false;
    final store = widget.libraryStore;
    GlassToast.show(
      hostContext,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
      showProgressBar: true,
      onAction: () {
        if (undoRunning) return;
        undoRunning = true;
        V3HapticsBridge.trigger('light_tap');
        unawaited(() async {
          try {
            final restored = await store.restoreTrashBatch(batchId);
            if (restored > 0) {
              V3HapticsBridge.trigger('heart_bloom');
            }
          } catch (error) {
            if (hostContext.mounted) {
              GlassToast.show(
                hostContext,
                _describeTrashFailure(
                  error,
                  fallback: '撤销恢复失败，请稍后重试或前往回收站恢复',
                ),
                theme: theme,
                icon: Icons.error_outline_rounded,
                duration: const Duration(seconds: 4),
              );
            }
          } finally {
            undoRunning = false;
          }
        }());
      },
    );
  }
}
