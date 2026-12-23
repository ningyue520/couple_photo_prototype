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
import '../pages/time_capsules_page.dart'
    show CoupleCapsuleDeliveryStatus, deliverTimeCapsuleToCoupleSpace;
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../services/sync/couple_space_store.dart';
import '../services/voice_note_service.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import 'app_responsive_stage.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'lazy_layout_helpers.dart';
import 'pure_switch.dart';
import 'spring_pressable.dart';
import 'voice_note_bar.dart';
import 'wax_delivery_glow_dialog.dart';
import 'wax_envelope_reveal_dialog.dart';

/// 月末日期安全进位钳制：如 8/31 + 6 月 -> 次年 2/28（闰年 2/29），闰年 2/29 + 1 年 -> 2/28，
/// 杜绝 `DateTime(y, m + 6, 31)` 静默溢出到 3 月初。
DateTime addMonthsClamped(DateTime base, int monthsToAdd) {
  final int totalMonths = (base.year * 12 + (base.month - 1)) + monthsToAdd;
  final int targetYear = totalMonths ~/ 12;
  final int targetMonth = (totalMonths % 12) + 1;
  final int maxDay = DateTime(targetYear, targetMonth + 1, 0).day;
  final int clampedDay = math.min(base.day, maxDay);
  return DateTime(
    targetYear,
    targetMonth,
    clampedDay,
    base.hour,
    base.minute,
    base.second,
    base.millisecond,
    base.microsecond,
  );
}

/// 弹出「写一封火漆时光胶囊信」阳光桌面纯色面板（V11.7 全链路加固）：
/// - 首屏聚焦「正文 + 启封时间」两大核心，标题 / 附照片 / 留声 / 火漆样式收进底部轻图标按需展开；
/// - 附照片支持浏览图库全部公开照片（解除 24 张硬限，严格隔离回收站与暗室）；
/// - 轻点「封存时光信」播放 0.8s 压蜡丝滑动效并进入「确认封蜡投递」前置核对卡，支持「再检查一下」返回修改；
/// - 已配对双人在确认卡内原子完成本地封存与加密投递，离线态同时保留火漆包导出选项。
Future<TimeCapsuleEntry?> showTimeCapsuleEditorSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  WaxEnvelopeService? envelopeService,
  CoupleSpaceStore? coupleSpaceStore,
  bool isPaired = false,
  String? partnerName,
  bool confirmBeforeSeal = true,
  ValueChanged<CoupleCapsuleDeliveryStatus>? onCoupleDeliveryStatus,
}) {
  V3HapticsBridge.trigger('light_tap');
  final ValueNotifier<bool> dismissibleNotifier = ValueNotifier<bool>(true);
  return showGalleryModalSheet<TimeCapsuleEntry>(
    context: context,
    theme: theme,
    showDragHandle: false,
    showFloatingClose: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    dismissibleListenable: dismissibleNotifier,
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
      coupleSpaceStore: coupleSpaceStore,
      isPaired: isPaired || (coupleSpaceStore?.isPaired == true),
      partnerName: partnerName ?? coupleSpaceStore?.space.partner?.displayName,
      confirmBeforeSeal: confirmBeforeSeal,
      dismissibleNotifier: dismissibleNotifier,
      onCoupleDeliveryStatus: onCoupleDeliveryStatus,
    ),
  ).whenComplete(dismissibleNotifier.dispose);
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
      final target = addMonthsClamped(now, monthsOffset!);
      return DateTime(
        target.year,
        target.month,
        target.day,
        now.hour,
        now.minute,
      );
    }
    if (yearsOffset != null) {
      final target = addMonthsClamped(now, yearsOffset! * 12);
      return DateTime(
        target.year,
        target.month,
        target.day,
        now.hour,
        now.minute,
      );
    }
    return now.add(const Duration(days: 30));
  }
}

enum _CapsuleExtraPanel { title, photos, voice, seal, share }

class _TimeCapsuleEditorSheetBody extends StatefulWidget {
  const _TimeCapsuleEditorSheetBody({
    required this.hostContext,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    required this.envelopeService,
    required this.isPaired,
    this.coupleSpaceStore,
    this.partnerName,
    this.confirmBeforeSeal = true,
    this.dismissibleNotifier,
    this.onCoupleDeliveryStatus,
  });

  final BuildContext hostContext;
  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final WaxEnvelopeService envelopeService;
  final CoupleSpaceStore? coupleSpaceStore;
  final bool isPaired;
  final String? partnerName;
  final bool confirmBeforeSeal;
  final ValueNotifier<bool>? dismissibleNotifier;
  final ValueChanged<CoupleCapsuleDeliveryStatus>? onCoupleDeliveryStatus;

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
  _CapsuleExtraPanel? _activePanel;
  bool _voicePanelEverOpened = false;
  bool _hasTitleText = false;
  bool _exportForPartner = false;
  bool _obscurePassphrase = true;
  bool _autoSealing = false;
  bool _submitting = false;
  bool _sealedDone = false;
  bool _committed = false;
  Timer? _chargeHapticTimer;
  Timer? _commitDelayTimer;

  AdaptivePhotoTheme get _activeTheme =>
      GalleryModalSheetScope.themeOf(context) ?? widget.theme;

  bool get _isPairedOffline =>
      widget.isPaired &&
      widget.coupleSpaceStore != null &&
      !widget.coupleSpaceStore!.hasLiveConnectedPeer;

  /// 单人模式以及「已配对但伴侣当前离线」时，均保留火漆包导出选项。
  bool get _showOfflineShareOption => !widget.isPaired || _isPairedOffline;

  bool get _isRecordingForThisEditor {
    final rec = VoiceNoteService.instance.recordStateNotifier.value;
    return rec.isRecording && rec.activeTargetKey == _voiceTargetKey;
  }

  bool get _isSheetLocked =>
      _submitting ||
      _sealedDone ||
      _autoSealing ||
      _sealCtrl.isAnimating ||
      _sealCtrl.value > 0.0 ||
      _isRecordingForThisEditor;

  void _syncDismissible() {
    final notifier = widget.dismissibleNotifier;
    if (notifier == null) return;
    final canDismiss = !_isSheetLocked;
    if (notifier.value != canDismiss) {
      notifier.value = canDismiss;
    }
  }

  void _onTitleChanged() {
    final nextHasTitle = _titleCtrl.text.trim().isNotEmpty;
    if (nextHasTitle != _hasTitleText && mounted) {
      setState(() => _hasTitleText = nextHasTitle);
    }
  }

  void _onRecordStateChanged() {
    _syncDismissible();
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _voiceTargetKey = 'capsule_draft_${now.microsecondsSinceEpoch}';
    final oneYearLater = addMonthsClamped(now, 12);
    _unlockDateTime = DateTime(
      oneYearLater.year,
      oneYearLater.month,
      oneYearLater.day,
      now.hour,
      now.minute,
    );
    _titleCtrl = TextEditingController()..addListener(_onTitleChanged);
    _bodyCtrl = TextEditingController();
    _senderCtrl = TextEditingController(
      text: CoupleLabelParser.primarySender(widget.libraryStore.coupleLabel),
    );
    _passphraseCtrl = TextEditingController();
    _sealCtrl = AnimationController(vsync: this, duration: _sealHoldDuration)
      ..addListener(_syncDismissible)
      ..addStatusListener(_onSealStatus);
    _sealBloomCtrl = AnimationController(
      vsync: this,
      duration: _sealSettleBloomDuration,
    );
    _sealAnimation = Listenable.merge(<Listenable>[
      _sealCtrl,
      _sealBloomCtrl,
    ]);
    VoiceNoteService.instance.recordStateNotifier.addListener(
      _onRecordStateChanged,
    );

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
    VoiceNoteService.instance.recordStateNotifier.removeListener(
      _onRecordStateChanged,
    );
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
    _sealCtrl.removeListener(_syncDismissible);
    _sealCtrl.removeStatusListener(_onSealStatus);
    _sealCtrl.dispose();
    _sealBloomCtrl.dispose();
    _titleCtrl.removeListener(_onTitleChanged);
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
        .toList(growable: false);
  }

  String _deriveAutoTitle(String rawBody) {
    final cleanAnniv = _linkedAnniversaryTitle?.trim() ?? '';
    if (cleanAnniv.isNotEmpty) {
      return '致「$cleanAnniv」的时光信';
    }
    final firstLine = rawBody
        .split(RegExp(r'[\r\n]+'))
        .map((s) => s.trim())
        .firstWhere((s) => s.isNotEmpty, orElse: () => '');
    if (firstLine.isNotEmpty) {
      final chars = firstLine.characters;
      if (chars.length <= 16) return firstLine;
      return '${chars.take(15)}…';
    }
    return '致未来的一封时光信';
  }

  Future<void> _openFullPhotoPicker(AdaptivePhotoTheme theme) async {
    final allPublic = _publicPhotos();
    if (allPublic.isEmpty) {
      GlassToast.show(
        context,
        '公开相册还没有照片，先去首页导入几张吧',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    final picked = await showGalleryModalSheet<List<String>>(
      context: context,
      theme: theme,
      sheetKey: const Key('capsule_full_photo_picker_sheet'),
      maxHeightFactor: 0.86,
      contentPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      builder: (_) => _CapsulePublicPhotoPickerSheet(
        theme: theme,
        libraryStore: widget.libraryStore,
        allPublicPhotos: allPublic,
        initialSelectedPaths: _selectedPhotoPaths,
        maxCount: _maxAttachedPhotos,
      ),
    );
    if (!mounted || picked == null) return;
    setState(() {
      _selectedPhotoPaths
        ..clear()
        ..addAll(picked.take(_maxAttachedPhotos));
    });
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

  List<WaxDeliveryDetailRow> _buildCapsuleDeliveryDetails({
    required int photoCount,
    required bool hasVoiceNote,
    required bool exportedWithPassphrase,
  }) {
    final String partnerDisplay =
        (widget.partnerName != null && widget.partnerName!.trim().isNotEmpty)
        ? widget.partnerName!.trim()
        : CoupleLabelParser.parse(widget.libraryStore.coupleLabel).partnerName;
    final List<String> contentParts = <String>['1 封长信'];
    if (photoCount > 0) {
      contentParts.add('$photoCount 张合影');
    }
    if (hasVoiceNote) {
      contentParts.add('1 段留声');
    }
    final String encryption = widget.isPaired
        ? '双人端到端私密加密'
        : (exportedWithPassphrase ? '封缄口令私密加密' : '本地私密火漆封存');
    return <WaxDeliveryDetailRow>[
      WaxDeliveryDetailRow(
        label: '收件人',
        value: widget.isPaired ? '$partnerDisplay · 双人空间' : '时光胶囊珍藏馆',
      ),
      WaxDeliveryDetailRow(
        label: '胶囊内容',
        value: contentParts.join(' · '),
      ),
      WaxDeliveryDetailRow(
        label: '保护方式',
        value: encryption,
      ),
      WaxDeliveryDetailRow(
        label: '启封前状态',
        value: widget.isPaired ? '双方不可提前窥看' : '到期前不可提前窥看',
      ),
    ];
  }

  List<String> _resolvePackableSelectedPhotos() {
    final resolved = <String>[];
    for (final raw in _selectedPhotoPaths) {
      final trimmed = raw.trim();
      if (!_isPublicSafePath(trimmed)) continue;
      final blobKey = PhotoImageProviders.extractSyncBlobKey(trimmed);
      if (blobKey != null) {
        final cached = PhotoImageProviders.cachedSyncBlobPath(
          blobKey,
          preferOriginal: true,
        );
        resolved.add(
          (cached != null && cached.trim().isNotEmpty) ? cached.trim() : trimmed,
        );
      } else {
        resolved.add(trimmed);
      }
    }
    return List<String>.unmodifiable(resolved);
  }

  Future<void> _commitCapsule() async {
    if (_submitting) return;
    final now = DateTime.now();
    final targetUnlock = _resolveEffectiveUnlockDateTime(now);
    if (!targetUnlock.isAfter(now)) {
      _sealedDone = false;
      _autoSealing = false;
      _sealCtrl.reset();
      _sealBloomCtrl.reset();
      _syncDismissible();
      if (mounted) {
        GlassToast.show(
          context,
          '请选择一个未来的解封时刻',
          theme: _activeTheme,
          icon: Icons.schedule_rounded,
        );
      }
      return;
    }

    setState(() => _submitting = true);
    _syncDismissible();
    try {
      unawaited(VoiceNoteService.instance.stopPlayback());
      final AdaptivePhotoTheme activeTheme = _activeTheme;
      final rawTitle = _titleCtrl.text.trim();
      final body = _bodyCtrl.text.trim();
      final title = rawTitle.isNotEmpty ? rawTitle : _deriveAutoTitle(body);
      final rawSender = _senderCtrl.text.trim();
      final sender = rawSender.isEmpty
          ? CoupleLabelParser.primarySender(widget.libraryStore.coupleLabel)
          : rawSender;
      final VoiceNoteAttachment? resolvedVoiceNote = _voiceNote == null
          ? null
          : (_voiceNote!.authorLabel.trim().isEmpty
                ? _voiceNote!.copyWith(authorLabel: sender)
                : _voiceNote);
      final String pass = _passphraseCtrl.text.trim();
      final bool wantOfflineExport =
          _showOfflineShareOption && _exportForPartner;
      final bool exportedWithPassphrase = wantOfflineExport && pass.isNotEmpty;
      final List<WaxDeliveryDetailRow> deliveryDetails =
          _buildCapsuleDeliveryDetails(
            photoCount: _selectedPhotoPaths.length,
            hasVoiceNote: resolvedVoiceNote != null,
            exportedWithPassphrase: exportedWithPassphrase,
          );
      final String subtitle = widget.isPaired
          ? (_isPairedOffline
                ? '伴侣暂未连线，封存后连线即自动加密送达'
                : '加密封存后将送达伴侣的同框信箱')
          : '火漆封存后将安放于时光胶囊珍藏馆';
      final String deliveredHint = widget.isPaired
          ? (_isPairedOffline ? '已安全封存，连线后自动送达' : '已安全封存送达')
          : '已安全封存珍藏';
      final String heroDate = TimeCapsuleEntry.formatDotDate(
        targetUnlock.millisecondsSinceEpoch,
      );
      final String heroTime = TimeCapsuleEntry.formatHourMinute(targetUnlock);

      TimeCapsuleEntry? createdEntry;
      CoupleCapsuleDeliveryStatus? deliveryStatus;
      var localWriteFailed = false;

      Future<bool> persistAndDeliver() async {
        try {
          createdEntry ??= await widget.ritualsStore.addTimeCapsule(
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
        } on CapsulePersistenceException {
          localWriteFailed = true;
          rethrow;
        }
        _committed = true;
        final entry = createdEntry!;

        if (widget.coupleSpaceStore != null &&
            widget.coupleSpaceStore!.isPaired) {
          deliveryStatus = await deliverTimeCapsuleToCoupleSpace(
            capsule: entry,
            coupleSpaceStore: widget.coupleSpaceStore,
            libraryStore: widget.libraryStore,
          );
          widget.onCoupleDeliveryStatus?.call(deliveryStatus!);
        } else {
          deliveryStatus = CoupleCapsuleDeliveryStatus.localOnly;
          widget.onCoupleDeliveryStatus?.call(deliveryStatus!);
        }

        if (wantOfflineExport) {
          try {
            final packablePhotos = _resolvePackableSelectedPhotos();
            final exportEntry = packablePhotos.isEmpty
                ? entry
                : entry.copyWith(attachedPhotoPaths: packablePhotos);
            final exportRes = await widget.envelopeService.exportTimeCapsule(
              capsulePayloadJson: jsonEncode(exportEntry.toJson()),
              photoPaths: packablePhotos,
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
                widget.isPaired
                    ? '已本地封存，可在列表点「寄给 TA」重新分享'
                    : '已本地封存，可在列表点「导出火漆信」重新分享',
                theme: activeTheme,
                icon: Icons.info_outline_rounded,
              );
            }
          } catch (_) {
            if (mounted) {
              GlassToast.show(
                widget.hostContext.mounted ? widget.hostContext : context,
                widget.isPaired
                    ? '已本地封存，可在列表点「寄给 TA」重新分享'
                    : '已本地封存，可在列表点「导出火漆信」重新分享',
                theme: activeTheme,
                icon: Icons.info_outline_rounded,
              );
            }
          }
        }

        // 若双人远端加密投递失败，不显示假绿勾，返回 false 交由宿主给出明确提示。
        return deliveryStatus != CoupleCapsuleDeliveryStatus.failed;
      }

      if (widget.confirmBeforeSeal) {
        final bool confirmed = await showWaxDeliveryGlowDialog(
          context,
          theme: activeTheme,
          title: '确认封蜡投递',
          subtitle: subtitle,
          heroLabel: '时光胶囊启封日',
          heroValue: heroDate,
          heroSubValue: heroTime,
          sealStyle: _sealStyle,
          details: deliveryDetails,
          deliveredHint: deliveredHint,
          deliveryDuration: const Duration(milliseconds: 780),
          autoConfirm: false,
          onConfirm: persistAndDeliver,
        );
        if (!mounted) return;
        if (localWriteFailed) throw const CapsulePersistenceException();
        // 若本地胶囊已安全落盘但远端投递失败，直接退出并由宿主弹明确提醒，不滞留编辑页导致重复建信。
        if (!confirmed &&
            createdEntry != null &&
            deliveryStatus == CoupleCapsuleDeliveryStatus.failed) {
          if (ModalRoute.of(context)?.isCurrent == true) {
            Navigator.of(context).pop(createdEntry);
          }
          return;
        }
        if (!confirmed || createdEntry == null) {
          _sealedDone = false;
          _autoSealing = false;
          _sealCtrl.reset();
          _sealBloomCtrl.reset();
          _syncDismissible();
          return;
        }
      } else {
        final ok = await persistAndDeliver();
        if (!mounted) return;
        if (ok) {
          await showWaxDeliveryGlowDialog(
            context,
            theme: activeTheme,
            title: '确认封蜡投递',
            subtitle: subtitle,
            heroLabel: '时光胶囊启封日',
            heroValue: heroDate,
            heroSubValue: heroTime,
            sealStyle: _sealStyle,
            details: deliveryDetails,
            deliveredHint: deliveredHint,
            deliveryDuration: const Duration(milliseconds: 780),
            autoConfirm: true,
          );
        }
      }

      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(createdEntry);
      }
    } catch (_) {
      _sealedDone = false;
      _autoSealing = false;
      _sealCtrl.reset();
      _sealBloomCtrl.reset();
      _syncDismissible();
      if (mounted) {
        GlassToast.show(
          context,
          '封存时光胶囊失败，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
        _syncDismissible();
      }
    }
  }

  bool _validateBeforeSeal() {
    if (_isRecordingForThisEditor) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '请先完成或取消伴信留声录制',
        theme: _activeTheme,
        icon: Icons.mic_none_rounded,
      );
      return false;
    }
    if (_bodyCtrl.text.trim().isEmpty) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        widget.isPaired ? '写下几句想对未来的你们说的话吧' : '写下几句想对未来的自己说的话吧',
        theme: _activeTheme,
        icon: Icons.edit_note_rounded,
      );
      return false;
    }
    final pass = _passphraseCtrl.text.trim();
    if (_showOfflineShareOption &&
        _exportForPartner &&
        pass.isNotEmpty &&
        (pass.length < 4 || pass.length > 12)) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '拆信口令需为 4–12 位，或留空直接封存',
        theme: _activeTheme,
        icon: Icons.lock_outline_rounded,
      );
      return false;
    }
    final now = DateTime.now();
    final targetUnlock = _resolveEffectiveUnlockDateTime(now);
    if (!targetUnlock.isAfter(now)) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '请选择一个未来的解封时刻',
        theme: _activeTheme,
        icon: Icons.schedule_rounded,
      );
      return false;
    }
    return true;
  }

  void _toggleExtraPanel(_CapsuleExtraPanel panel) {
    if (_isRecordingForThisEditor && panel != _CapsuleExtraPanel.voice) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '正在录制伴信留声，请先完成或取消录音',
        theme: _activeTheme,
        icon: Icons.mic_none_rounded,
      );
      return;
    }
    if (_isRecordingForThisEditor && _activePanel == _CapsuleExtraPanel.voice) {
      V3HapticsBridge.trigger('light_tap');
      GlassToast.show(
        context,
        '正在录制伴信留声，请先完成或取消录音',
        theme: _activeTheme,
        icon: Icons.mic_none_rounded,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      if (_activePanel == panel) {
        _activePanel = null;
      } else {
        _activePanel = panel;
        if (panel == _CapsuleExtraPanel.voice) {
          _voicePanelEverOpened = true;
        }
      }
    });
  }

  void _startSealAnimation() {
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
    if (mounted && AppMotion.reduceMotionOf(context)) {
      _sealCtrl.value = 1.0;
      _onSealStatus(AnimationStatus.completed);
    } else {
      _sealCtrl.forward();
    }
  }

  void _onSealPointerDown() {
    if (_submitting || _sealedDone || _autoSealing) return;
    if (!_validateBeforeSeal()) return;
    _startSealAnimation();
  }

  void _onSealTapUp() {
    if (_sealedDone || _submitting || _autoSealing) return;
    if (_sealCtrl.isAnimating || _sealCtrl.value > 0.0) {
      // 轻点或按压抬手：不强制死按，自动流畅播完 0.8s 压蜡动效并完成封存
      _autoSealing = true;
      if (!_sealCtrl.isAnimating && _sealCtrl.value < 1.0) {
        _sealCtrl.forward();
      }
      if (mounted) setState(() {});
      return;
    }
    if (!_validateBeforeSeal()) return;
    _autoSealing = true;
    _startSealAnimation();
    if (mounted) setState(() {});
  }

  void _onSealCancel() {
    _chargeHapticTimer?.cancel();
    if (_sealedDone || _submitting || _autoSealing) return;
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
    final activeTheme = _activeTheme;
    final picked = await showGalleryModalSheet<DateTime>(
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
      builder: (sheetCtx) => _UnifiedMechanicalDateTimeWheelSheet(
        theme: activeTheme,
        initialDateTime: _unlockDateTime,
      ),
    );
    if (!mounted || picked == null) return;
    if (!picked.isAfter(DateTime.now())) {
      GlassToast.show(
        context,
        '该时刻已经过去啦，请挑选一个未来时刻',
        theme: _activeTheme,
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
    final double upperH = math.max(120.0, screenSize.height * 0.92);
    final double availH = screenSize.height - topPadding - bottomInset - 16.0;
    final double maxH = availH.clamp(math.min(120.0, upperH), upperH);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final now = DateTime.now();
    final upcomingAnniversaries = widget.libraryStore
        .resolveAnniversariesOn(now)
        .take(4)
        .toList(growable: false);
    final publicPhotos = _publicPhotos();

    final String partnerDisplay =
        (widget.partnerName != null && widget.partnerName!.trim().isNotEmpty)
        ? widget.partnerName!.trim()
        : 'Ta';
    final Map<String, LibraryPhotoEntry> publicPhotoByPath =
        <String, LibraryPhotoEntry>{
          for (final entry in publicPhotos) entry.photo.assetPath: entry,
        };

    Widget buildToolIconChip({
      required Key key,
      required IconData icon,
      required String label,
      required bool active,
      required bool hasContent,
      required VoidCallback onTap,
      Widget? customLeading,
    }) {
      return Semantics(
        button: true,
        selected: active,
        label: label,
        child: SpringPressable(
          key: key,
          onTap: onTap,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: active
                  ? theme.controlActiveBg
                  : (hasContent
                        ? theme.accent.withValues(
                            alpha: theme.isLight ? 0.12 : 0.22,
                          )
                        : theme.surfaceSecondary),
              border: Border.all(
                color: active
                    ? theme.controlActiveBg
                    : (hasContent
                          ? theme.accent.withValues(alpha: 0.45)
                          : theme.cardBorderColor),
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                customLeading ??
                    Icon(
                      icon,
                      size: 14.5,
                      color: active
                          ? theme.controlActiveFg
                          : (hasContent ? theme.accent : theme.textSecondary),
                    ),
                const SizedBox(width: 4),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.metaStyle(
                    color: active
                        ? theme.controlActiveFg
                        : (hasContent ? theme.accent : theme.textPrimary),
                    fontSize: 11.4,
                    fontWeight: (active || hasContent)
                        ? FontWeight.w600
                        : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 宿主 GalleryModalSheet（手机端与平板弹窗）已提供顶圆角、边框、受光边与 SafeArea，严禁手机端二次套娃。
    final Widget editorContainer = LayoutBuilder(
      builder: (context, layoutConstraints) {
        final bool ultraCompactHeight =
            layoutConstraints.maxHeight.isFinite &&
            layoutConstraints.maxHeight < 280.0;
        final EdgeInsets containerPadding = ultraCompactHeight
            ? const EdgeInsets.fromLTRB(14, 6, 14, 8)
            : (isDesktopModal
                  ? const EdgeInsets.fromLTRB(22, 18, 22, 18)
                  : const EdgeInsets.fromLTRB(16, 10, 16, 14));

        final Widget headerRow = Row(
          children: <Widget>[
            WaxSealMedallionWidget(
              style: _sealStyle,
              size: ultraCompactHeight ? 24 : 30,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '写一封时光信',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: ultraCompactHeight ? 14.5 : 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!ultraCompactHeight)
                    Text(
                      widget.isPaired
                          ? '写下心意并定好时间 · 封存后自动加密寄给 $partnerDisplay'
                          : '写给未来的自己 · 到期自动浮现火漆信封',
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
              enabled: !_isSheetLocked,
              excludeSemantics: true,
              label: '关闭时光胶囊编辑器',
              child: SpringPressable(
                onTap: _isSheetLocked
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
        );

        final Widget bodyFormColumn = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // 核心 1：正文信纸框（横屏弹键盘时确保至少 72dp 可视高度）
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 72),
              child: _buildInputBox(
                theme,
                child: TextField(
                  key: const Key('capsule_editor_body_input'),
                  controller: _bodyCtrl,
                  minLines: ultraCompactHeight ? 3 : 4,
                  maxLines: ultraCompactHeight ? 6 : 8,
                  maxLength: 1500,
                  style: AppTheme.bodyStyle.copyWith(
                    color: theme.textPrimary,
                    fontSize: 14.0,
                    height: 1.62,
                  ),
                  cursorColor: theme.accent,
                  decoration: InputDecoration(
                    isDense: true,
                    counterText: '',
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    disabledBorder: InputBorder.none,
                    hintText: widget.isPaired
                        ? '写下此刻想对未来的你们说的话、心事或小约定…'
                        : '写下此刻想对未来的自己说的话、心事或小约定…',
                    hintStyle: ThemeTypography.metaStyle(
                      color: theme.inputHint(0.72),
                      fontSize: 12.8,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),

            // 核心 2：启封时间（快捷预设 + 一体成型精装日期时间铭牌）
            Text(
              '启封时间',
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 11.8,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 7),
            clampResponsiveTextScale(
              context: context,
              maxScale: 1.2,
              child: Wrap(
                spacing: 6,
                runSpacing: 7,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (final preset in _presets)
                    _buildPresetChip(preset, theme),
                  _buildUnifiedDateTimePill(theme),
                ],
              ),
            ),
            if (upcomingAnniversaries.isNotEmpty) ...<Widget>[
              const SizedBox(height: 4),
              clampResponsiveTextScale(
                context: context,
                maxScale: 1.2,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  children: upcomingAnniversaries.map((res) {
                    final selected = _linkedAnniversaryTitle == res.item.title;
                    return GestureDetector(
                      key: ValueKey<String>(
                        'capsule_link_anniv_${res.item.id}',
                      ),
                      behavior: HitTestBehavior.opaque,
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
                        String? adjustedHint;
                        if (!target.isAfter(freshNow)) {
                          final tonight = DateTime(
                            freshNow.year,
                            freshNow.month,
                            freshNow.day,
                            20,
                            0,
                          );
                          if (tonight.isAfter(freshNow)) {
                            target = tonight;
                            adjustedHint = '今日 09:00 已过，已为你定在今晚 20:00 解封';
                          } else if (res.item.repeatYearly) {
                            final nextYear = addMonthsClamped(target, 12);
                            target = DateTime(
                              nextYear.year,
                              nextYear.month,
                              nextYear.day,
                              9,
                              0,
                            );
                            adjustedHint =
                                '今日纪念日即将结束，已为你定在明年今日 09:00 解封';
                          } else {
                            final tomorrow = freshNow.add(
                              const Duration(days: 1),
                            );
                            target = DateTime(
                              tomorrow.year,
                              tomorrow.month,
                              tomorrow.day,
                              9,
                              0,
                            );
                            adjustedHint = '今日 09:00 已过，已为你顺延至明日 09:00 解封';
                          }
                        }
                        setState(() {
                          _unlockDateTime = target;
                          _selectedPresetId = null;
                          _linkedAnniversaryTitle = res.item.title;
                        });
                        if (adjustedHint != null) {
                          GlassToast.show(
                            context,
                            adjustedHint,
                            theme: theme,
                            icon: Icons.event_available_rounded,
                          );
                        }
                      },
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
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
                        ),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ),
            ],

                        // 已附照片轻预览条（未展开照片面板时也清晰可见所夹拍立得，删除热区达 44×44dp）
                        if (_selectedPhotoPaths.isNotEmpty &&
                            _activePanel != _CapsuleExtraPanel.photos) ...<Widget>[
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 62,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              itemCount: _selectedPhotoPaths.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 6),
                              itemBuilder: (context, idx) {
                                final path = _selectedPhotoPaths[idx];
                                final entry = publicPhotoByPath[path];
                                return SizedBox(
                                  width: 62,
                                  height: 62,
                                  child: Stack(
                                    clipBehavior: Clip.none,
                                    children: <Widget>[
                                      Positioned(
                                        left: 0,
                                        bottom: 0,
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          child: SizedBox(
                                            width: 54,
                                            height: 54,
                                            child: Image(
                                              image: PhotoImageProviders
                                                  .stillForTier(
                                                path,
                                                tier: PhotoDecodeTier.microGrid,
                                                logicalScreenWidth: 80,
                                                devicePixelRatio: dpr,
                                                isAnimated:
                                                    entry?.photo
                                                        .isAnimatedImage ??
                                                    false,
                                                sha256: entry?.photo.sha256,
                                              ),
                                              fit: BoxFit.cover,
                                              errorBuilder: (_, _, _) =>
                                                  ColoredBox(
                                                color: theme.surfaceSecondary,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                      Positioned(
                                        top: -6,
                                        right: -6,
                                        child: Semantics(
                                          button: true,
                                          label: '移除已选附图',
                                          child: GestureDetector(
                                            key: ValueKey<String>(
                                              'capsule_preview_remove_photo_$idx',
                                            ),
                                            behavior: HitTestBehavior.opaque,
                                            onTap: () => setState(
                                              () => _selectedPhotoPaths.remove(
                                                path,
                                              ),
                                            ),
                                            child: SizedBox(
                                              width: 44,
                                              height: 44,
                                              child: Align(
                                                alignment: Alignment.topRight,
                                                child: Padding(
                                                  padding: const EdgeInsets.all(
                                                    6,
                                                  ),
                                                  child: Container(
                                                    width: 18,
                                                    height: 18,
                                                    decoration:
                                                        const BoxDecoration(
                                                      shape: BoxShape.circle,
                                                      color: Color(0xB31E1B18),
                                                    ),
                                                    child: const Icon(
                                                      Icons.close_rounded,
                                                      size: 11,
                                                      color: Colors.white,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                          ),
                        ],

                        // 已录伴信留声紧凑预览条（收起留声面板后仍清晰可见）
                        if (_voiceNote != null &&
                            _activePanel != _CapsuleExtraPanel.voice) ...<Widget>[
                          const SizedBox(height: 8),
                          Container(
                            key: const Key('capsule_editor_voice_preview_chip'),
                            padding: const EdgeInsets.only(left: 11, right: 2),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              color: theme.cardSurfaceBg,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Row(
                              children: <Widget>[
                                Expanded(
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () => _toggleExtraPanel(
                                      _CapsuleExtraPanel.voice,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 10,
                                      ),
                                      child: Row(
                                        children: <Widget>[
                                          Icon(
                                            Icons.graphic_eq_rounded,
                                            size: 15,
                                            color: theme.accent,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              '已录伴信留声 · ${_voiceNote!.formattedDuration}（点此展开试听）',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: ThemeTypography.metaStyle(
                                                color: theme.textPrimary,
                                                fontSize: 11.8,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                Semantics(
                                  button: true,
                                  label: '删除已录伴信留声',
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      final prev = _voiceNote;
                                      setState(() => _voiceNote = null);
                                      if (prev != null) {
                                        unawaited(
                                          VoiceNoteService.instance
                                              .deleteVoiceFile(
                                            prev.voiceFileName,
                                          ),
                                        );
                                      }
                                    },
                                    child: SizedBox(
                                      width: 44,
                                      height: 44,
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 16,
                                        color: theme.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],

                        // 按需展开面板 1：可选标题与署名
                        if (_activePanel == _CapsuleExtraPanel.title) ...<Widget>[
                          const SizedBox(height: 12),
                          _buildInputBox(
                            theme,
                            child: TextField(
                              key: const Key('capsule_editor_title_input'),
                              controller: _titleCtrl,
                              maxLength: 36,
                              style: AppTheme.bodyStyle.copyWith(
                                color: theme.textPrimary,
                                fontSize: 14.0,
                                fontWeight: FontWeight.w600,
                              ),
                              cursorColor: theme.accent,
                              decoration: InputDecoration(
                                isDense: true,
                                counterText: '',
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                hintText: '可选标题（留空将自动从正文摘取）',
                                hintStyle: ThemeTypography.metaStyle(
                                  color: theme.textSecondary.withValues(
                                    alpha: 0.72,
                                  ),
                                  fontSize: 12.6,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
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
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                disabledBorder: InputBorder.none,
                                prefixText: '署名：',
                                prefixStyle: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 12.6,
                                ),
                              ),
                            ),
                          ),
                        ],

                        // 按需展开面板 2：附选公开照片（解除 24 张上限，可横滑全部或点开全图库选图器）
                        if (_activePanel == _CapsuleExtraPanel.photos) ...<Widget>[
                          const SizedBox(height: 12),
                          Row(
                            children: <Widget>[
                              Expanded(
                                child: Text(
                                  '夹入公开照片（${_selectedPhotoPaths.length}/$_maxAttachedPhotos · 共 ${publicPhotos.length} 张可选）',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 11.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (publicPhotos.isNotEmpty) ...<Widget>[
                                const SizedBox(width: 8),
                                SpringPressable(
                                  key: const Key(
                                    'capsule_open_full_photo_picker_btn',
                                  ),
                                  onTap: () => _openFullPhotoPicker(theme),
                                  borderRadius: 999,
                                  rippleColor: theme.accent,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: theme.accent.withValues(
                                        alpha: theme.isLight ? 0.12 : 0.22,
                                      ),
                                    ),
                                    child: Text(
                                      '浏览全部相册',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.accent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (publicPhotos.isEmpty)
                            Text(
                              '公开相册里还没有照片，可先封存文字时光信',
                              style: ThemeTypography.metaStyle(
                                color: theme.textSecondary,
                                fontSize: 11.6,
                              ),
                            )
                          else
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
                                            '每封信最多夹入 $_maxAttachedPhotos 张照片',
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
                                            image: PhotoImageProviders
                                                .stillForTier(
                                              path,
                                              tier: PhotoDecodeTier.microGrid,
                                              logicalScreenWidth:
                                                  screenWidth * 0.25,
                                              devicePixelRatio: dpr,
                                              isAnimated:
                                                  entry.photo.isAnimatedImage,
                                              sha256: entry.photo.sha256,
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
                        ],

                        // 按需展开面板 3：伴信留声（首次展开后用 Offstage 保活，严防切面板掐断销毁录音）
                        if (_voicePanelEverOpened ||
                            _activePanel == _CapsuleExtraPanel.voice)
                          Offstage(
                            offstage: _activePanel != _CapsuleExtraPanel.voice,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                const SizedBox(height: 12),
                                Text(
                                  '伴信留声（启封展信后可听）',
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
                                        prev.voiceFileName !=
                                            saved.voiceFileName) {
                                      unawaited(
                                        VoiceNoteService.instance
                                            .deleteVoiceFile(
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
                                        VoiceNoteService.instance
                                            .deleteVoiceFile(
                                          prev.voiceFileName,
                                        ),
                                      );
                                    }
                                  },
                                ),
                              ],
                            ),
                          ),

                        // 按需展开面板 4：火漆蜡色与印章纹样
                        if (_activePanel == _CapsuleExtraPanel.seal) ...<Widget>[
                          const SizedBox(height: 12),
                          Text(
                            '挑选火漆蜡色与印章纹样',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 11.4,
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
                                                overflow: TextOverflow.ellipsis,
                                                style:
                                                    ThemeTypography.metaStyle(
                                                      color: theme.textPrimary,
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
                                                overflow: TextOverflow.ellipsis,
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
                        ],

                        // 按需展开面板 5（单人态及已配对离线态均保留火漆包导出选项，绝不暴露技术后缀）
                        if (_showOfflineShareOption &&
                            _activePanel == _CapsuleExtraPanel.share) ...<Widget>[
                          const SizedBox(height: 12),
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
                                            _isPairedOffline
                                                ? '伴侣离线 · 同步打包火漆信发给 Ta'
                                                : '封存后顺便打包导出火漆信',
                                            style: ThemeTypography.bodyStyle(
                                              color: theme.textPrimary,
                                              fontSize: 12.6,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                          Text(
                                            _isPairedOffline
                                                ? '对方收到打开后同样火漆封存，到点一起拆开'
                                                : '生成专属火漆信包，支持离线保存或分享',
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
                                  _buildInputBox(
                                    theme,
                                    child: Row(
                                      children: <Widget>[
                                        Expanded(
                                          child: TextField(
                                            key: const Key(
                                              'capsule_editor_passphrase_input',
                                            ),
                                            controller: _passphraseCtrl,
                                            maxLength: 12,
                                            obscureText: _obscurePassphrase,
                                            autocorrect: false,
                                            enableSuggestions: false,
                                            enableIMEPersonalizedLearning:
                                                false,
                                            enableInteractiveSelection: false,
                                            contextMenuBuilder: null,
                                            autofillHints: null,
                                            style: TextStyle(
                                              color: theme.textPrimary,
                                              fontSize: 13,
                                            ),
                                            decoration: InputDecoration(
                                              isDense: true,
                                              counterText: '',
                                              border: InputBorder.none,
                                              enabledBorder: InputBorder.none,
                                              focusedBorder: InputBorder.none,
                                              disabledBorder: InputBorder.none,
                                              hintText:
                                                  '可选 4–12 位拆信口令（留空则直接封存）',
                                              hintStyle:
                                                  ThemeTypography.metaStyle(
                                                    color: theme.textSecondary
                                                        .withValues(
                                                          alpha: 0.72,
                                                        ),
                                                    fontSize: 12,
                                                  ),
                                            ),
                                          ),
                                        ),
                                        Semantics(
                                          button: true,
                                          excludeSemantics: true,
                                          label: _obscurePassphrase
                                              ? '显示口令'
                                              : '隐藏口令',
                                          child: SpringPressable(
                                            key: const Key(
                                              'capsule_editor_passphrase_visibility_btn',
                                            ),
                                            onTap: () {
                                              V3HapticsBridge.trigger(
                                                'light_tap',
                                              );
                                              setState(
                                                () => _obscurePassphrase =
                                                    !_obscurePassphrase,
                                              );
                                            },
                                            borderRadius: 999,
                                            rippleColor: theme.accent,
                                            child: SizedBox(
                                              width: 40,
                                              height: 40,
                                              child: Center(
                                                child: Icon(
                                                  _obscurePassphrase
                                                      ? Icons
                                                            .visibility_off_outlined
                                                      : Icons
                                                            .visibility_outlined,
                                                  size: 17,
                                                  color: theme.textSecondary,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    );

        // 压蜡期间柔和浮现「实体铜印压蜡舞台」（IgnorePointer 不抢手势、不挡按钮）
        final Widget? brassPressOverlay = !reduceMotion
            ? AnimatedBuilder(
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
              )
            : null;

        // 底部轻图标扩展条：标题 / 附照片 / 留声 / 火漆样式（右侧柔雾渐隐暗示可横滑）
        final Widget toolChipBar = clampResponsiveTextScale(
          context: context,
          maxScale: 1.2,
          child: ShaderMask(
            shaderCallback: (rect) => const LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: <Color>[
                Color(0xFF000000),
                Color(0xFF000000),
                Color(0x00000000),
              ],
              stops: <double>[0.0, 0.90, 1.0],
            ).createShader(rect),
            blendMode: BlendMode.dstIn,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.only(right: 16),
              child: Row(
                children: <Widget>[
                  buildToolIconChip(
                    key: const Key('capsule_tool_title_btn'),
                    icon: Icons.title_rounded,
                    label: _hasTitleText ? '标题 ✓' : '标题',
                    active: _activePanel == _CapsuleExtraPanel.title,
                    hasContent: _hasTitleText,
                    onTap: () => _toggleExtraPanel(_CapsuleExtraPanel.title),
                  ),
                  const SizedBox(width: 6),
                  buildToolIconChip(
                    key: const Key('capsule_tool_photo_btn'),
                    icon: Icons.photo_outlined,
                    label: _selectedPhotoPaths.isNotEmpty
                        ? '照片 · ${_selectedPhotoPaths.length}'
                        : '照片',
                    active: _activePanel == _CapsuleExtraPanel.photos,
                    hasContent: _selectedPhotoPaths.isNotEmpty,
                    onTap: () => _toggleExtraPanel(_CapsuleExtraPanel.photos),
                  ),
                  const SizedBox(width: 6),
                  buildToolIconChip(
                    key: const Key('capsule_tool_voice_btn'),
                    icon: Icons.mic_none_rounded,
                    label: _voiceNote != null
                        ? '留声 · ${_voiceNote!.formattedDuration}'
                        : '留声',
                    active: _activePanel == _CapsuleExtraPanel.voice,
                    hasContent: _voiceNote != null,
                    onTap: () => _toggleExtraPanel(_CapsuleExtraPanel.voice),
                  ),
                  const SizedBox(width: 6),
                  buildToolIconChip(
                    key: const Key('capsule_tool_seal_btn'),
                    icon: Icons.verified_outlined,
                    label: '火漆',
                    active: _activePanel == _CapsuleExtraPanel.seal,
                    hasContent: _sealStyle != WaxSealStyle.amberHearts,
                    customLeading: WaxSealMedallionWidget(
                      style: _sealStyle,
                      size: 16,
                    ),
                    onTap: () => _toggleExtraPanel(_CapsuleExtraPanel.seal),
                  ),
                  if (_showOfflineShareOption) ...<Widget>[
                    const SizedBox(width: 6),
                    buildToolIconChip(
                      key: const Key('capsule_tool_share_btn'),
                      icon: Icons.send_outlined,
                      label: widget.isPaired
                          ? (_exportForPartner ? '打包发 Ta ✓' : '发给 Ta')
                          : (_exportForPartner ? '打包火漆信 ✓' : '导出火漆信'),
                      active: _activePanel == _CapsuleExtraPanel.share,
                      hasContent: _exportForPartner,
                      onTap: () => _toggleExtraPanel(_CapsuleExtraPanel.share),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );

        // 轻点即封存（自动丝滑播放 0.8s 压蜡动效），同时完全兼容长按压印仪式感
        final Widget holdSealButton = Semantics(
          button: true,
          label: '封存时光信',
          child: GestureDetector(
            key: const Key('capsule_editor_hold_seal_btn'),
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => _onSealPointerDown(),
            onTapUp: (_) => _onSealTapUp(),
            onTapCancel: _onSealCancel,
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
                } else if (p > 0.02 || _autoSealing) {
                  label = '正在压印火漆… ${(p * 100).round()}%';
                } else {
                  label = widget.isPaired
                      ? '封存时光信并寄给 $partnerDisplay'
                      : '封存时光信';
                }
                return Transform.scale(
                  scale: scale,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(999),
                    child: Stack(
                      alignment: Alignment.center,
                      children: <Widget>[
                        Container(
                          constraints: const BoxConstraints(minHeight: 48),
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
                                    _sealStyle.waxShadow.withValues(
                                      alpha: 0.92,
                                    ),
                                    _sealStyle.waxColor,
                                    _sealStyle.waxHighlight,
                                  ],
                                  stops: const <double>[0.0, 0.78, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),
                        clampResponsiveTextScale(
                          context: context,
                          maxScale: 1.25,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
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
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );

        return Container(
          key: const Key('time_capsule_editor_sheet'),
          padding: containerPadding,
          child: Material(
            type: MaterialType.transparency,
            child: ultraCompactHeight
                ? Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      SingleChildScrollView(
                        physics: const BouncingScrollPhysics(),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            headerRow,
                            const SizedBox(height: 6),
                            bodyFormColumn,
                            const SizedBox(height: 8),
                            toolChipBar,
                            const SizedBox(height: 8),
                            holdSealButton,
                          ],
                        ),
                      ),
                      ?brassPressOverlay,
                    ],
                  )
                : Column(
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
                              color: theme.textSecondary.withValues(
                                alpha: 0.30,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      headerRow,
                      const SizedBox(height: 10),
                      // 中央内容区（首屏极简：正文 + 启封时间；附加项按需在底部轻图标展开）+ 铜印压蜡舞台叠加层
                      Flexible(
                        child: Stack(
                          alignment: Alignment.center,
                          children: <Widget>[
                            SingleChildScrollView(
                              physics: const BouncingScrollPhysics(),
                              child: bodyFormColumn,
                            ),
                            ?brassPressOverlay,
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      toolChipBar,
                      const SizedBox(height: 10),
                      holdSealButton,
                    ],
                  ),
          ),
        );
      },
    );

    final Widget guarded = PopScope(
      canPop: !_isSheetLocked,
      child: isDesktopModal
          ? editorContainer
          : Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxH),
                child: editorContainer,
              ),
            ),
    );
    return guarded;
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
        theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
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
    final Size screenSize = MediaQuery.sizeOf(context);
    final compact = !isDesktopModal && screenSize.width <= 345;
    final bool shortLandscape = screenSize.height <= 420;
    final double wheelHeight = shortLandscape ? 148.0 : 184.0;
    final daysCount = _daysInMonth(_year, _month);
    final preview =
        '${_year.toString().padLeft(4, '0')}.${_month.toString().padLeft(2, '0')}.${_day.toString().padLeft(2, '0')} · '
        '${_hour.toString().padLeft(2, '0')}:${_minute.toString().padLeft(2, '0')}';

    // 宿主 GalleryModalSheet 已提供外框、圆角、描边与 SafeArea，严禁手机端二次套娃；
    // 外包 SingleChildScrollView 杜绝手机横屏 + 1.5x 大字号下的 RenderFlex 溢出。
    final Widget wheelContainer = Container(
      key: const Key('capsule_wheel_datetime_sheet'),
      padding: isDesktopModal
          ? const EdgeInsets.fromLTRB(20, 16, 20, 20)
          : const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          physics: const BouncingScrollPhysics(),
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
                height: wheelHeight,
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
                              theme: theme,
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
                              theme: theme,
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
                              theme: theme,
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
                              theme: theme,
                              controller: _hourCtrl,
                              count: 24,
                              selectedIndex: _hour,
                              compact: compact,
                              labelBuilder: (i) => i.toString().padLeft(2, '0'),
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
                              theme: theme,
                              controller: _minuteCtrl,
                              count: 60,
                              selectedIndex: _minute,
                              compact: compact,
                              labelBuilder: (i) => i.toString().padLeft(2, '0'),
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
    required AdaptivePhotoTheme theme,
    required FixedExtentScrollController controller,
    required int count,
    required int selectedIndex,
    required bool compact,
    required String Function(int) labelBuilder,
    required ValueChanged<int> onChanged,
  }) {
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
    // 中央胡桃木/黄铜立柱手柄俯视投影（径向柔和梯度，0 MaskFilter.blur）
    canvas.drawCircle(
      center + const Offset(2, 3),
      r * 0.48,
      Paint()
        ..shader = const RadialGradient(
          colors: <Color>[Color(0x452A1B0B), Color(0x002A1B0B)],
          stops: <double>[0.55, 1.0],
        ).createShader(
          Rect.fromCircle(center: center + const Offset(2, 3), radius: r * 0.48),
        ),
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

/// 完整公开相册照片选择器（解除 24 张写死限制，严格过滤回收站与暗室路径，桌面抽屉撑满不留白）。
class _CapsulePublicPhotoPickerSheet extends StatefulWidget {
  const _CapsulePublicPhotoPickerSheet({
    required this.theme,
    required this.libraryStore,
    required this.allPublicPhotos,
    required this.initialSelectedPaths,
    required this.maxCount,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final List<LibraryPhotoEntry> allPublicPhotos;
  final List<String> initialSelectedPaths;
  final int maxCount;

  @override
  State<_CapsulePublicPhotoPickerSheet> createState() =>
      _CapsulePublicPhotoPickerSheetState();
}

class _CapsulePublicPhotoPickerSheetState
    extends State<_CapsulePublicPhotoPickerSheet> {
  String? _filterAlbumId;
  late final List<String> _selectedPaths;

  @override
  void initState() {
    super.initState();
    _selectedPaths = List<String>.from(widget.initialSelectedPaths);
  }

  void _togglePath(String path) {
    final idx = _selectedPaths.indexOf(path);
    if (idx >= 0) {
      V3HapticsBridge.trigger('light_tap');
      setState(() => _selectedPaths.removeAt(idx));
      return;
    }
    if (_selectedPaths.length >= widget.maxCount) {
      GlassToast.show(
        context,
        '每封信最多夹入 ${widget.maxCount} 张照片',
        theme: widget.theme,
        icon: Icons.photo_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() => _selectedPaths.add(path));
  }

  @override
  Widget build(BuildContext context) {
    final theme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final screenSize = MediaQuery.sizeOf(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final publicAlbums = widget.libraryStore.albums;
    final visibleEntries = _filterAlbumId == null
        ? widget.allPublicPhotos
        : widget.allPublicPhotos
              .where((e) => e.album.albumId == _filterAlbumId)
              .toList(growable: false);
    final double phoneSheetH = math.max(
      220.0,
      math.min(screenSize.height * 0.72, screenSize.height - 96.0),
    );

    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        clampResponsiveTextScale(
          context: context,
          maxScale: 1.25,
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '选择公开照片（${_selectedPaths.length}/${widget.maxCount}）',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                label: '完成选图',
                child: SpringPressable(
                  key: const Key('capsule_full_picker_confirm_btn'),
                  onTap: () {
                    if (ModalRoute.of(context)?.isCurrent == true) {
                      Navigator.of(context).pop(_selectedPaths);
                    }
                  },
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 40),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.controlActiveBg,
                    ),
                    child: Text(
                      '确定',
                      style: ThemeTypography.metaStyle(
                        color: theme.controlActiveFg,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (publicAlbums.length > 1) ...<Widget>[
          const SizedBox(height: 10),
          clampResponsiveTextScale(
            context: context,
            maxScale: 1.25,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: <Widget>[
                  _buildAlbumChip(
                    label: '全部公开 (${widget.allPublicPhotos.length})',
                    active: _filterAlbumId == null,
                    theme: theme,
                    onTap: () => setState(() => _filterAlbumId = null),
                  ),
                  for (final album in publicAlbums) ...<Widget>[
                    const SizedBox(width: 6),
                    _buildAlbumChip(
                      label: album.title,
                      active: _filterAlbumId == album.albumId,
                      theme: theme,
                      onTap: () =>
                          setState(() => _filterAlbumId = album.albumId),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final double availW =
                  constraints.maxWidth.isFinite && constraints.maxWidth > 0
                  ? constraints.maxWidth
                  : screenSize.width;
              final int cols = (availW / 108.0).floor().clamp(3, 5);
              return GridView.builder(
                physics: const BouncingScrollPhysics(),
                itemCount: visibleEntries.length,
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols,
                  crossAxisSpacing: 6,
                  mainAxisSpacing: 6,
                ),
                itemBuilder: (context, index) {
                  final entry = visibleEntries[index];
                  final path = entry.photo.assetPath;
                  final pickedIdx = _selectedPaths.indexOf(path);
                  final selected = pickedIdx >= 0;
                  return GestureDetector(
                    key: ValueKey<String>(
                      'capsule_full_picker_photo_${entry.photo.id}',
                    ),
                    onTap: () => _togglePath(path),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          Image(
                            image: PhotoImageProviders.stillForTier(
                              path,
                              tier: PhotoDecodeTier.microGrid,
                              logicalScreenWidth: availW / cols,
                              devicePixelRatio: dpr,
                              isAnimated: entry.photo.isAnimatedImage,
                              sha256: entry.photo.sha256,
                            ),
                            fit: BoxFit.cover,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => ColoredBox(
                              color: theme.surfaceSecondary,
                            ),
                          ),
                          if (selected)
                            Positioned.fill(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: theme.accent,
                                    width: 2.2,
                                  ),
                                  color: theme.accent.withValues(alpha: 0.16),
                                ),
                              ),
                            ),
                          Positioned(
                            top: 5,
                            right: 5,
                            child: Container(
                              width: 20,
                              height: 20,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: selected
                                    ? theme.controlActiveBg
                                    : const Color(0x7A1E1B18),
                                border: Border.all(
                                  color: Colors.white,
                                  width: 1.2,
                                ),
                              ),
                              child: selected
                                  ? Text(
                                      '${pickedIdx + 1}',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w600,
                                        fontFeatures:
                                            ThemeTypography.tabularFigures,
                                      ),
                                    )
                                  : null,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );

    if (isDesktopModal) return content;
    return SizedBox(height: phoneSheetH, child: content);
  }

  Widget _buildAlbumChip({
    required String label,
    required bool active,
    required AdaptivePhotoTheme theme,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 32),
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? theme.controlActiveBg : theme.surfaceSecondary,
        ),
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: ThemeTypography.metaStyle(
            color: active ? theme.controlActiveFg : theme.textSecondary,
            fontSize: 11.4,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
