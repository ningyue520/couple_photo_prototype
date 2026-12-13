import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/rituals_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/lunar_calendar.dart';
import 'anniversary_date_picker.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';

/// 瘦身版 B 轻分段半屏面板的页签枚举。
enum CoupleHubTab { anniversaries, profile }

/// 展示《与你同框》瘦身版 B 轻分段半屏极简面板（纪念日 | 我的档案 / 双人档案）。
Future<void> showCoupleAnniversarySheet(
  BuildContext context, {
  required AlbumLibraryStore libraryStore,
  required AdaptivePhotoTheme theme,
  CoupleHubTab initialTab = CoupleHubTab.anniversaries,
  RitualsStore? ritualsStore,
  bool isPaired = false,
  String? pairedSelfName,
  String? pairedPartnerName,
  VoidCallback? onOpenCoupleSpace,
  VoidCallback? onOpenMilestones,
  void Function(String selfName, String? partnerName)? onProfileSaved,
}) {
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    presentation: GallerySheetPresentation.dialog,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (sheetCtx) => _CoupleAnniversarySheet(
      libraryStore: libraryStore,
      theme: theme,
      initialTab: initialTab,
      ritualsStore: ritualsStore,
      isPaired: isPaired,
      pairedSelfName: pairedSelfName,
      pairedPartnerName: pairedPartnerName,
      onOpenCoupleSpace: onOpenCoupleSpace,
      onOpenMilestones: onOpenMilestones,
      onProfileSaved: onProfileSaved,
    ),
  );
}

class _CoupleAnniversarySheet extends StatefulWidget {
  const _CoupleAnniversarySheet({
    required this.libraryStore,
    required this.theme,
    required this.initialTab,
    this.ritualsStore,
    this.isPaired = false,
    this.pairedSelfName,
    this.pairedPartnerName,
    this.onOpenCoupleSpace,
    this.onOpenMilestones,
    this.onProfileSaved,
  });

  final AlbumLibraryStore libraryStore;
  final AdaptivePhotoTheme theme;
  final CoupleHubTab initialTab;
  final RitualsStore? ritualsStore;
  final bool isPaired;
  final String? pairedSelfName;
  final String? pairedPartnerName;
  final VoidCallback? onOpenCoupleSpace;
  final VoidCallback? onOpenMilestones;
  final void Function(String selfName, String? partnerName)? onProfileSaved;

  @override
  State<_CoupleAnniversarySheet> createState() =>
      _CoupleAnniversarySheetState();
}

class _CoupleAnniversarySheetState extends State<_CoupleAnniversarySheet>
    with WidgetsBindingObserver {
  static const List<String> _signaturePresets = <String>[
    '把并肩看过的光影，都收进私人画册',
    '山海有期，岁岁同框',
    '慢一点，把日常过成电影',
    '见字如面，与你同框',
  ];

  late CoupleHubTab _activeTab;
  late final TextEditingController _selfCtrl;
  late final TextEditingController _partnerCtrl;
  late final TextEditingController _sigCtrl;
  late String _connector;
  late final String _initialFormattedLabel;
  late final String _initialSoloSelfName;
  late final String _initialSignature;
  bool _connectorExpanded = false;
  bool _savingProfile = false;
  bool _editorOpen = false;
  bool _popped = false;
  bool _notificationPermissionDenied = false;
  bool _reminderScheduleFailed = false;
  bool _openingNotificationSettings = false;
  int _listPermissionCheckSeq = 0;
  String? _profileError;

  bool get _hasAnyReminderEnabled =>
      widget.libraryStore.anniversaries.any((item) => item.reminderEnabled);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _activeTab = widget.initialTab;
    final parsed = CoupleLabelParser.parse(widget.libraryStore.coupleLabel);
    final String? selfOverride =
        (widget.pairedSelfName != null &&
            widget.pairedSelfName!.trim().isNotEmpty)
        ? widget.pairedSelfName!.trim()
        : null;
    final String? partnerOverride =
        (widget.pairedPartnerName != null &&
            widget.pairedPartnerName!.trim().isNotEmpty)
        ? widget.pairedPartnerName!.trim()
        : null;
    final String initialSelf = widget.isPaired
        ? (selfOverride ?? parsed.selfName)
        : (selfOverride ??
              CoupleLabelParser.soloNameOf(widget.libraryStore.coupleLabel));
    final String initialPartner = partnerOverride ?? parsed.partnerName;
    _selfCtrl = TextEditingController(text: initialSelf);
    _partnerCtrl = TextEditingController(text: initialPartner);
    _connector = parsed.connector;
    _sigCtrl = TextEditingController(text: widget.libraryStore.coupleSignature);
    _initialSoloSelfName = initialSelf.trim();
    _initialFormattedLabel = CoupleLabelParser.format(
      selfName: initialSelf,
      partnerName: initialPartner,
      connector: parsed.connector,
    );
    _initialSignature = widget.libraryStore.coupleSignature.trim();
    _selfCtrl.addListener(_onProfileFieldChanged);
    _partnerCtrl.addListener(_onProfileFieldChanged);
    _sigCtrl.addListener(_onProfileFieldChanged);
    if (widget.ritualsStore != null && _hasAnyReminderEnabled) {
      unawaited(
        _refreshListNotificationPermission(rescheduleOnRestore: true, forceRetry: true),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _selfCtrl.removeListener(_onProfileFieldChanged);
    _partnerCtrl.removeListener(_onProfileFieldChanged);
    _sigCtrl.removeListener(_onProfileFieldChanged);
    _selfCtrl.dispose();
    _partnerCtrl.dispose();
    _sigCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (widget.ritualsStore == null || !_hasAnyReminderEnabled) return;
    unawaited(
      _refreshListNotificationPermission(rescheduleOnRestore: !_editorOpen),
    );
  }

  Future<void> _refreshListNotificationPermission({
    required bool rescheduleOnRestore,
    bool forceRetry = false,
  }) async {
    final ritualsStore = widget.ritualsStore;
    if (ritualsStore == null) return;
    if (!_hasAnyReminderEnabled) {
      if (mounted && _notificationPermissionDenied) {
        setState(() => _notificationPermissionDenied = false);
      }
      return;
    }
    final int seq = ++_listPermissionCheckSeq;
    final bool wasDenied = _notificationPermissionDenied;
    final bool granted = await ritualsStore.checkNotificationPermission();
    if (!mounted || seq != _listPermissionCheckSeq) return;
    if (!_hasAnyReminderEnabled) {
      if (_notificationPermissionDenied) {
        setState(() => _notificationPermissionDenied = false);
      }
      return;
    }
    final bool nextDenied = !granted;
    if (_notificationPermissionDenied != nextDenied) {
      setState(() => _notificationPermissionDenied = nextDenied);
    }
    if (rescheduleOnRestore &&
        (forceRetry || wasDenied || _reminderScheduleFailed) &&
        granted) {
      final scheduled = await ritualsStore.syncFromLibraryWithResult(
        widget.libraryStore,
      );
      if (!mounted) return;
      setState(() => _reminderScheduleFailed = !scheduled);
      if (forceRetry && scheduled && !wasDenied) return;
      GlassToast.show(
        context,
        scheduled ? '系统通知已开启，已重新调度纪念日提醒' : '提醒规则已保存，调度失败，切回应用时会重试',
        theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
        icon: Icons.notifications_active_outlined,
      );
    }
  }

  Future<void> _openNotificationSettingsFromList() async {
    final ritualsStore = widget.ritualsStore;
    if (ritualsStore == null || _openingNotificationSettings) return;
    _openingNotificationSettings = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      final opened = await ritualsStore.openNotificationSettings();
      if (!mounted) return;
      if (!opened) {
        GlassToast.show(
          context,
          '请前往系统设置手动开启本应用通知权限',
          theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
          icon: Icons.settings_outlined,
        );
      }
    } finally {
      _openingNotificationSettings = false;
    }
  }

  void _onProfileFieldChanged() {
    if (mounted) setState(() {});
  }

  String get _currentFormattedLabel => CoupleLabelParser.format(
    selfName: _selfCtrl.text,
    partnerName: _partnerCtrl.text,
    connector: _connector,
  );

  bool get _hasProfileChanges {
    if (_sigCtrl.text.trim() != _initialSignature) return true;
    if (!widget.isPaired) {
      final cleanSelf = _selfCtrl.text.trim().isEmpty
          ? CoupleLabelParser.defaultSelfName
          : _selfCtrl.text.trim();
      return cleanSelf != _initialSoloSelfName;
    }
    return _currentFormattedLabel != _initialFormattedLabel;
  }

  void _swapPartnerNames() {
    HapticFeedback.selectionClick();
    final oldSelf = _selfCtrl.text;
    final oldPartner = _partnerCtrl.text;
    _selfCtrl.value = TextEditingValue(
      text: oldPartner,
      selection: TextSelection.collapsed(offset: oldPartner.length),
    );
    _partnerCtrl.value = TextEditingValue(
      text: oldSelf,
      selection: TextSelection.collapsed(offset: oldSelf.length),
    );
    setState(() {});
  }

  void _selectConnector(String next) {
    HapticFeedback.selectionClick();
    setState(() {
      _connector = next;
      _connectorExpanded = false;
    });
  }

  void _applySignaturePreset(String preset) {
    HapticFeedback.selectionClick();
    _sigCtrl.value = TextEditingValue(
      text: preset,
      selection: TextSelection.collapsed(offset: preset.length),
    );
    setState(() {});
  }

  bool _safePop() {
    if (_popped || !mounted) return false;
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    _popped = true;
    Navigator.of(context).pop();
    return true;
  }

  Future<void> _openEditor({AnniversaryItem? existing}) async {
    if (_editorOpen) return;
    _editorOpen = true;
    V3HapticsBridge.trigger('light_tap');
    final activeTheme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    try {
      final result = await showGalleryModalSheet<_AnniversaryEditorResult>(
        context: context,
        theme: activeTheme,
        showDragHandle: false,
        contentPadding: EdgeInsets.zero,
        maxHeightFactor: 0.90,
        presentation: GallerySheetPresentation.dialog,
        themeListenable: widget.libraryStore,
        themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
          themeId: widget.libraryStore.effectiveGalleryTheme(),
          ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
        ),
        builder: (editorCtx) => _AnniversaryEditorSheet(
          libraryStore: widget.libraryStore,
          theme: activeTheme,
          existing: existing,
          ritualsStore: widget.ritualsStore,
        ),
      );
      if (!mounted) return;
      if (!_hasAnyReminderEnabled) {
        if (_notificationPermissionDenied) {
          setState(() => _notificationPermissionDenied = false);
        }
      } else if (result != null &&
          result.outcome != _AnniversaryEditorOutcome.deleted &&
          result.reminderEnabled) {
        if (_notificationPermissionDenied !=
            result.notificationPermissionDenied) {
          setState(
            () => _notificationPermissionDenied =
                result.notificationPermissionDenied,
          );
        }
      } else if (widget.ritualsStore != null) {
        unawaited(
          _refreshListNotificationPermission(rescheduleOnRestore: false),
        );
      }
      if (result == null) return;
      _reminderScheduleFailed =
          result.reminderEnabled && result.reminderScheduleFailed;
      final bool savedWithDeniedNotif =
          result.outcome != _AnniversaryEditorOutcome.deleted &&
          result.reminderEnabled &&
          result.notificationPermissionDenied;
      final bool savedWithActiveReminder =
          result.outcome != _AnniversaryEditorOutcome.deleted &&
          result.reminderEnabled &&
          !result.notificationPermissionDenied &&
          !result.reminderScheduleFailed;
      final String message = switch (result.outcome) {
        _AnniversaryEditorOutcome.deleted => '已删除纪念日',
        _AnniversaryEditorOutcome.added || _AnniversaryEditorOutcome.updated
            when savedWithDeniedNotif =>
          '纪念日与提醒规则已保存，但系统通知未开启，前往系统设置开启后生效',
        _AnniversaryEditorOutcome.added || _AnniversaryEditorOutcome.updated
            when result.reminderScheduleFailed =>
          '纪念日与提醒规则已保存，但提醒调度失败，切回应用时会重试',
        _AnniversaryEditorOutcome.added || _AnniversaryEditorOutcome.updated
            when savedWithActiveReminder =>
          '已保存并开启到期提醒',
        _AnniversaryEditorOutcome.added => '已添加纪念日',
        _AnniversaryEditorOutcome.updated => '已更新纪念日',
      };
      final IconData toastIcon = switch (result.outcome) {
        _AnniversaryEditorOutcome.deleted => Icons.delete_outline_rounded,
        _AnniversaryEditorOutcome.added || _AnniversaryEditorOutcome.updated
            when savedWithDeniedNotif =>
          Icons.notifications_off_outlined,
        _AnniversaryEditorOutcome.added || _AnniversaryEditorOutcome.updated
            when savedWithActiveReminder =>
          Icons.notifications_active_outlined,
        _ => Icons.check_circle_outline_rounded,
      };
      GlassToast.show(
        context,
        message,
        theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
        icon: toastIcon,
        duration: savedWithDeniedNotif
            ? const Duration(milliseconds: 3600)
            : null,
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
      final String cleanSelf = _selfCtrl.text.trim().isEmpty
          ? CoupleLabelParser.defaultSelfName
          : _selfCtrl.text.trim();
      final String cleanPartner = _partnerCtrl.text.trim().isEmpty
          ? CoupleLabelParser.defaultPartnerName
          : _partnerCtrl.text.trim();
      if (widget.isPaired) {
        store.updateCoupleProfile(
          coupleLabel: _currentFormattedLabel,
          signature: _sigCtrl.text,
        );
      } else {
        store.updateSoloProfile(
          selfName: cleanSelf,
          signature: _sigCtrl.text,
        );
      }
      await store.flushChanges();
      if (widget.ritualsStore != null) {
        unawaited(
          widget.ritualsStore!
              .syncFromLibrary(store)
              .catchError((Object _) {}),
        );
      }
      // 主档案已落盘成功后，外层回调异常独立兜底，绝不误报「档案尚未保存」假失败
      try {
        widget.onProfileSaved?.call(
          cleanSelf,
          widget.isPaired ? cleanPartner : null,
        );
      } catch (error, stackTrace) {
        if (kDebugMode) {
          debugPrint('onProfileSaved callback error: $error\n$stackTrace');
        }
      }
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
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final isLight = theme.isLight;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final bool isTopRoute = ModalRoute.of(context)?.isCurrent ?? true;
    final double effectiveInset = isDesktopModal
        ? 0.0
        : (isTopRoute ? MediaQuery.viewInsetsOf(context).bottom : 0.0);
    final screenSize = MediaQuery.sizeOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final bool isNarrow = screenSize.width <= 340;
    final double hPad = isNarrow ? 16.0 : 22.0;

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
    final double avail = math.min(
      640.0,
      math.max(120.0, screenSize.height - effectiveInset - safeTop),
    );
    final double maxHeight = effectiveInset > 0 ? avail : (avail * 0.90);

    // 宿主 GalleryModalSheet（手机底部 Sheet 与平板弹窗）已提供顶圆角、边框、受光边与 SafeArea，严禁手机端二次套娃。
    Widget sheetContainer = Container(
      key: const Key('couple_anniversary_sheet'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!isDesktopModal)
            // 手机竖屏：顶部居中极淡细拉手
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 14),
              child: Center(
                child: Container(
                  key: const Key('couple_anniversary_phone_handle'),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: handleColor,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            )
          else
            const SizedBox(height: 18),
          // 顶部控制行：左轻分段胶囊贴左 + 右极简「+ 添加」与平板关闭钮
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
                                if (widget.ritualsStore != null &&
                                    _hasAnyReminderEnabled) {
                                  unawaited(
                                    _refreshListNotificationPermission(
                                      rescheduleOnRestore: false,
                                    ),
                                  );
                                }
                              },
                            ),
                            _SegmentPillButton(
                              buttonKey: const Key('couple_tab_profile'),
                              label: widget.isPaired ? '双人档案' : '我的档案',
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
                if (isDesktopModal) ...<Widget>[
                  const SizedBox(width: 8),
                  _DesktopSheetCloseButton(
                    buttonKey: const Key('couple_sheet_close_btn'),
                    semanticLabel: '关闭档案与纪念日面板',
                    theme: theme,
                    onTap: _safePop,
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
                    isDesktopModal ? 22 : 18,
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
    );

    if (isDesktopModal) {
      return sheetContainer;
    }

    return Padding(
      padding: EdgeInsets.only(bottom: effectiveInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: sheetContainer,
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
            if (widget.onOpenMilestones != null) ...<Widget>[
              const SizedBox(height: 14),
              _buildMilestonesShortcutButton(theme),
            ],
          ],
        ),
      );
    }

    final bool showListNotifDeniedBanner =
        widget.ritualsStore != null &&
        _notificationPermissionDenied &&
        resolvedList.any((entry) => entry.item.reminderEnabled);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (showListNotifDeniedBanner) ...<Widget>[
          _NotificationPermissionDeniedBanner(
            bannerKey: const Key('anniversary_list_notification_denied_banner'),
            buttonKey: const Key(
              'anniversary_list_open_notification_settings_btn',
            ),
            title: '系统通知未开启',
            message: '提醒规则已保存，但系统通知权限未开启，前往系统设置开启后自动恢复到期提醒。',
            theme: theme,
            onOpenSettings: _openNotificationSettingsFromList,
          ),
          const SizedBox(height: 12),
        ],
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
            notificationPermissionDenied: showListNotifDeniedBanner,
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
        if (widget.onOpenMilestones != null) ...<Widget>[
          const SizedBox(height: 14),
          _buildMilestonesShortcutButton(theme),
        ],
      ],
    );
  }

  Widget _buildMilestonesShortcutButton(AdaptivePhotoTheme theme) {
    return Semantics(
      button: true,
      excludeSemantics: true,
      label: '查看完整里程碑时光轴',
      child: SpringPressable(
        key: const Key('anniversary_open_milestones_btn'),
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          final VoidCallback callback = widget.onOpenMilestones!;
          Navigator.of(context).pop();
          callback();
        },
        borderRadius: 999,
        rippleColor: theme.accent,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: theme.surfaceSecondary,
              border: Border.all(
                color: theme.cardBorderColor,
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  Icons.timeline_rounded,
                  size: 16.5,
                  color: theme.accent,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '查看完整里程碑时光轴',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 12.6,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.arrow_forward_rounded,
                  size: 15,
                  color: theme.accent,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  int? _resolvePrimaryElapsedDays() {
    final resolvedList = widget.libraryStore.resolveAnniversariesOn(
      DateTime.now(),
    );
    for (final entry in resolvedList) {
      if (entry.item.isPrimary &&
          entry.elapsedDays != null &&
          entry.elapsedDays! > 0) {
        return entry.elapsedDays;
      }
    }
    for (final entry in resolvedList) {
      if (entry.elapsedDays != null && entry.elapsedDays! > 0) {
        return entry.elapsedDays;
      }
    }
    return null;
  }

  Widget _buildProfileTab(AdaptivePhotoTheme theme) {
    final bool isLight = theme.isLight;
    final Color cardBg = isLight
        ? theme.surfaceSecondary.withValues(alpha: 0.42)
        : theme.surfaceSecondary.withValues(alpha: 0.72);
    final Color boxBg = isLight ? theme.paperFrameBg : theme.canvasBase;
    final Color hairline = theme.cardBorderColor;
    final int? elapsedDays = _resolvePrimaryElapsedDays();
    final String selfDisplay = _selfCtrl.text.trim().isEmpty
        ? CoupleLabelParser.defaultSelfName
        : _selfCtrl.text.trim();
    final String partnerDisplay = _partnerCtrl.text.trim().isEmpty
        ? CoupleLabelParser.defaultPartnerName
        : _partnerCtrl.text.trim();
    final String previewLabel = widget.isPaired
        ? _currentFormattedLabel
        : CoupleLabelParser.displayLabelForMode(
            widget.libraryStore.coupleLabel,
            isPaired: false,
            selfNameOverride: selfDisplay,
          );
    final String sigText = _sigCtrl.text.trim();
    final String previewSig = sigText.isEmpty
        ? _signaturePresets.first
        : sigText;
    final bool hasChanges = _hasProfileChanges;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 1. 实时扉页藏书票预览卡（单人态单枚圆章 / 双人态微交叠双首字圆章）
        Container(
          key: const Key('couple_profile_bookplate_preview'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: hairline, width: 0.6),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  Text(
                    elapsedDays != null
                        ? 'DAY $elapsedDays'
                        : (widget.isPaired ? 'WITH YOU' : 'MY GALLERY'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary.withValues(alpha: 0.76),
                      fontSize: 10.0,
                      fontWeight: FontWeight.w500,
                    ).copyWith(
                      letterSpacing: 1.4,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              if (widget.isPaired)
                _OverlappingMonogramSeals(
                  selfChar: CoupleLabelParser.monogramOf(selfDisplay),
                  partnerChar: CoupleLabelParser.monogramOf(
                    partnerDisplay,
                    fallback: CoupleLabelParser.defaultPartnerName,
                  ),
                  theme: theme,
                )
              else
                _SingleMonogramSeal(
                  char: CoupleLabelParser.monogramOf(
                    selfDisplay == CoupleLabelParser.defaultSelfName
                        ? previewLabel
                        : selfDisplay,
                  ),
                  theme: theme,
                ),
              const SizedBox(height: 9),
              Text(
                previewLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: ThemeTypography.titleStyle(
                  color: theme.textPrimary,
                  fontSize: 18.0,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                previewSig,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 11.5,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 2. 中部落款编辑卡（单人模式仅我的称呼；双人模式双槽 + 连接符 + ⇄ 互换）
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                widget.isPaired ? '双人落款' : '我的称呼',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (widget.isPaired)
              SpringPressable(
                key: const Key('couple_swap_names_btn'),
                onTap: _swapPartnerNames,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  child: Text(
                    '⇄ 互换',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 6),
        if (!widget.isPaired)
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
            decoration: BoxDecoration(
              color: boxBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: hairline, width: 0.6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '本机画册默认落款',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.0,
                  ),
                ),
                const SizedBox(height: 3),
                TextField(
                  key: const Key('couple_self_name_field'),
                  controller: _selfCtrl,
                  maxLength: 12,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                  cursorColor: theme.accent,
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    hintText: '我的称呼（如：阿墨）',
                    hintStyle: ThemeTypography.bodyStyle(
                      color: theme.textSecondary.withValues(alpha: 0.6),
                      fontSize: 13.5,
                    ),
                    border: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                  ),
                ),
              ],
            ),
          )
        else
          Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: boxBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: hairline, width: 0.6),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          '我 · 本机默认落款',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 10.0,
                          ),
                        ),
                        const SizedBox(height: 3),
                        TextField(
                          key: const Key('couple_self_name_field'),
                          controller: _selfCtrl,
                          maxLength: 12,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                          cursorColor: theme.accent,
                          decoration: InputDecoration(
                            isDense: true,
                            counterText: '',
                            hintText: '我的称呼',
                            hintStyle: ThemeTypography.bodyStyle(
                              color: theme.textSecondary.withValues(alpha: 0.6),
                              fontSize: 13.5,
                            ),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  SpringPressable(
                    key: const Key('couple_connector_badge'),
                    onTap: () {
                      HapticFeedback.selectionClick();
                      setState(() => _connectorExpanded = !_connectorExpanded);
                    },
                    borderRadius: 10,
                    rippleColor: theme.accent,
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: _connectorExpanded
                            ? theme.accent.withValues(alpha: 0.14)
                            : cardBg,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: _connectorExpanded ? theme.accent : hairline,
                          width: 0.6,
                        ),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        _connector,
                        style: ThemeTypography.bodyStyle(
                          color: _connectorExpanded
                              ? theme.accent
                              : theme.textPrimary,
                          fontSize: 14.0,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          'TA',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 10.0,
                          ),
                        ),
                        const SizedBox(height: 3),
                        TextField(
                          key: const Key('couple_partner_name_field'),
                          controller: _partnerCtrl,
                          maxLength: 12,
                          textAlign: TextAlign.end,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                          ),
                          cursorColor: theme.accent,
                          decoration: InputDecoration(
                            isDense: true,
                            counterText: '',
                            hintText: 'TA 的称呼',
                            hintStyle: ThemeTypography.bodyStyle(
                              color: theme.textSecondary.withValues(alpha: 0.6),
                              fontSize: 13.5,
                            ),
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (_connectorExpanded) ...<Widget>[
                const SizedBox(height: 10),
                Container(height: 0.6, color: hairline),
                const SizedBox(height: 9),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    for (int i = 0; i < CoupleLabelParser.connectors.length; i++)
                      Expanded(
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: i == 0 ? 0 : 6,
                          ),
                          child: SpringPressable(
                            key: Key('couple_connector_option_$i'),
                            onTap: () => _selectConnector(
                              CoupleLabelParser.connectors[i],
                            ),
                            borderRadius: 10,
                            rippleColor: theme.accent,
                            child: Container(
                              padding: const EdgeInsets.symmetric(vertical: 7),
                              decoration: BoxDecoration(
                                color: _connector ==
                                        CoupleLabelParser.connectors[i]
                                    ? theme.accent.withValues(alpha: 0.14)
                                    : cardBg,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: _connector ==
                                          CoupleLabelParser.connectors[i]
                                      ? theme.accent
                                      : hairline,
                                  width: 0.6,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Text(
                                CoupleLabelParser.connectors[i],
                                style: ThemeTypography.bodyStyle(
                                  color: _connector ==
                                          CoupleLabelParser.connectors[i]
                                      ? theme.accent
                                      : theme.textPrimary,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),

        // 3. 下方「扉页签名」轻卡盒 + 单行横滑灵感词条
        Text(
          '扉页签名',
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          decoration: BoxDecoration(
            color: boxBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: hairline, width: 0.6),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                key: const Key('couple_profile_signature_input'),
                controller: _sigCtrl,
                maxLength: 32,
                maxLines: 2,
                minLines: 1,
                style: ThemeTypography.bodyStyle(
                  color: theme.textPrimary,
                  fontSize: 13.5,
                  height: 1.35,
                ),
                cursorColor: theme.accent,
                decoration: InputDecoration(
                  isDense: true,
                  counterText: '',
                  hintText: _signaturePresets.first,
                  hintStyle: ThemeTypography.bodyStyle(
                    color: theme.textSecondary.withValues(alpha: 0.65),
                    fontSize: 13.0,
                  ),
                  border: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 2),
                ),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  '${_sigCtrl.text.characters.length}/32',
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary.withValues(alpha: 0.72),
                    fontSize: 10.5,
                  ).copyWith(
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: <Widget>[
              for (int i = 0; i < _signaturePresets.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 6),
                SpringPressable(
                  key: Key('couple_signature_preset_$i'),
                  onTap: () => _applySignaturePreset(_signaturePresets[i]),
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: sigText == _signaturePresets[i]
                          ? theme.accent.withValues(alpha: 0.12)
                          : cardBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: sigText == _signaturePresets[i]
                            ? theme.accent
                            : hairline,
                        width: 0.6,
                      ),
                    ),
                    child: Text(
                      _signaturePresets[i],
                      style: ThemeTypography.metaStyle(
                        color: sigText == _signaturePresets[i]
                            ? theme.accent
                            : theme.textSecondary,
                        fontSize: 11.0,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (_profileError case final error?) ...<Widget>[
          const SizedBox(height: 6),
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

        // 4. 底部均衡双按钮（取消 + 保存档案）
        Row(
          children: <Widget>[
            Expanded(
              child: SpringPressable(
                key: const Key('couple_profile_cancel_btn'),
                onTap: _savingProfile ? null : _safePop,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: hairline, width: 0.6),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '取消',
                    style: ThemeTypography.bodyStyle(
                      color: theme.textSecondary,
                      fontSize: 13.5,
                      height: 1.15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SpringPressable(
                key: const Key('couple_profile_save_btn'),
                onTap: _savingProfile ? null : _saveProfile,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 11),
                  decoration: BoxDecoration(
                    color: hasChanges
                        ? theme.controlActiveBg
                        : theme.controlActiveBg.withValues(alpha: 0.56),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _savingProfile ? '保存中…' : '保存档案',
                    style: ThemeTypography.bodyStyle(
                      color: theme.controlActiveFg,
                      fontSize: 13.5,
                      height: 1.15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        if (!widget.isPaired) ...<Widget>[
          const SizedBox(height: 12),
          _SoloCoupleSpaceInviteBanner(
            theme: theme,
            cardBg: cardBg,
            hairline: hairline,
            onTap: widget.onOpenCoupleSpace == null
                ? null
                : () {
                    final callback = widget.onOpenCoupleSpace!;
                    if (_safePop()) {
                      callback();
                    }
                  },
          ),
        ],
      ],
    );
  }
}

/// 单人模式克制单首字圆章（零双人交叠隐喻）。
class _SingleMonogramSeal extends StatelessWidget {
  const _SingleMonogramSeal({
    required this.char,
    required this.theme,
  });

  final String char;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    const double size = 38.0;
    final Color bg = theme.accent.withValues(
      alpha: theme.isLight ? 0.14 : 0.24,
    );
    return Container(
      key: const Key('couple_solo_monogram_seal'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        shape: BoxShape.circle,
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.48),
          width: 0.7,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        char,
        style: ThemeTypography.titleStyle(
          color: theme.accent,
          fontSize: 15.0,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// 单人档案底部极克制柔和的双人空间引导卡。
class _SoloCoupleSpaceInviteBanner extends StatelessWidget {
  const _SoloCoupleSpaceInviteBanner({
    required this.theme,
    required this.cardBg,
    required this.hairline,
    this.onTap,
  });

  final AdaptivePhotoTheme theme;
  final Color cardBg;
  final Color hairline;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Widget body = Container(
      key: const Key('couple_solo_open_space_card'),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: hairline, width: 0.6),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: theme.accent.withValues(
                alpha: theme.isLight ? 0.12 : 0.20,
              ),
            ),
            child: Icon(
              Icons.favorite_border_rounded,
              size: 14.5,
              color: theme.accent,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  '开启双人同框空间',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 12.8,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  '扫码配对后自动解锁双人落款',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.0,
                  ),
                ),
              ],
            ),
          ),
          if (onTap != null) ...<Widget>[
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              size: 16,
              color: theme.textSecondary,
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return body;
    return SpringPressable(
      onTap: onTap,
      borderRadius: 14,
      rippleColor: theme.accent,
      child: body,
    );
  }
}

class _DesktopSheetCloseButton extends StatelessWidget {
  const _DesktopSheetCloseButton({
    required this.buttonKey,
    required this.semanticLabel,
    required this.theme,
    required this.onTap,
  });

  final Key buttonKey;
  final String semanticLabel;
  final AdaptivePhotoTheme theme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      excludeSemantics: true,
      label: semanticLabel,
      child: SpringPressable(
        key: buttonKey,
        onTap: onTap,
        borderRadius: 999,
        rippleColor: theme.accent,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Center(
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.surfaceSecondary.withValues(
                  alpha: theme.isLight ? 0.80 : 0.88,
                ),
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: 0.6,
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
    );
  }
}

/// 方案 A：纯净微交叠双首字圆章（零花哨光效，极细 0.6px 纸面边框质感）。
class _OverlappingMonogramSeals extends StatelessWidget {
  const _OverlappingMonogramSeals({
    required this.selfChar,
    required this.partnerChar,
    required this.theme,
  });

  final String selfChar;
  final String partnerChar;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    const double size = 36.0;
    const double overlap = 10.0;
    final Color leftBg = theme.accent.withValues(
      alpha: theme.isLight ? 0.14 : 0.24,
    );
    final Color rightBg = theme.paperFrameBg;

    return SizedBox(
      width: size * 2 - overlap,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          Positioned(
            left: 0,
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: leftBg,
                shape: BoxShape.circle,
                border: Border.all(
                  color: theme.accent.withValues(alpha: 0.48),
                  width: 0.7,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                selfChar,
                style: ThemeTypography.titleStyle(
                  color: theme.accent,
                  fontSize: 14.0,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Positioned(
            right: 0,
            child: Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: rightBg,
                shape: BoxShape.circle,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: 0.7,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                partnerChar,
                style: ThemeTypography.titleStyle(
                  color: theme.textPrimary,
                  fontSize: 14.0,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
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
    this.notificationPermissionDenied = false,
  });

  final ResolvedAnniversary resolved;
  final bool isNearest;
  final double indicatorGutter;
  final bool notificationPermissionDenied;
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
                          notificationPermissionDenied
                              ? Icons.notifications_off_outlined
                              : Icons.notifications_none_rounded,
                          size: 13,
                          color: notificationPermissionDenied
                              ? theme.amberInk
                              : theme.accent,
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

/// 通知权限未开启告警提示卡（明确区分「提醒规则会保存」与「系统通知未开启」，确保 320×568 @1.5x 零溢出与 44dp 触控热区）。
class _NotificationPermissionDeniedBanner extends StatelessWidget {
  const _NotificationPermissionDeniedBanner({
    required this.bannerKey,
    required this.buttonKey,
    required this.title,
    required this.message,
    required this.theme,
    required this.onOpenSettings,
  });

  final Key bannerKey;
  final Key buttonKey;
  final String title;
  final String message;
  final AdaptivePhotoTheme theme;
  final VoidCallback? onOpenSettings;

  @override
  Widget build(BuildContext context) {
    final bool isLight = theme.isLight;
    final Color cardBg = Color.alphaBlend(
      theme.amberInk.withValues(alpha: isLight ? 0.08 : 0.14),
      theme.surfaceSecondary,
    );
    final Color borderColor = theme.amberInk.withValues(
      alpha: isLight ? 0.34 : 0.44,
    );
    final Color iconBg = theme.amberInk.withValues(
      alpha: isLight ? 0.14 : 0.22,
    );

    return Container(
      key: bannerKey,
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 0.8),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: iconBg,
                ),
                alignment: Alignment.center,
                child: Icon(
                  Icons.notifications_off_outlined,
                  size: 15,
                  color: theme.amberInk,
                ),
              ),
              const SizedBox(width: 9),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      title,
                      style: ThemeTypography.bodyStyle(
                        color: theme.amberInk,
                        fontSize: 13.0,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      message,
                      style: ThemeTypography.metaStyle(
                        color: theme.textPrimary,
                        fontSize: 12.0,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Semantics(
            button: true,
            enabled: onOpenSettings != null,
            label: '去系统设置开启通知权限',
            child: SpringPressable(
              key: buttonKey,
              onTap: onOpenSettings,
              borderRadius: 10,
              rippleColor: theme.onAccent,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 44),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: theme.accent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Icon(
                        Icons.settings_outlined,
                        size: 15,
                        color: theme.onAccent,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '去系统设置开启',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.onAccent,
                            fontSize: 13.0,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                          ),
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
    );
  }
}

enum _AnniversaryEditorOutcome { added, updated, deleted }

class _AnniversaryEditorResult {
  const _AnniversaryEditorResult({
    required this.outcome,
    this.reminderEnabled = false,
    this.notificationPermissionDenied = false,
    this.reminderScheduleFailed = false,
  });

  final _AnniversaryEditorOutcome outcome;
  final bool reminderEnabled;
  final bool notificationPermissionDenied;
  final bool reminderScheduleFailed;
}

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

class _AnniversaryEditorSheetState extends State<_AnniversaryEditorSheet>
    with WidgetsBindingObserver {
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
  bool _notificationPermissionDenied = false;
  bool _checkingNotificationPermission = false;
  bool _openingNotificationSettings = false;
  int _permissionRequestSeq = 0;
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
    WidgetsBinding.instance.addObserver(this);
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

    if (_reminderEnabled && widget.ritualsStore != null) {
      _checkingNotificationPermission = true;
      unawaited(
        _refreshNotificationPermission(
          rescheduleOnRestore: false,
          notifyStart: false,
        ),
      );
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _titleCtrl.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!_reminderEnabled || widget.ritualsStore == null) return;
    unawaited(
      _refreshNotificationPermission(
        rescheduleOnRestore: true,
        notifyStart: true,
      ),
    );
  }

  Future<void> _refreshNotificationPermission({
    required bool rescheduleOnRestore,
    required bool notifyStart,
  }) async {
    final ritualsStore = widget.ritualsStore;
    if (ritualsStore == null || !_reminderEnabled) return;
    final int seq = ++_permissionRequestSeq;
    final bool wasDenied = _notificationPermissionDenied;
    if (notifyStart && mounted && !_checkingNotificationPermission) {
      setState(() => _checkingNotificationPermission = true);
    }
    final bool granted = await ritualsStore.checkNotificationPermission();
    if (!mounted || seq != _permissionRequestSeq || !_reminderEnabled) return;
    setState(() {
      _checkingNotificationPermission = false;
      _notificationPermissionDenied = !granted;
    });
    if (rescheduleOnRestore && wasDenied && granted) {
      final bool hasSavedRecord =
          _isEditing ||
          widget.libraryStore.anniversaries.any((item) => item.reminderEnabled);
      final scheduled =
          !hasSavedRecord ||
          await ritualsStore.syncFromLibraryWithResult(widget.libraryStore);
      if (!mounted) return;
      GlassToast.show(
        context,
        !scheduled
            ? '提醒规则已保存，但提醒调度失败，请重试'
            : hasSavedRecord
            ? '系统通知已开启，已重新调度纪念日提醒'
            : '系统通知已开启，保存后到期提醒将按时弹出',
        theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
        icon: Icons.notifications_active_outlined,
      );
    }
  }

  Future<void> _openNotificationSettings() async {
    final ritualsStore = widget.ritualsStore;
    if (ritualsStore == null || _openingNotificationSettings) return;
    _openingNotificationSettings = true;
    V3HapticsBridge.trigger('light_tap');
    try {
      final opened = await ritualsStore.openNotificationSettings();
      if (!mounted) return;
      if (!opened) {
        GlassToast.show(
          context,
          '请前往系统设置手动开启本应用通知权限',
          theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
          icon: Icons.settings_outlined,
        );
      }
    } finally {
      _openingNotificationSettings = false;
    }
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

  void _safePop(_AnniversaryEditorResult? result) {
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
    final activeTheme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final picked = await showGalleryModalSheet<LunarDate>(
      context: context,
      theme: activeTheme,
      showDragHandle: false,
      contentPadding: EdgeInsets.zero,
      maxHeightFactor: 0.88,
      presentation: GallerySheetPresentation.dialog,
      themeListenable: widget.libraryStore,
      themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
        themeId: widget.libraryStore.effectiveGalleryTheme(),
        ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
      ),
      builder: (_) => _LunarDatePickerSheet(
        theme: activeTheme,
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
    if (!enabled) {
      ++_permissionRequestSeq;
      setState(() {
        _reminderEnabled = false;
        _notificationPermissionDenied = false;
        _checkingNotificationPermission = false;
      });
      return;
    }
    final int seq = ++_permissionRequestSeq;
    setState(() {
      _reminderEnabled = true;
      if (_selectedLeadDays.isEmpty) {
        _selectedLeadDays = Set<int>.from(AnniversaryItem.defaultLeadDays);
      }
      if (widget.ritualsStore != null) {
        _checkingNotificationPermission = true;
      }
    });
    if (widget.ritualsStore == null) return;
    final bool granted = await widget.ritualsStore!
        .requestNotificationPermission();
    if (!mounted || seq != _permissionRequestSeq || !_reminderEnabled) return;
    setState(() {
      _checkingNotificationPermission = false;
      _notificationPermissionDenied = !granted;
    });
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
      bool effectiveDenied = _notificationPermissionDenied;
      if (_reminderEnabled &&
          widget.ritualsStore != null &&
          _checkingNotificationPermission) {
        final bool granted = await widget.ritualsStore!
            .checkNotificationPermission();
        effectiveDenied = !granted;
        if (mounted) {
          setState(() {
            _checkingNotificationPermission = false;
            _notificationPermissionDenied = effectiveDenied;
          });
        }
      }
      bool scheduleSucceeded = false;
      final ritualsStore = widget.ritualsStore;
      if (ritualsStore != null) {
        if (_reminderEnabled) {
          try {
            scheduleSucceeded = await ritualsStore.syncFromLibraryWithResult(store);
          } catch (_) {
            scheduleSucceeded = false;
          }
        } else {
          unawaited(ritualsStore.syncFromLibrary(store).catchError((Object _) {}));
        }
      }
      if (!mounted) return;
      _safePop(
        _AnniversaryEditorResult(
          outcome: _isEditing
              ? _AnniversaryEditorOutcome.updated
              : _AnniversaryEditorOutcome.added,
          reminderEnabled: _reminderEnabled,
          notificationPermissionDenied: _reminderEnabled && effectiveDenied,
          reminderScheduleFailed: _reminderEnabled && !scheduleSucceeded,
        ),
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
        unawaited(
          widget.ritualsStore!
              .syncFromLibrary(store)
              .catchError((Object _) {}),
        );
      }
      if (!mounted) return;
      _safePop(
        const _AnniversaryEditorResult(
          outcome: _AnniversaryEditorOutcome.deleted,
        ),
      );
    } catch (_) {
      if (deleted) store.restoreAnniversarySnapshot(snapshot);
      if (mounted) setState(() => _errorText = '删除失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final isLight = theme.isLight;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final bool isTopRoute = ModalRoute.of(context)?.isCurrent ?? true;
    final double effectiveInset = isDesktopModal
        ? 0.0
        : (isTopRoute ? MediaQuery.viewInsetsOf(context).bottom : 0.0);
    final screenSize = MediaQuery.sizeOf(context);
    final safeTop = MediaQuery.paddingOf(context).top;
    final double hPad = screenSize.width <= 340 ? 16.0 : 22.0;
    final Color fieldBg = isLight
        ? theme.surfaceSecondary.withValues(alpha: 0.55)
        : theme.surfaceSecondary.withValues(alpha: 0.85);
    final double avail = math.min(
      560.0,
      math.max(120.0, screenSize.height - effectiveInset - safeTop),
    );
    final double maxHeight = effectiveInset > 0 ? avail : (avail * 0.90);

    // 宿主 GalleryModalSheet 已提供外框、顶圆角、边框、受光边与 SafeArea，严禁手机端二次套娃。
    Widget editorSheet = Container(
      key: const Key('anniversary_editor_sheet'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!isDesktopModal)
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
            )
          else
            const SizedBox(height: 18),
          // 顶部标题与右侧「保存」及平板关闭按钮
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
                if (isDesktopModal) ...<Widget>[
                  const SizedBox(width: 8),
                  _DesktopSheetCloseButton(
                    buttonKey: const Key('anniversary_editor_close_btn'),
                    semanticLabel: '关闭纪念日编辑',
                    theme: theme,
                    onTap: _busy ? null : () => _safePop(null),
                  ),
                ],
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
                isDesktopModal ? 22 : 18,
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
                        if (_notificationPermissionDenied &&
                            widget.ritualsStore != null) ...<Widget>[
                          _NotificationPermissionDeniedBanner(
                            bannerKey: const Key(
                              'anniversary_notification_permission_denied_banner',
                            ),
                            buttonKey: const Key(
                              'anniversary_open_notification_settings_btn',
                            ),
                            title: '系统通知权限未开启',
                            message: '纪念日提醒规则将会保存，但系统通知权限未开启，到期提醒暂无法弹出。',
                            theme: theme,
                            onOpenSettings: _busy
                                ? null
                                : _openNotificationSettings,
                          ),
                          const SizedBox(height: 10),
                        ],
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
        );

    if (isDesktopModal) {
      return editorSheet;
    }

    return Padding(
      padding: EdgeInsets.only(bottom: effectiveInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: editorSheet,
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
  bool _popped = false;

  void _safePop([LunarDate? result]) {
    if (_popped || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _popped = true;
    Navigator.of(context).pop(result);
  }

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
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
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
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );

    // 宿主 GalleryModalSheet 已提供外框、顶圆角、边框与 SafeArea，严禁手机端二次套娃。
    final Widget sheetBody = Container(
      key: const Key('lunar_date_picker_sheet'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!isDesktopModal)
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
            )
          else
            const SizedBox(height: 18),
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
                    _safePop(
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
                if (isDesktopModal) ...<Widget>[
                  const SizedBox(width: 4),
                  _DesktopSheetCloseButton(
                    buttonKey: const Key('lunar_picker_close_btn'),
                    semanticLabel: '关闭农历日期选择',
                    theme: theme,
                    onTap: () => _safePop(),
                  ),
                ],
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
    );

    if (isDesktopModal) return sheetBody;
    final double screenH = MediaQuery.sizeOf(context).height;
    final double maxSheetH = math.min(540.0, math.max(180.0, screenH * 0.72));
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxSheetH),
      child: sheetBody,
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
