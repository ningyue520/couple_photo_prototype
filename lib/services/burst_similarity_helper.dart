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
