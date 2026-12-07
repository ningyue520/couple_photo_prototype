import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../services/diagnostic_log_service.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';

enum _VaultSheetStep {
  overview,
  setupPrimary,
  setupConfirm,
  setupDecoy,
  changeCurrent,
  changeNew,
  changeConfirm,
  decoyCurrent,
  decoyNew,
}

/// 隐私暗室极简安全设置与数字圆点设密抽屉：
/// - 首次开启（`isChangeMode == false`）：手机锁屏风纯数字圆点键盘两步设密（4–8 位），
///   支持同步开启指纹/面容快速解锁，并将低频的「访客伪装密码」折叠至底部高级选项；
/// - 安全设置（`isChangeMode == true`）：默认仅展示清爽 4 行（指纹/面容常显、防截屏 0 延迟开关、
///   修改暗室密码、访客伪装密码），点击密码项再原地切入极简数字圆点键盘，彻底告别表单堆叠。
class VaultSetupSheet extends StatefulWidget {
  const VaultSetupSheet({
    super.key,
    required this.vaultStore,
    required this.theme,
    this.isChangeMode = false,
  });

  final VaultStore vaultStore;
  final AdaptivePhotoTheme theme;
  final bool isChangeMode;

  /// 弹出隐私暗室配置面板；首次设置或改密成功返回 `true`，取消或关闭返回 `null`/`false`。
  static Future<bool?> show(
    BuildContext context, {
    required VaultStore vaultStore,
    required AdaptivePhotoTheme theme,
    bool isChangeMode = false,
  }) {
    V3HapticsBridge.trigger('light_tap');
    return showGalleryModalSheet<bool>(
      context: context,
      theme: theme,
      showDragHandle: false,
      contentPadding: EdgeInsets.zero,
      maxHeightFactor: 0.90,
      presentation: GallerySheetPresentation.dialog,
      builder: (sheetCtx) => VaultSetupSheet(
        vaultStore: vaultStore,
        theme: theme,
        isChangeMode: isChangeMode,
      ),
    );
  }

  @override
  State<VaultSetupSheet> createState() => _VaultSetupSheetState();
}

class _VaultSetupSheetState extends State<VaultSetupSheet> {
  static const int _minPinLength = 4;
  static const int _maxPinLength = 8;

  late _VaultSheetStep _step;
  String _activeDigits = '';
  String _currentPinBuffer = '';
  String _primaryPinBuffer = '';
  String _decoyPinBuffer = '';

  bool _enableBiometric = false;
  bool _submitting = false;
  bool _togglingBiometric = false;
  String? _errorText;

  bool get _busy => _submitting || _togglingBiometric;
  bool get _isDecoyChangeMode =>
      widget.isChangeMode && widget.vaultStore.isDecoyMode;
  bool get _isKeypadStep => _step != _VaultSheetStep.overview;

  @override
  void initState() {
    super.initState();
    _step = widget.isChangeMode
        ? _VaultSheetStep.overview
        : _VaultSheetStep.setupPrimary;
    _enableBiometric = widget.isChangeMode
        ? widget.vaultStore.biometricEnabled
        : widget.vaultStore.biometricAvailable;
  }

  String _describeVaultError(VaultException error) {
    final isDecoy = _isDecoyChangeMode;
    if (error.isCooldown) {
      final sec = (error.lockoutRemainingMs / 1000).ceil().clamp(1, 3600);
      return '验证失败次数过多，请等待 $sec 秒后再试';
    }
    if (error.isWrongPin) {
      final remaining = error.remainingAttempts;
      final pinLabel = isDecoy ? '当前密码' : '当前主密码';
      if (remaining != null && remaining > 0) {
        return '$pinLabel不正确，还可尝试 $remaining 次';
      }
      return '$pinLabel不正确，请核对后重试';
    }
    return switch (error.code) {
      'same_pin_not_allowed' =>
        isDecoy ? '该新密码暂不可用，请更换其他 4–8 位数字密码' : '伪装密码不能与主密码相同',
      'invalid_pin' => '请输入 4–8 位纯数字密码',
      'vault_not_initialized' => '隐私暗室尚未开启，请先完成初始化设置',
      'vault_already_initialized' => '隐私暗室已完成开启',
      _ => DiagnosticLogService.describeStructuredError(error.code),
    };
  }

  void _transitionTo(_VaultSheetStep next, {String initialDigits = ''}) {
    setState(() {
      _step = next;
      _activeDigits = initialDigits;
      _errorText = null;
    });
  }

  void _appendDigit(String digit) {
    if (_submitting || _activeDigits.length >= _maxPinLength) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _activeDigits = '$_activeDigits$digit';
      _errorText = null;
    });
  }

  void _backspace() {
    if (_submitting || _activeDigits.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _activeDigits = _activeDigits.substring(0, _activeDigits.length - 1);
      _errorText = null;
    });
  }

  void _clearDigits() {
    if (_submitting || _activeDigits.isEmpty) return;
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _activeDigits = '';
      _errorText = null;
    });
  }

  void _handleStepBack() {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');
    switch (_step) {
      case _VaultSheetStep.overview:
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(false);
        }
        return;
      case _VaultSheetStep.setupPrimary:
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(false);
        }
        return;
      case _VaultSheetStep.setupConfirm:
        _transitionTo(_VaultSheetStep.setupPrimary, initialDigits: _primaryPinBuffer);
        return;
      case _VaultSheetStep.setupDecoy:
        _transitionTo(_VaultSheetStep.setupConfirm, initialDigits: _primaryPinBuffer);
        return;
      case _VaultSheetStep.changeCurrent:
      case _VaultSheetStep.decoyCurrent:
        _currentPinBuffer = '';
        _primaryPinBuffer = '';
        _decoyPinBuffer = '';
        _transitionTo(_VaultSheetStep.overview);
        return;
      case _VaultSheetStep.changeNew:
        _transitionTo(
          _VaultSheetStep.changeCurrent,
          initialDigits: _currentPinBuffer,
        );
        return;
      case _VaultSheetStep.changeConfirm:
        _transitionTo(_VaultSheetStep.changeNew, initialDigits: _primaryPinBuffer);
        return;
      case _VaultSheetStep.decoyNew:
        _transitionTo(
          _VaultSheetStep.decoyCurrent,
          initialDigits: _currentPinBuffer,
        );
        return;
    }
  }

  Future<void> _handleBiometricSwitch(bool enabled) async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');
    if (!widget.isChangeMode) {
      setState(() {
        _enableBiometric = enabled;
        _errorText = null;
      });
      return;
    }

    setState(() {
      _togglingBiometric = true;
      _errorText = null;
    });
    try {
      final next = await widget.vaultStore.setBiometricEnabled(enabled);
      if (!mounted) return;
      V3HapticsBridge.trigger('glass_switch');
      setState(() {
        _enableBiometric = next.biometricEnabled;
      });
      GlassToast.show(
        context,
        next.biometricEnabled ? '已开启指纹 / 面容快速解锁' : '已关闭生物识别解锁',
        theme: widget.theme,
        icon: Icons.fingerprint_rounded,
      );
    } on VaultException catch (error) {
      if (!mounted) return;
      setState(() {
        _enableBiometric = widget.vaultStore.biometricEnabled;
        if (!error.isBiometricCancelled) {
          _errorText = _describeVaultError(error);
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _enableBiometric = widget.vaultStore.biometricEnabled;
        _errorText = '更新生物识别设置失败，请稍后重试';
      });
    } finally {
      if (mounted) {
        setState(() => _togglingBiometric = false);
      }
    }
  }

  void _handleScreenSecureSwitch(bool enabled) {
    if (_submitting) return;
    V3HapticsBridge.trigger('light_tap');
    if (_errorText != null) {
      setState(() => _errorText = null);
    }
    unawaited(
      widget.vaultStore.setScreenSecure(enabled).catchError((Object error) {
        if (!mounted) return widget.vaultStore.status;
        setState(() {
          _errorText = error is VaultException
              ? _describeVaultError(error)
              : '更新防截屏保护设置失败，请稍后重试';
        });
        return widget.vaultStore.status;
      }),
    );
  }

  Future<void> _handleKeypadAction() async {
    if (_submitting) return;
    final digits = _activeDigits;

    switch (_step) {
      case _VaultSheetStep.overview:
        return;

      case _VaultSheetStep.setupPrimary:
        if (digits.length < _minPinLength) {
          V3HapticsBridge.trigger('magnetic_snap');
          setState(() => _errorText = '请输入 4–8 位数字密码');
          return;
        }
        _primaryPinBuffer = digits;
        V3HapticsBridge.trigger('glass_switch');
        _transitionTo(_VaultSheetStep.setupConfirm);
        return;

      case _VaultSheetStep.setupConfirm:
        if (digits != _primaryPinBuffer) {
          V3HapticsBridge.trigger('magnetic_snap');
          setState(() {
            _activeDigits = '';
            _errorText = '两次输入的密码不一致，请再试一次';
          });
          return;
        }
        await _submitSetupVault();
        return;

      case _VaultSheetStep.setupDecoy:
        if (digits.isNotEmpty) {
          if (digits.length < _minPinLength) {
            V3HapticsBridge.trigger('magnetic_snap');
            setState(() => _errorText = '伪装密码须为 4–8 位数字，或留空不启用');
            return;
          }
          if (digits == _primaryPinBuffer) {
            V3HapticsBridge.trigger('magnetic_snap');
            setState(() {
              _activeDigits = '';
              _errorText = '伪装密码不能与主密码相同';
            });
            return;
          }
        }
        _decoyPinBuffer = digits;
        V3HapticsBridge.trigger('glass_switch');
        _transitionTo(
          _VaultSheetStep.setupConfirm,
          initialDigits: _primaryPinBuffer,
        );
        return;

      case _VaultSheetStep.changeCurrent:
        if (digits.length < _minPinLength) {
          V3HapticsBridge.trigger('magnetic_snap');
          setState(
            () => _errorText =
                _isDecoyChangeMode ? '请输入 4–8 位当前密码' : '请输入 4–8 位当前主密码',
          );
          return;
        }
        _currentPinBuffer = digits;
        V3HapticsBridge.trigger('glass_switch');
        _transitionTo(_VaultSheetStep.changeNew);
        return;

      case _VaultSheetStep.changeNew:
        if (digits.length < _minPinLength) {
          V3HapticsBridge.trigger('magnetic_snap');
          setState(() => _errorText = '新密码须为 4–8 位纯数字');
          return;
        }
        _primaryPinBuffer = digits;
        V3HapticsBridge.trigger('glass_switch');
        _transitionTo(_VaultSheetStep.changeConfirm);
        return;

      case _VaultSheetStep.changeConfirm:
        if (digits != _primaryPinBuffer) {
          V3HapticsBridge.trigger('magnetic_snap');
          setState(() {
            _activeDigits = '';
            _errorText = '两次输入的新密码不一致，请重试';
          });
          return;
        }
        await _submitChangePins(
          currentPin: _currentPinBuffer,
          newPrimaryPin: _primaryPinBuffer,
          newDecoyPin: null,
          successToast: '暗室密码已更新',
        );
        return;

      case _VaultSheetStep.decoyCurrent:
        if (digits.length < _minPinLength) {
          V3HapticsBridge.trigger('magnetic_snap');
          setState(() => _errorText = '请先输入 4–8 位当前主密码');
          return;
        }
        _currentPinBuffer = digits;
        V3HapticsBridge.trigger('glass_switch');
        _transitionTo(_VaultSheetStep.decoyNew);
        return;

      case _VaultSheetStep.decoyNew:
        if (digits.isNotEmpty) {
          if (digits.length < _minPinLength) {
            V3HapticsBridge.trigger('magnetic_snap');
            setState(() => _errorText = '伪装密码须为 4–8 位数字，或清空以关闭');
            return;
          }
          if (digits == _currentPinBuffer) {
            V3HapticsBridge.trigger('magnetic_snap');
            setState(() {
              _activeDigits = '';
              _errorText = '伪装密码不能与主密码相同';
            });
            return;
          }
        }
        await _submitChangePins(
          currentPin: _currentPinBuffer,
          newPrimaryPin: _currentPinBuffer,
          newDecoyPin: digits.isEmpty ? null : digits,
          successToast: digits.isEmpty ? '已关闭访客伪装密码' : '访客伪装密码已保存',
        );
        return;
    }
  }

  Future<void> _submitSetupVault() async {
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await widget.vaultStore.setupVault(
        primaryPin: _primaryPinBuffer,
        decoyPin: _decoyPinBuffer.isEmpty ? null : _decoyPinBuffer,
        enableBiometric:
            widget.vaultStore.biometricAvailable && _enableBiometric,
      );
      if (!mounted) return;
      V3HapticsBridge.trigger('sparkle_charge');
      GlassToast.show(
        context,
        '隐私暗室已安全开启',
        theme: widget.theme,
        icon: Icons.verified_user_outlined,
      );
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      V3HapticsBridge.trigger('magnetic_snap');
      setState(() => _errorText = _describeVaultError(error));
    } catch (_) {
      if (!mounted) return;
      V3HapticsBridge.trigger('magnetic_snap');
      setState(() => _errorText = '开启隐私暗室失败，请稍后重试');
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Future<void> _submitChangePins({
    required String currentPin,
    required String newPrimaryPin,
    required String? newDecoyPin,
    required String successToast,
  }) async {
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await widget.vaultStore.changePins(
        currentPrimaryPin: currentPin,
        newPrimaryPin: newPrimaryPin,
        newDecoyPin: newDecoyPin,
      );
      if (!mounted) return;
      V3HapticsBridge.trigger('sparkle_charge');
      GlassToast.show(
        context,
        successToast,
        theme: widget.theme,
        icon: Icons.verified_user_outlined,
      );
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      V3HapticsBridge.trigger('magnetic_snap');
      setState(() {
        _errorText = _describeVaultError(error);
        if (error.isWrongPin) {
          _activeDigits = '';
          _currentPinBuffer = '';
          _step = _step == _VaultSheetStep.decoyNew
              ? _VaultSheetStep.decoyCurrent
              : _VaultSheetStep.changeCurrent;
        }
      });
    } catch (_) {
      if (!mounted) return;
      V3HapticsBridge.trigger('magnetic_snap');
      setState(() => _errorText = '保存密码设置失败，请稍后重试');
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  String _stepTitle() {
    return switch (_step) {
      _VaultSheetStep.overview => '暗室安全设置',
      _VaultSheetStep.setupPrimary => '设置暗室密码',
      _VaultSheetStep.setupConfirm => '再次确认密码',
      _VaultSheetStep.setupDecoy => '访客伪装密码（可选）',
      _VaultSheetStep.changeCurrent =>
        _isDecoyChangeMode ? '验证当前密码' : '验证当前主密码',
      _VaultSheetStep.changeNew =>
        _isDecoyChangeMode ? '设置新密码' : '设置新主密码',
      _VaultSheetStep.changeConfirm => '确认新密码',
      _VaultSheetStep.decoyCurrent => '验证主密码',
      _VaultSheetStep.decoyNew => '设置访客伪装密码',
    };
  }

  String _stepSubtitle() {
    return switch (_step) {
      _VaultSheetStep.overview => '',
      _VaultSheetStep.setupPrimary => '输入 4–8 位数字作为暗室解锁密码（零云端上传）',
      _VaultSheetStep.setupConfirm => '请再输入一遍刚才设定的数字密码',
      _VaultSheetStep.setupDecoy => '输入该密码将无痕进入空暗室，留空则不启用',
      _VaultSheetStep.changeCurrent => '请先输入当前 4–8 位密码以验证身份',
      _VaultSheetStep.changeNew => '请输入新的 4–8 位数字密码',
      _VaultSheetStep.changeConfirm => '请再次输入相同的新密码以确认',
      _VaultSheetStep.decoyCurrent => '请先输入当前主密码以管理伪装密码',
      _VaultSheetStep.decoyNew => '输入 4–8 位数字（不可与主密码相同），留空直接点保存可关闭',
    };
  }

  String _primaryButtonLabel() {
    return switch (_step) {
      _VaultSheetStep.overview => '',
      _VaultSheetStep.setupPrimary => '下一步',
      _VaultSheetStep.setupConfirm => '确认开启隐私暗室',
      _VaultSheetStep.setupDecoy =>
        _activeDigits.isEmpty ? '暂不启用并返回' : '保存伪装密码',
      _VaultSheetStep.changeCurrent => '下一步',
      _VaultSheetStep.changeNew => '下一步',
      _VaultSheetStep.changeConfirm => '确认修改密码',
      _VaultSheetStep.decoyCurrent => '下一步',
      _VaultSheetStep.decoyNew =>
        _activeDigits.isEmpty ? '关闭伪装密码' : '保存伪装密码',
    };
  }

  bool get _primaryButtonEnabled {
    if (_submitting) return false;
    return switch (_step) {
      _VaultSheetStep.overview => false,
      _VaultSheetStep.setupDecoy || _VaultSheetStep.decoyNew =>
        _activeDigits.isEmpty || _activeDigits.length >= _minPinLength,
      _ => _activeDigits.length >= _minPinLength,
    };
  }

  Widget _buildToggleRow({
    required Key switchKey,
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
    required AdaptivePhotoTheme theme,
  }) {
    final pack = theme.pack;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(pack.photoRadius.clamp(12.0, 18.0)),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: theme.accentSoft,
            ),
            child: Icon(icon, size: 18, color: theme.accent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 13.8,
                    fontWeight: FontWeight.w500,
                    height: 1.32,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          PureSwitch(
            switchKey: switchKey,
            value: value,
            theme: theme,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }

  Widget _buildActionRow({
    required Key tileKey,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    required AdaptivePhotoTheme theme,
  }) {
    final pack = theme.pack;
    return SpringPressable(
      key: tileKey,
      onTap: _busy ? null : onTap,
      borderRadius: pack.photoRadius.clamp(12.0, 18.0),
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 11, 10, 11),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(pack.photoRadius.clamp(12.0, 18.0)),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Row(
          children: <Widget>[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: theme.accentSoft,
              ),
              child: Icon(icon, size: 18, color: theme.accent),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textPrimary,
                      fontSize: 13.8,
                      fontWeight: FontWeight.w500,
                      height: 1.32,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              size: 19,
              color: theme.textSecondary,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverviewBody(AdaptivePhotoTheme theme) {
    final isDecoy = _isDecoyChangeMode;
    final bioAvailable = widget.vaultStore.biometricAvailable;
    final bioEnabled = widget.vaultStore.biometricEnabled;
    final screenSecure = widget.vaultStore.screenSecureEnabled;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (!isDecoy) ...<Widget>[
          _buildToggleRow(
            switchKey: const Key('vault_setup_biometric_switch'),
            icon: Icons.fingerprint_rounded,
            title: '指纹 / 面容快速解锁',
            subtitle: bioAvailable
                ? '开启后进暗室自动唤起指纹，一碰即开'
                : '暂未检测到系统指纹或面容，请先在系统设置录入',
            value: bioAvailable && bioEnabled,
            onChanged: (!bioAvailable || _busy) ? null : _handleBiometricSwitch,
            theme: theme,
          ),
          const SizedBox(height: 8),
        ],
        _buildToggleRow(
          switchKey: const Key('vault_setup_screen_secure_switch'),
          icon: Icons.phonelink_lock_rounded,
          title: '暗室防截屏保护',
          subtitle: '禁止系统截屏与多任务预览泄露私密画面',
          value: screenSecure,
          onChanged: _submitting ? null : _handleScreenSecureSwitch,
          theme: theme,
        ),
        const SizedBox(height: 8),
        _buildActionRow(
          tileKey: const Key('vault_setup_change_pin_tile'),
          icon: Icons.dialpad_rounded,
          title: isDecoy ? '修改暗室密码' : '修改暗室主密码',
          subtitle: '使用数字键盘快速验证并更新 4–8 位密码',
          theme: theme,
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            _currentPinBuffer = '';
            _primaryPinBuffer = '';
            _transitionTo(_VaultSheetStep.changeCurrent);
          },
        ),
        if (!isDecoy) ...<Widget>[
          const SizedBox(height: 8),
          _buildActionRow(
            tileKey: const Key('vault_setup_decoy_pin_tile'),
            icon: Icons.shield_outlined,
            title: '访客伪装密码',
            subtitle: '高级 · 输入后无痕进入独立空暗室',
            theme: theme,
            onTap: () {
              V3HapticsBridge.trigger('light_tap');
              _currentPinBuffer = '';
              _decoyPinBuffer = '';
              _transitionTo(_VaultSheetStep.decoyCurrent);
            },
          ),
        ],
      ],
    );
  }

  Widget _buildPinDots(AdaptivePhotoTheme theme, {required bool reduceMotion}) {
    final totalSlots = _activeDigits.length > 6 ? _maxPinLength : 6;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: List<Widget>.generate(totalSlots, (index) {
        final filled = index < _activeDigits.length;
        return AnimatedContainer(
          duration: reduceMotion
              ? Duration.zero
              : const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          margin: const EdgeInsets.symmetric(horizontal: 6),
          width: filled ? 12.5 : 10.5,
          height: filled ? 12.5 : 10.5,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: filled ? theme.accent : Colors.transparent,
            border: Border.all(
              color: filled
                  ? theme.accent
                  : theme.textSecondary.withValues(alpha: 0.45),
              width: 1.4,
            ),
          ),
        );
      }),
    );
  }

  Widget _buildDigitKey(
    String digit,
    AdaptivePhotoTheme theme, {
    required bool compact,
  }) {
    final radius = theme.pack.photoRadius.clamp(12.0, 18.0);
    return Expanded(
      child: Padding(
        padding: EdgeInsets.all(compact ? 3.5 : 4.5),
        child: Semantics(
          button: true,
          label: '数字 $digit',
          child: SpringPressable(
            key: Key('vault_setup_digit_$digit'),
            onTap: _submitting ? null : () => _appendDigit(digit),
            borderRadius: radius,
            rippleColor: theme.accent,
            child: Container(
              height: compact ? 44 : 50,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                color: theme.cardSurfaceBg,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Center(
                child: Text(
                  digit,
                  style: ThemeTypography.numeralStyle(
                    color: theme.textPrimary,
                    fontSize: compact ? 19 : 21,
                    fontWeight: FontWeight.w500,
                    height: 1.0,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAuxiliaryKey({
    required Key key,
    required String label,
    required IconData icon,
    required VoidCallback? onTap,
    required AdaptivePhotoTheme theme,
    required bool compact,
  }) {
    final radius = theme.pack.photoRadius.clamp(12.0, 18.0);
    return Expanded(
      child: Padding(
        padding: EdgeInsets.all(compact ? 3.5 : 4.5),
        child: Semantics(
          button: true,
          label: label,
          child: SpringPressable(
            key: key,
            onTap: onTap,
            borderRadius: radius,
            rippleColor: theme.accent,
            child: Container(
              height: compact ? 44 : 50,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(radius),
                color: theme.cardSurfaceBg.withValues(alpha: 0.65),
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Center(
                child: Icon(
                  icon,
                  size: 19,
                  color: onTap == null
                      ? theme.textSecondary.withValues(alpha: 0.35)
                      : theme.textSecondary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKeypadBody(
    AdaptivePhotoTheme theme, {
    required bool compact,
    required bool reduceMotion,
  }) {
    final bioAvailable = widget.vaultStore.biometricAvailable;
    final pack = theme.pack;
    final canSubmit = _primaryButtonEnabled;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          _stepSubtitle(),
          textAlign: TextAlign.center,
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 12.2,
            height: 1.4,
          ),
        ),
        SizedBox(height: compact ? 12 : 16),
        _buildPinDots(theme, reduceMotion: reduceMotion),
        SizedBox(height: compact ? 12 : 16),
        Row(
          children: <Widget>[
            _buildDigitKey('1', theme, compact: compact),
            _buildDigitKey('2', theme, compact: compact),
            _buildDigitKey('3', theme, compact: compact),
          ],
        ),
        Row(
          children: <Widget>[
            _buildDigitKey('4', theme, compact: compact),
            _buildDigitKey('5', theme, compact: compact),
            _buildDigitKey('6', theme, compact: compact),
          ],
        ),
        Row(
          children: <Widget>[
            _buildDigitKey('7', theme, compact: compact),
            _buildDigitKey('8', theme, compact: compact),
            _buildDigitKey('9', theme, compact: compact),
          ],
        ),
        Row(
          children: <Widget>[
            _buildAuxiliaryKey(
              key: const Key('vault_setup_clear_btn'),
              label: '清空密码',
              icon: Icons.refresh_rounded,
              onTap: (_submitting || _activeDigits.isEmpty) ? null : _clearDigits,
              theme: theme,
              compact: compact,
            ),
            _buildDigitKey('0', theme, compact: compact),
            _buildAuxiliaryKey(
              key: const Key('vault_setup_backspace_btn'),
              label: '退格删除',
              icon: Icons.backspace_outlined,
              onTap: (_submitting || _activeDigits.isEmpty) ? null : _backspace,
              theme: theme,
              compact: compact,
            ),
          ],
        ),
        if (_step == _VaultSheetStep.setupConfirm) ...<Widget>[
          const SizedBox(height: 10),
          _buildToggleRow(
            switchKey: const Key('vault_setup_biometric_switch'),
            icon: Icons.fingerprint_rounded,
            title: '开启指纹 / 面容快速解锁',
            subtitle: bioAvailable
                ? '下次进入暗室一碰即开，免输密码'
                : '暂未检测到系统指纹，录入后可在暗室设置中开启',
            value: bioAvailable && _enableBiometric,
            onChanged: (!bioAvailable || _submitting)
                ? null
                : _handleBiometricSwitch,
            theme: theme,
          ),
          const SizedBox(height: 6),
          Center(
            child: TextButton(
              key: const Key('vault_setup_add_decoy_btn'),
              onPressed: _submitting
                  ? null
                  : () {
                      V3HapticsBridge.trigger('light_tap');
                      _transitionTo(
                        _VaultSheetStep.setupDecoy,
                        initialDigits: _decoyPinBuffer,
                      );
                    },
              child: Text(
                _decoyPinBuffer.isEmpty
                    ? '高级：添加访客伪装密码 ›'
                    : '已设置访客伪装密码（点击修改）›',
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Semantics(
          button: true,
          label: _primaryButtonLabel(),
          child: SpringPressable(
            key: const Key('vault_setup_submit_btn'),
            onTap: canSubmit ? _handleKeypadAction : null,
            borderRadius: pack.photoRadius.clamp(12.0, 20.0),
            rippleColor: theme.accent,
            feedbackStyle: SpringFeedbackStyle.ritual,
            child: Container(
              constraints: const BoxConstraints(minHeight: 46),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(
                  pack.photoRadius.clamp(12.0, 20.0),
                ),
                color: canSubmit
                    ? theme.controlActiveBg
                    : theme.controlActiveBg.withValues(alpha: 0.36),
              ),
              child: Center(
                child: _submitting
                    ? SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: theme.controlActiveFg,
                        ),
                      )
                    : Text(
                        _primaryButtonLabel(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: theme.controlActiveFg,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w500,
                          height: 1.2,
                        ),
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final pack = theme.pack;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double topPadding = MediaQuery.paddingOf(context).top;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final compact = !isDesktopModal &&
        (screenSize.height < 700 || screenSize.width < 360);
    final double maxSheetHeight = math.min(
      740.0,
      math.max(180.0, screenSize.height - topPadding - 16.0),
    );

    final showBackArrow = _isKeypadStep &&
        (_step != _VaultSheetStep.setupPrimary);

    return PopScope(
      canPop: !_busy,
      child: AnimatedBuilder(
        animation: widget.vaultStore,
        builder: (context, _) {
          final Widget innerContent = Material(
            type: MaterialType.transparency,
            child: Padding(
              padding: isDesktopModal
                  ? const EdgeInsets.fromLTRB(22, 16, 16, 20)
                  : const EdgeInsets.fromLTRB(18, 10, 12, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  if (!isDesktopModal) ...<Widget>[
                    Center(
                      child: Container(
                        width: 36,
                        height: 3.5,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(99),
                          color: theme.textSecondary.withValues(alpha: 0.35),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: <Widget>[
                      if (showBackArrow) ...<Widget>[
                        Semantics(
                          button: true,
                          enabled: !_busy,
                          excludeSemantics: true,
                          label: '返回上一步',
                          child: SpringPressable(
                            key: const Key('vault_setup_back_btn'),
                            onTap: _busy ? null : _handleStepBack,
                            borderRadius: 999,
                            rippleColor: theme.accent,
                            child: SizedBox(
                              width: 44,
                              height: 44,
                              child: Center(
                                child: Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: theme.cardSurfaceBg,
                                    border: Border.all(
                                      color: theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Icon(
                                    Icons.arrow_back_ios_new_rounded,
                                    size: 14,
                                    color: theme.textSecondary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 4),
                      ],
                      Expanded(
                        child: Text(
                          _stepTitle(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 17.5,
                            letterSpacing: pack.titleLetterSpacing * 0.6,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Semantics(
                        button: true,
                        enabled: !_busy,
                        excludeSemantics: true,
                        label: '关闭设置面板',
                        child: SpringPressable(
                          key: const Key('vault_setup_close_btn'),
                          onTap: _busy
                              ? null
                              : () {
                                  if (ModalRoute.of(context)?.isCurrent !=
                                      true) {
                                    return;
                                  }
                                  Navigator.of(context).pop(false);
                                },
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: SizedBox(
                            width: 44,
                            height: 44,
                            child: Center(
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Icon(
                                  Icons.close_rounded,
                                  size: 16,
                                  color: theme.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            if (_step == _VaultSheetStep.overview)
                              _buildOverviewBody(theme)
                            else
                              _buildKeypadBody(
                                theme,
                                compact: compact,
                                reduceMotion: reduceMotion,
                              ),
                            if (_errorText != null) ...<Widget>[
                              const SizedBox(height: 10),
                              Container(
                                key: const Key('vault_setup_error_banner'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 9,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12),
                                  color: theme.dangerColor.withValues(
                                    alpha: theme.isLight ? 0.10 : 0.18,
                                  ),
                                  border: Border.all(
                                    color: theme.dangerColor.withValues(
                                      alpha: 0.35,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Icon(
                                      Icons.error_outline_rounded,
                                      size: 16,
                                      color: theme.dangerColor,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _errorText!,
                                        style: ThemeTypography.metaStyle(
                                          color: theme.dangerColor,
                                          fontSize: 12.2,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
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
          );

          // 宿主 GalleryModalSheet（手机端与平板弹窗）已提供顶圆角、边框、阴影与 SafeArea，去除手机端双层卡片套娃。
          if (isDesktopModal) {
            return Container(
              key: const Key('vault_setup_sheet'),
              child: innerContent,
            );
          }

          return ConstrainedBox(
            key: const Key('vault_setup_sheet'),
            constraints: BoxConstraints(maxHeight: maxSheetHeight),
            child: innerContent,
          );
        },
      ),
    );
  }
}
