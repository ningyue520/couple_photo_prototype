part of '../home_shell_page.dart';

extension _HomeLayout on _HomeShellPageState {
  Widget _buildShell(BuildContext context) {
    // V9.0-M1 细粒度重建隔离：默认顶层壳体仅订阅 libraryStore，
    // 彻底阻断看图/单卡点心导致的整个首页 Shell 与非相关 Tab 重建；
    // 仅当「照片」Tab 处于「心动/悄悄话」筛选激活时叠加订阅 interactionStore 以保持顶层多选/返回态同步。
    final bool needsTopInteractionScope =
        _activeTab == HomeTab.timeline &&
        (_timelineFilter == TimelineFilter.hearts ||
            _timelineFilter == TimelineFilter.whispers);
    return AnimatedBuilder(
      animation: needsTopInteractionScope
          ? _shellCombinedListenable
          : _shellBaseListenable,
      builder: (context, _) {
        final store = widget.libraryStore;
        final tabs = _categoryTabs(store);
        final String effectiveCategory =
            tabs.contains(_selectedCategory) ? _selectedCategory : '全部';

        final allEntries = store.allPhotoEntries();
        final List<LibraryPhotoEntry> activeTimelineEntries =
            _activeTab == HomeTab.timeline
                ? _filteredTimelineEntries(allEntries)
                : const <LibraryPhotoEntry>[];
        final bool effectiveTimelineSelecting =
            _activeTab == HomeTab.timeline &&
            _isTimelineSelecting &&
            activeTimelineEntries.isNotEmpty;
        if (_activeTab == HomeTab.timeline &&
            _isTimelineSelecting &&
            activeTimelineEntries.isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            if (_isTimelineSelecting) {
              _applyState(() {
                _isTimelineSelecting = false;
                _selectedCompositeKeys.clear();
              });
            }
          });
        }
        final resolvedTargetTheme = _resolveCurrentTheme(activeTimelineEntries);
        const tilt = Offset.zero;
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final windowSpec = AppWindowSpec.of(context);
        final bool useLeftRail = windowSpec.useLeftNavRail;
        final bool plusMenuAllowed =
            !windowSpec.isTabletDevice && !effectiveTimelineSelecting;
        if (_plusMenuExpanded.value && !plusMenuAllowed) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _plusMenuExpanded.value) {
              _plusMenuExpanded.value = false;
            }
          });
        }

        return Theme(
          data: _materialThemeFor(resolvedTargetTheme),
          child: AdaptiveThemeTransition(
          theme: resolvedTargetTheme,
          builder: (context, theme) {
            final Widget tabStage = KeepAliveTabStage<HomeTab>(
              key: _tabStageKey,
              values: HomeTab.values,
              activeTab: _activeTab,
              tabBuilder: (context, tab, isActive) {
                return switch (tab) {
                  HomeTab.albums => _HomeAlbumsTabView(
                    tabs: tabs,
                    selectedCategory: effectiveCategory,
                    categoryPageValue: _categoryPageValue,
                    theme: theme,
                    atmosphere: store.themeAtmosphere,
                    coupleListenable: _railCoupleListenable,
                    coupleLabelBuilder: () => _resolveDisplayProfileLabel(store),
                    isCouplePairedBuilder: () => _isCouplePaired,
                    togetherDays: store.togetherDays,
                    albumCount: store.albums.length,
                    totalPhotoCount: allEntries.length,
                    compactLandscape: useLeftRail,
                    couplePresenceHeaderSlotBuilder: useLeftRail
                        ? () => _buildCouplePresencePill(
                            theme,
                            mode: CouplePresencePresentationMode
                                .headerSlotPopover,
                          )
                        : null,
                    onSearchTap: () => _openSearchSheet(theme),
                    onAtmosphereTap: () => _openThemePaletteSheet(theme),
                    onSettingsTap: () => _openSettingsSheet(theme),
                    onVaultSecretTrigger: () => _openVaultEntry(theme),
                    onHeaderTap: () => _scrollActiveTabToTop(HomeTab.albums),
                    statusBanner: _buildSystemStatusBanners(
                      theme,
                      windowSpec: windowSpec,
                    ),
                    onCoupleProfileTap: () => _openCoupleAnniversaryHub(
                      theme,
                      initialTab: CoupleHubTab.profile,
                    ),
                    onSelectCategory: (cat) => _selectCategoryTab(cat),
                    onLongPressCategory: (cat) =>
                        _showCategoryContextMenu(cat, theme),
                    onAddCategoryTap: () {
                      _collapseTransientHomeOverlays();
                      showCategoryManagerSheet(
                        context,
                        libraryStore: store,
                        theme: theme,
                        onCategoryRenamed: (oldName, newName) {
                          if ((_selectedCategory == oldName ||
                                  _selectedCategory == newName) &&
                              mounted) {
                            _applyState(() => _selectedCategory = newName);
                          }
                        },
                      );
                    },
                    onPageCategoryChanged: (cat) {
                      if (_selectedCategory != cat) {
                        _applyState(() => _selectedCategory = cat);
                      }
                    },
                    pageBuilder: (ctx, category) => _buildCategoryGalleryPage(
                      ctx,
                      category: category,
                      theme: theme,
                      tilt: tilt,
                      safeBottom: safeBottom,
                    ),
                  ),
                  HomeTab.moments => HomeMomentsTab(
                    theme: theme,
                    libraryStore: store,
                    interactionStore: widget.interactionStore,
                    ritualsStore: _effectiveRitualsStore,
                    coupleSpaceStore: _activeCoupleSpaceStore,
                    onOpenCoupleActivityFeed: () =>
                        unawaited(_openCoupleActivityFeed(theme)),
                    safeBottom: safeBottom,
                    scrollToTopSignal: _momentsScrollToTopSignal,
                    onOpenPhotoEntries: (entries, index) =>
                        _openPhotoEntriesViewer(
                          entries,
                          index,
                          resolveRect: null,
                        ),
                    onPlayDayEntries: _playDayMemories,
                    onOpenTheaterHub: _openMomentsTheaterHub,
                    onOpenWidgetStudio: () => _openWidgetStudio(theme),
                    onOpenBucketList: () {
                      _collapseTransientHomeOverlays();
                      openLoveBucketListPage(
                        context,
                        theme: theme,
                        libraryStore: store,
                        interactionStore: widget.interactionStore,
                        ritualsStore: _effectiveRitualsStore,
                        coupleSpaceStore: _activeCoupleSpaceStore,
                      );
                    },
                    onOpenFootprintAndAnnual: () {
                      _collapseTransientHomeOverlays();
                      openFootprintAndAnnualPage(
                        context,
                        theme: theme,
                        libraryStore: store,
                        interactionStore: widget.interactionStore,
                        ritualsStore: _effectiveRitualsStore,
                        coupleSpaceStore: _activeCoupleSpaceStore,
                      );
                    },
                    onOpenTimeCapsules: () => _openTimeCapsules(theme),
                    onOpenMilestones: _openMilestones,
                    onTapDayCapsule: (capsule) =>
                        _handleTapMomentsDayCapsule(theme, capsule),
                    onOpenAnniversaries: () => _openCoupleAnniversaryHub(
                      theme,
                      initialTab: CoupleHubTab.anniversaries,
                    ),
                    onScrollDelta: _handleScrollDelta,
                  ),
                  HomeTab.timeline => _buildTimelineTabBody(
                    theme: theme,
                    allEntries: allEntries,
                    safeBottom: safeBottom,
                    isActive: isActive,
                  ),
                };
              },
            );

            final Widget selectionBar = HomeTimelineSelectionBar(
              theme: theme,
              selectedCount: _selectedCompositeKeys.length,
              onCollagePressed: () =>
                  _collageSelectedTimelinePhotos(allEntries, theme),
              onComparePressed: () =>
                  _compareSelectedTimelinePhotos(allEntries, theme),
              onBatchEditPressed: () =>
                  _batchEditSelectedTimelinePhotos(allEntries, theme),
              onMovePressed: () =>
                  _moveSelectedTimelinePhotos(allEntries, theme),
              onMoveToVaultPressed: () =>
                  _moveSelectedTimelinePhotosToVault(allEntries, theme),
              onDeletePressed: () =>
                  _deleteSelectedTimelinePhotos(allEntries, theme),
            );

            final Widget shellBody = AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            statusBarBrightness:
                theme.isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: theme.surfacePrimary,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            backgroundColor: theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Positioned.fill(
                  child: RepaintBoundary(
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        // V11.2 轻量背景过渡：彻底移除 Tab 切换时的 34 帧全屏 GLSL 重绘，改由静态渐变 + GPU 合成淡入淡出。
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: <Color>[
                                Color.lerp(
                                  theme.canvasBase,
                                  theme.surfaceSecondary,
                                  theme.isLight ? 0.35 : 0.28,
                                )!,
                                theme.canvasBase,
                              ],
                            ),
                          ),
                        ),
                        AnimatedOpacity(
                          duration: AppMotion.reduceMotionOf(context)
                              ? AppMotion.reducedMotionFade
                              : const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          opacity: _activeTab == HomeTab.timeline ? 1.0 : 0.0,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                center: const Alignment(0.0, -0.82),
                                radius: 1.15,
                                colors: <Color>[
                                  theme.accent.withValues(
                                    alpha: theme.isLight ? 0.10 : 0.14,
                                  ),
                                  theme.surfaceSecondary.withValues(
                                    alpha: theme.isLight ? 0.08 : 0.10,
                                  ),
                                  Colors.transparent,
                                ],
                                stops: const <double>[0.0, 0.48, 1.0],
                              ),
                            ),
                          ),
                        ),
                        // 阳光叠层与材质层走平滑淡入淡出，彻底消除切 Tab 瞬间背景硬闪一下
                        AnimatedOpacity(
                          duration: AppMotion.reduceMotionOf(context)
                              ? AppMotion.reducedMotionFade
                              : const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          opacity: _activeTab == HomeTab.albums ? 1.0 : 0.0,
                          child: Align(
                            alignment: Alignment.topCenter,
                            child: FractionallySizedBox(
                              widthFactor: 1.0,
                              heightFactor: 0.58,
                              child: DeskSunlightOverlay(
                                theme: theme,
                              ),
                            ),
                          ),
                        ),
                        AnimatedOpacity(
                          duration: AppMotion.reduceMotionOf(context)
                              ? AppMotion.reducedMotionFade
                              : const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          opacity: _activeTab == HomeTab.timeline ? 1.0 : 0.0,
                          child: SurfaceTextureLayer(
                            theme: theme,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (useLeftRail)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      SafeArea(
                        right: false,
                        child: RepaintBoundary(
                          child: AnimatedBuilder(
                            animation: _railCoupleListenable,
                            builder: (context, _) {
                              final coupleStore = _activeCoupleSpaceStore;
                              return DeskFloatingNavRail(
                                theme: theme,
                                activeTab: _activeTab,
                                onSelectTab: _handleSelectHomeTab,
                                onPlusPressed: () =>
                                    _handleDockPlusPressed(theme),
                                onSearchTap: () => _openSearchSheet(theme),
                                onAtmosphereTap: () =>
                                    _openThemePaletteSheet(theme),
                                onSettingsTap: () => _openSettingsSheet(theme),
                                onClockAlbumTap: () =>
                                    _openTabletClockAlbum(theme),
                                onVaultSecretTrigger: () =>
                                    _openVaultEntry(theme),
                                onBrandTap: () =>
                                    _scrollActiveTabToTop(_activeTab),
                                onActiveTabDoubleTap: _scrollActiveTabToTop,
                                partnerOnline:
                                    coupleStore != null &&
                                    coupleStore.isPaired &&
                                    coupleStore.hasLiveConnectedPeer,
                                syncPendingCount:
                                    coupleStore?.pendingOfflineOpCount ?? 0,
                                hasPartnerUnboundNotice:
                                    coupleStore
                                        ?.hasUnreadPartnerUnboundNotice ==
                                    true,
                                suppressRedundantCouplePill:
                                    _activeTab == HomeTab.albums &&
                                    _isCouplePaired,
                                onCoupleSpaceTap: () =>
                                    _openCoupleSpaceHub(theme),
                              );
                            },
                          ),
                        ),
                      ),
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: <Widget>[
                            tabStage,
                            if (_activeTab != HomeTab.albums)
                              _buildNonAlbumCoViewInviteOverlay(
                                theme,
                                windowSpec: windowSpec,
                                useLeftRail: true,
                              ),
                            Positioned(
                              top: 0,
                              left: 0,
                              right: 0,
                              child: FloatingImportProgressPill(
                                theme: theme,
                                onTap: () => unawaited(
                                  showV124ImportTriageSheet(
                                    context,
                                    bridge: widget.coupleLibraryBridge,
                                    theme: theme,
                                    libraryStore: widget.libraryStore,
                                    coupleSpaceStore: _activeCoupleSpaceStore,
                                  ),
                                ),
                              ),
                            ),
                            if (effectiveTimelineSelecting &&
                                _activeTab == HomeTab.timeline)
                              Positioned(
                                left: 18,
                                right: 18,
                                bottom: safeBottom + 14,
                                child: RepaintBoundary(child: selectionBar),
                              ),
                          ],
                        ),
                      ),
                    ],
                  )
                else ...<Widget>[
                  tabStage,
                  if (_activeTab != HomeTab.albums)
                    _buildNonAlbumCoViewInviteOverlay(
                      theme,
                      windowSpec: windowSpec,
                      useLeftRail: false,
                    ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: FloatingImportProgressPill(
                      theme: theme,
                      onTap: () => unawaited(
                        showV124ImportTriageSheet(
                          context,
                          bridge: widget.coupleLibraryBridge,
                          theme: theme,
                          libraryStore: widget.libraryStore,
                          coupleSpaceStore: _activeCoupleSpaceStore,
                        ),
                      ),
                    ),
                  ),
                  if (!windowSpec.isTabletDevice &&
                      !(effectiveTimelineSelecting &&
                          _activeTab == HomeTab.timeline))
                    Positioned.fill(
                      child: AnimatedBuilder(
                        animation: _plusPopoverListenable,
                        builder: (context, _) {
                          return HomePlusCreationPopover(
                            theme: theme,
                            expanded:
                                plusMenuAllowed && _plusMenuExpanded.value,
                            isCouplePaired: _isCouplePaired,
                            safeBottom: safeBottom,
                            onDismiss: _dismissPlusMenu,
                            onSelectAction: (action) => unawaited(
                              _handlePhonePlusActionSelected(action, theme),
                            ),
                          );
                        },
                      ),
                    ),
                  Positioned(
                    left: 18,
                    right: 18,
                    bottom: safeBottom + 14,
                    child: RepaintBoundary(
                      child: effectiveTimelineSelecting &&
                              _activeTab == HomeTab.timeline
                          ? selectionBar
                          : AnimatedBuilder(
                              animation: _dockStateListenable,
                              builder: (context, _) {
                                final bool expandedNow =
                                    plusMenuAllowed && _plusMenuExpanded.value;
                                return HomeFloatingDock(
                                  theme: theme,
                                  tilt: tilt,
                                  activeTab: _activeTab,
                                  dimmed: _dockDimmed.value && !expandedNow,
                                  plusMenuExpanded: expandedNow,
                                  onPlusPressed: () =>
                                      _handleDockPlusPressed(theme),
                                  onActiveTabDoubleTap: _scrollActiveTabToTop,
                                  onSelectTab: _handleSelectHomeTab,
                                );
                              },
                            ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );

            return AnimatedBuilder(
              animation: _popScopeListenable,
              child: shellBody,
              builder: (context, child) {
                final bool effectivePlusExpanded =
                    plusMenuAllowed && _plusMenuExpanded.value;
                final bool presenceExpanded = _presencePillController.isExpanded;
                final bool timelineSelecting =
                    _activeTab == HomeTab.timeline && effectiveTimelineSelecting;
                return PopScope(
                  canPop:
                      !effectivePlusExpanded &&
                      !presenceExpanded &&
                      !timelineSelecting,
                  onPopInvokedWithResult: (didPop, _) {
                    if (!didPop) {
                      if (_plusMenuExpanded.value) {
                        _plusMenuExpanded.value = false;
                        return;
                      }
                      if (_presencePillController.isExpanded) {
                        _presencePillController.collapse();
                        return;
                      }
                      if (_activeTab == HomeTab.timeline &&
                          _isTimelineSelecting) {
                        _applyState(() {
                          _isTimelineSelecting = false;
                          _selectedCompositeKeys.clear();
                        });
                      }
                    }
                  },
                  child: child!,
                );
              },
            );
        },
        ),
        );
      },
    );
  }

  static final Expando<bool> _pendingImportActionBusy = Expando<bool>(
    'homePendingImportActionBusy',
  );

  bool _hasVerifiedBatchOwnership(MediaImportResult batch) {
    final batchOpId = batch.operationId?.trim();
    if (batchOpId == null || batchOpId.isEmpty) return false;
    for (final photo in batch.photos) {
      final photoOpId = photo.operationId?.trim();
      if (photoOpId == null || photoOpId.isEmpty || photoOpId != batchOpId) {
        return false;
      }
    }
    return true;
  }

  bool _hasCompatibleCommittedOwnership(
    AlbumLibraryStore store,
    ImportedPhotoRecord record,
    String batchOpId,
  ) {
    final path = record.path.trim();
    if (path.isEmpty) return false;
    if (store.isPhotoPathDeletedOrPending(path)) return true;

    final matchedIds = <String>[];
    for (final entry in store.allPhotoEntries()) {
      if (entry.photo.assetPath.trim() == path) {
        matchedIds.add(entry.photo.id);
      }
    }
    for (final item in store.trashItems) {
      for (final photo in item.allPhotos) {
        if (photo.assetPath.trim() == path) {
          matchedIds.add(photo.id);
        }
      }
    }
    if (matchedIds.isEmpty) return false;

    for (final id in matchedIds) {
      if (id.startsWith('import:')) {
        final parts = id.split(':');
        if (parts.length >= 3 && parts[1] != batchOpId) {
          return false;
        }
      }
    }
    return true;
  }

  bool _isSharedRecoveryAlbum(String albumId) {
    final space = _activeCoupleSpaceStore;
    if (space == null) return false;
    return widget.coupleLibraryBridge?.layerForAlbum(albumId) ==
        SpaceIsolationLayer.shared;
  }

  bool _hasSharedRecoveryAuthorization(String albumId) {
    if (!_isSharedRecoveryAlbum(albumId)) return true;
    final space = _activeCoupleSpaceStore;
    if (space == null) return false;
    return space.isLoaded &&
        !space.loadFailed &&
        !space.isStorageFrozen &&
        !space.isCurrentDeviceRevoked &&
        !space.isAuthorizationUnverified &&
        // An unpaired local album may inherit the default shared layer.
        (space.isPaired ||
            (space.space.partner == null &&
                space.mergeEngine.albumForMedia(albumId) == null));
  }

  List<String> _attachedPhotoIdsForRecoveryBatch(
    AlbumLibraryStore store,
    MediaImportResult batch,
  ) {
    final paths = batch.photos
        .map((photo) => photo.path.trim())
        .where((path) => path.isNotEmpty)
        .toSet();
    final ids = <String>[];
    final seen = <String>{};
    for (final entry in store.allPhotoEntries()) {
      final path = entry.photo.assetPath.trim();
      if (paths.contains(path) && seen.add(entry.photo.id)) {
        ids.add(entry.photo.id);
      }
    }
    return ids;
  }

  Future<bool> _ensureLibraryCleanlyPersisted(AlbumLibraryStore store) async {
    if (!store.isLoaded || store.loadFailed || store.isStorageFrozen) {
      return false;
    }
    if (store.hasUnpersistedChanges ||
        store.lastPersistenceErrorNotifier.value != null) {
      try {
        await store.flushChanges();
      } catch (_) {
        return false;
      }
    }
    return store.isLoaded &&
        !store.loadFailed &&
        !store.isStorageFrozen &&
        !store.hasUnpersistedChanges &&
        store.lastPersistenceErrorNotifier.value == null;
  }

  Future<bool> _confirmRecoveredImport(
    AlbumLibraryStore store,
    MediaImportResult batch,
    bool Function() active,
  ) async {
    final op = batch.operationId!;
    final history = ImportReportHistoryStore.instance;
    final service = MediaImportService.instance;
    if (!active()) return false;
    if (!store.usesDetailedStorage) {
      return service.acknowledgeImport(op).catchError((Object _) => false);
    }
    final epoch = history.libraryEpoch;
    bool valid() =>
        active() &&
        history.libraryEpoch == epoch &&
        !store.isStorageFrozen &&
        !store.hasUnpersistedChanges &&
        !GuestShowcaseLockController.instance.locked;
    await history.load();
    if (history.loadFailed || !valid()) return false;
    final id = batch.batchId ?? 'legacy_$op';
    ImportReport? current() =>
        history.reports.where((r) => r.batchId == id).firstOrNull;
    final local = <int, String>{}, photos = <int, String>{};
    final albumId = current()?.targetAlbumId;
    if (batch.batchId != null &&
        (albumId == null ||
            !_hasSharedRecoveryAuthorization(albumId) ||
            store.albumById(albumId) == null)) {
      return false;
    }
    for (final photo in batch.photos) {
      final i = photo.itemIndex;
      if (i == null || i < 0 || local.containsKey(i)) return false;
      final attached = store
          .allPhotoEntries()
          .where((e) => e.photo.assetPath == photo.path)
          .firstOrNull;
      if (attached != null &&
          (albumId == null ||
              albumId == 'legacy' ||
              store
                  .albumById(albumId)!
                  .photos
                  .any((p) => p.id == attached.photo.id))) {
        local[i] = 'imported';
        photos[i] = attached.photo.id;
      } else {
        local[i] = 'needs_verification';
      }
    }
    for (final item in batch.skippedItems) {
      if (local.containsKey(item.index) ||
          albumId == null ||
          store
                  .albumById(albumId)
                  ?.photos
                  .any((p) => p.id == item.matchedPhotoId && !p.isMotion) !=
              true) {
        return false;
      }
      local[item.index] = 'exact_skipped';
      photos[item.index] = item.matchedPhotoId;
    }
    for (final i in batch.failedItems.keys) {
      if (local.containsKey(i)) return false;
      local[i] = batch.failedItems[i] == 'interrupted'
          ? 'needs_verification'
          : 'failed';
    }
    if (batch.batchId == null) {
      if (local.isEmpty || local.keys.any((i) => i < 0 || i >= 10000)) {
        return false;
      }
      final total = local.keys.reduce((a, b) => a > b ? a : b) + 1;
      if (current() == null &&
          !await history.beginBatch(
            batchId: id,
            targetAlbumId: 'legacy',
            totalRequested: total,
          )) {
        return false;
      }
      if (!valid()) return false;
      if (!current()!.owns(op) &&
          !await history.planChunk(
            batchId: id,
            operationId: op,
            chunkIndex: 0,
            attemptId: 0,
            sourceIndices: List.generate(total, (i) => i),
          )) {
        return false;
      }
    }
    final report = current();
    if (!valid() || report == null || !report.owns(op)) return false;
    final indices = report.indicesFor(op);
    if (local.keys.any((i) => i < 0 || i >= indices.length) ||
        batch.batchId != null && !listEquals(indices, batch.sourceIndices)) {
      return false;
    }
    if (!report.committed(op)) {
      if (!await history.commitChunk(
        batchId: id,
        operationId: op,
        ackPending: true,
        outcomes: {for (final e in local.entries) indices[e.key]: e.value},
        photoIds: {for (final e in photos.entries) indices[e.key]: e.value},
        failureCodes: {
          for (final e in batch.failedItems.entries) indices[e.key]: e.value,
        },
      )) {
        return false;
      }
    }
    if (local.containsValue('needs_verification') && batch.batchId != null) {
      return false;
    }
    if (!valid() ||
        !await history.finishBatch(batchId: id, remainingOutcomes: const {}) ||
        !valid()) {
      return false;
    }
    // The library may change while the report snapshot is written.
    if (batch.batchId != null) {
      final target = store.albumById(report.targetAlbumId);
      if (target == null ||
          !_hasSharedRecoveryAuthorization(report.targetAlbumId) ||
          local.length != indices.length ||
          !batch.photos.every((record) => target.photos.any(
            (p) => p.id == record.stablePhotoId && p.assetPath == record.path,
          )) ||
          !batch.skippedItems.every((item) => target.photos.any(
            (p) => p.id == item.matchedPhotoId && !p.isMotion &&
                p.motionVideoPath == null,
          ))) {
        return false;
      }
    }
    if (!await service.acknowledgeImport(op).catchError((Object _) => false)) {
      return false;
    }
    return valid() &&
        await history.markAcknowledged(batchId: id, operationId: op);
  }

  Future<void> _handleResumePendingImports(AdaptivePhotoTheme theme) async {
    if (_pendingImportActionBusy[this] == true ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final store = widget.libraryStore;
    final coordinator = BackgroundImportCoordinator.instance;
    if (!store.isLoaded || store.loadFailed || store.isStorageFrozen) {
      GlassToast.show(
        context,
        '当前图库正在备份或暂不可写，已保留未完成的导入记录，请稍后重试',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    if (coordinator.hasActiveOrQueuedWork) {
      GlassToast.show(
        context,
        '当前有后台导入正在进行，已保留未完成的导入记录，请完成后重试',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    _pendingImportActionBusy[this] = true;
    var concurrentImportObserved = coordinator.hasActiveOrQueuedWork;
    void onCoordinatorChanged() {
      if (coordinator.hasActiveOrQueuedWork || coordinator.state.isActive) {
        concurrentImportObserved = true;
      }
    }

    coordinator.stateListenable.addListener(onCoordinatorChanged);
    try {
      final service = MediaImportService.instance;
      final scan = await service.listPendingImportsDetailed();
      if (!mounted) return;

      if (concurrentImportObserved || coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '检测到新的后台导入正在进行，已保留待恢复记录，请完成后重试',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      if (scan.readFailed) {
        GlassToast.show(
          context,
          '暂无法读取未完成的导入记录，已保留原文件，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (scan.batches.isEmpty) {
        if (scan.hasUnresolvedIssues) {
          GlassToast.show(
            context,
            '部分未完成导入记录暂不可读或格式异常，已保留原文件，请稍后重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }
        if (scan.hasDeferredWork) {
          GlassToast.show(
            context,
            '仍有导入正在处理或等待完成，已保留暂存文件',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        if (scan.legacyResponse) {
          GlassToast.show(
            context,
            '未发现可自动恢复的记录，已保留暂存文件供稍后重试',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        // Verified clean on native journals: recheck staging files with explicit error handling.
        final remainingStaging = await service.getPendingImportFilesDetailed();
        if (!mounted) return;
        if (remainingStaging.readFailed ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          GlassToast.show(
            context,
            '暂无法核实暂存目录状态，已保留待恢复入口，请稍后重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }
        if (remainingStaging.files.isEmpty) {
          store.clearPendingImportFiles();
          GlassToast.show(
            context,
            '未发现待恢复的导入记录',
            theme: theme,
            icon: Icons.check_circle_outline_rounded,
          );
        } else {
          store.setPendingImportBannerState(
            PendingImportBannerState(stagingFiles: remainingStaging.files),
          );
          GlassToast.show(
            context,
            '未发现待恢复照片，仍有孤立暂存可按需手动清理',
            theme: theme,
            icon: Icons.info_outline_rounded,
          );
        }
        return;
      }

      final activePaths = store.collectAllActiveMediaPaths();
      final seenPaths = <String>{};
      final unclaimedRecords = <ImportedPhotoRecord>[];
      final verifiedBatches = <MediaImportResult>[];
      var hasUnverifiedOwnership = false;

      final history = ImportReportHistoryStore.instance;
      final targets = <String>{};
      if (scan.batches.any((b) => b.batchId != null)) {
        await history.load();
        if (!mounted) return;
      }
      for (final batch in scan.batches) {
        if (batch.batchId != null) {
          final report = history.reports
              .where(
                (r) =>
                    r.batchId == batch.batchId &&
                    r.owns(batch.operationId ?? ''),
              )
              .firstOrNull;
          if (history.loadFailed ||
              report == null ||
              store.albumById(report.targetAlbumId) == null ||
              !_hasSharedRecoveryAuthorization(report.targetAlbumId) ||
              !report.matches(
                batch.operationId!,
                batch.chunkIndex,
                batch.attemptId,
                batch.sourceIndices,
              )) {
            hasUnverifiedOwnership = true;
            continue;
          }
          if (batch.photos.any((p) => !activePaths.contains(p.path))) {
            if (targets.isNotEmpty && !targets.contains(report.targetAlbumId)) {
              hasUnverifiedOwnership = true;
              continue;
            }
            targets.add(report.targetAlbumId);
          }
        }
        if (!_hasVerifiedBatchOwnership(batch)) {
          hasUnverifiedOwnership = true;
          continue;
        }
        verifiedBatches.add(batch);
        for (final photo in batch.photos) {
          final path = photo.path.trim();
          if (path.isEmpty ||
              activePaths.contains(path) ||
              !seenPaths.add(path)) {
            continue;
          }
          unclaimedRecords.add(photo);
        }
      }

      final hasRetainedPending =
          scan.hasUnresolvedIssues ||
          scan.hasDeferredWork ||
          scan.legacyResponse ||
          hasUnverifiedOwnership;

      if (verifiedBatches.isEmpty) {
        GlassToast.show(
          context,
          '检测到归属不明的导入记录，已保留原文件且未确认清理，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (unclaimedRecords.isEmpty) {
        final cleanlyPersisted = await _ensureLibraryCleanlyPersisted(store);
        if (!mounted) return;
        if (!cleanlyPersisted ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          GlassToast.show(
            context,
            '当前图库尚有未落盘更改或状态异常，已保留待恢复记录，请稍后重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }

        var allAcked = true;
        var ownershipConflict = false;
        var triageFailed = false;
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        for (final batch in verifiedBatches) {
          final batchOpId = batch.operationId!.trim();
          final compatible = batch.photos.every(
            (photo) =>
                _hasCompatibleCommittedOwnership(store, photo, batchOpId),
          );
          if (!compatible) {
            ownershipConflict = true;
            allAcked = false;
            continue;
          }
          if (store.isStorageFrozen ||
              store.hasUnpersistedChanges ||
              store.lastPersistenceErrorNotifier.value != null ||
              concurrentImportObserved ||
              coordinator.hasActiveOrQueuedWork) {
            allAcked = false;
            break;
          }
          if (store.usesDetailedStorage) {
            final attachedIds = _attachedPhotoIdsForRecoveryBatch(store, batch);
            if (attachedIds.isNotEmpty) {
              try {
                await ImportTriageStore.instance.recordOperationChunk(
                  operationId: batchOpId,
                  createdAtMs: nowMs,
                  photoIds: attachedIds,
                );
              } catch (_) {
                triageFailed = true;
                allAcked = false;
                continue;
              }
            }
          }
          final acked = await _confirmRecoveredImport(
            store,
            batch,
            () =>
                mounted &&
                !concurrentImportObserved &&
                !coordinator.hasActiveOrQueuedWork,
          );
          if (!acked) {
            allAcked = false;
          }
        }
        if (!mounted) return;

        if (!allAcked ||
            ownershipConflict ||
            triageFailed ||
            hasRetainedPending) {
          GlassToast.show(
            context,
            triageFailed
                ? '待整理状态尚未保存，已保留待恢复入口，请稍后重试'
                : (ownershipConflict
                      ? '部分记录归属未核实，已保留待恢复入口，请稍后重试'
                      : (!allAcked
                            ? '部分导入记录尚未完成确认，已保留待恢复入口，请稍后重试'
                            : '已核对可读记录，仍有未核实或暂不可读的导入已保留，请稍后重试')),
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }

        final remainingStaging = await service.getPendingImportFilesDetailed();
        if (!mounted) return;
        if (remainingStaging.readFailed ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          GlassToast.show(
            context,
            '导入记录已核对，但暂存目录读取失败，已保留入口供重试',
            theme: theme,
            icon: Icons.warning_amber_rounded,
          );
          return;
        }
        if (remainingStaging.files.isEmpty) {
          store.clearPendingImportFiles();
        } else {
          store.setPendingImportBannerState(
            PendingImportBannerState(stagingFiles: remainingStaging.files),
          );
        }
        GlassToast.show(
          context,
          '已完成导入记录核对',
          theme: theme,
          icon: Icons.check_circle_outline_rounded,
        );
        return;
      }

      String? targetAlbumId;
      if (targets.isNotEmpty) {
        targetAlbumId = targets.single;
      } else if (store.albums.isEmpty) {
        final created = await showCreateOrEditAlbumSheet(
          context,
          libraryStore: store,
          theme: theme,
        );
        targetAlbumId = created?.albumId;
      } else if (store.albums.length == 1 &&
          !_isSharedRecoveryAlbum(store.albums.first.albumId)) {
        targetAlbumId = store.albums.first.albumId;
      } else {
        targetAlbumId = await showMovePhotosSheet(
          context,
          libraryStore: store,
          theme: theme,
        );
      }
      if (targetAlbumId == null || !mounted ||
          GuestShowcaseLockController.instance.locked) {
        return;
      }

      if (!_hasSharedRecoveryAuthorization(targetAlbumId)) {
        GlassToast.show(
          context,
          '当前无法自动转入未经授权的共享相册，请先新建或选择本机相册',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (!store.isLoaded ||
          store.loadFailed ||
          store.isStorageFrozen ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '当前图库暂不可写或有新导入进行中，已保留未完成的导入记录，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      await store.addPhotosToAlbum(targetAlbumId, unclaimedRecords);
      if (!mounted) return;

      var persisted = false;
      try {
        await store.flushChanges();
        if (!store.isLoaded ||
            store.loadFailed ||
            store.isStorageFrozen ||
            store.hasUnpersistedChanges ||
            store.lastPersistenceErrorNotifier.value != null) {
          throw StateError('Imported photos were not durably saved');
        }
        final activeRecords = unclaimedRecords
            .where((photo) => !store.isPhotoPathDeletedOrPending(photo.path))
            .toList(growable: false);
        if (activeRecords.isNotEmpty &&
            !activeRecords.every(
              (photo) => store.containsPhotoPath(photo.path),
            )) {
          throw StateError('Missing an imported photo reference');
        }
        persisted = true;
      } catch (_) {
        persisted = false;
      }
      if (!persisted) {
        if (mounted) {
          GlassToast.show(
            context,
            '照片尚未保存，可从「继续上次导入」重试。',
            theme: theme,
            icon: Icons.warning_amber_rounded,
            duration: const Duration(milliseconds: 2200),
          );
        }
        return;
      }

      var allAcked = true;
      var triageFailed = false;
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      for (final batch in verifiedBatches) {
        final batchOpId = batch.operationId!.trim();
        final compatible = batch.photos.every(
          (photo) => _hasCompatibleCommittedOwnership(store, photo, batchOpId),
        );
        if (!compatible ||
            store.hasUnpersistedChanges ||
            store.isStorageFrozen ||
            store.lastPersistenceErrorNotifier.value != null ||
            concurrentImportObserved ||
            coordinator.hasActiveOrQueuedWork) {
          allAcked = false;
          continue;
        }
        if (store.usesDetailedStorage) {
          final attachedIds = _attachedPhotoIdsForRecoveryBatch(store, batch);
          if (attachedIds.isNotEmpty) {
            try {
              await ImportTriageStore.instance.recordOperationChunk(
                operationId: batchOpId,
                createdAtMs: nowMs,
                photoIds: attachedIds,
              );
            } catch (_) {
              triageFailed = true;
              allAcked = false;
              continue;
            }
          }
        }
        final acked = await _confirmRecoveredImport(
          store,
          batch,
          () =>
              mounted &&
              !concurrentImportObserved &&
              !coordinator.hasActiveOrQueuedWork,
        );
        if (!acked) {
          allAcked = false;
        }
      }
      if (!mounted) return;

      if (!allAcked || triageFailed || hasRetainedPending) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          triageFailed
              ? '已恢复导入 ${unclaimedRecords.length} 张照片，但待整理未落盘，已保留待恢复入口'
              : (!allAcked
                    ? '已恢复导入 ${unclaimedRecords.length} 张照片，部分记录待确认可稍后重试'
                    : '已恢复导入 ${unclaimedRecords.length} 张照片，另有未核实记录已保留'),
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      final remainingStaging = await service.getPendingImportFilesDetailed();
      if (!mounted) return;
      if (remainingStaging.readFailed ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        V3HapticsBridge.trigger('heart_bloom');
        GlassToast.show(
          context,
          '已恢复导入 ${unclaimedRecords.length} 张照片，暂存目录待稍后复核',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      if (remainingStaging.files.isEmpty) {
        store.clearPendingImportFiles();
      } else {
        store.setPendingImportBannerState(
          PendingImportBannerState(stagingFiles: remainingStaging.files),
        );
      }
      V3HapticsBridge.trigger('heart_bloom');
      GlassToast.show(
        context,
        '已恢复导入 ${unclaimedRecords.length} 张照片',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
    } finally {
      coordinator.stateListenable.removeListener(onCoordinatorChanged);
      _pendingImportActionBusy[this] = false;
    }
  }

  Future<void> _handleDismissPendingImports(AdaptivePhotoTheme theme) async {
    if (_pendingImportActionBusy[this] == true ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final store = widget.libraryStore;
    final coordinator = BackgroundImportCoordinator.instance;
    if (!store.isLoaded ||
        store.loadFailed ||
        store.isStorageFrozen ||
        coordinator.hasActiveOrQueuedWork) {
      GlassToast.show(
        context,
        '当前有导入或存储维护进行中，暂不可清理暂存文件',
        theme: theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }

    _pendingImportActionBusy[this] = true;
    var concurrentImportObserved = coordinator.hasActiveOrQueuedWork;
    void onCoordinatorChanged() {
      if (coordinator.hasActiveOrQueuedWork || coordinator.state.isActive) {
        concurrentImportObserved = true;
      }
    }

    coordinator.stateListenable.addListener(onCoordinatorChanged);
    try {
      final service = MediaImportService.instance;
      final scan = await service.listPendingImportsDetailed();
      if (!mounted) return;

      if (!scan.isVerifiedClean) {
        GlassToast.show(
          context,
          '仍有待恢复、暂不可读或处理中的导入记录，已保留原文件，请先重试恢复',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      if (!store.isLoaded ||
          store.loadFailed ||
          store.isStorageFrozen ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '当前有导入或存储维护进行中，暂不可清理暂存文件',
          theme: theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }

      final cleared = await service.clearPendingImportFiles().catchError(
        (Object _) => false,
      );
      if (!mounted) return;
      if (!cleared) {
        GlassToast.show(
          context,
          '暂存清理未完成，已保留待恢复入口，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      final remainingStaging = await service.getPendingImportFilesDetailed();
      if (!mounted) return;
      if (remainingStaging.readFailed ||
          concurrentImportObserved ||
          coordinator.hasActiveOrQueuedWork) {
        GlassToast.show(
          context,
          '暂无法核实清理结果，已保留待恢复入口，请稍后重试',
          theme: theme,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }
      if (remainingStaging.files.isEmpty) {
        store.clearPendingImportFiles();
      } else {
        store.setPendingImportBannerState(
          PendingImportBannerState(stagingFiles: remainingStaging.files),
        );
      }
    } finally {
      coordinator.stateListenable.removeListener(onCoordinatorChanged);
      _pendingImportActionBusy[this] = false;
    }
  }

  String _formatPendingImportBannerText(PendingImportBannerState banner) {
    if (banner.scanFailed || banner.unverifiedIssueCount > 0) {
      if (banner.recoverablePhotoCount > 0) {
        return '检测到 ${banner.recoverablePhotoCount} 张待恢复照片及未核实导入记录';
      }
      return '检测到未核实或暂不可读的导入记录，可点击继续重试';
    }
    if (banner.recoverablePhotoCount > 0) {
      return '检测到 ${banner.recoverablePhotoCount} 张未完成的待恢复导入照片';
    }
    if (banner.pendingConfirmation) {
      return '有导入记录等待确认，点击继续核对';
    }
    if (banner.inProgressCount > 0) {
      return '检测到正在处理或等待完成的导入记录';
    }
    return '检测到 ${banner.stagingFiles.length} 个未完成的导入暂存文件';
  }

  Widget _buildSystemStatusBanners(
    AdaptivePhotoTheme theme, {
    required AppWindowSpec windowSpec,
  }) {
    final CouplePresencePresentationMode presenceMode =
        (windowSpec.isPhoneLandscape ||
            (!windowSpec.isTabletDevice && windowSpec.isCompactHeight))
        ? CouplePresencePresentationMode.compactOverlayBelow
        : CouplePresencePresentationMode.inlineExpand;
    // CouplePresenceBouncyPill 内部自带单层 AnimatedBuilder(store)，未配对时返回 0px SizedBox.shrink()；
    // 这里移除冗余外层 AnimatedBuilder(coupleStore)，阻断双人同步心跳反复重建错误/导入横幅。
    final Widget? presencePill = !windowSpec.useLeftNavRail
        ? _buildCouplePresencePill(
            theme,
            mode: presenceMode,
            requirePairedNow: false,
          )
        : null;

    return ValueListenableBuilder<String?>(
      valueListenable: widget.libraryStore.lastPersistenceErrorNotifier,
      builder: (context, errorCode, _) {
        return ValueListenableBuilder<PendingImportBannerState>(
          valueListenable: widget.libraryStore.pendingImportBannerNotifier,
          builder: (context, pendingBanner, _) {
            final hasError = errorCode != null && errorCode.trim().isNotEmpty;
            final hasPending = pendingBanner.hasPendingWork;
            if (!hasError && !hasPending) {
              return presencePill ?? const SizedBox.shrink();
            }
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                ?presencePill,
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (hasError)
                        Container(
                          key: const Key('home_persistence_error_banner'),
                          margin: EdgeInsets.only(
                            bottom: hasPending ? 6 : 0,
                          ),
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.dangerColor.withValues(
                              alpha: theme.isLight ? 0.10 : 0.18,
                            ),
                            border: Border.all(
                              color: theme.dangerColor.withValues(alpha: 0.40),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.warning_amber_rounded,
                                size: 16,
                                color: theme.dangerColor,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  DiagnosticLogService.describeStructuredError(
                                    errorCode,
                                  ),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.8,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ),
                              Semantics(
                                button: true,
                                excludeSemantics: true,
                                label: '关闭错误提示',
                                child: GestureDetector(
                                  key: const Key(
                                    'home_persistence_error_dismiss_btn',
                                  ),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: widget
                                      .libraryStore
                                      .clearPersistenceError,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minWidth: 44,
                                      minHeight: 44,
                                    ),
                                    child: Center(
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 16,
                                        color: theme.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      if (hasPending)
                        Container(
                          key: const Key('home_pending_imports_banner'),
                          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.accent.withValues(
                              alpha: theme.isLight ? 0.10 : 0.16,
                            ),
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.35),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                Icons.history_rounded,
                                size: 16,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _formatPendingImportBannerText(pendingBanner),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: AppTheme.secondaryMetaStyle.copyWith(
                                    fontSize: 11.8,
                                    color: theme.textPrimary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              SpringPressable(
                                key: const Key(
                                  'home_pending_imports_resume_btn',
                                ),
                                onTap: () => _handleResumePendingImports(theme),
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.accent,
                                  ),
                                  child: Text(
                                    '继续',
                                    style: AppTheme.secondaryMetaStyle.copyWith(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: theme.onAccent,
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Semantics(
                                button: true,
                                label: '忽略未完成导入',
                                child: GestureDetector(
                                  key: const Key(
                                    'home_pending_imports_dismiss_btn',
                                  ),
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => unawaited(
                                    _handleDismissPendingImports(theme),
                                  ),
                                  child: Padding(
                                    padding: const EdgeInsets.all(5),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: theme.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        );
      },
    );
  }

}
