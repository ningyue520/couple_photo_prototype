import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/collage_template_model.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/theme/theme_typography.dart';
import 'package:couple_photo_prototype/widgets/editorial_bounding_box_editor.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _cameraChannel = MethodChannel(
  'couple_photo_prototype/camera',
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 300]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final int count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

Future<void> _runZeroError(
  WidgetTester tester,
  String label,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final prev = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  final uncaught = tester.takeException();
  expect(
    errors,
    isEmpty,
    reason: '$label 捕获到 FlutterError:\n${errors.join('\n---\n')}',
  );
  expect(uncaught, isNull, reason: '$label 发生未捕获异常: $uncaught');
}

Widget _wrapViewport({
  required Size size,
  double textScale = 1.0,
  bool disableAnimations = false,
  required Widget child,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: inner ?? const SizedBox.shrink(),
      ),
      home: child,
    ),
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late String photoPathA;
  late String photoPathB;
  late String photoPathC;
  late Map<String, String> memoryFiles;
  late List<String> hapticsCues;
  late List<MethodCall> mediaCalls;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v11_6_collage_bbox_');
    photoPathA = await writeTempTestPhoto(tempDir, fileName: 'bbox_a.png');
    photoPathB = await writeTempTestPhoto(tempDir, fileName: 'bbox_b.png');
    photoPathC = await writeTempTestPhoto(tempDir, fileName: 'bbox_c.png');
  });

  tearDownAll(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  setUp(() {
    memoryFiles = <String, String>{};
    hapticsCues = <String>[];
    mediaCalls = <MethodCall>[];

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final file = (args?['fileName'] as String?) ?? 'default';
      if (call.method == 'read') return memoryFiles[file];
      if (call.method == 'readDetailed') {
        if (!memoryFiles.containsKey(file)) {
          return <String, Object?>{'ok': true, 'exists': false};
        }
        return <String, Object?>{
          'ok': true,
          'exists': true,
          'content': memoryFiles[file],
        };
      }
      if (call.method == 'write') {
        memoryFiles[file] = args!['content'] as String;
        return true;
      }
      if (call.method == 'writeDetailed') {
        memoryFiles[file] = args!['content'] as String;
        return <String, Object?>{'ok': true};
      }
      return null;
    });

    messenger.setMockMethodCallHandler(_hapticsChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final cue = args?['cue'] as String?;
      if (cue != null) hapticsCues.add(cue);
      return null;
    });

    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      mediaCalls.add(call);
      if (call.method == 'saveFileToGallery' || call.method == 'shareFile') {
        return <String, Object?>{'ok': true, 'label': '系统相册'};
      }
      return null;
    });

    messenger.setMockMethodCallHandler(_cameraChannel, (call) async {
      return <String, Object?>{'ok': false};
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _mediaChannel,
      _cameraChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  Future<({AlbumLibraryStore lib, List<LibraryPhotoEntry> entries})>
  createFixture() async {
    final lib = AlbumLibraryStore();
    await lib.load();
    lib.updateCoupleProfile(
      coupleLabel: '小满 & 阿泽',
      anniversaryDate: '2024.05.20',
      signature: '把海风装订成这一页',
    );
    lib.createAlbum(
      title: '青岛海风卷',
      subtitle: '黄昏与浪花',
      date: '2026.05.20',
      category: '旅行',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'bbox_p1',
          assetPath: photoPathA,
          timeLabel: '17:10',
          dateLabel: '2026.05.20',
          caption: '海边牵手散步',
          aspectHint: 'portrait',
          location: '青岛',
        ),
        PhotoItem(
          id: 'bbox_p2',
          assetPath: photoPathB,
          timeLabel: '17:45',
          dateLabel: '2026.05.20',
          caption: '日落剪影',
          aspectHint: 'portrait',
          location: '青岛',
        ),
        PhotoItem(
          id: 'bbox_p3',
          assetPath: photoPathC,
          timeLabel: '18:20',
          dateLabel: '2026.05.20',
          caption: '晚风与灯塔',
          aspectHint: 'landscape',
          location: '青岛',
        ),
      ],
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, entries: lib.allPhotoEntries());
  }

  group('1. 纯模型与外置尺寸胶囊定位算法单元测试', () {
    test('BoundingBoxDimensionReadout 精确输出 1:1 / 3:4 / 4:5 与缩放倍率读数', () {
      final r34 = BoundingBoxDimensionReadout.resolve(
        preset: BoundingBoxAspectPreset.ratio3x4,
        aspectRatio: 0.75,
      );
      expect(r34.formattedLabel, '3:4 · 1080 × 1440');

      final r11 = BoundingBoxDimensionReadout.resolve(
        preset: BoundingBoxAspectPreset.ratio1x1,
        aspectRatio: 1.0,
      );
      expect(r11.formattedLabel, '1:1 · 1080 × 1080');

      final r45 = BoundingBoxDimensionReadout.resolve(
        preset: BoundingBoxAspectPreset.ratio4x5,
        aspectRatio: 0.8,
        scale: 1.45,
      );
      expect(r45.formattedLabel, '4:5 · 1080 × 1350 · 1.45×');
    });

    test('computeCapsulePlacement 默认外置底边留白，贴近画布底缘时自动安全避让不溢出', () {
      const stage = Size(400, 480);
      const capsule = Size(140, 26);

      // 底部有充足留白 -> 固定位于选框外侧底边
      final normal = EditorialBoundingBoxEditor.computeCapsulePlacement(
        stageSize: stage,
        selectionRect: const Rect.fromLTWH(80, 60, 240, 300),
        capsuleSize: capsule,
      );
      expect(normal.placedBelow, isTrue);
      expect(normal.avoidedBottomEdge, isFalse);
      expect(normal.offset.dy, closeTo(370.0, 0.01));
      expect(normal.offset.dy + capsule.height, lessThanOrEqualTo(stage.height));

      // 选框贴近画布底缘 -> 自动翻转避让至选框外侧顶边留白处，绝不溢出
      final nearBottom = EditorialBoundingBoxEditor.computeCapsulePlacement(
        stageSize: stage,
        selectionRect: const Rect.fromLTWH(80, 160, 240, 308),
        capsuleSize: capsule,
      );
      expect(nearBottom.placedBelow, isFalse);
      expect(nearBottom.avoidedBottomEdge, isTrue);
      expect(nearBottom.offset.dy + capsule.height, lessThanOrEqualTo(160.0));
      expect(nearBottom.offset.dy, greaterThanOrEqualTo(6.0));
    });

    test('computePanMagneticSnap 磁吸开关精准生效', () {
      final snapped = EditorialBoundingBoxEditor.computePanMagneticSnap(
        const Offset(3.5, -4.2),
        enabled: true,
      );
      expect(snapped.offset, Offset.zero);
      expect(snapped.snappedX, isTrue);
      expect(snapped.snappedY, isTrue);

      final disabled = EditorialBoundingBoxEditor.computePanMagneticSnap(
        const Offset(3.5, -4.2),
        enabled: false,
      );
      expect(disabled.offset, const Offset(3.5, -4.2));
      expect(disabled.snappedX, isFalse);
      expect(disabled.snappedY, isFalse);
    });
  });

  group('2. 严格分端隔离门控：手机端 390×844 / 320×568 / 844×390 绝不挂载且 0 改动', () {
    testWidgets('手机端 390×844 与 320×568 @1.5x 与手机横屏 844×390 严格不挂载 EditorialBoundingBoxEditor', (
      tester,
    ) async {
      await _runZeroError(tester, 'PhoneIsolationStrictGuard', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        final phoneViewports = <({Size size, double scale, String label})>[
          (size: const Size(390, 844), scale: 1.0, label: 'phone-390x844'),
          (size: const Size(320, 568), scale: 1.5, label: 'narrow-320x568@1.5x'),
          (size: const Size(844, 390), scale: 1.0, label: 'phone-landscape-844x390'),
        ];

        for (final vp in phoneViewports) {
          tester.view.physicalSize = vp.size;
          await tester.pumpWidget(
            _wrapViewport(
              size: vp.size,
              textScale: vp.scale,
              child: EditorialCollageStudioPage(
                theme: theme,
                libraryStore: f.lib,
                initialEntries: f.entries.take(2).toList(),
              ),
            ),
          );
          await _pumpFrames(tester, 320);

          expect(
            find.byKey(const Key('editorial_collage_studio_page')),
            findsOneWidget,
            reason: '${vp.label} 应保留页面主 Key',
          );
          expect(
            find.byKey(const Key('collage_canvas_stage')),
            findsOneWidget,
            reason: '${vp.label} 应保留画布舞台 Key',
          );
          expect(
            find.byType(EditorialBoundingBoxEditor),
            findsNothing,
            reason: '${vp.label} 手机端严格禁止挂载 EditorialBoundingBoxEditor',
          );
          expect(
            find.byKey(const Key('collage_tablet_bbox_inspector')),
            findsNothing,
            reason: '${vp.label} 手机端禁止渲染平板专属快捷栏',
          );

          // 手机端轻点槽位 0 也不得浮现任何选框、角柄或尺寸胶囊
          await tester.tap(find.byKey(const ValueKey<String>('collage_slot_0')));
          await _pumpFrames(tester, 200);
          expect(find.byKey(const Key('bbox_selection_frame')), findsNothing);
          expect(find.byKey(const Key('bbox_dimension_capsule')), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('bbox_handle_bottom_right')),
            findsNothing,
          );
        }
      });
    });
  });

  group('3. 平板横屏 1280×800 与竖屏 800×1280 完整选框、4 角柄缩放、磁吸辅助线与检查器联动', () {
    testWidgets('平板横屏 1280×800：轻点选图浮现 4 角柄 + 外置 WithYouMono 胶囊 + 拖角柄缩放 + 检查器联动 + 空白/导出自动隐藏', (
      tester,
    ) async {
      await _runZeroError(tester, 'TabletLandscapeFullBboxFlow', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const tabletLandscape = Size(1280, 800);
        tester.view.physicalSize = tabletLandscape;
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        final exportEvents = <CollageExportEvent>[];
        Completer<CollageExportEvent> exportDoneCompleter =
            Completer<CollageExportEvent>();

        await tester.pumpWidget(
          _wrapViewport(
            size: tabletLandscape,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: f.lib,
              initialEntries: f.entries.take(2).toList(),
              onExportEvent: (event) {
                exportEvents.add(event);
                if ((event.phase == 'gallery_saved' ||
                        event.phase == 'failed') &&
                    !exportDoneCompleter.isCompleted) {
                  exportDoneCompleter.complete(event);
                }
              },
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        // 校验全部防回归核心 Key 完整保留
        expect(find.byKey(const Key('editorial_collage_studio_page')), findsOneWidget);
        expect(find.byKey(const Key('collage_canvas_stage')), findsOneWidget);
        expect(find.byKey(const Key('collage_tablet_landscape_split')), findsOneWidget);
        expect(find.byKey(const Key('collage_save_gallery_btn')), findsOneWidget);
        expect(find.byKey(const Key('collage_share_btn')), findsOneWidget);
        expect(find.byKey(const Key('collage_back_btn')), findsOneWidget);
        expect(find.byKey(const Key('collage_pick_photos_btn')), findsOneWidget);
        expect(find.byType(EditorialBoundingBoxEditor), findsOneWidget);
        expect(find.byKey(const Key('collage_tablet_bbox_inspector')), findsOneWidget);

        // 初始态零遮挡：未点击照片前选框、角柄、尺寸胶囊均不显示
        expect(find.byKey(const Key('bbox_selection_frame')), findsNothing);
        expect(find.byKey(const Key('bbox_dimension_capsule')), findsNothing);

        // 1) 轻点画布内槽位 0 -> 浮现虚线选框 + 仅 4 个圆润角柄（热区 >= 40dp）+ 外置尺寸胶囊
        final slot0Finder = find.byKey(const ValueKey<String>('collage_slot_0'));
        await tester.tap(slot0Finder);
        await _pumpFrames(tester, 260);

        expect(find.byKey(const Key('bbox_selection_frame')), findsOneWidget);
        expect(find.byKey(const Key('bbox_dimension_capsule')), findsOneWidget);

        for (final corner in BoundingBoxCorner.values) {
          final handleFinder = find.byKey(
            ValueKey<String>('bbox_handle_${corner.keySuffix}'),
          );
          expect(handleFinder, findsOneWidget);
          final size = tester.getSize(handleFinder);
          expect(size.width, greaterThanOrEqualTo(40.0));
          expect(size.height, greaterThanOrEqualTo(40.0));
        }

        // 验证外置尺寸胶囊定位在选框外侧底边留白处且使用 WithYouMono 字体
        final slotRect = tester.getRect(slot0Finder);
        final capsuleFinder = find.byKey(const Key('bbox_dimension_capsule'));
        final capsuleRect = tester.getRect(capsuleFinder);
        expect(
          capsuleRect.top,
          greaterThanOrEqualTo(slotRect.bottom - 1.0),
          reason: '尺寸胶囊应外置于选框底边留白处不挡脸',
        );
        final capsuleText = tester.widget<Text>(
          find.descendant(of: capsuleFinder, matching: find.byType(Text)),
        );
        expect(capsuleText.style?.fontFamily, ThemeTypography.monoNumeralFamily);

        // 2) 拖动右下角柄向右下方拖拽 -> 角柄变为斜向缩放箭头 + 出现 0.8px 磁吸居中辅助线 + 实时等比放大
        hapticsCues.clear();
        final brHandle = find.byKey(
          const ValueKey<String>('bbox_handle_bottom_right'),
        );
        final dragGesture = await tester.startGesture(tester.getCenter(brHandle));
        await tester.pump(const Duration(milliseconds: 30));
        for (var step = 0; step < 4; step++) {
          await dragGesture.moveBy(const Offset(18, 18));
          await tester.pump(const Duration(milliseconds: 24));
        }

        expect(
          find.byKey(const ValueKey<String>('bbox_handle_arrow_bottom_right')),
          findsOneWidget,
          reason: '拖动右下角柄时应变为斜向双向缩放箭头',
        );
        expect(find.byKey(const Key('bbox_snap_guide_v')), findsOneWidget);
        expect(find.byKey(const Key('bbox_snap_guide_h')), findsOneWidget);
        expect(
          tester.getSize(find.byKey(const Key('bbox_snap_guide_v'))).width,
          closeTo(0.8, 0.05),
        );
        expect(
          tester.getSize(find.byKey(const Key('bbox_snap_guide_h'))).height,
          closeTo(0.8, 0.05),
        );
        expect(hapticsCues, contains('light_tap'));

        await dragGesture.up();
        await _pumpFrames(tester, 200);

        // 拖动结束后胶囊实时展示缩放倍率（如 1.xx×）
        final zoomedCapsuleText = tester.widget<Text>(
          find.descendant(of: capsuleFinder, matching: find.byType(Text)),
        );
        expect(zoomedCapsuleText.data, contains('×'));
        expect(zoomedCapsuleText.data, matches(RegExp(r'1\.\d{2}×|2\.\d{2}×')));

        // 3) 联动右侧检查器「1:1 / 3:4 / 4:5 / 一键居中复位」与「磁吸参考线」开关
        await tester.tap(find.byKey(const ValueKey<String>('collage_aspect_1_1')));
        await _pumpFrames(tester, 220);
        expect(find.textContaining('1:1 · 1080 × 1080'), findsOneWidget);
        final rect11 = tester.getRect(slot0Finder);
        expect(rect11.width / rect11.height, closeTo(1.0, 0.04));

        await tester.tap(find.byKey(const ValueKey<String>('collage_aspect_3_4')));
        await _pumpFrames(tester, 220);
        expect(find.textContaining('3:4 · 1080 × 1440'), findsOneWidget);
        final rect34 = tester.getRect(slot0Finder);
        expect(rect34.width / rect34.height, closeTo(0.75, 0.04));

        await tester.tap(find.byKey(const ValueKey<String>('collage_aspect_4_5')));
        await _pumpFrames(tester, 220);
        expect(find.textContaining('4:5 · 1080 × 1350'), findsOneWidget);
        final rect45 = tester.getRect(slot0Finder);
        expect(rect45.width / rect45.height, closeTo(0.80, 0.04));

        // 点「一键居中复位」-> 缩放回到 1.00×，胶囊恢复纯净 `4:5 · 1080 × 1350`
        await tester.tap(find.byKey(const Key('collage_reset_center_btn')));
        await _pumpFrames(tester, 200);
        expect(find.text('4:5 · 1080 × 1350'), findsOneWidget);

        // 关闭「磁吸参考线」开关 -> 拖动角柄不再绘制 0.8px 磁吸辅助线
        await tester.tap(find.byKey(const Key('collage_magnetic_guides_switch')));
        await _pumpFrames(tester, 180);
        final brHandle2 = find.byKey(
          const ValueKey<String>('bbox_handle_bottom_right'),
        );
        final dragNoSnap = await tester.startGesture(tester.getCenter(brHandle2));
        await tester.pump(const Duration(milliseconds: 40));
        await dragNoSnap.moveBy(const Offset(36, 36));
        await tester.pump(const Duration(milliseconds: 60));
        expect(find.byKey(const Key('bbox_snap_guide_v')), findsNothing);
        expect(find.byKey(const Key('bbox_snap_guide_h')), findsNothing);
        await dragNoSnap.up();
        await _pumpFrames(tester, 180);

        // 重新打开磁吸参考线
        await tester.tap(find.byKey(const Key('collage_magnetic_guides_switch')));
        await _pumpFrames(tester, 160);

        // 4) 轻点画布外空白处 -> 自动隐藏选框与尺寸胶囊
        final stageRect = tester.getRect(find.byKey(const Key('collage_canvas_stage')));
        await tester.tapAt(stageRect.topLeft + const Offset(10, 10));
        await _pumpFrames(tester, 200);
        expect(find.byKey(const Key('bbox_selection_frame')), findsNothing);
        expect(find.byKey(const Key('bbox_dimension_capsule')), findsNothing);

        // 5) 重新选中照片后点击「保存相册」触发导出 -> 导出前自动隐藏选框，保证成片与预览 0 遮挡
        await tester.tap(slot0Finder);
        await _pumpFrames(tester, 220);
        expect(find.byKey(const Key('bbox_selection_frame')), findsOneWidget);

        await tester.tap(find.byKey(const Key('collage_save_gallery_btn')));
        await tester.pump();
        expect(
          find.byKey(const Key('bbox_selection_frame')),
          findsNothing,
          reason: '点击导出保存前应立刻自动隐藏选框，保证成片与预览 0 遮挡',
        );
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (!exportDoneCompleter.isCompleted &&
            DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 30));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
        }
        expect(
          exportDoneCompleter.isCompleted,
          isTrue,
          reason:
              '导出应在有界时间内到达完成事件，已观测阶段: ${exportEvents.map((e) => e.phase).toList()}',
        );
        final terminalEvent = await exportDoneCompleter.future;
        expect(terminalEvent.phase, equals('gallery_saved'));
        expect(terminalEvent.ok, isTrue);
        expect(
          exportEvents.map((e) => e.phase),
          containsAllInOrder(<String>[
            'started',
            'frame_settled',
            'png_captured',
            'temp_file_written',
            'gallery_saved',
          ]),
        );
        final pngEvent = exportEvents.firstWhere(
          (e) => e.phase == 'png_captured',
        );
        expect(pngEvent.width, greaterThan(0));
        expect(pngEvent.height, greaterThan(0));
        expect(pngEvent.fileSizeBytes, greaterThan(0));
        await _pumpFrames(tester, 200);
        expect(mediaCalls.any((c) => c.method == 'saveFileToGallery'), isTrue);

        // 6) 切换至旧照同框模板校验 collage_save_to_library_btn 完整保留
        final remoteTpl = find.byKey(
          ValueKey<String>(
            'collage_tpl_${CollageTemplateKind.remoteOldPhotoComposite.id}',
          ),
        );
        await tester.ensureVisible(remoteTpl);
        await tester.tap(remoteTpl);
        await _pumpFrames(tester, 220);
        expect(find.byKey(const Key('collage_save_to_library_btn')), findsOneWidget);
      });
    });

    testWidgets('平板竖屏 800×1280：轻点选图浮现 4 角柄与外置胶囊 + 底部快捷栏比例联动零溢出', (
      tester,
    ) async {
      await _runZeroError(tester, 'TabletPortraitBboxFlow', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const tabletPortrait = Size(800, 1280);
        tester.view.physicalSize = tabletPortrait;
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.seaSalt,
        );

        await tester.pumpWidget(
          _wrapViewport(
            size: tabletPortrait,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: f.lib,
              initialEntries: f.entries.take(2).toList(),
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        expect(find.byType(EditorialBoundingBoxEditor), findsOneWidget);
        expect(find.byKey(const Key('collage_tablet_bbox_inspector')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('collage_slot_1')));
        await _pumpFrames(tester, 240);
        expect(find.byKey(const Key('bbox_selection_frame')), findsOneWidget);
        expect(find.byKey(const Key('bbox_dimension_capsule')), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey<String>('collage_aspect_3_4')));
        await _pumpFrames(tester, 220);
        expect(find.text('3:4 · 1080 × 1440'), findsOneWidget);
      });
    });
  });

  group('4. EditorialBoundingBoxEditor 独立组件：贴底安全避让、平移磁吸与 6 套主题 + reduceMotion', () {
    testWidgets('贴近底缘自动避让不溢出 + 内部平移靠近中轴触发 0.8px 辅助线与轻震', (
      tester,
    ) async {
      await _runZeroError(tester, 'StandaloneBboxEdgeAvoidAndPanSnap', () async {
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.view.physicalSize = const Size(800, 600);
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.eveningCinema,
        );
        Offset currentOffset = const Offset(22.0, 20.0);
        double currentScale = 1.0;

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(800, 600),
            child: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 360,
                  height: 360,
                  child: StatefulBuilder(
                    builder: (context, setLocalState) {
                      return EditorialBoundingBoxEditor(
                        theme: theme,
                        selected: true,
                        // 刻意让选框贴近 360px 舞台底缘（bottom = 352），验证自动上翻避让
                        selectionRect: const Rect.fromLTWH(40, 120, 280, 232),
                        scale: currentScale,
                        offset: currentOffset,
                        aspectPreset: BoundingBoxAspectPreset.ratio3x4,
                        magneticGuidesEnabled: true,
                        onScaleChanged: (v) =>
                            setLocalState(() => currentScale = v),
                        onOffsetChanged: (o) =>
                            setLocalState(() => currentOffset = o),
                        child: ColoredBox(color: theme.surfaceSecondary),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 260);

        final editorRect = tester.getRect(find.byType(EditorialBoundingBoxEditor));
        final capsuleRect = tester.getRect(
          find.byKey(const Key('bbox_dimension_capsule')),
        );
        // 自动避让至选框顶边外侧留白，且 100% 落在舞台内部
        expect(capsuleRect.top, greaterThanOrEqualTo(editorRect.top));
        expect(capsuleRect.bottom, lessThanOrEqualTo(editorRect.top + 120.0));

        // 拖动选框内部回到中心轴附近 -> 吸附至 Offset.zero + 触发 0.8px 十字参考线与轻震
        hapticsCues.clear();
        final panSurface = find.byKey(const Key('bbox_pan_surface'));
        final panGesture = await tester.startGesture(
          tester.getCenter(panSurface),
        );
        await tester.pump(const Duration(milliseconds: 40));
        await panGesture.moveBy(const Offset(-20, -18));
        await tester.pump(const Duration(milliseconds: 60));

        expect(currentOffset, Offset.zero);
        expect(find.byKey(const Key('bbox_snap_guide_v')), findsOneWidget);
        expect(find.byKey(const Key('bbox_snap_guide_h')), findsOneWidget);
        expect(hapticsCues, contains('light_tap'));

        await panGesture.up();
        await _pumpFrames(tester, 160);
      });
    });

    testWidgets('全 6 套 GalleryThemePack 主题与 reduceMotion 无溢出零报错', (
      tester,
    ) async {
      await _runZeroError(tester, 'SixThemesAndReduceMotionMatrix', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const tabletSize = Size(1280, 800);
        tester.view.physicalSize = tabletSize;
        tester.view.devicePixelRatio = 1.0;

        for (final themeId in GalleryThemeId.values) {
          final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: themeId);
          await tester.pumpWidget(
            _wrapViewport(
              size: tabletSize,
              textScale: 1.3,
              disableAnimations: true,
              child: EditorialCollageStudioPage(
                key: ValueKey<String>('collage_theme_test_${themeId.storageValue}'),
                theme: theme,
                libraryStore: f.lib,
                initialEntries: f.entries.take(2).toList(),
              ),
            ),
          );
          await _pumpFrames(tester, 200);

          await tester.tap(find.byKey(const ValueKey<String>('collage_slot_0')));
          await _pumpFrames(tester, 120);
          expect(
            find.byKey(const Key('bbox_selection_frame')),
            findsOneWidget,
            reason: '${themeId.label} + reduceMotion 下应瞬切呈现选框',
          );
          expect(
            find.byKey(const Key('bbox_dimension_capsule')),
            findsOneWidget,
            reason: '${themeId.label} + reduceMotion 下应完整展示外置尺寸胶囊',
          );
        }
      });
    });
  });
}
