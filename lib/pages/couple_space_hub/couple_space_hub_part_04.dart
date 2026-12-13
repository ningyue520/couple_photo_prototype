part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart04 on _CoupleSpaceHubPageState {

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
    final bool compactEmbeddedPaired = widget.embedded && space.isPaired;
    return OpticalSurfaceCard(
      theme: widget.theme,
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (compactEmbeddedPaired)
            Row(
              children: <Widget>[
                Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _selectedSwatch.color,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '成员与设备概览',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 15.5,
                    ),
                  ),
                ),
              ],
            )
          else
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
                  label: '隐私暗室',
                  value: '仅本机',
                ),
              ),
            ],
          ),
          if (space.isPaired &&
              widget.store.lastTransportDiagnosticMessage?.isNotEmpty ==
                  true) ...<Widget>[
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
                    Icons.info_outline_rounded,
                    size: 16,
                    color: widget.theme.dangerColor,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      widget.store.lastTransportDiagnosticMessage!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.dangerColor,
                        fontSize: 11.4,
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
                                  ? '已体面解绑 · 本地照片与悄悄话完好留存，当前仅保存在本机'
                                  : (isLivePending
                                        ? '火漆配对等待中 · 请让伴侣扫码或随时取消本次邀请'
                                        : '当前仅保存在本机，连线伴侣后照片与回忆会自动同步'),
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
              label: '同步与备份',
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
                  children: _CoupleSpaceHubPageState._morandiSwatches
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
                                    _applyState(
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
              onTap: _isUiBusy ? null : () => _applyState(() => _joinMode = false),
            );
            final Widget joinBtn = _ChoiceCapsule(
              key: const Key('ritual_mode_join'),
              theme: widget.theme,
              label: '扫码加入',
              icon: Icons.qr_code_scanner_rounded,
              selected: _joinMode,
              onTap: _isUiBusy ? null : () => _applyState(() => _joinMode = true),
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
                      _applyState(() => _customizeExpanded = !_customizeExpanded);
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
                      _applyState(() {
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
                                _applyState(() {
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
}
