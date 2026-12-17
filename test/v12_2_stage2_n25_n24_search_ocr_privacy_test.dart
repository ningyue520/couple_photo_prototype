import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/scroll_aware_io_scheduler.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'v12_2_stage2_n18_date_city_sync_e2e_test.dart' hide main;

const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);

class _FakeNativeVisionHarness {
  final Map<String, Map<String, Object?>> docs = <String, Map<String, Object?>>{};
  final Map<String, String> ocrByPhotoId = <String, String>{};
  final List<List<String>> removedBatches = <List<String>>[];
  final List<Map<String, Object?>> ocrBatchCalls = <Map<String, Object?>>[];
  int pauseCalls = 0;
  int resumeCalls = 0;

  Future<List<Map<String, Object?>>> Function(String query)? customQueryHandler;

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_visionChannel, _handleCall);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_visionChannel, null);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
    switch (call.method) {
      case 'syncSearchIndex':
        final rawRemoved = (args['removePhotoIds'] as List?) ?? const <Object?>[];
        final removed = rawRemoved.map((e) => e.toString()).toList();
        if (removed.isNotEmpty) {
          removedBatches.add(removed);
          for (final id in removed) {
            docs.remove(id);
            ocrByPhotoId.remove(id);
          }
        }
        final upserts = (args['upserts'] as List?) ?? const <Object?>[];
        for (final item in upserts) {
          if (item is! Map) continue;
          final id = item['photoId']?.toString() ?? '';
          if (id.isEmpty) continue;
          docs[id] = Map<String, Object?>.from(item);
        }
        return <String, Object?>{
          'ok': true,
          'indexedCount': docs.length,
          'engine': 'fts5',
        };
      case 'analyzeOcrBatch':
        final items = (args['items'] as List?) ?? const <Object?>[];
        final results = <Map<String, Object?>>[];
        for (final raw in items) {
          if (raw is! Map) continue;
          final map = Map<String, Object?>.from(raw);
          ocrBatchCalls.add(map);
          final id = map['photoId']?.toString() ?? '';
          if (id.isNotEmpty && docs.containsKey(id)) {
            ocrByPhotoId[id] = 'OCR_TEXT_$id';
          }
          results.add(<String, Object?>{'photoId': id, 'skipped': false});
        }
        return <String, Object?>{
          'ok': true,
          'ocrSupported': true,
          'results': results,
        };
      case 'querySearchIndex':
        final query = (args['query']?.toString() ?? '').trim();
        if (customQueryHandler != null) {
          final matches = await customQueryHandler!(query);
          return <String, Object?>{
            'ok': true,
            'engine': 'fts5',
            'matches': matches,
          };
        }
        final matches = <Map<String, Object?>>[];
        for (final entry in docs.entries) {
          final id = entry.key;
          final ocr = ocrByPhotoId[id] ?? '';
          final customTags =
              ((entry.value['customTags'] as List?) ?? const <Object?>[])
                  .map((e) => e.toString())
                  .toList();
          if (query.isNotEmpty && ocr.contains(query)) {
            matches.add(<String, Object?>{
              'photoId': id,
              'albumId': entry.value['albumId'] ?? '',
              'matchedField': 'ocrText',
              'score': 100.0,
            });
          } else if (query.isNotEmpty &&
              customTags.any((t) => t.contains(query))) {
            matches.add(<String, Object?>{
              'photoId': id,
              'albumId': entry.value['albumId'] ?? '',
              'matchedField': 'customTags',
              'score': 90.0,
            });
          }
        }
        return <String, Object?>{
          'ok': true,
          'engine': 'fts5',
          'matches': matches,
        };
      case 'pauseAnalysis':
        pauseCalls += 1;
        return <String, Object?>{'ok': true};
      case 'resumeAnalysis':
        resumeCalls += 1;
        return <String, Object?>{'ok': true};
      default:
        return <String, Object?>{'ok': true};
    }
  }
}

void main() {
  installStorage();

  late _FakeNativeVisionHarness harness;

  setUp(() async {
    harness = _FakeNativeVisionHarness()..install();
    ScrollAwareIoScheduler.instance.resetForTesting();
    OfflineVisionService.instance.setEnabled(true);
    await OfflineVisionService.instance.resume();
    harness.pauseCalls = 0;
    harness.resumeCalls = 0;
    harness.ocrBatchCalls.clear();
    harness.removedBatches.clear();
  });

  tearDown(() async {
    ScrollAwareIoScheduler.instance.resetForTesting();
    harness.uninstall();
  });

  test('checkpoint hiding revokes the local native search index immediately', () async {
    final setup = await createPairedBridgeNodes();
    final a = setup.alice;
    addTearDown(() async { await a.dispose(); await setup.bob.dispose(); });
    final photo = makePhoto('checkpoint_hidden', sha256: 'a' * 64);
    final album = a.library.createAlbum(title: 'album', initialPhotos: [photo]);
    await OfflineVisionService.instance.syncSearchIndex(a.library, a.interaction);
    expect(harness.docs.containsKey(photo.id), isTrue);
    final space = a.space;
    space.mergeEngine.applyOp(SyncOp(
      opId: 'checkpoint_photo', spaceId: space.space.spaceId,
      authorMemberId: space.myMemberId, deviceId: space.myDeviceId,
      hlc: HlcTimestamp(physicalMs: 1765000000001, logicalCounter: 0, deviceId: space.myDeviceId),
      type: SyncOpType.photoUpsert, entityId: photo.id,
      payload: {'albumId': album.albumId},
    ));
    space.mergeEngine.applyOp(SyncOp(
      opId: 'checkpoint_hide', spaceId: space.space.spaceId,
      authorMemberId: space.myMemberId, deviceId: space.myDeviceId,
      hlc: HlcTimestamp(physicalMs: 1765000000002, logicalCounter: 0, deviceId: space.myDeviceId),
      type: SyncOpType.photoHideForMe, entityId: photo.id,
      payload: {'albumId': album.albumId, 'memberId': space.myMemberId, 'hidden': true},
    ));
    expect(space.mergeEngine.photos[photo.id]?.hiddenByMemberIds, contains(space.myMemberId));
    await space.onRemoteFilteredCheckpointMerged!(const FilteredSnapshotMergeResult(
      didMutate: true, affectedPhotoIds: {'checkpoint_hidden'},
    ));
    await Future<void>.delayed(Duration.zero);
    expect(a.library.hiddenSearchIds, contains(photo.id));
    expect(harness.docs.containsKey(photo.id), isFalse);
  });
  test(
    'vault transfer, trash soft-delete and hidden revocation erase native index in 0ms',
    () async {
      final lib = library();
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(lib.dispose);
      addTearDown(interactions.dispose);

      final sha1 = '1' * 64;
      final sha2 = '2' * 64;
      final sha3 = '3' * 64;
      final sha4 = '4' * 64;

      final pVault = makePhoto(
        'p_vault',
        assetPath: '/data/user/0/app/files/user_photos/vault_src.jpg',
        sha256: sha1,
      );
      final pTrash = makePhoto(
        'p_trash',
        assetPath: '/data/user/0/app/files/user_photos/trash_src.jpg',
        sha256: sha2,
      );
      final pHidden = makePhoto(
        'p_hidden',
        assetPath: '/data/user/0/app/files/user_photos/hidden_src.jpg',
        sha256: sha3,
      );
      final pKeep = makePhoto(
        'p_keep',
        assetPath: '/data/user/0/app/files/user_photos/keep_src.jpg',
        sha256: sha4,
      );

      final album = lib.createAlbum(
        title: '隐私测试册',
        initialPhotos: [pVault, pTrash, pHidden, pKeep],
      );
      lib.batchUpdatePhotoCustomTags([pVault], add: const ['秘密票根']);
      lib.batchUpdatePhotoCustomTags([pTrash], add: const ['废弃门票']);
      lib.batchUpdatePhotoCustomTags([pHidden], add: const ['单方隐藏']);
      lib.batchUpdatePhotoCustomTags([pKeep], add: const ['保留标签']);

      final synced = await OfflineVisionService.instance.syncSearchIndex(
        lib,
        interactions,
      );
      expect(synced.ok, isTrue);
      // 模拟原生端已完成 OCR 入库
      harness.ocrByPhotoId['p_vault'] = 'VAULT_OCR_123';
      harness.ocrByPhotoId['p_trash'] = 'TRASH_OCR_456';
      harness.ocrByPhotoId['p_hidden'] = 'HIDDEN_OCR_789';
      harness.ocrByPhotoId['p_keep'] = 'KEEP_OCR_000';

      // 1. 移入暗室：0ms 立即擦除索引与孤立自定义标签
      final vaultRemoved = await lib.removePhotosForVaultTransfer(
        album.albumId,
        const ['p_vault'],
        transferOpId: 'vault_op_1',
      );
      expect(vaultRemoved, isNotEmpty);
      await Future<void>.microtask(() {});
      expect(harness.docs.containsKey('p_vault'), isFalse);
      expect(harness.ocrByPhotoId.containsKey('p_vault'), isFalse);
      expect(lib.allActiveCustomTags(), isNot(contains('秘密票根')));
      expect(
        await OfflineVisionService.instance.querySearchIndex('VAULT_OCR_123'),
        isEmpty,
      );

      // 2. 移入回收站：0ms 立即擦除索引与孤立自定义标签
      final trashed = await lib.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const ['p_trash'],
      );
      expect(trashed, isNotEmpty);
      await Future<void>.microtask(() {});
      expect(harness.docs.containsKey('p_trash'), isFalse);
      expect(harness.ocrByPhotoId.containsKey('p_trash'), isFalse);
      expect(lib.allActiveCustomTags(), isNot(contains('废弃门票')));
      expect(
        await OfflineVisionService.instance.querySearchIndex('TRASH_OCR_456'),
        isEmpty,
      );

      // 3. 对本机隐藏：0ms 立即擦除索引与孤立自定义标签
      lib.setHiddenSearchIds(const {'p_hidden'});
      await Future<void>.microtask(() {});
      expect(harness.docs.containsKey('p_hidden'), isFalse);
      expect(harness.ocrByPhotoId.containsKey('p_hidden'), isFalse);
      expect(lib.allActiveCustomTags(), isNot(contains('单方隐藏')));
      expect(
        await OfflineVisionService.instance.querySearchIndex('HIDDEN_OCR_789'),
        isEmpty,
      );

      // 4. 正常公开照片的 OCR 与标签仍可检索
      expect(lib.allActiveCustomTags(), contains('保留标签'));
      final keepHits = await OfflineVisionService.instance.querySearchIndex(
        'KEEP_OCR_000',
      );
      expect(keepHits.map((m) => m.photoId), contains('p_keep'));
    },
  );

  test(
    'busy ScrollAwareIoScheduler strictly dispatches 0 OCR batches and resumes after 500ms idle',
    () async {
      final lib = library();
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(lib.dispose);
      addTearDown(interactions.dispose);

      final publicPhoto = makePhoto(
        'p_ocr_pub',
        assetPath: '/data/user/0/app/files/user_photos/ticket_pub.jpg',
        sha256: 'a' * 64,
      );
      final vaultPhoto = makePhoto(
        'p_ocr_vault',
        assetPath: '/data/user/0/app/files/private_vault/secret.wyv',
        sha256: 'b' * 64,
      );
      lib.createAlbum(title: '票根', initialPhotos: [publicPhoto, vaultPhoto]);

      final releaseBusy = ScrollAwareIoScheduler.instance.beginBusyInteraction();
      expect(ScrollAwareIoScheduler.instance.isBusy, isTrue);

      await OfflineVisionService.instance.syncSearchIndex(lib, interactions);

      // 处于触屏忙碌态超过 500ms 仍必须严格 0 派发
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(harness.ocrBatchCalls, isEmpty);
      expect(harness.pauseCalls, greaterThanOrEqualTo(1));

      // 离开忙碌态后等待空闲 500ms 自动续跑，且仅派发公开照片、跳过暗室
      releaseBusy();
      expect(ScrollAwareIoScheduler.instance.isBusy, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(harness.resumeCalls, greaterThanOrEqualTo(1));
      expect(
        harness.ocrBatchCalls.map((e) => e['photoId']),
        contains('p_ocr_pub'),
      );
      expect(
        harness.ocrBatchCalls.map((e) => e['photoId']),
        isNot(contains('p_ocr_vault')),
      );
    },
  );

  test(
    'shared album concurrent customTags merge cleanly without duplicates and fineTags/OCR stay local',
    () async {
      final pair = await createPairedBridgeNodes();
      final a = pair.alice;
      final b = pair.bob;
      addTearDown(a.dispose);
      addTearDown(b.dispose);

      final photo = makePhoto(
        'p_shared_tag',
        assetPath: '/data/user/0/app/files/user_photos/shared_tag.jpg',
        sha256: 'c' * 64,
      );
      final album = a.library.createAlbum(
        title: '双人标签册',
        initialPhotos: [photo],
      );
      await syncNodes(a, b);
      final uploadsBefore = a.transport.uploads + b.transport.uploads;

      // 本机写入 fineTags（仅本机视觉细词）
      a.library.applyPhotoVisionResults(
        <String, ({List<String> autoTags, int faceCount, int? modelVersion})>{
          photo.id: (autoTags: const ['风景'], faceCount: 0, modelVersion: 2),
        },
        fineTags: <String, List<String>>{
          photo.id: const ['晚霞', '海浪'],
        },
      );

      // 双端并发贴标签（含重叠标签「海边」）
      pair.clock.advance(50);
      a.library.batchUpdatePhotoCustomTags(
        [a.library.albumById(album.albumId)!.photos.single],
        add: const ['烟花', '海边', '海边'],
      );
      pair.clock.advance(10);
      b.library.batchUpdatePhotoCustomTags(
        [b.library.albumById(album.albumId)!.photos.single],
        add: const ['海边', '初雪'],
      );

      await syncNodes(a, b);

      final aPhoto = a.library.albumById(album.albumId)!.photos.single;
      final bPhoto = b.library.albumById(album.albumId)!.photos.single;
      expect(aPhoto.customTags, equals(bPhoto.customTags));
      expect(aPhoto.customTags.toSet(), equals({'烟花', '海边', '初雪'}));
      expect(aPhoto.customTags.length, 3);
      expect(a.transport.uploads + b.transport.uploads, uploadsBefore);

      // 校验 fineTags 与 OCR 绝不进同步载荷与对端快照
      expect(bPhoto.fineTags, isEmpty);
      final peerSnap = jsonEncode(
        a.space.mergeEngine.exportFilteredSnapshotForPeer(
          isSameMemberDevice: false,
          myMemberId: a.space.myMemberId,
        ),
      );
      expect(peerSnap, isNot(contains('fineTags')));
      expect(peerSnap, isNot(contains('晚霞')));
      expect(peerSnap, isNot(contains('ocrText')));
      expect(peerSnap, isNot(contains('OCR_TEXT_')));

      // 校验 .withyou 备份依赖的持久化 JSON（library_state.json）不含 fineTags 与 OCR 文本
      await a.library.flushChanges();
      final backupStateJson = memoryFiles['library_state.json'] ?? '';
      expect(backupStateJson, isNotEmpty);
      expect(backupStateJson, contains('烟花'));
      expect(backupStateJson, isNot(contains('fineTags')));
      expect(backupStateJson, isNot(contains('晚霞')));
      expect(backupStateJson, isNot(contains('ocrText')));
      expect(backupStateJson, isNot(contains('OCR_TEXT_')));
    },
  );

  testWidgets(
    'rapid query switching drops stale out-of-order native OCR response via queryGeneration',
    (tester) async {
      final lib = library();
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(lib.dispose);
      addTearDown(interactions.dispose);

      final pOld = makePhoto(
        'p_stale_old',
        sha256: 'b' * 64,
        caption: '旧结果照片不应闪现',
        location: '北京',
      );
      final pNew = makePhoto(
        'p_fresh_new',
        sha256: 'c' * 64,
        caption: '最新命中照片',
        location: '上海',
      );
      final album = lib.createAlbum(title: '竞态册', initialPhotos: [pOld, pNew]);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      final staleCompleter = Completer<List<Map<String, Object?>>>();
      harness.customQueryHandler = (query) {
        if (query == '旧词') {
          return staleCompleter.future;
        }
        if (query == '新词') {
          return Future<List<Map<String, Object?>>>.value(<Map<String, Object?>>[
            <String, Object?>{
              'photoId': pNew.id,
              'indexedSha256': pNew.sha256,
              'albumId': album.albumId,
              'matchedField': 'ocrText',
              'score': 99.0,
            },
          ]);
        }
        return Future<List<Map<String, Object?>>>.value(const []);
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_search_btn'),
                onPressed: () => showMemorySearchSheet(
                  ctx,
                  libraryStore: lib,
                  interactionStore: interactions,
                  theme: theme,
                  onOpenAlbum: (_) {},
                  onOpenPhoto: (_, _) {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_btn')));
      await tester.pumpAndSettle();

      // 无用户自建标签时搜索抽屉不渲染自定义标签胶囊
      expect(find.byKey(const ValueKey('custom_tag_烟花')), findsNothing);

      // 快速连续输入：先触发慢查询「旧词」，紧接着改搜快查询「新词」
      final input = find.byKey(const Key('memory_search_input'));
      await tester.enterText(input, '旧词');
      await tester.pump(const Duration(milliseconds: 150));

      await tester.enterText(input, '新词');
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(
        find.byKey(ValueKey<String>('search_result_${pNew.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey<String>('search_result_${pOld.id}')),
        findsNothing,
      );

      // 早发晚到的「旧词」响应此时到达，必须被 queryGeneration 丢弃，绝不闪现旧图
      staleCompleter.complete(<Map<String, Object?>>[
        <String, Object?>{
          'photoId': pOld.id,
          'indexedSha256': pOld.sha256,
          'albumId': album.albumId,
          'matchedField': 'ocrText',
          'score': 100.0,
        },
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byKey(ValueKey<String>('search_result_${pNew.id}')),
        findsOneWidget,
      );
      expect(
        find.byKey(ValueKey<String>('search_result_${pOld.id}')),
        findsNothing,
      );
    },
  );
}
