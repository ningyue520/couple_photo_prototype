import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../models/couple_space_model.dart';
import '../../models/text_highlight_span.dart';
import '../diagnostic_log_service.dart';
import 'couple_sync_protocol.dart';

part 'merge_engine/couple_sync_merge_engine_models_part.dart';
part 'merge_engine/couple_sync_merge_engine_part_01.dart';
part 'merge_engine/couple_sync_merge_engine_part_02.dart';
part 'merge_engine/couple_sync_merge_engine_part_03.dart';
part 'merge_engine/couple_sync_merge_engine_part_04.dart';
part 'merge_engine/couple_sync_merge_engine_part_05.dart';
part 'merge_engine/couple_sync_merge_engine_part_06.dart';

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

  /// 已证实缺失的缩略图/原图媒体哈希墓碑（`canonicalPhotoId -> Set<String>`）。
  final Map<String, Set<String>> _invalidatedThumbBlobHashes =
      <String, Set<String>>{};
  final Map<String, Set<String>> _invalidatedOriginalBlobHashes =
      <String, Set<String>>{};

  /// 经传输确认上传的缩略图/原图媒体哈希世代（`canonicalPhotoId -> epoch`，缺省 0）。
  final Map<String, int> _thumbBlobEpochs = <String, int>{};
  final Map<String, int> _originalBlobEpochs = <String, int>{};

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
  List<Map<String, Object?>> _anniversariesSnapshot =
      const <Map<String, Object?>>[];
  String? _primaryAnniversaryDateSnapshot;

  final List<String> _appliedOpOrder = <String>[];
  final Set<String> _appliedOpIds = <String>{};

  HlcTimestamp? _watermarkHlc;
  int _compactedOpCount = 0;
  int _securityBlockedCount = 0;
  int _stateRevision = 0;
  int _cachedDigestRevision = -1;
  String _cachedDigest = '';

  /// 确定性合并照片媒体哈希引用、确认上传世代（epoch）与失效哈希墓碑集。
  ///
  /// 严格满足交换律与幂等律，且 100% 向后兼容 `epoch == 0` 旧节点：
  /// - 命中墓碑集合的哈希立即判为无效，彻底打破失效小哈希字典序锁死；
  /// - 双有效且 `epoch` 不同时采纳更高 `epoch` 者（经确认上传的 `epoch >= 1` 可安全替换旧盲写 `epoch == 0`）；
  /// - 双有效且 `epoch` 相同时回退字典序最小 `_minNonEmptyString`，与双健康并发上传旧行为 100% 一致。
  static ({String hash, int epoch, Set<String> invalidatedHashes})
  mergePhotoBlobHashReference({
    required String existingHash,
    required int existingEpoch,
    required String incomingHash,
    required int incomingEpoch,
    Set<String> existingInvalidated = const <String>{},
    Iterable<String> incomingInvalidated = const <String>[],
  }) {
    final cleanExistingHash = existingHash.trim();
    final cleanIncomingHash = incomingHash.trim();
    final cleanExistingEpoch = existingEpoch < 0 ? 0 : existingEpoch;
    final cleanIncomingEpoch = incomingEpoch < 0 ? 0 : incomingEpoch;

    final mergedInvalid = <String>{};
    for (final raw in existingInvalidated) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        mergedInvalid.add(trimmed);
      }
    }
    for (final raw in incomingInvalidated) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) {
        mergedInvalid.add(trimmed);
      }
    }

    final maxEpoch = math.max(cleanExistingEpoch, cleanIncomingEpoch);
    final existingValid =
        cleanExistingHash.isNotEmpty &&
        !mergedInvalid.contains(cleanExistingHash);
    final incomingValid =
        cleanIncomingHash.isNotEmpty &&
        !mergedInvalid.contains(cleanIncomingHash);

    if (!existingValid && !incomingValid) {
      return (hash: '', epoch: maxEpoch, invalidatedHashes: mergedInvalid);
    }
    if (!existingValid && incomingValid) {
      return (
        hash: cleanIncomingHash,
        epoch: maxEpoch,
        invalidatedHashes: mergedInvalid,
      );
    }
    if (existingValid && !incomingValid) {
      return (
        hash: cleanExistingHash,
        epoch: maxEpoch,
        invalidatedHashes: mergedInvalid,
      );
    }

    if (cleanIncomingHash == cleanExistingHash) {
      return (
        hash: cleanExistingHash,
        epoch: maxEpoch,
        invalidatedHashes: mergedInvalid,
      );
    }
    if (cleanIncomingEpoch != cleanExistingEpoch) {
      return cleanIncomingEpoch > cleanExistingEpoch
          ? (
              hash: cleanIncomingHash,
              epoch: cleanIncomingEpoch,
              invalidatedHashes: mergedInvalid,
            )
          : (
              hash: cleanExistingHash,
              epoch: cleanExistingEpoch,
              invalidatedHashes: mergedInvalid,
            );
    }
    return (
      hash: _minNonEmptyString(cleanExistingHash, cleanIncomingHash),
      epoch: cleanExistingEpoch,
      invalidatedHashes: mergedInvalid,
    );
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

  static String _shaKeyFor(String albumId, String sha256) =>
      '${albumId.trim()}|${sha256.trim().toLowerCase()}';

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

  static int _parseNonNegativeInt(Object? raw) {
    if (raw is int) return raw < 0 ? 0 : raw;
    if (raw is num) {
      final v = raw.toInt();
      return v < 0 ? 0 : v;
    }
    if (raw is String) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null && parsed > 0) return parsed;
    }
    return 0;
  }

  static Set<String> _parseStringOrStringList(Object? raw) {
    final result = <String>{};
    if (raw is String) {
      final trimmed = raw.trim();
      if (trimmed.isNotEmpty) result.add(trimmed);
    } else if (raw is Iterable) {
      for (final item in raw) {
        if (item is String) {
          final trimmed = item.trim();
          if (trimmed.isNotEmpty) result.add(trimmed);
        }
      }
    }
    return result;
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

  static bool _isSafeText(String value, String fieldPath) =>
      SyncSecurityGuard.validateTextValue(value, fieldPath: fieldPath).isAllowed;

  static bool _isSafeJsonObject(Object? value, String fieldPath) =>
      SyncSecurityGuard._scanObject(
        value,
        fieldPath,
        depth: 0,
        visitedNodes: <int>[0],
      ).isAllowed;

  static bool _isSafeAlbumMeta(SharedAlbumMeta meta) =>
      _isSafeText(meta.albumId, 'album.albumId') &&
      _isSafeText(meta.title, 'album.title') &&
      _isSafeText(meta.curatorMemberId, 'album.curatorMemberId') &&
      _isSafeText(meta.surpriseTeaserTitle, 'album.surpriseTeaserTitle');

  static bool _isSafePhotoRecord(SyncPhotoRecord p) {
    if (!_isSafeText(p.photoId, 'photo.photoId') ||
        !_isSafeText(p.albumId, 'photo.albumId') ||
        !_isSafeText(p.sha256, 'photo.sha256') ||
        !_isSafeText(p.caption, 'photo.caption') ||
        !_isSafeText(p.location, 'photo.location') ||
        !_isSafeText(p.dateLabel, 'photo.dateLabel') ||
        SyncPhotoRecord.normalizeTimeLabel(p.timeLabel) != p.timeLabel ||
        !_isSafeText(p.weatherTag, 'photo.weatherTag') ||
        !_isSafeText(p.orderKey, 'photo.orderKey') ||
        !_isSafeText(p.addedByMemberId, 'photo.addedByMemberId') ||
        !_isSafeText(p.thumbBlobHash, 'photo.thumbBlobHash') ||
        !_isSafeText(p.originalBlobHash, 'photo.originalBlobHash')) {
      return false;
    }
    for (final alias in p.aliasPhotoIds) {
      if (!_isSafeText(alias, 'photo.aliasPhotoId')) return false;
    }
    return true;
  }

  static bool _isSafeDiaryEntry(ExchangeDiaryEntry e) =>
      _isSafeText(e.entryId, 'diary.entryId') &&
      _isSafeText(e.photoId, 'diary.photoId') &&
      _isSafeText(e.authorMemberId, 'diary.authorMemberId') &&
      _isSafeText(e.authorDeviceId, 'diary.authorDeviceId') &&
      _isSafeText(e.text, 'diary.text') &&
      _isSafeText(e.voiceBlobHash, 'diary.voiceBlobHash') &&
      _isSafeText(e.voiceCipherSha256, 'diary.voiceCipherSha256');

  static bool _isSafePinNote(PhotoPinNote n) =>
      _isSafeText(n.noteId, 'pin.noteId') &&
      _isSafeText(n.photoId, 'pin.photoId') &&
      _isSafeText(n.authorMemberId, 'pin.authorMemberId') &&
      _isSafeText(n.text, 'pin.text') &&
      _isSafeText(n.colorTag, 'pin.colorTag');

  static bool _isSafeCapsule(RemoteTimeCapsuleNotice c) =>
      _isSafeText(c.capsuleId, 'capsule.capsuleId') &&
      _isSafeText(c.senderMemberId, 'capsule.senderMemberId') &&
      _isSafeText(c.title, 'capsule.title') &&
      _isSafeText(c.sealedCiphertextB64, 'capsule.sealedCiphertextB64') &&
      _isSafeText(c.openedByMemberId ?? '', 'capsule.openedByMemberId');

  static bool _isSafeCoTriageSession(CoTriageSession s) {
    if (!_isSafeText(s.sessionId, 'triage.sessionId') ||
        !_isSafeText(s.albumId, 'triage.albumId') ||
        !_isSafeText(s.createdByMemberId, 'triage.createdByMemberId')) {
      return false;
    }
    for (final pid in s.photoIds) {
      if (!_isSafeText(pid, 'triage.photoId')) return false;
    }
    return true;
  }

  static bool _isSafeSyncDevice(SyncDevice d) =>
      _isSafeText(d.deviceId, 'device.deviceId') &&
      _isSafeText(d.memberId, 'device.memberId') &&
      _isSafeText(d.deviceName, 'device.deviceName') &&
      _isSafeText(d.publicKeyB64, 'device.publicKeyB64') &&
      _isSafeText(d.appVersion, 'device.appVersion');

  static List<Map<String, Object?>>? _normalizeAnniversariesList(Object? raw) {
    if (raw is! List) return null;
    final list = <Map<String, Object?>>[];
    for (final item in raw) {
      if (item is Map) {
        list.add(_cloneSortedJsonMap(item));
      }
    }
    return List<Map<String, Object?>>.unmodifiable(list);
  }

  static Map<String, Object?> _cloneSortedJsonMap(Map<Object?, Object?> raw) {
    final keys = raw.keys.map((k) => k.toString()).toList()..sort();
    final map = <String, Object?>{};
    for (final k in keys) {
      map[k] = _cloneJsonValue(raw[k]);
    }
    return Map<String, Object?>.unmodifiable(map);
  }

  static Object? _cloneJsonValue(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is Map) {
      return _cloneSortedJsonMap(value);
    }
    if (value is List) {
      return List<Object?>.unmodifiable(value.map(_cloneJsonValue));
    }
    return value.toString();
  }

  static bool _photoRecordEquals(SyncPhotoRecord a, SyncPhotoRecord b) =>
      a.photoId == b.photoId &&
      a.albumId == b.albumId &&
      a.sha256 == b.sha256 &&
      a.caption == b.caption &&
      a.location == b.location &&
      a.dateLabel == b.dateLabel &&
      a.timeLabel == b.timeLabel &&
      a.weatherTag == b.weatherTag &&
      a.orderKey == b.orderKey &&
      a.takenAtMs == b.takenAtMs &&
      a.createdAtMs == b.createdAtMs &&
      a.addedByMemberId == b.addedByMemberId &&
      a.layer == b.layer &&
      a.thumbBlobHash == b.thumbBlobHash &&
      a.originalBlobHash == b.originalBlobHash &&
      a.fileSizeBytes == b.fileSizeBytes &&
      a.isMotionPhoto == b.isMotionPhoto &&
      a.motionBlobHash == b.motionBlobHash &&
      a.motionDurationMs == b.motionDurationMs &&
      a.isTrashed == b.isTrashed &&
      setEquals(a.likedByMemberIds, b.likedByMemberIds) &&
      setEquals(a.hiddenByMemberIds, b.hiddenByMemberIds) &&
      setEquals(a.aliasPhotoIds, b.aliasPhotoIds);

  static bool _bucketRecordEquals(
    BucketDualPerspectiveRecord a,
    BucketDualPerspectiveRecord b,
  ) {
    if (a.bucketItemId != b.bucketItemId ||
        a.completedAtMs != b.completedAtMs ||
        !setEquals(a.completedByMemberIds, b.completedByMemberIds) ||
        !setEquals(a.linkedPhotoIds, b.linkedPhotoIds) ||
        a.notesByMember.length != b.notesByMember.length) {
      return false;
    }
    for (final e in a.notesByMember.entries) {
      final other = b.notesByMember[e.key];
      if (other == null ||
          other.memberId != e.value.memberId ||
          other.note != e.value.note ||
          other.updatedAtMs != e.value.updatedAtMs ||
          other.moodTag != e.value.moodTag) {
        return false;
      }
    }
    return true;
  }

  static bool _coTriageSessionEquals(CoTriageSession a, CoTriageSession b) {
    if (a.sessionId != b.sessionId ||
        a.albumId != b.albumId ||
        a.createdByMemberId != b.createdByMemberId ||
        a.createdAtMs != b.createdAtMs ||
        a.closedAtMs != b.closedAtMs ||
        a.revealOnlyWhenBothVoted != b.revealOnlyWhenBothVoted ||
        !listEquals(a.photoIds, b.photoIds) ||
        a.votes.length != b.votes.length) {
      return false;
    }
    for (final e in a.votes.entries) {
      final otherVotes = b.votes[e.key];
      if (otherVotes == null || !mapEquals(e.value, otherVotes)) {
        return false;
      }
    }
    return true;
  }
}
