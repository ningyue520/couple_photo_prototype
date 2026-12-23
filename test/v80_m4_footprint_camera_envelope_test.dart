import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/data/offline_geo_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/wax_envelope_model.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/time_frame_camera_page.dart';
import 'package:couple_photo_prototype/pages/wax_envelope_unseal_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/overlay_camera_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_export_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel storageChannel = MethodChannel(
    'couple_photo_prototype/storage',
  );
  const MethodChannel mediaChannel = MethodChannel(
    'couple_photo_prototype/media',
  );
  const MethodChannel cameraChannel = MethodChannel(
    'couple_photo_prototype/camera',
  );
  const MethodChannel envelopeChannel = MethodChannel(
    'couple_photo_prototype/envelope',
  );
  const MethodChannel ritualsChannel = MethodChannel(
    'couple_photo_prototype/rituals_widget',
  );
  const MethodChannel vaultChannel = MethodChannel(
    'couple_photo_prototype/vault',
  );

  late Map<String, String> memoryStorage;

  void installBaseMocks() {
    memoryStorage = <String, String>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final fileName = args?['fileName']?.toString() ?? 'default.json';
      switch (call.method) {
        case 'read':
          return memoryStorage[fileName];
        case 'readDetailed':
          final raw = memoryStorage[fileName];
          return <String, dynamic>{
            'status': raw == null ? 'missing' : 'ok',
            'content': ?raw,
          };
        case 'write':
          memoryStorage[fileName] = args?['content']?.toString() ?? '';
          return true;
        case 'writeDetailed':
          memoryStorage[fileName] = args?['content']?.toString() ?? '';
          return <String, dynamic>{'ok': true, 'status': 'ok', 'committed': true};
        case 'enterStorageFreeze':
        case 'exitStorageFreeze':
          return true;
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(ritualsChannel, (call) async {
      return <String, dynamic>{'ok': true};
    });
  }

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(cameraChannel, null);
    messenger.setMockMethodCallHandler(envelopeChannel, null);
    messenger.setMockMethodCallHandler(ritualsChannel, null);
    messenger.setMockMethodCallHandler(vaultChannel, null);
  });

  group('1. 跨时空同框相机 handlesCropAndRotation 方向与防拉伸验证', () {
    test('CameraPreviewGeometry 严格区分硬件已转正与软件补偿模式，零二次旋转', () {
      // 1) Android SurfaceProducer 硬件已转正 + 90° 横向 buffer -> 禁止 RotatedBox 且摆正为 1080x1440
      const hwPortrait = CameraPreviewSession(
        textureId: 7,
        previewWidth: 1440,
        previewHeight: 1080,
        rotationDegrees: 90,
        isFrontMirror: true,
        handlesCropAndRotation: true,
        sensorOrientation: 270,
        displayRotation: 0,
      );
      final gHw = CameraPreviewGeometry.resolve(hwPortrait);
      expect(gHw.compensationQuarterTurns, 0);
      expect(gHw.applyDartFrontMirror, isFalse);
      expect(gHw.textureWidth, 1080.0);
      expect(gHw.textureHeight, 1440.0);

      // 2) 若 previewWidth/Height 已是竖屏 1080x1440，硬件已转正时严禁错误互换宽高
      const hwAlreadyPortraitDims = CameraPreviewSession(
        textureId: 8,
        previewWidth: 1080,
        previewHeight: 1440,
        rotationDegrees: 90,
        isFrontMirror: false,
        handlesCropAndRotation: true,
      );
      final gAlready = CameraPreviewGeometry.resolve(hwAlreadyPortraitDims);
      expect(gAlready.compensationQuarterTurns, 0);
      expect(gAlready.textureWidth, 1080.0);
      expect(gAlready.textureHeight, 1440.0);

      // 3) 仅当 handlesCropAndRotation == false 时才走 Dart 旋转补偿与前摄镜像
      const swFallback = CameraPreviewSession(
        textureId: 9,
        previewWidth: 1440,
        previewHeight: 1080,
        rotationDegrees: 90,
        isFrontMirror: true,
        handlesCropAndRotation: false,
      );
      final gSw = CameraPreviewGeometry.resolve(swFallback);
      expect(gSw.compensationQuarterTurns, 1);
      expect(gSw.applyDartFrontMirror, isTrue);
      expect(gSw.textureWidth, 1440.0);
      expect(gSw.textureHeight, 1080.0);
    });

    testWidgets('TimeFrameCameraPage 收到 handlesCropAndRotation=true 时不包 RotatedBox', (
      tester,
    ) async {
      installBaseMocks();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(cameraChannel, (call) async {
        switch (call.method) {
          case 'checkPermission':
          case 'requestPermission':
            return <String, dynamic>{'granted': true};
          case 'openCamera':
            return <String, dynamic>{
              'textureId': 42,
              'previewWidth': 1440,
              'previewHeight': 1080,
              'rotationDegrees': 90,
              'handlesCropAndRotation': true,
              'sensorOrientation': 90,
              'displayRotation': 0,
              'isFrontMirror': false,
              'hasFront': true,
              'hasBack': true,
              'hasFlash': true,
            };
          case 'closeCamera':
            return true;
          default:
            return null;
        }
      });

      final store = AlbumLibraryStore();
      await store.load();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: TimeFrameCameraPage(
            theme: theme,
            libraryStore: store,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('camera_preview_rotated_box')), findsNothing);
      final sizedBox = tester.widget<SizedBox>(
        find.byKey(const Key('camera_preview_sized_box')),
      );
      expect(sizedBox.width, 1080.0);
      expect(sizedBox.height, 1440.0);
    });
  });

  group('2. 离线地理目录 (<40KB)、GPS 补读与隐私隔离验证', () {
    test('offline_geo_catalog.dart 严格 <40KB，含中国 34 省与 >=350 城，三层归因准确', () async {
      final file = File('lib/data/offline_geo_catalog.dart');
      expect(await file.exists(), isTrue);
      final sizeBytes = await file.length();
      expect(sizeBytes, lessThan(40 * 1024));

      expect(OfflineGeoCatalog.chinaProvinces.length, 34);
      expect(OfflineGeoCatalog.cities.length, greaterThanOrEqualTo(350));

      // GPS 反查三亚 & 东京
      final sanya = OfflineGeoCatalog.resolveFromLatLng(18.25, 109.51);
      expect(sanya?.name, '三亚');
      expect(sanya?.province, '海南');

      final tokyo = OfflineGeoCatalog.resolveFromLatLng(35.68, 139.65);
      expect(tokyo?.name, '东京');
      expect(tokyo?.country, '日本');

      // 手写别名命中
      final dali = OfflineGeoCatalog.resolveFromLocationText('在洱海边吹风骑车');
      expect(dali?.name, '大理');
      expect(dali?.province, '云南');

      final xiamen = OfflineGeoCatalog.resolveFromLocationText('鼓浪屿日落');
      expect(xiamen?.name, '厦门');

      // 无效占位词归入秘密角落
      expect(OfflineGeoCatalog.resolveFromLocationText('此刻所在'), isNull);

      // PhotoItem GPS 新字段向后兼容序列化
      final legacyPhoto = PhotoItem.fromJson(<String, dynamic>{
        'id': 'legacy_1',
        'assetPath': 'assets/images/demo.jpg',
        'location': '京都鸭川',
      });
      expect(legacyPhoto.latitude, isNull);
      expect(legacyPhoto.hasGpsCoordinates, isFalse);
      expect(OfflineGeoCatalog.resolvePhoto(legacyPhoto)?.city, '京都');

      final geoPhoto = legacyPhoto.copyWith(
        latitude: 25.60,
        longitude: 100.26,
        resolvedCity: '大理',
        resolvedProvince: '云南',
      );
      final roundTrip = PhotoItem.fromJson(geoPhoto.toJson());
      expect(roundTrip.latitude, 25.60);
      expect(roundTrip.longitude, 100.26);
      expect(roundTrip.resolvedCity, '大理');
      expect(roundTrip.resolvedProvince, '云南');
    });

    test('backfillPhotoGpsBatch + applyPhotoGpsResults 原地回填且严排暗室与回收站', () async {
      installBaseMocks();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        if (call.method == 'backfillPhotoGpsBatch') {
          return <String, dynamic>{
            'results': <String, dynamic>{
              '/data/user_photos/p1.jpg': <String, dynamic>{
                'latitude': 36.07,
                'longitude': 120.38,
              },
              '/data/private_vault/secret.wyv': <String, dynamic>{
                'latitude': 39.90,
                'longitude': 116.40,
              },
            },
          };
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();
      final album = store.createAlbum(
        title: '海风旅行',
        initialPhotos: <PhotoItem>[
          const PhotoItem(
            id: 'pub_1',
            assetPath: '/data/user_photos/p1.jpg',
            timeLabel: '10:00',
            dateLabel: '2026.06.01',
            caption: '看海',
            aspectHint: 'portrait',
            location: '此刻',
          ),
          const PhotoItem(
            id: 'secret_1',
            assetPath: '/data/private_vault/secret.wyv',
            timeLabel: '11:00',
            dateLabel: '2026.06.01',
            caption: '暗室',
            aspectHint: 'portrait',
            location: '北京故宫',
          ),
        ],
      );

      final paths = store.publicLocalPhotoPathsNeedingGps();
      expect(paths, contains('/data/user_photos/p1.jpg'));
      expect(paths, isNot(contains('/data/private_vault/secret.wyv')));

      final gps = await MediaImportService.instance.backfillPhotoGpsBatch(paths);
      final updated = store.applyPhotoGpsResults(gps);
      expect(updated, 1);

      final refreshed = store.albumById(album.albumId)!;
      final pubPhoto = refreshed.photos.firstWhere((p) => p.id == 'pub_1');
      expect(pubPhoto.resolvedCity, '青岛');
      expect(pubPhoto.resolvedProvince, '山东');

      // 暗室照片不被回填，也不计入公开城市计数
      final vaultPhoto = refreshed.photos.firstWhere((p) => p.id == 'secret_1');
      expect(vaultPhoto.latitude, isNull);
    });
  });

  group('3. 火漆信封单册导出、加密拆封、sha256 去重合并与时光胶囊入馆', () {
    testWidgets('showWaxEnvelopeExportSheet 加密封缄传参准确', (tester) async {
      installBaseMocks();
      Map<Object?, Object?>? capturedArgs;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(envelopeChannel, (call) async {
        if (call.method == 'exportSingleAlbum') {
          capturedArgs = call.arguments as Map<Object?, Object?>?;
          return <String, dynamic>{
            'status': 'ok',
            'photoCount': 1,
            'motionCount': 0,
            'estimatedBytes': 2048000,
            'encrypted': true,
            'filePath': '/cache/shared_envelopes/test.withyou-album',
          };
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();
      final album = store.createAlbum(
        title: '夏日海边',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_exp_1',
            assetPath: '/data/user_photos/beach.jpg',
            timeLabel: '18:30',
            dateLabel: '2026.07.12',
            caption: '橘子海',
            aspectHint: 'portrait',
            location: '三亚',
          ),
        ],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    showWaxEnvelopeExportSheet(
                      ctx,
                      theme: theme,
                      album: album,
                      libraryStore: store,
                      interactionStore: interactionStore,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('wax_export_encrypt_switch')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('wax_export_passphrase_input')),
        '520131',
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('wax_export_share_btn')),
      );
      await tester.tap(find.byKey(const Key('wax_export_share_btn')));
      await tester.pumpAndSettle();

      // V11.7 生产默认开启前置核对确认卡：确认后才执行原生封缄导出
      expect(
        find.byKey(const Key('wax_delivery_glow_dialog')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('wax_delivery_glow_confirm_btn')));
      await tester.pumpAndSettle();

      expect(capturedArgs, isNotNull);
      expect(capturedArgs!['passphrase'], '520131');
      expect(capturedArgs!['deliveryMode'], 'share');
      expect(capturedArgs!['photoPaths'], <String>['/data/user_photos/beach.jpg']);
    });

    testWidgets('WaxEnvelopeUnsealPage 错口令秒判 + sha256 去重增量合并单册', (
      tester,
    ) async {
      installBaseMocks();
      final store = AlbumLibraryStore();
      await store.load();
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();
      final ritualsStore = RitualsStore();
      await ritualsStore.load();

      final existingAlbum = store.createAlbum(
        title: '双人旅行',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'local_1',
            assetPath: '/data/user_photos/dup.jpg',
            timeLabel: '09:00',
            dateLabel: '2026.08.01',
            caption: '已有照片',
            aspectHint: 'portrait',
            location: '大理',
            sha256: 'sha_dup_001',
          ),
        ],
      );

      final importedPayload = AlbumModel(
        albumId: 'remote_album_1',
        title: '双人旅行',
        date: '2026.08.01',
        subtitle: 'TA 的视角',
        coupleLabel: '我们',
        coverPhotoId: 'r1',
        closingLine: '',
        photos: const <PhotoItem>[
          PhotoItem(
            id: 'r1',
            assetPath: '/remote/dup.jpg',
            timeLabel: '09:00',
            dateLabel: '2026.08.01',
            caption: '重复帧',
            aspectHint: 'portrait',
            location: '大理',
            sha256: 'sha_dup_001',
          ),
          PhotoItem(
            id: 'r2',
            assetPath: '/remote/new.jpg',
            timeLabel: '10:00',
            dateLabel: '2026.08.01',
            caption: '新增帧',
            aspectHint: 'portrait',
            location: '大理',
            sha256: 'sha_new_002',
          ),
        ],
      );

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(envelopeChannel, (call) async {
        final args = call.arguments as Map<Object?, Object?>?;
        switch (call.method) {
          case 'inspectEnvelope':
            return <String, dynamic>{
              'status': 'needs_passphrase',
              'sessionId': 'sess_album_1',
              'packageType': 'single_album_delta',
              'encrypted': true,
              'albumTitle': '双人旅行',
              'coverMeta': <String, dynamic>{
                'senderLabel': '小陈',
                'greeting': '把我的视角寄给你',
              },
            };
          case 'unlockEnvelope':
            if (args?['passphrase'] != '131452') {
              return <String, dynamic>{
                'status': 'failure',
                'sessionId': 'sess_album_1',
                'encrypted': true,
                'errorCode': 'wrong_passphrase',
              };
            }
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess_album_1',
              'packageType': 'single_album_delta',
              'encrypted': true,
              'albumTitle': '双人旅行',
              'photoCount': 2,
              'motionCount': 0,
              'whisperCount': 1,
              'hasBgm': false,
              'estimatedBytes': 3145728,
              'coverMeta': <String, dynamic>{
                'senderLabel': '小陈',
                'greeting': '把我的视角寄给你',
              },
            };
          case 'commitEnvelopeImport':
            return <String, dynamic>{
              'status': 'ok',
              'packageType': 'single_album_delta',
              'importedPhotoFiles': <String, String>{
                '/remote/new.jpg': '/data/user_photos/imported_new.jpg',
              },
              'importedMotionFiles': <String, String>{},
              'albumPayloadJson': jsonEncode(importedPayload.toJson()),
              'whispersJson': jsonEncode(<String, dynamic>{
                'hearts': <String, int>{'r2': 2},
                'whispers': <String, dynamic>{},
              }),
              'skippedDuplicateCount': 0,
            };
          case 'cancelEnvelopeSession':
            return <String, dynamic>{'ok': true};
          default:
            return null;
        }
      });

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WaxEnvelopeUnsealPage(
            theme: theme,
            libraryStore: store,
            interactionStore: interactionStore,
            ritualsStore: ritualsStore,
            initialUri: 'content://test/trip.withyou-album',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 错口令提示
      await tester.enterText(
        find.byKey(const Key('wax_unseal_passphrase_input')),
        '000000',
      );
      await tester.tap(find.byKey(const Key('wax_unseal_unlock_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wax_unseal_error_text')), findsOneWidget);

      // 正确口令解锁
      await tester.enterText(
        find.byKey(const Key('wax_unseal_passphrase_input')),
        '131452',
      );
      await tester.tap(find.byKey(const Key('wax_unseal_unlock_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('wax_unseal_album_card')), findsOneWidget);

      // 选择增量合并
      await tester.ensureVisible(find.byKey(const Key('wax_unseal_mode_merge')));
      await tester.tap(find.byKey(const Key('wax_unseal_mode_merge')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const Key('wax_unseal_commit_album_btn')),
      );
      await tester.tap(find.byKey(const Key('wax_unseal_commit_album_btn')));
      await tester.pumpAndSettle();

      final merged = store.albumById(existingAlbum.albumId)!;
      // 原有 1 帧 + 去重后新增 1 帧 = 2 帧
      expect(merged.photos.length, 2);
      expect(
        merged.photos.any(
          (p) => p.assetPath == '/data/user_photos/imported_new.jpg',
        ),
        isTrue,
      );
    });

    testWidgets('WaxEnvelopeUnsealPage 拆封 .withyou-capsule 锁定收入时光胶囊馆', (
      tester,
    ) async {
      installBaseMocks();
      final store = AlbumLibraryStore();
      await store.load();
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();
      final ritualsStore = RitualsStore();
      await ritualsStore.load();

      final futureUnlockMs = DateTime.now()
          .add(const Duration(days: 60))
          .millisecondsSinceEpoch;
      final partnerCapsule = TimeCapsuleEntry(
        id: 'cap_partner_1',
        title: '写给明年春天的你',
        body: '秘密正文，未到启封日绝不提前剧透',
        senderLabel: '林林',
        sealStyle: WaxSealStyle.crimsonSea,
        createdAtMs: DateTime.now().millisecondsSinceEpoch,
        unlockAtMs: futureUnlockMs,
        attachedPhotoPaths: const <String>['/remote/spring.jpg'],
        status: TimeCapsuleStatus.sealed,
        isFromPartner: true,
      );

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(envelopeChannel, (call) async {
        switch (call.method) {
          case 'inspectEnvelope':
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess_cap_1',
              'packageType': 'time_capsule',
              'encrypted': false,
              'albumTitle': '写给明年春天的你',
              'unlockAtMs': futureUnlockMs,
              'sealStyle': 'crimson_sea',
              'coverMeta': <String, dynamic>{
                'senderLabel': '林林',
                'greeting': '到了春天再拆哦',
              },
            };
          case 'commitEnvelopeImport':
            return <String, dynamic>{
              'status': 'ok',
              'packageType': 'time_capsule',
              'importedPhotoFiles': <String, String>{
                '/remote/spring.jpg': '/data/user_photos/cap_spring.jpg',
                'photos/p0.jpg': '/data/user_photos/cap_spring.jpg',
              },
              'capsulePayloadJson': jsonEncode(partnerCapsule.toJson()),
            };
          default:
            return null;
        }
      });

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WaxEnvelopeUnsealPage(
            theme: theme,
            libraryStore: store,
            interactionStore: interactionStore,
            ritualsStore: ritualsStore,
            initialUri: 'content://test/spring.withyou-capsule',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('wax_unseal_capsule_card')), findsOneWidget);
      // 严禁在拆封收馆页提前剧透正文
      expect(find.textContaining('秘密正文'), findsNothing);

      await tester.tap(find.byKey(const Key('wax_unseal_commit_capsule_btn')));
      await tester.pumpAndSettle();

      expect(ritualsStore.timeCapsules.length, 1);
      final saved = ritualsStore.timeCapsules.first;
      expect(saved.isFromPartner, isTrue);
      expect(saved.status, TimeCapsuleStatus.sealed);
      expect(saved.attachedPhotoPaths, <String>[
        '/data/user_photos/cap_spring.jpg',
      ]);
    });

    testWidgets('WaxEnvelopeUnsealPage 直入暗室：未解锁前置拦截；解锁后真实写入 vault_state.wyv 闭环', (
      tester,
    ) async {
      installBaseMocks();
      final store = AlbumLibraryStore();
      await store.load();
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();
      final ritualsStore = RitualsStore();
      await ritualsStore.load();

      var vaultUnlocked = false;
      String? writtenVaultStateJson;
      var commitCallCount = 0;

      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(vaultChannel, (call) async {
        final args = call.arguments as Map<Object?, Object?>?;
        switch (call.method) {
          case 'getVaultStatus':
            return <String, dynamic>{
              'configured': true,
              'unlocked': vaultUnlocked,
              'mode': vaultUnlocked ? 'real' : 'none',
              'biometricAvailable': false,
              'biometricEnabled': false,
              'screenSecure': true,
            };
          case 'unlockWithPin':
            vaultUnlocked = true;
            return <String, dynamic>{
              'configured': true,
              'unlocked': true,
              'mode': 'real',
              'biometricAvailable': false,
              'biometricEnabled': false,
              'screenSecure': true,
            };
          case 'readVaultState':
            return writtenVaultStateJson;
          case 'writeVaultState':
            writtenVaultStateJson = args?['json']?.toString();
            return true;
          case 'readTransferJournals':
            return <dynamic>[];
          default:
            return null;
        }
      });

      final secretAlbum = AlbumModel(
        albumId: 'vault_src_album',
        title: '只给你的私房记忆',
        date: '2026.09.10',
        subtitle: '暗室密函',
        coupleLabel: '我们',
        coverPhotoId: 'vp_1',
        closingLine: '',
        photos: const <PhotoItem>[
          PhotoItem(
            id: 'vp_1',
            assetPath: '/remote/secret_1.jpg',
            timeLabel: '22:15',
            dateLabel: '2026.09.10',
            caption: '私密晚安',
            aspectHint: 'portrait',
            location: '家里',
            sha256: 'sha_vault_001',
          ),
        ],
      );

      messenger.setMockMethodCallHandler(envelopeChannel, (call) async {
        switch (call.method) {
          case 'inspectEnvelope':
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess_vault_1',
              'packageType': 'single_album_delta',
              'encrypted': true,
              'albumTitle': '只给你的私房记忆',
              'photoCount': 1,
              'whisperCount': 1,
              'coverMeta': <String, dynamic>{
                'senderLabel': 'TA',
                'greeting': '请直接收进暗室',
              },
            };
          case 'commitEnvelopeImport':
            commitCallCount++;
            return <String, dynamic>{
              'status': 'ok',
              'packageType': 'single_album_delta',
              'importedPhotoFiles': <String, String>{
                '/remote/secret_1.jpg': 'env_abc_p0.wyvm',
                'photos/p0.jpg': 'env_abc_p0.wyvm',
              },
              'importedMotionFiles': <String, String>{},
              'albumPayloadJson': jsonEncode(secretAlbum.toJson()),
              'whispersJson': jsonEncode(<String, dynamic>{
                'hearts': <String, int>{'vp_1': 3},
                'whispers': <String, dynamic>{
                  'vp_1': <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 'w_v1',
                      'author': 'TA',
                      'text': '只给你看的悄悄话',
                      'createdAt': '2026.09.10',
                    },
                  ],
                },
              }),
              'skippedDuplicateCount': 0,
            };
          case 'cancelEnvelopeSession':
            return <String, dynamic>{'ok': true};
          default:
            return null;
        }
      });

      final vaultStore = VaultStore();
      await vaultStore.refreshStatus();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WaxEnvelopeUnsealPage(
            theme: theme,
            libraryStore: store,
            interactionStore: interactionStore,
            ritualsStore: ritualsStore,
            vaultStore: vaultStore,
            initialUri: 'content://test/secret.withyou-album',
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1) 暗室未解锁时，选直入暗室并点破蜡应被前置拦截，不触发原生落盘
      await tester.ensureVisible(find.byKey(const Key('wax_unseal_mode_vault')));
      await tester.tap(find.byKey(const Key('wax_unseal_mode_vault')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const Key('wax_unseal_commit_album_btn')),
      );
      await tester.tap(find.byKey(const Key('wax_unseal_commit_album_btn')));
      await tester.pumpAndSettle();

      expect(commitCallCount, 0);
      expect(find.byKey(const Key('wax_unseal_error_text')), findsOneWidget);

      // 2) 解锁暗室后再次破蜡 -> 真实持久化写入 vault_state.wyv，vaultStore.items 立即可见
      await vaultStore.unlockWithPin('123456');
      await tester.tap(find.byKey(const Key('wax_unseal_commit_album_btn')));
      await tester.pumpAndSettle();

      expect(commitCallCount, 1);
      expect(writtenVaultStateJson, isNotNull);
      expect(vaultStore.items.length, 1);
      expect(vaultStore.items.first.vaultFileName, 'env_abc_p0.wyvm');
      expect(vaultStore.items.first.extraHearts, 3);
      expect(vaultStore.items.first.whispers.length, 1);
      expect(vaultStore.items.first.whispers.first.text, '只给你看的悄悄话');
    });
  });

  group('4. FootprintAndAnnualPage 320×568 @1.5x 极窄屏零溢出与秘密角落手动补选', () {
    testWidgets('极窄屏渲染矢量地图、秘密角落补选大理点亮并展示年度画报', (tester) async {
      final semantics = tester.ensureSemantics();
      installBaseMocks();
      tester.view.physicalSize = const Size(480, 852);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AlbumLibraryStore();
      await store.load();
      final interactionStore = MemoryInteractionStore();
      await interactionStore.load();

      store.createAlbum(
        title: '我的2026',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'fp_1',
            assetPath: 'assets/images/demo_a.jpg',
            timeLabel: '14:00',
            dateLabel: '2026.05.20',
            caption: '海边牵手',
            aspectHint: 'portrait',
            location: '三亚亚龙湾',
            faceCount: 2,
          ),
          PhotoItem(
            id: 'fp_secret',
            assetPath: 'assets/images/demo_b.jpg',
            timeLabel: '19:00',
            dateLabel: '2026.05.21',
            caption: '街角咖啡',
            aspectHint: 'portrait',
            location: '此刻',
          ),
        ],
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
            ),
            child: FootprintAndAnnualPage(
              theme: theme,
              libraryStore: store,
              interactionStore: interactionStore,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('footprint_and_annual_page')), findsOneWidget);
      expect(find.byKey(const Key('footprint_vector_map_canvas')), findsOneWidget);

      final mapSemantics = tester.widget<Semantics>(find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '足迹地图',
      ));
      final hainan = mapSemantics.properties.customSemanticsActions!.entries.singleWhere(
        (action) => action.key.label?.contains('海南') ?? false,
      );
      tester.semantics.customAction(find.semantics.byLabel('足迹地图'), hainan.key);
      semantics.dispose();
      await tester.pump();
      expect(find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '足迹地图，已选择海南',
      ), findsOneWidget);

      // 切换秘密角落并补选城市「大理」
      await tester.tap(find.byKey(const Key('footprint_chip_secret')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('+ 补选城市').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('+ 补选城市').first);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('footprint_city_picker_sheet')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const Key('footprint_city_search_input')),
        '大理',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('footprint_city_option_大理')));
      await tester.pumpAndSettle();

      expect(store.publicVisitedCityCount, greaterThanOrEqualTo(2));

      // 向下滚动展示年度回忆画报，验证 320×568 @1.5x 极窄屏全程零溢出
      await tester.scrollUntilVisible(
        find.byKey(const Key('annual_poster_card')),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('annual_poster_card')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('5. WaxEnvelopeModel 协议解析健壮性', () {
    test('WaxEnvelopeCommitResult 兼容 Map 与 List 两种路径映射格式', () {
      final fromList = WaxEnvelopeCommitResult.fromRaw(<String, dynamic>{
        'status': 'ok',
        'packageType': 'single_album_delta',
        'importedPhotoFiles': <Map<String, dynamic>>[
          <String, dynamic>{
            'sourcePath': '/a/1.jpg',
            'targetPath': '/user_photos/1.jpg',
          },
        ],
      });
      expect(fromList.isOk, isTrue);
      expect(fromList.importedPhotoFiles['/a/1.jpg'], '/user_photos/1.jpg');
    });
  });
}
