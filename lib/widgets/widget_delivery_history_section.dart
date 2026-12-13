import 'package:material_ui/material_ui.dart';

import '../pages/photo_viewer_page.dart';
import '../pages/viewer/viewer_delivery_postmark_card.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import 'gallery_page_route.dart';

class WidgetDeliveryHistorySection extends StatelessWidget {
  const WidgetDeliveryHistorySection({
    super.key,
    required this.library,
    required this.store,
    required this.interactions,
    required this.rituals,
    required this.theme,
  });
  final AlbumLibraryStore library;
  final CoupleSpaceStore store;
  final MemoryInteractionStore interactions;
  final RitualsStore rituals;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([library, store, rituals]),
    builder: (context, _) {
      if (!store.isPaired) return const SizedBox.shrink();
      final letters = visibleLetters(library, store, rituals);
      return ExpansionTile(
        key: const Key('delivery_history'),
        tilePadding: EdgeInsets.zero,
        leading: Icon(Icons.mark_email_read_outlined, color: theme.accent),
        title: Text(
          '传情纸条匣 · ${letters.length}',
          style: TextStyle(color: theme.textPrimary),
        ),
        children: [
          if (letters.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('TA 投递的纸条会留在这里'),
            ),
          for (final letter in letters)
            ListTile(
              key: ValueKey(letter.note.entryId),
              contentPadding: EdgeInsets.zero,
              leading: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image(
                  image: PhotoImageProviders.thumbnail(
                    letter.entry.photo.assetPath,
                    cacheWidth: 160,
                  ),
                  width: 52,
                  height: 52,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => const Icon(Icons.photo_outlined),
                ),
              ),
              title: Text(
                letter.note.text.isEmpty ? '来自 TA 的照片' : letter.note.text,
                style: TextStyle(color: theme.textPrimary),
              ),
              subtitle: Text(
                letterDate(letter.note),
                style: TextStyle(color: theme.textSecondary),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () {
                final live = visibleLetters(library, store, rituals)
                    .where((e) => e.note.entryId == letter.note.entryId)
                    .firstOrNull;
                if (live == null) return;
                Navigator.of(context).push(
                  GalleryPageRoute<void>(
                    builder: (_) => PhotoViewerPage(
                      entries: [live.entry],
                      initialIndex: 0,
                      interactionStore: interactions,
                      libraryStore: library,
                      thumbnailProviders: const {},
                      ritualsStore: rituals,
                      coupleSpaceStore: store,
                      initialPhotoBack: true,
                      deliveryLetterId: live.note.entryId,
                    ),
                  ),
                );
              },
            ),
        ],
      );
    },
  );
}
