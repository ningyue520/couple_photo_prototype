import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 统一呼出全站标准极净纯色底部弹层（替代散落的裸 `showModalBottomSheet`）：
/// - `24dp` 顶部圆角 + `36×4dp` 极细居中抓手 + `0.6px` 发丝描边 + 顶缘微距受光边；
/// - 自带安全区留白、键盘抬升支持与主题自适应暗幕。
Future<T?> showGalleryModalSheet<T>({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required WidgetBuilder builder,
  String? title,
  String? subtitle,
  Widget? trailing,
  bool showDragHandle = true,
  bool isScrollControlled = true,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useSafeArea = true,
  bool useRootNavigator = false,
  EdgeInsetsGeometry? contentPadding,
  double? maxHeightFactor,
  Key? sheetKey,
}) {
  final Color barrierColor = theme.pack.opticalShadowInk.withValues(
    alpha: theme.isLight ? 0.32 : 0.48,
  );
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: isScrollControlled,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useSafeArea: useSafeArea,
    useRootNavigator: useRootNavigator,
    backgroundColor: Colors.transparent,
    barrierColor: barrierColor,
    builder: (sheetCtx) => GalleryModalSheet(
      key: sheetKey,
      theme: theme,
      title: title,
      subtitle: subtitle,
      trailing: trailing,
      showDragHandle: showDragHandle,
      contentPadding: contentPadding,
      maxHeightFactor: maxHeightFactor,
      child: builder(sheetCtx),
    ),
  );
}

/// V10.0 全站统一标准底部弹层容器：
/// 严守阳光桌面纯色美学、24dp 顶部圆角、36×4dp 极细抓手、安全区留白与无障碍路由语义。
class GalleryModalSheet extends StatelessWidget {
  const GalleryModalSheet({
    super.key,
    required this.theme,
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    this.showDragHandle = true,
    this.contentPadding,
    this.maxHeightFactor,
    this.surfaceColor,
  });

  static const double topCornerRadius = 24.0;
  static const Size dragHandleSize = Size(36.0, 4.0);

  final AdaptivePhotoTheme theme;
  final Widget child;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final bool showDragHandle;
  final EdgeInsetsGeometry? contentPadding;
  final double? maxHeightFactor;
  final Color? surfaceColor;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final double maxH =
        media.size.height * (maxHeightFactor ?? 0.90).clamp(0.35, 0.95);
    final Color bg = surfaceColor ?? theme.cardSurfaceBg;

    Widget inner = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showDragHandle)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 6),
            child: Center(
              child: Container(
                key: const Key('gallery_modal_sheet_handle'),
                width: dragHandleSize.width,
                height: dragHandleSize.height,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.textSecondary.withValues(alpha: 0.28),
                ),
              ),
            ),
          ),
        if (title != null || subtitle != null || trailing != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 6, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      if (title != null)
                        Text(
                          title!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 17.0,
                          ),
                        ),
                      if (subtitle != null &&
                          subtitle!.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: theme.textSecondary,
                            fontSize: 12.0,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: 10),
                  trailing!,
                ],
              ],
            ),
          ),
        Flexible(
          child: Padding(
            padding:
                contentPadding ?? const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: child,
          ),
        ),
      ],
    );

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: title ?? '底部面板',
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Container(
          decoration: BoxDecoration(
            color: bg,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(topCornerRadius),
            ),
            border: Border(
              top: BorderSide(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
              left: BorderSide(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
              right: BorderSide(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            boxShadow: theme.opticalCardShadows(elevation: 1.15),
          ),
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(topCornerRadius),
            ),
            child: OpticalRimOverlay(
              theme: theme,
              borderRadius: topCornerRadius,
              strokeWidth: 0.65,
              child: SafeArea(
                top: false,
                child: Material(
                  type: MaterialType.transparency,
                  child: inner,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// V10.0 键盘感知输入表单包装器：
/// - 自动跟随 `MediaQuery.viewInsetsOf(context).bottom` 平滑抬升；
/// - 点击输入区外空白自动收起软键盘；
/// - 可选内置精密等宽字数微标尺（`currentLength / maxLength`）。
class KeyboardAwareSheetWrapper extends StatelessWidget {
  const KeyboardAwareSheetWrapper({
    super.key,
    required this.theme,
    required this.child,
    this.maxLength,
    this.currentLength,
    this.counterHint,
    this.dismissKeyboardOnTapOutside = true,
    this.extraBottomPadding = 0.0,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final int? maxLength;
  final int? currentLength;
  final String? counterHint;
  final bool dismissKeyboardOnTapOutside;
  final double extraBottomPadding;

  @override
  Widget build(BuildContext context) {
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool showCounter = maxLength != null && maxLength! > 0;
    final int safeLen = (currentLength ?? 0).clamp(0, 999999);
    final double ratio = showCounter ? (safeLen / maxLength!) : 0.0;
    final Color counterColor = ratio >= 1.0
        ? theme.dangerColor
        : (ratio >= 0.85 ? theme.accent : theme.textSecondary);

    final Widget content = !showCounter
        ? child
        : LayoutBuilder(
            builder: (context, constraints) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (constraints.hasBoundedHeight)
                  Flexible(child: child)
                else
                  child,
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    if (counterHint != null &&
                        counterHint!.trim().isNotEmpty) ...<Widget>[
                      Expanded(
                        child: Text(
                          counterHint!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: theme.textSecondary,
                            fontSize: 11.0,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Text(
                      key: const Key('keyboard_sheet_char_counter'),
                      '$safeLen/$maxLength',
                      style: ThemeTypography.monoMetaStyle(
                        color: counterColor,
                        fontSize: 11.2,
                        fontWeight: ratio >= 0.85
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );

    Widget body = AnimatedPadding(
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      curve: AppMotion.switchCurve,
      padding: EdgeInsets.only(bottom: keyboardInset + extraBottomPadding),
      child: content,
    );

    if (!dismissKeyboardOnTapOutside) {
      return body;
    }

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: () => FocusManager.instance.primaryFocus?.unfocus(),
      child: body,
    );
  }
}

/// 空态极简细线几何意象枚举。
enum GalleryEmptyIllustration {
  albumFrame,
  timelineSpark,
  searchLens,
  capsuleSeal,
  vaultShield,
}

/// V10.0 全站统一极简空态组件：
/// 极细 `1.1px` 几何矢量插画 + 温暖出版物短句 + 可选标准 `>= 48dp` 热区主按钮。
class GalleryEmptyState extends StatelessWidget {
  const GalleryEmptyState({
    super.key,
    required this.theme,
    required this.title,
    this.subtitle,
    this.illustration = GalleryEmptyIllustration.albumFrame,
    this.icon,
    this.actionLabel,
    this.onAction,
    this.actionKey,
    this.padding = const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
  });

  final AdaptivePhotoTheme theme;
  final String title;
  final String? subtitle;
  final GalleryEmptyIllustration illustration;
  final IconData? icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Key? actionKey;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (icon != null)
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.surfaceSecondary,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.7,
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 24,
                    color: theme.textSecondary,
                  ),
                )
              else
                SizedBox(
                  width: 68,
                  height: 68,
                  child: CustomPaint(
                    painter: _MinimalGeometryEmptyPainter(
                      kind: illustration,
                      strokeColor: theme.textSecondary.withValues(alpha: 0.62),
                      accentColor: theme.accent,
                    ),
                  ),
                ),
              const SizedBox(height: 14),
              Text(
                title,
                textAlign: TextAlign.center,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (subtitle != null && subtitle!.trim().isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: theme.textSecondary,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
              ],
              if (actionLabel != null && onAction != null) ...<Widget>[
                const SizedBox(height: 18),
                Semantics(
                  button: true,
                  label: actionLabel,
                  child: SpringPressable(
                    key: actionKey,
                    onTap: onAction,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 48),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 22,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Text(
                              actionLabel!,
                              style: ThemeTypography.metaStyle(
                                color: theme.controlActiveFg,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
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
        ),
      ),
    );
  }
}

class _MinimalGeometryEmptyPainter extends CustomPainter {
  const _MinimalGeometryEmptyPainter({
    required this.kind,
    required this.strokeColor,
    required this.accentColor,
  });

  final GalleryEmptyIllustration kind;
  final Color strokeColor;
  final Color accentColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint linePaint = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.15
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    final Paint accentPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.25
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    final Paint dotPaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final cx = size.width * 0.5;
    final cy = size.height * 0.5;

    switch (kind) {
      case GalleryEmptyIllustration.albumFrame:
        final outer = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, cy), width: 46, height: 38),
          const Radius.circular(8),
        );
        canvas.drawRRect(outer, linePaint);
        canvas.drawLine(
          Offset(cx - 15, cy + 10),
          Offset(cx - 4, cy - 1),
          linePaint,
        );
        canvas.drawLine(
          Offset(cx - 4, cy - 1),
          Offset(cx + 4, cy + 6),
          linePaint,
        );
        canvas.drawLine(
          Offset(cx + 4, cy + 6),
          Offset(cx + 15, cy - 5),
          accentPaint,
        );
        canvas.drawCircle(Offset(cx - 11, cy - 8), 2.5, dotPaint);
      case GalleryEmptyIllustration.timelineSpark:
        canvas.drawLine(
          Offset(cx - 22, cy + 6),
          Offset(cx + 22, cy + 6),
          linePaint,
        );
        for (final dx in const <double>[-14, 0, 14]) {
          canvas.drawLine(
            Offset(cx + dx, cy + 2),
            Offset(cx + dx, cy + 10),
            linePaint,
          );
        }
        // 极简四角星芒
        final star = Path()
          ..moveTo(cx, cy - 19)
          ..quadraticBezierTo(cx, cy - 8, cx + 11, cy - 8)
          ..quadraticBezierTo(cx, cy - 8, cx, cy + 3)
          ..quadraticBezierTo(cx, cy - 8, cx - 11, cy - 8)
          ..quadraticBezierTo(cx, cy - 8, cx, cy - 19);
        canvas.drawPath(star, accentPaint);
      case GalleryEmptyIllustration.searchLens:
        canvas.drawCircle(Offset(cx - 4, cy - 4), 15, linePaint);
        canvas.drawLine(
          Offset(cx + 7, cy + 7),
          Offset(cx + 19, cy + 19),
          accentPaint,
        );
        canvas.drawArc(
          Rect.fromCircle(center: Offset(cx - 4, cy - 4), radius: 10),
          -math.pi * 0.75,
          math.pi * 0.45,
          false,
          accentPaint,
        );
      case GalleryEmptyIllustration.capsuleSeal:
        final env = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(cx, cy), width: 48, height: 34),
          const Radius.circular(6),
        );
        canvas.drawRRect(env, linePaint);
        final flap = Path()
          ..moveTo(cx - 22, cy - 14)
          ..lineTo(cx, cy + 2)
          ..lineTo(cx + 22, cy - 14);
        canvas.drawPath(flap, linePaint);
        canvas.drawCircle(Offset(cx, cy + 2), 4.2, accentPaint);
        canvas.drawCircle(Offset(cx, cy + 2), 1.6, dotPaint);
      case GalleryEmptyIllustration.vaultShield:
        final shield = Path()
          ..moveTo(cx, cy - 22)
          ..lineTo(cx + 18, cy - 14)
          ..lineTo(cx + 18, cy + 1)
          ..quadraticBezierTo(cx + 18, cy + 15, cx, cy + 22)
          ..quadraticBezierTo(cx - 18, cy + 15, cx - 18, cy + 1)
          ..lineTo(cx - 18, cy - 14)
          ..close();
        canvas.drawPath(shield, linePaint);
        canvas.drawCircle(Offset(cx, cy - 2), 4.5, accentPaint);
        canvas.drawLine(
          Offset(cx, cy + 2.5),
          Offset(cx, cy + 9),
          accentPaint,
        );
    }
  }

  @override
  bool shouldRepaint(covariant _MinimalGeometryEmptyPainter oldDelegate) {
    return oldDelegate.kind != kind ||
        oldDelegate.strokeColor != strokeColor ||
        oldDelegate.accentColor != accentColor;
  }
}
