import 'dart:math' as math;

import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 成员莫兰迪柔色调色板（与双人空间火漆配对微色点一致，零外部图）。
enum MemberMorandiColor {
  clay('clay', '陶土棕', Color(0xFFA97B6C)),
  rose('rose', '干枯玫瑰', Color(0xFFB87C87)),
  sage('sage', '雾松青', Color(0xFF6B8575)),
  sea('sea', '海盐蓝', Color(0xFF6B8498)),
  amber('amber', '琥珀麦', Color(0xFFB89660));

  const MemberMorandiColor(this.id, this.label, this.color);

  final String id;
  final String label;
  final Color color;

  static MemberMorandiColor? tryById(String? raw) {
    final cleaned = raw?.trim().toLowerCase() ?? '';
    if (cleaned.isEmpty) return null;
    for (final value in MemberMorandiColor.values) {
      if (value.id == cleaned) return value;
    }
    return null;
  }

  /// 基于成员标签、偏好色或成员 ID 确定性派生柔和莫兰迪色；若与 [avoid] 撞色则自动顺延。
  static MemberMorandiColor resolveForMember(
    CoupleMember? member, {
    String? preferredSwatchId,
    MemberMorandiColor? avoid,
  }) {
    MemberMorandiColor picked =
        tryById(member?.avatarTag) ??
        tryById(preferredSwatchId) ??
        _hashMember(member);
    if (avoid != null && picked == avoid) {
      final int nextIndex = (picked.index + 1) % MemberMorandiColor.values.length;
      picked = MemberMorandiColor.values[nextIndex];
    }
    return picked;
  }

  static MemberMorandiColor _hashMember(CoupleMember? member) {
    if (member == null) return MemberMorandiColor.clay;
    final String seed = member.memberId.isNotEmpty
        ? member.memberId
        : member.displayName;
    if (seed.isEmpty) {
      return member.role == CoupleMemberRole.me
          ? MemberMorandiColor.clay
          : MemberMorandiColor.sea;
    }
    var hash = 0;
    for (final unit in seed.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return MemberMorandiColor.values[hash % MemberMorandiColor.values.length];
  }
}

/// 双人灵动弹性胶囊在不同端态下的落位与展开形态。
enum CouplePresencePresentationMode {
  /// 手机竖屏与平板竖屏：位于首页刊头下方居中顺排，点击原地临界阻尼弹簧向下展开。
  inlineExpand,

  /// 手机横屏 / 矮视口：收起态紧凑单行胶囊（限宽 420dp 居中），点击通过 OverlayPortal
  /// 向下浮出限宽 420dp、限高 220dp（内部可滚）的状态卡，绝不挤压下方相册墙。
  compactOverlayBelow,

  /// 平板横屏：嵌入 40dp 轻顶栏右侧槽位（收起态严格 <= 32dp），点击通过 OverlayPortal
  /// 在右上角优雅向下浮出 maxWidth 360dp 的双人状态卡，点击外部透明屏障自动收拢。
  headerSlotPopover,
}

/// 双人灵动胶囊可控折叠控制器：
/// - 供外层 `PopScope` 监听展开态并在系统返回键按下时优先收起双人状态浮卡；
/// - 处于 build / 布局阶段的状态同步会自动延后至帧末通知，杜绝 build 期 `setState`。
class CouplePresencePillController extends ChangeNotifier {
  bool _isExpanded = false;
  bool _disposed = false;
  VoidCallback? _collapseCallback;

  bool get isExpanded => _isExpanded;

  /// 请求收起当前展开的双人状态卡片。
  void collapse() {
    _collapseCallback?.call();
  }

  void _attach(VoidCallback onCollapse, {required bool expanded}) {
    _collapseCallback = onCollapse;
    _setExpanded(expanded);
  }

  void _detach(VoidCallback onCollapse) {
    if (!identical(_collapseCallback, onCollapse)) return;
    _collapseCallback = null;
    _setExpanded(false);
  }

  void _setExpanded(bool value) {
    if (_disposed || _isExpanded == value) return;
    _isExpanded = value;
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.transientCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && _isExpanded == value) {
          notifyListeners();
        }
      });
    } else {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _collapseCallback = null;
    super.dispose();
  }
}

/// 将无界弹簧动画安全钳制为 `[0.0, 1.0]` 透明度供 `FadeTransition` 直接消费。
class _ClampedOpacityAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ClampedOpacityAnimation(this.parent, {this.start = 0.0});

  @override
  final Animation<double> parent;
  final double start;

  @override
  double get value {
    final double raw = parent.value;
    if (start <= 0.0) {
      return raw.clamp(0.0, 1.0);
    }
    return ((raw - start) / (1.0 - start)).clamp(0.0, 1.0);
  }
}

/// V11.3 双人灵动弹性在线与动态胶囊：
/// - 单人未配对态严格返回 `SizedBox.shrink()`（0px 零侵入）；
/// - 100% 绑定 `CoupleSpaceStore` 真实成员、设备、在线态、同屏共看、最新动态与同步通道；
/// - 亮色主题呈高定「暖炭深墨悬浮岛」，暗色主题呈抬升一层微亮暖/冷灰浮岛，零实时高斯模糊滤镜；
/// - 完整覆盖手机竖屏、手机横屏、平板竖屏、平板横屏 4 种响应式落位。
class CouplePresenceBouncyPill extends StatefulWidget {
  const CouplePresenceBouncyPill({
    super.key,
    required this.theme,
    required this.coupleSpaceStore,
    this.mode = CouplePresencePresentationMode.inlineExpand,
    this.controller,
    this.albumTitleResolver,
    this.onCoViewTap,
    this.onOpenActivityFeed,
    this.onOpenCoupleSpace,
  });

  final AdaptivePhotoTheme theme;
  final CoupleSpaceStore? coupleSpaceStore;
  final CouplePresencePresentationMode mode;

  /// 可选外部折叠控制器（供首页 `PopScope` 监听与收起浮卡）。
  final CouplePresencePillController? controller;

  /// 将 `CoViewState.activeAlbumId` 真实解析为本地相册标题。
  final String? Function(String albumId)? albumTitleResolver;

  /// 点击「同屏共看」或同屏邀请「加入同屏」回调。
  final VoidCallback? onCoViewTap;

  /// 点击「查看同框动态」回调。
  final VoidCallback? onOpenActivityFeed;

  /// 点击「进入双人空间」回调。
  final VoidCallback? onOpenCoupleSpace;

  @override
  State<CouplePresenceBouncyPill> createState() =>
      _CouplePresenceBouncyPillState();
}

class _CouplePresenceBouncyPillState extends State<CouplePresenceBouncyPill>
    with TickerProviderStateMixin {
  // 临界阻尼弹簧（2 * sqrt(360) ≈ 37.95），顺滑干脆且消除 .clamp(0, 1) 尾段过冲空转。
  static const SpringDescription _expandSpring = SpringDescription(
    mass: 1.0,
    stiffness: 360.0,
    damping: 38.0,
  );

  final GlobalKey _triggerKey = GlobalKey(
    debugLabel: 'couple_presence_pill_trigger',
  );
  final LayerLink _layerLink = LayerLink();
  final OverlayPortalController _overlayCtrl = OverlayPortalController();
  late final AnimationController _expandCtrl;
  late final AnimationController _pulseCtrl;
  late final Animation<double> _inlineFadeAnim;
  late final Animation<double> _popoverFadeAnim;

  bool _expanded = false;
  bool _lastPartnerOnline = false;

  bool get _usesOverlay =>
      widget.mode != CouplePresencePresentationMode.inlineExpand;

  @override
  void initState() {
    super.initState();
    _expandCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
      value: 0.0,
    );
    _inlineFadeAnim = _ClampedOpacityAnimation(_expandCtrl, start: 0.12);
    _popoverFadeAnim = _ClampedOpacityAnimation(_expandCtrl, start: 0.0);
    widget.controller?._attach(_collapse, expanded: _expanded);
    widget.coupleSpaceStore?.addListener(_onStoreChanged);
    _lastPartnerOnline = _computePartnerOnline(widget.coupleSpaceStore);
  }

  @override
  void didUpdateWidget(covariant CouplePresenceBouncyPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller?._detach(_collapse);
      widget.controller?._attach(_collapse, expanded: _expanded);
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore?.removeListener(_onStoreChanged);
      widget.coupleSpaceStore?.addListener(_onStoreChanged);
      _lastPartnerOnline = _computePartnerOnline(widget.coupleSpaceStore);
    }
    final bool isPaired = widget.coupleSpaceStore?.isPaired == true;
    if (!isPaired || oldWidget.mode != widget.mode) {
      _collapseImmediate(deferOverlayHide: true);
    }
  }

  @override
  void dispose() {
    widget.controller?._detach(_collapse);
    widget.coupleSpaceStore?.removeListener(_onStoreChanged);
    _expandCtrl.dispose();
    _pulseCtrl.dispose();
    super.dispose();
  }

  bool _computePartnerOnline(CoupleSpaceStore? store) {
    if (store == null || !store.isPaired) return false;
    return store.hasLiveConnectedPeer ||
        store.space.partner?.hasAnyOnlineDevice == true;
  }

  void _onStoreChanged() {
    if (!mounted) return;
    final store = widget.coupleSpaceStore;
    if (store == null || !store.isPaired) {
      if (_expanded || _overlayCtrl.isShowing) {
        _collapseImmediate(deferOverlayHide: true);
      }
      _lastPartnerOnline = false;
      return;
    }
    final bool onlineNow = _computePartnerOnline(store);
    if (onlineNow && !_lastPartnerOnline && !AppMotion.reduceMotionOf(context)) {
      _pulseCtrl.forward(from: 0.0);
    }
    _lastPartnerOnline = onlineNow;
  }

  void _toggleExpanded() {
    V3HapticsBridge.trigger('light_tap');
    if (_expanded) {
      _collapse();
    } else {
      _expand();
    }
  }

  void _expand() {
    if (_expanded) return;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() => _expanded = true);
    widget.controller?._setExpanded(true);
    if (_usesOverlay && !_overlayCtrl.isShowing) {
      _overlayCtrl.show();
    }
    if (reduceMotion) {
      _expandCtrl.stop();
      _expandCtrl.value = 1.0;
    } else {
      final double current = _expandCtrl.value.clamp(0.0, 1.0);
      final double velocity = _expandCtrl.velocity.clamp(-4.0, 4.0);
      _expandCtrl.animateWith(
        SpringSimulation(_expandSpring, current, 1.0, velocity),
      );
    }
  }

  void _collapse() {
    if (!_expanded && !_overlayCtrl.isShowing) return;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    if (mounted) {
      setState(() => _expanded = false);
    } else {
      _expanded = false;
    }
    widget.controller?._setExpanded(false);
    if (reduceMotion) {
      _expandCtrl.stop();
      _expandCtrl.value = 0.0;
      _hideOverlaySafely();
      return;
    }
    _expandCtrl
        .animateTo(
          0.0,
          duration: const Duration(milliseconds: 190),
          curve: Curves.easeOutCubic,
        )
        .whenComplete(() {
          if (!mounted) return;
          if (!_expanded && _overlayCtrl.isShowing) {
            _hideOverlaySafely();
          }
        });
  }

  void _collapseImmediate({bool deferOverlayHide = false}) {
    _expanded = false;
    _expandCtrl.stop();
    _expandCtrl.value = 0.0;
    widget.controller?._setExpanded(false);
    if (_overlayCtrl.isShowing) {
      if (deferOverlayHide) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_expanded && _overlayCtrl.isShowing) {
            _overlayCtrl.hide();
          }
        });
      } else {
        _hideOverlaySafely();
      }
    }
  }

  void _hideOverlaySafely() {
    if (!_overlayCtrl.isShowing) return;
    final SchedulerPhase phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.transientCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_expanded && _overlayCtrl.isShowing) {
          _overlayCtrl.hide();
        }
      });
    } else {
      _overlayCtrl.hide();
    }
  }

  void _runActionAndCollapse(VoidCallback? action) {
    _collapse();
    action?.call();
  }

  @override
  Widget build(BuildContext context) {
    final CoupleSpaceStore? store = widget.coupleSpaceStore;
    if (store == null) {
      return const SizedBox.shrink();
    }
    return AnimatedBuilder(
      animation: store,
      builder: (context, _) {
        if (!store.isPaired) {
          return const SizedBox.shrink();
        }
        final _PresenceSnapshot snap = _buildSnapshot(store);
        final _IslandPalette palette = _IslandPalette.fromTheme(widget.theme);
        final AppWindowSpec windowSpec = AppWindowSpec.of(context);

        return switch (widget.mode) {
          CouplePresencePresentationMode.inlineExpand => _buildInlinePill(
            context: context,
            snap: snap,
            palette: palette,
            windowSpec: windowSpec,
          ),
          CouplePresencePresentationMode.compactOverlayBelow =>
            _buildCompactOverlayTrigger(
              context: context,
              snap: snap,
              palette: palette,
            ),
          CouplePresencePresentationMode.headerSlotPopover =>
            _buildHeaderSlotTrigger(
              context: context,
              snap: snap,
              palette: palette,
            ),
        };
      },
    );
  }

  _PresenceSnapshot _buildSnapshot(CoupleSpaceStore store) {
    final CoupleSpace space = store.space;
    final CoupleMember? me = space.me;
    final CoupleMember? partner = space.partner;

    final String myName = _cleanName(me?.displayName, fallback: '我');
    final String partnerName = _resolvePartnerName(partner, myName: myName);

    final String? savedMySwatch =
        store.savedTransportMeta['myMorandiSwatchId'] as String?;
    final MemberMorandiColor myColor = MemberMorandiColor.resolveForMember(
      me,
      preferredSwatchId: savedMySwatch,
    );
    final MemberMorandiColor partnerColor = MemberMorandiColor.resolveForMember(
      partner,
      avoid: myColor,
    );

    final bool partnerOnline = _computePartnerOnline(store);

    final CoViewState? coView = store.coViewState;
    final bool hasActiveCoView =
        coView != null && coView.activePhotoId.isNotEmpty;
    final bool hasPartnerCoViewInvite =
        hasActiveCoView && coView.leaderDeviceId != store.myDeviceId;

    String? coViewAlbumTitle;
    if (hasActiveCoView && coView.activeAlbumId.isNotEmpty) {
      final resolved = widget.albumTitleResolver?.call(coView.activeAlbumId);
      if (resolved != null && resolved.trim().isNotEmpty) {
        coViewAlbumTitle = resolved.trim();
      } else {
        final metaTitle = space.albumMetas[coView.activeAlbumId]?.title.trim();
        if (metaTitle != null && metaTitle.isNotEmpty) {
          coViewAlbumTitle = metaTitle;
        }
      }
    }

    final List<CoupleActivityEvent> activities = store.aggregatedActivities;
    CoupleActivityEvent? latestActivity;
    for (final event in activities) {
      if (partner != null && event.actorMemberId == partner.memberId) {
        latestActivity = event;
        break;
      }
    }
    latestActivity ??= activities.isNotEmpty ? activities.first : null;

    final int pendingOps = store.pendingOfflineOpCount;
    final int unreadActivities = store.unreadActivityCount;
    final CoupleSyncStatus syncStatus = store.syncStatus;

    final String headline;
    if (hasPartnerCoViewInvite) {
      headline = coViewAlbumTitle != null
          ? '$partnerName 邀请你同屏翻看《$coViewAlbumTitle》'
          : '$partnerName 邀请你一起翻相册';
    } else if (latestActivity != null) {
      final String actorName =
          partner != null && latestActivity.actorMemberId == partner.memberId
          ? partnerName
          : myName;
      final String body = latestActivity.summaryText.trim().isNotEmpty
          ? latestActivity.summaryText.trim()
          : latestActivity.kind.label;
      headline = '$actorName $body';
    } else if (partnerOnline) {
      headline = '$partnerName 正在线 · 双人空间已连线';
    } else {
      headline = '$partnerName · 双人共管空间';
    }

    final String subline;
    if (pendingOps > 0) {
      subline = partnerOnline
          ? '已连线 · 正在同步 $pendingOps 项'
          : '待同步 $pendingOps 项 · 连同 Wi-Fi 自动传';
    } else if (partnerOnline) {
      subline = '已连线 · 自动加密同步';
    } else if (syncStatus == CoupleSyncStatus.webdavSyncing) {
      subline = '网盘同步 · 端到端加密';
    } else if (syncStatus == CoupleSyncStatus.cloudRealtime) {
      subline = '云端同步 · 端到端加密';
    } else {
      subline = '等待同 Wi-Fi 自动连线';
    }

    final SyncDevice? partnerDevice = _pickPrimaryDevice(
      partner?.devices ?? const <SyncDevice>[],
      preferCurrent: false,
    );
    final SyncDevice? myDevice =
        me?.findDevice(store.myDeviceId) ??
        _pickPrimaryDevice(
          me?.devices ?? const <SyncDevice>[],
          preferCurrent: true,
        );

    final String partnerDeviceTitle =
        (partnerDevice?.deviceName.trim().isNotEmpty == true)
        ? partnerDevice!.deviceName.trim()
        : '$partnerName的${(partnerDevice?.formFactor ?? DeviceFormFactor.phone).label}';
    final DeviceFormFactor partnerFormFactor =
        partnerDevice?.formFactor ?? DeviceFormFactor.phone;

    final String partnerDeviceStatus;
    if (hasPartnerCoViewInvite && coViewAlbumTitle != null) {
      partnerDeviceStatus = partnerOnline
          ? '在线 · 正在翻看《$coViewAlbumTitle》'
          : '正在翻看《$coViewAlbumTitle》';
    } else if (hasPartnerCoViewInvite) {
      partnerDeviceStatus = partnerOnline
          ? '在线 · 邀请你加入同屏共看'
          : '邀请你加入同屏共看';
    } else if (partnerOnline) {
      partnerDeviceStatus = '已连线 · 实时加密同步';
    } else {
      partnerDeviceStatus = '待机中 · 同 Wi-Fi 自动连线';
    }

    final String myDeviceTitle =
        (myDevice?.deviceName.trim().isNotEmpty == true)
        ? myDevice!.deviceName.trim()
        : '我的${(myDevice?.formFactor ?? DeviceFormFactor.phone).label}';
    final DeviceFormFactor myFormFactor =
        myDevice?.formFactor ?? DeviceFormFactor.phone;

    final String myDeviceStatus;
    if (pendingOps > 0) {
      myDeviceStatus = '待同步 $pendingOps 项 · 连线后自动补发';
    } else if (partnerOnline) {
      myDeviceStatus = '已同步 · 已加密连接';
    } else {
      myDeviceStatus = '本机待机 · ${space.bandwidthPolicy.label}';
    }

    final String headerChipText;
    if (hasPartnerCoViewInvite) {
      headerChipText = '$partnerName · 邀你同屏';
    } else if (partnerOnline) {
      headerChipText = '$partnerName 在线';
    } else if (pendingOps > 0) {
      headerChipText = '待同步 $pendingOps';
    } else {
      headerChipText = '$partnerName · 待连线';
    }

    return _PresenceSnapshot(
      myInitial: _firstGlyph(myName, fallback: '我'),
      partnerInitial: partnerName == 'Ta'
          ? 'Ta'
          : _firstGlyph(partnerName, fallback: 'Ta'),
      myColor: myColor.color,
      partnerColor: partnerColor.color,
      partnerName: partnerName,
      partnerOnline: partnerOnline,
      hasActiveCoView: hasActiveCoView,
      hasPartnerCoViewInvite: hasPartnerCoViewInvite,
      headline: headline,
      subline: subline,
      headerChipText: headerChipText,
      partnerDeviceTitle: partnerDeviceTitle,
      partnerDeviceFormFactor: partnerFormFactor,
      partnerDeviceStatus: partnerDeviceStatus,
      myDeviceTitle: myDeviceTitle,
      myDeviceFormFactor: myFormFactor,
      myDeviceStatus: myDeviceStatus,
      unreadActivities: unreadActivities,
      pendingOps: pendingOps,
    );
  }

  static String _cleanName(String? raw, {required String fallback}) {
    final trimmed = raw?.trim() ?? '';
    return trimmed.isEmpty ? fallback : trimmed;
  }

  static String _resolvePartnerName(
    CoupleMember? partner, {
    required String myName,
  }) {
    final String raw = partner?.displayName.trim() ?? '';
    if (raw.isEmpty || (raw == '我' && myName == '我')) {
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

  static String _firstGlyph(String name, {required String fallback}) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return fallback;
    return trimmed.characters.first;
  }

  static SyncDevice? _pickPrimaryDevice(
    List<SyncDevice> devices, {
    required bool preferCurrent,
  }) {
    if (devices.isEmpty) return null;
    if (preferCurrent) {
      for (final d in devices) {
        if (d.isCurrentDevice) return d;
      }
    }
    for (final d in devices) {
      if (d.isOnline) return d;
    }
    SyncDevice latest = devices.first;
    for (final d in devices.skip(1)) {
      if (d.lastSeenAtMs > latest.lastSeenAtMs) {
        latest = d;
      }
    }
    return latest;
  }

  /// 手机竖屏 / 平板竖屏：原地弹簧展开悬浮岛。
  Widget _buildInlinePill({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required AppWindowSpec windowSpec,
  }) {
    final double hPad = windowSpec.isTabletDevice
        ? windowSpec.horizontalPadding
        : 20.0;
    final double radius = widget.theme.pack.dockRadius.clamp(22.0, 26.0);

    Widget island = _wrapIslandSurface(
      radius: radius,
      palette: palette,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildFullHeaderRow(
            snap: snap,
            palette: palette,
            compactHeader: false,
          ),
          AnimatedBuilder(
            animation: _expandCtrl,
            builder: (context, child) {
              final double factor = _expandCtrl.value.clamp(0.0, 1.0);
              if (factor <= 0.001 && !_expanded) {
                return const SizedBox.shrink();
              }
              return ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: factor,
                  child: child,
                ),
              );
            },
            child: FadeTransition(
              opacity: _inlineFadeAnim,
              child: RepaintBoundary(
                child: KeyedSubtree(
                  key: const Key('couple_presence_expanded_card'),
                  child: _buildExpandedBody(
                    snap: snap,
                    palette: palette,
                    compact: false,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    if (snap.hasPartnerCoViewInvite) {
      island = KeyedSubtree(
        key: const Key('home_co_view_invite_banner'),
        child: island,
      );
    }

    final Widget bounded = windowSpec.isTabletDevice
        ? Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 380.0),
              child: island,
            ),
          )
        : island;

    return Padding(
      key: const Key('couple_presence_bouncy_pill'),
      padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 6),
      child: RepaintBoundary(child: bounded),
    );
  }

  /// 手机横屏 / 矮视口：收起态超紧凑单行居中胶囊，点击通过 OverlayPortal 向下浮出限宽 420dp、限高 220dp 状态卡。
  Widget _buildCompactOverlayTrigger({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
  }) {
    final Size screenSize = MediaQuery.sizeOf(context);
    final double maxTriggerWidth = math.min(420.0, screenSize.width - 40.0);
    final double radius = 20.0;

    Widget triggerBody = _wrapIslandSurface(
      radius: radius,
      palette: palette,
      compactShadow: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: _buildCompactSingleLineHeader(
          snap: snap,
          palette: palette,
          height: 36.0,
        ),
      ),
    );

    if (snap.hasPartnerCoViewInvite) {
      triggerBody = KeyedSubtree(
        key: const Key('home_co_view_invite_banner'),
        child: triggerBody,
      );
    }

    return Padding(
      key: const Key('couple_presence_bouncy_pill'),
      padding: const EdgeInsets.fromLTRB(20, 1, 20, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxTriggerWidth),
          child: OverlayPortal(
            controller: _overlayCtrl,
            overlayChildBuilder: (overlayCtx) => _buildOverlayPopover(
              context: overlayCtx,
              snap: snap,
              palette: palette,
              targetAnchor: Alignment.bottomCenter,
              followerAnchor: Alignment.topCenter,
              maxWidth: math.min(420.0, screenSize.width - 32.0),
              maxHeight: math.min(220.0, math.max(140.0, screenSize.height - 92.0)),
              compactBody: true,
            ),
            child: CompositedTransformTarget(
              link: _layerLink,
              child: RepaintBoundary(
                key: _triggerKey,
                child: triggerBody,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 平板横屏：嵌入 40dp 轻顶栏右侧槽位（视觉胶囊严格 <= 30dp，外包 40dp 透明触摸热区且不拉高顶栏），
  /// 点击在右上角向下浮出 maxWidth 360dp 状态卡。
  Widget _buildHeaderSlotTrigger({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
  }) {
    final Size screenSize = MediaQuery.sizeOf(context);
    Widget triggerBody = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: 40.0,
        maxHeight: 40.0,
        maxWidth: 220.0,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Positioned(
            left: 0,
            right: 0,
            top: 5.0,
            bottom: 5.0,
            child: IgnorePointer(
              child: KeyedSubtree(
                key: const Key('couple_presence_bouncy_pill'),
                child: _wrapIslandSurface(
                  radius: 999.0,
                  palette: palette,
                  compactShadow: true,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8.0),
            child: _buildHeaderChipContent(snap: snap, palette: palette),
          ),
        ],
      ),
    );

    if (snap.hasPartnerCoViewInvite) {
      triggerBody = KeyedSubtree(
        key: const Key('home_co_view_invite_banner'),
        child: triggerBody,
      );
    }

    return OverlayPortal(
      controller: _overlayCtrl,
      overlayChildBuilder: (overlayCtx) => _buildOverlayPopover(
        context: overlayCtx,
        snap: snap,
        palette: palette,
        targetAnchor: Alignment.bottomRight,
        followerAnchor: Alignment.topRight,
        maxWidth: math.min(360.0, screenSize.width - 32.0),
        maxHeight: math.min(340.0, math.max(180.0, screenSize.height - 96.0)),
        compactBody: false,
        verticalOffset: 3.0,
      ),
      child: CompositedTransformTarget(
        link: _layerLink,
        child: RepaintBoundary(
          key: _triggerKey,
          child: triggerBody,
        ),
      ),
    );
  }

  Widget _buildOverlayPopover({
    required BuildContext context,
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required Alignment targetAnchor,
    required Alignment followerAnchor,
    required double maxWidth,
    required double maxHeight,
    required bool compactBody,
    double verticalOffset = 8.0,
  }) {
    if (!_expanded && _expandCtrl.value <= 0.001) {
      return const SizedBox.shrink();
    }
    final double radius = widget.theme.pack.dockRadius.clamp(22.0, 26.0);
    final Alignment scaleAlignment = targetAnchor == Alignment.bottomRight
        ? Alignment.topRight
        : Alignment.topCenter;
    final Size screenSize = MediaQuery.sizeOf(context);
    final AppWindowSpec spec = AppWindowSpec.of(context);
    final double minSafeLeft =
        (spec.useLeftNavRail &&
            widget.mode == CouplePresencePresentationMode.headerSlotPopover)
        ? 92.0
        : 16.0;
    final double maxSafeRight = screenSize.width - 16.0;
    final double clampedMaxWidth = math.max(
      220.0,
      math.min(maxWidth, maxSafeRight - minSafeLeft),
    );
    double horizontalShift = 0.0;
    final RenderObject? triggerObj = _triggerKey.currentContext
        ?.findRenderObject();
    if (triggerObj is RenderBox && triggerObj.hasSize && triggerObj.attached) {
      final Offset triggerOrigin = triggerObj.localToGlobal(Offset.zero);
      final double triggerLeft = triggerOrigin.dx;
      final double triggerRight = triggerOrigin.dx + triggerObj.size.width;
      final double triggerCenter = triggerOrigin.dx + triggerObj.size.width / 2;
      final double expectedLeft = targetAnchor == Alignment.bottomRight
          ? triggerRight - clampedMaxWidth
          : triggerCenter - clampedMaxWidth / 2;
      final double expectedRight = expectedLeft + clampedMaxWidth;
      if (expectedLeft < minSafeLeft) {
        horizontalShift = minSafeLeft - expectedLeft;
      } else if (expectedRight > maxSafeRight) {
        horizontalShift = maxSafeRight - expectedRight;
      }
      // 二次钳制，确保右偏校正不会反向压出右边界或左边界
      final double shiftedRight = expectedRight + horizontalShift;
      if (shiftedRight > maxSafeRight) {
        horizontalShift -= (shiftedRight - maxSafeRight);
      }
      final double shiftedLeft = expectedLeft + horizontalShift;
      if (shiftedLeft < minSafeLeft && triggerLeft >= minSafeLeft) {
        horizontalShift += (minSafeLeft - shiftedLeft);
      }
    }

    return Stack(
      children: <Widget>[
        Positioned.fill(
          child: GestureDetector(
            key: const Key('presence_pill_overlay_barrier'),
            behavior: HitTestBehavior.translucent,
            onTap: _collapse,
            child: const SizedBox.expand(),
          ),
        ),
        CompositedTransformFollower(
          link: _layerLink,
          showWhenUnlinked: false,
          targetAnchor: targetAnchor,
          followerAnchor: followerAnchor,
          offset: Offset(horizontalShift, verticalOffset),
          child: Material(
            type: MaterialType.transparency,
            child: FadeTransition(
              opacity: _popoverFadeAnim,
              child: AnimatedBuilder(
                animation: _expandCtrl,
                builder: (context, child) {
                  final double t = _expandCtrl.value.clamp(0.0, 1.0);
                  final double scale = 0.92 + 0.08 * t;
                  final double dy = (1.0 - t) * -8.0;
                  final Matrix4 matrix = Matrix4.translationValues(0.0, dy, 0.0)
                    ..multiply(Matrix4.diagonal3Values(scale, scale, 1.0));
                  return Transform(
                    alignment: scaleAlignment,
                    transform: matrix,
                    child: child,
                  );
                },
                child: RepaintBoundary(
                  child: ConstrainedBox(
                    key: const Key('couple_presence_expanded_card'),
                    constraints: BoxConstraints(
                      maxWidth: clampedMaxWidth,
                      maxHeight: maxHeight,
                    ),
                    child: _wrapIslandSurface(
                      radius: radius,
                      palette: palette,
                      child: SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _buildFullHeaderRow(
                              snap: snap,
                              palette: palette,
                              compactHeader: compactBody,
                              isInsidePopover: true,
                            ),
                            _buildExpandedBody(
                              snap: snap,
                              palette: palette,
                              compact: compactBody,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _wrapIslandSurface({
    required double radius,
    required _IslandPalette palette,
    required Widget child,
    bool compactShadow = false,
  }) {
    final pack = widget.theme.pack;
    final List<BoxShadow> shadows = pack.shadowStrength <= 0.01
        ? const <BoxShadow>[]
        : widget.theme.opticalCardShadows(
            compact: compactShadow,
            elevation: compactShadow ? 0.85 : 1.15,
          );
    return OpticalRimOverlay(
      theme: widget.theme,
      borderRadius: radius,
      inset: 0.7,
      strokeWidth: 0.65,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          color: palette.background,
          border: Border.all(
            color: palette.borderColor,
            width: 0.7,
          ),
          boxShadow: shadows,
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius),
          child: child,
        ),
      ),
    );
  }

  Widget _buildHeaderChipContent({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        Flexible(
          child: Semantics(
            button: true,
            label: '双人在线状态，${snap.headerChipText}，轻点展开详情',
            child: GestureDetector(
              key: const Key('presence_pill_toggle_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: _toggleExpanded,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40.0),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    _buildDualAvatarBadge(
                      snap: snap,
                      palette: palette,
                      avatarSize: 20.0,
                      overlap: 6.0,
                      dotSize: 6.5,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        snap.headerChipText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: palette.primaryText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 3),
                    _buildChevronIcon(palette: palette, size: 15.0),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (snap.hasPartnerCoViewInvite && widget.onCoViewTap != null) ...<Widget>[
          const SizedBox(width: 6),
          _buildInlineJoinCoViewPill(
            palette: palette,
            compact: true,
            minHitHeight: 40.0,
          ),
        ],
      ],
    );
  }

  Widget _buildCompactSingleLineHeader({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required double height,
  }) {
    return SizedBox(
      height: height,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              label: '${snap.headline}，轻点展开双人动态',
              child: GestureDetector(
                key: const Key('presence_pill_toggle_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: _toggleExpanded,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: height),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      _buildDualAvatarBadge(
                        snap: snap,
                        palette: palette,
                        avatarSize: 22.0,
                        overlap: 7.0,
                        dotSize: 7.0,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '${snap.headline} · ${snap.subline}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            fontSize: 12.0,
                            fontWeight: FontWeight.w500,
                            color: palette.primaryText,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      _buildChevronIcon(palette: palette, size: 16.0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (snap.hasPartnerCoViewInvite && widget.onCoViewTap != null) ...<Widget>[
            const SizedBox(width: 8),
            _buildInlineJoinCoViewPill(
              palette: palette,
              compact: true,
              minHitHeight: height,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFullHeaderRow({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required bool compactHeader,
    bool isInsidePopover = false,
  }) {
    final bool expandedVisual = isInsidePopover || _expanded;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        compactHeader ? 12 : 14,
        compactHeader ? 7 : 9,
        compactHeader ? 8 : 10,
        compactHeader ? 7 : 9,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            child: Semantics(
              button: true,
              expanded: expandedVisual,
              label: '${snap.headline}，${snap.subline}',
              child: GestureDetector(
                key: isInsidePopover ? null : const Key('presence_pill_toggle_btn'),
                behavior: HitTestBehavior.opaque,
                onTap: isInsidePopover ? _collapse : _toggleExpanded,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2.0),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      _buildDualAvatarBadge(
                        snap: snap,
                        palette: palette,
                        avatarSize: compactHeader ? 26.0 : 30.0,
                        overlap: compactHeader ? 8.0 : 9.0,
                        dotSize: compactHeader ? 7.5 : 8.5,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              snap.headline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.bodyStyle(
                                fontSize: compactHeader ? 13.0 : 13.8,
                                height: 1.25,
                                fontWeight: FontWeight.w600,
                                color: palette.primaryText,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              snap.subline,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                fontSize: compactHeader ? 11.0 : 11.5,
                                height: 1.25,
                                color: palette.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (!expandedVisual &&
              snap.hasPartnerCoViewInvite &&
              widget.onCoViewTap != null) ...<Widget>[
            const SizedBox(width: 6),
            _buildInlineJoinCoViewPill(
              palette: palette,
              compact: false,
              minHitHeight: 38.0,
            ),
          ],
          const SizedBox(width: 2),
          Semantics(
            button: true,
            label: expandedVisual ? '收起双人动态卡片' : '展开双人动态卡片',
            child: GestureDetector(
              key: const Key('presence_pill_collapse_btn'),
              behavior: HitTestBehavior.opaque,
              onTap: isInsidePopover ? _collapse : _toggleExpanded,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minWidth: 38.0,
                  minHeight: 38.0,
                ),
                child: Center(
                  widthFactor: 1.0,
                  heightFactor: 1.0,
                  child: _buildChevronIcon(
                    palette: palette,
                    size: 18.0,
                    forceExpanded: isInsidePopover,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineJoinCoViewPill({
    required _IslandPalette palette,
    required bool compact,
    double minHitHeight = 36.0,
  }) {
    return Semantics(
      button: true,
      label: '加入同屏',
      child: SpringPressable(
        key: const Key('home_co_view_invite_join_btn'),
        onTap: () => _runActionAndCollapse(widget.onCoViewTap),
        borderRadius: 999,
        rippleColor: widget.theme.accent,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: minHitHeight),
          child: Center(
            widthFactor: 1.0,
            heightFactor: 1.0,
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8.0 : 10.0,
                vertical: compact ? 3.0 : 5.0,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: palette.ctaBg,
              ),
              child: Text(
                '加入同屏',
                maxLines: 1,
                softWrap: false,
                style: ThemeTypography.metaStyle(
                  fontSize: compact ? 10.5 : 11.2,
                  fontWeight: FontWeight.w600,
                  color: palette.ctaFg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExpandedBody({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required bool compact,
  }) {
    final bool showCoViewBtn =
        (snap.partnerOnline || snap.hasActiveCoView) &&
        widget.onCoViewTap != null;
    final double hPad = compact ? 12.0 : 14.0;
    final double rowGap = compact ? 8.0 : 12.0;

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 0, hPad, compact ? 11 : 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(height: 0.65, color: palette.dividerColor),
          SizedBox(height: compact ? 9 : 12),
          _buildDeviceStatusRow(
            icon: _iconForFormFactor(snap.partnerDeviceFormFactor),
            title: snap.partnerDeviceTitle,
            status: snap.partnerDeviceStatus,
            onlineDotColor: snap.partnerOnline
                ? palette.onlineDotColor
                : palette.secondaryText.withValues(alpha: 0.45),
            showStatusDot: true,
            palette: palette,
            compact: compact,
            trailing: showCoViewBtn
                ? Semantics(
                    button: true,
                    label: '同屏共看',
                    child: SpringPressable(
                      key: const Key('presence_pill_coview_btn'),
                      onTap: () => _runActionAndCollapse(widget.onCoViewTap),
                      borderRadius: 999,
                      rippleColor: widget.theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 36.0),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: compact ? 11.0 : 13.0,
                              vertical: compact ? 6.0 : 7.5,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: palette.ctaBg,
                            ),
                            child: Text(
                              '同屏共看',
                              maxLines: 1,
                              softWrap: false,
                              style: ThemeTypography.metaStyle(
                                fontSize: compact ? 11.5 : 12.2,
                                fontWeight: FontWeight.w600,
                                color: palette.ctaFg,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
          ),
          SizedBox(height: rowGap),
          _buildDeviceStatusRow(
            icon: _iconForFormFactor(snap.myDeviceFormFactor),
            title: snap.myDeviceTitle,
            status: snap.myDeviceStatus,
            onlineDotColor: null,
            showStatusDot: false,
            palette: palette,
            compact: compact,
          ),
          SizedBox(height: compact ? 10 : 14),
          Row(
            children: <Widget>[
              Expanded(
                child: _buildFooterActionButton(
                  buttonKey: const Key('presence_pill_feed_btn'),
                  label: snap.unreadActivities > 0
                      ? '同框动态 (${snap.unreadActivities > 99 ? '99+' : snap.unreadActivities})'
                      : '查看同框动态',
                  palette: palette,
                  compact: compact,
                  onTap: () => _runActionAndCollapse(widget.onOpenActivityFeed),
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: _buildFooterActionButton(
                  buttonKey: const Key('presence_pill_space_btn'),
                  label: '进入双人空间',
                  palette: palette,
                  compact: compact,
                  onTap: () => _runActionAndCollapse(widget.onOpenCoupleSpace),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDeviceStatusRow({
    required IconData icon,
    required String title,
    required String status,
    required Color? onlineDotColor,
    required bool showStatusDot,
    required _IslandPalette palette,
    required bool compact,
    Widget? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        SizedBox(
          width: compact ? 26 : 30,
          child: Center(
            child: Icon(
              icon,
              size: compact ? 18 : 20,
              color: palette.secondaryText,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  fontSize: compact ? 12.8 : 13.6,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: palette.primaryText,
                ),
              ),
              const SizedBox(height: 2),
              Row(
                children: <Widget>[
                  if (showStatusDot && onlineDotColor != null) ...<Widget>[
                    Container(
                      width: 6.5,
                      height: 6.5,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: onlineDotColor,
                      ),
                    ),
                    const SizedBox(width: 5),
                  ],
                  Expanded(
                    child: Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        fontSize: compact ? 11.0 : 11.6,
                        height: 1.25,
                        color: palette.secondaryText,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (trailing != null) ...<Widget>[
          const SizedBox(width: 10),
          trailing,
        ],
      ],
    );
  }

  Widget _buildFooterActionButton({
    required Key buttonKey,
    required String label,
    required _IslandPalette palette,
    required bool compact,
    required VoidCallback onTap,
  }) {
    return Semantics(
      button: true,
      label: label,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: widget.theme.accent,
        child: Container(
          constraints: BoxConstraints(minHeight: compact ? 34.0 : 38.0),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: palette.secondaryButtonBg,
            border: Border.all(
              color: palette.secondaryButtonBorder,
              width: 0.7,
            ),
          ),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.metaStyle(
                fontSize: compact ? 11.8 : 12.6,
                fontWeight: FontWeight.w500,
                color: palette.primaryText,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDualAvatarBadge({
    required _PresenceSnapshot snap,
    required _IslandPalette palette,
    required double avatarSize,
    required double overlap,
    required double dotSize,
  }) {
    final double totalWidth = avatarSize * 2 - overlap;
    final double fontSize = (avatarSize * 0.44).clamp(9.0, 13.5);
    return SizedBox(
      width: totalWidth,
      height: avatarSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Positioned(
            left: 0,
            top: 0,
            child: _MonogramCircle(
              glyph: snap.myInitial,
              fillColor: snap.myColor,
              ringColor: palette.background,
              size: avatarSize,
              fontSize: fontSize,
            ),
          ),
          Positioned(
            left: avatarSize - overlap,
            top: 0,
            child: _MonogramCircle(
              glyph: snap.partnerInitial,
              fillColor: snap.partnerColor,
              ringColor: palette.background,
              size: avatarSize,
              fontSize: fontSize,
            ),
          ),
          Positioned(
            right: -1.0,
            bottom: -1.0,
            child: AnimatedBuilder(
              animation: _pulseCtrl,
              builder: (context, child) {
                final double p = _pulseCtrl.value;
                final double haloScale = snap.partnerOnline && p > 0 && p < 1
                    ? 1.0 + p * 0.9
                    : 1.0;
                final double haloAlpha = snap.partnerOnline && p > 0 && p < 1
                    ? (1.0 - p) * 0.45
                    : 0.0;
                return Stack(
                  alignment: Alignment.center,
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    if (haloAlpha > 0.01)
                      Transform.scale(
                        scale: haloScale,
                        child: Container(
                          width: dotSize,
                          height: dotSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: palette.onlineDotColor.withValues(
                              alpha: haloAlpha,
                            ),
                          ),
                        ),
                      ),
                    child!,
                  ],
                );
              },
              child: Container(
                width: dotSize,
                height: dotSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: snap.partnerOnline
                      ? palette.onlineDotColor
                      : palette.secondaryText.withValues(alpha: 0.50),
                  border: Border.all(
                    color: palette.background,
                    width: 1.5,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildChevronIcon({
    required _IslandPalette palette,
    required double size,
    bool forceExpanded = false,
  }) {
    if (forceExpanded) {
      return Icon(
        Icons.keyboard_arrow_up_rounded,
        size: size,
        color: palette.secondaryText,
      );
    }
    return AnimatedBuilder(
      animation: _expandCtrl,
      builder: (context, child) {
        final double turns = _expandCtrl.value.clamp(0.0, 1.0) * math.pi;
        return Transform.rotate(angle: turns, child: child);
      },
      child: Icon(
        Icons.keyboard_arrow_down_rounded,
        size: size,
        color: palette.secondaryText,
      ),
    );
  }

  static IconData _iconForFormFactor(DeviceFormFactor formFactor) =>
      switch (formFactor) {
        DeviceFormFactor.tablet => Icons.tablet_mac_rounded,
        DeviceFormFactor.phone => Icons.smartphone_rounded,
        DeviceFormFactor.foldable => Icons.devices_fold_rounded,
        DeviceFormFactor.desktop => Icons.laptop_mac_rounded,
        DeviceFormFactor.unknown => Icons.devices_other_rounded,
      };
}

class _MonogramCircle extends StatelessWidget {
  const _MonogramCircle({
    required this.glyph,
    required this.fillColor,
    required this.ringColor,
    required this.size,
    required this.fontSize,
  });

  final String glyph;
  final Color fillColor;
  final Color ringColor;
  final double size;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: fillColor,
        border: Border.all(color: ringColor, width: 1.4),
      ),
      child: Padding(
        padding: const EdgeInsets.all(1.5),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            glyph,
            maxLines: 1,
            softWrap: false,
            style: ThemeTypography.metaStyle(
              fontSize: fontSize,
              height: 1.0,
              fontWeight: FontWeight.w600,
              color: const Color(0xFFFFFCF8),
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class _IslandPalette {
  const _IslandPalette({
    required this.background,
    required this.primaryText,
    required this.secondaryText,
    required this.borderColor,
    required this.dividerColor,
    required this.ctaBg,
    required this.ctaFg,
    required this.secondaryButtonBg,
    required this.secondaryButtonBorder,
    required this.onlineDotColor,
  });

  final Color background;
  final Color primaryText;
  final Color secondaryText;
  final Color borderColor;
  final Color dividerColor;
  final Color ctaBg;
  final Color ctaFg;
  final Color secondaryButtonBg;
  final Color secondaryButtonBorder;
  final Color onlineDotColor;

  /// 6 套 `GalleryThemePack` 亮暗全适配：
  /// - 亮色主题：高定「暖炭深墨悬浮岛」（与 `mockup_9` 100% 同源高级感）；
  /// - 暗色主题：抬升一层微亮暖/冷灰浮岛（`glassFillElevated` + 柔描边，绝不糊黑）。
  factory _IslandPalette.fromTheme(AdaptivePhotoTheme theme) {
    if (theme.isLight) {
      final Color bg = theme.controlActiveBg;
      final Color fg = theme.controlActiveFg;
      return _IslandPalette(
        background: bg,
        primaryText: fg,
        secondaryText: fg.withValues(alpha: 0.66),
        borderColor: fg.withValues(alpha: 0.14),
        dividerColor: fg.withValues(alpha: 0.12),
        ctaBg: fg,
        ctaFg: bg,
        secondaryButtonBg: fg.withValues(alpha: 0.08),
        secondaryButtonBorder: fg.withValues(alpha: 0.18),
        // 暖炭深底上使用柔松青点亮在线态，温润清晰。
        onlineDotColor: const Color(0xFF7CA98A),
      );
    }
    return _IslandPalette(
      background: theme.glassFillElevated,
      primaryText: theme.textPrimary,
      secondaryText: theme.textSecondary,
      borderColor: theme.cardBorderColor,
      dividerColor: theme.dividerColor,
      ctaBg: theme.controlActiveBg,
      ctaFg: theme.controlActiveFg,
      secondaryButtonBg: theme.surfaceSecondary.withValues(alpha: 0.88),
      secondaryButtonBorder: theme.cardBorderColor,
      onlineDotColor: theme.successColor,
    );
  }
}

@immutable
class _PresenceSnapshot {
  const _PresenceSnapshot({
    required this.myInitial,
    required this.partnerInitial,
    required this.myColor,
    required this.partnerColor,
    required this.partnerName,
    required this.partnerOnline,
    required this.hasActiveCoView,
    required this.hasPartnerCoViewInvite,
    required this.headline,
    required this.subline,
    required this.headerChipText,
    required this.partnerDeviceTitle,
    required this.partnerDeviceFormFactor,
    required this.partnerDeviceStatus,
    required this.myDeviceTitle,
    required this.myDeviceFormFactor,
    required this.myDeviceStatus,
    required this.unreadActivities,
    required this.pendingOps,
  });

  final String myInitial;
  final String partnerInitial;
  final Color myColor;
  final Color partnerColor;
  final String partnerName;
  final bool partnerOnline;
  final bool hasActiveCoView;
  final bool hasPartnerCoViewInvite;
  final String headline;
  final String subline;
  final String headerChipText;
  final String partnerDeviceTitle;
  final DeviceFormFactor partnerDeviceFormFactor;
  final String partnerDeviceStatus;
  final String myDeviceTitle;
  final DeviceFormFactor myDeviceFormFactor;
  final String myDeviceStatus;
  final int unreadActivities;
  final int pendingOps;
}
