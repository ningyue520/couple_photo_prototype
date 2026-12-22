import 'dart:io';

import 'package:couple_photo_prototype/data/couple_pose_guides.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/time_curtain_compare_page.dart';
import 'package:couple_photo_prototype/pages/time_frame_camera_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/overlay_camera_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _cameraChannel = MethodChannel(
  'couple_photo_prototype/camera',
);
const MethodChannel _cameraEventsChannel = MethodChannel(
  'couple_photo_prototype/camera_events',
);
const MethodChannel _tiltEventsChannel = MethodChannel(
  'couple_photo_prototype/tilt',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  const step = 50;
  for (var elapsed = 0; elapsed < ms; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_cameraChannel, null);
    messenger.setMockMethodCallHandler(_cameraEventsChannel, null);
    messenger.setMockMethodCallHandler(_tiltEventsChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
  });

  group('PhotoItem 配对字段兼容序列化 & 24 套纯矢量情侣姿势库', () {
    test('PhotoItem pairedOriginPhotoId / pairKind 向下 100% 兼容且非空才输出', () {
      const legacyPhoto = PhotoItem(
        id: 'p_old',
        assetPath: '/tmp/old.jpg',
        timeLabel: '10:00',
        caption: '旧照',
        aspectHint: 'portrait',
      );
      final legacyJson = legacyPhoto.toJson();
      expect(legacyJson.containsKey('pairedOriginPhotoId'), isFalse);
      expect(legacyJson.containsKey('pairKind'), isFalse);
      expect(legacyPhoto.hasPairedOrigin, isFalse);

      final reparsedLegacy = PhotoItem.fromJson(legacyJson);
      expect(reparsedLegacy.pairedOriginPhotoId, isNull);
      expect(reparsedLegacy.pairKind, isNull);

      final paired = legacyPhoto.copyWith(
        pairedOriginPhotoId: 'origin_2024',
        pairKind: PhotoItem.pairKindTimeRevisit,
      );
      expect(paired.hasPairedOrigin, isTrue);
      final pairedJson = paired.toJson();
      expect(pairedJson['pairedOriginPhotoId'], 'origin_2024');
      expect(pairedJson['pairKind'], 'time_revisit');

      final reparsedPaired = PhotoItem.fromJson(pairedJson);
      expect(reparsedPaired.pairedOriginPhotoId, 'origin_2024');
      expect(reparsedPaired.pairKind, PhotoItem.pairKindTimeRevisit);

      final cleared = reparsedPaired.copyWith(clearPair: true);
      expect(cleared.hasPairedOrigin, isFalse);
      expect(cleared.pairKind, isNull);
    });

    test('24 套纯矢量情侣姿势库覆盖 6 大场景且每场景 4 套，ID 全局唯一', () {
      expect(kCouplePoseGuides.length, 24);
      final ids = kCouplePoseGuides.map((e) => e.id).toSet();
      expect(ids.length, 24);

      for (final category in CouplePoseCategory.values) {
        final list = couplePosesForCategory(category);
        expect(list.length, 4, reason: '${category.label} 应包含 4 套姿势');
        for (final pose in list) {
          expect(pose.name.trim(), isNotEmpty);
          expect(pose.tip.trim(), isNotEmpty);
          expect(pose.figures.length, greaterThanOrEqualTo(2));
        }
      }
    });
  });

  group('OverlayCameraService 跨端契约与畸形数据防崩测试', () {
    test('全通道方法契约校验与异常返回兜底', () async {
      final recordedCalls = <String>[];
      messenger.setMockMethodCallHandler(_cameraChannel, (call) async {
        recordedCalls.add(call.method);
        switch (call.method) {
          case 'checkPermission':
            return <String, dynamic>{'granted': true, 'permanentlyDenied': false};
          case 'openCamera':
            return <String, dynamic>{
              'textureId': 7,
              'previewWidth': 1080,
              'previewHeight': 1440,
              'rotationDegrees': 90,
              'isFrontMirror': false,
              'hasFront': true,
              'hasBack': true,
              'hasFlash': true,
              'minZoom': 1.0,
              'maxZoom': 5.0,
            };
          case 'switchLens':
            return <String, dynamic>{
              'textureId': 7,
              'previewWidth': 1080,
              'previewHeight': 1440,
              'rotationDegrees': 270,
              'isFrontMirror': true,
              'hasFront': true,
              'hasBack': true,
              'hasFlash': false,
              'minZoom': 1.0,
              'maxZoom': 3.0,
            };
          case 'setFlashMode':
          case 'setZoom':
          case 'focusAt':
          case 'closeCamera':
            return <String, dynamic>{'ok': true};
          case 'buildEdgeOutline':
            return <String, dynamic>{
              'outlinePath': '/data/cache/camera_cache/outline_1.png',
            };
          case 'capturePhoto':
            return <String, dynamic>{
              'ok': true,
              'record': <String, dynamic>{
                'path': '/data/files/user_photos/cam_1.jpg',
                'width': 1080,
                'height': 1440,
                'aspectHint': 'portrait',
                'dateLabel': '2026.12.05',
                'timeLabel': '17:00',
                'createdAtMs': 1796461200000,
              },
            };
          case 'composeRemotePair':
            final args = call.arguments as Map;
            if (args['saveToLibrary'] == false) {
              return <String, dynamic>{
                'ok': true,
                'filePath': '/data/cache/shared_postcards/pair_1.png',
              };
            }
            return <String, dynamic>{
              'ok': true,
              'record': <String, dynamic>{
                'path': '/data/files/user_photos/pair_1.jpg',
                'width': 1920,
                'height': 1280,
                'aspectHint': 'landscape',
                'dateLabel': '2026.12.05',
                'timeLabel': '17:05',
                'createdAtMs': 1796461500000,
              },
            };
          default:
            return null;
        }
      });

      final service = OverlayCameraService.instance;
      expect((await service.checkPermission()).granted, isTrue);
      final session = await service.openCamera();
      expect(session?.textureId, 7);
      expect(session?.rotationDegrees, 90);
      expect(session?.hasFlash, isTrue);

      final switched = await service.switchLens(
        lensFacing: OverlayCameraService.lensFront,
      );
      expect(switched?.isFrontMirror, isTrue);

      expect(
        await service.setFlashMode(mode: OverlayCameraService.flashAuto),
        isTrue,
      );
      expect(await service.setZoom(ratio: 2.0), isTrue);
      expect(await service.focusAt(x: 0.5, y: 0.5), isTrue);
      expect(
        await service.buildEdgeOutline(sourcePath: '/tmp/a.jpg'),
        '/data/cache/camera_cache/outline_1.png',
      );
      final cap = await service.capturePhoto();
      expect(cap.ok, isTrue);
      expect(cap.record?.path, '/data/files/user_photos/cam_1.jpg');

      final composedLib = await service.composeRemotePair(
        leftPath: '/tmp/l.jpg',
        rightPath: '/tmp/r.jpg',
        mode: OverlayCameraService.composeModeFeatherBlend,
        saveToLibrary: true,
      );
      expect(composedLib.ok, isTrue);
      expect(composedLib.record?.path, '/data/files/user_photos/pair_1.jpg');

      final composedShare = await service.composeRemotePair(
        leftPath: '/tmp/l.jpg',
        rightPath: '/tmp/r.jpg',
        mode: OverlayCameraService.composeModeSplit,
        saveToLibrary: false,
      );
      expect(composedShare.ok, isTrue);
      expect(
        composedShare.filePath,
        '/data/cache/shared_postcards/pair_1.png',
      );
      expect(await service.closeCamera(), isTrue);

      // 畸形返回值防崩测试
      messenger.setMockMethodCallHandler(_cameraChannel, (_) async => 'bad');
      expect((await service.checkPermission()).granted, isFalse);
      expect(await service.openCamera(), isNull);
      expect((await service.capturePhoto()).ok, isFalse);
      expect(
        (await service.composeRemotePair(leftPath: 'a', rightPath: 'b')).ok,
        isFalse,
      );
    });
  });

  group('TimeFrameCameraPage 与 TimeCurtainComparePage 交互及 320dp 零溢出测试', () {
    testWidgets('权限拒绝优雅降级展示高定引导卡', (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_cameraEventsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_tiltEventsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_cameraChannel, (call) async {
        if (call.method == 'checkPermission' ||
            call.method == 'requestPermission') {
          return <String, dynamic>{'granted': false, 'permanentlyDenied': false};
        }
        return <String, dynamic>{'ok': true};
      });

      final lib = AlbumLibraryStore();
      addTearDown(lib.dispose);
      await lib.load();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: TimeFrameCameraPage(theme: theme, libraryStore: lib),
        ),
      );
      await _pumpFrames(tester, 350);

      expect(find.byKey(const Key('camera_unavailable_card')), findsOneWidget);
      expect(
        find.byKey(const Key('camera_retry_permission_btn')),
        findsOneWidget,
      );
    });

    testWidgets('同框叠影隐私隔离、Sobel 白轮廓、24 姿势切换与故地重拍配对保存闭环', (
      tester,
    ) async {
      var outlineRequests = 0;
      final tempDir = Directory.systemTemp.createTempSync('v80_m2_cam_test');
      addTearDown(() {
        try {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        } catch (_) {}
      });
      final fakeCapFile = File('${tempDir.path}${Platform.pathSeparator}cap.jpg')
        ..writeAsBytesSync(const <int>[0xFF, 0xD8, 0xFF, 0xD9]);
      final fakeOutlineFile = File(
        '${tempDir.path}${Platform.pathSeparator}outline.png',
      )..writeAsBytesSync(const <int>[0x89, 0x50, 0x4E, 0x47]);

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_cameraEventsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_tiltEventsChannel, (_) async => null);
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async => true);
      messenger.setMockMethodCallHandler(_cameraChannel, (call) async {
        switch (call.method) {
          case 'checkPermission':
            return <String, dynamic>{'granted': true, 'permanentlyDenied': false};
          case 'openCamera':
            return <String, dynamic>{
              'textureId': 9,
              'previewWidth': 1080,
              'previewHeight': 1440,
              'rotationDegrees': 0,
              'isFrontMirror': false,
              'hasFront': true,
              'hasBack': true,
              'hasFlash': true,
              'minZoom': 1.0,
              'maxZoom': 4.0,
            };
          case 'buildEdgeOutline':
            outlineRequests++;
            if (!fakeOutlineFile.existsSync()) {
              fakeOutlineFile.writeAsBytesSync(const <int>[0x89, 0x50, 0x4E, 0x47]);
            }
            return <String, dynamic>{'outlinePath': fakeOutlineFile.path};
          case 'capturePhoto':
            return <String, dynamic>{
              'ok': true,
              'record': <String, dynamic>{
                'path': fakeCapFile.path,
                'width': 1080,
                'height': 1440,
                'aspectHint': 'portrait',
                'dateLabel': '2026.12.05',
                'timeLabel': '17:10',
                'createdAtMs': 1796461800000,
              },
            };
          default:
            return <String, dynamic>{'ok': true};
        }
      });

      final lib = AlbumLibraryStore();
      addTearDown(lib.dispose);
      await lib.load();
      final album = lib.createAlbum(
        title: '海边重逢',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'pub_ref_1',
            assetPath: '/tmp/public_ref.jpg',
            timeLabel: '16:00',
            caption: '去年海边',
            aspectHint: 'portrait',
            dateLabel: '2024.08.15',
          ),
          PhotoItem(
            id: 'trashed_1',
            assetPath: '/tmp/trashed.jpg',
            timeLabel: '16:10',
            caption: '回收站照片',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'vault_leak_1',
            assetPath: '/data/files/private_vault/secret.wyv',
            timeLabel: '23:00',
            caption: '暗室照片',
            aspectHint: 'portrait',
          ),
        ],
      );
      await lib.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['trashed_1'],
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: TimeFrameCameraPage(
            theme: theme,
            libraryStore: lib,
            initialTargetAlbumId: album.albumId,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      // 1) 选公开参考底图：严禁露出回收站和暗室照片
      await tester.tap(find.byKey(const Key('camera_pick_ref_btn')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('camera_ref_photo_sheet')), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('camera_ref_item_pub_ref_1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('camera_ref_item_trashed_1')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('camera_ref_item_vault_leak_1')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('camera_ref_item_pub_ref_1')),
      );
      await _pumpFrames(tester, 300);

      // 2) 一键开启 Sobel 白轮廓，并验证缓存文件被清除后可自动失效重算
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('camera_outline_btn')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await _pumpFrames(tester, 300);
      expect(outlineRequests, 1);

      // 模拟原生切后台清空 camera_cache 轮廓文件后，再次切换轮廓会自动重算而非引用失效路径
      await tester.tap(find.byKey(const Key('camera_outline_btn')));
      await _pumpFrames(tester, 150);
      fakeOutlineFile.deleteSync();
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('camera_outline_btn')));
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await _pumpFrames(tester, 300);
      expect(outlineRequests, 2);

      // 3) 展开 24 套矢量情侣姿势并选择 sea_01
      await tester.tap(find.byKey(const Key('camera_pose_toggle_btn')));
      await _pumpFrames(tester, 250);
      expect(find.byKey(const Key('camera_pose_drawer')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('camera_pose_item_sea_01')));
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const ValueKey<String>('camera_pose_canvas_sea_01')),
        findsOneWidget,
      );

      // 4) 按快门拍摄并弹出拍后仪式面板 -> 绑定故地重拍配对保存
      expect(find.bySemanticsLabel('拍摄照片'), findsOneWidget);
      await tester.tap(find.byKey(const Key('camera_shutter_btn')));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('time_frame_result_sheet')), findsOneWidget);

      final confirmBtn = find.byKey(const Key('time_frame_save_confirm_btn'));
      await tester.ensureVisible(confirmBtn);
      await tester.tap(confirmBtn);
      await _pumpFrames(tester, 400);

      final updatedAlbum = lib.albumById(album.albumId)!;
      final pairedPhotos = updatedAlbum.photos
          .where((p) => p.pairedOriginPhotoId == 'pub_ref_1')
          .toList();
      expect(pairedPhotos.length, 1);
      expect(pairedPhotos.single.pairKind, PhotoItem.pairKindTimeRevisit);
    });

    testWidgets('TimeCurtainComparePage 昔日今朝拉帘拖动、互换左右与 320×568 @1.5x 零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const origin = PhotoItem(
        id: 'orig_2024',
        assetPath: '/tmp/origin_2024.jpg',
        timeLabel: '12:00',
        caption: '2024 海边',
        aspectHint: 'portrait',
        dateLabel: '2024.05.20',
      );
      const current = PhotoItem(
        id: 'curr_2026',
        assetPath: '/tmp/curr_2026.jpg',
        timeLabel: '12:00',
        caption: '2026 海边',
        aspectHint: 'portrait',
        dateLabel: '2026.05.20',
        pairedOriginPhotoId: 'orig_2024',
        pairKind: PhotoItem.pairKindTimeRevisit,
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.teaHerb,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: TimeCurtainComparePage(
            theme: theme,
            currentPhoto: current,
            originPhoto: origin,
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      expect(find.byKey(const Key('time_curtain_compare_page')), findsOneWidget);
      expect(find.text('2024 · 昔日'), findsOneWidget);
      expect(find.text('2026 · 今朝'), findsOneWidget);
      expect(find.textContaining('50%'), findsOneWidget);

      // 拖动拉帘改变对比比例
      await tester.drag(
        find.byKey(const Key('time_curtain_drag_surface')),
        const Offset(60, 0),
      );
      await _pumpFrames(tester, 200);
      expect(find.textContaining('50%'), findsNothing);

      // 互换左右
      await tester.tap(find.byKey(const Key('time_curtain_swap_btn')));
      await _pumpFrames(tester, 200);
      expect(tester.takeException(), isNull);

      // 校验保存对比长卡写入原生白名单目录 shared_postcards/
      String? exportedPath;
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'saveFileToGallery') {
          exportedPath = (call.arguments as Map)['filePath'] as String?;
          return <String, dynamic>{'ok': true, 'label': 'Pictures/WithYou'};
        }
        return null;
      });
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('time_curtain_save_card_btn')));
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 250));
      });
      await _pumpFrames(tester, 300);
      expect(exportedPath, isNotNull);
      expect(
        exportedPath!.replaceAll('\\', '/'),
        contains('/shared_postcards/withyou_time_curtain_'),
      );
    });
  });
}
