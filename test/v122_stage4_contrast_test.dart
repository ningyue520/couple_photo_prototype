import 'package:couple_photo_prototype/widgets/couple_anniversary_sheet.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (x > y ? x + .05 : y + .05) / (x > y ? y + .05 : x + .05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => GalleryThemePack.highContrastEnabled = false);

  test('six palettes preserve their defaults and meet text contrast', () {
    final before = {
      for (final id in GalleryThemeId.values)
        id: GalleryThemePack.of(id).textSecondary,
    };
    GalleryThemePack.highContrastEnabled = true;
    for (final id in GalleryThemeId.values) {
      final pack = GalleryThemePack.of(id);
      final adaptive = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: id,
        ambientTintEnabled: false,
      );
      for (final surface in [
        pack.canvasBase,
        pack.paperSurface,
        pack.cardSurface,
        pack.surfaceSecondary,
      ]) {
        expect(
          contrast(pack.textSecondary, surface),
          greaterThanOrEqualTo(4.5),
          reason: '${id.name} on $surface',
        );
      }
      expect(adaptive.textSecondary, pack.textSecondary);
    }
    GalleryThemePack.highContrastEnabled = false;
    for (final id in GalleryThemeId.values) {
      expect(GalleryThemePack.of(id).textSecondary, before[id]);
    }
  });

  test('setting defaults off, survives serialization and notifies theme', () {
    expect(LibraryThemePreferences.fromJson({}).highContrastTextEnabled, false);
    final saved = const LibraryThemePreferences().copyWith(
      highContrastTextEnabled: true,
    );
    expect(
      LibraryThemePreferences.fromJson(saved.toJsonFields())
          .highContrastTextEnabled,
      true,
    );
    final store = AlbumLibraryStore();
    final revision = store.themeSelectionNotifier.value;
    store.setHighContrastTextEnabled(true);
    expect(store.highContrastTextEnabled, true);
    expect(store.themeSelectionNotifier.value, revision + 1);
    store.dispose();
  });
  testWidgets('Profile input hint stays opaque in high contrast', (
    tester,
  ) async {
    GalleryThemePack.highContrastEnabled = true;
    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showCoupleAnniversarySheet(
                context,
                libraryStore: store,
                theme: theme,
                initialTab: CoupleHubTab.profile,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final hint = tester
        .widgetList<TextField>(find.byType(TextField))
        .firstWhere((field) => field.decoration?.hintText == '我的称呼（如：阿墨）')
        .decoration!
        .hintStyle!
        .color!;
    expect(hint.a, 1);
    expect(contrast(hint, theme.surfaceSecondary), greaterThanOrEqualTo(4.5));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
