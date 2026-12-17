import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/settings/settings_storage_slim_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const digest =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
PhotoItem photo(String id) => PhotoItem(
  id: id,
  assetPath: '/user_photos/$id.jpg',
  timeLabel: '12:00',
  caption: id,
  aspectHint: 'square',
  sha256: digest,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hidden photos never enter public duplicate analysis', () {
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    library.createAlbum(
      title: 'album',
      initialPhotos: [photo('visible'), photo('hidden')],
    );
    library.setHiddenSearchIds(['hidden']);
    final records = DuplicatePhotoMergeService.collectPublicScanRecords(
      libraryStore: library,
      interactionStore: interactions,
    );
    expect(records.map((r) => r.photoId), ['visible']);
  });

  test('a group withdrawn after analysis is not verified or merged', () async {
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    library.createAlbum(
      title: 'album',
      initialPhotos: [photo('one'), photo('two')],
    );
    final snapshot = await DuplicatePhotoMergeService.instance.analyzeLibrary(
      libraryStore: library,
      interactionStore: interactions,
    );
    expect(snapshot.duplicateGroups, hasLength(1));
    library.setHiddenSearchIds(['two']);
    expect(
      () => DuplicatePhotoMergeService.buildMergePlan(
        group: snapshot.duplicateGroups.single,
        libraryStore: library,
      ),
      throwsStateError,
    );
    var verified = false;
    var committed = false;
    final result = await DuplicatePhotoMergeService.instance.mergeGroup(
      group: snapshot.duplicateGroups.single,
      libraryStore: library,
      interactionStore: interactions,
      fileVerifier: (path) async {
        verified = true;
        return VerifiedMediaFile(
          path: path,
          exists: false,
          readable: false,
          byteLength: 0,
        );
      },
      commitLibraryRewrite: (_) async {
        committed = true;
        return const DuplicateLibraryCommitOutcome(committed: true);
      },
    );
    expect(result.abortedDriftCount, 1);
    expect(verified, isFalse);
    expect(committed, isFalse);
    expect(library.albums.single.photos, hasLength(2));
  });

  test(
    'unrelated hidden same-digest item does not join or block visible group',
    () async {
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      library.createAlbum(
        title: 'album',
        initialPhotos: [photo('one'), photo('two'), photo('hidden')],
      );
      library.setHiddenSearchIds(['hidden']);
      final snapshot = await DuplicatePhotoMergeService.instance.analyzeLibrary(
        libraryStore: library,
        interactionStore: interactions,
      );
      final group = snapshot.duplicateGroups.single;
      expect(group.items.map((p) => p.photoId).toSet(), {'one', 'two'});
      var verified = 0;
      final result = await DuplicatePhotoMergeService.instance.mergeGroup(
        group: group,
        libraryStore: library,
        interactionStore: interactions,
        fileVerifier: (path) async {
          verified++;
          return VerifiedMediaFile(
            path: path,
            exists: false,
            readable: false,
            byteLength: 0,
          );
        },
        commitLibraryRewrite: (_) async =>
            const DuplicateLibraryCommitOutcome(committed: true),
      );
      expect(result.abortedDriftCount, 0);
      expect(result.skippedInvalidCanonicalCount, 1);
      expect(verified, 2);
    },
  );

  testWidgets('open storage results remove a newly hidden photo', (
    tester,
  ) async {
    final library = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(library.dispose);
    addTearDown(interactions.dispose);
    library.createAlbum(
      title: 'album',
      initialPhotos: [photo('hidden'), photo('visible')],
    );
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      ambientTintEnabled: false,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsStorageSlimSheet(
            theme: theme,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('storage_slim_dup_group_0')), findsOneWidget);
    library.setHiddenSearchIds(['hidden']);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('storage_slim_dup_group_0')), findsNothing);
  });
}
