import 'package:material_ui/material_ui.dart';

import '../../utils/image_providers.dart';
import '../../models/couple_space_model.dart';
import '../../services/album_library_store.dart';
import '../../services/rituals_store.dart';
import '../../services/sync/couple_space_store.dart';
import '../../theme/app_theme.dart';
import '../../widgets/glass_toast.dart';

typedef WidgetLetter = ({ExchangeDiaryEntry note, LibraryPhotoEntry entry});

Map<String, LibraryPhotoEntry> deliveryPhotos(
  AlbumLibraryStore library,
  CoupleSpaceStore store,
  RitualsStore? rituals,
) {
  if (!store.isPaired) return {};
  final engine = store.mergeEngine;
  final hidden = rituals?.widgetHiddenPhotoIds ?? const <String>{};
  final trash = library.trashItems.expand((e) => e.allPhotos);
  final blocked = {...hidden, for (final p in trash) p.id};
  final paths = {for (final p in trash) p.assetPath};
  final result = <String, LibraryPhotoEntry>{};
  for (final entry in library.allPhotoEntries()) {
    final p = entry.photo;
    final id = engine.resolveCanonicalPhotoId(p.id);
    final record = engine.photos[id];
    if (blocked.contains(p.id) ||
        blocked.contains(id) ||
        paths.contains(p.assetPath) ||
        !LibraryQuerySelector.isPublicSafeAssetPath(p.assetPath) ||
        (p.hasLocalMotionVideo &&
            !LibraryQuerySelector.isPublicSafeAssetPath(p.motionVideoPath!)) ||
        record == null ||
        record.albumId != entry.album.albumId ||
        record.layer != SpaceIsolationLayer.shared ||
        !record.isVisibleTo(store.myMemberId) ||
        engine.albums[record.albumId]?.layer != SpaceIsolationLayer.shared ||
        !store.isPhotoDeliverableToPartner(
          photoId: p.id,
          albumId: record.albumId,
        )) {
      continue;
    }
    result[id] = entry;
  }
  return result;
}

List<WidgetLetter> visibleLetters(
  AlbumLibraryStore library,
  CoupleSpaceStore store,
  RitualsStore? rituals,
) {
  final partner = store.space.partner;
  if (partner == null || !store.isPaired) return [];
  final entries = deliveryPhotos(library, store, rituals);
  final engine = store.mergeEngine;
  final letters = <WidgetLetter>[];
  for (final note in engine.widgetDeliveries(
    fromMemberId: partner.memberId,
    viewerMemberId: store.myMemberId,
  )) {
    final entry = entries[engine.resolveCanonicalPhotoId(note.photoId)];
    if (entry != null) letters.add((note: note, entry: entry));
  }
  letters.sort((a, b) {
    final time = b.note.createdAtMs.compareTo(a.note.createdAtMs);
    return time == 0 ? b.note.entryId.compareTo(a.note.entryId) : time;
  });
  return letters;
}

String letterDate(ExchangeDiaryEntry note) {
  final d = DateTime.fromMillisecondsSinceEpoch(note.createdAtMs);
  String pad(int n) => n.toString().padLeft(2, '0');
  return '${d.year}.${pad(d.month)}.${pad(d.day)}  ${pad(d.hour)}:${pad(d.minute)}';
}

Future<void> sendWidgetDelivery(
  BuildContext context,
  LibraryPhotoEntry entry,
  AlbumLibraryStore library,
  CoupleSpaceStore? store,
  RitualsStore? rituals,
  AdaptivePhotoTheme theme,
) async {
  if (store == null || !context.mounted) return;
  final spaceId = store.space.spaceId;
  bool active() =>
      store.isPaired &&
      store.space.spaceId == spaceId &&
      library
              .albumById(entry.album.albumId)
              ?.photos
              .any(
                (p) =>
                    p.id == entry.photo.id &&
                    p.assetPath == entry.photo.assetPath,
              ) ==
          true &&
      LibraryQuerySelector.isPublicSafeAssetPath(entry.photo.assetPath) &&
      !(rituals?.widgetHiddenPhotoIds.contains(entry.photo.id) ?? false) &&
      (store
              .mergeEngine
              .photos[store.mergeEngine.resolveCanonicalPhotoId(entry.photo.id)]
              ?.isVisibleTo(store.myMemberId) ??
          true) &&
      store.isPhotoDeliverableToPartner(
        photoId: entry.photo.id,
        albumId: entry.album.albumId,
      );
  if (!active()) return;
  String draft = '';
  final note = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('投递到 TA 桌面'),
      content: TextField(
        maxLength: ExchangeDiaryEntry.maxWidgetNoteLength,
        onChanged: (value) => draft = value,
        decoration: const InputDecoration(hintText: '留一张小纸条（选填）'),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialogContext, draft),
          child: const Text('投递'),
        ),
      ],
    ),
  );
  if (note == null || !context.mounted || !active()) return;
  var queued = false;
  try {
    final result = await store.appendExchangeDiary(
      photoId: entry.photo.id,
      albumId: entry.album.albumId,
      text: note,
      widgetDelivery: true,
    );
    queued = result.didMutateState;
  } on Exception {
    queued = false;
  } on StateError {
    queued = false;
  }
  if (!context.mounted) return;
  GlassToast.show(
    context,
    queued ? '已加入投递，连线后送到 TA 桌面' : '投递失败，请确认照片仍在共享相册',
    theme: theme,
    icon: Icons.widgets_outlined,
  );
}

class ViewerDeliveryPostmarkCard extends StatelessWidget {
  const ViewerDeliveryPostmarkCard({
    super.key,
    required this.library,
    required this.store,
    required this.rituals,
    required this.photoId,
    required this.theme,
    this.letterId,
  });
  final AlbumLibraryStore library;
  final CoupleSpaceStore store;
  final RitualsStore? rituals;
  final String photoId;
  final String? letterId;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library, store, rituals]),
    builder: (context, _) {
      final letter = visibleLetters(library, store, rituals)
          .where(
            (e) =>
                e.entry.photo.id == photoId &&
                (letterId == null || letterId == e.note.entryId),
          )
          .firstOrNull;
      if (letter == null) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
        decoration: BoxDecoration(
          color: theme.accent.withValues(alpha: .09),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '✉  TA 的传情邮戳 · ${letterDate(letter.note)}',
              style: TextStyle(color: theme.accent, fontSize: 12),
            ),
            if (letter.note.text.isNotEmpty)
              Text(
                letter.note.text,
                style: TextStyle(color: theme.textPrimary),
              ),
            TextButton.icon(
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 48),
                foregroundColor: theme.accent,
              ),
              onPressed: () async {
                final selected = await showDialog<String>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: const Text('选一张共享照片回投'),
                    content: SizedBox(
                      width: 320,
                      height: 300,
                      child: ListenableBuilder(
                        listenable: Listenable.merge([library, store, rituals]),
                        builder: (_, _) {
                          final entries = deliveryPhotos(
                            library,
                            store,
                            rituals,
                          ).values.toList();
                          return GridView.builder(
                            itemCount: entries.length,
                            gridDelegate:
                                const SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: 3,
                                  mainAxisSpacing: 4,
                                  crossAxisSpacing: 4,
                                ),
                            itemBuilder: (_, i) {
                              final photo = entries[i].photo;
                              return InkWell(
                                onTap: () => Navigator.pop(
                                  dialog,
                                  store.mergeEngine.resolveCanonicalPhotoId(
                                    photo.id,
                                  ),
                                ),
                                child: Image(
                                  image: PhotoImageProviders.thumbnail(
                                    photo.assetPath,
                                    cacheWidth: 220,
                                  ),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, _, _) =>
                                      const Icon(Icons.photo_outlined),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
                );
                if (!context.mounted || selected == null) return;
                final item = deliveryPhotos(library, store, rituals)[selected];
                if (item == null) return;
                await sendWidgetDelivery(
                  context,
                  item,
                  library,
                  store,
                  rituals,
                  theme,
                );
              },
              icon: const Icon(Icons.reply_rounded),
              label: const Text('回投一张给 TA'),
            ),
          ],
        ),
      );
    },
  );
}
