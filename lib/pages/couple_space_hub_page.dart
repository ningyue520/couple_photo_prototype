import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/lan_realtime_transport.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/qr_code_encoder.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';
import 'couple_co_manage_center_page.dart';
import 'qr_scanner_page.dart';

/// V11.1 双人空间中枢页：
/// - 「火漆信物配对」3 步真实双向握手仪式（设昵称与莫兰迪微色点 → 10 分钟 ISO/IEC 18004 真二维码与当面核验短码 → 真实公钥回执与 4 枚安全纹章长按 0.8s 落印）；
/// - 原生相机扫码 / 粘贴加密信物（统一识别火漆邀请 `withyou://pair`、同账号多设备授权 `withyou://dev` 与伴侣回执 `withyou://ack`）；
/// - 「2 位成员 × 多设备（我的手机 / 我的横屏平板）」解耦管理与真二维码设备授权；
/// - 「体面解除绑定」二次确认，明示双方完整保留本地全部照片与悄悄话副本；
/// - 支持 `embedded` 嵌入模式、平板竖屏版心约束与平板横屏双栏。
class CoupleSpaceHubPage extends StatefulWidget {
  const CoupleSpaceHubPage({
    super.key,
    required this.store,
    required this.theme,
    this.embedded = false,
    this.onOpenSyncCenter,
    this.onOpenActivityFeed,
    this.onOpenMatchTriage,
    this.nowMsProvider,
    this.requireExplicitEmblemCheckbox = false,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final bool embedded;
  final VoidCallback? onOpenSyncCenter;
  final VoidCallback? onOpenActivityFeed;
  final VoidCallback? onOpenMatchTriage;
  final int Function()? nowMsProvider;

  /// 若为 true，长按火漆落印前必须先显式勾选「已核对 4 枚安全纹章一致」；
  /// 默认 false 保持既有长按 0.8s 直接落印流程兼容，同时保留显式核对打卡与异常拦截锁。
  final bool requireExplicitEmblemCheckbox;

  @override
  State<CoupleSpaceHubPage> createState() => _CoupleSpaceHubPageState();
}

class _MorandiSwatch {
  const _MorandiSwatch({
    required this.id,
    required this.label,
    required this.color,
  });

  final String id;
  final String label;
  final Color color;
}

class _CoupleSpaceHubPageState extends State<CoupleSpaceHubPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  static const List<_MorandiSwatch> _morandiSwatches = <_MorandiSwatch>[
    _MorandiSwatch(id: 'clay', label: '陶土棕', color: Color(0xFFA97B6C)),
    _MorandiSwatch(id: 'rose', label: '干枯玫瑰', color: Color(0xFFB87C87)),
    _MorandiSwatch(id: 'sage', label: '雾松青', color: Color(0xFF6B8575)),
    _MorandiSwatch(id: 'sea', label: '海盐蓝', color: Color(0xFF6B8498)),
    _MorandiSwatch(id: 'amber', label: '琥珀麦', color: Color(0xFFB89660)),
  ];

  static const Duration _sealHoldDuration = Duration(milliseconds: 800);

  /// 跨 Tab / 切页内存缓存：保存当前进程内已启动的真实 LAN 端点，避免重进 Hub 丢端口重开。
  static final Map<String, ({String host, int port})>
  _cachedPairingLanEndpoints = <String, ({String host, int port})>{};

  late final TextEditingController _spaceNameCtrl;
  late final TextEditingController _myNicknameCtrl;
  late final TextEditingController _joinCodeCtrl;
  late final AnimationController _sealHoldCtrl;
  final ValueNotifier<int> _countdownTickNotifier = ValueNotifier<int>(0);

  String _selectedSwatchId = _morandiSwatches.first.id;
  bool _joinMode = false;
  bool _busy = false;
  bool _applyingReceipt = false;
  bool _openingJoinSource = false;
  bool _generatingReceipt = false;
  bool _receiptSheetOpen = false;
  bool _addDeviceSheetOpen = false;
  bool _unbindSheetOpen = false;
  final Set<String> _revokingDeviceIds = <String>{};
  bool _isHoldingSeal = false;
  int? _activeSealPointer;
  int _lastHoldTickQuartile = 0;

  bool _emblemsConfirmedByUser = false;
  bool _emblemMismatchFlagged = false;
  final Set<int> _checkedEmblemIndices = <int>{};

  WaxPairingInvite? _activeInvite;
  String _activeSixDigitCode = '';
  PartnerPairingReceipt? _myGeneratedReceipt;
  String _lastAcceptedChallengeCode = '';
  bool _receiptLanAutoSent = false;
  Timer? _countdownTimer;

  LanRealtimeTransport? _observedLanTransport;
  StreamSubscription<Map<String, dynamic>>? _pairingAckSub;

  /// Step 2 待配对期间托管的轻量本地 LAN 监听服务，用于可靠接收同 Wi-Fi 伴侣回传的 `pair_ack`；
  /// 配对完成、取消、超时、解绑或退页时立即停服释放，坚守未配对/解绑 0 监听红线。
  LanRealtimeTransport? _pairingLanTransport;
  StreamSubscription<Map<String, dynamic>>? _pairingTransportAckSub;
  int _pairingLanGen = 0;

  bool get _isUiBusy => _busy || _applyingReceipt || _openingJoinSource;

  static String _pairingEndpointCacheKey(String spaceId, String challengeCode) =>
      '${spaceId.trim()}|${challengeCode.trim()}';

  static void _rememberCachedPairingEndpoint({
    required String spaceId,
    required String challengeCode,
    required String host,
    required int port,
  }) {
    if (spaceId.trim().isEmpty ||
        challengeCode.trim().isEmpty ||
        host.trim().isEmpty ||
        port < 1024 ||
        !LanAddressGuard.isAllowedLanAddress(host.trim())) {
      return;
    }
    final key = _pairingEndpointCacheKey(spaceId, challengeCode);
    _cachedPairingLanEndpoints.remove(key);
    _cachedPairingLanEndpoints[key] = (host: host.trim(), port: port);
    while (_cachedPairingLanEndpoints.length > 8) {
      _cachedPairingLanEndpoints.remove(_cachedPairingLanEndpoints.keys.first);
    }
  }

  static void _clearCachedPairingEndpoint(
    String? spaceId,
    String? challengeCode,
  ) {
    if (spaceId == null || spaceId.trim().isEmpty) return;
    if (challengeCode != null && challengeCode.trim().isNotEmpty) {
      _cachedPairingLanEndpoints.remove(
        _pairingEndpointCacheKey(spaceId, challengeCode),
      );
      return;
    }
    final prefix = '${spaceId.trim()}|';
    _cachedPairingLanEndpoints.removeWhere((k, _) => k.startsWith(prefix));
  }

  static String? _deriveLanPairingToken({
    required String spaceId,
    required String challengeCode,
  }) {
    final cleanSpace = spaceId.trim();
    final cleanChallenge = challengeCode.trim();
    if (cleanSpace.isEmpty || cleanChallenge.isEmpty) return null;
    final token = SyncCryptoHelper.lanSpaceIdHash(
      'pair_tok:$cleanSpace:$cleanChallenge',
    );
    return LanAddressGuard.isSafeIdentifier(token) ? token : null;
  }

  int _nowMs() =>
      widget.nowMsProvider?.call() ?? widget.store.currentNowMs();

  _MorandiSwatch get _selectedSwatch => _morandiSwatches.firstWhere(
    (s) => s.id == _selectedSwatchId,
    orElse: () => _morandiSwatches.first,
  );

  void _mergeAndRememberTransportMeta(Map<String, dynamic> patch) {
    final merged = Map<String, dynamic>.from(widget.store.savedTransportMeta)
      ..addAll(patch);
    widget.store.rememberTransportMeta(merged);
  }

  void _syncProfileControllersFromStore() {
    final space = widget.store.space;
    _spaceNameCtrl.text =
        space.spaceName.trim().isNotEmpty && space.spaceName != '我的相册空间'
        ? space.spaceName
        : '我们的记忆空间';
    _myNicknameCtrl.text = space.me?.displayName.trim().isNotEmpty == true
        ? space.me!.displayName
        : '我';
    final savedSwatch = widget.store.savedTransportMeta['myMorandiSwatchId'];
    if (savedSwatch is String &&
        _morandiSwatches.any((s) => s.id == savedSwatch)) {
      _selectedSwatchId = savedSwatch;
    } else {
      _selectedSwatchId = _morandiSwatches.first.id;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.store.expireStalePendingPairingIfNeeded(notify: false);
    _spaceNameCtrl = TextEditingController();
    _myNicknameCtrl = TextEditingController();
    _joinCodeCtrl = TextEditingController();
    _syncProfileControllersFromStore();

    _sealHoldCtrl = AnimationController(
      vsync: this,
      duration: _sealHoldDuration,
    )
      ..addListener(_onSealHoldTick)
      ..addStatusListener(_onSealHoldStatus);

    _restorePendingInviteIfNeeded();
    widget.store.addListener(_onStoreChanged);
    _syncLanPairingAckListener();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    final now = _nowMs();
    final expiresAt = _activePendingExpiresAtMs;
    final bool wasExpired = expiresAt != null && now >= expiresAt;
    if (wasExpired) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _clearCachedPairingEndpoint(
        _activeInvite?.spaceId ?? widget.store.space.spaceId,
        _activeInvite?.challengeCode ??
            widget.store.space.pendingInviteMeta?.challengeCode,
      );
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      _activeInvite = null;
      _activeSixDigitCode = '';
    }
    widget.store.expireStalePendingPairingIfNeeded(notify: true);
    if (widget.store.pairingState != CouplePairingState.pairingPending &&
        (_activeInvite != null || _pairingLanTransport != null)) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      _activeInvite = null;
      _activeSixDigitCode = '';
    }
    _countdownTickNotifier.value = _countdownTickNotifier.value + 1;
    setState(() {});
  }

  void _restorePendingInviteIfNeeded() {
    final now = _nowMs();
    if (widget.store.pairingState != CouplePairingState.pairingPending) {
      return;
    }
    var restored = widget.store.activePendingInvite;
    if (restored != null && !restored.isExpiredAt(now)) {
      final cached = _cachedPairingLanEndpoints[
          _pairingEndpointCacheKey(restored.spaceId, restored.challengeCode)];
      if (cached != null &&
          (restored.lanHost != cached.host ||
              restored.lanPort != cached.port)) {
        restored = restored.copyWith(
          lanHost: cached.host,
          lanPort: cached.port,
        );
      }
      _activeInvite = restored;
      _activeSixDigitCode = _deriveSixDigitCode(restored);
      _startCountdownIfNeeded();
      unawaited(_attachPairingLanListenerForRestoredInvite(restored));
      return;
    }
    final meta = widget.store.pendingInviteMeta;
    if (meta != null && !meta.isExpiredAt(now)) {
      _startCountdownIfNeeded();
    } else if (meta != null && meta.isExpiredAt(now)) {
      _clearCachedPairingEndpoint(meta.spaceId, meta.challengeCode);
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      widget.store.expireStalePendingPairingIfNeeded(notify: false);
    }
  }

  Future<void> _attachPairingLanListenerForRestoredInvite(
    WaxPairingInvite invite,
  ) async {
    final updated = await _ensurePairingLanListenerReady(invite);
    if (!mounted) return;
    if (_activeInvite?.spaceId == updated.spaceId &&
        _activeInvite?.challengeCode == updated.challengeCode &&
        (updated.lanHost != _activeInvite?.lanHost ||
            updated.lanPort != _activeInvite?.lanPort)) {
      setState(() => _activeInvite = updated);
    }
  }

  @override
  void didUpdateWidget(covariant CoupleSpaceHubPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.store != widget.store) {
      oldWidget.store.removeListener(_onStoreChanged);
      unawaited(_pairingAckSub?.cancel().catchError((Object _) {}));
      _pairingAckSub = null;
      _observedLanTransport?.clearExpectedPairingAckGuard();
      _observedLanTransport = null;
      _stopPairingLanTransport();
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _sealHoldCtrl.stop();
      _sealHoldCtrl.reset();
      _isHoldingSeal = false;
      _activeSealPointer = null;
      _lastHoldTickQuartile = 0;
      _emblemsConfirmedByUser = false;
      _emblemMismatchFlagged = false;
      _checkedEmblemIndices.clear();
      _activeInvite = null;
      _activeSixDigitCode = '';
      _myGeneratedReceipt = null;
      _lastAcceptedChallengeCode = '';
      _receiptLanAutoSent = false;
      _joinCodeCtrl.clear();

      widget.store.expireStalePendingPairingIfNeeded(notify: false);
      _syncProfileControllersFromStore();
      _restorePendingInviteIfNeeded();
      widget.store.addListener(_onStoreChanged);
      _syncLanPairingAckListener();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_onStoreChanged);
    unawaited(_pairingAckSub?.cancel().catchError((Object _) {}));
    _pairingAckSub = null;
    _observedLanTransport?.clearExpectedPairingAckGuard();
    _observedLanTransport = null;
    _stopPairingLanTransport();
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _countdownTickNotifier.dispose();
    _sealHoldCtrl
      ..removeListener(_onSealHoldTick)
      ..removeStatusListener(_onSealHoldStatus)
      ..dispose();
    _spaceNameCtrl.dispose();
    _myNicknameCtrl.dispose();
    _joinCodeCtrl.dispose();
    super.dispose();
  }

  void _stopPairingLanTransport() {
    _pairingLanGen++;
    unawaited(_pairingTransportAckSub?.cancel().catchError((Object _) {}));
    _pairingTransportAckSub = null;
    final transport = _pairingLanTransport;
    _pairingLanTransport = null;
    if (transport != null) {
      transport.clearExpectedPairingAckGuard();
      unawaited(
        transport
            .disconnect()
            .catchError((Object _) {})
            .whenComplete(() => transport.dispose().catchError((Object _) {})),
      );
    }
  }

  bool _isStillMatchingPendingInvite(WaxPairingInvite invite) {
    if (widget.store.pairingState != CouplePairingState.pairingPending) {
      return false;
    }
    if (invite.isExpiredAt(_nowMs())) return false;
    if (widget.store.space.spaceId != invite.spaceId) return false;
    final meta = widget.store.space.pendingInviteMeta;
    if (meta != null &&
        meta.challengeCode.trim().isNotEmpty &&
        meta.challengeCode.trim() != invite.challengeCode.trim()) {
      return false;
    }
    return true;
  }

  Future<WaxPairingInvite> _ensurePairingLanListenerReady(
    WaxPairingInvite invite,
  ) async {
    if (!_isStillMatchingPendingInvite(invite)) {
      return invite;
    }

    // 1. 若 Store 已挂载运行中的 LAN 通道，则直接复用其真实监听端口。
    final active = widget.store.activeTransport;
    if (active is LanRealtimeTransport &&
        active.isServerRunning &&
        active.boundPort >= 1024) {
      final host = (active.boundHost ?? '').trim();
      final effectiveHost =
          host.isNotEmpty && LanAddressGuard.isAllowedLanAddress(host)
          ? host
          : invite.lanHost;
      active.setExpectedPairingAckGuard(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
        spaceKeyMaterial: invite.sharedSpaceKeyMaterial,
        expiresAtMs: invite.expiresAtMs,
      );
      if (effectiveHost.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(effectiveHost)) {
        _rememberCachedPairingEndpoint(
          spaceId: invite.spaceId,
          challengeCode: invite.challengeCode,
          host: effectiveHost,
          port: active.boundPort,
        );
        return invite.copyWith(
          lanHost: effectiveHost,
          lanPort: active.boundPort,
        );
      }
      return invite;
    }

    // 2. 发起方未配对态启动临时轻量本地 LAN 监听服务，先停旧实例并锁定代次，防并发竞态泄漏。
    _stopPairingLanTransport();
    final int gen = ++_pairingLanGen;
    final tempLan = LanRealtimeTransport.live();
    try {
      final myDevName =
          widget.store.space.me
              ?.findDevice(widget.store.myDeviceId)
              ?.deviceName ??
          '我的设备';
      final cached = _cachedPairingLanEndpoints[
          _pairingEndpointCacheKey(invite.spaceId, invite.challengeCode)];
      final preferredPort = invite.lanPort >= 1024
          ? invite.lanPort
          : (cached != null && cached.port >= 1024 ? cached.port : 0);
      final String? pairingToken = _deriveLanPairingToken(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
      );
      final ok = await tempLan.connect(
        SyncTransportConfig(
          spaceId: invite.spaceId,
          memberId: widget.store.myMemberId,
          deviceId: widget.store.myDeviceId,
          deviceName: myDevName,
          bandwidthPolicy: widget.store.space.bandwidthPolicy,
          extra: <String, Object?>{
            if (preferredPort >= 1024) 'localLanPort': preferredPort,
            'pairingToken': ?pairingToken,
          },
        ),
      );
      if (!mounted ||
          !ok ||
          gen != _pairingLanGen ||
          !_isStillMatchingPendingInvite(invite)) {
        await tempLan.disconnect().catchError((Object _) {});
        await tempLan.dispose().catchError((Object _) {});
        return invite;
      }

      var resolvedHost = (tempLan.boundHost ?? '').trim();
      var resolvedPort = tempLan.boundPort;
      if (resolvedHost.isEmpty || resolvedPort < 1024) {
        final queried = await tempLan.queryLocalLanAddress();
        if (!mounted ||
            gen != _pairingLanGen ||
            !_isStillMatchingPendingInvite(invite)) {
          await tempLan.disconnect().catchError((Object _) {});
          await tempLan.dispose().catchError((Object _) {});
          return invite;
        }
        if (resolvedHost.isEmpty &&
            queried.host.isNotEmpty &&
            LanAddressGuard.isAllowedLanAddress(queried.host)) {
          resolvedHost = queried.host;
        }
        if (resolvedPort < 1024 && queried.port >= 1024) {
          resolvedPort = queried.port;
        }
      }
      if (resolvedHost.isEmpty &&
          invite.lanHost.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(invite.lanHost)) {
        resolvedHost = invite.lanHost;
      }
      if (resolvedHost.isEmpty &&
          cached != null &&
          LanAddressGuard.isAllowedLanAddress(cached.host)) {
        resolvedHost = cached.host;
      }

      if (resolvedPort < 1024) {
        await tempLan.disconnect().catchError((Object _) {});
        await tempLan.dispose().catchError((Object _) {});
        return invite;
      }

      tempLan.setExpectedPairingAckGuard(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
        spaceKeyMaterial: invite.sharedSpaceKeyMaterial,
        expiresAtMs: invite.expiresAtMs,
      );
      _pairingLanTransport = tempLan;
      _pairingTransportAckSub = tempLan.inboundPairingAcks.listen(
        _onInboundLanPairingAck,
      );

      if (resolvedHost.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(resolvedHost)) {
        _rememberCachedPairingEndpoint(
          spaceId: invite.spaceId,
          challengeCode: invite.challengeCode,
          host: resolvedHost,
          port: resolvedPort,
        );
        return invite.copyWith(lanHost: resolvedHost, lanPort: resolvedPort);
      }
      return invite;
    } catch (_) {
      await tempLan.disconnect().catchError((Object _) {});
      await tempLan.dispose().catchError((Object _) {});
      return invite;
    }
  }

  void _onStoreChanged() {
    if (!mounted) return;
    if (widget.store.pairingState != CouplePairingState.pairingPending) {
      if (_activeInvite != null || _countdownTimer != null) {
        _activeInvite = null;
        _activeSixDigitCode = '';
        _countdownTimer?.cancel();
        _countdownTimer = null;
      }
      if (_pairingLanTransport != null) {
        _stopPairingLanTransport();
      }
    }
    if (!widget.store.isPaired && (_isHoldingSeal || _activeSealPointer != null)) {
      _sealHoldCtrl.stop();
      _sealHoldCtrl.reset();
      _isHoldingSeal = false;
      _activeSealPointer = null;
      _emblemsConfirmedByUser = false;
      _emblemMismatchFlagged = false;
      _checkedEmblemIndices.clear();
    }
    _syncLanPairingAckListener();
  }

  void _syncLanPairingAckListener() {
    final active = widget.store.activeTransport;
    final lan = active is LanRealtimeTransport ? active : null;
    if (identical(lan, _observedLanTransport)) {
      _applyLanPairingGuardIfNeeded(lan);
      return;
    }
    unawaited(_pairingAckSub?.cancel().catchError((Object _) {}));
    _pairingAckSub = null;
    _observedLanTransport = lan;
    if (lan != null) {
      _pairingAckSub = lan.inboundPairingAcks.listen(_onInboundLanPairingAck);
      _applyLanPairingGuardIfNeeded(lan);
    }
  }

  void _applyLanPairingGuardIfNeeded(LanRealtimeTransport? lan) {
    if (lan == null) return;
    final invite = _activeInvite;
    if (invite != null &&
        widget.store.pairingState == CouplePairingState.pairingPending &&
        !invite.isExpiredAt(_nowMs())) {
      lan.setExpectedPairingAckGuard(
        spaceId: invite.spaceId,
        challengeCode: invite.challengeCode,
        spaceKeyMaterial: invite.sharedSpaceKeyMaterial,
        expiresAtMs: invite.expiresAtMs,
      );
    } else if (widget.store.pairingState != CouplePairingState.pairingPending) {
      lan.clearExpectedPairingAckGuard();
    }
  }

  String? _validatePartnerReceiptBeforeApply(PartnerPairingReceipt receipt) {
    if (widget.store.pairingState != CouplePairingState.pairingPending) {
      return '当前不在待配对状态，无法核验伴侣回执';
    }
    final now = _nowMs();
    final invite = _activeInvite;
    final meta = widget.store.space.pendingInviteMeta;
    final expectedSpaceId =
        invite?.spaceId ?? meta?.spaceId ?? widget.store.space.spaceId;
    final expiresAtMs = invite?.expiresAtMs ?? meta?.expiresAtMs ?? 0;
    if (expectedSpaceId.isEmpty) {
      return '当前邀请信息已失效，请重新生成火漆信物';
    }
    if (expiresAtMs > 0 && now >= expiresAtMs) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      widget.store.expireStalePendingPairingIfNeeded();
      if (mounted) {
        setState(() {
          _activeInvite = null;
          _activeSixDigitCode = '';
        });
      }
      return '当前火漆信物已超时失效，请重新生成';
    }
    if (receipt.spaceId != expectedSpaceId) {
      return '该回执不属于当前邀请的空间，请核对后重试';
    }
    if (receipt.partnerMemberId.trim().isEmpty ||
        receipt.partnerPublicKeyB64.trim().isEmpty) {
      return '伴侣回执缺少有效公钥信息，无法完成核验';
    }
    final expectedChallenge = (invite?.challengeCode.trim().isNotEmpty == true)
        ? invite!.challengeCode.trim()
        : (meta?.challengeCode.trim() ?? '');
    if (expectedChallenge.isNotEmpty &&
        receipt.challengeCode.trim() != expectedChallenge) {
      return '回执挑战码与本次火漆邀请不匹配，请让伴侣重新扫描当前二维码';
    }
    return null;
  }

  void _onInboundLanPairingAck(Map<String, dynamic> ackMap) {
    if (!mounted || _busy || _applyingReceipt) return;
    if (widget.store.pairingState != CouplePairingState.pairingPending) {
      return;
    }
    final receipt = PartnerPairingReceipt.fromJson(ackMap);
    final err = _validatePartnerReceiptBeforeApply(receipt);
    if (err != null) return;
    unawaited(_applyPartnerReceiptAsync(receipt, viaLanAuto: true));
  }

  int get _currentRitualStep {
    final space = widget.store.space;
    if (space.isPaired) {
      return 3;
    }
    final now = _nowMs();
    if (space.pairingState == CouplePairingState.pairingPending) {
      final hasLiveInvite =
          _activeInvite != null && !_activeInvite!.isExpiredAt(now);
      final hasLiveMeta =
          space.pendingInviteMeta != null &&
          !space.pendingInviteMeta!.isExpiredAt(now);
      if (hasLiveInvite || hasLiveMeta) {
        return 2;
      }
    }
    return 1;
  }

  int? get _activePendingExpiresAtMs {
    final invite = _activeInvite;
    if (invite != null) return invite.expiresAtMs;
    return widget.store.space.pendingInviteMeta?.expiresAtMs;
  }

  void _startCountdownIfNeeded() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (_activePendingExpiresAtMs == null) return;
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final expiresAt = _activePendingExpiresAtMs;
      if (expiresAt == null || _nowMs() >= expiresAt) {
        timer.cancel();
        _countdownTimer = null;
        _activeInvite = null;
        _activeSixDigitCode = '';
        _stopPairingLanTransport();
        _observedLanTransport?.clearExpectedPairingAckGuard();
        widget.store.expireStalePendingPairingIfNeeded();
        if (mounted) {
          setState(() {});
        }
        return;
      }
      _countdownTickNotifier.value = _countdownTickNotifier.value + 1;
    });
  }

  void _resetTransientStateAfterUnbind() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    _stopPairingLanTransport();
    _observedLanTransport?.clearExpectedPairingAckGuard();
    _sealHoldCtrl.stop();
    _sealHoldCtrl.reset();
    _isHoldingSeal = false;
    _activeSealPointer = null;
    _lastHoldTickQuartile = 0;
    _emblemsConfirmedByUser = false;
    _emblemMismatchFlagged = false;
    _checkedEmblemIndices.clear();
    _joinCodeCtrl.clear();
    if (mounted) {
      setState(() {
        _activeInvite = null;
        _activeSixDigitCode = '';
        _myGeneratedReceipt = null;
        _lastAcceptedChallengeCode = '';
        _receiptLanAutoSent = false;
        _joinMode = false;
      });
    }
  }

  Future<void> _handleCancelPendingPairing() async {
    if (_isUiBusy) return;
    final prevSpaceId = _activeInvite?.spaceId ?? widget.store.space.spaceId;
    final prevChallenge =
        _activeInvite?.challengeCode ??
        widget.store.space.pendingInviteMeta?.challengeCode;
    setState(() => _busy = true);
    // 先立即停止旧 LAN 临时监听与验签守卫，阻止取消在途收到旧 pair_ack 抢先完成配对。
    _stopPairingLanTransport();
    _observedLanTransport?.clearExpectedPairingAckGuard();
    _clearCachedPairingEndpoint(prevSpaceId, prevChallenge);
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      await widget.store.cancelPendingPairing();
      _countdownTimer?.cancel();
      _countdownTimer = null;
      if (!mounted) return;
      setState(() {
        _activeInvite = null;
        _activeSixDigitCode = '';
        _myGeneratedReceipt = null;
        _lastAcceptedChallengeCode = '';
        _receiptLanAutoSent = false;
      });
      GlassToast.show(
        context,
        '已取消本次待配对邀请，已恢复单人 0 字节外联保护',
        theme: widget.theme,
        icon: Icons.check_circle_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '取消待配对失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _deriveSixDigitCode(WaxPairingInvite invite) {
    final hex = SyncCryptoHelper.digestHex(
      '${invite.spaceId}|${invite.challengeCode}',
    ).toUpperCase();
    const alphabet = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    final buf = StringBuffer();
    for (var i = 0; i < 6; i++) {
      final byteVal = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
      buf.write(alphabet[byteVal % alphabet.length]);
    }
    final raw = buf.toString();
    return '${raw.substring(0, 3)}-${raw.substring(3, 6)}';
  }

  String _formatRemainingCountdownMs(int expiresAtMs) {
    final remainMs = expiresAtMs - _nowMs();
    if (remainMs <= 0) return '00:00';
    final totalSeconds = (remainMs / 1000).ceil();
    final mins = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final secs = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  String _formatRemainingCountdown(WaxPairingInvite invite) =>
      _formatRemainingCountdownMs(invite.expiresAtMs);

  Future<void> _handleCreateInvite() async {
    if (_isUiBusy) return;
    widget.store.expireStalePendingPairingIfNeeded(notify: false);
    if (widget.store.isPaired) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
      );
      return;
    }
    final spaceName = _spaceNameCtrl.text.trim().isEmpty
        ? '我们的记忆空间'
        : _spaceNameCtrl.text.trim();
    final myNickname = _myNicknameCtrl.text.trim();
    final prevSpaceId = _activeInvite?.spaceId ?? widget.store.space.spaceId;
    final prevChallenge =
        _activeInvite?.challengeCode ??
        widget.store.space.pendingInviteMeta?.challengeCode;
    PairingExclusiveLockException? exclusiveLockError;
    setState(() => _busy = true);
    // 重生成入口先停旧临时 LAN 监听并清空旧守卫，避免旧邀请的迟到 pair_ack 抢跑。
    _stopPairingLanTransport();
    _observedLanTransport?.clearExpectedPairingAckGuard();
    _clearCachedPairingEndpoint(prevSpaceId, prevChallenge);
    try {
      if (myNickname.isNotEmpty) {
        widget.store.updateMyDisplayName(myNickname);
      }
      _mergeAndRememberTransportMeta(<String, dynamic>{
        'myMorandiSwatchId': _selectedSwatchId,
      });
      unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
      var invite = await widget.store.createWaxPairingInvite(
        spaceName: spaceName,
      );
      if (!invite.hasLanEndpoint) {
        final lan = await widget.store.queryLocalLanAddress();
        if (lan.host.isNotEmpty &&
            lan.port >= 1024 &&
            LanAddressGuard.isAllowedLanAddress(lan.host)) {
          invite = invite.copyWith(lanHost: lan.host, lanPort: lan.port);
        }
      }
      invite = await _ensurePairingLanListenerReady(invite);
      if (!mounted) return;
      setState(() {
        _activeInvite = invite;
        _activeSixDigitCode = _deriveSixDigitCode(invite);
        _myGeneratedReceipt = null;
        _lastAcceptedChallengeCode = '';
        _receiptLanAutoSent = false;
        _joinMode = false;
      });
      _syncLanPairingAckListener();
      _applyLanPairingGuardIfNeeded(_observedLanTransport);
      _applyLanPairingGuardIfNeeded(_pairingLanTransport);
      _startCountdownIfNeeded();
      GlassToast.show(
        context,
        '火漆信物二维码已生成，10 分钟内有效（仅限本机与同 Wi-Fi 配对）',
        theme: widget.theme,
        icon: Icons.verified_user_outlined,
      );
    } on PairingExclusiveLockException catch (e) {
      exclusiveLockError = e;
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '空间名或昵称包含受保护系统词，请修改后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '生成火漆信物失败，请检查输入后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (exclusiveLockError != null && mounted) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        exception: exclusiveLockError,
        onCancelPendingPairing:
            exclusiveLockError.code ==
                PairingExclusiveLockCode.pairingPendingLocked
            ? _handleCancelPendingPairing
            : null,
      );
    }
  }

  Future<void> _handleOpenCameraScannerForJoin() async {
    if (_isUiBusy) return;
    if (widget.store.isPaired) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
      );
      return;
    }
    setState(() => _openingJoinSource = true);
    String? scanned;
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      scanned = await openQrScannerPage(
        context,
        theme: widget.theme,
        title: '扫描火漆信物二维码',
        hint: '支持扫描伴侣的火漆配对码、同账号设备授权码或伴侣回执码',
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '打开相机扫码失败，请检查相机权限或改用粘贴方式',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _openingJoinSource = false);
    }
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    final clean = scanned.trim();
    _joinCodeCtrl.text = clean;
    await _processJoinPayload(clean);
  }

  Future<void> _handlePasteJoinPayloadFromClipboard() async {
    if (_isUiBusy) return;
    if (widget.store.isPaired) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
      );
      return;
    }
    setState(() => _openingJoinSource = true);
    String clipText = '';
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      clipText = data?.text?.trim() ?? '';
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '读取剪贴板失败，请手动粘贴到下方输入框',
          theme: widget.theme,
          icon: Icons.content_paste_off_rounded,
        );
      }
      return;
    } finally {
      if (mounted) setState(() => _openingJoinSource = false);
    }
    if (!mounted) return;
    if (clipText.isEmpty) {
      GlassToast.show(
        context,
        '剪贴板为空，请先复制伴侣的加密信物（withyou://…）或手动粘贴到下方输入框',
        theme: widget.theme,
        icon: Icons.content_paste_rounded,
      );
      return;
    }
    _joinCodeCtrl.text = clipText;
    await _processJoinPayload(clipText);
  }

  Future<void> _handleJoinByCode() async {
    if (_isUiBusy) return;
    if (widget.store.isPaired) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
      );
      return;
    }
    final rawInput = _joinCodeCtrl.text.trim();
    if (rawInput.isEmpty) {
      GlassToast.show(
        context,
        '请点击「打开相机扫一扫」或粘贴完整的加密信物（withyou://…）',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    await _processJoinPayload(rawInput);
  }

  Future<String?> _promptDeviceNameForSameAccountJoin({
    required String spaceName,
    required String defaultName,
  }) async {
    final nameCtrl = TextEditingController(text: defaultName);
    try {
      return await showGalleryModalSheet<String>(
        context: context,
        theme: widget.theme,
        title: '确认以同账号设备加入',
        subtitle: '将作为你的同账号多设备接入「$spaceName」，不占用伴侣成员名额',
        sheetKey: const Key('confirm_join_same_account_device_sheet'),
        builder: (sheetCtx) {
          return SingleChildScrollView(
            child: KeyboardAwareSheetWrapper(
              theme: widget.theme,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  TextField(
                    key: const Key('join_same_account_device_name_field'),
                    controller: nameCtrl,
                    maxLength: 32,
                    style: ThemeTypography.bodyStyle(
                      color: widget.theme.textPrimary,
                    ),
                    decoration: _inputDecoration('本机设备名称', defaultName),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _SecondaryActionButton(
                          theme: widget.theme,
                          label: '取消',
                          onTap: () {
                            if (ModalRoute.of(sheetCtx)?.isCurrent == true) {
                              Navigator.of(sheetCtx).pop();
                            }
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _PrimaryActionButton(
                          key: const Key('confirm_join_same_account_btn'),
                          theme: widget.theme,
                          label: '确认加入',
                          icon: Icons.devices_other_rounded,
                          onTap: () {
                            final chosen = nameCtrl.text.trim().isEmpty
                                ? defaultName
                                : nameCtrl.text.trim();
                            if (ModalRoute.of(sheetCtx)?.isCurrent == true) {
                              Navigator.of(sheetCtx).pop(chosen);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );
    } finally {
      nameCtrl.dispose();
    }
  }

  Future<void> _processJoinPayload(String rawInput) async {
    if (_busy || _applyingReceipt) return;
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return;

    widget.store.expireStalePendingPairingIfNeeded(notify: false);

    PairingExclusiveLockException? exclusiveLockError;
    bool showDefaultExclusiveDialog = false;
    setState(() => _busy = true);
    try {
      // 1. 同账号多设备授权码（withyou://dev?…）→ 加入自己名下，不占伴侣名额
      final devAuth = SameAccountDeviceAuthPayload.tryParseQr(trimmed);
      if (devAuth != null) {
        if (widget.store.isPaired) {
          _joinCodeCtrl.clear();
          showDefaultExclusiveDialog = true;
          return;
        }
        if (widget.store.pairingState == CouplePairingState.pairingPending) {
          _joinCodeCtrl.clear();
          exclusiveLockError = PairingExclusiveLockException(
            code: PairingExclusiveLockCode.pairingPendingLocked,
            message: '当前存在等待中的火漆配对邀请，请先取消当前待配对后再扫描加入同账号多设备',
            currentSpaceId: widget.store.space.spaceId,
          );
          return;
        }
        final spec = AppWindowSpec.of(context);
        final factor = spec.isTabletDevice
            ? DeviceFormFactor.tablet
            : DeviceFormFactor.phone;
        final defaultName = spec.isTabletDevice ? '我的横屏平板' : '我的备用手机';
        final chosenName = await _promptDeviceNameForSameAccountJoin(
          spaceName: devAuth.spaceName,
          defaultName: defaultName,
        );
        if (!mounted || chosenName == null) return;

        await widget.store.joinAsMyAdditionalDevice(
          devAuth,
          deviceName: chosenName,
          formFactor: factor,
        );
        if (devAuth.lanHost.isNotEmpty &&
            devAuth.lanPort >= 1024 &&
            LanAddressGuard.isAllowedLanAddress(devAuth.lanHost)) {
          _mergeAndRememberTransportMeta(<String, dynamic>{
            'lanHost': devAuth.lanHost,
            'lanPort': devAuth.lanPort,
          });
        }
        _countdownTimer?.cancel();
        _countdownTimer = null;
        _stopPairingLanTransport();
        _joinCodeCtrl.clear();
        if (!mounted) return;
        unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
        setState(() {
          _joinMode = false;
          _activeInvite = null;
          _activeSixDigitCode = '';
          _myGeneratedReceipt = null;
          _lastAcceptedChallengeCode = '';
          _receiptLanAutoSent = false;
        });
        GlassToast.show(
          context,
          '已作为你的同账号设备「$chosenName」加入「${devAuth.spaceName}」（不占伴侣名额）',
          theme: widget.theme,
          icon: Icons.devices_other_rounded,
        );
        return;
      }

      // 2. 伴侣回执码（withyou://ack?…）→ 若本机正在等待回执则强检挑战码与有效期后完成双向握手
      final ackReceipt = PartnerPairingReceipt.tryParseQrOrJson(trimmed);
      if (ackReceipt != null) {
        if (widget.store.isPaired) {
          _joinCodeCtrl.clear();
          showDefaultExclusiveDialog = true;
          return;
        }
        if (widget.store.pairingState == CouplePairingState.pairingPending) {
          final applied = await _applyPartnerReceiptAsync(
            ackReceipt,
            viaLanAuto: false,
            rethrowExclusiveLock: true,
          );
          if (applied) {
            _joinCodeCtrl.clear();
          }
          return;
        }
        GlassToast.show(
          context,
          '识别到伴侣回执码，请先在发起配对的设备上生成邀请后扫码核验',
          theme: widget.theme,
          icon: Icons.verified_user_outlined,
        );
        return;
      }

      // 3. 标准火漆配对邀请（withyou://pair?… 或完整 JSON）
      final invite = WaxPairingInvite.tryParseQrOrJson(trimmed);
      if (invite == null) {
        GlassToast.show(
          context,
          '6 位短码仅用于当面口头核对是否同一张码；请扫码或粘贴完整加密信物（withyou://…）',
          theme: widget.theme,
          icon: Icons.qr_code_scanner_rounded,
        );
        return;
      }

      if (widget.store.isPaired) {
        _joinCodeCtrl.clear();
        showDefaultExclusiveDialog = true;
        return;
      }

      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      final myName = _myNicknameCtrl.text.trim().isEmpty
          ? '我'
          : _myNicknameCtrl.text.trim();
      await widget.store.acceptWaxPairingInvite(
        invite,
        myDisplayName: myName,
      );
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _stopPairingLanTransport();
      _joinCodeCtrl.clear();

      // 生成携带本机真实公钥、挑战码与成员 ID 的双向握手回执（异步支持原生 Keystore HMAC）
      final myLan = await widget.store.queryLocalLanAddress();
      final receipt = await widget.store.buildPartnerPairingReceiptAsync(
        challengeCode: invite.challengeCode,
        lanHost: myLan.host,
        lanPort: myLan.port,
      );
      if (invite.hasLanEndpoint &&
          LanAddressGuard.isAllowedLanAddress(invite.lanHost)) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': invite.lanHost,
          'lanPort': invite.lanPort,
        });
      }

      var lanSent = false;
      if (receipt != null &&
          invite.hasLanEndpoint &&
          LanAddressGuard.isAllowedLanAddress(invite.lanHost)) {
        final lanSender = LanRealtimeTransport.live();
        try {
          final String? pairingToken = _deriveLanPairingToken(
            spaceId: invite.spaceId,
            challengeCode: invite.challengeCode,
          );
          lanSent = await lanSender.sendPairingAckFrame(
            spaceId: invite.spaceId,
            host: invite.lanHost,
            port: invite.lanPort,
            localDeviceId: widget.store.myDeviceId,
            receiptJson: receipt.toJson(),
            challengeCode: receipt.challengeCode,
            ackMac: receipt.ackMac,
            pairingToken: pairingToken,
          );
        } catch (_) {
          lanSent = false;
        } finally {
          await lanSender.dispose().catchError((Object _) {});
        }
      }

      if (!mounted) return;
      setState(() {
        _myGeneratedReceipt = receipt;
        _lastAcceptedChallengeCode = invite.challengeCode;
        _receiptLanAutoSent = lanSent;
        _joinMode = false;
        _emblemsConfirmedByUser = false;
        _emblemMismatchFlagged = false;
        _checkedEmblemIndices.clear();
      });
      GlassToast.show(
        context,
        lanSent
            ? '已接入空间并自动通过局域网回传公钥回执，请核对 4 枚安全纹章'
            : '已接入空间！请让发起方扫下方「我的配对回执二维码」完成双向核验',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } on PairingExclusiveLockException catch (e) {
      // 排他锁或过期拦截后立即清理输入框中的明文主密钥码，避免滞留屏幕。
      _joinCodeCtrl.clear();
      exclusiveLockError = e;
    } on SyncSecurityViolationException {
      _joinCodeCtrl.clear();
      if (!mounted) return;
      GlassToast.show(
        context,
        '信物或昵称包含受保护系统词，已安全拦截',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '无法解析或核验该加密信物，请确认未过期且复制完整后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }

    if (!mounted) return;
    if (exclusiveLockError != null) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        exception: exclusiveLockError,
        onCancelPendingPairing:
            exclusiveLockError.code ==
                PairingExclusiveLockCode.pairingPendingLocked
            ? _handleCancelPendingPairing
            : null,
      );
    } else if (showDefaultExclusiveDialog) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
      );
    }
  }

  Future<bool> _applyPartnerReceiptAsync(
    PartnerPairingReceipt receipt, {
    required bool viaLanAuto,
    bool rethrowExclusiveLock = false,
  }) async {
    if (_applyingReceipt) return false;
    final validationError = _validatePartnerReceiptBeforeApply(receipt);
    if (validationError != null) {
      if (!viaLanAuto && mounted) {
        GlassToast.show(
          context,
          validationError,
          theme: widget.theme,
          icon: Icons.warning_amber_rounded,
        );
      }
      return false;
    }

    PairingExclusiveLockException? exclusiveLockError;
    _applyingReceipt = true;
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      await widget.store.completePairingWithReceiptAsync(receipt);
      _clearCachedPairingEndpoint(receipt.spaceId, receipt.challengeCode);
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      if (receipt.lanHost.isNotEmpty &&
          receipt.lanPort >= 1024 &&
          LanAddressGuard.isAllowedLanAddress(receipt.lanHost)) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': receipt.lanHost,
          'lanPort': receipt.lanPort,
        });
      }
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _joinCodeCtrl.clear();
      if (mounted) {
        setState(() {
          _activeInvite = null;
          _activeSixDigitCode = '';
          _emblemsConfirmedByUser = false;
          _emblemMismatchFlagged = false;
          _checkedEmblemIndices.clear();
        });
        GlassToast.show(
          context,
          viaLanAuto
              ? '已自动收到「${receipt.partnerDisplayName}」的加密回执，请双方核对 4 枚安全纹章'
              : '已核验「${receipt.partnerDisplayName}」的真实公钥回执，请双方核对 4 枚安全纹章',
          theme: widget.theme,
          icon: Icons.verified_user_outlined,
        );
      }
      return true;
    } on PairingExclusiveLockException catch (e) {
      if (rethrowExclusiveLock) rethrow;
      exclusiveLockError = e;
      return false;
    } on SyncSecurityViolationException {
      if (mounted && !viaLanAuto) {
        GlassToast.show(
          context,
          '回执包含不安全内容，已拒绝接入',
          theme: widget.theme,
          icon: Icons.shield_outlined,
        );
      }
      return false;
    } catch (_) {
      if (mounted && !viaLanAuto) {
        GlassToast.show(
          context,
          '回执核验未通过，请确认回执有效且与本次邀请匹配',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return false;
    } finally {
      _applyingReceipt = false;
      if (exclusiveLockError != null && mounted) {
        unawaited(
          showExclusiveBindingBlockedDialog(
            context,
            theme: widget.theme,
            store: widget.store,
            exception: exclusiveLockError,
            onCancelPendingPairing:
                exclusiveLockError.code ==
                    PairingExclusiveLockCode.pairingPendingLocked
                ? _handleCancelPendingPairing
                : null,
          ),
        );
      }
    }
  }

  Future<void> _handleOpenPartnerReceiptSheet() async {
    if (_isUiBusy || _receiptSheetOpen) return;
    final now = _nowMs();
    final invite = _activeInvite;
    final meta = widget.store.space.pendingInviteMeta;
    final expectedSpaceId =
        invite?.spaceId ?? meta?.spaceId ?? widget.store.space.spaceId;
    final expectedChallenge = (invite?.challengeCode.trim().isNotEmpty == true)
        ? invite!.challengeCode.trim()
        : (meta?.challengeCode.trim() ?? '');
    final expiresAtMs = invite?.expiresAtMs ?? meta?.expiresAtMs ?? 0;
    if (expectedSpaceId.isEmpty ||
        widget.store.pairingState != CouplePairingState.pairingPending) {
      return;
    }
    if (expiresAtMs > 0 && now >= expiresAtMs) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _clearCachedPairingEndpoint(expectedSpaceId, expectedChallenge);
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      widget.store.expireStalePendingPairingIfNeeded();
      if (mounted) {
        setState(() {
          _activeInvite = null;
          _activeSixDigitCode = '';
        });
        GlassToast.show(
          context,
          '当前火漆信物已超时失效，请重新生成',
          theme: widget.theme,
          icon: Icons.schedule_rounded,
        );
      }
      return;
    }

    _receiptSheetOpen = true;
    String? receiptRaw;
    try {
      receiptRaw = await showGalleryModalSheet<String>(
        context: context,
        theme: widget.theme,
        title: '扫伴侣回执码完成核验',
        subtitle: '请扫描伴侣扫码后生成的「配对回执二维码」，或粘贴其加密回执（withyou://ack?…）',
        sheetKey: const Key('partner_receipt_input_sheet'),
        builder: (sheetCtx) => _PartnerReceiptInputSheetBody(
          theme: widget.theme,
          expectedSpaceId: expectedSpaceId,
          expectedChallengeCode: expectedChallenge,
        ),
      );
    } finally {
      _receiptSheetOpen = false;
    }
    if (!mounted || receiptRaw == null || receiptRaw.trim().isEmpty) return;

    final receipt = PartnerPairingReceipt.tryParseQrOrJson(receiptRaw.trim());
    if (receipt == null) {
      GlassToast.show(
        context,
        '未识别到有效的伴侣回执码（须为 withyou://ack?… 或标准回执 JSON）',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
      return;
    }
    await _applyPartnerReceiptAsync(receipt, viaLanAuto: false);
  }

  void _onSealHoldTick() {
    if (!_isHoldingSeal) return;
    final quartile = (_sealHoldCtrl.value * 4).floor();
    if (quartile > _lastHoldTickQuartile && quartile < 4) {
      _lastHoldTickQuartile = quartile;
      unawaited(HapticsService.instance.trigger(HapticCue.preDetentTension));
    }
  }

  void _onSealHoldStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && _isHoldingSeal) {
      _isHoldingSeal = false;
      _activeSealPointer = null;
      _completeWaxSealVerification();
    }
  }

  void _startSealHold(int pointer) {
    final space = widget.store.space;
    if (space.safetyVerified) return;
    if (!space.isPaired || space.safetyEmblems.length != 4) return;
    if (_activeSealPointer != null) return;
    if (_emblemMismatchFlagged) {
      GlassToast.show(
        context,
        '你已标记纹章存在差异，已锁定落印；请先核对或立即体面解绑',
        theme: widget.theme,
        icon: Icons.gpp_maybe_outlined,
      );
      return;
    }
    if (widget.requireExplicitEmblemCheckbox && !_emblemsConfirmedByUser) {
      GlassToast.show(
        context,
        '请先勾选「我已与伴侣核对上述 4 枚安全纹章完全一致」再长按落印',
        theme: widget.theme,
        icon: Icons.verified_user_outlined,
      );
      return;
    }
    setState(() {
      _activeSealPointer = pointer;
      _isHoldingSeal = true;
      _lastHoldTickQuartile = 0;
    });
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _sealHoldCtrl.forward(from: 0.0);
  }

  void _cancelSealHold(int pointer) {
    if (_activeSealPointer == null || pointer != _activeSealPointer) return;
    _activeSealPointer = null;
    if (!_isHoldingSeal) return;
    final wasCompleted = _sealHoldCtrl.status == AnimationStatus.completed;
    setState(() => _isHoldingSeal = false);
    if (!wasCompleted) {
      _sealHoldCtrl.reverse();
      GlassToast.show(
        context,
        '请先确认 4 枚安全纹章与伴侣一致，再按住火漆章满 0.8 秒完成落印',
        theme: widget.theme,
        icon: Icons.touch_app_outlined,
      );
    }
  }

  void _completeWaxSealVerification() {
    final space = widget.store.space;
    final emblems = space.safetyEmblems;
    if (!space.isPaired || emblems.length != 4 || _emblemMismatchFlagged) {
      return;
    }
    final expectedCodes = List<String>.unmodifiable(
      emblems.map((e) => e.code.trim()),
    );
    if (expectedCodes.any((c) => c.isEmpty)) return;
    unawaited(HapticsService.instance.trigger(HapticCue.brassStamp));
    final ok = widget.store.verifySafetyEmblems(expectedCodes);
    if (!mounted) return;
    setState(() {
      if (ok) {
        _emblemsConfirmedByUser = true;
        _checkedEmblemIndices
          ..clear()
          ..addAll(const <int>[0, 1, 2, 3]);
      }
    });
    GlassToast.show(
      context,
      ok ? '火漆落印完成 · 双人加密空间已验真生效' : '纹章验真未通过，请重新核对',
      theme: widget.theme,
      icon: ok ? Icons.verified_rounded : Icons.warning_amber_rounded,
    );
  }

  Future<void> _openAddDeviceSheet() async {
    if (_isUiBusy || _addDeviceSheetOpen) return;
    _addDeviceSheetOpen = true;
    try {
      final authPayload = await widget.store
          .createSameAccountDeviceAuthPayload();
      if (!mounted) return;
      final deviceCode = SyncCryptoHelper.digestHex(
        'dev:${widget.store.myMemberId}:${_nowMs()}',
      ).substring(0, 8).toUpperCase();
      final formattedCode =
          '${deviceCode.substring(0, 4)}-${deviceCode.substring(4, 8)}';

      await showGalleryModalSheet<void>(
        context: context,
        theme: widget.theme,
        title: '添加我的第二台设备',
        subtitle: '同一成员可同时挂接手机与横屏平板，绝不占用伴侣成员名额',
        sheetKey: const Key('couple_add_device_sheet'),
        builder: (sheetCtx) => _AddDeviceSheetBody(
          store: widget.store,
          theme: widget.theme,
          formattedCode: formattedCode,
          authPayload: authPayload,
          hostContext: context,
          iconForFormFactor: _iconForFormFactor,
        ),
      );
    } on PairingExclusiveLockException catch (e) {
      if (!mounted) return;
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        exception: e,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '生成设备授权码失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      _addDeviceSheetOpen = false;
    }
  }

  Future<void> _confirmRevokeMyDevice(SyncDevice device) async {
    if (_isUiBusy ||
        device.isCurrentDevice ||
        _revokingDeviceIds.contains(device.deviceId)) {
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) {
        return AlertDialog(
          key: const Key('revoke_device_confirm_dialog'),
          backgroundColor: widget.theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: BorderSide(
              color: widget.theme.cardBorderColor,
              width: widget.theme.cardBorderWidth,
            ),
          ),
          title: Row(
            children: <Widget>[
              Icon(
                Icons.devices_other_rounded,
                size: 20,
                color: widget.theme.dangerColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '移除这台设备？',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Text(
              '确认将「${device.deviceName}」移出本空间吗？移除后该设备将停止接收双人同步，本机与伴侣端现有照片均完整保留，且会空出 1 个设备名额。',
              style: ThemeTypography.bodyStyle(
                color: widget.theme.textSecondary,
                fontSize: 13.4,
                height: 1.5,
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent == true) {
                  Navigator.of(dCtx).pop(false);
                }
              },
              child: Text(
                '先留着',
                style: TextStyle(color: widget.theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('confirm_revoke_device_btn'),
              onPressed: () {
                if (ModalRoute.of(dCtx)?.isCurrent == true) {
                  Navigator.of(dCtx).pop(true);
                }
              },
              child: Text(
                '确认移除',
                style: TextStyle(
                  color: widget.theme.dangerColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;
    if (_revokingDeviceIds.contains(device.deviceId)) return;

    setState(() => _revokingDeviceIds.add(device.deviceId));
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      final bool removed = await widget.store.revokeMyDevice(
        device.deviceId,
        reason: 'user_removed_device',
      );
      if (!mounted) return;
      GlassToast.show(
        context,
        removed
            ? '已移除「${device.deviceName}」并同步告知伴侣'
            : '未能移除该设备（可能已移除或为当前本机）',
        theme: widget.theme,
        icon: removed
            ? Icons.check_circle_outline_rounded
            : Icons.info_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '移除设备时出现异常，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _revokingDeviceIds.remove(device.deviceId));
      }
    }
  }

  Future<void> _openGracefulUnbindSheet() async {
    if (_isUiBusy || _unbindSheetOpen) return;
    _unbindSheetOpen = true;
    var acknowledgedCopy = false;
    var unbinding = false;
    try {
      await showGalleryModalSheet<void>(
        context: context,
        theme: widget.theme,
        title: '体面解除双人绑定',
        subtitle: '温柔收尾，各自完整珍藏所有美好记忆',
        sheetKey: const Key('couple_graceful_unbind_sheet'),
        builder: (sheetCtx) {
          return StatefulBuilder(
            builder: (ctx, setModalState) {
              return PopScope(
                canPop: !unbinding,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      OpticalSurfaceCard(
                        theme: widget.theme,
                        color: widget.theme.surfaceSecondary.withValues(
                          alpha: 0.55,
                        ),
                        padding: const EdgeInsets.all(14),
                        suppressShadow: true,
                        showRim: false,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            _PromiseBullet(
                              theme: widget.theme,
                              icon: Icons.photo_library_outlined,
                              text:
                                  '双方均会 100% 完整保留本地全部照片、悄悄话、语音留声与 100 事副本，互不抹除对方回忆。',
                            ),
                            const SizedBox(height: 10),
                            _PromiseBullet(
                              theme: widget.theme,
                              icon: Icons.wifi_off_rounded,
                              text:
                                  '解绑后立即断开一切局域网/网盘/云端同步并清除共享密钥，恢复物理 0 字节外联休眠。',
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      Semantics(
                        button: true,
                        checked: acknowledgedCopy,
                        enabled: !unbinding,
                        label: '我已确认解除双人同步，并完整保留双方本地全部照片与悄悄话副本',
                        child: SpringPressable(
                          key: const Key('unbind_ack_checkbox'),
                          onTap: unbinding
                              ? null
                              : () {
                                  unawaited(
                                    HapticsService.instance.trigger(
                                      HapticCue.lightTap,
                                    ),
                                  );
                                  setModalState(
                                    () => acknowledgedCopy = !acknowledgedCopy,
                                  );
                                },
                          borderRadius: 14,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 48),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: acknowledgedCopy
                                    ? widget.theme.accent
                                    : widget.theme.cardBorderColor,
                                width: acknowledgedCopy ? 1.0 : 0.6,
                              ),
                            ),
                            child: Row(
                              children: <Widget>[
                                Icon(
                                  acknowledgedCopy
                                      ? Icons.check_box_rounded
                                      : Icons.check_box_outline_blank_rounded,
                                  size: 20,
                                  color: acknowledgedCopy
                                      ? widget.theme.accent
                                      : widget.theme.textSecondary,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    '我已确认解除双人同步，并完整保留双方本地全部照片与悄悄话副本',
                                    style: ThemeTypography.bodyStyle(
                                      color: widget.theme.textPrimary,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: _SecondaryActionButton(
                              theme: widget.theme,
                              label: '再想想',
                              onTap: unbinding
                                  ? null
                                  : () {
                                      if (ModalRoute.of(sheetCtx)?.isCurrent ==
                                          true) {
                                        Navigator.of(sheetCtx).pop();
                                      }
                                    },
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _PrimaryActionButton(
                              key: const Key('confirm_graceful_unbind_btn'),
                              theme: widget.theme,
                              label: unbinding ? '正在体面解绑…' : '确认体面解绑',
                              backgroundColor: (acknowledgedCopy && !unbinding)
                                  ? widget.theme.dangerColor
                                  : widget.theme.surfaceSecondary,
                              foregroundColor: (acknowledgedCopy && !unbinding)
                                  ? widget.theme.onDanger
                                  : widget.theme.textSecondary,
                              onTap: (acknowledgedCopy && !unbinding)
                                  ? () async {
                                      setModalState(() => unbinding = true);
                                      try {
                                        unawaited(
                                          HapticsService.instance.trigger(
                                            HapticCue.waxCrack,
                                          ),
                                        );
                                        await widget.store.gracefulUnbind(
                                          keepCompleteLocalCopy: true,
                                        );
                                        _resetTransientStateAfterUnbind();
                                        if (sheetCtx.mounted &&
                                            ModalRoute.of(
                                                  sheetCtx,
                                                )?.isCurrent ==
                                                true) {
                                          Navigator.of(sheetCtx).pop();
                                        }
                                        if (mounted) {
                                          GlassToast.show(
                                            context,
                                            '已体面解绑，全部本地照片与悄悄话副本已完整保留',
                                            theme: widget.theme,
                                            icon: Icons.favorite_border_rounded,
                                          );
                                        }
                                      } catch (_) {
                                        if (sheetCtx.mounted) {
                                          setModalState(
                                            () => unbinding = false,
                                          );
                                        }
                                        if (mounted) {
                                          GlassToast.show(
                                            context,
                                            '解除绑定未能完成，请稍后重试',
                                            theme: widget.theme,
                                            icon: Icons.error_outline_rounded,
                                          );
                                        }
                                      }
                                    }
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      );
    } finally {
      _unbindSheetOpen = false;
    }
  }

  bool get _hasAnyQuickNavAction =>
      widget.onOpenSyncCenter != null ||
      widget.onOpenActivityFeed != null ||
      widget.onOpenMatchTriage != null;

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);

    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final space = widget.store.space;
        final bodyContent = LayoutBuilder(
          builder: (context, constraints) {
            final bool useTwoPane = widget.embedded
                ? (spec.useLeftNavRail && constraints.maxWidth >= 700)
                : spec.useLeftNavRail;
            return useTwoPane
                ? _buildTabletTwoPane(
                    context,
                    spec,
                    space,
                    availableWidth: constraints.maxWidth,
                  )
                : _buildPhoneSingleColumn(context, spec, space);
          },
        );

        if (widget.embedded) {
          return bodyContent;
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
                      _buildTopBar(context, spec, space),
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

  Widget _buildTopBar(
    BuildContext context,
    AppWindowSpec spec,
    CoupleSpace space,
  ) {
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final bool stackStatusBelow = spec.width <= 360.0 && textScale >= 1.35;

    final Widget statusPill = Semantics(
      button: widget.onOpenSyncCenter != null,
      label: '同步状态：${space.syncStatus.label}',
      child: SpringPressable(
        key: const Key('hub_sync_status_pill'),
        onTap: widget.onOpenSyncCenter,
        borderRadius: 999,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 44,
            minHeight: 44,
            maxWidth: stackStatusBelow ? double.infinity : 152,
          ),
          child: Align(
            widthFactor: 1.0,
            alignment: Alignment.center,
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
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
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: space.isPaired
                          ? widget.theme.successColor
                          : widget.theme.textSecondary.withValues(alpha: 0.55),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      space.syncStatus.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 11.8,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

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
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '双人空间中枢',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 21,
                      ),
                    ),
                    Text(
                      space.isPaired
                          ? '${space.spaceName} · 端到端零知识加密'
                          : (widget.store.hasUnreadPartnerUnboundNotice
                                ? '对方已解除双人绑定 · 本地副本完整保留'
                                : '单人离线保护中 · 0 字节外联'),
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
              if (!stackStatusBelow) ...<Widget>[
                const SizedBox(width: 8),
                Flexible(flex: 0, child: statusPill),
              ],
            ],
          ),
          if (stackStatusBelow) ...<Widget>[
            const SizedBox(height: 6),
            Align(alignment: Alignment.centerRight, child: statusPill),
          ],
        ],
      ),
    );
  }

  Widget _buildPhoneSingleColumn(
    BuildContext context,
    AppWindowSpec spec,
    CoupleSpace space,
  ) {
    final double maxW = spec.isPhoneLandscape ? 560.0 : spec.contentMaxWidth;
    return SingleChildScrollView(
      key: const Key('couple_hub_phone_scroll'),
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
              if (widget.store.hasUnreadPartnerUnboundNotice &&
                  widget.store.partnerUnboundNotice != null) ...<Widget>[
                _buildPartnerUnboundNoticeCard(
                  widget.store.partnerUnboundNotice!,
                ),
                const SizedBox(height: 16),
              ],
              _buildOverviewCard(space),
              const SizedBox(height: 16),
              _buildWaxPairingRitualCard(space),
              const SizedBox(height: 16),
              _buildMembersDevicesCard(space, isWide: false),
              if (!widget.embedded && _hasAnyQuickNavAction) ...<Widget>[
                const SizedBox(height: 16),
                _buildQuickFeatureNavCard(),
              ],
              if (space.isPaired) ...<Widget>[
                const SizedBox(height: 16),
                _buildGracefulUnbindCard(),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTabletTwoPane(
    BuildContext context,
    AppWindowSpec spec,
    CoupleSpace space, {
    required double availableWidth,
  }) {
    final double effectiveWidth =
        availableWidth.isFinite && availableWidth > 0
        ? availableWidth
        : spec.width;
    final double leftColWidth = math.min(
      380.0,
      math.max(270.0, effectiveWidth * 0.36),
    );
    return Padding(
      key: const Key('couple_hub_tablet_two_pane'),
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
          SizedBox(
            key: widget.embedded ? null : const Key('split_left_pane_top'),
            width: leftColWidth,
            child: SingleChildScrollView(
              key: PageStorageKey<String>(
                'couple_hub_tablet_left_${widget.embedded}',
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (widget.store.hasUnreadPartnerUnboundNotice &&
                      widget.store.partnerUnboundNotice != null) ...<Widget>[
                    _buildPartnerUnboundNoticeCard(
                      widget.store.partnerUnboundNotice!,
                    ),
                    const SizedBox(height: 16),
                  ],
                  _buildOverviewCard(space),
                  if (!widget.embedded && _hasAnyQuickNavAction) ...<Widget>[
                    const SizedBox(height: 16),
                    _buildQuickFeatureNavCard(),
                  ],
                  if (space.isPaired) ...<Widget>[
                    const SizedBox(height: 16),
                    _buildGracefulUnbindCard(),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: KeyedSubtree(
              key: widget.embedded ? null : const Key('split_right_pane_top'),
              child: SingleChildScrollView(
                key: PageStorageKey<String>(
                  'couple_hub_tablet_right_${widget.embedded}',
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildWaxPairingRitualCard(space),
                    const SizedBox(height: 16),
                    _buildMembersDevicesCard(
                      space,
                      isWide: effectiveWidth - leftColWidth >= 560,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _formatUnboundDateTime(int timestampMs) {
    if (timestampMs <= 0 || timestampMs > 8640000000000000) return '刚刚';
    try {
      final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
      final yyyy = dt.year.toString().padLeft(4, '0');
      final mm = dt.month.toString().padLeft(2, '0');
      final dd = dt.day.toString().padLeft(2, '0');
      final hh = dt.hour.toString().padLeft(2, '0');
      final min = dt.minute.toString().padLeft(2, '0');
      return '$yyyy.$mm.$dd $hh:$min';
    } catch (_) {
      return '刚刚';
    }
  }

  Widget _buildPartnerUnboundNoticeCard(PartnerUnboundNotice notice) {
    final String initiator = notice.initiatorDisplayName.trim().isNotEmpty
        ? notice.initiatorDisplayName.trim()
        : 'Ta';
    final String timeLabel = _formatUnboundDateTime(notice.unboundAtMs);
    final String spaceTitle = notice.spaceTitle.trim();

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
                  color: widget.theme.warmGoldInk.withValues(alpha: 0.14),
                  border: Border.all(
                    color: widget.theme.warmGoldInk.withValues(alpha: 0.42),
                    width: 0.6,
                  ),
                ),
                child: Icon(
                  Icons.link_off_rounded,
                  size: 18,
                  color: widget.theme.warmGoldInk,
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

              final Widget infoRow = Row(
                children: <Widget>[
                  Icon(
                    Icons.verified_user_outlined,
                    size: 14,
                    color: widget.theme.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '已切回单人 0 外联保护 · 全部回忆无损留存',
                      maxLines: 2,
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
                label: '知道了，关闭对方已解绑提醒',
                child: SpringPressable(
                  key: const Key('ack_partner_unbound_btn'),
                  onTap: () {
                    unawaited(
                      HapticsService.instance.trigger(HapticCue.lightTap),
                    );
                    widget.store.acknowledgePartnerUnboundNotice();
                  },
                  borderRadius: 999,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Align(
                      widthFactor: 1.0,
                      alignment: Alignment.center,
                      child: Container(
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
                  ),
                ),
              );

              if (stackFooter) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    infoRow,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerRight, child: ackBtn),
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: infoRow),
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

  Widget _buildOverviewCard(CoupleSpace space) {
    final memberCount = space.members.length;
    final deviceCount = space.deviceCount;
    return OpticalSurfaceCard(
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: _selectedSwatch.color.withValues(alpha: 0.16),
                  border: Border.all(
                    color: _selectedSwatch.color.withValues(alpha: 0.45),
                    width: 0.8,
                  ),
                ),
                child: Icon(
                  space.isPaired
                      ? Icons.favorite_rounded
                      : Icons.shield_outlined,
                  size: 20,
                  color: _selectedSwatch.color,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      space.spaceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      space.pairingState.label,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (space.safetyVerified)
                Flexible(
                  flex: 0,
                  child: Container(
                    key: const Key('hub_safety_verified_badge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.successColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.verified_rounded,
                          size: 13,
                          color: widget.theme.successColor,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            '纹章已验真',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.successColor,
                              fontSize: 11.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: <Widget>[
              Expanded(
                child: _MetricTile(
                  theme: widget.theme,
                  label: '成员名额',
                  value: '$memberCount/2',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _MetricTile(
                  theme: widget.theme,
                  label: '授权设备',
                  value: '$deviceCount 台',
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _MetricTile(
                  theme: widget.theme,
                  label: '暗室同步',
                  value: '0%',
                ),
              ),
            ],
          ),
          if (!space.isPaired) ...<Widget>[
            const SizedBox(height: 12),
            Builder(
              builder: (_) {
                final bool isLivePending =
                    space.pairingState == CouplePairingState.pairingPending &&
                    _currentRitualStep == 2;
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.surfaceSecondary.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            isLivePending
                                ? Icons.hourglass_top_rounded
                                : Icons.lock_outline_rounded,
                            size: 16,
                            color: widget.theme.accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              space.pairingState ==
                                      CouplePairingState.unboundLocalCopy
                                  ? '已体面解绑 · 本地照片与悄悄话副本完好留存，已恢复 0 字节外联'
                                  : (isLivePending
                                        ? '火漆配对等待中 · 请让伴侣扫码或随时取消本次邀请'
                                        : '未配对单人模式物理 0 字节外联，随时可开启火漆信物配对'),
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.textSecondary,
                                fontSize: 11.8,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (isLivePending) ...<Widget>[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerRight,
                          child: Semantics(
                            button: true,
                            enabled: !_isUiBusy,
                            label: '取消本次待配对邀请',
                            child: SpringPressable(
                              key: const Key(
                                'overview_cancel_pending_pairing_btn',
                              ),
                              onTap: _isUiBusy
                                  ? null
                                  : _handleCancelPendingPairing,
                              borderRadius: 999,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  minWidth: 44,
                                  minHeight: 44,
                                ),
                                child: Align(
                                  widthFactor: 1.0,
                                  alignment: Alignment.center,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 8,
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
                                      '取消本次配对',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: _isUiBusy
                                                ? widget.theme.textSecondary
                                                : widget.theme.dangerColor,
                                            fontSize: 11.4,
                                            fontWeight: FontWeight.w500,
                                          ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickFeatureNavCard() {
    final items = <({String keyId, String label, IconData icon, VoidCallback? onTap})>[
      if (widget.onOpenSyncCenter != null)
        (
          keyId: 'hub_quick_nav_sync',
          label: '同步与流量审计',
          icon: Icons.sync_lock_rounded,
          onTap: widget.onOpenSyncCenter,
        ),
      if (widget.onOpenActivityFeed != null)
        (
          keyId: 'hub_quick_nav_feed',
          label: '同框动态与回收站',
          icon: Icons.inbox_outlined,
          onTap: widget.onOpenActivityFeed,
        ),
      if (widget.onOpenMatchTriage != null)
        (
          keyId: 'hub_quick_nav_triage',
          label: '双人默契挑图',
          icon: Icons.style_outlined,
          onTap: widget.onOpenMatchTriage,
        ),
    ];
    if (items.isEmpty) return const SizedBox.shrink();
    return OpticalSurfaceCard(
      key: const Key('hub_quick_feature_nav_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            '双人协同快捷入口',
            style: ThemeTypography.sectionHeadingStyle(
              color: widget.theme.textPrimary,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 10),
          for (final item in items) ...<Widget>[
            Semantics(
              button: true,
              label: item.label,
              child: SpringPressable(
                key: Key(item.keyId),
                onTap: item.onTap,
                borderRadius: 14,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(item.icon, size: 18, color: widget.theme.accent),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 13.8,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: widget.theme.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (item != items.last) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildWaxPairingRitualCard(CoupleSpace space) {
    final step = _currentRitualStep;
    return OpticalSurfaceCard(
      key: const Key('wax_pairing_ritual_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(20),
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
                      '火漆信物配对仪式',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '端到端 X25519 + AES-256-GCM 零知识握手',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (space.isPaired && space.safetyVerified)
                Icon(
                  Icons.verified_rounded,
                  size: 22,
                  color: widget.theme.successColor,
                ),
            ],
          ),
          const SizedBox(height: 14),
          _buildStepBar(step, space.safetyVerified),
          const SizedBox(height: 18),
          if (step == 1) _buildRitualStep1(),
          if (step == 2) _buildRitualStep2(),
          if (step == 3) _buildRitualStep3(space),
        ],
      ),
    );
  }

  Widget _buildStepBar(int activeStep, bool verified) {
    const labels = <String>['创建空间', '信物口令', '纹章落印'];
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 290;
        return Row(
          children: List<Widget>.generate(3, (index) {
            final number = index + 1;
            final done = number < activeStep || (number == 3 && verified);
            final active = number == activeStep;
            return Expanded(
              child: Semantics(
                selected: active,
                label:
                    '第 $number 步：${labels[index]}${done ? '，已完成' : (active ? '，进行中' : '')}',
                child: Row(
                  children: <Widget>[
                    Container(
                      width: compact ? 21 : 24,
                      height: compact ? 21 : 24,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: done || active
                            ? widget.theme.controlActiveBg
                            : widget.theme.surfaceSecondary,
                      ),
                      child: done
                          ? Icon(
                              Icons.check_rounded,
                              size: compact ? 12 : 14,
                              color: widget.theme.controlActiveFg,
                            )
                          : Text(
                              '0$number',
                              style: ThemeTypography.monoMetaStyle(
                                color: active
                                    ? widget.theme.controlActiveFg
                                    : widget.theme.textSecondary,
                                fontSize: compact ? 9.8 : 10.5,
                              ),
                            ),
                    ),
                    SizedBox(width: compact ? 4 : 6),
                    Expanded(
                      child: Text(
                        labels[index],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: active || done
                              ? widget.theme.textPrimary
                              : widget.theme.textSecondary,
                          fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                          fontSize: compact ? 11.2 : 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
        );
      },
    );
  }

  Widget _buildRitualStep1() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: _ChoiceCapsule(
                key: const Key('ritual_mode_create'),
                theme: widget.theme,
                label: '发起新空间',
                icon: Icons.auto_awesome_outlined,
                selected: !_joinMode,
                onTap: _isUiBusy
                    ? null
                    : () => setState(() => _joinMode = false),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _ChoiceCapsule(
                key: const Key('ritual_mode_join'),
                theme: widget.theme,
                label: '扫码 / 粘贴加入',
                icon: Icons.qr_code_scanner_rounded,
                selected: _joinMode,
                onTap: _isUiBusy
                    ? null
                    : () => setState(() => _joinMode = true),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (!_joinMode) ...<Widget>[
          TextField(
            key: const Key('pairing_space_name_field'),
            controller: _spaceNameCtrl,
            enabled: !_isUiBusy,
            style: ThemeTypography.bodyStyle(color: widget.theme.textPrimary),
            decoration: _inputDecoration('双人空间名称', '例如：我们的记忆空间'),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('pairing_my_nickname_field'),
            controller: _myNicknameCtrl,
            enabled: !_isUiBusy,
            style: ThemeTypography.bodyStyle(color: widget.theme.textPrimary),
            decoration: _inputDecoration('我的昵称', '例如：林深'),
          ),
          const SizedBox(height: 14),
          Text(
            '选择我的莫兰迪微色点',
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: _morandiSwatches.map((swatch) {
              final selected = swatch.id == _selectedSwatchId;
              return Semantics(
                button: true,
                selected: selected,
                enabled: !_isUiBusy,
                label: '选择微色点：${swatch.label}',
                child: SpringPressable(
                  key: Key('morandi_swatch_${swatch.id}'),
                  onTap: _isUiBusy
                      ? null
                      : () {
                          unawaited(
                            HapticsService.instance.trigger(
                              HapticCue.lightTap,
                            ),
                          );
                          setState(() => _selectedSwatchId = swatch.id);
                          _mergeAndRememberTransportMeta(<String, dynamic>{
                            'myMorandiSwatchId': swatch.id,
                          });
                        },
                  borderRadius: 999,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Align(
                      widthFactor: 1.0,
                      alignment: Alignment.center,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? swatch.color.withValues(alpha: 0.16)
                              : widget.theme.surfaceSecondary.withValues(
                                  alpha: 0.45,
                                ),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: selected
                                ? swatch.color
                                : widget.theme.cardBorderColor,
                            width: selected ? 1.0 : 0.6,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: swatch.color,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                swatch.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.textPrimary,
                                  fontSize: 12,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(growable: false),
          ),
          const SizedBox(height: 16),
          _PrimaryActionButton(
            key: const Key('generate_wax_invite_btn'),
            theme: widget.theme,
            label: _isUiBusy ? '正在铸造信物…' : '生成 10 分钟火漆信物',
            icon: Icons.vpn_key_outlined,
            onTap: _isUiBusy ? null : _handleCreateInvite,
          ),
        ] else ...<Widget>[
          _PrimaryActionButton(
            key: const Key('open_qr_scanner_btn'),
            theme: widget.theme,
            label: _isUiBusy ? '正在核验信物…' : '打开相机扫一扫',
            icon: Icons.qr_code_scanner_rounded,
            onTap: _isUiBusy ? null : _handleOpenCameraScannerForJoin,
          ),
          const SizedBox(height: 10),
          _SecondaryActionButton(
            key: const Key('paste_pairing_payload_btn'),
            theme: widget.theme,
            label: '粘贴完整加密信物',
            icon: Icons.content_paste_rounded,
            onTap: _isUiBusy ? null : _handlePasteJoinPayloadFromClipboard,
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: widget.theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.verified_user_outlined,
                  size: 16,
                  color: widget.theme.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '统一识别伴侣火漆邀请码（withyou://pair）、同账号多设备授权码（withyou://dev）与伴侣回执码（withyou://ack）。6 位短码仅用于当面口头核对。',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 11.6,
                      height: 1.45,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('join_code_input_field'),
            controller: _joinCodeCtrl,
            enabled: !_isUiBusy,
            autocorrect: false,
            enableSuggestions: false,
            minLines: 1,
            maxLines: 3,
            style: ThemeTypography.monoMetaStyle(
              color: widget.theme.textPrimary,
              fontSize: 12.8,
            ),
            decoration: _inputDecoration(
              '或手动粘贴完整加密信物',
              'withyou://pair?v=1&d=… / withyou://dev?…',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _myNicknameCtrl,
            enabled: !_isUiBusy,
            style: ThemeTypography.bodyStyle(color: widget.theme.textPrimary),
            decoration: _inputDecoration('我的昵称', '例如：阿柠'),
          ),
          const SizedBox(height: 14),
          _PrimaryActionButton(
            key: const Key('join_by_code_submit_btn'),
            theme: widget.theme,
            label: _isUiBusy ? '正在解析信物…' : '解析加密信物并加入',
            icon: Icons.shield_outlined,
            onTap: _isUiBusy ? null : _handleJoinByCode,
          ),
        ],
      ],
    );
  }

  Widget _buildRitualStep2() {
    final invite = _activeInvite;
    if (invite == null) {
      final meta = widget.store.space.pendingInviteMeta;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            key: const Key('wax_pending_resume_card'),
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: widget.theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ValueListenableBuilder<int>(
                  valueListenable: _countdownTickNotifier,
                  builder: (context, _, _) {
                    final expired = meta == null || meta.isExpiredAt(_nowMs());
                    final countdown = meta == null
                        ? '00:00'
                        : _formatRemainingCountdownMs(meta.expiresAtMs);
                    return Row(
                      children: <Widget>[
                        Icon(
                          Icons.hourglass_top_rounded,
                          size: 18,
                          color: expired
                              ? widget.theme.dangerColor
                              : widget.theme.accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '上次发起的火漆邀请仍在等待伴侣回执',
                            style: ThemeTypography.sectionHeadingStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 14.8,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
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
                            expired ? '已过期' : '有效期 $countdown',
                            key: const Key('wax_invite_countdown_text'),
                            style: ThemeTypography.monoMetaStyle(
                              color: expired
                                  ? widget.theme.dangerColor
                                  : widget.theme.textPrimary,
                              fontSize: 11.4,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 8),
                Text(
                  '出于零明文密钥安全原则，重启后不直接缓存上次的二维码明文。若伴侣已扫描完成，可直接点击下方核验其回执码；或重新生成新二维码、取消本次配对。',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _PrimaryActionButton(
            key: const Key('partner_scanned_next_btn'),
            theme: widget.theme,
            label: '扫伴侣回执码完成核验',
            icon: Icons.qr_code_scanner_rounded,
            onTap: _isUiBusy ? null : _handleOpenPartnerReceiptSheet,
          ),
          const SizedBox(height: 10),
          Row(
            children: <Widget>[
              Expanded(
                child: _SecondaryActionButton(
                  theme: widget.theme,
                  label: '重新生成二维码',
                  onTap: _isUiBusy ? null : _handleCreateInvite,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _SecondaryActionButton(
                  key: const Key('cancel_pending_pairing_btn'),
                  theme: widget.theme,
                  label: '取消本次配对',
                  onTap: _isUiBusy ? null : _handleCancelPendingPairing,
                ),
              ),
            ],
          ),
        ],
      );
    }

    final compactQrPayload = invite.toCompactQrString();
    final lanListenerReady =
        _pairingLanTransport?.isServerRunning == true ||
        _observedLanTransport?.isServerRunning == true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Column(
            children: <Widget>[
              _AdaptiveStandardQrView(
                key: const Key('wax_pairing_qr_widget'),
                data: compactQrPayload,
                size: 192,
                theme: widget.theme,
                centerSealColor: WaxSealStyle.crimsonSea.waxColor,
                centerSealSymbol: '♡',
                semanticsLabel: '火漆配对标准二维码',
              ),
              const SizedBox(height: 14),
              Text(
                '当面核验短码（供口头核对是否同一张码）',
                textAlign: TextAlign.center,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 11.6,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                _activeSixDigitCode,
                key: const Key('wax_pairing_six_digit_code'),
                style: ThemeTypography.displayNumeralStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 28,
                  letterSpacing: 2.2,
                ),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<int>(
                valueListenable: _countdownTickNotifier,
                builder: (context, _, _) {
                  final expired = invite.isExpiredAt(_nowMs());
                  final countdown = _formatRemainingCountdown(invite);
                  return Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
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
                              Icons.timer_outlined,
                              size: 14,
                              color: expired
                                  ? widget.theme.dangerColor
                                  : widget.theme.accent,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              expired ? '已过期' : '有效期 $countdown',
                              key: const Key('wax_invite_countdown_text'),
                              style: ThemeTypography.monoMetaStyle(
                                color: expired
                                    ? widget.theme.dangerColor
                                    : widget.theme.textPrimary,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Semantics(
                        button: true,
                        enabled: !expired,
                        label: expired ? '加密信物已过期不可复制' : '复制加密信物',
                        child: SpringPressable(
                          key: const Key('copy_wax_payload_btn'),
                          onTap: expired
                              ? null
                              : () {
                                  if (invite.isExpiredAt(_nowMs())) {
                                    GlassToast.show(
                                      context,
                                      '当前火漆信物已超时失效，请重新生成',
                                      theme: widget.theme,
                                      icon: Icons.schedule_rounded,
                                    );
                                    return;
                                  }
                                  unawaited(
                                    Clipboard.setData(
                                      ClipboardData(text: compactQrPayload),
                                    ),
                                  );
                                  GlassToast.show(
                                    context,
                                    '已复制加密信物（含空间主密钥，请仅通过私密渠道发给伴侣并及时清理剪贴板）',
                                    theme: widget.theme,
                                    icon: Icons.qr_code_2_rounded,
                                  );
                                },
                          borderRadius: 999,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Align(
                              widthFactor: 1.0,
                              alignment: Alignment.center,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: widget.theme.cardSurfaceBg.withValues(
                                    alpha: expired ? 0.45 : 1.0,
                                  ),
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
                                      color: expired
                                          ? widget.theme.textSecondary
                                          : widget.theme.accent,
                                    ),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: Text(
                                        expired ? '信物已过期' : '复制加密信物',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style:
                                            ThemeTypography.editorialCaptionStyle(
                                              color: expired
                                                  ? widget.theme.textSecondary
                                                  : widget.theme.textPrimary,
                                              fontSize: 11.8,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Semantics(
                        button: true,
                        label: '复制当面核验短码',
                        child: SpringPressable(
                          key: const Key('copy_wax_code_btn'),
                          onTap: () {
                            unawaited(
                              Clipboard.setData(
                                ClipboardData(text: _activeSixDigitCode),
                              ),
                            );
                            GlassToast.show(
                              context,
                              '已复制当面核验短码 $_activeSixDigitCode',
                              theme: widget.theme,
                              icon: Icons.verified_outlined,
                            );
                          },
                          borderRadius: 999,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Align(
                              widthFactor: 1.0,
                              alignment: Alignment.center,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 7,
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
                                  '复制核验短码',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.editorialCaptionStyle(
                                    color: widget.theme.textSecondary,
                                    fontSize: 11.8,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              if (invite.hasLanEndpoint) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.successColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    lanListenerReady
                        ? '本机局域网监听已就绪 ${invite.lanHost}:${invite.lanPort} · 同 Wi-Fi 扫码后将自动接收公钥回执'
                        : '已内嵌本机局域网地址 ${invite.lanHost}:${invite.lanPort} · 同 Wi-Fi 扫码后可自动回传公钥回执',
                    textAlign: TextAlign.center,
                    style: ThemeTypography.monoMetaStyle(
                      color: widget.theme.successColor,
                      fontSize: 11.0,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.40),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: widget.theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                Icons.swap_horiz_rounded,
                size: 17,
                color: widget.theme.accent,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '请伴侣打开「扫码 / 粘贴加入」扫描上方二维码。同 Wi-Fi 下将自动尝试局域网回传；异地或未自动跳转时，请点击下方按钮扫描或粘贴伴侣的配对回执码。',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.8,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _PrimaryActionButton(
          key: const Key('partner_scanned_next_btn'),
          theme: widget.theme,
          label: '扫伴侣回执码完成核验',
          icon: Icons.qr_code_scanner_rounded,
          onTap: _isUiBusy ? null : _handleOpenPartnerReceiptSheet,
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: _SecondaryActionButton(
                theme: widget.theme,
                label: '重新生成',
                onTap: _isUiBusy ? null : _handleCreateInvite,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _SecondaryActionButton(
                key: const Key('cancel_pending_pairing_btn'),
                theme: widget.theme,
                label: '取消本次配对',
                onTap: _isUiBusy ? null : _handleCancelPendingPairing,
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSafetyEmblemTile(
    SafetySealEmblem emblem,
    int index, {
    required bool verified,
  }) {
    final checked = verified || _checkedEmblemIndices.contains(index);
    return Semantics(
      button: !verified,
      checked: checked,
      label: '第 ${index + 1} 枚安全纹章：${emblem.label}${checked ? '，已核对' : ''}',
      child: SpringPressable(
        onTap: verified
            ? null
            : () {
                unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
                setState(() {
                  _emblemMismatchFlagged = false;
                  if (_checkedEmblemIndices.contains(index)) {
                    _checkedEmblemIndices.remove(index);
                  } else {
                    _checkedEmblemIndices.add(index);
                  }
                  _emblemsConfirmedByUser = _checkedEmblemIndices.length == 4;
                });
              },
        borderRadius: 16,
        child: Container(
          key: Key('safety_emblem_$index'),
          constraints: const BoxConstraints(minHeight: 82),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          decoration: BoxDecoration(
            color: verified || checked
                ? widget.theme.successColor.withValues(alpha: 0.10)
                : widget.theme.surfaceSecondary.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: verified || checked
                  ? widget.theme.successColor.withValues(alpha: 0.45)
                  : widget.theme.cardBorderColor,
              width: 0.7,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                '0${index + 1}',
                style: ThemeTypography.monoMetaStyle(
                  color: verified || checked
                      ? widget.theme.successColor
                      : widget.theme.textSecondary,
                  fontSize: 10,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                emblem.symbol,
                style: TextStyle(
                  fontSize: 22,
                  color: verified || checked
                      ? widget.theme.successColor
                      : widget.theme.textPrimary,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                emblem.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRitualStep3(CoupleSpace space) {
    final emblems = space.safetyEmblems;
    final verified = space.safetyVerified;
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final receipt = _myGeneratedReceipt;
    final canStamp =
        !verified &&
        space.isPaired &&
        emblems.length == 4 &&
        !_emblemMismatchFlagged;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (receipt != null) ...<Widget>[
          _buildMyPartnerReceiptCard(receipt),
          const SizedBox(height: 16),
        ] else if (space.isPaired && !verified) ...<Widget>[
          Align(
            alignment: Alignment.centerLeft,
            child: Semantics(
              button: true,
              enabled: !_generatingReceipt,
              label: '展示我的配对回执二维码',
              child: SpringPressable(
                key: const Key('show_my_receipt_qr_btn'),
                onTap: _generatingReceipt
                    ? null
                    : () async {
                        setState(() => _generatingReceipt = true);
                        try {
                          final lan = await widget.store.queryLocalLanAddress();
                          final generated = await widget.store
                              .buildPartnerPairingReceiptAsync(
                                challengeCode: _lastAcceptedChallengeCode,
                                lanHost: lan.host,
                                lanPort: lan.port,
                              );
                          if (!mounted) return;
                          if (generated == null) {
                            GlassToast.show(
                              context,
                              '当前空间状态暂不支持生成配对回执',
                              theme: widget.theme,
                              icon: Icons.info_outline_rounded,
                            );
                            return;
                          }
                          setState(() => _myGeneratedReceipt = generated);
                        } catch (_) {
                          if (!mounted) return;
                          GlassToast.show(
                            context,
                            '生成配对回执失败，请稍后重试',
                            theme: widget.theme,
                            icon: Icons.error_outline_rounded,
                          );
                        } finally {
                          if (mounted) {
                            setState(() => _generatingReceipt = false);
                          }
                        }
                      },
                borderRadius: 999,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  child: Align(
                    widthFactor: 1.0,
                    alignment: Alignment.center,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: widget.theme.surfaceSecondary.withValues(
                          alpha: 0.55,
                        ),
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
                            Icons.qr_code_2_rounded,
                            size: 14,
                            color: widget.theme.accent,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              _generatingReceipt ? '正在生成回执…' : '展示我的配对回执二维码',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.textPrimary,
                                fontSize: 11.8,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        Text(
          verified
              ? '4 枚默契安全纹章已核对落印，你们之间的每一条照片与悄悄话均由双方密钥端到端守护。'
              : '请与伴侣口头或当面核对屏幕上的 4 枚安全纹章完全一致（可轻点逐枚打卡）后，长按下方火漆章 0.8 秒完成同步落印。',
          style: ThemeTypography.bodyStyle(
            color: widget.theme.textSecondary,
            fontSize: 13.4,
          ),
        ),
        const SizedBox(height: 14),
        LayoutBuilder(
          builder: (context, constraints) {
            final useTwoByTwo =
                constraints.maxWidth < 310 && emblems.length == 4;
            if (useTwoByTwo) {
              return Column(
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _buildSafetyEmblemTile(
                          emblems[0],
                          0,
                          verified: verified,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildSafetyEmblemTile(
                          emblems[1],
                          1,
                          verified: verified,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _buildSafetyEmblemTile(
                          emblems[2],
                          2,
                          verified: verified,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _buildSafetyEmblemTile(
                          emblems[3],
                          3,
                          verified: verified,
                        ),
                      ),
                    ],
                  ),
                ],
              );
            }
            return Row(
              children: List<Widget>.generate(emblems.length, (index) {
                return Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                      left: index == 0 ? 0 : 4,
                      right: index == emblems.length - 1 ? 0 : 4,
                    ),
                    child: _buildSafetyEmblemTile(
                      emblems[index],
                      index,
                      verified: verified,
                    ),
                  ),
                );
              }),
            );
          },
        ),
        if (!verified && space.isPaired && emblems.length == 4) ...<Widget>[
          const SizedBox(height: 12),
          Container(
            key: const Key('safety_emblem_confirm_card'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: _emblemMismatchFlagged
                  ? widget.theme.dangerColor.withValues(alpha: 0.10)
                  : widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _emblemMismatchFlagged
                    ? widget.theme.dangerColor.withValues(alpha: 0.45)
                    : (_emblemsConfirmedByUser
                          ? widget.theme.successColor.withValues(alpha: 0.45)
                          : widget.theme.cardBorderColor),
                width: 0.7,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Semantics(
                  button: true,
                  checked: _emblemsConfirmedByUser && !_emblemMismatchFlagged,
                  label: '我已与伴侣核对上述 4 枚安全纹章完全一致',
                  child: SpringPressable(
                    key: const Key('safety_emblem_confirm_checkbox'),
                    onTap: () {
                      unawaited(
                        HapticsService.instance.trigger(HapticCue.lightTap),
                      );
                      setState(() {
                        _emblemMismatchFlagged = false;
                        _emblemsConfirmedByUser = !_emblemsConfirmedByUser;
                        if (_emblemsConfirmedByUser) {
                          _checkedEmblemIndices
                            ..clear()
                            ..addAll(const <int>[0, 1, 2, 3]);
                        } else {
                          _checkedEmblemIndices.clear();
                        }
                      });
                    },
                    borderRadius: 10,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 44),
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            (_emblemsConfirmedByUser && !_emblemMismatchFlagged)
                                ? Icons.check_box_rounded
                                : Icons.check_box_outline_blank_rounded,
                            size: 19,
                            color:
                                (_emblemsConfirmedByUser &&
                                    !_emblemMismatchFlagged)
                                ? widget.theme.successColor
                                : widget.theme.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '我已与伴侣核对上述 4 枚安全纹章完全一致',
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.textPrimary,
                                fontSize: 12.2,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerRight,
                  child: Semantics(
                    button: true,
                    label: _emblemMismatchFlagged
                        ? '已标记纹章存在差异，点击解除锁定'
                        : '纹章不一致，立即拦截落印',
                    child: SpringPressable(
                      key: const Key('safety_emblem_mismatch_btn'),
                      onTap: () {
                        unawaited(
                          HapticsService.instance.trigger(HapticCue.lightTap),
                        );
                        setState(() {
                          _emblemMismatchFlagged = !_emblemMismatchFlagged;
                          if (_emblemMismatchFlagged) {
                            _emblemsConfirmedByUser = false;
                            _checkedEmblemIndices.clear();
                          }
                        });
                        if (_emblemMismatchFlagged) {
                          GlassToast.show(
                            context,
                            '已拦截火漆落印；若双机纹章不一致，请切勿继续同步并立即解绑',
                            theme: widget.theme,
                            icon: Icons.gpp_maybe_outlined,
                          );
                        }
                      },
                      borderRadius: 999,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Align(
                          widthFactor: 1.0,
                          alignment: Alignment.center,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 6,
                            ),
                            child: Text(
                              _emblemMismatchFlagged
                                  ? '已标记存在差异（点击恢复核对）'
                                  : '纹章不一致？点击拦截落印',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: _emblemMismatchFlagged
                                    ? widget.theme.dangerColor
                                    : widget.theme.textSecondary,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 18),
        Center(
          child: Column(
            children: <Widget>[
              Semantics(
                button: true,
                enabled: canStamp,
                label: verified
                    ? '火漆已落印验真'
                    : (_emblemMismatchFlagged
                          ? '纹章存在差异，火漆落印已锁定'
                          : '确认 4 枚安全纹章一致后，长按 0.8 秒火漆章完成同步落印'),
                child: Listener(
                  key: const Key('wax_seal_hold_button'),
                  onPointerDown: verified
                      ? null
                      : (event) => _startSealHold(event.pointer),
                  onPointerUp: verified
                      ? null
                      : (event) => _cancelSealHold(event.pointer),
                  onPointerCancel: verified
                      ? null
                      : (event) => _cancelSealHold(event.pointer),
                  child: RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _sealHoldCtrl,
                      builder: (context, child) {
                        final progress = verified ? 1.0 : _sealHoldCtrl.value;
                        final scale = reduceMotion
                            ? 1.0
                            : (_isHoldingSeal ? (1.0 - progress * 0.06) : 1.0);
                        return Transform.scale(
                          scale: scale,
                          child: SizedBox(
                            width: 112,
                            height: 112,
                            child: CustomPaint(
                              painter: _SealProgressRingPainter(
                                progress: progress,
                                trackColor: widget.theme.cardBorderColor,
                                progressColor: verified
                                    ? widget.theme.successColor
                                    : widget.theme.warmGoldInk,
                              ),
                              child: Center(
                                child: WaxSealMedallionWidget(
                                  style: verified
                                      ? WaxSealStyle.pineStar
                                      : WaxSealStyle.crimsonSea,
                                  size: 84,
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              AnimatedBuilder(
                animation: _sealHoldCtrl,
                builder: (context, _) {
                  final text = verified
                      ? '火漆已同步落印 · 安全指纹 ${space.spaceKeyFingerprint.isEmpty ? '已锁定' : space.spaceKeyFingerprint.substring(0, math.min(8, space.spaceKeyFingerprint.length)).toUpperCase()}'
                      : (_emblemMismatchFlagged
                            ? '已锁定落印 · 请与伴侣核对无误或点击下方「解除绑定」'
                            : (_isHoldingSeal
                                  ? '确认 4 枚纹章一致 · 落印中 ${(0.8 * (1.0 - _sealHoldCtrl.value)).clamp(0.0, 0.8).toStringAsFixed(1)}s…'
                                  : '确认纹章一致后，长按火漆章 0.8s 触发线性马达同步落印'));
                  return Text(
                    text,
                    key: const Key('wax_seal_hold_hint'),
                    textAlign: TextAlign.center,
                    style: ThemeTypography.monoMetaStyle(
                      color: verified
                          ? widget.theme.successColor
                          : (_emblemMismatchFlagged
                                ? widget.theme.dangerColor
                                : widget.theme.textSecondary),
                      fontSize: 12,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMyPartnerReceiptCard(PartnerPairingReceipt receipt) {
    final compactReceipt = receipt.toCompactQrString();
    return Container(
      key: const Key('my_partner_receipt_card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: _receiptLanAutoSent
              ? widget.theme.successColor.withValues(alpha: 0.45)
              : widget.theme.cardBorderColor,
          width: 0.7,
        ),
      ),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                _receiptLanAutoSent
                    ? Icons.wifi_tethering_rounded
                    : Icons.qr_code_2_rounded,
                size: 16,
                color: _receiptLanAutoSent
                    ? widget.theme.successColor
                    : widget.theme.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '我的配对回执二维码',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 14.5,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: _receiptLanAutoSent
                      ? widget.theme.successColor.withValues(alpha: 0.14)
                      : widget.theme.accentSoft,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _receiptLanAutoSent ? '已自动回传' : '请让对方扫码',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: _receiptLanAutoSent
                        ? widget.theme.successColor
                        : widget.theme.accent,
                    fontSize: 10.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _receiptLanAutoSent
                ? '已通过局域网将你的真实公钥回执发给发起方；若对方未自动跳转，也可直接扫下方二维码或复制发给对方。'
                : '请发起方点击「扫伴侣回执码完成核验」扫描下方二维码，或点击复制回执通过私密渠道发给对方，双机 4 枚纹章即严格一致。',
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.textSecondary,
              fontSize: 11.6,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 12),
          _AdaptiveStandardQrView(
            key: const Key('partner_receipt_qr_widget'),
            data: compactReceipt,
            size: 168,
            theme: widget.theme,
            centerSealColor: widget.theme.successColor,
            centerSealSymbol: '✓',
            semanticsLabel: '我的配对回执二维码',
          ),
          const SizedBox(height: 10),
          Semantics(
            button: true,
            label: '复制加密配对回执',
            child: SpringPressable(
              key: const Key('copy_partner_receipt_btn'),
              onTap: () {
                unawaited(
                  Clipboard.setData(ClipboardData(text: compactReceipt)),
                );
                GlassToast.show(
                  context,
                  '已复制加密配对回执，可直接发送给发起方粘贴核验',
                  theme: widget.theme,
                  icon: Icons.copy_rounded,
                );
              },
              borderRadius: 999,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: Align(
                  widthFactor: 1.0,
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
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
                          size: 14,
                          color: widget.theme.accent,
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            '复制加密回执（异地发送）',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<CoupleActivityEvent> _recentPartnerDeviceJoinedEvents() {
    if (!widget.store.isPaired) return const <CoupleActivityEvent>[];
    final String myId = widget.store.myMemberId;
    final int nowMs = _nowMs();
    const int sevenDaysMs = 7 * 24 * 60 * 60 * 1000;
    return widget.store.aggregatedActivities
        .where(
          (event) =>
              event.kind == CoupleActivityKind.deviceJoined &&
              event.actorMemberId != myId &&
              (!event.isRead ||
                  (event.lastAtMs > 0 && nowMs - event.lastAtMs <= sevenDaysMs)),
        )
        .toList(growable: false);
  }

  Widget _buildMembersDevicesCard(CoupleSpace space, {required bool isWide}) {
    final members = space.members;
    final List<CoupleActivityEvent> recentPartnerDevices =
        _recentPartnerDeviceJoinedEvents();
    return OpticalSurfaceCard(
      key: const Key('members_devices_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          LayoutBuilder(
            builder: (hdrCtx, hdrConstraints) {
              final double textScale = MediaQuery.textScalerOf(
                hdrCtx,
              ).scale(1.0);
              final bool stackAddBtn =
                  space.isPaired &&
                  (hdrConstraints.maxWidth < 330.0 ||
                      (hdrConstraints.maxWidth < 400.0 && textScale >= 1.35));

              final Widget titleBlock = Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '成员与多设备管理',
                    maxLines: stackAddBtn ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 16.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '2 位成员 × 每人上限 ${CoupleMember.maxDevicesPerMember} 台设备透明协同',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                    ),
                  ),
                ],
              );

              final Widget addBtn = Semantics(
                button: true,
                enabled: !_isUiBusy,
                label: '添加第二台设备码',
                child: SpringPressable(
                  key: const Key('open_add_device_sheet_btn'),
                  onTap: _isUiBusy ? null : _openAddDeviceSheet,
                  borderRadius: 999,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Align(
                      widthFactor: 1.0,
                      alignment: Alignment.center,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: widget.theme.controlActiveBg.withValues(
                            alpha: _isUiBusy ? 0.55 : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.add_rounded,
                              size: 15,
                              color: widget.theme.controlActiveFg,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                '添加第二台设备码',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.controlActiveFg,
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );

              if (stackAddBtn) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    titleBlock,
                    const SizedBox(height: 8),
                    Align(alignment: Alignment.centerLeft, child: addBtn),
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: titleBlock),
                  if (space.isPaired) ...<Widget>[
                    const SizedBox(width: 8),
                    Flexible(flex: 0, child: addBtn),
                  ],
                ],
              );
            },
          ),
          if (recentPartnerDevices.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              key: const Key('partner_recent_device_joined_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.amberInk.withValues(
                  alpha: widget.theme.isLight ? 0.10 : 0.16,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: widget.theme.amberInk.withValues(alpha: 0.42),
                  width: 0.7,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.devices_other_rounded,
                      size: 16,
                      color: widget.theme.amberInk,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          recentPartnerDevices.length > 1
                              ? '透明公告：伴侣近期新增了 ${recentPartnerDevices.length} 台授权设备'
                              : '透明公告：伴侣近期新增了授权设备',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${recentPartnerDevices.first.summaryText.isNotEmpty ? recentPartnerDevices.first.summaryText : '伴侣新增了一台同步设备'} · ${_formatUnboundDateTime(recentPartnerDevices.first.lastAtMs)}（如非伴侣本人操作请及时核对）',
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                            fontSize: 11.4,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (!space.isPaired) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              key: const Key('add_device_requires_pairing_hint'),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: widget.theme.surfaceSecondary.withValues(alpha: 0.42),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: widget.theme.cardBorderColor,
                  width: 0.6,
                ),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    Icons.devices_other_rounded,
                    size: 15,
                    color: widget.theme.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '完成双人配对后，可将本人平板/备用机接入同一空间（不占伴侣名额）',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 11.6,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (isWide && members.length == 2)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(child: _buildMemberBlock(members[0])),
                const SizedBox(width: 12),
                Expanded(child: _buildMemberBlock(members[1])),
              ],
            )
          else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var i = 0; i < members.length; i++) ...<Widget>[
                  _buildMemberBlock(members[i]),
                  if (i < members.length - 1) const SizedBox(height: 12),
                ],
                if (members.length < CoupleSpace.maxMembers) ...<Widget>[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: widget.theme.surfaceSecondary.withValues(
                        alpha: 0.35,
                      ),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: widget.theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.person_add_alt_1_outlined,
                          size: 18,
                          color: widget.theme.textSecondary,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            '伴侣席位 · 完成火漆配对后自动锁定（上限 2 位）',
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildMemberBlock(CoupleMember member) {
    final isMe = member.role == CoupleMemberRole.me;
    final dotColor = isMe ? _selectedSwatch.color : widget.theme.accent;
    final rawName = member.displayName.trim();
    final headingName = rawName.isEmpty ? member.role.defaultLabel : rawName;
    final roleBadge = isMe ? '本人' : '伴侣';

    final int deviceCount = member.devices.length;
    final bool atQuotaLimit = deviceCount >= CoupleMember.maxDevicesPerMember;

    return Container(
      key: Key('member_block_${member.role.storageValue}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dotColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        headingName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 14.5,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: isMe
                            ? widget.theme.accentSoft
                            : widget.theme.cardSurfaceBg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isMe
                              ? widget.theme.accent.withValues(alpha: 0.32)
                              : widget.theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        roleBadge,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: isMe
                              ? widget.theme.accent
                              : widget.theme.textSecondary,
                          fontSize: 10.6,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                flex: 0,
                child: Text(
                  '$deviceCount/${CoupleMember.maxDevicesPerMember} 台设备',
                  key: Key('member_device_quota_${member.role.storageValue}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.monoMetaStyle(
                    color: atQuotaLimit
                        ? widget.theme.amberInk
                        : widget.theme.textSecondary,
                    fontSize: 11.2,
                    fontWeight: atQuotaLimit
                        ? FontWeight.w600
                        : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (var i = 0; i < member.devices.length; i++) ...<Widget>[
            _buildDeviceRow(member.devices[i], isMyMember: isMe),
            if (i < member.devices.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildDeviceRow(SyncDevice device, {required bool isMyMember}) {
    final bool canRevoke = isMyMember && !device.isCurrentDevice;
    final bool revoking = _revokingDeviceIds.contains(device.deviceId);
    final String metaLine = device.addedAtMs > 0
        ? '${device.formFactor.label} · v${device.appVersion} · 接入 ${_formatUnboundDateTime(device.addedAtMs)}'
        : '${device.formFactor.label} · v${device.appVersion}';

    final Widget statusBadge = Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: device.isCurrentDevice
            ? widget.theme.accentSoft
            : (device.isOnline
                  ? widget.theme.successColor.withValues(alpha: 0.14)
                  : widget.theme.surfaceSecondary),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        device.isCurrentDevice ? '本机' : (device.isOnline ? '在线' : '待机'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ThemeTypography.editorialCaptionStyle(
          color: device.isCurrentDevice
              ? widget.theme.accent
              : (device.isOnline
                    ? widget.theme.successColor
                    : widget.theme.textSecondary),
          fontSize: 11,
          fontWeight: FontWeight.w500,
        ),
      ),
    );

    final Widget? revokeBtn = canRevoke
        ? Semantics(
            button: true,
            enabled: !revoking && !_isUiBusy,
            label: '移除设备 ${device.deviceName}',
            child: SpringPressable(
              key: Key('revoke_device_btn_${device.deviceId}'),
              onTap: (revoking || _isUiBusy)
                  ? null
                  : () => _confirmRevokeMyDevice(device),
              borderRadius: 999,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: Align(
                  widthFactor: 1.0,
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.dangerColor.withValues(
                        alpha: (revoking || _isUiBusy) ? 0.05 : 0.10,
                      ),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: widget.theme.dangerColor.withValues(
                          alpha: (revoking || _isUiBusy) ? 0.2 : 0.35,
                        ),
                        width: 0.6,
                      ),
                    ),
                    child: Text(
                      revoking ? '移除中…' : '移除',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.dangerColor.withValues(
                          alpha: (revoking || _isUiBusy) ? 0.5 : 1.0,
                        ),
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          )
        : null;

    return Container(
      key: Key('device_tile_${device.deviceId}'),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: widget.theme.cardSurfaceBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: LayoutBuilder(
        builder: (rowCtx, rowConstraints) {
          final double textScale = MediaQuery.textScalerOf(rowCtx).scale(1.0);
          final bool stackActionsBelow =
              canRevoke &&
              (rowConstraints.maxWidth < 290.0 ||
                  (rowConstraints.maxWidth < 360.0 && textScale >= 1.35));

          final Widget infoRow = Row(
            children: <Widget>[
              Icon(
                _iconForFormFactor(device.formFactor),
                size: 18,
                color: widget.theme.accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      device.deviceName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 13.4,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Text(
                      metaLine,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 10.8,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );

          if (stackActionsBelow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                infoRow,
                const SizedBox(height: 6),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    statusBadge,
                    if (revokeBtn != null) ...<Widget>[
                      const SizedBox(width: 6),
                      revokeBtn,
                    ],
                  ],
                ),
              ],
            );
          }

          return Row(
            children: <Widget>[
              Expanded(child: infoRow),
              const SizedBox(width: 8),
              statusBadge,
              if (revokeBtn != null) ...<Widget>[
                const SizedBox(width: 4),
                revokeBtn,
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildGracefulUnbindCard() {
    return OpticalSurfaceCard(
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: LayoutBuilder(
        builder: (cardCtx, cardConstraints) {
          final double textScale = MediaQuery.textScalerOf(cardCtx).scale(1.0);
          final bool stackBtn =
              cardConstraints.maxWidth < 290.0 ||
              (cardConstraints.maxWidth < 360.0 && textScale >= 1.35);

          final Widget copyBlock = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '体面解除绑定',
                style: ThemeTypography.sectionHeadingStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '随时停止同步，双方完整保留本地全部照片与悄悄话副本',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ],
          );

          final Widget unbindBtn = Semantics(
            button: true,
            enabled: !_isUiBusy,
            label: '打开体面解除绑定确认弹层',
            child: SpringPressable(
              key: const Key('open_graceful_unbind_btn'),
              onTap: _isUiBusy ? null : _openGracefulUnbindSheet,
              borderRadius: 999,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                child: Align(
                  widthFactor: 1.0,
                  alignment: Alignment.center,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.dangerColor.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: widget.theme.dangerColor.withValues(alpha: 0.35),
                        width: 0.6,
                      ),
                    ),
                    child: Text(
                      '解除绑定',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.dangerColor,
                        fontSize: 12.2,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

          if (stackBtn) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                copyBlock,
                const SizedBox(height: 10),
                Align(alignment: Alignment.centerRight, child: unbindBtn),
              ],
            );
          }
          return Row(
            children: <Widget>[
              Expanded(child: copyBlock),
              const SizedBox(width: 12),
              unbindBtn,
            ],
          );
        },
      ),
    );
  }

  InputDecoration _inputDecoration(String label, String hint) {
    return InputDecoration(
      labelText: label,
      hintText: hint,
      filled: true,
      fillColor: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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

  IconData _iconForFormFactor(DeviceFormFactor factor) => switch (factor) {
    DeviceFormFactor.phone => Icons.smartphone_rounded,
    DeviceFormFactor.tablet => Icons.tablet_mac_rounded,
    DeviceFormFactor.foldable => Icons.devices_fold_rounded,
    DeviceFormFactor.desktop => Icons.laptop_mac_rounded,
    DeviceFormFactor.unknown => Icons.devices_other_rounded,
  };
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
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
              fontSize: 11.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: ThemeTypography.numeralStyle(
              color: theme.textPrimary,
              fontSize: 16.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChoiceCapsule extends StatelessWidget {
  const _ChoiceCapsule({
    super.key,
    required this.theme,
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      selected: selected,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 14,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? theme.controlActiveBg.withValues(alpha: enabled ? 1.0 : 0.45)
                : theme.surfaceSecondary.withValues(alpha: enabled ? 0.5 : 0.3),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? Colors.transparent : theme.cardBorderColor,
              width: 0.6,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(
                icon,
                size: 16,
                color: selected
                    ? theme.controlActiveFg.withValues(
                        alpha: enabled ? 1.0 : 0.65,
                      )
                    : theme.textSecondary,
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: selected
                        ? theme.controlActiveFg.withValues(
                            alpha: enabled ? 1.0 : 0.65,
                          )
                        : (enabled ? theme.textPrimary : theme.textSecondary),
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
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

class _PrimaryActionButton extends StatelessWidget {
  const _PrimaryActionButton({
    super.key,
    required this.theme,
    required this.label,
    this.icon,
    this.backgroundColor,
    this.foregroundColor,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData? icon;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor ?? theme.controlActiveBg;
    final fg = foregroundColor ?? theme.controlActiveFg;
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: enabled ? bg : bg.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: 17, color: fg),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: fg,
                    fontSize: 14,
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

class _SecondaryActionButton extends StatelessWidget {
  const _SecondaryActionButton({
    super.key,
    required this.theme,
    required this.label,
    this.icon,
    required this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final IconData? icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        onTap: onTap,
        borderRadius: 16,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: theme.surfaceSecondary.withValues(
              alpha: enabled ? 0.6 : 0.35,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.cardBorderColor, width: 0.6),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(
                  icon,
                  size: 17,
                  color: enabled ? theme.accent : theme.textSecondary,
                ),
                const SizedBox(width: 6),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: enabled ? theme.textPrimary : theme.textSecondary,
                    fontSize: 14,
                    fontWeight: FontWeight.w500,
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

class _PromiseBullet extends StatelessWidget {
  const _PromiseBullet({
    required this.theme,
    required this.icon,
    required this.text,
  });

  final AdaptivePhotoTheme theme;
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 17, color: theme.accent),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            text,
            style: ThemeTypography.bodyStyle(
              color: theme.textPrimary,
              fontSize: 13.2,
              height: 1.48,
            ),
          ),
        ),
      ],
    );
  }
}

/// 自适应容错 ISO/IEC 18004 标准二维码视图：
/// - `QrCodeEncoder` Version 18 容量上限：ECC-Q <= 394 B、ECC-M <= 560 B、ECC-L <= 718 B；
/// - 载荷 `<= 390 B` 时启用居中火漆微章（自动 ECC-Q 25% 容错）；
/// - 载荷在 `391..714 B` 区间时自动降档至无遮挡 ECC-M / ECC-L，确保 100% 合法可扫且绝不抛容量异常；
/// - 极端超长文本降级为「复制完整加密信物」提示卡。
class _AdaptiveStandardQrView extends StatelessWidget {
  const _AdaptiveStandardQrView({
    super.key,
    required this.data,
    required this.size,
    required this.theme,
    required this.centerSealColor,
    required this.centerSealSymbol,
    required this.semanticsLabel,
  });

  final String data;
  final double size;
  final AdaptivePhotoTheme theme;
  final Color centerSealColor;
  final String centerSealSymbol;
  final String semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final int byteLen = utf8.encode(data).length;
    if (byteLen > 714) {
      return Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: theme.cardSurfaceBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: theme.cardBorderColor, width: 0.6),
        ),
        alignment: Alignment.center,
        child: Text(
          '加密信物较长（$byteLen B），请点下方「复制加密信物」发送给伴侣',
          textAlign: TextAlign.center,
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: 11.4,
            height: 1.45,
          ),
        ),
      );
    }
    final bool canShowSeal = byteLen <= 390;
    final QrErrorCorrectionLevel ecc = canShowSeal
        ? QrErrorCorrectionLevel.quartile
        : (byteLen <= 556
              ? QrErrorCorrectionLevel.medium
              : QrErrorCorrectionLevel.low);

    return StandardQrCodeView(
      data: data,
      size: size,
      errorCorrectionLevel: ecc,
      borderColor: theme.cardBorderColor,
      showCenterSeal: canShowSeal,
      centerSealColor: centerSealColor,
      centerSealSymbol: centerSealSymbol,
      semanticsLabel: semanticsLabel,
    );
  }
}

class _SealProgressRingPainter extends CustomPainter {
  const _SealProgressRingPainter({
    required this.progress,
    required this.trackColor,
    required this.progressColor,
  });

  final double progress;
  final Color trackColor;
  final Color progressColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (math.min(size.width, size.height) / 2) - 4.0;
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..color = trackColor;
    canvas.drawCircle(center, radius, trackPaint);

    if (progress <= 0.001) return;
    final sweepPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0
      ..strokeCap = StrokeCap.round
      ..color = progressColor;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      math.pi * 2 * progress.clamp(0.0, 1.0),
      false,
      sweepPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _SealProgressRingPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.progressColor != progressColor;
  }
}

class _PartnerReceiptInputSheetBody extends StatefulWidget {
  const _PartnerReceiptInputSheetBody({
    required this.theme,
    required this.expectedSpaceId,
    this.expectedChallengeCode = '',
  });

  final AdaptivePhotoTheme theme;
  final String expectedSpaceId;
  final String expectedChallengeCode;

  @override
  State<_PartnerReceiptInputSheetBody> createState() =>
      _PartnerReceiptInputSheetBodyState();
}

class _PartnerReceiptInputSheetBodyState
    extends State<_PartnerReceiptInputSheetBody> {
  final TextEditingController _receiptCtrl = TextEditingController();
  String? _errorText;
  bool _busy = false;

  @override
  void dispose() {
    _receiptCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanReceipt() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    String? scanned;
    try {
      scanned = await openQrScannerPage(
        context,
        theme: widget.theme,
        title: '扫描伴侣配对回执码',
        hint: '请对准伴侣屏幕上的「我的配对回执二维码」',
      );
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = '无法打开相机扫码，请改用粘贴方式输入回执');
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted || scanned == null || scanned.trim().isEmpty) return;
    _validateAndSubmit(scanned.trim());
  }

  Future<void> _pasteFromClipboard() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    String text = '';
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text?.trim() ?? '';
    } catch (_) {
      if (mounted) {
        setState(() => _errorText = '读取剪贴板失败，请手动粘贴到下方输入框');
      }
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    if (text.isEmpty) {
      setState(() => _errorText = '剪贴板为空，请先复制伴侣发来的回执码');
      return;
    }
    _receiptCtrl.text = text;
    _validateAndSubmit(text);
  }

  void _validateAndSubmit(String raw) {
    if (_busy) return;
    final clean = raw.trim();
    if (clean.isEmpty) {
      setState(() => _errorText = '请扫码或粘贴伴侣的配对回执码（withyou://ack?…）');
      return;
    }
    final parsed = PartnerPairingReceipt.tryParseQrOrJson(clean);
    if (parsed == null) {
      setState(() => _errorText = '格式未识别，请确认复制了完整的 withyou://ack?… 回执');
      return;
    }
    if (parsed.spaceId != widget.expectedSpaceId) {
      setState(() => _errorText = '该回执不属于当前邀请的空间，请核对后重试');
      return;
    }
    if (widget.expectedChallengeCode.isNotEmpty &&
        parsed.challengeCode.trim() != widget.expectedChallengeCode.trim()) {
      setState(() => _errorText = '该回执核验口令与当前火漆邀请不一致，请让伴侣重新扫码');
      return;
    }
    setState(() => _busy = true);
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(clean);
    } else if (mounted) {
      setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      child: KeyboardAwareSheetWrapper(
        theme: widget.theme,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _PrimaryActionButton(
              key: const Key('scan_partner_receipt_btn'),
              theme: widget.theme,
              label: _busy ? '正在处理…' : '打开相机扫描伴侣回执码',
              icon: Icons.qr_code_scanner_rounded,
              onTap: _busy ? null : _scanReceipt,
            ),
            const SizedBox(height: 10),
            _SecondaryActionButton(
              key: const Key('clipboard_partner_receipt_btn'),
              theme: widget.theme,
              label: '从剪贴板一键粘贴回执',
              icon: Icons.content_paste_rounded,
              onTap: _busy ? null : _pasteFromClipboard,
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('paste_partner_receipt_field'),
              controller: _receiptCtrl,
              enabled: !_busy,
              autocorrect: false,
              enableSuggestions: false,
              minLines: 2,
              maxLines: 4,
              onChanged: (_) {
                if (_errorText != null) {
                  setState(() => _errorText = null);
                }
              },
              style: ThemeTypography.monoMetaStyle(
                color: widget.theme.textPrimary,
                fontSize: 12.4,
              ),
              decoration: InputDecoration(
                labelText: '或手动粘贴加密回执',
                hintText: 'withyou://ack?v=1&d=…',
                filled: true,
                fillColor: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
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
              ),
            ),
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _errorText!,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.dangerColor,
                  fontSize: 12,
                ),
              ),
            ],
            const SizedBox(height: 16),
            _PrimaryActionButton(
              key: const Key('submit_partner_receipt_btn'),
              theme: widget.theme,
              label: '核验回执并比对安全纹章',
              icon: Icons.verified_user_outlined,
              onTap: _busy ? null : () => _validateAndSubmit(_receiptCtrl.text),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddDeviceSheetBody extends StatefulWidget {
  const _AddDeviceSheetBody({
    required this.store,
    required this.theme,
    required this.formattedCode,
    required this.authPayload,
    required this.hostContext,
    required this.iconForFormFactor,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String formattedCode;
  final SameAccountDeviceAuthPayload? authPayload;
  final BuildContext hostContext;
  final IconData Function(DeviceFormFactor) iconForFormFactor;

  @override
  State<_AddDeviceSheetBody> createState() => _AddDeviceSheetBodyState();
}

class _AddDeviceSheetBodyState extends State<_AddDeviceSheetBody> {
  final TextEditingController _nameCtrl = TextEditingController(text: '我的横屏平板');
  DeviceFormFactor _selectedFactor = DeviceFormFactor.tablet;
  bool _submitting = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  void _handleConfirmAddDevice() {
    if (_submitting) return;
    final devName = _nameCtrl.text.trim().isEmpty
        ? '我的${_selectedFactor.label}'
        : _nameCtrl.text.trim();
    setState(() => _submitting = true);
    try {
      widget.store.addMyAdditionalDevice(
        deviceName: devName,
        formFactor: _selectedFactor,
      );
    } on PairingExclusiveLockException catch (e) {
      if (mounted) setState(() => _submitting = false);
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          e.message,
          theme: widget.theme,
          icon: Icons.devices_other_rounded,
        );
      }
      return;
    } on SyncSecurityViolationException {
      if (mounted) setState(() => _submitting = false);
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          '设备名称包含受保护系统词，请更换后重试',
          theme: widget.theme,
          icon: Icons.shield_outlined,
        );
      }
      return;
    } catch (_) {
      if (mounted) setState(() => _submitting = false);
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          '绑定设备失败，请检查设备名称后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    } else if (mounted) {
      setState(() => _submitting = false);
    }
    if (widget.hostContext.mounted) {
      GlassToast.show(
        widget.hostContext,
        '已添加「$devName」，不占用伴侣成员名额',
        theme: widget.theme,
        icon: Icons.check_circle_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final authPayload = widget.authPayload;
    final compactAuthQr = authPayload?.toCompactQrString();

    return SingleChildScrollView(
      child: KeyboardAwareSheetWrapper(
        theme: widget.theme,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.warmGoldInk.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: widget.theme.warmGoldInk.withValues(alpha: 0.35),
                  width: 0.6,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.shield_outlined,
                      size: 16,
                      color: widget.theme.warmGoldInk,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '此码含本空间主密钥，仅限本人第二台设备（5 分钟有效、一次性作废），新增设备将实时同步显示给伴侣。隐私暗室（Vault）永远仅存于本机物理隔离区，绝不跨设备同步。',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 11.6,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            OpticalSurfaceCard(
              theme: widget.theme,
              color: widget.theme.surfaceSecondary.withValues(
                alpha: widget.theme.isLight ? 0.55 : 0.72,
              ),
              padding: const EdgeInsets.all(14),
              suppressShadow: true,
              showRim: false,
              child: compactAuthQr != null
                  ? Column(
                      children: <Widget>[
                        _AdaptiveStandardQrView(
                          key: const Key('add_device_qr_widget'),
                          data: compactAuthQr,
                          size: 168,
                          theme: widget.theme,
                          centerSealColor: WaxSealStyle.crimsonSea.waxColor,
                          centerSealSymbol: '♡',
                          semanticsLabel: '同账号多设备授权标准二维码',
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '同账号多设备授权码（5 分钟有效 · 一次性作废）',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          widget.formattedCode,
                          key: const Key('add_device_auth_code'),
                          style: ThemeTypography.numeralStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '在你的第二台设备（如横屏平板）点击「扫码 / 粘贴加入」扫描此码，即可导入空间主密钥且不占伴侣名额；隐私暗室永不跨设备同步。',
                          textAlign: TextAlign.center,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.textSecondary,
                            fontSize: 11.5,
                            height: 1.45,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Semantics(
                          button: true,
                          label: '复制加密授权码（含空间主密钥）',
                          child: SpringPressable(
                            key: const Key('copy_add_device_payload_btn'),
                            onTap: () {
                              unawaited(
                                Clipboard.setData(
                                  ClipboardData(text: compactAuthQr),
                                ),
                              );
                              if (widget.hostContext.mounted) {
                                GlassToast.show(
                                  widget.hostContext,
                                  '已复制设备授权码（含空间主密钥，请仅用于本人设备并及时清理剪贴板）',
                                  theme: widget.theme,
                                  icon: Icons.copy_rounded,
                                );
                              }
                            },
                            borderRadius: 999,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Align(
                                widthFactor: 1.0,
                                alignment: Alignment.center,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 8,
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
                                          '复制加密授权码',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style:
                                              ThemeTypography.editorialCaptionStyle(
                                                color: widget.theme.textPrimary,
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w500,
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    )
                  : Row(
                      children: <Widget>[
                        Container(
                          width: 46,
                          height: 46,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: widget.theme.accentSoft,
                          ),
                          child: Icon(
                            Icons.devices_other_rounded,
                            size: 22,
                            color: widget.theme.accent,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '同账号多设备登记',
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: widget.theme.textPrimary,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                widget.formattedCode,
                                key: const Key('add_device_auth_code'),
                                style: ThemeTypography.monoMetaStyle(
                                  color: widget.theme.accent,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '完成火漆配对后将自动生成跨设备标准扫码授权码；单人态也可先登记设备名称。隐私暗室永不跨设备同步。',
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.textSecondary,
                                  fontSize: 11.4,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
            ),
            const SizedBox(height: 16),
            Text(
              '设备形态',
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <DeviceFormFactor>[
                DeviceFormFactor.tablet,
                DeviceFormFactor.phone,
                DeviceFormFactor.foldable,
              ].map((factor) {
                final selected = _selectedFactor == factor;
                return _ChoiceCapsule(
                  key: Key('device_factor_${factor.storageValue}'),
                  theme: widget.theme,
                  label: factor.label,
                  icon: widget.iconForFormFactor(factor),
                  selected: selected,
                  onTap: _submitting
                      ? null
                      : () {
                          unawaited(
                            HapticsService.instance.trigger(
                              HapticCue.glassSwitch,
                            ),
                          );
                          setState(() {
                            _selectedFactor = factor;
                            if (_nameCtrl.text.trim().isEmpty ||
                                _nameCtrl.text == '我的横屏平板' ||
                                _nameCtrl.text == '我的备用手机' ||
                                _nameCtrl.text == '我的折叠屏') {
                              _nameCtrl.text = switch (factor) {
                                DeviceFormFactor.tablet => '我的横屏平板',
                                DeviceFormFactor.phone => '我的备用手机',
                                DeviceFormFactor.foldable => '我的折叠屏',
                                _ => '我的新设备',
                              };
                            }
                          });
                        },
                );
              }).toList(growable: false),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const Key('add_device_name_field'),
              controller: _nameCtrl,
              enabled: !_submitting,
              style: ThemeTypography.bodyStyle(color: widget.theme.textPrimary),
              decoration: InputDecoration(
                labelText: '设备名称',
                hintText: '例如：我的横屏平板',
                filled: true,
                fillColor: widget.theme.surfaceSecondary.withValues(
                  alpha: 0.45,
                ),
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
              ),
            ),
            const SizedBox(height: 18),
            _PrimaryActionButton(
              key: const Key('confirm_add_device_btn'),
              theme: widget.theme,
              label: _submitting ? '正在绑定…' : '绑定这台设备',
              icon: Icons.devices_other_rounded,
              onTap: _submitting ? null : _handleConfirmAddDevice,
            ),
          ],
        ),
      ),
    );
  }
}
