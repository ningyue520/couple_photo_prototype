import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// V11.0 弹层自适应呈现形态。
enum GallerySheetPresentation {
  /// 自动按窗口规格决策：
  /// - 手机：底部 Sheet；
  /// - 平板竖屏：居中限宽 `540dp` 底部 Sheet；
  /// - 平板横屏：按语义呈现居中精装弹窗（`maxWidth: 560dp`）或右侧全高抽屉（`width: 420dp`）。
  auto,

  /// 平板下呈现居中精装弹窗（`maxWidth: 560dp`），手机仍保持底部 Sheet。
  dialog,

  /// 平板下呈现右侧全高滑入抽屉（`width: 420dp`，左缘 `0.6px` 描边），手机仍保持底部 Sheet。
  sideDrawer,

  /// 始终使用底部 Sheet（平板下自动居中限宽 `540dp`）。
  bottomSheet;

  /// V11.1 语义别名：等价于 [dialog]（平板下居中精装弹窗 `maxWidth: 560dp`）。
  static const GallerySheetPresentation centeredDialog = dialog;
}

/// 纯函数解析最终弹层形态，便于跨端布局测试确定性校验。
GallerySheetPresentation resolveGallerySheetPresentation({
  required AppWindowSpec spec,
  required GallerySheetPresentation requested,
  double? maxHeightFactor,
}) {
  // 手机竖屏（含 <360dp 极窄屏与 360..599dp 标准手机）100% 保持原底部 Sheet。
  if (!spec.isTabletDevice || spec.isPhoneLayout) {
    return GallerySheetPresentation.bottomSheet;
  }
  if (!spec.useLeftNavRail) {
    // 平板竖屏 / 方屏折叠屏：默认底部居中限宽 540dp；仅显式指定 dialog/sideDrawer 时切换。
    if (requested == GallerySheetPresentation.dialog) {
      return GallerySheetPresentation.dialog;
    }
    if (requested == GallerySheetPresentation.sideDrawer) {
      return GallerySheetPresentation.sideDrawer;
    }
    return GallerySheetPresentation.bottomSheet;
  }
  // 平板横屏（useLeftNavRail == true）
  return switch (requested) {
    GallerySheetPresentation.bottomSheet =>
      GallerySheetPresentation.bottomSheet,
    GallerySheetPresentation.dialog => GallerySheetPresentation.dialog,
    GallerySheetPresentation.sideDrawer => GallerySheetPresentation.sideDrawer,
    GallerySheetPresentation.auto =>
      (maxHeightFactor != null && maxHeightFactor >= 0.80)
          ? GallerySheetPresentation.sideDrawer
          : GallerySheetPresentation.dialog,
  };
}

/// V11.1 弹层呈现上下文：向弹层内部子组件暴露当前宿主容器形态，
/// 便于平板弹窗 / 右侧抽屉场景自动隐藏手机底部抓手、去除重复圆角/阴影套娃并释放固定高度上限。
class GalleryModalSheetScope extends InheritedWidget {
  const GalleryModalSheetScope({
    super.key,
    required this.presentation,
    this.theme,
    this.hasHostHeader = false,
    required super.child,
  });

  final GallerySheetPresentation presentation;

  /// 当前宿主弹层的实时主题快照（传入 `themeListenable`/`themeResolver` 时随换肤实时更新）。
  final AdaptivePhotoTheme? theme;

  /// 宿主是否已统一渲染顶栏标题 / 关闭钮，用于防止子组件二次画关闭钮叠压重影。
  final bool hasHostHeader;

  /// 当前是否承载于平板居中精装弹窗或右侧全高抽屉内。
  bool get isDesktopModal =>
      presentation == GallerySheetPresentation.dialog ||
      presentation == GallerySheetPresentation.sideDrawer;

  static GalleryModalSheetScope? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<GalleryModalSheetScope>();
  }

  static GallerySheetPresentation presentationOf(BuildContext context) {
    return maybeOf(context)?.presentation ??
        GallerySheetPresentation.bottomSheet;
  }

  /// 获取宿主弹层当前最新的实时主题（未显式注入时返回 null）。
  static AdaptivePhotoTheme? themeOf(BuildContext context) {
    return maybeOf(context)?.theme;
  }

  /// 判断当前上下文是否位于平板弹窗或右侧全高抽屉内。
  static bool isDesktopModalOf(BuildContext context) {
    return maybeOf(context)?.isDesktopModal ?? false;
  }

  /// 判断宿主是否已统一渲染顶栏与关闭按钮（防套娃、防双「×」重影）。
  static bool hasHostHeaderOf(BuildContext context) {
    return maybeOf(context)?.hasHostHeader ?? false;
  }

  @override
  bool updateShouldNotify(covariant GalleryModalSheetScope oldWidget) {
    return oldWidget.presentation != presentation ||
        oldWidget.theme != theme ||
        oldWidget.hasHostHeader != hasHostHeader;
  }
}

/// 统一呼出全站标准极净纯色自适应弹层（替代散落的裸 `showModalBottomSheet`）：
/// - 手机竖屏：`24dp` 顶部圆角 + `36×4dp` 极细居中抓手 + `0.6px` 发丝描边 + 顶缘微距受光边（100% 零改动）；
/// - 平板竖屏：居中限宽 `maxWidth: 540dp` 底部 Sheet；
/// - 平板横屏：按 [presentation] 或语义自动呈现「居中精装弹窗（`maxWidth: 560dp`）」或「右侧全高滑入抽屉（`width: 420dp`，左缘 `0.6px` 描边）」。
/// - 可选传入 [themeListenable] 与 [themeResolver]，让 3 种形态外框支持实时换肤同步。
Future<T?> showGalleryModalSheet<T>({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required WidgetBuilder builder,
  String? title,
  String? subtitle,
  Widget? trailing,
  bool showDragHandle = true,
  bool showCloseButton = false,
  bool isScrollControlled = true,
  bool isDismissible = true,
  ValueListenable<bool>? dismissibleListenable,
  bool enableDrag = true,
  bool useSafeArea = true,
  bool useRootNavigator = false,
  EdgeInsetsGeometry? contentPadding,
  double? maxHeightFactor,
  Key? sheetKey,
  GallerySheetPresentation presentation = GallerySheetPresentation.auto,
  Listenable? themeListenable,
  AdaptivePhotoTheme Function()? themeResolver,
  bool showFloatingClose = true,
  List<ChangeNotifier>? ownedNotifiers,
}) {
  final AppWindowSpec spec = AppWindowSpec.of(context);
  final bool reduceMotion = AppMotion.reduceMotionOf(context);
  final GallerySheetPresentation resolved = resolveGallerySheetPresentation(
    spec: spec,
    requested: presentation,
    maxHeightFactor: maxHeightFactor,
  );
  final bool hasHostHeader =
      title != null || subtitle != null || trailing != null;
  final Color barrierColor = theme.pack.opticalShadowInk.withValues(
    alpha: theme.isLight ? 0.32 : 0.48,
  );
  final _ModalNotifierOwner? notifierOwner =
      (ownedNotifiers != null && ownedNotifiers.isNotEmpty)
          ? _ModalNotifierOwner(List<ChangeNotifier>.of(ownedNotifiers))
          : null;

  Widget wrapOwnedNotifiers(Widget child) {
    if (notifierOwner == null) return child;
    return _OwnedModalNotifiersHost(owner: notifierOwner, child: child);
  }

  Future<T?> attachNotifierFallback(Future<T?> routeFuture) {
    if (notifierOwner == null) return routeFuture;
    return routeFuture.whenComplete(() {
      if (!notifierOwner.attached) {
        notifierOwner.disposeAll();
      }
    });
  }

  Widget wrapLiveTheme(
    BuildContext modalCtx,
    Widget Function(AdaptivePhotoTheme activeTheme) buildShell,
  ) {
    if (themeListenable == null || themeResolver == null) {
      return wrapOwnedNotifiers(
        GalleryModalSheetScope(
          presentation: resolved,
          theme: theme,
          hasHostHeader: hasHostHeader,
          child: buildShell(theme),
        ),
      );
    }
    return wrapOwnedNotifiers(
      AnimatedBuilder(
        animation: themeListenable,
        builder: (ctx, _) {
          final AdaptivePhotoTheme activeTheme = themeResolver();
          return GalleryModalSheetScope(
            presentation: resolved,
            theme: activeTheme,
            hasHostHeader: hasHostHeader,
            child: buildShell(activeTheme),
          );
        },
      ),
    );
  }

  if (resolved == GallerySheetPresentation.bottomSheet) {
    final bool limitSheetWidth = spec.isTabletDevice || spec.isPhoneLandscape;
    final BoxConstraints? sheetConstraints = limitSheetWidth
        ? const BoxConstraints(
            maxWidth: AppWindowSpec.tabletBottomSheetMaxWidth,
          )
        : null;
    final AnimationStyle sheetAnimStyle = reduceMotion
        ? AnimationStyle.noAnimation
        : const AnimationStyle(
            duration: AppMotion.quickSwitch,
            reverseDuration: Duration(milliseconds: 210),
          );
    return attachNotifierFallback(
      showModalBottomSheet<T>(
        context: context,
        isScrollControlled: isScrollControlled,
        isDismissible: isDismissible,
        enableDrag: enableDrag && isDismissible,
        useSafeArea: useSafeArea,
        useRootNavigator: useRootNavigator,
        constraints: sheetConstraints,
        backgroundColor: Colors.transparent,
        barrierColor: barrierColor,
        sheetAnimationStyle: sheetAnimStyle,
        builder: (sheetCtx) => wrapLiveTheme(
          sheetCtx,
          (activeTheme) => GalleryModalSheet(
            key: sheetKey,
            theme: activeTheme,
            title: title,
            subtitle: subtitle,
            trailing: trailing,
            showDragHandle: showDragHandle,
            showCloseButton: showCloseButton && isDismissible,
            isDismissible: isDismissible,
            dismissibleListenable: dismissibleListenable,
            contentPadding: contentPadding,
            maxHeightFactor: maxHeightFactor,
            child: builder(sheetCtx),
          ),
        ),
      ),
    );
  }

  final Duration transitionDuration = reduceMotion
      ? Duration.zero
      : (resolved == GallerySheetPresentation.sideDrawer
            ? const Duration(milliseconds: 260)
            : AppMotion.quickSwitch);

  return attachNotifierFallback(
    showGeneralDialog<T>(
      context: context,
      useRootNavigator: useRootNavigator,
      barrierDismissible: isDismissible,
      barrierLabel: title ?? (resolved == GallerySheetPresentation.sideDrawer ? '右侧面板' : '弹窗'),
      barrierColor: barrierColor,
      transitionDuration: transitionDuration,
      pageBuilder: (dialogCtx, _, _) {
        if (resolved == GallerySheetPresentation.sideDrawer) {
          return wrapLiveTheme(
            dialogCtx,
            (activeTheme) => _GallerySideDrawerContainer(
              key: sheetKey,
              theme: activeTheme,
              title: title,
              subtitle: subtitle,
              trailing: trailing,
              isDismissible: isDismissible,
              dismissibleListenable: dismissibleListenable,
              showFloatingClose: showFloatingClose,
              contentPadding: contentPadding,
              child: builder(dialogCtx),
            ),
          );
        }
        return wrapLiveTheme(
          dialogCtx,
          (activeTheme) => _GalleryCenteredDialogContainer(
            key: sheetKey,
            theme: activeTheme,
            title: title,
            subtitle: subtitle,
            trailing: trailing,
            isDismissible: isDismissible,
            dismissibleListenable: dismissibleListenable,
            showFloatingClose: showFloatingClose,
            contentPadding: contentPadding,
            maxHeightFactor: maxHeightFactor,
            child: builder(dialogCtx),
          ),
        );
      },
      transitionBuilder: (ctx, animation, _, child) {
        if (reduceMotion) return child;
        return _GalleryModalDialogTransition(
          animation: animation,
          isSideDrawer: resolved == GallerySheetPresentation.sideDrawer,
          child: child,
        );
      },
    ),
  );
}

class _ModalNotifierOwner {
  _ModalNotifierOwner(this.notifiers);

  final List<ChangeNotifier> notifiers;
  bool attached = false;
  bool _disposed = false;

  void disposeAll() {
    if (_disposed) return;
    _disposed = true;
    for (final notifier in notifiers) {
      notifier.dispose();
    }
  }
}

/// 将弹窗独占 `ChangeNotifier`（如 `dismissibleNotifier` / `themeIdNotifier`）的释放时机
/// 严格绑定到路由退场动画彻底结束、整棵弹窗子树后序卸载完毕的 `dispose()` 阶段，
/// 彻底消除 `route.popped` 提前 dispose 导致的 Use-After-Dispose 崩溃。
class _OwnedModalNotifiersHost extends StatefulWidget {
  const _OwnedModalNotifiersHost({
    required this.owner,
    required this.child,
  });

  final _ModalNotifierOwner owner;
  final Widget child;

  @override
  State<_OwnedModalNotifiersHost> createState() =>
      _OwnedModalNotifiersHostState();
}

class _OwnedModalNotifiersHostState extends State<_OwnedModalNotifiersHost> {
  @override
  void initState() {
    super.initState();
    widget.owner.attached = true;
  }

  @override
  void dispose() {
    widget.owner.disposeAll();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 独立有状态过渡包装器：在整个弹窗生命周期内只创建 1 个 `CurvedAnimation` 并在卸载时释放，
/// 彻底修复在 `transitionBuilder` 中每帧新建 `CurvedAnimation` 导致的监听泄漏。
class _GalleryModalDialogTransition extends StatefulWidget {
  const _GalleryModalDialogTransition({
    required this.animation,
    required this.isSideDrawer,
    required this.child,
  });

  final Animation<double> animation;
  final bool isSideDrawer;
  final Widget child;

  @override
  State<_GalleryModalDialogTransition> createState() =>
      _GalleryModalDialogTransitionState();
}

class _GalleryModalDialogTransitionState
    extends State<_GalleryModalDialogTransition> {
  static final Animatable<Offset> _drawerSlideTween = Tween<Offset>(
    begin: const Offset(1.0, 0.0),
    end: Offset.zero,
  );
  static final Animatable<double> _dialogScaleTween = Tween<double>(
    begin: 0.955,
    end: 1.0,
  );

  late CurvedAnimation _curved;
  late Animation<Offset> _drawerOffset;
  late Animation<double> _dialogScale;

  void _initAnimations(Animation<double> parent) {
    _curved = CurvedAnimation(
      parent: parent,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _drawerOffset = _drawerSlideTween.animate(_curved);
    _dialogScale = _dialogScaleTween.animate(_curved);
  }

  @override
  void initState() {
    super.initState();
    _initAnimations(widget.animation);
  }

  @override
  void didUpdateWidget(covariant _GalleryModalDialogTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curved.dispose();
      _initAnimations(widget.animation);
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.isSideDrawer) {
      return SlideTransition(
        position: _drawerOffset,
        child: widget.child,
      );
    }
    return FadeTransition(
      opacity: _curved,
      child: ScaleTransition(
        scale: _dialogScale,
        child: widget.child,
      ),
    );
  }
}

void _noopModalBarrierTap() {}

/// 统一响应静态 [isDismissible] 与动态 [dismissibleListenable] 的弹层可关闭守卫：
/// - 统一在外层包裹 `PopScope(canPop: currentDismissible)` 拦截返回键与遮罩 `maybePop`；
/// - 保持 [child] 槽位稳定，动态切换 `dismissibleListenable` 时绝不重建子表单状态。
class _DismissibleModalScope extends StatelessWidget {
  const _DismissibleModalScope({
    required this.isDismissible,
    required this.dismissibleListenable,
    required this.child,
    this.blockBarrierOutside = false,
  });

  final bool isDismissible;
  final ValueListenable<bool>? dismissibleListenable;
  final Widget child;
  final bool blockBarrierOutside;

  Widget _wrap(bool currentDismissible, Widget stableChild) {
    final Widget body = blockBarrierOutside
        ? Stack(
            fit: StackFit.expand,
            children: <Widget>[
              Positioned.fill(
                child: IgnorePointer(
                  ignoring: currentDismissible,
                  child: ExcludeSemantics(
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _noopModalBarrierTap,
                    ),
                  ),
                ),
              ),
              stableChild,
            ],
          )
        : stableChild;
    return PopScope(canPop: currentDismissible, child: body);
  }

  @override
  Widget build(BuildContext context) {
    final ValueListenable<bool>? listenable = dismissibleListenable;
    if (listenable == null) {
      return _wrap(isDismissible, child);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: listenable,
      child: child,
      builder: (_, dynamicDismissible, stableChild) {
        final bool currentDismissible = isDismissible && dynamicDismissible;
        return _wrap(currentDismissible, stableChild!);
      },
    );
  }
}

class _GalleryCenteredDialogContainer extends StatelessWidget {
  const _GalleryCenteredDialogContainer({
    super.key,
    required this.theme,
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    required this.isDismissible,
    this.dismissibleListenable,
    this.showFloatingClose = true,
    this.contentPadding,
    this.maxHeightFactor,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final bool isDismissible;
  final ValueListenable<bool>? dismissibleListenable;
  final bool showFloatingClose;
  final EdgeInsetsGeometry? contentPadding;
  final double? maxHeightFactor;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final double availableH = math.max(
      120.0,
      screenSize.height - keyboardInset - 48.0,
    );
    final double maxH = math.min(
      availableH,
      math.min(
        screenSize.height * (maxHeightFactor ?? 0.84).clamp(0.40, 0.90),
        math.max(120.0, (screenSize.height - keyboardInset) * 0.94),
      ),
    );
    final double maxW = math.min(
      AppWindowSpec.tabletDialogMaxWidth,
      math.max(240.0, screenSize.width - 48.0),
    );
    final Color bg = theme.cardSurfaceBg;
    final double radius = GalleryModalSheet.topCornerRadius;
    final bool hasHeader =
        title != null || subtitle != null || trailing != null;
    final bool effectiveFloatingClose =
        showFloatingClose &&
        !hasHeader &&
        isDismissible &&
        contentPadding != EdgeInsets.zero;

    final Widget bodyColumn = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (hasHeader)
          _AdaptiveModalHeader(
            theme: theme,
            title: title,
            subtitle: subtitle,
            trailing: trailing,
            showCloseButton: isDismissible && trailing == null,
            dismissibleListenable: dismissibleListenable,
            topPadding: 14,
          )
        else if (contentPadding != EdgeInsets.zero)
          const SizedBox(height: 16),
        Flexible(
          child: Padding(
            padding:
                contentPadding ?? const EdgeInsets.fromLTRB(22, 0, 22, 20),
            child: child,
          ),
        ),
      ],
    );

    final Widget dialogHost = Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: title ?? '弹窗面板',
      child: Padding(
        padding: EdgeInsets.fromLTRB(24, 24, 24, 24 + keyboardInset),
        // 契约 6：宿主消费 viewInsets.bottom 后立即剥离，彻底杜绝子表单双扣键盘。
        child: MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          child: Center(
            child: RepaintBoundary(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
                child: Container(
                  key: const Key('gallery_modal_dialog_surface'),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: 0.6,
                    ),
                    boxShadow: theme.opticalCardShadows(elevation: 1.25),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(radius),
                    child: OpticalRimOverlay(
                      theme: theme,
                      borderRadius: radius,
                      strokeWidth: 0.65,
                      child: Material(
                        type: MaterialType.transparency,
                        child: effectiveFloatingClose
                            ? Stack(
                                children: <Widget>[
                                  bodyColumn,
                                  Positioned(
                                    top: 6,
                                    right: 6,
                                    child: _ModalCloseCircleButton(
                                      key: const Key(
                                        'gallery_modal_floating_close_btn',
                                      ),
                                      theme: theme,
                                      visualSize: 30,
                                      dismissibleListenable:
                                          dismissibleListenable,
                                    ),
                                  ),
                                ],
                              )
                            : bodyColumn,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return _DismissibleModalScope(
      isDismissible: isDismissible,
      dismissibleListenable: dismissibleListenable,
      blockBarrierOutside: true,
      child: dialogHost,
    );
  }
}

class _GallerySideDrawerContainer extends StatefulWidget {
  const _GallerySideDrawerContainer({
    super.key,
    required this.theme,
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    required this.isDismissible,
    this.dismissibleListenable,
    this.showFloatingClose = true,
    this.contentPadding,
  });

  final AdaptivePhotoTheme theme;
  final Widget child;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final bool isDismissible;
  final ValueListenable<bool>? dismissibleListenable;
  final bool showFloatingClose;
  final EdgeInsetsGeometry? contentPadding;

  @override
  State<_GallerySideDrawerContainer> createState() =>
      _GallerySideDrawerContainerState();
}

class _GallerySideDrawerContainerState
    extends State<_GallerySideDrawerContainer>
    with SingleTickerProviderStateMixin {
  static const SpringDescription _snapBackSpring = SpringDescription(
    mass: 1.0,
    stiffness: 380.0,
    damping: 31.0,
  );

  late final AnimationController _dragOffsetController;
  bool _dismissing = false;
  late bool _dynamicDismissible;

  @override
  void initState() {
    super.initState();
    _dragOffsetController = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _dynamicDismissible = widget.dismissibleListenable?.value ?? true;
    widget.dismissibleListenable?.addListener(_handleDismissibleChanged);
  }

  @override
  void didUpdateWidget(covariant _GallerySideDrawerContainer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(
      oldWidget.dismissibleListenable,
      widget.dismissibleListenable,
    )) {
      oldWidget.dismissibleListenable?.removeListener(
        _handleDismissibleChanged,
      );
      _dynamicDismissible = widget.dismissibleListenable?.value ?? true;
      widget.dismissibleListenable?.addListener(_handleDismissibleChanged);
    }
    if (!_canDismissNow && !_dismissing && _dragOffsetController.value > 0.0) {
      _animateDragBack();
    }
  }

  @override
  void dispose() {
    widget.dismissibleListenable?.removeListener(_handleDismissibleChanged);
    _dragOffsetController.dispose();
    super.dispose();
  }

  bool get _canDismissNow => widget.isDismissible && _dynamicDismissible;

  void _handleDismissibleChanged() {
    final bool next = widget.dismissibleListenable?.value ?? true;
    if (next == _dynamicDismissible) return;
    if (!mounted) {
      _dynamicDismissible = next;
      return;
    }
    setState(() => _dynamicDismissible = next);
    if (!_canDismissNow && !_dismissing && _dragOffsetController.value > 0.0) {
      _animateDragBack();
    }
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (!_canDismissNow || _dismissing) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (_dragOffsetController.isAnimating) {
      _dragOffsetController.stop();
    }
  }

  void _handleHorizontalDragUpdate(
    DragUpdateDetails details,
    double drawerWidth,
  ) {
    if (!_canDismissNow || _dismissing || drawerWidth <= 1.0) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final double current = _dragOffsetController.value;
    final double dx = details.delta.dx;
    if (current <= 0.0 && dx <= 0.0) return;
    _dragOffsetController.value = (current + dx).clamp(0.0, drawerWidth);
  }

  Future<void> _handleHorizontalDragEnd(
    DragEndDetails details,
    double drawerWidth,
  ) async {
    if (!_canDismissNow || _dismissing) return;
    final double offset = _dragOffsetController.value;
    if (offset <= 0.0) return;
    if (ModalRoute.of(context)?.isCurrent != true) {
      _animateDragBack();
      return;
    }
    final double vx = details.velocity.pixelsPerSecond.dx;
    final bool shouldDismiss =
        (offset >= drawerWidth * 0.28 || vx > 480.0) && vx > -200.0;
    if (shouldDismiss) {
      final ModalRoute<dynamic>? route = ModalRoute.of(context);
      if (route?.isCurrent != true) return;
      _dismissing = true;
      final bool popped = await Navigator.of(context).maybePop();
      if (mounted && (!popped || (route != null && route.isCurrent))) {
        _dismissing = false;
        _animateDragBack();
      }
      return;
    }
    _animateDragBack(vx);
  }

  void _handleHorizontalDragCancel() {
    if (!_canDismissNow || _dismissing) return;
    if (_dragOffsetController.value > 0.0) {
      _animateDragBack();
    }
  }

  void _animateDragBack([double velocityPxPerSec = 0.0]) {
    if (!mounted) return;
    if (AppMotion.reduceMotionOf(context)) {
      _dragOffsetController.value = 0.0;
      return;
    }
    final simulation = SpringSimulation(
      _snapBackSpring,
      _dragOffsetController.value,
      0.0,
      velocityPxPerSec.clamp(-2400.0, 2400.0),
    );
    _dragOffsetController.animateWith(simulation);
  }

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final double drawerWidth = math.min(
      AppWindowSpec.tabletSideDrawerWidth,
      screenSize.width * 0.85,
    );
    final Color bg = widget.theme.cardSurfaceBg;
    const BorderRadius leftRounded = BorderRadius.horizontal(
      left: Radius.circular(20.0),
    );
    final bool hasHeader =
        widget.title != null ||
        widget.subtitle != null ||
        widget.trailing != null;
    final bool effectiveFloatingClose =
        widget.showFloatingClose &&
        !hasHeader &&
        widget.isDismissible &&
        widget.contentPadding != EdgeInsets.zero;
    final bool currentDismissible = _canDismissNow;

    final Widget drawerBody = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (hasHeader)
          _AdaptiveModalHeader(
            theme: widget.theme,
            title: widget.title,
            subtitle: widget.subtitle,
            trailing: widget.trailing,
            showCloseButton: widget.isDismissible && widget.trailing == null,
            dismissibleListenable: widget.dismissibleListenable,
            topPadding: 10,
          )
        else if (widget.contentPadding != EdgeInsets.zero)
          const SizedBox(height: 10),
        Flexible(
          child: Padding(
            padding:
                widget.contentPadding ??
                const EdgeInsets.fromLTRB(20, 0, 20, 18),
            child: widget.child,
          ),
        ),
      ],
    );

    final Widget drawerSurface = RepaintBoundary(
      child: Container(
        key: const Key('gallery_modal_side_drawer_surface'),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: leftRounded,
          border: Border(
            left: BorderSide(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          boxShadow: <BoxShadow>[
            BoxShadow(
              color: widget.theme.pack.opticalShadowInk.withValues(
                alpha: widget.theme.isLight ? 0.10 : 0.34,
              ),
              blurRadius: 28,
              offset: const Offset(-6, 0),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: leftRounded,
          child: SafeArea(
            left: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: keyboardInset),
              // 契约 6：右侧抽屉消费 viewInsets.bottom 后立即剥离，彻底杜绝子表单双扣键盘。
              child: MediaQuery.removeViewInsets(
                context: context,
                removeBottom: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: effectiveFloatingClose
                      ? Stack(
                          children: <Widget>[
                            drawerBody,
                            Positioned(
                              top: 6,
                              right: 6,
                              child: _ModalCloseCircleButton(
                                key: const Key(
                                  'gallery_modal_floating_close_btn',
                                ),
                                theme: widget.theme,
                                visualSize: 30,
                                dismissibleListenable:
                                    widget.dismissibleListenable,
                              ),
                            ),
                          ],
                        )
                      : drawerBody,
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final Widget drawerHost = Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: widget.title ?? '右侧面板',
      child: Align(
        alignment: Alignment.centerRight,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart:
              currentDismissible ? _handleHorizontalDragStart : null,
          onHorizontalDragUpdate: currentDismissible
              ? (details) => _handleHorizontalDragUpdate(details, drawerWidth)
              : null,
          onHorizontalDragEnd: currentDismissible
              ? (details) => _handleHorizontalDragEnd(details, drawerWidth)
              : null,
          onHorizontalDragCancel:
              currentDismissible ? _handleHorizontalDragCancel : null,
          child: AnimatedBuilder(
            animation: _dragOffsetController,
            builder: (context, child) {
              final double dx = _dragOffsetController.value.clamp(
                0.0,
                drawerWidth,
              );
              return Transform.translate(
                offset: Offset(dx, 0.0),
                child: child,
              );
            },
            child: SizedBox(
              width: drawerWidth,
              height: double.infinity,
              child: drawerSurface,
            ),
          ),
        ),
      ),
    );

    return PopScope(
      canPop: currentDismissible,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Positioned.fill(
            child: IgnorePointer(
              ignoring: currentDismissible,
              child: ExcludeSemantics(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _noopModalBarrierTap,
                ),
              ),
            ),
          ),
          drawerHost,
        ],
      ),
    );
  }
}

class _AdaptiveModalHeader extends StatelessWidget {
  const _AdaptiveModalHeader({
    required this.theme,
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.showCloseButton,
    required this.topPadding,
    this.dismissibleListenable,
  });

  final AdaptivePhotoTheme theme;
  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final bool showCloseButton;
  final double topPadding;
  final ValueListenable<bool>? dismissibleListenable;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(22, topPadding, 16, 12),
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
                      fontSize: 17.5,
                    ),
                  ),
                if (subtitle != null &&
                    subtitle!.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 3),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: theme.textSecondary,
                      fontSize: 12.2,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: 10),
            trailing!,
          ] else if (showCloseButton) ...<Widget>[
            const SizedBox(width: 4),
            _ModalCloseCircleButton(
              key: const Key('gallery_modal_close_btn'),
              theme: theme,
              dismissibleListenable: dismissibleListenable,
            ),
          ],
        ],
      ),
    );
  }
}

/// 满足 >= 44×44dp 无障碍最小触控热区的克制圆形关闭按钮。
class _ModalCloseCircleButton extends StatelessWidget {
  const _ModalCloseCircleButton({
    super.key,
    required this.theme,
    this.visualSize = 34.0,
    this.dismissibleListenable,
  });

  final AdaptivePhotoTheme theme;
  final double visualSize;
  final ValueListenable<bool>? dismissibleListenable;

  Widget _buildButton(BuildContext context, bool enabled) {
    return Semantics(
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: '关闭面板',
      child: SpringPressable(
        onTap: enabled
            ? () {
                if (ModalRoute.of(context)?.isCurrent != true) return;
                Navigator.of(context).maybePop();
              }
            : null,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: visualSize,
              height: visualSize,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.surfaceSecondary.withValues(
                  alpha: theme.isLight ? 0.72 : 0.85,
                ),
              ),
              child: Icon(
                Icons.close_rounded,
                size: visualSize <= 30.0 ? 16 : 17,
                color: enabled
                    ? theme.textSecondary
                    : theme.textSecondary.withValues(alpha: 0.38),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final listenable = dismissibleListenable;
    if (listenable == null) {
      return _buildButton(context, true);
    }
    return ValueListenableBuilder<bool>(
      valueListenable: listenable,
      builder: (ctx, enabled, _) => _buildButton(ctx, enabled),
    );
  }
}

/// V10.0 全站统一标准底部弹层容器：
/// 严守阳光桌面纯色美学、24dp 顶部圆角、36×4dp 极细抓手、安全区留白与无障碍路由语义。
/// V11.5 统一规范：外层单次消费 `viewInsets.bottom` 并剥离防子表单双扣键盘，按 `(H - keyboard) * 0.94` 安全限高。
class GalleryModalSheet extends StatelessWidget {
  const GalleryModalSheet({
    super.key,
    required this.theme,
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    this.showDragHandle = true,
    this.showCloseButton = false,
    this.isDismissible = true,
    this.dismissibleListenable,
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
  final bool showCloseButton;
  final bool isDismissible;
  final ValueListenable<bool>? dismissibleListenable;
  final EdgeInsetsGeometry? contentPadding;
  final double? maxHeightFactor;
  final Color? surfaceColor;

  @override
  Widget build(BuildContext context) {
    final double screenHeight = MediaQuery.sizeOf(context).height;
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final bool compactHeight = screenHeight < 460;
    final double maxH = math.min(
      screenHeight * (compactHeight ? 0.95 : (maxHeightFactor ?? 0.90).clamp(0.35, 0.95)),
      math.max(120.0, (screenHeight - keyboardInset) * (compactHeight ? 0.95 : 0.94)),
    );
    final Color bg = surfaceColor ?? theme.cardSurfaceBg;

    Widget inner = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showDragHandle)
          Padding(
            padding: EdgeInsets.only(top: compactHeight ? 6 : 10, bottom: compactHeight ? 4 : 6),
            child: Center(
              child: Container(
                key: const Key('gallery_modal_sheet_handle'),
                width: dragHandleSize.width,
                height: dragHandleSize.height,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.textSecondary.withValues(alpha: 0.46),
                ),
              ),
            ),
          ),
        if (title != null || subtitle != null || trailing != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 10),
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
                ] else if (showCloseButton) ...<Widget>[
                  const SizedBox(width: 4),
                  _ModalCloseCircleButton(
                    key: const Key('gallery_modal_close_btn'),
                    theme: theme,
                    dismissibleListenable: dismissibleListenable,
                  ),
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

    final Widget sheetHost = Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      // 宿主单次消费 viewInsets.bottom 后立即剥离，彻底杜绝子表单与搜索面板双扣键盘溢出。
      child: MediaQuery.removeViewInsets(
        context: context,
        removeBottom: true,
        child: RepaintBoundary(
          child: Semantics(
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
          ),
        ),
      ),
    );

    return _DismissibleModalScope(
      isDismissible: isDismissible,
      dismissibleListenable: dismissibleListenable,
      child: sheetHost,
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

    final Widget body = Padding(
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
    this.privacyBadgeLabel,
    this.privacyBadgeTitle,
    this.privacyBadgeDetail,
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
  final String? privacyBadgeLabel;
  final String? privacyBadgeTitle;
  final String? privacyBadgeDetail;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final bool compact = screenSize.height < 520.0;
    final EdgeInsets resolvedPadding = padding.resolve(
      Directionality.of(context),
    );
    final EdgeInsets effectivePadding = compact
        ? EdgeInsets.fromLTRB(
            resolvedPadding.left,
            math.min(resolvedPadding.top, 12.0),
            resolvedPadding.right,
            math.min(resolvedPadding.bottom, 12.0),
          )
        : resolvedPadding;
    final double iconBoxSize = compact ? 44.0 : 56.0;
    final double artSize = compact ? 50.0 : 68.0;

    final Widget core = Padding(
      padding: effectivePadding,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null)
              Container(
                width: iconBoxSize,
                height: iconBoxSize,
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
                  size: compact ? 20.0 : 24.0,
                  color: theme.textSecondary,
                ),
              )
            else
              SizedBox(
                width: artSize,
                height: artSize,
                child: CustomPaint(
                  painter: _MinimalGeometryEmptyPainter(
                    kind: illustration,
                    strokeColor: theme.textSecondary.withValues(alpha: 0.62),
                    accentColor: theme.accent,
                  ),
                ),
              ),
            SizedBox(height: compact ? 8.0 : 14.0),
            Text(
              title,
              textAlign: TextAlign.center,
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: compact ? 14.5 : 15.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            if (subtitle != null && subtitle!.trim().isNotEmpty) ...<Widget>[
              SizedBox(height: compact ? 4.0 : 6.0),
              Text(
                subtitle!,
                textAlign: TextAlign.center,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: compact ? 12.0 : 12.5,
                  height: compact ? 1.4 : 1.5,
                ),
              ),
            ],
            if (actionLabel != null && onAction != null) ...<Widget>[
              SizedBox(height: compact ? 12.0 : 18.0),
              Semantics(
                button: true,
                excludeSemantics: true,
                label: actionLabel,
                child: SpringPressable(
                  key: actionKey,
                  onTap: onAction,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: compact ? 44.0 : 48.0,
                    ),
                    child: Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: compact ? 10 : 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        actionLabel!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: ThemeTypography.metaStyle(
                          color: theme.controlActiveFg,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
            if (privacyBadgeLabel != null &&
                privacyBadgeLabel!.trim().isNotEmpty) ...<Widget>[
              SizedBox(height: compact ? 6.0 : 10.0),
              Semantics(
                button: true,
                excludeSemantics: true,
                label: privacyBadgeLabel!,
                child: SpringPressable(
                  key: const Key('empty_state_privacy_badge'),
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    showDialog<void>(
                      context: context,
                      builder: (dialogCtx) => GalleryActionDialog(
                        key: const Key('empty_state_privacy_dialog'),
                        theme: theme,
                        title: Row(
                          children: <Widget>[
                            Icon(
                              Icons.lock_outline_rounded,
                              size: 18,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                privacyBadgeTitle ?? '本地隐私保护',
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: theme.textPrimary,
                                  fontSize: 15.5,
                                ),
                              ),
                            ),
                          ],
                        ),
                        content: Text(
                          privacyBadgeDetail ??
                              '照片与回忆均安全保存在你的本机设备空间中，不经过任何第三方服务器。',
                          style: ThemeTypography.editorialCaptionStyle(
                            color: theme.textSecondary,
                            fontSize: 13.0,
                            height: 1.5,
                          ),
                        ),
                        actions: GalleryModalActionRow(
                          theme: theme,
                          primaryLabel: '知道了',
                          onPrimary: () => Navigator.of(dialogCtx).pop(),
                        ),
                      ),
                    );
                  },
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44.0,
                      minHeight: 44.0,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(
                            Icons.lock_outline_rounded,
                            size: 13.5,
                            color: theme.textSecondary,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              privacyBadgeLabel!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.6,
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
      ),
    );

    // 不包裹 LayoutBuilder，确保置于 SliverFillRemaining(hasScrollBody: false) 等需要
    // intrinsic 尺寸测量的容器内零断言崩溃，同时通过 Center + SingleChildScrollView 保障矮横屏零溢出。
    return Center(
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        child: core,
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

/// V12.0 U-10：全站统一弹窗/抽屉底部操作按钮排（左次 / 右主规范；窄屏或大字号自动双行防挤压）。
class GalleryModalActionRow extends StatelessWidget {
  const GalleryModalActionRow({
    super.key,
    required this.theme,
    required this.primaryLabel,
    required this.onPrimary,
    this.primaryKey,
    this.secondaryLabel,
    this.onSecondary,
    this.secondaryKey,
    this.destructive = false,
  });

  final AdaptivePhotoTheme theme;
  final String primaryLabel;
  final VoidCallback? onPrimary;
  final Key? primaryKey;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;
  final Key? secondaryKey;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    // 避开 LayoutBuilder 以兼容 AlertDialog 等 IntrinsicWidth 测量场景：按视口宽度估算弹窗操作排可用宽度。
    final double estAvailWidth = math.max(
      0.0,
      MediaQuery.sizeOf(context).width - 64.0,
    );
    final bool stackVertically = estAvailWidth < 290.0 || textScale >= 1.3;
    final Color primaryBg = destructive
        ? theme.dangerColor
        : theme.controlActiveBg;
    final Color primaryFg = destructive
        ? theme.onDanger
        : theme.controlActiveFg;

    final Widget primaryBtn = Semantics(
      button: true,
      excludeSemantics: true,
      label: primaryLabel,
      child: SpringPressable(
        key: primaryKey,
        onTap: onPrimary,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44.0, minWidth: 44.0),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 18,
              vertical: 11,
            ),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: onPrimary != null
                  ? primaryBg
                  : primaryBg.withValues(alpha: 0.4),
            ),
            child: Text(
              primaryLabel,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: ThemeTypography.metaStyle(
                color: primaryFg,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );

    if (secondaryLabel == null) {
      return SizedBox(width: double.infinity, child: primaryBtn);
    }

    final Widget secondaryBtn = Semantics(
      button: true,
      excludeSemantics: true,
      label: secondaryLabel!,
      child: SpringPressable(
        key: secondaryKey,
        onTap: onSecondary,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44.0, minWidth: 44.0),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 11,
            ),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: theme.surfaceSecondary,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Text(
              secondaryLabel!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: ThemeTypography.metaStyle(
                color: theme.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );

    if (stackVertically) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          primaryBtn,
          const SizedBox(height: 8),
          secondaryBtn,
        ],
      );
    }

    return Row(
      children: <Widget>[
        Expanded(child: secondaryBtn),
        const SizedBox(width: 10),
        Expanded(child: primaryBtn),
      ],
    );
  }
}

class GalleryActionDialog extends StatelessWidget {
  const GalleryActionDialog({
    super.key,
    required this.theme,
    required this.title,
    required this.content,
    required this.actions,
    this.insetPadding = const EdgeInsets.symmetric(
      horizontal: 20,
      vertical: 16,
    ),
  });

  final AdaptivePhotoTheme theme;
  final Widget title;
  final Widget content;
  final GalleryModalActionRow actions;
  final EdgeInsets insetPadding;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: insetPadding,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: OpticalSurfaceCard(
          theme: theme,
          borderRadius: 22,
          color: theme.paperFrameBg,
          clipBehavior: Clip.antiAlias,
          child: LayoutBuilder(
            builder: (context, bounds) {
              final pinActions = bounds.maxHeight >= 218;
              final body = SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 20, 18, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      namesRoute: true,
                      header: true,
                      child: DefaultTextStyle(
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 17,
                        ),
                        child: title,
                      ),
                    ),
                    const SizedBox(height: 14),
                    DefaultTextStyle(
                      style: ThemeTypography.bodyStyle(
                        color: theme.textSecondary,
                        fontSize: 14,
                      ),
                      child: content,
                    ),
                    const SizedBox(height: 18),
                    if (!pinActions) actions,
                  ],
                ),
              );
              if (!pinActions) return body;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(child: body),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    child: actions,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
