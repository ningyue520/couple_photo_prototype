import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../config/test_lab_flags.dart';
import '../models/time_capsule_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'anniversary_date_picker.dart';
import 'glass_toast.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';
import 'wax_envelope_reveal_dialog.dart';

/// 弹出「写一封火漆时光胶囊信」阳光桌面纯色面板：
/// - 精确到分钟的「解封时间」选择（丰富快捷预设 + `YYYY.MM.DD` 与 `HH:mm` 双自定义胶囊 + 一键关联公农历纪念日）；
/// - 挑选 4 种火漆蜡色与印章纹样；
/// - 附选公开相册照片（严禁暗室与回收站）；
/// - 长按 0.8 秒蓄力「按下火漆封印」；
/// - 可选勾选封存后立即导出 `.withyou-capsule` 寄给 TA。
Future<TimeCapsuleEntry?> showTimeCapsuleEditorSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  WaxEnvelopeService? envelopeService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<TimeCapsuleEntry>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x661C1917),
    builder: (sheetCtx) => _TimeCapsuleEditorSheetBody(
      hostContext: context,
      theme: theme,
      libraryStore: libraryStore,
      ritualsStore: ritualsStore,
      envelopeService: envelopeService ?? WaxEnvelopeService.instance,
    ),
  );
}

class _UnlockPresetOption {
  const _UnlockPresetOption({
    required this.id,
    required this.label,
    this.relativeDuration,
    this.monthsOffset,
    this.yearsOffset,
  });

  final String id;
  final String label;
  final Duration? relativeDuration;
  final int? monthsOffset;
  final int? yearsOffset;

  DateTime resolveFrom(DateTime now) {
    if (relativeDuration != null) {
      return now.add(relativeDuration!);
    }
    if (monthsOffset != null) {
      return DateTime(
        now.year,
        now.month + monthsOffset!,
        now.day,
        now.hour,
        now.minute,
      );
    }
    if (yearsOffset != null) {
      return DateTime(
        now.year + yearsOffset!,
        now.month,
        now.day,
        now.hour,
        now.minute,
      );
    }
    return now.add(const Duration(days: 30));
  }
}

class _TimeCapsuleEditorSheetBody extends StatefulWidget {
  const _TimeCapsuleEditorSheetBody({
    required this.hostContext,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    required this.envelopeService,
  });

  final BuildContext hostContext;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final WaxEnvelopeService envelopeService;

  @override
  State<_TimeCapsuleEditorSheetBody> createState() =>
      _TimeCapsuleEditorSheetBodyState();
}

class _TimeCapsuleEditorSheetBodyState
    extends State<_TimeCapsuleEditorSheetBody>
    with SingleTickerProviderStateMixin {
  static const Duration _sealHoldDuration = Duration(milliseconds: 800);
  static const int _maxAttachedPhotos = 4;

  static final List<_UnlockPresetOption> _presets = <_UnlockPresetOption>[
    if (kWithYouTestLabEnabled)
      const _UnlockPresetOption(
        id: '10s',
        label: '10 秒后(测)',
        relativeDuration: Duration(seconds: 10),
      ),
    const _UnlockPresetOption(
      id: '1m',
      label: '1 分钟后',
      relativeDuration: Duration(minutes: 1),
    ),
    const _UnlockPresetOption(
      id: '10m',
      label: '10 分钟后',
      relativeDuration: Duration(minutes: 10),
    ),
    const _UnlockPresetOption(
      id: '1h',
      label: '1 小时后',
      relativeDuration: Duration(hours: 1),
    ),
    const _UnlockPresetOption(
      id: '1d',
      label: '明天此时',
      relativeDuration: Duration(days: 1),
    ),
    const _UnlockPresetOption(
      id: '7d',
      label: '7 天后',
      relativeDuration: Duration(days: 7),
    ),
    const _UnlockPresetOption(
      id: '30d',
      label: '30 天后',
      relativeDuration: Duration(days: 30),
    ),
    const _UnlockPresetOption(
      id: '100d',
      label: '100 天后',
      relativeDuration: Duration(days: 100),
    ),
    const _UnlockPresetOption(
      id: '6m',
      label: '半年后',
      monthsOffset: 6,
    ),
    const _UnlockPresetOption(
      id: '1y',
      label: '一年后',
      yearsOffset: 1,
    ),
  ];

  late final TextEditingController _titleCtrl;
  late final TextEditingController _bodyCtrl;
  late final TextEditingController _senderCtrl;
  late final TextEditingController _passphraseCtrl;
  late final AnimationController _sealCtrl;

  late DateTime _unlockDateTime;
  String? _selectedPresetId = '1y';
  String? _linkedAnniversaryTitle;
  WaxSealStyle _sealStyle = WaxSealStyle.amberHearts;
  final List<String> _selectedPhotoPaths = <String>[];
  bool _exportForPartner = false;
  bool _submitting = false;
  bool _sealedDone = false;
  Timer? _chargeHapticTimer;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _unlockDateTime = DateTime(
      now.year + 1,
      now.month,
      now.day,
      now.hour,
      now.minute,
    );
    _titleCtrl = TextEditingController();
    _bodyCtrl = TextEditingController();
    _senderCtrl = TextEditingController(text: widget.libraryStore.coupleLabel);
    _passphraseCtrl = TextEditingController();
    _sealCtrl = AnimationController(vsync: this, duration: _sealHoldDuration)
      ..addStatusListener(_onSealStatus);
  }

  @override
  void dispose() {
    _chargeHapticTimer?.cancel();
    _sealCtrl.removeStatusListener(_onSealStatus);
    _sealCtrl.dispose();
    _titleCtrl.dispose();
    _bodyCtrl.dispose();
    _senderCtrl.dispose();
    _passphraseCtrl.dispose();
    super.dispose();
  }

  static bool _isPublicSafePath(String path) {
    final lower = path.trim().replaceAll('\\', '/').toLowerCase();
    if (lower.isEmpty) return false;
    return !lower.contains('/private_vault/') &&
        !lower.contains('/vault_media/') &&
        !lower.contains('/vault_thumbs/') &&
        !lower.endsWith('.wyv') &&
        !lower.endsWith('.wyvm');
  }

  List<LibraryPhotoEntry> _publicPhotos() {
    final trashed = widget.libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.id)
        .toSet();
    return widget.libraryStore.orderedPhotoEntries
        .where(
          (e) =>
              !trashed.contains(e.photo.id) &&
              _isPublicSafePath(e.photo.assetPath),
        )
        .take(24)
        .toList(growable: false);
  }

  _UnlockPresetOption? _findPreset(String? id) {
    if (id == null) return null;
    for (final p in _presets) {
      if (p.id == id) return p;
    }
    return null;
  }

  DateTime _resolveEffectiveUnlockDateTime(DateTime now) {
    final preset = _findPreset(_selectedPresetId);
    if (preset != null && preset.relativeDuration != null) {
      // 短时相对预设按按下封印的此刻实时计算，避免写信耗时导致刚封存就过期
      return preset.resolveFrom(now);
    }
    return _unlockDateTime;
  }

  void _onSealStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_submitting && !_sealedDone) {
      _sealedDone = true;
      _chargeHapticTimer?.cancel();
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.sparkle));
      unawaited(_commitCapsule());
    }
  }

  Future<void> _commitCapsule() async {
    if (_submitting) return;
    final now = DateTime.now();
    final targetUnlock = _resolveEffectiveUnlockDateTime(now);
    if (!targetUnlock.isAfter(now)) {
      _sealedDone = false;
      _sealCtrl.reset();
      if (mounted) {
        GlassToast.show(
          context,
          '请选择一个未来的解封时刻',
          theme: widget.theme,
          icon: Icons.schedule_rounded,
        );
      }
      return;
    }

    setState(() => _submitting = true);
    try {
      final title = _titleCtrl.text.trim();
      final body = _bodyCtrl.text.trim();
      final sender = _senderCtrl.text.trim();
      final entry = await widget.ritualsStore.addTimeCapsule(
        title: title,
        body: body,
        unlockAt: targetUnlock,
        sealStyle: _sealStyle,
        senderLabel: sender,
        attachedPhotoPaths: _selectedPhotoPaths,
        linkedAnniversaryTitle: _linkedAnniversaryTitle,
        createdAt: now,
        libraryStore: widget.libraryStore,
      );

      if (_exportForPartner) {
        final pass = _passphraseCtrl.text.trim();
        await widget.envelopeService.exportTimeCapsule(
          capsulePayloadJson: jsonEncode(entry.toJson()),
          photoPaths: entry.attachedPhotoPaths,
          greeting:
              '一封封存至 ${TimeCapsuleEntry.formatDotDateTime(entry.unlockAtMs)} 的时光胶囊信',
          senderLabel: sender,
          themeId: widget.libraryStore.galleryTheme.storageValue,
          unlockAtMs: entry.unlockAtMs,
          sealStyle: entry.sealStyle.storageKey,
          passphrase: pass.isEmpty ? null : pass,
          deliveryMode: WaxEnvelopeDeliveryMode.share,
        );
      }

      if (!mounted) return;
      Navigator.of(context).pop(entry);
    } catch (_) {
      _sealedDone = false;
      _sealCtrl.reset();
      if (mounted) {
        GlassToast.show(
          context,
          '封存时光胶囊失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _onHoldDown() {
    if (_submitting || _sealedDone) return;
    if (_titleCtrl.text.trim().isEmpty) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '先给这封时光胶囊信起个标题吧',
        theme: widget.theme,
        icon: Icons.edit_outlined,
      );
      return;
    }
    if (_bodyCtrl.text.trim().isEmpty) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '写下几句想对未来的我们说的话吧',
        theme: widget.theme,
        icon: Icons.edit_note_rounded,
      );
      return;
    }
    final now = DateTime.now();
    final targetUnlock = _resolveEffectiveUnlockDateTime(now);
    if (!targetUnlock.isAfter(now)) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '请选择一个未来的解封时刻',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
      return;
    }

    unawaited(HapticsService.instance.trigger(HapticCue.sparkleCharge));
    _chargeHapticTimer?.cancel();
    _chargeHapticTimer = Timer.periodic(
      const Duration(milliseconds: 220),
      (_) {
        if (!_sealedDone && _sealCtrl.isAnimating) {
          unawaited(HapticsService.instance.trigger(HapticCue.sparkleCharge));
        }
      },
    );
    _sealCtrl.forward();
  }

  void _onHoldCancel() {
    _chargeHapticTimer?.cancel();
    if (_sealedDone || _submitting) return;
    if (_sealCtrl.value > 0 && _sealCtrl.value < 1.0) {
      _sealCtrl.reverse();
    }
  }

  Future<void> _pickCustomUnlockDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showAnniversaryDatePickerDialog(
      context,
      initialDate: _unlockDateTime.isBefore(today) ? today : _unlockDateTime,
      firstDate: today,
      lastDate: DateTime(now.year + 25, 12, 31),
      theme: widget.theme,
      headerTitle: '选择解封日期',
    );
    if (!mounted || picked == null) return;
    var candidate = DateTime(
      picked.year,
      picked.month,
      picked.day,
      _unlockDateTime.hour,
      _unlockDateTime.minute,
    );
    // 若选了今天且原时分已过去，自动顺延到 10 分钟后方便直接微调
    final freshNow = DateTime.now();
    if (!candidate.isAfter(freshNow)) {
      final bump = freshNow.add(const Duration(minutes: 10));
      if (bump.year == picked.year &&
          bump.month == picked.month &&
          bump.day == picked.day) {
        candidate = DateTime(
          bump.year,
          bump.month,
          bump.day,
          bump.hour,
          bump.minute,
        );
      }
    }
    setState(() {
      _unlockDateTime = candidate;
      _selectedPresetId = null;
      _linkedAnniversaryTitle = null;
    });
  }

  Future<void> _pickCustomUnlockTime() async {
    V3HapticsBridge.trigger('light_tap');
    final picked = await showDialog<({int hour, int minute})>(
      context: context,
      builder: (dCtx) => _SunlitHourMinutePickerDialog(
        theme: widget.theme,
        initialHour: _unlockDateTime.hour,
        initialMinute: _unlockDateTime.minute,
      ),
    );
    if (!mounted || picked == null) return;
    final candidate = DateTime(
      _unlockDateTime.year,
      _unlockDateTime.month,
      _unlockDateTime.day,
      picked.hour,
      picked.minute,
    );
    if (!candidate.isAfter(DateTime.now())) {
      GlassToast.show(
        context,
        '该时刻已经过去啦，请挑选一个未来分钟或改选明天',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
      return;
    }
    setState(() {
      _unlockDateTime = candidate;
      _selectedPresetId = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final media = MediaQuery.of(context);
    final screenWidth = media.size.width;
    final dpr = media.devicePixelRatio;
    final compact = screenWidth <= 345;
    final maxH = (media.size.height - media.viewInsets.bottom - 20).clamp(
      340.0,
      media.size.height * 0.92,
    );
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final now = DateTime.now();
    final upcomingAnniversaries = widget.libraryStore
        .resolveAnniversariesOn(now)
        .take(4)
        .toList(growable: false);
    final publicPhotos = _publicPhotos();

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, media.viewInsets.bottom + 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Container(
          key: const Key('time_capsule_editor_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          decoration: BoxDecoration(
            color: theme.paperFrameBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 34,
                    height: 3.2,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(99),
                      color: theme.textSecondary.withValues(alpha: 0.30),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    WaxSealMedallionWidget(style: _sealStyle, size: 30),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            '封存一封时光胶囊信',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.sectionHeadingStyle(
                              color: theme.textPrimary,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            '到期自动浮现火漆信封 · 100% 本机离线珍藏',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                    SpringPressable(
                      onTap: () => Navigator.of(context).pop(),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: theme.surfaceSecondary,
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: theme.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        // 标题
                        _buildInputBox(
                          theme,
                          child: TextField(
                            key: const Key('capsule_editor_title_input'),
                            controller: _titleCtrl,
                            maxLength: 36,
                            style: AppTheme.bodyStyle.copyWith(
                              color: theme.textPrimary,
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                            ),
                            cursorColor: theme.accent,
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              border: InputBorder.none,
                              hintText: '给未来的信起一个标题，如「致一年后的我们」',
                              hintStyle: ThemeTypography.metaStyle(
                                color: theme.textSecondary.withValues(
                                  alpha: 0.7,
                                ),
                                fontSize: 12.8,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),

                        // 正文
                        _buildInputBox(
                          theme,
                          child: TextField(
                            key: const Key('capsule_editor_body_input'),
                            controller: _bodyCtrl,
                            minLines: 4,
                            maxLines: 8,
                            maxLength: 1500,
                            style: AppTheme.bodyStyle.copyWith(
                              color: theme.textPrimary,
                              fontSize: 13.8,
                              height: 1.6,
                            ),
                            cursorColor: theme.accent,
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              border: InputBorder.none,
                              hintText: '写下此刻最想封存的心事、悄悄话或对未来的约定…',
                              hintStyle: ThemeTypography.metaStyle(
                                color: theme.textSecondary.withValues(
                                  alpha: 0.7,
                                ),
                                fontSize: 12.6,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // 解封时间（精确到分钟 YYYY.MM.DD HH:mm）
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Text(
                                '解封时间',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 11.8,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Flexible(
                              child: Text(
                                TimeCapsuleEntry.formatDotDateTime(
                                  _unlockDateTime.millisecondsSinceEpoch,
                                ),
                                key: const Key('capsule_editor_unlock_preview'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.accent,
                                  fontSize: 11.2,
                                  fontWeight: FontWeight.w600,
                                ).copyWith(
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: _presets.map((preset) {
                            final selected =
                                _linkedAnniversaryTitle == null &&
                                _selectedPresetId == preset.id;
                            return GestureDetector(
                              key: ValueKey<String>(
                                'capsule_preset_${preset.id}',
                              ),
                              onTap: () {
                                V3HapticsBridge.trigger('light_tap');
                                final freshNow = DateTime.now();
                                setState(() {
                                  _selectedPresetId = preset.id;
                                  _linkedAnniversaryTitle = null;
                                  _unlockDateTime = preset.resolveFrom(freshNow);
                                });
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: selected
                                      ? theme.controlActiveBg
                                      : theme.surfaceSecondary,
                                  border: Border.all(
                                    color: selected
                                        ? theme.controlActiveBg
                                        : theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  preset.label,
                                  style: ThemeTypography.metaStyle(
                                    color: selected
                                        ? theme.controlActiveFg
                                        : theme.textPrimary,
                                    fontSize: 11.2,
                                    fontWeight: selected
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                  ),
                                ),
                              ),
                            );
                          }).toList(growable: false),
                        ),
                        const SizedBox(height: 8),

                        // 双自定义胶囊：日期 YYYY.MM.DD + 时间 HH:mm
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: <Widget>[
                            GestureDetector(
                              key: const Key('capsule_editor_custom_date_btn'),
                              onTap: _pickCustomUnlockDate,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6.5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.accent.withValues(alpha: 0.38),
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.calendar_today_outlined,
                                      size: 12.5,
                                      color: theme.accent,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      TimeCapsuleEntry.formatDotDate(
                                        _unlockDateTime.millisecondsSinceEpoch,
                                      ),
                                      style: ThemeTypography.metaStyle(
                                        color: theme.accent,
                                        fontSize: 11.4,
                                        fontWeight: FontWeight.w600,
                                      ).copyWith(
                                        fontFeatures:
                                            ThemeTypography.tabularFigures,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            GestureDetector(
                              key: const Key('capsule_editor_custom_time_btn'),
                              onTap: _pickCustomUnlockTime,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 6.5,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.accent.withValues(alpha: 0.38),
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.schedule_rounded,
                                      size: 13,
                                      color: theme.accent,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      TimeCapsuleEntry.formatHourMinute(
                                        _unlockDateTime,
                                      ),
                                      style: ThemeTypography.metaStyle(
                                        color: theme.accent,
                                        fontSize: 11.4,
                                        fontWeight: FontWeight.w600,
                                      ).copyWith(
                                        fontFeatures:
                                            ThemeTypography.tabularFigures,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (upcomingAnniversaries.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: upcomingAnniversaries.map((res) {
                              final selected =
                                  _linkedAnniversaryTitle == res.item.title;
                              return GestureDetector(
                                key: ValueKey<String>(
                                  'capsule_link_anniv_${res.item.id}',
                                ),
                                onTap: () {
                                  V3HapticsBridge.trigger('light_tap');
                                  final freshNow = DateTime.now();
                                  var target = DateTime(
                                    res.nextOccurrence.year,
                                    res.nextOccurrence.month,
                                    res.nextOccurrence.day,
                                    9,
                                    0,
                                  );
                                  if (!target.isAfter(freshNow)) {
                                    target = freshNow.add(
                                      const Duration(minutes: 10),
                                    );
                                  }
                                  setState(() {
                                    _unlockDateTime = target;
                                    _selectedPresetId = null;
                                    _linkedAnniversaryTitle = res.item.title;
                                  });
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(10),
                                    color: selected
                                        ? theme.accent.withValues(
                                            alpha: theme.isLight ? 0.14 : 0.24,
                                          )
                                        : theme.cardSurfaceBg,
                                    border: Border.all(
                                      color: selected
                                          ? theme.accent
                                          : theme.cardBorderColor,
                                      width: theme.cardBorderWidth,
                                    ),
                                  ),
                                  child: Text(
                                    '关联 ${res.item.isLunar ? '农历 ' : ''}${res.item.title} (${res.nextOccurrence.month}.${res.nextOccurrence.day})',
                                    style: ThemeTypography.metaStyle(
                                      color: selected
                                          ? theme.accent
                                          : theme.textSecondary,
                                      fontSize: 10.8,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(growable: false),
                          ),
                        ],
                        const SizedBox(height: 14),

                        // 4 种火漆蜡色纹样选择
                        Text(
                          '挑选火漆蜡色与印章纹样',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 8),
                        GridView.count(
                          crossAxisCount: 2,
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                          childAspectRatio: compact ? 2.15 : 2.55,
                          children: WaxSealStyle.values.map((style) {
                            final active = _sealStyle == style;
                            return GestureDetector(
                              key: ValueKey<String>(
                                'capsule_seal_style_${style.storageKey}',
                              ),
                              onTap: () {
                                V3HapticsBridge.trigger('light_tap');
                                setState(() => _sealStyle = style);
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  color: active
                                      ? style.waxColor.withValues(
                                          alpha: theme.isLight ? 0.10 : 0.22,
                                        )
                                      : theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: active
                                        ? style.waxColor
                                        : theme.cardBorderColor,
                                    width: active ? 1.1 : theme.cardBorderWidth,
                                  ),
                                ),
                                child: Row(
                                  children: <Widget>[
                                    WaxSealMedallionWidget(
                                      style: style,
                                      size: 30,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: <Widget>[
                                          Text(
                                            style.label,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textPrimary,
                                              fontSize: 11.8,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                          Text(
                                            style.subtitle,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: ThemeTypography.metaStyle(
                                              color: theme.textSecondary,
                                              fontSize: 9.6,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }).toList(growable: false),
                        ),
                        const SizedBox(height: 14),

                        // 附选公开相册照片
                        if (publicPhotos.isNotEmpty) ...<Widget>[
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '随信夹入公开拍立得照片（最多 $_maxAttachedPhotos 张）',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                '${_selectedPhotoPaths.length}/$_maxAttachedPhotos',
                                style: ThemeTypography.metaStyle(
                                  color: theme.accent,
                                  fontSize: 11.2,
                                ).copyWith(
                                  fontFeatures: ThemeTypography.tabularFigures,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 70,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              itemCount: publicPhotos.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (context, idx) {
                                final entry = publicPhotos[idx];
                                final path = entry.photo.assetPath;
                                final selected = _selectedPhotoPaths.contains(
                                  path,
                                );
                                return GestureDetector(
                                  key: ValueKey<String>(
                                    'capsule_attach_photo_${entry.photo.id}',
                                  ),
                                  onTap: () {
                                    V3HapticsBridge.trigger('light_tap');
                                    setState(() {
                                      if (selected) {
                                        _selectedPhotoPaths.remove(path);
                                      } else if (_selectedPhotoPaths.length <
                                          _maxAttachedPhotos) {
                                        _selectedPhotoPaths.add(path);
                                      } else {
                                        GlassToast.show(
                                          context,
                                          '每封信最多夹入 $_maxAttachedPhotos 张拍立得照片',
                                          theme: theme,
                                          icon: Icons.photo_outlined,
                                        );
                                      }
                                    });
                                  },
                                  child: Container(
                                    width: 66,
                                    height: 66,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(11),
                                      border: Border.all(
                                        color: selected
                                            ? theme.accent
                                            : theme.cardBorderColor,
                                        width: selected
                                            ? 2.0
                                            : theme.cardBorderWidth,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: <Widget>[
                                        Image(
                                          image:
                                              PhotoImageProviders.stillForTier(
                                            path,
                                            tier: PhotoDecodeTier.microGrid,
                                            logicalScreenWidth:
                                                screenWidth * 0.25,
                                            devicePixelRatio: dpr,
                                            isAnimated:
                                                entry.photo.isAnimatedImage,
                                          ),
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) => ColoredBox(
                                            color: theme.surfaceSecondary,
                                          ),
                                        ),
                                        if (selected)
                                          Positioned(
                                            top: 4,
                                            right: 4,
                                            child: Container(
                                              width: 18,
                                              height: 18,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                color: theme.accent,
                                              ),
                                              child: Icon(
                                                Icons.check_rounded,
                                                size: 12,
                                                color: theme.onAccent,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],

                        // 署名与可选寄给 TA
                        _buildInputBox(
                          theme,
                          child: TextField(
                            controller: _senderCtrl,
                            maxLength: 24,
                            style: ThemeTypography.bodyStyle(
                              color: theme.textPrimary,
                              fontSize: 13.2,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              border: InputBorder.none,
                              prefixText: '署名：',
                              prefixStyle: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 12.6,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Column(
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Text(
                                          '封存后立即导出 .withyou-capsule 寄给 TA',
                                          style: ThemeTypography.bodyStyle(
                                            color: theme.textPrimary,
                                            fontSize: 12.6,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                        Text(
                                          '对方导入后同样火漆封印，等待解封时刻共同拆开',
                                          style: ThemeTypography.metaStyle(
                                            color: theme.textSecondary,
                                            fontSize: 10.6,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  PureSwitch(
                                    key: const Key(
                                      'capsule_editor_export_partner_switch',
                                    ),
                                    value: _exportForPartner,
                                    onChanged: (v) =>
                                        setState(() => _exportForPartner = v),
                                    theme: theme,
                                  ),
                                ],
                              ),
                              if (_exportForPartner) ...<Widget>[
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _passphraseCtrl,
                                  maxLength: 16,
                                  style: TextStyle(
                                    color: theme.textPrimary,
                                    fontSize: 13,
                                  ),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    counterText: '',
                                    hintText: '可选 6 位拆信口令（留空则明文封缄）',
                                    hintStyle: ThemeTypography.metaStyle(
                                      color: theme.textSecondary.withValues(
                                        alpha: 0.72,
                                      ),
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),

                // 长按 0.8 秒蓄力「按下火漆封印」
                GestureDetector(
                  key: const Key('capsule_editor_hold_seal_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (_) => _onHoldDown(),
                  onTapUp: (_) => _onHoldCancel(),
                  onTapCancel: _onHoldCancel,
                  child: AnimatedBuilder(
                    animation: _sealCtrl,
                    builder: (context, _) {
                      final p = _sealCtrl.value.clamp(0.0, 1.0);
                      return Transform.scale(
                        scale: reduceMotion ? 1.0 : (1.0 - 0.02 * p),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: Stack(
                            alignment: Alignment.center,
                            children: <Widget>[
                              Container(
                                height: 46,
                                decoration: BoxDecoration(
                                  color: theme.surfaceSecondary,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: _sealStyle.waxColor.withValues(
                                      alpha: 0.55,
                                    ),
                                    width: 0.9,
                                  ),
                                ),
                              ),
                              Positioned.fill(
                                child: FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: p,
                                  child: ColoredBox(color: _sealStyle.waxColor),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      _submitting
                                          ? Icons.hourglass_top_rounded
                                          : Icons.local_post_office_outlined,
                                      size: 16,
                                      color: p > 0.45
                                          ? _sealStyle.emblemColor
                                          : _sealStyle.waxColor,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        _submitting
                                            ? '正在滴蜡封印…'
                                            : (p > 0.02
                                                  ? '继续按住压印火漆 ${(p * 100).round()}%'
                                                  : '长按 0.8 秒 · 按下火漆封印'),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.bodyStyle(
                                          color: p > 0.45
                                              ? _sealStyle.emblemColor
                                              : theme.textPrimary,
                                          fontSize: 13.6,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildInputBox(AdaptivePhotoTheme theme, {required Widget child}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: child,
    );
  }
}

/// 阳光桌面极净纯色时分选择器（精确到分钟 `HH:mm`，320×568 @1.5x 严守零溢出）。
class _SunlitHourMinutePickerDialog extends StatefulWidget {
  const _SunlitHourMinutePickerDialog({
    required this.theme,
    required this.initialHour,
    required this.initialMinute,
  });

  final AdaptivePhotoTheme theme;
  final int initialHour;
  final int initialMinute;

  @override
  State<_SunlitHourMinutePickerDialog> createState() =>
      _SunlitHourMinutePickerDialogState();
}

class _SunlitHourMinutePickerDialogState
    extends State<_SunlitHourMinutePickerDialog> {
  late int _hour;
  late int _minute;

  @override
  void initState() {
    super.initState();
    _hour = widget.initialHour.clamp(0, 23);
    _minute = widget.initialMinute.clamp(0, 59);
  }

  void _stepHour(int delta) {
    V3HapticsBridge.trigger('light_tap');
    setState(() => _hour = (_hour + delta) % 24);
  }

  void _stepMinute(int delta) {
    V3HapticsBridge.trigger('light_tap');
    setState(() => _minute = (_minute + delta) % 60);
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    return AlertDialog(
      key: const Key('capsule_custom_time_picker_dialog'),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        '选择解封时刻',
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                _buildUnitColumn(
                  theme: theme,
                  label: '时',
                  value: _hour.toString().padLeft(2, '0'),
                  incKey: const Key('capsule_time_hour_inc'),
                  decKey: const Key('capsule_time_hour_dec'),
                  onInc: () => _stepHour(1),
                  onDec: () => _stepHour(23),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    ':',
                    style: ThemeTypography.titleStyle(
                      color: theme.textPrimary,
                      fontSize: 24,
                    ),
                  ),
                ),
                _buildUnitColumn(
                  theme: theme,
                  label: '分',
                  value: _minute.toString().padLeft(2, '0'),
                  incKey: const Key('capsule_time_minute_inc'),
                  decKey: const Key('capsule_time_minute_dec'),
                  onInc: () => _stepMinute(1),
                  onDec: () => _stepMinute(59),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              alignment: WrapAlignment.center,
              children: const <(String, int, int)>[
                ('09:00', 9, 0),
                ('13:14', 13, 14),
                ('20:00', 20, 0),
                ('23:59', 23, 59),
              ].map((preset) {
                final active = _hour == preset.$2 && _minute == preset.$3;
                return GestureDetector(
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    setState(() {
                      _hour = preset.$2;
                      _minute = preset.$3;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: active
                          ? theme.controlActiveBg
                          : theme.surfaceSecondary,
                    ),
                    child: Text(
                      preset.$1,
                      style: ThemeTypography.metaStyle(
                        color: active
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                        fontSize: 11.2,
                        fontWeight: FontWeight.w600,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('取消', style: TextStyle(color: theme.textSecondary)),
        ),
        TextButton(
          key: const Key('capsule_time_picker_confirm_btn'),
          onPressed: () =>
              Navigator.of(context).pop((hour: _hour, minute: _minute)),
          child: Text(
            '确定',
            style: TextStyle(
              color: theme.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildUnitColumn({
    required AdaptivePhotoTheme theme,
    required String label,
    required String value,
    required Key incKey,
    required Key decKey,
    required VoidCallback onInc,
    required VoidCallback onDec,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          label,
          style: ThemeTypography.metaStyle(
            color: theme.textSecondary,
            fontSize: 11,
          ),
        ),
        const SizedBox(height: 4),
        GestureDetector(
          key: incKey,
          onTap: onInc,
          child: Container(
            width: 56,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: theme.surfaceSecondary,
            ),
            child: Icon(
              Icons.keyboard_arrow_up_rounded,
              size: 18,
              color: theme.textPrimary,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Container(
          width: 56,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          child: Text(
            value,
            style: ThemeTypography.titleStyle(
              color: theme.textPrimary,
              fontSize: 20,
            ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
          ),
        ),
        const SizedBox(height: 6),
        GestureDetector(
          key: decKey,
          onTap: onDec,
          child: Container(
            width: 56,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: theme.surfaceSecondary,
            ),
            child: Icon(
              Icons.keyboard_arrow_down_rounded,
              size: 18,
              color: theme.textPrimary,
            ),
          ),
        ),
      ],
    );
  }
}
