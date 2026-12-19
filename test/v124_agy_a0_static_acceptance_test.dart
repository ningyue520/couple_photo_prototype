import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_panel.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_mutual_favorites_and_share_panel.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_storage_cleanup_panel.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_sync_receipt_panel.dart';

final bool _captureScreenshots =
    Platform.environment['V124_CAPTURE_SCREENSHOTS'] == '1';

bool _fontsLoadedForCapture = false;

Future<void> _ensureFontsLoadedForCapture() async {
  if (!_captureScreenshots || _fontsLoadedForCapture) return;
  _fontsLoadedForCapture = true;

  Future<void> loadFontIfExists(String family, List<String> paths) async {
    final existing = <File>[];
    for (final path in paths) {
      final file = File(path);
      if (file.existsSync()) {
        existing.add(file);
      }
    }
    if (existing.isEmpty) return;
    final loader = FontLoader(family);
    for (final file in existing) {
      final bytes = await file.readAsBytes();
      loader.addFont(
        Future<ByteData>.value(ByteData.sublistView(Uint8List.fromList(bytes))),
      );
    }
    await loader.load();
  }

  await loadFontIfExists('WithYouMono', const <String>[
    'assets/fonts/WithYouMono-Regular.ttf',
    'assets/fonts/WithYouMono-Medium.ttf',
    'assets/fonts/WithYouMono-SemiBold.ttf',
  ]);
  await loadFontIfExists('PingFang SC', const <String>[
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\Dengb.ttf',
  ]);
  await loadFontIfExists('Noto Sans SC', const <String>[
    r'C:\Windows\Fonts\Deng.ttf',
    r'C:\Windows\Fonts\Dengb.ttf',
  ]);
  await loadFontIfExists('MaterialIcons', const <String>[
    r'D:\Android\Flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
  ]);
}

Future<void> _setViewport(
  WidgetTester tester,
  Size logicalSize, {
  double dpr = 2.0,
}) async {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = Size(
    logicalSize.width * dpr,
    logicalSize.height * dpr,
  );
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _wrapHarness({
  required AdaptivePhotoTheme theme,
  required Widget child,
  required Key boundaryKey,
  double textScale = 1.0,
  bool highContrast = false,
  bool disableAnimations = false,
  Size? viewportSize,
}) {
  final baseTheme = AppTheme.buildTheme(isLight: theme.isLight, pack: theme.pack);
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: _captureScreenshots
        ? baseTheme.copyWith(
            textTheme: baseTheme.textTheme.apply(fontFamily: 'PingFang SC'),
          )
        : baseTheme,
    home: Builder(
      builder: (context) {
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            textScaler: TextScaler.linear(textScale),
            highContrast: highContrast,
            disableAnimations: disableAnimations,
            size: viewportSize ?? mq.size,
          ),
          child: DefaultTextStyle.merge(
            style: _captureScreenshots
                ? const TextStyle(fontFamily: 'PingFang SC')
                : const TextStyle(),
            child: RepaintBoundary(
              key: boundaryKey,
              child: Scaffold(
                backgroundColor: theme.canvasBase,
                body: SafeArea(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

Future<void> _maybeCapturePng(
  WidgetTester tester,
  Key boundaryKey,
  String fileName,
) async {
  if (!_captureScreenshots) return;
  await tester.pumpAndSettle();
  await tester.runAsync(() async {
    final boundary =
        tester.renderObject(find.byKey(boundaryKey)) as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 2.0);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    if (byteData == null) return;
    final dir = Directory('docs/AGY_V124_screenshots');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    await file.writeAsBytes(byteData.buffer.asUint8List(), flush: true);
  });
}

SemanticsNode? _findTappableSemanticsByLabel(WidgetTester tester, String label) {
  final root =
      tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode;
  if (root == null) return null;
  SemanticsNode? match;
  bool visit(SemanticsNode node) {
    final data = node.getSemanticsData();
    if (data.label == label && data.hasAction(SemanticsAction.tap)) {
      match = node;
      return false;
    }
    node.visitChildren(visit);
    return match == null;
  }

  visit(root);
  return match;
}

void _performSemanticTap(WidgetTester tester, SemanticsNode node) {
  tester.binding.renderViews.first.owner!.semanticsOwner!.performAction(
    node.id,
    SemanticsAction.tap,
  );
}

V124SyncReceiptViewData _fixturePartialLiveReceipt() {
  return const V124SyncReceiptViewData(
    state: V124SyncBatchState.partialConfirmed,
    connectionLine: '已连接同一局域网 · 等待补传 1 段实况视频',
    nextStepHint: '92 张静图与 7 张完整实况已确认保存，可直接只补传缺失的实况视频。',
    batchSummaryLine: '对方已保存 99/100 张 · 1 张缺实况视频',
    confirmedPhotoCount: 99,
    totalPhotoCount: 100,
    missingMotionCount: 1,
    isRealtimeConnected: true,
    canQueryPeer: true,
    canSupplementMissing: true,
    supplementLabel: '补传视频',
    albums: <V124SyncAlbumGroupView>[
      V124SyncAlbumGroupView(
        albumId: 'trip_dali',
        albumTitle: '大理海边旅行（共享相册）',
        confirmedPhotoCount: 99,
        totalPhotoCount: 100,
        photos: <V124SyncPhotoView>[
          V124SyncPhotoView(
            photoId: 'p_live_08',
            displayName: 'IMG_20261215_洱海日落实况_超长文件名校验_0008.JPG',
            statusSummary: '原图已保存，实况视频待确认',
            components: <V124SyncComponentView>[
              V124SyncComponentView(
                id: 'c_orig_08',
                kind: V124SyncComponentKind.original,
                status: V124SyncComponentStatus.peerConfirmed,
                totalBytes: 4200000,
                confirmedTimeLabel: '14:18',
              ),
              V124SyncComponentView(
                id: 'c_motion_08',
                kind: V124SyncComponentKind.motion,
                status: V124SyncComponentStatus.missingOnPeer,
                totalBytes: 8600000,
                canSupplement: true,
              ),
              V124SyncComponentView(
                id: 'c_voice_08',
                kind: V124SyncComponentKind.voiceNote,
                status: V124SyncComponentStatus.peerConfirmed,
                totalBytes: 512000,
                confirmedTimeLabel: '14:18',
              ),
            ],
          ),
          V124SyncPhotoView(
            photoId: 'p_still_09',
            displayName: 'IMG_20261215_海鸥咖啡馆.JPG',
            statusSummary: '对方已保存',
            stillOnlyNote: '仅发送静图',
            components: <V124SyncComponentView>[
              V124SyncComponentView(
                id: 'c_orig_09',
                kind: V124SyncComponentKind.original,
                status: V124SyncComponentStatus.peerConfirmed,
                totalBytes: 3100000,
                confirmedTimeLabel: '14:17',
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

V124SyncRecoveryViewData _fixtureInterruptedRecovery({
  String taskKey = 'upload_trip_dali_p_live_08_motion',
  V124RecoveryState state = V124RecoveryState.resumable,
  bool inFlight = false,
}) {
  return V124SyncRecoveryViewData(
    taskKey: taskKey,
    state: state,
    remainingPhotoCount: 1,
    headline: '上次还有 1 张未完成',
    detail: state == V124RecoveryState.restartRequired
        ? '对方临时文件已清理，需从头发送该视频。'
        : '重新验证原配对与内容前缀后即可继续传输。',
    isActionInFlight: inFlight,
    canContinue: state == V124RecoveryState.resumable,
    canRestartFromZero: state == V124RecoveryState.restartRequired,
    canCancel: true,
  );
}

V124StorageCleanupViewData _fixtureStorageReady() {
  return const V124StorageCleanupViewData(
    state: V124StorageAuditState.ready,
    estimatedCleanableBytes: 320 * 1024 * 1024,
    lowSpaceWarning: true,
    trashKnownBytes: 64 * 1024 * 1024,
    cleanableItems: <V124StorageCategoryItem>[
      V124StorageCategoryItem(
        id: 'thumbs',
        title: '可重建缩略图缓存',
        description: '浏览时按需重新生成，不影响原图与画质',
        isCleanableGroup: true,
        canClean: true,
        knownBytes: 240 * 1024 * 1024,
        selected: true,
      ),
      V124StorageCategoryItem(
        id: 'stale_temp',
        title: '无任务引用的失效临时片段',
        description: '已过期且不属于任何待恢复传输的临时缓存',
        isCleanableGroup: true,
        canClean: true,
        knownBytes: 80 * 1024 * 1024,
        selected: true,
      ),
    ],
    protectedItems: <V124StorageCategoryItem>[
      V124StorageCategoryItem(
        id: 'originals',
        title: '本地原件与留声',
        description: '你的原始照片、实况视频与明信片留声',
        isCleanableGroup: false,
        canClean: false,
        knownBytes: 4200 * 1024 * 1024,
      ),
      V124StorageCategoryItem(
        id: 'shared_orig',
        title: '已下载的共享原图',
        description: '从伴侣同步到本地的高清原图副本',
        isCleanableGroup: false,
        canClean: false,
        knownBytes: 860 * 1024 * 1024,
      ),
      V124StorageCategoryItem(
        id: 'active_sync',
        title: '活动传输暂存与暗室',
        description: '进行中任务与隐私暗室文件严格排除在清理外',
        isCleanableGroup: false,
        canClean: false,
        knownBytes: 128 * 1024 * 1024,
      ),
    ],
  );
}

V124ImportReportViewData _fixtureImportReport300() {
  return const V124ImportReportViewData(
    taskId: 'fixture_trip_300',
    selectedCount: 300,
    importedCount: 280,
    skippedCount: 15,
    failedCount: 5,
    retryableCount: 2,
    canRetryTask: true,
    alreadyAssignedToAlbum: false,
    failureItems: <V124ImportFailureItem>[
      V124ImportFailureItem(
        itemId: 'f1',
        displayName: 'IMG_20261214_海边大风_0112.HEIC',
        reason: V124ImportFailureReason.fileUnreadable,
        detailText: '原文件读取中断',
      ),
      V124ImportFailureItem(
        itemId: 'f2',
        displayName: 'IMG_20261214_夜景烟花_0248.JPG',
        reason: V124ImportFailureReason.diskFull,
        detailText: '本机可用空间不足',
      ),
    ],
  );
}

V124TriageBatchViewData _fixtureTriageBatch() {
  final visible26 = List<String>.generate(26, (i) => 'trip_vis_${i + 1}');
  final hidden6 = List<String>.generate(6, (i) => 'trip_hid_${i + 1}');
  return V124TriageBatchViewData(
    status: V124TriageBatchStatus.active,
    batchTitle: '整理这次导入（旅行 280 张）',
    totalInBatch: 280,
    completedInBatch: 96,
    totalSelectedCount: 32,
    hiddenSelectedCount: 6,
    selectedPhotoIds: <String>{...visible26, ...hidden6},
    visibleSelectedPhotoIds: visible26.toSet(),
    canUndoLastMark: true,
    dateGroups: const <V124TriageDateGroup>[
      V124TriageDateGroup(
        dateKey: '2026-12-14',
        dateTitle: '2026.12.14 · 星期一',
        visibleCount: 26,
        selectedCount: 26,
        doneCount: 0,
      ),
      V124TriageDateGroup(
        dateKey: '2026-12-15',
        dateTitle: '2026.12.15 · 星期二',
        visibleCount: 44,
        selectedCount: 0,
        doneCount: 0,
      ),
    ],
    assignPreview: V124AlbumAssignImpactPreview(
      targetAlbumId: 'album_dali',
      targetAlbumTitle: '大理海边旅行',
      selectedPhotoCount: 26,
      includedPhotoIds: visible26,
      excludedHiddenPhotoIds: hidden6,
      onlyVisibleMode: true,
      isSharedAlbum: true,
      newVisiblePartnerId: 'partner_xiaoman',
      newVisiblePartnerLabel: '小满',
      newlySharedPhotoCount: 26,
      canVerifySharingScope: true,
    ),
  );
}

void main() {
  setUpAll(() async {
    await _ensureFontsLoadedForCapture();
  });

  group('V12.4 A0 固定样例状态与交互验收（H1–H6）', () {
    testWidgets('H1/H2：99/100 缺实况视频分层展开、恢复继续/重发、取消确认及撤权无泄露', (
      tester,
    ) async {
      await _setViewport(tester, const Size(390, 844));
      final boundaryKey = GlobalKey();
      var supplementTapped = 0;
      var compSupplementTapped = 0;
      var continueTapped = 0;
      var cancelConfirmed = 0;

      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: V124SyncReceiptPanel(
            theme: AdaptivePhotoTheme.fallbackLight,
            receipt: _fixturePartialLiveReceipt(),
            recovery: _fixtureInterruptedRecovery(),
            initiallyExpandedAlbumIds: const <String>{'trip_dali'},
            initiallyExpandedPhotoIds: const <String>{'p_live_08'},
            onQueryPeer: () {},
            onSupplementMissing: () => supplementTapped++,
            onSupplementComponent: (_) => compSupplementTapped++,
            onContinueRecovery: () => continueTapped++,
            onCancelRecovery: () => cancelConfirmed++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('对方已保存 99/100 张 · 1 张缺实况视频'), findsOneWidget);
      expect(find.text('上次还有 1 张未完成'), findsOneWidget);
      expect(find.text('停止后续传输，已发送的内容不会被收回。'), findsOneWidget);
      expect(find.text('高清原图'), findsOneWidget);
      expect(find.text('实况视频'), findsOneWidget);
      expect(find.text('独立留声'), findsOneWidget);

      await _maybeCapturePng(
        tester,
        boundaryKey,
        '01_a1_a2_sync_receipt_recovery_light.png',
      );

      await tester.tap(find.byKey(const Key('v124_sync_supplement_btn')));
      await tester.tap(
        find.byKey(const ValueKey<String>('v124_sync_comp_supplement_c_motion_08')),
      );
      await tester.tap(find.byKey(const Key('v124_recovery_continue_btn')));
      expect(supplementTapped, 1);
      expect(compSupplementTapped, 1);
      expect(continueTapped, 1);

      // 点击取消触发二次确认，检查文案并触发确认
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_trigger_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsOneWidget);
      expect(find.textContaining('已发送的内容不会从对方设备移除'), findsOneWidget);
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_confirm_btn')));
      await tester.pumpAndSettle();
      expect(cancelConfirmed, 1);

      // 切换为旧端不支持确认：严禁出现补传或循环重发按钮
      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: const V124SyncReceiptPanel(
            theme: AdaptivePhotoTheme.fallbackLight,
            receipt: V124SyncReceiptViewData(
              state: V124SyncBatchState.peerUnsupported,
              connectionLine: '已发送完成 · 对方版本较旧',
              nextStepHint: '对方版本暂时无法确认保存，已按兼容方式发送。',
              batchSummaryLine: '已发送 100/100 个文件 · 对方版本无法确认保存',
              canQueryPeer: false,
              canSupplementMissing: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('对方版本暂时无法确认保存'), findsOneWidget);
      expect(find.byKey(const Key('v124_sync_supplement_btn')), findsNothing);

      // 切换为撤权状态：严禁残留旧相册名、旧文件名、旧数量
      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: V124SyncReceiptPanel(
            theme: AdaptivePhotoTheme.fallbackLight,
            receipt: const V124SyncReceiptViewData(
              state: V124SyncBatchState.revoked,
              connectionLine: '已失效',
              nextStepHint: '',
              batchSummaryLine: '99/100',
            ),
            recovery: _fixtureInterruptedRecovery(
              state: V124RecoveryState.revoked,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_sync_revoked_card')), findsOneWidget);
      expect(find.textContaining('大理海边旅行'), findsNothing);
      expect(find.textContaining('洱海日落实况'), findsNothing);
      expect(find.textContaining('99/100'), findsNothing);
    });

    testWidgets('H2 防连点与“需从头发送该视频”状态区分', (tester) async {
      await _setViewport(tester, const Size(390, 844));
      final boundaryKey = GlobalKey();
      var restartTapped = 0;

      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: V124SyncReceiptPanel(
            theme: AdaptivePhotoTheme.fallbackLight,
            receipt: const V124SyncReceiptViewData(
              state: V124SyncBatchState.waitingPeerDownload,
              connectionLine: '等待对方下载原图',
              nextStepHint: '尚未收到对方原图下载请求，不会显示为传输失败。',
              batchSummaryLine: '等待对方下载原图（1 张待续）',
            ),
            recovery: _fixtureInterruptedRecovery(
              state: V124RecoveryState.restartRequired,
              inFlight: true,
            ),
            onRestartRecovery: () => restartTapped++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('等待对方下载原图'), findsOneWidget);
      expect(find.textContaining('需从头发送该视频'), findsOneWidget);
      // inFlight 为 true 时防连点
      await tester.tap(find.byKey(const Key('v124_recovery_restart_btn')));
      expect(restartTapped, 0);
    });

    testWidgets('H3：预计清理 320 MB、受保护分组、未知统计禁清理及清理结果跳过说明', (
      tester,
    ) async {
      await _setViewport(tester, const Size(390, 844));
      final boundaryKey = GlobalKey();
      var cleanTapped = 0;

      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackDark,
          boundaryKey: boundaryKey,
          child: V124StorageCleanupPanel(
            theme: AdaptivePhotoTheme.fallbackDark,
            data: _fixtureStorageReady(),
            onToggleCategory: (_) {},
            onStartClean: () => cleanTapped++,
            onClose: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('预计可清理 320 MB'), findsOneWidget);
      expect(find.text('可安全清理'), findsOneWidget);
      expect(find.text('受保护范围（不参与清理）'), findsOneWidget);
      expect(find.text('回收站（单独列示）'), findsOneWidget);

      await _maybeCapturePng(
        tester,
        boundaryKey,
        '02_a3_storage_safe_cleanup_dark.png',
      );

      await tester.tap(find.byKey(const Key('v124_storage_clean_btn')));
      expect(cleanTapped, 1);

      // 未知统计：显示“暂时无法统计”，禁止显示 0 B 且禁用清理按钮
      cleanTapped = 0;
      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackDark,
          boundaryKey: boundaryKey,
          child: V124StorageCleanupPanel(
            theme: AdaptivePhotoTheme.fallbackDark,
            data: const V124StorageCleanupViewData(
              state: V124StorageAuditState.unknownStats,
              cleanableItems: <V124StorageCategoryItem>[
                V124StorageCategoryItem(
                  id: 'thumbs',
                  title: '可重建缩略图缓存',
                  description: '目录权限检查中',
                  isCleanableGroup: true,
                  canClean: false,
                  knownBytes: null,
                  unavailableReason: '暂时无法证实引用安全，已关闭清理',
                ),
              ],
            ),
            onStartClean: () => cleanTapped++,
            onRetryAudit: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂时无法统计'), findsWidgets);
      expect(find.text('0 B'), findsNothing);
      await tester.tap(find.byKey(const Key('v124_storage_clean_btn')));
      expect(cleanTapped, 0);

      // 清理结果态：对比实际释放与跳过原因
      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackDark,
          boundaryKey: boundaryKey,
          child: const V124StorageCleanupPanel(
            theme: AdaptivePhotoTheme.fallbackDark,
            data: V124StorageCleanupViewData(
              state: V124StorageAuditState.cleanedResult,
              outcome: V124StorageCleanupOutcome(
                actualReclaimedBytes: 290 * 1024 * 1024,
                cleanedFileCount: 42,
                skippedCount: 3,
                failedCount: 0,
                skipReasons: <String>['3 项临时文件正被明信片导出或传输占用，已保留'],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('实际释放 290 MB'), findsOneWidget);
      expect(find.textContaining('跳过 3 项'), findsOneWidget);
      expect(find.textContaining('明信片导出或传输占用'), findsOneWidget);
    });

    testWidgets('H4：300 张导入报告守恒、失败重试、按天全选与共享归册影响预览', (
      tester,
    ) async {
      await _setViewport(tester, const Size(390, 844));
      final boundaryKey = GlobalKey();
      final report = _fixtureImportReport300();
      expect(report.isCountConserved, isTrue);

      var retryFailedTapped = 0;
      String? toggledDay;
      var assignConfirmed = 0;

      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: V124ImportTriagePanel(
            theme: AdaptivePhotoTheme.fallbackLight,
            importReport: report,
            triageBatch: _fixtureTriageBatch(),
            initiallyShowFailures: true,
            onRetryFailedOnly: () => retryFailedTapped++,
            onStartOrganize: () {},
            onToggleDateSelectAll: (day) => toggledDay = day,
            onMarkDateDone: (_) {},
            onUndoMarkDone: () {},
            onConfirmAssignAlbum: () => assignConfirmed++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('已导入 280 张 · 跳过 15 张 · 失败 5 张'), findsOneWidget);
      expect(find.text('重试可定位的 2 张'), findsOneWidget);
      expect(find.textContaining('其中 6 张在当前筛选下已隐藏'), findsOneWidget);
      expect(find.textContaining('已排除当前筛选隐藏的 6 张'), findsOneWidget);
      expect(find.textContaining('新增对「小满」可见'), findsOneWidget);

      await _maybeCapturePng(
        tester,
        boundaryKey,
        '03_a5_import_report_triage_light.png',
      );

      await tester.tap(find.byKey(const Key('v124_import_retry_failed_btn')));
      expect(retryFailedTapped, 1);

      await tester.ensureVisible(
        find.byKey(const ValueKey<String>('v124_triage_select_day_2026-12-14')),
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('v124_triage_select_day_2026-12-14')),
      );
      expect(toggledDay, '2026-12-14');

      await tester.ensureVisible(
        find.byKey(const Key('v124_triage_confirm_assign_btn')),
      );
      await tester.tap(find.byKey(const Key('v124_triage_confirm_assign_btn')));
      expect(assignConfirmed, 1);
    });

    testWidgets('H5/H6：我们都喜欢全态 + 分享结果预览（实况静图限制、不支持禁用、撤权拦截）', (
      tester,
    ) async {
      await _setViewport(tester, const Size(390, 844));
      final boundaryKey = GlobalKey();
      var protectedTapped = 0;
      var backTapped = 0;
      var originalTapped = 0;
      var postcardOpened = 0;

      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              V124MutualFavoritesBanner(
                theme: AdaptivePhotoTheme.fallbackLight,
                data: const V124MutualFavoritesViewData(
                  activeScope: V124HeartFilterScope.mutualFavorites,
                  status: V124MutualFavoritesStatus.offlineStale,
                  myFavoriteCount: 38,
                  mutualFavoriteCount: 14,
                  lastSyncedTimeLabel: '12月18日 14:20',
                  canOpenPostcard: true,
                ),
                onScopeChanged: (_) {},
                onOpenPostcard: () => postcardOpened++,
              ),
              const SizedBox(height: 12),
              V124SharePreviewPanel(
                theme: AdaptivePhotoTheme.fallbackLight,
                data: const V124SharePreviewViewData(
                  kind: V124SharePreviewKind.photoBatch,
                  selectedCount: 5,
                  supportedPrivateCopyCount: 4,
                  unsupportedCount: 1,
                  motionCount: 2,
                ),
                onConfirmProtectedCopy: () => protectedTapped++,
                onBackToReselect: () => backTapped++,
                onConfirmOriginal: () => originalTapped++,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('最近同步结果（12月18日 14:20）'), findsOneWidget);
      expect(find.textContaining('隐私副本只分享静图'), findsOneWidget);
      expect(find.textContaining('车牌、人脸和文字仍然可见'), findsOneWidget);
      expect(find.byKey(const Key('v124_share_unsupported_warning')), findsOneWidget);

      await _maybeCapturePng(
        tester,
        boundaryKey,
        '04_a6_a7_mutual_and_share_preview_light.png',
      );

      // 混合批次含 1 张不支持时，严禁触发隐私副本发送
      await tester.tap(find.byKey(const Key('v124_share_protected_btn')));
      expect(protectedTapped, 0);

      await tester.tap(find.byKey(const Key('v124_mutual_open_postcard_btn')));
      expect(postcardOpened, 1);

      await tester.ensureVisible(find.byKey(const Key('v124_share_back_btn')));
      await tester.tap(find.byKey(const Key('v124_share_back_btn')));
      expect(backTapped, 1);

      await tester.ensureVisible(
        find.byKey(const Key('v124_share_original_btn')),
      );
      await tester.tap(find.byKey(const Key('v124_share_original_btn')));
      expect(originalTapped, 1);

      // 共同精选零结果严格文案校验
      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: const V124MutualFavoritesBanner(
            theme: AdaptivePhotoTheme.fallbackLight,
            data: V124MutualFavoritesViewData(
              activeScope: V124HeartFilterScope.mutualFavorites,
              status: V124MutualFavoritesStatus.empty,
              myFavoriteCount: 5,
              mutualFavoriteCount: 0,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('在同一张照片上都点过心动，就会出现在这里'), findsOneWidget);

      // 分享撤权拦截
      await tester.pumpWidget(
        _wrapHarness(
          theme: AdaptivePhotoTheme.fallbackLight,
          boundaryKey: boundaryKey,
          child: const V124SharePreviewPanel(
            theme: AdaptivePhotoTheme.fallbackLight,
            data: V124SharePreviewViewData(
              kind: V124SharePreviewKind.photoBatch,
              selectedCount: 1,
              supportedPrivateCopyCount: 1,
              unsupportedCount: 0,
              authorizationRevoked: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_share_revoked_text')), findsOneWidget);
      expect(find.byKey(const Key('v124_share_protected_btn')), findsNothing);
      expect(find.byKey(const Key('v124_share_original_btn')), findsNothing);
    });
  });

  group('V12.4 A8（T13）多视口、大字号、横竖屏、高对比度、减少动画与语义实触发', () {
    testWidgets('320×640 @ 1.5x 与 2.0x 字号 + 高对比度 + 减少动画 + 语义动作实触发', (
      tester,
    ) async {
      GalleryThemePack.highContrastEnabled = true;
      addTearDown(() => GalleryThemePack.highContrastEnabled = false);

      final semanticsHandle = tester.ensureSemantics();
      try {
        for (final scale in <double>[1.5, 2.0]) {
        await _setViewport(tester, const Size(320, 640));
        final boundaryKey = GlobalKey();
        var continueCalls = 0;
        var cancelCalls = 0;

        await tester.pumpWidget(
          _wrapHarness(
            theme: AdaptivePhotoTheme.fallbackLight,
            boundaryKey: boundaryKey,
            textScale: scale,
            highContrast: true,
            disableAnimations: true,
            viewportSize: const Size(320, 640),
            child: V124SyncReceiptPanel(
              theme: AdaptivePhotoTheme.fallbackLight,
              receipt: _fixturePartialLiveReceipt(),
              recovery: _fixtureInterruptedRecovery(),
              initiallyExpandedAlbumIds: const <String>{'trip_dali'},
              onContinueRecovery: () => continueCalls++,
              onCancelRecovery: () => cancelCalls++,
              onSupplementMissing: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        if (scale == 2.0) {
          await _maybeCapturePng(
            tester,
            boundaryKey,
            '05_a8_narrow_320_2x_font_sync.png',
          );
        }

        // 通过真实语义动作执行继续传输与取消触发（验证非仅标签匹配）
        final continueNode = _findTappableSemanticsByLabel(tester, '继续传输');
        expect(continueNode, isNotNull);
        _performSemanticTap(tester, continueNode!);
        await tester.pumpAndSettle();
        expect(continueCalls, 1);

        final cancelTriggerNode = _findTappableSemanticsByLabel(
          tester,
          '取消剩余传输',
        );
        expect(cancelTriggerNode, isNotNull);
        _performSemanticTap(tester, cancelTriggerNode!);
        await tester.pumpAndSettle();

        final confirmCancelNode = _findTappableSemanticsByLabel(
          tester,
          '确认取消后续传输',
        );
        expect(confirmCancelNode, isNotNull);
        _performSemanticTap(tester, confirmCancelNode!);
        await tester.pumpAndSettle();
        expect(cancelCalls, 1);
      }
      } finally {
        semanticsHandle.dispose();
      }
    });

    testWidgets('840×900 宽屏与 844×390 横屏无溢出且语义重试/返回动作可触发', (
      tester,
    ) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        for (final size in const <Size>[Size(840, 900), Size(844, 390)]) {
        await _setViewport(tester, size);
        final boundaryKey = GlobalKey();
        var retryCalls = 0;
        var backCalls = 0;

        await tester.pumpWidget(
          _wrapHarness(
            theme: AdaptivePhotoTheme.fallbackLight,
            boundaryKey: boundaryKey,
            viewportSize: size,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                V124ImportTriagePanel(
                  theme: AdaptivePhotoTheme.fallbackLight,
                  importReport: _fixtureImportReport300(),
                  triageBatch: _fixtureTriageBatch(),
                  onRetryFailedOnly: () => retryCalls++,
                  onStartOrganize: () {},
                ),
                const SizedBox(height: 12),
                V124SharePreviewPanel(
                  theme: AdaptivePhotoTheme.fallbackLight,
                  data: const V124SharePreviewViewData(
                    kind: V124SharePreviewKind.photoBatch,
                    selectedCount: 3,
                    supportedPrivateCopyCount: 2,
                    unsupportedCount: 1,
                  ),
                  onBackToReselect: () => backCalls++,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        if (size.width == 844 && size.height == 390) {
          await _maybeCapturePng(
            tester,
            boundaryKey,
            '06_a8_landscape_844_390_triage.png',
          );
        }

        final retryNode = _findTappableSemanticsByLabel(tester, '重试可定位的 2 张');
        expect(retryNode, isNotNull);
        _performSemanticTap(tester, retryNode!);
        await tester.pumpAndSettle();
        expect(retryCalls, 1);

        final backNode = _findTappableSemanticsByLabel(tester, '返回重选');
        expect(backNode, isNotNull);
        _performSemanticTap(tester, backNode!);
        await tester.pumpAndSettle();
        expect(backCalls, 1);
      }
      } finally {
        semanticsHandle.dispose();
      }
    });
  });
}
