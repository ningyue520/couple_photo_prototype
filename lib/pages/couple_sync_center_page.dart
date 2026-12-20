import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/lan_realtime_transport.dart';
import '../services/sync/sync_transfer_queue_models.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/qr_code_encoder.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/sync_transfer_queue_sheet.dart';
import '../widgets/v124/v124_live_sync_section.dart';
import 'couple_co_manage_center_page.dart';
import 'qr_scanner_page.dart';

part 'couple_sync/couple_sync_dialogs.dart';

/// 极简开箱即用「同步与备份」页面：
/// - 顶部主卡直显同步状态、进度条、附近伴侣一键连线、立即同步、扫码连线与「出示我的连线码」纯净弹窗；
/// - 精简保留「同步习惯」画质与省流量设置与「我的其他设备」多端入口；
/// - 异常与安全事件（未验签远端解绑、伴侣已解绑、时钟偏差或连线异常）按需温和提示，平时零干扰；
/// - 保留完整公开构造参数签名以 100% 兼容外部调用与底层同步/排他锁能力。
class CoupleSyncCenterPage extends StatefulWidget {
  const CoupleSyncCenterPage({
    super.key,
    required this.store,
    required this.theme,
    this.embedded = false,
    this.coupleLibraryBridge,
    this.onConnectLan,
    this.onConnectLanWithCandidates,
    this.onOpenPairingHub,
    this.onAddMyDevice,
    this.localLanHostHint = '',
    this.localLanPortHint = 0,
    this.initiallyExpandAdvanced = false,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final bool embedded;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final Future<bool> Function(String host, int port)? onConnectLan;
  final Future<bool> Function(
    String host,
    int port,
    List<String> candidateHosts,
  )?
  onConnectLanWithCandidates;
  final VoidCallback? onOpenPairingHub;
  final VoidCallback? onAddMyDevice;
  final String localLanHostHint;
  final int localLanPortHint;
  final bool initiallyExpandAdvanced;

  @override
  State<CoupleSyncCenterPage> createState() => _CoupleSyncCenterPageState();
}

class _CoupleSyncCenterPageState extends State<CoupleSyncCenterPage> {
  static const int _maxSafeEpochMs = 8640000000000000;
  static const Duration _lanOpTimeout = Duration(seconds: 15);

  String? _lanError;
  String? _lastAttemptHost;
  int _lastAttemptPort = 0;
  List<String> _lastAttemptCandidates = const <String>[];

  bool _connecting = false;
  bool _syncingNow = false;
  bool _scanningLanQr = false;
  bool _confirmingUnverifiedUnbind = false;
  bool _loadingLocalLan = false;
  bool _refreshingNearby = false;
  bool _lanQrDialogOpen = false;
  bool _pendingLanRefreshAfterBusy = false;

  int _localLanQuerySeq = 0;
  int _nearbyRefreshSeq = 0;
  bool _localLanEndpointConfirmed = false;
  String _localLanEndpointSpaceId = '';
  String? _localLanQueryError;
  String _localLanHost = '';
  int _localLanPort = 0;
  bool _localLanServerRunning = false;
  List<String> _localLanCandidateIps = const <String>[];
  ValueNotifier<int>? _activeLanQrDialogRevision;

  late bool _wasPaired;
  String _lastObservedSpaceId = '';
  int _lastObservedLanNetworkRevision = 0;
  int _opSeq = 0;
  CoupleSyncTransport? _inFlightCreatedTransport;
  final SyncReconnectToastGate _reconnectToastGate = SyncReconnectToastGate();

  bool get _isChannelBusy => _connecting || _syncingNow;

  void _bumpLocalLanRevision() {
    if (!mounted) return;
    final notifier = _activeLanQrDialogRevision;
    if (notifier == null) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final current = _activeLanQrDialogRevision;
        if (current != null && identical(current, notifier)) {
          current.value++;
        }
      });
      return;
    }
    notifier.value++;
  }

  void _invalidateLocalLanEndpoint({
    bool clearCachedValues = false,
    bool bumpRevision = true,
    bool bumpQuerySeq = true,
  }) {
    if (bumpQuerySeq) {
      _localLanQuerySeq++;
    }
    _localLanEndpointConfirmed = false;
    _localLanQueryError = null;
    if (clearCachedValues) {
      _localLanHost = '';
      _localLanPort = 0;
      _localLanServerRunning = false;
      _localLanCandidateIps = const <String>[];
      _localLanEndpointSpaceId = '';
    }
    if (bumpRevision) {
      _bumpLocalLanRevision();
    }
  }

  void _maybeTriggerDeferredLanRefresh() {
    if (!mounted ||
        _isChannelBusy ||
        !_pendingLanRefreshAfterBusy ||
        !_lanQrDialogOpen ||
        !widget.store.isPaired ||
        widget.store.isOutboundSyncBlocked) {
      return;
    }
    _pendingLanRefreshAfterBusy = false;
    final active = widget.store.activeTransport;
    final bool needsStartLanFallback =
        (active != null && active.kind != SyncTransportKind.lan) ||
        !_localLanServerRunning;
    if (needsStartLanFallback) {
      unawaited(_handleRefreshNearby());
    } else {
      unawaited(_refreshLocalLanAddress());
    }
  }

  @override
  void initState() {
    super.initState();
    _wasPaired = widget.store.isPaired;
    _lastObservedSpaceId = widget.store.space.spaceId.trim();
    _lastObservedLanNetworkRevision = widget.store.lanNetworkRevision;
    _hydrateLanHints();
    widget.store.addListener(_onStoreChanged);
    widget.store.transferQueueListenable.addListener(
      _onTransferQueueOrConnChanged,
    );
    widget.store.connectionStateListenable.addListener(
      _onTransferQueueOrConnChanged,
    );
    _syncReconnectGate(allowToast: false);
    unawaited(_refreshLocalLanAddress(fromLifecycleBuild: true));
  }

  void _onTransferQueueOrConnChanged() {
    if (!mounted) return;
    _syncReconnectGate(allowToast: true);
  }

  void _syncReconnectGate({required bool allowToast}) {
    final queue = widget.store.transferQueueListenable.value;
    final conn = widget.store.connectionStateListenable.value;
    final isConnected = queue.autoConnectedViaLan || conn.liveConnected;
    final hasActiveWork =
        queue.isActive || widget.store.syncProgressListenable.value.syncing;
    final hasPendingOrFailed =
        queue.isActive ||
        queue.hasFailures ||
        widget.store.pendingOfflineOpCount > 0;
    final shouldToast = _reconnectToastGate.recordState(
      isConnected: isConnected,
      hasActiveWork: hasActiveWork,
      hasPendingOrFailed: hasPendingOrFailed,
    );
    if (allowToast && shouldToast && mounted) {
      GlassToast.show(
        context,
        '同一局域网已恢复，正在继续传输',
        theme: widget.theme,
        icon: Icons.wifi_tethering_rounded,
      );
    }
  }

  void _hydrateLanHints() {
    _localLanHost = '';
    _localLanPort = 0;
    _localLanServerRunning = false;
    _localLanCandidateIps = const <String>[];
    _localLanEndpointSpaceId = '';
    _localLanEndpointConfirmed = false;
    _localLanQueryError = null;
    final savedMeta = widget.store.savedTransportMeta;
    final savedHost = (savedMeta['lanHost'] as String?)?.trim() ?? '';
    final savedPort = (savedMeta['lanPort'] as num?)?.toInt() ?? 0;
    if (savedHost.isNotEmpty && savedPort >= 1024) {
      _lastAttemptHost = savedHost;
      _lastAttemptPort = savedPort;
    } else {
      _lastAttemptHost = null;
      _lastAttemptPort = 0;
    }
    _lastAttemptCandidates = const <String>[];
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final bool nowPaired = widget.store.isPaired;
    final bool outboundBlocked = widget.store.isOutboundSyncBlocked;
    final String currentSpaceId = widget.store.space.spaceId.trim();
    final int currentLanNetRev = widget.store.lanNetworkRevision;
    final bool spaceSwitched = currentSpaceId != _lastObservedSpaceId;
    final bool pairedChanged = _wasPaired != nowPaired;
    final bool lanNetworkChanged =
        currentLanNetRev != _lastObservedLanNetworkRevision;
    if (spaceSwitched || pairedChanged) {
      _wasPaired = nowPaired;
      _lastObservedSpaceId = currentSpaceId;
      _lastObservedLanNetworkRevision = currentLanNetRev;
      _localLanQuerySeq++;
      _nearbyRefreshSeq++;
      setState(() {
        _loadingLocalLan = false;
        _refreshingNearby = false;
        _invalidateLocalLanEndpoint(
          clearCachedValues: true,
          bumpRevision: false,
          bumpQuerySeq: false,
        );
        if (!nowPaired || spaceSwitched) {
          _lanError = null;
          _lastAttemptHost = null;
          _lastAttemptPort = 0;
          _lastAttemptCandidates = const <String>[];
        }
      });
      _bumpLocalLanRevision();
      if (nowPaired && !outboundBlocked) {
        unawaited(_refreshLocalLanAddress());
      }
    } else if (outboundBlocked &&
        (_localLanEndpointConfirmed ||
            _localLanServerRunning ||
            _loadingLocalLan ||
            _refreshingNearby ||
            lanNetworkChanged)) {
      _lastObservedLanNetworkRevision = currentLanNetRev;
      _localLanQuerySeq++;
      _nearbyRefreshSeq++;
      setState(() {
        _loadingLocalLan = false;
        _refreshingNearby = false;
        _invalidateLocalLanEndpoint(
          clearCachedValues: true,
          bumpRevision: false,
          bumpQuerySeq: false,
        );
      });
      _bumpLocalLanRevision();
    } else if (lanNetworkChanged) {
      _lastObservedLanNetworkRevision = currentLanNetRev;
      final bool canRefreshAfterNetChange = nowPaired && !outboundBlocked;
      // 网卡变化/断网/切热点/停服瞬间撤除旧二维码并立即进入刷新态，递增代次屏蔽一切迟到旧查询
      _nearbyRefreshSeq++;
      setState(() {
        _refreshingNearby = false;
        _loadingLocalLan = canRefreshAfterNetChange;
        _invalidateLocalLanEndpoint(
          clearCachedValues: true,
          bumpRevision: false,
          bumpQuerySeq: true,
        );
      });
      _bumpLocalLanRevision();
      if (canRefreshAfterNetChange) {
        if (_isChannelBusy) {
          _pendingLanRefreshAfterBusy = true;
        } else {
          final active = widget.store.activeTransport;
          final bool shouldAutoRestartServer =
              _lanQrDialogOpen &&
              active is LanRealtimeTransport &&
              !active.isServerRunning &&
              ((active.boundHost?.trim().isNotEmpty ?? false) ||
                  active.candidateHosts.isNotEmpty);
          if (shouldAutoRestartServer) {
            unawaited(_handleRefreshNearby());
          } else {
            unawaited(
              _refreshLocalLanAddress(allowAutoRestartIfDialogOpen: true),
            );
          }
        }
      }
    } else if (_lanQrDialogOpen) {
      // 弹窗仅订阅自身持有的 revision（不直接捕获旧 Store 引用），由当前活跃 Store 变更统一转发驱动重建。
      _bumpLocalLanRevision();
    }
  }

  @override
  void didUpdateWidget(covariant CoupleSyncCenterPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool storeChanged = !identical(oldWidget.store, widget.store);
    final bool lanHintChanged =
        oldWidget.localLanHostHint != widget.localLanHostHint ||
        oldWidget.localLanPortHint != widget.localLanPortHint;
    if (storeChanged) {
      oldWidget.store.removeListener(_onStoreChanged);
      oldWidget.store.transferQueueListenable.removeListener(
        _onTransferQueueOrConnChanged,
      );
      oldWidget.store.connectionStateListenable.removeListener(
        _onTransferQueueOrConnChanged,
      );
      widget.store.addListener(_onStoreChanged);
      widget.store.transferQueueListenable.addListener(
        _onTransferQueueOrConnChanged,
      );
      widget.store.connectionStateListenable.addListener(
        _onTransferQueueOrConnChanged,
      );
      _reconnectToastGate.reset();
      _syncReconnectGate(allowToast: false);
      _wasPaired = widget.store.isPaired;
      _lastObservedSpaceId = widget.store.space.spaceId.trim();
      _lastObservedLanNetworkRevision = widget.store.lanNetworkRevision;
      _opSeq++;
      _localLanQuerySeq++;
      _nearbyRefreshSeq++;
      final pendingTransport = _inFlightCreatedTransport;
      _inFlightCreatedTransport = null;
      if (pendingTransport != null) {
        unawaited(pendingTransport.dispose().catchError((Object _) {}));
      }
      _connecting = false;
      _syncingNow = false;
      _refreshingNearby = false;
      _loadingLocalLan = false;
      _lanError = null;
      _hydrateLanHints();
      _bumpLocalLanRevision();
      unawaited(_refreshLocalLanAddress(fromLifecycleBuild: true));
    } else if (lanHintChanged) {
      unawaited(_refreshLocalLanAddress(fromLifecycleBuild: true));
    }
  }

  @override
  void dispose() {
    _opSeq++;
    _localLanQuerySeq++;
    _nearbyRefreshSeq++;
    _activeLanQrDialogRevision = null;
    final pendingTransport = _inFlightCreatedTransport;
    _inFlightCreatedTransport = null;
    if (pendingTransport != null) {
      unawaited(pendingTransport.dispose().catchError((Object _) {}));
    }
    widget.store.removeListener(_onStoreChanged);
    widget.store.transferQueueListenable.removeListener(
      _onTransferQueueOrConnChanged,
    );
    widget.store.connectionStateListenable.removeListener(
      _onTransferQueueOrConnChanged,
    );
    super.dispose();
  }

  void _mergeAndRememberTransportMeta(Map<String, dynamic> patch) {
    final merged = Map<String, dynamic>.from(widget.store.savedTransportMeta);
    for (final entry in patch.entries) {
      merged[entry.key] = entry.value;
    }
    widget.store.rememberTransportMeta(merged);
  }

  void _cancelActiveOperation() {
    if (!_connecting && !_syncingNow) return;
    final bool wasConnecting = _connecting;
    _opSeq++;
    final pendingTransport = _inFlightCreatedTransport;
    _inFlightCreatedTransport = null;
    if (pendingTransport != null) {
      unawaited(pendingTransport.dispose().catchError((Object _) {}));
    }
    if (wasConnecting && widget.store.activeTransport == null) {
      unawaited(
        widget.store
            .disconnectTransport(
              disposeTransport: false,
              preserveSavedTransportKind: true,
            )
            .catchError((Object _) {}),
      );
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    if (mounted) {
      setState(() {
        _connecting = false;
        _syncingNow = false;
      });
      _bumpLocalLanRevision();
      _maybeTriggerDeferredLanRefresh();
      GlassToast.show(
        context,
        wasConnecting ? '已取消当前连线尝试' : '已停止本次同步等待',
        theme: widget.theme,
        icon: Icons.cancel_outlined,
      );
    }
  }

  Future<void> _refreshLocalLanAddress({
    bool fromLifecycleBuild = false,
    bool allowAutoRestartIfDialogOpen = false,
  }) async {
    final CoupleSpaceStore reqStore = widget.store;
    final int reqSeq = ++_localLanQuerySeq;
    final String reqSpaceId = reqStore.space.spaceId.trim();
    if (!reqStore.isPaired ||
        reqStore.isOutboundSyncBlocked ||
        reqSpaceId.isEmpty) {
      if (mounted) {
        if (fromLifecycleBuild) {
          _loadingLocalLan = false;
          _invalidateLocalLanEndpoint(
            clearCachedValues: true,
            bumpRevision: false,
            bumpQuerySeq: false,
          );
        } else {
          setState(() {
            _loadingLocalLan = false;
            _invalidateLocalLanEndpoint(
              clearCachedValues: true,
              bumpRevision: false,
              bumpQuerySeq: false,
            );
          });
        }
        _bumpLocalLanRevision();
      }
      return;
    }

    if (mounted) {
      if (fromLifecycleBuild) {
        _loadingLocalLan = true;
        _invalidateLocalLanEndpoint(
          clearCachedValues: false,
          bumpRevision: false,
          bumpQuerySeq: false,
        );
      } else {
        setState(() {
          _loadingLocalLan = true;
          _invalidateLocalLanEndpoint(
            clearCachedValues: false,
            bumpRevision: false,
            bumpQuerySeq: false,
          );
        });
      }
      _bumpLocalLanRevision();
    }

    try {
      final info = await reqStore.queryLocalLanDiagnostics();
      if (!mounted ||
          !identical(reqStore, widget.store) ||
          reqSeq != _localLanQuerySeq ||
          reqSpaceId != widget.store.space.spaceId.trim() ||
          !widget.store.isPaired ||
          widget.store.isOutboundSyncBlocked) {
        return;
      }

      final active = widget.store.activeTransport;
      final bool activeIsLanCompatible =
          active == null || active.kind == SyncTransportKind.lan;
      final freshValidIps = <String>[
        for (final ip in info.allLanIps)
          if (LanAddressGuard.isAllowedLanAddress(ip)) ip,
      ];
      String resolvedHost = info.host.trim();
      if (resolvedHost.isEmpty && freshValidIps.isNotEmpty) {
        resolvedHost = freshValidIps.first;
      }
      int resolvedPort = info.port;
      bool running = info.serverRunning;
      // P1-1 严守新鲜度红线：当最新查询无可用局域网 IP 或 serverRunning == false 时，
      // 严禁回退读取旧缓存 active.boundHost / widget.localLanHostHint 复活切网前旧二维码！
      if (running &&
          resolvedHost.isNotEmpty &&
          resolvedPort <= 0 &&
          active is LanRealtimeTransport &&
          active.boundPort >= 1024) {
        resolvedPort = active.boundPort;
      } else if (!activeIsLanCompatible) {
        running = false;
      }

      final bool hasValidEndpoint =
          activeIsLanCompatible &&
          running &&
          resolvedHost.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(resolvedHost) &&
          resolvedPort >= 1024 &&
          resolvedPort <= 65535;

      if (!hasValidEndpoint) {
        // 若弹窗打开且刚恢复可用局域网 IP 但监听未运行，自动拉起一次本地监听再确认出码
        if (allowAutoRestartIfDialogOpen &&
            _lanQrDialogOpen &&
            !_isChannelBusy &&
            !_refreshingNearby &&
            activeIsLanCompatible &&
            !running &&
            freshValidIps.isNotEmpty) {
          unawaited(_handleRefreshNearby());
          return;
        }
        setState(() {
          _loadingLocalLan = false;
          _invalidateLocalLanEndpoint(
            clearCachedValues: true,
            bumpRevision: false,
            bumpQuerySeq: false,
          );
          _localLanQueryError = '暂未获取到可用局域网地址，请确认已连 Wi-Fi/热点后重试';
        });
        _bumpLocalLanRevision();
        return;
      }

      final candidateIps = List<String>.of(freshValidIps);
      if (!candidateIps.contains(resolvedHost)) {
        candidateIps.insert(0, resolvedHost);
      }
      setState(() {
        _localLanHost = resolvedHost;
        _localLanPort = resolvedPort;
        _localLanServerRunning = true;
        _localLanCandidateIps = List<String>.unmodifiable(candidateIps);
        _localLanEndpointSpaceId = reqSpaceId;
        _localLanEndpointConfirmed = true;
        _localLanQueryError = null;
        _loadingLocalLan = false;
      });
      _bumpLocalLanRevision();
    } catch (_) {
      if (!mounted ||
          !identical(reqStore, widget.store) ||
          reqSeq != _localLanQuerySeq ||
          reqSpaceId != widget.store.space.spaceId.trim()) {
        return;
      }
      setState(() {
        _loadingLocalLan = false;
        _invalidateLocalLanEndpoint(
          clearCachedValues: true,
          bumpRevision: false,
          bumpQuerySeq: false,
        );
        _localLanQueryError = '暂未获取到可用局域网地址，请确认已连 Wi-Fi/热点后重试';
      });
      _bumpLocalLanRevision();
    } finally {
      if (mounted &&
          identical(reqStore, widget.store) &&
          reqSeq == _localLanQuerySeq &&
          _loadingLocalLan) {
        setState(() => _loadingLocalLan = false);
        _bumpLocalLanRevision();
      }
    }
  }

  bool get _hasLiveLocalLanEndpoint {
    if (!widget.store.isPaired || widget.store.isOutboundSyncBlocked) {
      return false;
    }
    final String currentSpaceId = widget.store.space.spaceId.trim();
    if (!_localLanEndpointConfirmed ||
        currentSpaceId.isEmpty ||
        _localLanEndpointSpaceId != currentSpaceId) {
      return false;
    }
    final bool hasLocalHost =
        _localLanHost.isNotEmpty &&
        LanAddressGuard.isAllowedLanAddress(_localLanHost);
    final activeTransport = widget.store.activeTransport;
    final bool liveLanServerActive =
        activeTransport == null || activeTransport.kind == SyncTransportKind.lan;
    return hasLocalHost &&
        _localLanPort >= 1024 &&
        _localLanPort <= 65535 &&
        _localLanServerRunning &&
        liveLanServerActive;
  }

  String get _localLanQrData {
    if (!_hasLiveLocalLanEndpoint) return '';
    final List<String> extraLocalHosts = _localLanCandidateIps
        .where((ip) => ip != _localLanHost)
        .take(3)
        .toList(growable: false);
    if (extraLocalHosts.isNotEmpty) {
      return 'lan://$_localLanHost:$_localLanPort/$_localLanEndpointSpaceId?hs=${extraLocalHosts.join(",")}';
    }
    return 'lan://$_localLanHost:$_localLanPort/$_localLanEndpointSpaceId';
  }

  Future<void> _handleRefreshNearby({bool showToast = false}) async {
    if (_refreshingNearby || _isChannelBusy) return;
    if (!widget.store.isPaired) return;
    if (widget.store.isOutboundSyncBlocked) {
      GlassToast.show(
        context,
        widget.store.isCurrentDeviceRevoked
            ? '此设备的授权已被移除，无法开启局域网连线，本地照片与回忆均安全保留'
            : '设备授权状态尚未确认，已暂停局域网连线外发，本地照片与回忆均安全保留',
        theme: widget.theme,
        icon: Icons.block_rounded,
      );
      return;
    }
    final CoupleSpaceStore reqStore = widget.store;
    final int reqNearbySeq = ++_nearbyRefreshSeq;
    final String startSpaceId = reqStore.space.spaceId.trim();
    setState(() {
      _refreshingNearby = true;
      _lanError = null;
      _invalidateLocalLanEndpoint(
        clearCachedValues: false,
        bumpRevision: false,
      );
    });
    _bumpLocalLanRevision();
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      final bool lanReady = await reqStore
          .ensureLanListeningOrRescan()
          .timeout(_lanOpTimeout)
          .catchError((Object _) => false);
      if (!mounted ||
          !identical(reqStore, widget.store) ||
          reqNearbySeq != _nearbyRefreshSeq ||
          widget.store.space.spaceId.trim() != startSpaceId) {
        return;
      }
      if (!widget.store.isPaired || widget.store.isOutboundSyncBlocked) {
        setState(() {
          _invalidateLocalLanEndpoint(
            clearCachedValues: true,
            bumpRevision: false,
          );
        });
        _bumpLocalLanRevision();
        return;
      }
      if (!lanReady &&
          widget.store.activeTransport != null &&
          widget.store.activeTransport!.kind != SyncTransportKind.lan) {
        setState(() {
          _invalidateLocalLanEndpoint(
            clearCachedValues: true,
            bumpRevision: false,
          );
          _localLanQueryError = '暂未获取到可用局域网地址，请确认已连 Wi-Fi/热点后重试';
        });
        _bumpLocalLanRevision();
        return;
      }
      await _refreshLocalLanAddress();
      if (!mounted ||
          !identical(reqStore, widget.store) ||
          reqNearbySeq != _nearbyRefreshSeq) {
        return;
      }
      if (showToast) {
        GlassToast.show(
          context,
          widget.store.discoveredPeers.isNotEmpty
              ? '已找到附近伴侣设备，点击「一键连线」即可同步'
              : '已刷新附近网络，请确认两台设备连在同一 Wi-Fi 或热点下',
          theme: widget.theme,
          icon: Icons.wifi_find_rounded,
        );
      }
    } finally {
      if (mounted &&
          identical(reqStore, widget.store) &&
          reqNearbySeq == _nearbyRefreshSeq) {
        setState(() => _refreshingNearby = false);
        _bumpLocalLanRevision();
      }
    }
  }

  Future<void> _handleShowMyLanQrDialog() async {
    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '请先完成伴侣配对，再来出示你的连线二维码',
        theme: widget.theme,
        icon: Icons.favorite_border_rounded,
      );
      return;
    }
    if (widget.store.isOutboundSyncBlocked) {
      GlassToast.show(
        context,
        widget.store.isCurrentDeviceRevoked
            ? '此设备授权已被移除，无法出示局域网连线码，本地回忆已安全保留'
            : '设备授权状态尚未确认，暂无法出示局域网连线码，本地回忆已安全保留',
        theme: widget.theme,
        icon: Icons.block_rounded,
      );
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    final active = widget.store.activeTransport;
    final bool needsStartLanFallback =
        (active != null && active.kind != SyncTransportKind.lan) ||
        !_localLanServerRunning;
    // 打开弹窗瞬间立刻作废旧端点确认态并递增代次，彻底拦截任何在途旧网段查询复活过期二维码
    _lanQrDialogOpen = true;
    setState(() {
      _invalidateLocalLanEndpoint(
        clearCachedValues: false,
        bumpRevision: false,
      );
    });
    _bumpLocalLanRevision();

    if (!_isChannelBusy) {
      _pendingLanRefreshAfterBusy = false;
      if (needsStartLanFallback) {
        unawaited(_handleRefreshNearby());
      } else {
        unawaited(_refreshLocalLanAddress());
      }
    } else {
      // 若此时正在同步/连线，先标记待补拉：待忙碌态结束后自动补拉最新端点并点亮弹窗
      _pendingLanRefreshAfterBusy = true;
    }
    try {
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) => _MyLanQrDialog(
          theme: widget.theme,
          resolveShortCode: () => _hasLiveLocalLanEndpoint
              ? pairedLanShortCode(_localLanEndpointSpaceId, widget.store.myDeviceId, _localLanPort)
              : '',
          onAttachRevisionNotifier: (notifier) {
            if (mounted) {
              _activeLanQrDialogRevision = notifier;
            }
          },
          onDetachRevisionNotifier: (notifier) {
            if (identical(_activeLanQrDialogRevision, notifier)) {
              _activeLanQrDialogRevision = null;
            }
          },
          resolveQrSnapshot: () {
            if (!mounted) {
              return (
                qrData: '',
                isRefreshing: false,
                statusText: '暂未获取到可用局域网地址，请确认已连 Wi-Fi/热点后重试',
              );
            }
            final bool isPaired = widget.store.isPaired;
            final bool isRevoked = widget.store.isCurrentDeviceRevoked;
            final bool isBlocked = widget.store.isOutboundSyncBlocked;
            if (isRevoked) {
              return (
                qrData: '',
                isRefreshing: false,
                statusText: '此设备授权已被移除，无法出示局域网连线码',
              );
            }
            if (isBlocked) {
              return (
                qrData: '',
                isRefreshing: false,
                statusText: '设备授权状态尚未确认，暂无法出示连线码',
              );
            }
            if (!isPaired) {
              return (
                qrData: '',
                isRefreshing: false,
                statusText: '当前空间已解除配对，无法出示连线码',
              );
            }
            final String qrData = _localLanQrData;
            final bool isRefreshing =
                _refreshingNearby || _loadingLocalLan || _isChannelBusy;
            final String statusText = isRefreshing
                ? '正在生成连线码…'
                : (_localLanQueryError ?? '暂未获取到可用局域网地址，请确认已连 Wi-Fi/热点后重试');
            return (
              qrData: qrData,
              isRefreshing: isRefreshing,
              statusText: statusText,
            );
          },
          onRefresh: () async {
            if (!mounted) return;
            setState(() {
              _invalidateLocalLanEndpoint(
                clearCachedValues: false,
                bumpRevision: false,
              );
            });
            _bumpLocalLanRevision();
            await _handleRefreshNearby();
          },
        ),
      );
    } finally {
      _lanQrDialogOpen = false;
      _pendingLanRefreshAfterBusy = false;
    }
  }

  ({
    String host,
    int port,
    List<String> candidateHosts,
    bool blockedByExclusiveLock,
    String? blockedReason,
  })?
  _parseLanQrPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final String currentSpaceId = widget.store.space.spaceId.trim();
    final bool isPaired = widget.store.isPaired;

    // 1. 标准 lan://host:port/<spaceId>[?hs=ip1,ip2] 格式（强验私网白名单与 spaceId 排他锁）
    if (trimmed.toLowerCase().startsWith('lan://')) {
      final uri = Uri.tryParse(trimmed);
      final String host = uri?.host.trim() ?? '';
      if (uri != null &&
          host.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(host) &&
          uri.hasPort &&
          uri.port >= 1024 &&
          uri.port <= 65535) {
        final qrSpaceId = uri.pathSegments.isNotEmpty
            ? uri.pathSegments.first.trim()
            : '';
        if (isPaired) {
          if (qrSpaceId.isEmpty) {
            return (
              host: '',
              port: 0,
              candidateHosts: const <String>[],
              blockedByExclusiveLock: true,
              blockedReason: '这个连线码缺少当前空间标识，为保护隐私已拦截连接',
            );
          }
          if (currentSpaceId.isNotEmpty && qrSpaceId != currentSpaceId) {
            return (
              host: '',
              port: 0,
              candidateHosts: const <String>[],
              blockedByExclusiveLock: true,
              blockedReason: '这个连线码属于其他双人空间，已自动拦截保护当前绑定',
            );
          }
        }
        final candidates = <String>[host];
        final rawHs = uri.queryParameters['hs']?.trim() ?? '';
        if (rawHs.isNotEmpty) {
          for (final item in rawHs.split(',')) {
            final ip = item.trim();
            if (ip.isNotEmpty &&
                !candidates.contains(ip) &&
                LanAddressGuard.isAllowedLanAddress(ip)) {
              candidates.add(ip);
            }
          }
        }
        return (
          host: host,
          port: uri.port,
          candidateHosts: List<String>.unmodifiable(candidates),
          blockedByExclusiveLock: false,
          blockedReason: null,
        );
      }
      return null;
    }

    // 2. 火漆配对码 / 同账号设备码 / 回执码：先验 spaceId 与排他锁，且强验私网 IP 白名单
    final invite = WaxPairingInvite.tryParseQrOrJson(trimmed);
    if (invite != null) {
      if (isPaired && invite.spaceId.trim() != currentSpaceId) {
        return (
          host: '',
          port: 0,
          candidateHosts: const <String>[],
          blockedByExclusiveLock: true,
          blockedReason: '当前已处于双人绑定中，无法扫描加入其他空间的配对邀请码',
        );
      }
      final allHosts = invite.allCandidateHosts;
      if (invite.hasLanEndpoint && isPaired && allHosts.isNotEmpty) {
        return (
          host: allHosts.first,
          port: invite.lanPort,
          candidateHosts: allHosts,
          blockedByExclusiveLock: false,
          blockedReason: null,
        );
      }
      return null;
    }

    final devAuth = SameAccountDeviceAuthPayload.tryParseQr(trimmed);
    if (devAuth != null) {
      if (isPaired && devAuth.spaceId.trim() != currentSpaceId) {
        return (
          host: '',
          port: 0,
          candidateHosts: const <String>[],
          blockedByExclusiveLock: true,
          blockedReason: '当前已处于双人绑定中，无法导入其他空间的设备授权码',
        );
      }
      final String host = devAuth.lanHost.trim();
      if (host.isNotEmpty &&
          devAuth.lanPort >= 1024 &&
          devAuth.lanPort <= 65535 &&
          isPaired &&
          LanAddressGuard.isAllowedLanAddress(host)) {
        return (
          host: host,
          port: devAuth.lanPort,
          candidateHosts: <String>[host],
          blockedByExclusiveLock: false,
          blockedReason: null,
        );
      }
      return null;
    }

    final receipt = PartnerPairingReceipt.tryParseQrOrJson(trimmed);
    if (receipt != null) {
      if (isPaired && receipt.spaceId.trim() != currentSpaceId) {
        return (
          host: '',
          port: 0,
          candidateHosts: const <String>[],
          blockedByExclusiveLock: true,
          blockedReason: '该回执码不属于当前绑定的双人空间，已拒绝连接',
        );
      }
      final allHosts = receipt.allCandidateHosts;
      if (allHosts.isNotEmpty &&
          receipt.lanPort >= 1024 &&
          receipt.lanPort <= 65535 &&
          isPaired) {
        return (
          host: allHosts.first,
          port: receipt.lanPort,
          candidateHosts: allHosts,
          blockedByExclusiveLock: false,
          blockedReason: null,
        );
      }
      return null;
    }

    // 3. 兼容直接 host:port 格式（已配对态缺少 spaceId 校验，严禁覆盖当前伴侣通道）
    final colonIdx = trimmed.lastIndexOf(':');
    if (colonIdx > 0 && colonIdx < trimmed.length - 1) {
      final candidateHost = trimmed.substring(0, colonIdx).trim();
      final candidatePort = int.tryParse(trimmed.substring(colonIdx + 1).trim());
      if (candidatePort != null &&
          candidatePort >= 1024 &&
          candidatePort <= 65535 &&
          LanAddressGuard.isAllowedLanAddress(candidateHost)) {
        if (isPaired) {
          return (
            host: '',
            port: 0,
            candidateHosts: const <String>[],
            blockedByExclusiveLock: true,
            blockedReason: '为保护隐私，请扫描伴侣的「我的连线码」完成连接',
          );
        }
        return (
          host: candidateHost,
          port: candidatePort,
          candidateHosts: <String>[candidateHost],
          blockedByExclusiveLock: false,
          blockedReason: null,
        );
      }
    }
    return null;
  }

  Future<void> _handleScanPartnerLanQr() async {
    if (_scanningLanQr || _isChannelBusy) return;
    if (!widget.store.isPaired) {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      GlassToast.show(
        context,
        '请先完成伴侣配对，再使用扫码连线同步',
        theme: widget.theme,
        icon: Icons.favorite_border_rounded,
      );
      return;
    }
    if (widget.store.isOutboundSyncBlocked) {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      GlassToast.show(
        context,
        widget.store.isCurrentDeviceRevoked
            ? '此设备授权已被移除，无法扫码连线或继续同步，本地回忆已安全保留'
            : '设备授权状态尚未确认，暂无法扫码连线或继续同步，本地回忆已安全保留',
        theme: widget.theme,
        icon: Icons.block_rounded,
      );
      return;
    }
    setState(() => _scanningLanQr = true);
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    String? scanned;
    try {
      scanned = await openQrScannerPage(
        context,
        theme: widget.theme,
        title: '扫描伴侣连线码',
        hint: '请对准伴侣页面「出示我的连线码」中的二维码',
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '打开相机扫码失败，请检查相机权限后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _scanningLanQr = false);
    }
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    if (RegExp(r'^\d{6}$').hasMatch(scanned.trim())) {
      await _connectWithShortCode(scanned.trim());
      return;
    }
    final parsed = _parseLanQrPayload(scanned);
    if (parsed == null) {
      setState(
        () => _lanError = '没有识别到有效的伴侣连线码，请确认双方在同一个 Wi-Fi 或热点下再扫一次',
      );
      GlassToast.show(
        context,
        '没有识别到有效的伴侣连线码，请重试',
        theme: widget.theme,
        icon: Icons.qr_code_scanner_rounded,
      );
      return;
    }
    if (parsed.blockedByExclusiveLock) {
      setState(() => _lanError = parsed.blockedReason);
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        onManageCurrentBinding: widget.onOpenPairingHub,
        onResetOrphanLock: () async {
          await widget.store.forceResetOrphanBindingLock();
        },
      );
      return;
    }
    setState(() => _lanError = null);
    await _handleLanConnect(
      hostOverride: parsed.host,
      portOverride: parsed.port,
      candidateHosts: parsed.candidateHosts,
    );
  }

  Future<void> _promptLanShortCode() async {
    String draft = '';
    final code = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('输入伴侣连线短码'),
        content: TextField(
          key: const Key('sync_lan_short_code_field'),
          autofocus: true,
          maxLength: 6,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          onChanged: (text) => draft = text,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, draft), child: const Text('连线')),
        ],
      ),
    );
    if (mounted && code != null) await _connectWithShortCode(code);
  }

  Future<void> _connectWithShortCode(String code) async {
    final store = widget.store;
    if (!store.isPaired || store.isOutboundSyncBlocked || _isChannelBusy) return;
    final spaceId = store.space.spaceId;
    SyncPeerPresence? resolve() => resolvePairedLanShortCode(
      code: code, spaceId: spaceId, localDeviceId: store.myDeviceId, peers: store.discoveredPeers,
    );
    var peer = resolve();
    if (peer == null && RegExp(r'^\d{6}$').hasMatch(code)) {
      await _handleRefreshNearby();
      if (!mounted || !identical(store, widget.store) || store.space.spaceId != spaceId) return;
      peer = resolve();
    }
    if (peer == null) {
      GlassToast.show(context, '未找到这个短码对应的设备，请确认同一 Wi-Fi 并打开 TA 的连线码',
        theme: widget.theme, icon: Icons.wifi_find_rounded);
      return;
    }
    await _handleLanConnect(hostOverride: peer.host!, portOverride: peer.port!, candidateHosts: peer.resolvedCandidateHosts);
  }

  Future<void> _handleLanConnect({
    required String hostOverride,
    required int portOverride,
    List<String>? candidateHosts,
  }) async {
    if (_isChannelBusy) return;
    final host = hostOverride.trim();
    final port = portOverride;

    if (!LanAddressGuard.isAllowedLanAddress(host) ||
        port < 1024 ||
        port > 65535) {
      setState(
        () => _lanError = '连线信息无效，请确认两台设备连在同一个 Wi-Fi 或个人热点下再试',
      );
      GlassToast.show(
        context,
        '请确认两台设备连在同一个 Wi-Fi 或热点下重试',
        theme: widget.theme,
        icon: Icons.wifi_off_rounded,
      );
      return;
    }
    setState(() => _lanError = null);

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '请先完成伴侣配对，再连线同步照片',
        theme: widget.theme,
        icon: Icons.favorite_border_rounded,
      );
      return;
    }
    if (widget.store.isOutboundSyncBlocked) {
      GlassToast.show(
        context,
        widget.store.isCurrentDeviceRevoked
            ? '此设备授权已被移除，已拒绝局域网连线与同步，本地回忆完整保留'
            : '设备授权状态尚未确认，已暂停局域网连线与同步，本地回忆完整保留',
        theme: widget.theme,
        icon: Icons.block_rounded,
      );
      return;
    }

    final hostsToTry = <String>[host];
    if (candidateHosts != null) {
      for (final raw in candidateHosts) {
        final ip = raw.trim();
        if (ip.isNotEmpty &&
            !hostsToTry.contains(ip) &&
            LanAddressGuard.isAllowedLanAddress(ip)) {
          hostsToTry.add(ip);
        }
      }
    }
    _lastAttemptHost = hostsToTry.first;
    _lastAttemptPort = port;
    _lastAttemptCandidates = List<String>.unmodifiable(hostsToTry);

    final int seq = ++_opSeq;
    setState(() => _connecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    LanRealtimeTransport? createdTransport;
    try {
      bool ok = false;
      String matchedHost = host;
      if (widget.onConnectLanWithCandidates != null) {
        final res = await widget
            .onConnectLanWithCandidates!(hostsToTry.first, port, hostsToTry)
            .timeout(_lanOpTimeout);
        if (res) {
          ok = true;
          matchedHost = hostsToTry.first;
        }
      } else if (widget.onConnectLan != null) {
        for (final candidate in hostsToTry) {
          if (!mounted || seq != _opSeq) return;
          final res = await widget.onConnectLan!(
            candidate,
            port,
          ).timeout(_lanOpTimeout);
          if (res) {
            ok = true;
            matchedHost = candidate;
            if (widget.store.hasLiveConnectedPeer) break;
          }
        }
      } else {
        final active = widget.store.activeTransport;
        LanRealtimeTransport targetTransport;
        if (active is LanRealtimeTransport) {
          targetTransport = active;
        } else {
          await widget.store
              .disconnectTransport(
                disposeTransport: true,
                preserveSavedTransportKind: true,
              )
              .timeout(_lanOpTimeout);
          if (!mounted || seq != _opSeq) return;
          createdTransport = LanRealtimeTransport.live();
          _inFlightCreatedTransport = createdTransport;
          targetTransport = createdTransport;
        }
        final res = await widget.store
            .connectTransport(
              targetTransport,
              configOverride: SyncTransportConfig(
                spaceId: widget.store.space.spaceId,
                memberId: widget.store.myMemberId,
                deviceId: widget.store.myDeviceId,
                lanHost: hostsToTry.first,
                lanPort: port,
                lanCandidateHosts: hostsToTry,
                bandwidthPolicy: widget.store.space.bandwidthPolicy,
              ),
            )
            .timeout(_lanOpTimeout);
        if (res) {
          ok = true;
          matchedHost = hostsToTry.first;
        }
        if (createdTransport != null) {
          if (identical(_inFlightCreatedTransport, createdTransport)) {
            _inFlightCreatedTransport = null;
          }
          if (!ok || seq != _opSeq) {
            unawaited(createdTransport.dispose().catchError((Object _) {}));
          }
        }
      }
      if (!mounted || seq != _opSeq) return;

      // 只有真实连上对端（hasLiveConnectedPeer == true）才报连线成功并触发首次回填
      final bool liveConnected = ok && widget.store.hasLiveConnectedPeer;
      final String? diagnostic = widget.store.lastTransportDiagnosticMessage;
      unawaited(_refreshLocalLanAddress());
      if (liveConnected) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': matchedHost,
          'lanPort': port,
          if (hostsToTry.isNotEmpty) 'lanCandidateHosts': hostsToTry,
        });
        setState(() => _lanError = null);
        if (widget.coupleLibraryBridge != null) {
          unawaited(
            widget.coupleLibraryBridge!
                .triggerInitialBackfillIfNeeded()
                .catchError((Object _) {}),
          );
        } else {
          widget.store.onRequestBackfill?.call();
        }
        GlassToast.show(
          context,
          '已连上伴侣，正在自动同步相册',
          theme: widget.theme,
          icon: Icons.wifi_tethering_rounded,
        );
      } else if (ok) {
        final msg = _humanizeDiagnosticMessage(
          diagnostic,
          fallback: '暂时还没连上对方，请确认两台设备在同一个 Wi-Fi 或个人热点下再试',
        );
        setState(() => _lanError = msg);
        GlassToast.show(
          context,
          msg,
          theme: widget.theme,
          icon: Icons.wifi_find_rounded,
        );
      } else {
        final msg = _humanizeDiagnosticMessage(
          diagnostic,
          fallback: '暂未连上伴侣设备，请确认双方在同一个 Wi-Fi 或个人热点下并检查手机时间是否准确',
        );
        setState(() => _lanError = msg);
        GlassToast.show(
          context,
          msg,
          theme: widget.theme,
          icon: Icons.wifi_off_rounded,
        );
      }
    } on TimeoutException {
      if (createdTransport != null) {
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted || seq != _opSeq) return;
      const timeoutMsg = '连线等待超时，请确认双方连在同一 Wi-Fi 或个人热点后重试';
      setState(() => _lanError = timeoutMsg);
      GlassToast.show(
        context,
        timeoutMsg,
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
    } catch (_) {
      if (createdTransport != null) {
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted || seq != _opSeq) return;
      final errMsg = _humanizeDiagnosticMessage(
        widget.store.lastTransportDiagnosticMessage,
        fallback: '连线时遇到一点小问题，请确认双方在同一 Wi-Fi 或热点后重试',
      );
      setState(() => _lanError = errMsg);
      GlassToast.show(
        context,
        errMsg,
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) {
        setState(() => _connecting = false);
        _bumpLocalLanRevision();
        _maybeTriggerDeferredLanRefresh();
      }
    }
  }

  Future<void> _handleInlineRetry() async {
    if (_isChannelBusy) return;
    if (_lastAttemptHost != null &&
        _lastAttemptHost!.isNotEmpty &&
        _lastAttemptPort >= 1024) {
      await _handleLanConnect(
        hostOverride: _lastAttemptHost!,
        portOverride: _lastAttemptPort,
        candidateHosts: _lastAttemptCandidates,
      );
      return;
    }
    await _handleSyncNow();
  }

  Future<void> _handleConfirmUnverifiedUnbind() async {
    if (_confirmingUnverifiedUnbind || _isChannelBusy) return;
    setState(() => _confirmingUnverifiedUnbind = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      final bool unbound = await widget.store.confirmPendingUnverifiedUnbind();
      if (unbound && mounted) {
        _localLanQuerySeq++;
        setState(() {
          _loadingLocalLan = false;
          _invalidateLocalLanEndpoint(
            clearCachedValues: true,
            bumpRevision: false,
          );
          _lanError = null;
          _lastAttemptHost = null;
          _lastAttemptPort = 0;
          _lastAttemptCandidates = const <String>[];
        });
        _bumpLocalLanRevision();
      }
      await _refreshLocalLanAddress();
      if (!mounted) return;
      GlassToast.show(
        context,
        unbound ? '已确认对方解绑并断开连接，你的全部回忆已完整保留' : '当前没有待确认的解绑提醒',
        theme: widget.theme,
        icon: unbound ? Icons.favorite_border_rounded : Icons.info_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '处理解绑确认时出现异常，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _confirmingUnverifiedUnbind = false);
    }
  }

  String _humanizeDiagnosticMessage(String? raw, {required String fallback}) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return fallback;
    final upper = trimmed.toUpperCase();
    if (upper.contains('CLOCK_SKEW') ||
        trimmed.contains('时钟') ||
        trimmed.contains('时间偏差') ||
        trimmed.contains('系统时间')) {
      return '两台设备的系统时间相差较大，请开启系统「自动设置时间」后再重试连线';
    }
    if (upper.contains('REVOKED') ||
        upper.contains('403') ||
        trimmed.contains('撤权')) {
      return '当前设备的同步授权已被移除，本地照片与回忆均完整保留';
    }
    if (upper.contains('401') ||
        upper.contains('UNAUTHORIZED') ||
        upper.contains('TOKEN') ||
        upper.contains('BEARER')) {
      return '连接授权校验未通过，请确认双方已配对并处于同一网络后重试';
    }
    if (upper.contains('HANDSHAKE') || trimmed.contains('握手')) {
      return '正在重新确认安全连接，请保持两台设备网络畅通';
    }
    if (upper.contains('ENDPOINT') || upper.contains('HLC')) {
      return '连接地址或时间校验需要刷新，请检查网络后重新连接';
    }
    if (upper.contains('TIMEOUT') || trimmed.contains('超时')) {
      return '连线等待超时，请确认双方连在同一个 Wi-Fi 或个人热点下再试';
    }
    if (upper.contains('UNREACHABLE') ||
        upper.contains('REFUSED') ||
        upper.contains('SOCKET')) {
      return '暂时连不上对方设备，请确认两台手机在同一个 Wi-Fi 或热点下并都打开了应用';
    }
    // 去掉方括号技术错误码后缀，保留清晰中文说明
    final cleaned = trimmed
        .replaceAll(RegExp(r'\s*[\[(][A-Z0-9_:-]{3,}[\])]'), '')
        .trim();
    return cleaned.isEmpty ? fallback : cleaned;
  }

  String _friendlySkippedReason(String? reason) {
    return switch (reason) {
      'solo_offline_zero_network' => '当前尚未配对伴侣，照片仅保存在本机',
      'no_transport_attached' => '连上同一 Wi-Fi 或个人热点后就会自动同步',
      'partner_unbound' => '对方已解除双人绑定',
      'unverified_unbind_signal' => '对方可能已解除配对，同步已暂停',
      'sync_in_progress' => '正在同步中，请稍候',
      _ => '暂未连上伴侣设备，连上同一 Wi-Fi 后会自动同步',
    };
  }

  Future<void> _handleRevokedLocalExit() async {
    if (_isChannelBusy) return;
    setState(() => _syncingNow = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      await widget.store.exitRevokedDeviceLocally();
      if (!mounted) return;
      GlassToast.show(
        context,
        '已清除失效授权并切回本机保存，你的全部照片与回忆完整保留',
        theme: widget.theme,
        icon: Icons.check_circle_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '清除授权状态时出现波动，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _syncingNow = false);
        _maybeTriggerDeferredLanRefresh();
      }
    }
  }

  Future<void> _handleSyncNow() async {
    if (_isChannelBusy) return;
    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '当前仅保存在本机，连线伴侣后照片与回忆会自动同步',
        theme: widget.theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    if (widget.store.isOutboundSyncBlocked) {
      GlassToast.show(
        context,
        widget.store.isCurrentDeviceRevoked
            ? '此设备的授权已被移除，无法继续同步，本地照片与回忆均安全保留'
            : '设备授权状态尚未确认，已暂停同步外发，本地照片与回忆均安全保留',
        theme: widget.theme,
        icon: Icons.block_rounded,
      );
      return;
    }
    final int seq = ++_opSeq;
    const Duration timeout = _lanOpTimeout;
    setState(() {
      _syncingNow = true;
      _lanError = null;
    });
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      if (!widget.store.hasLiveConnectedPeer) {
        final listening = await widget.store
            .ensureLanListeningOrRescan()
            .timeout(timeout);
        if (!mounted || seq != _opSeq) return;
        if (!listening) {
          final msg = _humanizeDiagnosticMessage(
            widget.store.lastTransportDiagnosticMessage,
            fallback: '暂未开启附近连线，请确认已连上 Wi-Fi 或个人热点后重试',
          );
          setState(() => _lanError = msg);
          GlassToast.show(
            context,
            msg,
            theme: widget.theme,
            icon: Icons.wifi_off_rounded,
          );
          return;
        }
        unawaited(_refreshLocalLanAddress());
      }
      if (widget.coupleLibraryBridge != null) {
        await widget.coupleLibraryBridge!
            .triggerInitialBackfillIfNeeded()
            .timeout(timeout);
      } else {
        widget.store.onRequestBackfill?.call();
      }
      if (!mounted || seq != _opSeq) return;
      final summary = await widget.store.syncNow().timeout(timeout);
      if (!mounted || seq != _opSeq) return;
      final String text;
      final IconData icon;
      final int pendingOps = widget.store.pendingOfflineOpCount;
      if (summary.skippedReason == 'partner_unbound') {
        text = '对方已解除双人绑定，你的全部回忆已完整保留在本机';
        icon = Icons.favorite_border_rounded;
      } else if (summary.skippedReason == 'unverified_unbind_signal') {
        text = '对方可能已解除配对，同步已暂停，请先查看上方提示';
        icon = Icons.gpp_maybe_outlined;
      } else if (summary.errorMessage != null ||
          summary.blockedSecurityOpCount > 0 ||
          summary.skippedReason == 'sync_context_changed' ||
          summary.skippedReason == 'max_rounds_reached') {
        text = '本次同步暂未完成，请确认网络畅通后重试';
        icon = Icons.wifi_off_rounded;
      } else if (summary.completedWithoutErrors &&
          pendingOps == 0 &&
          widget.store.hasLiveConnectedPeer) {
        final int totalChanged =
            summary.pushedOpCount + summary.appliedRemoteOpCount;
        text = totalChanged > 0
            ? '同步完成，已更新 $totalChanged 项内容'
            : '已是最新状态，无需重复同步';
        icon = Icons.check_circle_outline_rounded;
      } else if (pendingOps > 0) {
        text = '还有 $pendingOps 项待同步，两台设备连上同一 Wi-Fi 后会自动传完';
        icon = Icons.wifi_find_rounded;
      } else {
        text = _friendlySkippedReason(summary.skippedReason);
        icon = Icons.wifi_find_rounded;
      }
      GlassToast.show(
        context,
        text,
        theme: widget.theme,
        icon: icon,
      );
    } on TimeoutException {
      if (!mounted || seq != _opSeq) return;
      GlassToast.show(
        context,
        '同步等待超时，待传内容已安全留在本机，网络畅通后会自动续传',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
    } catch (_) {
      if (!mounted || seq != _opSeq) return;
      GlassToast.show(
        context,
        '同步时遇到一点小波动，待传内容已安全留在本机，稍后再试即可',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) {
        setState(() => _syncingNow = false);
        _bumpLocalLanRevision();
        _maybeTriggerDeferredLanRefresh();
      }
    }
  }

  String _resolvePartnerDisplayName() {
    final CoupleMember? partner = widget.store.space.partner;
    final String myName = widget.store.space.me?.displayName.trim() ?? '我';
    final String rawPartnerName = partner?.displayName.trim() ?? '';
    if (rawPartnerName.isEmpty ||
        (rawPartnerName == '我' && (myName.isEmpty || myName == '我'))) {
      return 'Ta';
    }
    return rawPartnerName;
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);

    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        widget.store,
        GuestShowcaseLockController.instance,
      ]),
      builder: (context, _) {
        if (GuestShowcaseLockController.instance.locked) {
          return widget.embedded
              ? const SizedBox.shrink()
              : Scaffold(
                  backgroundColor: widget.theme.canvasBase,
                  body: const SizedBox.shrink(),
                );
        }
        final bodyContent = LayoutBuilder(
          builder: (context, constraints) {
            final bool isTwoPane = widget.embedded
                ? (spec.useLeftNavRail && constraints.maxWidth >= 860)
                : spec.useLeftNavRail;
            return isTwoPane
                ? _buildTabletTwoPane(spec)
                : _buildPhoneSingleColumn(spec);
          },
        );

        if (widget.embedded) {
          return Column(
            children: <Widget>[
              _buildEmbeddedActionHeader(),
              Expanded(child: bodyContent),
            ],
          );
        }

        final SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: widget.theme.statusBarIconBrightness,
          statusBarBrightness: widget.theme.isLight
              ? Brightness.light
              : Brightness.dark,
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: Scaffold(
            backgroundColor: widget.theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                SurfaceTextureLayer(theme: widget.theme),
                SafeArea(
                  child: Column(
                    children: <Widget>[
                      _buildTopBar(context, spec),
                      Expanded(child: bodyContent),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSyncNowPill({
    required double fontSize,
    double maxWidth = 148,
  }) {
    final bool isPaired = widget.store.isPaired;
    final bool isRevoked = widget.store.isCurrentDeviceRevoked;
    final bool isOutboundBlocked = widget.store.isOutboundSyncBlocked;
    final bool busy = _isChannelBusy;
    final bool canTap = !busy && !isOutboundBlocked;
    final String label = !isPaired
        ? '仅本机保存'
        : (isRevoked
              ? '授权已移除'
              : (isOutboundBlocked
                    ? '待确认授权'
                    : (_syncingNow
                          ? '同步中'
                          : (_connecting ? '连线中' : '立即同步'))));
    final bool activeStyle = isPaired && !isOutboundBlocked;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: 44, maxWidth: maxWidth),
      child: Semantics(
        button: true,
        enabled: canTap,
        label: !isPaired
            ? '当前仅保存在本机'
            : (isRevoked
                  ? '设备授权已移除'
                  : (isOutboundBlocked ? '设备授权待确认' : '立即同步')),
        child: SpringPressable(
          key: const Key('sync_center_sync_now_btn'),
          onTap: canTap ? _handleSyncNow : null,
          borderRadius: 999,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            decoration: BoxDecoration(
              color: activeStyle
                  ? widget.theme.controlActiveBg.withValues(
                      alpha: busy ? 0.55 : 1.0,
                    )
                  : widget.theme.surfaceSecondary,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  !isPaired
                      ? Icons.lock_outline_rounded
                      : (isRevoked ? Icons.block_rounded : Icons.sync_rounded),
                  size: 14.5,
                  color: activeStyle
                      ? widget.theme.controlActiveFg
                      : widget.theme.textSecondary,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: activeStyle
                          ? widget.theme.controlActiveFg
                          : widget.theme.textSecondary,
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmbeddedActionHeader() {
    final bool isPaired = widget.store.isPaired;
    final String summaryText;
    if (!isPaired) {
      summaryText = '当前仅保存在本机 · 隐私暗室永不上传';
    } else if (widget.store.isCurrentDeviceRevoked) {
      summaryText = '此设备的同步授权已被移除 · 本地回忆已安全保留';
    } else if (widget.store.isOutboundSyncBlocked) {
      summaryText = '正在等待确认设备授权 · 已暂停同步外发';
    } else {
      summaryText = '当前通道 · 局域网直连';
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 8),
      child: LayoutBuilder(
        builder: (hdrCtx, hdrConstraints) {
          final double textScale = MediaQuery.textScalerOf(hdrCtx).scale(1.0);
          final bool stackPill =
              hdrConstraints.maxWidth < 310.0 ||
              (hdrConstraints.maxWidth < 360.0 && textScale >= 1.35);
          if (stackPill) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  summaryText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: _buildSyncNowPill(
                    fontSize: 11.8,
                    maxWidth: double.infinity,
                  ),
                ),
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  summaryText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(flex: 0, child: _buildSyncNowPill(fontSize: 11.8)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, AppWindowSpec spec) {
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool stackActionBelow = spec.width <= 360.0 && textScale >= 1.35;
    final double topMaxW = spec.isPhoneLandscape
        ? math.min(720.0, spec.contentMaxWidth)
        : spec.contentMaxWidth;
    return AppResponsiveStage(
      spec: spec,
      maxWidth: topMaxW,
      topPadding: 10,
      bottomPadding: 8,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (Navigator.of(context).canPop()) ...<Widget>[
                GalleryBackButton(theme: widget.theme),
                const SizedBox(width: 8),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '同步与备份',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 21,
                      ),
                    ),
                    Text(
                      '自动保护回忆 · 隐私暗室永不上传',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              if (!stackActionBelow) ...<Widget>[
                const SizedBox(width: 8),
                Flexible(flex: 0, child: _buildSyncNowPill(fontSize: 12)),
              ],
            ],
          ),
          if (stackActionBelow) ...<Widget>[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: _buildSyncNowPill(
                fontSize: 12,
                maxWidth: double.infinity,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSimpleConnectionAndProgressCard() {
    final bool isPaired = widget.store.isPaired;
    final bool liveConnected = widget.store.hasLiveConnectedPeer;
    final int pendingOps = widget.store.pendingOfflineOpCount;
    final String partnerName = _resolvePartnerDisplayName();
    final bool reduceMotion = AppMotion.reduceMotionOf(context);

    Widget buildCard(CoupleSyncProgress? progress) {
      final bool isBackfilling = progress != null && progress.isSyncing;
      final bool isDeviceRevoked = widget.store.isCurrentDeviceRevoked;
      final bool isOutboundBlocked = widget.store.isOutboundSyncBlocked;
      final bool isAuthUnverified = !isDeviceRevoked && isOutboundBlocked;

      final String title;
      final String subtitle;
      final IconData statusIcon;
      final Color statusIconBg;
      final Color statusIconFg;

      if (!isPaired) {
        title = '尚未连线伴侣';
        subtitle = '当前仅保存在本机，连线伴侣后照片与回忆会自动同步';
        statusIcon = Icons.favorite_border_rounded;
        statusIconBg = widget.theme.surfaceSecondary;
        statusIconFg = widget.theme.textSecondary;
      } else if (isDeviceRevoked) {
        title = '此设备的同步授权已移除';
        subtitle = '这台设备的同步授权已被移除，已停止继续同步，本地照片与回忆均完整安全保留';
        statusIcon = Icons.block_rounded;
        statusIconBg = widget.theme.dangerColor.withValues(alpha: 0.14);
        statusIconFg = widget.theme.dangerColor;
      } else if (isAuthUnverified) {
        title = '等待确认设备授权';
        subtitle = '授权状态尚未确认，已暂停对外同步，你的本地照片与回忆均完整安全保留';
        statusIcon = Icons.gpp_maybe_outlined;
        statusIconBg = widget.theme.warmGoldInk.withValues(alpha: 0.14);
        statusIconFg = widget.theme.warmGoldInk;
      } else if (isBackfilling &&
          (liveConnected || (progress.totalCount > 0 && !isOutboundBlocked))) {
        title = '正在同步 ${progress.syncedCount} / ${progress.totalCount} 张照片';
        subtitle = progress.statusText.isNotEmpty
            ? progress.statusText
            : '照片与回忆正在同步中，保持当前网络畅通即可';
        statusIcon = Icons.sync_rounded;
        statusIconBg = widget.theme.successColor.withValues(alpha: 0.14);
        statusIconFg = widget.theme.successColor;
      } else if (liveConnected) {
        title = '已连上「$partnerName」';
        subtitle = pendingOps > 0
            ? '还有 $pendingOps 项待同步，稍候会自动完成'
            : '照片、红心与留言会自动同步';
        statusIcon = Icons.wifi_tethering_rounded;
        statusIconBg = widget.theme.successColor.withValues(alpha: 0.14);
        statusIconFg = widget.theme.successColor;
      } else {
        title = '等待自动连线';
        subtitle = pendingOps > 0
            ? '还有 $pendingOps 项待同步，两台设备连上同一个 Wi-Fi 或个人热点即会自动同步'
            : '两台设备连上同一个 Wi-Fi 或个人热点，打开即自动同步';
        statusIcon = Icons.wifi_find_rounded;
        statusIconBg = widget.theme.surfaceSecondary;
        statusIconFg = widget.theme.textSecondary;
      }

      final String? rawInlineDiag =
          isPaired && !isOutboundBlocked && !liveConnected
          ? (_lanError ??
                (widget.store.lastTransportDiagnosticMessage?.trim().isNotEmpty ==
                        true
                    ? _humanizeDiagnosticMessage(
                        widget.store.lastTransportDiagnosticMessage,
                        fallback: '',
                      )
                    : null))
          : null;
      final String? inlineErrorText =
          (rawInlineDiag != null && rawInlineDiag.trim().isNotEmpty)
          ? rawInlineDiag.trim()
          : null;

      return OpticalSurfaceCard(
        key: const Key('sync_simple_connection_card'),
        theme: widget.theme,
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: statusIconBg,
                  ),
                  child: Icon(
                    statusIcon,
                    size: 20,
                    color: statusIconFg,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        key: const Key('sync_simple_status_title'),
                        style: ThemeTypography.sectionHeadingStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        subtitle,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.textSecondary,
                          fontSize: 12.2,
                          height: 1.48,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (isDeviceRevoked) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                key: const Key('device_revoked_notice_banner'),
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: widget.theme.dangerColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: widget.theme.dangerColor.withValues(alpha: 0.36),
                    width: 0.65,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.block_rounded,
                        size: 16,
                        color: widget.theme.dangerColor,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '当前设备同步授权已被移除，已禁用局域网连线与同步，你的本地照片与回忆均完整保留。',
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.textPrimary.withValues(
                            alpha: 0.90,
                          ),
                          fontSize: 11.8,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (isBackfilling && progress.totalCount > 0) ...<Widget>[
              const SizedBox(height: 14),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: SizedBox(
                  height: 6,
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      ColoredBox(
                        color: widget.theme.cardBorderColor.withValues(
                          alpha: 0.45,
                        ),
                      ),
                      AnimatedFractionallySizedBox(
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 240),
                        curve: AppMotion.switchCurve,
                        alignment: Alignment.centerLeft,
                        widthFactor:
                            (progress.syncedCount / progress.totalCount)
                                .clamp(0.05, 1.0),
                        child: ColoredBox(color: widget.theme.successColor),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (inlineErrorText != null) ...<Widget>[
              const SizedBox(height: 12),
              _buildInlineErrorHint(inlineErrorText),
            ],
            if (isPaired && !isOutboundBlocked)
              ValueListenableBuilder<SyncTransferQueueSnapshot>(
                valueListenable: widget.store.transferQueueListenable,
                builder: (context, queue, _) {
                  if (!queue.hasItems) return const SizedBox.shrink();
                  final bool isOffline =
                      !queue.autoConnectedViaLan && !liveConnected;
                  final headline =
                      SyncTransferQueuePresentation.buildProgressHeadline(queue);
                  final subLine = isOffline &&
                          (queue.isActive || queue.hasFailures)
                      ? '等待同一局域网恢复 · 已有进度已保留，保持应用在前台即可续传'
                      : SyncTransferQueuePresentation.buildSubProgressLine(
                          snapshot: queue,
                          speedSamples: const <double>[],
                          isOffline: isOffline,
                        );
                  return Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Semantics(
                      button: true,
                      label: '查看传输队列，$headline',
                      child: SpringPressable(
                        key: const Key('sync_center_queue_summary_strip'),
                        onTap: () => unawaited(
                          showSyncTransferQueueSheet(
                            context,
                            store: widget.store,
                            theme: widget.theme,
                            coupleLibraryBridge: widget.coupleLibraryBridge,
                          ),
                        ),
                        borderRadius: 12,
                        rippleColor: widget.theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.surfaceSecondary.withValues(
                              alpha: widget.theme.isLight ? 0.72 : 0.55,
                            ),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: queue.hasFailures
                                  ? widget.theme.dangerColor.withValues(
                                      alpha: 0.42,
                                    )
                                  : widget.theme.cardBorderColor,
                              width: 0.7,
                            ),
                          ),
                          child: Row(
                            children: <Widget>[
                              Icon(
                                queue.hasFailures
                                    ? Icons.error_outline_rounded
                                    : (isOffline
                                          ? Icons.wifi_off_rounded
                                          : Icons.swap_vert_rounded),
                                size: 17,
                                color: queue.hasFailures
                                    ? widget.theme.dangerColor
                                    : widget.theme.accent,
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      headline,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: widget.theme.textPrimary,
                                        fontSize: 12.2,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (subLine.isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 2),
                                      Text(
                                        subLine,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.editorialCaptionStyle(
                                          color: widget.theme.textSecondary,
                                          fontSize: 11.4,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                queue.hasFailures ? '去重试' : '详情',
                                style: ThemeTypography.metaStyle(
                                  color: queue.hasFailures
                                      ? widget.theme.dangerColor
                                      : widget.theme.accent,
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 16,
                                color: queue.hasFailures
                                    ? widget.theme.dangerColor
                                    : widget.theme.accent,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            if (isPaired) ...<Widget>[
              if (!isOutboundBlocked && !liveConnected) ...<Widget>[
                const SizedBox(height: 14),
                _buildNearbyPartnerStrip(),
              ],
              const SizedBox(height: 16),
              _buildMainActionButtons(
                isDeviceRevoked: isDeviceRevoked,
                isOutboundBlocked: isOutboundBlocked,
                showMyQrEntry: !isOutboundBlocked,
              ),
            ],
          ],
        ),
      );
    }

    final bridge = widget.coupleLibraryBridge;
    final Listenable progressListenable = bridge == null
        ? widget.store.syncProgressListenable
        : Listenable.merge(<Listenable>[
            widget.store.syncProgressListenable,
            bridge.syncProgressListenable,
          ]);
    return AnimatedBuilder(
      animation: progressListenable,
      builder: (context, _) {
        final bridgeProgress = bridge?.syncProgressListenable.value;
        final storeProgress = widget.store.syncProgressListenable.value;
        final CoupleSyncProgress? effectiveProgress;
        if (bridgeProgress != null && bridgeProgress.isSyncing) {
          effectiveProgress = bridgeProgress;
        } else if (storeProgress.syncing && storeProgress.totalCount > 0) {
          effectiveProgress = CoupleSyncProgress(
            syncedCount: storeProgress.completedCount,
            totalCount: storeProgress.totalCount,
            isSyncing: true,
            statusText:
                '正在加密同步 ${storeProgress.completedCount} / ${storeProgress.totalCount}',
          );
        } else {
          effectiveProgress = null;
        }
        return buildCard(effectiveProgress);
      },
    );
  }

  Widget _buildInlineErrorHint(String message) {
    final Color warnInk = widget.theme.amberInk;
    return Container(
      key: const Key('sync_inline_error_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: warnInk.withValues(alpha: widget.theme.isLight ? 0.09 : 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: warnInk.withValues(alpha: 0.35), width: 0.65),
      ),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
          final bool stack = constraints.maxWidth < 300 || scale >= 1.3;
          final Widget msgRow = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 1),
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: warnInk,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  message,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textPrimary.withValues(alpha: 0.9),
                    fontSize: 11.8,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          );
          final Widget retryBtn = Semantics(
            button: true,
            enabled: !_isChannelBusy,
            label: '重试连线',
            child: SpringPressable(
              key: const Key('sync_inline_retry_btn'),
              onTap: _isChannelBusy ? null : _handleInlineRetry,
              borderRadius: 999,
              child: Container(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: widget.theme.cardSurfaceBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: widget.theme.cardBorderColor,
                    width: 0.7,
                  ),
                ),
                child: Text(
                  '重试',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 11.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          );
          if (stack) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                msgRow,
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerRight, child: retryBtn),
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: msgRow),
              const SizedBox(width: 8),
              retryBtn,
            ],
          );
        },
      ),
    );
  }

  /// 内嵌极简「附近伴侣一键连线」轻条：
  /// - 发现伴侣设备时展示伴侣设备名 + 醒目「一键连线」按钮（不暴露裸 IP/端口）；
  /// - 未发现时仅显示极轻一行状态 + 右侧静默小刷新图标，零噪音。
  Widget _buildNearbyPartnerStrip() {
    final peers = widget.store.discoveredPeers;
    final active = widget.store.activeTransport;
    final bool running =
        widget.store.isPaired &&
        (_localLanServerRunning ||
            (active is LanRealtimeTransport && active.isServerRunning));

    if (peers.isNotEmpty) {
      return Column(
        key: const Key('sync_main_lan_status_strip'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (var i = 0; i < peers.length; i++) ...<Widget>[
            _buildDiscoveredPeerRow(peers[i], index: i),
            if (i < peers.length - 1) const SizedBox(height: 8),
          ],
        ],
      );
    }

    final String statusText = _refreshingNearby
        ? '正在重新寻找附近伴侣设备…'
        : (running
              ? '同 Wi-Fi / 热点自动免扫码秒连中，也可下方手动扫码或输短码'
              : '已配对设备连上同一 Wi-Fi / 热点即自动免扫码寻找并秒连，也可下方手动扫码');

    return Container(
      key: const Key('sync_main_lan_status_strip'),
      padding: const EdgeInsets.fromLTRB(12, 6, 4, 6),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            running ? Icons.sensors_rounded : Icons.wifi_find_rounded,
            size: 16,
            color: running
                ? widget.theme.successColor
                : widget.theme.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              statusText,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Semantics(
            button: true,
            enabled: !_refreshingNearby && !_isChannelBusy,
            label: '刷新附近伴侣设备',
            child: SpringPressable(
              key: const Key('sync_nearby_refresh_btn'),
              onTap: (_refreshingNearby || _isChannelBusy)
                  ? null
                  : () => _handleRefreshNearby(showToast: true),
              borderRadius: 999,
              child: Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                child: Icon(
                  Icons.refresh_rounded,
                  size: 18,
                  color: (_refreshingNearby || _isChannelBusy)
                      ? widget.theme.textSecondary.withValues(alpha: 0.45)
                      : widget.theme.textSecondary,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static final RegExp _technicalPeerNamePattern = RegExp(
    r'^(?:withyousync|sync[_-]peer|dev[_-]|peer[_-])[a-z0-9+/=_.:-]*$',
    caseSensitive: false,
  );

  static bool _isTechnicalPeerDeviceName(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return true;
    if (clean.toLowerCase().startsWith('withyousync')) return true;
    return _technicalPeerNamePattern.hasMatch(clean);
  }

  String _humanizeDiscoveredPeerName(SyncPeerPresence peer) {
    final raw = peer.deviceName.trim();
    if (!_isTechnicalPeerDeviceName(raw)) {
      return raw;
    }
    final partnerName = _resolvePartnerDisplayName();
    final peerDeviceId = peer.deviceId.trim();
    if (peerDeviceId.isNotEmpty) {
      final knownDev = widget.store.space.partner?.findDevice(peerDeviceId);
      if (knownDev != null &&
          !_isTechnicalPeerDeviceName(knownDev.deviceName)) {
        final knownName = knownDev.deviceName.trim();
        if (knownName.startsWith('我的') && knownName.length > 2) {
          return '「$partnerName」的${knownName.substring(2)}';
        }
        return knownName;
      }
    }
    return '「$partnerName」的设备';
  }

  Widget _buildDiscoveredPeerRow(SyncPeerPresence peer, {required int index}) {
    final String displayName = _humanizeDiscoveredPeerName(peer);
    final bool canConnect =
        !_isChannelBusy &&
        peer.host != null &&
        peer.host!.trim().isNotEmpty &&
        peer.port != null &&
        peer.port! >= 1024;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: widget.theme.successColor.withValues(
          alpha: widget.theme.isLight ? 0.08 : 0.14,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: widget.theme.successColor.withValues(alpha: 0.34),
          width: 0.7,
        ),
      ),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
          final bool stackBtn = constraints.maxWidth < 290 || scale >= 1.3;
          final Widget info = Row(
            children: <Widget>[
              Icon(
                Icons.wifi_tethering_rounded,
                size: 18,
                color: widget.theme.successColor,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13.6,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '已在附近网络发现，可一键直连',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final Widget connectBtn = Semantics(
            button: true,
            enabled: canConnect,
            label: '一键连线 $displayName',
            child: SpringPressable(
              key: Key('sync_nearby_peer_connect_btn_$index'),
              onTap: canConnect
                  ? () => _handleLanConnect(
                      hostOverride: peer.host!.trim(),
                      portOverride: peer.port!,
                      candidateHosts: peer.resolvedCandidateHosts,
                    )
                  : null,
              borderRadius: 999,
              child: Container(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: widget.theme.controlActiveBg.withValues(
                    alpha: canConnect ? 1.0 : 0.55,
                  ),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '一键连线',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.controlActiveFg,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          );
          if (stackBtn) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[info, const SizedBox(height: 8), connectBtn],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: info),
              const SizedBox(width: 8),
              connectBtn,
            ],
          );
        },
      ),
    );
  }

  Widget _buildMainActionButtons({
    required bool showMyQrEntry,
    bool isDeviceRevoked = false,
    bool isOutboundBlocked = false,
  }) {
    if (isDeviceRevoked) {
      return LayoutBuilder(
        builder: (ctx, btnConstraints) {
          final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
          final bool stackBtns =
              btnConstraints.maxWidth < 290 || scale >= 1.25;
          final Widget exitBtn = _SyncSubmitButton(
            key: const Key('sync_revoked_local_exit_btn'),
            theme: widget.theme,
            label: '本地退场并保留回忆',
            icon: Icons.logout_rounded,
            secondary: widget.onOpenPairingHub != null,
            onTap: _isChannelBusy ? null : _handleRevokedLocalExit,
          );
          if (widget.onOpenPairingHub == null) {
            return exitBtn;
          }
          final Widget reauthBtn = _SyncSubmitButton(
            key: const Key('sync_revoked_reauth_btn'),
            theme: widget.theme,
            label: '前往重新授权',
            icon: Icons.verified_user_outlined,
            onTap: _isChannelBusy ? null : widget.onOpenPairingHub,
          );
          if (stackBtns) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                reauthBtn,
                const SizedBox(height: 8),
                exitBtn,
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: reauthBtn),
              const SizedBox(width: 10),
              Expanded(child: exitBtn),
            ],
          );
        },
      );
    }
    return LayoutBuilder(
      builder: (ctx, btnConstraints) {
        final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
        final bool stackBtns =
            btnConstraints.maxWidth < 290 || scale >= 1.25;
        final Widget syncBtn = _SyncSubmitButton(
          key: const Key('sync_simple_sync_now_btn'),
          theme: widget.theme,
          label: _syncingNow ? '正在同步…' : '立即同步',
          icon: Icons.sync_rounded,
          onTap: (_isChannelBusy || isOutboundBlocked) ? null : _handleSyncNow,
        );
        final Widget scanLanBtn = _SyncSubmitButton(
          key: const Key('scan_lan_qr_btn'),
          theme: widget.theme,
          label: '扫码连线',
          icon: Icons.qr_code_scanner_rounded,
          secondary: true,
          onTap: (_scanningLanQr || _isChannelBusy || isOutboundBlocked)
              ? null
              : _handleScanPartnerLanQr,
        );
        final Widget? cancelBtn = (_connecting || _syncingNow)
            ? _SyncSubmitButton(
                key: const Key('sync_cancel_active_op_btn'),
                theme: widget.theme,
                label: _connecting ? '取消连线' : '取消同步',
                icon: Icons.close_rounded,
                secondary: true,
                onTap: _cancelActiveOperation,
              )
            : null;
        final Widget secondAction = cancelBtn ?? scanLanBtn;
        final Widget primaryPair = stackBtns
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  syncBtn,
                  const SizedBox(height: 8),
                  secondAction,
                ],
              )
            : Row(
                children: <Widget>[
                  Expanded(child: syncBtn),
                  const SizedBox(width: 10),
                  Expanded(child: secondAction),
                ],
              );

        if (!showMyQrEntry) return primaryPair;

        final Widget showMyQrBtn = Semantics(
          button: true,
          label: '出示我的连线码',
          child: SpringPressable(
            key: const Key('sync_show_my_lan_qr_btn'),
            onTap: _handleShowMyLanQrDialog,
            borderRadius: 12,
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: widget.theme.cardBorderColor,
                  width: 0.75,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    Icons.qr_code_2_rounded,
                    size: 16,
                    color: widget.theme.textPrimary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '出示我的连线码',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            primaryPair,
            const SizedBox(height: 10),
            showMyQrBtn,
            const SizedBox(height: 8),
            _SyncSubmitButton(
              key: const Key('sync_enter_lan_short_code_btn'),
              theme: widget.theme,
              label: '输入六位连线短码',
              icon: Icons.pin_outlined,
              secondary: true,
              onTap: _isChannelBusy || isOutboundBlocked ? null : _promptLanShortCode,
            ),
          ],
        );
      },
    );
  }

  Widget _buildBandwidthPolicyCard() {
    final current = widget.store.space.bandwidthPolicy;
    final options = <({
      SyncBandwidthPolicy policy,
      String title,
      String subtitle,
      String badge,
    })>[
      (
        policy: SyncBandwidthPolicy.fastSaver,
        title: '智能省流量',
        subtitle: '先传清晰预览图，连上 Wi-Fi 再自动补全高清原图',
        badge: '默认推荐',
      ),
      (
        policy: SyncBandwidthPolicy.wifiFullMirror,
        title: '仅 Wi-Fi 同步高清原图',
        subtitle: '连上 Wi-Fi 自动互传无损原图，换手机也不丢回忆',
        badge: '双机备份',
      ),
      (
        policy: SyncBandwidthPolicy.metadataOnly,
        title: '只同步文字与互动',
        subtitle: '只同步留言、红心与纪念日，不自动传照片',
        badge: '最省流量',
      ),
    ];

    return OpticalSurfaceCard(
      key: const Key('bandwidth_policy_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '同步习惯',
            style: ThemeTypography.sectionHeadingStyle(
              color: widget.theme.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '按你的网络与流量习惯选择照片同步方式',
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.textSecondary,
              fontSize: 11.8,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < options.length; i++) ...<Widget>[
            _buildPolicyOption(
              options[i],
              selected: current == options[i].policy,
            ),
            if (i < options.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildPolicyOption(
    ({
      SyncBandwidthPolicy policy,
      String title,
      String subtitle,
      String badge,
    }) item, {
    required bool selected,
  }) {
    return Semantics(
      button: true,
      selected: selected,
      label: '同步习惯：${item.title}，${item.subtitle}',
      child: SpringPressable(
        key: Key('bandwidth_policy_${item.policy.storageValue}'),
        onTap: () {
          unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
          widget.store.setBandwidthPolicy(item.policy);
          GlassToast.show(
            context,
            '已切换为「${item.title}」',
            theme: widget.theme,
            icon: Icons.tune_rounded,
          );
        },
        borderRadius: 14,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: selected
                ? widget.theme.accentSoft
                : widget.theme.surfaceSecondary.withValues(alpha: 0.42),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? widget.theme.accent
                  : widget.theme.cardBorderColor,
              width: selected ? 1.0 : 0.6,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                size: 18,
                color: selected
                    ? widget.theme.accent
                    : widget.theme.textSecondary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          item.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 13.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.cardSurfaceBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            item.badge,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 10.5,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.subtitle,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.8,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAddMyDeviceCard() {
    if (!widget.store.isPaired) return const SizedBox.shrink();
    final VoidCallback? action =
        widget.onAddMyDevice ?? widget.onOpenPairingHub;
    if (action == null) return const SizedBox.shrink();
    return OpticalSurfaceCard(
      key: const Key('sync_center_add_device_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (ctx, constraints) {
          final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
          final bool stack = constraints.maxWidth < 310 || scale >= 1.25;
          final Widget info = Row(
            children: <Widget>[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.theme.accentSoft,
                ),
                child: Icon(
                  Icons.tablet_mac_rounded,
                  size: 18,
                  color: widget.theme.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '我的其他设备',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.8,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '添加我的平板或备用机，照片自动多端同步',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.8,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final Widget btn = Semantics(
            button: true,
            label: '添加我的其他设备',
            child: SpringPressable(
              key: const Key('sync_center_add_device_btn'),
              onTap: action,
              borderRadius: 999,
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: widget.theme.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: widget.theme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                child: Text(
                  '去添加',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          );
          if (stack) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[info, const SizedBox(height: 10), btn],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: info),
              const SizedBox(width: 10),
              btn,
            ],
          );
        },
      ),
    );
  }

  Widget _buildPrivacyVaultFootnote() {
    return Padding(
      key: const Key('sync_privacy_vault_footnote'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 1.5),
            child: Icon(
              Icons.lock_outline_rounded,
              size: 13.5,
              color: widget.theme.textSecondary,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '隐私暗室中的照片永远只留在当前设备，绝不参与同步。',
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
                fontSize: 11.6,
                height: 1.45,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhoneSingleColumn(AppWindowSpec spec) {
    final double maxW = widget.embedded
        ? double.infinity
        : (spec.isPhoneLandscape
              ? math.min(720.0, spec.contentMaxWidth)
              : spec.contentMaxWidth);
    final RemoteUnbindSignal? unverifiedSignal = widget.store.isPaired
        ? widget.store.unverifiedRemoteUnbindSignal
        : null;
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (unverifiedSignal != null) ...<Widget>[
          _buildUnverifiedRemoteUnbindBanner(unverifiedSignal),
          const SizedBox(height: 14),
        ],
        if (widget.store.hasUnreadPartnerUnboundNotice &&
            widget.store.partnerUnboundNotice != null) ...<Widget>[
          _buildPartnerUnboundNoticeCard(widget.store.partnerUnboundNotice!),
          const SizedBox(height: 14),
        ],
        if (widget.store.isSoloOffline) ...<Widget>[
          _buildSoloZeroNetworkBanner(),
          const SizedBox(height: 14),
        ],
        _buildSimpleConnectionAndProgressCard(),
        V124LiveSyncSection(
          store: widget.store,
          bridge: widget.coupleLibraryBridge,
          theme: widget.theme,
        ),
        const SizedBox(height: 14),
        _buildBandwidthPolicyCard(),
        if (widget.store.isPaired &&
            (widget.onAddMyDevice != null ||
                widget.onOpenPairingHub != null)) ...<Widget>[
          const SizedBox(height: 14),
          _buildAddMyDeviceCard(),
        ],
        const SizedBox(height: 12),
        _buildPrivacyVaultFootnote(),
      ],
    );
    return SingleChildScrollView(
      key: const Key('sync_center_phone_scroll'),
      child: widget.embedded
          ? Padding(
              padding: const EdgeInsets.fromLTRB(0, 0, 0, 24),
              child: content,
            )
          : AppResponsiveStage(
              spec: spec,
              maxWidth: maxW,
              topPadding: 8,
              bottomPadding: 32,
              child: content,
            ),
    );
  }

  Widget _buildTabletTwoPane(AppWindowSpec spec) {
    final RemoteUnbindSignal? unverifiedSignal = widget.store.isPaired
        ? widget.store.unverifiedRemoteUnbindSignal
        : null;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.embedded ? double.infinity : spec.contentMaxWidth,
        ),
        child: Padding(
          key: const Key('sync_center_tablet_two_pane'),
          padding: widget.embedded
              ? const EdgeInsets.fromLTRB(0, 0, 0, 10)
              : EdgeInsets.fromLTRB(
                  spec.horizontalPadding,
                  8,
                  spec.horizontalPadding,
                  24,
                ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Expanded(
                flex: 52,
                child: KeyedSubtree(
                  key: widget.embedded
                      ? null
                      : const Key('split_left_pane_top'),
                  child: SingleChildScrollView(
                    key: const PageStorageKey<String>(
                      'sync_center_left_scroll',
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (unverifiedSignal != null) ...<Widget>[
                          _buildUnverifiedRemoteUnbindBanner(unverifiedSignal),
                          const SizedBox(height: 14),
                        ],
                        if (widget.store.hasUnreadPartnerUnboundNotice &&
                            widget.store.partnerUnboundNotice !=
                                null) ...<Widget>[
                          _buildPartnerUnboundNoticeCard(
                            widget.store.partnerUnboundNotice!,
                          ),
                          const SizedBox(height: 14),
                        ],
                        if (widget.store.isSoloOffline) ...<Widget>[
                          _buildSoloZeroNetworkBanner(),
                          const SizedBox(height: 14),
                        ],
                        _buildSimpleConnectionAndProgressCard(),
                        V124LiveSyncSection(
                          store: widget.store,
                          bridge: widget.coupleLibraryBridge,
                          theme: widget.theme,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                flex: 48,
                child: KeyedSubtree(
                  key: widget.embedded
                      ? null
                      : const Key('split_right_pane_top'),
                  child: SingleChildScrollView(
                    key: const PageStorageKey<String>(
                      'sync_center_right_scroll',
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildBandwidthPolicyCard(),
                        if (widget.store.isPaired &&
                            (widget.onAddMyDevice != null ||
                                widget.onOpenPairingHub != null)) ...<Widget>[
                          const SizedBox(height: 14),
                          _buildAddMyDeviceCard(),
                        ],
                        const SizedBox(height: 12),
                        _buildPrivacyVaultFootnote(),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildUnverifiedRemoteUnbindBanner(RemoteUnbindSignal signal) {
    final Color warnInk = widget.theme.amberInk;
    return OpticalSurfaceCard(
      key: const Key('unverified_remote_unbind_banner'),
      theme: widget.theme,
      color: warnInk.withValues(alpha: widget.theme.isLight ? 0.10 : 0.16),
      borderColor: warnInk.withValues(alpha: 0.45),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.gpp_maybe_outlined, size: 20, color: warnInk),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '对方可能已解除配对，请先核对',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '为避免误断开，同步已暂时暂停。如你已和伴侣确认解绑，请点下方手动断开，本机全部照片与回忆都会完整保留。',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 12,
                        height: 1.5,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Semantics(
            button: true,
            enabled: !_confirmingUnverifiedUnbind && !_isChannelBusy,
            label: '我已确认对方解绑，断开双人空间',
            child: SpringPressable(
              key: const Key('confirm_unverified_unbind_btn'),
              onTap: (_confirmingUnverifiedUnbind || _isChannelBusy)
                  ? null
                  : _handleConfirmUnverifiedUnbind,
              borderRadius: 12,
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: widget.theme.dangerColor.withValues(
                    alpha: _confirmingUnverifiedUnbind ? 0.55 : 1.0,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  _confirmingUnverifiedUnbind ? '正在安全断开…' : '我已确认对方解绑，断开空间',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.onDanger,
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatUnboundDateTime(int timestampMs) {
    if (timestampMs <= 0 || timestampMs > _maxSafeEpochMs) return '刚刚';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final yyyy = dt.year.toString().padLeft(4, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final min = dt.minute.toString().padLeft(2, '0');
    return '$yyyy.$mm.$dd $hh:$min';
  }

  Widget _buildPartnerUnboundNoticeCard(PartnerUnboundNotice notice) {
    final String initiator = notice.initiatorDisplayName.trim().isNotEmpty
        ? notice.initiatorDisplayName.trim()
        : 'Ta';
    final String timeLabel = _formatUnboundDateTime(notice.unboundAtMs);
    final String spaceTitle = notice.spaceTitle.trim();
    final Color goldInk = widget.theme.warmGoldInk;

    return OpticalSurfaceCard(
      key: const Key('partner_unbound_notice_card'),
      theme: widget.theme,
      borderRadius: 20,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: goldInk.withValues(alpha: 0.14),
                  border: Border.all(
                    color: goldInk.withValues(alpha: 0.42),
                    width: 0.6,
                  ),
                ),
                child: Icon(
                  Icons.link_off_rounded,
                  size: 18,
                  color: goldInk,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '对方已解除双人绑定',
                      style: ThemeTypography.titleStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 16.5,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      notice.viaOfflineTombstone
                          ? '$initiator · $timeLabel · 重连后已同步通知'
                          : '$initiator · $timeLabel',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            spaceTitle.isNotEmpty
                ? '「$initiator」已解除与你在「$spaceTitle」的双人共管。你的全部照片、悄悄话、语音留声与百事志均已完整保存在本机，随时可重新发起配对。'
                : '「$initiator」已解除与你的双人共管。你的全部照片、悄悄话、语音留声与百事志均已完整保存在本机，随时可重新发起配对。',
            style: ThemeTypography.bodyStyle(
              color: widget.theme.textPrimary.withValues(alpha: 0.88),
              fontSize: 13.4,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 14),
          LayoutBuilder(
            builder: (footCtx, footConstraints) {
              final double textScale = MediaQuery.textScalerOf(
                footCtx,
              ).scale(1.0);
              final bool stackFooter =
                  footConstraints.maxWidth < 300.0 ||
                  (footConstraints.maxWidth < 360.0 && textScale >= 1.35);

              final Widget statusRow = Row(
                children: <Widget>[
                  Icon(
                    Icons.verified_user_outlined,
                    size: 14,
                    color: widget.theme.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '连接已断开 · 照片与回忆仅保存在本机',
                      maxLines: stackFooter ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ),
                ],
              );

              final Widget ackBtn = Semantics(
                button: true,
                label: '确认已知晓对方解除双人绑定',
                child: SpringPressable(
                  key: const Key('ack_partner_unbound_btn'),
                  onTap: () {
                    unawaited(
                      HapticsService.instance.trigger(HapticCue.lightTap),
                    );
                    widget.store.acknowledgePartnerUnboundNotice();
                  },
                  borderRadius: 999,
                  child: Container(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.controlActiveBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '知道了',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.controlActiveFg,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              );

              if (stackFooter) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    statusRow,
                    const SizedBox(height: 10),
                    Align(alignment: Alignment.centerRight, child: ackBtn),
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: statusRow),
                  const SizedBox(width: 10),
                  ackBtn,
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildSoloZeroNetworkBanner() {
    final Color successInk = widget.theme.successColor;
    return OpticalSurfaceCard(
      key: const Key('solo_zero_network_banner'),
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: successInk.withValues(alpha: 0.14),
                ),
                child: Icon(
                  Icons.verified_user_outlined,
                  size: 18,
                  color: successInk,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '当前仅保存在本机',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '未配对时不会联网上传，连线伴侣后照片与回忆会自动同步',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.8,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (widget.onOpenPairingHub != null) ...<Widget>[
            const SizedBox(height: 12),
            Semantics(
              button: true,
              label: '前往配对伴侣，开启双人自动同步',
              child: SpringPressable(
                onTap: widget.onOpenPairingHub,
                borderRadius: 12,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.controlActiveBg,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.favorite_outline_rounded,
                        size: 15,
                        color: widget.theme.controlActiveFg,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '去配对伴侣，开启自动同步',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: widget.theme.controlActiveFg,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

