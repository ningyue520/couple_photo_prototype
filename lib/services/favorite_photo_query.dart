import 'package:flutter/foundation.dart';

import '../models/couple_space_model.dart';
import 'album_library_store.dart';
import 'memory_interaction_store.dart';
import 'sync/couple_space_store.dart';

enum FavoriteQueryStatus { loading, unavailable, solo, paired }

@immutable
class FavoritePhotoSnapshot {
  const FavoritePhotoSnapshot({
    required this.status,
    required this.personal,
    required this.mutual,
  });

  final FavoriteQueryStatus status;
  final List<LibraryPhotoEntry> personal;
  final List<LibraryPhotoEntry> mutual;
}

/// Rebuilds favorite results from current stores when any source changes.
///
/// Consumers should discard previously rendered entries on [Listenable]
/// notifications and read [snapshot] again before acting on a selection.
class FavoritePhotoQuery extends ChangeNotifier {
  FavoritePhotoQuery({
    required this.library,
    required this.interactions,
    required this.space,
  }) : _interactionLoaded = interactions.isLoaded && !interactions.loadFailed,
       _interactionFailed = interactions.loadFailed {
    library.addListener(_changed);
    interactions.addListener(_changed);
    interactions.totalExtraHeartsNotifier.addListener(_changed);
    space.addListener(_changed);
  }

  final AlbumLibraryStore library;
  final MemoryInteractionStore interactions;
  final CoupleSpaceStore space;
  bool _interactionLoaded;
  bool _interactionFailed;
  bool _disposed = false;

  @visibleForTesting
  int debugSnapshotComputations = 0;

  /// Loads interactions without replacing a failed read with empty favorites.
  Future<void> initialize() async {
    try {
      await interactions.load();
      _interactionLoaded = interactions.isLoaded && !interactions.loadFailed;
      _interactionFailed = interactions.loadFailed;
    } catch (_) {
      _interactionLoaded = false;
      _interactionFailed = true;
    }
    _changed();
  }

  FavoritePhotoSnapshot get snapshot {
    debugSnapshotComputations++;
    const empty = <LibraryPhotoEntry>[];
    if (library.loadFailed ||
        space.loadFailed ||
        interactions.loadFailed ||
        _interactionFailed) {
      return const FavoritePhotoSnapshot(
        status: FavoriteQueryStatus.unavailable,
        personal: empty,
        mutual: empty,
      );
    }
    if (!library.isLoaded ||
        !space.isLoaded ||
        (!interactions.isLoaded && !_interactionLoaded)) {
      return const FavoritePhotoSnapshot(
        status: FavoriteQueryStatus.loading,
        personal: empty,
        mutual: empty,
      );
    }
    if (space.isCurrentDeviceRevoked || space.isAuthorizationUnverified) {
      return const FavoritePhotoSnapshot(
        status: FavoriteQueryStatus.unavailable,
        personal: empty,
        mutual: empty,
      );
    }
    final myId = space.myMemberId.trim();
    final partnerId = space.space.partner?.memberId.trim() ?? '';
    if (myId.isEmpty ||
        (space.isPaired && (partnerId.isEmpty || partnerId == myId))) {
      return const FavoritePhotoSnapshot(
        status: FavoriteQueryStatus.unavailable,
        personal: empty,
        mutual: empty,
      );
    }
    final trashIds = library.trashItems
        .expand((item) => item.allPhotos)
        .map((photo) => photo.id)
        .toSet();
    final trashedCanonical = trashIds
        .map(space.mergeEngine.resolveCanonicalPhotoId)
        .toSet();
    final hidden = <String>{};
    for (final record in space.mergeEngine.mediaRecords) {
      if (record.hiddenByMemberIds.contains(myId) || record.isTrashed) {
        hidden.add(record.photoId);
        hidden.addAll(record.aliasPhotoIds);
      }
    }
    final personal = <LibraryPhotoEntry>[];
    final mutual = <LibraryPhotoEntry>[];
    final seenPersonal = <String>{};
    final seenMutual = <String>{};
    for (final entry in library.orderedPhotoEntries) {
      final photo = entry.photo;
      final canonical = space.mergeEngine.resolveCanonicalPhotoId(photo.id);
      if (trashIds.contains(photo.id) ||
          trashIds.contains(canonical) ||
          trashedCanonical.contains(canonical) ||
          hidden.contains(photo.id) ||
          hidden.contains(canonical) ||
          !library.isSearchablePhoto(photo) ||
          !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath)) {
        continue;
      }
      if ((interactions.isFavorite(photo.id) ||
              interactions.extraHeartsFor(photo.id) > 0) &&
          seenPersonal.add(canonical)) {
        personal.add(entry);
      }
      if (!space.isPaired) continue;
      final record = space.mergeEngine.photoForMedia(canonical);
      if (record == null ||
          record.albumId != entry.album.albumId ||
          record.layer != SpaceIsolationLayer.shared ||
          !record.isVisibleTo(myId) ||
          !record.isVisibleTo(partnerId) ||
          !record.likedByMemberIds.contains(myId) ||
          !record.likedByMemberIds.contains(partnerId) ||
          !space.isPhotoDeliverableToPartner(
            photoId: photo.id,
            albumId: entry.album.albumId,
          )) {
        continue;
      }
      if (seenMutual.add(canonical)) mutual.add(entry);
    }
    return FavoritePhotoSnapshot(
      status: space.isPaired
          ? FavoriteQueryStatus.paired
          : FavoriteQueryStatus.solo,
      personal: List.unmodifiable(personal),
      mutual: List.unmodifiable(mutual),
    );
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    library.removeListener(_changed);
    interactions.removeListener(_changed);
    interactions.totalExtraHeartsNotifier.removeListener(_changed);
    space.removeListener(_changed);
    super.dispose();
  }
}
