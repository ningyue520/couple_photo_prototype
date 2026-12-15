import 'dart:io';

import 'package:couple_photo_prototype/services/duplicate_photo_merge_verifier.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory parent;
  late File media;

  setUp(() async {
    parent = await Directory.systemTemp.createTemp('r2_verifier_');
    media = File.fromUri(parent.uri.resolve('motion.mp4'));
  });
  tearDown(() => parent.delete(recursive: true));

  Future<FileStat> missingStat(File _) =>
      File.fromUri(parent.uri.resolve('missing')).stat();

  Future<VerifiedMediaFile> failedOpen(int? code) =>
      defaultLocalMediaFileVerifier(
        media.path,
        initialStat: missingStat,
        openProbe: (file) async => throw FileSystemException(
          'injected',
          file.path,
          code == null ? null : OSError('injected', code),
        ),
      );

  void expectFailure(
    VerifiedMediaFile result,
    String reason, {
    bool exists = false,
    bool absent = false,
  }) {
    expect(result.exists, exists);
    expect(result.confirmedAbsent, absent);
    expect(result.readable, isFalse);
    expect(result.failureReason, reason);
    expect(result.isHealthy, isFalse);
  }

  for (final code in [13, 1, 5, 16, 24, 999, null]) {
    test('notFound and open error $code remain uncertain', () async {
      expectFailure(
        await failedOpen(code),
        'stat_or_open_failed:${code ?? 'unknown'}',
      );
    });
  }

  test('a missing file with a readable parent is confirmed absent', () async {
    expectFailure(
      await defaultLocalMediaFileVerifier(media.path),
      'file_confirmed_absent',
      absent: true,
    );
    expectFailure(await failedOpen(2), 'file_confirmed_absent', absent: true);
  });

  test('only Windows accepts error 3 with a readable parent', () async {
    expectFailure(
      await failedOpen(3),
      Platform.isWindows ? 'file_confirmed_absent' : 'stat_or_open_failed:3',
      absent: Platform.isWindows,
    );
  });

  test('a missing parent cannot corroborate error 2', () async {
    media = File.fromUri(parent.uri.resolve('missing/motion.mp4'));
    expectFailure(await failedOpen(2), 'stat_or_open_failed:2');
  });

  test('a restored directory entry contradicts error 2', () async {
    await media.writeAsString('restored');
    expectFailure(await failedOpen(2), 'stat_or_open_failed:2');
  });

  test('a successful open after notFound closes the probe handle', () async {
    await media.writeAsString('restored');
    late RandomAccessFile handle;
    final result = await defaultLocalMediaFileVerifier(
      media.path,
      initialStat: missingStat,
      openProbe: (file) async => handle = await file.open(),
    );
    expectFailure(result, 'stat_transient_inconsistency', exists: true);
    await expectLater(handle.position(), throwsA(isA<FileSystemException>()));
  });

  test('a directory is present but not a regular file', () async {
    final result = await defaultLocalMediaFileVerifier(parent.path);
    expectFailure(result, 'not_regular_file', exists: true);
  });
}
