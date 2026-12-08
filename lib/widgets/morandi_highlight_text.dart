import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../models/text_highlight_span.dart';
import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'glass_toast.dart';
import 'optical_surface_card.dart';

/// 管理同页多段手账/明信片/胶囊信的莫兰迪选字高亮聚光灯状态：
/// - 维护当前聚焦段落与分句索引（其余段落通过文字与底色 alpha 柔和退暗至 `0.42`，零 `saveLayer`）；
/// - 记忆最近一次标记的段落与分句，支持「↗ 跳至上次标记」平滑滚动与聚焦；
/// - 可绑定底部输入框 `FocusNode`，输入框获焦瞬间自动收起调色浮条，保障零丢焦。
class MorandiHighlightScopeController extends ChangeNotifier {
  String? _activeItemId;
  int? _activeClauseIndex;
  String? _lastMarkedItemId;
  int? _lastMarkedClauseIndex;
  int _lastMarkedAtMs = 0;

  final Map<String, GlobalKey> _itemKeys = <String, GlobalKey>{};
  final Map<String, ({int clauseIndex, int updatedAtMs})> _itemLatestMarks =
      <String, ({int clauseIndex, int updatedAtMs})>{};
  final Map<FocusNode, VoidCallback> _focusListeners =
      <FocusNode, VoidCallback>{};
  final ValueNotifier<int> _repositionSignal = ValueNotifier<int>(0);
  bool _pendingDeferredNotify = false;
  bool _disposed = false;

  String? get activeItemId => _activeItemId;
  int? get activeClauseIndex => _activeClauseIndex;
  String? get lastMarkedItemId => _lastMarkedItemId;
  int? get lastMarkedClauseIndex => _lastMarkedClauseIndex;
  bool get isDisposed => _disposed;

  /// 滚动或跳转到目标段完成后的轻量化重定位信号（仅刷新浮条定位，不重建段落）。
  ValueListenable<int> get repositionListenable => _repositionSignal;

  /// 安全注册/注销监听：防止宿主在 `dispose` 中早于子组件释放外部 `scopeController` 时抛断言。
  void addListenerSafe(VoidCallback listener) {
    if (_disposed) return;
    addListener(listener);
  }

  void removeListenerSafe(VoidCallback listener) {
    if (_disposed) return;
    removeListener(listener);
  }

  void addRepositionListenerSafe(VoidCallback listener) {
    if (_disposed) return;
    _repositionSignal.addListener(listener);
  }

  void removeRepositionListenerSafe(VoidCallback listener) {
    if (_disposed) return;
    _repositionSignal.removeListener(listener);
  }

  bool get isFocusing => _activeItemId != null;

  bool get hasAnyMarked =>
      _lastMarkedItemId != null && _lastMarkedClauseIndex != null;

  bool isItemFocused(String itemId) => _activeItemId == itemId;

  /// 当同页存在聚焦段且不是当前段时返回 `true`（触发 `0.42` 柔和退暗）。
  bool shouldDimItem(String itemId) =>
      _activeItemId != null && _activeItemId != itemId;

  /// 是否存在可跳转的「上次标记」位置（且不是当前正聚焦的分句）。
  bool get canJumpToLastMarked {
    final targetItem = _lastMarkedItemId;
    final targetClause = _lastMarkedClauseIndex;
    if (targetItem == null || targetClause == null) return false;
    return targetItem != _activeItemId || targetClause != _activeClauseIndex;
  }

  void _notifyListenersSafely() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_pendingDeferredNotify) return;
      _pendingDeferredNotify = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _pendingDeferredNotify = false;
        if (!_disposed) {
          notifyListeners();
        }
      });
      return;
    }
    notifyListeners();
  }

  void _emitRepositionSignal() {
    if (_disposed) return;
    _repositionSignal.value = _repositionSignal.value + 1;
  }

  /// 注册段落锚点 Key，供「↗ 跳至上次标记」平滑滚动到位。
  void registerItemKey(String itemId, GlobalKey key) {
    if (_disposed) return;
    _itemKeys[itemId] = key;
  }

  void unregisterItemKey(String itemId, GlobalKey key) {
    if (_disposed) return;
    if (identical(_itemKeys[itemId], key)) {
      _itemKeys.remove(itemId);
    }
  }

  /// 静默同步某段已持久化的最新标记信息（用于冷启动后也能跳回历史标记；不触发 build 期通知）。
  void syncPersistedMark({
    required String itemId,
    required int? latestClauseIndex,
    required int latestUpdatedAtMs,
  }) {
    if (latestClauseIndex == null) {
      final removed = _itemLatestMarks.remove(itemId);
      if (removed != null && _lastMarkedItemId == itemId) {
        _recomputeFallbackLastMarked();
      }
      return;
    }
    _itemLatestMarks[itemId] = (
      clauseIndex: latestClauseIndex,
      updatedAtMs: latestUpdatedAtMs,
    );
    if (_lastMarkedItemId == null ||
        latestUpdatedAtMs > _lastMarkedAtMs ||
        (_lastMarkedItemId == itemId && _lastMarkedClauseIndex == null)) {
      _lastMarkedItemId = itemId;
      _lastMarkedClauseIndex = latestClauseIndex;
      _lastMarkedAtMs = latestUpdatedAtMs;
    }
  }

  /// 绑定输入框焦点：一旦软键盘/输入框获焦立即收起聚光灯浮条。
  void bindFocusNode(FocusNode? node) {
    if (node == null || _focusListeners.containsKey(node)) return;
    void listener() {
      if (node.hasFocus && isFocusing) {
        clearFocus();
      }
    }

    _focusListeners[node] = listener;
    node.addListener(listener);
  }

  void unbindFocusNode(FocusNode? node) {
    if (node == null) return;
    final listener = _focusListeners.remove(node);
    if (listener != null) {
      node.removeListener(listener);
    }
  }

  /// 聚焦指定段落的指定分句；若再次点击同一分句则自动退出聚光灯聚焦态。
  void toggleOrFocusClause(String itemId, int clauseIndex) {
    if (_activeItemId == itemId && _activeClauseIndex == clauseIndex) {
      clearFocus();
      return;
    }
    focusClause(itemId, clauseIndex);
  }

  /// 强制聚焦指定段落的指定分句。
  void focusClause(String itemId, int clauseIndex) {
    if (_disposed) return;
    if (_activeItemId == itemId && _activeClauseIndex == clauseIndex) return;
    _activeItemId = itemId;
    _activeClauseIndex = clauseIndex;
    _notifyListenersSafely();
  }

  /// 记录本次选色标记的位置，供后续「↗ 跳至上次标记」回跳。
  void recordMarked(
    String itemId,
    int clauseIndex, {
    int? updatedAtMs,
  }) {
    if (_disposed) return;
    final ts = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;
    _itemLatestMarks[itemId] = (clauseIndex: clauseIndex, updatedAtMs: ts);
    _lastMarkedItemId = itemId;
    _lastMarkedClauseIndex = clauseIndex;
    _lastMarkedAtMs = ts;
    _notifyListenersSafely();
  }

  /// 清除某段高亮后同步刷新最近标记索引，避免跳转到已清空的段落。
  void updateMarkAfterClear(
    String itemId, {
    required int? remainingLatestClauseIndex,
    required int remainingLatestAtMs,
  }) {
    if (_disposed) return;
    if (remainingLatestClauseIndex == null) {
      _itemLatestMarks.remove(itemId);
      if (_lastMarkedItemId == itemId) {
        _recomputeFallbackLastMarked();
      }
    } else {
      _itemLatestMarks[itemId] = (
        clauseIndex: remainingLatestClauseIndex,
        updatedAtMs: remainingLatestAtMs,
      );
      if (_lastMarkedItemId == itemId) {
        _lastMarkedClauseIndex = remainingLatestClauseIndex;
        _lastMarkedAtMs = remainingLatestAtMs;
      }
    }
    _notifyListenersSafely();
  }

  /// 退出聚光灯聚焦态，关闭调色浮条并恢复全部段落清晰度。
  void clearFocus() {
    if (_disposed) return;
    if (_activeItemId == null && _activeClauseIndex == null) return;
    _activeItemId = null;
    _activeClauseIndex = null;
    _notifyListenersSafely();
  }

  /// 平滑滚动并聚焦至最近一次标记的段落与分句；
  /// 无论是否开启 `reduceMotion`，滚动落位后均经 `addPostFrameCallback` 刷新浮条坐标与显隐。
  bool jumpToLastMarked({required bool reduceMotion}) {
    if (_disposed || !canJumpToLastMarked) return false;
    final targetItem = _lastMarkedItemId!;
    final targetClause = _lastMarkedClauseIndex!;
    _activeItemId = targetItem;
    _activeClauseIndex = targetClause;
    _notifyListenersSafely();

    void schedulePostScrollReposition() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) {
          _emitRepositionSignal();
        }
      });
    }

    final targetContext = _itemKeys[targetItem]?.currentContext;
    if (targetContext != null && targetContext.mounted) {
      unawaited(
        Scrollable.ensureVisible(
          targetContext,
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
          alignment: 0.36,
        ).catchError((Object _) {}).whenComplete(schedulePostScrollReposition),
      );
    } else {
      schedulePostScrollReposition();
    }
    return true;
  }

  /// 切换照片或重置场景时清空全部聚焦与锚点缓存；
  /// build 期间自动将 `notifyListeners()` 延后至 `addPostFrameCallback` 杜绝红屏报错。
  void resetForScope() {
    if (_disposed) return;
    final hadState =
        _activeItemId != null ||
        _activeClauseIndex != null ||
        _lastMarkedItemId != null ||
        _lastMarkedClauseIndex != null;
    _activeItemId = null;
    _activeClauseIndex = null;
    _lastMarkedItemId = null;
    _lastMarkedClauseIndex = null;
    _lastMarkedAtMs = 0;
    _itemLatestMarks.clear();
    if (hadState) {
      _notifyListenersSafely();
    }
  }

  void _recomputeFallbackLastMarked() {
    String? bestItem;
    int? bestClause;
    var bestTs = -1;
    for (final entry in _itemLatestMarks.entries) {
      if (entry.value.updatedAtMs >= bestTs) {
        bestTs = entry.value.updatedAtMs;
        bestItem = entry.key;
        bestClause = entry.value.clauseIndex;
      }
    }
    _lastMarkedItemId = bestItem;
    _lastMarkedClauseIndex = bestClause;
    _lastMarkedAtMs = bestTs < 0 ? 0 : bestTs;
  }

  @override
  void dispose() {
    _disposed = true;
    for (final entry in _focusListeners.entries) {
      entry.key.removeListener(entry.value);
    }
    _focusListeners.clear();
    _itemKeys.clear();
    _itemLatestMarks.clear();
    _repositionSignal.dispose();
    super.dispose();
  }
}

/// 顶栏「完成」收起按钮（聚焦莫兰迪高亮时出现，呼应 `mockup_10` 右上角完成交互，热区 `>= 44×44dp`）。
class MorandiHighlightDoneButton extends StatelessWidget {
  const MorandiHighlightDoneButton({
    super.key,
    required this.controller,
    required this.theme,
    this.hidden = false,
  });

  final MorandiHighlightScopeController controller;
  final AdaptivePhotoTheme theme;
  final bool hidden;

  @override
  Widget build(BuildContext context) {
    if (hidden || controller.isDisposed) return const SizedBox.shrink();
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        if (controller.isDisposed || !controller.isFocusing) {
          return const SizedBox.shrink();
        }
        return Semantics(
          button: true,
          excludeSemantics: true,
          label: '完成莫兰迪高亮标记',
          child: GestureDetector(
            key: const Key('morandi_highlight_done_btn'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
              controller.clearFocus();
            },
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                minWidth: 44.0,
                minHeight: 44.0,
              ),
              child: Center(
                widthFactor: 1.0,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  child: Text(
                    '完成',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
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

@immutable
class _PaletteAnchorLayout {
  const _PaletteAnchorLayout({
    required this.visible,
    required this.barWidth,
    required this.compactBar,
    required this.placeBelow,
    required this.arrowCenterX,
    required this.followerOffset,
  });

  final bool visible;
  final double barWidth;
  final bool compactBar;
  final bool placeBelow;
  final double arrowCenterX;
  final Offset followerOffset;

  bool isCloseTo(_PaletteAnchorLayout other) {
    return visible == other.visible &&
        compactBar == other.compactBar &&
        placeBelow == other.placeBelow &&
        (barWidth - other.barWidth).abs() < 0.5 &&
        (arrowCenterX - other.arrowCenterX).abs() < 0.5 &&
        (followerOffset.dx - other.followerOffset.dx).abs() < 0.5 &&
        (followerOffset.dy - other.followerOffset.dy).abs() < 0.5;
  }
}

/// V11.3 莫兰迪选字高亮手账文本组件（纯微距光学表面、零原生选择菜单冲突、6 套主题亮暗全适配）。
///
/// - 轻点任意自然分句进入聚光灯聚焦态（同页其余段落经文字/底色 alpha 柔和退暗至 `0.42`，零 `saveLayer`）；
/// - 聚焦分句上方（顶边空间不足时自动翻转至下方）经 `CompositedTransformTarget/Follower` 零延迟跟随弹出莫兰迪调色胶囊；
/// - 同一段内支持不同分句染不同莫兰迪色，选色即刻以圆角荧光笔色片包裹文字；
/// - 软键盘弹起或 [interactive] 为 `false`（如导出纪念长信图）时 0ms 瞬时收起浮条与退暗蒙版，仅保留纸面高亮色。
class MorandiHighlightText extends StatefulWidget {
  const MorandiHighlightText({
    super.key,
    required this.text,
    required this.style,
    required this.theme,
    required this.highlights,
    this.onHighlightsChanged,
    this.scopeController,
    this.itemId,
    this.interactive = true,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle style;
  final AdaptivePhotoTheme theme;
  final List<TextHighlightSpan> highlights;
  final ValueChanged<List<TextHighlightSpan>>? onHighlightsChanged;
  final MorandiHighlightScopeController? scopeController;
  final String? itemId;
  final bool interactive;
  final TextAlign textAlign;

  @override
  State<MorandiHighlightText> createState() => _MorandiHighlightTextState();
}

@immutable
class _CachedHighlightSegment {
  const _CachedHighlightSegment({
    required this.text,
    required this.color,
  });

  final String text;
  final MorandiHighlightColor? color;
}

@immutable
class _CachedSpanBoxes {
  const _CachedSpanBoxes({
    required this.span,
    required this.boxes,
    required this.overlapsFocus,
  });

  final TextHighlightSpan span;
  final List<TextBox> boxes;
  final bool overlapsFocus;
}

@immutable
class _CachedBackdropGeometry {
  const _CachedBackdropGeometry({
    required this.layoutVersion,
    required this.highlights,
    required this.focusedStart,
    required this.focusedEnd,
    required this.focusBoxes,
    required this.spanBoxes,
  });

  final int layoutVersion;
  final List<TextHighlightSpan> highlights;
  final int? focusedStart;
  final int? focusedEnd;
  final List<TextBox> focusBoxes;
  final List<_CachedSpanBoxes> spanBoxes;
}

class _MorandiHighlightTextState extends State<MorandiHighlightText>
    with WidgetsBindingObserver {
  final GlobalKey _itemAnchorKey = GlobalKey();
  final GlobalKey _textPaintKey = GlobalKey();
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _portalController = OverlayPortalController();
  final ValueNotifier<_PaletteAnchorLayout?> _paletteLayoutNotifier =
      ValueNotifier<_PaletteAnchorLayout?>(null);

  MorandiHighlightScopeController? _ownedController;
  ScrollPosition? _scrollPosition;

  late List<({int start, int end, String text})> _clauses;
  late List<TextHighlightSpan> _normalizedHighlights;
  late List<_CachedHighlightSegment> _cachedSegments;
  _CachedBackdropGeometry? _cachedBackdropGeometry;

  // 缓存单个 TextPainter（按排版度量键复用，点击/测量/绘制三处共享，0 重复全量排版）
  TextPainter? _cachedTextPainter;
  String? _cachedTpText;
  TextStyle? _cachedTpStyle;
  TextDirection? _cachedTpDirection;
  TextAlign? _cachedTpAlign;
  TextScaler? _cachedTpScaler;
  double _cachedTpMaxWidth = -1.0;
  int _cachedTpVersion = 0;

  double _lastMaxWidth = 0.0;
  Rect? _activeClauseLocalRect;
  int? _lastFocusedClauseIndex;
  Offset? _lastTapLocalPosition;
  Size? _lastViewportSize;
  EdgeInsets? _lastViewportPadding;
  bool _hasOverlay = false;
  bool _portalSyncScheduled = false;
  bool _portalSyncNeedsRebuild = false;
  bool _repositionScheduled = false;

  MorandiHighlightScopeController get _controller =>
      widget.scopeController ??
      (_ownedController ??= MorandiHighlightScopeController());

  String get _resolvedItemId =>
      widget.itemId ?? 'morandi_item_${identityHashCode(this)}';

  bool get _isEditingEnabled =>
      widget.interactive &&
      widget.onHighlightsChanged != null &&
      _clauses.isNotEmpty;

  bool get _isThisItemFocused =>
      _isEditingEnabled &&
      !_controller.isDisposed &&
      _controller.isItemFocused(_resolvedItemId);

  int? get _validActiveClauseIndex {
    if (!_isThisItemFocused) return null;
    final idx = _controller.activeClauseIndex;
    if (idx == null || idx < 0 || idx >= _clauses.length) return null;
    return idx;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _recomputeClauses();
    _recomputeNormalizedHighlights();
    _attachController(_controller);
    _syncPersistedMarksToScope();
  }

  void _attachController(MorandiHighlightScopeController ctrl) {
    ctrl.addListenerSafe(_onScopeChanged);
    ctrl.addRepositionListenerSafe(_onScopeRepositionSignal);
    ctrl.registerItemKey(_resolvedItemId, _itemAnchorKey);
  }

  void _detachController(
    MorandiHighlightScopeController? ctrl,
    String itemId,
  ) {
    if (ctrl == null || ctrl.isDisposed) return;
    ctrl.removeListenerSafe(_onScopeChanged);
    ctrl.removeRepositionListenerSafe(_onScopeRepositionSignal);
    ctrl.unregisterItemKey(itemId, _itemAnchorKey);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!mounted) return;
    if (state != AppLifecycleState.resumed && _isThisItemFocused) {
      _controller.clearFocus();
      if (_portalController.isShowing) {
        _portalController.hide();
        _paletteLayoutNotifier.value = null;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _hasOverlay = Overlay.maybeOf(context) != null;

    final nextScroll = Scrollable.maybeOf(context)?.position;
    if (!identical(nextScroll, _scrollPosition)) {
      _scrollPosition?.removeListener(_onAncestorScroll);
      _scrollPosition?.isScrollingNotifier.removeListener(
        _onAncestorScrollActivityChanged,
      );
      _scrollPosition = nextScroll;
      _scrollPosition?.addListener(_onAncestorScroll);
      _scrollPosition?.isScrollingNotifier.addListener(
        _onAncestorScrollActivityChanged,
      );
    }

    final Size viewportSize = MediaQuery.sizeOf(context);
    final EdgeInsets viewportPadding = MediaQuery.paddingOf(context);
    final bool viewportChanged =
        _lastViewportSize != viewportSize ||
        _lastViewportPadding != viewportPadding;
    _lastViewportSize = viewportSize;
    _lastViewportPadding = viewportPadding;

    // 切走 Tab（TickerMode=false）或页面退至非顶层路由时自动收起浮条，避免跨 Tab/跨页残留僵尸浮条
    final bool tickerEnabled = TickerMode.valuesOf(context).enabled;
    final bool routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    if ((!tickerEnabled || !routeCurrent) &&
        (_isThisItemFocused || _portalController.isShowing)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final bool stillInactive =
            !TickerMode.valuesOf(context).enabled ||
            !(ModalRoute.of(context)?.isCurrent ?? true);
        if (stillInactive) {
          if (_isThisItemFocused) {
            _controller.clearFocus();
          }
          if (_portalController.isShowing) {
            _portalController.hide();
            _paletteLayoutNotifier.value = null;
          }
        }
      });
    }

    // 软键盘弹出时立即收起聚光灯与调色浮条，绝不与输入框抢焦或遮挡输入栏
    final double viewInsetBottom = MediaQuery.viewInsetsOf(context).bottom;
    if (viewInsetBottom > 0 && _isThisItemFocused) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (MediaQuery.viewInsetsOf(context).bottom > 0 &&
            _isThisItemFocused) {
          _controller.clearFocus();
        }
      });
    }

    if (viewportChanged && _validActiveClauseIndex != null) {
      _scheduleRecalculatePaletteLayout();
    }
    _scheduleSyncPortalVisibility();
  }

  @override
  void didUpdateWidget(covariant MorandiHighlightText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldController = oldWidget.scopeController ?? _ownedController;
    final oldItemId =
        oldWidget.itemId ?? 'morandi_item_${identityHashCode(this)}';

    var needPortalSync =
        oldWidget.interactive != widget.interactive ||
        (oldWidget.onHighlightsChanged == null) !=
            (widget.onHighlightsChanged == null);

    if (!identical(oldWidget.scopeController, widget.scopeController)) {
      _detachController(oldController, oldItemId);
      if (widget.scopeController != null && _ownedController != null) {
        _ownedController!.dispose();
        _ownedController = null;
      }
      _attachController(_controller);
      needPortalSync = true;
    } else if (oldItemId != _resolvedItemId) {
      _controller.unregisterItemKey(oldItemId, _itemAnchorKey);
      _controller.registerItemKey(_resolvedItemId, _itemAnchorKey);
      needPortalSync = true;
    }

    final bool textChanged = oldWidget.text != widget.text;
    final bool highlightsChanged =
        textChanged ||
        (!identical(oldWidget.highlights, widget.highlights) &&
            !listEquals(oldWidget.highlights, widget.highlights));

    if (textChanged) {
      _recomputeClauses();
      _activeClauseLocalRect = null;
      _lastTapLocalPosition = null;
      needPortalSync = true;
    }
    if (highlightsChanged) {
      final prev = _normalizedHighlights;
      _recomputeNormalizedHighlights();
      if (textChanged || !listEquals(prev, _normalizedHighlights)) {
        _syncPersistedMarksToScope();
      }
    }

    if (needPortalSync) {
      _scheduleSyncPortalVisibility();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollPosition?.removeListener(_onAncestorScroll);
    _scrollPosition?.isScrollingNotifier.removeListener(
      _onAncestorScrollActivityChanged,
    );
    _scrollPosition = null;
    _detachController(widget.scopeController ?? _ownedController, _resolvedItemId);
    _ownedController?.dispose();
    _ownedController = null;
    _cachedBackdropGeometry = null;
    _cachedTextPainter?.dispose();
    _cachedTextPainter = null;
    _paletteLayoutNotifier.dispose();
    super.dispose();
  }

  void _recomputeClauses() {
    _clauses = TextHighlightSpan.splitSemanticClauses(widget.text);
  }

  void _recomputeNormalizedHighlights() {
    _normalizedHighlights = TextHighlightSpan.normalizeForText(
      widget.highlights,
      widget.text,
    );
    _rebuildCachedSegments();
    _cachedBackdropGeometry = null;
  }

  void _rebuildCachedSegments() {
    final String text = widget.text;
    if (text.isEmpty || _normalizedHighlights.isEmpty) {
      _cachedSegments = const <_CachedHighlightSegment>[];
      return;
    }
    final boundaries = <int>{0, text.length};
    for (final span in _normalizedHighlights) {
      boundaries.add(
        TextHighlightSpan.snapOffsetToGraphemeBoundary(
          text,
          span.start,
          roundUp: false,
        ),
      );
      boundaries.add(
        TextHighlightSpan.snapOffsetToGraphemeBoundary(
          text,
          span.end,
          roundUp: true,
        ),
      );
    }
    final sortedBounds = boundaries.toList()..sort();
    final segments = <_CachedHighlightSegment>[];
    for (var i = 0; i < sortedBounds.length - 1; i++) {
      final segStart = sortedBounds[i];
      final segEnd = sortedBounds[i + 1];
      if (segEnd <= segStart) continue;
      MorandiHighlightColor? hitColor;
      for (final span in _normalizedHighlights) {
        if (span.start <= segStart && span.end >= segEnd) {
          hitColor = span.color;
          break;
        }
      }
      segments.add(
        _CachedHighlightSegment(
          text: text.substring(segStart, segEnd),
          color: hitColor,
        ),
      );
    }
    _cachedSegments = segments;
  }

  _CachedBackdropGeometry _obtainBackdropGeometry({
    required TextPainter textPainter,
    required int layoutVersion,
    required int? focusedStart,
    required int? focusedEnd,
  }) {
    final existing = _cachedBackdropGeometry;
    if (existing != null &&
        existing.layoutVersion == layoutVersion &&
        identical(existing.highlights, _normalizedHighlights) &&
        existing.focusedStart == focusedStart &&
        existing.focusedEnd == focusedEnd) {
      return existing;
    }
    final bool hasFocus =
        focusedStart != null &&
        focusedEnd != null &&
        focusedEnd > focusedStart;
    final bool focusAlreadyColored =
        hasFocus &&
        _normalizedHighlights.any(
          (s) => s.start < focusedEnd && s.end > focusedStart,
        );
    final List<TextBox> focusBoxes = (hasFocus && !focusAlreadyColored)
        ? textPainter.getBoxesForSelection(
            TextSelection(baseOffset: focusedStart, extentOffset: focusedEnd),
          )
        : const <TextBox>[];

    final List<_CachedSpanBoxes> spanBoxes = <_CachedSpanBoxes>[];
    for (final span in _normalizedHighlights) {
      if (span.color == null) continue;
      final boxes = textPainter.getBoxesForSelection(
        TextSelection(baseOffset: span.start, extentOffset: span.end),
      );
      if (boxes.isEmpty) continue;
      final bool overlapsFocus =
          hasFocus && span.start < focusedEnd && span.end > focusedStart;
      spanBoxes.add(
        _CachedSpanBoxes(
          span: span,
          boxes: boxes,
          overlapsFocus: overlapsFocus,
        ),
      );
    }
    final created = _CachedBackdropGeometry(
      layoutVersion: layoutVersion,
      highlights: _normalizedHighlights,
      focusedStart: focusedStart,
      focusedEnd: focusedEnd,
      focusBoxes: focusBoxes,
      spanBoxes: spanBoxes,
    );
    _cachedBackdropGeometry = created;
    return created;
  }

  TextPainter _obtainLayoutTextPainter({
    required TextStyle layoutStyle,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required double maxWidth,
  }) {
    final existing = _cachedTextPainter;
    if (existing != null &&
        _cachedTpText == widget.text &&
        _cachedTpStyle == layoutStyle &&
        _cachedTpDirection == textDirection &&
        _cachedTpAlign == widget.textAlign &&
        _cachedTpScaler == textScaler &&
        (_cachedTpMaxWidth - maxWidth).abs() < 0.01) {
      return existing;
    }
    existing?.dispose();
    final created = TextPainter(
      text: TextSpan(text: widget.text, style: layoutStyle),
      textDirection: textDirection,
      textAlign: widget.textAlign,
      textScaler: textScaler,
    )..layout(maxWidth: maxWidth);
    _cachedTextPainter = created;
    _cachedTpText = widget.text;
    _cachedTpStyle = layoutStyle;
    _cachedTpDirection = textDirection;
    _cachedTpAlign = widget.textAlign;
    _cachedTpScaler = textScaler;
    _cachedTpMaxWidth = maxWidth;
    _cachedTpVersion += 1;
    return created;
  }

  void _syncPersistedMarksToScope() {
    final latest = _findLatestMarkedClause(_normalizedHighlights);
    _controller.syncPersistedMark(
      itemId: _resolvedItemId,
      latestClauseIndex: latest.clauseIndex,
      latestUpdatedAtMs: latest.updatedAtMs,
    );
  }

  ({int? clauseIndex, int updatedAtMs}) _findLatestMarkedClause(
    List<TextHighlightSpan> spans,
  ) {
    if (spans.isEmpty || _clauses.isEmpty) {
      return (clauseIndex: null, updatedAtMs: 0);
    }
    TextHighlightSpan best = spans.first;
    for (final s in spans) {
      if (s.updatedAtMs >= best.updatedAtMs) {
        best = s;
      }
    }
    final clauseIdx = _clauseIndexForOffset(best.start);
    return (clauseIndex: clauseIdx, updatedAtMs: best.updatedAtMs);
  }

  void _onScopeChanged() {
    if (!mounted) return;
    if (_validActiveClauseIndex != _lastFocusedClauseIndex) {
      _lastTapLocalPosition = null;
      _activeClauseLocalRect = null;
      _lastFocusedClauseIndex = _validActiveClauseIndex;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _scheduleSyncPortalVisibility(rebuild: true);
      return;
    }
    _syncPortalVisibility();
    if (_validActiveClauseIndex != null) {
      _scheduleRecalculatePaletteLayout();
    }
    setState(() {});
  }

  void _onScopeRepositionSignal() {
    if (!mounted || _validActiveClauseIndex == null) return;
    _syncPortalVisibility();
    _scheduleRecalculatePaletteLayout();
  }

  void _scheduleSyncPortalVisibility({bool rebuild = false}) {
    if (rebuild) {
      _portalSyncNeedsRebuild = true;
    }
    if (_portalSyncScheduled) return;
    _portalSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _portalSyncScheduled = false;
      final shouldRebuild = _portalSyncNeedsRebuild;
      _portalSyncNeedsRebuild = false;
      if (!mounted) return;
      _syncPortalVisibility();
      if (_validActiveClauseIndex != null) {
        _recalculatePaletteLayoutIfReady();
      }
      if (shouldRebuild) {
        setState(() {});
      }
    });
  }

  void _scheduleRecalculatePaletteLayout() {
    if (_repositionScheduled) return;
    _repositionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _repositionScheduled = false;
      if (!mounted || _validActiveClauseIndex == null) return;
      _syncPortalVisibility();
      _recalculatePaletteLayoutIfReady();
    });
  }

  /// 滚动时绝不调用整段 `setState`：
  /// 常规可视区内全靠 `CompositedTransformFollower` 硬件 120Hz 同步跟随，
  /// 仅当撞上上下安全区需翻转/钳制或出入视口边界时才轻量更新 `_paletteLayoutNotifier`。
  void _onAncestorScroll() {
    if (!mounted || _validActiveClauseIndex == null) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      _scheduleRecalculatePaletteLayout();
      return;
    }
    if (_portalController.isShowing) {
      _recalculatePaletteLayoutIfReady();
    } else {
      _scheduleSyncPortalVisibility();
    }
  }

  void _onAncestorScrollActivityChanged() {
    if (!mounted || _validActiveClauseIndex == null) return;
    if (_scrollPosition?.isScrollingNotifier.value == false) {
      _scheduleRecalculatePaletteLayout();
    }
  }

  void _syncPortalVisibility() {
    if (!mounted) return;
    final bool tickerEnabled = TickerMode.valuesOf(context).enabled;
    final bool routeCurrent = ModalRoute.of(context)?.isCurrent ?? true;
    final bool shouldShow =
        _hasOverlay &&
        tickerEnabled &&
        routeCurrent &&
        _validActiveClauseIndex != null &&
        MediaQuery.viewInsetsOf(context).bottom <= 0;
    if (shouldShow && !_portalController.isShowing) {
      _portalController.show();
    } else if (!shouldShow && _portalController.isShowing) {
      _portalController.hide();
      _paletteLayoutNotifier.value = null;
    }
  }

  void _recalculatePaletteLayoutIfReady() {
    if (!mounted || _validActiveClauseIndex == null) return;
    final overlayContext = Overlay.maybeOf(context)?.context ?? context;
    final nextLayout = _computePaletteLayout(overlayContext);
    if (nextLayout == null) return;
    final current = _paletteLayoutNotifier.value;
    if (current == null || !current.isCloseTo(nextLayout)) {
      _paletteLayoutNotifier.value = nextLayout;
    }
  }

  int _clauseIndexForOffset(int offset) {
    if (_clauses.isEmpty) return 0;
    final clamped = offset.clamp(0, widget.text.length);
    for (var i = 0; i < _clauses.length; i++) {
      final c = _clauses[i];
      if (clamped >= c.start && clamped <= c.end) {
        return i;
      }
    }
    // 命中标点间隙时温和吸附至距离最近的分句
    var nearestIndex = 0;
    var bestDistance = 1 << 30;
    for (var i = 0; i < _clauses.length; i++) {
      final c = _clauses[i];
      final dist = clamped < c.start
          ? (c.start - clamped)
          : (clamped > c.end ? clamped - c.end : 0);
      if (dist < bestDistance) {
        bestDistance = dist;
        nearestIndex = i;
      }
    }
    return nearestIndex;
  }

  String? _activeColorIdForClause(({int start, int end, String text}) clause) {
    final overlapByColor = <String, int>{};
    for (final span in _normalizedHighlights) {
      final s = math.max(span.start, clause.start);
      final e = math.min(span.end, clause.end);
      if (e > s) {
        overlapByColor[span.colorId] =
            (overlapByColor[span.colorId] ?? 0) + (e - s);
      }
    }
    if (overlapByColor.isEmpty) return null;
    String? bestColor;
    var bestLen = 0;
    for (final entry in overlapByColor.entries) {
      if (entry.value > bestLen) {
        bestLen = entry.value;
        bestColor = entry.key;
      }
    }
    return bestColor;
  }

  void _handleTextTapUp(TapUpDetails details, double maxWidth) {
    if (!_isEditingEnabled || _clauses.isEmpty) return;
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final effectiveStyle = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style);
    final tp = _obtainLayoutTextPainter(
      layoutStyle: effectiveStyle,
      textDirection: textDirection,
      textScaler: textScaler,
      maxWidth: maxWidth,
    );

    final pos = tp.getPositionForOffset(details.localPosition);
    final clauseIndex = _clauseIndexForOffset(pos.offset);
    final tappedClause = _clauses[clauseIndex];
    _lastTapLocalPosition = details.localPosition;
    _lastFocusedClauseIndex = clauseIndex;
    _activeClauseLocalRect = _anchorRectFromBoxes(
      tp.getBoxesForSelection(
        TextSelection(
          baseOffset: tappedClause.start,
          extentOffset: tappedClause.end,
        ),
      ),
      fallbackWidth: tp.width > 0 ? tp.width : maxWidth,
      fallbackHeight: tp.height > 0 ? tp.height : 22.0,
      tapLocalPosition: details.localPosition,
    );

    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _controller.toggleOrFocusClause(_resolvedItemId, clauseIndex);
    if (_validActiveClauseIndex != null) {
      _scheduleRecalculatePaletteLayout();
    }
  }

  void _applyColorToActiveClause(String? colorId) {
    final clauseIdx = _validActiveClauseIndex;
    if (clauseIdx == null || widget.onHighlightsChanged == null) return;
    final clause = _clauses[clauseIdx];
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final next = TextHighlightSpan.applyRange(
      _normalizedHighlights,
      start: clause.start,
      end: clause.end,
      textLength: widget.text.length,
      text: widget.text,
      colorId: colorId,
      updatedAtMs: nowMs,
    );
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _normalizedHighlights = next;
    _rebuildCachedSegments();
    _cachedBackdropGeometry = null;
    if (colorId != null) {
      _controller.recordMarked(_resolvedItemId, clauseIdx, updatedAtMs: nowMs);
    } else {
      final remaining = _findLatestMarkedClause(next);
      _controller.updateMarkAfterClear(
        _resolvedItemId,
        remainingLatestClauseIndex: remaining.clauseIndex,
        remainingLatestAtMs: remaining.updatedAtMs,
      );
    }
    widget.onHighlightsChanged!(next);
    if (mounted) {
      setState(() {});
    }
  }

  static Color _scaleColorAlpha(Color color, double opacityFactor) {
    if (opacityFactor >= 0.999) return color;
    return color.withValues(alpha: (color.a * opacityFactor).clamp(0.0, 1.0));
  }

  TextSpan _buildRichTextSpan(
    TextStyle effectiveStyle, {
    required double opacityFactor,
  }) {
    final text = widget.text;
    final Color baseColor =
        effectiveStyle.color ??
        (widget.theme.isLight
            ? const Color(0xFF1F1D1B)
            : const Color(0xFFF5F1EB));
    final TextStyle resolvedBaseStyle = opacityFactor >= 0.999
        ? effectiveStyle
        : effectiveStyle.copyWith(
            color: _scaleColorAlpha(baseColor, opacityFactor),
          );

    if (text.isEmpty || _cachedSegments.isEmpty) {
      return TextSpan(text: text, style: resolvedBaseStyle);
    }

    final bool isLight = widget.theme.isLight;
    final children = List<InlineSpan>.generate(_cachedSegments.length, (i) {
      final seg = _cachedSegments[i];
      final hitColor = seg.color;
      if (hitColor == null) {
        return TextSpan(text: seg.text);
      }
      final highlightTextColor = hitColor.textFor(isLight: isLight);
      return TextSpan(
        text: seg.text,
        style: TextStyle(
          color: _scaleColorAlpha(highlightTextColor, opacityFactor),
        ),
      );
    }, growable: false);

    return TextSpan(style: resolvedBaseStyle, children: children);
  }

  Rect _measureClauseRect({
    required TextPainter textPainter,
    required ({int start, int end, String text}) clause,
    required double maxWidth,
    Offset? tapLocalPosition,
  }) {
    final boxes = textPainter.getBoxesForSelection(
      TextSelection(baseOffset: clause.start, extentOffset: clause.end),
    );
    final fallbackHeight = textPainter.height > 0 ? textPainter.height : 22.0;
    final fallbackWidth = textPainter.width > 0 ? textPainter.width : maxWidth;

    return _anchorRectFromBoxes(
      boxes,
      fallbackWidth: fallbackWidth,
      fallbackHeight: fallbackHeight,
      tapLocalPosition: tapLocalPosition,
    );
  }

  static Rect _anchorRectFromBoxes(
    List<TextBox> boxes, {
    required double fallbackWidth,
    required double fallbackHeight,
    Offset? tapLocalPosition,
  }) {
    if (boxes.isEmpty) {
      return Rect.fromLTWH(0, 0, fallbackWidth, fallbackHeight);
    }
    var minLeft = boxes.first.left;
    var minTop = boxes.first.top;
    var maxRight = boxes.first.right;
    var maxBottom = boxes.first.bottom;
    for (final box in boxes) {
      if (box.left < minLeft) minLeft = box.left;
      if (box.top < minTop) minTop = box.top;
      if (box.right > maxRight) maxRight = box.right;
      if (box.bottom > maxBottom) maxBottom = box.bottom;
    }

    // 常规 1~2 行短分句：尖角水平指向首行中心，跨行时更符合视线落点
    if (boxes.length == 1 || (maxBottom - minTop) <= 64.0) {
      final firstBox = boxes.first;
      final firstCenter = (firstBox.left + firstBox.right) * 0.5;
      final halfSpan = math.max(8.0, (firstBox.right - firstBox.left) * 0.5);
      return Rect.fromLTRB(
        math.min(minLeft, firstCenter - halfSpan),
        minTop,
        math.max(maxRight, firstCenter + halfSpan),
        maxBottom,
      );
    }

    // 无标点超长段（跨 3~10+ 行）：优先锚定用户点击行所在 TextBox，避免调色条飘到屏幕底边；
    // 非点击触发（如跳至上次标记）则锚定首行。
    TextBox anchorBox = boxes.first;
    if (tapLocalPosition != null) {
      var bestScore = double.infinity;
      for (final box in boxes) {
        final double dy = tapLocalPosition.dy < box.top
            ? box.top - tapLocalPosition.dy
            : (tapLocalPosition.dy > box.bottom
                  ? tapLocalPosition.dy - box.bottom
                  : 0.0);
        final double dx = tapLocalPosition.dx < box.left
            ? box.left - tapLocalPosition.dx
            : (tapLocalPosition.dx > box.right
                  ? tapLocalPosition.dx - box.right
                  : 0.0);
        final double score = dy * 4.0 + dx;
        if (score < bestScore) {
          bestScore = score;
          anchorBox = box;
        }
      }
    }

    final double lineMidY = (anchorBox.top + anchorBox.bottom) * 0.5;
    var lineLeft = anchorBox.left;
    var lineTop = anchorBox.top;
    var lineRight = anchorBox.right;
    var lineBottom = anchorBox.bottom;
    for (final box in boxes) {
      if (lineMidY >= box.top - 2.0 && lineMidY <= box.bottom + 2.0) {
        if (box.left < lineLeft) lineLeft = box.left;
        if (box.top < lineTop) lineTop = box.top;
        if (box.right > lineRight) lineRight = box.right;
        if (box.bottom > lineBottom) lineBottom = box.bottom;
      }
    }
    return Rect.fromLTRB(lineLeft, lineTop, lineRight, lineBottom);
  }

  _PaletteAnchorLayout? _computePaletteLayout(BuildContext overlayContext) {
    final clauseIdx = _validActiveClauseIndex;
    if (!mounted || clauseIdx == null) return null;
    if (MediaQuery.viewInsetsOf(overlayContext).bottom > 0) return null;
    final textBox =
        _textPaintKey.currentContext?.findRenderObject() as RenderBox?;
    if (textBox == null || !textBox.hasSize || !textBox.attached) {
      return null;
    }
    final overlayBox =
        Overlay.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    final origin = textBox.localToGlobal(Offset.zero, ancestor: overlayBox);

    final clause = _clauses[clauseIdx];
    final effectiveStyle = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style);
    final double measureWidth = _lastMaxWidth > 0
        ? _lastMaxWidth
        : textBox.size.width;
    final tp = _obtainLayoutTextPainter(
      layoutStyle: effectiveStyle,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxWidth: measureWidth,
    );
    final localRect =
        _activeClauseLocalRect ??
        _measureClauseRect(
          textPainter: tp,
          clause: clause,
          maxWidth: measureWidth,
          tapLocalPosition: _lastTapLocalPosition,
        );

    final Size screenSize = MediaQuery.sizeOf(overlayContext);
    final EdgeInsets mediaPadding = MediaQuery.paddingOf(overlayContext);
    final double screenW = screenSize.width;
    final double screenH = screenSize.height;
    final double safeLeft = mediaPadding.left + 8.0;
    final double safeRight = math.max(
      safeLeft + 180.0,
      screenW - mediaPadding.right - 8.0,
    );
    final double safeTop = mediaPadding.top + 8.0;
    final double safeBottom = math.max(
      safeTop + 60.0,
      screenH - mediaPadding.bottom - 8.0,
    );

    final double clauseTop = origin.dy + localRect.top;
    final double clauseBottom = origin.dy + localRect.bottom;
    if (clauseBottom < safeTop - 24.0 || clauseTop > safeBottom + 24.0) {
      return const _PaletteAnchorLayout(
        visible: false,
        barWidth: 0.0,
        compactBar: true,
        placeBelow: false,
        arrowCenterX: 22.0,
        followerOffset: Offset.zero,
      );
    }

    final double availableW = math.max(180.0, safeRight - safeLeft);
    // >= 384dp 展示完整「跳至上次标记」且 6 色点均满 44×44dp；
    // 344..384dp 展示紧凑「上次」且 6 色点仍满 44×44dp；
    // < 344dp（如 320dp 极窄屏）由内部均分色点宽度，零溢出且不靠 FittedBox 压扁高度。
    final bool compactBar = availableW < 384.0;
    final double idealWidth = compactBar ? 344.0 : 392.0;
    final double barWidth = math.min(idealWidth, availableW);
    const double bodyHeight = 44.0;
    const double arrowHeight = 7.0;
    const double totalHeight = bodyHeight + arrowHeight;
    const double gap = 6.0;

    final double topAbove = clauseTop - totalHeight - gap;
    final bool placeBelow = topAbove < safeTop;
    final double resolvedTop = placeBelow
        ? (clauseBottom + gap).clamp(
            safeTop,
            math.max(safeTop, safeBottom - totalHeight),
          )
        : topAbove.clamp(
            safeTop,
            math.max(safeTop, safeBottom - totalHeight),
          );

    final double clauseCenterX = origin.dx + localRect.center.dx;
    final double resolvedLeft = (clauseCenterX - barWidth * 0.5).clamp(
      safeLeft,
      math.max(safeLeft, safeRight - barWidth),
    );
    final double arrowCenterX = (clauseCenterX - resolvedLeft).clamp(
      22.0,
      math.max(22.0, barWidth - 22.0),
    );

    return _PaletteAnchorLayout(
      visible: true,
      barWidth: barWidth,
      compactBar: compactBar,
      placeBelow: placeBelow,
      arrowCenterX: arrowCenterX,
      followerOffset: Offset(resolvedLeft - origin.dx, resolvedTop - origin.dy),
    );
  }

  void _handleJumpToLastTap(BuildContext toastContext) {
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    if (!_controller.canJumpToLastMarked) {
      GlassToast.show(
        toastContext,
        _controller.hasAnyMarked ? '已位于最近标记处' : '暂无其他标记',
        theme: widget.theme,
        icon: Icons.bookmark_border_rounded,
        duration: const Duration(milliseconds: 1600),
      );
      return;
    }
    _controller.jumpToLastMarked(
      reduceMotion: AppMotion.reduceMotionOf(toastContext),
    );
  }

  Widget _buildOverlayPalette(BuildContext overlayContext) {
    final initialClauseIdx = _validActiveClauseIndex;
    if (!mounted || initialClauseIdx == null) {
      return const SizedBox.shrink();
    }
    if (MediaQuery.viewInsetsOf(overlayContext).bottom > 0) {
      return const SizedBox.shrink();
    }
    final _PaletteAnchorLayout? fallbackLayout =
        _paletteLayoutNotifier.value ?? _computePaletteLayout(overlayContext);
    if (_paletteLayoutNotifier.value == null) {
      _scheduleRecalculatePaletteLayout();
    }

    return ValueListenableBuilder<_PaletteAnchorLayout?>(
      valueListenable: _paletteLayoutNotifier,
      builder: (context, layout, _) {
        final clauseIdx = _validActiveClauseIndex;
        if (!mounted || clauseIdx == null) {
          return const SizedBox.shrink();
        }
        final effectiveLayout = layout ?? fallbackLayout;
        if (effectiveLayout == null || !effectiveLayout.visible) {
          return const SizedBox.shrink();
        }
        final clause = _clauses[clauseIdx];
        return Positioned(
          left: 0.0,
          top: 0.0,
          width: effectiveLayout.barWidth,
          child: CompositedTransformFollower(
            link: _layerLink,
            showWhenUnlinked: false,
            offset: effectiveLayout.followerOffset,
            child: _MorandiHighlightPaletteBar(
              theme: widget.theme,
              activeColorId: _activeColorIdForClause(clause),
              canJumpToLastMarked: _controller.canJumpToLastMarked,
              compactLabel: effectiveLayout.compactBar,
              pointUpward: effectiveLayout.placeBelow,
              arrowCenterX: effectiveLayout.arrowCenterX,
              onClear: () => _applyColorToActiveClause(null),
              onSelectColor: (color) => _applyColorToActiveClause(color.id),
              onJumpToLast: () => _handleJumpToLastTap(overlayContext),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final activeClauseIdx = _validActiveClauseIndex;
    final activeClause = activeClauseIdx != null
        ? _clauses[activeClauseIdx]
        : null;
    final bool shouldDim =
        widget.interactive && _controller.shouldDimItem(_resolvedItemId);
    final double targetOpacity = shouldDim ? 0.42 : 1.0;
    final Duration dimDuration = (!widget.interactive || reduceMotion)
        ? Duration.zero
        : const Duration(milliseconds: 180);
    final effectiveStyle = DefaultTextStyle.of(
      context,
    ).style.merge(widget.style);

    // 将 LayoutBuilder 上提至 TweenAnimationBuilder 外层，
    // 120Hz 聚光灯退暗动画期间零 LayoutBuilder/TextPainter 重排、零 getBoxesForSelection 重复计算，
    // 并外包 RepaintBoundary 将整段文本重绘隔离在局部合成层。
    Widget textLayer = RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double maxWidth =
              constraints.maxWidth.isFinite && constraints.maxWidth > 0
              ? constraints.maxWidth
              : MediaQuery.sizeOf(context).width;
          final bool widthChanged = (maxWidth - _lastMaxWidth).abs() > 0.5;
          _lastMaxWidth = maxWidth;

          final cachedTp = _obtainLayoutTextPainter(
            layoutStyle: effectiveStyle,
            textDirection: textDirection,
            textScaler: textScaler,
            maxWidth: maxWidth,
          );

          if (activeClause != null) {
            if (_activeClauseLocalRect == null || widthChanged) {
              _activeClauseLocalRect = _measureClauseRect(
                textPainter: cachedTp,
                clause: activeClause,
                maxWidth: maxWidth,
                tapLocalPosition: _lastTapLocalPosition,
              );
              _scheduleRecalculatePaletteLayout();
            }
          } else {
            _activeClauseLocalRect = null;
          }

          final _CachedBackdropGeometry backdropGeometry =
              _obtainBackdropGeometry(
                textPainter: cachedTp,
                layoutVersion: _cachedTpVersion,
                focusedStart: activeClause?.start,
                focusedEnd: activeClause?.end,
              );

          final Widget animatedText = TweenAnimationBuilder<double>(
            tween: Tween<double>(end: targetOpacity),
            duration: dimDuration,
            curve: Curves.easeOutCubic,
            builder: (context, animatedOpacity, _) {
              final double effectiveOpacity = !widget.interactive
                  ? 1.0
                  : animatedOpacity.clamp(0.0, 1.0);
              final rootSpan = _buildRichTextSpan(
                effectiveStyle,
                opacityFactor: effectiveOpacity,
              );
              return CompositedTransformTarget(
                link: _layerLink,
                child: CustomPaint(
                  key: _textPaintKey,
                  painter: _MorandiHighlightBackdropPainter(
                    geometry: backdropGeometry,
                    isLight: widget.theme.isLight,
                    focusAccentColor: widget.theme.accent,
                    opacityFactor: effectiveOpacity,
                  ),
                  child: Text.rich(
                    rootSpan,
                    textAlign: widget.textAlign,
                    textDirection: textDirection,
                    textScaler: textScaler,
                  ),
                ),
              );
            },
          );

          if (!_isEditingEnabled) {
            return animatedText;
          }

          return Semantics(
            button: true,
            hint: '轻点句子进行莫兰迪高亮标记',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (details) => _handleTextTapUp(details, _lastMaxWidth),
              child: animatedText,
            ),
          );
        },
      ),
    );

    if (_hasOverlay) {
      textLayer = OverlayPortal(
        controller: _portalController,
        overlayChildBuilder: _buildOverlayPalette,
        child: textLayer,
      );
    } else if (activeClause != null) {
      // 无 Overlay 宿主的极简单测环境兜底：直接内联渲染调色条，保证交互完整可测
      textLayer = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: _MorandiHighlightPaletteBar(
              theme: widget.theme,
              activeColorId: _activeColorIdForClause(activeClause),
              canJumpToLastMarked: _controller.canJumpToLastMarked,
              compactLabel: true,
              pointUpward: false,
              arrowCenterX: 48,
              onClear: () => _applyColorToActiveClause(null),
              onSelectColor: (color) => _applyColorToActiveClause(color.id),
              onJumpToLast: () => _handleJumpToLastTap(context),
            ),
          ),
          textLayer,
        ],
      );
    }

    return KeyedSubtree(
      key: _itemAnchorKey,
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          textLayer,
          // 零尺寸、无 child 的语义/状态探针：RenderAnimatedOpacityMixin 在 child == null 时
          // 跳过 isRepaintBoundary 与 pushOpacity（0 saveLayer、0 Ticker），
          // 同时保持与既有单测读取退暗目标不透明度契约的 100% 兼容。
          Positioned(
            left: 0,
            top: 0,
            width: 0,
            height: 0,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: targetOpacity,
                duration: Duration.zero,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 在 `RichText` 底层精准绘制跨行圆角莫兰迪荧光笔底色片与聚焦态微边。
///
/// 直接消费按 `layoutVersion` 预缓存的 [_CachedBackdropGeometry]，120Hz 退暗动画期间
/// 零 `getBoxesForSelection`、复用单一填充/描边 `Paint` 对象。
class _MorandiHighlightBackdropPainter extends CustomPainter {
  const _MorandiHighlightBackdropPainter({
    required this.geometry,
    required this.isLight,
    required this.focusAccentColor,
    required this.opacityFactor,
  });

  final _CachedBackdropGeometry geometry;
  final bool isLight;
  final Color focusAccentColor;
  final double opacityFactor;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty || opacityFactor <= 0.001) return;
    if (geometry.focusBoxes.isEmpty && geometry.spanBoxes.isEmpty) return;

    final Paint fillPaint = Paint();
    final Paint strokePaint = Paint()..style = PaintingStyle.stroke;

    // 1. 若当前聚焦分句尚未上色，先铺一层克制的聚光灯柔底，直观反馈已选中分句
    if (geometry.focusBoxes.isNotEmpty) {
      fillPaint.color = focusAccentColor.withValues(
        alpha: ((isLight ? 0.13 : 0.22) * opacityFactor).clamp(0.0, 1.0),
      );
      strokePaint
        ..strokeWidth = 0.75
        ..color = focusAccentColor.withValues(
          alpha: ((isLight ? 0.34 : 0.45) * opacityFactor).clamp(0.0, 1.0),
        );
      for (final box in geometry.focusBoxes) {
        final rrect = _boxToHighlightRRect(box, size.width);
        canvas.drawRRect(rrect, fillPaint);
        canvas.drawRRect(rrect, strokePaint);
      }
    }

    // 2. 逐段绘制莫兰迪荧光笔圆角底色（天然支持跨行独立圆角色片，颜色 alpha 直接响应退暗）
    strokePaint.strokeWidth = 0.85;
    for (final entry in geometry.spanBoxes) {
      final color = entry.span.color;
      if (color == null) continue;
      final baseFill = color.fillFor(isLight: isLight);
      fillPaint.color = baseFill.withValues(
        alpha: (baseFill.a * opacityFactor).clamp(0.0, 1.0),
      );
      if (entry.overlapsFocus) {
        final border = color.borderFor(isLight: isLight);
        strokePaint.color = border.withValues(
          alpha: (border.a * opacityFactor).clamp(0.0, 1.0),
        );
      }
      for (final box in entry.boxes) {
        final rrect = _boxToHighlightRRect(box, size.width);
        canvas.drawRRect(rrect, fillPaint);
        if (entry.overlapsFocus) {
          canvas.drawRRect(rrect, strokePaint);
        }
      }
    }
  }

  static RRect _boxToHighlightRRect(TextBox box, double maxWidth) {
    final left = math.max(-2.0, box.left - 2.5);
    final right = math.min(maxWidth + 2.0, box.right + 2.5);
    final top = box.top - 0.5;
    final bottom = box.bottom + 0.5;
    return RRect.fromRectAndRadius(
      Rect.fromLTRB(left, top, right, bottom),
      const Radius.circular(5.5),
    );
  }

  @override
  bool shouldRepaint(covariant _MorandiHighlightBackdropPainter oldDelegate) {
    return !identical(oldDelegate.geometry, geometry) ||
        oldDelegate.isLight != isLight ||
        oldDelegate.focusAccentColor != focusAccentColor ||
        (oldDelegate.opacityFactor - opacityFactor).abs() > 0.001;
  }
}

/// 悬浮莫兰迪调色胶囊（纯微距光学表面：`RepaintBoundary + OpticalRimOverlay + glassFillElevated`）。
class _MorandiHighlightPaletteBar extends StatelessWidget {
  const _MorandiHighlightPaletteBar({
    required this.theme,
    required this.activeColorId,
    required this.canJumpToLastMarked,
    required this.compactLabel,
    required this.pointUpward,
    required this.arrowCenterX,
    required this.onClear,
    required this.onSelectColor,
    required this.onJumpToLast,
  });

  final AdaptivePhotoTheme theme;
  final String? activeColorId;
  final bool canJumpToLastMarked;
  final bool compactLabel;
  final bool pointUpward;
  final double arrowCenterX;
  final VoidCallback onClear;
  final ValueChanged<MorandiHighlightColor> onSelectColor;
  final VoidCallback onJumpToLast;

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final Color fillColor = theme.glassFillElevated;
    final Color borderColor = theme.cardBorderColor;
    final double borderWidth = math.max(0.65, theme.cardBorderWidth);

    final Widget arrow = SizedBox(
      height: 7.0,
      width: double.infinity,
      child: CustomPaint(
        painter: _PaletteNotchArrowPainter(
          fillColor: fillColor,
          borderColor: borderColor,
          strokeWidth: borderWidth,
          arrowCenterX: arrowCenterX,
          pointUpward: pointUpward,
        ),
      ),
    );

    final Widget capsule = Container(
      height: 44.0,
      decoration: BoxDecoration(
        color: fillColor,
        borderRadius: BorderRadius.circular(22.0),
        border: Border.all(color: borderColor, width: borderWidth),
        boxShadow: theme.opticalCardShadows(compact: true, elevation: 1.35),
      ),
      child: OpticalRimOverlay(
        theme: theme,
        borderRadius: 21.3,
        strokeWidth: 0.65,
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.15,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double availW = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : (compactLabel ? 344.0 : 392.0);
              final double hPad = availW >= 340.0 ? 5.0 : 3.0;
              final double reservedRightW = compactLabel ? 58.0 : 106.0;
              final double dotWidth =
                  ((availW - hPad * 2 - reservedRightW - 4.8) / 6.0).clamp(
                    30.0,
                    44.0,
                  );

              // 无外层 FittedBox 压扁 6 枚色点：360dp+ 全线色点严格 44×44dp，
              // 极窄屏等比均分水平热区并维持 44dp 完整高度与 24dp 圆盘视觉尺寸。
              return Padding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                child: Row(
                  mainAxisSize: MainAxisSize.max,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    // 1. 清除高亮圆钮（暖纸白 + 高对比斜线）
                    _ClearHighlightDot(
                      theme: theme,
                      selected: activeColorId == null,
                      reduceMotion: reduceMotion,
                      hitWidth: dotWidth,
                      onTap: onClear,
                    ),
                    // 2. 五枚 V11 莫兰迪圆点
                    for (final color in MorandiHighlightColor.values)
                      _MorandiColorDot(
                        color: color,
                        theme: theme,
                        selected: activeColorId == color.id,
                        reduceMotion: reduceMotion,
                        hitWidth: dotWidth,
                        onTap: () => onSelectColor(color),
                      ),
                    const SizedBox(width: 2.0),
                    // 3. 柔和竖线分隔
                    Container(
                      width: 0.8,
                      height: 18.0,
                      color: theme.dividerColor,
                    ),
                    const SizedBox(width: 2.0),
                    // 4. ↗ 跳至上次标记（全 6 主题满足 WCAG AA >= 4.5:1，热区 >= 44×44dp）
                    Expanded(
                      child: Semantics(
                        button: true,
                        excludeSemantics: true,
                        label: canJumpToLastMarked ? '跳至上次标记' : '查看上次标记状态',
                        child: GestureDetector(
                          key: const Key('morandi_highlight_jump_last_btn'),
                          behavior: HitTestBehavior.opaque,
                          onTap: onJumpToLast,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44.0,
                              minHeight: 44.0,
                            ),
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4.0,
                                ),
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      Icon(
                                        Icons.north_east_rounded,
                                        size: 13.0,
                                        color: canJumpToLastMarked
                                            ? theme.textPrimary
                                            : theme.textSecondary,
                                      ),
                                      const SizedBox(width: 2.5),
                                      Text(
                                        compactLabel ? '上次' : '跳至上次标记',
                                        maxLines: 1,
                                        softWrap: false,
                                        style: ThemeTypography.metaStyle(
                                          color: canJumpToLastMarked
                                              ? theme.textPrimary
                                              : theme.textSecondary,
                                          fontSize: 11.4,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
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
      ),
    );

    return RepaintBoundary(
      key: const Key('morandi_highlight_palette_bar'),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: pointUpward
              ? <Widget>[arrow, capsule]
              : <Widget>[capsule, arrow],
        ),
      ),
    );
  }
}

class _ClearHighlightDot extends StatelessWidget {
  const _ClearHighlightDot({
    required this.theme,
    required this.selected,
    required this.reduceMotion,
    required this.hitWidth,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final bool selected;
  final bool reduceMotion;
  final double hitWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color ringColor = theme.isLight
        ? theme.textPrimary.withValues(alpha: 0.65)
        : const Color(0xE6F5EFE8);
    final Color paperFill = theme.isLight
        ? const Color(0xFFFAF6EE)
        : const Color(0xFFEEE7DC);
    // 实色斜线确保在暖纸底上非文本对比度 >= 5.5:1（远超 WCAG 1.4.11 3.0:1 下限）
    final Color slashColor = theme.isLight
        ? const Color(0xFF6B635C)
        : const Color(0xFF574F49);

    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '清除高亮',
      child: Tooltip(
        message: '清除高亮',
        child: GestureDetector(
          key: const Key('morandi_highlight_clear_btn'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: hitWidth,
            height: 44.0,
            child: Center(
              child: AnimatedScale(
                scale: selected ? 1.06 : 1.0,
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                curve: Curves.easeOutCubic,
                child: Container(
                  width: 24.0,
                  height: 24.0,
                  padding: const EdgeInsets.all(2.0),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? ringColor : Colors.transparent,
                      width: 1.4,
                    ),
                  ),
                  child: CustomPaint(
                    painter: _ClearDotPainter(
                      fillColor: paperFill,
                      outlineColor: theme.cardBorderColor,
                      slashColor: slashColor,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ClearDotPainter extends CustomPainter {
  const _ClearDotPainter({
    required this.fillColor,
    required this.outlineColor,
    required this.slashColor,
  });

  final Color fillColor;
  final Color outlineColor;
  final Color slashColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = math.min(size.width, size.height) * 0.5;
    canvas.drawCircle(center, radius, Paint()..color = fillColor);
    canvas.drawCircle(
      center,
      radius - 0.4,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..color = outlineColor,
    );
    final offset = radius * 0.44;
    canvas.drawLine(
      Offset(center.dx - offset, center.dy + offset),
      Offset(center.dx + offset, center.dy - offset),
      Paint()
        ..strokeWidth = 1.15
        ..strokeCap = StrokeCap.round
        ..color = slashColor,
    );
  }

  @override
  bool shouldRepaint(covariant _ClearDotPainter oldDelegate) {
    return oldDelegate.fillColor != fillColor ||
        oldDelegate.outlineColor != outlineColor ||
        oldDelegate.slashColor != slashColor;
  }
}

class _MorandiColorDot extends StatelessWidget {
  const _MorandiColorDot({
    required this.color,
    required this.theme,
    required this.selected,
    required this.reduceMotion,
    required this.hitWidth,
    required this.onTap,
  });

  final MorandiHighlightColor color;
  final AdaptivePhotoTheme theme;
  final bool selected;
  final bool reduceMotion;
  final double hitWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color outerRing = theme.isLight
        ? theme.textPrimary.withValues(alpha: 0.78)
        : const Color(0xF2F7F1E8);

    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '莫兰迪色板 · ${color.label}',
      child: Tooltip(
        message: color.label,
        child: GestureDetector(
          key: Key('morandi_highlight_color_${color.id}'),
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: SizedBox(
            width: hitWidth,
            height: 44.0,
            child: Center(
              child: AnimatedScale(
                scale: selected ? 1.12 : 1.0,
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 160),
                curve: Curves.easeOutCubic,
                child: Container(
                  width: 24.0,
                  height: 24.0,
                  padding: const EdgeInsets.all(2.0),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: selected ? outerRing : Colors.transparent,
                      width: 1.5,
                    ),
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color.swatchColor,
                      border: Border.all(
                        color: selected
                            ? theme.glassFillElevated.withValues(alpha: 0.9)
                            : Colors.white.withValues(
                                alpha: theme.isLight ? 0.35 : 0.14,
                              ),
                        width: selected ? 1.1 : 0.6,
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
  }
}

/// 调色胶囊小尖角绘制器（贴合胶囊边缘无缝衔接，支持朝下与智能翻转朝上）。
class _PaletteNotchArrowPainter extends CustomPainter {
  const _PaletteNotchArrowPainter({
    required this.fillColor,
    required this.borderColor,
    required this.strokeWidth,
    required this.arrowCenterX,
    required this.pointUpward,
  });

  final Color fillColor;
  final Color borderColor;
  final double strokeWidth;
  final double arrowCenterX;
  final bool pointUpward;

  @override
  void paint(Canvas canvas, Size size) {
    final double cx = arrowCenterX
        .clamp(16.0, math.max(16.0, size.width - 16.0))
        .toDouble();
    const double halfBase = 6.5;
    final path = Path();
    if (pointUpward) {
      path.moveTo(cx - halfBase, size.height + 0.8);
      path.lineTo(cx, 0.8);
      path.lineTo(cx + halfBase, size.height + 0.8);
    } else {
      path.moveTo(cx - halfBase, -0.8);
      path.lineTo(cx, size.height - 0.8);
      path.lineTo(cx + halfBase, -0.8);
    }
    path.close();

    canvas.drawPath(path, Paint()..color = fillColor);

    final edgePath = Path();
    if (pointUpward) {
      edgePath.moveTo(cx - halfBase, size.height);
      edgePath.lineTo(cx, 0.8);
      edgePath.lineTo(cx + halfBase, size.height);
    } else {
      edgePath.moveTo(cx - halfBase, 0.0);
      edgePath.lineTo(cx, size.height - 0.8);
      edgePath.lineTo(cx + halfBase, 0.0);
    }
    canvas.drawPath(
      edgePath,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeJoin = StrokeJoin.round
        ..color = borderColor,
    );
  }

  @override
  bool shouldRepaint(covariant _PaletteNotchArrowPainter oldDelegate) {
    return oldDelegate.fillColor != fillColor ||
        oldDelegate.borderColor != borderColor ||
        oldDelegate.strokeWidth != strokeWidth ||
        oldDelegate.arrowCenterX != arrowCenterX ||
        oldDelegate.pointUpward != pointUpward;
  }
}
