part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart07 on _CoupleSpaceHubPageState {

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
                    Flexible(child: Container(
                      margin: const EdgeInsets.only(left: 6),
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
                    )),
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
