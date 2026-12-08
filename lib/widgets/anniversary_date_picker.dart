import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'lazy_layout_helpers.dart';
import 'optical_surface_card.dart';

enum _PickerMode { days, ym }

const List<String> _weekdaysZh = <String>['一', '二', '三', '四', '五', '六', '日'];
const List<String> _weekdayFullZh = <String>[
  '周日',
  '周一',
  '周二',
  '周三',
  '周四',
  '周五',
  '周六',
];
const List<String> _monthsZh = <String>[
  '1月',
  '2月',
  '3月',
  '4月',
  '5月',
  '6月',
  '7月',
  '8月',
  '9月',
  '10月',
  '11月',
  '12月',
];

DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);

bool _isSameDay(DateTime? a, DateTime? b) {
  if (a == null || b == null) return false;
  return a.year == b.year && a.month == b.month && a.day == b.day;
}

/// 格式化顶部大号中文日期，例如「5月20日周二」。
String formatChineseAnniversaryHeader(DateTime? d) {
  if (d == null) return '请选择日期';
  return '${d.month}月${d.day}日${_weekdayFullZh[d.weekday % 7]}';
}

String _formatInputDate(DateTime? d) {
  if (d == null) return '';
  final y = d.year.toString().padLeft(4, '0');
  final m = d.month.toString().padLeft(2, '0');
  final day = d.day.toString().padLeft(2, '0');
  return '$y-$m-$day';
}

DateTime? _parseFlexibleDate(String raw) {
  final cleaned = raw.trim();
  if (cleaned.isEmpty) return null;
  final parts = cleaned.split(RegExp(r'[./-]'));
  if (parts.length != 3) return null;
  final y = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  final d = int.tryParse(parts[2]);
  if (y == null || m == null || d == null) return null;
  if (m < 1 || m > 12 || d < 1 || d > 31) return null;
  final candidate = DateTime(y, m, d);
  if (candidate.year != y || candidate.month != m || candidate.day != d) {
    return null;
  }
  return candidate;
}

List<DateTime?> _getMonthGrid(int year, int month) {
  final firstDay = DateTime(year, month, 1);
  // 周一为每周第一天（0=周一 ... 6=周日）
  final startOffset = firstDay.weekday - 1;
  final daysInMonth = DateTime(year, month + 1, 0).day;
  final cells = <DateTime?>[
    for (int i = 0; i < startOffset; i++) null,
    for (int d = 1; d <= daysInMonth; d++) DateTime(year, month, d),
  ];
  while (cells.length % 7 != 0) {
    cells.add(null);
  }
  return cells;
}

/// 弹出《与你同框》定制相爱纪念日选择器弹窗。
Future<DateTime?> showAnniversaryDatePickerDialog(
  BuildContext context, {
  required DateTime initialDate,
  required DateTime firstDate,
  required DateTime lastDate,
  required AdaptivePhotoTheme theme,
  List<DateTime> disabledDates = const <DateTime>[],
  String headerTitle = '选择相爱纪念日',
}) {
  final minD = _startOfDay(firstDate);
  final maxD = _startOfDay(lastDate);
  var clampedInitial = _startOfDay(initialDate);
  if (clampedInitial.isBefore(minD)) {
    clampedInitial = minD;
  } else if (clampedInitial.isAfter(maxD)) {
    clampedInitial = maxD;
  }

  final reduceMotion = AppMotion.reduceMotionOf(context);

  return showGeneralDialog<DateTime>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭',
    barrierColor: const Color(0x731C1917),
    transitionDuration:
        reduceMotion ? AppMotion.reducedMotionFade : AppMotion.quickSwitch,
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      return _AnniversaryDatePickerDialog(
        initialDate: clampedInitial,
        minDate: minD,
        maxDate: maxD,
        disabledDates: disabledDates,
        theme: theme,
        headerTitle: headerTitle,
      );
    },
    transitionBuilder: (dialogContext, animation, secondaryAnimation, child) {
      if (reduceMotion) {
        return FadeTransition(opacity: animation, child: child);
      }
      return _AnniversaryDatePickerDialogTransition(
        animation: animation,
        child: child,
      );
    },
  );
}

/// 独立有状态过渡包装器：在整个纪念日选择弹窗生命周期内只创建 1 个 `CurvedAnimation`
/// 并在卸载时释放，彻底消除 `transitionBuilder` 每帧重建导致的监听泄漏。
class _AnniversaryDatePickerDialogTransition extends StatefulWidget {
  const _AnniversaryDatePickerDialogTransition({
    required this.animation,
    required this.child,
  });

  final Animation<double> animation;
  final Widget child;

  @override
  State<_AnniversaryDatePickerDialogTransition> createState() =>
      _AnniversaryDatePickerDialogTransitionState();
}

class _AnniversaryDatePickerDialogTransitionState
    extends State<_AnniversaryDatePickerDialogTransition> {
  static final Animatable<Offset> _slideTween = Tween<Offset>(
    begin: const Offset(0, 0.045),
    end: Offset.zero,
  );
  static final Animatable<double> _scaleTween = Tween<double>(
    begin: 0.96,
    end: 1.0,
  );

  late CurvedAnimation _curved;
  late Animation<Offset> _slideAnimation;
  late Animation<double> _scaleAnimation;

  void _initAnimations(Animation<double> parent) {
    _curved = CurvedAnimation(
      parent: parent,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _slideAnimation = _slideTween.animate(_curved);
    _scaleAnimation = _scaleTween.animate(_curved);
  }

  @override
  void initState() {
    super.initState();
    _initAnimations(widget.animation);
  }

  @override
  void didUpdateWidget(
    covariant _AnniversaryDatePickerDialogTransition oldWidget,
  ) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      _curved.dispose();
      _initAnimations(widget.animation);
    }
  }

  @override
  void dispose() {
    _curved.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _curved,
      child: SlideTransition(
        position: _slideAnimation,
        child: ScaleTransition(
          scale: _scaleAnimation,
          child: widget.child,
        ),
      ),
    );
  }
}

class _AnniversaryDatePickerDialog extends StatefulWidget {
  const _AnniversaryDatePickerDialog({
    required this.initialDate,
    required this.minDate,
    required this.maxDate,
    required this.disabledDates,
    required this.theme,
    required this.headerTitle,
  });

  final DateTime initialDate;
  final DateTime minDate;
  final DateTime maxDate;
  final List<DateTime> disabledDates;
  final AdaptivePhotoTheme theme;
  final String headerTitle;

  @override
  State<_AnniversaryDatePickerDialog> createState() =>
      _AnniversaryDatePickerDialogState();
}

class _AnniversaryDatePickerDialogState
    extends State<_AnniversaryDatePickerDialog> {
  late DateTime _draftDate;
  bool _editingInput = false;
  late final TextEditingController _inputCtrl;
  String? _inputError;

  @override
  void initState() {
    super.initState();
    _draftDate = widget.initialDate;
    _inputCtrl = TextEditingController(text: _formatInputDate(_draftDate));
  }

  @override
  void dispose() {
    _inputCtrl.dispose();
    super.dispose();
  }

  bool _isWithinRange(DateTime date) {
    final target = _startOfDay(date);
    if (target.isBefore(widget.minDate) || target.isAfter(widget.maxDate)) {
      return false;
    }
    for (final d in widget.disabledDates) {
      if (_isSameDay(d, target)) return false;
    }
    return true;
  }

  bool _applyInputText({required bool reportEmptyError}) {
    final raw = _inputCtrl.text.trim();
    if (raw.isEmpty) {
      if (reportEmptyError) {
        setState(() => _inputError = '请输入日期，例如 2025-05-20');
      }
      return false;
    }
    final parsed = _parseFlexibleDate(raw);
    if (parsed == null) {
      setState(() => _inputError = '格式无效，请使用 YYYY-MM-DD');
      return false;
    }
    if (!_isWithinRange(parsed)) {
      setState(() => _inputError = '日期超出可选范围');
      return false;
    }
    setState(() {
      _inputError = null;
      _draftDate = parsed;
    });
    return true;
  }

  void _toggleEditing() {
    V3HapticsBridge.trigger('light_tap');
    if (_editingInput) {
      final raw = _inputCtrl.text.trim();
      if (raw.isNotEmpty && !_applyInputText(reportEmptyError: true)) {
        return;
      }
      setState(() {
        _editingInput = false;
        _inputError = null;
      });
    } else {
      _inputCtrl.text = _formatInputDate(_draftDate);
      setState(() {
        _editingInput = true;
        _inputError = null;
      });
    }
  }

  void _handleConfirm() {
    if (_editingInput) {
      final ok = _applyInputText(reportEmptyError: true);
      if (!ok) return;
    }
    V3HapticsBridge.trigger('light_tap');
    Navigator.of(context).pop(_draftDate);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final isLight = theme.isLight;
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final Color surfaceBg = theme.paperFrameBg;
    final Color primaryInk = theme.textPrimary;
    final Color mutedInk = theme.textSecondary;
    final Color borderSubtle = theme.dividerColor;
    final Color primaryBtnBg = theme.controlActiveBg;
    final Color primaryBtnFg = theme.controlActiveFg;
    final Color pillHoverBg = theme.surfaceSecondary;

    return SafeArea(
      child: AnimatedPadding(
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 16,
          bottom: 16 + viewInsets.bottom,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 332),
            child: Material(
              color: Colors.transparent,
              child: OpticalSurfaceCard(
                theme: theme,
                color: surfaceBg,
                borderRadius: 28,
                borderColor: theme.cardBorderColor,
                clipBehavior: Clip.antiAlias,
                elevation: 1.25,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      // 顶部标题与大号中文日期展示区
                      Container(
                        padding: const EdgeInsets.fromLTRB(22, 20, 18, 14),
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: borderSubtle),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              widget.headerTitle,
                              style: ThemeTypography.metaStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: mutedInk,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: _editingInput
                                      ? TextField(
                                          controller: _inputCtrl,
                                          autofocus: true,
                                          keyboardType: TextInputType.datetime,
                                          textInputAction: TextInputAction.done,
                                          style: TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w500,
                                            color: primaryInk,
                                          ),
                                          cursorColor: primaryBtnBg,
                                          decoration: InputDecoration(
                                            isDense: true,
                                            hintText: 'YYYY-MM-DD',
                                            hintStyle: TextStyle(
                                              color: mutedInk.withValues(
                                                alpha: 0.7,
                                              ),
                                              fontSize: 14,
                                            ),
                                            contentPadding:
                                                const EdgeInsets.symmetric(
                                                  horizontal: 12,
                                                  vertical: 9,
                                                ),
                                            enabledBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              borderSide: BorderSide(
                                                color: isLight
                                                    ? const Color(0xFFE7E5E4)
                                                    : Colors.white.withValues(
                                                        alpha: 0.18,
                                                      ),
                                              ),
                                            ),
                                            focusedBorder: OutlineInputBorder(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              borderSide: BorderSide(
                                                color: primaryBtnBg,
                                                width: 1.4,
                                              ),
                                            ),
                                          ),
                                          onChanged: (text) {
                                            final parsed =
                                                _parseFlexibleDate(text);
                                            if (parsed != null &&
                                                _isWithinRange(parsed)) {
                                              setState(() {
                                                _draftDate = parsed;
                                                _inputError = null;
                                              });
                                            } else if (_inputError != null) {
                                              setState(() => _inputError = null);
                                            }
                                          },
                                          onSubmitted: (_) => _toggleEditing(),
                                        )
                                      : Text(
                                          formatChineseAnniversaryHeader(
                                            _draftDate,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: ThemeTypography.titleStyle(
                                            fontSize: 28,
                                            fontWeight: FontWeight.w500,
                                            letterSpacing: -0.4,
                                            height: 1.2,
                                            color: primaryInk,
                                          ),
                                        ),
                                ),
                                const SizedBox(width: 8),
                                Semantics(
                                  button: true,
                                  label: _editingInput ? '完成日期输入' : '手动输入日期',
                                  child: Tooltip(
                                    message: _editingInput ? '完成输入' : '手动输入日期',
                                    child: InkWell(
                                      onTap: _toggleEditing,
                                      borderRadius: BorderRadius.circular(999),
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          minWidth: 48,
                                          minHeight: 48,
                                        ),
                                        child: Center(
                                          widthFactor: 1.0,
                                          heightFactor: 1.0,
                                          child: AnimatedContainer(
                                            duration: AppMotion.quickSwitch,
                                            curve: AppMotion.switchCurve,
                                            width: 36,
                                            height: 36,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: _editingInput
                                                  ? primaryBtnBg
                                                  : pillHoverBg.withValues(
                                                      alpha: isLight ? 0.6 : 0.8,
                                                    ),
                                            ),
                                            alignment: Alignment.center,
                                            child: Icon(
                                              _editingInput
                                                  ? Icons.check_rounded
                                                  : Icons.edit_outlined,
                                              size: 18,
                                              color: _editingInput
                                                  ? primaryBtnFg
                                                  : mutedInk,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (_inputError != null) ...<Widget>[
                              const SizedBox(height: 6),
                              Text(
                                _inputError!,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: theme.dangerColor,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      // 核心月历与年月切换区
                      AnniversaryDatePicker(
                        value: _draftDate,
                        minDate: widget.minDate,
                        maxDate: widget.maxDate,
                        disabledDates: widget.disabledDates,
                        theme: theme,
                        onChanged: (selected) {
                          setState(() {
                            _draftDate = selected;
                            _inputError = null;
                            if (_editingInput) {
                              _inputCtrl.text = _formatInputDate(selected);
                            }
                          });
                        },
                      ),
                      // 底部取消 / 确定操作栏
                      Padding(
                        padding: const EdgeInsets.fromLTRB(18, 2, 18, 16),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: <Widget>[
                            TextButton(
                              onPressed: () {
                                V3HapticsBridge.trigger('light_tap');
                                Navigator.of(context).pop();
                              },
                              style: TextButton.styleFrom(
                                foregroundColor: mutedInk,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 10,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              child: const Text(
                                '取消',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: _handleConfirm,
                              style: FilledButton.styleFrom(
                                backgroundColor: primaryBtnBg,
                                foregroundColor: primaryBtnFg,
                                elevation: 0,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 10,
                                ),
                                shape: const StadiumBorder(),
                              ),
                              child: const Text(
                                '确定',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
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
            ),
          ),
        ),
      ),
    );
  }
}

/// 可复用的纪念日/月历选择器组件：
/// 支持周一首列月历网格、手指左右横滑切月、年月快捷切换、最小/最大/禁用日期及自适应双态主题。
class AnniversaryDatePicker extends StatefulWidget {
  const AnniversaryDatePicker({
    super.key,
    this.value,
    required this.onChanged,
    this.minDate,
    this.maxDate,
    this.disabledDates = const <DateTime>[],
    required this.theme,
  });

  final DateTime? value;
  final ValueChanged<DateTime> onChanged;
  final DateTime? minDate;
  final DateTime? maxDate;
  final List<DateTime> disabledDates;
  final AdaptivePhotoTheme theme;

  @override
  State<AnniversaryDatePicker> createState() => _AnniversaryDatePickerState();
}

class _AnniversaryDatePickerState extends State<AnniversaryDatePicker> {
  late int _viewYear;
  late int _viewMonth;
  _PickerMode _mode = _PickerMode.days;
  int _slideDir = 0; // 1 = 向左滑动进入下一月，-1 = 向右滑动进入上一月，0 = 无方向
  int _animKey = 0;

  double _dragOffset = 0.0;
  bool _isDragging = false;

  late final ScrollController _yearScrollCtrl;

  @override
  void initState() {
    super.initState();
    final initial = _startOfDay(widget.value ?? DateTime.now());
    _viewYear = initial.year;
    _viewMonth = initial.month;
    _yearScrollCtrl = ScrollController();
  }

  @override
  void didUpdateWidget(covariant AnniversaryDatePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextValue = widget.value;
    if (nextValue != null && !_isSameDay(nextValue, oldWidget.value)) {
      _viewYear = nextValue.year;
      _viewMonth = nextValue.month;
    }
  }

  @override
  void dispose() {
    _yearScrollCtrl.dispose();
    super.dispose();
  }

  DateTime get _today => _startOfDay(DateTime.now());

  List<int> get _yearOptions {
    final endYear = widget.maxDate?.year ?? (_today.year + 2);
    final startYear = widget.minDate?.year ?? (_today.year - 15);
    if (endYear < startYear) return <int>[_viewYear];
    return <int>[for (int y = endYear; y >= startYear; y--) y];
  }

  bool _isDisabled(DateTime date) {
    final target = _startOfDay(date);
    final minD = widget.minDate != null ? _startOfDay(widget.minDate!) : null;
    final maxD = widget.maxDate != null ? _startOfDay(widget.maxDate!) : null;
    if (minD != null && target.isBefore(minD)) return true;
    if (maxD != null && target.isAfter(maxD)) return true;
    for (final d in widget.disabledDates) {
      if (_isSameDay(d, target)) return true;
    }
    return false;
  }

  void _navigateMonth(int delta) {
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _slideDir = delta > 0 ? 1 : -1;
      _animKey++;
      final nextMonth = _viewMonth + delta;
      if (nextMonth < 1) {
        _viewMonth = 12;
        _viewYear -= 1;
      } else if (nextMonth > 12) {
        _viewMonth = 1;
        _viewYear += 1;
      } else {
        _viewMonth = nextMonth;
      }
    });
  }

  void _toggleMode() {
    V3HapticsBridge.trigger('light_tap');
    final nextMode =
        _mode == _PickerMode.days ? _PickerMode.ym : _PickerMode.days;
    setState(() => _mode = nextMode);
    if (nextMode == _PickerMode.ym) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_yearScrollCtrl.hasClients) return;
        final years = _yearOptions;
        final idx = years.indexOf(_viewYear);
        if (idx >= 0) {
          final target = (idx * 68.0 - 80.0).clamp(
            0.0,
            _yearScrollCtrl.position.maxScrollExtent,
          );
          _yearScrollCtrl.jumpTo(target);
        }
      });
    }
  }

  void _jumpToToday() {
    V3HapticsBridge.trigger('light_tap');
    var target = _today;
    final minD = widget.minDate != null ? _startOfDay(widget.minDate!) : null;
    final maxD = widget.maxDate != null ? _startOfDay(widget.maxDate!) : null;
    if (minD != null && target.isBefore(minD)) {
      target = minD;
    } else if (maxD != null && target.isAfter(maxD)) {
      target = maxD;
    }
    setState(() {
      _viewYear = target.year;
      _viewMonth = target.month;
      _slideDir = 0;
      _animKey++;
      _mode = _PickerMode.days;
    });
  }

  void _onHorizontalDragStart(DragStartDetails details) {
    if (_mode != _PickerMode.days) return;
    setState(() {
      _isDragging = true;
    });
  }

  void _onHorizontalDragUpdate(DragUpdateDetails details) {
    if (!_isDragging || _mode != _PickerMode.days) return;
    setState(() {
      _dragOffset = (_dragOffset + details.delta.dx * 0.85).clamp(-110.0, 110.0);
    });
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (!_isDragging) return;
    final velocity = details.primaryVelocity ?? 0.0;
    final shouldNavigate = _dragOffset.abs() > 42.0 || velocity.abs() > 360.0;
    final int directionDelta;
    if (_dragOffset.abs() > 8.0) {
      directionDelta = _dragOffset < 0 ? 1 : -1;
    } else {
      directionDelta = velocity < 0 ? 1 : -1;
    }

    setState(() {
      _isDragging = false;
      _dragOffset = 0.0;
    });

    if (shouldNavigate) {
      _navigateMonth(directionDelta);
    }
  }

  void _onHorizontalDragCancel() {
    if (!_isDragging) return;
    setState(() {
      _isDragging = false;
      _dragOffset = 0.0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final isLight = widget.theme.isLight;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final theme = widget.theme;
    final Color primaryInk = theme.textPrimary;
    final Color secondaryInk = theme.textSecondary;
    final Color mutedInk = theme.textSecondary;
    final Color chipBg = theme.surfaceSecondary;
    final Color softCellBg = theme.surfaceSecondary.withValues(
      alpha: isLight ? 0.55 : 0.65,
    );
    final Color activeBg = theme.controlActiveBg;
    final Color activeFg = theme.controlActiveFg;
    final Color weekendRose = theme.accent;
    final Color todayFg = theme.accent;
    final Color todayBg = theme.accentSoft;
    final Color disabledInk = theme.textSecondary.withValues(
      alpha: isLight ? 0.36 : 0.30,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // 顶部年月切换栏
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 14, 10),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              InkWell(
                onTap: _toggleMode,
                borderRadius: BorderRadius.circular(999),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '$_viewYear年$_viewMonth月',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: primaryInk,
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _mode == _PickerMode.ym ? 0.5 : 0.0,
                        duration: Duration(milliseconds: reduceMotion ? 0 : 240),
                        curve: Curves.easeOutCubic,
                        child: Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: secondaryInk,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_mode == _PickerMode.days)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _MonthArrowButton(
                      tooltip: '上个月',
                      icon: Icons.chevron_left_rounded,
                      color: secondaryInk,
                      hoverColor: chipBg,
                      onTap: () => _navigateMonth(-1),
                    ),
                    const SizedBox(width: 2),
                    _MonthArrowButton(
                      tooltip: '下个月',
                      icon: Icons.chevron_right_rounded,
                      color: secondaryInk,
                      hoverColor: chipBg,
                      onTap: () => _navigateMonth(1),
                    ),
                  ],
                )
              else
                InkWell(
                  onTap: _jumpToToday,
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 11,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: chipBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '回到今天',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: secondaryInk,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        // 主体视图：月历网格 / 年月快捷选择
        AnimatedSwitcher(
          duration: Duration(milliseconds: reduceMotion ? 0 : 220),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: _mode == _PickerMode.ym
              ? _buildYearMonthView(
                  primaryInk: primaryInk,
                  secondaryInk: secondaryInk,
                  chipBg: chipBg,
                  softCellBg: softCellBg,
                  activeBg: activeBg,
                  activeFg: activeFg,
                )
              : _buildDaysView(
                  primaryInk: primaryInk,
                  mutedInk: mutedInk,
                  weekendRose: weekendRose,
                  activeBg: activeBg,
                  activeFg: activeFg,
                  todayBg: todayBg,
                  todayFg: todayFg,
                  disabledInk: disabledInk,
                  reduceMotion: reduceMotion,
                ),
        ),
      ],
    );
  }

  Widget _buildYearMonthView({
    required Color primaryInk,
    required Color secondaryInk,
    required Color chipBg,
    required Color softCellBg,
    required Color activeBg,
    required Color activeFg,
  }) {
    final years = _yearOptions;
    return Padding(
      key: const ValueKey<String>('ym-view'),
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SizedBox(
            height: 34,
            child: ListView.separated(
              controller: _yearScrollCtrl,
              scrollDirection: Axis.horizontal,
              itemCount: years.length,
              separatorBuilder: (_, _) => const SizedBox(width: 6),
              itemBuilder: (context, index) {
                final y = years[index];
                final active = y == _viewYear;
                return InkWell(
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() => _viewYear = y);
                  },
                  borderRadius: BorderRadius.circular(999),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: active ? activeBg : chipBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      '$y年',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: active ? activeFg : secondaryInk,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          StaticMatrixGrid(
            crossAxisCount: 4,
            mainAxisSpacing: 8,
            crossAxisSpacing: 8,
            childAspectRatio: 2.05,
            children: <Widget>[
              for (int idx = 0; idx < _monthsZh.length; idx++)
                _MonthTile(
                  label: _monthsZh[idx],
                  active: (idx + 1) == _viewMonth,
                  activeBg: activeBg,
                  activeFg: activeFg,
                  inactiveBg: softCellBg,
                  inactiveFg: primaryInk,
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() {
                      _viewMonth = idx + 1;
                      _slideDir = 0;
                      _animKey++;
                      _mode = _PickerMode.days;
                    });
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDaysView({
    required Color primaryInk,
    required Color mutedInk,
    required Color weekendRose,
    required Color activeBg,
    required Color activeFg,
    required Color todayBg,
    required Color todayFg,
    required Color disabledInk,
    required bool reduceMotion,
  }) {
    final cells = _getMonthGrid(_viewYear, _viewMonth);
    final rows = <List<DateTime?>>[
      for (int i = 0; i < cells.length; i += 7) cells.sublist(i, i + 7),
    ];

    return Padding(
      key: const ValueKey<String>('days-view'),
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // 星期表头（周一到周日）
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: <Widget>[
                for (int i = 0; i < _weekdaysZh.length; i++)
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(
                          _weekdaysZh[i],
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: i >= 5 ? weekendRose : mutedInk,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // 可左右横滑切月的日历网格
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragStart: _onHorizontalDragStart,
            onHorizontalDragUpdate: _onHorizontalDragUpdate,
            onHorizontalDragEnd: _onHorizontalDragEnd,
            onHorizontalDragCancel: _onHorizontalDragCancel,
            child: ClipRect(
              child: AnimatedContainer(
                duration: Duration(
                  milliseconds: (_isDragging || reduceMotion) ? 0 : 260,
                ),
                curve: Curves.easeOutCubic,
                transform: Matrix4.translationValues(_dragOffset, 0, 0),
                child: AnimatedSwitcher(
                  duration: Duration(milliseconds: reduceMotion ? 0 : 280),
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  layoutBuilder: (currentChild, previousChildren) {
                    return Stack(
                      alignment: Alignment.topCenter,
                      children: <Widget>[
                        ...previousChildren,
                        ?currentChild,
                      ],
                    );
                  },
                  transitionBuilder: (child, animation) {
                    if (reduceMotion || _slideDir == 0) {
                      return FadeTransition(opacity: animation, child: child);
                    }
                    final isIncoming =
                        child.key == ValueKey<int>(_animKey);
                    final double beginX = isIncoming
                        ? (_slideDir > 0 ? 0.12 : -0.12)
                        : (_slideDir > 0 ? -0.10 : 0.10);
                    return FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: Offset(beginX, 0),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    );
                  },
                  child: Column(
                    key: ValueKey<int>(_animKey),
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      for (final week in rows)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: <Widget>[
                              for (final cell in week)
                                Expanded(
                                  child: cell == null
                                      ? const SizedBox(height: 38)
                                      : _DayCell(
                                          date: cell,
                                          selected: _isSameDay(
                                            cell,
                                            widget.value,
                                          ),
                                          isToday: _isSameDay(cell, _today),
                                          disabled: _isDisabled(cell),
                                          primaryInk: primaryInk,
                                          activeBg: activeBg,
                                          activeFg: activeFg,
                                          todayBg: todayBg,
                                          todayFg: todayFg,
                                          disabledInk: disabledInk,
                                          reduceMotion: reduceMotion,
                                          onTap: () {
                                            V3HapticsBridge.trigger(
                                              'light_tap',
                                            );
                                            widget.onChanged(cell);
                                          },
                                        ),
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '左右滑动可切换月份 · 点击年月快速跳转',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 11,
              color: mutedInk,
            ),
          ),
        ],
      ),
    );
  }
}

class _MonthArrowButton extends StatelessWidget {
  const _MonthArrowButton({
    required this.tooltip,
    required this.icon,
    required this.color,
    required this.hoverColor,
    required this.onTap,
  });

  final String tooltip;
  final IconData icon;
  final Color color;
  final Color hoverColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        hoverColor: hoverColor,
        child: SizedBox(
          width: 32,
          height: 32,
          child: Icon(icon, size: 20, color: color),
        ),
      ),
    );
  }
}

class _MonthTile extends StatelessWidget {
  const _MonthTile({
    required this.label,
    required this.active,
    required this.activeBg,
    required this.activeFg,
    required this.inactiveBg,
    required this.inactiveFg,
    required this.onTap,
  });

  final String label;
  final bool active;
  final Color activeBg;
  final Color activeFg;
  final Color inactiveBg;
  final Color inactiveFg;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: active ? activeBg : inactiveBg,
          borderRadius: BorderRadius.circular(12),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            color: active ? activeFg : inactiveFg,
          ),
        ),
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({
    required this.date,
    required this.selected,
    required this.isToday,
    required this.disabled,
    required this.primaryInk,
    required this.activeBg,
    required this.activeFg,
    required this.todayBg,
    required this.todayFg,
    required this.disabledInk,
    required this.reduceMotion,
    required this.onTap,
  });

  final DateTime date;
  final bool selected;
  final bool isToday;
  final bool disabled;
  final Color primaryInk;
  final Color activeBg;
  final Color activeFg;
  final Color todayBg;
  final Color todayFg;
  final Color disabledInk;
  final bool reduceMotion;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Color textColor = disabled
        ? disabledInk
        : selected
            ? activeFg
            : isToday
                ? todayFg
                : primaryInk;

    final Widget circle = AnimatedContainer(
      duration: Duration(milliseconds: reduceMotion ? 0 : 180),
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected
            ? activeBg
            : (isToday && !disabled ? todayBg : Colors.transparent),
        boxShadow: selected
            ? <BoxShadow>[
                BoxShadow(
                  color: activeBg.withValues(alpha: 0.24),
                  blurRadius: 8,
                  offset: const Offset(0, 3),
                ),
              ]
            : null,
      ),
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Text(
            '${date.day}',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight:
                  (selected || isToday) ? FontWeight.w600 : FontWeight.w400,
              color: textColor,
            ),
          ),
          if (isToday && !selected && !disabled)
            Positioned(
              bottom: 4,
              child: Container(
                width: 4,
                height: 4,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: todayFg,
                ),
              ),
            ),
        ],
      ),
    );

    return Center(
      child: SizedBox(
        height: 38,
        child: InkWell(
          onTap: disabled ? null : onTap,
          borderRadius: BorderRadius.circular(999),
          child: Center(
            child: selected && !reduceMotion
                ? TweenAnimationBuilder<double>(
                    key: ValueKey<String>(
                      'sel-${date.year}-${date.month}-${date.day}',
                    ),
                    tween: Tween<double>(begin: 0.78, end: 1.0),
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutBack,
                    builder: (context, scale, child) {
                      return Transform.scale(scale: scale, child: child);
                    },
                    child: circle,
                  )
                : circle,
          ),
        ),
      ),
    );
  }
}
