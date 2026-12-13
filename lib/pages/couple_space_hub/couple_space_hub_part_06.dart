part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart06 on _CoupleSpaceHubPageState {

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
                                _applyState(() => _generatingReceipt = true);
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
                                  _applyState(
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
                                    _applyState(() => _generatingReceipt = false);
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
                      _applyState(() {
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
                              _applyState(() {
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
                                _applyState(() {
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
                    _applyState(() => _privacyVerifyExpanded = nextExpanded);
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
}
