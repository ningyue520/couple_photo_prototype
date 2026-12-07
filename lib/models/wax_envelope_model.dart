import 'package:flutter/foundation.dart';

/// 火漆信封包体类型（支持单册协作包与时光胶囊信双模式）。
enum WaxEnvelopePackageType {
  singleAlbumDelta('single_album_delta', '单册火漆信封'),
  timeCapsule('time_capsule', '时光胶囊信');

  const WaxEnvelopePackageType(this.wireValue, this.label);

  final String wireValue;
  final String label;

  static WaxEnvelopePackageType? fromWire(Object? raw) {
    final normalized = raw?.toString().trim().toLowerCase();
    for (final value in values) {
      if (value.wireValue == normalized) return value;
    }
    return null;
  }
}

/// 火漆信封交付方式（系统分享面板 / SAF 另存到文件）。
enum WaxEnvelopeDeliveryMode {
  share('share', '系统分享寄出'),
  saveSaf('save_saf', '另存到文件');

  const WaxEnvelopeDeliveryMode(this.wireValue, this.label);

  final String wireValue;
  final String label;
}

/// 明文封面头元数据（原生层同时将其作为 WYE1 加密包的全局 AAD 防篡改）。
@immutable
class WaxEnvelopeCoverMeta {
  const WaxEnvelopeCoverMeta({
    this.greeting = '',
    this.senderLabel = '',
    this.themeId = 'warm_paper',
    this.albumTitle,
    this.unlockAtMs,
    this.sealStyle,
    this.createdAtMs,
    this.raw = const <String, dynamic>{},
  });

  final String greeting;
  final String senderLabel;
  final String themeId;
  final String? albumTitle;
  final int? unlockAtMs;
  final String? sealStyle;
  final int? createdAtMs;
  final Map<String, dynamic> raw;

  factory WaxEnvelopeCoverMeta.fromRaw(Object? source) {
    if (source is! Map) return const WaxEnvelopeCoverMeta();
    final map = <String, dynamic>{};
    for (final entry in source.entries) {
      final key = entry.key?.toString();
      if (key != null && key.isNotEmpty) {
        map[key] = entry.value;
      }
    }
    return WaxEnvelopeCoverMeta(
      greeting: (map['greeting']?.toString() ?? '').trim(),
      senderLabel: (map['senderLabel']?.toString() ?? '').trim(),
      themeId: (map['themeId']?.toString().trim().isNotEmpty ?? false)
          ? map['themeId'].toString().trim()
          : 'warm_paper',
      albumTitle: _optionalNonEmpty(map['albumTitle']),
      unlockAtMs: _optionalInt(map['unlockAtMs']),
      sealStyle: _optionalNonEmpty(map['sealStyle']),
      createdAtMs: _optionalInt(map['createdAtMs']),
      raw: Map<String, dynamic>.unmodifiable(map),
    );
  }
}

/// 导出 `.withyou-album` / `.withyou-capsule` 结果。
@immutable
class WaxEnvelopeExportResult {
  const WaxEnvelopeExportResult({
    required this.status,
    this.photoCount = 0,
    this.motionCount = 0,
    this.estimatedBytes = 0,
    this.encrypted = false,
    this.filePath,
    this.errorCode,
  });

  final String status;
  final int photoCount;
  final int motionCount;
  final int estimatedBytes;
  final bool encrypted;
  final String? filePath;
  final String? errorCode;

  bool get isOk => status == 'ok' || status == 'success';
  bool get isCancelled => status == 'cancelled';
  bool get isFailure => !isOk && !isCancelled;

  factory WaxEnvelopeExportResult.fromRaw(Object? raw) {
    if (raw is! Map) {
      return const WaxEnvelopeExportResult(
        status: 'failure',
        errorCode: 'invalid_response',
      );
    }
    final status =
        _optionalNonEmpty(raw['status'])?.toLowerCase() ?? 'failure';
    return WaxEnvelopeExportResult(
      status: status,
      photoCount: _nonNegativeInt(raw['photoCount']),
      motionCount: _nonNegativeInt(raw['motionCount']),
      estimatedBytes: _nonNegativeInt(raw['estimatedBytes']),
      encrypted: raw['encrypted'] == true,
      filePath: _optionalNonEmpty(raw['filePath']),
      errorCode: _optionalNonEmpty(raw['errorCode']),
    );
  }
}

/// 预检或解锁火漆信封的结果。
@immutable
class WaxEnvelopeInspectResult {
  const WaxEnvelopeInspectResult({
    required this.status,
    this.sessionId,
    this.packageType,
    this.encrypted = false,
    this.coverMeta = const WaxEnvelopeCoverMeta(),
    this.albumTitle,
    this.photoCount = 0,
    this.motionCount = 0,
    this.whisperCount = 0,
    this.hasBgm = false,
    this.estimatedBytes = 0,
    this.unlockAtMs,
    this.sealStyle,
    this.errorCode,
    this.cooldownRemainingMs = 0,
  });

  final String status;
  final String? sessionId;
  final WaxEnvelopePackageType? packageType;
  final bool encrypted;
  final WaxEnvelopeCoverMeta coverMeta;
  final String? albumTitle;
  final int photoCount;
  final int motionCount;
  final int whisperCount;
  final bool hasBgm;
  final int estimatedBytes;
  final int? unlockAtMs;
  final String? sealStyle;
  final String? errorCode;
  final int cooldownRemainingMs;

  bool get isReady => status == 'ready';
  bool get needsPassphrase => status == 'needs_passphrase';
  bool get isCancelled => status == 'cancelled';
  bool get isFailure => !isReady && !needsPassphrase && !isCancelled;
  bool get isInCooldown => cooldownRemainingMs > 0;
  bool get isWrongPassphrase =>
      errorCode == 'wrong_passphrase' || status == 'wrong_passphrase';

  String get displayTitle {
    final direct = albumTitle?.trim();
    if (direct != null && direct.isNotEmpty) return direct;
    final fromMeta = coverMeta.albumTitle?.trim();
    if (fromMeta != null && fromMeta.isNotEmpty) return fromMeta;
    return packageType == WaxEnvelopePackageType.timeCapsule
        ? '一封待启封的时光胶囊信'
        : '一册火漆封缄相册';
  }

  int? get resolvedUnlockAtMs => unlockAtMs ?? coverMeta.unlockAtMs;

  String? get resolvedSealStyle => sealStyle ?? coverMeta.sealStyle;

  factory WaxEnvelopeInspectResult.fromRaw(Object? raw) {
    if (raw is! Map) {
      return const WaxEnvelopeInspectResult(
        status: 'failure',
        errorCode: 'invalid_response',
      );
    }
    final status =
        _optionalNonEmpty(raw['status'])?.toLowerCase() ?? 'failure';
    final coverMeta = WaxEnvelopeCoverMeta.fromRaw(raw['coverMeta']);
    return WaxEnvelopeInspectResult(
      status: status,
      sessionId: _optionalNonEmpty(raw['sessionId']),
      packageType: WaxEnvelopePackageType.fromWire(raw['packageType']),
      encrypted: raw['encrypted'] == true,
      coverMeta: coverMeta,
      albumTitle:
          _optionalNonEmpty(raw['albumTitle']) ?? coverMeta.albumTitle,
      photoCount: _nonNegativeInt(raw['photoCount']),
      motionCount: _nonNegativeInt(raw['motionCount']),
      whisperCount: _nonNegativeInt(raw['whisperCount']),
      hasBgm: raw['hasBgm'] == true,
      estimatedBytes: _nonNegativeInt(raw['estimatedBytes']),
      unlockAtMs: _optionalInt(raw['unlockAtMs']) ?? coverMeta.unlockAtMs,
      sealStyle: _optionalNonEmpty(raw['sealStyle']) ?? coverMeta.sealStyle,
      errorCode: _optionalNonEmpty(raw['errorCode']),
      cooldownRemainingMs: _nonNegativeInt(raw['cooldownRemainingMs']),
    );
  }
}

/// 提交拆封落盘结果。
@immutable
class WaxEnvelopeCommitResult {
  const WaxEnvelopeCommitResult({
    required this.status,
    this.packageType,
    this.importedPhotoFiles = const <String, String>{},
    this.importedPhotoSha256s = const <String, String>{},
    this.importedMotionFiles = const <String, String>{},
    this.importedVoiceFiles = const <String, String>{},
    this.importedAudioPath,
    this.albumPayloadJson,
    this.whispersJson,
    this.capsulePayloadJson,
    this.skippedDuplicateCount = 0,
    this.errorCode,
  });

  final String status;
  final WaxEnvelopePackageType? packageType;

  /// `entryKey/originalPath -> 落盘后本机私有路径` 的映射表（同时兼容原生返回 Map 或 List）。
  final Map<String, String> importedPhotoFiles;

  /// `entryKey/originalPath/targetPath -> 实测 SHA-256` 的映射表（供去重与本地库回填）。
  final Map<String, String> importedPhotoSha256s;
  final Map<String, String> importedMotionFiles;
  final Map<String, String> importedVoiceFiles;
  final String? importedAudioPath;
  final String? albumPayloadJson;
  final String? whispersJson;
  final String? capsulePayloadJson;
  final int skippedDuplicateCount;
  final String? errorCode;

  bool get isOk => status == 'ok' || status == 'success';

  factory WaxEnvelopeCommitResult.fromRaw(Object? raw) {
    if (raw is! Map) {
      return const WaxEnvelopeCommitResult(
        status: 'failure',
        errorCode: 'invalid_response',
      );
    }
    final status =
        _optionalNonEmpty(raw['status'])?.toLowerCase() ?? 'failure';
    return WaxEnvelopeCommitResult(
      status: status,
      packageType: WaxEnvelopePackageType.fromWire(raw['packageType']),
      importedPhotoFiles: _parsePathMapping(raw['importedPhotoFiles']),
      importedPhotoSha256s: _parsePathMapping(raw['importedPhotoSha256s']),
      importedMotionFiles: _parsePathMapping(raw['importedMotionFiles']),
      importedVoiceFiles: _parsePathMapping(raw['importedVoiceFiles']),
      importedAudioPath: _optionalNonEmpty(raw['importedAudioPath']),
      albumPayloadJson: _optionalNonEmpty(raw['albumPayloadJson']),
      whispersJson: _optionalNonEmpty(raw['whispersJson']),
      capsulePayloadJson: _optionalNonEmpty(raw['capsulePayloadJson']),
      skippedDuplicateCount: _nonNegativeInt(raw['skippedDuplicateCount']),
      errorCode: _optionalNonEmpty(raw['errorCode']),
    );
  }

  static Map<String, String> _parsePathMapping(Object? raw) {
    final result = <String, String>{};
    if (raw is Map) {
      for (final entry in raw.entries) {
        final k = entry.key?.toString().trim() ?? '';
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          result[k] = v;
        }
      }
      return Map<String, String>.unmodifiable(result);
    }
    if (raw is List) {
      for (var i = 0; i < raw.length; i++) {
        final item = raw[i];
        if (item is String && item.trim().isNotEmpty) {
          result['$i'] = item.trim();
        } else if (item is Map) {
          final k =
              _optionalNonEmpty(item['sourcePath']) ??
              _optionalNonEmpty(item['entryName']) ??
              _optionalNonEmpty(item['photoId']) ??
              '$i';
          final v =
              _optionalNonEmpty(item['targetPath']) ??
              _optionalNonEmpty(item['path']) ??
              '';
          if (v.isNotEmpty) {
            result[k] = v;
          }
        }
      }
      return Map<String, String>.unmodifiable(result);
    }
    return const <String, String>{};
  }
}

String? _optionalNonEmpty(Object? raw) {
  if (raw == null) return null;
  final text = raw.toString().trim();
  return text.isEmpty ? null : text;
}

int? _optionalInt(Object? raw) {
  if (raw is num && raw.isFinite) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

int _nonNegativeInt(Object? raw) {
  final parsed = _optionalInt(raw) ?? 0;
  return parsed < 0 ? 0 : parsed;
}
