import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/album_library_store.dart';
import '../services/sync/couple_space_store.dart';

/// Returns true for a protected static copy, false for the original, or null on cancel.
Future<bool?> choosePrivatePhotoShare(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('分享照片'),
      content: const Text(
        '原图可能暴露位置和设备信息。隐私分享仅发送移除这些信息的静态副本，画面内容仍可见。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('分享原图'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('隐私分享'),
        ),
      ],
    ),
  );
}

/// Captures the authority and path shown before the confirmation dialog.
class PhotoShareSnapshot {
  PhotoShareSnapshot(this.entry, this.library, this.space)
    : _wasPaired = space?.isPaired ?? false,
      _memberId = space?.myMemberId,
      _record = _recordFor(space, entry.photo.id);

  final LibraryPhotoEntry entry;
  final AlbumLibraryStore library;
  final CoupleSpaceStore? space;
  final bool _wasPaired;
  final String? _memberId;
  final SyncPhotoRecord? _record;

  static SyncPhotoRecord? _recordFor(CoupleSpaceStore? space, String id) {
    if (space == null) return null;
    return space.mergeEngine.photos[space.mergeEngine.resolveCanonicalPhotoId(
      id,
    )];
  }

  bool get stillAllowed {
    if (library.isStorageFrozen ||
        (space?.isPaired ?? false) != _wasPaired ||
        space?.myMemberId != _memberId) {
      return false;
    }
    final album = library.albumById(entry.album.albumId);
    if (album == null) return false;
    final matches = album.photos.where(
      (p) => p.id == entry.photo.id && p.assetPath == entry.photo.assetPath,
    );
    if (matches.length != 1) return false;
    final photo = matches.single;
    if (!photo.isLocalFile ||
        !library.isSearchablePhoto(photo) ||
        !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath) ||
        library.trashItems
            .expand((t) => t.allPhotos)
            .any((p) => p.id == photo.id || p.assetPath == photo.assetPath)) {
      return false;
    }
    final current = _recordFor(space, photo.id);
    if (_record != null &&
        (current == null ||
            current.albumId != _record.albumId ||
            current.layer != _record.layer)) {
      return false;
    }
    if (current != null &&
        (space == null || !current.isVisibleTo(space!.myMemberId))) {
      return false;
    }
    return true;
  }
}
