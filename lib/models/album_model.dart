import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../utils/photo_metadata_override_helper.dart';
import '../utils/photo_edit_fields.dart';
import 'text_highlight_span.dart';
import 'vision_cluster_model.dart';

class AuraPalette {
  const AuraPalette({
    required this.primary,
    required this.secondary,
    required this.highlight,
  });

  final Color primary;
  final Color secondary;
  final Color highlight;

  factory AuraPalette.velvetSafe({
    required Color primary,
    required Color secondary,
    required Color highlight,
  }) {
    Color safe(Color color) {
      final opaque = color.withValues(alpha: 1);
      final hsl = HSLColor.fromColor(opaque);
      if (hsl.saturation >= 0.18 &&
          hsl.saturation <= 0.52 &&
          hsl.lightness >= 0.16 &&
          hsl.lightness <= 0.28) {
        return opaque;
      }
      // Leave room for the 8-bit RGB rounding in HSLColor.toColor().
      return hsl
          .withSaturation(hsl.saturation.clamp(0.20, 0.50))
          .withLightness(hsl.lightness.clamp(0.164, 0.276))
          .toColor();
    }

    return AuraPalette(
      primary: safe(primary),
      secondary: safe(secondary),
      highlight: highlight,
    );
  }

  static AuraPalette lerp(AuraPalette a, AuraPalette b, double t) {
    final value = t.isNaN ? 0.0 : t.clamp(0.0, 1.0);
    return AuraPalette(
      primary: Color.lerp(a.primary, b.primary, value)!,
      secondary: Color.lerp(a.secondary, b.secondary, value)!,
      highlight: Color.lerp(a.highlight, b.highlight, value)!,
    );
  }
}

/// 背面相纸上的单条双人悄悄话模型。
@immutable
class WhisperNote {
  const WhisperNote({
    required this.author,
    required this.text,
    required this.timeLabel,
    this.isUserCreated = false,
    this.highlights = const <TextHighlightSpan>[],
    this.noteId = '',
  });

  final String author;
  final String text;
  final String timeLabel;
  final bool isUserCreated;
  final List<TextHighlightSpan> highlights;

  /// V11.3 稳定唯一键（新建悄悄话自动赋唯一 ID 防同分钟重名碰撞，老数据默认空串向后兼容）。
  final String noteId;

  WhisperNote copyWith({
    String? author,
    String? text,
    String? timeLabel,
    bool? isUserCreated,
    List<TextHighlightSpan>? highlights,
    String? noteId,
  }) {
    final nextText = text ?? this.text;
    final List<TextHighlightSpan> nextHighlights;
    if (highlights != null) {
      nextHighlights = TextHighlightSpan.normalizeForText(highlights, nextText);
    } else if (text != null && text != this.text) {
      nextHighlights = TextHighlightSpan.normalizeForText(
        this.highlights,
        nextText,
      );
    } else {
      nextHighlights = this.highlights;
    }
    return WhisperNote(
      author: author ?? this.author,
      text: nextText,
      timeLabel: timeLabel ?? this.timeLabel,
      isUserCreated: isUserCreated ?? this.isUserCreated,
      highlights: nextHighlights,
      noteId: noteId ?? this.noteId,
    );
  }

  factory WhisperNote.fromJson(Map<String, dynamic> json) {
    final rawAuthor = json['author'];
    final rawText = json['text'];
    final rawTimeLabel = json['timeLabel'];
    final rawNoteId = json['noteId'];
    final parsedText = rawText is String ? rawText : '';
    return WhisperNote(
      author: rawAuthor is String ? rawAuthor : '我',
      text: parsedText,
      timeLabel: rawTimeLabel is String ? rawTimeLabel : '',
      isUserCreated: json['isUserCreated'] == true,
      highlights: TextHighlightSpan.parseList(
        json['highlights'],
        text: parsedText,
      ),
      noteId: rawNoteId is String ? rawNoteId.trim() : '',
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'author': author,
    'text': text,
    'timeLabel': timeLabel,
    'isUserCreated': isUserCreated,
    if (noteId.trim().isNotEmpty) 'noteId': noteId.trim(),
    if (highlights.isNotEmpty)
      'highlights': highlights.map((h) => h.toJson()).toList(growable: false),
  };

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is WhisperNote &&
            other.author == author &&
            other.text == text &&
            other.timeLabel == timeLabel &&
            other.isUserCreated == isUserCreated &&
            other.noteId == noteId &&
            listEquals(other.highlights, highlights));
  }

  @override
  int get hashCode => Object.hash(
    author,
    text,
    timeLabel,
    isUserCreated,
    noteId,
    Object.hashAll(highlights),
  );
}

/// 照片媒体类型（兼容静态照片、实况动态照片与多帧动图）。
enum PhotoMediaType {
  still('still'),
  motionPhoto('motion_photo'),
  animatedGif('animated_gif'),
  animatedWebp('animated_webp'),
  animatedPng('animated_png');

  const PhotoMediaType(this.storageValue);
  final String storageValue;

  static PhotoMediaType fromStorage(String? raw) => switch (raw?.trim()) {
    'motion_photo' => PhotoMediaType.motionPhoto,
    'animated_gif' => PhotoMediaType.animatedGif,
    'animated_webp' => PhotoMediaType.animatedWebp,
    'animated_png' => PhotoMediaType.animatedPng,
    _ => PhotoMediaType.still,
  };
}

/// 单张照片条目模型（兼容内置示例资源与用户本地导入/拍摄照片）。
class PhotoItem {
  const PhotoItem({
    required this.id,
    required this.assetPath,
    required this.timeLabel,
    required this.caption,
    required this.aspectHint,
    this.chapterIndex = 0,
    this.chapterTag = '',
    this.chapterNote = '',
    this.location = '海边',
    this.weatherTag = '微风',
    this.ambientHex = '#F4EFE8',
    this.primaryAuraHex = '#1F1C19',
    this.secondaryAuraHex = '#26201E',
    this.highlightAuraHex = '#DDA8B3',
    this.exifTag = '35mm · Film',
    this.initialHearts = 1,
    this.presetWhispers = const <WhisperNote>[],
    this.dateLabel = '2026.09.19',
    this.createdAtMs = 0,
    this.takenAtMs,
    this.takenTimeSource,
    this.exifSummary,
    this.isLightTone,
    this.mediaType,
    this.motionVideoPath,
    this.motionDurationMs,
    this.hasMotionAudio,
    this.sha256,
    this.dHash,
    this.paletteVersion = 1,
    this.motionWidth,
    this.motionHeight,
    this.motionRotation,
    this.fileSizeBytes,
    this.capturedAtEpochMs,
    this.pairedOriginPhotoId,
    this.pairKind,
    this.originalDate, this.originalCity, this.capturedUtcOffsetMinutes,
    this.customTags = const [], this.fineTags = const [],
    this.autoTags = const <String>[],
    this.mutedAutoTags = const <String>[],
    this.faceCount,
    this.aiModelVersion,
    this.latitude,
    this.longitude,
    this.resolvedCity,
    this.resolvedProvince,
    this.focusX,
    this.focusY,
  });

  static const int currentPaletteVersion = 2;
  static const String pairKindTimeRevisit = 'time_revisit';
  static const String pairKindRemoteComposite = 'remote_composite';
  static const String takenTimeSourceSynced = 'synced';

  static String resolveSyncedTimeLabel({
    required String? storedLabel,
    required int? takenAtMs,
    required int createdAtMs,
  }) {
    // Older remote projections used "00:00" even when the capture time was known.
    if (storedLabel != null &&
        storedLabel.trim().isNotEmpty &&
        storedLabel != '00:00') {
      return storedLabel;
    }
    const maxEpochMs = 8640000000000000;
    final capture = takenAtMs ?? 0;
    final epochMs = capture > 0 && capture <= maxEpochMs
        ? capture
        : createdAtMs;
    if (epochMs <= 0 || epochMs > maxEpochMs) return '00:00';
    final localTime = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final hour = localTime.hour.toString().padLeft(2, '0');
    final minute = localTime.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  final String id;
  final String assetPath;
  final String timeLabel;
  final String caption;
  final String aspectHint;
  final int chapterIndex;
  final String chapterTag;
  final String chapterNote;
  final String location;
  final String weatherTag;
  final String ambientHex;
  final String primaryAuraHex;
  final String secondaryAuraHex;
  final String highlightAuraHex;
  final String exifTag;
  final int initialHearts;
  final List<WhisperNote> presetWhispers;
  final String dateLabel;
  final int createdAtMs;
  final int? takenAtMs;
  final String? takenTimeSource;
  final String? exifSummary;
  final bool? isLightTone;
  final String? mediaType;
  final String? motionVideoPath;
  final int? motionDurationMs;
  final bool? hasMotionAudio;
  final String? sha256;
  final String? dHash;
  final int paletteVersion;
  final int? motionWidth;
  final int? motionHeight;
  final int? motionRotation;
  final int? fileSizeBytes;
  final int? capturedAtEpochMs;
  final String? pairedOriginPhotoId;
  final String? pairKind;
  final CaptureDate? originalDate;
  final CaptureCity? originalCity;
  final int? capturedUtcOffsetMinutes;
  final List<String> customTags;
  // The native search database owns persisted fine labels. Portable JSON never does.
  final List<String> fineTags;
  bool get hasDateOverride => originalDate != null;
  bool get hasCityOverride => originalCity != null;
  String? get originalDateLabel => originalDate?.dateLabel;
  String? get originalTimeLabel => originalDate?.timeLabel;
  int? get originalTakenAtMs => originalDate?.takenAtMs;
  String? get originalLocation => originalCity?.location;
  String? get originalResolvedCity => originalCity?.resolvedCity;
  String? get originalResolvedProvince => originalCity?.resolvedProvince;
  final List<String> autoTags;
  final List<String> mutedAutoTags;
  final int? faceCount;
  final int? aiModelVersion;
  final double? latitude;
  final double? longitude;
  final String? resolvedCity;
  final String? resolvedProvince;
  final double? focusX;
  final double? focusY;

  /// 是否具备端侧 AI 识别并持久化的归一化人脸构图焦点（`[-1.0, 1.0]`）。
  bool get hasFaceFocus =>
      focusX != null &&
      focusY != null &&
      focusX!.isFinite &&
      focusY!.isFinite;

  /// 防裁脸智能对齐锚点：存在有效人脸质心时对齐人脸，否则平滑回退 `Alignment.center`。
  Alignment get smartAlignment {
    final fx = (focusX != null && focusX!.isFinite)
        ? focusX!.clamp(-1.0, 1.0).toDouble()
        : 0.0;
    final fy = (focusY != null && focusY!.isFinite)
        ? focusY!.clamp(-1.0, 1.0).toDouble()
        : 0.0;
    return Alignment(fx, fy);
  }

  bool get hasGpsCoordinates =>
      latitude != null &&
      longitude != null &&
      latitude!.isFinite &&
      longitude!.isFinite &&
      latitude!.abs() <= 90.0 &&
      longitude!.abs() <= 180.0 &&
      (latitude!.abs() > 0.0001 || longitude!.abs() > 0.0001);

  bool get hasPairedOrigin =>
      pairedOriginPhotoId != null && pairedOriginPhotoId!.trim().isNotEmpty;

  /// 排除用户手动移出（`mutedAutoTags`）后的有效端侧智能标签列表。
  List<String> get effectiveAutoTags {
    if (autoTags.isEmpty) return const <String>[];
    if (mutedAutoTags.isEmpty) return autoTags;
    final muted = mutedAutoTags.toSet();
    return autoTags.where((t) => !muted.contains(t)).toList(growable: false);
  }

  /// 是否命中「双人合照」聚落（满足 `faceCount >= 2` 或有效 `couple` 标签且未被用户移出）。
  bool get isCouplePhoto {
    if (mutedAutoTags.contains(VisionCategory.couple.storageKey)) return false;
    return (faceCount != null && faceCount! >= 2) ||
        effectiveAutoTags.contains(VisionCategory.couple.storageKey);
  }

  /// 是否命中指定离线视觉聚落（严格尊重 `mutedAutoTags` 永久排除）。
  bool matchesVisionCategory(VisionCategory category) {
    if (mutedAutoTags.contains(category.storageKey)) return false;
    if (category == VisionCategory.couple) {
      return isCouplePhoto;
    }
    return effectiveAutoTags.contains(category.storageKey);
  }

  PhotoMediaType get resolvedMediaType => PhotoMediaType.fromStorage(mediaType);

  bool get isMotion => resolvedMediaType != PhotoMediaType.still;

  bool get isLivePhoto => resolvedMediaType == PhotoMediaType.motionPhoto;

  bool get isAnimatedImage =>
      resolvedMediaType == PhotoMediaType.animatedGif ||
      resolvedMediaType == PhotoMediaType.animatedWebp ||
      resolvedMediaType == PhotoMediaType.animatedPng;

  String? get motionBadgeLabel {
    if (isLivePhoto) return 'LIVE';
    if (resolvedMediaType == PhotoMediaType.animatedPng) return 'APNG';
    if (isAnimatedImage) return 'GIF';
    return null;
  }

  bool get hasLocalMotionVideo =>
      motionVideoPath != null &&
      motionVideoPath!.isNotEmpty &&
      !motionVideoPath!.startsWith('assets/') &&
      !motionVideoPath!.startsWith('sync://');

  int get effectiveTakenAtMs => takenAtMs ?? capturedAtEpochMs ?? createdAtMs;

  String get displayExifTag {
    final summary = exifSummary?.trim();
    if (summary != null && summary.isNotEmpty) return summary;
    return exifTag;
  }

  bool get isLandscape => aspectHint == 'landscape';

  bool get isSyncedRemoteBlob => assetPath.startsWith('sync://');

  bool get isLocalFile =>
      !assetPath.startsWith('assets/') && !assetPath.startsWith('sync://');

  Color get ambientColor => _parseHexColor(ambientHex, const Color(0xFFF4EFE8));

  Color get primaryAuraColor =>
      _parseHexColor(primaryAuraHex, const Color(0xFF1F1C19));

  Color get secondaryAuraColor =>
      _parseHexColor(secondaryAuraHex, const Color(0xFF26201E));

  Color get highlightAuraColor =>
      _parseHexColor(highlightAuraHex, const Color(0xFFDDA8B3));

  AuraPalette get velvetAura => AuraPalette.velvetSafe(
    primary: primaryAuraColor,
    secondary: secondaryAuraColor,
    highlight: highlightAuraColor,
  );

  PhotoItem copyWith({
    String? id,
    String? assetPath,
    String? timeLabel,
    String? caption,
    String? aspectHint,
    int? chapterIndex,
    String? chapterTag,
    String? chapterNote,
    String? location,
    String? weatherTag,
    String? ambientHex,
    String? primaryAuraHex,
    String? secondaryAuraHex,
    String? highlightAuraHex,
    String? exifTag,
    int? initialHearts,
    List<WhisperNote>? presetWhispers,
    String? dateLabel,
    int? createdAtMs,
    int? takenAtMs,
    String? takenTimeSource,
    String? exifSummary,
    bool? isLightTone,
    String? mediaType,
    String? motionVideoPath,
    int? motionDurationMs,
    bool? hasMotionAudio,
    String? sha256,
    String? dHash,
    int? paletteVersion,
    int? motionWidth,
    int? motionHeight,
    int? motionRotation,
    int? fileSizeBytes,
    int? capturedAtEpochMs,
    String? pairedOriginPhotoId,
    String? pairKind,
    bool clearPair = false,
    CaptureDate? originalDate, CaptureCity? originalCity,
    bool replaceDate = false, bool replaceCity = false,
    int? capturedUtcOffsetMinutes, List<String>? customTags, List<String>? fineTags,
    List<String>? autoTags,
    List<String>? mutedAutoTags,
    int? faceCount,
    int? aiModelVersion,
    double? latitude,
    double? longitude,
    String? resolvedCity,
    String? resolvedProvince,
    bool clearResolvedCity = false,
    double? focusX,
    double? focusY,
    bool clearFaceFocus = false,
  }) {
    return PhotoItem(
      id: id ?? this.id,
      assetPath: assetPath ?? this.assetPath,
      timeLabel: timeLabel ?? this.timeLabel,
      caption: caption ?? this.caption,
      aspectHint: aspectHint ?? this.aspectHint,
      chapterIndex: chapterIndex ?? this.chapterIndex,
      chapterTag: chapterTag ?? this.chapterTag,
      chapterNote: chapterNote ?? this.chapterNote,
      location: location ?? this.location,
      weatherTag: weatherTag ?? this.weatherTag,
      ambientHex: ambientHex ?? this.ambientHex,
      primaryAuraHex: primaryAuraHex ?? this.primaryAuraHex,
      secondaryAuraHex: secondaryAuraHex ?? this.secondaryAuraHex,
      highlightAuraHex: highlightAuraHex ?? this.highlightAuraHex,
      exifTag: exifTag ?? this.exifTag,
      initialHearts: initialHearts ?? this.initialHearts,
      presetWhispers: presetWhispers ?? this.presetWhispers,
      dateLabel: dateLabel ?? this.dateLabel,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      originalDate: replaceDate ? originalDate : originalDate ?? this.originalDate,
      originalCity: replaceCity ? originalCity : originalCity ?? this.originalCity,
      capturedUtcOffsetMinutes: replaceDate
          ? capturedUtcOffsetMinutes
          : capturedUtcOffsetMinutes ?? this.capturedUtcOffsetMinutes,
      customTags: customTags == null ? this.customTags : normalizePhotoTags(customTags),
      fineTags: fineTags == null ? this.fineTags : List.unmodifiable(fineTags),
      takenAtMs: replaceDate ? takenAtMs : takenAtMs ?? this.takenAtMs,
      takenTimeSource: replaceDate ? takenTimeSource : takenTimeSource ?? this.takenTimeSource,
      exifSummary: exifSummary ?? this.exifSummary,
      isLightTone: isLightTone ?? this.isLightTone,
      mediaType: mediaType ?? this.mediaType,
      motionVideoPath: motionVideoPath ?? this.motionVideoPath,
      motionDurationMs: motionDurationMs ?? this.motionDurationMs,
      hasMotionAudio: hasMotionAudio ?? this.hasMotionAudio,
      sha256: sha256 ?? this.sha256,
      dHash: dHash ?? this.dHash,
      paletteVersion: paletteVersion ?? this.paletteVersion,
      motionWidth: motionWidth ?? this.motionWidth,
      motionHeight: motionHeight ?? this.motionHeight,
      motionRotation: motionRotation ?? this.motionRotation,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      capturedAtEpochMs: capturedAtEpochMs ?? this.capturedAtEpochMs,
      pairedOriginPhotoId: clearPair
          ? null
          : (pairedOriginPhotoId ?? this.pairedOriginPhotoId),
      pairKind: clearPair ? null : (pairKind ?? this.pairKind),
      autoTags: autoTags == null
          ? this.autoTags
          : List<String>.unmodifiable(autoTags),
      mutedAutoTags: mutedAutoTags == null
          ? this.mutedAutoTags
          : List<String>.unmodifiable(mutedAutoTags),
      faceCount: faceCount ?? this.faceCount,
      aiModelVersion: aiModelVersion ?? this.aiModelVersion,
      latitude: latitude ?? this.latitude,
      longitude: longitude ?? this.longitude,
      resolvedCity: replaceCity ? resolvedCity : clearResolvedCity
          ? null
          : (resolvedCity ?? this.resolvedCity),
      resolvedProvince: replaceCity ? resolvedProvince : clearResolvedCity
          ? null
          : (resolvedProvince ?? this.resolvedProvince),
      focusX: clearFaceFocus
          ? null
          : (focusX == null
                ? this.focusX
                : _clampNormalizedFocus(focusX)),
      focusY: clearFaceFocus
          ? null
          : (focusY == null
                ? this.focusY
                : _clampNormalizedFocus(focusY)),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'assetPath': assetPath,
    'timeLabel': timeLabel,
    'caption': caption,
    'aspectHint': aspectHint,
    'chapterIndex': chapterIndex,
    'chapterTag': chapterTag,
    'chapterNote': chapterNote,
    'location': location,
    'weatherTag': weatherTag,
    'ambientHex': ambientHex,
    'primaryAuraHex': primaryAuraHex,
    'secondaryAuraHex': secondaryAuraHex,
    'highlightAuraHex': highlightAuraHex,
    'exifTag': exifTag,
    'initialHearts': initialHearts,
    'presetWhispers': presetWhispers.map((w) => w.toJson()).toList(),
    'dateLabel': dateLabel,
    'createdAtMs': createdAtMs,
    if (originalDate != null) 'originalDate': dateFields(originalDate!),
    if (originalCity != null) 'originalCity': cityFields(originalCity!),
    'capturedUtcOffsetMinutes': ?capturedUtcOffsetMinutes,
    if (customTags.isNotEmpty) 'customTags': customTags,
    'takenAtMs': ?takenAtMs,
    'takenTimeSource': ?takenTimeSource,
    'exifSummary': ?exifSummary,
    'isLightTone': ?isLightTone,
    'mediaType': ?mediaType,
    'motionVideoPath': ?motionVideoPath,
    'motionDurationMs': ?motionDurationMs,
    'hasMotionAudio': ?hasMotionAudio,
    'sha256': ?sha256,
    'dHash': ?dHash,
    if (paletteVersion != 1) 'paletteVersion': paletteVersion,
    'motionWidth': ?motionWidth,
    'motionHeight': ?motionHeight,
    'motionRotation': ?motionRotation,
    'fileSizeBytes': ?fileSizeBytes,
    'capturedAtEpochMs': ?capturedAtEpochMs,
    if (pairedOriginPhotoId != null && pairedOriginPhotoId!.trim().isNotEmpty)
      'pairedOriginPhotoId': pairedOriginPhotoId!.trim(),
    if (pairKind != null && pairKind!.trim().isNotEmpty)
      'pairKind': pairKind!.trim(),
    if (autoTags.isNotEmpty) 'autoTags': List<String>.from(autoTags),
    if (mutedAutoTags.isNotEmpty)
      'mutedAutoTags': List<String>.from(mutedAutoTags),
    'faceCount': ?faceCount,
    'aiModelVersion': ?aiModelVersion,
    if (latitude != null && latitude!.isFinite) 'latitude': latitude,
    if (longitude != null && longitude!.isFinite) 'longitude': longitude,
    if (resolvedCity != null && resolvedCity!.trim().isNotEmpty)
      'resolvedCity': resolvedCity!.trim(),
    if (resolvedProvince != null && resolvedProvince!.trim().isNotEmpty)
      'resolvedProvince': resolvedProvince!.trim(),
    if (focusX != null && focusX!.isFinite)
      'focusX': focusX!.clamp(-1.0, 1.0).toDouble(),
    if (focusY != null && focusY!.isFinite)
      'focusY': focusY!.clamp(-1.0, 1.0).toDouble(),
  };

  factory PhotoItem.fromJson(Map<String, dynamic> json) {
    final assetPath = json['assetPath'] as String;
    final storedTimeLabel = json['timeLabel'] as String?;
    final takenTimeSource = json['takenTimeSource'] as String?;
    final createdAtMs = (json['createdAtMs'] as num?)?.toInt() ?? 0;
    final takenAtMs = (json['takenAtMs'] as num?)?.toInt();
    final rawWhispers = json['presetWhispers'] as List<dynamic>?;
    final hasStoredPalette = const [
      'primaryAuraHex',
      'secondaryAuraHex',
      'highlightAuraHex',
    ].every((key) {
      final value = json[key];
      return value is String && _auraHexPattern.hasMatch(value.trim());
    });
    return PhotoItem(
      id: json['id'] as String,
      assetPath: assetPath,
      timeLabel: assetPath.startsWith('sync://') && takenTimeSource == null
          ? resolveSyncedTimeLabel(
              storedLabel: storedTimeLabel,
              takenAtMs: takenAtMs,
              createdAtMs: createdAtMs,
            )
          : storedTimeLabel ?? '12:00',
      caption: (json['caption'] as String?) ?? '',
      aspectHint: (json['aspectHint'] as String?) ?? 'landscape',
      chapterIndex: (json['chapterIndex'] as num?)?.toInt() ?? 0,
      chapterTag: (json['chapterTag'] as String?) ?? '',
      chapterNote: (json['chapterNote'] as String?) ?? '',
      location: (json['location'] as String?) ?? '此刻',
      weatherTag: (json['weatherTag'] as String?) ?? '微风',
      ambientHex: (json['ambientHex'] as String?) ?? '#F4EFE8',
      primaryAuraHex: (json['primaryAuraHex'] as String?) ?? '#1F1C19',
      secondaryAuraHex: (json['secondaryAuraHex'] as String?) ?? '#26201E',
      highlightAuraHex: (json['highlightAuraHex'] as String?) ?? '#DDA8B3',
      exifTag: (json['exifTag'] as String?) ?? '35mm · Film',
      initialHearts: (json['initialHearts'] as num?)?.toInt() ?? 1,
      presetWhispers: rawWhispers == null
          ? const <WhisperNote>[]
          : rawWhispers
                .map(
                  (item) => WhisperNote.fromJson(item as Map<String, dynamic>),
                )
                .toList(growable: false),
      dateLabel: (json['dateLabel'] as String?) ?? '',
      createdAtMs: createdAtMs,
      takenAtMs: takenAtMs,
      takenTimeSource: takenTimeSource,
      exifSummary: json['exifSummary'] as String?,
      isLightTone: hasStoredPalette ? json['isLightTone'] as bool? : null,
      mediaType: json['mediaType'] is String
          ? json['mediaType'] as String
          : null,
      motionVideoPath: json['motionVideoPath'] is String
          ? json['motionVideoPath'] as String
          : null,
      motionDurationMs: json['motionDurationMs'] is num
          ? (json['motionDurationMs'] as num).toInt()
          : null,
      hasMotionAudio: json['hasMotionAudio'] is bool
          ? json['hasMotionAudio'] as bool
          : null,
      sha256: json['sha256'] is String ? json['sha256'] as String : null,
      dHash: json['dHash'] is String ? json['dHash'] as String : null,
      paletteVersion: json['paletteVersion'] is num
          ? (json['paletteVersion'] as num).toInt()
          : 1,
      motionWidth: json['motionWidth'] is num
          ? (json['motionWidth'] as num).toInt()
          : null,
      motionHeight: json['motionHeight'] is num
          ? (json['motionHeight'] as num).toInt()
          : null,
      motionRotation: json['motionRotation'] is num
          ? (json['motionRotation'] as num).toInt()
          : null,
      fileSizeBytes: json['fileSizeBytes'] is num
          ? (json['fileSizeBytes'] as num).toInt()
          : null,
      capturedAtEpochMs: json['capturedAtEpochMs'] is num
          ? (json['capturedAtEpochMs'] as num).toInt()
          : null,
      pairedOriginPhotoId:
          json['pairedOriginPhotoId'] is String &&
              (json['pairedOriginPhotoId'] as String).trim().isNotEmpty
          ? (json['pairedOriginPhotoId'] as String).trim()
          : null,
      pairKind:
          json['pairKind'] is String &&
              (json['pairKind'] as String).trim().isNotEmpty
          ? (json['pairKind'] as String).trim()
          : null,
      originalDate: readCaptureDate(json['originalDate']),
      originalCity: readCaptureCity(json['originalCity']),
      capturedUtcOffsetMinutes: captureOffsetMinutes(json['capturedUtcOffsetMinutes']),
      customTags: normalizePhotoTags(_parseStringTagList(json['customTags'])),
      autoTags: _parseStringTagList(json['autoTags']),
      mutedAutoTags: _parseStringTagList(json['mutedAutoTags']),
      faceCount:
          json['faceCount'] is num &&
              (json['faceCount'] as num).isFinite &&
              (json['faceCount'] as num) >= 0
          ? (json['faceCount'] as num).toInt()
          : null,
      aiModelVersion:
          json['aiModelVersion'] is num &&
              (json['aiModelVersion'] as num).isFinite &&
              (json['aiModelVersion'] as num) > 0
          ? (json['aiModelVersion'] as num).toInt()
          : null,
      latitude: _parseCoordinate(json['latitude'], maxAbs: 90.0),
      longitude: _parseCoordinate(json['longitude'], maxAbs: 180.0),
      resolvedCity:
          json['resolvedCity'] is String &&
              (json['resolvedCity'] as String).trim().isNotEmpty
          ? (json['resolvedCity'] as String).trim()
          : null,
      resolvedProvince:
          json['resolvedProvince'] is String &&
              (json['resolvedProvince'] as String).trim().isNotEmpty
          ? (json['resolvedProvince'] as String).trim()
          : null,
      focusX: _parseFocusAxis(json['focusX']),
      focusY: _parseFocusAxis(json['focusY']),
    );
  }

  static double? _clampNormalizedFocus(double value) {
    if (!value.isFinite) return null;
    return value.clamp(-1.0, 1.0).toDouble();
  }

  static double? _parseFocusAxis(Object? raw) {
    if (raw is! num || !raw.isFinite) return null;
    return raw.toDouble().clamp(-1.0, 1.0).toDouble();
  }

  static double? _parseCoordinate(Object? raw, {required double maxAbs}) {
    if (raw is! num || !raw.isFinite) return null;
    final val = raw.toDouble();
    if (val.abs() > maxAbs) return null;
    return val;
  }

  static List<String> _parseStringTagList(Object? raw) {
    if (raw is! List) return const <String>[];
    final seen = <String>{};
    for (final item in raw) {
      if (item is String) {
        final trimmed = item.trim();
        if (trimmed.isNotEmpty) {
          seen.add(trimmed);
        }
      }
    }
    return seen.isEmpty ? const <String>[] : List<String>.unmodifiable(seen);
  }

  static final _auraHexPattern = RegExp(r'^#?[0-9A-Fa-f]{6}$');

  static Color _parseHexColor(String hex, Color fallback) {
    final cleaned = hex.replaceFirst('#', '').trim();
    if (cleaned.length == 6) {
      final value = int.tryParse('FF$cleaned', radix: 16);
      if (value != null) {
        return Color(value);
      }
    }
    return fallback;
  }
}

/// 相册模型（支持多相册、自定义分类、按天分章与封面非破坏性构图配置）。
class AlbumModel {
  const AlbumModel({
    required this.albumId,
    required this.title,
    required this.date,
    required this.subtitle,
    required this.coupleLabel,
    required this.coverPhotoId,
    required this.closingLine,
    required this.photos,
    this.category = '',
    this.createdAtMs = 0,
    this.isPinned = false,
    this.bgmPath,
    this.bgmTitle,
    this.chapterByDayEnabled = false,
    this.dayChapterTitles = const <String, String>{},
    this.coverAlignmentX = 0.0,
    this.coverAlignmentY = 0.0,
    this.coverScale = 1.0,
    this.customOrderEnabled = false,
  });

  static const int maxDayChapterTitleLength = 24;
  static const double minCoverScale = 1.0;
  static const double maxCoverScale = 2.5;

  final String albumId;
  final String title;
  final String date;
  final String subtitle;
  final String coupleLabel;
  final String coverPhotoId;
  final String closingLine;
  final List<PhotoItem> photos;
  final String category;
  final int createdAtMs;
  final bool isPinned;
  final String? bgmPath;
  final String? bgmTitle;
  final bool chapterByDayEnabled;
  final Map<String, String> dayChapterTitles;
  final double coverAlignmentX;
  final double coverAlignmentY;
  final double coverScale;
  final bool customOrderEnabled;

  bool get hasCustomBgm => bgmPath != null && bgmPath!.trim().isNotEmpty;

  Alignment get coverAlignment => Alignment(
    clampCoverAlignment(coverAlignmentX),
    clampCoverAlignment(coverAlignmentY),
  );

  bool get hasCustomCoverCrop =>
      (coverAlignmentX.isFinite && coverAlignmentX.abs() > 0.001) ||
      (coverAlignmentY.isFinite && coverAlignmentY.abs() > 0.001) ||
      (coverScale.isFinite && (coverScale - 1.0).abs() > 0.001);

  static double clampCoverAlignment(double value) {
    if (!value.isFinite) return 0.0;
    return value.clamp(-1.0, 1.0).toDouble();
  }

  static double clampCoverScale(double value) {
    if (!value.isFinite) return 1.0;
    return value.clamp(minCoverScale, maxCoverScale).toDouble();
  }

  static String sanitizeDayChapterTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final runes = trimmed.runes;
    if (runes.length <= maxDayChapterTitleLength) return trimmed;
    return String.fromCharCodes(runes.take(maxDayChapterTitleLength));
  }

  static Map<String, String> sanitizeDayChapterTitles(
    Map<Object?, Object?>? raw,
  ) {
    if (raw == null || raw.isEmpty) return const <String, String>{};
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim() ?? '';
      if (key.isEmpty) continue;
      final value = entry.value?.toString() ?? '';
      final cleaned = sanitizeDayChapterTitle(value);
      if (cleaned.isNotEmpty) {
        result[key] = cleaned;
      }
    }
    return result.isEmpty
        ? const <String, String>{}
        : Map<String, String>.unmodifiable(result);
  }

  static double _parseClampedDouble(
    Object? raw, {
    required double min,
    required double max,
    required double fallback,
  }) {
    if (raw is! num || !raw.isFinite) return fallback;
    return raw.toDouble().clamp(min, max).toDouble();
  }

  AuraPalette auraAtProgress(double progress) => auraAtPage(
    (progress.isNaN ? 0.0 : progress.clamp(0.0, 1.0)) *
        (photos.isEmpty ? 0 : photos.length - 1),
  );

  AuraPalette auraAtPage(double page) {
    if (photos.isEmpty) {
      return AuraPalette.velvetSafe(
        primary: const Color(0xFF1F1C19),
        secondary: const Color(0xFF26201E),
        highlight: const Color(0xFFDDA8B3),
      );
    }
    final value = page.isNaN
        ? 0.0
        : page.clamp(0.0, (photos.length - 1).toDouble());
    final first = value.floor();
    final next = (first + 1).clamp(0, photos.length - 1);
    return AuraPalette.lerp(
      photos[first].velvetAura,
      photos[next].velvetAura,
      value - first,
    );
  }

  PhotoItem? get coverPhotoOrNull {
    if (photos.isEmpty) return null;
    for (final photo in photos) {
      if (photo.id == coverPhotoId) {
        return photo;
      }
    }
    return photos.first;
  }

  PhotoItem get coverPhoto => coverPhotoOrNull ?? photos.first;

  int get coverIndex {
    if (photos.isEmpty) return 0;
    final index = photos.indexWhere((photo) => photo.id == coverPhotoId);
    return index >= 0 ? index : 0;
  }

  AlbumModel copyWith({
    String? albumId,
    String? title,
    String? date,
    String? subtitle,
    String? coupleLabel,
    String? coverPhotoId,
    String? closingLine,
    List<PhotoItem>? photos,
    String? category,
    int? createdAtMs,
    bool? isPinned,
    String? bgmPath,
    String? bgmTitle,
    bool clearBgm = false,
    bool? chapterByDayEnabled,
    Map<String, String>? dayChapterTitles,
    double? coverAlignmentX,
    double? coverAlignmentY,
    double? coverScale,
    bool? customOrderEnabled,
  }) {
    return AlbumModel(
      albumId: albumId ?? this.albumId,
      title: title ?? this.title,
      date: date ?? this.date,
      subtitle: subtitle ?? this.subtitle,
      coupleLabel: coupleLabel ?? this.coupleLabel,
      coverPhotoId: coverPhotoId ?? this.coverPhotoId,
      closingLine: closingLine ?? this.closingLine,
      photos: photos ?? this.photos,
      category: category ?? this.category,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      isPinned: isPinned ?? this.isPinned,
      bgmPath: clearBgm ? null : (bgmPath ?? this.bgmPath),
      bgmTitle: clearBgm ? null : (bgmTitle ?? this.bgmTitle),
      chapterByDayEnabled: chapterByDayEnabled ?? this.chapterByDayEnabled,
      dayChapterTitles: dayChapterTitles == null
          ? this.dayChapterTitles
          : sanitizeDayChapterTitles(dayChapterTitles),
      coverAlignmentX: coverAlignmentX == null
          ? this.coverAlignmentX
          : clampCoverAlignment(coverAlignmentX),
      coverAlignmentY: coverAlignmentY == null
          ? this.coverAlignmentY
          : clampCoverAlignment(coverAlignmentY),
      coverScale: coverScale == null
          ? this.coverScale
          : clampCoverScale(coverScale),
      customOrderEnabled: customOrderEnabled ?? this.customOrderEnabled,
    );
  }

  Map<String, dynamic> toJson() {
    final sanitizedTitles = sanitizeDayChapterTitles(dayChapterTitles);
    final clampedX = clampCoverAlignment(coverAlignmentX);
    final clampedY = clampCoverAlignment(coverAlignmentY);
    final clampedScale = clampCoverScale(coverScale);
    return <String, dynamic>{
      'albumId': albumId,
      'title': title,
      'date': date,
      'subtitle': subtitle,
      'coupleLabel': coupleLabel,
      'coverPhotoId': coverPhotoId,
      'closingLine': closingLine,
      'category': category,
      'createdAtMs': createdAtMs,
      'isPinned': isPinned,
      if (bgmPath != null && bgmPath!.trim().isNotEmpty) 'bgmPath': bgmPath,
      if (bgmTitle != null && bgmTitle!.trim().isNotEmpty) 'bgmTitle': bgmTitle,
      if (chapterByDayEnabled) 'chapterByDayEnabled': true,
      if (sanitizedTitles.isNotEmpty)
        'dayChapterTitles': Map<String, String>.from(sanitizedTitles),
      if (clampedX.abs() > 0.0001) 'coverAlignmentX': clampedX,
      if (clampedY.abs() > 0.0001) 'coverAlignmentY': clampedY,
      if ((clampedScale - 1.0).abs() > 0.0001) 'coverScale': clampedScale,
      if (customOrderEnabled) 'customOrderEnabled': true,
      'photos': photos.map((p) => p.toJson()).toList(),
    };
  }

  factory AlbumModel.fromJson(Map<String, dynamic> json) {
    final rawPhotos = (json['photos'] as List<dynamic>?) ?? const <dynamic>[];
    final date = (json['date'] as String?) ?? '';
    final rawBgmPath = json['bgmPath'];
    final rawBgmTitle = json['bgmTitle'];
    final rawCategory = json['category'];
    final rawDayTitles = json['dayChapterTitles'];
    final String parsedCategory;
    if (rawCategory is String) {
      final trimmed = rawCategory.trim();
      parsedCategory = trimmed == '全部' ? '' : trimmed;
    } else {
      parsedCategory = '';
    }
    return AlbumModel(
      albumId: json['albumId'] as String,
      title: (json['title'] as String?) ?? '未命名相册',
      date: date,
      subtitle: (json['subtitle'] as String?) ?? '',
      coupleLabel: (json['coupleLabel'] as String?) ?? '我 & 你',
      coverPhotoId: (json['coverPhotoId'] as String?) ?? '',
      closingLine: (json['closingLine'] as String?) ?? '下一次一起去哪里呢',
      category: parsedCategory,
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      isPinned: (json['isPinned'] as bool?) ?? false,
      bgmPath: rawBgmPath is String && rawBgmPath.trim().isNotEmpty
          ? rawBgmPath
          : null,
      bgmTitle: rawBgmTitle is String && rawBgmTitle.trim().isNotEmpty
          ? rawBgmTitle.trim()
          : null,
      chapterByDayEnabled: json['chapterByDayEnabled'] == true,
      dayChapterTitles: sanitizeDayChapterTitles(
        rawDayTitles is Map ? rawDayTitles : null,
      ),
      coverAlignmentX: _parseClampedDouble(
        json['coverAlignmentX'],
        min: -1.0,
        max: 1.0,
        fallback: 0.0,
      ),
      coverAlignmentY: _parseClampedDouble(
        json['coverAlignmentY'],
        min: -1.0,
        max: 1.0,
        fallback: 0.0,
      ),
      coverScale: _parseClampedDouble(
        json['coverScale'],
        min: minCoverScale,
        max: maxCoverScale,
        fallback: 1.0,
      ),
      customOrderEnabled: json['customOrderEnabled'] == true,
      photos: rawPhotos
          .map(
            (item) => PhotoItem.fromJson(item as Map<String, dynamic>),
          )
          .map(
            (photo) =>
                photo.dateLabel == '2026.09.19' &&
                    photo.takenTimeSource == null &&
                    photo.takenAtMs == null &&
                    photo.assetPath.startsWith('assets/') &&
                    date.isNotEmpty &&
                    date != '2026.09.19'
                ? photo.copyWith(dateLabel: date)
                : photo,
          )
          .toList(growable: false),
    );
  }
}
