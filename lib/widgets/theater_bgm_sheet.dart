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
}) async {
  bool picking = false;

  await showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: sheetKey,
    maxHeightFactor: 0.72,
    contentPadding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
    builder: (sheetCtx) {
      return StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          return ListenableBuilder(
            listenable: libraryStore,
            builder: (sheetCtx, _) {
              final AlbumModel latest =
                  libraryStore.albumById(albumId) ?? fallbackAlbum;
              final bool hasCustom = latest.hasCustomBgm;
              final String currentTitle = hasCustom
                  ? ((latest.bgmTitle != null &&
                            latest.bgmTitle!.trim().isNotEmpty)
                        ? latest.bgmTitle!.trim()
                        : '专属配乐')
                  : '默认 · 海浪轻语';

              final bool isLight = theme.isLight;
              final Color cardFill = isLight
                  ? theme.surfaceSecondary.withValues(alpha: 0.76)
                  : Colors.white.withValues(alpha: 0.06);
              final Color cardBorder = isLight
                  ? theme.cardBorderColor
                  : Colors.white.withValues(alpha: 0.10);
              final Color primaryBg = isLight
                  ? theme.controlActiveBg
                  : const Color(0xFFF5EFE8);
              final Color primaryFg = isLight
                  ? theme.controlActiveFg
                  : const Color(0xFF161412);
              final Color secondaryBg = isLight
                  ? theme.surfaceSecondary.withValues(alpha: 0.72)
                  : Colors.white.withValues(alpha: 0.08);
              final Color secondaryBorder = isLight
                  ? theme.cardBorderColor
                  : Colors.white.withValues(alpha: 0.14);

              return SingleChildScrollView(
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
                            color: theme.accent.withValues(
                              alpha: isLight ? 0.12 : 0.20,
                            ),
                          ),
                          child: Icon(
                            Icons.music_note_rounded,
                            size: 18,
                            color: theme.accent,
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
                              color: theme.textPrimary,
                              letterSpacing: 0.4,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Semantics(
                          button: true,
                          label: '关闭剧场配乐',
                          child: SpringPressable(
                            onTap: () => Navigator.of(sheetCtx).pop(),
                            borderRadius: 999,
                            rippleColor: theme.accent,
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
                                color: theme.textSecondary,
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
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: hasCustom
                                      ? theme.accent.withValues(
                                          alpha: isLight ? 0.14 : 0.22,
                                        )
                                      : theme.textSecondary.withValues(
                                          alpha: isLight ? 0.10 : 0.14,
                                        ),
                                ),
                                child: Text(
                                  hasCustom ? '专属配乐' : '默认氛围',
                                  style: ThemeTypography.metaStyle(
                                    fontSize: 10.2,
                                    fontWeight: FontWeight.w500,
                                    color: hasCustom
                                        ? theme.accent
                                        : theme.textSecondary,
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
                              color: theme.textPrimary,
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
                              color: theme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    SpringPressable(
                      key: pickButtonKey,
                      onTap: picking
                          ? null
                          : () async {
                              setSheetState(() => picking = true);
                              try {
                                final bool shouldClose = await onPickAudio();
                                if (shouldClose && sheetCtx.mounted) {
                                  Navigator.of(sheetCtx).pop();
                                }
                              } finally {
                                if (sheetCtx.mounted) {
                                  setSheetState(() => picking = false);
                                }
                              }
                            },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      hapticCue: 'light_tap',
                      child: Container(
                        height: 46,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: primaryBg,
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
                                picking ? '挑选音乐中…' : '选择本地音乐',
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
                    const SizedBox(height: 6),
                    Text(
                      '支持 MP3 / M4A / FLAC / WAV 等常见本地音频',
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        fontSize: 11,
                        color: theme.textSecondary,
                      ),
                    ),
                    if (hasCustom || showResetWhenDefault) ...<Widget>[
                      const SizedBox(height: 10),
                      SpringPressable(
                        key: resetButtonKey,
                        onTap: picking
                            ? null
                            : () async {
                                final bool shouldClose =
                                    await onResetToDefault();
                                if (shouldClose && sheetCtx.mounted) {
                                  Navigator.of(sheetCtx).pop();
                                }
                              },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        hapticCue: 'light_tap',
                        child: Container(
                          height: 44,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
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
                                color: hasCustom
                                    ? theme.accent
                                    : theme.textSecondary,
                              ),
                              const SizedBox(width: 7),
                              Flexible(
                                child: Text(
                                  hasCustom ? '恢复默认海浪音' : '默认海浪音 · 使用中',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.bodyStyle(
                                    fontSize: 13.2,
                                    color: hasCustom
                                        ? theme.textPrimary
                                        : theme.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          );
        },
      );
    },
  );
}
