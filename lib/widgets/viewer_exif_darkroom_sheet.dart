import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../utils/cross_timezone_formatter.dart';
import 'photo_date_city_edit_sheet.dart';
import '../models/couple_space_model.dart';
import '../models/voice_note_model.dart';
import '../services/album_library_store.dart';
import '../services/guest_showcase_lock_controller.dart';
import '../services/photo_palette_extractor.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'optical_surface_card.dart';
import 'spring_pressable.dart';

/// 单枚暗房主色色票模型（携带十六进制编码、色调名称与跨模块色系检索键）。
@immutable
class DarkroomColorSwatch {
  const DarkroomColorSwatch({
    required this.color,
    required this.hex,
    required this.label,
    required this.toneKey,
  });

  final Color color;
  final String hex;
  final String label;

  /// 与全局搜图 7 色色系对齐的色调键（如 `sunset_orange` / `coastal_blue` / `forest_green` / `night_indigo` / `snow_white` / `sakura_pink` / `film_brown`）。
  final String toneKey;
}

/// 暗房 5 色主色调提取与色系归类纯工具类（支持单元测试）。
class DarkroomPaletteHelper {
  DarkroomPaletteHelper._();

  /// 从照片已有自适应调色板及可选缓存提取结果稳定生成 5 枚去重主色色票圆点。
  static List<DarkroomColorSwatch> extractFiveSwatches(
    PhotoItem photo, {
    ExtractedPhotoPalette? extractedOverride,
  }) {
    final ExtractedPhotoPalette? cached =
        extractedOverride ?? PhotoPaletteExtractor.cachedFor(photo.assetPath);

    final Color primary = cached != null
        ? _parseHex(cached.primaryHex, photo.primaryAuraColor)
        : photo.primaryAuraColor;
    final Color secondary = cached != null
        ? _parseHex(cached.secondaryHex, photo.secondaryAuraColor)
        : photo.secondaryAuraColor;
    final Color highlight = cached != null
        ? _parseHex(cached.highlightHex, photo.highlightAuraColor)
        : photo.highlightAuraColor;
    final Color ambient = photo.ambientColor;

    // 第 5 色：融合主色与高光色的中性影调，保证 5 枚色票呈现完整暗房色带层次
    final Color midtone = Color.lerp(primary, highlight, 0.52) ?? highlight;

    final List<Color> rawCandidates = <Color>[
      primary,
      secondary,
      highlight,
      midtone,
      ambient,
    ];

    final List<Color> distinct = <Color>[];
    for (final c in rawCandidates) {
      final opaque = c.withValues(alpha: 1.0);
      if (distinct.every((d) => _colorDistance(d, opaque) >= 18.0)) {
        distinct.add(opaque);
      } else {
        // 若某两色过于接近，沿明度/饱和度温和拉阶，保证 5 枚色票均有清晰区分度
        final hsl = HSLColor.fromColor(opaque);
        final shifted = hsl
            .withLightness(
              (hsl.lightness > 0.5 ? hsl.lightness - 0.16 : hsl.lightness + 0.16)
                  .clamp(0.14, 0.90),
            )
            .withSaturation((hsl.saturation + 0.08).clamp(0.12, 0.78))
            .toColor();
        distinct.add(shifted);
      }
    }

    return List<DarkroomColorSwatch>.generate(5, (i) {
      final Color c = distinct[i];
      final ({String toneKey, String label}) classified = classifyColorTone(c);
      return DarkroomColorSwatch(
        color: c,
        hex: toHexString(c),
        label: classified.label,
        toneKey: classified.toneKey,
      );
    }, growable: false);
  }

  /// 将任意颜色稳定归类到全站 7 大莫兰迪/自然主色系，供色票一键联动相似色调搜图。
  static ({String toneKey, String label}) classifyColorTone(Color color) {
    final hsl = HSLColor.fromColor(color.withValues(alpha: 1.0));
    final double h = hsl.hue;
    final double s = hsl.saturation;
    final double l = hsl.lightness;

    if (l >= 0.80 && s <= 0.24) {
      return (toneKey: 'snow_white', label: '雪地纯白');
    }
    if (l <= 0.22 && (s <= 0.28 || (h >= 195 && h <= 275))) {
      return (toneKey: 'night_indigo', label: '夜色深蓝');
    }
    if (s <= 0.18) {
      return l >= 0.58
          ? (toneKey: 'snow_white', label: '雪地纯白')
          : (toneKey: 'film_brown', label: '胶片暖棕');
    }
    if (h >= 325 || h < 12) {
      return l >= 0.56
          ? (toneKey: 'sakura_pink', label: '樱花粉红')
          : (toneKey: 'sunset_orange', label: '日落暖橙');
    }
    if (h >= 12 && h < 48) {
      if (l < 0.42 || s < 0.34) {
        return (toneKey: 'film_brown', label: '胶片暖棕');
      }
      return (toneKey: 'sunset_orange', label: '日落暖橙');
    }
    if (h >= 48 && h < 85) {
      return s < 0.36
          ? (toneKey: 'film_brown', label: '胶片暖棕')
          : (toneKey: 'sunset_orange', label: '日落暖橙');
    }
    if (h >= 85 && h < 172) {
      return (toneKey: 'forest_green', label: '林间青绿');
    }
    if (h >= 172 && h < 238) {
      return l < 0.30
          ? (toneKey: 'night_indigo', label: '夜色深蓝')
          : (toneKey: 'coastal_blue', label: '海岸湛蓝');
    }
    if (h >= 238 && h < 292) {
      return (toneKey: 'night_indigo', label: '夜色深蓝');
    }
    return (toneKey: 'sakura_pink', label: '樱花粉红');
  }

  static String toHexString(Color color) {
    final int r = (color.r * 255.0).round().clamp(0, 255);
    final int g = (color.g * 255.0).round().clamp(0, 255);
    final int b = (color.b * 255.0).round().clamp(0, 255);
    return '#${r.toRadixString(16).padLeft(2, '0')}'
            '${g.toRadixString(16).padLeft(2, '0')}'
            '${b.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  static double _colorDistance(Color a, Color b) {
    final dr = (a.r - b.r) * 255.0;
    final dg = (a.g - b.g) * 255.0;
    final db = (a.b - b.b) * 255.0;
    return dr * dr + dg * dg + db * db;
  }

  static Color _parseHex(String hex, Color fallback) {
    final cleaned = hex.replaceFirst('#', '').trim();
    if (cleaned.length == 6) {
      final parsed = int.tryParse('FF$cleaned', radix: 16);
      if (parsed != null) return Color(parsed);
    }
    return fallback;
  }
}

/// 弹出 V10.0 看图页上滑「EXIF 暗房信息卡」。
Future<void> showViewerExifDarkroomSheet(
  BuildContext context, {
  required LibraryPhotoEntry entry,
  required AdaptivePhotoTheme theme,
  required List<WhisperNote> whispers,
  VoiceNoteAttachment? voiceNote,
  bool hdrActive = true,
  ApplyPhotoDateCity? onApplyDateCity,
  Future<void> Function(DateTime calibratedDateTime)? onCalibrateTakenAt,
  ValueChanged<DarkroomColorSwatch>? onColorSwatchTap,
  VoidCallback? onOpenAlbumTap,
  VoidCallback? onFlipToPostcardTap,
  CoupleSpaceStore? coupleSpaceStore,
  CoupleLibraryBridge? coupleLibraryBridge,
}) {
  V3HapticsBridge.trigger('light_tap');
  return showGalleryModalSheet<void>(
    context: context,
    theme: theme,
    sheetKey: const Key('viewer_exif_darkroom_sheet'),
    maxHeightFactor: 0.86,
    showFloatingClose: false,
    contentPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
    builder: (sheetCtx) {
      return ViewerExifDarkroomSheet(
        entry: entry,
        theme: theme,
        whispers: whispers,
        voiceNote: voiceNote,
        hdrActive: hdrActive,
        embeddedInModalShell: true,
        coupleSpaceStore: coupleSpaceStore,
        coupleLibraryBridge: coupleLibraryBridge,
        onApplyDateCity: onApplyDateCity,
        onCalibrateTakenAt: onCalibrateTakenAt,
        onColorSwatchTap: (swatch) {
          if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
          Navigator.of(sheetCtx).pop();
          onColorSwatchTap?.call(swatch);
        },
        onOpenAlbumTap: onOpenAlbumTap == null
            ? null
            : () {
                if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                Navigator.of(sheetCtx).pop();
                onOpenAlbumTap();
              },
        onFlipToPostcardTap: onFlipToPostcardTap == null
            ? null
            : () {
                if (ModalRoute.of(sheetCtx)?.isCurrent != true) return;
                Navigator.of(sheetCtx).pop();
                onFlipToPostcardTap();
              },
      );
    },
  );
}

/// V10.0 上滑 EXIF 暗房信息卡主体组件：
/// - `WithYouMono` 精密排印拍摄日期（支持一键校准拍摄时间）、离线地名/GPS、尺寸、媒体类型、P3/HDR 色彩徽章；
/// - 所属相册芯片、悄悄话/留声摘要预览；
/// - 5 枚主色色票圆点（点击联动全库相似色调搜图）。
class ViewerExifDarkroomSheet extends StatefulWidget {
  const ViewerExifDarkroomSheet({
    super.key,
    required this.entry,
    required this.theme,
    this.whispers = const <WhisperNote>[],
    this.voiceNote,
    this.hdrActive = true,
    this.embeddedInModalShell = false,
    this.embeddedSpreadMode = false,
    this.onApplyDateCity,
    this.onCalibrateTakenAt,
    this.onColorSwatchTap,
    this.onOpenAlbumTap,
    this.onFlipToPostcardTap,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
  });

  final ApplyPhotoDateCity? onApplyDateCity;
  final LibraryPhotoEntry entry;
  final AdaptivePhotoTheme theme;
  final List<WhisperNote> whispers;
  final VoiceNoteAttachment? voiceNote;
  final bool hdrActive;
  final bool embeddedInModalShell;
  final bool embeddedSpreadMode;
  final Future<void> Function(DateTime calibratedDateTime)? onCalibrateTakenAt;
  final ValueChanged<DarkroomColorSwatch>? onColorSwatchTap;
  final VoidCallback? onOpenAlbumTap;
  final VoidCallback? onFlipToPostcardTap;
  final CoupleSpaceStore? coupleSpaceStore;
  final CoupleLibraryBridge? coupleLibraryBridge;

  @override
  State<ViewerExifDarkroomSheet> createState() =>
      _ViewerExifDarkroomSheetState();
}

class _ViewerExifDarkroomSheetState extends State<ViewerExifDarkroomSheet> {
  late DateTime _displayedDateTime;
  PhotoItem? _committed;

  Future<void> _editDateCity() async {
    final apply = widget.onApplyDateCity;
    if (_calibrating ||
        apply == null ||
        GuestShowcaseLockController.instance.locked ||
        !_isPhotoStillAuthorizedAndPresent()) {
      return;
    }
    final epoch = _guestLockEpoch;
    final authorizationEpoch = _authorizationEpoch;
    final photo = _committed ?? widget.entry.photo;
    final bridge = widget.coupleLibraryBridge;
    final store = widget.coupleSpaceStore ?? bridge?.coupleSpaceStore;
    bool canEdit() =>
        mounted &&
        epoch == _guestLockEpoch &&
        authorizationEpoch == _authorizationEpoch &&
        !GuestShowcaseLockController.instance.locked &&
        widget.entry.photo.id == photo.id &&
        _isPhotoStillAuthorizedAndPresent();
    final updated = await showPhotoDateCityEditSheet(
      context,
      theme: widget.theme,
      photos: [photo],
      onApply: apply,
      canEdit: canEdit,
      accessChanges: Listenable.merge([
        GuestShowcaseLockController.instance,
        if (bridge != null) bridge.libraryStore,
        ?store,
      ]),
    );
    if (!mounted ||
        epoch != _guestLockEpoch ||
        authorizationEpoch != _authorizationEpoch ||
        GuestShowcaseLockController.instance.locked ||
        !_isPhotoStillAuthorizedAndPresent() ||
        widget.entry.photo.id != photo.id ||
        updated == null) {
      return;
    }
    for (final item in updated) {
      if (item.id != photo.id) continue;
      setState(() {
        _committed = item;
        _syncTimeFieldsFromPhoto(item);
      });
      break;
    }
  }

  Widget _editable(Widget child) => widget.onApplyDateCity == null
      ? child
      : GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _editDateCity,
          child: child,
        );

  late String _displayedDateLabel;
  late String _displayedTimeLabel;
  late String? _displayedTimeSource;
  bool _calibrating = false;
  bool _retryingMotion = false;
  int _guestLockEpoch = 0;
  int _authorizationEpoch = 0;

  bool _isPhotoStillAuthorizedAndPresent() {
    final bridge = widget.coupleLibraryBridge;
    if (bridge == null) return true;
    final library = bridge.libraryStore;
    if (!library.isLoaded || library.loadFailed || library.isStorageFrozen) {
      return false;
    }
    final photoId = widget.entry.photo.id;
    if (bridge.isPhotoHiddenForMe(photoId)) return false;
    final album = library.albumById(widget.entry.album.albumId);
    if (album == null) return false;
    final photo = album.photos.where((p) => p.id == photoId).firstOrNull;
    if (photo == null) return false;
    if (!photo.assetPath.startsWith('sync://')) return true;
    final store = widget.coupleSpaceStore ?? bridge.coupleSpaceStore;
    final record = store.mergeEngine.photoForMedia(photoId);
    final sharedAlbum = store.mergeEngine.albumForMedia(album.albumId);
    return store.isPaired &&
        !store.loadFailed &&
        !store.isCurrentDeviceRevoked &&
        !store.isOutboundSyncBlocked &&
        record != null &&
        record.albumId == album.albumId &&
        record.layer == SpaceIsolationLayer.shared &&
        sharedAlbum?.layer == SpaceIsolationLayer.shared &&
        sharedAlbum?.isSealedSurprise == false &&
        record.isVisibleTo(store.myMemberId);
  }

  void _onAuthorizationChanged() {
    if (!mounted) return;
    if (!_isPhotoStillAuthorizedAndPresent()) _authorizationEpoch++;
    setState(() {});
  }

  Widget _guardPicker(Widget? child, int lockEpoch, int authorizationEpoch) {
    final bridge = widget.coupleLibraryBridge;
    final store = widget.coupleSpaceStore ?? bridge?.coupleSpaceStore;
    return ListenableBuilder(
      listenable: Listenable.merge([
        GuestShowcaseLockController.instance,
        if (bridge != null) bridge.libraryStore,
        ?store,
      ]),
      builder: (context, _) {
        if (!mounted ||
            GuestShowcaseLockController.instance.locked ||
            lockEpoch != _guestLockEpoch ||
            authorizationEpoch != _authorizationEpoch ||
            !_isPhotoStillAuthorizedAndPresent()) {
          return const SizedBox.shrink();
        }
        return child ?? const SizedBox.shrink();
      },
    );
  }

  void _attachAuthorizationListeners(ViewerExifDarkroomSheet target) {
    target.coupleLibraryBridge?.libraryStore.addListener(_onAuthorizationChanged);
    (target.coupleSpaceStore ?? target.coupleLibraryBridge?.coupleSpaceStore)
        ?.addListener(_onAuthorizationChanged);
  }

  void _detachAuthorizationListeners(ViewerExifDarkroomSheet target) {
    target.coupleLibraryBridge?.libraryStore.removeListener(_onAuthorizationChanged);
    (target.coupleSpaceStore ?? target.coupleLibraryBridge?.coupleSpaceStore)
        ?.removeListener(_onAuthorizationChanged);
  }

  void _onGuestLockChanged() {
    if (!mounted) return;
    _guestLockEpoch++;
    if (GuestShowcaseLockController.instance.locked) {
      _retryingMotion = false;
    } else {
      final latest = widget.coupleLibraryBridge?.libraryStore
          .albumById(widget.entry.album.albumId)
          ?.photos
          .where((p) => p.id == widget.entry.photo.id)
          .firstOrNull;
      if (latest != null) {
        _committed = latest;
        _syncTimeFieldsFromPhoto(latest);
      }
    }
    setState(() {});
  }

  Future<void> _handleRetrySyncedMotion(PhotoItem photo) async {
    final bridge = widget.coupleLibraryBridge;
    if (bridge == null ||
        _retryingMotion ||
        GuestShowcaseLockController.instance.locked) {
      return;
    }
    final epoch = _guestLockEpoch;
    final photoId = photo.id;
    setState(() => _retryingMotion = true);
    try {
      final result = await bridge.retrySyncedMotionForPhoto(photoId);
      if (!mounted ||
          epoch != _guestLockEpoch ||
          GuestShowcaseLockController.instance.locked ||
          !_isPhotoStillAuthorizedAndPresent() ||
          widget.entry.photo.id != photoId) {
        return;
      }
      final refreshed = bridge.libraryStore
          .albumById(widget.entry.album.albumId)
          ?.photos
          .where((p) => p.id == photoId)
          .firstOrNull;
      if (refreshed != null) {
        setState(() {
          _committed = refreshed;
          _syncTimeFieldsFromPhoto(refreshed);
        });
      }
      GlassToast.show(
        context,
        result.message,
        theme: widget.theme,
        icon: result.isReady
            ? Icons.check_circle_outline_rounded
            : Icons.info_outline_rounded,
      );
    } finally {
      if (mounted && epoch == _guestLockEpoch) {
        setState(() => _retryingMotion = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _syncTimeFieldsFromPhoto(widget.entry.photo);
    GuestShowcaseLockController.instance.addListener(_onGuestLockChanged);
    _attachAuthorizationListeners(widget);
  }

  @override
  void dispose() {
    GuestShowcaseLockController.instance.removeListener(_onGuestLockChanged);
    _detachAuthorizationListeners(widget);
    super.dispose();
  }

  static final DateTime _minCalendarDate = DateTime(1990, 1, 1);
  static final DateTime _maxCalendarDate = DateTime(2100, 12, 31);

  static DateTime _clampCalendarDate(DateTime dt) {
    if (dt.isBefore(_minCalendarDate)) return _minCalendarDate;
    if (dt.isAfter(_maxCalendarDate)) return _maxCalendarDate;
    return dt;
  }

  @override
  void didUpdateWidget(covariant ViewerExifDarkroomSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.coupleLibraryBridge != widget.coupleLibraryBridge ||
        oldWidget.coupleSpaceStore != widget.coupleSpaceStore) {
      _detachAuthorizationListeners(oldWidget);
      _attachAuthorizationListeners(widget);
    }
    final PhotoItem oldPhoto = oldWidget.entry.photo;
    final PhotoItem nextPhoto = widget.entry.photo;
    if (oldPhoto != nextPhoto) {
      _committed = null;
      _syncTimeFieldsFromPhoto(nextPhoto);
    }
  }

  Future<bool>? _motionAvailability;

  void _syncTimeFieldsFromPhoto(PhotoItem photo) {
    _motionAvailability = photo.hasLocalMotionVideo && photo.assetPath.startsWith('sync://')
        ? AlbumLibraryStore.hasMotionFile(photo.motionVideoPath)
        : null;
    final int ms = photo.effectiveTakenAtMs;
    if (ms > 0) {
      _displayedDateTime = DateTime.fromMillisecondsSinceEpoch(ms);
    } else {
      _displayedDateTime = _parseFallbackDate(photo.dateLabel, photo.timeLabel);
    }
    _displayedDateLabel = photo.dateLabel.trim().isNotEmpty
        ? photo.dateLabel.trim()
        : _formatDate(_displayedDateTime);
    _displayedTimeLabel = photo.timeLabel.trim().isNotEmpty
        ? photo.timeLabel.trim()
        : _formatTime(_displayedDateTime);
    _displayedTimeSource = photo.takenTimeSource;
  }

  static DateTime _parseFallbackDate(String dateLabel, String timeLabel) {
    final parts = dateLabel.split(RegExp(r'[.\-/]'));
    final now = DateTime.now();
    final int y = parts.isNotEmpty ? (int.tryParse(parts[0]) ?? now.year) : now.year;
    final int m = parts.length > 1 ? (int.tryParse(parts[1]) ?? now.month) : now.month;
    final int d = parts.length > 2 ? (int.tryParse(parts[2]) ?? now.day) : now.day;
    final tParts = timeLabel.split(':');
    final int hh = tParts.isNotEmpty ? (int.tryParse(tParts[0]) ?? 12) : 12;
    final int mm = tParts.length > 1 ? (int.tryParse(tParts[1]) ?? 0) : 0;
    final int safeYear = y.clamp(1990, 2100);
    final int safeMonth = m.clamp(1, 12);
    final int maxDayInMonth = DateTime(safeYear, safeMonth + 1, 0).day;
    return DateTime(
      safeYear,
      safeMonth,
      d.clamp(1, maxDayInMonth),
      hh.clamp(0, 23),
      mm.clamp(0, 59),
    );
  }

  static String _formatDate(DateTime dt) =>
      '${dt.year.toString().padLeft(4, '0')}.'
      '${dt.month.toString().padLeft(2, '0')}.'
      '${dt.day.toString().padLeft(2, '0')}';

  static String _formatTime(DateTime dt) =>
      '${dt.hour.toString().padLeft(2, '0')}:'
      '${dt.minute.toString().padLeft(2, '0')}';

  Future<void> _handleCalibrateTime() async {
    final onCalibrate = widget.onCalibrateTakenAt;
    if (_calibrating ||
        onCalibrate == null ||
        GuestShowcaseLockController.instance.locked ||
        !_isPhotoStillAuthorizedAndPresent()) {
      return;
    }
    final epoch = _guestLockEpoch;
    final authorizationEpoch = _authorizationEpoch;
    final String targetPhotoId = widget.entry.photo.id;
    final DateTime initialDateTime = _displayedDateTime;
    final DateTime clampedInitialDate = _clampCalendarDate(initialDateTime);
    V3HapticsBridge.trigger('light_tap');
    setState(() => _calibrating = true);
    try {
      final DateTime? pickedDate = await showDatePicker(
        context: context,
        initialDate: clampedInitialDate,
        firstDate: _minCalendarDate,
        lastDate: _maxCalendarDate,
        confirmText: '下一步',
        cancelText: '取消',
        builder: (context, child) =>
            _guardPicker(child, epoch, authorizationEpoch),
      );
      if (!mounted ||
          epoch != _guestLockEpoch ||
          authorizationEpoch != _authorizationEpoch ||
          GuestShowcaseLockController.instance.locked ||
          !_isPhotoStillAuthorizedAndPresent() ||
          pickedDate == null ||
          widget.entry.photo.id != targetPhotoId) {
        return;
      }
      final TimeOfDay? pickedTime = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(initialDateTime),
        confirmText: '校准保存',
        cancelText: '跳过时间',
        builder: (context, child) =>
            _guardPicker(child, epoch, authorizationEpoch),
      );
      if (!mounted ||
          epoch != _guestLockEpoch ||
          authorizationEpoch != _authorizationEpoch ||
          GuestShowcaseLockController.instance.locked ||
          !_isPhotoStillAuthorizedAndPresent() ||
          widget.entry.photo.id != targetPhotoId) {
        return;
      }
      final DateTime nextDt = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime?.hour ?? initialDateTime.hour,
        pickedTime?.minute ?? initialDateTime.minute,
      );
      await onCalibrate(nextDt);
      if (!mounted ||
          epoch != _guestLockEpoch ||
          authorizationEpoch != _authorizationEpoch ||
          GuestShowcaseLockController.instance.locked ||
          !_isPhotoStillAuthorizedAndPresent() ||
          widget.entry.photo.id != targetPhotoId) {
        return;
      }
      setState(() {
        _displayedDateTime = nextDt;
        _displayedDateLabel = _formatDate(nextDt);
        _displayedTimeLabel = _formatTime(nextDt);
        _displayedTimeSource = 'manual';
      });
    } catch (_) {
      if (mounted &&
          epoch == _guestLockEpoch &&
          !GuestShowcaseLockController.instance.locked) {
        GlassToast.show(
          context,
          '校准拍摄时间失败，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _calibrating = false);
      }
    }
  }

  String _formatFileSize(int? bytes) {
    if (bytes == null || bytes <= 0) return '大小未知';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).round()} KB';
    }
    return '$bytes B';
  }

  static String _formatEvidenceClock(int epochMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    String pad(int v) => v.toString().padLeft(2, '0');
    return '${pad(dt.month)}-${pad(dt.day)} ${pad(dt.hour)}:${pad(dt.minute)}';
  }

  Widget _buildSyncAndResidencyCard(
    PhotoItem photo,
    AdaptivePhotoTheme theme,
    Color blockSurface,
    bool? hasMotion,
  ) {
    final bool isSyncRef = photo.assetPath.startsWith('sync://');
    final String localOriginalText = isSyncRef
        ? '同步占位（尚未下载本机原图）'
        : photo.isLocalFile
        ? '本机原图可用 · ${_formatFileSize(photo.fileSizeBytes)}'
        : '应用内置样例 · ${_formatFileSize(photo.fileSizeBytes)}';
    final String liveStatusText = !photo.isLivePhoto
        ? '静态照片（无实况视频）'
        : hasMotion == null
        ? '正在检查实况视频…'
        : hasMotion
        ? '实况照片（本机含动态视频）'
        : '实况照片（动态视频待本地获取）';

    String? deliveryStatusText;
    Color deliveryColor = theme.textSecondary;
    final deviceLines = <String>[];
    var canReceiverRetryMotion = false;
    final store = widget.coupleSpaceStore;
    final bridge = widget.coupleLibraryBridge;
    if (store != null &&
        store.isPaired &&
        !store.isCurrentDeviceRevoked &&
        !store.isOutboundSyncBlocked) {
      final canonical = store.mergeEngine.resolveCanonicalPhotoId(photo.id);
      final record = store.mergeEngine.photoForMedia(canonical);
      final bool isSharedHere =
          record != null &&
          record.albumId == widget.entry.album.albumId &&
          record.layer == SpaceIsolationLayer.shared &&
          record.isVisibleTo(store.myMemberId);
      if (isSharedHere) {
        canReceiverRetryMotion =
            bridge != null &&
            isSyncRef &&
            photo.isLivePhoto &&
            hasMotion == false &&
            record.isMotionPhoto &&
            !record.isTrashed &&
            store.mergeEngine.albumForMedia(record.albumId)?.isSealedSurprise ==
                false;
        if (bridge != null) {
          final summary = bridge.resolvePhotoDeliverySummary(canonical);
          final labels = resolvePartnerDeviceLabels(store);
          if (summary.unionFullySaved) {
            final ts = summary.unionLatestConfirmedAtMs;
            deliveryStatusText = ts != null
                ? '对方已保存（核对时间 ${_formatEvidenceClock(ts)}，仅反映当时状态）'
                : '对方已保存（仅反映核对当时状态）';
            deliveryColor = theme.successColor;
          } else if (summary.unionHasOriginalPendingMotion) {
            final origTs = summary.latestOriginalAtMs;
            deliveryStatusText = origTs != null
                ? '原图已保存（${_formatEvidenceClock(origTs)}），实况视频待确认（对方可在照片详情重新获取实况）'
                : '原图已保存，实况视频待确认（对方可在照片详情重新获取实况）';
            deliveryColor = theme.amberInk;
          } else {
            deliveryStatusText = '已共享 · 暂未收到对方保存确认回执';
            deliveryColor = theme.textSecondary;
          }
          if (labels.length > 1) {
            for (final d in labels) {
              final ev = summary.perDevice[d.deviceId];
              final String stateText;
              if (ev != null && ev.fullySaved) {
                final ts = ev.latestConfirmedAtMs;
                stateText = ts != null
                    ? '曾完整确认（${_formatEvidenceClock(ts)}）'
                    : '曾完整确认';
              } else if (ev != null &&
                  ev.originalAtMs != null &&
                  ev.requiresMotion &&
                  ev.motionAtMs == null) {
                stateText = '原图已确认，实况待确认';
              } else {
                stateText = '暂未确认';
              }
              deviceLines.add('${d.displayLabel}：$stateText');
            }
          }
        } else {
          deliveryStatusText = '已共享 · 暂未收到对方保存确认回执';
          deliveryColor = theme.textSecondary;
        }
      }
    }

    return OpticalSurfaceCard(
      key: const Key('viewer_exif_sync_delivery_card'),
      theme: theme,
      color: blockSurface,
      borderRadius: 16,
      compact: true,
      suppressShadow: true,
      padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            '原图与发送确认状态',
            style: ThemeTypography.metaStyle(
              color: theme.textPrimary,
              fontSize: 12.2,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '原图：$localOriginalText',
            key: const Key('viewer_exif_local_original_status'),
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '实况：$liveStatusText',
            key: const Key('viewer_exif_live_status'),
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
            ),
          ),
          if (canReceiverRetryMotion) ...<Widget>[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: SpringPressable(
                key: const Key('viewer_exif_retry_motion_btn'),
                onTap: _retryingMotion
                    ? null
                    : () => unawaited(_handleRetrySyncedMotion(photo)),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: theme.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    _retryingMotion ? '正在获取实况…' : '重试获取实况',
                    style: ThemeTypography.metaStyle(
                      color: theme.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
          if (deliveryStatusText != null) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              '对方保存：$deliveryStatusText',
              key: const Key('viewer_exif_peer_delivery_status'),
              style: ThemeTypography.editorialCaptionStyle(
                color: deliveryColor,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              '仅核对原图和所需实况视频，不含独立留声',
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.textSecondary,
                fontSize: 11,
              ),
            ),
            for (final line in deviceLines) ...<Widget>[
              const SizedBox(height: 2),
              Text(
                line,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 11.2,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  String _dimensionText(PhotoItem photo) {
    final int? w = photo.motionWidth;
    final int? h = photo.motionHeight;
    if (w != null && h != null && w > 0 && h > 0) {
      final int rot = (photo.motionRotation ?? 0) % 360;
      if (rot == 90 || rot == 270) {
        return '$h × $w px';
      }
      return '$w × $h px';
    }
    return switch (photo.aspectHint) {
      'landscape' => '横幅 · 4:3',
      'square' => '方幅 · 1:1',
      _ => '竖幅 · 3:4',
    };
  }

  String _mediaTypeLabel(PhotoItem photo) {
    if (photo.isLivePhoto) {
      final int? dur = photo.motionDurationMs;
      if (dur != null && dur > 0) {
        return '实况 LIVE · ${(dur / 1000).toStringAsFixed(1)}s';
      }
      return '实况 LIVE';
    }
    if (photo.resolvedMediaType == PhotoMediaType.animatedGif) {
      return '动图 GIF';
    }
    if (photo.resolvedMediaType == PhotoMediaType.animatedWebp) {
      return '动态 WebP';
    }
    if (photo.resolvedMediaType == PhotoMediaType.animatedPng) {
      return '动态 APNG';
    }
    return '静态影像';
  }

  String _locationHeadline(PhotoItem photo) {
    final List<String> parts = <String>[];
    final province = photo.resolvedProvince?.trim();
    final city = photo.resolvedCity?.trim();
    final loc = photo.location.trim();
    if (province != null && province.isNotEmpty) {
      parts.add(province);
    }
    if (city != null && city.isNotEmpty && !parts.contains(city)) {
      parts.add(city);
    }
    if (loc.isNotEmpty && !parts.contains(loc)) {
      parts.add(loc);
    }
    return parts.isEmpty ? '离线珍藏 · 未标注地点' : parts.join(' · ');
  }

  String _timeSourceLabel(String? source) {
    return switch (source) {
      'exif' => 'EXIF 原始快门',
      'media_store' => '系统媒体记录',
      'manual' => '已手动校准',
      'unknown' => '时间待校准',
      _ => '离线记录',
    };
  }

  @override
  Widget build(BuildContext context) {
    if (GuestShowcaseLockController.instance.locked ||
        !_isPhotoStillAuthorizedAndPresent()) {
      return const SizedBox.shrink();
    }
    final theme = widget.theme;
    final photo = _committed ?? widget.entry.photo;
    final clock = photo.dateLabel.trim() == _displayedDateLabel &&
            photo.timeLabel.trim() == _displayedTimeLabel
        ? CrossTimezoneFormatter.format(photo)
        : _displayedTimeLabel;
    final album = widget.entry.album;
    final Size screenSize = MediaQuery.sizeOf(context);
    final double bottomPadding = MediaQuery.paddingOf(context).bottom;
    final bool compact = screenSize.width <= 350;
    final bool spreadEmbedded = widget.embeddedSpreadMode;
    final bool hideDragHandle = widget.embeddedInModalShell || spreadEmbedded;
    final Color blockSurface = spreadEmbedded
        ? theme.surfaceSecondary.withValues(alpha: theme.isLight ? 0.68 : 0.72)
        : theme.cardSurfaceBg;
    final double availableH = math.max(
      180.0,
      screenSize.height - bottomPadding - 24.0,
    );
    final double upperH = math.min(680.0, availableH);
    final double lowerH = math.min(320.0, upperH);
    final double maxH = (screenSize.height * 0.84).clamp(lowerH, upperH);
    final List<DarkroomColorSwatch> swatches =
        DarkroomPaletteHelper.extractFiveSwatches(photo);

    final String gpsText = photo.hasGpsCoordinates
        ? '${photo.latitude!.abs().toStringAsFixed(4)}°${photo.latitude! >= 0 ? 'N' : 'S'} · '
              '${photo.longitude!.abs().toStringAsFixed(4)}°${photo.longitude! >= 0 ? 'E' : 'W'}'
        : '';

    final Widget scrollContent = SingleChildScrollView(
      physics: const BouncingScrollPhysics(),
      padding: spreadEmbedded
          ? EdgeInsets.fromLTRB(18, 12, 18, bottomPadding + 24)
          : EdgeInsets.zero,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (!hideDragHandle) ...<Widget>[
            // 顶部抓手
            Center(
              child: Container(
                width: 36,
                height: 3.5,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(99),
                  color: theme.textSecondary.withValues(alpha: 0.34),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],

          // 标题行 + 广色域/HDR 徽章
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '暗房参数 · EXIF',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: theme.textPrimary,
                        fontSize: compact ? 15.5 : 16.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      photo.displayExifTag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.accent,
                        fontSize: 11.2,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              _ColorSpaceBadge(
                key: const Key('darkroom_color_space_badge'),
                label: widget.hdrActive ? 'P3 · HDR' : 'Display P3',
                theme: theme,
              ),
            ],
          ),
          const SizedBox(height: 14),

          // 1. 拍摄时间（单空格 14.2sp + FittedBox 绝不截断 + 精巧校准时间钮）
          LayoutBuilder(
            builder: (context, box) {
              final bool narrowTimeBar = box.maxWidth <= 300.0;
              return OpticalSurfaceCard(
                theme: theme,
                color: blockSurface,
                borderRadius: 16,
                compact: true,
                suppressShadow: true,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.schedule_rounded,
                      size: 17,
                      color: theme.accent,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Align(
                            alignment: Alignment.centerLeft,
                            child: _editable(
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                alignment: Alignment.centerLeft,
                                child: Text(
                                  '$_displayedDateLabel $clock',
                                  key: const Key('darkroom_taken_at_text'),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: ThemeTypography.numeralStyle(
                                    color: theme.textPrimary,
                                    fontSize: compact ? 13.5 : 14.2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            _timeSourceLabel(_displayedTimeSource),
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
                    if (widget.onCalibrateTakenAt != null) ...<Widget>[
                      const SizedBox(width: 8),
                      Semantics(
                        button: true,
                        enabled: !_calibrating,
                        excludeSemantics: true,
                        label: _calibrating ? '正在校准拍摄时间' : '校准拍摄时间',
                        child: SpringPressable(
                          key: const Key('darkroom_calibrate_time_btn'),
                          onTap: _calibrating
                              ? null
                              : () => unawaited(_handleCalibrateTime()),
                          borderRadius: 999,
                          rippleColor: theme.accent,
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            child: Center(
                              widthFactor: 1.0,
                              child: Container(
                                alignment: Alignment.center,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.accent.withValues(
                                    alpha: theme.isLight ? 0.12 : 0.22,
                                  ),
                                  border: Border.all(
                                    color: theme.accent.withValues(alpha: 0.35),
                                    width: 0.65,
                                  ),
                                ),
                                child: Text(
                                  _calibrating
                                      ? '保存中…'
                                      : (narrowTimeBar ? '校准' : '校准时间'),
                                  maxLines: 1,
                                  softWrap: false,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 11.2,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 10),

          // 2. 离线地名 + 规格矩阵（IntrinsicHeight 严格等高 + 副值双行不截断）
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(
                  child: _editable(
                    _DarkroomMetricTile(
                      theme: theme,
                      cardColor: blockSurface,
                      icon: Icons.place_outlined,
                      title: '离线地名',
                      value: _locationHeadline(photo),
                      subValue: gpsText.isNotEmpty
                          ? gpsText
                          : (photo.weatherTag.trim().isNotEmpty
                                ? photo.weatherTag.trim()
                                : null),
                      monoSubValue: gpsText.isNotEmpty,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _DarkroomMetricTile(
                    theme: theme,
                    cardColor: blockSurface,
                    icon: Icons.aspect_ratio_rounded,
                    title: '画幅与规格',
                    value: _dimensionText(photo),
                    subValue:
                        '${_mediaTypeLabel(photo)} · ${_formatFileSize(photo.fileSizeBytes)}',
                    monoValue: true,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_motionAvailability == null)
            _buildSyncAndResidencyCard(photo, theme, blockSurface, photo.hasLocalMotionVideo)
          else
            FutureBuilder<bool>(
              future: _motionAvailability,
              builder: (_, snapshot) => _buildSyncAndResidencyCard(
                photo, theme, blockSurface,
                snapshot.connectionState == ConnectionState.done ? snapshot.data : null,
              ),
            ),
          const SizedBox(height: 12),

          // 3. 5 枚主色色票圆点（点击联动相似色调搜图）
          OpticalSurfaceCard(
            theme: theme,
            color: blockSurface,
            borderRadius: 16,
            compact: true,
            suppressShadow: true,
            padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '画面五色色票',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 12.2,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '轻点按同色调搜图',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 10.8,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    for (int i = 0; i < swatches.length; i++)
                      Expanded(
                        child: _ColorSwatchDot(
                          key: ValueKey<String>('darkroom_swatch_$i'),
                          swatch: swatches[i],
                          theme: theme,
                          compact: compact,
                          onTap: widget.onColorSwatchTap == null
                              ? null
                              : () {
                                  V3HapticsBridge.trigger('light_tap');
                                  widget.onColorSwatchTap!(swatches[i]);
                                },
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),

          // 4. 所属相册芯片 + 悄悄话/留声摘要预览
          Row(
            children: <Widget>[
              Flexible(
                child: Semantics(
                  button: widget.onOpenAlbumTap != null,
                  enabled: widget.onOpenAlbumTap != null,
                  excludeSemantics: true,
                  label: album.category.trim().isNotEmpty
                      ? '所属相册：${album.title}，分类 ${album.category.trim()}'
                      : '所属相册：${album.title}',
                  child: GestureDetector(
                    key: const Key('darkroom_album_chip'),
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onOpenAlbumTap,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        widthFactor: 1.0,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 11,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: blockSurface,
                            border: Border.all(
                              color: theme.cardBorderColor,
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.photo_album_outlined,
                                size: 14,
                                color: theme.accent,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                flex: 3,
                                child: Text(
                                  album.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.metaStyle(
                                    color: theme.textPrimary,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                  ),
                                ),
                              ),
                              if (album.category.trim().isNotEmpty) ...<Widget>[
                                const SizedBox(width: 5),
                                Flexible(
                                  flex: 2,
                                  child: Text(
                                    '· ${album.category.trim()}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (widget.voiceNote != null) ...<Widget>[
                const SizedBox(width: 8),
                Container(
                  key: const Key('darkroom_voice_chip'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.accent.withValues(
                      alpha: theme.isLight ? 0.10 : 0.18,
                    ),
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.30),
                      width: 0.65,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.graphic_eq_rounded,
                        size: 14,
                        color: theme.accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '留声 ${widget.voiceNote!.formattedDuration}',
                        style: ThemeTypography.monoMetaStyle(
                          color: theme.accent,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),

          if (widget.whispers.isNotEmpty ||
              widget.onFlipToPostcardTap != null) ...<Widget>[
            const SizedBox(height: 10),
            OpticalSurfaceCard(
              theme: theme,
              color: blockSurface,
              borderRadius: 16,
              compact: true,
              suppressShadow: true,
              padding: const EdgeInsets.fromLTRB(13, 10, 13, 10),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          widget.whispers.isNotEmpty
                              ? '悄悄话（${widget.whispers.length}）'
                              : '明信片背面 · 悄悄话与留声',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          widget.whispers.isNotEmpty
                              ? '“${widget.whispers.first.text}”'
                              : '翻至背面写下一句悄悄话或录一段留声',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.bodyStyle(
                            color: theme.textPrimary,
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (widget.onFlipToPostcardTap != null) ...<Widget>[
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      enabled: true,
                      excludeSemantics: true,
                      label: '翻至明信片背面',
                      child: SpringPressable(
                        key: const Key('darkroom_flip_postcard_btn'),
                        onTap: widget.onFlipToPostcardTap,
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          child: Center(
                            widthFactor: 1.0,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.controlActiveBg,
                              ),
                              child: Text(
                                '翻面',
                                style: ThemeTypography.metaStyle(
                                  color: theme.controlActiveFg,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );

    if (spreadEmbedded) {
      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: compact ? 1.2 : 1.3,
        child: Material(
          key: const Key('viewer_exif_darkroom_sheet'),
          type: MaterialType.transparency,
          child: scrollContent,
        ),
      );
    }

    if (widget.embeddedInModalShell) {
      return MediaQuery.withClampedTextScaling(
        maxScaleFactor: compact ? 1.2 : 1.3,
        child: scrollContent,
      );
    }

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: compact ? 1.2 : 1.3,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 10 : 14,
          0,
          compact ? 10 : 14,
          bottomPadding + 10,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH, maxWidth: 540),
          child: OpticalSurfaceCard(
            key: const Key('viewer_exif_darkroom_sheet'),
            theme: theme,
            color: theme.paperFrameBg,
            borderRadius: 24,
            elevation: 1.2,
            padding: EdgeInsets.fromLTRB(
              compact ? 14 : 18,
              10,
              compact ? 14 : 18,
              16,
            ),
            child: Material(
              type: MaterialType.transparency,
              child: scrollContent,
            ),
          ),
        ),
      ),
    );
  }
}

class _ColorSpaceBadge extends StatelessWidget {
  const _ColorSpaceBadge({
    super.key,
    required this.label,
    required this.theme,
  });

  final String label;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: theme.accent.withValues(alpha: theme.isLight ? 0.12 : 0.22),
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.36),
          width: 0.65,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        style: ThemeTypography.monoMetaStyle(
          color: theme.accent,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class _DarkroomMetricTile extends StatelessWidget {
  const _DarkroomMetricTile({
    required this.theme,
    required this.icon,
    required this.title,
    required this.value,
    this.cardColor,
    this.subValue,
    this.monoValue = false,
    this.monoSubValue = false,
  });

  final AdaptivePhotoTheme theme;
  final Color? cardColor;
  final IconData icon;
  final String title;
  final String value;
  final String? subValue;
  final bool monoValue;
  final bool monoSubValue;

  @override
  Widget build(BuildContext context) {
    return OpticalSurfaceCard(
      theme: theme,
      color: cardColor ?? theme.cardSurfaceBg,
      borderRadius: 16,
      compact: true,
      suppressShadow: true,
      padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 13.5, color: theme.accent),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: 10.8,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: monoValue
                ? ThemeTypography.monoMetaStyle(
                    color: theme.textPrimary,
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                  )
                : ThemeTypography.bodyStyle(
                    color: theme.textPrimary,
                    fontSize: 12.6,
                    fontWeight: FontWeight.w600,
                    height: 1.25,
                  ),
          ),
          if (subValue != null && subValue!.trim().isNotEmpty) ...<Widget>[
            const SizedBox(height: 3),
            Text(
              subValue!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: monoSubValue
                  ? ThemeTypography.monoMetaStyle(
                      color: theme.textSecondary,
                      fontSize: 10,
                      height: 1.3,
                    )
                  : ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 10.5,
                      height: 1.3,
                    ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ColorSwatchDot extends StatelessWidget {
  const _ColorSwatchDot({
    super.key,
    required this.swatch,
    required this.theme,
    required this.compact,
    this.onTap,
  });

  final DarkroomColorSwatch swatch;
  final AdaptivePhotoTheme theme;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final double dotSize = compact ? 28.0 : 32.0;
    return Semantics(
      button: onTap != null,
      excludeSemantics: true,
      label: '主色色票 ${swatch.label} ${swatch.hex}，轻点按相似色调搜图',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2, horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              AnimatedContainer(
                duration: AppMotion.reduceMotionOf(context)
                    ? Duration.zero
                    : AppMotion.quickSwitch,
                width: dotSize,
                height: dotSize,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: swatch.color,
                  border: Border.all(
                    color: theme.isLight
                        ? Colors.black.withValues(alpha: 0.14)
                        : Colors.white.withValues(alpha: 0.24),
                    width: 0.8,
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: swatch.color.withValues(alpha: 0.26),
                      blurRadius: 6,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  swatch.hex,
                  maxLines: 1,
                  softWrap: false,
                  style: ThemeTypography.monoMetaStyle(
                    color: theme.textSecondary,
                    fontSize: compact ? 8.8 : 9.4,
                    letterSpacing: 0.1,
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
