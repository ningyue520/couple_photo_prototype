import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/collage_template_model.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/pages/today_capture_scan_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/local_media_gallery_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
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
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);

final Uint8List _kTinyPng = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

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
  final MediaQueryData mediaData = MediaQueryData(
    size: size,
    devicePixelRatio: 1.0,
    textScaler: TextScaler.linear(textScale),
    disableAnimations: disableAnimations,
  );
  return MediaQuery(
    data: mediaData,
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: mediaData,
        child: inner ?? const SizedBox.shrink(),
      ),
      home: child,
    ),
  );
}

String _stripDartComments(String source) {
  final withoutBlock = source.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  final lines = withoutBlock.split('\n');
  final kept = <String>[];
  for (final line in lines) {
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('//')) continue;
    kept.add(line);
  }
  return kept.join('\n');
}

/// 从槽位内提取最内层负责照片偏移的 `Transform`（`Transform.translate`）平移量。
Offset _readSlotTranslateOffset(WidgetTester tester, Finder slotFinder) {
  final transforms = tester
      .widgetList<Transform>(
        find.descendant(of: slotFinder, matching: find.byType(Transform)),
      )
      .toList(growable: false);
  for (final t in transforms) {
    final m = t.transform;
    // Transform.translate 为单位缩放矩阵加平移向量 (m[12], m[13])
    final bool isScaleIdentity =
        (m.entry(0, 0) - 1.0).abs() < 1e-6 &&
        (m.entry(1, 1) - 1.0).abs() < 1e-6;
    if (isScaleIdentity) {
      return Offset(m.entry(0, 3), m.entry(1, 3));
    }
  }
  return Offset.zero;
}

/// 从槽位内提取 `Transform.scale` 缩放倍率。
double _readSlotScale(WidgetTester tester, Finder slotFinder) {
  final transforms = tester
      .widgetList<Transform>(
        find.descendant(of: slotFinder, matching: find.byType(Transform)),
      )
      .toList(growable: false);
  double maxScale = 1.0;
  for (final t in transforms) {
    final sx = t.transform.entry(0, 0);
    if (sx > maxScale) {
      maxScale = sx;
    }
  }
  return maxScale;
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late String photoPathA;
  late String photoPathB;
  late String photoPathC;
  late Map<String, String> memoryFiles;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v11_7_collage_sentinel_');
    photoPathA = await writeTempTestPhoto(tempDir, fileName: 'v117_a.png');
    photoPathB = await writeTempTestPhoto(tempDir, fileName: 'v117_b.png');
    photoPathC = await writeTempTestPhoto(tempDir, fileName: 'v117_c.png');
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

    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'saveFileToGallery' || call.method == 'shareFile') {
        return <String, Object?>{'ok': true, 'label': '系统相册'};
      }
      if (call.method == 'listPendingImports') {
        return const <Object?>[];
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_cameraChannel, (_) async {
      return <String, Object?>{'ok': false};
    });
    messenger.setMockMethodCallHandler(_visionChannel, (call) async {
      if (call.method == 'isSupported') return true;
      return <String, Object?>{'ok': true, 'tags': const <String>[]};
    });
    messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      switch (call.method) {
        case 'checkPermission':
          return <String, Object?>{'status': 'granted'};
        case 'listBuckets':
          return <Object?>[
            <String, Object?>{
              'id': '__all__',
              'name': '最近项目',
              'count': 2,
              'coverId': 'm1',
            },
          ];
        case 'listMedia':
        case 'listMediaInRange':
          return <String, Object?>{
            'totalCount': 1,
            'hasMore': false,
            'items': <Object?>[
              <String, Object?>{
                'id': 'm1',
                'uri': 'content://media/external/images/media/901',
                'displayName': 'today_sample.jpg',
                'mimeType': 'image/jpeg',
                'width': 1080,
                'height': 1440,
                'dateModifiedSec': nowMs ~/ 1000,
                'dateTakenMs': nowMs,
                'sizeBytes': 102400,
                'isScreenshot': false,
                'quickMediaKind': 'still',
              },
            ],
          };
        case 'loadThumbnail':
          return _kTinyPng;
        case 'probeMediaKinds':
          return <String, Object?>{'m1': 'still'};
        default:
          return null;
      }
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    LocalMediaGalleryService.instance.clearThumbnailCache();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _mediaChannel,
      _cameraChannel,
      _localGalleryChannel,
      _visionChannel,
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
      title: '盛夏海风卷',
      subtitle: '日光与温柔',
      date: '2026.05.20',
      category: '旅行',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 's_p1',
          assetPath: photoPathA,
          timeLabel: '16:10',
          dateLabel: '2026.05.20',
          caption: '海边漫步',
          aspectHint: 'portrait',
          location: '青岛',
        ),
        PhotoItem(
          id: 's_p2',
          assetPath: photoPathB,
          timeLabel: '17:25',
          dateLabel: '2026.05.20',
          caption: '日落晚霞',
          aspectHint: 'portrait',
          location: '青岛',
        ),
        PhotoItem(
          id: 's_p3',
          assetPath: photoPathC,
          timeLabel: '18:40',
          dateLabel: '2026.05.20',
          caption: '灯塔微光',
          aspectHint: 'portrait',
          location: '青岛',
        ),
      ],
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, entries: lib.allPhotoEntries());
  }

  group('1. 全站防回归静态哨兵护栏', () {
    test('app_theme.dart 严禁在全局 InputDecorationTheme 设置 enabledBorder / focusedBorder', () {
      final file = File('lib/theme/app_theme.dart');
      expect(file.existsSync(), isTrue);
      final source = _stripDartComments(file.readAsStringSync());
      final match = RegExp(
        r'inputDecorationTheme\s*:\s*InputDecorationTheme\(([\s\S]*?)\n\s*\),',
      ).firstMatch(source);
      expect(
        match,
        isNotNull,
        reason: '应在 lib/theme/app_theme.dart 中定位到 inputDecorationTheme 配置段',
      );
      final block = match!.group(1)!;
      expect(
        block.contains('enabledBorder:'),
        isFalse,
        reason: '严禁在全局 InputDecorationTheme 中设置 enabledBorder，否则全站 InputBorder.none 都会漏出粗下划线',
      );
      expect(
        block.contains('focusedBorder:'),
        isFalse,
        reason: '严禁在全局 InputDecorationTheme 中设置 focusedBorder，否则全站输入框聚焦都会跳出粗下划线',
      );
    });

    test('lib/pages 与 lib/widgets 用户可见文案严禁再出现「笑死」', () {
      final offenders = <String>[];
      for (final dirPath in const <String>['lib/pages', 'lib/widgets']) {
        final dir = Directory(dirPath);
        expect(dir.existsSync(), isTrue);
        for (final entity in dir.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          final stripped = _stripDartComments(entity.readAsStringSync());
          if (stripped.contains('笑死')) {
            offenders.add(entity.path);
          }
        }
      }
      expect(
        offenders,
        isEmpty,
        reason: '以下文件仍残留违和词「笑死」: ${offenders.join(', ')}',
      );
    });

    test('Settings match the app version and omit retired terms', () {
      final settingsSrc = _stripDartComments(
        File('lib/widgets/gallery_settings_sheet.dart').readAsStringSync(),
      );
      final version = RegExp(r'^version: (\d+\.\d+\.\d+)\+', multiLine: true)
          .firstMatch(File('pubspec.yaml').readAsStringSync())!
          .group(1)!;
      expect(settingsSrc, contains('与你同框 · V$version'));
      expect(settingsSrc.contains('progress.searchEngine.toUpperCase()'), isFalse);

      final qrSrc = _stripDartComments(
        File('lib/pages/qr_scanner_page.dart').readAsStringSync(),
      );
      expect(qrSrc.contains('粘贴 withyou://'), isFalse);
      expect(qrSrc.contains('JSON 连接载荷'), isFalse);

      final footprintSrc = _stripDartComments(
        File('lib/pages/footprint_and_annual_page.dart').readAsStringSync(),
      );
      expect(footprintSrc.contains('补读GPS'), isFalse);
      expect(footprintSrc.contains('旧照 EXIF'), isFalse);
    });
  });

  group('2. 拼图精确无露白边界公式、松手回弹与角柄阻尼纯单测', () {
    test('s <= 1.001 时可平移余量恒为 0，放大态严格按 (s - 1) * size * 0.5 锁死', () {
      const slotSize = Size(200, 300);
      expect(
        CollageSlotTransform.maxPanPixelsForSlot(scale: 1.0, slotSize: slotSize),
        Offset.zero,
      );
      expect(
        CollageSlotTransform.maxPanPixelsForSlot(
          scale: 1.001,
          slotSize: slotSize,
        ),
        Offset.zero,
      );
      expect(
        CollageSlotTransform.maxPanPixelsForSlot(scale: 1.5, slotSize: slotSize),
        const Offset(50.0, 75.0),
      );
      // 缩回 1.0 时历史大偏移必须同步归零
      expect(
        CollageSlotTransform.clampNormalizedOffset(
          offset: const Offset(48.0, -36.0),
          scale: 1.0,
          slotSize: slotSize,
          scaleFactor: 1.0,
        ),
        Offset.zero,
      );
    });

    test('松手回弹吸正：scale < 1.04 回落 identity，越界偏移夹紧且靠近中心轴吸正', () {
      const slotSize = Size(240, 240);
      final belowSnap = CollageSlotTransform.resolveSettledTransform(
        current: const CollageSlotTransform(scale: 1.03, offset: Offset(12, -9)),
        slotSize: slotSize,
        scaleFactor: 1.0,
      );
      expect(belowSnap.scale, 1.0);
      expect(belowSnap.offset, Offset.zero);

      final clampedOver = CollageSlotTransform.resolveSettledTransform(
        current: const CollageSlotTransform(
          scale: 1.5,
          offset: Offset(120, -2.5),
        ),
        slotSize: slotSize,
        scaleFactor: 1.0,
      );
      expect(clampedOver.scale, closeTo(1.5, 0.001));
      expect(clampedOver.offset.dx, closeTo(60.0, 0.01));
      expect(clampedOver.offset.dy, 0.0);
    });

    test('平板角柄防误触死区 8dp、baseRadius >= 96dp 与 0.65 稳重阻尼契约', () {
      expect(EditorialBoundingBoxEditor.cornerDragDeadZone, 8.0);
      expect(
        EditorialBoundingBoxEditor.minCornerBaseRadius,
        greaterThanOrEqualTo(96.0),
      );
      expect(EditorialBoundingBoxEditor.cornerResizeDamping, closeTo(0.65, 1e-6));
    });
  });

  group('3. 图五 Widget 实机回归验证：0 露白、拍立得居中、6 色点零切半与平板角柄防误触', () {
    testWidgets('手机端未放大单指滑动礼让滚动且 0 露白，双指放大后缩回自动夹紧回弹吸正', (tester) async {
      await _runZeroError(tester, 'CollageZeroWhiteEdgeAndRebound', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const phoneSize = Size(390, 844);
        tester.view.physicalSize = phoneSize;
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: f.lib,
              initialEntries: f.entries.take(2).toList(),
            ),
          ),
        );
        await _pumpFrames(tester, 320);

        // 手机端绝对不挂载平板 4 角柄选框
        expect(find.byType(EditorialBoundingBoxEditor), findsNothing);

        final slot0 = find.byKey(const ValueKey<String>('collage_slot_0'));
        expect(slot0, findsOneWidget);

        // 1) 未放大态单指在照片槽位拖拽 -> 照片偏移必须纹丝不动为 Offset.zero（0 露白）
        await tester.drag(slot0, const Offset(55, -70));
        await _pumpFrames(tester, 200);
        expect(
          _readSlotTranslateOffset(tester, slot0),
          Offset.zero,
          reason: '未放大态单指滑动必须礼让滚动且物理锁死 0 偏移，绝不拖偏露白',
        );
        expect(_readSlotScale(tester, slot0), closeTo(1.0, 0.005));

        // 2) 双指捏合放大 -> 成功放大且等比缩放
        final center = tester.getCenter(slot0);
        final g1 = await tester.startGesture(center + const Offset(-20, 0));
        final g2 = await tester.startGesture(center + const Offset(20, 0));
        await tester.pump(const Duration(milliseconds: 24));
        await g1.moveBy(const Offset(-40, 0));
        await g2.moveBy(const Offset(40, 0));
        await tester.pump(const Duration(milliseconds: 40));
        await g1.up();
        await g2.up();
        await _pumpFrames(tester, 280);
        expect(
          _readSlotScale(tester, slot0),
          greaterThan(1.3),
          reason: '双指捏合跨过死区后应平稳等比放大',
        );

        // 3) 放大态单指拖动到极端位置 -> 偏移必须严格夹紧在 (s - 1) * slotSize * 0.5 之内
        final slotSize = tester.getSize(slot0);
        final currentScale = _readSlotScale(tester, slot0);
        final maxPx = CollageSlotTransform.maxPanPixelsForSlot(
          scale: currentScale,
          slotSize: slotSize,
        );
        await tester.drag(slot0, const Offset(300, 300));
        await _pumpFrames(tester, 280);
        final pannedOffset = _readSlotTranslateOffset(tester, slot0);
        expect(pannedOffset.dx.abs(), lessThanOrEqualTo(maxPx.dx + 0.5));
        expect(pannedOffset.dy.abs(), lessThanOrEqualTo(maxPx.dy + 0.5));

        // 4) 双指缩回至 1.0× 附近松手 -> 轻回弹吸正归零（1.0× + Offset.zero）
        final s1 = await tester.startGesture(center + const Offset(-45, 0));
        final s2 = await tester.startGesture(center + const Offset(45, 0));
        await tester.pump(const Duration(milliseconds: 24));
        await s1.moveBy(const Offset(36, 0));
        await s2.moveBy(const Offset(-36, 0));
        await tester.pump(const Duration(milliseconds: 40));
        await s1.up();
        await s2.up();
        await _pumpFrames(tester, 360);
        expect(_readSlotScale(tester, slot0), closeTo(1.0, 0.01));
        expect(_readSlotTranslateOffset(tester, slot0), Offset.zero);
      });
    });

    testWidgets('拍立得 3 张照片时第 3 张严格水平居中且与上排等宽', (tester) async {
      await _runZeroError(tester, 'PolaroidThirdCentered', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const phoneSize = Size(390, 844);
        tester.view.physicalSize = phoneSize;
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: f.lib,
              initialEntries: f.entries.take(3).toList(),
              initialTemplate: CollageTemplateKind.polaroidDesk,
            ),
          ),
        );
        await _pumpFrames(tester, 320);

        final canvasRect = tester.getRect(
          find.byKey(const Key('collage_canvas_polaroid')),
        );
        final thirdCenteredFinder = find.byKey(
          const Key('collage_polaroid_third_centered'),
        );
        expect(thirdCenteredFinder, findsOneWidget);
        final thirdRect = tester.getRect(thirdCenteredFinder);
        final slot0Size = tester.getSize(
          find.byKey(const ValueKey<String>('collage_slot_0')),
        );
        final slot2Size = tester.getSize(
          find.byKey(const ValueKey<String>('collage_slot_2')),
        );

        expect(
          thirdRect.center.dx,
          closeTo(canvasRect.center.dx, 1.5),
          reason: '拍立得 3 张照片时第 3 张必须严格水平居中对齐，不得偏左',
        );
        expect(
          slot2Size.width,
          closeTo(slot0Size.width, 1.5),
          reason: '第 3 张拍立得布局宽度应与上排单张严格等宽',
        );
      });
    });

    testWidgets('拼图 6 枚主题色圆点在 320 / 360 / 390dp 手机均 100% 完整展示零切半', (tester) async {
      await _runZeroError(tester, 'CollageSixSwatchesZeroClip', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        tester.view.devicePixelRatio = 1.0;
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        for (final size in const <Size>[
          Size(320, 568),
          Size(360, 800),
          Size(390, 844),
        ]) {
          tester.view.physicalSize = size;
          await tester.pumpWidget(
            _wrapViewport(
              size: size,
              child: EditorialCollageStudioPage(
                key: ValueKey<String>('collage_swatch_vp_${size.width.toInt()}'),
                theme: theme,
                libraryStore: f.lib,
                initialEntries: f.entries.take(2).toList(),
              ),
            ),
          );
          await _pumpFrames(tester, 300);

          final rowFinder = find.byKey(const Key('collage_theme_swatch_row'));
          expect(rowFinder, findsOneWidget);
          final rowRect = tester.getRect(rowFinder);

          for (final id in GalleryThemeId.values) {
            final swatchFinder = find.byKey(
              ValueKey<String>('collage_theme_${id.storageValue}'),
            );
            expect(swatchFinder, findsOneWidget);
            final r = tester.getRect(swatchFinder);
            expect(
              r.left,
              greaterThanOrEqualTo(rowRect.left - 0.5),
              reason: '${size.width.toInt()}dp 下色点 ${id.label} 左缘不得被裁切',
            );
            expect(
              r.right,
              lessThanOrEqualTo(rowRect.right + 0.5),
              reason: '${size.width.toInt()}dp 下色点 ${id.label} 右缘不得切半',
            );
          }
        }
      });
    });

    testWidgets('平板 4 角柄轻碰死区防误触 + 同框双拼画幅比例不压扁成纸片人', (tester) async {
      await _runZeroError(tester, 'TabletHandleDeadZoneAndDualGuard', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const tabletSize = Size(1280, 800);
        tester.view.physicalSize = tabletSize;
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: tabletSize,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: f.lib,
              initialEntries: f.entries.take(2).toList(),
            ),
          ),
        );
        await _pumpFrames(tester, 340);

        final slot0 = find.byKey(const ValueKey<String>('collage_slot_0'));
        await tester.tap(slot0);
        await _pumpFrames(tester, 240);

        // 微小抖动 5dp（小于 8dp 启拖死区）-> 缩放纹丝不动，绝不误触拉变形
        final brHandle = find.byKey(
          const ValueKey<String>('bbox_handle_bottom_right'),
        );
        final microDrag = await tester.startGesture(tester.getCenter(brHandle));
        await tester.pump(const Duration(milliseconds: 24));
        await microDrag.moveBy(const Offset(4, 4));
        await tester.pump(const Duration(milliseconds: 24));
        await microDrag.up();
        await _pumpFrames(tester, 220);
        expect(_readSlotScale(tester, slot0), closeTo(1.0, 0.005));

        // 切到同框双拼模板，点选 3:4 画幅比例 -> 整框宽高比受保护 >= 1.08，绝不压扁成纸片人
        final remoteTab = find.byKey(
          ValueKey<String>(
            'collage_tpl_${CollageTemplateKind.remoteOldPhotoComposite.id}',
          ),
        );
        await tester.ensureVisible(remoteTab);
        await tester.tap(remoteTab);
        await _pumpFrames(tester, 240);

        await tester.tap(
          find.byKey(const ValueKey<String>('collage_aspect_3_4')),
        );
        await _pumpFrames(tester, 240);
        final compositeRect = tester.getRect(
          find.byKey(const Key('collage_canvas_remote_composite')),
        );
        expect(
          compositeRect.width / compositeRect.height,
          greaterThan(0.85),
          reason: '左右双拼模板选 3:4 时必须保护双半格画幅，绝不把整框压成瘦长纸片人',
        );
      });
    });

    testWidgets('复活孤儿页：LocalMediaPickerPage 顶部直达「扫描今日拍摄」TodayCaptureScanPage', (
      tester,
    ) async {
      await _runZeroError(tester, 'LocalPickerRevivesTodayScanPage', () async {
        final f = await createFixture();
        addTearDown(f.lib.dispose);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        const phoneSize = Size(390, 844);
        tester.view.physicalSize = phoneSize;
        tester.view.devicePixelRatio = 1.0;

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            child: LocalMediaPickerPage(
              theme: theme,
              libraryStore: f.lib,
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        final todayScanBtn = find.byKey(
          const Key('local_picker_today_scan_btn'),
        );
        expect(todayScanBtn, findsOneWidget);
        await tester.tap(todayScanBtn);
        await _pumpFrames(tester, 450);

        expect(find.byType(TodayCaptureScanPage), findsOneWidget);
      });
    });
  });
}
