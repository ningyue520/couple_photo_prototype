import '../../services/library_query_selector.dart';
import '../../models/couple_space_model.dart';
import '../../services/sync/couple_space_store.dart';

/// The merge engine filters author, ownership and visibility. The page's
/// eligible list separately excludes hidden, trashed and sealed media.
({ExchangeDiaryEntry delivery, LibraryPhotoEntry photo})? resolveClockDelivery(
  CoupleSpaceStore? store,
  List<LibraryPhotoEntry> eligible,
) {
  final partner = store?.space.partner;
  if (store == null || !store.isPaired || partner == null) return null;
  final engine = store.mergeEngine;
  final delivery = engine.latestWidgetDelivery(
    fromMemberId: partner.memberId,
    viewerMemberId: store.myMemberId,
  );
  if (delivery == null) return null;
  final canonical = engine.resolveCanonicalPhotoId(delivery.photoId);
  for (final entry in eligible) {
    if (engine.resolveCanonicalPhotoId(entry.photo.id) == canonical) {
      return (delivery: delivery, photo: entry);
    }
  }
  return null;
}
