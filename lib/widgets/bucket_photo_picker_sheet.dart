import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/love_bucket_list_catalog.dart';
import '../models/bucket_list_model.dart';
import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/haptics_service.dart';
import '../services/offline_vision_service.dart';
import '../services/rituals_store.dart';
import '../services/sound_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'lazy_layout_helpers.dart';
import 'spring_pressable.dart';

/// 恋爱小事点亮选图与见证卡结果。
@immutable
class BucketPhotoSelection {
  const BucketPhotoSelection({
    this.entry,
    this.note = '',
    this.locationLabel,
    this.isLiveOnSite = false,
    this.openTimeFrameCamera = false,
  });

  final LibraryPhotoEntry? entry;
  final String note;
  final String? locationLabel;
  final bool isLiveOnSite;
  final bool openTimeFrameCamera;
}

/// 弹出「点亮恋爱小事 · 选图与四要素点亮见证卡」阳光桌面纯色面板：
/// - 步骤 1（选图）：离线智能推荐最多 8 张公开旧照（严禁露出回收站与暗室），强制一图限绑 1 件温和校验，支持仅文字纪念或跨时空同框现拍；
/// - 步骤 2（点亮见证卡）：自动带入 EXIF 日期/地点、引导至少 1 句见证语、长按 0.8 秒蓄力「盖章点亮」生成编号票根；
/// - 本周约定当日现拍点亮自动叠加「现场打卡 ✨」金色徽章。
Future<BucketPhotoSelection?> showBucketPhotoPickerSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required BucketListItemDef item,
  RitualsStore? ritualsStore,
  String initialNote = '',
  String? initialPhotoId,
  String? initialLocation,
  bool isWeeklyPromiseToday = false,
  bool isLiveCaptured = false,
  bool startOnWitnessCard = false,
  OfflineVisionService? visionService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<BucketPhotoSelection>(
    context: context,
    theme: theme,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.94,
    builder: (sheetCtx) {
      return _BucketPhotoPickerSheetBody(
        theme: theme,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        item: item,
        initialNote: initialNote,
        initialPhotoId: initialPhotoId,
        initialLocation: initialLocation,
        isWeeklyPromiseToday: isWeeklyPromiseToday,
        isLiveCaptured: isLiveCaptured,
        startOnWitnessCard: startOnWitnessCard,
        visionService: visionService ?? OfflineVisionService.instance,
      );
    },
  );
}

class _BucketPhotoPickerSheetBody extends StatefulWidget {
  const _BucketPhotoPickerSheetBody({
    required this.theme,
    required this.libraryStore,
    required this.item,
    required this.initialNote,
    required this.visionService,
    this.ritualsStore,
    this.initialPhotoId,
    this.initialLocation,
    this.isWeeklyPromiseToday = false,
    this.isLiveCaptured = false,
    this.startOnWitnessCard = false,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore? ritualsStore;
  final BucketListItemDef item;
  final String initialNote;
  final String? initialPhotoId;
  final String? initialLocation;
  final bool isWeeklyPromiseToday;
  final bool isLiveCaptured;
  final bool startOnWitnessCard;
  final OfflineVisionService visionService;

  @override
  State<_BucketPhotoPickerSheetBody> createState() =>
      _BucketPhotoPickerSheetBodyState();
}

class _BucketPhotoPickerSheetBodyState
    extends State<_BucketPhotoPickerSheetBody>
    with SingleTickerProviderStateMixin {
  static const Duration _stampHoldDuration = Duration(milliseconds: 800);
  static const List<String> _notePrompts = <String>[
    '这一刻被我们稳稳存进了回忆里',
    '风很温柔，身旁的你刚刚好',
    '原来幸福就是和你一起把清单逐件点亮',
  ];

  late final TextEditingController _noteCtrl;
  late final TextEditingController _locationCtrl;
  late final AnimationController _stampCtrl;

  LibraryPhotoEntry? _selectedEntry;
  bool _textOnly = false;
  bool _showAllPhotos = false;
  bool _onWitnessCard = false;
  bool _stampCompleted = false;
  bool _needNoteHint = false;
  String? _duplicatePhotoHint;
  Timer? _chargeHapticTimer;

  @override
  void initState() {
    super.initState();
    _noteCtrl = TextEditingController(text: widget.initialNote);
    _locationCtrl = TextEditingController(text: widget.initialLocation ?? '');
    _stampCtrl = AnimationController(
      vsync: this,
      duration: _stampHoldDuration,
    )..addStatusListener(_handleStampStatus);

    final targetId = widget.initialPhotoId?.trim();
    if (targetId != null && targetId.isNotEmpty) {
      for (final entry in _publicEntries()) {
        if (entry.photo.id == targetId) {
          _selectedEntry = entry;
          if (_locationCtrl.text.trim().isEmpty &&
              entry.photo.location.trim().isNotEmpty) {
            _locationCtrl.text = entry.photo.location.trim();
          }
          break;
        }
      }
    }
    _onWitnessCard = widget.startOnWitnessCard &&
        (_selectedEntry != null || _textOnly);
  }

  @override
  void dispose() {
    _chargeHapticTimer?.cancel();
    _stampCtrl.removeStatusListener(_handleStampStatus);
    _stampCtrl.dispose();
    _noteCtrl.dispose();
    _locationCtrl.dispose();
    super.dispose();
  }

  void _handleStampStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && !_stampCompleted) {
      _stampCompleted = true;
      _chargeHapticTimer?.cancel();
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      unawaited(SoundService.instance.playSfx(AppSoundEffect.sparkle));
      if (mounted) {
        setState(() {});
      }
      final delayMs = mounted && AppMotion.reduceMotionOf(context) ? 40 : 200;
      Timer(Duration(milliseconds: delayMs), () {
        if (!mounted) return;
        Navigator.of(context).pop(
          BucketPhotoSelection(
            entry: _textOnly ? null : _selectedEntry,
            note: _noteCtrl.text.trim(),
            locationLabel: _locationCtrl.text.trim().isEmpty
                ? null
                : _locationCtrl.text.trim(),
            isLiveOnSite: _computedLiveOnSite,
          ),
        );
      });
    }
  }

  bool get _computedLiveOnSite {
    if (!widget.isWeeklyPromiseToday) return false;
    if (widget.isLiveCaptured) return true;
    final entry = _selectedEntry;
    if (entry == null) return false;
    final todayKey = RitualsStore.dayKeyOf(DateTime.now());
    final photoDateKey = normalizeBucketDayKey(entry.photo.dateLabel);
    if (photoDateKey == todayKey) return true;
    if (entry.photo.createdAtMs > 0) {
      final createdKey = RitualsStore.dayKeyOf(
        DateTime.fromMillisecondsSinceEpoch(entry.photo.createdAtMs),
      );
      if (createdKey == todayKey) return true;
    }
    return false;
  }

  static bool _isPublicSafePath(String path) {
    final lower = path.trim().replaceAll('\\', '/').toLowerCase();
    if (lower.isEmpty) return false;
    return !lower.contains('/private_vault/') &&
        !lower.contains('/vault_media/') &&
        !lower.contains('/vault_thumbs/') &&
        !lower.endsWith('.wyv');
  }

  List<LibraryPhotoEntry> _publicEntries() {
    final trashedIds = widget.libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.id)
        .toSet();
    return widget.libraryStore.orderedPhotoEntries
        .where(
          (e) =>
              !trashedIds.contains(e.photo.id) &&
              _isPublicSafePath(e.photo.assetPath),
        )
        .toList(growable: false);
  }

  String? _boundItemTitleFor(String photoId) {
    final store = widget.ritualsStore;
    if (store == null) return null;
    final boundItemId = store.findItemBoundToPhoto(
      photoId,
      excludeItemId: widget.item.id,
    );
    if (boundItemId == null) return null;
    final matched = LoveBucketCatalog.findItem(store.bucketList, boundItemId);
    return matched?.title ?? boundItemId;
  }

  void _selectPhoto(LibraryPhotoEntry entry) {
    final boundTitle = _boundItemTitleFor(entry.photo.id);
    if (boundTitle != null) {
      V3HapticsBridge.trigger('light_tap');
      final msg = '这张照片已点亮《$boundTitle》，换一张专属瞬间吧';
      setState(() => _duplicatePhotoHint = msg);
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _duplicatePhotoHint = null;
      _textOnly = false;
      _selectedEntry = entry;
      if (entry.photo.location.trim().isNotEmpty) {
        _locationCtrl.text = entry.photo.location.trim();
      } else if (_locationCtrl.text.trim().isEmpty &&
          entry.album.subtitle.trim().isNotEmpty) {
        _locationCtrl.text = entry.album.subtitle.trim();
      }
    });
  }

  ({List<LibraryPhotoEntry> items, bool usedVisionRecommendation})
  _buildRecommended(List<LibraryPhotoEntry> publicEntries) {
    if (publicEntries.isEmpty) {
      return (
        items: const <LibraryPhotoEntry>[],
        usedVisionRecommendation: false,
      );
    }

    final visionEnabled = widget.visionService.isEnabled;
    final desiredTags = widget.item.suggestedVisionTags
        .map((t) => t.trim().toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    final desiredKeywords = widget.item.suggestedKeywords
        .map((k) => k.trim().toLowerCase())
        .where((k) => k.isNotEmpty)
        .toList(growable: false);

    final scored = <({LibraryPhotoEntry entry, int score, int order})>[];
    for (var i = 0; i < publicEntries.length; i++) {
      final entry = publicEntries[i];
      final photo = entry.photo;
      var score = 0;

      if (visionEnabled && desiredTags.isNotEmpty) {
        final effectiveTags = photo.effectiveAutoTags;
        for (final tag in desiredTags) {
          final cat = VisionCategory.fromTag(tag);
          if ((cat != null && photo.matchesVisionCategory(cat)) ||
              effectiveTags.contains(tag)) {
            score += 4;
          }
        }
      }

      if (desiredKeywords.isNotEmpty) {
        final haystack =
            '${photo.caption} ${photo.location} ${photo.weatherTag} ${entry.album.title}'
                .toLowerCase();
        for (final kw in desiredKeywords) {
          if (haystack.contains(kw)) {
            score += 2;
          }
        }
      }

      if (score > 0) {
        scored.add((entry: entry, score: score, order: i));
      }
    }

    if (scored.isNotEmpty) {
      scored.sort((a, b) {
        final diff = b.score.compareTo(a.score);
        if (diff != 0) return diff;
        return a.order.compareTo(b.order);
      });
      return (
        items: scored.take(8).map((s) => s.entry).toList(growable: false),
        usedVisionRecommendation: visionEnabled && desiredTags.isNotEmpty,
      );
    }

    return (
      items: publicEntries.take(8).toList(growable: false),
      usedVisionRecommendation: false,
    );
  }

  void _enterWitnessCard() {
    if (!_textOnly && _selectedEntry == null) return;
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _onWitnessCard = true;
      _needNoteHint = false;
      if (_locationCtrl.text.trim().isEmpty &&
          (_selectedEntry?.photo.location.trim().isNotEmpty ?? false)) {
        _locationCtrl.text = _selectedEntry!.photo.location.trim();
      }
    });
  }

  void _onStampPressDown() {
    if (_stampCompleted) return;
    if (_noteCtrl.text.trim().isEmpty) {
      V3HapticsBridge.trigger('light_tap');
      setState(() => _needNoteHint = true);
      GlassToast.show(
        context,
        '写下至少 1 句见证语，再长按盖章点亮吧',
        theme: widget.theme,
        icon: Icons.edit_note_rounded,
      );
      return;
    }
    setState(() => _needNoteHint = false);
    unawaited(HapticsService.instance.trigger(HapticCue.sparkleCharge));
    _chargeHapticTimer?.cancel();
    _chargeHapticTimer = Timer.periodic(
      const Duration(milliseconds: 220),
      (_) {
        if (!_stampCompleted && _stampCtrl.isAnimating) {
          unawaited(HapticsService.instance.trigger(HapticCue.sparkleCharge));
        }
      },
    );
    _stampCtrl.forward();
  }

  void _onStampPressCancel() {
    _chargeHapticTimer?.cancel();
    if (_stampCompleted) return;
    if (_stampCtrl.value > 0 && _stampCtrl.value < 1.0) {
      _stampCtrl.reverse();
    }
  }

  String _resolvedDateLabel() {
    final raw = _selectedEntry?.photo.dateLabel.trim() ?? '';
    if (raw.isNotEmpty) return raw;
    final now = DateTime.now();
    return '${now.year}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double screenWidth = screenSize.width;
    final double dpr = MediaQuery.devicePixelRatioOf(context);
    final double viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final double upperH = math.max(180.0, screenSize.height * 0.90);
    final double lowerH = math.min(320.0, upperH);
    final double maxH = (screenSize.height - viewInsetsBottom - 24).clamp(
      lowerH,
      upperH,
    );

    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, viewInsetsBottom + 10),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH),
        child: Container(
          key: const Key('bucket_photo_picker_sheet'),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          decoration: BoxDecoration(
            color: theme.paperFrameBg,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: shadowInk.withValues(
                  alpha: theme.isLight ? 0.08 : 0.30,
                ),
                blurRadius: 24,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Material(
            type: MaterialType.transparency,
            child: _onWitnessCard
                ? _buildWitnessCardStep(theme, screenWidth, dpr)
                : _buildSelectPhotoStep(theme, screenWidth, dpr),
          ),
        ),
      ),
    );
  }

  Widget _buildSheetHeader(
    AdaptivePhotoTheme theme, {
    required bool showBack,
    required String subtitle,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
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
            if (showBack) ...<Widget>[
              SpringPressable(
                key: const Key('bucket_witness_back_btn'),
                onTap: () {
                  V3HapticsBridge.trigger('light_tap');
                  setState(() => _onWitnessCard = false);
                },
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
                    Icons.arrow_back_ios_new_rounded,
                    size: 13,
                    color: theme.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                color: theme.accent.withValues(
                  alpha: theme.isLight ? 0.12 : 0.22,
                ),
              ),
              child: Text(
                widget.item.codeLabel,
                style: ThemeTypography.metaStyle(
                  color: theme.accent,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    widget.item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: theme.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    subtitle,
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
            const SizedBox(width: 6),
            SpringPressable(
              key: const Key('bucket_picker_close_btn'),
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
      ],
    );
  }

  Widget _buildSelectPhotoStep(
    AdaptivePhotoTheme theme,
    double screenWidth,
    double dpr,
  ) {
    final publicEntries = _publicEntries();
    final rec = _buildRecommended(publicEntries);
    final bool canProceed = _textOnly || _selectedEntry != null;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSheetHeader(
          theme,
          showBack: false,
          subtitle: '第 1 步 · 选择一张专属照片（一图限绑 1 件）',
        ),
        const SizedBox(height: 10),
        if (_duplicatePhotoHint != null) ...<Widget>[
          Container(
            key: const Key('bucket_duplicate_photo_banner'),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              color: theme.accent.withValues(
                alpha: theme.isLight ? 0.10 : 0.20,
              ),
              border: Border.all(
                color: theme.accent.withValues(alpha: 0.32),
                width: theme.cardBorderWidth,
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(Icons.info_outline_rounded, size: 15, color: theme.accent),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _duplicatePhotoHint!,
                    style: ThemeTypography.metaStyle(
                      color: theme.textPrimary,
                      fontSize: 11.6,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        Flexible(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        rec.usedVisionRecommendation
                            ? '离线智能推荐旧照（最多 8 张）'
                            : '近期公开瞬间推荐',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 11.8,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    if (publicEntries.length > rec.items.length) ...<Widget>[
                      const SizedBox(width: 8),
                      GestureDetector(
                        key: const Key('bucket_picker_toggle_all_btn'),
                        onTap: () {
                          V3HapticsBridge.trigger('light_tap');
                          setState(() => _showAllPhotos = !_showAllPhotos);
                        },
                        child: Text(
                          _showAllPhotos ? '只看推荐' : '浏览全库',
                          style: ThemeTypography.metaStyle(
                            color: theme.accent,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 8),
                if (publicEntries.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: theme.surfaceSecondary.withValues(alpha: 0.6),
                      border: Border.all(
                        color: theme.cardBorderColor,
                        width: theme.cardBorderWidth,
                      ),
                    ),
                    child: Text(
                      '公开相册里还没有照片，可以直接「仅文字纪念」或现拍一张。',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  )
                else if (!_showAllPhotos)
                  SizedBox(
                    height: 92,
                    child: ListView.separated(
                      key: const Key('bucket_picker_recommend_strip'),
                      scrollDirection: Axis.horizontal,
                      physics: const BouncingScrollPhysics(),
                      itemCount: rec.items.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, idx) {
                        final entry = rec.items[idx];
                        final selected = !_textOnly &&
                            _selectedEntry?.photo.id == entry.photo.id;
                        final boundTitle = _boundItemTitleFor(entry.photo.id);
                        return _PickerThumbTile(
                          key: ValueKey<String>(
                            'bucket_rec_photo_${entry.photo.id}',
                          ),
                          entry: entry,
                          selected: selected,
                          alreadyBound: boundTitle != null,
                          size: 88,
                          theme: theme,
                          screenWidth: screenWidth,
                          dpr: dpr,
                          onTap: () => _selectPhoto(entry),
                        );
                      },
                    ),
                  )
                else
                  BoundedLazyList(
                    itemCount: (publicEntries.length + 3) ~/ 4,
                    estimatedItemExtent: (screenWidth - 40 - 18) / 4 + 6,
                    fallbackMaxHeight: 280,
                    child: GridView.builder(
                      key: const Key('bucket_picker_all_grid'),
                      physics: const BouncingScrollPhysics(),
                      itemCount: publicEntries.length,
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: 4,
                        crossAxisSpacing: 6,
                        mainAxisSpacing: 6,
                      ),
                      itemBuilder: (context, idx) {
                        final entry = publicEntries[idx];
                        final selected = !_textOnly &&
                            _selectedEntry?.photo.id == entry.photo.id;
                        final boundTitle = _boundItemTitleFor(entry.photo.id);
                        return _PickerThumbTile(
                          key: ValueKey<String>(
                            'bucket_all_photo_${entry.photo.id}',
                          ),
                          entry: entry,
                          selected: selected,
                          alreadyBound: boundTitle != null,
                          size: null,
                          theme: theme,
                          screenWidth: screenWidth,
                          dpr: dpr,
                          onTap: () => _selectPhoto(entry),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 12),

                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    SpringPressable(
                      key: const Key('bucket_picker_text_only_chip'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _duplicatePhotoHint = null;
                          _textOnly = !_textOnly;
                          if (_textOnly) _selectedEntry = null;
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
                          borderRadius: BorderRadius.circular(999),
                          color: _textOnly
                              ? theme.controlActiveBg
                              : theme.surfaceSecondary,
                          border: Border.all(
                            color: _textOnly
                                ? theme.controlActiveBg
                                : theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.edit_note_rounded,
                              size: 14,
                              color: _textOnly
                                  ? theme.controlActiveFg
                                  : theme.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '仅文字纪念',
                              style: ThemeTypography.metaStyle(
                                color: _textOnly
                                    ? theme.controlActiveFg
                                    : theme.textPrimary,
                                fontSize: 11.6,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SpringPressable(
                      key: const Key('bucket_picker_shoot_now_btn'),
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        Navigator.of(context).pop(
                          BucketPhotoSelection(
                            note: _noteCtrl.text.trim(),
                            openTimeFrameCamera: true,
                          ),
                        );
                      },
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
                              Icons.camera_enhance_outlined,
                              size: 14,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              widget.isWeeklyPromiseToday
                                  ? '现场打卡现拍 ✨'
                                  : '跨时空同框现拍',
                              style: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.6,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SpringPressable(
          key: const Key('bucket_picker_next_witness_btn'),
          onTap: canProceed ? _enterWitnessCard : null,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: Opacity(
            opacity: canProceed ? 1.0 : 0.45,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 11),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.controlActiveBg,
              ),
              child: Text(
                '进入点亮见证卡 ›',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: 13.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWitnessCardStep(
    AdaptivePhotoTheme theme,
    double screenWidth,
    double dpr,
  ) {
    final dateText = _resolvedDateLabel();
    final isLiveBadge = _computedLiveOnSite;
    final reduceMotion = AppMotion.reduceMotionOf(context);

    return Column(
      key: const Key('bucket_witness_card_step'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildSheetHeader(
          theme,
          showBack: true,
          subtitle: '第 2 步 · 填写见证语并长按 0.8 秒盖章点亮',
        ),
        const SizedBox(height: 12),
        Flexible(
          child: SingleChildScrollView(
            physics: const BouncingScrollPhysics(),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                // 编号票根预览卡（含 EXIF 日期/地点与现场打卡金色徽章）
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(18),
                    color: theme.cardSurfaceBg,
                    border: Border.all(
                      color: theme.cardBorderColor,
                      width: theme.cardBorderWidth,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: SizedBox(
                          width: 72,
                          height: 72,
                          child: !_textOnly && _selectedEntry != null
                              ? Image(
                                  image: PhotoImageProviders.stillForTier(
                                    _selectedEntry!.photo.assetPath,
                                    tier: PhotoDecodeTier.microGrid,
                                    logicalScreenWidth: screenWidth * 0.28,
                                    devicePixelRatio: dpr,
                                    isAnimated:
                                        _selectedEntry!.photo.isAnimatedImage,
                                  ),
                                  fit: BoxFit.cover,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) => ColoredBox(
                                    color: theme.surfaceSecondary,
                                  ),
                                )
                              : Container(
                                  color: theme.accent.withValues(
                                    alpha: theme.isLight ? 0.10 : 0.20,
                                  ),
                                  alignment: Alignment.center,
                                  child: Icon(
                                    Icons.auto_awesome_outlined,
                                    color: theme.accent,
                                    size: 22,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                Text(
                                  '纪念票根 ${widget.item.codeLabel}',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ).copyWith(
                                    fontFeatures:
                                        ThemeTypography.tabularFigures,
                                  ),
                                ),
                                if (isLiveBadge)
                                  Container(
                                    key: const Key(
                                      'bucket_witness_live_badge',
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: const Color(0xFFD4A24C)
                                          .withValues(alpha: 0.18),
                                      border: Border.all(
                                        color: const Color(0xFFD4A24C)
                                            .withValues(alpha: 0.55),
                                        width: 0.6,
                                      ),
                                    ),
                                    child: Text(
                                      '现场打卡 ✨',
                                      style: ThemeTypography.metaStyle(
                                        color: theme.isLight
                                            ? const Color(0xFF946616)
                                            : const Color(0xFFF3CF88),
                                        fontSize: 10.2,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Row(
                              children: <Widget>[
                                Icon(
                                  Icons.calendar_today_outlined,
                                  size: 12,
                                  color: theme.textSecondary,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    '拍摄/记录日期 · $dateText',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textSecondary,
                                      fontSize: 11.4,
                                    ).copyWith(
                                      fontFeatures:
                                          ThemeTypography.tabularFigures,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Row(
                              children: <Widget>[
                                Icon(
                                  Icons.place_outlined,
                                  size: 13,
                                  color: theme.textSecondary,
                                ),
                                const SizedBox(width: 3),
                                Expanded(
                                  child: TextField(
                                    key: const Key(
                                      'bucket_witness_location_input',
                                    ),
                                    controller: _locationCtrl,
                                    maxLines: 1,
                                    maxLength: 24,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textPrimary,
                                      fontSize: 11.8,
                                    ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      counterText: '',
                                      contentPadding: EdgeInsets.zero,
                                      border: InputBorder.none,
                                      hintText: '补充拍摄地点（选填）',
                                      hintStyle: ThemeTypography.metaStyle(
                                        color: theme.textSecondary
                                            .withValues(alpha: 0.65),
                                        fontSize: 11.4,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),

                // 至少 1 句见证语
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '点亮见证语（必填）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: _needNoteHint
                              ? theme.dangerColor
                              : theme.textSecondary,
                          fontSize: 11.8,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        '至少写 1 句留给未来的我们',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary.withValues(alpha: 0.72),
                          fontSize: 10.8,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: theme.cardSurfaceBg,
                    border: Border.all(
                      color: _needNoteHint
                          ? theme.dangerColor.withValues(alpha: 0.7)
                          : theme.cardBorderColor,
                      width: _needNoteHint ? 1.0 : theme.cardBorderWidth,
                    ),
                  ),
                  child: TextField(
                    key: const Key('bucket_picker_note_input'),
                    controller: _noteCtrl,
                    maxLines: 3,
                    minLines: 2,
                    maxLength: 80,
                    onChanged: (_) {
                      if (_needNoteHint && _noteCtrl.text.trim().isNotEmpty) {
                        setState(() => _needNoteHint = false);
                      }
                    },
                    style: AppTheme.bodyStyle.copyWith(
                      fontSize: 13.5,
                      color: theme.textPrimary,
                      height: 1.45,
                    ),
                    cursorColor: theme.accent,
                    decoration: InputDecoration(
                      isDense: true,
                      counterText: '',
                      border: InputBorder.none,
                      hintText: '写一句此刻最想记住的感受或悄悄话…',
                      hintStyle: ThemeTypography.metaStyle(
                        color: theme.textSecondary.withValues(alpha: 0.72),
                        fontSize: 12.4,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: _notePrompts.map((prompt) {
                    return GestureDetector(
                      onTap: () {
                        V3HapticsBridge.trigger('light_tap');
                        setState(() {
                          _noteCtrl.text = prompt;
                          _needNoteHint = false;
                        });
                      },
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4.5,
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
                          prompt,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 10.8,
                          ),
                        ),
                      ),
                    );
                  }).toList(growable: false),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),

        // 长按 0.8 秒蓄力「盖章点亮」仪式按钮
        GestureDetector(
          key: const Key('bucket_witness_hold_stamp_btn'),
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _onStampPressDown(),
          onTapUp: (_) => _onStampPressCancel(),
          onTapCancel: _onStampPressCancel,
          child: AnimatedBuilder(
            animation: _stampCtrl,
            builder: (context, _) {
              final progress = _stampCtrl.value.clamp(0.0, 1.0);
              final scale = reduceMotion
                  ? 1.0
                  : (_stampCompleted
                        ? 1.02
                        : 1.0 - (0.025 * progress));
              return Transform.scale(
                scale: scale,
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
                            color: theme.accent.withValues(
                              alpha: _stampCompleted ? 0.8 : 0.42,
                            ),
                            width: 0.9,
                          ),
                        ),
                      ),
                      Positioned.fill(
                        child: FractionallySizedBox(
                          alignment: Alignment.centerLeft,
                          widthFactor: progress,
                          child: ColoredBox(
                            color: _stampCompleted
                                ? theme.accent
                                : theme.controlActiveBg,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              _stampCompleted
                                  ? Icons.auto_awesome_rounded
                                  : Icons.verified_outlined,
                              size: 16,
                              color: progress > 0.45
                                  ? theme.controlActiveFg
                                  : theme.accent,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                _stampCompleted
                                    ? '已盖章点亮 · 生成编号票根'
                                    : (progress > 0.02
                                          ? '继续按住蓄力盖章 ${(progress * 100).round()}%'
                                          : '长按 0.8 秒 · 盖章点亮'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.bodyStyle(
                                  color: progress > 0.45
                                      ? theme.controlActiveFg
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
    );
  }
}

class _PickerThumbTile extends StatelessWidget {
  const _PickerThumbTile({
    super.key,
    required this.entry,
    required this.selected,
    required this.alreadyBound,
    required this.size,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
  });

  final LibraryPhotoEntry entry;
  final bool selected;
  final bool alreadyBound;
  final double? size;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tile = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.surfaceSecondary,
        border: Border.all(
          color: selected ? theme.accent : theme.cardBorderColor,
          width: selected ? 2.0 : theme.cardBorderWidth,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Opacity(
            opacity: alreadyBound ? 0.55 : 1.0,
            child: Image(
              image: PhotoImageProviders.stillForTier(
                entry.photo.assetPath,
                tier: PhotoDecodeTier.microGrid,
                logicalScreenWidth: screenWidth * 0.28,
                devicePixelRatio: dpr,
                isAnimated: entry.photo.isAnimatedImage,
              ),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) =>
                  ColoredBox(color: theme.surfaceSecondary),
            ),
          ),
          if (alreadyBound)
            Positioned(
              left: 4,
              bottom: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  color: const Color(0xB81C1917),
                ),
                child: const Text(
                  '已绑定',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 9.2,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          if (selected)
            Positioned(
              top: 5,
              right: 5,
              child: Container(
                width: 20,
                height: 20,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent,
                ),
                child: Icon(
                  Icons.check_rounded,
                  size: 13,
                  color: theme.onAccent,
                ),
              ),
            ),
        ],
      ),
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: tile,
    );
  }
}
