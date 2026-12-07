import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/test_lab_flags.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/voice_note_service.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'lazy_layout_helpers.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';
import 'voice_note_bar.dart';
import 'wax_envelope_reveal_dialog.dart';

/// 弹出「写一封火漆时光胶囊信」阳光桌面纯色面板：
/// - 正式版 3 枚极净快捷预设（`30 天后` / `半年后` / `一年后`）+ 合一精装日期时间铭牌（点击拉起一体化 5 列精密机械滚轮）；
/// - 内测版（`kWithYouTestLabEnabled`）额外提供短时快捷测试预设；
/// - 挑选 4 种火漆蜡色与印章纹样（紧凑完整短语零截断）；
/// - 长按 0.8 秒蓄力「按下火漆封印」伴真实 120Hz 实体铜印压蜡舞台 + 落印金环定格 260ms；
/// - 可选勾选封存后立即导出 `.withyou-capsule` 寄给 TA。
Future<TimeCapsuleEntry?> showTimeCapsuleEditorSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  WaxEnvelopeService? envelopeService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<TimeCapsuleEntry>(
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
    with TickerProviderStateMixin {
  static const Duration _sealHoldDuration = Duration(milliseconds: 800);
  static const Duration _sealSettleBloomDuration = Duration(milliseconds: 260);
  static const int _maxAttachedPhotos = 4;

  /// 正式版严格仅展示 3 枚极净快捷预设；测试版展示全量短时测试预设。
  static final List<_UnlockPresetOption> _presets = kWithYouTestLabEnabled
      ? const <_UnlockPresetOption>[
          _UnlockPresetOption(
            id: '10s',
            label: '10 秒后(测)',
            relativeDuration: Duration(seconds: 10),
          ),
          _UnlockPresetOption(
            id: '1m',
            label: '1 分钟后',
            relativeDuration: Duration(minutes: 1),
          ),
          _UnlockPresetOption(
            id: '10m',
            label: '10 分钟后',
            relativeDuration: Duration(minutes: 10),
          ),
          _UnlockPresetOption(
            id: '1h',
            label: '1 小时后',
            relativeDuration: Duration(hours: 1),
          ),
          _UnlockPresetOption(
            id: '1d',
            label: '明天此时',
            relativeDuration: Duration(days: 1),
          ),
          _UnlockPresetOption(
            id: '7d',
            label: '7 天后',
            relativeDuration: Duration(days: 7),
          ),
          _UnlockPresetOption(
            id: '30d',
            label: '30 天后',
            relativeDuration: Duration(days: 30),
          ),
          _UnlockPresetOption(
            id: '100d',
            label: '100 天后',
            relativeDuration: Duration(days: 100),
          ),
          _UnlockPresetOption(
            id: '6m',
            label: '半年后',
            monthsOffset: 6,
          ),
          _UnlockPresetOption(
            id: '1y',
            label: '一年后',
            yearsOffset: 1,
          ),
        ]
      : const <_UnlockPresetOption>[
          _UnlockPresetOption(
            id: '30d',
            label: '30 天后',
            relativeDuration: Duration(days: 30),
          ),
          _UnlockPresetOption(
            id: '6m',
            label: '半年后',
            monthsOffset: 6,
          ),
          _UnlockPresetOption(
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
  late final AnimationController _sealBloomCtrl;
  late final Listenable _sealAnimation;
  late final List<_PressDustParticle> _pressDust;

  late DateTime _unlockDateTime;
  late final String _voiceTargetKey;
  String? _selectedPresetId = '1y';
  String? _linkedAnniversaryTitle;
  WaxSealStyle _sealStyle = WaxSealStyle.amberHearts;
  final List<String> _selectedPhotoPaths = <String>[];
  VoiceNoteAttachment? _voiceNote;
  bool _exportForPartner = false;
  bool _submitting = false;
  bool _sealedDone = false;
  bool _committed = false;
  Timer? _chargeHapticTimer;
  Timer? _commitDelayTimer;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _voiceTargetKey = 'capsule_draft_${now.microsecondsSinceEpoch}';
    _unlockDateTime = DateTime(
      now.year + 1,
      now.month,
      now.day,
      now.hour,
      now.minute,
    );
    _titleCtrl = TextEditingController();
    _bodyCtrl = TextEditingController();
    _senderCtrl = TextEditingController(
      text: CoupleLabelParser.primarySender(widget.libraryStore.coupleLabel),
    );
    _passphraseCtrl = TextEditingController();
    _sealCtrl = AnimationController(vsync: this, duration: _sealHoldDuration)
      ..addStatusListener(_onSealStatus);
    _sealBloomCtrl = AnimationController(
      vsync: this,
      duration: _sealSettleBloomDuration,
    );
    _sealAnimation = Listenable.merge(<Listenable>[
      _sealCtrl,
      _sealBloomCtrl,
    ]);

    final rng = math.Random(1314520);
    _pressDust = List<_PressDustParticle>.generate(16, (i) {
      final angle = (i / 16) * math.pi * 2 + (rng.nextDouble() - 0.5) * 0.3;
      return _PressDustParticle(
        angle: angle,
        distance: 46.0 + rng.nextDouble() * 34.0,
        radius: 1.6 + rng.nextDouble() * 2.2,
      );
    }, growable: false);
  }

  @override
  void dispose() {
    final voiceService = VoiceNoteService.instance;
    if (voiceService.recordStateNotifier.value.isRecording &&
        voiceService.recordStateNotifier.value.activeTargetKey ==
            _voiceTargetKey) {
      unawaited(voiceService.cancelRecording());
    }
    if (voiceService.playbackStateNotifier.value.activeTargetKey ==
        _voiceTargetKey) {
      unawaited(voiceService.stopPlayback());
    }
    if (!_committed && _voiceNote != null) {
      unawaited(voiceService.deleteVoiceFile(_voiceNote!.voiceFileName));
    }
    _chargeHapticTimer?.cancel();
    _commitDelayTimer?.cancel();
    _sealCtrl.removeStatusListener(_onSealStatus);
    _sealCtrl.dispose();
    _sealBloomCtrl.dispose();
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
      final reduceMotion = mounted && AppMotion.reduceMotionOf(context);
      if (mounted) {
        setState(() {});
      }
      if (reduceMotion) {
        unawaited(_commitCapsule());
      } else {
        // 满 0.8s 绽放暖金光环与 16 枚金尘定格 260ms 后优雅完成提交
        _sealBloomCtrl.forward(from: 0.0);
        _commitDelayTimer?.cancel();
        _commitDelayTimer = Timer(_sealSettleBloomDuration, () {
          if (mounted) {
            unawaited(_commitCapsule());
          }
        });
      }
    }
  }

  Future<void> _commitCapsule() async {
    if (_submitting) return;
    final now = DateTime.now();
    final targetUnlock = _resolveEffectiveUnlockDateTime(now);
    if (!targetUnlock.isAfter(now)) {
      _sealedDone = false;
      _sealCtrl.reset();
      _sealBloomCtrl.reset();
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
      unawaited(VoiceNoteService.instance.stopPlayback());
      final title = _titleCtrl.text.trim();
      final body = _bodyCtrl.text.trim();
      final rawSender = _senderCtrl.text.trim();
      final sender = rawSender.isEmpty
          ? CoupleLabelParser.primarySender(widget.libraryStore.coupleLabel)
          : rawSender;
      final VoiceNoteAttachment? resolvedVoiceNote =
          _voiceNote == null
          ? null
          : (_voiceNote!.authorLabel.trim().isEmpty
                ? _voiceNote!.copyWith(authorLabel: sender)
                : _voiceNote);
      final entry = await widget.ritualsStore.addTimeCapsule(
        title: title,
        body: body,
        unlockAt: targetUnlock,
        sealStyle: _sealStyle,
        senderLabel: sender,
        attachedPhotoPaths: _selectedPhotoPaths,
        linkedAnniversaryTitle: _linkedAnniversaryTitle,
        voiceNote: resolvedVoiceNote,
        createdAt: now,
        libraryStore: widget.libraryStore,
      );
      _committed = true;

      if (_exportForPartner) {
        try {
          final pass = _passphraseCtrl.text.trim();
          final exportRes = await widget.envelopeService.exportTimeCapsule(
            capsulePayloadJson: jsonEncode(entry.toJson()),
            photoPaths: entry.attachedPhotoPaths,
            voiceNote: entry.voiceNote,
            greeting:
                '一封封存至 ${TimeCapsuleEntry.formatDotDateTime(entry.unlockAtMs)} 的时光胶囊信',
            senderLabel: sender,
            themeId: widget.libraryStore.effectiveGalleryTheme().storageValue,
            unlockAtMs: entry.unlockAtMs,
            sealStyle: entry.sealStyle.storageKey,
            passphrase: pass.isEmpty ? null : pass,
            deliveryMode: WaxEnvelopeDeliveryMode.share,
          );
          if (!exportRes.isOk && !exportRes.isCancelled && mounted) {
            GlassToast.show(
              widget.hostContext.mounted ? widget.hostContext : context,
              '已本地封存，可在列表点「寄给 TA」重新分享',
              theme: widget.theme,
              icon: Icons.info_outline_rounded,
            );
          }
        } catch (_) {
          if (mounted) {
            GlassToast.show(
              widget.hostContext.mounted ? widget.hostContext : context,
              '已本地封存，可在列表点「寄给 TA」重新分享',
              theme: widget.theme,
              icon: Icons.info_outline_rounded,
            );
          }
        }
      }

      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(entry);
      }
    } catch (_) {
      _sealedDone = false;
      _sealCtrl.reset();
      _sealBloomCtrl.reset();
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
    final recState = VoiceNoteService.instance.recordStateNotifier.value;
    if (recState.isRecording && recState.activeTargetKey == _voiceTargetKey) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '请先完成或取消伴信留声录制',
        theme: widget.theme,
        icon: Icons.mic_none_rounded,
      );
      return;
    }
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

    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _chargeHapticTimer?.cancel();
    _chargeHapticTimer = Timer.periodic(
      const Duration(milliseconds: 220),
      (_) {
        if (!_sealedDone && _sealCtrl.isAnimating) {
          unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
        }
      },
    );
    _sealCtrl.forward();
  }

  void _onHoldCancel() {
    _chargeHapticTimer?.cancel();
    if (_sealedDone || _submitting) return;
    if (_sealCtrl.value > 0 && _sealCtrl.value < 1.0) {
      _sealCtrl.animateBack(
        0.0,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    }
  }

  /// 弹出一体化阳光桌面极净纯色「日期 + 时:分」精密机械滚轮面板。
  Future<void> _openUnifiedWheelDateTimePicker() async {
    V3HapticsBridge.trigger('light_tap');
    final picked = await showGalleryModalSheet<DateTime>(
      context: context,
      theme: widget.theme,
      showDragHandle: false,
      contentPadding: EdgeInsets.zero,
      maxHeightFactor: 0.88,
      presentation: GallerySheetPresentation.dialog,
      builder: (sheetCtx) => _UnifiedMechanicalDateTimeWheelSheet(
        theme: widget.theme,
        initialDateTime: _unlockDateTime,
      ),
    );
    if (!mounted || picked == null) return;
    if (!picked.isAfter(DateTime.now())) {
      GlassToast.show(
        context,
        '该时刻已经过去啦，请挑选一个未来时刻',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
      return;
    }
    setState(() {
      _unlockDateTime = picked;
      _selectedPresetId = null;
      _linkedAnniversaryTitle = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double screenWidth = screenSize.width;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double topPadding = MediaQuery.paddingOf(context).top;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final double bottomInset = isDesktopModal
        ? 0.0
        : MediaQuery.viewInsetsOf(context).bottom;
    final compact = !isDesktopModal && screenWidth <= 345;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final double upperH = math.max(160.0, screenSize.height * 0.92);
    final double maxH = (screenSize.height - topPadding - bottomInset - 20)
        .clamp(math.min(320.0, upperH), upperH);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final now = DateTime.now();
    final upcomingAnniversaries = widget.libraryStore
        .resolveAnniversariesOn(now)
        .take(4)
        .toList(growable: false);
    final publicPhotos = _publicPhotos();

    // 宿主 GalleryModalSheet（手机端与平板弹窗）已提供顶圆角、边框、受光边与 SafeArea，严禁手机端二次套娃。
    final Widget editorContainer = Container(
      key: const Key('time_capsule_editor_sheet'),
      padding: isDesktopModal
          ? const EdgeInsets.fromLTRB(22, 18, 22, 18)
          : const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (!isDesktopModal) ...<Widget>[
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
            ],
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
                Semantics(
                  button: true,
                  enabled: !_submitting,
                  excludeSemantics: true,
                  label: '关闭时光胶囊编辑器',
                  child: SpringPressable(
                    onTap: _submitting
                        ? null
                        : () {
                            if (ModalRoute.of(context)?.isCurrent != true) {
                              return;
                            }
                            Navigator.of(context).pop();
                          },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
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
                    ),
                  ),
                ),
              ],
            ),
                const SizedBox(height: 12),

                // 中央内容区 + 实体铜印压蜡舞台叠加层（IgnorePointer 绝不遮挡底部手指按压区域）
                Flexible(
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      SingleChildScrollView(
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

                            // 可选伴信留声（1–60s，封存态严格保密，启封展信后可听）
                            Text(
                              '伴信留声（可选 · 启封展信后可听）',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 7),
                            VoiceNoteRecorderPlayerBar(
                              key: const Key('capsule_editor_voice_bar'),
                              theme: theme,
                              targetKey: _voiceTargetKey,
                              note: _voiceNote,
                              compact: compact,
                              authorLabel: _senderCtrl.text.trim(),
                              emptyHint: '录一段留声（最长 60 秒）',
                              onSaved: (saved) {
                                final prev = _voiceNote;
                                setState(() => _voiceNote = saved);
                                if (prev != null &&
                                    prev.voiceFileName != saved.voiceFileName) {
                                  unawaited(
                                    VoiceNoteService.instance.deleteVoiceFile(
                                      prev.voiceFileName,
                                    ),
                                  );
                                }
                              },
                              onDeleted: () {
                                final prev = _voiceNote;
                                setState(() => _voiceNote = null);
                                if (prev != null) {
                                  unawaited(
                                    VoiceNoteService.instance.deleteVoiceFile(
                                      prev.voiceFileName,
                                    ),
                                  );
                                }
                              },
                            ),
                            const SizedBox(height: 12),

                            // 解封时间（正式版 3 枚快捷预设 + 一体成型精装日期时间铭牌）
                            Text(
                              '解封时间',
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.8,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 7),
                            Wrap(
                              spacing: 6,
                              runSpacing: 7,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                for (final preset in _presets)
                                  _buildPresetChip(preset, theme),
                                _buildUnifiedDateTimePill(theme),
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
                                        _linkedAnniversaryTitle =
                                            res.item.title;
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
                                                alpha: theme.isLight
                                                    ? 0.14
                                                    : 0.24,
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

                            // 4 种火漆蜡色纹样选择（精简副标零截断）
                            Text(
                              '挑选火漆蜡色与印章纹样',
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.8,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 8),
                            MediaQuery.withClampedTextScaling(
                              maxScaleFactor: compact ? 1.12 : 1.22,
                              child: StaticMatrixGrid(
                                crossAxisCount: 2,
                                crossAxisSpacing: 8,
                                mainAxisSpacing: 8,
                                childAspectRatio: compact
                                    ? 1.78
                                    : (textScale > 1.2 ? 1.96 : 2.18),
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
                                        horizontal: 8,
                                        vertical: 6,
                                      ),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(14),
                                        color: active
                                            ? style.waxColor.withValues(
                                                alpha: theme.isLight
                                                    ? 0.10
                                                    : 0.22,
                                              )
                                            : theme.cardSurfaceBg,
                                        border: Border.all(
                                          color: active
                                              ? style.waxColor
                                              : theme.cardBorderColor,
                                          width: active
                                              ? 1.1
                                              : theme.cardBorderWidth,
                                        ),
                                      ),
                                      child: Row(
                                        children: <Widget>[
                                          WaxSealMedallionWidget(
                                            style: style,
                                            size: 28,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: <Widget>[
                                                Text(
                                                  style.label,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color:
                                                            theme.textPrimary,
                                                        fontSize: 11.4,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        height: 1.2,
                                                      ),
                                                ),
                                                const SizedBox(height: 1),
                                                Text(
                                                  style.subtitle,
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style:
                                                      ThemeTypography.metaStyle(
                                                        color:
                                                            theme.textSecondary,
                                                        fontSize: 9.8,
                                                        height: 1.2,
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
                                    style: ThemeTypography.monoMetaStyle(
                                      color: theme.accent,
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w600,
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
                                    final selected = _selectedPhotoPaths
                                        .contains(path);
                                    return GestureDetector(
                                      key: ValueKey<String>(
                                        'capsule_attach_photo_${entry.photo.id}',
                                      ),
                                      onTap: () {
                                        V3HapticsBridge.trigger('light_tap');
                                        setState(() {
                                          if (selected) {
                                            _selectedPhotoPaths.remove(path);
                                          } else if (_selectedPhotoPaths
                                                  .length <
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
                                          borderRadius:
                                              BorderRadius.circular(11),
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
                                              image: PhotoImageProviders
                                                  .stillForTier(
                                                path,
                                                tier: PhotoDecodeTier.microGrid,
                                                logicalScreenWidth:
                                                    screenWidth * 0.25,
                                                devicePixelRatio: dpr,
                                                isAnimated:
                                                    entry.photo.isAnimatedImage,
                                              ),
                                              fit: BoxFit.cover,
                                              errorBuilder: (_, _, _) =>
                                                  ColoredBox(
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
                                key: const Key('capsule_editor_sender_input'),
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
                                        onChanged: (v) => setState(
                                          () => _exportForPartner = v,
                                        ),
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

                      // 核心高光：长按期间柔和浮现「实体铜印压蜡舞台」（IgnorePointer 不抢手势、不挡按钮）
                      if (!reduceMotion)
                        AnimatedBuilder(
                          animation: _sealAnimation,
                          builder: (context, _) {
                            final p = _sealCtrl.value;
                            final bloom = _sealBloomCtrl.value;
                            if (p <= 0.01 && bloom <= 0.01 && !_sealedDone) {
                              return const SizedBox.shrink();
                            }
                            return Positioned.fill(
                              child: IgnorePointer(
                                child: _BrassWaxPressStage(
                                  key: const Key('capsule_brass_press_stage'),
                                  theme: theme,
                                  style: _sealStyle,
                                  pressProgress: p,
                                  bloomProgress: bloom,
                                  dust: _pressDust,
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // 长按 0.8 秒蓄力「按下火漆封印」高定实体按钮
                GestureDetector(
                  key: const Key('capsule_editor_hold_seal_btn'),
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (_) => _onHoldDown(),
                  onTapUp: (_) => _onHoldCancel(),
                  onTapCancel: _onHoldCancel,
                  child: AnimatedBuilder(
                    animation: _sealAnimation,
                    builder: (context, _) {
                      final p = _sealCtrl.value.clamp(0.0, 1.0);
                      final scale = reduceMotion
                          ? 1.0
                          : (_sealedDone ? 1.0 : ui.lerpDouble(1.0, 0.97, p)!);
                      final String label;
                      if (_sealedDone || _submitting) {
                        label = '火漆已封印';
                      } else if (p > 0.02) {
                        label = '正在压印火漆… ${(p * 100).round()}%';
                      } else {
                        label = '长按 0.8 秒 · 按下火漆封印';
                      }
                      return Transform.scale(
                        scale: scale,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: Stack(
                            alignment: Alignment.center,
                            children: <Widget>[
                              Container(
                                height: 48,
                                decoration: BoxDecoration(
                                  color: theme.surfaceSecondary,
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: _sealStyle.waxColor.withValues(
                                      alpha: _sealedDone ? 0.85 : 0.50,
                                    ),
                                    width: 0.85,
                                  ),
                                ),
                              ),
                              // 涌动温润蜡液光泽填充 + 柔和热光前沿边
                              Positioned.fill(
                                child: FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: _sealedDone ? 1.0 : p,
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.centerLeft,
                                        end: Alignment.centerRight,
                                        colors: <Color>[
                                          _sealStyle.waxShadow
                                              .withValues(alpha: 0.92),
                                          _sealStyle.waxColor,
                                          _sealStyle.waxHighlight,
                                        ],
                                        stops: const <double>[0.0, 0.78, 1.0],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    WaxSealMedallionWidget(
                                      key: const Key(
                                        'capsule_seal_btn_mini_medallion',
                                      ),
                                      style: _sealStyle,
                                      size: 22,
                                    ),
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: ThemeTypography.bodyStyle(
                                          color: (_sealedDone || p > 0.44)
                                              ? _sealStyle.emblemColor
                                              : theme.textPrimary,
                                          fontSize: 13.6,
                                          fontWeight: FontWeight.w600,
                                        ).copyWith(
                                          fontFeatures:
                                              ThemeTypography.tabularFigures,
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
        );

    if (isDesktopModal) {
      return editorContainer;
    }

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: editorContainer,
      ),
    );
  }

  Widget _buildPresetChip(_UnlockPresetOption preset, AdaptivePhotoTheme theme) {
    final selected =
        _linkedAnniversaryTitle == null && _selectedPresetId == preset.id;
    return GestureDetector(
      key: ValueKey<String>('capsule_preset_${preset.id}'),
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
        padding: const EdgeInsets.symmetric(horizontal: 10.5, vertical: 6.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: selected ? theme.controlActiveBg : theme.surfaceSecondary,
          border: Border.all(
            color: selected ? theme.controlActiveBg : theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Text(
          preset.label,
          style: ThemeTypography.metaStyle(
            color: selected ? theme.controlActiveFg : theme.textPrimary,
            fontSize: 11.4,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          ),
        ),
      ),
    );
  }

  /// 一体成型的高定精装日期时间铭牌胶囊（纯纸面层次 + 0.6px 细线 + 零花哨光效）。
  Widget _buildUnifiedDateTimePill(AdaptivePhotoTheme theme) {
    final isCustomActive =
        _selectedPresetId == null && _linkedAnniversaryTitle == null;
    final dateStr = TimeCapsuleEntry.formatDotDate(
      _unlockDateTime.millisecondsSinceEpoch,
    );
    final timeStr = TimeCapsuleEntry.formatHourMinute(_unlockDateTime);
    return SpringPressable(
      key: const Key('capsule_custom_datetime_pill'),
      onTap: _openUnifiedWheelDateTimePicker,
      borderRadius: 999,
      pressedScale: 0.975,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: isCustomActive
              ? theme.cardSurfaceBg
              : theme.surfaceSecondary.withValues(alpha: 0.72),
          border: Border.all(
            color: isCustomActive
                ? theme.accent.withValues(alpha: 0.55)
                : theme.cardBorderColor,
            width: 0.6,
          ),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.calendar_today_outlined,
                size: 12,
                color: isCustomActive ? theme.accent : theme.textSecondary,
              ),
              const SizedBox(width: 5),
              Text(
                dateStr,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textPrimary,
                  fontSize: 11.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Container(
                width: 0.6,
                height: 11,
                margin: const EdgeInsets.symmetric(horizontal: 7),
                color: theme.dividerColor,
              ),
              Text(
                timeStr,
                style: ThemeTypography.monoMetaStyle(
                  color: isCustomActive ? theme.accent : theme.textPrimary,
                  fontSize: 11.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.keyboard_arrow_down_rounded,
                size: 14,
                color: theme.textSecondary.withValues(alpha: 0.7),
              ),
            ],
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

/// 一体化阳光桌面极净纯色「日期 + 时:分」5 列精密机械滚轮面板（Apple/Muji 腕表刻度质感，零光效）。
class _UnifiedMechanicalDateTimeWheelSheet extends StatefulWidget {
  const _UnifiedMechanicalDateTimeWheelSheet({
    required this.theme,
    required this.initialDateTime,
  });

  final AdaptivePhotoTheme theme;
  final DateTime initialDateTime;

  @override
  State<_UnifiedMechanicalDateTimeWheelSheet> createState() =>
      _UnifiedMechanicalDateTimeWheelSheetState();
}

class _UnifiedMechanicalDateTimeWheelSheetState
    extends State<_UnifiedMechanicalDateTimeWheelSheet> {
  static const int _yearSpan = 26; // 当年起未来 25 年

  late final int _baseYear;
  late int _year;
  late int _month;
  late int _day;
  late int _hour;
  late int _minute;

  late FixedExtentScrollController _yearCtrl;
  late FixedExtentScrollController _monthCtrl;
  late FixedExtentScrollController _dayCtrl;
  late FixedExtentScrollController _hourCtrl;
  late FixedExtentScrollController _minuteCtrl;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _baseYear = now.year;
    final init = widget.initialDateTime.isBefore(now)
        ? now.add(const Duration(minutes: 10))
        : widget.initialDateTime;
    _year = init.year.clamp(_baseYear, _baseYear + _yearSpan - 1);
    _month = init.month.clamp(1, 12);
    _day = init.day.clamp(1, _daysInMonth(_year, _month));
    _hour = init.hour.clamp(0, 23);
    _minute = init.minute.clamp(0, 59);

    _yearCtrl = FixedExtentScrollController(initialItem: _year - _baseYear);
    _monthCtrl = FixedExtentScrollController(initialItem: _month - 1);
    _dayCtrl = FixedExtentScrollController(initialItem: _day - 1);
    _hourCtrl = FixedExtentScrollController(initialItem: _hour);
    _minuteCtrl = FixedExtentScrollController(initialItem: _minute);
  }

  @override
  void dispose() {
    _yearCtrl.dispose();
    _monthCtrl.dispose();
    _dayCtrl.dispose();
    _hourCtrl.dispose();
    _minuteCtrl.dispose();
    super.dispose();
  }

  static int _daysInMonth(int year, int month) => DateTime(year, month + 1, 0).day;

  void _clampDayIfNeeded() {
    final maxDay = _daysInMonth(_year, _month);
    if (_day > maxDay) {
      _day = maxDay;
      if (_dayCtrl.hasClients) {
        _dayCtrl.jumpToItem(_day - 1);
      }
    }
  }

  DateTime get _currentSelection => DateTime(_year, _month, _day, _hour, _minute);

  void _confirm() {
    final candidate = _currentSelection;
    if (!candidate.isAfter(DateTime.now())) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '请选择一个未来的解封时刻',
        theme: widget.theme,
        icon: Icons.schedule_rounded,
      );
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).pop(candidate);
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final compact = !isDesktopModal && MediaQuery.sizeOf(context).width <= 345;
    final daysCount = _daysInMonth(_year, _month);
    final preview =
        '${_year.toString().padLeft(4, '0')}.${_month.toString().padLeft(2, '0')}.${_day.toString().padLeft(2, '0')} · '
        '${_hour.toString().padLeft(2, '0')}:${_minute.toString().padLeft(2, '0')}';

    // 宿主 GalleryModalSheet 已提供外框、圆角、描边与 SafeArea，严禁手机端二次套娃。
    final Widget wheelContainer = Container(
      key: const Key('capsule_wheel_datetime_sheet'),
      padding: isDesktopModal
          ? const EdgeInsets.fromLTRB(20, 16, 20, 20)
          : const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (!isDesktopModal) ...<Widget>[
              Center(
                child: Container(
                  width: 34,
                  height: 3.2,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    color: theme.textSecondary.withValues(alpha: 0.28),
                  ),
                ),
              ),
              const SizedBox(height: 10),
            ],
            Row(
              children: <Widget>[
                TextButton(
                  onPressed: () {
                    if (ModalRoute.of(context)?.isCurrent != true) return;
                    Navigator.of(context).pop();
                  },
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(
                    '取消',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        '选择解封时间',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        preview,
                        key: const Key('capsule_wheel_preview_label'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.monoMetaStyle(
                          color: theme.accent,
                          fontSize: 11.4,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: const Key('capsule_wheel_confirm_btn'),
                  onPressed: _confirm,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(44, 44),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(
                    '确定',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 13.2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
                const SizedBox(height: 8),

                // 列头单位标
                Row(
                  children: <Widget>[
                    _buildColHeader('年', flex: 26, theme: theme),
                    _buildColHeader('月', flex: 18, theme: theme),
                    _buildColHeader('日', flex: 18, theme: theme),
                    const SizedBox(width: 8),
                    _buildColHeader('时', flex: 18, theme: theme),
                    _buildColHeader('分', flex: 18, theme: theme),
                  ],
                ),
                const SizedBox(height: 4),

                // 5 列腕表精密机械刻度滚轮（纯哑光中轴选中槽 + 上下 0.6px 细线 + 自然柔淡渐隐）
                SizedBox(
                  height: 184,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      // 中轴哑光选中槽（上下 0.6px 细线，严禁花里胡哨光效）
                      Container(
                        height: 38,
                        decoration: BoxDecoration(
                          color: theme.surfaceSecondary.withValues(alpha: 0.65),
                          border: Border.symmetric(
                            horizontal: BorderSide(
                              color: theme.cardBorderColor,
                              width: 0.6,
                            ),
                          ),
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      ShaderMask(
                        shaderCallback: (rect) => const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: <Color>[
                            Color(0x00000000),
                            Color(0xFF000000),
                            Color(0xFF000000),
                            Color(0x00000000),
                          ],
                          stops: <double>[0.0, 0.24, 0.76, 1.0],
                        ).createShader(rect),
                        blendMode: BlendMode.dstIn,
                        child: Row(
                          children: <Widget>[
                            Expanded(
                              flex: 26,
                              child: _buildWheelColumn(
                                key: const Key('capsule_wheel_year'),
                                controller: _yearCtrl,
                                count: _yearSpan,
                                selectedIndex: _year - _baseYear,
                                compact: compact,
                                labelBuilder: (i) => '${_baseYear + i}',
                                onChanged: (i) {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _year = _baseYear + i;
                                    _clampDayIfNeeded();
                                  });
                                },
                              ),
                            ),
                            Expanded(
                              flex: 18,
                              child: _buildWheelColumn(
                                key: const Key('capsule_wheel_month'),
                                controller: _monthCtrl,
                                count: 12,
                                selectedIndex: _month - 1,
                                compact: compact,
                                labelBuilder: (i) =>
                                    (i + 1).toString().padLeft(2, '0'),
                                onChanged: (i) {
                                  HapticFeedback.selectionClick();
                                  setState(() {
                                    _month = i + 1;
                                    _clampDayIfNeeded();
                                  });
                                },
                              ),
                            ),
                            Expanded(
                              flex: 18,
                              child: _buildWheelColumn(
                                key: const Key('capsule_wheel_day'),
                                controller: _dayCtrl,
                                count: daysCount,
                                selectedIndex: _day - 1,
                                compact: compact,
                                labelBuilder: (i) =>
                                    (i + 1).toString().padLeft(2, '0'),
                                onChanged: (i) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _day = i + 1);
                                },
                              ),
                            ),
                            Container(
                              width: 0.6,
                              height: 92,
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              color: theme.dividerColor,
                            ),
                            Expanded(
                              flex: 18,
                              child: _buildWheelColumn(
                                key: const Key('capsule_wheel_hour'),
                                controller: _hourCtrl,
                                count: 24,
                                selectedIndex: _hour,
                                compact: compact,
                                labelBuilder: (i) =>
                                    i.toString().padLeft(2, '0'),
                                onChanged: (i) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _hour = i);
                                },
                              ),
                            ),
                            Expanded(
                              flex: 18,
                              child: _buildWheelColumn(
                                key: const Key('capsule_wheel_minute'),
                                controller: _minuteCtrl,
                                count: 60,
                                selectedIndex: _minute,
                                compact: compact,
                                labelBuilder: (i) =>
                                    i.toString().padLeft(2, '0'),
                                onChanged: (i) {
                                  HapticFeedback.selectionClick();
                                  setState(() => _minute = i);
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );

    return wheelContainer;
  }

  Widget _buildColHeader(
    String text, {
    required int flex,
    required AdaptivePhotoTheme theme,
  }) {
    return Expanded(
      flex: flex,
      child: Text(
        text,
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ThemeTypography.metaStyle(
          color: theme.textSecondary.withValues(alpha: 0.72),
          fontSize: 10.6,
        ),
      ),
    );
  }

  Widget _buildWheelColumn({
    required Key key,
    required FixedExtentScrollController controller,
    required int count,
    required int selectedIndex,
    required bool compact,
    required String Function(int) labelBuilder,
    required ValueChanged<int> onChanged,
  }) {
    final theme = widget.theme;
    return ListWheelScrollView.useDelegate(
      key: key,
      controller: controller,
      itemExtent: 36,
      diameterRatio: 1.45,
      perspective: 0.0028,
      physics: const FixedExtentScrollPhysics(),
      onSelectedItemChanged: onChanged,
      childDelegate: ListWheelChildBuilderDelegate(
        childCount: count,
        builder: (context, index) {
          final isSelected = index == selectedIndex;
          return Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                labelBuilder(index),
                maxLines: 1,
                style: ThemeTypography.numeralStyle(
                  color: isSelected
                      ? theme.textPrimary
                      : theme.textSecondary.withValues(alpha: 0.65),
                  fontSize: compact
                      ? (isSelected ? 14.5 : 12.2)
                      : (isSelected ? 16.5 : 13.5),
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _PressDustParticle {
  const _PressDustParticle({
    required this.angle,
    required this.distance,
    required this.radius,
  });

  final double angle;
  final double distance;
  final double radius;
}

/// 长按 0.8 秒期间柔和浮现的「实体铜印压蜡舞台」：
/// - 0.00 -> 0.55：热蜡粘稠流淌摊开 + 黄铜印章头由高处缩放下压（1.42 -> 1.02），软影收紧为实影；
/// - 0.55 -> 0.88：吃力压实微停（1.02 -> 0.95）+ 厚唇高光蜡沿涌出 + 浮雕纹样由虚渐实；
/// - 0.88 -> 1.00 & bloom 0..1：黄铜印头抬起淡出 + 落印暖金光晕环与 16 枚金尘粒子绽放定格成型立体火漆！
class _BrassWaxPressStage extends StatelessWidget {
  const _BrassWaxPressStage({
    super.key,
    required this.theme,
    required this.style,
    required this.pressProgress,
    required this.bloomProgress,
    required this.dust,
  });

  final AdaptivePhotoTheme theme;
  final WaxSealStyle style;
  final double pressProgress;
  final double bloomProgress;
  final List<_PressDustParticle> dust;

  @override
  Widget build(BuildContext context) {
    final p = pressProgress.clamp(0.0, 1.0);
    final stageOpacity = (p / 0.14).clamp(0.0, 1.0);

    // 阶段 1 (0.00..0.55)：滴蜡摊开 + 铜印下压 (1.42 -> 1.02)
    final spreadT = Curves.easeOutCubic.transform((p / 0.55).clamp(0.0, 1.0));
    // 阶段 2 (0.55..0.88)：吃力压实 (1.02 -> 0.95) + 浮雕显形
    final embossT = Curves.easeInOut.transform(
      ((p - 0.55) / 0.33).clamp(0.0, 1.0),
    );
    // 阶段 3 (0.88..1.00 + bloom)：印章抬起淡出，成型火漆绽放金环
    final liftT = Curves.easeOutCubic.transform(
      (((p - 0.88) / 0.12).clamp(0.0, 1.0) * 0.55 + bloomProgress * 0.45)
          .clamp(0.0, 1.0),
    );

    final double stampScale;
    final double stampOffsetY;
    final double stampOpacity;
    if (p < 0.55) {
      stampScale = ui.lerpDouble(1.42, 1.02, spreadT)!;
      stampOffsetY = ui.lerpDouble(-44.0, -4.0, spreadT)!;
      stampOpacity = (spreadT * 1.4).clamp(0.0, 1.0);
    } else if (p < 0.88) {
      stampScale = ui.lerpDouble(1.02, 0.95, embossT)!;
      stampOffsetY = ui.lerpDouble(-4.0, 1.0, embossT)!;
      stampOpacity = 1.0;
    } else {
      stampScale = ui.lerpDouble(0.95, 1.32, liftT)!;
      stampOffsetY = ui.lerpDouble(1.0, -46.0, liftT)!;
      stampOpacity = (1.0 - liftT).clamp(0.0, 1.0);
    }

    final shadowBlur = ui.lerpDouble(18.0, 3.0, spreadT)!;
    final shadowAlpha = ui.lerpDouble(0.14, 0.34, spreadT)! * (1.0 - liftT);
    final medallionOpacity =
        (embossT * 0.82 + liftT * 0.18).clamp(0.0, 1.0);

    return FadeTransition(
      opacity: AlwaysStoppedAnimation<double>(stageOpacity),
      child: Center(
        child: Container(
          width: 192,
          height: 192,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: theme.paperFrameBg.withValues(
              alpha: theme.isLight ? 0.92 : 0.90,
            ),
            border: Border.all(
              color: style.waxHighlight.withValues(alpha: 0.38),
              width: 0.7,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: Colors.black.withValues(alpha: theme.isLight ? 0.10 : 0.36),
                blurRadius: 26,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              // 1) 粘稠流淌展开的热蜡液底盘
              CustomPaint(
                size: const Size(156, 156),
                painter: _MoltenWaxPoolPainter(
                  style: style,
                  spreadT: spreadT,
                  rimGlowT: embossT,
                ),
              ),

              // 2) 由虚渐实显形的真实立体火漆浮雕印章
              if (medallionOpacity > 0.02)
                FadeTransition(
                  opacity: AlwaysStoppedAnimation<double>(medallionOpacity),
                  child: Transform.scale(
                    scale: 0.94 + 0.06 * liftT,
                    child: WaxSealMedallionWidget(
                      style: style,
                      size: 86,
                      shimmerPhase: bloomProgress > 0.01 ? bloomProgress : -1.0,
                    ),
                  ),
                ),

              // 3) 铜印底部软影（大而虚 -> 贴面实影）
              if (shadowAlpha > 0.01)
                Container(
                  width: ui.lerpDouble(96.0, 74.0, spreadT),
                  height: ui.lerpDouble(96.0, 74.0, spreadT),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: Colors.black.withValues(alpha: shadowAlpha),
                        blurRadius: shadowBlur,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                ),

              // 4) 精致黄铜金属印章头剪影（下压 -> 压实微停 -> 抬起淡出）
              if (stampOpacity > 0.01)
                Transform.translate(
                  offset: Offset(0, stampOffsetY),
                  child: Transform.scale(
                    scale: stampScale,
                    child: FadeTransition(
                      opacity: AlwaysStoppedAnimation<double>(stampOpacity),
                      child: const CustomPaint(
                        size: Size(92, 92),
                        painter: _BrassStampHeadPainter(),
                      ),
                    ),
                  ),
                ),

              // 5) 满 0.8s 咔哒落印：暖金光晕冲击环 + 16 枚闪烁金尘粒子
              if (bloomProgress > 0.01)
                CustomPaint(
                  size: const Size(184, 184),
                  painter: _PressBloomRingPainter(
                    progress: bloomProgress,
                    style: style,
                    dust: dust,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MoltenWaxPoolPainter extends CustomPainter {
  const _MoltenWaxPoolPainter({
    required this.style,
    required this.spreadT,
    required this.rimGlowT,
  });

  final WaxSealStyle style;
  final double spreadT;
  final double rimGlowT;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final baseR = ui.lerpDouble(14.0, 39.0, spreadT)! + rimGlowT * 3.0;
    const n = 20;
    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      final theta = (i / n) * math.pi * 2;
      final wave = 1.0 +
          (0.05 * spreadT) * math.sin(theta * 3 + 0.5) +
          (0.035 * spreadT) * math.cos(theta * 5 - 0.7);
      final r = baseR * wave;
      pts.add(
        Offset(center.dx + math.cos(theta) * r, center.dy + math.sin(theta) * r),
      );
    }
    final path = Path();
    final startMid = Offset(
      (pts.last.dx + pts.first.dx) / 2,
      (pts.last.dy + pts.first.dy) / 2,
    );
    path.moveTo(startMid.dx, startMid.dy);
    for (var i = 0; i < n; i++) {
      final cur = pts[i];
      final next = pts[(i + 1) % n];
      path.quadraticBezierTo(
        cur.dx,
        cur.dy,
        (cur.dx + next.dx) / 2,
        (cur.dy + next.dy) / 2,
      );
    }
    path.close();

    canvas.drawPath(
      path,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.32, -0.32),
          radius: 1.0,
          colors: <Color>[
            style.waxHighlight,
            style.waxColor,
            style.waxShadow,
          ],
          stops: const <double>[0.0, 0.62, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: baseR * 1.15)),
    );
    if (rimGlowT > 0.02) {
      canvas.drawPath(
        path,
        Paint()
          ..color = style.emblemColor.withValues(alpha: 0.48 * rimGlowT)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.0,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _MoltenWaxPoolPainter oldDelegate) {
    return oldDelegate.spreadT != spreadT ||
        oldDelegate.rimGlowT != rimGlowT ||
        oldDelegate.style != style;
  }
}

/// 精致黄铜金属印章头（拉丝金属同心环 + 顶部手柄立柱投影）。
class _BrassStampHeadPainter extends CustomPainter {
  const _BrassStampHeadPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final r = size.shortestSide * 0.42;

    // 铜印外盘（拉丝黄铜金属光泽）
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color(0xFFF3DCA4),
            Color(0xFFC59648),
            Color(0xFF7C5620),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: r)),
    );
    // 金属车削斜角亮环
    canvas.drawCircle(
      center,
      r * 0.84,
      Paint()
        ..color = const Color(0x99FFF3D1)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );
    // 中央胡桃木/黄铜立柱手柄俯视投影
    canvas.drawCircle(
      center + const Offset(2, 3),
      r * 0.44,
      Paint()
        ..color = const Color(0x452A1B0B)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawCircle(
      center,
      r * 0.42,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(-0.35, -0.35),
          colors: <Color>[
            Color(0xFF8C5B38),
            Color(0xFF4F2E19),
            Color(0xFF2E180B),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: r * 0.44)),
    );
    canvas.drawCircle(
      center,
      r * 0.16,
      Paint()
        ..shader = const RadialGradient(
          colors: <Color>[Color(0xFFF7E4B6), Color(0xFFB5863C)],
        ).createShader(Rect.fromCircle(center: center, radius: r * 0.16)),
    );
  }

  @override
  bool shouldRepaint(covariant _BrassStampHeadPainter oldDelegate) => false;
}

class _PressBloomRingPainter extends CustomPainter {
  const _PressBloomRingPainter({
    required this.progress,
    required this.style,
    required this.dust,
  });

  final double progress;
  final WaxSealStyle style;
  final List<_PressDustParticle> dust;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final t = Curves.easeOutCubic.transform(progress.clamp(0.0, 1.0));
    final fade = (1.0 - t).clamp(0.0, 1.0);
    if (fade <= 0.01) return;

    canvas.drawCircle(
      center,
      40.0 + t * 44.0,
      Paint()
        ..color = style.waxHighlight.withValues(alpha: 0.72 * fade)
        ..style = PaintingStyle.stroke
        ..strokeWidth = (2.4 * fade).clamp(0.5, 2.4),
    );
    for (final d in dust) {
      final pos = center +
          Offset(
            math.cos(d.angle) * d.distance * (0.55 + 0.45 * t),
            math.sin(d.angle) * d.distance * (0.55 + 0.45 * t),
          );
      canvas.drawCircle(
        pos,
        d.radius * (1.0 - 0.3 * t),
        Paint()..color = style.emblemColor.withValues(alpha: fade * 0.95),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PressBloomRingPainter oldDelegate) {
    return oldDelegate.progress != progress;
  }
}
