import 'package:material_ui/material_ui.dart';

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
class WhisperNote {
  const WhisperNote({
    required this.author,
    required this.text,
    required this.timeLabel,
    this.isUserCreated = false,
  });

  final String author;
  final String text;
  final String timeLabel;
  final bool isUserCreated;

  factory WhisperNote.fromJson(Map<String, dynamic> json) {
    return WhisperNote(
      author: (json['author'] as String?) ?? '我',
      text: (json['text'] as String?) ?? '',
      timeLabel: (json['timeLabel'] as String?) ?? '',
      isUserCreated: (json['isUserCreated'] as bool?) ?? false,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'author': author,
    'text': text,
    'timeLabel': timeLabel,
    'isUserCreated': isUserCreated,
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
    this.ambientHex = '#E8EEF5',
    this.primaryAuraHex = '#232F40',
    this.secondaryAuraHex = '#282336',
    this.highlightAuraHex = '#B9CCE3',
    this.exifTag = '35mm · Film',
    this.initialHearts = 1,
    this.presetWhispers = const <WhisperNote>[],
    this.dateLabel = '2026.09.19',
    this.createdAtMs = 0,
    this.takenAtMs,
    this.takenTimeSource,
    this.exifSummary,
    this.isLightTone,
  });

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

  int get effectiveTakenAtMs => takenAtMs ?? createdAtMs;

  String get displayExifTag {
    final summary = exifSummary?.trim();
    if (summary != null && summary.isNotEmpty) return summary;
    return exifTag;
  }

  bool get isLandscape => aspectHint == 'landscape';

  bool get isLocalFile => !assetPath.startsWith('assets/');

  Color get ambientColor => _parseHexColor(ambientHex, const Color(0xFFE8EEF5));

  Color get primaryAuraColor =>
      _parseHexColor(primaryAuraHex, const Color(0xFF232F40));

  Color get secondaryAuraColor =>
      _parseHexColor(secondaryAuraHex, const Color(0xFF282336));

  Color get highlightAuraColor =>
      _parseHexColor(highlightAuraHex, const Color(0xFFB9CCE3));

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
      takenAtMs: takenAtMs ?? this.takenAtMs,
      takenTimeSource: takenTimeSource ?? this.takenTimeSource,
      exifSummary: exifSummary ?? this.exifSummary,
      isLightTone: isLightTone ?? this.isLightTone,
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
    if (takenAtMs != null) 'takenAtMs': takenAtMs,
    if (takenTimeSource != null) 'takenTimeSource': takenTimeSource,
    if (exifSummary != null) 'exifSummary': exifSummary,
    if (isLightTone != null) 'isLightTone': isLightTone,
  };

  factory PhotoItem.fromJson(Map<String, dynamic> json) {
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
      assetPath: json['assetPath'] as String,
      timeLabel: (json['timeLabel'] as String?) ?? '12:00',
      caption: (json['caption'] as String?) ?? '',
      aspectHint: (json['aspectHint'] as String?) ?? 'landscape',
      chapterIndex: (json['chapterIndex'] as num?)?.toInt() ?? 0,
      chapterTag: (json['chapterTag'] as String?) ?? '',
      chapterNote: (json['chapterNote'] as String?) ?? '',
      location: (json['location'] as String?) ?? '此刻',
      weatherTag: (json['weatherTag'] as String?) ?? '微风',
      ambientHex: (json['ambientHex'] as String?) ?? '#E8EEF5',
      primaryAuraHex: (json['primaryAuraHex'] as String?) ?? '#232F40',
      secondaryAuraHex: (json['secondaryAuraHex'] as String?) ?? '#282336',
      highlightAuraHex: (json['highlightAuraHex'] as String?) ?? '#B9CCE3',
      exifTag: (json['exifTag'] as String?) ?? '35mm · Film',
      initialHearts: (json['initialHearts'] as num?)?.toInt() ?? 1,
      presetWhispers: rawWhispers == null
          ? const <WhisperNote>[]
          : rawWhispers
                .map(
                  (item) => WhisperNote.fromJson(item as Map<String, dynamic>),
                )
                .toList(growable: false),
      dateLabel: (json['dateLabel'] as String?) ?? '2026.09.19',
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      takenAtMs: (json['takenAtMs'] as num?)?.toInt(),
      takenTimeSource: json['takenTimeSource'] as String?,
      exifSummary: json['exifSummary'] as String?,
      isLightTone: hasStoredPalette ? json['isLightTone'] as bool? : null,
    );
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

/// 相册模型（支持多相册、自定义分类与封面配置）。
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
    this.category = '旅行',
    this.createdAtMs = 0,
    this.isPinned = false,
  });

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

  AuraPalette auraAtProgress(double progress) => auraAtPage(
    (progress.isNaN ? 0.0 : progress.clamp(0.0, 1.0)) *
        (photos.isEmpty ? 0 : photos.length - 1),
  );

  AuraPalette auraAtPage(double page) {
    if (photos.isEmpty) {
      return AuraPalette.velvetSafe(
        primary: const Color(0xFF232F40),
        secondary: const Color(0xFF282336),
        highlight: const Color(0xFFB9CCE3),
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
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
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
    'photos': photos.map((p) => p.toJson()).toList(),
  };

  factory AlbumModel.fromJson(Map<String, dynamic> json) {
    final rawPhotos = (json['photos'] as List<dynamic>?) ?? const <dynamic>[];
    final date = (json['date'] as String?) ?? '2026.09.19';
    return AlbumModel(
      albumId: json['albumId'] as String,
      title: (json['title'] as String?) ?? '未命名相册',
      date: date,
      subtitle: (json['subtitle'] as String?) ?? '',
      coupleLabel: (json['coupleLabel'] as String?) ?? '我 & 你',
      coverPhotoId: (json['coverPhotoId'] as String?) ?? '',
      closingLine: (json['closingLine'] as String?) ?? '下一次一起去哪里呢',
      category: (json['category'] as String?) ?? '旅行',
      createdAtMs: (json['createdAtMs'] as num?)?.toInt() ?? 0,
      isPinned: (json['isPinned'] as bool?) ?? false,
      photos: rawPhotos
          .map(
            (item) => PhotoItem.fromJson(item as Map<String, dynamic>),
          )
          .map(
            (photo) => photo.dateLabel == '2026.09.19' && date != '2026.09.19'
                ? photo.copyWith(dateLabel: date)
                : photo,
          )
          .toList(growable: false),
    );
  }
}
