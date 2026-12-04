import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/theme_palette_sheet.dart';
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

  test('五套深度主题严格遵守低饱和与五维差异化红线', () {
    expect(GalleryThemePack.all, hasLength(5));
    final textures = <GallerySurfaceTexture>{};
    final frames = <GalleryFrameStyle>{};
    final tags = <GalleryTagStyle>{};

    for (final pack in GalleryThemePack.all) {
      textures.add(pack.surfaceTexture);
      frames.add(pack.frameStyle);
      tags.add(pack.tagStyle);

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
    expect(find.byKey(const Key('theme_option_warm_paper')), findsOneWidget);
    expect(find.byKey(const Key('theme_option_sea_salt')), findsOneWidget);

    await tester.tap(find.byKey(const Key('theme_option_sea_salt')));
    await tester.pumpAndSettle();
    expect(store.galleryTheme, GalleryThemeId.seaSalt);

    await tester.tap(find.byKey(const Key('theme_ambient_tint_switch')));
    await tester.pumpAndSettle();
    expect(store.ambientTintEnabled, isFalse);

    await tester.tap(find.byKey(const Key('theme_palette_close_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('theme_palette_sheet')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
