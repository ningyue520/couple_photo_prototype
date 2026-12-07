import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/qr_scanner_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/app_window_spec.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/album_day_chapters.dart';
import 'package:couple_photo_prototype/utils/couple_label_parser.dart';
import 'package:couple_photo_prototype/utils/qr_code_encoder.dart';
import 'package:couple_photo_prototype/widgets/album_chapter_toc_sheet.dart';
import 'package:couple_photo_prototype/widgets/category_manager_sheet.dart';
import 'package:couple_photo_prototype/widgets/couple_anniversary_sheet.dart';
import 'package:couple_photo_prototype/widgets/create_album_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/theme_palette_sheet.dart';
import 'package:couple_photo_prototype/widgets/time_capsule_editor_sheet.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/widget_studio_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);

AdaptivePhotoTheme _testTheme() => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: GalleryThemeId.warmPaper,
  ambientTintEnabled: false,
);

void _verifyQrIsoStructure(QrCodeMatrix matrix) {
  final int n = matrix.size;
  expect(n, matrix.version * 4 + 17);

  // 1. 校验 3 个 7×7 Finder Patterns + 1-module 白色 Separator
  void verifyFinder(int top, int left) {
    for (int dy = -1; dy <= 7; dy++) {
      for (int dx = -1; dx <= 7; dx++) {
        final int r = top + dy;
        final int c = left + dx;
        if (r < 0 || r >= n || c < 0 || c >= n) continue;
        final bool expectedDark;
        if (dy == -1 || dy == 7 || dx == -1 || dx == 7) {
          expectedDark = false; // Separator 必须全白
        } else {
          final int dist = (dy - 3).abs() > (dx - 3).abs()
              ? (dy - 3).abs()
              : (dx - 3).abs();
          expectedDark = dist != 2;
        }
        expect(
          matrix.moduleAt(r, c),
          expectedDark,
          reason: 'Finder($top,$left) 在 ($r,$c) 与 ISO/IEC 18004 不一致',
        );
      }
    }
  }

  verifyFinder(0, 0);
  verifyFinder(0, n - 7);
  verifyFinder(n - 7, 0);

  // 2. 校验 Timing Patterns（第 6 行和第 6 列，8..n-9）
  for (int i = 8; i <= n - 9; i++) {
    expect(
      matrix.moduleAt(6, i),
      i.isEven,
      reason: '水平 Timing Pattern 在 (6, $i) 异常',
    );
    expect(
      matrix.moduleAt(i, 6),
      i.isEven,
      reason: '垂直 Timing Pattern 在 ($i, 6) 异常',
    );
  }

  // 3. 校验固定 Dark Module：(n - 8, 8)
  expect(matrix.moduleAt(n - 8, 8), isTrue);

  // 4. 校验双副本 15-bit Format Information（BCH 15,5 + 0x5412）
  final int expectedFormat = QrCodeEncoder.computeFormatBits(
    matrix.errorCorrectionLevel,
    matrix.maskPattern,
  );
  // 副本 1
  for (int i = 0; i <= 5; i++) {
    expect(matrix.moduleAt(i, 8), ((expectedFormat >> i) & 1) != 0);
  }
  expect(matrix.moduleAt(7, 8), ((expectedFormat >> 6) & 1) != 0);
  expect(matrix.moduleAt(8, 8), ((expectedFormat >> 7) & 1) != 0);
  expect(matrix.moduleAt(8, 7), ((expectedFormat >> 8) & 1) != 0);
  for (int i = 9; i < 15; i++) {
    expect(matrix.moduleAt(8, 14 - i), ((expectedFormat >> i) & 1) != 0);
  }
  // 副本 2
  for (int i = 0; i < 8; i++) {
    expect(matrix.moduleAt(8, n - 1 - i), ((expectedFormat >> i) & 1) != 0);
  }
  for (int i = 8; i < 15; i++) {
    expect(matrix.moduleAt(n - 15 + i, 8), ((expectedFormat >> i) & 1) != 0);
  }

  // 5. Version >= 7 时校验双副本 18-bit Version Information（BCH 18,6）
  if (matrix.version >= 7) {
    final int expectedVer = QrCodeEncoder.computeVersionBits(matrix.version);
    for (int i = 0; i < 18; i++) {
      final bool bit = ((expectedVer >> i) & 1) != 0;
      final int a = n - 11 + (i % 3);
      final int b = i ~/ 3;
      expect(matrix.moduleAt(a, b), bit);
      expect(matrix.moduleAt(b, a), bit);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Map<String, String> storageFiles;

  setUp(() {
    storageFiles = <String, String>{};
    GlassToast.dismiss();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
      final key =
          args['fileName']?.toString() ?? args['key']?.toString() ?? 'default';
      switch (call.method) {
        case 'read':
          return storageFiles[key];
        case 'readDetailed':
          return <String, Object?>{'ok': true, 'data': storageFiles[key]};
        case 'write':
        case 'writeDetailed':
          storageFiles[key] =
              args['data']?.toString() ?? args['value']?.toString() ?? '';
          return <String, Object?>{'ok': true};
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
  });

  tearDown(() {
    GlassToast.dismiss();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(QrScannerChannel.methodChannel, null);
    messenger.setMockStreamHandler(QrScannerChannel.eventChannel, null);
  });

  group('Group 1: 纯 Dart ISO/IEC 18004 QR Code 编码器与 StandardQrCodeView', () {
    test('短串、~240B 配对载荷、中文 UTF-8 与 ECC-Q 均符合 ISO/IEC 18004 标准', () {
      // ISO Annex D 标准向量：Version 7 BCH(18,6) = 0x07C94
      expect(QrCodeEncoder.computeVersionBits(7), 0x07C94);
      // ISO Table C.1 标准向量：ECC-M + mask 0 = 0x5412
      expect(
        QrCodeEncoder.computeFormatBits(QrErrorCorrectionLevel.medium, 0),
        0x5412,
      );

      // 1) 短串 -> Version 1 (21×21)
      final shortQr = QrCodeEncoder.encode(
        'HELLO-QR',
        ecc: QrErrorCorrectionLevel.medium,
      );
      expect(shortQr.version, 1);
      expect(shortQr.size, 21);
      expect(shortQr.maskPattern, inInclusiveRange(0, 7));
      _verifyQrIsoStructure(shortQr);

      // 2) 中等配对载荷（约 245 字节 JSON）在 ECC-M 与 ECC-Q 下的编码与纠错码校验
      final pairingPayload =
          '{"v":2,"type":"withyou_pair","spaceId":"sp_9f8e7d6c5b4a3210",'
          '"pubKey":"MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA7x9z2kL8mN4pQ6rS",'
          '"lan":"192.168.31.108:48712","token":"wax_seal_2026_alpha_9918273645",'
          '"nick":"A_Mo_And_You","device":"tablet_v11_1_pairing"}';
      expect(pairingPayload.length, greaterThanOrEqualTo(240));

      final midMedium = QrCodeEncoder.encode(
        pairingPayload,
        ecc: QrErrorCorrectionLevel.medium,
      );
      expect(midMedium.version, greaterThanOrEqualTo(11));
      expect(midMedium.size, midMedium.version * 4 + 17);
      _verifyQrIsoStructure(midMedium);

      final midQuartile = QrCodeEncoder.encode(
        pairingPayload,
        ecc: QrErrorCorrectionLevel.quartile,
      );
      expect(midQuartile.version, greaterThanOrEqualTo(13));
      expect(midQuartile.size, midQuartile.version * 4 + 17);
      _verifyQrIsoStructure(midQuartile);

      // 确认非功能数据区包含有效深浅交替模块（验证数据 + RS 纠错码已真实写入）
      int darkDataModules = 0;
      int lightDataModules = 0;
      for (int r = 0; r < midQuartile.size; r++) {
        for (int c = 0; c < midQuartile.size; c++) {
          if (midQuartile.isFunctionModule(r, c)) continue;
          if (midQuartile.moduleAt(r, c)) {
            darkDataModules++;
          } else {
            lightDataModules++;
          }
        }
      }
      expect(darkDataModules, greaterThan(100));
      expect(lightDataModules, greaterThan(100));

      // 3) 中文 UTF-8 载荷
      final cnQr = QrCodeEncoder.encode(
        '与你同框 · 把并肩看过的光影都收进私人画册（火漆信物码）',
        ecc: QrErrorCorrectionLevel.quartile,
      );
      expect(cnQr.size, cnQr.version * 4 + 17);
      _verifyQrIsoStructure(cnQr);
    });

    testWidgets('StandardQrCodeView 正常渲染且居中微章自动提升至 ECC-Q/H', (tester) async {
      const sealedView = StandardQrCodeView(
        key: Key('std_qr_sealed'),
        data: 'withyou://pair/test-wax-token-2026',
        size: 220,
        errorCorrectionLevel: QrErrorCorrectionLevel.medium,
        showCenterSeal: true,
      );
      expect(
        sealedView.effectiveErrorCorrectionLevel,
        QrErrorCorrectionLevel.quartile,
      );

      const highView = StandardQrCodeView(
        data: 'withyou://pair/high-ecc',
        size: 180,
        errorCorrectionLevel: QrErrorCorrectionLevel.high,
        showCenterSeal: true,
      );
      expect(
        highView.effectiveErrorCorrectionLevel,
        QrErrorCorrectionLevel.high,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  StandardQrCodeView(
                    key: Key('std_qr_plain'),
                    data: 'withyou://lan/192.168.1.2:48712',
                    size: 180,
                  ),
                  SizedBox(height: 16),
                  sealedView,
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('std_qr_plain')), findsOneWidget);
      expect(find.byKey(const Key('std_qr_sealed')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('Group 2: 单/双人档案解析器与 AlbumLibraryStore 分态便捷方法', () {
    test('CoupleLabelParser 单/双人分态完全精确且 100% 兼容原有 parse/format/authorOptions', () {
      // 原有行为零回归
      final parsed = CoupleLabelParser.parse('林晚 · 陈屿');
      expect(parsed.selfName, '林晚');
      expect(parsed.partnerName, '陈屿');
      expect(parsed.connector, '·');
      expect(
        CoupleLabelParser.format(
          selfName: '林晚',
          partnerName: '陈屿',
          connector: '♡',
        ),
        '林晚 ♡ 陈屿',
      );
      expect(CoupleLabelParser.authorOptions('林晚 · 陈屿'), <String>['林晚', '陈屿']);

      // soloNameOf
      expect(CoupleLabelParser.soloNameOf(''), '我');
      expect(CoupleLabelParser.soloNameOf('我 & 你'), '我');
      expect(CoupleLabelParser.soloNameOf('小满 & 阿泽'), '我');
      expect(CoupleLabelParser.soloNameOf('阿墨 & 你'), '阿墨');
      expect(CoupleLabelParser.soloNameOf('阿墨'), '阿墨');

      // displayLabelForMode
      expect(
        CoupleLabelParser.displayLabelForMode('我 & 你', isPaired: false),
        '我的画册',
      );
      expect(
        CoupleLabelParser.displayLabelForMode(
          '小满 & 阿泽',
          isPaired: false,
          soloFallback: '私人画册',
        ),
        '私人画册',
      );
      expect(
        CoupleLabelParser.displayLabelForMode('阿墨 & 你', isPaired: false),
        '阿墨',
      );
      expect(
        CoupleLabelParser.displayLabelForMode(
          '我 & 你',
          isPaired: false,
          selfNameOverride: '晚风',
        ),
        '晚风',
      );
      expect(
        CoupleLabelParser.displayLabelForMode(
          '林晚 · 陈屿',
          isPaired: true,
          selfNameOverride: '晚晚',
        ),
        '晚晚 · 陈屿',
      );
      expect(
        CoupleLabelParser.displayLabelForMode(
          '林晚 ♡ 陈屿',
          isPaired: true,
          partnerNameOverride: '阿屿',
        ),
        '林晚 ♡ 阿屿',
      );

      // displaySubtitleForMode
      expect(
        CoupleLabelParser.displaySubtitleForMode(
          '我 & 你',
          isPaired: false,
          defaultSoloSubtitle: '把此刻的光影收进画册',
          defaultCoupleSubtitle: '记录并肩走过的每一天',
        ),
        '把此刻的光影收进画册',
      );
      expect(
        CoupleLabelParser.displaySubtitleForMode(
          '阿墨 & 你',
          isPaired: false,
          defaultSoloSubtitle: '把此刻的光影收进画册',
          defaultCoupleSubtitle: '记录并肩走过的每一天',
        ),
        '阿墨 · 把此刻的光影收进画册',
      );
      expect(
        CoupleLabelParser.displaySubtitleForMode(
          '阿墨 · 念念',
          isPaired: true,
          defaultSoloSubtitle: '把此刻的光影收进画册',
          defaultCoupleSubtitle: '记录并肩走过的每一天',
        ),
        '阿墨 · 念念 · 记录并肩走过的每一天',
      );
    });

    test('AlbumLibraryStore 单人更新保留原右名与连接符，双人空间同步保留连接符与签名', () async {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();

      expect(store.soloDisplayName(), '我');
      expect(store.displayProfileLabel(isPaired: false), '我的画册');

      store.updateCoupleProfile(
        coupleLabel: '阿墨 · 念念',
        signature: '慢一点，把日常过成电影',
      );
      // 单人模式仅更新左名与签名，保留既有连接符 '·' 与右名 '念念'
      store.updateSoloProfile(selfName: '清墨', signature: '今日微风正好');
      expect(store.coupleLabel, '清墨 · 念念');
      expect(store.coupleSignature, '今日微风正好');
      expect(store.soloDisplayName(), '清墨');
      expect(store.displayProfileLabel(isPaired: false), '清墨');

      // 从双人空间同步双方昵称，保留连接符 '·' 与签名 '今日微风正好'
      store.syncCoupleProfileFromSpace(selfName: '林清墨', partnerName: '苏念念');
      expect(store.coupleLabel, '林清墨 · 苏念念');
      expect(store.coupleSignature, '今日微风正好');
      expect(store.displayProfileLabel(isPaired: true), '林清墨 · 苏念念');
    });
  });

  group('Group 3: CoupleAnniversarySheet 单/双人分态与平板 1280×800 弹层规范化', () {
    testWidgets('单人态隐藏 TA/互换并显示「我的档案」，双人态显示「双人档案」与完整控件，平板无抓手无 overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();

      final theme = _testTheme();
      bool openedCoupleSpace = false;
      String? savedSelf;
      String? savedPartner;
      late BuildContext hostCtx;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                hostCtx = ctx;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // 1) 单人模式（isPaired: false）
      showCoupleAnniversarySheet(
        hostCtx,
        libraryStore: store,
        theme: theme,
        initialTab: CoupleHubTab.profile,
        isPaired: false,
        onOpenCoupleSpace: () => openedCoupleSpace = true,
        onProfileSaved: (selfName, partnerName) {
          savedSelf = selfName;
          savedPartner = partnerName;
        },
      );
      await tester.pumpAndSettle();

      // 平板横屏居中精装弹窗，无手机抓手横杠，零异常
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      expect(find.byKey(const Key('couple_anniversary_phone_handle')), findsNothing);
      expect(find.byKey(const Key('gallery_modal_sheet_handle')), findsNothing);
      expect(find.byKey(const Key('couple_sheet_close_btn')), findsOneWidget);

      // 单人态标签、单圆章、隐藏 TA / 连接符 / 互换
      expect(find.text('我的档案'), findsOneWidget);
      expect(find.text('双人档案'), findsNothing);
      expect(find.byKey(const Key('couple_solo_monogram_seal')), findsOneWidget);
      expect(find.byKey(const Key('couple_self_name_field')), findsOneWidget);
      expect(find.byKey(const Key('couple_partner_name_field')), findsNothing);
      expect(find.byKey(const Key('couple_connector_badge')), findsNothing);
      expect(find.byKey(const Key('couple_swap_names_btn')), findsNothing);
      expect(find.byKey(const Key('couple_solo_open_space_card')), findsOneWidget);

      // 修改单人称呼并保存
      await tester.enterText(
        find.byKey(const Key('couple_self_name_field')),
        '阿墨',
      );
      await tester.pump();
      expect(find.text('阿墨'), findsWidgets);

      await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
      await tester.pumpAndSettle();
      expect(savedSelf, '阿墨');
      expect(savedPartner, isNull);
      expect(store.soloDisplayName(), '阿墨');
      expect(tester.takeException(), isNull);

      // 验证单人态点击底部双人空间入口可关闭并回调
      showCoupleAnniversarySheet(
        hostCtx,
        libraryStore: store,
        theme: theme,
        initialTab: CoupleHubTab.profile,
        isPaired: false,
        onOpenCoupleSpace: () => openedCoupleSpace = true,
      );
      await tester.pumpAndSettle();
      final spaceCard = find.byKey(const Key('couple_solo_open_space_card'));
      await tester.ensureVisible(spaceCard);
      await tester.tap(spaceCard);
      await tester.pumpAndSettle();
      expect(openedCoupleSpace, isTrue);

      // 2) 双人模式（isPaired: true）
      savedSelf = null;
      savedPartner = null;
      showCoupleAnniversarySheet(
        hostCtx,
        libraryStore: store,
        theme: theme,
        initialTab: CoupleHubTab.profile,
        isPaired: true,
        pairedSelfName: '阿墨',
        pairedPartnerName: '小满',
        onProfileSaved: (selfName, partnerName) {
          savedSelf = selfName;
          savedPartner = partnerName;
        },
      );
      await tester.pumpAndSettle();

      expect(find.text('双人档案'), findsOneWidget);
      expect(find.text('我的档案'), findsNothing);
      expect(find.byKey(const Key('couple_solo_monogram_seal')), findsNothing);
      expect(find.byKey(const Key('couple_solo_open_space_card')), findsNothing);
      expect(find.byKey(const Key('couple_self_name_field')), findsOneWidget);
      expect(find.byKey(const Key('couple_partner_name_field')), findsOneWidget);
      expect(find.byKey(const Key('couple_connector_badge')), findsOneWidget);
      expect(find.byKey(const Key('couple_swap_names_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('couple_swap_names_btn')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
      await tester.pumpAndSettle();
      expect(savedSelf, '小满');
      expect(savedPartner, '阿墨');
      expect(store.coupleLabel, '小满 & 阿墨');
      expect(tester.takeException(), isNull);
    });

    testWidgets('全站核心表单弹层在平板 1280×800 下居中弹窗呈现且零溢出', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(store.dispose);
      addTearDown(mem.dispose);
      await store.load();
      await mem.load();
      final theme = _testTheme();
      late BuildContext hostCtx;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                hostCtx = ctx;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );
      await tester.pump();

      // 验证 centeredDialog 静态别名与 dialog 完全等价，以及既有 auto 契约 100% 兼容
      expect(
        GallerySheetPresentation.centeredDialog,
        GallerySheetPresentation.dialog,
      );
      final tabLandSpec = AppWindowSpec.fromSize(const Size(1280, 800));
      expect(
        resolveGallerySheetPresentation(
          spec: tabLandSpec,
          requested: GallerySheetPresentation.auto,
          maxHeightFactor: 0.88,
        ),
        GallerySheetPresentation.sideDrawer,
      );
      expect(
        resolveGallerySheetPresentation(
          spec: tabLandSpec,
          requested: GallerySheetPresentation.centeredDialog,
          maxHeightFactor: 0.90,
        ),
        GallerySheetPresentation.dialog,
      );

      final ritualsStore = RitualsStore();
      addTearDown(ritualsStore.dispose);
      await ritualsStore.load();

      // 主题画板
      showThemePaletteSheet(hostCtx, libraryStore: store, theme: theme);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      expect(find.byKey(const Key('theme_palette_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('theme_palette_close_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 分类管理
      showCategoryManagerSheet(hostCtx, libraryStore: store, theme: theme);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      expect(find.byKey(const Key('category_manager_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('category_manager_close_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 新建相册
      showCreateOrEditAlbumSheet(hostCtx, libraryStore: store, theme: theme);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 火漆信封导出（补齐右上角关闭按钮）
      final sampleAlbum = AlbumModel(
        albumId: 'al_wax_test',
        title: '海边日落',
        date: '2026.05.20',
        subtitle: '并肩看海',
        coupleLabel: '阿墨 & 小满',
        coverPhotoId: '',
        closingLine: '',
        photos: const <PhotoItem>[],
      );
      showWaxEnvelopeExportSheet(
        hostCtx,
        theme: theme,
        album: sampleAlbum,
        libraryStore: store,
        interactionStore: mem,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      expect(find.byKey(const Key('wax_export_close_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('wax_export_close_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 桌面小组件工坊（平板居中弹窗）
      showWidgetStudioSheet(
        hostCtx,
        theme: theme,
        libraryStore: store,
        ritualsStore: ritualsStore,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      expect(find.byKey(const Key('widget_studio_sheet')), findsOneWidget);
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 时光胶囊编辑器（平板居中弹窗）
      showTimeCapsuleEditorSheet(
        hostCtx,
        theme: theme,
        libraryStore: store,
        ritualsStore: ritualsStore,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('gallery_modal_dialog_surface')), findsOneWidget);
      expect(find.byKey(const Key('time_capsule_editor_sheet')), findsOneWidget);
      Navigator.of(hostCtx).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 章节目录抽屉（平板右侧全高抽屉 + 右上角关闭按钮）
      showAlbumChapterTocSheet(
        hostCtx,
        theme: theme,
        album: sampleAlbum,
        chapters: const <AlbumDayChapter>[
          AlbumDayChapter(
            dayIndex: 1,
            dateKey: '2026-05-20',
            shortDateLabel: '05.20',
            defaultLocation: '大理',
            photos: <PhotoItem>[],
            originalIndices: <int>[],
          ),
        ],
        activeChapterIndex: 0,
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('gallery_modal_side_drawer_surface')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('album_toc_close_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('album_toc_close_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('Group 4: QrScannerPage 在平板与手机无原生插件时优雅降级、手动粘贴与原生事件闭环', () {
    for (final entry in const <({String name, Size size})>[
      (name: '平板横屏 1280x800', size: Size(1280, 800)),
      (name: '手机竖屏 390x844', size: Size(390, 844)),
    ]) {
      testWidgets('无原生插件时 QrScannerPage 在 ${entry.name} 下优雅降级零 overflow 且支持手动粘贴返回', (
        tester,
      ) async {
        tester.view.physicalSize = entry.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final theme = _testTheme();
        String? scannedResult;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('launch_scanner_btn'),
                    onPressed: () async {
                      scannedResult = await openQrScannerPage(
                        ctx,
                        theme: theme,
                      );
                    },
                    child: const Text('打开扫码'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('launch_scanner_btn')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('qr_scanner_page')), findsOneWidget);
        expect(find.byKey(const Key('qr_scanner_viewfinder')), findsOneWidget);
        expect(
          find.byKey(const Key('qr_scanner_fallback_message')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('qr_scanner_gallery_btn')), findsOneWidget);
        expect(find.byKey(const Key('qr_scanner_manual_btn')), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 通过手动粘贴输入完成完整回传闭环
        await tester.tap(find.byKey(const Key('qr_scanner_manual_btn')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('qr_scanner_manual_input')),
          'withyou://pair/manual-code-42',
        );
        await tester.tap(find.byKey(const Key('qr_scanner_manual_confirm_btn')));
        await tester.pumpAndSettle();

        expect(scannedResult, 'withyou://pair/manual-code-42');
        expect(find.byKey(const Key('qr_scanner_page')), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('原生扫码事件 qr_detected 自动识别并安全退出返回载荷', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      MockStreamHandlerEventSink? qrSink;
      bool stopped = false;

      messenger.setMockMethodCallHandler(QrScannerChannel.methodChannel, (
        call,
      ) async {
        switch (call.method) {
          case 'checkPermission':
            return <String, Object?>{'granted': true};
          case 'startScanner':
            return <String, Object?>{
              'ok': true,
              'hasTorch': true,
              'previewWidth': 1080,
              'previewHeight': 1920,
            };
          case 'setTorch':
            return <String, Object?>{
              'enabled': (call.arguments as Map?)?['enabled'] == true,
            };
          case 'stopScanner':
            stopped = true;
            return true;
          default:
            return null;
        }
      });
      messenger.setMockStreamHandler(
        QrScannerChannel.eventChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            qrSink = sink;
          },
          onCancel: (_) {
            qrSink = null;
          },
        ),
      );

      final theme = _testTheme();
      String? scannedResult;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('launch_native_scanner_btn'),
                  onPressed: () async {
                    scannedResult = await openQrScannerPage(
                      ctx,
                      theme: theme,
                    );
                  },
                  child: const Text('扫码'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('launch_native_scanner_btn')));
      for (int i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const Key('qr_scanner_torch_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('qr_scanner_torch_btn')));
      await tester.pump();

      expect(qrSink, isNotNull);
      qrSink!.success(<String, Object?>{
        'event': 'qr_detected',
        'rawValue': 'withyou://pair/native-scan-ok',
      });
      await tester.pumpAndSettle();

      expect(scannedResult, 'withyou://pair/native-scan-ok');
      expect(stopped, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
