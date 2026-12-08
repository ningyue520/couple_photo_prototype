import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'bucket_list_model.dart';
import 'text_highlight_span.dart';
import 'voice_note_model.dart';

/// 火漆蜡色与印章纹样（4 套高定实体材质风格）。
enum WaxSealStyle {
  amberHearts(
    storageKey: 'amber_hearts',
    label: '琥珀金双心',
    subtitle: '温润琥珀 · 双心',
    waxColor: Color(0xFFB87B32),
    waxHighlight: Color(0xFFE3B76B),
    waxShadow: Color(0xFF7B4C18),
    emblemColor: Color(0xFFFBE9C8),
    envelopeTint: Color(0xFFF6EFE2),
    linerColor: Color(0xFFEBDCC4),
  ),
  crimsonSea(
    storageKey: 'crimson_sea',
    label: '酒红山海',
    subtitle: '勃艮第红 · 山海',
    waxColor: Color(0xFF933239),
    waxHighlight: Color(0xFFC95A61),
    waxShadow: Color(0xFF5D1A20),
    emblemColor: Color(0xFFF6D9DC),
    envelopeTint: Color(0xFFF7F1EC),
    linerColor: Color(0xFFEAD9D5),
  ),
  pineStar(
    storageKey: 'pine_star',
    label: '松青星月',
    subtitle: '松石青绿 · 星月',
    waxColor: Color(0xFF3A6457),
    waxHighlight: Color(0xFF609283),
    waxShadow: Color(0xFF213F36),
    emblemColor: Color(0xFFDCEEE6),
    envelopeTint: Color(0xFFF1F5F2),
    linerColor: Color(0xFFD8E4DE),
  ),
  terracottaFrame(
    storageKey: 'terracotta_frame',
    label: '暖陶同框',
    subtitle: '暖陶红泥 · 同框',
    waxColor: Color(0xFFB55D44),
    waxHighlight: Color(0xFFDC856A),
    waxShadow: Color(0xFF7A3825),
    emblemColor: Color(0xFFFBE4DB),
    envelopeTint: Color(0xFFF7F0EA),
    linerColor: Color(0xFFECDBD2),
  );

  const WaxSealStyle({
    required this.storageKey,
    required this.label,
    required this.subtitle,
    required this.waxColor,
    required this.waxHighlight,
    required this.waxShadow,
    required this.emblemColor,
    required this.envelopeTint,
    required this.linerColor,
  });

  final String storageKey;
  final String label;
  final String subtitle;
  final Color waxColor;
  final Color waxHighlight;
  final Color waxShadow;
  final Color emblemColor;
  final Color envelopeTint;
  final Color linerColor;

  static WaxSealStyle fromStorage(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    for (final style in WaxSealStyle.values) {
      if (style.storageKey == cleaned || style.label == raw?.trim()) {
        return style;
      }
    }
    return WaxSealStyle.amberHearts;
  }
}

/// 时光胶囊信封存状态。
enum TimeCapsuleStatus {
  sealed('sealed', '待启封'),
  opened('opened', '已启封'),
  openedEarly('opened_early', '提前启封');

  const TimeCapsuleStatus(this.storageKey, this.label);

  final String storageKey;
  final String label;

  static TimeCapsuleStatus fromStorage(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    for (final status in TimeCapsuleStatus.values) {
      if (status.storageKey == cleaned) return status;
    }
    return TimeCapsuleStatus.sealed;
  }
}

/// 离线「火漆时光胶囊信」实体模型，持久化于 `rituals_state.json['timeCapsules']`。
@immutable
class TimeCapsuleEntry {
  const TimeCapsuleEntry({
    required this.id,
    required this.title,
    required this.body,
    this.senderLabel = '',
    this.sealStyle = WaxSealStyle.amberHearts,
    required this.createdAtMs,
    required this.unlockAtMs,
    this.attachedPhotoPaths = const <String>[],
    this.status = TimeCapsuleStatus.sealed,
    this.openedAtMs,
    this.isFromPartner = false,
    this.linkedAnniversaryTitle,
    this.voiceNote,
    this.sealedCiphertextB64,
    this.highlights = const <TextHighlightSpan>[],
    this.allowEarlyOpen = true,
  });

  final String id;
  final String title;
  final String body;
  final String senderLabel;
  final WaxSealStyle sealStyle;
  final int createdAtMs;
  final int unlockAtMs;
  final List<String> attachedPhotoPaths;
  final TimeCapsuleStatus status;
  final int? openedAtMs;
  final bool isFromPartner;
  final String? linkedAnniversaryTitle;
  final VoiceNoteAttachment? voiceNote;

  /// V11.2 未启封远程伴侣胶囊的密文封装（启封前绝不将明文 `body` 落盘，启封瞬间才解密还原）。
  final String? sealedCiphertextB64;

  /// V11.3 正文莫兰迪选字高亮区间（兼容老数据默认空列表）。
  final List<TextHighlightSpan> highlights;

  /// 是否允许在到期日前执行「紧急提前启封」（默认 `true` 保持向后兼容；伴侣加密胶囊由 `canEarlyOpen` 进一步硬拦截）。
  final bool allowEarlyOpen;

  bool get isSealed => status == TimeCapsuleStatus.sealed;
  bool get isOpened => status != TimeCapsuleStatus.sealed;
  bool get isOpenedEarly => status == TimeCapsuleStatus.openedEarly;
  bool get hasVoiceNote => voiceNote != null;
  bool get hasSealedCiphertext =>
      sealedCiphertextB64 != null && sealedCiphertextB64!.trim().isNotEmpty;

  /// 是否允许提前启封：必须处于未启封态、发送方允许提前启封，且禁止提前破封伴侣寄来的密文胶囊。
  bool get canEarlyOpen =>
      isSealed && allowEarlyOpen && !(isFromPartner && hasSealedCiphertext);

  DateTime get createdAt => DateTime.fromMillisecondsSinceEpoch(createdAtMs);
  DateTime get unlockAt => DateTime.fromMillisecondsSinceEpoch(unlockAtMs);
  DateTime? get openedAt => openedAtMs != null && openedAtMs! > 0
      ? DateTime.fromMillisecondsSinceEpoch(openedAtMs!)
      : null;

  String get createdDayKey => createdAtMs > 0 ? formatBucketDayKey(createdAt) : '';
  String get unlockDayKey => unlockAtMs > 0 ? formatBucketDayKey(unlockAt) : '';
  String? get openedDayKey =>
      openedAt == null ? null : formatBucketDayKey(openedAt!);

  /// 启封年份（用于珍藏馆「时光信笺陈列架」按年份分组）。
  int get archiveYear {
    final dt = openedAt ?? (unlockAtMs > 0 ? unlockAt : createdAt);
    return dt.year;
  }

  /// 是否已到达解封时刻（严格精确到毫秒：`now >= unlockAtMs`）。
  bool isDueAt(DateTime now) {
    if (!isSealed) return false;
    if (unlockAtMs <= 0) return false;
    return now.millisecondsSinceEpoch >= unlockAtMs;
  }

  /// 距离解封时刻的精确剩余时长（已到期或已启封返回 `Duration.zero`）。
  Duration remainingDurationAt(DateTime now) {
    if (!isSealed || unlockAtMs <= 0) return Duration.zero;
    final diffMs = unlockAtMs - now.millisecondsSinceEpoch;
    if (diffMs <= 0) return Duration.zero;
    return Duration(milliseconds: diffMs);
  }

  /// 精细化倒计时展示文案：
  /// - 已到期：`已到期 · 点击破蜡启封`
  /// - `< 1 分钟`：`不到 1 分钟`（`<= 10s`）或 `XX 秒后`
  /// - `< 1 小时`：`还有 X 分钟`
  /// - `< 24 小时`：`还有 X 小时 Y 分钟`
  /// - `>= 1 天`：`还有 N 天 · YYYY.MM.DD HH:mm`
  String countdownLabelAt(DateTime now) {
    if (isDueAt(now)) return '已到期 · 点击破蜡启封';
    final rem = remainingDurationAt(now);
    final totalSecs = (rem.inMilliseconds / 1000).ceil();
    if (totalSecs <= 0) return '已到期 · 点击破蜡启封';
    if (totalSecs < 60) {
      return totalSecs <= 10 ? '不到 1 分钟' : '$totalSecs 秒后';
    }
    final totalMins = (totalSecs / 60).ceil();
    if (totalMins < 60) {
      return '还有 $totalMins 分钟';
    }
    final totalHours = totalMins ~/ 60;
    final remMins = totalMins % 60;
    if (totalHours < 24) {
      return remMins == 0
          ? '还有 $totalHours 小时'
          : '还有 $totalHours 小时 $remMins 分钟';
    }
    final days = rem.inHours ~/ 24;
    return '还有 ${days < 1 ? 1 : days} 天 · ${formatDotDateTime(unlockAtMs)}';
  }

  /// 距离解封日还剩多少天（已到期或已启封返回 0；不足 1 天但未到期返回 1）。
  int daysRemainingAt(DateTime now) {
    if (!isSealed || unlockAtMs <= 0) return 0;
    final rem = remainingDurationAt(now);
    if (rem <= Duration.zero) return 0;
    final days = rem.inHours ~/ 24;
    return days > 0 ? days : 1;
  }

  /// 封存至启封跨越的天数（至少显示 1 天）。
  int daysSpannedAt([DateTime? reference]) {
    if (createdAtMs <= 0) return 1;
    final end = openedAt ?? reference ?? DateTime.now();
    final startDay = DateTime(createdAt.year, createdAt.month, createdAt.day);
    final endDay = DateTime(end.year, end.month, end.day);
    final diff = endDay.difference(startDay).inDays;
    return diff >= 1 ? diff : 1;
  }

  static String formatDotDate(int ms) {
    if (ms <= 0 || ms > 4102444800000) return '—';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}';
  }

  /// 格式化精确到分钟的时间：`YYYY.MM.DD HH:mm`。
  static String formatDotDateTime(int ms) {
    if (ms <= 0 || ms > 4102444800000) return '—';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  /// 格式化时分：`HH:mm`。
  static String formatHourMinute(DateTime dt) {
    return '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  TimeCapsuleEntry copyWith({
    String? id,
    String? title,
    String? body,
    String? senderLabel,
    WaxSealStyle? sealStyle,
    int? createdAtMs,
    int? unlockAtMs,
    List<String>? attachedPhotoPaths,
    TimeCapsuleStatus? status,
    int? openedAtMs,
    bool clearOpenedAt = false,
    bool? isFromPartner,
    String? linkedAnniversaryTitle,
    bool clearLinkedAnniversary = false,
    VoiceNoteAttachment? voiceNote,
    bool clearVoiceNote = false,
    String? sealedCiphertextB64,
    bool clearSealedCiphertext = false,
    List<TextHighlightSpan>? highlights,
    bool? allowEarlyOpen,
  }) {
    final nextLinked = clearLinkedAnniversary
        ? null
        : (linkedAnniversaryTitle ?? this.linkedAnniversaryTitle);
    final nextSealed = clearSealedCiphertext
        ? null
        : (sealedCiphertextB64 ?? this.sealedCiphertextB64);
    final trimmedSealed = nextSealed?.trim().isEmpty == true
        ? null
        : nextSealed?.trim();
    final nextBody = body ?? this.body;
    final nextStatus = status ?? this.status;
    final isSealedEncrypted =
        nextStatus == TimeCapsuleStatus.sealed && trimmedSealed != null;
    final List<TextHighlightSpan> nextHighlights;
    if (isSealedEncrypted) {
      nextHighlights = const <TextHighlightSpan>[];
    } else if (highlights != null) {
      nextHighlights = TextHighlightSpan.normalizeForText(highlights, nextBody);
    } else if (body != null && body != this.body) {
      nextHighlights = TextHighlightSpan.normalizeForText(
        this.highlights,
        nextBody,
      );
    } else {
      nextHighlights = this.highlights;
    }
    return TimeCapsuleEntry(
      id: id ?? this.id,
      title: title ?? this.title,
      body: isSealedEncrypted ? '' : nextBody,
      senderLabel: senderLabel ?? this.senderLabel,
      sealStyle: sealStyle ?? this.sealStyle,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      unlockAtMs: unlockAtMs ?? this.unlockAtMs,
      attachedPhotoPaths: attachedPhotoPaths == null
          ? this.attachedPhotoPaths
          : List<String>.unmodifiable(attachedPhotoPaths),
      status: nextStatus,
      openedAtMs: clearOpenedAt ? null : (openedAtMs ?? this.openedAtMs),
      isFromPartner: isFromPartner ?? this.isFromPartner,
      linkedAnniversaryTitle: nextLinked?.trim().isEmpty == true
          ? null
          : nextLinked?.trim(),
      voiceNote: clearVoiceNote ? null : (voiceNote ?? this.voiceNote),
      sealedCiphertextB64: trimmedSealed,
      highlights: nextHighlights,
      allowEarlyOpen: allowEarlyOpen ?? this.allowEarlyOpen,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'title': title,
    'body': (isSealed && hasSealedCiphertext) ? '' : body,
    if (senderLabel.trim().isNotEmpty) 'senderLabel': senderLabel.trim(),
    'sealStyle': sealStyle.storageKey,
    'createdAtMs': createdAtMs,
    'unlockAtMs': unlockAtMs,
    if (attachedPhotoPaths.isNotEmpty) 'attachedPhotoPaths': attachedPhotoPaths,
    'status': status.storageKey,
    if (openedAtMs != null && openedAtMs! > 0) 'openedAtMs': openedAtMs,
    if (isFromPartner) 'isFromPartner': true,
    if (linkedAnniversaryTitle != null &&
        linkedAnniversaryTitle!.trim().isNotEmpty)
      'linkedAnniversaryTitle': linkedAnniversaryTitle!.trim(),
    if (voiceNote != null) 'voiceNote': voiceNote!.toJson(),
    if (sealedCiphertextB64 != null && sealedCiphertextB64!.trim().isNotEmpty)
      'sealedCiphertextB64': sealedCiphertextB64!.trim(),
    if (highlights.isNotEmpty && !(isSealed && hasSealedCiphertext))
      'highlights': highlights.map((h) => h.toJson()).toList(growable: false),
    if (!allowEarlyOpen) 'allowEarlyOpen': false,
  };

  static TimeCapsuleEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    if (id.isEmpty) return null;
    final rawTitle = raw['title']?.toString().trim() ?? '';
    final title = rawTitle.isNotEmpty ? rawTitle : '未命名时光胶囊';
    final body = raw['body']?.toString() ?? '';
    final senderLabel = raw['senderLabel']?.toString().trim() ?? '';
    final sealStyle = WaxSealStyle.fromStorage(raw['sealStyle']?.toString());
    final rawCreated = raw['createdAtMs'];
    final createdAtMs = rawCreated is num && rawCreated.isFinite && rawCreated >= 0
        ? rawCreated.toInt()
        : 0;
    final rawUnlock = raw['unlockAtMs'];
    final unlockAtMs = rawUnlock is num && rawUnlock.isFinite && rawUnlock >= 0
        ? rawUnlock.toInt()
        : 0;
    final rawOpened = raw['openedAtMs'];
    final openedAtMs = rawOpened is num && rawOpened.isFinite && rawOpened > 0
        ? rawOpened.toInt()
        : null;
    final status = TimeCapsuleStatus.fromStorage(raw['status']?.toString());
    final isFromPartner = raw['isFromPartner'] == true;
    final linked = raw['linkedAnniversaryTitle']?.toString().trim();

    final paths = <String>[];
    final rawPaths = raw['attachedPhotoPaths'];
    if (rawPaths is List) {
      for (final item in rawPaths) {
        final p = item?.toString().trim() ?? '';
        if (p.isNotEmpty && !isForbiddenVaultPath(p)) {
          paths.add(p);
        }
      }
    }

    final sealedCipher = () {
      final s = raw['sealedCiphertextB64']?.toString().trim();
      return (s != null && s.isNotEmpty) ? s : null;
    }();
    final isSealedEncrypted =
        status == TimeCapsuleStatus.sealed && sealedCipher != null;

    return TimeCapsuleEntry(
      id: id,
      title: title,
      body: isSealedEncrypted ? '' : body,
      senderLabel: senderLabel,
      sealStyle: sealStyle,
      createdAtMs: createdAtMs,
      unlockAtMs: unlockAtMs,
      attachedPhotoPaths: List<String>.unmodifiable(paths),
      status: status,
      openedAtMs: openedAtMs,
      isFromPartner: isFromPartner,
      linkedAnniversaryTitle: linked != null && linked.isNotEmpty
          ? linked
          : null,
      voiceNote: VoiceNoteAttachment.fromJson(raw['voiceNote']),
      sealedCiphertextB64: sealedCipher,
      highlights: isSealedEncrypted
          ? const <TextHighlightSpan>[]
          : TextHighlightSpan.parseList(raw['highlights'], text: body),
      allowEarlyOpen: raw['allowEarlyOpen'] != false,
    );
  }

  /// 统一暗室与路径穿越守卫（覆盖段首/段中相对路径、`.wyv`/`.wyvm`/`.withyou` 及 `..` 穿越）。
  static bool isForbiddenVaultPath(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    final lower = trimmed.replaceAll('\\', '/').toLowerCase();
    if (lower.contains('\u0000')) return true;
    if (lower == '..' ||
        lower.startsWith('../') ||
        lower.endsWith('/..') ||
        lower.contains('/../')) {
      return true;
    }
    const forbiddenSegments = <String>[
      'private_vault/',
      'vault_media/',
      'vault_thumbs/',
      'vault_staging/',
      'restore_tx/',
      'decoy_vault/',
    ];
    for (final seg in forbiddenSegments) {
      if (lower.startsWith(seg) || lower.contains('/$seg')) {
        return true;
      }
    }
    return lower.endsWith('.wyv') ||
        lower.endsWith('.wyvm') ||
        lower.endsWith('.withyou');
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is TimeCapsuleEntry &&
            other.id == id &&
            other.title == title &&
            other.body == body &&
            other.senderLabel == senderLabel &&
            other.sealStyle == sealStyle &&
            other.createdAtMs == createdAtMs &&
            other.unlockAtMs == unlockAtMs &&
            listEquals(other.attachedPhotoPaths, attachedPhotoPaths) &&
            other.status == status &&
            other.openedAtMs == openedAtMs &&
            other.isFromPartner == isFromPartner &&
            other.linkedAnniversaryTitle == linkedAnniversaryTitle &&
            other.voiceNote == voiceNote &&
            other.sealedCiphertextB64 == sealedCiphertextB64 &&
            listEquals(other.highlights, highlights) &&
            other.allowEarlyOpen == allowEarlyOpen;
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    body,
    senderLabel,
    sealStyle,
    createdAtMs,
    unlockAtMs,
    Object.hashAll(attachedPhotoPaths),
    status,
    openedAtMs,
    isFromPartner,
    linkedAnniversaryTitle,
    voiceNote,
    sealedCiphertextB64,
    Object.hashAll(highlights),
    allowEarlyOpen,
  );
}
