import 'dart:math' as math;

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_album_cards.dart';
import 'package:couple_photo_prototype/pages/home/home_floating_dock.dart';
import 'package:couple_photo_prototype/pages/home/home_header_bar.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/create_album_sheet.dart';
import 'package:couple_photo_prototype/widgets/framed_photo_shell.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/liquid_glass.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/sparkle_burst_overlay.dart';
import 'package:couple_photo_prototype/widgets/surface_texture_layer.dart';
import 'package:couple_photo_prototype/widgets/theme_palette_sheet.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late Map<String, String> memoryFiles;

  setUp(() {
    memoryFiles = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'default';
      if (call.method == 'read') {
        return memoryFiles[fileName];
      }
      if (call.method == 'write') {
        memoryFiles[fileName] = args!['content'] as String;
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  test('五套深度主题严格遵守低饱和、浅色画布色差拉开与五维几何骨骼分明红线', () {
    expect(GalleryThemePack.all, hasLength(5));
    final textures = <GallerySurfaceTexture>{};
    final frames = <GalleryFrameStyle>{};
    final tags = <GalleryTagStyle>{};
    final catStyles = <GalleryCategoryIndicatorStyle>{};
    final cardRadii = <double>{};
    final dockRadii = <double>{};

    double rgbDist(Color a, Color b) {
      final dr = (a.r - b.r) * 255.0;
      final dg = (a.g - b.g) * 255.0;
      final db = (a.b - b.b) * 255.0;
      return math.sqrt(dr * dr + dg * dg + db * db);
    }

    for (final pack in GalleryThemePack.all) {
      textures.add(pack.surfaceTexture);
      frames.add(pack.frameStyle);
      tags.add(pack.tagStyle);
      catStyles.add(pack.categoryIndicatorStyle);
      cardRadii.add(pack.cardRadius);
      dockRadii.add(pack.dockRadius);

      final canvasSat = HSVColor.fromColor(pack.canvasBase).saturation;
      final accentSat = HSVColor.fromColor(pack.accent).saturation;
      final dangerSat = HSVColor.fromColor(pack.dangerColor).saturation;

      expect(
        canvasSat,
        lessThanOrEqualTo(0.18),
        reason: '${pack.label} 画布底色必须保持柔和低彩度',
      );
      expect(
        accentSat,
        lessThanOrEqualTo(0.45),
        reason: '${pack.label} 点缀色严禁大红大紫高饱和',
      );
      expect(
        dangerSat,
        lessThanOrEqualTo(0.72),
        reason: '${pack.label} 删除语义色禁止荧光饱和',
      );
    }

    expect(textures, hasLength(5));
    expect(frames, hasLength(5));
    expect(tags, hasLength(5));
    expect(catStyles, hasLength(5));
    expect(cardRadii, hasLength(5));
    expect(dockRadii.length, greaterThanOrEqualTo(3));

    // 4 套浅色画布两两色差明显拉开，且与各自亮白相纸之间具有温润实体层次对比
    final lightPacks = GalleryThemePack.all
        .where((p) => !p.isDark)
        .toList(growable: false);
    expect(lightPacks, hasLength(4));
    for (int i = 0; i < lightPacks.length; i++) {
      final paperContrast = rgbDist(
        lightPacks[i].canvasBase,
        lightPacks[i].paperSurface,
      );
      expect(
        paperContrast,
        greaterThanOrEqualTo(18.0),
        reason: '${lightPacks[i].label} 画布与相纸卡片必须有清晰实体明暗对比',
      );
      for (int j = i + 1; j < lightPacks.length; j++) {
        final pairDiff = rgbDist(
          lightPacks[i].canvasBase,
          lightPacks[j].canvasBase,
        );
        expect(
          pairDiff,
          greaterThanOrEqualTo(8.0),
          reason:
              '${lightPacks[i].label} 与 ${lightPacks[j].label} 浅色画布色差必须明显拉开',
        );
      }
    }

    // 校验 5 套关键几何形态骨骼，尤其是 porcelain 建筑微直角与零糊影
    expect(GalleryThemePack.warmPaper.cardRadius, 20.0);
    expect(GalleryThemePack.warmPaper.photoRadius, 12.0);
    expect(GalleryThemePack.warmPaper.dockRadius, 28.0);
    expect(GalleryThemePack.seaSalt.cardRadius, 24.0);
    expect(GalleryThemePack.seaSalt.photoRadius, 10.0);
    expect(GalleryThemePack.seaSalt.dockRadius, 28.0);
    expect(GalleryThemePack.teaHerb.cardRadius, 10.0);
    expect(GalleryThemePack.teaHerb.photoRadius, 6.0);
    expect(GalleryThemePack.teaHerb.dockRadius, 12.0);
    expect(GalleryThemePack.teaHerb.showHeaderSeal, isTrue);
    expect(GalleryThemePack.eveningCinema.cardRadius, 8.0);
    expect(GalleryThemePack.eveningCinema.photoRadius, 4.0);
    expect(GalleryThemePack.eveningCinema.dockRadius, 12.0);
    expect(GalleryThemePack.porcelain.cardRadius, 3.0);
    expect(GalleryThemePack.porcelain.photoRadius, 2.0);
    expect(GalleryThemePack.porcelain.dockRadius, 4.0);
    expect(GalleryThemePack.porcelain.usesHardEditorialOutline, isTrue);
    expect(GalleryThemePack.porcelain.shadowStrength, 0.0);
    expect(GalleryThemePack.porcelain.showHeaderEditorialRule, isTrue);

    // WCAG 对比度红线校验：eveningCinema onAccent、seaSalt textSecondary、warmPaper accent、teaHerb 方印字色
    double contrastRatio(Color fg, Color bg) {
      final l1 = fg.computeLuminance();
      final l2 = bg.computeLuminance();
      final hi = math.max(l1, l2);
      final lo = math.min(l1, l2);
      return (hi + 0.05) / (lo + 0.05);
    }

    final cinemaTheme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.eveningCinema,
      ambientTintEnabled: false,
    );
    expect(cinemaTheme.onAccent, const Color(0xFF181614));
    expect(
      contrastRatio(cinemaTheme.onAccent, GalleryThemePack.eveningCinema.accent),
      greaterThanOrEqualTo(4.5),
      reason: 'eveningCinema 暖金按钮上的 onAccent 必须满足 WCAG AA >= 4.5:1',
    );
    expect(
      contrastRatio(
        GalleryThemePack.seaSalt.textSecondary,
        GalleryThemePack.seaSalt.canvasBase,
      ),
      greaterThanOrEqualTo(4.8),
      reason: 'seaSalt 次要文字在晴雾画布上对比度必须 >= 4.8:1',
    );
    expect(
      contrastRatio(
        GalleryThemePack.warmPaper.accent,
        GalleryThemePack.warmPaper.canvasBase,
      ),
      greaterThanOrEqualTo(4.5),
      reason: 'warmPaper 暖陶强调色在燕麦画布上对比度必须 >= 4.5:1',
    );
    expect(
      contrastRatio(
        GalleryThemePack.teaHerbSealInk,
        GalleryThemePack.teaHerb.canvasBase,
      ),
      greaterThanOrEqualTo(4.5),
      reason: 'teaHerb 刊头「同框」方印字色在宣竹画布上对比度必须 >= 4.5:1',
    );
  });

  test('AlbumLibraryStore 支持五套主题与封面微光开关持久化恢复', () async {
    final seed = buildTestSeasideAlbum();
    final store1 = AlbumLibraryStore();
    addTearDown(store1.dispose);
    await store1.load(initialSeedAlbum: seed);

    expect(store1.galleryTheme, GalleryThemeId.warmPaper);
    expect(store1.ambientTintEnabled, isTrue);

    store1.setGalleryTheme(GalleryThemeId.teaHerb);
    store1.setAmbientTintEnabled(false);
    expect(store1.galleryTheme, GalleryThemeId.teaHerb);
    expect(store1.themeAtmosphere, ThemeAtmosphere.morningLight);
    expect(store1.ambientTintEnabled, isFalse);

    await store1.flush();

    final store2 = AlbumLibraryStore();
    addTearDown(store2.dispose);
    await store2.load();
    expect(store2.galleryTheme, GalleryThemeId.teaHerb);
    expect(store2.ambientTintEnabled, isFalse);

    final pureTheme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: store2.galleryTheme,
      photo: seed.coverPhoto,
      ambientTintEnabled: store2.ambientTintEnabled,
    );
    expect(pureTheme.surfacePrimary, GalleryThemePack.teaHerb.canvasBase);
    expect(pureTheme.accent, GalleryThemePack.teaHerb.accent);
  });

  testWidgets('ThemePaletteSheet 在 320x568 @1.5x 极端小屏零溢出并可切换 5 套主题', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load(initialSeedAlbum: buildTestSeasideAlbum());

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(320, 568),
          textScaler: TextScaler.linear(1.5),
        ),
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    showThemePaletteSheet(
                      context,
                      libraryStore: store,
                      theme: AdaptivePhotoTheme.fallbackLight,
                    );
                  },
                  child: const Text('打开画板'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开画板'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('theme_palette_sheet')), findsOneWidget);
    for (final id in GalleryThemeId.values) {
      expect(
        find.byKey(Key('theme_option_${id.storageValue}')),
        findsOneWidget,
        reason: '全部 5 张主题实景微缩样卡必须同时挂载在树中可点选',
      );
    }

    await tester.tap(find.byKey(const Key('theme_option_sea_salt')));
    await tester.pumpAndSettle();
    expect(store.galleryTheme, GalleryThemeId.seaSalt);

    await tester.ensureVisible(find.byKey(const Key('theme_option_porcelain')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('theme_option_porcelain')));
    await tester.pumpAndSettle();
    expect(store.galleryTheme, GalleryThemeId.porcelain);

    await tester.tap(find.byKey(const Key('theme_ambient_tint_switch')));
    await tester.pumpAndSettle();
    expect(store.ambientTintEnabled, isFalse);

    await tester.tap(find.byKey(const Key('theme_palette_close_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('theme_palette_sheet')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomeShellPage 260ms 内连切 Dock 相册与照片绝不触发重复 GlobalKey 异常', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(GlassToast.dismiss);

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);

    await tester.pumpWidget(
      CouplePhotoApp(
        albumOverride: buildTestSeasideAlbum(),
        libraryStoreOverride: store,
        skipIntro: true,
      ),
    );
    await tester.pumpAndSettle();

    // 在 AnimatedSwitcher 260ms 过渡窗口内快速连切 4 次
    await tester.tap(find.text('照片'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('相册'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('照片'));
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(find.text('相册'));
    await tester.pumpAndSettle();

    expect(find.text('海边那天'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('靠后分类浏览时删除靠前分类自动校准页码不越界错位', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(GlassToast.dismiss);

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);

    await tester.pumpWidget(
      CouplePhotoApp(
        albumOverride: buildTestSeasideAlbum(),
        libraryStoreOverride: store,
        skipIntro: true,
      ),
    );
    await tester.pumpAndSettle();

    // 切到第 3 个分类「纪念日」（空分类态）
    await tester.tap(find.text('纪念日'));
    await tester.pumpAndSettle();
    expect(find.text('「纪念日」里还没有相册'), findsOneWidget);

    // 删除靠前的「旅行」分类后，当前仍停留在「纪念日」且页面校准对齐
    await tester.longPress(find.text('旅行'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除此分类'));
    await tester.pumpAndSettle();

    final annivPage = find.byKey(const PageStorageKey<String>('cat_scroll_纪念日'));
    expect(annivPage, findsOneWidget);
    expect(tester.getTopLeft(annivPage).dx.abs(), lessThan(5.0));
    expect(find.text('「纪念日」里还没有相册'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ShimmerSweep(repeatCount: 2) 有限次扫光后自动停止零空转', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: ShimmerSweep(
              repeatCount: 2,
              child: SizedBox(width: 140, height: 80),
            ),
          ),
        ),
      ),
    );

    await tester.pump(const Duration(milliseconds: 500));
    expect(
      SchedulerBinding.instance.transientCallbackCount,
      greaterThan(0),
      reason: '扫光期间应当正在驱动动画帧',
    );

    // 推进两轮扫光周期（3400ms * 2 + 余量）
    await tester.pump(const Duration(milliseconds: 3400));
    await tester.pump(const Duration(milliseconds: 3400));
    await tester.pump(const Duration(milliseconds: 200));

    expect(
      SchedulerBinding.instance.transientCallbackCount,
      equals(0),
      reason: '有限次扫光结束后必须彻底停止 Ticker，禁止首页静止态空转',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('SparkleBurstOverlay 与 PostcardExportSheet 遵守低饱和暖色红线且零紫黑残留', (
    tester,
  ) async {
    final sparkleCtrl = SparkleBurstController();
    addTearDown(sparkleCtrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: <Widget>[
              const SizedBox.expand(),
              SparkleBurstOverlay(controller: sparkleCtrl),
            ],
          ),
        ),
      ),
    );
    sparkleCtrl.burstHeartAt(const Offset(120, 200));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 900));
    expect(tester.takeException(), isNull);
    expect(
      HSVColor.fromColor(AppTheme.accentRoseGlow).saturation,
      lessThanOrEqualTo(0.35),
    );

    final store = AlbumLibraryStore();
    final interactions = MemoryInteractionStore();
    addTearDown(store.dispose);
    addTearDown(interactions.dispose);
    final seed = buildTestSeasideAlbum();
    await store.load(initialSeedAlbum: seed);
    await interactions.load();
    final entry = LibraryPhotoEntry(album: seed, photo: seed.photos.first);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showPostcardExportSheet(
                context,
                entry: entry,
                libraryStore: store,
                interactionStore: interactions,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                  ambientTintEnabled: false,
                ),
              ),
              child: const Text('打开明信片'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开明信片'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('杂志胶片卡'));
    await tester.pumpAndSettle();

    // 确认胶片卡容器底色为低饱和暖炭黑（<= 0.18）且无旧紫黑 #141118 / #1A171C
    final containers = tester.widgetList<Container>(find.byType(Container));
    final hasOldPurpleBlack = containers.any((c) {
      final dec = c.decoration;
      if (dec is BoxDecoration && dec.color != null) {
        final hex = dec.color!.toARGB32() & 0x00FFFFFF;
        return hex == 0x141118 || hex == 0x1A171C;
      }
      return false;
    });
    expect(hasOldPurpleBlack, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomeHorizontalAlbumCard 在 320dp @1.5x 与 40 字超长标题下摘要不被压碎且播放钮可点击', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final base = buildTestSeasideAlbum();
    final longAlbum = AlbumModel(
      albumId: 'long_title_40',
      title: '跨越四季与星辰大海的独家浪漫摄影回忆珍藏纪念画册合集第一辑完整版典藏永远不忘呀',
      date: '2026.09.19',
      subtitle: '风很大，但橘子汽水是甜的',
      coupleLabel: base.coupleLabel,
      coverPhotoId: base.coverPhotoId,
      closingLine: base.closingLine,
      photos: base.photos,
      category: '旅行',
    );
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      ambientTintEnabled: false,
    );
    var played = false;

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(320, 568),
          textScaler: TextScaler.linear(1.5),
        ),
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: HomeHorizontalAlbumCard(
                  album: longAlbum,
                  pageTheme: theme,
                  albumTheme: theme,
                  screenWidth: 320,
                  dpr: 1.0,
                  highlightNew: false,
                  onOpenAlbum: () {},
                  onLongPress: () {},
                  onPlayAlbum: () => played = true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final snippetFinder = find.text(longAlbum.photos.first.caption);
    expect(snippetFinder, findsOneWidget);
    expect(
      tester.getSize(snippetFinder).height,
      greaterThanOrEqualTo(16.0),
      reason: '40字长标题@1.5x下摘要不得被压碎成单像素线',
    );

    final playBtn = find.bySemanticsLabel('放映「${longAlbum.title}」');
    expect(playBtn.hitTestable(), findsOneWidget);
    await tester.tap(playBtn);
    await tester.pump();
    expect(played, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('五套主题顶栏分类栏底栏相框与空态卡在 320x568 @1.5x 零溢出且锚点完整', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pageNotifier = ValueNotifier<double>(1.0);
    addTearDown(pageNotifier.dispose);

    for (final themeId in GalleryThemeId.values) {
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: themeId,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(1.5),
          ),
          child: MaterialApp(
            home: Scaffold(
              backgroundColor: theme.canvasBase,
              body: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  SurfaceTextureLayer(theme: theme),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      HomeMagazineHeader(
                        theme: theme,
                        atmosphere: ThemeAtmosphere.morningLight,
                        coupleLabel: '林深与初夏',
                        togetherDays: 520,
                        albumCount: 3,
                        totalPhotoCount: 28,
                        onSearchTap: () {},
                        onAtmosphereTap: () {},
                        onCoupleProfileTap: () {},
                        onSettingsTap: () {},
                      ),
                      HomeCategoryTabBar(
                        tabs: const <String>['全部', '旅行', '纪念日', '日常'],
                        categoryPageValue: pageNotifier,
                        selectedCategory: '旅行',
                        theme: theme,
                        onSelectCategory: (_) {},
                        onLongPressCategory: (_) {},
                        onAddCategoryTap: () {},
                      ),
                      Expanded(
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 88),
                          child: Column(
                            children: <Widget>[
                              FramedPhotoShell(
                                theme: theme,
                                frameIndexLabel: '01',
                                child: const AspectRatio(
                                  aspectRatio: 1.6,
                                  child: ColoredBox(color: Color(0xFF9E9B95)),
                                ),
                              ),
                              const SizedBox(height: 12),
                              HomeEmptyGalleryCard(
                                category: '全部',
                                theme: theme,
                                onCreateAlbum: () {},
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: 12,
                    child: HomeFloatingDock(
                      theme: theme,
                      tilt: Offset.zero,
                      activeTab: HomeTab.albums,
                      dimmed: false,
                      onSelectTab: (_) {},
                      onPlusPressed: () {},
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 关键文本与语义锚点在 5 套主题下全部保持可定位
      expect(find.text('与你同框'), findsOneWidget);
      expect(find.byKey(const Key('home_settings_btn')), findsOneWidget);
      expect(find.bySemanticsLabel('搜索回忆'), findsOneWidget);
      expect(find.bySemanticsLabel('切换主题氛围'), findsOneWidget);
      expect(find.bySemanticsLabel('画廊设置与备份'), findsOneWidget);
      expect(find.bySemanticsLabel('新建或导入'), findsOneWidget);
      expect(
        find.text('旅行'),
        findsOneWidget,
        reason: '${theme.pack.label} 分类栏必须保留原始文本节点',
      );
      expect(find.text('私人画廊还是空的'), findsOneWidget);
      expect(find.text('创建第一本相册'), findsOneWidget);

      if (themeId == GalleryThemeId.eveningCinema) {
        expect(find.text('FILM · 01A'), findsOneWidget);
        expect(find.text('FILM · 00A'), findsOneWidget);
      }
      if (themeId == GalleryThemeId.porcelain) {
        expect(find.text('FIG.01'), findsOneWidget);
        expect(find.text('FIG.00'), findsOneWidget);
      }
      if (themeId == GalleryThemeId.teaHerb) {
        expect(find.text('同框'), findsOneWidget);
      }

      expect(
        tester.takeException(),
        isNull,
        reason: '${theme.pack.label} 在 320x568 @1.5x 下必须零溢出零异常',
      );
    }
  });

  testWidgets('GalleryPhotoCard 在 porcelain/suppressShadow/lightweight 下零糊影且 FramedPhotoShell 支持无动画退化', (
    tester,
  ) async {
    final seed = buildTestSeasideAlbum();
    final photo = seed.photos.first;
    final porcelainTheme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.porcelain,
      ambientTintEnabled: false,
    );
    final warmTheme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
      ambientTintEnabled: false,
    );
    final memProvider = MemoryImage(
      Uint8List.fromList(<int>[
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
        0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
      ]),
    );

    bool hasAnyCardShadow(WidgetTester t, Finder root) {
      final containers = t.widgetList<Container>(
        find.descendant(of: root, matching: find.byType(Container)),
      );
      for (final c in containers) {
        final dec = c.decoration;
        if (dec is BoxDecoration &&
            dec.boxShadow != null &&
            dec.boxShadow!.isNotEmpty) {
          return true;
        }
      }
      return false;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: <Widget>[
              SizedBox(
                key: const Key('card_porcelain'),
                width: 120,
                height: 120,
                child: GalleryPhotoCard(
                  photo: photo,
                  provider: memProvider,
                  theme: porcelainTheme,
                  onTap: () {},
                ),
              ),
              SizedBox(
                key: const Key('card_suppressed'),
                width: 120,
                height: 120,
                child: GalleryPhotoCard(
                  photo: photo,
                  provider: memProvider,
                  theme: warmTheme,
                  suppressShadow: true,
                  onTap: () {},
                ),
              ),
              SizedBox(
                key: const Key('shell_static'),
                width: 160,
                child: FramedPhotoShell(
                  theme: warmTheme,
                  animateThemeTransition: false,
                  child: const SizedBox(height: 80),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      hasAnyCardShadow(tester, find.byKey(const Key('card_porcelain'))),
      isFalse,
      reason: 'porcelain 主题下 GalleryPhotoCard 必须严格零糊影',
    );
    expect(
      hasAnyCardShadow(tester, find.byKey(const Key('card_suppressed'))),
      isFalse,
      reason: 'suppressShadow: true 时 GalleryPhotoCard 必须零阴影防止多层叠套',
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('shell_static')),
        matching: find.byType(AnimatedContainer),
      ),
      findsNothing,
      reason: 'FramedPhotoShell(animateThemeTransition: false) 必须退化为无状态 Container',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('空分类建册自动预选当前分类且跨多格点分类与中途手势接管无状态失步', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(GlassToast.dismiss);

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);

    await tester.pumpWidget(
      CouplePhotoApp(
        albumOverride: buildTestSeasideAlbum(),
        libraryStoreOverride: store,
        skipIntro: true,
      ),
    );
    await tester.pumpAndSettle();

    // 1. 跨多格点击分类：从第 0 页「全部」直接跨多格跳至最后一项「日常」（下标 3），绝不被途经页劫持
    await tester.tap(find.text('日常'));
    await tester.pumpAndSettle();

    final dailyPage = find.byKey(const PageStorageKey<String>('cat_scroll_日常'));
    expect(dailyPage, findsOneWidget);
    expect(tester.getTopLeft(dailyPage).dx.abs(), lessThan(5.0));
    expect(find.text('「日常」里还没有相册'), findsOneWidget);

    // 2. 在空分类「日常」直接点「创建「日常」相册」，应自动预选「日常」并建册归入该分类
    await tester.tap(find.text('创建「日常」相册'));
    await tester.pumpAndSettle();

    final titleField = find.widgetWithText(TextField, '相册名称');
    expect(titleField, findsOneWidget);
    await tester.enterText(titleField, '日常咖啡小记');
    await tester.pumpAndSettle();

    final submitBtn = find.text('创建相册');
    await tester.ensureVisible(submitBtn);
    await tester.pumpAndSettle();
    await tester.tap(submitBtn);
    await tester.pumpAndSettle();

    final created = store.albums.firstWhere((a) => a.title == '日常咖啡小记');
    expect(
      created.category,
      '日常',
      reason: '从空分类入口建册必须自动预选当前分类并保存至该分类',
    );
    expect(find.text('日常咖啡小记'), findsOneWidget);

    // 3. 跨多格返回「全部」动画途中手指抢拖接管，落定后页面与选中状态同步且后续仍可正常切换（绝不残留脏守卫卡死）
    await tester.tap(find.text('全部'));
    await tester.pump(const Duration(milliseconds: 90));
    await tester.fling(
      find.byType(PageView),
      const Offset(-220, 0),
      900,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 验证抢拖打断后仍可立即点击「纪念日」精准落位
    await tester.tap(find.text('纪念日'));
    await tester.pumpAndSettle();
    final annivPage = find.byKey(const PageStorageKey<String>('cat_scroll_纪念日'));
    expect(annivPage, findsOneWidget);
    expect(tester.getTopLeft(annivPage).dx.abs(), lessThan(5.0));
    expect(tester.takeException(), isNull);

    // 4. 直接调用 showCreateOrEditAlbumSheet 传入非法分类应安全回退至首合法分类
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: ElevatedButton(
              onPressed: () => showCreateOrEditAlbumSheet(
                ctx,
                libraryStore: store,
                theme: AdaptivePhotoTheme.fallbackLight,
                initialCategory: '不存在的分类',
              ),
              child: const Text('测试非法预选'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('测试非法预选'));
    await tester.pumpAndSettle();
    expect(find.text('所属分类'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
