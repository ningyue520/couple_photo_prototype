import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/rituals_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/smart_trip_cluster_service.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/sync_transfer_queue_models.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

PhotoItem photo(String id, DateTime takenAt, {String caption = '', String? path}) {
  return PhotoItem(
    id: id,
    assetPath: path ?? '/data/files/user_photos/$id.photo',
    aspectHint: 'landscape',
    caption: caption,
    location: '杭州西湖',
    dateLabel: '${takenAt.year}.05.03',
    timeLabel: '10:15',
    takenAtMs: takenAt.millisecondsSinceEpoch,
    createdAtMs: takenAt.millisecondsSinceEpoch,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  setUp(() => messenger.setMockMethodCallHandler(storage, (call) async {
    return call.method == 'read' ? null : true;
  }));
  tearDown(() => messenger.setMockMethodCallHandler(storage, null));

  test('F-03 clusters a recent trip across albums and respects dismissals', () async {
    final library = AlbumLibraryStore();
    addTearDown(library.dispose);
    await library.load();
    final recent = DateTime(2026, 5, 3, 10, 15);
    final old = DateTime(2025, 5, 3, 10, 15);
    for (final album in <String>['a', 'b']) {
      library.createAlbum(title: album, initialPhotos: <PhotoItem>[
        for (var i = 0; i < 3; i++) photo('$album$i', recent.add(Duration(minutes: i))),
        for (var i = 0; i < 3; i++) photo('${album}old$i', old),
        photo('${album}hidden', recent, path: '/data/files/private_vault/$album.wyv'),
      ]);
    }
    final now = DateTime(2026, 5, 4);
    final result = SmartTripClusterService.detectTopSuggestion(libraryStore: library, now: now)!;
    expect(result.photoCount, 6);
    expect(result.headline, contains('杭州西湖'));
    expect(SmartTripClusterService.buildClonedPhotosForNewAlbum(result.entries, albumSeed: result.clusterId)
        .map((entry) => entry.assetPath), unorderedEquals(result.entries.map((e) => e.photo.assetPath)));
    library.dismissSmartCluster(result.clusterId);
    expect(SmartTripClusterService.detectTopSuggestion(
      libraryStore: library, now: now, dismissedClusterIds: library.dismissedSmartClusterIds,
    ), isNull);
  });

  test('F-04 substitutes independent search tokens across date and note metadata', () async {
    final library = AlbumLibraryStore();
    addTearDown(library.dispose);
    await library.load();
    library.createAlbum(title: '旅行', initialPhotos: <PhotoItem>[
      photo('cat', DateTime(2025, 5, 3), caption: '猫在海边'),
      photo('cat_without_note', DateTime(2026, 5, 3), caption: '猫在海边'),
      photo('city', DateTime(2025, 5, 3), caption: '灯会'),
    ]);
    expect(library.searchPhotos('海边 2025').map((hit) => hit.entry.photo.id), ['cat']);
    final hits = library.searchPhotos('猫 悄悄话', userWhispersFor: (item) => <WhisperNote>[
      if (item.id == 'cat' || item.id == 'city')
        const WhisperNote(author: 'TA', text: '今天很开心', timeLabel: ''),
    ]);
    expect(hits.map((hit) => hit.entry.photo.id), ['cat']);
  });

  test('F-05 records retry attempts and waits for confirmed resume progress', () {
    final queue = SyncTransferQueueTracker();
    addTearDown(queue.dispose);
    void start() => queue.markTransferring(
      itemKey: 'photo', photoId: 'photo', albumId: 'album', displayTitle: '照片',
      tier: SyncBlobTier.original, direction: SyncTransferDirection.upload, totalBytes: 1000,
    );
    start();
    queue.updateByteProgress(itemKey: 'photo', transferredBytes: 400);
    queue.markFailed(itemKey: 'photo', reason: 'Connection lost');
    expect(queue.notifier.value.failedCount, 1);
    start();
    expect(queue.notifier.value.items.single.attemptCount, 2);
    expect(queue.notifier.value.items.single.resumedFromBytes, 0);
    queue.updateByteProgress(itemKey: 'photo', transferredBytes: 300, resumedFromBytes: 300);
    expect(queue.notifier.value.items.single.resumedFromBytes, 300);
    queue.markCompleted(itemKey: 'photo', bytesTransferred: 1000);
    expect(queue.notifier.value.failedCount, 0);
  });

  test('F-07 sync delivery is recipient-only and follows shared-photo visibility', () {
    final engine = CoupleSyncMergeEngine();
    void apply(SyncOpType type, String id, Map<String, Object?> payload, int counter) {
      engine.applyOp(SyncOp(
        opId: 'op_$counter', spaceId: 'space', authorMemberId: 'partner', deviceId: 'phone',
        hlc: HlcTimestamp(physicalMs: 100 + counter, logicalCounter: 0, deviceId: 'phone'),
        type: type, entityId: id, payload: payload,
      ));
    }
    apply(SyncOpType.albumMetaUpdate, 'trip', {'title': 'Trip', 'albumId': 'trip'}, 1);
    apply(SyncOpType.photoUpsert, 'photo', {'albumId': 'trip', 'photoId': 'photo'}, 2);
    apply(SyncOpType.diaryAppend, 'delivery', {'albumId': 'trip', 'photoId': 'photo', 'text': '想你', 'widgetDelivery': true}, 3);
    expect(engine.latestWidgetDelivery(fromMemberId: 'partner', viewerMemberId: 'me')?.text, '想你');
    expect(engine.latestWidgetDelivery(fromMemberId: 'me', viewerMemberId: 'partner'), isNull);
    apply(SyncOpType.diaryAppend, 'oversize', {
      'albumId': 'trip', 'photoId': 'photo', 'text': '想' * 16, 'widgetDelivery': true,
    }, 4);
    expect(engine.latestWidgetDelivery(fromMemberId: 'partner', viewerMemberId: 'me')?.entryId, 'delivery');
    final saved = engine.diaryEntryById('delivery')!;
    expect(ExchangeDiaryEntry.fromJson(saved.toJson()), saved);
  });

  test('F-07 desktop snapshot keeps the note behind the text-only setting', () async {
    final library = AlbumLibraryStore();
    final rituals = RitualsStore();
    addTearDown(library.dispose);
    addTearDown(rituals.dispose);
    await library.load();
    final album = library.createAlbum(title: 'Trip', initialPhotos: [photo('delivery', DateTime(2026, 5, 3))]);
    rituals.widgetDeliveryProvider = () => (albumId: album.albumId, photoIds: {'delivery'}, note: '到家了');
    final photos = rituals.buildWidgetSnapshot(library)['photos'] as List;
    expect(photos.first, containsPair('widgetDelivery', true));
    expect(photos.first, containsPair('caption', '到家了'));
    expect((rituals.buildWidgetSnapshot(library, hiddenPhotoIds: {'delivery'})['photos'] as List)
        .whereType<Map>().any((item) => item['widgetDelivery'] == true), isFalse);
    await rituals.updateWidgetPreference(const WidgetPreference(privacyTextOnly: true));
    expect(rituals.buildWidgetSnapshot(library)['photos'], isEmpty);
  });

  test('F-08 native receive channel forwards an invitation and reports integrity failure', () async {
    const channel = MethodChannel('test/m4_migration');
    final service = BackupArchiveService(channel: channel);
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'receiveLanMigration');
      expect(call.arguments, {'invitation': 'wym1:test'});
      return {'status': 'failure', 'errorCode': 'checksum_mismatch'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final result = await service.receiveLanMigration('wym1:test');
    expect(result.status, BackupOpStatus.failure);
    expect(result.errorCode, 'checksum_mismatch');
  });
}
