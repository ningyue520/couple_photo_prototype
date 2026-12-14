part of 'duplicate_photo_merge_service.dart';

/// 单趟 `O(N)` 重复分组、相册空间排行与 Top 50 最大文件（实测字节与估值单列）。
StorageSlimAnalysisSnapshot _runAnalyzeFromRecordsSync(
  List<DuplicateScanRecord> records, {
  int topLimit = DuplicatePhotoMergeService.maxLargestFilesCount,
  int? capturedLibraryRevision,
}) {
  final stopwatch = Stopwatch()..start();
  if (records.isEmpty) {
    stopwatch.stop();
    return StorageSlimAnalysisSnapshot.empty;
  }

  final firstBySha = <String, DuplicateScanRecord>{};
  final multiBySha = <String, List<DuplicateScanRecord>>{};
  final albumAgg = <String, _MutableAlbumUsage>{};
  final physicalFileAgg = <String, _MutableLargeFile>{};
  var totalVisibleMediaBytes = 0;
  var totalMeasuredMediaBytes = 0;
  var totalEstimatedMediaBytes = 0;
  final seenMotionBytes = <String, ({int bytes, bool estimated})>{};

  for (var i = 0; i < records.length; i++) {
    final rec = records[i];
    // 1. 隐私防线兜底：原图与实况伴生均校验统一公开路径规则（R3）
    if (!DuplicatePhotoMergeService.isPublicSafeMediaPath(rec.assetPath)) {
      continue;
    }
    final rawMotionPath = rec.motionVideoPath;
    if (rawMotionPath != null &&
        rawMotionPath.trim().isNotEmpty &&
        !DuplicatePhotoMergeService.isPublicSafeMediaPath(rawMotionPath)) {
      continue;
    }

    // 2. 按 SHA-256 延迟分配分组（唯一哈希零 List 分配）
    final sha = DuplicatePhotoMergeService.normalizeSha256(rec.sha256);
    if (sha != null) {
      final existingMulti = multiBySha[sha];
      if (existingMulti != null) {
        existingMulti.add(rec);
      } else {
        final first = firstBySha[sha];
        if (first == null) {
          firstBySha[sha] = rec;
        } else {
          multiBySha[sha] = <DuplicateScanRecord>[first, rec];
        }
      }
    }

    // 3. 按相册统计占用（同册内相同物理路径不重复计字节，实测/估值单列）
    var agg = albumAgg[rec.albumId];
    if (agg == null) {
      agg = _MutableAlbumUsage(
        albumId: rec.albumId,
        albumTitle: rec.albumTitle,
        category: rec.albumCategory,
        isSharedAlbum: rec.isSharedAlbum,
      );
      albumAgg[rec.albumId] = agg;
    }
    agg.photoCount += 1;
    if (rec.isMotion) {
      agg.motionCount += 1;
    }
    final assetKey = normalizeDuplicatePathKey(rec.assetPath);
    final photoIsEstimated = rec.isPhotoSizeEstimated ||
        (rec.isEstimatedSize && !rec.isMotion);
    if (assetKey.isNotEmpty) {
      if (agg.seenAssetKeys.add(assetKey)) {
        agg.photoBytes += rec.photoBytes;
        if (photoIsEstimated) {
          agg.estimatedBytes += rec.photoBytes;
        } else {
          agg.measuredBytes += rec.photoBytes;
        }
      }
    } else {
      agg.photoBytes += rec.photoBytes;
      if (photoIsEstimated) {
        agg.estimatedBytes += rec.photoBytes;
      } else {
        agg.measuredBytes += rec.photoBytes;
      }
    }
    final motionKey = rawMotionPath != null
        ? normalizeDuplicatePathKey(rawMotionPath)
        : '';
    if (rec.isMotion) {
      if (motionKey.isNotEmpty) {
        if (agg.seenMotionKeys.add(motionKey)) {
          agg.motionBytes += rec.motionBytes;
          if (rec.isMotionSizeEstimated) {
            agg.estimatedBytes += rec.motionBytes;
          } else {
            agg.measuredBytes += rec.motionBytes;
          }
        }
      } else {
        agg.motionBytes += rec.motionBytes;
        if (rec.isMotionSizeEstimated) {
          agg.estimatedBytes += rec.motionBytes;
        } else {
          agg.measuredBytes += rec.motionBytes;
        }
      }
    }

    // 4. 聚合全库独立物理文件
    final fileKey = assetKey.isNotEmpty
        ? assetKey
        : 'id|${rec.albumId}|${rec.photoId}';
    final existingLarge = physicalFileAgg[fileKey];
    if (existingLarge == null) {
      physicalFileAgg[fileKey] = _MutableLargeFile(
        representative: rec,
        photoBytes: rec.photoBytes,
        motionBytes: rec.motionBytes,
        isMotion: rec.isMotion,
        isLivePhoto: rec.isLivePhoto,
        isPhotoEstimated: photoIsEstimated,
        isMotionEstimated: rec.isMotionSizeEstimated,
      );
      if (assetKey.isNotEmpty) {
        totalVisibleMediaBytes += rec.photoBytes;
        if (photoIsEstimated) {
          totalEstimatedMediaBytes += rec.photoBytes;
        } else {
          totalMeasuredMediaBytes += rec.photoBytes;
        }
      }
    } else {
      if (rec.photoBytes > existingLarge.photoBytes) {
        if (assetKey.isNotEmpty) {
          final prevPhoto = existingLarge.photoBytes;
          totalVisibleMediaBytes += rec.photoBytes - prevPhoto;
          if (existingLarge.isPhotoEstimated) {
            totalEstimatedMediaBytes -= prevPhoto;
          } else {
            totalMeasuredMediaBytes -= prevPhoto;
          }
          if (photoIsEstimated) {
            totalEstimatedMediaBytes += rec.photoBytes;
          } else {
            totalMeasuredMediaBytes += rec.photoBytes;
          }
        }
        existingLarge.photoBytes = rec.photoBytes;
        existingLarge.isPhotoEstimated = photoIsEstimated;
      } else if (!photoIsEstimated && existingLarge.isPhotoEstimated) {
        if (assetKey.isNotEmpty) {
          totalEstimatedMediaBytes -= existingLarge.photoBytes;
          totalMeasuredMediaBytes += rec.photoBytes;
          totalVisibleMediaBytes += rec.photoBytes - existingLarge.photoBytes;
        }
        existingLarge.photoBytes = rec.photoBytes;
        existingLarge.isPhotoEstimated = false;
      }
      if (rec.motionBytes > existingLarge.motionBytes) {
        existingLarge.motionBytes = rec.motionBytes;
        existingLarge.isMotionEstimated = rec.isMotionSizeEstimated;
      }
      if (rec.isMotion) existingLarge.isMotion = true;
      if (rec.isLivePhoto) existingLarge.isLivePhoto = true;
      existingLarge.addAlbumReference(rec.albumId, rec.albumTitle);
      if (_compareRecordIdentity(rec, existingLarge.representative) < 0) {
        existingLarge.representative = rec;
      }
    }

    if (motionKey.isNotEmpty) {
      final prevM = seenMotionBytes[motionKey];
      if (prevM == null) {
        seenMotionBytes[motionKey] = (
          bytes: rec.motionBytes,
          estimated: rec.isMotionSizeEstimated,
        );
        totalVisibleMediaBytes += rec.motionBytes;
        if (rec.isMotionSizeEstimated) {
          totalEstimatedMediaBytes += rec.motionBytes;
        } else {
          totalMeasuredMediaBytes += rec.motionBytes;
        }
      } else if (rec.motionBytes > prevM.bytes) {
        totalVisibleMediaBytes += rec.motionBytes - prevM.bytes;
        if (prevM.estimated) {
          totalEstimatedMediaBytes -= prevM.bytes;
        } else {
          totalMeasuredMediaBytes -= prevM.bytes;
        }
        if (rec.isMotionSizeEstimated) {
          totalEstimatedMediaBytes += rec.motionBytes;
        } else {
          totalMeasuredMediaBytes += rec.motionBytes;
        }
        seenMotionBytes[motionKey] = (
          bytes: rec.motionBytes,
          estimated: rec.isMotionSizeEstimated,
        );
      }
    }
  }

  // 构建重复组列表
  final duplicateGroups = <DuplicatePhotoGroup>[];
  var totalReclaimableBytes = 0;
  var totalMeasuredReclaimableBytes = 0;
  var totalEstimatedReclaimableBytes = 0;
  var totalRedundantFiles = 0;

  for (final entry in multiBySha.entries) {
    final sha = entry.key;
    final groupItems = entry.value;

    final distinctLocalAssets = <String, ({int bytes, bool estimated})>{};
    final distinctLocalMotions = <String, ({int bytes, bool estimated})>{};
    final albumCounts = <String, int>{};
    final albumIdOrder = <String>[];
    final albumTitleOrder = <String>[];
    final seenAlbumIds = <String>{};
    var hasMotion = false;

    for (final item in groupItems) {
      if (item.isMotion) hasMotion = true;
      albumCounts[item.albumId] = (albumCounts[item.albumId] ?? 0) + 1;
      if (seenAlbumIds.add(item.albumId)) {
        albumIdOrder.add(item.albumId);
        albumTitleOrder.add(item.albumTitle);
      }
      if (item.isLocalFile) {
        final key = normalizeDuplicatePathKey(item.assetPath);
        if (key.isNotEmpty) {
          final prev = distinctLocalAssets[key];
          final photoEst = item.isPhotoSizeEstimated ||
              (item.isEstimatedSize && !item.isMotion);
          if (prev == null || item.photoBytes > prev.bytes) {
            distinctLocalAssets[key] = (
              bytes: item.photoBytes,
              estimated: photoEst,
            );
          }
        }
      }
      if (item.hasLocalMotionVideo && item.motionVideoPath != null) {
        final mKey = normalizeDuplicatePathKey(item.motionVideoPath!);
        if (mKey.isNotEmpty) {
          final prevM = distinctLocalMotions[mKey];
          if (prevM == null || item.motionBytes > prevM.bytes) {
            distinctLocalMotions[mKey] = (
              bytes: item.motionBytes,
              estimated: item.isMotionSizeEstimated,
            );
          }
        }
      }
    }

    var sameAlbumDupCount = 0;
    for (final count in albumCounts.values) {
      if (count > 1) sameAlbumDupCount += count - 1;
    }
    final redundantAssetFiles = distinctLocalAssets.length > 1
        ? distinctLocalAssets.length - 1
        : 0;
    final redundantMotionFiles = distinctLocalMotions.length > 1
        ? distinctLocalMotions.length - 1
        : 0;
    final redundantFiles = redundantAssetFiles + redundantMotionFiles;

    if (sameAlbumDupCount == 0 && redundantFiles == 0) {
      continue;
    }

    final sortedItems = List<DuplicateScanRecord>.of(groupItems)
      ..sort(_compareCanonicalPreference);
    final canonical = sortedItems.first;

    var reclaimable = 0;
    var measuredReclaimable = 0;
    var estimatedReclaimable = 0;

    if (distinctLocalAssets.length > 1) {
      final keepKey = normalizeDuplicatePathKey(canonical.assetPath);
      var skippedOne = false;
      for (final kv in distinctLocalAssets.entries) {
        if (!skippedOne && kv.key == keepKey) {
          skippedOne = true;
          continue;
        }
        reclaimable += kv.value.bytes;
        if (kv.value.estimated) {
          estimatedReclaimable += kv.value.bytes;
        } else {
          measuredReclaimable += kv.value.bytes;
        }
      }
      if (!skippedOne && distinctLocalAssets.isNotEmpty) {
        final first = distinctLocalAssets.values.first;
        reclaimable = (reclaimable - first.bytes).clamp(0, reclaimable);
        if (first.estimated) {
          estimatedReclaimable = (estimatedReclaimable - first.bytes)
              .clamp(0, estimatedReclaimable);
        } else {
          measuredReclaimable = (measuredReclaimable - first.bytes)
              .clamp(0, measuredReclaimable);
        }
      }
    }
    if (distinctLocalMotions.length > 1) {
      final keepMotionKey = canonical.motionVideoPath != null
          ? normalizeDuplicatePathKey(canonical.motionVideoPath!)
          : '';
      var skippedMotion = false;
      for (final kv in distinctLocalMotions.entries) {
        if (!skippedMotion &&
            keepMotionKey.isNotEmpty &&
            kv.key == keepMotionKey) {
          skippedMotion = true;
          continue;
        }
        reclaimable += kv.value.bytes;
        if (kv.value.estimated) {
          estimatedReclaimable += kv.value.bytes;
        } else {
          measuredReclaimable += kv.value.bytes;
        }
      }
      if (!skippedMotion && distinctLocalMotions.isNotEmpty) {
        final firstM = distinctLocalMotions.values.first;
        reclaimable = (reclaimable - firstM.bytes).clamp(0, reclaimable);
        if (firstM.estimated) {
          estimatedReclaimable = (estimatedReclaimable - firstM.bytes)
              .clamp(0, estimatedReclaimable);
        } else {
          measuredReclaimable = (measuredReclaimable - firstM.bytes)
              .clamp(0, measuredReclaimable);
        }
      }
    }

    final mergeOpId = DuplicatePhotoMergeService.buildDeterministicMergeOpId(
      sha,
      sortedItems,
    );
    totalReclaimableBytes += reclaimable;
    totalMeasuredReclaimableBytes += measuredReclaimable;
    totalEstimatedReclaimableBytes += estimatedReclaimable;
    totalRedundantFiles += redundantFiles;

    duplicateGroups.add(
      DuplicatePhotoGroup(
        sha256: sha,
        canonicalItem: canonical,
        items: List<DuplicateScanRecord>.unmodifiable(sortedItems),
        albumIds: List<String>.unmodifiable(albumIdOrder),
        albumTitles: List<String>.unmodifiable(albumTitleOrder),
        distinctLocalAssetPaths: List<String>.unmodifiable(
          _collectDistinctOriginalPaths(sortedItems, motion: false),
        ),
        distinctLocalMotionPaths: List<String>.unmodifiable(
          _collectDistinctOriginalPaths(sortedItems, motion: true),
        ),
        sameAlbumDuplicateCount: sameAlbumDupCount,
        redundantFileCount: redundantFiles,
        reclaimableBytes: reclaimable,
        measuredReclaimableBytes: measuredReclaimable,
        estimatedReclaimableBytes: estimatedReclaimable,
        hasMotion: hasMotion,
        deterministicMergeOpId: mergeOpId,
        capturedLibraryRevision: capturedLibraryRevision,
      ),
    );
  }

  duplicateGroups.sort((a, b) {
    final byBytes = b.reclaimableBytes.compareTo(a.reclaimableBytes);
    if (byBytes != 0) return byBytes;
    final byCount = b.itemCount.compareTo(a.itemCount);
    if (byCount != 0) return byCount;
    return a.sha256.compareTo(b.sha256);
  });

  var totalAlbumNominalBytes = 0;
  for (final a in albumAgg.values) {
    totalAlbumNominalBytes += a.photoBytes + a.motionBytes;
  }
  final albumRankings = albumAgg.values
      .map((a) {
        final total = a.photoBytes + a.motionBytes;
        final ratio = totalAlbumNominalBytes > 0
            ? (total / totalAlbumNominalBytes).clamp(0.0, 1.0)
            : 0.0;
        return AlbumStorageUsage(
          albumId: a.albumId,
          albumTitle: a.albumTitle,
          category: a.category,
          photoCount: a.photoCount,
          motionCount: a.motionCount,
          photoBytes: a.photoBytes,
          motionBytes: a.motionBytes,
          measuredBytes: a.measuredBytes,
          estimatedBytes: a.estimatedBytes,
          ratio: ratio,
          isSharedAlbum: a.isSharedAlbum,
        );
      })
      .toList(growable: false)
    ..sort((a, b) {
      final byBytes = b.totalBytes.compareTo(a.totalBytes);
      if (byBytes != 0) return byBytes;
      final byCount = b.photoCount.compareTo(a.photoCount);
      if (byCount != 0) return byCount;
      return a.albumId.compareTo(b.albumId);
    });

  final allTopHeap = _TopKHeap<_MutableLargeFile>(
    capacity: topLimit,
    compareBestFirst: _compareMutableLargeFile,
  );
  final motionTopHeap = _TopKHeap<_MutableLargeFile>(
    capacity: topLimit,
    compareBestFirst: _compareMutableLargeFile,
  );

  for (final item in physicalFileAgg.values) {
    allTopHeap.offer(item);
    if (item.isMotion) {
      motionTopHeap.offer(item);
    }
  }

  LargeMediaFileEntry toLargeEntry(_MutableLargeFile item) {
    final rep = item.representative;
    final titles = item.extraAlbumTitles == null
        ? <String>[rep.albumTitle]
        : List<String>.unmodifiable(item.extraAlbumTitles!);
    return LargeMediaFileEntry(
      photoId: rep.photoId,
      albumId: rep.albumId,
      albumTitle: rep.albumTitle,
      assetPath: rep.assetPath,
      motionVideoPath: rep.motionVideoPath,
      caption: rep.caption,
      dateLabel: rep.dateLabel,
      sha256: rep.sha256,
      photoBytes: item.photoBytes,
      motionBytes: item.motionBytes,
      measuredBytes: item.measuredBytes,
      estimatedBytes: item.estimatedBytes,
      isMotion: item.isMotion,
      isLivePhoto: item.isLivePhoto,
      isEstimatedSize: item.isEstimatedSize,
      referencedAlbumCount: titles.length,
      referencedAlbumTitles: titles,
    );
  }

  stopwatch.stop();
  return StorageSlimAnalysisSnapshot(
    duplicateGroups: List<DuplicatePhotoGroup>.unmodifiable(duplicateGroups),
    albumRankings: List<AlbumStorageUsage>.unmodifiable(albumRankings),
    largestFiles: List<LargeMediaFileEntry>.unmodifiable(
      allTopHeap.extractSorted().map(toLargeEntry),
    ),
    largestMotionFiles: List<LargeMediaFileEntry>.unmodifiable(
      motionTopHeap.extractSorted().map(toLargeEntry),
    ),
    totalScannedPhotos: records.length,
    totalScannedAlbums: albumAgg.length,
    totalVisibleMediaBytes: totalVisibleMediaBytes,
    totalMeasuredMediaBytes: totalMeasuredMediaBytes,
    totalEstimatedMediaBytes: totalEstimatedMediaBytes,
    totalReclaimableBytes: totalReclaimableBytes,
    measuredReclaimableBytes: totalMeasuredReclaimableBytes,
    estimatedReclaimableBytes: totalEstimatedReclaimableBytes,
    totalRedundantFiles: totalRedundantFiles,
    analysisDurationMicros: stopwatch.elapsedMicroseconds,
    isDarkVaultExcluded: true,
  );
}

List<String> _collectDistinctOriginalPaths(
  List<DuplicateScanRecord> items, {
  required bool motion,
}) {
  final seen = <String>{};
  final result = <String>[];
  for (final item in items) {
    final path = motion
        ? (item.hasLocalMotionVideo ? item.motionVideoPath?.trim() : null)
        : (item.isLocalFile ? item.assetPath.trim() : null);
    if (path == null || path.isEmpty) continue;
    final key = normalizeDuplicatePathKey(path);
    if (key.isNotEmpty && seen.add(key)) {
      result.add(path);
    }
  }
  return result;
}

int _compareCanonicalPreference(
  DuplicateScanRecord a,
  DuplicateScanRecord b,
) {
  final localCmp = (b.isLocalFile ? 1 : 0).compareTo(a.isLocalFile ? 1 : 0);
  if (localCmp != 0) return localCmp;
  final motionCmp = (b.hasLocalMotionVideo ? 1 : 0).compareTo(
    a.hasLocalMotionVideo ? 1 : 0,
  );
  if (motionCmp != 0) return motionCmp;
  final voiceCmp = (b.hasVoiceNote ? 1 : 0).compareTo(a.hasVoiceNote ? 1 : 0);
  if (voiceCmp != 0) return voiceCmp;
  final scoreCmp = b.interactionScore.compareTo(a.interactionScore);
  if (scoreCmp != 0) return scoreCmp;
  final createdCmp = a.createdAtMs.compareTo(b.createdAtMs);
  if (createdCmp != 0) return createdCmp;
  return _compareRecordIdentity(a, b);
}

int _compareRecordIdentity(
  DuplicateScanRecord a,
  DuplicateScanRecord b,
) {
  final byAlbum = a.albumId.compareTo(b.albumId);
  if (byAlbum != 0) return byAlbum;
  final byPhoto = a.photoId.compareTo(b.photoId);
  if (byPhoto != 0) return byPhoto;
  return a.assetPath.compareTo(b.assetPath);
}

int _compareMutableLargeFile(
  _MutableLargeFile a,
  _MutableLargeFile b,
) {
  final totalA = a.photoBytes + a.motionBytes;
  final totalB = b.photoBytes + b.motionBytes;
  final byTotal = totalB.compareTo(totalA);
  if (byTotal != 0) return byTotal;
  final byPhoto = a.representative.photoId.compareTo(
    b.representative.photoId,
  );
  if (byPhoto != 0) return byPhoto;
  final byAlbum = a.representative.albumId.compareTo(
    b.representative.albumId,
  );
  if (byAlbum != 0) return byAlbum;
  return a.representative.assetPath.compareTo(b.representative.assetPath);
}

class _MutableAlbumUsage {
  _MutableAlbumUsage({
    required this.albumId,
    required this.albumTitle,
    required this.category,
    required this.isSharedAlbum,
  });

  final String albumId;
  final String albumTitle;
  final String category;
  final bool isSharedAlbum;
  final Set<String> seenAssetKeys = <String>{};
  final Set<String> seenMotionKeys = <String>{};
  int photoCount = 0;
  int motionCount = 0;
  int photoBytes = 0;
  int motionBytes = 0;
  int measuredBytes = 0;
  int estimatedBytes = 0;
}

class _MutableLargeFile {
  _MutableLargeFile({
    required this.representative,
    required this.photoBytes,
    required this.motionBytes,
    required this.isMotion,
    required this.isLivePhoto,
    required this.isPhotoEstimated,
    required this.isMotionEstimated,
  });

  DuplicateScanRecord representative;
  int photoBytes;
  int motionBytes;
  bool isMotion;
  bool isLivePhoto;
  bool isPhotoEstimated;
  bool isMotionEstimated;
  Set<String>? _extraAlbumIds;
  List<String>? extraAlbumTitles;

  bool get isEstimatedSize => isPhotoEstimated || isMotionEstimated;
  int get measuredBytes =>
      (isPhotoEstimated ? 0 : photoBytes) +
      (isMotionEstimated ? 0 : motionBytes);
  int get estimatedBytes =>
      (isPhotoEstimated ? photoBytes : 0) +
      (isMotionEstimated ? motionBytes : 0);

  void addAlbumReference(String albumId, String albumTitle) {
    if (_extraAlbumIds == null) {
      if (albumId == representative.albumId) return;
      _extraAlbumIds = <String>{representative.albumId, albumId};
      extraAlbumTitles = <String>[representative.albumTitle, albumTitle];
      return;
    }
    if (_extraAlbumIds!.add(albumId)) {
      extraAlbumTitles!.add(albumTitle);
    }
  }
}

/// 固定容量 Top-K 堆（堆顶维护当前已入选集合中的最末位，单趟 `O(N log K)`，结果与全排序前 K 项严格一致）。
class _TopKHeap<T> {
  _TopKHeap({required this.capacity, required this.compareBestFirst});

  final int capacity;
  final int Function(T a, T b) compareBestFirst;
  final List<T> _heap = <T>[];

  void offer(T item) {
    if (capacity <= 0) return;
    if (_heap.length < capacity) {
      _heap.add(item);
      _siftUp(_heap.length - 1);
      return;
    }
    if (compareBestFirst(item, _heap[0]) < 0) {
      _heap[0] = item;
      _siftDown(0);
    }
  }

  List<T> extractSorted() {
    final result = List<T>.of(_heap)..sort(compareBestFirst);
    return result;
  }

  void _siftUp(int index) {
    var i = index;
    while (i > 0) {
      final parent = (i - 1) >> 1;
      if (compareBestFirst(_heap[i], _heap[parent]) > 0) {
        final tmp = _heap[i];
        _heap[i] = _heap[parent];
        _heap[parent] = tmp;
        i = parent;
      } else {
        break;
      }
    }
  }

  void _siftDown(int index) {
    var i = index;
    final length = _heap.length;
    while (true) {
      final left = (i << 1) + 1;
      final right = left + 1;
      var worst = i;
      if (left < length && compareBestFirst(_heap[left], _heap[worst]) > 0) {
        worst = left;
      }
      if (right < length && compareBestFirst(_heap[right], _heap[worst]) > 0) {
        worst = right;
      }
      if (worst == i) break;
      final tmp = _heap[i];
      _heap[i] = _heap[worst];
      _heap[worst] = tmp;
      i = worst;
    }
  }
}
