import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 单条脱敏内存诊断事件（严格仅包含时间戳、白名单标识与计数，绝不含任何用户内容或路径）。
@immutable
class DiagnosticEvent {
  const DiagnosticEvent({
    required this.timestampMs,
    required this.module,
    required this.action,
    required this.code,
    this.count = 1,
  });

  final int timestampMs;
  final String module;
  final String action;
  final String code;
  final int count;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DiagnosticEvent &&
        other.timestampMs == timestampMs &&
        other.module == module &&
        other.action == action &&
        other.code == code &&
        other.count == count;
  }

  @override
  int get hashCode => Object.hash(timestampMs, module, action, code, count);

  @override
  String toString() =>
      'DiagnosticEvent(timestampMs: $timestampMs, module: $module, '
      'action: $action, code: $code, count: $count)';
}

/// 轻量化内存环形脱敏诊断日志与全链路统一结构化错误文案映射服务。
class DiagnosticLogService {
  DiagnosticLogService({MethodChannel? mediaChannel})
    : _mediaChannel = mediaChannel ?? _defaultMediaChannel;

  static const int maxEvents = 80;
  static const MethodChannel _defaultMediaChannel = MethodChannel(
    'couple_photo_prototype/media',
  );

  static final DiagnosticLogService instance = DiagnosticLogService();

  static final RegExp _strictTokenPattern = RegExp(r'^[a-z0-9_.-]{1,40}$');
  static const List<String> _forbiddenSubstrings = <String>[
    'user_photos',
    'user_audio',
    'library_state',
    'memories_state',
    'vault_media',
    'vault_state',
    'vault_header',
    'vault_transfer_journal',
    'vault_staging',
    'rituals_state',
    'widget_snapshot',
    'restore_tx',
    'user_voice',
    'vault_voice_tmp',
    'import_report_history',
    'import_triage_state',
    'media_imports',
  ];

  final MethodChannel _mediaChannel;
  final List<DiagnosticEvent> _events = <DiagnosticEvent>[];

  List<DiagnosticEvent> get events => List<DiagnosticEvent>.unmodifiable(_events);

  void clear() => _events.clear();

  /// 记录一条脱敏事件，自动执行白名单字符清洗与环形缓冲裁剪（上限 80 条）。
  void record({
    required String module,
    required String action,
    required String code,
    int count = 1,
    int? timestampMs,
  }) {
    final event = DiagnosticEvent(
      timestampMs: timestampMs ?? DateTime.now().millisecondsSinceEpoch,
      module: sanitizeToken(module, fallback: 'app'),
      action: sanitizeToken(action, fallback: 'op'),
      code: sanitizeToken(code, fallback: 'unknown'),
      count: count < 1 ? 1 : count,
    );
    if (_events.length >= maxEvents) {
      _events.removeAt(0);
    }
    _events.add(event);
  }

  /// 合并 Dart 内存与原生诊断事件，输出 100% 脱敏的可复制纯文本摘要。
  Future<String> buildSanitizedSummary({
    Future<List<Map<String, Object?>>> Function()? fetchNative,
  }) async {
    final merged = <({String source, DiagnosticEvent event})>[
      for (final event in _events) (source: 'dart', event: event),
    ];

    List<Map<String, Object?>> nativeRaw = const <Map<String, Object?>>[];
    try {
      nativeRaw = fetchNative != null
          ? await fetchNative()
          : await _fetchNativeFromChannel();
    } catch (_) {
      nativeRaw = const <Map<String, Object?>>[];
    }

    for (final raw in nativeRaw) {
      final parsed = _parseNativeEvent(raw);
      if (parsed != null) {
        merged.add((source: 'native', event: parsed));
      }
    }

    merged.sort((a, b) => a.event.timestampMs.compareTo(b.event.timestampMs));
    final trimmed = merged.length > maxEvents
        ? merged.sublist(merged.length - maxEvents)
        : merged;

    final nowIso = DateTime.now().toUtc().toIso8601String();
    final buffer = StringBuffer()
      ..writeln('WithYou Diagnostics (Sanitized)')
      ..writeln('GeneratedAt: $nowIso')
      ..writeln('Events: ${trimmed.length}');
    if (trimmed.isEmpty) {
      buffer.writeln('(no diagnostic events recorded)');
    } else {
      for (final item in trimmed) {
        final e = item.event;
        final ts = DateTime.fromMillisecondsSinceEpoch(
          e.timestampMs,
          isUtc: true,
        ).toIso8601String();
        buffer.writeln(
          '[$ts] ${item.source} | ${e.module}.${e.action} -> ${e.code} (x${e.count})',
        );
      }
    }
    return buffer.toString().trimRight();
  }

  Future<List<Map<String, Object?>>> _fetchNativeFromChannel() async {
    try {
      final raw = await _mediaChannel.invokeMethod<List<Object?>>(
        'exportDiagnostics',
      );
      if (raw == null) return const <Map<String, Object?>>[];
      return raw
          .whereType<Map<Object?, Object?>>()
          .map(
            (entry) => entry.map(
              (key, value) => MapEntry(key.toString(), value),
            ),
          )
          .toList(growable: false);
    } on MissingPluginException {
      return const <Map<String, Object?>>[];
    } on PlatformException {
      return const <Map<String, Object?>>[];
    } on TypeError {
      return const <Map<String, Object?>>[];
    }
  }

  static DiagnosticEvent? _parseNativeEvent(Map<String, Object?> raw) {
    final rawTs = raw['timestampMs'];
    final rawModule = raw['module'];
    final rawAction = raw['action'];
    final rawCode = raw['code'];
    final rawCount = raw['count'];
    if (rawModule is! String && rawAction is! String && rawCode is! String) {
      return null;
    }
    final ts = rawTs is num && rawTs.isFinite && rawTs > 0
        ? rawTs.toInt()
        : DateTime.now().millisecondsSinceEpoch;
    final count = rawCount is num && rawCount.isFinite && rawCount >= 1
        ? rawCount.toInt()
        : 1;
    return DiagnosticEvent(
      timestampMs: ts,
      module: sanitizeToken(
        rawModule is String ? rawModule : '',
        fallback: 'native',
      ),
      action: sanitizeToken(
        rawAction is String ? rawAction : '',
        fallback: 'op',
      ),
      code: sanitizeToken(
        rawCode is String ? rawCode : '',
        fallback: 'unknown',
      ),
      count: count,
    );
  }

  /// 对标识字段执行整串长度、ASCII 白名单与私有存储关键词拦截，
  /// 彻底杜绝路径、中文内容、私有目录名或异常原文混入。
  static String sanitizeToken(String raw, {required String fallback}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty || trimmed.length > 40) {
      return fallback;
    }
    final lower = trimmed.toLowerCase();
    if (!_strictTokenPattern.hasMatch(lower)) {
      return fallback;
    }
    final normalized = lower
        .replaceAll('.', '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    if (normalized.isEmpty) {
      return fallback;
    }
    final canonicalForCheck = normalized.replaceAll('-', '_');
    for (final forbidden in _forbiddenSubstrings) {
      if (normalized.contains(forbidden) ||
          canonicalForCheck.contains(forbidden)) {
        return fallback;
      }
    }
    return normalized;
  }

  /// 全链路统一结构化错误码中文映射，绝不暴露任何私有路径或原始异常。
  static String describeStructuredError(String? code) {
    final normalized = code == null
        ? ''
        : sanitizeToken(code, fallback: 'io_error');
    return switch (normalized) {
      'disk_full' => '手机存储空间不足，请清理少量空间后重试',
      'insufficient_space' => '手机剩余存储空间不足，请先清理部分空间后再试',
      'permission_denied' => '未获得文件读取权限，请在系统选择器中重新授权',
      'decode_failed' => '文件解析失败，可能已损坏或暂不支持该编码格式',
      'unsupported_audio' =>
        '暂不支持该音频格式（加密音乐无法导入，请选择 MP3 / M4A / OGG / AAC / FLAC / WAV）',
      'audio_too_large' => '所选音频超过 25 MB 上限，请选择更轻量的配乐',
      'audio_too_long' => '所选音频超过 15 分钟上限，请选择 3 秒至 15 分钟内的配乐',
      'audio_too_short' => '所选音频短于 3 秒，请选择更完整的音乐片段',
      'corrupted_archive' ||
      'corrupt_archive' => '备份文件已损坏或格式不完整，无法读取',
      'corrupt_state' => '本地相册状态读取异常，已启用保护机制，请尝试重启或从备份恢复',
      'invalid_manifest' => '备份清单格式无效，请确认选择了正确的 .withyou 备份包',
      'unsupported_version' => '备份文件版本高于当前应用，请先升级应用后再尝试恢复',
      'wrong_passphrase' => '备份加密口令不正确，请核对后重新输入',
      'checksum_mismatch' => '备份文件校验未通过，可能在传输过程中受损',
      'unreadable_media' => '备份中包含无法读取的照片文件，已中止恢复以保护现有回忆',
      'invalid_session' => '备份预览会话已失效，请重新选择备份文件',
      'restore_pending' => '图库恢复尚未完成，请先在设置中核实保留的导入记录。如无核实入口，请重启应用',
      'restore_in_progress' => '正在执行备份恢复，请等待当前流程完成后再试',
      'storage_busy' => '存储正忙，稍后重试',
      'rollback_incomplete' => '恢复中断，原图库恢复尚未完成，请重启应用以继续自动修复原数据',
      'missing_media_file' => '检测到部分引用媒体文件缺失，已中止导出以保证备份完整性',
      'transfer_in_progress' => '暗室迁移尚在处理中，请稍候或在重新解锁后自动完成',
      'vault_locked' => '私密暗室已锁定，请重新验证身份后访问',
      'vault_locked_cooldown' => '连续验证失败次数过多，暗室已进入临时冷却，请稍后再试',
      'wrong_pin' => '暗室密码不正确，请核对后重新输入',
      'invalid_pin' => '密码格式不符合要求，请输入 4–8 位数字密码',
      'same_pin_not_allowed' => '伪装密码不能与主密码相同，请设置不同的密码',
      'vault_not_initialized' => '尚未开启私密暗室，请先完成密码设置',
      'vault_already_initialized' => '私密暗室已完成初始化，无需重复开启',
      'corrupt_vault' => '私密暗室数据异常或已损坏，无法读取',
      'file_not_found' => '找不到目标文件，可能已被移动或清理',
      'invalid_argument' => '操作参数无效，请返回重试',
      'biometric_invalidated' => '系统生物识别信息已变更，请使用暗室密码解锁',
      'biometric_cancelled' => '已取消生物识别验证',
      'biometric_unavailable' => '当前设备暂不可用生物识别，请改用暗室密码验证',
      'invalid_file_name' => '存储文件名校验未通过，已拒绝写入以保障数据安全',
      'cancelled' => '已取消当前操作',
      'busy' => '已有任务正在进行，请稍候完成后再试',
      'unsupported' => '当前设备环境暂不支持此功能',
      'zip_slip' || 'unsafe_archive' => '检测到异常压缩包路径，已拒绝恢复以保障安全',
      'rollback_failed' => '恢复中断且回滚未完全成功，请重启应用检查相册状态',
      'io_error' => '读写文件失败，请检查存储可用状态后重试',
      _ => '操作未能完成，请稍后重试',
    };
  }
}
