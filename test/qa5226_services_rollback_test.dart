import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/duplicate_storage_models.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/duplicate_photo_merge_verifier.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  test('failed duplicate commit keeps all capture and tag fields after a concurrent edit', () async {
    var failWrites = false;
    var injected = false;
    final files = <String, String>{};
    late AlbumLibraryStore library;
    late String albumId;
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = (call.arguments as Map?) ?? {};
      final name = args['fileName'] as String? ?? '';
      if (call.method == 'read') return files[name];
      if (call.method == 'readDetailed') return {'ok': true, 'exists': files.containsKey(name), 'content': files[name]};
      if (call.method == 'write' || call.method == 'writeDetailed') {
        if (failWrites && name == 'library_state.json') {
          if (!injected) {
            injected = true;
            library.updatePhotoMeta(albumId: albumId, photoId: 'photo', caption: 'edited');
          }
          return call.method == 'writeDetailed' ? {'ok': false} : false;
        }
        files[name] = args['content'] as String? ?? '';
        return call.method == 'writeDetailed' ? {'ok': true} : true;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    library = AlbumLibraryStore(useDetailedStorage: false);
    addTearDown(library.dispose);
    await library.load();
    const originalDate = (dateLabel: '2020.01.01', timeLabel: '10:00', takenAtMs: 1577862000000, takenTimeSource: 'exif');
    const originalCity = (location: 'old', resolvedCity: 'old city', resolvedProvince: 'old province');
    final photo = PhotoItem(id: 'photo', assetPath: '/private/user_photos/old.jpg', timeLabel: '10:00', caption: 'before', aspectHint: 'portrait', sha256: 'a' * 64, originalDate: originalDate, originalCity: originalCity, capturedUtcOffsetMinutes: 480, customTags: const ['custom'], fineTags: const ['fine']);
    final album = library.createAlbum(title: 'album', initialPhotos: [photo]);
    albumId = album.albumId;
    await library.flushChanges();
    final plan = DuplicateAlbumRewritePlan(mergeOpId: 'test', sha256: 'a' * 64, canonicalAssetPath: '/private/user_photos/new.jpg', candidateRedundantPaths: const {}, albumRewrites: [DuplicatePerAlbumRewrite(albumId: albumId, survivorPhotoId: photo.id, removedPhotoIds: const [])]);
    library.setHiddenSearchIds([photo.id]);
    expect(
      () => library.verifyDuplicatePhotoMergePlanReady(plan),
      throwsA(isA<DuplicateMergeDriftException>()),
    );
    library.setHiddenSearchIds(const []);
    failWrites = true;
    await expectLater(library.applyDuplicatePhotoMergePlan(plan), throwsA(isA<StateError>()));
    final rolledBack = library.albumById(albumId)!.photos.single;
    expect(rolledBack.assetPath, photo.assetPath);
    expect(rolledBack.caption, 'edited');
    expect(rolledBack.originalDate, originalDate);
    expect(rolledBack.originalCity, originalCity);
    expect(rolledBack.capturedUtcOffsetMinutes, 480);
    expect(rolledBack.customTags, ['custom']);
    expect(rolledBack.fineTags, ['fine']);
  });
}
