import 'package:flutter/foundation.dart';

import '../services/background_import_coordinator.dart';
import 'glass_toast.dart';

/// 顶部单一灵动状态槽当前激活的状态类型（优先级：toast > importProgress > coViewInvite）。
enum TopDynamicStatusKind { none, toast, importProgress, coViewInvite }

/// V12.0-M3（U-01）全站顶部单一灵动状态槽协调器：
///
/// 统一仲裁顶部短时轻提示（[GlassToast]）、后台导入进度胶囊（[FloatingImportProgressPill]）
/// 与同屏邀请横幅的可见时机，确保任意时刻至多只呈献一种顶部状态，绝不上下叠罗汉。
class TopDynamicStatusCoordinator {
  TopDynamicStatusCoordinator._() {
    GlassToast.isVisibleNotifier.addListener(_recompute);
    BackgroundImportCoordinator.instance.stateListenable.addListener(_recompute);
    _recompute();
  }

  static final TopDynamicStatusCoordinator instance =
      TopDynamicStatusCoordinator._();

  final ValueNotifier<TopDynamicStatusKind> _activeKindNotifier =
      ValueNotifier<TopDynamicStatusKind>(TopDynamicStatusKind.none);

  bool _coViewInvitePending = false;

  /// 对外暴露当前应占据顶部单一灵动状态槽的类型。
  ValueListenable<TopDynamicStatusKind> get activeKindListenable =>
      _activeKindNotifier;

  TopDynamicStatusKind get activeKind => _activeKindNotifier.value;

  /// 同屏邀请是否有待展示请求（仅在无 Toast 且无后台导入进度时点亮）。
  void setCoViewInvitePending(bool pending) {
    if (_coViewInvitePending == pending) return;
    _coViewInvitePending = pending;
    _recompute();
  }

  /// 计算顶部是否允许显示导入进度条（仅当活跃 [GlassToast] 占槽时让位）。
  static bool canShowImportProgress({
    required bool toastVisible,
    required bool importVisible,
  }) {
    return importVisible && !toastVisible;
  }

  /// 计算顶部是否允许显示同屏邀请横幅（须同时让位于 [GlassToast] 与后台导入进度）。
  static bool canShowCoViewInvite({
    required bool toastVisible,
    required bool importVisible,
    required bool hasInvite,
  }) {
    return hasInvite && !toastVisible && !importVisible;
  }

  void _recompute() {
    final bool toastVisible = GlassToast.isVisibleNotifier.value;
    final bool importVisible =
        BackgroundImportCoordinator.instance.state.isVisible;
    final TopDynamicStatusKind next = toastVisible
        ? TopDynamicStatusKind.toast
        : (importVisible
              ? TopDynamicStatusKind.importProgress
              : (_coViewInvitePending
                    ? TopDynamicStatusKind.coViewInvite
                    : TopDynamicStatusKind.none));
    if (_activeKindNotifier.value != next) {
      _activeKindNotifier.value = next;
    }
  }
}
