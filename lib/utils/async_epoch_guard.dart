/// 轻量级单调代次守卫（V12.0 B-10）：
/// 用于跨页异步操作（拼图导出、相册切换、后台入库回执、Toast/弹窗回调等），
/// 当页面销毁或用户发起新一轮操作时递增代次，安全屏蔽过期异步回调引起的竞态与销毁后 `setState`。
class AsyncEpochGuard {
  int _epoch = 0;
  bool _disposed = false;

  int get currentEpoch => _epoch;
  bool get isDisposed => _disposed;

  /// 开启新一轮异步代次，所有旧代次令牌立即失效。
  /// 若守卫已销毁，返回 `-1`（`isActive(-1)` 恒为 `false`）。
  int begin() {
    if (_disposed) return -1;
    _epoch += 1;
    return _epoch;
  }

  /// 使当前进行中的代次失效（例如切换相册、取消操作），但保留守卫可供后续新一轮操作复用。
  void invalidate() {
    if (_disposed) return;
    _epoch += 1;
  }

  /// 仅当守卫未销毁且令牌严格匹配当前最新代次时返回 `true`。
  bool isActive(int token) => !_disposed && token > 0 && token == _epoch;

  /// 若令牌仍有效则执行回调并返回 `true`，否则静默跳过返回 `false`。
  bool runIfActive(int token, void Function() action) {
    if (!isActive(token)) return false;
    action();
    return true;
  }

  /// 永久销毁守卫（通常在 `State.dispose()` 中调用），所有历史及后续令牌恒失效。
  void dispose() {
    _disposed = true;
    _epoch += 1;
  }
}
