import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../services/overlay_camera_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'album_action_sheets.dart';
import 'gallery_modal_sheet.dart';
import 'spring_pressable.dart';

/// 拍后仪式面板返回结果。
@immutable
class TimeFrameSaveOutcome {
  const TimeFrameSaveOutcome({
    required this.saved,
    required this.targetAlbumId,
    required this.savedPhoto,
  });

  final bool saved;
  final String targetAlbumId;
  final PhotoItem savedPhoto;
}

/// 展示「跨时空同框」拍后仪式面板：
/// 支持保存单人原片、绑定故地重拍配对（解锁时光拉帘对比）或离线合成异地双拼/中心羽化同框。
Future<TimeFrameSaveOutcome?> showTimeFrameResultSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required ImportedPhotoRecord capturedRecord,
  PhotoItem? referencePhoto,
  String? initialTargetAlbumId,
  OverlayCameraService? cameraService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<TimeFrameSaveOutcome>(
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
    builder: (sheetCtx) => _TimeFrameResultSheet(
      theme: theme,
      libraryStore: libraryStore,
      capturedRecord: capturedRecord,
      referencePhoto: referencePhoto,
      initialTargetAlbumId: initialTargetAlbumId,
      cameraService: cameraService ?? OverlayCameraService.instance,
    ),
  );
}

enum _SaveRitualMode {
  singleOriginal,
  timeRevisitPair,
  remoteSplit,
  remoteFeatherBlend,
}

class _TimeFrameResultSheet extends StatefulWidget {
  const _TimeFrameResultSheet({
    required this.theme,
    required this.libraryStore,
    required this.capturedRecord,
    required this.cameraService,
    this.referencePhoto,
    this.initialTargetAlbumId,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final ImportedPhotoRecord capturedRecord;
  final OverlayCameraService cameraService;
  final PhotoItem? referencePhoto;
  final String? initialTargetAlbumId;

  @override
  State<_TimeFrameResultSheet> createState() => _TimeFrameResultSheetState();
}

class _TimeFrameResultSheetState extends State<_TimeFrameResultSheet> {
  late _SaveRitualMode _mode;
  String? _selectedAlbumId;
  bool _saving = false;
  String? _errorMessage;

  bool get _hasReference =>
      widget.referencePhoto != null &&
      widget.referencePhoto!.assetPath.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _mode = _hasReference
        ? _SaveRitualMode.timeRevisitPair
        : _SaveRitualMode.singleOriginal;
    _selectedAlbumId = _resolveInitialAlbumId();
  }

  String? _resolveInitialAlbumId() {
    final requested = widget.initialTargetAlbumId?.trim();
    if (requested != null &&
        requested.isNotEmpty &&
        widget.libraryStore.albumById(requested) != null) {
      return requested;
    }
    final albums = widget.libraryStore.albums;
    return albums.isNotEmpty ? albums.first.albumId : null;
  }

  AlbumModel? get _targetAlbum {
    final id = _selectedAlbumId;
    if (id != null && id.isNotEmpty) {
      final found = widget.libraryStore.albumById(id);
      if (found != null) return found;
    }
    final albums = widget.libraryStore.albums;
    return albums.isNotEmpty ? albums.first : null;
  }

  String _extractYearLabel(String? dateLabel, String fallback) {
    final raw = dateLabel?.trim() ?? '';
    if (raw.length >= 4) {
      final prefix = raw.substring(0, 4);
      if (int.tryParse(prefix) != null) return prefix;
    }
    return fallback;
  }

  Future<void> _handleConfirmSave() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _errorMessage = null;
    });

    try {
      final store = widget.libraryStore;
      if (store.isStorageFrozen) {
        setState(() => _errorMessage = '当前存储正在维护中，请稍后重试');
        return;
      }

      ImportedPhotoRecord finalRecord = widget.capturedRecord;
      String? pairedOriginId;
      String? pairKind;

      if (_hasReference && _mode == _SaveRitualMode.timeRevisitPair) {
        pairedOriginId = widget.referencePhoto!.id;
        pairKind = PhotoItem.pairKindTimeRevisit;
      } else if (_hasReference &&
          (_mode == _SaveRitualMode.remoteSplit ||
              _mode == _SaveRitualMode.remoteFeatherBlend)) {
        final ref = widget.referencePhoto!;
        final composeMode = _mode == _SaveRitualMode.remoteFeatherBlend
            ? OverlayCameraService.composeModeFeatherBlend
            : OverlayCameraService.composeModeSplit;
        final composed = await widget.cameraService.composeRemotePair(
          leftPath: ref.assetPath,
          rightPath: widget.capturedRecord.path,
          mode: composeMode,
          leftLabel: _extractYearLabel(ref.dateLabel, '昔日'),
          rightLabel: _extractYearLabel(widget.capturedRecord.dateLabel, '今朝'),
          saveToLibrary: true,
        );
        if (!mounted) return;
        if (!composed.ok || composed.record == null) {
          setState(() => _errorMessage = '同框合成未能完成，可改选保存原片重试');
          return;
        }
        finalRecord = composed.record!;
        pairedOriginId = ref.id;
        pairKind = PhotoItem.pairKindRemoteComposite;
      }

      // 确保目标相册存在（防并发删册）
      var album = _targetAlbum;
      album ??= store.createAlbum(title: '跨时空同框');
      if (store.albumById(album.albumId) == null) {
        album = store.createAlbum(title: '跨时空同框');
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final newPhoto = PhotoItem(
        id: finalRecord.stablePhotoId ?? 'tf_$nowMs',
        assetPath: finalRecord.path,
        timeLabel: finalRecord.timeLabel,
        dateLabel: finalRecord.dateLabel,
        caption: switch (_mode) {
          _SaveRitualMode.timeRevisitPair => '故地重拍 · 跨越时光的同框',
          _SaveRitualMode.remoteSplit => '异地双拼 · 此刻同框',
          _SaveRitualMode.remoteFeatherBlend => '柔光羽化 · 跨时空同框',
          _SaveRitualMode.singleOriginal => '此刻的光影碎片',
        },
        aspectHint: finalRecord.aspectHint,
        location: widget.referencePhoto?.location.isNotEmpty == true
            ? widget.referencePhoto!.location
            : '此刻所在',
        weatherTag: '同框记忆',
        exifTag: '${finalRecord.width}×${finalRecord.height} · CameraX',
        initialHearts: 1,
        createdAtMs: finalRecord.createdAtMs,
        takenAtMs: finalRecord.takenAtMs,
        takenTimeSource: finalRecord.takenTimeSource ?? 'camera',
        exifSummary: finalRecord.exifSummary,
        mediaType: finalRecord.mediaType,
        motionVideoPath: finalRecord.motionVideoPath,
        motionDurationMs: finalRecord.motionDurationMs,
        hasMotionAudio: finalRecord.hasMotionAudio,
        sha256: finalRecord.sha256,
        dHash: finalRecord.dHash,
        fileSizeBytes: finalRecord.fileSizeBytes,
        pairedOriginPhotoId: pairedOriginId,
        pairKind: pairKind,
      );

      store.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[newPhoto]);
      final persisted = await saveImportedPhotos(
        context,
        store,
        <ImportedPhotoRecord>[finalRecord],
        theme: widget.theme,
      );
      if (!mounted) return;
      if (!persisted) {
        setState(() => _errorMessage = '未能落盘保存，请稍后重试');
        return;
      }

      // 异地合成生成新文件时，清理未入库的中间原拍文件避免孤儿占位
      if (finalRecord.path != widget.capturedRecord.path &&
          !store.containsPhotoPath(widget.capturedRecord.path)) {
        unawaited(
          MediaImportService.instance.deleteLocalFile(
            widget.capturedRecord.path,
          ),
        );
      }

      V3HapticsBridge.trigger('glass_switch');
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(
          TimeFrameSaveOutcome(
            saved: true,
            targetAlbumId: album.albumId,
            savedPhoto: newPhoto,
          ),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _errorMessage = '保存过程遇到异常，请重试');
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final screenSize = MediaQuery.sizeOf(context);
    final hPad = screenSize.width <= 340 ? 16.0 : 20.0;
    final albums = widget.libraryStore.albums;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );

    // 宿主 GalleryModalSheet（手机端与平板弹窗）已提供顶圆角、边框、阴影与 SafeArea，严禁手机端二次套娃。
    final Widget sheetBody = Container(
      key: const Key('time_frame_result_sheet'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!isDesktopModal)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 10),
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.textSecondary.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: 14),
          Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad - 8, 0),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    '收录此刻同框',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '关闭',
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  onPressed: _saving
                      ? null
                      : () {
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
          Flexible(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                hPad,
                6,
                hPad,
                isDesktopModal ? 20 : 18,
              ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    // 预览双图/单图卡片
                    Container(
                      height: 156,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: theme.canvasBase,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: Row(
                        children: <Widget>[
                          if (_hasReference) ...<Widget>[
                            Expanded(
                              child: _previewTile(
                                path: widget.referencePhoto!.assetPath,
                                badge: '参考旧照',
                                theme: theme,
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: _previewTile(
                              path: widget.capturedRecord.path,
                              badge: '刚刚拍摄',
                              theme: theme,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '收录方式',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_hasReference) ...<Widget>[
                      _modeOptionCard(
                        cardKey: const Key('result_mode_revisit'),
                        mode: _SaveRitualMode.timeRevisitPair,
                        icon: Icons.compare_rounded,
                        title: '绑定故地重拍配对',
                        subtitle: '保留高清原片并关联旧照，看图页可随时「拉开时光对比」',
                        theme: theme,
                      ),
                      const SizedBox(height: 8),
                      _modeOptionCard(
                        cardKey: const Key('result_mode_split'),
                        mode: _SaveRitualMode.remoteSplit,
                        icon: Icons.view_column_outlined,
                        title: '生成异地左右双拼同框',
                        subtitle: '将旧照与新拍无缝拼成一张高清双联照片存入相册',
                        theme: theme,
                      ),
                      const SizedBox(height: 8),
                      _modeOptionCard(
                        cardKey: const Key('result_mode_feather'),
                        mode: _SaveRitualMode.remoteFeatherBlend,
                        icon: Icons.gradient_rounded,
                        title: '生成中心柔光羽化同框',
                        subtitle: '中轴自然柔光过渡融合两张画面，宛如并肩合影',
                        theme: theme,
                      ),
                      const SizedBox(height: 8),
                    ],
                    _modeOptionCard(
                      cardKey: const Key('result_mode_single'),
                      mode: _SaveRitualMode.singleOriginal,
                      icon: Icons.photo_outlined,
                      title: '仅保存单张原片',
                      subtitle: '保留拍摄原图，不与旧照建立对比配对',
                      theme: theme,
                    ),
                    if (albums.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 16),
                      Text(
                        '收录目标相册',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          for (final album in albums)
                            SpringPressable(
                              key: ValueKey<String>(
                                'result_album_${album.albumId}',
                              ),
                              onTap: _saving
                                  ? null
                                  : () {
                                      V3HapticsBridge.trigger('light_tap');
                                      setState(
                                        () => _selectedAlbumId = album.albumId,
                                      );
                                    },
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6.5,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      _targetAlbum?.albumId == album.albumId
                                      ? theme.controlActiveBg
                                      : theme.surfaceSecondary,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color:
                                        _targetAlbum?.albumId == album.albumId
                                        ? theme.controlActiveBg
                                        : theme.cardBorderColor,
                                    width: 0.6,
                                  ),
                                ),
                                child: Text(
                                  album.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color:
                                        _targetAlbum?.albumId == album.albumId
                                        ? theme.controlActiveFg
                                        : theme.textPrimary,
                                    fontSize: 12.5,
                                    fontWeight:
                                        _targetAlbum?.albumId == album.albumId
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (_errorMessage case final error?) ...<Widget>[
                      const SizedBox(height: 10),
                      Text(
                        error,
                        style: ThemeTypography.metaStyle(
                          color: theme.dangerColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    SpringPressable(
                      key: const Key('time_frame_save_confirm_btn'),
                      onTap: _saving ? null : _handleConfirmSave,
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
                          _saving ? '正在处理并保存…' : '收入相册',
                          style: ThemeTypography.bodyStyle(
                            color: theme.controlActiveFg,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );

    if (isDesktopModal) {
      return sheetBody;
    }
    final double maxSheetH = math.min(
      680.0,
      math.max(180.0, screenSize.height * 0.88),
    );
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxSheetH),
      child: sheetBody,
    );
  }

  Widget _previewTile({
    required String path,
    required String badge,
    required AdaptivePhotoTheme theme,
  }) {
    final screenWidth = MediaQuery.sizeOf(context).width;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final ImageProvider provider = PhotoImageProviders.stillForTier(
      path,
      tier: PhotoDecodeTier.editorialCard,
      logicalScreenWidth: screenWidth * 0.5,
      devicePixelRatio: dpr,
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          ColoredBox(
            color: theme.surfaceSecondary,
            child: Image(
              image: provider,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Center(
                child: Icon(
                  Icons.photo_outlined,
                  size: 24,
                  color: theme.textSecondary.withValues(alpha: 0.45),
                ),
              ),
            ),
          ),
          Positioned(
            left: 6,
            bottom: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
              decoration: BoxDecoration(
                color: const Color(0xA6171615),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                badge,
                style: ThemeTypography.metaStyle(
                  color: const Color(0xFFFAF8F5),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeOptionCard({
    required Key cardKey,
    required _SaveRitualMode mode,
    required IconData icon,
    required String title,
    required String subtitle,
    required AdaptivePhotoTheme theme,
  }) {
    final selected = _mode == mode;
    return SpringPressable(
      key: cardKey,
      onTap: _saving
          ? null
          : () {
              V3HapticsBridge.trigger('light_tap');
              setState(() {
                _mode = mode;
                _errorMessage = null;
              });
            },
      borderRadius: 16,
      rippleColor: theme.accent,
      child: AnimatedContainer(
        duration: theme.pack.effectiveSwitchDuration(context),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        decoration: BoxDecoration(
          color: selected ? theme.surfaceSecondary : theme.canvasBase,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? theme.accent : theme.cardBorderColor,
            width: selected ? 1.1 : 0.6,
          ),
        ),
        child: Row(
          children: <Widget>[
            Icon(
              icon,
              size: 19,
              color: selected ? theme.accent : theme.textSecondary,
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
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
                      height: 1.3,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Icon(
              selected
                  ? Icons.check_circle_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 19,
              color: selected
                  ? theme.accent
                  : theme.textSecondary.withValues(alpha: 0.45),
            ),
          ],
        ),
      ),
    );
  }
}
