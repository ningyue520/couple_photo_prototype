import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../models/couple_space_model.dart';
import '../../utils/sync_worker_isolate.dart';

/// V11.0 同步协议当前版本号。
const int kCoupleSyncProtocolVersion = 1;

String _protoTrimmedString(Object? raw, {String fallback = ''}) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }
  return fallback;
}

String? _protoNullableTrimmedString(Object? raw) {
  if (raw is String) {
    final trimmed = raw.trim();
    return trimmed;
  }
  return null;
}

int _protoFiniteInt(Object? raw, {int fallback = 0}) {
  if (raw is int) return raw;
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim()) ?? fallback;
  return fallback;
}

bool _isJsonSafeValue(Object? value, [int depth = 0]) {
  if (depth > 12) return false;
  if (value == null || value is bool || value is String) return true;
  if (value is int) return true;
  if (value is double) return value.isFinite;
  if (value is TypedData) return false;
  if (value is List) {
    for (final item in value) {
      if (!_isJsonSafeValue(item, depth + 1)) return false;
    }
    return true;
  }
  if (value is Map) {
    for (final entry in value.entries) {
      if (entry.key is! String) return false;
      if (!_isJsonSafeValue(entry.value, depth + 1)) return false;
    }
    return true;
  }
  return false;
}

/// 混合逻辑时钟（Hybrid Logical Clock）：物理毫秒 + 逻辑计数 + `deviceId` 绝对全序。
///
/// 任意两台设备在离线并发状态下产生的操作均可按 `compareTo` 得到确定性全序，
/// 永不出现无法裁决的平局。
@immutable
class HlcTimestamp implements Comparable<HlcTimestamp> {
  const HlcTimestamp({
    required this.physicalMs,
    required this.logicalCounter,
    required this.deviceId,
  }) : assert(physicalMs >= 0),
       assert(logicalCounter >= 0);

  static const int maxPhysicalMs = 999999999999999;
  static const int maxLogicalCounter = HlcClock.maxLogicalCounter;
  static const int maxDeviceIdLength = 128;

  final int physicalMs;
  final int logicalCounter;
  final String deviceId;

  static bool _isValidDeviceId(String raw) {
    if (raw.isEmpty || raw.length > maxDeviceIdLength) return false;
    for (var i = 0; i < raw.length; i++) {
      final code = raw.codeUnitAt(i);
      if (code <= 0x1F || code == 0x7F) return false;
    }
    return true;
  }

  static String _sanitizeDeviceId(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return 'unknown';
    final buf = StringBuffer();
    for (var i = 0; i < trimmed.length && buf.length < maxDeviceIdLength; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code > 0x1F && code != 0x7F) {
        buf.writeCharCode(code);
      }
    }
    final cleaned = buf.toString().trim();
    return cleaned.isEmpty ? 'unknown' : cleaned;
  }

  /// 紧凑字典序等价编码：`000000000000000:000000:deviceId`（支持直接 SQLite 字符串排序）。
  String serialize() {
    final safeMs = physicalMs < 0
        ? 0
        : (physicalMs > maxPhysicalMs ? maxPhysicalMs : physicalMs);
    final safeCnt = logicalCounter < 0
        ? 0
        : (logicalCounter > maxLogicalCounter
              ? maxLogicalCounter
              : logicalCounter);
    final msPart = safeMs.toString().padLeft(15, '0');
    final cntPart = safeCnt.toString().padLeft(6, '0');
    return '$msPart:$cntPart:$deviceId';
  }

  /// 解析由 [serialize] 生成的 HLC 字符串。
  factory HlcTimestamp.parse(String raw) {
    final trimmed = raw.trim();
    final firstColon = trimmed.indexOf(':');
    if (firstColon <= 0) {
      throw FormatException('非法 HLC 格式（缺少分隔符）: $raw');
    }
    final secondColon = trimmed.indexOf(':', firstColon + 1);
    if (secondColon <= firstColon + 1) {
      throw FormatException('非法 HLC 格式（缺少计数段）: $raw');
    }
    final ms = int.tryParse(trimmed.substring(0, firstColon));
    final counter = int.tryParse(trimmed.substring(firstColon + 1, secondColon));
    final device = trimmed.substring(secondColon + 1);
    if (ms == null ||
        ms < 0 ||
        ms > maxPhysicalMs ||
        counter == null ||
        counter < 0 ||
        counter > maxLogicalCounter ||
        !_isValidDeviceId(device)) {
      throw FormatException('非法 HLC 字段值: $raw');
    }
    return HlcTimestamp(
      physicalMs: ms,
      logicalCounter: counter,
      deviceId: device,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'physicalMs': physicalMs,
    'logicalCounter': logicalCounter,
    'deviceId': deviceId,
  };

  factory HlcTimestamp.fromJson(Object? raw) {
    if (raw is String) {
      return HlcTimestamp.parse(raw);
    }
    if (raw is Map) {
      final rawMs = _protoFiniteInt(raw['physicalMs']);
      final rawCnt = _protoFiniteInt(raw['logicalCounter']);
      final dev = _sanitizeDeviceId(
        _protoTrimmedString(raw['deviceId'], fallback: 'unknown'),
      );
      final clampedMs = rawMs < 0
          ? 0
          : (rawMs > maxPhysicalMs ? maxPhysicalMs : rawMs);
      final clampedCnt = rawCnt < 0
          ? 0
          : (rawCnt > maxLogicalCounter ? maxLogicalCounter : rawCnt);
      return HlcTimestamp(
        physicalMs: clampedMs,
        logicalCounter: clampedCnt,
        deviceId: dev,
      );
    }
    throw FormatException('无法解析 HlcTimestamp: $raw');
  }

  @override
  int compareTo(HlcTimestamp other) {
    final byMs = physicalMs.compareTo(other.physicalMs);
    if (byMs != 0) return byMs;
    final byCounter = logicalCounter.compareTo(other.logicalCounter);
    if (byCounter != 0) return byCounter;
    return deviceId.compareTo(other.deviceId);
  }

  bool operator >(HlcTimestamp other) => compareTo(other) > 0;
  bool operator >=(HlcTimestamp other) => compareTo(other) >= 0;
  bool operator <(HlcTimestamp other) => compareTo(other) < 0;
  bool operator <=(HlcTimestamp other) => compareTo(other) <= 0;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is HlcTimestamp &&
            other.physicalMs == physicalMs &&
            other.logicalCounter == logicalCounter &&
            other.deviceId == deviceId);
  }

  @override
  int get hashCode => Object.hash(physicalMs, logicalCounter, deviceId);

  @override
  String toString() => serialize();
}

/// 单调递增混合逻辑时钟推进器（带时钟超前漂移保护）。
class HlcClock {
  HlcClock({
    required this.deviceId,
    int Function()? nowMsProvider,
    this.maxFutureDriftMs = defaultMaxFutureDriftMs,
    this.maxLocalRollbackRebaseMs = defaultMaxLocalRollbackRebaseMs,
    HlcTimestamp? initialTimestamp,
  }) : assert(deviceId.isNotEmpty),
       _nowMsProvider = nowMsProvider ?? _systemNowMs,
       _last =
           initialTimestamp ??
           HlcTimestamp(physicalMs: 0, logicalCounter: 0, deviceId: deviceId);

  static const int defaultMaxFutureDriftMs = 60 * 1000;
  static const int defaultMaxLocalRollbackRebaseMs = 15 * 60 * 1000;
  static const int quarantinedFuturePhysicalMs = 1;
  static const int maxLogicalCounter = 999999;

  final String deviceId;
  final int maxFutureDriftMs;
  final int maxLocalRollbackRebaseMs;
  final int Function() _nowMsProvider;
  HlcTimestamp _last;
  bool _clockSkewDetected = false;

  HlcTimestamp get current => _last;
  bool get hasClockSkewDetected => _clockSkewDetected;

  void clearClockSkewFlag() {
    _clockSkewDetected = false;
  }

  /// R-02 (B-08)：当本机系统时钟曾被调快超过 [maxLocalRollbackRebaseMs] 后又调回正常时间，
  /// 在重连/同步/接收远端操作前自动将本机 HLC 水位回落重锚至当前墙钟，
  /// 返回 `true` 表示确实发生了未来时钟回拨重锚（调用方应同步重锚合并引擎中的被污染未来字段时钟）。
  bool rebaseIfLocalClockRolledBack() {
    final wall = _nowMsProvider();
    final safeWall = wall < 0 ? 0 : wall;
    if (_last.physicalMs > safeWall + maxLocalRollbackRebaseMs) {
      _clockSkewDetected = true;
      _last = HlcTimestamp(
        physicalMs: safeWall,
        logicalCounter: 0,
        deviceId: deviceId,
      );
      return true;
    }
    return false;
  }

  /// 对远端传入的操作 HLC 执行未来时间漂移钳制：
  /// - 漂移在 `now + maxFutureDriftMs` 以内的正常操作原样放行，保留正常双机 LWW 序；
  /// - 超出容忍上限的异常未来时间戳一律降级到确定性常值基线 [quarantinedFuturePhysicalMs]（=1），
  ///   保证空字段可落盘、重复投递/检查点重放绝对幂等、且绝不会随本地墙钟推进倒压合法实时编辑。
  HlcTimestamp clampRemoteTimestamp(HlcTimestamp remote) {
    final wall = _nowMsProvider();
    final safeWall = wall < 0 ? 0 : wall;
    final ceiling = safeWall + maxFutureDriftMs;
    if (remote.physicalMs <= ceiling) {
      return remote;
    }
    _clockSkewDetected = true;
    return HlcTimestamp(
      physicalMs: quarantinedFuturePhysicalMs,
      logicalCounter: remote.logicalCounter,
      deviceId: remote.deviceId,
    );
  }

  /// 为本机新操作推进一个严格单调递增的 HLC；
  /// 若检测到本机历史最高水位领先当前墙钟超过 [maxLocalRollbackRebaseMs]（例如曾手动把系统日期调至未来后调回），
  /// 自动回落重锚至 `safeWall` 并标记偏差，防止本机长期锁死在未来压制伴侣正常编辑。
  HlcTimestamp nextLocal() {
    final wall = _nowMsProvider();
    final safeWall = wall < 0 ? 0 : wall;
    if (_last.physicalMs > safeWall + maxLocalRollbackRebaseMs) {
      _clockSkewDetected = true;
      _last = HlcTimestamp(
        physicalMs: safeWall,
        logicalCounter: 0,
        deviceId: deviceId,
      );
      return _last;
    }
    if (safeWall > _last.physicalMs) {
      _last = HlcTimestamp(
        physicalMs: safeWall,
        logicalCounter: 0,
        deviceId: deviceId,
      );
    } else {
      final nextCounter = _last.logicalCounter + 1;
      if (nextCounter > maxLogicalCounter) {
        _last = HlcTimestamp(
          physicalMs: _last.physicalMs + 1,
          logicalCounter: 0,
          deviceId: deviceId,
        );
      } else {
        _last = HlcTimestamp(
          physicalMs: _last.physicalMs,
          logicalCounter: nextCounter,
          deviceId: deviceId,
        );
      }
    }
    return _last;
  }

  /// 收到远端操作的 HLC 后推进本地时钟，保持因果顺序并防御极端超前时钟攻击。
  HlcTimestamp receiveRemote(HlcTimestamp remote) {
    final wall = _nowMsProvider();
    final safeWall = wall < 0 ? 0 : wall;
    final exceedsDrift = remote.physicalMs > safeWall + maxFutureDriftMs;
    if (exceedsDrift) {
      _clockSkewDetected = true;
    }
    final cappedRemoteMs = exceedsDrift ? safeWall : remote.physicalMs;

    final maxPhysical = max(safeWall, max(_last.physicalMs, cappedRemoteMs));
    int nextCounter;
    if (maxPhysical == _last.physicalMs && maxPhysical == cappedRemoteMs) {
      nextCounter = max(_last.logicalCounter, remote.logicalCounter) + 1;
    } else if (maxPhysical == _last.physicalMs) {
      nextCounter = _last.logicalCounter + 1;
    } else if (maxPhysical == cappedRemoteMs) {
      nextCounter = remote.logicalCounter + 1;
    } else {
      nextCounter = 0;
    }

    var finalMs = maxPhysical;
    if (nextCounter > maxLogicalCounter) {
      finalMs += 1;
      nextCounter = 0;
    }

    _last = HlcTimestamp(
      physicalMs: finalMs,
      logicalCounter: nextCounter,
      deviceId: deviceId,
    );
    return _last;
  }

  static int _systemNowMs() => DateTime.now().millisecondsSinceEpoch;
}

/// 无冲突并发拖拽排序短 Key 生成器（Base62 字典序 Fractional Indexing）。
///
/// 所有生成键仅使用严格按 ASCII 码点升序排列的 62 个字符
/// `0-9A-Za-z`，任何两键之间均可无限生成严格介于其中的新键，
/// 且支持通过 `jitterSeed` 在双端同时往同一缝隙插图时避免 key 碰撞。
abstract final class FractionalIndex {
  static const String alphabet =
      '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz';

  static final int _base = alphabet.length;
  static final int _midDigit = _base ~/ 2;
  static final Map<int, int> _codeUnitToDigit = <int, int>{
    for (var i = 0; i < alphabet.length; i++) alphabet.codeUnitAt(i): i,
  };

  /// 校验 [key] 是否合法（非空且全部字符在 Base62 升序表内，尾位不为 `'0'` 以便左侧可无限细分）。
  static bool isValidKey(String key) {
    if (key.isEmpty || key.endsWith('0')) return false;
    for (var i = 0; i < key.length; i++) {
      if (!_codeUnitToDigit.containsKey(key.codeUnitAt(i))) {
        return false;
      }
    }
    return true;
  }

  /// 严格 ASCII 码点序比较（与 SQLite `ORDER BY order_key ASC` 完全等价）。
  static int compare(String a, String b) => a.compareTo(b);

  /// 生成一个严格满足 `(before ?? -∞) < result < (after ?? +∞)` 的短排序键。
  ///
  /// - 传入 [jitterSeed]（如 `deviceId` 或 `opId`）时，会在中点之后附加 2 位确定性
  ///   非零后缀，防止双端离线同时往同一位置拖入不同照片时产生相同排序键。
  static String between(
    String? before,
    String? after, {
    String? jitterSeed,
  }) {
    final left = (before == null || before.isEmpty) ? null : before;
    final right = (after == null || after.isEmpty) ? null : after;

    if (left != null && !isValidKey(left)) {
      throw ArgumentError.value(before, 'before', '包含非法 FractionalIndex 字符');
    }
    if (right != null && !isValidKey(right)) {
      throw ArgumentError.value(after, 'after', '包含非法 FractionalIndex 字符');
    }
    if (left != null && right != null && left.compareTo(right) >= 0) {
      throw ArgumentError('FractionalIndex.between 要求 before < after ($left >= $right)');
    }

    final baseKey = _midpoint(left, right);
    if (jitterSeed == null || jitterSeed.isEmpty) {
      return baseKey;
    }

    final jitter = _deterministicNonZeroSuffix(jitterSeed);
    final candidate = '$baseKey$jitter';
    final gtLeft = left == null || left.compareTo(candidate) < 0;
    final ltRight = right == null || candidate.compareTo(right) < 0;
    if (gtLeft && ltRight) {
      return candidate;
    }
    return baseKey;
  }

  /// 在 `(before, after)` 之间一次性均匀生成 [count] 个严格升序短键。
  static List<String> generateNBetween(
    String? before,
    String? after,
    int count, {
    String? jitterSeed,
  }) {
    if (count <= 0) return const <String>[];
    if (count == 1) {
      return <String>[between(before, after, jitterSeed: jitterSeed)];
    }
    final result = List<String>.filled(count, '');
    void fill(int start, int end, String? lo, String? hi) {
      if (start > end) return;
      final mid = (start + end) ~/ 2;
      final seed = jitterSeed == null ? null : '$jitterSeed#$mid';
      final key = between(lo, hi, jitterSeed: seed);
      result[mid] = key;
      fill(start, mid - 1, lo, key);
      fill(mid + 1, end, key, hi);
    }

    fill(0, count - 1, before, after);
    return List<String>.unmodifiable(result);
  }

  static String _midpoint(String? left, String? right) {
    if (left == null && right == null) {
      return alphabet[_midDigit];
    }

    final buffer = StringBuffer();
    var index = 0;
    while (true) {
      final leftDigit = (left != null && index < left.length)
          ? _digitAt(left, index)
          : 0;
      final rightDigit = (right != null && index < right.length)
          ? _digitAt(right, index)
          : _base;

      if (leftDigit == rightDigit) {
        if (right != null && index >= right.length) {
          throw StateError('无法在非法右边界 $right 左侧细分排序键');
        }
        buffer.write(alphabet[leftDigit]);
        index += 1;
        continue;
      }

      if (rightDigit - leftDigit > 1) {
        final mid = (leftDigit + rightDigit) ~/ 2;
        if (mid > 0) {
          final candidate = '${buffer.toString()}${alphabet[mid]}';
          if ((left == null || left.compareTo(candidate) < 0) &&
              (right == null || candidate.compareTo(right) < 0)) {
            return candidate;
          }
        }
      }

      // 两位相邻（例如 'A' 与 'B' 或左边界已贴近右边界）：保留 leftDigit 并向右扩展一位。
      buffer.write(alphabet[leftDigit]);
      index += 1;

      // 进入扩展区间后，right 在后续位不再限制上限（因为当前位已严格小于 right[index-1]），
      // 仅需寻找大于 left 剩余位的下一位。
      if (right != null && leftDigit < rightDigit) {
        while (true) {
          final nextLeft = (left != null && index < left.length)
              ? _digitAt(left, index)
              : 0;
          if (nextLeft < _base - 1) {
            final mid = (nextLeft + _base) ~/ 2;
            final candidate = '${buffer.toString()}${alphabet[mid]}';
            if ((left == null || left.compareTo(candidate) < 0) &&
                candidate.compareTo(right) < 0) {
              return candidate;
            }
          }
          buffer.write(alphabet[_base - 1]);
          index += 1;
        }
      }
    }
  }

  static int _digitAt(String s, int index) => _codeUnitToDigit[s.codeUnitAt(index)]!;

  static String _deterministicNonZeroSuffix(String seed) {
    final digest = SyncCryptoHelper.digestBytes(utf8.encode(seed));
    // 避开 '0' 以保持尾位非零属性，范围 1..61。
    final d1 = 1 + (digest[0] % (_base - 1));
    final d2 = 1 + (digest[1] % (_base - 1));
    return '${alphabet[d1]}${alphabet[d2]}';
  }
}

/// 同步操作类型（支持向前兼容保留未知类型）。
enum SyncOpType {
  spaceMetaUpdate('space_meta_update'),
  spaceUnbind('space_unbind'),
  albumMetaUpdate('album_meta_update'),
  albumSurpriseReveal('album_surprise_reveal'),
  photoUpsert('photo_upsert'),
  photoFieldUpdate('photo_field_update'),
  photoReorder('photo_reorder'),
  photoSoftTrash('photo_soft_trash'),
  photoRestore('photo_restore'),
  photoHideForMe('photo_hide_for_me'),
  dualHeartToggle('dual_heart_toggle'),
  diaryAppend('diary_append'),
  diaryReceiptAck('diary_receipt_ack'),
  diaryHighlightUpdate('diary_highlight_update'),
  pinNoteUpsert('pin_note_upsert'),
  pinNoteDelete('pin_note_delete'),
  coTriageSessionCreate('co_triage_session_create'),
  coTriageVote('co_triage_vote'),
  coTriageClose('co_triage_close'),
  bucketPerspectiveUpsert('bucket_perspective_upsert'),
  capsuleDeliver('capsule_deliver'),
  capsuleOpen('capsule_open'),
  coViewUpdate('co_view_update'),
  coViewRipple('co_view_ripple'),
  deviceAnnounce('device_announce'),
  deviceRevoke('device_revoke'),
  checkpointCompacted('checkpoint_compacted'),
  unknown('unknown');

  const SyncOpType(this.wireName);

  final String wireName;

  static SyncOpType fromWire(String? raw) {
    final cleaned = raw?.trim();
    for (final value in SyncOpType.values) {
      if (value.wireName == cleaned) return value;
    }
    return SyncOpType.unknown;
  }

  /// 兼容别名：从持久化/网络字段值解析 [SyncOpType]。
  static SyncOpType fromStorage(String? raw) => fromWire(raw);
}

/// 兼容类型别名（指向协议同步操作单元 [SyncOp]）。
typedef CoupleSyncOp = SyncOp;

/// 不可变同步操作单元（`protocolVersion = 1`，带未知字段与未知操作类型无损透传）。
@immutable
class SyncOp {
  const SyncOp({
    required this.opId,
    required this.spaceId,
    required this.authorMemberId,
    required this.deviceId,
    required this.hlc,
    required this.type,
    required this.entityId,
    this.protocolVersion = kCoupleSyncProtocolVersion,
    String? rawType,
    this.layer = SpaceIsolationLayer.shared,
    this.payload = const <String, Object?>{},
    this.unknownFields = const <String, Object?>{},
  }) : rawType = rawType ?? '';

  static const Set<String> _knownKeys = <String>{
    'protocolVersion',
    'opId',
    'spaceId',
    'authorMemberId',
    'deviceId',
    'hlc',
    'type',
    'entityId',
    'layer',
    'payload',
  };

  final int protocolVersion;
  final String opId;
  final String spaceId;
  final String authorMemberId;
  final String deviceId;
  final HlcTimestamp hlc;
  final SyncOpType type;
  final String rawType;
  final String entityId;
  final SpaceIsolationLayer layer;
  final Map<String, Object?> payload;

  /// 未来协议版本新增的顶层未知字段，反序列化后原样保留并在重序列化时无损透传。
  final Map<String, Object?> unknownFields;

  String get effectiveWireType =>
      rawType.isNotEmpty ? rawType : type.wireName;

  SyncOp withClampedHlc(HlcClock clock) {
    final clamped = clock.clampRemoteTimestamp(hlc);
    var nextPayload = payload;
    final rawBaseHlc = payload['baseHlc'];
    if (rawBaseHlc != null) {
      try {
        final parsedBase = HlcTimestamp.fromJson(rawBaseHlc);
        final clampedBase = clock.clampRemoteTimestamp(parsedBase);
        if (clampedBase != parsedBase) {
          nextPayload = Map<String, Object?>.of(payload);
          nextPayload['baseHlc'] = clampedBase.toJson();
        }
      } catch (_) {}
    }
    if ((identical(clamped, hlc) || clamped == hlc) &&
        identical(nextPayload, payload)) {
      return this;
    }
    return SyncOp(
      opId: opId,
      spaceId: spaceId,
      authorMemberId: authorMemberId,
      deviceId: deviceId,
      hlc: clamped,
      type: type,
      entityId: entityId,
      protocolVersion: protocolVersion,
      rawType: rawType,
      layer: layer,
      payload: nextPayload,
      unknownFields: unknownFields,
    );
  }

  Map<String, dynamic> toJson() {
    final result = <String, dynamic>{
      ...unknownFields,
      'protocolVersion': protocolVersion,
      'opId': opId,
      'spaceId': spaceId,
      'authorMemberId': authorMemberId,
      'deviceId': deviceId,
      'hlc': hlc.toJson(),
      'type': effectiveWireType,
      'entityId': entityId,
      'layer': layer.storageValue,
      'payload': Map<String, Object?>.from(payload),
    };
    return result;
  }

  factory SyncOp.fromJson(Map<String, dynamic> json) {
    final unknown = <String, Object?>{};
    for (final entry in json.entries) {
      if (!_knownKeys.contains(entry.key) && _isJsonSafeValue(entry.value)) {
        unknown[entry.key] = entry.value;
      }
    }
    final wireType = _protoTrimmedString(json['type']);
    final parsedType = SyncOpType.fromWire(wireType);
    final rawPayload = json['payload'];
    final payload = rawPayload is Map
        ? Map<String, Object?>.unmodifiable(
            <String, Object?>{
              for (final entry in rawPayload.entries)
                entry.key.toString(): entry.value,
            },
          )
        : const <String, Object?>{};

    return SyncOp(
      protocolVersion: _protoFiniteInt(
        json['protocolVersion'],
        fallback: kCoupleSyncProtocolVersion,
      ),
      opId: _protoTrimmedString(json['opId']),
      spaceId: _protoTrimmedString(json['spaceId']),
      authorMemberId: _protoTrimmedString(json['authorMemberId']),
      deviceId: _protoTrimmedString(json['deviceId']),
      hlc: HlcTimestamp.fromJson(json['hlc']),
      type: parsedType,
      rawType: wireType,
      entityId: _protoTrimmedString(json['entityId']),
      layer: SpaceIsolationLayer.fromStorage(
        _protoNullableTrimmedString(json['layer']),
      ),
      payload: payload,
      unknownFields: Map<String, Object?>.unmodifiable(unknown),
    );
  }
}

/// E2EE 加密同步信封（V1）：中继服务器、局域网嗅探或 WebDAV 网盘全程只能看到本密文外壳。
@immutable
class SyncEnvelopeV1 {
  const SyncEnvelopeV1({
    required this.envelopeId,
    required this.spaceId,
    required this.senderMemberId,
    required this.senderDeviceId,
    required this.keyVersion,
    required this.sentAtMs,
    required this.nonceB64,
    required this.ciphertextB64,
    this.protocolVersion = kCoupleSyncProtocolVersion,
    this.cursor,
    this.aadB64 = '',
    this.authTagB64 = '',
    this.opCount = 0,
    this.contentDigest = '',
    this.unknownFields = const <String, Object?>{},
  });

  static const Set<String> _knownKeys = <String>{
    'protocolVersion',
    'envelopeId',
    'spaceId',
    'senderMemberId',
    'senderDeviceId',
    'keyVersion',
    'cursor',
    'sentAtMs',
    'nonceB64',
    'ciphertextB64',
    'aadB64',
    'authTagB64',
    'opCount',
    'contentDigest',
  };

  final int protocolVersion;
  final String envelopeId;
  final String spaceId;
  final String senderMemberId;
  final String senderDeviceId;
  final int keyVersion;
  final String? cursor;
  final int sentAtMs;
  final String nonceB64;
  final String ciphertextB64;
  final String aadB64;
  final String authTagB64;
  final int opCount;
  final String contentDigest;
  final Map<String, Object?> unknownFields;

  int get estimatedWireBytes => utf8.encode(jsonEncode(toJson())).length;

  SyncEnvelopeV1 copyWith({
    String? cursor,
    String? ciphertextB64,
    String? authTagB64,
  }) {
    return SyncEnvelopeV1(
      protocolVersion: protocolVersion,
      envelopeId: envelopeId,
      spaceId: spaceId,
      senderMemberId: senderMemberId,
      senderDeviceId: senderDeviceId,
      keyVersion: keyVersion,
      cursor: cursor ?? this.cursor,
      sentAtMs: sentAtMs,
      nonceB64: nonceB64,
      ciphertextB64: ciphertextB64 ?? this.ciphertextB64,
      aadB64: aadB64,
      authTagB64: authTagB64 ?? this.authTagB64,
      opCount: opCount,
      contentDigest: contentDigest,
      unknownFields: unknownFields,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...unknownFields,
    'protocolVersion': protocolVersion,
    'envelopeId': envelopeId,
    'spaceId': spaceId,
    'senderMemberId': senderMemberId,
    'senderDeviceId': senderDeviceId,
    'keyVersion': keyVersion,
    'cursor': ?cursor,
    'sentAtMs': sentAtMs,
    'nonceB64': nonceB64,
    'ciphertextB64': ciphertextB64,
    'aadB64': aadB64,
    'authTagB64': authTagB64,
    'opCount': opCount,
    'contentDigest': contentDigest,
  };

  static const Set<String> _ignoredNativeKeys = <String>{
    'blob',
    'blobBase64',
  };

  factory SyncEnvelopeV1.fromJson(Map<String, dynamic> json) {
    final unknown = <String, Object?>{};
    for (final entry in json.entries) {
      if (_knownKeys.contains(entry.key) ||
          _ignoredNativeKeys.contains(entry.key)) {
        continue;
      }
      if (_isJsonSafeValue(entry.value)) {
        unknown[entry.key] = entry.value;
      }
    }
    return SyncEnvelopeV1(
      protocolVersion: _protoFiniteInt(
        json['protocolVersion'],
        fallback: kCoupleSyncProtocolVersion,
      ),
      envelopeId: _protoTrimmedString(json['envelopeId']),
      spaceId: _protoTrimmedString(json['spaceId']),
      senderMemberId: _protoTrimmedString(json['senderMemberId']),
      senderDeviceId: _protoTrimmedString(json['senderDeviceId']),
      keyVersion: _protoFiniteInt(json['keyVersion'], fallback: 1),
      cursor: _protoNullableTrimmedString(json['cursor']),
      sentAtMs: _protoFiniteInt(json['sentAtMs']),
      nonceB64: _protoTrimmedString(json['nonceB64']),
      ciphertextB64: _protoTrimmedString(json['ciphertextB64']),
      aadB64: _protoTrimmedString(json['aadB64']),
      authTagB64: _protoTrimmedString(json['authTagB64']),
      opCount: _protoFiniteInt(json['opCount']),
      contentDigest: _protoTrimmedString(json['contentDigest']),
      unknownFields: Map<String, Object?>.unmodifiable(unknown),
    );
  }
}

/// OpLog 检查点压缩快照（将历史海量 Op 折叠为紧凑状态快照，保留防重放窗口）。
@immutable
class SyncCheckpoint {
  const SyncCheckpoint({
    required this.checkpointId,
    required this.spaceId,
    required this.createdAtMs,
    required this.watermarkHlc,
    required this.compactedOpCount,
    required this.recentAppliedOpIds,
    required this.stateSnapshot,
    this.protocolVersion = kCoupleSyncProtocolVersion,
    this.unknownFields = const <String, Object?>{},
  });

  static const Set<String> _knownKeys = <String>{
    'protocolVersion',
    'checkpointId',
    'spaceId',
    'createdAtMs',
    'watermarkHlc',
    'compactedOpCount',
    'recentAppliedOpIds',
    'stateSnapshot',
  };

  final int protocolVersion;
  final String checkpointId;
  final String spaceId;
  final int createdAtMs;
  final HlcTimestamp watermarkHlc;
  final int compactedOpCount;
  final List<String> recentAppliedOpIds;
  final Map<String, Object?> stateSnapshot;
  final Map<String, Object?> unknownFields;

  Map<String, dynamic> toJson() => <String, dynamic>{
    ...unknownFields,
    'protocolVersion': protocolVersion,
    'checkpointId': checkpointId,
    'spaceId': spaceId,
    'createdAtMs': createdAtMs,
    'watermarkHlc': watermarkHlc.toJson(),
    'compactedOpCount': compactedOpCount,
    'recentAppliedOpIds': List<String>.from(recentAppliedOpIds),
    'stateSnapshot': Map<String, Object?>.from(stateSnapshot),
  };

  factory SyncCheckpoint.fromJson(Map<String, dynamic> json) {
    final unknown = <String, Object?>{};
    for (final entry in json.entries) {
      if (!_knownKeys.contains(entry.key) && _isJsonSafeValue(entry.value)) {
        unknown[entry.key] = entry.value;
      }
    }
    final rawRecent = json['recentAppliedOpIds'];
    final recent = <String>[];
    if (rawRecent is List) {
      for (final item in rawRecent) {
        final s = item?.toString().trim() ?? '';
        if (s.isNotEmpty) recent.add(s);
      }
    }
    final rawState = json['stateSnapshot'];
    final snapshot = rawState is Map
        ? Map<String, Object?>.unmodifiable(<String, Object?>{
            for (final entry in rawState.entries)
              entry.key.toString(): entry.value,
          })
        : const <String, Object?>{};

    return SyncCheckpoint(
      protocolVersion: _protoFiniteInt(
        json['protocolVersion'],
        fallback: kCoupleSyncProtocolVersion,
      ),
      checkpointId: _protoTrimmedString(json['checkpointId']),
      spaceId: _protoTrimmedString(json['spaceId']),
      createdAtMs: _protoFiniteInt(json['createdAtMs']),
      watermarkHlc: HlcTimestamp.fromJson(json['watermarkHlc']),
      compactedOpCount: _protoFiniteInt(json['compactedOpCount']),
      recentAppliedOpIds: List<String>.unmodifiable(recent),
      stateSnapshot: snapshot,
      unknownFields: Map<String, Object?>.unmodifiable(unknown),
    );
  }
}

/// V11.2 双人空间 1v1 单偶制排他绑定锁错误码。
enum PairingExclusiveLockCode {
  alreadyPaired('already_paired'),
  pairingPendingLocked('pairing_pending_locked'),
  inviteAlreadyConsumed('invite_already_consumed'),
  inviteExpired('invite_expired'),
  challengeMismatch('challenge_mismatch'),
  spaceUnboundTombstone('space_unbound_tombstone'),
  deviceAuthAlreadyUsed('device_auth_already_used'),
  deviceLimitReached('device_limit_reached'),
  notPendingPairing('not_pending_pairing');

  const PairingExclusiveLockCode(this.storageValue);
  final String storageValue;
}

/// V11.2 双人空间 1v1 单偶制排他绑定锁结构化异常。
///
/// 显式继承 [StateError] 以 100% 兼容既有 `throwsStateError` 测试断言，
/// 同时携带结构化 [code]、[currentSpaceId] 与 [currentPartnerName] 供 UI 温柔拦截弹窗精准提示。
class PairingExclusiveLockException extends StateError {
  PairingExclusiveLockException({
    required this.code,
    required String message,
    this.currentSpaceId = '',
    this.currentPartnerName = '',
  }) : super(message);

  final PairingExclusiveLockCode code;
  final String currentSpaceId;
  final String currentPartnerName;

  @override
  String toString() =>
      'PairingExclusiveLockException(${code.storageValue}): $message';
}

/// 密文信封鉴权或解密失败异常（防篡改、防错密钥解密）。
class SyncEnvelopeAuthException implements Exception {
  const SyncEnvelopeAuthException(this.message);
  final String message;

  @override
  String toString() => 'SyncEnvelopeAuthException: $message';
}

/// 安全纹章验真作用域分级（区分未验真、V1 仅身份公钥绑定与 V2 身份公钥 + 空间主密钥强绑定）。
enum SafetyVerificationScope {
  unverified('unverified'),
  identityOnlyV1('identity_only_v1'),
  identityAndSpaceKeyV2('identity_and_space_key_v2');

  const SafetyVerificationScope(this.storageValue);
  final String storageValue;

  static SafetyVerificationScope fromStorage(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    return switch (cleaned) {
      'identity_only_v1' || 'identity_only' || 'v1' =>
        SafetyVerificationScope.identityOnlyV1,
      'identity_and_space_key_v2' || 'identity_and_space_key' || 'v2' =>
        SafetyVerificationScope.identityAndSpaceKeyV2,
      _ => SafetyVerificationScope.unverified,
    };
  }
}

/// V2 强绑定安全纹章印记（同时承诺双方身份公钥、空间 ID、密钥版本与 32B 空间主密钥）。
@immutable
class BoundSafetyEmblemSeal {
  const BoundSafetyEmblemSeal({
    this.protocolVersion = 2,
    required this.scope,
    required this.emblemIds,
    required this.checkCode,
    required this.commitmentHex,
    this.keyVersion = 1,
  });

  final int protocolVersion;
  final SafetyVerificationScope scope;
  final List<String> emblemIds;
  final String checkCode;
  final String commitmentHex;
  final int keyVersion;

  bool get isSpaceKeyBound =>
      scope == SafetyVerificationScope.identityAndSpaceKeyV2;

  String get formattedCheckCode => checkCode.length == 8
      ? '${checkCode.substring(0, 4)}-${checkCode.substring(4, 8)}'
      : checkCode;

  /// 将 [emblemIds] 映射回 [SyncCryptoHelper.emblemCatalog] 中对应的视觉纹章对象。
  List<SafetySealEmblem> get emblems {
    final out = <SafetySealEmblem>[];
    for (final id in emblemIds) {
      for (final item in SyncCryptoHelper.emblemCatalog) {
        if (item.code == id) {
          out.add(item);
          break;
        }
      }
    }
    return List<SafetySealEmblem>.unmodifiable(out);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'protocolVersion': protocolVersion,
    'scope': scope.storageValue,
    'emblemIds': List<String>.from(emblemIds),
    'checkCode': checkCode,
    'commitmentHex': commitmentHex,
    'keyVersion': keyVersion,
  };

  factory BoundSafetyEmblemSeal.fromJson(Map<String, dynamic> json) {
    final rawIds = json['emblemIds'];
    final ids = <String>[];
    if (rawIds is List) {
      for (final item in rawIds) {
        final cleaned = item?.toString().trim() ?? '';
        if (cleaned.isNotEmpty) ids.add(cleaned);
      }
    }
    return BoundSafetyEmblemSeal(
      protocolVersion: _protoFiniteInt(json['protocolVersion'], fallback: 2),
      scope: SafetyVerificationScope.fromStorage(
        _protoNullableTrimmedString(json['scope']),
      ),
      emblemIds: List<String>.unmodifiable(ids),
      checkCode: _protoTrimmedString(json['checkCode']),
      commitmentHex: _protoTrimmedString(json['commitmentHex']).toLowerCase(),
      keyVersion: _protoFiniteInt(json['keyVersion'], fallback: 1),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is BoundSafetyEmblemSeal &&
            other.protocolVersion == protocolVersion &&
            other.scope == scope &&
            listEquals(other.emblemIds, emblemIds) &&
            other.checkCode == checkCode &&
            other.commitmentHex == commitmentHex &&
            other.keyVersion == keyVersion);
  }

  @override
  int get hashCode => Object.hash(
    protocolVersion,
    scope,
    Object.hashAll(emblemIds),
    checkCode,
    commitmentHex,
    keyVersion,
  );
}

/// 纯 Dart 零依赖认证加密与确定性 256-bit 摘要工具。
///
/// 职责定位：
/// - 为 4 枚安全纹章派生、状态确定性指纹与全内存 `MockDualDeviceTransport` 沙箱
///   提供带完整性鉴权的密文信封封装（篡改任意 1 bit 即抛 [SyncEnvelopeAuthException]）；
/// - Android 真机运行时由 `CoupleSpaceStore` 优先桥接原生通道 `couple_photo_prototype/couple_sync`
///   的 `CoupleCryptoEngine.kt`（RFC 7748 X25519 + HKDF-SHA256 + AES-256-GCM）。
abstract final class SyncCryptoHelper {
  static const List<SafetySealEmblem> emblemCatalog = <SafetySealEmblem>[
    SafetySealEmblem(code: 'moon', label: '弯月', symbol: '☾'),
    SafetySealEmblem(code: 'pine', label: '松枝', symbol: '❖'),
    SafetySealEmblem(code: 'shell', label: '海贝', symbol: '❀'),
    SafetySealEmblem(code: 'spark', label: '星火', symbol: '✦'),
    SafetySealEmblem(code: 'lantern', label: '纸灯', symbol: '◈'),
    SafetySealEmblem(code: 'wave', label: '潮汐', symbol: '≈'),
    SafetySealEmblem(code: 'leaf', label: '银杏', symbol: '❧'),
    SafetySealEmblem(code: 'bell', label: '风铃', symbol: '♪'),
    SafetySealEmblem(code: 'cloud', label: '流云', symbol: '☁'),
    SafetySealEmblem(code: 'compass', label: '罗盘', symbol: '✧'),
    SafetySealEmblem(code: 'feather', label: '白羽', symbol: '➶'),
    SafetySealEmblem(code: 'pearl', label: '晨露', symbol: '◎'),
    SafetySealEmblem(code: 'bridge', label: '石桥', symbol: '⌒'),
    SafetySealEmblem(code: 'lotus', label: '初荷', symbol: '✿'),
    SafetySealEmblem(code: 'prism', label: '折光', symbol: '◇'),
    SafetySealEmblem(code: 'kite', label: '纸鸢', symbol: '◆'),
  ];

  static final Random _secureRandom = Random.secure();

  /// 生成安全随机字节串并编码为 URL-safe Base64。
  static String randomTokenB64([int byteLength = 24]) {
    final bytes = Uint8List(byteLength);
    for (var i = 0; i < byteLength; i++) {
      bytes[i] = _secureRandom.nextInt(256);
    }
    return base64UrlEncode(bytes);
  }

  /// 生成指定长度的安全随机小写十六进制字符串（用于无锁文件名防碰撞 nonce）。
  static String randomHex(int hexLength) {
    if (hexLength <= 0) return '';
    final byteLen = (hexLength + 1) ~/ 2;
    return bytesToHex(_randomBytes(byteLen)).substring(0, hexLength);
  }

  /// 生成 32 字节（256-bit）标准 FIPS 180-4 SHA-256 摘要字节（纯 Dart 零外部依赖）。
  ///
  /// 初始向量 H0..H7 与轮常量 K0..K63 通过 `BigInt` 整数开方/开立方实时数学推导自前 64 个素数，
  /// 逐比特严格符合 NIST FIPS 180-4 规范，与 Android 原生 `MessageDigest("SHA-256")` 完全一致。
  static Uint8List sha256Bytes(List<int> input) {
    final initH = _sha256InitialH;
    final roundK = _sha256RoundK;
    var h0 = initH[0];
    var h1 = initH[1];
    var h2 = initH[2];
    var h3 = initH[3];
    var h4 = initH[4];
    var h5 = initH[5];
    var h6 = initH[6];
    var h7 = initH[7];

    final msgLen = input.length;
    final bitLen = msgLen * 8;
    // 补齐 0x80 + 0x00* + 64-bit 大端位长至 64 字节整数倍。
    final paddedLen = ((msgLen + 9 + 63) ~/ 64) * 64;
    final padded = Uint8List(paddedLen);
    for (var i = 0; i < msgLen; i++) {
      padded[i] = input[i] & 0xFF;
    }
    padded[msgLen] = 0x80;
    final highBits = (bitLen ~/ 0x100000000) & 0xFFFFFFFF;
    final lowBits = bitLen & 0xFFFFFFFF;
    padded[paddedLen - 8] = (highBits >>> 24) & 0xFF;
    padded[paddedLen - 7] = (highBits >>> 16) & 0xFF;
    padded[paddedLen - 6] = (highBits >>> 8) & 0xFF;
    padded[paddedLen - 5] = highBits & 0xFF;
    padded[paddedLen - 4] = (lowBits >>> 24) & 0xFF;
    padded[paddedLen - 3] = (lowBits >>> 16) & 0xFF;
    padded[paddedLen - 2] = (lowBits >>> 8) & 0xFF;
    padded[paddedLen - 1] = lowBits & 0xFF;

    final w = Uint32List(64);
    for (var offset = 0; offset < paddedLen; offset += 64) {
      for (var i = 0; i < 16; i++) {
        final base = offset + i * 4;
        w[i] =
            ((padded[base] << 24) |
                (padded[base + 1] << 16) |
                (padded[base + 2] << 8) |
                padded[base + 3]) &
            0xFFFFFFFF;
      }
      for (var i = 16; i < 64; i++) {
        final s0 =
            _rotr32(w[i - 15], 7) ^ _rotr32(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        final s1 =
            _rotr32(w[i - 2], 17) ^ _rotr32(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
      }

      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      var f = h5;
      var g = h6;
      var h = h7;

      for (var i = 0; i < 64; i++) {
        final s1 = _rotr32(e, 6) ^ _rotr32(e, 11) ^ _rotr32(e, 25);
        final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
        final temp1 = (h + s1 + ch + roundK[i] + w[i]) & 0xFFFFFFFF;
        final s0 = _rotr32(a, 2) ^ _rotr32(a, 13) ^ _rotr32(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final temp2 = (s0 + maj) & 0xFFFFFFFF;

        h = g;
        g = f;
        f = e;
        e = (d + temp1) & 0xFFFFFFFF;
        d = c;
        c = b;
        b = a;
        a = (temp1 + temp2) & 0xFFFFFFFF;
      }

      h0 = (h0 + a) & 0xFFFFFFFF;
      h1 = (h1 + b) & 0xFFFFFFFF;
      h2 = (h2 + c) & 0xFFFFFFFF;
      h3 = (h3 + d) & 0xFFFFFFFF;
      h4 = (h4 + e) & 0xFFFFFFFF;
      h5 = (h5 + f) & 0xFFFFFFFF;
      h6 = (h6 + g) & 0xFFFFFFFF;
      h7 = (h7 + h) & 0xFFFFFFFF;
    }

    final out = Uint8List(32);
    final words = <int>[h0, h1, h2, h3, h4, h5, h6, h7];
    for (var i = 0; i < 8; i++) {
      final word = words[i];
      out[i * 4] = (word >>> 24) & 0xFF;
      out[i * 4 + 1] = (word >>> 16) & 0xFF;
      out[i * 4 + 2] = (word >>> 8) & 0xFF;
      out[i * 4 + 3] = word & 0xFF;
    }
    return out;
  }

  /// 计算标准 FIPS 180-4 SHA-256（64 位小写十六进制），与原生 `CoupleCryptoEngine.sha256Hex` 完全一致。
  static String sha256Hex(String input) =>
      bytesToHex(sha256Bytes(utf8.encode(input)));

  /// 计算任意二进制字节的标准 FIPS 180-4 SHA-256（64 位小写十六进制）。
  static String sha256BytesHex(List<int> input) =>
      bytesToHex(sha256Bytes(input));

  /// 计算局域网 `X-WithYou-Space` 与解绑墓碑统一空间哈希（32 位标准 SHA-256 截断 hex），
  /// 与 Android 原生 `CoupleCryptoEngine.sha256Hex(spaceId).take(32)` 逐比特一致。
  static String lanSpaceIdHash(String spaceId) =>
      sha256Hex(spaceId.trim()).substring(0, 32);

  /// 标准 RFC 2104 HMAC-SHA256（纯 Dart 零外部依赖，基于 FIPS 180-4 `sha256Bytes`）。
  static Uint8List hmacSha256Bytes(List<int> key, List<int> data) {
    const blockSize = 64;
    final k = key.length > blockSize ? sha256Bytes(key) : Uint8List.fromList(key);
    final paddedKey = Uint8List(blockSize);
    paddedKey.setRange(0, k.length, k);

    final oKeyPad = Uint8List(blockSize);
    final iKeyPad = Uint8List(blockSize);
    for (var i = 0; i < blockSize; i++) {
      oKeyPad[i] = paddedKey[i] ^ 0x5c;
      iKeyPad[i] = paddedKey[i] ^ 0x36;
    }

    final innerInput = BytesBuilder(copy: false)
      ..add(iKeyPad)
      ..add(data);
    final innerHash = sha256Bytes(innerInput.takeBytes());

    final outerInput = BytesBuilder(copy: false)
      ..add(oKeyPad)
      ..add(innerHash);
    return sha256Bytes(outerInput.takeBytes());
  }

  /// 标准 RFC 5869 HKDF-SHA256 密钥派生函数（Extract-and-Expand，基于 FIPS 180-4 `sha256Bytes`）。
  static Uint8List hkdfSha256({
    required List<int> ikm,
    required List<int> salt,
    required List<int> info,
    int length = 32,
  }) {
    const hashLen = 32;
    if (length <= 0 || length > 255 * hashLen) {
      throw ArgumentError.value(length, 'length', 'HKDF-SHA256 派生长度须在 1..8160 之间');
    }
    final effectiveSalt = salt.isEmpty ? Uint8List(hashLen) : salt;
    final prk = hmacSha256Bytes(effectiveSalt, ikm);
    final n = (length + hashLen - 1) ~/ hashLen;
    final okm = BytesBuilder(copy: false);
    Uint8List tPrev = Uint8List(0);
    for (var counter = 1; counter <= n; counter++) {
      final expandInput = BytesBuilder(copy: false)
        ..add(tPrev)
        ..add(info)
        ..addByte(counter & 0xFF);
      tPrev = hmacSha256Bytes(prk, expandInput.takeBytes());
      okm.add(tPrev);
    }
    final full = okm.takeBytes();
    return Uint8List.sublistView(full, 0, length);
  }

  /// 常量时间字节序列比对（防止认证标签与摘要侧信道计时攻击）。
  static bool constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= (a[i] ^ b[i]) & 0xFF;
    }
    return diff == 0;
  }

  /// 计算标准 HMAC-SHA256 64 位小写 hex。
  static String hmacSha256Hex(String key, String message) =>
      bytesToHex(hmacSha256Bytes(utf8.encode(key), utf8.encode(message)));

  /// 计算火漆邀请码一次性消费摘要：`sha256(spaceId|challengeCode)`。
  static String computeInviteDigest({
    required String spaceId,
    required String challengeCode,
  }) => sha256Hex('withyou:v11.2:invite|${spaceId.trim()}|${challengeCode.trim()}');

  /// 将空间主密钥字符串（支持 Base64URL / 标准 Base64，带或不带 padding）归一化为原始密钥字节；
  /// 若为非 Base64 测试占位串则回退 UTF-8 字节，确保 Dart 与 Android 原生 Keystore HMAC 100% 字节一致。
  static Uint8List decodeKeyMaterialBytes(String spaceKeyMaterial) {
    final trimmed = spaceKeyMaterial.trim();
    if (trimmed.isEmpty) return Uint8List(0);
    final normalizedB64 = trimmed.replaceAll('-', '+').replaceAll('_', '/');
    try {
      final padded = base64.normalize(normalizedB64);
      final decoded = base64.decode(padded);
      if (decoded.length >= 16 && decoded.length <= 128) {
        return Uint8List.fromList(decoded);
      }
    } catch (_) {
      // 非 Base64 测试串回退 UTF-8
    }
    return Uint8List.fromList(utf8.encode(trimmed));
  }

  /// 计算伴侣双向握手回执 / LAN `pair_ack` 的抗伪造 MAC（与原生 Keystore HMAC 字节级一致）。
  static String computePairingReceiptMac({
    required String spaceKeyMaterial,
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
  }) {
    final keyBytes = decodeKeyMaterialBytes(spaceKeyMaterial);
    if (keyBytes.isEmpty) return '';
    final canonical =
        'withyou:v11.2:pair_ack|${spaceId.trim()}|${challengeCode.trim()}|${partnerMemberId.trim()}|${partnerPublicKeyB64.trim()}';
    return bytesToHex(hmacSha256Bytes(keyBytes, utf8.encode(canonical)));
  }

  /// 常时校验伴侣回执 / LAN `pair_ack` 的 MAC。
  static bool verifyPairingReceiptMac({
    required String spaceKeyMaterial,
    required String spaceId,
    required String challengeCode,
    required String partnerMemberId,
    required String partnerPublicKeyB64,
    required String actualMac,
  }) {
    final cleanMac = actualMac.trim().toLowerCase();
    if (cleanMac.isEmpty || spaceKeyMaterial.trim().isEmpty) return false;
    final expected = computePairingReceiptMac(
      spaceKeyMaterial: spaceKeyMaterial,
      spaceId: spaceId,
      challengeCode: challengeCode,
      partnerMemberId: partnerMemberId,
      partnerPublicKeyB64: partnerPublicKeyB64,
    );
    if (expected.isEmpty) return false;
    return constantTimeEquals(
      utf8.encode(expected),
      utf8.encode(cleanMac),
    );
  }

  /// 计算云端解绑 410 / WS `space_unbound` 的端到端解绑证明（64 位小写 hex）。
  static String computeCloudUnbindProof({
    required String spaceKeyMaterial,
    required String spaceId,
    required String unboundByMemberId,
    required int unboundAtMs,
  }) {
    final keyBytes = decodeKeyMaterialBytes(spaceKeyMaterial);
    if (keyBytes.isEmpty || spaceId.trim().isEmpty) return '';
    final canonical =
        'withyou:v11.2:cloud_unbind|${spaceId.trim()}|${unboundByMemberId.trim()}|$unboundAtMs';
    return bytesToHex(hmacSha256Bytes(keyBytes, utf8.encode(canonical)));
  }

  /// 常时校验云端解绑证明（拒绝空串或伪造证明）。
  static bool verifyCloudUnbindProof({
    required String spaceKeyMaterial,
    required String spaceId,
    required String unboundByMemberId,
    required int unboundAtMs,
    required String actualProof,
  }) {
    final cleanProof = actualProof.trim().toLowerCase();
    if (cleanProof.length != 64 || spaceKeyMaterial.trim().isEmpty) {
      return false;
    }
    final expected = computeCloudUnbindProof(
      spaceKeyMaterial: spaceKeyMaterial,
      spaceId: spaceId,
      unboundByMemberId: unboundByMemberId,
      unboundAtMs: unboundAtMs,
    );
    if (expected.isEmpty) return false;
    return constantTimeEquals(
      utf8.encode(expected),
      utf8.encode(cleanProof),
    );
  }

  static final List<int> _first64Primes = _generatePrimes(64);
  static final Uint32List _sha256InitialH = _deriveSha256InitialH();
  static final Uint32List _sha256RoundK = _deriveSha256RoundK();

  static List<int> _generatePrimes(int count) {
    final primes = <int>[];
    var n = 2;
    while (primes.length < count) {
      var isPrime = true;
      for (final p in primes) {
        if (p * p > n) break;
        if (n % p == 0) {
          isPrime = false;
          break;
        }
      }
      if (isPrime) primes.add(n);
      n += 1;
    }
    return List<int>.unmodifiable(primes);
  }

  static BigInt _integerNthRootFloor(BigInt value, int degree) {
    var lo = BigInt.zero;
    var hi = BigInt.one << ((value.bitLength + degree - 1) ~/ degree + 1);
    while (lo < hi) {
      final mid = (lo + hi + BigInt.one) >> 1;
      if (mid.pow(degree) <= value) {
        lo = mid;
      } else {
        hi = mid - BigInt.one;
      }
    }
    return lo;
  }

  static Uint32List _deriveSha256InitialH() {
    final mask32 = (BigInt.one << 32) - BigInt.one;
    final out = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      final scaled = BigInt.from(_first64Primes[i]) << 64;
      out[i] = (_integerNthRootFloor(scaled, 2) & mask32).toInt();
    }
    return out;
  }

  static Uint32List _deriveSha256RoundK() {
    final mask32 = (BigInt.one << 32) - BigInt.one;
    final out = Uint32List(64);
    for (var i = 0; i < 64; i++) {
      final scaled = BigInt.from(_first64Primes[i]) << 96;
      out[i] = (_integerNthRootFloor(scaled, 3) & mask32).toInt();
    }
    return out;
  }

  static int _rotr32(int value, int shift) {
    final s = shift & 31;
    final v = value & 0xFFFFFFFF;
    if (s == 0) return v;
    return (((v >>> s) | (v << (32 - s))) & 0xFFFFFFFF);
  }

  /// 生成 32 字节（256-bit）标准 FIPS 180-4 SHA-256 摘要字节。
  static Uint8List digestBytes(List<int> input) => sha256Bytes(input);

  /// 计算输入文本的 64 位小写十六进制标准 SHA-256 指纹。
  static String digestHex(String input) => bytesToHex(sha256Bytes(utf8.encode(input)));

  static String bytesToHex(Uint8List bytes) {
    final buffer = StringBuffer();
    for (final b in bytes) {
      buffer.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  static const String _crockfordBase32Alphabet =
      '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static const String _safetyEmblemV2SaltText =
      'withyou-v11-safety-emblem-v2-salt';

  /// 【v1 兼容实现】仅基于 `spaceId` 与两位成员身份公钥（自动排序对称化）确定性派生 4 枚安全纹章。
  ///
  /// 注意：本方法为 `v1` 协议，仅绑定 `spaceId + sorted(publicKeyA, publicKeyB)` 身份公钥，
  /// **不绑定空间主密钥**；新配对与高安全验真请使用 [deriveBoundSafetyEmblemsV2]。
  static List<SafetySealEmblem> deriveSafetyEmblems({
    required String spaceId,
    required String publicKeyA,
    required String publicKeyB,
  }) {
    final sortedKeys = <String>[publicKeyA.trim(), publicKeyB.trim()]..sort();
    final seed = 'withyou:v11:safety-seal|$spaceId|${sortedKeys[0]}|${sortedKeys[1]}';
    final digest = sha256Bytes(utf8.encode(seed));
    final selected = <SafetySealEmblem>[];
    final usedIndices = <int>{};
    var cursor = 0;
    while (selected.length < 4 && cursor < digest.length) {
      final idx = digest[cursor] % emblemCatalog.length;
      if (usedIndices.add(idx)) {
        selected.add(emblemCatalog[idx]);
      }
      cursor += 1;
    }
    var fallback = 0;
    while (selected.length < 4) {
      if (usedIndices.add(fallback)) {
        selected.add(emblemCatalog[fallback]);
      }
      fallback += 1;
    }
    return List<SafetySealEmblem>.unmodifiable(selected);
  }

  /// 将空间主密钥（Base64URL / 标准 Base64，或测试 UTF-8 串）解码并归一化为严格 32 字节 IKM。
  static Uint8List _normalizeSpaceKey32ForV2(String spaceKeyMaterialB64) {
    final trimmed = spaceKeyMaterialB64.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        spaceKeyMaterialB64,
        'spaceKeyMaterialB64',
        'V2 安全纹章派生必须提供非空空间主密钥',
      );
    }
    Uint8List rawBytes;
    final compact = trimmed
        .replaceAll(RegExp(r'\s+'), '')
        .replaceAll('-', '+')
        .replaceAll('_', '/');
    try {
      rawBytes = Uint8List.fromList(base64.decode(base64.normalize(compact)));
    } catch (_) {
      rawBytes = Uint8List.fromList(utf8.encode(trimmed));
    }
    if (rawBytes.length == 32) {
      return rawBytes;
    }
    return sha256Bytes(rawBytes);
  }

  /// 【v2 强绑定实现】基于 32B 空间主密钥 + `spaceId` + `keyVersion` + 排序后双方身份公钥，
  /// 经 RFC 5869 HKDF-SHA256 确定性派生 4 枚无放回安全纹章、8 位 Crockford Base32 校验码与 32 位 commitmentHex。
  ///
  /// 与 Android 原生 Kotlin `CoupleCryptoEngine` 100% 字节级一致：
  /// - `ikm`: Base64URL/Base64 解码后的 32B 空间主密钥（若非 32B 则经 SHA-256 归一化至 32B）；
  /// - `salt`: `utf8("withyou-v11-safety-emblem-v2-salt")`；
  /// - `info`: `utf8("withyou:v11:safety-emblems:v2|$sid|v$ver|${sorted[0]}|${sorted[1]}")`，`L = 32`；
  /// - `commitmentHex`: `okm[0..15]`（16 字节 -> 32 位小写 hex）；
  /// - `emblemIds`: 按 `emblemCatalog`（16 枚原序）无放回抽取 4 枚，索引 `((okm[i*2] << 8) | okm[i*2+1]) % remaining.length`；
  /// - `checkCode`: `okm[8..12]`（40 bits）按 Crockford Base32 编码为 8 字符。
  static BoundSafetyEmblemSeal deriveBoundSafetyEmblemsV2({
    required String spaceId,
    required String publicKeyA,
    required String publicKeyB,
    required String spaceKeyMaterialB64,
    int keyVersion = 1,
  }) {
    if (keyVersion < 1) {
      throw ArgumentError.value(
        keyVersion,
        'keyVersion',
        'V2 安全纹章 keyVersion 必须 >= 1',
      );
    }
    final sid = spaceId.trim();
    final sorted = <String>[publicKeyA.trim(), publicKeyB.trim()]..sort();
    final ikm = _normalizeSpaceKey32ForV2(spaceKeyMaterialB64);
    final salt = utf8.encode(_safetyEmblemV2SaltText);
    final info = utf8.encode(
      'withyou:v11:safety-emblems:v2|$sid|v$keyVersion|${sorted[0]}|${sorted[1]}',
    );
    final okm = hkdfSha256(ikm: ikm, salt: salt, info: info, length: 32);

    final commitmentHex = bytesToHex(Uint8List.sublistView(okm, 0, 16));

    final remaining = emblemCatalog.map((e) => e.code).toList();
    final emblemIds = <String>[];
    for (var i = 0; i < 4; i++) {
      final hi = okm[i * 2] & 0xFF;
      final lo = okm[i * 2 + 1] & 0xFF;
      final idx = ((hi << 8) | lo) % remaining.length;
      emblemIds.add(remaining.removeAt(idx));
    }

    var bitBuffer = 0;
    var bitCount = 0;
    final checkCodeBuf = StringBuffer();
    for (var i = 8; i < 13; i++) {
      bitBuffer = ((bitBuffer << 8) | (okm[i] & 0xFF)) & 0xFFFF;
      bitCount += 8;
      while (bitCount >= 5) {
        bitCount -= 5;
        final charIdx = (bitBuffer >> bitCount) & 0x1F;
        checkCodeBuf.write(_crockfordBase32Alphabet[charIdx]);
        bitBuffer &= (1 << bitCount) - 1;
      }
    }

    return BoundSafetyEmblemSeal(
      protocolVersion: 2,
      scope: SafetyVerificationScope.identityAndSpaceKeyV2,
      emblemIds: List<String>.unmodifiable(emblemIds),
      checkCode: checkCodeBuf.toString(),
      commitmentHex: commitmentHex,
      keyVersion: keyVersion,
    );
  }

  /// 使用 HKDF-SHA256 + 随机 12B Nonce + SHA-256-CTR + Encrypt-then-MAC (HMAC-SHA256)
  /// 将一批 [SyncOp] 封装为认证加密信封 [SyncEnvelopeV1]。
  static SyncEnvelopeV1 sealOps({
    required String envelopeId,
    required String spaceId,
    required String senderMemberId,
    required String senderDeviceId,
    required int keyVersion,
    required String spaceKeyMaterial,
    required List<SyncOp> ops,
    required int sentAtMs,
    String? cursor,
    Uint8List? nonceOverride,
  }) {
    final nonce = nonceOverride ?? _randomBytes(12);
    if (nonce.length != 12) {
      throw ArgumentError.value(nonce.length, 'nonceOverride', '信封 Nonce 必须为 12 字节');
    }
    final plaintext = Uint8List.fromList(
      utf8.encode(
        jsonEncode(ops.map((e) => e.toJson()).toList(growable: false)),
      ),
    );
    final aadBytes = _buildEnvelopeAad(
      protocolVersion: kCoupleSyncProtocolVersion,
      spaceId: spaceId,
      keyVersion: keyVersion,
      senderMemberId: senderMemberId,
      senderDeviceId: senderDeviceId,
      envelopeId: envelopeId,
      sentAtMs: sentAtMs,
    );

    final ikm = utf8.encode(spaceKeyMaterial);
    final salt = _lengthPrefixedFields(<String>[
      'withyou:v11:ops:salt',
      spaceId,
      '$keyVersion',
    ]);
    final encKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:ops:enc:v1'),
      length: 32,
    );
    final macKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:ops:mac:v1'),
      length: 32,
    );

    final ciphertext = _sha256CtrXor(plaintext, encKey, nonce);
    final authTag = _computeEtMMac(
      macKey: macKey,
      nonce: nonce,
      aad: aadBytes,
      ciphertext: ciphertext,
    );
    final contentDigest = sha256BytesHex(ciphertext);

    return SyncEnvelopeV1(
      protocolVersion: kCoupleSyncProtocolVersion,
      envelopeId: envelopeId,
      spaceId: spaceId,
      senderMemberId: senderMemberId,
      senderDeviceId: senderDeviceId,
      keyVersion: keyVersion,
      cursor: cursor,
      sentAtMs: sentAtMs,
      nonceB64: base64UrlEncode(nonce),
      ciphertextB64: base64UrlEncode(ciphertext),
      aadB64: base64UrlEncode(aadBytes),
      authTagB64: base64UrlEncode(authTag),
      opCount: ops.length,
      contentDigest: contentDigest,
    );
  }

  /// 在常驻后台 Isolate 将同步操作列表序列化为 JSON（大批量时免阻塞 UI 主线程）；
  /// 短小定长字段（12-32B nonce / authTag / aad）保留同步 Base64URL 编码以规避跨 Isolate 负收益。
  static Future<String> encodeOpsListAsync(List<SyncOp> ops) {
    return SyncWorkerIsolate.instance.encodeJson(
      ops.map((e) => e.toJson()).toList(growable: false),
      complexityHint: ops.length * 4,
    );
  }

  /// 在常驻后台 Isolate 反序列化同步操作列表 JSON。
  static Future<List<SyncOp>> decodeOpsListAsync(String raw) async {
    final decoded = await SyncWorkerIsolate.instance.decodeJson(raw);
    if (decoded is! List) {
      throw const SyncEnvelopeAuthException('解密载荷非操作列表');
    }
    return decoded
        .whereType<Map>()
        .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
        .toList(growable: false);
  }

  /// 验签并解密 [SyncEnvelopeV1]，还原出原始 [SyncOp] 列表。
  static List<SyncOp> openOps({
    required SyncEnvelopeV1 envelope,
    required String spaceKeyMaterial,
  }) {
    if (envelope.protocolVersion != kCoupleSyncProtocolVersion) {
      throw SyncEnvelopeAuthException(
        '不支持的信封协议版本: ${envelope.protocolVersion}',
      );
    }

    Uint8List nonce;
    Uint8List ciphertext;
    Uint8List aadBytes;
    Uint8List receivedTag;
    try {
      nonce = Uint8List.fromList(
        base64Url.decode(base64Url.normalize(envelope.nonceB64)),
      );
      ciphertext = Uint8List.fromList(
        base64Url.decode(base64Url.normalize(envelope.ciphertextB64)),
      );
      aadBytes = envelope.aadB64.isEmpty
          ? Uint8List(0)
          : Uint8List.fromList(
              base64Url.decode(base64Url.normalize(envelope.aadB64)),
            );
      receivedTag = Uint8List.fromList(
        base64Url.decode(base64Url.normalize(envelope.authTagB64)),
      );
    } catch (e) {
      throw SyncEnvelopeAuthException('信封 Base64 编码损坏: $e');
    }

    if (nonce.length != 12 || receivedTag.length != 32) {
      throw const SyncEnvelopeAuthException('信封 Nonce 或认证标签长度非法');
    }

    if (envelope.contentDigest.isNotEmpty) {
      final actualDigest = sha256BytesHex(ciphertext);
      if (!constantTimeEquals(
        utf8.encode(actualDigest),
        utf8.encode(envelope.contentDigest.trim().toLowerCase()),
      )) {
        throw const SyncEnvelopeAuthException('密文摘要校验失败（数据已被篡改）');
      }
    }

    final expectedAadBytes = _buildEnvelopeAad(
      protocolVersion: envelope.protocolVersion,
      spaceId: envelope.spaceId,
      keyVersion: envelope.keyVersion,
      senderMemberId: envelope.senderMemberId,
      senderDeviceId: envelope.senderDeviceId,
      envelopeId: envelope.envelopeId,
      sentAtMs: envelope.sentAtMs,
    );
    if (envelope.aadB64.isNotEmpty &&
        !constantTimeEquals(aadBytes, expectedAadBytes)) {
      throw const SyncEnvelopeAuthException('信封 AAD 元数据绑定校验失败（外层字段已被篡改）');
    }

    final ikm = utf8.encode(spaceKeyMaterial);
    final salt = _lengthPrefixedFields(<String>[
      'withyou:v11:ops:salt',
      envelope.spaceId,
      '${envelope.keyVersion}',
    ]);
    final encKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:ops:enc:v1'),
      length: 32,
    );
    final macKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:ops:mac:v1'),
      length: 32,
    );
    final expectedTag = _computeEtMMac(
      macKey: macKey,
      nonce: nonce,
      aad: expectedAadBytes,
      ciphertext: ciphertext,
    );

    if (!constantTimeEquals(expectedTag, receivedTag)) {
      throw const SyncEnvelopeAuthException('认证标签验签失败（密钥不匹配或密文被篡改）');
    }

    final plaintext = _sha256CtrXor(ciphertext, encKey, nonce);
    try {
      final decoded = jsonDecode(utf8.decode(plaintext));
      if (decoded is! List) {
        throw const SyncEnvelopeAuthException('解密载荷非操作列表');
      }
      return decoded
          .whereType<Map>()
          .map((m) => SyncOp.fromJson(Map<String, dynamic>.from(m)))
          .toList(growable: false);
    } catch (e) {
      if (e is SyncEnvelopeAuthException) rethrow;
      throw SyncEnvelopeAuthException('解密后 JSON 解析失败: $e');
    }
  }

  /// 使用 HKDF-SHA256 + 随机 12B Nonce + SHA-256-CTR + Encrypt-then-MAC (HMAC-SHA256)
  /// 加密任意二进制密文块（如缩略图 / 原图 / 语音留声），输出 `nonce(12) || ciphertext || mac(32)`。
  static Uint8List sealBlob({
    required Uint8List plaintext,
    required String spaceKeyMaterial,
    required String blobHash,
    int keyVersion = 1,
    Uint8List? nonceOverride,
  }) {
    final nonce = nonceOverride ?? _randomBytes(12);
    if (nonce.length != 12) {
      throw ArgumentError.value(nonce.length, 'nonceOverride', '密文块 Nonce 必须为 12 字节');
    }
    final ikm = utf8.encode(spaceKeyMaterial);
    final salt = _lengthPrefixedFields(<String>[
      'withyou:v11:blob:salt',
      '$keyVersion',
      blobHash,
    ]);
    final encKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:blob:enc:v1'),
      length: 32,
    );
    final macKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:blob:mac:v1'),
      length: 32,
    );
    final aad = _lengthPrefixedFields(<String>[
      'withyou:v11:blob-aad:v1',
      '$keyVersion',
      blobHash,
    ]);
    final cipher = _sha256CtrXor(plaintext, encKey, nonce);
    final mac = _computeEtMMac(
      macKey: macKey,
      nonce: nonce,
      aad: aad,
      ciphertext: cipher,
    );
    final out = Uint8List(12 + cipher.length + 32);
    out.setRange(0, 12, nonce);
    out.setRange(12, 12 + cipher.length, cipher);
    out.setRange(12 + cipher.length, out.length, mac);
    return out;
  }

  /// 常量时间验签并解密二进制密文块（`nonce(12) || ciphertext || mac(32)`）。
  static Uint8List openBlob({
    required Uint8List sealedBytes,
    required String spaceKeyMaterial,
    required String blobHash,
    int keyVersion = 1,
  }) {
    if (sealedBytes.length < 44) {
      throw const SyncEnvelopeAuthException('密文块长度不足');
    }
    final nonce = Uint8List.sublistView(sealedBytes, 0, 12);
    final cipherEnd = sealedBytes.length - 32;
    final cipher = Uint8List.sublistView(sealedBytes, 12, cipherEnd);
    final mac = Uint8List.sublistView(sealedBytes, cipherEnd);

    final ikm = utf8.encode(spaceKeyMaterial);
    final salt = _lengthPrefixedFields(<String>[
      'withyou:v11:blob:salt',
      '$keyVersion',
      blobHash,
    ]);
    final encKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:blob:enc:v1'),
      length: 32,
    );
    final macKey = hkdfSha256(
      ikm: ikm,
      salt: salt,
      info: utf8.encode('withyou:v11:blob:mac:v1'),
      length: 32,
    );
    final aad = _lengthPrefixedFields(<String>[
      'withyou:v11:blob-aad:v1',
      '$keyVersion',
      blobHash,
    ]);
    final expectedMac = _computeEtMMac(
      macKey: macKey,
      nonce: nonce,
      aad: aad,
      ciphertext: cipher,
    );
    if (!constantTimeEquals(expectedMac, mac)) {
      throw const SyncEnvelopeAuthException('密文块完整性校验失败');
    }
    return _sha256CtrXor(cipher, encKey, nonce);
  }

  static Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _secureRandom.nextInt(256);
    }
    return out;
  }

  static Uint8List _buildEnvelopeAad({
    required int protocolVersion,
    required String spaceId,
    required int keyVersion,
    required String senderMemberId,
    required String senderDeviceId,
    required String envelopeId,
    required int sentAtMs,
  }) {
    return _lengthPrefixedFields(<String>[
      'withyou:v11:envelope-aad:v1',
      '$protocolVersion',
      spaceId,
      '$keyVersion',
      senderMemberId,
      senderDeviceId,
      envelopeId,
      '$sentAtMs',
    ]);
  }

  static Uint8List _lengthPrefixedFields(List<String> fields) {
    final builder = BytesBuilder(copy: false);
    for (final field in fields) {
      final bytes = utf8.encode(field);
      builder.add(_uint32Be(bytes.length));
      builder.add(bytes);
    }
    return builder.takeBytes();
  }

  static Uint8List _uint32Be(int value) {
    final out = Uint8List(4);
    out[0] = (value >>> 24) & 0xFF;
    out[1] = (value >>> 16) & 0xFF;
    out[2] = (value >>> 8) & 0xFF;
    out[3] = value & 0xFF;
    return out;
  }

  static Uint8List _uint64Be(int value) {
    final out = Uint8List(8);
    final high = (value ~/ 0x100000000) & 0xFFFFFFFF;
    final low = value & 0xFFFFFFFF;
    out[0] = (high >>> 24) & 0xFF;
    out[1] = (high >>> 16) & 0xFF;
    out[2] = (high >>> 8) & 0xFF;
    out[3] = high & 0xFF;
    out[4] = (low >>> 24) & 0xFF;
    out[5] = (low >>> 16) & 0xFF;
    out[6] = (low >>> 8) & 0xFF;
    out[7] = low & 0xFF;
    return out;
  }

  static Uint8List _sha256CtrXor(
    Uint8List input,
    Uint8List encKey,
    Uint8List nonce,
  ) {
    final output = Uint8List(input.length);
    final ctrDomain = utf8.encode('withyou:v11:sha256-ctr:v1');
    final blockInput = Uint8List(ctrDomain.length + nonce.length + 4);
    blockInput.setRange(0, ctrDomain.length, ctrDomain);
    blockInput.setRange(ctrDomain.length, ctrDomain.length + nonce.length, nonce);
    final ctrPos = ctrDomain.length + nonce.length;

    var blockIndex = 0;
    var offset = 0;
    while (offset < input.length) {
      blockInput[ctrPos] = (blockIndex >>> 24) & 0xFF;
      blockInput[ctrPos + 1] = (blockIndex >>> 16) & 0xFF;
      blockInput[ctrPos + 2] = (blockIndex >>> 8) & 0xFF;
      blockInput[ctrPos + 3] = blockIndex & 0xFF;

      final streamBlock = hmacSha256Bytes(encKey, blockInput);
      final chunk = min(streamBlock.length, input.length - offset);
      for (var i = 0; i < chunk; i++) {
        output[offset + i] = input[offset + i] ^ streamBlock[i];
      }
      offset += chunk;
      blockIndex += 1;
    }
    return output;
  }

  static Uint8List _computeEtMMac({
    required Uint8List macKey,
    required Uint8List nonce,
    required Uint8List aad,
    required Uint8List ciphertext,
  }) {
    final domain = utf8.encode('withyou:v11:etm-hmac-sha256:v1');
    final macInput = BytesBuilder(copy: false)
      ..add(_uint32Be(domain.length))
      ..add(domain)
      ..add(_uint32Be(nonce.length))
      ..add(nonce)
      ..add(_uint64Be(aad.length))
      ..add(aad)
      ..add(_uint64Be(ciphertext.length))
      ..add(ciphertext);
    return hmacSha256Bytes(macKey, macInput.takeBytes());
  }
}

// ==================== 统一可插拔同步传输抽象契约（CoupleSyncTransport） ====================

/// 传输通道连接状态。
enum SyncTransportConnectionState {
  disconnected('disconnected'),
  connecting('connecting'),
  connected('connected'),
  syncing('syncing'),
  unconfigured('unconfigured'),
  error('error');

  const SyncTransportConnectionState(this.storageValue);
  final String storageValue;

  bool get isReadyForTransfer =>
      this == SyncTransportConnectionState.connected ||
      this == SyncTransportConnectionState.syncing;
}

/// 二进制密文块同步层级（对齐 3 档省流策略）。
enum SyncBlobTier {
  thumbnail('thumbnail'),
  original('original'),
  voiceNote('voice_note');

  const SyncBlobTier(this.storageValue);
  final String storageValue;

  /// 与 Android 原生通道及云端接口对齐的短线协议层级标识（`'thumb'` / `'original'` / `'voice'`）。
  String get nativeWireTier => switch (this) {
    SyncBlobTier.thumbnail => 'thumb',
    SyncBlobTier.original => 'original',
    SyncBlobTier.voiceNote => 'voice',
  };

  TrafficCategory get trafficCategory => switch (this) {
    SyncBlobTier.thumbnail => TrafficCategory.thumbnail,
    SyncBlobTier.original => TrafficCategory.originalBlob,
    SyncBlobTier.voiceNote => TrafficCategory.voiceNote,
  };

  static SyncBlobTier fromStorage(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    return switch (cleaned) {
      'thumb' || 'thumbnail' => SyncBlobTier.thumbnail,
      'original' => SyncBlobTier.original,
      'voice' || 'voice_note' => SyncBlobTier.voiceNote,
      _ => SyncBlobTier.thumbnail,
    };
  }
}

/// 统一传输连接配置载体（供 LAN / WebDAV / Cloud / Mock 共用）。
@immutable
class SyncTransportConfig {
  const SyncTransportConfig({
    required this.spaceId,
    required this.memberId,
    required this.deviceId,
    this.deviceName = '我的设备',
    this.endpointUrl,
    this.lanHost,
    this.lanPort,
    this.lanCandidateHosts = const <String>[],
    this.webdavBaseUrl,
    this.webdavUsername,
    this.webdavRootPath = '/withyou_sync',
    this.cloudBaseUrl,
    this.sessionToken,
    this.bandwidthPolicy = SyncBandwidthPolicy.fastSaver,
    this.onWifi = true,
    this.extra = const <String, Object?>{},
  });

  final String spaceId;
  final String memberId;
  final String deviceId;
  final String deviceName;
  final String? endpointUrl;
  final String? lanHost;
  final int? lanPort;
  final List<String> lanCandidateHosts;
  final String? webdavBaseUrl;
  final String? webdavUsername;
  final String webdavRootPath;
  final String? cloudBaseUrl;
  final String? sessionToken;
  final SyncBandwidthPolicy bandwidthPolicy;
  final bool onWifi;
  final Map<String, Object?> extra;

  /// 解析可选的多候选局域网地址列表（兼容 `List`、`Iterable` 或逗号分隔字符串，按顺序去重）。
  static List<String> parseLanCandidateHosts(Object? raw) {
    final result = <String>[];
    void addHost(String value) {
      final clean = value.trim();
      if (clean.isNotEmpty && !result.contains(clean)) {
        result.add(clean);
      }
    }

    if (raw is Iterable) {
      for (final item in raw) {
        if (item is String) {
          addHost(item);
        }
      }
    } else if (raw is String) {
      for (final segment in raw.split(RegExp(r'[\s,;]+'))) {
        addHost(segment);
      }
    }
    return List<String>.unmodifiable(result);
  }

  /// 汇总主地址 `lanHost`、显式 `lanCandidateHosts` 以及 `extra` 中的候选地址（保序去重）。
  List<String> get resolvedLanCandidateHosts {
    final merged = <String>[];
    void addIfMissing(String? raw) {
      final clean = raw?.trim();
      if (clean != null && clean.isNotEmpty && !merged.contains(clean)) {
        merged.add(clean);
      }
    }

    addIfMissing(lanHost);
    for (final host in lanCandidateHosts) {
      addIfMissing(host);
    }
    for (final host in parseLanCandidateHosts(extra['lanCandidateHosts'])) {
      addIfMissing(host);
    }
    for (final host in parseLanCandidateHosts(extra['candidateHosts'])) {
      addIfMissing(host);
    }
    return List<String>.unmodifiable(merged);
  }

  SyncTransportConfig copyWith({
    String? endpointUrl,
    String? lanHost,
    int? lanPort,
    List<String>? lanCandidateHosts,
    String? webdavBaseUrl,
    String? webdavUsername,
    String? webdavRootPath,
    String? cloudBaseUrl,
    String? sessionToken,
    SyncBandwidthPolicy? bandwidthPolicy,
    bool? onWifi,
    Map<String, Object?>? extra,
  }) {
    return SyncTransportConfig(
      spaceId: spaceId,
      memberId: memberId,
      deviceId: deviceId,
      deviceName: deviceName,
      endpointUrl: endpointUrl ?? this.endpointUrl,
      lanHost: lanHost ?? this.lanHost,
      lanPort: lanPort ?? this.lanPort,
      lanCandidateHosts: lanCandidateHosts ?? this.lanCandidateHosts,
      webdavBaseUrl: webdavBaseUrl ?? this.webdavBaseUrl,
      webdavUsername: webdavUsername ?? this.webdavUsername,
      webdavRootPath: webdavRootPath ?? this.webdavRootPath,
      cloudBaseUrl: cloudBaseUrl ?? this.cloudBaseUrl,
      sessionToken: sessionToken ?? this.sessionToken,
      bandwidthPolicy: bandwidthPolicy ?? this.bandwidthPolicy,
      onWifi: onWifi ?? this.onWifi,
      extra: extra ?? this.extra,
    );
  }
}

/// 推送加密信封批结果。
@immutable
class SyncPushResult {
  const SyncPushResult({
    required this.accepted,
    this.acceptedCount = 0,
    this.newCursor,
    this.bytesSent = 0,
    this.bytesReceived = 0,
    this.errorCode,
    this.errorMessage,
  });

  final bool accepted;
  final int acceptedCount;
  final String? newCursor;
  final int bytesSent;
  final int bytesReceived;
  final String? errorCode;
  final String? errorMessage;

  factory SyncPushResult.failure({
    required String errorCode,
    String? errorMessage,
  }) {
    return SyncPushResult(
      accepted: false,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }
}

/// 单条远端拉取源项描述（用于两阶段拉取确认与按组有序游标提交，如 WebDAV 相对路径对象）。
@immutable
class SyncPulledSourceItem {
  const SyncPulledSourceItem({
    required this.sourceId,
    required this.groupKey,
    required this.cursor,
    this.envelopeIds = const <String>[],
    this.selfEchoOnly = false,
    this.decodeCorrupted = false,
  });

  final String sourceId;
  final String groupKey;
  final String cursor;
  final List<String> envelopeIds;
  final bool selfEchoOnly;
  final bool decodeCorrupted;

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is SyncPulledSourceItem &&
            other.sourceId == sourceId &&
            other.groupKey == groupKey &&
            other.cursor == cursor &&
            listEquals(other.envelopeIds, envelopeIds) &&
            other.selfEchoOnly == selfEchoOnly &&
            other.decodeCorrupted == decodeCorrupted);
  }

  @override
  int get hashCode => Object.hash(
    sourceId,
    groupKey,
    cursor,
    Object.hashAll(envelopeIds),
    selfEchoOnly,
    decodeCorrupted,
  );
}

/// 拉取增量加密信封批结果。
@immutable
class SyncPullResult {
  const SyncPullResult({
    required this.envelopes,
    this.nextCursor,
    this.hasMore = false,
    this.bytesSent = 0,
    this.bytesReceived = 0,
    this.errorCode,
    this.errorMessage,
    this.partialFailure = false,
    this.failedSourceCount = 0,
    this.partialErrorCode,
    this.partialErrorMessage,
    this.pulledSources = const <SyncPulledSourceItem>[],
  });

  final List<SyncEnvelopeV1> envelopes;
  final String? nextCursor;
  final bool hasMore;
  final int bytesSent;
  final int bytesReceived;
  final String? errorCode;
  final String? errorMessage;
  final bool partialFailure;
  final int failedSourceCount;
  final String? partialErrorCode;
  final String? partialErrorMessage;
  final List<SyncPulledSourceItem> pulledSources;

  bool get isOk => errorCode == null;

  bool get isComplete => isOk && !partialFailure;

  factory SyncPullResult.empty({String? nextCursor}) {
    return SyncPullResult(
      envelopes: const <SyncEnvelopeV1>[],
      nextCursor: nextCursor,
    );
  }

  factory SyncPullResult.failure({
    required String errorCode,
    String? errorMessage,
    int failedSourceCount = 0,
  }) {
    return SyncPullResult(
      envelopes: const <SyncEnvelopeV1>[],
      errorCode: errorCode,
      errorMessage: errorMessage,
      failedSourceCount: failedSourceCount,
    );
  }
}

/// 密文媒体块上传/下载结果。
@immutable
class SyncBlobTransferResult {
  const SyncBlobTransferResult({
    required this.ok,
    required this.blobHash,
    required this.tier,
    this.bytesTransferred = 0,
    this.localPath,
    this.encryptedBytes,
    this.skippedByPolicy = false,
    this.errorCode,
    this.errorMessage,
  });

  final bool ok;
  final String blobHash;
  final SyncBlobTier tier;
  final int bytesTransferred;
  final String? localPath;
  final Uint8List? encryptedBytes;
  final bool skippedByPolicy;
  final String? errorCode;
  final String? errorMessage;

  factory SyncBlobTransferResult.skipped({
    required String blobHash,
    required SyncBlobTier tier,
  }) {
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      skippedByPolicy: true,
    );
  }

  factory SyncBlobTransferResult.failure({
    required String blobHash,
    required SyncBlobTier tier,
    required String errorCode,
    String? errorMessage,
  }) {
    return SyncBlobTransferResult(
      ok: false,
      blobHash: blobHash,
      tier: tier,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }
}

/// 传输层实时字节审计事件（供 `CoupleSpaceStore` 汇总到设置页流量审计表）。
@immutable
class SyncTransportTrafficEvent {
  const SyncTransportTrafficEvent({
    required this.transportKind,
    required this.direction,
    required this.category,
    required this.bytes,
    required this.timestampMs,
    this.endpointSummary = '',
  });

  final SyncTransportKind transportKind;
  final TrafficDirection direction;
  final TrafficCategory category;
  final int bytes;
  final int timestampMs;
  final String endpointSummary;

  TrafficAuditEntry toAuditEntry() => TrafficAuditEntry(
    timestampMs: timestampMs,
    transportKind: transportKind,
    direction: direction,
    category: category,
    bytes: bytes,
    endpointSummary: endpointSummary,
  );
}

/// 局域网发现或云端在线伴侣设备状态。
@immutable
class SyncPeerPresence {
  const SyncPeerPresence({
    required this.deviceId,
    required this.memberId,
    required this.deviceName,
    this.host,
    this.port,
    this.candidateHosts = const <String>[],
    this.discoveredAtMs = 0,
    this.isOnline = true,
  });

  final String deviceId;
  final String memberId;
  final String deviceName;
  final String? host;
  final int? port;
  final List<String> candidateHosts;
  final int discoveredAtMs;
  final bool isOnline;

  List<String> get resolvedCandidateHosts {
    final merged = <String>[];
    final primary = host?.trim();
    if (primary != null && primary.isNotEmpty) {
      merged.add(primary);
    }
    for (final candidate in candidateHosts) {
      final clean = candidate.trim();
      if (clean.isNotEmpty && !merged.contains(clean)) {
        merged.add(clean);
      }
    }
    return List<String>.unmodifiable(merged);
  }
}

/// 三档可插拔双人同步传输统一抽象接口。
///
/// 由以下具体实现复用同一上层 CRDT / E2EE 引擎：
/// - `LanRealtimeTransport`（¥0 同城局域网 mDNS + WebSocket 毫秒直连）
/// - `WebDavSyncTransport`（¥0 异地无服务器加密 WebDAV）
/// - `CloudSyncTransport`（商业 Cloudflare Workers + Durable Objects + R2 适配器）
/// - `MockDualDeviceTransport`（全内存双机并发加密同步压测沙箱）
///
/// 安全红线：实现方必须仅传输加密密文（[SyncEnvelopeV1] 与密文 Blob），
/// 严禁在未调用 [connect] 或配置为空时擅自发起任何网络请求。
abstract class CoupleSyncTransport {
  SyncTransportKind get kind;
  String get transportId;
  SyncTransportConnectionState get connectionState;
  bool get isConfigured;

  Stream<SyncTransportConnectionState> get connectionStateStream;
  Stream<SyncEnvelopeV1> get inboundEnvelopes;
  Stream<CoViewState> get inboundCoViewSignals;
  Stream<SyncTransportTrafficEvent> get trafficEvents;
  Stream<List<SyncPeerPresence>> get discoveredPeers;

  Future<bool> connect(SyncTransportConfig config);
  Future<void> disconnect();

  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes);

  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  });

  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  });

  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  });

  Future<bool> sendCoViewSignal(CoViewState state);

  Future<bool> checkHealth();

  Future<void> dispose();
}

/// 支持实时/离线解绑墓碑信号（云端 WS 广播、LAN/Cloud `410 SPACE_UNBOUND` 或 WebDAV 墓碑）的下行传输扩展契约。
///
/// - 实现方可通过 `implements CoupleSyncTransport, CoupleSyncUnbindSignaling` 暴露真实流；
/// - 未实现本扩展的旧传输适配器可通过 [CoupleSyncTransportUnbindExt.remoteUnbindSignals]
///   零破坏平滑回退为空流。
abstract class CoupleSyncUnbindSignaling {
  Stream<RemoteUnbindSignal> get remoteUnbindSignals;
}

/// 经传输层 AEAD 验签后的同屏信令包装（透传不可伪造的发送者身份）。
@immutable
class AuthenticatedCoViewSignal {
  const AuthenticatedCoViewSignal({
    required this.state,
    required this.authenticatedSenderMemberId,
    required this.authenticatedSenderDeviceId,
    this.envelopeId = '',
    this.sentAtMs = 0,
  });

  final CoViewState state;
  final String authenticatedSenderMemberId;
  final String authenticatedSenderDeviceId;
  final String envelopeId;
  final int sentAtMs;
}

/// 支持透传 AEAD 认证发送者身份的同屏下行流扩展契约（零破坏兼容旧传输实现）。
abstract class CoupleSyncAuthenticatedCoViewSignaling {
  Stream<AuthenticatedCoViewSignal> get authenticatedInboundCoViewSignals;
}

/// 支持主动上行通知后端（Cloud `POST /v1/spaces/{spaceId}/unbind`、LAN 墓碑或沙箱）
/// 持久化 `410 SPACE_UNBOUND` 墓碑与触发服务端 WS 实时解绑广播的扩展契约。
abstract class CoupleSyncUnbindPublisher {
  Future<bool> notifySpaceUnbound({
    required String spaceId,
    required String initiatorMemberId,
    String initiatorDisplayName = '',
    required int unboundAtMs,
    String reason = '',
    String unbindProof = '',
    Uint8List? encryptedTombstoneBytes,
  });
}

/// 支持主动通知远端服务端吊销指定同成员设备会话与 Token 的可选扩展契约。
abstract class CoupleSyncDeviceRevocationPublisher {
  Future<bool> revokeRemoteDevice({
    required String spaceId,
    required String targetDeviceId,
    String reason = '',
  });
}

/// 支持两阶段拉取确认与按组有序前缀游标推进的可选扩展接口（如 WebDAV 异步对象存储）。
abstract interface class CoupleSyncPullAckTransport {
  String? acknowledgePullBatch({
    String? baseCursor,
    required Set<String> acceptedSourceIds,
    Set<String> quarantinedSourceIds = const <String>{},
    Set<String> failedSourceIds = const <String>{},
  });
}

/// 暴露当前传输适配器所绑定的规范化远端仓库标识（用于多后端/多账号游标桶隔离）。
abstract interface class CoupleSyncRepositoryIdentityProvider {
  String? get activeRepositoryIdentity;
}

/// 跨传输通道/跨后端/跨账号游标桶标识规范化纯静态工具。
abstract final class SyncRepositoryIdentityHelper {
  static const String defaultWebDavRoot = 'withyou_sync';

  /// 规范化端点 URL：仅允许 `https://` 或测试 `http://`，小写 scheme/host、
  /// 剥离默认端口（`:443` / `:80`）并去掉多余尾部 `/`；非法地址返回 `null`。
  static String? normalizeEndpointUrl(String? rawUrl) {
    if (rawUrl == null) return null;
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty || trimmed.length > 1024) return null;
    for (var i = 0; i < trimmed.length; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code <= 0x20 || code == 0x7F || code == 0x5C) return null;
    }

    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') return null;
    if (uri.userInfo.isNotEmpty || uri.hasQuery || uri.hasFragment) return null;
    if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return null;

    final hostLower = uri.host.trim().toLowerCase();
    if (hostLower.isEmpty) return null;

    var cleanPath = uri.path;
    if (cleanPath.contains('..') || cleanPath.contains('\\')) return null;
    while (cleanPath.endsWith('/')) {
      cleanPath = cleanPath.substring(0, cleanPath.length - 1);
    }

    final defaultPort = scheme == 'https' ? 443 : 80;
    final int? effectivePort =
        uri.hasPort && uri.port != defaultPort ? uri.port : null;

    return Uri(
      scheme: scheme,
      host: hostLower,
      port: effectivePort,
      path: cleanPath,
    ).toString();
  }

  /// 生成 Cloud 同步仓库唯一标识：`cloud|url=<normalized>`。
  static String? buildCloudRepoId(String? baseUrl) {
    final normalized = normalizeEndpointUrl(baseUrl);
    if (normalized == null) return null;
    return 'cloud|url=$normalized';
  }

  /// 生成 WebDAV 同步仓库唯一标识：`webdav|url=<normalized>|root=/<sanitizedRoot>[|u=<sha256_12>]`。
  ///
  /// - `rootPath` 清洗首尾斜杠与冗余空段，为空时默认 `'withyou_sync'`；含越界路径段时返回 `null`；
  /// - 仅在传入非空 `username` 时规范化小写并拼接短 SHA-256 前 12 位，无 `username` 时不拼确保冷启一致。
  static String? buildWebDavRepoId(
    String? baseUrl, {
    String? rootPath,
    String? username,
  }) {
    final normalized = normalizeEndpointUrl(baseUrl);
    if (normalized == null) return null;

    final sanitizedRoot = _sanitizeWebDavRootPath(rootPath);
    if (sanitizedRoot == null) return null;

    final cleanUser = username?.trim().toLowerCase() ?? '';
    final userSuffix = cleanUser.isEmpty
        ? ''
        : '|u=${SyncCryptoHelper.sha256Hex(cleanUser).substring(0, 12)}';
    return 'webdav|url=$normalized|root=/$sanitizedRoot$userSuffix';
  }

  static String? _sanitizeWebDavRootPath(String? rawRoot) {
    if (rawRoot == null) return defaultWebDavRoot;
    final trimmed = rawRoot.trim();
    if (trimmed.isEmpty) return defaultWebDavRoot;
    if (trimmed.contains('\\') ||
        trimmed.contains('?') ||
        trimmed.contains('#')) {
      return null;
    }
    for (var i = 0; i < trimmed.length; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code < 0x20 || code == 0x7F) return null;
    }
    final segments = <String>[];
    for (final rawSeg in trimmed.split('/')) {
      final seg = rawSeg.trim();
      if (seg.isEmpty) continue;
      if (seg == '.' || seg == '..' || seg.contains('..')) return null;
      segments.add(seg);
    }
    if (segments.isEmpty) return defaultWebDavRoot;
    return segments.join('/');
  }

  /// 生成局域网对端仓库唯一标识：优先 `lan|peer=<peerDeviceId>`，否则 `lan|addr=<host>:<port>`。
  static String? buildLanRepoId({
    String? peerDeviceId,
    String? host,
    int? port,
  }) {
    final cleanPeer = peerDeviceId?.trim() ?? '';
    if (cleanPeer.isNotEmpty) {
      return 'lan|peer=$cleanPeer';
    }
    final cleanHost = host?.trim().toLowerCase() ?? '';
    if (cleanHost.isNotEmpty && port != null && port > 0 && port <= 65535) {
      return 'lan|addr=$cleanHost:$port';
    }
    return null;
  }

  /// 构造 V2 作用域隔离游标桶键：`v2|space=<spaceId>|kind=<kind>|repo=<repoId>`。
  static String buildCursorBucketKey({
    required String spaceId,
    required SyncTransportKind kind,
    required String repositoryIdentity,
  }) =>
      'v2|space=${spaceId.trim()}|kind=${kind.storageValue}|repo=${repositoryIdentity.trim()}';

  /// 判断游标桶键是否为 V2 作用域隔离键。
  static bool isScopedCursorBucketKey(String key) =>
      key.startsWith('v2|space=');
}

/// 为任意 [CoupleSyncTransport] 提供零破坏兼容的上下行解绑、设备吊销与认证同屏能力扩展。
extension CoupleSyncTransportUnbindExt on CoupleSyncTransport {
  Stream<RemoteUnbindSignal> get remoteUnbindSignals {
    final self = this;
    if (self is CoupleSyncUnbindSignaling) {
      return (self as CoupleSyncUnbindSignaling).remoteUnbindSignals;
    }
    return const Stream<RemoteUnbindSignal>.empty();
  }

  /// 若传输层支持透传经 AEAD 认证的同屏发送者身份，返回对应流，否则返回 `null`。
  Stream<AuthenticatedCoViewSignal>? get authenticatedInboundCoViewSignalsOrNull {
    final self = this;
    if (self is CoupleSyncAuthenticatedCoViewSignaling) {
      return (self as CoupleSyncAuthenticatedCoViewSignaling)
          .authenticatedInboundCoViewSignals;
    }
    return null;
  }

  /// 通知传输后端执行空间解绑（广播 WS `space_unbound` 并持久化 `410 SPACE_UNBOUND` 墓碑）；
  /// 未实现 [CoupleSyncUnbindPublisher] 的传输层平滑返回 `false`。
  Future<bool> notifySpaceUnbound({
    required String spaceId,
    required String initiatorMemberId,
    String initiatorDisplayName = '',
    required int unboundAtMs,
    String reason = '',
    String unbindProof = '',
    Uint8List? encryptedTombstoneBytes,
  }) {
    final self = this;
    if (self is CoupleSyncUnbindPublisher) {
      return (self as CoupleSyncUnbindPublisher).notifySpaceUnbound(
        spaceId: spaceId,
        initiatorMemberId: initiatorMemberId,
        initiatorDisplayName: initiatorDisplayName,
        unboundAtMs: unboundAtMs,
        reason: reason,
        unbindProof: unbindProof,
        encryptedTombstoneBytes: encryptedTombstoneBytes,
      );
    }
    return Future<bool>.value(false);
  }

  /// 通知云端/远端立即吊销目标同成员设备（未实现扩展的传输层平滑返回 `false`）。
  Future<bool> revokeRemoteDevice({
    required String spaceId,
    required String targetDeviceId,
    String reason = '',
  }) {
    final self = this;
    if (self is CoupleSyncDeviceRevocationPublisher) {
      return (self as CoupleSyncDeviceRevocationPublisher).revokeRemoteDevice(
        spaceId: spaceId,
        targetDeviceId: targetDeviceId,
        reason: reason,
      );
    }
    return Future<bool>.value(false);
  }
}

// ==================== 全内存双机/多机并发加密同步沙箱 ====================

/// 全内存双机/多机中继总线（模拟零知识中继节点、乱序投递、重复重投、断网与恢复）。
class MockSyncRelayHub {
  MockSyncRelayHub({int Function()? nowMsProvider})
    : _nowMsProvider = nowMsProvider ?? _defaultNowMs;

  final int Function() _nowMsProvider;
  final Map<String, MockDualDeviceTransport> _transports =
      <String, MockDualDeviceTransport>{};
  final Set<String> _offlineDeviceIds = <String>{};
  final List<_StoredEnvelope> _envelopeLog = <_StoredEnvelope>[];
  final Map<String, Uint8List> _blobPool = <String, Uint8List>{};
  final Map<String, RemoteUnbindSignal> _unboundSpaceTombstones =
      <String, RemoteUnbindSignal>{};

  int _cursorSeq = 0;

  /// 记录所有经过中继的加密信封（供安全红队测试断言零明文泄露）。
  List<SyncEnvelopeV1> get observedEnvelopes => List<SyncEnvelopeV1>.unmodifiable(
    _envelopeLog.map((e) => e.envelope),
  );

  /// 记录中继层看到的所有已上传密文块哈希。
  Set<String> get storedBlobKeys => Set<String>.unmodifiable(_blobPool.keys);

  bool isDeviceOffline(String deviceId) => _offlineDeviceIds.contains(deviceId);

  bool isSpaceUnbound(String spaceId) =>
      _unboundSpaceTombstones.containsKey(spaceId);

  RemoteUnbindSignal? tombstoneForSpace(String spaceId) =>
      _unboundSpaceTombstones[spaceId];

  /// 在沙箱中登记某空间的 `410 SPACE_UNBOUND` 墓碑（模拟服务端/LAN 墓碑落盘）；
  /// 当 [broadcastToOnlinePeers] 为 `true` 时，立即向同空间其他在线设备广播 [RemoteUnbindSignal]。
  void markSpaceUnbound({
    required String spaceId,
    String initiatorMemberId = '',
    String initiatorDisplayName = '',
    String? excludeDeviceId,
    int? unboundAtMs,
    bool broadcastToOnlinePeers = false,
    String reason = '',
    bool verifiedCryptographically = true,
  }) {
    final signal = RemoteUnbindSignal(
      spaceId: spaceId,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName,
      unboundAtMs: unboundAtMs ?? _nowMsProvider(),
      viaOfflineTombstone: !broadcastToOnlinePeers,
      statusCode: RemoteUnbindSignal.httpStatusGone,
      sourceTransport: SyncTransportKind.mock,
      reason: reason,
      verifiedCryptographically: verifiedCryptographically,
    );
    _unboundSpaceTombstones[spaceId] = signal;
    if (broadcastToOnlinePeers) {
      for (final entry in _transports.entries) {
        if (entry.key == excludeDeviceId) continue;
        final peer = entry.value;
        if (!peer._connected || isDeviceOffline(entry.key)) continue;
        if (peer._config?.spaceId != spaceId) continue;
        peer._deliverRemoteUnbindSignal(
          signal.copyWith(viaOfflineTombstone: false),
        );
      }
    }
  }

  /// 向指定在线设备投递一条远端解绑信号（用于精确模拟 WS 广播或 LAN `410 SPACE_UNBOUND`）。
  void emitRemoteUnbindSignalTo(
    String targetDeviceId,
    RemoteUnbindSignal signal,
  ) {
    final target = _transports[targetDeviceId];
    if (target == null || !target._connected || isDeviceOffline(targetDeviceId)) {
      return;
    }
    target._deliverRemoteUnbindSignal(signal);
  }

  /// 设置某台设备进入或退出断网状态。
  void setDeviceOffline(String deviceId, bool offline) {
    if (offline) {
      _offlineDeviceIds.add(deviceId);
      _transports[deviceId]?._notifyHubOfflineChanged(true);
    } else {
      _offlineDeviceIds.remove(deviceId);
      _transports[deviceId]?._notifyHubOfflineChanged(false);
    }
  }

  /// 创建一台挂接到本中继沙箱的虚拟设备传输通道。
  MockDualDeviceTransport attachDevice({
    required String deviceId,
    bool autoBroadcastRealtime = true,
  }) {
    final transport = MockDualDeviceTransport(
      hub: this,
      deviceId: deviceId,
      autoBroadcastRealtime: autoBroadcastRealtime,
      nowMsProvider: _nowMsProvider,
    );
    _transports[deviceId] = transport;
    return transport;
  }

  /// 向目标设备以混沌模式投递中继历史信封（支持随机乱序与重复重投压测）。
  void deliverChaosBatchTo({
    required String targetDeviceId,
    bool shuffleOrder = true,
    bool duplicateDelivery = true,
    int seed = 42,
    String? spaceId,
  }) {
    final target = _transports[targetDeviceId];
    if (target == null ||
        !target._connected ||
        isDeviceOffline(targetDeviceId)) {
      return;
    }
    final batch = <SyncEnvelopeV1>[];
    for (final item in _envelopeLog) {
      if (item.envelope.senderDeviceId == targetDeviceId) continue;
      if (spaceId != null && item.envelope.spaceId != spaceId) continue;
      batch.add(item.envelope);
      if (duplicateDelivery) {
        batch.add(item.envelope);
      }
    }
    if (shuffleOrder && batch.length > 1) {
      batch.shuffle(Random(seed));
    }
    for (final env in batch) {
      target._deliverInboundEnvelope(env);
    }
  }

  String _appendEnvelope(SyncEnvelopeV1 envelope) {
    _cursorSeq += 1;
    final cursor = _cursorSeq.toString().padLeft(12, '0');
    final stamped = envelope.copyWith(cursor: cursor);
    _envelopeLog.add(_StoredEnvelope(seq: _cursorSeq, envelope: stamped));
    return cursor;
  }

  void _broadcastEnvelope(SyncEnvelopeV1 stamped) {
    for (final entry in _transports.entries) {
      final peerId = entry.key;
      final peer = entry.value;
      if (peerId == stamped.senderDeviceId) continue;
      if (!peer._connected || isDeviceOffline(peerId)) continue;
      if (peer._config?.spaceId != stamped.spaceId) continue;
      if (peer.autoBroadcastRealtime) {
        peer._deliverInboundEnvelope(stamped);
      }
    }
  }

  List<_StoredEnvelope> _queryAfter({
    required String spaceId,
    required String excludeDeviceId,
    String? sinceCursor,
    required int limit,
  }) {
    final afterSeq = int.tryParse(sinceCursor ?? '') ?? 0;
    final matched = <_StoredEnvelope>[];
    for (final item in _envelopeLog) {
      if (item.seq <= afterSeq) continue;
      if (item.envelope.spaceId != spaceId) continue;
      if (item.envelope.senderDeviceId == excludeDeviceId) continue;
      matched.add(item);
      if (matched.length >= limit) break;
    }
    return matched;
  }

  void _broadcastCoView(String senderDeviceId, String spaceId, CoViewState state) {
    for (final entry in _transports.entries) {
      final peerId = entry.key;
      final peer = entry.value;
      if (peerId == senderDeviceId) continue;
      if (!peer._connected || isDeviceOffline(peerId)) continue;
      if (peer._config?.spaceId != spaceId) continue;
      peer._deliverInboundCoView(state);
    }
  }

  void _notifyPresenceChanged(String spaceId) {
    final activePeers = <SyncPeerPresence>[];
    final now = _nowMsProvider();
    for (final entry in _transports.entries) {
      final cfg = entry.value._config;
      if (!entry.value._connected ||
          cfg == null ||
          cfg.spaceId != spaceId ||
          isDeviceOffline(entry.key)) {
        continue;
      }
      activePeers.add(
        SyncPeerPresence(
          deviceId: cfg.deviceId,
          memberId: cfg.memberId,
          deviceName: cfg.deviceName,
          discoveredAtMs: now,
          isOnline: true,
        ),
      );
    }
    for (final entry in _transports.entries) {
      final t = entry.value;
      if (t._config?.spaceId == spaceId && !t._disposed) {
        final others = activePeers
            .where((p) => p.deviceId != entry.key)
            .toList(growable: false);
        t._peersController.add(others);
      }
    }
  }

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}

class _StoredEnvelope {
  const _StoredEnvelope({required this.seq, required this.envelope});
  final int seq;
  final SyncEnvelopeV1 envelope;
}

/// 全内存双机并发加密同步传输适配器（实现 [CoupleSyncTransport]、[CoupleSyncUnbindSignaling]、[CoupleSyncUnbindPublisher] 与 [CoupleSyncRepositoryIdentityProvider]）。
class MockDualDeviceTransport
    implements
        CoupleSyncTransport,
        CoupleSyncUnbindSignaling,
        CoupleSyncUnbindPublisher,
        CoupleSyncRepositoryIdentityProvider {
  MockDualDeviceTransport({
    required this.hub,
    required this.deviceId,
    this.autoBroadcastRealtime = true,
    int Function()? nowMsProvider,
  }) : _nowMsProvider = nowMsProvider ?? _defaultNowMs;

  final MockSyncRelayHub hub;
  final String deviceId;
  bool autoBroadcastRealtime;
  final int Function() _nowMsProvider;

  final StreamController<SyncTransportConnectionState> _stateController =
      StreamController<SyncTransportConnectionState>.broadcast();
  final StreamController<SyncEnvelopeV1> _inboundEnvelopeController =
      StreamController<SyncEnvelopeV1>.broadcast();
  final StreamController<CoViewState> _inboundCoViewController =
      StreamController<CoViewState>.broadcast();
  final StreamController<SyncTransportTrafficEvent> _trafficController =
      StreamController<SyncTransportTrafficEvent>.broadcast();
  final StreamController<List<SyncPeerPresence>> _peersController =
      StreamController<List<SyncPeerPresence>>.broadcast();
  final StreamController<RemoteUnbindSignal> _remoteUnbindController =
      StreamController<RemoteUnbindSignal>.broadcast();

  SyncTransportConnectionState _connectionState =
      SyncTransportConnectionState.disconnected;
  SyncTransportConfig? _config;
  bool _connected = false;
  bool _disposed = false;

  /// 记录调用计数，方便单人 0 外联测试严格断言「0 次触网」。
  int connectCallCount = 0;
  int pushCallCount = 0;
  int pullCallCount = 0;
  int coViewCallCount = 0;
  int notifyUnbindCallCount = 0;

  @override
  SyncTransportKind get kind => SyncTransportKind.mock;

  @override
  String get transportId => 'mock:$deviceId';

  @override
  SyncTransportConnectionState get connectionState => _connectionState;

  @override
  bool get isConfigured => _config != null;

  @override
  String? get activeRepositoryIdentity {
    final cfg = _config;
    if (cfg != null) {
      final rawUrl = cfg.endpointUrl ?? cfg.cloudBaseUrl ?? cfg.webdavBaseUrl;
      final normalized = SyncRepositoryIdentityHelper.normalizeEndpointUrl(
        rawUrl,
      );
      if (normalized != null) {
        return 'mock|url=$normalized';
      }
    }
    return 'mock|hub=${identityHashCode(hub)}';
  }

  @override
  Stream<SyncTransportConnectionState> get connectionStateStream =>
      _stateController.stream;

  @override
  Stream<SyncEnvelopeV1> get inboundEnvelopes =>
      _inboundEnvelopeController.stream;

  @override
  Stream<CoViewState> get inboundCoViewSignals =>
      _inboundCoViewController.stream;

  @override
  Stream<SyncTransportTrafficEvent> get trafficEvents =>
      _trafficController.stream;

  @override
  Stream<List<SyncPeerPresence>> get discoveredPeers => _peersController.stream;

  @override
  Stream<RemoteUnbindSignal> get remoteUnbindSignals =>
      _remoteUnbindController.stream;

  void _deliverRemoteUnbindSignal(RemoteUnbindSignal signal) {
    if (_disposed) return;
    _remoteUnbindController.add(signal);
  }

  void _setState(SyncTransportConnectionState next) {
    if (_disposed || _connectionState == next) return;
    _connectionState = next;
    _stateController.add(next);
  }

  void _emitTraffic({
    required TrafficDirection direction,
    required TrafficCategory category,
    required int bytes,
  }) {
    if (_disposed || bytes <= 0) return;
    _trafficController.add(
      SyncTransportTrafficEvent(
        transportKind: kind,
        direction: direction,
        category: category,
        bytes: bytes,
        timestampMs: _nowMsProvider(),
        endpointSummary: 'mock://relay/${_config?.spaceId ?? "local"}',
      ),
    );
  }

  void _notifyHubOfflineChanged(bool offline) {
    if (!_connected || _disposed) return;
    _setState(
      offline
          ? SyncTransportConnectionState.disconnected
          : SyncTransportConnectionState.connected,
    );
    if (_config != null) {
      hub._notifyPresenceChanged(_config!.spaceId);
    }
  }

  void _deliverInboundEnvelope(SyncEnvelopeV1 envelope) {
    if (_disposed || !_connected || hub.isDeviceOffline(deviceId)) return;
    _emitTraffic(
      direction: TrafficDirection.download,
      category: TrafficCategory.opLog,
      bytes: envelope.estimatedWireBytes,
    );
    _inboundEnvelopeController.add(envelope);
  }

  void _deliverInboundCoView(CoViewState state) {
    if (_disposed || !_connected || hub.isDeviceOffline(deviceId)) return;
    final bytes = utf8.encode(jsonEncode(state.toJson())).length;
    _emitTraffic(
      direction: TrafficDirection.download,
      category: TrafficCategory.coViewSignal,
      bytes: bytes,
    );
    _inboundCoViewController.add(state);
  }

  @override
  Future<bool> connect(SyncTransportConfig config) async {
    connectCallCount += 1;
    if (_disposed) return false;
    _config = config;
    _setState(SyncTransportConnectionState.connecting);
    if (hub.isDeviceOffline(deviceId)) {
      _connected = false;
      _setState(SyncTransportConnectionState.disconnected);
      return false;
    }
    final tombstone = hub.tombstoneForSpace(config.spaceId);
    if (tombstone != null) {
      _connected = false;
      _setState(SyncTransportConnectionState.disconnected);
      _deliverRemoteUnbindSignal(
        tombstone.copyWith(viaOfflineTombstone: true),
      );
      return false;
    }
    _connected = true;
    _setState(SyncTransportConnectionState.connected);
    hub._notifyPresenceChanged(config.spaceId);
    return true;
  }

  @override
  Future<void> disconnect() async {
    final spaceId = _config?.spaceId;
    _connected = false;
    _setState(SyncTransportConnectionState.disconnected);
    if (spaceId != null) {
      hub._notifyPresenceChanged(spaceId);
    }
  }

  @override
  Future<SyncPushResult> pushEnvelopes(List<SyncEnvelopeV1> envelopes) async {
    pushCallCount += 1;
    if (_disposed || !_connected || _config == null) {
      return SyncPushResult.failure(
        errorCode: 'not_connected',
        errorMessage: '传输通道尚未连接',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncPushResult.failure(
        errorCode: 'network_offline',
        errorMessage: '设备当前离线，操作已保留在本地待发队列',
      );
    }
    final tombstone = hub.tombstoneForSpace(_config!.spaceId);
    if (tombstone != null) {
      _deliverRemoteUnbindSignal(
        tombstone.copyWith(viaOfflineTombstone: true),
      );
      return SyncPushResult.failure(
        errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
        errorMessage: 'HTTP 410 SPACE_UNBOUND',
      );
    }
    if (envelopes.isEmpty) {
      return const SyncPushResult(accepted: true, acceptedCount: 0);
    }

    var totalBytes = 0;
    String? lastCursor;
    final stampedList = <SyncEnvelopeV1>[];
    for (final env in envelopes) {
      final bytes = env.estimatedWireBytes;
      totalBytes += bytes;
      lastCursor = hub._appendEnvelope(env);
      stampedList.add(env.copyWith(cursor: lastCursor));
    }

    _emitTraffic(
      direction: TrafficDirection.upload,
      category: TrafficCategory.opLog,
      bytes: totalBytes,
    );

    for (final stamped in stampedList) {
      hub._broadcastEnvelope(stamped);
    }

    return SyncPushResult(
      accepted: true,
      acceptedCount: envelopes.length,
      newCursor: lastCursor,
      bytesSent: totalBytes,
      bytesReceived: 32,
    );
  }

  @override
  Future<SyncPullResult> pullEnvelopes({
    String? sinceCursor,
    int limit = 100,
  }) async {
    pullCallCount += 1;
    if (_disposed || !_connected || _config == null) {
      return SyncPullResult.failure(
        errorCode: 'not_connected',
        errorMessage: '传输通道尚未连接',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncPullResult.failure(
        errorCode: 'network_offline',
        errorMessage: '设备当前离线，无法拉取增量',
      );
    }

    final safeLimit = limit <= 0 ? 100 : limit;
    final items = hub._queryAfter(
      spaceId: _config!.spaceId,
      excludeDeviceId: deviceId,
      sinceCursor: sinceCursor,
      limit: safeLimit + 1,
    );
    if (items.isEmpty) {
      final tombstone = hub.tombstoneForSpace(_config!.spaceId);
      if (tombstone != null) {
        _deliverRemoteUnbindSignal(
          tombstone.copyWith(viaOfflineTombstone: true),
        );
        return SyncPullResult.failure(
          errorCode: RemoteUnbindSignal.errorCodeSpaceUnbound,
          errorMessage: 'HTTP 410 SPACE_UNBOUND',
        );
      }
    }
    final hasMore = items.length > safeLimit;
    final slice = hasMore ? items.sublist(0, safeLimit) : items;
    final envelopes = slice.map((e) => e.envelope).toList(growable: false);
    final nextCursor = slice.isNotEmpty
        ? slice.last.envelope.cursor
        : sinceCursor;

    var recvBytes = 0;
    for (final env in envelopes) {
      recvBytes += env.estimatedWireBytes;
    }
    if (recvBytes > 0) {
      _emitTraffic(
        direction: TrafficDirection.download,
        category: TrafficCategory.opLog,
        bytes: recvBytes,
      );
    }

    return SyncPullResult(
      envelopes: envelopes,
      nextCursor: nextCursor,
      hasMore: hasMore,
      bytesSent: 24,
      bytesReceived: recvBytes,
    );
  }

  @override
  Future<SyncBlobTransferResult> uploadBlob({
    required String blobHash,
    required SyncBlobTier tier,
    required Uint8List encryptedBytes,
  }) async {
    if (_disposed || !_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'network_offline',
      );
    }
    final policy = _config!.bandwidthPolicy;
    final onWifi = _config!.onWifi;
    if (tier == SyncBlobTier.thumbnail &&
        !policy.shouldAutoTransferThumbnail(onWifi: onWifi)) {
      return SyncBlobTransferResult.skipped(blobHash: blobHash, tier: tier);
    }
    if (tier == SyncBlobTier.original &&
        !policy.shouldAutoTransferOriginal(onWifi: onWifi)) {
      return SyncBlobTransferResult.skipped(blobHash: blobHash, tier: tier);
    }

    final key = '${_config!.spaceId}/${tier.storageValue}/$blobHash';
    hub._blobPool[key] = Uint8List.fromList(encryptedBytes);
    _emitTraffic(
      direction: TrafficDirection.upload,
      category: tier.trafficCategory,
      bytes: encryptedBytes.length,
    );
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: encryptedBytes.length,
    );
  }

  @override
  Future<SyncBlobTransferResult> downloadBlob({
    required String blobHash,
    required SyncBlobTier tier,
  }) async {
    if (_disposed || !_connected || _config == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_connected',
      );
    }
    if (hub.isDeviceOffline(deviceId)) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'network_offline',
      );
    }

    final key = '${_config!.spaceId}/${tier.storageValue}/$blobHash';
    final data = hub._blobPool[key];
    if (data == null) {
      return SyncBlobTransferResult.failure(
        blobHash: blobHash,
        tier: tier,
        errorCode: 'not_found',
      );
    }
    _emitTraffic(
      direction: TrafficDirection.download,
      category: tier.trafficCategory,
      bytes: data.length,
    );
    return SyncBlobTransferResult(
      ok: true,
      blobHash: blobHash,
      tier: tier,
      bytesTransferred: data.length,
      encryptedBytes: Uint8List.fromList(data),
    );
  }

  @override
  Future<bool> sendCoViewSignal(CoViewState state) async {
    coViewCallCount += 1;
    if (_disposed || !_connected || _config == null) return false;
    if (hub.isDeviceOffline(deviceId)) return false;
    final bytes = utf8.encode(jsonEncode(state.toJson())).length;
    _emitTraffic(
      direction: TrafficDirection.upload,
      category: TrafficCategory.coViewSignal,
      bytes: bytes,
    );
    hub._broadcastCoView(deviceId, _config!.spaceId, state);
    return true;
  }

  @override
  Future<bool> notifySpaceUnbound({
    required String spaceId,
    required String initiatorMemberId,
    String initiatorDisplayName = '',
    required int unboundAtMs,
    String reason = '',
    String unbindProof = '',
    Uint8List? encryptedTombstoneBytes,
  }) async {
    notifyUnbindCallCount += 1;
    if (_disposed || !_connected || _config == null) return false;
    if (hub.isDeviceOffline(deviceId)) return false;
    hub.markSpaceUnbound(
      spaceId: spaceId,
      initiatorMemberId: initiatorMemberId,
      initiatorDisplayName: initiatorDisplayName,
      excludeDeviceId: deviceId,
      unboundAtMs: unboundAtMs,
      broadcastToOnlinePeers: autoBroadcastRealtime,
      reason: reason,
    );
    return true;
  }

  @override
  Future<bool> checkHealth() async {
    return !_disposed && _connected && !hub.isDeviceOffline(deviceId);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _connected = false;
    await _stateController.close();
    await _inboundEnvelopeController.close();
    await _inboundCoViewController.close();
    await _trafficController.close();
    await _peersController.close();
    await _remoteUnbindController.close();
  }

  static int _defaultNowMs() => DateTime.now().millisecondsSinceEpoch;
}
