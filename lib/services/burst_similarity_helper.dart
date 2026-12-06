import '../models/album_model.dart';

/// 连拍相似照片探测助手：结合 64-bit 感知哈希（dHash）汉明距离与拍摄时间差识别连拍废片簇。
class BurstSimilarityHelper {
  BurstSimilarityHelper._();

  static final RegExp _hex64Pattern = RegExp(r'^[0-9a-fA-F]{16}$');

  /// 计算两个 16 位十六进制（64-bit）dHash 的汉明距离；任意输入为空或格式非法时返回 null。
  static int? hammingDistance(String? hexA, String? hexB) {
    final normA = _normalizeHex64(hexA);
    final normB = _normalizeHex64(hexB);
    if (normA == null || normB == null) return null;

    final hiA = int.tryParse(normA.substring(0, 8), radix: 16);
    final loA = int.tryParse(normA.substring(8, 16), radix: 16);
    final hiB = int.tryParse(normB.substring(0, 8), radix: 16);
    final loB = int.tryParse(normB.substring(8, 16), radix: 16);
    if (hiA == null || loA == null || hiB == null || loB == null) {
      return null;
    }
    return _popcount32(hiA ^ hiB) + _popcount32(loA ^ loB);
  }

  /// 判定两张照片是否属于相似连拍：
  /// 满足真实拍摄时间差 `<= maxSeconds` 或 64-bit dHash 汉明距离 `<= maxHammingDistance` 即返回 true。
  static bool arePhotosSimilar(
    PhotoItem a,
    PhotoItem b, {
    int maxSeconds = 15,
    int maxHammingDistance = 10,
  }) {
    if (a.id == b.id) return false;
    final dist = hammingDistance(a.dHash, b.dHash);
    if (dist != null && dist <= maxHammingDistance) {
      return true;
    }
    final tsA = _comparableTimestampMs(a);
    final tsB = _comparableTimestampMs(b);
    if (tsA != null && tsB != null) {
      final deltaMs = (tsA - tsB).abs();
      if (deltaMs <= maxSeconds * 1000) {
        return true;
      }
    }
    return false;
  }

  /// 在候选池中找出与当前照片最相似的连拍搭档（优先最小 dHash 汉明距离，其次最小拍摄时间差）。
  static PhotoItem? findSimilarCandidate(
    PhotoItem current,
    List<PhotoItem> pool, {
    int maxSeconds = 15,
    int maxHammingDistance = 10,
  }) {
    PhotoItem? best;
    int? bestHamming;
    int? bestDeltaMs;
    final currentTs = _comparableTimestampMs(current);

    for (final candidate in pool) {
      if (candidate.id == current.id) continue;
      if (!arePhotosSimilar(
        current,
        candidate,
        maxSeconds: maxSeconds,
        maxHammingDistance: maxHammingDistance,
      )) {
        continue;
      }
      final dist = hammingDistance(current.dHash, candidate.dHash);
      final candTs = _comparableTimestampMs(candidate);
      final deltaMs = currentTs != null && candTs != null
          ? (currentTs - candTs).abs()
          : null;

      if (best == null) {
        best = candidate;
        bestHamming = dist;
        bestDeltaMs = deltaMs;
        continue;
      }

      if (dist != null && (bestHamming == null || dist < bestHamming)) {
        best = candidate;
        bestHamming = dist;
        bestDeltaMs = deltaMs;
        continue;
      }
      if (dist == bestHamming &&
          deltaMs != null &&
          (bestDeltaMs == null || deltaMs < bestDeltaMs)) {
        best = candidate;
        bestHamming = dist;
        bestDeltaMs = deltaMs;
      }
    }
    return best;
  }

  /// 将有序照片列表按相邻相似关系切分为连续连拍簇（仅保留成员数 >= 2 的簇）。
  static List<List<PhotoItem>> groupBurstRuns(
    List<PhotoItem> photos, {
    int maxSeconds = 15,
    int maxHammingDistance = 10,
  }) {
    if (photos.length < 2) return const <List<PhotoItem>>[];
    final groups = <List<PhotoItem>>[];
    var currentRun = <PhotoItem>[photos.first];

    for (var i = 1; i < photos.length; i++) {
      final prev = currentRun.last;
      final curr = photos[i];
      if (arePhotosSimilar(
        prev,
        curr,
        maxSeconds: maxSeconds,
        maxHammingDistance: maxHammingDistance,
      )) {
        currentRun.add(curr);
      } else {
        if (currentRun.length >= 2) {
          groups.add(List<PhotoItem>.unmodifiable(currentRun));
        }
        currentRun = <PhotoItem>[curr];
      }
    }
    if (currentRun.length >= 2) {
      groups.add(List<PhotoItem>.unmodifiable(currentRun));
    }
    return List<List<PhotoItem>>.unmodifiable(groups);
  }

  /// 评估连拍簇中单帧的「清晰度 × 人像焦点」推荐分：
  /// - 在同一次连拍中，对焦锐利、无运动模糊的帧压缩率更低（[PhotoItem.fileSizeBytes] 更大）；
  /// - 叠加端侧人像/双人同框（[PhotoItem.isCouplePhoto] / [PhotoItem.faceCount]）、微笑/人像标签与心动/实况权重；
  /// - 轻微偏好簇中段非首尾按快门瞬间的稳定帧。
  static double scoreBurstFrame(
    PhotoItem photo, {
    required List<PhotoItem> burst,
    required int indexInBurst,
  }) {
    double score = 0.0;

    // 1. 相对文件体积清晰度代理分（0..45 分）：同场景连拍中细节更锐利的帧字节数显著更高。
    int maxBytes = 0;
    int minBytes = 1 << 62;
    for (final item in burst) {
      final bytes = item.fileSizeBytes;
      if (bytes != null && bytes > 0) {
        if (bytes > maxBytes) maxBytes = bytes;
        if (bytes < minBytes) minBytes = bytes;
      }
    }
    final bytes = photo.fileSizeBytes;
    if (bytes != null && bytes > 0 && maxBytes > 0) {
      if (maxBytes > minBytes) {
        score += ((bytes - minBytes) / (maxBytes - minBytes)) * 45.0;
      } else {
        score += 22.5;
      }
    }

    // 2. 人像与双人合照加权（0..32 分）。
    final faces = photo.faceCount ?? 0;
    if (photo.isCouplePhoto || faces == 2) {
      score += 24.0;
    } else if (faces >= 1) {
      score += 14.0;
    }
    if (photo.focusX != null || photo.focusY != null) {
      score += 4.0;
    }
    for (final tag in photo.autoTags) {
      final lower = tag.toLowerCase();
      if (lower.contains('smile') ||
          lower.contains('微笑') ||
          lower.contains('合影') ||
          lower.contains('双人') ||
          lower.contains('人像')) {
        score += 4.0;
        break;
      }
    }

    // 3. 实况与心动先验（0..12 分）。
    if (photo.isLivePhoto) score += 6.0;
    if (photo.initialHearts > 1) {
      score += (photo.initialHearts.clamp(1, 5) - 1) * 1.5;
    }

    // 4. 稳定中段微偏置（0..4 分）：降低首尾按快门抖动帧权重。
    if (burst.length >= 3) {
      final center = (burst.length - 1) * 0.5;
      final normDist = (indexInBurst - center).abs() / center;
      score += (1.0 - normDist) * 4.0;
    }

    return score;
  }

  /// 从一个连拍簇（`length >= 2`）中选出最清晰/最具表现力的推荐最佳帧。
  static PhotoItem? pickBestFrameInBurst(List<PhotoItem> burst) {
    if (burst.length < 2) return null;
    PhotoItem best = burst.first;
    double bestScore = scoreBurstFrame(best, burst: burst, indexInBurst: 0);
    for (var i = 1; i < burst.length; i++) {
      final candidate = burst[i];
      final score = scoreBurstFrame(candidate, burst: burst, indexInBurst: i);
      if (score > bestScore) {
        best = candidate;
        bestScore = score;
      }
    }
    return best;
  }

  /// 对整册照片识别全部连拍簇，返回各连拍簇的「最佳帧 photoId」集合。
  static Set<String> pickBestFrameIds(
    List<PhotoItem> photos, {
    int maxSeconds = 15,
    int maxHammingDistance = 10,
  }) {
    final groups = groupBurstRuns(
      photos,
      maxSeconds: maxSeconds,
      maxHammingDistance: maxHammingDistance,
    );
    if (groups.isEmpty) return const <String>{};
    final bestIds = <String>{};
    for (final group in groups) {
      final best = pickBestFrameInBurst(group);
      if (best != null) {
        bestIds.add(best.id);
      }
    }
    return Set<String>.unmodifiable(bestIds);
  }

  static String? _normalizeHex64(String? raw) {
    if (raw == null) return null;
    var value = raw.trim();
    if (value.startsWith('0x') || value.startsWith('0X')) {
      value = value.substring(2);
    }
    if (!_hex64Pattern.hasMatch(value)) return null;
    return value.toLowerCase();
  }

  static int? _comparableTimestampMs(PhotoItem photo) {
    final ts = photo.capturedAtEpochMs ?? photo.takenAtMs;
    if (ts == null || ts <= 0) return null;
    return ts;
  }

  static int _popcount32(int value) {
    var x = value & 0xFFFFFFFF;
    var count = 0;
    while (x != 0) {
      x &= x - 1;
      count++;
    }
    return count;
  }
}
