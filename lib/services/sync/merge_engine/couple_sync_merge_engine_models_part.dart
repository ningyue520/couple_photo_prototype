part of '../couple_sync_merge_engine.dart';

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

/// 过滤检查点状态合入后的结构化影响摘要。
@immutable
class FilteredSnapshotMergeResult {
  const FilteredSnapshotMergeResult({
    this.didMutate = false,
    this.affectedAlbumIds = const <String>{},
    this.affectedPhotoIds = const <String>{},
    this.affectedDiaryIds = const <String>{},
    this.affectedHeartPhotoIds = const <String>{},
    this.affectedBucketIds = const <String>{},
    this.affectedCapsuleIds = const <String>{},
    this.anniversariesUpdated = false,
    this.spaceMetaUpdated = false,
    this.revokedDeviceIdsAdded = const <String>{},
  });

  final bool didMutate;
  final Set<String> affectedAlbumIds;
  final Set<String> affectedPhotoIds;
  final Set<String> affectedDiaryIds;
  final Set<String> affectedHeartPhotoIds;
  final Set<String> affectedBucketIds;
  final Set<String> affectedCapsuleIds;
  final bool anniversariesUpdated;
  final bool spaceMetaUpdated;
  final Set<String> revokedDeviceIdsAdded;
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
    HlcTimestamp Function(HlcTimestamp)? clampHlc,
  }) {
    if (raw is! Map) return null;
    try {
      final rawHlc = HlcTimestamp.fromJson(raw['hlc']);
      final hlc = clampHlc != null ? clampHlc(rawHlc) : rawHlc;
      HlcTimestamp? parsedBase;
      if (raw['baseHlc'] != null) {
        try {
          final rawBase = HlcTimestamp.fromJson(raw['baseHlc']);
          parsedBase = clampHlc != null ? clampHlc(rawBase) : rawBase;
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

  static _PendingDiaryHighlightSlot? tryFromJson(
    Object? raw, {
    HlcTimestamp Function(HlcTimestamp)? clampHlc,
  }) {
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
            clampHlc: clampHlc,
          );
          if (slot != null) {
            parsedSlots[key] = slot;
            if (maxHlc == null || slot.hlc > maxHlc) {
              maxHlc = slot.hlc;
            }
          }
        }
        if (parsedSlots.isEmpty) return null;
        final rawDeclaredLatest = raw['latestHlc'] != null
            ? HlcTimestamp.fromJson(raw['latestHlc'])
            : maxHlc!;
        final declaredLatest = clampHlc != null
            ? clampHlc(rawDeclaredLatest)
            : rawDeclaredLatest;
        return _PendingDiaryHighlightSlot(
          memberSlots: parsedSlots,
          latestHlc: declaredLatest > maxHlc! ? declaredLatest : maxHlc,
        );
      }
      final rawHlc = HlcTimestamp.fromJson(raw['hlc']);
      final hlc = clampHlc != null ? clampHlc(rawHlc) : rawHlc;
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
class _FilteredSnapshotMergeCtx {
  _FilteredSnapshotMergeCtx({
    required this.senderMemberId,
    required this.cleanMy,
    required this.isFromSelf,
    required this.clampIncomingHlc,
    required this.isAllowedMember,
    required this.isRevokedDev,
    required this.isClockRevoked,
    required this.clampClock,
    required this.tryParseHlc,
    required this.rejectedAlbumIds,
    required this.incomingToCanonicalPhotoId,
    required this.rejectedIncomingPhotoIds,
    required this.affectedPhotoIds,
    required this.affectedDiaryIds,
    required this.affectedBucketIds,
    required this.affectedCapsuleIds,
    required this.didMutate,
    required this.anniversariesUpdated,
    required this.spaceMetaUpdated,
  });

  final String senderMemberId;
  final String cleanMy;
  final bool isFromSelf;
  final HlcTimestamp Function(HlcTimestamp)? clampIncomingHlc;
  final bool Function(String memberId) isAllowedMember;
  final bool Function(String deviceId) isRevokedDev;
  final bool Function(HlcTimestamp hlc) isClockRevoked;
  final HlcTimestamp Function(HlcTimestamp hlc) clampClock;
  final HlcTimestamp? Function(Object? raw) tryParseHlc;
  final Set<String> rejectedAlbumIds;
  final Map<String, String> incomingToCanonicalPhotoId;
  final Set<String> rejectedIncomingPhotoIds;
  final Set<String> affectedPhotoIds;
  final Set<String> affectedDiaryIds;
  final Set<String> affectedBucketIds;
  final Set<String> affectedCapsuleIds;
  bool didMutate;
  bool anniversariesUpdated;
  bool spaceMetaUpdated;
}
