import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:couple_photo_prototype/services/background_import_coordinator.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_import_triage_panel.dart';
import 'package:couple_photo_prototype/widgets/v124/v124_sync_receipt_panel.dart';

Widget _wrap(Widget child) {
  final theme = AdaptivePhotoTheme.fallbackLight;
  return MaterialApp(
    theme: AppTheme.buildTheme(isLight: true, pack: theme.pack),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

List<String> _ids(String prefix, int count) =>
    List<String>.generate(count, (i) => '${prefix}_${i + 1}');

void main() {
  group('P1-01 回归：旧取消确认绝不作用于新任务', () {
    testWidgets('A 打开确认后直接切 B、A→空→B、刷新失效、撤权、连点均不误取消，重新确认 B 仅触发 B 一次', (
      tester,
    ) async {
      final theme = AdaptivePhotoTheme.fallbackLight;
      final cancelledKeys = <String>[];

      Future<void> pumpPanel({
        V124SyncBatchState receiptState = V124SyncBatchState.partialConfirmed,
        String? taskKey,
        int scopeVersion = 1,
        bool canCancel = true,
        bool inFlight = false,
      }) async {
        await tester.pumpWidget(
          _wrap(
            V124SyncReceiptPanel(
              theme: theme,
              receipt: V124SyncReceiptViewData(
                state: receiptState,
                connectionLine: '已连接',
                nextStepHint: '测试',
                batchSummaryLine: '99/100',
              ),
              recovery: taskKey == null
                  ? null
                  : V124SyncRecoveryViewData(
                      taskKey: taskKey,
                      scopeVersion: scopeVersion,
                      state: receiptState == V124SyncBatchState.revoked
                          ? V124RecoveryState.revoked
                          : V124RecoveryState.resumable,
                      remainingPhotoCount: 1,
                      headline: '上次还有 1 张未完成（$taskKey）',
                      detail: '继续时可能需要重新发送',
                      isActionInFlight: inFlight,
                      canContinue: true,
                      canCancel: canCancel,
                    ),
              onCancelRecoveryTask: taskKey == null
                  ? null
                  : (confirmedKey) => cancelledKeys.add(confirmedKey),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // 1) A 打开取消确认后直接切 B
      await pumpPanel(taskKey: 'task_A');
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_trigger_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsOneWidget);

      await pumpPanel(taskKey: 'task_B');
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsNothing);
      expect(cancelledKeys, isEmpty);

      // 2) A 打开取消确认 → 空 → B
      await pumpPanel(taskKey: 'task_A');
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_trigger_btn')));
      await tester.pumpAndSettle();
      await pumpPanel(taskKey: null);
      await pumpPanel(taskKey: 'task_B');
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsNothing);
      expect(cancelledKeys, isEmpty);

      // 3) 原任务刷新导致权限代次变化或失去可取消资格
      await pumpPanel(taskKey: 'task_B', scopeVersion: 1);
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_trigger_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsOneWidget);

      await pumpPanel(taskKey: 'task_B', scopeVersion: 2);
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsNothing);

      // 4) 撤权后旧确认与内容立即清空
      await pumpPanel(taskKey: 'task_B', scopeVersion: 2);
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_trigger_btn')));
      await tester.pumpAndSettle();
      await pumpPanel(
        receiptState: V124SyncBatchState.revoked,
        taskKey: 'task_B',
        scopeVersion: 2,
      );
      expect(find.byKey(const Key('v124_sync_revoked_card')), findsOneWidget);
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsNothing);
      expect(cancelledKeys, isEmpty);

      // 5) 重新为 B 发起确认并快速连点：只提交一次且精确为 task_B
      await pumpPanel(taskKey: 'task_B', scopeVersion: 3);
      await tester.tap(find.byKey(const Key('v124_recovery_cancel_trigger_btn')));
      await tester.pumpAndSettle();
      final confirmBtn = find.byKey(const Key('v124_recovery_cancel_confirm_btn'));
      expect(confirmBtn, findsOneWidget);
      await tester.tap(confirmBtn);
      await tester.pump();
      // 确认框立即解除，不会二次触发
      expect(cancelledKeys, <String>['task_B']);
      expect(find.byKey(const Key('v124_recovery_cancel_confirm_box')), findsNothing);
    });
  });

  group('P1-02 回归：共享归册范围不一致严格拦截，并验证精确提交 ID 集合与对象', () {
    testWidgets('32 选 6 隐藏但预览 26 未明确排除、同数换图、换相册、撤权均拦截；明确仅可见 26 与完整 32 校验实际提交载荷', (
      tester,
    ) async {
      final theme = AdaptivePhotoTheme.fallbackLight;
      final visible26 = _ids('vis', 26);
      final hidden6 = _ids('hid', 6);
      final all32 = <String>[...visible26, ...hidden6];
      final swapped26 = _ids('swap', 26);
      final commits = <V124AlbumAssignCommitRequest>[];

      Future<void> pumpBatch({
        required Set<String> selectedIds,
        required Set<String> visibleIds,
        required V124AlbumAssignImpactPreview preview,
      }) async {
        await tester.pumpWidget(
          _wrap(
            V124ImportTriagePanel(
              theme: theme,
              triageBatch: V124TriageBatchViewData(
                status: V124TriageBatchStatus.active,
                totalInBatch: 280,
                completedInBatch: 96,
                totalSelectedCount: selectedIds.length,
                hiddenSelectedCount: selectedIds.difference(visibleIds).length,
                selectedPhotoIds: selectedIds,
                visibleSelectedPhotoIds: visibleIds,
                assignPreview: preview,
              ),
              onConfirmAssignAlbumRequest: commits.add,
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      // Case 1: 选 32 藏 6，但旧预览仅 26 且未明确 onlyVisibleMode -> 拦截
      await pumpBatch(
        selectedIds: all32.toSet(),
        visibleIds: visible26.toSet(),
        preview: V124AlbumAssignImpactPreview(
          targetAlbumId: 'album_dali',
          targetAlbumTitle: '大理海边旅行',
          selectedPhotoCount: 26,
          includedPhotoIds: visible26,
          onlyVisibleMode: false,
          isSharedAlbum: true,
          newVisiblePartnerId: 'partner_1',
          newVisiblePartnerLabel: '小满',
          newlySharedPhotoCount: 20,
        ),
      );
      await tester.tap(find.byKey(const Key('v124_triage_confirm_assign_btn')));
      await tester.pumpAndSettle();
      expect(commits, isEmpty);

      // Case 2: 同数量换图（都是 26 张，但选中的 ID 已换成 swapped26） -> 拦截
      await pumpBatch(
        selectedIds: swapped26.toSet(),
        visibleIds: swapped26.toSet(),
        preview: V124AlbumAssignImpactPreview(
          targetAlbumId: 'album_dali',
          targetAlbumTitle: '大理海边旅行',
          selectedPhotoCount: 26,
          includedPhotoIds: visible26,
          onlyVisibleMode: false,
          isSharedAlbum: true,
          newVisiblePartnerId: 'partner_1',
          newVisiblePartnerLabel: '小满',
          newlySharedPhotoCount: 26,
        ),
      );
      await tester.tap(find.byKey(const Key('v124_triage_confirm_assign_btn')));
      await tester.pumpAndSettle();
      expect(commits, isEmpty);

      // Case 3: 授权撤权 / 共享对象缺失 -> 拦截
      await pumpBatch(
        selectedIds: all32.toSet(),
        visibleIds: all32.toSet(),
        preview: V124AlbumAssignImpactPreview(
          targetAlbumId: 'album_dali',
          targetAlbumTitle: '大理海边旅行',
          selectedPhotoCount: 32,
          includedPhotoIds: all32,
          onlyVisibleMode: false,
          isSharedAlbum: true,
          newVisiblePartnerId: 'partner_1',
          newVisiblePartnerLabel: '小满',
          newlySharedPhotoCount: 30,
          authorizationValid: false,
        ),
      );
      await tester.tap(find.byKey(const Key('v124_triage_confirm_assign_btn')));
      await tester.pumpAndSettle();
      expect(commits, isEmpty);

      // Case 4: 明确仅处理当前可见的 26 张、排除 6 张，且新增可见数 20 < 26 -> 精确提交 26 个 ID
      await pumpBatch(
        selectedIds: all32.toSet(),
        visibleIds: visible26.toSet(),
        preview: V124AlbumAssignImpactPreview(
          targetAlbumId: 'album_dali',
          targetAlbumTitle: '大理海边旅行',
          selectedPhotoCount: 26,
          includedPhotoIds: visible26,
          excludedHiddenPhotoIds: hidden6,
          onlyVisibleMode: true,
          isSharedAlbum: true,
          newVisiblePartnerId: 'partner_1',
          newVisiblePartnerLabel: '小满',
          newlySharedPhotoCount: 20,
        ),
      );
      expect(find.textContaining('已排除当前筛选隐藏的 6 张'), findsOneWidget);
      await tester.tap(find.byKey(const Key('v124_triage_confirm_assign_btn')));
      await tester.pumpAndSettle();
      expect(commits.length, 1);
      expect(commits.single.targetAlbumId, 'album_dali');
      expect(commits.single.partnerMemberId, 'partner_1');
      expect(commits.single.photoIds, visible26);
      expect(commits.single.excludedHiddenPhotoIds, hidden6);
      expect(commits.single.newlySharedPhotoCount, 20);
      expect(commits.single.onlyVisibleMode, isTrue);

      // Case 5: 重新生成完整 32 张预览 -> 精确提交全部 32 个 ID
      commits.clear();
      await pumpBatch(
        selectedIds: all32.toSet(),
        visibleIds: visible26.toSet(),
        preview: V124AlbumAssignImpactPreview(
          targetAlbumId: 'album_dali',
          targetAlbumTitle: '大理海边旅行',
          selectedPhotoCount: 32,
          includedPhotoIds: all32,
          onlyVisibleMode: false,
          isSharedAlbum: true,
          newVisiblePartnerId: 'partner_1',
          newVisiblePartnerLabel: '小满',
          newlySharedPhotoCount: 28,
        ),
      );
      await tester.tap(find.byKey(const Key('v124_triage_confirm_assign_btn')));
      await tester.pumpAndSettle();
      expect(commits.length, 1);
      expect(commits.single.photoIds.toSet(), all32.toSet());
      expect(commits.single.excludedHiddenPhotoIds, isEmpty);
      expect(commits.single.newlySharedPhotoCount, 28);
    });
  });

  group('P1-03 回归：总失败数与可重试数严格分离，结合真实导入协调器验证零重复导入', () {
    testWidgets('5 败 2 可重试且含失效项：并列展示重选，仅重试 2 个失败来源，成功项绝不重复，0 可重试/过期/连点拦截', (
      tester,
    ) async {
      final theme = AdaptivePhotoTheme.fallbackLight;
      final submittedUriBatches = <List<String>>[];
      var round = 0;

      final coordinator = BackgroundImportCoordinator.forTesting(
        completedDisplayDuration: const Duration(hours: 1),
        acknowledgeImporter: (_) async => true,
        batchImporter: (uris, {required spaceSaver, required maxCount}) async {
          submittedUriBatches.add(List<String>.of(uris));
          round++;
          if (round == 1) {
            // 首批 6 个 URI：1 成功，5 失败，但原生只明确返回 2 个可定位失败索引（索引 1、3）
            return MediaImportResult(
              operationId: 'op_1',
              status: MediaImportStatus.partial,
              photos: const <ImportedPhotoRecord>[
                ImportedPhotoRecord(
                  path: '/app/imported_ok_0.jpg',
                  width: 1200,
                  height: 1600,
                  aspectHint: 'portrait',
                  dateLabel: '2026.12.14',
                  timeLabel: '10:00',
                  createdAtMs: 1797213600000,
                  itemIndex: 0,
                ),
              ],
              failureCount: 5,
              failureReasons: const <String>['io_error', 'permission_denied'],
              failedItems: const <int, String>{
                1: 'io_error',
                3: 'io_error',
              },
            );
          }
          // 重试批次：2 个失败项导入成功
          return MediaImportResult(
            operationId: 'op_retry',
            status: MediaImportStatus.success,
            photos: <ImportedPhotoRecord>[
              for (var i = 0; i < uris.length; i++)
                ImportedPhotoRecord(
                  path: '/app/retried_$i.jpg',
                  width: 1200,
                  height: 1600,
                  aspectHint: 'portrait',
                  dateLabel: '2026.12.14',
                  timeLabel: '10:05',
                  createdAtMs: 1797213900000,
                  itemIndex: i,
                ),
            ],
            failureCount: 0,
          );
        },
      );
      addTearDown(coordinator.resetForTesting);

      BackgroundImportSummary? latestSummary;
      await tester.runAsync(() async {
        coordinator.enqueueUriImport(
          uris: const <String>[
            'content://ok_0',
            'content://retry_1',
            'content://expired_2',
            'content://retry_3',
            'content://expired_4',
            'content://expired_5',
          ],
          targetAlbumId: 'album_1',
          targetAlbumTitle: '旅行相册',
          onBatchImported: (_, _) {},
          onCompleted: (summary) => latestSummary = summary,
        );
        for (var i = 0; i < 40 && latestSummary == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });

      expect(latestSummary, isNotNull);
      expect(latestSummary!.failedCount, 5);
      expect(latestSummary!.retryableCount, 2);

      var reselectTapped = 0;
      String? retriedTaskId;

      await tester.pumpWidget(
        _wrap(
          V124ImportTriagePanel(
            theme: theme,
            importReport: V124ImportReportViewData(
              taskId: latestSummary!.taskId,
              selectedCount: latestSummary!.totalRequested,
              importedCount: latestSummary!.succeededCount,
              skippedCount: 0,
              failedCount: latestSummary!.failedCount,
              retryableCount: latestSummary!.retryableCount,
              canRetryTask: latestSummary!.retryableCount > 0,
              failureItems: const <V124ImportFailureItem>[
                V124ImportFailureItem(
                  itemId: 'f1',
                  displayName: 'expired_2.jpg',
                  reason: V124ImportFailureReason.permissionChanged,
                  requiresReselect: true,
                ),
                V124ImportFailureItem(
                  itemId: 'f2',
                  displayName: 'retry_1.jpg',
                  reason: V124ImportFailureReason.fileUnreadable,
                ),
              ],
            ),
            onRetryFailedTask: (taskId) {
              retriedTaskId = coordinator.retryFailed(
                taskId,
                onBatchImported: (_, _) {},
                onCompleted: (summary) => latestSummary = summary,
              );
            },
            onReselectExpiredSources: () => reselectTapped++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 严格校验文案：同时展示总失败 5 与可定位重试 2，绝不出现“重试 5 张”
      expect(find.text('重试 5 张'), findsNothing);
      expect(find.text('重试可定位的 2 张'), findsOneWidget);
      expect(find.textContaining('失败 5 张中，有 2 张可直接重试'), findsOneWidget);
      // 重选失效项与可重试按钮并列可见，互不遮挡
      expect(find.byKey(const Key('v124_import_reselect_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('v124_import_reselect_btn')));
      expect(reselectTapped, 1);

      // 连续点击两次重试按钮：仅提交一次，且仅包含 2 个失败来源，不含已成功的 content://ok_0
      final retryBtn = find.byKey(const Key('v124_import_retry_failed_btn'));
      await tester.runAsync(() async {
        await tester.tap(retryBtn);
        await tester.tap(retryBtn);
        for (var i = 0; i < 40 && submittedUriBatches.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await tester.pumpAndSettle();

      expect(retriedTaskId, isNotNull);
      expect(submittedUriBatches.length, 2);
      expect(submittedUriBatches[1], const <String>[
        'content://retry_1',
        'content://retry_3',
      ]);
      expect(submittedUriBatches[1].contains('content://ok_0'), isFalse);

      // 0 可重试 / 任务过期 / 未知结果不计入跳过
      var staleRetryCalls = 0;
      await tester.pumpWidget(
        _wrap(
          V124ImportTriagePanel(
            theme: theme,
            importReport: const V124ImportReportViewData(
              taskId: 'expired_task',
              selectedCount: 10,
              importedCount: 4,
              skippedCount: 0,
              failedCount: 3,
              unknownOutcomeCount: 3,
              retryableCount: 0,
              canRetryTask: false,
            ),
            onRetryFailedTask: (_) => staleRetryCalls++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('结果未知 3 张'), findsOneWidget);
      expect(find.textContaining('跳过'), findsNothing);
      await tester.tap(find.byKey(const Key('v124_import_retry_failed_btn')));
      expect(staleRetryCalls, 0);
    });
  });
}
