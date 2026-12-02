import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../theme/app_theme.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/spring_pressable.dart';

/// 背面「悬浮磨砂水晶明信片」：自适应明暗 + 顶部下拉翻回引导 + 杂志引文体悄悄话 + 细下划线输入栏。
class FloatingCrystalPostcard extends StatelessWidget {
  const FloatingCrystalPostcard({
    super.key,
    required this.photo,
    required this.whispers,
    required this.activeAuthor,
    required this.authorOptions,
    required this.theme,
    required this.tilt,
    required this.textController,
    required this.scrollController,
    this.disableListScroll = false,
    required this.onAuthorChanged,
    required this.onSubmit,
    required this.onFlipBack,
    required this.onExportPostcard,
  });

  final PhotoItem photo;
  final List<WhisperNote> whispers;
  final String activeAuthor;
  final List<String> authorOptions;
  final AdaptivePhotoTheme theme;
  final Offset tilt;
  final TextEditingController textController;
  final ScrollController scrollController;
  final bool disableListScroll;
  final ValueChanged<String> onAuthorChanged;
  final VoidCallback onSubmit;
  final VoidCallback onFlipBack;
  final VoidCallback onExportPostcard;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final String nextAuthor = authorOptions.length >= 2
        ? (activeAuthor == authorOptions[0]
              ? authorOptions[1]
              : authorOptions[0])
        : (activeAuthor == '小满' ? '阿泽' : '小满');

    return SafeArea(
      child: Center(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            48,
            20,
            math.max(16, media.viewInsets.bottom > 0 ? 12 : 24),
          ),
          child: LiquidGlassContainer(
            borderRadius: 24,
            blurSigma: 12,
            theme: theme,
            tilt: tilt,
            fillColor: theme.glassFillElevated,
            padding: const EdgeInsets.fromLTRB(22, 12, 22, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '下拉翻回正面',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: onFlipBack,
                      child: Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Container(
                              width: 34,
                              height: 3,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(99),
                                color: theme.accent.withValues(alpha: 0.45),
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              '下拉翻回正面',
                              style: AppTheme.secondaryMetaStyle.copyWith(
                                fontSize: 10.5,
                                letterSpacing: 1.0,
                                color: theme.textSecondary.withValues(
                                  alpha: 0.72,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '${photo.dateLabel} · ${photo.timeLabel} · ${photo.weatherTag}',
                            style: AppTheme.eyebrowStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 1.5,
                              color: theme.accent,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            photo.location,
                            style: AppTheme.albumTitleStyle.copyWith(
                              fontSize: 22,
                              letterSpacing: 1.2,
                              color: theme.textPrimary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            FilmExifHelper.tagFor(photo),
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 11,
                              letterSpacing: 0.8,
                              color: theme.accent.withValues(alpha: 0.80),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: '导出明信片',
                      child: SpringPressable(
                        onTap: onExportPostcard,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.cardSurfaceBg,
                            border: Border.all(color: theme.cardBorderColor),
                          ),
                          child: Icon(
                            Icons.auto_awesome_mosaic_outlined,
                            size: 16,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Container(height: 0.75, color: theme.dividerColor),
                const SizedBox(height: 14),
                Expanded(
                  child: whispers.isEmpty
                      ? Center(
                          child: Text(
                            '写下这一刻想告诉对方的话吧',
                            style: AppTheme.secondaryMetaStyle.copyWith(
                              fontStyle: FontStyle.italic,
                              color: theme.textSecondary,
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: scrollController,
                          physics: disableListScroll
                              ? const NeverScrollableScrollPhysics()
                              : const BouncingScrollPhysics(),
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          itemCount: whispers.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 18),
                          itemBuilder: (context, index) {
                            final note = whispers[index];
                            return IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: <Widget>[
                                  Container(
                                    width: 1.5,
                                    color: index.isEven
                                        ? theme.accent.withValues(alpha: 0.80)
                                        : theme.textSecondary.withValues(
                                            alpha: 0.55,
                                          ),
                                  ),
                                  const SizedBox(width: 14),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          note.text,
                                          style: AppTheme.chapterQuoteStyle
                                              .copyWith(
                                                fontSize: 15,
                                                height: 1.6,
                                                color: theme.textPrimary,
                                              ),
                                        ),
                                        const SizedBox(height: 6),
                                        Align(
                                          alignment: Alignment.centerRight,
                                          child: Text(
                                            '— ${note.author} · ${note.timeLabel}',
                                            style: AppTheme.secondaryMetaStyle
                                                .copyWith(
                                                  fontSize: 11.5,
                                                  color: theme.accent
                                                      .withValues(alpha: 0.88),
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.only(bottom: 4),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: theme.accent.withValues(alpha: 0.55),
                        width: 1.0,
                      ),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => onAuthorChanged(nextAuthor),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 6,
                          ),
                          child: Text(
                            activeAuthor,
                            style: AppTheme.eyebrowStyle.copyWith(
                              fontSize: 12,
                              letterSpacing: 1.0,
                              color: theme.accent,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: textController,
                          style: AppTheme.bodyStyle.copyWith(
                            fontSize: 14,
                            color: theme.textPrimary,
                          ),
                          cursorColor: theme.accent,
                          textInputAction: TextInputAction.send,
                          onSubmitted: (_) => onSubmit(),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '写一句此刻想说的话…',
                            hintStyle: AppTheme.secondaryMetaStyle.copyWith(
                              fontSize: 13,
                              color: theme.textSecondary.withValues(alpha: 0.65),
                            ),
                          ),
                        ),
                      ),
                      SpringPressable(
                        onTap: onSubmit,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        hapticCue: 'light_tap',
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Text(
                            '记下',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: theme.accent,
                              letterSpacing: 1.2,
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
    );
  }
}
