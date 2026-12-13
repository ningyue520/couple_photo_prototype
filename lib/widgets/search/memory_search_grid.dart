part of '../memory_search_sheet.dart';

extension _SearchGrid on _MemorySearchSheetBodyState {
  Widget _buildTabletPhotoSliverGrid({
    required BuildContext context,
    required List<({LibraryPhotoEntry entry, String matchHint})> photos,
    required String query,
    required AdaptivePhotoTheme theme,
    required double dpr,
  }) {
    final double textScale = MediaQuery.textScalerOf(
      context,
    ).scale(1.0).clamp(1.0, 1.35);
    final double screenW = MediaQuery.sizeOf(context).width;

    return SliverLayoutBuilder(
      builder: (context, constraints) {
        final double availW = constraints.crossAxisExtent.isFinite &&
                constraints.crossAxisExtent > 0
            ? constraints.crossAxisExtent
            : math.max(
                480.0,
                math.min(980.0, screenW - 40.0) -
                    (screenW >= 900.0 ? 52.0 : 36.0),
              );
        // 600~760dp 折叠屏采用 3 列防 4 列挤压截断，>=768dp 宽幅平板保持 4 列。
        final int crossAxisCount =
            (screenW < 768.0 || availW < 640.0) ? 3 : 4;
        const double spacing = 12.0;
        final double tileW =
            (availW - spacing * (crossAxisCount - 1)) / crossAxisCount;
        final double footerHeight = 42.0 * textScale + 18.0;
        final double tileExtent = math.max(168.0, tileW * 0.98 + footerHeight);

        return SliverGrid(
          key: const Key('search_tablet_photo_grid'),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            mainAxisSpacing: spacing,
            crossAxisSpacing: spacing,
            mainAxisExtent: tileExtent,
          ),
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final item = photos[index];
              return _selectable(photos[index].entry.photo.id, _TabletSearchPhotoCard(
                item: item,
                query: query,
                theme: theme,
                dpr: dpr,
                hasVoice: _photoHasVoice(item.entry.photo),
                onTap: () => _tapResult(photos, index),
              ));
            },
            childCount: photos.length,
          ),
        );
      },
    );
  }

}
