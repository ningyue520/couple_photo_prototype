part of '../home_shell_page.dart';

extension _HomeCreation on _HomeShellPageState {
  Future<void> _handleTapMomentsDayCapsule(
    AdaptivePhotoTheme theme,
    TimeCapsuleEntry capsule,
  ) async {
    if (!mounted || _openingMomentsDayCapsule) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (capsule.isOpened) {
      _openingMomentsDayCapsule = true;
      try {
        await openTimeCapsuleWithUnifiedReveal(
          context,
          capsule: capsule,
          ritualsStore: rituals,
          theme: theme,
          libraryStore: widget.libraryStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
          isReplay: true,
          skipEnvelopeToLetter: true,
        );
      } finally {
        _openingMomentsDayCapsule = false;
      }
      return;
    }
    if (capsule.isDueAt(DateTime.now())) {
      _openingMomentsDayCapsule = true;
      try {
        await openTimeCapsuleWithUnifiedReveal(
          context,
          capsule: capsule,
          ritualsStore: rituals,
          theme: theme,
          libraryStore: widget.libraryStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
          isReplay: false,
        );
      } finally {
        _openingMomentsDayCapsule = false;
      }
      return;
    }
    await _openTimeCapsules(
      theme,
      initialTabIndex: 0,
      highlightCapsuleId: capsule.id,
    );
  }

  Future<void> _openWidgetStudio(AdaptivePhotoTheme theme) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (!rituals.isLoaded) {
      await rituals.load().catchError((Object _) {});
      if (!mounted) return;
    }
    await showWidgetStudioSheet(
      context,
      couple: widget.coupleSpaceStore, interactions: widget.interactionStore,
      theme: theme,
      libraryStore: widget.libraryStore,
      ritualsStore: rituals,
    );
  }

  Future<void> _openMomentsTheaterHub(String? initialDateKey) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MomentsTheaterHubPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          initialDateKey: initialDateKey,
        ),
      ),
    );
  }

  Future<void> _playDayMemories(
    String dateKey,
    List<LibraryPhotoEntry> entries,
  ) async {
    if (entries.isEmpty) return;
    _collapseTransientHomeOverlays();
    final photos = entries.map((e) => e.photo).toList(growable: false);
    final virtualAlbum = AlbumModel(
      albumId: 'virtual_day_$dateKey',
      title: '$dateKey 的时光',
      date: dateKey,
      subtitle: '当日共 ${photos.length} 帧记忆',
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: photos.first.id,
      closingLine: '把这一天的光线与笑声再重温一遍',
      photos: photos,
      category: '拾光月历',
    );
    V3HapticsBridge.trigger('light_tap');
    unawaited(OfflineVisionService.instance.pause());
    try {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => MemoryPlayerPage(
            album: virtualAlbum,
            store: widget.interactionStore,
          ),
        ),
      );
    } finally {
      unawaited(OfflineVisionService.instance.resume());
    }
  }

  Future<void> _checkPendingDeepLink() async {
    if (!mounted || _handlingDeepLink) return;
    _handlingDeepLink = true;
    try {
      final link = await _effectiveRitualsStore.consumePendingDeepLink();
      if (!mounted || link == null || link.isEmpty) return;
      await _dispatchDeepLinkMap(link);
    } catch (_) {
      // 忽略无效深链，保持首页稳定可用
    } finally {
      _handlingDeepLink = false;
    }
  }

  Future<void> _dispatchDeepLinkMap(Map<String, dynamic> link) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    String? readStringField(Object? raw) {
      if (raw is! String) return null;
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    final String? tab = readStringField(link['tab']);
    final String? albumId = readStringField(link['albumId']);
    final String? photoId = readStringField(link['photoId']);
    final bool openPhotoBack = tab == 'photo_back';
    final bool requireVault = link['requireVaultUnlock'] == true;
    if (openPhotoBack) {
      final space = _activeCoupleSpaceStore;
      if (space == null || !space.isPaired || photoId == null || albumId == null) return;
      final engine = space.mergeEngine;
      final record = engine.photos[engine.resolveCanonicalPhotoId(photoId)];
      if (record == null || record.albumId != albumId ||
          !record.isVisibleTo(space.myMemberId) ||
          record.layer != SpaceIsolationLayer.shared ||
          engine.albums[albumId]?.layer != SpaceIsolationLayer.shared) {
        return;
      }
    }

    // 若全局隐私保护锁开启，先经过 VaultGatePage 验证通过后再进入目标页
    final vaultStore = VaultScope.readMaybeOf(context);
    if (vaultStore != null &&
        vaultStore.isInitialized &&
        !vaultStore.isUnlocked &&
        (vaultStore.screenSecureEnabled || requireVault)) {
      final theme = _resolveCurrentTheme(
        _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
      );
      await _openVaultEntry(theme, popOnUnlock: true);
      if (!mounted || !vaultStore.isUnlocked) return;
    }

    if (tab == 'moments') {
      if (_activeTab != HomeTab.moments) {
        _applyState(() {
          _activeTab = HomeTab.moments;
          _isTimelineSelecting = false;
          _selectedCompositeKeys.clear();
        });
      }
      return;
    }
    if (tab == 'timeline') {
      if (_activeTab != HomeTab.timeline) {
        _applyState(() {
          _activeTab = HomeTab.timeline;
        });
      }
      return;
    }

    if (albumId != null && albumId.isNotEmpty) {
      final album = widget.libraryStore.albumById(albumId);
      if (album != null) {
        if (photoId != null && photoId.isNotEmpty) {
          final hiddenIds = openPhotoBack ? _collectHiddenPhotoIdsForSmartSuggestions() : const <String>{};
          final photos = album.photos.where((photo) => !hiddenIds.contains(photo.id)).toList(growable: false);
          final idx = photos.indexWhere((p) => p.id == photoId);
          if (idx >= 0) {
            final entries = photos
                .map((p) => LibraryPhotoEntry(album: album, photo: p))
                .toList(growable: false);
            await _openPhotoEntriesViewer(
              entries,
              idx,
              resolveRect: null,
              initialPhotoBack: openPhotoBack,
            );
            return;
          }
        }
        await _openAlbum(album);
        return;
      }
    }

    if (!openPhotoBack && photoId != null && photoId.isNotEmpty) {
      final all = widget.libraryStore.allPhotoEntries();
      final idx = all.indexWhere((e) => e.photo.id == photoId);
      if (idx >= 0) {
        await _openPhotoEntriesViewer(all, idx, resolveRect: null);
      }
    }
  }

  Future<void> _openPostcardEditorForEntry(
    LibraryPhotoEntry entry,
    AdaptivePhotoTheme theme,
  ) async {
    final hiddenIds = _collectHiddenPhotoIdsForSmartSuggestions();
    if (hiddenIds.contains(entry.photo.id)) return;
    _collapseTransientHomeOverlays();
    await showPostcardExportSheet(
      context,
      entry: entry,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: _activeCoupleSpaceStore,
      theme: theme,
    );
  }

  Future<void> _playCapsuleMemory(MemoriesCapsulePayload capsule) async {
    if (capsule.entries.isEmpty) return;
    _collapseTransientHomeOverlays();
    final photos = capsule.entries.map((e) => e.photo).toList(growable: false);
    final firstPhoto = photos.first;
    final closingLine = switch (capsule.kind) {
      MemoriesCapsuleKind.combined => '年年今日，相伴如初，每一帧都值得再看一遍',
      MemoriesCapsuleKind.onThisDay => '往年今日的风与光线，此刻依然温柔如初',
      MemoriesCapsuleKind.milestone => '走过的每一天，都写进了只属于你们的星河里',
    };
    final virtualAlbum = AlbumModel(
      albumId: 'virtual_capsule_${capsule.dateKey}',
      title: capsule.title,
      date: capsule.dateKey,
      subtitle: capsule.subtitle,
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: firstPhoto.id,
      closingLine: closingLine,
      photos: photos,
      category: capsule.badgeLabel,
    );
    V3HapticsBridge.trigger('light_tap');
    unawaited(OfflineVisionService.instance.pause());
    try {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => MemoryPlayerPage(
            album: virtualAlbum,
            store: widget.interactionStore,
          ),
        ),
      );
    } finally {
      unawaited(OfflineVisionService.instance.resume());
    }
  }

  Future<void> _handleCreateAlbum(AdaptivePhotoTheme theme) async {
    if (_createAlbumBusy) return;
    _collapseTransientHomeOverlays();
    _createAlbumBusy = true;
    try {
      final String? preselectedCategory =
          _selectedCategory != '全部' &&
                  widget.libraryStore.categories.contains(_selectedCategory)
              ? _selectedCategory
              : null;
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        initialCategory: preselectedCategory,
      );
      if (created != null && mounted) {
        if (_activeTab != HomeTab.albums) {
          _applyState(() {
            _activeTab = HomeTab.albums;
          });
        }
        final String targetTab =
            created.category.trim().isEmpty ? '全部' : created.category;
        if (_selectedCategory != '全部' && _selectedCategory != targetTab) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _selectCategoryTab(targetTab);
            }
          });
        }
      }
    } finally {
      _createAlbumBusy = false;
    }
  }

  String? _resolvePreferredImportAlbumId() {
    final store = widget.libraryStore;
    final focused = _focusedAlbumId;
    if (focused != null && store.albumById(focused) != null) {
      return focused;
    }
    final categoryAlbums = store.albumsForCategory(_selectedCategory);
    if (categoryAlbums.isNotEmpty) {
      return categoryAlbums.first.albumId;
    }
    if (store.albums.isNotEmpty) {
      return store.albums.first.albumId;
    }
    return null;
  }

  Future<void> _handleQuickImportFromTimeline(AdaptivePhotoTheme theme) async {
    if (_importFlowBusy) return;
    _collapseTransientHomeOverlays();
    _importFlowBusy = true;
    try {
      await _runLocalPickerImportFlow(theme);
    } finally {
      _importFlowBusy = false;
    }
  }

  /// V8.0 极速 1 步直达内置全分类选图器：预选当前聚焦相册，选完一步归类落库，0 二次套娃弹窗。
  Future<void> _runLocalPickerImportFlow(
    AdaptivePhotoTheme theme, {
    String? initialAlbumId,
    bool lockTargetAlbum = false,
  }) async {
    final guest = GuestShowcaseLockController.instance;
    if (guest.locked) return;
    final revision = guest.lockRevision;
    final result = await showLocalMediaPickerPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialAlbumId: initialAlbumId ?? _resolvePreferredImportAlbumId(),
      lockTargetAlbum: lockTargetAlbum,
      enableBackgroundImport: true,
    );
    if (result == null || result.queuedInBackground || result.records.isEmpty ||
        !mounted || guest.lockRevision != revision) {
      return;
    }
    final store = widget.libraryStore;
    final String? safeTargetId = store.albumById(result.targetAlbumId) != null
        ? result.targetAlbumId
        : null;
    if (safeTargetId == null) {
      GlassToast.show(
        context,
        '目标相册已移除，已保留待恢复记录，请重新选择相册后再导入',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    try {
      await store.addPhotosToAlbum(safeTargetId, result.records);
      if (mounted &&
          guest.lockRevision == revision &&
          await saveImportedPhotos(
            context,
            store,
            result.records,
            theme: theme,
          ) &&
          guest.lockRevision == revision) {
        V3HapticsBridge.trigger('heart_bloom');
      }
    } catch (error) {
      if (!mounted || guest.lockRevision != revision) return;
      GlassToast.show(
        context,
        _describeTrashFailure(error, fallback: '收录照片失败，请稍后重试'),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  /// V8.0-M3 「扫描今日拍摄 & AI 智能分类选图」极速入库流：
  /// 选完一步归类落库，同时将预计算的端侧 AI 标签写入新照片并同步 SQLite 检索索引（零重复推理）。
  Future<void> _runTodayCaptureScanFlow(AdaptivePhotoTheme theme) async {
    if (_todayCaptureScanBusy) return;
    _todayCaptureScanBusy = true;
    try {
      await _runTodayCaptureScanFlowLocked(theme);
    } finally {
      _todayCaptureScanBusy = false;
    }
  }

  Future<void> _runTodayCaptureScanFlowLocked(AdaptivePhotoTheme theme) async {
    final guest = GuestShowcaseLockController.instance;
    if (guest.locked) return;
    final revision = guest.lockRevision;
    final result = await openTodayCaptureScanPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      initialAlbumId: _resolvePreferredImportAlbumId(),
    );
    if (result == null || result.records.isEmpty || !mounted ||
        guest.lockRevision != revision) {
      return;
    }
    final store = widget.libraryStore;
    final String? safeTargetId = store.albumById(result.targetAlbumId) != null
        ? result.targetAlbumId
        : null;
    if (safeTargetId == null) {
      GlassToast.show(
        context,
        '目标相册已移除，已保留待恢复记录，请重新选择相册后再导入',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    try {
      final addedPhotos = await store.addPhotosToAlbum(
        safeTargetId,
        result.records,
      );
      if (!mounted || guest.lockRevision != revision) return;
      if (addedPhotos.isNotEmpty && result.visionByRecordIndex.isNotEmpty) {
        final visionMap =
            <
              String,
              ({List<String> autoTags, int faceCount, int? modelVersion})
            >{};
        final sourceIndices = result.firstRecordIndexByPath();
        for (final photo in addedPhotos) {
          final index = sourceIndices[photo.assetPath];
          if (index == null) continue;
          final meta = result.visionByRecordIndex[index];
          if (meta == null) continue;
          visionMap[photo.id] = (
            autoTags: meta.autoTags,
            faceCount: meta.faceCount,
            modelVersion: OfflineVisionService.currentModelVersion,
          );
        }
        if (visionMap.isNotEmpty) {
          store.applyPhotoVisionResults(visionMap);
        }
      }
      if (mounted &&
          guest.lockRevision == revision &&
          await saveImportedPhotos(
            context,
            store,
            result.records,
            theme: theme,
          ) &&
          guest.lockRevision == revision) {
        V3HapticsBridge.trigger('heart_bloom');
        unawaited(
          OfflineVisionService.instance
              .syncSearchIndex(
                store,
                widget.interactionStore,
                coupleSpaceStore: _activeCoupleSpaceStore,
              )
              .catchError((Object _) => (ok: false, indexedCount: 0, engine: 'plain')),
        );
      }
    } catch (error) {
      if (!mounted || guest.lockRevision != revision) return;
      GlassToast.show(
        context,
        _describeTrashFailure(error, fallback: '导入今日拍摄照片失败，请稍后重试'),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  /// 拍一张立刻收录：一级直连系统相机快拍并收入目标相册。
  Future<void> _runQuickCaptureFlow(AdaptivePhotoTheme theme) async {
    if (_quickCaptureBusy) return;
    _quickCaptureBusy = true;
    try {
      await _runQuickCaptureFlowLocked(theme);
    } finally {
      _quickCaptureBusy = false;
    }
  }

  Future<void> _runQuickCaptureFlowLocked(AdaptivePhotoTheme theme) async {
    final guest = GuestShowcaseLockController.instance;
    if (guest.locked) return;
    final revision = guest.lockRevision;
    final service = MediaImportService.instance;
    final result = await service.capturePhotoDetailed();
    if (!mounted || guest.lockRevision != revision) return;
    final message = formatImportStatusMessage(result);
    if (message != null) {
      GlassToast.show(
        context,
        message,
        theme: theme,
        icon: result.status == MediaImportStatus.failure
            ? Icons.error_outline_rounded
            : Icons.info_outline_rounded,
        duration: const Duration(milliseconds: 2400),
      );
    }
    if (result.photos.isEmpty) return;

    final store = widget.libraryStore;
    String? targetAlbumId = _resolvePreferredImportAlbumId();
    if (targetAlbumId == null) {
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
      targetAlbumId = created?.albumId;
    }
    if (targetAlbumId == null ||
        store.albumById(targetAlbumId) == null ||
        !mounted || guest.lockRevision != revision) {
      return;
    }
    try {
      await store.addPhotosToAlbum(targetAlbumId, result.photos);
      if (mounted &&
          guest.lockRevision == revision &&
          await saveImportedPhotos(
            context,
            store,
            result.photos,
            theme: theme,
          ) &&
          guest.lockRevision == revision) {
        V3HapticsBridge.trigger('heart_bloom');
      }
    } catch (error) {
      if (!mounted || guest.lockRevision != revision) return;
      GlassToast.show(
        context,
        _describeTrashFailure(error, fallback: '保存拍摄照片失败，请稍后重试'),
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  void _dismissPlusMenu() {
    if (_plusMenuExpanded.value) {
      _plusMenuExpanded.value = false;
    }
  }

  Future<void> _handlePhonePlusActionSelected(
    String action,
    AdaptivePhotoTheme theme,
  ) async {
    _dismissPlusMenu();
    if (_importFlowBusy) return;
    _importFlowBusy = true;
    try {
      await _executePlusCreationAction(action, theme);
    } finally {
      _importFlowBusy = false;
    }
  }

  Future<void> _executePlusCreationAction(
    String action,
    AdaptivePhotoTheme theme,
  ) async {
    if (!mounted) return;
    if (action == 'import_photos') {
      await _runLocalPickerImportFlow(theme);
    } else if (action == 'scan_today_captures') {
      await _runTodayCaptureScanFlow(theme);
    } else if (action == 'time_frame_camera') {
      await openTimeFrameCameraPage(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
        initialTargetAlbumId: _resolvePreferredImportAlbumId(),
      );
    } else if (action == 'editorial_collage') {
      await openEditorialCollageStudioPage(
        context,
        theme: theme,
        libraryStore: widget.libraryStore,
      );
    } else if (action == 'unseal_envelope') {
      await _openWaxEnvelopeUnseal(theme);
    } else if (action == 'capture_photo') {
      await _runQuickCaptureFlow(theme);
    } else if (action == 'new_album') {
      await _handleCreateAlbum(theme);
    } else if (action == 'new_category') {
      final name = await showCategoryNameDialog(context, theme: theme);
      if (!mounted) return;
      if (name != null && widget.libraryStore.addCategory(name)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _selectCategoryTab(name);
        });
      }
    } else if (action == 'couple_quick_pair') {
      await _openCoupleSpaceHub(theme);
    } else if (action == 'couple_match_triage') {
      await _openCoupleCoManageCenter(
        theme,
        initialTab: CoupleCoManageTab.triage,
      );
    } else if (action == 'couple_activity_feed') {
      await _openCoupleActivityFeed(theme);
    }
  }

  Future<void> _handleDockPlusPressed(AdaptivePhotoTheme theme) async {
    if (_importFlowBusy) return;
    // V11.5：跨 Tab（相册 / 照片 / 拾光）点击 `+` 行为 100% 一致，收敛为 4 项高频创作：
    // 导入照片 / 拍一张 / 新建相册 / 拼图同框。
    // 严格设备隔离：仅纯手机端（!isTabletDevice）启用底部液态玻璃 Dock 原地展开快捷菜单；
    // 平板横屏左轨与平板竖屏保持原有 showGalleryModalSheet 创作弹层零回归。
    if (!AppWindowSpec.of(context).isTabletDevice) {
      V3HapticsBridge.trigger('light_tap');
      final bool willExpand = !_plusMenuExpanded.value;
      if (willExpand) {
        FocusManager.instance.primaryFocus?.unfocus();
        _presencePillController.collapse();
        _dockDimmed.value = false;
        _dockRestoreTimer?.cancel();
      }
      _plusMenuExpanded.value = willExpand;
      return;
    }
    _collapseTransientHomeOverlays();
    _importFlowBusy = true;
    try {
      V3HapticsBridge.trigger('light_tap');
      final action = await showGalleryModalSheet<String>(
        context: context,
        theme: theme,
        sheetKey: const Key('home_plus_creation_sheet'),
        contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        maxHeightFactor: 0.72,
        builder: (sheetCtx) {
          var popped = false;
          void popChoice(String value) {
            if (popped || ModalRoute.of(sheetCtx)?.isCurrent != true) return;
            popped = true;
            Navigator.of(sheetCtx).pop(value);
          }

          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ListTile(
                  key: const Key('plus_action_import_photos'),
                  leading: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.controlActiveBg,
                    ),
                    child: Icon(
                      Icons.photo_library_outlined,
                      size: 19,
                      color: theme.controlActiveFg,
                    ),
                  ),
                  title: Text(
                    '导入照片',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '从设备相册批量挑选，一步归类收录',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.accent,
                  ),
                  onTap: () => popChoice('import_photos'),
                ),
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('plus_action_capture_photo'),
                  leading: Icon(
                    Icons.photo_camera_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '拍一张',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '快拍新瞬间并自动收入当前相册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => popChoice('capture_photo'),
                ),
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('plus_action_new_album'),
                  leading: Icon(
                    Icons.create_new_folder_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '新建相册',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '可命名、选分类并立刻导入照片',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => popChoice('new_album'),
                ),
                Divider(height: 1, color: theme.dividerColor),
                ListTile(
                  key: const Key('plus_action_editorial_collage'),
                  leading: Icon(
                    Icons.auto_awesome_mosaic_outlined,
                    color: theme.accent,
                  ),
                  title: Text(
                    '拼图同框',
                    style: AppTheme.bodyStyle.copyWith(
                      color: theme.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '极简杂志、35mm胶片、拍立得与旧照柔光同框',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.secondaryMetaStyle.copyWith(
                      fontSize: 12,
                      color: theme.textSecondary,
                    ),
                  ),
                  trailing: Icon(
                    Icons.chevron_right_rounded,
                    size: 18,
                    color: theme.textSecondary,
                  ),
                  onTap: () => popChoice('editorial_collage'),
                ),
              ],
            ),
          );
        },
      );

      if (!mounted || action == null) return;
      await _executePlusCreationAction(action, theme);
    } finally {
      _importFlowBusy = false;
    }
  }

  Future<void> _showCategoryContextMenu(
    String category,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      title: '管理分类 · $category',
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.72,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(Icons.edit_outlined, color: theme.accent),
                title: Text(
                  '重命名分类',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('rename'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '删除此分类',
                  style: ThemeTypography.bodyStyle(color: theme.dangerColor),
                ),
                subtitle: Text(
                  '该分类下的相册不会删除，将保留在「全部」中',
                  style: ThemeTypography.metaStyle(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'rename') {
      final renamed = await showCategoryNameDialog(
        context,
        theme: theme,
        title: '重命名分类',
        initialValue: category,
        existingNames: widget.libraryStore.categories,
      );
      if (renamed != null) {
        final trimmed = renamed.trim();
        final prevSelected = _selectedCategory;
        if (widget.libraryStore.renameCategory(category, trimmed)) {
          if ((prevSelected == category || _selectedCategory == trimmed) &&
              mounted) {
            _selectedCategoryNotifier.value = trimmed;
            _applyState(() => _selectedCategory = trimmed);
          }
        } else if (mounted) {
          GlassToast.show(
            context,
            '分类名称无效或已存在',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
        }
      }
    } else if (action == 'delete') {
      if (_selectedCategory == category) {
        _selectedCategory = '全部';
        _selectedCategoryNotifier.value = '全部';
        _categoryPageValue.value = 0.0;
      }
      widget.libraryStore.deleteCategory(category);
    }
  }

  Future<void> _showAlbumContextMenu(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    final action = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      title: album.title,
      contentPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      maxHeightFactor: 0.78,
      builder: (sheetCtx) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  album.isPinned
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  album.isPinned ? '取消置顶与排序' : '置顶与排序',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('pin'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(Icons.edit_outlined, color: theme.accent),
                title: Text(
                  '编辑相册与分类',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('edit'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.add_photo_alternate_outlined,
                  color: theme.accent,
                ),
                title: Text(
                  '添置新照片到本册',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('add_photos'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                key: const Key('home_album_quick_triage_tile'),
                leading: Icon(Icons.bolt_rounded, color: theme.accent),
                title: Text(
                  '闪电筛图',
                  style: ThemeTypography.bodyStyle(color: theme.textPrimary),
                ),
                subtitle: Text(
                  '左滑待删 · 右滑保留 · 上滑心动',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    fontSize: 12,
                    color: theme.textSecondary,
                  ),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('triage'),
              ),
              Divider(height: 1, color: theme.dividerColor),
              ListTile(
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: theme.dangerColor,
                ),
                title: Text(
                  '删除此相册',
                  style: ThemeTypography.bodyStyle(color: theme.dangerColor),
                ),
                onTap: () => Navigator.of(sheetCtx).pop('delete'),
              ),
            ],
          ),
        );
      },
    );

    if (!mounted) return;
    if (action == 'pin') {
      final store = widget.libraryStore;
      await showAlbumOrderAndPinSheet(context, album: album, theme: theme,
        currentSortMode: store.albumSortMode,
        onTogglePin: (pinned) => store.setAlbumPinned(album.albumId, pinned),
        onChangeSortMode: store.setAlbumSortMode,
      );
    } else if (action == 'edit') {
      await showCreateOrEditAlbumSheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        existingAlbum: album,
      );
    } else if (action == 'add_photos') {
      if (_importFlowBusy) return;
      _importFlowBusy = true;
      try {
        await _runLocalPickerImportFlow(
          theme,
          initialAlbumId: album.albumId,
          lockTargetAlbum: true,
        );
      } finally {
        _importFlowBusy = false;
      }
    } else if (action == 'triage') {
      await _openQuickTriageForAlbum(album, theme);
    } else if (action == 'delete') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Text('删除「${album.title}」？',
              style: TextStyle(color: theme.textPrimary, fontSize: 17)),
          content: Text(
            '该相册及其内的 ${album.photos.length} 张照片将移入「最近删除」，30 天内可随时恢复。',
            style: TextStyle(color: theme.textSecondary, fontSize: 13.5),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text('再想想', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
              child: Text('移入回收站',
                  style: TextStyle(color: theme.dangerColor)),
            ),
          ],
        ),
      );
      if (confirm == true && mounted && !_trashMutationBusy) {
        _trashMutationBusy = true;
        try {
          final batchId = await widget.libraryStore.softDeleteAlbum(
            album.albumId,
          );
          if (batchId != null && mounted) {
            V3HapticsBridge.trigger('light_tap');
            _showSoftDeleteUndoSnackBar(
              message: '已将「${album.title}」移入最近删除（保留 30 天）',
              batchId: batchId,
              theme: theme,
              undoSuccessMessage: '已撤销删除，恢复相册「${album.title}」',
            );
          }
        } catch (error) {
          if (mounted) {
            final reason = _describeTrashFailure(
              error,
              fallback: '移入最近删除失败，原相册已保留，请重试',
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
    }
  }

}
