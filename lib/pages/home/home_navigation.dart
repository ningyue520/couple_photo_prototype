part of '../home_shell_page.dart';

extension _HomeNavigation on _HomeShellPageState {
  bool _canEnterAutomaticClock() {
    if (!mounted || !_homeIsResumed || _clockAlbumFlowBusy ||
        GuestShowcaseLockController.instance.locked ||
        _activeTab != HomeTab.albums || ModalRoute.of(context)?.isCurrent != true ||
        _isVaultBusy || _importFlowBusy || _createAlbumBusy ||
        _handlingDeepLink || _handlingLaunchIntent || _handlingEnvelopeUri ||
        _dueCapsuleDialogOpen || _openingMomentsDayCapsule ||
        _openingCoupleCenter || _openingAnniversaryHub || _milestonesPageOpen ||
        _openingPhotoViewer || _openingCoViewFromPresence ||
        _plusMenuExpanded.value || _presencePillController.isExpanded ||
        _dockDimmed.value) {
      return false;
    }
    return VaultScope.readMaybeOf(context)?.isUnlocked != true;
  }

  void _closeAutomaticClock() {
    final route = _automaticClockRoute;
    _automaticClockRoute = null;
    if (route != null && route.isActive) {
      route.navigator?.removeRoute(route);
    }
    _chargingIdleClock.reset();
  }

  void _openAutomaticClock() {
    if (!_canEnterAutomaticClock()) return;
    final theme = _resolveCurrentTheme(
      _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
    );
    _clockAlbumFlowBusy = true;
    final route = GalleryPageRoute<void>(
      enableSwipeBack: false,
      builder: (_) => Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => _closeAutomaticClock(),
        child: AbsorbPointer(
          child: TabletClockAlbumPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            theme: theme,
            coupleSpaceStore: _activeCoupleSpaceStore,
            coupleLibraryBridge: widget.coupleLibraryBridge,
          ),
        ),
      ),
    );
    _automaticClockRoute = route;
    unawaited(Navigator.of(context).push<void>(route).whenComplete(() {
      if (identical(_automaticClockRoute, route)) _automaticClockRoute = null;
      _clockAlbumFlowBusy = false;
      _chargingIdleClock.reset();
    }));
  }

  List<String> _categoryTabs(AlbumLibraryStore store) =>
      <String>['全部', ...store.categories];

  void _handleScrollDelta(double delta, double pixels) {
    if (delta.abs() > 26 && OfflineVisionService.instance.isRunning) {
      if (!_visionPausedForScroll) {
        _visionPausedForScroll = true;
        unawaited(OfflineVisionService.instance.pause());
      }
      _visionResumeTimer?.cancel();
      _visionResumeTimer = Timer(const Duration(milliseconds: 800), () {
        _visionResumeTimer = null;
        if (!mounted || !_visionPausedForScroll) return;
        _visionPausedForScroll = false;
        unawaited(OfflineVisionService.instance.resume());
      });
    }
    if (delta > 6 && pixels > 40) {
      if (!_plusMenuExpanded.value && !_dockDimmed.value && mounted) {
        _dockDimmed.value = true;
      }
      if (!_plusMenuExpanded.value) {
        _scheduleDockRestore();
      }
    } else if (delta < -6) {
      if (_dockDimmed.value && mounted) {
        _dockDimmed.value = false;
      }
      _dockRestoreTimer?.cancel();
    } else if (_dockDimmed.value) {
      _scheduleDockRestore();
    }
  }

  void _scheduleDockRestore() {
    _dockRestoreTimer?.cancel();
    _dockRestoreTimer = Timer(const Duration(milliseconds: 280), () {
      if (mounted && _dockDimmed.value) {
        _dockDimmed.value = false;
      }
    });
  }

  void _selectCategoryTab(String category) {
    final tabs = _categoryTabs(widget.libraryStore);
    final idx = tabs.indexOf(category);
    if (idx < 0) return;

    if (_selectedCategory != category) {
      _selectedCategoryNotifier.value = category;
      _applyState(() => _selectedCategory = category);
    }
  }

  String _compositeKey(LibraryPhotoEntry entry) =>
      '${entry.album.albumId}::${entry.photo.id}';

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    return store.effectiveGalleryTheme(
      platformBrightness: _currentPlatformBrightness,
    );
  }

  AdaptivePhotoTheme _resolveThemeForCategory(
    String category,
    ThemeAtmosphere atmosphere,
  ) {
    final store = widget.libraryStore;
    final themeId = _effectiveThemeId(store);
    final ambient = store.ambientTintEnabled;
    final list = store.albumsForCategory(category);
    for (final album in list) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: themeId,
          ambientTintEnabled: ambient,
        );
      }
    }
    for (final album in store.albums) {
      if (album.coverPhotoOrNull != null) {
        return AdaptivePhotoTheme.fromAlbumWithPack(
          album,
          themeId: themeId,
          ambientTintEnabled: ambient,
        );
      }
    }
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  AdaptivePhotoTheme _resolveCurrentTheme(
    List<LibraryPhotoEntry> filteredEntries, {
    double? categoryPage,
  }) {
    final store = widget.libraryStore;
    final atmosphere = store.themeAtmosphere;
    final themeId = _effectiveThemeId(store);
    final ambient = store.ambientTintEnabled;

    if (_activeTab == HomeTab.albums) {
      final tabs = _categoryTabs(store);
      if (tabs.isEmpty) {
        return AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
      }
      final maxIdx = (tabs.length - 1).toDouble();
      final double fallbackIdx = tabs.indexOf(_selectedCategory).clamp(0, tabs.length - 1).toDouble();
      final pos = (categoryPage ?? fallbackIdx).clamp(0.0, maxIdx);
      final idxA = pos.floor();
      final idxB = pos.ceil().clamp(0, tabs.length - 1);
      final t = pos - idxA;
      final themeA = _resolveThemeForCategory(tabs[idxA], atmosphere);
      if (idxA == idxB || t <= 0.001) {
        return themeA;
      }
      final themeB = _resolveThemeForCategory(tabs[idxB], atmosphere);
      return AdaptivePhotoTheme.lerp(themeA, themeB, t);
    }

    if (filteredEntries.isNotEmpty) {
      return AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        photo: filteredEntries.first.photo,
        ambientTintEnabled: ambient,
      );
    }
    final all = store.allPhotoEntries();
    if (all.isNotEmpty) {
      return AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        photo: all.first.photo,
        ambientTintEnabled: ambient,
      );
    }
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: false,
    );
  }

  List<LibraryPhotoEntry> _filteredTimelineEntries(
    List<LibraryPhotoEntry> all, {
    TimelineFilter? filterOverride,
  }) {
    final activeFilter = filterOverride ?? _timelineFilter;
    final int libRev = widget.libraryStore.libraryRevision;
    final int intRev = widget.interactionStore.interactionRevision;
    if (libRev != _timelineCacheLibRev || !identical(all, _timelineCacheAllRef)) {
      _timelineFilterCache.clear();
      _timelineCacheLibRev = libRev;
      _timelineCacheIntRev = intRev;
      _timelineCacheAllRef = all;
    } else if (intRev != _timelineCacheIntRev) {
      _timelineFilterCache.remove(TimelineFilter.hearts);
      _timelineFilterCache.remove(TimelineFilter.whispers);
      _timelineCacheIntRev = intRev;
    }

    final cached = _timelineFilterCache[activeFilter];
    if (cached != null) return cached;

    final List<LibraryPhotoEntry> computed;
    switch (activeFilter) {
      case TimelineFilter.all:
        computed = all;
      case TimelineFilter.coupleTogether:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          widget.libraryStore.publicCouplePhotos(),
        );
      case TimelineFilter.motion:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          all.where((entry) => entry.photo.isMotion),
        );
      case TimelineFilter.still:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          all.where((entry) => !entry.photo.isMotion),
        );
      case TimelineFilter.hearts:
        final liked = all.where((entry) {
          final total = entry.photo.initialHearts +
              widget.interactionStore.extraHeartsFor(entry.photo.id);
          return total >= 2;
        });
        // 仅展示手动点过心（总心动 >= 2）的照片；暂无时保持空态可预期
        computed = List<LibraryPhotoEntry>.unmodifiable(liked);
      case TimelineFilter.whispers:
        computed = List<LibraryPhotoEntry>.unmodifiable(
          all.where(
            (entry) => widget.interactionStore.whispersFor(entry.photo).isNotEmpty,
          ),
        );
    }
    _timelineFilterCache[activeFilter] = computed;
    return computed;
  }

  void _openThemePaletteSheet(AdaptivePhotoTheme theme) {
    _collapseTransientHomeOverlays();
    showThemePaletteSheet(
      context,
      libraryStore: widget.libraryStore,
      theme: theme,
    );
  }

  void _openSearchSheet(AdaptivePhotoTheme theme) {
    _collapseTransientHomeOverlays();
    showMemorySearchSheet(
      context,
      coupleSpaceStore: _activeCoupleSpaceStore,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      theme: theme,
      onOpenAlbum: _openAlbum,
      onOpenPhoto: (entries, index) {
        _openPhotoEntriesViewer(entries, index, resolveRect: null);
      },
      onOpenMotionMoments: _openMotionMoments,
    );
  }

  Future<void> _openAlbum(AlbumModel album) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => AlbumPage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
          coupleLibraryBridge: widget.coupleLibraryBridge,
          onManageCoupleSpace: () {
            if (!mounted) return;
            final theme = AdaptivePhotoTheme.fromGalleryTheme(
              themeId: _effectiveThemeId(widget.libraryStore),
              ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
            );
            unawaited(_openCoupleSpaceHub(theme));
          },
        ),
      ),
    );
  }

  Future<void> _openMotionMoments() async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => MotionMomentsPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          coupleSpaceStore: _activeCoupleSpaceStore,
        ),
      ),
    );
  }

  Future<void> _openTrashBin() async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      GalleryPageRoute<void>(
        builder: (_) => TrashBinPage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _openTabletClockAlbum(AdaptivePhotoTheme theme) async {
    if (_clockAlbumFlowBusy || !mounted) return;
    _clockAlbumFlowBusy = true;
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    try {
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          enableSwipeBack: false,
          builder: (_) => TabletClockAlbumPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            theme: theme,
            coupleSpaceStore: _activeCoupleSpaceStore,
            coupleLibraryBridge: widget.coupleLibraryBridge,
          ),
        ),
      );
    } finally {
      _clockAlbumFlowBusy = false;
    }
  }

  Future<void> _openVaultEntry(
    AdaptivePhotoTheme theme, {
    bool popOnUnlock = false,
  }) async {
    _collapseTransientHomeOverlays();
    unawaited(RecentMemorySearches.clear());
    final vaultStore = VaultScope.readMaybeOf(context);
    await Navigator.of(context).push<bool>(
      GalleryPageRoute<bool>(
        builder: (_) => VaultGatePage(
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          vaultStore: vaultStore,
          popOnUnlock: popOnUnlock,
        ),
      ),
    );
  }

  Future<void> _openQuickTriageForAlbum(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '请先往这本相册里添加照片哦',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final result = await Navigator.of(context).push<QuickTriageResult?>(
      GalleryPageRoute<QuickTriageResult?>(
        builder: (_) => QuickTriagePage(
          albumId: album.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
        ),
      ),
    );
    if (!mounted || result == null || !result.hasDeletedBatch) return;
    _showSoftDeleteUndoSnackBar(
      message: '已将 ${result.deletedCount} 张照片移入最近删除（保留 30 天）',
      batchId: result.deletedBatchId!,
      theme: theme,
    );
  }

  String _describeTrashFailure(
    Object error, {
    required String fallback,
  }) {
    if (error is AlbumDeletionException) {
      final cause = error.cause;
      if (cause is PlatformException) {
        return DiagnosticLogService.describeStructuredError(cause.code);
      }
      if (cause is StorageFreezeException) {
        final msg = cause.message.trim();
        if (msg.isNotEmpty) return msg;
      }
    } else if (error is PlatformException) {
      return DiagnosticLogService.describeStructuredError(error.code);
    } else if (error is StorageFreezeException) {
      final msg = error.message.trim();
      if (msg.isNotEmpty) return msg;
    }
    final persistCode = widget.libraryStore.lastPersistenceErrorNotifier.value;
    if (persistCode != null && persistCode.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(persistCode);
    }
    return fallback;
  }

  void _showSoftDeleteUndoSnackBar({
    required String message,
    required String batchId,
    required AdaptivePhotoTheme theme,
    String? undoSuccessMessage,
  }) {
    if (!mounted) return;
    var undoRunning = false;
    GlassToast.show(
      context,
      message,
      theme: theme,
      icon: Icons.delete_outline_rounded,
      duration: const Duration(seconds: 5),
      toastKey: const Key('trash_undo_snackbar'),
      actionKey: const Key('trash_undo_action_btn'),
      actionLabel: '撤销',
      onAction: () {
        if (undoRunning) return;
        undoRunning = true;
        unawaited(
          () async {
            try {
              final restored = await widget.libraryStore.restoreTrashBatch(
                batchId,
              );
              if (!mounted) return;
              if (restored > 0) {
                V3HapticsBridge.trigger('heart_bloom');
                GlassToast.show(
                  context,
                  undoSuccessMessage ?? '已撤销删除，恢复 $restored 张照片',
                  theme: theme,
                  icon: Icons.restore_rounded,
                );
              } else {
                GlassToast.show(
                  context,
                  '该项目已恢复或不在回收站中',
                  theme: theme,
                  icon: Icons.info_outline_rounded,
                );
              }
            } catch (error) {
              if (!mounted) return;
              final reason = _describeTrashFailure(
                error,
                fallback: '撤销恢复失败，请稍后重试或前往最近删除恢复',
              );
              GlassToast.show(
                context,
                reason.contains('恢复')
                    ? reason
                    : '撤销恢复失败（$reason），请稍后重试或前往最近删除恢复',
                theme: theme,
                icon: Icons.error_outline_rounded,
              );
            } finally {
              undoRunning = false;
            }
          }(),
        );
      },
    );
  }

  bool get _isCouplePaired => _activeCoupleSpaceStore?.isPaired == true;

  String? get _pairedSelfDisplayName {
    if (!_isCouplePaired) return null;
    final name = _activeCoupleSpaceStore?.space.me?.displayName.trim();
    return (name != null && name.isNotEmpty) ? name : null;
  }

  String? get _pairedPartnerDisplayName {
    if (!_isCouplePaired) return null;
    final name = _activeCoupleSpaceStore?.space.partner?.displayName.trim();
    return (name != null && name.isNotEmpty) ? name : null;
  }

  String _resolveDisplayProfileLabel(AlbumLibraryStore store) {
    final bool isPaired = _isCouplePaired;
    return store.displayProfileLabel(
      isPaired: isPaired,
      selfNameOverride: isPaired ? _pairedSelfDisplayName : null,
      partnerNameOverride: isPaired ? _pairedPartnerDisplayName : null,
    );
  }

  Future<void> _openCoupleAnniversaryHub(
    AdaptivePhotoTheme theme, {
    required CoupleHubTab initialTab,
    bool openedFromMilestones = false,
  }) async {
    if (!mounted || _openingAnniversaryHub) return;
    _collapseTransientHomeOverlays();
    _openingAnniversaryHub = true;
    try {
      final coupleStore = _activeCoupleSpaceStore;
      final bool isPaired = coupleStore?.isPaired == true;
      final bool disallowPushMilestones =
          openedFromMilestones || _milestonesPageOpen;
      await showCoupleAnniversarySheet(
        context,
        libraryStore: widget.libraryStore,
        theme: theme,
        initialTab: initialTab,
        ritualsStore: _effectiveRitualsStore,
        isPaired: isPaired,
        pairedSelfName: isPaired ? _pairedSelfDisplayName : null,
        pairedPartnerName: isPaired ? _pairedPartnerDisplayName : null,
        onOpenCoupleSpace: () => _openCoupleSpaceHub(theme),
        onOpenMilestones: disallowPushMilestones
            ? () {}
            : () => unawaited(_openMilestones()),
        onProfileSaved: (selfName, partnerName) {
          final activeStore = _activeCoupleSpaceStore;
          if (activeStore == null || !activeStore.isPaired) return;
          if (selfName.trim().isNotEmpty) {
            activeStore.updateMyDisplayName(selfName);
          }
          if (partnerName != null && partnerName.trim().isNotEmpty) {
            activeStore.updatePartnerDisplayNameLocal(partnerName);
          }
        },
      );
    } finally {
      _openingAnniversaryHub = false;
    }
  }

  LibraryPhotoEntry? _findPhotoEntryById(
    String photoId, {
    String? preferredAlbumId,
  }) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return null;
    final coupleStore = _activeCoupleSpaceStore;
    final String canonicalId =
        coupleStore?.mergeEngine.resolveCanonicalPhotoId(cleanId) ?? cleanId;
    final Set<String> candidateIds = <String>{cleanId, canonicalId};

    if (preferredAlbumId != null && preferredAlbumId.trim().isNotEmpty) {
      final preferredAlbum = widget.libraryStore.albumById(
        preferredAlbumId.trim(),
      );
      if (preferredAlbum != null) {
        for (final photo in preferredAlbum.photos) {
          final photoCanonical =
              coupleStore?.mergeEngine.resolveCanonicalPhotoId(photo.id) ??
              photo.id;
          if (candidateIds.contains(photo.id) ||
              candidateIds.contains(photoCanonical)) {
            return LibraryPhotoEntry(album: preferredAlbum, photo: photo);
          }
        }
      }
    }

    for (final entry in widget.libraryStore.allPhotoEntries()) {
      final photoCanonical =
          coupleStore?.mergeEngine.resolveCanonicalPhotoId(entry.photo.id) ??
          entry.photo.id;
      if (candidateIds.contains(entry.photo.id) ||
          candidateIds.contains(photoCanonical)) {
        return entry;
      }
    }
    return null;
  }

  Widget _buildCouplePhotoImage(
    BuildContext context,
    String photoId,
    AdaptivePhotoTheme theme, {
    required PhotoDecodeTier tier,
    double? logicalWidth,
  }) {
    final entry = _findPhotoEntryById(photoId);
    if (entry == null) {
      return ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.photo_outlined,
            size: tier == PhotoDecodeTier.microGrid ? 18 : 28,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      );
    }
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double width =
        logicalWidth ??
        (tier == PhotoDecodeTier.microGrid
            ? 96.0
            : MediaQuery.sizeOf(context).width * 0.72);
    return Image(
      image: PhotoImageProviders.stillForTier(
        entry.photo.assetPath,
        tier: tier,
        logicalScreenWidth: width,
        devicePixelRatio: dpr,
        isAnimated: entry.photo.isAnimatedImage,
        sha256: entry.photo.sha256,
      ),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => ColoredBox(
        color: theme.surfaceSecondary,
        child: Center(
          child: Icon(
            Icons.broken_image_outlined,
            size: tier == PhotoDecodeTier.microGrid ? 18 : 26,
            color: theme.textSecondary.withValues(alpha: 0.72),
          ),
        ),
      ),
    );
  }

  bool _isPhotoInTrash(String photoId) {
    final cleanId = photoId.trim();
    if (cleanId.isEmpty) return false;
    final coupleStore = _activeCoupleSpaceStore;
    final String canonicalId =
        coupleStore?.mergeEngine.resolveCanonicalPhotoId(cleanId) ?? cleanId;
    final Set<String> candidateIds = <String>{cleanId, canonicalId};
    for (final trashItem in widget.libraryStore.trashItems) {
      for (final photo in trashItem.allPhotos) {
        final photoCanonical =
            coupleStore?.mergeEngine.resolveCanonicalPhotoId(photo.id) ??
            photo.id;
        if (candidateIds.contains(photo.id) ||
            candidateIds.contains(photoCanonical)) {
          return true;
        }
      }
    }
    return false;
  }

  Future<void> _openPhotoById(
    String photoId,
    AdaptivePhotoTheme theme, {
    bool initialCoViewing = false,
    String? preferredAlbumId,
  }) async {
    if (!mounted || _openingPhotoViewer) return;
    _openingPhotoViewer = true;
    try {
      final entry = _findPhotoEntryById(
        photoId,
        preferredAlbumId: preferredAlbumId,
      );
      if (entry != null) {
        final album =
            widget.libraryStore.albumById(entry.album.albumId) ?? entry.album;
        final albumEntries = album.photos
            .map((photo) => LibraryPhotoEntry(album: album, photo: photo))
            .toList(growable: false);
        final idx = albumEntries.indexWhere(
          (e) => e.photo.id == entry.photo.id,
        );
        if (albumEntries.isNotEmpty) {
          await _openPhotoEntriesViewer(
            albumEntries,
            idx >= 0 ? idx : 0,
            resolveRect: null,
            initialCoViewing: initialCoViewing,
          );
          return;
        }
      }
      // 同屏共看模式下找不到目标照片时，严禁静默打开相册第 0 张反向劫持伴侣视角！
      if (initialCoViewing) {
        final bool inTrash = _isPhotoInTrash(photoId);
        if (mounted) {
          GlassToast.show(
            context,
            inTrash
                ? '该照片已移入回收站，暂无法同屏共看'
                : '该照片尚未同步到本机，稍候同步完成后再试',
            theme: theme,
            icon: inTrash ? Icons.delete_outline_rounded : Icons.sync_rounded,
          );
        }
        return;
      }
      if (preferredAlbumId != null && preferredAlbumId.trim().isNotEmpty) {
        final album = widget.libraryStore.albumById(preferredAlbumId.trim());
        if (album != null) {
          if (album.photos.isNotEmpty) {
            final albumEntries = album.photos
                .map((photo) => LibraryPhotoEntry(album: album, photo: photo))
                .toList(growable: false);
            await _openPhotoEntriesViewer(
              albumEntries,
              0,
              resolveRect: null,
              initialCoViewing: false,
            );
            return;
          }
          await _openAlbum(album);
          return;
        }
      }
      if (mounted) {
        GlassToast.show(
          context,
          '这张照片正在同步到本地，稍候片刻即可一起翻看',
          theme: theme,
          icon: Icons.sync_rounded,
        );
      }
    } finally {
      _openingPhotoViewer = false;
    }
  }

  Future<void> _joinPartnerCoView(
    CoViewState coView,
    AdaptivePhotoTheme theme,
  ) async {
    _collapseTransientHomeOverlays();
    V3HapticsBridge.trigger('light_tap');
    await _openPhotoById(
      coView.activePhotoId,
      theme,
      initialCoViewing: true,
      preferredAlbumId: coView.activeAlbumId,
    );
  }

  Future<MatchTriageAlbumCreateResult> _createMatchedAlbumFromTriage(
    List<String> photoIds, {
    String? sourceAlbumTitle,
  }) async {
    if (_triageMutationBusy) {
      return const MatchTriageAlbumCreateResult(
        savedCount: 0,
        errorMessage: '正在处理上一项操作，请稍候重试',
      );
    }
    _triageMutationBusy = true;
    try {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final selectedPhotos = <PhotoItem>[];
      final seenPaths = <String>{};
      for (int i = 0; i < photoIds.length; i++) {
        final entry = _findPhotoEntryById(photoIds[i]);
        if (entry == null) continue;
        if (!seenPaths.add(entry.photo.assetPath)) continue;
        selectedPhotos.add(
          entry.photo.copyWith(id: '${entry.photo.id}_match_${nowMs}_$i'),
        );
      }
      if (selectedPhotos.isEmpty) {
        return const MatchTriageAlbumCreateResult(
          savedCount: 0,
          errorMessage: '未找到可保存的本地照片，请稍后重试',
        );
      }
      final cleanSource = sourceAlbumTitle?.trim() ?? '';
      final String albumTitle =
          cleanSource.isNotEmpty && cleanSource != '双人默契挑图'
          ? '$cleanSource · 默契精选'
          : '默契精选合册';
      final created = await widget.libraryStore.createAlbumAndFlush(
        title: albumTitle,
        subtitle: '双人默契挑图精选 ${selectedPhotos.length} 帧',
        initialPhotos: selectedPhotos,
      );
      if (mounted) {
        V3HapticsBridge.trigger('heart_bloom');
      }
      return MatchTriageAlbumCreateResult(
        savedCount: created.photos.length,
        albumTitle: created.title,
      );
    } catch (_) {
      return const MatchTriageAlbumCreateResult(
        savedCount: 0,
        errorMessage: '精选相册保存失败，请检查存储空间后重试',
      );
    } finally {
      _triageMutationBusy = false;
    }
  }

  Future<int> _starMatchedPhotosFromTriage(List<String> photoIds) async {
    if (_triageMutationBusy) return -1;
    _triageMutationBusy = true;
    try {
      final bridge = widget.coupleLibraryBridge;
      final coupleStore = _activeCoupleSpaceStore;
      int starred = 0;
      for (final pid in photoIds) {
        final entry = _findPhotoEntryById(pid);
        final targetPhotoId = entry?.photo.id ?? pid;
        if (bridge != null && entry != null) {
          await bridge.toggleFavoriteHeart(
            albumId: entry.album.albumId,
            photoId: targetPhotoId,
            liked: true,
          );
          starred += 1;
        } else {
          if (entry == null &&
              (coupleStore == null || !coupleStore.isPaired)) {
            continue;
          }
          if (entry != null &&
              widget.interactionStore.extraHeartsFor(targetPhotoId) <= 0) {
            widget.interactionStore.addHeart(targetPhotoId);
          }
          if (coupleStore != null && coupleStore.isPaired) {
            await coupleStore.toggleDualHeart(
              photoId: targetPhotoId,
              liked: true,
            );
          }
          starred += 1;
        }
      }
      if (starred > 0) {
        await widget.interactionStore.flush();
        if (mounted) {
          V3HapticsBridge.trigger('heart_bloom');
        }
      }
      return starred;
    } finally {
      _triageMutationBusy = false;
    }
  }

  Future<void> _openCoupleCoManageCenter(
    AdaptivePhotoTheme theme, {
    CoupleCoManageTab initialTab = CoupleCoManageTab.space,
  }) async {
    if (!mounted || _openingCoupleCenter) return;
    _collapseTransientHomeOverlays();
    _openingCoupleCenter = true;
    try {
      final store = _effectiveCoupleSpaceStore;
      final factories = widget.syncTransportFactories;
      final syncBindings = HomeShellPage.buildCoupleSyncConnectionCallbacks(
        store: store,
        factories: factories,
      );
      final albums = widget.libraryStore.albums;
      final AlbumModel? focusedById = _focusedAlbumId == null
          ? null
          : widget.libraryStore.albumById(_focusedAlbumId!);
      final AlbumModel? focused =
          focusedById ?? (albums.isNotEmpty ? albums.first : null);
      final String albumId = focused?.albumId ?? '';
      final String albumTitle = focused?.title ?? '双人默契挑图';
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => CoupleCoManageCenterPage(
            store: store,
            theme: theme,
            initialTab: initialTab,
            coupleLibraryBridge: widget.coupleLibraryBridge,
            photoThumbnailBuilder: (ctx, photoId) => _buildCouplePhotoImage(
              ctx,
              photoId,
              theme,
              tier: PhotoDecodeTier.microGrid,
              logicalWidth: 84.0,
            ),
            photoPreviewBuilder: (ctx, photoId) => _buildCouplePhotoImage(
              ctx,
              photoId,
              theme,
              tier: PhotoDecodeTier.editorialCard,
            ),
            onOpenPhoto: (photoId) => unawaited(_openPhotoById(photoId, theme)),
            onConnectLan: syncBindings.onConnectLan,
            onConnectLanWithCandidates: syncBindings.onConnectLanWithCandidates,
            albumId: albumId,
            albumTitle: albumTitle,
            // P1-4: 存在 coupleLibraryBridge 时由挑图页实时监听 libraryStore 动态刷新候选池，告别静态快照滞后。
            candidatePhotoIds: widget.coupleLibraryBridge != null
                ? null
                : focused?.photos.map((p) => p.id).toList(growable: false),
            onCreateMatchedAlbum: (photoIds) => _createMatchedAlbumFromTriage(
              photoIds,
              sourceAlbumTitle: albumTitle,
            ),
            onStarMatchedPhotos: _starMatchedPhotosFromTriage,
          ),
        ),
      );
    } finally {
      _openingCoupleCenter = false;
    }
  }

  Future<void> _openCoupleSpaceHub(AdaptivePhotoTheme theme) =>
      _openCoupleCoManageCenter(theme, initialTab: CoupleCoManageTab.space);

  Future<void> _openCoupleSyncCenter(AdaptivePhotoTheme theme) =>
      _openCoupleCoManageCenter(theme, initialTab: CoupleCoManageTab.sync);

  Future<void> _openCoupleActivityFeed(AdaptivePhotoTheme theme) =>
      _openCoupleCoManageCenter(theme, initialTab: CoupleCoManageTab.activity);

  Future<void> _openSettingsSheet(AdaptivePhotoTheme theme) async {
    _collapseTransientHomeOverlays();
    final bool isTabletDevice = AppWindowSpec.of(context).isTabletDevice;
    await showGallerySettingsSheet(
      context,
      coupleLibraryBridge: widget.coupleLibraryBridge,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      theme: theme,
      vaultStore: VaultScope.readMaybeOf(context),
      ritualsStore: _effectiveRitualsStore,
      coupleSpaceStore: _effectiveCoupleSpaceStore,
      mediaService: MediaImportService.instance,
      onOpenTrashBin: _openTrashBin,
      onOpenVault: () => _openVaultEntry(theme),
      onOpenWidgetStudio: () => _openWidgetStudio(theme),
      onOpenClockAlbum: isTabletDevice
          ? () => unawaited(_openTabletClockAlbum(theme))
          : null,
      onOpenWaxEnvelopeUnseal: () => _openWaxEnvelopeUnseal(theme),
      onOpenCoupleSpaceHub: () => _openCoupleSpaceHub(theme),
      onOpenCoupleSyncCenter: () => _openCoupleSyncCenter(theme),
      onOpenCoupleActivityFeed: () => _openCoupleActivityFeed(theme),
      onRestored: () {
        if (!mounted) return;
        _applyState(() {
          _isTimelineSelecting = false;
          _selectedCompositeKeys.clear();
          _timelineFilter = TimelineFilter.all;
          _timelineFilterNotifier.value = _timelineFilter;
          _selectedCategory = '全部';
        });
        _selectedCategoryNotifier.value = _selectedCategory;
        _categoryPageValue.value = 0.0;
      },
    );
  }

  Future<void> _openWaxEnvelopeUnseal(
    AdaptivePhotoTheme theme, {
    String? initialUri,
  }) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (!rituals.isLoaded) {
      await rituals.load().catchError((Object _) {});
      if (!mounted) return;
    }
    await openWaxEnvelopeUnsealPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      ritualsStore: rituals,
      vaultStore: VaultScope.readMaybeOf(context),
      initialUri: initialUri,
    );
    if (mounted && _activeTab == HomeTab.albums) {
      _scheduleDueCapsuleAutoReveal(delay: const Duration(milliseconds: 300));
    }
  }

  Future<void> _checkPendingEnvelopeUri() async {
    if (!mounted || _handlingEnvelopeUri) return;
    _handlingEnvelopeUri = true;
    try {
      final uri = await WaxEnvelopeService.instance.consumePendingEnvelopeUri();
      if (!mounted || uri == null || uri.trim().isEmpty) return;

      final theme = _resolveCurrentTheme(
        _filteredTimelineEntries(widget.libraryStore.allPhotoEntries()),
      );
      final vaultStore = VaultScope.readMaybeOf(context);
      if (vaultStore != null &&
          vaultStore.isInitialized &&
          !vaultStore.isUnlocked &&
          vaultStore.screenSecureEnabled) {
        await _openVaultEntry(theme, popOnUnlock: true);
        if (!mounted || !vaultStore.isUnlocked) return;
      }

      await _openWaxEnvelopeUnseal(theme, initialUri: uri.trim());
    } catch (_) {
      // 忽略无效外部信封 URI，保持首页稳定可用
    } finally {
      _handlingEnvelopeUri = false;
    }
  }

  Future<void> _openTimeCapsules(
    AdaptivePhotoTheme theme, {
    int initialTabIndex = 0,
    String? highlightCapsuleId,
  }) async {
    if (!mounted) return;
    _collapseTransientHomeOverlays();
    final rituals = _effectiveRitualsStore;
    if (!rituals.isLoaded) {
      await rituals.load().catchError((Object _) {});
      if (!mounted) return;
    }
    await openTimeCapsulesPage(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      ritualsStore: rituals,
      interactionStore: widget.interactionStore,
      coupleSpaceStore: _activeCoupleSpaceStore,
      coupleLibraryBridge: widget.coupleLibraryBridge,
      initialTabIndex: initialTabIndex,
      highlightCapsuleId: highlightCapsuleId,
    );
  }

  Future<void> _openMilestones() async {
    if (!mounted || _milestonesPageOpen) return;
    _collapseTransientHomeOverlays();
    _milestonesPageOpen = true;
    try {
      final rituals = _effectiveRitualsStore;
      if (!rituals.isLoaded) {
        await rituals.load().catchError((Object _) {});
        if (!mounted) return;
      }
      final AdaptivePhotoTheme theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: widget.libraryStore.effectiveGalleryTheme(),
        ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
      );
      await Navigator.of(context).push<void>(
        GalleryPageRoute<void>(
          builder: (_) => LoveMilestonesPage(
            libraryStore: widget.libraryStore,
            interactionStore: widget.interactionStore,
            ritualsStore: rituals,
            coupleSpaceStore: _activeCoupleSpaceStore,
            onOpenAnniversaries: () => unawaited(
              _openCoupleAnniversaryHub(
                theme,
                initialTab: CoupleHubTab.anniversaries,
                openedFromMilestones: true,
              ),
            ),
          ),
        ),
      );
    } finally {
      _milestonesPageOpen = false;
    }
  }

}
