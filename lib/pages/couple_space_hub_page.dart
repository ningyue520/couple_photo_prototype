import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../services/sync/couple_sync_protocol.dart';
import '../services/sync/lan_realtime_transport.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/qr_code_encoder.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/expandable_otp_capsule.dart';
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
    this.coupleLibraryBridge,
    this.onOpenSyncCenter,
    this.onOpenActivityFeed,
    this.onOpenMatchTriage,
    this.nowMsProvider,
    this.requireExplicitEmblemCheckbox = false,
    this.vaultStore,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final bool embedded;
  final CoupleLibraryBridge? coupleLibraryBridge;
  final VoidCallback? onOpenSyncCenter;
  final VoidCallback? onOpenActivityFeed;
  final VoidCallback? onOpenMatchTriage;
  final int Function()? nowMsProvider;

  /// 若为 true，长按火漆落印前必须先显式勾选「已核对 4 枚安全纹章一致」；
  /// 默认 false 保持既有长按 0.8s 直接落印流程兼容，同时保留显式核对打卡与异常拦截锁。
  final bool requireExplicitEmblemCheckbox;

  /// 可选隐私暗室存储实例，用于在本页展示包含空间主密钥的配对二维码/邀请码时
  /// 成对申请并释放瞬态 `FLAG_SECURE` 防截屏保护。
  final VaultStore? vaultStore;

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

enum _SafetyVerificationDisplayState {
  /// V2 双方身份公钥 + 当前活跃空间主密钥强绑定已核验，且版本与承诺哈希一致
  verifiedSpaceKeyV2,

  /// V2 曾核验，但空间密钥版本已轮换或承诺哈希失配，需重新核对当前纹章
  needsReverifyKeyChanged,

  /// 仅 V1 双方身份公钥已核验（未绑定空间主密钥）
  verifiedIdentityOnlyV1,

  /// 尚未完成核验（包括新加入未继承验真保证的设备）
  unverified,
}

class _CoupleSpaceHubPageState extends State<CoupleSpaceHubPage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const List<_MorandiSwatch> _morandiSwatches = <_MorandiSwatch>[
    _MorandiSwatch(id: 'clay', label: '陶土棕', color: Color(0xFFA97B6C)),
    _MorandiSwatch(id: 'rose', label: '干枯玫瑰', color: Color(0xFFB87C87)),
    _MorandiSwatch(id: 'sage', label: '雾松青', color: Color(0xFF6B8575)),
    _MorandiSwatch(id: 'sea', label: '海盐蓝', color: Color(0xFF6B8498)),
    _MorandiSwatch(id: 'amber', label: '琥珀麦', color: Color(0xFFB89660)),
  ];

  static const Duration _sealHoldDuration = Duration(milliseconds: 800);
  static int _secureTokenSeq = 0;

  late final String _transientScreenSecureToken =
      'couple_space_hub_pairing_${++_secureTokenSeq}';

  /// 跨 Tab / 切页内存缓存：保存当前进程内已启动的真实 LAN 端点，避免重进 Hub 丢端口重开。
  static final Map<String, ({String host, int port})>
  _cachedPairingLanEndpoints = <String, ({String host, int port})>{};

  late final TextEditingController _spaceNameCtrl;
  late final TextEditingController _myNicknameCtrl;
  late final TextEditingController _joinCodeCtrl;
  late final TextEditingController _joinOtpCtrl;
  late final TextEditingController _pendingOtpCtrl;
  late final AnimationController _sealHoldCtrl;
  final ValueNotifier<int> _countdownTickNotifier = ValueNotifier<int>(0);

  VaultStore? _transientSecureStore;
  String _selectedSwatchId = _morandiSwatches.first.id;
  bool _joinMode = false;
  String _rememberedJoinShortCode = '';
  bool _joinShortCodeStaged = false;
  OtpCapsulePhase _joinOtpPhase = OtpCapsulePhase.input;
  Timer? _joinOtpErrorTimer;
  String _joinOtpVerifiedText = '短码核验一致，正在连线…';
  String _joinOtpErrorText = '短码与当前邀请不一致，请重输';
  int _joinOtpResetSeed = 0;
  int _pendingOtpResetSeed = 0;
  bool _customizeExpanded = false;
  bool _privacyVerifyExpanded = false;
  bool _syncingBackfill = false;
  bool _busy = false;
  bool _applyingReceipt = false;
  bool _openingJoinSource = false;
  bool _generatingReceipt = false;
  bool _refreshingInviteLan = false;
  bool _resettingOrphanLock = false;
  bool _confirmingUnverifiedUnbind = false;
  bool _receiptSheetOpen = false;
  bool _addDeviceSheetOpen = false;
  bool _unbindSheetOpen = false;
  final Set<String> _revokingDeviceIds = <String>{};
  String? _connectingPeerId;
  bool _isHoldingSeal = false;
  int? _activeSealPointer;
  int _lastHoldTickQuartile = 0;

  bool _emblemsConfirmedByUser = false;
  bool _emblemMismatchFlagged = false;
  final Set<int> _checkedEmblemIndices = <int>{};
  BoundSafetyEmblemSeal? _activeSafetySeal;
  bool _identityOnlyVerification = false;
  String _safetySealCacheKey = '';
  bool _resolvingSafetySeal = false;
  int _safetySealLoadGen = 0;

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

  static String _pairingEndpointCacheKey(
    String spaceId,
    String challengeCode,
  ) => '${spaceId.trim()}|${challengeCode.trim()}';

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

  void _runWhenTreeUnlocked(VoidCallback action) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      action();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => action());
    }
  }

  void _syncTransientScreenSecure(VaultStore? nextStore) {
    if (identical(_transientSecureStore, nextStore)) return;
    final prev = _transientSecureStore;
    _transientSecureStore = nextStore;
    _runWhenTreeUnlocked(() {
      if (prev != null && !identical(_transientSecureStore, prev)) {
        unawaited(
          prev.releaseTransientScreenSecure(_transientScreenSecureToken),
        );
      }
      if (nextStore != null &&
          mounted &&
          identical(_transientSecureStore, nextStore)) {
        unawaited(
          nextStore.acquireTransientScreenSecure(_transientScreenSecureToken),
        );
      }
    });
  }

  int _nowMs() => widget.nowMsProvider?.call() ?? widget.store.currentNowMs();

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
    widget.store.expireStalePendingPairingIfNeeded(notify: false);
    _spaceNameCtrl = TextEditingController();
    _myNicknameCtrl = TextEditingController();
    _joinCodeCtrl = TextEditingController();
    _joinOtpCtrl = TextEditingController();
    _pendingOtpCtrl = TextEditingController();
    _syncProfileControllersFromStore();

    _sealHoldCtrl =
        AnimationController(vsync: this, duration: _sealHoldDuration)
          ..addListener(_onSealHoldTick)
          ..addStatusListener(_onSealHoldStatus);

    _restorePendingInviteIfNeeded();
    WidgetsBinding.instance.addObserver(this);
    widget.store.addListener(_onStoreChanged);
    _syncLanPairingAckListener();
    _syncTransientScreenSecure(widget.vaultStore);
    _refreshActiveSafetySealIfNeeded();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final resolvedVault = widget.vaultStore ?? VaultScope.maybeOf(context);
    _syncTransientScreenSecure(resolvedVault);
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
    unawaited(
      widget.store.expireStalePendingPairingIfNeededAsync(notify: true).then((
        _,
      ) {
        if (!mounted) return;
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
        // 已配对态切回前台（如从系统设置开启个人热点或切换 Wi-Fi 回来），自动重连/刷新本机热点发现。
        if (widget.store.isPaired) {
          unawaited(
            widget.store.ensureLanListeningOrRescan().catchError(
              (Object _) => false,
            ),
          );
          return;
        }
        // 保留 V11.7 演进：切回前台且邀请未过期时，若本地 LAN 监听被系统暂停或热点 IP 变更则自动刷新二维码地址。
        if (widget.store.pairingState != CouplePairingState.pairingPending) {
          return;
        }
        final invite = _activeInvite ?? widget.store.activePendingInvite;
        if (invite == null || invite.isExpiredAt(_nowMs())) return;
        unawaited(_resumePendingPairingLanListenerIfStopped(invite));
      }),
    );
  }

  Future<void> _resumePendingPairingLanListenerIfStopped(
    WaxPairingInvite invite,
  ) async {
    final diag = await widget.store.queryLocalLanDiagnostics();
    if (!mounted ||
        widget.store.pairingState != CouplePairingState.pairingPending ||
        invite.isExpiredAt(_nowMs())) {
      return;
    }
    final latestCandidates = diag.allLanIps
        .where((ip) => LanAddressGuard.isAllowedLanAddress(ip))
        .toList(growable: false);
    final candidatesChanged = !listEquals(
      invite.candidateHosts,
      latestCandidates,
    );
    final needRestart =
        !diag.serverRunning ||
        diag.port < 1024 ||
        _pairingLanTransport == null ||
        !_pairingLanTransport!.isServerRunning ||
        (diag.host.isNotEmpty && diag.host != invite.lanHost) ||
        candidatesChanged;
    if (!needRestart) return;
    final updated = await _ensurePairingLanListenerReady(
      invite.copyWith(candidateHosts: latestCandidates),
      forceRestart: true,
    );
    if (!mounted) return;
    if (_activeInvite?.spaceId == updated.spaceId &&
        _activeInvite?.challengeCode == updated.challengeCode &&
        (updated.lanHost != _activeInvite?.lanHost ||
            updated.lanPort != _activeInvite?.lanPort ||
            !listEquals(
              updated.candidateHosts,
              _activeInvite?.candidateHosts,
            ))) {
      setState(() => _activeInvite = updated);
    }
  }

  Future<void> _handleRefreshActiveInviteLanAddress() async {
    if (_refreshingInviteLan) return;
    final invite = _activeInvite ?? widget.store.activePendingInvite;
    if (invite == null || invite.isExpiredAt(_nowMs())) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    setState(() => _refreshingInviteLan = true);
    try {
      final diag = await widget.store.queryLocalLanDiagnostics();
      if (!mounted) return;
      final latestCandidates = diag.allLanIps
          .where((ip) => LanAddressGuard.isAllowedLanAddress(ip))
          .toList(growable: false);
      final updated = await _ensurePairingLanListenerReady(
        invite.copyWith(
          lanHost: diag.host.isNotEmpty ? diag.host : invite.lanHost,
          candidateHosts: latestCandidates,
        ),
        forceRestart: true,
      );
      if (!mounted) return;
      if (_isStillMatchingPendingInvite(updated)) {
        setState(() => _activeInvite = updated);
      }
      final hosts = updated.allCandidateHosts;
      GlassToast.show(
        context,
        hosts.isNotEmpty && updated.lanPort >= 1024
            ? '已刷新局域网/热点地址（${hosts.first}:${updated.lanPort}），二维码已同步更新'
            : '暂未检测到可用 Wi-Fi 或个人热点地址，开启热点后再点此刷新即可直连',
        theme: widget.theme,
        icon: hosts.isNotEmpty
            ? Icons.wifi_tethering_rounded
            : Icons.wifi_off_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '刷新局域网地址未完成，请确认已开启 Wi-Fi 或个人热点后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _refreshingInviteLan = false);
    }
  }

  Future<void> _handleResetOrphanBindingLock() async {
    if (_resettingOrphanLock) return;
    setState(() => _resettingOrphanLock = true);
    try {
      final cleared = await widget.store.forceResetOrphanBindingLock();
      if (cleared) {
        _stopPairingLanTransport();
        _activeInvite = null;
        _activeSixDigitCode = '';
      }
      if (!mounted) return;
      setState(() {});
      GlassToast.show(
        context,
        cleared ? '已清除异常残留的绑定锁，现在可以正常发起邀请或扫码加入' : '未能释放硬件残留锁，请稍后重试或重启应用后再试',
        theme: widget.theme,
        icon: cleared ? Icons.lock_open_rounded : Icons.error_outline_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '清除残留锁遇到异常，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _resettingOrphanLock = false);
    }
  }

  Future<void> _handleConfirmUnverifiedUnbind() async {
    if (_confirmingUnverifiedUnbind) return;
    setState(() => _confirmingUnverifiedUnbind = true);
    try {
      final unbound = await widget.store.confirmPendingUnverifiedUnbind();
      if (!mounted) return;
      if (unbound) {
        _resetTransientStateAfterUnbind();
      }
      GlassToast.show(
        context,
        unbound ? '已安全解除双人空间，本地全部照片与回忆完整保留' : '当前无待确认的远端解绑信号',
        theme: widget.theme,
        icon: Icons.link_off_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '确认解绑收口失败，你也可以直接使用下方「解除绑定」按钮',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _confirmingUnverifiedUnbind = false);
    }
  }

  void _restorePendingInviteIfNeeded() {
    final now = _nowMs();
    if (widget.store.pairingState != CouplePairingState.pairingPending) {
      return;
    }
    var restored = widget.store.activePendingInvite;
    if (restored != null && !restored.isExpiredAt(now)) {
      final cached =
          _cachedPairingLanEndpoints[_pairingEndpointCacheKey(
            restored.spaceId,
            restored.challengeCode,
          )];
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
            updated.lanPort != _activeInvite?.lanPort ||
            !listEquals(
              updated.candidateHosts,
              _activeInvite?.candidateHosts,
            ))) {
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
      _safetySealLoadGen++;
      _activeSafetySeal = null;
      _safetySealCacheKey = '';
      _resolvingSafetySeal = false;
      _activeInvite = null;
      _activeSixDigitCode = '';
      _myGeneratedReceipt = null;
      _lastAcceptedChallengeCode = '';
      _receiptLanAutoSent = false;
      _joinCodeCtrl.clear();
      _joinOtpCtrl.clear();
      _pendingOtpCtrl.clear();
      _rememberedJoinShortCode = '';
      _joinShortCodeStaged = false;
      _joinOtpPhase = OtpCapsulePhase.input;
      _joinOtpErrorTimer?.cancel();
      _joinOtpErrorTimer = null;
      _connectingPeerId = null;
      _revokingDeviceIds.clear();
      _joinOtpResetSeed++;
      _pendingOtpResetSeed++;

      widget.store.expireStalePendingPairingIfNeeded(notify: false);
      _syncProfileControllersFromStore();
      _restorePendingInviteIfNeeded();
      widget.store.addListener(_onStoreChanged);
      _syncLanPairingAckListener();
      _refreshActiveSafetySealIfNeeded();
    }
    if (!identical(oldWidget.vaultStore, widget.vaultStore)) {
      _syncTransientScreenSecure(
        widget.vaultStore ?? VaultScope.maybeOf(context),
      );
    }
  }

  @override
  void dispose() {
    _safetySealLoadGen++;
    WidgetsBinding.instance.removeObserver(this);
    widget.store.removeListener(_onStoreChanged);
    _syncTransientScreenSecure(null);
    _joinOtpErrorTimer?.cancel();
    _joinOtpErrorTimer = null;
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
    _joinOtpCtrl.dispose();
    _pendingOtpCtrl.dispose();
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

  /// 在配对成功瞬间接管配对期 LAN 通道（绝不杀掉已有连接），交给 Store 自动维持同步通道。
  LanRealtimeTransport? _takeOverPairingLanTransport() {
    _pairingLanGen++;
    unawaited(_pairingTransportAckSub?.cancel().catchError((Object _) {}));
    _pairingTransportAckSub = null;
    final transport = _pairingLanTransport;
    _pairingLanTransport = null;
    transport?.clearExpectedPairingAckGuard();
    return transport;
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

  Future<void> _handleConnectNearbyPeer(SyncPeerPresence peer) async {
    if (_isUiBusy || _connectingPeerId != null) return;
    if (!widget.store.isPaired) {
      await _handleOpenCameraScannerForJoin();
      return;
    }
    final String? validHost =
        peer.host != null &&
            peer.host!.trim().isNotEmpty &&
            LanAddressGuard.isAllowedLanAddress(peer.host!.trim())
        ? peer.host!.trim()
        : null;
    final int? validPort = (peer.port != null && peer.port! >= 1024)
        ? peer.port
        : null;
    if (validHost == null || validPort == null) {
      GlassToast.show(
        context,
        '未获取到该设备的有效局域网地址，请确认双方在同一 Wi-Fi 或热点后重试',
        theme: widget.theme,
        icon: Icons.wifi_off_rounded,
      );
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    setState(() => _connectingPeerId = peer.deviceId);
    try {
      final bool connected = await widget.store
          .autoConnectLanAfterPairing(
            peerHost: validHost,
            peerPort: validPort,
            candidateHosts: peer.candidateHosts,
          )
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (connected) {
        try {
          if (widget.coupleLibraryBridge != null) {
            await widget.coupleLibraryBridge!
                .triggerInitialBackfillIfNeeded()
                .timeout(const Duration(seconds: 15));
          } else {
            widget.store.onRequestBackfill?.call();
          }
        } catch (_) {}
        if (!mounted) return;
        GlassToast.show(
          context,
          '已连线「${peer.deviceName.trim().isNotEmpty ? peer.deviceName.trim() : '伴侣设备'}」，正在自动同步相册',
          theme: widget.theme,
          icon: Icons.wifi_tethering_rounded,
        );
      } else {
        GlassToast.show(
          context,
          '未能连上该附近设备，请确认双方在同一 Wi-Fi 或手机热点后重试',
          theme: widget.theme,
          icon: Icons.wifi_off_rounded,
        );
      }
    } on TimeoutException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '一键连线超时，请确认伴侣已打开应用并连接同一网络后重试',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '一键连线遇到异常，请确认双方在同一 Wi-Fi 或热点后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _connectingPeerId = null);
      }
    }
  }

  /// 配对完成后自动保持/建立局域网连接，并立即触发首次存量相册与照片补推。
  Future<void> _autoConnectAndBackfillAfterPairing({
    String? peerHost,
    int? peerPort,
    List<String>? candidateHosts,
    LanRealtimeTransport? existingTransport,
  }) async {
    final String? validHost =
        peerHost != null &&
            peerHost.trim().isNotEmpty &&
            LanAddressGuard.isAllowedLanAddress(peerHost.trim())
        ? peerHost.trim()
        : null;
    final int? validPort = (peerPort != null && peerPort >= 1024)
        ? peerPort
        : null;
    try {
      await widget.store.autoConnectLanAfterPairing(
        peerHost: validHost,
        peerPort: validPort,
        candidateHosts: candidateHosts,
        existingTransport: existingTransport,
      );
    } catch (_) {
      // 局域网建连在模拟器或离线单测环境可能失败，不阻塞配对成功态。
    }
    if (!mounted) return;
    try {
      if (widget.coupleLibraryBridge != null) {
        await widget.coupleLibraryBridge!.triggerInitialBackfillIfNeeded();
      } else {
        widget.store.onRequestBackfill?.call();
      }
    } catch (_) {
      // 补推队列异常不阻断主界面。
    }
  }

  Future<void> _handleManualSyncAndBackfill() async {
    if (_syncingBackfill || !widget.store.isPaired) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    setState(() => _syncingBackfill = true);
    try {
      if (!widget.store.hasLiveConnectedPeer) {
        final ready = await widget.store.ensureLanListeningOrRescan();
        if (!mounted) return;
        if (!ready &&
            (widget.store.space.transportKind == SyncTransportKind.none ||
                widget.store.space.transportKind == SyncTransportKind.lan)) {
          final diagnostic = widget.store.lastTransportDiagnosticMessage;
          GlassToast.show(
            context,
            diagnostic != null && diagnostic.isNotEmpty
                ? diagnostic
                : '本机局域网监听启动失败，请检查 Wi-Fi 或热点后重试',
            theme: widget.theme,
            icon: Icons.wifi_off_rounded,
          );
          return;
        }
      }
      if (widget.coupleLibraryBridge != null) {
        await widget.coupleLibraryBridge!.triggerInitialBackfillIfNeeded();
      } else {
        widget.store.onRequestBackfill?.call();
      }
      final summary = await widget.store.syncNow();
      if (!mounted) return;
      final int pending = widget.store.pendingOfflineOpCount;
      final bool synced =
          summary.completedWithoutErrors &&
          pending == 0 &&
          (widget.store.hasLiveConnectedPeer || summary.pushedOpCount > 0);
      GlassToast.show(
        context,
        synced
            ? '本轮同步完成：推送 ${summary.pushedOpCount} 项 · 合入 ${summary.appliedRemoteOpCount} 项'
            : summary.errorMessage != null ||
                  (summary.skippedReason != null &&
                      widget.store.hasLiveConnectedPeer) ||
                  summary.blockedSecurityOpCount > 0
            ? '同步暂未完成，请稍后重试'
            : (pending > 0
                  ? '已整理 $pending 项待同步，已保持局域网与热点自动搜寻'
                  : '正在搜寻同局域网或热点下的伴侣设备'),
        theme: widget.theme,
        icon: Icons.sync_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '同步请求暂未完成，联网后会自动重试',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _syncingBackfill = false);
    }
  }

  String _resolvePartnerDisplayName(CoupleSpace space) {
    final String myName = space.me?.displayName.trim() ?? '我';
    final CoupleMember? partner = space.partner;
    final String raw = partner?.displayName.trim() ?? '';
    if (raw.isEmpty || (raw == '我' && (myName.isEmpty || myName == '我'))) {
      if (partner != null) {
        for (final dev in partner.devices) {
          final devName = dev.deviceName.trim();
          if (devName.isNotEmpty &&
              devName != '我的手机' &&
              devName != '我的平板' &&
              devName != '我的设备' &&
              devName != '我的横屏平板') {
            return devName;
          }
        }
      }
      return 'Ta';
    }
    return raw;
  }

  Future<WaxPairingInvite> _ensurePairingLanListenerReady(
    WaxPairingInvite invite, {
    bool forceRestart = false,
  }) async {
    if (!_isStillMatchingPendingInvite(invite)) {
      return invite;
    }

    // 1. 若 Store 已挂载运行中的 LAN 通道且无需强重启，则直接复用其真实监听端口。
    final active = widget.store.activeTransport;
    if (!forceRestart &&
        active is LanRealtimeTransport &&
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
        widget.store.updateActivePendingInviteLanEndpoint(
          lanHost: effectiveHost,
          lanPort: active.boundPort,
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
      final cached =
          _cachedPairingLanEndpoints[_pairingEndpointCacheKey(
            invite.spaceId,
            invite.challengeCode,
          )];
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

      final lanDiag = await widget.store.queryLocalLanDiagnostics();
      final latestCandidates = lanDiag.allLanIps
          .where((ip) => LanAddressGuard.isAllowedLanAddress(ip))
          .toList(growable: true);
      if (resolvedHost.isEmpty &&
          lanDiag.host.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(lanDiag.host)) {
        resolvedHost = lanDiag.host;
      }
      if (resolvedHost.isNotEmpty && !latestCandidates.contains(resolvedHost)) {
        latestCandidates.insert(0, resolvedHost);
      }

      if (resolvedHost.isNotEmpty &&
          LanAddressGuard.isAllowedLanAddress(resolvedHost)) {
        _rememberCachedPairingEndpoint(
          spaceId: invite.spaceId,
          challengeCode: invite.challengeCode,
          host: resolvedHost,
          port: resolvedPort,
        );
        widget.store.updateActivePendingInviteLanEndpoint(
          lanHost: resolvedHost,
          lanPort: resolvedPort,
          candidateHosts: latestCandidates,
        );
        return invite.copyWith(
          lanHost: resolvedHost,
          lanPort: resolvedPort,
          candidateHosts: latestCandidates,
        );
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
    if (!widget.store.isPaired &&
        (_isHoldingSeal || _activeSealPointer != null)) {
      _sealHoldCtrl.stop();
      _sealHoldCtrl.reset();
      _isHoldingSeal = false;
      _activeSealPointer = null;
      _emblemsConfirmedByUser = false;
      _emblemMismatchFlagged = false;
      _checkedEmblemIndices.clear();
    }
    _refreshActiveSafetySealIfNeeded();
    final space = widget.store.space;
    final displayState = _resolveSafetyVerificationDisplayState(space);
    if (!_isSealStampedLocked(displayState, _validActiveSafetySeal) &&
        !_isHoldingSeal &&
        _sealHoldCtrl.value > 0) {
      _sealHoldCtrl.reset();
    }
    _syncLanPairingAckListener();
  }

  String _computeSafetySealCacheKey(CoupleSpace space) {
    if (!space.isPaired) return '';
    final spaceId = space.spaceId.trim();
    final pubA = space.me?.identityPublicKeyB64.trim() ?? '';
    final pubB = space.partner?.identityPublicKeyB64.trim() ?? '';
    if (spaceId.isEmpty || pubA.isEmpty || pubB.isEmpty) return '';
    final keyVersion = space.spaceKeyVersion < 1 ? 1 : space.spaceKeyVersion;
    final keyId = space.spaceKeyId.trim();
    final keyFp = space.spaceKeyFingerprint.trim();
    final hasKey = widget.store.hasActiveSpaceKey ? '1' : '0';
    return '$spaceId|$keyVersion|$pubA|$pubB|$keyId|$keyFp|$hasKey';
  }

  BoundSafetyEmblemSeal? get _validActiveSafetySeal {
    final seal = _activeSafetySeal;
    if (seal == null) return null;
    if (seal.scope != SafetyVerificationScope.identityAndSpaceKeyV2) {
      return null;
    }
    if (seal.emblemIds.length != 4 || seal.emblems.length != 4) {
      return null;
    }
    return seal;
  }

  void _refreshActiveSafetySealIfNeeded({bool force = false}) {
    final space = widget.store.space;
    final nextKey = _computeSafetySealCacheKey(space);
    if (nextKey.isEmpty) {
      if (_activeSafetySeal != null ||
          _safetySealCacheKey.isNotEmpty ||
          _resolvingSafetySeal) {
        _safetySealLoadGen++;
        _activeSafetySeal = null;
        _safetySealCacheKey = '';
        _resolvingSafetySeal = false;
      }
      return;
    }
    final keyChanged = nextKey != _safetySealCacheKey;
    if (!keyChanged && (!force || _resolvingSafetySeal)) {
      return;
    }
    _safetySealCacheKey = nextKey;
    if (keyChanged) {
      _identityOnlyVerification = false;
      _activeSafetySeal = null;
      _emblemsConfirmedByUser = false;
      _emblemMismatchFlagged = false;
      _checkedEmblemIndices.clear();
      if (!_isHoldingSeal && _sealHoldCtrl.value > 0) {
        _sealHoldCtrl.reset();
      }
    }
    final gen = ++_safetySealLoadGen;
    _resolvingSafetySeal = true;
    unawaited(
      widget.store.resolveActiveSafetySeal().then(
        (seal) {
          if (!mounted || gen != _safetySealLoadGen) return;
          if (_computeSafetySealCacheKey(widget.store.space) != nextKey) {
            return;
          }
          final validSeal =
              seal != null &&
                  seal.scope == SafetyVerificationScope.identityAndSpaceKeyV2 &&
                  seal.emblemIds.length == 4 &&
                  seal.emblems.length == 4
              ? seal
              : null;
          setState(() {
            _activeSafetySeal = validSeal;
            _resolvingSafetySeal = false;
            final currentDisplayState = _resolveSafetyVerificationDisplayState(
              widget.store.space,
            );
            if (!_isSealStampedLocked(currentDisplayState, validSeal) &&
                !_isHoldingSeal &&
                _sealHoldCtrl.value > 0) {
              _sealHoldCtrl.reset();
            }
          });
        },
        onError: (Object _) {
          if (!mounted || gen != _safetySealLoadGen) return;
          setState(() {
            _activeSafetySeal = null;
            _resolvingSafetySeal = false;
          });
        },
      ),
    );
  }

  _SafetyVerificationDisplayState _resolveSafetyVerificationDisplayState(
    CoupleSpace space,
  ) {
    if (!space.safetyVerified) {
      return _SafetyVerificationDisplayState.unverified;
    }
    final activeSeal = _validActiveSafetySeal;
    if (space.safetyVerificationScope ==
        SafetyVerificationScope.identityAndSpaceKeyV2) {
      final storedCommitment =
          space.safetyVerificationCommitmentHex?.trim().toLowerCase() ?? '';
      final commitmentMatches =
          activeSeal == null ||
          (storedCommitment.isNotEmpty &&
              storedCommitment ==
                  activeSeal.commitmentHex.trim().toLowerCase());
      final sealVersionMatches =
          activeSeal == null || activeSeal.keyVersion == space.spaceKeyVersion;
      if (widget.store.isSpaceKeySafetyVerified &&
          commitmentMatches &&
          sealVersionMatches) {
        return _SafetyVerificationDisplayState.verifiedSpaceKeyV2;
      }
      return _SafetyVerificationDisplayState.needsReverifyKeyChanged;
    }
    return _SafetyVerificationDisplayState.verifiedIdentityOnlyV1;
  }

  bool _isSealStampedLocked(
    _SafetyVerificationDisplayState displayState,
    BoundSafetyEmblemSeal? activeSeal,
  ) {
    if (displayState == _SafetyVerificationDisplayState.verifiedSpaceKeyV2) {
      return true;
    }
    if (displayState ==
            _SafetyVerificationDisplayState.verifiedIdentityOnlyV1 &&
        activeSeal == null) {
      return true;
    }
    return false;
  }

  List<SafetySealEmblem> _resolveDisplayedSafetyEmblems(CoupleSpace space) {
    final activeSeal = _identityOnlyVerification
        ? null
        : _validActiveSafetySeal;
    if (activeSeal != null) {
      return activeSeal.emblems;
    }
    if (space.safetyEmblems.length == 4) {
      return space.safetyEmblems;
    }
    final spaceId = space.spaceId.trim();
    final pubA = space.me?.identityPublicKeyB64.trim() ?? '';
    final pubB = space.partner?.identityPublicKeyB64.trim() ?? '';
    if (spaceId.isNotEmpty && pubA.isNotEmpty && pubB.isNotEmpty) {
      return SyncCryptoHelper.deriveSafetyEmblems(
        spaceId: spaceId,
        publicKeyA: pubA,
        publicKeyB: pubB,
      );
    }
    return space.safetyEmblems;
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
        unawaited(
          widget.store.expireStalePendingPairingIfNeededAsync().then((_) {
            if (mounted) {
              setState(() {});
            }
          }),
        );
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
    _joinOtpCtrl.clear();
    _pendingOtpCtrl.clear();
    if (mounted) {
      setState(() {
        _activeInvite = null;
        _activeSixDigitCode = '';
        _myGeneratedReceipt = null;
        _lastAcceptedChallengeCode = '';
        _receiptLanAutoSent = false;
        _joinMode = false;
        _rememberedJoinShortCode = '';
        _joinShortCodeStaged = false;
        _joinOtpPhase = OtpCapsulePhase.input;
        _connectingPeerId = null;
        _joinOtpResetSeed++;
        _pendingOtpResetSeed++;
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
    await widget.store.expireStalePendingPairingIfNeededAsync(notify: false);
    if (!mounted) return;
    if (widget.store.isPaired) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        onOpenGracefulUnbind: _openGracefulUnbindSheet,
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
        _pendingOtpCtrl.clear();
        _pendingOtpResetSeed++;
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
        onOpenGracefulUnbind: widget.store.isPaired
            ? _openGracefulUnbindSheet
            : null,
        onCancelPendingPairing:
            exclusiveLockError.code ==
                PairingExclusiveLockCode.pairingPendingLocked
            ? _handleCancelPendingPairing
            : null,
        onResetOrphanLock: _handleResetOrphanBindingLock,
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
        onOpenGracefulUnbind: _openGracefulUnbindSheet,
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
        onOpenGracefulUnbind: _openGracefulUnbindSheet,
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
        '剪贴板为空，请先复制伴侣的火漆邀请信物或手动粘贴到下方输入框',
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
        onOpenGracefulUnbind: _openGracefulUnbindSheet,
      );
      return;
    }
    final rawInput = _joinCodeCtrl.text.trim();
    if (rawInput.isEmpty) {
      GlassToast.show(
        context,
        '请点击「打开相机扫一扫」或粘贴完整的火漆邀请信物',
        theme: widget.theme,
        icon: Icons.info_outline_rounded,
      );
      return;
    }
    await _processJoinPayload(rawInput);
  }

  String _normalizeShortCode(String raw) =>
      ExpandableOtpCapsule.sanitizeCode(raw, maxLength: 6, digitsOnly: false);

  String _formatShortCode(String raw) {
    final clean = _normalizeShortCode(raw);
    if (clean.length != 6) return clean;
    return '${clean.substring(0, 3)}-${clean.substring(3, 6)}';
  }

  Future<bool> _handleJoinOtpPasteRaw(String rawClipboard) async {
    final invite = WaxPairingInvite.tryParseQrOrJson(rawClipboard);
    if (invite != null) {
      final expected = _normalizeShortCode(_deriveSixDigitCode(invite));
      _joinCodeCtrl.text = rawClipboard;
      _joinOtpCtrl.value = TextEditingValue(
        text: expected,
        selection: TextSelection.collapsed(offset: expected.length),
      );
      await _processJoinPayload(rawClipboard);
      return true;
    }
    if (SameAccountDeviceAuthPayload.tryParseQr(rawClipboard) != null ||
        PartnerPairingReceipt.tryParseQrOrJson(rawClipboard) != null) {
      _joinCodeCtrl.text = rawClipboard;
      await _processJoinPayload(rawClipboard);
      return true;
    }
    return false;
  }

  void _triggerJoinOtpErrorReset(String message) {
    _joinOtpErrorTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _joinOtpErrorText = message;
      _joinShortCodeStaged = false;
      _rememberedJoinShortCode = '';
      _joinOtpPhase = OtpCapsulePhase.error;
    });
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    _joinOtpErrorTimer = Timer(
      reduceMotion
          ? const Duration(milliseconds: 220)
          : const Duration(milliseconds: 680),
      () {
        if (!mounted) return;
        setState(() {
          _joinOtpCtrl.clear();
          _joinOtpPhase = OtpCapsulePhase.input;
          _joinOtpResetSeed++;
        });
      },
    );
  }

  Future<bool?> _handleJoinOtpCompleted(String code) async {
    final normalized = _normalizeShortCode(code);
    if (normalized.length != 6) {
      _triggerJoinOtpErrorReset('请输入完整的 6 位核验短码');
      return null;
    }

    final existingRaw = _joinCodeCtrl.text.trim();
    if (existingRaw.isNotEmpty) {
      final parsedInvite = WaxPairingInvite.tryParseQrOrJson(existingRaw);
      if (parsedInvite != null) {
        final expected = _normalizeShortCode(_deriveSixDigitCode(parsedInvite));
        if (expected != normalized) {
          _triggerJoinOtpErrorReset('短码与下方邀请信物不一致，请重输');
          return null;
        }
        if (mounted) {
          setState(() {
            _rememberedJoinShortCode = normalized;
            _joinShortCodeStaged = false;
            _joinOtpVerifiedText = '短码核验一致，正在连线…';
            _joinOtpPhase = OtpCapsulePhase.verified;
          });
        }
        unawaited(_processJoinPayload(existingRaw));
        return null;
      }
    }

    // 未导入完整邀请码时，呈中性暂存状态，绝不伪造绿色「已核验就绪」并允许直接点胶囊再编辑。
    final formatted = _formatShortCode(normalized);
    if (mounted) {
      setState(() {
        _rememberedJoinShortCode = normalized;
        _joinShortCodeStaged = true;
        _joinOtpPhase = OtpCapsulePhase.input;
      });
      GlassToast.show(
        context,
        '已暂存短码 $formatted，等待扫描或粘贴邀请码后自动核验',
        theme: widget.theme,
        icon: Icons.bookmark_added_outlined,
      );
    }
    return null;
  }

  Future<bool?> _handlePendingOtpVerify(String code) async {
    final expected = _normalizeShortCode(_activeSixDigitCode);
    final entered = _normalizeShortCode(code);
    if (expected.length == 6 && entered == expected) {
      if (mounted) {
        GlassToast.show(
          context,
          '6 位火漆核验短码与当前二维码完全一致',
          theme: widget.theme,
          icon: Icons.verified_rounded,
        );
      }
      return true;
    }
    return false;
  }

  Future<String?> _promptDeviceNameForSameAccountJoin({
    required String spaceName,
    required String defaultName,
  }) async {
    final nameCtrl = TextEditingController(text: defaultName);
    return showGalleryModalSheet<String>(
      context: context,
      theme: widget.theme,
      title: '确认以同账号设备加入',
      subtitle: '将作为你的同账号多设备接入「$spaceName」，不占用伴侣成员名额',
      sheetKey: const Key('confirm_join_same_account_device_sheet'),
      ownedNotifiers: <ChangeNotifier>[nameCtrl],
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
  }

  Future<void> _processJoinPayload(String rawInput) async {
    if (_busy || _applyingReceipt) return;
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) {
      if (_joinOtpPhase != OtpCapsulePhase.input ||
          _joinShortCodeStaged ||
          _rememberedJoinShortCode.isNotEmpty) {
        if (mounted) {
          setState(() {
            _rememberedJoinShortCode = '';
            _joinShortCodeStaged = false;
            _joinOtpPhase = OtpCapsulePhase.input;
          });
        } else {
          _rememberedJoinShortCode = '';
          _joinShortCodeStaged = false;
          _joinOtpPhase = OtpCapsulePhase.input;
        }
      }
      return;
    }

    widget.store.expireStalePendingPairingIfNeeded(notify: false);

    PairingExclusiveLockException? exclusiveLockError;
    bool showDefaultExclusiveDialog = false;
    bool joinSucceeded = false;
    bool otpErrorTriggered = false;
    final bool startedFromVerifiedOtp =
        _joinOtpPhase == OtpCapsulePhase.verified;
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
        final existingLan = _takeOverPairingLanTransport();
        _joinCodeCtrl.clear();
        _joinOtpCtrl.clear();
        _rememberedJoinShortCode = '';
        _joinShortCodeStaged = false;
        _joinOtpPhase = OtpCapsulePhase.input;
        joinSucceeded = true;
        unawaited(
          _autoConnectAndBackfillAfterPairing(
            peerHost: devAuth.lanHost,
            peerPort: devAuth.lanPort,
            existingTransport: existingLan,
          ),
        );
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
          '已作为你的设备「$chosenName」加入「${devAuth.spaceName}」，正在自动同步相册',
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
            _joinOtpCtrl.clear();
            _rememberedJoinShortCode = '';
            _joinShortCodeStaged = false;
            _joinOtpPhase = OtpCapsulePhase.input;
            joinSucceeded = true;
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
          '6 位短码仅用于当面口头核对是否同一张码；请扫码或粘贴完整的火漆邀请信物',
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

      // 若此前用户已暂存 6 位短码，则在导入完整邀请码时自动执行真实核验。
      if (_rememberedJoinShortCode.length == 6) {
        final expectedShort = _normalizeShortCode(_deriveSixDigitCode(invite));
        if (expectedShort != _rememberedJoinShortCode) {
          otpErrorTriggered = true;
          _triggerJoinOtpErrorReset('已暂存的 6 位短码与该邀请码不一致，请重新核对');
          if (mounted) {
            GlassToast.show(
              context,
              '已暂存的 6 位短码与当前邀请码不匹配，请当面核对后重试',
              theme: widget.theme,
              icon: Icons.gpp_maybe_outlined,
            );
          }
          return;
        }
      }

      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      final myName = _myNicknameCtrl.text.trim().isEmpty
          ? '我'
          : _myNicknameCtrl.text.trim();
      await widget.store.acceptWaxPairingInvite(invite, myDisplayName: myName);
      _countdownTimer?.cancel();
      _countdownTimer = null;
      final existingLan = _takeOverPairingLanTransport();
      _joinCodeCtrl.clear();
      _joinOtpCtrl.clear();
      _rememberedJoinShortCode = '';
      _joinShortCodeStaged = false;
      _joinOtpPhase = OtpCapsulePhase.input;
      joinSucceeded = true;

      // V11.7 加入方先启动/复用本机 LAN 监听拿到真实端口，再造回执、发 pair_ack 并直接承接为 store._transport。
      final joinLan = existingLan ?? LanRealtimeTransport.live();
      var joinLanStarted = joinLan.isServerRunning && joinLan.boundPort >= 1024;
      if (!joinLanStarted) {
        try {
          final myDevName =
              widget.store.space.me
                  ?.findDevice(widget.store.myDeviceId)
                  ?.deviceName ??
              '我的设备';
          joinLanStarted = await joinLan.connect(
            SyncTransportConfig(
              spaceId: invite.spaceId,
              memberId: widget.store.myMemberId,
              deviceId: widget.store.myDeviceId,
              deviceName: myDevName,
              bandwidthPolicy: widget.store.space.bandwidthPolicy,
            ),
          );
        } catch (_) {
          joinLanStarted = false;
        }
      }
      final myLanDiag = await widget.store.queryLocalLanDiagnostics();
      final resolvedLocalHost = (joinLan.boundHost ?? '').trim().isNotEmpty
          ? joinLan.boundHost!.trim()
          : myLanDiag.host;
      final resolvedLocalPort = joinLan.boundPort >= 1024
          ? joinLan.boundPort
          : myLanDiag.port;
      final myCandidates = myLanDiag.allLanIps
          .where((ip) => LanAddressGuard.isAllowedLanAddress(ip))
          .toList(growable: false);
      final receipt = await widget.store.buildPartnerPairingReceiptAsync(
        challengeCode: invite.challengeCode,
        lanHost: resolvedLocalHost,
        lanPort: resolvedLocalPort,
        candidateHosts: myCandidates,
      );
      final inviteCandidates = invite.allCandidateHosts;
      if (inviteCandidates.isNotEmpty && invite.lanPort >= 1024) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': inviteCandidates.first,
          'lanPort': invite.lanPort,
          'lanCandidateHosts': inviteCandidates,
        });
      }

      var lanSent = false;
      var ackMatchedHost = invite.lanHost;
      String? clockSkewWarning;
      if (receipt != null &&
          inviteCandidates.isNotEmpty &&
          invite.lanPort >= 1024) {
        final String? pairingToken = _deriveLanPairingToken(
          spaceId: invite.spaceId,
          challengeCode: invite.challengeCode,
        );
        for (final candidateHost in inviteCandidates) {
          try {
            lanSent = await joinLan.sendPairingAckFrame(
              spaceId: invite.spaceId,
              host: candidateHost,
              port: invite.lanPort,
              localDeviceId: widget.store.myDeviceId,
              receiptJson: receipt.toJson(),
              challengeCode: receipt.challengeCode,
              ackMac: receipt.ackMac,
              pairingToken: pairingToken,
            );
            if (lanSent) {
              ackMatchedHost = candidateHost;
              break;
            }
          } on LanClockSkewException catch (e) {
            lanSent = false;
            clockSkewWarning = e.message;
            break;
          } catch (_) {
            lanSent = false;
          }
        }
      }

      // 加入方完成后复用同一个局域网通道并触发首次存量相册同步
      if (!joinLanStarted && existingLan == null) {
        unawaited(joinLan.dispose().catchError((Object _) {}));
      }
      unawaited(
        _autoConnectAndBackfillAfterPairing(
          peerHost: ackMatchedHost.isNotEmpty ? ackMatchedHost : invite.lanHost,
          peerPort: invite.lanPort,
          candidateHosts: inviteCandidates,
          existingTransport: joinLanStarted ? joinLan : null,
        ),
      );

      if (!mounted) return;
      setState(() {
        _myGeneratedReceipt = receipt;
        _lastAcceptedChallengeCode = invite.challengeCode;
        _receiptLanAutoSent = lanSent;
        _joinMode = false;
        // P0-3: pair_ack 未自动送达时直接展开回执码卡片，绝不折叠藏起导致发起方永远卡在等待态！
        _privacyVerifyExpanded = !lanSent;
        _emblemsConfirmedByUser = false;
        _emblemMismatchFlagged = false;
        _checkedEmblemIndices.clear();
      });
      GlassToast.show(
        context,
        lanSent
            ? '连线成功！正在自动建立局域网连接并同步相册'
            : (clockSkewWarning ??
                  '已加入双人空间！局域网自动回传未成功，已展开下方回执码，请让伴侣扫一扫或复制完成确认'),
        theme: widget.theme,
        icon: clockSkewWarning != null
            ? Icons.schedule_rounded
            : Icons.favorite_rounded,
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
      if (!joinSucceeded && !otpErrorTriggered) {
        _rememberedJoinShortCode = '';
        _joinShortCodeStaged = false;
        _joinOtpPhase = OtpCapsulePhase.input;
        if (startedFromVerifiedOtp) {
          _joinOtpCtrl.clear();
          _joinOtpResetSeed++;
        }
      }
      if (mounted) setState(() => _busy = false);
    }

    if (!mounted) return;
    if (exclusiveLockError != null) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        exception: exclusiveLockError,
        onOpenGracefulUnbind: widget.store.isPaired
            ? _openGracefulUnbindSheet
            : null,
        onCancelPendingPairing:
            exclusiveLockError.code ==
                PairingExclusiveLockCode.pairingPendingLocked
            ? _handleCancelPendingPairing
            : null,
        onResetOrphanLock: _handleResetOrphanBindingLock,
      );
    } else if (showDefaultExclusiveDialog) {
      await showExclusiveBindingBlockedDialog(
        context,
        theme: widget.theme,
        store: widget.store,
        onOpenGracefulUnbind: widget.store.isPaired
            ? _openGracefulUnbindSheet
            : null,
        onCancelPendingPairing: _handleCancelPendingPairing,
        onResetOrphanLock: _handleResetOrphanBindingLock,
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
    // 先接管配对期 LAN 通道再调用 completePairingWithReceiptAsync，避免 _onStoreChanged 误杀已有连接！
    final LanRealtimeTransport? handedOffLan = _takeOverPairingLanTransport();
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      await widget.store.completePairingWithReceiptAsync(receipt);
      _clearCachedPairingEndpoint(receipt.spaceId, receipt.challengeCode);
      _observedLanTransport?.clearExpectedPairingAckGuard();
      final receiptCandidates = receipt.allCandidateHosts;
      if (receiptCandidates.isNotEmpty && receipt.lanPort >= 1024) {
        _mergeAndRememberTransportMeta(<String, dynamic>{
          'lanHost': receiptCandidates.first,
          'lanPort': receipt.lanPort,
          'lanCandidateHosts': receiptCandidates,
        });
      }
      _countdownTimer?.cancel();
      _countdownTimer = null;
      _joinCodeCtrl.clear();

      // 配对完成瞬间保持/建立 LAN 同步通道，并自动触发首次存量相册同步
      unawaited(
        _autoConnectAndBackfillAfterPairing(
          peerHost: receipt.lanHost,
          peerPort: receipt.lanPort,
          candidateHosts: receipt.allCandidateHosts,
          existingTransport: handedOffLan,
        ),
      );

      final String partnerDisplay =
          (receipt.partnerDisplayName.trim().isEmpty ||
              receipt.partnerDisplayName.trim() == '我')
          ? 'Ta'
          : receipt.partnerDisplayName.trim();
      if (mounted) {
        setState(() {
          _activeInvite = null;
          _activeSixDigitCode = '';
          _privacyVerifyExpanded = false;
          _emblemsConfirmedByUser = false;
          _emblemMismatchFlagged = false;
          _checkedEmblemIndices.clear();
        });
        GlassToast.show(
          context,
          widget.store.hasLiveConnectedPeer
              ? '已与「$partnerDisplay」连线成功，正在自动同步相册与照片'
              : '已与「$partnerDisplay」配对成功，等待连线后同步',
          theme: widget.theme,
          icon: Icons.favorite_rounded,
        );
      }
      return true;
    } on PairingExclusiveLockException catch (e) {
      if (handedOffLan != null) {
        unawaited(
          handedOffLan
              .disconnect()
              .catchError((Object _) {})
              .whenComplete(
                () => handedOffLan.dispose().catchError((Object _) {}),
              ),
        );
      }
      if (rethrowExclusiveLock) rethrow;
      exclusiveLockError = e;
      return false;
    } on SyncSecurityViolationException {
      if (handedOffLan != null) {
        unawaited(
          handedOffLan
              .disconnect()
              .catchError((Object _) {})
              .whenComplete(
                () => handedOffLan.dispose().catchError((Object _) {}),
              ),
        );
      }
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
      if (handedOffLan != null) {
        unawaited(
          handedOffLan
              .disconnect()
              .catchError((Object _) {})
              .whenComplete(
                () => handedOffLan.dispose().catchError((Object _) {}),
              ),
        );
      }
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
            onOpenGracefulUnbind: widget.store.isPaired
                ? _openGracefulUnbindSheet
                : null,
            onCancelPendingPairing:
                exclusiveLockError.code ==
                    PairingExclusiveLockCode.pairingPendingLocked
                ? _handleCancelPendingPairing
                : null,
            onResetOrphanLock: _handleResetOrphanBindingLock,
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
        subtitle: '请扫描伴侣扫码后生成的「配对回执二维码」，或粘贴其加密配对回执',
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
        '未识别到有效的伴侣回执码，请确认复制了完整的加密回执',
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
    final activeSeal = _identityOnlyVerification
        ? null
        : _validActiveSafetySeal;
    final displayState = _resolveSafetyVerificationDisplayState(space);
    if (_isSealStampedLocked(displayState, activeSeal)) return;
    if (_resolvingSafetySeal && activeSeal == null) {
      GlassToast.show(
        context,
        '正在读取当前空间密钥安全纹章，请稍候再长按落印',
        theme: widget.theme,
        icon: Icons.hourglass_top_rounded,
      );
      return;
    }
    final emblems = _resolveDisplayedSafetyEmblems(space);
    if (!space.isPaired || emblems.length != 4) return;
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
    if ((widget.requireExplicitEmblemCheckbox || _identityOnlyVerification) &&
        !_emblemsConfirmedByUser) {
      GlassToast.show(
        context,
        activeSeal != null
            ? '请先勾选「我已与伴侣核对上述 4 枚安全纹章一致」再长按落印'
            : '请先勾选「我已与伴侣核对上述 4 枚双方身份公钥纹章一致」再长按落印',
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
      final hasV2Seal =
          !_identityOnlyVerification && _validActiveSafetySeal != null;
      GlassToast.show(
        context,
        hasV2Seal
            ? '请先确认 4 枚安全纹章与伴侣一致，再按住火漆章满 0.8 秒完成落印'
            : '请先确认 4 枚双方身份公钥纹章与伴侣一致，再按住火漆章满 0.8 秒完成落印',
        theme: widget.theme,
        icon: Icons.touch_app_outlined,
      );
    }
  }

  void _completeWaxSealVerification() {
    final space = widget.store.space;
    final activeSeal = _identityOnlyVerification
        ? null
        : _validActiveSafetySeal;
    final emblems = _resolveDisplayedSafetyEmblems(space);
    if (!space.isPaired || emblems.length != 4 || _emblemMismatchFlagged) {
      return;
    }
    final expectedCodes = activeSeal != null
        ? List<String>.unmodifiable(activeSeal.emblemIds)
        : List<String>.unmodifiable(emblems.map((e) => e.code.trim()));
    if (expectedCodes.length != 4 || expectedCodes.any((c) => c.isEmpty)) {
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.brassStamp));
    final ok = activeSeal != null
        ? widget.store.verifySafetyEmblems(
            expectedCodes,
            verifiedScope: SafetyVerificationScope.identityAndSpaceKeyV2,
            verifiedKeyVersion: activeSeal.keyVersion,
            verifiedCommitmentHex: activeSeal.commitmentHex,
          )
        : widget.store.verifySafetyEmblems(
            expectedCodes,
            verifiedScope: SafetyVerificationScope.identityOnlyV1,
          );
    if (!mounted) return;
    setState(() {
      if (ok) {
        _emblemsConfirmedByUser = true;
        _checkedEmblemIndices
          ..clear()
          ..addAll(const <int>[0, 1, 2, 3]);
      } else {
        _sealHoldCtrl.reset();
      }
    });
    final String toastMessage;
    if (ok) {
      toastMessage = activeSeal != null
          ? '火漆落印完成 · 密钥与身份已核验（v${activeSeal.keyVersion}）'
          : '火漆落印完成 · 双方身份公钥已核验（未绑密钥）';
    } else {
      toastMessage = activeSeal != null
          ? '安全纹章核验未通过，请重新核对'
          : '身份公钥纹章核验未通过，请重新核对';
    }
    GlassToast.show(
      context,
      toastMessage,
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
        onOpenGracefulUnbind: widget.store.isPaired
            ? _openGracefulUnbindSheet
            : null,
        onResetOrphanLock: _handleResetOrphanBindingLock,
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
        removed ? '已移除「${device.deviceName}」并同步告知伴侣' : '未能移除该设备（可能已移除或为当前本机）',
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
    // P0-4 铁律：主动解绑绝不被无关的 _isUiBusy（扫描/连线/拉取）阻断，仅防自身弹层重入！
    if (_unbindSheetOpen) return;
    _unbindSheetOpen = true;
    var acknowledgedCopy = false;
    var unbinding = false;
    final ValueNotifier<bool> dismissibleNotifier = ValueNotifier<bool>(true);
    try {
      await showGalleryModalSheet<void>(
        context: context,
        theme: widget.theme,
        title: '体面解除双人绑定',
        subtitle: '温柔收尾，各自完整珍藏所有美好记忆',
        sheetKey: const Key('couple_graceful_unbind_sheet'),
        dismissibleListenable: dismissibleNotifier,
        ownedNotifiers: <ChangeNotifier>[dismissibleNotifier],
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
                              text: '双方均会 100% 完整保留本地全部照片、悄悄话、语音留声与 100 事副本，互不抹除对方回忆。',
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
                                  if (!ctx.mounted ||
                                      ModalRoute.of(ctx)?.isCurrent != true) {
                                    return;
                                  }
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
                      LayoutBuilder(
                        builder: (btnCtx, btnConstraints) {
                          final double btnScale = MediaQuery.textScalerOf(
                            btnCtx,
                          ).scale(1.0);
                          final bool stackUnbindBtns =
                              btnConstraints.maxWidth < 290 || btnScale >= 1.25;
                          final Widget cancelBtn = _SecondaryActionButton(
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
                          );
                          final Widget confirmBtn = _PrimaryActionButton(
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
                                    if (!ctx.mounted ||
                                        ModalRoute.of(ctx)?.isCurrent != true) {
                                      return;
                                    }
                                    dismissibleNotifier.value = false;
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
                                      if (sheetCtx.mounted) {
                                        dismissibleNotifier.value = true;
                                        if (ModalRoute.of(sheetCtx)
                                                ?.isCurrent ==
                                            true) {
                                          Navigator.of(sheetCtx).pop();
                                        }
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
                                        dismissibleNotifier.value = true;
                                        setModalState(() => unbinding = false);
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
                          );
                          if (stackUnbindBtns) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                confirmBtn,
                                const SizedBox(height: 8),
                                cancelBtn,
                              ],
                            );
                          }
                          return Row(
                            children: <Widget>[
                              Expanded(child: cancelBtn),
                              const SizedBox(width: 10),
                              Expanded(child: confirmBtn),
                            ],
                          );
                        },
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
                ? (spec.useLeftNavRail && constraints.maxWidth >= 860)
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
    final bool liveConnected = widget.store.hasLiveConnectedPeer;
    final String statusPillText = !space.isPaired
        ? '单人纯离线'
        : (liveConnected ? '已连线' : '等待同 Wi-Fi');
    final double topStageMaxW = spec.isPhoneLandscape
        ? math.min(720.0, spec.contentMaxWidth)
        : spec.contentMaxWidth;

    final Widget statusPill = Semantics(
      button: widget.onOpenSyncCenter != null,
      label: '连接状态：$statusPillText',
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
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
                      color: liveConnected
                          ? widget.theme.successColor
                          : widget.theme.textSecondary.withValues(alpha: 0.55),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      statusPillText,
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

    return AppResponsiveStage(
      spec: spec,
      maxWidth: topStageMaxW,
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
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      '双人空间',
                      maxLines: textScale >= 1.35 ? 2 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.titleStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 21,
                      ),
                    ),
                    Text(
                      space.isPaired
                          ? '已与 ${_resolvePartnerDisplayName(space)} 连线 · 端到端加密'
                          : (widget.store.hasUnreadPartnerUnboundNotice
                                ? '对方已解除双人绑定 · 本地回忆完整保留'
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
    final RemoteUnbindSignal? unverifiedSignal = space.isPaired
        ? widget.store.unverifiedRemoteUnbindSignal
        : null;
    final bool showOrphanLockRecovery =
        !space.isPaired && widget.store.hasOrphanNativeBindingLock;
    final double maxW = widget.embedded
        ? double.infinity
        : (spec.isPhoneLandscape
              ? math.min(720.0, spec.contentMaxWidth)
              : spec.contentMaxWidth);
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (unverifiedSignal != null) ...<Widget>[
          _buildUnverifiedRemoteUnbindBanner(unverifiedSignal),
          const SizedBox(height: 16),
        ],
        if (showOrphanLockRecovery) ...<Widget>[
          _buildOrphanLockRecoveryCard(),
          const SizedBox(height: 16),
        ],
        if (widget.store.hasUnreadPartnerUnboundNotice &&
            widget.store.partnerUnboundNotice != null) ...<Widget>[
          _buildPartnerUnboundNoticeCard(widget.store.partnerUnboundNotice!),
          const SizedBox(height: 16),
        ],
        _buildOverviewCard(space),
        const SizedBox(height: 16),
        _buildWaxPairingRitualCard(space),
        const SizedBox(height: 16),
        _buildMembersDevicesCard(space),
        if (!widget.embedded && _hasAnyQuickNavAction) ...<Widget>[
          const SizedBox(height: 16),
          _buildQuickFeatureNavCard(),
        ],
        if (space.isPaired) ...<Widget>[
          const SizedBox(height: 16),
          _buildGracefulUnbindCard(),
        ],
      ],
    );
    return SingleChildScrollView(
      key: const Key('couple_hub_phone_scroll'),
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

  Widget _buildTabletTwoPane(
    BuildContext context,
    AppWindowSpec spec,
    CoupleSpace space, {
    required double availableWidth,
  }) {
    final RemoteUnbindSignal? unverifiedSignal = space.isPaired
        ? widget.store.unverifiedRemoteUnbindSignal
        : null;
    final bool showOrphanLockRecovery =
        !space.isPaired && widget.store.hasOrphanNativeBindingLock;
    final double effectiveWidth = availableWidth.isFinite && availableWidth > 0
        ? availableWidth
        : spec.width;
    final double stageMaxWidth = widget.embedded
        ? effectiveWidth
        : math.min(effectiveWidth, spec.contentMaxWidth);
    final double leftColWidth = math.min(
      380.0,
      math.max(270.0, stageMaxWidth * 0.36),
    );
    final bool putMembersInLeft = !space.isPaired || widget.embedded;

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: widget.embedded ? double.infinity : spec.contentMaxWidth,
        ),
        child: Padding(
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
                      if (showOrphanLockRecovery) ...<Widget>[
                        _buildOrphanLockRecoveryCard(),
                        const SizedBox(height: 16),
                      ],
                      if (widget.store.hasUnreadPartnerUnboundNotice &&
                          widget.store.partnerUnboundNotice !=
                              null) ...<Widget>[
                        _buildPartnerUnboundNoticeCard(
                          widget.store.partnerUnboundNotice!,
                        ),
                        const SizedBox(height: 16),
                      ],
                      _buildOverviewCard(space),
                      if (putMembersInLeft) ...<Widget>[
                        const SizedBox(height: 16),
                        _buildMembersDevicesCard(space),
                      ],
                      if (!widget.embedded &&
                          _hasAnyQuickNavAction) ...<Widget>[
                        const SizedBox(height: 16),
                        _buildQuickFeatureNavCard(),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: KeyedSubtree(
                  key: widget.embedded
                      ? null
                      : const Key('split_right_pane_top'),
                  child: SingleChildScrollView(
                    key: PageStorageKey<String>(
                      'couple_hub_tablet_right_${widget.embedded}',
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        if (unverifiedSignal != null) ...<Widget>[
                          _buildUnverifiedRemoteUnbindBanner(unverifiedSignal),
                          const SizedBox(height: 16),
                        ],
                        _buildWaxPairingRitualCard(space),
                        if (!putMembersInLeft) ...<Widget>[
                          const SizedBox(height: 16),
                          _buildMembersDevicesCard(space),
                        ],
                        if (space.isPaired) ...<Widget>[
                          const SizedBox(height: 16),
                          _buildGracefulUnbindCard(),
                        ],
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

  Widget _buildOrphanLockRecoveryCard() {
    return OpticalSurfaceCard(
      key: const Key('orphan_binding_lock_recovery_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.theme.dangerColor.withValues(alpha: 0.14),
                ),
                child: Icon(
                  Icons.lock_reset_rounded,
                  size: 18,
                  color: widget.theme.dangerColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '检测到残留的历史硬件绑定锁',
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '当前处于单人未配对状态，但系统安全存储中仍有旧空间的排他锁残留，可能阻碍重新配对。清除残留锁不会影响本地任何照片。',
            style: ThemeTypography.bodyStyle(
              color: widget.theme.textSecondary,
              fontSize: 12.8,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: Semantics(
              button: true,
              enabled: !_resettingOrphanLock,
              label: '一键清除异常残留绑定锁',
              child: SpringPressable(
                key: const Key('reset_orphan_binding_lock_btn'),
                onTap: _resettingOrphanLock
                    ? null
                    : _handleResetOrphanBindingLock,
                borderRadius: 999,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.dangerColor.withValues(
                      alpha: _resettingOrphanLock ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _resettingOrphanLock ? '正在清除…' : '清除异常残留锁',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.onDanger,
                      fontSize: 12.2,
                      fontWeight: FontWeight.w600,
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

  Widget _buildUnverifiedRemoteUnbindBanner(RemoteUnbindSignal signal) {
    final String initiator = signal.initiatorDisplayName.trim().isNotEmpty
        ? signal.initiatorDisplayName.trim()
        : _resolvePartnerDisplayName(widget.store.space);
    return OpticalSurfaceCard(
      key: const Key('hub_unverified_remote_unbind_banner'),
      theme: widget.theme,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.theme.warmGoldInk.withValues(alpha: 0.16),
                ),
                child: Icon(
                  Icons.gpp_maybe_outlined,
                  size: 18,
                  color: widget.theme.warmGoldInk,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '检测到对方可能已解除绑定',
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 15,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '同步通道收到「$initiator」侧发来的未验签解绑信号，为防伪造拆散已暂缓自动清除密钥。若你已确认对方解绑，点击下方按钮即可安全断开并完整保留本机全部照片。',
            style: ThemeTypography.bodyStyle(
              color: widget.theme.textSecondary,
              fontSize: 12.8,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: Semantics(
              button: true,
              enabled: !_confirmingUnverifiedUnbind,
              label: '我已确认对方解绑，断开当前双人空间',
              child: SpringPressable(
                key: const Key('hub_confirm_unverified_unbind_btn'),
                onTap: _confirmingUnverifiedUnbind
                    ? null
                    : _handleConfirmUnverifiedUnbind,
                borderRadius: 999,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.dangerColor.withValues(
                      alpha: _confirmingUnverifiedUnbind ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _confirmingUnverifiedUnbind ? '正在安全收口…' : '确认对方已解绑并断开',
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.onDanger,
                      fontSize: 12.2,
                      fontWeight: FontWeight.w600,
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
              final double textScale = MediaQuery.textScalerOf(footCtx)
                  .scale(1.0);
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
    final safetyDisplayState = _resolveSafetyVerificationDisplayState(space);
    final Widget? overviewSafetyBadge = switch (safetyDisplayState) {
      _SafetyVerificationDisplayState.verifiedSpaceKeyV2 =>
        _buildOverviewSafetyPill(
          badgeKey: const Key('hub_safety_verified_badge'),
          icon: Icons.verified_rounded,
          label: '密钥与身份已核验（v${space.spaceKeyVersion}）',
          color: widget.theme.successColor,
        ),
      _SafetyVerificationDisplayState.verifiedIdentityOnlyV1 =>
        _buildOverviewSafetyPill(
          badgeKey: const Key('hub_safety_identity_only_badge'),
          icon: Icons.verified_user_outlined,
          label: '身份公钥已核验（未绑密钥）',
          color: widget.theme.warmGoldInk,
        ),
      _SafetyVerificationDisplayState.needsReverifyKeyChanged =>
        _buildOverviewSafetyPill(
          badgeKey: const Key('hub_safety_reverify_badge'),
          icon: Icons.gpp_maybe_outlined,
          label: '空间密钥已变更，请重新核对当前纹章',
          color: widget.theme.dangerColor,
        ),
      _SafetyVerificationDisplayState.unverified => null,
    };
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
                      space.isPaired
                          ? '已与 ${_resolvePartnerDisplayName(space)} 配对 · ${widget.store.hasLiveConnectedPeer ? "已连线" : "等待同 Wi-Fi"}'
                          : space.pairingState.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (overviewSafetyBadge != null) ...<Widget>[
            const SizedBox(height: 10),
            overviewSafetyBadge,
          ],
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
          if (space.isPaired) ...<Widget>[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    widget.store.hasLiveConnectedPeer
                        ? Icons.wifi_tethering_rounded
                        : Icons.shield_outlined,
                    size: 16,
                    color: widget.store.hasLiveConnectedPeer
                        ? widget.theme.successColor
                        : widget.theme.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.store.lastTransportDiagnosticMessage?.isNotEmpty ==
                              true
                          ? widget.store.lastTransportDiagnosticMessage!
                          : '随时可离线单边解绑，完整保留本机照片副本',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color:
                            widget
                                    .store
                                    .lastTransportDiagnosticMessage
                                    ?.isNotEmpty ==
                                true
                            ? widget.theme.dangerColor
                            : widget.theme.textSecondary,
                        fontSize: 11.4,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    label: '解除当前双人绑定',
                    child: SpringPressable(
                      key: const Key('overview_quick_unbind_btn'),
                      onTap: _openGracefulUnbindSheet,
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
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: widget.theme.dangerColor.withValues(
                                alpha: 0.10,
                              ),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: widget.theme.dangerColor.withValues(
                                  alpha: 0.35,
                                ),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              '解除绑定',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.dangerColor,
                                fontSize: 11.6,
                                fontWeight: FontWeight.w600,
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
                    color: widget.theme.surfaceSecondary.withValues(
                      alpha: 0.55,
                    ),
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
    final items =
        <({String keyId, String label, IconData icon, VoidCallback? onTap})>[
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
                    color: widget.theme.surfaceSecondary.withValues(
                      alpha: 0.45,
                    ),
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
    final String partnerName = _resolvePartnerDisplayName(space);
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
                      space.isPaired
                          ? '已与 $partnerName ${widget.store.hasLiveConnectedPeer ? '连线' : '配对'}'
                          : '和另一半一步连线',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 17,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      space.isPaired
                          ? '同 Wi-Fi 自动加密同步相册与照片，隐私暗室永不上传'
                          : '扫一次码即刻连线并自动同步相册，空间名随时可改',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (space.isPaired) ...<Widget>[
                const SizedBox(width: 8),
                Icon(
                  widget.store.hasLiveConnectedPeer
                      ? Icons.favorite_rounded
                      : Icons.wifi_tethering_rounded,
                  size: 20,
                  color: widget.store.hasLiveConnectedPeer
                      ? widget.theme.successColor
                      : widget.theme.accent,
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          _buildStepBar(step, space.isPaired),
          const SizedBox(height: 18),
          if (step == 1) _buildRitualStep1(),
          if (step == 2) _buildRitualStep2(),
          if (step == 3) _buildRitualStep3(space),
        ],
      ),
    );
  }

  Widget _buildStepBar(int activeStep, bool isPaired) {
    const labels = <String>['邀请或扫码', '连线自动同步'];
    final int stageIndex = isPaired ? 2 : 1;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 290;
        return Row(
          children: List<Widget>.generate(2, (index) {
            final number = index + 1;
            final done = number < stageIndex;
            final active = number == stageIndex;
            final status = done
                ? '，已完成'
                : isPaired && number == 2
                ? (widget.store.hasLiveConnectedPeer ? '，已连线，等待同步' : '，等待连线')
                : (active ? '，进行中' : '');
            return Expanded(
              child: Semantics(
                selected: active || (isPaired && number == 2),
                label: '第 $number 步：${labels[index]}$status',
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
                          fontWeight: active || (isPaired && number == 2)
                              ? FontWeight.w600
                              : FontWeight.w400,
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

  Widget _buildNearbyLanPeersCard() {
    final peers = widget.store.discoveredPeers;
    if (peers.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const Key('hub_nearby_lan_peers_card'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: widget.theme.successColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: widget.theme.successColor.withValues(alpha: 0.35),
          width: 0.7,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.wifi_tethering_rounded,
                size: 16,
                color: widget.theme.successColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '附近同 Wi-Fi 发现伴侣设备',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 13.4,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final peer in peers) ...<Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    peer.deviceName.trim().isNotEmpty
                        ? peer.deviceName.trim()
                        : '同 Wi-Fi 伴侣设备',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 13.0,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  flex: 0,
                  child: Builder(
                    builder: (_) {
                      final bool peerConnecting =
                          _connectingPeerId == peer.deviceId;
                      final bool peerBtnDisabled =
                          _isUiBusy || _connectingPeerId != null;
                      return Semantics(
                        button: true,
                        enabled: !peerBtnDisabled,
                        label: peerConnecting
                            ? '正在连线 ${peer.deviceName}'
                            : '一键连线 ${peer.deviceName}',
                        child: SpringPressable(
                          key: Key('hub_nearby_peer_connect_${peer.deviceId}'),
                          onTap: peerBtnDisabled
                              ? null
                              : () => _handleConnectNearbyPeer(peer),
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
                                alpha: peerBtnDisabled ? 0.55 : 1.0,
                              ),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              peerConnecting
                                  ? '连线中…'
                                  : (widget.store.isPaired ? '一键连线' : '扫码连线'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: widget.theme.controlActiveFg,
                                fontSize: 11.6,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            if (peer != peers.last) const SizedBox(height: 6),
          ],
        ],
      ),
    );
  }

  Widget _buildRitualStep1() {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final Widget customizeForm = _customizeExpanded
        ? Padding(
            key: const Key('pairing_customize_panel'),
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                TextField(
                  key: const Key('pairing_space_name_field'),
                  controller: _spaceNameCtrl,
                  enabled: !_isUiBusy,
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.textPrimary,
                  ),
                  decoration: _inputDecoration('双人空间名称', '默认：我们的记忆空间'),
                ),
                const SizedBox(height: 10),
                TextField(
                  key: const Key('pairing_my_nickname_field'),
                  controller: _myNicknameCtrl,
                  enabled: !_isUiBusy,
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.textPrimary,
                  ),
                  decoration: _inputDecoration(
                    '我的昵称（选填）',
                    '例如：林深（伴侣未填时默认显示 Ta）',
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '我的专属色点',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: _morandiSwatches
                      .map((swatch) {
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
                                    setState(
                                      () => _selectedSwatchId = swatch.id,
                                    );
                                    _mergeAndRememberTransportMeta(
                                      <String, dynamic>{
                                        'myMorandiSwatchId': swatch.id,
                                      },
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
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? swatch.color.withValues(alpha: 0.16)
                                        : widget.theme.surfaceSecondary
                                              .withValues(alpha: 0.45),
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
                                          style:
                                              ThemeTypography.editorialCaptionStyle(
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
                      })
                      .toList(growable: false),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LayoutBuilder(
          builder: (ctx, constraints) {
            final double textScale = MediaQuery.textScalerOf(ctx).scale(1.0);
            final bool stackModeTabs =
                constraints.maxWidth < 290 || textScale >= 1.25;
            final Widget createBtn = _ChoiceCapsule(
              key: const Key('ritual_mode_create'),
              theme: widget.theme,
              label: '邀请另一半',
              icon: Icons.qr_code_2_rounded,
              selected: !_joinMode,
              onTap: _isUiBusy ? null : () => setState(() => _joinMode = false),
            );
            final Widget joinBtn = _ChoiceCapsule(
              key: const Key('ritual_mode_join'),
              theme: widget.theme,
              label: '扫码加入',
              icon: Icons.qr_code_scanner_rounded,
              selected: _joinMode,
              onTap: _isUiBusy ? null : () => setState(() => _joinMode = true),
            );
            if (stackModeTabs) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  createBtn,
                  const SizedBox(height: 8),
                  joinBtn,
                ],
              );
            }
            return Row(
              children: <Widget>[
                Expanded(child: createBtn),
                const SizedBox(width: 8),
                Expanded(child: joinBtn),
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        if (!_joinMode) ...<Widget>[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: widget.theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '点一下生成邀请二维码，另一半扫一扫就自动连上线',
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 13.6,
                    fontWeight: FontWeight.w500,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '连上同一 Wi-Fi 后会自动同步相册与照片，空间名与称呼配对后随时可改。',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.8,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _PrimaryActionButton(
            key: const Key('generate_wax_invite_btn'),
            theme: widget.theme,
            label: _isUiBusy ? '正在准备二维码…' : '邀请另一半（生成二维码）',
            icon: Icons.qr_code_2_rounded,
            onTap: _isUiBusy ? null : _handleCreateInvite,
          ),
          const SizedBox(height: 10),
          Semantics(
            button: true,
            toggled: _customizeExpanded,
            label: '自定义空间名、昵称与头像色',
            child: SpringPressable(
              key: const Key('pairing_customize_toggle'),
              onTap: _isUiBusy
                  ? null
                  : () {
                      unawaited(
                        HapticsService.instance.trigger(HapticCue.lightTap),
                      );
                      setState(() => _customizeExpanded = !_customizeExpanded);
                    },
              borderRadius: 12,
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.tune_rounded,
                      size: 15,
                      color: widget.theme.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '自定义空间名、昵称与头像色（选填）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: widget.theme.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Icon(
                      _customizeExpanded
                          ? Icons.keyboard_arrow_up_rounded
                          : Icons.keyboard_arrow_down_rounded,
                      size: 18,
                      color: widget.theme.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (reduceMotion)
            customizeForm
          else
            AnimatedSize(
              duration: AppMotion.quickSwitch,
              curve: AppMotion.switchCurve,
              alignment: Alignment.topCenter,
              child: customizeForm,
            ),
        ] else ...<Widget>[
          if (widget.store.discoveredPeers.isNotEmpty) ...<Widget>[
            _buildNearbyLanPeersCard(),
            const SizedBox(height: 12),
          ],
          Container(
            key: const Key('couple_join_otp_section'),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            decoration: BoxDecoration(
              color: widget.theme.surfaceSecondary.withValues(alpha: 0.42),
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: widget.theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  '输入伴侣 6 位核验短码',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '打开即输或一键粘贴 6 位短码，填满自动收拢核验安全纹章',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.6,
                  ),
                ),
                const SizedBox(height: 12),
                ExpandableOtpCapsule(
                  key: ValueKey<String>('couple_join_otp_$_joinOtpResetSeed'),
                  theme: widget.theme,
                  controller: _joinOtpCtrl,
                  phase: _joinOtpPhase,
                  enabled: !_isUiBusy,
                  digitsOnly: false,
                  verifyingText: '正在核验安全纹章…',
                  verifiedText: _joinOtpVerifiedText,
                  errorText: _joinOtpErrorText,
                  pasteButtonLabel: '粘贴 6 位码',
                  slotsKey: const Key('couple_join_otp_slots'),
                  inputFieldKey: const Key('couple_join_otp_input'),
                  statusPillKey: const Key('couple_join_otp_status'),
                  pasteButtonKey: const Key('couple_join_otp_paste_btn'),
                  onChanged: (val) {
                    if (val.length < 6 &&
                        (_joinShortCodeStaged ||
                            _rememberedJoinShortCode.isNotEmpty ||
                            _joinOtpPhase != OtpCapsulePhase.input)) {
                      setState(() {
                        _joinShortCodeStaged = false;
                        _rememberedJoinShortCode = '';
                        _joinOtpPhase = OtpCapsulePhase.input;
                      });
                    }
                  },
                  onPasteRaw: _handleJoinOtpPasteRaw,
                  onPasteEmpty: () {
                    if (!mounted) return;
                    GlassToast.show(
                      context,
                      '剪贴板暂无 6 位核验短码，可手动输入或扫伴侣二维码',
                      theme: widget.theme,
                      icon: Icons.content_paste_rounded,
                    );
                  },
                  onCompleted: _handleJoinOtpCompleted,
                ),
                if (_joinShortCodeStaged &&
                    _rememberedJoinShortCode.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Container(
                    key: const Key('couple_join_otp_staged_hint'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.cardSurfaceBg,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: widget.theme.cardBorderColor,
                        width: 0.6,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.schedule_outlined,
                          size: 14,
                          color: widget.theme.textSecondary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '已暂存短码 ${_formatShortCode(_rememberedJoinShortCode)}，等待扫描或粘贴邀请码后自动核验（轻点上方短码可直接修改）',
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 11.4,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_rememberedJoinShortCode.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Align(
                    alignment: Alignment.center,
                    child: Semantics(
                      button: true,
                      enabled: !_isUiBusy,
                      label: '重新输入 6 位短码',
                      child: SpringPressable(
                        key: const Key('couple_join_otp_reset_btn'),
                        onTap: _isUiBusy
                            ? null
                            : () {
                                _joinOtpErrorTimer?.cancel();
                                setState(() {
                                  _rememberedJoinShortCode = '';
                                  _joinShortCodeStaged = false;
                                  _joinOtpPhase = OtpCapsulePhase.input;
                                  _joinOtpCtrl.clear();
                                  _joinOtpResetSeed++;
                                });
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
                            vertical: 10,
                          ),
                          child: Text(
                            '重新输入 6 位短码',
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          _PrimaryActionButton(
            key: const Key('open_qr_scanner_btn'),
            theme: widget.theme,
            label: _isUiBusy ? '正在连线…' : '打开相机扫一扫',
            icon: Icons.qr_code_scanner_rounded,
            onTap: _isUiBusy ? null : _handleOpenCameraScannerForJoin,
          ),
          const SizedBox(height: 10),
          _SecondaryActionButton(
            key: const Key('paste_pairing_payload_btn'),
            theme: widget.theme,
            label: '粘贴伴侣发来的邀请码',
            icon: Icons.content_paste_rounded,
            onTap: _isUiBusy ? null : _handlePasteJoinPayloadFromClipboard,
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
            decoration: _inputDecoration('或手动粘贴邀请码 / 设备授权码', '粘贴伴侣分享的邀请内容'),
          ),
          const SizedBox(height: 12),
          _PrimaryActionButton(
            key: const Key('join_by_code_submit_btn'),
            theme: widget.theme,
            label: _isUiBusy ? '正在连线…' : '立即加入',
            icon: Icons.favorite_outline_rounded,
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
                            '正在等待伴侣扫码加入',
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
                  '可点击重新生成二维码让伴侣扫描；若伴侣异地已扫码，也可点击下方录入伴侣回执码。',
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
            label: '异地 / 手动扫码或粘贴伴侣回执',
            icon: Icons.qr_code_scanner_rounded,
            onTap: _isUiBusy ? null : _handleOpenPartnerReceiptSheet,
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (ctx, constraints) {
              final double textScale = MediaQuery.textScalerOf(ctx).scale(1.0);
              final bool stackBtns =
                  constraints.maxWidth < 290 || textScale >= 1.25;
              final Widget regenBtn = _SecondaryActionButton(
                theme: widget.theme,
                label: '重新生成二维码',
                onTap: _isUiBusy ? null : _handleCreateInvite,
              );
              final Widget cancelBtn = _SecondaryActionButton(
                key: const Key('cancel_pending_pairing_btn'),
                theme: widget.theme,
                label: '取消本次配对',
                onTap: _isUiBusy ? null : _handleCancelPendingPairing,
              );
              if (stackBtns) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    regenBtn,
                    const SizedBox(height: 8),
                    cancelBtn,
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: regenBtn),
                  const SizedBox(width: 10),
                  Expanded(child: cancelBtn),
                ],
              );
            },
          ),
        ],
      );
    }

    final compactQrPayload = invite.toCompactQrString();
    final lanListenerReady =
        _pairingLanTransport?.isServerRunning == true ||
        _observedLanTransport?.isServerRunning == true;

    final Widget qrInviteBox = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Column(
        children: <Widget>[
          _AdaptiveStandardQrView(
            key: const Key('wax_pairing_qr_widget'),
            data: compactQrPayload,
            size: 204,
            theme: widget.theme,
            centerSealColor: WaxSealStyle.crimsonSea.waxColor,
            centerSealSymbol: '♡',
            semanticsLabel: '邀请另一半二维码',
          ),
          const SizedBox(height: 12),
          Text(
            '让另一半打开「扫码加入」扫一下，同 Wi-Fi 下自动连线同步',
            textAlign: TextAlign.center,
            style: ThemeTypography.bodyStyle(
              color: widget.theme.textPrimary,
              fontSize: 13.0,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _activeSixDigitCode,
            key: const Key('wax_pairing_six_digit_code'),
            style: ThemeTypography.displayNumeralStyle(
              color: widget.theme.textSecondary,
              fontSize: 20,
              letterSpacing: 2.0,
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
                        Flexible(
                          child: Text(
                            expired ? '已过期' : '有效期 $countdown',
                            key: const Key('wax_invite_countdown_text'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.monoMetaStyle(
                              color: expired
                                  ? widget.theme.dangerColor
                                  : widget.theme.textPrimary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Semantics(
                    button: true,
                    enabled: !expired,
                    label: expired ? '邀请码已过期不可复制' : '复制邀请码发给另一半',
                    child: SpringPressable(
                      key: const Key('copy_wax_payload_btn'),
                      onTap: expired
                          ? null
                          : () {
                              if (invite.isExpiredAt(_nowMs())) {
                                GlassToast.show(
                                  context,
                                  '当前邀请已超时失效，请重新生成',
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
                                '已复制邀请码，请直接私发给伴侣',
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
                                    expired ? '已过期' : '复制邀请码',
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
                ],
              );
            },
          ),
          const SizedBox(height: 10),
          Builder(
            builder: (_) {
              final allHosts = invite.allCandidateHosts;
              final hasEndpoint = allHosts.isNotEmpty && invite.lanPort >= 1024;
              final endpointHint = hasEndpoint
                  ? (allHosts.length > 1
                        ? '已写入 ${allHosts.first}:${invite.lanPort} 等 ${allHosts.length} 个热点/Wi-Fi 地址 · 扫码即可直连'
                        : (lanListenerReady
                              ? '同 Wi-Fi/热点自动连线已就绪（${allHosts.first}:${invite.lanPort}）'
                              : '已写入本机地址 ${allHosts.first}:${invite.lanPort} · 双方连同一 Wi-Fi 或热点即可直连'))
                  : '暂未检测到 Wi-Fi 或个人热点地址 · 开完热点后点下方「刷新热点/Wi-Fi 地址」更新二维码';
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: hasEndpoint
                          ? widget.theme.successColor.withValues(alpha: 0.12)
                          : widget.theme.warmGoldInk.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      endpointHint,
                      textAlign: TextAlign.center,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: hasEndpoint
                            ? widget.theme.successColor
                            : widget.theme.warmGoldInk,
                        fontSize: 11.4,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Center(
                    child: Semantics(
                      button: true,
                      enabled: !_refreshingInviteLan,
                      label: '刷新本机热点或局域网地址并更新二维码',
                      child: SpringPressable(
                        key: const Key('refresh_invite_lan_address_btn'),
                        onTap: _refreshingInviteLan
                            ? null
                            : _handleRefreshActiveInviteLanAddress,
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
                                    Icons.wifi_tethering_rounded,
                                    size: 13.5,
                                    color: widget.theme.accent,
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      _refreshingInviteLan
                                          ? '正在刷新地址…'
                                          : '刷新热点/Wi-Fi 地址',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
                                            color: widget.theme.textPrimary,
                                            fontSize: 11.6,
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
                ],
              );
            },
          ),
        ],
      ),
    );

    final Widget pendingOtpVerifyBox = Container(
      key: const Key('couple_pending_otp_section'),
      padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.42),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '输入伴侣 6 位核验短码',
            textAlign: TextAlign.center,
            style: ThemeTypography.sectionHeadingStyle(
              color: widget.theme.textPrimary,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '配对双方短码一致即确认端到端安全握手',
            textAlign: TextAlign.center,
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.textSecondary,
              fontSize: 11.6,
            ),
          ),
          const SizedBox(height: 12),
          ExpandableOtpCapsule(
            key: ValueKey<String>('couple_pending_otp_$_pendingOtpResetSeed'),
            theme: widget.theme,
            controller: _pendingOtpCtrl,
            enabled: !_isUiBusy,
            digitsOnly: false,
            compact: true,
            verifyingText: '正在核验安全纹章…',
            verifiedText: '安全短码核对一致',
            errorText: '短码与当前二维码不一致，请重输',
            pasteButtonLabel: '粘贴 6 位码',
            slotsKey: const Key('couple_pending_otp_slots'),
            inputFieldKey: const Key('couple_pending_otp_input'),
            statusPillKey: const Key('couple_pending_otp_status'),
            pasteButtonKey: const Key('couple_pending_otp_paste_btn'),
            onPasteEmpty: () {
              if (!mounted) return;
              GlassToast.show(
                context,
                '剪贴板暂无 6 位核验短码',
                theme: widget.theme,
                icon: Icons.content_paste_rounded,
              );
            },
            onCompleted: _handlePendingOtpVerify,
          ),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        LayoutBuilder(
          builder: (ctx, constraints) {
            final textScale = MediaQuery.textScalerOf(ctx).scale(1.0);
            final useSideBySide =
                constraints.maxWidth >= 540 && textScale < 1.25;
            if (useSideBySide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(flex: 48, child: qrInviteBox),
                  const SizedBox(width: 12),
                  Expanded(flex: 52, child: pendingOtpVerifyBox),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                qrInviteBox,
                const SizedBox(height: 12),
                pendingOtpVerifyBox,
              ],
            );
          },
        ),
        if (widget.store.discoveredPeers.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          _buildNearbyLanPeersCard(),
        ],
        const SizedBox(height: 12),
        // 异地或跨网兜底入口（不再作为强制二次扫码拦截步骤）
        _SecondaryActionButton(
          key: const Key('partner_scanned_next_btn'),
          theme: widget.theme,
          label: '异地 / 未自动跳转？扫或贴伴侣回执',
          icon: Icons.qr_code_scanner_rounded,
          onTap: _isUiBusy ? null : _handleOpenPartnerReceiptSheet,
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (ctx, constraints) {
            final double textScale = MediaQuery.textScalerOf(ctx).scale(1.0);
            final bool stackBtns =
                constraints.maxWidth < 290 || textScale >= 1.25;
            final Widget regenBtn = _SecondaryActionButton(
              theme: widget.theme,
              label: '重新生成',
              onTap: _isUiBusy ? null : _handleCreateInvite,
            );
            final Widget cancelBtn = _SecondaryActionButton(
              key: const Key('cancel_pending_pairing_btn'),
              theme: widget.theme,
              label: '取消本次配对',
              onTap: _isUiBusy ? null : _handleCancelPendingPairing,
            );
            if (stackBtns) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  regenBtn,
                  const SizedBox(height: 8),
                  cancelBtn,
                ],
              );
            }
            return Row(
              children: <Widget>[
                Expanded(child: regenBtn),
                const SizedBox(width: 10),
                Expanded(child: cancelBtn),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildOverviewSafetyPill({
    required Key badgeKey,
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Container(
      key: badgeKey,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.34), width: 0.6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: color,
                fontSize: 11.4,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSafetyEmblemTile(
    SafetySealEmblem emblem,
    int index, {
    required bool locked,
    required bool isSpaceKeyBound,
  }) {
    final checked = locked || _checkedEmblemIndices.contains(index);
    final activeTone = isSpaceKeyBound
        ? widget.theme.successColor
        : widget.theme.warmGoldInk;
    return Semantics(
      button: !locked,
      checked: checked,
      label:
          '第 ${index + 1} 枚${isSpaceKeyBound ? '安全纹章' : '身份公钥纹章'}：${emblem.label}${checked ? '，已核对' : ''}',
      child: SpringPressable(
        onTap: locked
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
            color: checked
                ? activeTone.withValues(alpha: 0.10)
                : widget.theme.surfaceSecondary.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: checked
                  ? activeTone.withValues(alpha: 0.45)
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
                  color: checked ? activeTone : widget.theme.textSecondary,
                  fontSize: 10,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                emblem.symbol,
                style: TextStyle(
                  fontSize: 22,
                  color: checked ? activeTone : widget.theme.textPrimary,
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

  Widget _buildLiveSyncProgressBanner(CoupleSpace space) {
    final bool liveConnected = widget.store.hasLiveConnectedPeer;
    final String partnerName = _resolvePartnerDisplayName(space);
    final int pendingOps = widget.store.pendingOfflineOpCount;

    Widget buildBody(CoupleSyncProgress? progress) {
      final bool isBackfilling =
          progress != null &&
          (progress.isSyncing ||
              (progress.totalCount > 0 &&
                  progress.syncedCount < progress.totalCount));
      final String headline;
      if (isBackfilling && liveConnected) {
        headline =
            '正在整理相册与照片 ${progress.syncedCount} / ${progress.totalCount} 张';
      } else if (liveConnected && pendingOps > 0) {
        headline = '已连线 $partnerName · $pendingOps 项待同步';
      } else if (liveConnected) {
        headline = '已连线 $partnerName · 相册与照片自动加密同步';
      } else if (pendingOps > 0) {
        headline = '待同步 $pendingOps 项 · 连上同一 Wi-Fi 后自动发送';
      } else {
        headline = '已配对 $partnerName · 连上同一 Wi-Fi 自动同步';
      }
      final String? diagnostic = widget.store.lastTransportDiagnosticMessage;
      final String subline =
          isBackfilling && liveConnected && progress.statusText.isNotEmpty
          ? progress.statusText
          : (liveConnected
                ? '当前局域网实时通道已畅通'
                : ((diagnostic != null && diagnostic.isNotEmpty)
                      ? diagnostic
                      : '请确认双方连入同一 Wi-Fi 或手机热点；异地可在同步中心配置网盘/云中继'));

      return Container(
        key: const Key('hub_live_sync_progress_card'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: liveConnected
              ? widget.theme.successColor.withValues(alpha: 0.09)
              : widget.theme.surfaceSecondary.withValues(alpha: 0.45),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: (liveConnected || isBackfilling)
                ? widget.theme.successColor.withValues(alpha: 0.36)
                : widget.theme.cardBorderColor,
            width: 0.7,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: liveConnected
                        ? widget.theme.successColor.withValues(alpha: 0.16)
                        : widget.theme.cardSurfaceBg,
                  ),
                  child: Icon(
                    isBackfilling
                        ? Icons.sync_rounded
                        : (liveConnected
                              ? Icons.wifi_tethering_rounded
                              : Icons.cloud_done_outlined),
                    size: 18,
                    color: liveConnected || isBackfilling
                        ? widget.theme.successColor
                        : widget.theme.textSecondary,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        headline,
                        key: const Key('hub_sync_progress_text'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: widget.theme.textPrimary,
                          fontSize: 13.6,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subline,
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
                const SizedBox(width: 8),
                Flexible(
                  flex: 0,
                  child: Semantics(
                    button: true,
                    enabled: !_syncingBackfill,
                    label: '立即同步相册与照片',
                    child: SpringPressable(
                      key: const Key('hub_trigger_backfill_btn'),
                      onTap: _syncingBackfill
                          ? null
                          : _handleManualSyncAndBackfill,
                      borderRadius: 999,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 40),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: widget.theme.controlActiveBg.withValues(
                            alpha: _syncingBackfill ? 0.55 : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          _syncingBackfill ? '同步中' : '立即同步',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: widget.theme.controlActiveFg,
                            fontSize: 11.6,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (isBackfilling && progress.totalCount > 0) ...<Widget>[
              const SizedBox(height: 10),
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
                        widthFactor:
                            (progress.syncedCount / progress.totalCount).clamp(
                              0.05,
                              1.0,
                            ),
                        child: ColoredBox(color: widget.theme.successColor),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }

    final bridge = widget.coupleLibraryBridge;
    if (bridge == null) {
      return buildBody(null);
    }
    return ValueListenableBuilder<CoupleSyncProgress>(
      valueListenable: bridge.syncProgressListenable,
      builder: (context, progress, _) => buildBody(progress),
    );
  }

  Widget _buildRitualStep3(CoupleSpace space) {
    final activeSeal = _identityOnlyVerification
        ? null
        : _validActiveSafetySeal;
    final hasV2Seal = activeSeal != null;
    final displayState = _resolveSafetyVerificationDisplayState(space);
    final sealLocked = _isSealStampedLocked(displayState, activeSeal);
    final emblems = _resolveDisplayedSafetyEmblems(space);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final receipt = _myGeneratedReceipt;
    final canStamp =
        !sealLocked &&
        !(_resolvingSafetySeal && !hasV2Seal) &&
        space.isPaired &&
        emblems.length == 4 &&
        !_emblemMismatchFlagged;

    final ({IconData icon, String label, Color color}) scopeBadgeMeta =
        switch (displayState) {
          _SafetyVerificationDisplayState.verifiedSpaceKeyV2 => (
            icon: Icons.verified_rounded,
            label: '密钥与身份已核验（v${space.spaceKeyVersion}）',
            color: widget.theme.successColor,
          ),
          _SafetyVerificationDisplayState.verifiedIdentityOnlyV1 => (
            icon: Icons.verified_user_outlined,
            label: '身份公钥已核验（未绑密钥）',
            color: widget.theme.warmGoldInk,
          ),
          _SafetyVerificationDisplayState.needsReverifyKeyChanged => (
            icon: Icons.gpp_maybe_outlined,
            label: '空间密钥已变更（当前 v${space.spaceKeyVersion}）',
            color: widget.theme.dangerColor,
          ),
          _SafetyVerificationDisplayState.unverified =>
            hasV2Seal
                ? (
                    icon: Icons.shield_outlined,
                    label: '未核验 · 身份与空间密钥（v${activeSeal.keyVersion}）',
                    color: widget.theme.accent,
                  )
                : (
                    icon: Icons.badge_outlined,
                    label: '未核验 · 仅双方身份公钥（未绑密钥）',
                    color: widget.theme.warmGoldInk,
                  ),
        };

    final ({String message, Color color, IconData icon})? reverifyHintMeta;
    if (displayState ==
        _SafetyVerificationDisplayState.needsReverifyKeyChanged) {
      reverifyHintMeta = (
        message: '空间密钥已变更，请重新核对当前纹章并长按下方火漆章完成重新落印。',
        color: widget.theme.dangerColor,
        icon: Icons.gpp_maybe_outlined,
      );
    } else if (displayState ==
            _SafetyVerificationDisplayState.verifiedIdentityOnlyV1 &&
        hasV2Seal) {
      reverifyHintMeta = (
        message:
            '建议重新核对新版纹章以确认当前活跃空间密钥（v${activeSeal.keyVersion}），核对一致后长按下方火漆章即可升级落印。',
        color: widget.theme.warmGoldInk,
        icon: Icons.upgrade_rounded,
      );
    } else {
      reverifyHintMeta = null;
    }

    final String descriptionText;
    if (displayState == _SafetyVerificationDisplayState.verifiedSpaceKeyV2) {
      descriptionText =
          '4 枚安全纹章已核对落印，双端身份与当前活跃空间密钥（v${space.spaceKeyVersion}）一致。';
    } else if (hasV2Seal) {
      descriptionText =
          '以下 4 枚安全纹章由空间 ID、双方身份公钥与当前活跃空间密钥（v${activeSeal.keyVersion}）共同派生，与伴侣当面核对一致后长按落印。';
    } else if (displayState ==
        _SafetyVerificationDisplayState.verifiedIdentityOnlyV1) {
      descriptionText =
          '4 枚身份公钥纹章已核对落印。以下 4 枚纹章仅基于双方身份公钥与空间 ID 派生，用于核对身份归属，不代表已验证当前会话加密密钥。';
    } else {
      descriptionText = '以下 4 枚纹章仅基于双方身份公钥与空间 ID 派生，可与旧版核对身份；不代表已验证当前空间密钥。';
    }

    final String confirmCheckboxLabel = hasV2Seal
        ? '我已与伴侣核对上述 4 枚安全纹章一致'
        : '我已与伴侣核对上述 4 枚双方身份公钥纹章一致';

    final String sealSemanticsLabel;
    if (displayState == _SafetyVerificationDisplayState.verifiedSpaceKeyV2) {
      sealSemanticsLabel = '火漆已落印，密钥与身份已核验（v${space.spaceKeyVersion}）';
    } else if (sealLocked) {
      sealSemanticsLabel = '火漆已落印，双方身份公钥已核验（未绑密钥）';
    } else if (_emblemMismatchFlagged) {
      sealSemanticsLabel = '纹章存在差异，火漆落印已锁定';
    } else if (displayState ==
            _SafetyVerificationDisplayState.verifiedIdentityOnlyV1 &&
        hasV2Seal) {
      sealSemanticsLabel =
          '长按 0.8 秒火漆章升级完成身份与当前活跃空间密钥（v${activeSeal.keyVersion}）核验';
    } else if (displayState ==
        _SafetyVerificationDisplayState.needsReverifyKeyChanged) {
      sealSemanticsLabel = hasV2Seal
          ? '空间密钥已变更，长按 0.8 秒火漆章重新完成身份与空间密钥（v${activeSeal.keyVersion}）核验'
          : '空间密钥已变更，长按 0.8 秒火漆章重新完成双方身份公钥核验';
    } else {
      sealSemanticsLabel = hasV2Seal
          ? '长按 0.8 秒火漆章完成身份与空间密钥（v${activeSeal.keyVersion}）核验落印'
          : '长按 0.8 秒火漆章完成双方身份公钥核验落印（不含会话密钥）';
    }

    final Color sealProgressColor =
        displayState == _SafetyVerificationDisplayState.verifiedSpaceKeyV2
        ? widget.theme.successColor
        : (displayState ==
                  _SafetyVerificationDisplayState.needsReverifyKeyChanged
              ? widget.theme.dangerColor
              : widget.theme.warmGoldInk);

    final WaxSealStyle sealMedallionStyle =
        displayState == _SafetyVerificationDisplayState.verifiedSpaceKeyV2
        ? WaxSealStyle.pineStar
        : (sealLocked ? WaxSealStyle.amberHearts : WaxSealStyle.crimsonSea);

    final ({IconData icon, String shortLabel, Color color, String semantics})
    headerMeta = switch (displayState) {
      _SafetyVerificationDisplayState.verifiedSpaceKeyV2 => (
        icon: Icons.verified_user_rounded,
        shortLabel: '已核验 v${space.spaceKeyVersion}',
        color: widget.theme.successColor,
        semantics: '隐私与加密验证，密钥与身份已核验（v${space.spaceKeyVersion}）',
      ),
      _SafetyVerificationDisplayState.verifiedIdentityOnlyV1 => (
        icon: Icons.verified_user_outlined,
        shortLabel: hasV2Seal ? '待升级核验' : '仅身份核验',
        color: widget.theme.warmGoldInk,
        semantics: '隐私与加密验证，双方身份公钥已核验（未绑密钥）',
      ),
      _SafetyVerificationDisplayState.needsReverifyKeyChanged => (
        icon: Icons.gpp_maybe_outlined,
        shortLabel: '需重验',
        color: widget.theme.dangerColor,
        semantics: '隐私与加密验证，空间密钥已变更，请重新核对当前纹章',
      ),
      _SafetyVerificationDisplayState.unverified => (
        icon: Icons.shield_outlined,
        shortLabel: '未核验',
        color: widget.theme.accent,
        semantics: '隐私与加密验证，展开核对当前安全纹章',
      ),
    };

    final Widget privacyVerifyBody = _privacyVerifyExpanded
        ? Padding(
            key: const Key('hub_privacy_verify_panel'),
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (receipt != null) ...<Widget>[
                  _buildMyPartnerReceiptCard(receipt),
                  const SizedBox(height: 14),
                ] else if (space.isPaired && !space.safetyVerified) ...<Widget>[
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
                                  final lan = await widget.store
                                      .queryLocalLanAddress();
                                  final generated = await widget.store
                                      .buildPartnerPairingReceiptAsync(
                                        challengeCode:
                                            _lastAcceptedChallengeCode,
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
                                  setState(
                                    () => _myGeneratedReceipt = generated,
                                  );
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
                                      _generatingReceipt
                                          ? '正在生成回执…'
                                          : '展示我的配对回执二维码',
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
                  ),
                  const SizedBox(height: 12),
                ],
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Container(
                      key: const Key('safety_verification_scope_badge'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: scopeBadgeMeta.color.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: scopeBadgeMeta.color.withValues(alpha: 0.35),
                          width: 0.6,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            scopeBadgeMeta.icon,
                            size: 13,
                            color: scopeBadgeMeta.color,
                          ),
                          const SizedBox(width: 5),
                          Flexible(
                            child: Text(
                              scopeBadgeMeta.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.editorialCaptionStyle(
                                color: scopeBadgeMeta.color,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (hasV2Seal) ...<Widget>[
                      Container(
                        key: const Key('safety_seal_key_version_badge'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: widget.theme.surfaceSecondary.withValues(
                            alpha: 0.65,
                          ),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: widget.theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          'v${activeSeal.keyVersion}',
                          style: ThemeTypography.monoMetaStyle(
                            color: widget.theme.textPrimary,
                            fontSize: 11.2,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Semantics(
                        label:
                            '8 位短确认码 ${activeSeal.formattedCheckCode}，密钥版本 v${activeSeal.keyVersion}',
                        child: Container(
                          key: const Key('safety_seal_v2_check_code'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: widget.theme.surfaceSecondary.withValues(
                              alpha: 0.65,
                            ),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: widget.theme.cardBorderColor,
                              width: 0.6,
                            ),
                          ),
                          child: Text(
                            '确认码 ${activeSeal.formattedCheckCode}',
                            style: ThemeTypography.monoMetaStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 11.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (reverifyHintMeta != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('safety_verification_reverify_hint'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: reverifyHintMeta.color.withValues(alpha: 0.11),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: reverifyHintMeta.color.withValues(alpha: 0.36),
                        width: 0.7,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            reverifyHintMeta.icon,
                            size: 15,
                            color: reverifyHintMeta.color,
                          ),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            reverifyHintMeta.message,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: reverifyHintMeta.color,
                              fontSize: 12.0,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                Text(
                  descriptionText,
                  key: const Key('safety_verification_description'),
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 12.8,
                  ),
                ),
                if (_validActiveSafetySeal != null &&
                    displayState !=
                        _SafetyVerificationDisplayState.verifiedSpaceKeyV2)
                  TextButton(
                    key: const Key('safety_verification_scope_toggle'),
                    onPressed: () {
                      setState(() {
                        _identityOnlyVerification = !_identityOnlyVerification;
                        _emblemsConfirmedByUser = false;
                        _emblemMismatchFlagged = false;
                        _checkedEmblemIndices.clear();
                        _isHoldingSeal = false;
                        _activeSealPointer = null;
                        _sealHoldCtrl.reset();
                      });
                    },
                    child: Text(
                      _identityOnlyVerification
                          ? '切换为身份与空间密钥核验'
                          : '对方使用旧版？切换为仅身份核验',
                    ),
                  ),
                const SizedBox(height: 12),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final double textScale = MediaQuery.textScalerOf(context)
                        .scale(1.0);
                    final useTwoByTwo =
                        (constraints.maxWidth < 330 || textScale >= 1.25) &&
                        emblems.length == 4;
                    if (useTwoByTwo) {
                      return Column(
                        children: <Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: _buildSafetyEmblemTile(
                                  emblems[0],
                                  0,
                                  locked: sealLocked,
                                  isSpaceKeyBound: hasV2Seal,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _buildSafetyEmblemTile(
                                  emblems[1],
                                  1,
                                  locked: sealLocked,
                                  isSpaceKeyBound: hasV2Seal,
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
                                  locked: sealLocked,
                                  isSpaceKeyBound: hasV2Seal,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _buildSafetyEmblemTile(
                                  emblems[3],
                                  3,
                                  locked: sealLocked,
                                  isSpaceKeyBound: hasV2Seal,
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
                              locked: sealLocked,
                              isSpaceKeyBound: hasV2Seal,
                            ),
                          ),
                        );
                      }),
                    );
                  },
                ),
                if (!sealLocked &&
                    space.isPaired &&
                    emblems.length == 4) ...<Widget>[
                  const SizedBox(height: 12),
                  Container(
                    key: const Key('safety_emblem_confirm_card'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: _emblemMismatchFlagged
                          ? widget.theme.dangerColor.withValues(alpha: 0.10)
                          : widget.theme.surfaceSecondary.withValues(
                              alpha: 0.45,
                            ),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: _emblemMismatchFlagged
                            ? widget.theme.dangerColor.withValues(alpha: 0.45)
                            : (_emblemsConfirmedByUser
                                  ? (hasV2Seal
                                            ? widget.theme.successColor
                                            : widget.theme.warmGoldInk)
                                        .withValues(alpha: 0.45)
                                  : widget.theme.cardBorderColor),
                        width: 0.7,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Semantics(
                          button: true,
                          checked:
                              _emblemsConfirmedByUser &&
                              !_emblemMismatchFlagged,
                          label: confirmCheckboxLabel,
                          child: SpringPressable(
                            key: const Key('safety_emblem_confirm_checkbox'),
                            onTap: () {
                              unawaited(
                                HapticsService.instance.trigger(
                                  HapticCue.lightTap,
                                ),
                              );
                              setState(() {
                                _emblemMismatchFlagged = false;
                                _emblemsConfirmedByUser =
                                    !_emblemsConfirmedByUser;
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
                                    (_emblemsConfirmedByUser &&
                                            !_emblemMismatchFlagged)
                                        ? Icons.check_box_rounded
                                        : Icons.check_box_outline_blank_rounded,
                                    size: 19,
                                    color:
                                        (_emblemsConfirmedByUser &&
                                            !_emblemMismatchFlagged)
                                        ? (hasV2Seal
                                              ? widget.theme.successColor
                                              : widget.theme.warmGoldInk)
                                        : widget.theme.textSecondary,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      confirmCheckboxLabel,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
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
                                  HapticsService.instance.trigger(
                                    HapticCue.lightTap,
                                  ),
                                );
                                setState(() {
                                  _emblemMismatchFlagged =
                                      !_emblemMismatchFlagged;
                                  if (_emblemMismatchFlagged) {
                                    _emblemsConfirmedByUser = false;
                                    _checkedEmblemIndices.clear();
                                  }
                                });
                                if (_emblemMismatchFlagged) {
                                  GlassToast.show(
                                    context,
                                    '已拦截落印；若双机纹章不一致，请立即解除绑定',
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
                                          : '纹章不一致？点击拦截',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          ThemeTypography.editorialCaptionStyle(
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
                const SizedBox(height: 16),
                Center(
                  child: Column(
                    children: <Widget>[
                      Semantics(
                        button: true,
                        enabled: canStamp,
                        label: sealSemanticsLabel,
                        child: Listener(
                          key: const Key('wax_seal_hold_button'),
                          onPointerDown: sealLocked
                              ? null
                              : (event) => _startSealHold(event.pointer),
                          onPointerUp: sealLocked
                              ? null
                              : (event) => _cancelSealHold(event.pointer),
                          onPointerCancel: sealLocked
                              ? null
                              : (event) => _cancelSealHold(event.pointer),
                          child: RepaintBoundary(
                            child: AnimatedBuilder(
                              animation: _sealHoldCtrl,
                              builder: (context, child) {
                                final progress = sealLocked
                                    ? 1.0
                                    : _sealHoldCtrl.value;
                                final scale = reduceMotion
                                    ? 1.0
                                    : (_isHoldingSeal
                                          ? (1.0 - progress * 0.06)
                                          : 1.0);
                                return Transform.scale(
                                  scale: scale,
                                  child: SizedBox(
                                    width: 108,
                                    height: 108,
                                    child: CustomPaint(
                                      painter: _SealProgressRingPainter(
                                        progress: progress,
                                        trackColor:
                                            widget.theme.cardBorderColor,
                                        progressColor: sealProgressColor,
                                      ),
                                      child: Center(
                                        child: WaxSealMedallionWidget(
                                          style: sealMedallionStyle,
                                          size: 80,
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
                      const SizedBox(height: 8),
                      AnimatedBuilder(
                        animation: _sealHoldCtrl,
                        builder: (context, _) {
                          final String text;
                          final Color hintColor;
                          if (displayState ==
                              _SafetyVerificationDisplayState
                                  .verifiedSpaceKeyV2) {
                            text = hasV2Seal
                                ? '火漆已落印 · 密钥与身份已核验（v${space.spaceKeyVersion} · 确认码 ${activeSeal.formattedCheckCode}）'
                                : '火漆已落印 · 密钥与身份已核验（v${space.spaceKeyVersion}）';
                            hintColor = widget.theme.successColor;
                          } else if (sealLocked) {
                            text = '火漆已落印 · 双方身份公钥已核验（未绑密钥）';
                            hintColor = widget.theme.warmGoldInk;
                          } else if (_emblemMismatchFlagged) {
                            text = '已锁定落印 · 请核对或解除绑定';
                            hintColor = widget.theme.dangerColor;
                          } else if (_isHoldingSeal) {
                            text =
                                '落印中 ${(0.8 * (1.0 - _sealHoldCtrl.value)).clamp(0.0, 0.8).toStringAsFixed(1)}s…';
                            hintColor = sealProgressColor;
                          } else if (displayState ==
                              _SafetyVerificationDisplayState
                                  .needsReverifyKeyChanged) {
                            text = hasV2Seal
                                ? '长按火漆章 0.8s 重新落印（空间密钥 v${activeSeal.keyVersion}）'
                                : '长按火漆章 0.8s 重新完成双方身份公钥核验（未绑密钥）';
                            hintColor = widget.theme.dangerColor;
                          } else if (displayState ==
                                  _SafetyVerificationDisplayState
                                      .verifiedIdentityOnlyV1 &&
                              hasV2Seal) {
                            text =
                                '长按火漆章 0.8s 升级为身份与空间密钥（v${activeSeal.keyVersion}）核验';
                            hintColor = widget.theme.warmGoldInk;
                          } else if (_resolvingSafetySeal && !hasV2Seal) {
                            text = '正在加载当前活跃空间密钥安全纹章…';
                            hintColor = widget.theme.textSecondary;
                          } else {
                            text = hasV2Seal
                                ? '长按火漆章 0.8s 核验身份与空间密钥（v${activeSeal.keyVersion}）'
                                : '长按火漆章 0.8s 留作双方身份公钥核验记录（未绑密钥）';
                            hintColor = widget.theme.textSecondary;
                          }
                          return Text(
                            text,
                            key: const Key('wax_seal_hold_hint'),
                            textAlign: TextAlign.center,
                            style: ThemeTypography.monoMetaStyle(
                              color: hintColor,
                              fontSize: 11.8,
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildLiveSyncProgressBanner(space),
        const SizedBox(height: 12),
        // 二级折叠「隐私与加密验证」：不阻断配对后立即可用，需要核对安全纹章或重新落印时随时展开
        Container(
          decoration: BoxDecoration(
            color: widget.theme.surfaceSecondary.withValues(alpha: 0.36),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: widget.theme.cardBorderColor, width: 0.6),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Semantics(
                button: true,
                toggled: _privacyVerifyExpanded,
                label: headerMeta.semantics,
                child: SpringPressable(
                  key: const Key('hub_privacy_verify_toggle'),
                  onTap: () {
                    unawaited(
                      HapticsService.instance.trigger(HapticCue.lightTap),
                    );
                    final nextExpanded = !_privacyVerifyExpanded;
                    setState(() => _privacyVerifyExpanded = nextExpanded);
                    if (nextExpanded) {
                      _refreshActiveSafetySealIfNeeded(
                        force: _validActiveSafetySeal == null,
                      );
                    }
                  },
                  borderRadius: 12,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          headerMeta.icon,
                          size: 16,
                          color: headerMeta.color,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '隐私与加密验证',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 13.4,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          flex: 0,
                          child: Text(
                            headerMeta.shortLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color:
                                  displayState ==
                                      _SafetyVerificationDisplayState.unverified
                                  ? widget.theme.textSecondary
                                  : headerMeta.color,
                              fontSize: 11.4,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                        Icon(
                          _privacyVerifyExpanded
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: widget.theme.textSecondary,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (reduceMotion)
                privacyVerifyBody
              else
                AnimatedSize(
                  duration: AppMotion.quickSwitch,
                  curve: AppMotion.switchCurve,
                  alignment: Alignment.topCenter,
                  child: privacyVerifyBody,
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
                  (event.lastAtMs > 0 &&
                      nowMs - event.lastAtMs <= sevenDaysMs)),
        )
        .toList(growable: false);
  }

  Widget _buildMembersDevicesCard(CoupleSpace space) {
    final members = space.members;
    final List<CoupleActivityEvent> recentPartnerDevices =
        _recentPartnerDeviceJoinedEvents();
    return OpticalSurfaceCard(
      key: const Key('members_devices_card'),
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double availW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : 320.0;
          final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
          final bool wrapHeader = availW < 330 || textScale >= 1.25;
          final bool useTwoColMembers = availW >= 520 && members.length == 2;

          final Widget headerTitle = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                '成员与多设备管理',
                maxLines: wrapHeader ? 2 : 1,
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

          final Widget addDeviceBtn = Semantics(
            button: true,
            enabled: !_isUiBusy,
            label: '添加第二台设备码',
            child: SpringPressable(
              key: const Key('open_add_device_sheet_btn'),
              onTap: _isUiBusy ? null : _openAddDeviceSheet,
              borderRadius: 999,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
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
                            '添加我的另一台设备',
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

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (wrapHeader && space.isPaired)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[headerTitle, addDeviceBtn],
                )
              else
                Row(
                  children: <Widget>[
                    Expanded(child: headerTitle),
                    if (space.isPaired) ...<Widget>[
                      const SizedBox(width: 8),
                      Flexible(flex: 0, child: addDeviceBtn),
                    ],
                  ],
                ),
              if (recentPartnerDevices.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  key: const Key('partner_recent_device_joined_banner'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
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
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: widget.theme.surfaceSecondary.withValues(
                      alpha: 0.42,
                    ),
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
                          '连线完成后，可将你的平板或备用机接入同一空间',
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
              if (useTwoColMembers)
                IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Expanded(
                        child: _buildMemberBlock(
                          members[0],
                          space,
                          availableWidth: math.max(
                            0.0,
                            (availW - 12.0) / 2.0 - 28.0,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _buildMemberBlock(
                          members[1],
                          space,
                          availableWidth: math.max(
                            0.0,
                            (availW - 12.0) / 2.0 - 28.0,
                          ),
                        ),
                      ),
                    ],
                  ),
                )
              else
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    for (var i = 0; i < members.length; i++) ...<Widget>[
                      _buildMemberBlock(
                        members[i],
                        space,
                        availableWidth: math.max(0.0, availW - 28.0),
                      ),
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
                                '伴侣席位 · 扫码连线后自动锁定（上限 2 位）',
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
          );
        },
      ),
    );
  }

  Widget _buildMemberBlock(
    CoupleMember member,
    CoupleSpace space, {
    required double availableWidth,
  }) {
    final isMe = member.role == CoupleMemberRole.me;
    final dotColor = isMe ? _selectedSwatch.color : widget.theme.accent;
    final rawName = member.displayName.trim();
    final headingName = isMe
        ? (rawName.isEmpty ? member.role.defaultLabel : rawName)
        : _resolvePartnerDisplayName(space);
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
            _buildDeviceRow(
              member.devices[i],
              isMyMember: isMe,
              availableWidth: math.max(0.0, availableWidth - 22.0),
            ),
            if (i < member.devices.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildDeviceRow(
    SyncDevice device, {
    required bool isMyMember,
    required double availableWidth,
  }) {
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
      child: Builder(
        builder: (rowCtx) {
          final double textScale = MediaQuery.textScalerOf(rowCtx).scale(1.0);
          final bool stackActionsBelow =
              canRevoke &&
              (availableWidth < 290.0 ||
                  (availableWidth < 360.0 && textScale >= 1.35));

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
            enabled: true,
            label: '打开体面解除绑定确认弹层',
            child: SpringPressable(
              key: const Key('open_graceful_unbind_btn'),
              onTap: _openGracefulUnbindSheet,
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
        borderSide: BorderSide(color: widget.theme.cardBorderColor, width: 0.6),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(color: widget.theme.cardBorderColor, width: 0.6),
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
      setState(() => _errorText = '请扫码或粘贴伴侣的配对回执码');
      return;
    }
    final parsed = PartnerPairingReceipt.tryParseQrOrJson(clean);
    if (parsed == null) {
      setState(() => _errorText = '格式未识别，请确认复制了完整的伴侣配对回执');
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
                hintText: '粘贴伴侣发来的完整加密回执…',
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
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.accent,
                    width: 1.0,
                  ),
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
                      '此码含本空间主密钥，仅限本人第二台设备（5 分钟有效、一次性作废），新增设备将实时同步显示给伴侣。隐私暗室永远仅存于本机物理隔离区，绝不跨设备同步。',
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
              children:
                  <DeviceFormFactor>[
                        DeviceFormFactor.tablet,
                        DeviceFormFactor.phone,
                        DeviceFormFactor.foldable,
                      ]
                      .map((factor) {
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
                      })
                      .toList(growable: false),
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
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: widget.theme.accent,
                    width: 1.0,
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
