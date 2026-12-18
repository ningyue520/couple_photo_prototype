import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'couple_sync_protocol.dart';

/// 局域网传输队列条目方向。
enum SyncTransferDirection { upload, download }

/// 局域网传输队列条目实时状态。
enum SyncTransferItemStatus { queued, transferring, completed, failed }

/// 单条媒体（缩略图 / 原图 / 留声）传输队列实时记录。
@immutable
class SyncTransferQueueItem {
  const SyncTransferQueueItem({
    required this.itemKey,
    required this.photoId,
    required this.albumId,
    required this.displayTitle,
    required this.tier,
    required this.direction,
    required this.status,
    this.transferredBytes = 0,
    this.totalBytes = 0,
    this.resumedFromBytes = 0,
    this.attemptCount = 1,
    this.lastErrorMessage = '',
    this.updatedAtMs = 0,
  });

  final String itemKey;
  final String photoId;
  final String albumId;
  final String displayTitle;
  final SyncBlobTier tier;
  final SyncTransferDirection direction;
  final SyncTransferItemStatus status;
  final int transferredBytes;
  final int totalBytes;
  final int resumedFromBytes;
  final int attemptCount;
  final String lastErrorMessage;
  final int updatedAtMs;

  bool get isResumed => resumedFromBytes > 0;
  String get resumeLabel =>
      '已跨会话续传 ${(resumedFromBytes / 1048576).toStringAsFixed(1)} MB / ${(totalBytes / 1048576).toStringAsFixed(1)} MB';

  double get progressRatio {
    if (status == SyncTransferItemStatus.completed) return 1.0;
    if (totalBytes <= 0) return 0.0;
    return (transferredBytes / totalBytes).clamp(0.0, 1.0);
  }

  String get tierLabel => switch (tier) {
    SyncBlobTier.thumbnail => '缩略图',
    SyncBlobTier.original => '高清原图',
    SyncBlobTier.motion => '实况视频',
    SyncBlobTier.voiceNote => '留声语音',
  };

  String get directionLabel =>
      direction == SyncTransferDirection.upload ? '发送给 TA' : '从 TA 接收';

  SyncTransferQueueItem copyWith({
    String? displayTitle,
    SyncTransferItemStatus? status,
    int? transferredBytes,
    int? totalBytes,
    int? resumedFromBytes,
    int? attemptCount,
    String? lastErrorMessage,
    int? updatedAtMs,
  }) {
    return SyncTransferQueueItem(
      itemKey: itemKey,
      photoId: photoId,
      albumId: albumId,
      displayTitle: displayTitle ?? this.displayTitle,
      tier: tier,
      direction: direction,
      status: status ?? this.status,
      transferredBytes: transferredBytes ?? this.transferredBytes,
      totalBytes: totalBytes ?? this.totalBytes,
      resumedFromBytes: resumedFromBytes ?? this.resumedFromBytes,
      attemptCount: attemptCount ?? this.attemptCount,
      lastErrorMessage: lastErrorMessage ?? this.lastErrorMessage,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncTransferQueueItem &&
          other.itemKey == itemKey &&
          other.photoId == photoId &&
          other.albumId == albumId &&
          other.displayTitle == displayTitle &&
          other.tier == tier &&
          other.direction == direction &&
          other.status == status &&
          other.transferredBytes == transferredBytes &&
          other.totalBytes == totalBytes &&
          other.resumedFromBytes == resumedFromBytes &&
          other.attemptCount == attemptCount &&
          other.lastErrorMessage == lastErrorMessage &&
          other.updatedAtMs == updatedAtMs);

  @override
  int get hashCode => Object.hash(
    itemKey,
    photoId,
    albumId,
    displayTitle,
    tier,
    direction,
    status,
    transferredBytes,
    totalBytes,
    resumedFromBytes,
    attemptCount,
    lastErrorMessage,
    updatedAtMs,
  );
}

/// F-05 顶栏可视化传输队列实时不可变快照（供状态胶囊与队列面板局部订阅）。
@immutable
class SyncTransferQueueSnapshot {
  const SyncTransferQueueSnapshot({
    this.items = const <SyncTransferQueueItem>[],
    this.completedCount = 0,
    this.totalCount = 0,
    this.failedCount = 0,
    this.activeCount = 0,
    this.speedBytesPerSec = 0.0,
    this.autoDiscoveryActive = false,
    this.autoConnectedViaLan = false,
  });

  static const SyncTransferQueueSnapshot empty = SyncTransferQueueSnapshot();

  final List<SyncTransferQueueItem> items;
  final int completedCount;
  final int totalCount;
  final int failedCount;
  final int activeCount;
  final double speedBytesPerSec;
  final bool autoDiscoveryActive;
  final bool autoConnectedViaLan;

  bool get isActive => activeCount > 0;
  bool get hasItems => totalCount > 0 || items.isNotEmpty;
  bool get hasFailures => failedCount > 0;
  bool get hasResumedItems => items.any((e) => e.isResumed);

  double get progressRatio {
    if (totalCount <= 0) return completedCount > 0 ? 1.0 : 0.0;
    return (completedCount / totalCount).clamp(0.0, 1.0);
  }

  String get formattedProgressLabel => '$completedCount/$totalCount';

  String get formattedSpeedLabel {
    if (!speedBytesPerSec.isFinite || speedBytesPerSec <= 0) {
      return isActive ? '连接测速中' : '';
    }
    if (speedBytesPerSec < 1024) {
      return '${speedBytesPerSec.round()} B/s';
    }
    if (speedBytesPerSec < 1024 * 1024) {
      return '${(speedBytesPerSec / 1024).toStringAsFixed(0)} KB/s';
    }
    return '${(speedBytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncTransferQueueSnapshot &&
          other.completedCount == completedCount &&
          other.totalCount == totalCount &&
          other.failedCount == failedCount &&
          other.activeCount == activeCount &&
          (other.speedBytesPerSec - speedBytesPerSec).abs() < 1.0 &&
          other.autoDiscoveryActive == autoDiscoveryActive &&
          other.autoConnectedViaLan == autoConnectedViaLan &&
          listEquals(other.items, items));

  @override
  int get hashCode => Object.hash(
    completedCount,
    totalCount,
    failedCount,
    activeCount,
    speedBytesPerSec.round(),
    autoDiscoveryActive,
    autoConnectedViaLan,
    Object.hashAll(items),
  );
}

/// 滑动 2 秒网速统计 + 传输队列状态机（支撑顶栏胶囊毫秒局部刷新与单张断点重传）。
class SyncTransferQueueTracker {
  SyncTransferQueueTracker({int Function()? nowMsProvider})
    : _nowMs = nowMsProvider ?? _defaultNowMs;

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
  static const int _speedWindowMs = 2000;
  static const int _maxTrackedItems = 300;

  final int Function() _nowMs;
  final ValueNotifier<SyncTransferQueueSnapshot> notifier =
      ValueNotifier<SyncTransferQueueSnapshot>(SyncTransferQueueSnapshot.empty);

  final LinkedHashMap<String, SyncTransferQueueItem> _items =
      LinkedHashMap<String, SyncTransferQueueItem>();
  final List<({int atMs, int deltaBytes})> _speedSamples =
      <({int atMs, int deltaBytes})>[];
  bool _autoDiscoveryActive = false;
  bool _autoConnectedViaLan = false;
  bool _disposed = false;

  static String formatBytes(int bytes) {
    final safe = math.max(0, bytes);
    if (safe < 1024) return '$safe B';
    if (safe < 1024 * 1024) {
      return '${(safe / 1024).toStringAsFixed(0)} KB';
    }
    return '${(safe / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// 将底层错误码转化为通俗易懂的大白话，不暴露技术代码。
  static String friendlyFailureMessage(String? errorCode, String? rawMessage) {
    final code = errorCode?.trim().toLowerCase() ?? '';
    if (code.contains('no_connected_peer') ||
        code.contains('not_connected') ||
        code.contains('transport_not_ready')) {
      return '对方设备暂未在线，连上同一 Wi-Fi 后可一键重传';
    }
    if (code.contains('timeout')) {
      return '传输超时，可保留已传进度继续断点续传';
    }
    if (code.contains('unbound')) {
      return '双人连接已结束，本次传输已停止';
    }
    if (code.contains('revoked')) {
      return '当前设备已被主设备移除，无法继续传图';
    }
    final cleaned = rawMessage?.trim() ?? '';
    if (cleaned.isNotEmpty &&
        !cleaned.contains('PlatformException') &&
        !cleaned.contains('_')) {
      return cleaned;
    }
    return '网络波动中断，可点击右侧按钮续传';
  }

  void setAutoConnectionState({
    bool? autoDiscoveryActive,
    bool? autoConnectedViaLan,
  }) {
    if (_disposed) return;
    var changed = false;
    if (autoDiscoveryActive != null &&
        _autoDiscoveryActive != autoDiscoveryActive) {
      _autoDiscoveryActive = autoDiscoveryActive;
      changed = true;
    }
    if (autoConnectedViaLan != null &&
        _autoConnectedViaLan != autoConnectedViaLan) {
      _autoConnectedViaLan = autoConnectedViaLan;
      changed = true;
    }
    if (changed) _publish();
  }

  void enqueueOrUpdate({
    required String itemKey,
    required String photoId,
    required String albumId,
    required String displayTitle,
    required SyncBlobTier tier,
    required SyncTransferDirection direction,
    required int totalBytes,
    SyncTransferItemStatus status = SyncTransferItemStatus.queued,
    int resumedFromBytes = 0,
  }) {
    if (_disposed || itemKey.trim().isEmpty) return;
    final now = _nowMs();
    final prev = _items[itemKey];
    if (prev != null &&
        prev.status == SyncTransferItemStatus.completed &&
        status == SyncTransferItemStatus.queued) {
      return;
    }
    final nextTotal = math.max(totalBytes, prev?.totalBytes ?? 0);
    final nextTitle = displayTitle.trim().isNotEmpty
        ? displayTitle.trim()
        : (prev?.displayTitle ?? '照片回忆');
    _items[itemKey] = SyncTransferQueueItem(
      itemKey: itemKey,
      photoId: photoId,
      albumId: albumId,
      displayTitle: nextTitle,
      tier: tier,
      direction: direction,
      status: status,
      transferredBytes: prev?.transferredBytes ?? resumedFromBytes,
      totalBytes: nextTotal,
      resumedFromBytes: math.max(resumedFromBytes, prev?.resumedFromBytes ?? 0),
      attemptCount: prev?.attemptCount ?? 1,
      lastErrorMessage: status == SyncTransferItemStatus.failed
          ? (prev?.lastErrorMessage ?? '')
          : '',
      updatedAtMs: now,
    );
    _trimExcessItems();
    _publish();
  }

  void markTransferring({
    required String itemKey,
    required String photoId,
    required String albumId,
    required String displayTitle,
    required SyncBlobTier tier,
    required SyncTransferDirection direction,
    required int totalBytes,
    int resumedFromBytes = 0,
  }) {
    if (_disposed || itemKey.trim().isEmpty) return;
    final now = _nowMs();
    final prev = _items[itemKey];
    final nextAttempt = prev == null
        ? 1
        : (prev.status == SyncTransferItemStatus.failed
              ? prev.attemptCount + 1
              : prev.attemptCount);
    final alreadyTransferring = prev?.status == SyncTransferItemStatus.transferring;
    final effectiveResumed = math.max(0, resumedFromBytes);
    final nextTotal = math.max(totalBytes, prev?.totalBytes ?? 0);
    _items[itemKey] = SyncTransferQueueItem(
      itemKey: itemKey,
      photoId: photoId,
      albumId: albumId,
      displayTitle: displayTitle.trim().isNotEmpty
          ? displayTitle.trim()
          : (prev?.displayTitle ?? '照片回忆'),
      tier: tier,
      direction: direction,
      status: SyncTransferItemStatus.transferring,
      transferredBytes: alreadyTransferring ? prev!.transferredBytes : effectiveResumed,
      totalBytes: nextTotal,
      resumedFromBytes: effectiveResumed,
      attemptCount: nextAttempt,
      lastErrorMessage: '',
      updatedAtMs: now,
    );
    _trimExcessItems();
    _publish();
  }

  void updateByteProgress({
    required String itemKey,
    required int transferredBytes,
    int? totalBytes,
    int? resumedFromBytes,
  }) {
    if (_disposed) return;
    final existing = _items[itemKey];
    if (existing == null) return;
    final now = _nowMs();
    final clampedBytes = math.max(0, transferredBytes);
    final prevBytes = existing.transferredBytes;
    final delta = clampedBytes - math.max<int>(prevBytes, resumedFromBytes ?? 0);
    if (delta > 0) {
      _speedSamples.add((atMs: now, deltaBytes: delta));
    }
    _pruneOldSpeedSamples(now);
    final nextTotal = math.max(
      totalBytes ?? existing.totalBytes,
      clampedBytes,
    );
    _items[itemKey] = existing.copyWith(
      status: SyncTransferItemStatus.transferring,
      transferredBytes: clampedBytes,
      totalBytes: nextTotal,
      resumedFromBytes: resumedFromBytes ?? existing.resumedFromBytes,
      lastErrorMessage: '',
      updatedAtMs: now,
    );
    _publish();
  }

  void markCompleted({required String itemKey, int? bytesTransferred}) {
    if (_disposed) return;
    final existing = _items[itemKey];
    if (existing == null) return;
    final now = _nowMs();
    final finalTotal = math.max(
      existing.totalBytes,
      bytesTransferred ?? existing.transferredBytes,
    );
    final delta = finalTotal - existing.transferredBytes;
    if (delta > 0 && bytesTransferred != null && bytesTransferred > 0) {
      _speedSamples.add((atMs: now, deltaBytes: delta));
    }
    _pruneOldSpeedSamples(now);
    _items[itemKey] = existing.copyWith(
      status: SyncTransferItemStatus.completed,
      transferredBytes: finalTotal,
      totalBytes: finalTotal,
      lastErrorMessage: '',
      updatedAtMs: now,
    );
    _publish();
  }

  void markFailed({required String itemKey, required String reason}) {
    if (_disposed) return;
    final existing = _items[itemKey];
    if (existing == null) return;
    final now = _nowMs();
    _pruneOldSpeedSamples(now);
    _items[itemKey] = existing.copyWith(
      status: SyncTransferItemStatus.failed,
      lastErrorMessage: reason.trim().isNotEmpty
          ? reason.trim()
          : '网络波动中断，可点击右侧按钮续传',
      updatedAtMs: now,
    );
    _publish();
  }

  void clearCompleted() {
    if (_disposed) return;
    final hasCompleted = _items.values.any(
      (e) => e.status == SyncTransferItemStatus.completed,
    );
    if (!hasCompleted) return;
    _items.removeWhere(
      (_, v) => v.status == SyncTransferItemStatus.completed,
    );
    if (_items.isEmpty) {
      _speedSamples.clear();
    }
    _publish();
  }

  void removeItem(String key) {
    if (!_disposed && _items.remove(key) != null) _publish();
  }

  void removeForPhoto(String photoId) {
    if (_disposed || photoId.trim().isEmpty) return;
    final before = _items.length;
    _items.removeWhere((_, v) => v.photoId == photoId);
    if (_items.length != before) {
      _publish();
    }
  }

  void removeForAlbum(String albumId) {
    if (_disposed || albumId.trim().isEmpty) return;
    final before = _items.length;
    _items.removeWhere((_, v) => v.albumId == albumId);
    if (_items.length != before) {
      _publish();
    }
  }

  void reset() {
    if (_disposed) return;
    _items.clear();
    _speedSamples.clear();
    _publish();
  }

  void setSnapshotDirectlyForTesting(SyncTransferQueueSnapshot snapshot) {
    if (_disposed) return;
    _items.clear();
    for (final item in snapshot.items) {
      _items[item.itemKey] = item;
    }
    _autoDiscoveryActive = snapshot.autoDiscoveryActive;
    _autoConnectedViaLan = snapshot.autoConnectedViaLan;
    notifier.value = snapshot;
  }

  void _trimExcessItems() {
    while (_items.length > _maxTrackedItems) {
      String? completedKey;
      for (final entry in _items.entries) {
        if (entry.value.status == SyncTransferItemStatus.completed) {
          completedKey = entry.key;
          break;
        }
      }
      _items.remove(completedKey ?? _items.keys.first);
    }
  }

  void _pruneOldSpeedSamples(int now) {
    _speedSamples.removeWhere((s) => now - s.atMs > _speedWindowMs);
  }

  double _computeSpeedBytesPerSec(int now, bool anyActive) {
    _pruneOldSpeedSamples(now);
    if (!anyActive || _speedSamples.isEmpty) return 0.0;
    var totalDelta = 0;
    var oldestMs = now;
    for (final s in _speedSamples) {
      totalDelta += s.deltaBytes;
      if (s.atMs < oldestMs) oldestMs = s.atMs;
    }
    if (totalDelta <= 0) return 0.0;
    final spanMs = math.max(250, now - oldestMs);
    return (totalDelta * 1000.0) / spanMs;
  }

  void _publish() {
    if (_disposed) return;
    final now = _nowMs();
    final ordered = _items.values.toList(growable: false)
      ..sort((a, b) {
        int rank(SyncTransferItemStatus s) => switch (s) {
          SyncTransferItemStatus.failed => 0,
          SyncTransferItemStatus.transferring => 1,
          SyncTransferItemStatus.queued => 2,
          SyncTransferItemStatus.completed => 3,
        };
        final cmp = rank(a.status).compareTo(rank(b.status));
        if (cmp != 0) return cmp;
        return b.updatedAtMs.compareTo(a.updatedAtMs);
      });

    var completed = 0;
    var failed = 0;
    var active = 0;
    for (final item in ordered) {
      switch (item.status) {
        case SyncTransferItemStatus.completed:
          completed++;
        case SyncTransferItemStatus.failed:
          failed++;
        case SyncTransferItemStatus.queued:
        case SyncTransferItemStatus.transferring:
          active++;
      }
    }
    final speed = _computeSpeedBytesPerSec(now, active > 0);
    notifier.value = SyncTransferQueueSnapshot(
      items: List<SyncTransferQueueItem>.unmodifiable(ordered),
      completedCount: completed,
      totalCount: ordered.length,
      failedCount: failed,
      activeCount: active,
      speedBytesPerSec: speed,
      autoDiscoveryActive: _autoDiscoveryActive,
      autoConnectedViaLan: _autoConnectedViaLan,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _items.clear();
    _speedSamples.clear();
    notifier.dispose();
  }
}
