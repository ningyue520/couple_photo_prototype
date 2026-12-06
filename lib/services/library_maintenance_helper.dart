import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import 'media_import_service.dart';

/// 存储空间可视化仪表盘的分项类别。
enum StorageSegmentKind {
  photos('原图'),
  motion('实况'),
  audioAndVoice('留声与配乐'),
  vault('隐私暗室'),
  cacheAndIndex('缓存与索引');

  const StorageSegmentKind(this.label);

  final String label;
}

/// 单个存储分项占用数据（供分层进度条与明细列表共享）。
@immutable
class StorageBreakdownSegment {
  const StorageBreakdownSegment({
    required this.kind,
    required this.label,
    required this.bytes,
    required this.ratio,
    this.countLabel,
  });

  final StorageSegmentKind kind;
  final String label;
  final int bytes;
  final double ratio;
  final String? countLabel;
}

/// 存储空间可视化仪表盘与自愈体检快照。
@immutable
class StorageDashboardSnapshot {
  const StorageDashboardSnapshot({
    required this.segments,
    required this.visibleTotalBytes,
    required this.orphanCount,
    required this.orphanBytes,
    required this.isEstimated,
    required this.healthScore,
    required this.healthLabel,
    required this.diagnosisSummary,
  });

  final List<StorageBreakdownSegment> segments;
  final int visibleTotalBytes;
  final int orphanCount;
  final int orphanBytes;
  final bool isEstimated;
  final int healthScore;
  final String healthLabel;
  final String diagnosisSummary;

  bool get hasOrphans => orphanCount > 0 || orphanBytes > 0;
}

/// 存储空间分项体检模型与孤儿/缓存自愈诊断辅助纯逻辑模块。
class LibraryMaintenanceHelper {
  const LibraryMaintenanceHelper._();

  /// 从原生深度体检报告构建严格脱敏的存储仪表盘快照。
  ///
  /// 隐私红线：当 [includeVault] 为 `false`（暗室未解锁或处于伪装模式）时，
  /// 严禁输出 `vault` 分段，且 [visibleTotalBytes] 严格扣除 `report.vaultBytes`。
  static StorageDashboardSnapshot buildFromHealthReport(
    StorageHealthReport report, {
    required bool includeVault,
    int voiceNoteCount = 0,
    int voiceNoteBytes = 0,
  }) {
    final safeVoiceBytes = voiceNoteBytes > 0 ? voiceNoteBytes : 0;
    final audioCombinedBytes = report.audioBytes + safeVoiceBytes;
    final visibleVaultBytes = includeVault ? report.vaultBytes : 0;
    final visibleTotal =
        report.photoBytes +
        report.motionBytes +
        audioCombinedBytes +
        visibleVaultBytes +
        report.thumbCacheBytes;

    double ratioFor(int bytes) {
      if (visibleTotal <= 0 || bytes <= 0) return 0.0;
      return (bytes / visibleTotal).clamp(0.0, 1.0);
    }

    final audioCountParts = <String>[
      if (report.audioCount > 0) '${report.audioCount} 首配乐',
      if (voiceNoteCount > 0) '$voiceNoteCount 段留声',
    ];

    final segments = <StorageBreakdownSegment>[
      StorageBreakdownSegment(
        kind: StorageSegmentKind.photos,
        label: StorageSegmentKind.photos.label,
        bytes: report.photoBytes,
        ratio: ratioFor(report.photoBytes),
        countLabel: report.photoCount > 0 ? '${report.photoCount} 张' : null,
      ),
      StorageBreakdownSegment(
        kind: StorageSegmentKind.motion,
        label: StorageSegmentKind.motion.label,
        bytes: report.motionBytes,
        ratio: ratioFor(report.motionBytes),
      ),
      StorageBreakdownSegment(
        kind: StorageSegmentKind.audioAndVoice,
        label: StorageSegmentKind.audioAndVoice.label,
        bytes: audioCombinedBytes,
        ratio: ratioFor(audioCombinedBytes),
        countLabel: audioCountParts.isEmpty ? null : audioCountParts.join(' · '),
      ),
      if (includeVault && visibleVaultBytes > 0)
        StorageBreakdownSegment(
          kind: StorageSegmentKind.vault,
          label: StorageSegmentKind.vault.label,
          bytes: visibleVaultBytes,
          ratio: ratioFor(visibleVaultBytes),
        ),
      StorageBreakdownSegment(
        kind: StorageSegmentKind.cacheAndIndex,
        label: StorageSegmentKind.cacheAndIndex.label,
        bytes: report.thumbCacheBytes,
        ratio: ratioFor(report.thumbCacheBytes),
      ),
    ];

    final hasOrphans = report.orphanCount > 0 || report.orphanBytes > 0;
    var score = 100;
    if (hasOrphans) {
      score -= (report.orphanCount * 3).clamp(8, 30);
    }
    if (report.thumbCacheBytes > 256 * 1024 * 1024) {
      score -= 8;
    }
    score = score.clamp(50, 100);

    final healthLabel = hasOrphans ? '可释放残留' : '索引健康';
    final diagnosisSummary = buildSelfHealAdvice(report);

    return StorageDashboardSnapshot(
      segments: List<StorageBreakdownSegment>.unmodifiable(segments),
      visibleTotalBytes: visibleTotal,
      orphanCount: report.orphanCount,
      orphanBytes: report.orphanBytes,
      isEstimated: false,
      healthScore: score,
      healthLabel: healthLabel,
      diagnosisSummary: diagnosisSummary,
    );
  }

  /// 基于内存元数据零 IO 估算本地存储分层（用于设置页首屏即时展示，不提前触发磁盘扫描与绝不触碰暗室）。
  static StorageDashboardSnapshot buildLocalEstimate({
    required List<AlbumModel> albums,
    required int trashEstimatedBytes,
    int voiceNoteCount = 0,
    int voiceNoteBytes = 0,
  }) {
    var photoCount = 0;
    var photoBytes = 0;
    var motionCount = 0;
    var motionBytes = 0;
    var bgmCount = 0;

    for (final album in albums) {
      if (album.hasCustomBgm) bgmCount++;
      for (final photo in album.photos) {
        photoCount++;
        final knownBytes = photo.fileSizeBytes;
        if (knownBytes != null && knownBytes > 0) {
          photoBytes += knownBytes;
        } else if (photo.isLocalFile) {
          // 缺失单图体积元数据时按 1.6 MB 保守估算
          photoBytes += 1600 * 1024;
        }
        if (photo.isMotion) {
          motionCount++;
          final durationSec = ((photo.motionDurationMs ?? 2000) / 1000.0)
              .clamp(0.5, 10.0);
          motionBytes += (durationSec * 650 * 1024).round();
        }
      }
    }

    final safeTrashBytes = trashEstimatedBytes > 0 ? trashEstimatedBytes : 0;
    final effectivePhotoBytes = photoBytes + safeTrashBytes;
    final safeVoiceBytes = voiceNoteBytes > 0
        ? voiceNoteBytes
        : voiceNoteCount * 96 * 1024;
    final estimatedBgmBytes = bgmCount * 3800 * 1024;
    final audioCombinedBytes = safeVoiceBytes + estimatedBgmBytes;
    final estimatedCacheBytes = photoCount * 48 * 1024;
    final total =
        effectivePhotoBytes +
        motionBytes +
        audioCombinedBytes +
        estimatedCacheBytes;

    double ratioFor(int bytes) {
      if (total <= 0 || bytes <= 0) return 0.0;
      return (bytes / total).clamp(0.0, 1.0);
    }

    final audioParts = <String>[
      if (bgmCount > 0) '$bgmCount 首配乐',
      if (voiceNoteCount > 0) '$voiceNoteCount 段留声',
    ];

    final segments = <StorageBreakdownSegment>[
      StorageBreakdownSegment(
        kind: StorageSegmentKind.photos,
        label: StorageSegmentKind.photos.label,
        bytes: effectivePhotoBytes,
        ratio: ratioFor(effectivePhotoBytes),
        countLabel: '$photoCount 张',
      ),
      StorageBreakdownSegment(
        kind: StorageSegmentKind.motion,
        label: StorageSegmentKind.motion.label,
        bytes: motionBytes,
        ratio: ratioFor(motionBytes),
        countLabel: motionCount > 0 ? '$motionCount 帧' : null,
      ),
      StorageBreakdownSegment(
        kind: StorageSegmentKind.audioAndVoice,
        label: StorageSegmentKind.audioAndVoice.label,
        bytes: audioCombinedBytes,
        ratio: ratioFor(audioCombinedBytes),
        countLabel: audioParts.isEmpty ? null : audioParts.join(' · '),
      ),
      StorageBreakdownSegment(
        kind: StorageSegmentKind.cacheAndIndex,
        label: StorageSegmentKind.cacheAndIndex.label,
        bytes: estimatedCacheBytes,
        ratio: ratioFor(estimatedCacheBytes),
      ),
    ];

    return StorageDashboardSnapshot(
      segments: List<StorageBreakdownSegment>.unmodifiable(segments),
      visibleTotalBytes: total,
      orphanCount: 0,
      orphanBytes: 0,
      isEstimated: true,
      healthScore: 100,
      healthLabel: '估算视图',
      diagnosisSummary: '点击下方体检可精确盘点原图、缓存与 7 天未引用孤儿残留',
    );
  }

  /// 生成温润清晰的孤儿与缓存自愈建议文案。
  static String buildSelfHealAdvice(StorageHealthReport report) {
    final canPurge = report.orphanCount > 0 || report.orphanBytes > 0;
    if (canPurge) {
      return '检测到 ${report.orphanCount} 个超过 7 天未被引用的孤儿媒体文件（可释放 ${formatBytes(report.orphanBytes)}），清理不会影响当前相册、回收站与暗室。';
    }
    return '图库文件索引非常健康，未发现可清理的孤儿媒体残留。';
  }

  /// 统一字节容量可读格式化。
  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}
