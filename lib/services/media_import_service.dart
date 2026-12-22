import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/image_providers.dart';
import '../models/duplicate_storage_models.dart';
import 'diagnostic_log_service.dart';
import 'duplicate_photo_merge_verifier.dart';
import 'startup_digest_service.dart';

part 'imported_photo_record.dart';
part 'recent_memory_searches.dart';

/// 磁盘二级缩略图查询/构建结果。
@immutable
class MediaThumbnailResult {
  const MediaThumbnailResult({this.thumbPath, this.dHash, this.sha256});

  final String? thumbPath;
  final String? dHash;
  final String? sha256;

  static MediaThumbnailResult? fromRaw(Object? raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      return MediaThumbnailResult(thumbPath: raw.trim());
    }
    if (raw is! Map) return null;
    if (raw['ok'] == false) return null;
    final rawThumb = raw['thumbPath'];
    final rawDHash = raw['dHash'];
    final rawSha = raw['sha256'];
    final thumbPath = rawThumb is String && rawThumb.trim().isNotEmpty
        ? rawThumb.trim()
        : null;
    final dHash = rawDHash is String && rawDHash.trim().isNotEmpty
        ? rawDHash.trim()
        : null;
    final sha256 = rawSha is String && rawSha.trim().isNotEmpty
        ? rawSha.trim()
        : null;
    // 原生拒收路径可能仅回填传入的 sha256；必须存在有效 thumbPath 或 dHash 才视作成功结果。
    if (thumbPath == null && dHash == null) return null;
    return MediaThumbnailResult(
      thumbPath: thumbPath,
      dHash: dHash,
      sha256: sha256,
    );
  }
}

/// 临时文件导出至系统相册或系统分享面板的结果。
@immutable
class MediaFileActionResult {
  const MediaFileActionResult({required this.ok, this.label, this.errorCode});

  final bool ok;
  final String? label;
  final String? errorCode;

  static MediaFileActionResult fromRaw(Object? raw) {
    if (raw is bool) {
      return MediaFileActionResult(ok: raw, errorCode: raw ? null : 'io_error');
    }
    if (raw is! Map) {
      return const MediaFileActionResult(ok: false, errorCode: 'io_error');
    }
    final ok = raw['ok'] == true;
    final rawLabel = raw['label'];
    final rawError = raw['errorCode'];
    final label = rawLabel is String && rawLabel.trim().isNotEmpty
        ? rawLabel.trim()
        : null;
    final errorCode = rawError is String && rawError.trim().isNotEmpty
        ? DiagnosticLogService.sanitizeToken(rawError, fallback: 'io_error')
        : (ok ? null : 'io_error');
    return MediaFileActionResult(ok: ok, label: label, errorCode: errorCode);
  }
}

/// 存储空间健康体检与孤儿媒体 GC 结构化报告。
@immutable
class StorageHealthReport {
  const StorageHealthReport({
    this.lowSpace = false,
    this.orphanCount = 0,
    this.orphanBytes = 0,
    this.reclaimedBytes = 0,
    this.photoCount = 0,
    this.photoBytes = 0,
    this.motionBytes = 0,
    this.audioCount = 0,
    this.audioBytes = 0,
    this.voiceNoteCount = 0,
    this.voiceNoteBytes = 0,
    this.thumbCacheBytes = 0,
    this.thumbPyramidBytes = 0,
    this.syncBlobsBytes = 0,
    this.vaultBytes = 0,
    this.categoryProtectedMediaBytes,
    this.categoryThumbnailBytes,
    this.categorySharedMediaBytes,
    this.categorySyncStagingBytes,
  });

  static const StorageHealthReport empty = StorageHealthReport();

  final bool lowSpace;

  final int orphanCount;
  final int orphanBytes;
  final int reclaimedBytes;
  final int photoCount;
  final int photoBytes;
  final int motionBytes;
  final int audioCount;
  final int audioBytes;
  final int voiceNoteCount;
  final int voiceNoteBytes;
  final int thumbCacheBytes;
  final int thumbPyramidBytes;
  final int syncBlobsBytes;
  final int vaultBytes;

  /// Null means the scan was unavailable or incomplete, not zero bytes.
  final int? categoryProtectedMediaBytes;
  final int? categoryThumbnailBytes;
  final int? categorySharedMediaBytes;
  final int? categorySyncStagingBytes;

  int get totalBytes =>
      photoBytes +
      motionBytes +
      audioBytes +
      voiceNoteBytes +
      thumbCacheBytes +
      thumbPyramidBytes +
      syncBlobsBytes +
      vaultBytes;

  factory StorageHealthReport.fromMap(Map<Object?, Object?> raw) {
    return StorageHealthReport(
      lowSpace: raw['lowSpace'] == true,
      orphanCount: _nonNegativeInt(raw['orphanCount']),
      orphanBytes: _nonNegativeInt(raw['orphanBytes']),
      reclaimedBytes: _nonNegativeInt(raw['reclaimedBytes']),
      photoCount: _nonNegativeInt(raw['photoCount']),
      photoBytes: _nonNegativeInt(raw['photoBytes']),
      motionBytes: _nonNegativeInt(raw['motionBytes']),
      audioCount: _nonNegativeInt(raw['audioCount']),
      audioBytes: _nonNegativeInt(raw['audioBytes']),
      voiceNoteCount: _nonNegativeInt(raw['voiceNoteCount']),
      voiceNoteBytes: _nonNegativeInt(raw['voiceNoteBytes']),
      thumbCacheBytes: _nonNegativeInt(raw['thumbCacheBytes']),
      thumbPyramidBytes: _nonNegativeInt(raw['thumbPyramidBytes']),
      syncBlobsBytes: _nonNegativeInt(raw['syncBlobsBytes']),
      vaultBytes: _nonNegativeInt(raw['vaultBytes']),
      categoryProtectedMediaBytes: _knownStorageBytes(
        raw['categoryProtectedMediaBytes'],
      ),
      categoryThumbnailBytes: _knownStorageBytes(raw['categoryThumbnailBytes']),
      categorySharedMediaBytes: _knownStorageBytes(
        raw['categorySharedMediaBytes'],
      ),
      categorySyncStagingBytes: _knownStorageBytes(
        raw['categorySyncStagingBytes'],
      ),
    );
  }
}

int? _knownStorageBytes(Object? value) =>
    value is int && value >= 0 ? value : null;

/// 原生设备内存分档探测结果。
@immutable
class DeviceMemoryTierInfo {
  const DeviceMemoryTierInfo({
    required this.tier,
    this.memoryClassMb = 256,
    this.totalMemMb = 6144,
    this.isLowRam = false,
  });

  static const DeviceMemoryTierInfo fallback = DeviceMemoryTierInfo(
    tier: 'mid',
  );

  /// 规范化内存分档：`'low'` / `'mid'` / `'high'`。
  final String tier;
  final int memoryClassMb;
  final int totalMemMb;
  final bool isLowRam;

  factory DeviceMemoryTierInfo.fromRaw(Object? raw) {
    if (raw is String) {
      return DeviceMemoryTierInfo(tier: _normalizeTier(raw));
    }
    if (raw is! Map) return fallback;
    final rawTier = raw['tier'];
    return DeviceMemoryTierInfo(
      tier: _normalizeTier(rawTier is String ? rawTier : null),
      memoryClassMb: _nonNegativeInt(raw['memoryClassMb'], fallback: 256),
      totalMemMb: _nonNegativeInt(raw['totalMemMb'], fallback: 6144),
      isLowRam: raw['isLowRam'] == true,
    );
  }

  static String _normalizeTier(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'low' => 'low',
      'high' => 'high',
      _ => 'mid',
    };
  }
}

/// 媒体导入实时进度事件。
class MediaImportProgress {
  const MediaImportProgress({
    required this.operationId,
    required this.processed,
    required this.total,
    required this.succeeded,
    required this.failed,
  });

  final String operationId;
  final int processed;
  final int total;
  final int succeeded;
  final int failed;

  double get fraction => total <= 0 ? 0.0 : (processed / total).clamp(0.0, 1.0);

  static MediaImportProgress? fromEvent(Object? raw) {
    if (raw is! Map) return null;
    final opId = raw['operationId'];
    final processed = raw['processed'];
    final total = raw['total'];
    final succeeded = raw['succeeded'];
    final failed = raw['failed'];
    if (opId is! String ||
        opId.isEmpty ||
        processed is! num ||
        total is! num ||
        succeeded is! num ||
        failed is! num) {
      return null;
    }
    return MediaImportProgress(
      operationId: opId,
      processed: processed.toInt(),
      total: total.toInt(),
      succeeded: succeeded.toInt(),
      failed: failed.toInt(),
    );
  }
}

enum MediaImportStatus { cancelled, success, partial, failure }

/// 本地音频（相册专属剧场配乐）选择与校验状态。
enum AudioPickStatus { success, cancelled, failure }

/// 本地音频安全导入结果。
@immutable
class AudioPickResult {
  const AudioPickResult({
    required this.status,
    this.path,
    this.title,
    this.durationMs,
    this.errorCode,
  });

  final AudioPickStatus status;
  final String? path;
  final String? title;
  final int? durationMs;
  final String? errorCode;

  static AudioPickResult fromRaw(Object? raw) {
    if (raw is! Map) {
      return const AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: 'io_error',
      );
    }
    final statusRaw = raw['status'];
    if (statusRaw == 'cancelled') {
      return const AudioPickResult(status: AudioPickStatus.cancelled);
    }
    if (statusRaw == 'success') {
      final path = raw['path'];
      if (path is! String || path.trim().isEmpty) {
        return const AudioPickResult(
          status: AudioPickStatus.failure,
          errorCode: 'decode_failed',
        );
      }
      final rawTitle = raw['title'];
      final rawDuration = raw['durationMs'];
      final title = rawTitle is String && rawTitle.trim().isNotEmpty
          ? rawTitle.trim()
          : '自定义配乐';
      final durationMs =
          rawDuration is num && rawDuration.isFinite && rawDuration > 0
          ? rawDuration.toInt()
          : null;
      return AudioPickResult(
        status: AudioPickStatus.success,
        path: path,
        title: title,
        durationMs: durationMs,
      );
    }
    final rawCode = raw['errorCode'];
    final code = rawCode is String && rawCode.trim().isNotEmpty
        ? DiagnosticLogService.sanitizeToken(rawCode, fallback: 'io_error')
        : 'io_error';
    return AudioPickResult(status: AudioPickStatus.failure, errorCode: code);
  }
}

class SkippedImportItem {
  const SkippedImportItem({
    required this.index,
    required this.matchedPhotoId,
    this.originalPath,
    this.originalSha256,
  });

  final int index;
  final String matchedPhotoId;
  final String? originalPath;
  final String? originalSha256;

  Future<bool> verifyOriginal({
    required String currentPath,
    required String? currentSha256,
  }) async {
    final path = originalPath;
    final digest = originalSha256;
    if (path == null ||
        path != currentPath ||
        digest == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
        currentSha256?.toLowerCase() != digest) {
      return false;
    }
    final verified = await defaultLocalMediaFileVerifier(path);
    return verified.isHealthy && verified.sha256 == digest;
  }
}

class MediaImportResult {
  const MediaImportResult({
    required this.operationId,
    required this.status,
    required this.photos,
    required this.failureCount,
    this.failureReasons = const <String>[],
    this.failedItems = const <int, String>{},
    this.journalPersisted = true,
    this.errorCode,
    this.skippedItems = const <SkippedImportItem>[],
    this.batchId,
    this.chunkIndex,
    this.attemptId,
    this.sourceIndices = const <int>[],
  });

  final String? operationId;
  final MediaImportStatus status;
  final List<ImportedPhotoRecord> photos;
  final int failureCount;
  final List<String> failureReasons;

  /// Failure indexes are relative to the submitted native import batch.
  final Map<int, String> failedItems;

  /// False when native committed files but could not persist the `ready` journal (C-02b).
  final bool journalPersisted;

  /// Optional top-level native error code (for example `journal_write_failed`).
  final String? errorCode;
  final List<SkippedImportItem> skippedItems;
  int get skippedCount => skippedItems.length;
  final String? batchId;
  final int? chunkIndex;
  final int? attemptId;
  final List<int> sourceIndices;
}

/// Structured result returned by [MediaImportService.getPendingImportFilesDetailed]
/// so callers never mistake a staging directory read failure for an empty directory.
class PendingStagingFilesResult {
  const PendingStagingFilesResult({
    required this.files,
    this.readFailed = false,
  });

  final List<String> files;
  final bool readFailed;
}

/// Structured result returned by [MediaImportService.listPendingImportsDetailed].
/// Distinguishes read failures, malformed entries, unreadable native journals,
/// in-progress operations, and legacy list-only responses so recovery never
/// treats an unverified empty list as safe to clear.
class PendingImportScanResult {
  const PendingImportScanResult({
    required this.batches,
    this.malformedCount = 0,
    this.unreadableCount = 0,
    this.inProgressCount = 0,
    this.readFailed = false,
    this.legacyResponse = false,
  });

  final List<MediaImportResult> batches;
  final int malformedCount;
  final int unreadableCount;
  final int inProgressCount;
  final bool readFailed;
  final bool legacyResponse;

  bool get hasUnresolvedIssues =>
      readFailed || malformedCount > 0 || unreadableCount > 0;

  bool get hasDeferredWork => inProgressCount > 0;

  /// True only when a structured native response verified zero batches,
  /// zero unreadable/malformed entries, and zero in-progress operations.
  bool get isVerifiedClean =>
      !readFailed &&
      !legacyResponse &&
      malformedCount == 0 &&
      unreadableCount == 0 &&
      inProgressCount == 0 &&
      batches.isEmpty;
}

/// 媒体导入服务：通过原生通道调用系统照片选择器、系统相机、缩略图缓存、空间体检与安全删除。
class MediaImportService {
  MediaImportService._();

  int _nextExport = 0;

  static final MediaImportService instance = MediaImportService._();

  /// V7.0 单批导入上限升级至 100 张。
  static const int maxImportBatchSize = 100;

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/media',
  );
  static const MethodChannel _storageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  static const MethodChannel _coupleSyncChannel = MethodChannel(
    'couple_photo_prototype/couple_sync',
  );
  static const EventChannel _progressChannel = EventChannel(
    'couple_photo_prototype/media_progress',
  );
  static final RegExp _sha256Hex64Pattern = RegExp(r'^[0-9a-f]{64}$');
  final Map<String, Future<String?>> _inFlightPyramidThumbs =
      <String, Future<String?>>{};
  bool _coupleSyncThumbChannelMissing = false;
  int _progressStreamToken = 0;

  /// Watches optional progress without delaying import completion.
  // Keep cancellation attached to the channel, which remains open after import.
  Stream<MediaImportProgress> watchImportProgress() => _progressChannel
      .receiveBroadcastStream(++_progressStreamToken)
      .map(MediaImportProgress.fromEvent)
      .where((progress) => progress != null)
      .cast<MediaImportProgress>()
      .handleError(
        (Object _) {},
        test: (error) =>
            error is PlatformException || error is MissingPluginException,
      );

  static const _failedResult = MediaImportResult(
    operationId: null,
    status: MediaImportStatus.failure,
    photos: <ImportedPhotoRecord>[],
    failureCount: 0,
  );

  Future<MediaImportResult> pickPhotosDetailed({
    bool spaceSaver = false,
    int? maxCount,
  }) {
    final args = <String, dynamic>{
      if (spaceSaver) 'spaceSaver': true,
      if (maxCount != null) 'maxCount': maxCount.clamp(1, maxImportBatchSize),
    };
    return _importDetailed(
      'pickPhotosDetailed',
      arguments: args.isEmpty ? null : args,
    );
  }

  Future<MediaImportResult> capturePhotoDetailed() =>
      _importDetailed('capturePhotoDetailed');

  /// 通过原生 MediaStore Content URI 列表批量原图零损导入（供内置全分类选图器直连）。
  Future<MediaImportResult> importUrisDetailed(
    List<String> uris, {
    bool spaceSaver = false,
    int maxCount = maxImportBatchSize,
    String? operationId,
    String? batchId,
    int? chunkIndex,
    int? attemptId,
    List<int>? sourceIndices,
    List<Map<String, String>>? exactSkipCandidates,
  }) async {
    final clampedMax = maxCount.clamp(1, maxImportBatchSize);
    final cleanUris = uris
        .map((uri) => uri.trim())
        .where((uri) => uri.isNotEmpty)
        .take(clampedMax)
        .toList(growable: false);
    if (cleanUris.isEmpty) {
      return const MediaImportResult(
        operationId: null,
        status: MediaImportStatus.cancelled,
        photos: <ImportedPhotoRecord>[],
        failureCount: 0,
      );
    }
    return _importDetailed(
      'importUrisDetailed',
      arguments: <String, dynamic>{
        'uris': cleanUris,
        'spaceSaver': spaceSaver,
        'maxCount': clampedMax,
        'operationId': ?operationId,
        'batchId': ?batchId,
        'chunkIndex': ?chunkIndex,
        'attemptId': ?attemptId,
        'sourceIndices': ?sourceIndices,
        'exactSkipCandidates': ?exactSkipCandidates,
      },
    );
  }

  Future<MediaImportResult> _importDetailed(
    String method, {
    Map<String, dynamic>? arguments,
  }) async {
    try {
      final raw = arguments == null
          ? await _channel.invokeMethod<Object?>(method)
          : await _channel.invokeMethod<Object?>(method, arguments);
      return _decodeResult(raw);
    } on PlatformException {
      return _failedResult;
    } on MissingPluginException {
      return _failedResult;
    } on FormatException {
      return _failedResult;
    }
  }

  static ({
    List<Object?> rawBatches,
    int unreadableCount,
    int inProgressCount,
    bool legacyResponse,
  })
  _parsePendingEnvelope(Object? raw) {
    if (raw is List) {
      return (
        rawBatches: raw,
        unreadableCount: 0,
        inProgressCount: 0,
        legacyResponse: true,
      );
    }
    if (raw is Map) {
      final rawBatches = raw['batches'];
      final unreadable = raw['unreadableCount'];
      final inProgress = raw['inProgressCount'];
      if (rawBatches is! List ||
          unreadable is! int ||
          unreadable < 0 ||
          inProgress is! int ||
          inProgress < 0) {
        throw const FormatException('Invalid pending imports');
      }
      return (
        rawBatches: rawBatches,
        unreadableCount: unreadable,
        inProgressCount: inProgress,
        legacyResponse: false,
      );
    }
    throw const FormatException('Invalid pending imports');
  }

  Future<List<MediaImportResult>> listPendingImports() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('listPendingImports');
      final envelope = _parsePendingEnvelope(raw);
      return List<MediaImportResult>.unmodifiable(
        envelope.rawBatches.map(_decodeResult),
      );
    } on PlatformException {
      throw PlatformException(code: 'media_import_unavailable');
    } on MissingPluginException {
      throw PlatformException(code: 'media_import_unavailable');
    }
  }

  /// Scans pending native import journals while isolating malformed entries and
  /// preserving unreadable/in-progress counts from the native layer.
  Future<PendingImportScanResult> listPendingImportsDetailed() async {
    Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>('listPendingImports');
    } on PlatformException {
      return const PendingImportScanResult(
        batches: <MediaImportResult>[],
        readFailed: true,
      );
    } on MissingPluginException {
      return const PendingImportScanResult(
        batches: <MediaImportResult>[],
        readFailed: true,
      );
    }

    final ({
      List<Object?> rawBatches,
      int unreadableCount,
      int inProgressCount,
      bool legacyResponse,
    })
    envelope;
    try {
      envelope = _parsePendingEnvelope(raw);
    } on FormatException {
      return const PendingImportScanResult(
        batches: <MediaImportResult>[],
        readFailed: true,
      );
    }

    final decoded = <MediaImportResult>[];
    var malformedCount = 0;
    for (final item in envelope.rawBatches) {
      try {
        decoded.add(_decodeResult(item));
      } on FormatException {
        malformedCount++;
      }
    }
    return PendingImportScanResult(
      batches: List<MediaImportResult>.unmodifiable(decoded),
      malformedCount: malformedCount,
      unreadableCount: envelope.unreadableCount,
      inProgressCount: envelope.inProgressCount,
      readFailed: false,
      legacyResponse: envelope.legacyResponse,
    );
  }

  Future<bool> acknowledgeImport(String operationId) async {
    try {
      return await _channel.invokeMethod<bool>('acknowledgeImport', {
            'operationId': operationId,
          }) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } on TypeError {
      return false;
    }
  }

  static bool _isVirtualOrNonLocalPath(String rawPath) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return true;
    final lower = trimmed.toLowerCase();
    return lower.startsWith('assets/') || lower.startsWith('sync://');
  }

  /// 通过金字塔缩略图通道按档位（`scrub`=120px / `micro`=256px / `preview`=720px）生成或命中 WebP 磁盘缓存，
  /// 严守暗室隔离红线，仅允许公开媒体路径，并在生成后立即注册到 [PhotoImageProviders]。
  Future<String?> getOrBuildPyramidThumb({
    required String sourcePath,
    required String sha256,
    String tier = 'scrub',
    MethodChannel? coupleSyncChannelOverride,
  }) {
    final cleanPath = sourcePath.trim();
    final cleanSha = sha256.trim().toLowerCase();
    final cleanTier = tier.trim().toLowerCase();
    if (_isVirtualOrNonLocalPath(cleanPath) ||
        !_sha256Hex64Pattern.hasMatch(cleanSha) ||
        !StartupDigestService.isSafePublicCoverPath(cleanPath)) {
      return Future<String?>.value(null);
    }
    if (coupleSyncChannelOverride == null && _coupleSyncThumbChannelMissing) {
      return Future<String?>.value(null);
    }
    final decodeTier = cleanTier == 'scrub'
        ? PhotoDecodeTier.scrubMicro
        : PhotoDecodeTier.microGrid;
    final cached = PhotoImageProviders.cachedDiskThumbnailPath(
      cleanSha,
      tier: decodeTier,
    );
    if (cached != null && cached.isNotEmpty) {
      return Future<String?>.value(cached);
    }
    final dedupKey = '$cleanSha::$cleanTier';
    final inFlight = _inFlightPyramidThumbs[dedupKey];
    if (inFlight != null) {
      return inFlight;
    }
    final channel = coupleSyncChannelOverride ?? _coupleSyncChannel;
    final future = () async {
      try {
        final raw = await channel.invokeMapMethod<Object?, Object?>(
          'getOrBuildThumb',
          <String, Object?>{
            'sourcePath': cleanPath,
            'sha256': cleanSha,
            'tier': cleanTier,
          },
        );
        if (raw == null || raw['ok'] != true) return null;
        final outPath = (raw['path'] as String?)?.trim() ?? '';
        if (outPath.isEmpty ||
            !StartupDigestService.isSafePublicCoverPath(outPath)) {
          return null;
        }
        PhotoImageProviders.registerDiskThumbnail(
          cleanSha,
          outPath,
          tier: decodeTier,
        );
        return outPath;
      } on MissingPluginException {
        if (coupleSyncChannelOverride == null) {
          _coupleSyncThumbChannelMissing = true;
        }
        return null;
      } on PlatformException {
        return null;
      } catch (_) {
        return null;
      } finally {
        _inFlightPyramidThumbs.remove(dedupKey);
      }
    }();
    _inFlightPyramidThumbs[dedupKey] = future;
    return future;
  }

  @visibleForTesting
  void resetPyramidThumbStateForTesting() {
    _coupleSyncThumbChannelMissing = false;
    _inFlightPyramidThumbs.clear();
  }

  static final RegExp _sha256Hex64 = RegExp(r'^[0-9a-f]{64}$');

  /// 触发原生 `ThumbPyramidCache.evictToBudget()` 按 LRU 空间预算驱逐超限缩略图（安全可重绘）。
  Future<Map<String, Object?>> evictThumbPyramidBudget({
    MethodChannel? coupleSyncChannelOverride,
  }) async {
    if (_coupleSyncThumbChannelMissing && coupleSyncChannelOverride == null) {
      return const <String, Object?>{'ok': false, 'skipped': true};
    }
    final channel = coupleSyncChannelOverride ?? _coupleSyncChannel;
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(
        'evictThumbBudget',
      );
      if (raw == null) return const <String, Object?>{'ok': false};
      return raw.map((k, v) => MapEntry(k.toString(), v));
    } on MissingPluginException {
      if (coupleSyncChannelOverride == null) {
        _coupleSyncThumbChannelMissing = true;
      }
      return const <String, Object?>{'ok': false, 'unsupported': true};
    } on PlatformException {
      return const <String, Object?>{'ok': false};
    } on TypeError {
      return const <String, Object?>{'ok': false};
    }
  }

  /// 触发原生 `ThumbPyramidCache.pruneOrphans()` 清理已无任何相册/回收站/同步引用的孤儿缩略图。
  Future<Map<String, Object?>> pruneThumbPyramidOrphans(
    Set<String> referencedSha256s, {
    MethodChannel? coupleSyncChannelOverride,
  }) async {
    if (_coupleSyncThumbChannelMissing && coupleSyncChannelOverride == null) {
      return const <String, Object?>{'ok': false, 'skipped': true};
    }
    final normalized = <String>{
      for (final raw in referencedSha256s)
        if (_sha256Hex64.hasMatch(raw.trim().toLowerCase()))
          raw.trim().toLowerCase(),
    };
    final channel = coupleSyncChannelOverride ?? _coupleSyncChannel;
    try {
      final raw = await channel.invokeMapMethod<Object?, Object?>(
        'pruneThumbOrphans',
        <String, Object?>{
          'referencedSha256s': normalized.toList(growable: false),
        },
      );
      if (raw == null) return const <String, Object?>{'ok': false};
      return raw.map((k, v) => MapEntry(k.toString(), v));
    } on MissingPluginException {
      if (coupleSyncChannelOverride == null) {
        _coupleSyncThumbChannelMissing = true;
      }
      return const <String, Object?>{'ok': false, 'unsupported': true};
    } on PlatformException {
      return const <String, Object?>{'ok': false};
    } on TypeError {
      return const <String, Object?>{'ok': false};
    }
  }

  /// SLIM-02 安全缩略图金字塔维护协调器：
  /// - 区分预算驱逐（`evictThumbBudget`）与孤儿清理（`pruneThumbOrphans`）；
  /// - 冻结期、备份/恢复/迁移进行中、页面销毁均直接中止；
  /// - 仅在全部相关数据源（图库/双人空间/仪式）已加载完成且无读取错误、且无未计算 sha256 的本地照时，
  ///   才允许执行破坏性 `pruneThumbOrphans`，严防将加载失败或空态误判为空相册。
  Future<({bool budgetEvicted, bool orphansPruned, int referencedCount})>
  runSafeThumbPyramidMaintenance({
    required bool libraryLoaded,
    required bool libraryLoadFailed,
    required bool coupleSpaceLoaded,
    required bool coupleSpaceLoadFailed,
    required bool ritualsLoaded,
    required bool storageFrozen,
    required bool backupOrMigrationActive,
    required bool hasUnindexedLocalPhotos,
    required Set<String> Function() collectReferencedSha256s,
    bool Function()? shouldContinue,
    MethodChannel? coupleSyncChannelOverride,
  }) async {
    bool canProceed() =>
        !storageFrozen &&
        !backupOrMigrationActive &&
        (shouldContinue?.call() ?? true);

    if (!canProceed()) {
      return (budgetEvicted: false, orphansPruned: false, referencedCount: 0);
    }

    bool isThumbMaintenanceOk(Map<String, dynamic> res) =>
        res['ok'] == true ||
        res.containsKey('deletedFiles') ||
        res.containsKey('evictedCount') ||
        res.containsKey('evictedFileNames');

    var budgetEvicted = false;
    final budgetRes = await evictThumbPyramidBudget(
      coupleSyncChannelOverride: coupleSyncChannelOverride,
    );
    if (isThumbMaintenanceOk(budgetRes)) {
      budgetEvicted = true;
    }

    if (!canProceed()) {
      return (
        budgetEvicted: budgetEvicted,
        orphansPruned: false,
        referencedCount: 0,
      );
    }

    final bool orphanPreconditionsMet =
        libraryLoaded &&
        !libraryLoadFailed &&
        coupleSpaceLoaded &&
        !coupleSpaceLoadFailed &&
        ritualsLoaded &&
        !hasUnindexedLocalPhotos;
    if (!orphanPreconditionsMet) {
      return (
        budgetEvicted: budgetEvicted,
        orphansPruned: false,
        referencedCount: 0,
      );
    }

    final refs = <String>{
      for (final raw in collectReferencedSha256s())
        if (_sha256Hex64.hasMatch(raw.trim().toLowerCase()))
          raw.trim().toLowerCase(),
    };
    if (!canProceed()) {
      return (
        budgetEvicted: budgetEvicted,
        orphansPruned: false,
        referencedCount: refs.length,
      );
    }

    final pruneRes = await pruneThumbPyramidOrphans(
      refs,
      coupleSyncChannelOverride: coupleSyncChannelOverride,
    );
    final orphansPruned = isThumbMaintenanceOk(pruneRes);
    return (
      budgetEvicted: budgetEvicted,
      orphansPruned: orphansPruned,
      referencedCount: refs.length,
    );
  }

  /// 获取或按需生成 480px WebP 磁盘二级缩略图（并可选返回 `dHash`/`sha256`）。
  Future<MediaThumbnailResult?> getOrBuildThumbnail(
    String filePath,
    String sha256, {
    int maxEdge = 480,
  }) async {
    if (_isVirtualOrNonLocalPath(filePath)) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'getOrBuildThumbnail',
        <String, dynamic>{
          'path': filePath,
          if (sha256.trim().isNotEmpty) 'sha256': sha256.trim(),
          'maxEdge': maxEdge > 0 ? maxEdge : 480,
        },
      );
      return MediaThumbnailResult.fromRaw(raw);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Request permission without queuing media, so callers can revalidate it.
  Future<bool> requestGalleryWritePermission() async {
    try {
      return await _channel.invokeMethod<Object?>(
            'requestGalleryWritePermission',
          ) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// 通过临时文件路径将大尺寸图片（如对比长卡/成就海报）保存至系统相册，规避 ByteArray 跨通道 OOM。
  Future<MediaFileActionResult> saveFileToGallery(
    String filePath, {
    String? displayName,
    String? mimeType,
    bool requirePreauthorized = false,
    bool Function()? canPublish,
  }) async {
    final trimmedPath = filePath.trim();
    if (trimmedPath.isEmpty) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'invalid_argument',
      );
    }
    final cleanName = displayName?.trim();
    final cleanMime = mimeType?.trim();
    MethodChannel? guard;
    if (requirePreauthorized) {
      if (canPublish == null || !canPublish()) {
        return const MediaFileActionResult(ok: false);
      }
      guard = MethodChannel(
        'couple_photo_prototype/book/${DateTime.now().microsecondsSinceEpoch}_${_nextExport++}',
      );
      guard.setMethodCallHandler(
        (call) async => call.method == 'canPublish' && canPublish(),
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'saveFileToGallery',
        <String, dynamic>{
          'filePath': trimmedPath,
          if (requirePreauthorized) 'requirePreauthorized': true,
          if (guard != null) 'publicationChannel': guard.name,
          if (cleanName != null && cleanName.isNotEmpty) ...<String, dynamic>{
            'displayName': cleanName,
            'fileName': cleanName,
          },
          if (cleanMime != null && cleanMime.isNotEmpty) 'mimeType': cleanMime,
        },
      );
      final result = MediaFileActionResult.fromRaw(raw);
      if (!result.ok) {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'save_file',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      return const MediaFileActionResult(ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'save_file',
        code: code,
      );
      return MediaFileActionResult(ok: false, errorCode: code);
    } on TypeError {
      return const MediaFileActionResult(ok: false, errorCode: 'io_error');
    } finally {
      guard?.setMethodCallHandler(null);
    }
  }

  MethodChannel? _shareGuard(bool Function()? canPublish) {
    if (canPublish == null) return null;
    final channel = MethodChannel(
      'couple_photo_prototype/share/${DateTime.now().microsecondsSinceEpoch}_${_nextExport++}',
    );
    channel.setMethodCallHandler(
      (call) async => call.method == 'canPublish' && canPublish(),
    );
    return channel;
  }

  /// Shares through a request-scoped FileProvider copy.
  Future<MediaFileActionResult> shareFile(
    String filePath, {
    String? mimeType,
    String? text,
    String? fileName,
    bool privacy = false,
    bool Function()? canPublish,
  }) async {
    final trimmedPath = filePath.trim();
    if (trimmedPath.isEmpty) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'invalid_argument',
      );
    }
    final cleanMime = mimeType?.trim();
    final cleanName = fileName?.trim();
    if (privacy && canPublish == null) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'permission_denied',
      );
    }
    if (canPublish != null && !canPublish()) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'permission_denied',
      );
    }
    final guard = _shareGuard(canPublish);
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'shareFile',
        <String, dynamic>{
          'filePath': trimmedPath,
          if (privacy) 'privacy': true,
          if (guard != null) 'publicationChannel': guard.name,
          if (cleanName != null && cleanName.isNotEmpty) 'fileName': cleanName,
          if (cleanMime != null && cleanMime.isNotEmpty) 'mimeType': cleanMime,
          if (text != null && text.isNotEmpty) 'text': text,
        },
      );
      final result = MediaFileActionResult.fromRaw(raw);
      if (!result.ok) {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'share_file',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      return const MediaFileActionResult(ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'share_file',
        code: code,
      );
      return MediaFileActionResult(ok: false, errorCode: code);
    } on TypeError {
      return const MediaFileActionResult(ok: false, errorCode: 'io_error');
    } finally {
      guard?.setMethodCallHandler(null);
    }
  }

  /// One eligibility flag per selected path. Null means the whole preview
  /// expired or could not be checked. Publication still revalidates access.
  Future<List<bool>?> checkPrivatePhotos(
    List<String> filePaths, {
    required bool Function() canPublish,
  }) async {
    final paths = List<String>.unmodifiable(filePaths);
    if (paths.isEmpty ||
        paths.length > 50 ||
        paths.any((p) => p.isEmpty || p.trim() != p) ||
        paths.toSet().length != paths.length) {
      return null;
    }
    try {
      if (!canPublish()) return null;
      final flags = await _channel.invokeMethod<Object?>('checkPrivatePhotos', {
        'filePaths': paths,
      });
      if (flags is! List ||
          flags.length != paths.length ||
          flags.any((v) => v is! bool) ||
          !canPublish()) {
        return null;
      }
      return List<bool>.unmodifiable(flags.cast<bool>());
    } catch (_) {
      return null;
    }
  }

  /// 批量通过本地文件路径列表调起系统原生多图分享面板。
  Future<MediaFileActionResult> shareFiles(
    List<String> filePaths, {
    String? text,
    bool privacy = false,
    bool Function()? canPublish,
  }) async {
    final List<String> cleanPaths = filePaths
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    if (cleanPaths.isEmpty) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'invalid_argument',
      );
    }
    if (cleanPaths.length == 1) {
      return shareFile(
        cleanPaths.first,
        text: text,
        privacy: privacy,
        canPublish: canPublish,
      );
    }
    if (privacy && canPublish == null) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'permission_denied',
      );
    }
    if (canPublish != null && !canPublish()) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'permission_denied',
      );
    }
    final guard = _shareGuard(canPublish);
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'shareFiles',
        <String, dynamic>{
          'filePaths': cleanPaths,
          if (privacy) 'privacy': true,
          if (guard != null) 'publicationChannel': guard.name,
          if (text != null && text.isNotEmpty) 'text': text,
        },
      );
      final result = MediaFileActionResult.fromRaw(raw);
      if (!result.ok) {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'share_files',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      return const MediaFileActionResult(ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'share_files',
        code: code,
      );
      return MediaFileActionResult(ok: false, errorCode: code);
    } on TypeError {
      return const MediaFileActionResult(ok: false, errorCode: 'io_error');
    } finally {
      guard?.setMethodCallHandler(null);
    }
  }

  /// 执行存储空间健康体检，返回照片/动态/音频/缩略图/暗室占用与可回收孤儿统计。
  Future<StorageHealthReport> runStorageHealthAudit({
    Set<String>? activePaths,
    List<String>? referencedPhotoNames,
    List<String>? referencedAudioNames,
    bool dryRun = true,
  }) async {
    final args = <String, dynamic>{
      if (activePaths != null)
        'activePaths': activePaths.toList(growable: false),
      'referencedPhotoNames': ?referencedPhotoNames,
      'referencedAudioNames': ?referencedAudioNames,
      'dryRun': dryRun,
    };
    final raw = await _invokeWithStorageFallback(
      'runStorageHealthAudit',
      arguments: args,
    );
    if (raw is Map) {
      return StorageHealthReport.fromMap(raw);
    }
    return StorageHealthReport.empty;
  }

  /// 执行 7 天宽限期孤儿媒体安全回收（严格避开 [activePaths] 与活跃导入 journal）。
  Future<StorageHealthReport> purgeOrphanMedia(
    Set<String> activePaths, {
    bool dryRun = false,
    bool clearSearchHistory = true,
  }) async {
    if (!dryRun && clearSearchHistory) await RecentMemorySearches.clear();
    final Object? raw;
    try {
      raw = await _channel.invokeMethod<Object?>(
        'purgeOrphanMedia',
        <String, dynamic>{
          'activePaths': activePaths.toList(growable: false),
          'dryRun': dryRun,
        },
      );
    } on MissingPluginException {
      return StorageHealthReport.empty;
    }
    if (raw == null) return StorageHealthReport.empty;
    if (raw is Map) {
      return StorageHealthReport.fromMap(raw);
    }
    throw const FormatException('Invalid orphan cleanup result');
  }

  /// Lists residual pending staging files with explicit read-failure reporting.
  Future<PendingStagingFilesResult> getPendingImportFilesDetailed() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getPendingImportFiles');
      if (raw is! List) {
        return const PendingStagingFilesResult(
          files: <String>[],
          readFailed: true,
        );
      }
      return PendingStagingFilesResult(
        files: List<String>.unmodifiable(
          raw
              .whereType<String>()
              .map((path) => path.trim())
              .where((path) => path.isNotEmpty),
        ),
        readFailed: false,
      );
    } on MissingPluginException {
      return const PendingStagingFilesResult(
        files: <String>[],
        readFailed: true,
      );
    } on PlatformException {
      return const PendingStagingFilesResult(
        files: <String>[],
        readFailed: true,
      );
    } on TypeError {
      return const PendingStagingFilesResult(
        files: <String>[],
        readFailed: true,
      );
    }
  }

  /// 查询上次异常中断尚未确认认领的待恢复导入文件路径列表。
  Future<List<String>> getPendingImportFiles() async {
    final detailed = await getPendingImportFilesDetailed();
    return detailed.files;
  }

  /// 清理已处理或用户忽略的待恢复导入文件记录。
  Future<bool> clearPendingImportFiles() async {
    try {
      return await _channel.invokeMethod<bool>('clearPendingImportFiles') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } on TypeError {
      return false;
    }
  }

  /// 获取设备内存分档（`low` / `mid` / `high`），用于冷启动动态配置图片缓存上限。
  Future<DeviceMemoryTierInfo> getDeviceMemoryTier() async {
    final raw = await _invokeWithStorageFallback('getDeviceMemoryTier');
    if (raw == null) return DeviceMemoryTierInfo.fallback;
    return DeviceMemoryTierInfo.fromRaw(raw);
  }

  /// 通知原生 `StorageMaintenanceGate` 进入排他存储冻结态（用于离线恢复并发隔离，保留旧签名兼容）。
  Future<bool> enterStorageFreeze() async {
    final raw = await _invokeWithStorageFallback('enterStorageFreeze');
    if (raw is Map) {
      return raw['ok'] == true;
    }
    return raw == true;
  }

  /// 通知原生 `StorageMaintenanceGate` 申请独立租约 ID 的排他存储冻结态，避免并发场景下误解冻他人租约。
  /// 优先调用原生 `enterStorageFreezeLease` 获取 `leaseId`；
  /// 若遇 `MissingPluginException`（旧通道或单测环境），安全回退旧 `enterStorageFreeze` 并返回 `null`。
  Future<String?> enterStorageFreezeLease({required String reason}) async {
    final cleanReason = reason.trim();
    final args = <String, dynamic>{
      if (cleanReason.isNotEmpty) 'reason': cleanReason,
    };
    Object? raw;
    var fellBackToLegacy = false;
    try {
      raw = await _storageChannel.invokeMethod<Object?>(
        'enterStorageFreezeLease',
        args.isEmpty ? null : args,
      );
    } on MissingPluginException {
      fellBackToLegacy = true;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }

    if (fellBackToLegacy || raw == null) {
      await enterStorageFreeze();
      return null;
    }
    if (raw is Map) {
      if (raw['ok'] != true) return null;
      final leaseId = raw['leaseId'];
      if (leaseId is String && leaseId.trim().isNotEmpty) {
        return leaseId.trim();
      }
      return null;
    }
    return null;
  }

  /// 通知原生 `StorageMaintenanceGate` 释放排他存储冻结态（支持按独立 `leaseId` 精准释放）。
  Future<bool> exitStorageFreeze({String? leaseId}) async {
    final cleanLeaseId = leaseId?.trim();
    final raw = await _invokeWithStorageFallback(
      'exitStorageFreeze',
      arguments: cleanLeaseId != null && cleanLeaseId.isNotEmpty
          ? <String, dynamic>{'leaseId': cleanLeaseId}
          : null,
    );
    return raw == true;
  }

  Future<Object?> _invokeWithStorageFallback(
    String method, {
    Map<String, dynamic>? arguments,
  }) async {
    try {
      return arguments == null
          ? await _storageChannel.invokeMethod<Object?>(method)
          : await _storageChannel.invokeMethod<Object?>(method, arguments);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    } on TypeError {
      return null;
    }
  }

  static MediaImportResult _decodeResult(Object? raw) {
    if (raw is! Map) throw const FormatException('Invalid import result');
    final id = raw['operationId'];
    final statusValue = raw['status'];
    final items = raw['items'];
    if ((id != null && (id is! String || id.isEmpty)) ||
        statusValue is! String ||
        items is! List) {
      throw const FormatException('Invalid import result');
    }
    final statuses = MediaImportStatus.values.where(
      (s) => s.name == statusValue,
    );
    if (statuses.isEmpty) throw const FormatException('Invalid import status');
    final status = statuses.single;
    final photos = <ImportedPhotoRecord>[];
    final skipped = <SkippedImportItem>[];
    final failureReasons = <String>[];
    final failedItems = <int, String>{};
    final indices = <int>{};
    var failures = 0;
    for (final item in items) {
      if (item is! Map || item['index'] is! int) {
        throw const FormatException('Invalid import item');
      }
      final index = item['index'] as int;
      if (index < 0 || !indices.add(index)) {
        throw const FormatException('Invalid import item');
      }
      final record = item['record'];
      final error = item['errorCode'];
      if (item['skipped'] == true &&
          record == null &&
          error == null &&
          item['matchedPhotoId'] is String &&
          (item['matchedPhotoId'] as String).isNotEmpty &&
          item['skipCleanupState'] == 'staged_cleaned') {
        skipped.add(
          SkippedImportItem(
            index: index,
            matchedPhotoId: item['matchedPhotoId'] as String,
            originalPath: item['matchedOriginalPath'] as String?,
            originalSha256: item['matchedOriginalSha256'] as String?,
          ),
        );
      } else if (record is Map && error == null && item['skipped'] != true) {
        if (record['path'] is! String ||
            (record['path'] as String).isEmpty ||
            record['width'] is! int ||
            (record['width'] as int) <= 0 ||
            record['height'] is! int ||
            (record['height'] as int) <= 0) {
          throw const FormatException('Invalid imported photo');
        }
        try {
          photos.add(
            ImportedPhotoRecord.fromMap(
              record,
              operationId: id as String?,
              itemIndex: index,
            ),
          );
        } on TypeError {
          throw const FormatException('Invalid imported photo');
        }
      } else if (record == null && error is String && error.isNotEmpty) {
        failures++;
        failureReasons.add(error);
        failedItems[index] = error;
      } else {
        throw const FormatException('Invalid import item');
      }
    }
    final rawJournalPersisted = raw['journalPersisted'];
    if (rawJournalPersisted != null && rawJournalPersisted is! bool) {
      throw const FormatException('Invalid import result');
    }
    final rawErrorCode = raw['errorCode'];
    final topErrorCode =
        rawErrorCode is String && rawErrorCode.trim().isNotEmpty
        ? rawErrorCode.trim()
        : null;
    var effectiveStatus = status;
    var effectiveJournalPersisted = rawJournalPersisted as bool? ?? true;
    var effectiveErrorCode = topErrorCode;

    // C-02b backward compatibility: accept legacy 5232 native payloads that sent
    // status == "failure" + errorCode == "journal_write_failed" alongside committed
    // photo records, preserving the committed records instead of dropping them.
    if (effectiveStatus == MediaImportStatus.failure &&
        (photos.isNotEmpty || skipped.isNotEmpty) &&
        (topErrorCode == 'journal_write_failed' ||
            rawJournalPersisted == false)) {
      effectiveStatus = failures > 0
          ? MediaImportStatus.partial
          : MediaImportStatus.success;
      effectiveJournalPersisted = false;
      effectiveErrorCode ??= 'journal_write_failed';
    }

    if ((effectiveStatus == MediaImportStatus.cancelled && items.isNotEmpty) ||
        (effectiveStatus == MediaImportStatus.success &&
            (photos.isEmpty && skipped.isEmpty || failures != 0)) ||
        (effectiveStatus == MediaImportStatus.partial &&
            (photos.isEmpty && skipped.isEmpty || failures == 0)) ||
        (effectiveStatus == MediaImportStatus.failure &&
            (photos.isNotEmpty || skipped.isNotEmpty))) {
      throw const FormatException('Inconsistent import result');
    }
    return MediaImportResult(
      operationId: id as String?,
      status: effectiveStatus,
      photos: List<ImportedPhotoRecord>.unmodifiable(photos),
      failureCount: failures,
      failureReasons: List<String>.unmodifiable(failureReasons),
      failedItems: Map<int, String>.unmodifiable(failedItems),
      journalPersisted: effectiveJournalPersisted,
      errorCode: effectiveErrorCode,
      skippedItems: List<SkippedImportItem>.unmodifiable(skipped),
      batchId: raw['batchId'] is String ? raw['batchId'] as String : null,
      chunkIndex: raw['chunkIndex'] is int ? raw['chunkIndex'] as int : null,
      attemptId: raw['attemptId'] is int ? raw['attemptId'] as int : null,
      sourceIndices:
          raw['sourceIndices'] is List &&
              (raw['sourceIndices'] as List).every((v) => v is int)
          ? List<int>.unmodifiable((raw['sourceIndices'] as List).cast<int>())
          : const <int>[],
    );
  }

  /// 调起系统相册多选，返回拷贝后的私有目录照片列表。
  Future<List<ImportedPhotoRecord>> pickPhotos({
    bool spaceSaver = false,
    int? maxCount,
  }) async {
    try {
      final args = <String, dynamic>{
        if (spaceSaver) 'spaceSaver': true,
        if (maxCount != null) 'maxCount': maxCount.clamp(1, maxImportBatchSize),
      };
      final raw = args.isEmpty
          ? await _channel.invokeMethod<List<Object?>>('pickPhotos')
          : await _channel.invokeMethod<List<Object?>>('pickPhotos', args);
      if (raw == null) return const <ImportedPhotoRecord>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(ImportedPhotoRecord.fromMap)
          .where((record) => record.path.isNotEmpty)
          .toList(growable: false);
    } on MissingPluginException {
      return const <ImportedPhotoRecord>[];
    } on PlatformException {
      return const <ImportedPhotoRecord>[];
    }
  }

  /// 调起系统相机拍照，成功返回私有目录照片记录，取消返回 null。
  Future<ImportedPhotoRecord?> capturePhoto() async {
    try {
      final raw = await _channel.invokeMethod<Map<Object?, Object?>>(
        'capturePhoto',
      );
      if (raw == null) return null;
      final record = ImportedPhotoRecord.fromMap(raw);
      return record.path.isEmpty ? null : record;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// 调起系统 SAF 选择本地音频并校验解码后落盘至私有 `user_audio/` 目录。
  Future<AudioPickResult> pickAudio() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('pickAudio');
      final result = AudioPickResult.fromRaw(raw);
      if (result.status == AudioPickStatus.failure) {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'pick_audio',
          code: result.errorCode ?? 'io_error',
        );
      }
      return result;
    } on MissingPluginException {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'pick_audio',
        code: 'unsupported',
      );
      return const AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: 'unsupported',
      );
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'pick_audio',
        code: code,
      );
      return AudioPickResult(status: AudioPickStatus.failure, errorCode: code);
    } on TypeError {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'pick_audio',
        code: 'io_error',
      );
      return const AudioPickResult(
        status: AudioPickStatus.failure,
        errorCode: 'io_error',
      );
    }
  }

  /// 读取原生侧最近脱敏诊断日志环快照。
  Future<List<Map<String, Object?>>> fetchNativeDiagnostics() async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'exportDiagnostics',
      );
      if (raw == null) return const <Map<String, Object?>>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(
            (entry) =>
                entry.map((key, value) => MapEntry(key.toString(), value)),
          )
          .toList(growable: false);
    } on MissingPluginException {
      return const <Map<String, Object?>>[];
    } on PlatformException {
      return const <Map<String, Object?>>[];
    } on TypeError {
      return const <Map<String, Object?>>[];
    }
  }

  /// 安全删除应用私有媒体文件并区分真实删除与已不存在，返回原生真实释放字节数（R7）。
  Future<LocalFileDeleteOutcome> deleteLocalFileDetailed(String path) async {
    if (_isVirtualOrNonLocalPath(path)) {
      return const LocalFileDeleteOutcome(
        deleted: false,
        alreadyAbsent: false,
        deletedBytes: 0,
        reason: 'non_local_path',
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'deletePhotoFile',
        <String, dynamic>{'path': path},
      );
      if (raw is Map) {
        final deleted = raw['deleted'] == true;
        final alreadyAbsent = raw['alreadyAbsent'] == true;
        final rawBytes = raw['deletedBytes'];
        final deletedBytes = rawBytes is num
            ? rawBytes.toInt().clamp(0, 1 << 62)
            : 0;
        final reason = raw['reason']?.toString();
        return LocalFileDeleteOutcome(
          deleted: deleted,
          alreadyAbsent: alreadyAbsent,
          deletedBytes: deleted ? deletedBytes : 0,
          reason: reason,
        );
      }
      if (raw is bool) {
        return LocalFileDeleteOutcome(
          deleted: raw,
          alreadyAbsent: false,
          deletedBytes: raw ? null : 0,
          reason: raw ? 'legacy_bool_deleted' : 'legacy_bool_failed',
        );
      }
      return const LocalFileDeleteOutcome(
        deleted: false,
        alreadyAbsent: false,
        deletedBytes: 0,
        reason: 'invalid_response',
      );
    } on MissingPluginException {
      return const LocalFileDeleteOutcome(
        deleted: false,
        alreadyAbsent: false,
        deletedBytes: 0,
        reason: 'missing_plugin',
      );
    } on PlatformException catch (error) {
      return LocalFileDeleteOutcome(
        deleted: false,
        alreadyAbsent: false,
        deletedBytes: 0,
        reason: error.code,
      );
    }
  }

  /// 安全删除应用私有媒体文件（原生白名单校验 `user_photos/` 与 `user_audio/` 目录，前置短路 `assets/` 与 `sync://`）。
  Future<bool> deleteLocalFile(String path) async {
    final outcome = await deleteLocalFileDetailed(path);
    return outcome.deleted || outcome.alreadyAbsent;
  }

  /// 将生成的明信片 PNG 写入系统相册（Pictures/WithYou），返回保存位置描述，失败返回 null。
  Future<String?> savePostcardToGallery(
    Uint8List pngBytes, {
    required String fileName,
  }) async {
    final result = await savePostcardToGalleryDetailed(
      pngBytes,
      fileName: fileName,
    );
    return result.ok ? (result.label ?? '系统相册 Pictures/WithYou') : null;
  }

  /// 将生成的明信片 PNG 写入系统相册并透传结构化错误码。
  Future<MediaFileActionResult> savePostcardToGalleryDetailed(
    Uint8List pngBytes, {
    required String fileName,
    bool Function()? canPublish,
  }) async {
    if (pngBytes.isEmpty) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'invalid_argument',
      );
    }
    if (canPublish != null && !canPublish()) {
      return const MediaFileActionResult(
        ok: false,
        errorCode: 'permission_denied',
      );
    }
    final guard = _shareGuard(canPublish);
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>(
        'saveImageToGallery',
        <String, dynamic>{
          'bytes': pngBytes,
          if (guard != null) 'publicationChannel': guard.name,
          'fileName': fileName,
        },
      );
      final parsed = MediaFileActionResult.fromRaw(res);
      if (parsed.ok) {
        return MediaFileActionResult(
          ok: true,
          label: parsed.label ?? '系统相册 Pictures/WithYou',
        );
      }
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'save_postcard',
        code: parsed.errorCode ?? 'io_error',
      );
      return parsed;
    } on MissingPluginException {
      return const MediaFileActionResult(ok: false, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'save_postcard',
        code: code,
      );
      return MediaFileActionResult(ok: false, errorCode: code);
    } finally {
      guard?.setMethodCallHandler(null);
    }
  }

  /// 调起系统原生分享面板分享生成的明信片 PNG。
  Future<bool> sharePostcard(
    Uint8List pngBytes, {
    required String fileName,
    bool Function()? canPublish,
    String? text,
  }) async {
    if (pngBytes.isEmpty) return false;
    if (canPublish != null && !canPublish()) {
      return false;
    }
    final guard = _shareGuard(canPublish);
    try {
      final shared = await _channel.invokeMethod<bool>(
        'shareImage',
        <String, dynamic>{
          'bytes': pngBytes,
          if (guard != null) 'publicationChannel': guard.name,
          'fileName': fileName,
          if (text != null && text.isNotEmpty) 'text': text,
        },
      );
      return shared ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    } finally {
      guard?.setMethodCallHandler(null);
    }
  }

  /// 解析应用私有 `user_photos` 可写媒体目录（供异地同步 `sync://` 双图同框合成入库兜底使用）；
  /// 严格拒绝根路径与任何暗室路径，平台不支持或抛错时返回 `null` 并记入脱敏诊断。
  Future<Directory?> resolveUserPhotosDirectory() async {
    try {
      final raw = await _channel.invokeMethod<Object?>('getUserPhotosDir');
      if (raw is! String) return null;
      final clean = raw.trim();
      if (clean.isEmpty || clean == '/' || clean == r'\') return null;
      final normalized = clean.replaceAll('\\', '/').toLowerCase();
      if (normalized.contains('/private_vault') ||
          normalized.contains('/vault_media') ||
          normalized.contains('/vault_thumbs') ||
          normalized.endsWith('/vault')) {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'resolve_user_photos_dir',
          code: 'invalid_path',
        );
        return null;
      }
      final dir = Directory(clean);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      return dir;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'resolve_user_photos_dir',
        code: code,
      );
      return null;
    } catch (_) {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'resolve_user_photos_dir',
        code: 'io_error',
      );
      return null;
    }
  }

  /// 获取原生应用沙盒导出缓存目录（Android 走 `MainActivity.kt` 的 `getExportCacheDir`；
  /// Android 生产环境遇 `PlatformException` / `null` / 空串 / 根路径 100% 严格 Fail-Closed 抛异常，绝不回退宿主机环境变量或 `/`；
  /// 仅在非 Android 测试环境捕获 `MissingPluginException` 或默认未 mock 通道返回 `null` 时安全回退测试临时子目录，
  /// 非 Android 下显式 `PlatformException` / 空串 `""` / 根路径 `"/"` 依然严格 Fail-Closed，零 `Directory.systemTemp` 裸依赖）。
  Future<Directory> resolveExportCacheDirectory({bool forShare = false}) async {
    String? nativePath;
    var missingPlugin = false;
    var rawWasNull = false;
    try {
      final raw = forShare
          ? await _channel.invokeMethod<Object?>(
              'getExportCacheDir',
              const <String, Object?>{'forShare': true},
            )
          : await _channel.invokeMethod<Object?>('getExportCacheDir');
      if (raw == null) {
        rawWasNull = true;
      } else if (raw is String && raw.trim().isNotEmpty) {
        nativePath = raw.trim();
      }
    } on MissingPluginException {
      missingPlugin = true;
    } on PlatformException catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        error.code,
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'resolve_export_dir',
        code: code,
      );
      throw FileSystemException(
        'Native export cache directory unavailable ($code)',
      );
    }

    final Directory dir;
    if (nativePath != null) {
      if (nativePath == '/' || nativePath == r'\') {
        DiagnosticLogService.instance.record(
          module: 'media',
          action: 'resolve_export_dir',
          code: 'invalid_path',
        );
        throw FileSystemException(
          'Invalid native export cache directory',
          nativePath,
        );
      }
      dir = Directory(nativePath);
    } else if (!Platform.isAndroid && (missingPlugin || rawWasNull)) {
      // 仅限非 Android 单元测试环境无原生插件或测试 mock 未注册该通道返回 null 时的安全临时目录回退
      final env = Platform.environment;
      String? testBase;
      for (final key in const <String>['TMP', 'TEMP', 'TMPDIR']) {
        final candidate = env[key]?.trim();
        if (candidate != null &&
            candidate.isNotEmpty &&
            candidate != '/' &&
            candidate != r'\') {
          testBase = candidate;
          break;
        }
      }
      final base = testBase ?? Directory.current.path;
      final leaf = forShare ? 'shared_exports' : 'shared_postcards';
      dir = Directory(
        '$base${Platform.pathSeparator}withyou_export_cache${Platform.pathSeparator}$leaf',
      );
    } else {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'resolve_export_dir',
        code: missingPlugin ? 'unsupported' : 'io_error',
      );
      throw FileSystemException(
        missingPlugin
            ? 'Export cache directory channel missing on Android'
            : 'Native export cache directory returned empty path',
      );
    }
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 低优批量仅读 EXIF 头补全历史旧照经纬度（前置短路 `assets/` 与 `sync://`，原生层拦截暗室与路径穿越）。
  Future<Map<String, ({double latitude, double longitude})>>
  backfillPhotoGpsBatch(List<String> paths) async {
    final cleaned = paths
        .map((p) => p.trim())
        .where((p) => !_isVirtualOrNonLocalPath(p))
        .toSet()
        .toList(growable: false);
    if (cleaned.isEmpty) {
      return const <String, ({double latitude, double longitude})>{};
    }
    try {
      final raw = await _channel.invokeMethod<Object?>(
        'backfillPhotoGpsBatch',
        <String, dynamic>{'paths': cleaned},
      );
      if (raw is! Map) {
        return const <String, ({double latitude, double longitude})>{};
      }
      final rawResults = raw['results'];
      if (rawResults is! Map) {
        return const <String, ({double latitude, double longitude})>{};
      }
      final parsed = <String, ({double latitude, double longitude})>{};
      for (final entry in rawResults.entries) {
        final key = entry.key?.toString().trim() ?? '';
        final val = entry.value;
        if (key.isEmpty || val is! Map) continue;
        final lat = _optionalCoord(val['latitude'], maxAbs: 90.0);
        final lng = _optionalCoord(val['longitude'], maxAbs: 180.0);
        if (lat != null &&
            lng != null &&
            (lat.abs() > 0.0001 || lng.abs() > 0.0001)) {
          parsed[key] = (latitude: lat, longitude: lng);
        }
      }
      return parsed;
    } on MissingPluginException {
      return const <String, ({double latitude, double longitude})>{};
    } on PlatformException catch (error) {
      DiagnosticLogService.instance.record(
        module: 'media',
        action: 'backfill_photo_gps',
        code: DiagnosticLogService.sanitizeToken(
          error.code,
          fallback: 'io_error',
        ),
      );
      return const <String, ({double latitude, double longitude})>{};
    }
  }
}

double? _optionalCoord(Object? raw, {required double maxAbs}) {
  if (raw is! num || !raw.isFinite) return null;
  final val = raw.toDouble();
  if (val.abs() > maxAbs) return null;
  return val;
}

int _nonNegativeInt(Object? raw, {int fallback = 0}) {
  if (raw is! num || !raw.isFinite) return fallback;
  final value = raw.toInt();
  return value < 0 ? 0 : value;
}
