import 'dart:async';
import 'dart:convert';

import 'sync_worker_isolate.dart';

/// 全站统一后台 Isolate JSON 编解码器（V9.0-M1 底座，V12.0-M2 升级由常驻 [SyncWorkerIsolate] 驱动）：
/// - 在生产环境与真实异步测试中将较大 JSON 编解码卸载至常驻后台 Isolate，避免主线程落盘/读取掉帧与重复派生开销；
/// - 在 `testWidgets` 的 FakeAsync Zone 或 Web 环境下自动退化为同步编解码，杜绝死锁；
/// - 对极小载荷（默认 `< 4KB` 解码或估算条目较少）直接同步执行，避免无谓 Isolate 通信开销。
class BackgroundJsonCodec {
  BackgroundJsonCodec._();

  static const int defaultDecodeByteThreshold =
      SyncWorkerIsolate.defaultDecodeByteThreshold;
  static const int defaultEncodeComplexityThreshold =
      SyncWorkerIsolate.defaultEncodeComplexityThreshold;

  /// 当前执行上下文是否允许安全使用后台 Isolate。
  static bool canUseBackgroundIsolate() =>
      SyncWorkerIsolate.canUseBackgroundIsolate();

  /// 估算 JSON 载荷规模，避免对极小配置反复跨线程通信。
  static int estimatePayloadComplexity(Object? value) =>
      SyncWorkerIsolate.estimatePayloadComplexity(value);

  /// 在常驻后台 Isolate 解码 JSON 字符串；若低于阈值或运行在 FakeAsync Zone，则安全同步解码。
  static Future<Object?> decode(
    String raw, {
    int byteThreshold = defaultDecodeByteThreshold,
    bool forceBackground = false,
  }) async {
    try {
      return await SyncWorkerIsolate.instance.decodeJson(
        raw,
        byteThreshold: byteThreshold,
        forceBackground: forceBackground,
      );
    } catch (_) {
      return jsonDecode(raw);
    }
  }

  /// 在常驻后台 Isolate 编码 JSON 载荷；调用方应确保传入对象为独立快照，避免编码期间并发可变修改。
  static Future<String> encode(
    Object? payload, {
    int? complexityHint,
    int complexityThreshold = defaultEncodeComplexityThreshold,
    bool forceBackground = false,
  }) async {
    try {
      return await SyncWorkerIsolate.instance.encodeJson(
        payload,
        complexityHint: complexityHint,
        complexityThreshold: complexityThreshold,
        forceBackground: forceBackground,
      );
    } catch (_) {
      return jsonEncode(payload);
    }
  }
}
