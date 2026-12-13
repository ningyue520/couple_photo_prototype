import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_window_spec.dart';
import '../../theme/theme_typography.dart';
import '../../utils/album_day_chapters.dart';
import '../../utils/image_providers.dart';
import '../../widgets/album_cover_crop_sheet.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/optical_surface_card.dart';
import '../../widgets/sailing_chapter_track.dart';
import '../../widgets/spring_pressable.dart';
import '../album_page.dart';

/// 相册页照片筛选枚举（供相册主视图与平板双栏扉页共享）。
enum AlbumPhotoFilter {
  all,
  featured,
  motion,
  mineOnly,
  partnerOnly,
  mutualFavorite,
}

/// V11.0 平板竖屏横向双拼精装头卡（左封面 + 右标题/元数据/快捷动作，总高严格 `<= 170dp`）。
class TabletAlbumPortraitHeroCard extends StatelessWidget {
  const TabletAlbumPortraitHeroCard({
    super.key,
    required this.album,
    required this.theme,
    required this.interactionStore,
    required this.canManage,
    required this.isSelecting,
    required this.onBack,
    required this.onAddPhotos,
    required this.onToggleSelecting,
    required this.onMoreTap,
    this.headerExtraBadge,
    this.onOpenCoupleTriage,
    this.onOpenCoView,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final MemoryInteractionStore interactionStore;
  final bool canManage;
  final bool isSelecting;
  final VoidCallback onBack;
  final VoidCallback onAddPhotos;
  final VoidCallback onToggleSelecting;
  final VoidCallback onMoreTap;
  final Widget? headerExtraBadge;
  final VoidCallback? onOpenCoupleTriage;
  final VoidCallback? onOpenCoView;

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.paddingOf(context).top;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final windowSpec = AppWindowSpec.of(context);
    final cover = album.coverPhotoOrNull;
    final double cardRadius = theme.cardRadius.clamp(18.0, 22.0);
    final double photoRadius = theme.pack.photoRadius.clamp(12.0, 16.0);
    final double hPad = windowSpec.horizontalPadding;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: windowSpec.contentMaxWidth),
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, topPad + 10, hPad, 8),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final bool narrowHero = constraints.maxWidth < 660.0;
                final double coverWidth = narrowHero ? 142.0 : 172.0;
                final bool hasCoupleActions =
                    onOpenCoupleTriage != null || onOpenCoView != null;

                return OpticalRimOverlay(
                  theme: theme,
                  borderRadius: cardRadius,
                  inset: theme.cardBorderWidth,
                  child: Container(
                    key: const Key('album_tablet_portrait_hero_card'),
                    constraints: const BoxConstraints(minHeight: 158.0),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(cardRadius),
                      color: theme.paperFrameBg,
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                      boxShadow: theme.opticalCardShadows(compact: true),
                    ),
                    child: IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          // 左侧精装缩略封面
                          SizedBox(
                            width: coverWidth,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: 134.0,
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(
                                  photoRadius,
                                ),
                                child: cover != null
                                    ? AlbumCoverCropImage(
                                        album: album,
                                        image: PhotoImageProviders.stillForTier(
                                          cover.assetPath,
                                          tier: PhotoDecodeTier.editorialCard,
                                          logicalScreenWidth: 260,
                                          devicePixelRatio: dpr,
                                          isAnimated: cover.isAnimatedImage,
                                          sha256: cover.sha256,
                                        ),
                                      )
                                    : ColoredBox(
                                        color: theme.surfaceSecondary,
                                        child: Center(
                                          child: Icon(
                                            Icons.photo_album_outlined,
                                            size: 32,
                                            color: theme.textSecondary,
                                          ),
                                        ),
                                      ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 14),
                          // 右侧标题、日期与快捷操作区
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Semantics(
                                      button: true,
                                      label: '返回相册列表',
                                      child: SpringPressable(
                                        onTap: onBack,
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: Container(
                                          width: 34,
                                          height: 34,
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            color: theme.surfaceSecondary,
                                          ),
                                          child: Icon(
                                            Icons.arrow_back_ios_new_rounded,
                                            size: 15,
                                            color: theme.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Row(
                                        children: <Widget>[
                                          if (album.category.trim().isNotEmpty &&
                                              !narrowHero)
                                            Flexible(
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 3,
                                                    ),
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                        999,
                                                      ),
                                                  color: theme.surfaceSecondary,
                                                ),
                                                child: Text(
                                                  album.category,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        fontSize: 10.8,
                                                        color:
                                                            theme.textPrimary,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                      ),
                                                ),
                                              ),
                                            ),
                                          if (headerExtraBadge != null &&
                                              !narrowHero) ...<Widget>[
                                            const SizedBox(width: 6),
                                            Flexible(child: headerExtraBadge!),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    _PortraitHeroPillBtn(
                                      icon: Icons.add_photo_alternate_outlined,
                                      label: '加图',
                                      theme: theme,
                                      accentIcon: true,
                                      onTap: onAddPhotos,
                                    ),
                                    const SizedBox(width: 6),
                                    _PortraitHeroPillBtn(
                                      label: isSelecting ? '完成' : '管理',
                                      theme: theme,
                                      active: isSelecting,
                                      onTap: canManage
                                          ? onToggleSelecting
                                          : null,
                                    ),
                                    const SizedBox(width: 6),
                                    Semantics(
                                      button: true,
                                      excludeSemantics: true,
                                      label: '更多相册操作',
                                      child: SpringPressable(
                                        onTap: onMoreTap,
                                        borderRadius: 999,
                                        rippleColor: theme.accent,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                            minWidth: 44,
                                            minHeight: 44,
                                          ),
                                          child: Center(
                                            child: Container(
                                              width: 34,
                                              height: 34,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: theme.surfaceSecondary,
                                              ),
                                              child: Icon(
                                                Icons.more_horiz_rounded,
                                                size: 17,
                                                color: theme.textPrimary,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      album.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTheme.albumTitleStyle.copyWith(
                                        fontSize: narrowHero ? 20 : 22,
                                        height: 1.18,
                                        letterSpacing:
                                            theme.pack.titleLetterSpacing,
                                        color: theme.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Row(
                                      children: <Widget>[
                                        Expanded(
                                          child: Text(
                                            '${album.date} · ${album.coupleLabel}${album.subtitle.isNotEmpty ? ' · ${album.subtitle}' : ''}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style:
                                                ThemeTypography.monoMetaStyle(
                                                  fontSize: 11.5,
                                                  color: theme.textSecondary,
                                                ),
                                          ),
                                        ),
                                        if (!narrowHero &&
                                            onOpenCoupleTriage !=
                                                null) ...<Widget>[
                                          const SizedBox(width: 8),
                                          _PortraitHeroPillBtn(
                                            icon: Icons.favorite_border_rounded,
                                            label: '默契挑图',
                                            theme: theme,
                                            onTap: onOpenCoupleTriage,
                                          ),
                                        ],
                                        if (!narrowHero &&
                                            onOpenCoView != null) ...<Widget>[
                                          const SizedBox(width: 6),
                                          _PortraitHeroPillBtn(
                                            icon: Icons.group_outlined,
                                            label: '同屏翻看',
                                            theme: theme,
                                            onTap: onOpenCoView,
                                          ),
                                        ],
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                if (narrowHero &&
                                    (headerExtraBadge != null ||
                                        hasCoupleActions))
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: <Widget>[
                                      ?headerExtraBadge,
                                      if (onOpenCoupleTriage != null)
                                        _PortraitHeroPillBtn(
                                          icon: Icons.favorite_border_rounded,
                                          label: '默契挑图',
                                          theme: theme,
                                          onTap: onOpenCoupleTriage,
                                        ),
                                      if (onOpenCoView != null)
                                        _PortraitHeroPillBtn(
                                          icon: Icons.group_outlined,
                                          label: '同屏翻看',
                                          theme: theme,
                                          onTap: onOpenCoView,
                                        ),
                                    ],
                                  )
                                else
                                  ValueListenableBuilder<int>(
                                    valueListenable: interactionStore
                                        .totalExtraHeartsNotifier,
                                    builder: (context, _, _) {
                                      final hearts = interactionStore
                                          .totalHearts(album);
                                      return Text(
                                        '共 ${album.photos.length} 帧记忆 · $hearts 次心动',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.monoMetaStyle(
                                          fontSize: 11.2,
                                          color: theme.accent,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      );
                                    },
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _PortraitHeroPillBtn extends StatelessWidget {
  const _PortraitHeroPillBtn({
    this.icon,
    required this.label,
    required this.theme,
    required this.onTap,
    this.active = false,
    this.accentIcon = false,
  });

  final IconData? icon;
  final String label;
  final AdaptivePhotoTheme theme;
  final VoidCallback? onTap;
  final bool active;
  final bool accentIcon;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    final double fgAlpha = enabled ? 1.0 : 0.42;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: (active ? theme.controlActiveBg : theme.surfaceSecondary)
                .withValues(alpha: enabled ? 1.0 : 0.48),
            border: Border.all(
              color: (active ? theme.controlActiveBg : theme.cardBorderColor)
                  .withValues(alpha: enabled ? 1.0 : 0.45),
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(
                  icon,
                  size: 13.5,
                  color: (active
                          ? theme.controlActiveFg
                          : (accentIcon ? theme.accent : theme.textPrimary))
                      .withValues(alpha: fgAlpha),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  fontSize: 11.8,
                  fontWeight: FontWeight.w500,
                  color: (active ? theme.controlActiveFg : theme.textPrimary)
                      .withValues(alpha: fgAlpha),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// V11.0 平板横屏相册双栏装帧舞台：
/// - 左侧固定 `320dp` 精装扉页封面 + 共管/筛选胶囊 + 按天章节目录树（点击右侧平滑滚至当天）+ 底部快捷操作；
/// - 右侧自适应舞台（4–6 列连续双指缩放网格 / 2 栏精装大跨页画册流）。
class TabletAlbumSplitView extends StatelessWidget {
  const TabletAlbumSplitView({
    super.key,
    required this.album,
    required this.theme,
    required this.interactionStore,
    required this.layoutMode,
    required this.photoFilter,
    required this.motionCount,
    required this.featuredCount,
    required this.chapterByDayEnabled,
    required this.dayChapters,
    required this.activeChapterIndexNotifier,
    required this.isSelecting,
    required this.isReordering,
    required this.customOrderEnabled,
    required this.canManage,
    required this.onBack,
    required this.onAddPhotos,
    required this.onToggleSelecting,
    required this.onMoreTap,
    required this.onModeChanged,
    required this.onFilterChanged,
    required this.onToggleChapterByDay,
    required this.onSelectChapter,
    this.onToggleReorder,
    this.onResetChronological,
    this.onOpenCoupleTriage,
    this.onOpenCoView,
    this.headerExtraBadge,
    this.couplePaired = false,
    this.gridColumns,
    this.onCycleGridColumns,
    required this.rightStage,
  });

  static const double leftRailWidth = 320.0;

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final MemoryInteractionStore interactionStore;
  final AlbumLayoutMode layoutMode;
  final AlbumPhotoFilter photoFilter;
  final int motionCount;
  final int featuredCount;
  final bool chapterByDayEnabled;
  final List<AlbumDayChapter> dayChapters;
  final ValueListenable<int> activeChapterIndexNotifier;
  final bool isSelecting;
  final bool isReordering;
  final bool customOrderEnabled;
  final bool canManage;
  final VoidCallback onBack;
  final VoidCallback onAddPhotos;
  final VoidCallback? onToggleSelecting;
  final VoidCallback onMoreTap;
  final ValueChanged<AlbumLayoutMode> onModeChanged;
  final ValueChanged<AlbumPhotoFilter> onFilterChanged;
  final VoidCallback onToggleChapterByDay;
  final ValueChanged<AlbumDayChapter> onSelectChapter;
  final VoidCallback? onToggleReorder;
  final VoidCallback? onResetChronological;
  final VoidCallback? onOpenCoupleTriage;
  final VoidCallback? onOpenCoView;
  final Widget? headerExtraBadge;
  final bool couplePaired;
  final int? gridColumns;
  final VoidCallback? onCycleGridColumns;
  final Widget rightStage;

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final cover = album.coverPhotoOrNull;
    final bool hasMotion = motionCount > 0;
    final double photoRadius = theme.pack.photoRadius.clamp(12.0, 16.0);

    return Row(
      key: const Key('album_tablet_landscape_split_view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SizedBox(
          key: const Key('album_tablet_left_rail'),
          width: leftRailWidth,
          child: SafeArea(
            right: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 8, 12),
              child: DecoratedBox(
                key: const Key('split_left_pane_top'),
                decoration: BoxDecoration(
                  color: theme.paperFrameBg.withValues(
                    alpha: theme.isLight ? 0.94 : 0.92,
                  ),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: 0.6,
                  ),
                  boxShadow: theme.opticalCardShadows(compact: true),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                  // 顶部轻栏：返回 + 模式切换（画册 / 网格）+ 更多
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                    child: Row(
                      children: <Widget>[
                        Semantics(
                          button: true,
                          label: '返回相册列表',
                          child: SpringPressable(
                            onTap: onBack,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.surfaceSecondary,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                              child: Icon(
                                Icons.arrow_back_ios_new_rounded,
                                size: 15.5,
                                color: theme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.all(2.5),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.surfaceSecondary,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  _RailModeSegment(
                                    label: '画册',
                                    active:
                                        layoutMode == AlbumLayoutMode.editorial,
                                    theme: theme,
                                    onTap: () =>
                                        onModeChanged(AlbumLayoutMode.editorial),
                                  ),
                                  _RailModeSegment(
                                    label: '网格',
                                    active: layoutMode == AlbumLayoutMode.grid,
                                    theme: theme,
                                    onTap: () =>
                                        onModeChanged(AlbumLayoutMode.grid),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Semantics(
                          button: true,
                          label: '更多相册操作',
                          child: SpringPressable(
                            onTap: onMoreTap,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              width: 36,
                              height: 36,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.surfaceSecondary,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: 0.6,
                                ),
                              ),
                              child: Icon(
                                Icons.more_horiz_rounded,
                                size: 17,
                                color: theme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // 可滚动精装扉页封面 + 筛选 + 懒加载章节目录树
                  Expanded(
                    child: CustomScrollView(
                      key: PageStorageKey<String>(
                        'album_tablet_left_rail_${album.albumId}',
                      ),
                      physics: const BouncingScrollPhysics(),
                      slivers: <Widget>[
                        SliverPadding(
                          padding: const EdgeInsets.fromLTRB(18, 2, 18, 0),
                          sliver: SliverToBoxAdapter(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                // 精装封面画框
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(
                                    photoRadius,
                                  ),
                                  child: AspectRatio(
                                    aspectRatio: 1.56,
                                    child: cover != null
                                        ? AlbumCoverCropImage(
                                            album: album,
                                            image:
                                                PhotoImageProviders.stillForTier(
                                                  cover.assetPath,
                                                  tier: PhotoDecodeTier
                                                      .editorialCard,
                                                  logicalScreenWidth:
                                                      leftRailWidth,
                                                  devicePixelRatio: dpr,
                                                  isAnimated:
                                                      cover.isAnimatedImage,
                                                  sha256: cover.sha256,
                                                ),
                                          )
                                        : ColoredBox(
                                            color: theme.surfaceSecondary,
                                            child: Center(
                                              child: Icon(
                                                Icons.photo_album_outlined,
                                                size: 36,
                                                color: theme.textSecondary,
                                              ),
                                            ),
                                          ),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                // 分类徽章 + 可选共管徽章槽位
                                Row(
                                  children: <Widget>[
                                    if (album.category.trim().isNotEmpty)
                                      Flexible(
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8.5,
                                            vertical: 3,
                                          ),
                                          decoration: BoxDecoration(
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            color: theme.surfaceSecondary,
                                          ),
                                          child: Text(
                                            album.category,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              fontSize: 10.8,
                                              color: theme.textPrimary,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                    if (headerExtraBadge != null) ...<Widget>[
                                      const SizedBox(width: 6),
                                      Flexible(child: headerExtraBadge!),
                                    ],
                                  ],
                                ),
                          const SizedBox(height: 8),
                          Text(
                            album.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.albumTitleStyle.copyWith(
                              fontSize: 21,
                              height: 1.2,
                              letterSpacing: theme.pack.titleLetterSpacing,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            couplePaired
                                ? '${album.date} · ${album.coupleLabel}'
                                : (album.coupleLabel == '我 & 你' ||
                                          album.coupleLabel == '小满 & 阿泽'
                                      ? album.date
                                      : '${album.date} · ${album.coupleLabel}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.monoMetaStyle(
                              fontSize: 11.4,
                              color: theme.textSecondary,
                            ),
                          ),
                          if (album.subtitle.trim().isNotEmpty) ...<Widget>[
                            const SizedBox(height: 4),
                            Text(
                              album.subtitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                fontSize: 12.0,
                                color: theme.textSecondary,
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          ValueListenableBuilder<int>(
                            valueListenable:
                                interactionStore.totalExtraHeartsNotifier,
                            builder: (context, _, _) {
                              final hearts = interactionStore.totalHearts(album);
                              return Text(
                                '${album.photos.length} 帧记忆 · $hearts 次心动',
                                style: ThemeTypography.monoMetaStyle(
                                  fontSize: 11.4,
                                  color: theme.accent,
                                  fontWeight: FontWeight.w500,
                                ),
                              );
                            },
                          ),

                          // 共管协同预留槽位（默契挑图 / 同屏翻相册）
                          if (onOpenCoupleTriage != null ||
                              onOpenCoView != null) ...<Widget>[
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: <Widget>[
                                if (onOpenCoupleTriage != null)
                                  _PortraitHeroPillBtn(
                                    icon: Icons.favorite_border_rounded,
                                    label: '默契挑图',
                                    theme: theme,
                                    onTap: onOpenCoupleTriage,
                                  ),
                                if (onOpenCoView != null)
                                  _PortraitHeroPillBtn(
                                    icon: Icons.group_outlined,
                                    label: '同屏翻看',
                                    theme: theme,
                                    onTap: onOpenCoView,
                                  ),
                              ],
                            ),
                          ],

                          const SizedBox(height: 14),
                          Divider(height: 1, color: theme.dividerColor),
                          const SizedBox(height: 12),

                          // 筛选胶囊条（全部 / 精选 / 动态）
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: <Widget>[
                              _RailFilterChip(
                                key: const Key('album_filter_all'),
                                label: '全部',
                                active: photoFilter == AlbumPhotoFilter.all,
                                theme: theme,
                                onTap: () =>
                                    onFilterChanged(AlbumPhotoFilter.all),
                              ),
                              _RailFilterChip(
                                key: const Key('album_filter_featured'),
                                label: featuredCount > 0
                                    ? '精选 $featuredCount'
                                    : '精选',
                                leadingIcon: Icons.favorite_rounded,
                                active:
                                    photoFilter == AlbumPhotoFilter.featured,
                                theme: theme,
                                onTap: () =>
                                    onFilterChanged(AlbumPhotoFilter.featured),
                              ),
                              if (hasMotion)
                                _RailFilterChip(
                                  key: const Key('album_filter_motion'),
                                  label: '动态 $motionCount',
                                  active:
                                      photoFilter == AlbumPhotoFilter.motion,
                                  theme: theme,
                                  onTap: () =>
                                      onFilterChanged(AlbumPhotoFilter.motion),
                                ),
                              if (couplePaired) ...<Widget>[
                                _RailFilterChip(
                                  key: const Key('album_filter_mine'),
                                  label: '我传的',
                                  active:
                                      photoFilter == AlbumPhotoFilter.mineOnly,
                                  theme: theme,
                                  onTap: () => onFilterChanged(
                                    AlbumPhotoFilter.mineOnly,
                                  ),
                                ),
                                _RailFilterChip(
                                  key: const Key('album_filter_partner'),
                                  label: 'Ta 传的',
                                  active:
                                      photoFilter ==
                                      AlbumPhotoFilter.partnerOnly,
                                  theme: theme,
                                  onTap: () => onFilterChanged(
                                    AlbumPhotoFilter.partnerOnly,
                                  ),
                                ),
                                _RailFilterChip(
                                  key: const Key('album_filter_mutual'),
                                  label: '双人挚爱',
                                  active:
                                      photoFilter ==
                                      AlbumPhotoFilter.mutualFavorite,
                                  theme: theme,
                                  onTap: () => onFilterChanged(
                                    AlbumPhotoFilter.mutualFavorite,
                                  ),
                                ),
                              ],
                              _RailFilterChip(
                                key: const Key('album_chapter_toggle'),
                                label: '按天分章',
                                active: chapterByDayEnabled,
                                theme: theme,
                                onTap: onToggleChapterByDay,
                              ),
                              if (gridColumns != null &&
                                  onCycleGridColumns != null)
                                _RailFilterChip(
                                  key: const Key('album_column_count_toggle'),
                                  label: '${gridColumns!}列',
                                  leadingIcon: Icons.grid_view_rounded,
                                  active: layoutMode == AlbumLayoutMode.grid,
                                  theme: theme,
                                  onTap: onCycleGridColumns!,
                                ),
                              if (onToggleReorder != null)
                                _RailFilterChip(
                                  key: const Key('album_sort_mode_chip'),
                                  label: isReordering
                                      ? '完成排序'
                                      : (customOrderEnabled
                                            ? '按时间排序'
                                            : '自定义顺序'),
                                  active: isReordering || customOrderEnabled,
                                  theme: theme,
                                  onTap: isReordering
                                      ? onToggleReorder!
                                      : (customOrderEnabled &&
                                                onResetChronological != null
                                            ? onResetChronological!
                                            : onToggleReorder!),
                                ),
                            ],
                          ),

                              // 按天自动生成的章节目录树标题
                              if (dayChapters.isNotEmpty) ...<Widget>[
                                const SizedBox(height: 16),
                                Row(
                                  children: <Widget>[
                                    Text(
                                      '章节目录',
                                      style:
                                          ThemeTypography.sectionHeadingStyle(
                                            color: theme.textPrimary,
                                            fontSize: 13.0,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                    const Spacer(),
                                    Text(
                                      '共 ${dayChapters.length} 天',
                                      style: ThemeTypography.monoMetaStyle(
                                        color: theme.textSecondary,
                                        fontSize: 11.0,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                              ],
                            ],
                          ),
                        ),
                        ),
                        if (dayChapters.isNotEmpty)
                          SliverSailingChapterTrack(
                            key: const Key('album_tablet_chapter_tree'),
                            padding: const EdgeInsets.fromLTRB(10, 0, 14, 12),
                            items: List<SailingChapterItem>.generate(
                              dayChapters.length,
                              (index) {
                                final AlbumDayChapter chapter =
                                    dayChapters[index];
                                final String subtitle =
                                    chapter.headerTitle.trim().isNotEmpty
                                        ? chapter.headerTitle.trim()
                                        : chapter.shortDateLabel;
                                return SailingChapterItem(
                                  id: chapter.dateKey,
                                  tag: chapter.displayTag,
                                  title: subtitle,
                                  trailingText: '${chapter.photos.length}',
                                  semanticLabel:
                                      '${chapter.displayTag} $subtitle，${chapter.photos.length}帧',
                                  itemKey: Key(
                                    'album_rail_chapter_${chapter.dateKey}',
                                  ),
                                );
                              },
                              growable: false,
                            ),
                            activeIndexNotifier: activeChapterIndexNotifier,
                            theme: theme,
                            onSelectIndex: (index) {
                              if (index >= 0 && index < dayChapters.length) {
                                onSelectChapter(dayChapters[index]);
                              }
                            },
                          )
                        else
                          const SliverToBoxAdapter(child: SizedBox(height: 12)),
                      ],
                    ),
                  ),

                  // 底部固定快捷操作栏（加图 / 管理多选）
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: theme.dividerColor.withValues(alpha: 0.72),
                          width: 0.6,
                        ),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Semantics(
                            button: true,
                            label: '向本相册添加照片',
                            child: SpringPressable(
                              onTap: onAddPhotos,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Container(
                                constraints: const BoxConstraints(
                                  minHeight: 44,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.controlActiveBg,
                                ),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: <Widget>[
                                    Icon(
                                      Icons.add_photo_alternate_outlined,
                                      size: 16,
                                      color: theme.controlActiveFg,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        '添置照片',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.metaStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w600,
                                          color: theme.controlActiveFg,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Semantics(
                          button: true,
                          enabled: canManage,
                          label: isSelecting ? '完成管理' : '管理多选',
                          child: SpringPressable(
                            onTap: canManage ? onToggleSelecting : null,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: Container(
                              constraints: const BoxConstraints(minHeight: 44),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: (isSelecting
                                        ? theme.accent.withValues(alpha: 0.22)
                                        : theme.surfaceSecondary)
                                    .withValues(alpha: canManage ? 1.0 : 0.45),
                                border: Border.all(
                                  color: theme.cardBorderColor.withValues(
                                    alpha: canManage ? 1.0 : 0.45,
                                  ),
                                  width: 0.6,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                isSelecting ? '完成' : '管理',
                                style: ThemeTypography.metaStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w500,
                                  color: (isSelecting
                                          ? theme.accent
                                          : theme.textPrimary)
                                      .withValues(
                                        alpha: canManage ? 1.0 : 0.42,
                                      ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            ),
          ),
        ),
        Expanded(
          key: const Key('album_tablet_right_stage'),
          child: rightStage,
        ),
      ],
    );
  }
}

class _RailModeSegment extends StatelessWidget {
  const _RailModeSegment({
    required this.label,
    required this.active,
    required this.theme,
    required this.onTap,
  });

  final String label;
  final bool active;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: AppMotion.reduceMotionOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : Colors.transparent,
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            fontSize: 12.0,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            color: active ? theme.controlActiveFg : theme.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _RailFilterChip extends StatelessWidget {
  const _RailFilterChip({
    super.key,
    required this.label,
    this.leadingIcon,
    required this.active,
    required this.theme,
    required this.onTap,
  });

  final String label;
  final IconData? leadingIcon;
  final bool active;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: AnimatedContainer(
          duration: AppMotion.reduceMotionOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: active ? theme.controlActiveBg : theme.cardSurfaceBg,
            border: Border.all(
              color: active ? theme.controlActiveBg : theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (leadingIcon != null) ...<Widget>[
                Icon(
                  leadingIcon,
                  size: 11.5,
                  color: active ? theme.controlActiveFg : theme.accent,
                ),
                const SizedBox(width: 3),
              ],
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  fontSize: 11.4,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? theme.controlActiveFg : theme.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 相册内页吸顶双行工具轻栏（从 `album_page.dart` 抽离以瘦身核心文件，手机与平板竖屏共享）。
class AlbumModeHeaderDelegate extends SliverPersistentHeaderDelegate {
  AlbumModeHeaderDelegate({
    required this.album,
    required this.theme,
    required this.topPadding,
    required this.isPinned,
    required this.isSelecting,
    required this.isReordering,
    required this.customOrderEnabled,
    required this.layoutMode,
    required this.photoFilter,
    required this.motionCount,
    required this.featuredCount,
    required this.chapterByDayEnabled,
    required this.dayChapters,
    required this.activeChapterIndexNotifier,
    required this.interactionStore,
    required this.onBack,
    required this.onToggleSelecting,
    required this.onMoreTap,
    required this.onModeChanged,
    required this.onFilterChanged,
    required this.onToggleChapterByDay,
    this.onToggleReorder,
    this.onResetChronological,
    required this.onOpenChapterToc,
    this.couplePaired = false,
    this.coupleCollabBadge,
    this.onOpenCoupleTriage,
    this.onOpenCoView,
    this.gridColumns,
    this.onCycleGridColumns,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final double topPadding;
  final bool isPinned;
  final bool isSelecting;
  final bool isReordering;
  final bool customOrderEnabled;
  final AlbumLayoutMode layoutMode;
  final AlbumPhotoFilter photoFilter;
  final int motionCount;
  final int featuredCount;
  final bool chapterByDayEnabled;
  final List<AlbumDayChapter> dayChapters;
  final ValueListenable<int> activeChapterIndexNotifier;
  final MemoryInteractionStore interactionStore;
  final VoidCallback onBack;
  final VoidCallback? onToggleSelecting;
  final VoidCallback onMoreTap;
  final ValueChanged<AlbumLayoutMode> onModeChanged;
  final ValueChanged<AlbumPhotoFilter> onFilterChanged;
  final VoidCallback onToggleChapterByDay;
  final VoidCallback? onToggleReorder;
  final VoidCallback? onResetChronological;
  final VoidCallback? onOpenChapterToc;
  final bool couplePaired;
  final Widget? coupleCollabBadge;
  final VoidCallback? onOpenCoupleTriage;
  final VoidCallback? onOpenCoView;
  final int? gridColumns;
  final VoidCallback? onCycleGridColumns;

  bool get _showSecondaryBar => album.photos.isNotEmpty;

  double get _effectiveTopPadding => isPinned ? topPadding : 0.0;

  @override
  double get minExtent =>
      _effectiveTopPadding + (_showSecondaryBar ? 92.0 : 54.0);

  @override
  double get maxExtent =>
      _effectiveTopPadding + (_showSecondaryBar ? 92.0 : 54.0);

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) {
    final bool pinned = isPinned;
    final hasMotion = motionCount > 0;
    final compact = MediaQuery.sizeOf(context).width <= 350;
    final bool showTocButton =
        chapterByDayEnabled && dayChapters.length >= 2 && onOpenChapterToc != null;

    final Widget layoutToggle = LiquidGlassContainer(
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: const EdgeInsets.all(2.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildSegment('画册', AlbumLayoutMode.editorial, compact: compact),
          _buildSegment('网格', AlbumLayoutMode.grid, compact: compact),
        ],
      ),
    );

    final Widget filterToggle = LiquidGlassContainer(
      key: hasMotion
          ? const Key('album_motion_filter_toggle')
          : const Key('album_featured_filter_toggle'),
      theme: theme,
      borderRadius: 999,
      blurSigma: 0,
      enableBlur: false,
      fillColor: theme.glassFillElevated,
      padding: EdgeInsets.all(compact ? 1.5 : 2.5),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildFilterSegment(
            key: const Key('album_filter_all'),
            label: '全部',
            active: photoFilter == AlbumPhotoFilter.all,
            compact: compact,
            onTap: () => onFilterChanged(AlbumPhotoFilter.all),
          ),
          _buildFilterSegment(
            key: const Key('album_filter_featured'),
            label: featuredCount > 0 ? '精选 $featuredCount' : '精选',
            active: photoFilter == AlbumPhotoFilter.featured,
            leadingIcon: Icons.favorite_rounded,
            compact: compact,
            onTap: () => onFilterChanged(AlbumPhotoFilter.featured),
          ),
          if (hasMotion)
            _buildFilterSegment(
              key: const Key('album_filter_motion'),
              label: '动态 $motionCount',
              active: photoFilter == AlbumPhotoFilter.motion,
              showMotionIcon: true,
              compact: compact,
              onTap: () => onFilterChanged(AlbumPhotoFilter.motion),
            ),
          if (couplePaired) ...<Widget>[
            _buildFilterSegment(
              key: const Key('album_filter_mine'),
              label: '我传的',
              active: photoFilter == AlbumPhotoFilter.mineOnly,
              compact: compact,
              onTap: () => onFilterChanged(AlbumPhotoFilter.mineOnly),
            ),
            _buildFilterSegment(
              key: const Key('album_filter_partner'),
              label: 'Ta 传的',
              active: photoFilter == AlbumPhotoFilter.partnerOnly,
              compact: compact,
              onTap: () => onFilterChanged(AlbumPhotoFilter.partnerOnly),
            ),
            _buildFilterSegment(
              key: const Key('album_filter_mutual'),
              label: '双人挚爱',
              active: photoFilter == AlbumPhotoFilter.mutualFavorite,
              compact: compact,
              onTap: () => onFilterChanged(AlbumPhotoFilter.mutualFavorite),
            ),
          ],
        ],
      ),
    );

    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Widget chapterToggle = SpringPressable(
      key: const Key('album_chapter_toggle'),
      onTap: onToggleChapterByDay,
      borderRadius: 999,
      rippleColor: theme.accent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 40),
        child: Center(
          widthFactor: 1.0,
          child: AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 8.5 : 10.5,
              vertical: 5.0,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: chapterByDayEnabled
                  ? theme.controlActiveBg
                  : theme.cardSurfaceBg,
              border: Border.all(
                color: chapterByDayEnabled
                    ? theme.controlActiveBg
                    : theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.view_day_outlined,
                  size: 12,
                  color: chapterByDayEnabled
                      ? theme.controlActiveFg
                      : theme.textSecondary,
                ),
                const SizedBox(width: 4),
                Text(
                  '按天分章',
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    fontSize: compact ? 11.0 : 11.5,
                    fontWeight: chapterByDayEnabled
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: chapterByDayEnabled
                        ? theme.controlActiveFg
                        : theme.textPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final AppWindowSpec windowSpec = AppWindowSpec.of(context);
    final bool isTabletPortraitStage =
        windowSpec.isTabletDevice && !windowSpec.useLeftNavRail;
    final double hPad = isTabletPortraitStage
        ? windowSpec.horizontalPadding
        : (compact ? 10.0 : 16.0);
    final Widget bar = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Container(
        key: const Key('album_mode_header_bar'),
        height: minExtent,
        decoration: BoxDecoration(
          color: pinned
              ? theme.surfacePrimary.withValues(alpha: 0.96)
              : Colors.transparent,
          border: Border(
            bottom: BorderSide(
              color: theme.dividerColor.withValues(alpha: pinned ? 0.65 : 0.24),
              width: 0.5,
            ),
          ),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isTabletPortraitStage
                  ? windowSpec.contentMaxWidth
                  : double.infinity,
            ),
            child: SizedBox(
              width: double.infinity,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  hPad,
                  _effectiveTopPadding,
                  hPad,
                  0,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
            SizedBox(
              height: _showSecondaryBar ? 45.0 : 52.0,
              child: Row(
                children: <Widget>[
                  if (pinned)
                    SpringPressable(
                      onTap: onBack,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          widthFactor: 1.0,
                          child: Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.arrow_back_ios_new_rounded,
                              size: 17,
                              color: theme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  layoutToggle,
                  const SizedBox(width: 8),
                  if (pinned) ...<Widget>[
                    const Spacer(),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        SpringPressable(
                          onTap: onToggleSelecting,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 40),
                            child: Center(
                              widthFactor: 1.0,
                              child: Opacity(
                                opacity: onToggleSelecting == null ? 0.42 : 1.0,
                                child: LiquidGlassContainer(
                                  theme: theme,
                                  borderRadius: 999,
                                  blurSigma: 0,
                                  enableBlur: false,
                                  fillColor: isSelecting
                                      ? theme.accent.withValues(alpha: 0.25)
                                      : theme.glassFillElevated,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 10 : 12,
                                    vertical: 6,
                                  ),
                                  child: Text(
                                    isSelecting ? '完成' : '管理',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: TextStyle(
                                      fontSize: compact ? 11.8 : 12.2,
                                      color: isSelecting
                                          ? theme.accent
                                          : theme.textPrimary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        SizedBox(width: compact ? 2 : 4),
                        SpringPressable(
                          onTap: onMoreTap,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 40,
                              minHeight: 40,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: LiquidGlassContainer(
                                theme: theme,
                                borderRadius: 999,
                                blurSigma: 0,
                                enableBlur: false,
                                fillColor: theme.glassFillElevated,
                                padding: EdgeInsets.all(compact ? 6.5 : 7.5),
                                child: Icon(
                                  Icons.more_horiz_rounded,
                                  size: 16,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else if (_showSecondaryBar) ...<Widget>[
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: ValueListenableBuilder<int>(
                          valueListenable:
                              interactionStore.totalExtraHeartsNotifier,
                          builder: (context, _, _) {
                            final hearts = interactionStore.totalHearts(album);
                            final String text = switch (photoFilter) {
                              AlbumPhotoFilter.motion => '$motionCount 帧动态',
                              AlbumPhotoFilter.featured =>
                                '精选 $featuredCount 帧',
                              AlbumPhotoFilter.mineOnly => '我传的',
                              AlbumPhotoFilter.partnerOnly => 'Ta 传的',
                              AlbumPhotoFilter.mutualFavorite => '双人挚爱',
                              AlbumPhotoFilter.all =>
                                '${album.photos.length} 帧 · $hearts 心动',
                            };
                            return Text(
                              text,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.monoMetaStyle(
                                fontSize: compact ? 11.0 : 11.5,
                                color: theme.textSecondary,
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ] else ...<Widget>[
                    const Spacer(),
                    if (coupleCollabBadge != null) ...<Widget>[
                      coupleCollabBadge!,
                      const SizedBox(width: 8),
                    ],
                    Text(
                      '0 帧',
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: 11.5,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_showSecondaryBar)
              SizedBox(
                height: 45.0,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            if (coupleCollabBadge != null) ...<Widget>[
                              coupleCollabBadge!,
                              const SizedBox(width: 8),
                            ],
                            filterToggle,
                            const SizedBox(width: 8),
                            chapterToggle,
                            if (gridColumns != null &&
                                onCycleGridColumns != null) ...<Widget>[
                              const SizedBox(width: 8),
                              Semantics(
                                button: true,
                                label: '切换网格列数，当前${gridColumns!}列',
                                child: SpringPressable(
                                  key: const Key('album_column_count_toggle'),
                                  onTap: onCycleGridColumns!,
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 40,
                                    ),
                                    child: Center(
                                      widthFactor: 1.0,
                                      child: Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compact ? 8.5 : 10.5,
                                          vertical: 5.0,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          color:
                                              layoutMode == AlbumLayoutMode.grid
                                              ? theme.accent.withValues(
                                                  alpha: theme.isLight
                                                      ? 0.14
                                                      : 0.24,
                                                )
                                              : theme.cardSurfaceBg,
                                          border: Border.all(
                                            color:
                                                layoutMode ==
                                                    AlbumLayoutMode.grid
                                                ? theme.accent.withValues(
                                                    alpha: 0.42,
                                                  )
                                                : theme.cardBorderColor,
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(
                                              Icons.grid_view_rounded,
                                              size: 12,
                                              color:
                                                  layoutMode ==
                                                      AlbumLayoutMode.grid
                                                  ? theme.accent
                                                  : theme.textSecondary,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              '${gridColumns!}列',
                                              maxLines: 1,
                                              softWrap: false,
                                              style: ThemeTypography.metaStyle(
                                                fontSize: compact ? 11.0 : 11.5,
                                                fontWeight: FontWeight.w600,
                                                color:
                                                    layoutMode ==
                                                        AlbumLayoutMode.grid
                                                    ? theme.accent
                                                    : theme.textPrimary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (onToggleReorder != null) ...<Widget>[
                              const SizedBox(width: 8),
                              Semantics(
                                button: true,
                                selected: isReordering || customOrderEnabled,
                                label: customOrderEnabled
                                    ? '自定义顺序，点击管理或恢复按时间排序'
                                    : '拖拽排序',
                                child: SpringPressable(
                                  key: const Key('album_sort_mode_chip'),
                                  onTap: isReordering
                                      ? onToggleReorder
                                      : (customOrderEnabled &&
                                                onResetChronological != null
                                            ? onResetChronological
                                            : onToggleReorder),
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      minHeight: 40,
                                    ),
                                    child: Center(
                                      widthFactor: 1.0,
                                      child: Container(
                                        padding: EdgeInsets.symmetric(
                                          horizontal: compact ? 8 : 10,
                                          vertical: 5,
                                        ),
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(
                                            999,
                                          ),
                                          color: (isReordering ||
                                                  customOrderEnabled)
                                              ? theme.controlActiveBg
                                              : theme.cardSurfaceBg,
                                          border: Border.all(
                                            color: (isReordering ||
                                                    customOrderEnabled)
                                                ? theme.controlActiveBg
                                                : theme.cardBorderColor,
                                            width: theme.cardBorderWidth,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Icon(
                                              customOrderEnabled &&
                                                      !isReordering
                                                  ? Icons.schedule_rounded
                                                  : Icons
                                                        .drag_indicator_rounded,
                                              size: 12,
                                              color: (isReordering ||
                                                      customOrderEnabled)
                                                  ? theme.controlActiveFg
                                                  : theme.textSecondary,
                                            ),
                                            const SizedBox(width: 4),
                                            Text(
                                              isReordering
                                                  ? '完成排序'
                                                  : (customOrderEnabled
                                                        ? '按时间排序'
                                                        : '自定义顺序'),
                                              maxLines: 1,
                                              softWrap: false,
                                              style: ThemeTypography.metaStyle(
                                                fontSize: compact ? 11.0 : 11.5,
                                                fontWeight: (isReordering ||
                                                        customOrderEnabled)
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                                color: (isReordering ||
                                                        customOrderEnabled)
                                                    ? theme.controlActiveFg
                                                    : theme.textPrimary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (couplePaired) ...<Widget>[
                              if (onOpenCoupleTriage != null) ...<Widget>[
                                const SizedBox(width: 8),
                                _PortraitHeroPillBtn(
                                  icon: Icons.favorite_border_rounded,
                                  label: '默契挑图',
                                  theme: theme,
                                  onTap: onOpenCoupleTriage,
                                ),
                              ],
                              if (onOpenCoView != null) ...<Widget>[
                                const SizedBox(width: 8),
                                _PortraitHeroPillBtn(
                                  icon: Icons.group_outlined,
                                  label: '同屏翻看',
                                  theme: theme,
                                  onTap: onOpenCoView,
                                ),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (showTocButton) ...<Widget>[
                      const SizedBox(width: 6),
                      ValueListenableBuilder<int>(
                        valueListenable: activeChapterIndexNotifier,
                        builder: (context, activeIdx, _) {
                          final safeIdx = activeIdx.clamp(
                            0,
                            dayChapters.length - 1,
                          );
                          final activeChapter = dayChapters[safeIdx];
                          return SpringPressable(
                            key: const Key('album_chapter_toc_btn'),
                            onTap: onOpenChapterToc,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 40),
                              child: Center(
                                widthFactor: 1.0,
                                child: Container(
                                  padding: EdgeInsets.symmetric(
                                    horizontal: compact ? 6.5 : 10,
                                    vertical: 5.0,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.paperFrameBg,
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Text(
                                    '${activeChapter.displayTag} ▾',
                                    maxLines: 1,
                                    softWrap: false,
                                    style: ThemeTypography.monoMetaStyle(
                                      color: theme.accent,
                                      fontSize: compact ? 10.2 : 11.4,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.4,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                  ],
                ),
              ),
          ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return RepaintBoundary(child: bar);
  }

  Widget _buildSegment(
    String label,
    AlbumLayoutMode mode, {
    required bool compact,
  }) {
    final active = layoutMode == mode;
    return Builder(
      builder: (context) {
        final bool reduceMotion = AppMotion.reduceMotionOf(context);
        return Semantics(
          button: true,
          selected: active,
          label: label,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => onModeChanged(mode),
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 9.0 : 12.5,
                vertical: 6.0,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active ? theme.controlActiveBg : Colors.transparent,
              ),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: compact ? 11.2 : 12.2,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? theme.controlActiveFg : theme.textSecondary,
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildFilterSegment({
    required Key key,
    required String label,
    required bool active,
    required VoidCallback onTap,
    required bool compact,
    bool showMotionIcon = false,
    IconData? leadingIcon,
  }) {
    final IconData? resolvedIcon =
        leadingIcon ?? (showMotionIcon ? Icons.motion_photos_on_rounded : null);
    return Builder(
      builder: (context) {
        final bool reduceMotion = AppMotion.reduceMotionOf(context);
        return Semantics(
          button: true,
          selected: active,
          label: label,
          child: GestureDetector(
            key: key,
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: AnimatedContainer(
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 5.0 : 9.5,
                vertical: 6.0,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: active ? theme.controlActiveBg : Colors.transparent,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (resolvedIcon != null) ...<Widget>[
                    Icon(
                      resolvedIcon,
                      size: compact ? 9.5 : 11.5,
                      color: active ? theme.controlActiveFg : theme.accent,
                    ),
                    SizedBox(width: compact ? 1.5 : 3),
                  ],
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: compact ? 10.2 : 11.8,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                      color: active
                          ? theme.controlActiveFg
                          : theme.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  bool shouldRebuild(covariant AlbumModeHeaderDelegate oldDelegate) {
    return oldDelegate.album != album ||
        oldDelegate.topPadding != topPadding ||
        oldDelegate.isPinned != isPinned ||
        oldDelegate.isSelecting != isSelecting ||
        oldDelegate.isReordering != isReordering ||
        oldDelegate.customOrderEnabled != customOrderEnabled ||
        oldDelegate.layoutMode != layoutMode ||
        oldDelegate.photoFilter != photoFilter ||
        oldDelegate.motionCount != motionCount ||
        oldDelegate.featuredCount != featuredCount ||
        oldDelegate.chapterByDayEnabled != chapterByDayEnabled ||
        oldDelegate.gridColumns != gridColumns ||
        oldDelegate.couplePaired != couplePaired ||
        oldDelegate.coupleCollabBadge != coupleCollabBadge ||
        (oldDelegate.onOpenCoupleTriage == null) !=
            (onOpenCoupleTriage == null) ||
        (oldDelegate.onOpenCoView == null) != (onOpenCoView == null) ||
        (oldDelegate.onToggleReorder == null) != (onToggleReorder == null) ||
        (oldDelegate.onResetChronological == null) !=
            (onResetChronological == null) ||
        oldDelegate.dayChapters.length != dayChapters.length ||
        !mapEquals(oldDelegate.album.dayChapterTitles, album.dayChapterTitles) ||
        oldDelegate.theme.pack.id != theme.pack.id ||
        oldDelegate.theme.surfacePrimary != theme.surfacePrimary ||
        oldDelegate.theme.accent != theme.accent ||
        oldDelegate.theme.isLight != theme.isLight;
  }
}
