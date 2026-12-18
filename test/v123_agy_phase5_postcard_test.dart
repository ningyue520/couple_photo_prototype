import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_memories_capsule.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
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

PhotoItem _makePhoto({
  required String id,
  required String path,
  required String dateLabel,
  required String caption,
  int? takenAtMs,
  List<WhisperNote> whispers = const <WhisperNote>[],
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: 'portrait',
    caption: caption,
    location: '青岛',
    dateLabel: dateLabel,
    timeLabel: '18:05',
    takenAtMs: takenAtMs,
    presetWhispers: whispers,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const soundChannel = MethodChannel('couple_photo_prototype/sound');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');

  late Directory tempDir;
  late String imgPath;
  late Map<String, String> storageMap;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('v123_agy_p5_');
    final f = File('${tempDir.path}${Platform.pathSeparator}memory.png')
      ..writeAsBytesSync(_kTinyPng, flush: true);
    imgPath = f.path;
  });

  tearDownAll(() async {
    try {
      await tempDir.delete(recursive: true);
    } catch (_) {}
  });

  setUp(() {
    storageMap = <String, String>{};
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      switch (call.method) {
        case 'read':
          return storageMap[(call.arguments as Map?)?['key']?.toString() ?? ''];
        case 'write':
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final key = args['key']?.toString() ?? '';
          if (key.isNotEmpty) storageMap[key] = args['value']?.toString() ?? '';
          return true;
        case 'delete':
          storageMap.remove((call.arguments as Map?)?['key']?.toString() ?? '');
          return true;
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(mediaChannel, (_) async => null);
  });

  tearDown(() {
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
    messenger.setMockMethodCallHandler(soundChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
  });

  group('F-09: 往年今日入口（无回忆零空卡、单/多年份滑动选择、2月29日与未知日期）', () {
    testWidgets('HomeMemoriesCapsule 支持多年份切换并选定对应年份照片进入明信片制作', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 780);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final p2025 = _makePhoto(
        id: 'p_2025',
        path: imgPath,
        dateLabel: '2025.02.28',
        caption: '2025 年冬末晴天',
        takenAtMs: DateTime(2025, 2, 28, 12, 0).millisecondsSinceEpoch,
      );
      final p2024Leap = _makePhoto(
        id: 'p_2024_leap',
        path: imgPath,
        dateLabel: '2024.02.29',
        caption: '闰年 2 月 29 日的约定',
        takenAtMs: DateTime(2024, 2, 29, 12, 0).millisecondsSinceEpoch,
      );
      final album = AlbumModel(
        albumId: 'a_otd',
        title: '岁月册',
        date: '2025.02.28',
        subtitle: '',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: 'p_2025',
        closingLine: '',
        photos: <PhotoItem>[p2025, p2024Leap],
      );
      final entries = <LibraryPhotoEntry>[
        LibraryPhotoEntry(album: album, photo: p2025),
        LibraryPhotoEntry(album: album, photo: p2024Leap),
      ];
      final payload = MemoriesCapsulePayload(
        kind: MemoriesCapsuleKind.onThisDay,
        dateKey: '2026-02-28',
        badgeLabel: '那年今日',
        title: '往年今日的重逢',
        subtitle: '跨越 2 年 · 2 帧回忆',
        entries: entries,
        yearsSpanned: const <int>[2025, 2024],
        milestoneDays: null,
        anniversaryYears: null,
        isLeapDayFallback: true,
      );

      LibraryPhotoEntry? selectedForPostcard;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: HomeMemoriesCapsule(
                payload: payload,
                dismissed: false,
                theme: theme,
                screenWidth: 360,
                dpr: 1.0,
                onTapCard: () {},
                onPlayTap: () {},
                onDismissTap: () {},
                onExpandTap: () {},
                onCreatePostcardTap: (entry) => selectedForPostcard = entry,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 多年份时呈现年份滑动条，默认选中最新一年（2025）
      expect(
        find.byKey(const Key('home_memories_capsule_year_picker')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('home_memories_capsule_postcard')));
      await tester.pump();
      expect(selectedForPostcard?.photo.id, equals('p_2025'));

      // 切换至 2024 闰年记忆后再点击制作明信片 -> 精确传递 2024.02.29 照片
      await tester.tap(
        find.byKey(const ValueKey<String>('home_memories_capsule_year_2024')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home_memories_capsule_postcard')));
      await tester.pump();
      expect(selectedForPostcard?.photo.id, equals('p_2024_leap'));
    });

    testWidgets('HomeMomentsTab 无回忆零空卡，有多年份与 2.29 闰年记忆时可在卡内切年并直达明信片编辑器', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      // 包含未知日期、2025.02.28、2024.02.29 三张照片
      lib.createAlbum(
        title: '四季集',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'unk_1',
            path: imgPath,
            dateLabel: '未标注日期',
            caption: '未知时间不应出现在往年今日',
          ),
          _makePhoto(
            id: 'y25',
            path: imgPath,
            dateLabel: '2025.02.28',
            caption: '2025 的海风',
            takenAtMs: DateTime(2025, 2, 28, 10, 0).millisecondsSinceEpoch,
          ),
          _makePhoto(
            id: 'y24',
            path: imgPath,
            dateLabel: '2024.02.29',
            caption: '2024 闰年纪念',
            takenAtMs: DateTime(2024, 2, 29, 10, 0).millisecondsSinceEpoch,
          ),
        ],
      );

      Widget buildMoments(DateTime now) {
        return MaterialApp(
          home: Scaffold(
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              safeBottom: 0,
              nowOverride: now,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        );
      }

      // 1) 无回忆日期（2026-07-07）-> 严格零空卡片
      await tester.pumpWidget(buildMoments(DateTime(2026, 7, 7)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('moments_on_this_day_card')), findsNothing);

      // 2) 平年 2026-02-28 -> 同时命中 2025.02.28 与 2024.02.29，未知日期不混入
      await tester.pumpWidget(buildMoments(DateTime(2026, 2, 28)));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('moments_on_this_day_card')), findsOneWidget);
      expect(
        find.byKey(const Key('moments_on_this_day_year_picker')),
        findsOneWidget,
      );

      // 切至 2024 年并点击明信片按钮 -> 打开明信片编辑器，且不预填寄语
      await tester.tap(
        find.byKey(const ValueKey<String>('moments_on_this_day_year_2024')),
      );
      await tester.pumpAndSettle();
      expect(find.text('2024 闰年纪念'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('moments_on_this_day_postcard_btn')),
      );
      await tester.pumpAndSettle();
      expect(find.text('制作回忆明信片'), findsOneWidget);
      expect(find.byKey(const Key('postcard_personal_note_field')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('F-09: 一句话寄语、双版式预览、键盘/大字号适配、取消重开防串内容与失效拦截', () {
    testWidgets('占位提示绝不写入成品；长中文+Emoji+大字号+键盘弹起零溢出；取消重开重置不串图', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      final photoA = _makePhoto(
        id: 'pa',
        path: imgPath,
        dateLabel: '2024.05.20',
        caption: '海边晚风',
        whispers: const <WhisperNote>[
          WhisperNote(author: '我', text: '私密悄悄话绝不能自动预填', timeLabel: '20:00'),
        ],
      );
      final photoB = _makePhoto(
        id: 'pb',
        path: imgPath,
        dateLabel: '2023.05.20',
        caption: '山顶日出',
      );
      final album = lib.createAlbum(
        title: '海与山',
        category: '旅行',
        initialPhotos: <PhotoItem>[photoA, photoB],
      );

      var openSecond = false;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 680),
              textScaler: TextScaler.linear(1.4),
              viewInsets: EdgeInsets.only(bottom: 220),
            ),
            child: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  key: const Key('open_postcard_btn'),
                  onPressed: () {
                    showPostcardExportSheet(
                      ctx,
                      entry: LibraryPhotoEntry(
                        album: album,
                        photo: openSecond ? photoB : photoA,
                      ),
                      libraryStore: lib,
                      interactionStore: mem,
                      theme: theme,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );

      // 1) 打开第一张：输入框为空、占位提示为「那天最想记住的，是……」、绝不预填悄悄话、占位提示绝不写入成品预览
      await tester.tap(find.byKey(const Key('open_postcard_btn')));
      await tester.pumpAndSettle();

      final fieldFinder = find.byKey(const Key('postcard_personal_note_field'));
      expect(fieldFinder, findsOneWidget);
      final tf = tester.widget<TextField>(fieldFinder);
      expect(tf.controller?.text, isEmpty);
      expect(tf.decoration?.hintText, equals('那天最想记住的，是……'));
      expect(
        find.byKey(const Key('postcard_polaroid_personal_note_text')),
        findsNothing,
      );
      expect(find.textContaining('私密悄悄话绝不能自动预填'), findsNothing);

      // 2) 输入长中文 + Emoji -> 经典拍立得与杂志胶片卡双版式均正常展示且零溢出
      const longNote = '海风吹过那年傍晚的日落与橘子汽水 🌅🍊✨ 想把那一刻永远收藏起来';
      await tester.enterText(fieldFinder, longNote);
      await tester.pump();
      expect(
        find.byKey(const Key('postcard_polaroid_personal_note_text')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(const Key('postcard_polaroid_personal_note_text')),
            )
            .data,
        equals(longNote),
      );

      await tester.tap(find.text('杂志胶片卡'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('postcard_film_personal_note_text')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // 3) 取消关闭后换第二张重开 -> 绝不把上一张私密寄语带入下一张
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      openSecond = true;
      await tester.tap(find.byKey(const Key('open_postcard_btn')));
      await tester.pumpAndSettle();
      final tf2 = tester.widget<TextField>(
        find.byKey(const Key('postcard_personal_note_field')),
      );
      expect(tf2.controller?.text, isEmpty);
      expect(find.text(longNote), findsNothing);
      expect(
        find.byKey(const Key('postcard_polaroid_personal_note_text')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('编辑期间照片移入回收站或为暗室路径时立即清除旧预览并阻止导出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var nativeExportCalls = 0;
      messenger.setMockMethodCallHandler(mediaChannel, (call) async {
        nativeExportCalls++;
        return null;
      });

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      final photo = _makePhoto(
        id: 'p_live_revoke',
        path: imgPath,
        dateLabel: '2025.05.20',
        caption: '即将撤回的照片',
      );
      final album = lib.createAlbum(
        title: '校验册',
        category: '日常',
        initialPhotos: <PhotoItem>[photo],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                key: const Key('open_revoke_postcard'),
                onPressed: () {
                  showPostcardExportSheet(
                    ctx,
                    entry: LibraryPhotoEntry(album: album, photo: photo),
                    libraryStore: lib,
                    interactionStore: mem,
                    theme: theme,
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_revoke_postcard')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('postcard_polaroid_caption_text')), findsOneWidget);

      // 填写寄语后，模拟编辑期间照片移入回收站（或撤回）
      await tester.enterText(
        find.byKey(const Key('postcard_personal_note_field')),
        '这是一句不该留存的寄语',
      );
      await tester.pump();

      await lib.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['p_live_revoke'],
      );
      await tester.pumpAndSettle();

      // 旧预览与寄语框被立即清除，显示失效安全占位
      expect(
        find.byKey(const Key('postcard_photo_invalidated_notice')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('postcard_polaroid_caption_text')), findsNothing);
      expect(find.byKey(const Key('postcard_personal_note_field')), findsNothing);

      // 点击保存和分享按钮均被拦截，绝不调用底层原生导出
      await tester.tap(find.byKey(const Key('postcard_save_btn')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('postcard_share_btn')));
      await tester.pump();
      expect(nativeExportCalls, equals(0));
    });
  });
}
