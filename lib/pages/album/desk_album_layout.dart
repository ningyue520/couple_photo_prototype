import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../theme/app_motion.dart';
import '../../theme/app_theme.dart';
import '../../theme/gallery_theme_pack.dart';
import '../../theme/theme_typography.dart';
import '../../utils/image_providers.dart';
import '../../widgets/framed_photo_shell.dart';
import '../../widgets/gallery_photo_card.dart';

/// 分支 E（`ui-v7-desk`）相册详情页专属错落相纸流：
/// 模拟「摊开整叠实体相纸在桌上慢慢翻」的质感——每张相纸顶部带半透明桌面纸胶带意象、
/// 底部为实体银盐宽底边签名区（含等宽序号、端正时间地点标与 4–6 行完整图注），
/// 整体以 `-1.2° ~ +1.2°` 确定性自然角度微倾摊开，严守 `SliverList.builder` 懒加载与零多余阴影。
class DeskAlbumSpreadSliver extends StatelessWidget {
  const DeskAlbumSpreadSliver({
    super.key,
    required this.album,
    required this.photos,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.hiddenSourcePhotoId,
    required this.isSelecting,
    required this.selectedPhotoIds,
    required this.keyForPhoto,
    required this.onPhotoTap,
    required this.onPhotoLongPress,
  });

  final AlbumModel album;
  final List<PhotoItem> photos;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final ValueListenable<String?> hiddenSourcePhotoId;
  final bool isSelecting;
  final Set<String> selectedPhotoIds;
  final GlobalKey Function(String photoId) keyForPhoto;
  final void Function(int index) onPhotoTap;
  final void Function(PhotoItem photo) onPhotoLongPress;

  /// 最大微倾角（±1.2°）。
  static const double maxTiltDegrees = 1.2;
  static const double maxTiltRadians = maxTiltDegrees * math.pi / 180.0;

  /// 确定性自然角度（`-1.2° ~ +1.2°`）：基于 `photoId` 与索引固定分布，绝不在 build 间抖动。
  static double deterministicTiltRadians(String photoId, int index) {
    int hash = 0x811c9dc5 ^ (index * 31);
    for (final unit in photoId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    final double unit = (hash % 1000) / 999.0; // [0.0, 1.0]
    final double magnitude = 0.25 + 0.75 * unit; // 0.3° ~ 1.2°
    final bool tiltLeft = index.isEven ? (hash % 5 != 0) : (hash % 5 == 0);
    final double signed = tiltLeft ? -magnitude : magnitude;
    return (signed * maxTiltRadians).clamp(-maxTiltRadians, maxTiltRadians);
  }

  static double _aspectRatioForHint(String hint) {
    final parsed = double.tryParse(hint);
    if (parsed != null && parsed > 0.3 && parsed < 3.0) return parsed;
    switch (hint) {
      case 'landscape':
        return 1.38;
      case 'square':
        return 1.0;
      case 'portrait':
      default:
        return 0.78;
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isWide = screenWidth >= 520;
    final double maxContentWidth = isWide ? 560.0 : double.infinity;

    final chapterStarts = <int>{};
    final photoIndices = <String, int>{};
    String lastChapterTag = '';
    for (var i = 0; i < photos.length; i++) {
      final photo = photos[i];
      photoIndices[photo.id] = i;
      if (photo.chapterTag.isNotEmpty && photo.chapterTag != lastChapterTag) {
        lastChapterTag = photo.chapterTag;
        chapterStarts.add(i);
      }
    }

    return SliverList.builder(
      itemCount: photos.length,
      findChildIndexCallback: (key) =>
          key is ValueKey<String> ? photoIndices[key.value] : null,
      itemBuilder: (context, i) {
        final photo = photos[i];
        final ratio = _aspectRatioForHint(photo.aspectHint).clamp(0.65, 1.65);
        final isLandscape = ratio >= 1.05;
        final double horizontalPad = isLandscape ? 20.0 : 22.0;
        final double widthFraction = isLandscape ? 0.94 : 0.82;
        final bool alignLeft = i.isEven;
        final bool isCover = photo.id == album.coverPhotoId;
        final bool isRecentlyAdded = libraryStore.isRecentlyAddedPhoto(photo.id);
        final String frameIndexStr = (i + 1).toString().padLeft(2, '0');
        final pack = theme.pack;
        final bool isPorcelain = pack.usesHardEditorialOutline;
        final double rawTilt = reduceMotion
            ? 0.0
            : deterministicTiltRadians(photo.id, i);
        // 釉白画集保持美术馆展墙端正秩序（零歪斜）；其余四套保留桌面自然摊开手温微倾
        final double tiltAngle = isPorcelain ? 0.0 : rawTilt;

        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: screenWidth * widthFraction,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
        );

        final String metaLine = photo.dateLabel.isNotEmpty
            ? '${photo.dateLabel} · ${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}'
            : '${photo.timeLabel}${photo.location.isNotEmpty ? ' · ${photo.location}' : ''}';

        // 实体相纸宽底边签名区（纳入 FramedPhotoShell 纸面内部，与五套 V7.1 装裱骨骼协调统一）
        final EdgeInsets footerPadding = switch (pack.frameStyle) {
          GalleryFrameStyle.specimenDoubleLine =>
            const EdgeInsets.fromLTRB(16, 8, 16, 15),
          GalleryFrameStyle.galleryRecessedMat =>
            const EdgeInsets.fromLTRB(14, 9, 14, 14),
          GalleryFrameStyle.cinema35mm =>
            const EdgeInsets.fromLTRB(12, 9, 12, 12),
          GalleryFrameStyle.postcardTape =>
            const EdgeInsets.fromLTRB(13, 9, 13, 14),
          GalleryFrameStyle.classicPaperBorder =>
            const EdgeInsets.fromLTRB(14, 10, 14, 14),
        };

        final Widget printFooter = Padding(
          padding: footerPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Text(
                    isPorcelain ? 'NO.$frameIndexStr' : frameIndexStr,
                    style: ThemeTypography.numeralStyle(
                      color: isPorcelain ? pack.textPrimary : theme.accent,
                      fontSize: isPorcelain ? 12.5 : 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      metaLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ValueListenableBuilder<int>(
                    valueListenable:
                        interactionStore.extraHeartListenableFor(photo.id),
                    builder: (context, extra, _) {
                      final total = photo.initialHearts + extra;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.favorite_rounded,
                            size: 12,
                            color: theme.accent,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            '$total',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
              if (photo.caption.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  photo.caption,
                  maxLines: 5,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ],
            ],
          ),
        );

        // 仅使用 FramedPhotoShell 自带 V7.1 装裱结构与单层阴影（严禁外层叠 3 层阴影），
        // 顶部叠加随五套主题切换材质的和纸胶带 / 压痕签条 / 美术馆石墨挂扣。
        final Widget printCard = Transform.rotate(
          angle: tiltAngle,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.topCenter,
            children: <Widget>[
              FramedPhotoShell(
                theme: theme,
                compact: false,
                animateThemeTransition: false,
                borderRadius: pack.cardRadius,
                photoRadius: pack.photoRadius,
                frameIndexLabel: frameIndexStr,
                footer: printFooter,
                child: GalleryPhotoCard(
                  photo: photo,
                  provider: provider,
                  theme: theme,
                  lightweight: true,
                  suppressShadow: true,
                  sourceKey: keyForPhoto(photo.id),
                  hiddenPhotoIdListenable: hiddenSourcePhotoId,
                  borderRadius: pack.photoRadius,
                  aspectRatio: ratio,
                  selectionMode: isSelecting,
                  isSelected: selectedPhotoIds.contains(photo.id),
                  badgeText: isCover ? '封面' : null,
                  onTap: () => onPhotoTap(i),
                  onLongPress: () => onPhotoLongPress(photo),
                ),
              ),
              Positioned(
                top: isPorcelain ? -3 : -4.5,
                child: IgnorePointer(
                  child: _DeskWashiTapeStrip(
                    theme: theme,
                    tiltSign: rawTilt >= 0 ? -1.0 : 1.0,
                  ),
                ),
              ),
            ],
          ),
        );

        Widget itemBlock = Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            6,
            horizontalPad,
            26,
          ),
          child: Align(
            alignment: alignLeft ? Alignment.centerLeft : Alignment.centerRight,
            child: FractionallySizedBox(
              widthFactor: widthFraction,
              child: printCard,
            ),
          ),
        );

        if (isRecentlyAdded && !reduceMotion) {
          itemBlock = TweenAnimationBuilder<double>(
            key: ValueKey<String>('editorial_in_${photo.id}'),
            tween: Tween<double>(begin: 0.93, end: 1.0),
            duration: Duration(milliseconds: 280 + (i % 4) * 45),
            curve: Curves.easeOutBack,
            builder: (context, val, child) => Opacity(
              opacity: ((val - 0.93) / 0.07).clamp(0.2, 1.0),
              child: Transform.scale(scale: val, child: child),
            ),
            child: itemBlock,
          );
        }

        Widget column = Column(
          key: ValueKey<String>(photo.id),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (chapterStarts.contains(i))
              Padding(
                padding: EdgeInsets.fromLTRB(20, i == 0 ? 18 : 32, 20, 12),
                child: _DeskChapterHeading(
                  eyebrow: photo.chapterTag,
                  quote: photo.chapterNote.isNotEmpty
                      ? photo.chapterNote
                      : photo.caption,
                  theme: theme,
                ),
              )
            else if (i == 0)
              const SizedBox(height: 18),
            itemBlock,
          ],
        );

        if (isWide) {
          column = Center(
            key: ValueKey<String>(photo.id),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxContentWidth),
              child: column,
            ),
          );
        }
        return column;
      },
    );
  }
}

/// 桌面实体相纸顶部和纸贴条 / 装帧压痕挂饰（随 5 套 V7.1 主题变材质，零多余阴影）：
/// - `warmPaper`：燕麦和纸斜贴胶带 + 细腻中缝压痕
/// - `seaSalt`：晴雾淡蓝邮简半透明和纸贴 + 微波纹压印
/// - `teaHerb`：宣纸细麻签条 + 双细竖压线
/// - `eveningCinema`：暗房哑光黑金胶片固定贴 + 拉丝暖金边
/// - `porcelain`：美术馆极简 `1px` 石墨展签压条（端正不斜贴、零圆角）
class _DeskWashiTapeStrip extends StatelessWidget {
  const _DeskWashiTapeStrip({
    required this.theme,
    required this.tiltSign,
  });

  final AdaptivePhotoTheme theme;
  final double tiltSign;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;

    if (isPorcelain) {
      return Container(
        width: 28,
        height: 5,
        decoration: BoxDecoration(
          color: pack.paperSurface,
          border: Border.all(
            color: pack.textPrimary.withValues(alpha: 0.78),
            width: 0.9,
          ),
        ),
        child: Center(
          child: Container(
            width: 12,
            height: 0.8,
            color: pack.textPrimary.withValues(alpha: 0.55),
          ),
        ),
      );
    }

    final (Color tapeColor, Color borderColor, double width, double height,
        double radius) = switch (pack.id) {
      GalleryThemeId.warmPaper => (
          const Color(0xD4EFE3D2),
          pack.accent.withValues(alpha: 0.24),
          36.0,
          10.0,
          2.0,
        ),
      GalleryThemeId.seaSalt => (
          const Color(0xD2E1EDF3),
          pack.accent.withValues(alpha: 0.28),
          34.0,
          10.0,
          3.0,
        ),
      GalleryThemeId.teaHerb => (
          const Color(0xD8E7EFE1),
          pack.accent.withValues(alpha: 0.36),
          32.0,
          9.5,
          1.5,
        ),
      GalleryThemeId.eveningCinema => (
          const Color(0xCC2C2620),
          pack.accent.withValues(alpha: 0.44),
          34.0,
          9.0,
          1.5,
        ),
      GalleryThemeId.porcelain => (
          pack.paperSurface,
          pack.cardBorder,
          28.0,
          5.0,
          0.0,
        ),
    };

    return Transform.rotate(
      angle: tiltSign * 0.042,
      child: Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          color: tapeColor,
          border: Border.all(color: borderColor, width: 0.55),
        ),
        child: CustomPaint(
          painter: _DeskTapeCreasePainter(
            themeId: pack.id,
            accent: pack.accent,
            isLight: theme.isLight,
          ),
        ),
      ),
    );
  }
}

class _DeskTapeCreasePainter extends CustomPainter {
  const _DeskTapeCreasePainter({
    required this.themeId,
    required this.accent,
    required this.isLight,
  });

  final GalleryThemeId themeId;
  final Color accent;
  final bool isLight;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final Paint crease = Paint()
      ..color = accent.withValues(alpha: isLight ? 0.24 : 0.34)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6;

    switch (themeId) {
      case GalleryThemeId.warmPaper:
        // 和纸胶带细腻横压痕
        canvas.drawLine(
          Offset(4, size.height * 0.5),
          Offset(size.width - 4, size.height * 0.5),
          crease,
        );
      case GalleryThemeId.seaSalt:
        // 淡雅邮简微波纹
        final Path wave = Path()..moveTo(4, size.height * 0.52);
        wave.quadraticBezierTo(
          size.width * 0.30,
          size.height * 0.25,
          size.width * 0.50,
          size.height * 0.52,
        );
        wave.quadraticBezierTo(
          size.width * 0.70,
          size.height * 0.78,
          size.width - 4,
          size.height * 0.52,
        );
        canvas.drawPath(wave, crease);
      case GalleryThemeId.teaHerb:
        // 宋式笺条两端双细竖压痕
        canvas.drawLine(
          Offset(5, 2),
          Offset(5, size.height - 2),
          crease,
        );
        canvas.drawLine(
          Offset(size.width - 5, 2),
          Offset(size.width - 5, size.height - 2),
          crease,
        );
      case GalleryThemeId.eveningCinema:
        // 暗房胶片固定贴上下暖金微轨线
        canvas.drawLine(
          Offset(3, 1.8),
          Offset(size.width - 3, 1.8),
          crease,
        );
        canvas.drawLine(
          Offset(3, size.height - 1.8),
          Offset(size.width - 3, size.height - 1.8),
          crease,
        );
      case GalleryThemeId.porcelain:
        break;
    }
  }

  @override
  bool shouldRepaint(covariant _DeskTapeCreasePainter oldDelegate) {
    return oldDelegate.themeId != themeId ||
        oldDelegate.accent != accent ||
        oldDelegate.isLight != isLight;
  }
}

class _DeskChapterHeading extends StatelessWidget {
  const _DeskChapterHeading({
    required this.eyebrow,
    required this.quote,
    required this.theme,
  });

  final String eyebrow;
  final String quote;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isPorcelain = pack.usesHardEditorialOutline;
    final bool isTeaHerb = pack.id == GalleryThemeId.teaHerb;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            if (isTeaHerb)
              Container(
                width: 2.5,
                height: 12,
                color: theme.accent.withValues(alpha: 0.78),
              )
            else
              Container(
                width: isPorcelain ? 14 : 18,
                height: isPorcelain ? 1.5 : 1.2,
                color: isPorcelain ? pack.textPrimary : theme.accent,
              ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                isTeaHerb ? '「$eyebrow」' : eyebrow,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: isPorcelain ? pack.textPrimary : theme.accent,
                  fontSize: 12,
                  letterSpacing: 1.4,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        if (quote.isNotEmpty) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            quote,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ],
    );
  }
}
