import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/photo_palette_extractor.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'album_action_sheets.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// 新建或编辑相册弹窗：
/// 支持命名、副标题、日期、选择或新建分类、挑封面（选定封面瞬间浮层氛围色实时同步变色！）。
Future<AlbumModel?> showCreateOrEditAlbumSheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  AlbumModel? existingAlbum,
  String? initialCategory,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<AlbumModel>(
    context: context,
    theme: theme,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    presentation: GallerySheetPresentation.dialog,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) {
      return _CreateAlbumSheetContent(
        libraryStore: libraryStore,
        initialTheme: theme,
        existingAlbum: existingAlbum,
        initialCategory: initialCategory,
      );
    },
  );
}

class _CreateAlbumSheetContent extends StatefulWidget {
  const _CreateAlbumSheetContent({
    required this.libraryStore,
    required this.initialTheme,
    this.existingAlbum,
    this.initialCategory,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme initialTheme;
  final AlbumModel? existingAlbum;
  final String? initialCategory;

  @override
  State<_CreateAlbumSheetContent> createState() =>
      _CreateAlbumSheetContentState();
}

class _CreateAlbumSheetContentState extends State<_CreateAlbumSheetContent> {
  late final TextEditingController _titleCtrl;
  late final TextEditingController _subtitleCtrl;
  late final TextEditingController _dateCtrl;

  late String _selectedCategory;
  final List<PhotoItem> _pickedPhotos = <PhotoItem>[];
  final List<ImportedPhotoRecord> _pendingMedia = [];
  final Set<String> _draftPaths = {};
  final Set<String> _stagedAudioPaths = <String>{};
  late AdaptivePhotoTheme _liveTheme;
  String? _bgmPath;
  String? _bgmTitle;
  String? _createdAlbumId;
  bool _importing = false;
  bool _preparingPhotos = false;
  bool _pickingAudio = false;
  bool _submitting = false;
  bool _committed = false;
  bool _popped = false;

  bool get _sheetBusy =>
      _importing || _preparingPhotos || _pickingAudio || _submitting;

  bool get _canDismissSheet => !_importing && !_preparingPhotos && !_submitting;

  void _popSafely([AlbumModel? result]) {
    if (_popped || !_canDismissSheet || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _popped = true;
    Navigator.of(context).pop(result);
  }

  @override
  void initState() {
    super.initState();
    final existing = widget.existingAlbum;
    final now = DateTime.now();
    final today =
        '${now.year}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';

    _titleCtrl = TextEditingController(text: existing?.title ?? '');
    _subtitleCtrl = TextEditingController(text: existing?.subtitle ?? '');
    _dateCtrl = TextEditingController(text: existing?.date ?? today);
    final String? validInitialCategory =
        widget.initialCategory != null &&
                widget.libraryStore.categories.contains(widget.initialCategory)
            ? widget.initialCategory
            : null;
    _selectedCategory = existing != null
        ? existing.category
        : (validInitialCategory ?? '');
    _bgmPath = existing?.hasCustomBgm == true ? existing!.bgmPath!.trim() : null;
    _bgmTitle = existing?.hasCustomBgm == true ? existing!.bgmTitle : null;
    _liveTheme = widget.initialTheme;
  }

  @override
  void dispose() {
    _cleanupUncommittedDraftAudios();
    _titleCtrl.dispose();
    _subtitleCtrl.dispose();
    _dateCtrl.dispose();
    super.dispose();
  }

  void _cleanupUncommittedDraftAudios() {
    if (_stagedAudioPaths.isEmpty) return;
    final List<String> candidates = List<String>.from(_stagedAudioPaths);
    _stagedAudioPaths.clear();
    final String? existingBgm = widget.existingAlbum?.bgmPath?.trim();
    for (final path in candidates) {
      if (path.isEmpty || path == existingBgm) continue;
      if (_committed && path == _bgmPath) continue;
      if (widget.libraryStore.containsMediaPath(path)) continue;
      unawaited(MediaImportService.instance.deleteLocalFile(path));
    }
  }

  Future<void> _pickInitialPhotos() async {
    if (_sheetBusy) return;
    setState(() => _importing = true);
    try {
      final records = await showImportPhotosSheet(
        context,
        theme: _liveTheme,
        spaceSaver: widget.libraryStore.spaceSaverEnabled,
      );
      if (!mounted || records.isEmpty) return;
      await _prepareDraftPhotos(records);
    } finally {
      if (mounted) {
        setState(() => _importing = false);
      } else {
        _importing = false;
      }
    }
  }

  Future<void> _prepareDraftPhotos(List<ImportedPhotoRecord> records) async {
    if (mounted) {
      setState(() => _preparingPhotos = true);
    } else {
      _preparingPhotos = true;
    }
    try {
      final baseTs = DateTime.now().millisecondsSinceEpoch;
      final List<PhotoItem> newItems = <PhotoItem>[];
      final List<ImportedPhotoRecord> acceptedRecords = <ImportedPhotoRecord>[];
      for (int i = 0; i < records.length; i++) {
        final r = records[i];
        if (!_draftPaths.add(r.path) ||
            (r.operationId != null &&
                widget.libraryStore.containsPhotoPath(r.path))) {
          continue;
        }
        final palette = await PhotoPaletteExtractor.extractFromPath(r.path);
        if (!mounted) return;
        acceptedRecords.add(r);
        newItems.add(
          PhotoItem(
            id: r.stablePhotoId ?? 'u_${baseTs}_$i',
            assetPath: r.path,
            timeLabel: r.timeLabel,
            dateLabel: r.dateLabel,
            caption: '此刻的光影碎片',
            aspectHint: r.aspectHint,
            location: '此刻所在',
            weatherTag: '日常记录',
            primaryAuraHex: palette.primaryHex,
            secondaryAuraHex: palette.secondaryHex,
            highlightAuraHex: palette.highlightHex,
            isLightTone: palette.isFallback ? null : palette.isLight,
            exifTag: '${r.width}×${r.height} · Digital',
            initialHearts: 1,
            createdAtMs: r.createdAtMs,
            takenAtMs: r.takenAtMs,
            capturedAtEpochMs: r.takenAtMs,
            takenTimeSource: r.takenTimeSource ?? 'unknown',
            exifSummary: r.exifSummary,
            mediaType: r.mediaType,
            motionVideoPath: r.motionVideoPath,
            motionDurationMs: r.motionDurationMs,
            hasMotionAudio: r.hasMotionAudio,
            sha256: r.sha256,
            dHash: r.dHash,
            fileSizeBytes: r.fileSizeBytes,
            motionWidth: r.motionWidth,
            motionHeight: r.motionHeight,
            motionRotation: r.motionRotation,
          ),
        );
      }
      if (!mounted) return;
      setState(() {
        _pendingMedia.addAll(acceptedRecords);
        _pickedPhotos.addAll(newItems);
        if (_pickedPhotos.isNotEmpty) {
          final ThemeAtmosphere lockedAtmosphere = widget.initialTheme.isLight
              ? ThemeAtmosphere.morningLight
              : ThemeAtmosphere.velvetDark;
          _liveTheme = AdaptivePhotoTheme.fromPhoto(
            _pickedPhotos.first,
            atmosphere: lockedAtmosphere,
          );
        }
      });
      V3HapticsBridge.trigger('glass_switch');
    } finally {
      if (mounted) {
        setState(() => _preparingPhotos = false);
      } else {
        _preparingPhotos = false;
      }
    }
  }

  Future<void> _pickBgmAudio() async {
    if (_pickingAudio || _importing || _submitting) return;
    setState(() => _pickingAudio = true);
    try {
      final result = await MediaImportService.instance.pickAudio();
      if (!mounted) {
        final String? orphanPath = result.path?.trim();
        if (result.status == AudioPickStatus.success &&
            orphanPath != null &&
            orphanPath.isNotEmpty &&
            !widget.libraryStore.containsMediaPath(orphanPath)) {
          unawaited(MediaImportService.instance.deleteLocalFile(orphanPath));
        }
        return;
      }
      if (result.status == AudioPickStatus.cancelled) {
        return;
      }
      final String? newPath = result.path?.trim();
      if (result.status != AudioPickStatus.success ||
          newPath == null ||
          newPath.isEmpty) {
        GlassToast.show(
          context,
          DiagnosticLogService.describeStructuredError(result.errorCode),
          theme: _liveTheme,
          icon: Icons.music_off_rounded,
        );
        return;
      }
      final String newTitle =
          (result.title != null && result.title!.trim().isNotEmpty)
              ? result.title!.trim()
              : '自定义配乐';
      final String? previousPath = _bgmPath;
      if (previousPath != null &&
          previousPath != newPath &&
          _stagedAudioPaths.remove(previousPath) &&
          !widget.libraryStore.containsMediaPath(previousPath)) {
        unawaited(MediaImportService.instance.deleteLocalFile(previousPath));
      }
      if (newPath != widget.existingAlbum?.bgmPath?.trim()) {
        _stagedAudioPaths.add(newPath);
      }
      V3HapticsBridge.trigger('glass_switch');
      setState(() {
        _bgmPath = newPath;
        _bgmTitle = newTitle;
      });
    } finally {
      if (mounted) {
        setState(() => _pickingAudio = false);
      }
    }
  }

  void _clearBgmAudio() {
    if (_pickingAudio || _submitting) return;
    V3HapticsBridge.trigger('light_tap');
    final String? previousPath = _bgmPath;
    if (previousPath != null &&
        _stagedAudioPaths.remove(previousPath) &&
        !widget.libraryStore.containsMediaPath(previousPath)) {
      unawaited(MediaImportService.instance.deleteLocalFile(previousPath));
    }
    setState(() {
      _bgmPath = null;
      _bgmTitle = null;
    });
  }

  Future<void> _addInlineCategory() async {
    final newCat = await showCategoryNameDialog(
      context,
      theme: _liveTheme,
      title: '新建分类',
      existingNames: widget.libraryStore.categories,
    );
    if (newCat == null || !mounted) return;
    final added = widget.libraryStore.addCategory(newCat);
    if (!added) {
      GlassToast.show(
        context,
        newCat.trim() == '全部' ? '「全部」为默认总览，不能作为分类名' : '无法添加重复或空分类',
        theme: _liveTheme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    setState(() {
      _selectedCategory = newCat;
    });
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_preparingPhotos || _importing) {
      GlassToast.show(
        context,
        '正在处理所选照片，请稍候…',
        theme: _liveTheme,
        icon: Icons.hourglass_top_rounded,
      );
      return;
    }
    if (_pickingAudio) {
      GlassToast.show(
        context,
        '正在读取背景音乐，请稍候…',
        theme: _liveTheme,
        icon: Icons.music_note_rounded,
      );
      return;
    }
    setState(() => _submitting = true);
    try {
      final store = widget.libraryStore;
      final title = _titleCtrl.text.trim();
      final existingId = widget.existingAlbum?.albumId ?? _createdAlbumId;
      final newPhotos = _pickedPhotos
          .where((photo) => !store.containsPhotoPath(photo.assetPath))
          .toList(growable: false);
      final String? normalizedBgmPath =
          (_bgmPath != null && _bgmPath!.trim().isNotEmpty)
              ? _bgmPath!.trim()
              : null;
      final String? normalizedBgmTitle = normalizedBgmPath != null
          ? ((_bgmTitle != null && _bgmTitle!.trim().isNotEmpty)
                ? _bgmTitle!.trim()
                : '自定义配乐')
          : null;
      final String albumId;
      final bool createdNow = existingId == null;
      if (existingId != null) {
        albumId = existingId;
        store.updateAlbum(
          albumId: albumId,
          title: title.isEmpty ? null : title,
          subtitle: _subtitleCtrl.text.trim(),
          date: _dateCtrl.text.trim(),
          category: _selectedCategory,
          bgmPath: normalizedBgmPath,
          bgmTitle: normalizedBgmTitle,
          clearBgm: normalizedBgmPath == null,
        );
        store.addPhotoItemsToAlbum(albumId, newPhotos);
      } else {
        final created = store.createAlbum(
          title: title.isEmpty ? '新的时光相册' : title,
          subtitle: _subtitleCtrl.text.trim(),
          date: _dateCtrl.text.trim(),
          category: _selectedCategory,
          initialPhotos: newPhotos,
          bgmPath: normalizedBgmPath,
          bgmTitle: normalizedBgmTitle,
        );
        albumId = created.albumId;
        _createdAlbumId = albumId;
      }

      if (_pendingMedia.isNotEmpty) {
        final saved = await saveImportedPhotos(
          context,
          store,
          _pendingMedia,
          theme: _liveTheme,
        );
        if (!saved) {
          if (createdNow && _createdAlbumId != null) {
            store.discardDraftAlbum(_createdAlbumId!);
            _createdAlbumId = null;
          }
          return;
        }
      } else {
        try {
          await store.flushChanges();
        } catch (_) {
          if (createdNow && _createdAlbumId != null) {
            store.discardDraftAlbum(_createdAlbumId!);
            _createdAlbumId = null;
          }
          if (mounted) {
            GlassToast.show(
              context,
              '相册保存失败，请稍后重试',
              theme: _liveTheme,
              icon: Icons.error_outline_rounded,
            );
          }
          return;
        }
      }

      if (normalizedBgmPath != null) {
        _stagedAudioPaths.remove(normalizedBgmPath);
      }
      _committed = true;
      if (!mounted) return;
      V3HapticsBridge.trigger('glass_switch');
      if (!_popped && ModalRoute.of(context)?.isCurrent == true) {
        _popped = true;
        Navigator.of(context).pop(store.albumById(albumId));
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      } else {
        _submitting = false;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final double bottomInset = isDesktopModal
        ? 0.0
        : MediaQuery.viewInsetsOf(context).bottom;
    final cats = widget.libraryStore.categories;
    final isEdit = widget.existingAlbum != null;
    final double availHeight = math.max(120.0, screenHeight - bottomInset - 24.0);
    final double maxSheetHeight = math.min(
      availHeight,
      math.max(160.0, screenHeight * 0.88),
    );
    final Duration chipDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final Duration surfaceDuration = reduceMotion
        ? Duration.zero
        : const Duration(milliseconds: 280);

    final Widget formBody = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!isDesktopModal) ...<Widget>[
          Center(
            child: Container(
              width: 36,
              height: 3.5,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(99),
                color: _liveTheme.textSecondary.withValues(alpha: 0.35),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                isEdit ? '编辑相册信息' : '新建专属相册',
                style: AppTheme.albumTitleStyle.copyWith(
                  fontSize: 21,
                  color: _liveTheme.textPrimary,
                ),
              ),
            ),
            IconButton(
              tooltip: '关闭',
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              onPressed: _canDismissSheet ? () => _popSafely() : null,
              icon: Icon(
                Icons.close_rounded,
                color: !_canDismissSheet
                    ? _liveTheme.textSecondary.withValues(alpha: 0.35)
                    : _liveTheme.textSecondary,
              ),
            ),
          ],
        ),
        Flexible(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                const SizedBox(height: 8),
                TextField(
                  controller: _titleCtrl,
                  style: AppTheme.bodyStyle.copyWith(
                    color: _liveTheme.textPrimary,
                    fontSize: 16,
                  ),
                  cursorColor: _liveTheme.accent,
                  decoration: InputDecoration(
                    labelText: '相册名称',
                    hintText: '例如：秋日山野、周末探店…',
                    hintStyle: TextStyle(
                      color: _liveTheme.textSecondary.withValues(alpha: 0.6),
                      fontSize: 13.5,
                    ),
                    labelStyle: TextStyle(
                      color: _liveTheme.textSecondary,
                      fontSize: 13,
                    ),
                    enabledBorder: UnderlineInputBorder(
                      borderSide: BorderSide(color: _liveTheme.dividerColor),
                    ),
                    focusedBorder: UnderlineInputBorder(
                      borderSide: BorderSide(color: _liveTheme.accent),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Expanded(
                      flex: 3,
                      child: TextField(
                        controller: _subtitleCtrl,
                        style: AppTheme.bodyStyle.copyWith(
                          color: _liveTheme.textPrimary,
                          fontSize: 14,
                        ),
                        cursorColor: _liveTheme.accent,
                        decoration: InputDecoration(
                          labelText: '副标题 / 一句话描述',
                          labelStyle: TextStyle(
                            color: _liveTheme.textSecondary,
                            fontSize: 12.5,
                          ),
                          enabledBorder: UnderlineInputBorder(
                            borderSide: BorderSide(
                              color: _liveTheme.dividerColor,
                            ),
                          ),
                          focusedBorder: UnderlineInputBorder(
                            borderSide: BorderSide(color: _liveTheme.accent),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      flex: 2,
                      child: TextField(
                        controller: _dateCtrl,
                        style: AppTheme.bodyStyle.copyWith(
                          color: _liveTheme.textPrimary,
                          fontSize: 14,
                        ),
                        cursorColor: _liveTheme.accent,
                        decoration: InputDecoration(
                          labelText: '日期',
                          labelStyle: TextStyle(
                            color: _liveTheme.textSecondary,
                            fontSize: 12.5,
                          ),
                          enabledBorder: UnderlineInputBorder(
                            borderSide: BorderSide(
                              color: _liveTheme.dividerColor,
                            ),
                          ),
                          focusedBorder: UnderlineInputBorder(
                            borderSide: BorderSide(color: _liveTheme.accent),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Text(
                  '所属分类',
                  style: AppTheme.secondaryMetaStyle.copyWith(
                    color: _liveTheme.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    GestureDetector(
                      key: const Key('create_album_cat_uncategorized'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() => _selectedCategory = '');
                      },
                      child: AnimatedContainer(
                        duration: chipDuration,
                        curve: Curves.easeOutCubic,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: _selectedCategory.trim().isEmpty
                              ? _liveTheme.controlActiveBg
                              : _liveTheme.cardSurfaceBg,
                          border: Border.all(
                            color: _selectedCategory.trim().isEmpty
                                ? _liveTheme.controlActiveBg
                                : _liveTheme.cardBorderColor,
                          ),
                        ),
                        child: Text(
                          '不分类',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamilyFallback: ThemeTypography.sansBodyFallback,
                            fontSize: 12.5,
                            color: _selectedCategory.trim().isEmpty
                                ? _liveTheme.controlActiveFg
                                : _liveTheme.textPrimary,
                            fontWeight: _selectedCategory.trim().isEmpty
                                ? FontWeight.w500
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                    for (final cat in cats)
                      GestureDetector(
                        onTap: () {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() => _selectedCategory = cat);
                        },
                        child: AnimatedContainer(
                          duration: chipDuration,
                          curve: Curves.easeOutCubic,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: _selectedCategory == cat
                                ? _liveTheme.controlActiveBg
                                : _liveTheme.cardSurfaceBg,
                            border: Border.all(
                              color: _selectedCategory == cat
                                  ? _liveTheme.controlActiveBg
                                  : _liveTheme.cardBorderColor,
                            ),
                          ),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 180),
                            child: Text(
                              cat,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamilyFallback:
                                    ThemeTypography.sansBodyFallback,
                                fontSize: 12.5,
                                color: _selectedCategory == cat
                                    ? _liveTheme.controlActiveFg
                                    : _liveTheme.textPrimary,
                                fontWeight: _selectedCategory == cat
                                    ? FontWeight.w500
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                      ),
                    GestureDetector(
                      key: const Key('create_album_cat_add'),
                      onTap: _addInlineCategory,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: _liveTheme.dividerColor),
                        ),
                        child: Text(
                          '+ 新建',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamilyFallback: ThemeTypography.sansBodyFallback,
                            fontSize: 12.5,
                            color: _liveTheme.accent,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SpringPressable(
                        onTap: _pickInitialPhotos,
                        borderRadius: 16,
                        rippleColor: _liveTheme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: _liveTheme.accent.withValues(alpha: 0.42),
                            ),
                            color: _liveTheme.accentSoft.withValues(alpha: 0.5),
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              Icon(
                                Icons.add_photo_alternate_outlined,
                                size: 19,
                                color: _liveTheme.accent,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  _preparingPhotos
                                      ? '正在读取照片并提取色板…'
                                      : (_pickedPhotos.isEmpty
                                            ? (isEdit ? '追加照片' : '从手机挑照片并自动取色')
                                            : '已挑 ${_pickedPhotos.length} 张（可继续追加）'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: _liveTheme.textPrimary,
                                  ),
                                ),
                              ),
                              if (_preparingPhotos) ...<Widget>[
                                const SizedBox(width: 8),
                                SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: _liveTheme.accent,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_pickedPhotos.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 60,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _pickedPhotos.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, idx) {
                        final p = _pickedPhotos[idx];
                        return ClipRRect(
                          borderRadius: BorderRadius.circular(10),
                          child: SizedBox(
                            width: 60,
                            height: 60,
                            child: Image(
                              image: PhotoImageProviders.stillForTier(
                                p.assetPath,
                                tier: PhotoDecodeTier.microGrid,
                                logicalScreenWidth: 360,
                                devicePixelRatio: dpr,
                                isAnimated: p.isAnimatedImage,
                              ),
                              fit: BoxFit.cover,
                              alignment: p.smartAlignment,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                _buildBgmSelectorTile(),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                SpringPressable(
                  onTap: _submit,
                  borderRadius: 999,
                  rippleColor: _liveTheme.accent,
                  hapticCue: 'glass_switch',
                  feedbackStyle: SpringFeedbackStyle.ritual,
                  child: Container(
                    height: 48,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: _liveTheme.controlActiveBg,
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: _liveTheme.subtleShadowColor,
                          blurRadius: 16,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      _submitting
                          ? '正在保存…'
                          : (_preparingPhotos
                                ? '正在处理照片…'
                                : (isEdit ? '保存修改' : '创建相册')),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        letterSpacing: 1.5,
                        color: _liveTheme.controlActiveFg,
                      ),
                    ),
                  ),
                ),
              ],
            );

    // 宿主 GalleryModalSheet（手机端与平板弹窗）已提供圆角、描边、受光边与 SafeArea，严禁手机端再套一层 LiquidGlassContainer 圆角卡片。
    final Widget themedSurface = AnimatedContainer(
      duration: surfaceDuration,
      curve: Curves.easeOutCubic,
      color: _pickedPhotos.isNotEmpty
          ? _liveTheme.glassFillElevated
          : Colors.transparent,
      padding: isDesktopModal
          ? const EdgeInsets.fromLTRB(22, 18, 22, 20)
          : const EdgeInsets.fromLTRB(20, 10, 20, 18),
      child: Material(
        type: MaterialType.transparency,
        child: formBody,
      ),
    );

    if (isDesktopModal) {
      return PopScope(
        canPop: _canDismissSheet,
        child: themedSurface,
      );
    }

    return PopScope(
      canPop: _canDismissSheet,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxSheetHeight),
          child: themedSurface,
        ),
      ),
    );
  }

  Widget _buildBgmSelectorTile() {
    final bool hasBgm = _bgmPath != null && _bgmPath!.trim().isNotEmpty;
    final String displayTitle = hasBgm
        ? ((_bgmTitle != null && _bgmTitle!.trim().isNotEmpty)
              ? _bgmTitle!.trim()
              : '自定义配乐')
        : '默认 · 海浪轻语';

    return Container(
      key: const Key('create_album_bgm_tile'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: _liveTheme.cardSurfaceBg,
        border: Border.all(color: _liveTheme.cardBorderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                hasBgm ? Icons.music_note_rounded : Icons.music_note_outlined,
                size: 18,
                color: _liveTheme.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '剧场配乐',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.secondaryMetaStyle.copyWith(
                        fontSize: 11.5,
                        color: _liveTheme.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: _liveTheme.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              SpringPressable(
                key: const Key('create_album_pick_bgm_btn'),
                onTap: _pickingAudio ? null : _pickBgmAudio,
                borderRadius: 999,
                rippleColor: _liveTheme.accent,
                hapticCue: 'light_tap',
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: _liveTheme.accentSoft,
                    border: Border.all(
                      color: _liveTheme.accent.withValues(alpha: 0.36),
                    ),
                  ),
                  child: Text(
                    _pickingAudio ? '挑选音乐中…' : '选择本地音乐',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: _liveTheme.textPrimary,
                    ),
                  ),
                ),
              ),
              if (hasBgm)
                SpringPressable(
                  key: const Key('create_album_clear_bgm_btn'),
                  onTap: _pickingAudio ? null : _clearBgmAudio,
                  borderRadius: 999,
                  rippleColor: _liveTheme.accent,
                  hapticCue: 'light_tap',
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: _liveTheme.dividerColor),
                    ),
                    child: Text(
                      '恢复默认',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color: _liveTheme.textSecondary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
