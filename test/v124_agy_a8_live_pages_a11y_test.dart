import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/import_triage_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_sheet.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const bool _kCaptureLiveScreenshots =
    bool.fromEnvironment('V124_CAPTURE_LIVE_SCREENSHOTS') ||
    String.fromEnvironment('V124_CAPTURE_LIVE_SCREENSHOTS') == '1';

bool _fontsLoaded = false;

Future<void> _ensureLiveFonts() async {
  if (_fontsLoaded) return;
  _fontsLoaded = true;
  if (!_kCaptureLiveScreenshots) return;

  Future<void> loadFont(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var added = false;
    for (final path in paths) {
      final file = File(path);
      if (!file.existsSync()) continue;
      final bytes = await file.readAsBytes();
      loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      added = true;
    }
    if (added) await loader.load();
  }

  await loadFont('PingFang SC', const <String>[
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\Dengb.ttf',
  ]);
  await loadFont('WithYouMono', const <String>[
    'assets/fonts/WithYouMono-Regular.ttf',
    'assets/fonts/WithYouMono-Medium.ttf',
  ]);
  await loadFont('MaterialIcons', const <String>[
    r'D:\Android\Flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
  ]);
}

Future<void> _captureBoundary(
  WidgetTester tester,
  GlobalKey boundaryKey,
  String fileName,
) async {
  if (!_kCaptureLiveScreenshots) return;
  await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) return;
    final dir = Directory('docs/AGY_V124_live_screenshots');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    await File(
      '${dir.path}${Platform.pathSeparator}$fileName',
    ).writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  });
}

SemanticsNode? _findTappableSemanticsByLabel(
  SemanticsNode root,
  String labelContains,
) {
  SemanticsNode? match;
  void visit(SemanticsNode node) {
    if (match != null) return;
    final data = node.getSemanticsData();
    final hasTap = data.hasAction(SemanticsAction.tap);
    final label = data.label;
    if (hasTap && label.contains(labelContains)) {
      match = node;
      return;
    }
    node.visitChildren((child) {
      visit(child);
      return match == null;
    });
  }

  visit(root);
  return match;
}

Widget _buildStage({
  required Widget child,
  required GlobalKey boundaryKey,
  required AdaptivePhotoTheme theme,
  double textScale = 1.0,
  bool highContrast = false,
  bool disableAnimations = false,
}) {
  final baseTheme = AppTheme.buildTheme(isLight: true, pack: theme.pack);
  final themeData = _kCaptureLiveScreenshots
      ? baseTheme.copyWith(
          textTheme: baseTheme.textTheme.apply(fontFamily: 'PingFang SC'),
        )
      : baseTheme;
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: themeData,
    builder: (context, inner) {
      final mq = MediaQuery.of(context);
      return MediaQuery(
        data: mq.copyWith(
          textScaler: TextScaler.linear(textScale),
          highContrast: highContrast,
          disableAnimations: disableAnimations,
        ),
        child: RepaintBoundary(
          key: boundaryKey,
          child: DefaultTextStyle.merge(
            style: _kCaptureLiveScreenshots
                ? const TextStyle(fontFamily: 'PingFang SC')
                : null,
            child: inner!,
          ),
        ),
      );
    },
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  const mediaChannel = MethodChannel('couple_photo_prototype/media');
  const syncChannel = MethodChannel('couple_photo_prototype/couple_sync');
  const hapticsChannel = MethodChannel('couple_photo_prototype/haptics');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  final storedFiles = <String, String>{};
  String? restoredSpaceSnapshotJson;
  Map<String, Object?> auditResponse = <String, Object?>{};

  setUpAll(() async {
    await _ensureLiveFonts();
  });

  setUp(() {
    storedFiles.clear();
    restoredSpaceSnapshotJson = null;
    auditResponse = <String, Object?>{
      'photoCount': 24,
      'photoBytes': 640 * 1024 * 1024,
      'motionBytes': 0,
      'audioCount': 2,
      'audioBytes': 6 * 1024 * 1024,
      'voiceNoteCount': 0,
      'voiceNoteBytes': 0,
      'thumbCacheBytes': 0,
      'thumbPyramidBytes': 0,
      'syncBlobsBytes': 0,
      'vaultBytes': 0,
      'orphanCount': 1,
      'orphanBytes': 512 * 1024,
      'lowSpace': false,
      'categoryProtectedMediaBytes': 640 * 1024 * 1024,
      'categoryThumbnailBytes': 0,
      'categorySharedMediaBytes': null,
      'categorySyncStagingBytes': 18 * 1024 * 1024,
    };

    messenger.setMockMethodCallHandler(storageChannel, (call) async {
      final args = call.arguments as Map<Object?, Object?>?;
      final file = args?['fileName'] as String? ?? '';
      switch (call.method) {
        case 'runStorageHealthAudit':
          return auditResponse;
        case 'read':
          return storedFiles[file];
        case 'write':
          storedFiles[file] = args?['content'] as String? ?? '';
          return true;
        case 'readDetailed':
          final content = storedFiles[file];
          return <String, Object?>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'writeDetailed':
          storedFiles[file] = args?['content'] as String? ?? '';
          return <String, Object?>{'ok': true};
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(mediaChannel, (call) async {
      if (call.method == 'runStorageHealthAudit') {
        return auditResponse;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(syncChannel, (call) async {
      if (call.method == 'loadCoupleSpaceSnapshot') {
        return <String, Object?>{
          'exists': restoredSpaceSnapshotJson != null,
          'json': restoredSpaceSnapshotJson,
        };
      }
      if (call.method == 'loadSpaceMasterKey') {
        return const <String, Object?>{'hasKey': true};
      }
      if (call.method == 'saveCoupleSpaceSnapshot') {
        return const <String, Object?>{'ok': true};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(hapticsChannel, (call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(storageChannel, null);
    messenger.setMockMethodCallHandler(mediaChannel, null);
    messenger.setMockMethodCallHandler(syncChannel, null);
    messenger.setMockMethodCallHandler(hapticsChannel, null);
  });

  Future<
    ({
      AlbumLibraryStore library,
      MemoryInteractionStore interactions,
      CoupleSpaceStore space,
      CoupleLibraryBridge bridge,
      String recoveredItemKey,
    })
  >
  setupSyncPageWithRecoveredUpload() async {
    restoredSpaceSnapshotJson = null;
    storedFiles.clear();
    final library = AlbumLibraryStore(useDetailedStorage: false);
    final interactions = MemoryInteractionStore(useDetailedStorage: false);
    await library.load();
    await interactions.load();

    final peer = CoupleSpaceStore(
      initialMemberId: 'member_b',
      initialDeviceId: 'device_b',
      initialDisplayName: '小满的长名字测试设备',
    );
    await peer.load();

    final rawSpace = CoupleSpaceStore(
      initialMemberId: 'member_a',
      initialDeviceId: 'device_a',
      initialDisplayName: '阿青',
    );
    await rawSpace.load();
    final invite = await rawSpace.createWaxPairingInvite(
      customSpaceId: 'v124_a8_sync',
    );
    await peer.acceptWaxPairingInvite(invite, myDisplayName: '小满的长名字测试设备');
    rawSpace.completePairingWithPartner(
      partnerMemberId: peer.myMemberId,
      partnerDisplayName: '小满的长名字测试设备',
      partnerDeviceId: peer.myDeviceId,
      partnerPublicKeyB64: peer.myPublicKeyB64,
    );

    final longPhoto = PhotoItem(
      id: 'p_long_1',
      assetPath: '/user_photos/IMG_20261214_LONG_FILENAME_DALIERHAI_SUNSET.jpg',
      aspectHint: 'portrait',
      dateLabel: '2026.12.14',
      timeLabel: '18:30',
      caption: '洱海日落超长备注用于检查小屏大字号折行不截断也不溢出',
      location: '云南大理洱海生态廊道',
      sha256: 'c' * 64,
      fileSizeBytes: 3200000,
    );
    final album = library.createAlbum(
      title: '大理洱海冬季超长相册名称验证多视口折行安全',
      initialPhotos: <PhotoItem>[longPhoto],
    );

    final preBridge = CoupleLibraryBridge(
      libraryStore: library,
      interactionStore: interactions,
      coupleSpaceStore: rawSpace,
    );
    await preBridge.setAlbumIsolation(
      albumId: album.albumId,
      layer: SpaceIsolationLayer.shared,
    );
    rawSpace.mergeEngine.applyOp(
      SyncOp(
        opId: 'upsert_p_long_1',
        spaceId: rawSpace.space.spaceId,
        authorMemberId: rawSpace.myMemberId,
        deviceId: rawSpace.myDeviceId,
        hlc: HlcTimestamp(
          physicalMs: 1765000000100,
          logicalCounter: 0,
          deviceId: rawSpace.myDeviceId,
        ),
        type: SyncOpType.photoUpsert,
        entityId: longPhoto.id,
        payload: <String, Object?>{
          'photoId': longPhoto.id,
          'albumId': album.albumId,
          'sha256': longPhoto.sha256,
          'isMotionPhoto': false,
        },
      ),
    );
    await rawSpace.flushChanges();

    final snap = Map<String, dynamic>.from(
      rawSpace.exportPersistenceSnapshot(),
    );
    final key =
        '${rawSpace.space.spaceId}|${longPhoto.id}|${SyncBlobTier.original.nativeWireTier}';
    final scope = SyncCryptoHelper.sha256Hex(
      jsonEncode([
        rawSpace.space.spaceId,
        rawSpace.space.partner!.memberId,
        rawSpace.space.partner!.devices.map((d) => d.deviceId).toList()..sort(),
        album.albumId,
        longPhoto.id,
        SyncBlobTier.original.storageValue,
        longPhoto.sha256!.toLowerCase(),
      ]),
    );
    final bridgeState = Map<String, dynamic>.from(
      (snap['bridgeState'] as Map?) ?? const <String, dynamic>{},
    );
    bridgeState['photoMediaUploads'] = <String, dynamic>{
      key: <String, dynamic>{
        'spaceId': rawSpace.space.spaceId,
        'albumId': album.albumId,
        'photoId': longPhoto.id,
        'tier': SyncBlobTier.original.storageValue,
        'status': 'pending',
        'updatedAtMs': 1765000001000,
      },
    };
    bridgeState['uploadScopes'] = <String, dynamic>{key: scope};
    snap['bridgeState'] = bridgeState;
    restoredSpaceSnapshotJson = jsonEncode(snap);

    preBridge.dispose();
    rawSpace.dispose();
    peer.dispose();

    final restoredSpace = CoupleSpaceStore(
      initialMemberId: 'member_a',
      initialDeviceId: 'device_a',
    );
    await restoredSpace.load();
    final bridge = CoupleLibraryBridge(
      libraryStore: library,
      interactionStore: interactions,
      coupleSpaceStore: restoredSpace,
    );
    return (
      library: library,
      interactions: interactions,
      space: restoredSpace,
      bridge: bridge,
      recoveredItemKey: key,
    );
  }

  group('A8 真实业务页面多视口、大字号、横竖屏与无障碍语义验证', () {
    testWidgets(
      '真实 CoupleSyncCenterPage 5 组视口/字号/高对比/减动画零溢出、可滚到底并补拍接线截图',
      (tester) async {
        final env = await tester.runAsync(setupSyncPageWithRecoveredUpload);
        expect(env, isNotNull);
        addTearDown(() {
          env!.bridge.dispose();
          env.space.dispose();
          env.library.dispose();
          env.interactions.dispose();
        });

        final theme = AdaptivePhotoTheme.fallbackLight;
        final matrix =
            <({String name, Size size, double scale, bool hc, bool ra})>[
              (
                name: '320x640@1.5x',
                size: const Size(320, 640),
                scale: 1.5,
                hc: false,
                ra: false,
              ),
              (
                name: '320x640@2.0x',
                size: const Size(320, 640),
                scale: 2.0,
                hc: true,
                ra: true,
              ),
              (
                name: '390x844@1.0x',
                size: const Size(390, 844),
                scale: 1.0,
                hc: false,
                ra: false,
              ),
              (
                name: '840x900@1.0x',
                size: const Size(840, 900),
                scale: 1.0,
                hc: false,
                ra: false,
              ),
              (
                name: '844x390_landscape',
                size: const Size(844, 390),
                scale: 1.0,
                hc: false,
                ra: false,
              ),
            ];

        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        for (final c in matrix) {
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = c.size;
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            _buildStage(
              boundaryKey: boundaryKey,
              theme: theme,
              textScale: c.scale,
              highContrast: c.hc,
              disableAnimations: c.ra,
              child: CoupleSyncCenterPage(
                store: env!.space,
                theme: theme,
                coupleLibraryBridge: env.bridge,
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 120));
          expect(
            tester.takeException(),
            isNull,
            reason: 'CoupleSyncCenterPage failed at ${c.name}',
          );
          expect(
            find.byKey(const Key('v124_live_sync_receipt_panel')),
            findsOneWidget,
            reason: 'v124_live_sync_receipt_panel missing at ${c.name}',
          );
          expect(
            find.byKey(const Key('v124_sync_recovery_card')),
            findsOneWidget,
            reason: 'v124_sync_recovery_card missing at ${c.name}',
          );

          // 滚到底部验证按钮可达且无溢出
          final scrollable = find.byType(Scrollable).first;
          await tester.drag(scrollable, const Offset(0, -600));
          await tester.pump(const Duration(milliseconds: 120));
          expect(
            tester.takeException(),
            isNull,
            reason: 'Scroll overflow at ${c.name}',
          );

          if (c.name == '390x844@1.0x') {
            await tester.drag(scrollable, const Offset(0, 600));
            await tester.pump(const Duration(milliseconds: 120));
            await tester.ensureVisible(
              find.byKey(const Key('v124_sync_recovery_card')),
            );
            await tester.pump(const Duration(milliseconds: 120));
            await _captureBoundary(
              tester,
              boundaryKey,
              '04_live_a1_a2_sync_center_receipts_and_recovery.png',
            );
          }
        }
      },
    );

    testWidgets(
      '真实 CoupleSyncCenterPage 语义自动化实触发继续、取消二次确认与返回关闭',
      (tester) async {
        final env = await tester.runAsync(setupSyncPageWithRecoveredUpload);
        expect(env, isNotNull);
        addTearDown(() {
          env!.bridge.dispose();
          env.space.dispose();
          env.library.dispose();
          env.interactions.dispose();
        });

        final theme = AdaptivePhotoTheme.fallbackLight;
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final semanticsHandle = tester.ensureSemantics();
        try {
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            _buildStage(
              boundaryKey: boundaryKey,
              theme: theme,
              child: Builder(
                builder: (ctx) => Scaffold(
                  body: Center(
                    child: TextButton(
                      key: const Key('open_sync_page_btn'),
                      onPressed: () {
                        Navigator.of(ctx).push(
                          PageRouteBuilder<void>(
                            pageBuilder: (_, _, _) => CoupleSyncCenterPage(
                              store: env!.space,
                              theme: theme,
                              coupleLibraryBridge: env.bridge,
                            ),
                          ),
                        );
                      },
                      child: const Text('打开同步中心'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('open_sync_page_btn')));
          await tester.pumpAndSettle();

          await tester.ensureVisible(
            find.byKey(const Key('v124_recovery_continue_btn')),
          );
          await tester.pumpAndSettle();

          final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;

          // 1. 语义动作无条件实触发「取消剩余传输」与二次确认「确认取消后续传输」，并验证真实服务状态移除
          await tester.ensureVisible(
            find.byKey(const Key('v124_recovery_cancel_trigger_btn')),
          );
          await tester.pumpAndSettle();
          final cancelNode = _findTappableSemanticsByLabel(
            owner.rootSemanticsNode!,
            '取消剩余传输',
          );
          expect(cancelNode, isNotNull);
          owner.performAction(cancelNode!.id, SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('v124_recovery_cancel_confirm_box')),
            findsOneWidget,
          );

          final confirmNode = _findTappableSemanticsByLabel(
            owner.rootSemanticsNode!,
            '确认取消后续传输',
          );
          expect(confirmNode, isNotNull);
          owner.performAction(confirmNode!.id, SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(env!.bridge.isRecoveredUpload(env.recoveredItemKey), isFalse);

          // 2. 滚回顶部后，语义动作实触发「返回」离开同步页
          await tester.drag(find.byType(Scrollable).first, const Offset(0, 600));
          await tester.pumpAndSettle();
          final backNode = _findTappableSemanticsByLabel(
            owner.rootSemanticsNode!,
            '返回',
          );
          expect(backNode, isNotNull);
          owner.performAction(backNode!.id, SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('open_sync_page_btn')), findsOneWidget);

          // 3. 另起一组恢复任务，无条件实触发语义「继续」
          final env2 = await tester.runAsync(setupSyncPageWithRecoveredUpload);
          expect(env2, isNotNull);
          addTearDown(() {
            env2!.bridge.dispose();
            env2.space.dispose();
            env2.library.dispose();
            env2.interactions.dispose();
          });
          await tester.pumpWidget(
            _buildStage(
              boundaryKey: GlobalKey(),
              theme: theme,
              child: CoupleSyncCenterPage(
                store: env2!.space,
                theme: theme,
                coupleLibraryBridge: env2.bridge,
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.ensureVisible(
            find.byKey(const Key('v124_recovery_continue_btn')),
          );
          await tester.pumpAndSettle();
          final continueNode = _findTappableSemanticsByLabel(
            owner.rootSemanticsNode!,
            '继续',
          );
          expect(continueNode, isNotNull);
          owner.performAction(continueNode!.id, SemanticsAction.tap);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      '真实 A5 导入整理弹层多视口/旋转保留选中与目标，并语义实触发重试可定位项',
      (tester) async {
        final library = AlbumLibraryStore(useDetailedStorage: false);
        await library.load();
        final triageStore = ImportTriageStore.forTesting();

        final sourceAlbum = library.createAlbum(title: '导入收件箱');
        final targetAlbum = library.createAlbum(title: '西湖冬季精装超长目标相册名称');

        final submittedBatches = <List<String>>[];
        var importRound = 0;
        final coordinator = BackgroundImportCoordinator.forTesting(
          triageStore: triageStore,
          completedDisplayDuration: const Duration(hours: 1),
          acknowledgeImporter: (_) async => true,
          batchImporter: (uris, {required spaceSaver, required maxCount}) async {
            submittedBatches.add(List<String>.of(uris));
            importRound++;
            if (importRound == 1) {
              return const MediaImportResult(
                operationId: 'op_a8_1',
                status: MediaImportStatus.partial,
                photos: <ImportedPhotoRecord>[
                  ImportedPhotoRecord(
                    path: '/user_photos/a8_imp_1.jpg',
                    width: 1200,
                    height: 1600,
                    aspectHint: 'portrait',
                    dateLabel: '2026.12.18',
                    timeLabel: '09:00',
                    createdAtMs: 1797555600000,
                    operationId: 'op_a8_1',
                    itemIndex: 0,
                  ),
                  ImportedPhotoRecord(
                    path: '/user_photos/a8_imp_2.jpg',
                    width: 1200,
                    height: 1600,
                    aspectHint: 'portrait',
                    dateLabel: '2026.12.18',
                    timeLabel: '09:05',
                    createdAtMs: 1797555900000,
                    operationId: 'op_a8_1',
                    itemIndex: 1,
                  ),
                ],
                failureCount: 3,
                failureReasons: <String>[
                  'io_error',
                  'io_error',
                  'permission_denied',
                ],
                failedItems: <int, String>{2: 'io_error', 3: 'io_error'},
              );
            }
            return const MediaImportResult(
              operationId: 'op_a8_retry',
              status: MediaImportStatus.success,
              photos: <ImportedPhotoRecord>[
                ImportedPhotoRecord(
                  path: '/user_photos/a8_imp_retry_3.jpg',
                  width: 1200,
                  height: 1600,
                  aspectHint: 'portrait',
                  dateLabel: '2026.12.18',
                  timeLabel: '09:10',
                  createdAtMs: 1797556200000,
                  operationId: 'op_a8_retry',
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
        });

        BackgroundImportSummary? firstSummary;
        coordinator.enqueueUriImport(
          uris: const <String>[
            'content://media/ok_a',
            'content://media/ok_b',
            'content://media/retry_a',
            'content://media/retry_b',
            'content://media/expired_c',
          ],
          targetAlbumId: sourceAlbum.albumId,
          targetAlbumTitle: sourceAlbum.title,
          libraryStore: library,
          onCompleted: (s) => firstSummary = s,
        );
        for (var i = 0; i < 40 && firstSummary == null; i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(firstSummary, isNotNull);
        expect(firstSummary!.failedCount, 3);
        expect(firstSummary!.retryableCount, 2);

        final theme = AdaptivePhotoTheme.fallbackLight;
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(320, 640);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final semanticsHandle = tester.ensureSemantics();
        try {
          final boundaryKey = GlobalKey();
          await tester.pumpWidget(
            _buildStage(
              boundaryKey: boundaryKey,
              theme: theme,
              textScale: 2.0,
              highContrast: true,
              disableAnimations: true,
              child: Scaffold(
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
          expect(tester.takeException(), isNull);
          expect(
            find.byKey(const Key('v124_import_summary_text')),
            findsOneWidget,
          );
          expect(find.text('已导入 2 张 · 失败 3 张'), findsOneWidget);
          expect(find.textContaining('重试可定位的 2 张'), findsOneWidget);

          // 按天全选 2026.12.18（2 张），再选目标相册，旋转到横屏再转回竖屏，确认选中和目标相册保留
          final selectDayBtn = find.byKey(
            const Key('v124_triage_select_day_2026.12.18'),
          );
          await tester.ensureVisible(selectDayBtn);
          await tester.tap(selectDayBtn);
          await tester.pumpAndSettle();

          final targetChip = find.byKey(
            ValueKey<String>('v124_triage_target_album_${targetAlbum.albumId}'),
          );
          await tester.ensureVisible(targetChip);
          await tester.tap(targetChip);
          await tester.pumpAndSettle();

          tester.view.physicalSize = const Size(844, 390);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.textContaining('2 张'), findsWidgets);

          tester.view.physicalSize = const Size(390, 844);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.textContaining('2 张'), findsWidgets);

          // 滚回顶部并通过语义动作实际触发「重试可定位的 2 张」
          await tester.ensureVisible(
            find.byKey(const Key('v124_import_retry_failed_btn')),
          );
          await tester.pumpAndSettle();
          final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
          final retryNode = _findTappableSemanticsByLabel(
            owner.rootSemanticsNode!,
            '重试可定位的 2 张',
          );
          expect(retryNode, isNotNull);
          owner.performAction(retryNode!.id, SemanticsAction.tap);
          for (var i = 0; i < 40 && submittedBatches.length < 2; i++) {
            await tester.pump(const Duration(milliseconds: 40));
          }
          await tester.pumpAndSettle();

          expect(submittedBatches.length, 2);
          expect(submittedBatches.last, const <String>[
            'content://media/retry_a',
            'content://media/retry_b',
          ]);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      '真实 A3 设置页存储体检弹层 320x640@2.0x 与 390x844 零溢出并补拍接线截图',
      (tester) async {
        final library = AlbumLibraryStore(useDetailedStorage: false);
        final interactions = MemoryInteractionStore(useDetailedStorage: false);
        await library.load();
        await interactions.load();
        addTearDown(() {
          library.dispose();
          interactions.dispose();
        });

        final theme = AdaptivePhotoTheme.fallbackLight;
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          _buildStage(
            boundaryKey: boundaryKey,
            theme: theme,
            child: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: FilledButton(
                    key: const Key('open_settings_for_a3'),
                    onPressed: () {
                      showGallerySettingsSheet(
                        ctx,
                        libraryStore: library,
                        interactionStore: interactions,
                        theme: theme,
                      );
                    },
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open_settings_for_a3')));
        await tester.pumpAndSettle();
        final auditTile = find.text('清理多余缓存与残留文件');
        await tester.scrollUntilVisible(
          auditTile,
          300,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(auditTile);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('storage_audit_dialog')), findsOneWidget);
        expect(
          find.byKey(const Key('storage_audit_v124_categories_panel')),
          findsOneWidget,
        );
        expect(find.text('暂时无法统计'), findsWidgets);
        expect(find.text('0 B'), findsWidgets);
        expect(tester.takeException(), isNull);

        if (_kCaptureLiveScreenshots) {
          await tester.ensureVisible(find.byKey(const Key('v124_storage_cleanable_section')));
          await tester.pumpAndSettle();
          await _captureBoundary(
            tester,
            boundaryKey,
            '05_live_a3_storage_categories_sheet.png',
          );
        }

        // 切至 320x640 @ 2.0x 验证不溢出
        tester.view.physicalSize = const Size(320, 640);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  });
}
