import 'package:flutter_test/flutter_test.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';

void main() {
  test('category sizes retain known zero and reject incomplete values', () {
    final report = StorageHealthReport.fromMap(<Object?, Object?>{
      'categoryProtectedMediaBytes': 72,
      'categoryThumbnailBytes': 0,
      'categorySharedMediaBytes': -1,
      'categorySyncStagingBytes': '100',
    });
    expect(report.categoryProtectedMediaBytes, 72);
    expect(report.categoryThumbnailBytes, 0);
    expect(report.categorySharedMediaBytes, isNull);
    expect(report.categorySyncStagingBytes, isNull);
  });

  test('legacy or unavailable reports never present unknown as zero', () {
    final legacy = StorageHealthReport.fromMap(<Object?, Object?>{
      'photoBytes': 100,
      'thumbCacheBytes': 50,
      'thumbPyramidBytes': 20,
    });
    expect(legacy.categoryProtectedMediaBytes, isNull);
    expect(legacy.categoryThumbnailBytes, isNull);
    expect(StorageHealthReport.empty.categorySyncStagingBytes, isNull);
  });
}
