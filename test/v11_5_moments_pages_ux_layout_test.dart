import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/collage_template_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/love_milestones_page.dart';
import 'package:couple_photo_prototype/pages/moments_theater_hub_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/time_capsule_editor_sheet.dart';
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
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _envelopeChannel = MethodChannel(
  'couple_photo_prototype/envelope',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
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
  double textScale = 1.0,
  EdgeInsets padding = EdgeInsets.zero,
  bool disableAnimations = false,
  required Widget child,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      padding: padding,
      viewPadding: padding,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          padding: padding,
          viewPadding: padding,
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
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
  late String photoPathC;
  late Map<String, String> memoryFiles;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v11_5_moments_pages_');
    photoPathA = await writeTempTestPhoto(tempDir);
    photoPathB = '${tempDir.path}${Platform.pathSeparator}p_b.png';
    photoPathC = '${tempDir.path}${Platform.pathSeparator}p_c.png';
    await File(photoPathA).copy(photoPathB);
    await File(photoPathA).copy(photoPathC);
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
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_mediaChannel, (_) async => <String, Object?>{'ok': true});
    messenger.setMockMethodCallHandler(_envelopeChannel, (_) async => <String, Object?>{'ok': true});
    messenger.setMockMethodCallHandler(_syncChannel, (_) async {
      throw MissingPluginException('test pure-memory sync fallback');
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _mediaChannel,
      _ritualsWidgetChannel,
      _envelopeChannel,
      _syncChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem, RitualsStore rit})>
  createStores({int extraPhotosCount = 0}) async {
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    final rit = RitualsStore();
    await lib.load();
    await mem.load();
    await rit.load();

    lib.updateCoupleProfile(
      coupleLabel: '小满 & 阿泽',
      anniversaryDate: '2024.05.20',
      signature: '把光影认真装订',
    );
    lib.addAnniversary(title: '在一起', date: '2024.05.20', isPrimary: true);

    final photos = <PhotoItem>[
      PhotoItem(
        id: 'p_001',
        assetPath: photoPathA,
        timeLabel: '10:00',
        dateLabel: '2024.05.20',
        caption: '初夏海边日落',
        aspectHint: 'landscape',
        location: '青岛',
        resolvedCity: '青岛',
        resolvedProvince: '山东省',
        initialHearts: 3,
        faceCount: 2,
        takenAtMs: DateTime(2024, 5, 20, 10, 0).millisecondsSinceEpoch,
      ),
      PhotoItem(
        id: 'p_002',
        assetPath: photoPathB,
        timeLabel: '15:30',
        dateLabel: '2025.02.14',
        caption: '苍山洱海散步',
        aspectHint: 'portrait',
        location: '大理',
        resolvedCity: '大理',
        resolvedProvince: '云南省',
        initialHearts: 2,
        takenAtMs: DateTime(2025, 2, 14, 15, 30).millisecondsSinceEpoch,
      ),
      PhotoItem(
        id: 'p_003',
        assetPath: photoPathC,
        timeLabel: '19:10',
        dateLabel: '2025.05.20',
        caption: '西湖夜风与灯光',
        aspectHint: 'portrait',
        location: '杭州',
        resolvedCity: '杭州',
        resolvedProvince: '浙江省',
        initialHearts: 4,
        takenAtMs: DateTime(2025, 5, 20, 19, 10).millisecondsSinceEpoch,
      ),
    ];

    lib.createAlbum(
      title: '山海同游卷',
      subtitle: '一起走过的城市',
      date: '2025.05.20',
      category: '旅行',
      initialPhotos: photos,
    );

    if (extraPhotosCount > 0) {
      final extraPhotos = <PhotoItem>[];
      for (var i = 0; i < extraPhotosCount; i++) {
        final path = '${tempDir.path}${Platform.pathSeparator}extra_$i.png';
        if (!File(path).existsSync()) {
          File(photoPathA).copySync(path);
        }
        extraPhotos.add(
          PhotoItem(
            id: 'p_extra_${i.toString().padLeft(2, '0')}',
            assetPath: path,
            timeLabel: '12:${(i % 60).toString().padLeft(2, '0')}',
            dateLabel: '2025.06.${((i % 28) + 1).toString().padLeft(2, '0')}',
            caption: '旅途瞬间 #$i',
            aspectHint: 'portrait',
            location: '厦门',
            resolvedCity: '厦门',
            resolvedProvince: '福建省',
          ),
        );
      }
      lib.createAlbum(
        title: '夏日补录卷',
        subtitle: '更多照片',
        date: '2025.06.20',
        category: '日常',
        initialPhotos: extraPhotos,
      );
    }

    lib.clearRecentlyAddedMarkers();
    return (lib: lib, mem: mem, rit: rit);
  }

  group('1. 恋爱里程碑（AppResponsiveStage 对齐 / 导出弹层去套娃 / 矮横屏压缩）', () {
    testWidgets('tabletPortrait 800×1280 刊头/邮票条/时间线左缘严格对齐，矮横屏导出弹层零溢出', (
      tester,
    ) async {
      await _runZeroError(tester, 'LoveMilestonesAlignmentAndExport', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        // 平板竖屏 800×1280：验证刊头返回钮与时间线年份标题左缘 100% 对齐
        const tabletPortrait = Size(800, 1280);
        tester.view.physicalSize = tabletPortrait;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapViewport(
            size: tabletPortrait,
            child: LoveMilestonesPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        final backRect = tester.getRect(find.byKey(const Key('milestones_back_btn')));
        final year2025Rect = tester.getRect(find.text('2025').first);
        // 刊头与时间线均受 AppResponsiveStage(760, hPad=24) 约束，左缘应高度对齐
        expect(
          (backRect.left - year2025Rect.left).abs(),
          lessThanOrEqualTo(2.0),
          reason: '刊头与时间线列表左缘不应出现 20~24dp 阶梯错位',
        );

        // 切至矮横屏 844×390 @1.5x 打开导出长卡弹层：零溢出且按钮完整可见
        const phoneLandscape = Size(844, 390);
        tester.view.physicalSize = phoneLandscape;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneLandscape,
            textScale: 1.5,
            child: LoveMilestonesPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        await tester.tap(find.byKey(const Key('milestones_export_poster_btn')));
        await _pumpFrames(tester, 360);
        final book = find.byKey(const Key('anniversary_book_option'));
        await tester.ensureVisible(book);
        await tester.tap(book);
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('book_save')), findsOneWidget);
        await tester.tap(find.byTooltip('关闭纪念书'));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('milestones_export_sheet')), findsOneWidget);
        expect(find.byKey(const Key('milestones_poster_save_btn')), findsOneWidget);
        expect(find.byKey(const Key('milestones_poster_share_btn')), findsOneWidget);
      });
    });
  });

  group('2. 时光胶囊与编辑器（零门槛轻点封存 / 解除 24 张照片上限 / 双人自动投递 / 排版清零）', () {
    testWidgets('首屏精简 + 解除 24 张照片上限 + 轻点直接封存自动播 0.8s 压蜡动效 + 配对态隐藏技术后缀', (
      tester,
    ) async {
      const phoneSize = Size(390, 844);
      tester.view.physicalSize = phoneSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await _runZeroError(tester, 'TimeCapsuleEditorZeroFrictionUx', () async {
        final stores = await createStores(extraPhotosCount: 28);
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        // A. 配对双人态编辑器：首屏极简、无 .withyou-capsule、解除 24 张上限、轻点即封存
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    key: const Key('open_paired_editor_btn'),
                    onPressed: () {
                      showTimeCapsuleEditorSheet(
                        ctx,
                        theme: theme,
                        libraryStore: stores.lib,
                        ritualsStore: stores.rit,
                        isPaired: true,
                        partnerName: '阿泽',
                      );
                    },
                    child: const Text('打开编辑器'),
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 180);

        await tester.tap(find.byKey(const Key('open_paired_editor_btn')));
        await _pumpFrames(tester, 360);

        expect(find.byKey(const Key('time_capsule_editor_sheet')), findsOneWidget);
        expect(find.byKey(const Key('capsule_editor_body_input')), findsOneWidget);
        // 首屏标题/留声/火漆样式默认收拢，绝不暴露 .withyou-capsule
        expect(find.byKey(const Key('capsule_editor_title_input')), findsNothing);
        expect(find.byKey(const Key('capsule_editor_voice_bar')), findsNothing);
        expect(find.textContaining('.withyou-capsule'), findsNothing);
        expect(find.byKey(const Key('capsule_tool_share_btn')), findsNothing);

        // 展开「照片」轻图标并打开全量公开相册选图器：应能看到 31 张公开照（远超旧 24 张上限）
        await tester.tap(find.byKey(const Key('capsule_tool_photo_btn')));
        await _pumpFrames(tester, 220);
        expect(find.textContaining('共 31 张可选'), findsOneWidget);

        await tester.tap(find.byKey(const Key('capsule_open_full_photo_picker_btn')));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('capsule_full_photo_picker_sheet')), findsOneWidget);

        // 切到「夏日补录卷」选中第 28 张 extra 照片（总序号 > 24）
        await tester.tap(find.text('夏日补录卷'));
        await _pumpFrames(tester, 200);
        final deepPhotoFinder = find.byKey(
          const ValueKey<String>('capsule_full_picker_photo_p_extra_27'),
        );
        await tester.scrollUntilVisible(
          deepPhotoFinder,
          220,
          scrollable: find.descendant(
            of: find.byKey(const Key('capsule_full_photo_picker_sheet')),
            matching: find.byType(Scrollable),
          ).last,
        );
        await tester.tap(deepPhotoFinder);
        await _pumpFrames(tester, 120);
        await tester.tap(find.byKey(const Key('capsule_full_picker_confirm_btn')));
        await _pumpFrames(tester, 320);

        // 只写正文（不写标题），轻点一下封存按钮（非死按！）-> 自动播 0.8s 压蜡动效并落盘
        await tester.enterText(
          find.byKey(const Key('capsule_editor_body_input')),
          '明年夏天还要一起去海边吹晚风',
        );
        await _pumpFrames(tester, 120);

        final countBefore = stores.rit.timeCapsules.length;
        await tester.tap(find.byKey(const Key('capsule_editor_hold_seal_btn')));
        await _pumpFrames(tester, 300);
        // 自动压蜡期间可见实体铜印舞台
        expect(find.byKey(const Key('capsule_brass_press_stage')), findsOneWidget);
        // 等待 0.8s 压蜡 + 260ms 金环定格 -> 弹出 V11.7 默认前置确认卡 -> 确认封蜡寄出后落盘
        await _pumpFrames(tester, 1100);
        expect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('wax_delivery_glow_confirm_btn')),
        );
        await _pumpFrames(tester, 1100);
        expect(stores.rit.timeCapsules.length, countBefore + 1);
        final created = stores.rit.timeCapsules.first;
        expect(created.title, isNotEmpty);
        expect(created.attachedPhotoPaths.length, 1);
      });
    });

    testWidgets('TimeCapsulesPage 三层版心对齐 + 远端/本地分块渲染 + 删除钮热区 >= 44dp + 矮屏紧急启封可滚', (
      tester,
    ) async {
      await _runZeroError(tester, 'TimeCapsulesLayoutAndDialogs', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        int syncClock = DateTime.now().millisecondsSinceEpoch;
        int nextNow() {
          syncClock += 1000;
          return syncClock;
        }

        final hub = MockSyncRelayHub(nowMsProvider: nextNow);
        final coupleStore = CoupleSpaceStore(
          initialMemberId: 'mem_me_cap',
          initialDeviceId: 'dev_me_cap',
          initialDisplayName: '小满',
          initialDeviceName: '小满的平板',
          initialFormFactor: DeviceFormFactor.tablet,
          nowMsProvider: nextNow,
        );
        final partnerStore = CoupleSpaceStore(
          initialMemberId: 'mem_ta_cap',
          initialDeviceId: 'dev_ta_cap',
          initialDisplayName: '阿泽',
          initialDeviceName: '阿泽的手机',
          initialFormFactor: DeviceFormFactor.phone,
          nowMsProvider: nextNow,
        );
        addTearDown(coupleStore.dispose);
        addTearDown(partnerStore.dispose);
        final invite = await coupleStore.createWaxPairingInvite(
          spaceName: '双人小屋',
        );
        await partnerStore.acceptWaxPairingInvite(invite, myDisplayName: '阿泽');
        coupleStore.completePairingWithPartner(
          partnerMemberId: partnerStore.myMemberId,
          partnerDisplayName: '阿泽',
          partnerDeviceId: partnerStore.myDeviceId,
          partnerPublicKeyB64: partnerStore.myPublicKeyB64,
          partnerDeviceName: '阿泽的手机',
          partnerFormFactor: DeviceFormFactor.phone,
        );
        await coupleStore.connectTransport(
          hub.attachDevice(deviceId: coupleStore.myDeviceId),
        );
        await partnerStore.connectTransport(
          hub.attachDevice(deviceId: partnerStore.myDeviceId),
        );
        await partnerStore.deliverRemoteTimeCapsule(
          capsuleId: 'remote_cap_1',
          title: '来自远方的火漆信',
          unlockAtMs: DateTime.now()
              .add(const Duration(days: 30))
              .millisecondsSinceEpoch,
          sealedCiphertextB64: base64Encode(utf8.encode('remote-capsule-body')),
        );
        await partnerStore.syncNow();
        await coupleStore.syncNow();

        final localCap = await stores.rit.addTimeCapsule(
          title: '本地封存时光信',
          body: '致明年的我们。',
          unlockAt: DateTime.now().add(const Duration(days: 60)),
          createdAt: DateTime.now(),
        );

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        // 1) 平板竖屏 800×1280：顶栏/分段条/正文三层对齐 + 远端与本地分块渲染 + 删除热区 >= 44dp
        const tabletPortrait = Size(800, 1280);
        tester.view.physicalSize = tabletPortrait;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapViewport(
            size: tabletPortrait,
            child: TimeCapsulesPage(
              theme: theme,
              libraryStore: stores.lib,
              ritualsStore: stores.rit,
              coupleSpaceStore: coupleStore,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        final backLeft = tester.getRect(find.byKey(const Key('capsules_back_btn'))).left;
        final tabLeft = tester.getRect(find.byKey(const Key('capsules_tab_sealed'))).left;
        final localCardLeft = tester
            .getRect(find.byKey(ValueKey<String>('capsule_sealed_card_${localCap.id}')))
            .left;
        expect((backLeft - localCardLeft).abs(), lessThanOrEqualTo(2.0));
        expect((tabLeft - localCardLeft).abs(), lessThanOrEqualTo(6.0));
        // 分块渲染双区块标题可见
        expect(find.text('双人同步 · 待启封火漆信'), findsOneWidget);
        expect(find.text('我的封存信笺'), findsOneWidget);

        final delSize = tester.getSize(
          find.byKey(ValueKey<String>('capsule_delete_${localCap.id}')),
        );
        expect(delSize.width, greaterThanOrEqualTo(44.0));
        expect(delSize.height, greaterThanOrEqualTo(44.0));

        // 2) 手机矮横屏 844×390 @1.3x 点击紧急提前启封弹窗可滚零溢出
        const phoneLandscape = Size(844, 390);
        tester.view.physicalSize = phoneLandscape;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneLandscape,
            textScale: 1.3,
            child: TimeCapsulesPage(
              theme: theme,
              libraryStore: stores.lib,
              ritualsStore: stores.rit,
              coupleSpaceStore: coupleStore,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        final earlyBtn = find.byKey(ValueKey<String>('capsule_early_open_${localCap.id}'));
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -280));
        await _pumpFrames(tester, 200);
        await tester.ensureVisible(earlyBtn);
        await _pumpFrames(tester, 120);
        await tester.tap(earlyBtn);
        await _pumpFrames(tester, 300);
        expect(
          find.byKey(const Key('capsule_early_open_confirm_dialog')),
          findsOneWidget,
        );
      });
    });
  });

  group('3. 恋爱百事志（取消每日限 1 件硬锁 / 版心对齐 / 320dp 顶栏 / 抽屉去套娃）', () {
    testWidgets('同一天连续补录多件小事不再锁死 + 保留一图限绑 1 件校验 + 平板版心与 320dp 零溢出', (
      tester,
    ) async {
      await _runZeroError(tester, 'LoveBucketListUxAndLayout', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);
        await stores.rit.toggleHideBucketItem('bucket_005');

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        final entries = stores.lib.allPhotoEntries();

        // A. 用快捷点亮面板在同一天连续点亮 2 件（不同照片），均成功不拦截；同照重复绑第 2 件则拦截
        const tabletLandscape = Size(1280, 800);
        tester.view.physicalSize = tabletLandscape;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapViewport(
            size: tabletLandscape,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => Column(
                  children: <Widget>[
                    TextButton(
                      key: const Key('quick_light_photo1'),
                      onPressed: () => showBucketQuickLightSheet(
                        ctx,
                        theme: theme,
                        libraryStore: stores.lib,
                        ritualsStore: stores.rit,
                        entry: entries[0],
                      ),
                      child: const Text('图1'),
                    ),
                    TextButton(
                      key: const Key('quick_light_photo2'),
                      onPressed: () => showBucketQuickLightSheet(
                        ctx,
                        theme: theme,
                        libraryStore: stores.lib,
                        ritualsStore: stores.rit,
                        entry: entries[1],
                      ),
                      child: const Text('图2'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 180);

        // 第 1 件点亮
        await tester.tap(find.byKey(const Key('quick_light_photo1')));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('bucket_quick_light_sheet')), findsOneWidget);
        // 平板抽屉撑满高度（远高于旧 0.84H 限死的截断）
        final sheetH = tester.getSize(find.byKey(const Key('bucket_quick_light_sheet'))).height;
        expect(sheetH, greaterThan(680.0));
        await tester.tap(find.byKey(const ValueKey<String>('bucket_quick_item_bucket_001')));
        await _pumpFrames(tester, 320);
        expect(stores.rit.bucketList.isCompleted('bucket_001'), isTrue);

        // 同一天第 2 件点亮（使用图 2）-> 顺畅成功！
        await tester.tap(find.byKey(const Key('quick_light_photo2')));
        await _pumpFrames(tester, 360);
        await tester.tap(find.byKey(const ValueKey<String>('bucket_quick_item_bucket_002')));
        await _pumpFrames(tester, 320);
        expect(stores.rit.bucketList.isCompleted('bucket_002'), isTrue);

        // 同一张图 1 尝试再绑定 bucket_003 -> 仍保留「一图限绑 1 件」数据一致性保护
        await tester.tap(find.byKey(const Key('quick_light_photo1')));
        await _pumpFrames(tester, 360);
        await tester.tap(find.byKey(const ValueKey<String>('bucket_quick_item_bucket_003')));
        await _pumpFrames(tester, 240);
        expect(stores.rit.bucketList.isCompleted('bucket_003'), isFalse);
        Navigator.of(
          tester.element(find.byKey(const Key('bucket_quick_light_sheet'))),
        ).pop();
        await _pumpFrames(tester, 300);

        // B. 主页点击第 3 件未点亮小事：直接进选图面板，绝不弹 bucket_daily_limit_dialog
        const tabletPortrait = Size(800, 1280);
        tester.view.physicalSize = tabletPortrait;
        await tester.pumpWidget(
          _wrapViewport(
            size: tabletPortrait,
            child: LoveBucketListPage(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        // 平板竖屏顶栏、卷别条与进度卡左右边界严格一致
        final backLeft = tester.getRect(find.byKey(const Key('bucket_back_btn'))).left;
        final segRect = tester.getRect(find.byKey(const Key('bucket_volume_segment_bar')));
        final progRect = tester.getRect(find.byKey(const Key('bucket_progress_card')));
        expect((backLeft - progRect.left).abs(), lessThanOrEqualTo(2.0));
        expect((segRect.width - progRect.width).abs(), lessThanOrEqualTo(2.0));

        // 已隐藏热区 >= 36dp
        final hiddenSize = tester.getSize(find.byKey(const Key('bucket_toggle_hidden_btn')));
        expect(hiddenSize.height, greaterThanOrEqualTo(36.0));

        await tester.tap(find.byKey(const ValueKey<String>('bucket_card_bucket_003')));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('bucket_daily_limit_dialog')), findsNothing);
        expect(find.byKey(const Key('bucket_photo_picker_sheet')), findsOneWidget);
        Navigator.of(
          tester.element(find.byKey(const Key('bucket_photo_picker_sheet'))),
        ).pop();
        await _pumpFrames(tester, 300);

        // C. 320×568 @1.5x 极窄屏大字号零溢出：右侧自定义切为纯 + 图标
        const narrowPhone = Size(320, 568);
        tester.view.physicalSize = narrowPhone;
        await tester.pumpWidget(
          _wrapViewport(
            size: narrowPhone,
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
        expect(find.byKey(const Key('bucket_add_custom_btn')), findsOneWidget);
        expect(find.text('自定义'), findsNothing);
      });
    });
  });

  group('4. 高定拼图（3 张拍立得第 3 张零错位 / 320dp 羽化底栏限高 / 选图弹层与矮横屏色块）', () {
    testWidgets('3 张拍立得第 3 张与第 1 张宽度/左缘完全对齐 + 320×568 羽化不压死画布 + 选图 @2.0x 零裁切', (
      tester,
    ) async {
      await _runZeroError(tester, 'EditorialCollageFixes', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        final threeEntries = stores.lib.allPhotoEntries().take(3).toList();

        // 1) 3 张拍立得对齐验证
        const phoneSize = Size(390, 844);
        tester.view.physicalSize = phoneSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: stores.lib,
              initialEntries: threeEntries,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        final polaroidTab = find.byKey(
          ValueKey<String>('collage_tpl_${CollageTemplateKind.polaroidDesk.id}'),
        );
        await tester.ensureVisible(polaroidTab);
        await tester.tap(polaroidTab);
        await _pumpFrames(tester, 240);

        final polaroidStage = find.byKey(const Key('collage_canvas_polaroid'));
        expect(polaroidStage, findsOneWidget);
        final slot0Size = tester.getSize(
          find.byKey(const ValueKey<String>('collage_slot_0')),
        );
        final slot2Size = tester.getSize(
          find.byKey(const ValueKey<String>('collage_slot_2')),
        );
        final thirdCentered = find.byKey(
          const Key('collage_polaroid_third_centered'),
        );
        expect(thirdCentered, findsOneWidget);
        expect(
          (slot0Size.width - slot2Size.width).abs(),
          lessThanOrEqualTo(0.5),
          reason: '3 张拍立得第 3 张宽度应与第 1 张严格一致',
        );
        expect(
          (tester.getRect(thirdCentered).center.dx -
                  tester.getRect(polaroidStage).center.dx)
              .abs(),
          lessThanOrEqualTo(1.5),
          reason: '3 张拍立得第 3 张应严格水平居中',
        );

        // 2) 320×568 @1.5x 旧照羽化模式零溢出且画布保持可见高度
        const narrowPhone = Size(320, 568);
        tester.view.physicalSize = narrowPhone;
        await tester.pumpWidget(
          _wrapViewport(
            size: narrowPhone,
            textScale: 1.5,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: stores.lib,
              initialEntries: threeEntries.take(2).toList(),
            ),
          ),
        );
        await _pumpFrames(tester, 320);

        final remoteTab = find.byKey(
          ValueKey<String>(
            'collage_tpl_${CollageTemplateKind.remoteOldPhotoComposite.id}',
          ),
        );
        await tester.ensureVisible(remoteTab);
        await tester.tap(remoteTab);
        await _pumpFrames(tester, 240);
        final stageH = tester.getSize(find.byKey(const Key('collage_canvas_stage'))).height;
        expect(stageH, greaterThan(180.0));

        // 3) 844×390 矮横屏：全部 6 个主题底色色块均可见不截隐
        const phoneLandscape = Size(844, 390);
        tester.view.physicalSize = phoneLandscape;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneLandscape,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: stores.lib,
              initialEntries: threeEntries.take(2).toList(),
            ),
          ),
        );
        await _pumpFrames(tester, 320);
        for (final id in GalleryThemeId.values) {
          expect(
            find.byKey(ValueKey<String>('collage_theme_${id.storageValue}')),
            findsOneWidget,
          );
        }

        // 4) 选图弹层 @2.0x 大字号零溢出
        tester.view.physicalSize = phoneSize;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            textScale: 2.0,
            child: EditorialCollageStudioPage(
              theme: theme,
              libraryStore: stores.lib,
              initialEntries: threeEntries.take(2).toList(),
            ),
          ),
        );
        await _pumpFrames(tester, 260);
        await tester.tap(find.byKey(const Key('collage_pick_photos_btn')));
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('collage_public_photo_picker')), findsOneWidget);
      });
    });
  });

  group('5. 拾光放映室与足迹年报（2.0x 大字号零裁切 / SafeArea 网格 / 年度画报限宽 / 矮横屏地图）', () {
    testWidgets('MomentsTheaterHubPage @2.0x 零溢出 + 手机横屏带 SafeArea 零错位', (
      tester,
    ) async {
      await _runZeroError(tester, 'MomentsTheaterHubFixes', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        // @2.0x 大字号手机竖屏
        const phoneSize = Size(390, 844);
        tester.view.physicalSize = phoneSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            textScale: 2.0,
            child: MomentsTheaterHubPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('theater_hub_play_date_btn')), findsOneWidget);
        // 返回钮左距严格对齐 hPad=20
        expect(
          tester.getRect(find.byKey(const Key('theater_hub_back_btn'))).left,
          closeTo(20.0, 1.0),
        );

        // 带左右 SafeArea 的手机横屏 844×390
        const phoneLandscape = Size(844, 390);
        tester.view.physicalSize = phoneLandscape;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneLandscape,
            padding: const EdgeInsets.symmetric(horizontal: 44),
            child: MomentsTheaterHubPage(
              libraryStore: stores.lib,
              interactionStore: stores.mem,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('theater_hub_tablet_album_grid')), findsOneWidget);
      });
    });

    testWidgets('FootprintAndAnnualPage 顶栏对齐 + 平板年度画报 <= 480dp + 矮横屏地图释放高度 + @2.0x 零溢出', (
      tester,
    ) async {
      await _runZeroError(tester, 'FootprintAndAnnualFixes', () async {
        final stores = await createStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        addTearDown(stores.rit.dispose);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        // 1) 平板竖屏 800×1280：顶栏与正文左缘对齐 + 年度画报限宽 <= 480dp
        const tabletPortrait = Size(800, 1280);
        tester.view.physicalSize = tabletPortrait;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _wrapViewport(
            size: tabletPortrait,
            child: FootprintAndAnnualPage(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        final backLeft = tester.getRect(find.byKey(const Key('footprint_back_btn'))).left;
        final mapLeft = tester.getRect(find.byKey(const Key('footprint_china_map_card'))).left;
        expect((backLeft - mapLeft).abs(), lessThanOrEqualTo(2.0));

        await tester.scrollUntilVisible(
          find.byKey(const Key('annual_poster_stage')),
          300,
          scrollable: find.byType(Scrollable).first,
        );
        await _pumpFrames(tester, 200);
        final posterW = tester.getSize(find.byKey(const Key('annual_poster_stage'))).width;
        expect(posterW, lessThanOrEqualTo(480.5));

        // 2) 手机矮横屏 844×390：统计横幅移至右栏，左栏地图全高展开且左右顶线齐平
        const phoneLandscape = Size(844, 390);
        tester.view.physicalSize = phoneLandscape;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneLandscape,
            child: FootprintAndAnnualPage(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        final leftTop = tester.getTopLeft(find.byKey(const Key('split_left_pane_top'))).dy;
        final rightTop = tester.getTopLeft(find.byKey(const Key('split_right_pane_top'))).dy;
        expect((leftTop - rightTop).abs(), lessThanOrEqualTo(1.5));
        final mapH = tester.getSize(find.byKey(const Key('footprint_china_map_card'))).height;
        expect(mapH, greaterThan(260.0));

        // 3) 390×844 @2.0x 极端大字号下足迹图卡底栏零裁切
        const phoneSize = Size(390, 844);
        tester.view.physicalSize = phoneSize;
        await tester.pumpWidget(
          _wrapViewport(
            size: phoneSize,
            textScale: 2.0,
            child: FootprintAndAnnualPage(
              theme: theme,
              libraryStore: stores.lib,
              interactionStore: stores.mem,
              ritualsStore: stores.rit,
            ),
          ),
        );
        await _pumpFrames(tester, 360);
        expect(find.byKey(const Key('footprint_and_annual_page')), findsOneWidget);
      });
    });
  });
}
