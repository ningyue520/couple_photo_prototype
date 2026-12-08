import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'optical_surface_card.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';

/// V11.2 首页快捷「纯色主题与昼夜随光」实景微缩浮卡抽屉：
/// - 平板端呈现贴底宽幅轻悬浮岛（`maxWidth: 780dp`，极通透遮罩露出上方 65%+ 真实画廊桌面，
///   6 张主题卡一屏全展零横滑，外框/圆角/边框全随 `AnimatedBuilder(animation: libraryStore)` 实时变色）；
/// - 手机端呈现紧凑底部浮卡，在 320×568 @1.5x 极端小屏与 844×390 横屏下均零溢出。
Future<void> showThemePaletteSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  ValueChanged<GalleryThemeId>? onThemeSelected,
}) {
  V3HapticsBridge.trigger('light_tap');
  final AppWindowSpec spec = AppWindowSpec.of(context);
  if (spec.isTabletDevice && !spec.isPhoneLayout) {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '画廊纯色主题',
      // 极通透微罩：露出上方 65%+ 真实画廊桌面，实现所见即所得实时预览
      barrierColor: Colors.black.withValues(alpha: 0.12),
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 220),
      pageBuilder: (dialogCtx, _, _) {
        return _TabletBottomThemeIslandHost(
          libraryStore: libraryStore,
          fallbackTheme: theme,
          onThemeSelected: onThemeSelected,
        );
      },
      transitionBuilder: (ctx, animation, _, child) {
        if (reduceMotion) return child;
        return _ThemeIslandBottomTransition(
          animation: animation,
          child: child,
        );
      },
    );
  }
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    presentation: GallerySheetPresentation.bottomSheet,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: false,
    ),
    builder: (sheetCtx) {
      return _ThemePaletteSheetBody(
        libraryStore: libraryStore,
        fallbackTheme: theme,
        onThemeSelected: onThemeSelected,
        isTabletIsland: false,
      );
    },
  );
}

class _ThemeIslandBottomTransition extends StatefulWidget {
  const _ThemeIslandBottomTransition({
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  State<_ThemeIslandBottomTransition> createState() =>
      _ThemeIslandBottomTransitionState();
}

class _ThemeIslandBottomTransitionState
    extends State<_ThemeIslandBottomTransition> {
  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0.0, 0.14),
    end: Offset.zero,
  );

  late CurvedAnimation _curved;
  late Animation<Offset> _offset;

  void _init(Animation<double> parent) {
    _curved = CurvedAnimation(
      parent: parent,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _offset = _slideTween.animate(_curved);
  }

  @override
  void initState() {
    super.initState();
    _init(widget.animation);
  }

  @override
  void didUpdateWidget(covariant _ThemeIslandBottomTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curved.dispose();
      _init(widget.animation);
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curved,
      child: SlideTransition(
        position: _offset,
        child: widget.child,
      ),
    );
  }
}

class _TabletBottomThemeIslandHost extends StatelessWidget {
  const _TabletBottomThemeIslandHost({
    required this.libraryStore,
    required this.fallbackTheme,
    this.onThemeSelected,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme fallbackTheme;
  final ValueChanged<GalleryThemeId>? onThemeSelected;

  @override
  Widget build(BuildContext context) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final double maxH = math.max(
      200.0,
      math.min(
        screenSize.height * 0.68,
        screenSize.height - keyboardInset - 48.0,
      ),
    );
    final double maxW = math.min(
      780.0,
      math.max(0.0, screenSize.width - 36.0),
    );
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: '画廊纯色主题',
      child: Align(
        alignment: Alignment.bottomCenter,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(18, 12, 18, 18 + keyboardInset),
            child: MediaQuery.removeViewInsets(
              context: context,
              removeBottom: true,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
                child: _ThemePaletteSheetBody(
                  libraryStore: libraryStore,
                  fallbackTheme: fallbackTheme,
                  onThemeSelected: onThemeSelected,
                  isTabletIsland: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ThemePaletteSheetBody extends StatelessWidget {
  const _ThemePaletteSheetBody({
    required this.libraryStore,
    required this.fallbackTheme,
    this.onThemeSelected,
    required this.isTabletIsland,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme fallbackTheme;
  final ValueChanged<GalleryThemeId>? onThemeSelected;
  final bool isTabletIsland;

  static int _stepHour(int minutes, int deltaHours) {
    return ((minutes + deltaHours * 60) % 1440 + 1440) % 1440;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: libraryStore,
      builder: (context, _) {
        final scheduleMode = libraryStore.themeScheduleMode;
        final isAutoMode = scheduleMode != ThemeScheduleMode.manual;
        final dayThemeId = libraryStore.dayThemeId;
        final nightThemeId = libraryStore.nightThemeId;
        final dayStartMinutes = libraryStore.dayStartMinutes;
        final nightStartMinutes = libraryStore.nightStartMinutes;
        final activeId = libraryStore.effectiveGalleryTheme();
        final ambientEnabled = libraryStore.ambientTintEnabled;
        final currentTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: activeId,
          ambientTintEnabled: false,
        );
        final pack = currentTheme.pack;
        const double sheetRadius = 26.0;
        final double controlRadius = pack.controlPillRadius;
        final double tileRadius = (pack.cardRadius * 0.85).clamp(12.0, 18.0);
        final Size screenSize = MediaQuery.sizeOf(context);
        final double maxH = math.min(
          620.0,
          math.max(180.0, screenSize.height * 0.82),
        );
        final bool isDesktopModal =
            isTabletIsland || GalleryModalSheetScope.isDesktopModalOf(context);

        Widget buildSwatchCard(GalleryThemePack itemPack, {bool fillWidth = false}) {
          final bool isDayMatch =
              !itemPack.isDark && itemPack.id == dayThemeId;
          final bool isNightMatch =
              itemPack.isDark && itemPack.id == nightThemeId;
          final bool cardSelected = isAutoMode
              ? (isDayMatch || isNightMatch)
              : itemPack.id == activeId;
          final String? roleBadge = isAutoMode
              ? (isDayMatch ? '日' : (isNightMatch ? '夜' : null))
              : null;
          return _ThemeSwatchCard(
            pack: itemPack,
            selected: cardSelected,
            roleBadge: roleBadge,
            fillWidth: fillWidth,
            compactHeight: isTabletIsland,
            onTap: () {
              V3HapticsBridge.trigger('glass_switch');
              if (isAutoMode) {
                if (itemPack.isDark) {
                  libraryStore.setNightThemeId(itemPack.id);
                } else {
                  libraryStore.setDayThemeId(itemPack.id);
                }
                onThemeSelected?.call(libraryStore.effectiveGalleryTheme());
              } else {
                libraryStore.setGalleryTheme(itemPack.id);
                onThemeSelected?.call(itemPack.id);
              }
            },
          );
        }

        final Widget scheduleControlCard = _ThemeScheduleControlCard(
          theme: currentTheme,
          tileRadius: tileRadius,
          scheduleMode: scheduleMode,
          dayThemeId: dayThemeId,
          nightThemeId: nightThemeId,
          dayStartMinutes: dayStartMinutes,
          nightStartMinutes: nightStartMinutes,
          onModeChanged: (mode) {
            V3HapticsBridge.trigger('light_tap');
            libraryStore.setThemeScheduleMode(mode);
            onThemeSelected?.call(libraryStore.effectiveGalleryTheme());
          },
          onStepDayHour: (delta) {
            V3HapticsBridge.trigger('light_tap');
            libraryStore.setThemeScheduleMinutes(
              dayStartMinutes: _stepHour(dayStartMinutes, delta),
            );
            onThemeSelected?.call(libraryStore.effectiveGalleryTheme());
          },
          onStepNightHour: (delta) {
            V3HapticsBridge.trigger('light_tap');
            libraryStore.setThemeScheduleMinutes(
              nightStartMinutes: _stepHour(nightStartMinutes, delta),
            );
            onThemeSelected?.call(libraryStore.effectiveGalleryTheme());
          },
        );

        final Widget ambientTintCard = Container(
          padding: const EdgeInsets.fromLTRB(13, 9, 8, 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(tileRadius),
            color: currentTheme.paperFrameBg,
            border: Border.all(
              color: currentTheme.cardBorderColor,
              width: pack.cardBorderWidth,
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
                        fontSize: 13.2,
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
                        fontSize: 11.0,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: Center(
                  child: PureSwitch(
                    switchKey: const Key('theme_ambient_tint_switch'),
                    semanticLabel: '封面微光呼应',
                    value: ambientEnabled,
                    theme: currentTheme,
                    onChanged: (val) {
                      V3HapticsBridge.trigger('light_tap');
                      libraryStore.setAmbientTintEnabled(val);
                    },
                  ),
                ),
              ),
            ],
          ),
        );

        final Widget sheetInner = Padding(
          key: const Key('theme_palette_sheet'),
          padding: isDesktopModal
              ? const EdgeInsets.fromLTRB(20, 14, 20, 16)
              : const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Material(
            type: MaterialType.transparency,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final double textScale = MediaQuery.textScalerOf(
                  context,
                ).scale(1.0);
                // 正常至轻度放大（<=1.35x）平板 6 卡一屏全展；大字自动切横滑防标题全线截断。
                final bool expandSixCards =
                    isTabletIsland &&
                    constraints.maxWidth >= 640.0 &&
                    textScale <= 1.35;
                final bool sideBySideControls =
                    isTabletIsland && constraints.maxWidth >= 600.0;
                return SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (!isDesktopModal) ...<Widget>[
                        Center(
                          child: Container(
                            key: const Key('gallery_modal_sheet_handle'),
                            width: 36,
                            height: 3.5,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(99),
                              color: currentTheme.textSecondary.withValues(
                                alpha: 0.46,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '画廊纯色主题',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: currentTheme.textPrimary,
                                    fontSize: isTabletIsland ? 16.5 : 17.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '纯色画布与柔光浮卡即时切换',
                                  maxLines: 1,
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
                          Semantics(
                            button: true,
                            excludeSemantics: true,
                            label: '关闭主题画板',
                            child: SpringPressable(
                              key: const Key('theme_palette_close_btn'),
                              onTap: () {
                                if (ModalRoute.of(context)?.isCurrent != true) {
                                  return;
                                }
                                Navigator.of(context).pop();
                              },
                              borderRadius: controlRadius,
                              rippleColor: currentTheme.accent,
                              child: SizedBox(
                                width: 44,
                                height: 44,
                                child: Center(
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(
                                        controlRadius,
                                      ),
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
                            ),
                          ),
                        ],
                      ),
                      SizedBox(height: isTabletIsland ? 12 : 14),
                      if (expandSixCards)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            for (int i = 0; i < GalleryThemePack.all.length; i++) ...<Widget>[
                              if (i > 0) const SizedBox(width: 9),
                              Expanded(
                                child: buildSwatchCard(
                                  GalleryThemePack.all[i],
                                  fillWidth: true,
                                ),
                              ),
                            ],
                          ],
                        )
                      else
                        Stack(
                          children: <Widget>[
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              padding: const EdgeInsets.only(right: 22),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  for (int i = 0; i < GalleryThemePack.all.length; i++) ...<Widget>[
                                    if (i > 0) const SizedBox(width: 10),
                                    buildSwatchCard(GalleryThemePack.all[i]),
                                  ],
                                ],
                              ),
                            ),
                            Positioned(
                              top: 0,
                              bottom: 0,
                              right: 0,
                              width: 24,
                              child: IgnorePointer(
                                child: DecoratedBox(
                                  key: const Key(
                                    'theme_palette_horizontal_fade_hint',
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.centerLeft,
                                      end: Alignment.centerRight,
                                      colors: <Color>[
                                        currentTheme.paperFrameBg.withValues(
                                          alpha: 0.0,
                                        ),
                                        currentTheme.paperFrameBg.withValues(
                                          alpha: 0.92,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      SizedBox(height: isTabletIsland ? 10 : 12),
                      if (sideBySideControls)
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Expanded(flex: 3, child: scheduleControlCard),
                            const SizedBox(width: 10),
                            Expanded(flex: 2, child: ambientTintCard),
                          ],
                        )
                      else ...<Widget>[
                        scheduleControlCard,
                        const SizedBox(height: 10),
                        ambientTintCard,
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        );

        if (isTabletIsland) {
          return GalleryModalSheetScope(
            presentation: GallerySheetPresentation.dialog,
            theme: currentTheme,
            child: RepaintBoundary(
              child: Container(
                key: const Key('gallery_modal_dialog_surface'),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(sheetRadius),
                  color: currentTheme.glassFillElevated,
                  border: Border.all(
                    color: currentTheme.cardBorderColor,
                    width: pack.cardBorderWidth,
                  ),
                  boxShadow: currentTheme.opticalCardShadows(elevation: 1.25),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(sheetRadius),
                  child: OpticalRimOverlay(
                    theme: currentTheme,
                    borderRadius: sheetRadius,
                    inset: pack.cardBorderWidth,
                    child: sheetInner,
                  ),
                ),
              ),
            ),
          );
        }

        // 手机端宿主 GalleryModalSheet 已提供 24dp 顶圆角、边框、阴影、OpticalRimOverlay 与 SafeArea，去除双层套娃。
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: sheetInner,
        );
      },
    );
  }
}

class _ThemeScheduleControlCard extends StatelessWidget {
  const _ThemeScheduleControlCard({
    required this.theme,
    required this.tileRadius,
    required this.scheduleMode,
    required this.dayThemeId,
    required this.nightThemeId,
    required this.dayStartMinutes,
    required this.nightStartMinutes,
    required this.onModeChanged,
    required this.onStepDayHour,
    required this.onStepNightHour,
  });

  final AdaptivePhotoTheme theme;
  final double tileRadius;
  final ThemeScheduleMode scheduleMode;
  final GalleryThemeId dayThemeId;
  final GalleryThemeId nightThemeId;
  final int dayStartMinutes;
  final int nightStartMinutes;
  final ValueChanged<ThemeScheduleMode> onModeChanged;
  final ValueChanged<int> onStepDayHour;
  final ValueChanged<int> onStepNightHour;

  static const List<({ThemeScheduleMode mode, String label, Key key})>
  _modeOptions = <({ThemeScheduleMode mode, String label, Key key})>[
    (
      mode: ThemeScheduleMode.manual,
      label: '手动',
      key: Key('theme_schedule_manual'),
    ),
    (
      mode: ThemeScheduleMode.system,
      label: '跟随系统',
      key: Key('theme_schedule_system'),
    ),
    (
      mode: ThemeScheduleMode.schedule,
      label: '定时昼夜',
      key: Key('theme_schedule_schedule'),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final bool isAutoMode = scheduleMode != ThemeScheduleMode.manual;
    final bool isScheduleMode = scheduleMode == ThemeScheduleMode.schedule;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);

    return Container(
      key: const Key('theme_schedule_section'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(tileRadius),
        color: theme.paperFrameBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: pack.cardBorderWidth,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                '昼夜随光',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.bodyStyle(
                  color: theme.textPrimary,
                  fontSize: 13.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  scheduleMode.subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.8,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(2.5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: theme.surfaceSecondary.withValues(
                alpha: theme.isLight ? 0.80 : 0.72,
              ),
              border: Border.all(
                color: theme.cardBorderColor,
                width: pack.cardBorderWidth,
              ),
            ),
            child: Row(
              children: <Widget>[
                for (final option in _modeOptions)
                  Expanded(
                    child: Semantics(
                      button: true,
                      selected: scheduleMode == option.mode,
                      excludeSemantics: true,
                      label: option.label,
                      child: SpringPressable(
                        key: option.key,
                        onTap: () => onModeChanged(option.mode),
                        enableHaptics: false,
                        borderRadius: 999,
                        pressedScale: 0.97,
                        rippleColor: theme.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Center(
                            child: AnimatedContainer(
                              duration: switchDuration,
                              curve: pack.switchCurve,
                              width: double.infinity,
                              constraints: const BoxConstraints(minHeight: 36),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: scheduleMode == option.mode
                                    ? theme.controlActiveBg
                                    : Colors.transparent,
                              ),
                              alignment: Alignment.center,
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  option.label,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: ThemeTypography.metaStyle(
                                    color: scheduleMode == option.mode
                                        ? theme.controlActiveFg
                                        : theme.textSecondary,
                                    fontSize: 11.6,
                                    fontWeight: scheduleMode == option.mode
                                        ? FontWeight.w600
                                        : FontWeight.w500,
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
          ),
          if (isAutoMode) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              '点击上方浅色/深色卡可分别设定昼夜主题',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 10.8,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                Flexible(
                  child: Text(
                    '日 · ${GalleryThemePack.of(dayThemeId).label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 11.0,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    '/',
                    style: ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: 10.5,
                    ),
                  ),
                ),
                Flexible(
                  child: Text(
                    '夜 · ${GalleryThemePack.of(nightThemeId).label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 11.0,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (isScheduleMode) ...<Widget>[
            const SizedBox(height: 8),
            _ScheduleTimeStepRow(
              theme: theme,
              icon: Icons.wb_sunny_outlined,
              label: '${ThemeScheduleResolver.formatMinutes(dayStartMinutes)} 日间',
              minusKey: const Key('theme_schedule_day_minus'),
              plusKey: const Key('theme_schedule_day_plus'),
              minusSemanticLabel: '日间开始时间提前一小时',
              plusSemanticLabel: '日间开始时间延后一小时',
              onMinus: () => onStepDayHour(-1),
              onPlus: () => onStepDayHour(1),
            ),
            const SizedBox(height: 6),
            _ScheduleTimeStepRow(
              theme: theme,
              icon: Icons.nightlight_outlined,
              label:
                  '${ThemeScheduleResolver.formatMinutes(nightStartMinutes)} 夜间',
              minusKey: const Key('theme_schedule_night_minus'),
              plusKey: const Key('theme_schedule_night_plus'),
              minusSemanticLabel: '夜间开始时间提前一小时',
              plusSemanticLabel: '夜间开始时间延后一小时',
              onMinus: () => onStepNightHour(-1),
              onPlus: () => onStepNightHour(1),
            ),
          ],
        ],
      ),
    );
  }
}

class _ScheduleTimeStepRow extends StatelessWidget {
  const _ScheduleTimeStepRow({
    required this.theme,
    required this.icon,
    required this.label,
    required this.minusKey,
    required this.plusKey,
    required this.minusSemanticLabel,
    required this.plusSemanticLabel,
    required this.onMinus,
    required this.onPlus,
  });

  final AdaptivePhotoTheme theme;
  final IconData icon;
  final String label;
  final Key minusKey;
  final Key plusKey;
  final String minusSemanticLabel;
  final String plusSemanticLabel;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    return Container(
      padding: const EdgeInsets.fromLTRB(9, 1, 2, 1),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(11),
        color: theme.surfaceSecondary.withValues(
          alpha: theme.isLight ? 0.52 : 0.48,
        ),
        border: Border.all(
          color: theme.cardBorderColor,
          width: pack.cardBorderWidth,
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 14, color: theme.accent),
          const SizedBox(width: 6),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.textPrimary,
                    fontSize: 12.0,
                    letterSpacing: 0.3,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          _ScheduleStepIconButton(
            buttonKey: minusKey,
            icon: Icons.remove_rounded,
            semanticLabel: minusSemanticLabel,
            theme: theme,
            onTap: onMinus,
          ),
          const SizedBox(width: 4),
          _ScheduleStepIconButton(
            buttonKey: plusKey,
            icon: Icons.add_rounded,
            semanticLabel: plusSemanticLabel,
            theme: theme,
            onTap: onPlus,
          ),
        ],
      ),
    );
  }
}

class _ScheduleStepIconButton extends StatelessWidget {
  const _ScheduleStepIconButton({
    required this.buttonKey,
    required this.icon,
    required this.semanticLabel,
    required this.theme,
    required this.onTap,
  });

  final Key buttonKey;
  final IconData icon;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      child: GestureDetector(
        key: buttonKey,
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          child: Center(
            child: Container(
              width: 28,
              height: 26,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                color: theme.paperFrameBg,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Icon(icon, size: 14, color: theme.textPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

class _ThemeSwatchCard extends StatelessWidget {
  const _ThemeSwatchCard({
    required this.pack,
    required this.selected,
    required this.onTap,
    this.roleBadge,
    this.fillWidth = false,
    this.compactHeight = false,
  });

  final GalleryThemePack pack;
  final bool selected;
  final VoidCallback onTap;
  final String? roleBadge;
  final bool fillWidth;
  final bool compactHeight;

  double get _outerRadius => (pack.cardRadius * 0.72).clamp(12.0, 18.0);

  @override
  Widget build(BuildContext context) {
    final TextScaler rawScaler = MediaQuery.textScalerOf(context);
    final double textScale = rawScaler.scale(1.0);
    final double cardWidth = (114.0 * textScale.clamp(1.0, 1.65)).clamp(
      114.0,
      178.0,
    );
    final double previewHeight = compactHeight ? 66.0 : 84.0;
    final double outerRadius = _outerRadius;
    final Color shadowInk = pack.opticalShadowInk;

    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label:
          '${pack.label}，${pack.subtitle}${roleBadge != null ? '，当前$roleBadge间主题' : ''}',
      child: SpringPressable(
        key: Key('theme_option_${pack.id.storageValue}'),
        onTap: onTap,
        enableHaptics: false,
        borderRadius: outerRadius,
        pressedScale: 0.96,
        rippleColor: pack.accent,
        child: AnimatedContainer(
          duration: pack.effectiveSwitchDuration(context),
          curve: Curves.easeOutCubic,
          width: fillWidth ? null : cardWidth,
          padding: EdgeInsets.all(compactHeight ? 7.5 : 8.5),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(outerRadius),
            color: pack.canvasBase,
            border: Border.all(
              color: selected ? pack.accent : pack.cardBorder,
              width: selected ? 1.8 : pack.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(
                  alpha: pack.isDark ? 0.26 : 0.075,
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
              // 实景微缩画廊预览舞台：直接呈现画布材质 + 实体装裱相框轮廓与核心符号
              SizedBox(
                height: previewHeight,
                width: double.infinity,
                child: Stack(
                  children: <Widget>[
                    Positioned.fill(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(
                          (outerRadius - 3.0).clamp(1.5, 14.0),
                        ),
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: _MiniScenePreviewPainter(pack: pack),
                          ),
                        ),
                      ),
                    ),
                    if (roleBadge != null)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: Container(
                          key: Key(
                            'theme_role_badge_${pack.id.storageValue}',
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 18,
                            minHeight: 18,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4.5,
                            vertical: 1.5,
                          ),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99.0),
                            color: pack.accent,
                          ),
                          child: Text(
                            roleBadge!,
                            textScaler: rawScaler.clamp(maxScaleFactor: 1.2),
                            style: ThemeTypography.metaStyle(
                              color: pack.onAccent,
                              fontSize: 9.5,
                              height: 1.05,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      )
                    else if (selected)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: Container(
                          width: 17,
                          height: 17,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99.0),
                            color: pack.accent,
                          ),
                          child: Icon(
                            Icons.check_rounded,
                            size: 11.5,
                            color: pack.onAccent,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 7),
              Row(
                children: <Widget>[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99.0),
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
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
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
                  fontSize: 9.6,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// V7.2 极净纯色微缩浮卡预览画笔：
/// 纯色底 + 顶部柔和色温漫光 + 纯白/暖炭迷你圆角浮卡 + 克制 accent 点缀（零纹理线条/网格/邮戳/齿孔）。
class _MiniScenePreviewPainter extends CustomPainter {
  const _MiniScenePreviewPainter({required this.pack});

  final GalleryThemePack pack;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;

    // 1. 纯色画布底 + 顶部极淡色温柔漫光（纯径向渐变）
    canvas.drawRect(Offset.zero & size, Paint()..color = pack.canvasBase);
    final Color glowTint = pack.isDark ? pack.accent : const Color(0xFFFFFFFF);
    final Paint topGlow = Paint()
      ..shader = RadialGradient(
        center: const Alignment(-0.25, -0.85),
        radius: 1.15,
        colors: <Color>[
          glowTint.withValues(alpha: pack.isDark ? 0.16 : 0.20),
          pack.secondaryAccent.withValues(alpha: pack.isDark ? 0.04 : 0.06),
          Colors.transparent,
        ],
        stops: const <double>[0.0, 0.5, 1.0],
      ).createShader(Offset.zero & size);
    canvas.drawRect(Offset.zero & size, topGlow);

    // 2. 迷你纯白/暖炭圆角浮卡 + 双层柔和弥散影 + 0.6px 发丝描边
    final double cardR = (pack.cardRadius * 0.45).clamp(8.0, 11.0);
    final Rect frameRect = Rect.fromLTWH(8, 7, size.width - 16, size.height - 14);
    final RRect frameRRect = RRect.fromRectAndRadius(
      frameRect,
      Radius.circular(cardR),
    );
    final Color shadowInk = pack.opticalShadowInk;

    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 3.2)),
      Paint()..color = shadowInk.withValues(alpha: pack.isDark ? 0.22 : 0.055),
    );
    canvas.drawRRect(
      frameRRect.shift(const Offset(0, 1.4)),
      Paint()..color = shadowInk.withValues(alpha: pack.isDark ? 0.26 : 0.075),
    );
    canvas.drawRRect(frameRRect, Paint()..color = pack.paperSurface);
    canvas.drawRRect(
      frameRRect,
      Paint()
        ..color = pack.cardBorder
        ..style = PaintingStyle.stroke
        ..strokeWidth = pack.cardBorderWidth,
    );

    // 2b. 极微顶缘受光细边（V9.0-M2 微距光学层次）
    final double rimY = frameRect.top + 0.7;
    final double rimInset = (cardR * 0.55).clamp(4.0, 7.0);
    final Rect rimRect = Rect.fromLTRB(
      frameRect.left + rimInset,
      rimY - 0.5,
      frameRect.right - rimInset,
      rimY + 0.5,
    );
    if (rimRect.width > 4) {
      final Paint rimPaint = Paint()
        ..shader = LinearGradient(
          colors: <Color>[
            pack.topSpecularColor.withValues(alpha: 0.0),
            pack.topSpecularColor,
            pack.topSpecularColor.withValues(alpha: 0.0),
          ],
          stops: const <double>[0.0, 0.5, 1.0],
        ).createShader(rimRect)
        ..strokeWidth = 0.75
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      canvas.drawLine(
        Offset(rimRect.left, rimY),
        Offset(rimRect.right, rimY),
        rimPaint,
      );
    }

    // 3. 内部纯色留白画芯 + 克制 accent 点缀胶囊
    final double innerR = (pack.photoRadius * 0.45).clamp(5.0, 7.0);
    final Rect photoRect = Rect.fromLTWH(
      frameRect.left + 5.5,
      frameRect.top + 5.5,
      frameRect.width - 11.0,
      frameRect.height - 20.0,
    );
    _paintPhotoCore(canvas, photoRect, innerR);

    // 底部左侧克制标题占位柔条 + 右侧克制 accent 胶囊点缀
    final double footerY = frameRect.bottom - 7.5;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(frameRect.left + 7.5, footerY - 1.5, 26, 3.0),
        const Radius.circular(99),
      ),
      Paint()..color = pack.textSecondary.withValues(alpha: 0.34),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(frameRect.right - 19.5, footerY - 2.2, 12, 4.4),
        const Radius.circular(99),
      ),
      Paint()..color = pack.accent.withValues(alpha: 0.85),
    );
  }

  /// 在缩微相窗内绘柔和低饱和渐变画芯，纯粹干净无多余线饰。
  void _paintPhotoCore(Canvas canvas, Rect rect, double radius) {
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));

    final skyPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          pack.surfaceSecondary,
          pack.secondaryAccent.withValues(alpha: pack.isDark ? 0.40 : 0.42),
        ],
      ).createShader(rect);
    canvas.drawRect(rect, skyPaint);

    // 柔光远山色块
    final hillBack = Path()
      ..moveTo(rect.left, rect.bottom)
      ..lineTo(rect.left, rect.top + rect.height * 0.68)
      ..quadraticBezierTo(
        rect.left + rect.width * 0.34,
        rect.top + rect.height * 0.45,
        rect.left + rect.width * 0.68,
        rect.top + rect.height * 0.66,
      )
      ..lineTo(rect.right, rect.top + rect.height * 0.58)
      ..lineTo(rect.right, rect.bottom)
      ..close();
    canvas.drawPath(
      hillBack,
      Paint()..color = pack.accent.withValues(alpha: pack.isDark ? 0.36 : 0.30),
    );

    final hillFront = Path()
      ..moveTo(rect.left, rect.bottom)
      ..lineTo(rect.left, rect.top + rect.height * 0.78)
      ..quadraticBezierTo(
        rect.left + rect.width * 0.58,
        rect.top + rect.height * 0.58,
        rect.right,
        rect.top + rect.height * 0.76,
      )
      ..lineTo(rect.right, rect.bottom)
      ..close();
    canvas.drawPath(
      hillFront,
      Paint()..color = pack.accent.withValues(alpha: pack.isDark ? 0.56 : 0.48),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _MiniScenePreviewPainter oldDelegate) =>
      oldDelegate.pack.id != pack.id;
}
