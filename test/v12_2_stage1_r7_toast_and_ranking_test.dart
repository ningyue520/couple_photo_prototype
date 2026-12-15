import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/settings/settings_storage_slim_sheet.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('absent copies are not described as protected', () {
    final message = buildDuplicateMergeToastMessage(
      const DuplicateMergeResult(
        mergedGroupCount: 1,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 1,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 0,
        protectedSkippedFileCount: 0,
        alreadyAbsentFileCount: 1,
        failedPhysicalDeleteCount: 0,
        reclaimedBytes: 0,
        deletionExecuted: true,
      ),
    );
    expect(message, '已合并 1 组重复记录，互动已全部保留（1 个副本此前已不存在）');
    expect(message, isNot(contains('仍受引用保护已保留')));
  });

  test('mixed results report measured bytes and each distinct outcome', () {
    final message = buildDuplicateMergeToastMessage(
      const DuplicateMergeResult(
        mergedGroupCount: 6,
        skippedAlreadyMergedCount: 0,
        convergedCrossAlbumPhotoCount: 6,
        removedSameAlbumPhotoCount: 0,
        deletedPhysicalFileCount: 2,
        protectedSkippedFileCount: 3,
        alreadyAbsentFileCount: 4,
        failedPhysicalDeleteCount: 5,
        reclaimedBytes: 2048,
        estimatedReclaimableBytes: 999999,
        abortedDriftCount: 1,
        deletionExecuted: true,
      ),
    );
    expect(
      message,
      '已合并 6 组，清理 2 个副本，释放 2.0 KB（3 个仍受引用保护已保留，4 个副本此前已不存在，5 个副本清理失败已保留保护，1 组因图库或互动有变动已中止）',
    );
  });

  testWidgets('only estimated album totals carry the approximation marker', (
    tester,
  ) async {
    const storage = MethodChannel('couple_photo_prototype/storage');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'readDetailed' || call.method == 'writeDetailed') {
        return {'ok': true};
      }
      if (call.method == 'write') return true;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    addTearDown(lib.dispose);
    addTearDown(mem.dispose);
    await lib.load();
    await mem.load();
    for (final id in ['estimated', 'measured']) {
      lib.createAlbum(
        title: id,
        initialPhotos: [
          PhotoItem(
            id: id,
            assetPath: '/user_photos/$id.jpg',
            timeLabel: '11:10',
            dateLabel: '2026.01.01',
            caption: id,
            aspectHint: 'portrait',
            createdAtMs: 100,
            fileSizeBytes: id == 'measured' ? 1024 : null,
          ),
        ],
      );
    }
    await lib.flushChanges();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(),
        home: Scaffold(
          body: SettingsStorageSlimSheet(
            theme: AdaptivePhotoTheme.fromGalleryTheme(
              themeId: GalleryThemeId.warmPaper,
            ),
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    const note = '部分未实测项按估值计入（标“约”）';
    expect(find.text(note), findsNothing);
    await tester.tap(find.byKey(const Key('storage_slim_tab_albums')));
    await tester.pumpAndSettle();
    expect(find.text(note), findsOneWidget);
    for (final pair in [(1, '约 1.6 MB'), (2, '1.0 KB')]) {
      final row = find.byKey(Key('storage_slim_album_rank_${pair.$1}'));
      await tester.ensureVisible(row);
      expect(
        find.descendant(of: row, matching: find.text(pair.$2)),
        findsOneWidget,
      );
    }
    expect(tester.takeException(), isNull);
  });
}
