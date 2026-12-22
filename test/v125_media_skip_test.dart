import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('couple_photo_prototype/media');

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('passes batch metadata and decodes mixed skips and failures', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      expect(args['sourceIndices'], [4, 7]);
      expect(args['operationId'], 'bfc0505c-aed4-4ed3-8581-c3e47c67a606');
      expect(args['exactSkipCandidates'], hasLength(1));
      return {
        'operationId': args['operationId'],
        'batchId': 'batch1',
        'chunkIndex': 2,
        'attemptId': 1,
        'sourceIndices': [4, 7],
        'status': 'partial',
        'items': [
          {
            'index': 0,
            'skipped': true,
            'matchedPhotoId': 'photo1',
            'skipCleanupState': 'staged_cleaned',
            'matchedOriginalPath': '/private/photo',
            'matchedOriginalSha256': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
          },
          {'index': 1, 'errorCode': 'permission_denied'},
        ],
      };
    });
    final result = await MediaImportService.instance.importUrisDetailed(
      ['content://test/one', 'content://test/two'],
      operationId: 'bfc0505c-aed4-4ed3-8581-c3e47c67a606',
      batchId: 'batch1',
      chunkIndex: 2,
      attemptId: 1,
      sourceIndices: [4, 7],
      exactSkipCandidates: [
        {'sha256': 'a' * 64, 'path': '/private/photo', 'photoId': 'photo1'},
      ],
    );
    expect(result.status, MediaImportStatus.partial);
    expect(result.skippedItems.single.index, 0);
    expect(result.skippedItems.single.matchedPhotoId, 'photo1');
    expect(result.skippedItems.single.originalPath, '/private/photo');
    expect(result.skippedItems.single.originalSha256, 'a' * 64);
    expect(result.failedItems, {1: 'permission_denied'});
    expect(result.sourceIndices, [4, 7]);
  });

  test('rejects a skip without a confirmed cleanup state', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'operationId': 'op',
        'status': 'success',
        'items': [
          {'index': 0, 'skipped': true, 'matchedPhotoId': 'photo1'},
        ],
      },
    );
    final result = await MediaImportService.instance.importUrisDetailed([
      'content://test/one',
    ]);
    expect(result.status, MediaImportStatus.failure);
    expect(result.skippedCount, 0);
  });
}
