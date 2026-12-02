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
      author: (json['author'] as String?) ?? '小满',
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

/// 单张照片条目模型（含四幕情绪章节、背面印章与昼夜氛围色）。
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
    this.ambientHex = '#F5DEC8',
    this.primaryAuraHex = '#4A332D',
    this.secondaryAuraHex = '#243B4A',
    this.highlightAuraHex = '#E0B488',
    this.exifTag = '35mm · Film',
    this.initialHearts = 1,
    this.presetWhispers = const <WhisperNote>[],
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

  bool get isLandscape => aspectHint == 'landscape';

  Color get ambientColor => _parseHexColor(ambientHex, const Color(0xFFF5DEC8));

  AuraPalette get velvetAura => AuraPalette.velvetSafe(
    primary: _parseHexColor(primaryAuraHex, const Color(0xFF4A332D)),
    secondary: _parseHexColor(secondaryAuraHex, const Color(0xFF243B4A)),
    highlight: _parseHexColor(highlightAuraHex, const Color(0xFFE0B488)),
  );

  factory PhotoItem.fromJson(Map<String, dynamic> json) {
    final rawWhispers = json['presetWhispers'] as List<dynamic>?;
    return PhotoItem(
      id: json['id'] as String,
      assetPath: json['assetPath'] as String,
      timeLabel: json['timeLabel'] as String,
      caption: json['caption'] as String,
      aspectHint: (json['aspectHint'] as String?) ?? 'landscape',
      chapterIndex: (json['chapterIndex'] as num?)?.toInt() ?? 0,
      chapterTag: (json['chapterTag'] as String?) ?? '',
      chapterNote: (json['chapterNote'] as String?) ?? '',
      location: (json['location'] as String?) ?? '海边',
      weatherTag: (json['weatherTag'] as String?) ?? '微风',
      ambientHex: (json['ambientHex'] as String?) ?? '#F5DEC8',
      primaryAuraHex: (json['primaryAuraHex'] as String?) ?? '#4A332D',
      secondaryAuraHex: (json['secondaryAuraHex'] as String?) ?? '#243B4A',
      highlightAuraHex: (json['highlightAuraHex'] as String?) ?? '#E0B488',
      exifTag: (json['exifTag'] as String?) ?? '35mm · Film',
      initialHearts: (json['initialHearts'] as num?)?.toInt() ?? 1,
      presetWhispers: rawWhispers == null
          ? const <WhisperNote>[]
          : rawWhispers
                .map(
                  (item) => WhisperNote.fromJson(item as Map<String, dynamic>),
                )
                .toList(growable: false),
    );
  }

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

/// 情侣影集模型。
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
  });

  final String albumId;
  final String title;
  final String date;
  final String subtitle;
  final String coupleLabel;
  final String coverPhotoId;
  final String closingLine;
  final List<PhotoItem> photos;

  AuraPalette auraAtProgress(double progress) => auraAtPage(
    (progress.isNaN ? 0.0 : progress.clamp(0.0, 1.0)) *
        (photos.isEmpty ? 0 : photos.length - 1),
  );

  AuraPalette auraAtPage(double page) {
    if (photos.isEmpty) {
      return AuraPalette.velvetSafe(
        primary: const Color(0xFF4A332D),
        secondary: const Color(0xFF243B4A),
        highlight: const Color(0xFFE0B488),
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

  PhotoItem get coverPhoto {
    for (final photo in photos) {
      if (photo.id == coverPhotoId) {
        return photo;
      }
    }
    return photos.first;
  }

  int get coverIndex {
    final index = photos.indexWhere((photo) => photo.id == coverPhotoId);
    return index >= 0 ? index : 0;
  }

  factory AlbumModel.fromJson(Map<String, dynamic> json) {
    final rawPhotos = json['photos'] as List<dynamic>;
    return AlbumModel(
      albumId: json['albumId'] as String,
      title: json['title'] as String,
      date: json['date'] as String,
      subtitle: json['subtitle'] as String,
      coupleLabel: json['coupleLabel'] as String,
      coverPhotoId: json['coverPhotoId'] as String,
      closingLine: json['closingLine'] as String,
      photos: rawPhotos
          .map((item) => PhotoItem.fromJson(item as Map<String, dynamic>))
          .toList(growable: false),
    );
  }
}
