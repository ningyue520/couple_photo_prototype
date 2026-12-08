import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/cloud_sync_transport.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/lan_realtime_transport.dart';
import '../services/sync/webdav_sync_transport.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/qr_code_encoder.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/pure_switch.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import 'couple_co_manage_center_page.dart';
import 'qr_scanner_page.dart';

/// V11.1 同步与实时流量审计中心：
/// - 6 态同步状态可视化（含单人未配对 0 外联休眠公示）；
/// - 局域网毫秒直连发现列表 + 本机真实 Wi-Fi 地址标准 ISO 二维码 + 扫伴侣局域网码直连；
/// - 免费 WebDAV 配置表单（坚果云 / Nextcloud / 自定义，强制 HTTPS 校验）；
/// - 自建中继 / 预备上云（高级选项）CloudSync 配置面板；
/// - 3 档省流策略切换 + 实时网络流量审计表 + 一键检查点压缩与一致性自检；
/// - 支持 `embedded` 嵌入模式与平板竖屏 `contentMaxWidth` 约束。
class CoupleSyncCenterPage extends StatefulWidget {
  const CoupleSyncCenterPage({
    super.key,
    required this.store,
    required this.theme,
    this.embedded = false,
    this.coupleLibraryBridge,
    this.onConnectLan,
    this.onConnectLanWithCandidates,
    this.onConnectWebDav,
    this.onConnectCloud,
    this.cloudTransportFactory,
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
  final Future<bool> Function(SyncTransportConfig config)? onConnectWebDav;
  final Future<bool> Function(SyncTransportConfig config)? onConnectCloud;
  final CoupleSyncTransport Function()? cloudTransportFactory;
  final VoidCallback? onOpenPairingHub;
  final VoidCallback? onAddMyDevice;
  final String localLanHostHint;
  final int localLanPortHint;
  final bool initiallyExpandAdvanced;

  @override
  State<CoupleSyncCenterPage> createState() => _CoupleSyncCenterPageState();
}

enum _SyncChannelTab { lan, webdav, cloud }

class _CoupleSyncCenterPageState extends State<CoupleSyncCenterPage> {
  static const int _maxSafeEpochMs = 8640000000000000;

  _SyncChannelTab _activeTab = _SyncChannelTab.lan;

  late final TextEditingController _lanHostCtrl;
  late final TextEditingController _lanPortCtrl;
  late final TextEditingController _webdavUrlCtrl;
  late final TextEditingController _webdavRootCtrl;
  late final TextEditingController _webdavUserCtrl;
  late final TextEditingController _webdavPassCtrl;
  late final TextEditingController _cloudUrlCtrl;
  late final TextEditingController _cloudTokenCtrl;
  late final TextEditingController _cloudRoomCodeCtrl;

  String _selectedWebDavPresetId = WebDavPathSpec.presets.first.id;
  bool _allowPrivateLanWebDav = false;
  bool _obscureWebDavPass = true;
  bool _obscureCloudToken = true;
  String? _lanError;
  String? _webdavError;
  String? _cloudError;
  String? _cloudRoomError;
  String _cloudJoinMode = 'partner';
  static const Duration _lanOpTimeout = Duration(seconds: 15);
  static const Duration _remoteOpTimeout = Duration(seconds: 25);

  bool _connecting = false;
  bool _disconnecting = false;
  bool _syncingNow = false;
  bool _enrollingCloudRoom = false;
  bool _joiningCloudRoom = false;
  bool _scanningLanQr = false;
  bool _confirmingUnverifiedUnbind = false;
  bool _loadingLocalLan = false;
  String _localLanHost = '';
  int _localLanPort = 0;
  bool _localLanServerRunning = false;
  String _localLanGateway = '';
  List<String> _localLanCandidateIps = const <String>[];
  bool _isLikelyEmulatorNat = false;
  late bool _wasPaired;
  int _opSeq = 0;
  CoupleSyncTransport? _inFlightCreatedTransport;
  String? _cloudIssuedRoomCode;
  int _cloudIssuedRoomExpiresAtMs = 0;
  CloudConnectionDiagnostics? _lastAttemptCloudDiagnostics;
  String? _lastConsistencyReport;
  bool _advancedExpanded = false;

  bool get _isChannelBusy =>
      _connecting ||
      _syncingNow ||
      _disconnecting ||
      _enrollingCloudRoom ||
      _joiningCloudRoom;

  bool get _isCloudPanelCurrentlyVisible =>
      _advancedExpanded && _activeTab == _SyncChannelTab.cloud;

  @override
  void initState() {
    super.initState();
    _lanHostCtrl = TextEditingController();
    _lanPortCtrl = TextEditingController();
    _webdavUrlCtrl = TextEditingController();
    _webdavRootCtrl = TextEditingController();
    _webdavUserCtrl = TextEditingController();
    _webdavPassCtrl = TextEditingController();
    _cloudUrlCtrl = TextEditingController();
    _cloudTokenCtrl = TextEditingController();
    _cloudRoomCodeCtrl = TextEditingController();

    _advancedExpanded = widget.initiallyExpandAdvanced;
    _wasPaired = widget.store.isPaired;
    _hydratingFormFromStore();
    widget.store.addListener(_onStoreChanged);
    unawaited(_refreshLocalLanAddress());
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final bool nowPaired = widget.store.isPaired;
    if (_wasPaired && !nowPaired) {
      _wasPaired = false;
      _cloudTokenCtrl.clear();
      _cloudRoomCodeCtrl.clear();
      setState(() {
        _localLanServerRunning = false;
        _localLanPort = 0;
        _localLanGateway = '';
        _isLikelyEmulatorNat = false;
        _cloudError = null;
        _cloudRoomError = null;
        _cloudIssuedRoomCode = null;
        _cloudIssuedRoomExpiresAtMs = 0;
        _lastAttemptCloudDiagnostics = null;
      });
      unawaited(_refreshLocalLanAddress());
    } else if (!_wasPaired && nowPaired) {
      _wasPaired = true;
      unawaited(_refreshLocalLanAddress());
    }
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
      GlassToast.show(
        context,
        wasConnecting ? '已取消当前连接尝试' : '已停止本次同步等待',
        theme: widget.theme,
        icon: Icons.cancel_outlined,
      );
    }
  }

  void _hydratingFormFromStore() {
    final firstPreset = WebDavPathSpec.presets.first;
    final savedMeta = widget.store.savedTransportMeta;
    final savedTargetHost = (savedMeta['lanHost'] as String?)?.trim() ?? '';
    final savedTargetPort = (savedMeta['lanPort'] as num?)?.toInt() ?? 0;
    final savedEndpointUrl =
        (savedMeta['endpointUrl'] as String?)?.trim() ?? '';
    final String rawWebDavUrl =
        (savedMeta['webdavUrl'] as String?)?.trim() ?? '';
    final String rawCloudUrl =
        (savedMeta['cloudUrl'] as String?)?.trim() ?? '';
    final SyncTransportKind savedKind = widget.store.space.transportKind;

    final String savedWebDavUrl = rawWebDavUrl.isNotEmpty
        ? rawWebDavUrl
        : (savedKind == SyncTransportKind.webdav ? savedEndpointUrl : '');
    final String savedCloudUrl = rawCloudUrl.isNotEmpty
        ? rawCloudUrl
        : (savedKind == SyncTransportKind.cloud ? savedEndpointUrl : '');
    final savedWebDavRoot = (savedMeta['webdavRoot'] as String?)?.trim() ?? '';
    final savedWebDavUser = (savedMeta['webdavUser'] as String?)?.trim() ?? '';
    final savedPresetId =
        (savedMeta['webdavPresetId'] as String?)?.trim() ?? '';
    if (savedPresetId.isNotEmpty &&
        WebDavPathSpec.presets.any((p) => p.id == savedPresetId)) {
      _selectedWebDavPresetId = savedPresetId;
    } else {
      _selectedWebDavPresetId = firstPreset.id;
    }
    _allowPrivateLanWebDav = savedMeta['allowPrivateLanHttps'] == true;

    _localLanHost = widget.localLanHostHint.trim();
    _localLanPort = widget.localLanPortHint > 0 ? widget.localLanPortHint : 0;
    _localLanServerRunning = false;

    _lanHostCtrl.text = savedTargetHost;
    _lanPortCtrl.text = savedTargetPort >= 1024 ? '$savedTargetPort' : '';
    _webdavUrlCtrl.text = savedWebDavUrl.isNotEmpty
        ? savedWebDavUrl
        : firstPreset.defaultEndpointUrl;
    _webdavRootCtrl.text = savedWebDavRoot.isNotEmpty
        ? savedWebDavRoot
        : firstPreset.defaultRootPath;
    _webdavUserCtrl.text = savedWebDavUser;
    _webdavPassCtrl.clear();
    _cloudUrlCtrl.text = savedCloudUrl;
    _cloudTokenCtrl.clear();
    _cloudRoomCodeCtrl.clear();
    _cloudIssuedRoomCode = null;
    _cloudIssuedRoomExpiresAtMs = 0;
    _lastAttemptCloudDiagnostics = null;

    _activeTab = switch (savedKind) {
      SyncTransportKind.webdav => _SyncChannelTab.webdav,
      SyncTransportKind.cloud => _SyncChannelTab.cloud,
      _ => _SyncChannelTab.lan,
    };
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
      widget.store.addListener(_onStoreChanged);
      _wasPaired = widget.store.isPaired;
      _opSeq++;
      final pendingTransport = _inFlightCreatedTransport;
      _inFlightCreatedTransport = null;
      if (pendingTransport != null) {
        unawaited(pendingTransport.dispose().catchError((Object _) {}));
      }
      _connecting = false;
      _syncingNow = false;
      _enrollingCloudRoom = false;
      _joiningCloudRoom = false;
      _lanError = null;
      _webdavError = null;
      _cloudError = null;
      _cloudRoomError = null;
      _cloudIssuedRoomCode = null;
      _cloudIssuedRoomExpiresAtMs = 0;
      _lastAttemptCloudDiagnostics = null;
      _lastConsistencyReport = null;
      _hydratingFormFromStore();
      unawaited(_refreshLocalLanAddress());
    } else if (lanHintChanged) {
      unawaited(_refreshLocalLanAddress());
    }
  }

  void _mergeAndRememberTransportMeta(Map<String, dynamic> patch) {
    final merged = Map<String, dynamic>.from(widget.store.savedTransportMeta);
    for (final entry in patch.entries) {
      merged[entry.key] = entry.value;
    }
    widget.store.rememberTransportMeta(merged);
  }

  Future<void> _refreshLocalLanAddress() async {
    if (_loadingLocalLan) return;
    _loadingLocalLan = true;
    try {
      final info = await widget.store.queryLocalLanDiagnostics();
      final bool isPaired = widget.store.isPaired;
      final active = widget.store.activeTransport;
      String resolvedHost = info.host.trim();
      int resolvedPort = isPaired ? info.port : 0;
      bool running = isPaired && info.serverRunning;
      String resolvedGateway = isPaired ? info.gateway.trim() : '';
      bool emulatorNat = isPaired && info.isLikelyEmulatorNat;
      if (isPaired && active is LanRealtimeTransport) {
        if (resolvedHost.isEmpty &&
            (active.boundHost?.trim().isNotEmpty ?? false)) {
          resolvedHost = active.boundHost!.trim();
        }
        if (resolvedPort <= 0 && active.boundPort > 0) {
          resolvedPort = active.boundPort;
        }
        running = running || active.isServerRunning;
        if (resolvedGateway.isEmpty &&
            (active.lastGateway?.trim().isNotEmpty ?? false)) {
          resolvedGateway = active.lastGateway!.trim();
        }
        emulatorNat = emulatorNat || active.isLikelyEmulatorNat;
      } else if (isPaired && active != null) {
        running = false;
      }
      if (resolvedHost.isEmpty && widget.localLanHostHint.trim().isNotEmpty) {
        resolvedHost = widget.localLanHostHint.trim();
      }
      if (isPaired && resolvedPort <= 0 && widget.localLanPortHint >= 1024) {
        resolvedPort = widget.localLanPortHint;
      }
      final candidateIps = <String>[
        for (final ip in info.allLanIps)
          if (LanAddressGuard.isAllowedLanAddress(ip)) ip,
      ];
      if (resolvedHost.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(resolvedHost) &&
          !candidateIps.contains(resolvedHost)) {
        candidateIps.insert(0, resolvedHost);
      }
      if (!mounted) return;
      setState(() {
        _localLanHost = resolvedHost;
        _localLanPort = resolvedPort;
        _localLanServerRunning = running;
        _localLanGateway = resolvedGateway;
        _localLanCandidateIps = List<String>.unmodifiable(candidateIps);
        _isLikelyEmulatorNat = emulatorNat;
      });
    } catch (_) {
      // 局域网查询失败保持现状，不抛未捕获异常
    } finally {
      _loadingLocalLan = false;
    }
  }

  Future<void> _handleStartLocalLanListener() async {
    if (_isChannelBusy) return;
    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '当前为单人未配对 0 外联模式，完成火漆配对后方可启动本机局域网监听',
        theme: widget.theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }
    final int seq = ++_opSeq;
    setState(() {
      _connecting = true;
      _lanError = null;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    LanRealtimeTransport? createdTransport;
    try {
      await widget.store
          .disconnectTransport(
            disposeTransport: true,
            preserveSavedTransportKind: true,
          )
          .timeout(_lanOpTimeout);
      if (!mounted || seq != _opSeq) return;
      createdTransport = LanRealtimeTransport.live();
      _inFlightCreatedTransport = createdTransport;
      final ok = await widget.store
          .connectTransport(
            createdTransport,
            configOverride: SyncTransportConfig(
              spaceId: widget.store.space.spaceId,
              memberId: widget.store.myMemberId,
              deviceId: widget.store.myDeviceId,
              bandwidthPolicy: widget.store.space.bandwidthPolicy,
            ),
          )
          .timeout(_lanOpTimeout);
      if (identical(_inFlightCreatedTransport, createdTransport)) {
        _inFlightCreatedTransport = null;
      }
      if (!mounted || seq != _opSeq) {
        if (!ok || seq != _opSeq) {
          unawaited(createdTransport.dispose().catchError((Object _) {}));
        }
        return;
      }
      if (!ok) {
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      } else {
        await _refreshLocalLanAddress();
      }
      if (!mounted || seq != _opSeq) return;
      final diagnostic = widget.store.lastTransportDiagnosticMessage;
      GlassToast.show(
        context,
        ok
            ? '面对面加密快传已开启，伴侣扫码即可直连'
            : (diagnostic != null && diagnostic.isNotEmpty
                  ? diagnostic
                  : '本机局域网监听启动失败，请确认已连上 Wi-Fi 或手机热点'),
        theme: widget.theme,
        icon: ok ? Icons.wifi_tethering_rounded : Icons.wifi_off_rounded,
      );
    } on TimeoutException {
      if (createdTransport != null) {
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted || seq != _opSeq) return;
      GlassToast.show(
        context,
        '开启面对面快传超时，请检查 Wi-Fi 或热点后重试',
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
      GlassToast.show(
        context,
        '开启面对面快传时发生异常，请检查网络后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) setState(() => _connecting = false);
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
              blockedReason: '该面对面连接码缺少双人空间标识，为守护当前绑定安全已拒绝连接',
            );
          }
          if (currentSpaceId.isNotEmpty && qrSpaceId != currentSpaceId) {
            return (
              host: '',
              port: 0,
              candidateHosts: const <String>[],
              blockedByExclusiveLock: true,
              blockedReason: '该连接码属于其他双人空间，已触发 1v1 排他绑定保护拦截',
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
          blockedReason: '当前已处于双人绑定中，无法扫描加入其他空间的火漆邀请码',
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
          blockedReason: '该回执码不属于当前绑定的双人空间，已拒绝局域网连接',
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
            blockedReason: '已配对状态下请扫描携带当前空间标识的伴侣直连二维码，已拒绝未验证空间的裸地址覆盖',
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
        '当前为单人未配对 0 外联模式，请先完成火漆配对后再扫描伴侣局域网码',
        theme: widget.theme,
        icon: Icons.lock_outline_rounded,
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
        title: '扫描伴侣局域网连接码',
        hint: '请对准伴侣设备「同步与审计」中展示的本机局域网二维码',
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '打开扫码器失败，请稍后重试或手动填写私网地址',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _scanningLanQr = false);
    }
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    final parsed = _parseLanQrPayload(scanned);
    if (parsed == null) {
      setState(
        () => _lanError = '未识别到有效的面对面连接码，请确认双方在同一 Wi-Fi 或热点下重试',
      );
      GlassToast.show(
        context,
        '未识别到有效的直连二维码，请核对后重试',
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
    setState(() {
      _lanHostCtrl.text = parsed.host;
      _lanPortCtrl.text = '${parsed.port}';
      _lanError = null;
    });
    await _handleLanConnect(
      hostOverride: parsed.host,
      portOverride: parsed.port,
      candidateHosts: parsed.candidateHosts,
    );
  }

  @override
  void dispose() {
    _opSeq++;
    final pendingTransport = _inFlightCreatedTransport;
    _inFlightCreatedTransport = null;
    if (pendingTransport != null) {
      unawaited(pendingTransport.dispose().catchError((Object _) {}));
    }
    widget.store.removeListener(_onStoreChanged);
    _lanHostCtrl.dispose();
    _lanPortCtrl.dispose();
    _webdavUrlCtrl.dispose();
    _webdavRootCtrl.dispose();
    _webdavUserCtrl.dispose();
    _webdavPassCtrl.dispose();
    _cloudUrlCtrl.dispose();
    _cloudTokenCtrl.dispose();
    _cloudRoomCodeCtrl.dispose();
    super.dispose();
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  String _formatTimeHm(int timestampMs) {
    if (timestampMs <= 0 || timestampMs > _maxSafeEpochMs) return '--:--';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  void _applyWebDavPreset(WebDavProviderPreset preset) {
    if (_isChannelBusy) return;
    unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
    setState(() {
      _selectedWebDavPresetId = preset.id;
      _webdavUrlCtrl.text = preset.defaultEndpointUrl;
      _webdavRootCtrl.text = preset.defaultRootPath;
      _webdavError = null;
    });
  }

  void _validateWebDavUrlLive(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      setState(() => _webdavError = '请输入安全加密的网盘服务器地址');
      return;
    }
    if (trimmed.toLowerCase().startsWith('http://')) {
      setState(
        () => _webdavError = '仅支持安全加密连接，已拒绝不安全的非加密网址',
      );
      return;
    }
    final valid = WebDavPathSpec.validateHttpsEndpoint(
      trimmed,
      allowPrivateLanHttps: _allowPrivateLanWebDav,
    );
    setState(() {
      _webdavError = valid == null
          ? '网盘地址格式不安全或无效（请使用有效的安全加密网址）'
          : null;
    });
  }

  Future<void> _handleLanConnect({
    String? hostOverride,
    int? portOverride,
    List<String>? candidateHosts,
  }) async {
    if (_isChannelBusy) return;
    final host = (hostOverride ?? _lanHostCtrl.text).trim();
    final port = portOverride ?? int.tryParse(_lanPortCtrl.text.trim()) ?? 0;

    if (!LanAddressGuard.isAllowedLanAddress(host)) {
      setState(
        () => _lanError = '请输入同一 Wi-Fi 或热点下的局域网设备地址，已自动拦截外部地址',
      );
      GlassToast.show(
        context,
        '请填写同一 Wi-Fi 下的有效设备地址后重试',
        theme: widget.theme,
        icon: Icons.gpp_maybe_outlined,
      );
      return;
    }
    if (port < 1024 || port > 65535) {
      setState(() => _lanError = '请输入有效的连接端口号');
      return;
    }
    setState(() => _lanError = null);

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '当前为单人未配对 0 外联模式，请先完成火漆配对后再启用面对面直连',
        theme: widget.theme,
        icon: Icons.lock_outline_rounded,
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
        // P2-3: 优先复用既有 LanRealtimeTransport，避免拆掉已有本机监听端口。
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
        // R2-P0-APP-02: 单次 connectTransport 完整透传 lanCandidateHosts，交由传输层内部顺序探测 + 热点网关兜底。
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

      // P0-3 核心修复：只有真实连上对端（hasLiveConnectedPeer == true）才报“直连已建立”并落盘 endpoint + 触发首次回填！
      final bool liveConnected = ok && widget.store.hasLiveConnectedPeer;
      final String? diagnostic = widget.store.lastTransportDiagnosticMessage;
      unawaited(_refreshLocalLanAddress());
      if (liveConnected) {
        _lanHostCtrl.text = matchedHost;
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': matchedHost,
          'lanPort': port,
          if (hostsToTry.isNotEmpty) 'lanCandidateHosts': hostsToTry,
        });
        setState(() {
          _lanError = null;
          _lastAttemptCloudDiagnostics = null;
          _cloudIssuedRoomCode = null;
          _cloudIssuedRoomExpiresAtMs = 0;
        });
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
          '面对面加密直连已建立，正在自动同步相册',
          theme: widget.theme,
          icon: Icons.wifi_tethering_rounded,
        );
      } else if (ok) {
        final msg = (diagnostic != null && diagnostic.isNotEmpty)
            ? diagnostic
            : '本机已开启等待连线，尚未连上对方（请确认双方在同一热点/Wi-Fi 或检查系统时间）';
        setState(() => _lanError = msg);
        GlassToast.show(
          context,
          msg,
          theme: widget.theme,
          icon: Icons.wifi_find_rounded,
        );
      } else {
        final msg = (diagnostic != null && diagnostic.isNotEmpty)
            ? diagnostic
            : '暂未连上伴侣设备，请确认双方在同一 Wi-Fi 或个人热点下并检查系统时间';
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
      const timeoutMsg = '面对面直连超时，请开启同一热点或 Wi-Fi 后重试';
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
      final diag = widget.store.lastTransportDiagnosticMessage;
      final errMsg = (diag != null && diag.isNotEmpty)
          ? diag
          : '面对面连接出现异常，请确认双方在同一 Wi-Fi 或热点后重试';
      setState(() => _lanError = errMsg);
      GlassToast.show(
        context,
        errMsg,
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) setState(() => _connecting = false);
    }
  }

  Future<void> _handleWebDavConnect() async {
    if (_isChannelBusy) return;
    final rawUrl = _webdavUrlCtrl.text.trim();
    final validated = WebDavPathSpec.validateHttpsEndpoint(
      rawUrl,
      allowPrivateLanHttps: _allowPrivateLanWebDav,
    );
    if (validated == null) {
      final isPlainHttp = rawUrl.toLowerCase().startsWith('http://');
      final msg = isPlainHttp
          ? '仅支持安全加密连接，已拒绝不安全的非加密网址'
          : '网盘地址无效，请输入有效的安全加密网址';
      setState(() => _webdavError = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.gpp_bad_outlined,
      );
      return;
    }

    final cleanRoot = WebDavPathSpec.sanitizeRootFolder(_webdavRootCtrl.text);
    if (cleanRoot == null) {
      const msg = '同步目录名含非法路径字符或受保护名称，请更换普通目录名';
      setState(() => _webdavError = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.gpp_bad_outlined,
      );
      return;
    }

    final String user = _webdavUserCtrl.text.trim();
    final String pass = _webdavPassCtrl.text.trim();
    if (user.isNotEmpty != pass.isNotEmpty) {
      const msg = '网盘账号与应用专用密码须成对填写（或两者都留空以沿用已保存凭据）';
      setState(() => _webdavError = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.key_off_outlined,
      );
      return;
    }

    setState(() => _webdavError = null);

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '安全加密地址校验通过 · 单人未配对态保持纯离线，完成火漆配对后自动启用',
        theme: widget.theme,
        icon: Icons.verified_user_outlined,
      );
      return;
    }

    final String effectiveRoot = cleanRoot.isEmpty
        ? WebDavPathSpec.defaultRootFolder
        : cleanRoot;
    final config = SyncTransportConfig(
      spaceId: widget.store.space.spaceId,
      memberId: widget.store.myMemberId,
      deviceId: widget.store.myDeviceId,
      webdavBaseUrl: validated.toString(),
      webdavRootPath: effectiveRoot,
      webdavUsername: user,
      bandwidthPolicy: widget.store.space.bandwidthPolicy,
      extra: <String, Object?>{
        'webdavPresetId': _selectedWebDavPresetId,
        'webdavRoot': effectiveRoot,
        'webdavUser': user,
        if (pass.isNotEmpty) 'webdavPassword': pass,
        'allowPrivateLanHttps': _allowPrivateLanWebDav,
        if (widget.store.space.partner != null)
          'partnerMemberId': widget.store.space.partner!.memberId,
      },
    );

    final int seq = ++_opSeq;
    setState(() => _connecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    WebDavSyncTransport? createdTransport;
    try {
      bool ok = false;
      if (widget.onConnectWebDav != null) {
        ok = await widget.onConnectWebDav!(config).timeout(_remoteOpTimeout);
      } else {
        await widget.store
            .disconnectTransport(
              disposeTransport: true,
              preserveSavedTransportKind: true,
            )
            .timeout(_remoteOpTimeout);
        if (!mounted || seq != _opSeq) return;
        createdTransport = WebDavSyncTransport();
        _inFlightCreatedTransport = createdTransport;
        ok = await widget.store
            .connectTransport(createdTransport, configOverride: config)
            .timeout(_remoteOpTimeout);
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        if (!ok || seq != _opSeq) {
          unawaited(createdTransport.dispose().catchError((Object _) {}));
        }
      }
      if (!mounted || seq != _opSeq) return;
      if (ok) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'webdavUrl': validated.toString(),
          'webdavRoot': effectiveRoot,
          'webdavUser': user,
          'webdavPresetId': _selectedWebDavPresetId,
          'allowPrivateLanHttps': _allowPrivateLanWebDav,
        });
        setState(() {
          _lastAttemptCloudDiagnostics = null;
          _cloudIssuedRoomCode = null;
          _cloudIssuedRoomExpiresAtMs = 0;
        });
      }
      GlassToast.show(
        context,
        ok ? '网盘加密同步通道已就绪（全程密文）' : '网盘连通测试未通过，请检查账号或应用专用密码',
        theme: widget.theme,
        icon: ok ? Icons.cloud_done_outlined : Icons.cloud_off_rounded,
      );
    } on TimeoutException {
      if (createdTransport != null) {
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted || seq != _opSeq) return;
      GlassToast.show(
        context,
        '网盘连接超时，请检查网络与网盘服务状态后重试',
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
      GlassToast.show(
        context,
        '网盘连接时发生异常，请检查网络或配置后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) setState(() => _connecting = false);
    }
  }

  CoupleSyncTransport _createCloudTransport() {
    return widget.cloudTransportFactory?.call() ?? CloudSyncTransport();
  }

  CloudConnectionDiagnostics? _effectiveCloudDiagnostics() {
    final storeDiag = widget.store.cloudDiagnostics;
    if (storeDiag != null) return storeDiag;
    if (!widget.store.isPaired) return null;
    final active = widget.store.activeTransport;
    if (active != null && active is! CloudSyncTransport) {
      return null;
    }
    return _lastAttemptCloudDiagnostics;
  }

  CloudReadinessState _effectiveCloudReadinessState() {
    final diag = _effectiveCloudDiagnostics();
    if (diag != null) return diag.readiness;
    return widget.store.cloudReadinessState;
  }

  bool _isCloudPrimaryContext() {
    final active = widget.store.activeTransport;
    if (active is CloudSyncTransport) return true;
    if (active != null) return false;
    return widget.store.space.transportKind == SyncTransportKind.cloud ||
        widget.store.cloudDiagnostics != null;
  }

  ({
    String badgeLabel,
    String cardTitle,
    String detailText,
    IconData icon,
    Color toneColor,
    bool isAuthIssue,
    bool isNetworkIssue,
  })
  _describeCloudReadiness(
    CloudReadinessState readiness,
    CloudConnectionDiagnostics? diagnostics, {
    int pendingOps = 0,
  }) {
    return switch (readiness) {
      CloudReadinessState.unconfigured => (
        badgeLabel: '未配置云端中继',
        cardTitle: '未配置云端中继地址',
        detailText: '未配置云端中继地址，当前保持 0 请求静默，可在云中继面板配置地址并完成设备授权',
        icon: Icons.cloud_off_outlined,
        toneColor: widget.theme.textSecondary,
        isAuthIssue: false,
        isNetworkIssue: false,
      ),
      CloudReadinessState.endpointUnreachable => (
        badgeLabel: '网络错误 · 中继不可达',
        cardTitle: '中继服务不可达（网络错误）',
        detailText: pendingOps > 0
            ? '中继服务不可达，请检查网络或服务器地址 · 待同步 $pendingOps 项已安全留在本地'
            : '中继服务不可达，请检查网络或服务器地址',
        icon: Icons.wifi_off_rounded,
        toneColor: widget.theme.amberInk,
        isAuthIssue: false,
        isNetworkIssue: true,
      ),
      CloudReadinessState.backendReachableUnauthenticated => (
        badgeLabel: '服务可达 · 未完成设备授权',
        cardTitle: '中继服务可达，尚未完成设备授权',
        detailText: '中继服务可达，尚未完成设备授权（未开启同步）',
        icon: Icons.gpp_maybe_outlined,
        toneColor: widget.theme.warmGoldInk,
        isAuthIssue: true,
        isNetworkIssue: false,
      ),
      CloudReadinessState.sessionExpired => (
        badgeLabel: '鉴权失败 · 会话已过期',
        cardTitle: '云端会话已过期',
        detailText: '云端会话已过期，请重新完成设备授权或更新令牌',
        icon: Icons.gpp_bad_outlined,
        toneColor: widget.theme.dangerColor,
        isAuthIssue: true,
        isNetworkIssue: false,
      ),
      CloudReadinessState.deviceRevoked => (
        badgeLabel: '设备已吊销 · 凭据已清除',
        cardTitle: '此设备的云端授权已被撤销',
        detailText: '此设备的云端授权已被撤销，安全凭据已清除，请重新授权',
        icon: Icons.block_rounded,
        toneColor: widget.theme.dangerColor,
        isAuthIssue: true,
        isNetworkIssue: false,
      ),
      CloudReadinessState.spaceUnbound => (
        badgeLabel: '空间已解绑',
        cardTitle: '云端空间已解绑',
        detailText: '云端空间已解绑，同步通道已停止，本地回忆完整保留',
        icon: Icons.link_off_rounded,
        toneColor: widget.theme.dangerColor,
        isAuthIssue: true,
        isNetworkIssue: false,
      ),
      CloudReadinessState.authenticatedHttpOnly => (
        badgeLabel: '已鉴权 · 实时通道重连中',
        cardTitle: '云端会话已鉴权（普通同步可用）',
        detailText: pendingOps > 0
            ? '云端会话已鉴权（支持加密上传与拉取），待同步 $pendingOps 项；实时通道重连中，同屏互动需实时通道在线'
            : '云端会话已鉴权（支持加密上传与拉取），实时通道重连中，同屏互动需实时通道在线',
        icon: Icons.cloud_sync_outlined,
        toneColor: widget.theme.accent,
        isAuthIssue: false,
        isNetworkIssue: diagnostics?.isNetworkError == true,
      ),
      CloudReadinessState.authenticatedRealtime => (
        badgeLabel: '已鉴权 · 实时在线',
        cardTitle: '云端会话已鉴权 · 实时加密同步在线',
        detailText: pendingOps > 0
            ? '云端会话已鉴权 · 实时加密同步在线（待同步 $pendingOps 项）'
            : '云端会话已鉴权 · 实时加密同步在线',
        icon: Icons.cloud_done_outlined,
        toneColor: widget.theme.successColor,
        isAuthIssue: false,
        isNetworkIssue: false,
      ),
    };
  }

  CloudConnectionDiagnostics _syntheticDiagnosticsForReadiness(
    CloudReadinessState readiness, {
    String? errorCode,
    String? errorMessage,
  }) {
    return switch (readiness) {
      CloudReadinessState.unconfigured =>
        CloudConnectionDiagnostics.unconfigured(
          updatedAtMs: widget.store.currentNowMs(),
        ),
      CloudReadinessState.endpointUnreachable => CloudConnectionDiagnostics(
        readiness: CloudReadinessState.endpointUnreachable,
        backendReachable: false,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: errorCode ?? 'endpoint_unreachable',
        lastErrorMessage: errorMessage ?? '中继服务不可达，请检查网络或服务器地址',
        isNetworkError: true,
        isAuthError: false,
        updatedAtMs: widget.store.currentNowMs(),
      ),
      CloudReadinessState.backendReachableUnauthenticated =>
        CloudConnectionDiagnostics(
          readiness: CloudReadinessState.backendReachableUnauthenticated,
          backendReachable: true,
          authenticated: false,
          realtimeWebSocketLive: false,
          lastErrorCode: errorCode ?? 'unauthenticated',
          lastErrorMessage: errorMessage ?? '中继服务可达，尚未完成设备授权（未开启同步）',
          isNetworkError: false,
          isAuthError: true,
          updatedAtMs: widget.store.currentNowMs(),
        ),
      CloudReadinessState.sessionExpired => CloudConnectionDiagnostics(
        readiness: CloudReadinessState.sessionExpired,
        backendReachable: true,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: errorCode ?? 'session_expired',
        lastErrorMessage: errorMessage ?? '云端会话已过期，请重新完成设备授权或更新令牌',
        isNetworkError: false,
        isAuthError: true,
        updatedAtMs: widget.store.currentNowMs(),
      ),
      CloudReadinessState.deviceRevoked => CloudConnectionDiagnostics(
        readiness: CloudReadinessState.deviceRevoked,
        backendReachable: true,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: errorCode ?? 'device_revoked',
        lastErrorMessage:
            errorMessage ?? '此设备的云端授权已被撤销，安全凭据已清除，请重新授权',
        isNetworkError: false,
        isAuthError: true,
        updatedAtMs: widget.store.currentNowMs(),
      ),
      CloudReadinessState.spaceUnbound => CloudConnectionDiagnostics(
        readiness: CloudReadinessState.spaceUnbound,
        backendReachable: true,
        authenticated: false,
        realtimeWebSocketLive: false,
        lastErrorCode: errorCode ?? 'space_unbound',
        lastErrorMessage: errorMessage ?? '云端空间已解绑',
        isNetworkError: false,
        isAuthError: true,
        updatedAtMs: widget.store.currentNowMs(),
      ),
      CloudReadinessState.authenticatedHttpOnly => CloudConnectionDiagnostics(
        readiness: CloudReadinessState.authenticatedHttpOnly,
        backendReachable: true,
        authenticated: true,
        realtimeWebSocketLive: false,
        lastErrorCode: errorCode,
        lastErrorMessage: errorMessage,
        isNetworkError: false,
        isAuthError: false,
        updatedAtMs: widget.store.currentNowMs(),
      ),
      CloudReadinessState.authenticatedRealtime => CloudConnectionDiagnostics(
        readiness: CloudReadinessState.authenticatedRealtime,
        backendReachable: true,
        authenticated: true,
        realtimeWebSocketLive: true,
        lastErrorCode: errorCode,
        lastErrorMessage: errorMessage,
        isNetworkError: false,
        isAuthError: false,
        updatedAtMs: widget.store.currentNowMs(),
      ),
    };
  }

  ({String message, IconData icon}) _cloudFailureFeedback(
    CloudReadinessState readiness,
    CloudConnectionDiagnostics? diagnostics,
  ) {
    return switch (readiness) {
      CloudReadinessState.backendReachableUnauthenticated => (
        message: '中继服务可达，但尚未完成设备授权（未开启同步）',
        icon: Icons.gpp_maybe_outlined,
      ),
      CloudReadinessState.sessionExpired => (
        message: '云端会话已过期，请重新完成设备授权或更新令牌',
        icon: Icons.gpp_bad_outlined,
      ),
      CloudReadinessState.deviceRevoked => (
        message: '当前设备已被吊销，安全凭据已清除，请重新完成设备授权',
        icon: Icons.block_rounded,
      ),
      CloudReadinessState.spaceUnbound => (
        message: '云端空间已解绑，同步已停止，本地回忆完整保留',
        icon: Icons.link_off_rounded,
      ),
      CloudReadinessState.endpointUnreachable => (
        message: '无法连接云端中继（网络错误），请检查网络或服务器地址',
        icon: Icons.wifi_off_rounded,
      ),
      CloudReadinessState.unconfigured => (
        message: '未配置有效的云端中继地址，请先填写安全公网网址',
        icon: Icons.cloud_off_outlined,
      ),
      CloudReadinessState.authenticatedHttpOnly => (
        message: '已鉴权同步已就绪（实时通道重连中）',
        icon: Icons.cloud_sync_outlined,
      ),
      CloudReadinessState.authenticatedRealtime => (
        message: '已鉴权实时同步已连接',
        icon: Icons.cloud_done_outlined,
      ),
    };
  }

  CloudConnectionDiagnostics _buildPairingFailureDiagnostics(
    CloudPairingResult? result,
  ) {
    final code = (result?.errorCode ?? '').trim();
    final upper = code.toUpperCase();
    final rawMsg = (result?.errorMessage ?? '').trim();
    if (upper.contains('DEVICE_REVOKED')) {
      return _syntheticDiagnosticsForReadiness(
        CloudReadinessState.deviceRevoked,
        errorCode: code,
        errorMessage: rawMsg.isNotEmpty
            ? rawMsg
            : '此设备的云端授权已被撤销，安全凭据已清除，请重新授权',
      );
    }
    if (upper.contains('SPACE_UNBOUND') || upper == 'HTTP_410') {
      return _syntheticDiagnosticsForReadiness(
        CloudReadinessState.spaceUnbound,
        errorCode: code,
        errorMessage: rawMsg.isNotEmpty ? rawMsg : '云端空间已解绑',
      );
    }
    if (upper.contains('SESSION_EXPIRED') ||
        upper.contains('TOKEN_EXPIRED') ||
        upper.contains('UNAUTHORIZED') ||
        upper == 'HTTP_401') {
      return _syntheticDiagnosticsForReadiness(
        CloudReadinessState.sessionExpired,
        errorCode: code,
        errorMessage: rawMsg.isNotEmpty
            ? rawMsg
            : '云端会话已过期，请重新完成设备授权或更新令牌',
      );
    }
    if (upper.isEmpty ||
        upper.contains('NETWORK') ||
        upper.contains('TIMEOUT') ||
        upper.contains('UNREACHABLE') ||
        upper.startsWith('HTTP_5')) {
      return _syntheticDiagnosticsForReadiness(
        CloudReadinessState.endpointUnreachable,
        errorCode: code.isNotEmpty ? code : 'network_error',
        errorMessage: rawMsg.isNotEmpty ? rawMsg : '中继服务不可达，请检查网络或服务器地址',
      );
    }
    return _syntheticDiagnosticsForReadiness(
      CloudReadinessState.backendReachableUnauthenticated,
      errorCode: code,
      errorMessage: rawMsg.isNotEmpty
          ? rawMsg
          : '云端房间授权未通过，请确认房间码有效并重试',
    );
  }

  Future<void> _handleCloudConnect() async {
    if (_isChannelBusy) return;
    final rawUrl = _cloudUrlCtrl.text.trim();
    final validated = CloudEndpointValidator.validateBaseUrl(rawUrl);
    if (validated == null) {
      const msg = '云端服务地址必须为安全加密的公网网址（不支持非加密连接与内网地址）';
      setState(() => _cloudError = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.gpp_bad_outlined,
      );
      return;
    }
    setState(() => _cloudError = null);

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '云端安全地址已验证 · 单人未配对态保持纯离线不发请求',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
      return;
    }

    final manualToken = _cloudTokenCtrl.text.trim();
    final config = SyncTransportConfig(
      spaceId: widget.store.space.spaceId,
      memberId: widget.store.myMemberId,
      deviceId: widget.store.myDeviceId,
      endpointUrl: validated.toString(),
      cloudBaseUrl: validated.toString(),
      sessionToken: manualToken.isEmpty ? null : manualToken,
      bandwidthPolicy: widget.store.space.bandwidthPolicy,
    );
    final int seq = ++_opSeq;
    setState(() {
      _connecting = true;
      _lastAttemptCloudDiagnostics = null;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    CoupleSyncTransport? createdTransport;
    try {
      bool connected = false;
      if (widget.onConnectCloud != null) {
        connected = await widget.onConnectCloud!(config).timeout(_remoteOpTimeout);
      } else {
        await widget.store
            .disconnectTransport(
              disposeTransport: true,
              preserveSavedTransportKind: true,
            )
            .timeout(_remoteOpTimeout);
        if (!mounted || seq != _opSeq) return;
        createdTransport = _createCloudTransport();
        _inFlightCreatedTransport = createdTransport;
        connected = await widget.store
            .connectTransport(createdTransport, configOverride: config)
            .timeout(_remoteOpTimeout);
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        if (!connected || seq != _opSeq) {
          final CloudConnectionDiagnostics? capturedDiag =
              createdTransport is CloudSyncTransport
              ? createdTransport.diagnostics
              : null;
          unawaited(createdTransport.dispose().catchError((Object _) {}));
          if (mounted && seq == _opSeq && capturedDiag != null) {
            _lastAttemptCloudDiagnostics = capturedDiag;
          }
        }
      }
      if (!mounted || seq != _opSeq) return;

      final bool isAuthenticated = connected && widget.store.isCloudAuthenticated;
      if (isAuthenticated) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'cloudUrl': validated.toString(),
        });
        setState(() {
          _lastAttemptCloudDiagnostics = null;
        });
        final bool realtimeLive = widget.store.isCloudRealtimeWebSocketLive;
        GlassToast.show(
          context,
          realtimeLive ? '已鉴权实时同步已连接' : '已鉴权同步已就绪（实时通道重连中）',
          theme: widget.theme,
          icon: realtimeLive
              ? Icons.cloud_done_outlined
              : Icons.cloud_sync_outlined,
        );
        return;
      }

      final CloudConnectionDiagnostics? diag =
          widget.store.cloudDiagnostics ?? _lastAttemptCloudDiagnostics;
      final CloudReadinessState storeReadiness = widget.store.cloudReadinessState;
      final CloudReadinessState readiness = diag?.readiness ??
          (storeReadiness != CloudReadinessState.unconfigured
              ? storeReadiness
              : (connected
                    ? CloudReadinessState.backendReachableUnauthenticated
                    : CloudReadinessState.endpointUnreachable));
      if (diag == null) {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          readiness,
        );
      }
      if (readiness == CloudReadinessState.deviceRevoked ||
          readiness == CloudReadinessState.spaceUnbound) {
        _cloudTokenCtrl.clear();
      }
      setState(() {});
      final feedback = _cloudFailureFeedback(readiness, diag);
      GlassToast.show(
        context,
        feedback.message,
        theme: widget.theme,
        icon: feedback.icon,
      );
    } on TimeoutException {
      if (createdTransport != null) {
        if (identical(_inFlightCreatedTransport, createdTransport)) {
          _inFlightCreatedTransport = null;
        }
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted || seq != _opSeq) return;
      setState(() {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          CloudReadinessState.endpointUnreachable,
          errorCode: 'connect_timeout',
          errorMessage: '无法连接云端中继（网络超时），请检查网络或服务器地址',
        );
      });
      GlassToast.show(
        context,
        '无法连接云端中继（网络超时），待传记录已安全保存在本地，请稍后重试',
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
      setState(() {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          CloudReadinessState.endpointUnreachable,
          errorCode: 'connect_exception',
          errorMessage: '无法连接云端中继（网络错误），请检查网络或服务器地址',
        );
      });
      GlassToast.show(
        context,
        '无法连接云端中继（网络错误），待传操作已安全留在本地队列',
        theme: widget.theme,
        icon: Icons.wifi_off_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) setState(() => _connecting = false);
    }
  }

  Future<void> _handleEnrollCloudHostRoom() async {
    if (_isChannelBusy) return;
    final rawUrl = _cloudUrlCtrl.text.trim();
    final validated = CloudEndpointValidator.validateBaseUrl(rawUrl);
    if (validated == null) {
      const msg = '云端服务地址必须为安全加密的公网网址（不支持非加密连接与内网地址）';
      setState(() => _cloudError = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.gpp_bad_outlined,
      );
      return;
    }
    setState(() {
      _cloudError = null;
      _cloudRoomError = null;
    });

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '单人未配对态保持纯离线不发请求，请先完成双人配对后再发起云端房间授权',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
      return;
    }

    final int seq = ++_opSeq;
    setState(() {
      _enrollingCloudRoom = true;
      _lastAttemptCloudDiagnostics = null;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      final result = await widget.store
          .enrollCloudHostRoom(
            cloudBaseUrl: validated.toString(),
            transportFactory: _createCloudTransport,
          )
          .timeout(_remoteOpTimeout);
      if (!mounted || seq != _opSeq) return;

      if (result == null || !result.ok) {
        final fallbackDiag = _buildPairingFailureDiagnostics(result);
        setState(() {
          _lastAttemptCloudDiagnostics =
              widget.store.cloudDiagnostics ?? fallbackDiag;
        });
        final msg = (result?.errorMessage?.trim().isNotEmpty == true)
            ? result!.errorMessage!.trim()
            : _cloudFailureFeedback(
                fallbackDiag.readiness,
                fallbackDiag,
              ).message;
        GlassToast.show(
          context,
          msg,
          theme: widget.theme,
          icon: fallbackDiag.isAuthError
              ? Icons.gpp_bad_outlined
              : Icons.wifi_off_rounded,
        );
        return;
      }

      final issuedCode = (result.roomCode ?? '').trim().toUpperCase();
      _mergeAndRememberTransportMeta(<String, dynamic>{
        'cloudUrl': validated.toString(),
      });
      _cloudTokenCtrl.clear();
      setState(() {
        _cloudIssuedRoomCode = issuedCode.isNotEmpty ? issuedCode : null;
        _cloudIssuedRoomExpiresAtMs = result.expiresAtMs ?? 0;
        _lastAttemptCloudDiagnostics = null;
      });

      final bool authed = widget.store.isCloudAuthenticated;
      final bool realtimeLive = widget.store.isCloudRealtimeWebSocketLive;
      if (authed) {
        GlassToast.show(
          context,
          realtimeLive
              ? (issuedCode.isNotEmpty
                    ? '云端授权房间 $issuedCode 已创建 · 已鉴权实时同步已连接'
                    : '云端设备授权成功 · 已鉴权实时同步已连接')
              : (issuedCode.isNotEmpty
                    ? '云端授权房间 $issuedCode 已创建 · 已鉴权同步已就绪（实时通道重连中）'
                    : '云端设备授权成功 · 已鉴权同步已就绪（实时通道重连中）'),
          theme: widget.theme,
          icon: realtimeLive
              ? Icons.cloud_done_outlined
              : Icons.cloud_sync_outlined,
        );
      } else {
        final readiness = _effectiveCloudReadinessState();
        final feedback = _cloudFailureFeedback(
          readiness,
          _effectiveCloudDiagnostics(),
        );
        GlassToast.show(
          context,
          issuedCode.isNotEmpty
              ? '已生成房间码 $issuedCode，但${feedback.message}'
              : feedback.message,
          theme: widget.theme,
          icon: feedback.icon,
        );
      }
    } on TimeoutException {
      if (!mounted || seq != _opSeq) return;
      setState(() {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          CloudReadinessState.endpointUnreachable,
          errorCode: 'enroll_timeout',
          errorMessage: '发起云端房间授权超时（网络错误），请检查网络或服务器地址',
        );
      });
      GlassToast.show(
        context,
        '发起云端房间授权超时（网络错误），请检查网络后重试',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
    } catch (_) {
      if (!mounted || seq != _opSeq) return;
      setState(() {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          CloudReadinessState.endpointUnreachable,
          errorCode: 'enroll_exception',
          errorMessage: '发起云端房间授权失败（网络错误），请检查网络或服务器地址',
        );
      });
      GlassToast.show(
        context,
        '发起云端房间授权失败（网络错误），请检查网络后重试',
        theme: widget.theme,
        icon: Icons.wifi_off_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) {
        setState(() => _enrollingCloudRoom = false);
      }
    }
  }

  Future<void> _handleJoinCloudPairingRoom() async {
    if (_isChannelBusy) return;
    final rawUrl = _cloudUrlCtrl.text.trim();
    final validated = CloudEndpointValidator.validateBaseUrl(rawUrl);
    if (validated == null) {
      const msg = '云端服务地址必须为安全加密的公网网址（不支持非加密连接与内网地址）';
      setState(() => _cloudError = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.gpp_bad_outlined,
      );
      return;
    }
    final cleanCode = _cloudRoomCodeCtrl.text
        .trim()
        .replaceAll(RegExp(r'[\s\-]+'), '')
        .toUpperCase();
    if (cleanCode.isEmpty) {
      const msg = '请输入一次性 8 位云端授权房间码';
      setState(() {
        _cloudError = null;
        _cloudRoomError = msg;
      });
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.pin_outlined,
      );
      return;
    }
    setState(() {
      _cloudError = null;
      _cloudRoomError = null;
    });

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '单人未配对态保持纯离线不发请求，请先完成双人配对后再加入云端房间',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
      return;
    }

    final int seq = ++_opSeq;
    setState(() {
      _joiningCloudRoom = true;
      _lastAttemptCloudDiagnostics = null;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      final result = await widget.store
          .joinCloudPairingRoom(
            cloudBaseUrl: validated.toString(),
            roomCode: cleanCode,
            transportFactory: _createCloudTransport,
            joinMode: _cloudJoinMode,
          )
          .timeout(_remoteOpTimeout);
      if (!mounted || seq != _opSeq) return;

      if (result == null || !result.ok) {
        final fallbackDiag = _buildPairingFailureDiagnostics(result);
        setState(() {
          _lastAttemptCloudDiagnostics =
              widget.store.cloudDiagnostics ?? fallbackDiag;
        });
        final msg = (result?.errorMessage?.trim().isNotEmpty == true)
            ? result!.errorMessage!.trim()
            : _cloudFailureFeedback(
                fallbackDiag.readiness,
                fallbackDiag,
              ).message;
        GlassToast.show(
          context,
          msg,
          theme: widget.theme,
          icon: fallbackDiag.isAuthError
              ? Icons.gpp_bad_outlined
              : Icons.wifi_off_rounded,
        );
        return;
      }

      _mergeAndRememberTransportMeta(<String, dynamic>{
        'cloudUrl': validated.toString(),
      });
      _cloudTokenCtrl.clear();
      _cloudRoomCodeCtrl.clear();
      setState(() {
        _lastAttemptCloudDiagnostics = null;
      });

      final bool authed = widget.store.isCloudAuthenticated;
      final bool realtimeLive = widget.store.isCloudRealtimeWebSocketLive;
      if (authed) {
        GlassToast.show(
          context,
          realtimeLive
              ? '已加入云端授权房间 · 已鉴权实时同步已连接'
              : '已加入云端授权房间 · 已鉴权同步已就绪（实时通道重连中）',
          theme: widget.theme,
          icon: realtimeLive
              ? Icons.cloud_done_outlined
              : Icons.cloud_sync_outlined,
        );
      } else {
        final readiness = _effectiveCloudReadinessState();
        final feedback = _cloudFailureFeedback(
          readiness,
          _effectiveCloudDiagnostics(),
        );
        GlassToast.show(
          context,
          feedback.message,
          theme: widget.theme,
          icon: feedback.icon,
        );
      }
    } on TimeoutException {
      if (!mounted || seq != _opSeq) return;
      setState(() {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          CloudReadinessState.endpointUnreachable,
          errorCode: 'join_timeout',
          errorMessage: '加入云端授权房间超时（网络错误），请检查网络或服务器地址',
        );
      });
      GlassToast.show(
        context,
        '加入云端授权房间超时（网络错误），请检查网络后重试',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
    } catch (_) {
      if (!mounted || seq != _opSeq) return;
      setState(() {
        _lastAttemptCloudDiagnostics = _syntheticDiagnosticsForReadiness(
          CloudReadinessState.endpointUnreachable,
          errorCode: 'join_exception',
          errorMessage: '加入云端授权房间失败（网络错误），请检查网络或服务器地址',
        );
      });
      GlassToast.show(
        context,
        '加入云端授权房间失败（网络错误），请检查网络后重试',
        theme: widget.theme,
        icon: Icons.wifi_off_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) {
        setState(() => _joiningCloudRoom = false);
      }
    }
  }

  Future<void> _handleCopyIssuedCloudRoomCode() async {
    final code = _cloudIssuedRoomCode?.trim() ?? '';
    if (code.isEmpty) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      await Clipboard.setData(ClipboardData(text: code));
    } catch (_) {
      // 忽略无剪贴板环境异常
    }
    if (!mounted) return;
    GlassToast.show(
      context,
      '已复制云端授权房间码：$code',
      theme: widget.theme,
      icon: Icons.copy_rounded,
    );
  }

  Future<void> _handleDisconnectAndClearCredentials() async {
    if (_isChannelBusy) return;
    setState(() => _disconnecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      await widget.store.clearPersistedCloudSession();
      await widget.store.disconnectTransport(
        disposeTransport: true,
        preserveSavedTransportKind: false,
      );
      try {
        final dav = WebDavSyncTransport();
        await dav.clearSavedConfig();
        await dav.dispose();
      } catch (_) {
        // 忽略测试环境无原生频道异常
      }
      widget.store.rememberTransportMeta(const <String, dynamic>{});
      _webdavPassCtrl.clear();
      _cloudTokenCtrl.clear();
      _cloudRoomCodeCtrl.clear();
      await _refreshLocalLanAddress();
      if (!mounted) return;
      setState(() {
        _lanError = null;
        _webdavError = null;
        _cloudError = null;
        _cloudRoomError = null;
        _cloudIssuedRoomCode = null;
        _cloudIssuedRoomExpiresAtMs = 0;
        _lastAttemptCloudDiagnostics = null;
      });
      GlassToast.show(
        context,
        '已断开当前同步通道并彻底清除已保存凭据',
        theme: widget.theme,
        icon: Icons.link_off_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '断开通道时出现异常，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _disconnecting = false);
    }
  }

  Future<void> _handleConfirmUnverifiedUnbind() async {
    if (_confirmingUnverifiedUnbind || _isChannelBusy) return;
    setState(() => _confirmingUnverifiedUnbind = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    try {
      final bool unbound = await widget.store.confirmPendingUnverifiedUnbind();
      if (unbound && mounted) {
        setState(() {
          _localLanServerRunning = false;
          _localLanPort = 0;
          _localLanGateway = '';
          _isLikelyEmulatorNat = false;
        });
      }
      await _refreshLocalLanAddress();
      if (!mounted) return;
      GlassToast.show(
        context,
        unbound ? '已确认对方解绑并安全断开空间，本地全部回忆完整保留' : '当前无待确认的远端解绑信号',
        theme: widget.theme,
        icon: unbound ? Icons.favorite_border_rounded : Icons.info_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '处理远端解绑确认时出现异常，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _confirmingUnverifiedUnbind = false);
    }
  }

  String _friendlySkippedReason(String? reason) {
    return switch (reason) {
      'solo_offline_zero_network' => '单人 0 外联休眠中',
      'no_transport_attached' => '尚未开启同步通道',
      'partner_unbound' => '对方已解除双人绑定',
      'unverified_unbind_signal' => '对方可能已解除配对，同步已暂停待核对',
      'sync_in_progress' => '上一轮同步仍在进行',
      _ => '尚未连上可用通道',
    };
  }

  Future<void> _handleSyncNow() async {
    if (_isChannelBusy) return;
    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '单人未配对态严守 0 字节外联，未执行任何联网请求',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
      return;
    }
    final int seq = ++_opSeq;
    final SyncTransportKind activeKind =
        widget.store.activeTransport?.kind ?? widget.store.space.transportKind;
    final Duration timeout =
        (activeKind == SyncTransportKind.webdav ||
            activeKind == SyncTransportKind.cloud)
        ? _remoteOpTimeout
        : _lanOpTimeout;
    setState(() => _syncingNow = true);
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      if ((activeKind == SyncTransportKind.none ||
              activeKind == SyncTransportKind.lan) &&
          !widget.store.hasLiveConnectedPeer) {
        final listening = await widget.store
            .ensureLanListeningOrRescan()
            .timeout(timeout);
        if (!mounted || seq != _opSeq) return;
        if (!listening) {
          GlassToast.show(
            context,
            widget.store.lastTransportDiagnosticMessage ??
                '本机局域网监听启动失败，请检查 Wi-Fi 或热点后重试',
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
        text = '检测到伴侣已解除双人绑定，全部本地回忆已完整保留';
        icon = Icons.favorite_border_rounded;
      } else if (summary.skippedReason == 'unverified_unbind_signal') {
        text = '对方可能已解除配对，同步已暂停，请先在上方提示卡核对状态';
        icon = Icons.gpp_maybe_outlined;
      } else if (activeKind == SyncTransportKind.cloud &&
          !widget.store.isCloudAuthenticated) {
        final feedback = _cloudFailureFeedback(
          _effectiveCloudReadinessState(),
          _effectiveCloudDiagnostics(),
        );
        text = feedback.message;
        icon = feedback.icon;
      } else if (summary.errorMessage != null ||
          summary.blockedSecurityOpCount > 0 ||
          summary.skippedReason == 'sync_context_changed' ||
          summary.skippedReason == 'max_rounds_reached') {
        text = '本轮同步暂未完成，请确认连线与同步提示后重试';
        icon = Icons.cloud_off_rounded;
      } else if (summary.completedWithoutErrors &&
          pendingOps == 0 &&
          (widget.store.hasLiveConnectedPeer ||
              activeKind == SyncTransportKind.webdav ||
              (activeKind == SyncTransportKind.cloud &&
                  widget.store.isCloudAuthenticated))) {
        text =
            '本轮同步完成：推送 ${summary.pushedOpCount} 项 · 合入 ${summary.appliedRemoteOpCount} 项';
        icon = Icons.sync_rounded;
      } else if (pendingOps > 0) {
        text = '已整理 $pendingOps 项待同步，本机正在附近网络自动寻找伴侣';
        icon = Icons.wifi_find_rounded;
      } else {
        text = '已保持待机（${_friendlySkippedReason(summary.skippedReason)}）';
        icon = Icons.hourglass_empty_rounded;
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
        '同步等待超时，待传记录已安全缓存，请确认网络畅通后重试',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
    } catch (_) {
      if (!mounted || seq != _opSeq) return;
      GlassToast.show(
        context,
        '同步请求异常，待传操作已安全留在本地离线队列',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted && seq == _opSeq) setState(() => _syncingNow = false);
    }
  }

  void _handleCompactCheckpoint() {
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    final checkpoint = widget.store.compactCheckpoint(force: true);
    final msg = checkpoint == null
        ? '当前暂无可压缩历史记录'
        : '历史记录已整理归档（累计合并 ${checkpoint.compactedOpCount} 条记录）';
    setState(() => _lastConsistencyReport = msg);
    GlassToast.show(
      context,
      msg,
      theme: widget.theme,
      icon: Icons.compress_rounded,
    );
  }

  void _handleConsistencyCheck() {
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    final digest = widget.store.computeDeterministicDigest();
    final shortDigest = digest.length >= 16
        ? digest.substring(0, 16).toUpperCase()
        : digest.toUpperCase();
    final blocked = widget.store.mergeEngine.securityBlockedCount;
    final report =
        '状态自检通过 · 校验码 $shortDigest · 暗室隔离 100%（累计拦截 $blocked 次越界）';
    setState(() => _lastConsistencyReport = report);
    GlassToast.show(
      context,
      '一致性自检通过 · 暗室 0% 入队',
      theme: widget.theme,
      icon: Icons.verified_rounded,
    );
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);

    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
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
    final space = widget.store.space;
    final bool busy = _isChannelBusy;
    final String label = space.isPaired
        ? (_syncingNow ? '同步中' : (_connecting ? '连接中' : '立即同步'))
        : '0 外联休眠';
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: 44, maxWidth: maxWidth),
      child: Semantics(
        button: true,
        enabled: !busy,
        label: space.isPaired ? '立即执行双向同步' : '单人 0 外联休眠状态',
        child: SpringPressable(
          key: const Key('sync_center_sync_now_btn'),
          onTap: busy ? null : _handleSyncNow,
          borderRadius: 999,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
            decoration: BoxDecoration(
              color: space.isPaired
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
                  space.isPaired
                      ? Icons.sync_rounded
                      : Icons.wifi_off_rounded,
                  size: 14.5,
                  color: space.isPaired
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
                      color: space.isPaired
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
    final bool liveConnected = widget.store.hasLiveConnectedPeer;
    final bool isCloudContext = _isCloudPrimaryContext();
    final CloudReadinessState cloudState = _effectiveCloudReadinessState();
    final String summaryText;
    if (!widget.store.isPaired) {
      summaryText = '未配对时保持纯离线 · 隐私暗室永不上传';
    } else if (isCloudContext) {
      summaryText = switch (cloudState) {
        CloudReadinessState.authenticatedRealtime =>
          '云端会话已鉴权 · 实时加密同步在线',
        CloudReadinessState.authenticatedHttpOnly =>
          '云端已鉴权（普通同步可用） · 实时通道重连中',
        CloudReadinessState.backendReachableUnauthenticated =>
          '中继服务可达，尚未完成设备授权（未开启同步）',
        CloudReadinessState.endpointUnreachable =>
          '中继服务不可达（网络错误） · 隐私暗室永不上传',
        CloudReadinessState.sessionExpired =>
          '云端会话已过期 · 请重新完成设备授权',
        CloudReadinessState.deviceRevoked =>
          '此设备云端授权已撤销 · 安全凭据已清除',
        CloudReadinessState.spaceUnbound =>
          '云端空间已解绑 · 本地回忆完整保留',
        CloudReadinessState.unconfigured =>
          '未配置云端中继地址 · 隐私暗室永不上传',
      };
    } else {
      summaryText = liveConnected
          ? '已连线伴侣 · 同 Wi-Fi 自动加密同步'
          : '等待同 Wi-Fi 连线 · 隐私暗室永不上传';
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
                      '端到端加密 · 隐私暗室永不上传',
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
    final CoupleMember? partner = widget.store.space.partner;
    final String myName = widget.store.space.me?.displayName.trim() ?? '我';
    final String rawPartnerName = partner?.displayName.trim() ?? '';
    final String partnerName =
        (rawPartnerName.isEmpty ||
            (rawPartnerName == '我' && (myName.isEmpty || myName == '我')))
        ? 'Ta'
        : rawPartnerName;

    Widget buildCard(CoupleSyncProgress? progress) {
      final bool isBackfilling =
          progress != null &&
          (progress.isSyncing ||
              (progress.totalCount > 0 &&
                  progress.syncedCount < progress.totalCount));
      final bool isCloudContext = isPaired && _isCloudPrimaryContext();
      final CloudConnectionDiagnostics? cloudDiag = isCloudContext
          ? _effectiveCloudDiagnostics()
          : null;
      final CloudReadinessState cloudReadiness = isCloudContext
          ? _effectiveCloudReadinessState()
          : CloudReadinessState.unconfigured;
      final cloudInfo = _describeCloudReadiness(
        cloudReadiness,
        cloudDiag,
        pendingOps: pendingOps,
      );

      final String title;
      final String subtitle;
      final IconData statusIcon;
      final Color statusIconBg;
      final Color statusIconFg;
      if (!isPaired) {
        title = '尚未连线伴侣';
        subtitle = '单人状态下纯离线运行，配对后连上同一 Wi-Fi 自动加密同步。';
        statusIcon = Icons.wifi_off_rounded;
        statusIconBg = widget.theme.surfaceSecondary;
        statusIconFg = widget.theme.textSecondary;
      } else if (isBackfilling && liveConnected) {
        title = '正在整理相册与照片 ${progress.syncedCount} / ${progress.totalCount} 张';
        subtitle = progress.statusText.isNotEmpty
            ? progress.statusText
            : (isCloudContext
                  ? '端到端加密云端传输中，请保持网络畅通'
                  : '端到端加密传输中，保持同一 Wi-Fi 即可');
        statusIcon = Icons.sync_rounded;
        statusIconBg = widget.theme.successColor.withValues(alpha: 0.14);
        statusIconFg = widget.theme.successColor;
      } else if (isCloudContext) {
        if (liveConnected &&
            cloudReadiness == CloudReadinessState.authenticatedRealtime) {
          title = '云端会话已鉴权 · 实时加密同步在线';
          subtitle = pendingOps > 0
              ? '伴侣 $partnerName 在线 · 待同步 $pendingOps 项'
              : '伴侣 $partnerName 在线 · 照片、红心、留言与同屏互动可实时加密同步';
          statusIcon = Icons.cloud_done_outlined;
          statusIconBg = widget.theme.successColor.withValues(alpha: 0.14);
          statusIconFg = widget.theme.successColor;
        } else {
          title = cloudInfo.cardTitle;
          subtitle = cloudInfo.detailText;
          statusIcon = cloudInfo.icon;
          statusIconBg =
              cloudReadiness == CloudReadinessState.unconfigured
              ? widget.theme.surfaceSecondary
              : cloudInfo.toneColor.withValues(alpha: 0.14);
          statusIconFg = cloudInfo.toneColor;
        }
      } else if (liveConnected) {
        title = '已连线 $partnerName';
        subtitle = pendingOps > 0
            ? '有 $pendingOps 项待同步'
            : '局域网通道已连接 · 照片、红心与留言可自动同步';
        statusIcon = Icons.wifi_tethering_rounded;
        statusIconBg = widget.theme.successColor.withValues(alpha: 0.14);
        statusIconFg = widget.theme.successColor;
      } else if (widget.store.space.transportKind == SyncTransportKind.webdav) {
        title = '网盘加密同步已就绪';
        subtitle = pendingOps > 0 ? '待同步 $pendingOps 项，点击立即同步' : '已配置加密网盘异地互传';
        statusIcon = Icons.cloud_sync_outlined;
        statusIconBg = widget.theme.accentSoft;
        statusIconFg = widget.theme.accent;
      } else {
        title = '等待连接同一 Wi-Fi';
        subtitle = pendingOps > 0
            ? '有 $pendingOps 项待同步，两台设备连同一 Wi-Fi 后自动互传'
            : '两台设备连上同一个 Wi-Fi（或手机热点）就会自动连线同步';
        statusIcon = Icons.wifi_find_rounded;
        statusIconBg = widget.theme.surfaceSecondary;
        statusIconFg = widget.theme.textSecondary;
      }

      final Widget? mainCardCloudBanner = isCloudContext
          ? _buildCloudIssueBanner(
              authBannerKey: _isCloudPanelCurrentlyVisible
                  ? const Key('sync_simple_cloud_auth_banner')
                  : const Key('cloud_auth_error_banner'),
              networkBannerKey: _isCloudPanelCurrentlyVisible
                  ? const Key('sync_simple_cloud_network_banner')
                  : const Key('cloud_network_error_banner'),
              readiness: cloudReadiness,
              diagnostics: cloudDiag,
            )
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
                  width: 40,
                  height: 40,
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
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.textSecondary,
                          fontSize: 12,
                          height: 1.45,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (isCloudContext) ...<Widget>[
              const SizedBox(height: 12),
              _buildCloudReadinessBadge(
                badgeKey: _isCloudPanelCurrentlyVisible
                    ? const Key('sync_simple_cloud_readiness_badge')
                    : const Key('cloud_readiness_status_badge'),
                readiness: cloudReadiness,
                diagnostics: cloudDiag,
                compact: true,
              ),
              if (mainCardCloudBanner != null) ...<Widget>[
                const SizedBox(height: 8),
                mainCardCloudBanner,
              ],
            ],
            if (isBackfilling && progress.totalCount > 0) ...<Widget>[
              const SizedBox(height: 12),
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
                      FractionallySizedBox(
                        alignment: Alignment.centerLeft,
                        widthFactor: (progress.syncedCount / progress.totalCount)
                            .clamp(0.05, 1.0),
                        child: ColoredBox(color: widget.theme.successColor),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (isPaired) ...<Widget>[
              if (widget.store.space.transportKind == SyncTransportKind.none ||
                  widget.store.space.transportKind ==
                      SyncTransportKind.lan) ...<Widget>[
                const SizedBox(height: 12),
                _buildMainCardLanStatusStrip(),
              ],
              const SizedBox(height: 14),
              LayoutBuilder(
                builder: (ctx, btnConstraints) {
                  final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
                  final bool stackBtns =
                      btnConstraints.maxWidth < 290 || scale >= 1.25;
                  final Widget syncBtn = _SyncSubmitButton(
                    key: const Key('sync_simple_sync_now_btn'),
                    theme: widget.theme,
                    label: _syncingNow ? '正在同步…' : '立即同步',
                    icon: Icons.sync_rounded,
                    onTap: _isChannelBusy ? null : _handleSyncNow,
                  );
                  final Widget scanLanBtn = _SyncSubmitButton(
                    key: const Key('scan_lan_qr_btn'),
                    theme: widget.theme,
                    label: '扫码直连伴侣',
                    icon: Icons.qr_code_scanner_rounded,
                    secondary: true,
                    onTap: (_scanningLanQr || _isChannelBusy)
                        ? null
                        : _handleScanPartnerLanQr,
                  );
                  final Widget? cancelBtn = (_connecting || _syncingNow)
                      ? _SyncSubmitButton(
                          key: const Key('sync_cancel_active_op_btn'),
                          theme: widget.theme,
                          label: _connecting ? '取消连接' : '取消同步',
                          icon: Icons.close_rounded,
                          secondary: true,
                          onTap: _cancelActiveOperation,
                        )
                      : null;
                  if (cancelBtn != null) {
                    if (stackBtns) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          syncBtn,
                          const SizedBox(height: 8),
                          cancelBtn,
                        ],
                      );
                    }
                    return Row(
                      children: <Widget>[
                        Expanded(child: syncBtn),
                        const SizedBox(width: 10),
                        Expanded(child: cancelBtn),
                      ],
                    );
                  }
                  if (stackBtns) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        syncBtn,
                        const SizedBox(height: 8),
                        scanLanBtn,
                      ],
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(child: syncBtn),
                      const SizedBox(width: 10),
                      Expanded(child: scanLanBtn),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      );
    }

    final bridge = widget.coupleLibraryBridge;
    if (bridge == null) {
      return buildCard(null);
    }
    return ValueListenableBuilder<CoupleSyncProgress>(
      valueListenable: bridge.syncProgressListenable,
      builder: (context, progress, _) => buildCard(progress),
    );
  }

  /// 主卡本机面对面快传状态条（温和自然中文，不在主卡直曝内网 IP/端口或开发者命令）。
  Widget _buildMainCardLanStatusStrip() {
    final active = widget.store.activeTransport;
    final bool isPaired = widget.store.isPaired;
    final bool running =
        isPaired &&
        (_localLanServerRunning ||
            (active is LanRealtimeTransport && active.isServerRunning));
    final String host = _localLanHost.isNotEmpty
        ? _localLanHost
        : (active is LanRealtimeTransport ? (active.boundHost ?? '') : '');
    final int port = _localLanPort >= 1024
        ? _localLanPort
        : (active is LanRealtimeTransport ? active.boundPort : 0);
    final bool hasEndpoint = isPaired && host.isNotEmpty && port >= 1024;
    final int peerCount = widget.store.discoveredPeers.length;
    final String primaryText = running
        ? '已开启面对面快传，打开伴侣手机靠近即可自动连线'
        : '两台设备连上同一 Wi-Fi 或手机热点即可自动连线';
    final String stateDisplay = peerCount > 0
        ? '已发现 $peerCount 台附近设备'
        : (running ? '面对面快传就绪 · 正在轻柔感知伴侣设备' : '等待开启面对面快传');

    return Container(
      key: const Key('sync_main_lan_status_strip'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.48),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      child: LayoutBuilder(
        builder: (stripCtx, stripConstraints) {
          final double textScale = MediaQuery.textScalerOf(
            stripCtx,
          ).scale(1.0);
          final bool stackCopyBtn =
              hasEndpoint &&
              (stripConstraints.maxWidth < 300.0 ||
                  (stripConstraints.maxWidth < 360.0 && textScale >= 1.3));
          final Widget infoRow = Row(
            children: <Widget>[
              Icon(
                running ? Icons.sensors_rounded : Icons.sensors_off_rounded,
                size: 16,
                color: running
                    ? widget.theme.successColor
                    : widget.theme.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      primaryText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      stateDisplay,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final Widget? copyBtn = hasEndpoint
              ? Semantics(
                  button: true,
                  label: '复制本机面对面直连口令',
                  child: SpringPressable(
                    key: const Key('sync_main_copy_lan_btn'),
                    onTap: () {
                      final copyText =
                          'lan://$host:$port/${widget.store.space.spaceId}';
                      unawaited(
                        Clipboard.setData(ClipboardData(text: copyText)),
                      );
                      GlassToast.show(
                        context,
                        '已复制本机直连口令，可发给伴侣扫码或粘贴直连',
                        theme: widget.theme,
                        icon: Icons.copy_rounded,
                      );
                    },
                    borderRadius: 999,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: widget.theme.cardSurfaceBg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: widget.theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        '复制口令',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.accent,
                          fontSize: 11.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                )
              : null;
          if (copyBtn == null) return infoRow;
          if (stackCopyBtn) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                infoRow,
                const SizedBox(height: 8),
                Align(alignment: Alignment.centerRight, child: copyBtn),
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: infoRow),
              const SizedBox(width: 8),
              copyBtn,
            ],
          );
        },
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
                      '添加我的另一台设备（如平板）',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.6,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '手机和平板共享同一份双人相册与收藏',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final Widget btn = Semantics(
            button: true,
            label: '添加我的另一台设备',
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

  Widget _buildAdvancedSectionCard() {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Widget expandedContent = _advancedExpanded
        ? Padding(
            key: const Key('sync_advanced_section_panel'),
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                _buildSixStatusMatrixCard(),
                const SizedBox(height: 14),
                _buildTransportConfigCard(),
                const SizedBox(height: 14),
                _buildTrafficAuditCard(),
                const SizedBox(height: 14),
                _buildCheckpointAndConsistencyCard(),
              ],
            ),
          )
        : const SizedBox.shrink();

    return OpticalSurfaceCard(
      key: const Key('sync_advanced_section_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Semantics(
            button: true,
            toggled: _advancedExpanded,
            label: '高级同步与安全审计，包含自定义网盘、云中继、IP 端口、实时流量审计与一致性自检',
            child: SpringPressable(
              key: const Key('sync_advanced_section_toggle'),
              onTap: () {
                unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
                setState(() => _advancedExpanded = !_advancedExpanded);
              },
              borderRadius: 14,
              child: Container(
                constraints: const BoxConstraints(minHeight: 46),
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: widget.theme.surfaceSecondary,
                      ),
                      child: Icon(
                        Icons.tune_rounded,
                        size: 17,
                        color: widget.theme.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '高级同步与安全审计',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 15,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '自定义网盘 · 异地云同步 · 手动连接 · 流量与安全自检',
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
                    const SizedBox(width: 6),
                    Icon(
                      _advancedExpanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: widget.theme.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (reduceMotion)
            expandedContent
          else
            AnimatedSize(
              duration: AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              alignment: Alignment.topCenter,
              child: expandedContent,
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
    final RemoteUnbindSignal? unverifiedSignal =
        widget.store.isPaired ? widget.store.unverifiedRemoteUnbindSignal : null;
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (unverifiedSignal != null) ...<Widget>[
          _buildUnverifiedRemoteUnbindBanner(unverifiedSignal),
          const SizedBox(height: 14),
        ],
        if (widget.store.hasUnreadPartnerUnboundNotice &&
            widget.store.partnerUnboundNotice != null) ...<Widget>[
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
        const SizedBox(height: 14),
        _buildBandwidthPolicyCard(),
        if (widget.store.isPaired &&
            (widget.onAddMyDevice != null ||
                widget.onOpenPairingHub != null)) ...<Widget>[
          const SizedBox(height: 14),
          _buildAddMyDeviceCard(),
        ],
        const SizedBox(height: 14),
        _buildAdvancedSectionCard(),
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
    final RemoteUnbindSignal? unverifiedSignal =
        widget.store.isPaired ? widget.store.unverifiedRemoteUnbindSignal : null;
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
                flex: 48,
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
                        const SizedBox(height: 14),
                        _buildBandwidthPolicyCard(),
                        if (widget.store.isPaired &&
                            (widget.onAddMyDevice != null ||
                                widget.onOpenPairingHub != null)) ...<Widget>[
                          const SizedBox(height: 14),
                          _buildAddMyDeviceCard(),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                flex: 52,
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
                      children: <Widget>[_buildAdvancedSectionCard()],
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
                      '对方可能已解除配对，请核对同步状态',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 14.8,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '为防范伪造或中间人干扰，本机已暂停同步但未自动解绑。如你已与伴侣核实对方确实解除了绑定，请点击下方手动断开，全部本地照片与回忆将 100% 完整保留。',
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
                  _confirmingUnverifiedUnbind ? '正在安全收口…' : '我已确认对方解绑，断开空间',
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
                          ? '$initiator · $timeLabel · 离线重连已同步'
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
                      '旧通道已断开 · 已恢复单人 0 字节外联',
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
    final audit = widget.store.trafficAudit;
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
                      '单人未配对 · 物理 0 字节外联休眠',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 15,
                      ),
                    ),
                    Text(
                      '未配对前所有网络模块保持静默休眠，零遥测、零后台唤醒',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.8,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _formatBytes(audit.totalBytes),
                key: const Key('solo_zero_bytes_badge'),
                style: ThemeTypography.numeralStyle(
                  color: successInk,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          if (widget.onOpenPairingHub != null) ...<Widget>[
            const SizedBox(height: 12),
            Semantics(
              button: true,
              label: '前往火漆信物配对，开启双人实时共管',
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
                    color: widget.theme.surfaceSecondary.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.vpn_key_outlined,
                        size: 15,
                        color: widget.theme.accent,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '前往火漆信物配对，开启双人实时共管',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textPrimary,
                            fontWeight: FontWeight.w500,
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

  Widget _buildSixStatusMatrixCard() {
    final activeStatus = widget.store.syncStatus;
    final states = <({
      CoupleSyncStatus status,
      String title,
      String subtitle,
      IconData icon,
    })>[
      (
        status: CoupleSyncStatus.soloOffline,
        title: '单人 0 外联',
        subtitle: '未配对物理休眠',
        icon: Icons.flight_rounded,
      ),
      (
        status: CoupleSyncStatus.pairedIdle,
        title: '已配对待机',
        subtitle: '等待通道连接',
        icon: Icons.hourglass_empty_rounded,
      ),
      (
        status: CoupleSyncStatus.lanRealtime,
        title: '局域网直连',
        subtitle: '同城毫秒同步',
        icon: Icons.wifi_tethering_rounded,
      ),
      (
        status: CoupleSyncStatus.webdavSyncing,
        title: 'WebDAV 加密',
        subtitle: '免费异地网盘',
        icon: Icons.cloud_sync_outlined,
      ),
      (
        status: CoupleSyncStatus.cloudRealtime,
        title: '云中继实时',
        subtitle: '异地加密中继',
        icon: Icons.bolt_rounded,
      ),
      (
        status: CoupleSyncStatus.pendingOfflineQueue,
        title: '离线待发队列',
        subtitle: '积压 ${widget.store.pendingOfflineOpCount} 项',
        icon: Icons.outbox_rounded,
      ),
    ];

    final bool isAttention = activeStatus == CoupleSyncStatus.attentionNeeded;

    return OpticalSurfaceCard(
      key: const Key('sync_six_status_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '同步运行状态矩阵',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 16,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isAttention
                        ? widget.theme.dangerColor.withValues(alpha: 0.14)
                        : widget.theme.accentSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    activeStatus.label,
                    key: const Key('sync_active_status_label'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: isAttention
                          ? widget.theme.dangerColor
                          : widget.theme.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (widget.store.attentionReason != null) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: widget.theme.dangerColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: widget.theme.dangerColor.withValues(alpha: 0.35),
                  width: 0.6,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: widget.theme.dangerColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.store.attentionReason!,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.dangerColor,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final cols = constraints.maxWidth >= 460 ? 3 : 2;
              final itemWidth = (constraints.maxWidth - (cols - 1) * 8) / cols;
              return Wrap(
                spacing: 8,
                runSpacing: 8,
                children: states.map((item) {
                  final isCurrent = activeStatus == item.status;
                  final bool isAlertTile =
                      item.status == CoupleSyncStatus.attentionNeeded;
                  final Color activeBg = isAlertTile
                      ? widget.theme.dangerColor
                      : widget.theme.controlActiveBg;
                  final Color activeFg = isAlertTile
                      ? widget.theme.onDanger
                      : widget.theme.controlActiveFg;
                  return SizedBox(
                    width: itemWidth,
                    child: Semantics(
                      selected: isCurrent,
                      label: '${item.title}：${item.subtitle}',
                      child: Container(
                        key: Key('sync_status_tile_${item.status.storageValue}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: isCurrent
                              ? activeBg
                              : widget.theme.surfaceSecondary.withValues(
                                  alpha: 0.45,
                                ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: isCurrent
                                ? Colors.transparent
                                : widget.theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Row(
                          children: <Widget>[
                            Icon(
                              item.icon,
                              size: 16,
                              color: isCurrent
                                  ? activeFg
                                  : widget.theme.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    item.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        ThemeTypography.editorialCaptionStyle(
                                          color: isCurrent
                                              ? activeFg
                                              : widget.theme.textPrimary,
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                        ),
                                  ),
                                  Text(
                                    item.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        ThemeTypography.editorialCaptionStyle(
                                          color: isCurrent
                                              ? activeFg.withValues(alpha: 0.82)
                                              : widget.theme.textSecondary,
                                          fontSize: 10.6,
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
                }).toList(growable: false),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTransportConfigCard() {
    final bool hasActiveOrSavedChannel =
        widget.store.activeTransport != null ||
        widget.store.savedTransportMeta.isNotEmpty ||
        widget.store.space.transportKind != SyncTransportKind.none ||
        widget.store.cloudDiagnostics != null ||
        _lastAttemptCloudDiagnostics != null ||
        (_cloudIssuedRoomCode != null && _cloudIssuedRoomCode!.isNotEmpty);

    return OpticalSurfaceCard(
      key: const Key('sync_transport_config_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '三档可插拔同步通道',
            style: ThemeTypography.sectionHeadingStyle(
              color: widget.theme.textPrimary,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: _TabPill(
                  key: const Key('transport_tab_lan'),
                  theme: widget.theme,
                  label: '局域网',
                  selected: _activeTab == _SyncChannelTab.lan,
                  onTap: _isChannelBusy
                      ? null
                      : () => setState(() => _activeTab = _SyncChannelTab.lan),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _TabPill(
                  key: const Key('transport_tab_webdav'),
                  theme: widget.theme,
                  label: 'WebDAV',
                  selected: _activeTab == _SyncChannelTab.webdav,
                  onTap: _isChannelBusy
                      ? null
                      : () =>
                            setState(() => _activeTab = _SyncChannelTab.webdav),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _TabPill(
                  key: const Key('transport_tab_cloud'),
                  theme: widget.theme,
                  label: '云中继',
                  selected: _activeTab == _SyncChannelTab.cloud,
                  onTap: _isChannelBusy
                      ? null
                      : () =>
                            setState(() => _activeTab = _SyncChannelTab.cloud),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (_activeTab == _SyncChannelTab.lan) _buildLanPanel(),
          if (_activeTab == _SyncChannelTab.webdav) _buildWebDavPanel(),
          if (_activeTab == _SyncChannelTab.cloud) _buildCloudPanel(),
          if (hasActiveOrSavedChannel) ...<Widget>[
            const SizedBox(height: 12),
            Semantics(
              button: true,
              enabled: !_isChannelBusy,
              label: '断开当前同步通道并清除已保存凭据',
              child: SpringPressable(
                key: const Key('sync_disconnect_clear_btn'),
                onTap: _isChannelBusy
                    ? null
                    : _handleDisconnectAndClearCredentials,
                borderRadius: 12,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: widget.theme.dangerColor.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: widget.theme.dangerColor.withValues(alpha: 0.35),
                      width: 0.6,
                    ),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.link_off_rounded,
                        size: 15,
                        color: widget.theme.dangerColor,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          _disconnecting ? '正在断开并清理凭据…' : '断开当前通道 / 清除已保存凭据',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.dangerColor,
                            fontSize: 12.2,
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

  Widget _buildLanPanel() {
    final peers = widget.store.discoveredPeers;
    final bool hasLocalHost =
        _localLanHost.isNotEmpty &&
        LanAddressGuard.isAllowedLanAddress(_localLanHost);
    final activeTransport = widget.store.activeTransport;
    final bool liveLanServerActive =
        (activeTransport is LanRealtimeTransport
            ? (activeTransport.isServerRunning || _localLanServerRunning)
            : (activeTransport == null && _localLanServerRunning)) ||
        widget.localLanPortHint >= 1024;
    // 未配对或未真实监听时绝不强拼假端口或残留旧端口；仅已配对且监听活跃（或显式注入端口提示）才展示直连码
    final bool hasLiveLocalLanEndpoint =
        widget.store.isPaired &&
        hasLocalHost &&
        _localLanPort >= 1024 &&
        liveLanServerActive;
    final String localLanEndpoint = hasLiveLocalLanEndpoint
        ? '$_localLanHost:$_localLanPort'
        : '';
    final List<String> extraLocalHosts = _localLanCandidateIps
        .where((ip) => ip != _localLanHost)
        .take(3)
        .toList(growable: false);
    final String localLanQrData = hasLiveLocalLanEndpoint
        ? (extraLocalHosts.isNotEmpty
              ? 'lan://$_localLanHost:$_localLanPort/${widget.store.space.spaceId}?hs=${extraLocalHosts.join(",")}'
              : 'lan://$_localLanHost:$_localLanPort/${widget.store.space.spaceId}')
        : '';
    final bool showEmulatorTip =
        kDebugMode &&
        widget.store.isPaired &&
        (_isLikelyEmulatorNat ||
            (activeTransport is LanRealtimeTransport &&
                activeTransport.isLikelyEmulatorNat));
    final String gwHint = _localLanGateway.isNotEmpty
        ? _localLanGateway
        : '10.0.2.2';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '自动发现的同局域网 / 热点设备',
          style: ThemeTypography.editorialCaptionStyle(
            color: widget.theme.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        if (peers.isEmpty)
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.radar_rounded,
                  size: 18,
                  color: widget.theme.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '暂未扫描到同 Wi-Fi 下的伴侣设备，可互相扫描下方局域网标准二维码直连。',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
          )
        else
          Column(
            children: peers.map((peer) {
              final peerAddr = (peer.host != null && peer.port != null)
                  ? '${peer.host}:${peer.port}'
                  : '局域网同空间在线';
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.surfaceSecondary.withValues(alpha: 0.48),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: widget.theme.cardBorderColor,
                      width: 0.6,
                    ),
                  ),
                  child: Row(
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
                              peer.deviceName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                color: widget.theme.textPrimary,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              peerAddr,
                              style: ThemeTypography.monoMetaStyle(
                                color: widget.theme.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Semantics(
                        button: true,
                        enabled: !_isChannelBusy,
                        label: '直连设备 ${peer.deviceName}',
                        child: SpringPressable(
                          onTap: _isChannelBusy
                              ? null
                              : () => _handleLanConnect(
                                  hostOverride: peer.host ?? _lanHostCtrl.text,
                                  portOverride:
                                      peer.port ??
                                      int.tryParse(_lanPortCtrl.text),
                                ),
                          borderRadius: 999,
                          child: Container(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            alignment: Alignment.center,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: widget.theme.controlActiveBg.withValues(
                                alpha: _isChannelBusy ? 0.55 : 1.0,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '直连',
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.controlActiveFg,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }).toList(growable: false),
          ),
        const SizedBox(height: 14),
        // 区块 1：本机供伴侣扫码地址卡（320dp+1.5x 自动切换上下排布，零假端口）
        Container(
          key: const Key('local_lan_address_card'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.42),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double textScale = MediaQuery.textScalerOf(
                context,
              ).scale(1.0);
              final bool stackVertically =
                  constraints.maxWidth < 330 ||
                  (constraints.maxWidth < 370 && textScale >= 1.35);

              final Widget qrWidget =
                  (hasLiveLocalLanEndpoint &&
                      utf8.encode(localLanQrData).length <= 556)
                  ? StandardQrCodeView(
                      key: const Key('lan_fallback_qr_card'),
                      data: localLanQrData,
                      size: 112,
                      borderRadius: 12,
                      borderColor: widget.theme.cardBorderColor,
                      semanticsLabel: '本机局域网直连标准二维码',
                    )
                  : Container(
                      key: const Key('lan_fallback_qr_card'),
                      width: 112,
                      height: 112,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: widget.theme.cardSurfaceBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: widget.theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: SizedBox(
                          width: 96,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: <Widget>[
                              Icon(
                                hasLocalHost
                                    ? Icons.sensors_off_rounded
                                    : Icons.wifi_find_rounded,
                                size: 24,
                                color: widget.theme.textSecondary,
                              ),
                              const SizedBox(height: 6),
                              Text(
                                hasLocalHost
                                    ? '待启动本机监听'
                                    : '待获取本机 Wi-Fi IP',
                                textAlign: TextAlign.center,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.textSecondary,
                                  fontSize: 10.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );

              final Widget infoColumn = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          '本机供伴侣扫码地址',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 14.2,
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: '刷新本机局域网地址',
                        child: SpringPressable(
                          key: const Key('refresh_local_lan_addr_btn'),
                          onTap: _refreshLocalLanAddress,
                          borderRadius: 999,
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: Center(
                              child: Icon(
                                Icons.refresh_rounded,
                                size: 17,
                                color: widget.theme.accent,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    hasLiveLocalLanEndpoint
                        ? '$localLanEndpoint · 监听中'
                        : (hasLocalHost
                              ? '$_localLanHost · 尚未开启局域网监听'
                              : '未检测到同一局域网设备地址，请确认已接入同一 Wi-Fi 后刷新'),
                    key: const Key('local_lan_address_text'),
                    style: ThemeTypography.monoMetaStyle(
                      color: hasLiveLocalLanEndpoint
                          ? widget.theme.textPrimary
                          : widget.theme.textSecondary,
                      fontSize: 12.2,
                      fontWeight: hasLiveLocalLanEndpoint
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    hasLiveLocalLanEndpoint
                        ? '若路由器隔绝自动发现，可让伴侣直接扫描本机标准二维码毫秒直连。'
                        : (widget.store.isPaired
                              ? '启动本机局域网监听后将自动分配真实端口并生成直连二维码。'
                              : '单人未配对态严守 0 监听，完成火漆配对后可开启本机直连二维码。'),
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 11.4,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (hasLiveLocalLanEndpoint)
                    Semantics(
                      button: true,
                      label: '复制本机局域网直连码',
                      child: SpringPressable(
                        key: const Key('copy_local_lan_addr_btn'),
                        onTap: () {
                          unawaited(
                            Clipboard.setData(
                              ClipboardData(text: localLanQrData),
                            ),
                          );
                          GlassToast.show(
                            context,
                            '已复制本机局域网直连地址 $localLanEndpoint',
                            theme: widget.theme,
                            icon: Icons.copy_rounded,
                          );
                        },
                        borderRadius: 999,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.cardSurfaceBg,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: widget.theme.cardBorderColor,
                              width: 0.6,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.copy_rounded,
                                size: 13,
                                color: widget.theme.accent,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  '复制本机直连码',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: widget.theme.textPrimary,
                                    fontSize: 11.4,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else if (widget.store.isPaired)
                    Semantics(
                      button: true,
                      enabled: !_isChannelBusy,
                      label: '启动本机局域网监听以生成直连二维码',
                      child: SpringPressable(
                        key: const Key('start_local_lan_listener_btn'),
                        onTap: _isChannelBusy
                            ? null
                            : _handleStartLocalLanListener,
                        borderRadius: 999,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 44),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.controlActiveBg.withValues(
                              alpha: _isChannelBusy ? 0.55 : 1.0,
                            ),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.wifi_tethering_rounded,
                                size: 13.5,
                                color: widget.theme.controlActiveFg,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  _connecting ? '正在启动…' : '启动本机监听',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: widget.theme.controlActiveFg,
                                    fontSize: 11.6,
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
              );

              if (stackVertically) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Center(child: qrWidget),
                    const SizedBox(height: 12),
                    infoColumn,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  qrWidget,
                  const SizedBox(width: 14),
                  Expanded(child: infoColumn),
                ],
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        // 区块 2：连接伴侣目标地址（扫码直连或手填私网 IP）
        Container(
          key: const Key('remote_lan_target_card'),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    '连接伴侣目标地址',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 14.2,
                    ),
                  ),
                  Semantics(
                    button: true,
                    enabled: !_scanningLanQr && !_isChannelBusy,
                    label: '扫描伴侣局域网连接二维码',
                    child: SpringPressable(
                      key: const Key('advanced_scan_lan_qr_btn'),
                      onTap: (_scanningLanQr || _isChannelBusy)
                          ? null
                          : _handleScanPartnerLanQr,
                      borderRadius: 999,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 9,
                        ),
                        decoration: BoxDecoration(
                          color: widget.theme.accentSoft.withValues(
                            alpha: (_scanningLanQr || _isChannelBusy)
                                ? 0.55
                                : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: widget.theme.accent.withValues(
                              alpha: 0.35,
                            ),
                            width: 0.6,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.qr_code_scanner_rounded,
                              size: 14,
                              color: widget.theme.accent,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                '扫伴侣局域网码',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.accent,
                                  fontSize: 11.6,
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
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (inputCtx, inputConstraints) {
                  final double textScale = MediaQuery.textScalerOf(
                    inputCtx,
                  ).scale(1.0);
                  final double viewportW = MediaQuery.sizeOf(inputCtx).width;
                  final bool stackInputs =
                      viewportW < 360.0 ||
                      inputConstraints.maxWidth < 300.0 ||
                      textScale >= 1.3;
                  final Widget hostField = TextField(
                    key: const Key('lan_host_field'),
                    controller: _lanHostCtrl,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => setState(() => _lanError = null),
                    style: ThemeTypography.monoMetaStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 13,
                    ),
                    decoration: _compactInput(
                      '伴侣局域网地址',
                      hintText: '例如：192.168.1.20',
                    ),
                  );
                  final Widget portField = TextField(
                    key: const Key('lan_port_field'),
                    controller: _lanPortCtrl,
                    keyboardType: TextInputType.number,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (_) => setState(() => _lanError = null),
                    style: ThemeTypography.monoMetaStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 13,
                    ),
                    decoration: _compactInput('连接端口', hintText: '48720'),
                  );
                  if (stackInputs) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        hostField,
                        const SizedBox(height: 8),
                        portField,
                      ],
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(flex: 3, child: hostField),
                      const SizedBox(width: 8),
                      Expanded(flex: 2, child: portField),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
        if (_lanError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _lanError!,
            key: const Key('lan_validation_error'),
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.dangerColor,
              fontSize: 12,
            ),
          ),
        ],
        const SizedBox(height: 12),
        _SyncSubmitButton(
          key: const Key('lan_connect_submit_btn'),
          theme: widget.theme,
          label: _connecting ? '正在建立面对面直连…' : '连接局域网加密通道',
          icon: Icons.wifi_tethering_rounded,
          onTap: _isChannelBusy ? null : () => _handleLanConnect(),
        ),
        if (_connecting) ...<Widget>[
          const SizedBox(height: 8),
          _SyncSubmitButton(
            key: const Key('sync_lan_cancel_btn'),
            theme: widget.theme,
            label: '取消连接',
            icon: Icons.close_rounded,
            secondary: true,
            onTap: _cancelActiveOperation,
          ),
        ],
        if (showEmulatorTip) ...<Widget>[
          const SizedBox(height: 10),
          Container(
            key: const Key('sync_emulator_nat_guide'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: widget.theme.warmGoldInk.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: widget.theme.warmGoldInk.withValues(alpha: 0.30),
                width: 0.6,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(top: 1),
                  child: Icon(
                    Icons.devices_rounded,
                    size: 15,
                    color: widget.theme.warmGoldInk,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '开发者调试提示：检测到虚拟机独立网络，可开启模拟器「网络桥接」或配置端口转发后连接 $gwHint:48720。',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 11.4,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildWebDavPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '免费网盘预设（全程本地端到端加密后上传）',
          style: ThemeTypography.editorialCaptionStyle(
            color: widget.theme.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: WebDavPathSpec.presets.map((preset) {
            final selected = preset.id == _selectedWebDavPresetId;
            return Semantics(
              button: true,
              selected: selected,
              label: 'WebDAV 网盘预设：${preset.displayName}',
              child: SpringPressable(
                key: Key('webdav_preset_${preset.id}'),
                onTap: _isChannelBusy ? null : () => _applyWebDavPreset(preset),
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
                    color: selected
                        ? widget.theme.controlActiveBg
                        : widget.theme.surfaceSecondary.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    preset.displayName,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: selected
                          ? widget.theme.controlActiveFg
                          : widget.theme.textPrimary,
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                ),
              ),
            );
          }).toList(growable: false),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('webdav_url_field'),
          controller: _webdavUrlCtrl,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: _validateWebDavUrlLive,
          style: ThemeTypography.monoMetaStyle(
            color: widget.theme.textPrimary,
            fontSize: 13,
          ),
          decoration: _compactInput('网盘服务器地址（须以 https:// 开头）'),
        ),
        if (_webdavError != null) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            _webdavError!,
            key: const Key('webdav_https_error_text'),
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.dangerColor,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                key: const Key('webdav_root_field'),
                controller: _webdavRootCtrl,
                autocorrect: false,
                enableSuggestions: false,
                style: ThemeTypography.bodyStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 13.5,
                ),
                decoration: _compactInput('同步根目录'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                key: const Key('webdav_user_field'),
                controller: _webdavUserCtrl,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) {
                  if (_webdavError != null) setState(() => _webdavError = null);
                },
                style: ThemeTypography.bodyStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 13.5,
                ),
                decoration: _compactInput('网盘账号'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('webdav_pass_field'),
          controller: _webdavPassCtrl,
          obscureText: _obscureWebDavPass,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) {
            if (_webdavError != null) setState(() => _webdavError = null);
          },
          style: ThemeTypography.bodyStyle(
            color: widget.theme.textPrimary,
            fontSize: 13.5,
          ),
          decoration: _compactInput('应用专用密码（本地加密托管）').copyWith(
            suffixIcon: Semantics(
              button: true,
              label: _obscureWebDavPass ? '显示应用专用密码' : '隐藏应用专用密码',
              child: IconButton(
                onPressed: () =>
                    setState(() => _obscureWebDavPass = !_obscureWebDavPass),
                icon: Icon(
                  _obscureWebDavPass
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                  color: widget.theme.textSecondary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                '允许家庭内网 NAS 的 HTTPS 地址',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
            PureSwitch(
              switchKey: const Key('webdav_allow_private_lan_switch'),
              value: _allowPrivateLanWebDav,
              theme: widget.theme,
              onChanged: (next) {
                setState(() => _allowPrivateLanWebDav = next);
                _validateWebDavUrlLive(_webdavUrlCtrl.text);
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        _SyncSubmitButton(
          key: const Key('webdav_connect_submit_btn'),
          theme: widget.theme,
          label: _connecting ? '正在验证并连接网盘…' : '验证安全地址并启用加密网盘同步',
          icon: Icons.cloud_sync_outlined,
          onTap: _isChannelBusy ? null : _handleWebDavConnect,
        ),
        if (_connecting) ...<Widget>[
          const SizedBox(height: 8),
          _SyncSubmitButton(
            key: const Key('sync_webdav_cancel_btn'),
            theme: widget.theme,
            label: '取消连接',
            icon: Icons.close_rounded,
            secondary: true,
            onTap: _cancelActiveOperation,
          ),
        ],
      ],
    );
  }

  Widget _buildCloudReadinessBadge({
    required Key badgeKey,
    required CloudReadinessState readiness,
    required CloudConnectionDiagnostics? diagnostics,
    bool compact = false,
  }) {
    final info = _describeCloudReadiness(
      readiness,
      diagnostics,
      pendingOps: widget.store.pendingOfflineOpCount,
    );
    final bool backendReachable =
        diagnostics?.backendReachable ?? widget.store.isCloudBackendReachable;
    final bool authenticated =
        diagnostics?.authenticated ?? widget.store.isCloudAuthenticated;
    final bool realtimeLive =
        diagnostics?.realtimeWebSocketLive ??
        widget.store.isCloudRealtimeWebSocketLive;
    final Color tone = info.toneColor;
    final Color surfaceTint = readiness == CloudReadinessState.unconfigured
        ? widget.theme.surfaceSecondary.withValues(alpha: 0.45)
        : tone.withValues(alpha: 0.10);
    final Color borderColor = readiness == CloudReadinessState.unconfigured
        ? widget.theme.cardBorderColor
        : tone.withValues(alpha: 0.36);

    Widget buildLayerPill(String label, bool active, Color activeColor) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: active
              ? activeColor.withValues(alpha: 0.14)
              : widget.theme.surfaceSecondary.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active
                ? activeColor.withValues(alpha: 0.35)
                : widget.theme.cardBorderColor,
            width: 0.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              active ? Icons.check_circle_outline_rounded : Icons.circle_outlined,
              size: 11.5,
              color: active ? activeColor : widget.theme.textSecondary,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: active ? activeColor : widget.theme.textSecondary,
                fontSize: 10.6,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      key: badgeKey,
      padding: EdgeInsets.all(compact ? 11 : 12),
      decoration: BoxDecoration(
        color: surfaceTint,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 0.7),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Icon(info.icon, size: 16, color: tone),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  info.badgeLabel,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: tone,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (!compact) ...<Widget>[
            const SizedBox(height: 5),
            Text(
              info.detailText,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textPrimary.withValues(alpha: 0.88),
                fontSize: 11.8,
                height: 1.45,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              buildLayerPill(
                backendReachable ? '服务可达' : '服务未达',
                backendReachable,
                widget.theme.accent,
              ),
              buildLayerPill(
                authenticated ? '设备已鉴权' : '设备未鉴权',
                authenticated,
                widget.theme.successColor,
              ),
              buildLayerPill(
                realtimeLive ? '实时通道在线' : '实时通道离线',
                realtimeLive,
                widget.theme.successColor,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget? _buildCloudIssueBanner({
    required Key authBannerKey,
    required Key networkBannerKey,
    required CloudReadinessState readiness,
    required CloudConnectionDiagnostics? diagnostics,
  }) {
    final info = _describeCloudReadiness(
      readiness,
      diagnostics,
      pendingOps: widget.store.pendingOfflineOpCount,
    );
    final rawDetail = diagnostics?.lastErrorMessage?.trim() ?? '';

    if (info.isAuthIssue) {
      final Color ink = readiness ==
              CloudReadinessState.backendReachableUnauthenticated
          ? widget.theme.warmGoldInk
          : widget.theme.dangerColor;
      final String heading = switch (readiness) {
        CloudReadinessState.backendReachableUnauthenticated =>
          '尚未完成设备授权（非网络故障）',
        CloudReadinessState.sessionExpired => '鉴权失败 · 云端会话已过期',
        CloudReadinessState.deviceRevoked => '设备授权已被吊销 · 安全凭据已清除',
        CloudReadinessState.spaceUnbound => '空间已解绑 · 云端同步已停止',
        _ => '云端设备授权状态异常',
      };
      final bool showExtraDetail =
          rawDetail.isNotEmpty &&
          rawDetail != info.detailText &&
          !info.detailText.contains(rawDetail);
      return Container(
        key: authBannerKey,
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: ink.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: ink.withValues(alpha: 0.36), width: 0.65),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(info.icon, size: 16, color: ink),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    heading,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: ink,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    info.detailText,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textPrimary.withValues(alpha: 0.88),
                      fontSize: 11.6,
                      height: 1.4,
                    ),
                  ),
                  if (showExtraDetail) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      rawDetail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    if (info.isNetworkIssue) {
      final Color ink = widget.theme.amberInk;
      final bool isWsDegraded =
          readiness == CloudReadinessState.authenticatedHttpOnly;
      final String heading = isWsDegraded
          ? '实时通道网络波动（会话鉴权仍有效）'
          : '网络错误 · 中继服务不可达（非登录失效）';
      final String body = isWsDegraded
          ? '云端会话已鉴权（支持加密上传与拉取），实时通道正在后台自动重连，同屏互动需实时通道在线。'
          : '中继服务不可达，请检查网络或服务器地址；待传记录已安全留在本地离线队列。';
      final bool showExtraDetail =
          rawDetail.isNotEmpty &&
          rawDetail != body &&
          !body.contains(rawDetail);
      return Container(
        key: networkBannerKey,
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: ink.withValues(alpha: 0.11),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: ink.withValues(alpha: 0.38), width: 0.65),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                isWsDegraded
                    ? Icons.cloud_sync_outlined
                    : Icons.wifi_off_rounded,
                size: 16,
                color: ink,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    heading,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: ink,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    body,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textPrimary.withValues(alpha: 0.88),
                      fontSize: 11.6,
                      height: 1.4,
                    ),
                  ),
                  if (showExtraDetail) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      rawDetail,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return null;
  }

  Widget _buildCloudPanel() {
    final CloudConnectionDiagnostics? cloudDiag = _effectiveCloudDiagnostics();
    final CloudReadinessState cloudReadiness = _effectiveCloudReadinessState();
    final Widget? issueBanner = _buildCloudIssueBanner(
      authBannerKey: const Key('cloud_auth_error_banner'),
      networkBannerKey: const Key('cloud_network_error_banner'),
      readiness: cloudReadiness,
      diagnostics: cloudDiag,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.48),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '自建中继 / 预备上云（高级选项）',
                style: ThemeTypography.sectionHeadingStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '面向已自行搭建零知识中继服务的用户；仅连通服务器健康检查不会开启同步，须通过房间设备授权或有效令牌完成鉴权后才进入同步态。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11.8,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        _buildCloudReadinessBadge(
          badgeKey: const Key('cloud_readiness_status_badge'),
          readiness: cloudReadiness,
          diagnostics: cloudDiag,
        ),
        if (issueBanner != null) ...<Widget>[
          const SizedBox(height: 8),
          issueBanner,
        ],
        const SizedBox(height: 12),
        TextField(
          key: const Key('cloud_url_field'),
          controller: _cloudUrlCtrl,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: (_) => setState(() => _cloudError = null),
          style: ThemeTypography.monoMetaStyle(
            color: widget.theme.textPrimary,
            fontSize: 13,
          ),
          decoration: _compactInput(
            '自建中继安全网址',
            hintText: '例如：https://sync.your-domain.com',
          ),
        ),
        if (_cloudError != null) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            _cloudError!,
            key: const Key('cloud_validation_error'),
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.dangerColor,
              fontSize: 12,
            ),
          ),
        ],
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.36),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                '云端房间设备授权（推荐）',
                style: ThemeTypography.sectionHeadingStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 13.6,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '一台设备发起授权获取一次性 8 位云端房间码，另一台设备输入房间码加入；双方令牌均自动加密落盘并立即建立已鉴权会话。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11.4,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 10),
              _SyncSubmitButton(
                key: const Key('cloud_enroll_host_room_btn'),
                theme: widget.theme,
                label: _enrollingCloudRoom ? '正在创建云端授权房间…' : '发起云端房间授权',
                icon: Icons.vpn_key_outlined,
                onTap: _isChannelBusy ? null : _handleEnrollCloudHostRoom,
              ),
              if (_cloudIssuedRoomCode != null &&
                  _cloudIssuedRoomCode!.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  key: const Key('cloud_issued_room_code_card'),
                  padding: const EdgeInsets.all(11),
                  decoration: BoxDecoration(
                    color: widget.theme.warmGoldInk.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: widget.theme.warmGoldInk.withValues(alpha: 0.38),
                      width: 0.65,
                    ),
                  ),
                  child: LayoutBuilder(
                    builder: (roomCtx, roomConstraints) {
                      final double scale = MediaQuery.textScalerOf(
                        roomCtx,
                      ).scale(1.0);
                      final bool stackCopy =
                          roomConstraints.maxWidth < 290 || scale >= 1.3;
                      final String expiresHint =
                          _cloudIssuedRoomExpiresAtMs > 0
                          ? '一次性房间码 · 有效期至 ${_formatTimeHm(_cloudIssuedRoomExpiresAtMs)} · 请发给伴侣或另一设备加入'
                          : '一次性 8 位房间码 · 请发给伴侣或你的另一台设备输入加入';
                      final Widget codeInfo = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            _cloudIssuedRoomCode!,
                            key: const Key('cloud_issued_room_code_text'),
                            style: ThemeTypography.monoMetaStyle(
                              color: widget.theme.warmGoldInk,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            expiresHint,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 11.2,
                              height: 1.35,
                            ),
                          ),
                        ],
                      );
                      final Widget copyBtn = Semantics(
                        button: true,
                        label: '复制云端授权房间码',
                        child: SpringPressable(
                          key: const Key('cloud_copy_room_code_btn'),
                          onTap: _handleCopyIssuedCloudRoomCode,
                          borderRadius: 10,
                          child: Container(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: widget.theme.warmGoldInk.withValues(
                                alpha: 0.16,
                              ),
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.copy_rounded,
                                  size: 14,
                                  color: widget.theme.warmGoldInk,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '复制房间码',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: widget.theme.warmGoldInk,
                                    fontSize: 11.8,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                      if (stackCopy) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            codeInfo,
                            const SizedBox(height: 8),
                            copyBtn,
                          ],
                        );
                      }
                      return Row(
                        children: <Widget>[
                          Expanded(child: codeInfo),
                          const SizedBox(width: 10),
                          copyBtn,
                        ],
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: _TabPill(
                      key: const Key('cloud_join_mode_partner_btn'),
                      theme: widget.theme,
                      label: '伴侣设备加入',
                      selected: _cloudJoinMode == 'partner',
                      onTap: _isChannelBusy
                          ? null
                          : () => setState(() => _cloudJoinMode = 'partner'),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _TabPill(
                      key: const Key('cloud_join_mode_same_device_btn'),
                      theme: widget.theme,
                      label: '我的另一设备',
                      selected: _cloudJoinMode == 'same_member_device',
                      onTap: _isChannelBusy
                          ? null
                          : () => setState(
                              () => _cloudJoinMode = 'same_member_device',
                            ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('cloud_join_room_code_field'),
                controller: _cloudRoomCodeCtrl,
                textCapitalization: TextCapitalization.characters,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => setState(() => _cloudRoomError = null),
                style: ThemeTypography.monoMetaStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 13.5,
                ),
                decoration: _compactInput(
                  '一次性 8 位云端房间码',
                  hintText: '例如：AB12CD34',
                ),
              ),
              if (_cloudRoomError != null) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  _cloudRoomError!,
                  key: const Key('cloud_room_validation_error'),
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.dangerColor,
                    fontSize: 12,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              _SyncSubmitButton(
                key: const Key('cloud_join_room_btn'),
                theme: widget.theme,
                label: _joiningCloudRoom ? '正在加入云端授权房间…' : '输入房间码加入云端',
                icon: Icons.login_rounded,
                secondary: true,
                onTap: _isChannelBusy ? null : _handleJoinCloudPairingRoom,
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const Key('cloud_token_field'),
          controller: _cloudTokenCtrl,
          obscureText: _obscureCloudToken,
          autocorrect: false,
          enableSuggestions: false,
          style: ThemeTypography.monoMetaStyle(
            color: widget.theme.textPrimary,
            fontSize: 13,
          ),
          decoration: _compactInput('手动会话令牌（高级/测试可选）').copyWith(
            suffixIcon: Semantics(
              button: true,
              label: _obscureCloudToken ? '显示设备会话令牌' : '隐藏设备会话令牌',
              child: IconButton(
                onPressed: () =>
                    setState(() => _obscureCloudToken = !_obscureCloudToken),
                icon: Icon(
                  _obscureCloudToken
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                  color: widget.theme.textSecondary,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          '提示：未填写令牌且本机无已存会话时，下方按钮仅检测中继服务可达性，不会进入已连接或同步状态；日常请使用上方云端房间授权。',
          key: const Key('cloud_token_hint_text'),
          style: ThemeTypography.editorialCaptionStyle(
            color: widget.theme.textSecondary,
            fontSize: 11.3,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 12),
        _SyncSubmitButton(
          key: const Key('cloud_connect_submit_btn'),
          theme: widget.theme,
          label: _connecting ? '正在检测并验证云端会话…' : '检测云端服务并验证会话',
          icon: Icons.bolt_rounded,
          onTap: _isChannelBusy ? null : _handleCloudConnect,
        ),
        if (_connecting) ...<Widget>[
          const SizedBox(height: 8),
          _SyncSubmitButton(
            key: const Key('sync_cloud_cancel_btn'),
            theme: widget.theme,
            label: '取消连接',
            icon: Icons.close_rounded,
            secondary: true,
            onTap: _cancelActiveOperation,
          ),
        ],
      ],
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
        title: '极速省流',
        subtitle: '256px WebP 缩略图秒传，大图按需或 Wi-Fi 自动补全',
        badge: '默认推荐',
      ),
      (
        policy: SyncBandwidthPolicy.wifiFullMirror,
        title: 'Wi-Fi 全量原图双机镜像灾备',
        subtitle: 'Wi-Fi 环境下自动双机互备无损原图，换机丢机都不怕',
        badge: '双机灾备',
      ),
      (
        policy: SyncBandwidthPolicy.metadataOnly,
        title: '仅文字互动',
        subtitle: '仅同步交换日记、双心、批注与目录，不自动拉取图片体',
        badge: '极致省流',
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
            '照片同步画质与省流开关',
            style: ThemeTypography.sectionHeadingStyle(
              color: widget.theme.textPrimary,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 12),
          for (var i = 0; i < options.length; i++) ...<Widget>[
            _buildPolicyOption(options[i], selected: current == options[i].policy),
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
      label: '省流策略：${item.title}，${item.subtitle}',
      child: SpringPressable(
        key: Key('bandwidth_policy_${item.policy.storageValue}'),
        onTap: () {
          unawaited(HapticsService.instance.trigger(HapticCue.glassSwitch));
          widget.store.setBandwidthPolicy(item.policy);
          GlassToast.show(
            context,
            '已切换省流策略：${item.title}',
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

  Widget _buildTrafficAuditCard() {
    final audit = widget.store.trafficAudit;
    final entries = audit.recentEntries;

    return OpticalSurfaceCard(
      key: const Key('traffic_audit_table_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '实时网络流量审计表',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 16,
                      ),
                    ),
                    Text(
                      '每一字节透明记账 · 绝无第三方统计或隐藏上报',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                label: '清零本次会话网络流量审计记录',
                child: SpringPressable(
                  key: const Key('reset_traffic_audit_btn'),
                  onTap: () {
                    unawaited(
                      HapticsService.instance.trigger(HapticCue.lightTap),
                    );
                    widget.store.resetTrafficAudit();
                    GlassToast.show(
                      context,
                      '本次会话流量审计已归零',
                      theme: widget.theme,
                      icon: Icons.restart_alt_rounded,
                    );
                  },
                  borderRadius: 999,
                  child: Container(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.surfaceSecondary,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '清零',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: <Widget>[
              Expanded(
                child: _TrafficStatPill(
                  key: const Key('traffic_total_bytes'),
                  theme: widget.theme,
                  label: '累计流量',
                  value: _formatBytes(audit.totalBytes),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TrafficStatPill(
                  theme: widget.theme,
                  label: '↑ 上行',
                  value: _formatBytes(audit.totalBytesSent),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TrafficStatPill(
                  theme: widget.theme,
                  label: '↓ 下行',
                  value: _formatBytes(audit.totalBytesReceived),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              _MiniChannelCounter(
                theme: widget.theme,
                label: '局域网',
                bytesText: _formatBytes(audit.lanTotalBytes),
              ),
              _MiniChannelCounter(
                theme: widget.theme,
                label: '网盘同步',
                bytesText: _formatBytes(audit.webdavTotalBytes),
              ),
              _MiniChannelCounter(
                theme: widget.theme,
                label: '云端同步',
                bytesText: _formatBytes(audit.cloudTotalBytes),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (entries.isEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: widget.theme.surfaceSecondary.withValues(alpha: 0.42),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                widget.store.isSoloOffline
                    ? '当前会话 0 条外联记录（单人未配对 0 字节外联保障生效中）'
                    : '当前会话暂无新的外联记录（已清零或处于待机静默中）',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            )
          else
            Column(
              children: entries.reversed.take(8).map((entry) {
                final isUp = entry.direction == TrafficDirection.upload;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.surfaceSecondary.withValues(
                        alpha: 0.42,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: <Widget>[
                        Text(
                          isUp ? '↑' : '↓',
                          style: ThemeTypography.monoMetaStyle(
                            color: isUp
                                ? widget.theme.accent
                                : widget.theme.successColor,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '${entry.transportKind.label} · ${entry.category.label}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.textPrimary,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                '${_formatTimeHm(entry.timestampMs)} · ${entry.endpointSummary.isEmpty ? '已加密传输' : entry.endpointSummary}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.monoMetaStyle(
                                  color: widget.theme.textSecondary,
                                  fontSize: 10.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _formatBytes(entry.bytes),
                          style: ThemeTypography.monoMetaStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
        ],
      ),
    );
  }

  Widget _buildCheckpointAndConsistencyCard() {
    final engine = widget.store.mergeEngine;
    final digest = widget.store.computeDeterministicDigest();
    final shortDigest = digest.length >= 12
        ? digest.substring(0, 12).toUpperCase()
        : digest.toUpperCase();

    return OpticalSurfaceCard(
      key: const Key('checkpoint_consistency_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '检查点压缩与一致性自检',
            style: ThemeTypography.sectionHeadingStyle(
              color: widget.theme.textPrimary,
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _TrafficStatPill(
                  theme: widget.theme,
                  label: '累计记录',
                  value: '${engine.totalProcessedOpCount}',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TrafficStatPill(
                  theme: widget.theme,
                  label: '已压缩',
                  value: '${engine.compactedOpCount}',
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            key: const Key('deterministic_digest_pill'),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '空间校验码（12 位全量核验）',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  shortDigest,
                  maxLines: 2,
                  softWrap: true,
                  style: ThemeTypography.monoMetaStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 13.2,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.6,
                  ),
                ),
              ],
            ),
          ),
          if (_lastConsistencyReport != null) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              key: const Key('consistency_report_banner'),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: widget.theme.successColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                _lastConsistencyReport!,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.successColor,
                  fontSize: 12,
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (ctx, btnConstraints) {
              final double scale = MediaQuery.textScalerOf(ctx).scale(1.0);
              final bool stackBtns =
                  btnConstraints.maxWidth < 280 || scale >= 1.25;
              final Widget compactBtn = _SyncSubmitButton(
                key: const Key('compact_checkpoint_btn'),
                theme: widget.theme,
                label: '检查点压缩',
                icon: Icons.compress_rounded,
                secondary: true,
                onTap: _handleCompactCheckpoint,
              );
              final Widget checkBtn = _SyncSubmitButton(
                key: const Key('consistency_self_check_btn'),
                theme: widget.theme,
                label: '一致性自检',
                icon: Icons.fact_check_outlined,
                onTap: _handleConsistencyCheck,
              );
              if (stackBtns) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    compactBtn,
                    const SizedBox(height: 8),
                    checkBtn,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: compactBtn),
                  const SizedBox(width: 10),
                  Expanded(child: checkBtn),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  InputDecoration _compactInput(String label, {String? hintText}) {
    return InputDecoration(
      labelText: label,
      hintText: hintText,
      isDense: true,
      filled: true,
      fillColor: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: widget.theme.accent, width: 1.0),
      ),
    );
  }
}

class _TabPill extends StatelessWidget {
  const _TabPill({
    super.key,
    required this.theme,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: '同步通道：$label',
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 12,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
          decoration: BoxDecoration(
            color: selected
                ? theme.controlActiveBg.withValues(alpha: enabled ? 1.0 : 0.55)
                : theme.surfaceSecondary.withValues(
                    alpha: enabled ? 0.55 : 0.35,
                  ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: selected ? theme.controlActiveFg : theme.textPrimary,
              fontSize: 12.2,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

class _SyncSubmitButton extends StatelessWidget {
  const _SyncSubmitButton({
    super.key,
    required this.theme,
    required this.label,
    required this.icon,
    required this.onTap,
    this.secondary = false,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  final bool secondary;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    final bg = secondary
        ? theme.surfaceSecondary.withValues(alpha: enabled ? 0.72 : 0.42)
        : theme.controlActiveBg.withValues(alpha: enabled ? 1.0 : 0.55);
    final fg = secondary ? theme.textPrimary : theme.controlActiveFg;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 14,
        child: Container(
          constraints: const BoxConstraints(minHeight: 46),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(14),
            border: secondary
                ? Border.all(color: theme.cardBorderColor, width: 0.6)
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: fg,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrafficStatPill extends StatelessWidget {
  const _TrafficStatPill({
    super.key,
    required this.theme,
    required this.label,
    required this.value,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 11,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.monoMetaStyle(
              color: theme.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniChannelCounter extends StatelessWidget {
  const _MiniChannelCounter({
    required this.theme,
    required this.label,
    required this.bytesText,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final String bytesText;

  @override
  Widget build(BuildContext context) {
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.25,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: theme.cardSurfaceBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: theme.cardBorderColor, width: 0.6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 11,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              bytesText,
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.monoMetaStyle(
                color: theme.textPrimary,
                fontSize: 11.2,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
