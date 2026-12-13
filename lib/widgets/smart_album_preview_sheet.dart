import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/smart_trip_cluster_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import 'gallery_modal_sheet.dart';
import 'smart_album_suggestion_card.dart';

typedef SmartAlbumSelection = ({String title, Set<String> ids, bool share});

List<LibraryPhotoEntry> smartPreviewEntries(
  AlbumLibraryStore library,
  SmartAlbumSuggestion suggestion,
  Set<String> hidden,
) {
  final excluded = {
    ...hidden,
    for (final item in library.trashItems)
      for (final photo in item.allPhotos) photo.id,
  };
  final byId = {
    for (final entry in library.orderedPhotoEntries)
      if (!excluded.contains(entry.photo.id) &&
          !entry.photo.assetPath.startsWith('sync://') &&
          LibraryQuerySelector.isPublicSafeAssetPath(entry.photo.assetPath))
        entry.photo.id: entry,
  };
  final paths = <String>{};
  return [
    for (final id in suggestion.photoIds)
      if (byId.remove(id) case final entry?)
        if (paths.add(entry.photo.assetPath)) entry,
    for (final entry in byId.values)
      if (paths.add(entry.photo.assetPath)) entry,
  ];
}

Future<SmartAlbumSelection?> showSmartAlbumPreview(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required SmartAlbumSuggestion suggestion,
  required AlbumLibraryStore library,
  required CoupleSpaceStore? space,
  required Set<String> Function() hiddenIds,
  required bool canShare,
  required bool share,
}) {
  final selected = suggestion.photoIds.toSet();
  var title = suggestion.title;
  final initialSpace = space?.space.spaceId;
  return showGalleryModalSheet<SmartAlbumSelection>(
    context: context,
    theme: theme,
    maxHeightFactor: .65,
    builder: (context) => ListenableBuilder(
      listenable: Listenable.merge([library, space]),
      builder: (context, _) {
        final entries = smartPreviewEntries(library, suggestion, hiddenIds());
        selected.retainAll(entries.map((e) => e.photo.id));
        final allowShare =
            canShare &&
            space?.isPaired == true &&
            space?.space.spaceId == initialSpace;
        final cluster = suggestion.photoIds.toSet();
        final count = entries
            .takeWhile((e) => cluster.contains(e.photo.id))
            .length;
        return StatefulBuilder(
          builder: (context, update) {
            Widget grid(int start, int length) => SliverGrid.builder(
              itemCount: length,
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 112,
                mainAxisSpacing: 5,
                crossAxisSpacing: 5,
              ),
              itemBuilder: (context, index) {
                final photo = entries[start + index].photo;
                final checked = selected.contains(photo.id);
                return Semantics(
                  checked: checked,
                  label: '照片 ${start + index + 1}',
                  child: GestureDetector(
                    key: ValueKey('preview_${photo.id}'),
                    onTap: () => update(() {
                      if (!selected.add(photo.id)) selected.remove(photo.id);
                    }),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image(
                            image: PhotoImageProviders.thumbnail(
                              photo.assetPath,
                              cacheWidth: 256,
                            ),
                            fit: BoxFit.cover,
                            alignment: photo.smartAlignment,
                            errorBuilder: (_, _, _) => Icon(
                              Icons.photo_outlined,
                              color: theme.textSecondary,
                            ),
                          ),
                          if (!checked)
                            ColoredBox(
                              color: theme.surfaceSecondary.withValues(
                                alpha: .5,
                              ),
                            ),
                          Positioned(
                            top: 4,
                            right: 4,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.cardSurfaceBg,
                              ),
                              child: Icon(
                                checked
                                    ? Icons.check_circle_rounded
                                    : Icons.circle_outlined,
                                color: checked
                                    ? theme.accent
                                    : theme.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            );
            return SizedBox(
              height: MediaQuery.sizeOf(context).height * .56,
              child: Column(
                children: [
                  Expanded(
                    child: CustomScrollView(
                      slivers: [
                        SliverToBoxAdapter(
                          child: TextFormField(
                            initialValue: title,
                            onChanged: (value) =>
                                update(() => title = value.trim()),
                            style: TextStyle(color: theme.textPrimary),
                            decoration: const InputDecoration(
                              labelText: '相册名称',
                            ),
                          ),
                        ),
                        if (allowShare)
                          SliverToBoxAdapter(
                            child: CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(
                                '共享给 TA',
                                style: TextStyle(color: theme.textPrimary),
                              ),
                              value: share,
                              onChanged: (value) =>
                                  update(() => share = value == true),
                            ),
                          ),
                        const SliverToBoxAdapter(child: SizedBox(height: 10)),
                        grid(0, count),
                        if (entries.length > count) ...[
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              child: Text(
                                '从其他照片添加',
                                style: TextStyle(color: theme.textPrimary),
                              ),
                            ),
                          ),
                          grid(count, entries.length - count),
                        ],
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: Text(
                          '取消',
                          style: TextStyle(color: theme.textSecondary),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: theme.controlActiveFg,
                            backgroundColor: theme.controlActiveBg,
                          ),
                          onPressed: selected.isEmpty || title.isEmpty
                              ? null
                              : () => Navigator.pop(context, (
                                  title: title,
                                  ids: Set<String>.of(selected),
                                  share: allowShare && share,
                                )),
                          child: Text(
                            '建册 · ${selected.length} 张',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    ),
  );
}

class SmartAlbumCarousel extends StatefulWidget {
  const SmartAlbumCarousel({
    super.key,
    required this.suggestions,
    required this.theme,
    required this.isPaired,
    required this.dpr,
    required this.onDismiss,
    required this.onCreate,
    required this.onPreview,
  });
  final List<SmartAlbumSuggestion> suggestions;
  final AdaptivePhotoTheme theme;
  final bool isPaired;
  final double dpr;
  final ValueChanged<SmartAlbumSuggestion> onDismiss;
  final void Function(SmartAlbumSuggestion, bool) onCreate;
  final void Function(SmartAlbumSuggestion, bool) onPreview;

  @override
  State<SmartAlbumCarousel> createState() => _SmartAlbumCarouselState();
}

class _SmartAlbumCarouselState extends State<SmartAlbumCarousel> {
  int _page = 0;
  @override
  Widget build(BuildContext context) {
    final items = widget.suggestions;
    Widget card(SmartAlbumSuggestion item) => SmartAlbumSuggestionCard(
      key: ValueKey(item.clusterId),
      suggestion: item,
      theme: widget.theme,
      isPaired: widget.isPaired,
      dpr: widget.dpr,
      multiple: items.length > 1,
      onDismiss: () => widget.onDismiss(item),
      onCreateAlbum: widget.onCreate,
      onPreview: (share) => widget.onPreview(item, share),
    );
    if (items.length == 1) return card(items.first);
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height:
              94 +
              68 * scale +
              (widget.isPaired ? 50 : 0) +
              (scale > 1.55 || MediaQuery.sizeOf(context).width < 310 ? 54 : 0),
          child: PageView.builder(
            itemCount: items.length,
            onPageChanged: (index) => setState(() => _page = index),
            itemBuilder: (_, index) => Align(
              alignment: Alignment.topCenter,
              child: card(items[index]),
            ),
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < items.length; i++)
              Container(
                margin: const EdgeInsets.all(3),
                height: 5,
                width: i == _page.clamp(0, items.length - 1) ? 16 : 5,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  color: i == _page.clamp(0, items.length - 1)
                      ? widget.theme.accent
                      : widget.theme.cardBorderColor,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
