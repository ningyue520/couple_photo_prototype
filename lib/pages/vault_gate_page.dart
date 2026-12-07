import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/tilt_sensor_service.dart';
import '../services/vault_service.dart';
import '../services/vault_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import 'vault_home_page.dart';

/// 隐私暗室门禁页：
/// - 首次开启直入纯键盘 2 步设密（默认 6 位定长，输满 6 位自动推进至再次确认并自动开启解锁，完成后轻弹指纹确认）；
/// - 已初始化且已锁定时默认 6 位输满自动解锁，同时保留已有 4–8 位老密码输入后点确认兼容、冷却倒计时与生物识别解锁；
/// - 无论主密码或访客伪装密码解锁成功，均以完全一致的静默转场进入 [VaultHomePage]，绝不暴露身份差异。
class VaultGatePage extends StatefulWidget {
  const VaultGatePage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.vaultStore,
    this.popOnUnlock = false,
    this.autoPromptBiometric = true,
    this.gravityZListenable,
    this.faceDownHoldDuration = const Duration(milliseconds: 400),
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final VaultStore? vaultStore;

  /// 为 `true` 时，设密或解锁成功后不跳转 [VaultHomePage]，而是直接 `pop(true)` 返回原页继续迁移流程。
  final bool popOnUnlock;

  /// 为 `true` 且已开启生物识别时，进入门禁页稍候自动拉起一次指纹/面容弹窗，一碰即开。
  final bool autoPromptBiometric;

  /// 可选注入归一化重力 Z 轴监听源（测试环境模拟扣桌防窥信号，并透传给 [VaultHomePage]）。
  final ValueListenable<double>? gravityZListenable;

  /// 扣桌翻转触发无声退回阳光桌面的持续时长（默认 400ms）。
  final Duration faceDownHoldDuration;

  @override
  State<VaultGatePage> createState() => _VaultGatePageState();
}

class _VaultGatePageState extends State<VaultGatePage>
    with SingleTickerProviderStateMixin {
  static const int _minPinLength = 4;
  static const int _defaultPinLength = 6;
  static const int _maxPinLength = 8;

  late final AnimationController _shakeController;
  VaultStore? _boundVaultStore;
  FaceDownLockMonitor? _faceDownMonitor;
  bool _initialSyncRequested = false;
  bool _navigatedToHome = false;
  bool _autoBiometricTriggered = false;
  Timer? _autoBiometricTimer;

  String _enteredPin = '';
  String _setupFirstPin = '';
  bool _useLegacyPinLength = false;
  bool _verifying = false;
  bool _submittingInitialSetup = false;
  bool _showErrorFlash = false;
  String? _errorMessage;

  int _cooldownRemainingMs = 0;
  int? _cooldownEndsAtMs;
  Timer? _cooldownTimer;
  Timer? _autoSubmitTimer;

  bool get _isLockedOut => _cooldownRemainingMs > 0;
  int get _cooldownRemainingSeconds =>
      _cooldownRemainingMs <= 0 ? 0 : (_cooldownRemainingMs / 1000).ceil();

  @override
  void initState() {
    super.initState();
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && mounted && _showErrorFlash) {
          setState(() => _showErrorFlash = false);
        }
      });
    widget.libraryStore.addListener(_onStoreChanged);
    _startFaceDownMonitor();
  }

  void _startFaceDownMonitor() {
    _faceDownMonitor?.stop();
    _faceDownMonitor = FaceDownLockMonitor(
      gravityZListenable: widget.gravityZListenable,
      holdDuration: widget.faceDownHoldDuration,
      isEnabled: () =>
          mounted &&
          !_navigatedToHome &&
          widget.libraryStore.vaultFaceDownLockEnabled,
      onFaceDownLock: _handleFaceDownExitGate,
    )..start();
  }

  void _handleFaceDownExitGate() {
    if (!mounted || _navigatedToHome) return;
    setState(() {
      _enteredPin = '';
      _errorMessage = null;
      _showErrorFlash = false;
    });
    final store = _boundVaultStore;
    if (store != null && store.isUnlocked) {
      unawaited(store.lock());
    }
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final resolved = widget.vaultStore ?? VaultScope.maybeOf(context);
    if (!identical(_boundVaultStore, resolved)) {
      _boundVaultStore?.removeListener(_onVaultStoreChanged);
      _boundVaultStore = resolved;
      _boundVaultStore?.addListener(_onVaultStoreChanged);
      _syncCooldownFromStore(resolved);
    }

    if (!_initialSyncRequested && resolved != null) {
      _initialSyncRequested = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (resolved.isUnlocked) {
          if (ModalRoute.of(context)?.isCurrent == true) {
            _navigateToVaultHome(resolved);
          }
          return;
        }
        if (resolved.lockoutRemainingMs > 0) {
          _startCooldown(resolved.lockoutRemainingMs);
        }
        // 无论是否已初始化，进入门禁页时始终向原生刷新一次状态，
        // 确保退出重进时同步已自然过期的冷却状态并及时解除输入禁用。
        unawaited(
          resolved
              .refreshStatus()
              .then<void>((status) {
                if (!mounted) return;
                if (status.unlocked) {
                  if (ModalRoute.of(context)?.isCurrent == true) {
                    _navigateToVaultHome(resolved);
                  }
                } else if (status.lockoutRemainingMs > 0) {
                  _startCooldown(status.lockoutRemainingMs);
                } else if (_isLockedOut) {
                  _stopCooldown();
                }
                if (!status.unlocked &&
                    status.initialized &&
                    status.biometricAvailable &&
                    status.biometricEnabled &&
                    status.lockoutRemainingMs <= 0) {
                  _scheduleAutoBiometricPrompt(resolved);
                }
              })
              .catchError((Object _) {}),
        );
      });
    }
  }

  @override
  void didUpdateWidget(covariant VaultGatePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.libraryStore, widget.libraryStore)) {
      oldWidget.libraryStore.removeListener(_onStoreChanged);
      widget.libraryStore.addListener(_onStoreChanged);
    }
    if (!identical(oldWidget.vaultStore, widget.vaultStore)) {
      final nextStore = widget.vaultStore ?? VaultScope.maybeOf(context);
      if (!identical(_boundVaultStore, nextStore)) {
        _boundVaultStore?.removeListener(_onVaultStoreChanged);
        _boundVaultStore = nextStore;
        _boundVaultStore?.addListener(_onVaultStoreChanged);
        _syncCooldownFromStore(nextStore);
      }
    }
    if (!identical(oldWidget.gravityZListenable, widget.gravityZListenable) ||
        oldWidget.faceDownHoldDuration != widget.faceDownHoldDuration) {
      _startFaceDownMonitor();
    }
  }

  @override
  void dispose() {
    _faceDownMonitor?.stop();
    _faceDownMonitor = null;
    widget.libraryStore.removeListener(_onStoreChanged);
    _boundVaultStore?.removeListener(_onVaultStoreChanged);
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _autoBiometricTimer?.cancel();
    _autoBiometricTimer = null;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _shakeController.dispose();
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onVaultStoreChanged() {
    if (!mounted) return;
    final store = _boundVaultStore;
    if (store == null) return;
    if (store.isUnlocked) {
      // 首次设密提交中由 _submitInitialSetup 统一携 promptBiometricAfterSetup 跳转，
      // 避免 listener 在 setupVault 返回前抢先跳转丢失指纹轻确认条。
      if (_submittingInitialSetup) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        _navigateToVaultHome(store);
      }
      return;
    }
    _syncCooldownFromStore(store);
    setState(() {});
  }

  void _syncCooldownFromStore(VaultStore? store) {
    if (store == null) return;
    if (store.lockoutRemainingMs > 0 && !_isLockedOut) {
      _startCooldown(store.lockoutRemainingMs);
    } else if (store.lockoutRemainingMs <= 0 && _isLockedOut) {
      _stopCooldown();
    }
  }

  void _startCooldown(int remainingMs) {
    if (remainingMs <= 0) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    _cooldownEndsAtMs = nowMs + remainingMs;
    _cooldownRemainingMs = remainingMs;
    _cooldownTimer?.cancel();
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        _cooldownTimer?.cancel();
        _cooldownTimer = null;
        return;
      }
      final endsAt = _cooldownEndsAtMs;
      if (endsAt == null) {
        _stopCooldown();
        return;
      }
      final left = endsAt - DateTime.now().millisecondsSinceEpoch;
      if (left <= 0) {
        _stopCooldown();
      } else {
        setState(() {
          _cooldownRemainingMs = left;
        });
      }
    });
    if (mounted) {
      setState(() {});
    }
  }

  void _stopCooldown() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _cooldownEndsAtMs = null;
    if (!mounted) return;
    setState(() {
      _cooldownRemainingMs = 0;
      _errorMessage = null;
    });
  }

  void _triggerErrorFeedback(String message) {
    V3HapticsBridge.trigger('magnetic_snap');
    final reduceMotion = AppMotion.reduceMotionOf(context);
    setState(() {
      _errorMessage = message;
      _showErrorFlash = !reduceMotion;
      _enteredPin = '';
    });
    if (!reduceMotion) {
      _shakeController.forward(from: 0.0);
    }
  }

  AdaptivePhotoTheme _currentTheme() {
    final themeId = widget.libraryStore.effectiveGalleryTheme();
    return AdaptivePhotoTheme.fromGalleryTheme(
      themeId: themeId,
      ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
    );
  }

  void _navigateToVaultHome(
    VaultStore store, {
    bool promptBiometricAfterSetup = false,
  }) {
    if (_navigatedToHome || !mounted) return;
    final myRoute = ModalRoute.of(context);
    if (myRoute != null && !myRoute.isCurrent) return;
    _navigatedToHome = true;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    if (widget.popOnUnlock) {
      Navigator.of(context).pop(true);
      return;
    }
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final target = VaultHomePage(
      libraryStore: widget.libraryStore,
      interactionStore: widget.interactionStore,
      vaultStore: store,
      gravityZListenable: widget.gravityZListenable,
      faceDownHoldDuration: widget.faceDownHoldDuration,
      promptBiometricAfterSetup: promptBiometricAfterSetup,
    );
    Navigator.of(context).pushReplacement<void, void>(
      PageRouteBuilder<void>(
        transitionDuration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 240),
        reverseTransitionDuration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 200),
        pageBuilder: (_, _, _) => target,
        transitionsBuilder: (_, animation, _, child) {
          if (reduceMotion) return child;
          return FadeTransition(
            opacity: CurveTween(curve: Curves.easeOutCubic).animate(animation),
            child: child,
          );
        },
      ),
    );
  }

  void _appendDigit(
    String digit, {
    required VaultStore store,
    required bool isInitialSetup,
  }) {
    final int maxLen = (isInitialSetup || !_useLegacyPinLength)
        ? _defaultPinLength
        : _maxPinLength;
    if (_verifying || _isLockedOut || _enteredPin.length >= maxLen) {
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final nextPin = '$_enteredPin$digit';
    setState(() {
      _enteredPin = nextPin;
      _errorMessage = null;
      _showErrorFlash = false;
    });

    if (isInitialSetup) {
      if (nextPin.length == _defaultPinLength) {
        if (_setupFirstPin.isEmpty) {
          V3HapticsBridge.trigger('glass_switch');
          setState(() {
            _setupFirstPin = nextPin;
            _enteredPin = '';
            _errorMessage = null;
            _showErrorFlash = false;
          });
        } else if (nextPin == _setupFirstPin) {
          unawaited(_submitInitialSetup(store, nextPin));
        } else {
          _triggerErrorFeedback('两次输入的密码不一致，请再试一次');
        }
      }
      return;
    }

    // 默认 6 位定长输满经 120ms 亮满第 6 颗圆点后自动解锁；
    // 老密码 4–5 位（或手点确认）可直接点提交，7–8 位可切换变长模式后手点确认。
    if (!_useLegacyPinLength && nextPin.length == _defaultPinLength) {
      _autoSubmitTimer?.cancel();
      _autoSubmitTimer = Timer(const Duration(milliseconds: 120), () {
        _autoSubmitTimer = null;
        if (!mounted ||
            _verifying ||
            _isLockedOut ||
            _navigatedToHome ||
            _enteredPin != nextPin) {
          return;
        }
        unawaited(_submitPin(store));
      });
    }
  }

  Future<void> _submitInitialSetup(VaultStore store, String pin) async {
    if (_verifying || pin.length < _minPinLength) return;
    setState(() {
      _verifying = true;
      _submittingInitialSetup = true;
      _errorMessage = null;
      _showErrorFlash = false;
    });
    try {
      final status = await store.setupVault(
        primaryPin: pin,
        enableBiometric: false,
      );
      if (!mounted) return;
      if (status.unlocked) {
        V3HapticsBridge.trigger('sparkle_charge');
        _navigateToVaultHome(
          store,
          promptBiometricAfterSetup:
              status.biometricAvailable && !status.biometricEnabled,
        );
        return;
      }
      _triggerErrorFeedback('开启隐私暗室失败，请重试');
    } on VaultException catch (error) {
      if (!mounted) return;
      _triggerErrorFeedback(
        DiagnosticLogService.describeStructuredError(error.code),
      );
    } catch (_) {
      if (!mounted) return;
      _triggerErrorFeedback('开启隐私暗室失败，请稍后重试');
    } finally {
      _submittingInitialSetup = false;
      if (mounted) {
        setState(() => _verifying = false);
      }
    }
  }

  void _resetInitialSetupStep() {
    if (_verifying) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _setupFirstPin = '';
      _enteredPin = '';
      _errorMessage = null;
      _showErrorFlash = false;
    });
  }

  void _backspace() {
    if (_verifying || _isLockedOut || _enteredPin.isEmpty) return;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _enteredPin = _enteredPin.substring(0, _enteredPin.length - 1);
      _errorMessage = null;
      _showErrorFlash = false;
    });
  }

  void _clearPin() {
    if (_verifying || _isLockedOut || _enteredPin.isEmpty) return;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _enteredPin = '';
      _errorMessage = null;
      _showErrorFlash = false;
    });
  }

  Future<void> _submitPin(VaultStore store) async {
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    if (_verifying || _isLockedOut || _enteredPin.length < _minPinLength) {
      return;
    }
    final candidate = _enteredPin;
    setState(() {
      _verifying = true;
      _errorMessage = null;
      _showErrorFlash = false;
    });
    try {
      final status = await store.unlockWithPin(candidate);
      if (!mounted) return;
      if (status.unlocked) {
        V3HapticsBridge.trigger('glass_switch');
        _navigateToVaultHome(store);
        return;
      }
      _triggerErrorFeedback('密码不正确，请重新输入');
    } on VaultException catch (error) {
      if (!mounted) return;
      if (error.isCooldown || error.lockoutRemainingMs > 0) {
        final ms = error.lockoutRemainingMs > 0
            ? error.lockoutRemainingMs
            : 30000;
        _startCooldown(ms);
        _triggerErrorFeedback('连续输错次数过多，请等待冷却结束');
      } else if (error.isWrongPin) {
        final remaining = error.remainingAttempts;
        final msg = (remaining != null && remaining > 0)
            ? '密码不正确，还可尝试 $remaining 次'
            : '密码不正确，请重新输入';
        _triggerErrorFeedback(msg);
      } else {
        _triggerErrorFeedback(
          DiagnosticLogService.describeStructuredError(error.code),
        );
      }
    } catch (_) {
      if (!mounted) return;
      _triggerErrorFeedback('验证失败，请稍后重试');
    } finally {
      if (mounted) {
        setState(() => _verifying = false);
      }
    }
  }

  void _scheduleAutoBiometricPrompt(VaultStore store) {
    if (!widget.autoPromptBiometric ||
        _autoBiometricTriggered ||
        _verifying ||
        _isLockedOut) {
      return;
    }
    _autoBiometricTriggered = true;
    _autoBiometricTimer?.cancel();
    _autoBiometricTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted || _navigatedToHome || _verifying || _isLockedOut) return;
      if (!store.isInitialized ||
          store.isUnlocked ||
          !store.biometricAvailable ||
          !store.biometricEnabled) {
        return;
      }
      if (ModalRoute.of(context)?.isCurrent != true) return;
      unawaited(_unlockWithBiometric(store));
    });
  }

  Future<void> _unlockWithBiometric(VaultStore store) async {
    if (_verifying || _isLockedOut) return;
    setState(() {
      _verifying = true;
      _errorMessage = null;
    });
    try {
      final status = await store.unlockWithBiometric(
        title: '解锁隐私暗室',
        subtitle: '验证指纹或面容以进入私密空间',
      );
      if (!mounted) return;
      if (status.unlocked) {
        V3HapticsBridge.trigger('glass_switch');
        _navigateToVaultHome(store);
      }
    } on VaultException catch (error) {
      if (!mounted) return;
      if (error.isCooldown || error.lockoutRemainingMs > 0) {
        _startCooldown(
          error.lockoutRemainingMs > 0 ? error.lockoutRemainingMs : 30000,
        );
        _triggerErrorFeedback('暗室正在安全冷却，请稍后再试');
      } else if (!error.isBiometricCancelled) {
        setState(() {
          _errorMessage = DiagnosticLogService.describeStructuredError(
            error.code,
          );
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorMessage = '生物识别验证失败，请使用数字密码解锁');
    } finally {
      if (mounted) {
        setState(() => _verifying = false);
      }
    }
  }

  Widget _buildTopBar(AdaptivePhotoTheme theme, {required bool compact}) {
    final pack = theme.pack;
    return SizedBox(
      height: compact ? 48 : 52,
      child: Row(
        children: <Widget>[
          GalleryBackButton(
            key: const Key('vault_gate_back_btn'),
            theme: theme,
            onTap: () => Navigator.of(context).maybePop(),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '隐私暗室',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: compact ? 16.5 : 18,
                letterSpacing: pack.titleLetterSpacing,
              ),
            ),
          ),
          const SizedBox(width: 52),
        ],
      ),
    );
  }

  Widget _buildUnavailableView(AdaptivePhotoTheme theme) {
    return Center(
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.lock_outline_rounded,
              size: 36,
              color: theme.textSecondary,
            ),
            const SizedBox(height: 12),
            Text(
              '隐私暗室服务暂不可用',
              textAlign: TextAlign.center,
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: 16,
              ),
            ),
            const SizedBox(height: 16),
            SpringPressable(
              onTap: () => Navigator.of(context).maybePop(),
              borderRadius: theme.photoRadius,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 11,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(theme.photoRadius),
                  color: theme.controlActiveBg,
                ),
                child: Text(
                  '返回',
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 14,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUnlockedRedirectView(
    VaultStore store,
    AdaptivePhotoTheme theme,
  ) {
    final pack = theme.pack;
    return Center(
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.lock_open_rounded, size: 36, color: theme.accent),
            const SizedBox(height: 12),
            Text(
              '暗室已解锁',
              style: ThemeTypography.sectionHeadingStyle(
                color: theme.textPrimary,
                fontSize: 17,
              ),
            ),
            const SizedBox(height: 16),
            SpringPressable(
              key: const Key('vault_gate_enter_btn'),
              onTap: () => _navigateToVaultHome(store),
              borderRadius: pack.photoRadius.clamp(12.0, 20.0),
              rippleColor: theme.accent,
              child: Container(
                constraints: const BoxConstraints(minHeight: 46),
                padding: const EdgeInsets.symmetric(
                  horizontal: 24,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(
                    pack.photoRadius.clamp(12.0, 20.0),
                  ),
                  color: theme.controlActiveBg,
                ),
                child: Text(
                  '进入隐私暗室',
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w500,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPinDots(
    AdaptivePhotoTheme theme, {
    required bool compact,
    required bool isInitialSetup,
  }) {
    final slotCount = (!isInitialSetup && _useLegacyPinLength)
        ? math.max(_defaultPinLength, _enteredPin.length).clamp(
            _defaultPinLength,
            _maxPinLength,
          )
        : _defaultPinLength;
    final dotSize = compact ? 11.0 : 13.0;
    final spacing = compact ? 10.0 : 13.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return AnimatedBuilder(
      animation: _shakeController,
      builder: (context, child) {
        final t = _shakeController.value;
        final dx = t == 0.0
            ? 0.0
            : math.sin(t * math.pi * 5.0) * (1.0 - t) * 11.0;
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: Wrap(
        key: const Key('vault_pin_dots'),
        alignment: WrapAlignment.center,
        spacing: spacing,
        runSpacing: 8,
        children: List<Widget>.generate(slotCount, (index) {
          final filled = index < _enteredPin.length;
          final Color fillColor;
          final Color borderColor;
          if (_showErrorFlash) {
            fillColor = filled ? theme.dangerColor : Colors.transparent;
            borderColor = theme.dangerColor;
          } else if (filled) {
            fillColor = theme.accent;
            borderColor = theme.accent;
          } else {
            fillColor = Colors.transparent;
            borderColor = theme.textSecondary.withValues(alpha: 0.42);
          }
          return AnimatedContainer(
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 140),
            curve: Curves.easeOutCubic,
            width: dotSize,
            height: dotSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fillColor,
              border: Border.all(color: borderColor, width: 1.4),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildDigitKey({
    required String digit,
    required AdaptivePhotoTheme theme,
    required double height,
    required bool disabled,
    required VoidCallback onTap,
  }) {
    final pack = theme.pack;
    final radius = pack.photoRadius.clamp(12.0, 22.0);
    return Semantics(
      button: true,
      label: '数字 $digit',
      child: SpringPressable(
        key: Key('vault_pin_key_$digit'),
        onTap: disabled ? null : onTap,
        borderRadius: radius,
        rippleColor: theme.accent,
        enableHaptics: false,
        child: Container(
          height: height,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(radius),
            color: disabled
                ? theme.cardSurfaceBg.withValues(alpha: 0.5)
                : theme.cardSurfaceBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  digit,
                  style: ThemeTypography.numeralStyle(
                    color: disabled
                        ? theme.textSecondary.withValues(alpha: 0.45)
                        : theme.textPrimary,
                    fontSize: height < 50 ? 20 : 24,
                    fontWeight: FontWeight.w400,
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

  Widget _buildUtilityKey({
    Key? buttonKey,
    required IconData icon,
    required String semanticLabel,
    required AdaptivePhotoTheme theme,
    required double height,
    required bool disabled,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    bool accentHighlight = false,
  }) {
    final pack = theme.pack;
    final radius = pack.photoRadius.clamp(12.0, 22.0);
    final Color fgColor;
    if (disabled) {
      fgColor = theme.textSecondary.withValues(alpha: 0.35);
    } else if (accentHighlight) {
      fgColor = theme.accent;
    } else {
      fgColor = theme.textPrimary;
    }

    Widget buttonBody = Container(
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: accentHighlight && !disabled
            ? theme.accentSoft
            : theme.surfaceSecondary.withValues(alpha: disabled ? 0.45 : 0.85),
        border: Border.all(
          color: accentHighlight && !disabled
              ? theme.accent.withValues(alpha: 0.35)
              : theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Center(
        child: Icon(icon, size: height < 50 ? 20 : 23, color: fgColor),
      ),
    );

    if (onLongPress != null) {
      buttonBody = GestureDetector(
        onLongPress: disabled ? null : onLongPress,
        child: buttonBody,
      );
    }

    return Semantics(
      button: true,
      label: semanticLabel,
      child: SpringPressable(
        key: buttonKey,
        onTap: disabled ? null : onTap,
        borderRadius: radius,
        rippleColor: theme.accent,
        enableHaptics: false,
        child: buttonBody,
      ),
    );
  }

  Widget _buildKeypadView(
    VaultStore store,
    AdaptivePhotoTheme theme,
    AppWindowSpec spec,
    BoxConstraints constraints, {
    required bool useSplitLayout,
    required bool isInitialSetup,
  }) {
    final pack = theme.pack;
    final bool compactSplit =
        useSplitLayout && (spec.isCompactHeight || constraints.maxHeight < 420);
    final compact =
        !useSplitLayout &&
        (constraints.maxHeight < 600 || constraints.maxWidth <= 350);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final tight =
        compactSplit || (!useSplitLayout && (compact || textScale >= 1.35));

    final double keyGap = compactSplit ? 6.0 : (tight ? 7.0 : 10.0);
    final double submitGap = compactSplit ? 8.0 : (tight ? 10.0 : 14.0);
    final double submitMinHeight = compactSplit ? 38.0 : (tight ? 44.0 : 48.0);
    final double splitOuterVertPad = compactSplit ? 12.0 : 32.0;
    final double splitCardVertPad = compactSplit ? 20.0 : 40.0;
    final double headerReserve = tight ? 116.0 : 186.0;
    final double submitReserve = isInitialSetup
        ? (tight ? 38.0 : 48.0)
        : (tight ? 74.0 : 96.0);
    final double keypadAvail = useSplitLayout
        ? math.max(
            148.0,
            constraints.maxHeight -
                splitOuterVertPad -
                splitCardVertPad -
                (isInitialSetup ? 28.0 : submitMinHeight + submitGap),
          )
        : (constraints.maxHeight - headerReserve - submitReserve);
    final double keyHeight = ((keypadAvail - keyGap * 3) / 4).clamp(
      compactSplit ? 36.0 : 44.0,
      compactSplit
          ? 48.0
          : (useSplitLayout ? 58.0 : (tight ? 52.0 : 62.0)),
    );

    final bool showBiometric =
        !isInitialSetup && store.biometricAvailable && store.biometricEnabled;
    final bool inputDisabled = _verifying || _isLockedOut;
    final bool canSubmit =
        !inputDisabled && _enteredPin.length >= _minPinLength;
    final bool isSetupConfirmStep = isInitialSetup && _setupFirstPin.isNotEmpty;

    final String headingTitle = isInitialSetup
        ? (isSetupConfirmStep ? '再次确认暗室密码' : '设置 6 位暗室密码')
        : '私密暗室解锁';

    final String statusText;
    final Color statusColor;
    if (_isLockedOut) {
      statusText = '请等待 $_cooldownRemainingSeconds 秒后再试';
      statusColor = theme.dangerColor;
    } else if (_errorMessage != null) {
      statusText = _errorMessage!;
      statusColor = theme.dangerColor;
    } else if (_verifying) {
      statusText = isInitialSetup ? '正在开启隐私暗室…' : '正在验证身份…';
      statusColor = theme.accent;
    } else if (isInitialSetup) {
      statusText = isSetupConfirmStep
          ? '请再输一遍，输满 6 位自动开启并进入暗室'
          : '仅保存在本机，输满 6 位自动进入下一步';
      statusColor = theme.textSecondary;
    } else {
      statusText = _useLegacyPinLength
          ? '请输入 4–8 位旧密码后点击确认进入'
          : '请输入 6 位暗室密码，输满自动解锁';
      statusColor = theme.textSecondary;
    }

    void tapDigit(String digit) =>
        _appendDigit(digit, store: store, isInitialSetup: isInitialSetup);

    Widget buildKeypadRowsAndSubmit() {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // 第 1 行：1 2 3
          Row(
            children: <Widget>[
              Expanded(
                child: _buildDigitKey(
                  digit: '1',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('1'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '2',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('2'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '3',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('3'),
                ),
              ),
            ],
          ),
          SizedBox(height: keyGap),
          // 第 2 行：4 5 6
          Row(
            children: <Widget>[
              Expanded(
                child: _buildDigitKey(
                  digit: '4',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('4'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '5',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('5'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '6',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('6'),
                ),
              ),
            ],
          ),
          SizedBox(height: keyGap),
          // 第 3 行：7 8 9
          Row(
            children: <Widget>[
              Expanded(
                child: _buildDigitKey(
                  digit: '7',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('7'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '8',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('8'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '9',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('9'),
                ),
              ),
            ],
          ),
          SizedBox(height: keyGap),
          // 第 4 行：生物识别(可选)/清空 | 0 | 退格
          Row(
            children: <Widget>[
              Expanded(
                child: showBiometric
                    ? _buildUtilityKey(
                        buttonKey: const Key('vault_pin_biometric'),
                        icon: Icons.fingerprint_rounded,
                        semanticLabel: '使用生物识别解锁',
                        theme: theme,
                        height: keyHeight,
                        disabled: inputDisabled,
                        accentHighlight: true,
                        onTap: () => unawaited(_unlockWithBiometric(store)),
                      )
                    : _buildUtilityKey(
                        icon: Icons.refresh_rounded,
                        semanticLabel: '清空已输入密码',
                        theme: theme,
                        height: keyHeight,
                        disabled: inputDisabled || _enteredPin.isEmpty,
                        onTap: _clearPin,
                      ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '0',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                  onTap: () => tapDigit('0'),
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildUtilityKey(
                  buttonKey: const Key('vault_pin_backspace'),
                  icon: Icons.backspace_outlined,
                  semanticLabel: '删除一位数字',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled || _enteredPin.isEmpty,
                  onTap: _backspace,
                  onLongPress: _clearPin,
                ),
              ),
            ],
          ),
          if (isInitialSetup) ...<Widget>[
            if (isSetupConfirmStep) ...<Widget>[
              SizedBox(height: compactSplit ? 6 : 8),
              Center(
                child: TextButton(
                  key: const Key('vault_gate_setup_reset_btn'),
                  onPressed: _verifying ? null : _resetInitialSetupStep,
                  child: Text(
                    '返回重新设置密码',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 12.2,
                    ),
                  ),
                ),
              ),
            ],
          ] else ...<Widget>[
            SizedBox(height: submitGap),
            Semantics(
              button: true,
              label: '确认解锁暗室',
              child: SpringPressable(
                key: const Key('vault_pin_submit'),
                onTap: canSubmit ? () => unawaited(_submitPin(store)) : null,
                borderRadius: pack.photoRadius.clamp(12.0, 20.0),
                rippleColor: theme.accent,
                feedbackStyle: SpringFeedbackStyle.ritual,
                child: Container(
                  constraints: BoxConstraints(minHeight: submitMinHeight),
                  padding: EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: compactSplit ? 7 : 10,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(
                      pack.photoRadius.clamp(12.0, 20.0),
                    ),
                    color: canSubmit
                        ? theme.controlActiveBg
                        : theme.surfaceSecondary,
                    border: Border.all(
                      color: canSubmit
                          ? theme.controlActiveBg
                          : theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Center(
                    child: _verifying
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: canSubmit
                                  ? theme.controlActiveFg
                                  : theme.textSecondary,
                            ),
                          )
                        : Text(
                            _isLockedOut
                                ? '冷却中（${_cooldownRemainingSeconds}s）'
                                : '确认进入',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: canSubmit
                                  ? theme.controlActiveFg
                                  : theme.textSecondary.withValues(alpha: 0.65),
                              fontSize: 14.5,
                              fontWeight: FontWeight.w500,
                              height: 1.2,
                            ).copyWith(
                              fontFeatures: ThemeTypography.tabularFigures,
                            ),
                          ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 2),
            Center(
              child: TextButton(
                key: const Key('vault_gate_legacy_len_btn'),
                onPressed: inputDisabled
                    ? null
                    : () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _useLegacyPinLength = !_useLegacyPinLength;
                          _enteredPin = '';
                          _errorMessage = null;
                        });
                      },
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  _useLegacyPinLength
                      ? '切回 6 位自动解锁'
                      : '旧版 7–8 位密码？点击切换',
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary.withValues(alpha: 0.78),
                    fontSize: 11.4,
                  ),
                ),
              ),
            ),
          ],
        ],
      );
    }

    if (useSplitLayout) {
      final double hPad = compactSplit ? 16.0 : 28.0;
      final double vTop = compactSplit ? 4.0 : 12.0;
      final double vBottom = compactSplit ? 8.0 : 20.0;
      final double splitGap = compactSplit ? 14.0 : 24.0;
      return SingleChildScrollView(
        physics: const BouncingScrollPhysics(),
        padding: EdgeInsets.fromLTRB(hPad, vTop, hPad, vBottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(0.0, constraints.maxHeight - vTop - vBottom),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.min(820.0, spec.contentMaxWidth),
              ),
              child: IntrinsicHeight(
                child: Row(
                  key: const Key('vault_gate_tablet_landscape_split'),
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      flex: 46,
                      child: OpticalSurfaceCard(
                        theme: theme,
                        color: theme.cardSurfaceBg,
                        borderRadius: compactSplit ? 20 : 24,
                        elevation: 0.8,
                        padding: compactSplit
                            ? const EdgeInsets.fromLTRB(16, 14, 16, 14)
                            : const EdgeInsets.fromLTRB(24, 24, 24, 24),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            Container(
                              width: compactSplit ? 42 : 58,
                              height: compactSplit ? 42 : 58,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.accentSoft,
                                border: Border.all(
                                  color: theme.accent.withValues(alpha: 0.32),
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Icon(
                                _isLockedOut
                                    ? Icons.timer_outlined
                                    : Icons.lock_outline_rounded,
                                size: compactSplit ? 20 : 25,
                                color: _isLockedOut
                                    ? theme.dangerColor
                                    : theme.accent,
                              ),
                            ),
                            SizedBox(height: compactSplit ? 8 : 14),
                            Text(
                              headingTitle,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.titleStyle(
                                color: theme.textPrimary,
                                fontSize: compactSplit ? 17.0 : 21.0,
                                letterSpacing: pack.titleLetterSpacing * 0.7,
                              ),
                            ),
                            SizedBox(height: compactSplit ? 4 : 8),
                            Text(
                              statusText,
                              key: Key(
                                _isLockedOut
                                    ? 'vault_gate_cooldown_text'
                                    : 'vault_gate_status_text',
                              ),
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: statusColor,
                                fontSize: compactSplit ? 11.8 : 13,
                                fontWeight:
                                    _isLockedOut || _errorMessage != null
                                        ? FontWeight.w500
                                        : FontWeight.w400,
                              ),
                            ),
                            SizedBox(height: compactSplit ? 12 : 20),
                            _buildPinDots(
                              theme,
                              compact: compactSplit,
                              isInitialSetup: isInitialSetup,
                            ),
                            SizedBox(height: compactSplit ? 10 : 18),
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: compactSplit ? 10 : 12,
                                vertical: compactSplit ? 5 : 7,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(12),
                                color: theme.surfaceSecondary,
                                border: Border.all(
                                  color: theme.cardBorderColor,
                                  width: theme.cardBorderWidth,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.verified_user_outlined,
                                    size: compactSplit ? 13 : 14,
                                    color: theme.accent,
                                  ),
                                  const SizedBox(width: 6),
                                  Flexible(
                                    child: Text(
                                      isInitialSetup
                                          ? '离开应用自动上锁 · 随时可在暗室内开启指纹'
                                          : '本机加密隔离 · 离开应用自动上锁',
                                      maxLines: compactSplit ? 1 : 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textSecondary,
                                        fontSize: compactSplit ? 10.6 : 11.4,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(width: splitGap),
                    Expanded(
                      flex: 54,
                      child: OpticalSurfaceCard(
                        key: const Key('vault_keypad_stage'),
                        theme: theme,
                        color: theme.cardSurfaceBg,
                        borderRadius: compactSplit ? 20 : 24,
                        elevation: 0.85,
                        padding: compactSplit
                            ? const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              )
                            : const EdgeInsets.fromLTRB(20, 20, 20, 20),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[buildKeypadRowsAndSubmit()],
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
    }

    final double vTop = tight ? 4.0 : 12.0;
    final double vBottom = tight ? 10.0 : 20.0;
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        tight ? 16 : 24,
        vTop,
        tight ? 16 : 24,
        vBottom,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: math.max(0.0, constraints.maxHeight - vTop - vBottom),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: spec.isTabletDevice ? 400.0 : 340.0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (!tight) ...<Widget>[
                  Center(
                    child: Container(
                      width: 50,
                      height: 50,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.accentSoft,
                        border: Border.all(
                          color: theme.accent.withValues(alpha: 0.3),
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Icon(
                        _isLockedOut
                            ? Icons.timer_outlined
                            : Icons.lock_outline_rounded,
                        size: 22,
                        color: _isLockedOut ? theme.dangerColor : theme.accent,
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (isInitialSetup) ...<Widget>[
                  Text(
                    headingTitle,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: tight ? 16.5 : 19.0,
                      letterSpacing: pack.titleLetterSpacing * 0.6,
                    ),
                  ),
                  const SizedBox(height: 4),
                ],
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  child: Text(
                    statusText,
                    key: Key(
                      _isLockedOut
                          ? 'vault_gate_cooldown_text'
                          : 'vault_gate_status_text',
                    ),
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: statusColor,
                      fontSize: tight ? 12.2 : 13,
                      fontWeight: _isLockedOut || _errorMessage != null
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ),
                  ),
                ),
                SizedBox(height: tight ? 10 : 16),
                _buildPinDots(
                  theme,
                  compact: tight,
                  isInitialSetup: isInitialSetup,
                ),
                SizedBox(height: tight ? 12 : 20),
                KeyedSubtree(
                  key: const Key('vault_keypad_stage'),
                  child: buildKeypadRowsAndSubmit(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = _currentTheme();
    final store = _boundVaultStore;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: theme.statusBarIconBrightness,
        systemNavigationBarColor: theme.canvasBase,
        systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
      ),
      child: Scaffold(
        key: const Key('vault_gate_page'),
        backgroundColor: theme.canvasBase,
        body: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            SurfaceTextureLayer(theme: theme),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final spec = AppWindowSpec.of(context);
                  final bool isTablet = spec.isTabletDevice;
                  // 涵盖 560..679dp 手机横屏，避免退回竖排截断提交区。
                  final bool useSplitLayout =
                      spec.useCompactSplit || spec.isPhoneLandscape;
                  final compact =
                      spec.isCompactHeight ||
                      (!useSplitLayout &&
                          (constraints.maxHeight < 600 ||
                              constraints.maxWidth <= 350));
                  final double topBarHeight = compact ? 48.0 : 52.0;
                  final double topBarVertPad = compact ? 0.0 : 4.0;
                  final bodyHeight = math.max(
                    0.0,
                    constraints.maxHeight - topBarHeight - topBarVertPad,
                  );
                  final bodyConstraints = BoxConstraints(
                    maxWidth: constraints.maxWidth,
                    maxHeight: bodyHeight,
                  );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: isTablet
                              ? math.max(4.0, spec.horizontalPadding - 5.0)
                              : (compact ? 8 : 12),
                          vertical: compact ? 0 : 2,
                        ),
                        child: _buildTopBar(theme, compact: compact),
                      ),
                      Expanded(
                        child: store == null
                            ? _buildUnavailableView(theme)
                            : store.isUnlocked
                            ? _buildUnlockedRedirectView(store, theme)
                            : _buildKeypadView(
                                store,
                                theme,
                                spec,
                                bodyConstraints,
                                useSplitLayout: useSplitLayout,
                                isInitialSetup: !store.isInitialized,
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
