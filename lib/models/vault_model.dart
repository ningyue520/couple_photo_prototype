import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'album_model.dart';
import 'couple_space_model.dart';

/// 隐私暗室解锁模式。
enum VaultMode {
  none('none'),
  primary('primary'),
  decoy('decoy');

  const VaultMode(this.wireValue);

  final String wireValue;

  static VaultMode fromWire(Object? raw) {
    if (raw is! String) return VaultMode.none;
    return switch (raw.trim().toLowerCase()) {
      'primary' || 'real' => VaultMode.primary,
      'decoy' => VaultMode.decoy,
      _ => VaultMode.none,
    };
  }
}

/// 暗室双向可恢复迁移方向。
enum VaultTransferDirection {
  toVault('to_vault'),
  fromVault('from_vault');

  const VaultTransferDirection(this.wireValue);

  final String wireValue;

  static VaultTransferDirection? fromWire(Object? raw) {
    if (raw is! String) return null;
    return switch (raw.trim().toLowerCase()) {
      'to_vault' || 'tovault' => VaultTransferDirection.toVault,
      'from_vault' || 'fromvault' => VaultTransferDirection.fromVault,
      _ => null,
    };
  }
}

/// 暗室迁移事务结果状态：明确区分「已完成」「尚在处理中」与「失败」。
enum VaultTransferOutcomeStatus {
  completed('completed'),
  inProgress('in_progress'),
  failed('failed');

  const VaultTransferOutcomeStatus(this.wireValue);

  final String wireValue;
}

/// 暗室迁移执行结果（供 UI 明确区分“迁移完成”与“迁移尚在处理”）。
@immutable
class VaultTransferResult {
  const VaultTransferResult({
    required this.status,
    required this.count,
    required this.opId,
    required this.message,
    this.direction,
    this.pendingPlaintextCleanup = false,
    this.errorCode,
  });

  final VaultTransferOutcomeStatus status;
  final VaultTransferDirection? direction;
  final int count;
  final String opId;
  final String message;
  final bool pendingPlaintextCleanup;
  final String? errorCode;

  bool get isCompleted => status == VaultTransferOutcomeStatus.completed;
  bool get isInProgress => status == VaultTransferOutcomeStatus.inProgress;
  bool get isFailed => status == VaultTransferOutcomeStatus.failed;

  @override
  String toString() =>
      'VaultTransferResult(status: ${status.wireValue}, count: $count, '
      'opId: $opId, pendingPlaintextCleanup: $pendingPlaintextCleanup, '
      'errorCode: $errorCode)';
}

/// 原生公开侧迁移日志条目（仅存不透明 opId、方向、模式、阶段与清理路径，绝不含私密明文内容）。
@immutable
class VaultTransferJournalEntry {
  const VaultTransferJournalEntry({
    required this.opId,
    required this.direction,
    required this.mode,
    required this.phase,
    this.itemIds = const <String>[],
    this.stagingPaths = const <String>[],
    this.cleanupPaths = const <String>[],
    this.createdAtMs = 0,
    this.updatedAtMs = 0,
  });

  final String opId;
  final VaultTransferDirection direction;
  final VaultMode mode;
  final String phase;
  final List<String> itemIds;
  final List<String> stagingPaths;
  final List<String> cleanupPaths;
  final int createdAtMs;
  final int updatedAtMs;

  static VaultTransferJournalEntry? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final opId = _optionalNonEmpty(raw['opId']);
    final direction = VaultTransferDirection.fromWire(raw['direction']);
    if (opId == null || direction == null) return null;
    final phase = _optionalNonEmpty(raw['phase']) ?? 'staging';
    return VaultTransferJournalEntry(
      opId: opId,
      direction: direction,
      mode: VaultMode.fromWire(raw['mode']),
      phase: phase,
      itemIds: _parseStringList(raw['itemIds']),
      stagingPaths: _parseStringList(raw['stagingPaths']),
      cleanupPaths: _parseStringList(raw['cleanupPaths']),
      createdAtMs: _nonNegativeInt(raw['createdAtMs']) ?? 0,
      updatedAtMs: _nonNegativeInt(raw['updatedAtMs']) ?? 0,
    );
  }
}

/// 存储在暗室加密快照 `vault_state_<mode>.enc` 中的可重放迁移事务上下文。
@immutable
class VaultPendingTransfer {
  const VaultPendingTransfer({
    required this.opId,
    required this.direction,
    required this.mode,
    this.sourceAlbumId = '',
    this.targetAlbumId,
    this.removeEmptyAlbum = false,
    this.stagedItems = const <VaultPhotoItem>[],
    this.interactionsSnapshot = const <String, dynamic>{},
    this.sourcePlaintextPaths = const <String>[],
    this.vaultCleanupFileNames = const <String>[],
    this.targetRestoreFiles = const <Map<String, String>>[],
    this.createdAtMs = 0,
  });

  final String opId;
  final VaultTransferDirection direction;
  final VaultMode mode;
  final String sourceAlbumId;
  final String? targetAlbumId;
  final bool removeEmptyAlbum;
  final List<VaultPhotoItem> stagedItems;
  final Map<String, dynamic> interactionsSnapshot;
  final List<String> sourcePlaintextPaths;
  final List<String> vaultCleanupFileNames;
  final List<Map<String, String>> targetRestoreFiles;
  final int createdAtMs;

  VaultPendingTransfer copyWith({
    String? opId,
    VaultTransferDirection? direction,
    VaultMode? mode,
    String? sourceAlbumId,
    String? targetAlbumId,
    bool? removeEmptyAlbum,
    List<VaultPhotoItem>? stagedItems,
    Map<String, dynamic>? interactionsSnapshot,
    List<String>? sourcePlaintextPaths,
    List<String>? vaultCleanupFileNames,
    List<Map<String, String>>? targetRestoreFiles,
    int? createdAtMs,
  }) {
    return VaultPendingTransfer(
      opId: opId ?? this.opId,
      direction: direction ?? this.direction,
      mode: mode ?? this.mode,
      sourceAlbumId: sourceAlbumId ?? this.sourceAlbumId,
      targetAlbumId: targetAlbumId ?? this.targetAlbumId,
      removeEmptyAlbum: removeEmptyAlbum ?? this.removeEmptyAlbum,
      stagedItems: stagedItems != null
          ? List<VaultPhotoItem>.unmodifiable(stagedItems)
          : this.stagedItems,
      interactionsSnapshot: interactionsSnapshot ?? this.interactionsSnapshot,
      sourcePlaintextPaths: sourcePlaintextPaths != null
          ? List<String>.unmodifiable(sourcePlaintextPaths)
          : this.sourcePlaintextPaths,
      vaultCleanupFileNames: vaultCleanupFileNames != null
          ? List<String>.unmodifiable(vaultCleanupFileNames)
          : this.vaultCleanupFileNames,
      targetRestoreFiles: targetRestoreFiles != null
          ? List<Map<String, String>>.unmodifiable(targetRestoreFiles)
          : this.targetRestoreFiles,
      createdAtMs: createdAtMs ?? this.createdAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'opId': opId,
    'direction': direction.wireValue,
    'mode': mode.wireValue,
    if (sourceAlbumId.isNotEmpty) 'sourceAlbumId': sourceAlbumId,
    if (targetAlbumId != null && targetAlbumId!.isNotEmpty)
      'targetAlbumId': targetAlbumId,
    if (removeEmptyAlbum) 'removeEmptyAlbum': true,
    'stagedItems': stagedItems
        .map((item) => item.toJson())
        .toList(growable: false),
    if (interactionsSnapshot.isNotEmpty)
      'interactionsSnapshot': interactionsSnapshot,
    if (sourcePlaintextPaths.isNotEmpty)
      'sourcePlaintextPaths': sourcePlaintextPaths,
    if (vaultCleanupFileNames.isNotEmpty)
      'vaultCleanupFileNames': vaultCleanupFileNames,
    if (targetRestoreFiles.isNotEmpty) 'targetRestoreFiles': targetRestoreFiles,
    'createdAtMs': createdAtMs,
  };

  factory VaultPendingTransfer.fromJson(Map<String, dynamic> json) {
    final rawItems = json['stagedItems'];
    final items = <VaultPhotoItem>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is Map<String, dynamic>) {
          final item = VaultPhotoItem.fromJson(raw);
          if (item.id.isNotEmpty && item.vaultFileName.isNotEmpty) {
            items.add(item);
          }
        } else if (raw is Map) {
          final item = VaultPhotoItem.fromJson(
            raw.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (item.id.isNotEmpty && item.vaultFileName.isNotEmpty) {
            items.add(item);
          }
        }
      }
    }

    final rawInteractions = json['interactionsSnapshot'];
    final interactions = rawInteractions is Map
        ? rawInteractions.map((k, v) => MapEntry(k.toString(), v))
        : const <String, dynamic>{};

    final rawRestoreFiles = json['targetRestoreFiles'];
    final restoreFiles = <Map<String, String>>[];
    if (rawRestoreFiles is List) {
      for (final entry in rawRestoreFiles) {
        if (entry is Map) {
          final map = <String, String>{};
          for (final kv in entry.entries) {
            if (kv.value is String) {
              map[kv.key.toString()] = kv.value as String;
            }
          }
          if (map.isNotEmpty) {
            restoreFiles.add(Map<String, String>.unmodifiable(map));
          }
        }
      }
    }

    return VaultPendingTransfer(
      opId: (json['opId'] as String?)?.trim() ?? '',
      direction:
          VaultTransferDirection.fromWire(json['direction']) ??
          VaultTransferDirection.toVault,
      mode: VaultMode.fromWire(json['mode']),
      sourceAlbumId: (json['sourceAlbumId'] as String?)?.trim() ?? '',
      targetAlbumId: _optionalNonEmpty(json['targetAlbumId']),
      removeEmptyAlbum: json['removeEmptyAlbum'] == true,
      stagedItems: List<VaultPhotoItem>.unmodifiable(items),
      interactionsSnapshot: interactions,
      sourcePlaintextPaths: _parseStringList(json['sourcePlaintextPaths']),
      vaultCleanupFileNames: _parseStringList(json['vaultCleanupFileNames']),
      targetRestoreFiles: List<Map<String, String>>.unmodifiable(restoreFiles),
      createdAtMs: _nonNegativeInt(json['createdAtMs']) ?? 0,
    );
  }
}

/// 原生隐私暗室安全会话与配置状态。
@immutable
class VaultStatus {
  const VaultStatus({
    this.initialized = false,
    this.unlocked = false,
    this.mode = VaultMode.none,
    this.biometricAvailable = false,
    this.biometricEnabled = false,
    this.screenSecureEnabled = false,
    this.lockoutRemainingMs = 0,
    this.failedAttempts = 0,
  });

  static const VaultStatus uninitialized = VaultStatus();

  final bool initialized;
  final bool unlocked;
  final VaultMode mode;
  final bool biometricAvailable;
  final bool biometricEnabled;
  final bool screenSecureEnabled;
  final int lockoutRemainingMs;
  final int failedAttempts;

  bool get isLockedOut => lockoutRemainingMs > 0;
  bool get isPrimaryMode => unlocked && mode == VaultMode.primary;
  bool get isDecoyMode => unlocked && mode == VaultMode.decoy;

  factory VaultStatus.fromMap(Map<Object?, Object?> raw) {
    final rawLockout = raw['lockoutRemainingMs'];
    final rawLockoutSeconds = raw['lockoutRemainingSeconds'];
    final int lockoutMs;
    if (rawLockout is num && rawLockout.isFinite && rawLockout > 0) {
      lockoutMs = rawLockout.toInt();
    } else if (rawLockoutSeconds is num &&
        rawLockoutSeconds.isFinite &&
        rawLockoutSeconds > 0) {
      lockoutMs = (rawLockoutSeconds * 1000).round();
    } else {
      lockoutMs = 0;
    }

    final rawFailed = raw['failedAttempts'];
    final failed = rawFailed is num && rawFailed.isFinite && rawFailed > 0
        ? rawFailed.toInt()
        : 0;

    final mode = VaultMode.fromWire(raw['mode'] ?? raw['unlockedMode']);
    final unlockedRaw = raw['unlocked'];
    final unlocked = unlockedRaw is bool
        ? unlockedRaw && mode != VaultMode.none
        : mode != VaultMode.none;

    return VaultStatus(
      initialized: raw['initialized'] == true || raw['configured'] == true,
      unlocked: unlocked,
      mode: unlocked ? mode : VaultMode.none,
      biometricAvailable: raw['biometricAvailable'] == true,
      biometricEnabled: raw['biometricEnabled'] == true,
      screenSecureEnabled:
          raw['screenSecureEnabled'] == true ||
          raw['secureWindowEnabled'] == true,
      lockoutRemainingMs: lockoutMs,
      failedAttempts: failed,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
    'initialized': initialized,
    'unlocked': unlocked,
    'mode': mode.wireValue,
    'biometricAvailable': biometricAvailable,
    'biometricEnabled': biometricEnabled,
    'screenSecureEnabled': screenSecureEnabled,
    'lockoutRemainingMs': lockoutRemainingMs,
    'failedAttempts': failedAttempts,
  };

  VaultStatus copyWith({
    bool? initialized,
    bool? unlocked,
    VaultMode? mode,
    bool? biometricAvailable,
    bool? biometricEnabled,
    bool? screenSecureEnabled,
    int? lockoutRemainingMs,
    int? failedAttempts,
  }) {
    return VaultStatus(
      initialized: initialized ?? this.initialized,
      unlocked: unlocked ?? this.unlocked,
      mode: mode ?? this.mode,
      biometricAvailable: biometricAvailable ?? this.biometricAvailable,
      biometricEnabled: biometricEnabled ?? this.biometricEnabled,
      screenSecureEnabled: screenSecureEnabled ?? this.screenSecureEnabled,
      lockoutRemainingMs: lockoutRemainingMs ?? this.lockoutRemainingMs,
      failedAttempts: failedAttempts ?? this.failedAttempts,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VaultStatus &&
        other.initialized == initialized &&
        other.unlocked == unlocked &&
        other.mode == mode &&
        other.biometricAvailable == biometricAvailable &&
        other.biometricEnabled == biometricEnabled &&
        other.screenSecureEnabled == screenSecureEnabled &&
        other.lockoutRemainingMs == lockoutRemainingMs &&
        other.failedAttempts == failedAttempts;
  }

  @override
  int get hashCode => Object.hash(
    initialized,
    unlocked,
    mode,
    biometricAvailable,
    biometricEnabled,
    screenSecureEnabled,
    lockoutRemainingMs,
    failedAttempts,
  );

  @override
  String toString() =>
      'VaultStatus(initialized: $initialized, unlocked: $unlocked, '
      'mode: ${mode.wireValue}, biometricAvailable: $biometricAvailable, '
      'biometricEnabled: $biometricEnabled, '
      'screenSecureEnabled: $screenSecureEnabled, '
      'lockoutRemainingMs: $lockoutRemainingMs, '
      'failedAttempts: $failedAttempts)';
}

/// 暗室加密存储中的单条私密照片记录（序列化保存在 `vault_state_<mode>.enc`）。
@immutable
class VaultPhotoItem {
  const VaultPhotoItem({
    required this.id,
    required this.vaultFileName,
    this.vaultMotionFileName,
    this.vaultBgmFileName,
    this.vaultBgmTitle,
    required this.originalAlbumId,
    required this.originalAlbumTitle,
    this.caption = '',
    this.location = '',
    this.takenDate = '',
    this.isHearted = false,
    this.whispers = const <WhisperNote>[],
    this.archivedExchangeDiary = const <ExchangeDiaryEntry>[],
    this.width = 0,
    this.height = 0,
    this.isLivePhoto = false,
    this.isAnimatedImage = false,
    this.sha256,
    this.dHash,
    required this.addedAt,
    this.fileSizeBytes = 0,
    this.extraHearts = 0,
    this.initialHearts = 1,
    this.presetWhispers = const <WhisperNote>[],
    this.timeLabel = '12:00',
    this.aspectHint,
    this.weatherTag = '日常记录',
    this.exifTag = '35mm · Film',
    this.exifSummary,
    this.takenAtMs,
    this.takenTimeSource,
    this.createdAtMs,
    this.mediaType,
    this.motionDurationMs,
    this.hasMotionAudio,
    this.motionWidth,
    this.motionHeight,
    this.motionRotation,
    this.sourceExtension,
    this.motionExtension,
    this.bgmExtension,
  });

  final String id;
  final String vaultFileName;
  final String? vaultMotionFileName;
  final String? vaultBgmFileName;
  final String? vaultBgmTitle;
  final String originalAlbumId;
  final String originalAlbumTitle;
  final String caption;
  final String location;
  final String takenDate;
  final bool isHearted;
  final List<WhisperNote> whispers;
  final List<ExchangeDiaryEntry> archivedExchangeDiary;
  final int width;
  final int height;
  final bool isLivePhoto;
  final bool isAnimatedImage;
  final String? sha256;
  final String? dHash;
  final int addedAt;
  final int fileSizeBytes;

  // 用于还原公开 PhotoItem 时的无损元数据（均为可选字段）。
  final int extraHearts;
  final int initialHearts;
  final List<WhisperNote> presetWhispers;
  final String timeLabel;
  final String? aspectHint;
  final String weatherTag;
  final String exifTag;
  final String? exifSummary;
  final int? takenAtMs;
  final String? takenTimeSource;
  final int? createdAtMs;
  final String? mediaType;
  final int? motionDurationMs;
  final bool? hasMotionAudio;
  final int? motionWidth;
  final int? motionHeight;
  final int? motionRotation;
  final String? sourceExtension;
  final String? motionExtension;
  final String? bgmExtension;

  bool get hasMotionVideo =>
      vaultMotionFileName != null && vaultMotionFileName!.trim().isNotEmpty;

  bool get hasBgm =>
      vaultBgmFileName != null && vaultBgmFileName!.trim().isNotEmpty;

  String get resolvedAspectHint {
    final explicit = aspectHint?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    if (width > 0 && height > 0) {
      if (width > height) return 'landscape';
      if (width == height) return 'square';
    }
    return 'portrait';
  }

  VaultPhotoItem copyWith({
    String? id,
    String? vaultFileName,
    String? vaultMotionFileName,
    bool clearVaultMotionFileName = false,
    String? vaultBgmFileName,
    bool clearVaultBgmFileName = false,
    String? vaultBgmTitle,
    bool clearVaultBgmTitle = false,
    String? originalAlbumId,
    String? originalAlbumTitle,
    String? caption,
    String? location,
    String? takenDate,
    bool? isHearted,
    List<WhisperNote>? whispers,
    int? width,
    int? height,
    bool? isLivePhoto,
    bool? isAnimatedImage,
    String? sha256,
    String? dHash,
    int? addedAt,
    int? fileSizeBytes,
    int? extraHearts,
    int? initialHearts,
    List<WhisperNote>? presetWhispers,
    String? timeLabel,
    String? aspectHint,
    String? weatherTag,
    String? exifTag,
    String? exifSummary,
    int? takenAtMs,
    String? takenTimeSource,
    int? createdAtMs,
    String? mediaType,
    int? motionDurationMs,
    bool? hasMotionAudio,
    int? motionWidth,
    int? motionHeight,
    int? motionRotation,
    String? sourceExtension,
    String? motionExtension,
    String? bgmExtension,
  }) {
    return VaultPhotoItem(
      id: id ?? this.id,
      vaultFileName: vaultFileName ?? this.vaultFileName,
      vaultMotionFileName: clearVaultMotionFileName
          ? null
          : (vaultMotionFileName ?? this.vaultMotionFileName),
      vaultBgmFileName: clearVaultBgmFileName
          ? null
          : (vaultBgmFileName ?? this.vaultBgmFileName),
      vaultBgmTitle: clearVaultBgmTitle
          ? null
          : (vaultBgmTitle ?? this.vaultBgmTitle),
      originalAlbumId: originalAlbumId ?? this.originalAlbumId,
      originalAlbumTitle: originalAlbumTitle ?? this.originalAlbumTitle,
      caption: caption ?? this.caption,
      location: location ?? this.location,
      takenDate: takenDate ?? this.takenDate,
      isHearted: isHearted ?? this.isHearted,
      whispers: whispers != null
          ? List<WhisperNote>.unmodifiable(whispers)
          : this.whispers,
      archivedExchangeDiary: archivedExchangeDiary,
      width: width ?? this.width,
      height: height ?? this.height,
      isLivePhoto: isLivePhoto ?? this.isLivePhoto,
      isAnimatedImage: isAnimatedImage ?? this.isAnimatedImage,
      sha256: sha256 ?? this.sha256,
      dHash: dHash ?? this.dHash,
      addedAt: addedAt ?? this.addedAt,
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
      extraHearts: extraHearts ?? this.extraHearts,
      initialHearts: initialHearts ?? this.initialHearts,
      presetWhispers: presetWhispers != null
          ? List<WhisperNote>.unmodifiable(presetWhispers)
          : this.presetWhispers,
      timeLabel: timeLabel ?? this.timeLabel,
      aspectHint: aspectHint ?? this.aspectHint,
      weatherTag: weatherTag ?? this.weatherTag,
      exifTag: exifTag ?? this.exifTag,
      exifSummary: exifSummary ?? this.exifSummary,
      takenAtMs: takenAtMs ?? this.takenAtMs,
      takenTimeSource: takenTimeSource ?? this.takenTimeSource,
      createdAtMs: createdAtMs ?? this.createdAtMs,
      mediaType: mediaType ?? this.mediaType,
      motionDurationMs: motionDurationMs ?? this.motionDurationMs,
      hasMotionAudio: hasMotionAudio ?? this.hasMotionAudio,
      motionWidth: motionWidth ?? this.motionWidth,
      motionHeight: motionHeight ?? this.motionHeight,
      motionRotation: motionRotation ?? this.motionRotation,
      sourceExtension: sourceExtension ?? this.sourceExtension,
      motionExtension: motionExtension ?? this.motionExtension,
      bgmExtension: bgmExtension ?? this.bgmExtension,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'vaultFileName': vaultFileName,
    if (vaultMotionFileName != null) 'vaultMotionFileName': vaultMotionFileName,
    if (vaultBgmFileName != null) 'vaultBgmFileName': vaultBgmFileName,
    if (vaultBgmTitle != null) 'vaultBgmTitle': vaultBgmTitle,
    'originalAlbumId': originalAlbumId,
    'originalAlbumTitle': originalAlbumTitle,
    'caption': caption,
    'location': location,
    'takenDate': takenDate,
    'isHearted': isHearted,
    'whispers': whispers.map((w) => w.toJson()).toList(growable: false),
    if (archivedExchangeDiary.isNotEmpty)
      'archivedExchangeDiary': archivedExchangeDiary.map((entry) => entry.toJson()).toList(growable: false),
    'width': width,
    'height': height,
    'isLivePhoto': isLivePhoto,
    'isAnimatedImage': isAnimatedImage,
    if (sha256 != null) 'sha256': sha256,
    if (dHash != null) 'dHash': dHash,
    'addedAt': addedAt,
    'fileSizeBytes': fileSizeBytes,
    if (extraHearts != 0) 'extraHearts': extraHearts,
    if (initialHearts != 1) 'initialHearts': initialHearts,
    if (presetWhispers.isNotEmpty)
      'presetWhispers': presetWhispers
          .map((w) => w.toJson())
          .toList(growable: false),
    if (timeLabel != '12:00') 'timeLabel': timeLabel,
    if (aspectHint != null) 'aspectHint': aspectHint,
    if (weatherTag != '日常记录') 'weatherTag': weatherTag,
    if (exifTag != '35mm · Film') 'exifTag': exifTag,
    if (exifSummary != null) 'exifSummary': exifSummary,
    if (takenAtMs != null) 'takenAtMs': takenAtMs,
    if (takenTimeSource != null) 'takenTimeSource': takenTimeSource,
    if (createdAtMs != null) 'createdAtMs': createdAtMs,
    if (mediaType != null) 'mediaType': mediaType,
    if (motionDurationMs != null) 'motionDurationMs': motionDurationMs,
    if (hasMotionAudio != null) 'hasMotionAudio': hasMotionAudio,
    if (motionWidth != null) 'motionWidth': motionWidth,
    if (motionHeight != null) 'motionHeight': motionHeight,
    if (motionRotation != null) 'motionRotation': motionRotation,
    if (sourceExtension != null) 'sourceExtension': sourceExtension,
    if (motionExtension != null) 'motionExtension': motionExtension,
    if (bgmExtension != null) 'bgmExtension': bgmExtension,
  };

  factory VaultPhotoItem.fromJson(Map<String, dynamic> json) {
    final whispers = _parseWhisperList(json['whispers']);
    final presetWhispers = _parseWhisperList(json['presetWhispers']);
    final extraHearts = _nonNegativeInt(json['extraHearts']) ?? 0;
    final isHearted = json['isHearted'] == true || extraHearts > 0;
    return VaultPhotoItem(
      id: (json['id'] as String?) ?? '',
      vaultFileName: (json['vaultFileName'] as String?) ?? '',
      vaultMotionFileName: _optionalNonEmpty(json['vaultMotionFileName']),
      vaultBgmFileName: _optionalNonEmpty(json['vaultBgmFileName']),
      vaultBgmTitle: _optionalNonEmpty(json['vaultBgmTitle']),
      originalAlbumId: (json['originalAlbumId'] as String?) ?? '',
      originalAlbumTitle: (json['originalAlbumTitle'] as String?) ?? '',
      caption: (json['caption'] as String?) ?? '',
      location: (json['location'] as String?) ?? '',
      takenDate: (json['takenDate'] as String?) ?? '',
      isHearted: isHearted,
      whispers: List<WhisperNote>.unmodifiable(whispers),
      archivedExchangeDiary: ExchangeDiaryEntry.parseHistory(json['archivedExchangeDiary']),
      width: _nonNegativeInt(json['width']) ?? 0,
      height: _nonNegativeInt(json['height']) ?? 0,
      isLivePhoto: json['isLivePhoto'] == true,
      isAnimatedImage: json['isAnimatedImage'] == true,
      sha256: _optionalNonEmpty(json['sha256']),
      dHash: _optionalNonEmpty(json['dHash']),
      addedAt: _nonNegativeInt(json['addedAt']) ?? 0,
      fileSizeBytes: _nonNegativeInt(json['fileSizeBytes']) ?? 0,
      extraHearts: extraHearts,
      initialHearts: _nonNegativeInt(json['initialHearts']) ?? 1,
      presetWhispers: List<WhisperNote>.unmodifiable(presetWhispers),
      timeLabel: _optionalNonEmpty(json['timeLabel']) ?? '12:00',
      aspectHint: _optionalNonEmpty(json['aspectHint']),
      weatherTag: _optionalNonEmpty(json['weatherTag']) ?? '日常记录',
      exifTag: _optionalNonEmpty(json['exifTag']) ?? '35mm · Film',
      exifSummary: _optionalNonEmpty(json['exifSummary']),
      takenAtMs: _intOrNull(json['takenAtMs']),
      takenTimeSource: _optionalNonEmpty(json['takenTimeSource']),
      createdAtMs: _intOrNull(json['createdAtMs']),
      mediaType: _optionalNonEmpty(json['mediaType']),
      motionDurationMs: _nonNegativeInt(json['motionDurationMs']),
      hasMotionAudio: json['hasMotionAudio'] is bool
          ? json['hasMotionAudio'] as bool
          : null,
      motionWidth: _nonNegativeInt(json['motionWidth']),
      motionHeight: _nonNegativeInt(json['motionHeight']),
      motionRotation: _intOrNull(json['motionRotation']),
      sourceExtension: _optionalNonEmpty(json['sourceExtension']),
      motionExtension: _optionalNonEmpty(json['motionExtension']),
      bgmExtension: _optionalNonEmpty(json['bgmExtension']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VaultPhotoItem &&
        other.id == id &&
        other.vaultFileName == vaultFileName &&
        other.vaultMotionFileName == vaultMotionFileName &&
        other.vaultBgmFileName == vaultBgmFileName &&
        other.vaultBgmTitle == vaultBgmTitle &&
        other.originalAlbumId == originalAlbumId &&
        other.originalAlbumTitle == originalAlbumTitle &&
        other.caption == caption &&
        other.location == location &&
        other.takenDate == takenDate &&
        other.isHearted == isHearted &&
        _whisperListEquals(other.whispers, whispers) &&
        listEquals(other.archivedExchangeDiary, archivedExchangeDiary) &&
        other.width == width &&
        other.height == height &&
        other.isLivePhoto == isLivePhoto &&
        other.isAnimatedImage == isAnimatedImage &&
        other.sha256 == sha256 &&
        other.dHash == dHash &&
        other.addedAt == addedAt &&
        other.fileSizeBytes == fileSizeBytes &&
        other.extraHearts == extraHearts;
  }

  @override
  int get hashCode => Object.hash(
    id,
    vaultFileName,
    vaultMotionFileName,
    vaultBgmFileName,
    originalAlbumId,
    caption,
    location,
    takenDate,
    isHearted,
    whispers.length,
    Object.hashAll(archivedExchangeDiary),
    width,
    height,
    isLivePhoto,
    isAnimatedImage,
    sha256,
    dHash,
    addedAt,
    fileSizeBytes,
    extraHearts,
  );
}

/// 暗室加密状态快照（每个解锁模式 `primary`/`decoy` 各自独立加密持久化）。
@immutable
class VaultStateSnapshot {
  const VaultStateSnapshot({
    this.schemaVersion = currentSchemaVersion,
    this.items = const <VaultPhotoItem>[],
    this.pendingTransfers = const <VaultPendingTransfer>[],
    this.pendingVaultMediaDeletions = const <String>[],
  });

  static const int currentSchemaVersion = 1;
  static const VaultStateSnapshot empty = VaultStateSnapshot();

  final int schemaVersion;
  final List<VaultPhotoItem> items;
  final List<VaultPendingTransfer> pendingTransfers;
  final List<String> pendingVaultMediaDeletions;

  VaultStateSnapshot copyWith({
    int? schemaVersion,
    List<VaultPhotoItem>? items,
    List<VaultPendingTransfer>? pendingTransfers,
    List<String>? pendingVaultMediaDeletions,
  }) {
    return VaultStateSnapshot(
      schemaVersion: schemaVersion ?? this.schemaVersion,
      items: items != null
          ? List<VaultPhotoItem>.unmodifiable(items)
          : this.items,
      pendingTransfers: pendingTransfers != null
          ? List<VaultPendingTransfer>.unmodifiable(pendingTransfers)
          : this.pendingTransfers,
      pendingVaultMediaDeletions: pendingVaultMediaDeletions != null
          ? List<String>.unmodifiable(pendingVaultMediaDeletions)
          : this.pendingVaultMediaDeletions,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'items': items.map((item) => item.toJson()).toList(growable: false),
    if (pendingTransfers.isNotEmpty)
      'pendingTransfers': pendingTransfers
          .map((t) => t.toJson())
          .toList(growable: false),
    if (pendingVaultMediaDeletions.isNotEmpty)
      'pendingVaultMediaDeletions': pendingVaultMediaDeletions,
  };

  String toJsonString() => jsonEncode(toJson());

  factory VaultStateSnapshot.fromJson(Map<String, dynamic> json) {
    final rawVersion = json['schemaVersion'];
    final schemaVersion =
        rawVersion is num && rawVersion.isFinite && rawVersion >= 1
        ? rawVersion.toInt()
        : currentSchemaVersion;
    final rawItems = json['items'];
    final parsed = <VaultPhotoItem>[];
    if (rawItems is List) {
      for (final raw in rawItems) {
        if (raw is Map<String, dynamic>) {
          final item = VaultPhotoItem.fromJson(raw);
          if (item.id.isNotEmpty && item.vaultFileName.isNotEmpty) {
            parsed.add(item);
          }
        } else if (raw is Map) {
          final normalized = raw.map(
            (key, value) => MapEntry(key.toString(), value),
          );
          final item = VaultPhotoItem.fromJson(normalized);
          if (item.id.isNotEmpty && item.vaultFileName.isNotEmpty) {
            parsed.add(item);
          }
        }
      }
    }
    final rawPending = json['pendingTransfers'];
    final parsedPending = <VaultPendingTransfer>[];
    if (rawPending is List) {
      for (final raw in rawPending) {
        if (raw is Map<String, dynamic>) {
          final tx = VaultPendingTransfer.fromJson(raw);
          if (tx.opId.isNotEmpty) parsedPending.add(tx);
        } else if (raw is Map) {
          final tx = VaultPendingTransfer.fromJson(
            raw.map((key, value) => MapEntry(key.toString(), value)),
          );
          if (tx.opId.isNotEmpty) parsedPending.add(tx);
        }
      }
    }
    final parsedPendingDeletions = _parseStringList(
      json['pendingVaultMediaDeletions'],
    );
    return VaultStateSnapshot(
      schemaVersion: schemaVersion,
      items: List<VaultPhotoItem>.unmodifiable(parsed),
      pendingTransfers: List<VaultPendingTransfer>.unmodifiable(parsedPending),
      pendingVaultMediaDeletions: parsedPendingDeletions,
    );
  }

  factory VaultStateSnapshot.fromJsonString(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return VaultStateSnapshot.empty;
    final decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      throw const FormatException('Invalid vault state snapshot');
    }
    final normalized = decoded is Map<String, dynamic>
        ? decoded
        : decoded.map((key, value) => MapEntry(key.toString(), value));
    return VaultStateSnapshot.fromJson(normalized);
  }
}

List<WhisperNote> _parseWhisperList(Object? raw) {
  if (raw is! List) return const <WhisperNote>[];
  final notes = <WhisperNote>[];
  for (final entry in raw) {
    if (entry is Map<String, dynamic>) {
      notes.add(WhisperNote.fromJson(entry));
    } else if (entry is Map) {
      notes.add(
        WhisperNote.fromJson(
          entry.map((key, value) => MapEntry(key.toString(), value)),
        ),
      );
    }
  }
  return notes;
}

List<String> _parseStringList(Object? raw) {
  if (raw is! List) return const <String>[];
  return List<String>.unmodifiable(
    raw
        .whereType<String>()
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty),
  );
}

bool _whisperListEquals(List<WhisperNote> a, List<WhisperNote> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].author != b[i].author ||
        a[i].text != b[i].text ||
        a[i].timeLabel != b[i].timeLabel ||
        a[i].isUserCreated != b[i].isUserCreated) {
      return false;
    }
  }
  return true;
}

String? _optionalNonEmpty(Object? raw) {
  if (raw is! String) return null;
  final trimmed = raw.trim();
  return trimmed.isEmpty ? null : trimmed;
}

int? _nonNegativeInt(Object? raw) {
  if (raw is! num || !raw.isFinite) return null;
  final value = raw.toInt();
  return value < 0 ? 0 : value;
}

int? _intOrNull(Object? raw) {
  if (raw is! num || !raw.isFinite) return null;
  return raw.toInt();
}
