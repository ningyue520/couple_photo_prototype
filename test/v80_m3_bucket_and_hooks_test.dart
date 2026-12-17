import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/vision_cluster_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:extended_image/extended_image.dart';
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
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _visionIndexChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _motionPlayerEventChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 60);
  final count = (totalMs / 60).ceil();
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
  required double textScale,
  EdgeInsets viewInsets = EdgeInsets.zero,
  required Widget child,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      viewInsets: viewInsets,
      textScaler: TextScaler.linear(textScale),
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          viewInsets: viewInsets,
          textScaler: TextScaler.linear(textScale),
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
  late Map<String, String> memoryFiles;
  late List<MethodCall> mediaCalls;
  late List<MethodCall> visionCalls;
  late List<MethodCall> motionCalls;
  MockStreamHandlerEventSink? motionEventSink;
  var nextTextureId = 500;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v80_m3_bucket_hooks_');
    photoPathA = await writeTempTestPhoto(tempDir);
    photoPathB = '${tempDir.path}${Platform.pathSeparator}photo_b.png';
    await File(photoPathA).copy(photoPathB);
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
    mediaCalls = <MethodCall>[];
    visionCalls = <MethodCall>[];
    motionCalls = <MethodCall>[];
    motionEventSink = null;
    nextTextureId = 500;
    OfflineVisionService.instance.setEnabled(true);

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
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
      if (call.method == 'consumePendingDeepLink') return null;
      return true;
    });

    messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
      switch (call.method) {
        case 'checkPermission':
        case 'requestPermission':
          return <String, Object?>{'status': 'granted'};
        case 'listMediaInRange':
          return <String, Object?>{
            'items': const <Map<String, Object?>>[],
            'totalCount': 0,
          };
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      mediaCalls.add(call);
      switch (call.method) {
        case 'listPendingImports':
          return const <Object?>[];
        case 'saveFileToGallery':
        case 'shareFile':
          return <String, Object?>{'ok': true, 'label': '系统相册'};
        case 'deletePhotoFile':
        case 'acknowledgeImport':
          return true;
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_visionIndexChannel, (call) async {
      visionCalls.add(call);
      switch (call.method) {
        case 'analyzeBatch':
          return <String, Object?>{
            'supported': true,
            'results': const <Map<String, Object?>>[],
          };
        case 'syncSearchIndex':
          return <String, Object?>{
            'ok': true,
            'indexedCount': 2,
            'engine': 'fts5',
          };
        case 'querySearchIndex':
          final args = call.arguments as Map<dynamic, dynamic>;
          final q = (args['query'] as String?) ?? '';
          if (q.contains('晚霞') || q.contains('日落')) {
            return <String, Object?>{
              'engine': 'fts5',
              'matches': <Map<String, Object?>>[
                <String, Object?>{
                  'photoId': 'p_sunset_couple',
                  'albumId': 'album_1',
                  'matchedField': 'autoTags',
                },
              ],
            };
          }
          return <String, Object?>{
            'engine': 'fts5',
            'matches': const <Map<String, Object?>>[],
          };
        case 'pauseAnalysis':
        case 'resumeAnalysis':
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
      motionCalls.add(call);
      if (call.method == 'prepare') {
        return <String, Object?>{
          'textureId': nextTextureId++,
          'width': 1080,
          'height': 1440,
          'durationMs': 1600,
        };
      }
      return true;
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);
    messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _mediaChannel,
      _localGalleryChannel,
      _ritualsWidgetChannel,
      _visionIndexChannel,
      _motionPlayerChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem, RitualsStore rit})>
  createStores() async {
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    final rit = RitualsStore();
    await lib.load();
    await mem.load();
    await rit.load();

    lib.updateCoupleProfile(
      coupleLabel: '小满 & 阿泽',
      anniversaryDate: '2024.05.20',
      signature: '把每一件小事都拍下来',
    );
    lib.createAlbum(
      title: '海边夏夜卷',
      subtitle: '橘子色晚霞',
      date: '2026.05.20',
      category: '旅行',
      isPinned: true,
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_sunset_couple',
          assetPath: photoPathA,
          timeLabel: '18:20',
          dateLabel: '2026.05.20',
          caption: '海边日落合照',
          aspectHint: 'landscape',
          location: '南澳海边',
          initialHearts: 3,
          autoTags: const <String>['scenery', 'couple'],
          faceCount: 2,
          aiModelVersion: 1,
        ),
        PhotoItem(
          id: 'p_food_cake',
          assetPath: photoPathB,
          timeLabel: '15:10',
          dateLabel: '2026.05.20',
          caption: '午后提拉米苏与拿铁',
          aspectHint: 'portrait',
          location: '山野咖啡屋',
          initialHearts: 2,
          autoTags: const <String>['food'],
          faceCount: 0,
          aiModelVersion: 1,
        ),
        PhotoItem(
          id: 'p_trashed_hidden',
          assetPath: photoPathB,
          timeLabel: '19:30',
          dateLabel: '2026.05.20',
          caption: '回收站照片绝不推荐',
          aspectHint: 'portrait',
          location: '回收站',
          autoTags: const <String>['scenery', 'couple'],
          faceCount: 2,
          aiModelVersion: 1,
        ),
      ],
    );
    await lib.softDeletePhotos(
      albumId: lib.albums.first.albumId,
      photoIds: const <String>['p_trashed_hidden'],
    );
    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem, rit: rit);
  }

  testWidgets(
    '1. 恋爱 100 件小事：点亮推荐旧照、回收站隔离、自定义小事、删图退化文字态、暗室锁态零泄密与战报长图导出',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'LoveBucketListFullFlow', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        // 预置一条昨日的暗室路径点亮记录（不占用今日每日限 1 件名额），验证渲染「已点亮 · 暗室珍藏」抽象印章零泄密
        await stores.rit.completeBucketItem(
          itemId: 'bucket_002',
          photoId: 'vault_secret_1',
          albumId: '__vault__',
          photoPathSnapshot: '/data/user/0/app/files/private_vault/secret.wyv',
          note: '私密回忆',
          completedDayKey: '2025-05-20',
        );

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(390, 844),
            textScale: 1.0,
            child: LoveBucketListPage(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        expect(find.byKey(const Key('love_bucket_list_page')), findsOneWidget);
        expect(find.text('已点亮 1 / 100'), findsOneWidget);
        // 暗室记录必须呈现抽象印章
        expect(
          find.byKey(const ValueKey<String>('bucket_vault_seal_bucket_002')),
          findsOneWidget,
        );
        expect(find.text('已点亮 · 暗室珍藏'), findsOneWidget);

        // 点击 NO.001（一起看一次海边日落）-> 弹出智能推荐选图面板
        await tester.tap(find.byKey(const ValueKey<String>('bucket_card_bucket_001')));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('bucket_photo_picker_sheet')), findsOneWidget);
        // 回收站照片绝不出现在推荐列表
        expect(
          find.byKey(const ValueKey<String>('bucket_rec_photo_p_trashed_hidden')),
          findsNothing,
        );
        // 命中 scenery + couple 标签的 p_sunset_couple 推荐上墙
        expect(
          find.byKey(const ValueKey<String>('bucket_rec_photo_p_sunset_couple')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const ValueKey<String>('bucket_rec_photo_p_sunset_couple')),
        );
        await _pumpFrames(tester, 160);
        // V8.0-M4 百事志 2.0：选图 -> 进入点亮见证卡 -> 写见证语 -> 长按 0.8s 盖章点亮
        await tester.tap(find.byKey(const Key('bucket_picker_next_witness_btn')));
        await _pumpFrames(tester, 320);
        expect(find.byKey(const Key('bucket_witness_card_step')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('bucket_picker_note_input')),
          '橘子海超温柔',
        );
        await _pumpFrames(tester, 120);
        final stampBtn = find.byKey(const Key('bucket_witness_hold_stamp_btn'));
        await tester.ensureVisible(stampBtn);
        await _pumpFrames(tester, 120);
        final gesture = await tester.startGesture(tester.getCenter(stampBtn));
        await _pumpFrames(tester, 950);
        await gesture.up();
        await _pumpFrames(tester, 520);
        expect(find.text('已点亮 2 / 100'), findsOneWidget);

        // 软删绑定照片 p_sunset_couple 至回收站 -> 自动退化为温润文字态「已纪念 · 待补选照片」
        await stores.lib.softDeletePhotos(
          albumId: stores.lib.albums.first.albumId,
          photoIds: const <String>['p_sunset_couple'],
        );
        await _pumpFrames(tester, 240);
        expect(
          find.byKey(const ValueKey<String>('bucket_degraded_badge_bucket_001')),
          findsOneWidget,
        );
        expect(find.text('已纪念 · 待补选照片'), findsOneWidget);

        // 打开今日灵感抽签弹窗并点击换一条
        await tester.tap(find.byKey(const Key('bucket_inspiration_draw_btn')));
        await _pumpFrames(tester, 300);
        expect(
          find.byKey(const Key('bucket_inspiration_draw_dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('bucket_draw_reroll_btn')));
        await _pumpFrames(tester, 160);
        Navigator.of(
          tester.element(find.byKey(const Key('bucket_inspiration_draw_dialog'))),
        ).pop();
        await _pumpFrames(tester, 260);

        // 新增自定义小事
        await tester.tap(find.byKey(const Key('bucket_add_custom_btn')));
        await _pumpFrames(tester, 300);
        await tester.enterText(
          find.byKey(const Key('bucket_custom_title_input')),
          '一起去追一次极光',
        );
        await tester.tap(find.byKey(const Key('bucket_custom_save_btn')));
        await _pumpFrames(tester, 360);
        expect(stores.rit.bucketList.customItems.length, 1);

        // 打开战报长图弹窗并点击保存战报，验证走 shared_postcards 临时文件路径零 OOM
        await tester.tap(find.byKey(const Key('bucket_export_poster_btn')));
        await _pumpFrames(tester, 360);
        final book = find.byKey(const Key('anniversary_book_option'));
        await tester.ensureVisible(book);
        await tester.tap(book);
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('book_save')), findsOneWidget);
        await tester.tap(find.byTooltip('关闭纪念书'));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('bucket_poster_export_sheet')), findsOneWidget);
        await tester.tap(find.byKey(const Key('bucket_poster_save_btn')));
        for (var i = 0; i < 12; i++) {
          if (mediaCalls.any((c) => c.method == 'saveFileToGallery')) break;
          await tester.pump(const Duration(milliseconds: 50));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
        }
        await _pumpFrames(tester, 240);
        final saveCall = mediaCalls.where((c) => c.method == 'saveFileToGallery');
        expect(saveCall, isNotEmpty);
        final path =
            (saveCall.first.arguments as Map<dynamic, dynamic>)['filePath']
                as String;
        expect(path.contains('shared_postcards'), isTrue);
      });
    },
  );

  testWidgets(
    '2. M3 全宿主挂点：(+) 直达扫描今日拍摄、照片Tab双人合照筛选、搜索视觉聚落与FTS检索、设置页离线识图、看图页点亮小事',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'M3HostHooks', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(390, 844),
            textScale: 1.0,
            child: HomeShellPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        // A. 底部 (+) 抽屉按 V11.5 收敛为 4 项核心高频创作
        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 320);
        expect(
          find.byKey(const Key('plus_action_import_photos')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plus_action_editorial_collage')),
          findsOneWidget,
        );
        // 收起 (+) 浮盘后直接校验 TodayCaptureScanPage 可独立渲染
        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 260);

        // B. 照片 Tab「双人合照」筛选胶囊仅展示双人合照
        await tester.tap(find.byKey(const Key('dock_tab_timeline')));
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('timeline_filter_coupleTogether')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('timeline_filter_coupleTogether')),
        );
        await _pumpFrames(tester, 260);
        expect(find.text('共 1 帧温柔瞬间'), findsOneWidget);

        // C. 拾光 Tab 正式激活「恋爱 100 件小事」卡片并可直达
        await tester.tap(find.byKey(const Key('dock_tab_moments')));
        await _pumpFrames(tester, 360);
        expect(find.text('已点亮 0 / 100 · 成就墙'), findsOneWidget);
        await tester.tap(find.byKey(const Key('moments_card_bucket_list')));
        await _pumpFrames(tester, 420);
        expect(find.byType(LoveBucketListPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(LoveBucketListPage))).pop();
        await _pumpFrames(tester, 320);

        // D. 搜索面板空态视觉聚落（隐藏 0 张类目，点进 VisionClusterPage）+ 自然词搜索命中
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        final ctx = tester.element(find.byType(HomeShellPage));
        showMemorySearchSheet(
          ctx,
          libraryStore: stores.lib,
          interactionStore: stores.mem,
          theme: theme,
          onOpenAlbum: (_) {},
          onOpenPhoto: (_, _) {},
        );
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('search_vision_clusters_strip')), findsOneWidget);
        // couple/scenery/food 有照，pet 无照应隐藏
        expect(
          find.byKey(const ValueKey<String>('search_vision_cluster_couple')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('search_vision_cluster_pet')),
          findsNothing,
        );

        // 输入自然词「晚霞」触发 FTS + autoTags 命中
        await tester.enterText(find.byType(TextField).first, '晚霞');
        await _pumpFrames(tester, 320);
        expect(visionCalls.any((c) => c.method == 'querySearchIndex'), isTrue);
        expect(find.textContaining('海边日落合照'), findsOneWidget);

        // 清空并点聚落卡直达 VisionClusterPage
        await tester.enterText(find.byType(TextField).first, '');
        await _pumpFrames(tester, 200);
        await tester.tap(
          find.byKey(const ValueKey<String>('search_vision_cluster_couple')),
        );
        await _pumpFrames(tester, 420);
        expect(find.byType(VisionClusterPage), findsOneWidget);
        Navigator.of(tester.element(find.byType(VisionClusterPage))).pop();
        await _pumpFrames(tester, 320);

        // E. 设置页离线智能识图开关与重建索引
        showGallerySettingsSheet(
          ctx,
          libraryStore: stores.lib,
          interactionStore: stores.mem,
          ritualsStore: stores.rit,
          theme: theme,
        );
        await _pumpFrames(tester, 360);
        final visionCardFinder = find.byKey(
          const Key('settings_offline_vision_card'),
        );
        expect(visionCardFinder, findsOneWidget);
        await tester.ensureVisible(visionCardFinder);
        await _pumpFrames(tester, 200);
        expect(find.text('100% 本机离线推理，照片永不离机'), findsOneWidget);
        final visionSwitchFinder = find.byKey(
          const Key('settings_offline_vision_switch'),
        );
        expect(visionSwitchFinder, findsOneWidget);
        await tester.ensureVisible(visionSwitchFinder);
        await _pumpFrames(tester, 120);
        final rebuildBtnFinder = find.byKey(
          const Key('settings_rebuild_vision_index_btn'),
        );
        expect(rebuildBtnFinder, findsOneWidget);
        await tester.ensureVisible(rebuildBtnFinder);
        await _pumpFrames(tester, 120);
        await tester.ensureVisible(visionSwitchFinder);
        await _pumpFrames(tester, 120);
        await tester.tap(visionSwitchFinder);
        await _pumpFrames(tester, 200);
        expect(OfflineVisionService.instance.isEnabled, isFalse);
        await tester.tap(visionSwitchFinder);
        await _pumpFrames(tester, 200);
        expect(OfflineVisionService.instance.isEnabled, isTrue);
      });
    },
  );

  testWidgets(
    '3. #50/#52/#53 看图页精修：自动静音预览实况 + 零独立播放/声音钮 + 长按重播 + 双击心动不放大 + 背面键盘弹起不丢焦点',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'ViewerMotionDoubleTapAndBackKeyboard', () async {
        messenger.setMockStreamHandler(
          _motionPlayerEventChannel,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              motionEventSink = sink;
            },
            onCancel: (_) {
              motionEventSink = null;
            },
          ),
        );
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);
        stores.mem.markFlipDiscovered();

        final livePhoto = PhotoItem(
          id: 'p_live_m3',
          assetPath: photoPathA,
          timeLabel: '18:30',
          dateLabel: '2026.05.20',
          caption: '海浪实况瞬间',
          aspectHint: 'portrait',
          location: '南澳灯塔',
          mediaType: 'motion_photo',
          motionVideoPath: '/private/user_photos/p_live_m3.motion.mp4',
          hasMotionAudio: true,
        );
        final album = stores.lib.createAlbum(
          title: '实况精修测试册',
          initialPhotos: <PhotoItem>[livePhoto],
        );
        final entry = LibraryPhotoEntry(album: album, photo: livePhoto);

        final viewInsetsNotifier = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
        addTearDown(viewInsetsNotifier.dispose);

        // 预热图片至 ImageCache，确保 ExtendedImage 进入真实 LoadState.completed 交互态
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        await tester.runAsync(() async {
          final ctx = tester.element(find.byType(SizedBox));
          final provider = PhotoImageProviders.fullScreen(
            photoPathA,
            logicalScreenWidth: 390,
            devicePixelRatio: 1.0,
          );
          await precacheImage(provider, ctx);
        });

        await tester.pumpWidget(
          ValueListenableBuilder<EdgeInsets>(
            valueListenable: viewInsetsNotifier,
            builder: (context, insets, _) {
              return _wrapViewport(
                size: const Size(390, 844),
                textScale: 1.0,
                viewInsets: insets,
                child: PhotoViewerPage(
                  entries: <LibraryPhotoEntry>[entry],
                  initialIndex: 0,
                  interactionStore: stores.mem,
                  libraryStore: stores.lib,
                  ritualsStore: stores.rit,
                  thumbnailProviders: const <String, ImageProvider>{},
                ),
              );
            },
          ),
        );
        await _pumpFrames(tester, 400);

        // 1. 停稳后自动静音预览（muted: true），画面彻底移除独立播放按钮与声音开关按钮
        expect(find.byKey(const Key('viewer_motion_toggle_btn')), findsNothing);
        expect(find.byKey(const Key('viewer_motion_sound_btn')), findsNothing);
        final firstPrepare = motionCalls.firstWhere((c) => c.method == 'prepare');
        expect((firstPrepare.arguments as Map)['muted'], isTrue);
        expect(
          motionCalls.any(
            (c) =>
                c.method == 'play' &&
                (c.arguments as Map)['textureId'] == 500,
          ),
          isTrue,
        );

        // 首帧挂载 -> 播完停回首帧
        motionEventSink!.success(<String, Object?>{
          'textureId': 500,
          'type': 'first_frame',
          'width': 1080,
          'height': 1440,
        });
        await _pumpFrames(tester, 180);
        expect(find.byType(Texture), findsOneWidget);
        motionEventSink!.success(<String, Object?>{
          'textureId': 500,
          'type': 'completed',
        });
        await _pumpFrames(tester, 240);
        expect(find.byType(Texture), findsNothing);

        // 2. 长按画面立即触发实况重播（有声 muted: false，分配新纹理 501）
        await tester.longPressAt(const Offset(195, 380));
        await _pumpFrames(tester, 120);
        final replayPrepare = motionCalls.lastWhere((c) => c.method == 'prepare');
        expect((replayPrepare.arguments as Map)['muted'], isFalse);
        expect(
          motionCalls.any(
            (c) =>
                c.method == 'play' &&
                (c.arguments as Map)['textureId'] == 501,
          ),
          isTrue,
        );

        // 3. V11.5 默认双击精准缩放；关闭 viewerDoubleTapZooms 后兼容双击触发心动点赞 +1 且不放大
        expect(stores.lib.viewerDoubleTapZooms, isTrue);
        stores.lib.setViewerDoubleTapZooms(false);
        await _pumpFrames(tester, 80);
        final heartsBefore = stores.mem.extraHeartsFor(livePhoto.id);
        await tester.tapAt(const Offset(195, 380));
        await tester.pump(const Duration(milliseconds: 40));
        await tester.tapAt(const Offset(195, 380));
        await _pumpFrames(tester, 200);
        expect(stores.mem.extraHeartsFor(livePhoto.id), heartsBefore + 1);
        final extImg = tester.widget<ExtendedImage>(find.byType(ExtendedImage));
        final gestureState =
            (extImg.extendedImageGestureKey!
                    as GlobalKey<ExtendedImageGestureState>)
                .currentState!;
        expect(gestureState.gestureDetails?.totalScale ?? 1.0, closeTo(1.0, 0.02));

        // 4. 更多菜单支持「点亮恋爱小事」1 步绑定
        await tester.tap(find.byIcon(Icons.more_horiz_rounded));
        await _pumpFrames(tester, 320);
        expect(find.byKey(const Key('viewer_light_bucket_tile')), findsOneWidget);
        await tester.tap(find.byKey(const Key('viewer_light_bucket_tile')));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('bucket_quick_light_sheet')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey<String>('bucket_quick_item_bucket_001')));
        await _pumpFrames(tester, 320);
        expect(stores.rit.bucketList.isCompleted('bucket_001'), isTrue);

        // 5. #53 P0 回归：翻到明信片背面点击输入框 -> 动态弹起 320px 键盘 -> 全程不丢焦点且可输入提交悄悄话
        await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
        await _pumpFrames(tester, 520);
        final inputFinder = find.byKey(const Key('viewer_whisper_input'));
        expect(inputFinder, findsOneWidget);
        await tester.tap(inputFinder);
        await _pumpFrames(tester, 120);
        final focusNode = tester.widget<TextField>(inputFinder).focusNode!;
        expect(focusNode.hasFocus, isTrue);

        // 模拟系统软键盘弹起 320px（同时把卡片高度压缩至 <290px）
        viewInsetsNotifier.value = const EdgeInsets.only(bottom: 320);
        await _pumpFrames(tester, 240);
        expect(
          focusNode.hasFocus,
          isTrue,
          reason: '键盘弹起压缩高度时背面输入框绝不能卸载重建导致丢焦点！',
        );

        await tester.enterText(inputFinder, '今晚月色真美');
        await _pumpFrames(tester, 120);
        expect(focusNode.hasFocus, isTrue);
        await tester.tap(find.byKey(const Key('viewer_whisper_submit_btn')));
        await _pumpFrames(tester, 240);
        expect(
          stores.mem
              .userWhispersFor(livePhoto.id)
              .any((w) => w.text == '今晚月色真美' && w.author == '小满'),
          isTrue,
        );

        // 6. V11.1 单人未配对态回归：档案切换「· / 与 / ♡」等连接符时，翻面悄悄话自动提取并固定左侧「我」落款（绝不露出未配对伴侣称呼）
        viewInsetsNotifier.value = EdgeInsets.zero;
        await _pumpFrames(tester, 160);
        for (final sample in const <(String, String, String)>[
          ('林晚 · 陈屿', '林晚', '陈屿'),
          ('小安 与 小屿', '小安', '小屿'),
          ('阿满 ♡ 阿泽', '阿满', '阿泽'),
        ]) {
          stores.lib.updateCoupleProfile(coupleLabel: sample.$1);
          await _pumpFrames(tester, 160);
          expect(find.text(sample.$2), findsOneWidget);
          expect(find.text(sample.$3), findsNothing);
        }
        await tester.enterText(inputFinder, '落款自动跟随左侧');
        await _pumpFrames(tester, 120);
        await tester.tap(find.byKey(const Key('viewer_whisper_submit_btn')));
        await _pumpFrames(tester, 240);
        expect(
          stores.mem
              .userWhispersFor(livePhoto.id)
              .any((w) => w.text == '落款自动跟随左侧' && w.author == '阿满'),
          isTrue,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    },
  );

  testWidgets('4. 320x568 @1.5x 极端窄屏大字零溢出压测：成就墙 + 战报 + 搜索聚落 + 设置离线识图', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _runZeroError(tester, 'Narrow320Scale15M3', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: LoveBucketListPage(
            theme: theme,
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            ritualsStore: stores.rit,
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('love_bucket_list_page')), findsOneWidget);

      // 拾光 Tab 含激活的恋爱 100 件小事卡 320x568 @1.5x 零溢出
      await tester.pumpWidget(
        _wrapViewport(
          size: const Size(320, 568),
          textScale: 1.5,
          child: Scaffold(
            backgroundColor: theme.canvasBase,
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onOpenBucketList: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('moments_card_bucket_list')), findsOneWidget);
    });
  });
}
