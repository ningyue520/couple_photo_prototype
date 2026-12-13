part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart05 on _CoupleSpaceHubPageState {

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
            '双方确认短码一致，即可安心完成配对',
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
                _applyState(() {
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
      final bool isBackfilling = progress != null && progress.isSyncing;
      final String headline;
      if (isBackfilling && (liveConnected || progress.totalCount > 0)) {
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
          isBackfilling && progress.statusText.isNotEmpty
          ? progress.statusText
          : (liveConnected
                ? '照片、红心与留言会自动同步'
                : ((diagnostic != null && diagnostic.isNotEmpty)
                      ? diagnostic
                      : '请确认双方连入同一 Wi-Fi 或个人热点，也可前往「同步备份」扫码连线'));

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
        return buildBody(effectiveProgress);
      },
    );
  }
}
