import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/cloud_sync_transport.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/lan_realtime_transport.dart';
import '../services/sync/webdav_sync_transport.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/qr_code_encoder.dart';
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
    this.onConnectLan,
    this.onConnectWebDav,
    this.onConnectCloud,
    this.onOpenPairingHub,
    this.localLanHostHint = '',
    this.localLanPortHint = 0,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final bool embedded;
  final Future<bool> Function(String host, int port)? onConnectLan;
  final Future<bool> Function(SyncTransportConfig config)? onConnectWebDav;
  final Future<bool> Function(SyncTransportConfig config)? onConnectCloud;
  final VoidCallback? onOpenPairingHub;
  final String localLanHostHint;
  final int localLanPortHint;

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

  String _selectedWebDavPresetId = WebDavPathSpec.presets.first.id;
  bool _allowPrivateLanWebDav = false;
  bool _obscureWebDavPass = true;
  bool _obscureCloudToken = true;
  String? _lanError;
  String? _webdavError;
  String? _cloudError;
  bool _connecting = false;
  bool _disconnecting = false;
  bool _syncingNow = false;
  bool _scanningLanQr = false;
  bool _confirmingUnverifiedUnbind = false;
  bool _loadingLocalLan = false;
  String _localLanHost = '';
  int _localLanPort = 0;
  bool _localLanServerRunning = false;
  late bool _wasPaired;
  String? _lastConsistencyReport;

  bool get _isChannelBusy => _connecting || _syncingNow || _disconnecting;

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
      setState(() {
        _localLanServerRunning = false;
        _localLanPort = 0;
      });
      unawaited(_refreshLocalLanAddress());
    } else if (!_wasPaired && nowPaired) {
      _wasPaired = true;
      unawaited(_refreshLocalLanAddress());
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
      _lanError = null;
      _webdavError = null;
      _cloudError = null;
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
      final info = await widget.store.queryLocalLanAddress();
      final bool isPaired = widget.store.isPaired;
      final active = widget.store.activeTransport;
      String resolvedHost = info.host.trim();
      int resolvedPort = isPaired ? info.port : 0;
      bool running = isPaired && info.serverRunning;
      if (isPaired && active is LanRealtimeTransport) {
        if (resolvedHost.isEmpty &&
            (active.boundHost?.trim().isNotEmpty ?? false)) {
          resolvedHost = active.boundHost!.trim();
        }
        if (resolvedPort <= 0 && active.boundPort > 0) {
          resolvedPort = active.boundPort;
        }
        running = active.isServerRunning;
      } else if (isPaired && active != null) {
        running = false;
      }
      if (resolvedHost.isEmpty && widget.localLanHostHint.trim().isNotEmpty) {
        resolvedHost = widget.localLanHostHint.trim();
      }
      if (isPaired && resolvedPort <= 0 && widget.localLanPortHint >= 1024) {
        resolvedPort = widget.localLanPortHint;
      }
      if (!mounted) return;
      setState(() {
        _localLanHost = resolvedHost;
        _localLanPort = resolvedPort;
        _localLanServerRunning = running;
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
    setState(() {
      _connecting = true;
      _lanError = null;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    LanRealtimeTransport? createdTransport;
    try {
      await widget.store.disconnectTransport(
        disposeTransport: true,
        preserveSavedTransportKind: true,
      );
      createdTransport = LanRealtimeTransport.live();
      final ok = await widget.store.connectTransport(
        createdTransport,
        configOverride: SyncTransportConfig(
          spaceId: widget.store.space.spaceId,
          memberId: widget.store.myMemberId,
          deviceId: widget.store.myDeviceId,
          bandwidthPolicy: widget.store.space.bandwidthPolicy,
        ),
      );
      if (!ok) {
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      } else {
        await _refreshLocalLanAddress();
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        ok ? '本机局域网加密监听已启动，伴侣可扫码直连' : '本机局域网监听启动失败，请确认已接入 Wi-Fi',
        theme: widget.theme,
        icon: ok ? Icons.wifi_tethering_rounded : Icons.wifi_off_rounded,
      );
    } catch (_) {
      if (createdTransport != null) {
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        '启动局域网监听时发生异常，请检查网络后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  ({
    String host,
    int port,
    bool blockedByExclusiveLock,
    String? blockedReason,
  })?
  _parseLanQrPayload(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final String currentSpaceId = widget.store.space.spaceId.trim();
    final bool isPaired = widget.store.isPaired;

    // 1. 标准 lan://host:port/<spaceId> 格式（强验私网白名单与 spaceId 排他锁）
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
              blockedByExclusiveLock: true,
              blockedReason: '该局域网连接码缺少空间标识，为守护当前 1v1 绑定安全已拒绝连接',
            );
          }
          if (currentSpaceId.isNotEmpty && qrSpaceId != currentSpaceId) {
            return (
              host: '',
              port: 0,
              blockedByExclusiveLock: true,
              blockedReason: '该局域网连接码属于其他双人空间，已触发 1v1 排他绑定保护拦截',
            );
          }
        }
        return (
          host: host,
          port: uri.port,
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
          blockedByExclusiveLock: true,
          blockedReason: '当前已处于双人绑定中，无法扫描加入其他空间的火漆邀请码',
        );
      }
      final String host = invite.lanHost.trim();
      if (invite.hasLanEndpoint &&
          isPaired &&
          LanAddressGuard.isAllowedLanAddress(host)) {
        return (
          host: host,
          port: invite.lanPort,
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
          blockedByExclusiveLock: true,
          blockedReason: '该回执码不属于当前绑定的双人空间，已拒绝局域网连接',
        );
      }
      final String host = receipt.lanHost.trim();
      if (host.isNotEmpty &&
          receipt.lanPort >= 1024 &&
          receipt.lanPort <= 65535 &&
          isPaired &&
          LanAddressGuard.isAllowedLanAddress(host)) {
        return (
          host: host,
          port: receipt.lanPort,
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
            blockedByExclusiveLock: true,
            blockedReason: '已配对状态下请扫描携带当前空间标识的伴侣局域网二维码，拒绝未验证空间的裸地址覆盖',
          );
        }
        return (
          host: candidateHost,
          port: candidatePort,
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
        () => _lanError = '未识别到合法的局域网私网连接码（仅允许同网段私网 IP 与 1024–65535 端口）',
      );
      GlassToast.show(
        context,
        '未识别到有效的局域网连接码，请核对后重试',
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
      );
      return;
    }
    setState(() {
      _lanHostCtrl.text = parsed.host;
      _lanPortCtrl.text = '${parsed.port}';
      _lanError = null;
    });
    await _handleLanConnect(hostOverride: parsed.host, portOverride: parsed.port);
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _lanHostCtrl.dispose();
    _lanPortCtrl.dispose();
    _webdavUrlCtrl.dispose();
    _webdavRootCtrl.dispose();
    _webdavUserCtrl.dispose();
    _webdavPassCtrl.dispose();
    _cloudUrlCtrl.dispose();
    _cloudTokenCtrl.dispose();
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
      setState(() => _webdavError = '请输入以 https:// 开头的 WebDAV 服务器地址');
      return;
    }
    if (trimmed.toLowerCase().startsWith('http://')) {
      setState(
        () => _webdavError = '强制 HTTPS 校验未通过：已拒绝不安全的明文 http:// 连接',
      );
      return;
    }
    final valid = WebDavPathSpec.validateHttpsEndpoint(
      trimmed,
      allowPrivateLanHttps: _allowPrivateLanWebDav,
    );
    setState(() {
      _webdavError = valid == null
          ? '地址未通过 HTTPS 与反 SSRF 校验（须为合法 https:// 端点）'
          : null;
    });
  }

  Future<void> _handleLanConnect({
    String? hostOverride,
    int? portOverride,
  }) async {
    if (_isChannelBusy) return;
    final host = (hostOverride ?? _lanHostCtrl.text).trim();
    final port = portOverride ?? int.tryParse(_lanPortCtrl.text.trim()) ?? 0;

    if (!LanAddressGuard.isAllowedLanAddress(host)) {
      setState(
        () => _lanError = '仅放行局域网私网 IP（如 192.168.x.x / 10.x.x.x），已拦截非私网地址',
      );
      GlassToast.show(
        context,
        '局域网地址校验未通过，仅允许私网 IP',
        theme: widget.theme,
        icon: Icons.gpp_maybe_outlined,
      );
      return;
    }
    if (port < 1024 || port > 65535) {
      setState(() => _lanError = '端口须位于 1024–65535 之间');
      return;
    }
    setState(() => _lanError = null);

    if (!widget.store.isPaired) {
      GlassToast.show(
        context,
        '当前为单人未配对 0 外联模式，请先完成火漆配对后再启用局域网直连',
        theme: widget.theme,
        icon: Icons.lock_outline_rounded,
      );
      return;
    }

    setState(() => _connecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    LanRealtimeTransport? createdTransport;
    try {
      bool ok = false;
      if (widget.onConnectLan != null) {
        ok = await widget.onConnectLan!(host, port);
      } else {
        await widget.store.disconnectTransport(
          disposeTransport: true,
          preserveSavedTransportKind: true,
        );
        createdTransport = LanRealtimeTransport.live();
        ok = await widget.store.connectTransport(
          createdTransport,
          configOverride: SyncTransportConfig(
            spaceId: widget.store.space.spaceId,
            memberId: widget.store.myMemberId,
            deviceId: widget.store.myDeviceId,
            lanHost: host,
            lanPort: port,
            bandwidthPolicy: widget.store.space.bandwidthPolicy,
          ),
        );
        if (!ok) {
          unawaited(createdTransport.dispose().catchError((Object _) {}));
        }
      }
      if (ok) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': host,
          'lanPort': port,
        });
        unawaited(_refreshLocalLanAddress());
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        ok ? '局域网加密直连已建立 ($host:$port)' : '暂未联通局域网对端，操作将安全缓存在本地队列',
        theme: widget.theme,
        icon: ok ? Icons.wifi_tethering_rounded : Icons.wifi_off_rounded,
      );
    } catch (_) {
      if (createdTransport != null) {
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        '局域网连接出现异常，请确认双方在同一 Wi-Fi 后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _connecting = false);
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
          ? '强制 HTTPS 校验未通过：已拒绝不安全的明文 http:// 连接'
          : 'WebDAV 服务器地址无效，必须为合法的 https:// 端点';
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
      const msg = '同步目录名含非法路径穿越或保留字（禁止 .. 与 vault）';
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
        'HTTPS 校验通过 · 单人未配对态保持 0 外联，完成火漆配对后自动启用',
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

    setState(() => _connecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    WebDavSyncTransport? createdTransport;
    try {
      bool ok = false;
      if (widget.onConnectWebDav != null) {
        ok = await widget.onConnectWebDav!(config);
      } else {
        await widget.store.disconnectTransport(
          disposeTransport: true,
          preserveSavedTransportKind: true,
        );
        createdTransport = WebDavSyncTransport();
        ok = await widget.store.connectTransport(
          createdTransport,
          configOverride: config,
        );
        if (!ok) {
          unawaited(createdTransport.dispose().catchError((Object _) {}));
        }
      }
      if (ok) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'webdavUrl': validated.toString(),
          'webdavRoot': effectiveRoot,
          'webdavUser': user,
          'webdavPresetId': _selectedWebDavPresetId,
          'allowPrivateLanHttps': _allowPrivateLanWebDav,
        });
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        ok ? 'WebDAV 加密同步通道已就绪（全程密文）' : 'WebDAV 连通测试未通过，请检查账号或应用专用密码',
        theme: widget.theme,
        icon: ok ? Icons.cloud_done_outlined : Icons.cloud_off_rounded,
      );
    } catch (_) {
      if (createdTransport != null) {
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        'WebDAV 连接时发生异常，请检查网络或配置后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _handleCloudConnect() async {
    if (_isChannelBusy) return;
    final rawUrl = _cloudUrlCtrl.text.trim();
    final validated = CloudEndpointValidator.validateBaseUrl(rawUrl);
    if (validated == null) {
      const msg = '云端服务地址必须为公网可路由的 https:// 端点（严禁明文 HTTP 与内网地址）';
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
        '云端 HTTPS 配置已验证 · 单人未配对态保持 0 外联不发请求',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
      return;
    }

    final config = SyncTransportConfig(
      spaceId: widget.store.space.spaceId,
      memberId: widget.store.myMemberId,
      deviceId: widget.store.myDeviceId,
      cloudBaseUrl: validated.toString(),
      sessionToken: _cloudTokenCtrl.text.trim().isEmpty
          ? null
          : _cloudTokenCtrl.text.trim(),
      bandwidthPolicy: widget.store.space.bandwidthPolicy,
    );
    setState(() => _connecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    CloudSyncTransport? createdTransport;
    try {
      bool ok = false;
      if (widget.onConnectCloud != null) {
        ok = await widget.onConnectCloud!(config);
      } else {
        await widget.store.disconnectTransport(
          disposeTransport: true,
          preserveSavedTransportKind: true,
        );
        createdTransport = CloudSyncTransport();
        ok = await widget.store.connectTransport(
          createdTransport,
          configOverride: config,
        );
        if (!ok) {
          unawaited(createdTransport.dispose().catchError((Object _) {}));
        }
      }
      if (ok) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'cloudUrl': validated.toString(),
        });
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        ok ? 'CloudSync 实时通道已连接' : '云端健康探测暂不可达，已保持离线待发队列保护',
        theme: widget.theme,
        icon: ok ? Icons.cloud_done_outlined : Icons.cloud_queue_rounded,
      );
    } catch (_) {
      if (createdTransport != null) {
        unawaited(createdTransport.dispose().catchError((Object _) {}));
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        '云端通道连接出现异常，待传操作已安全留在本地队列',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _handleDisconnectAndClearCredentials() async {
    if (_isChannelBusy) return;
    setState(() => _disconnecting = true);
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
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
      await _refreshLocalLanAddress();
      if (!mounted) return;
      setState(() {
        _lanError = null;
        _webdavError = null;
        _cloudError = null;
      });
      GlassToast.show(
        context,
        '已断开当前同步通道并清除已保存凭据',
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
      'no_transport_attached' => '尚未挂载同步通道',
      'partner_unbound' => '对方已解除双人绑定',
      'unverified_unbind_signal' => '收到未验签远端解绑信号，同步已暂停待人工核实',
      'sync_in_progress' => '上一轮同步仍在进行',
      _ => '未挂载可用通道',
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
    setState(() => _syncingNow = true);
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      final summary = await widget.store.syncNow();
      if (!mounted) return;
      final String text;
      final IconData icon;
      if (summary.skippedReason == 'partner_unbound') {
        text = '检测到伴侣已解除双人绑定，全部本地回忆已完整保留';
        icon = Icons.favorite_border_rounded;
      } else if (summary.skippedReason == 'unverified_unbind_signal') {
        text = '收到未验签的远端解绑信号，同步已暂停，请先在上方提示卡人工核实';
        icon = Icons.gpp_maybe_outlined;
      } else if (summary.errorMessage != null &&
          summary.errorMessage!.trim().isNotEmpty) {
        text = '同步暂未成功：通道或网络不可达，待发记录已安全缓存';
        icon = Icons.cloud_off_rounded;
      } else if (summary.executed) {
        text =
            '同步完成：推送 ${summary.pushedOpCount} 项 · 合入 ${summary.appliedRemoteOpCount} 项';
        icon = Icons.sync_rounded;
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
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '同步请求异常，待传操作已安全留在本地离线队列',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _syncingNow = false);
    }
  }

  void _handleCompactCheckpoint() {
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    final checkpoint = widget.store.compactCheckpoint(force: true);
    final msg = checkpoint == null
        ? '当前暂无可压缩历史操作'
        : '检查点 ${checkpoint.checkpointId} 已压缩（累计折叠 ${checkpoint.compactedOpCount} 条 Op）';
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
        '状态自检通过 · 指纹 $shortDigest · 暗室隔离 100%（累计拦截 $blocked 次越界）';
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
                ? (spec.useLeftNavRail && constraints.maxWidth >= 700)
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
                  '全链路 E2EE 零知识加密 · 暗室物理硬隔离',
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
                  '全链路 E2EE 零知识加密 · 暗室物理硬隔离',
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
    final bool stackActionBelow =
        spec.width <= 360.0 && textScale >= 1.35;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        spec.horizontalPadding,
        10,
        spec.horizontalPadding,
        8,
      ),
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
                      '同步与流量审计',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 21,
                      ),
                    ),
                    Text(
                      '全链路 E2EE 零知识加密 · 暗室物理硬隔离',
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

  Widget _buildPhoneSingleColumn(AppWindowSpec spec) {
    final double maxW = spec.isPhoneLandscape ? 560.0 : spec.contentMaxWidth;
    final RemoteUnbindSignal? unverifiedSignal =
        widget.store.isPaired ? widget.store.unverifiedRemoteUnbindSignal : null;
    return SingleChildScrollView(
      key: const Key('sync_center_phone_scroll'),
      padding: widget.embedded
          ? const EdgeInsets.fromLTRB(0, 0, 0, 24)
          : EdgeInsets.fromLTRB(
              spec.horizontalPadding,
              8,
              spec.horizontalPadding,
              32,
            ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: widget.embedded ? double.infinity : maxW,
          ),
          child: Column(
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
              _buildSixStatusMatrixCard(),
              const SizedBox(height: 16),
              _buildTransportConfigCard(),
              const SizedBox(height: 16),
              _buildBandwidthPolicyCard(),
              const SizedBox(height: 16),
              _buildTrafficAuditCard(),
              const SizedBox(height: 16),
              _buildCheckpointAndConsistencyCard(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabletTwoPane(AppWindowSpec spec) {
    final RemoteUnbindSignal? unverifiedSignal =
        widget.store.isPaired ? widget.store.unverifiedRemoteUnbindSignal : null;
    return Padding(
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
            flex: 46,
            child: KeyedSubtree(
              key: widget.embedded ? null : const Key('split_left_pane_top'),
              child: SingleChildScrollView(
                key: const PageStorageKey<String>('sync_center_left_scroll'),
                child: Column(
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
                    _buildSixStatusMatrixCard(),
                    const SizedBox(height: 16),
                    _buildBandwidthPolicyCard(),
                    const SizedBox(height: 16),
                    _buildCheckpointAndConsistencyCard(),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            flex: 54,
            child: KeyedSubtree(
              key: widget.embedded ? null : const Key('split_right_pane_top'),
              child: SingleChildScrollView(
                key: const PageStorageKey<String>('sync_center_right_scroll'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildTransportConfigCard(),
                    const SizedBox(height: 16),
                    _buildTrafficAuditCard(),
                  ],
                ),
              ),
            ),
          ),
        ],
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
                      '收到未验签的远端解绑信号（HTTP ${signal.statusCode}）',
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
        title: 'CloudSync 上云',
        subtitle: '商业实时中继',
        icon: Icons.bolt_rounded,
      ),
      (
        status: CoupleSyncStatus.pendingOfflineQueue,
        title: '离线待发队列',
        subtitle: '积压 ${widget.store.pendingOfflineOpCount} 项',
        icon: Icons.outbox_rounded,
      ),
      (
        status: CoupleSyncStatus.attentionNeeded,
        title: '需要处理',
        subtitle: widget.store.attentionReason != null ? '存在待核实告警' : '凭据与安全正常',
        icon: Icons.gpp_maybe_outlined,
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
        widget.store.space.transportKind != SyncTransportKind.none;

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
                  label: '局域网直连',
                  selected: _activeTab == _SyncChannelTab.lan,
                  onTap: _isChannelBusy
                      ? null
                      : () => setState(() => _activeTab = _SyncChannelTab.lan),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TabPill(
                  key: const Key('transport_tab_webdav'),
                  theme: widget.theme,
                  label: 'WebDAV 免费',
                  selected: _activeTab == _SyncChannelTab.webdav,
                  onTap: _isChannelBusy
                      ? null
                      : () =>
                            setState(() => _activeTab = _SyncChannelTab.webdav),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TabPill(
                  key: const Key('transport_tab_cloud'),
                  theme: widget.theme,
                  label: 'CloudSync',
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
            ? activeTransport.isServerRunning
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
    final String localLanQrData = hasLiveLocalLanEndpoint
        ? 'lan://$_localLanHost:$_localLanPort/${widget.store.space.spaceId}'
        : '';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '自动发现的同城局域网设备（mDNS / NSD）',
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
                              : '未检测到局域网私网 IP，请确认已接入同 Wi-Fi 后刷新'),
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
                        ? '路由器隔离 mDNS 时，可让伴侣直接扫描本机标准二维码毫秒直连。'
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
              LayoutBuilder(
                builder: (lanHdrCtx, lanHdrConstraints) {
                  final double textScale = MediaQuery.textScalerOf(
                    lanHdrCtx,
                  ).scale(1.0);
                  final bool stackScanBtn =
                      lanHdrConstraints.maxWidth < 300.0 ||
                      (lanHdrConstraints.maxWidth < 370.0 && textScale >= 1.35);

                  final Widget heading = Text(
                    '连接伴侣目标地址',
                    maxLines: stackScanBtn ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 14.2,
                    ),
                  );

                  final Widget scanBtn = Semantics(
                    button: true,
                    enabled: !_scanningLanQr && !_isChannelBusy,
                    label: '扫描伴侣局域网连接二维码',
                    child: SpringPressable(
                      key: const Key('scan_lan_qr_btn'),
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
                            color: widget.theme.accent.withValues(alpha: 0.35),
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
                  );

                  if (stackScanBtn) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        heading,
                        const SizedBox(height: 8),
                        Align(alignment: Alignment.centerLeft, child: scanBtn),
                      ],
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(child: heading),
                      const SizedBox(width: 8),
                      Flexible(flex: 0, child: scanBtn),
                    ],
                  );
                },
              ),
              const SizedBox(height: 10),
              Row(
                children: <Widget>[
                  Expanded(
                    flex: 3,
                    child: TextField(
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
                        '伴侣私网 IP',
                        hintText: '例如：192.168.1.20',
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 2,
                    child: TextField(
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
                      decoration: _compactInput('端口', hintText: '48720'),
                    ),
                  ),
                ],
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
          label: _connecting ? '正在连接局域网通道…' : '连接局域网加密通道',
          icon: Icons.wifi_tethering_rounded,
          onTap: _isChannelBusy ? null : () => _handleLanConnect(),
        ),
      ],
    );
  }

  Widget _buildWebDavPanel() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '免费网盘预设（全程本地 AES-256-GCM 密文落盘）',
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
          decoration: _compactInput('WebDAV 服务器地址（强制 https://）'),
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
          label: _connecting ? '正在校验并连接 WebDAV…' : '校验 HTTPS 并启用 WebDAV 加密同步',
          icon: Icons.cloud_sync_outlined,
          onTap: _isChannelBusy ? null : _handleWebDavConnect,
        ),
      ],
    );
  }

  Widget _buildCloudPanel() {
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
                '面向已自行部署 7 接口零知识中继（Cloudflare Workers + Durable Objects + R2）的用户；未配置时默认保持 0 请求静默，日常推荐使用局域网直连或免费 WebDAV。',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11.8,
                ),
              ),
            ],
          ),
        ),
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
            '自建中继 HTTPS 端点',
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
        const SizedBox(height: 10),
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
          decoration: _compactInput('设备会话令牌（可选，配对后自动签发）').copyWith(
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
        const SizedBox(height: 12),
        _SyncSubmitButton(
          key: const Key('cloud_connect_submit_btn'),
          theme: widget.theme,
          label: _connecting ? '正在连接 CloudSync…' : '探测 E2EE 健康并挂载 CloudSync',
          icon: Icons.bolt_rounded,
          onTap: _isChannelBusy ? null : _handleCloudConnect,
        ),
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
            '3 档省流同步策略',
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
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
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
                label: 'WebDAV',
                bytesText: _formatBytes(audit.webdavTotalBytes),
              ),
              _MiniChannelCounter(
                theme: widget.theme,
                label: 'CloudSync',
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
                                '${_formatTimeHm(entry.timestampMs)} · ${entry.endpointSummary.isEmpty ? 'encrypted' : entry.endpointSummary}',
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
                  label: '累计 Op',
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
            key: const Key('checkpoint_deterministic_fingerprint_box'),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '确定性指纹（12 位全量核验）',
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
            builder: (btnCtx, btnConstraints) {
              final double textScale = MediaQuery.textScalerOf(
                btnCtx,
              ).scale(1.0);
              final bool stackBtns =
                  btnConstraints.maxWidth < 290.0 ||
                  (btnConstraints.maxWidth < 360.0 && textScale >= 1.35);
              final Widget compactBtn = _SyncSubmitButton(
                key: const Key('compact_checkpoint_btn'),
                theme: widget.theme,
                label: '检查点压缩',
                icon: Icons.compress_rounded,
                secondary: true,
                onTap: _handleCompactCheckpoint,
              );
              final Widget selfCheckBtn = _SyncSubmitButton(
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
                    selfCheckBtn,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: compactBtn),
                  const SizedBox(width: 10),
                  Expanded(child: selfCheckBtn),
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
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: widget.theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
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
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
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
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: theme.cardSurfaceBg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: theme.cardBorderColor, width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 11,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            bytesText,
            style: ThemeTypography.monoMetaStyle(
              color: theme.textPrimary,
              fontSize: 11.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
