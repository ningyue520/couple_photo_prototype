import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/album_order_helper.dart';
import '../services/background_import_coordinator.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/import_triage_store.dart';
import '../services/media_import_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'anniversary_date_picker.dart';
import 'couple_anniversary_sheet.dart';
import 'create_album_sheet.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'lazy_layout_helpers.dart';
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
      final liveTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: store.effectiveGalleryTheme(),
        ambientTintEnabled: store.ambientTintEnabled,
      );
      GlassToast.show(
        context,
        error.committed ? '删除已保存，照片文件待清理。' : '删除尚未保存，照片文件已保留。',
        theme: liveTheme,
        icon: Icons.warning_amber_rounded,
        duration: const Duration(seconds: 4),
        actionLabel: '重试',
        onAction: () => unawaited(
          performAlbumDeletion(context, store, store.retryPendingDeletion),
        ),
      );
    }
    return error.committed;
  } on ArgumentError {
    if (context.mounted) {
      final liveTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: store.effectiveGalleryTheme(),
        ambientTintEnabled: store.ambientTintEnabled,
      );
      GlassToast.show(
        context,
        '照片列表已变化，请重新选择后删除。',
        theme: liveTheme,
        icon: Icons.info_outline_rounded,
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
  final scan = await service.listPendingImportsDetailed();
  if (!scan.readFailed) {
    recovered = scan.batches.where((result) {
      final batchOpId = result.operationId?.trim();
      if (batchOpId == null || batchOpId.isEmpty || result.photos.isEmpty) {
        return false;
      }
      return result.photos.every(
        (photo) => photo.operationId?.trim() == batchOpId,
      );
    }).firstOrNull;
  }
  if (!context.mounted) return const [];
  final previousImport = recovered;
  V3HapticsBridge.trigger('light_tap');
  final choice = await showGalleryModalSheet<String>(
    context: context,
    theme: theme,
    title: '收录新照片',
    maxHeightFactor: 0.72,
    contentPadding: EdgeInsets.zero,
    builder: (sheetCtx) {
      var popped = false;
      void popChoice(String value) {
        if (popped || ModalRoute.of(sheetCtx)?.isCurrent != true) return;
        popped = true;
        Navigator.of(sheetCtx).pop(value);
      }

      return SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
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
            const SizedBox(height: 8),
          ],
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
  if (!result.journalPersisted && result.photos.isNotEmpty) {
    return '已读取 ${result.photos.length} 张照片，但恢复日志未落盘，请确认存储空间后重试。';
  }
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
    'restore_pending',
    'restore_in_progress',
    'disk_full',
    'permission_denied',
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
      case 'restore_pending':
        addOnce('图库恢复尚未完成，请先在设置中核实保留的导入记录。如无核实入口，请重启应用');
      case 'restore_in_progress':
        addOnce('正在执行备份恢复，请稍候');
      case 'disk_full':
        addOnce('手机剩余存储空间不足');
      case 'permission_denied':
        addOnce('未获得相册或文件读取权限');
      case 'interrupted':
        addOnce('导入中途中断');
      case 'invalid_image':
        addOnce('包含损坏或无法识别的图片');
      case 'open_failed':
        addOnce('部分照片无法读取（可能尚未下载至本机）');
      case 'selection_limit':
        addOnce('超出单次 ${MediaImportService.maxImportBatchSize} 张上限');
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
  if (reasons.contains('restore_pending')) {
    return '图库恢复尚未完成，请先在设置中核实保留的导入记录。如无核实入口，请重启应用';
  }
  if (reasons.contains('restore_in_progress')) {
    return '正在执行备份恢复，请等待恢复完成后再导入照片。';
  }
  if (reasons.contains('disk_full')) {
    return '手机存储空间不足，无法完成导入，请清理少量空间后重试。';
  }
  if (reasons.contains('permission_denied')) {
    return '未获得照片读取权限，请在系统选择器中重新授权后重试。';
  }
  if (reasons.contains('selection_limit')) {
    return '单次最多收录 ${MediaImportService.maxImportBatchSize} 张照片，部分未能导入，请分批选择。';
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

class _ImportProgressPopEntry implements PopEntry<Object?> {
  _ImportProgressPopEntry({required this.onBlockedPop})
    : canPopNotifier = ValueNotifier<bool>(false);

  final VoidCallback onBlockedPop;

  @override
  final ValueNotifier<bool> canPopNotifier;

  @override
  // ignore: deprecated_member_use
  void onPopInvoked(bool didPop) {}

  @override
  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (!didPop) {
      onBlockedPop();
    }
  }

  void dispose() {
    canPopNotifier.dispose();
  }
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
  var lastBlockedToastMs = 0;
  OverlayEntry? overlayEntry;
  ModalRoute<dynamic>? lockedRoute;
  _ImportProgressPopEntry? popEntry;
  StreamSubscription<MediaImportProgress>? sub;

  void removeOverlaySafely() {
    final activePopEntry = popEntry;
    final activeRoute = lockedRoute;
    popEntry = null;
    lockedRoute = null;
    if (activePopEntry != null) {
      try {
        activeRoute?.unregisterPopEntry(activePopEntry);
      } catch (_) {}
      try {
        activePopEntry.dispose();
      } catch (_) {}
    }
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
      // 仅在进度遮罩实际挂载期间拦截宿主路由返回键，防止穿透退页导致遮罩冻结或吞图
      final route = ModalRoute.of(context);
      if (route != null) {
        final guard = _ImportProgressPopEntry(
          onBlockedPop: () {
            if (!context.mounted) return;
            final nowMs = DateTime.now().millisecondsSinceEpoch;
            if (nowMs - lastBlockedToastMs < 1200) return;
            lastBlockedToastMs = nowMs;
            GlassToast.show(
              context,
              '正在收录照片，请稍候',
              theme: theme,
              icon: Icons.hourglass_top_rounded,
            );
          },
        );
        lockedRoute = route;
        popEntry = guard;
        try {
          route.registerPopEntry(guard);
        } catch (_) {
          popEntry = null;
          lockedRoute = null;
          guard.dispose();
        }
      }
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 34, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 24,
          blurSigma: 12,
          enableBlur: false,
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 20),
          child: SingleChildScrollView(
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
  ImportTriageStore? triageStore,
}) async {
  if (GuestShowcaseLockController.instance.locked) return false;
  try {
    await store.flushChanges();
    if (GuestShowcaseLockController.instance.locked ||
        !store.isLoaded ||
        store.loadFailed ||
        store.isStorageFrozen ||
        store.hasUnpersistedChanges ||
        store.lastPersistenceErrorNotifier.value != null) {
      throw StateError('Imported photos were not durably saved');
    }
    final activeRecords = records
        .where((photo) => !store.isPhotoPathDeletedOrPending(photo.path))
        .toList(growable: false);
    if (activeRecords.isNotEmpty &&
        !activeRecords.every((photo) => store.containsPhotoPath(photo.path))) {
      throw StateError('Missing an imported photo reference');
    }
  } catch (_) {
    if (context.mounted && !GuestShowcaseLockController.instance.locked) {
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

  final groupedByOp = <String, List<ImportedPhotoRecord>>{};
  for (final photo in records) {
    final opId = photo.operationId?.trim();
    if (opId == null || opId.isEmpty) continue;
    groupedByOp.putIfAbsent(opId, () => <ImportedPhotoRecord>[]).add(photo);
  }

  final shouldPersistTriage = triageStore != null || store.usesDetailedStorage;
  final effectiveTriageStore = triageStore ?? ImportTriageStore.instance;
  final nowMs = DateTime.now().millisecondsSinceEpoch;

  var allConfirmed = true;
  for (final entry in groupedByOp.entries) {
    final opId = entry.key;
    final opRecords = entry.value;
    if (GuestShowcaseLockController.instance.locked ||
        store.hasUnpersistedChanges ||
        store.isStorageFrozen ||
        store.lastPersistenceErrorNotifier.value != null ||
        BackgroundImportCoordinator.instance.hasActiveOrQueuedWork) {
      allConfirmed = false;
      break;
    }

    // Verify ownership and collect attached photo IDs for this operation.
    final opPaths = opRecords
        .map((photo) => photo.path.trim())
        .where((path) => path.isNotEmpty)
        .toSet();
    final attachedIds = <String>[];
    final seenIds = <String>{};
    var ownershipConflict = false;
    for (final item in store.allPhotoEntries()) {
      final path = item.photo.assetPath.trim();
      if (!opPaths.contains(path)) continue;
      if (item.photo.id.startsWith('import:')) {
        final parts = item.photo.id.split(':');
        if (parts.length >= 3 && parts[1] != opId) {
          ownershipConflict = true;
          break;
        }
      }
      if (seenIds.add(item.photo.id)) {
        attachedIds.add(item.photo.id);
      }
    }
    if (ownershipConflict) {
      allConfirmed = false;
      continue;
    }

    if (shouldPersistTriage && attachedIds.isNotEmpty) {
      try {
        await effectiveTriageStore.recordOperationChunk(
          operationId: opId,
          createdAtMs: nowMs,
          photoIds: attachedIds,
        );
      } catch (_) {
        allConfirmed = false;
        continue;
      }
    }

    if (GuestShowcaseLockController.instance.locked) {
      allConfirmed = false;
      break;
    }
    final acked = await MediaImportService.instance
        .acknowledgeImport(opId)
        .catchError((Object _) => false);
    if (!acked) {
      allConfirmed = false;
    }
  }
  return allConfirmed;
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
    final theme = widget.theme;
    final pack = theme.pack;
    final picked = await showTimePicker(
      context: context,
      initialTime: _parseTimeLabel(_timeLabel),
      builder: (pickerCtx, child) {
        final brightness = theme.isLight ? Brightness.light : Brightness.dark;
        final colorScheme = theme.isLight
            ? ColorScheme.light(
                primary: pack.accent,
                onPrimary: pack.onAccent,
                surface: pack.paperSurface,
                onSurface: pack.textPrimary,
                secondary: pack.secondaryAccent,
                onSecondary: pack.onAccent,
              )
            : ColorScheme.dark(
                primary: pack.accent,
                onPrimary: pack.onAccent,
                surface: pack.paperSurface,
                onSurface: pack.textPrimary,
                secondary: pack.secondaryAccent,
                onSecondary: pack.onAccent,
              );
        return Theme(
          data: Theme.of(pickerCtx).copyWith(
            brightness: brightness,
            colorScheme: colorScheme,
            dialogTheme: DialogThemeData(
              backgroundColor: pack.paperSurface,
              surfaceTintColor: Colors.transparent,
            ),
            timePickerTheme: TimePickerThemeData(
              backgroundColor: pack.paperSurface,
              hourMinuteColor: pack.surfaceSecondary,
              hourMinuteTextColor: pack.textPrimary,
              dialBackgroundColor: pack.surfaceSecondary,
              dialHandColor: pack.accent,
              dialTextColor: pack.textPrimary,
              entryModeIconColor: pack.textSecondary,
              dayPeriodColor: pack.surfaceSecondary,
              dayPeriodTextColor: pack.textPrimary,
              helpTextStyle: TextStyle(color: pack.textSecondary),
            ),
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 24,
          blurSigma: 12,
          enableBlur: false,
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
                        caption: _captionCtrl.text == widget.entry.photo.caption
                            ? null : _captionCtrl.text,
                        location: _locationCtrl.text == widget.entry.photo.location
                            ? null : _locationCtrl.text,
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: 24,
          blurSigma: 12,
          enableBlur: false,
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
                    color: theme.inputHint(0.6),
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

  return showGalleryModalSheet<String>(
    context: context,
    theme: theme,
    maxHeightFactor: 0.78,
    contentPadding: EdgeInsets.zero,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) {
      final activeTheme = GalleryModalSheetScope.themeOf(sheetCtx) ?? theme;
      final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
        sheetCtx,
      );
      var popped = false;
      void popTarget([String? albumId]) {
        if (popped || ModalRoute.of(sheetCtx)?.isCurrent != true) return;
        popped = true;
        Navigator.of(sheetCtx).pop(albumId);
      }

      return Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              isDesktopModal ? 10 : 4,
              isDesktopModal ? 10 : 16,
              10,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '移动到相册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      fontSize: 16,
                      color: activeTheme.textPrimary,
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
                      theme: activeTheme,
                    );
                    if (created != null && sheetCtx.mounted) {
                      popTarget(created.albumId);
                    }
                  },
                  icon: Icon(
                    Icons.add_rounded,
                    size: 18,
                    color: activeTheme.accent,
                  ),
                  label: Text(
                    '新建相册',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: activeTheme.accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                if (isDesktopModal) ...<Widget>[
                  const SizedBox(width: 2),
                  Semantics(
                    button: true,
                    excludeSemantics: true,
                    label: '关闭移动到相册',
                    child: SpringPressable(
                      key: const Key('move_photos_sheet_close_btn'),
                      onTap: () => popTarget(),
                      borderRadius: 999,
                      rippleColor: activeTheme.accent,
                      child: SizedBox(
                        width: 44,
                        height: 44,
                        child: Center(
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: activeTheme.surfaceSecondary.withValues(
                                alpha: activeTheme.isLight ? 0.80 : 0.88,
                              ),
                              border: Border.all(
                                color: activeTheme.cardBorderColor,
                                width: 0.6,
                              ),
                            ),
                            child: Icon(
                              Icons.close_rounded,
                              size: 16,
                              color: activeTheme.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          Divider(height: 1, color: activeTheme.dividerColor),
          if (candidates.isEmpty)
            Flexible(
              child: GalleryEmptyState(
                theme: activeTheme,
                illustration: GalleryEmptyIllustration.albumFrame,
                title: '还没有其他相册',
                subtitle: '点右上角新建一个吧',
                privacyBadgeLabel: '相册仅存本机安全区',
              ),
            )
          else
            Flexible(
              child: BoundedLazyList(
                itemCount: candidates.length,
                estimatedItemExtent: 64,
                child: ListView.builder(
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
                                        image: PhotoImageProviders.stillForTier(
                                          cover.assetPath,
                                          tier: PhotoDecodeTier.microGrid,
                                          logicalScreenWidth: 360,
                                          devicePixelRatio:
                                              MediaQuery.devicePixelRatioOf(
                                                context,
                                              ),
                                          isAnimated: cover.isAnimatedImage,
                                        ),
                                        fit: BoxFit.cover,
                                        alignment: cover.smartAlignment,
                                      )
                                    : ColoredBox(
                                        color: activeTheme.accentSoft,
                                        child: Icon(
                                          Icons.photo_album_outlined,
                                          size: 20,
                                          color: activeTheme.accent,
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    target.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.bodyStyle(
                                      color: activeTheme.textPrimary,
                                      fontSize: 14.5,
                                    ),
                                  ),
                                  Text(
                                    target.category.trim().isNotEmpty
                                        ? '${target.category} · ${target.photos.length} 张'
                                        : '${target.photos.length} 张',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      fontSize: 11.5,
                                      color: activeTheme.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              color: activeTheme.textSecondary,
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          const SizedBox(height: 8),
        ],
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
      insetPadding: const EdgeInsets.symmetric(horizontal: 26, vertical: 16),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: LiquidGlassContainer(
          theme: theme,
          fillColor: theme.glassFillElevated,
          borderRadius: theme.cardRadius,
          blurSigma: 12,
          enableBlur: false,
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
                    color: theme.inputHint(0.65),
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
      ),
    );
  }
}

/// 兼容旧调用入口：打开瘦身版 B 轻分段半屏面板并默认停留在「我的档案 / 双人档案」页签。
Future<void> showCoupleLabelDialog(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  CoupleHubTab initialTab = CoupleHubTab.profile,
  bool isPaired = false,
  String? pairedSelfName,
  String? pairedPartnerName,
  VoidCallback? onOpenCoupleSpace,
  void Function(String selfName, String? partnerName)? onProfileSaved,
}) {
  return showCoupleAnniversarySheet(
    context,
    libraryStore: libraryStore,
    theme: theme,
    initialTab: initialTab,
    isPaired: isPaired,
    pairedSelfName: pairedSelfName,
    pairedPartnerName: pairedPartnerName,
    onOpenCoupleSpace: onOpenCoupleSpace,
    onProfileSaved: onProfileSaved,
  );
}

/// 兼容别名：打开瘦身版 B 轻分段半屏面板（默认「我的档案 / 双人档案」页签）。
Future<void> showCoupleProfileDialog(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  CoupleHubTab initialTab = CoupleHubTab.profile,
  bool isPaired = false,
  String? pairedSelfName,
  String? pairedPartnerName,
  VoidCallback? onOpenCoupleSpace,
  void Function(String selfName, String? partnerName)? onProfileSaved,
}) {
  return showCoupleAnniversarySheet(
    context,
    libraryStore: libraryStore,
    theme: theme,
    initialTab: initialTab,
    isPaired: isPaired,
    pairedSelfName: pairedSelfName,
    pairedPartnerName: pairedPartnerName,
    onOpenCoupleSpace: onOpenCoupleSpace,
    onProfileSaved: onProfileSaved,
  );
}

/// N-19 相册置顶与首页排序方式切换弹层（仅本机视图偏好生效，不随双人空间同步）。
Future<void> showAlbumOrderAndPinSheet(
  BuildContext context, {
  required AlbumModel album,
  required AdaptivePhotoTheme theme,
  AlbumSortMode currentSortMode = AlbumSortMode.recentlyUpdated,
  ValueChanged<bool>? onTogglePin,
  ValueChanged<AlbumSortMode>? onChangeSortMode,
}) async {
  await showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    title: album.title,
    contentPadding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
    builder: (sheetCtx) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Divider(height: 1, color: theme.dividerColor),
          _SheetOptionRow(
            icon: album.isPinned
                ? Icons.push_pin_rounded
                : Icons.push_pin_outlined,
            title: album.isPinned ? '取消置顶' : '置顶此相册',
            theme: theme,
            onTap: () {
              Navigator.of(sheetCtx).pop();
              onTogglePin?.call(!album.isPinned);
            },
          ),
          Divider(height: 1, color: theme.dividerColor),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
            child: Text(
              '首页排序方式（仅本机生效）',
              style: ThemeTypography.metaStyle(
                fontSize: 12.0,
                color: theme.textSecondary,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          for (final mode in AlbumSortMode.values)
            InkWell(
              key: ValueKey<String>('album_sort_mode_${mode.wireName}'),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                onChangeSortMode?.call(mode);
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 13,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      switch (mode) {
                        AlbumSortMode.recentlyUpdated =>
                          Icons.schedule_rounded,
                        AlbumSortMode.capturedYear =>
                          Icons.calendar_today_outlined,
                        AlbumSortMode.custom => Icons.drag_indicator_rounded,
                      },
                      size: 20,
                      color: mode == currentSortMode
                          ? theme.accent
                          : theme.textSecondary,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            mode.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTheme.bodyStyle.copyWith(
                              color: theme.textPrimary,
                              fontSize: 15,
                              fontWeight: mode == currentSortMode
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                          if (mode == AlbumSortMode.custom)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                '长按相册卡片即可拖拽调整顺序',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  fontSize: 11.5,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (mode == currentSortMode)
                      Icon(
                        Icons.check_rounded,
                        size: 20,
                        color: theme.accent,
                      ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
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
