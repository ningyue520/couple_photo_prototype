part of '../home_shell_page.dart';

extension _HomeGallery on _HomeShellPageState {
  /// 「照片」Tab 局部作用域构建：始终保持固定 Widget 树深度避免切换筛选时重挂载 `HomeTimelineView`，
  /// 仅在激活且处于「心动 / 悄悄话」筛选时才订阅 `interactionStore`，其余状态绑定静态空 Listenable 零重建。
  Widget _buildTimelineTabBody({
    required AdaptivePhotoTheme theme,
    required List<LibraryPhotoEntry> allEntries,
    required double safeBottom,
    required bool isActive,
  }) {
    final keyForEntry = _compositeKey;
    final bool needsInteractionScope =
        isActive &&
        (_timelineFilter == TimelineFilter.hearts ||
            _timelineFilter == TimelineFilter.whispers);
    return AnimatedBuilder(
      animation: needsInteractionScope
          ? widget.interactionStore
          : _HomeShellPageState._inertListenable,
      builder: (context, _) {
        return ValueListenableBuilder<TimelineFilter>(
          valueListenable: _timelineFilterNotifier,
          builder: (context, activeFilter, _) {
            final filteredTimeline = _filteredTimelineEntries(
              allEntries,
              filterOverride: activeFilter,
            );
            final bool effectiveSelecting =
                isActive && _isTimelineSelecting && filteredTimeline.isNotEmpty;
            return ValueListenableBuilder<int>(
              valueListenable: _gridColumnsNotifier,
              builder: (context, gridColumns, _) => HomeTimelineView(
                scrollController: _timelineScrollController,
                scrollToTopSignal: _timelineScrollToTopSignal,
                theme: theme,
                interactionStore: widget.interactionStore,
                filteredEntries: filteredTimeline,
                entriesForFilter: (filter) =>
                    _filteredTimelineEntries(allEntries, filterOverride: filter),
                gridColumns: gridColumns,
                pinchSoundEnabled: widget.libraryStore.pinchDetentSoundEnabled,
                isCouplePaired: _activeCoupleSpaceStore?.isPaired == true,
                timelineFilter: activeFilter,
                isSelecting: effectiveSelecting,
                selectedCompositeKeys: _selectedCompositeKeys,
                onSetSelectEntry: (compositeKey, selected) {
                  _applyState(() {
                    if (selected) {
                      _selectedCompositeKeys.add(compositeKey);
                    } else {
                      _selectedCompositeKeys.remove(compositeKey);
                    }
                  });
                },
                hiddenSourcePhotoId: _hiddenSourcePhotoId,
                safeBottom: safeBottom,
                compositeKeyFor: keyForEntry,
                onScrollMetricsChanged: _handleScrollDelta,
                onGridColumnsChanged: (cols) {
                  if (_gridColumnsNotifier.value != cols) {
                    _gridColumnsNotifier.value = cols;
                  }
                },
                onToggleSelecting: () => _applyState(() {
                  if (!_isTimelineSelecting && filteredTimeline.isEmpty) {
                    return;
                  }
                  _isTimelineSelecting = !_isTimelineSelecting;
                  if (!_isTimelineSelecting) {
                    _selectedCompositeKeys.clear();
                  }
                }),
                onFilterChanged: (filter) {
                  final prevNeedsScope =
                      _timelineFilter == TimelineFilter.hearts ||
                      _timelineFilter == TimelineFilter.whispers;
                  final nextNeedsScope =
                      filter == TimelineFilter.hearts ||
                      filter == TimelineFilter.whispers;
                  final prevSelecting = _isTimelineSelecting;
                  _timelineFilter = filter;
                  if (!prevNeedsScope && !nextNeedsScope && !prevSelecting) {
                    // 常用筛选间横滑落定仅局部更新 _timelineFilterNotifier，零整壳重建。
                    _selectedCompositeKeys.clear();
                    _timelineFilterNotifier.value = filter;
                    return;
                  }
                  _applyState(() {
                    _timelineFilterNotifier.value = filter;
                    _selectedCompositeKeys.clear();
                    if (_filteredTimelineEntries(allEntries).isEmpty) {
                      _isTimelineSelecting = false;
                    }
                  });
                },
                onEmptyActionTap: () {
                  if (_timelineFilter == TimelineFilter.all) {
                    if (_isTimelineSelecting) {
                      _applyState(() {
                        _isTimelineSelecting = false;
                        _selectedCompositeKeys.clear();
                      });
                    }
                    _handleQuickImportFromTimeline(theme);
                  } else {
                    _applyState(() {
                      _timelineFilter = TimelineFilter.all;
                      _timelineFilterNotifier.value = TimelineFilter.all;
                      _isTimelineSelecting = false;
                      _selectedCompositeKeys.clear();
                    });
                  }
                },
                onToggleSelectEntry: (cKey, selected) => _applyState(() {
                  if (selected) {
                    _selectedCompositeKeys.remove(cKey);
                  } else {
                    _selectedCompositeKeys.add(cKey);
                  }
                }),
                onStartSelectEntry: (cKey) => _applyState(() {
                  _isTimelineSelecting = true;
                  _selectedCompositeKeys.add(cKey);
                }),
                onOpenPhotoWithRect: (entries, index, resolveRect) =>
                    _openPhotoEntriesViewer(
                      entries,
                      index,
                      resolveRect: resolveRect,
                    ),
                onOpenPhotoWithProvider:
                    (entries, index, resolveRect, initialProvider) =>
                        _openPhotoEntriesViewer(
                          entries,
                          index,
                          resolveRect: resolveRect,
                          initialProvider: initialProvider,
                        ),
              ),
            );
          },
        );
      },
    );
  }

  Set<String> _collectHiddenPhotoIdsForSmartSuggestions() {
    final CoupleSpaceStore? space = _activeCoupleSpaceStore;
    if (space == null) return const <String>{};
    final String myId = space.myMemberId.trim();
    if (myId.isEmpty) return const <String>{};
    final hidden = <String>{};
    for (final record in space.mergeEngine.photos.values) {
      if (record.hiddenByMemberIds.contains(myId)) {
        if (record.photoId.isNotEmpty) {
          hidden.add(record.photoId);
        }
        hidden.addAll(record.aliasPhotoIds);
      }
    }
    return hidden;
  }

  Future<void> _handleAcceptSmartAlbumSuggestion(
    SmartAlbumSuggestion suggestion,
    bool shareWithPartner,
    AdaptivePhotoTheme theme, {
    SmartAlbumSelection? selection,
  }) async {
    if (_createAlbumBusy) return;
    _createAlbumBusy = true;
    try {
      final store = widget.libraryStore;
      final hidden = _collectHiddenPhotoIdsForSmartSuggestions();
      final fresh = SmartTripClusterService.recentSuggestions(
        store,
        hiddenPhotoIds: hidden,
      ).where((item) => item.clusterId == suggestion.clusterId).firstOrNull;
      final selected = selection?.ids ?? suggestion.photoIds.toSet();
      final entries = smartPreviewEntries(
        store,
        suggestion,
        hidden,
      ).where((entry) => selected.contains(entry.photo.id)).toList();
      if (fresh == null ||
          entries.isEmpty ||
          entries.length != selected.length) {
        GlassToast.show(context, '照片已变化，请重新选片', theme: theme);
        return;
      }
      final clonedPhotos = SmartTripClusterService.buildClonedPhotosForNewAlbum(
        entries,
        albumSeed: suggestion.clusterId,
      );
      final isPaired = _isCouplePaired;
      final bridge = widget.coupleLibraryBridge;
      final originalSpace = _activeCoupleSpaceStore?.space.spaceId;
      final created = await widget.libraryStore.createAlbumAndFlush(
        title: selection?.title ?? fresh.title,
        subtitle: suggestion.subtitle,
        category: suggestion.suggestedCategory,
        initialPhotos: clonedPhotos,
        emitSyncEvent: !isPaired,
      );
      widget.libraryStore.dismissSmartCluster(suggestion.clusterId);
      final shouldShare =
          shareWithPartner &&
          isPaired &&
          bridge != null &&
          _isCouplePaired &&
          originalSpace == _activeCoupleSpaceStore?.space.spaceId;
      if (isPaired) {
        if (bridge != null) {
          await bridge.setAlbumIsolation(
            albumId: created.albumId,
            layer: shouldShare
                ? SpaceIsolationLayer.shared
                : SpaceIsolationLayer.personal,
          );
        }
      }
      if (!mounted) return;
      V3HapticsBridge.trigger('heart_bloom');
      GlassToast.show(
        context,
        shouldShare
            ? '已一键建好《${created.title}》（${created.photos.length} 张）并共享给 TA'
            : '已一键建好《${created.title}》（${created.photos.length} 张）',
        theme: theme,
        icon: Icons.auto_stories_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '智能建册保存失败，请检查存储空间后重试',
        theme: theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _createAlbumBusy = false;
    }
  }

  Widget _buildCategoryGalleryPage(
    BuildContext context, {
    required ValueListenable<String> settledCategory,
    required String category,
    required AdaptivePhotoTheme theme,
    required Offset tilt,
    required double safeBottom,
  }) {
    final store = widget.libraryStore;
    final filteredAlbums = store.albumsForCategory(category);
    final today = DateTime.now();
    final capsule = category == '全部'
        ? store.resolveTodayCapsule(
            now: today,
            heartCountFor: widget.interactionStore.heartCountFor,
            whisperCountFor: (p) =>
                widget.interactionStore.whispersFor(p).length,
            interactionRevision: widget.interactionStore.revision,
          )
        : null;
    final motionEntries = category == '全部' && store.motionPhotoCount > 0
        ? store.allMotionPhotoEntries()
        : const <LibraryPhotoEntry>[];
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final hidden = category == '全部'
        ? _collectHiddenPhotoIdsForSmartSuggestions()
        : const <String>{};
    final List<LibraryPhotoEntry> visibleCapsuleEntries = capsule == null
        ? const <LibraryPhotoEntry>[]
        : capsule.entries
              .where((e) => !hidden.contains(e.photo.id))
              .toList(growable: false);
    final MemoriesCapsulePayload? effectiveCapsule =
        (capsule != null &&
            capsule.kind == MemoriesCapsuleKind.onThisDay &&
            visibleCapsuleEntries.isEmpty)
        ? null
        : capsule;
    final effectiveCapsuleDismissed =
        effectiveCapsule != null && store.isCapsuleDismissedOn(today);
    final suggestions = category == '全部'
        ? SmartTripClusterService.recentSuggestions(
            store,
            hiddenPhotoIds: hidden,
          )
        : const <SmartAlbumSuggestion>[];
    final Widget? smartSuggestionWidget = suggestions.isEmpty
        ? null
        : SmartAlbumCarousel(
            key: ValueKey(_activeCoupleSpaceStore?.space.spaceId),
            suggestions: suggestions,
            theme: theme,
            isPaired: _isCouplePaired && widget.coupleLibraryBridge != null,
            dpr: dpr,
            onDismiss: (item) {
              V3HapticsBridge.trigger('light_tap');
              store.dismissSmartCluster(item.clusterId);
            },
            onCreate: (item, share) =>
                _handleAcceptSmartAlbumSuggestion(item, share, theme),
            onPreview: (item, share) async {
              final selection = await showSmartAlbumPreview(
                context,
                theme: theme,
                suggestion: item,
                library: store,
                space: _activeCoupleSpaceStore,
                hiddenIds: _collectHiddenPhotoIdsForSmartSuggestions,
                canShare: _isCouplePaired && widget.coupleLibraryBridge != null,
                share: share,
              );
              if (mounted && selection != null) {
                await _handleAcceptSmartAlbumSuggestion(
                  item,
                  selection.share,
                  theme,
                  selection: selection,
                );
              }
            },
          );

    final Widget? capsuleWidget = effectiveCapsule == null
        ? null
        : HomeMemoriesCapsule(
            payload: effectiveCapsule,
            dismissed: effectiveCapsuleDismissed,
            theme: theme,
            screenWidth: screenWidth,
            dpr: dpr,
            entriesOverride: visibleCapsuleEntries,
            onTapCard: () {
              if (visibleCapsuleEntries.isNotEmpty) {
                _openPhotoEntriesViewer(
                  visibleCapsuleEntries,
                  0,
                  resolveRect: null,
                );
              }
            },
            onPlayTap: () {
              if (visibleCapsuleEntries.isEmpty) return;
              _playCapsuleMemory(
                MemoriesCapsulePayload(
                  kind: effectiveCapsule.kind,
                  dateKey: effectiveCapsule.dateKey,
                  badgeLabel: effectiveCapsule.badgeLabel,
                  title: effectiveCapsule.title,
                  subtitle: effectiveCapsule.subtitle,
                  entries: visibleCapsuleEntries,
                  yearsSpanned: effectiveCapsule.yearsSpanned,
                  milestoneDays: effectiveCapsule.milestoneDays,
                  anniversaryYears: effectiveCapsule.anniversaryYears,
                  isLeapDayFallback: effectiveCapsule.isLeapDayFallback,
                ),
              );
            },
            onCreatePostcardTap: (selectedEntry) =>
                unawaited(_openPostcardEditorForEntry(selectedEntry, theme)),
            onDismissTap: () {
              V3HapticsBridge.trigger('light_tap');
              store.dismissCapsuleForDate(today);
            },
            onExpandTap: () {
              V3HapticsBridge.trigger('light_tap');
              store.expandCapsule();
            },
          );

    return DeskHomeCategoryPage(
      category: category,
      libraryStore: store,
      filteredAlbums: filteredAlbums,
      availableCategories: store.categories,
      isPageActive:
          _activeTab == HomeTab.albums && category == _selectedCategory,
      activeCategoryListenable: settledCategory,
      theme: theme,
      themeId: _effectiveThemeId(store),
      ambientTintEnabled: store.ambientTintEnabled,
      recentlyAddedAlbumId: store.recentlyAddedAlbumId,
      tilt: tilt,
      safeBottom: safeBottom,
      coupleLabel: _resolveDisplayProfileLabel(store),
      coupleSignature: store.coupleSignature,
      togetherDays: store.togetherDays,
      nextMilestoneSummary: store.nextMilestoneSummary,
      nearestAnniversary: store.nearestAnniversary,
      anniversaryCount: store.anniversaries.length,
      capsule: effectiveCapsule,
      capsuleDismissed: effectiveCapsuleDismissed,
      capsuleWidget: capsuleWidget,
      smartSuggestionWidget: smartSuggestionWidget,
      motionEntries: motionEntries,
      onOpenAlbum: _openAlbum,
      onLongPressAlbum: _showAlbumContextMenu,
      onCreateAlbum: () => _handleCreateAlbum(theme),
      onSelectCategory: _selectCategoryTab,
      onBrowseCategoryPhotos: (entries) {
        if (entries.isNotEmpty) {
          _openPhotoEntriesViewer(entries, 0, resolveRect: null);
        }
      },
      onHighlightNewConsumed: store.clearRecentlyAddedMarkers,
      onFocusedAlbumChanged: (albumId) {
        if (category == _selectedCategory) {
          _focusedAlbumId = albumId;
        }
      },
      onCoupleProfileTap: () => _openCoupleAnniversaryHub(
        theme,
        initialTab: CoupleHubTab.anniversaries,
      ),
      onOpenMotionMoments: _openMotionMoments,
      onCapsuleQuickTap: () {
        if (effectiveCapsule == null) return;
        if (effectiveCapsuleDismissed) {
          V3HapticsBridge.trigger('light_tap');
          store.expandCapsule();
        } else if (visibleCapsuleEntries.isNotEmpty) {
          _openPhotoEntriesViewer(visibleCapsuleEntries, 0, resolveRect: null);
        } else {
          _openCoupleAnniversaryHub(
            theme,
            initialTab: CoupleHubTab.anniversaries,
          );
        }
      },
      onScrollDelta: _handleScrollDelta,
      scrollToTopSignal: _albumsScrollToTopSignal,
      cardSoundEnabled: store.pinchDetentSoundEnabled,
      albumSortMode: store.albumSortMode,
      customAlbumOrderIds: store.customAlbumOrderIds,
      onCommitAlbumOrder: store.commitAlbumReorder,
      onChangeSortMode: store.setAlbumSortMode,
      allLibraryAlbumIds: store.albums
          .map((a) => a.albumId)
          .toList(growable: false),
    );
  }
}
