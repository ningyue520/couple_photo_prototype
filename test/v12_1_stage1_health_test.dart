import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/app_responsive_stage.dart';
import 'package:couple_photo_prototype/widgets/settings/settings_vision_health_tile.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Ten photos cross two batches even when one original cannot be decoded',
    () async {
      const channel = MethodChannel('stage1/batches');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore();
      final service = OfflineVisionService(channel: channel);
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      library.createAlbum(
        title: 'Ten',
        initialPhotos: [
          for (var i = 0; i < 10; i++)
            PhotoItem(
              id: 'p$i',
              assetPath: '/photos/$i.jpg',
              caption: '',
              timeLabel: '',
              aspectHint: 'portrait',
            ),
        ],
      );
      final batches = <int>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'analyzeBatch') {
          final args = call.arguments as Map;
          final items = args['items'] as List;
          expect(args['restartAnalysis'] == true, batches.isEmpty);
          batches.add(items.length);
          return {
            'supported': true,
            'results': [
              for (final item in items)
                {
                  'photoId': item['photoId'],
                  'faceCount': item['photoId'] == 'p9' ? 2 : 0,
                  if (item['photoId'] == 'p0') ...{
                    'skipped': true,
                    'itemError': true,
                  },
                },
            ],
          };
        }
        return {'ok': true};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await service.scheduleIdleIndexing(
        library,
        interactions,
        forceReindex: true,
      );
      expect(batches, [6, 4]);
      expect(service.indexedPhotoCount(library), 9);
      expect(
        library.orderedPhotoEntries
            .firstWhere((e) => e.photo.id == 'p9')
            .photo
            .faceCount,
        2,
      );
    },
  );

  for (final legacy in [true, false]) {
    for (final host in <Object?>[
      '8.8.8.8',
      '127.0.0.1',
      '::1',
      '169.254.169.254',
      'localhost',
      'https://example.invalid',
      '192.168.1.1/sync',
      '192.168.1.1:8080',
      '0.0.0.0',
      '224.0.0.1',
      '',
      null,
      42,
    ]) {
      test(
        'Invalid ${legacy ? "legacy" : "modern"} LAN target $host cannot survive import',
        () {
          final store = CoupleSpaceStore();
          addTearDown(store.dispose);
          final snap = store.exportPersistenceSnapshot();
          snap['transportMeta'] = {
            legacy ? 'host' : 'lanHost': host,
            'lanCandidateHosts': [host, '192.168.0.3', '192.168.0.3'],
            'endpointUrl': 'old',
            'cloudUrl': 'old',
            'webdavRoot': 'old',
          };
          store.importPersistenceSnapshot(snap);
          expect(store.savedTransportMeta, {
            'lanCandidateHosts': ['192.168.0.3'],
          });
        },
      );
    }
    for (final port in <Object?>[0, -1, 1023, 65536, '8123', null, 8123.5]) {
      test(
        'Invalid ${legacy ? "legacy" : "modern"} LAN port $port is discarded',
        () {
          final store = CoupleSpaceStore();
          addTearDown(store.dispose);
          store.rememberTransportMeta({legacy ? 'port' : 'lanPort': port});
          expect(store.savedTransportMeta, isEmpty);
        },
      );
    }
  }

  for (final initial in [
    Size.zero,
    const Size(195, 422),
    const Size(390, 844),
  ]) {
    for (final scale in [1.0, 1.5]) {
      testWidgets('Viewport recovers from $initial at $scale', (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = initial;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Size? measured;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: initial,
              textScaler: TextScaler.linear(scale),
            ),
            child: AppViewportGuard(
              child: Builder(
                builder: (context) {
                  measured = MediaQuery.sizeOf(context);
                  return const SizedBox.expand(key: Key('root'));
                },
              ),
            ),
          ),
        );
        if (initial.isEmpty) expect(measured, isNull);
        for (final size in [
          const Size(390, 844),
          const Size(844, 390),
          const Size(390, 844),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          expect(measured, size);
          expect(tester.getSize(find.byKey(const Key('root'))), size);
        }
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(measured, const Size(390, 844));
        expect(tester.takeException(), isNull);
      });
    }
  }
  const channel = MethodChannel('couple_photo_prototype/vision_index');
  for (final scenario in <String, String>{
    'init': '初始化失败',
    'face': '人脸检测失败',
    'label': '场景识别失败',
    'paused': '暂停',
    'decode': '无法读取',
    'path': '无法读取',
    'channel': '无法读取自检结果',
    'batch': '识图异常',
    'inference': '识图异常',
    'unverified': '尚未验证',
  }.entries) {
    testWidgets(
      'Health reports ${scenario.key} and recovers via a real batch request',
      (tester) async {
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore();
        addTearDown(library.dispose);
        addTearDown(interactions.dispose);
        library.createAlbum(
          title: 'Local',
          initialPhotos: [
            for (final path in [
              '/photos/portrait.jpg',
              '/private_vault/photo.wyv',
              'sync://remote',
              'assets/sample.jpg',
            ])
              PhotoItem(
                id: path,
                assetPath: path,
                timeLabel: '',
                caption: '',
                aspectHint: 'portrait',
              ),
          ],
        );
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var requests = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getVisionHealthSnapshot') {
            if (requests == 0 && scenario.key == 'channel') {
              throw MissingPluginException();
            }
            return {
              'mlKitSupported': requests > 0,
              'indexedCount': requests,
              'faceCount': requests,
              'errorCode': requests > 0 || scenario.key == 'unverified'
                  ? null
                  : scenario.key,
            };
          }
          if (call.method == 'analyzeBatch') {
            final args = call.arguments as Map;
            final items = args['items'] as List;
            expect(items, hasLength(1));
            expect(items.first['path'], '/photos/portrait.jpg');
            expect(args['restartAnalysis'], true);
            requests++;
            return {
              'supported': true,
              'results': [
                {'photoId': items.first['photoId'], 'faceCount': 1},
              ],
            };
          }
          return {'ok': true};
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SettingsVisionHealthTile(
                library: library,
                interactions: interactions,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.warmPaper,
                  ambientTintEnabled: false,
                ),
                busy: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining(scenario.value), findsOneWidget);
        expect(requests, 0);
        final button = find.byKey(const Key('vision_health_rescan'));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(requests, 1);
        expect(find.textContaining('正常（已索引 1 张）'), findsOneWidget);
        expect(find.textContaining('检出 1 张人脸'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  test('Photo listeners can detach during their final notification', () {
    final store = CoupleSpaceStore();
    addTearDown(store.dispose);
    final badge = store.photoSyncBadgeListenable('removed');
    void detach() => badge.removeListener(detach);
    badge.addListener(detach);
    store.updateSyncTransferProgress(touchedPhotoId: 'removed');
    expect(store.debugTrackedPhotoBadgeNotifierCount, 0);
  });
  test('Album listeners can detach during their final notification', () {
    final store = AlbumLibraryStore(useDetailedStorage: false);
    addTearDown(store.dispose);
    final album = store.createAlbum(title: 'first');
    final revision = store.albumRevisionListenable(album.albumId);
    void detach() => revision.removeListener(detach);
    revision.addListener(detach);
    store.updateAlbum(albumId: album.albumId, title: 'second');
    expect(store.debugTrackedAlbumNotifierCount, 0);
  });
}
