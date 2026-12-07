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
import '../widgets/vault_setup_sheet.dart';
import 'vault_home_page.dart';

/// 隐私暗室门禁页：
/// - 未初始化时展示私密开启引导卡，完成后自动进入 [VaultHomePage]；
/// - 已初始化且已锁定时提供五维高定主题数字 PIN 键盘（4–8 位）、圆点震动反馈、冷却倒计时与生物识别解锁；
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
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const int _minPinLength = 4;
  static const int _maxPinLength = 8;

  late final AnimationController _shakeController;
  VaultStore? _boundVaultStore;
  FaceDownLockMonitor? _faceDownMonitor;
  bool _initialSyncRequested = false;
  bool _navigatedToHome = false;
  bool _setupSheetOpen = false;
  bool _autoBiometricTriggered = false;
  Timer? _autoBiometricTimer;

  String _enteredPin = '';
  bool _verifying = false;
  bool _showErrorFlash = false;
  String? _errorMessage;

  int _cooldownRemainingMs = 0;
  int? _cooldownEndsAtMs;
  Timer? _cooldownTimer;

  bool get _isLockedOut => _cooldownRemainingMs > 0;
  int get _cooldownRemainingSeconds =>
      _cooldownRemainingMs <= 0 ? 0 : (_cooldownRemainingMs / 1000).ceil();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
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
    if (ModalRoute.of(context)?.isCurrent != true) return;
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
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _autoBiometricTimer?.cancel();
      _autoBiometricTimer = null;
      if (_enteredPin.isNotEmpty || _showErrorFlash) {
        if (mounted) {
          setState(() {
            _enteredPin = '';
            _showErrorFlash = false;
          });
        } else {
          _enteredPin = '';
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
    WidgetsBinding.instance.removeObserver(this);
    _faceDownMonitor?.stop();
    _faceDownMonitor = null;
    widget.libraryStore.removeListener(_onStoreChanged);
    _boundVaultStore?.removeListener(_onVaultStoreChanged);
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _autoBiometricTimer?.cancel();
    _autoBiometricTimer = null;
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
      // 仅在门禁页位于当前路由栈顶时自动跳转；若上方正展示 VaultSetupSheet，
      // 交由 _openSetupSheet 在抽屉关闭后统一切换，避免 pushReplacement 顶掉抽屉。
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

  void _navigateToVaultHome(VaultStore store) {
    if (_navigatedToHome || !mounted) return;
    final myRoute = ModalRoute.of(context);
    if (myRoute != null && !myRoute.isCurrent) return;
    _navigatedToHome = true;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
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

  Future<void> _openSetupSheet(VaultStore store, AdaptivePhotoTheme theme) async {
    if (_setupSheetOpen || _navigatedToHome) return;
    _setupSheetOpen = true;
    try {
      final created = await VaultSetupSheet.show(
        context,
        vaultStore: store,
        theme: theme,
        isChangeMode: false,
      );
      if (!mounted) return;
      if ((created == true || store.isUnlocked) && store.isUnlocked) {
        _navigateToVaultHome(store);
      }
    } finally {
      _setupSheetOpen = false;
    }
  }

  void _appendDigit(String digit) {
    if (_verifying || _isLockedOut || _enteredPin.length >= _maxPinLength) {
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _enteredPin = '$_enteredPin$digit';
      _errorMessage = null;
      _showErrorFlash = false;
    });
  }

  void _backspace() {
    if (_verifying || _isLockedOut || _enteredPin.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _enteredPin = _enteredPin.substring(0, _enteredPin.length - 1);
      _errorMessage = null;
      _showErrorFlash = false;
    });
  }

  void _clearPin() {
    if (_verifying || _isLockedOut || _enteredPin.isEmpty) return;
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _enteredPin = '';
      _errorMessage = null;
      _showErrorFlash = false;
    });
  }

  Future<void> _submitPin(VaultStore store) async {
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
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: compact ? 48 : 52),
        child: Row(
          children: <Widget>[
            GalleryBackButton(
              key: const Key('vault_gate_back_btn'),
              theme: theme,
              onTap: () {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.of(context).maybePop();
                }
              },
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
              onTap: () {
                if (ModalRoute.of(context)?.isCurrent == true) {
                  Navigator.of(context).maybePop();
                }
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

  Widget _buildUninitializedView(
    VaultStore store,
    AdaptivePhotoTheme theme,
    BoxConstraints constraints,
  ) {
    final pack = theme.pack;
    final compact = constraints.maxHeight < 600 || constraints.maxWidth <= 350;
    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        compact ? 14 : 22,
        compact ? 6 : 24,
        compact ? 14 : 22,
        compact ? 12 : 24,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: math.max(0.0, constraints.maxHeight - 24.0),
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: OpticalSurfaceCard(
              key: const Key('vault_gate_onboarding_card'),
              theme: theme,
              borderRadius: pack.cardRadius,
              color: theme.cardSurfaceBg,
              padding: EdgeInsets.all(compact ? 16 : 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Center(
                    child: Container(
                      width: compact ? 44 : 64,
                      height: compact ? 44 : 64,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.accentSoft,
                        border: Border.all(
                          color: theme.accent.withValues(alpha: 0.35),
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Icon(
                        Icons.lock_outline_rounded,
                        size: compact ? 20 : 28,
                        color: theme.accent,
                      ),
                    ),
                  ),
                  SizedBox(height: compact ? 8 : 18),
                  Text(
                    '开启隐私暗室',
                    textAlign: TextAlign.center,
                    style: ThemeTypography.titleStyle(
                      color: theme.textPrimary,
                      fontSize: compact ? 20 : 25,
                      letterSpacing: pack.titleLetterSpacing,
                    ),
                  ),
                  SizedBox(height: compact ? 4 : 8),
                  Text(
                    '将私密照片收纳进本机独立加密空间，与公开画廊彻底物理隔离。',
                    textAlign: TextAlign.center,
                    style: ThemeTypography.bodyStyle(
                      color: theme.textSecondary,
                      fontSize: compact ? 12.5 : 14,
                      height: 1.4,
                    ),
                  ),
                  SizedBox(height: compact ? 10 : 20),
                  _buildOnboardingFeature(
                    icon: Icons.enhanced_encryption_outlined,
                    title: '本机加密，零明文落盘',
                    subtitle: '照片与实况视频均以分块加密保存，仅在解锁时于内存呈现',
                    theme: theme,
                    compact: compact,
                  ),
                  SizedBox(height: compact ? 6 : 10),
                  _buildOnboardingFeature(
                    icon: Icons.password_rounded,
                    title: '双密码无痕分流',
                    subtitle: '支持可选伪装密码，应对借用手机等场景从容不露痕迹',
                    theme: theme,
                    compact: compact,
                  ),
                  SizedBox(height: compact ? 6 : 10),
                  _buildOnboardingFeature(
                    icon: Icons.phonelink_lock_rounded,
                    title: '切后台自动清零重锁',
                    subtitle: '离开应用即刻清除解码缓存与会话密钥，并支持防截屏保护',
                    theme: theme,
                    compact: compact,
                  ),
                  SizedBox(height: compact ? 14 : 24),
                  Semantics(
                    button: true,
                    label: '开启隐私暗室',
                    child: SpringPressable(
                      key: const Key('vault_gate_setup_btn'),
                      onTap: () => _openSetupSheet(store, theme),
                      borderRadius: pack.photoRadius.clamp(12.0, 20.0),
                      rippleColor: theme.accent,
                      feedbackStyle: SpringFeedbackStyle.ritual,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 46),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            pack.photoRadius.clamp(12.0, 20.0),
                          ),
                          color: theme.controlActiveBg,
                        ),
                        child: Center(
                          child: Text(
                            '设置密码并开启',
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
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOnboardingFeature({
    required IconData icon,
    required String title,
    required String subtitle,
    required AdaptivePhotoTheme theme,
    bool compact = false,
  }) {
    return Row(
      crossAxisAlignment: compact
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: compact ? 28 : 32,
          height: compact ? 28 : 32,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: theme.surfaceSecondary,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Icon(icon, size: compact ? 14 : 16, color: theme.accent),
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
                  fontSize: compact ? 13 : 13.5,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                ),
              ),
              if (!compact) ...<Widget>[
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.8,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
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

  Widget _buildPinDots(AdaptivePhotoTheme theme, {required bool compact}) {
    final slotCount = math.max(6, _enteredPin.length).clamp(6, _maxPinLength);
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
  }) {
    final pack = theme.pack;
    final radius = pack.photoRadius.clamp(12.0, 22.0);
    return Semantics(
      button: true,
      label: '数字 $digit',
      child: SpringPressable(
        key: Key('vault_pin_key_$digit'),
        onTap: disabled ? null : () => _appendDigit(digit),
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
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                digit,
                maxLines: 1,
                softWrap: false,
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
    final double headerReserve = tight ? 112.0 : 178.0;
    final double submitReserve = tight ? 66.0 : 80.0;
    final double keypadAvail = useSplitLayout
        ? math.max(
            148.0,
            constraints.maxHeight -
                splitOuterVertPad -
                splitCardVertPad -
                submitMinHeight -
                submitGap,
          )
        : (constraints.maxHeight - headerReserve - submitReserve);
    final double keyHeight = ((keypadAvail - keyGap * 3) / 4).clamp(
      compactSplit ? 36.0 : 44.0,
      compactSplit
          ? 48.0
          : (useSplitLayout ? 58.0 : (tight ? 52.0 : 62.0)),
    );

    final bool showBiometric =
        store.biometricAvailable && store.biometricEnabled;
    final bool inputDisabled = _verifying || _isLockedOut;
    final bool canSubmit =
        !inputDisabled && _enteredPin.length >= _minPinLength;

    final String statusText;
    final Color statusColor;
    if (_isLockedOut) {
      statusText = '请等待 $_cooldownRemainingSeconds 秒后再试';
      statusColor = theme.dangerColor;
    } else if (_errorMessage != null) {
      statusText = _errorMessage!;
      statusColor = theme.dangerColor;
    } else if (_verifying) {
      statusText = '正在验证身份…';
      statusColor = theme.accent;
    } else {
      statusText = '请输入 4–8 位暗室数字密码';
      statusColor = theme.textSecondary;
    }

    Widget buildKeypadRowsAndSubmit() {
      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.15,
        child: Column(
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
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '2',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '3',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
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
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '5',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '6',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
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
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '8',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                ),
              ),
              SizedBox(width: keyGap),
              Expanded(
                child: _buildDigitKey(
                  digit: '9',
                  theme: theme,
                  height: keyHeight,
                  disabled: inputDisabled,
                ),
              ),
            ],
          ),
          SizedBox(height: keyGap),
          // 第 4 行：生物识别(可选) | 0 | 退格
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
        ],
        ),
      );
    }

    if (useSplitLayout) {
      final double hPad = compactSplit ? 16.0 : 28.0;
      final double vTop = compactSplit ? 4.0 : 12.0;
      final double vBottom = compactSplit ? 8.0 : 20.0;
      final double splitGap = compactSplit ? 16.0 : 28.0;
      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.15,
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
          padding: EdgeInsets.fromLTRB(hPad, vTop, hPad, vBottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: math.max(0.0, constraints.maxHeight - vTop - vBottom),
            ),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 840.0),
                child: Row(
                  key: const Key('vault_gate_tablet_landscape_split'),
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    Expanded(
                      flex: compactSplit ? 46 : 44,
                      child: OpticalSurfaceCard(
                        theme: theme,
                        color: theme.cardSurfaceBg,
                        borderRadius: compactSplit ? 20 : 24,
                        elevation: 0.8,
                        padding: compactSplit
                            ? const EdgeInsets.fromLTRB(16, 14, 16, 14)
                            : const EdgeInsets.fromLTRB(24, 28, 24, 28),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: <Widget>[
                            Container(
                              width: compactSplit ? 42 : 62,
                              height: compactSplit ? 42 : 62,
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
                                size: compactSplit ? 20 : 26,
                                color: _isLockedOut
                                    ? theme.dangerColor
                                    : theme.accent,
                              ),
                            ),
                            SizedBox(height: compactSplit ? 8 : 16),
                            Text(
                              '私密暗室解锁',
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.titleStyle(
                                color: theme.textPrimary,
                                fontSize: compactSplit ? 17.5 : 22,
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
                                fontSize: compactSplit ? 12.0 : 13,
                                fontWeight:
                                    _isLockedOut || _errorMessage != null
                                    ? FontWeight.w500
                                    : FontWeight.w400,
                              ),
                            ),
                            SizedBox(height: compactSplit ? 12 : 20),
                            _buildPinDots(theme, compact: compactSplit),
                            SizedBox(height: compactSplit ? 12 : 22),
                            Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: compactSplit ? 10 : 12,
                                vertical: compactSplit ? 6 : 8,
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
                                      '本机加密隔离 · 离开应用自动清零重锁',
                                      maxLines: compactSplit ? 1 : 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        color: theme.textSecondary,
                                        fontSize: compactSplit ? 10.8 : 11.4,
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
                      flex: compactSplit ? 54 : 56,
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: compactSplit ? 340.0 : 360.0,
                          ),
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
                            child: buildKeypadRowsAndSubmit(),
                          ),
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

    return SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        tight ? 16 : 24,
        tight ? 4 : 10,
        tight ? 16 : 24,
        tight ? 10 : 18,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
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
              _buildPinDots(theme, compact: tight),
              SizedBox(height: tight ? 12 : 20),
              KeyedSubtree(
                key: const Key('vault_keypad_stage'),
                child: buildKeypadRowsAndSubmit(),
              ),
            ],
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
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final spec = AppWindowSpec.of(context);
                  final bool isTablet = spec.isTabletDevice;
                  final bool useSplitLayout = spec.useCompactSplit;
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
                            : !store.isInitialized
                            ? _buildUninitializedView(
                                store,
                                theme,
                                bodyConstraints,
                              )
                            : store.isUnlocked
                            ? _buildUnlockedRedirectView(store, theme)
                            : _buildKeypadView(
                                store,
                                theme,
                                spec,
                                bodyConstraints,
                                useSplitLayout: useSplitLayout,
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
