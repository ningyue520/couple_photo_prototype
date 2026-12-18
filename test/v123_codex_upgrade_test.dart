import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const channel = MethodChannel('couple_photo_prototype/storage');

// Snapshot shapes from 3cadad9, 4879244, 42ac74e and 285313b share schema 3.
String snapshot(String release) => jsonEncode({
  'schemaVersion': 3,
  'coupleLabel': 'A & B',
  'albums': [
    {
      'albumId': 'trip',
      'title': 'Trip',
      'date': '2024.02.29',
      'coverPhotoId': 'live',
      'photos': [
        {
          'id': 'live',
          'assetPath': '/private/live.jpg',
          'caption': '纪念日',
          'createdAtMs': 1709164800000,
          'takenAtMs': 1709164800000,
          'mediaType': 'motion_photo',
          'motionVideoPath': '/private/live.mp4',
          'primaryAuraHex': '#112233',
          'secondaryAuraHex': '#223344',
          'highlightAuraHex': '#334455',
          'isLightTone': false,
          if (release == '12.2') ...{
            'capturedUtcOffsetMinutes': 480,
            'customTags': ['trip'],
          },
        },
      ],
    },
  ],
  if (release == '12.1' || release == '12.2')
    'dismissedSmartClusterIds': ['old-cluster'],
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final release in ['11.8', '12.0', '12.1', '12.2']) {
    test('$release snapshot survives an edit and cold reload', () async {
      var disk = snapshot(release);
      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        expect(args['fileName'], 'library_state.json');
        if (call.method == 'readDetailed') {
          return {'ok': true, 'exists': true, 'content': disk};
        }
        if (call.method == 'writeDetailed' || call.method == 'write') {
          disk = args['content'] as String;
          return call.method == 'write' ? true : {'ok': true};
        }
        fail('Unexpected method ${call.method}');
      });
      final store = AlbumLibraryStore(useDetailedStorage: true);
      await store.load();
      store.updateAlbum(albumId: 'trip', title: 'Revisited');
      await store.flushChanges();
      store.dispose();
      final next = AlbumLibraryStore(useDetailedStorage: true);
      addTearDown(next.dispose);
      await next.load();
      final album = next.albums.single;
      expect(album.title, 'Revisited');
      expect(album.coverPhotoId, 'live');
      final photo = album.photos.single;
      expect(photo.id, album.coverPhotoId);
      expect(photo.caption, '纪念日');
      expect(photo.assetPath, '/private/live.jpg');
      expect(photo.motionVideoPath, '/private/live.mp4');
      expect(photo.isLivePhoto, isTrue);
      expect(photo.capturedUtcOffsetMinutes, release == '12.2' ? 480 : null);
      expect(photo.customTags, release == '12.2' ? ['trip'] : isEmpty);
      expect(
        next.dismissedSmartClusterIds.contains('old-cluster'),
        release == '12.1' || release == '12.2',
      );
    });
  }

  test('existing snapshot without bytes blocks writes until retry', () async {
    var missingContent = true;
    var writes = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'readDetailed') {
        return {
          'ok': true,
          'exists': true,
          if (!missingContent) 'content': snapshot('12.2'),
        };
      }
      writes++;
      return true;
    });
    final store = AlbumLibraryStore(useDetailedStorage: true);
    addTearDown(store.dispose);
    await expectLater(store.load(), throwsA(isA<StorageReadException>()));
    expect(store.loadFailed, isTrue);
    expect(writes, 0);
    missingContent = false;
    await store.load();
    expect(store.albums.single.photos.single.id, 'live');
  });

  test(
    'unreadable interactions block checkpoints and preserve favorites on retry',
    () async {
      var retry = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'readMemoryDeltas') return {'ok': true, 'lines': []};
        expect(call.method, 'readDetailed');
        return {
          'ok': true,
          'exists': true,
          'content': retry ? '{"favoritePhotoIds":["live"]}' : 12,
        };
      });
      final store = MemoryInteractionStore(useDetailedStorage: true);
      addTearDown(store.dispose);
      await expectLater(store.load(), throwsFormatException);
      expect(store.hasUnpersistedChanges, isTrue);
      retry = true;
      await store.load();
      expect(store.isFavorite('live'), isTrue);
    },
  );
}
