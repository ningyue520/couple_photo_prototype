import 'dart:math' as math;
import 'dart:ui';

import 'package:material_ui/material_ui.dart';

import '../../theme/theme_typography.dart';
import '../../widgets/spring_pressable.dart';
import 'clock_album_models.dart';

/// 控台相册来源浮层单条可选项（附实时照片数量）。
@immutable
class ClockPhotoSourceOption {
  const ClockPhotoSourceOption({
    required this.source,
    required this.photoCount,
  });

  final ClockPhotoSource source;
  final int photoCount;
}

/// V11.8 平板横屏全屏电子时钟相册 · 轻触唤出极简中文控台。
///
/// 布局严格对齐实机视觉稿 `mockup_clock_v2_6_switcher_dock.png`：
/// - 顶栏左：深色磨砂玻璃状态胶囊（窄屏 `< 440dp` 缩短防截断，高度 `>= 44dp`，吸收误触不穿透）；
/// - 顶栏右：深色磨砂玻璃退出胶囊 `✕ 退出桌面时钟`（居右对齐，热区 `>= 44dp`）；
/// - 底部悬浮大圆角磨砂玻璃控台卡（`maxWidth: 880dp`，按压与横向滚动保活 3.5s 计时器）：
///   - 上排「表盘款式」：5 枚中文款式胶囊（视觉 38dp + 透明 44dp 触控热区）；
///   - `0.6px` 细分隔线；
///   - 下排「快捷设置」：左/右切图微钮（热区 `>= 44dp`）+ 5 枚大白话开关胶囊（透明 44dp 热区）；
///   - 底部暗玻璃轻提示胶囊（矮横屏展开来源浮层时临时隐藏防撞顶栏）；
/// - 点击「相册」胶囊展开来源选择浮层（支持受控 `sourcePickerOpen` 联动 `PopScope` 三段返回闭环）；
/// - 控台完全隐退（动画值 0.0）时彻底卸载 `BackdropFilter` 子树；顶栏两胶囊共享独立持久
///   `_topBarBackdropKey`，底栏主卡与来源选择浮层使用独立 `BackdropFilter` 防层间重叠串影。
class ClockControlDock extends StatefulWidget {
  const ClockControlDock({
    super.key,
    required this.visible,
    required this.activeStyle,
    required this.currentSource,
    required this.sourceOptions,
    required this.slideInterval,
    required this.showSeconds,
    required this.avoidFaceEnabled,
    required this.ambientSoundEnabled,
    required this.canSwitchPhoto,
    required this.reduceMotion,
    required this.onExitTap,
    required this.onSelectStyle,
    required this.onSelectPhotoSource,
    required this.onCycleSlideInterval,
    required this.onToggleShowSeconds,
    required this.onToggleAvoidFace,
    required this.onToggleAmbientSound,
    required this.onPrevPhotoTap,
    required this.onNextPhotoTap,
    this.onUserInteraction,
    this.onOverlayOpenChanged,
    this.sourcePickerOpen,
    this.onSourcePickerOpenChanged,
    this.onUserInteractionHoldChanged,
    this.palette,
    this.isCouplePaired = false,
    this.anniversaryEnabled = false,
    this.chargingAutoEnabled = false,
    this.onToggleAnniversary,
    this.onToggleChargingAuto,
  });

  final bool visible;
  final ClockFaceStyle activeStyle;
  final ClockPhotoSource currentSource;
  final List<ClockPhotoSourceOption> sourceOptions;
  final ClockSlideInterval slideInterval;
  final bool showSeconds;
  final bool avoidFaceEnabled;
  final bool ambientSoundEnabled;
  final bool canSwitchPhoto;
  final bool reduceMotion;

  final VoidCallback onExitTap;
  final ValueChanged<ClockFaceStyle> onSelectStyle;
  final ValueChanged<ClockPhotoSource> onSelectPhotoSource;
  final VoidCallback onCycleSlideInterval;
  final VoidCallback onToggleShowSeconds;
  final VoidCallback onToggleAvoidFace;
  final VoidCallback onToggleAmbientSound;
  final VoidCallback onPrevPhotoTap;
  final VoidCallback onNextPhotoTap;
  final VoidCallback? onUserInteraction;
  final ValueChanged<bool>? onOverlayOpenChanged;

  /// 可选受控来源浮层开关；未传入时优雅退回组件内部状态，保证独立单测零破坏。
  final bool? sourcePickerOpen;
  final ValueChanged<bool>? onSourcePickerOpenChanged;

  /// 用户按住控台卡片或横向滚动开关栏期间保活自动隐匿计时器（`true` 暂停、`false` 恢复）。
  final ValueChanged<bool>? onUserInteractionHoldChanged;

  /// 与整站 6 套主题联动派生的深色暗幕色板；缺省时回落 [ClockThemePalette.warmDefault]。
  final ClockThemePalette? palette;

  /// 是否处于已配对双人态（向后兼容默认 `false`）。
  final bool isCouplePaired;
  final bool anniversaryEnabled;
  final bool chargingAutoEnabled;
  final VoidCallback? onToggleAnniversary;
  final VoidCallback? onToggleChargingAuto;

  @override
  State<ClockControlDock> createState() => _ClockControlDockState();
}

class _ClockControlDockState extends State<ClockControlDock>
    with SingleTickerProviderStateMixin {
  static final ImageFilter _pillBlurFilter = ImageFilter.blur(
    sigmaX: 18,
    sigmaY: 18,
  );
  static final ImageFilter _cardBlurFilter = ImageFilter.blur(
    sigmaX: 22,
    sigmaY: 22,
  );
  static const Color _syncGreenDot = Color(0xFF7BE0A8);

  final BackdropKey _topBarBackdropKey = BackdropKey();

  late final AnimationController _visibilityCtrl;
  late final Animation<double> _fadeAnim;
  late final Animation<Offset> _topSlideAnim;
  late final Animation<Offset> _bottomSlideAnim;

  bool _internalSourcePickerOpen = false;
  int _activePointers = 0;
  bool _isScrolling = false;
  bool _lastReportedHold = false;

  bool get _effectiveSourcePickerOpen =>
      widget.sourcePickerOpen ?? _internalSourcePickerOpen;

  ClockThemePalette get _palette =>
      widget.palette ?? ClockThemePalette.warmDefault;

  Color get _pillDarkFill => Color.lerp(
    _palette.glassFillTop,
    _palette.glassFillBottom,
    0.5,
  )!.withValues(alpha: 0.72);

  Color get _chipIdleFill => Color.lerp(
    _palette.glassFillTop,
    _palette.textPrimary,
    0.08,
  )!.withValues(alpha: 0.42);

  Color get _chipSelectedLightFill =>
      _palette.textPrimary.withValues(alpha: 0.97);

  Color get _chipSelectedDarkText => _palette.scrimInk.withValues(alpha: 0.96);

  Color get _labelTextColor => _palette.textSecondary.withValues(alpha: 0.78);

  Color get _dividerColor => _palette.glassBorder.withValues(alpha: 0.82);

  Duration get _animDuration => widget.reduceMotion
      ? const Duration(milliseconds: 120)
      : const Duration(milliseconds: 240);

  @override
  void initState() {
    super.initState();
    _visibilityCtrl = AnimationController(
      vsync: this,
      duration: _animDuration,
      value: widget.visible ? 1.0 : 0.0,
    )..addStatusListener(_handleVisibilityStatusChanged);

    final CurvedAnimation curved = CurvedAnimation(
      parent: _visibilityCtrl,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _fadeAnim = curved;
    _topSlideAnim = Tween<Offset>(
      begin: const Offset(0.0, -0.18),
      end: Offset.zero,
    ).animate(curved);
    _bottomSlideAnim = Tween<Offset>(
      begin: const Offset(0.0, 0.14),
      end: Offset.zero,
    ).animate(curved);
  }

  @override
  void didUpdateWidget(covariant ClockControlDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reduceMotion != widget.reduceMotion) {
      _visibilityCtrl.duration = _animDuration;
    }
    if (oldWidget.sourcePickerOpen != null && widget.sourcePickerOpen == null) {
      _internalSourcePickerOpen = oldWidget.sourcePickerOpen!;
    }
    if (oldWidget.visible != widget.visible) {
      if (widget.visible) {
        _visibilityCtrl.forward();
      } else {
        if (_internalSourcePickerOpen) {
          _internalSourcePickerOpen = false;
        }
        _activePointers = 0;
        _isScrolling = false;
        if (_lastReportedHold) {
          _lastReportedHold = false;
          widget.onUserInteractionHoldChanged?.call(false);
        }
        _visibilityCtrl.reverse();
      }
    }
  }

  @override
  void dispose() {
    _visibilityCtrl
      ..removeStatusListener(_handleVisibilityStatusChanged)
      ..dispose();
    super.dispose();
  }

  void _handleVisibilityStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && mounted) {
      // 完全隐退后重建以卸载全部 BackdropFilter 子树，释放合成带宽。
      setState(() {});
    }
  }

  void _notifyInteraction() {
    widget.onUserInteraction?.call();
  }

  void _updateInteractionHold() {
    final bool holding = _activePointers > 0 || _isScrolling;
    if (holding == _lastReportedHold) return;
    _lastReportedHold = holding;
    widget.onUserInteractionHoldChanged?.call(holding);
  }

  void _handlePointerDown(PointerDownEvent _) {
    _activePointers++;
    _updateInteractionHold();
  }

  void _handlePointerEnd() {
    if (_activePointers > 0) {
      _activePointers--;
    }
    _updateInteractionHold();
  }

  bool _handleDockScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification) {
      if (!_isScrolling) {
        _isScrolling = true;
        _updateInteractionHold();
      }
    } else if (notification is ScrollEndNotification) {
      if (_isScrolling) {
        _isScrolling = false;
        _updateInteractionHold();
      }
      _notifyInteraction();
    }
    return false;
  }

  void _setSourcePickerOpen(bool open) {
    if (_effectiveSourcePickerOpen == open) return;
    if (widget.sourcePickerOpen == null) {
      setState(() => _internalSourcePickerOpen = open);
    }
    final ValueChanged<bool>? onPickerChanged =
        widget.onSourcePickerOpenChanged;
    if (onPickerChanged != null) {
      onPickerChanged(open);
    } else {
      widget.onOverlayOpenChanged?.call(open);
    }
    if (!open) {
      _notifyInteraction();
    }
  }

  void _dismissSourcePickerAndInteract() {
    if (_effectiveSourcePickerOpen) {
      _setSourcePickerOpen(false);
    } else {
      _notifyInteraction();
    }
  }

  void _toggleSourcePicker() {
    _setSourcePickerOpen(!_effectiveSourcePickerOpen);
  }

  void _handleSelectSource(ClockPhotoSource source) {
    widget.onSelectPhotoSource(source);
    _setSourcePickerOpen(false);
  }

  String _sourceOptionKey(ClockPhotoSource source) {
    if (source.isAll) return 'clock_source_option_all';
    if (source.isFavorites) return 'clock_source_option_favorites';
    return 'clock_source_option_${source.filterId ?? 'custom'}';
  }

  int? _currentSourcePhotoCount() {
    for (final ClockPhotoSourceOption option in widget.sourceOptions) {
      if (option.source.filterId == widget.currentSource.filterId) {
        return option.photoCount;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    // 控台完全隐退且退场动画结束时，彻底卸载活跃 BackdropFilter 子树。
    if (!widget.visible && _visibilityCtrl.isDismissed) {
      return const SizedBox.shrink();
    }

    final Size screenSize = MediaQuery.sizeOf(context);
    final EdgeInsets viewPadding = MediaQuery.paddingOf(context);
    final bool isNarrowWidth = screenSize.width < 440.0;
    final bool isCompactWidth = screenSize.width < 920.0;
    final bool isCompactHeight = screenSize.height < 560.0;
    final double horizontalInset = isCompactWidth ? 16.0 : 28.0;
    final double topInset = isCompactHeight ? 14.0 : 22.0;
    final double bottomInset = isCompactHeight ? 12.0 : 20.0;
    final bool sourcePickerOpen = _effectiveSourcePickerOpen;
    final bool hideBottomHint = screenSize.height < 460.0 && sourcePickerOpen;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          if (widget.visible && sourcePickerOpen)
            Positioned.fill(
              child: Semantics(
                button: true,
                excludeSemantics: true,
                label: '关闭照片来源列表',
                child: GestureDetector(
                  key: const Key('clock_source_picker_backdrop'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _setSourcePickerOpen(false),
                  child: const ColoredBox(color: Color(0x28000000)),
                ),
              ),
            ),

          // 顶栏状态胶囊 + 退出桌面时钟按钮（严格等高 >= 44dp，左右两端对齐）
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: IgnorePointer(
              ignoring: !widget.visible,
              child: FadeTransition(
                opacity: _fadeAnim,
                child: SlideTransition(
                  position: _topSlideAnim,
                  child: SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalInset,
                        topInset,
                        horizontalInset,
                        0,
                      ),
                      child: BackdropGroup(
                        backdropKey: _topBarBackdropKey,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: <Widget>[
                            Flexible(
                              child: _buildStatusPill(
                                isNarrowWidth: isNarrowWidth,
                              ),
                            ),
                            const SizedBox(width: 12),
                            _buildExitButton(),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),

          // 底部悬浮控台大卡 + 可选相册来源浮层 + 轻提示
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: IgnorePointer(
              ignoring: !widget.visible,
              child: FadeTransition(
                opacity: _fadeAnim,
                child: SlideTransition(
                  position: _bottomSlideAnim,
                  child: SafeArea(
                    top: false,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        horizontalInset,
                        0,
                        horizontalInset,
                        bottomInset,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 880),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              if (sourcePickerOpen) ...<Widget>[
                                Align(
                                  alignment: Alignment.centerLeft,
                                  child: _buildSourcePickerOverlay(
                                    screenSize: screenSize,
                                    viewPadding: viewPadding,
                                    topInset: topInset,
                                    bottomInset: bottomInset,
                                    isCompactHeight: isCompactHeight,
                                    hideBottomHint: hideBottomHint,
                                  ),
                                ),
                                const SizedBox(height: 10),
                              ],
                              _buildDockCard(
                                isCompactWidth: isCompactWidth,
                                isCompactHeight: isCompactHeight,
                              ),
                              if (!hideBottomHint) ...<Widget>[
                                SizedBox(height: isCompactHeight ? 6 : 10),
                                _buildBottomHint(),
                              ],
                            ],
                          ),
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
  }

  Widget _buildStatusPill({required bool isNarrowWidth}) {
    final ClockThemePalette palette = _palette;
    final String statusText = isNarrowWidth
        ? '已校时 · 常亮中'
        : '已实时同步系统时间 · 防息屏常亮中';

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: _dismissSourcePickerAndInteract,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter.grouped(
          filter: _pillBlurFilter,
          child: Container(
            key: const Key('clock_status_pill'),
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: _pillDarkFill,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: palette.glassBorder, width: 0.8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 7,
                  height: 7,
                  decoration: const BoxDecoration(
                    color: _syncGreenDot,
                    shape: BoxShape.circle,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Color(0x997BE0A8),
                        blurRadius: 7,
                        spreadRadius: 0.6,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 9),
                Flexible(
                  child: Text(
                    statusText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: palette.textPrimary,
                      fontSize: 12.5,
                      letterSpacing: 0.25,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExitButton() {
    final ClockThemePalette palette = _palette;

    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '退出桌面时钟',
      child: SpringPressable(
        key: const Key('clock_exit_btn'),
        borderRadius: 999,
        hapticCue: 'light_tap',
        onTap: () {
          if (_effectiveSourcePickerOpen) {
            _setSourcePickerOpen(false);
          }
          widget.onExitTap();
        },
        child: ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: BackdropFilter.grouped(
            filter: _pillBlurFilter,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: _pillDarkFill,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: palette.glassBorder, width: 0.8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: palette.textPrimary,
                  ),
                  const SizedBox(width: 7),
                  Text(
                    '退出桌面时钟',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: palette.textPrimary,
                      fontSize: 13.0,
                      letterSpacing: 0.2,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDockCard({
    required bool isCompactWidth,
    required bool isCompactHeight,
  }) {
    final ClockThemePalette palette = _palette;
    final double verticalPad = isCompactHeight ? 9.0 : 12.0;
    final double horizontalPad = isCompactWidth ? 14.0 : 20.0;
    final double dividerGap = isCompactHeight ? 7.0 : 10.0;
    // 紧凑宽下保持 >= 68dp，避免 @1.15x 字体缩放时「表盘款式」「快捷设置」被截断省略。
    final double rowLabelWidth = isCompactWidth ? 68.0 : 70.0;

    return Listener(
      onPointerDown: _handlePointerDown,
      onPointerUp: (_) => _handlePointerEnd(),
      onPointerCancel: (_) => _handlePointerEnd(),
      child: GestureDetector(
        key: const Key('clock_dock_card'),
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onTap: _dismissSourcePickerAndInteract,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(26),
            boxShadow: const <BoxShadow>[
              BoxShadow(
                color: Color(0x52000000),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(26),
            child: BackdropFilter(
              filter: _cardBlurFilter,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: horizontalPad,
                  vertical: verticalPad,
                ),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      palette.glassFillTop,
                      palette.glassFillBottom,
                    ],
                  ),
                  borderRadius: BorderRadius.circular(26),
                  border: Border.all(color: palette.glassBorder, width: 0.8),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _buildFaceStyleRow(
                      labelWidth: rowLabelWidth,
                      isCompact: isCompactWidth,
                    ),
                    Padding(
                      padding: EdgeInsets.symmetric(vertical: dividerGap),
                      child: DecoratedBox(
                        decoration: BoxDecoration(color: _dividerColor),
                        child: const SizedBox(
                          height: 0.6,
                          width: double.infinity,
                        ),
                      ),
                    ),
                    _buildQuickSettingsRow(
                      labelWidth: rowLabelWidth,
                      isCompact: isCompactWidth,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFaceStyleRow({
    required double labelWidth,
    required bool isCompact,
  }) {
    final double chipGap = isCompact ? 8.0 : 12.0;

    return Row(
      children: <Widget>[
        SizedBox(
          width: labelWidth,
          child: Text(
            '表盘款式',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: _labelTextColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        SizedBox(width: isCompact ? 8 : 12),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final bool canSpreadEvenly = constraints.maxWidth >= 560.0;
              if (canSpreadEvenly) {
                return Row(
                  children: <Widget>[
                    for (
                      int i = 0;
                      i < ClockFaceStyle.values.length;
                      i++
                    ) ...<Widget>[
                      if (i > 0) SizedBox(width: chipGap),
                      Expanded(
                        child: _buildFaceStyleChip(
                          ClockFaceStyle.values[i],
                          compact: false,
                        ),
                      ),
                    ],
                  ],
                );
              }
              return NotificationListener<ScrollNotification>(
                onNotification: _handleDockScrollNotification,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        for (
                          int i = 0;
                          i < ClockFaceStyle.values.length;
                          i++
                        ) ...<Widget>[
                          if (i > 0) SizedBox(width: chipGap),
                          _buildFaceStyleChip(
                            ClockFaceStyle.values[i],
                            compact: true,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildFaceStyleChip(ClockFaceStyle style, {required bool compact}) {
    final ClockThemePalette palette = _palette;
    final bool selected = widget.activeStyle == style;
    final Widget visualChip = AnimatedContainer(
      duration: widget.reduceMotion
          ? const Duration(milliseconds: 100)
          : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      width: compact ? null : double.infinity,
      constraints: BoxConstraints(minHeight: 38, minWidth: compact ? 88 : 0),
      padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 12, vertical: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected ? _chipSelectedLightFill : _chipIdleFill,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: selected ? _chipSelectedLightFill : palette.glassBorder,
          width: 0.75,
        ),
        boxShadow: selected
            ? <BoxShadow>[
                BoxShadow(
                  color: palette.textPrimary.withValues(alpha: 0.22),
                  blurRadius: 12,
                  offset: const Offset(0, 2),
                ),
              ]
            : null,
      ),
      child: Text(
        style.displayName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ThemeTypography.editorialCaptionStyle(
          color: selected ? _chipSelectedDarkText : palette.textSecondary,
          fontSize: 13.0,
          letterSpacing: 0.2,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        ),
      ),
    );

    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '表盘款式 ${style.displayName}',
      child: SpringPressable(
        key: Key('clock_face_chip_${style.storageValue}'),
        borderRadius: 999,
        hapticCue: 'glass_switch',
        onTap: () {
          _dismissSourcePickerAndInteract();
          widget.onSelectStyle(style);
        },
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(widthFactor: compact ? 1.0 : null, child: visualChip),
        ),
      ),
    );
  }

  Widget _buildQuickSettingsRow({
    required double labelWidth,
    required bool isCompact,
  }) {
    final double gap = isCompact ? 8.0 : 10.0;
    final bool intervalEnabled = widget.canSwitchPhoto;
    final int? currentCount = _currentSourcePhotoCount();
    final bool hasZeroPhotos = !intervalEnabled && (currentCount ?? 1) <= 0;
    final String intervalText = intervalEnabled
        ? '轮播: ${widget.slideInterval.displayName}'
        : (hasZeroPhotos ? '轮播: 无照片' : '轮播: 仅1张');
    final String intervalSemanticLabel = intervalEnabled
        ? '轮播间隔 ${widget.slideInterval.displayName}'
        : (hasZeroPhotos ? '轮播间隔 无照片，已禁用' : '轮播间隔 仅1张照片，已禁用');

    return Row(
      children: <Widget>[
        SizedBox(
          width: labelWidth,
          child: Text(
            '快捷设置',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: _labelTextColor,
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        SizedBox(width: isCompact ? 8 : 12),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              return NotificationListener<ScrollNotification>(
                onNotification: _handleDockScrollNotification,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minWidth: constraints.maxWidth),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _buildPhotoStepButton(
                              key: const Key('clock_prev_photo_btn'),
                              icon: Icons.chevron_left_rounded,
                              label: '上一张照片',
                              enabled: widget.canSwitchPhoto,
                              onTap: () {
                                _dismissSourcePickerAndInteract();
                                widget.onPrevPhotoTap();
                              },
                            ),
                            _buildPhotoStepButton(
                              key: const Key('clock_next_photo_btn'),
                              icon: Icons.chevron_right_rounded,
                              label: '下一张照片',
                              enabled: widget.canSwitchPhoto,
                              onTap: () {
                                _dismissSourcePickerAndInteract();
                                widget.onNextPhotoTap();
                              },
                            ),
                          ],
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_source_chip'),
                          text: '相册: ${widget.currentSource.label}',
                          semanticLabel: '相册来源 ${widget.currentSource.label}',
                          highlighted:
                              _effectiveSourcePickerOpen ||
                              !widget.currentSource.isAll,
                          maxWidth: 168,
                          onTap: _toggleSourcePicker,
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_interval_chip'),
                          text: intervalText,
                          semanticLabel: intervalSemanticLabel,
                          highlighted: false,
                          enabled: intervalEnabled,
                          onTap: () {
                            _dismissSourcePickerAndInteract();
                            widget.onCycleSlideInterval();
                          },
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_seconds_chip'),
                          text: '显示秒数: ${widget.showSeconds ? '开' : '关'}',
                          semanticLabel:
                              '显示秒数 ${widget.showSeconds ? '开' : '关'}',
                          highlighted: widget.showSeconds,
                          onTap: () {
                            _dismissSourcePickerAndInteract();
                            widget.onToggleShowSeconds();
                          },
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_avoid_face_chip'),
                          text: '自动避脸: ${widget.avoidFaceEnabled ? '开' : '居中'}',
                          semanticLabel:
                              '自动避脸 ${widget.avoidFaceEnabled ? '开' : '居中'}',
                          highlighted: widget.avoidFaceEnabled,
                          onTap: () {
                            _dismissSourcePickerAndInteract();
                            widget.onToggleAvoidFace();
                          },
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_ambient_chip'),
                          text:
                              '海浪声: ${widget.ambientSoundEnabled ? '开' : '关'}',
                          semanticLabel:
                              '海浪声 ${widget.ambientSoundEnabled ? '开' : '关'}',
                          highlighted: widget.ambientSoundEnabled,
                          onTap: () {
                            _dismissSourcePickerAndInteract();
                            widget.onToggleAmbientSound();
                          },
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_anniversary_chip'),
                          text:
                              '纪念副标: ${widget.anniversaryEnabled ? '开' : '关'}',
                          semanticLabel:
                              '纪念日副标 ${widget.anniversaryEnabled ? '开' : '关'}',
                          highlighted: widget.anniversaryEnabled,
                          enabled: widget.onToggleAnniversary != null,
                          onTap: () {
                            _dismissSourcePickerAndInteract();
                            widget.onToggleAnniversary?.call();
                          },
                        ),
                        SizedBox(width: gap),
                        _buildQuickToggleChip(
                          key: const Key('clock_charging_auto_chip'),
                          text:
                              '充电自动进入: ${widget.chargingAutoEnabled ? '开' : '关'}',
                          semanticLabel:
                              '充电自动进入时钟 ${widget.chargingAutoEnabled ? '开' : '关'}',
                          highlighted: widget.chargingAutoEnabled,
                          enabled: widget.onToggleChargingAuto != null,
                          onTap: () {
                            _dismissSourcePickerAndInteract();
                            widget.onToggleChargingAuto?.call();
                          },
                        ),
                        SizedBox(width: gap),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPhotoStepButton({
    required Key key,
    required IconData icon,
    required String label,
    required bool enabled,
    required VoidCallback onTap,
  }) {
    final ClockThemePalette palette = _palette;
    final Color fillColor = enabled
        ? _chipIdleFill
        : _chipIdleFill.withValues(alpha: 0.20);
    final Color borderColor = enabled
        ? palette.glassBorder
        : palette.glassBorder.withValues(alpha: 0.14);
    final Color iconColor = enabled
        ? palette.textPrimary
        : palette.textPrimary.withValues(alpha: 0.36);

    return Semantics(
      button: true,
      enabled: enabled,
      excludeSemantics: true,
      label: label,
      child: SpringPressable(
        key: key,
        borderRadius: 999,
        hapticCue: 'light_tap',
        onTap: enabled ? onTap : null,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: 36,
              height: 36,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: fillColor,
                shape: BoxShape.circle,
                border: Border.all(color: borderColor, width: 0.75),
              ),
              child: Icon(icon, size: 20, color: iconColor),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildQuickToggleChip({
    required Key key,
    required String text,
    required String semanticLabel,
    required bool highlighted,
    required VoidCallback onTap,
    bool enabled = true,
    double? maxWidth,
  }) {
    final ClockThemePalette palette = _palette;
    final bool showHighlighted = highlighted && enabled;
    final Color fillColor = !enabled
        ? _chipIdleFill.withValues(alpha: 0.22)
        : (showHighlighted ? palette.chipActiveFill : _chipIdleFill);
    final Color borderColor = !enabled
        ? palette.glassBorder.withValues(alpha: 0.14)
        : (showHighlighted ? palette.chipActiveBorder : palette.glassBorder);
    final Color textColor = !enabled
        ? palette.textSecondary.withValues(alpha: 0.44)
        : (showHighlighted ? palette.textPrimary : palette.textSecondary);

    return Semantics(
      button: true,
      enabled: enabled,
      selected: showHighlighted,
      excludeSemantics: true,
      label: semanticLabel,
      child: SpringPressable(
        key: key,
        borderRadius: 999,
        hapticCue: 'light_tap',
        onTap: enabled ? onTap : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Center(
            widthFactor: 1.0,
            child: AnimatedContainer(
              duration: widget.reduceMotion
                  ? const Duration(milliseconds: 100)
                  : const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              constraints: BoxConstraints(
                minHeight: 38,
                maxWidth: maxWidth ?? double.infinity,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: fillColor,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: borderColor, width: 0.8),
              ),
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: textColor,
                  fontSize: 12.6,
                  letterSpacing: 0.15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSourcePickerOverlay({
    required Size screenSize,
    required EdgeInsets viewPadding,
    required double topInset,
    required double bottomInset,
    required bool isCompactHeight,
    required bool hideBottomHint,
  }) {
    final ClockThemePalette palette = _palette;
    final double topBarReserve = topInset + 48.0;
    final double dockCardReserve = isCompactHeight ? 136.0 : 148.0;
    final double hintReserve = hideBottomHint
        ? 0.0
        : (isCompactHeight ? 36.0 : 40.0);
    final double bottomDockReserve =
        bottomInset + dockCardReserve + hintReserve + 12.0;
    final double availableHeight =
        screenSize.height -
        viewPadding.vertical -
        topBarReserve -
        bottomDockReserve;
    final double maxHeight = availableHeight.clamp(112.0, 280.0);
    final double maxWidth = math.min(340.0, screenSize.width - 32.0);

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerUp: (_) => _handlePointerEnd(),
      onPointerCancel: (_) => _handlePointerEnd(),
      child: Container(
        key: const Key('clock_source_picker_sheet'),
        width: maxWidth,
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(22),
          boxShadow: const <BoxShadow>[
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 24,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: BackdropFilter(
            filter: _cardBlurFilter,
            child: Container(
              decoration: BoxDecoration(
                color: palette.glassFillBottom.withValues(alpha: 0.88),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: palette.glassBorder, width: 0.8),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            '选择照片来源',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: palette.textPrimary,
                              fontSize: 14.0,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        Semantics(
                          button: true,
                          excludeSemantics: true,
                          label: '关闭照片来源列表',
                          child: SpringPressable(
                            key: const Key('clock_source_picker_close_btn'),
                            borderRadius: 999,
                            onTap: () => _setSourcePickerOpen(false),
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 17,
                                  color: _labelTextColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  DecoratedBox(
                    decoration: BoxDecoration(color: _dividerColor),
                    child: const SizedBox(height: 0.6, width: double.infinity),
                  ),
                  Flexible(
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _handleDockScrollNotification,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 8,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            for (final option in widget.sourceOptions)
                              _buildSourceOptionTile(option),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSourceOptionTile(ClockPhotoSourceOption option) {
    final ClockThemePalette palette = _palette;
    final bool selected =
        option.source.filterId == widget.currentSource.filterId;
    final bool disabled = !option.source.isAll && option.photoCount <= 0;
    final IconData icon = option.source.isAll
        ? Icons.photo_library_outlined
        : (option.source.isFavorites
              ? Icons.favorite_outline_rounded
              : Icons.collections_outlined);
    final String? emptySubtitle = disabled
        ? (option.source.isFavorites ? '先给喜欢的照片点亮心动' : '相册内暂无照片')
        : null;
    final Color primaryInk = disabled
        ? palette.textSecondary.withValues(alpha: 0.46)
        : (selected ? palette.textPrimary : palette.textSecondary);
    final Color secondaryInk = disabled
        ? _labelTextColor.withValues(alpha: 0.46)
        : _labelTextColor;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Semantics(
        button: true,
        enabled: !disabled,
        selected: selected,
        excludeSemantics: true,
        label: disabled
            ? '${option.source.label}，${emptySubtitle ?? '暂无照片'}'
            : '${option.source.label}，${option.photoCount} 张照片',
        child: SpringPressable(
          key: Key(_sourceOptionKey(option.source)),
          borderRadius: 14,
          hapticCue: 'light_tap',
          onTap: disabled ? null : () => _handleSelectSource(option.source),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: selected ? palette.chipActiveFill : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? palette.chipActiveBorder : Colors.transparent,
                width: 0.75,
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  icon,
                  size: 17,
                  color: disabled
                      ? secondaryInk
                      : (selected ? palette.textPrimary : _labelTextColor),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        option.source.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: primaryInk,
                          fontSize: 13.5,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                        ),
                      ),
                      if (emptySubtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            emptySubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: secondaryInk,
                              fontSize: 11.0,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${option.photoCount} 张',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: secondaryInk,
                    fontSize: 11.8,
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 18,
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 16,
                          color: palette.accentInk,
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomHint() {
    final ClockThemePalette palette = _palette;

    return Center(
      child: DecoratedBox(
        key: const Key('clock_bottom_hint_pill'),
        decoration: BoxDecoration(
          color: palette.scrimInk.withValues(alpha: 0.56),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: palette.glassBorder.withValues(alpha: 0.55),
            width: 0.6,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Text(
            '3.5 秒无操作自动隐退 · 左右轻滑切表盘 · 双击左右边缘切图',
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: palette.textPrimary.withValues(alpha: 0.92),
              fontSize: 11.5,
              letterSpacing: 0.25,
            ),
          ),
        ),
      ),
    );
  }
}
