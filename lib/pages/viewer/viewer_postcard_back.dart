import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../models/album_model.dart';
import '../../models/voice_note_model.dart';
import '../../services/voice_note_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_typography.dart';
import '../../widgets/spring_pressable.dart';
import '../../widgets/voice_note_bar.dart';

/// 背面「悬浮磨砂水晶明信片」：自适应明暗 + 顶部下拉翻回引导 + 杂志引文体悄悄话 + 细下划线输入栏。
/// 采用固定拓扑 `Column(Expanded(CustomScrollView) + InputBar)`，确保软键盘弹起/收起压缩高度时
/// `TextField` 所在子树永不卸载重建，彻底杜绝键盘秒关丢焦点。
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
    this.focusNode,
    this.disableListScroll = false,
    required this.onAuthorChanged,
    required this.onSubmit,
    required this.onFlipBack,
    required this.onExportPostcard,
    this.voiceNote,
    this.voiceTargetKey,
    this.voiceNoteService,
    this.onVoiceNoteSaved,
    this.onVoiceNoteDeleted,
  });

  final PhotoItem photo;
  final List<WhisperNote> whispers;
  final String activeAuthor;
  final List<String> authorOptions;
  final AdaptivePhotoTheme theme;
  final Offset tilt;
  final TextEditingController textController;
  final ScrollController scrollController;
  final FocusNode? focusNode;
  final bool disableListScroll;
  final ValueChanged<String> onAuthorChanged;
  final VoidCallback onSubmit;
  final VoidCallback onFlipBack;
  final VoidCallback onExportPostcard;
  final VoiceNoteAttachment? voiceNote;
  final String? voiceTargetKey;
  final VoiceNoteService? voiceNoteService;
  final ValueChanged<VoiceNoteAttachment>? onVoiceNoteSaved;
  final VoidCallback? onVoiceNoteDeleted;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final bool compactViewport =
        media.size.height < 640 || media.size.width <= 340;
    final bool showVoiceSection = onVoiceNoteSaved != null || voiceNote != null;
    final String nextAuthor = authorOptions.length >= 2
        ? (activeAuthor == authorOptions[0]
              ? authorOptions[1]
              : authorOptions[0])
        : (activeAuthor == '我' ? '你' : '我');

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: compactViewport ? 1.15 : 1.25,
      child: SafeArea(
        child: Center(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              compactViewport ? 14 : 20,
              compactViewport ? 36 : 48,
              compactViewport ? 14 : 20,
              math.max(
                compactViewport ? 10 : 14,
                media.viewInsets.bottom > 0
                    ? 8
                    : (compactViewport ? 14 : 24),
              ),
            ),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(24),
                color: theme.paperFrameBg,
                border: Border.all(color: theme.cardBorderColor, width: 0.8),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: theme.subtleShadowColor,
                    blurRadius: 24,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              padding: EdgeInsets.fromLTRB(
                compactViewport ? 16 : 22,
                compactViewport ? 10 : 12,
                compactViewport ? 16 : 22,
                compactViewport ? 12 : 16,
              ),
              child: Stack(
                children: <Widget>[
                  if (!compactViewport)
                    Positioned(
                      right: 4,
                      top: 18,
                      child: IgnorePointer(
                        child: CustomPaint(
                          size: const Size(52, 52),
                          painter: _PostmarkStampPainter(
                            color: theme.accent.withValues(alpha: 0.22),
                            dateText: _shortMonthDay(photo.dateLabel),
                          ),
                        ),
                      ),
                    ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: CustomScrollView(
                          controller: scrollController,
                          physics: disableListScroll
                              ? const NeverScrollableScrollPhysics()
                              : const BouncingScrollPhysics(),
                          slivers: <Widget>[
                            SliverToBoxAdapter(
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
                                          padding: EdgeInsets.only(
                                            bottom: compactViewport ? 6 : 10,
                                          ),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: <Widget>[
                                              Container(
                                                width: 34,
                                                height: 3,
                                                decoration: BoxDecoration(
                                                  borderRadius:
                                                      BorderRadius.circular(99),
                                                  color: theme.accent
                                                      .withValues(alpha: 0.45),
                                                ),
                                              ),
                                              const SizedBox(height: 5),
                                              Text(
                                                '下拉翻回正面',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: AppTheme
                                                    .secondaryMetaStyle
                                                    .copyWith(
                                                      fontSize: 10.5,
                                                      letterSpacing: 1.0,
                                                      color: theme.textSecondary
                                                          .withValues(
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
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: <Widget>[
                                            Text(
                                              '${photo.dateLabel} · ${photo.timeLabel} · ${photo.weatherTag}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTheme.eyebrowStyle
                                                  .copyWith(
                                                    fontSize: 11,
                                                    letterSpacing: 1.5,
                                                    color: theme.accent,
                                                  ),
                                            ),
                                            SizedBox(
                                              height: compactViewport ? 4 : 6,
                                            ),
                                            Text(
                                              photo.location,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTheme.albumTitleStyle
                                                  .copyWith(
                                                    fontSize: compactViewport
                                                        ? 19
                                                        : 22,
                                                    letterSpacing: 1.2,
                                                    color: theme.textPrimary,
                                                  ),
                                            ),
                                            SizedBox(
                                              height: compactViewport ? 3 : 4,
                                            ),
                                            Text(
                                              FilmExifHelper.tagFor(photo),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: AppTheme.secondaryMetaStyle
                                                  .copyWith(
                                                    fontSize: 11,
                                                    letterSpacing: 0.8,
                                                    color: theme.accent
                                                        .withValues(
                                                          alpha: 0.80,
                                                        ),
                                                  ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Semantics(
                                        button: true,
                                        excludeSemantics: true,
                                        label: '导出明信片',
                                        child: SpringPressable(
                                          onTap: onExportPostcard,
                                          borderRadius: 999,
                                          rippleColor: theme.accent,
                                          child: Container(
                                            padding: EdgeInsets.symmetric(
                                              horizontal:
                                                  compactViewport ? 9 : 11,
                                              vertical: 7,
                                            ),
                                            decoration: BoxDecoration(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              color: theme.accent.withValues(
                                                alpha: theme.isLight
                                                    ? 0.10
                                                    : 0.18,
                                              ),
                                              border: Border.all(
                                                color: theme.accent.withValues(
                                                  alpha: 0.28,
                                                ),
                                                width: 0.7,
                                              ),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: <Widget>[
                                                Icon(
                                                  Icons
                                                      .auto_awesome_mosaic_outlined,
                                                  size: 15,
                                                  color: theme.accent,
                                                ),
                                                if (!compactViewport) ...<Widget>[
                                                  const SizedBox(width: 4),
                                                  Text(
                                                    '明信片',
                                                    style: ThemeTypography
                                                        .metaStyle(
                                                          color:
                                                              theme.textPrimary,
                                                          fontSize: 11,
                                                          fontWeight:
                                                              FontWeight.w500,
                                                        ),
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  SizedBox(height: compactViewport ? 10 : 14),
                                  Container(
                                    height: 0.75,
                                    color: theme.dividerColor,
                                  ),
                                  SizedBox(height: compactViewport ? 8 : 12),
                                ],
                              ),
                            ),
                            if (whispers.isEmpty)
                              showVoiceSection
                                  ? SliverToBoxAdapter(
                                      child: Padding(
                                        padding: EdgeInsets.symmetric(
                                          vertical: compactViewport ? 14 : 24,
                                        ),
                                        child: Center(
                                          child: Text(
                                            '写下这一刻想告诉对方的话吧',
                                            style: AppTheme.secondaryMetaStyle
                                                .copyWith(
                                                  fontStyle: FontStyle.italic,
                                                  color: theme.textSecondary,
                                                ),
                                          ),
                                        ),
                                      ),
                                    )
                                  : SliverFillRemaining(
                                      hasScrollBody: false,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 12,
                                        ),
                                        child: Center(
                                          child: Text(
                                            '写下这一刻想告诉对方的话吧',
                                            style: AppTheme.secondaryMetaStyle
                                                .copyWith(
                                                  fontStyle: FontStyle.italic,
                                                  color: theme.textSecondary,
                                                ),
                                          ),
                                        ),
                                      ),
                                    )
                            else
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                                sliver: SliverList.separated(
                                  itemCount: whispers.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 18),
                                  itemBuilder: (context, index) {
                                    final note = whispers[index];
                                    return Container(
                                      padding: const EdgeInsets.only(left: 14),
                                      decoration: BoxDecoration(
                                        border: Border(
                                          left: BorderSide(
                                            width: 1.5,
                                            color: index.isEven
                                                ? theme.accent.withValues(
                                                    alpha: 0.80,
                                                  )
                                                : theme.textSecondary
                                                      .withValues(alpha: 0.55),
                                          ),
                                        ),
                                      ),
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
                                                        .withValues(
                                                          alpha: 0.88,
                                                        ),
                                                  ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            if (showVoiceSection)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.only(
                                    top: compactViewport ? 12 : 16,
                                    bottom: 6,
                                  ),
                                  child: VoiceNoteRecorderPlayerBar(
                                    key: const Key('viewer_postcard_voice_bar'),
                                    theme: theme,
                                    targetKey:
                                        voiceTargetKey ?? 'photo_${photo.id}',
                                    note: voiceNote,
                                    readOnly: onVoiceNoteSaved == null,
                                    compact: compactViewport,
                                    authorLabel: activeAuthor,
                                    service: voiceNoteService,
                                    onSaved: onVoiceNoteSaved,
                                    onDeleted: onVoiceNoteDeleted,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      SizedBox(height: compactViewport ? 8 : 12),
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
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 72),
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.accent.withValues(
                                      alpha: theme.isLight ? 0.10 : 0.18,
                                    ),
                                  ),
                                  child: Text(
                                    activeAuthor,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTheme.eyebrowStyle.copyWith(
                                      fontSize: 11.5,
                                      letterSpacing: 1.0,
                                      color: theme.accent,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: TextField(
                                key: const Key('viewer_whisper_input'),
                                controller: textController,
                                focusNode: focusNode,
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
                                  hintStyle: AppTheme.secondaryMetaStyle
                                      .copyWith(
                                        fontSize: 13,
                                        color: theme.textSecondary.withValues(
                                          alpha: 0.65,
                                        ),
                                      ),
                                ),
                              ),
                            ),
                            SpringPressable(
                              key: const Key('viewer_whisper_submit_btn'),
                              onTap: onSubmit,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              hapticCue: 'light_tap',
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.accent,
                                ),
                                child: Text(
                                  '记下',
                                  maxLines: 1,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w500,
                                    color: theme.onAccent,
                                    letterSpacing: 1.0,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _shortMonthDay(String dateLabel) {
    final parts = dateLabel.split('.');
    if (parts.length == 3) {
      return '${parts[1]}.${parts[2]}';
    }
    return dateLabel.length >= 5
        ? dateLabel.substring(dateLabel.length - 5)
        : dateLabel;
  }
}

class _PostmarkStampPainter extends CustomPainter {
  const _PostmarkStampPainter({
    required this.color,
    required this.dateText,
  });

  final Color color;
  final String dateText;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final ringPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    canvas.drawCircle(center, size.width * 0.46, ringPaint);
    canvas.drawCircle(center, size.width * 0.34, ringPaint..strokeWidth = 0.65);

    final textPainter = TextPainter(
      text: TextSpan(
        text: dateText,
        style: TextStyle(
          color: color,
          fontSize: 8.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
          fontFeatures: ThemeTypography.tabularFigures,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: size.width * 0.72);

    textPainter.paint(
      canvas,
      Offset(
        center.dx - textPainter.width / 2,
        center.dy - textPainter.height / 2,
      ),
    );
  }

  @override
  bool shouldRepaint(covariant _PostmarkStampPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.dateText != dateText;
}
