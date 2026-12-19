part of '../home_shell_page.dart';

extension _HomeSelection on _HomeShellPageState {
  Future<void> _openPhotoEntriesViewer(
    List<LibraryPhotoEntry> entries,
    int index, {
    required Rect? Function(String photoId)? resolveRect,
    ImageProvider? initialProvider,
    bool initialCoViewing = false,
    bool initialPhotoBack = false,
  }) async {
    if (entries.isEmpty || index < 0 || index >= entries.length) return;
    _collapseTransientHomeOverlays();
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final int currentGridColumns = _gridColumnsNotifier.value;
    final tier = currentGridColumns <= 2
        ? PhotoDecodeTier.editorialCard
        : PhotoDecodeTier.microGrid;

    final initial = entries[index].photo;
    final double cellLogicalWidth =
        screenWidth / (currentGridColumns > 0 ? currentGridColumns : 1);
    final ImageProvider resolvedInitialProvider =
        initialProvider ??
        PhotoImageProviders.stillForTier(
          initial.assetPath,
          tier: tier,
          logicalScreenWidth: cellLogicalWidth,
          devicePixelRatio: dpr,
          isAnimated: initial.isAnimatedImage,
          sha256: initial.sha256,
        );
    final thumbProviders = _LazyPhotoThumbProviderMap(
      entries: entries,
      seedPhotoId: initial.id,
      seedProvider: resolvedInitialProvider,
      resolveFallback: (photo) => PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: tier,
        logicalScreenWidth: cellLogicalWidth,
        devicePixelRatio: dpr,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      ),
    );

    final handle = PhotoZoomHandle(
      initialPhoto: initial,
      initialProvider: resolvedInitialProvider,
      sourceRadius: 10.0,
    );

    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final double spreadRightWidth = screenWidth >= 1024.0
        ? 372.0
        : (screenWidth * 0.40).clamp(320.0, 368.0);
    final EdgeInsets targetStageInsets = windowSpec.useLeftNavRail
        ? EdgeInsets.only(right: spreadRightWidth)
        : EdgeInsets.zero;

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      PhotoZoomRoute(
        handle: handle,
        resolveSourceRect: resolveRect ?? (_) => null,
        hiddenPhotoIdNotifier: _hiddenSourcePhotoId,
        targetStageInsets: targetStageInsets,
        pageBuilder: (routeCtx, routeAnimation, hideViewerPhotoNotifier) {
          return PhotoViewerPage(
            entries: entries,
            initialIndex: index,
            interactionStore: widget.interactionStore,
            libraryStore: widget.libraryStore,
            thumbnailProviders: thumbProviders,
            ritualsStore: _effectiveRitualsStore,
            coupleSpaceStore: _activeCoupleSpaceStore,
            coupleLibraryBridge: widget.coupleLibraryBridge,
            initialCoViewing: initialCoViewing,
            initialPhotoBack: initialPhotoBack,
            zoomHandle: handle,
            hideViewerPhotoNotifier: hideViewerPhotoNotifier,
            hiddenSourcePhotoIdNotifier: _hiddenSourcePhotoId,
            onRequestEditPhoto: (ctx, entry) {
              return showEditPhotoMetaDialog(
                ctx,
                libraryStore: widget.libraryStore,
                entry: entry,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: _effectiveThemeId(widget.libraryStore),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
              );
            },
            onRequestMovePhoto: (ctx, entry) async {
              final targetId = await showMovePhotosSheet(
                ctx,
                libraryStore: widget.libraryStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: _effectiveThemeId(widget.libraryStore),
                  photo: entry.photo,
                  ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
                ),
                excludeAlbumId: entry.album.albumId,
              );
              if (targetId != null) {
                widget.libraryStore.movePhotos(
                  fromAlbumId: entry.album.albumId,
                  toAlbumId: targetId,
                  photoIds: <String>[entry.photo.id],
                );
              }
            },
          );
        },
      ),
    );
  }

  Future<void> _moveSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final targetAlbumId = await showMovePhotosSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
    if (targetAlbumId == null || !mounted) return;

    final groupedByFrom = <String, List<String>>{};
    for (final entry in allEntries) {
      if (_selectedCompositeKeys.contains(_compositeKey(entry)) &&
          entry.album.albumId != targetAlbumId) {
        groupedByFrom
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(entry.photo.id);
      }
    }
    for (final kv in groupedByFrom.entries) {
      widget.libraryStore.movePhotos(
        fromAlbumId: kv.key,
        toAlbumId: targetAlbumId,
        photoIds: kv.value,
      );
    }
    _applyState(() {
      _selectedCompositeKeys.clear();
      _isTimelineSelecting = false;
    });
    V3HapticsBridge.trigger('heart_bloom');
  }

  Future<void> _batchEditSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty) return;
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.isEmpty) return;

    final result = await showBatchEditPhotosMetaDialog(
      context,
      theme: theme,
      selectedCount: selectedEntries.length,
      initialDateLabel: selectedEntries.first.photo.dateLabel,
    );
    if (result == null || !mounted) return;
    if (result.location == null && result.dateLabel == null) {
      GlassToast.show(
        context,
        '未填写地点或日期，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    final groupedByAlbum = <String, List<String>>{};
    for (final entry in selectedEntries) {
      groupedByAlbum
          .putIfAbsent(entry.album.albumId, () => <String>[])
          .add(entry.photo.id);
    }
    final updated = widget.libraryStore.batchUpdatePhotosMeta(
      albumPhotoIds: groupedByAlbum,
      location: result.location,
      dateLabel: result.dateLabel,
    );
    if (updated <= 0) {
      GlassToast.show(
        context,
        '未修改任何字段，已保留当前选区',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    _applyState(() {
      _selectedCompositeKeys.clear();
      _isTimelineSelecting = false;
    });
    V3HapticsBridge.trigger('glass_switch');
    GlassToast.show(
      context,
      '已更新 $updated 张照片信息',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
  }

  Future<void> _collageSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.length < 2 || selectedEntries.length > 6) return;
    V3HapticsBridge.trigger('light_tap');
    await openEditorialCollageStudioPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialEntries: selectedEntries,
    );
  }

  Future<void> _compareSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    final selectedEntries = allEntries
        .where((e) => _selectedCompositeKeys.contains(_compositeKey(e)))
        .toList(growable: false);
    if (selectedEntries.length != 2) return;
    final entryA = selectedEntries[0];
    final entryB = selectedEntries[1];
    final sharedAlbumId = entryA.album.albumId == entryB.album.albumId
        ? entryA.album.albumId
        : null;

    String? eliminatedBatchId;
    String? eliminatedCompositeKey;

    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => PhotoComparePage(
          photoA: entryA.photo,
          photoB: entryB.photo,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          albumId: sharedAlbumId,
          onEliminate: (target) async {
            final ownerAlbumId = target.id == entryA.photo.id
                ? entryA.album.albumId
                : entryB.album.albumId;
            final batchId = await widget.libraryStore.softDeletePhotos(
              albumId: ownerAlbumId,
              photoIds: <String>[target.id],
            );
            if (batchId == null) {
              throw const AlbumDeletionException(
                committed: false,
                cause: 'soft_delete_failed',
              );
            }
            eliminatedBatchId = batchId;
            eliminatedCompositeKey = '$ownerAlbumId::${target.id}';
          },
        ),
      ),
    );

    if (!mounted || eliminatedBatchId == null) return;
    _applyState(() {
      if (eliminatedCompositeKey != null) {
        _selectedCompositeKeys.remove(eliminatedCompositeKey);
      }
    });
    _showSoftDeleteUndoSnackBar(
      message: '已将淘汰照片移入最近删除（保留 30 天）',
      batchId: eliminatedBatchId!,
      theme: theme,
    );
  }

  Future<void> _moveSelectedTimelinePhotosToVault(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_selectedCompositeKeys.isEmpty || _isVaultBusy) return;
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
    _isVaultBusy = true;
    try {
      if (!vaultStore.isInitialized || !vaultStore.isUnlocked) {
        await _openVaultEntry(theme, popOnUnlock: true);
        if (!mounted || !vaultStore.isUnlocked) return;
      }

      final groupedByFrom = <String, List<String>>{};
      var localCount = 0;
      for (final entry in allEntries) {
        if (_selectedCompositeKeys.contains(_compositeKey(entry))) {
          if (entry.photo.isLocalFile) {
            localCount++;
            groupedByFrom
                .putIfAbsent(entry.album.albumId, () => <String>[])
                .add(entry.photo.id);
          }
        }
      }
      if (localCount == 0) {
        GlassToast.show(
          context,
          '内置示例照片不支持移入暗室，请选择已导入的照片',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      var completedTotal = 0;
      var hasInProgress = false;
      final processedKeys = <String>{};
      String? failedMessage;

      try {
        for (final kv in groupedByFrom.entries) {
          final result = await vaultStore.movePhotosToVaultDetailed(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            sourceAlbumId: kv.key,
            photoIds: kv.value,
          );
          if (result.isCompleted) {
            completedTotal += result.count;
            for (final pid in kv.value) {
              processedKeys.add('${kv.key}::$pid');
            }
          } else if (result.isInProgress) {
            hasInProgress = true;
            for (final pid in kv.value) {
              processedKeys.add('${kv.key}::$pid');
            }
          } else if (result.isFailed) {
            final msg = result.message.trim();
            failedMessage = msg.isNotEmpty
                ? msg
                : DiagnosticLogService.describeStructuredError(result.errorCode);
            break;
          }
        }
      } on VaultException catch (error) {
        failedMessage = error.code == 'busy'
            ? '暗室操作正在进行，请稍候'
            : DiagnosticLogService.describeStructuredError(error.code);
      } catch (_) {
        failedMessage = '移入隐私暗室失败，请稍后重试';
      }

      if (!mounted) return;
      if (processedKeys.isNotEmpty) {
        _applyState(() {
          _selectedCompositeKeys.removeAll(processedKeys);
          if (failedMessage == null || _selectedCompositeKeys.isEmpty) {
            _selectedCompositeKeys.clear();
            _isTimelineSelecting = false;
          }
        });
      }

      if (hasInProgress) {
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          failedMessage != null
              ? '部分迁移尚在处理，原文件清理或后续收尾将自动继续（$failedMessage）'
              : '迁移尚在处理，原文件清理或后续收尾将自动继续',
          theme: theme,
          icon: Icons.schedule_rounded,
        );
        return;
      }

      if (failedMessage != null) {
        GlassToast.show(
          context,
          completedTotal > 0
              ? '已移入 $completedTotal 张，其余移入失败：$failedMessage'
              : failedMessage,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
        return;
      }

      if (completedTotal > 0) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已移入隐私暗室（共 $completedTotal 张）',
          theme: theme,
          icon: Icons.lock_rounded,
        );
      }
    } finally {
      _isVaultBusy = false;
    }
  }

  Future<void> _deleteSelectedTimelinePhotos(
    List<LibraryPhotoEntry> allEntries,
    AdaptivePhotoTheme theme,
  ) async {
    if (_trashMutationBusy || _selectedCompositeKeys.isEmpty) return;

    final groupedByFrom = <String, List<String>>{};
    var totalSelected = 0;
    for (final entry in allEntries) {
      if (_selectedCompositeKeys.contains(_compositeKey(entry))) {
        groupedByFrom
            .putIfAbsent(entry.album.albumId, () => <String>[])
            .add(entry.photo.id);
        totalSelected++;
      }
    }
    if (groupedByFrom.isEmpty) return;

    _trashMutationBusy = true;
    try {
      final batchId = await widget.libraryStore.softDeletePhotoBatch(
        groupedByFrom,
      );
      if (!mounted) return;
      if (batchId != null) {
        _applyState(() {
          _selectedCompositeKeys.clear();
          _isTimelineSelecting = false;
        });
        V3HapticsBridge.trigger('light_tap');
        _showSoftDeleteUndoSnackBar(
          message: '已将 $totalSelected 张照片移入最近删除（保留 30 天）',
          batchId: batchId,
          theme: theme,
        );
      }
    } catch (error) {
      if (mounted) {
        final reason = _describeTrashFailure(
          error,
          fallback: '移入最近删除失败，所选照片已保留，请重试',
        );
        GlassToast.show(
          context,
          reason,
          theme: theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _trashMutationBusy = false;
    }
  }

  void _handleSelectHomeTab(HomeTab tab) {
    if (_activeTab == tab) {
      _collapseTransientHomeOverlays();
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    _dockDimmed.value = false;
    _collapseTransientHomeOverlays();
    _applyState(() {
      _activeTab = tab;
      if (tab != HomeTab.timeline) {
        _isTimelineSelecting = false;
        _selectedCompositeKeys.clear();
      }
    });
    if (tab == HomeTab.albums) {
      _scheduleDueCapsuleAutoReveal(
        delay: const Duration(milliseconds: 300),
      );
    }
  }

  Future<void> _handlePresenceCoViewTap(AdaptivePhotoTheme theme) async {
    if (!mounted || _openingCoViewFromPresence || _openingPhotoViewer) return;
    _openingCoViewFromPresence = true;
    try {
      _collapseTransientHomeOverlays();
      final coupleStore = _activeCoupleSpaceStore;
      final coView = coupleStore?.coViewState;
      if (coView != null &&
          coView.isFollowing &&
          coView.activePhotoId.isNotEmpty &&
          coView.leaderDeviceId != coupleStore?.myDeviceId) {
        await _joinPartnerCoView(coView, theme);
        return;
      }
      final preferredAlbumId = _resolvePreferredImportAlbumId();
      final preferredAlbum = preferredAlbumId == null
          ? null
          : widget.libraryStore.albumById(preferredAlbumId);
      if (preferredAlbum != null && preferredAlbum.photos.isNotEmpty) {
        await _openPhotoById(
          preferredAlbum.photos.first.id,
          theme,
          initialCoViewing: true,
          preferredAlbumId: preferredAlbum.albumId,
        );
        return;
      }
      final all = widget.libraryStore.allPhotoEntries();
      if (all.isNotEmpty) {
        _openingPhotoViewer = true;
        try {
          await _openPhotoEntriesViewer(
            all,
            0,
            resolveRect: null,
            initialCoViewing: true,
          );
        } finally {
          _openingPhotoViewer = false;
        }
        return;
      }
      await _openCoupleSpaceHub(theme);
    } finally {
      _openingCoViewFromPresence = false;
    }
  }

  /// 在「照片 / 拾光」Tab 活跃且伴侣发起同屏共看邀请时，于顶部浮现轻量可点击同屏邀请胶囊；
  /// 在「相册」Tab 时不渲染，避免与 `CouplePresenceBouncyPill` 形成双层重影或重复 Key。
  Widget _buildNonAlbumCoViewInviteOverlay(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec windowSpec,
    required bool useLeftRail,
  }) {
    if (_activeTab != HomeTab.timeline && _activeTab != HomeTab.moments) {
      return const SizedBox.shrink();
    }
    final EdgeInsets mediaPad = MediaQuery.paddingOf(context);
    final double topOffset =
        mediaPad.top + (windowSpec.isCompactHeight ? 6.0 : 10.0);
    final double leftOffset = (useLeftRail ? 0.0 : mediaPad.left) + 16.0;
    final double rightOffset = mediaPad.right + 16.0;
    final pack = theme.pack;
    final Color surfaceBg = theme.glassFillElevated;
    final Color primaryFg = theme.textPrimary;
    final Color ctaBg = theme.controlActiveBg;
    final Color ctaFg = theme.controlActiveFg;
    final Color dotColor = theme.successColor;
    final Color borderColor = theme.cardBorderColor;
    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : theme.opticalCardShadows(compact: true);

    return Positioned(
      top: topOffset,
      left: leftOffset,
      right: rightOffset,
      child: AnimatedBuilder(
        animation: _coViewCoupleListenable,
        builder: (context, _) {
          final coupleStore = _activeCoupleSpaceStore;
          final coView = coupleStore?.coViewState;
          final bool hasPartnerCoViewInvite =
              coupleStore != null &&
              coupleStore.isPaired &&
              coView != null &&
              coView.isFollowing &&
              coView.activePhotoId.isNotEmpty &&
              coView.leaderDeviceId != coupleStore.myDeviceId;
          final bool canRenderCoViewInvite =
              TopDynamicStatusCoordinator.canShowCoViewInvite(
                toastVisible: GlassToast.isVisibleNotifier.value,
                importVisible:
                    BackgroundImportCoordinator.instance.state.isVisible,
                hasInvite: hasPartnerCoViewInvite,
              );
          if (!canRenderCoViewInvite || coupleStore == null || coView == null) {
            return const SizedBox.shrink();
          }
          final String rawPartner =
              coupleStore.space.partner?.displayName.trim() ?? '';
          final String partnerName = rawPartner.isNotEmpty ? rawPartner : 'Ta';
          String? albumTitle;
          if (coView.activeAlbumId.isNotEmpty) {
            final localTitle = widget.libraryStore
                .albumById(coView.activeAlbumId)
                ?.title
                .trim();
            if (localTitle != null && localTitle.isNotEmpty) {
              albumTitle = localTitle;
            } else {
              final metaTitle = coupleStore
                  .space
                  .albumMetas[coView.activeAlbumId]
                  ?.title
                  .trim();
              if (metaTitle != null && metaTitle.isNotEmpty) {
                albumTitle = metaTitle;
              }
            }
          }
          final String inviteText = albumTitle != null
              ? '$partnerName 邀请你同屏翻看《$albumTitle》'
              : '$partnerName 邀请你一起翻相册';

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420.0),
              child: MediaQuery.withClampedTextScaling(
                maxScaleFactor: 1.2,
                child: KeyedSubtree(
                  key: const Key('home_co_view_invite_banner'),
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '$inviteText，轻点加入同屏',
                    child: SpringPressable(
                      key: const Key('home_co_view_invite_join_btn'),
                      onTap: () => unawaited(_joinPartnerCoView(coView, theme)),
                      borderRadius: 999.0,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44.0),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999.0),
                            color: surfaceBg,
                            border: Border.all(
                              color: borderColor,
                              width: pack.cardBorderWidth,
                            ),
                            boxShadow: shadows,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(14, 7, 8, 7),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Container(
                                  width: 8.0,
                                  height: 8.0,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: dotColor,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    inviteText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w500,
                                      color: primaryFg,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999.0),
                                    color: ctaBg,
                                  ),
                                  child: Text(
                                    '加入同屏',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w600,
                                      color: ctaFg,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget? _buildCouplePresencePill(
    AdaptivePhotoTheme theme, {
    required CouplePresencePresentationMode mode,
    bool requirePairedNow = true,
  }) {
    final coupleStore = _activeCoupleSpaceStore;
    if (coupleStore == null) {
      return null;
    }
    if (requirePairedNow && !coupleStore.isPaired) {
      return null;
    }
    return CouplePresenceBouncyPill(
      theme: theme,
      coupleSpaceStore: coupleStore,
      mode: mode,
      controller: _presencePillController,
      albumTitleResolver: (albumId) =>
          widget.libraryStore.albumById(albumId)?.title,
      onCoViewTap: () => unawaited(_handlePresenceCoViewTap(theme)),
      onOpenActivityFeed: () => unawaited(_openCoupleActivityFeed(theme)),
      onOpenCoupleSpace: () => unawaited(_openCoupleSpaceHub(theme)),
    );
  }

}
