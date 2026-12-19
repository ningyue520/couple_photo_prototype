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

  Future<void> _handleResumePendingImports(AdaptivePhotoTheme theme) async {
    final service = MediaImportService.instance;
    List<MediaImportResult> pendingBatches = const <MediaImportResult>[];
    try {
      pendingBatches = await service.listPendingImports();
    } on PlatformException {
      pendingBatches = const <MediaImportResult>[];
    } on FormatException {
      pendingBatches = const <MediaImportResult>[];
    }
    if (!mounted) return;

    final store = widget.libraryStore;
    final activePaths = store.collectAllActiveMediaPaths();
    final seenPaths = <String>{};
    final unclaimedRecords = <ImportedPhotoRecord>[];
    final allOperationIds = <String>{};

    for (final batch in pendingBatches) {
      final batchOpId = batch.operationId?.trim();
      if (batchOpId != null && batchOpId.isNotEmpty) {
        allOperationIds.add(batchOpId);
      }
      for (final photo in batch.photos) {
        final opId = photo.operationId?.trim();
        if (opId != null && opId.isNotEmpty) {
          allOperationIds.add(opId);
        }
        final path = photo.path.trim();
        if (path.isEmpty ||
            activePaths.contains(path) ||
            !seenPaths.add(path)) {
          continue;
        }
        unclaimedRecords.add(photo);
      }
    }

    if (unclaimedRecords.isEmpty) {
      for (final opId in allOperationIds) {
        await service.acknowledgeImport(opId).catchError((Object _) => false);
      }
      await service.clearPendingImportFiles().catchError((Object _) => false);
      store.clearPendingImportFiles();
      if (!mounted) return;
      GlassToast.show(
        context,
        '未完成的导入暂存已自动清理',
        theme: theme,
        icon: Icons.check_circle_outline_rounded,
      );
      return;
    }

    String? targetAlbumId;
    if (store.albums.isEmpty) {
      final created = await showCreateOrEditAlbumSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
      targetAlbumId = created?.albumId;
    } else if (store.albums.length == 1) {
      targetAlbumId = store.albums.first.albumId;
    } else {
      targetAlbumId = await showMovePhotosSheet(
        context,
        libraryStore: store,
        theme: theme,
      );
    }
    if (targetAlbumId == null || !mounted) return;

    await store.addPhotosToAlbum(targetAlbumId, unclaimedRecords);
    if (!mounted) return;
    final saved = await saveImportedPhotos(
      context,
      store,
      unclaimedRecords,
      theme: theme,
    );
    if (!saved || !mounted) return;

    final acknowledgedInSave = unclaimedRecords
        .map((photo) => photo.operationId)
        .nonNulls
        .toSet();
    for (final opId in allOperationIds) {
      if (!acknowledgedInSave.contains(opId)) {
        await service.acknowledgeImport(opId).catchError((Object _) => false);
      }
    }
    await service.clearPendingImportFiles().catchError((Object _) => false);
    store.clearPendingImportFiles();
    if (!mounted) return;
    V3HapticsBridge.trigger('heart_bloom');
    GlassToast.show(
      context,
      '已恢复导入 ${unclaimedRecords.length} 张照片',
      theme: theme,
      icon: Icons.check_circle_outline_rounded,
    );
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
        return ValueListenableBuilder<List<String>>(
          valueListenable: widget.libraryStore.pendingImportFilesNotifier,
          builder: (context, pendingFiles, _) {
            final hasError = errorCode != null && errorCode.trim().isNotEmpty;
            final hasPending = pendingFiles.isNotEmpty;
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
                                  '检测到 ${pendingFiles.length} 个未完成的导入暂存文件',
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
                                  onTap: () {
                                    widget.libraryStore
                                        .clearPendingImportFiles();
                                    unawaited(
                                      MediaImportService.instance
                                          .clearPendingImportFiles()
                                          .catchError((Object _) => false),
                                    );
                                  },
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
