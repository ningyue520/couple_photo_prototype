import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/haptics_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 6 位核验短码 / 暗室 PIN 状态胶囊阶段。
enum OtpCapsulePhase {
  /// 默认直显展开态：直接展示 6 格清晰输入槽或圆点，打开立即可输。
  input,

  /// 校验收拢态：经临界阻尼弹簧平滑收拢为浅石色状态胶囊。
  verifying,

  /// 核验通过态：柔和松青色点亮进入下一步。
  verified,

  /// 核验失败态：横向轻抖后平滑弹回 6 格并清空重输。
  error,
}

/// 展开态槽位视觉形态。
enum OtpCapsuleSlotStyle {
  /// 6 格等宽 `WithYouMono` 字符槽（火漆配对 6 位核验短码默认形态）。
  boxes,

  /// 居中圆点槽（暗室密码门禁复用形态，严格使用 `AnimatedContainer` 兼容无障碍零帧降级）。
  dots,
}

/// 默认直显 · 校验收拢 6 位核验短码胶囊（双端通用纯原生 120Hz 实现）：
/// - 默认直接展开 6 格清晰等宽 `WithYouMono` 槽位（绝不隐藏成待点击按钮增加步数）；
/// - 填满 6 位自动经临界阻尼弹簧平滑收拢为浅石色状态胶囊（`verifying`）；
/// - 核验通过柔和松青点亮（`verified`），失败横向轻抖并平滑弹回 6 格清空重输（`error`）；
/// - 支持内置键盘/剪贴板粘贴模式与外驱只读模式（供暗室自定义数字键盘无缝复用）；
/// - 完整适配 6 套 `GalleryThemePack`、`AppMotion.reduceMotionOf` 与 `320×568 @1.5x` 窄屏零溢出。
class ExpandableOtpCapsule extends StatefulWidget {
  const ExpandableOtpCapsule({
    super.key,
    required this.theme,
    this.length = 6,
    this.slotStyle = OtpCapsuleSlotStyle.boxes,
    this.phase,
    this.value,
    this.readOnly = false,
    this.enabled = true,
    this.digitsOnly = false,
    this.obscureText = false,
    this.autofocus = false,
    this.compact = false,
    this.framelessInput = false,
    this.showPasteButton = true,
    this.errorHighlightSlots = false,
    this.controller,
    this.focusNode,
    this.verifyingText = '正在核验安全纹章…',
    this.verifiedText = '安全纹章核验通过',
    this.errorText = '短码不一致，请重新输入',
    this.pasteButtonLabel = '一键粘贴',
    this.semanticsLabel,
    this.minVerifyingDuration = const Duration(milliseconds: 340),
    this.errorResetDelay = const Duration(milliseconds: 620),
    this.autoResetOnError = true,
    this.clipboardReader,
    this.onPasteRaw,
    this.onPasteEmpty,
    this.onChanged,
    this.onCompleted,
    this.onErrorReset,
    this.slotsKey,
    this.inputFieldKey,
    this.statusPillKey,
    this.pasteButtonKey,
  }) : assert(length >= 1 && length <= 12);

  final AdaptivePhotoTheme theme;

  /// 槽位数量（默认 6 位；暗室老密码外驱模式可动态切换 6–8 位）。
  final int length;

  /// 展开态槽位形态：`boxes`（6 位数字/字母槽）或 `dots`（暗室圆点）。
  final OtpCapsuleSlotStyle slotStyle;

  /// 可控阶段；为 `null` 时由组件内部自动流转 `input -> verifying -> verified / error -> input`。
  final OtpCapsulePhase? phase;

  /// 外驱只读模式下的当前已输入值（例如暗室自定义键盘输入的 PIN）。
  final String? value;

  /// 为 `true` 时不挂载系统输入法 `TextField`，完全由外部键盘驱动，同时复用全部收拢/抖动/松青动效。
  final bool readOnly;

  final bool enabled;

  /// 为 `true` 时仅接受 `0-9`；为 `false` 时接受 `0-9` 与 `A-Z`（自动去除 `-` 与空白并转大写）。
  final bool digitsOnly;

  /// 在 `boxes` 模式下是否隐藏明文字符改以实心圆点呈现。
  final bool obscureText;

  /// 默认 `false`，严禁强弹系统软键盘挤压小屏/横屏布局。
  final bool autofocus;

  final bool compact;

  /// 开启时输入态（`OtpCapsulePhase.input`）不绘外层药丸底框与阴影，让 6 颗圆点/槽位裸浮于光学背景之上；
  /// 仅在进入 `verifying / verified / error` 收拢态时平滑浮现轻透磨砂状态胶囊。
  final bool framelessInput;

  /// 内置输入模式下是否提供一键粘贴 6 位码轻按钮。
  final bool showPasteButton;

  /// 在 `input` 展开态下是否对圆点/槽位叠加错误红闪描边（外驱瞬时反馈用）。
  final bool errorHighlightSlots;

  final TextEditingController? controller;
  final FocusNode? focusNode;

  final String verifyingText;
  final String verifiedText;
  final String errorText;
  final String pasteButtonLabel;
  final String? semanticsLabel;

  /// 内置异步校验最短可见收拢时长（`reduceMotion` 下自动跳过等待）。
  final Duration minVerifyingDuration;

  /// 内置错误态横抖后自动弹回 6 格并清空重输的停留时长。
  final Duration errorResetDelay;

  /// 内置模式下进入 `error` 后是否自动平滑回弹并清空 6 格。
  final bool autoResetOnError;

  /// 可选自定义剪贴板读取器（便于单测注入，默认读取系统剪贴板）。
  final Future<String?> Function()? clipboardReader;

  /// 可选剪贴板原文前置拦截（例如粘贴完整 `withyou://pair?…` 加密信物时交给父页处理，返回 `true` 表示已消费）。
  final Future<bool> Function(String rawClipboard)? onPasteRaw;

  /// 剪贴板为空或未包含可用短码时的回调。
  final VoidCallback? onPasteEmpty;

  final ValueChanged<String>? onChanged;

  /// 填满 [length] 位自动触发；返回 `true` 点亮松青，`false` 横抖清空重输，`null` 交由外部 [phase] 接管。
  final FutureOr<bool?> Function(String code)? onCompleted;

  /// 内置错误态自动清空回弹后回调。
  final VoidCallback? onErrorReset;

  final Key? slotsKey;
  final Key? inputFieldKey;
  final Key? statusPillKey;
  final Key? pasteButtonKey;

  /// 清洗原始字符串为合法短码（自动剔除连字符/空白并转大写）。
  static String sanitizeCode(
    String raw, {
    required int maxLength,
    required bool digitsOnly,
  }) {
    final upper = raw.toUpperCase();
    final buf = StringBuffer();
    for (var i = 0; i < upper.length && buf.length < maxLength; i++) {
      final code = upper.codeUnitAt(i);
      final isDigit = code >= 0x30 && code <= 0x39;
      final isUpperAlpha = code >= 0x41 && code <= 0x5A;
      if (isDigit || (!digitsOnly && isUpperAlpha)) {
        buf.writeCharCode(code);
      }
    }
    return buf.toString();
  }

  @override
  State<ExpandableOtpCapsule> createState() => _ExpandableOtpCapsuleState();
}

class _ExpandableOtpCapsuleState extends State<ExpandableOtpCapsule>
    with TickerProviderStateMixin {
  /// 临界阻尼弹簧（ζ ≈ 1.00，2 * sqrt(320) ≈ 35.78）：收拢与回弹顺滑干脆零过冲。
  static const SpringDescription _criticalSpring = SpringDescription(
    mass: 1.0,
    stiffness: 320.0,
    damping: 35.8,
  );

  late final AnimationController _collapseController;
  late final AnimationController _shakeController;
  late final AnimationController _spinnerController;

  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;

  OtpCapsulePhase _internalPhase = OtpCapsulePhase.input;
  String _lastSubmittedCode = '';
  int _verifyEpoch = 0;
  Timer? _errorResetTimer;
  bool _hasFocused = false;
  bool _pasting = false;

  TextEditingController get _effectiveController =>
      widget.controller ?? _ownedController!;

  FocusNode get _effectiveFocusNode => widget.focusNode ?? _ownedFocusNode!;

  OtpCapsulePhase get _effectivePhase => widget.phase ?? _internalPhase;

  String get _effectiveCode {
    if (widget.value != null) {
      return ExpandableOtpCapsule.sanitizeCode(
        widget.value!,
        maxLength: widget.length,
        digitsOnly: widget.digitsOnly,
      );
    }
    if (widget.readOnly) {
      return '';
    }
    return ExpandableOtpCapsule.sanitizeCode(
      _effectiveController.text,
      maxLength: widget.length,
      digitsOnly: widget.digitsOnly,
    );
  }

  bool _reduceMotionOf(BuildContext context) =>
      AppMotion.reduceMotionOf(context);

  @override
  void initState() {
    super.initState();
    final initialCollapsed = _effectivePhase != OtpCapsulePhase.input;
    _collapseController = AnimationController(
      vsync: this,
      value: initialCollapsed ? 1.0 : 0.0,
      lowerBound: 0.0,
      upperBound: 1.0,
    );
    _shakeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 360),
    );
    _spinnerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 920),
    );

    if (!widget.readOnly) {
      if (widget.controller == null) {
        _ownedController = TextEditingController(text: widget.value ?? '');
      }
      if (widget.focusNode == null) {
        _ownedFocusNode = FocusNode();
      }
      _effectiveFocusNode.addListener(_onFocusChanged);
      _hasFocused = _effectiveFocusNode.hasFocus;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSpinnerForPhase(_effectivePhase, reduceMotion: _reduceMotionOf(context));
  }

  @override
  void didUpdateWidget(covariant ExpandableOtpCapsule oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.readOnly != widget.readOnly) {
      if (oldWidget.readOnly && !widget.readOnly) {
        if (widget.controller == null && _ownedController == null) {
          _ownedController = TextEditingController(text: widget.value ?? '');
        }
        if (widget.focusNode == null && _ownedFocusNode == null) {
          _ownedFocusNode = FocusNode();
        }
        _effectiveFocusNode.addListener(_onFocusChanged);
        _hasFocused = _effectiveFocusNode.hasFocus;
      } else if (!oldWidget.readOnly && widget.readOnly) {
        (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(
          _onFocusChanged,
        );
        _hasFocused = false;
      }
    } else if (!widget.readOnly) {
      if (!identical(oldWidget.controller, widget.controller)) {
        if (widget.controller == null && _ownedController == null) {
          _ownedController = TextEditingController(text: widget.value ?? '');
        }
      }
      if (!identical(oldWidget.focusNode, widget.focusNode)) {
        (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(
          _onFocusChanged,
        );
        if (widget.focusNode == null && _ownedFocusNode == null) {
          _ownedFocusNode = FocusNode();
        }
        _effectiveFocusNode.addListener(_onFocusChanged);
        _hasFocused = _effectiveFocusNode.hasFocus;
      }
    }

    if (!widget.readOnly &&
        widget.value != null &&
        widget.value != oldWidget.value) {
      final sanitized = ExpandableOtpCapsule.sanitizeCode(
        widget.value!,
        maxLength: widget.length,
        digitsOnly: widget.digitsOnly,
      );
      if (_effectiveController.text != sanitized) {
        _effectiveController.value = TextEditingValue(
          text: sanitized,
          selection: TextSelection.collapsed(offset: sanitized.length),
        );
      }
    }

    final oldPhase = oldWidget.phase ?? _internalPhase;
    final newPhase = _effectivePhase;
    if (oldPhase != newPhase) {
      _applyPhaseTransition(newPhase);
    } else {
      _syncSpinnerForPhase(newPhase, reduceMotion: _reduceMotionOf(context));
    }
  }

  @override
  void dispose() {
    _verifyEpoch++;
    _errorResetTimer?.cancel();
    _errorResetTimer = null;
    if (!widget.readOnly) {
      (widget.focusNode ?? _ownedFocusNode)?.removeListener(_onFocusChanged);
    }
    _ownedFocusNode?.dispose();
    _ownedFocusNode = null;
    _ownedController?.dispose();
    _ownedController = null;
    _spinnerController.dispose();
    _shakeController.dispose();
    _collapseController.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final focused = _effectiveFocusNode.hasFocus;
    if (focused != _hasFocused) {
      setState(() => _hasFocused = focused);
    }
  }

  void _syncSpinnerForPhase(
    OtpCapsulePhase phase, {
    required bool reduceMotion,
  }) {
    if (phase == OtpCapsulePhase.verifying && !reduceMotion) {
      if (!_spinnerController.isAnimating) {
        _spinnerController.repeat();
      }
    } else {
      if (_spinnerController.isAnimating) {
        _spinnerController.stop();
      }
    }
  }

  void _applyPhaseTransition(OtpCapsulePhase nextPhase) {
    final reduceMotion = mounted ? _reduceMotionOf(context) : true;
    final targetCollapse = nextPhase == OtpCapsulePhase.input ? 0.0 : 1.0;

    if (reduceMotion) {
      _collapseController.stop();
      _collapseController.value = targetCollapse;
    } else {
      final sim = SpringSimulation(
        _criticalSpring,
        _collapseController.value,
        targetCollapse,
        0.0,
      );
      _collapseController.animateWith(sim);
    }

    _syncSpinnerForPhase(nextPhase, reduceMotion: reduceMotion);

    if (nextPhase == OtpCapsulePhase.error) {
      if (!reduceMotion) {
        _shakeController.forward(from: 0.0);
      } else {
        _shakeController.value = 0.0;
      }
    } else if (_shakeController.isAnimating || _shakeController.value != 0.0) {
      _shakeController.stop();
      _shakeController.value = 0.0;
    }
  }

  void _setInternalPhase(OtpCapsulePhase nextPhase) {
    if (widget.phase != null || !mounted) return;
    if (_internalPhase == nextPhase) {
      if (nextPhase == OtpCapsulePhase.error && !_reduceMotionOf(context)) {
        _shakeController.forward(from: 0.0);
      }
      return;
    }
    setState(() => _internalPhase = nextPhase);
    _applyPhaseTransition(nextPhase);
  }

  void _handleTextChanged(String raw) {
    if (widget.readOnly || !widget.enabled) return;
    final sanitized = ExpandableOtpCapsule.sanitizeCode(
      raw,
      maxLength: widget.length,
      digitsOnly: widget.digitsOnly,
    );
    if (_effectiveController.text != sanitized) {
      _effectiveController.value = TextEditingValue(
        text: sanitized,
        selection: TextSelection.collapsed(offset: sanitized.length),
      );
    }

    if (sanitized.length < widget.length) {
      _lastSubmittedCode = '';
    }
    setState(() {});
    widget.onChanged?.call(sanitized);

    if (sanitized.length == widget.length && sanitized != _lastSubmittedCode) {
      _lastSubmittedCode = sanitized;
      unawaited(_triggerCompletionFlow(sanitized));
    }
  }

  Future<void> _triggerCompletionFlow(String code) async {
    final epoch = ++_verifyEpoch;
    _errorResetTimer?.cancel();
    _errorResetTimer = null;

    if (!widget.readOnly && _effectiveFocusNode.hasFocus) {
      _effectiveFocusNode.unfocus();
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));

    final isControlled = widget.phase != null;
    if (!isControlled) {
      _setInternalPhase(OtpCapsulePhase.verifying);
    }

    final callback = widget.onCompleted;
    if (callback == null) return;

    final startMs = DateTime.now().millisecondsSinceEpoch;
    bool? result;
    try {
      result = await callback(code);
    } catch (_) {
      result = false;
    }
    if (!mounted || epoch != _verifyEpoch || isControlled) return;

    if (result == null) return;

    final reduceMotion = _reduceMotionOf(context);
    if (!reduceMotion && widget.minVerifyingDuration > Duration.zero) {
      final elapsedMs = DateTime.now().millisecondsSinceEpoch - startMs;
      final remainMs = widget.minVerifyingDuration.inMilliseconds - elapsedMs;
      if (remainMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: remainMs));
      }
    }
    if (!mounted || epoch != _verifyEpoch) return;

    if (result) {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      _setInternalPhase(OtpCapsulePhase.verified);
    } else {
      unawaited(HapticsService.instance.trigger(HapticCue.preDetentTension));
      _setInternalPhase(OtpCapsulePhase.error);
      if (widget.autoResetOnError) {
        final resetDelay = reduceMotion
            ? const Duration(milliseconds: 220)
            : widget.errorResetDelay;
        _errorResetTimer?.cancel();
        _errorResetTimer = Timer(resetDelay, () {
          _errorResetTimer = null;
          if (!mounted || epoch != _verifyEpoch) return;
          _resetAfterError();
        });
      }
    }
  }

  void _resetAfterError() {
    _lastSubmittedCode = '';
    if (!widget.readOnly) {
      _effectiveController.clear();
    }
    widget.onChanged?.call('');
    _setInternalPhase(OtpCapsulePhase.input);
    widget.onErrorReset?.call();
  }

  Future<void> _handlePasteFromClipboard() async {
    if (_pasting ||
        widget.readOnly ||
        !widget.enabled ||
        _effectivePhase != OtpCapsulePhase.input) {
      return;
    }
    _pasting = true;
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
      String? raw;
      if (widget.clipboardReader != null) {
        raw = await widget.clipboardReader!.call();
      } else {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        raw = data?.text;
      }
      if (!mounted) return;
      final trimmed = raw?.trim() ?? '';
      if (trimmed.isEmpty) {
        widget.onPasteEmpty?.call();
        return;
      }
      if (widget.onPasteRaw != null) {
        final consumed = await widget.onPasteRaw!(trimmed);
        if (!mounted || consumed) return;
      }
      final sanitized = ExpandableOtpCapsule.sanitizeCode(
        trimmed,
        maxLength: widget.length,
        digitsOnly: widget.digitsOnly,
      );
      if (sanitized.isEmpty) {
        widget.onPasteEmpty?.call();
        return;
      }
      _effectiveController.value = TextEditingValue(
        text: sanitized,
        selection: TextSelection.collapsed(offset: sanitized.length),
      );
      _handleTextChanged(sanitized);
    } catch (_) {
      if (mounted) {
        widget.onPasteEmpty?.call();
      }
    } finally {
      _pasting = false;
    }
  }

  void _focusInputField() {
    if (widget.readOnly ||
        !widget.enabled ||
        _effectivePhase != OtpCapsulePhase.input) {
      return;
    }
    _effectiveFocusNode.requestFocus();
    final len = _effectiveController.text.length;
    _effectiveController.selection = TextSelection.collapsed(offset: len);
  }

  Color _capsuleOuterBg(
    AdaptivePhotoTheme theme,
    OtpCapsulePhase phase, {
    double collapseProgress = 1.0,
  }) {
    if (widget.framelessInput) {
      final double t = collapseProgress.clamp(0.0, 1.0);
      if (t <= 0.01) return Colors.transparent;
      final Color glassBase = theme.isLight
          ? Colors.white.withValues(alpha: 0.76)
          : Colors.white.withValues(alpha: 0.11);
      final Color tinted;
      if (phase == OtpCapsulePhase.verified) {
        tinted = Color.lerp(
          glassBase,
          theme.successColor.withValues(alpha: theme.isLight ? 0.22 : 0.26),
          0.45,
        )!;
      } else if (phase == OtpCapsulePhase.error) {
        tinted = Color.lerp(
          glassBase,
          theme.dangerColor.withValues(alpha: theme.isLight ? 0.20 : 0.26),
          0.45,
        )!;
      } else {
        tinted = glassBase;
      }
      return tinted.withValues(alpha: tinted.a * t);
    }
    if (phase == OtpCapsulePhase.verified) {
      return Color.lerp(
        theme.cardSurfaceBg,
        theme.successColor,
        theme.isLight ? 0.08 : 0.14,
      )!;
    }
    if (phase == OtpCapsulePhase.error) {
      return Color.lerp(
        theme.cardSurfaceBg,
        theme.dangerColor,
        theme.isLight ? 0.06 : 0.14,
      )!;
    }
    return theme.cardSurfaceBg;
  }

  Color _capsuleOuterBorder(
    AdaptivePhotoTheme theme,
    OtpCapsulePhase phase, {
    double collapseProgress = 1.0,
  }) {
    if (widget.framelessInput) {
      final double t = collapseProgress.clamp(0.0, 1.0);
      if (t <= 0.01) return Colors.transparent;
      final Color baseBorder;
      if (phase == OtpCapsulePhase.verified) {
        baseBorder = theme.successColor.withValues(alpha: 0.52);
      } else if (phase == OtpCapsulePhase.error) {
        baseBorder = theme.dangerColor.withValues(alpha: 0.56);
      } else {
        baseBorder = theme.isLight
            ? theme.textPrimary.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: 0.20);
      }
      return baseBorder.withValues(alpha: baseBorder.a * t);
    }
    if (phase == OtpCapsulePhase.verified) {
      return theme.successColor.withValues(alpha: 0.48);
    }
    if (phase == OtpCapsulePhase.error) {
      return theme.dangerColor.withValues(alpha: 0.52);
    }
    return theme.cardBorderColor;
  }

  Widget _buildBoxSlots({
    required AdaptivePhotoTheme theme,
    required String code,
    required double height,
    required bool reduceMotion,
  }) {
    final count = widget.length;
    final double gap = widget.compact ? 4.5 : 6.0;
    final double slotRadius = widget.compact ? 10.0 : 12.0;
    final activeIndex = code.length >= count ? count - 1 : code.length;
    final Color stoneSlotBg = theme.isLight
        ? Color.lerp(theme.surfaceSecondary, theme.canvasBase, 0.28)!
        : Color.lerp(theme.surfaceSecondary, theme.cardSurfaceBg, 0.18)!;
    final Color activeBorder = widget.errorHighlightSlots
        ? theme.dangerColor
        : (theme.isLight
              ? theme.textPrimary.withValues(alpha: 0.82)
              : theme.accent);

    return Row(
      key: widget.slotsKey ?? const Key('otp_capsule_slots'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: List<Widget>.generate(count, (index) {
        final hasChar = index < code.length;
        final isActive =
            !widget.readOnly &&
            widget.enabled &&
            (_hasFocused || index == activeIndex) &&
            index == activeIndex;
        final char = hasChar ? code[index] : '';
        final Color borderColor;
        final double borderWidth;
        if (widget.errorHighlightSlots) {
          borderColor = theme.dangerColor;
          borderWidth = 1.35;
        } else if (isActive && _hasFocused) {
          borderColor = activeBorder;
          borderWidth = 1.45;
        } else if (hasChar) {
          borderColor = theme.textPrimary.withValues(
            alpha: theme.isLight ? 0.24 : 0.34,
          );
          borderWidth = 0.85;
        } else {
          borderColor = theme.cardBorderColor;
          borderWidth = 0.65;
        }

        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: index == count - 1 ? 0 : gap),
            child: AnimatedContainer(
              key: Key('otp_slot_$index'),
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              height: height,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: hasChar
                    ? Color.lerp(stoneSlotBg, theme.cardSurfaceBg, 0.16)
                    : stoneSlotBg,
                borderRadius: BorderRadius.circular(slotRadius),
                border: Border.all(color: borderColor, width: borderWidth),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: widget.obscureText && hasChar
                      ? Container(
                          width: 9,
                          height: 9,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: theme.textPrimary,
                          ),
                        )
                      : Text(
                          hasChar ? char : '·',
                          maxLines: 1,
                          style: ThemeTypography.numeralStyle(
                            color: hasChar
                                ? theme.textPrimary
                                : theme.textSecondary.withValues(alpha: 0.32),
                            fontSize: widget.compact ? 17.5 : 20.0,
                            fontWeight: hasChar
                                ? FontWeight.w600
                                : FontWeight.w400,
                            height: 1.0,
                          ),
                        ),
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  Widget _buildDotSlots({
    required AdaptivePhotoTheme theme,
    required String code,
    required bool reduceMotion,
  }) {
    final bool frameless = widget.framelessInput;
    final dotSize = widget.compact
        ? (widget.length > 6 ? 10.0 : (frameless ? 11.5 : 11.0))
        : (widget.length > 6 ? 11.5 : (frameless ? 13.5 : 13.0));
    final spacing = widget.length > 6
        ? (widget.compact ? 7.0 : 9.5)
        : (widget.compact ? (frameless ? 11.0 : 10.0) : (frameless ? 15.0 : 13.0));
    final Color framelessFilledInk = theme.textPrimary;
    final Color framelessEmptyRing = theme.isLight
        ? theme.textPrimary.withValues(alpha: 0.34)
        : Colors.white.withValues(alpha: 0.44);
    return Wrap(
      key: widget.slotsKey ?? const Key('otp_capsule_slots'),
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: spacing,
      runSpacing: 8,
      children: List<Widget>.generate(widget.length, (index) {
        final filled = index < code.length;
        final Color fillColor;
        final Color borderColor;
        if (widget.errorHighlightSlots) {
          fillColor = filled ? theme.dangerColor : Colors.transparent;
          borderColor = theme.dangerColor;
        } else if (filled) {
          fillColor = frameless ? framelessFilledInk : theme.accent;
          borderColor = fillColor;
        } else {
          fillColor = Colors.transparent;
          borderColor = frameless
              ? framelessEmptyRing
              : theme.textSecondary.withValues(alpha: 0.46);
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
            border: Border.all(
              color: borderColor,
              width: frameless ? 1.35 : 1.4,
            ),
            boxShadow: (frameless && filled && !widget.errorHighlightSlots && !theme.isLight)
                ? <BoxShadow>[
                    BoxShadow(
                      color: theme.textPrimary.withValues(alpha: 0.32),
                      blurRadius: 8,
                      spreadRadius: 0.5,
                    ),
                  ]
                : const <BoxShadow>[],
          ),
        );
      }),
    );
  }

  Widget _buildStatusContent({
    required AdaptivePhotoTheme theme,
    required OtpCapsulePhase phase,
    required bool reduceMotion,
  }) {
    final Color innerPillBg;
    final Color fgColor;
    final String label;
    final Widget leading;

    switch (phase) {
      case OtpCapsulePhase.verified:
        innerPillBg = theme.successColor.withValues(
          alpha: theme.isLight ? 0.14 : 0.22,
        );
        fgColor = theme.successColor;
        label = widget.verifiedText;
        leading = Icon(
          Icons.check_circle_rounded,
          size: widget.compact ? 15 : 17,
          color: fgColor,
        );
      case OtpCapsulePhase.error:
        innerPillBg = theme.dangerColor.withValues(
          alpha: theme.isLight ? 0.12 : 0.20,
        );
        fgColor = theme.dangerColor;
        label = widget.errorText;
        leading = Icon(
          Icons.error_outline_rounded,
          size: widget.compact ? 15 : 17,
          color: fgColor,
        );
      case OtpCapsulePhase.verifying:
      case OtpCapsulePhase.input:
        innerPillBg = theme.isLight
            ? Color.lerp(theme.surfaceSecondary, theme.canvasBase, 0.24)!
            : Color.lerp(theme.surfaceSecondary, theme.cardSurfaceBg, 0.2)!;
        fgColor = theme.textPrimary;
        label = widget.verifyingText;
        leading = SizedBox(
          width: widget.compact ? 14 : 16,
          height: widget.compact ? 14 : 16,
          child: AnimatedBuilder(
            animation: _spinnerController,
            builder: (context, _) => CustomPaint(
              painter: _CapsuleArcSpinnerPainter(
                progress: reduceMotion ? 0.15 : _spinnerController.value,
                color: fgColor.withValues(alpha: 0.78),
                trackColor: fgColor.withValues(alpha: 0.14),
                strokeWidth: 1.8,
              ),
            ),
          ),
        );
    }

    return Container(
      key: widget.statusPillKey ?? const Key('otp_capsule_status_pill'),
      padding: EdgeInsets.symmetric(
        horizontal: widget.compact ? 10 : 14,
        vertical: widget.compact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        color: widget.framelessInput ? Colors.transparent : innerPillBg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          leading,
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.bodyStyle(
                color: fgColor,
                fontSize: widget.compact ? 11.8 : 13.0,
                fontWeight: FontWeight.w500,
                height: 1.15,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final phase = _effectivePhase;
    final code = _effectiveCode;
    final reduceMotion = _reduceMotionOf(context);
    final isDots = widget.slotStyle == OtpCapsuleSlotStyle.dots;
    final double textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final double screenW = MediaQuery.sizeOf(context).width;
    final bool narrowViewport = screenW <= 350;

    final double outerPadH = isDots
        ? (widget.compact ? 10.0 : 14.0)
        : (narrowViewport || widget.compact ? 6.0 : 8.0);
    final double outerPadV = isDots
        ? (widget.compact ? 7.0 : 9.0)
        : (widget.compact ? 6.0 : 8.0);
    final double expandedMaxW = isDots
        ? (widget.compact ? 228.0 : 264.0)
        : 344.0;
    final double collapsedWidthFactor = isDots
        ? (narrowViewport ? 0.92 : 0.86)
        : (narrowViewport ? 0.84 : 0.76);
    final double extraTextH = textScale > 1.15
        ? ((textScale - 1.15) * 14.0).clamp(0.0, 12.0)
        : 0.0;
    final double slotHeight = isDots
        ? (widget.compact ? 22.0 : 26.0)
        : (widget.compact ? 42.0 : (narrowViewport ? 44.0 : 50.0));
    final double shellHeight = slotHeight + outerPadV * 2 + extraTextH;

    final Widget capsule = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: expandedMaxW),
      child: AnimatedBuilder(
        animation: Listenable.merge(<Listenable>[
          _collapseController,
          _shakeController,
        ]),
        builder: (context, _) {
          final double t = _collapseController.value.clamp(0.0, 1.0);
          final double widthFactor = lerpDouble(
            1.0,
            collapsedWidthFactor,
            t,
          )!;
          final double currentRadius = lerpDouble(
            isDots ? 999.0 : 18.0,
            999.0,
            t,
          )!;
          final double shakeT = _shakeController.value;
          final double shakeDx = (reduceMotion || shakeT == 0.0)
              ? 0.0
              : math.sin(shakeT * math.pi * 5.0) * (1.0 - shakeT) * 8.5;

          final double slotsOpacity = (1.0 - t * 1.85).clamp(0.0, 1.0);
          final double slotsScale = reduceMotion
              ? 1.0
              : lerpDouble(1.0, 0.90, t)!;
          final double statusOpacity = ((t - 0.35) / 0.65).clamp(0.0, 1.0);
          final bool showSlotsLayer =
              phase == OtpCapsulePhase.input || slotsOpacity > 0.02;
          final bool showStatusLayer =
              phase != OtpCapsulePhase.input && statusOpacity > 0.02;

          final Color shellBg = _capsuleOuterBg(
            theme,
            phase,
            collapseProgress: t,
          );
          final Color shellBorder = _capsuleOuterBorder(
            theme,
            phase,
            collapseProgress: t,
          );
          final double shadowAlphaFactor = widget.framelessInput ? t : 1.0;

          final Widget shell = OpticalRimOverlay(
            theme: theme,
            borderRadius: currentRadius,
            enabled: !widget.framelessInput || t > 0.25,
            child: Container(
              height: shellHeight,
              decoration: BoxDecoration(
                color: shellBg,
                borderRadius: BorderRadius.circular(currentRadius),
                border: shellBorder.a <= 0.005
                    ? null
                    : Border.all(
                        color: shellBorder,
                        width: widget.framelessInput
                            ? 0.7
                            : (phase == OtpCapsulePhase.input ? 0.65 : 0.9),
                      ),
                boxShadow: shadowAlphaFactor <= 0.02
                    ? const <BoxShadow>[]
                    : <BoxShadow>[
                        BoxShadow(
                          color: theme.subtleShadowColor.withValues(
                            alpha: 0.22 * shadowAlphaFactor,
                          ),
                          blurRadius: 12,
                          offset: const Offset(0, 4),
                        ),
                      ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(currentRadius),
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    if (showSlotsLayer)
                      IgnorePointer(
                        ignoring: phase != OtpCapsulePhase.input,
                        child: Opacity(
                          opacity: slotsOpacity,
                          child: Transform.scale(
                            scale: slotsScale,
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: outerPadH,
                                vertical: outerPadV,
                              ),
                              child: Center(
                                child: isDots
                                    ? _buildDotSlots(
                                        theme: theme,
                                        code: code,
                                        reduceMotion: reduceMotion,
                                      )
                                    : _buildBoxSlots(
                                        theme: theme,
                                        code: code,
                                        height: slotHeight,
                                        reduceMotion: reduceMotion,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (showStatusLayer)
                      Opacity(
                        opacity: statusOpacity,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          child: Center(
                            child: _buildStatusContent(
                              theme: theme,
                              phase: phase,
                              reduceMotion: reduceMotion,
                            ),
                          ),
                        ),
                      ),
                    if (!widget.readOnly && phase == OtpCapsulePhase.input)
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: _focusInputField,
                          child: Opacity(
                            opacity: 0.0,
                            child: TextField(
                              key:
                                  widget.inputFieldKey ??
                                  const Key('otp_capsule_text_field'),
                              controller: _effectiveController,
                              focusNode: _effectiveFocusNode,
                              enabled: widget.enabled,
                              autofocus: widget.autofocus,
                              autocorrect: false,
                              enableSuggestions: false,
                              maxLines: 1,
                              showCursor: false,
                              keyboardType: widget.digitsOnly
                                  ? TextInputType.number
                                  : TextInputType.visiblePassword,
                              textCapitalization: TextCapitalization.characters,
                              autofillHints: const <String>[
                                AutofillHints.oneTimeCode,
                              ],
                              inputFormatters: <TextInputFormatter>[
                                _OtpCodeTextInputFormatter(
                                  maxLength: widget.length,
                                  digitsOnly: widget.digitsOnly,
                                ),
                              ],
                              style: const TextStyle(
                                fontSize: 12,
                                height: 1.0,
                                color: Colors.transparent,
                              ),
                              decoration: const InputDecoration(
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                isDense: true,
                                contentPadding: EdgeInsets.zero,
                                counterText: '',
                              ),
                              onChanged: _handleTextChanged,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          );

          return Transform.translate(
            offset: Offset(shakeDx, 0),
            child: Align(
              alignment: Alignment.center,
              heightFactor: 1.0,
              child: FractionallySizedBox(
                widthFactor: widthFactor,
                child: shell,
              ),
            ),
          );
        },
      ),
    );

    final bool canShowPaste =
        !widget.readOnly &&
        widget.showPasteButton &&
        phase == OtpCapsulePhase.input;

    return Semantics(
      container: true,
      label:
          widget.semanticsLabel ??
          '${widget.length} 位核验短码输入，已输入 ${code.length} 位',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Center(child: capsule),
          if (canShowPaste) ...<Widget>[
            const SizedBox(height: 8),
            Semantics(
              button: true,
              enabled: widget.enabled,
              label: '${widget.pasteButtonLabel} ${widget.length} 位核验短码',
              child: SpringPressable(
                key:
                    widget.pasteButtonKey ?? const Key('otp_capsule_paste_btn'),
                onTap: widget.enabled ? _handlePasteFromClipboard : null,
                borderRadius: 999,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: theme.surfaceSecondary.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: theme.cardBorderColor, width: 0.6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.content_paste_rounded,
                        size: 13,
                        color: theme.accent,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          widget.pasteButtonLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.editorialCaptionStyle(
                            color: theme.textPrimary,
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
          ],
        ],
      ),
    );
  }
}

class _OtpCodeTextInputFormatter extends TextInputFormatter {
  const _OtpCodeTextInputFormatter({
    required this.maxLength,
    required this.digitsOnly,
  });

  final int maxLength;
  final bool digitsOnly;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final cleaned = ExpandableOtpCapsule.sanitizeCode(
      newValue.text,
      maxLength: maxLength,
      digitsOnly: digitsOnly,
    );
    return TextEditingValue(
      text: cleaned,
      selection: TextSelection.collapsed(offset: cleaned.length),
    );
  }
}

class _CapsuleArcSpinnerPainter extends CustomPainter {
  const _CapsuleArcSpinnerPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
    this.strokeWidth = 1.8,
  });

  final double progress;
  final Color color;
  final Color trackColor;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.5);
    final radius = math.max(1.0, math.min(size.width, size.height) * 0.5 - strokeWidth);
    final rect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..color = trackColor
      ..isAntiAlias = true;
    canvas.drawCircle(center, radius, trackPaint);

    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..color = color
      ..isAntiAlias = true;
    final startAngle = progress * math.pi * 2.0 - math.pi * 0.5;
    canvas.drawArc(rect, startAngle, math.pi * 1.35, false, arcPaint);
  }

  @override
  bool shouldRepaint(covariant _CapsuleArcSpinnerPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.color != color ||
        oldDelegate.trackColor != trackColor ||
        oldDelegate.strokeWidth != strokeWidth;
  }
}
