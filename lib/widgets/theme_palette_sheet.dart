import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import 'liquid_glass.dart';
import 'spring_pressable.dart';

/// V7.0 首页快捷「主题画板抽屉」：
/// 展示 5 张真实微缩实体材质样卡（直观体现纸底、装裱框与点缀色实质差异），
/// 内嵌「封面微光呼应」开关，支持单点平滑切换主题。
Future<void> showThemePaletteSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  ValueChanged<GalleryThemeId>? onThemeSelected,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return _ThemePaletteSheetBody(
        libraryStore: libraryStore,
        fallbackTheme: theme,
        onThemeSelected: onThemeSelected,
      );
    },
  );
}

class _ThemePaletteSheetBody extends StatelessWidget {
  const _ThemePaletteSheetBody({
    required this.libraryStore,
    required this.fallbackTheme,
    this.onThemeSelected,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme fallbackTheme;
  final ValueChanged<GalleryThemeId>? onThemeSelected;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: libraryStore,
      builder: (context, _) {
        final activeId = libraryStore.galleryTheme;
        final ambientEnabled = libraryStore.ambientTintEnabled;
        final currentTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: activeId,
          ambientTintEnabled: false,
        );
        final media = MediaQuery.of(context);
        final maxH = (media.size.height * 0.78).clamp(240.0, 560.0);

        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxH),
              child: LiquidGlassContainer(
                key: const Key('theme_palette_sheet'),
                theme: currentTheme,
                fillColor: currentTheme.glassFillElevated,
                borderRadius: 26,
                blurSigma: 12,
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 18),
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: 36,
                          height: 3.5,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: currentTheme.textSecondary.withValues(
                              alpha: 0.35,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '画廊主题与材质',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: currentTheme.textPrimary,
                                    fontSize: 18,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '每套主题拥有独立纸纹、装裱相框与翻阅质感',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: currentTheme.textSecondary,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Semantics(
                            button: true,
                            label: '关闭主题画板',
                            child: SpringPressable(
                              key: const Key('theme_palette_close_btn'),
                              onTap: () => Navigator.of(context).pop(),
                              borderRadius: 999,
                              rippleColor: currentTheme.accent,
                              child: Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: currentTheme.paperFrameBg,
                                  border: Border.all(
                                    color: currentTheme.cardBorderColor,
                                  ),
                                ),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: currentTheme.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        physics: const BouncingScrollPhysics(),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            for (int i = 0; i < GalleryThemePack.all.length; i++) ...<Widget>[
                              if (i > 0) const SizedBox(width: 10),
                              _ThemeSwatchCard(
                                pack: GalleryThemePack.all[i],
                                selected:
                                    GalleryThemePack.all[i].id == activeId,
                                onTap: () {
                                  V3HapticsBridge.trigger('glass_switch');
                                  libraryStore.setGalleryTheme(
                                    GalleryThemePack.all[i].id,
                                  );
                                  onThemeSelected?.call(
                                    GalleryThemePack.all[i].id,
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(18),
                          color: currentTheme.paperFrameBg,
                          border: Border.all(
                            color: currentTheme.cardBorderColor,
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Text(
                                    '封面微光呼应',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.bodyStyle(
                                      color: currentTheme.textPrimary,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '开启后画布轻柔呼应相册色调，关闭则保持纯净纸面',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: currentTheme.textSecondary,
                                      fontSize: 11.2,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Switch(
                              key: const Key('theme_ambient_tint_switch'),
                              value: ambientEnabled,
                              activeTrackColor: currentTheme.accent,
                              activeThumbColor: currentTheme.onAccent,
                              onChanged: (val) {
                                V3HapticsBridge.trigger('light_tap');
                                libraryStore.setAmbientTintEnabled(val);
                              },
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
        );
      },
    );
  }
}

class _ThemeSwatchCard extends StatelessWidget {
  const _ThemeSwatchCard({
    required this.pack,
    required this.selected,
    required this.onTap,
  });

  final GalleryThemePack pack;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final double cardWidth = textScale > 1.25 ? 122.0 : 112.0;

    return Semantics(
      button: true,
      selected: selected,
      label: '${pack.label}，${pack.subtitle}',
      child: SpringPressable(
        key: Key('theme_option_${pack.id.storageValue}'),
        onTap: onTap,
        borderRadius: 18,
        pressedScale: 0.96,
        rippleColor: pack.accent,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          width: cardWidth,
          padding: const EdgeInsets.all(9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: pack.canvasBase,
            border: Border.all(
              color: selected ? pack.accent : pack.cardBorder,
              width: selected ? 1.8 : 0.8,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(
                  alpha: pack.isDark ? 0.28 : 0.08,
                ),
                blurRadius: selected ? 12 : 6,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              SizedBox(
                height: 76,
                width: double.infinity,
                child: Container(
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      (pack.photoRadius * 0.65).clamp(5.0, 12.0),
                    ),
                    color: pack.paperSurface,
                    border: Border.all(
                      color: pack.frameStyle == GalleryFrameStyle.specimenDoubleLine
                          ? pack.accent.withValues(alpha: 0.36)
                          : pack.cardBorder,
                      width: 0.7,
                    ),
                  ),
                  child: Stack(
                    children: <Widget>[
                      Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(4),
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: <Color>[
                              pack.secondaryAccent.withValues(alpha: 0.36),
                              pack.accent.withValues(alpha: 0.24),
                            ],
                          ),
                        ),
                      ),
                      if (pack.frameStyle == GalleryFrameStyle.postcardTape)
                        Positioned(
                          top: 2,
                          left: 2,
                          child: Container(
                            width: 12,
                            height: 4,
                            color: Colors.white.withValues(alpha: 0.65),
                          ),
                        ),
                      if (pack.frameStyle == GalleryFrameStyle.galleryRecessedMat)
                        Positioned(
                          right: 2,
                          bottom: 2,
                          child: Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              border: Border.all(color: pack.accent, width: 0.8),
                            ),
                          ),
                        ),
                      if (selected)
                        Positioned(
                          right: 3,
                          top: 3,
                          child: Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: pack.accent,
                            ),
                            child: Icon(
                              Icons.check_rounded,
                              size: 11,
                              color: pack.isDark
                                  ? const Color(0xFF161412)
                                  : Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 7),
              Row(
                children: <Widget>[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: pack.accent,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      pack.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: pack.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 1.5),
              Text(
                pack.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: pack.textSecondary,
                  fontSize: 9.8,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
