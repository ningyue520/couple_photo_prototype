import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/test_lab_flags.dart';
import '../models/time_capsule_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/time_capsule_editor_sheet.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';

/// 打开「火漆时光胶囊信 · 主珍藏馆」独立二级页（双 Tab：待启封 / 已启封珍藏）。
Future<void> openTimeCapsulesPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  MemoryInteractionStore? interactionStore,
  int initialTabIndex = 0,
  String? highlightCapsuleId,
  WaxEnvelopeService? envelopeService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => TimeCapsulesPage(
        theme: theme,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        interactionStore: interactionStore,
        initialTabIndex: initialTabIndex,
        highlightCapsuleId: highlightCapsuleId,
        envelopeService: envelopeService,
      ),
    ),
  );
}

class TimeCapsulesPage extends StatefulWidget {
  const TimeCapsulesPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    this.interactionStore,
    this.initialTabIndex = 0,
    this.highlightCapsuleId,
    this.envelopeService,
    this.clock,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final MemoryInteractionStore? interactionStore;
  final int initialTabIndex;
  final String? highlightCapsuleId;
  final WaxEnvelopeService? envelopeService;
  final DateTime Function()? clock;

  @override
  State<TimeCapsulesPage> createState() => _TimeCapsulesPageState();
}

class _TimeCapsulesPageState extends State<TimeCapsulesPage> {
  late int _tabIndex; // 0 = 待启封, 1 = 已启封珍藏
  Timer? _countdownTicker;
  Duration? _activeTickerInterval;

  DateTime get _now => (widget.clock ?? DateTime.now)();
  WaxEnvelopeService get _envelopeService =>
      widget.envelopeService ?? WaxEnvelopeService.instance;

  AdaptivePhotoTheme get _activeTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTabIndex == 1 ? 1 : 0;
    widget.ritualsStore.addListener(_syncCountdownTicker);
    if (!widget.ritualsStore.isLoaded) {
      unawaited(widget.ritualsStore.load().catchError((Object _) {}));
    }
    _syncCountdownTicker();
    if (widget.highlightCapsuleId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final target = widget.ritualsStore.timeCapsuleById(
          widget.highlightCapsuleId!,
        );
        if (target != null && target.isOpened) {
          setState(() => _tabIndex = 1);
          unawaited(_openLetterForReading(target, isReplay: false));
        } else if (target != null && target.isDueAt(_now)) {
          unawaited(_openDueCapsule(target));
        }
      });
    }
  }

  @override
  void dispose() {
    widget.ritualsStore.removeListener(_syncCountdownTicker);
    _countdownTicker?.cancel();
    _countdownTicker = null;
    _activeTickerInterval = null;
    super.dispose();
  }

  /// 仅当存在 24 小时内未到期胶囊时开启轻量自动刷新定时器（到点免重启自动切为可破蜡启封）。
  void _syncCountdownTicker() {
    if (!mounted) return;
    final now = _now;
    Duration? shortest;
    for (final c in widget.ritualsStore.sealedTimeCapsules) {
      final rem = c.remainingDurationAt(now);
      if (rem > Duration.zero && rem < const Duration(hours: 24)) {
        if (shortest == null || rem < shortest) {
          shortest = rem;
        }
      }
    }
    final Duration? desiredInterval = shortest == null
        ? null
        : (shortest < const Duration(minutes: 2)
              ? const Duration(seconds: 1)
              : const Duration(seconds: 15));

    if (desiredInterval == _activeTickerInterval) return;
    _countdownTicker?.cancel();
    _countdownTicker = null;
    _activeTickerInterval = desiredInterval;
    if (desiredInterval != null) {
      _countdownTicker = Timer.periodic(desiredInterval, (_) {
        if (!mounted) return;
        setState(() {});
        _syncCountdownTicker();
      });
    }
  }

  Future<void> _composeNewCapsule() async {
    final theme = _activeTheme;
    final created = await showTimeCapsuleEditorSheet(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      ritualsStore: widget.ritualsStore,
      envelopeService: _envelopeService,
    );
    if (!mounted || created == null) return;
    setState(() => _tabIndex = 0);
    GlassToast.show(
      context,
      '已用「${created.sealStyle.label}」火漆封存《${created.title}》',
      theme: _activeTheme,
      icon: Icons.auto_awesome_rounded,
    );
  }

  Future<void> _openDueCapsule(TimeCapsuleEntry capsule) async {
    final now = _now;
    var markedOpened = false;
    final opened = await showTimeCapsuleRevealExperience(
      context,
      theme: _activeTheme,
      capsule: capsule,
      libraryStore: widget.libraryStore,
      isReplay: false,
      openedAtOverride: now,
      onOpened: () {
        if (!markedOpened) {
          markedOpened = true;
          unawaited(
            widget.ritualsStore.openTimeCapsule(
              capsule.id,
              early: false,
              now: now,
              libraryStore: widget.libraryStore,
            ),
          );
        }
      },
    );
    if (!mounted) return;
    if (opened && !markedOpened) {
      await widget.ritualsStore.openTimeCapsule(
        capsule.id,
        early: false,
        now: now,
        libraryStore: widget.libraryStore,
      );
    }
    if (opened && mounted) {
      setState(() => _tabIndex = 1);
    }
  }

  Future<void> _confirmAndOpenEarly(TimeCapsuleEntry capsule) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = _activeTheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) {
        return AlertDialog(
          key: const Key('capsule_early_open_confirm_dialog'),
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Row(
            children: <Widget>[
              Icon(
                Icons.warning_amber_rounded,
                size: 19,
                color: theme.dangerColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '确认紧急提前启封？',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            '《${capsule.title}》距离原定解封时间还剩（${capsule.countdownLabelAt(_now)}）。\n\n提前破蜡后无法重新封存，信纸将永久刻录「提前启封印记」并移入已启封珍藏馆。',
            style: AppTheme.bodyStyle.copyWith(
              color: theme.textPrimary,
              fontSize: 13.5,
              height: 1.55,
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dCtx).pop(false),
              child: Text(
                '再等等',
                style: TextStyle(color: theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('capsule_early_open_confirm_btn'),
              onPressed: () => Navigator.of(dCtx).pop(true),
              child: Text(
                '确认提前启封',
                style: TextStyle(
                  color: theme.dangerColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;

    final updated = await widget.ritualsStore.openTimeCapsule(
      capsule.id,
      early: true,
      now: _now,
      libraryStore: widget.libraryStore,
    );
    if (!mounted || updated == null) return;
    await showTimeCapsuleRevealExperience(
      context,
      theme: _activeTheme,
      capsule: updated,
      libraryStore: widget.libraryStore,
      isReplay: false,
    );
    if (mounted) {
      setState(() => _tabIndex = 1);
    }
  }

  Future<void> _openLetterForReading(
    TimeCapsuleEntry capsule, {
    required bool isReplay,
  }) async {
    await showTimeCapsuleRevealExperience(
      context,
      theme: _activeTheme,
      capsule: capsule,
      libraryStore: widget.libraryStore,
      isReplay: isReplay,
      skipEnvelopeToLetter: !isReplay,
    );
  }

  Future<void> _sendCapsuleToPartner(TimeCapsuleEntry capsule) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = _activeTheme;
    final mode = await showDialog<({WaxEnvelopeDeliveryMode mode, String pass})>(
      context: context,
      builder: (_) => _SendCapsulePartnerDialog(theme: theme),
    );
    if (!mounted || mode == null) return;

    final result = await _envelopeService.exportTimeCapsule(
      capsulePayloadJson: jsonEncode(capsule.toJson()),
      photoPaths: capsule.attachedPhotoPaths,
      voiceNote: capsule.voiceNote,
      greeting:
          '一封封存至 ${TimeCapsuleEntry.formatDotDate(capsule.unlockAtMs)} 的时光胶囊信',
      senderLabel: capsule.senderLabel.isNotEmpty
          ? capsule.senderLabel
          : widget.libraryStore.coupleLabel,
      themeId: widget.libraryStore.effectiveGalleryTheme().storageValue,
      unlockAtMs: capsule.unlockAtMs,
      sealStyle: capsule.sealStyle.storageKey,
      passphrase: mode.pass.isEmpty ? null : mode.pass,
      deliveryMode: mode.mode,
    );
    if (!mounted) return;
    if (result.isOk) {
      V3HapticsBridge.trigger('heart_bloom');
      GlassToast.show(
        context,
        mode.mode == WaxEnvelopeDeliveryMode.share
            ? '火漆时光胶囊已准备就绪，请发送给 TA'
            : '已保存 .withyou-capsule 时光胶囊文件',
        theme: _activeTheme,
        icon: Icons.check_circle_outline_rounded,
      );
    } else if (!result.isCancelled) {
      GlassToast.show(
        context,
        '导出时光胶囊失败，请稍后重试',
        theme: _activeTheme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  Future<void> _confirmDeleteCapsule(TimeCapsuleEntry capsule) async {
    final theme = _activeTheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '删除这封时光胶囊信？',
          style: ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: 15.8,
            fontWeight: FontWeight.w600,
          ),
        ),
        content: Text(
          '删除《${capsule.title}》后无法恢复，但不会影响你公开相册中的原照片。',
          style: AppTheme.bodyStyle.copyWith(
            color: theme.textSecondary,
            fontSize: 13.2,
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(false),
            child: Text('取消', style: TextStyle(color: theme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dCtx).pop(true),
            child: Text(
              '删除',
              style: TextStyle(
                color: theme.dangerColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    await widget.ritualsStore.deleteTimeCapsule(
      capsule.id,
      libraryStore: widget.libraryStore,
      externalReferencedVoiceFileNames:
          widget.interactionStore?.allVoiceFileNames ?? const <String>{},
    );
    if (mounted) {
      GlassToast.show(
        context,
        '已删除《${capsule.title}》',
        theme: _activeTheme,
        icon: Icons.delete_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        widget.ritualsStore,
        widget.libraryStore,
      ]),
      builder: (context, _) {
        final theme = _activeTheme;
        final media = MediaQuery.of(context);
        final compact = media.size.width <= 345;
        final hPad = compact ? 14.0 : 18.0;
        final now = _now;
        final sealedList = widget.ritualsStore.sealedTimeCapsules;
        final openedList = widget.ritualsStore.openedTimeCapsules;
        final dueCount = sealedList.where((c) => c.isDueAt(now)).length;

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            systemNavigationBarColor: theme.canvasBase,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('time_capsules_page'),
            backgroundColor: theme.canvasBase,
            body: SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // 顶栏
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 8),
                  child: Row(
                    children: <Widget>[
                      Semantics(
                        button: true,
                        label: '返回上一页',
                        child: SpringPressable(
                          key: const Key('capsules_back_btn'),
                          onTap: () => Navigator.of(context).pop(),
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 48,
                              minHeight: 48,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              heightFactor: 1.0,
                              child: Container(
                                width: 36,
                                height: 36,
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
                                  size: 16,
                                  color: theme.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              '时光胶囊信',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.sectionHeadingStyle(
                                color: theme.textPrimary,
                                fontSize: 17.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              dueCount > 0
                                  ? '有 $dueCount 封火漆信已到期可启封'
                                  : '火漆封存 · 永久时光信笺陈列馆',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: dueCount > 0
                                    ? theme.accent
                                    : theme.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 6),
                      Semantics(
                        button: true,
                        label: '写一封时光胶囊信',
                        child: SpringPressable(
                          key: const Key('capsules_compose_btn'),
                          onTap: _composeNewCapsule,
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 10 : 12,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.controlActiveBg,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.edit_outlined,
                                      size: 14,
                                      color: theme.controlActiveFg,
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      '写一封',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.controlActiveFg,
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w600,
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
                ),

                // 双分段极简 Tab：待启封 / 已启封珍藏
                Padding(
                  padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 12),
                  child: Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.surfaceSecondary,
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        _buildSegmentTab(
                          key: const Key('capsules_tab_sealed'),
                          index: 0,
                          label: '待启封 (${sealedList.length})',
                          theme: theme,
                        ),
                        _buildSegmentTab(
                          key: const Key('capsules_tab_opened'),
                          index: 1,
                          label: '已启封珍藏 (${openedList.length})',
                          theme: theme,
                        ),
                      ],
                    ),
                  ),
                ),

                Expanded(
                  child: _tabIndex == 0
                      ? _buildSealedTab(sealedList, now, theme, hPad, compact)
                      : _buildOpenedArchiveTab(openedList, theme, hPad, compact),
                ),
              ],
            ),
          ),
          ),
        );
      },
    );
  }

  Widget _buildSegmentTab({
    required Key key,
    required int index,
    required String label,
    required AdaptivePhotoTheme theme,
  }) {
    final active = _tabIndex == index;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            setState(() => _tabIndex = index);
          },
          child: AnimatedContainer(
            duration: AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7.5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: active ? theme.paperFrameBg : Colors.transparent,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: active ? theme.textPrimary : theme.textSecondary,
                fontSize: 12.2,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSealedTab(
    List<TimeCapsuleEntry> list,
    DateTime now,
    AdaptivePhotoTheme theme,
    double hPad,
    bool compact,
  ) {
    if (list.isEmpty) {
      return _buildEmptyState(
        theme: theme,
        icon: Icons.mark_email_unread_outlined,
        title: '还没有封存中的时光胶囊信',
        subtitle: '写一封信寄给明年的今天或下一个纪念日，让时光替你们保存这份心动',
        ctaLabel: '写下第一封时光胶囊信',
        onCta: _composeNewCapsule,
      );
    }

    return ListView.separated(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 28),
      itemCount: list.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (context, idx) {
        final c = list[idx];
        final isDue = c.isDueAt(now);
        final countdownText = c.countdownLabelAt(now);
        final style = c.sealStyle;

        return OpticalSurfaceCard(
          key: ValueKey<String>('capsule_sealed_card_${c.id}'),
          theme: theme,
          color: theme.paperFrameBg,
          borderRadius: theme.cardRadius,
          borderColor: isDue
              ? style.waxColor.withValues(alpha: 0.6)
              : theme.cardBorderColor,
          borderWidth: isDue ? 1.1 : theme.cardBorderWidth,
          padding: const EdgeInsets.all(15),
          compact: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  WaxSealMedallionWidget(style: style, size: 46),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: <Widget>[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: isDue
                                      ? style.waxColor.withValues(
                                          alpha: theme.isLight ? 0.14 : 0.28,
                                        )
                                      : theme.surfaceSecondary,
                                ),
                                child: Text(
                                  countdownText,
                                  key: ValueKey<String>(
                                    'capsule_countdown_${c.id}',
                                  ),
                                  style: ThemeTypography.metaStyle(
                                    color: isDue
                                        ? (theme.isLight
                                              ? style.waxShadow
                                              : style.emblemColor)
                                        : theme.textSecondary,
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w600,
                                  ).copyWith(
                                    fontFeatures:
                                        ThemeTypography.tabularFigures,
                                  ),
                                ),
                            ),
                            if (c.isFromPartner)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.accent.withValues(alpha: 0.14),
                                ),
                                child: Text(
                                  '来自 TA',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          c.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.albumTitleStyle.copyWith(
                            fontSize: compact ? 16 : 17.5,
                            color: theme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '封存于 ${TimeCapsuleEntry.formatDotDate(c.createdAtMs)} · 解封 ${TimeCapsuleEntry.formatDotDateTime(c.unlockAtMs)}'
                          '${c.linkedAnniversaryTitle != null ? ' · ${c.linkedAnniversaryTitle}' : ''}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: <Widget>[
                  if (isDue)
                    SpringPressable(
                      key: ValueKey<String>('capsule_open_due_${c.id}'),
                      onTap: () => _openDueCapsule(c),
                      borderRadius: 999,
                      rippleColor: style.waxHighlight,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: style.waxColor,
                        ),
                        child: Text(
                          '立即破蜡启封',
                          style: ThemeTypography.metaStyle(
                            color: style.emblemColor,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                  else ...<Widget>[
                    if (kWithYouTestLabEnabled)
                      SpringPressable(
                        key: ValueKey<String>('capsule_test_make_due_${c.id}'),
                        onTap: () async {
                          V3HapticsBridge.trigger('light_tap');
                          await widget.ritualsStore.debugMakeCapsuleDueNow(
                            c.id,
                            now: _now,
                            libraryStore: widget.libraryStore,
                          );
                          if (!context.mounted) return;
                          GlassToast.show(
                            context,
                            '已模拟到期：可立即破蜡，或退回首页验证自动弹出',
                            theme: theme,
                            icon: Icons.science_outlined,
                          );
                        },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.accent.withValues(
                              alpha: theme.isLight ? 0.12 : 0.22,
                            ),
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.45),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            '模拟到期',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    SpringPressable(
                      key: ValueKey<String>('capsule_early_open_${c.id}'),
                      onTap: () => _confirmAndOpenEarly(c),
                      borderRadius: 999,
                      rippleColor: theme.dangerColor,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Text(
                          '紧急提前启封',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.2,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                  SpringPressable(
                    key: ValueKey<String>('capsule_send_partner_${c.id}'),
                    onTap: () => _sendCapsuleToPartner(c),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6.5,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.cardSurfaceBg,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.send_outlined,
                            size: 13,
                            color: theme.accent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '寄给 TA',
                            style: ThemeTypography.metaStyle(
                              color: theme.textPrimary,
                              fontSize: 11.4,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: () => _confirmDeleteCapsule(c),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 6,
                      ),
                      child: Icon(
                        Icons.delete_outline_rounded,
                        size: 17,
                        color: theme.textSecondary.withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  /// 「已启封珍藏」：按年份排成「时光信笺陈列架」，支持随时重读、一键重播 4 阶开封动效、导出长信图。
  Widget _buildOpenedArchiveTab(
    List<TimeCapsuleEntry> list,
    AdaptivePhotoTheme theme,
    double hPad,
    bool compact,
  ) {
    if (list.isEmpty) {
      return _buildEmptyState(
        theme: theme,
        icon: Icons.auto_stories_outlined,
        title: '时光信笺陈列架还是空的',
        subtitle: '每一封亲手破蜡拆开的时光胶囊信，都会按年份永久珍藏在这里，随时重读或重播开封仪式',
        ctaLabel: '去封存一封新信',
        onCta: _composeNewCapsule,
      );
    }

    // 按启封年份降序分组
    final byYear = <int, List<TimeCapsuleEntry>>{};
    for (final c in list) {
      byYear.putIfAbsent(c.archiveYear, () => <TimeCapsuleEntry>[]).add(c);
    }
    final years = byYear.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));

    return ListView.builder(
      key: const Key('capsules_archive_shelf_list'),
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 28),
      itemCount: years.length,
      itemBuilder: (context, yearIdx) {
        final year = years[yearIdx];
        final items = byYear[year]!;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: EdgeInsets.fromLTRB(2, yearIdx == 0 ? 0 : 14, 2, 8),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '$year 年 · 时光信笺陈列架',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '共 ${items.length} 封',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.2,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ),
            for (final c in items) ...<Widget>[
              _buildOpenedShelfCard(c, theme, compact),
              const SizedBox(height: 10),
            ],
          ],
        );
      },
    );
  }

  Widget _buildOpenedShelfCard(
    TimeCapsuleEntry c,
    AdaptivePhotoTheme theme,
    bool compact,
  ) {
    final style = c.sealStyle;
    final openedMs = c.openedAtMs ?? c.unlockAtMs;
    final daysSpanned = c.daysSpannedAt(
      DateTime.fromMillisecondsSinceEpoch(openedMs),
    );
    return SpringPressable(
      key: ValueKey<String>('capsule_opened_card_${c.id}'),
      onTap: () => _openLetterForReading(c, isReplay: false),
      borderRadius: theme.cardRadius,
      rippleColor: theme.accent,
      child: OpticalSurfaceCard(
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: theme.cardRadius,
        padding: const EdgeInsets.all(15),
        compact: true,
        child: Stack(
          children: <Widget>[
            Positioned(
              right: -2,
              top: -2,
              child: Opacity(
                opacity: 0.25,
                child: WaxSealMedallionWidget(
                  style: style,
                  size: 40,
                  brokenRemnant: true,
                ),
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: <Widget>[
                    Text(
                      '封存于 ${TimeCapsuleEntry.formatDotDate(c.createdAtMs)} · 启封于 ${TimeCapsuleEntry.formatDotDate(openedMs)} · 跨越 $daysSpanned 天',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 10.6,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                    if (c.isOpenedEarly)
                      Container(
                        key: ValueKey<String>('capsule_early_mark_${c.id}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6.5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.accent.withValues(alpha: 0.14),
                        ),
                        child: Text(
                          '提前启封印记',
                          style: ThemeTypography.metaStyle(
                            color: theme.accent,
                            fontSize: 9.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.only(right: 34),
                  child: Text(
                    c.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AppTheme.albumTitleStyle.copyWith(
                      fontSize: compact ? 16.5 : 18,
                      color: theme.textPrimary,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  c.body.trim(),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTheme.bodyStyle.copyWith(
                    color: theme.textSecondary,
                    fontSize: 12.6,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 11),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    SpringPressable(
                      key: ValueKey<String>('capsule_reread_${c.id}'),
                      onTap: () => _openLetterForReading(c, isReplay: false),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          '重读信笺',
                          style: ThemeTypography.metaStyle(
                            color: theme.controlActiveFg,
                            fontSize: 11.4,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    SpringPressable(
                      key: ValueKey<String>('capsule_replay_${c.id}'),
                      onTap: () => _openLetterForReading(c, isReplay: true),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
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
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.replay_rounded,
                              size: 13,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '重播开封动效',
                              style: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (c.attachedPhotoPaths.isNotEmpty)
                      Text(
                        '附 ${c.attachedPhotoPaths.length} 张相纸',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 10.8,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState({
    required AdaptivePhotoTheme theme,
    required IconData icon,
    required String title,
    required String subtitle,
    required String ctaLabel,
    required VoidCallback onCta,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: OpticalSurfaceCard(
          theme: theme,
          color: theme.paperFrameBg,
          borderRadius: theme.cardRadius,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 32, color: theme.accent),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: 15.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: AppTheme.bodyStyle.copyWith(
                  color: theme.textSecondary,
                  fontSize: 12.8,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              SpringPressable(
                onTap: onCta,
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 9.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.controlActiveBg,
                  ),
                  child: Text(
                    ctaLabel,
                    style: ThemeTypography.metaStyle(
                      color: theme.controlActiveFg,
                      fontSize: 12.4,
                      fontWeight: FontWeight.w600,
                    ),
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

class _SendCapsulePartnerDialog extends StatefulWidget {
  const _SendCapsulePartnerDialog({required this.theme});

  final AdaptivePhotoTheme theme;

  @override
  State<_SendCapsulePartnerDialog> createState() =>
      _SendCapsulePartnerDialogState();
}

class _SendCapsulePartnerDialogState extends State<_SendCapsulePartnerDialog> {
  late final TextEditingController _passCtrl;

  @override
  void initState() {
    super.initState();
    _passCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _passCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return AlertDialog(
      key: const Key('capsule_send_partner_dialog'),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        '寄出火漆时光胶囊',
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '生成专属 .withyou-capsule 加密火漆包寄给 TA，对方导入后同样保持火漆锁定，静待解封日。',
            style: AppTheme.bodyStyle.copyWith(
              color: theme.textSecondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _passCtrl,
            maxLength: 16,
            cursorColor: theme.accent,
            style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
            decoration: InputDecoration(
              isDense: true,
              counterText: '',
              labelText: '6 位拆信口令（选填）',
              labelStyle: TextStyle(color: theme.textSecondary),
              hintText: '留空则明文封缄',
            ),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消', style: TextStyle(color: theme.textSecondary)),
        ),
        TextButton(
          key: const Key('capsule_send_save_saf_btn'),
          onPressed: () => Navigator.of(context).pop((
            mode: WaxEnvelopeDeliveryMode.saveSaf,
            pass: _passCtrl.text.trim(),
          )),
          child: Text('另存文件', style: TextStyle(color: theme.textPrimary)),
        ),
        TextButton(
          key: const Key('capsule_send_share_btn'),
          onPressed: () => Navigator.of(context).pop((
            mode: WaxEnvelopeDeliveryMode.share,
            pass: _passCtrl.text.trim(),
          )),
          child: Text(
            '立即分享给 TA',
            style: TextStyle(
              color: theme.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
