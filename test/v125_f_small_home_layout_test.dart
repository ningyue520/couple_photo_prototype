import 'package:couple_photo_prototype/pages/home/home_header_bar.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('320dp home keeps title and empty description at large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final theme = AdaptivePhotoTheme.fallbackLight;
    var searchTaps = 0;
    Widget page(double scale) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
        ),
        child: child!,
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Column(
            children: [
              HomeMagazineHeader(
                theme: theme,
                atmosphere: ThemeAtmosphere.morningLight,
                coupleLabel: '我的画册',
                togetherDays: null,
                albumCount: 0,
                totalPhotoCount: 0,
                onSearchTap: () => searchTaps++,
                onAtmosphereTap: () {},
                onCoupleProfileTap: () {},
                onSettingsTap: () {},
              ),
              DeskEmptyGalleryStage(
                category: '全部',
                theme: theme,
                screenWidth: 320,
                hPad: 16,
                compactHeight: false,
                safeBottom: 0,
                coupleLabel: '我的画册',
                coupleSignature: '',
                togetherDays: null,
                nextMilestoneSummary: null,
                capsule: null,
                capsuleDismissed: false,
                motionCount: 0,
                onCreateAlbum: () {},
                onCoupleProfileTap: () {},
                onOpenMotionMoments: () {},
                onCapsuleQuickTap: () {},
              ),
            ],
          ),
        ),
      ),
    );

    for (final scale in [1.0, 2.0]) {
      await tester.pumpWidget(page(scale));
      await tester.pumpAndSettle();
      final title = find.text('与你同框');
      final description = find.text('在阳光桌面上摆出第一本影集，装裱属于你们的合照');
      expect(title, findsOneWidget);
      expect(description, findsOneWidget);
      expect(tester.renderObject<RenderParagraph>(title).didExceedMaxLines, isFalse);
      expect(
        tester.renderObject<RenderParagraph>(description).didExceedMaxLines,
        isFalse,
      );
      expect(tester.getRect(title).right, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
      await tester.tap(find.bySemanticsLabel('搜索回忆'));
      await tester.pump();
    }
    expect(searchTaps, 2);
  });
}
