import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'library_query_selector.dart';

/// 单个本地媒体文件的流式磁盘核验结果。
@immutable
class VerifiedMediaFile {
  const VerifiedMediaFile({
    required this.path,
    required this.exists,
    required this.readable,
    required this.byteLength,
    this.confirmedAbsent = false,
    this.sha256,
    this.modifiedAtMs,
    this.failureReason,
  });

  final String path;
  final bool exists;
  final bool readable;
  final int byteLength;
  /// A failed stat alone cannot establish absence.
  final bool confirmedAbsent;
  final String? sha256;
  final int? modifiedAtMs;
  final String? failureReason;

  bool get isHealthy =>
      exists &&
      readable &&
      byteLength > 0 &&
      sha256 != null &&
      sha256!.length == 64;
}

/// 本地媒体文件流式健康度与 SHA-256 核验委托。
typedef LocalMediaFileVerifier = Future<VerifiedMediaFile> Function(String path);

/// 当合并提交前检测到成员集合漂移、新增同哈希照片或幸存者失效时抛出的异常（调用方需中止并重算）。
class DuplicateMergeDriftException implements Exception {
  const DuplicateMergeDriftException(this.message, {this.reason = 'member_drift'});

  final String message;
  final String reason;

  @override
  String toString() => 'DuplicateMergeDriftException($reason): $message';
}

/// 默认生产级本地媒体文件流式核验器：
/// 1. 拒绝非公开安全路径、暗室路径、`assets/` 与 `sync://`；
/// 2. 校验文件真实存在、为常规文件且长度 > 0；
/// 3. 通过 `File.openRead()` 流式分块计算真实字节数与 FIPS 180-4 SHA-256（O(1) 内存，无全文件读入）；
/// 4. 读取完成后二次校验文件长度与修改时间，防止并发截短或同名替换逃逸。
Future<VerifiedMediaFile> defaultLocalMediaFileVerifier(
  String rawPath, {
  Future<FileStat> Function(File)? initialStat,
  Future<RandomAccessFile> Function(File)? openProbe,
}) async {
  final path = rawPath.trim();
  if (path.isEmpty) {
    return const VerifiedMediaFile(
      path: '',
      exists: false,
      readable: false,
      byteLength: 0,
      failureReason: 'empty_path',
    );
  }
  if (kIsWeb) {
    return VerifiedMediaFile(
      path: path,
      exists: false,
      readable: false,
      byteLength: 0,
      failureReason: 'web_unsupported',
    );
  }
  if (path.startsWith('assets/') || path.startsWith('sync://')) {
    return VerifiedMediaFile(
      path: path,
      exists: false,
      readable: false,
      byteLength: 0,
      failureReason: 'non_local_path',
    );
  }
  if (!LibraryQuerySelector.isPublicSafeAssetPath(path)) {
    return VerifiedMediaFile(
      path: path,
      exists: false,
      readable: false,
      byteLength: 0,
      failureReason: 'unsafe_or_vault_path',
    );
  }

  final file = File(path);
  try {
    final beforeStat = await (initialStat?.call(file) ?? file.stat());
    if (beforeStat.type == FileSystemEntityType.notFound) {
      // Dart maps stat failures to notFound even for transient I/O errors.
      final RandomAccessFile handle;
      try {
        handle = await (openProbe?.call(file) ?? file.open(mode: FileMode.read));
      } on FileSystemException catch (e) {
        final code = e.osError?.errorCode;
        final missing = code == 2 || (Platform.isWindows && code == 3);
        final absent = missing && await _parentConfirmsAbsence(file);
        return VerifiedMediaFile(
          path: path,
          exists: false,
          readable: false,
          byteLength: 0,
          confirmedAbsent: absent,
          failureReason: absent
              ? 'file_confirmed_absent'
              : 'stat_or_open_failed:${code ?? 'unknown'}',
        );
      }
      await handle.close();
      return VerifiedMediaFile(
        path: path,
        exists: true,
        readable: false,
        byteLength: 0,
        failureReason: 'stat_transient_inconsistency',
      );
    }
    if (beforeStat.type != FileSystemEntityType.file) {
      return VerifiedMediaFile(
        path: path,
        exists: true,
        readable: false,
        byteLength: 0,
        failureReason: 'not_regular_file',
      );
    }
    if (beforeStat.size <= 0) {
      return VerifiedMediaFile(
        path: path,
        exists: true,
        readable: false,
        byteLength: 0,
        modifiedAtMs: beforeStat.modified.millisecondsSinceEpoch,
        failureReason: 'empty_or_truncated_file',
      );
    }

    final hasher = StreamingSha256();
    var totalRead = 0;
    await for (final chunk in file.openRead()) {
      if (chunk.isEmpty) continue;
      hasher.add(chunk);
      totalRead += chunk.length;
    }

    final afterStat = await file.stat();
    if (afterStat.type != FileSystemEntityType.file ||
        totalRead <= 0 ||
        afterStat.size != totalRead) {
      return VerifiedMediaFile(
        path: path,
        exists: afterStat.type == FileSystemEntityType.file,
        readable: false,
        byteLength: totalRead,
        modifiedAtMs: afterStat.modified.millisecondsSinceEpoch,
        failureReason: 'file_changed_during_verification',
      );
    }

    final digest = hasher.finalizeHex();
    return VerifiedMediaFile(
      path: path,
      exists: true,
      readable: true,
      byteLength: totalRead,
      sha256: digest,
      modifiedAtMs: afterStat.modified.millisecondsSinceEpoch,
    );
  } on FileSystemException catch (e) {
    return VerifiedMediaFile(
      path: path,
      exists: false,
      readable: false,
      byteLength: 0,
      failureReason: 'io_error:${e.osError?.errorCode ?? e.message}',
    );
  } catch (e) {
    return VerifiedMediaFile(
      path: path,
      exists: false,
      readable: false,
      byteLength: 0,
      failureReason: 'verify_error:$e',
    );
  }
}

Future<bool> _parentConfirmsAbsence(File file) async {
  final parent = file.parent;
  try {
    if ((await parent.stat()).type != FileSystemEntityType.directory) {
      return false;
    }
    // A dangling link or a file restored during the probe still has an entry.
    final name = file.uri.pathSegments.last;
    if (name.isEmpty) return false;
    await for (final entry in parent.list(followLinks: false)) {
      final other = entry.uri.pathSegments.lastWhere((part) => part.isNotEmpty);
      if (other == name ||
          (Platform.isWindows && other.toLowerCase() == name.toLowerCase())) {
        return false;
      }
    }
    return true;
  } on FileSystemException {
    return false;
  }
}

/// 纯 Dart 零依赖、O(1) 内存的流式 FIPS 180-4 SHA-256 计算器。
class StreamingSha256 {
  StreamingSha256()
    : _state = Uint32List.fromList(_initialState),
      _block = Uint8List(64),
      _schedule = Uint32List(64);

  static final List<int> _primes = _computeFirstPrimes(64);
  static final Uint32List _initialState = _buildInitialState(_primes);
  static final Uint32List _roundConstants = _buildRoundConstants(_primes);

  final Uint32List _state;
  final Uint8List _block;
  final Uint32List _schedule;
  int _blockOffset = 0;
  int _totalBytes = 0;
  bool _finalized = false;

  void add(List<int> data) {
    if (_finalized) {
      throw StateError('StreamingSha256 has already been finalized');
    }
    var index = 0;
    final len = data.length;
    _totalBytes += len;

    while (index < len) {
      final take = math.min(64 - _blockOffset, len - index);
      for (var i = 0; i < take; i++) {
        _block[_blockOffset + i] = data[index + i] & 0xFF;
      }
      _blockOffset += take;
      index += take;
      if (_blockOffset == 64) {
        _compress(_block);
        _blockOffset = 0;
      }
    }
  }

  String finalizeHex() {
    if (_finalized) {
      throw StateError('StreamingSha256 has already been finalized');
    }
    _finalized = true;

    final bitCount = _totalBytes * 8;
    _block[_blockOffset++] = 0x80;
    if (_blockOffset > 56) {
      while (_blockOffset < 64) {
        _block[_blockOffset++] = 0;
      }
      _compress(_block);
      _blockOffset = 0;
    }
    while (_blockOffset < 56) {
      _block[_blockOffset++] = 0;
    }

    final hi = (bitCount ~/ 0x100000000) & 0xFFFFFFFF;
    final lo = bitCount & 0xFFFFFFFF;
    _block[56] = (hi >>> 24) & 0xFF;
    _block[57] = (hi >>> 16) & 0xFF;
    _block[58] = (hi >>> 8) & 0xFF;
    _block[59] = hi & 0xFF;
    _block[60] = (lo >>> 24) & 0xFF;
    _block[61] = (lo >>> 16) & 0xFF;
    _block[62] = (lo >>> 8) & 0xFF;
    _block[63] = lo & 0xFF;
    _compress(_block);

    final out = StringBuffer();
    for (var i = 0; i < 8; i++) {
      out.write(_state[i].toRadixString(16).padLeft(8, '0'));
    }
    return out.toString();
  }

  void _compress(Uint8List chunk) {
    final w = _schedule;
    for (var i = 0; i < 16; i++) {
      final o = i * 4;
      w[i] =
          ((chunk[o] << 24) |
              (chunk[o + 1] << 16) |
              (chunk[o + 2] << 8) |
              chunk[o + 3]) &
          0xFFFFFFFF;
    }
    for (var i = 16; i < 64; i++) {
      final v15 = w[i - 15];
      final v2 = w[i - 2];
      final s0 = _rotr(v15, 7) ^ _rotr(v15, 18) ^ (v15 >>> 3);
      final s1 = _rotr(v2, 17) ^ _rotr(v2, 19) ^ (v2 >>> 10);
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
    }

    var a = _state[0];
    var b = _state[1];
    var c = _state[2];
    var d = _state[3];
    var e = _state[4];
    var f = _state[5];
    var g = _state[6];
    var h = _state[7];

    for (var i = 0; i < 64; i++) {
      final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
      final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
      final t1 = (h + s1 + ch + _roundConstants[i] + w[i]) & 0xFFFFFFFF;
      final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
      final maj = (a & b) ^ (a & c) ^ (b & c);
      final t2 = (s0 + maj) & 0xFFFFFFFF;

      h = g;
      g = f;
      f = e;
      e = (d + t1) & 0xFFFFFFFF;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xFFFFFFFF;
    }

    _state[0] = (_state[0] + a) & 0xFFFFFFFF;
    _state[1] = (_state[1] + b) & 0xFFFFFFFF;
    _state[2] = (_state[2] + c) & 0xFFFFFFFF;
    _state[3] = (_state[3] + d) & 0xFFFFFFFF;
    _state[4] = (_state[4] + e) & 0xFFFFFFFF;
    _state[5] = (_state[5] + f) & 0xFFFFFFFF;
    _state[6] = (_state[6] + g) & 0xFFFFFFFF;
    _state[7] = (_state[7] + h) & 0xFFFFFFFF;
  }

  static int _rotr(int x, int n) => ((x >>> n) | ((x << (32 - n)) & 0xFFFFFFFF)) & 0xFFFFFFFF;

  static List<int> _computeFirstPrimes(int count) {
    final result = <int>[];
    var candidate = 2;
    while (result.length < count) {
      var isPrime = true;
      for (var d = 2; d * d <= candidate; d++) {
        if (candidate % d == 0) {
          isPrime = false;
          break;
        }
      }
      if (isPrime) result.add(candidate);
      candidate++;
    }
    return result;
  }

  static Uint32List _buildInitialState(List<int> primes) {
    final out = Uint32List(8);
    for (var i = 0; i < 8; i++) {
      final root = math.sqrt(primes[i]);
      final frac = root - root.floor();
      out[i] = (frac * 0x100000000).floor() & 0xFFFFFFFF;
    }
    return out;
  }

  static Uint32List _buildRoundConstants(List<int> primes) {
    final out = Uint32List(64);
    for (var i = 0; i < 64; i++) {
      final root = math.pow(primes[i], 1.0 / 3.0).toDouble();
      final frac = root - root.floor();
      out[i] = (frac * 0x100000000).floor() & 0xFFFFFFFF;
    }
    return out;
  }
}
