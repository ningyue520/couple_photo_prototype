import 'package:flutter/foundation.dart';

import '../theme/gallery_theme_pack.dart';

/// V8.0-M2 高定出片排版工坊的 4 套阳光桌面招牌模板。
enum CollageTemplateKind {
  editorialSpread(
    id: 'editorial_spread',
    label: '极简杂志刊',
    subtitle: '2–3 张大留白出版物双/三联构图',
    minPhotos: 2,
    maxPhotos: 3,
    canvasAspectRatio: 0.78,
  ),
  filmRoll35mm(
    id: 'film_roll_35mm',
    label: '35mm 长卷',
    subtitle: '3–6 张竖排等宽故事帧与等宽编号',
    minPhotos: 3,
    maxPhotos: 6,
    canvasAspectRatio: 0.50,
  ),
  polaroidDesk(
    id: 'polaroid_desk',
    label: '拍立得拼贴',
    subtitle: '2–4 张纯白相纸微倾拼贴阳光桌面',
    minPhotos: 2,
    maxPhotos: 4,
    canvasAspectRatio: 0.84,
  ),
  remoteOldPhotoComposite(
    id: 'remote_composite',
    label: '旧照同框',
    subtitle: '2 张旧照左右无缝双拼或中心柔光羽化',
    minPhotos: 2,
    maxPhotos: 2,
    canvasAspectRatio: 1.0,
  );

  const CollageTemplateKind({
    required this.id,
    required this.label,
    required this.subtitle,
    required this.minPhotos,
    required this.maxPhotos,
    required this.canvasAspectRatio,
  });

  final String id;
  final String label;
  final String subtitle;
  final int minPhotos;
  final int maxPhotos;
  final double canvasAspectRatio;

  /// 根据选入照片数量，返回最合适的默认推荐模板。
  static CollageTemplateKind recommendedForCount(int count) {
    if (count <= 2) return CollageTemplateKind.editorialSpread;
    if (count == 3) return CollageTemplateKind.editorialSpread;
    if (count == 4) return CollageTemplateKind.polaroidDesk;
    return CollageTemplateKind.filmRoll35mm;
  }

  bool supportsCount(int count) => count >= minPhotos && count <= maxPhotos;
}

/// 模板 4（已有旧照同框合成）的合成模式。
enum RemoteCompositeMode {
  split('split', '左右无缝双拼'),
  featherBlend('feather_blend', '中心柔光羽化');

  const RemoteCompositeMode(this.wireValue, this.label);

  final String wireValue;
  final String label;
}

/// 高定出片排版工坊的可变编辑配置快照。
@immutable
class CollageStudioConfig {
  const CollageStudioConfig({
    this.template = CollageTemplateKind.editorialSpread,
    this.themeId = GalleryThemeId.warmPaper,
    this.title = '',
    this.metaLine = '',
    this.whisperNote = '',
    this.compositeMode = RemoteCompositeMode.featherBlend,
    this.featherWidthRatio = 0.24,
    this.leftOffsetX = 0.0,
    this.leftOffsetY = 0.0,
    this.rightOffsetX = 0.0,
    this.rightOffsetY = 0.0,
    this.showWatermark = true,
  });

  final CollageTemplateKind template;
  final GalleryThemeId themeId;
  final String title;
  final String metaLine;
  final String whisperNote;
  final RemoteCompositeMode compositeMode;
  final double featherWidthRatio;
  final double leftOffsetX;
  final double leftOffsetY;
  final double rightOffsetX;
  final double rightOffsetY;
  final bool showWatermark;

  CollageStudioConfig copyWith({
    CollageTemplateKind? template,
    GalleryThemeId? themeId,
    String? title,
    String? metaLine,
    String? whisperNote,
    RemoteCompositeMode? compositeMode,
    double? featherWidthRatio,
    double? leftOffsetX,
    double? leftOffsetY,
    double? rightOffsetX,
    double? rightOffsetY,
    bool? showWatermark,
  }) {
    return CollageStudioConfig(
      template: template ?? this.template,
      themeId: themeId ?? this.themeId,
      title: title ?? this.title,
      metaLine: metaLine ?? this.metaLine,
      whisperNote: whisperNote ?? this.whisperNote,
      compositeMode: compositeMode ?? this.compositeMode,
      featherWidthRatio: featherWidthRatio ?? this.featherWidthRatio,
      leftOffsetX: leftOffsetX ?? this.leftOffsetX,
      leftOffsetY: leftOffsetY ?? this.leftOffsetY,
      rightOffsetX: rightOffsetX ?? this.rightOffsetX,
      rightOffsetY: rightOffsetY ?? this.rightOffsetY,
      showWatermark: showWatermark ?? this.showWatermark,
    );
  }
}
