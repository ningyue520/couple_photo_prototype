part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart01 on _CoupleSpaceHubPageState {

  bool get _isUiBusy => _busy || _applyingReceipt || _openingJoinSource;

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

  _MorandiSwatch get _selectedSwatch => _CoupleSpaceHubPageState._morandiSwatches.firstWhere(
    (s) => s.id == _selectedSwatchId,
    orElse: () => _CoupleSpaceHubPageState._morandiSwatches.first,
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
        _CoupleSpaceHubPageState._morandiSwatches.any((s) => s.id == savedSwatch)) {
      _selectedSwatchId = savedSwatch;
    } else {
      _selectedSwatchId = _CoupleSpaceHubPageState._morandiSwatches.first.id;
    }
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
      _applyState(() => _activeInvite = updated);
    }
  }

  Future<void> _handleRefreshActiveInviteLanAddress() async {
    if (_refreshingInviteLan) return;
    final invite = _activeInvite ?? widget.store.activePendingInvite;
    if (invite == null || invite.isExpiredAt(_nowMs())) return;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _applyState(() => _refreshingInviteLan = true);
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
        _applyState(() => _activeInvite = updated);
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
      if (mounted) _applyState(() => _refreshingInviteLan = false);
    }
  }

  Future<void> _handleResetOrphanBindingLock() async {
    if (_resettingOrphanLock) return;
    _applyState(() => _resettingOrphanLock = true);
    try {
      final cleared = await widget.store.forceResetOrphanBindingLock();
      if (cleared) {
        _stopPairingLanTransport();
        _activeInvite = null;
        _activeSixDigitCode = '';
      }
      if (!mounted) return;
      _applyState(() {});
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
      if (mounted) _applyState(() => _resettingOrphanLock = false);
    }
  }

  Future<void> _handleConfirmUnverifiedUnbind() async {
    if (_confirmingUnverifiedUnbind) return;
    _applyState(() => _confirmingUnverifiedUnbind = true);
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
      if (mounted) _applyState(() => _confirmingUnverifiedUnbind = false);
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
          _CoupleSpaceHubPageState._cachedPairingLanEndpoints[_CoupleSpaceHubPageState._pairingEndpointCacheKey(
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
      _CoupleSpaceHubPageState._clearCachedPairingEndpoint(meta.spaceId, meta.challengeCode);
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
      _applyState(() => _activeInvite = updated);
    }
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
    _applyState(() => _connectingPeerId = peer.deviceId);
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
        _applyState(() => _connectingPeerId = null);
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
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _applyState(() => _syncingBackfill = true);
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
      if (mounted) _applyState(() => _syncingBackfill = false);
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
        _CoupleSpaceHubPageState._rememberCachedPairingEndpoint(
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
          _CoupleSpaceHubPageState._cachedPairingLanEndpoints[_CoupleSpaceHubPageState._pairingEndpointCacheKey(
            invite.spaceId,
            invite.challengeCode,
          )];
      final preferredPort = invite.lanPort >= 1024
          ? invite.lanPort
          : (cached != null && cached.port >= 1024 ? cached.port : 0);
      final String? pairingToken = _CoupleSpaceHubPageState._deriveLanPairingToken(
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
        _CoupleSpaceHubPageState._rememberCachedPairingEndpoint(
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
          _applyState(() {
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
          _applyState(() {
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
        _applyState(() {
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
              _applyState(() {});
            }
          }),
        );
        if (mounted) {
          _applyState(() {});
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
      _applyState(() {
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
    _applyState(() => _busy = true);
    // 先立即停止旧 LAN 临时监听与验签守卫，阻止取消在途收到旧 pair_ack 抢先完成配对。
    _stopPairingLanTransport();
    _observedLanTransport?.clearExpectedPairingAckGuard();
    _CoupleSpaceHubPageState._clearCachedPairingEndpoint(prevSpaceId, prevChallenge);
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      await widget.store.cancelPendingPairing();
      _countdownTimer?.cancel();
      _countdownTimer = null;
      if (!mounted) return;
      _applyState(() {
        _activeInvite = null;
        _activeSixDigitCode = '';
        _myGeneratedReceipt = null;
        _lastAcceptedChallengeCode = '';
        _receiptLanAutoSent = false;
      });
      GlassToast.show(
        context,
        '已取消本次配对邀请，照片继续仅保存在本机',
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
      if (mounted) _applyState(() => _busy = false);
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
}
