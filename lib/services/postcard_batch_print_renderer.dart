import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/time_capsule_model.dart';
import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'sync/media_reference_guard.dart';
import '../widgets/postcard_voice_waveform_stamp.dart';

/// 批量实体冲印双版式：4×6 标准相纸版（1200×1800）与经典拍立得留白版（1200×1800）。
enum PostcardBatchPrintLayout {
  standard4x6('4×6 标准冲印版', '1200×1800 · 2:3 实体相纸无裁切比例'),
  classicPolaroid('经典拍立得留白版', '1200×1800 · 宽幅手账留白与心情短句');

  const PostcardBatchPrintLayout(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

/// 批量冲印随时取消令牌。
class BatchPrintCancelToken {
  bool _cancelled = false;
  final List<VoidCallback> _listeners = <VoidCallback>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final copy = List<VoidCallback>.of(_listeners);
    _listeners.clear();
    for (final cb in copy) {
      cb();
    }
  }

  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }
}

/// 串行渲染与逐张纹理释放量化观测快照（供 R-07 内存红线自动化门禁直接断言）。
@immutable
class BatchPrintTelemetrySnapshot {
  const BatchPrintTelemetrySnapshot({
    required this.activePipelines,
    required this.maxConcurrentPipelines,
    required this.activeSourceImages,
    required this.maxConcurrentSourceImages,
    required this.activeOutputImages,
    required this.maxConcurrentOutputImages,
    required this.decodedSourceImages,
    required this.disposedSourceImages,
    required this.renderedOutputImages,
    required this.disposedOutputImages,
    required this.highResCacheReleaseCalls,
  });

  final int activePipelines;
  final int maxConcurrentPipelines;
  final int activeSourceImages;
  final int maxConcurrentSourceImages;
  final int activeOutputImages;
  final int maxConcurrentOutputImages;
  final int decodedSourceImages;
  final int disposedSourceImages;
  final int renderedOutputImages;
  final int disposedOutputImages;
  final int highResCacheReleaseCalls;
}

/// 批量冲印实时进度快照。
@immutable
class BatchPrintProgress {
  const BatchPrintProgress({
    required this.currentIndex,
    required this.totalCount,
    required this.succeededCount,
    required this.failedCount,
    required this.isCancelled,
    required this.isCompleted,
    this.currentPhotoCaption = '',
    this.savedLocationLabel,
    this.lastErrorCode,
  });

  final int currentIndex;
  final int totalCount;
  final int succeededCount;
  final int failedCount;
  final bool isCancelled;
  final bool isCompleted;
  final String currentPhotoCaption;
  final String? savedLocationLabel;
  final String? lastErrorCode;

  double get fraction =>
      totalCount <= 0 ? 0.0 : (currentIndex / totalCount).clamp(0.0, 1.0);
}

/// 批量冲印最终执行汇总结果。
@immutable
class BatchPrintSummary {
  const BatchPrintSummary({
    required this.requestedCount,
    required this.succeededCount,
    required this.failedCount,
    required this.cancelled,
    required this.telemetry,
    this.savedLocationLabel,
    this.lastErrorCode,
  });

  final int requestedCount;
  final int succeededCount;
  final int failedCount;
  final bool cancelled;
  final BatchPrintTelemetrySnapshot telemetry;
  final String? savedLocationLabel;
  final String? lastErrorCode;
}

/// 单张冲印卡落盘委托（默认写导出缓存临时文件后调原生 `saveFileToGallery` 并立即清理临时文件）。
typedef BatchPrintSaveCardDelegate = Future<MediaFileActionResult> Function(
  Uint8List pngBytes,
  String fileName,
);

/// V12.1 C-08 纯离屏静态图像批量 4×6 冲印串行渲染器（严守 R-07 峰值内存红线，零视频合成）。
class PostcardBatchPrintRenderer {
  PostcardBatchPrintRenderer._();

  /// 标准 4×6 英寸 @ 300 DPI 物理冲印尺寸（精确 `2:3` 比例）。
  static const int printWidthPx = 1200;
  static const int printHeightPx = 1800;
  static const int maxBatchCount = 50;
  static const int highResCacheReleaseInterval = 5;
  static const int _maxSourceDecodeLongEdge = 1800;

  /// 执行严格单张串行冲印流水线：
  /// 解码第 `i` 张 → 离屏光栅化 `1200×1800` → 立即 `sourceImage.dispose()` →
  /// 编码 PNG 并立即 `outputImage.dispose()` → 存入系统相册 → 每 5 张释放高清大图缓存 → 进入第 `i+1` 张。
  static Future<BatchPrintSummary> exportBatchSerial({
    required List<LibraryPhotoEntry> entries,
    required PostcardBatchPrintLayout layout,
    required bool includeVoiceStamp,
    required String coupleLabel,
    required int? togetherDays,
    required AdaptivePhotoTheme theme,
    required MemoryInteractionStore interactionStore,
    CoupleSpaceStore? coupleSpaceStore,
    BatchPrintCancelToken? cancelToken,
    ValueChanged<BatchPrintProgress>? onProgress,
    BatchPrintSaveCardDelegate? saveDelegate,
    Future<void> Function(int index, BatchPrintTelemetrySnapshot telemetry)?
        onStepTelemetry,
  }) async {
    final boundedEntries = entries.length > maxBatchCount
        ? entries.sublist(0, maxBatchCount)
        : List<LibraryPhotoEntry>.of(entries, growable: false);
    final total = boundedEntries.length;

    var activePipelines = 0;
    var maxConcurrentPipelines = 0;
    var activeSourceImages = 0;
    var maxConcurrentSourceImages = 0;
    var activeOutputImages = 0;
    var maxConcurrentOutputImages = 0;
    var decodedSourceImages = 0;
    var disposedSourceImages = 0;
    var renderedOutputImages = 0;
    var disposedOutputImages = 0;
    var highResCacheReleaseCalls = 0;

    BatchPrintTelemetrySnapshot snapshot() => BatchPrintTelemetrySnapshot(
          activePipelines: activePipelines,
          maxConcurrentPipelines: maxConcurrentPipelines,
          activeSourceImages: activeSourceImages,
          maxConcurrentSourceImages: maxConcurrentSourceImages,
          activeOutputImages: activeOutputImages,
          maxConcurrentOutputImages: maxConcurrentOutputImages,
          decodedSourceImages: decodedSourceImages,
          disposedSourceImages: disposedSourceImages,
          renderedOutputImages: renderedOutputImages,
          disposedOutputImages: disposedOutputImages,
          highResCacheReleaseCalls: highResCacheReleaseCalls,
        );

    var succeeded = 0;
    var failed = 0;
    String? savedLabel;
    String? lastErrorCode;
    final recentPaths = <String>[];

    void releaseHighResBatchCache(Iterable<String>? targetPaths) {
      PhotoImageProviders.releaseHighResViewerCache(assetPaths: targetPaths);
      highResCacheReleaseCalls += 1;
    }

    final releaseMedia = await MediaReferenceGuard.acquireConfirmed();
    try {
      for (var i = 0; i < total; i++) {
        if (cancelToken?.isCancelled == true) {
          break;
        }

        final entry = boundedEntries[i];
        onProgress?.call(
          BatchPrintProgress(
            currentIndex: i,
            totalCount: total,
            succeededCount: succeeded,
            failedCount: failed,
            isCancelled: false,
            isCompleted: false,
            currentPhotoCaption: entry.photo.caption,
            savedLocationLabel: savedLabel,
            lastErrorCode: lastErrorCode,
          ),
        );

        activePipelines += 1;
        if (activePipelines > maxConcurrentPipelines) {
          maxConcurrentPipelines = activePipelines;
        }

        Uint8List? cardPngBytes;
        try {
          // 1. 解析可选声纹印章数据
          PostcardVoiceStampData? stampData;
          if (includeVoiceStamp) {
            final initial = PostcardVoiceStampResolver.resolveForEntry(
              entry: entry,
              interactionStore: interactionStore,
              coupleSpaceStore: coupleSpaceStore,
            );
            if (initial != null) {
              stampData =
                  await PostcardVoiceStampResolver.refineWithNativeExtractor(
                    initial,
                    coupleSpaceStore: coupleSpaceStore,
                  );
            }
          }

          if (cancelToken?.isCancelled == true) {
            break;
          }

          // 2. 解码单张源图（自动应用 EXIF Orientation 并按 1800px 长边限幅防 48MP OOM）
          final ui.Image? sourceImage = await decodePrintPhoto(
            entry.photo,
          );
          if (sourceImage == null) {
            failed += 1;
            lastErrorCode = 'invalid_image';
          } else {
            decodedSourceImages += 1;
            activeSourceImages += 1;
            if (activeSourceImages > maxConcurrentSourceImages) {
              maxConcurrentSourceImages = activeSourceImages;
            }

            if (onStepTelemetry != null) {
              await onStepTelemetry(i, snapshot());
            }

            ui.Picture? picture;
            ui.Image? outputImage;
            var sourceDisposed = false;
            var outputDisposed = false;
            try {
              if (cancelToken?.isCancelled != true) {
                picture = _recordPrintCardPicture(
                  entry: entry,
                  sourceImage: sourceImage,
                  layout: layout,
                  voiceStamp: stampData,
                  coupleLabel: coupleLabel,
                  togetherDays: togetherDays,
                  accentColor: theme.accent,
                );
                outputImage = await picture.toImage(
                  printWidthPx,
                  printHeightPx,
                );
                renderedOutputImages += 1;
                activeOutputImages += 1;
                if (activeOutputImages > maxConcurrentOutputImages) {
                  maxConcurrentOutputImages = activeOutputImages;
                }
              }
            } finally {
              picture?.dispose();
              // 光栅化完成后第一时间释放源图纹理，绝不等磁盘 I/O
              sourceImage.dispose();
              sourceDisposed = true;
              activeSourceImages -= 1;
              disposedSourceImages += 1;
            }

            try {
              if (outputImage != null && cancelToken?.isCancelled != true) {
                final byteData = await outputImage.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                if (byteData != null && byteData.lengthInBytes > 0) {
                  cardPngBytes = Uint8List.fromList(
                    byteData.buffer.asUint8List(
                      byteData.offsetInBytes,
                      byteData.lengthInBytes,
                    ),
                  );
                }
              }
            } finally {
              if (outputImage != null && !outputDisposed) {
                outputImage.dispose();
                outputDisposed = true;
                activeOutputImages -= 1;
                disposedOutputImages += 1;
              }
              assert(sourceDisposed);
            }
          }

          if (cancelToken?.isCancelled == true) {
            cardPngBytes = null;
            break;
          }

          // 3. 落盘保存至系统相册（此时 GPU/UI Image 均已 100% dispose）
          if (cardPngBytes != null && cardPngBytes.isNotEmpty) {
            final ts = DateTime.now().millisecondsSinceEpoch;
            final tag = layout == PostcardBatchPrintLayout.standard4x6
                ? '4x6'
                : 'polaroid';
            final fileName = 'withyou_print_${tag}_${ts}_${i + 1}.png';
            final saveRes = saveDelegate != null
                ? await saveDelegate(cardPngBytes, fileName)
                : await savePrintPng(cardPngBytes, fileName);
            cardPngBytes = null;
            if (saveRes.ok) {
              succeeded += 1;
              savedLabel = saveRes.label ?? savedLabel ?? 'Pictures/WithYou';
            } else {
              failed += 1;
              lastErrorCode = saveRes.errorCode ?? 'save_failed';
              if (saveRes.errorCode == 'permission_denied' ||
                  saveRes.errorCode == 'disk_full' ||
                  saveRes.errorCode == 'insufficient_space') {
                // 权限拒绝或磁盘已满时立即中止后续无谓渲染
                break;
              }
            }
          }
        } finally {
          activePipelines -= 1;
          recentPaths.add(entry.photo.assetPath);
          if (recentPaths.length >= highResCacheReleaseInterval) {
            releaseHighResBatchCache(List<String>.of(recentPaths));
            recentPaths.clear();
          }
        }

        onProgress?.call(
          BatchPrintProgress(
            currentIndex: i + 1,
            totalCount: total,
            succeededCount: succeeded,
            failedCount: failed,
            isCancelled: cancelToken?.isCancelled == true,
            isCompleted: false,
            currentPhotoCaption: entry.photo.caption,
            savedLocationLabel: savedLabel,
            lastErrorCode: lastErrorCode,
          ),
        );

        // 让出一帧事件循环，确保取消点击与进度条动画 120Hz 即时响应
        await Future<void>.delayed(Duration.zero);
      }
    } finally {
      releaseMedia();
      releaseHighResBatchCache(
        recentPaths.isEmpty ? null : List<String>.of(recentPaths),
      );
      recentPaths.clear();
    }

    final wasCancelled = cancelToken?.isCancelled == true;
    onProgress?.call(
      BatchPrintProgress(
        currentIndex: succeeded + failed,
        totalCount: total,
        succeededCount: succeeded,
        failedCount: failed,
        isCancelled: wasCancelled,
        isCompleted: true,
        savedLocationLabel: savedLabel,
        lastErrorCode: lastErrorCode,
      ),
    );

    return BatchPrintSummary(
      requestedCount: total,
      succeededCount: succeeded,
      failedCount: failed,
      cancelled: wasCancelled,
      telemetry: snapshot(),
      savedLocationLabel: savedLabel,
      lastErrorCode: lastErrorCode,
    );
  }

  /// 单张渲染为 `1200×1800` PNG 字节（供精确尺寸、比例 `2:3` 与 EXIF 旋转像素测试直接调用）。
  @visibleForTesting
  static Future<Uint8List?> renderSinglePrintCardPngForTest({
    required LibraryPhotoEntry entry,
    required PostcardBatchPrintLayout layout,
    PostcardVoiceStampData? voiceStamp,
    String coupleLabel = '与你同框',
    int? togetherDays,
    Color accentColor = const Color(0xFFC68B59),
  }) async {
    final sourceImage = await decodePrintPhoto(entry.photo);
    if (sourceImage == null) return null;
    ui.Picture? picture;
    ui.Image? outputImage;
    try {
      picture = _recordPrintCardPicture(
        entry: entry,
        sourceImage: sourceImage,
        layout: layout,
        voiceStamp: voiceStamp,
        coupleLabel: coupleLabel,
        togetherDays: togetherDays,
        accentColor: accentColor,
      );
      outputImage = await picture.toImage(printWidthPx, printHeightPx);
    } finally {
      picture?.dispose();
      sourceImage.dispose();
    }
    try {
      final byteData = await outputImage.toByteData(
        format: ui.ImageByteFormat.png,
      );
      if (byteData == null) return null;
      return Uint8List.fromList(
        byteData.buffer.asUint8List(
          byteData.offsetInBytes,
          byteData.lengthInBytes,
        ),
      );
    } finally {
      outputImage.dispose();
    }
  }

  static Future<MediaFileActionResult> savePrintPng(
    Uint8List pngBytes,
    String fileName, {
    bool Function()? canPublish,
    bool requirePreauthorized = false,
  }) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+\.png$').hasMatch(fileName)) {
      throw ArgumentError('Invalid print file name');
    }
    File? tempFile;
    try {
      final dir = await MediaImportService.instance
          .resolveExportCacheDirectory();
      tempFile = File('${dir.path}${Platform.pathSeparator}$fileName');
      await tempFile.writeAsBytes(pngBytes, flush: true);
      if (canPublish?.call() == false) return const MediaFileActionResult(ok: false);
      final saved = await MediaImportService.instance.saveFileToGallery(
        tempFile.path,
        displayName: fileName,
        mimeType: 'image/png',
        requirePreauthorized: requirePreauthorized,
        canPublish: canPublish,
      );
      if (saved.ok || saved.errorCode != 'unsupported') {
        return saved;
      }
    } catch (_) {
      // Fall back to direct byte channel below if export dir is unavailable in test mocks.
    } finally {
      if (tempFile != null) {
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } catch (_) {}
      }
    }
    if (requirePreauthorized || canPublish?.call() == false) {
      return const MediaFileActionResult(ok: false);
    }
    return MediaImportService.instance.savePostcardToGalleryDetailed(
      pngBytes,
      fileName: fileName,
    );
  }

  static Future<ui.Image?> decodePrintPhoto(PhotoItem photo, {bool originalOnly = false}) async {
    final rawPath = photo.assetPath.trim();
    if (rawPath.isEmpty || TimeCapsuleEntry.isForbiddenVaultPath(rawPath)) {
      return null;
    }

    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      final key = PhotoImageProviders.extractSyncBlobKey(rawPath);
      if (originalOnly && key != null) {
        if (!PhotoImageProviders.hasCachedSyncBlobOriginal(key)) return null;
        final path = PhotoImageProviders.resolveEffectivePath(rawPath, preferOriginal: true);
        if (path.startsWith(PhotoImageProviders.syncBlobScheme)) return null;
        buffer = await _loadPhotoBuffer(photo, path);
      } else {
        buffer = await _loadPhotoBuffer(photo, rawPath);
      }
      if (buffer == null) return null;
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final srcW = descriptor.width;
      final srcH = descriptor.height;
      if (srcW <= 0 || srcH <= 0) return null;

      int? targetW;
      int? targetH;
      final maxEdge = math.max(srcW, srcH);
      if (maxEdge > _maxSourceDecodeLongEdge) {
        final scale = _maxSourceDecodeLongEdge / maxEdge;
        targetW = math.max(1, (srcW * scale).round());
        targetH = math.max(1, (srcH * scale).round());
      }

      codec = await descriptor.instantiateCodec(
        targetWidth: targetW,
        targetHeight: targetH,
      );
      final frame = await codec.getNextFrame();
      return frame.image;
    } catch (_) {
      return null;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  static Future<ui.ImmutableBuffer?> _loadPhotoBuffer(
    PhotoItem photo,
    String rawPath,
  ) async {
    final key = PhotoImageProviders.extractSyncBlobKey(rawPath);
    if (key != null && !PhotoImageProviders.hasCachedSyncBlobOriginal(key)) {
      await PhotoImageProviders.notifyMissingSyncBlob(rawPath, preferOriginal: true);
    }
    String effectivePath = PhotoImageProviders.resolveEffectivePath(
      rawPath,
      preferOriginal: true,
    );

    if (effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
      try {
        await PhotoImageProviders.notifyMissingSyncBlob(
          rawPath,
          preferOriginal: true,
        );
      } catch (_) {}
      effectivePath = PhotoImageProviders.resolveEffectivePath(
        rawPath,
        preferOriginal: true,
      );
      if (effectivePath.startsWith(PhotoImageProviders.syncBlobScheme)) {
        final thumbFallback = PhotoImageProviders.cachedDiskThumbnailPath(
          photo.sha256,
        );
        if (thumbFallback != null && thumbFallback.isNotEmpty) {
          effectivePath = thumbFallback;
        } else {
          return null;
        }
      }
    }

    if (TimeCapsuleEntry.isForbiddenVaultPath(effectivePath)) {
      return null;
    }

    if (effectivePath.startsWith('assets/') ||
        effectivePath.startsWith('asset:')) {
      final key = effectivePath.startsWith('asset:')
          ? effectivePath.substring('asset:'.length).replaceFirst(RegExp(r'^/+'), '')
          : effectivePath;
      final data = await rootBundle.load(key);
      return ui.ImmutableBuffer.fromUint8List(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
    }

    final file = File(effectivePath);
    if (!await file.exists()) return null;
    final len = await file.length();
    if (len <= 0) return null;
    return ui.ImmutableBuffer.fromFilePath(file.path);
  }

  static ui.Picture _recordPrintCardPicture({
    required LibraryPhotoEntry entry,
    required ui.Image sourceImage,
    required PostcardBatchPrintLayout layout,
    required PostcardVoiceStampData? voiceStamp,
    required String coupleLabel,
    required int? togetherDays,
    required Color accentColor,
  }) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(
        0,
        0,
        printWidthPx.toDouble(),
        printHeightPx.toDouble(),
      ),
    );

    if (layout == PostcardBatchPrintLayout.standard4x6) {
      _paintStandard4x6Card(
        canvas,
        entry: entry,
        sourceImage: sourceImage,
        voiceStamp: voiceStamp,
        coupleLabel: coupleLabel,
        togetherDays: togetherDays,
        accentColor: accentColor,
      );
    } else {
      _paintClassicPolaroidCard(
        canvas,
        entry: entry,
        sourceImage: sourceImage,
        voiceStamp: voiceStamp,
        coupleLabel: coupleLabel,
        togetherDays: togetherDays,
        accentColor: accentColor,
      );
    }
    return recorder.endRecording();
  }

  static void _paintStandard4x6Card(
    Canvas canvas, {
    required LibraryPhotoEntry entry,
    required ui.Image sourceImage,
    required PostcardVoiceStampData? voiceStamp,
    required String coupleLabel,
    required int? togetherDays,
    required Color accentColor,
  }) {
    final photo = entry.photo;
    const fullRect = Rect.fromLTWH(0, 0, 1200, 1800);
    canvas.drawRect(fullRect, Paint()..color = const Color(0xFFFAF8F5));

    final bool hasStamp = voiceStamp != null;
    final double photoBottom = hasStamp ? 1560.0 : 1656.0;
    final Rect frameRect = Rect.fromLTRB(48, 48, 1152, photoBottom);

    // 淡雅相纸压线内衬底框
    canvas.drawRRect(
      RRect.fromRectAndRadius(frameRect, const Radius.circular(12)),
      Paint()..color = const Color(0xFFF1ECE5),
    );

    final bool isWideLandscape = sourceImage.width > sourceImage.height * 1.12;
    if (isWideLandscape) {
      // 横拍照片采用画廊完整画幅居中装裱，既保持 4×6 (2:3) 标准相纸尺寸又不裁断左右合照人物
      _drawImageContainInRect(
        canvas,
        sourceImage,
        frameRect.deflate(20),
        borderRadius: 10,
      );
    } else {
      _drawImageCoverInRect(
        canvas,
        sourceImage,
        frameRect,
        alignment: photo.smartAlignment,
        borderRadius: 12,
      );
    }

    double cursorY = photoBottom + 24;
    if (voiceStamp != null) {
      _paintOffscreenVoiceStamp(
        canvas,
        Rect.fromLTWH(48, cursorY, 1104, 108),
        data: voiceStamp,
        accentColor: accentColor,
      );
      cursorY += 128;
    }

    final String leftMeta = <String>[
      coupleLabel,
      if (togetherDays != null) '相伴 $togetherDays 天' else entry.album.title,
      photo.location,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');

    _paintSingleLineText(
      canvas,
      leftMeta,
      offset: Offset(52, math.min(cursorY + 6, 1726)),
      maxWidth: 820,
      style: const TextStyle(
        fontSize: 25,
        fontWeight: FontWeight.w500,
        color: Color(0xFF5A5047),
        letterSpacing: 0.6,
      ),
    );
    _paintSingleLineText(
      canvas,
      photo.dateLabel,
      offset: Offset(890, math.min(cursorY + 8, 1728)),
      maxWidth: 260,
      textAlign: TextAlign.right,
      style: ThemeTypography.monoMetaStyle(
        fontSize: 24,
        color: const Color(0xFF7D7268),
      ),
    );
  }

  static void _paintClassicPolaroidCard(
    Canvas canvas, {
    required LibraryPhotoEntry entry,
    required ui.Image sourceImage,
    required PostcardVoiceStampData? voiceStamp,
    required String coupleLabel,
    required int? togetherDays,
    required Color accentColor,
  }) {
    final photo = entry.photo;
    const fullRect = Rect.fromLTWH(0, 0, 1200, 1800);
    canvas.drawRect(fullRect, Paint()..color = const Color(0xFFFCF9F4));

    const frameRect = Rect.fromLTRB(72, 72, 1128, 1320);
    _drawImageCoverInRect(
      canvas,
      sourceImage,
      frameRect,
      alignment: photo.smartAlignment,
      borderRadius: 24,
    );

    final String locWeather = <String>[
      photo.location,
      photo.weatherTag,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');
    if (locWeather.isNotEmpty) {
      final pillTp = _layoutText(
        locWeather,
        maxWidth: 460,
        maxLines: 1,
        style: const TextStyle(
          fontSize: 24,
          color: Colors.white,
          letterSpacing: 0.5,
        ),
      );
      try {
        final pillW = pillTp.width + 36;
        final pillH = pillTp.height + 18;
        final pillRect = Rect.fromLTWH(
          frameRect.right - pillW - 24,
          frameRect.bottom - pillH - 22,
          pillW,
          pillH,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(pillRect, const Radius.circular(999)),
          Paint()..color = const Color(0x9E241F1B),
        );
        pillTp.paint(canvas, Offset(pillRect.left + 18, pillRect.top + 9));
      } finally {
        pillTp.dispose();
      }
    }

    double cursorY = 1356;
    final String caption = photo.caption.trim();
    if (caption.isNotEmpty) {
      final capTp = _layoutText(
        caption,
        maxWidth: 1056,
        maxLines: voiceStamp != null ? 1 : 2,
        style: const TextStyle(
          fontSize: 38,
          height: 1.36,
          fontWeight: FontWeight.w500,
          color: Color(0xFF241F1B),
        ),
      );
      try {
        capTp.paint(canvas, Offset(72, cursorY));
        cursorY += capTp.height + 22;
      } finally {
        capTp.dispose();
      }
    }

    if (voiceStamp != null) {
      _paintOffscreenVoiceStamp(
        canvas,
        Rect.fromLTWH(72, cursorY, 1056, 114),
        data: voiceStamp,
        accentColor: accentColor,
      );
    }

    canvas.drawRect(
      const Rect.fromLTWH(72, 1692, 1056, 1.6),
      Paint()..color = const Color(0x1C241F1B),
    );

    canvas.drawCircle(
      const Offset(84, 1734),
      8,
      Paint()..color = accentColor,
    );
    final String footerLeft = <String>[
      coupleLabel,
      if (togetherDays != null) '相伴 $togetherDays 天' else entry.album.title,
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');

    _paintSingleLineText(
      canvas,
      footerLeft,
      offset: const Offset(104, 1717),
      maxWidth: 740,
      style: const TextStyle(
        fontSize: 26,
        color: Color(0xFF524940),
        letterSpacing: 0.6,
      ),
    );
    _paintSingleLineText(
      canvas,
      photo.dateLabel,
      offset: const Offset(868, 1718),
      maxWidth: 260,
      textAlign: TextAlign.right,
      style: ThemeTypography.monoMetaStyle(
        fontSize: 25,
        color: const Color(0xFF786E65),
      ),
    );
  }

  static void _paintOffscreenVoiceStamp(
    Canvas canvas,
    Rect rect, {
    required PostcardVoiceStampData data,
    required Color accentColor,
  }) {
    final rrect = RRect.fromRectAndRadius(rect, const Radius.circular(22));
    canvas.drawRRect(rrect, Paint()..color = const Color(0x0E241F1B));
    canvas.drawRRect(
      rrect,
      Paint()
        ..color = const Color(0x26241F1B)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4,
    );

    final badgeTp = _layoutText(
      data.formattedDuration,
      maxWidth: 160,
      maxLines: 1,
      style: ThemeTypography.monoMetaStyle(
        fontSize: 23,
        fontWeight: FontWeight.w600,
        color: const Color(0xFF2E2722),
      ),
    );
    late final Rect badgeRect;
    late final double badgeH;
    try {
      final badgeW = badgeTp.width + 32;
      badgeH = badgeTp.height + 12;
      badgeRect = Rect.fromLTWH(
        rect.right - badgeW - 22,
        rect.top + 16,
        badgeW,
        badgeH,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(badgeRect, const Radius.circular(999)),
        Paint()..color = const Color(0x16241F1B),
      );
      badgeTp.paint(canvas, Offset(badgeRect.left + 16, badgeRect.top + 6));
    } finally {
      badgeTp.dispose();
    }

    final barsRect = Rect.fromLTRB(
      rect.left + 24,
      rect.top + 16,
      badgeRect.left - 20,
      rect.top + 16 + badgeH,
    );
    VoiceWaveformStampPainter.paintBarsOnCanvas(
      canvas,
      barsRect,
      bars: data.bars,
      primaryColor: const Color(0xB8332C26),
      peakAccentColor: accentColor,
    );

    _paintSingleLineText(
      canvas,
      '留声印记',
      offset: Offset(rect.left + 24, rect.bottom - 34),
      maxWidth: 320,
      style: const TextStyle(
        fontSize: 20,
        color: Color(0xFF786E65),
        letterSpacing: 0.8,
      ),
    );
    _paintSingleLineText(
      canvas,
      data.formattedRecordedDate,
      offset: Offset(rect.right - 262, rect.bottom - 34),
      maxWidth: 240,
      textAlign: TextAlign.right,
      style: ThemeTypography.monoMetaStyle(
        fontSize: 20,
        color: const Color(0xFF786E65),
      ),
    );
  }

  static void _drawImageCoverInRect(
    Canvas canvas,
    ui.Image image,
    Rect destRect, {
    required Alignment alignment,
    required double borderRadius,
  }) {
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    if (imgW <= 0 || imgH <= 0 || destRect.isEmpty) return;

    final scale = math.max(destRect.width / imgW, destRect.height / imgH);
    final srcW = destRect.width / scale;
    final srcH = destRect.height / scale;
    final alignX = ((alignment.x + 1.0) * 0.5).clamp(0.0, 1.0);
    final alignY = ((alignment.y + 1.0) * 0.5).clamp(0.0, 1.0);
    final double srcLeft = ((imgW - srcW) * alignX)
        .clamp(0.0, math.max(0.0, imgW - srcW))
        .toDouble();
    final double srcTop = ((imgH - srcH) * alignY)
        .clamp(0.0, math.max(0.0, imgH - srcH))
        .toDouble();

    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(destRect, Radius.circular(borderRadius)),
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(srcLeft, srcTop, srcW, srcH),
      destRect,
      Paint()
        ..isAntiAlias = true
        ..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  static void _drawImageContainInRect(
    Canvas canvas,
    ui.Image image,
    Rect bounds, {
    required double borderRadius,
  }) {
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    if (imgW <= 0 || imgH <= 0 || bounds.isEmpty) return;

    final scale = math.min(bounds.width / imgW, bounds.height / imgH);
    final drawW = imgW * scale;
    final drawH = imgH * scale;
    final dest = Rect.fromLTWH(
      bounds.left + (bounds.width - drawW) * 0.5,
      bounds.top + (bounds.height - drawH) * 0.5,
      drawW,
      drawH,
    );

    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(dest, Radius.circular(borderRadius)),
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, imgW, imgH),
      dest,
      Paint()
        ..isAntiAlias = true
        ..filterQuality = FilterQuality.medium,
    );
    canvas.restore();
  }

  static TextPainter _layoutText(
    String text, {
    required double maxWidth,
    required int maxLines,
    required TextStyle style,
    TextAlign textAlign = TextAlign.left,
  }) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textAlign: textAlign,
      maxLines: maxLines,
      ellipsis: '…',
    )..layout(maxWidth: maxWidth);
    return tp;
  }

  static void _paintSingleLineText(
    Canvas canvas,
    String text, {
    required Offset offset,
    required double maxWidth,
    required TextStyle style,
    TextAlign textAlign = TextAlign.left,
  }) {
    if (text.trim().isEmpty) return;
    final tp = _layoutText(
      text,
      maxWidth: maxWidth,
      maxLines: 1,
      style: style,
      textAlign: textAlign,
    );
    try {
      final dx = textAlign == TextAlign.right
          ? offset.dx + (maxWidth - tp.width)
          : offset.dx;
      tp.paint(canvas, Offset(dx, offset.dy));
    } finally {
      tp.dispose();
    }
  }
}
