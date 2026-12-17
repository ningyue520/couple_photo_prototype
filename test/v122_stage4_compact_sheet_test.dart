import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final height in [360.0, 844.0]) {
    testWidgets('sheet keeps the action reachable at height $height', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(320, height);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var pressed = false;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showGalleryModalSheet<void>(
                    context: context,
                    theme: theme,
                    title: '测试标题',
                    subtitle: '测试说明',
                    showCloseButton: true,
                    builder: (_) => ListView(
                      children: [
                        const SizedBox(height: 500),
                        ElevatedButton(
                          key: const Key('save'),
                          onPressed: () {
                            pressed = true;
                          },
                          child: const Text('保存'),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      final sheet = find.byType(GalleryModalSheet);
      expect(sheet, findsOneWidget);
      final box = tester.getRect(sheet);
      if (height == 360) expect(box.height, greaterThanOrEqualTo(338));
      await tester.scrollUntilVisible(
        find.byKey(const Key('save')),
        250,
        scrollable: find
            .descendant(of: sheet, matching: find.byType(Scrollable))
            .first,
      );
      expect(
        tester.getSize(find.byKey(const Key('save'))).height,
        greaterThanOrEqualTo(44),
      );
      await tester.tap(find.byKey(const Key('save')));
      await tester.pump();
      expect(pressed, isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
