import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/rituals_model.dart';
import '../services/album_library_store.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../services/memory_interaction_store.dart';
import 'widget_delivery_history_section.dart';
import 'widget_instance_binding_section.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';

/// 展示「桌面杂志小组件」工坊半屏面板：
/// - 2×2 / 4×2 / 4×4 三尺寸极净纯色实时预览；
/// - 跟随主题或锁定 6 套阳光桌面纯色皮肤；
/// - 轮播图源选择（最近收录 / 全部公开相册 / 指定相册）；
/// - 防偷窥纯文字模式与相伴天数开关（统一 `PureSwitch`）；
/// - 一键添桌与不支持 ROM 时的图文手动指引。
Future<void> showWidgetStudioSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  CoupleSpaceStore? couple,
  MemoryInteractionStore? interactions,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    showDragHandle: true,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    presentation: GallerySheetPresentation.dialog,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) => _WidgetStudioSheet(
      theme: theme,
      libraryStore: libraryStore,
      ritualsStore: ritualsStore,
      couple: couple,
      interactions: interactions,
    ),
  );
}

class _WidgetStudioSheet extends StatefulWidget {
  const _WidgetStudioSheet({
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    this.couple,
    this.interactions,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final CoupleSpaceStore? couple;
  final MemoryInteractionStore? interactions;

  @override
  State<_WidgetStudioSheet> createState() => _WidgetStudioSheetState();
}

class _WidgetStudioSheetState extends State<_WidgetStudioSheet> {
  static const List<({String id, String label})> _sizes =
      <({String id, String label})>[
        (id: '2x2', label: '2×2 精致'),
        (id: '4x2', label: '4×2 宽幅'),
        (id: '4x4', label: '4×4 画报'),
      ];

  String _selectedSize = '4x2';
  bool _pinning = false;
  bool _showManualGuide = false;
  late Listenable _mergedListenable;

  @override
  void initState() {
    super.initState();
    _mergedListenable = Listenable.merge(<Listenable>[
      widget.ritualsStore,
      widget.libraryStore,
    ]);
  }

  @override
  void didUpdateWidget(covariant _WidgetStudioSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore) ||
        !identical(oldWidget.libraryStore, widget.libraryStore)) {
      _mergedListenable = Listenable.merge(<Listenable>[
        widget.ritualsStore,
        widget.libraryStore,
      ]);
    }
  }

  AdaptivePhotoTheme get _liveTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  Future<void> _updatePref(WidgetPreference next) async {
    await widget.ritualsStore.updateWidgetPreference(
      next,
      libraryStore: widget.libraryStore,
    );
  }

  Future<void> _requestPin() async {
    if (_pinning) return;
    V3HapticsBridge.trigger('glass_switch');
    setState(() => _pinning = true);
    try {
      await widget.ritualsStore.syncFromLibrary(widget.libraryStore);
      final result = await widget.ritualsStore.requestPinWidget(_selectedSize);
      if (!mounted) return;
      if (result.supported && result.requested) {
        GlassToast.show(
          context,
          '已发送 $_selectedSize 小组件添桌请求，请在系统弹窗确认',
          theme: _liveTheme,
          icon: Icons.widgets_outlined,
        );
      } else {
        setState(() => _showManualGuide = true);
        GlassToast.show(
          context,
          '当前桌面不支持自动添桌，请按下方图文步骤手动添加',
          theme: _liveTheme,
          icon: Icons.info_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pinning = false);
      }
    }
  }

  GalleryThemePack _resolvePreviewPack(WidgetPreference pref) {
    final override = pref.themeOverride;
    if (override != null && override.isNotEmpty) {
      return GalleryThemePack.of(GalleryThemeId.fromStorage(override));
    }
    return GalleryThemePack.of(widget.libraryStore.effectiveGalleryTheme());
  }

  PhotoItem? _resolvePreviewPhoto(WidgetPreference pref) {
    if (pref.privacyTextOnly) return null;
    if (pref.sourceMode == WidgetPreference.sourceModeAlbum &&
        pref.specificAlbumId != null) {
      final album = widget.libraryStore.albumById(pref.specificAlbumId!);
      if (album != null && album.photos.isNotEmpty) {
        return album.coverPhotoOrNull;
      }
    }
    final ordered = widget.libraryStore.orderedPhotoEntries;
    return ordered.isNotEmpty ? ordered.first.photo : null;
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final hPad = screenSize.width <= 340 ? 16.0 : 20.0;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.2,
      child: AnimatedBuilder(
        animation: _mergedListenable,
        builder: (context, _) {
          final theme = _liveTheme;
          final pref = widget.ritualsStore.widgetPreference;
          final previewPack = _resolvePreviewPack(pref);
          final previewPhoto = _resolvePreviewPhoto(pref);
          final albums = widget.libraryStore.albums;
          final bool isDesktopModal =
              GalleryModalSheetScope.isDesktopModalOf(context);

          return KeyedSubtree(
            key: const Key('widget_studio_sheet'),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(height: isDesktopModal ? 14 : 4),
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: hPad),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              '桌面杂志小组件',
                              style: ThemeTypography.sectionHeadingStyle(
                                color: theme.textPrimary,
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '极净桌面画框 · 仅展示公开相册',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭桌面小组件设置',
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        onPressed: () {
                          if (ModalRoute.of(context)?.isCurrent != true) return;
                          Navigator.of(context).pop();
                        },
                        icon: Icon(
                          Icons.close_rounded,
                          size: 20,
                          color: theme.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    padding: EdgeInsets.fromLTRB(
                      hPad,
                      4,
                      hPad,
                      isDesktopModal ? 18 : 16,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        // 尺寸分段选择
                        Container(
                          padding: const EdgeInsets.all(3),
                          decoration: BoxDecoration(
                            color: theme.surfaceSecondary,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            children: <Widget>[
                              for (final size in _sizes)
                                Expanded(
                                  child: GestureDetector(
                                    key: ValueKey<String>(
                                      'widget_size_${size.id}',
                                    ),
                                    onTap: () {
                                      V3HapticsBridge.trigger('light_tap');
                                      setState(() => _selectedSize = size.id);
                                    },
                                    child: AnimatedContainer(
                                      duration: theme.pack
                                          .effectiveSwitchDuration(context),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 7.5,
                                      ),
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: _selectedSize == size.id
                                            ? theme.paperFrameBg
                                            : Colors.transparent,
                                        borderRadius: BorderRadius.circular(
                                          999,
                                        ),
                                      ),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          size.label,
                                          maxLines: 1,
                                          softWrap: false,
                                          style: ThemeTypography.metaStyle(
                                            color: _selectedSize == size.id
                                                ? theme.textPrimary
                                                : theme.textSecondary,
                                            fontSize: 12.5,
                                            fontWeight: _selectedSize == size.id
                                                ? FontWeight.w600
                                                : FontWeight.w400,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        // 实时预览舞台（叠加极轻柔和模拟桌面径向光晕）
                        Container(
                          decoration: BoxDecoration(
                            color: theme.canvasBase,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: 0.6,
                            ),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(19.4),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: RadialGradient(
                                  center: const Alignment(0, -0.15),
                                  radius: 0.92,
                                  colors: <Color>[
                                    previewPack.accent.withValues(
                                      alpha: theme.isLight ? 0.11 : 0.16,
                                    ),
                                    previewPack.secondaryAccent.withValues(
                                      alpha: theme.isLight ? 0.04 : 0.06,
                                    ),
                                    Colors.transparent,
                                  ],
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 18,
                                ),
                                child: Center(
                                  child: _WidgetLivePreviewCard(
                                    size: _selectedSize,
                                    pack: previewPack,
                                    pref: pref,
                                    libraryStore: widget.libraryStore,
                                    photo: previewPhoto,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        if (widget.couple != null && widget.interactions != null)
                          WidgetDeliveryHistorySection(
                            library: widget.libraryStore, store: widget.couple!,
                            rituals: widget.ritualsStore, interactions: widget.interactions!, theme: theme),
                        WidgetInstanceBindingSection(
                          rituals: widget.ritualsStore,
                          library: widget.libraryStore,
                          theme: theme,
                        ),
                        // 皮肤选择
                        _sectionLabel('纯色皮肤', theme),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            _skinChip(
                              chipKey: const Key('widget_skin_follow'),
                              label: '跟随主题',
                              swatchColor: GalleryThemePack.of(
                                widget.libraryStore.effectiveGalleryTheme(),
                              ).canvasBase,
                              selected: pref.themeOverride == null,
                              theme: theme,
                              onTap: () => unawaited(
                                _updatePref(
                                  pref.copyWith(clearThemeOverride: true),
                                ),
                              ),
                            ),
                            for (final pack in GalleryThemePack.all)
                              _skinChip(
                                chipKey: ValueKey<String>(
                                  'widget_skin_${pack.id.storageValue}',
                                ),
                                label: pack.label,
                                swatchColor: pack.canvasBase,
                                selected:
                                    pref.themeOverride == pack.id.storageValue,
                                theme: theme,
                                onTap: () => unawaited(
                                  _updatePref(
                                    pref.copyWith(
                                      themeOverride: pack.id.storageValue,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        // 轮播图源
                        _sectionLabel('轮播图源', theme),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            _modeChip(
                              chipKey: const Key('widget_source_recent'),
                              label: '最近收录',
                              selected:
                                  pref.sourceMode ==
                                  WidgetPreference.sourceModeRecent,
                              theme: theme,
                              onTap: () => unawaited(
                                _updatePref(
                                  pref.copyWith(
                                    sourceMode:
                                        WidgetPreference.sourceModeRecent,
                                    clearSpecificAlbumId: true,
                                  ),
                                ),
                              ),
                            ),
                            _modeChip(
                              chipKey: const Key('widget_source_all'),
                              label: '全部公开照片',
                              selected:
                                  pref.sourceMode ==
                                  WidgetPreference.sourceModeAll,
                              theme: theme,
                              onTap: () => unawaited(
                                _updatePref(
                                  pref.copyWith(
                                    sourceMode: WidgetPreference.sourceModeAll,
                                    clearSpecificAlbumId: true,
                                  ),
                                ),
                              ),
                            ),
                            if (albums.isNotEmpty)
                              _modeChip(
                                chipKey: const Key('widget_source_album'),
                                label: '指定相册',
                                selected:
                                    pref.sourceMode ==
                                    WidgetPreference.sourceModeAlbum,
                                theme: theme,
                                onTap: () => unawaited(
                                  _updatePref(
                                    pref.copyWith(
                                      sourceMode:
                                          WidgetPreference.sourceModeAlbum,
                                      specificAlbumId:
                                          pref.specificAlbumId ??
                                          albums.first.albumId,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        if (pref.sourceMode ==
                                WidgetPreference.sourceModeAlbum &&
                            albums.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 10),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: <Widget>[
                                for (final album in albums) ...<Widget>[
                                  _modeChip(
                                    chipKey: ValueKey<String>(
                                      'widget_album_${album.albumId}',
                                    ),
                                    label: album.title,
                                    selected:
                                        pref.specificAlbumId == album.albumId,
                                    theme: theme,
                                    onTap: () => unawaited(
                                      _updatePref(
                                        pref.copyWith(
                                          sourceMode:
                                              WidgetPreference.sourceModeAlbum,
                                          specificAlbumId: album.albumId,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                ],
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Divider(
                          height: 0.6,
                          thickness: 0.6,
                          color: theme.dividerColor,
                        ),
                        // 防偷窥纯文字模式开关
                        _toggleRow(
                          switchKey: const Key('widget_privacy_text_switch'),
                          title: '防偷窥纯文字模式',
                          subtitle: '隐藏桌面照片，仅呈现情侣署名、相伴天数与纪念日倒数',
                          value: pref.privacyTextOnly,
                          theme: theme,
                          onChanged: (v) => unawaited(
                            _updatePref(pref.copyWith(privacyTextOnly: v)),
                          ),
                        ),
                        Divider(
                          height: 0.6,
                          thickness: 0.6,
                          color: theme.dividerColor,
                        ),
                        // 展示相伴天数开关
                        _toggleRow(
                          switchKey: const Key('widget_together_days_switch'),
                          title: '显示相伴天数',
                          subtitle: '在桌面卡片中以等宽数字展示在一起的天数',
                          value: pref.showTogetherDays,
                          theme: theme,
                          onChanged: (v) => unawaited(
                            _updatePref(pref.copyWith(showTogetherDays: v)),
                          ),
                        ),
                        Divider(
                          height: 0.6,
                          thickness: 0.6,
                          color: theme.dividerColor,
                        ),
                        const SizedBox(height: 12),
                        // 刷新周期
                        _sectionLabel('自动轮播间隔', theme),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            for (final h in const <int>[3, 6, 12, 24])
                              _modeChip(
                                chipKey: ValueKey<String>('widget_refresh_$h'),
                                label: '每 $h 小时',
                                selected: pref.refreshHours == h,
                                theme: theme,
                                compact: true,
                                onTap: () => unawaited(
                                  _updatePref(pref.copyWith(refreshHours: h)),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        // 一键添桌按钮
                        SpringPressable(
                          key: const Key('widget_pin_btn'),
                          onTap: _pinning ? null : _requestPin,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            decoration: BoxDecoration(
                              color: theme.controlActiveBg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            alignment: Alignment.center,
                            child: Text(
                              _pinning
                                  ? '正在请求添加…'
                                  : '一键添加 $_selectedSize 到桌面',
                              style: ThemeTypography.bodyStyle(
                                color: theme.controlActiveFg,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Center(
                          child: TextButton(
                            key: const Key('widget_manual_guide_toggle'),
                            onPressed: () {
                              setState(
                                () => _showManualGuide = !_showManualGuide,
                              );
                            },
                            child: Text(
                              _showManualGuide ? '收起手动添加指引' : '无法自动添加？查看手动指引',
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        if (_showManualGuide)
                          Container(
                            key: const Key('widget_manual_guide_card'),
                            margin: const EdgeInsets.only(top: 4),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: theme.canvasBase,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '手动添加桌面小组件步骤',
                                  style: ThemeTypography.bodyStyle(
                                    color: theme.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                _guideStep('1', '返回手机桌面，长按任意空白处进入桌面编辑。', theme),
                                const SizedBox(height: 4),
                                _guideStep('2', '点击底部「添加小组件」或「窗口小工具」。', theme),
                                const SizedBox(height: 4),
                                _guideStep(
                                  '3',
                                  '在列表中找到「与你同框」，选择 2×2 / 4×2 / 4×4 拖放到桌面即可。',
                                  theme,
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _sectionLabel(String text, AdaptivePhotoTheme theme) {
    return Text(
      text,
      style: ThemeTypography.metaStyle(
        color: theme.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w500,
      ),
    );
  }

  Widget _skinChip({
    required Key chipKey,
    required String label,
    required Color swatchColor,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return SpringPressable(
      key: chipKey,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        onTap();
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
        decoration: BoxDecoration(
          color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? theme.controlActiveBg : theme.cardBorderColor,
            width: 0.6,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: swatchColor,
                shape: BoxShape.circle,
                border: Border.all(
                  color: swatchColor.computeLuminance() > 0.65
                      ? const Color(0x331F1C19)
                      : const Color(0x33FFFFFF),
                  width: 0.8,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: ThemeTypography.metaStyle(
                color: selected ? theme.controlActiveFg : theme.textPrimary,
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _modeChip({
    required Key chipKey,
    required String label,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
    bool compact = false,
  }) {
    return SpringPressable(
      key: chipKey,
      onTap: () {
        V3HapticsBridge.trigger('light_tap');
        onTap();
      },
      borderRadius: 999,
      rippleColor: theme.accent,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 10 : 12,
          vertical: compact ? 5 : 6.5,
        ),
        decoration: BoxDecoration(
          color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? theme.controlActiveBg : theme.cardBorderColor,
            width: 0.6,
          ),
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.metaStyle(
            color: selected ? theme.controlActiveFg : theme.textPrimary,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _toggleRow({
    required Key switchKey,
    required String title,
    required String subtitle,
    required bool value,
    required AdaptivePhotoTheme theme,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          PureSwitch(
            switchKey: switchKey,
            value: value,
            theme: theme,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _guideStep(String number, String text, AdaptivePhotoTheme theme) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 18,
          height: 18,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: theme.surfaceSecondary,
            shape: BoxShape.circle,
          ),
          child: Text(
            number,
            style: ThemeTypography.numeralStyle(
              color: theme.accent,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ),
      ],
    );
  }
}

class _WidgetLivePreviewCard extends StatelessWidget {
  const _WidgetLivePreviewCard({
    required this.size,
    required this.pack,
    required this.pref,
    required this.libraryStore,
    required this.photo,
  });

  final String size;
  final GalleryThemePack pack;
  final WidgetPreference pref;
  final AlbumLibraryStore libraryStore;
  final PhotoItem? photo;

  @override
  Widget build(BuildContext context) {
    final days = libraryStore.togetherDays;
    final nearest = libraryStore.nearestAnniversary;
    final couple = libraryStore.coupleLabel;
    final bool is2x2 = size == '2x2';
    final bool is4x4 = size == '4x4';
    final double cardWidth = is2x2 ? 156 : 264;
    final double cardHeight = is2x2 ? 156 : (is4x4 ? 236 : 126);

    final double innerHeight = cardHeight - 24;
    final Duration switchDuration = pack.effectiveSwitchDuration(context);

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: cardWidth),
        child: AnimatedContainer(
          key: ValueKey<String>('widget_preview_$size'),
          duration: switchDuration,
          width: double.infinity,
          constraints: BoxConstraints(minHeight: cardHeight),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: pack.cardSurface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: pack.cardBorder, width: 0.6),
            boxShadow: pack.opticalCardShadows(compact: true),
          ),
          child: AnimatedSize(
            duration: switchDuration,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: pref.privacyTextOnly
                ? _buildTextOnlyLayout(
                    couple,
                    days,
                    nearest,
                    is2x2: is2x2,
                    minInnerHeight: innerHeight,
                  )
                : SizedBox(
                    height: innerHeight,
                    child: size == '4x2'
                        ? _buildHorizontalLayout(couple, days, nearest)
                        : _buildVerticalLayout(
                            couple,
                            days,
                            nearest,
                            is2x2: is2x2,
                          ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildTextOnlyLayout(
    String couple,
    int? days,
    ResolvedAnniversary? nearest, {
    required bool is2x2,
    required double minInnerHeight,
  }) {
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: minInnerHeight),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.lock_outline_rounded, size: 12, color: pack.accent),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  couple,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
          if (pref.showTogetherDays) ...<Widget>[
            const SizedBox(height: 6),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    days != null ? '$days 天' : '与你同框',
                    maxLines: 1,
                    softWrap: false,
                    style: ThemeTypography.numeralStyle(
                      color: pack.textPrimary,
                      fontSize: is2x2 ? 22 : 26,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  '并肩相伴的时光',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 10.5,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
          ],
          Text(
            nearest != null
                ? '${nearest.cardTitle} · ${nearest.cardCountdownLabel}'
                : '纯文字防偷窥模式已开启',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.metaStyle(
              color: pack.accent,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHorizontalLayout(
    String couple,
    int? days,
    ResolvedAnniversary? nearest,
  ) {
    return Row(
      children: <Widget>[
        AspectRatio(
          aspectRatio: 1,
          child: _buildPhotoFrame(),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              Text(
                couple,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: pack.textSecondary,
                  fontSize: 11,
                ),
              ),
              if (pref.showTogetherDays)
                Text(
                  days != null ? '相伴 $days 天' : '与你同框',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.numeralStyle(
                    color: pack.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              Text(
                nearest != null
                    ? '${nearest.cardTitle} · ${nearest.cardCountdownLabel}'
                    : (photo?.dateLabel.isNotEmpty == true
                          ? photo!.dateLabel
                          : '阳光桌面杂志画框'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: pack.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildVerticalLayout(
    String couple,
    int? days,
    ResolvedAnniversary? nearest, {
    required bool is2x2,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(child: _buildPhotoFrame()),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                pref.showTogetherDays && days != null
                    ? '相伴 $days 天'
                    : couple,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.numeralStyle(
                  color: pack.textPrimary,
                  fontSize: is2x2 ? 12.5 : 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (!is2x2 && nearest != null) ...<Widget>[
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 110),
                  child: Text(
                    nearest.cardCountdownLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: ThemeTypography.metaStyle(
                      color: pack.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildPhotoFrame() {
    final p = photo;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        color: pack.surfaceSecondary,
        child: p == null
            ? Center(
                child: Icon(
                  Icons.photo_outlined,
                  size: 24,
                  color: pack.textSecondary.withValues(alpha: 0.45),
                ),
              )
            : Image(
                image: PhotoImageProviders.thumbnail(
                  p.assetPath,
                  cacheWidth: 360,
                ),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => Center(
                  child: Icon(
                    Icons.photo_outlined,
                    size: 24,
                    color: pack.textSecondary.withValues(alpha: 0.45),
                  ),
                ),
              ),
      ),
    );
  }
}
