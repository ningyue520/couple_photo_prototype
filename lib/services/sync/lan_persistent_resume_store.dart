import 'dart:convert';

import 'package:flutter/services.dart';

import '../../utils/scroll_aware_io_scheduler.dart';
import 'couple_sync_protocol.dart';

/// A different peer, ciphertext or part geometry must never reuse a prefix.
class LanPersistentResumeStore {
  const LanPersistentResumeStore(this.channel);
  final MethodChannel channel;

  static const enabled = true;
  static const useDirectStagedFileCommit = true;

  Future<void> prune() => channel.invokeMethod<void>('pruneExpiredSyncStaging');

  Future<({int bytes, Uint8List? data, String? path})> process(
    String peer,
    Map<Object?, Object?> frame, {
    bool append = false,
    bool finish = false,
    ({int keyVersion, String? photoHash})? commit,
  }) async {
    final hash = frame['blobHash'];
    final cipher = frame['cipherSha256'];
    final width = frame['chunkBytes'];
    final total = frame['totalBytes'];
    final parts = frame['totalParts'];
    final tier = frame['tier'];
    final index = frame['partIndex'];
    if (hash is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(hash) ||
        cipher is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(cipher) ||
        width is! int ||
        width <= 0 ||
        total is! int ||
        total < 28 ||
        total > (tier == 'motion' ? 33 : 32) * 1024 * 1024 ||
        width > total ||
        parts is! int ||
        parts < 1 ||
        parts > 128 ||
        (total + width - 1) ~/ width != parts ||
        (tier != 'original' && tier != 'thumbnail' && tier != 'motion') ||
        (append && (index is! int || index < 0 || index >= parts))) {
      throw const FormatException('Invalid staging descriptor');
    }
    final scope = SyncCryptoHelper.sha256Hex(
      jsonEncode([frame['spaceId'], peer, cipher, width, total]),
    );
    final result = await channel.invokeMapMethod<String, Object?>(
      commit != null
          ? 'commitAndDecryptStagedBlob'
          : append
          ? 'appendSyncStagingChunk'
          : 'querySyncStagingContiguousBytes',
      {
        if (commit != null) ...{
          'yieldIo': ScrollAwareIoScheduler.instance.isBusy,
          'stagingId': '${scope}_${hash}_$tier',
          'peerId': peer,
          'spaceId': frame['spaceId'],
          'keyVersion': commit.keyVersion,
          'tier': tier,
          'blobHash': hash,
          'photoHash': ?commit.photoHash,
        } else
          'key': '${scope}_${hash}_$tier',
        'chunkBytes': width,
        'totalBytes': total,
        'cipherSha256': cipher,
        'finish': finish,
        if (append) ...{
          'partIndex': index,
          'data': base64Decode(frame['chunkB64'] as String),
        },
      },
    );
    final bytes = result?['bytes'];
    if (bytes is! int ||
        bytes < 0 ||
        bytes > total ||
        (bytes != total && bytes % width != 0)) {
      throw const FormatException('Invalid persistent offset');
    }
    return (
      bytes: bytes,
      data: result?['data'] as Uint8List?,
      path: result?['path'] as String?,
    );
  }
}
