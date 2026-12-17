part of '../tablet_clock_album_page.dart';

extension _ClockPhotoSelection on _TabletClockAlbumPageState {
  Set<String> _collectHiddenPhotoIds() {
    final Set<String> hidden = <String>{};
    final CoupleLibraryBridge? bridge = widget.coupleLibraryBridge;
    if (bridge != null) {
      hidden.addAll(bridge.hiddenForMePhotoIds);
    }
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    if (coupleStore != null) {
      final String meId = coupleStore.myMemberId;
      for (final SyncPhotoRecord record
          in coupleStore.mergeEngine.photos.values) {
        if (record.hiddenByMemberIds.contains(meId)) {
          hidden.add(record.photoId);
          hidden.addAll(record.aliasPhotoIds);
        }
      }
    }
    return hidden;
  }

  bool _isPhotoHiddenForMe(PhotoItem photo, Set<String> hiddenIds) {
    if (hiddenIds.contains(photo.id)) return true;
    final CoupleLibraryBridge? bridge = widget.coupleLibraryBridge;
    if (bridge != null && bridge.isPhotoHiddenForMe(photo.id)) {
      return true;
    }
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    if (coupleStore != null) {
      final String canonical = coupleStore.mergeEngine.resolveCanonicalPhotoId(
        photo.id,
      );
      if (hiddenIds.contains(canonical)) return true;
      final SyncPhotoRecord? record = coupleStore.mergeEngine.photos[canonical];
      if (record != null &&
          (record.isTrashed ||
              record.layer == SpaceIsolationLayer.surpriseDraft ||
              record.hiddenByMemberIds.contains(coupleStore.myMemberId))) {
        return true;
      }
    }
    return false;
  }

  /// 校验相册是否允许在全屏公开桌面时钟中展示：
  /// 严格拦截未揭晓的惊喜盲盒相册（`isSealedSurprise` 或 `surpriseDraft` 隔离层）。
  bool _isAlbumEligible(AlbumModel album) {
    final SharedAlbumMeta? syncedMeta =
        widget.coupleSpaceStore?.mergeEngine.albums[album.albumId];
    if (syncedMeta != null && syncedMeta.isSealedSurprise) {
      return false;
    }
    if (widget.coupleLibraryBridge?.layerForAlbum(album.albumId) ==
        SpaceIsolationLayer.surpriseDraft) {
      return false;
    }
    return true;
  }

  /// 校验单张照片是否允许在全屏公开桌面时钟中展示：
  /// 叠加拦截回收站、暗室/暂存/路径穿越、待删队列、「仅对我隐藏」以及未落盘 `sync://` 远端占位图。
  bool _isPhotoEligible(
    PhotoItem photo, {
    required Set<String> trashedIds,
    required Set<String> hiddenIds,
  }) {
    if (trashedIds.contains(photo.id)) return false;
    if (!LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
      return false;
    }
    if (widget.libraryStore.isPhotoPathDeletedOrPending(photo.assetPath)) {
      return false;
    }
    if (_isPhotoHiddenForMe(photo, hiddenIds)) return false;
    if (photo.isSyncedRemoteBlob) {
      final String effectivePath = PhotoImageProviders.resolveEffectivePath(
        photo.assetPath,
        preferOriginal: true,
      );
      if (effectivePath.startsWith('sync://') ||
          !LibraryQuerySelector.isPublicSafeAssetPath(effectivePath) ||
          widget.libraryStore.isPhotoPathDeletedOrPending(effectivePath)) {
        return false;
      }
    }
    return true;
  }

  /// 统一隐私与资产纵深安全过滤出口：播放列表与来源计数 100% 复用此列表。
  List<LibraryPhotoEntry> _resolveEligibleEntries() {
    final Set<String> trashedIds = widget.libraryStore.trashItems
        .expand((TrashItemModel item) => item.allPhotos)
        .map((PhotoItem photo) => photo.id)
        .toSet();
    final Set<String> hiddenIds = _collectHiddenPhotoIds();
    final Map<String, bool> albumEligibilityCache = <String, bool>{};

    final List<LibraryPhotoEntry> eligible = <LibraryPhotoEntry>[];
    for (final LibraryPhotoEntry entry
        in widget.libraryStore.orderedPhotoEntries) {
      final bool albumOk = albumEligibilityCache.putIfAbsent(
        entry.album.albumId,
        () => _isAlbumEligible(entry.album),
      );
      if (!albumOk) continue;
      if (!_isPhotoEligible(
        entry.photo,
        trashedIds: trashedIds,
        hiddenIds: hiddenIds,
      )) {
        continue;
      }
      eligible.add(entry);
    }
    return eligible;
  }

  void _rebuildPhotoEntries({
    required bool preserveCurrent,
    String? preferredPhotoId,
  }) {
    final List<LibraryPhotoEntry> allEntries = _resolveEligibleEntries();
    // Discard outgoing switcher children as soon as media is withdrawn.
    if (_entries.isNotEmpty) {
      final previous = _entries[_currentPhotoIndex].photo;
      if (allEntries.length < _entries.length ||
          !allEntries.any(
            (e) =>
                e.photo.id == previous.id &&
                e.photo.assetPath == previous.assetPath,
          )) {
        _backdropRevision++;
      }
    }
    final String? filterId = _albumFilterId?.trim();

    List<LibraryPhotoEntry> resolved;
    ClockPhotoSource source;

    if (filterId == null || filterId.isEmpty) {
      resolved = allEntries;
      source = ClockPhotoSource.all;
    } else if (filterId == ClockPhotoSource.favoritesFilterId) {
      final List<LibraryPhotoEntry> favorites = allEntries
          .where(
            (LibraryPhotoEntry entry) =>
                widget.interactionStore.isFavorite(entry.photo.id) ||
                widget.interactionStore.extraHeartsFor(entry.photo.id) > 0,
          )
          .toList(growable: false);
      if (favorites.isNotEmpty) {
        resolved = favorites;
        source = ClockPhotoSource.favorites;
      } else {
        // 图库非空但心动精选为 0 张时优雅回落全部照片，避免误显黑屏与导入提示。
        resolved = allEntries;
        source = ClockPhotoSource.all;
      }
    } else {
      AlbumModel? matchedAlbum;
      for (final AlbumModel album in widget.libraryStore.albums) {
        if (album.albumId == filterId) {
          matchedAlbum = album;
          break;
        }
      }
      if (matchedAlbum != null && _isAlbumEligible(matchedAlbum)) {
        final List<LibraryPhotoEntry> albumEntries = allEntries
            .where(
              (LibraryPhotoEntry entry) =>
                  entry.album.albumId == matchedAlbum!.albumId,
            )
            .toList(growable: false);
        if (albumEntries.isNotEmpty) {
          resolved = albumEntries;
          final String title = matchedAlbum.title.trim();
          source = ClockPhotoSource(
            filterId: matchedAlbum.albumId,
            label: title.isEmpty ? '未命名相册' : title,
          );
        } else {
          resolved = allEntries;
          source = ClockPhotoSource.all;
        }
      } else {
        // 指定相册已被删除、迁入暗室、未揭晓或删空时优雅回落全部照片，避免黑屏。
        resolved = allEntries;
        source = ClockPhotoSource.all;
      }
    }

    final String? cleanPreferredId = preferredPhotoId?.trim();
    if (cleanPreferredId != null && cleanPreferredId.isNotEmpty) {
      final int inResolved = resolved.indexWhere(
        (LibraryPhotoEntry e) => e.photo.id == cleanPreferredId,
      );
      if (inResolved >= 0) {
        _entries = resolved;
        _effectiveSource = source;
        _currentPhotoIndex = inResolved;
        _currentPhotoId = cleanPreferredId;
        return;
      }
      final int inAll = allEntries.indexWhere(
        (LibraryPhotoEntry e) => e.photo.id == cleanPreferredId,
      );
      if (inAll >= 0) {
        // 仅本次视图临时展示经隐私过滤的合法全集以精准定位当前看图页照片，绝不覆盖用户保存的默认筛选源。
        _entries = allEntries;
        _effectiveSource = ClockPhotoSource.all;
        _currentPhotoIndex = inAll;
        _currentPhotoId = cleanPreferredId;
        return;
      }
    }

    _entries = resolved;
    _effectiveSource = source;

    if (_entries.isEmpty) {
      _currentPhotoIndex = 0;
      _currentPhotoId = null;
      return;
    }

    if (preserveCurrent && _currentPhotoId != null) {
      final int existingIndex = _entries.indexWhere(
        (LibraryPhotoEntry e) => e.photo.id == _currentPhotoId,
      );
      if (existingIndex >= 0) {
        _currentPhotoIndex = existingIndex;
        return;
      }
    }

    _currentPhotoIndex = _currentPhotoIndex.clamp(0, _entries.length - 1);
    _currentPhotoId = _entries[_currentPhotoIndex].photo.id;
  }

  List<ClockPhotoSourceOption> _buildSourceOptions() {
    final List<LibraryPhotoEntry> allEntries = _resolveEligibleEntries();
    int favoritesCount = 0;
    final Map<String, int> eligibleCountByAlbumId = <String, int>{};
    for (final LibraryPhotoEntry entry in allEntries) {
      eligibleCountByAlbumId[entry.album.albumId] =
          (eligibleCountByAlbumId[entry.album.albumId] ?? 0) + 1;
      if (widget.interactionStore.isFavorite(entry.photo.id) ||
          widget.interactionStore.extraHeartsFor(entry.photo.id) > 0) {
        favoritesCount++;
      }
    }

    final List<ClockPhotoSourceOption> options = <ClockPhotoSourceOption>[
      ClockPhotoSourceOption(
        source: ClockPhotoSource.all,
        photoCount: allEntries.length,
      ),
      ClockPhotoSourceOption(
        source: ClockPhotoSource.favorites,
        photoCount: favoritesCount,
      ),
    ];

    for (final AlbumModel album in widget.libraryStore.albums) {
      if (!_isAlbumEligible(album)) continue;
      final int count = eligibleCountByAlbumId[album.albumId] ?? 0;
      if (count <= 0) continue;
      final String title = album.title.trim();
      options.add(
        ClockPhotoSourceOption(
          source: ClockPhotoSource(
            filterId: album.albumId,
            label: title.isEmpty ? '未命名相册' : title,
          ),
          photoCount: count,
        ),
      );
    }
    return options;
  }
}
