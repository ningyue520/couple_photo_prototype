import 'dart:async';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const channel = MethodChannel('couple_photo_prototype/media');
const storage = MethodChannel('couple_photo_prototype/storage');
const progressChannel = EventChannel('couple_photo_prototype/media_progress');
const record = <String, Object>{
  'path': '/private/photo.jpg',
  'width': 20,
  'height': 30,
  'aspectHint': 'portrait',
  'dateLabel': '2026.12.02',
  'timeLabel': '12:00',
  'createdAtMs': 42,
};

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final service = MediaImportService.instance;

  test('queued book saves recheck access and retire the page callback', () async {
    var allowed = true;
    late String name;
    Future<bool> check() async {
      const codec = StandardMethodCodec();
      final message = codec.encodeMethodCall(const MethodCall('canPublish'));
      var accepted = false;
      await messenger.handlePlatformMessage(name, message, (reply) {
        accepted = reply != null && codec.decodeEnvelope(reply) == true;
      });
      return accepted;
    }

    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      expect(args['requirePreauthorized'], true);
      name = args['publicationChannel'] as String;
      expect(await check(), isTrue);
      allowed = false;
      return {'ok': await check()};
    });
    final response = await service.saveFileToGallery(
      '/private/page.png',
      requirePreauthorized: true,
      canPublish: () => allowed,
    );
    expect(response.ok, isFalse);
    allowed = true;
    expect(await check(), isFalse);
  });

  test('a guarded page cannot enqueue without its selection check', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => fail('queued'));
    final response = await service.saveFileToGallery(
      '/private/page.png',
      requirePreauthorized: true,
    );
    expect(response.ok, isFalse);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockStreamHandler(progressChannel, null);
  });

  for (final emitProgress in [false, true]) {
    test('cancels an open progress stream with event=$emitProgress', () async {
      final activated = Completer<MockStreamHandlerEventSink>();
      final deactivated = Completer<void>();
      final received = Completer<MediaImportProgress>();
      messenger.setMockStreamHandler(
        progressChannel,
        MockStreamHandler.inline(
          onListen: (_, events) => activated.complete(events),
          onCancel: (_) => deactivated.complete(),
        ),
      );
      final subscription = service.watchImportProgress().listen(
        received.complete,
      );
      final events = await activated.future;
      if (emitProgress) {
        events.success({
          'operationId': 'import-completed',
          'processed': 30,
          'total': 30,
          'succeeded': 30,
          'failed': 0,
        });
        expect((await received.future).processed, 30);
      }
      await Future<void>.delayed(Duration.zero);

      try {
        final cancelled = subscription.cancel();
        await cancelled.timeout(const Duration(seconds: 1));
        await deactivated.future.timeout(const Duration(seconds: 1));
      } finally {
        events.endOfStream();
      }
    });
  }

  test(
    'a file being deleted cannot be reattached by a recovered import',
    () async {
      final deleteStarted = Completer<void>();
      final finishDelete = Completer<bool>();
      messenger.setMockMethodCallHandler(storage, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'deletePhotoFile');
        deleteStarted.complete();
        return finishDelete.future;
      });
      const seed = AlbumModel(
        albumId: 'album',
        title: 'Recovery',
        date: '',
        subtitle: '',
        coupleLabel: '',
        coverPhotoId: '',
        closingLine: '',
        photos: [],
      );
      final store = AlbumLibraryStore(
        extractPalette: (_) async => const ExtractedPhotoPalette(
          primaryHex: '#314454',
          secondaryHex: '#4F3733',
          highlightHex: '#E2B887',
          isLight: false,
        ),
      );
      addTearDown(store.dispose);
      await store.load(initialSeedAlbum: seed);
      final imported = ImportedPhotoRecord.fromMap(
        record,
        operationId: 'op-remove',
        itemIndex: 0,
      );
      await store.addPhotosToAlbum('album', [imported]);

      final removing = store.deletePhotos(
        albumId: 'album',
        photoIds: [imported.stablePhotoId!],
      );
      await deleteStarted.future.timeout(const Duration(seconds: 2));
      expect(await store.addPhotosToAlbum('album', [imported]), isEmpty);
      finishDelete.complete(true);
      await removing;
      expect(await store.addPhotosToAlbum('album', [imported]), isEmpty);
      expect(store.albumById('album')!.photos, isEmpty);
    },
  );

  testWidgets('a replay saves once and acknowledges only a durable write', (
    tester,
  ) async {
    final events = <String>[];
    bool? writeResult;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'read') return null;
      events.add('write');
      return writeResult;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      events.add(call.method);
      expect(call.arguments, {'operationId': 'op-replay'});
      return true;
    });
    final store = AlbumLibraryStore(
      extractPalette: (_) async => const ExtractedPhotoPalette(
        primaryHex: '#314454',
        secondaryHex: '#4F3733',
        highlightHex: '#E2B887',
        isLight: false,
      ),
    );
    addTearDown(store.dispose);
    await store.load(
      initialSeedAlbum: const AlbumModel(
        albumId: 'album',
        title: 'Recovery',
        date: '',
        subtitle: '',
        coupleLabel: '',
        coverPhotoId: '',
        closingLine: '',
        photos: [],
      ),
    );
    final imported = [
      ImportedPhotoRecord.fromMap(
        record,
        operationId: 'op-replay',
        itemIndex: 2,
      ),
    ];
    late BuildContext page;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              page = context;
              return const SizedBox();
            },
          ),
        ),
      ),
    );

    await store.addPhotosToAlbum('album', imported);
    expect(await saveImportedPhotos(page, store, imported), isFalse);
    expect(events, ['write']);

    writeResult = true;
    expect(await store.addPhotosToAlbum('album', imported), isEmpty);
    expect(await saveImportedPhotos(page, store, imported), isTrue);
    expect(events, ['write', 'write', 'acknowledgeImport']);
    expect(store.albumById('album')!.photos.single.id, 'import:op-replay:2');
    await tester.pumpWidget(const SizedBox());
  });

  test(
    'partial import preserves successful items and their stable identity',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'operationId': 'op1',
          'status': 'partial',
          'items': [
            {'index': 2, 'record': record},
            {'index': 3, 'errorCode': 'invalid'},
          ],
        },
      );
      final result = await service.pickPhotosDetailed();
      expect(result.status, MediaImportStatus.partial);
      expect(result.operationId, 'op1');
      expect(result.failureCount, 1);
      expect(result.photos.single.path, record['path']);
      expect(result.photos.single.operationId, 'op1');
      expect(result.photos.single.itemIndex, 2);
    },
  );

  test('cancellation and platform failure remain distinguishable', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'capturePhotoDetailed') {
        return {'operationId': null, 'status': 'cancelled', 'items': []};
      }
      throw PlatformException(code: 'io', message: '/private/path');
    });
    expect(
      (await service.capturePhotoDetailed()).status,
      MediaImportStatus.cancelled,
    );
    final failed = await service.pickPhotosDetailed();
    expect(failed.status, MediaImportStatus.failure);
    expect(failed.photos, isEmpty);
  });

  test(
    'malformed rows fail the entire result instead of silently losing items',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'operationId': 'op1',
          'status': 'success',
          'items': [
            {'index': 0, 'record': record},
            {'index': 'bad', 'record': record},
          ],
        },
      );
      final result = await service.pickPhotosDetailed();
      expect(result.status, MediaImportStatus.failure);
      expect(result.photos, isEmpty);
    },
  );

  test('pending results are decoded and explicitly acknowledged', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'listPendingImports') {
        return [
          {
            'operationId': 'op1',
            'status': 'success',
            'items': [
              {'index': 0, 'record': record},
            ],
          },
        ];
      }
      return true;
    });
    final pending = await service.listPendingImports();
    expect(pending.single.photos.single.operationId, 'op1');
    expect(await service.acknowledgeImport('op1'), isTrue);
    expect(calls.last.arguments, {'operationId': 'op1'});
  });

  test(
    'pending read failures are reported without platform messages',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'io', message: '/private/path');
      });
      await expectLater(
        service.listPendingImports(),
        throwsA(
          isA<PlatformException>()
              .having((error) => error.code, 'code', 'media_import_unavailable')
              .having((error) => error.message, 'message', isNull),
        ),
      );
      expect(await service.acknowledgeImport('op1'), isFalse);
    },
  );

  test('malformed pending entries are reported instead of hidden', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => [
        {'operationId': 'op1', 'status': 'success', 'items': []},
      ],
    );
    await expectLater(service.listPendingImports(), throwsFormatException);
  });

  test('legacy picker and camera use original native methods', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'pickPhotos') return [record];
      if (call.method == 'capturePhoto') return record;
      throw PlatformException(code: 'unexpected');
    });
    expect((await service.pickPhotos()).single.path, record['path']);
    expect((await service.capturePhoto())!.path, record['path']);
  });
}
