import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_postcard_back.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:couple_photo_prototype/widgets/create_album_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/photo_zoom_route.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');
const EventChannel _soundEventChannel = EventChannel(
  'couple_photo_prototype/sound_events',
);
const EventChannel _motionPlayerEventChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);

Future<void> _pumpFrames(WidgetTester tester, int totalMs) async {
  const stepMs = 50;
  final count = (totalMs / stepMs).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

Future<File> _writePng(
  Directory dir,
  String name, {
  int width = 120,
  int height = 160,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(const Color(0xFF4B6D8E), BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes.buffer.asUint8List());
  return file;
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    SoundService.instance.isMuted.value = false;
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, (_) async => null);
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _soundEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _motionPlayerEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  tearDown(() {
    SoundService.instance.isMuted.value = false;
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_soundEventChannel, null);
    messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
  });

  testWidgets(
    'PhotoViewerPage 移走最后 1 张自动退回不黑屏，末页移走夹紧索引不越界',
    (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_viewer_move_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final f1 = await tester.runAsync(() => _writePng(dir!, 'm1.png'));
      final f2 = await tester.runAsync(() => _writePng(dir!, 'm2.png'));

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      final p1 = PhotoItem(
        id: 'mv1',
        assetPath: f1!.path,
        timeLabel: '10:00',
        caption: '图1',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final p2 = PhotoItem(
        id: 'mv2',
        assetPath: f2!.path,
        timeLabel: '10:05',
        caption: '图2',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final srcAlbum = AlbumModel(
        albumId: 'src_album',
        title: '源相册',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'mv1',
        closingLine: '',
        photos: <PhotoItem>[p1, p2],
      );
      final dstAlbum = AlbumModel(
        albumId: 'dst_album',
        title: '目标相册',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: '',
        closingLine: '',
        photos: const <PhotoItem>[],
      );
      await library.load(initialSeedAlbum: srcAlbum);
      library.createAlbum(title: dstAlbum.title, subtitle: '');
      final realDst = library.albums.last;
      await interactions.load();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    final latestSrc = library.albumById('src_album')!;
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => PhotoViewerPage(
                          entries: latestSrc.photos
                              .map((p) => LibraryPhotoEntry(album: latestSrc, photo: p))
                              .toList(),
                          initialIndex: 1,
                          interactionStore: interactions,
                          libraryStore: library,
                          thumbnailProviders: const <String, ImageProvider>{},
                          onRequestMovePhoto: (ctx, entry) async {
                            library.movePhotos(
                              fromAlbumId: entry.album.albumId,
                              toAlbumId: realDst.albumId,
                              photoIds: <String>[entry.photo.id],
                            );
                          },
                        ),
                      ),
                    );
                  },
                  child: const Text('打开看图页'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开看图页'));
      await _pumpFrames(tester, 450);
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(find.text('02 / 02'), findsOneWidget);

      // 移走第 2 张（末页） -> 索引夹紧为 01 / 01，不越界
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 450);
      await tester.tap(find.text('移动到其他相册'));
      await _pumpFrames(tester, 450);

      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(find.text('01 / 01'), findsOneWidget);
      expect(library.albumById(realDst.albumId)?.photos.length, 1);

      // 移走最后 1 张 -> 自动退回底层首页，绝不黑屏死页
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 450);
      await tester.tap(find.text('移动到其他相册'));
      await _pumpFrames(tester, 600);

      expect(find.byType(PhotoViewerPage), findsNothing);
      expect(find.text('打开看图页'), findsOneWidget);
      expect(library.albumById(realDst.albumId)?.photos.length, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'PhotoViewerPage 删除最后 1 张遇持久化失败仍安全退出看图页，绝不黑屏卡死',
    (tester) async {
      var failWrite = true;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return !failWrite; // 首次强制写盘失败，随后恢复正常写盘
      });
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_viewer_del_fail_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final f1 = await tester.runAsync(() => _writePng(dir!, 'df1.png'));

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      final photo = PhotoItem(
        id: 'df1',
        assetPath: f1!.path,
        timeLabel: '11:00',
        caption: '孤图',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final album = AlbumModel(
        albumId: 'df_album',
        title: '单图相册',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'df1',
        closingLine: '',
        photos: <PhotoItem>[photo],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => PhotoViewerPage(
                          entries: <LibraryPhotoEntry>[
                            LibraryPhotoEntry(album: album, photo: photo),
                          ],
                          initialIndex: 0,
                          interactionStore: interactions,
                          libraryStore: library,
                          thumbnailProviders: const <String, ImageProvider>{},
                        ),
                      ),
                    );
                  },
                  child: const Text('打开单图'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开单图'));
      await _pumpFrames(tester, 450);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 450);
      await tester.tap(find.text('删除这张照片'));
      await _pumpFrames(tester, 600);

      // V7.0 原子软删：写盘失败自动回滚保留原照片，看图页保持正常展示绝不黑屏卡死
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(library.albumById('df_album')!.photos.length, 1);
      expect(tester.takeException(), isNull);

      // 恢复写盘能力后再次删除最后 1 张：安全移入 30 天回收站并自动退出看图页
      failWrite = false;
      await _pumpFrames(tester, 2000);
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 450);
      await tester.tap(find.text('删除这张照片'));
      await _pumpFrames(tester, 600);

      expect(find.byType(PhotoViewerPage), findsNothing);
      expect(find.text('打开单图'), findsOneWidget);
      expect(library.trashCount, 1);
      expect(tester.takeException(), isNull);
      await _pumpFrames(tester, 5500);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'PhotoZoomRoute reduceMotion 下主图零隐身闪现，且切页/下拉后退场清理 hiddenSourcePhotoId',
    (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_zoom_route_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final f1 = await tester.runAsync(() => _writePng(dir!, 'z1.png'));
      final f2 = await tester.runAsync(() => _writePng(dir!, 'z2.png'));

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      final hiddenNotifier = ValueNotifier<String?>(null);
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      addTearDown(hiddenNotifier.dispose);

      final p1 = PhotoItem(
        id: 'zp1',
        assetPath: f1!.path,
        timeLabel: '10:00',
        caption: 'z1',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final p2 = PhotoItem(
        id: 'zp2',
        assetPath: f2!.path,
        timeLabel: '10:01',
        caption: 'z2',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final album = AlbumModel(
        albumId: 'z_album',
        title: '缩放路由测试',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'zp1',
        closingLine: '',
        photos: <PhotoItem>[p1, p2],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      bool? capturedHideAtFrame0;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(390, 844),
            disableAnimations: true,
          ),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      final handle = PhotoZoomHandle(
                        initialPhoto: p1,
                        initialProvider: FileImage(f1),
                        sourceRadius: 12,
                      );
                      Navigator.of(context).push<void>(
                        PhotoZoomRoute(
                          handle: handle,
                          resolveSourceRect: (_) => const Rect.fromLTWH(20, 80, 100, 100),
                          hiddenPhotoIdNotifier: hiddenNotifier,
                          pageBuilder: (_, _, hideViewerPhoto) {
                            capturedHideAtFrame0 ??= hideViewerPhoto.value;
                            return PhotoViewerPage(
                              entries: <LibraryPhotoEntry>[
                                LibraryPhotoEntry(album: album, photo: p1),
                                LibraryPhotoEntry(album: album, photo: p2),
                              ],
                              initialIndex: 0,
                              interactionStore: interactions,
                              libraryStore: library,
                              thumbnailProviders: const <String, ImageProvider>{},
                              zoomHandle: handle,
                              hideViewerPhotoNotifier: hideViewerPhoto,
                              hiddenSourcePhotoIdNotifier: hiddenNotifier,
                            );
                          },
                        ),
                      );
                    },
                    child: const Text('打开减弱动态看图'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开减弱动态看图'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(capturedHideAtFrame0, isFalse);
      expect(hiddenNotifier.value, isNull);

      await _pumpFrames(tester, 350);
      // 模拟直接设置 hiddenNotifier 并在切页时验证自动清除
      hiddenNotifier.value = 'zp1';
      await tester.drag(
        find.byType(ExtendedImageGesturePageView),
        const Offset(-320, 0),
      );
      await _pumpFrames(tester, 450);
      expect(hiddenNotifier.value, isNull);

      await tester.tap(find.byTooltip('返回'));
      await _pumpFrames(tester, 450);
      expect(hiddenNotifier.value, isNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );

  testWidgets(
    'AlbumPage 下滑吸顶后删空所有照片，顶部悬浮导航栏与加图按钮自动恢复且空态禁用管理',
    (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (_) async => true);
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_album_pin_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final photos = <PhotoItem>[];
      for (var i = 0; i < 6; i++) {
        final f = await tester.runAsync(() => _writePng(dir!, 'ap_$i.png'));
        photos.add(
          PhotoItem(
            id: 'ap_$i',
            assetPath: f!.path,
            timeLabel: '10:0$i',
            caption: '照片$i',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        );
      }
      final album = AlbumModel(
        albumId: 'pin_album',
        title: '吸顶测试相册',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'ap_0',
        closingLine: '',
        photos: photos,
      );
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      // 向下滚动超过 heroHeight 使顶部悬浮导航栏隐藏 (_isHeaderPinned = true)
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -520));
      await _pumpFrames(tester, 350);
      expect(find.text('加图'), findsNothing);

      // 直接通过 store 清空该相册所有照片（模拟批量删光/移走）
      await library.deletePhotos(
        albumId: album.albumId,
        photoIds: photos.map((p) => p.id).toList(),
      );
      await _pumpFrames(tester, 350);

      // 顶部悬浮栏及「加图」按钮必须恢复可见，且「管理」不可进入多选
      expect(find.text('加图'), findsOneWidget);
      await tester.tap(find.text('管理'));
      await tester.pump();
      expect(find.text('完成'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'HomeShellPage 时间流多选模式：0 照片禁用选择、切空筛选自动退出并支持 PopScope 返回退出多选',
    (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_timeline_sel_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final f1 = await tester.runAsync(() => _writePng(dir!, 'ts1.png'));
      final album = AlbumModel(
        albumId: 'ts_album',
        title: '时间流相册',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'ts1',
        closingLine: '',
        photos: <PhotoItem>[
          PhotoItem(
            id: 'ts1',
            assetPath: f1!.path,
            timeLabel: '12:00',
            caption: '静图',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        ],
      );
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      // 切到「照片」Tab
      await tester.tap(find.text('照片'));
      await _pumpFrames(tester, 350);

      // 进入多选
      await tester.tap(find.text('选择'));
      await _pumpFrames(tester, 300);
      expect(find.text('完成'), findsOneWidget);

      // 系统返回键（maybePop）应先退出多选恢复 Dock（返回 true 表示路由消费拦截了退出）
      final popped = await Navigator.of(
        tester.element(find.byType(HomeShellPage)),
      ).maybePop();
      await _pumpFrames(tester, 300);
      expect(popped, isTrue);
      expect(find.byType(HomeShellPage), findsOneWidget);
      expect(find.text('选择'), findsOneWidget);

      // 再进多选，然后切到无结果的「动态」筛选 -> 自动退出多选模式
      await tester.tap(find.text('选择'));
      await _pumpFrames(tester, 300);
      expect(find.text('完成'), findsOneWidget);

      await tester.tap(find.byKey(const Key('timeline_filter_motion')));
      await _pumpFrames(tester, 300);
      expect(find.text('完成'), findsNothing);
      expect(find.text('查看全部照片'), findsOneWidget);

      // 空结果时点「选择」不可开启多选
      await tester.tap(find.text('选择'));
      await tester.pump();
      expect(find.text('完成'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'MemoryPlayerPage 快速关闭重开时，旧路由延迟 dispose 不误杀新剧场音乐与防息屏，且退出恢复交互静音状态',
    (tester) async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(_soundChannel, (call) async {
        calls.add('sound:${call.method}:${call.arguments}');
        return null;
      });
      messenger.setMockMethodCallHandler(_wakelockChannel, (call) async {
        calls.add('wakelock:${call.method}');
        return null;
      });
      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        calls.add('motion:${call.method}');
        return true;
      });
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });

      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_theater_iso_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final f1 = await tester.runAsync(() => _writePng(dir!, 'th1.png'));
      final album = AlbumModel(
        albumId: 'th_album',
        title: '剧场隔离测试',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'th1',
        closingLine: '',
        photos: <PhotoItem>[
          PhotoItem(
            id: 'th1',
            assetPath: f1!.path,
            timeLabel: '19:00',
            caption: '日落',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
        ],
      );
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 场景 A：两个剧场实例快速交替，先启动新剧场再销毁旧剧场，旧剧场 dispose 不得调用 stopAmbient/disable/disposeTexture
      final k1 = GlobalKey();
      final k2 = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: <Widget>[
              MemoryPlayerPage(
                key: k1,
                album: album,
                store: interactions,
                libraryStore: library,
              ),
            ],
          ),
        ),
      );
      await _pumpFrames(tester, 450);
      // 打开第二个剧场实例（模拟退场动画尚未 dispose 时立刻再进新剧场）
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: <Widget>[
              MemoryPlayerPage(
                key: k1,
                album: album,
                store: interactions,
                libraryStore: library,
              ),
              MemoryPlayerPage(
                key: k2,
                album: album,
                store: interactions,
                libraryStore: library,
              ),
            ],
          ),
        ),
      );
      await _pumpFrames(tester, 450);
      calls.clear();

      // 移除旧剧场 k1（保留 k2）
      await tester.pumpWidget(
        MaterialApp(
          home: Stack(
            children: <Widget>[
              MemoryPlayerPage(
                key: k2,
                album: album,
                store: interactions,
                libraryStore: library,
              ),
            ],
          ),
        ),
      );
      await _pumpFrames(tester, 200);

      expect(calls.any((c) => c.startsWith('sound:stopAmbient')), isFalse);
      expect(calls.any((c) => c == 'wakelock:disable'), isFalse);
      expect(calls.any((c) => c == 'motion:dispose'), isFalse);

      // 场景 B：在 k2 内点静音再正常退出 k2，应自动恢复进入剧场前的非静音态
      await tester.tap(find.byTooltip('静音'));
      await _pumpFrames(tester, 150);
      expect(SoundService.instance.isMuted.value, isTrue);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(SoundService.instance.isMuted.value, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'MemorySearchSheet 本地图片缺失时 errorBuilder 容错不抛异常；FloatingCrystalPostcard 矮屏弹软键盘零溢出',
    (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      const brokenPhoto = PhotoItem(
        id: 'broken_1',
        assetPath: '/nonexistent/path/missing_photo.photo',
        timeLabel: '14:00',
        caption: '缺失照片搜索关键词',
        aspectHint: 'portrait',
        location: '旧站台',
        isLightTone: false,
      );
      final album = AlbumModel(
        albumId: 'broken_album',
        title: '损坏图片相册',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'broken_1',
        closingLine: '',
        photos: const <PhotoItem>[brokenPhoto],
      );
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      // 1. 测试搜索缩略图 errorBuilder
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMemorySearchSheet(
                  context,
                  libraryStore: library,
                  interactionStore: interactions,
                  theme: AdaptivePhotoTheme.fallbackDark,
                  onOpenAlbum: (_) {},
                  onOpenPhoto: (_, _) {},
                ),
                child: const Text('搜回忆'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('搜回忆'));
      await _pumpFrames(tester, 350);
      await tester.enterText(find.byType(TextField), '缺失照片');
      await _pumpFrames(tester, 200);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 80)),
      );
      await _pumpFrames(tester, 200);
      expect(find.byIcon(Icons.broken_image_outlined), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. 测试明信片背面在矮屏（360x520 + viewInsets.bottom=240）零溢出
      final textCtrl = TextEditingController();
      final scrollCtrl = ScrollController();
      addTearDown(textCtrl.dispose);
      addTearDown(scrollCtrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 520),
              viewInsets: EdgeInsets.only(bottom: 240),
            ),
            child: Scaffold(
              resizeToAvoidBottomInset: false,
              body: Padding(
                padding: const EdgeInsets.only(bottom: 240),
                child: FloatingCrystalPostcard(
                  photo: brokenPhoto,
                  whispers: const <WhisperNote>[
                    WhisperNote(
                      author: '我',
                      text: '哪怕屏幕很矮也不应该溢出',
                      timeLabel: '14:10',
                    ),
                  ],
                  activeAuthor: '我',
                  authorOptions: const <String>['我', '你'],
                  theme: AdaptivePhotoTheme.fallbackDark,
                  tilt: Offset.zero,
                  textController: textCtrl,
                  scrollController: scrollCtrl,
                  onAuthorChanged: (_) {},
                  onSubmit: () {},
                  onFlipBack: () {},
                  onExportPostcard: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    '批量整理未改任何字段给轻提示且保留选区；PostcardExportSheet 透传真实错误码；CreateAlbumSheet 写盘失败回滚草稿',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. 批量整理未改字段保留选区
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v72_batch_empty_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) await dir.delete(recursive: true);
        });
      });
      final f1 = await tester.runAsync(() => _writePng(dir!, 'be1.png'));
      final photo = PhotoItem(
        id: 'be1',
        assetPath: f1!.path,
        timeLabel: '10:00',
        caption: '照片',
        aspectHint: 'portrait',
        isLightTone: false,
      );
      final album = AlbumModel(
        albumId: 'be_album',
        title: '批量整理测试',
        date: '2026.12.04',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: 'be1',
        closingLine: '',
        photos: <PhotoItem>[photo],
      );
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await _pumpFrames(tester, 350);

      await tester.tap(find.text('管理'));
      await _pumpFrames(tester, 250);
      await tester.tap(find.byType(GalleryPhotoCard).first);
      await _pumpFrames(tester, 250);
      await tester.tap(find.byKey(const Key('album_selection_more_btn')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('album_selection_batch_edit_tile')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.text('应用'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('未填写地点或日期，已保留当前选区'), findsOneWidget);
      // 依然处于多选状态（未静默清空选区）
      expect(find.text('完成'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));

      // 2. PostcardExportSheet 保存失败透传 permission_denied 真实错误码
      var saveInvoked = false;
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'saveImageToGallery') {
          saveInvoked = true;
          return <String, Object?>{
            'ok': false,
            'errorCode': 'permission_denied',
          };
        }
        return true;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPostcardExportSheet(
                  context,
                  entry: LibraryPhotoEntry(album: album, photo: photo),
                  libraryStore: library,
                  interactionStore: interactions,
                  theme: AdaptivePhotoTheme.fallbackDark,
                ),
                child: const Text('导出明信片'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('导出明信片'));
      await _pumpFrames(tester, 350);
      await tester.tap(find.text('保存到相册'));
      await tester.pump(const Duration(milliseconds: 300));
      for (var i = 0; i < 20 && !saveInvoked; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await _pumpFrames(tester, 150);
      expect(saveInvoked, isTrue);
      expect(find.text('请先授予相册保存权限后再试'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));

      // 3. CreateAlbumSheet 写盘失败回滚新建草稿相册
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return false; // 强制写盘失败
      });
      final initialAlbumCount = library.albums.length;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showCreateOrEditAlbumSheet(
                  context,
                  libraryStore: library,
                  theme: AdaptivePhotoTheme.fallbackDark,
                ),
                child: const Text('新建相册弹窗'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('新建相册弹窗'));
      await _pumpFrames(tester, 350);
      await tester.enterText(find.byType(TextField).first, '失败回滚相册');
      await tester.tap(find.text('创建相册'));
      await _pumpFrames(tester, 450);

      expect(find.text('相册保存失败，请稍后重试'), findsOneWidget);
      expect(library.albums.length, initialAlbumCount);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final bool reduceMotion in const <bool>[false, true]) {
    testWidgets(
      'PhotoViewerPage 翻页后再翻至明信片背面再翻回正面稳居新页码绝不跳回初始页（${reduceMotion ? "reduceMotion" : "常规3D"}）',
      (tester) async {
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          return call.method == 'read' ? null : true;
        });

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final dir = await tester.runAsync(
          () => Directory.systemTemp.createTemp(
            reduceMotion ? 'v73_flip_rm_' : 'v73_flip_3d_',
          ),
        );
        addTearDown(() async {
          PaintingBinding.instance.imageCache.clear();
          await tester.runAsync(() async {
            if (dir != null && dir.existsSync()) {
              await dir.delete(recursive: true);
            }
          });
        });

        final files = <File>[];
        for (var i = 1; i <= 4; i++) {
          final f = await tester.runAsync(() => _writePng(dir!, 'p$i.png'));
          files.add(f!);
        }

        final captions = <String>['图一·出发', '图二·海风', '图三·黄昏', '图四·星夜'];
        final photos = <PhotoItem>[
          for (var i = 0; i < 4; i++)
            PhotoItem(
              id: 'flip_p_${i + 1}',
              assetPath: files[i].path,
              timeLabel: '10:0$i',
              caption: captions[i],
              aspectHint: 'portrait',
              isLightTone: false,
            ),
        ];
        final album = AlbumModel(
          albumId: 'flip_keep_page_album',
          title: '翻面保页相册',
          date: '2026.12.05',
          subtitle: '',
          coupleLabel: '我 & 你',
          coverPhotoId: photos.first.id,
          closingLine: '',
          photos: photos,
        );

        final library = AlbumLibraryStore();
        final interactions = MemoryInteractionStore();
        addTearDown(library.dispose);
        addTearDown(interactions.dispose);
        await library.load(initialSeedAlbum: album);
        await interactions.load();

        final entries = photos
            .map((p) => LibraryPhotoEntry(album: album, photo: p))
            .toList(growable: false);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                disableAnimations: reduceMotion,
              ),
              child: child!,
            ),
            home: PhotoViewerPage(
              entries: entries,
              initialIndex: 2, // 03 / 04
              interactionStore: interactions,
              libraryStore: library,
              thumbnailProviders: const <String, ImageProvider>{},
            ),
          ),
        );
        await _pumpFrames(tester, 450);

        // 1) 初始打开应停在第 3 张（03 / 04）
        expect(find.text('03 / 04'), findsOneWidget);
        expect(find.textContaining('图三·黄昏'), findsOneWidget);

        // 2) 向左横滑翻页到第 4 张（04 / 04）
        await tester.fling(
          find.byType(ExtendedImageGesturePageView),
          const Offset(-320, 0),
          1000,
        );
        await _pumpFrames(tester, 650);
        expect(find.text('04 / 04'), findsOneWidget);
        expect(find.textContaining('图四·星夜'), findsOneWidget);
        expect(find.text('03 / 04'), findsNothing);

        // 3) 翻转至明信片背面（断言明信片背面对应的正是第 4 张图）
        await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
        await _pumpFrames(tester, 900);
        final postcardFinder = find.byType(FloatingCrystalPostcard);
        expect(postcardFinder, findsOneWidget);
        expect(
          tester.widget<FloatingCrystalPostcard>(postcardFinder).photo.id,
          'flip_p_4',
        );

        // 4) 再翻回正面：必须稳稳停在 04 / 04（图四·星夜），绝不跳回 03 / 04
        await tester.tap(find.text('下拉翻回正面'));
        await _pumpFrames(tester, 900);
        expect(find.byType(FloatingCrystalPostcard), findsNothing);
        expect(find.text('04 / 04'), findsOneWidget);
        expect(find.textContaining('图四·星夜'), findsOneWidget);
        expect(find.text('03 / 04'), findsNothing);
        expect(find.textContaining('图三·黄昏'), findsNothing);

        final pageView = tester.widget<ExtendedImageGesturePageView>(
          find.byType(ExtendedImageGesturePageView),
        );
        expect(pageView.controller.hasClients, isTrue);
        expect(pageView.controller.page, closeTo(3.0, 0.05));

        // 5) 翻回正面后正面手势翻页依然完全正常，可右滑回到 03 / 04
        await tester.fling(
          find.byType(ExtendedImageGesturePageView),
          const Offset(320, 0),
          1000,
        );
        await _pumpFrames(tester, 650);
        expect(find.text('03 / 04'), findsOneWidget);
        expect(find.textContaining('图三·黄昏'), findsOneWidget);

        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    '导入进度遮罩 OverlayEntry 期间系统返回键被拦截不穿透退页，结束后自动解锁可正常返回',
    (tester) async {
      const progressEventChannel = EventChannel(
        'couple_photo_prototype/media_progress',
      );
      final importCompleter = Completer<Map<String, Object?>>();
      EventChannel? boundChannel;
      void Function(Object?)? emitProgress;

      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'listPendingImports') return <Object?>[];
        if (call.method == 'pickPhotosDetailed') {
          return importCompleter.future;
        }
        return null;
      });
      messenger.setMockStreamHandler(
        progressEventChannel,
        MockStreamHandler.inline(
          onListen: (_, events) {
            boundChannel = progressEventChannel;
            emitProgress = events.success;
          },
          onCancel: (_) {
            emitProgress = null;
          },
        ),
      );
      addTearDown(() {
        messenger.setMockStreamHandler(progressEventChannel, null);
      });

      late NavigatorState nav;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (rootCtx) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    nav = Navigator.of(rootCtx);
                    nav.push<void>(
                      MaterialPageRoute<void>(
                        builder: (pageCtx) => Scaffold(
                          body: Center(
                            child: TextButton(
                              onPressed: () {
                                unawaited(
                                  showImportPhotosSheet(
                                    pageCtx,
                                    theme: AdaptivePhotoTheme.fallbackLight,
                                  ),
                                );
                              },
                              child: const Text('开始导入'),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('进入相册'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('进入相册'));
      await _pumpFrames(tester, 350);
      expect(find.text('开始导入'), findsOneWidget);

      await tester.tap(find.text('开始导入'));
      await _pumpFrames(tester, 350);
      await tester.tap(find.text('从手机相册选择（支持多选）'));
      await _pumpFrames(tester, 200);
      expect(boundChannel, isNotNull);

      // 发射进行中进度事件，触发 OverlayEntry 进度遮罩并注册 PopEntry 返回拦截
      emitProgress?.call(<String, Object>{
        'operationId': 'op_pop_guard',
        'processed': 1,
        'total': 5,
        'succeeded': 1,
        'failed': 0,
      });
      await _pumpFrames(tester, 200);
      expect(find.text('正在收录照片'), findsOneWidget);

      // 进度遮罩期间触发系统返回 maybePop -> 应被 PopEntry 拦截停留在当前页并弹出提示，绝不穿透退页
      await nav.maybePop();
      await _pumpFrames(tester, 250);
      expect(find.text('开始导入'), findsOneWidget);
      expect(find.text('正在收录照片'), findsOneWidget);
      expect(find.text('正在收录照片，请稍候'), findsOneWidget);

      // 导入结束 -> 进度遮罩移除并注销 PopEntry，此后 maybePop 恢复正常退页
      importCompleter.complete(<String, Object?>{
        'status': 'cancelled',
        'items': <Object?>[],
      });
      await _pumpFrames(tester, 350);
      expect(find.text('正在收录照片'), findsNothing);

      await nav.maybePop();
      await _pumpFrames(tester, 600);
      expect(find.text('开始导入'), findsNothing);
      expect(find.text('进入相册'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'PhotoViewerPage 3D 翻面中途下拉打断不误退看图页，且背面外部删非末页照片按 photo.id 对齐不串页',
    (tester) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        return call.method == 'read' ? null : true;
      });
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final dir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('v73_viewer_edge_'),
      );
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        await tester.runAsync(() async {
          if (dir != null && dir.existsSync()) {
            await dir.delete(recursive: true);
          }
        });
      });

      final files = <File>[];
      for (var i = 1; i <= 3; i++) {
        files.add((await tester.runAsync(() => _writePng(dir!, 'e$i.png')))!);
      }
      final photos = <PhotoItem>[
        for (var i = 0; i < 3; i++)
          PhotoItem(
            id: 'edge_p_${i + 1}',
            assetPath: files[i].path,
            timeLabel: '12:0$i',
            caption: '边缘图${i + 1}',
            aspectHint: 'portrait',
            isLightTone: false,
          ),
      ];
      final album = AlbumModel(
        albumId: 'edge_album',
        title: '边缘验证相册',
        date: '2026.12.05',
        subtitle: '',
        coupleLabel: '我 & 你',
        coverPhotoId: photos.first.id,
        closingLine: '',
        photos: photos,
      );
      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore();
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);
      await library.load(initialSeedAlbum: album);
      await interactions.load();

      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (rootCtx) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.of(rootCtx).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => PhotoViewerPage(
                          entries: entries,
                          initialIndex: 1, // edge_p_2
                          interactionStore: interactions,
                          libraryStore: library,
                          thumbnailProviders: const <String, ImageProvider>{},
                        ),
                      ),
                    );
                  },
                  child: const Text('打开边缘看图页'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开边缘看图页'));
      await _pumpFrames(tester, 400);
      expect(find.byType(PhotoViewerPage), findsOneWidget);
      expect(find.text('02 / 03'), findsOneWidget);

      // 1) 点击翻面并真实推进 80ms（3D 动画起势中途），立即快速向下大幅拖动 -> 绝不误触下拉退出看图页，且顺滑回到正面！
      await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      await tester.fling(
        find.byType(PhotoViewerPage),
        const Offset(0, 260),
        1200,
      );
      await _pumpFrames(tester, 700);
      expect(
        find.byType(PhotoViewerPage),
        findsOneWidget,
        reason: '翻面动画中途快速下滑绝不可误触发退出看图页',
      );
      expect(find.byType(FloatingCrystalPostcard), findsNothing);
      expect(find.text('02 / 03'), findsOneWidget);

      // 2) 完整翻至背面，输入未发送草稿，然后外部删除当前非末页照片 edge_p_2 ->
      // 剩余 [edge_p_1, edge_p_3]，安全停在 02 / 02（edge_p_3），草稿已清空不串到 edge_p_3
      await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
      await _pumpFrames(tester, 900);
      expect(find.byType(FloatingCrystalPostcard), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '仅属于图2的草稿');
      await _pumpFrames(tester, 100);

      await library.deletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['edge_p_2'],
        deleteLocalFiles: false,
      );
      await _pumpFrames(tester, 400);

      expect(find.byType(FloatingCrystalPostcard), findsOneWidget);
      expect(
        tester
            .widget<FloatingCrystalPostcard>(
              find.byType(FloatingCrystalPostcard),
            )
            .photo
            .id,
        'edge_p_3',
      );
      expect(find.text('仅属于图2的草稿'), findsNothing);

      // 翻回正面确认稳居 02 / 02（边缘图3）
      await tester.tap(find.text('下拉翻回正面'));
      await _pumpFrames(tester, 900);
      expect(find.text('02 / 02'), findsOneWidget);
      expect(find.textContaining('边缘图3'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
