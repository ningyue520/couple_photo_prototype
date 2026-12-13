part of '../couple_space_hub_page.dart';

extension _CoupleSpaceHubPart02 on _CoupleSpaceHubPageState {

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
    _applyState(() => _busy = true);
    // 重生成入口先停旧临时 LAN 监听并清空旧守卫，避免旧邀请的迟到 pair_ack 抢跑。
    _stopPairingLanTransport();
    _observedLanTransport?.clearExpectedPairingAckGuard();
    _CoupleSpaceHubPageState._clearCachedPairingEndpoint(prevSpaceId, prevChallenge);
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
      _applyState(() {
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
      if (mounted) _applyState(() => _busy = false);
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
    _applyState(() => _openingJoinSource = true);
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
      if (mounted) _applyState(() => _openingJoinSource = false);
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
    _applyState(() => _openingJoinSource = true);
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
      if (mounted) _applyState(() => _openingJoinSource = false);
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
    _applyState(() {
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
        _applyState(() {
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
          _applyState(() {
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
      _applyState(() {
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
          _applyState(() {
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
    _applyState(() => _busy = true);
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
        _applyState(() {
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
        final String? pairingToken = _CoupleSpaceHubPageState._deriveLanPairingToken(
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
      _applyState(() {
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
      if (mounted) _applyState(() => _busy = false);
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
      _CoupleSpaceHubPageState._clearCachedPairingEndpoint(receipt.spaceId, receipt.challengeCode);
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
        _applyState(() {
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
      _CoupleSpaceHubPageState._clearCachedPairingEndpoint(expectedSpaceId, expectedChallenge);
      _stopPairingLanTransport();
      _observedLanTransport?.clearExpectedPairingAckGuard();
      widget.store.expireStalePendingPairingIfNeeded();
      if (mounted) {
        _applyState(() {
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
    _applyState(() {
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
    _applyState(() => _isHoldingSeal = false);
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
    _applyState(() {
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
}
