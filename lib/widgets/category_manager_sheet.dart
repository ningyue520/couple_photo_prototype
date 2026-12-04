import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'album_action_sheets.dart';
import 'spring_pressable.dart';

/// V7.2 Apple / Muji 风格底部「管理分类」面板：
/// - 顶部新增输入行（校验空串、重复、「全部」并提示）；
/// - `ReorderableListView.builder` 展示全部已有分类（平等可改 / 可删 / 可拖拽排序，无 `shrinkWrap`）；
/// - 0 分类空态纳入可滚动区域，保障深浅 5 主题、320×568 @1.5x 与软键盘弹起零溢出。
Future<void> showCategoryManagerSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  void Function(String oldName, String newName)? onCategoryRenamed,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return _CategoryManagerSheetBody(
        libraryStore: libraryStore,
        fallbackTheme: theme,
        onCategoryRenamed: onCategoryRenamed,
      );
    },
  );
}

class _CategoryManagerSheetBody extends StatefulWidget {
  const _CategoryManagerSheetBody({
    required this.libraryStore,
    required this.fallbackTheme,
    this.onCategoryRenamed,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme fallbackTheme;
  final void Function(String oldName, String newName)? onCategoryRenamed;

  @override
  State<_CategoryManagerSheetBody> createState() =>
      _CategoryManagerSheetBodyState();
}

class _CategoryManagerSheetBodyState extends State<_CategoryManagerSheetBody> {
  final TextEditingController _addCtrl = TextEditingController();
  String? _errorText;
  bool _dialogBusy = false;

  @override
  void dispose() {
    _addCtrl.dispose();
    super.dispose();
  }

  void _submitNewCategory() {
    final trimmed = _addCtrl.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = '请输入分类名称');
      return;
    }
    if (trimmed == '全部') {
      setState(() => _errorText = '「全部」为默认总览，不能作为分类名');
      return;
    }
    if (widget.libraryStore.categories.contains(trimmed)) {
      setState(() => _errorText = '「$trimmed」分类已存在');
      return;
    }
    final added = widget.libraryStore.addCategory(trimmed);
    if (added) {
      V3HapticsBridge.trigger('glass_switch');
      _addCtrl.clear();
      setState(() => _errorText = null);
    }
  }

  Future<void> _handleRename(String oldName, AdaptivePhotoTheme theme) async {
    if (_dialogBusy) return;
    _dialogBusy = true;
    try {
      final renamed = await showCategoryNameDialog(
        context,
        theme: theme,
        title: '重命名分类',
        initialValue: oldName,
        existingNames: widget.libraryStore.categories,
      );
      if (!mounted || renamed == null) return;
      final trimmed = renamed.trim();
      if (trimmed.isEmpty) {
        setState(() => _errorText = '请输入分类名称');
        return;
      }
      if (trimmed == '全部') {
        setState(() => _errorText = '「全部」为默认总览，不能作为分类名');
        return;
      }
      if (trimmed != oldName &&
          widget.libraryStore.categories.contains(trimmed)) {
        setState(() => _errorText = '「$trimmed」分类已存在');
        return;
      }
      if (widget.libraryStore.renameCategory(oldName, trimmed)) {
        V3HapticsBridge.trigger('glass_switch');
        setState(() => _errorText = null);
        widget.onCategoryRenamed?.call(oldName, trimmed);
      }
    } finally {
      _dialogBusy = false;
    }
  }

  Future<void> _handleDelete(
    String category,
    int albumCount,
    AdaptivePhotoTheme theme,
  ) async {
    if (_dialogBusy) return;
    if (albumCount <= 0) {
      V3HapticsBridge.trigger('light_tap');
      widget.libraryStore.deleteCategory(category);
      setState(() => _errorText = null);
      return;
    }

    _dialogBusy = true;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dCtx) => AlertDialog(
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(theme.cardRadius),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.pack.cardBorderWidth,
            ),
          ),
          title: Text(
            '删除「$category」？',
            style: ThemeTypography.sectionHeadingStyle(
              color: theme.textPrimary,
              fontSize: 16.5,
            ),
          ),
          content: Text(
            '分类下的 $albumCount 本相册不会删除，将保留在「全部」中。',
            style: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.5,
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(false);
              },
              child: Text('取消', style: TextStyle(color: theme.textSecondary)),
            ),
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent != true) return;
                Navigator.of(dCtx).pop(true);
              },
              child: Text('确认删除', style: TextStyle(color: theme.dangerColor)),
            ),
          ],
        ),
      );
      if (confirmed == true && mounted) {
        V3HapticsBridge.trigger('light_tap');
        widget.libraryStore.deleteCategory(category);
        setState(() => _errorText = null);
      }
    } finally {
      _dialogBusy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.libraryStore,
      builder: (context, _) {
        final store = widget.libraryStore;
        final categories = store.categories;
        final currentTheme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: store.galleryTheme,
          ambientTintEnabled: false,
        );
        final pack = currentTheme.pack;
        final media = MediaQuery.of(context);
        final bottomInset = media.viewInsets.bottom;
        final double ceilingH =
            (media.size.height * 0.82) > 220.0 ? (media.size.height * 0.82) : 220.0;
        final double availableH =
            (media.size.height - bottomInset - media.padding.top - 16)
                .clamp(120.0, ceilingH);
        final Color shadowInk = currentTheme.isLight
            ? const Color(0xFF2F2A26)
            : const Color(0xFF0E0D0C);
        final bool ultraCompact = availableH < 250.0;
        final double vPad = ultraCompact ? 8.0 : 12.0;

        return SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(12, 0, 12, bottomInset + 12),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: availableH),
              child: Container(
                key: const Key('category_manager_sheet'),
                padding: EdgeInsets.fromLTRB(18, vPad, 18, vPad + 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(pack.cardRadius),
                  color: currentTheme.glassFillElevated,
                  border: Border.all(
                    color: currentTheme.cardBorderColor,
                    width: pack.cardBorderWidth,
                  ),
                  boxShadow: pack.shadowStrength <= 0.01
                      ? const <BoxShadow>[]
                      : <BoxShadow>[
                          BoxShadow(
                            color: shadowInk.withValues(
                              alpha: (currentTheme.isLight ? 0.07 : 0.28) *
                                  pack.shadowStrength,
                            ),
                            blurRadius: 24,
                            offset: const Offset(0, 8),
                          ),
                        ],
                ),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Center(
                        child: Container(
                          width: 36,
                          height: 3.5,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(99),
                            color: currentTheme.textSecondary.withValues(
                              alpha: 0.34,
                            ),
                          ),
                        ),
                      ),
                      SizedBox(height: ultraCompact ? 8 : 12),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '管理分类',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: currentTheme.textPrimary,
                                    fontSize: ultraCompact ? 16.0 : 17.5,
                                  ),
                                ),
                                if (!ultraCompact) ...<Widget>[
                                  const SizedBox(height: 2),
                                  Text(
                                    '自由增删、重命名或拖动排序，删除分类不会删相册',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: currentTheme.textSecondary,
                                      fontSize: 11.2,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Semantics(
                            button: true,
                            label: '关闭管理分类',
                            child: SpringPressable(
                              key: const Key('category_manager_close_btn'),
                              onTap: () => Navigator.of(context).pop(),
                              borderRadius: pack.controlPillRadius,
                              rippleColor: currentTheme.accent,
                              child: Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    pack.controlPillRadius,
                                  ),
                                  color: currentTheme.paperFrameBg,
                                  border: Border.all(
                                    color: currentTheme.cardBorderColor,
                                    width: pack.cardBorderWidth,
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
                        ],
                      ),
                      SizedBox(height: ultraCompact ? 8 : 14),
                      // 顶部新增输入行
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: TextField(
                              key: const Key('category_add_input'),
                              controller: _addCtrl,
                              textInputAction: TextInputAction.done,
                              onSubmitted: (_) => _submitNewCategory(),
                              onChanged: (_) {
                                if (_errorText != null) {
                                  setState(() => _errorText = null);
                                }
                              },
                              style: ThemeTypography.bodyStyle(
                                color: currentTheme.textPrimary,
                                fontSize: 14,
                              ),
                              cursorColor: currentTheme.accent,
                              decoration: InputDecoration(
                                isDense: true,
                                filled: true,
                                fillColor: currentTheme.surfaceSecondary
                                    .withValues(alpha: 0.72),
                                hintText: '输入新分类名称…',
                                hintStyle: ThemeTypography.metaStyle(
                                  color: currentTheme.textSecondary,
                                  fontSize: 13,
                                ),
                                contentPadding: EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: ultraCompact ? 8 : 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: currentTheme.cardBorderColor,
                                    width: pack.cardBorderWidth,
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: currentTheme.cardBorderColor,
                                    width: pack.cardBorderWidth,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: currentTheme.accent,
                                    width: 1.0,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SpringPressable(
                            key: const Key('category_add_submit'),
                            onTap: _submitNewCategory,
                            borderRadius: pack.controlPillRadius,
                            rippleColor: currentTheme.accent,
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: ultraCompact ? 8 : 10,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  pack.controlPillRadius,
                                ),
                                color: currentTheme.controlActiveBg,
                              ),
                              child: Text(
                                '添加',
                                style: ThemeTypography.metaStyle(
                                  color: currentTheme.controlActiveFg,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_errorText != null) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          _errorText!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: currentTheme.dangerColor,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                      SizedBox(height: ultraCompact ? 8 : 12),
                      if (categories.isEmpty)
                        Flexible(
                          child: SingleChildScrollView(
                            physics: const BouncingScrollPhysics(),
                            child: Container(
                              key: const Key('category_manager_empty'),
                              padding: EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: ultraCompact ? 14 : 22,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(16),
                                color: currentTheme.paperFrameBg,
                                border: Border.all(
                                  color: currentTheme.cardBorderColor,
                                  width: pack.cardBorderWidth,
                                ),
                              ),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.folder_open_rounded,
                                    size: ultraCompact ? 22 : 26,
                                    color: currentTheme.textSecondary,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    '暂无自定义分类，所有相册都会展示在「全部」里',
                                    textAlign: TextAlign.center,
                                    style: ThemeTypography.metaStyle(
                                      color: currentTheme.textSecondary,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        )
                      else
                        Flexible(
                          child: SizedBox(
                            height: mathMinBoundedListHeight(
                              availableH: availableH,
                              itemCount: categories.length,
                              ultraCompact: ultraCompact,
                              hasError: _errorText != null,
                            ),
                            child: ReorderableListView.builder(
                              buildDefaultDragHandles: false,
                              physics: const BouncingScrollPhysics(),
                              itemCount: categories.length,
                              onReorderItem: (oldIndex, newIndex) {
                                V3HapticsBridge.trigger('light_tap');
                                final adjusted = newIndex > oldIndex
                                    ? newIndex + 1
                                    : newIndex;
                                store.reorderCategories(oldIndex, adjusted);
                              },
                              proxyDecorator: (child, index, animation) {
                                return Material(
                                  type: MaterialType.transparency,
                                  child: child,
                                );
                              },
                              itemBuilder: (context, index) {
                                final cat = categories[index];
                                final count =
                                    store.albumsForCategory(cat).length;
                                return Container(
                                  key: ValueKey<String>('cat_mgr_row_$cat'),
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.fromLTRB(
                                    14,
                                    9,
                                    8,
                                    9,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(15),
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
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          mainAxisSize: MainAxisSize.min,
                                          children: <Widget>[
                                            Text(
                                              cat,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.bodyStyle(
                                                color: currentTheme.textPrimary,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            Text(
                                              '$count 本相册',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.metaStyle(
                                                color:
                                                    currentTheme.textSecondary,
                                                fontSize: 11,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        key: Key('category_rename_$cat'),
                                        tooltip: '重命名 $cat',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () =>
                                            _handleRename(cat, currentTheme),
                                        icon: Icon(
                                          Icons.edit_outlined,
                                          size: 18,
                                          color: currentTheme.textSecondary,
                                        ),
                                      ),
                                      IconButton(
                                        key: Key('category_delete_$cat'),
                                        tooltip: '删除 $cat',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () => _handleDelete(
                                          cat,
                                          count,
                                          currentTheme,
                                        ),
                                        icon: Icon(
                                          Icons.delete_outline_rounded,
                                          size: 18,
                                          color: currentTheme.dangerColor,
                                        ),
                                      ),
                                      ReorderableDragStartListener(
                                        key: Key('category_drag_$cat'),
                                        index: index,
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 6,
                                          ),
                                          child: Icon(
                                            Icons.drag_handle_rounded,
                                            size: 20,
                                            color: currentTheme.textSecondary,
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
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  double mathMinBoundedListHeight({
    required double availableH,
    required int itemCount,
    required bool ultraCompact,
    required bool hasError,
  }) {
    final double headerAllowance =
        (ultraCompact ? 112.0 : 158.0) + (hasError ? 24.0 : 0.0);
    final double maxList =
        (availableH - headerAllowance).clamp(48.0, availableH);
    final double estimatedNeeded = itemCount * 68.0;
    return estimatedNeeded < maxList ? estimatedNeeded : maxList;
  }
}
