import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/rituals_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/lunar_calendar.dart';
import 'anniversary_date_picker.dart';
import 'glass_toast.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';

/// 瘦身版 B 轻分段半屏面板的页签枚举。
enum CoupleHubTab { anniversaries, profile }

/// 展示《与你同框》瘦身版 B 轻分段半屏极简面板（纪念日 | 双人档案）。
Future<void> showCoupleAnniversarySheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  CoupleHubTab initialTab = CoupleHubTab.anniversaries,
  RitualsStore? ritualsStore,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x661C1917),
    builder: (sheetCtx) => _CoupleAnniversarySheet(
      libraryStore: libraryStore,
      theme: theme,
      initialTab: initialTab,
      ritualsStore: ritualsStore,
    ),
  );
}

class _CoupleAnniversarySheet extends StatefulWidget {
  const _CoupleAnniversarySheet({
    required this.libraryStore,
    required this.theme,
    required this.initialTab,
    this.ritualsStore,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme theme;
  final CoupleHubTab initialTab;
  final RitualsStore? ritualsStore;

  @override
  State<_CoupleAnniversarySheet> createState() =>
      _CoupleAnniversarySheetState();
}

class _CoupleAnniversarySheetState extends State<_CoupleAnniversarySheet> {
  late CoupleHubTab _activeTab;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _sigCtrl;
  bool _savingProfile = false;
  bool _editorOpen = false;
  bool _popped = false;
  String? _profileError;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _nameCtrl = TextEditingController(text: widget.libraryStore.coupleLabel);
    _sigCtrl = TextEditingController(text: widget.libraryStore.coupleSignature);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _sigCtrl.dispose();
    super.dispose();
  }

  void _safePop() {
    if (_popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  Future<void> _openEditor({AnniversaryItem? existing}) async {
    if (_editorOpen) return;
    _editorOpen = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      final result = await showModalBottomSheet<_AnniversaryEditorOutcome>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        barrierColor: const Color(0x521C1917),
        builder: (editorCtx) => _AnniversaryEditorSheet(
          libraryStore: widget.libraryStore,
          theme: widget.theme,
          existing: existing,
          ritualsStore: widget.ritualsStore,
        ),
      );
      if (!mounted || result == null) return;
      final String message = switch (result) {
        _AnniversaryEditorOutcome.added => '已添加纪念日',
        _AnniversaryEditorOutcome.updated => '已更新纪念日',
        _AnniversaryEditorOutcome.deleted => '已删除纪念日',
      };
      GlassToast.show(
        context,
        message,
        theme: widget.theme,
        icon: result == _AnniversaryEditorOutcome.deleted
            ? Icons.delete_outline_rounded
            : Icons.check_circle_outline_rounded,
      );
    } finally {
      _editorOpen = false;
    }
  }

  Future<void> _saveProfile() async {
    if (_savingProfile) return;
    setState(() {
      _savingProfile = true;
      _profileError = null;
    });
    try {
      final store = widget.libraryStore;
      store.updateCoupleProfile(
        coupleLabel: _nameCtrl.text,
        signature: _sigCtrl.text,
      );
      await store.flushChanges();
      if (!mounted) return;
      _safePop();
    } catch (_) {
      if (mounted) {
        setState(() => _profileError = '档案尚未保存，请重试。');
      }
    } finally {
      if (mounted) {
        setState(() => _savingProfile = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final isLight = theme.isLight;
    final bool isTopRoute = ModalRoute.of(context)?.isCurrent ?? true;
    final double effectiveInset = isTopRoute
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final screenSize = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final safeTop = padding.top;
    final safeBottom = padding.bottom;
    final bool isNarrow = screenSize.width <= 340;
    final double hPad = isNarrow ? 16.0 : 22.0;

    final Color sheetBg = theme.paperFrameBg;
    final Color segmentTrackBg = isLight
        ? theme.surfaceSecondary
        : theme.canvasBase;
    final Color segmentActiveBg = isLight
        ? theme.paperFrameBg
        : theme.surfaceSecondary;
    final Color addPillBg = theme.surfaceSecondary;
    final Color handleColor = theme.textSecondary.withValues(
      alpha: isLight ? 0.28 : 0.34,
    );
    final Color shadowInk =
        isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);
    final double avail =
        (screenSize.height - effectiveInset - safeTop).clamp(120.0, 560.0);
    final double maxHeight = effectiveInset > 0 ? avail : (avail * 0.86);

    return Padding(
      padding: EdgeInsets.only(bottom: effectiveInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Container(
          key: const Key('couple_anniversary_sheet'),
          decoration: BoxDecoration(
            color: sheetBg,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(28),
            ),
            border: Border(
              top: BorderSide(
                color: theme.cardBorderColor,
                width: 0.6,
              ),
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(alpha: isLight ? 0.10 : 0.36),
                blurRadius: 28,
                offset: const Offset(0, -6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              // 顶部居中极淡细拉手
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 14),
                child: Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: handleColor,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
              // 顶部控制行：左轻分段胶囊贴左 + 右极简「+ 添加」贴右缘
              Padding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerLeft,
                          child: Container(
                            padding: const EdgeInsets.all(3.5),
                            decoration: BoxDecoration(
                              color: segmentTrackBg,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                _SegmentPillButton(
                                  buttonKey: const Key(
                                    'couple_tab_anniversaries',
                                  ),
                                  label: '纪念日',
                                  selected: _activeTab ==
                                      CoupleHubTab.anniversaries,
                                  activeBg: segmentActiveBg,
                                  theme: theme,
                                  compact: isNarrow,
                                  onTap: () {
                                    if (_activeTab ==
                                        CoupleHubTab.anniversaries) {
                                      return;
                                    }
                                    V3HapticsBridge.trigger('glass_switch');
                                    setState(
                                      () => _activeTab =
                                          CoupleHubTab.anniversaries,
                                    );
                                  },
                                ),
                                _SegmentPillButton(
                                  buttonKey: const Key('couple_tab_profile'),
                                  label: '双人档案',
                                  selected: _activeTab == CoupleHubTab.profile,
                                  activeBg: segmentActiveBg,
                                  theme: theme,
                                  compact: isNarrow,
                                  onTap: () {
                                    if (_activeTab == CoupleHubTab.profile) {
                                      return;
                                    }
                                    V3HapticsBridge.trigger('glass_switch');
                                    setState(
                                      () => _activeTab = CoupleHubTab.profile,
                                    );
                                  },
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (_activeTab == CoupleHubTab.anniversaries) ...<Widget>[
                      const SizedBox(width: 10),
                      SpringPressable(
                        key: const Key('anniversary_add_btn'),
                        onTap: () => _openEditor(),
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: isNarrow ? 12 : 16,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: addPillBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.add_rounded,
                                size: 15.5,
                                color: theme.textPrimary,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '添加',
                                maxLines: 1,
                                softWrap: false,
                                style: ThemeTypography.bodyStyle(
                                  color: theme.textPrimary,
                                  fontSize: 13.5,
                                  height: 1.15,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              // 内容区（支持窄屏与键盘弹出平滑滚动）
              Flexible(
                child: AnimatedBuilder(
                  animation: widget.libraryStore,
                  builder: (context, _) {
                    return SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(
                        hPad,
                        2,
                        hPad,
                        (safeBottom > 0 ? safeBottom : 14) + 10,
                      ),
                      child: _activeTab == CoupleHubTab.anniversaries
                          ? _buildAnniversariesTab(theme)
                          : _buildProfileTab(theme),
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

  Widget _buildAnniversariesTab(AdaptivePhotoTheme theme) {
    final resolvedList = widget.libraryStore.resolveAnniversariesOn(
      DateTime.now(),
    );
    const double indicatorGutter = 14.0;

    if (resolvedList.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              '还没有记录纪念日，点右上角「+ 添加」开始吧',
              textAlign: TextAlign.center,
              style: ThemeTypography.bodyStyle(
                color: theme.textSecondary,
                fontSize: 13.5,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 14),
            SpringPressable(
              onTap: () => _openEditor(),
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: theme.surfaceSecondary,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '+ 添加第一个纪念日',
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 13.0,
                    height: 1.15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(left: indicatorGutter, bottom: 6),
          child: Text(
            '首页自动展示最近的一个',
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 12.0,
            ),
          ),
        ),
        for (int i = 0; i < resolvedList.length; i++) ...<Widget>[
          _AnniversaryListRow(
            resolved: resolvedList[i],
            isNearest: i == 0,
            indicatorGutter: indicatorGutter,
            theme: theme,
            onTap: () => _openEditor(existing: resolvedList[i].item),
          ),
          if (i < resolvedList.length - 1)
            Padding(
              padding: const EdgeInsets.only(left: indicatorGutter),
              child: Divider(
                height: 0.6,
                thickness: 0.6,
                color: theme.dividerColor,
              ),
            ),
        ],
        const SizedBox(height: 18),
        Center(
          child: Text(
            '点击条目可修改或删除',
            style: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 11.5,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProfileTab(AdaptivePhotoTheme theme) {
    final Color fieldBg = theme.isLight
        ? theme.surfaceSecondary.withValues(alpha: 0.55)
        : theme.surfaceSecondary.withValues(alpha: 0.85);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          '使用 & 连接两位名字，翻面写悄悄话会自动同步切换署名',
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 12.0,
            height: 1.45,
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '情侣署名',
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 12.0,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          key: const Key('couple_profile_label_input'),
          controller: _nameCtrl,
          style: ThemeTypography.bodyStyle(
            color: theme.textPrimary,
            fontSize: 15.0,
          ),
          cursorColor: theme.accent,
          decoration: InputDecoration(
            hintText: '我 & 你',
            hintStyle: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 14.5,
            ),
            filled: true,
            fillColor: fieldBg,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: theme.accent, width: 1.0),
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          '专属画册签名',
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 12.0,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          key: const Key('couple_profile_signature_input'),
          controller: _sigCtrl,
          maxLength: 32,
          style: ThemeTypography.bodyStyle(
            color: theme.textPrimary,
            fontSize: 14.5,
          ),
          cursorColor: theme.accent,
          decoration: InputDecoration(
            hintText: '把并肩看过的光影，都收进私人画册',
            hintStyle: ThemeTypography.bodyStyle(
              color: theme.textSecondary,
              fontSize: 13.5,
            ),
            counterStyle: ThemeTypography.metaStyle(
              color: theme.textSecondary,
              fontSize: 11.0,
            ),
            filled: true,
            fillColor: fieldBg,
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide(color: theme.accent, width: 1.0),
            ),
          ),
        ),
        if (_profileError case final error?) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            error,
            style: ThemeTypography.metaStyle(
              color: theme.dangerColor,
              fontSize: 12.0,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            TextButton(
              onPressed: _savingProfile ? null : _safePop,
              style: TextButton.styleFrom(
                foregroundColor: theme.textSecondary,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                shape: const StadiumBorder(),
              ),
              child: Text(
                '取消',
                style: ThemeTypography.bodyStyle(
                  color: theme.textSecondary,
                  fontSize: 13.5,
                  height: 1.15,
                ),
              ),
            ),
            const SizedBox(width: 8),
            SpringPressable(
              key: const Key('couple_profile_save_btn'),
              onTap: _savingProfile ? null : _saveProfile,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: theme.controlActiveBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  _savingProfile ? '保存中…' : '保存档案',
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 13.5,
                    height: 1.15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SegmentPillButton extends StatelessWidget {
  const _SegmentPillButton({
    required this.buttonKey,
    required this.label,
    required this.selected,
    required this.activeBg,
    required this.theme,
    required this.compact,
    required this.onTap,
  });

  final Key buttonKey;
  final String label;
  final bool selected;
  final Color activeBg;
  final AdaptivePhotoTheme theme;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final pack = theme.pack;
    final Duration duration = pack.effectiveSwitchDuration(context);

    return GestureDetector(
      key: buttonKey,
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: AnimatedContainer(
        duration: duration,
        curve: pack.switchCurve,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 14 : 18,
          vertical: 7.5,
        ),
        decoration: BoxDecoration(
          color: selected ? activeBg : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
          boxShadow: selected && theme.isLight
              ? <BoxShadow>[
                  BoxShadow(
                    color: const Color(0xFF2F2A26).withValues(alpha: 0.06),
                    blurRadius: 8,
                    offset: const Offset(0, 2),
                  ),
                ]
              : const <BoxShadow>[],
        ),
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: ThemeTypography.bodyStyle(
            color: selected ? theme.textPrimary : theme.textSecondary,
            fontSize: 13.5,
            height: 1.15,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}

class _AnniversaryListRow extends StatelessWidget {
  const _AnniversaryListRow({
    required this.resolved,
    required this.isNearest,
    required this.indicatorGutter,
    required this.theme,
    required this.onTap,
  });

  final ResolvedAnniversary resolved;
  final bool isNearest;
  final double indicatorGutter;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      key: ValueKey<String>('anniversary_row_${resolved.item.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: <Widget>[
            SizedBox(
              width: indicatorGutter,
              child: isNearest
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: Container(
                        key: const Key('anniversary_nearest_indicator'),
                        width: 2.5,
                        height: 38,
                        decoration: BoxDecoration(
                          color: theme.accent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    resolved.item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 16.0,
                      height: 1.25,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: <Widget>[
                      Flexible(
                        child: Text(
                          resolved.panelSubtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 12.5,
                            height: 1.25,
                          ),
                        ),
                      ),
                      if (resolved.item.reminderEnabled) ...<Widget>[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.notifications_none_rounded,
                          size: 13,
                          color: theme.accent,
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 112),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text(
                  resolved.panelCountdownLabel,
                  maxLines: 1,
                  softWrap: false,
                  textAlign: TextAlign.right,
                  style: ThemeTypography.numeralStyle(
                    color: isNearest ? theme.accent : theme.textSecondary,
                    fontSize: 14.5,
                    fontWeight: isNearest ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: theme.textSecondary,
            ),
          ],
        ),
      ),
    );
  }
}

enum _AnniversaryEditorOutcome { added, updated, deleted }

class _AnniversaryEditorSheet extends StatefulWidget {
  const _AnniversaryEditorSheet({
    required this.libraryStore,
    required this.theme,
    this.existing,
    this.ritualsStore,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme theme;
  final AnniversaryItem? existing;
  final RitualsStore? ritualsStore;

  @override
  State<_AnniversaryEditorSheet> createState() =>
      _AnniversaryEditorSheetState();
}

class _AnniversaryEditorSheetState extends State<_AnniversaryEditorSheet> {
  static const List<String> _presetTitles = <String>[
    '在一起',
    'TA 的生日',
    '结婚纪念',
    '首次旅行',
  ];

  static const List<({int days, String label})> _leadDayOptions =
      <({int days, String label})>[
        (days: 7, label: '提前 7 天'),
        (days: 3, label: '提前 3 天'),
        (days: 1, label: '提前 1 天'),
        (days: 0, label: '当天'),
      ];

  late final TextEditingController _titleCtrl;
  late String _dateText;
  late bool _repeatYearly;
  late bool _isPrimary;
  late String _calendarType;
  late int _lunarYear;
  late int _lunarMonth;
  late int _lunarDay;
  late bool _isLeapMonth;
  late Set<int> _selectedLeadDays;
  late bool _reminderEnabled;
  bool _busy = false;
  bool _popped = false;
  String? _errorText;

  bool get _isEditing => widget.existing != null;
  bool get _isLunar => _calendarType == AnniversaryItem.calendarTypeLunar;

  bool get _currentLunarYearHasMatchingLeapMonth =>
      LunarCalendar.leapMonthOfYear(_lunarYear) == _lunarMonth;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final todayLunar =
        LunarCalendar.solarToLunar(today) ??
        LunarDate(year: today.year, month: today.month, day: today.day);

    final existing = widget.existing;
    if (existing != null) {
      _titleCtrl = TextEditingController(text: existing.title);
      _dateText = existing.date;
      _repeatYearly = existing.repeatYearly;
      _isPrimary = existing.isPrimary;
      _calendarType = existing.calendarType;
      _selectedLeadDays = Set<int>.from(existing.leadDays);
      _reminderEnabled = existing.reminderEnabled;

      if (existing.isLunar) {
        final parsed = existing.parsedLunarDate ?? todayLunar;
        _lunarYear = parsed.year;
        _lunarMonth = parsed.month;
        _lunarDay = parsed.day;
        _isLeapMonth = parsed.isLeapMonth;
      } else {
        final solar = _parseInitialPickerDate(existing.date);
        final converted = LunarCalendar.solarToLunar(solar) ?? todayLunar;
        _lunarYear = converted.year;
        _lunarMonth = converted.month;
        _lunarDay = converted.day;
        _isLeapMonth = converted.isLeapMonth;
      }
    } else {
      _titleCtrl = TextEditingController();
      _dateText = _formatYmd(today);
      _repeatYearly = true;
      _isPrimary = false;
      _calendarType = AnniversaryItem.calendarTypeSolar;
      _lunarYear = todayLunar.year;
      _lunarMonth = todayLunar.month;
      _lunarDay = todayLunar.day;
      _isLeapMonth = todayLunar.isLeapMonth;
      _selectedLeadDays = Set<int>.from(AnniversaryItem.defaultLeadDays);
      _reminderEnabled = false;
    }
  }

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  String _formatYmd(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y.$m.$d';
  }

  String _formatLunarStorageDate() {
    return '${_lunarYear.toString().padLeft(4, '0')}.'
        '${_lunarMonth.toString().padLeft(2, '0')}.'
        '${_lunarDay.toString().padLeft(2, '0')}';
  }

  String _displayDateValue() {
    if (!_isLunar) {
      return _dateText.isEmpty ? '请选择日期' : _dateText;
    }
    final lunarText = LunarCalendar.formatLunarDate(
      LunarDate(
        year: _lunarYear,
        month: _lunarMonth,
        day: _lunarDay,
        isLeapMonth: _isLeapMonth,
      ),
      includeYear: true,
      withPrefix: false,
    );
    return lunarText.isEmpty ? '请选择农历日期' : lunarText;
  }

  String? _lunarSolarReferenceText() {
    if (!_isLunar) return null;
    final solar = LunarCalendar.lunarToSolar(
      _lunarYear,
      _lunarMonth,
      _lunarDay,
      isLeapMonth: _isLeapMonth,
    );
    if (solar == null) return null;
    return '对应公历 ${_formatYmd(solar)}';
  }

  DateTime _parseInitialPickerDate(String raw) {
    final normalized = AlbumLibraryStore.normalizeAnniversaryDate(raw);
    if (normalized != null) {
      final parts = normalized.split('.');
      return DateTime(
        int.parse(parts[0]),
        int.parse(parts[1]),
        int.parse(parts[2]),
      );
    }
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  void _switchCalendarType(String nextType) {
    if (_busy || _calendarType == nextType) return;
    V3HapticsBridge.trigger('glass_switch');
    setState(() {
      _errorText = null;
      if (nextType == AnniversaryItem.calendarTypeLunar) {
        final solar = _parseInitialPickerDate(_dateText);
        final lunar = LunarCalendar.solarToLunar(solar);
        if (lunar != null) {
          _lunarYear = lunar.year;
          _lunarMonth = lunar.month;
          _lunarDay = lunar.day;
          _isLeapMonth = lunar.isLeapMonth;
        }
        _calendarType = AnniversaryItem.calendarTypeLunar;
      } else {
        final solar = LunarCalendar.lunarToSolar(
          _lunarYear,
          _lunarMonth,
          _lunarDay,
          isLeapMonth: _isLeapMonth,
        );
        if (solar != null) {
          _dateText = _formatYmd(solar);
        }
        _calendarType = AnniversaryItem.calendarTypeSolar;
      }
    });
  }

  void _safePop(_AnniversaryEditorOutcome? result) {
    if (_popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _popped = true;
    Navigator.of(context).pop(result);
  }

  Future<void> _pickDate() async {
    if (_isLunar) {
      await _pickLunarDate();
      return;
    }
    final now = DateTime.now();
    final initial = _parseInitialPickerDate(_dateText);
    final firstDate = DateTime(1970, 1, 1);
    final defaultLast = _repeatYearly
        ? DateTime(now.year + 1, 12, 31)
        : DateTime(now.year + 10, 12, 31);
    final lastDate = initial.isAfter(defaultLast) ? initial : defaultLast;
    final picked = await showAnniversaryDatePickerDialog(
      context,
      initialDate: initial,
      firstDate: firstDate,
      lastDate: lastDate,
      theme: widget.theme,
      headerTitle: _repeatYearly ? '选择相爱纪念日' : '选择目标日期',
    );
    if (picked != null && mounted) {
      setState(() {
        _dateText = _formatYmd(picked);
        _errorText = null;
      });
    }
  }

  Future<void> _pickLunarDate() async {
    final picked = await showModalBottomSheet<LunarDate>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0x521C1917),
      builder: (_) => _LunarDatePickerSheet(
        theme: widget.theme,
        initial: LunarDate(
          year: _lunarYear,
          month: _lunarMonth,
          day: _lunarDay,
          isLeapMonth: _isLeapMonth,
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _lunarYear = picked.year;
        _lunarMonth = picked.month;
        _lunarDay = picked.day;
        _isLeapMonth = picked.isLeapMonth;
        _errorText = null;
      });
    }
  }

  Future<void> _toggleReminder(bool enabled) async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _reminderEnabled = enabled;
      if (enabled && _selectedLeadDays.isEmpty) {
        _selectedLeadDays = Set<int>.from(AnniversaryItem.defaultLeadDays);
      }
    });
    if (enabled && widget.ritualsStore != null) {
      unawaited(widget.ritualsStore!.requestNotificationPermission());
    }
  }

  Future<void> _save() async {
    if (_busy) return;
    final cleanTitle = _titleCtrl.text.trim();
    if (cleanTitle.isEmpty) {
      setState(() => _errorText = '请输入纪念日名称');
      return;
    }

    final String effectiveDate;
    final bool effectiveIsLeap;
    if (_isLunar) {
      effectiveIsLeap = _isLeapMonth && _currentLunarYearHasMatchingLeapMonth;
      final lunarDateText = _formatLunarStorageDate();
      if (AnniversaryItem.normalizeLunarDate(
            lunarDateText,
            isLeapMonth: effectiveIsLeap,
          ) ==
          null) {
        setState(() => _errorText = '请选择有效农历日期');
        return;
      }
      effectiveDate = lunarDateText;
    } else {
      effectiveIsLeap = false;
      if (AlbumLibraryStore.normalizeAnniversaryDate(_dateText) == null) {
        setState(() => _errorText = '请选择有效日期');
        return;
      }
      effectiveDate = _dateText;
    }

    final leadDays = AnniversaryItem.normalizeLeadDays(_selectedLeadDays);

    setState(() {
      _busy = true;
      _errorText = null;
    });
    final store = widget.libraryStore;
    final snapshot = store.captureAnniversarySnapshot();
    var mutated = false;
    try {
      if (_isEditing) {
        mutated = store.updateAnniversary(
          widget.existing!.id,
          title: cleanTitle,
          date: effectiveDate,
          repeatYearly: _repeatYearly,
          isPrimary: _isPrimary,
          calendarType: _calendarType,
          isLeapMonth: effectiveIsLeap,
          leadDays: leadDays,
          reminderEnabled: _reminderEnabled,
        );
      } else {
        store.addAnniversary(
          title: cleanTitle,
          date: effectiveDate,
          repeatYearly: _repeatYearly,
          isPrimary: _isPrimary,
          calendarType: _calendarType,
          isLeapMonth: effectiveIsLeap,
          leadDays: leadDays,
          reminderEnabled: _reminderEnabled,
        );
        mutated = true;
      }
      await store.flushChanges();
      if (widget.ritualsStore != null) {
        unawaited(widget.ritualsStore!.syncFromLibrary(store));
      }
      if (!mounted) return;
      _safePop(
        _isEditing
            ? _AnniversaryEditorOutcome.updated
            : _AnniversaryEditorOutcome.added,
      );
    } on FormatException {
      if (mutated) store.restoreAnniversarySnapshot(snapshot);
      if (mounted) setState(() => _errorText = '请选择有效日期');
    } catch (_) {
      if (mutated) store.restoreAnniversarySnapshot(snapshot);
      if (mounted) setState(() => _errorText = '保存失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final existing = widget.existing;
    if (_busy || existing == null) return;
    setState(() {
      _busy = true;
      _errorText = null;
    });
    final store = widget.libraryStore;
    final snapshot = store.captureAnniversarySnapshot();
    var deleted = false;
    try {
      deleted = store.deleteAnniversary(existing.id);
      await store.flushChanges();
      if (widget.ritualsStore != null) {
        unawaited(widget.ritualsStore!.syncFromLibrary(store));
      }
      if (!mounted) return;
      _safePop(_AnniversaryEditorOutcome.deleted);
    } catch (_) {
      if (deleted) store.restoreAnniversarySnapshot(snapshot);
      if (mounted) setState(() => _errorText = '删除失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final isLight = theme.isLight;
    final bool isTopRoute = ModalRoute.of(context)?.isCurrent ?? true;
    final double effectiveInset = isTopRoute
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final screenSize = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final safeTop = padding.top;
    final safeBottom = padding.bottom;
    final double hPad = screenSize.width <= 340 ? 16.0 : 22.0;
    final Color fieldBg = isLight
        ? theme.surfaceSecondary.withValues(alpha: 0.55)
        : theme.surfaceSecondary.withValues(alpha: 0.85);
    final Color shadowInk =
        isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);
    final double avail =
        (screenSize.height - effectiveInset - safeTop).clamp(120.0, 560.0);
    final double maxHeight = effectiveInset > 0 ? avail : (avail * 0.90);

    return Padding(
      padding: EdgeInsets.only(bottom: effectiveInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Container(
          key: const Key('anniversary_editor_sheet'),
          decoration: BoxDecoration(
            color: theme.paperFrameBg,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(28),
            ),
            border: Border(
              top: BorderSide(color: theme.cardBorderColor, width: 0.6),
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(alpha: isLight ? 0.10 : 0.36),
                blurRadius: 28,
                offset: const Offset(0, -6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 10, bottom: 10),
                child: Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: theme.textSecondary.withValues(
                        alpha: isLight ? 0.28 : 0.34,
                      ),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
              // 顶部标题与右侧「保存」按钮
              Padding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        _isEditing ? '编辑纪念日' : '添加纪念日',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 16.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    SpringPressable(
                      key: const Key('anniversary_editor_save_btn'),
                      onTap: _busy ? null : _save,
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 7.5,
                        ),
                        decoration: BoxDecoration(
                          color: theme.accent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          _busy ? '保存中…' : '保存',
                          style: ThemeTypography.bodyStyle(
                            color: theme.onAccent,
                            fontSize: 13.0,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  padding: EdgeInsets.fromLTRB(
                    hPad,
                    2,
                    hPad,
                    (safeBottom > 0 ? safeBottom : 14) + 10,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      TextField(
                        key: const Key('anniversary_title_input'),
                        controller: _titleCtrl,
                        enabled: !_busy,
                        maxLength: 18,
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 15.0,
                        ),
                        cursorColor: theme.accent,
                        decoration: InputDecoration(
                          hintText: '纪念日名称（如 在一起、TA 的生日）',
                          hintStyle: ThemeTypography.bodyStyle(
                            color: theme.textSecondary,
                            fontSize: 13.5,
                          ),
                          counterText: '',
                          filled: true,
                          fillColor: fieldBg,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide.none,
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                            borderSide: BorderSide(
                              color: theme.accent,
                              width: 1.0,
                            ),
                          ),
                        ),
                        onChanged: (_) {
                          if (_errorText != null) {
                            setState(() => _errorText = null);
                          }
                        },
                      ),
                      const SizedBox(height: 10),
                      // 快捷名称建议芯片
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          for (final preset in _presetTitles)
                            SpringPressable(
                              onTap: _busy
                                  ? null
                                  : () {
                                      V3HapticsBridge.trigger('light_tap');
                                      setState(() {
                                        _titleCtrl.text = preset;
                                        _titleCtrl.selection =
                                            TextSelection.collapsed(
                                          offset: preset.length,
                                        );
                                        _errorText = null;
                                        if (!_isEditing &&
                                            preset == '在一起' &&
                                            !widget.libraryStore.anniversaries
                                                .any((e) => e.isPrimary)) {
                                          _isPrimary = true;
                                        }
                                      });
                                    },
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: theme.surfaceSecondary,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  preset,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textPrimary,
                                    fontSize: 12.0,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      // 历法选择行（公历 / 农历）
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: <Widget>[
                            Text(
                              '历法',
                              style: ThemeTypography.bodyStyle(
                                color: theme.textPrimary,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerRight,
                                child: FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerRight,
                                  child: Container(
                                    padding: const EdgeInsets.all(3),
                                    decoration: BoxDecoration(
                                      color: isLight
                                          ? theme.surfaceSecondary
                                          : theme.canvasBase,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        _SegmentPillButton(
                                          buttonKey: const Key(
                                            'anniversary_calendar_solar',
                                          ),
                                          label: '公历',
                                          selected: !_isLunar,
                                          activeBg: isLight
                                              ? theme.paperFrameBg
                                              : theme.surfaceSecondary,
                                          theme: theme,
                                          compact: true,
                                          onTap: () => _switchCalendarType(
                                            AnniversaryItem.calendarTypeSolar,
                                          ),
                                        ),
                                        _SegmentPillButton(
                                          buttonKey: const Key(
                                            'anniversary_calendar_lunar',
                                          ),
                                          label: '农历',
                                          selected: _isLunar,
                                          activeBg: isLight
                                              ? theme.paperFrameBg
                                              : theme.surfaceSecondary,
                                          theme: theme,
                                          compact: true,
                                          onTap: () => _switchCalendarType(
                                            AnniversaryItem.calendarTypeLunar,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Divider(
                        height: 0.6,
                        thickness: 0.6,
                        color: theme.dividerColor,
                      ),
                      // 日期选择行
                      InkWell(
                        key: const Key('anniversary_date_picker_row'),
                        onTap: _busy ? null : _pickDate,
                        borderRadius: BorderRadius.circular(12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Row(
                            children: <Widget>[
                              Text(
                                _isLunar ? '农历日期' : '日期',
                                style: ThemeTypography.bodyStyle(
                                  color: theme.textPrimary,
                                  fontSize: 14.5,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      _displayDateValue(),
                                      textAlign: TextAlign.right,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.numeralStyle(
                                        color: theme.accent,
                                        fontSize: 14.5,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    if (_lunarSolarReferenceText()
                                        case final refText?) ...<Widget>[
                                      const SizedBox(height: 2),
                                      Text(
                                        refText,
                                        textAlign: TextAlign.right,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.metaStyle(
                                          color: theme.textSecondary,
                                          fontSize: 11.5,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 17,
                                color: theme.textSecondary,
                              ),
                            ],
                          ),
                        ),
                      ),
                      if (_isLunar) ...<Widget>[
                        Divider(
                          height: 0.6,
                          thickness: 0.6,
                          color: theme.dividerColor,
                        ),
                        _EditorToggleRow(
                          switchKey: const Key('anniversary_leap_switch'),
                          title: '闰月',
                          subtitle: _currentLunarYearHasMatchingLeapMonth
                              ? '$_lunarYear 年有闰${LunarCalendar.formatMonthOnly(_lunarMonth)}，平年将自动按正${LunarCalendar.formatMonthOnly(_lunarMonth)}计算'
                              : '$_lunarYear 年无闰${LunarCalendar.formatMonthOnly(_lunarMonth)}',
                          value:
                              _isLeapMonth &&
                              _currentLunarYearHasMatchingLeapMonth,
                          theme: theme,
                          onChanged:
                              _busy || !_currentLunarYearHasMatchingLeapMonth
                              ? null
                              : (v) {
                                  final maxDays = v
                                      ? LunarCalendar.leapMonthDays(_lunarYear)
                                      : LunarCalendar.monthDays(
                                          _lunarYear,
                                          _lunarMonth,
                                        );
                                  setState(() {
                                    _isLeapMonth = v;
                                    if (_lunarDay > maxDays && maxDays > 0) {
                                      _lunarDay = maxDays;
                                    }
                                  });
                                },
                        ),
                      ],
                      Divider(
                        height: 0.6,
                        thickness: 0.6,
                        color: theme.dividerColor,
                      ),
                      // 每年重复开关
                      _EditorToggleRow(
                        switchKey: const Key('anniversary_repeat_switch'),
                        title: '每年重复',
                        subtitle: '开启每年循环提醒，关闭为单次倒数',
                        value: _repeatYearly,
                        theme: theme,
                        onChanged: _busy
                            ? null
                            : (v) => setState(() => _repeatYearly = v),
                      ),
                      Divider(
                        height: 0.6,
                        thickness: 0.6,
                        color: theme.dividerColor,
                      ),
                      // 主纪念日开关
                      _EditorToggleRow(
                        switchKey: const Key('anniversary_primary_switch'),
                        title: '同步顶部相伴天数',
                        subtitle: '设为在一起主纪念日，显示在首页顶栏',
                        value: _isPrimary,
                        theme: theme,
                        onChanged: _busy
                            ? null
                            : (v) => setState(() => _isPrimary = v),
                      ),
                      Divider(
                        height: 0.6,
                        thickness: 0.6,
                        color: theme.dividerColor,
                      ),
                      // 离线本地提醒总开关
                      _EditorToggleRow(
                        switchKey: const Key('anniversary_reminder_switch'),
                        title: '离线到期提醒',
                        subtitle: '100% 本地定时通知提醒，无需联网',
                        value: _reminderEnabled,
                        theme: theme,
                        onChanged: _busy
                            ? null
                            : (v) => unawaited(_toggleReminder(v)),
                      ),
                      if (_reminderEnabled) ...<Widget>[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: <Widget>[
                              for (final opt in _leadDayOptions)
                                SpringPressable(
                                  key: ValueKey<String>(
                                    'anniversary_lead_day_${opt.days}',
                                  ),
                                  onTap: _busy
                                      ? null
                                      : () {
                                          V3HapticsBridge.trigger('light_tap');
                                          setState(() {
                                            if (_selectedLeadDays.contains(
                                              opt.days,
                                            )) {
                                              if (_selectedLeadDays.length >
                                                  1) {
                                                _selectedLeadDays.remove(
                                                  opt.days,
                                                );
                                              }
                                            } else {
                                              _selectedLeadDays.add(opt.days);
                                            }
                                          });
                                        },
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 11,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color:
                                          _selectedLeadDays.contains(opt.days)
                                          ? theme.controlActiveBg
                                          : theme.surfaceSecondary,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color:
                                            _selectedLeadDays.contains(opt.days)
                                            ? theme.controlActiveBg
                                            : theme.cardBorderColor,
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Text(
                                      opt.label,
                                      style: ThemeTypography.metaStyle(
                                        color:
                                            _selectedLeadDays.contains(opt.days)
                                            ? theme.controlActiveFg
                                            : theme.textPrimary,
                                        fontSize: 12.0,
                                        fontWeight:
                                            _selectedLeadDays.contains(opt.days)
                                            ? FontWeight.w600
                                            : FontWeight.w400,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (_errorText case final err?) ...<Widget>[
                        const SizedBox(height: 8),
                        Text(
                          err,
                          style: ThemeTypography.metaStyle(
                            color: theme.dangerColor,
                            fontSize: 12.0,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      if (_isEditing) ...<Widget>[
                        const SizedBox(height: 14),
                        Center(
                          child: TextButton(
                            key: const Key('anniversary_delete_btn'),
                            onPressed: _busy ? null : _delete,
                            style: TextButton.styleFrom(
                              foregroundColor: theme.dangerColor,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 10,
                              ),
                              shape: const StadiumBorder(),
                            ),
                            child: Text(
                              '删除纪念日',
                              style: ThemeTypography.bodyStyle(
                                color: theme.dangerColor,
                                fontSize: 13.5,
                                height: 1.15,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EditorToggleRow extends StatelessWidget {
  const _EditorToggleRow({
    required this.switchKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.theme,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final String subtitle;
  final bool value;
  final AdaptivePhotoTheme theme;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14.5,
                    height: 1.25,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.5,
                    height: 1.3,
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
}

class _LunarDatePickerSheet extends StatefulWidget {
  const _LunarDatePickerSheet({
    required this.theme,
    required this.initial,
  });

  final AdaptivePhotoTheme theme;
  final LunarDate initial;

  @override
  State<_LunarDatePickerSheet> createState() => _LunarDatePickerSheetState();
}

class _LunarDatePickerSheetState extends State<_LunarDatePickerSheet> {
  late int _year;
  late int _month;
  late int _day;
  late bool _isLeapMonth;

  @override
  void initState() {
    super.initState();
    _year = widget.initial.year.clamp(
      LunarCalendar.minYear,
      LunarCalendar.maxYear,
    );
    _month = widget.initial.month.clamp(1, 12);
    _isLeapMonth =
        widget.initial.isLeapMonth &&
        LunarCalendar.leapMonthOfYear(_year) == _month;
    final maxDays = _daysInCurrentMonth();
    _day = widget.initial.day.clamp(1, maxDays);
  }

  int _daysInCurrentMonth() {
    if (_isLeapMonth && LunarCalendar.leapMonthOfYear(_year) == _month) {
      return LunarCalendar.leapMonthDays(_year);
    }
    return LunarCalendar.monthDays(_year, _month);
  }

  void _normalizeDay() {
    if (LunarCalendar.leapMonthOfYear(_year) != _month) {
      _isLeapMonth = false;
    }
    final maxDays = _daysInCurrentMonth();
    if (_day > maxDays) {
      _day = maxDays;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final nowYear = DateTime.now().year;
    final minYear = (nowYear - 70).clamp(
      LunarCalendar.minYear,
      LunarCalendar.maxYear,
    );
    final maxYear = (nowYear + 10).clamp(
      LunarCalendar.minYear,
      LunarCalendar.maxYear,
    );
    final daysInMonth = _daysInCurrentMonth();
    final solar = LunarCalendar.lunarToSolar(
      _year,
      _month,
      _day,
      isLeapMonth: _isLeapMonth,
    );
    final leapOfYear = LunarCalendar.leapMonthOfYear(_year);

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: (MediaQuery.sizeOf(context).height * 0.72).clamp(280, 540),
      ),
      child: Container(
        key: const Key('lunar_date_picker_sheet'),
        decoration: BoxDecoration(
          color: theme.paperFrameBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(
            top: BorderSide(color: theme.cardBorderColor, width: 0.6),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 10),
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: theme.textSecondary.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 16, 10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '选择农历日期',
                          style: ThemeTypography.sectionHeadingStyle(
                            color: theme.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (solar != null) ...<Widget>[
                          const SizedBox(height: 2),
                          Text(
                            '对应公历 ${solar.year}.${solar.month.toString().padLeft(2, '0')}.${solar.day.toString().padLeft(2, '0')}',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  SpringPressable(
                    key: const Key('lunar_picker_confirm_btn'),
                    onTap: () {
                      Navigator.of(context).pop(
                        LunarDate(
                          year: _year,
                          month: _month,
                          day: _day,
                          isLeapMonth: _isLeapMonth,
                        ),
                      );
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 7.5,
                      ),
                      decoration: BoxDecoration(
                        color: theme.accent,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '确定',
                        style: ThemeTypography.bodyStyle(
                          color: theme.onAccent,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 0.6, thickness: 0.6, color: theme.dividerColor),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    // 年份加减控制
                    Row(
                      children: <Widget>[
                        Text(
                          '农历年份',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 12.5,
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          onPressed: _year > minYear
                              ? () => setState(() {
                                  _year--;
                                  _normalizeDay();
                                })
                              : null,
                          icon: Icon(
                            Icons.remove_circle_outline_rounded,
                            size: 20,
                            color: theme.textPrimary,
                          ),
                        ),
                        Text(
                          '$_year 年',
                          style: ThemeTypography.numeralStyle(
                            color: theme.textPrimary,
                            fontSize: 15.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        IconButton(
                          onPressed: _year < maxYear
                              ? () => setState(() {
                                  _year++;
                                  _normalizeDay();
                                })
                              : null,
                          icon: Icon(
                            Icons.add_circle_outline_rounded,
                            size: 20,
                            color: theme.textPrimary,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      '月份',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (var m = 1; m <= 12; m++) ...<Widget>[
                          _buildLunarChip(
                            label: LunarCalendar.formatMonthOnly(m),
                            selected: _month == m && !_isLeapMonth,
                            theme: theme,
                            onTap: () => setState(() {
                              _month = m;
                              _isLeapMonth = false;
                              _normalizeDay();
                            }),
                          ),
                          if (leapOfYear == m)
                            _buildLunarChip(
                              label: LunarCalendar.formatMonthOnly(
                                m,
                                isLeapMonth: true,
                              ),
                              selected: _month == m && _isLeapMonth,
                              theme: theme,
                              onTap: () => setState(() {
                                _month = m;
                                _isLeapMonth = true;
                                _normalizeDay();
                              }),
                            ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      '日期（共 $daysInMonth 天）',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: <Widget>[
                        for (var d = 1; d <= daysInMonth; d++)
                          _buildLunarChip(
                            label: LunarCalendar.formatDayOnly(d),
                            selected: _day == d,
                            theme: theme,
                            onTap: () => setState(() => _day = d),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLunarChip({
    required String label,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected ? theme.controlActiveBg : theme.cardBorderColor,
            width: 0.6,
          ),
        ),
        child: Text(
          label,
          style: ThemeTypography.metaStyle(
            color: selected ? theme.controlActiveFg : theme.textPrimary,
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
