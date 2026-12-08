import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'spring_pressable.dart';

/// V11.2 全站共享高定「剧场配乐」弹层：
/// 统一 `MemoryPlayerPage` 与 `MomentsTheaterHubPage` 两处配乐配置交互与视觉语言，
/// 自适应暗夜影院与全系亮/暗画廊主题，并在窄屏/矮横屏下零溢出。
Future<void> showTheaterBgmSheet({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required String albumId,
  required AlbumModel fallbackAlbum,
  required Future<bool> Function() onPickAudio,
  required Future<bool> Function() onResetToDefault,
  Key sheetKey = const Key('theater_bgm_sheet'),
  Key pickButtonKey = const Key('theater_bgm_pick_btn'),
  Key resetButtonKey = const Key('theater_bgm_reset_btn'),
  String title = '剧场配乐',
  bool showResetWhenDefault = false,
  Listenable? themeListenable,
  AdaptivePhotoTheme Function()? themeResolver,
}) async {
  bool busy = false;
  final bool isCompactHeight = MediaQuery.sizeOf(context).height < 520.0;

  void popSheetSafely(BuildContext sheetCtx) {
    if (!sheetCtx.mounted) return;
    if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
    Navigator.of(sheetCtx).pop();
  }

  await showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: sheetKey,
    // 契约 G：本弹层自带精致标题行与 44×44 关闭钮，关闭宿主悬浮关闭钮彻底杜绝双关闭钮重影撞车。
    showFloatingClose: false,
    maxHeightFactor: isCompactHeight ? 0.90 : 0.72,
    contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
    themeListenable: themeListenable ?? libraryStore,
    themeResolver:
        themeResolver ??
        () => AdaptivePhotoTheme.fromGalleryTheme(
          themeId: libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: false,
        ),
    builder: (sheetCtx) {
      return StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return PopScope(
            canPop: !busy,
            child: ListenableBuilder(
              listenable: libraryStore,
              builder: (sheetCtx, _) {
                final AdaptivePhotoTheme activeTheme =
                    GalleryModalSheetScope.themeOf(sheetCtx) ?? theme;
                final AlbumModel latest =
                    libraryStore.albumById(albumId) ?? fallbackAlbum;
                final bool hasCustom = latest.hasCustomBgm;
                final String currentTitle = hasCustom
                    ? ((latest.bgmTitle != null &&
                              latest.bgmTitle!.trim().isNotEmpty)
                          ? latest.bgmTitle!.trim()
                          : '专属配乐')
                    : '默认 · 海浪轻语';

                final bool isLight = activeTheme.isLight;
                final Color cardFill = activeTheme.surfaceSecondary.withValues(
                  alpha: isLight ? 0.76 : 0.86,
                );
                final Color cardBorder = activeTheme.cardBorderColor;
                final Color primaryBg = activeTheme.controlActiveBg;
                final Color primaryFg = activeTheme.controlActiveFg;
                final Color secondaryBg = activeTheme.surfaceSecondary
                    .withValues(alpha: isLight ? 0.72 : 0.78);
                final Color secondaryBorder = activeTheme.cardBorderColor;
                final bool resetEnabled = !busy && hasCustom;

                return SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: activeTheme.accent.withValues(
                                alpha: isLight ? 0.12 : 0.20,
                              ),
                            ),
                            child: Icon(
                              Icons.music_note_rounded,
                              size: 18,
                              color: activeTheme.accent,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.titleStyle(
                                fontSize: 16.5,
                                color: activeTheme.textPrimary,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Semantics(
                            button: true,
                            enabled: !busy,
                            excludeSemantics: true,
                            label: '关闭剧场配乐',
                            child: SpringPressable(
                              onTap: busy ? null : () => popSheetSafely(sheetCtx),
                              borderRadius: 999,
                              rippleColor: activeTheme.accent,
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: secondaryBg,
                                      border: Border.all(
                                        color: secondaryBorder,
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.close_rounded,
                                      size: 17,
                                      color: busy
                                          ? activeTheme.textSecondary
                                                .withValues(alpha: 0.42)
                                          : activeTheme.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          color: cardFill,
                          border: Border.all(color: cardBorder, width: 0.7),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    '当前正在使用',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 11,
                                      color: activeTheme.textSecondary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2.5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: hasCustom
                                        ? activeTheme.accent
                                        : activeTheme.cardSurfaceBg,
                                    border: hasCustom
                                        ? null
                                        : Border.all(
                                            color: activeTheme.cardBorderColor,
                                            width: 0.7,
                                          ),
                                  ),
                                  child: Text(
                                    hasCustom ? '专属配乐' : '默认氛围',
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w600,
                                      color: hasCustom
                                          ? activeTheme.onAccent
                                          : activeTheme.textPrimary,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Text(
                              currentTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                fontSize: 14.8,
                                fontWeight: FontWeight.w600,
                                color: activeTheme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              hasCustom
                                  ? '相册专属本地音乐 · 柔和平衡响度播放'
                                  : '内置轻柔海浪白噪音 · 不打断回忆叙事',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                fontSize: 11.5,
                                color: activeTheme.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Semantics(
                        button: true,
                        enabled: !busy,
                        excludeSemantics: true,
                        label: busy ? '正在处理音乐' : '选择本地音乐',
                        child: SpringPressable(
                          key: pickButtonKey,
                          onTap: busy
                              ? null
                              : () async {
                                  setSheetState(() => busy = true);
                                  try {
                                    final bool shouldClose = await onPickAudio();
                                    if (shouldClose && sheetCtx.mounted) {
                                      popSheetSafely(sheetCtx);
                                    }
                                  } catch (_) {
                                    // 异常交由调用方或静默收尾，绝不锁死弹窗交互。
                                  } finally {
                                    if (sheetCtx.mounted) {
                                      setSheetState(() => busy = false);
                                    }
                                  }
                                },
                          borderRadius: 999,
                          rippleColor: activeTheme.accent,
                          hapticCue: 'light_tap',
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 46),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: busy
                                    ? primaryBg.withValues(alpha: 0.62)
                                    : primaryBg,
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.library_music_outlined,
                                    size: 17,
                                    color: primaryFg,
                                  ),
                                  const SizedBox(width: 7),
                                  Flexible(
                                    child: Text(
                                      busy ? '挑选音乐中…' : '选择本地音乐',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.bodyStyle(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w600,
                                        color: primaryFg,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '支持 MP3 / M4A / FLAC / WAV 等常见本地音频',
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          fontSize: 11,
                          color: activeTheme.textSecondary,
                        ),
                      ),
                      if (hasCustom || showResetWhenDefault) ...<Widget>[
                        const SizedBox(height: 10),
                        Semantics(
                          button: true,
                          enabled: resetEnabled,
                          excludeSemantics: true,
                          label: hasCustom ? '恢复默认海浪音' : '默认海浪音使用中',
                          child: SpringPressable(
                            key: resetButtonKey,
                            onTap: !resetEnabled
                                ? null
                                : () async {
                                    setSheetState(() => busy = true);
                                    try {
                                      final bool shouldClose =
                                          await onResetToDefault();
                                      if (shouldClose && sheetCtx.mounted) {
                                        popSheetSafely(sheetCtx);
                                      }
                                    } catch (_) {
                                      // 防止未捕获异常锁死互斥锁或弹窗。
                                    } finally {
                                      if (sheetCtx.mounted) {
                                        setSheetState(() => busy = false);
                                      }
                                    }
                                  },
                            borderRadius: 999,
                            rippleColor: activeTheme.accent,
                            hapticCue: 'light_tap',
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(minHeight: 44),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: secondaryBg,
                                  border: Border.all(
                                    color: secondaryBorder,
                                    width: 0.7,
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.waves_rounded,
                                      size: 16,
                                      color: resetEnabled
                                          ? activeTheme.accent
                                          : activeTheme.textSecondary,
                                    ),
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        hasCustom
                                            ? '恢复默认海浪音'
                                            : '默认海浪音 · 使用中',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.bodyStyle(
                                          fontSize: 13.2,
                                          color: resetEnabled
                                              ? activeTheme.textPrimary
                                              : activeTheme.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          );
        },
      );
    },
  );
}
