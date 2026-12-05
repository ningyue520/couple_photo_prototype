import 'package:flutter/foundation.dart';

import '../services/album_library_store.dart';
import 'time_capsule_model.dart';

/// 「我们的里程碑」时光纵轴节点类型。
enum MilestoneKind {
  firstPhoto('初见影像'),
  photoCountMilestone('光影序数'),
  firstCouplePhoto('首次同框'),
  togetherDaysMilestone('相伴天数'),
  anniversaryMoment('周年纪念'),
  firstNewYear('共跨新年'),
  firstFootprintCity('首座城市'),
  footprintCitiesMilestone('城市足迹'),
  firstOpenedCapsule('时光来信'),
  firstVoiceNote('声纹记忆'),
  bucketVolume1Complete('百事满卷');

  const MilestoneKind(this.categoryLabel);

  /// 极简归类副标，用于无图节点与导出长卡辅助语义说明。
  final String categoryLabel;
}

/// 单个里程碑时光纵轴节点（纯离线聚合，绝不含回收站、暗室或未启封胶囊信息）。
@immutable
class LoveMilestoneNode {
  const LoveMilestoneNode({
    required this.id,
    required this.kind,
    required this.date,
    required this.dateLabel,
    required this.year,
    required this.badgeLabel,
    required this.title,
    required this.subtitle,
    this.photoEntry,
    this.capsule,
  });

  final String id;
  final MilestoneKind kind;
  final DateTime date;

  /// 标准等宽点分日期：`YYYY.MM.DD`。
  final String dateLabel;

  final int year;

  /// 等宽编号微标，如 `NO.001`、`DAY 100`、`CITY 05`、`VOICE 01`。
  final String badgeLabel;

  final String title;
  final String subtitle;

  /// 关联的公开活跃相册照片条目（可选）。
  final LibraryPhotoEntry? photoEntry;

  /// 关联的已启封时光胶囊信（可选，严格保证 `capsule.isOpened == true`）。
  final TimeCapsuleEntry? capsule;

  bool get hasPhoto => photoEntry != null;
  bool get hasCapsule => capsule != null;

  /// 月日短标签：`MM.DD`。
  String get shortMonthDay =>
      '${date.month.toString().padLeft(2, '0')}.'
      '${date.day.toString().padLeft(2, '0')}';

  /// 将日期格式化为标准点分日期 `YYYY.MM.DD`。
  static String formatDateLabel(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}.'
      '${date.month.toString().padLeft(2, '0')}.'
      '${date.day.toString().padLeft(2, '0')}';

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is LoveMilestoneNode &&
            other.id == id &&
            other.kind == kind &&
            other.date == date &&
            other.dateLabel == dateLabel &&
            other.year == year &&
            other.badgeLabel == badgeLabel &&
            other.title == title &&
            other.subtitle == subtitle &&
            other.photoEntry?.photo.id == photoEntry?.photo.id &&
            other.capsule?.id == capsule?.id;
  }

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    date,
    dateLabel,
    year,
    badgeLabel,
    title,
    subtitle,
    photoEntry?.photo.id,
    capsule?.id,
  );
}
