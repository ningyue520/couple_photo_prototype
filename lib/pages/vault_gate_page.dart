import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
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
import '../widgets/expandable_otp_capsule.dart';
import '../widgets/fluted_glass_veil_background.dart';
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
    with WidgetsBindingObserver {
  static const int _minPinLength = 4;
  static const int _defaultPinLength = 6;
  static const int _maxPinLength = 8;
  static int _secureTokenSeq = 0;

  late final String _transientScreenSecureToken =
      'vault_gate_${++_secureTokenSeq}';

  VaultStore? _boundVaultStore;
  VaultStore? _transientSecureStore;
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
  bool _showErrorCapsule = false;
  bool _showErrorFlash = false;
  bool _veilDismissed = false;
  bool _unlockSucceeded = false;
  String? _errorMessage;

  int _cooldownRemainingMs = 0;
  int? _cooldownEndsAtMs;
  Timer? _cooldownTimer;
  Timer? _autoSubmitTimer;
  Timer? _errorCapsuleTimer;
  Timer? _errorFlashTimer;

  bool get _isLockedOut => _cooldownRemainingMs > 0;
  int get _cooldownRemainingSeconds =>
      _cooldownRemainingMs <= 0 ? 0 : (_cooldownRemainingMs / 1000).ceil();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.libraryStore.addListener(_onStoreChanged);
    _syncTransientScreenSecure(widget.vaultStore);
    _startFaceDownMonitor();
  }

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

  void _clearErrorFeedbackTimers() {
    _errorCapsuleTimer?.cancel();
    _errorCapsuleTimer = null;
    _errorFlashTimer?.cancel();
    _errorFlashTimer = null;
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
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _clearErrorFeedbackTimers();
    setState(() {
      _enteredPin = '';
      _setupFirstPin = '';
      _errorMessage = null;
      _showErrorCapsule = false;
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _autoBiometricTimer?.cancel();
      _autoBiometricTimer = null;
      _autoSubmitTimer?.cancel();
      _autoSubmitTimer = null;
      _clearErrorFeedbackTimers();
      if (_enteredPin.isNotEmpty ||
          _setupFirstPin.isNotEmpty ||
          _showErrorCapsule ||
          _showErrorFlash) {
        if (mounted) {
          setState(() {
            _enteredPin = '';
            _setupFirstPin = '';
            _showErrorCapsule = false;
            _showErrorFlash = false;
          });
        } else {
          _enteredPin = '';
          _setupFirstPin = '';
          _showErrorCapsule = false;
          _showErrorFlash = false;
        }
      }
    } else if (state == AppLifecycleState.resumed) {
      final store = _boundVaultStore;
      if (store == null || _navigatedToHome) return;
      unawaited(
        store
            .refreshStatus()
            .then<void>((status) {
              if (!mounted) return;
              if (status.unlocked) {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  _navigateToVaultHome(store);
                }
              } else if (status.lockoutRemainingMs > 0) {
                _startCooldown(status.lockoutRemainingMs);
              } else if (_isLockedOut) {
                _stopCooldown();
              }
            })
            .catchError((Object _) {}),
      );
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
    _syncTransientScreenSecure(resolved);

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
      _syncTransientScreenSecure(nextStore);
    }
    if (!identical(oldWidget.gravityZListenable, widget.gravityZListenable) ||
        oldWidget.faceDownHoldDuration != widget.faceDownHoldDuration) {
      _startFaceDownMonitor();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.libraryStore.removeListener(_onStoreChanged);
    _boundVaultStore?.removeListener(_onVaultStoreChanged);
    _syncTransientScreenSecure(null);
    _faceDownMonitor?.stop();
    _faceDownMonitor = null;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _autoBiometricTimer?.cancel();
    _autoBiometricTimer = null;
    _clearErrorFeedbackTimers();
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
    _clearErrorFeedbackTimers();
    _cooldownEndsAtMs = null;
    if (!mounted) return;
    setState(() {
      _cooldownRemainingMs = 0;
      _errorMessage = null;
      _showErrorCapsule = false;
      _showErrorFlash = false;
    });
  }

  void _triggerErrorFeedback(String message) {
    V3HapticsBridge.trigger('magnetic_snap');
    final reduceMotion = AppMotion.reduceMotionOf(context);
    _clearErrorFeedbackTimers();
    setState(() {
      _errorMessage = message;
      _showErrorCapsule = !reduceMotion;
      _showErrorFlash = true;
      _enteredPin = '';
    });
    if (!reduceMotion) {
      _errorCapsuleTimer = Timer(const Duration(milliseconds: 540), () {
        _errorCapsuleTimer = null;
        if (!mounted || !_showErrorCapsule) return;
        setState(() => _showErrorCapsule = false);
      });
    }
    _errorFlashTimer = Timer(const Duration(milliseconds: 1600), () {
      _errorFlashTimer = null;
      if (!mounted || !_showErrorFlash) return;
      setState(() => _showErrorFlash = false);
    });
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
    _clearErrorFeedbackTimers();
    if (!_veilDismissed || !_unlockSucceeded) {
      setState(() {
        _veilDismissed = true;
        _unlockSucceeded = true;
      });
    }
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
            : const Duration(milliseconds: 220),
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
    _clearErrorFeedbackTimers();
    final nextPin = '$_enteredPin$digit';
    setState(() {
      _enteredPin = nextPin;
      _errorMessage = null;
      _showErrorCapsule = false;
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
            _showErrorCapsule = false;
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
    _clearErrorFeedbackTimers();
    setState(() {
      _verifying = true;
      _submittingInitialSetup = true;
      _errorMessage = null;
      _showErrorCapsule = false;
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
    _clearErrorFeedbackTimers();
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _setupFirstPin = '';
      _enteredPin = '';
      _errorMessage = null;
      _showErrorCapsule = false;
      _showErrorFlash = false;
    });
  }

  void _backspace() {
    if (_verifying || _isLockedOut || _enteredPin.isEmpty) return;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _clearErrorFeedbackTimers();
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _enteredPin = _enteredPin.substring(0, _enteredPin.length - 1);
      _errorMessage = null;
      _showErrorCapsule = false;
      _showErrorFlash = false;
    });
  }

  void _clearPin() {
    if (_verifying || _isLockedOut || _enteredPin.isEmpty) return;
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    _clearErrorFeedbackTimers();
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _enteredPin = '';
      _errorMessage = null;
      _showErrorCapsule = false;
      _showErrorFlash = false;
    });
  }

  Future<void> _submitPin(VaultStore store) async {
    _autoSubmitTimer?.cancel();
    _autoSubmitTimer = null;
    if (_verifying || _isLockedOut || _enteredPin.length < _minPinLength) {
      return;
    }
    _clearErrorFeedbackTimers();
    final candidate = _enteredPin;
    setState(() {
      _verifying = true;
      _errorMessage = null;
      _showErrorCapsule = false;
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

  /// 在长虹呼吸玻璃之上为文字叠加极轻微距柔影，守护全 6 套深浅主题 WCAG AA/AAA 可读性。
  List<Shadow> _glassTextShadows(AdaptivePhotoTheme theme) {
    return theme.isLight
        ? <Shadow>[
            Shadow(
              color: theme.onScrim.withValues(alpha: 0.60),
              blurRadius: 8,
              offset: const Offset(0, 1),
            ),
          ]
        : <Shadow>[
            Shadow(
              color: theme.opticalShadowInk.withValues(alpha: 0.34),
              blurRadius: 10,
              offset: const Offset(0, 1),
            ),
          ];
  }

  /// 顶栏返回钮与「仅本地 · 0 同步」微丸统一的轻透玻璃填充色。
  Color _glassPillFill(AdaptivePhotoTheme theme, {bool elevated = false}) {
    if (theme.isLight) {
      return theme.onScrim.withValues(alpha: elevated ? 0.62 : 0.54);
    }
    return theme.onScrim.withValues(alpha: elevated ? 0.12 : 0.09);
  }

  /// 顶栏返回钮、微丸与玻璃圆键统一的极细高光描边色。
  Color _glassPillBorder(AdaptivePhotoTheme theme, {bool disabled = false}) {
    if (theme.isLight) {
      return theme.textPrimary.withValues(alpha: disabled ? 0.06 : 0.13);
    }
    return theme.onScrim.withValues(alpha: disabled ? 0.07 : 0.17);
  }

  Widget _buildGlassBackButton(AdaptivePhotoTheme theme) {
    final bool busy = _verifying || _submittingInitialSetup;
    final Color iconColor = busy
        ? theme.textSecondary.withValues(alpha: 0.45)
        : theme.textPrimary;
    return Semantics(
      button: true,
      enabled: !busy,
      label: '返回',
      child: Tooltip(
        message: '返回',
        child: SpringPressable(
          key: const Key('vault_gate_back_btn'),
          onTap: busy
              ? null
              : () {
                  if (ModalRoute.of(context)?.isCurrent != true) return;
                  Navigator.of(context).maybePop();
                },
          borderRadius: 24.0,
          rippleColor: theme.accent,
          child: SizedBox(
            width: 48.0,
            height: 48.0,
            child: Center(
              child: OpticalRimOverlay(
                theme: theme,
                borderRadius: 19.0,
                strokeWidth: 0.7,
                enabled: !busy,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _glassPillFill(theme),
                    border: Border.all(
                      color: _glassPillBorder(theme, disabled: busy),
                      width: 0.7,
                    ),
                  ),
                  child: SizedBox(
                    width: 38.0,
                    height: 38.0,
                    child: Center(
                      child: Icon(
                        Icons.arrow_back_ios_new_rounded,
                        size: 16.5,
                        color: iconColor,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGlassLockEmblem(
    AdaptivePhotoTheme theme, {
    required double size,
  }) {
    final bool lockedOut = _isLockedOut;
    final double outerRadius = (size * 0.28).clamp(11.0, 18.0);
    final double innerInset = size < 46 ? 4.0 : 5.5;
    final double innerRadius = math.max(6.0, outerRadius - innerInset * 0.85);
    final Color fg = lockedOut ? theme.dangerColor : theme.textPrimary;
    final Color outerBorder = lockedOut
        ? theme.dangerColor.withValues(alpha: 0.55)
        : (theme.isLight
              ? theme.textPrimary.withValues(alpha: 0.20)
              : theme.onScrim.withValues(alpha: 0.28));
    final Color innerBorder = lockedOut
        ? theme.dangerColor.withValues(alpha: 0.30)
        : (theme.isLight
              ? theme.textPrimary.withValues(alpha: 0.11)
              : theme.onScrim.withValues(alpha: 0.16));

    return OpticalRimOverlay(
      theme: theme,
      borderRadius: outerRadius,
      strokeWidth: 0.75,
      child: Container(
        width: size,
        height: size,
        padding: EdgeInsets.all(innerInset),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(outerRadius),
          color: theme.isLight
              ? theme.onScrim.withValues(alpha: 0.44)
              : theme.onScrim.withValues(alpha: 0.06),
          border: Border.all(color: outerBorder, width: 0.9),
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(innerRadius),
            border: Border.all(color: innerBorder, width: 0.7),
          ),
          child: Center(
            child: Icon(
              lockedOut ? Icons.timer_outlined : Icons.lock_outline_rounded,
              size: (size * 0.42).clamp(18.0, 26.0),
              color: fg,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    AdaptivePhotoTheme theme, {
    required bool compact,
    required double maxWidth,
  }) {
    final pack = theme.pack;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final showLocalBadge = !compact && maxWidth >= 360 && textScale < 1.3;
    final bool centerTitleWithBadge = showLocalBadge && maxWidth >= 460;
    final Color titleColor = theme.textPrimary;
    final Color badgeInk = theme.textPrimary;

    final Widget titleWidget = Text(
      '隐私暗室',
      textAlign: (!showLocalBadge || centerTitleWithBadge)
          ? TextAlign.center
          : TextAlign.left,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: ThemeTypography.sectionHeadingStyle(
        color: titleColor,
        fontSize: compact ? 16.5 : 17.5,
        letterSpacing: pack.titleLetterSpacing,
      ).copyWith(shadows: _glassTextShadows(theme)),
    );

    final Widget localBadge = OpticalRimOverlay(
      theme: theme,
      borderRadius: 999,
      strokeWidth: 0.65,
      child: Container(
        key: const Key('vault_gate_local_only_badge'),
        constraints: BoxConstraints(
          maxWidth: centerTitleWithBadge ? 144 : 136,
        ),
        padding: const EdgeInsets.symmetric(
          horizontal: 11,
          vertical: 6.5,
        ),
        decoration: BoxDecoration(
          color: _glassPillFill(theme),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: _glassPillBorder(theme),
            width: 0.7,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.verified_user_outlined,
              size: 13.5,
              color: theme.accent,
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                '仅本地 · 0 同步',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: badgeInk,
                  fontSize: 11.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );

    return SizedBox(
      height: compact ? 48 : 52,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          _buildGlassBackButton(theme),
          if (!showLocalBadge) ...<Widget>[
            const SizedBox(width: 6),
            Expanded(child: titleWidget),
            const SizedBox(width: 54),
          ] else if (centerTitleWithBadge) ...<Widget>[
            const SizedBox(width: 96),
            Expanded(child: titleWidget),
            SizedBox(
              width: 144,
              child: Align(
                alignment: Alignment.centerRight,
                child: localBadge,
              ),
            ),
          ] else ...<Widget>[
            const SizedBox(width: 6),
            Expanded(child: titleWidget),
            const SizedBox(width: 8),
            localBadge,
          ],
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
              ).copyWith(shadows: _glassTextShadows(theme)),
            ),
            const SizedBox(height: 16),
            SpringPressable(
              onTap: () {
                if (ModalRoute.of(context)?.isCurrent != true) return;
                Navigator.of(context).maybePop();
              },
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
              ).copyWith(shadows: _glassTextShadows(theme)),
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

  OtpCapsulePhase _currentPinCapsulePhase() {
    if (_unlockSucceeded) return OtpCapsulePhase.verified;
    if (_verifying) return OtpCapsulePhase.verifying;
    if (_showErrorCapsule && _enteredPin.isEmpty) return OtpCapsulePhase.error;
    return OtpCapsulePhase.input;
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
    final capsulePhase = _currentPinCapsulePhase();
    final verifyingLabel = isInitialSetup ? '正在加密创建…' : '正在验证暗室密码…';

    return ExpandableOtpCapsule(
      key: const Key('vault_pin_otp_capsule'),
      theme: theme,
      length: slotCount,
      slotStyle: OtpCapsuleSlotStyle.dots,
      phase: capsulePhase,
      value: _enteredPin,
      readOnly: true,
      digitsOnly: true,
      compact: compact,
      framelessInput: true,
      showPasteButton: false,
      errorHighlightSlots: _showErrorFlash,
      verifyingText: verifyingLabel,
      verifiedText: '暗室已解锁',
      errorText: '密码有误，请重输',
      semanticsLabel: '已输入 ${_enteredPin.length} 位暗室密码',
      slotsKey: const Key('vault_pin_dots'),
      statusPillKey: const Key('vault_pin_status_capsule'),
    );
  }

  Widget _buildDigitKey({
    required String digit,
    required AdaptivePhotoTheme theme,
    required double diameter,
    required bool disabled,
    required VoidCallback onTap,
  }) {
    final double radius = diameter * 0.5;
    final Color fillColor = theme.isLight
        ? theme.onScrim.withValues(alpha: disabled ? 0.28 : 0.52)
        : theme.onScrim.withValues(alpha: disabled ? 0.035 : 0.08);
    final Color borderColor = _glassPillBorder(theme, disabled: disabled);
    final Color textColor = disabled
        ? (theme.isLight
              ? theme.textSecondary.withValues(alpha: 0.40)
              : theme.onScrim.withValues(alpha: 0.30))
        : theme.textPrimary;

    return Semantics(
      button: true,
      label: '数字 $digit',
      child: SpringPressable(
        key: Key('vault_pin_key_$digit'),
        onTap: disabled ? null : onTap,
        borderRadius: radius,
        rippleColor: theme.accent,
        enableHaptics: false,
        child: OpticalRimOverlay(
          theme: theme,
          borderRadius: radius,
          strokeWidth: 0.7,
          enabled: !disabled,
          child: Container(
            width: diameter,
            height: diameter,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fillColor,
              border: Border.all(color: borderColor, width: 0.7),
            ),
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(4),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    digit,
                    style: ThemeTypography.numeralStyle(
                      color: textColor,
                      fontSize: diameter < 46 ? 19 : (diameter < 56 ? 22 : 25),
                      fontWeight: FontWeight.w400,
                      height: 1.0,
                    ).copyWith(shadows: _glassTextShadows(theme)),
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
    required double diameter,
    required bool disabled,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
    bool accentHighlight = false,
  }) {
    final double radius = diameter * 0.5;
    final Color fgColor;
    if (disabled) {
      fgColor = theme.isLight
          ? theme.textSecondary.withValues(alpha: 0.34)
          : theme.onScrim.withValues(alpha: 0.26);
    } else if (accentHighlight) {
      fgColor = theme.accent;
    } else {
      fgColor = theme.textPrimary;
    }

    final Color fillColor;
    final Color borderColor;
    if (accentHighlight && !disabled) {
      fillColor = theme.isLight
          ? theme.onScrim.withValues(alpha: 0.62)
          : theme.accent.withValues(alpha: 0.16);
      borderColor = theme.isLight
          ? theme.accent.withValues(alpha: 0.34)
          : theme.accent.withValues(alpha: 0.38);
    } else {
      fillColor = theme.isLight
          ? theme.onScrim.withValues(alpha: disabled ? 0.22 : 0.38)
          : theme.onScrim.withValues(alpha: disabled ? 0.025 : 0.055);
      borderColor = theme.isLight
          ? theme.textPrimary.withValues(alpha: disabled ? 0.05 : 0.10)
          : theme.onScrim.withValues(alpha: disabled ? 0.06 : 0.12);
    }

    Widget buttonBody = OpticalRimOverlay(
      theme: theme,
      borderRadius: radius,
      strokeWidth: 0.65,
      enabled: !disabled,
      child: Container(
        width: diameter,
        height: diameter,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: fillColor,
          border: Border.all(color: borderColor, width: 0.7),
        ),
        child: Center(
          child: Icon(
            icon,
            size: diameter < 46 ? 18.5 : (diameter < 56 ? 21 : 23),
            color: fgColor,
          ),
        ),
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
        useSplitLayout && (spec.isCompactHeight || constraints.maxHeight < 430);
    final compact =
        !useSplitLayout &&
        (constraints.maxHeight < 600 || constraints.maxWidth <= 350);
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final tight =
        compactSplit || (!useSplitLayout && (compact || textScale >= 1.35));

    final double rowGap = compactSplit
        ? (constraints.maxHeight < 330 ? 6.0 : 8.0)
        : (useSplitLayout ? 14.0 : (tight ? 8.0 : 14.0));
    final double colGap = compactSplit
        ? 10.0
        : (useSplitLayout ? 18.0 : (tight ? 14.0 : 20.0));
    final double submitGap = compactSplit ? 8.0 : (tight ? 10.0 : 18.0);
    final double submitMinHeight = compactSplit ? 40.0 : (tight ? 42.0 : 48.0);
    final double legacyReserve = compactSplit ? 26.0 : 34.0;

    final double splitOuterVertPad = compactSplit ? 8.0 : 28.0;
    final double splitStageMaxW = compactSplit
        ? math.min(248.0, math.max(176.0, constraints.maxWidth * 0.46))
        : 288.0;
    final double portraitStageMaxW = math.min(
      spec.isTabletDevice ? 320.0 : 292.0,
      math.max(196.0, constraints.maxWidth - (tight ? 32.0 : 48.0)),
    );
    final double keypadStageW = useSplitLayout
        ? splitStageMaxW
        : portraitStageMaxW;

    final double headerReserve = tight ? 124.0 : 206.0;
    final double submitReserve = isInitialSetup
        ? (compactSplit ? 24.0 : (tight ? 34.0 : 42.0))
        : (submitMinHeight + submitGap + legacyReserve);
    final double keypadAvailH = useSplitLayout
        ? math.max(
            144.0,
            constraints.maxHeight - splitOuterVertPad - submitReserve,
          )
        : math.max(168.0, constraints.maxHeight - headerReserve - submitReserve);

    final double maxDiameterByH = (keypadAvailH - rowGap * 3) / 4.0;
    final double maxDiameterByW = (keypadStageW - colGap * 2) / 3.0;
    final double keyDiameter = math
        .min(maxDiameterByH, maxDiameterByW)
        .clamp(
          compactSplit ? 40.0 : (tight ? 44.0 : 58.0),
          compactSplit
              ? 50.0
              : (useSplitLayout ? 64.0 : (tight ? 54.0 : 68.0)),
        );
    final double keypadGridWidth = keyDiameter * 3 + colGap * 2;

    final bool showBiometric =
        !isInitialSetup && store.biometricAvailable && store.biometricEnabled;
    final bool inputDisabled = _verifying || _isLockedOut;
    final bool canSubmit =
        !inputDisabled && _enteredPin.length >= _minPinLength;
    final bool useBiometricPrimaryCta =
        showBiometric && !inputDisabled && _enteredPin.isEmpty;
    final bool isSetupConfirmStep = isInitialSetup && _setupFirstPin.isNotEmpty;

    final String headingTitle = isInitialSetup
        ? (isSetupConfirmStep ? '再次确认暗室密码' : '设置 6 位暗室密码')
        : '私密暗室';

    final Color glassPrimaryInk = theme.textPrimary;
    final Color glassSecondaryInk = theme.isLight
        ? theme.textSecondary
        : theme.onScrim.withValues(alpha: 0.72);
    final List<Shadow> textShadows = _glassTextShadows(theme);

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
      statusColor = glassSecondaryInk;
    } else {
      statusText = _useLegacyPinLength
          ? '请输入 4–8 位旧密码后点击确认进入'
          : '请输入 6 位暗室密码，输满自动解锁';
      statusColor = glassSecondaryInk;
    }

    void tapDigit(String digit) =>
        _appendDigit(digit, store: store, isInitialSetup: isInitialSetup);

    Widget buildKeyRow(Widget a, Widget b, Widget c) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          a,
          SizedBox(width: colGap),
          b,
          SizedBox(width: colGap),
          c,
        ],
      );
    }

    Widget buildKeypadRowsAndSubmit() {
      final bool ctaHighlighted = canSubmit || useBiometricPrimaryCta;
      final Color ctaBg = ctaHighlighted
          ? (theme.isLight
                ? theme.controlActiveBg
                : theme.controlActiveBg.withValues(alpha: 0.92))
          : (theme.isLight
                ? theme.onScrim.withValues(alpha: 0.42)
                : theme.onScrim.withValues(alpha: 0.08));
      final Color ctaBorder = ctaHighlighted
          ? (theme.isLight
                ? theme.controlActiveBg
                : theme.onScrim.withValues(alpha: 0.36))
          : _glassPillBorder(theme, disabled: true);
      final Color ctaFg = ctaHighlighted
          ? theme.controlActiveFg
          : (theme.isLight
                ? theme.textSecondary.withValues(alpha: 0.65)
                : theme.onScrim.withValues(alpha: 0.56));
      final double submitPillWidth = math.min(
        keypadStageW,
        math.max(keypadGridWidth, compactSplit ? 168.0 : 216.0),
      );

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          // 第 1 行：1 2 3
          buildKeyRow(
            _buildDigitKey(
              digit: '1',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('1'),
            ),
            _buildDigitKey(
              digit: '2',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('2'),
            ),
            _buildDigitKey(
              digit: '3',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('3'),
            ),
          ),
          SizedBox(height: rowGap),
          // 第 2 行：4 5 6
          buildKeyRow(
            _buildDigitKey(
              digit: '4',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('4'),
            ),
            _buildDigitKey(
              digit: '5',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('5'),
            ),
            _buildDigitKey(
              digit: '6',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('6'),
            ),
          ),
          SizedBox(height: rowGap),
          // 第 3 行：7 8 9
          buildKeyRow(
            _buildDigitKey(
              digit: '7',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('7'),
            ),
            _buildDigitKey(
              digit: '8',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('8'),
            ),
            _buildDigitKey(
              digit: '9',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('9'),
            ),
          ),
          SizedBox(height: rowGap),
          // 第 4 行：生物识别(可选)/清空 | 0 | 退格
          buildKeyRow(
            showBiometric
                ? _buildUtilityKey(
                    buttonKey: const Key('vault_pin_biometric'),
                    icon: Icons.fingerprint_rounded,
                    semanticLabel: '使用生物识别解锁',
                    theme: theme,
                    diameter: keyDiameter,
                    disabled: inputDisabled,
                    accentHighlight: true,
                    onTap: () => unawaited(_unlockWithBiometric(store)),
                  )
                : _buildUtilityKey(
                    icon: Icons.refresh_rounded,
                    semanticLabel: '清空已输入密码',
                    theme: theme,
                    diameter: keyDiameter,
                    disabled: inputDisabled || _enteredPin.isEmpty,
                    onTap: _clearPin,
                  ),
            _buildDigitKey(
              digit: '0',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled,
              onTap: () => tapDigit('0'),
            ),
            _buildUtilityKey(
              buttonKey: const Key('vault_pin_backspace'),
              icon: Icons.backspace_outlined,
              semanticLabel: '删除一位数字',
              theme: theme,
              diameter: keyDiameter,
              disabled: inputDisabled || _enteredPin.isEmpty,
              onTap: _backspace,
              onLongPress: _clearPin,
            ),
          ),
          if (isInitialSetup) ...<Widget>[
            if (isSetupConfirmStep) ...<Widget>[
              SizedBox(height: compactSplit ? 4 : 10),
              Center(
                child: TextButton(
                  key: const Key('vault_gate_setup_reset_btn'),
                  onPressed: _verifying ? null : _resetInitialSetupStep,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    '返回重新设置密码',
                    style: ThemeTypography.metaStyle(
                      color: glassSecondaryInk,
                      fontSize: 12.2,
                    ).copyWith(shadows: textShadows),
                  ),
                ),
              ),
            ],
          ] else ...<Widget>[
            SizedBox(height: submitGap),
            SizedBox(
              width: submitPillWidth,
              child: Semantics(
                button: true,
                label: useBiometricPrimaryCta ? '使用指纹或面容解锁' : '确认解锁暗室',
                child: SpringPressable(
                  key: const Key('vault_pin_submit'),
                  onTap: canSubmit
                      ? () => unawaited(_submitPin(store))
                      : (useBiometricPrimaryCta
                            ? () => unawaited(_unlockWithBiometric(store))
                            : null),
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  feedbackStyle: SpringFeedbackStyle.ritual,
                  child: OpticalRimOverlay(
                    theme: theme,
                    borderRadius: 999,
                    strokeWidth: 0.7,
                    enabled: !ctaHighlighted,
                    child: Container(
                      constraints: BoxConstraints(minHeight: submitMinHeight),
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: compactSplit ? 6 : 10,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: ctaBg,
                        border: Border.all(color: ctaBorder, width: 0.7),
                      ),
                      child: Center(
                        child: _verifying
                            ? SizedBox(
                                width: 17,
                                height: 17,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: ctaFg,
                                ),
                              )
                            : Text(
                                _isLockedOut
                                    ? '冷却中（${_cooldownRemainingSeconds}s）'
                                    : (useBiometricPrimaryCta
                                          ? '使用指纹或面容解锁'
                                          : '确认进入'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: ctaFg,
                                  fontSize: compactSplit ? 13.0 : 14.2,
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
              ),
            ),
            SizedBox(height: compactSplit ? 2 : 4),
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
                  padding: EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: compactSplit ? 2 : 4,
                  ),
                ),
                child: Text(
                  _useLegacyPinLength
                      ? '切回 6 位自动解锁'
                      : '旧版 7–8 位密码？点击切换',
                  style: ThemeTypography.metaStyle(
                    color: glassSecondaryInk.withValues(alpha: 0.86),
                    fontSize: compactSplit ? 10.6 : 11.4,
                  ).copyWith(shadows: textShadows),
                ),
              ),
            ),
          ],
        ],
      );
    }

    if (useSplitLayout) {
      final double hPad = compactSplit ? 16.0 : 28.0;
      final double vTop = compactSplit ? 2.0 : 10.0;
      final double vBottom = compactSplit ? 4.0 : 18.0;
      final double splitGap = compactSplit
          ? 20.0
          : (constraints.maxWidth * 0.065).clamp(48.0, 64.0);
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
                maxWidth: math.min(740.0, spec.contentMaxWidth),
              ),
              child: Row(
                key: const Key('vault_gate_tablet_landscape_split'),
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: compactSplit ? 4 : 8,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: <Widget>[
                          _buildGlassLockEmblem(
                            theme,
                            size: compactSplit ? 42 : 62,
                          ),
                          SizedBox(height: compactSplit ? 8 : 16),
                          Text(
                            headingTitle,
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.titleStyle(
                              color: glassPrimaryInk,
                              fontSize: compactSplit ? 17.5 : 23.0,
                              letterSpacing: pack.titleLetterSpacing * 0.7,
                            ).copyWith(shadows: textShadows),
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
                              fontSize: compactSplit ? 11.8 : 13.2,
                              fontWeight:
                                  _isLockedOut || _errorMessage != null
                                      ? FontWeight.w500
                                      : FontWeight.w400,
                            ).copyWith(shadows: textShadows),
                          ),
                          SizedBox(height: compactSplit ? 10 : 22),
                          _buildPinDots(
                            theme,
                            compact: compactSplit,
                            isInitialSetup: isInitialSetup,
                          ),
                          SizedBox(height: compactSplit ? 8 : 18),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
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
                                  textAlign: TextAlign.center,
                                  style: ThemeTypography.metaStyle(
                                    color: glassSecondaryInk,
                                    fontSize: compactSplit ? 10.6 : 11.6,
                                  ).copyWith(shadows: textShadows),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  SizedBox(width: splitGap),
                  SizedBox(
                    key: const Key('vault_keypad_stage'),
                    width: keypadStageW,
                    child: Center(child: buildKeypadRowsAndSubmit()),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final double vTop = tight ? 4.0 : 12.0;
    final double vBottom = tight ? 8.0 : 20.0;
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
              maxWidth: spec.isTabletDevice ? 380.0 : 340.0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                if (!tight) ...<Widget>[
                  _buildGlassLockEmblem(theme, size: 56),
                  const SizedBox(height: 14),
                ],
                Text(
                  headingTitle,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.titleStyle(
                    color: glassPrimaryInk,
                    fontSize: tight ? 17.0 : 22.0,
                    letterSpacing: pack.titleLetterSpacing * 0.65,
                  ).copyWith(shadows: textShadows),
                ),
                const SizedBox(height: 5),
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
                      fontSize: tight ? 12.0 : 13.0,
                      fontWeight: _isLockedOut || _errorMessage != null
                          ? FontWeight.w500
                          : FontWeight.w400,
                    ).copyWith(shadows: textShadows),
                  ),
                ),
                SizedBox(height: tight ? 8 : 18),
                _buildPinDots(
                  theme,
                  compact: tight,
                  isInitialSetup: isInitialSetup,
                ),
                SizedBox(height: tight ? 10 : 22),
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
    final bool veilDismissed =
        _veilDismissed || (store != null && store.isUnlocked);

    return PopScope(
      canPop: !_verifying && !_submittingInitialSetup,
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: theme.statusBarIconBrightness,
          statusBarBrightness: theme.isLight ? Brightness.light : Brightness.dark,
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
            FlutedGlassVeilBackground(
              key: const Key('vault_gate_fluted_veil'),
              theme: theme,
              active: !veilDismissed && store != null,
              dismissed: veilDismissed,
              fadeOutDuration: const Duration(milliseconds: 220),
            ),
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
                        child: _buildTopBar(
                          theme,
                          compact: compact,
                          maxWidth: constraints.maxWidth,
                        ),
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
      ),
    );
  }
}
