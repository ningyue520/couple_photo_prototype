import 'package:flutter/foundation.dart';

/// 离线语音留声附件模型（用于照片背面悄悄话留声与时光胶囊伴信留声）。
///
/// 语音实体文件统一落盘在应用私有目录 `filesDir/user_voice/<voiceFileName>`，
/// 或在私密暗室中经 AES-256-GCM 加密存储，文件名严格白名单校验防路径穿越。
@immutable
class VoiceNoteAttachment {
  const VoiceNoteAttachment({
    required this.voiceFileName,
    required this.durationMs,
    required this.waveformBars,
    required this.recordedAtMs,
    this.authorLabel = '',
    this.sha256,
    this.fileSizeBytes = 0,
  });

  static const int defaultBarCount = 28;
  static const int minDurationMs = 1000;
  static const int maxDurationMs = 60000;

  static final RegExp _fileNamePattern = RegExp(
    r'^vn_[a-zA-Z0-9_-]{8,64}\.m4a$',
  );

  final String voiceFileName;
  final int durationMs;
  final List<double> waveformBars;
  final int recordedAtMs;
  final String authorLabel;
  final String? sha256;
  final int fileSizeBytes;

  /// 格式化为等宽时长串（如 `00:18`），向下取整且至少 `00:01`。
  String get formattedDuration {
    final safeMs = durationMs < minDurationMs ? minDurationMs : durationMs;
    final totalSeconds = safeMs ~/ 1000;
    final clampedSeconds = totalSeconds < 1 ? 1 : totalSeconds;
    final minutes = clampedSeconds ~/ 60;
    final seconds = clampedSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  /// 严格校验语音文件名白名单（匹配 `^vn_[a-zA-Z0-9_-]{8,64}\.m4a$`，杜绝路径穿越）。
  static bool isValidFileName(String raw) {
    if (raw.isEmpty) return false;
    if (raw.contains('/') || raw.contains('\\') || raw.contains('..')) {
      return false;
    }
    return _fileNamePattern.hasMatch(raw);
  }

  /// 将任意长度原始振幅重采样并归一化为 [targetBars] 根 `[0.05, 1.0]` 波形柱。
  ///
  /// 空输入或全部无效数值时返回 [targetBars] 根 `0.12` 兜底，与原生 `VoiceNoteSupport` 对齐。
  static List<double> normalizeWaveform(
    List<num> raw, {
    int targetBars = defaultBarCount,
  }) {
    if (targetBars <= 0) return const <double>[];
    if (raw.isEmpty) {
      return List<double>.unmodifiable(
        List<double>.filled(targetBars, 0.12),
      );
    }

    final finiteValues = <double>[];
    var maxValue = 0.0;
    for (final item in raw) {
      final value = item.toDouble();
      if (!value.isFinite) continue;
      final nonNegative = value < 0.0 ? 0.0 : value;
      finiteValues.add(nonNegative);
      if (nonNegative > maxValue) {
        maxValue = nonNegative;
      }
    }

    if (finiteValues.isEmpty) {
      return List<double>.unmodifiable(
        List<double>.filled(targetBars, 0.12),
      );
    }

    final scale = maxValue > 1.0 ? (1.0 / maxValue) : 1.0;
    final normalized = finiteValues
        .map((v) => (v * scale).clamp(0.05, 1.0).toDouble())
        .toList(growable: false);

    final count = normalized.length;
    if (count == targetBars) {
      return List<double>.unmodifiable(normalized);
    }
    if (targetBars == 1) {
      var peak = 0.05;
      for (final v in normalized) {
        if (v > peak) peak = v;
      }
      return List<double>.unmodifiable(<double>[peak]);
    }

    final result = List<double>.filled(targetBars, 0.12);
    if (count > targetBars) {
      for (var i = 0; i < targetBars; i++) {
        final start = (i * count) ~/ targetBars;
        var end = ((i + 1) * count) ~/ targetBars;
        if (end <= start) end = start + 1;
        if (end > count) end = count;
        var peak = 0.05;
        for (var j = start; j < end; j++) {
          if (normalized[j] > peak) peak = normalized[j];
        }
        result[i] = peak.clamp(0.05, 1.0).toDouble();
      }
    } else {
      for (var i = 0; i < targetBars; i++) {
        final pos = (i * (count - 1)) / (targetBars - 1);
        final low = pos.floor();
        final high = pos.ceil().clamp(0, count - 1);
        final t = pos - low;
        final interpolated = normalized[low] * (1.0 - t) + normalized[high] * t;
        result[i] = interpolated.clamp(0.05, 1.0).toDouble();
      }
    }
    return List<double>.unmodifiable(result);
  }

  VoiceNoteAttachment copyWith({
    String? voiceFileName,
    int? durationMs,
    List<double>? waveformBars,
    int? recordedAtMs,
    String? authorLabel,
    String? sha256,
    bool clearSha256 = false,
    int? fileSizeBytes,
  }) {
    return VoiceNoteAttachment(
      voiceFileName: voiceFileName ?? this.voiceFileName,
      durationMs: durationMs ?? this.durationMs,
      waveformBars: waveformBars == null
          ? this.waveformBars
          : List<double>.unmodifiable(waveformBars),
      recordedAtMs: recordedAtMs ?? this.recordedAtMs,
      authorLabel: authorLabel ?? this.authorLabel,
      sha256: clearSha256 ? null : (sha256 ?? this.sha256),
      fileSizeBytes: fileSizeBytes ?? this.fileSizeBytes,
    );
  }

  Map<String, dynamic> toJson() {
    final trimmedAuthor = authorLabel.trim();
    final trimmedSha = sha256?.trim();
    return <String, dynamic>{
      'voiceFileName': voiceFileName,
      'durationMs': durationMs,
      'waveformBars': List<double>.from(waveformBars),
      'recordedAtMs': recordedAtMs,
      if (trimmedAuthor.isNotEmpty) 'authorLabel': trimmedAuthor,
      if (trimmedSha != null && trimmedSha.isNotEmpty) 'sha256': trimmedSha,
      if (fileSizeBytes > 0) 'fileSizeBytes': fileSizeBytes,
    };
  }

  static VoiceNoteAttachment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawFileName = raw['voiceFileName'];
    if (rawFileName is! String || !isValidFileName(rawFileName)) {
      return null;
    }

    final rawDuration = raw['durationMs'];
    if (rawDuration is! num || !rawDuration.isFinite || rawDuration <= 0) {
      return null;
    }
    final durationMs = rawDuration
        .round()
        .clamp(minDurationMs, maxDurationMs)
        .toInt();

    final rawBars = raw['waveformBars'];
    final numBars = <num>[];
    if (rawBars is List) {
      for (final item in rawBars) {
        if (item is num && item.isFinite) {
          numBars.add(item);
        }
      }
    }
    final waveformBars = normalizeWaveform(
      numBars,
      targetBars: defaultBarCount,
    );

    final rawRecordedAt = raw['recordedAtMs'];
    final recordedAtMs =
        rawRecordedAt is num && rawRecordedAt.isFinite && rawRecordedAt >= 0
        ? rawRecordedAt.toInt()
        : 0;

    final rawAuthor = raw['authorLabel'];
    final authorLabel = rawAuthor is String ? rawAuthor.trim() : '';

    final rawSha = raw['sha256'];
    final trimmedSha = rawSha is String ? rawSha.trim() : '';

    final rawSize = raw['fileSizeBytes'];
    final fileSizeBytes =
        rawSize is num && rawSize.isFinite && rawSize >= 0
        ? rawSize.toInt()
        : 0;

    return VoiceNoteAttachment(
      voiceFileName: rawFileName,
      durationMs: durationMs,
      waveformBars: waveformBars,
      recordedAtMs: recordedAtMs,
      authorLabel: authorLabel,
      sha256: trimmedSha.isNotEmpty ? trimmedSha : null,
      fileSizeBytes: fileSizeBytes,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is VoiceNoteAttachment &&
            other.voiceFileName == voiceFileName &&
            other.durationMs == durationMs &&
            listEquals(other.waveformBars, waveformBars) &&
            other.recordedAtMs == recordedAtMs &&
            other.authorLabel == authorLabel &&
            other.sha256 == sha256 &&
            other.fileSizeBytes == fileSizeBytes;
  }

  @override
  int get hashCode => Object.hash(
    voiceFileName,
    durationMs,
    Object.hashAll(waveformBars),
    recordedAtMs,
    authorLabel,
    sha256,
    fileSizeBytes,
  );
}
