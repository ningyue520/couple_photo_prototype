import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// 全站统一后台 Isolate JSON 编解码器（V9.0-M1 120Hz 流畅度底座）：
/// - 在生产环境与真实异步测试中将较大 JSON 编解码卸载至后台 Isolate，避免主线程落盘/读取掉帧；
/// - 在 `testWidgets` 的 FakeAsync Zone 或 Web 环境下自动退化为同步编解码，杜绝死锁；
/// - 对极小载荷（默认 `< 4KB` 解码或估算条目较少）直接同步执行，避免无谓 Isolate 派生开销。
class BackgroundJsonCodec {
  BackgroundJsonCodec._();

  static const int defaultDecodeByteThreshold = 4096;
  static const int defaultEncodeComplexityThreshold = 24;

  static final bool _isFlutterTestEnvironment = _detectFlutterTestEnvironment();

  static bool _detectFlutterTestEnvironment() {
    if (kIsWeb) return false;
    try {
      return Platform.environment.containsKey('FLUTTER_TEST');
    } catch (_) {
      return false;
    }
  }

  /// 当前执行上下文是否允许安全使用 `Isolate.run`。
  static bool canUseBackgroundIsolate() {
    if (kIsWeb) return false;
    if (!_isFlutterTestEnvironment) return true;
    final probe = Timer(Duration.zero, () {});
    final isFakeTimer = probe.runtimeType.toString().contains('Fake');
    probe.cancel();
    return !isFakeTimer;
  }

  /// 估算 JSON 载荷规模，避免对极小配置反复创建后台 Isolate。
  static int estimatePayloadComplexity(Object? value) {
    if (value is Map) {
      var score = value.length;
      for (final entry in value.values) {
        if (entry is List) {
          score += entry.length;
        } else if (entry is Map) {
          score += entry.length;
        }
      }
      return score;
    }
    if (value is List) {
      return value.length;
    }
    return 1;
  }

  /// 在后台 Isolate 解码 JSON 字符串；若低于阈值或运行在 FakeAsync Zone，则安全同步解码。
  static Future<Object?> decode(
    String raw, {
    int byteThreshold = defaultDecodeByteThreshold,
    bool forceBackground = false,
  }) async {
    final shouldOffload =
        canUseBackgroundIsolate() &&
        (forceBackground || raw.length >= byteThreshold);
    if (!shouldOffload) {
      return jsonDecode(raw);
    }
    try {
      return await Isolate.run(() => jsonDecode(raw));
    } catch (_) {
      return jsonDecode(raw);
    }
  }

  /// 在后台 Isolate 编码 JSON 载荷；调用方应确保传入对象为独立快照，避免编码期间并发可变修改。
  static Future<String> encode(
    Object? payload, {
    int? complexityHint,
    int complexityThreshold = defaultEncodeComplexityThreshold,
    bool forceBackground = false,
  }) async {
    final effectiveComplexity =
        complexityHint ?? estimatePayloadComplexity(payload);
    final shouldOffload =
        canUseBackgroundIsolate() &&
        (forceBackground || effectiveComplexity >= complexityThreshold);
    if (!shouldOffload) {
      return jsonEncode(payload);
    }
    try {
      return await Isolate.run(() => jsonEncode(payload));
    } catch (_) {
      return jsonEncode(payload);
    }
  }
}
