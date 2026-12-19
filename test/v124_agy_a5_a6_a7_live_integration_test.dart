import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/private_photo_share_choice.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const List<int> _kTinyPng = <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
];

const _captureLiveScreenshots =
    String.fromEnvironment('V124_CAPTURE_LIVE_SCREENSHOTS') == '1';

bool _liveFontsLoaded = false;

Future<void> _ensureLiveFonts() async {
  if (!_captureLiveScreenshots || _liveFontsLoaded) return;
  _liveFontsLoaded = true;
  Future<void> loadFont(String family, List<String> paths) async {
    final files = paths.map(File.new).where((f) => f.existsSync()).toList();
    if (files.isEmpty) return;
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = await f.readAsBytes();
      loader.addFont(
        Future<ByteData>.value(ByteData.sublistView(Uint8List.fromList(bytes))),
      );
    }
    await loader.load();
  }

  await loadFont('WithYouMono', const <String>[
    'assets/fonts/WithYouMono-Regular.ttf',
    'assets/fonts/WithYouMono-Medium.ttf',
    'assets/fonts/WithYouMono-SemiBold.ttf',
  ]);
  await loadFont('PingFang SC', const <String>[
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\Dengb.ttf',
  ]);
  await loadFont('MaterialIcons', const <String>[
    r'D:\Android\Flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
  ]);
}

Future<void> _maybeCaptureLivePng(
  WidgetTester tester,
  Key boundaryKey,
  String fileName,
) async {
  if (!_captureLiveScreenshots) return;
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    final boundary =
        tester.renderObject(find.byKey(boundaryKey)) as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (bytes == null) return;
    final dir = Directory('docs/AGY_V124_live_screenshots');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    await File(
      '${dir.path}${Platform.pathSeparator}$fileName',
    ).writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempDir;
  late String photoA;
  late String photoB;
  final storageFiles = <String, String>{};
  bool failInteractionRead = false;
  List<bool>? nextPreflightFlags;
  int preflightCallCount = 0;

  setUpAll(() async {
    await _ensureLiveFonts();
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('v124_a567_');
    String writePng(String name) {
      final f = File('${tempDir.path}${Platform.pathSeparator}$name');
      f.writeAsBytesSync(_kTinyPng, flush: true);
      return f.path;
    }

    photoA = writePng('a.png');
    photoB = writePng('b.png');
    storageFiles.clear();
    failInteractionRead = false;
    nextPreflightFlags = null;
    preflightCallCount = 0;

    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final fileName = args?['fileName'] as String? ?? '';
      if (failInteractionRead && fileName.contains('memories_state')) {
        if (call.method == 'readDetailed') {
          return const <String, Object?>{'ok': false, 'exists': true};
        }
        throw PlatformException(code: 'io_error', message: 'read failed');
      }
      switch (call.method) {
        case 'read':
          return storageFiles[fileName];
        case 'write':
          storageFiles[fileName] = args?['content'] as String? ?? '';
          return true;
        case 'readDetailed':
          final content = storageFiles[fileName];
          return <String, Object?>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'writeDetailed':
          storageFiles[fileName] = args?['content'] as String? ?? '';
          return const <String, Object?>{'ok': true};
        default:
          return null;
      }
    });

    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'checkPrivatePhotos') {
        preflightCallCount++;
        return nextPreflightFlags;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(hapticsChannel, (call) async => null);
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'saveCoupleSpaceSnapshot') {
        return const <String, Object?>{'ok': true};
      }
      if (call.method == 'loadSpaceMasterKey') {
        return const <String, Object?>{'hasKey': true};
      }
      return null;
    });
  });

  tearDown(() {
    for (final ch in <MethodChannel>[
      storageChannel,
      mediaChannel,
      hapticsChannel,
      syncChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('A5 (H4) 真实导入报告、失败重试、按天选取、归册影响与退出续整', () {
    testWidgets('从正式设置入口进入，真实消费 BackgroundImportCoordinator 与 ImportTriageStore 并持久保存归册与完成进度', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      if (_captureLiveScreenshots) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
      }
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      final triageStore = ImportTriageStore.forTesting();
      await library.load();
      await interactions.load();

      final inboxAlbum = library.createAlbum(title: '旅行原片册');
      final targetAlbum = library.createAlbum(title: '精选纪念册');

      const safePhotoA = '/user_photos/a5_photo_a.jpg';
      const safePhotoB = '/user_photos/a5_photo_b.jpg';
      const safePhotoC = '/user_photos/a5_photo_c.jpg';
      final submittedRetryBatches = <List<String>>[];
      var importRound = 0;
      final coordinator = BackgroundImportCoordinator.forTesting(
        triageStore: triageStore,
        completedDisplayDuration: const Duration(hours: 1),
        acknowledgeImporter: (_) async => true,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          submittedRetryBatches.add(List<String>.of(uris));
          importRound++;
          if (importRound == 1) {
            return MediaImportResult(
              operationId: 'op_a5_1',
              status: MediaImportStatus.partial,
              photos: const <ImportedPhotoRecord>[
                ImportedPhotoRecord(
                  path: safePhotoA,
                  width: 1200,
                  height: 1600,
                  aspectHint: 'portrait',
                  dateLabel: '2026.12.14',
                  timeLabel: '10:00',
                  createdAtMs: 1797213600000,
                  operationId: 'op_a5_1',
                  itemIndex: 0,
                ),
                ImportedPhotoRecord(
                  path: safePhotoB,
                  width: 1200,
                  height: 1600,
                  aspectHint: 'portrait',
                  dateLabel: '2026.12.14',
                  timeLabel: '10:15',
                  createdAtMs: 1797214500000,
                  operationId: 'op_a5_1',
                  itemIndex: 1,
                  mediaType: 'motion_photo',
                  motionVideoPath: safePhotoB,
                ),
              ],
              failureCount: 2,
              failureReasons: const <String>['io_error', 'permission_denied'],
              failedItems: const <int, String>{2: 'io_error'},
            );
          }
          return const MediaImportResult(
            operationId: 'op_a5_retry',
            status: MediaImportStatus.success,
            photos: <ImportedPhotoRecord>[
              ImportedPhotoRecord(
                path: safePhotoC,
                width: 1200,
                height: 1600,
                aspectHint: 'portrait',
                dateLabel: '2026.12.15',
                timeLabel: '11:00',
                createdAtMs: 1797303600000,
                operationId: 'op_a5_retry',
                itemIndex: 0,
              ),
            ],
            failureCount: 0,
          );
        },
      );
      addTearDown(() {
        coordinator.resetForTesting();
        library.dispose();
        interactions.dispose();
      });

      // 跑一次真实后台导入（4 个 URI：2 成功、2 失败其中仅 1 个可定位重试）
      BackgroundImportSummary? firstSummary;
      coordinator.enqueueUriImport(
        uris: const <String>[
          'content://ok_a',
          'content://ok_b',
          'content://fail_retry_c',
          'content://fail_expired_d',
        ],
        targetAlbumId: inboxAlbum.albumId,
        targetAlbumTitle: inboxAlbum.title,
        libraryStore: library,
        onCompleted: (s) => firstSummary = s,
      );
      for (var i = 0; i < 30 && firstSummary == null; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(firstSummary, isNotNull);
      expect(firstSummary!.succeededCount, 2);
      expect(firstSummary!.failedCount, 2);
      expect(firstSummary!.retryableCount, 1);

      final theme = AdaptivePhotoTheme.fallbackLight;
      final baseTheme = AppTheme.buildTheme(isLight: true, pack: theme.pack);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _captureLiveScreenshots
              ? baseTheme.copyWith(
                  textTheme: baseTheme.textTheme.apply(
                    fontFamily: 'PingFang SC',
                  ),
                )
              : baseTheme,
          builder: (_, child) => RepaintBoundary(key: boundaryKey, child: child!),
          home: Scaffold(
            body: V124ImportTriageSheetBody(
              theme: theme,
              libraryStore: library,
              coordinator: coordinator,
              triageStore: triageStore,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 验证真实导入报告：分离 2 失败与 1 可定位重试，不出现“重试 2 张”
      expect(find.text('重试可定位的 1 张'), findsOneWidget);
      expect(find.text('重试 2 张'), findsNothing);
      expect(find.textContaining('2026.12.14'), findsWidgets);

      // 按天全选 2026.12.14（2 张），再切“仅看实况”（1 张可见、1 张隐藏）
      final selectDayBtn = find.byKey(
        const ValueKey<String>('v124_triage_select_day_2026.12.14'),
      );
      await tester.ensureVisible(selectDayBtn);
      await tester.tap(selectDayBtn);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('v124_triage_filter_live_chip')));
      await tester.pumpAndSettle();
      expect(find.textContaining('其中 1 张在当前筛选下已隐藏'), findsOneWidget);

      // 选中目标相册「精选纪念册」生成真实归册影响预览（仅可见模式明确排除 1 张隐藏项）
      final targetChip = find.byKey(
        ValueKey<String>('v124_triage_target_album_${targetAlbum.albumId}'),
      );
      await tester.ensureVisible(targetChip);
      await tester.tap(targetChip);
      await tester.pumpAndSettle();
      expect(find.textContaining('已排除当前筛选隐藏的 1 张'), findsOneWidget);

      // 确认归册：仅实况照片（photoB）移入精选纪念册，photoA 仍留在原册
      final confirmBtn = find.byKey(
        const Key('v124_triage_confirm_assign_btn'),
      );
      await tester.ensureVisible(confirmBtn);
      await _maybeCaptureLivePng(
        tester,
        boundaryKey,
        '01_live_a5_import_triage_assign.png',
      );
      await tester.tap(confirmBtn);
      await tester.pumpAndSettle();

      final movedPhotos = library.albumById(targetAlbum.albumId)!.photos;
      final remainingInboxPhotos = library.albumById(inboxAlbum.albumId)!.photos;
      expect(movedPhotos.map((p) => p.assetPath), contains(safePhotoB));
      expect(remainingInboxPhotos.map((p) => p.assetPath), contains(safePhotoA));
      final movedPhotoId = movedPhotos.firstWhere((p) => p.assetPath == safePhotoB).id;

      // 触发真实可定位失败项重试：仅提交 content://fail_retry_c
      final retryBtn = find.byKey(const Key('v124_import_retry_failed_btn'));
      await tester.ensureVisible(retryBtn);
      await tester.tap(retryBtn);
      for (var i = 0; i < 30 && submittedRetryBatches.length < 2; i++) {
        await tester.pump(const Duration(milliseconds: 40));
      }
      await tester.pumpAndSettle();
      expect(submittedRetryBatches.length, 2);
      expect(submittedRetryBatches[1], const <String>['content://fail_retry_c']);

      // 退出并重新打开：核对持久化后的 ImportTriageStore 状态（已归册照片已完成不再在待整理中）
      final reloadedBatches = await triageStore.visibleBatches((_) => true);
      expect(reloadedBatches.first.completedPhotoIds, contains(movedPhotoId));
      expect(reloadedBatches.first.pendingPhotoIds, isNot(contains(movedPhotoId)));

      // 验证正式设置页中存在可访问入口
      await tester.pumpWidget(
        MaterialApp(
          theme: baseTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => FilledButton(
                key: const Key('open_settings_for_a5'),
                onPressed: () => showGallerySettingsSheet(
                  ctx,
                  libraryStore: library,
                  interactionStore: interactions,
                  theme: theme,
                ),
                child: const Text('设置'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_settings_for_a5')));
      await tester.pumpAndSettle();
      final triageTile = find.byKey(
        const Key('settings_v124_import_triage_tile'),
      );
      await tester.scrollUntilVisible(
        triageTile,
        300,
        scrollable: find.byType(Scrollable).last,
      );
      expect(triageTile, findsOneWidget);
    });
  });

  group('A6 (H5 / P2-01 全态) 搜索筛选接入真实 FavoritePhotoQuery', () {
    testWidgets('覆盖未配对、加载、读取失败重试、空态、离线历史、制卡入口及取消收藏/隐藏/解绑即时清空', (
      tester,
    ) async {
      final boundaryKey = GlobalKey();
      if (_captureLiveScreenshots) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
      }
      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore(useDetailedStorage: true);
      final me = CoupleSpaceStore(
        initialMemberId: 'member_a',
        initialDeviceId: 'device_a',
      );
      final peer = CoupleSpaceStore(
        initialMemberId: 'member_b',
        initialDeviceId: 'device_b',
      );
      await library.load();
      await me.load();
      await peer.load();

      final pShared = PhotoItem(
        id: 'fav_shared',
        assetPath: '/user_photos/fav_shared.jpg',
        aspectHint: 'portrait',
        dateLabel: '2026.12.14',
        timeLabel: '16:00',
        caption: '洱海日落合照',
        location: '大理',
      );
      final pMine = PhotoItem(
        id: 'fav_mine',
        assetPath: '/user_photos/fav_mine.jpg',
        aspectHint: 'portrait',
        dateLabel: '2026.12.14',
        timeLabel: '16:10',
        caption: '个人心动照',
        location: '大理',
      );
      final album = library.createAlbum(
        title: '云南旅行',
        initialPhotos: <PhotoItem>[pShared, pMine],
      );

      addTearDown(() {
        library.dispose();
        interactions.dispose();
        me.dispose();
        peer.dispose();
      });

      final theme = AdaptivePhotoTheme.fallbackLight;
      final baseTheme = AppTheme.buildTheme(isLight: true, pack: theme.pack);

      // 1) 模拟互动存储读取失败 -> 打开搜索点击「我们都喜欢」展示读取失败与重试按钮
      failInteractionRead = true;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _captureLiveScreenshots
              ? baseTheme.copyWith(
                  textTheme: baseTheme.textTheme.apply(
                    fontFamily: 'PingFang SC',
                  ),
                )
              : baseTheme,
          builder: (_, child) => RepaintBoundary(key: boundaryKey, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => FilledButton(
                key: const Key('open_search_btn'),
                onPressed: () => showMemorySearchSheet(
                  ctx,
                  libraryStore: library,
                  interactionStore: interactions,
                  coupleSpaceStore: me,
                  theme: theme,
                  onOpenPhoto: (_, _) {},
                  onOpenAlbum: (_) {},
                ),
                child: const Text('搜索'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_search_btn')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('search_facet_mutual_heart_chip')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_mutual_error_text')), findsOneWidget);

      // 2) 恢复存储可读，点「重试读取」 -> 此时未配对，展示 solo 未配对态
      failInteractionRead = false;
      await tester.tap(find.byKey(const Key('v124_mutual_retry_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_mutual_unpaired_text')), findsOneWidget);

      // 给 pMine 点个人红心，切到「我喜欢的」可见个人心动
      interactions.setFavorite('fav_mine', true);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('v124_filter_my_hearts_chip')));
      await tester.pumpAndSettle();
      expect(find.textContaining('个人心动照'), findsWidgets);

      // 3) 配对但尚未共同心动 -> 切回「我们都喜欢」展示严格空态文案
      final invite = await me.createWaxPairingInvite(customSpaceId: 'a6_space');
      await peer.acceptWaxPairingInvite(invite, myDisplayName: '小满');
      me.completePairingWithPartner(
        partnerMemberId: peer.myMemberId,
        partnerDisplayName: '小满',
        partnerDeviceId: peer.myDeviceId,
        partnerPublicKeyB64: peer.myPublicKeyB64,
      );
      await tester.tap(find.byKey(const Key('v124_filter_mutual_hearts_chip')));
      await tester.pumpAndSettle();
      expect(find.text('在同一张照片上都点过心动，就会出现在这里'), findsOneWidget);

      // 4) 双方对 fav_shared 点心动（共享记录） -> 展示离线历史、跨相册结果及明信片制作入口
      var clock = 0;
      void apply(SyncOpType type, String id, String author, Map<String, Object?> data) {
        final seq = ++clock;
        me.mergeEngine.applyOp(
          SyncOp(
            opId: 'a6_op_$seq',
            spaceId: me.space.spaceId,
            authorMemberId: author,
            deviceId: 'dev_$author',
            hlc: HlcTimestamp(
              physicalMs: 1765000000000 + seq,
              logicalCounter: 0,
              deviceId: 'dev_$author',
            ),
            type: type,
            entityId: id,
            payload: <String, Object?>{'albumId': album.albumId, ...data},
          ),
        );
      }

      apply(SyncOpType.photoUpsert, 'fav_shared', me.myMemberId, {
        'photoId': 'fav_shared',
      });
      apply(SyncOpType.dualHeartToggle, 'fav_shared', me.myMemberId, {
        'memberId': me.myMemberId,
        'liked': true,
      });
      apply(SyncOpType.dualHeartToggle, 'fav_shared', peer.myMemberId, {
        'memberId': peer.myMemberId,
        'liked': true,
      });
      await me.flushChanges();
      // 触发一次真实的交互通知以刷新 FavoritePhotoQuery 监听
      interactions.setFavorite('fav_shared', true);
      await tester.pumpAndSettle();

      expect(find.textContaining('跨相册共选出 1 张双方心动的照片'), findsOneWidget);
      expect(find.byKey(const Key('v124_mutual_offline_time_text')), findsOneWidget);
      expect(find.byKey(const Key('v124_mutual_open_postcard_btn')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('v124_mutual_open_postcard_btn')));
      await tester.pumpAndSettle();

      await _maybeCaptureLivePng(
        tester,
        boundaryKey,
        '02_live_a6_mutual_favorites_search.png',
      );

      // 5) 点击「进入明信片制作」直达既有 PostcardExportSheet（含 A7 明信片可见文字提示）
      await tester.tap(find.byKey(const Key('v124_mutual_open_postcard_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('postcard_share_visibility_notice')), findsOneWidget);
      Navigator.of(
        tester.element(find.byKey(const Key('postcard_share_visibility_notice'))),
      ).pop();
      await tester.pumpAndSettle();

      // 6) 隐藏（或撤权/解绑）后旧图、计数与明信片入口立即清空
      await me.hidePhotoForMeOnly(photoId: 'fav_shared');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_mutual_open_postcard_btn')), findsNothing);
      expect(find.text('在同一张照片上都点过心动，就会出现在这里'), findsOneWidget);

      await me.gracefulUnbind();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_mutual_unpaired_text')), findsOneWidget);
    });
  });

  group('A7 (H6) 真实 checkPrivatePhotos 预检：1/50/51 张、混合不支持、未知、撤权与明信片', () {
    testWidgets('覆盖 1 张支持、50 张支持、51 张超限、混合不支持、null 未知与撤权拦截', (
      tester,
    ) async {
      final theme = AdaptivePhotoTheme.fallbackLight;
      final baseTheme = AppTheme.buildTheme(isLight: true, pack: theme.pack);
      final boundaryKey = GlobalKey();
      if (_captureLiveScreenshots) {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
      }
      bool? lastChoice;
      bool authorized = true;
      List<String> activePaths = <String>[photoA];
      int activeMotionCount = 1;

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _captureLiveScreenshots
              ? baseTheme.copyWith(
                  textTheme: baseTheme.textTheme.apply(
                    fontFamily: 'PingFang SC',
                  ),
                )
              : baseTheme,
          builder: (_, child) => RepaintBoundary(key: boundaryKey, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => FilledButton(
                key: const Key('trigger_share_preview'),
                onPressed: () async {
                  lastChoice = await choosePrivatePhotoShare(
                    ctx,
                    filePaths: activePaths,
                    motionCount: activeMotionCount,
                    canPublish: () => authorized,
                  );
                },
                child: const Text('分享'),
              ),
            ),
          ),
        ),
      );

      // 1) 1 张支持 + 实况静图提示 -> 启用隐私分享
      nextPreflightFlags = const <bool>[true];
      await tester.tap(find.byKey(const Key('trigger_share_preview')));
      await tester.pumpAndSettle();
      expect(preflightCallCount, 1);
      expect(find.byKey(const Key('private_share_motion_still_notice')), findsOneWidget);
      expect(find.textContaining('预检通过：全部 1 张支持隐私副本'), findsOneWidget);
      await tester.tap(find.byKey(const Key('private_share_protected_btn')));
      await tester.pumpAndSettle();
      expect(lastChoice, isTrue);

      // 2) 50 张全部支持 -> 启用隐私分享
      activePaths = List<String>.generate(50, (i) => '/tmp/p_$i.jpg');
      activeMotionCount = 0;
      nextPreflightFlags = List<bool>.filled(50, true);
      await tester.tap(find.byKey(const Key('trigger_share_preview')));
      await tester.pumpAndSettle();
      expect(find.textContaining('预检通过：全部 50 张支持隐私副本'), findsOneWidget);
      await tester.tap(find.byKey(const Key('private_share_cancel_btn')));
      await tester.pumpAndSettle();
      expect(lastChoice, isNull);

      // 3) 51 张超限 -> 禁止调用预检并禁用外发
      final callsBefore51 = preflightCallCount;
      activePaths = List<String>.generate(51, (i) => '/tmp/p_$i.jpg');
      await tester.tap(find.byKey(const Key('trigger_share_preview')));
      await tester.pumpAndSettle();
      expect(preflightCallCount, callsBefore51);
      expect(find.textContaining('超出单次最多 50 张'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(
          find.byKey(const Key('private_share_protected_btn')),
        ).onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(
          find.byKey(const Key('private_share_original_btn')),
        ).onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('private_share_cancel_btn')));
      await tester.pumpAndSettle();

      // 4) 混合不支持 [true, false] -> 禁用隐私分享，绝不猜测 ICC/HEIC 原因，可返回重选或显式原图
      activePaths = <String>[photoA, photoB];
      activeMotionCount = 1;
      nextPreflightFlags = const <bool>[true, false];
      await tester.tap(find.byKey(const Key('trigger_share_preview')));
      await tester.pumpAndSettle();
      expect(find.textContaining('支持隐私副本 1 张 · 不支持 1 张'), findsOneWidget);
      expect(find.textContaining('ICC'), findsNothing);
      expect(find.textContaining('HEIC'), findsNothing);
      expect(
        tester.widget<FilledButton>(
          find.byKey(const Key('private_share_protected_btn')),
        ).onPressed,
        isNull,
      );
      await _maybeCaptureLivePng(
        tester,
        boundaryKey,
        '03_live_a7_share_preflight_mixed_unsupported.png',
      );
      await tester.tap(find.byKey(const Key('private_share_original_btn')));
      await tester.pumpAndSettle();
      expect(lastChoice, isFalse);

      // 5) 未知返回 null -> 禁用隐私分享
      nextPreflightFlags = null;
      await tester.tap(find.byKey(const Key('trigger_share_preview')));
      await tester.pumpAndSettle();
      expect(find.textContaining('当前无法确认所选照片是否支持隐私副本'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(
          find.byKey(const Key('private_share_protected_btn')),
        ).onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('private_share_cancel_btn')));
      await tester.pumpAndSettle();

      // 6) 撤权 (authorized = false) -> 隐私与原图全部禁用
      authorized = false;
      await tester.tap(find.byKey(const Key('trigger_share_preview')));
      await tester.pumpAndSettle();
      expect(find.textContaining('访问权限或共享状态已变化'), findsOneWidget);
      expect(
        tester.widget<FilledButton>(
          find.byKey(const Key('private_share_protected_btn')),
        ).onPressed,
        isNull,
      );
      expect(
        tester.widget<TextButton>(
          find.byKey(const Key('private_share_original_btn')),
        ).onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('private_share_cancel_btn')));
      await tester.pumpAndSettle();

      // 7) 明信片确认提示验收
      final lib = AlbumLibraryStore(useDetailedStorage: false);
      final inter = MemoryInteractionStore(useDetailedStorage: false);
      await lib.load();
      await inter.load();
      final alb = lib.createAlbum(
        title: '明信片测试',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'pc_1',
            assetPath: photoA,
            aspectHint: 'portrait',
            dateLabel: '2026.12.14',
            timeLabel: '12:00',
            caption: '原始备注不自动附带',
            location: '大理',
          ),
        ],
      );
      addTearDown(() {
        lib.dispose();
        inter.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: baseTheme,
          home: Scaffold(
            body: Builder(
              builder: (ctx) => FilledButton(
                key: const Key('open_pc'),
                onPressed: () => showPostcardExportSheet(
                  ctx,
                  entry: LibraryPhotoEntry(album: alb, photo: alb.photos.first),
                  libraryStore: lib,
                  interactionStore: inter,
                  theme: theme,
                ),
                child: const Text('明信片'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_pc')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('postcard_share_visibility_notice')), findsOneWidget);
      expect(find.textContaining('画面内文字仍可见，不自动附加原备注'), findsOneWidget);
    });
  });
}
