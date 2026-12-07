import 'dart:convert';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/layouts/desk_home_view.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_anniversary_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);

Color _quantize8Bit(Color c) {
  final a = (c.a * 255.0).round().clamp(0, 255);
  final r = (c.r * 255.0).round().clamp(0, 255);
  final g = (c.g * 255.0).round().clamp(0, 255);
  final b = (c.b * 255.0).round().clamp(0, 255);
  return Color.fromARGB(a, r, g, b);
}

double _wcagContrast(Color fg, Color bg) {
  final Color qBg = _quantize8Bit(bg);
  final Color qFg = fg.a < 1.0
      ? _quantize8Bit(Color.alphaBlend(fg, qBg))
      : _quantize8Bit(fg);
  final double l1 = qFg.computeLuminance();
  final double l2 = qBg.computeLuminance();
  final double lighter = math.max(l1, l2);
  final double darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

DateTime _minusOneYearSafe(DateTime dt) {
  final targetYear = dt.year - 1;
  final lastDay = DateTime.utc(targetYear, dt.month + 1, 0).day;
  return DateTime(targetYear, dt.month, dt.day.clamp(1, lastDay));
}

Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  const int step = 50;
  for (int elapsed = 0; elapsed < ms; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

String _ymd(DateTime dt) {
  final y = dt.year.toString().padLeft(4, '0');
  final m = dt.month.toString().padLeft(2, '0');
  final d = dt.day.toString().padLeft(2, '0');
  return '$y.$m.$d';
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
  });

  group('多纪念日算法与边界排序（resolveAnniversariesOn）', () {
    test('今日=0天最优先、跨年循环、2/29平年兼容2/28、单次竞争与过期降权、同天优先主纪念日', () {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);

      // 1) 非法日期校验
      expect(
        () => store.addAnniversary(title: '非法日', date: '2023.02.29'),
        throwsFormatException,
      );
      expect(
        () => store.addAnniversary(title: '   ', date: '2025.05.20'),
        throwsArgumentError,
      );

      // 2) 构造覆盖全部规则的纪念日集合
      final farRepeat = store.addAnniversary(
        title: '夏天看海',
        date: '2025.08.15',
        repeatYearly: true,
      );
      final crossYear = store.addAnniversary(
        title: '新年约定',
        date: '2024.01.05',
        repeatYearly: true,
      );
      final sameDayNormal = store.addAnniversary(
        title: '普通同天纪念',
        date: '2025.12.20',
        repeatYearly: true,
      );
      final sameDayPrimary = store.addAnniversary(
        title: '在一起',
        date: '2023.12.20',
        repeatYearly: true,
        isPrimary: true,
      );
      final upcomingOnce = store.addAnniversary(
        title: '圣诞音乐会',
        date: '2026.12.25',
        repeatYearly: false,
      );
      final expiredRecent = store.addAnniversary(
        title: '刚过的旅行',
        date: '2026.12.19',
        repeatYearly: false,
      );
      final expiredOlder = store.addAnniversary(
        title: '早前的展览',
        date: '2026.11.20',
        repeatYearly: false,
      );

      // 在 2026.12.20 评测
      final list = store.resolveAnniversariesOn(DateTime(2026, 12, 20));
      expect(list.length, 7);

      // 同天(0天)并列：isPrimary 最优先，其次普通同天
      expect(list[0].item.id, sameDayPrimary.id);
      expect(list[0].daysUntil, 0);
      expect(list[0].isToday, isTrue);
      expect(list[0].anniversaryNumber, 3);
      expect(list[0].cardTitle, '在一起 3 周年');
      expect(list[0].cardCountdownLabel, '就是今天');
      expect(list[0].panelCountdownLabel, '就是今天');

      expect(list[1].item.id, sameDayNormal.id);
      expect(list[1].daysUntil, 0);

      // 未来单次(5天后)排在跨年循环(16天后)与远期循环之前
      expect(list[2].item.id, upcomingOnce.id);
      expect(list[2].daysUntil, 5);
      expect(list[2].anniversaryNumber, isNull);
      expect(list[2].nextOccurrence, DateTime(2026, 12, 25));

      // 跨年循环：2026.12.20 -> 2027.01.05（16 天后，3 周年）
      expect(list[3].item.id, crossYear.id);
      expect(list[3].nextOccurrence, DateTime(2027, 1, 5));
      expect(list[3].daysUntil, 16);
      expect(list[3].anniversaryNumber, 3);

      // 远期循环：2027.08.15
      expect(list[4].item.id, farRepeat.id);
      expect(list[4].nextOccurrence, DateTime(2027, 8, 15));
      expect(list[4].daysUntil, greaterThan(200));

      // 已过期降权且刚过(-1天)排在更早过期(-30天)之前
      expect(list[5].item.id, expiredRecent.id);
      expect(list[5].daysUntil, -1);
      expect(list[5].cardCountdownLabel, '已过 1 天');

      expect(list[6].item.id, expiredOlder.id);
      expect(list[6].daysUntil, -30);
      expect(list[6].cardCountdownLabel, '已过 30 天');

      // 3) 2/29 闰年在平年兼容 2/28，在闰年回归 2/29
      final leapStore = AlbumLibraryStore();
      addTearDown(leapStore.dispose);
      leapStore.addAnniversary(
        title: '闰年纪念',
        date: '2024.02.29',
        repeatYearly: true,
      );
      final beforeCommon = leapStore.resolveNearestAnniversaryOn(
        DateTime(2025, 2, 27),
      )!;
      expect(beforeCommon.nextOccurrence, DateTime(2025, 2, 28));
      expect(beforeCommon.daysUntil, 1);
      expect(beforeCommon.anniversaryNumber, 1);

      final onCommon = leapStore.resolveNearestAnniversaryOn(
        DateTime(2025, 2, 28),
      )!;
      expect(onCommon.nextOccurrence, DateTime(2025, 2, 28));
      expect(onCommon.daysUntil, 0);

      final afterCommon = leapStore.resolveNearestAnniversaryOn(
        DateTime(2025, 3, 1),
      )!;
      expect(afterCommon.nextOccurrence, DateTime(2026, 2, 28));
      expect(afterCommon.anniversaryNumber, 2);

      final onLeapYear = leapStore.resolveNearestAnniversaryOn(
        DateTime(2028, 2, 20),
      )!;
      expect(onLeapYear.nextOccurrence, DateTime(2028, 2, 29));
      expect(onLeapYear.daysUntil, 9);
      expect(onLeapYear.anniversaryNumber, 4);
    });

    test('未来年份每年循环不时空倒流，不误报「就是今天」，且支持跨闰年366天精确天数', () {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);

      final futureLater = store.addAnniversary(
        title: '明年约定',
        date: '2027.12.20',
        repeatYearly: true,
      );
      final futureSameDay = store.addAnniversary(
        title: '一年后的今天',
        date: '2027.12.05',
        repeatYearly: true,
      );

      final resolved = store.resolveAnniversariesOn(DateTime(2026, 12, 5));
      expect(resolved.length, 2);

      // 2027.12.05 距 2026.12.05 应为 365 天，绝不可误报为 0 天「就是今天」
      expect(resolved[0].item.id, futureSameDay.id);
      expect(resolved[0].nextOccurrence, DateTime(2027, 12, 5));
      expect(resolved[0].daysUntil, 365);
      expect(resolved[0].isToday, isFalse);
      expect(resolved[0].anniversaryNumber, isNull);
      expect(resolved[0].elapsedDays, isNull);

      // 2027.12.20 距 2026.12.05 应为 380 天，绝不可倒流到 2026.12.20
      expect(resolved[1].item.id, futureLater.id);
      expect(resolved[1].nextOccurrence, DateTime(2027, 12, 20));
      expect(resolved[1].daysUntil, 380);
      expect(resolved[1].anniversaryNumber, isNull);
      expect(resolved[1].elapsedDays, isNull);

      // 跨闰年 2028 年 366 天精确验证
      final leapSpanStore = AlbumLibraryStore();
      addTearDown(leapSpanStore.dispose);
      leapSpanStore.addAnniversary(
        title: '跨越闰年',
        date: '2027.03.01',
        repeatYearly: true,
      );
      final span = leapSpanStore.resolveNearestAnniversaryOn(
        DateTime(2027, 3, 2),
      )!;
      expect(span.nextOccurrence, DateTime(2028, 3, 1));
      expect(span.daysUntil, 365); // 2027-03-02 -> 2028-03-01 含 2028-02-29 共 365 天
    });
  });

  group('持久化、向后兼容迁移与删至 0 条不复活', () {
    test('老版仅含 anniversaryDate 自动迁移 1 条「在一起」，全删至 0 条冷启动不复活', () async {
      String? disk = jsonEncode(<String, dynamic>{
        'schemaVersion': 2,
        'albums': const <Map<String, dynamic>>[],
        'coupleLabel': '林深 & 时见',
        'anniversaryDate': '2024.05.20',
      });
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return disk;
        if (call.method == 'write') {
          disk = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });

      // 1) 老版本升级无损迁移
      final store1 = AlbumLibraryStore();
      addTearDown(store1.dispose);
      await store1.load();
      expect(store1.anniversaryDate, '2024.05.20');
      expect(store1.anniversaries.length, 1);
      expect(store1.anniversaries.first.id, 'primary_together');
      expect(store1.anniversaries.first.title, '在一起');
      expect(store1.anniversaries.first.date, '2024.05.20');
      expect(store1.anniversaries.first.repeatYearly, isTrue);
      expect(store1.anniversaries.first.isPrimary, isTrue);

      // 2) 添加两条新纪念日，共 3 条，并测试切换主纪念日双向同步
      final second = store1.addAnniversary(
        title: 'TA 的生日',
        date: '2025.09.12',
        repeatYearly: true,
      );
      final third = store1.addAnniversary(
        title: '冰岛极光之旅',
        date: '2027.11.01',
        repeatYearly: false,
      );
      expect(store1.anniversaries.length, 3);
      expect(store1.updateAnniversary(second.id, isPrimary: true), isTrue);
      expect(store1.anniversaryDate, '2025.09.12');
      expect(
        store1.anniversaries.where((e) => e.isPrimary).length,
        1,
      );

      // 3) 全部删至 0 条并落盘
      expect(store1.deleteAnniversary('primary_together'), isTrue);
      expect(store1.deleteAnniversary(second.id), isTrue);
      expect(store1.deleteAnniversary(third.id), isTrue);
      expect(store1.anniversaries, isEmpty);
      expect(store1.anniversaryDate, isEmpty);
      await store1.flushChanges();

      // 确认磁盘显式写入了空列表 anniversaries: []
      final decodedDisk = jsonDecode(disk!) as Map<String, dynamic>;
      expect(decodedDisk['anniversaries'], isA<List<dynamic>>());
      expect(decodedDisk['anniversaries'], isEmpty);
      expect(decodedDisk['anniversaryDate'], isEmpty);

      // 4) 冷启动新 Store，严守 0 条不复活且 anniversaryDate == ''
      final store2 = AlbumLibraryStore();
      addTearDown(store2.dispose);
      await store2.load();
      expect(store2.anniversaries, isEmpty);
      expect(store2.anniversaryDate, isEmpty);
      expect(store2.nearestAnniversary, isNull);
    });

    test('老版脏串自动清理、updateCoupleProfile 双向规范化同步且尊重显式 isPrimary: false', () async {
      final dirtyDisk = jsonEncode(<String, dynamic>{
        'schemaVersion': 2,
        'albums': const <Map<String, dynamic>>[],
        'anniversaryDate': 'not-a-date',
      });
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return dirtyDisk;
        return true;
      });

      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load();
      expect(store.anniversaryDate, isEmpty);
      expect(store.anniversaries, isEmpty);

      // 显式传 isPrimary: false 即使标题为「在一起」也不强制升级为主纪念日
      final nonPrimary = store.addAnniversary(
        title: '在一起',
        date: '2025-5-20',
        repeatYearly: true,
        isPrimary: false,
      );
      expect(nonPrimary.isPrimary, isFalse);
      expect(nonPrimary.date, '2025.05.20');
      expect(store.anniversaryDate, isEmpty);

      // updateCoupleProfile 规范化格式并双向同步主纪念日
      store.updateCoupleProfile(anniversaryDate: '2024-5-20');
      expect(store.anniversaryDate, '2024.05.20');
      expect(
        store.anniversaries.where((e) => e.isPrimary).single.date,
        '2024.05.20',
      );
      store.updateCoupleProfile(anniversaryDate: '');
      expect(store.anniversaryDate, isEmpty);
      expect(store.anniversaries.where((e) => e.isPrimary), isEmpty);
    });
  });

  group('UI 端到端闭环：双入口分流、方案 2 卡片、面板增删改、5 主题对比度与 320×568 @1.5x 零溢出', () {
    testWidgets('首页双入口智能分流 + 方案 2 卡片展示最近一条 + 面板新增/改名/删除至 0 条', (
      tester,
    ) async {
      String? disk;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return disk;
        if (call.method == 'write') {
          disk = (call.arguments as Map)['content'] as String;
          return true;
        }
        return null;
      });

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: HomeShellPage(libraryStore: lib, interactionStore: mem),
        ),
      );
      await _pumpFrames(tester, 350);

      // 1) 初始 0 条纪念日：方案 2 卡片展示空态徽章与引导文案
      final memoCard = find.byKey(const Key('desk_calendar_memo_card'));
      expect(memoCard, findsOneWidget);
      expect(
        find.descendant(
          of: memoCard,
          matching: find.byKey(const Key('desk_anniversary_empty_badge')),
        ),
        findsOneWidget,
      );
      expect(find.text('记录重要纪念日'), findsOneWidget);
      expect(find.text('添加专属日子 ›'), findsOneWidget);

      // 2) V11.1 单人未配对态顶栏展示「我的画册」（零硬编码「我 & 你」），点击打开单人档案 Tab（无 + 添加按钮）
      expect(find.text('我 & 你'), findsNothing);
      await tester.tap(find.text('我的画册'));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('couple_anniversary_sheet')), findsOneWidget);
      expect(
        find.byKey(const Key('couple_profile_bookplate_preview')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('couple_solo_monogram_seal')), findsOneWidget);
      expect(find.byKey(const Key('couple_self_name_field')), findsOneWidget);
      expect(find.byKey(const Key('couple_partner_name_field')), findsNothing);
      expect(find.byKey(const Key('couple_connector_badge')), findsNothing);
      expect(find.byKey(const Key('couple_swap_names_btn')), findsNothing);
      expect(find.textContaining('使用 & 连接两位名字'), findsNothing);
      expect(find.byKey(const Key('anniversary_add_btn')), findsNothing);
      Navigator.of(
        tester.element(find.byKey(const Key('couple_anniversary_sheet'))),
      ).pop();
      await _pumpFrames(tester, 300);

      // 3) 点击首页方案 2 纪念日卡 -> 默认落「纪念日」Tab（可见 + 添加按钮与空态提示）
      await tester.tap(memoCard);
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('couple_anniversary_sheet')), findsOneWidget);
      expect(find.byKey(const Key('anniversary_add_btn')), findsOneWidget);
      expect(find.textContaining('还没有记录纪念日'), findsOneWidget);

      // 4) 通过 store + 面板组合添加 3 条纪念日（远期循环 + 近期循环 + 未来单次）
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final farDate = today.add(const Duration(days: 120));
      final nearDate = today.add(const Duration(days: 7));
      final midOnceDate = today.add(const Duration(days: 30));

      lib.addAnniversary(
        title: '远期看海',
        date: _ymd(_minusOneYearSafe(farDate)),
        repeatYearly: true,
      );
      lib.addAnniversary(
        title: '近期旅行',
        date: _ymd(midOnceDate),
        repeatYearly: false,
      );
      await _pumpFrames(tester, 200);

      // 验证瘦身版 B 顶行「+ 添加」贴右对齐（不再紧贴分段胶囊左侧）
      final sheetRect = tester.getRect(
        find.byKey(const Key('couple_anniversary_sheet')),
      );
      final addBtnRect = tester.getRect(
        find.byKey(const Key('anniversary_add_btn')),
      );
      expect(
        (sheetRect.right - addBtnRect.right),
        closeTo(22.0, 2.0),
        reason: '+ 添加按钮应恒定紧贴半屏面板右缘（hPad=22）',
      );

      // 再通过面板 UI「+ 添加」新增一条更近的「在一起」纪念日（默认今天=0天，最近！）
      await tester.tap(find.byKey(const Key('anniversary_add_btn')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('anniversary_editor_sheet')), findsOneWidget);
      await tester.tap(find.text('在一起'));
      await _pumpFrames(tester, 150);
      await tester.tap(find.byKey(const Key('anniversary_editor_save_btn')));
      await _pumpFrames(tester, 400);

      expect(lib.anniversaries.length, 3);
      expect(find.byKey(const Key('anniversary_nearest_indicator')), findsOneWidget);
      expect(find.text('首页自动展示最近的一个'), findsOneWidget);

      // 把刚才加的「在一起」日期改为 7 天后（安全减一年），确认方案 2 卡片展示精确月日与倒计时
      final primaryItem = lib.anniversaries.firstWhere(
        (e) => e.title == '在一起',
      );
      lib.updateAnniversary(
        primaryItem.id,
        date: _ymd(_minusOneYearSafe(nearDate)),
      );
      await _pumpFrames(tester, 200);

      // 关闭面板回到首页，校验方案 2 卡片仅展示最近一条及精确日历月日徽章
      Navigator.of(
        tester.element(find.byKey(const Key('couple_anniversary_sheet'))),
      ).pop();
      await _pumpFrames(tester, 350);

      expect(
        find.descendant(
          of: memoCard,
          matching: find.byKey(const Key('desk_anniversary_badge')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: memoCard,
          matching: find.text('${nearDate.month}月'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: memoCard,
          matching: find.text('${nearDate.day}'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: memoCard, matching: find.text('在一起 1 周年')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: memoCard, matching: find.text('还有 7 天')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: memoCard, matching: find.text('共 3 个纪念日 ›')),
        findsOneWidget,
      );

      // 5) 重新点卡进入面板 -> 点第一条改名为「初遇纪念」并保存 -> 再点进删除
      await tester.tap(memoCard);
      await _pumpFrames(tester, 350);
      await tester.tap(
        find.byKey(ValueKey<String>('anniversary_row_${primaryItem.id}')),
      );
      await _pumpFrames(tester, 350);
      await tester.enterText(
        find.byKey(const Key('anniversary_title_input')),
        '初遇纪念',
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('anniversary_editor_save_btn')));
      await _pumpFrames(tester, 400);
      expect(
        find.descendant(
          of: find.byKey(const Key('couple_anniversary_sheet')),
          matching: find.text('初遇纪念'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: memoCard, matching: find.text('初遇纪念')),
        findsOneWidget,
      );

      // 点击改名后的条目并删除
      await tester.tap(
        find.byKey(ValueKey<String>('anniversary_row_${primaryItem.id}')),
      );
      await _pumpFrames(tester, 350);
      await tester.ensureVisible(find.byKey(const Key('anniversary_delete_btn')));
      await tester.tap(find.byKey(const Key('anniversary_delete_btn')));
      await _pumpFrames(tester, 400);
      expect(lib.anniversaries.length, 2);
      expect(find.text('初遇纪念'), findsNothing);
    });

    testWidgets('纪念日新增与删除写盘失败自动回滚快照，重试不产生重复幽灵条目', (
      tester,
    ) async {
      var allowWrite = false;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        if (call.method == 'write') return allowWrite;
        return null;
      });

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load();
      await mem.load();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: HomeShellPage(libraryStore: lib, interactionStore: mem),
        ),
      );
      await _pumpFrames(tester, 350);

      await tester.tap(find.byKey(const Key('desk_calendar_memo_card')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('anniversary_add_btn')));
      await _pumpFrames(tester, 350);
      await tester.enterText(
        find.byKey(const Key('anniversary_title_input')),
        '看星星',
      );
      await _pumpFrames(tester, 120);

      // 首次保存写盘失败 -> 弹窗不关闭、提示错误、且内存回滚为 0 条不残留脏数据
      await tester.tap(find.byKey(const Key('anniversary_editor_save_btn')));
      await _pumpFrames(tester, 350);
      expect(find.text('保存失败，请重试'), findsOneWidget);
      expect(lib.anniversaries, isEmpty);

      // 恢复写盘成功 -> 再次点击保存，仅精确创建 1 条（绝无重复幽灵条目）
      allowWrite = true;
      await tester.tap(find.byKey(const Key('anniversary_editor_save_btn')));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('anniversary_editor_sheet')), findsNothing);
      expect(lib.anniversaries.length, 1);
      expect(lib.anniversaries.single.title, '看星星');

      // 模拟删除写盘失败 -> 内存回滚保留该条目，不会静默丢失
      allowWrite = false;
      final savedId = lib.anniversaries.single.id;
      await tester.tap(
        find.byKey(ValueKey<String>('anniversary_row_$savedId')),
      );
      await _pumpFrames(tester, 350);
      await tester.ensureVisible(find.byKey(const Key('anniversary_delete_btn')));
      await tester.tap(find.byKey(const Key('anniversary_delete_btn')));
      await _pumpFrames(tester, 350);
      expect(find.text('删除失败，请重试'), findsOneWidget);
      expect(lib.anniversaries.length, 1);
    });

    test('5 套极净纯色主题下方案 2 徽章与瘦身版 B 面板全部 8-bit 色对满足 WCAG AA >= 4.5:1', () {
      for (final pack in GalleryThemePack.all) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
          ambientTintEnabled: false,
        );
        final Color sheetBg = theme.paperFrameBg;
        final Color badgeBg = DeskCalendarMemoCard.resolveBadgeBackground(theme);
        final Color segmentTrackBg =
            theme.isLight ? theme.surfaceSecondary : theme.canvasBase;
        final Color segmentActiveBg =
            theme.isLight ? theme.paperFrameBg : theme.surfaceSecondary;

        expect(
          _wcagContrast(theme.textPrimary, badgeBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 徽章日期数字对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.textSecondary, badgeBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 徽章月份小字对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.accent, badgeBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 空态徽章 + 图标对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.textPrimary, sheetBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 面板主标题对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.textSecondary, sheetBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 面板次文字对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.accent, sheetBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 倒计时点缀色对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.dangerColor, sheetBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 删除纪念日危险色对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.onAccent, theme.accent),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 保存按钮对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.textPrimary, segmentActiveBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 轻分段激活态对比度需 >= 4.5:1',
        );
        expect(
          _wcagContrast(theme.textSecondary, segmentTrackBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label}: 轻分段未激活态对比度需 >= 4.5:1',
        );
      }
    });

    testWidgets('320×568 @1.5x 极窄屏与软键盘弹起下首页方案 2 卡片及半屏面板零溢出', (
      tester,
    ) async {
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final List<FlutterErrorDetails> errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
      };
      addTearDown(() => FlutterError.onError = oldOnError);

      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      await lib.load(
        initialSeedAlbum: const AlbumModel(
          albumId: 'narrow_album',
          title: '海风与日落',
          date: '2026.05.20',
          subtitle: '紧凑屏验证',
          coupleLabel: '我 & 你',
          coverPhotoId: '',
          closingLine: '',
          photos: <PhotoItem>[],
        ),
      );
      await mem.load();
      lib.addAnniversary(
        title: '在一起',
        date: '2024.12.18',
        repeatYearly: true,
        isPrimary: true,
      );
      lib.addAnniversary(
        title: 'TA 的生日',
        date: '2025.05.20',
        repeatYearly: true,
      );

      final keyboardInset = ValueNotifier<double>(0.0);
      addTearDown(keyboardInset.dispose);

      await tester.pumpWidget(
        ValueListenableBuilder<double>(
          valueListenable: keyboardInset,
          builder: (context, bottomInset, _) {
            return MaterialApp(
              theme: AppTheme.buildTheme(),
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(
                  textScaler: const TextScaler.linear(1.5),
                  viewInsets: EdgeInsets.only(bottom: bottomInset),
                ),
                child: child!,
              ),
              home: HomeShellPage(libraryStore: lib, interactionStore: mem),
            );
          },
        ),
      );
      await _pumpFrames(tester, 400);
      expect(errors, isEmpty, reason: '首页 320×568 @1.5x 应零溢出零异常');

      // 滚动并校验 320×568 @1.5x 下方案 2 卡片与左侧 90px 相纸叠严密等高对齐
      final memoCard = find.byKey(const Key('desk_calendar_memo_card'));
      await tester.scrollUntilVisible(
        memoCard,
        120,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await _pumpFrames(tester, 200);
      final deckRect = tester.getRect(find.byKey(const Key('desk_album_deck')));
      final memoRect = tester.getRect(memoCard);
      expect(
        memoRect.height,
        closeTo(deckRect.height, 1.0),
        reason: '紧凑屏下方案 2 卡片应与左侧 90px 相纸叠严密等高对齐',
      );
      await tester.tap(memoCard);
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('couple_anniversary_sheet')), findsOneWidget);
      expect(errors, isEmpty, reason: '瘦身版 B 面板纪念日 Tab 320×568 @1.5x 零溢出');

      // 切到「双人档案」Tab 并模拟 280dp 与 340dp 高软键盘弹起
      await tester.tap(find.byKey(const Key('couple_tab_profile')));
      await _pumpFrames(tester, 250);
      for (final inset in const <double>[280.0, 340.0]) {
        keyboardInset.value = inset;
        await _pumpFrames(tester, 250);
        expect(
          errors,
          isEmpty,
          reason: '双人档案 Tab 弹 ${inset.round()}dp 软键盘 320×568 @1.5x 零溢出',
        );
      }

      // 切回纪念日 Tab，收起键盘再打开二级添加弹层并模拟 280dp / 340dp 高软键盘弹起
      keyboardInset.value = 0.0;
      await _pumpFrames(tester, 250);
      await tester.tap(find.byKey(const Key('couple_tab_anniversaries')));
      await _pumpFrames(tester, 250);
      await tester.tap(find.byKey(const Key('anniversary_add_btn')));
      await _pumpFrames(tester, 350);
      for (final inset in const <double>[280.0, 340.0]) {
        keyboardInset.value = inset;
        await _pumpFrames(tester, 250);
        expect(find.byKey(const Key('anniversary_editor_sheet')), findsOneWidget);
        expect(
          errors,
          isEmpty,
          reason: '二级纪念日编辑器弹 ${inset.round()}dp 软键盘 320×568 @1.5x 零溢出',
        );
      }
    });

    testWidgets('双人档案 2.0：实时藏书票双首字圆章、双槽输入、4 种连接符、互换、灵感短句与保存', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final oldOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);
      addTearDown(() => FlutterError.onError = oldOnError);

      tester.view.physicalSize = const Size(480, 852);
      tester.view.devicePixelRatio = 1.5;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      store.addAnniversary(
        title: '在一起',
        date: '2024.05.20',
        isPrimary: true,
        repeatYearly: true,
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_profile_v2_btn'),
                  onPressed: () => showCoupleAnniversarySheet(
                    context,
                    libraryStore: store,
                    theme: theme,
                    initialTab: CoupleHubTab.profile,
                    isPaired: true,
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_profile_v2_btn')));
      await _pumpFrames(tester, 350);

      expect(
        find.byKey(const Key('couple_profile_bookplate_preview')),
        findsOneWidget,
      );
      expect(find.textContaining('使用 & 连接两位名字'), findsNothing);
      expect(find.textContaining('DAY '), findsOneWidget);

      // 双槽输入 + 实时预览
      await tester.enterText(
        find.byKey(const Key('couple_self_name_field')),
        '林晚',
      );
      await tester.enterText(
        find.byKey(const Key('couple_partner_name_field')),
        '陈屿',
      );
      await _pumpFrames(tester, 150);
      expect(find.text('林晚 & 陈屿'), findsOneWidget);

      // 点开连接符徽章切换为「·」再切换为「♡」
      await tester.tap(find.byKey(const Key('couple_connector_badge')));
      await _pumpFrames(tester, 150);
      await tester.tap(find.byKey(const Key('couple_connector_option_1')));
      await _pumpFrames(tester, 150);
      expect(find.text('林晚 · 陈屿'), findsOneWidget);

      await tester.tap(find.byKey(const Key('couple_connector_badge')));
      await _pumpFrames(tester, 150);
      await tester.tap(find.byKey(const Key('couple_connector_option_3')));
      await _pumpFrames(tester, 150);
      expect(find.text('林晚 ♡ 陈屿'), findsOneWidget);

      // 点击 ⇄ 互换左右称呼
      await tester.tap(find.byKey(const Key('couple_swap_names_btn')));
      await _pumpFrames(tester, 150);
      expect(find.text('陈屿 ♡ 林晚'), findsOneWidget);

      // 点灵感词条填入扉页签名
      await tester.ensureVisible(
        find.byKey(const Key('couple_signature_preset_1')),
      );
      await tester.tap(find.byKey(const Key('couple_signature_preset_1')));
      await _pumpFrames(tester, 150);
      expect(find.text('山海有期，岁岁同框'), findsAtLeastNWidgets(2));

      // 保存档案并校验写入持久化状态
      await tester.ensureVisible(
        find.byKey(const Key('couple_profile_save_btn')),
      );
      await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
      await _pumpFrames(tester, 350);

      expect(store.coupleLabel, '陈屿 ♡ 林晚');
      expect(store.coupleSignature, '山海有期，岁岁同框');
      expect(errors, isEmpty, reason: '双人档案 2.0 在 320×568 @1.5x 零溢出');
    });
  });
}
