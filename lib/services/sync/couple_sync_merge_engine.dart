import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../models/couple_space_model.dart';
import '../../models/text_highlight_span.dart';
import 'couple_sync_protocol.dart';

/// 同步安全红线违规异常（命中暗室物理隔离、路径穿越或越权隐私泄露）。
class SyncSecurityViolationException implements Exception {
  const SyncSecurityViolationException({
    required this.code,
    required this.message,
    this.offendingField = '',
  });

  final String code;
  final String message;
  final String offendingField;

  @override
  String toString() =>
      'SyncSecurityViolationException($code, field=$offendingField): $message';
}

/// 安全守卫校验结果。
@immutable
class SyncSecurityCheckResult {
  const SyncSecurityCheckResult.ok()
    : isAllowed = true,
      violationCode = null,
      reason = null,
      offendingField = null;

  const SyncSecurityCheckResult.blocked({
    required this.violationCode,
    required this.reason,
    this.offendingField,
  }) : isAllowed = false;

  final bool isAllowed;
  final String? violationCode;
  final String? reason;
  final String? offendingField;
}

/// 零信任同步安全守卫：代码层物理硬隔离暗室（Vault）并拦截路径穿越与隐私越界。
///
/// 所有入站与出站 [SyncOp] 在落盘、入队、加密或合并前必须经过本守卫放行。
abstract final class SyncSecurityGuard {
  /// 技术暗室标识（在任何字段中均 100% 硬拦截，含 `.wyv`/`.wyvm`/`.withyou`/`vault_staging`/`restore_tx`/`decoy`）。
  static final RegExp _vaultStrictTechnicalPattern = RegExp(
    r'(^|[^a-z0-9])(wyv|wyvm|vault_media|vault_state|vault_key|vault_header|vault_voice_tmp|vault_thumb|vault_backup|vault_staging|private_vault|secret_vault|user_vault|decoy_vault|vault_decoy|restore_tx)([^a-z0-9]|$)',
    caseSensitive: false,
  );

  /// 独立词 `vault`/`decoy`（路径、标识、键名中 100% 拦截；自然语言配文中允许非路径形态英文短语如 "Bank vault"）。
  static final RegExp _vaultGenericTokenPattern = RegExp(
    r'(^|[^a-z0-9])(vault|decoy)([^a-z0-9]|$)',
    caseSensitive: false,
  );

  static const Set<String> _naturalLanguageFieldNames = <String>{
    'caption',
    'text',
    'note',
    'title',
    'reason',
    'summarytext',
    'teasertitle',
    'surpriseteasertitle',
    'location',
    'weathertag',
    'spacename',
    'spacetitle',
  };

  static final RegExp _unicodeEscapePattern = RegExp(
    r'\\u([0-9a-fA-F]{4})',
  );

  static final RegExp _percentBytePattern = RegExp(r'%([0-9a-fA-F]{2})');

  static final RegExp _vaultExtensionPattern = RegExp(
    r'\.(wyv|wyvm|withyou)(\b|$)',
    caseSensitive: false,
  );

  static bool _isNaturalLanguageField(String fieldPath) {
    final lower = fieldPath.trim().toLowerCase();
    if (lower.isEmpty) return false;
    final lastDot = lower.lastIndexOf('.');
    final leaf = lastDot >= 0 ? lower.substring(lastDot + 1) : lower;
    return _naturalLanguageFieldNames.contains(leaf);
  }

  static final RegExp _traversalPattern = RegExp(
    r'(^|[/\\])\.\.([/\\]|$)|[/\\]\.\.|^\.\.$',
  );

  static final RegExp _forbiddenAbsolutePathPattern = RegExp(
    r'^(/data/data/|/data/user/|/etc/|/proc/|/sys/|file://|[a-zA-Z]:[/\\])',
    caseSensitive: false,
  );

  /// 检查单个字符串是否包含暗室（Vault）线索、路径穿越或非法系统路径。
  static SyncSecurityCheckResult validateTextValue(
    String value, {
    required String fieldPath,
  }) {
    if (value.isEmpty) return const SyncSecurityCheckResult.ok();
    if (value.contains('\u0000')) {
      return SyncSecurityCheckResult.blocked(
        violationCode: 'null_byte_injection',
        reason: '检测到非法空字节注入',
        offendingField: fieldPath,
      );
    }

    final decodedPercent = _decodePercentMultiPass(value);
    final decodedEscapes = _decodeEscapes(decodedPercent);
    final allowNaturalEnglish = _isNaturalLanguageField(fieldPath);
    for (final candidate in <String>{value, decodedPercent, decodedEscapes}) {
      final normalized = candidate.replaceAll('\\', '/');
      final lowerNorm = normalized.toLowerCase();
      final hitVaultPath =
          lowerNorm.contains('vault/') ||
          lowerNorm.contains('/vault') ||
          lowerNorm.contains('decoy/') ||
          lowerNorm.contains('/decoy');
      final hitGenericVault =
          !allowNaturalEnglish && _vaultGenericTokenPattern.hasMatch(normalized);
      if (_vaultExtensionPattern.hasMatch(normalized) ||
          _vaultStrictTechnicalPattern.hasMatch(normalized) ||
          hitVaultPath ||
          hitGenericVault) {
        return SyncSecurityCheckResult.blocked(
          violationCode: 'vault_isolation_violation',
          reason: '严禁任何加密暗室（Vault）数据或路径进入同步通道',
          offendingField: fieldPath,
        );
      }
      if (_traversalPattern.hasMatch(candidate) ||
          _traversalPattern.hasMatch(normalized) ||
          normalized.contains('/../') ||
          normalized.startsWith('../') ||
          normalized.endsWith('/..')) {
        return SyncSecurityCheckResult.blocked(
          violationCode: 'path_traversal_blocked',
          reason: '检测到非法路径穿越序列（..）',
          offendingField: fieldPath,
        );
      }
      if (_forbiddenAbsolutePathPattern.hasMatch(candidate) ||
          _forbiddenAbsolutePathPattern.hasMatch(normalized)) {
        return SyncSecurityCheckResult.blocked(
          violationCode: 'forbidden_absolute_path',
          reason: '同步载荷禁止携带宿主绝对文件系统路径',
          offendingField: fieldPath,
        );
      }
    }

    return const SyncSecurityCheckResult.ok();
  }

  /// 深度递归审计 [SyncOp] 的全部标识、操作类型、载荷键值与未知透传字段。
  static SyncSecurityCheckResult validateOp(SyncOp op) {
    final checks = <({String path, String value})>[
      (path: 'opId', value: op.opId),
      (path: 'spaceId', value: op.spaceId),
      (path: 'authorMemberId', value: op.authorMemberId),
      (path: 'deviceId', value: op.deviceId),
      (path: 'entityId', value: op.entityId),
      (path: 'type', value: op.effectiveWireType),
      (path: 'layer', value: op.layer.storageValue),
    ];
    for (final item in checks) {
      final res = validateTextValue(item.value, fieldPath: item.path);
      if (!res.isAllowed) return res;
    }

    final visited = <int>[0];
    final payloadCheck = _scanObject(
      op.payload,
      'payload',
      depth: 0,
      visitedNodes: visited,
    );
    if (!payloadCheck.isAllowed) return payloadCheck;

    final unknownCheck = _scanObject(
      op.unknownFields,
      'unknownFields',
      depth: 0,
      visitedNodes: visited,
    );
    if (!unknownCheck.isAllowed) return unknownCheck;

    return const SyncSecurityCheckResult.ok();
  }

  /// 断言单个标识或配置文本字段安全；命中暗室/路径穿越/绝对路径立即抛 [SyncSecurityViolationException]。
  static void assertSafeText(
    String value, {
    required String fieldPath,
  }) {
    final result = validateTextValue(value, fieldPath: fieldPath);
    if (!result.isAllowed) {
      throw SyncSecurityViolationException(
        code: result.violationCode ?? 'security_violation',
        message: result.reason ?? '字段未通过同步安全审计',
        offendingField: result.offendingField ?? fieldPath,
      );
    }
  }

  /// 断言 [SyncOp] 安全；违规则抛出 [SyncSecurityViolationException]。
  static void assertSafeOp(SyncOp op) {
    final result = validateOp(op);
    if (!result.isAllowed) {
      throw SyncSecurityViolationException(
        code: result.violationCode ?? 'security_violation',
        message: result.reason ?? '操作未通过同步安全审计',
        offendingField: result.offendingField ?? '',
      );
    }
  }

  /// 校验 [op] 是否允许发送给伴侣成员（区分「伴侣设备」与「我自己的第二台设备」）。
  ///
  /// - `personal` 个人私享层：仅可同步给同一 `memberId` 的多设备，绝不发给伴侣；
  /// - `surpriseDraft` 惊喜筹备草稿 / 未揭晓惊喜盲盒相册：在揭晓前绝不发给伴侣；
  /// - `albumSurpriseReveal` 揭晓操作本身允许下发，以触发伴侣端开启惊喜。
  static bool canDeliverToPartner(
    SyncOp op, {
    required Map<String, SharedAlbumMeta> albumMetas,
  }) {
    if (!validateOp(op).isAllowed) return false;
    if (op.type == SyncOpType.albumSurpriseReveal ||
        op.type == SyncOpType.spaceUnbind ||
        op.type == SyncOpType.deviceAnnounce ||
        op.type == SyncOpType.deviceRevoke) {
      return true;
    }
    if (op.layer == SpaceIsolationLayer.personal) return false;
    if (op.layer == SpaceIsolationLayer.surpriseDraft) return false;

    final albumId = _extractAlbumId(op);
    if (albumId.isNotEmpty) {
      final meta = albumMetas[albumId];
      if (meta != null) {
        if (meta.layer == SpaceIsolationLayer.personal) return false;
        if (meta.isSealedSurprise) return false;
      }
    }
    return true;
  }

  /// 校验 [op] 是否允许同步给当前成员自己的另一台设备（如手机 ↔ 平板）。
  static bool canDeliverToOwnDevice(SyncOp op) => validateOp(op).isAllowed;

  /// 校验密文信封外壳不包含任何业务明文或暗室特征词（用于红队零明文审计）。
  static bool isEnvelopeOpaque(
    SyncEnvelopeV1 envelope, {
    Iterable<String> forbiddenPlaintexts = const <String>[],
  }) {
    final wireJson = jsonEncode(envelope.toJson());
    final lower = wireJson.toLowerCase();
    if (lower.contains('vault') ||
        lower.contains('.wyv') ||
        lower.contains('decoy')) {
      return false;
    }
    for (final secret in forbiddenPlaintexts) {
      final trimmed = secret.trim();
      if (trimmed.isEmpty) continue;
      if (wireJson.contains(trimmed)) return false;
    }
    return true;
  }

  static const int _maxCollectionLength = 1024;
  static const int _maxTotalScannedNodes = 4096;

  static SyncSecurityCheckResult _scanObject(
    Object? value,
    String path, {
    required int depth,
    required List<int> visitedNodes,
  }) {
    if (depth > 16) {
      return SyncSecurityCheckResult.blocked(
        violationCode: 'payload_nesting_too_deep',
        reason: '同步载荷嵌套深度超过安全上限',
        offendingField: path,
      );
    }
    visitedNodes[0] += 1;
    if (visitedNodes[0] > _maxTotalScannedNodes) {
      return SyncSecurityCheckResult.blocked(
        violationCode: 'payload_too_large',
        reason: '同步载荷递归节点总数超过安全上限',
        offendingField: path,
      );
    }
    if (value == null) return const SyncSecurityCheckResult.ok();
    if (value is String) {
      return validateTextValue(value, fieldPath: path);
    }
    if (value is Map) {
      if (value.length > _maxCollectionLength) {
        return SyncSecurityCheckResult.blocked(
          violationCode: 'payload_collection_too_large',
          reason: '同步载荷映射表项数超过安全上限',
          offendingField: path,
        );
      }
      for (final entry in value.entries) {
        final keyStr = entry.key.toString();
        final keyCheck = validateTextValue(keyStr, fieldPath: '$path.$keyStr');
        if (!keyCheck.isAllowed) return keyCheck;
        final valCheck = _scanObject(
          entry.value,
          '$path.$keyStr',
          depth: depth + 1,
          visitedNodes: visitedNodes,
        );
        if (!valCheck.isAllowed) return valCheck;
      }
      return const SyncSecurityCheckResult.ok();
    }
    if (value is Iterable) {
      var idx = 0;
      for (final item in value) {
        if (idx >= _maxCollectionLength) {
          return SyncSecurityCheckResult.blocked(
            violationCode: 'payload_collection_too_large',
            reason: '同步载荷列表长度超过安全上限',
            offendingField: path,
          );
        }
        final itemCheck = _scanObject(
          item,
          '$path[$idx]',
          depth: depth + 1,
          visitedNodes: visitedNodes,
        );
        if (!itemCheck.isAllowed) return itemCheck;
        idx += 1;
      }
      return const SyncSecurityCheckResult.ok();
    }
    return const SyncSecurityCheckResult.ok();
  }

  static String _decodeEscapes(String raw) {
    var current = raw.replaceAll(r'\/', '/');
    if (current.contains(r'\u')) {
      current = current.replaceAllMapped(_unicodeEscapePattern, (m) {
        final code = int.tryParse(m.group(1)!, radix: 16);
        return code == null ? m.group(0)! : String.fromCharCode(code);
      });
    }
    return _decodePercentMultiPass(current);
  }

  static String _decodePercentMultiPass(String raw) {
    var current = raw;
    for (var pass = 0; pass < 3; pass++) {
      if (!current.contains('%')) break;
      var decoded = current;
      try {
        decoded = Uri.decodeComponent(current);
      } catch (_) {
        // 含孤立非法百分号（如 "100%_%76ault"）时，逐个局部解码合法 %XX 序列防绕过。
        decoded = current.replaceAllMapped(_percentBytePattern, (m) {
          final byte = int.tryParse(m.group(1)!, radix: 16);
          if (byte == null) return m.group(0)!;
          return String.fromCharCode(byte);
        });
      }
      if (decoded == current) break;
      current = decoded;
    }
    return current;
  }

  static String _extractAlbumId(SyncOp op) {
    final fromPayload = op.payload['albumId'];
    if (fromPayload is String && fromPayload.trim().isNotEmpty) {
      return fromPayload.trim();
    }
    if (op.type == SyncOpType.albumMetaUpdate ||
        op.type == SyncOpType.albumSurpriseReveal) {
      return op.entityId;
    }
    return '';
  }
}

/// 单条操作合并裁决结果分类。
enum MergeApplyOutcome {
  applied,
  duplicateIgnored,
  staleIgnored,
  blockedByFavoriteProtectionLock,
  blockedByCuratorGuard,
  blockedBySecurityGuard,
  unknownOpPreserved,
}

/// 单条 [SyncOp] 应用后的结构化结果。
@immutable
class MergeApplyResult {
  const MergeApplyResult({
    required this.opId,
    required this.outcome,
    this.canonicalEntityId = '',
    this.deleteGuardDecision,
    this.message = '',
  });

  final String opId;
  final MergeApplyOutcome outcome;
  final String canonicalEntityId;
  final DeleteGuardDecision? deleteGuardDecision;
  final String message;

  bool get didMutateState => outcome == MergeApplyOutcome.applied;
}

class _LwwBoolSlot {
  _LwwBoolSlot({required this.value, required this.hlc});
  bool value;
  HlcTimestamp hlc;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'value': value,
    'hlc': hlc.toJson(),
  };

  factory _LwwBoolSlot.fromJson(Map<String, dynamic> json) => _LwwBoolSlot(
    value: (json['value'] as bool?) ?? false,
    hlc: HlcTimestamp.fromJson(json['hlc']),
  );
}

class _TrashClockSlot {
  _TrashClockSlot({
    required this.isTrashed,
    required this.hlc,
    required this.actorMemberId,
    required this.confirmedByBoth,
    required this.atMs,
    this.reason = '',
  });

  bool isTrashed;
  HlcTimestamp hlc;
  String actorMemberId;
  bool confirmedByBoth;
  int atMs;
  String reason;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'isTrashed': isTrashed,
    'hlc': hlc.toJson(),
    'actorMemberId': actorMemberId,
    'confirmedByBoth': confirmedByBoth,
    'atMs': atMs,
    'reason': reason,
  };

  factory _TrashClockSlot.fromJson(Map<String, dynamic> json) =>
      _TrashClockSlot(
        isTrashed: (json['isTrashed'] as bool?) ?? false,
        hlc: HlcTimestamp.fromJson(json['hlc']),
        actorMemberId: (json['actorMemberId'] as String?) ?? '',
        confirmedByBoth: (json['confirmedByBoth'] as bool?) ?? false,
        atMs: (json['atMs'] as num?)?.toInt() ?? 0,
        reason: (json['reason'] as String?) ?? '',
      );
}

class _PendingDiaryReceipts {
  _PendingDiaryReceipts();

  final Map<String, int> read = <String, int>{};
  final Map<String, int> listened = <String, int>{};

  Map<String, dynamic> toJson() => <String, dynamic>{
    'read': Map<String, int>.from(read),
    'listened': Map<String, int>.from(listened),
  };

  factory _PendingDiaryReceipts.fromJson(Map<String, dynamic> json) {
    final p = _PendingDiaryReceipts();
    final r = json['read'];
    if (r is Map) {
      for (final e in r.entries) {
        p.read[e.key.toString()] = (e.value as num?)?.toInt() ?? 0;
      }
    }
    final l = json['listened'];
    if (l is Map) {
      for (final e in l.entries) {
        p.listened[e.key.toString()] = (e.value as num?)?.toInt() ?? 0;
      }
    }
    return p;
  }
}

/// 单个成员对某条交换日记的最新莫兰迪高亮槽位（暂存未预合并的合法原始 spans，支持离线并发区间并集与因果取代）。
class _DiaryMemberHighlightSlot {
  const _DiaryMemberHighlightSlot({
    required this.memberId,
    required this.spans,
    required this.hlc,
    this.baseHlc,
  });

  final String memberId;
  final List<TextHighlightSpan> spans;
  final HlcTimestamp hlc;
  final HlcTimestamp? baseHlc;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'memberId': memberId,
    'spans': spans.map((s) => s.toJson()).toList(growable: false),
    'hlc': hlc.toJson(),
    if (baseHlc != null) 'baseHlc': baseHlc!.toJson(),
  };

  static _DiaryMemberHighlightSlot? tryFromJson(
    Object? raw, {
    String fallbackMemberId = '',
  }) {
    if (raw is! Map) return null;
    try {
      final hlc = HlcTimestamp.fromJson(raw['hlc']);
      HlcTimestamp? parsedBase;
      if (raw['baseHlc'] != null) {
        try {
          parsedBase = HlcTimestamp.fromJson(raw['baseHlc']);
        } catch (_) {
          parsedBase = null;
        }
      }
      final rawMember = raw['memberId'];
      final memberId = rawMember is String && rawMember.trim().isNotEmpty
          ? rawMember.trim()
          : fallbackMemberId;
      return _DiaryMemberHighlightSlot(
        memberId: memberId,
        spans: TextHighlightSpan.parseUnmergedRaw(raw['spans']),
        hlc: hlc,
        baseHlc: parsedBase,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 乱序先到的高亮暂存容器（保留未预合并的成员槽位，待 `diaryAppend` 到达拿到正文后再统一按字素簇对齐合并，100% 严守交换律）。
class _PendingDiaryHighlightSlot {
  const _PendingDiaryHighlightSlot({
    required this.memberSlots,
    required this.latestHlc,
  });

  final Map<String, _DiaryMemberHighlightSlot> memberSlots;
  final HlcTimestamp latestHlc;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'latestHlc': latestHlc.toJson(),
    'memberSlots': <String, dynamic>{
      for (final k in (memberSlots.keys.toList()..sort()))
        k: memberSlots[k]!.toJson(),
    },
  };

  static _PendingDiaryHighlightSlot? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    try {
      // 兼容新格式（memberSlots）与旧测试/快照格式（spans + hlc）
      final rawSlots = raw['memberSlots'];
      if (rawSlots is Map) {
        final parsedSlots = <String, _DiaryMemberHighlightSlot>{};
        HlcTimestamp? maxHlc;
        for (final entry in rawSlots.entries) {
          final key = entry.key.toString();
          final slot = _DiaryMemberHighlightSlot.tryFromJson(
            entry.value,
            fallbackMemberId: key,
          );
          if (slot != null) {
            parsedSlots[key] = slot;
            if (maxHlc == null || slot.hlc > maxHlc) {
              maxHlc = slot.hlc;
            }
          }
        }
        if (parsedSlots.isEmpty) return null;
        final declaredLatest = raw['latestHlc'] != null
            ? HlcTimestamp.fromJson(raw['latestHlc'])
            : maxHlc!;
        return _PendingDiaryHighlightSlot(
          memberSlots: parsedSlots,
          latestHlc: declaredLatest > maxHlc! ? declaredLatest : maxHlc,
        );
      }
      final hlc = HlcTimestamp.fromJson(raw['hlc']);
      final spans = TextHighlightSpan.parseUnmergedRaw(raw['spans']);
      return _PendingDiaryHighlightSlot(
        memberSlots: <String, _DiaryMemberHighlightSlot>{
          '_legacy': _DiaryMemberHighlightSlot(
            memberId: '_legacy',
            spans: spans,
            hlc: hlc,
          ),
        },
        latestHlc: hlc,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 字段级确定性 CRDT 双人共管合并引擎。
///
/// 满足交换律、结合律与幂等律：无论百组并发冲突操作如何乱序到达、重复重投
/// 或在断网重连后批量回放，双端最终状态均严格收敛至完全一致的确定性指纹。
class CoupleSyncMergeEngine {
  CoupleSyncMergeEngine({
    this.protectMutualFavorites = true,
    this.protectPartnerLiked = true,
  });

  final bool protectMutualFavorites;
  final bool protectPartnerLiked;

  final Map<String, SharedAlbumMeta> _albums = <String, SharedAlbumMeta>{};
  final Map<String, HlcTimestamp> _albumClocks = <String, HlcTimestamp>{};
  final Map<String, HlcTimestamp> _albumRevealClocks = <String, HlcTimestamp>{};

  final Map<String, SyncPhotoRecord> _photos = <String, SyncPhotoRecord>{};
  final Map<String, HlcTimestamp> _photoOriginClocks =
      <String, HlcTimestamp>{};
  final Map<String, String> _sha256ToCanonicalId = <String, String>{};
  final Map<String, String> _photoIdAliases = <String, String>{};

  /// `canonicalPhotoId -> { fieldName -> HlcTimestamp }`
  final Map<String, Map<String, HlcTimestamp>> _photoFieldClocks =
      <String, Map<String, HlcTimestamp>>{};

  /// `canonicalPhotoId -> { fieldName -> FieldUndoSnapshot }`（每字段保留 1 步可撤回前值）
  final Map<String, Map<String, FieldUndoSnapshot>> _photoFieldUndo =
      <String, Map<String, FieldUndoSnapshot>>{};

  /// `canonicalPhotoId -> { memberId -> _LwwBoolSlot }`
  final Map<String, Map<String, _LwwBoolSlot>> _heartClocks =
      <String, Map<String, _LwwBoolSlot>>{};

  /// `canonicalPhotoId -> { memberId -> _LwwBoolSlot }`
  final Map<String, Map<String, _LwwBoolSlot>> _hideClocks =
      <String, Map<String, _LwwBoolSlot>>{};

  /// `canonicalPhotoId -> _TrashClockSlot`
  final Map<String, _TrashClockSlot> _trashClocks = <String, _TrashClockSlot>{};

  /// 30 天共同回收站条目表（`canonicalPhotoId -> SharedTrashEntry`）。
  final Map<String, SharedTrashEntry> _trashBin = <String, SharedTrashEntry>{};

  /// 不可变 Append-Only 双人交换日记与语音留声（`entryId -> ExchangeDiaryEntry`）。
  final Map<String, ExchangeDiaryEntry> _diaryById =
      <String, ExchangeDiaryEntry>{};

  /// 乱序先到的已阅/已听回执暂存区（`entryId -> _PendingDiaryReceipts`）。
  final Map<String, _PendingDiaryReceipts> _pendingDiaryReceipts =
      <String, _PendingDiaryReceipts>{};

  /// 交换日记隔离层归属记录（`entryId -> SpaceIsolationLayer`，用于入站/出站跨层安全守卫）。
  final Map<String, SpaceIsolationLayer> _diaryLayers =
      <String, SpaceIsolationLayer>{};

  /// 交换日记莫兰迪高亮全局最新时钟（`entryId -> HlcTimestamp`）。
  final Map<String, HlcTimestamp> _diaryHighlightClocks =
      <String, HlcTimestamp>{};

  /// 交换日记按成员分槽的莫兰迪高亮状态（`entryId -> { memberId -> _DiaryMemberHighlightSlot }`），支撑离线并发并集与因果取代。
  final Map<String, Map<String, _DiaryMemberHighlightSlot>>
  _diaryHighlightMemberSlots =
      <String, Map<String, _DiaryMemberHighlightSlot>>{};

  /// 乱序先到的交换日记高亮暂存池（有界上限 256，防止随机伪造 entryId 灌爆 8MB 原生快照）。
  static const int maxPendingDiaryHighlightEntries = 256;
  final Map<String, _PendingDiaryHighlightSlot> _pendingDiaryHighlights =
      <String, _PendingDiaryHighlightSlot>{};

  /// 单张照片允许的活跃角落图钉硬上限（防远端刷屏 DoS）。
  static const int maxPinNotesPerPhoto = 32;

  /// 照片角落微光批注（`noteId -> PhotoPinNote`）。
  final Map<String, PhotoPinNote> _pinNotes = <String, PhotoPinNote>{};
  final Map<String, HlcTimestamp> _pinNoteClocks = <String, HlcTimestamp>{};

  /// 双人背靠背默契挑图会话（`sessionId -> CoTriageSession`）。
  final Map<String, CoTriageSession> _coTriageSessions =
      <String, CoTriageSession>{};

  /// `sessionId -> { "photoId|memberId" -> HlcTimestamp }`
  final Map<String, Map<String, HlcTimestamp>> _coTriageVoteClocks =
      <String, Map<String, HlcTimestamp>>{};

  /// 100 事双视角感言并集（`bucketItemId -> BucketDualPerspectiveRecord`）。
  final Map<String, BucketDualPerspectiveRecord> _bucketRecords =
      <String, BucketDualPerspectiveRecord>{};

  /// `bucketItemId -> { memberId -> HlcTimestamp }`
  final Map<String, Map<String, HlcTimestamp>> _bucketNoteClocks =
      <String, Map<String, HlcTimestamp>>{};

  /// 远程投递未拆封火漆时间胶囊（`capsuleId -> RemoteTimeCapsuleNotice`）。
  final Map<String, RemoteTimeCapsuleNotice> _capsules =
      <String, RemoteTimeCapsuleNotice>{};

  /// 未知操作类型向前兼容保留池（`opId -> SyncOp`）。
  final Map<String, SyncOp> _preservedUnknownOps = <String, SyncOp>{};

  /// V11.2 成员多设备透明注册表（`memberId -> { deviceId -> SyncDevice }`，约束单成员 <= 5 台）。
  final Map<String, Map<String, SyncDevice>> _memberDevices =
      <String, Map<String, SyncDevice>>{};
  final Map<String, Map<String, HlcTimestamp>> _memberDeviceClocks =
      <String, Map<String, HlcTimestamp>>{};
  final Map<String, Map<String, HlcTimestamp>> _revokedDeviceClocks =
      <String, Map<String, HlcTimestamp>>{};
  /// 仅用于单成员 5 设备上限精确计数（不参与 CRDT 规范化摘要，确保双机本地初始设备时间差不破坏确定性哈希收敛）。
  final Map<String, Set<String>> _seededMemberDeviceIds =
      <String, Set<String>>{};

  PartnerUnboundNotice? _recordedUnbindNotice;
  HlcTimestamp? _unbindClock;
  HlcTimestamp? _spaceMetaClock;
  final Map<String, HlcTimestamp> _spaceMetaFieldClocks =
      <String, HlcTimestamp>{};
  final Map<String, String> _memberDisplayNames = <String, String>{};

  Map<String, String> get memberDisplayNames =>
      Map<String, String>.unmodifiable(_memberDisplayNames);

  final List<String> _appliedOpOrder = <String>[];
  final Set<String> _appliedOpIds = <String>{};

  HlcTimestamp? _watermarkHlc;
  int _compactedOpCount = 0;
  int _securityBlockedCount = 0;
  int _stateRevision = 0;
  int _cachedDigestRevision = -1;
  String _cachedDigest = '';

  int get stateRevision => _stateRevision;

  void _markStateMutated() {
    _stateRevision += 1;
  }

  /// 彻底重置合并引擎全部内存态与防重放集（用于切换空间、重新配对或整库备份恢复）。
  void reset() {
    _albums.clear();
    _albumClocks.clear();
    _albumRevealClocks.clear();
    _photos.clear();
    _photoOriginClocks.clear();
    _sha256ToCanonicalId.clear();
    _photoIdAliases.clear();
    _photoFieldClocks.clear();
    _photoFieldUndo.clear();
    _heartClocks.clear();
    _hideClocks.clear();
    _trashClocks.clear();
    _trashBin.clear();
    _diaryById.clear();
    _pendingDiaryReceipts.clear();
    _diaryLayers.clear();
    _diaryHighlightClocks.clear();
    _diaryHighlightMemberSlots.clear();
    _pendingDiaryHighlights.clear();
    _pinNotes.clear();
    _pinNoteClocks.clear();
    _coTriageSessions.clear();
    _coTriageVoteClocks.clear();
    _bucketRecords.clear();
    _bucketNoteClocks.clear();
    _capsules.clear();
    _preservedUnknownOps.clear();
    _memberDevices.clear();
    _memberDeviceClocks.clear();
    _revokedDeviceClocks.clear();
    _seededMemberDeviceIds.clear();
    _recordedUnbindNotice = null;
    _unbindClock = null;
    _spaceMetaClock = null;
    _spaceMetaFieldClocks.clear();
    _memberDisplayNames.clear();
    _appliedOpOrder.clear();
    _appliedOpIds.clear();
    _watermarkHlc = null;
    _compactedOpCount = 0;
    _securityBlockedCount = 0;
    _markStateMutated();
  }

  Map<String, SharedAlbumMeta> get albums =>
      Map<String, SharedAlbumMeta>.unmodifiable(_albums);

  Map<String, SyncPhotoRecord> get photos =>
      Map<String, SyncPhotoRecord>.unmodifiable(_photos);

  Map<String, SharedTrashEntry> get trashBin =>
      Map<String, SharedTrashEntry>.unmodifiable(_trashBin);

  Map<String, PhotoPinNote> get pinNotes =>
      Map<String, PhotoPinNote>.unmodifiable(_pinNotes);

  Map<String, CoTriageSession> get coTriageSessions =>
      Map<String, CoTriageSession>.unmodifiable(_coTriageSessions);

  Map<String, BucketDualPerspectiveRecord> get bucketRecords =>
      Map<String, BucketDualPerspectiveRecord>.unmodifiable(_bucketRecords);

  Map<String, RemoteTimeCapsuleNotice> get capsules =>
      Map<String, RemoteTimeCapsuleNotice>.unmodifiable(_capsules);

  Map<String, SyncOp> get preservedUnknownOps =>
      Map<String, SyncOp>.unmodifiable(_preservedUnknownOps);

  Map<String, List<SyncDevice>> get memberDevices =>
      Map<String, List<SyncDevice>>.unmodifiable(
        _memberDevices.map(
          (k, v) => MapEntry<String, List<SyncDevice>>(
            k,
            List<SyncDevice>.unmodifiable(v.values),
          ),
        ),
      );

  List<SyncDevice> devicesForMember(String memberId) {
    final map = _memberDevices[memberId];
    if (map == null || map.isEmpty) return const <SyncDevice>[];
    final list = map.values.toList()
      ..sort((a, b) {
        final byAdded = a.addedAtMs.compareTo(b.addedAtMs);
        if (byAdded != 0) return byAdded;
        return a.deviceId.compareTo(b.deviceId);
      });
    return List<SyncDevice>.unmodifiable(list);
  }

  /// 查询某设备是否已被永久吊销（跨成员或指定成员维度）。
  bool isDeviceRevoked(String deviceId, {String? memberId}) {
    final cleanDev = deviceId.trim();
    if (cleanDev.isEmpty) return false;
    final cleanMember = memberId?.trim();
    if (cleanMember != null && cleanMember.isNotEmpty) {
      return _revokedDeviceClocks[cleanMember]?.containsKey(cleanDev) == true;
    }
    for (final map in _revokedDeviceClocks.values) {
      if (map.containsKey(cleanDev)) return true;
    }
    return false;
  }

  /// 返回指定成员的永久吊销设备 ID 集合（用于冷启恢复与成员列表同步）。
  Set<String> revokedDeviceIdsForMember(String memberId) {
    final map = _revokedDeviceClocks[memberId.trim()];
    if (map == null || map.isEmpty) return const <String>{};
    return Set<String>.unmodifiable(map.keys);
  }

  /// 返回全空间已永久吊销的全部设备 ID 集合。
  Set<String> get allRevokedDeviceIds {
    if (_revokedDeviceClocks.isEmpty) return const <String>{};
    final all = <String>{};
    for (final map in _revokedDeviceClocks.values) {
      all.addAll(map.keys);
    }
    return Set<String>.unmodifiable(all);
  }

  /// 登记成员初始主设备或已知合法设备 ID，仅用于引擎侧单成员 5 设备上限精确计数，不污染双机规范化 CRDT 摘要。
  void seedMemberDevice(SyncDevice device) {
    final memberId = device.memberId.trim();
    final deviceId = device.deviceId.trim();
    if (memberId.isEmpty || deviceId.isEmpty) return;
    if (isDeviceRevoked(deviceId)) return;
    final seeded = _seededMemberDeviceIds.putIfAbsent(
      memberId,
      () => <String>{},
    );
    if (seeded.length < CoupleMember.maxDevicesPerMember) {
      seeded.add(deviceId);
    }
  }

  PartnerUnboundNotice? get recordedUnbindNotice => _recordedUnbindNotice;
  bool get hasRecordedSpaceUnbind => _recordedUnbindNotice != null;

  Set<String> get appliedOpIds => Set<String>.unmodifiable(_appliedOpIds);
  HlcTimestamp? get watermarkHlc => _watermarkHlc;
  int get totalProcessedOpCount => _compactedOpCount + _appliedOpIds.length;
  int get compactedOpCount => _compactedOpCount;
  int get securityBlockedCount => _securityBlockedCount;

  /// 解析经 `sha256` 去重归并后的规范照片 ID。
  String resolveCanonicalPhotoId(String photoId) {
    var current = photoId.trim();
    var guard = 0;
    while (_photoIdAliases.containsKey(current) && guard < 8) {
      final next = _photoIdAliases[current]!;
      if (next == current) break;
      current = next;
      guard += 1;
    }
    return current;
  }

  /// 查询某张照片当前已点亮双心的成员 ID 集合。
  /// 优先读 `_photos[canonical]?.likedByMemberIds`；若照片尚未入同步表
  /// （例如配对前既有本地照片或演示图），回退聚合 `_heartClocks[canonical]` 中 `slot.value == true` 的成员 ID，
  /// 与后续 `photoUpsert` 到达时的 `_recomputePhotoDerivedFlags` 100% 交换一致。
  Set<String> likedMemberIdsFor(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    if (canonical.isEmpty) return const <String>{};
    final photo = _photos[canonical];
    if (photo != null) {
      return photo.likedByMemberIds;
    }
    final slots = _heartClocks[canonical];
    if (slots == null || slots.isEmpty) return const <String>{};
    final liked = <String>{};
    for (final entry in slots.entries) {
      if (entry.value.value) {
        liked.add(entry.key);
      }
    }
    return Set<String>.unmodifiable(liked);
  }

  /// 获取某本相册在指定成员视角下的有序可见照片列表（按 FractionalIndex 升序）。
  List<SyncPhotoRecord> visiblePhotosInAlbum(
    String albumId, {
    required String viewerMemberId,
  }) {
    final list = _photos.values
        .where(
          (p) => p.albumId == albumId && p.isVisibleTo(viewerMemberId),
        )
        .toList();
    list.sort(_comparePhotoOrder);
    return List<SyncPhotoRecord>.unmodifiable(list);
  }

  /// 获取某张照片的不可变交换日记与语音留声连播序列（全端一致顺序）。
  List<ExchangeDiaryEntry> diaryEntriesForPhoto(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    final entries = _diaryById.values
        .where((e) => resolveCanonicalPhotoId(e.photoId) == canonical)
        .toList();
    entries.sort((a, b) {
      final byTime = a.createdAtMs.compareTo(b.createdAtMs);
      if (byTime != 0) return byTime;
      return a.entryId.compareTo(b.entryId);
    });
    return List<ExchangeDiaryEntry>.unmodifiable(entries);
  }

  /// 按 `entryId` 精确查找单条双人交换日记。
  ExchangeDiaryEntry? diaryEntryById(String entryId) {
    final clean = entryId.trim();
    if (clean.isEmpty) return null;
    return _diaryById[clean];
  }

  /// 全量双人交换日记只读快照（供语音防误删白名单与按需同步扫描使用）。
  List<ExchangeDiaryEntry> get allDiaryEntries =>
      List<ExchangeDiaryEntry>.unmodifiable(_diaryById.values);

  /// 按语音留声文件名反查已持久化的 Cloud CAS `voiceCipherSha256`（冷启重拉兜底）。
  String? findVoiceCipherSha256ByFileName(String voiceFileName) {
    final clean = voiceFileName.trim();
    if (clean.isEmpty) return null;
    for (final entry in _diaryById.values) {
      if (entry.voiceBlobHash == clean &&
          _isValidSha256Hex64(entry.voiceCipherSha256)) {
        return entry.voiceCipherSha256;
      }
    }
    return null;
  }

  /// 查询某条交换日记记录的隔离层（不存在时返回 `null`）。
  SpaceIsolationLayer? diaryLayerById(String entryId) =>
      _diaryLayers[entryId.trim()];

  /// 查询某条交换日记当前已知的最新高亮 HLC（供出站 `updateExchangeDiaryHighlights` 携带 `baseHlc` 因果前驱）。
  HlcTimestamp? latestDiaryHighlightClock(String entryId) {
    final cleanId = entryId.trim();
    if (cleanId.isEmpty) return null;
    final fromMap = _diaryHighlightClocks[cleanId];
    if (fromMap != null) return fromMap;
    final raw = _diaryById[cleanId]?.highlightsHlcRaw ?? '';
    if (raw.isNotEmpty) {
      try {
        return HlcTimestamp.parse(raw);
      } catch (_) {}
    }
    return null;
  }

  /// 获取某张照片的有效（未删除）角落微光批注列表。
  List<PhotoPinNote> pinNotesForPhoto(String photoId) {
    final canonical = resolveCanonicalPhotoId(photoId);
    final notes = _pinNotes.values
        .where(
          (n) =>
              !n.isDeleted && resolveCanonicalPhotoId(n.photoId) == canonical,
        )
        .toList();
    notes.sort((a, b) {
      final byTime = a.createdAtMs.compareTo(b.createdAtMs);
      if (byTime != 0) return byTime;
      return a.noteId.compareTo(b.noteId);
    });
    return List<PhotoPinNote>.unmodifiable(notes);
  }

  /// 读取某张照片指定字段的 1 步可撤回前值快照。
  FieldUndoSnapshot? undoSnapshotFor(String photoId, String fieldName) {
    final canonical = resolveCanonicalPhotoId(photoId);
    return _photoFieldUndo[canonical]?[fieldName];
  }

  /// 预判某位成员尝试将 [photoId] 移入共同回收站时是否会被保护锁或策展人拦截。
  DeleteGuardDecision evaluateDeleteGuard({
    required String photoId,
    required String actorMemberId,
    bool confirmedByBoth = false,
  }) {
    final canonical = resolveCanonicalPhotoId(photoId);
    final photo = _photos[canonical];
    if (photo == null) return DeleteGuardDecision.allowedSoftTrash;

    final albumMeta = _albums[photo.albumId];
    if (albumMeta != null && !albumMeta.canMutateStructure(actorMemberId)) {
      return DeleteGuardDecision.blockedByCuratorGuard;
    }

    if (!confirmedByBoth) {
      if (protectMutualFavorites && photo.isMutualFavorite) {
        return DeleteGuardDecision.blockedByMutualFavoriteLock;
      }
      final partnerLiked = photo.likedByMemberIds.any(
        (id) => id != actorMemberId,
      );
      if (protectPartnerLiked && partnerLiked) {
        return DeleteGuardDecision.blockedByPartnerLikeLock;
      }
    }
    return DeleteGuardDecision.allowedSoftTrash;
  }

  /// 应用单条同步操作（含暗室/路径安全硬拦截、幂等去重与字段级 CRDT 合并）。
  ///
  /// 若 [throwOnSecurityViolation] 为 `true`，安全违规时直接抛 [SyncSecurityViolationException]。
  MergeApplyResult applyOp(
    SyncOp op, {
    bool throwOnSecurityViolation = true,
  }) {
    final sec = SyncSecurityGuard.validateOp(op);
    if (!sec.isAllowed) {
      _securityBlockedCount += 1;
      if (throwOnSecurityViolation) {
        throw SyncSecurityViolationException(
          code: sec.violationCode ?? 'security_violation',
          message: sec.reason ?? '同步操作未通过安全检查',
          offendingField: sec.offendingField ?? '',
        );
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        message: sec.reason ?? '安全拦截',
      );
    }

    if (op.opId.isNotEmpty && _appliedOpIds.contains(op.opId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.duplicateIgnored,
        canonicalEntityId: resolveCanonicalPhotoId(op.entityId),
      );
    }

    final result = _dispatchOp(op);

    if (op.opId.isNotEmpty) {
      _appliedOpIds.add(op.opId);
      _appliedOpOrder.add(op.opId);
    }
    if (_watermarkHlc == null || op.hlc > _watermarkHlc!) {
      _watermarkHlc = op.hlc;
    }
    if (result.didMutateState ||
        result.outcome == MergeApplyOutcome.unknownOpPreserved ||
        result.outcome == MergeApplyOutcome.blockedByFavoriteProtectionLock) {
      _markStateMutated();
    }

    return result;
  }

  /// 批量应用多条操作。
  List<MergeApplyResult> applyOps(
    Iterable<SyncOp> ops, {
    bool throwOnSecurityViolation = true,
  }) {
    final results = <MergeApplyResult>[];
    for (final op in ops) {
      results.add(
        applyOp(op, throwOnSecurityViolation: throwOnSecurityViolation),
      );
    }
    return List<MergeApplyResult>.unmodifiable(results);
  }

  /// 创建检查点压缩快照：折叠历史状态并仅保留最近 [keepRecentOpIdCount] 条防重放 ID。
  /// 当 [mutateInMemoryState] 为 `false` 时，仅裁剪导出快照中的去重列表，不破坏内存态热去重集合。
  SyncCheckpoint createCheckpoint({
    required String spaceId,
    required int nowMs,
    String? checkpointId,
    int keepRecentOpIdCount = 256,
    bool mutateInMemoryState = true,
  }) {
    final watermark =
        _watermarkHlc ??
        HlcTimestamp(physicalMs: nowMs, logicalCounter: 0, deviceId: 'compact');

    final keptIds = _appliedOpOrder.length <= keepRecentOpIdCount
        ? List<String>.from(_appliedOpOrder)
        : _appliedOpOrder.sublist(
            _appliedOpOrder.length - keepRecentOpIdCount,
          );

    final compactedTotal =
        _compactedOpCount + (_appliedOpOrder.length - keptIds.length);
    if (mutateInMemoryState) {
      _compactedOpCount = compactedTotal;
      _appliedOpOrder
        ..clear()
        ..addAll(keptIds);
      _appliedOpIds
        ..clear()
        ..addAll(keptIds);
    }

    return SyncCheckpoint(
      checkpointId: checkpointId ?? 'chk_${nowMs}_$compactedTotal',
      spaceId: spaceId,
      createdAtMs: nowMs,
      watermarkHlc: watermark,
      compactedOpCount: compactedTotal,
      recentAppliedOpIds: List<String>.unmodifiable(keptIds),
      stateSnapshot: exportSnapshot(),
    );
  }

  /// 从检查点压缩快照完整恢复引擎状态（零数据丢失，旧包重放仍被防重放集拦截）。
  void restoreFromCheckpoint(SyncCheckpoint checkpoint) {
    importSnapshot(checkpoint.stateSnapshot);
    _watermarkHlc = checkpoint.watermarkHlc;
    _compactedOpCount = checkpoint.compactedOpCount;
    _appliedOpOrder
      ..clear()
      ..addAll(checkpoint.recentAppliedOpIds);
    _appliedOpIds
      ..clear()
      ..addAll(checkpoint.recentAppliedOpIds);
  }

  /// 计算当前引擎全量业务状态的确定性 256-bit 规范化指纹。
  ///
  /// 任意两台设备在乱序/重投同步结束后比较本指纹相等，即证明 100% 比特级收敛。
  String computeDeterministicDigest() {
    if (_cachedDigestRevision == _stateRevision && _cachedDigest.isNotEmpty) {
      return _cachedDigest;
    }
    final canonical = _buildCanonicalStateMap(includeInternalClocks: false);
    _cachedDigest = SyncCryptoHelper.digestHex(jsonEncode(canonical));
    _cachedDigestRevision = _stateRevision;
    return _cachedDigest;
  }

  /// 导出包含内部 CRDT 时钟与防重放元信息的全量状态快照（供检查点压缩持久化）。
  Map<String, Object?> exportSnapshot() =>
      _buildCanonicalStateMap(includeInternalClocks: true);

  /// 导入由 [exportSnapshot] 生成的状态快照。
  void importSnapshot(Map<String, Object?> snapshot) {
    _albums.clear();
    _albumClocks.clear();
    _albumRevealClocks.clear();
    _photos.clear();
    _photoOriginClocks.clear();
    _sha256ToCanonicalId.clear();
    _photoIdAliases.clear();
    _photoFieldClocks.clear();
    _photoFieldUndo.clear();
    _heartClocks.clear();
    _hideClocks.clear();
    _trashClocks.clear();
    _trashBin.clear();
    _diaryById.clear();
    _pendingDiaryReceipts.clear();
    _diaryLayers.clear();
    _diaryHighlightClocks.clear();
    _diaryHighlightMemberSlots.clear();
    _pendingDiaryHighlights.clear();
    _pinNotes.clear();
    _pinNoteClocks.clear();
    _coTriageSessions.clear();
    _coTriageVoteClocks.clear();
    _bucketRecords.clear();
    _bucketNoteClocks.clear();
    _capsules.clear();
    _preservedUnknownOps.clear();
    _memberDevices.clear();
    _memberDeviceClocks.clear();
    _revokedDeviceClocks.clear();
    _seededMemberDeviceIds.clear();
    _recordedUnbindNotice = null;
    _unbindClock = null;
    _spaceMetaClock = null;
    _spaceMetaFieldClocks.clear();
    _memberDisplayNames.clear();
    _markStateMutated();

    final rawAlbums = snapshot['albums'];
    if (rawAlbums is Map) {
      for (final e in rawAlbums.entries) {
        if (e.value is Map) {
          _albums[e.key.toString()] = SharedAlbumMeta.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawAlbumClocks = snapshot['albumClocks'];
    if (rawAlbumClocks is Map) {
      for (final e in rawAlbumClocks.entries) {
        _albumClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawRevealClocks = snapshot['albumRevealClocks'];
    if (rawRevealClocks is Map) {
      for (final e in rawRevealClocks.entries) {
        _albumRevealClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawPhotos = snapshot['photos'];
    if (rawPhotos is Map) {
      for (final e in rawPhotos.entries) {
        if (e.value is Map) {
          final p = SyncPhotoRecord.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
          _photos[p.photoId] = p;
          if (p.sha256.isNotEmpty) {
            _sha256ToCanonicalId[_shaKeyFor(p.albumId, p.sha256)] = p.photoId;
          }
          for (final alias in p.aliasPhotoIds) {
            if (alias != p.photoId) {
              _photoIdAliases[alias] = p.photoId;
            }
          }
        }
      }
    }

    final rawAliases = snapshot['photoIdAliases'];
    if (rawAliases is Map) {
      for (final e in rawAliases.entries) {
        _photoIdAliases[e.key.toString()] = e.value.toString();
      }
    }

    final rawOriginClocks = snapshot['photoOriginClocks'];
    if (rawOriginClocks is Map) {
      for (final e in rawOriginClocks.entries) {
        _photoOriginClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawFieldClocks = snapshot['photoFieldClocks'];
    if (rawFieldClocks is Map) {
      for (final e in rawFieldClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final fe in (e.value as Map).entries) {
            inner[fe.key.toString()] = HlcTimestamp.fromJson(fe.value);
          }
          _photoFieldClocks[e.key.toString()] = inner;
        }
      }
    }

    final rawFieldUndo = snapshot['photoFieldUndo'];
    if (rawFieldUndo is Map) {
      for (final e in rawFieldUndo.entries) {
        if (e.value is Map) {
          final inner = <String, FieldUndoSnapshot>{};
          for (final ue in (e.value as Map).entries) {
            if (ue.value is Map) {
              inner[ue.key.toString()] = FieldUndoSnapshot.fromJson(
                Map<String, dynamic>.from(ue.value as Map),
              );
            }
          }
          _photoFieldUndo[e.key.toString()] = inner;
        }
      }
    }

    _importBoolSlotMap(snapshot['heartClocks'], _heartClocks);
    _importBoolSlotMap(snapshot['hideClocks'], _hideClocks);

    final rawTrashClocks = snapshot['trashClocks'];
    if (rawTrashClocks is Map) {
      for (final e in rawTrashClocks.entries) {
        if (e.value is Map) {
          _trashClocks[e.key.toString()] = _TrashClockSlot.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawTrash = snapshot['trashBin'];
    if (rawTrash is Map) {
      for (final e in rawTrash.entries) {
        if (e.value is Map) {
          _trashBin[e.key.toString()] = SharedTrashEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawDiary = snapshot['diaryById'];
    if (rawDiary is Map) {
      for (final e in rawDiary.entries) {
        if (e.value is Map) {
          _diaryById[e.key.toString()] = ExchangeDiaryEntry.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawPendingReceipts = snapshot['pendingDiaryReceipts'];
    if (rawPendingReceipts is Map) {
      for (final e in rawPendingReceipts.entries) {
        if (e.value is Map) {
          _pendingDiaryReceipts[e.key.toString()] =
              _PendingDiaryReceipts.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
        }
      }
    }

    final rawDiaryLayers = snapshot['diaryLayers'];
    if (rawDiaryLayers is Map) {
      for (final e in rawDiaryLayers.entries) {
        final rawLayer = e.value;
        if (rawLayer is String) {
          _diaryLayers[e.key.toString()] = SpaceIsolationLayer.fromStorage(
            rawLayer,
          );
        }
      }
    }

    final rawDiaryHighlightClocks = snapshot['diaryHighlightClocks'];
    if (rawDiaryHighlightClocks is Map) {
      for (final e in rawDiaryHighlightClocks.entries) {
        try {
          _diaryHighlightClocks[e.key.toString()] = HlcTimestamp.fromJson(
            e.value,
          );
        } catch (_) {}
      }
    }

    final rawMemberSlots = snapshot['diaryHighlightMemberSlots'];
    if (rawMemberSlots is Map) {
      for (final e in rawMemberSlots.entries) {
        if (e.value is Map) {
          final inner = <String, _DiaryMemberHighlightSlot>{};
          for (final me in (e.value as Map).entries) {
            final slot = _DiaryMemberHighlightSlot.tryFromJson(
              me.value,
              fallbackMemberId: me.key.toString(),
            );
            if (slot != null) {
              inner[me.key.toString()] = slot;
            }
          }
          if (inner.isNotEmpty) {
            _diaryHighlightMemberSlots[e.key.toString()] = inner;
          }
        }
      }
    }

    final rawPendingHighlights = snapshot['pendingDiaryHighlights'];
    if (rawPendingHighlights is Map) {
      for (final e in rawPendingHighlights.entries) {
        if (_pendingDiaryHighlights.length >= maxPendingDiaryHighlightEntries) {
          break;
        }
        final slot = _PendingDiaryHighlightSlot.tryFromJson(e.value);
        if (slot != null) {
          _pendingDiaryHighlights[e.key.toString()] = slot;
        }
      }
    }

    final rawPins = snapshot['pinNotes'];
    if (rawPins is Map) {
      for (final e in rawPins.entries) {
        if (e.value is Map) {
          _pinNotes[e.key.toString()] = PhotoPinNote.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawPinClocks = snapshot['pinNoteClocks'];
    if (rawPinClocks is Map) {
      for (final e in rawPinClocks.entries) {
        _pinNoteClocks[e.key.toString()] = HlcTimestamp.fromJson(e.value);
      }
    }

    final rawTriage = snapshot['coTriageSessions'];
    if (rawTriage is Map) {
      for (final e in rawTriage.entries) {
        if (e.value is Map) {
          _coTriageSessions[e.key.toString()] = CoTriageSession.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawTriageClocks = snapshot['coTriageVoteClocks'];
    if (rawTriageClocks is Map) {
      for (final e in rawTriageClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final ve in (e.value as Map).entries) {
            inner[ve.key.toString()] = HlcTimestamp.fromJson(ve.value);
          }
          _coTriageVoteClocks[e.key.toString()] = inner;
        }
      }
    }

    final rawBuckets = snapshot['bucketRecords'];
    if (rawBuckets is Map) {
      for (final e in rawBuckets.entries) {
        if (e.value is Map) {
          _bucketRecords[e.key.toString()] =
              BucketDualPerspectiveRecord.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
        }
      }
    }

    final rawBucketClocks = snapshot['bucketNoteClocks'];
    if (rawBucketClocks is Map) {
      for (final e in rawBucketClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final be in (e.value as Map).entries) {
            inner[be.key.toString()] = HlcTimestamp.fromJson(be.value);
          }
          _bucketNoteClocks[e.key.toString()] = inner;
        }
      }
    }

    final rawCapsules = snapshot['capsules'];
    if (rawCapsules is Map) {
      for (final e in rawCapsules.entries) {
        if (e.value is Map) {
          _capsules[e.key.toString()] = RemoteTimeCapsuleNotice.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }

    final rawUnbind = snapshot['recordedUnbindNotice'];
    if (rawUnbind is Map) {
      _recordedUnbindNotice = PartnerUnboundNotice.fromJson(
        Map<String, dynamic>.from(rawUnbind),
      );
    }
    if (snapshot['unbindClock'] != null) {
      _unbindClock = HlcTimestamp.fromJson(snapshot['unbindClock']);
    }
    if (snapshot['spaceMetaClock'] != null) {
      _spaceMetaClock = HlcTimestamp.fromJson(snapshot['spaceMetaClock']);
    }
    final rawSpaceMetaFieldClocks = snapshot['spaceMetaFieldClocks'];
    if (rawSpaceMetaFieldClocks is Map) {
      for (final e in rawSpaceMetaFieldClocks.entries) {
        if (e.value != null) {
          _spaceMetaFieldClocks[e.key.toString()] = HlcTimestamp.fromJson(
            e.value,
          );
        }
      }
    }
    final rawMemberDisplayNames = snapshot['memberDisplayNames'];
    if (rawMemberDisplayNames is Map) {
      for (final e in rawMemberDisplayNames.entries) {
        final memberId = e.key.toString().trim();
        final name = e.value?.toString().trim() ?? '';
        if (memberId.isNotEmpty && name.isNotEmpty) {
          _memberDisplayNames[memberId] = name;
        }
      }
    }
    final rawUnknownOps = snapshot['preservedUnknownOps'];
    if (rawUnknownOps is Map) {
      for (final e in rawUnknownOps.entries) {
        if (e.value is Map) {
          _preservedUnknownOps[e.key.toString()] = SyncOp.fromJson(
            Map<String, dynamic>.from(e.value as Map),
          );
        }
      }
    }
    final rawMemberDevices = snapshot['memberDevices'];
    if (rawMemberDevices is Map) {
      for (final e in rawMemberDevices.entries) {
        if (e.value is Map) {
          final inner = <String, SyncDevice>{};
          for (final de in (e.value as Map).entries) {
            if (de.value is Map &&
                inner.length < CoupleMember.maxDevicesPerMember) {
              inner[de.key.toString()] = SyncDevice.fromJson(
                Map<String, dynamic>.from(de.value as Map),
              );
            }
          }
          if (inner.isNotEmpty) {
            _memberDevices[e.key.toString()] = inner;
          }
        }
      }
    }
    final rawMemberDevClocks = snapshot['memberDeviceClocks'];
    if (rawMemberDevClocks is Map) {
      for (final e in rawMemberDevClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final de in (e.value as Map).entries) {
            inner[de.key.toString()] = HlcTimestamp.fromJson(de.value);
          }
          _memberDeviceClocks[e.key.toString()] = inner;
        }
      }
    }
    final rawRevokedDevClocks = snapshot['revokedDeviceClocks'];
    if (rawRevokedDevClocks is Map) {
      for (final e in rawRevokedDevClocks.entries) {
        if (e.value is Map) {
          final inner = <String, HlcTimestamp>{};
          for (final de in (e.value as Map).entries) {
            inner[de.key.toString()] = HlcTimestamp.fromJson(de.value);
          }
          _revokedDeviceClocks[e.key.toString()] = inner;
        }
      }
    }
  }

  MergeApplyResult _dispatchOp(SyncOp op) {
    return switch (op.type) {
      SyncOpType.spaceUnbind => _applySpaceUnbind(op),
      SyncOpType.albumMetaUpdate => _applyAlbumMetaUpdate(op),
      SyncOpType.albumSurpriseReveal => _applyAlbumSurpriseReveal(op),
      SyncOpType.photoUpsert => _applyPhotoUpsert(op),
      SyncOpType.photoFieldUpdate => _applyPhotoFieldUpdate(op),
      SyncOpType.photoReorder => _applyPhotoReorder(op),
      SyncOpType.photoSoftTrash => _applyPhotoSoftTrash(op),
      SyncOpType.photoRestore => _applyPhotoRestore(op),
      SyncOpType.photoHideForMe => _applyPhotoHideForMe(op),
      SyncOpType.dualHeartToggle => _applyDualHeartToggle(op),
      SyncOpType.diaryAppend => _applyDiaryAppend(op),
      SyncOpType.diaryReceiptAck => _applyDiaryReceiptAck(op),
      SyncOpType.diaryHighlightUpdate => _applyDiaryHighlightUpdate(op),
      SyncOpType.pinNoteUpsert => _applyPinNoteUpsert(op),
      SyncOpType.pinNoteDelete => _applyPinNoteDelete(op),
      SyncOpType.coTriageSessionCreate => _applyCoTriageCreate(op),
      SyncOpType.coTriageVote => _applyCoTriageVote(op),
      SyncOpType.coTriageClose => _applyCoTriageClose(op),
      SyncOpType.bucketPerspectiveUpsert => _applyBucketPerspectiveUpsert(op),
      SyncOpType.capsuleDeliver => _applyCapsuleDeliver(op),
      SyncOpType.capsuleOpen => _applyCapsuleOpen(op),
      SyncOpType.deviceAnnounce => _applyDeviceAnnounce(op),
      SyncOpType.deviceRevoke => _applyDeviceRevoke(op),
      SyncOpType.spaceMetaUpdate => _applySpaceMetaUpdate(op),
      SyncOpType.coViewUpdate ||
      SyncOpType.coViewRipple ||
      SyncOpType.checkpointCompacted => MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: op.entityId,
      ),
      SyncOpType.unknown => _preserveUnknownOp(op),
    };
  }

  MergeApplyResult _applySpaceMetaUpdate(SyncOp op) {
    final field = (op.payload['field'] as String?)?.trim() ?? '';
    if (field.isNotEmpty) {
      final memberScope = field == 'memberDisplayName'
          ? op.authorMemberId.trim()
          : '';
      final clockKey = memberScope.isNotEmpty
          ? '$field:$memberScope'
          : 'field:$field';
      final prevClock = _spaceMetaFieldClocks[clockKey];
      if (prevClock != null && op.hlc <= prevClock) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.staleIgnored,
          canonicalEntityId: op.entityId,
        );
      }
      _spaceMetaFieldClocks[clockKey] = op.hlc;
      if (field == 'memberDisplayName' && memberScope.isNotEmpty) {
        final incomingName =
            (op.payload['memberDisplayName'] as String?)?.trim() ?? '';
        if (incomingName.isNotEmpty) {
          _memberDisplayNames[memberScope] = incomingName;
        }
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: op.entityId,
      );
    }
    if (_spaceMetaClock != null && op.hlc <= _spaceMetaClock!) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: op.entityId,
      );
    }
    _spaceMetaClock = op.hlc;
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: op.entityId,
    );
  }

  MergeApplyResult _preserveUnknownOp(SyncOp op) {
    _preservedUnknownOps[op.opId] = op;
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.unknownOpPreserved,
      canonicalEntityId: op.entityId,
    );
  }

  /// 应用不可伪造的空间解绑操作：仅记录解绑通知元数据，绝不删除任何本地照片/日记/批注/百事志副本。
  MergeApplyResult _applySpaceUnbind(SyncOp op) {
    if (_unbindClock != null && op.hlc <= _unbindClock!) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: op.spaceId,
      );
    }
    final initiatorId =
        (op.payload['initiatorMemberId'] as String?)?.trim().isNotEmpty == true
        ? (op.payload['initiatorMemberId'] as String).trim()
        : op.authorMemberId;
    final initiatorName =
        (op.payload['initiatorDisplayName'] as String?)?.trim().isNotEmpty ==
            true
        ? (op.payload['initiatorDisplayName'] as String).trim()
        : 'Ta';
    final spaceTitle = (op.payload['spaceTitle'] as String?)?.trim() ?? '';
    final unboundAtMs =
        (op.payload['unboundAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final keepCopy = (op.payload['keepCompleteLocalCopy'] as bool?) ?? true;
    final reason = (op.payload['reason'] as String?) ?? '';

    _unbindClock = op.hlc;
    _recordedUnbindNotice = PartnerUnboundNotice(
      spaceId: op.spaceId,
      spaceTitle: spaceTitle,
      initiatorMemberId: initiatorId,
      initiatorDisplayName: initiatorName,
      unboundAtMs: unboundAtMs,
      viaOfflineTombstone: false,
      acknowledged: false,
      keepCompleteLocalCopy: keepCopy,
      reason: reason,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: op.spaceId,
    );
  }

  MergeApplyResult _applyAlbumMetaUpdate(SyncOp op) {
    final albumId = op.entityId;
    final existing = _albums[albumId];
    // 策展人守护全字段强制保护：非策展人严禁通过省略 title 来改写 collabMode/curatorMemberId/layer 等任何元数据。
    if (existing != null &&
        existing.collabMode == AlbumCollabMode.curatorGuarded &&
        !existing.canMutateStructure(op.authorMemberId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedByCuratorGuard,
        canonicalEntityId: albumId,
        deleteGuardDecision: DeleteGuardDecision.blockedByCuratorGuard,
        message: '该相册处于策展人守护模式，仅策展人可修改标题与协作规则',
      );
    }

    final lastClock = _albumClocks[albumId];
    if (lastClock != null && op.hlc <= lastClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: albumId,
      );
    }

    final mode = op.payload['collabMode'] != null
        ? AlbumCollabMode.fromStorage(op.payload['collabMode']?.toString())
        : (existing?.collabMode ?? AlbumCollabMode.equal);

    final layer = op.payload['layer'] != null
        ? SpaceIsolationLayer.fromStorage(op.payload['layer']?.toString())
        : (existing?.layer ?? op.layer);

    final alreadyRevealed = _albumRevealClocks.containsKey(albumId);
    final nextRevealed = alreadyRevealed
        ? true
        : (op.payload['isSurpriseRevealed'] as bool?) ??
              (existing?.isSurpriseRevealed ??
                  (mode != AlbumCollabMode.surpriseBox &&
                      layer != SpaceIsolationLayer.surpriseDraft));

    _albums[albumId] = SharedAlbumMeta(
      albumId: albumId,
      title: (op.payload['title'] as String?) ?? existing?.title ?? '',
      layer: alreadyRevealed ? SpaceIsolationLayer.shared : layer,
      // R1-S-15：已揭晓的惊喜盲盒相册锁定协作模式，严禁被后续重放草稿 albumMetaUpdate 倒退覆写回 surpriseBox。
      collabMode: (alreadyRevealed && mode == AlbumCollabMode.surpriseBox)
          ? AlbumCollabMode.equal
          : mode,
      curatorMemberId:
          (op.payload['curatorMemberId'] as String?) ??
          existing?.curatorMemberId ??
          op.authorMemberId,
      isSurpriseRevealed: nextRevealed,
      surpriseRevealAtMs:
          existing?.surpriseRevealAtMs ??
          (op.payload['surpriseRevealAtMs'] as num?)?.toInt(),
      surpriseTeaserTitle:
          (op.payload['surpriseTeaserTitle'] as String?) ??
          existing?.surpriseTeaserTitle ??
          '',
      updatedAtMs: op.hlc.physicalMs,
    );
    _albumClocks[albumId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: albumId,
    );
  }

  MergeApplyResult _applyAlbumSurpriseReveal(SyncOp op) {
    final albumId = op.entityId;
    final existing = _albums[albumId];
    final prevReveal = _albumRevealClocks[albumId];
    final revealAtMs = (op.payload['revealedAtMs'] as num?)?.toInt() ??
        op.hlc.physicalMs;

    if (prevReveal == null || op.hlc > prevReveal) {
      _albumRevealClocks[albumId] = op.hlc;
    }

    _albums[albumId] = SharedAlbumMeta(
      albumId: albumId,
      title: (op.payload['title'] as String?) ?? existing?.title ?? '',
      layer: SpaceIsolationLayer.shared,
      collabMode: AlbumCollabMode.equal,
      curatorMemberId: existing?.curatorMemberId ?? op.authorMemberId,
      isSurpriseRevealed: true,
      surpriseRevealAtMs: existing?.surpriseRevealAtMs == null
          ? revealAtMs
          : (revealAtMs < existing!.surpriseRevealAtMs!
                ? revealAtMs
                : existing.surpriseRevealAtMs),
      surpriseTeaserTitle: existing?.surpriseTeaserTitle ?? '',
      updatedAtMs: op.hlc.physicalMs,
    );

    // 将该相册下原本处于 surpriseDraft 的照片同步升格为 shared 共管。
    for (final entry in _photos.entries.toList()) {
      if (entry.value.albumId == albumId &&
          entry.value.layer == SpaceIsolationLayer.surpriseDraft) {
        _photos[entry.key] = entry.value.copyWith(
          layer: SpaceIsolationLayer.shared,
        );
      }
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: albumId,
    );
  }

  MergeApplyResult _applyPhotoUpsert(SyncOp op) {
    final incomingId = op.entityId.trim();
    final albumId = (op.payload['albumId'] as String?)?.trim() ?? '';
    final sha256 = (op.payload['sha256'] as String?)?.trim().toLowerCase() ?? '';

    var canonicalId = resolveCanonicalPhotoId(incomingId);

    // 编年合册 sha256 同相册确定性去重：按 `(albumId, sha256)` 复合键定位，
    // 避免同一照片合法存在于两本不同共享相册时被跨册误并消失，同时同册内恒选字典序更小 ID 满足交换律。
    if (sha256.isNotEmpty) {
      final shaKey = _shaKeyFor(albumId, sha256);
      final existingBySha = _sha256ToCanonicalId[shaKey];
      if (existingBySha != null && existingBySha != canonicalId) {
        if (canonicalId.compareTo(existingBySha) < 0) {
          _relocateCanonicalPhotoId(
            oldId: existingBySha,
            newId: canonicalId,
          );
          _photoIdAliases[existingBySha] = canonicalId;
        } else {
          _photoIdAliases[canonicalId] = existingBySha;
          canonicalId = existingBySha;
        }
      }
      _sha256ToCanonicalId[shaKey] = canonicalId;
    }

    final existing = _photos[canonicalId];
    final incomingTaken = (op.payload['takenAtMs'] as num?)?.toInt() ?? 0;
    final incomingCreated = (op.payload['createdAtMs'] as num?)?.toInt() ??
        op.hlc.physicalMs;
    final incomingSize = (op.payload['fileSizeBytes'] as num?)?.toInt() ?? 0;
    final incomingThumb = (op.payload['thumbBlobHash'] as String?)?.trim() ?? '';
    final incomingOrig =
        (op.payload['originalBlobHash'] as String?)?.trim() ?? '';

    final prevOrigin = _photoOriginClocks[canonicalId];
    final isEarlierOrigin = prevOrigin == null || op.hlc < prevOrigin;
    if (isEarlierOrigin) {
      _photoOriginClocks[canonicalId] = op.hlc;
    }

    final mergedAliases = <String>{
      ...?existing?.aliasPhotoIds,
      if (incomingId.isNotEmpty && incomingId != canonicalId) incomingId,
    };

    final resolvedAddedBy = isEarlierOrigin || (existing?.addedByMemberId.isEmpty ?? true)
        ? op.authorMemberId
        : existing!.addedByMemberId;

    final record = existing == null
        ? SyncPhotoRecord(
            photoId: canonicalId,
            albumId: albumId,
            sha256: sha256,
            takenAtMs: incomingTaken,
            createdAtMs: incomingCreated,
            addedByMemberId: op.authorMemberId,
            layer: op.layer,
            thumbBlobHash: incomingThumb,
            originalBlobHash: incomingOrig,
            fileSizeBytes: incomingSize,
            aliasPhotoIds: mergedAliases,
          )
        : existing.copyWith(
            sha256: _minNonEmptyString(existing.sha256, sha256),
            takenAtMs: _minNonZero(existing.takenAtMs, incomingTaken),
            createdAtMs: _minNonZero(existing.createdAtMs, incomingCreated),
            addedByMemberId: resolvedAddedBy,
            layer: _mergeLayer(existing.layer, op.layer),
            thumbBlobHash: _minNonEmptyString(
              existing.thumbBlobHash,
              incomingThumb,
            ),
            originalBlobHash: _minNonEmptyString(
              existing.originalBlobHash,
              incomingOrig,
            ),
            fileSizeBytes: incomingSize > existing.fileSizeBytes
                ? incomingSize
                : existing.fileSizeBytes,
            aliasPhotoIds: mergedAliases,
          );

    _photos[canonicalId] = record;

    // 逐字段走 LWW 合并（仅非空初始字段参与 upsert LWW，避免空默认值抹掉对端已填元数据）。
    for (final field in const <String>[
      'albumId',
      'caption',
      'location',
      'dateLabel',
      'weatherTag',
      'orderKey',
    ]) {
      final rawVal = op.payload[field];
      if (rawVal != null) {
        final strVal = rawVal.toString();
        if (strVal.isNotEmpty) {
          _applyPhotoLwwField(
            canonicalId: canonicalId,
            fieldName: field,
            newValue: strVal,
            hlc: op.hlc,
            actorMemberId: op.authorMemberId,
          );
        }
      }
    }

    // 重算已暂存的双心 / 隐藏 / 回收站状态（应对操作早于 photoUpsert 乱序到达的场景）。
    _recomputePhotoDerivedFlags(canonicalId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoFieldUpdate(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final field = (op.payload['field'] as String?)?.trim() ?? '';
    if (field.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }

    final existing = _photos[canonicalId];
    if (existing != null) {
      final meta = _albums[existing.albumId];
      if (meta != null &&
          !meta.canMutateStructure(op.authorMemberId) &&
          (field == 'orderKey' || field == 'albumId')) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedByCuratorGuard,
          canonicalEntityId: canonicalId,
          deleteGuardDecision: DeleteGuardDecision.blockedByCuratorGuard,
          message: '策展人守护相册禁止非策展人调整排序或迁移相册',
        );
      }
    } else {
      // 乱序容错：若字段更新先于 photoUpsert 到达，建立零值占位记录（不污染真实创建者与时间）。
      _photos[canonicalId] = SyncPhotoRecord(
        photoId: canonicalId,
        albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
        createdAtMs: 0,
        addedByMemberId: '',
        layer: op.layer,
      );
    }

    final applied = _applyPhotoLwwField(
      canonicalId: canonicalId,
      fieldName: field,
      newValue: (op.payload['value'] ?? '').toString(),
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: applied ? MergeApplyOutcome.applied : MergeApplyOutcome.staleIgnored,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoReorder(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final newOrderKey = (op.payload['orderKey'] as String?)?.trim() ?? '';
    if (!FractionalIndex.isValidKey(newOrderKey)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
        message: '非法的 FractionalIndex 排序键',
      );
    }

    final existing = _photos[canonicalId];
    if (existing != null) {
      final meta = _albums[existing.albumId];
      if (meta != null && !meta.canMutateStructure(op.authorMemberId)) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedByCuratorGuard,
          canonicalEntityId: canonicalId,
          deleteGuardDecision: DeleteGuardDecision.blockedByCuratorGuard,
          message: '策展人守护相册禁止非策展人拖拽重排',
        );
      }
    } else {
      _photos[canonicalId] = SyncPhotoRecord(
        photoId: canonicalId,
        albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
        orderKey: newOrderKey,
        createdAtMs: 0,
        addedByMemberId: '',
        layer: op.layer,
      );
    }

    final applied = _applyPhotoLwwField(
      canonicalId: canonicalId,
      fieldName: 'orderKey',
      newValue: newOrderKey,
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: applied ? MergeApplyOutcome.applied : MergeApplyOutcome.staleIgnored,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoSoftTrash(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final confirmedByBoth = (op.payload['confirmedByBoth'] as bool?) ?? false;
    final reason = (op.payload['reason'] as String?) ?? '';

    final decision = evaluateDeleteGuard(
      photoId: canonicalId,
      actorMemberId: op.authorMemberId,
      confirmedByBoth: confirmedByBoth,
    );

    if (decision == DeleteGuardDecision.blockedByCuratorGuard) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedByCuratorGuard,
        canonicalEntityId: canonicalId,
        deleteGuardDecision: decision,
        message: '策展人守护模式下仅策展人可将照片移入共同回收站',
      );
    }

    final prev = _trashClocks[canonicalId];
    if (prev != null && op.hlc <= prev.hlc) {
      if (decision == DeleteGuardDecision.blockedByMutualFavoriteLock ||
          decision == DeleteGuardDecision.blockedByPartnerLikeLock) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedByFavoriteProtectionLock,
          canonicalEntityId: canonicalId,
          deleteGuardDecision: decision,
          message: '触发挚爱保护锁：该照片被对方/双方珍藏，建议改用「仅在我这里隐藏」',
        );
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }

    // 无论当前是否被挚爱保护锁阻挡，均按 LWW 记录该软删槽位并交由 `_recomputePhotoDerivedFlags`
    // 纯函数统一裁决，确保「删 + 赞 + 取消赞」在任意乱序到达下严格满足 CRDT 交换律。
    _trashClocks[canonicalId] = _TrashClockSlot(
      isTrashed: true,
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
      confirmedByBoth: confirmedByBoth,
      atMs: op.hlc.physicalMs,
      reason: reason,
    );
    _recomputePhotoDerivedFlags(canonicalId);

    if (decision == DeleteGuardDecision.blockedByMutualFavoriteLock ||
        decision == DeleteGuardDecision.blockedByPartnerLikeLock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedByFavoriteProtectionLock,
        canonicalEntityId: canonicalId,
        deleteGuardDecision: decision,
        message: '触发挚爱保护锁：该照片被对方/双方珍藏，建议改用「仅在我这里隐藏」',
      );
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
      deleteGuardDecision: DeleteGuardDecision.allowedSoftTrash,
    );
  }

  MergeApplyResult _applyPhotoRestore(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final prev = _trashClocks[canonicalId];
    if (prev != null && op.hlc <= prev.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }

    _trashClocks[canonicalId] = _TrashClockSlot(
      isTrashed: false,
      hlc: op.hlc,
      actorMemberId: op.authorMemberId,
      confirmedByBoth: true,
      atMs: op.hlc.physicalMs,
    );

    final oldEntry = _trashBin[canonicalId];
    if (oldEntry != null) {
      _trashBin[canonicalId] = oldEntry.copyWith(
        restoredAtMs: op.hlc.physicalMs,
        restoredByMemberId: op.authorMemberId,
      );
    }

    _recomputePhotoDerivedFlags(canonicalId);
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyPhotoHideForMe(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final authorMemberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    // 严格以权威 op.authorMemberId 为准，严禁通过 payload['memberId'] 冒充对方修改隐藏态。
    if (authorMemberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != authorMemberId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: canonicalId,
        message: '隐藏操作归属成员与操作作者不匹配',
      );
    }
    final memberId = authorMemberId;
    final hidden = (op.payload['hidden'] as bool?) ?? true;

    final memberMap = _hideClocks.putIfAbsent(
      canonicalId,
      () => <String, _LwwBoolSlot>{},
    );
    final prev = memberMap[memberId];
    if (prev != null && op.hlc <= prev.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }
    memberMap[memberId] = _LwwBoolSlot(value: hidden, hlc: op.hlc);
    _recomputePhotoDerivedFlags(canonicalId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyDualHeartToggle(SyncOp op) {
    final canonicalId = resolveCanonicalPhotoId(op.entityId);
    final authorMemberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    // 严格以权威 op.authorMemberId 为准，严禁通过 payload['memberId'] 冒充对方取消挚爱保护锁。
    if (authorMemberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != authorMemberId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: canonicalId,
        message: '双心操作归属成员与操作作者不匹配',
      );
    }
    final memberId = authorMemberId;
    final liked = (op.payload['liked'] as bool?) ?? true;

    final memberMap = _heartClocks.putIfAbsent(
      canonicalId,
      () => <String, _LwwBoolSlot>{},
    );
    final prev = memberMap[memberId];
    if (prev != null && op.hlc <= prev.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: canonicalId,
      );
    }
    memberMap[memberId] = _LwwBoolSlot(value: liked, hlc: op.hlc);
    _recomputePhotoDerivedFlags(canonicalId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: canonicalId,
    );
  }

  MergeApplyResult _applyDiaryAppend(SyncOp op) {
    final entryId = op.entityId.trim();
    if (_diaryById.containsKey(entryId)) {
      // 不可变 Append-Only：同一 entryId 正文与语音绝不覆写，只合并附带回执。
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.duplicateIgnored,
        canonicalEntityId: entryId,
      );
    }

    final rawPhotoId = (op.payload['photoId'] as String?)?.trim() ?? '';
    final canonicalPhotoId = resolveCanonicalPhotoId(rawPhotoId);
    final rawBars = op.payload['waveformBars'];
    final bars = <double>[];
    if (rawBars is List) {
      for (final b in rawBars) {
        if (b is num && b.isFinite) {
          bars.add(b.toDouble().clamp(0.0, 1.0));
        }
      }
    }

    final pending = _pendingDiaryReceipts.remove(entryId);
    final readReceipts = <String, int>{...?pending?.read};
    final listenedReceipts = <String, int>{...?pending?.listened};
    final parsedText = (op.payload['text'] as String?) ?? '';

    final photoForLayer = _photos[canonicalPhotoId];
    final albumIdFromPayload = (op.payload['albumId'] as String?)?.trim() ?? '';
    final resolvedAlbumId = photoForLayer?.albumId.isNotEmpty == true
        ? photoForLayer!.albumId
        : albumIdFromPayload;
    final albumForLayer = resolvedAlbumId.isNotEmpty
        ? _albums[resolvedAlbumId]
        : null;
    final effectiveLayer = _resolveDiaryEffectiveLayer(
      opLayer: op.layer,
      photo: photoForLayer,
      album: albumForLayer,
    );
    _diaryLayers[entryId] = effectiveLayer;

    final pendingHighlight = _pendingDiaryHighlights.remove(entryId);
    var initialHighlights = const <TextHighlightSpan>[];
    var initialHighlightUpdatedAtMs = 0;
    var initialHighlightHlcRaw = '';
    if (pendingHighlight != null && pendingHighlight.memberSlots.isNotEmpty) {
      // 将乱序先到的成员槽位纳入成员状态表，并过滤跨层越权成员槽位后按真实正文统一字素对齐合并。
      final allowedSlots = <String, _DiaryMemberHighlightSlot>{};
      for (final slotEntry in pendingHighlight.memberSlots.entries) {
        final slot = slotEntry.value;
        final isCrossLayerBlocked =
            effectiveLayer != SpaceIsolationLayer.shared &&
            slot.memberId != op.authorMemberId &&
            slot.memberId != '_legacy';
        if (isCrossLayerBlocked) continue;
        allowedSlots[slotEntry.key] = slot;
      }
      if (allowedSlots.isNotEmpty) {
        _diaryHighlightMemberSlots[entryId] = allowedSlots;
        final resolved = _computeMergedDiaryHighlights(
          allowedSlots,
          text: parsedText,
        );
        initialHighlights = resolved.spans;
        initialHighlightUpdatedAtMs = resolved.latestHlc.physicalMs;
        initialHighlightHlcRaw = resolved.latestHlc.serialize();
        _diaryHighlightClocks[entryId] = resolved.latestHlc;
      }
    }

    final rawVoiceCipherSha =
        (op.payload['voiceCipherSha256'] as String?)?.trim().toLowerCase() ??
        '';
    final validVoiceCipherSha = _isValidSha256Hex64(rawVoiceCipherSha)
        ? rawVoiceCipherSha
        : '';

    _diaryById[entryId] = ExchangeDiaryEntry(
      entryId: entryId,
      photoId: canonicalPhotoId,
      authorMemberId: op.authorMemberId,
      authorDeviceId: op.deviceId,
      createdAtMs:
          (op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs,
      text: parsedText,
      voiceBlobHash: (op.payload['voiceBlobHash'] as String?)?.trim() ?? '',
      voiceCipherSha256: validVoiceCipherSha,
      voiceDurationMs: (op.payload['voiceDurationMs'] as num?)?.toInt() ?? 0,
      waveformBars: List<double>.unmodifiable(bars),
      readReceipts: Map<String, int>.unmodifiable(readReceipts),
      listenedReceipts: Map<String, int>.unmodifiable(listenedReceipts),
      highlights: initialHighlights,
      highlightsUpdatedAtMs: initialHighlightUpdatedAtMs,
      highlightsHlcRaw: initialHighlightHlcRaw,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: entryId,
    );
  }

  SpaceIsolationLayer _resolveDiaryEffectiveLayer({
    required SpaceIsolationLayer opLayer,
    SyncPhotoRecord? photo,
    SharedAlbumMeta? album,
  }) {
    if (opLayer == SpaceIsolationLayer.personal ||
        photo?.layer == SpaceIsolationLayer.personal ||
        album?.layer == SpaceIsolationLayer.personal) {
      return SpaceIsolationLayer.personal;
    }
    if (opLayer == SpaceIsolationLayer.surpriseDraft ||
        photo?.layer == SpaceIsolationLayer.surpriseDraft ||
        (album != null && album.isSealedSurprise)) {
      return SpaceIsolationLayer.surpriseDraft;
    }
    return SpaceIsolationLayer.shared;
  }

  /// 校验入站/本地 `diaryHighlightUpdate` 是否跨越私享层或未揭晓惊喜盲盒隔离边界。
  bool _isDiaryHighlightCrossLayerBlocked(
    SyncOp op, {
    ExchangeDiaryEntry? existing,
  }) {
    final cleanPhotoId = existing != null && existing.photoId.isNotEmpty
        ? resolveCanonicalPhotoId(existing.photoId)
        : resolveCanonicalPhotoId(
            (op.payload['photoId'] as String?)?.trim() ?? '',
          );
    final photo = cleanPhotoId.isNotEmpty ? _photos[cleanPhotoId] : null;
    final payloadAlbumId = (op.payload['albumId'] as String?)?.trim() ?? '';
    final targetAlbumId = photo != null && photo.albumId.isNotEmpty
        ? photo.albumId
        : payloadAlbumId;
    final album = targetAlbumId.isNotEmpty ? _albums[targetAlbumId] : null;
    final recordedLayer = _diaryLayers[op.entityId.trim()];

    final isNonSharedPhoto =
        photo != null && photo.layer != SpaceIsolationLayer.shared;
    if (isNonSharedPhoto &&
        photo.addedByMemberId.isNotEmpty &&
        op.authorMemberId != photo.addedByMemberId) {
      return true;
    }

    final isNonSharedAlbum =
        album != null &&
        (album.layer == SpaceIsolationLayer.personal || album.isSealedSurprise);
    if (isNonSharedAlbum &&
        album.curatorMemberId.isNotEmpty &&
        op.authorMemberId != album.curatorMemberId) {
      return true;
    }

    if (recordedLayer != null &&
        recordedLayer != SpaceIsolationLayer.shared &&
        existing != null &&
        existing.authorMemberId.isNotEmpty &&
        op.authorMemberId != existing.authorMemberId) {
      return true;
    }

    return false;
  }

  /// 纯确定性合并函数：基于各成员最新槽位计算最终高亮列表与最新 HLC（100% 满足交换律、结合律与字素簇对齐）。
  ({List<TextHighlightSpan> spans, HlcTimestamp latestHlc})
  _computeMergedDiaryHighlights(
    Map<String, _DiaryMemberHighlightSlot> memberSlots, {
    String? text,
  }) {
    final sortedMemberKeys = memberSlots.keys.toList()..sort();
    HlcTimestamp? latestHlc;
    for (final k in sortedMemberKeys) {
      final slot = memberSlots[k]!;
      if (latestHlc == null || slot.hlc > latestHlc) {
        latestHlc = slot.hlc;
      }
    }
    final effectiveLatest =
        latestHlc ??
        const HlcTimestamp(physicalMs: 0, logicalCounter: 0, deviceId: 'none');

    // 过滤被更新的因果后继（baseHlc）或更新的显式全空清空所取代的旧槽位
    final survivingSlots = <_DiaryMemberHighlightSlot>[];
    for (final k in sortedMemberKeys) {
      final slot = memberSlots[k]!;
      var superseded = false;
      for (final ok in sortedMemberKeys) {
        if (ok == k) continue;
        final other = memberSlots[ok]!;
        if (other.baseHlc != null && slot.hlc <= other.baseHlc!) {
          superseded = true;
          break;
        }
        if (other.spans.isEmpty && slot.hlc < other.hlc) {
          superseded = true;
          break;
        }
      }
      if (!superseded && slot.spans.isNotEmpty) {
        survivingSlots.add(slot);
      }
    }

    if (survivingSlots.isEmpty) {
      return (spans: const <TextHighlightSpan>[], latestHlc: effectiveLatest);
    }

    survivingSlots.sort((a, b) => a.hlc.compareTo(b.hlc));

    final entries =
        <({TextHighlightSpan span, HlcTimestamp slotHlc, int order})>[];
    var orderCounter = 0;
    for (final slot in survivingSlots) {
      for (final s in slot.spans) {
        entries.add((span: s, slotHlc: slot.hlc, order: orderCounter++));
      }
    }

    final merged = _mergeSlotsSweepLine(
      entries,
      text: text,
      maxCount: TextHighlightSpan.maxSpansPerEntry,
    );
    return (spans: merged, latestHlc: effectiveLatest);
  }

  /// 对多成员槽位的 spans 执行 O(N log N) 扫描线叠层（优先级严格按 `(slotHlc, span.updatedAtMs, order)` 全序裁决，输出保留原 `updatedAtMs`）。
  static List<TextHighlightSpan> _mergeSlotsSweepLine(
    List<({TextHighlightSpan span, HlcTimestamp slotHlc, int order})> rawEntries, {
    String? text,
    required int maxCount,
  }) {
    if (rawEntries.isEmpty) return const <TextHighlightSpan>[];
    final textLength = text?.length;
    if (textLength != null && textLength <= 0) {
      return const <TextHighlightSpan>[];
    }

    final aligned =
        <({TextHighlightSpan span, HlcTimestamp slotHlc, int order})>[];
    for (final item in rawEntries) {
      final s = item.span;
      final resolved = s.color;
      if (resolved == null) continue;
      if (text != null) {
        final len = text.length;
        final clampedStart = s.start < 0 ? 0 : (s.start > len ? len : s.start);
        final clampedEnd = s.end < 0 ? 0 : (s.end > len ? len : s.end);
        if (clampedEnd <= clampedStart) continue;
        final alignedStart = TextHighlightSpan.snapOffsetToGraphemeBoundary(
          text,
          clampedStart,
          roundUp: false,
        );
        final alignedEnd = TextHighlightSpan.snapOffsetToGraphemeBoundary(
          text,
          clampedEnd,
          roundUp: true,
        );
        if (alignedEnd <= alignedStart) continue;
        aligned.add((
          span: TextHighlightSpan(
            start: alignedStart,
            end: alignedEnd,
            colorId: resolved.id,
            updatedAtMs: s.updatedAtMs < 0 ? 0 : s.updatedAtMs,
          ),
          slotHlc: item.slotHlc,
          order: item.order,
        ));
      } else {
        if (!s.isValid || s.end > TextHighlightSpan.maxSupportedTextOffset) {
          continue;
        }
        aligned.add((
          span: TextHighlightSpan(
            start: s.start,
            end: s.end,
            colorId: resolved.id,
            updatedAtMs: s.updatedAtMs < 0 ? 0 : s.updatedAtMs,
          ),
          slotHlc: item.slotHlc,
          order: item.order,
        ));
      }
    }
    if (aligned.isEmpty) return const <TextHighlightSpan>[];

    aligned.sort((a, b) {
      final byHlc = a.slotHlc.compareTo(b.slotHlc);
      if (byHlc != 0) return byHlc;
      final byTs = a.span.updatedAtMs.compareTo(b.span.updatedAtMs);
      if (byTs != 0) return byTs;
      return a.order.compareTo(b.order);
    });

    final int m = aligned.length;
    final events = <({int pos, int priority, bool isStart})>[];
    for (var p = 0; p < m; p++) {
      final s = aligned[p].span;
      events.add((pos: s.start, priority: p, isStart: true));
      events.add((pos: s.end, priority: p, isStart: false));
    }
    events.sort((a, b) => a.pos.compareTo(b.pos));

    final ended = List<bool>.filled(m, false);
    final activePriorities = <int>[];
    final merged = <TextHighlightSpan>[];
    var idx = 0;
    var prevPos = events[0].pos;

    int? topActivePriority() {
      while (activePriorities.isNotEmpty && ended[activePriorities.last]) {
        activePriorities.removeLast();
      }
      return activePriorities.isEmpty ? null : activePriorities.last;
    }

    void insertPriority(int p) {
      var pos = activePriorities.length;
      while (pos > 0 && activePriorities[pos - 1] > p) {
        pos--;
      }
      activePriorities.insert(pos, p);
    }

    while (idx < events.length) {
      final pos = events[idx].pos;
      if (pos > prevPos) {
        final top = topActivePriority();
        if (top != null) {
          final winner = aligned[top].span;
          if (merged.isNotEmpty &&
              merged.last.end == prevPos &&
              merged.last.colorId == winner.colorId) {
            final prev = merged.last;
            merged[merged.length - 1] = prev.copyWith(
              end: pos,
              updatedAtMs: winner.updatedAtMs > prev.updatedAtMs
                  ? winner.updatedAtMs
                  : prev.updatedAtMs,
            );
          } else {
            merged.add(
              TextHighlightSpan(
                start: prevPos,
                end: pos,
                colorId: winner.colorId,
                updatedAtMs: winner.updatedAtMs,
              ),
            );
          }
        }
      }
      while (idx < events.length && events[idx].pos == pos) {
        final ev = events[idx];
        if (ev.isStart) {
          insertPriority(ev.priority);
        } else {
          ended[ev.priority] = true;
        }
        idx++;
      }
      prevPos = pos;
    }

    final safeCap = maxCount <= 0 ? TextHighlightSpan.maxSpansPerEntry : maxCount;
    if (merged.length <= safeCap) {
      return List<TextHighlightSpan>.unmodifiable(merged);
    }
    final ranked = List<TextHighlightSpan>.of(merged)
      ..sort((a, b) {
        final byTs = b.updatedAtMs.compareTo(a.updatedAtMs);
        if (byTs != 0) return byTs;
        return a.start.compareTo(b.start);
      });
    final kept = ranked.sublist(0, safeCap)
      ..sort((a, b) {
        final byStart = a.start.compareTo(b.start);
        if (byStart != 0) return byStart;
        return a.end.compareTo(b.end);
      });
    return List<TextHighlightSpan>.unmodifiable(kept);
  }

  void _evictOldestPendingDiaryHighlightIfNeeded(String incomingEntryId) {
    if (_pendingDiaryHighlights.containsKey(incomingEntryId) ||
        _pendingDiaryHighlights.length < maxPendingDiaryHighlightEntries) {
      return;
    }
    String? oldestKey;
    HlcTimestamp? oldestHlc;
    for (final entry in _pendingDiaryHighlights.entries) {
      if (oldestHlc == null || entry.value.latestHlc < oldestHlc) {
        oldestHlc = entry.value.latestHlc;
        oldestKey = entry.key;
      }
    }
    if (oldestKey != null) {
      _pendingDiaryHighlights.remove(oldestKey);
      if (!_diaryById.containsKey(oldestKey)) {
        _diaryHighlightClocks.remove(oldestKey);
        _diaryHighlightMemberSlots.remove(oldestKey);
      }
    }
  }

  /// 合入双人交换日记的莫兰迪选字高亮：
  /// 1. 强拦截已吊销设备与非 `shared` 隔离层跨层越权操作；
  /// 2. 乱序先到时仅暂存未预合并的原始合法 spans（有界容量 256），待正文落位再统一字素对齐，严守 CRDT 交换律；
  /// 3. 按成员分槽支持离线并发无冲突并集 + 重叠按 `(HLC, updatedAtMs)` 裁决 + `baseHlc`/显式清空精确取代。
  MergeApplyResult _applyDiaryHighlightUpdate(SyncOp op) {
    final entryId = op.entityId.trim();
    if (entryId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: entryId,
      );
    }

    if (isDeviceRevoked(op.deviceId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: entryId,
        message: '已拦截来自已吊销设备的交换日记高亮更新',
      );
    }

    final existing = _diaryById[entryId];
    if (_isDiaryHighlightCrossLayerBlocked(op, existing: existing)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: entryId,
        message: '严禁跨私享或未揭晓惊喜盲盒隔离层修改交换日记高亮',
      );
    }

    final memberKey = op.authorMemberId.trim().isNotEmpty
        ? op.authorMemberId.trim()
        : op.deviceId.trim();

    HlcTimestamp? prevGlobalClock = _diaryHighlightClocks[entryId];
    if (prevGlobalClock == null && existing != null) {
      if (existing.highlightsHlcRaw.isNotEmpty) {
        try {
          prevGlobalClock = HlcTimestamp.parse(existing.highlightsHlcRaw);
        } catch (_) {}
      }
      if (prevGlobalClock == null && existing.highlightsUpdatedAtMs > 0) {
        if (op.hlc.physicalMs < existing.highlightsUpdatedAtMs) {
          return MergeApplyResult(
            opId: op.opId,
            outcome: MergeApplyOutcome.staleIgnored,
            canonicalEntityId: entryId,
          );
        }
      }
    }

    final rawSpans = TextHighlightSpan.parseUnmergedRaw(
      op.payload['highlights'],
    );
    HlcTimestamp? parsedBaseHlc;
    final rawBaseHlc = op.payload['baseHlc'];
    if (rawBaseHlc != null) {
      try {
        parsedBaseHlc = HlcTimestamp.fromJson(rawBaseHlc);
      } catch (_) {
        parsedBaseHlc = null;
      }
    }

    final incomingSlot = _DiaryMemberHighlightSlot(
      memberId: memberKey,
      spans: rawSpans,
      hlc: op.hlc,
      baseHlc: parsedBaseHlc,
    );

    if (existing == null) {
      _evictOldestPendingDiaryHighlightIfNeeded(entryId);
      final prevPending = _pendingDiaryHighlights[entryId];
      final nextSlots = Map<String, _DiaryMemberHighlightSlot>.from(
        prevPending?.memberSlots ?? const <String, _DiaryMemberHighlightSlot>{},
      );
      final prevMemberSlot = nextSlots[memberKey];
      if (prevMemberSlot != null && op.hlc <= prevMemberSlot.hlc) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.staleIgnored,
          canonicalEntityId: entryId,
        );
      }
      final beforeEffective = prevPending != null
          ? _computeMergedDiaryHighlights(prevPending.memberSlots)
          : null;
      nextSlots[memberKey] = incomingSlot;
      final afterEffective = _computeMergedDiaryHighlights(nextSlots);

      _pendingDiaryHighlights[entryId] = _PendingDiaryHighlightSlot(
        memberSlots: nextSlots,
        latestHlc: afterEffective.latestHlc,
      );
      _diaryHighlightClocks[entryId] = afterEffective.latestHlc;

      final unchangedOldOp =
          prevGlobalClock != null &&
          op.hlc <= prevGlobalClock &&
          beforeEffective != null &&
          listEquals(beforeEffective.spans, afterEffective.spans);
      return MergeApplyResult(
        opId: op.opId,
        outcome: unchangedOldOp
            ? MergeApplyOutcome.staleIgnored
            : MergeApplyOutcome.applied,
        canonicalEntityId: entryId,
      );
    }

    final memberSlots = _diaryHighlightMemberSlots.putIfAbsent(
      entryId,
      () => <String, _DiaryMemberHighlightSlot>{},
    );
    if (memberSlots.isEmpty && existing.highlights.isNotEmpty) {
      final seedHlc =
          prevGlobalClock ??
          HlcTimestamp(
            physicalMs: existing.highlightsUpdatedAtMs,
            logicalCounter: 0,
            deviceId: existing.authorDeviceId.isNotEmpty
                ? existing.authorDeviceId
                : 'legacy',
          );
      memberSlots['_legacy'] = _DiaryMemberHighlightSlot(
        memberId: '_legacy',
        spans: existing.highlights,
        hlc: seedHlc,
      );
    }

    final prevMemberSlot = memberSlots[memberKey];
    if (prevMemberSlot != null && op.hlc <= prevMemberSlot.hlc) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: entryId,
      );
    }

    final beforeSpans = existing.highlights;
    memberSlots[memberKey] = incomingSlot;
    final merged = _computeMergedDiaryHighlights(
      memberSlots,
      text: existing.text,
    );

    _diaryHighlightClocks[entryId] = merged.latestHlc;
    final nextUpdatedMs = merged.latestHlc.physicalMs;
    final nextHlcRaw = merged.latestHlc.serialize();
    final spansChanged = !listEquals(beforeSpans, merged.spans);
    final clockAdvanced =
        prevGlobalClock == null || merged.latestHlc > prevGlobalClock;

    _diaryById[entryId] = existing.copyWith(
      highlights: merged.spans,
      highlightsUpdatedAtMs: nextUpdatedMs,
      highlightsHlcRaw: nextHlcRaw,
    );

    if (!spansChanged && !clockAdvanced) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: entryId,
      );
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: entryId,
    );
  }

  MergeApplyResult _applyDiaryReceiptAck(SyncOp op) {
    final entryId = op.entityId.trim();
    final kind = (op.payload['receiptKind'] as String?)?.trim() ?? 'read';
    final ackedAtMs =
        (op.payload['ackedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final memberId = op.authorMemberId;

    final existing = _diaryById[entryId];
    if (existing == null) {
      // 乱序保护：回执比日记正文先到，先缓存在 pending 池中待日记到达后合入。
      final pending = _pendingDiaryReceipts.putIfAbsent(
        entryId,
        _PendingDiaryReceipts.new,
      );
      if (kind == 'listened') {
        final prev = pending.listened[memberId] ?? 0;
        if (ackedAtMs > prev) pending.listened[memberId] = ackedAtMs;
      } else {
        final prev = pending.read[memberId] ?? 0;
        if (ackedAtMs > prev) pending.read[memberId] = ackedAtMs;
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: entryId,
      );
    }

    if (kind == 'listened') {
      final next = Map<String, int>.from(existing.listenedReceipts);
      final prev = next[memberId] ?? 0;
      if (ackedAtMs > prev) {
        next[memberId] = ackedAtMs;
        _diaryById[entryId] = existing.copyWith(listenedReceipts: next);
      }
    } else {
      final next = Map<String, int>.from(existing.readReceipts);
      final prev = next[memberId] ?? 0;
      if (ackedAtMs > prev) {
        next[memberId] = ackedAtMs;
        _diaryById[entryId] = existing.copyWith(readReceipts: next);
      }
    }

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: entryId,
    );
  }

  MergeApplyResult _applyPinNoteUpsert(SyncOp op) {
    final noteId = op.entityId.trim();
    if (noteId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }
    if (isDeviceRevoked(op.deviceId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: '已拦截来自已吊销设备的图钉批注操作',
      );
    }

    final prevClock = _pinNoteClocks[noteId];
    final existing = _pinNotes[noteId];

    // 已阅集合始终做并集（即使文本更新较旧也不丢已阅状态）。
    final mergedReaders = <String>{
      ...?existing?.readByMemberIds,
      if (op.payload['readByMemberId'] is String)
        (op.payload['readByMemberId'] as String).trim(),
    }..removeWhere((s) => s.isEmpty);

    // R1-S-10：强校验作者归属，严禁跨作者篡改已有图钉正文或位置（仅放行纯已阅回执并集）。
    if (existing != null &&
        existing.authorMemberId.isNotEmpty &&
        op.authorMemberId.trim() != existing.authorMemberId) {
      final hasReadReceipt =
          op.payload['readByMemberId'] is String &&
          (op.payload['readByMemberId'] as String).trim().isNotEmpty;
      final incomingRawText = op.payload['text'] as String?;
      final sanitizedIncoming = incomingRawText == null
          ? null
          : SyncTextSanitizer.sanitizeSingleLine(
              incomingRawText,
              maxGraphemes: PhotoPinNote.maxTextLength,
            );
      final triesToMutateText =
          sanitizedIncoming != null && sanitizedIncoming != existing.text;
      final triesToMutatePos =
          (op.payload['normalizedX'] is num &&
              ((op.payload['normalizedX'] as num).toDouble().clamp(0.0, 1.0) -
                          existing.clampedX)
                      .abs() >
                  1e-6) ||
          (op.payload['normalizedY'] is num &&
              ((op.payload['normalizedY'] as num).toDouble().clamp(0.0, 1.0) -
                          existing.clampedY)
                      .abs() >
                  1e-6);
      if (triesToMutateText || triesToMutatePos || !hasReadReceipt) {
        _securityBlockedCount += 1;
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedBySecurityGuard,
          canonicalEntityId: noteId,
          message: '严禁跨作者篡改伴侣署名的图钉批注',
        );
      }
      if (mergedReaders.length != existing.readByMemberIds.length) {
        _pinNotes[noteId] = existing.copyWith(readByMemberIds: mergedReaders);
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.applied,
          canonicalEntityId: noteId,
        );
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    if (prevClock != null && op.hlc <= prevClock) {
      if (existing != null &&
          mergedReaders.length != existing.readByMemberIds.length) {
        _pinNotes[noteId] = existing.copyWith(readByMemberIds: mergedReaders);
      }
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    final rawPhotoId =
        (op.payload['photoId'] as String?)?.trim() ?? existing?.photoId ?? '';
    final canonicalPhotoId = resolveCanonicalPhotoId(rawPhotoId);

    // R1-S-10：单张照片活跃图钉硬上限 32 枚，防止远端无限刷屏 DoS。
    if (existing == null || existing.isDeleted) {
      var activeCount = 0;
      for (final n in _pinNotes.values) {
        if (!n.isDeleted &&
            resolveCanonicalPhotoId(n.photoId) == canonicalPhotoId) {
          activeCount += 1;
        }
      }
      if (activeCount >= maxPinNotesPerPhoto) {
        _securityBlockedCount += 1;
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedBySecurityGuard,
          canonicalEntityId: noteId,
          message: '单张照片图钉批注已达 $maxPinNotesPerPhoto 枚安全上限',
        );
      }
    }

    final rawText = (op.payload['text'] as String?) ?? existing?.text ?? '';
    final sanitizedText = SyncTextSanitizer.sanitizeSingleLine(
      rawText,
      maxGraphemes: PhotoPinNote.maxTextLength,
    );
    if (existing == null && sanitizedText.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    final nx = (op.payload['normalizedX'] as num?)?.toDouble() ??
        existing?.normalizedX ??
        0.5;
    final ny = (op.payload['normalizedY'] as num?)?.toDouble() ??
        existing?.normalizedY ??
        0.5;

    _pinNotes[noteId] = PhotoPinNote(
      noteId: noteId,
      photoId: canonicalPhotoId,
      authorMemberId: existing?.authorMemberId.isNotEmpty == true
          ? existing!.authorMemberId
          : op.authorMemberId,
      normalizedX: nx.isFinite ? nx.clamp(0.0, 1.0).toDouble() : 0.5,
      normalizedY: ny.isFinite ? ny.clamp(0.0, 1.0).toDouble() : 0.5,
      text: sanitizedText,
      createdAtMs:
          existing?.createdAtMs ??
          ((op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs),
      updatedAtMs: op.hlc.physicalMs,
      colorTag:
          (op.payload['colorTag'] as String?) ??
          existing?.colorTag ??
          'warm_gold',
      isDeleted: false,
      readByMemberIds: mergedReaders,
    );
    _pinNoteClocks[noteId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: noteId,
    );
  }

  MergeApplyResult _applyPinNoteDelete(SyncOp op) {
    final noteId = op.entityId.trim();
    if (noteId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }
    if (isDeviceRevoked(op.deviceId)) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: '已拦截来自已吊销设备的图钉删除操作',
      );
    }
    final existing = _pinNotes[noteId];
    // R1-S-10：禁止跨作者擅自删除伴侣署名的图钉批注。
    if (existing != null &&
        existing.authorMemberId.isNotEmpty &&
        op.authorMemberId.trim().isNotEmpty &&
        op.authorMemberId.trim() != existing.authorMemberId) {
      _securityBlockedCount += 1;
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: noteId,
        message: '严禁跨作者删除伴侣署名的图钉批注',
      );
    }
    final prevClock = _pinNoteClocks[noteId];
    if (prevClock != null && op.hlc <= prevClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: noteId,
      );
    }

    _pinNotes[noteId] = PhotoPinNote(
      noteId: noteId,
      photoId: existing?.photoId ??
          resolveCanonicalPhotoId((op.payload['photoId'] as String?) ?? ''),
      authorMemberId: existing?.authorMemberId ?? op.authorMemberId,
      normalizedX: existing?.normalizedX ?? 0.5,
      normalizedY: existing?.normalizedY ?? 0.5,
      text: existing?.text ?? '',
      createdAtMs: existing?.createdAtMs ?? op.hlc.physicalMs,
      updatedAtMs: op.hlc.physicalMs,
      colorTag: existing?.colorTag ?? 'warm_gold',
      isDeleted: true,
      readByMemberIds: existing?.readByMemberIds ?? const <String>{},
    );
    _pinNoteClocks[noteId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: noteId,
    );
  }

  MergeApplyResult _applyCoTriageCreate(SyncOp op) {
    final sessionId = op.entityId.trim();
    final albumId = (op.payload['albumId'] as String?)?.trim() ?? '';
    final rawIds = op.payload['photoIds'];
    final incomingIds = <String>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        final s = resolveCanonicalPhotoId(item?.toString() ?? '');
        if (s.isNotEmpty) incomingIds.add(s);
      }
    }

    final existing = _coTriageSessions[sessionId];
    final mergedPhotoIds = <String>{
      ...?existing?.photoIds,
      ...incomingIds,
    }.toList()
      ..sort();

    _coTriageSessions[sessionId] = CoTriageSession(
      sessionId: sessionId,
      albumId: albumId.isNotEmpty ? albumId : (existing?.albumId ?? ''),
      photoIds: List<String>.unmodifiable(mergedPhotoIds),
      createdByMemberId: existing?.createdByMemberId.isNotEmpty == true
          ? existing!.createdByMemberId
          : op.authorMemberId,
      createdAtMs: _minNonZero(
        existing?.createdAtMs ?? 0,
        (op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs,
      ),
      closedAtMs: existing?.closedAtMs,
      revealOnlyWhenBothVoted:
          (op.payload['revealOnlyWhenBothVoted'] as bool?) ??
          existing?.revealOnlyWhenBothVoted ??
          true,
      votes: existing?.votes ?? const <String, Map<String, CoTriageVote>>{},
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: sessionId,
    );
  }

  MergeApplyResult _applyCoTriageVote(SyncOp op) {
    final sessionId = op.entityId.trim();
    final photoId = resolveCanonicalPhotoId(
      (op.payload['photoId'] as String?)?.trim() ?? '',
    );
    if (photoId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: sessionId,
      );
    }

    final memberId = op.authorMemberId;
    final vote = CoTriageVote.fromStorage(op.payload['vote']?.toString());
    final slotKey = '$photoId|$memberId';
    final clocks = _coTriageVoteClocks.putIfAbsent(
      sessionId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = clocks[slotKey];
    if (prevClock != null && op.hlc <= prevClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: sessionId,
      );
    }
    clocks[slotKey] = op.hlc;

    final existing =
        _coTriageSessions[sessionId] ??
        CoTriageSession(
          sessionId: sessionId,
          albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
          photoIds: <String>[photoId],
          createdByMemberId: memberId,
          createdAtMs: op.hlc.physicalMs,
        );

    final nextPhotoIds = <String>{...existing.photoIds, photoId}.toList()
      ..sort();
    final nextVotes = <String, Map<String, CoTriageVote>>{
      for (final e in existing.votes.entries)
        e.key: Map<String, CoTriageVote>.from(e.value),
    };
    final photoVotes = nextVotes.putIfAbsent(
      photoId,
      () => <String, CoTriageVote>{},
    );
    photoVotes[memberId] = vote;

    _coTriageSessions[sessionId] = existing.copyWith(
      photoIds: nextPhotoIds,
      votes: nextVotes,
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: sessionId,
    );
  }

  MergeApplyResult _applyCoTriageClose(SyncOp op) {
    final sessionId = op.entityId.trim();
    final closedAt =
        (op.payload['closedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final existing = _coTriageSessions[sessionId];
    if (existing == null) {
      _coTriageSessions[sessionId] = CoTriageSession(
        sessionId: sessionId,
        albumId: (op.payload['albumId'] as String?)?.trim() ?? '',
        photoIds: const <String>[],
        createdByMemberId: op.authorMemberId,
        createdAtMs: closedAt,
        closedAtMs: closedAt,
      );
    } else {
      final mergedClosed = existing.closedAtMs == null
          ? closedAt
          : (closedAt > existing.closedAtMs! ? closedAt : existing.closedAtMs);
      _coTriageSessions[sessionId] = existing.copyWith(
        closedAtMs: mergedClosed,
      );
    }
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: sessionId,
    );
  }

  MergeApplyResult _applyBucketPerspectiveUpsert(SyncOp op) {
    final bucketItemId = op.entityId.trim();
    final memberId = op.authorMemberId;
    final noteText = (op.payload['note'] as String?) ?? '';
    final moodTag = (op.payload['moodTag'] as String?) ?? '';
    final completed = (op.payload['completed'] as bool?) ?? true;
    final linkedPhoto = resolveCanonicalPhotoId(
      (op.payload['linkedPhotoId'] as String?)?.trim() ?? '',
    );

    final existing =
        _bucketRecords[bucketItemId] ??
        BucketDualPerspectiveRecord(bucketItemId: bucketItemId);

    final clocks = _bucketNoteClocks.putIfAbsent(
      bucketItemId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = clocks[memberId];

    final nextNotes = Map<String, BucketMemberNote>.from(
      existing.notesByMember,
    );
    if (prevClock == null || op.hlc > prevClock) {
      clocks[memberId] = op.hlc;
      if (noteText.isNotEmpty || moodTag.isNotEmpty) {
        final rawNoteUpdatedAt =
            (op.payload['noteUpdatedAtMs'] as num?)?.toInt();
        final noteUpdatedAtMs =
            (rawNoteUpdatedAt != null && rawNoteUpdatedAt > 0)
            ? rawNoteUpdatedAt
            : op.hlc.physicalMs;
        nextNotes[memberId] = BucketMemberNote(
          memberId: memberId,
          note: noteText,
          updatedAtMs: noteUpdatedAtMs,
          moodTag: moodTag,
        );
      }
    }

    final nextCompletedBy = <String>{
      ...existing.completedByMemberIds,
      if (completed) memberId,
    };
    final nextLinkedPhotos = <String>{
      ...existing.linkedPhotoIds,
      if (linkedPhoto.isNotEmpty) linkedPhoto,
    };
    final incomingCompletedAt = completed
        ? ((op.payload['completedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs)
        : 0;
    final mergedCompletedAt = existing.completedAtMs == null
        ? (incomingCompletedAt > 0 ? incomingCompletedAt : null)
        : (incomingCompletedAt > 0 &&
                  incomingCompletedAt < existing.completedAtMs!
              ? incomingCompletedAt
              : existing.completedAtMs);

    _bucketRecords[bucketItemId] = BucketDualPerspectiveRecord(
      bucketItemId: bucketItemId,
      completedByMemberIds: Set<String>.unmodifiable(nextCompletedBy),
      completedAtMs: mergedCompletedAt,
      notesByMember: Map<String, BucketMemberNote>.unmodifiable(nextNotes),
      linkedPhotoIds: Set<String>.unmodifiable(nextLinkedPhotos),
    );

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: bucketItemId,
    );
  }

  MergeApplyResult _applyCapsuleDeliver(SyncOp op) {
    final capsuleId = op.entityId.trim();
    final existing = _capsules[capsuleId];
    final incomingTitle = (op.payload['title'] as String?) ?? '一封未拆封的火漆来信';
    final incomingUnlockAt = (op.payload['unlockAtMs'] as num?)?.toInt() ?? 0;
    final incomingCreatedAt =
        (op.payload['createdAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final incomingSealed =
        (op.payload['sealedCiphertextB64'] as String?) ?? '';
    if (existing != null) {
      // 乱序容错：若 capsuleOpen 早于 capsuleDeliver 到达并建了空壳占位，则补全密文与元数据并保留已拆封态。
      final needsHydrate =
          existing.sealedCiphertextB64.isEmpty &&
          (incomingSealed.isNotEmpty ||
              existing.senderMemberId.isEmpty ||
              existing.title.isEmpty);
      if (!needsHydrate) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.duplicateIgnored,
          canonicalEntityId: capsuleId,
        );
      }
      _capsules[capsuleId] = RemoteTimeCapsuleNotice(
        capsuleId: capsuleId,
        senderMemberId: existing.senderMemberId.isNotEmpty
            ? existing.senderMemberId
            : op.authorMemberId,
        title: existing.title.isNotEmpty ? existing.title : incomingTitle,
        unlockAtMs: existing.unlockAtMs > 0
            ? existing.unlockAtMs
            : incomingUnlockAt,
        createdAtMs: incomingCreatedAt > 0
            ? incomingCreatedAt
            : existing.createdAtMs,
        sealedCiphertextB64: incomingSealed,
        isOpened: existing.isOpened,
        openedAtMs: existing.openedAtMs,
        openedByMemberId: existing.openedByMemberId,
      );
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.applied,
        canonicalEntityId: capsuleId,
      );
    }
    _capsules[capsuleId] = RemoteTimeCapsuleNotice(
      capsuleId: capsuleId,
      senderMemberId: op.authorMemberId,
      title: incomingTitle,
      unlockAtMs: incomingUnlockAt,
      createdAtMs: incomingCreatedAt,
      sealedCiphertextB64: incomingSealed,
    );
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: capsuleId,
    );
  }

  MergeApplyResult _applyCapsuleOpen(SyncOp op) {
    final capsuleId = op.entityId.trim();
    final existing = _capsules[capsuleId];
    if (existing != null && existing.isOpened) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.duplicateIgnored,
        canonicalEntityId: capsuleId,
      );
    }
    final openedAt =
        (op.payload['openedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    if (existing == null) {
      _capsules[capsuleId] = RemoteTimeCapsuleNotice(
        capsuleId: capsuleId,
        senderMemberId: (op.payload['senderMemberId'] as String?) ?? '',
        title: (op.payload['title'] as String?) ?? '',
        unlockAtMs: 0,
        createdAtMs: openedAt,
        isOpened: true,
        openedAtMs: openedAt,
        openedByMemberId: op.authorMemberId,
      );
    } else {
      final mergedOpenedAt = existing.openedAtMs == null
          ? openedAt
          : (openedAt < existing.openedAtMs! ? openedAt : existing.openedAtMs);
      _capsules[capsuleId] = existing.copyWith(
        isOpened: true,
        openedAtMs: mergedOpenedAt,
        openedByMemberId: existing.openedByMemberId ?? op.authorMemberId,
      );
    }
    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: capsuleId,
    );
  }

  /// V11.2 合并同成员多设备公告（强制归属 authorMemberId 且单成员严格 <= 5 台设备）。
  MergeApplyResult _applyDeviceAnnounce(SyncOp op) {
    final memberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    if (memberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != memberId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: op.entityId,
        message: '设备公告归属成员与操作作者不匹配',
      );
    }
    final deviceId = op.entityId.trim().isNotEmpty
        ? op.entityId.trim()
        : ((op.payload['deviceId'] as String?)?.trim() ?? '');
    if (deviceId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    // V11.2 吊销永久不可逆墓碑：禁止已吊销设备借递增 HLC 重新 deviceAnnounce 复活。
    if (isDeviceRevoked(deviceId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: deviceId,
        message: '该设备已被永久吊销，禁止重新公告复活',
      );
    }

    // 防止跨成员 deviceId 冲突抢注。
    for (final entry in _memberDevices.entries) {
      if (entry.key != memberId && entry.value.containsKey(deviceId)) {
        return MergeApplyResult(
          opId: op.opId,
          outcome: MergeApplyOutcome.blockedBySecurityGuard,
          canonicalEntityId: deviceId,
          message: '设备标识已归属其他成员，禁止跨成员抢注',
        );
      }
    }

    final devClocks = _memberDeviceClocks.putIfAbsent(
      memberId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = devClocks[deviceId];
    if (prevClock != null && op.hlc <= prevClock) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    final devicesMap = _memberDevices.putIfAbsent(
      memberId,
      () => <String, SyncDevice>{},
    );
    final seededIds = _seededMemberDeviceIds[memberId] ?? const <String>{};
    final activeDeviceIds = <String>{
      ...devicesMap.keys,
      for (final id in seededIds)
        if (!isDeviceRevoked(id)) id,
    };
    if (!activeDeviceIds.contains(deviceId) &&
        activeDeviceIds.length >= CoupleMember.maxDevicesPerMember) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
        message: '单成员最多授权 ${CoupleMember.maxDevicesPerMember} 台设备',
      );
    }

    final deviceName = (op.payload['deviceName'] as String?)?.trim() ?? '';
    final formFactor = DeviceFormFactor.fromStorage(
      op.payload['formFactor'] as String?,
    );
    final pubKey = (op.payload['publicKeyB64'] as String?)?.trim() ?? '';
    final addedAtMs =
        (op.payload['addedAtMs'] as num?)?.toInt() ?? op.hlc.physicalMs;
    final appVersion =
        (op.payload['appVersion'] as String?)?.trim().isNotEmpty == true
        ? (op.payload['appVersion'] as String).trim()
        : '11.2.0';

    devicesMap[deviceId] = SyncDevice(
      deviceId: deviceId,
      memberId: memberId,
      deviceName: deviceName.isNotEmpty ? deviceName : 'Ta 的${formFactor.label}',
      formFactor: formFactor,
      publicKeyB64: pubKey,
      addedAtMs: addedAtMs,
      lastSeenAtMs: op.hlc.physicalMs,
      isCurrentDevice: false,
      isOnline: true,
      appVersion: appVersion,
    );
    devClocks[deviceId] = op.hlc;

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: deviceId,
    );
  }

  /// V11.2 合并同成员移除/吊销授权设备操作。
  MergeApplyResult _applyDeviceRevoke(SyncOp op) {
    final memberId = op.authorMemberId.trim();
    final payloadMemberId = (op.payload['memberId'] as String?)?.trim() ?? '';
    if (memberId.isEmpty ||
        (payloadMemberId.isNotEmpty && payloadMemberId != memberId)) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.blockedBySecurityGuard,
        canonicalEntityId: op.entityId,
        message: '设备吊销归属成员与操作作者不匹配',
      );
    }
    final deviceId = op.entityId.trim().isNotEmpty
        ? op.entityId.trim()
        : ((op.payload['deviceId'] as String?)?.trim() ?? '');
    if (deviceId.isEmpty) {
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    final revokeClocks = _revokedDeviceClocks.putIfAbsent(
      memberId,
      () => <String, HlcTimestamp>{},
    );
    final prevRevoke = revokeClocks[deviceId];
    if (prevRevoke != null && op.hlc <= prevRevoke) {
      // 确保已被移除且不因失窃设备时钟超前而失效。
      _memberDevices[memberId]?.remove(deviceId);
      return MergeApplyResult(
        opId: op.opId,
        outcome: MergeApplyOutcome.staleIgnored,
        canonicalEntityId: deviceId,
      );
    }

    // 安全优先：合法吊销永久胜过任何时钟超前的 deviceAnnounce。
    revokeClocks[deviceId] = op.hlc;
    _memberDevices[memberId]?.remove(deviceId);

    return MergeApplyResult(
      opId: op.opId,
      outcome: MergeApplyOutcome.applied,
      canonicalEntityId: deviceId,
    );
  }

  bool _applyPhotoLwwField({
    required String canonicalId,
    required String fieldName,
    required String newValue,
    required HlcTimestamp hlc,
    required String actorMemberId,
  }) {
    final record = _photos[canonicalId];
    if (record == null) return false;

    final fieldMap = _photoFieldClocks.putIfAbsent(
      canonicalId,
      () => <String, HlcTimestamp>{},
    );
    final prevClock = fieldMap[fieldName];
    final currentValue = _readPhotoField(record, fieldName);

    if (prevClock != null && hlc <= prevClock) {
      // 乱序到达的较旧值：不覆盖当前值，但若它比当前已记录的前值更新，可补记 1 步可撤回前值。
      if (hlc < prevClock) {
        final undoMap = _photoFieldUndo.putIfAbsent(
          canonicalId,
          () => <String, FieldUndoSnapshot>{},
        );
        final existingUndo = undoMap[fieldName];
        if (existingUndo == null ||
            (existingUndo.previousHlcRaw.isNotEmpty &&
                hlc > HlcTimestamp.parse(existingUndo.previousHlcRaw))) {
          undoMap[fieldName] = FieldUndoSnapshot(
            fieldName: fieldName,
            previousValue: newValue,
            previousHlcRaw: hlc.serialize(),
            currentValue: currentValue,
            currentHlcRaw: prevClock.serialize(),
            updatedByMemberId: actorMemberId,
            updatedAtMs: prevClock.physicalMs,
          );
        }
      }
      return false;
    }

    if (prevClock != null) {
      final undoMap = _photoFieldUndo.putIfAbsent(
        canonicalId,
        () => <String, FieldUndoSnapshot>{},
      );
      undoMap[fieldName] = FieldUndoSnapshot(
        fieldName: fieldName,
        previousValue: currentValue,
        previousHlcRaw: prevClock.serialize(),
        currentValue: newValue,
        currentHlcRaw: hlc.serialize(),
        updatedByMemberId: actorMemberId,
        updatedAtMs: hlc.physicalMs,
      );
    }

    fieldMap[fieldName] = hlc;
    _photos[canonicalId] = _writePhotoField(record, fieldName, newValue);
    return true;
  }

  /// 基于心标、隐藏标与回收站时钟重算照片派生状态（确保挚爱保护锁与乱序并发严格满足交换律）。
  void _recomputePhotoDerivedFlags(String canonicalId) {
    final record = _photos[canonicalId];
    if (record == null) return;

    final likes = <String>{};
    final heartSlots = _heartClocks[canonicalId];
    if (heartSlots != null) {
      for (final e in heartSlots.entries) {
        if (e.value.value) likes.add(e.key);
      }
    }

    final hidden = <String>{};
    final hideSlots = _hideClocks[canonicalId];
    if (hideSlots != null) {
      for (final e in hideSlots.entries) {
        if (e.value.value) hidden.add(e.key);
      }
    }

    final trashSlot = _trashClocks[canonicalId];
    var effectiveTrashed = false;
    if (trashSlot != null && trashSlot.isTrashed) {
      // 并发保护律与严格交换律：
      // 1. 当前仍受双人挚爱或伴侣点赞保护时，单方软删不可生效；
      // 2. 若伴侣在该单方软删之后更新了点赞态（hlc > trashSlot.hlc），则旧单方软删被永久中和，
      //    防止先前被保护锁挡住的旧软删在后续取消点赞时“僵尸复活”拖图入回收站。
      // 本规则仅依赖 LWW 寄存器 (_trashClocks, _heartClocks) 的最终值，对任意到达顺序 100% 交换收敛。
      final blockedByMutual = protectMutualFavorites && likes.length >= 2;
      final blockedByPartner =
          protectPartnerLiked &&
          likes.any((id) => id != trashSlot.actorMemberId);
      final neutralizedByLaterPartnerHeart =
          !trashSlot.confirmedByBoth &&
          heartSlots != null &&
          heartSlots.entries.any(
            (e) =>
                e.key != trashSlot.actorMemberId && e.value.hlc > trashSlot.hlc,
          );
      if (trashSlot.confirmedByBoth ||
          (!blockedByMutual &&
              !blockedByPartner &&
              !neutralizedByLaterPartnerHeart)) {
        effectiveTrashed = true;
      }
    }

    _photos[canonicalId] = record.copyWith(
      likedByMemberIds: likes,
      hiddenByMemberIds: hidden,
      isTrashed: effectiveTrashed,
    );

    if (effectiveTrashed && trashSlot != null) {
      _trashBin[canonicalId] = SharedTrashEntry(
        photoId: canonicalId,
        albumId: record.albumId,
        deletedByMemberId: trashSlot.actorMemberId,
        deletedAtMs: trashSlot.atMs,
        expiresAtMs: trashSlot.atMs + SharedTrashEntry.retentionMs,
        wasMutualFavorite: likes.length >= 2,
        reason: trashSlot.reason,
      );
    } else if (_trashBin.containsKey(canonicalId) &&
        !_trashBin[canonicalId]!.isRestored) {
      // 保护锁守护复活或被还原时移出活跃回收站。
      _trashBin.remove(canonicalId);
    }
  }

  /// 当同 `sha256` 并发导入出现字典序更小的 `photoId` 时，原子归并已有槽位到新规范主键。
  void _relocateCanonicalPhotoId({
    required String oldId,
    required String newId,
  }) {
    final oldPhoto = _photos.remove(oldId);
    final existingNew = _photos[newId];
    final oldFieldClocks = _photoFieldClocks.remove(oldId);
    final newFieldClocks = _photoFieldClocks.putIfAbsent(
      newId,
      () => <String, HlcTimestamp>{},
    );
    final oldOrigin = _photoOriginClocks.remove(oldId);
    final newOrigin = _photoOriginClocks[newId];
    final pickOldOrigin =
        oldOrigin != null && (newOrigin == null || oldOrigin < newOrigin);
    if (pickOldOrigin) {
      _photoOriginClocks[newId] = oldOrigin;
    }

    if (oldPhoto != null) {
      if (existingNew == null) {
        final aliases = <String>{...oldPhoto.aliasPhotoIds, oldId}
          ..remove(newId);
        _photos[newId] = oldPhoto.copyWith(
          photoId: newId,
          aliasPhotoIds: aliases,
        );
        if (oldFieldClocks != null) {
          newFieldClocks.addAll(oldFieldClocks);
        }
      } else {
        final mergedAliases = <String>{
          ...existingNew.aliasPhotoIds,
          ...oldPhoto.aliasPhotoIds,
          oldId,
        }..remove(newId);
        var merged = existingNew.copyWith(
          sha256: _minNonEmptyString(existingNew.sha256, oldPhoto.sha256),
          takenAtMs: _minNonZero(existingNew.takenAtMs, oldPhoto.takenAtMs),
          createdAtMs: _minNonZero(
            existingNew.createdAtMs,
            oldPhoto.createdAtMs,
          ),
          addedByMemberId: pickOldOrigin || existingNew.addedByMemberId.isEmpty
              ? oldPhoto.addedByMemberId
              : existingNew.addedByMemberId,
          layer: _mergeLayer(existingNew.layer, oldPhoto.layer),
          thumbBlobHash: _minNonEmptyString(
            existingNew.thumbBlobHash,
            oldPhoto.thumbBlobHash,
          ),
          originalBlobHash: _minNonEmptyString(
            existingNew.originalBlobHash,
            oldPhoto.originalBlobHash,
          ),
          fileSizeBytes: oldPhoto.fileSizeBytes > existingNew.fileSizeBytes
              ? oldPhoto.fileSizeBytes
              : existingNew.fileSizeBytes,
          aliasPhotoIds: mergedAliases,
        );
        if (oldFieldClocks != null) {
          for (final entry in oldFieldClocks.entries) {
            final curClock = newFieldClocks[entry.key];
            if (curClock == null || entry.value > curClock) {
              newFieldClocks[entry.key] = entry.value;
              merged = _writePhotoField(
                merged,
                entry.key,
                _readPhotoField(oldPhoto, entry.key),
              );
            }
          }
        }
        _photos[newId] = merged;
      }
    } else if (oldFieldClocks != null) {
      for (final entry in oldFieldClocks.entries) {
        final cur = newFieldClocks[entry.key];
        if (cur == null || entry.value > cur) {
          newFieldClocks[entry.key] = entry.value;
        }
      }
    }

    final oldUndo = _photoFieldUndo.remove(oldId);
    if (oldUndo != null) {
      final target = _photoFieldUndo.putIfAbsent(
        newId,
        () => <String, FieldUndoSnapshot>{},
      );
      for (final e in oldUndo.entries) {
        target.putIfAbsent(e.key, () => e.value);
      }
    }
    _mergeNestedMap(
      _heartClocks,
      oldId,
      newId,
      (a, b) => a.hlc >= b.hlc ? a : b,
    );
    _mergeNestedMap(
      _hideClocks,
      oldId,
      newId,
      (a, b) => a.hlc >= b.hlc ? a : b,
    );

    final oldTrashClock = _trashClocks.remove(oldId);
    if (oldTrashClock != null) {
      final existing = _trashClocks[newId];
      if (existing == null || oldTrashClock.hlc > existing.hlc) {
        _trashClocks[newId] = oldTrashClock;
      }
    }
    final oldTrash = _trashBin.remove(oldId);
    if (oldTrash != null) {
      _trashBin[newId] = oldTrash.copyWith(photoId: newId);
    }

    for (final entry in _diaryById.entries.toList()) {
      if (entry.value.photoId == oldId) {
        _diaryById[entry.key] = ExchangeDiaryEntry(
          entryId: entry.value.entryId,
          photoId: newId,
          authorMemberId: entry.value.authorMemberId,
          authorDeviceId: entry.value.authorDeviceId,
          createdAtMs: entry.value.createdAtMs,
          text: entry.value.text,
          voiceBlobHash: entry.value.voiceBlobHash,
          voiceCipherSha256: entry.value.voiceCipherSha256,
          voiceDurationMs: entry.value.voiceDurationMs,
          waveformBars: entry.value.waveformBars,
          readReceipts: entry.value.readReceipts,
          listenedReceipts: entry.value.listenedReceipts,
          highlights: entry.value.highlights,
          highlightsUpdatedAtMs: entry.value.highlightsUpdatedAtMs,
          highlightsHlcRaw: entry.value.highlightsHlcRaw,
        );
      }
    }

    for (final entry in _pinNotes.entries.toList()) {
      if (entry.value.photoId == oldId) {
        _pinNotes[entry.key] = PhotoPinNote(
          noteId: entry.value.noteId,
          photoId: newId,
          authorMemberId: entry.value.authorMemberId,
          normalizedX: entry.value.normalizedX,
          normalizedY: entry.value.normalizedY,
          text: entry.value.text,
          createdAtMs: entry.value.createdAtMs,
          updatedAtMs: entry.value.updatedAtMs,
          colorTag: entry.value.colorTag,
          isDeleted: entry.value.isDeleted,
          readByMemberIds: entry.value.readByMemberIds,
        );
      }
    }

    for (final entry in _coTriageSessions.entries.toList()) {
      final session = entry.value;
      final hasOldInList = session.photoIds.contains(oldId);
      final hasOldInVotes = session.votes.containsKey(oldId);
      if (!hasOldInList && !hasOldInVotes) continue;
      final nextPhotoIds = <String>[];
      final seenIds = <String>{};
      for (final pid in session.photoIds) {
        final mapped = pid == oldId ? newId : pid;
        if (seenIds.add(mapped)) {
          nextPhotoIds.add(mapped);
        }
      }
      final nextVotes = <String, Map<String, CoTriageVote>>{
        for (final ve in session.votes.entries)
          if (ve.key != oldId)
            ve.key: Map<String, CoTriageVote>.from(ve.value),
      };
      final oldPhotoVotes = session.votes[oldId];
      final voteClocks = _coTriageVoteClocks[entry.key];
      if (oldPhotoVotes != null) {
        final targetVotes = nextVotes.putIfAbsent(
          newId,
          () => <String, CoTriageVote>{},
        );
        for (final mv in oldPhotoVotes.entries) {
          final oldKey = '$oldId|${mv.key}';
          final newKey = '$newId|${mv.key}';
          final oldClock = voteClocks?.remove(oldKey);
          final curClock = voteClocks?[newKey];
          if (!targetVotes.containsKey(mv.key) ||
              (oldClock != null &&
                  (curClock == null || oldClock > curClock))) {
            targetVotes[mv.key] = mv.value;
            if (oldClock != null && voteClocks != null) {
              voteClocks[newKey] = oldClock;
            }
          }
        }
      }
      _coTriageSessions[entry.key] = session.copyWith(
        photoIds: nextPhotoIds,
        votes: nextVotes,
      );
    }

    for (final entry in _bucketRecords.entries.toList()) {
      final rec = entry.value;
      if (!rec.linkedPhotoIds.contains(oldId)) continue;
      final nextLinked = <String>{
        for (final pid in rec.linkedPhotoIds) pid == oldId ? newId : pid,
      };
      _bucketRecords[entry.key] = rec.copyWith(linkedPhotoIds: nextLinked);
    }

    _recomputePhotoDerivedFlags(newId);
  }

  static String _shaKeyFor(String albumId, String sha256) =>
      '${albumId.trim()}|${sha256.trim().toLowerCase()}';

  void _mergeNestedMap<T>(
    Map<String, Map<String, T>> container,
    String oldId,
    String newId,
    T Function(T a, T b) pickWinner,
  ) {
    final oldMap = container.remove(oldId);
    if (oldMap == null) return;
    final target = container.putIfAbsent(newId, () => <String, T>{});
    for (final e in oldMap.entries) {
      final cur = target[e.key];
      target[e.key] = cur == null ? e.value : pickWinner(cur, e.value);
    }
  }

  String _readPhotoField(SyncPhotoRecord record, String fieldName) {
    return switch (fieldName) {
      'albumId' => record.albumId,
      'caption' => record.caption,
      'location' => record.location,
      'dateLabel' => record.dateLabel,
      'weatherTag' => record.weatherTag,
      'orderKey' => record.orderKey,
      _ => '',
    };
  }

  SyncPhotoRecord _writePhotoField(
    SyncPhotoRecord record,
    String fieldName,
    String value,
  ) {
    return switch (fieldName) {
      'albumId' => record.copyWith(albumId: value),
      'caption' => record.copyWith(caption: value),
      'location' => record.copyWith(location: value),
      'dateLabel' => record.copyWith(dateLabel: value),
      'weatherTag' => record.copyWith(weatherTag: value),
      'orderKey' => record.copyWith(orderKey: value),
      _ => record,
    };
  }

  static int _comparePhotoOrder(SyncPhotoRecord a, SyncPhotoRecord b) {
    final byKey = FractionalIndex.compare(a.orderKey, b.orderKey);
    if (byKey != 0) return byKey;
    final byCreated = a.createdAtMs.compareTo(b.createdAtMs);
    if (byCreated != 0) return byCreated;
    return a.photoId.compareTo(b.photoId);
  }

  static final RegExp _sha256Hex64Regex = RegExp(r'^[0-9a-f]{64}$');

  static bool _isValidSha256Hex64(String value) =>
      value.length == 64 && _sha256Hex64Regex.hasMatch(value);

  static int _minNonZero(int a, int b) {
    if (a <= 0) return b;
    if (b <= 0) return a;
    return a < b ? a : b;
  }

  static String _minNonEmptyString(String a, String b) {
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    return a.compareTo(b) <= 0 ? a : b;
  }

  static SpaceIsolationLayer _mergeLayer(
    SpaceIsolationLayer a,
    SpaceIsolationLayer b,
  ) {
    if (a == SpaceIsolationLayer.shared || b == SpaceIsolationLayer.shared) {
      return SpaceIsolationLayer.shared;
    }
    return a;
  }

  Map<String, Object?> _buildCanonicalStateMap({
    required bool includeInternalClocks,
  }) {
    Map<String, dynamic> sortedMap<T>(
      Map<String, T> source,
      dynamic Function(T value) encode,
    ) {
      final keys = source.keys.toList()..sort();
      return <String, dynamic>{for (final k in keys) k: encode(source[k] as T)};
    }

    final result = <String, Object?>{
      'albums': sortedMap(_albums, (v) => v.toJson()),
      'photos': sortedMap(_photos, (v) => v.toJson()),
      'trashBin': sortedMap(_trashBin, (v) => v.toJson()),
      'diaryById': sortedMap(_diaryById, (v) => v.toJson()),
      'pinNotes': sortedMap(_pinNotes, (v) => v.toJson()),
      'coTriageSessions': sortedMap(_coTriageSessions, (v) => v.toJson()),
      'bucketRecords': sortedMap(_bucketRecords, (v) => v.toJson()),
      'capsules': sortedMap(_capsules, (v) => v.toJson()),
      if (_recordedUnbindNotice != null)
        'recordedUnbindNotice': _recordedUnbindNotice!.toJson(),
      if (_memberDevices.isNotEmpty)
        'memberDevices': sortedMap(
          _memberDevices,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        ),
      if (_memberDisplayNames.isNotEmpty)
        'memberDisplayNames': sortedMap(_memberDisplayNames, (v) => v),
    };

    if (includeInternalClocks) {
      if (_unbindClock != null) {
        result['unbindClock'] = _unbindClock!.toJson();
      }
      if (_spaceMetaClock != null) {
        result['spaceMetaClock'] = _spaceMetaClock!.toJson();
      }
      if (_spaceMetaFieldClocks.isNotEmpty) {
        result['spaceMetaFieldClocks'] = sortedMap(
          _spaceMetaFieldClocks,
          (v) => v.toJson(),
        );
      }
      if (_preservedUnknownOps.isNotEmpty) {
        result['preservedUnknownOps'] = sortedMap(
          _preservedUnknownOps,
          (v) => v.toJson(),
        );
      }
      if (_memberDeviceClocks.isNotEmpty) {
        result['memberDeviceClocks'] = sortedMap(
          _memberDeviceClocks,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        );
      }
      if (_revokedDeviceClocks.isNotEmpty) {
        result['revokedDeviceClocks'] = sortedMap(
          _revokedDeviceClocks,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        );
      }
      result['albumClocks'] = sortedMap(_albumClocks, (v) => v.toJson());
      result['albumRevealClocks'] = sortedMap(
        _albumRevealClocks,
        (v) => v.toJson(),
      );
      result['photoIdAliases'] = sortedMap(_photoIdAliases, (v) => v);
      result['photoOriginClocks'] = sortedMap(
        _photoOriginClocks,
        (v) => v.toJson(),
      );
      result['photoFieldClocks'] = sortedMap(
        _photoFieldClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['photoFieldUndo'] = sortedMap(
        _photoFieldUndo,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['heartClocks'] = sortedMap(
        _heartClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['hideClocks'] = sortedMap(
        _hideClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['trashClocks'] = sortedMap(_trashClocks, (v) => v.toJson());
      result['pendingDiaryReceipts'] = sortedMap(
        _pendingDiaryReceipts,
        (v) => v.toJson(),
      );
      if (_diaryLayers.isNotEmpty) {
        result['diaryLayers'] = sortedMap(_diaryLayers, (v) => v.storageValue);
      }
      if (_diaryHighlightClocks.isNotEmpty) {
        result['diaryHighlightClocks'] = sortedMap(
          _diaryHighlightClocks,
          (v) => v.toJson(),
        );
      }
      if (_diaryHighlightMemberSlots.isNotEmpty) {
        result['diaryHighlightMemberSlots'] = sortedMap(
          _diaryHighlightMemberSlots,
          (inner) => sortedMap(inner, (v) => v.toJson()),
        );
      }
      if (_pendingDiaryHighlights.isNotEmpty) {
        result['pendingDiaryHighlights'] = sortedMap(
          _pendingDiaryHighlights,
          (v) => v.toJson(),
        );
      }
      result['pinNoteClocks'] = sortedMap(_pinNoteClocks, (v) => v.toJson());
      result['coTriageVoteClocks'] = sortedMap(
        _coTriageVoteClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
      result['bucketNoteClocks'] = sortedMap(
        _bucketNoteClocks,
        (inner) => sortedMap(inner, (v) => v.toJson()),
      );
    }

    return result;
  }

  static void _importBoolSlotMap(
    Object? raw,
    Map<String, Map<String, _LwwBoolSlot>> target,
  ) {
    if (raw is! Map) return;
    for (final e in raw.entries) {
      if (e.value is Map) {
        final inner = <String, _LwwBoolSlot>{};
        for (final se in (e.value as Map).entries) {
          if (se.value is Map) {
            inner[se.key.toString()] = _LwwBoolSlot.fromJson(
              Map<String, dynamic>.from(se.value as Map),
            );
          }
        }
        target[e.key.toString()] = inner;
      }
    }
  }
}
