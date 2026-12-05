import 'package:material_ui/material_ui.dart';

import '../models/bucket_list_model.dart';
import '../models/vision_cluster_model.dart';
import '../services/album_library_store.dart';
import '../services/offline_vision_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import 'spring_pressable.dart';

/// 恋爱小事点亮选图结果。
@immutable
class BucketPhotoSelection {
  const BucketPhotoSelection({
    this.entry,
    this.note = '',
    this.openTimeFrameCamera = false,
  });

  final LibraryPhotoEntry? entry;
  final String note;
  final bool openTimeFrameCamera;
}

/// 弹出「点亮恋爱小事 · 智能旧照推荐与选图」阳光桌面纯色面板：
/// - 顶部优先根据 `item.suggestedVisionTags` 与 `suggestedKeywords` 推荐最多 8 张公开旧照；
/// - 关闭离线识图或暂无匹配时平滑降级展示近期公开照片（严禁露出回收站与暗室）；
/// - 支持切换全库公开选图、仅文字纪念、编辑随笔，或一键跳转「跨时空同框」现拍。
Future<BucketPhotoSelection?> showBucketPhotoPickerSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required BucketListItemDef item,
  String initialNote = '',
  String? initialPhotoId,
  OfflineVisionService? visionService,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showModalBottomSheet<BucketPhotoSelection>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color(0x661C1917),
    builder: (sheetCtx) {
      return _BucketPhotoPickerSheetBody(
        theme: theme,
        libraryStore: libraryStore,
        item: item,
        initialNote: initialNote,
        initialPhotoId: initialPhotoId,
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
    this.initialPhotoId,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final BucketListItemDef item;
  final String initialNote;
  final String? initialPhotoId;
  final OfflineVisionService visionService;

  @override
  State<_BucketPhotoPickerSheetBody> createState() =>
      _BucketPhotoPickerSheetBodyState();
}

class _BucketPhotoPickerSheetBodyState
    extends State<_BucketPhotoPickerSheetBody> {
  late final TextEditingController _noteCtrl;
  LibraryPhotoEntry? _selectedEntry;
  bool _textOnly = false;
  bool _showAllPhotos = false;

  @override
  void initState() {
    super.initState();
    _noteCtrl = TextEditingController(text: widget.initialNote);
    final targetId = widget.initialPhotoId?.trim();
    if (targetId != null && targetId.isNotEmpty) {
      for (final entry in _publicEntries()) {
        if (entry.photo.id == targetId) {
          _selectedEntry = entry;
          break;
        }
      }
    }
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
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

    // 识图关闭或尚无匹配时平滑降级展示近期公开照片（最多 8 张）
    return (
      items: publicEntries.take(8).toList(growable: false),
      usedVisionRecommendation: false,
    );
  }

  void _confirmLightUp() {
    V3HapticsBridge.trigger('heart_bloom');
    Navigator.of(context).pop(
      BucketPhotoSelection(
        entry: _textOnly ? null : _selectedEntry,
        note: _noteCtrl.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final media = MediaQuery.of(context);
    final screenWidth = media.size.width;
    final dpr = media.devicePixelRatio;
    final maxH = (media.size.height - media.viewInsets.bottom - 24).clamp(
      300.0,
      media.size.height * 0.88,
    );

    final publicEntries = _publicEntries();
    final rec = _buildRecommended(publicEntries);
    final bool canConfirm = _textOnly || _selectedEntry != null;
    final Color shadowInk =
        theme.isLight ? const Color(0xFF2F2A26) : const Color(0xFF0E0D0C);

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, media.viewInsets.bottom + 10),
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
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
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
                      child: Text(
                        widget.item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: 15.2,
                          fontWeight: FontWeight.w600,
                        ),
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
                const SizedBox(height: 10),
                Flexible(
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        // 智能推荐区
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
                                  setState(
                                    () => _showAllPhotos = !_showAllPhotos,
                                  );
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
                              color: theme.surfaceSecondary.withValues(
                                alpha: 0.6,
                              ),
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              '公开相册里还没有照片，可以直接「仅文字纪念」点亮或现拍一张。',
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
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (context, idx) {
                                final entry = rec.items[idx];
                                final selected = !_textOnly &&
                                    _selectedEntry?.photo.id == entry.photo.id;
                                return _PickerThumbTile(
                                  key: ValueKey<String>(
                                    'bucket_rec_photo_${entry.photo.id}',
                                  ),
                                  entry: entry,
                                  selected: selected,
                                  size: 88,
                                  theme: theme,
                                  screenWidth: screenWidth,
                                  dpr: dpr,
                                  onTap: () {
                                    V3HapticsBridge.trigger('light_tap');
                                    setState(() {
                                      _textOnly = false;
                                      _selectedEntry = entry;
                                    });
                                  },
                                );
                              },
                            ),
                          )
                        else
                          GridView.builder(
                            key: const Key('bucket_picker_all_grid'),
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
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
                              return _PickerThumbTile(
                                key: ValueKey<String>(
                                  'bucket_all_photo_${entry.photo.id}',
                                ),
                                entry: entry,
                                selected: selected,
                                size: null,
                                theme: theme,
                                screenWidth: screenWidth,
                                dpr: dpr,
                                onTap: () {
                                  V3HapticsBridge.trigger('light_tap');
                                  setState(() {
                                    _textOnly = false;
                                    _selectedEntry = entry;
                                  });
                                },
                              );
                            },
                          ),
                        const SizedBox(height: 12),

                        // 快捷操作行：仅文字纪念 / 跨时空同框现拍
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: <Widget>[
                            SpringPressable(
                              key: const Key('bucket_picker_text_only_chip'),
                              onTap: () {
                                V3HapticsBridge.trigger('light_tap');
                                setState(() {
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
                                      '跨时空同框现拍',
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
                        const SizedBox(height: 12),

                        // 纪念随笔输入
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.cardSurfaceBg,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: TextField(
                            key: const Key('bucket_picker_note_input'),
                            controller: _noteCtrl,
                            maxLines: 2,
                            minLines: 1,
                            maxLength: 80,
                            style: AppTheme.bodyStyle.copyWith(
                              fontSize: 13.5,
                              color: theme.textPrimary,
                            ),
                            cursorColor: theme.accent,
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              border: InputBorder.none,
                              hintText: '写一句关于这件事的小回忆（选填）…',
                              hintStyle: ThemeTypography.metaStyle(
                                color: theme.textSecondary.withValues(
                                  alpha: 0.72,
                                ),
                                fontSize: 12.5,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SpringPressable(
                  key: const Key('bucket_picker_confirm_btn'),
                  onTap: canConfirm ? _confirmLightUp : null,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Opacity(
                    opacity: canConfirm ? 1.0 : 0.45,
                    child: Container(
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.controlActiveBg,
                      ),
                      child: Text(
                        _textOnly ? '以文字点亮这件小事' : '点亮这件小事',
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
            ),
          ),
        ),
      ),
    );
  }
}

class _PickerThumbTile extends StatelessWidget {
  const _PickerThumbTile({
    super.key,
    required this.entry,
    required this.selected,
    required this.size,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onTap,
  });

  final LibraryPhotoEntry entry;
  final bool selected;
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
          Image(
            image: PhotoImageProviders.stillForTier(
              entry.photo.assetPath,
              tier: PhotoDecodeTier.microGrid,
              logicalScreenWidth: screenWidth * 0.28,
              devicePixelRatio: dpr,
              isAnimated: entry.photo.isAnimatedImage,
            ),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => ColoredBox(color: theme.surfaceSecondary),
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
