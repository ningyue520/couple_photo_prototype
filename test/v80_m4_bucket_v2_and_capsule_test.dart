import 'dart:io';

import 'package:couple_photo_prototype/config/test_lab_flags.dart';
import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/bucket_list_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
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
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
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
  bool disableAnimations = false,
  required Widget child,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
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
  late Map<String, String> memoryFiles;
  late List<MethodCall> mediaCalls;
  late List<MethodCall> envelopeCalls;
  Map<Object?, Object?>? lastRemindersPayload;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v80_m4_ritual_ui_');
    photoPathA = await writeTempTestPhoto(tempDir);
    photoPathB = '${tempDir.path}${Platform.pathSeparator}photo_b.png';
    await File(photoPathA).copy(photoPathB);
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
    mediaCalls = <MethodCall>[];
    envelopeCalls = <MethodCall>[];
    lastRemindersPayload = null;
    OfflineVisionService.instance.setEnabled(true);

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
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);

    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
      if (call.method == 'scheduleReminders') {
        lastRemindersPayload = call.arguments as Map<Object?, Object?>?;
        return true;
      }
      if (call.method == 'syncWidgetSnapshot') return true;
      return null;
    });

    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      mediaCalls.add(call);
      if (call.method == 'saveFileToGallery' || call.method == 'shareFile') {
        return <String, Object?>{'ok': true, 'label': '系统相册'};
      }
      return null;
    });

    messenger.setMockMethodCallHandler(_envelopeChannel, (call) async {
      envelopeCalls.add(call);
      if (call.method == 'exportTimeCapsule') {
        return <String, Object?>{
          'status': 'ok',
          'photoCount': 1,
          'estimatedBytes': 2048,
          'encrypted': false,
          'filePath': '${tempDir.path}/gift.withyou-capsule',
        };
      }
      return null;
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _soundChannel,
      _mediaChannel,
      _ritualsWidgetChannel,
      _envelopeChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  Future<({AlbumLibraryStore lib, MemoryInteractionStore mem, RitualsStore rit})>
  createStores() async {
    final lib = AlbumLibraryStore();
    final mem = MemoryInteractionStore();
    final rit = RitualsStore();
    await lib.load();
    await mem.load();
    await rit.load();

    lib.updateCoupleProfile(
      coupleLabel: '阿满 & 小舟',
      anniversaryDate: '2024.05.20',
      signature: '慢慢点亮我们的百事志',
    );
    lib.addAnniversary(
      title: '相爱纪念日',
      date: '2024.05.20',
      repeatYearly: true,
      isPrimary: true,
    );
    lib.createAlbum(
      title: '山海相逢集',
      subtitle: '橘子色晚霞',
      date: '2026.05.20',
      category: '旅行',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'p_photo_1',
          assetPath: photoPathA,
          timeLabel: '18:20',
          dateLabel: '2026.05.20',
          caption: '海边日落合照',
          aspectHint: 'landscape',
          location: '南澳岛',
          autoTags: const <String>['scenery', 'couple'],
          faceCount: 2,
          aiModelVersion: 1,
        ),
        PhotoItem(
          id: 'p_photo_2',
          assetPath: photoPathB,
          timeLabel: '14:15',
          dateLabel: '2026.05.21',
          caption: '春日樱花树下',
          aspectHint: 'portrait',
          location: '植物园',
          autoTags: const <String>['flower', 'couple'],
          faceCount: 2,
          aiModelVersion: 1,
        ),
      ],
    );
    return (lib: lib, mem: mem, rit: rit);
  }

  group('《恋爱百事志》2.0 目录与 RitualsStore 防刷/解锁规则', () {
    test('三卷目录完整（第一卷 100 条 + 第二卷 5 进阶篇章 × 20 条 = 100 条），编号与推荐标签齐备', () {
      expect(LoveBucketCatalog.volume1.length, 100);
      expect(LoveBucketCatalog.volume2.length, 100);
      expect(LoveBucketCatalog.all.length, 200);

      final ids = LoveBucketCatalog.all.map((e) => e.id).toSet();
      expect(ids.length, 200);
      expect(LoveBucketCatalog.volume1.first.codeLabel, 'NO.001');
      expect(LoveBucketCatalog.volume1.last.codeLabel, 'NO.100');
      expect(LoveBucketCatalog.volume2.first.codeLabel, 'NO.101');
      expect(LoveBucketCatalog.volume2.last.codeLabel, 'NO.200');

      for (final ch in BucketChapter.volume2Chapters) {
        final items = LoveBucketCatalog.volume2
            .where((e) => e.chapter == ch)
            .toList(growable: false);
        expect(items.length, 20, reason: '${ch.label} 必须恰好 20 条');
        for (final item in items) {
          expect(item.suggestedVisionTags, isNotEmpty);
          expect(item.suggestedKeywords, isNotEmpty);
        }
      }
    });

    test('每日最多点亮 1 件、撤销当日点亮释放名额、一图限绑 1 件、满 100/100 才可解锁第二卷', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final day1 = DateTime(2026, 6, 10, 20, 15);
      final day2 = DateTime(2026, 6, 11, 9, 0);

      expect(stores.rit.todayCompletedItemId(day1), isNull);
      expect(stores.rit.canCompleteToday('bucket_001', day1), isTrue);
      expect(
        stores.rit.remainingDurationUntilTomorrow(day1),
        const Duration(hours: 3, minutes: 45),
      );

      // 当日点亮 bucket_001 并绑定 p_photo_1
      await stores.rit.completeBucketItem(
        itemId: 'bucket_001',
        photoId: 'p_photo_1',
        albumId: stores.lib.albums.first.albumId,
        photoPathSnapshot: photoPathA,
        note: '南澳日落',
        locationLabel: '南澳岛',
        isLiveOnSite: true,
        now: day1,
      );

      expect(stores.rit.todayCompletedItemId(day1), 'bucket_001');
      expect(stores.rit.canCompleteToday('bucket_001', day1), isTrue);
      expect(stores.rit.canCompleteToday('bucket_002', day1), isFalse);
      expect(stores.rit.canCompleteToday('bucket_002', day2), isTrue);

      // 一图限绑 1 件校验
      expect(
        stores.rit.findItemBoundToPhoto('p_photo_1'),
        'bucket_001',
      );
      expect(
        stores.rit.findItemBoundToPhoto('p_photo_1', excludeItemId: 'bucket_001'),
        isNull,
      );
      expect(
        stores.rit.findItemBoundToPhoto('p_photo_1', excludeItemId: 'bucket_002'),
        'bucket_001',
      );

      // 撤销当日点亮 -> 立即释放今日名额
      await stores.rit.uncompleteBucketItem('bucket_001');
      expect(stores.rit.todayCompletedItemId(day1), isNull);
      expect(stores.rit.canCompleteToday('bucket_002', day1), isTrue);

      // 满 100/100 解锁第二卷校验（99/100 严禁解锁，100/100 才可解锁）
      for (var i = 0; i < 99; i++) {
        await stores.rit.completeBucketItem(
          itemId: LoveBucketCatalog.volume1[i].id,
          note: '见证 #$i',
          completedDayKey: '2025-01-${((i % 28) + 1).toString().padLeft(2, '0')}',
        );
      }
      expect(stores.rit.volume1CompletedCount, 99);
      expect(stores.rit.isVolume1Completed, isFalse);
      expect(await stores.rit.unlockVolume2(), isFalse);
      expect(stores.rit.isVolume2Unlocked, isFalse);

      await stores.rit.completeBucketItem(
        itemId: LoveBucketCatalog.volume1[99].id,
        note: '第一百件达成',
        completedDayKey: '2026-06-09',
      );
      expect(stores.rit.volume1CompletedCount, 100);
      expect(stores.rit.isVolume1Completed, isTrue);
      expect(await stores.rit.unlockVolume2(), isTrue);
      expect(stores.rit.isVolume2Unlocked, isTrue);
    });
  });

  group('时光胶囊 CRUD、到期检测、提前启封、月历微标与原生提醒联动', () {
    test('完整生命周期：封存、暗室路径过滤、伴侣导入、到期检测、提前启封留印记、月历联动与 scheduleReminders', () async {
      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final writeDay = DateTime(2026, 5, 20, 21, 0);
      final dueUnlockDay = DateTime(2026, 6, 1);
      final futureUnlockDay = DateTime(2027, 5, 20);

      final cap1 = await stores.rit.addTimeCapsule(
        title: '致六月一日的我们',
        body: '希望今天也是晴天。',
        unlockAt: dueUnlockDay,
        sealStyle: WaxSealStyle.crimsonSea,
        senderLabel: '阿满',
        attachedPhotoPaths: <String>[
          photoPathA,
          '/data/user/0/app/files/private_vault/secret.wyv', // 暗室路径必须被剥离
        ],
        linkedAnniversaryTitle: '相爱纪念日',
        createdAt: writeDay,
        libraryStore: stores.lib,
      );
      expect(cap1.attachedPhotoPaths, <String>[photoPathA]);
      expect(lastRemindersPayload, isNotNull);
      final scheduledCapsules =
          (lastRemindersPayload!['capsules'] as List).cast<Map<Object?, Object?>>();
      expect(scheduledCapsules.any((c) => c['id'] == cap1.id), isTrue);

      final cap2 = await stores.rit.addTimeCapsule(
        title: '致明年的周年信',
        body: '明年一起去看雪吧。',
        unlockAt: futureUnlockDay,
        sealStyle: WaxSealStyle.pineStar,
        createdAt: writeDay,
        libraryStore: stores.lib,
      );

      // 导入伴侣寄来的 .withyou-capsule（强制 isFromPartner = true 且保持 sealed）
      final imported = await stores.rit.importPartnerCapsule(
        TimeCapsuleEntry(
          id: 'partner_cap_01',
          title: '来自 TA 的星月信',
          body: '偷偷给你写的信。',
          senderLabel: '小舟',
          sealStyle: WaxSealStyle.terracottaFrame,
          createdAtMs: writeDay.millisecondsSinceEpoch,
          unlockAtMs: dueUnlockDay.millisecondsSinceEpoch,
          status: TimeCapsuleStatus.opened, // 即便包内异常标记也要重锁
        ),
        libraryStore: stores.lib,
      );
      expect(imported.isFromPartner, isTrue);
      expect(imported.isSealed, isTrue);

      // 到期检测：5 月 31 日均未到期；6 月 1 日 cap1 & imported 到期
      expect(stores.rit.dueSealedCapsules(DateTime(2026, 5, 31)), isEmpty);
      final dueOnJune1 = stores.rit.dueSealedCapsules(DateTime(2026, 6, 1, 8, 0));
      expect(dueOnJune1.map((c) => c.id).toSet(), <String>{cap1.id, imported.id});

      // 月历联动：写信日 2026-05-20 命中 3 封信；启封后启封日命中
      expect(stores.rit.capsulesOnDateKey('2026-05-20').length, 3);
      expect(stores.rit.capsulesOnDateKey('2026.05.20').length, 3);

      // 紧急提前启封 cap2 -> 永久刻录 openedEarly 与 openedAtMs
      final openedEarlyDay = DateTime(2026, 6, 15, 10, 0);
      final openedEarly = await stores.rit.openTimeCapsule(
        cap2.id,
        early: true,
        now: openedEarlyDay,
        libraryStore: stores.lib,
      );
      expect(openedEarly, isNotNull);
      expect(openedEarly!.status, TimeCapsuleStatus.openedEarly);
      expect(openedEarly.isOpenedEarly, isTrue);
      expect(
        stores.rit.capsulesOnDateKey('2026-06-15').any((c) => c.id == cap2.id),
        isTrue,
      );
    });

    test('精确到分钟到期判定、全档位倒计时文案、默认正式版零内测标记与 RitualsStore 调试辅助方法', () async {
      // 正式版默认关闭测试实验室开关
      expect(kWithYouTestLabEnabled, isFalse);

      final stores = await createStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(stores.rit.dispose);

      final base = DateTime(2026, 6, 10, 14, 30, 0);
      final oneMinCap = await stores.rit.addTimeCapsule(
        title: '一分钟惊喜信',
        body: '一分钟后准时开启',
        unlockAt: base.add(const Duration(minutes: 1)),
        createdAt: base,
      );
      // 差 1 秒未到期，到点毫秒级精准到期
      expect(oneMinCap.isDueAt(base.add(const Duration(seconds: 59))), isFalse);
      expect(oneMinCap.isDueAt(base.add(const Duration(seconds: 60))), isTrue);
      expect(
        TimeCapsuleEntry.formatDotDateTime(oneMinCap.unlockAtMs),
        '2026.06.10 14:31',
      );

      // 全档位倒计时文案验证
      expect(
        oneMinCap.countdownLabelAt(base.add(const Duration(seconds: 55))),
        '不到 1 分钟',
      );
      expect(
        oneMinCap.countdownLabelAt(base.add(const Duration(seconds: 20))),
        '40 秒后',
      );
      final fifteenMinCap = oneMinCap.copyWith(
        unlockAtMs: base.add(const Duration(minutes: 15)).millisecondsSinceEpoch,
      );
      expect(fifteenMinCap.countdownLabelAt(base), '还有 15 分钟');
      final twoHoursCap = oneMinCap.copyWith(
        unlockAtMs: base
            .add(const Duration(hours: 2, minutes: 30))
            .millisecondsSinceEpoch,
      );
      expect(twoHoursCap.countdownLabelAt(base), '还有 2 小时 30 分钟');
      final threeDaysCap = oneMinCap.copyWith(
        unlockAtMs: base.add(const Duration(days: 3)).millisecondsSinceEpoch,
      );
      expect(
        threeDaysCap.countdownLabelAt(base),
        '还有 3 天 · 2026.06.13 14:30',
      );
      expect(
        oneMinCap.countdownLabelAt(base.add(const Duration(minutes: 1))),
        '已到期 · 点击破蜡启封',
      );

      // RitualsStore 4 个内测辅助方法验证
      final madeDue = await stores.rit.debugMakeCapsuleDueNow(
        oneMinCap.id,
        now: base,
        libraryStore: stores.lib,
      );
      expect(madeDue, isNotNull);
      expect(madeDue!.isDueAt(base), isTrue);

      await stores.rit.completeBucketItem(
        itemId: 'bucket_001',
        note: '今日测试',
        now: base,
      );
      expect(stores.rit.canCompleteToday('bucket_002', base), isFalse);
      await stores.rit.debugResetTodayBucketLimit(base);
      expect(stores.rit.canCompleteToday('bucket_002', base), isTrue);

      await stores.rit.debugPrefillVolume1To99(stores.lib);
      expect(stores.rit.volume1CompletedCount, 99);
      expect(stores.rit.isVolume1Completed, isFalse);
      expect(stores.rit.bucketList.isCompleted('bucket_100'), isFalse);
      expect(stores.rit.isVolume2Unlocked, isFalse);

      await stores.rit.debugResetBucketTestProgress();
      expect(stores.rit.volume1CompletedCount, 0);
      expect(stores.rit.bucketList.completions, isEmpty);
    });
  });

  group('Widget 端到端交互与 320×568 @1.5x 零溢出门禁', () {
    testWidgets(
      '恋爱百事志 2.0（档位 A 零剧透）：未解锁 2 段顶栏+页尾伏笔、长按 0.8s 盖章、同日倒计时卡与满 100/100 火漆启封首次揭晓第二卷',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _runZeroError(tester, 'BucketListV2Flow', () async {
          final stores = await createStores();
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          addTearDown(stores.rit.dispose);

          final fixedNow = DateTime(2026, 6, 10, 21, 30);
          final theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: GalleryThemeId.warmPaper,
          );

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              child: LoveBucketListPage(
                theme: theme,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                ritualsStore: stores.rit,
                clock: () => fixedNow,
              ),
            ),
          );
          await _pumpFrames(tester, 300);

          // 0) 未解锁第二卷前严格零剧透：顶栏仅 2 段「恋爱百事 / 我们的续篇」，0 处「深海共鸣」与锁头图标
          expect(
            find.byKey(const ValueKey<String>('bucket_volume_tab_1')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey<String>('bucket_volume_tab_2')),
            findsNothing,
          );
          expect(
            find.byKey(const ValueKey<String>('bucket_volume_tab_3')),
            findsOneWidget,
          );
          expect(find.text('恋爱百事'), findsOneWidget);
          expect(find.text('我们的续篇'), findsOneWidget);
          expect(find.textContaining('深海共鸣'), findsNothing);
          expect(find.textContaining('深海与共鸣'), findsNothing);
          expect(find.textContaining('第二卷'), findsNothing);
          expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);

          // 1) 点开 NO.001 -> 选图 p_photo_1 -> 进入点亮见证卡 -> 填见证语 -> 长按 0.8s 盖章点亮
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_card_bucket_001')),
          );
          await _pumpFrames(tester, 300);
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_rec_photo_p_photo_1')),
          );
          await _pumpFrames(tester, 150);
          await tester.tap(
            find.byKey(const Key('bucket_picker_next_witness_btn')),
          );
          await _pumpFrames(tester, 200);
          expect(find.byKey(const Key('bucket_witness_card_step')), findsOneWidget);

          await tester.enterText(
            find.byKey(const Key('bucket_picker_note_input')),
            '南澳岛的晚霞太难忘了',
          );
          await _pumpFrames(tester, 100);

          // 长按 0.8 秒蓄力盖章点亮
          final stampCenter = tester.getCenter(
            find.byKey(const Key('bucket_witness_hold_stamp_btn')),
          );
          final gesture = await tester.startGesture(stampCenter);
          await _pumpFrames(tester, 900);
          await gesture.up();
          await _pumpFrames(tester, 350);

          expect(stores.rit.bucketList.isCompleted('bucket_001'), isTrue);
          expect(stores.rit.todayCompletedItemId(fixedNow), 'bucket_001');

          // 2) V11.5 取消每日限 1 件硬墙：当日再点 NO.002 直接畅通进入选图面板，绝不弹每日限 1 件拦截卡
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_card_bucket_002')),
          );
          await _pumpFrames(tester, 300);
          expect(find.byKey(const Key('bucket_daily_limit_dialog')), findsNothing);
          expect(
            find.byKey(const Key('bucket_photo_picker_sheet')),
            findsOneWidget,
          );
          Navigator.of(
            tester.element(find.byKey(const Key('bucket_photo_picker_sheet'))),
          ).pop();
          await _pumpFrames(tester, 260);

          // 3) 切换「已完成」筛选，快速露出页尾隐秘诗句伏笔（不剧透卷名），轻点弹温润 Toast
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_status_completed')),
          );
          await _pumpFrames(tester, 200);
          final footerFinder = find.byKey(
            const Key('bucket_hidden_chapter_foreshadow'),
          );
          await tester.ensureVisible(footerFinder);
          await _pumpFrames(tester, 150);
          expect(footerFinder, findsOneWidget);
          expect(
            find.text('当第 100 帧光影落定，下一页故事将为你拆封'),
            findsOneWidget,
          );
          await tester.tap(footerFinder);
          await _pumpFrames(tester, 200);
          expect(find.textContaining('深海'), findsNothing);
          expect(find.textContaining('第二卷'), findsNothing);
          GlassToast.dismiss();
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_status_all')),
          );
          await _pumpFrames(tester, 200);

          // 4) 补满第一卷剩余 99 件（历史日期）-> 自动弹出电影级火漆启封全屏仪式弹层
          for (var i = 1; i < 100; i++) {
            await stores.rit.completeBucketItem(
              itemId: LoveBucketCatalog.volume1[i].id,
              note: '往日见证 #$i',
              completedDayKey: '2025-05-01',
            );
          }
          await _pumpFrames(tester, 360);
          expect(
            find.byKey(const Key('bucket_volume2_ceremony_dialog')),
            findsOneWidget,
          );
          // 破蜡前绝不剧透卷名
          expect(find.textContaining('深海与共鸣'), findsNothing);
          expect(find.textContaining('第一卷 · 初见与烟火 · 100/100 圆满'), findsOneWidget);

          // 点击火漆印章破蜡 -> 120Hz 受压裂纹与物理双半劈裂+光环粒子迸散 -> 首次揭晓《第二卷 · 深海与共鸣》
          await tester.tap(
            find.byKey(const Key('bucket_ceremony_seal_tap_target')),
          );
          await _pumpFrames(tester, 1150);
          expect(stores.rit.isVolume2Unlocked, isTrue);
          expect(find.text('第二卷 · 深海与共鸣'), findsOneWidget);
          expect(find.textContaining('NO.101–NO.200'), findsOneWidget);

          // 点「翻开第二卷」-> 顶栏舒展为完整 3 段（无锁头）并直接进入第二卷 NO.101
          await tester.tap(
            find.byKey(const Key('bucket_ceremony_open_vol2_btn')),
          );
          await _pumpFrames(tester, 350);
          expect(
            find.byKey(const ValueKey<String>('bucket_volume_tab_2')),
            findsOneWidget,
          );
          expect(find.text('一·初见烟火'), findsOneWidget);
          expect(find.text('二·深海共鸣'), findsOneWidget);
          expect(find.text('我们的续篇'), findsOneWidget);
          expect(find.byIcon(Icons.lock_outline_rounded), findsNothing);
          expect(
            find.byKey(const ValueKey<String>('bucket_card_bucket_101')),
            findsOneWidget,
          );
        });
      },
    );

    testWidgets(
      '时光胶囊 4 阶开封动效、永久珍藏馆陈列架、一键重播、紧急提前启封与长信图导出 shared_postcards/',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _runZeroError(tester, 'TimeCapsule4StageAndArchive', () async {
          final stores = await createStores();
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          addTearDown(stores.rit.dispose);

          final now = DateTime(2026, 6, 20, 12, 0);
          final dueCap = await stores.rit.addTimeCapsule(
            title: '夏至重逢信',
            body: '跨过一整年，很高兴你还在我身旁。',
            unlockAt: DateTime(2026, 6, 20),
            sealStyle: WaxSealStyle.amberHearts,
            senderLabel: '阿满',
            attachedPhotoPaths: <String>[photoPathA],
            createdAt: DateTime(2025, 6, 20),
          );
          final futureCap = await stores.rit.addTimeCapsule(
            title: '三年之约',
            body: '提前拆开会留印记哦。',
            unlockAt: DateTime(2029, 6, 20),
            sealStyle: WaxSealStyle.pineStar,
            createdAt: DateTime(2026, 6, 1),
          );

          final theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: GalleryThemeId.warmPaper,
          );

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              child: TimeCapsulesPage(
                theme: theme,
                libraryStore: stores.lib,
                ritualsStore: stores.rit,
                clock: () => now,
              ),
            ),
          );
          await _pumpFrames(tester, 300);

          // 1) 点击到期胶囊「立即破蜡启封」-> 先验证「稍后在拾光启封」不挡路
          await tester.tap(
            find.byKey(ValueKey<String>('capsule_open_due_${dueCap.id}')),
          );
          await _pumpFrames(tester, 350);
          expect(find.byKey(const Key('wax_envelope_reveal_dialog')), findsOneWidget);
          expect(find.byKey(const Key('wax_envelope_later_btn')), findsOneWidget);
          await tester.tap(find.byKey(const Key('wax_envelope_later_btn')));
          await _pumpFrames(tester, 300);
          expect(stores.rit.timeCapsuleById(dueCap.id)!.isSealed, isTrue);

          // 2) 再次点击并真正点击火漆印章 -> 走完 2150ms 电影五拍开封动效 -> 无缝定格阅读画布与有机破蜡残印
          await tester.tap(
            find.byKey(ValueKey<String>('capsule_open_due_${dueCap.id}')),
          );
          await _pumpFrames(tester, 350);
          await tester.tap(
            find.byKey(const Key('wax_envelope_seal_tap_target')),
          );
          // 分拍推进完整 2150ms 五拍节奏（破蜡劈裂 -> 3D 掀封口 -> 独立不透明信纸抽出 -> 无缝阅读画布）
          await _pumpFrames(tester, 500);
          await _pumpFrames(tester, 700);
          await _pumpFrames(tester, 700);
          await _pumpFrames(tester, 600);

          expect(find.byKey(const Key('time_capsule_reading_canvas')), findsOneWidget);
          expect(find.byKey(const Key('capsule_broken_wax_remnant')), findsOneWidget);
          expect(
            find.textContaining('封存于 2025.06.20 · 启封于 2026.06.20 · 跨越 365 天'),
            findsOneWidget,
          );
          expect(stores.rit.timeCapsuleById(dueCap.id)!.isOpened, isTrue);

          // 导出纪念长信图 -> 走 shared_postcards/ 零 OOM
          await tester.tap(
            find.byKey(const Key('capsule_export_long_letter_btn')),
          );
          for (var i = 0; i < 12; i++) {
            if (mediaCalls.any((c) => c.method == 'saveFileToGallery')) break;
            await tester.pump(const Duration(milliseconds: 50));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
          }
          await _pumpFrames(tester, 200);
          final saveCalls = mediaCalls.where(
            (c) => c.method == 'saveFileToGallery',
          );
          expect(saveCalls, isNotEmpty);
          final exportedPath =
              (saveCalls.first.arguments as Map<dynamic, dynamic>)['filePath']
                  as String;
          expect(exportedPath.contains('shared_postcards'), isTrue);

          // 关闭阅读画布 -> 自动切到「已启封珍藏」Tab 并按年份陈列 + 一键重播 4 阶开封动效
          await tester.tap(find.byKey(const Key('capsule_reading_close_btn')));
          await _pumpFrames(tester, 350);
          expect(find.byKey(const Key('capsules_archive_shelf_list')), findsOneWidget);
          expect(find.text('2026 年 · 时光信笺陈列架'), findsOneWidget);

          await tester.tap(
            find.byKey(ValueKey<String>('capsule_replay_${dueCap.id}')),
          );
          await _pumpFrames(tester, 350);
          expect(find.byKey(const Key('wax_envelope_seal_tap_target')), findsOneWidget);
          await tester.tap(find.byKey(const Key('wax_envelope_later_btn')));
          await _pumpFrames(tester, 300);

          // 3) 切回待启封 Tab -> 对未到期胶囊执行「紧急提前启封」二次强确认
          await tester.tap(find.byKey(const Key('capsules_tab_sealed')));
          await _pumpFrames(tester, 200);
          await tester.tap(
            find.byKey(ValueKey<String>('capsule_early_open_${futureCap.id}')),
          );
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('capsule_early_open_confirm_dialog')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('capsule_early_open_confirm_btn')),
          );
          await _pumpFrames(tester, 350);
          expect(
            stores.rit.timeCapsuleById(futureCap.id)!.status,
            TimeCapsuleStatus.openedEarly,
          );

          // 关闭提前启封的信封弹窗 -> 珍藏馆显示「提前启封印记」
          await tester.tap(find.byKey(const Key('wax_envelope_later_btn')));
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(ValueKey<String>('capsule_early_mark_${futureCap.id}')),
            findsOneWidget,
          );

          // 4) V11.5 写信面板精雕校验：首屏极简（正文 + 启封时间 3 快捷预设 + 合一日期时间铭牌）+ 按需展开标题/默认落款与 4 款火漆 + 5 列机械滚轮 + 铜印压蜡（拖出取消回退 & 满 0.8s 封存）
          stores.lib.updateCoupleLabel('林晚 · 陈屿');
          await tester.tap(find.byKey(const Key('capsules_compose_btn')));
          await _pumpFrames(tester, 320);
          expect(find.byKey(const Key('time_capsule_editor_sheet')), findsOneWidget);
          // 首屏标题与落款默认收拢，点击轻图标按需展开后仍自动联动双人档案左侧默认落款
          expect(find.byKey(const Key('capsule_editor_sender_input')), findsNothing);
          await tester.tap(find.byKey(const Key('capsule_tool_title_btn')));
          await _pumpFrames(tester, 220);
          final senderField = tester.widget<TextField>(
            find.byKey(const Key('capsule_editor_sender_input')),
          );
          expect(senderField.controller?.text, '林晚');
          expect(find.byKey(const ValueKey<String>('capsule_preset_30d')), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('capsule_preset_6m')), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('capsule_preset_1y')), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('capsule_preset_10s')), findsNothing);
          expect(find.byKey(const ValueKey<String>('capsule_preset_1m')), findsNothing);
          expect(find.byKey(const ValueKey<String>('capsule_preset_10m')), findsNothing);
          expect(find.byKey(const ValueKey<String>('capsule_preset_1h')), findsNothing);
          expect(find.byKey(const Key('capsule_custom_datetime_pill')), findsOneWidget);
          // 点击火漆样式轻图标按需展开，校验 4 款精雕火漆样式齐全
          await tester.tap(find.byKey(const Key('capsule_tool_seal_btn')));
          await _pumpFrames(tester, 220);
          expect(find.text('温润琥珀 · 双心'), findsOneWidget);
          expect(find.text('勃艮第红 · 山海'), findsOneWidget);
          expect(find.text('松石青绿 · 星月'), findsOneWidget);
          expect(find.text('暖陶红泥 · 同框'), findsOneWidget);
          expect(find.byKey(const Key('capsule_seal_btn_mini_medallion')), findsOneWidget);

          // 打开一体化 5 列精密机械滚轮选时并确认
          final customDatetimePill = find.byKey(
            const Key('capsule_custom_datetime_pill'),
          );
          await tester.ensureVisible(customDatetimePill);
          await _pumpFrames(tester, 120);
          await tester.tap(customDatetimePill);
          await _pumpFrames(tester, 300);
          expect(find.byKey(const Key('capsule_wheel_datetime_sheet')), findsOneWidget);
          expect(find.byKey(const Key('capsule_wheel_year')), findsOneWidget);
          expect(find.byKey(const Key('capsule_wheel_minute')), findsOneWidget);
          await tester.drag(
            find.byKey(const Key('capsule_wheel_minute')),
            const Offset(0, -40),
          );
          await _pumpFrames(tester, 200);
          await tester.tap(find.byKey(const Key('capsule_wheel_confirm_btn')));
          await _pumpFrames(tester, 260);

          // 重新切回标题区填写标题，并填写正文 -> 测试按住 300ms 浮现铜印压蜡舞台后滑出按钮触发取消回退（绝不提交）
          await tester.tap(find.byKey(const Key('capsule_tool_title_btn')));
          await _pumpFrames(tester, 220);
          final titleInput = find.byKey(const Key('capsule_editor_title_input'));
          await tester.ensureVisible(titleInput);
          await _pumpFrames(tester, 120);
          await tester.enterText(titleInput, '铜印压蜡封存信');
          final bodyInput = find.byKey(const Key('capsule_editor_body_input'));
          await tester.ensureVisible(bodyInput);
          await _pumpFrames(tester, 120);
          await tester.enterText(bodyInput, '愿下一次重逢依然满怀炙热。');
          await _pumpFrames(tester, 120);
          final countBefore = stores.rit.timeCapsules.length;
          final holdBtnCenter = tester.getCenter(
            find.byKey(const Key('capsule_editor_hold_seal_btn')),
          );
          final cancelledHold = await tester.startGesture(holdBtnCenter);
          await _pumpFrames(tester, 320);
          expect(find.byKey(const Key('capsule_brass_press_stage')), findsOneWidget);
          await cancelledHold.moveBy(const Offset(0, -180));
          await _pumpFrames(tester, 60);
          await cancelledHold.up();
          await _pumpFrames(tester, 340);
          expect(stores.rit.timeCapsules.length, countBefore);

          // 再次按住完整 0.8s + 260ms 落印金环定格 -> 弹出「确认封蜡投递」前置核对卡 -> 确认封蜡寄出后落盘
          final fullHold = await tester.startGesture(holdBtnCenter);
          await _pumpFrames(tester, 900);
          await fullHold.up();
          await _pumpFrames(tester, 450);
          expect(
            find.byKey(const Key('wax_delivery_glow_dialog')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('wax_delivery_glow_confirm_btn')),
          );
          await _pumpFrames(tester, 1100);
          expect(stores.rit.timeCapsules.length, countBefore + 1);
          final sealed = stores.rit.timeCapsules.firstWhere(
            (c) => c.title == '铜印压蜡封存信',
          );
          expect(sealed.senderLabel, '林晚');
        });
      },
    );

    testWidgets(
      '320×568 @1.5x 极端窄屏大字号 + reduceMotion 零溢出全检（百事志/胶囊珍藏馆/写信面板/4阶信封）',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await _runZeroError(tester, 'Narrow320x568At1_5x', () async {
          final stores = await createStores();
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          addTearDown(stores.rit.dispose);

          final cap = await stores.rit.addTimeCapsule(
            title: '窄屏大字号零溢出检验信',
            body: '在 320×568 @1.5x 极端环境下依然保持阳光桌面呼吸感。',
            unlockAt: DateTime(2026, 6, 1),
            sealStyle: WaxSealStyle.terracottaFrame,
            createdAt: DateTime(2026, 5, 1),
          );

          final theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: GalleryThemeId.eveningCinema,
          );

          // 1) 恋爱百事志窄屏：未解锁 2 段顶栏零剧透 -> 满 100/100 自动弹出启封仪式 -> 破蜡解锁后 3 段顶栏零溢出
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(320, 568),
              textScale: 1.5,
              disableAnimations: true,
              child: LoveBucketListPage(
                theme: theme,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                ritualsStore: stores.rit,
              ),
            ),
          );
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const ValueKey<String>('bucket_volume_tab_2')),
            findsNothing,
          );
          for (var i = 0; i < 100; i++) {
            await stores.rit.completeBucketItem(
              itemId: LoveBucketCatalog.volume1[i].id,
              note: '窄屏见证 #$i',
              completedDayKey: '2025-05-01',
            );
          }
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('bucket_volume2_ceremony_dialog')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('bucket_ceremony_seal_tap_target')),
          );
          await _pumpFrames(tester, 300);
          expect(find.text('第二卷 · 深海与共鸣'), findsOneWidget);
          final openVol2Btn = find.byKey(
            const Key('bucket_ceremony_open_vol2_btn'),
          );
          await tester.ensureVisible(openVol2Btn);
          await _pumpFrames(tester, 120);
          await tester.tap(openVol2Btn);
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const ValueKey<String>('bucket_volume_tab_2')),
            findsOneWidget,
          );

          // 2) 时光胶囊珍藏馆 + 写信面板 + reduceMotion 破蜡淡入
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(320, 568),
              textScale: 1.5,
              disableAnimations: true,
              child: TimeCapsulesPage(
                theme: theme,
                libraryStore: stores.lib,
                ritualsStore: stores.rit,
                clock: () => DateTime(2026, 6, 2),
              ),
            ),
          );
          await _pumpFrames(tester, 250);

          // 打开写信面板检验正式版无测试入口 + 仅 3 快捷预设 + 合一日期时间铭牌与 5 列滚轮在 320×568 @1.5x 零溢出
          expect(find.byKey(const Key('bucket_test_lab_btn')), findsNothing);
          expect(find.text('模拟到期'), findsNothing);
          await tester.tap(find.byKey(const Key('capsules_compose_btn')));
          await _pumpFrames(tester, 300);
          expect(find.byKey(const Key('time_capsule_editor_sheet')), findsOneWidget);
          expect(find.text('启封时间'), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('capsule_preset_10s')), findsNothing);
          expect(find.byKey(const ValueKey<String>('capsule_preset_1m')), findsNothing);
          expect(find.byKey(const ValueKey<String>('capsule_preset_30d')), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('capsule_preset_6m')), findsOneWidget);
          expect(find.byKey(const ValueKey<String>('capsule_preset_1y')), findsOneWidget);
          final customPill = find.byKey(
            const Key('capsule_custom_datetime_pill'),
          );
          expect(customPill, findsOneWidget);
          await tester.ensureVisible(customPill);
          await _pumpFrames(tester, 120);
          await tester.tap(customPill);
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const Key('capsule_wheel_datetime_sheet')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('capsule_wheel_confirm_btn')));
          await _pumpFrames(tester, 200);
          Navigator.of(
            tester.element(find.byKey(const Key('time_capsule_editor_sheet'))),
          ).pop();
          await _pumpFrames(tester, 250);

          // 打开信封并在 reduceMotion 下直接平滑展开阅读画布
          await tester.tap(
            find.byKey(ValueKey<String>('capsule_open_due_${cap.id}')),
          );
          await _pumpFrames(tester, 250);
          await tester.tap(
            find.byKey(const Key('wax_envelope_seal_tap_target')),
          );
          await _pumpFrames(tester, 300);
          expect(find.byKey(const Key('time_capsule_reading_canvas')), findsOneWidget);
          await tester.tap(find.byKey(const Key('capsule_reading_close_btn')));
          await _pumpFrames(tester, 250);
        });
      },
    );

    testWidgets(
      '#120 满百盖章第 100 件触发破蜡翻开第二卷 -> 立刻享新卷启封礼遇点亮 NO.101 落盘，且内测预演可直接畅通体验第二卷',
      (tester) async {
        await _runZeroError(tester, 'Volume2UnlockAndLightUpE2E', () async {
          final stores = await createStores();
          addTearDown(stores.lib.dispose);
          addTearDown(stores.mem.dispose);
          addTearDown(stores.rit.dispose);

          final fixedNow = DateTime(2026, 6, 15, 20, 10);
          final theme = AdaptivePhotoTheme.fromGalleryTheme(
            themeId: GalleryThemeId.warmPaper,
          );

          // 1) 预填第一卷前 99 件（历史日期，不占当日名额）
          await stores.rit.debugPrefillVolume1To99(stores.lib);
          expect(stores.rit.volume1CompletedCount, 99);
          expect(stores.rit.isVolume2Unlocked, isFalse);

          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              child: LoveBucketListPage(
                theme: theme,
                libraryStore: stores.lib,
                interactionStore: stores.mem,
                ritualsStore: stores.rit,
                clock: () => fixedNow,
              ),
            ),
          );
          await _pumpFrames(tester, 300);

          // 切到「待打卡」直接露出第 100 件 NO.100，亲手走完盖章流程触发满百启封仪式
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_status_pending')),
          );
          await _pumpFrames(tester, 200);
          final card100 = find.byKey(
            const ValueKey<String>('bucket_card_bucket_100'),
          );
          expect(card100, findsOneWidget);
          await tester.tap(card100);
          await _pumpFrames(tester, 260);
          await tester.tap(
            find.byKey(const Key('bucket_picker_text_only_chip')),
          );
          await _pumpFrames(tester, 120);
          await tester.tap(
            find.byKey(const Key('bucket_picker_next_witness_btn')),
          );
          await _pumpFrames(tester, 180);
          await tester.enterText(
            find.byKey(const Key('bucket_picker_note_input')),
            '第一卷第 100 件圆满收官！',
          );
          await _pumpFrames(tester, 100);
          final stamp100 = await tester.startGesture(
            tester.getCenter(
              find.byKey(const Key('bucket_witness_hold_stamp_btn')),
            ),
          );
          await _pumpFrames(tester, 900);
          await stamp100.up();
          await _pumpFrames(tester, 400);

          // 第 100 件落盘占用了当日普通名额，同时自动弹出满百火漆启封仪式
          expect(stores.rit.isVolume1Completed, isTrue);
          expect(stores.rit.todayCompletedItemId(fixedNow), 'bucket_100');
          expect(
            find.byKey(const Key('bucket_volume2_ceremony_dialog')),
            findsOneWidget,
          );

          // 2) 破蜡 -> 点击「翻开第二卷」-> 立即切入第二卷并重置筛选，获得当日新卷首件启封礼遇
          await tester.tap(
            find.byKey(const Key('bucket_ceremony_seal_tap_target')),
          );
          await _pumpFrames(tester, 1100);
          expect(find.text('第二卷 · 深海与共鸣'), findsOneWidget);
          await tester.tap(
            find.byKey(const Key('bucket_ceremony_open_vol2_btn')),
          );
          await _pumpFrames(tester, 380);

          expect(stores.rit.isVolume2Unlocked, isTrue);
          expect(stores.rit.hasActiveVolume2UnlockBonus(fixedNow), isTrue);
          expect(
            find.textContaining('新卷启封礼遇'),
            findsOneWidget,
          );
          final card101 = find.byKey(
            const ValueKey<String>('bucket_card_bucket_101'),
          );
          expect(card101, findsOneWidget);

          // 3) 立刻点击第二卷 NO.101 -> 绝不吃「今日限 1 件」闭门羹，可顺利走完见证卡盖章并落盘
          await tester.tap(card101);
          await _pumpFrames(tester, 300);
          expect(find.byKey(const Key('bucket_daily_limit_dialog')), findsNothing);
          expect(
            find.byKey(const Key('bucket_photo_picker_sheet')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('bucket_picker_text_only_chip')),
          );
          await _pumpFrames(tester, 120);
          await tester.tap(
            find.byKey(const Key('bucket_picker_next_witness_btn')),
          );
          await _pumpFrames(tester, 180);
          await tester.enterText(
            find.byKey(const Key('bucket_picker_note_input')),
            '深海与共鸣第一章开启！',
          );
          await _pumpFrames(tester, 100);
          final stamp101 = await tester.startGesture(
            tester.getCenter(
              find.byKey(const Key('bucket_witness_hold_stamp_btn')),
            ),
          );
          await _pumpFrames(tester, 900);
          await stamp101.up();
          await _pumpFrames(tester, 350);

          expect(stores.rit.bucketList.isCompleted('bucket_101'), isTrue);
          expect(stores.rit.hasActiveVolume2UnlockBonus(fixedNow), isFalse);

          // 持久化重启校验：第二卷解锁态与 NO.101 均完好落盘
          await stores.rit.reloadFromDisk();
          expect(stores.rit.isVolume2Unlocked, isTrue);
          expect(stores.rit.bucketList.isCompleted('bucket_101'), isTrue);

          // 4) V11.5 取消每日限 1 件硬墙：当日再点第二卷 NO.102 直接畅通打开选图面板，不再弹倒计时拦截卡
          await tester.tap(
            find.byKey(const ValueKey<String>('bucket_card_bucket_102')),
          );
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('bucket_daily_limit_dialog')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('bucket_photo_picker_sheet')),
            findsOneWidget,
          );
          Navigator.of(
            tester.element(find.byKey(const Key('bucket_photo_picker_sheet'))),
          ).pop();
          await _pumpFrames(tester, 240);

          // 5) 撤销当日新卷首件后礼遇名额立即恢复
          await stores.rit.uncompleteBucketItem('bucket_101');
          expect(stores.rit.hasActiveVolume2UnlockBonus(fixedNow), isTrue);
          expect(stores.rit.canCompleteToday('bucket_102', fixedNow), isTrue);

          // 6) 清空测试进度 -> 内测预演解锁 `debugUnlockVolume2ForTestLab` 可直接进入并点亮 NO.101
          await stores.rit.debugResetBucketTestProgress();
          expect(stores.rit.isVolume2Unlocked, isFalse);
          expect(stores.rit.volume2UnlockBonusDayKey, isNull);
          await stores.rit.debugUnlockVolume2ForTestLab(fixedNow);
          expect(stores.rit.isVolume2Unlocked, isTrue);
          expect(stores.rit.canCompleteToday('bucket_101', fixedNow), isTrue);

          // 若在内测编译模式下，再真实走一遍「测试 -> 直接预演满百火漆启封仪式 -> 翻开第二卷 -> 点击 NO.101」
          if (kWithYouTestLabEnabled) {
            await stores.rit.debugResetBucketTestProgress();
            await _pumpFrames(tester, 200);
            await tester.tap(find.byKey(const Key('bucket_test_lab_btn')));
            await _pumpFrames(tester, 240);
            await tester.tap(
              find.byKey(const Key('bucket_test_preview_ceremony_btn')),
            );
            await _pumpFrames(tester, 280);
            await tester.tap(
              find.byKey(const Key('bucket_ceremony_seal_tap_target')),
            );
            await _pumpFrames(tester, 1100);
            await tester.tap(
              find.byKey(const Key('bucket_ceremony_open_vol2_btn')),
            );
            await _pumpFrames(tester, 360);
            expect(stores.rit.isVolume2Unlocked, isTrue);
            expect(
              find.byKey(const ValueKey<String>('bucket_card_bucket_101')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const ValueKey<String>('bucket_card_bucket_101')),
            );
            await _pumpFrames(tester, 260);
            expect(
              find.byKey(const Key('bucket_photo_picker_sheet')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const Key('bucket_picker_close_btn')),
            );
            await _pumpFrames(tester, 200);
          }
        });
      },
    );
  });
}
