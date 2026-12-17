import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const ritualsChannel = MethodChannel('qa/rituals');
  const coupleChannel = MethodChannel('qa/couple');
  const libraryChannel = MethodChannel('couple_photo_prototype/storage');
  tearDown(() {
    messenger.setMockMethodCallHandler(ritualsChannel, null);
    messenger.setMockMethodCallHandler(coupleChannel, null);
    messenger.setMockMethodCallHandler(libraryChannel, null);
  });
  test('delete guard rejects corrupt rituals and failed couple loads', () async {
    messenger.setMockMethodCallHandler(libraryChannel, (call) async {
      if (call.method == 'readDetailed') return {'ok': true, 'exists': false};
      return null;
    });
    messenger.setMockMethodCallHandler(ritualsChannel, (call) async {
      if (call.method == 'readDetailed') return {'ok': true, 'exists': true, 'content': '{broken'};
      return null;
    });
    var failCouple = false;
    messenger.setMockMethodCallHandler(coupleChannel, (call) async {
      if (call.method == 'loadCoupleSpaceSnapshot' && failCouple) throw PlatformException(code: 'io_error');
      return <String, Object>{};
    });
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final rituals = RitualsStore(storageChannel: ritualsChannel);
    final couple = CoupleSpaceStore(syncChannel: coupleChannel);
    addTearDown(library.dispose);
    addTearDown(rituals.dispose);
    addTearDown(couple.dispose);
    await library.load();
    await rituals.load();
    await couple.load();
    expect(library.isLoaded, isTrue);
    expect(rituals.isLoadCorrupted, isTrue);
    expect(couple.loadFailed, isFalse);
    expect(MediaReferenceGuard(library, rituals, couple).canDeleteLocal('/private/user_photos/unused.jpg'), isFalse);
    failCouple = true;
    await couple.load();
    expect(couple.loadFailed, isTrue);
    messenger.setMockMethodCallHandler(ritualsChannel, (call) async => {'ok': true, 'exists': false});
    final freshRituals = RitualsStore(storageChannel: ritualsChannel);
    addTearDown(freshRituals.dispose);
    await freshRituals.load();
    expect(freshRituals.isLoadCorrupted, isFalse);
    expect(MediaReferenceGuard(library, freshRituals, couple).canDeleteLocal('/private/user_photos/unused.jpg'), isFalse);
    failCouple = false;
    await couple.load();
    final healthyGuard = MediaReferenceGuard(library, freshRituals, couple);
    expect(healthyGuard.canDeleteLocal('/private/user_photos/unused.jpg'), isTrue);
    await freshRituals.enterStorageFreeze();
    expect(healthyGuard.canDeleteLocal('/private/user_photos/unused.jpg'), isFalse);
    freshRituals.exitStorageFreeze();
    messenger.setMockMethodCallHandler(ritualsChannel, (call) async => {'ok': false});
    final failedRituals = RitualsStore(storageChannel: ritualsChannel);
    addTearDown(failedRituals.dispose);
    await failedRituals.load();
    expect(failedRituals.isLoadCorrupted, isTrue);
    expect(MediaReferenceGuard(library, failedRituals, couple).canDeleteLocal('/private/user_photos/unused.jpg'), isFalse);
  });
}
