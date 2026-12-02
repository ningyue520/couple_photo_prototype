import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import 'create_album_sheet.dart';
import 'liquid_glass.dart';
import 'spring_pressable.dart';

Future<bool> performAlbumDeletion(
  BuildContext context,
  AlbumLibraryStore store,
  Future<void> Function() delete,
) async {
  try {
    await delete();
    return true;
  } on AlbumDeletionException catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error.committed ? '删除已保存，照片文件待清理。' : '删除尚未保存，照片文件已保留。',
          ),
          action: SnackBarAction(
            label: '重试',
            onPressed: () => unawaited(
              performAlbumDeletion(context, store, store.retryPendingDeletion),
            ),
          ),
        ),
      );
    }
    return error.committed;
  } on ArgumentError {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('照片列表已变化，请重新选择后删除。')),
      );
    }
    return false;
  }
}

/// 弹出「导入照片」选项：从系统相册多选或系统相机直拍。
Future<List<ImportedPhotoRecord>> showImportPhotosSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
}) async {
  final service = MediaImportService.instance;
  MediaImportResult? recovered;
  try {
    final pending = await service.listPendingImports();
    recovered = pending.where((result) => result.photos.isNotEmpty).firstOrNull;
  } on PlatformException {
    // A fresh import can still succeed if recovery is unavailable.
  } on FormatException {
    // Malformed recovery records are preserved by the native side.
  }
  if (!context.mounted) return const [];
  final previousImport = recovered;
  V3HapticsBridge.trigger('light_tap');
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: LiquidGlassContainer(
            theme: theme,
            fillColor: theme.glassFillElevated,
            borderRadius: 24,
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                  child: Row(
                    children: <Widget>[
                      Text(
                        '收录新照片',
                        style: AppTheme.chapterQuoteStyle.copyWith(
                          color: theme.textPrimary,
                          fontSize: 16,
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),
                if (previousImport != null)
                  _SheetOptionRow(
                    icon: Icons.history_rounded,
                    title: '继续上次导入（${previousImport.photos.length} 张）',
                    theme: theme,
                    onTap: () => Navigator.of(sheetCtx).pop('recover'),
                  ),
                _SheetOptionRow(
                  icon: Icons.photo_library_outlined,
                  title: '从手机相册选择（支持多选）',
                  theme: theme,
                  onTap: () => Navigator.of(sheetCtx).pop('pick'),
                ),
                _SheetOptionRow(
                  icon: Icons.photo_camera_outlined,
                  title: '拍一张立刻收录',
                  theme: theme,
                  onTap: () => Navigator.of(sheetCtx).pop('camera'),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  final result = switch (choice) {
    'pick' => await service.pickPhotosDetailed(),
    'camera' => await service.capturePhotoDetailed(),
    'recover' => previousImport,
    _ => null,
  };
  if (result == null || !context.mounted) return const [];
  final message = switch (result.status) {
    MediaImportStatus.failure => '照片导入失败，请重试。',
    MediaImportStatus.partial => '已读取 ${result.photos.length} 张，${result.failureCount} 张未能导入。',
    _ => null,
  };
  if (message != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
  return result.photos;
}

Future<bool> saveImportedPhotos(
  BuildContext context,
  AlbumLibraryStore store,
  List<ImportedPhotoRecord> records,
) async {
  try {
    await store.flushChanges();
    if (!records.every((photo) => store.containsPhotoPath(photo.path))) {
      throw StateError('Missing an imported photo reference');
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('照片尚未保存，可从「继续上次导入」重试。')),
      );
    }
    return false;
  }
  final operationIds = records.map((photo) => photo.operationId).nonNulls.toSet();
  for (final id in operationIds) {
    await MediaImportService.instance.acknowledgeImport(id);
  }
  return true;
}

/// 编辑单张照片的心情短句与地点。
Future<void> showEditPhotoMetaDialog(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required LibraryPhotoEntry entry,
  required AdaptivePhotoTheme theme,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogCtx) => _EditPhotoMetaDialog(
      libraryStore: libraryStore,
      entry: entry,
      theme: theme,
    ),
  );
}

class _EditPhotoMetaDialog extends StatefulWidget {
  const _EditPhotoMetaDialog({
    required this.libraryStore,
    required this.entry,
    required this.theme,
  });

  final AlbumLibraryStore libraryStore;
  final LibraryPhotoEntry entry;
  final AdaptivePhotoTheme theme;

  @override
  State<_EditPhotoMetaDialog> createState() => _EditPhotoMetaDialogState();
}

class _EditPhotoMetaDialogState extends State<_EditPhotoMetaDialog> {
  late final TextEditingController _captionCtrl;
  late final TextEditingController _locationCtrl;

  @override
  void initState() {
    super.initState();
    _captionCtrl = TextEditingController(text: widget.entry.photo.caption);
    _locationCtrl = TextEditingController(text: widget.entry.photo.location);
  }

  @override
  void dispose() {
    _captionCtrl.dispose();
    _locationCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22),
      child: LiquidGlassContainer(
        theme: theme,
        fillColor: theme.glassFillElevated,
        borderRadius: 24,
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '编辑照片故事',
              style: AppTheme.chapterQuoteStyle.copyWith(
                fontSize: 17,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _captionCtrl,
              style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
              cursorColor: theme.accent,
              decoration: InputDecoration(
                labelText: '心情短句',
                labelStyle: TextStyle(color: theme.textSecondary, fontSize: 13),
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.dividerColor),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.accent),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _locationCtrl,
              style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
              cursorColor: theme.accent,
              decoration: InputDecoration(
                labelText: '地点名称',
                labelStyle: TextStyle(color: theme.textSecondary, fontSize: 13),
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.dividerColor),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.accent),
                ),
              ),
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(
                    '取消',
                    style: TextStyle(color: theme.textSecondary),
                  ),
                ),
                const SizedBox(width: 8),
                SpringPressable(
                  onTap: () {
                    widget.libraryStore.updatePhotoMeta(
                      albumId: widget.entry.album.albumId,
                      photoId: widget.entry.photo.id,
                      caption: _captionCtrl.text,
                      location: _locationCtrl.text,
                    );
                    Navigator.of(context).pop();
                  },
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.controlActiveBg,
                    ),
                    child: Text(
                      '保存',
                      style: TextStyle(
                        color: theme.controlActiveFg,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 选择目标相册以移动选中的照片（支持原地新建相册并直接移入）。
Future<String?> showMovePhotosSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  String? excludeAlbumId,
}) async {
  final candidates = libraryStore.albums
      .where((a) => a.albumId != excludeAlbumId)
      .toList(growable: false);

  return showModalBottomSheet<String>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: LiquidGlassContainer(
            theme: theme,
            fillColor: theme.glassFillElevated,
            borderRadius: 24,
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 6, 16, 10),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '移动到相册',
                          style: AppTheme.chapterQuoteStyle.copyWith(
                            fontSize: 16,
                            color: theme.textPrimary,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final created = await showCreateOrEditAlbumSheet(
                            sheetCtx,
                            libraryStore: libraryStore,
                            theme: theme,
                          );
                          if (created != null && sheetCtx.mounted) {
                            Navigator.of(sheetCtx).pop(created.albumId);
                          }
                        },
                        icon: Icon(Icons.add_rounded, size: 18, color: theme.accent),
                        label: Text(
                          '新建相册',
                          style: TextStyle(color: theme.accent, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),
                if (candidates.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      '还没有其他相册，点右上角新建一个吧',
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        color: theme.textSecondary,
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: candidates.length,
                      itemBuilder: (context, index) {
                        final target = candidates[index];
                        final cover = target.coverPhotoOrNull;
                        return InkWell(
                          onTap: () =>
                              Navigator.of(sheetCtx).pop(target.albumId),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 10,
                            ),
                            child: Row(
                              children: <Widget>[
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(8),
                                  child: SizedBox(
                                    width: 44,
                                    height: 44,
                                    child: cover != null
                                        ? Image(
                                            image: PhotoImageProviders.forTier(
                                              cover.assetPath,
                                              tier: PhotoDecodeTier.microGrid,
                                              logicalScreenWidth: 360,
                                              devicePixelRatio: 2,
                                            ),
                                            fit: BoxFit.cover,
                                          )
                                        : ColoredBox(
                                            color: theme.accentSoft,
                                            child: Icon(
                                              Icons.photo_album_outlined,
                                              size: 20,
                                              color: theme.accent,
                                            ),
                                          ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: <Widget>[
                                      Text(
                                        target.title,
                                        style: AppTheme.bodyStyle.copyWith(
                                          color: theme.textPrimary,
                                        ),
                                      ),
                                      Text(
                                        '${target.category} · ${target.photos.length} 张',
                                        style: AppTheme.secondaryMetaStyle
                                            .copyWith(
                                              fontSize: 11.5,
                                              color: theme.textSecondary,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  color: theme.textSecondary,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 新建或重命名分类弹窗。
Future<String?> showCategoryNameDialog(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  String title = '新建相册分类',
  String initialValue = '',
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (dialogCtx) => _CategoryNameDialog(
      theme: theme,
      title: title,
      initialValue: initialValue,
    ),
  );
  return (result != null && result.isNotEmpty) ? result : null;
}

class _CategoryNameDialog extends StatefulWidget {
  const _CategoryNameDialog({
    required this.theme,
    required this.title,
    required this.initialValue,
  });

  final AdaptivePhotoTheme theme;
  final String title;
  final String initialValue;

  @override
  State<_CategoryNameDialog> createState() => _CategoryNameDialogState();
}

class _CategoryNameDialogState extends State<_CategoryNameDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 26),
      child: LiquidGlassContainer(
        theme: theme,
        fillColor: theme.glassFillElevated,
        borderRadius: 24,
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              widget.title,
              style: AppTheme.chapterQuoteStyle.copyWith(
                fontSize: 16.5,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _ctrl,
              autofocus: true,
              style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
              cursorColor: theme.accent,
              decoration: InputDecoration(
                hintText: '如：胶片、演唱会、居家日常…',
                hintStyle: TextStyle(
                  color: theme.textSecondary.withValues(alpha: 0.65),
                  fontSize: 13.5,
                ),
                enabledBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.dividerColor),
                ),
                focusedBorder: UnderlineInputBorder(
                  borderSide: BorderSide(color: theme.accent),
                ),
              ),
            ),
            const SizedBox(height: 18),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text('取消', style: TextStyle(color: theme.textSecondary)),
                ),
                const SizedBox(width: 8),
                SpringPressable(
                  onTap: () => Navigator.of(context).pop(_ctrl.text.trim()),
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.controlActiveBg,
                    ),
                    child: Text(
                      '确定',
                      style: TextStyle(
                        color: theme.controlActiveFg,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 修改双人署名、在一起纪念日与专属画册签名弹窗。
Future<void> showCoupleLabelDialog(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
}) {
  return showDialog<void>(
    context: context,
    builder: (dialogCtx) => _CoupleProfileDialog(
      libraryStore: libraryStore,
      theme: theme,
    ),
  );
}

class _CoupleProfileDialog extends StatefulWidget {
  const _CoupleProfileDialog({
    required this.libraryStore,
    required this.theme,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme theme;

  @override
  State<_CoupleProfileDialog> createState() => _CoupleProfileDialogState();
}

class _CoupleProfileDialogState extends State<_CoupleProfileDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _sigCtrl;
  late String _dateText;
  bool _saving = false;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.libraryStore.coupleLabel);
    _sigCtrl = TextEditingController(text: widget.libraryStore.coupleSignature);
    _dateText = widget.libraryStore.anniversaryDate;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _sigCtrl.dispose();
    super.dispose();
  }

  DateTime _parseInitialDate(String raw) {
    final parts = raw.trim().split(RegExp(r'[./-]'));
    if (parts.length == 3) {
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      final d = int.tryParse(parts[2]);
      if (y != null &&
          m != null &&
          d != null &&
          m >= 1 &&
          m <= 12 &&
          d >= 1 &&
          d <= 31) {
        return DateTime(y, m, d);
      }
    }
    final now = DateTime.now();
    return DateTime(now.year - 1, now.month, now.day);
  }

  Future<void> _saveProfile() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final store = widget.libraryStore;
      store.updateCoupleProfile(
        coupleLabel: _nameCtrl.text,
        anniversaryDate: _dateText,
        signature: _sigCtrl.text,
      );
      await store.flushChanges();
      if (mounted) Navigator.of(context).pop();
    } on FormatException {
      if (mounted) setState(() => _saveError = '请选择有效的纪念日。');
    } catch (_) {
      if (mounted) setState(() => _saveError = '档案尚未保存，请重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final days = AlbumLibraryStore.civilDayCount(_dateText, DateTime.now());
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22),
      child: LiquidGlassContainer(
        theme: theme,
        fillColor: theme.glassFillElevated,
        borderRadius: 24,
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '双人档案与纪念日',
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 17,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                '使用 & 连接两位名字，翻面写悄悄话会自动同步切换署名',
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 12,
                  color: theme.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameCtrl,
                style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  labelText: '情侣署名',
                  labelStyle:
                      TextStyle(color: theme.textSecondary, fontSize: 12.5),
                  hintText: '小满 & 阿泽',
                  hintStyle: TextStyle(color: theme.textSecondary),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.accent),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '在一起的日子',
                style: TextStyle(
                  fontSize: 12,
                  color: theme.textSecondary,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: <Widget>[
                  Expanded(
                    child: SpringPressable(
                      onTap: () async {
                        final now = DateTime.now();
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: _parseInitialDate(_dateText),
                          firstDate: DateTime(2000, 1, 1),
                          lastDate: DateTime(now.year + 10, 12, 31),
                          builder: (pickerCtx, child) {
                            final base = theme.isLight
                                ? ThemeData.light(useMaterial3: true)
                                : ThemeData.dark(useMaterial3: true);
                            return Theme(
                              data: base.copyWith(
                                colorScheme: base.colorScheme.copyWith(
                                  primary: theme.controlActiveBg,
                                  onPrimary: theme.controlActiveFg,
                                ),
                              ),
                              child: child!,
                            );
                          },
                        );
                        if (picked != null && mounted) {
                          final formatted =
                              '${picked.year.toString().padLeft(4, '0')}.'
                              '${picked.month.toString().padLeft(2, '0')}.'
                              '${picked.day.toString().padLeft(2, '0')}';
                          setState(() => _dateText = formatted);
                        }
                      },
                      borderRadius: 12,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          color: theme.cardSurfaceBg,
                          border: Border.all(color: theme.cardBorderColor),
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.calendar_today_outlined,
                              size: 16,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _dateText.isEmpty
                                    ? '点此选择纪念日'
                                    : (days != null
                                          ? '$_dateText · 已相伴 $days 天'
                                          : _dateText),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_dateText.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '清除日期',
                      onPressed: () => setState(() => _dateText = ''),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _sigCtrl,
                maxLength: 32,
                style: AppTheme.bodyStyle.copyWith(
                  color: theme.textPrimary,
                  fontSize: 14,
                ),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  labelText: '专属画册签名',
                  labelStyle:
                      TextStyle(color: theme.textSecondary, fontSize: 12.5),
                  counterStyle: TextStyle(
                    fontSize: 11,
                    color: theme.textSecondary,
                  ),
                  enabledBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.dividerColor),
                  ),
                  focusedBorder: UnderlineInputBorder(
                    borderSide: BorderSide(color: theme.accent),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              if (_saveError case final error?) ...[
                Text(
                  error,
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: theme.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: _saving ? null : () => Navigator.of(context).pop(),
                    child: Text(
                      '取消',
                      style: TextStyle(color: theme.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: _saving ? null : _saveProfile,
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      child: Text(
                        _saving ? '保存中…' : '保存',
                        style: TextStyle(
                          color: theme.controlActiveFg,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SheetOptionRow extends StatelessWidget {
  const _SheetOptionRow({
    required this.icon,
    required this.title,
    required this.theme,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 21, color: theme.accent),
            const SizedBox(width: 14),
            Text(
              title,
              style: AppTheme.bodyStyle.copyWith(
                color: theme.textPrimary,
                fontSize: 15,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
