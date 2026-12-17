import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home/home_album_reorder_stage.dart';
import 'package:couple_photo_prototype/services/album_order_helper.dart';
import 'package:couple_photo_prototype/services/startup_digest_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);

AlbumModel _makeAlbum({
  required String id,
  required String title,
  String date = '2026.05.20',
  String category = '旅行',
  int createdAtMs = 1000,
  bool isPinned = false,
  String coverPath = '/public/media/cover.jpg',
  int? photoTakenAtMs,
}) {
  final photoId = 'p_$id';
  return AlbumModel(
    albumId: id,
    title: title,
    date: date,
    subtitle: 'sub_$id',
    coupleLabel: '我 & 你',
    coverPhotoId: photoId,
    closingLine: '',
    category: category,
    createdAtMs: createdAtMs,
    isPinned: isPinned,
    photos: <PhotoItem>[
      PhotoItem(
        id: photoId,
        assetPath: coverPath,
        aspectHint: 'landscape',
        dateLabel: date,
        timeLabel: '12:00',
        location: '大理',
        caption: title,
        takenAtMs: photoTakenAtMs,
      ),
    ],
  );
}

AdaptivePhotoTheme _testTheme() => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: GalleryThemeId.warmPaper,
  ambientTintEnabled: false,
);

Widget _buildReorderTestApp({
  required List<AlbumModel> albums,
  required int crossAxisCount,
  required ValueChanged<AlbumModel> onOpenAlbum,
  required ValueChanged<List<String>> onCommitAlbumOrder,
  ValueChanged<AlbumModel>? onLongPressWithoutDrag,
  ScrollController? scrollController,
  List<String>? allAlbumIds,
  List<String> customAlbumOrderIds = const <String>[],
  Size surfaceSize = const Size(420, 820),
}) {
  final theme = _testTheme();
  return MaterialApp(
    theme: AppTheme.buildTheme(),
    home: MediaQuery(
      data: MediaQueryData(size: surfaceSize, devicePixelRatio: 1.0),
      child: Scaffold(
        body: CustomScrollView(
          controller: scrollController,
          slivers: <Widget>[
            HomeAlbumReorderGridSliver(
              albums: albums,
              crossAxisCount: crossAxisCount,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              mainAxisExtent: 140,
              padding: const EdgeInsets.all(16),
              theme: theme,
              scrollController: scrollController,
              allAlbumIds: allAlbumIds,
              customAlbumOrderIds: customAlbumOrderIds,
              onCommitAlbumOrder: onCommitAlbumOrder,
              onLongPressWithoutDrag: onLongPressWithoutDrag,
              itemBuilder: (
                context,
                album,
                index, {
                required bool isDraggingPlaceholder,
                required bool isOverlayFeedback,
              }) {
                return GestureDetector(
                  key: isOverlayFeedback
                      ? ValueKey<String>('overlay_card_${album.albumId}')
                      : ValueKey<String>('grid_card_${album.albumId}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: isOverlayFeedback ? null : () => onOpenAlbum(album),
                  child: Container(
                    decoration: BoxDecoration(
                      color: theme.paperFrameBg,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: theme.cardBorderColor),
                    ),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        if (album.isPinned)
                          const Icon(Icons.push_pin_rounded, size: 12),
                        Text(album.title),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_hapticsChannel, (_) async => null);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_hapticsChannel, null);
  });

  testWidgets('accessibility reorder preserves pinned boundary and global order', (tester) async {
    final semantics = tester.ensureSemantics();
    final albums = [
      _makeAlbum(id: 'p', title: '置顶', isPinned: true),
      _makeAlbum(id: 'a', title: '甲'),
      _makeAlbum(id: 'b', title: '乙'),
    ];
    List<String>? committed;
    await tester.pumpWidget(_buildReorderTestApp(
      albums: albums,
      crossAxisCount: 2,
      onOpenAlbum: (_) {},
      onCommitAlbumOrder: (ids) => committed = ids,
      allAlbumIds: ['p', 'hidden', 'a', 'b'],
      customAlbumOrderIds: ['p', 'hidden', 'a', 'b'],
    ));
    final a = tester.widget<Semantics>(find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.label == '相册 甲，第 2 项',
    ));
    expect(a.properties.customSemanticsActions!.keys.map((a) => a.label), ['向后移动相册']);
    tester.semantics.customAction(find.semantics.byLabel(RegExp('相册 甲，第 2 项')), const CustomSemanticsAction(label: '向后移动相册'));
    semantics.dispose();
    await tester.pump();
    expect(committed, ['p', 'hidden', 'b', 'a']);
    final moved = tester.widget<Semantics>(find.byWidgetPredicate(
      (w) => w is Semantics && w.properties.label == '相册 甲，第 3 项',
    ));
    expect(moved.properties.customSemanticsActions!.keys.map((a) => a.label), ['向前移动相册']);
    await tester.tap(find.byKey(const ValueKey('grid_card_a')));
  });

  group('N-19 AlbumOrderHelper 排序与跨分类不变量', () {
    test('置顶相册在最近更新 / 拍摄年份 / 自定义三种模式下始终稳居首排，且切回自定义不丢顺序', () {
      final albums = <AlbumModel>[
        _makeAlbum(
          id: 'a_old_pinned',
          title: '置顶老相册',
          date: '2021.03.10',
          createdAtMs: 100,
          isPinned: true,
        ),
        _makeAlbum(
          id: 'b_recent_unpinned',
          title: '最新普通相册',
          date: '2026.11.01',
          createdAtMs: 9000,
          photoTakenAtMs: 9500,
          isPinned: false,
        ),
        _makeAlbum(
          id: 'c_mid_pinned',
          title: '置顶新相册',
          date: '2025.08.15',
          createdAtMs: 5000,
          isPinned: true,
        ),
        _makeAlbum(
          id: 'd_2024_unpinned',
          title: '2024普通相册',
          date: '2024.06.01',
          createdAtMs: 3000,
          isPinned: false,
        ),
        _makeAlbum(
          id: 'e_2023_unpinned',
          title: '2023普通相册',
          date: '2023.01.02',
          createdAtMs: 2000,
          isPinned: false,
        ),
      ];

      final customIds = <String>[
        'a_old_pinned',
        'c_mid_pinned',
        'e_2023_unpinned',
        'd_2024_unpinned',
        'b_recent_unpinned',
      ];

      // 1. 按最近更新：置顶在前（按最近更新降序），非置顶在后（按最近更新降序）
      final byRecent = AlbumOrderHelper.sortAlbums(
        albums,
        mode: AlbumSortMode.recentlyUpdated,
        customOrderIds: customIds,
      );
      expect(
        byRecent.map((a) => a.albumId).toList(),
        <String>[
          'c_mid_pinned',
          'a_old_pinned',
          'b_recent_unpinned',
          'd_2024_unpinned',
          'e_2023_unpinned',
        ],
      );
      expect(byRecent.take(2).every((a) => a.isPinned), isTrue);

      // 2. 按拍摄年份：置顶仍在最前排（按年份降序），非置顶按年份降序
      final byYear = AlbumOrderHelper.sortAlbums(
        albums,
        mode: AlbumSortMode.capturedYear,
        customOrderIds: customIds,
      );
      expect(
        byYear.map((a) => a.albumId).toList(),
        <String>[
          'c_mid_pinned',
          'a_old_pinned',
          'b_recent_unpinned',
          'd_2024_unpinned',
          'e_2023_unpinned',
        ],
      );
      expect(byYear.take(2).every((a) => a.isPinned), isTrue);

      // 3. 切回自定义排序：置顶仍稳居首排，组内精确还原自定义序列不丢顺序
      final byCustom = AlbumOrderHelper.sortAlbums(
        albums,
        mode: AlbumSortMode.custom,
        customOrderIds: customIds,
      );
      expect(
        byCustom.map((a) => a.albumId).toList(),
        <String>[
          'a_old_pinned',
          'c_mid_pinned',
          'e_2023_unpinned',
          'd_2024_unpinned',
          'b_recent_unpinned',
        ],
      );
      expect(byCustom.take(2).every((a) => a.isPinned), isTrue);
    });

    test('分类 Tab 内拖排仅原地重排当前分类槽位，绝不影响其他分类相册顺序', () {
      // 全局 6 册：旅行(t1, t2, t3) 与 日常(d1, d2, d3) 交错
      final globalOrder = <String>['d1', 't1', 'd2', 't2', 'd3', 't3'];
      final travelVisible = <String>['t1', 't2', 't3'];

      // 在「旅行」Tab 把 t3(index 2) 拖到首位(index 0)
      final updated = AlbumOrderHelper.computeReorderedIds(
        currentVisibleIds: travelVisible,
        customOrderIds: globalOrder,
        fromIndex: 2,
        toIndex: 0,
      );

      // 旅行槽位(1, 3, 5) 变为 t3, t1, t2；日常槽位(0, 2, 4) 的 d1, d2, d3 绝对位置与相对顺序 100% 不变
      expect(updated, <String>['d1', 't3', 'd2', 't1', 'd3', 't2']);
      expect(
        updated.where((id) => id.startsWith('d')).toList(),
        <String>['d1', 'd2', 'd3'],
      );
    });

    test('跨置顶/非置顶分界拖动会被边界钳位，不破坏置顶组优先不变量', () {
      final visible = <String>['pin1', 'pin2', 'norm1', 'norm2'];
      final pinned = <String>{'pin1', 'pin2'};

      // 尝试将非置顶 norm2(index 3) 拖到 index 0 -> 钳位到非置顶首格 index 2
      final movedNorm = AlbumOrderHelper.computeReorderedIds(
        currentVisibleIds: visible,
        customOrderIds: visible,
        fromIndex: 3,
        toIndex: 0,
        pinnedAlbumIds: pinned,
      );
      expect(movedNorm, <String>['pin1', 'pin2', 'norm2', 'norm1']);

      // 尝试将置顶 pin1(index 0) 拖到 index 3 -> 钳位到置顶末格 index 1
      final movedPin = AlbumOrderHelper.computeReorderedIds(
        currentVisibleIds: visible,
        customOrderIds: visible,
        fromIndex: 0,
        toIndex: 3,
        pinnedAlbumIds: pinned,
      );
      expect(movedPin, <String>['pin2', 'pin1', 'norm1', 'norm2']);
    });

    test('StartupDigestService 首屏摘要与全量库排序 100% 一致且严守暗室隔离与 <=20KB', () {
      final albums = <AlbumModel>[
        _makeAlbum(
          id: 'vault_leak',
          title: '暗室非法封面',
          coverPath: '/data/private_vault/secret.wyv',
          isPinned: true,
        ),
        _makeAlbum(
          id: 'p1',
          title: '置顶一',
          coverPath: '/public/media/p1.jpg',
          isPinned: true,
        ),
        _makeAlbum(
          id: 'n1',
          title: '普通一',
          coverPath: '/public/media/n1.jpg',
        ),
        _makeAlbum(
          id: 'n2',
          title: '普通二',
          coverPath: '/public/media/n2.jpg',
        ),
      ];
      final customOrder = <String>['p1', 'n2', 'n1'];
      final expectedFullOrder = AlbumOrderHelper.sortAlbums(
        albums.where((a) => a.albumId != 'vault_leak'),
        mode: AlbumSortMode.custom,
        customOrderIds: customOrder,
      ).map((a) => a.albumId).toList();

      final digestCards = StartupDigestService.buildOrderedCards(
        albums,
        sortMode: AlbumSortMode.custom,
        customOrderIds: customOrder,
      );
      expect(digestCards.map((c) => c.albumId).toList(), expectedFullOrder);
      expect(digestCards.first.isPinned, isTrue);

      final digest = StartupHomeDigest(
        themePackId: 'warmPaper',
        isDark: false,
        coupleLabel: '我 & 你',
        anniversaryDate: '2024.05.20',
        albumCount: 3,
        photoCount: 3,
        albumSortMode: AlbumSortMode.custom.wireName,
        cards: digestCards,
      );
      final encoded = StartupDigestService.encodeBoundedJson(digest);
      expect(
        utf8.encode(encoded).length,
        lessThanOrEqualTo(StartupDigestService.maxDigestBytes),
      );
      final parsed = StartupHomeDigest.tryFromJson(jsonDecode(encoded));
      expect(parsed, isNotNull);
      expect(parsed!.albumSortMode, AlbumSortMode.custom.wireName);
      expect(parsed.cards.map((c) => c.albumId).toList(), expectedFullOrder);
    });
  });

  group('N-19 手势、100 册拖排写盘计数、取消回滚与多列切换 Widget 测试', () {
    testWidgets('普通轻点 < 100 ms 立即打开相册，绝不等 280 ms 长按', (tester) async {
      final opened = <String>[];
      var commitCalls = 0;
      final albums = List<AlbumModel>.generate(
        6,
        (i) => _makeAlbum(id: 'alb_$i', title: '相册 $i', createdAtMs: 1000 - i),
      );

      await tester.pumpWidget(
        _buildReorderTestApp(
          albums: albums,
          crossAxisCount: 2,
          onOpenAlbum: (a) => opened.add(a.albumId),
          onCommitAlbumOrder: (_) => commitCalls++,
        ),
      );
      await tester.pump();

      final cardCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('grid_card_alb_0')),
      );
      final gesture = await tester.startGesture(cardCenter);
      await tester.pump(const Duration(milliseconds: 40));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 20));

      // 总耗时仅 60 ms（远小于 280 ms 长按阈值），已立刻打开相册且未进入拖排
      expect(opened, <String>['alb_0']);
      expect(commitCalls, 0);
      expect(find.text('拖动调序 · 松手保存'), findsNothing);
    });

    testWidgets('长按 280 ms 轻浮进入拖排；100 册拖动全程写盘回调 0 次，松手仅触发 1 次提交', (
      tester,
    ) async {
      final albums = List<AlbumModel>.generate(
        100,
        (i) => _makeAlbum(
          id: 'alb_${i.toString().padLeft(3, '0')}',
          title: '相册 $i',
          createdAtMs: 10000 - i,
        ),
      );
      final allIds = albums.map((a) => a.albumId).toList(growable: false);
      final commits = <List<String>>[];
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        _buildReorderTestApp(
          albums: albums,
          crossAxisCount: 2,
          scrollController: scrollController,
          allAlbumIds: allIds,
          customAlbumOrderIds: allIds,
          onOpenAlbum: (_) {},
          onCommitAlbumOrder: commits.add,
        ),
      );
      await tester.pump();

      final startCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('grid_card_alb_000')),
      );
      final targetCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('grid_card_alb_003')),
      );

      final gesture = await tester.startGesture(startCenter);
      // 200 ms 时仍未进入浮起态
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('拖动调序 · 松手保存'), findsNothing);
      expect(commits.length, 0);

      // 满 280 ms（累计 290 ms）轻浮进入拖排
      await tester.pump(const Duration(milliseconds: 90));
      expect(find.text('拖动调序 · 松手保存'), findsOneWidget);
      expect(commits.length, 0);

      // 模拟多步高刷拖拽跨越多个格子，全程验证写盘回调为 0 次
      const steps = 12;
      for (var s = 1; s <= steps; s++) {
        final t = s / steps;
        final pos = Offset.lerp(startCenter, targetCenter, t)!;
        await gesture.moveTo(pos);
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          commits.length,
          0,
          reason: '拖动第 $s/$steps 帧期间绝不允许触发写盘提交',
        );
      }

      // 松手：仅触发 1 次提交
      await gesture.up();
      await tester.pumpAndSettle();

      expect(commits.length, 1);
      expect(commits.single.length, 100);
      expect(commits.single.indexOf('alb_000'), 3);
      expect(commits.single.sublist(0, 4), <String>[
        'alb_001',
        'alb_002',
        'alb_003',
        'alb_000',
      ]);
      expect(find.text('拖动调序 · 松手保存'), findsNothing);
    });

    testWidgets('拖动中途取消 / 手势打断精确回滚原序且 0 写盘', (tester) async {
      final albums = List<AlbumModel>.generate(
        6,
        (i) => _makeAlbum(id: 'c_$i', title: '回滚册 $i', createdAtMs: 1000 - i),
      );
      var commitCount = 0;

      await tester.pumpWidget(
        _buildReorderTestApp(
          albums: albums,
          crossAxisCount: 2,
          onOpenAlbum: (_) {},
          onCommitAlbumOrder: (_) => commitCount++,
        ),
      );
      await tester.pump();

      final rect0Before = tester.getTopLeft(
        find.byKey(const ValueKey<String>('grid_card_c_0')),
      );
      final rect1Before = tester.getTopLeft(
        find.byKey(const ValueKey<String>('grid_card_c_1')),
      );
      final startCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('grid_card_c_0')),
      );
      final targetCenter = tester.getCenter(
        find.byKey(const ValueKey<String>('grid_card_c_1')),
      );

      final gesture = await tester.startGesture(startCenter);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('拖动调序 · 松手保存'), findsOneWidget);

      await gesture.moveTo(targetCenter);
      await tester.pump(const Duration(milliseconds: 32));
      expect(commitCount, 0);

      // 手势被打断取消
      await gesture.cancel();
      await tester.pumpAndSettle();

      expect(commitCount, 0);
      expect(find.text('拖动调序 · 松手保存'), findsNothing);
      // 精确回滚原序：c_0 回到 rect0Before，c_1 回到 rect1Before
      expect(
        tester.getTopLeft(find.byKey(const ValueKey<String>('grid_card_c_0'))),
        rect0Before,
      );
      expect(
        tester.getTopLeft(find.byKey(const ValueKey<String>('grid_card_c_1'))),
        rect1Before,
      );
    });

    testWidgets('手机双列切换平板 3 列与 4 列时顺序 100% 不乱序', (tester) async {
      final rawAlbums = List<AlbumModel>.generate(
        8,
        (i) => _makeAlbum(id: 'm_$i', title: '多列 $i', createdAtMs: 1000 - i),
      );
      final customOrder = <String>[
        'm_5',
        'm_2',
        'm_7',
        'm_0',
        'm_4',
        'm_1',
        'm_6',
        'm_3',
      ];
      final ordered = AlbumOrderHelper.sortAlbums(
        rawAlbums,
        mode: AlbumSortMode.custom,
        customOrderIds: customOrder,
      );

      Future<List<String>> readVisualOrderForColumns(
        int cols,
        Size viewport,
      ) async {
        await tester.pumpWidget(
          _buildReorderTestApp(
            albums: ordered,
            crossAxisCount: cols,
            surfaceSize: viewport,
            onOpenAlbum: (_) {},
            onCommitAlbumOrder: (_) {},
          ),
        );
        await tester.pumpAndSettle();

        final entries = <({String id, Offset pos})>[];
        for (final album in ordered) {
          final finder = find.byKey(
            ValueKey<String>('grid_card_${album.albumId}'),
          );
          expect(finder, findsOneWidget);
          entries.add((id: album.albumId, pos: tester.getTopLeft(finder)));
        }
        entries.sort((a, b) {
          final dy = (a.pos.dy - b.pos.dy).abs();
          if (dy > 4.0) return a.pos.dy.compareTo(b.pos.dy);
          return a.pos.dx.compareTo(b.pos.dx);
        });
        return entries.map((e) => e.id).toList();
      }

      final order2Cols = await readVisualOrderForColumns(
        2,
        const Size(420, 1200),
      );
      final order3Cols = await readVisualOrderForColumns(
        3,
        const Size(840, 1200),
      );
      final order4Cols = await readVisualOrderForColumns(
        4,
        const Size(1180, 1200),
      );

      expect(order2Cols, customOrder);
      expect(order3Cols, customOrder);
      expect(order4Cols, customOrder);
    });

    testWidgets('showAlbumOrderAndPinSheet 支持置顶与三种排序模式切换', (tester) async {
      final album = _makeAlbum(id: 'sheet_a', title: '海边微风', isPinned: false);
      bool? pinResult;
      AlbumSortMode? selectedMode;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: <Widget>[
                  ElevatedButton(
                    key: const Key('open_order_sheet_btn'),
                    onPressed: () {
                      showAlbumOrderAndPinSheet(
                        context,
                        album: album,
                        theme: _testTheme(),
                        currentSortMode: AlbumSortMode.recentlyUpdated,
                        onTogglePin: (v) => pinResult = v,
                        onChangeSortMode: (m) => selectedMode = m,
                      );
                    },
                    child: const Text('打开'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_order_sheet_btn')));
      await tester.pumpAndSettle();
      expect(find.text('首页排序方式（仅本机生效）'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey<String>('album_sort_mode_custom')),
      );
      await tester.pumpAndSettle();
      expect(selectedMode, AlbumSortMode.custom);

      await tester.tap(find.byKey(const Key('open_order_sheet_btn')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('置顶此相册'));
      await tester.pumpAndSettle();
      expect(pinResult, isTrue);
    });

    test('代码静态门禁：本线新建与修改的 lib 源码中 shrinkWrap: true 命中数为 0', () {
      const files = <String>[
        'lib/services/album_order_helper.dart',
        'lib/pages/home/home_album_reorder_stage.dart',
        'lib/pages/home/home_album_cards.dart',
        'lib/pages/home/layouts/desk_home_view.dart',
        'lib/pages/home/home_gallery.dart',
        'lib/widgets/album_action_sheets.dart',
        'lib/services/startup_digest_service.dart',
      ];
      final pattern = RegExp(r'shrinkWrap\s*:\s*true');
      var totalHits = 0;
      for (final relPath in files) {
        final file = File(relPath);
        expect(file.existsSync(), isTrue, reason: '缺少文件 $relPath');
        final content = file.readAsStringSync();
        totalHits += pattern.allMatches(content).length;
      }
      expect(totalHits, 0, reason: '严禁使用 shrinkWrap: true');
    });
  });
}
