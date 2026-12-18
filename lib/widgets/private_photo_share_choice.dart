import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/album_library_store.dart';
import '../services/sync/couple_space_store.dart';

/// Returns true for a protected JPEG, false for the original, or null on cancel.
Future<bool?> choosePrivatePhotoShare(BuildContext context) {
  return showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: const Text('分享照片'),
      content: const Text(
        '隐私分享会移除位置和设备信息，并仅分享静态画面。支持常见的静态 JPEG 和 PNG，不支持嵌入 ICC 色彩配置的图片。'
        '画面中的地址、人脸等内容不会被遮挡。原图可能包含位置和设备信息。',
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
