import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:couple_photo_prototype/widgets/anniversary_date_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _storageChannel = MethodChannel('couple_photo_prototype/storage');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(_storageChannel, null));

  testWidgets('双人档案弹窗唤起定制相爱纪念日选择器并支持切月、年月跳转、手动输入与回写', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      if (call.method == 'read') return null;
      return true;
    });

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load(
      initialSeedAlbum: const AlbumModel(
        albumId: 'archive',
        title: 'Archive',
        date: '',
        subtitle: '',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: '',
        closingLine: '',
        photos: <PhotoItem>[],
      ),
    );
    store.updateCoupleProfile(anniversaryDate: '2025.05.20');

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showCoupleLabelDialog(
                  context,
                  libraryStore: store,
                  theme: AdaptivePhotoTheme.fallbackLight,
                ),
                child: const Text('打开双人档案'),
              );
            },
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开双人档案'));
    await tester.pumpAndSettle();

    // 切到「纪念日」Tab 并点选已有纪念日条目进入编辑，再唤起中文日期选择器
    await tester.tap(find.byKey(const Key('couple_tab_anniversaries')));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('2025.05.20'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('anniversary_date_picker_row')));
    await tester.pumpAndSettle();

    expect(find.text('选择相爱纪念日'), findsOneWidget);
    expect(find.text('5月20日周二'), findsOneWidget);
    expect(find.text('2025年5月'), findsOneWidget);

    // 点击左右箭头切月
    await tester.tap(find.byTooltip('上个月'));
    await tester.pumpAndSettle();
    expect(find.text('2025年4月'), findsOneWidget);

    await tester.tap(find.byTooltip('下个月'));
    await tester.pumpAndSettle();
    expect(find.text('2025年5月'), findsOneWidget);

    // 横向左滑切换到下个月（2025年6月）
    await tester.drag(find.text('20'), const Offset(-140, 0));
    await tester.pumpAndSettle();
    expect(find.text('2025年6月'), findsOneWidget);

    // 点击年月切换进入年月快捷选择，选择 2024 年 2 月
    await tester.tap(find.text('2025年6月'));
    await tester.pumpAndSettle();
    expect(find.text('回到今天'), findsOneWidget);

    await tester.tap(find.text('2024年'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2月'));
    await tester.pumpAndSettle();
    expect(find.text('2024年2月'), findsOneWidget);

    // 再次打开年月选择并点击「回到今天」
    await tester.tap(find.text('2024年2月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('回到今天'));
    await tester.pumpAndSettle();
    final now = DateTime.now();
    expect(find.text('${now.year}年${now.month}月'), findsOneWidget);

    // 点击铅笔切换为手动输入，输入 2025-05-14 并点对勾完成输入
    await tester.tap(find.byTooltip('手动输入日期'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '2025-05-14');
    await tester.pump();
    await tester.tap(find.byTooltip('完成输入'));
    await tester.pumpAndSettle();
    expect(find.text('5月14日周三'), findsOneWidget);
    expect(find.text('2025年5月'), findsOneWidget);

    // 在日历中点击 21 号并确定，验证回写到双人档案弹窗
    await tester.tap(find.text('21'));
    await tester.pumpAndSettle();
    expect(find.text('5月21日周三'), findsOneWidget);

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(find.text('选择相爱纪念日'), findsNothing);
    expect(find.textContaining('2025.05.21'), findsOneWidget);
  });

  testWidgets('360dp 窄屏与 1.3x 放大字体下浅色与深色纪念日弹窗均零溢出', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    for (final theme in <AdaptivePhotoTheme>[
      AdaptivePhotoTheme.fallbackLight,
      AdaptivePhotoTheme.fallbackDark,
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.3),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showAnniversaryDatePickerDialog(
                  context,
                  initialDate: DateTime(2025, 5, 20),
                  firstDate: DateTime(2000, 1, 1),
                  lastDate: DateTime(2026, 12, 2),
                  theme: theme,
                ),
                child: const Text('打开日期选择器'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开日期选择器'));
      await tester.pumpAndSettle();
      expect(find.text('5月20日周二'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
    }
  });
}
