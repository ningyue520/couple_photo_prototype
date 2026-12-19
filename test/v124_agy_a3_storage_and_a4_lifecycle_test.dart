import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/tablet_clock_album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const List<int> _kTinyPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

class _CountingAlbumLibraryStore extends AlbumLibraryStore {
  _CountingAlbumLibraryStore() : super(useDetailedStorage: false);
  int listenerCount = 0;

  @override
  void addListener(VoidCallback listener) {
    listenerCount++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listenerCount--;
    super.removeListener(listener);
  }
}

class _CountingInteractionStore extends MemoryInteractionStore {
  _CountingInteractionStore() : super(useDetailedStorage: false);
  int listenerCount = 0;

  @override
  void addListener(VoidCallback listener) {
    listenerCount++;
    super.addListener(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    listenerCount--;
    super.removeListener(listener);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');
  const systemUxChannel = MethodChannel('couple_photo_prototype/system_ux');
  const ritualsChannel = MethodChannel('couple_photo_prototype/rituals_widget');
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const vaultChannel = MethodChannel('couple_photo_prototype/vault');
  const motionChannel = MethodChannel('couple_photo_prototype/motion_player');

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late String samplePngPath;
  Map<String, Object?> auditResponse = <String, Object?>{};

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('v124_a3_a4_');
    final file = File('${tempDir.path}${Platform.pathSeparator}sample.png');
    file.writeAsBytesSync(_kTinyPng, flush: true);
    samplePngPath = file.path;

    auditResponse = <String, Object?>{
      'photoCount': 12,
      'photoBytes': 512 * 1024 * 1024,
      'motionBytes': 0,
      'audioCount': 1,
      'audioBytes': 4 * 1024 * 1024,
      'voiceNoteCount': 0,
      'voiceNoteBytes': 0,
      'thumbCacheBytes': 0,
      'thumbPyramidBytes': 0,
      'syncBlobsBytes': 0,
      'vaultBytes': 0,
      'orphanCount': 2,
      'orphanBytes': 1024 * 1024,
      'lowSpace': false,
      'categoryProtectedMediaBytes': 512 * 1024 * 1024,
      'categoryThumbnailBytes': 0,
      'categorySharedMediaBytes': null,
      'categorySyncStagingBytes': 12 * 1024 * 1024,
    };

    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      if (call.method == 'runStorageHealthAudit') {
        return auditResponse;
      }
      if (call.method == 'read') return null;
      if (call.method == 'readDetailed') {
        return const <String, Object?>{'ok': true, 'exists': false};
      }
      if (call.method == 'write' || call.method == 'writeDetailed') {
        return const <String, Object?>{'ok': true};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'runStorageHealthAudit') {
        return auditResponse;
      }
      return null;
    });
    for (final ch in <MethodChannel>[
      hapticsChannel,
      soundChannel,
      systemUxChannel,
      ritualsChannel,
      syncChannel,
      vaultChannel,
      motionChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, (call) async => null);
    }
  });

  tearDown(() {
    for (final ch in <MethodChannel>[
      storageChannel,
      mediaChannel,
      hapticsChannel,
      soundChannel,
      systemUxChannel,
      ritualsChannel,
      syncChannel,
      vaultChannel,
      motionChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('A3 (H3) 正式设置页存储体检接入真实分类统计', () {
    testWidgets('真实区分已知字节、0 B 与未知(null)，新分类不开放清理且保留原有残留清理入口', (
      tester,
    ) async {
      final library = _CountingAlbumLibraryStore();
      final interactions = _CountingInteractionStore();
      await library.load();
      await interactions.load();
      addTearDown(() {
        library.dispose();
        interactions.dispose();
      });

      final theme = AdaptivePhotoTheme.fallbackLight;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: FilledButton(
                  key: const Key('open_settings_btn'),
                  onPressed: () {
                    showGallerySettingsSheet(
                      ctx,
                      libraryStore: library,
                      interactionStore: interactions,
                      theme: theme,
                    );
                  },
                  child: const Text('打开设置'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('open_settings_btn')));
      await tester.pumpAndSettle();

      // 从设置页正式入口进入「清理多余缓存与残留文件」存储体检弹窗
      final auditTile = find.text('清理多余缓存与残留文件');
      await tester.scrollUntilVisible(
        auditTile,
        300,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(auditTile);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('storage_audit_dialog')), findsOneWidget);
      expect(
        find.byKey(const Key('storage_audit_v124_categories_panel')),
        findsOneWidget,
      );

      // 已知字节 512 MB、确认为空 0 B、未知 null 显示“暂时无法统计”
      expect(find.text('512 MB'), findsWidgets);
      expect(find.text('0 B'), findsWidgets);
      expect(find.text('暂时无法统计'), findsWidgets);
      expect(find.text('12 MB'), findsOneWidget);
      // 明确声明新分类只读，不授予新删除授权
      expect(find.textContaining('未授予并发读保护下的分类清理权限'), findsOneWidget);
      // 原有孤儿残留清理按钮仍保留（未被无故移除）
      expect(find.byKey(const Key('storage_audit_purge_btn')), findsOneWidget);

      // 关闭弹窗后，切换后端返回全 null（扫描不可用），再打开核验
      Navigator.of(
        tester.element(find.byKey(const Key('storage_audit_dialog'))),
      ).pop();
      await tester.pumpAndSettle();

      auditResponse = <String, Object?>{
        ...auditResponse,
        'orphanCount': 0,
        'orphanBytes': 0,
        'categoryProtectedMediaBytes': null,
        'categoryThumbnailBytes': null,
        'categorySharedMediaBytes': null,
        'categorySyncStagingBytes': null,
      };
      await tester.tap(auditTile);
      await tester.pumpAndSettle();

      expect(find.text('暂时无法统计可清理空间'), findsOneWidget);
      expect(find.byKey(const Key('storage_audit_purge_btn')), findsNothing);
    });
  });

  group('A4 (O-08 / T16) 七大页面连续 5 轮进入退出资源释放实测', () {
    Future<
      ({
        _CountingAlbumLibraryStore library,
        _CountingInteractionStore interactions,
        RitualsStore rituals,
        AlbumModel album,
        List<LibraryPhotoEntry> entries,
      })
    >
    buildTestStores() async {
      final library = _CountingAlbumLibraryStore();
      final interactions = _CountingInteractionStore();
      final rituals = RitualsStore();
      await library.load();
      await interactions.load();
      await rituals.load();
      final photos = List<PhotoItem>.generate(
        8,
        (i) => PhotoItem(
          id: 'p_life_${i + 1}',
          assetPath: samplePngPath,
          aspectHint: 'portrait',
          dateLabel: '2026.12.${(10 + (i ~/ 2)).toString().padLeft(2, '0')}',
          timeLabel: '14:0$i',
          caption: '测试照片 ${i + 1}',
          location: '大理',
          takenAtMs: 1797000000000 + i * 3600000,
          fileSizeBytes: 1024000,
        ),
      );
      final album = library.createAlbum(
        title: '生命周期测试相册',
        initialPhotos: photos,
      );
      final entries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);
      return (
        library: library,
        interactions: interactions,
        rituals: rituals,
        album: album,
        entries: entries,
      );
    }

    Future<void> verifyFiveRoundPushPop(
      WidgetTester tester, {
      required String pageLabel,
      required _CountingAlbumLibraryStore library,
      required _CountingInteractionStore interactions,
      required WidgetBuilder pageBuilder,
      Future<void> Function(WidgetTester tester, int round)? onInsidePage,
    }) async {
      final theme = AdaptivePhotoTheme.fallbackLight;
      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
          home: const Scaffold(
            body: Center(child: Text('Lifecycle Root')),
          ),
        ),
      );
      await tester.pump();

      final baseLibListeners = library.listenerCount;
      final baseIntListeners = interactions.listenerCount;

      for (var round = 1; round <= 5; round++) {
        navKey.currentState!.push<void>(
          MaterialPageRoute<void>(builder: pageBuilder),
        );
        await tester.pump(const Duration(milliseconds: 120));
        await tester.pump(const Duration(milliseconds: 220));
        if (onInsidePage != null) {
          await onInsidePage(tester, round);
        }
        navKey.currentState!.pop();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          tester.takeException(),
          isNull,
          reason: '$pageLabel 第 $round 轮进出产生未捕获异常',
        );
        expect(
          library.listenerCount,
          baseLibListeners,
          reason:
              '$pageLabel 第 $round 轮退出后 libraryStore 监听器未归零（基线 $baseLibListeners，当前 ${library.listenerCount}）',
        );
        expect(
          interactions.listenerCount,
          baseIntListeners,
          reason:
              '$pageLabel 第 $round 轮退出后 interactionStore 监听器未归零（基线 $baseIntListeners，当前 ${interactions.listenerCount}）',
        );
      }
      // 推进足够时间确保延迟防抖定时器与离场动画全部完成并清零
      await tester.pump(const Duration(seconds: 2));
      expect(
        SchedulerBinding.instance.transientCallbackCount,
        0,
        reason: '$pageLabel 5 轮退出后仍残留活跃帧回调',
      );
    }

    testWidgets('1/7 首页 HomeShellPage 连续 5 轮进出零监听与定时器泄漏', (tester) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'HomeShellPage',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => HomeShellPage(
          libraryStore: s.library,
          interactionStore: s.interactions,
          ritualsStore: s.rituals,
        ),
      );
    });

    testWidgets('2/7 时间流 HomeTimelineView 连续 5 轮进出 + 快滑与退出释放', (
      tester,
    ) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      final theme = AdaptivePhotoTheme.fallbackLight;
      final hiddenIdNotifier = ValueNotifier<String?>(null);
      addTearDown(hiddenIdNotifier.dispose);
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'HomeTimelineView',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => Scaffold(
          body: HomeTimelineView(
            theme: theme,
            interactionStore: s.interactions,
            filteredEntries: s.entries,
            gridColumns: 3,
            timelineFilter: TimelineFilter.all,
            isSelecting: false,
            selectedCompositeKeys: const <String>{},
            hiddenSourcePhotoId: hiddenIdNotifier,
            safeBottom: 0,
            compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
            onGridColumnsChanged: (_) {},
            onToggleSelecting: () {},
            onFilterChanged: (_) {},
            onEmptyActionTap: () {},
            onToggleSelectEntry: (_, _) {},
            onStartSelectEntry: (_) {},
            onOpenPhoto: (_, _) {},
          ),
        ),
        onInsidePage: (tester, round) async {
          final scrollable = find.byType(Scrollable);
          if (scrollable.evaluate().isNotEmpty) {
            await tester.fling(scrollable.first, const Offset(0, -320), 900);
            await tester.pump(const Duration(milliseconds: 220));
          }
        },
      );
    });

    testWidgets('3/7 相册页 AlbumPage 连续 5 轮进出 + 快滑与长按回归', (tester) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'AlbumPage',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => AlbumPage(
          albumId: s.album.albumId,
          libraryStore: s.library,
          interactionStore: s.interactions,
        ),
        onInsidePage: (tester, round) async {
          final card = find.byType(GalleryPhotoCard).first;
          await tester.ensureVisible(card);
          await tester.pumpAndSettle();
          await tester.longPress(card);
          await tester.pumpAndSettle();
          expect(find.text('已选 1 帧'), findsOneWidget);
          final scrollable = find.byType(Scrollable);
          if (scrollable.evaluate().isNotEmpty) {
            await tester.fling(scrollable.first, const Offset(0, -240), 700);
            await tester.pump(const Duration(milliseconds: 180));
          }
        },
      );
    });

    testWidgets('4/7 看图器 PhotoViewerPage 连续 5 轮进出 + 切页返回释放', (tester) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'PhotoViewerPage',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => PhotoViewerPage(
          entries: s.entries,
          initialIndex: 0,
          libraryStore: s.library,
          interactionStore: s.interactions,
          ritualsStore: s.rituals,
          thumbnailProviders: const <String, ImageProvider>{},
        ),
      );
    });

    testWidgets('5/7 拼图页 EditorialCollageStudioPage 连续 5 轮进出零泄漏', (
      tester,
    ) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      final theme = AdaptivePhotoTheme.fallbackLight;
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'EditorialCollageStudioPage',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => EditorialCollageStudioPage(
          theme: theme,
          libraryStore: s.library,
          initialEntries: s.entries.take(2).toList(growable: false),
        ),
      );
    });

    testWidgets('6/7 日历/足迹页 FootprintAndAnnualPage 连续 5 轮进出零泄漏', (
      tester,
    ) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      final theme = AdaptivePhotoTheme.fallbackLight;
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'FootprintAndAnnualPage',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => FootprintAndAnnualPage(
          theme: theme,
          libraryStore: s.library,
          interactionStore: s.interactions,
          ritualsStore: s.rituals,
        ),
      );
    });

    testWidgets('7/7 相框页 TabletClockAlbumPage 连续 5 轮进出零时钟定时器与监听泄漏', (
      tester,
    ) async {
      final s = await buildTestStores();
      addTearDown(() {
        s.library.dispose();
        s.interactions.dispose();
        s.rituals.dispose();
      });
      final theme = AdaptivePhotoTheme.fallbackLight;
      await verifyFiveRoundPushPop(
        tester,
        pageLabel: 'TabletClockAlbumPage',
        library: s.library,
        interactions: s.interactions,
        pageBuilder: (_) => TabletClockAlbumPage(
          libraryStore: s.library,
          interactionStore: s.interactions,
          theme: theme,
          clock: () => DateTime(2026, 12, 18, 20, 30, 0),
        ),
      );
    });
  });
}
