part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart03 on _CoupleSpaceHubPageState {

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
          actionsPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          actions: <Widget>[
            GalleryModalActionRow(
              theme: widget.theme,
              secondaryLabel: '先留着',
              onSecondary: () {
                if (ModalRoute.of(dCtx)?.isCurrent == true) {
                  Navigator.of(dCtx).pop(false);
                }
              },
              primaryKey: const Key('confirm_revoke_device_btn'),
              primaryLabel: '确认移除',
              destructive: true,
              onPrimary: () {
                if (ModalRoute.of(dCtx)?.isCurrent == true) {
                  Navigator.of(dCtx).pop(true);
                }
              },
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;
    if (_revokingDeviceIds.contains(device.deviceId)) return;

    _applyState(() => _revokingDeviceIds.add(device.deviceId));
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
        _applyState(() => _revokingDeviceIds.remove(device.deviceId));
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
                                  '解绑后立即断开所有同步连接，照片与回忆仅保存在本机，不再互通。',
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
                          ? '已与 ${_resolvePartnerDisplayName(space)} 连线 · 自动同步回忆'
                          : (widget.store.hasUnreadPartnerUnboundNotice
                                ? '对方已解除双人绑定 · 本地回忆完整保留'
                                : '仅保存在本机 · 连线后自动同步'),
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
    final List<Widget> safetyChildren = <Widget>[
      if (showOrphanLockRecovery) _buildOrphanLockRecoveryCard(),
      if (space.isPaired) _buildGracefulUnbindCard(),
    ];
    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (unverifiedSignal != null) ...<Widget>[
          _buildUnverifiedRemoteUnbindBanner(unverifiedSignal),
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
        if (safetyChildren.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          CoupleSafetyActionsAccordion(
            theme: widget.theme,
            forceExpanded: showOrphanLockRecovery || unverifiedSignal != null,
            children: safetyChildren,
          ),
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
                        if (showOrphanLockRecovery || space.isPaired) ...<Widget>[
                          const SizedBox(height: 16),
                          CoupleSafetyActionsAccordion(
                            theme: widget.theme,
                            forceExpanded:
                                showOrphanLockRecovery ||
                                unverifiedSignal != null,
                            children: <Widget>[
                              if (showOrphanLockRecovery)
                                _buildOrphanLockRecoveryCard(),
                              if (space.isPaired) _buildGracefulUnbindCard(),
                            ],
                          ),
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
            '「$initiator」侧可能已解除配对，为避免误断开，同步已暂时暂停。若你已和对方确认解绑，点击下方按钮即可安全断开，本机全部照片与回忆都会完整保留。',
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
                      '连接已断开 · 全部回忆已完整留在本机',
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
}
