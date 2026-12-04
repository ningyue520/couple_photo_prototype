import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../theme/app_theme.dart';
import '../utils/image_providers.dart';
import 'anniversary_date_picker.dart';
import 'create_album_sheet.dart';
import 'glass_toast.dart';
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
  bool spaceSaver = false,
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
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      var popped = false;
      void popChoice(String value) {
        if (popped || ModalRoute.of(sheetCtx)?.isCurrent != true) return;
        popped = true;
        Navigator.of(sheetCtx).pop(value);
      }

      final maxSheetHeight =
          (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(240.0, 520.0);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: LiquidGlassContainer(
              theme: theme,
              fillColor: theme.glassFillElevated,
              borderRadius: 24,
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 10),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              '收录新照片',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTheme.chapterQuoteStyle.copyWith(
                                color: theme.textPrimary,
                                fontSize: 16,
                              ),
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
                        onTap: () => popChoice('recover'),
                      ),
                    _SheetOptionRow(
                      icon: Icons.photo_library_outlined,
                      title: '从手机相册选择（支持多选）',
                      theme: theme,
                      onTap: () => popChoice('pick'),
                    ),
                    _SheetOptionRow(
                      icon: Icons.photo_camera_outlined,
                      title: '拍一张立刻收录',
                      theme: theme,
                      onTap: () => popChoice('camera'),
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

  if (choice == null || !context.mounted) return const [];

  MediaImportResult? result;
  if (choice == 'pick') {
    result = await _runImportWithProgress(
      context,
      theme: theme,
      service: service,
      action: () => service.pickPhotosDetailed(spaceSaver: spaceSaver),
    );
  } else if (choice == 'camera') {
    result = await _runImportWithProgress(
      context,
      theme: theme,
      service: service,
      action: service.capturePhotoDetailed,
    );
  } else if (choice == 'recover') {
    result = previousImport;
  }
  if (result == null || !context.mounted) return const [];
  final message = formatImportStatusMessage(result);
  if (message != null) {
    GlassToast.show(
      context,
      message,
      theme: theme,
      icon: result.status == MediaImportStatus.failure
          ? Icons.error_outline_rounded
          : Icons.info_outline_rounded,
      duration: const Duration(milliseconds: 2400),
    );
  }
  return result.photos;
}

/// 格式化照片导入结果摘要文案，覆盖全部失败与部分失败/中断的中文原因明细。
String? formatImportStatusMessage(MediaImportResult result) {
  switch (result.status) {
    case MediaImportStatus.failure:
      return _formatImportFailureMessage(result);
    case MediaImportStatus.partial:
      final reasons = _describeImportFailureReasons(result.failureReasons);
      if (reasons.isNotEmpty) {
        return '已读取 ${result.photos.length} 张，${result.failureCount} 张未能导入（${reasons.join('、')}）。';
      }
      return '已读取 ${result.photos.length} 张，${result.failureCount} 张未能导入。';
    case MediaImportStatus.cancelled:
    case MediaImportStatus.success:
      return null;
  }
}

List<String> _describeImportFailureReasons(List<String> failureReasons) {
  const priority = <String>[
    'interrupted',
    'invalid_image',
    'open_failed',
    'selection_limit',
    'missing_file',
    'copy_failed',
    'commit_failed',
    'busy',
    'unavailable',
    'missing_data',
  ];
  final reasonSet = failureReasons.toSet();
  final descriptions = <String>[];
  void addOnce(String text) {
    if (!descriptions.contains(text)) {
      descriptions.add(text);
    }
  }

  for (final code in priority) {
    if (!reasonSet.contains(code)) continue;
    switch (code) {
      case 'interrupted':
        addOnce('导入中途中断');
      case 'invalid_image':
        addOnce('包含损坏或无法识别的图片');
      case 'open_failed':
        addOnce('部分照片无法读取（可能尚未下载至本机）');
      case 'selection_limit':
        addOnce('超出单次 30 张上限');
      case 'missing_file':
        addOnce('部分暂存文件缺失');
      case 'copy_failed':
      case 'commit_failed':
        addOnce('写入本地副本失败');
      case 'busy':
      case 'unavailable':
      case 'missing_data':
        addOnce('系统相册或相机暂不可用');
    }
    if (descriptions.length >= 2) break;
  }
  return descriptions;
}

String _formatImportFailureMessage(MediaImportResult result) {
  final reasons = result.failureReasons;
  if (reasons.contains('selection_limit')) {
    return '单次最多收录 30 张照片，部分未能导入，请分批选择。';
  }
  if (reasons.contains('open_failed')) {
    return '部分照片无法读取（可能尚未下载至本机），请重试。';
  }
  if (reasons.contains('invalid_image')) {
    return '所选文件包含无法识别的图片格式，请重试。';
  }
  if (reasons.contains('interrupted')) {
    return '导入中途中断，请重试。';
  }
  if (reasons.contains('missing_file')) {
    return '暂存照片文件已缺失，请重新选择。';
  }
  if (reasons.contains('copy_failed') || reasons.contains('commit_failed')) {
    return '本地照片写入失败，请检查存储空间后重试。';
  }
  if (reasons.contains('busy')) {
    return '当前有照片正在导入处理中，请稍候再试。';
  }
  if (reasons.contains('unavailable') || reasons.contains('missing_data')) {
    return '系统相册或相机暂不可用，请重试。';
  }
  return '照片导入失败，请重试。';
}

Future<MediaImportResult> _runImportWithProgress(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required MediaImportService service,
  required Future<MediaImportResult> Function() action,
}) async {
  MediaImportProgress? latestProgress;
  var finished = false;
  var inserted = false;
  var removed = false;
  OverlayEntry? overlayEntry;
  StreamSubscription<MediaImportProgress>? sub;

  void removeOverlaySafely() {
    if (!inserted || removed) return;
    removed = true;
    final entry = overlayEntry;
    overlayEntry = null;
    if (entry != null) {
      try {
        entry.remove();
      } catch (_) {}
      try {
        entry.dispose();
      } catch (_) {}
    }
  }

  sub = service.watchImportProgress().listen((progress) {
    if (finished || removed || !context.mounted) return;
    latestProgress = progress;
    final isTerminal = progress.total > 0 && progress.processed >= progress.total;
    final currentEntry = overlayEntry;
    if (currentEntry == null) {
      if (isTerminal) return;
      final overlay = Overlay.maybeOf(context, rootOverlay: true);
      if (overlay == null || !overlay.mounted) return;
      final newEntry = OverlayEntry(
        builder: (_) {
          if (finished || removed) return const SizedBox.shrink();
          return Stack(
            children: <Widget>[
              const Positioned.fill(
                child: ModalBarrier(dismissible: false, color: Colors.black54),
              ),
              Material(
                type: MaterialType.transparency,
                child: Center(
                  child: _ImportProgressDialog(
                    theme: theme,
                    progress: latestProgress,
                  ),
                ),
              ),
            ],
          );
        },
      );
      overlayEntry = newEntry;
      inserted = true;
      overlay.insert(newEntry);
    } else if (currentEntry.mounted) {
      currentEntry.markNeedsBuild();
    }
  });

  try {
    return await action();
  } finally {
    finished = true;
    removeOverlaySafely();
    final activeSub = sub;
    try {
      unawaited(activeSub.cancel().catchError((Object _) {}));
    } catch (_) {}
  }
}

class _ImportProgressDialog extends StatelessWidget {
  const _ImportProgressDialog({
    required this.theme,
    required this.progress,
  });

  final AdaptivePhotoTheme theme;
  final MediaImportProgress? progress;

  @override
  Widget build(BuildContext context) {
    final processed = progress?.processed ?? 0;
    final total = progress?.total ?? 0;
    final failed = progress?.failed ?? 0;
    final summary = total > 0 ? '已收录 $processed / $total' : '正在读取照片…';
    final detail = failed > 0 ? '$summary · $failed 张未能读取' : summary;
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 34),
      child: LiquidGlassContainer(
        theme: theme,
        fillColor: theme.glassFillElevated,
        borderRadius: 24,
        blurSigma: 12,
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '正在收录照片',
              style: AppTheme.chapterQuoteStyle.copyWith(
                fontSize: 16.5,
                color: theme.textPrimary,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              detail,
              style: AppTheme.secondaryMetaStyle.copyWith(
                fontSize: 12.5,
                color: theme.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                minHeight: 5,
                value: total > 0 ? progress?.fraction : null,
                backgroundColor: theme.dividerColor,
                color: theme.accent,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool> saveImportedPhotos(
  BuildContext context,
  AlbumLibraryStore store,
  List<ImportedPhotoRecord> records, {
  AdaptivePhotoTheme? theme,
}) async {
  try {
    await store.flushChanges();
    if (!records.every((photo) => store.containsPhotoPath(photo.path))) {
      throw StateError('Missing an imported photo reference');
    }
  } catch (_) {
    if (context.mounted) {
      GlassToast.show(
        context,
        '照片尚未保存，可从「继续上次导入」重试。',
        theme: theme ?? AdaptivePhotoTheme.fallbackDark,
        icon: Icons.warning_amber_rounded,
        duration: const Duration(milliseconds: 2200),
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
  late String _dateLabel;
  late String _timeLabel;
  late bool _dateOrTimeEdited;

  @override
  void initState() {
    super.initState();
    _captionCtrl = TextEditingController(text: widget.entry.photo.caption);
    _locationCtrl = TextEditingController(text: widget.entry.photo.location);
    _dateLabel = widget.entry.photo.dateLabel;
    _timeLabel = widget.entry.photo.timeLabel;
    _dateOrTimeEdited = false;
  }

  @override
  void dispose() {
    _captionCtrl.dispose();
    _locationCtrl.dispose();
    super.dispose();
  }

  DateTime _parseDateLabel(String raw) {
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
    return DateTime.now();
  }

  TimeOfDay _parseTimeLabel(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length == 2) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h != null && h >= 0 && h <= 23 && m != null && m >= 0 && m <= 59) {
        return TimeOfDay(hour: h, minute: m);
      }
    }
    return const TimeOfDay(hour: 12, minute: 0);
  }

  Future<void> _pickPhotoDate() async {
    final now = DateTime.now();
    final initial = _parseDateLabel(_dateLabel);
    final picked = await showAnniversaryDatePickerDialog(
      context,
      initialDate: initial,
      firstDate: DateTime(1970, 1, 1),
      lastDate: DateTime(now.year + 2, 12, 31),
      theme: widget.theme,
      headerTitle: '选择拍摄日期',
    );
    if (picked != null && mounted) {
      final formatted =
          '${picked.year.toString().padLeft(4, '0')}.'
          '${picked.month.toString().padLeft(2, '0')}.'
          '${picked.day.toString().padLeft(2, '0')}';
      setState(() {
        _dateLabel = formatted;
        _dateOrTimeEdited = true;
      });
    }
  }

  Future<void> _pickPhotoTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _parseTimeLabel(_timeLabel),
    );
    if (picked != null && mounted) {
      final hh = picked.hour.toString().padLeft(2, '0');
      final mm = picked.minute.toString().padLeft(2, '0');
      setState(() {
        _timeLabel = '$hh:$mm';
        _dateOrTimeEdited = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final isUnknownTime = widget.entry.photo.takenTimeSource == 'unknown';
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 22),
      child: LiquidGlassContainer(
        theme: theme,
        fillColor: theme.glassFillElevated,
        borderRadius: 24,
        blurSigma: 12,
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
        child: SingleChildScrollView(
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
              const SizedBox(height: 14),
              Text(
                '拍摄日期与时间',
                style: TextStyle(fontSize: 12, color: theme.textSecondary),
              ),
              const SizedBox(height: 6),
              Row(
                children: <Widget>[
                  Expanded(
                    flex: 3,
                    child: SpringPressable(
                      onTap: _pickPhotoDate,
                      borderRadius: 12,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 9,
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
                              size: 15,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                _dateLabel,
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
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: SpringPressable(
                      onTap: _pickPhotoTime,
                      borderRadius: 12,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(12),
                          color: theme.cardSurfaceBg,
                          border: Border.all(color: theme.cardBorderColor),
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              Icons.schedule_rounded,
                              size: 15,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _timeLabel,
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
                ],
              ),
              if (isUnknownTime && !_dateOrTimeEdited) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  '时间未识别，可手动修正',
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    fontSize: 11.5,
                    color: theme.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      Navigator.of(context).pop();
                    },
                    child: Text(
                      '取消',
                      style: TextStyle(color: theme.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      widget.libraryStore.updatePhotoMeta(
                        albumId: widget.entry.album.albumId,
                        photoId: widget.entry.photo.id,
                        caption: _captionCtrl.text,
                        location: _locationCtrl.text,
                        dateLabel: _dateOrTimeEdited ? _dateLabel : null,
                        timeLabel: _dateOrTimeEdited ? _timeLabel : null,
                        takenTimeSource: _dateOrTimeEdited ? 'manual' : null,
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
      ),
    );
  }
}

/// 批量修改选中照片的地点与拍摄日期（留空保持原值；改日期时保留每张照片原本时刻）。
Future<({String? location, String? dateLabel})?> showBatchEditPhotosMetaDialog(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required int selectedCount,
  String? initialDateLabel,
}) {
  return showDialog<({String? location, String? dateLabel})>(
    context: context,
    builder: (dialogCtx) => _BatchEditPhotoMetaDialog(
      theme: theme,
      selectedCount: selectedCount,
      initialDateLabel: initialDateLabel,
    ),
  );
}

class _BatchEditPhotoMetaDialog extends StatefulWidget {
  const _BatchEditPhotoMetaDialog({
    required this.theme,
    required this.selectedCount,
    this.initialDateLabel,
  });

  final AdaptivePhotoTheme theme;
  final int selectedCount;
  final String? initialDateLabel;

  @override
  State<_BatchEditPhotoMetaDialog> createState() =>
      _BatchEditPhotoMetaDialogState();
}

class _BatchEditPhotoMetaDialogState extends State<_BatchEditPhotoMetaDialog> {
  late final TextEditingController _locationCtrl;
  String? _selectedDateLabel;

  @override
  void initState() {
    super.initState();
    _locationCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _locationCtrl.dispose();
    super.dispose();
  }

  DateTime _seedDate() {
    final raw = _selectedDateLabel ?? widget.initialDateLabel;
    if (raw != null) {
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
    }
    return DateTime.now();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showAnniversaryDatePickerDialog(
      context,
      initialDate: _seedDate(),
      firstDate: DateTime(1970, 1, 1),
      lastDate: DateTime(now.year + 2, 12, 31),
      theme: widget.theme,
      headerTitle: '选择统一拍摄日期',
    );
    if (picked != null && mounted) {
      setState(() {
        _selectedDateLabel =
            '${picked.year.toString().padLeft(4, '0')}.'
            '${picked.month.toString().padLeft(2, '0')}.'
            '${picked.day.toString().padLeft(2, '0')}';
      });
    }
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
        blurSigma: 12,
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 18),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '批量整理（${widget.selectedCount} 张）',
                style: AppTheme.chapterQuoteStyle.copyWith(
                  fontSize: 17,
                  color: theme.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '留空项保持原值；修改日期时保留每张照片原本时刻',
                style: AppTheme.secondaryMetaStyle.copyWith(
                  fontSize: 11.5,
                  color: theme.textSecondary,
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _locationCtrl,
                style: AppTheme.bodyStyle.copyWith(color: theme.textPrimary),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  labelText: '统一地点（如：青岛海边）',
                  hintText: '不修改请留空',
                  hintStyle: TextStyle(
                    color: theme.textSecondary.withValues(alpha: 0.6),
                    fontSize: 13,
                  ),
                  labelStyle: TextStyle(
                    color: theme.textSecondary,
                    fontSize: 13,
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
              Text(
                '统一拍摄日期',
                style: TextStyle(fontSize: 12, color: theme.textSecondary),
              ),
              const SizedBox(height: 6),
              Row(
                children: <Widget>[
                  Expanded(
                    child: SpringPressable(
                      onTap: _pickDate,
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
                                _selectedDateLabel ?? '不修改日期（点此选择）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _selectedDateLabel != null
                                      ? theme.textPrimary
                                      : theme.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (_selectedDateLabel != null) ...<Widget>[
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: '清除所选日期',
                      onPressed: () =>
                          setState(() => _selectedDateLabel = null),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      Navigator.of(context).pop();
                    },
                    child: Text(
                      '取消',
                      style: TextStyle(color: theme.textSecondary),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      final loc = _locationCtrl.text.trim();
                      Navigator.of(context).pop((
                        location: loc.isEmpty ? null : loc,
                        dateLabel: _selectedDateLabel,
                      ));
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
                        '应用',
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
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      var popped = false;
      void popTarget(String albumId) {
        if (popped || ModalRoute.of(sheetCtx)?.isCurrent != true) return;
        popped = true;
        Navigator.of(sheetCtx).pop(albumId);
      }

      final maxSheetHeight =
          (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(240.0, 560.0);
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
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
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.chapterQuoteStyle.copyWith(
                              fontSize: 16,
                              color: theme.textPrimary,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () async {
                            if (popped ||
                                ModalRoute.of(sheetCtx)?.isCurrent != true) {
                              return;
                            }
                            final created = await showCreateOrEditAlbumSheet(
                              sheetCtx,
                              libraryStore: libraryStore,
                              theme: theme,
                            );
                            if (created != null && sheetCtx.mounted) {
                              popTarget(created.albumId);
                            }
                          },
                          icon: Icon(Icons.add_rounded,
                              size: 18, color: theme.accent),
                          label: Text(
                            '新建相册',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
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
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: candidates.length,
                        itemBuilder: (context, index) {
                          final target = candidates[index];
                          final cover = target.coverPhotoOrNull;
                          return InkWell(
                            onTap: () => popTarget(target.albumId),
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
                                              image: PhotoImageProviders
                                                  .stillForTier(
                                                cover.assetPath,
                                                tier: PhotoDecodeTier.microGrid,
                                                logicalScreenWidth: 360,
                                                devicePixelRatio: 2,
                                                isAnimated:
                                                    cover.isAnimatedImage,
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
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: AppTheme.bodyStyle.copyWith(
                                            color: theme.textPrimary,
                                          ),
                                        ),
                                        Text(
                                          target.category.trim().isNotEmpty
                                              ? '${target.category} · ${target.photos.length} 张'
                                              : '${target.photos.length} 张',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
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
  Iterable<String>? existingNames,
}) async {
  final result = await showDialog<String>(
    context: context,
    builder: (dialogCtx) => _CategoryNameDialog(
      theme: theme,
      title: title,
      initialValue: initialValue,
      existingNames: existingNames?.toSet(),
    ),
  );
  return (result != null && result.isNotEmpty) ? result : null;
}

class _CategoryNameDialog extends StatefulWidget {
  const _CategoryNameDialog({
    required this.theme,
    required this.title,
    required this.initialValue,
    this.existingNames,
  });

  final AdaptivePhotoTheme theme;
  final String title;
  final String initialValue;
  final Set<String>? existingNames;

  @override
  State<_CategoryNameDialog> createState() => _CategoryNameDialogState();
}

class _CategoryNameDialogState extends State<_CategoryNameDialog> {
  late final TextEditingController _ctrl;
  String? _errorText;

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

  void _confirm() {
    final trimmed = _ctrl.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = '请输入分类名称');
      return;
    }
    if (trimmed == '全部') {
      setState(() => _errorText = '「全部」为默认总览，不能作为分类名');
      return;
    }
    final existing = widget.existingNames;
    if (existing != null &&
        trimmed != widget.initialValue.trim() &&
        existing.contains(trimmed)) {
      setState(() => _errorText = '「$trimmed」分类已存在');
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop(trimmed);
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
        borderRadius: theme.cardRadius,
        blurSigma: 12,
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 16),
        child: SingleChildScrollView(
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
                onChanged: (_) {
                  if (_errorText != null) {
                    setState(() => _errorText = null);
                  }
                },
                onSubmitted: (_) => _confirm(),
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
              if (_errorText != null) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  _errorText!,
                  style: TextStyle(
                    color: theme.dangerColor,
                    fontSize: 11.5,
                  ),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  TextButton(
                    onPressed: () {
                      if (ModalRoute.of(context)?.isCurrent != true) return;
                      Navigator.of(context).pop();
                    },
                    child: Text('取消', style: TextStyle(color: theme.textSecondary)),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    onTap: _confirm,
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
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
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
                  hintText: '我 & 你',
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
                        final today = DateTime(now.year, now.month, now.day);
                        final initial = _parseInitialDate(_dateText);
                        final firstDate = DateTime(2000, 1, 1);
                        final lastDate =
                            initial.isAfter(today) ? initial : today;
                        final picked = await showAnniversaryDatePickerDialog(
                          context,
                          initialDate: initial,
                          firstDate: firstDate,
                          lastDate: lastDate,
                          theme: theme,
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
                    onPressed: _saving
                        ? null
                        : () {
                            if (ModalRoute.of(context)?.isCurrent != true) {
                              return;
                            }
                            Navigator.of(context).pop();
                          },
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
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTheme.bodyStyle.copyWith(
                  color: theme.textPrimary,
                  fontSize: 15,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
