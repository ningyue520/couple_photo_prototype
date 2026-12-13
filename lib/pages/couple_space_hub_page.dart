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
import 'couple_hub/couple_hub_safety_accordion.dart';
import 'qr_scanner_page.dart';

part 'couple_hub/couple_hub_sheets.dart';

part 'couple_space_hub/couple_space_hub_part_01.dart';
part 'couple_space_hub/couple_space_hub_part_02.dart';
part 'couple_space_hub/couple_space_hub_part_03.dart';
part 'couple_space_hub/couple_space_hub_part_04.dart';
part 'couple_space_hub/couple_space_hub_part_05.dart';
part 'couple_space_hub/couple_space_hub_part_06.dart';
part 'couple_space_hub/couple_space_hub_part_07.dart';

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
          if (!widget.store.isOutboundSyncBlocked) {
            unawaited(
              widget.store.ensureLanListeningOrRescan().catchError(
                (Object _) => false,
              ),
            );
          }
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

  void _applyState(VoidCallback fn) => setState(fn);
}
