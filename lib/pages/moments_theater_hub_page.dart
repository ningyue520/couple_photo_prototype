import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/media_import_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/glass_toast.dart';
import '../widgets/spring_pressable.dart';
import 'memory_player_page.dart';

/// V8.0 拾光放映室：
/// 统一承接「单本相册 / 选中日期 / 心动精选 / 往年今日」回忆剧场放映与相册剧场配乐配置，
/// 全页面严格遵循阳光桌面 5 套极净纯色视觉体系（0 纹理 + 0.6px 细线浮卡）。
class MomentsTheaterHubPage extends StatefulWidget {
  const MomentsTheaterHubPage({
    super.key,
    required this.libraryStore,
    required this.interactionStore,
    this.initialDateKey,
  });

  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final String? initialDateKey;

  @override
  State<MomentsTheaterHubPage> createState() => _MomentsTheaterHubPageState();
}

class _MomentsTheaterHubPageState extends State<MomentsTheaterHubPage> {
  String? _selectedDateKey;
  bool _pickingAudio = false;

  @override
  void initState() {
    super.initState();
    _selectedDateKey = widget.initialDateKey;
  }

  GalleryThemeId _effectiveThemeId(AlbumLibraryStore store) {
    if (store.themeAtmosphere == ThemeAtmosphere.velvetDark) {
      return GalleryThemeId.eveningCinema;
    }
    return store.galleryTheme;
  }

  String _normalizePhotoDateKey(PhotoItem photo, AlbumModel album) {
    final normalizedPhotoDate = _extractDateKey(photo.dateLabel);
    if (normalizedPhotoDate != null) return normalizedPhotoDate;
    final normalizedAlbumDate = _extractDateKey(album.date);
    if (normalizedAlbumDate != null) return normalizedAlbumDate;
    final ms = photo.createdAtMs;
    if (ms > 0 && ms <= 4102444800000) {
      try {
        final dt = DateTime.fromMillisecondsSinceEpoch(ms);
        return '${dt.year.toString().padLeft(4, '0')}.'
            '${dt.month.toString().padLeft(2, '0')}.'
            '${dt.day.toString().padLeft(2, '0')}';
      } catch (_) {
        return '';
      }
    }
    return '';
  }

  String? _extractDateKey(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final match = RegExp(r'(\d{4})[./-](\d{1,2})[./-](\d{1,2})').firstMatch(
      clean,
    );
    if (match == null) return null;
    final y = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    final d = int.tryParse(match.group(3)!);
    if (y == null ||
        m == null ||
        d == null ||
        y < 1900 ||
        y > 2100 ||
        m < 1 ||
        m > 12 ||
        d < 1 ||
        d > 31) {
      return null;
    }
    final dt = DateTime(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) {
      return null;
    }
    return '${y.toString().padLeft(4, '0')}.'
        '${m.toString().padLeft(2, '0')}.'
        '${d.toString().padLeft(2, '0')}';
  }

  Map<String, List<LibraryPhotoEntry>> _groupEntriesByDate(
    List<LibraryPhotoEntry> allEntries,
  ) {
    final grouped = <String, List<LibraryPhotoEntry>>{};
    for (final entry in allEntries) {
      final key = _normalizePhotoDateKey(entry.photo, entry.album);
      if (key.isEmpty) continue;
      grouped.putIfAbsent(key, () => <LibraryPhotoEntry>[]).add(entry);
    }
    return grouped;
  }

  List<LibraryPhotoEntry> _resolveHeartEntries(
    List<LibraryPhotoEntry> allEntries,
  ) {
    if (allEntries.isEmpty) return const <LibraryPhotoEntry>[];
    final scored = allEntries.map((entry) {
      final total = entry.photo.initialHearts +
          widget.interactionStore.extraHeartsFor(entry.photo.id);
      return (entry: entry, total: total);
    }).toList(growable: false);

    final strong = scored.where((e) => e.total >= 2).toList()
      ..sort((a, b) => b.total.compareTo(a.total));
    if (strong.isNotEmpty) {
      return strong.take(24).map((e) => e.entry).toList(growable: false);
    }
    final liked = scored.where((e) => e.total >= 1).toList()
      ..sort((a, b) => b.total.compareTo(a.total));
    return liked.take(24).map((e) => e.entry).toList(growable: false);
  }

  Future<void> _openAlbumPlayer(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (album.photos.isEmpty) {
      GlassToast.show(
        context,
        '这本相册里还没有照片，先添几张进来吧',
        theme: theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: album,
          store: widget.interactionStore,
          libraryStore: widget.libraryStore,
        ),
      ),
    );
  }

  Future<void> _openVirtualPlayer({
    required String virtualId,
    required String title,
    required String date,
    required String subtitle,
    required String closingLine,
    required List<LibraryPhotoEntry> entries,
    required AdaptivePhotoTheme theme,
    required String emptyMessage,
  }) async {
    if (entries.isEmpty) {
      GlassToast.show(
        context,
        emptyMessage,
        theme: theme,
        icon: Icons.auto_awesome_outlined,
      );
      return;
    }
    final photos = entries.map((e) => e.photo).toList(growable: false);
    final virtualAlbum = AlbumModel(
      albumId: virtualId,
      title: title,
      date: date,
      subtitle: subtitle,
      coupleLabel: widget.libraryStore.coupleLabel,
      coverPhotoId: photos.first.id,
      closingLine: closingLine,
      photos: photos,
      category: '拾光放映室',
    );
    V3HapticsBridge.trigger('light_tap');
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => MemoryPlayerPage(
          album: virtualAlbum,
          store: widget.interactionStore,
        ),
      ),
    );
  }

  Future<void> _showAlbumBgmSheet(
    AlbumModel album,
    AdaptivePhotoTheme theme,
  ) async {
    if (_pickingAudio) {
      GlassToast.show(
        context,
        '正在读取背景音乐，请稍候…',
        theme: theme,
        icon: Icons.music_note_rounded,
      );
      return;
    }
    final currentTitle = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        final maxSheetHeight =
            (MediaQuery.sizeOf(sheetCtx).height * 0.85).clamp(220.0, 440.0);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxSheetHeight),
              child: Container(
                key: const Key('theater_hub_bgm_sheet'),
                padding: const EdgeInsets.symmetric(vertical: 10),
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
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 6, 20, 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                '${album.title} · 剧场配乐',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.sectionHeadingStyle(
                                  color: theme.textPrimary,
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '当前：$currentTitle',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: theme.dividerColor),
                        ListTile(
                          key: const Key('theater_hub_bgm_pick_btn'),
                          leading: Icon(
                            Icons.library_music_outlined,
                            color: theme.accent,
                          ),
                          title: Text(
                            '选择本地音乐',
                            style: TextStyle(color: theme.textPrimary),
                          ),
                          subtitle: Text(
                            '支持 MP3 / M4A / FLAC / WAV 等常见音频',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              color: theme.textSecondary,
                            ),
                          ),
                          onTap: () => Navigator.of(sheetCtx).pop('pick'),
                        ),
                        Divider(height: 1, color: theme.dividerColor),
                        ListTile(
                          key: const Key('theater_hub_bgm_clear_btn'),
                          leading: Icon(
                            Icons.waves_rounded,
                            color: album.hasCustomBgm
                                ? theme.accent
                                : theme.textSecondary,
                          ),
                          title: Text(
                            '恢复默认海浪音',
                            style: TextStyle(
                              color: album.hasCustomBgm
                                  ? theme.textPrimary
                                  : theme.textSecondary,
                            ),
                          ),
                          trailing: album.hasCustomBgm
                              ? null
                              : Text(
                                  '使用中',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: theme.textSecondary,
                                  ),
                                ),
                          onTap: () => Navigator.of(sheetCtx).pop('clear'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    if (!mounted || choice == null) return;
    if (choice == 'pick') {
      if (_pickingAudio) return;
      setState(() => _pickingAudio = true);
      try {
        final res = await MediaImportService.instance.pickAudio();
        final pickedPath = res.path;
        if (!mounted) {
          if (res.status == AudioPickStatus.success &&
              pickedPath != null &&
              pickedPath.isNotEmpty &&
              !widget.libraryStore.containsMediaPath(pickedPath)) {
            unawaited(MediaImportService.instance.deleteLocalFile(pickedPath));
          }
          return;
        }
        if (res.status == AudioPickStatus.cancelled) return;
        if (res.status == AudioPickStatus.success &&
            pickedPath != null &&
            pickedPath.isNotEmpty) {
          if (widget.libraryStore.albumById(album.albumId) == null) {
            if (!widget.libraryStore.containsMediaPath(pickedPath)) {
              unawaited(
                MediaImportService.instance.deleteLocalFile(pickedPath),
              );
            }
            return;
          }
          final title = res.title?.trim().isNotEmpty == true
              ? res.title!.trim()
              : '专属配乐';
          widget.libraryStore.updateAlbum(
            albumId: album.albumId,
            bgmPath: pickedPath,
            bgmTitle: title,
          );
          V3HapticsBridge.trigger('heart_bloom');
          GlassToast.show(
            context,
            '已设置剧场配乐 · $title',
            theme: theme,
            icon: Icons.music_note_rounded,
          );
        } else {
          GlassToast.show(
            context,
            DiagnosticLogService.describeStructuredError(res.errorCode),
            theme: theme,
            icon: Icons.error_outline_rounded,
          );
        }
      } finally {
        if (mounted) {
          setState(() => _pickingAudio = false);
        } else {
          _pickingAudio = false;
        }
      }
    } else if (choice == 'clear') {
      final latestAlbum = widget.libraryStore.albumById(album.albumId);
      if (latestAlbum != null && latestAlbum.hasCustomBgm) {
        widget.libraryStore.updateAlbum(
          albumId: album.albumId,
          clearBgm: true,
        );
        V3HapticsBridge.trigger('light_tap');
        GlassToast.show(
          context,
          '已恢复默认海浪音',
          theme: theme,
          icon: Icons.waves_rounded,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(<Listenable>[
        widget.libraryStore,
        widget.interactionStore.totalExtraHeartsNotifier,
      ]),
      builder: (context, _) {
        final store = widget.libraryStore;
        final themeId = _effectiveThemeId(store);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
        final screenWidth = MediaQuery.sizeOf(context).width;
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final safeBottom = MediaQuery.paddingOf(context).bottom;
        final double hPad = screenWidth <= 345 ? 16.0 : 20.0;

        final albums = store.albums;
        final allEntries = store.allPhotoEntries();
        final groupedByDate = _groupEntriesByDate(allEntries);
        final sortedDates = groupedByDate.keys.toList()
          ..sort((a, b) => b.compareTo(a));

        final activeDateKey =
            (_selectedDateKey != null &&
                    groupedByDate.containsKey(_selectedDateKey))
                ? _selectedDateKey
                : (sortedDates.isNotEmpty ? sortedDates.first : null);
        final selectedDayEntries = activeDateKey != null
            ? (groupedByDate[activeDateKey] ?? const <LibraryPhotoEntry>[])
            : const <LibraryPhotoEntry>[];

        final heartEntries = _resolveHeartEntries(allEntries);
        final today = DateTime.now();
        final capsule = store.resolveTodayCapsule(
          now: today,
          heartCountFor: widget.interactionStore.heartCountFor,
          whisperCountFor: (p) =>
              widget.interactionStore.whispersFor(p).length,
          interactionRevision: widget.interactionStore.revision,
        );
        final onThisDayEntries = capsule?.entries ?? const <LibraryPhotoEntry>[];

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            statusBarBrightness:
                theme.isLight ? Brightness.light : Brightness.dark,
            systemNavigationBarColor: theme.canvasBase,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('moments_theater_hub_page'),
            backgroundColor: theme.canvasBase,
            body: SafeArea(
              bottom: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad - 4, 8, hPad, 10),
                    child: Row(
                      children: <Widget>[
                        Semantics(
                          button: true,
                          label: '返回',
                          child: SpringPressable(
                            key: const Key('theater_hub_back_btn'),
                            onTap: () => Navigator.of(context).pop(),
                            borderRadius: 999,
                            rippleColor: theme.accent,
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
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                '拾光放映室',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.titleStyle(
                                  color: theme.textPrimary,
                                  fontSize: 20,
                                  letterSpacing:
                                      theme.pack.titleLetterSpacing * 0.6,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                '宽银幕、梦境与拍立得 · 随时配乐重温',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: theme.textSecondary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: CustomScrollView(
                      physics: const BouncingScrollPhysics(
                        parent: AlwaysScrollableScrollPhysics(),
                      ),
                      slivers: <Widget>[
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
                            child: _buildSectionLabel('主题放映', theme),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.symmetric(horizontal: hPad),
                            child: Column(
                              children: <Widget>[
                                Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: _TheaterQuickCard(
                                        cardKey: const Key(
                                          'theater_hub_hearts_card',
                                        ),
                                        icon: Icons.favorite_outline_rounded,
                                        title: '心动精选',
                                        subtitle: heartEntries.isEmpty
                                            ? '双指点亮心仪瞬间'
                                            : '${heartEntries.length} 帧高光回忆',
                                        enabled: heartEntries.isNotEmpty,
                                        theme: theme,
                                        onTap: () => _openVirtualPlayer(
                                          virtualId: 'virtual_theater_hearts',
                                          title: '心动精选',
                                          date:
                                              '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')}',
                                          subtitle:
                                              '共 ${heartEntries.length} 帧心动高光',
                                          closingLine: '每一颗心动，都是反复爱上你的瞬间',
                                          entries: heartEntries,
                                          theme: theme,
                                          emptyMessage: '还没有心动照片，在看图页双击即可点亮心动',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: _TheaterQuickCard(
                                        cardKey: const Key(
                                          'theater_hub_on_this_day_card',
                                        ),
                                        icon: Icons.auto_awesome_outlined,
                                        title: '往年今日',
                                        subtitle: onThisDayEntries.isEmpty
                                            ? '今天暂无往年记录'
                                            : '${onThisDayEntries.length} 帧同年同日',
                                        enabled: onThisDayEntries.isNotEmpty,
                                        theme: theme,
                                        onTap: () => _openVirtualPlayer(
                                          virtualId:
                                              'virtual_theater_on_this_day',
                                          title: capsule?.title ?? '往年今日',
                                          date: capsule?.dateKey ??
                                              '${today.year}.${today.month.toString().padLeft(2, '0')}.${today.day.toString().padLeft(2, '0')}',
                                          subtitle:
                                              capsule?.subtitle ?? '穿越时光的同日回响',
                                          closingLine: '年年今日，相伴如初',
                                          entries: onThisDayEntries,
                                          theme: theme,
                                          emptyMessage: '今天暂时没有往年今日的照片记录',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                _buildDatePlaybackCard(
                                  theme: theme,
                                  sortedDates: sortedDates,
                                  activeDateKey: activeDateKey,
                                  dayEntries: selectedDayEntries,
                                ),
                              ],
                            ),
                          ),
                        ),
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(hPad, 20, hPad, 10),
                            child: _buildSectionLabel(
                              '按相册放映与配乐（${albums.length}）',
                              theme,
                            ),
                          ),
                        ),
                        if (albums.isEmpty)
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: EdgeInsets.symmetric(horizontal: hPad),
                              child: Container(
                                padding: const EdgeInsets.all(20),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(
                                    theme.cardRadius,
                                  ),
                                  color: theme.cardSurfaceBg,
                                  border: Border.all(
                                    color: theme.cardBorderColor,
                                    width: theme.cardBorderWidth,
                                  ),
                                ),
                                child: Text(
                                  '还没有可放映的相册，去首页新建或导入照片后即可在此配乐放映。',
                                  textAlign: TextAlign.center,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textSecondary,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          SliverPadding(
                            padding: EdgeInsets.symmetric(horizontal: hPad),
                            sliver: SliverList.separated(
                              itemCount: albums.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(height: 10),
                              itemBuilder: (context, index) {
                                final album = albums[index];
                                return _TheaterAlbumTile(
                                  album: album,
                                  theme: theme,
                                  screenWidth: screenWidth,
                                  dpr: dpr,
                                  onPlay: () => _openAlbumPlayer(album, theme),
                                  onConfigureBgm: () =>
                                      _showAlbumBgmSheet(album, theme),
                                );
                              },
                            ),
                          ),
                        SliverToBoxAdapter(
                          child: SizedBox(height: safeBottom + 28),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSectionLabel(String label, AdaptivePhotoTheme theme) {
    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: ThemeTypography.metaStyle(
        color: theme.textSecondary,
        fontSize: 12,
        letterSpacing: 0.8,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  Widget _buildDatePlaybackCard({
    required AdaptivePhotoTheme theme,
    required List<String> sortedDates,
    required String? activeDateKey,
    required List<LibraryPhotoEntry> dayEntries,
  }) {
    final visibleDates = sortedDates.take(12).toList(growable: false);
    return Container(
      key: const Key('theater_hub_date_card'),
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(theme.cardRadius - 4),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(
                    alpha: theme.isLight ? 0.11 : 0.20,
                  ),
                ),
                child: Icon(
                  Icons.calendar_today_outlined,
                  size: 16,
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
                      '按日期放映',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        color: theme.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      activeDateKey != null
                          ? '$activeDateKey · 共 ${dayEntries.length} 帧'
                          : '导入照片后可按任意一天重温',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.5,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SpringPressable(
                key: const Key('theater_hub_play_date_btn'),
                onTap: () => _openVirtualPlayer(
                  virtualId: 'virtual_theater_day_${activeDateKey ?? 'none'}',
                  title: activeDateKey != null ? '$activeDateKey 的时光' : '某日回忆',
                  date: activeDateKey ?? '',
                  subtitle: '当日共 ${dayEntries.length} 帧光影',
                  closingLine: '把这一天的温柔再看一遍',
                  entries: dayEntries,
                  theme: theme,
                  emptyMessage: '当前没有可放映的日期照片',
                ),
                borderRadius: 999,
                rippleColor: theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: dayEntries.isNotEmpty
                        ? theme.controlActiveBg
                        : theme.surfaceSecondary,
                  ),
                  child: Text(
                    '放映当日',
                    style: ThemeTypography.metaStyle(
                      color: dayEntries.isNotEmpty
                          ? theme.controlActiveFg
                          : theme.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (visibleDates.isNotEmpty) ...<Widget>[
            const SizedBox(height: 11),
            SizedBox(
              height: 30,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                itemCount: visibleDates.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final dateKey = visibleDates[index];
                  final selected = dateKey == activeDateKey;
                  return SpringPressable(
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(() => _selectedDateKey = dateKey);
                    },
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: selected
                            ? theme.accent.withValues(
                                alpha: theme.isLight ? 0.14 : 0.24,
                              )
                            : theme.surfaceSecondary.withValues(alpha: 0.72),
                        border: Border.all(
                          color: selected
                              ? theme.accent.withValues(alpha: 0.55)
                              : theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Text(
                        dateKey,
                        style: ThemeTypography.metaStyle(
                          color: selected ? theme.accent : theme.textSecondary,
                          fontSize: 11.2,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                        ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _TheaterQuickCard extends StatelessWidget {
  const _TheaterQuickCard({
    required this.cardKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.theme,
    required this.onTap,
  });

  final Key cardKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool enabled;
  final AdaptivePhotoTheme theme;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SpringPressable(
      key: cardKey,
      onTap: onTap,
      borderRadius: theme.cardRadius - 4,
      pressedScale: 0.98,
      rippleColor: theme.accent,
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 13, 13, 13),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(theme.cardRadius - 4),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.accent.withValues(
                      alpha: enabled
                          ? (theme.isLight ? 0.12 : 0.22)
                          : (theme.isLight ? 0.06 : 0.12),
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 16,
                    color: enabled ? theme.accent : theme.textSecondary,
                  ),
                ),
                const Spacer(),
                Icon(
                  Icons.play_arrow_rounded,
                  size: 18,
                  color: enabled ? theme.accent : theme.textSecondary,
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.bodyStyle(
                color: theme.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: 11.2,
              ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
            ),
          ],
        ),
      ),
    );
  }
}

class _TheaterAlbumTile extends StatelessWidget {
  const _TheaterAlbumTile({
    required this.album,
    required this.theme,
    required this.screenWidth,
    required this.dpr,
    required this.onPlay,
    required this.onConfigureBgm,
  });

  final AlbumModel album;
  final AdaptivePhotoTheme theme;
  final double screenWidth;
  final double dpr;
  final VoidCallback onPlay;
  final VoidCallback onConfigureBgm;

  @override
  Widget build(BuildContext context) {
    final cover = album.coverPhotoOrNull;
    final bgmLabel = album.hasCustomBgm
        ? (album.bgmTitle?.trim().isNotEmpty == true
            ? album.bgmTitle!.trim()
            : '专属配乐')
        : '默认 · 海浪轻语';

    return Container(
      key: ValueKey<String>('theater_album_tile_${album.albumId}'),
      padding: const EdgeInsets.fromLTRB(11, 11, 11, 11),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(theme.cardRadius - 4),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Row(
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: SizedBox(
              width: 52,
              height: 52,
              child: cover != null
                  ? Image(
                      image: PhotoImageProviders.stillForTier(
                        cover.assetPath,
                        tier: PhotoDecodeTier.microGrid,
                        logicalScreenWidth: screenWidth * 0.25,
                        devicePixelRatio: dpr,
                        isAnimated: cover.isAnimatedImage,
                      ),
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => ColoredBox(
                        color: theme.surfaceSecondary,
                        child: Icon(
                          Icons.photo_album_outlined,
                          size: 20,
                          color: theme.textSecondary,
                        ),
                      ),
                    )
                  : ColoredBox(
                      color: theme.surfaceSecondary,
                      child: Icon(
                        Icons.photo_album_outlined,
                        size: 20,
                        color: theme.textSecondary,
                      ),
                    ),
            ),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  album.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 14.2,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${album.photos.length} 帧 · $bgmLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 11.4,
                  ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            label: '配置「${album.title}」剧场配乐',
            child: SpringPressable(
              key: ValueKey<String>('theater_album_bgm_${album.albumId}'),
              onTap: onConfigureBgm,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.surfaceSecondary,
                  border: Border.all(
                    color: theme.cardBorderColor,
                    width: theme.cardBorderWidth,
                  ),
                ),
                child: Icon(
                  Icons.music_note_rounded,
                  size: 16,
                  color: album.hasCustomBgm ? theme.accent : theme.textSecondary,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Semantics(
            button: true,
            label: '放映「${album.title}」',
            child: SpringPressable(
              key: ValueKey<String>('theater_album_play_${album.albumId}'),
              onTap: onPlay,
              borderRadius: 999,
              rippleColor: theme.accent,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: album.photos.isNotEmpty
                      ? theme.controlActiveBg
                      : theme.surfaceSecondary,
                ),
                child: Text(
                  '放映',
                  style: ThemeTypography.metaStyle(
                    color: album.photos.isNotEmpty
                        ? theme.controlActiveFg
                        : theme.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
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
