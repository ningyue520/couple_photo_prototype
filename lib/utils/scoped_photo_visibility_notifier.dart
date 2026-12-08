import 'dart:async';

import 'package:flutter/foundation.dart';

/// 按 `photoId` 定向分发的源照片可见性通知器：
/// - 继承自 `ValueNotifier<String?>`，100% 向下兼容既有仅读写 `hiddenPhotoId` 的调用方；
/// - 当 [value] 从旧 ID 切换至新 ID 时，仅精准唤醒最多 2 张对应照片卡片的局部 `ValueListenable<bool>`，
///   将看图器进出瞬间画廊网格的重建开销从 O(N) 降至 O(1)；
/// - 全程免疫同步重入撕裂、`dispose()` 后晚到写入及未挂监听即弃用导致的空桶泄漏。
class ScopedPhotoVisibilityNotifier extends ValueNotifier<String?> {
  ScopedPhotoVisibilityNotifier([super.value]);

  static const _AlwaysVisibleListenable _disposedFallbackListenable =
      _AlwaysVisibleListenable();

  final Map<String, _ScopedPhotoEntryNotifier> _scopedNotifiers =
      <String, _ScopedPhotoEntryNotifier>{};
  bool _disposed = false;

  /// 返回指定 [photoId] 当前是否可见（未被看图器转场隐藏）：
  /// - `true`：正常展示源卡片；
  /// - `false`：当前卡片正被看图器转场隐藏（`value == photoId`）。
  bool isPhotoVisible(String photoId) => _disposed || super.value != photoId;

  /// 返回指定 [photoId] 专属的局部可见性监听器（`true` 表示可见，`false` 表示隐藏）。
  /// 监听者全部移除后自动从内部索引回收；若创建后同帧未挂监听亦在微任务自动回收。
  ValueListenable<bool> listenableFor(String photoId) {
    if (_disposed) {
      return _disposedFallbackListenable;
    }
    final existing = _scopedNotifiers[photoId];
    if (existing != null && !existing.isDisposed) {
      return existing;
    }
    final entry = _ScopedPhotoEntryNotifier(
      initialValue: super.value != photoId,
      onLastListenerRemoved: () => _pruneEntry(photoId),
    );
    _scopedNotifiers[photoId] = entry;
    scheduleMicrotask(() {
      if (!_disposed &&
          identical(_scopedNotifiers[photoId], entry) &&
          !entry.hasAnyListeners) {
        _pruneEntry(photoId);
      }
    });
    return entry;
  }

  void _pruneEntry(String photoId) {
    if (_disposed) return;
    final entry = _scopedNotifiers[photoId];
    if (entry != null && !entry.hasAnyListeners) {
      _scopedNotifiers.remove(photoId);
      entry.dispose();
    }
  }

  void _syncEntry(String photoId) {
    if (_disposed) return;
    final entry = _scopedNotifiers[photoId];
    if (entry == null || entry.isDisposed) return;
    // 始终以最新 `super.value` 为唯一真理来源，彻底杜绝同步重入引发的永久隐身撕裂。
    entry.setVisible(super.value != photoId);
  }

  @override
  set value(String? newValue) {
    if (_disposed) return;
    final String? previous = super.value;
    if (previous == newValue) {
      return;
    }
    super.value = newValue;
    if (_disposed) return;
    if (previous != null) {
      _syncEntry(previous);
    }
    if (newValue != null) {
      _syncEntry(newValue);
    }
    final String? latest = super.value;
    if (latest != null && latest != previous && latest != newValue) {
      _syncEntry(latest);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final entries = _scopedNotifiers.values.toList(growable: false);
    _scopedNotifiers.clear();
    for (final entry in entries) {
      entry.dispose();
    }
    super.dispose();
  }
}

class _AlwaysVisibleListenable implements ValueListenable<bool> {
  const _AlwaysVisibleListenable();

  @override
  bool get value => true;

  @override
  void addListener(VoidCallback listener) {}

  @override
  void removeListener(VoidCallback listener) {}
}

class _ScopedPhotoEntryNotifier extends ValueNotifier<bool> {
  _ScopedPhotoEntryNotifier({
    required bool initialValue,
    required this.onLastListenerRemoved,
  }) : super(initialValue);

  final VoidCallback onLastListenerRemoved;
  bool _isDisposed = false;

  bool get isDisposed => _isDisposed;
  bool get hasAnyListeners => !_isDisposed && hasListeners;

  void setVisible(bool visible) {
    if (_isDisposed) return;
    if (value != visible) {
      value = visible;
    }
  }

  @override
  void addListener(VoidCallback listener) {
    if (_isDisposed) return;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    if (_isDisposed) return;
    super.removeListener(listener);
    if (!hasListeners) {
      onLastListenerRemoved();
    }
  }

  @override
  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    super.dispose();
  }
}
