import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/quick_triage_page.dart';
import 'package:couple_photo_prototype/pages/trash_bin_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/framed_photo_shell.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:flutter/foundation.dart';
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
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);

/// 记录原生存储通道的全部读写与排他冻结闸门调用，模拟 Android StorageMaintenanceGate 状态机。
class _MockStorageRig {
  final Map<String, String> files = <String, String>{};
  final List<({String method, String? fileName, bool frozen})> callLog =
      <({String method, String? fileName, bool frozen})>[];

  int freezeCount = 0;
  int enterFreezeCalls = 0;
  int exitFreezeCalls = 0;
  int writesDuringFreeze = 0;
  bool enforceNativeFreezeGate = false;
  Duration enterFreezeDelay = Duration.zero;
  Completer<void>? enterFreezeCompleted;
  Future<Object?> Function()? enterStorageFreezeOverride;
  Future<Object?> Function(String fileName, String content)?
      writeDetailedOverride;

  void resetFreezeCounters() {
    enterFreezeCalls = 0;
    exitFreezeCalls = 0;
  }

  List<({String method, String? fileName, bool frozen})> get allWrites =>
      callLog
          .where((e) => e.method == 'write' || e.method == 'writeDetailed')
          .toList(growable: false);

  List<({String method, String? fileName, bool frozen})> writesFor(
    String fileName,
  ) =>
      allWrites.where((e) => e.fileName == fileName).toList(growable: false);

  void clearLog() {
    callLog.clear();
    writesDuringFreeze = 0;
  }

  Future<Object?> handle(MethodCall call) async {
    final args = call.arguments as Map<dynamic, dynamic>?;
    final fileName = args?['fileName'] as String?;

    switch (call.method) {
      case 'enterStorageFreeze':
        enterFreezeCalls++;
        callLog.add((
          method: 'enterStorageFreeze',
          fileName: null,
          frozen: freezeCount > 0,
        ));
        if (enterFreezeDelay > Duration.zero) {
          await Future<void>.delayed(enterFreezeDelay);
        }
        final override = enterStorageFreezeOverride;
        if (override != null) {
          final customResult = await override();
          if (customResult == true) {
            freezeCount++;
          }
          final completer = enterFreezeCompleted;
          if (completer != null && !completer.isCompleted) {
            completer.complete();
          }
          return customResult;
        }
        freezeCount++;
        final completer = enterFreezeCompleted;
        if (completer != null && !completer.isCompleted) {
          completer.complete();
        }
        return true;

      case 'exitStorageFreeze':
        exitFreezeCalls++;
        if (freezeCount > 0) {
          freezeCount--;
        }
        callLog.add((
          method: 'exitStorageFreeze',
          fileName: null,
          frozen: freezeCount > 0,
        ));
        return true;

      case 'readDetailed':
        callLog.add((
          method: 'readDetailed',
          fileName: fileName,
          frozen: freezeCount > 0,
        ));
        if (enforceNativeFreezeGate && freezeCount > 0) {
          return <String, Object?>{
            'ok': false,
            'exists': false,
            'errorCode': 'restore_in_progress',
          };
        }
        final content = files[fileName ?? 'library_state.json'];
        return <String, Object?>{
          'ok': true,
          'exists': content != null,
          'content': content,
        };

      case 'read':
        callLog.add((
          method: 'read',
          fileName: fileName,
          frozen: freezeCount > 0,
        ));
        if (enforceNativeFreezeGate && freezeCount > 0) {
          throw PlatformException(
            code: 'restore_in_progress',
            message: 'Native storage freeze active',
          );
        }
        return files[fileName ?? 'library_state.json'];

      case 'writeDetailed':
        final isFrozen = freezeCount > 0;
        callLog.add((
          method: 'writeDetailed',
          fileName: fileName,
          frozen: isFrozen,
        ));
        if (isFrozen) {
          writesDuringFreeze++;
        }
        if (enforceNativeFreezeGate && isFrozen) {
          return <String, Object?>{
            'ok': false,
            'errorCode': 'restore_in_progress',
          };
        }
        final targetFile = fileName ?? 'library_state.json';
        final content = args!['content'] as String;
        final writeOverride = writeDetailedOverride;
        if (writeOverride != null) {
          final customRes = await writeOverride(targetFile, content);
          if (customRes is Map && customRes['ok'] == true) {
            files[targetFile] = content;
          }
          return customRes;
        }
        files[targetFile] = content;
        return <String, Object?>{'ok': true};

      case 'write':
        final isFrozen = freezeCount > 0;
        callLog.add((
          method: 'write',
          fileName: fileName,
          frozen: isFrozen,
        ));
        if (isFrozen) {
          writesDuringFreeze++;
        }
        if (enforceNativeFreezeGate && isFrozen) {
          return false;
        }
        files[fileName ?? 'library_state.json'] = args!['content'] as String;
        return true;
    }
    return null;
  }
}

String _writeTempPngSync(Directory dir, String fileName) {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  file.writeAsBytesSync(kTestPngBytes, flush: true);
  return file.path;
}

double _maxMatrixDiff(Matrix4 a, Matrix4 b) {
  var maxDiff = 0.0;
  for (var i = 0; i < 16; i++) {
    final diff = (a.storage[i] - b.storage[i]).abs();
    if (diff > maxDiff) {
      maxDiff = diff;
    }
  }
  return maxDiff;
}

AlbumModel _buildTriageAlbum(List<String> photoPaths, {String id = 'triage_a'}) {
  final baseEpoch = DateTime(2025, 5, 20, 14, 0).millisecondsSinceEpoch;
  final photos = List<PhotoItem>.generate(photoPaths.length, (i) {
    final minute = (i % 60).toString().padLeft(2, '0');
    return PhotoItem(
      id: 'tri_p_$i',
      assetPath: photoPaths[i],
      timeLabel: '14:$minute',
      dateLabel: '2025.05.20',
      caption: '闪电筛图压测照片 #$i',
      aspectHint: i.isEven ? 'portrait' : 'landscape',
      location: '滨海长廊',
      weatherTag: '晴 24°C',
      exifTag: '35mm · f/2.8',
      initialHearts: 1,
      createdAtMs: baseEpoch + i * 60000,
      takenAtMs: baseEpoch + i * 60000,
      capturedAtEpochMs: baseEpoch + i * 60000,
      takenTimeSource: 'exif',
      fileSizeBytes: 512 * 1024 + i * 1024,
      isLightTone: true,
      paletteVersion: PhotoItem.currentPaletteVersion,
      primaryAuraHex: '#FAF7F2',
      secondaryAuraHex: '#F3EDE4',
      highlightAuraHex: '#B56576',
    );
  });
  return AlbumModel(
    albumId: id,
    title: '压测影集',
    date: '2025.05.20',
    subtitle: '红队 120Hz 性能与并发压测',
    coupleLabel: '我 & 你',
    coverPhotoId: photos.first.id,
    closingLine: '共 ${photos.length} 张',
    photos: photos,
    category: '旅行',
    createdAtMs: baseEpoch,
  );
}

Future<ExtractedPhotoPalette> _instantPalette(String _) async {
  return const ExtractedPhotoPalette(
    primaryHex: '#FAF7F2',
    secondaryHex: '#F3EDE4',
    highlightHex: '#B56576',
    isLight: true,
  );
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late _MockStorageRig storageRig;
  late Directory tempDir;

  setUp(() {
    storageRig = _MockStorageRig();
    tempDir = Directory.systemTemp.createTempSync('v70_redteam_perf_');
    PhotoPaletteExtractor.setPaused(false);
    PhotoPaletteExtractor.clearCache();
    PhotoImageProviders.clearProviderCache(clearImageCache: true);

    messenger.setMockMethodCallHandler(_storageChannel, storageRig.handle);
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'deleteLocalFile') return true;
      return null;
    });
  });

  tearDown(() {
    GlassToast.dismiss();
    PhotoPaletteExtractor.setPaused(false);
    PhotoPaletteExtractor.clearCache();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  // =========================================================================
  // 红队项目 1：QuickTriagePage 120Hz 拖拽零整页重绘 + 30 次压力连点零中途写盘
  // =========================================================================
  group('红队 #1: QuickTriagePage 120Hz 拖拽零整页重绘与 30 次连点压测', () {
    testWidgets('连续 25 帧慢速水平与垂直拖拽期间，外层页面及静态卡面 build 增量严格为 0', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final paths = <String>[];
      for (var i = 0; i < 6; i++) {
        paths.add(_writeTempPngSync(tempDir, 'drag_$i.png'));
      }

      final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      final album = _buildTriageAlbum(paths);
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      var outerBuildCount = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              outerBuildCount++;
              return QuickTriagePage(
                albumId: album.albumId,
                libraryStore: libraryStore,
                interactionStore: interactionStore,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 验证顶层卡片具备独立 RepaintBoundary 隔离。
      final cardGestureFinder = find.byKey(const Key('triage_top_card_gesture'));
      expect(cardGestureFinder, findsOneWidget);
      expect(
        find.ancestor(
          of: cardGestureFinder,
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );

      final outerBeforeDrag = outerBuildCount;
      final topBarTextBefore = tester.widget<Text>(
        find.textContaining('闪电筛图 · '),
      );
      final framedShellBefore = tester.widget<FramedPhotoShell>(
        find.byKey(const ValueKey<String>('triage_card_tri_p_0_0')),
      );

      // 连续 25 帧慢速水平拖拽（模拟 120Hz 每帧 8ms，不触发滑出阈值）
      final startPoint = tester.getCenter(cardGestureFinder);
      final horizontalGesture = await tester.startGesture(startPoint);
      for (var frame = 0; frame < 25; frame++) {
        await horizontalGesture.moveBy(const Offset(2.4, 0.0));
        await tester.pump(const Duration(milliseconds: 8));
      }

      // 断言水平拖拽期间外层页面与内部静态卡面零重建
      expect(
        outerBuildCount - outerBeforeDrag,
        0,
        reason: '25 帧水平拖拽期间外层页面 build 次数增量必须严格 == 0',
      );
      expect(
        identical(
          topBarTextBefore,
          tester.widget<Text>(find.textContaining('闪电筛图 · ')),
        ),
        isTrue,
        reason: '25 帧水平拖拽期间 QuickTriagePage 顶栏不得整页重建（零 setState）',
      );
      expect(
        identical(
          framedShellBefore,
          tester.widget<FramedPhotoShell>(
            find.byKey(const ValueKey<String>('triage_card_tri_p_0_0')),
          ),
        ),
        isTrue,
        reason: '25 帧水平拖拽期间静态装裱卡面（ValueListenableBuilder.child）必须 100% 复用零重建',
      );

      // 确认拖拽中“保留”印章确实随 ValueNotifier 局部显现
      expect(find.text('保留'), findsWidgets);

      await horizontalGesture.up();
      await tester.pumpAndSettle();

      // 继续测试连续 25 帧慢速垂直上滑拖拽（模拟心动拖拽，不触发阈值）
      final outerBeforeVertical = outerBuildCount;
      final topBarBeforeVertical = tester.widget<Text>(
        find.textContaining('闪电筛图 · '),
      );
      final framedBeforeVertical = tester.widget<FramedPhotoShell>(
        find.byKey(const ValueKey<String>('triage_card_tri_p_0_0')),
      );

      final verticalGesture = await tester.startGesture(startPoint);
      for (var frame = 0; frame < 25; frame++) {
        await verticalGesture.moveBy(const Offset(0.0, -2.4));
        await tester.pump(const Duration(milliseconds: 8));
      }

      expect(
        outerBuildCount - outerBeforeVertical,
        0,
        reason: '25 帧垂直拖拽期间外层页面 build 次数增量必须严格 == 0',
      );
      expect(
        identical(
          topBarBeforeVertical,
          tester.widget<Text>(find.textContaining('闪电筛图 · ')),
        ),
        isTrue,
        reason: '25 帧垂直拖拽期间 QuickTriagePage 顶栏不得整页重建（零 setState）',
      );
      expect(
        identical(
          framedBeforeVertical,
          tester.widget<FramedPhotoShell>(
            find.byKey(const ValueKey<String>('triage_card_tri_p_0_0')),
          ),
        ),
        isTrue,
        reason: '25 帧垂直拖拽期间静态装裱卡面必须 100% 复用零重建',
      );

      await verticalGesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('连续快速 30 次待删/保留/心动/撤回压力连点：状态零错位、中途 0 次写盘、退出确认单次写盘', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final paths = <String>[];
      for (var i = 0; i < 24; i++) {
        paths.add(_writeTempPngSync(tempDir, 'rapid_$i.png'));
      }

      final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      final album = _buildTriageAlbum(paths);
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();
      await libraryStore.flushChanges();
      await interactionStore.flush();
      storageRig.clearLog();

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('open_triage_btn'),
                  onPressed: () {
                    Navigator.of(context).push<void>(
                      MaterialPageRoute<void>(
                        builder: (_) => QuickTriagePage(
                          albumId: album.albumId,
                          libraryStore: libraryStore,
                          interactionStore: interactionStore,
                        ),
                      ),
                    );
                  },
                  child: const Text('进入筛图'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_triage_btn')));
      await tester.pumpAndSettle();

      // 30 次混合操作序列（10 轮 × [待删, 保留, 撤回] / 含心动与撤回心动）
      // 模拟真实快速操作：每轮 5 步，共 6 轮 = 30 次点击：
      //   0: delete (idx+1, pending+1)
      //   1: keep   (idx+1)
      //   2: heart  (idx+1, heart+1)
      //   3: undo   (撤回 heart -> idx-1, heart-1)
      //   4: keep   (idx+1)
      // 每轮净前进 3 张，净增待删 1 张，6 轮总计 30 次操作：前进到 idx=18，待删 6 张！
      const opsPerRound = <Key>[
        Key('triage_delete_btn'),
        Key('triage_keep_btn'),
        Key('triage_heart_btn'),
        Key('triage_undo_btn'),
        Key('triage_keep_btn'),
      ];

      var totalOps = 0;
      for (var round = 0; round < 6; round++) {
        for (final key in opsPerRound) {
          await tester.tap(find.byKey(key));
          totalOps++;
          // 等待滑出动画完成（170ms）并跨过 400ms 防抖窗口检验是否发生中途写盘
          await tester.pump(const Duration(milliseconds: 220));
          await tester.pump(const Duration(milliseconds: 260));
        }
      }
      await tester.pumpAndSettle();

      expect(totalOps, 30);
      expect(tester.takeException(), isNull);
      // 验证状态零错位：第 19 张展示（索引 18 -> 19 / 24），待删计数严格 == 6
      expect(find.text('闪电筛图 · 19 / 24'), findsOneWidget);
      expect(find.text('待删 6'), findsOneWidget);

      // 严格核查：30 次压力连点中途磁盘写盘次数（先记录，跑完退出单次写盘后再统一断言）
      final midLibraryWrites = storageRig.writesFor('library_state.json').length;
      final midInteractionWrites =
          storageRig.writesFor('memories_state.json').length;
      expect(
        midLibraryWrites,
        0,
        reason: '30 次筛图连点中途 library_state.json 写盘必须为 0',
      );

      // 点击退出 -> 确认移入 30 天回收站 -> 验证仅触发单次写盘
      await tester.tap(find.byKey(const Key('triage_close_btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('triage_exit_confirm_sheet')), findsOneWidget);

      await tester.tap(find.byKey(const Key('triage_confirm_trash_btn')));
      await tester.pumpAndSettle();
      // 等待 350ms 防抖落盘 + GlassToast 消失
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump(const Duration(milliseconds: 1800));
      await tester.pumpAndSettle();

      expect(storageRig.writesFor('library_state.json').length, 1);
      expect(libraryStore.trashCount, 6);
      expect(libraryStore.albumById(album.albumId)!.photos.length, 18);

      // 断言整个 30 次连点中途 memories_state.json 写盘亦应严格为 0
      expect(
        midInteractionWrites,
        0,
        reason:
            '红队实锤缺陷：QuickTriagePage 在上滑心动与撤回心动时直接触发 MemoryInteractionStore 写盘 '
            '（实测 30 次连点中途触发 $midInteractionWrites 次 memories_state.json 写盘），违背筛图期间 0 磁盘写盘契约！',
      );
    });
  });

  // =========================================================================
  // 红队项目 2：PhotoComparePage 双向 TransformationController 锁步防死循环压测
  // =========================================================================
  group('红队 #2: PhotoComparePage 双向 TransformationController 锁步防死循环压测', () {
    testWidgets('高频交替 5.0x 缩放+偏移+复位+同步/独立切换+上下/左右布局切换：零死循环且严格对齐', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pA = _writeTempPngSync(tempDir, 'cmp_a.png');
      final pB = _writeTempPngSync(tempDir, 'cmp_b.png');
      final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      final album = _buildTriageAlbum(<String>[pA, pB], id: 'cmp_album');
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoComparePage(
            photoA: album.photos[0],
            photoB: album.photos[1],
            albumId: album.albumId,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await tester.pumpAndSettle();

      (TransformationController, TransformationController) readControllers() {
        final viewers = tester
            .widgetList<InteractiveViewer>(find.byType(InteractiveViewer))
            .toList(growable: false);
        expect(viewers.length, 2);
        return (
          viewers[0].transformationController!,
          viewers[1].transformationController!,
        );
      }

      final (ctrlA, ctrlB) = readControllers();

      // 1) 同步模式下 60 轮高频交替写入 A / B（覆盖 1.0x ~ 5.0x 缩放 + 正负平移）
      for (var step = 1; step <= 60; step++) {
        final scale = 1.0 + (step % 41) * 0.1; // 1.1x .. 5.0x
        final dx = (step.isEven ? 1 : -1) * (step * 3.25);
        final dy = (step % 3 == 0 ? -1 : 1) * (step * 2.125);
        final matrix = Matrix4.identity()
          ..translateByDouble(dx, dy, 0.0, 1.0)
          ..scaleByDouble(scale, scale, 1.0, 1.0);

        if (step.isEven) {
          ctrlA.value = matrix;
        } else {
          ctrlB.value = matrix;
        }
        expect(
          _maxMatrixDiff(ctrlA.value, ctrlB.value),
          lessThan(1e-6),
          reason: '同步模式第 $step 轮双侧矩阵误差必须 < 1e-6',
        );
      }
      await tester.pump();

      // 显式验证 5.0x 峰值缩放 + 偏移
      final maxZoom = Matrix4.identity()
        ..translateByDouble(-180.5, 96.25, 0.0, 1.0)
        ..scaleByDouble(5.0, 5.0, 1.0, 1.0);
      ctrlA.value = maxZoom;
      await tester.pump();
      expect(_maxMatrixDiff(ctrlA.value, ctrlB.value), lessThan(1e-6));
      expect(find.text('5.0×'), findsOneWidget);

      // 2) 切换上下/左右布局，验证控制器延续且再次交替缩放仍锁步
      await tester.tap(find.byKey(const Key('compare_layout_toggle_btn')));
      await tester.pumpAndSettle();
      final (ctrlA2, ctrlB2) = readControllers();
      expect(identical(ctrlA, ctrlA2), isTrue);
      expect(identical(ctrlB, ctrlB2), isTrue);

      final altZoom = Matrix4.identity()
        ..translateByDouble(64.0, -48.0, 0.0, 1.0)
        ..scaleByDouble(3.75, 3.75, 1.0, 1.0);
      ctrlB2.value = altZoom;
      await tester.pump();
      expect(_maxMatrixDiff(ctrlA2.value, ctrlB2.value), lessThan(1e-6));

      // 3) 快速双击复位 -> 双侧立即归位至单位矩阵
      final firstViewerCenter = tester.getCenter(
        find.byType(InteractiveViewer).first,
      );
      await tester.tapAt(firstViewerCenter);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(firstViewerCenter);
      await tester.pumpAndSettle();
      expect(_maxMatrixDiff(ctrlA2.value, Matrix4.identity()), lessThan(1e-6));
      expect(_maxMatrixDiff(ctrlB2.value, Matrix4.identity()), lessThan(1e-6));

      // 4) 切换为「独立缩放」模式：修改 A 绝不影响 B，修改 B 绝不影响 A
      await tester.tap(find.byKey(const Key('compare_sync_toggle_btn')));
      await tester.pumpAndSettle();
      expect(find.text('独立缩放'), findsOneWidget);

      final indepA = Matrix4.identity()
        ..translateByDouble(42.0, -28.0, 0.0, 1.0)
        ..scaleByDouble(3.5, 3.5, 1.0, 1.0);
      ctrlA2.value = indepA;
      await tester.pump();
      expect(
        _maxMatrixDiff(ctrlB2.value, Matrix4.identity()),
        0.0,
        reason: '独立模式下修改 A 侧绝不可影响 B 侧',
      );

      final indepB = Matrix4.identity()
        ..translateByDouble(-15.0, 30.0, 0.0, 1.0)
        ..scaleByDouble(2.0, 2.0, 1.0, 1.0);
      ctrlB2.value = indepB;
      await tester.pump();
      expect(
        _maxMatrixDiff(ctrlA2.value, indepA),
        0.0,
        reason: '独立模式下修改 B 侧绝不可影响 A 侧',
      );

      // 5) 切回「同步缩放」并再次切回原布局：双侧重新对齐
      await tester.tap(find.byKey(const Key('compare_sync_toggle_btn')));
      await tester.pumpAndSettle();
      expect(find.text('同步缩放'), findsOneWidget);
      expect(_maxMatrixDiff(ctrlA2.value, ctrlB2.value), lessThan(1e-6));

      await tester.tap(find.byKey(const Key('compare_layout_toggle_btn')));
      await tester.pumpAndSettle();
      expect(_maxMatrixDiff(ctrlA2.value, ctrlB2.value), lessThan(1e-6));
      expect(tester.takeException(), isNull);
    });

    testWidgets('同步模式微小矩阵增量 (5e-5) 红队精度攻击：双侧误差必须 < 1e-6', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final pA = _writeTempPngSync(tempDir, 'eps_a.png');
      final pB = _writeTempPngSync(tempDir, 'eps_b.png');
      final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      final album = _buildTriageAlbum(<String>[pA, pB], id: 'eps_album');
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoComparePage(
            photoA: album.photos[0],
            photoB: album.photos[1],
            albumId: album.albumId,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final viewers = tester
          .widgetList<InteractiveViewer>(find.byType(InteractiveViewer))
          .toList(growable: false);
      final ctrlA = viewers[0].transformationController!;
      final ctrlB = viewers[1].transformationController!;

      // 施加 5e-5 的微小缩放/平移增量（小于 1e-4 短路阈值但大于 1e-6 误差上限）
      final microDelta = Matrix4.identity()
        ..translateByDouble(5e-5, -5e-5, 0.0, 1.0)
        ..scaleByDouble(1.00005, 1.00005, 1.0, 1.0);
      ctrlA.value = microDelta;

      final diff = _maxMatrixDiff(ctrlA.value, ctrlB.value);
      expect(
        diff,
        lessThan(1e-6),
        reason:
            '红队实锤缺陷：PhotoComparePage._matricesNearlyEqual 短路阈值为 1e-4，'
            '导致微小变更 (5e-5) 被误判为相等而跳过同步，双侧矩阵误差达 $diff (> 1e-6)！',
      );
    });
  });

  // =========================================================================
  // 红队项目 3：无障碍减少动态效果（disableAnimations: true）流畅降级测试
  // =========================================================================
  group('红队 #3: disableAnimations: true 无障碍减少动态效果流畅降级测试', () {
    testWidgets(
      'QuickTriagePage / PhotoComparePage / VaultGatePage / TrashBinPage 全部交互立即落稳且零 pending timer 残留',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final paths = <String>[];
        for (var i = 0; i < 4; i++) {
          paths.add(_writeTempPngSync(tempDir, 'rm_$i.png'));
        }

        final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
        final interactionStore = MemoryInteractionStore();
        addTearDown(() {
          libraryStore.dispose();
          interactionStore.dispose();
        });

        final album = _buildTriageAlbum(paths, id: 'rm_album');
        await libraryStore.load(initialSeedAlbum: album);
        await interactionStore.load();

        Widget wrapReducedMotion(Widget child, {VaultStore? vaultStore}) {
          final app = MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(390, 844),
                devicePixelRatio: 1.0,
                disableAnimations: true,
              ),
              child: child,
            ),
          );
          if (vaultStore != null) {
            return VaultScope(notifier: vaultStore, child: app);
          }
          return app;
        }

        // --- 1) QuickTriagePage ---
        await tester.pumpWidget(
          wrapReducedMotion(
            QuickTriagePage(
              albumId: album.albumId,
              libraryStore: libraryStore,
              interactionStore: interactionStore,
            ),
          ),
        );
        await tester.pump();

        // 拖拽松手：在 disableAnimations: true 下应单帧立刻回弹归零不挂动画
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('triage_top_card_gesture'))),
        );
        await gesture.moveBy(const Offset(36, 0));
        await tester.pump();
        await gesture.up();
        await tester.pump();

        // 点击待删与保留：disableAnimations: true 应单帧立即可见下一张（无需等 170ms 动画）
        await tester.tap(find.byKey(const Key('triage_delete_btn')));
        await tester.pump();
        expect(find.text('闪电筛图 · 2 / 4'), findsOneWidget);
        expect(find.text('待删 1'), findsOneWidget);

        await tester.tap(find.byKey(const Key('triage_undo_btn')));
        await tester.pump();
        expect(find.text('闪电筛图 · 1 / 4'), findsOneWidget);

        await tester.tap(find.byKey(const Key('triage_keep_btn')));
        await tester.pump();
        expect(find.text('闪电筛图 · 2 / 4'), findsOneWidget);

        // --- 2) PhotoComparePage ---
        PhotoItem? eliminated;
        await tester.pumpWidget(
          wrapReducedMotion(
            PhotoComparePage(
              photoA: album.photos[0],
              photoB: album.photos[1],
              albumId: album.albumId,
              libraryStore: libraryStore,
              interactionStore: interactionStore,
              onEliminate: (p) => eliminated = p,
            ),
          ),
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('compare_layout_toggle_btn')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('compare_sync_toggle_btn')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('compare_eliminate_a_btn')));
        await tester.pump();
        expect(eliminated?.id, album.photos[0].id);

        // --- 3) VaultGatePage（含错误反馈 + 冷却倒计时 + 销毁取消周期 timer） ---
        var pinAttempts = 0;
        messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
          switch (call.method) {
            case 'getVaultStatus':
              return <String, Object?>{
                'initialized': true,
                'unlocked': false,
                'mode': 'none',
                'biometricAvailable': false,
                'biometricEnabled': false,
                'screenSecureEnabled': true,
                'lockoutRemainingMs': 0,
                'failedAttempts': pinAttempts,
              };
            case 'unlockWithPin':
              pinAttempts++;
              if (pinAttempts >= 2) {
                throw PlatformException(
                  code: 'vault_locked_cooldown',
                  details: <String, Object?>{
                    'lockoutRemainingMs': 30000,
                    'failedAttempts': 5,
                  },
                );
              }
              throw PlatformException(
                code: 'wrong_pin',
                details: <String, Object?>{'remainingAttempts': 4},
              );
          }
          return null;
        });

        final vaultStore = VaultStore();
        addTearDown(vaultStore.dispose);
        await vaultStore.refreshStatus();

        await tester.pumpWidget(
          wrapReducedMotion(
            VaultGatePage(
              libraryStore: libraryStore,
              interactionStore: interactionStore,
              vaultStore: vaultStore,
            ),
            vaultStore: vaultStore,
          ),
        );
        await tester.pump();

        // 输入 4 位错误 PIN（第 1 次 wrong_pin：reduceMotion=true 不播放抖动动画）
        for (final d in const <String>['1', '2', '3', '4']) {
          await tester.tap(find.byKey(Key('vault_pin_key_$d')));
          await tester.pump();
        }
        await tester.tap(find.byKey(const Key('vault_pin_submit')));
        await tester.pump();
        expect(find.textContaining('还可尝试 4 次'), findsOneWidget);

        // 第 2 次触发 30 秒冷却（启动 Timer.periodic）
        for (final d in const <String>['9', '9', '9', '9']) {
          await tester.tap(find.byKey(Key('vault_pin_key_$d')));
          await tester.pump();
        }
        await tester.tap(find.byKey(const Key('vault_pin_submit')));
        await tester.pump();
        expect(find.byKey(const Key('vault_gate_cooldown_text')), findsOneWidget);

        // --- 4) TrashBinPage（同时卸载 VaultGatePage 验证其 1s 周期 Timer 被 100% 释放） ---
        await libraryStore.softDeletePhotos(
          albumId: album.albumId,
          photoIds: <String>[album.photos[0].id, album.photos[1].id],
        );
        await libraryStore.flushChanges();

        await tester.pumpWidget(
          wrapReducedMotion(
            TrashBinPage(
              libraryStore: libraryStore,
              interactionStore: interactionStore,
            ),
          ),
        );
        await tester.pump();

        // 进入多选 -> 全选 -> 恢复
        await tester.tap(find.byKey(const Key('trash_select_toggle_btn')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('trash_select_all_btn')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('trash_restore_btn')));
        await tester.pump();
        await libraryStore.flushChanges();

        // 卸载全部页面（含清理 GlassToast 浮层）并检查零待处理 Timer 残留
        GlassToast.dismiss();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          binding.transientCallbackCount,
          0,
          reason: 'disableAnimations: true 卸载全部页面后不应有残留 Ticker / 动画帧回调',
        );
        expect(
          binding.hasScheduledFrame,
          isFalse,
          reason: 'disableAnimations: true 卸载全部页面后不应有挂起未决帧',
        );
        // Flutter test framework 会在 testWidgets 结束时严格断言 0 pending timers！
      },
    );

    testWidgets(
      'disableAnimations: true 隐式动画降级专项审计：VaultGatePage 圆点与 TrashBinPage 选中缩放应降级为 Duration.zero',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final p0 = _writeTempPngSync(tempDir, 'imp_0.png');
        final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
        final interactionStore = MemoryInteractionStore();
        addTearDown(() {
          libraryStore.dispose();
          interactionStore.dispose();
        });

        final album = _buildTriageAlbum(<String>[p0], id: 'imp_album');
        await libraryStore.load(initialSeedAlbum: album);
        await interactionStore.load();
        await libraryStore.softDeletePhotos(
          albumId: album.albumId,
          photoIds: <String>[album.photos.first.id],
        );
        await libraryStore.flushChanges();

        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(390, 844),
                disableAnimations: true,
              ),
              child: TrashBinPage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
              ),
            ),
          ),
        );
        await tester.pump();

        final trashScales = tester
            .widgetList<AnimatedScale>(find.byType(AnimatedScale))
            .toList(growable: false);
        expect(trashScales, isNotEmpty);

        // 切换到 VaultGatePage 检查 PIN 圆点 AnimatedContainer
        messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
          if (call.method == 'getVaultStatus') {
            return <String, Object?>{
              'initialized': true,
              'unlocked': false,
              'mode': 'none',
            };
          }
          return null;
        });
        final vaultStore = VaultStore();
        addTearDown(vaultStore.dispose);
        await vaultStore.refreshStatus();

        await tester.pumpWidget(
          VaultScope(
            notifier: vaultStore,
            child: MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(390, 844),
                  disableAnimations: true,
                ),
                child: VaultGatePage(
                  libraryStore: libraryStore,
                  interactionStore: interactionStore,
                  vaultStore: vaultStore,
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final pinDots = tester
            .widgetList<AnimatedContainer>(
              find.descendant(
                of: find.byKey(const Key('vault_pin_dots')),
                matching: find.byType(AnimatedContainer),
              ),
            )
            .toList(growable: false);
        expect(pinDots, isNotEmpty);

        expect(
          trashScales.first.duration,
          Duration.zero,
          reason:
              '红队发现：TrashBinPage.dart:897 AnimatedScale 在 disableAnimations: true 下'
              '仍固定使用 ${trashScales.first.duration.inMilliseconds}ms，未降级为 Duration.zero',
        );
        expect(
          pinDots.first.duration,
          Duration.zero,
          reason:
              '红队发现：VaultGatePage.dart:790 PIN 圆点 AnimatedContainer 在 disableAnimations: true 下'
              '仍固定使用 ${pinDots.first.duration.inMilliseconds}ms，未降级为 Duration.zero',
        );
      },
    );
  });

  // =========================================================================
  // 红队项目 4：P0-1 排他冻结并发轰炸 & 防死锁压测
  // =========================================================================
  group('红队 #4: P0-1 排他冻结并发轰炸 & 防 restore_in_progress 死锁压测', () {
    test('顺序幂等重入冻结期间并发轰炸 0 写盘逃逸；冻结态 reloadFromDisk 先释放再读盘，随后新写盘 100% 成功无死锁', () async {
      storageRig.enforceNativeFreezeGate = true;
      final p0 = await writeTempTestPhoto(tempDir, fileName: 'frz_0.png');
      final p1 = await writeTempTestPhoto(tempDir, fileName: 'frz_1.png');

      final libraryStore = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _instantPalette,
      );
      final interactionStore = MemoryInteractionStore(
        useDetailedStorage: true,
      );
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      final initialAlbum = _buildTriageAlbum(<String>[p0, p1], id: 'frz_a');
      await libraryStore.load(initialSeedAlbum: initialAlbum);
      await interactionStore.load();
      libraryStore.updateCoupleLabel('初始情侣');
      interactionStore.addHeart(initialAlbum.photos[0].id);
      await libraryStore.flushChanges();
      await interactionStore.flush();
      storageRig.clearLog();

      // 1) 故意连调两次 beginExclusiveStorageFreeze() 验证幂等性（原生仅 0->1 一次）
      await libraryStore.beginExclusiveStorageFreeze();
      await libraryStore.beginExclusiveStorageFreeze();
      await interactionStore.beginExclusiveStorageFreeze();
      await interactionStore.beginExclusiveStorageFreeze();

      expect(storageRig.enterFreezeCalls, 1, reason: '重复进入冻结必须幂等，原生仅调用一次');
      expect(storageRig.freezeCount, 1);
      expect(libraryStore.isStorageFrozen, isTrue);
      expect(interactionStore.isStorageFrozen, isTrue);
      expect(PhotoPaletteExtractor.isPaused, isTrue);

      // 2) 冻结期间并发轰炸：scheduleSave / softDeletePhotos / 取色 / addHeart / addWhisper / flush
      PhotoPaletteExtractor.clearCache();
      final pausedPaletteFuture = PhotoPaletteExtractor.extractFromPath(p0);
      libraryStore.updateCoupleLabel('冻结期间非法脏写');
      await expectLater(
        libraryStore.softDeletePhotos(
          albumId: initialAlbum.albumId,
          photoIds: <String>[initialAlbum.photos[0].id],
        ),
        throwsA(
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
        ),
        reason: '冻结态调用 softDeletePhotos 必须拒绝并抛出 AlbumDeletionException(committed: false)',
      );
      expect(
        libraryStore.albumById(initialAlbum.albumId)?.photos.length,
        2,
        reason: '冻结态软删被拒绝后原相册照片必须完好无损',
      );
      expect(
        libraryStore.trashCount,
        0,
        reason: '冻结态软删被拒绝后绝不能误入回收站',
      );
      await libraryStore.flushChanges();
      await libraryStore.flush();
      interactionStore.addHeart(initialAlbum.photos[1].id);
      interactionStore.addWhisper(
        photoId: initialAlbum.photos[1].id,
        author: '红队',
        text: '冻结期间悄悄话轰炸',
      );
      await interactionStore.flush();

      // 跨越 350ms/400ms 防抖周期，确保没有任何定时写盘逃逸
      await Future<void>.delayed(const Duration(milliseconds: 520));

      expect(
        storageRig.writesDuringFreeze,
        0,
        reason: '排他冻结期间必须严格 0 次磁盘写盘逃逸',
      );
      expect(storageRig.allWrites, isEmpty);
      expect(
        PhotoPaletteExtractor.activeExtractionCount,
        0,
        reason: '冻结期间后台取色必须保持暂停',
      );

      // 3) 模拟原生备份原子切盘：替换磁盘 JSON 为恢复后的全新图库
      final restoredAlbum = _buildTriageAlbum(<String>[p1], id: 'restored_a');
      storageRig.files['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': 3,
        'categories': const <String>['旅行', '日常'],
        'coupleLabel': '恢复后的画廊',
        'anniversaryDate': '2024.05.20',
        'themeAtmosphere': 'morning_light',
        'galleryTheme': 'sea_salt',
        'albums': <Map<String, dynamic>>[restoredAlbum.toJson()],
      });
      storageRig.files['memories_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': 3,
        'hearts': <String, int>{restoredAlbum.photos.first.id: 7},
        'whispers': <String, List<Map<String, dynamic>>>{},
        'hasDiscoveredFlip': true,
      });

      // 4) 在冻结态直接调用 reloadFromDisk() + endExclusiveStorageFreeze()
      await libraryStore.reloadFromDisk();
      await interactionStore.reloadFromDisk();
      await interactionStore.endExclusiveStorageFreeze();
      await libraryStore.endExclusiveStorageFreeze();

      // 严格校验原生调用时序：exitStorageFreeze 必须在 readDetailed/read 之前完成！
      final exitIdx = storageRig.callLog.indexWhere(
        (e) => e.method == 'exitStorageFreeze',
      );
      final readAfterFreezeIdx = storageRig.callLog.indexWhere(
        (e) => e.method == 'readDetailed' || e.method == 'read',
      );
      expect(exitIdx, greaterThanOrEqualTo(0));
      expect(readAfterFreezeIdx, greaterThan(exitIdx));
      expect(storageRig.exitFreezeCalls, 1, reason: '释放原生冻结同样应保持幂等');
      expect(storageRig.freezeCount, 0);

      // 断言恢复后的新状态加载完整且零错误
      expect(libraryStore.coupleLabel, '恢复后的画廊');
      expect(libraryStore.albums.length, 1);
      expect(libraryStore.albums.first.albumId, 'restored_a');
      expect(libraryStore.lastPersistenceError, isNull);
      expect(
        interactionStore.extraHeartsFor(restoredAlbum.photos.first.id),
        7,
      );
      expect(interactionStore.lastPersistenceError, isNull);

      // 冻结解除后，之前挂起的取色任务应顺利放行完成
      final extracted = await pausedPaletteFuture.timeout(
        const Duration(seconds: 5),
      );
      expect(extracted.primaryHex, startsWith('#'));

      // 5) 立即执行新写盘 -> 必须 100% 成功，绝无 restore_in_progress 死锁！
      storageRig.clearLog();
      libraryStore.updateCoupleLabel('恢复后首次新写盘');
      await libraryStore.flushChanges();
      interactionStore.addHeart(restoredAlbum.photos.first.id);
      await interactionStore.flush();

      expect(libraryStore.lastPersistenceError, isNull);
      expect(interactionStore.lastPersistenceError, isNull);
      expect(storageRig.writesFor('library_state.json').length, 1);
      expect(storageRig.writesFor('memories_state.json').length, 1);
      expect(
        storageRig.files['library_state.json'],
        contains('恢复后首次新写盘'),
      );
    });

    test('并发（非顺序 await）重入 beginExclusiveStorageFreeze() 时第二次调用不得抢跑于原生冻结完成前返回', () async {
      storageRig.enforceNativeFreezeGate = true;
      storageRig.enterFreezeDelay = const Duration(milliseconds: 80);
      storageRig.enterFreezeCompleted = Completer<void>();

      final libraryStore = AlbumLibraryStore(
        useDetailedStorage: true,
        extractPalette: _instantPalette,
      );
      addTearDown(libraryStore.dispose);
      await libraryStore.load();

      var secondReturnedBeforeNativeCompleted = false;
      final f1 = libraryStore.beginExclusiveStorageFreeze();
      final f2 = libraryStore.beginExclusiveStorageFreeze().then((_) {
        if (!storageRig.enterFreezeCompleted!.isCompleted) {
          secondReturnedBeforeNativeCompleted = true;
        }
      });

      await Future.wait<void>(<Future<void>>[f1, f2]);
      await libraryStore.endExclusiveStorageFreeze();

      expect(
        secondReturnedBeforeNativeCompleted,
        isFalse,
        reason:
            '红队并发竞态实锤：AlbumLibraryStore.beginExclusiveStorageFreeze() '
            '并发重入时仅检查 bool _nativeFreezeHeld 而未 await 在途 freeze Future，'
            '导致第二次调用在原生 enterStorageFreeze 完成前即抢跑返回！',
      );
    });

    test(
      '项 2 底层故障注入：enterStorageFreeze 返回 false / null / PlatformException 均抛 StorageFreezeException 且不死锁、不误调 exit、图库可写且取色恢复，恢复正常后可成功冻结并归零',
      () async {
        storageRig.enforceNativeFreezeGate = true;
        final p0 = _writeTempPngSync(tempDir, 'frz_fail_0.png');
        final libraryStore = AlbumLibraryStore(
          useDetailedStorage: true,
          extractPalette: _instantPalette,
        );
        addTearDown(libraryStore.dispose);
        await libraryStore.load(
          initialSeedAlbum: _buildTriageAlbum(<String>[p0], id: 'frz_fail_a'),
        );
        await libraryStore.flushChanges();
        storageRig.clearLog();
        storageRig.resetFreezeCounters();

        final faultCases = <({
          String label,
          Future<Object?> Function() handler,
          String expectedCode,
          String expectedMessage,
          bool testConcurrentReentry,
        })>[
          (
            label: '返回 false',
            handler: () async => false,
            expectedCode: 'storage_busy',
            expectedMessage: '存储正忙，稍后重试',
            testConcurrentReentry: true,
          ),
          (
            label: '返回 null',
            handler: () async => null,
            expectedCode: 'storage_busy',
            expectedMessage: '存储正忙，稍后重试',
            testConcurrentReentry: false,
          ),
          (
            label: '抛 PlatformException(storage_busy)',
            handler: () async => throw PlatformException(
              code: 'storage_busy',
              message: 'busy',
            ),
            expectedCode: 'storage_busy',
            expectedMessage: '存储正忙，稍后重试',
            testConcurrentReentry: false,
          ),
          (
            label: '抛 PlatformException(io_error)',
            handler: () async => throw PlatformException(
              code: 'io_error',
              message: 'channel failed',
            ),
            expectedCode: 'io_error',
            expectedMessage: DiagnosticLogService.describeStructuredError(
              'io_error',
            ),
            testConcurrentReentry: false,
          ),
        ];

        for (var i = 0; i < faultCases.length; i++) {
          final c = faultCases[i];
          storageRig.clearLog();
          storageRig.resetFreezeCounters();
          storageRig.enterFreezeDelay = c.testConcurrentReentry
              ? const Duration(milliseconds: 30)
              : Duration.zero;
          storageRig.enterStorageFreezeOverride = c.handler;

          // 在进入冻结前制造一笔挂起修改，验证失败后本地同步恢复状态不丢待写调度
          libraryStore.updateCoupleLabel('冻结故障前待写_$i');

          if (c.testConcurrentReentry) {
            // 并发重入遇失败：两次调用均须收到 StorageFreezeException 且零死锁
            final results = await Future.wait<Object?>(<Future<Object?>>[
              libraryStore.beginExclusiveStorageFreeze().then<Object?>(
                (_) => null,
                onError: (Object err) => err,
              ),
              libraryStore.beginExclusiveStorageFreeze().then<Object?>(
                (_) => null,
                onError: (Object err) => err,
              ),
            ]);
            for (final err in results) {
              expect(err, isA<StorageFreezeException>(), reason: c.label);
              final freezeErr = err! as StorageFreezeException;
              expect(freezeErr.errorCode, c.expectedCode);
              expect(freezeErr.message, c.expectedMessage);
            }
          } else {
            await expectLater(
              libraryStore.beginExclusiveStorageFreeze(),
              throwsA(
                isA<StorageFreezeException>()
                    .having((e) => e.errorCode, 'errorCode', c.expectedCode)
                    .having((e) => e.message, 'message', c.expectedMessage),
              ),
              reason: '故障模式 [${c.label}] 必须抛出 StorageFreezeException',
            );
          }

          // 失败后本地冻结态、取色开关均立即同步恢复，且绝未误调 exitStorageFreeze
          expect(libraryStore.isStorageFrozen, isFalse, reason: c.label);
          expect(PhotoPaletteExtractor.isPaused, isFalse, reason: c.label);
          expect(storageRig.exitFreezeCalls, 0, reason: c.label);
          expect(storageRig.freezeCount, 0, reason: c.label);

          // 图库仍可写（此前待写与新修改均可正常落盘）
          libraryStore.updateCoupleLabel('故障恢复后可写_$i');
          await libraryStore.flushChanges();
          expect(libraryStore.lastPersistenceError, isNull, reason: c.label);
          expect(
            storageRig.files['library_state.json'],
            contains('故障恢复后可写_$i'),
            reason: c.label,
          );

          // 取色管线已恢复可执行
          PhotoPaletteExtractor.clearCache();
          final palette = await PhotoPaletteExtractor.extractFromPath(p0);
          expect(palette.isFallback, isFalse, reason: c.label);
        }

        // 恢复原生 enterStorageFreeze -> true，验证同一实例正常冻结、重载与计数归零
        storageRig.enterFreezeDelay = Duration.zero;
        storageRig.enterStorageFreezeOverride = null;
        storageRig.clearLog();
        storageRig.resetFreezeCounters();

        await libraryStore.beginExclusiveStorageFreeze();
        expect(libraryStore.isStorageFrozen, isTrue);
        expect(PhotoPaletteExtractor.isPaused, isTrue);
        expect(storageRig.enterFreezeCalls, 1);
        expect(storageRig.freezeCount, 1);

        await libraryStore.endExclusiveStorageFreeze();
        expect(libraryStore.isStorageFrozen, isFalse);
        expect(PhotoPaletteExtractor.isPaused, isFalse);
        expect(storageRig.enterFreezeCalls, 1);
        expect(storageRig.exitFreezeCalls, 1);
        expect(storageRig.freezeCount, 0);

        libraryStore.updateCoupleLabel('正常解冻后可写');
        await libraryStore.flushChanges();
        expect(
          storageRig.files['library_state.json'],
          contains('正常解冻后可写'),
        );
      },
    );

    testWidgets(
      '项 2 端到端故障注入：GallerySettingsSheet 遇 enterStorageFreeze 返回 false/null/PlatformException 中止恢复（commitRestore==0、exit==0、提示清晰、可写且取色恢复），随后恢复正常成功整库恢复且冻结计数归零',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        storageRig.enforceNativeFreezeGate = true;
        final p0 = _writeTempPngSync(tempDir, 'gs_frz_0.png');
        final p1 = _writeTempPngSync(tempDir, 'gs_frz_1.png');

        final libraryStore = AlbumLibraryStore(
          useDetailedStorage: true,
          extractPalette: _instantPalette,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: true,
        );
        addTearDown(() {
          libraryStore.dispose();
          interactionStore.dispose();
        });

        final initialAlbum = _buildTriageAlbum(<String>[p0], id: 'gs_frz_init');
        await libraryStore.load(initialSeedAlbum: initialAlbum);
        await interactionStore.load();
        await libraryStore.flushChanges();
        await interactionStore.flush();

        const backupChannel = MethodChannel('couple_photo_prototype/backup');
        const backupProgressChannel = MethodChannel(
          'couple_photo_prototype/backup_progress',
        );
        var inspectCalls = 0;
        var commitRestoreCalls = 0;
        var cancelRestoreCalls = 0;

        final restoredAlbum = _buildTriageAlbum(
          <String>[p1],
          id: 'gs_frz_restored',
        );

        messenger.setMockMethodCallHandler(
          backupProgressChannel,
          (call) async => null,
        );
        messenger.setMockMethodCallHandler(backupChannel, (call) async {
          switch (call.method) {
            case 'inspectBackup':
              inspectCalls++;
              return <String, Object?>{
                'status': 'ready',
                'sessionId': 'sess_freeze_test_$inspectCalls',
                'albumCount': 1,
                'photoCount': 1,
                'motionPhotoCount': 0,
                'whisperCount': 0,
                'customAudioCount': 0,
                'isEncrypted': false,
                'requiresPassphrase': false,
                'hasVault': false,
                'localHasVault': false,
              };
            case 'commitRestore':
              commitRestoreCalls++;
              // 模拟原生在持有排他冻结态下完成原子切盘
              storageRig.files['library_state.json'] = jsonEncode(
                <String, dynamic>{
                  'schemaVersion': 3,
                  'categories': const <String>['旅行', '日常'],
                  'coupleLabel': '恢复成功的新画廊',
                  'anniversaryDate': '2024.05.20',
                  'themeAtmosphere': 'morning_light',
                  'galleryTheme': 'warm_paper',
                  'albums': <Map<String, dynamic>>[restoredAlbum.toJson()],
                },
              );
              storageRig.files['memories_state.json'] = jsonEncode(
                <String, dynamic>{
                  'schemaVersion': 3,
                  'hearts': <String, int>{restoredAlbum.photos.first.id: 5},
                  'whispers': <String, List<Map<String, dynamic>>>{},
                  'hasDiscoveredFlip': true,
                },
              );
              return <String, Object?>{'status': 'success'};
            case 'cancelRestore':
              cancelRestoreCalls++;
              return true;
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(backupChannel, null);
          messenger.setMockMethodCallHandler(backupProgressChannel, null);
        });

        final backupService = BackupArchiveService(channel: backupChannel);
        var restoredCallbackCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings_freeze_btn'),
                    onPressed: () {
                      showGallerySettingsSheet(
                        context,
                        libraryStore: libraryStore,
                        interactionStore: interactionStore,
                        theme: AdaptivePhotoTheme.fromGalleryTheme(
                          themeId: GalleryThemeId.warmPaper,
                        ),
                        backupService: backupService,
                        onRestored: () => restoredCallbackCount++,
                      );
                    },
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_settings_freeze_btn')));
        await tester.pumpAndSettle();

        Future<void> triggerRestoreAndConfirm() async {
          final restoreBtn = find.byKey(
            const Key('settings_restore_backup_btn'),
          );
          await tester.ensureVisible(restoreBtn);
          await tester.tap(restoreBtn);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('backup_restore_preview_dialog')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('backup_restore_confirm_btn')));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
        }

        final uiFaultCases = <({
          String label,
          Future<Object?> Function() handler,
          String expectedToast,
        })>[
          (
            label: 'enterStorageFreeze -> false',
            handler: () async => false,
            expectedToast: '存储正忙，稍后重试',
          ),
          (
            label: 'enterStorageFreeze -> null',
            handler: () async => null,
            expectedToast: '存储正忙，稍后重试',
          ),
          (
            label: 'enterStorageFreeze -> PlatformException(storage_busy)',
            handler: () async => throw PlatformException(
              code: 'storage_busy',
              message: 'busy',
            ),
            expectedToast: '存储正忙，稍后重试',
          ),
          (
            label: 'enterStorageFreeze -> PlatformException(io_error)',
            handler: () async => throw PlatformException(
              code: 'io_error',
              message: 'native io failed',
            ),
            expectedToast: DiagnosticLogService.describeStructuredError(
              'io_error',
            ),
          ),
        ];

        for (var i = 0; i < uiFaultCases.length; i++) {
          final c = uiFaultCases[i];
          GlassToast.dismiss();
          await tester.pump();

          storageRig.clearLog();
          storageRig.resetFreezeCounters();
          storageRig.enterStorageFreezeOverride = c.handler;
          final cancelBefore = cancelRestoreCalls;

          await triggerRestoreAndConfirm();

          // 1) 严禁调用 commitRestore，且不误调 exitStorageFreeze
          expect(commitRestoreCalls, 0, reason: c.label);
          expect(cancelRestoreCalls, cancelBefore + 1, reason: c.label);
          expect(storageRig.exitFreezeCalls, 0, reason: c.label);
          expect(storageRig.freezeCount, 0, reason: c.label);

          // 2) 界面明确提示存储正忙或对应通道错误文案
          expect(find.text(c.expectedToast), findsOneWidget, reason: c.label);

          // 3) 两套 Store 与取色管线均未滞留在冻结态
          expect(libraryStore.isStorageFrozen, isFalse, reason: c.label);
          expect(interactionStore.isStorageFrozen, isFalse, reason: c.label);
          expect(PhotoPaletteExtractor.isPaused, isFalse, reason: c.label);

          // 4) 图库依然可写，取色依然正常执行
          libraryStore.updateCoupleLabel('UI冻结失败后仍可写_$i');
          await libraryStore.flushChanges();
          expect(
            storageRig.files['library_state.json'],
            contains('UI冻结失败后仍可写_$i'),
            reason: c.label,
          );
          PhotoPaletteExtractor.clearCache();
          final extracted = await tester.runAsync(
            () => PhotoPaletteExtractor.extractFromPath(p0),
          );
          expect(extracted, isNotNull, reason: c.label);
          expect(extracted!.isFallback, isFalse, reason: c.label);

          // 清掉当前 Toast，避免 1600ms 计时器跨轮干扰
          GlassToast.dismiss();
          await tester.pump();
        }

        // 5) 在同一实例恢复 enterStorageFreeze -> true，执行一次正常整库恢复！
        storageRig.enterStorageFreezeOverride = null;
        storageRig.clearLog();
        storageRig.resetFreezeCounters();

        await triggerRestoreAndConfirm();
        await tester.pumpAndSettle();

        expect(commitRestoreCalls, 1);
        expect(restoredCallbackCount, 1);
        expect(storageRig.enterFreezeCalls, 1, reason: '正常恢复必须恰好进入原生冻结 1 次');
        expect(storageRig.exitFreezeCalls, 1, reason: '正常恢复必须恰好释放原生冻结 1 次');
        expect(storageRig.freezeCount, 0, reason: '恢复完成后原生冻结计数必须归零');
        expect(libraryStore.isStorageFrozen, isFalse);
        expect(interactionStore.isStorageFrozen, isFalse);
        expect(PhotoPaletteExtractor.isPaused, isFalse);
        expect(libraryStore.coupleLabel, '恢复成功的新画廊');
        expect(libraryStore.albums.single.albumId, 'gs_frz_restored');
        expect(
          interactionStore.extraHeartsFor(restoredAlbum.photos.first.id),
          5,
        );

        // 恢复完成后立刻再写盘验证零死锁
        libraryStore.updateCoupleLabel('恢复后立即可写');
        await libraryStore.flushChanges();
        expect(libraryStore.lastPersistenceError, isNull);
        expect(
          storageRig.files['library_state.json'],
          contains('恢复后立即可写'),
        );

        // 清理浮层并确认无异常与无待处理定时器
        GlassToast.dismiss();
        await tester.pump();
        expect(tester.takeException(), isNull);
      },
    );

    test(
      '阶段 3 并发红队：_enqueueTrashMutation 并发串行队列在单次 disk_full 失败后精准回滚且不毒化后续任务，冻结态全回收站接口严格拒绝',
      () async {
        storageRig.enforceNativeFreezeGate = true;
        final p0 = await writeTempTestPhoto(tempDir, fileName: 'q_0.png');
        final p1 = await writeTempTestPhoto(tempDir, fileName: 'q_1.png');
        final p2 = await writeTempTestPhoto(tempDir, fileName: 'q_2.png');

        final libraryStore = AlbumLibraryStore(
          useDetailedStorage: true,
          extractPalette: _instantPalette,
        );
        addTearDown(libraryStore.dispose);

        final album = _buildTriageAlbum(<String>[p0, p1, p2], id: 'queue_a');
        await libraryStore.load(initialSeedAlbum: album);
        await libraryStore.flushChanges();

        var writeAttempt = 0;
        storageRig.writeDetailedOverride = (fileName, content) async {
          writeAttempt++;
          // 第 1 次（并发第 1 条任务）注入 disk_full，验证精准回滚且不毒化队列中排队的第 2、3 条任务
          if (writeAttempt == 1) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return <String, Object?>{'ok': false, 'errorCode': 'disk_full'};
          }
          return <String, Object?>{'ok': true};
        };

        // 同帧并发发起 3 个回收站队列操作（不逐个 await，验证 FIFO 串行且失败不毒化）
        Object? err1;
        final f1 = libraryStore
            .softDeletePhotos(
              albumId: album.albumId,
              photoIds: <String>[album.photos[0].id],
            )
            .then<String?>((v) => v, onError: (Object e) {
              err1 = e;
              return null;
            });
        final f2 = libraryStore.softDeletePhotos(
          albumId: album.albumId,
          photoIds: <String>[album.photos[1].id],
        );
        final f3 = libraryStore.softDeletePhotos(
          albumId: album.albumId,
          photoIds: <String>[album.photos[2].id],
        );

        await f1;
        final batch2 = await f2;
        final batch3 = await f3;

        expect(
          err1,
          isA<AlbumDeletionException>().having(
            (e) => e.committed,
            'committed',
            isFalse,
          ),
          reason: '第 1 次写盘 disk_full 必须精准回滚并抛 committed: false',
        );
        expect(batch2, isNotNull);
        expect(batch3, isNotNull);
        final remaining = libraryStore.albumById(album.albumId)!.photos;
        expect(
          remaining.map((p) => p.id).toList(),
          <String>[album.photos[0].id],
          reason: '仅第 1 张照片回滚保留，第 2、3 张排队任务必须正常提交成功',
        );
        expect(libraryStore.trashCount, 2);

        // 冻结态下全部回收站写接口必须严格抛出 AlbumDeletionException(committed: false) 且 0 写盘逃逸
        storageRig.writeDetailedOverride = null;
        storageRig.clearLog();
        await libraryStore.beginExclusiveStorageFreeze();

        final trashIds = libraryStore.trashItems
            .map((e) => e.id)
            .toList(growable: false);
        await expectLater(
          libraryStore.softDeleteAlbum(album.albumId),
          throwsA(
            isA<AlbumDeletionException>().having(
              (e) => e.committed,
              'committed',
              isFalse,
            ),
          ),
        );
        await expectLater(
          libraryStore.restoreTrashItems(trashIds),
          throwsA(
            isA<AlbumDeletionException>().having(
              (e) => e.committed,
              'committed',
              isFalse,
            ),
          ),
        );
        await expectLater(
          libraryStore.purgeTrashItems(<String>[trashIds.first]),
          throwsA(
            isA<AlbumDeletionException>().having(
              (e) => e.committed,
              'committed',
              isFalse,
            ),
          ),
        );
        await expectLater(
          libraryStore.emptyTrash(),
          throwsA(
            isA<AlbumDeletionException>().having(
              (e) => e.committed,
              'committed',
              isFalse,
            ),
          ),
        );
        expect(storageRig.writesDuringFreeze, 0);
        expect(storageRig.allWrites, isEmpty);
        expect(libraryStore.albumById(album.albumId)!.photos.length, 1);
        expect(libraryStore.trashCount, 2);

        await libraryStore.endExclusiveStorageFreeze();
      },
    );

    test(
      '阶段 3 并发红队：在途 softDeletePhotos 写盘期间并发进入排他冻结（如导出备份）不得发生「抛 committed:false 却未回滚且已落盘」事务脑裂',
      () async {
        storageRig.enforceNativeFreezeGate = true;
        final p0 = await writeTempTestPhoto(tempDir, fileName: 'race_0.png');
        final p1 = await writeTempTestPhoto(tempDir, fileName: 'race_1.png');

        final libraryStore = AlbumLibraryStore(
          useDetailedStorage: true,
          extractPalette: _instantPalette,
        );
        addTearDown(libraryStore.dispose);

        final album = _buildTriageAlbum(<String>[p0, p1], id: 'race_a');
        await libraryStore.load(initialSeedAlbum: album);
        await libraryStore.flushChanges();
        storageRig.clearLog();

        final writeEntered = Completer<void>();
        final allowWriteFinish = Completer<void>();
        var hooked = false;
        storageRig.writeDetailedOverride = (fileName, content) async {
          if (!hooked && fileName == 'library_state.json') {
            hooked = true;
            if (!writeEntered.isCompleted) writeEntered.complete();
            await allowWriteFinish.future;
          }
          return <String, Object?>{'ok': true};
        };

        // 1) 启动 softDeletePhotos，并在原生 writeDetailed 正在落盘时挂起
        Object? caught;
        String? batchId;
        final deleteDone = libraryStore
            .softDeletePhotos(
              albumId: album.albumId,
              photoIds: <String>[album.photos[0].id],
            )
            .then<void>(
              (value) => batchId = value,
              onError: (Object error) => caught = error,
            );
        await writeEntered.future;

        // 2) 写盘尚未返回时并发进入排他冻结（模拟离线导出备份：结束仅调 endExclusiveStorageFreeze，不调 reloadFromDisk）
        final freezeFuture = libraryStore.beginExclusiveStorageFreeze();
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // 3) 放行原生 writeDetailed，让该在途写盘真实落盘完成
        allowWriteFinish.complete();
        await freezeFuture;
        await deleteDone;

        // 4) 校验绝对事务一致性不变量：
        //    磁盘已写入且写盘真实返回 ok:true 时，绝不允许出现「对外抛 committed:false 却不回滚内存且磁盘已删除」的脑裂！
        final diskState =
            jsonDecode(storageRig.files['library_state.json']!)
                as Map<String, dynamic>;
        final diskAlbums = diskState['albums'] as List<dynamic>;
        final diskPhotos =
            (diskAlbums.first as Map<String, dynamic>)['photos'] as List<dynamic>;
        final diskTrash =
            (diskState['trashItems'] as List<dynamic>?) ?? const <dynamic>[];
        final memPhotos = libraryStore.albumById(album.albumId)!.photos.length;
        final memTrash = libraryStore.trashCount;

        if (caught != null) {
          // 如果对外宣称失败（committed: false），内存与磁盘都必须保持 2 张原图、0 条回收站！
          expect(
            caught,
            isA<AlbumDeletionException>().having(
              (e) => e.committed,
              'committed',
              isFalse,
            ),
          );
          expect(
            memPhotos,
            2,
            reason:
                '红队实锤 P1 并发脑裂：softDeletePhotos 抛出 committed:false，'
                '但内存相册未回滚（memPhotos=$memPhotos, memTrash=$memTrash, '
                'diskPhotos=${diskPhotos.length}, diskTrash=${diskTrash.length}）！',
          );
          expect(memTrash, 0);
          expect(diskPhotos.length, 2);
          expect(diskTrash.length, 0);
        } else {
          // 如果让已发出的在途写盘如实提交，则 batchId、内存与磁盘必须三方强一致！
          expect(batchId, isNotNull);
          expect(memPhotos, 1);
          expect(memTrash, 1);
          expect(diskPhotos.length, 1);
          expect(diskTrash.length, 1);
        }

        expect(
          storageRig.writesDuringFreeze,
          0,
          reason: '进入原生排他冻结后严禁任何新写盘逃逸',
        );

        // 5) 模拟导出结束仅解冻（不 reloadFromDisk），断言不触发无意义的冗余补写
        final writesBeforeUnfreeze = storageRig.writesFor(
          'library_state.json',
        ).length;
        storageRig.writeDetailedOverride = null;
        await libraryStore.endExclusiveStorageFreeze();
        await Future<void>.delayed(const Duration(milliseconds: 450));
        expect(
          storageRig.writesFor('library_state.json').length,
          writesBeforeUnfreeze,
          reason: '已提交快照在解除冻结后不应因 _persistedVersion 未更新而触发冗余二次写盘',
        );
      },
    );
  });

  // =========================================================================
  // 红队项目 5：千图级快照解析、胶囊缓存命中、主题切换与内存回收压测
  // =========================================================================
  group('红队 #5: 千图级快照解析、胶囊缓存命中、主题切换与内存回收压测', () {
    test('超过 250KB (400 张照片) library_state.json 冷启 >=200KB Isolate 解码与大快照写盘完整无损', () async {
      final baseEpoch = DateTime(2025, 1, 1, 10, 0).millisecondsSinceEpoch;
      final albumsJson = <Map<String, dynamic>>[];

      // 构造 8 本相册 × 50 张照片 = 400 张照片，丰富元数据使体积稳超 250KB
      for (var a = 0; a < 8; a++) {
        final photosJson = <Map<String, dynamic>>[];
        for (var i = 0; i < 50; i++) {
          final idx = a * 50 + i;
          final sha = idx.toRadixString(16).padLeft(64, 'a');
          final dHash = idx.toRadixString(16).padLeft(16, '0');
          photosJson.add(<String, dynamic>{
            'id': 'mega_p_$idx',
            'assetPath': '/data/user/0/app/files/user_photos/mega_$idx.photo',
            'timeLabel': '14:${(i % 60).toString().padLeft(2, '0')}',
            'dateLabel': '2025.05.${((i % 28) + 1).toString().padLeft(2, '0')}',
            'caption':
                '千图级冷启性能压测回忆卡片编号 #$idx —— 记录海风、余晖与并肩走过的胶片颗粒光影片段',
            'aspectHint': i.isEven ? 'portrait' : 'landscape',
            'location': '滨海灯塔日落观景长廊第 $a 展区',
            'weatherTag': '晴 · 微风 24°C',
            'exifTag': '35mm · Portra 400 · f/2.8 · 1/500s',
            'exifSummary': '35mm · f/2.8 · ISO 400 · 1/500s',
            'initialHearts': (idx % 5) + 1,
            'createdAtMs': baseEpoch + idx * 1000,
            'takenAtMs': baseEpoch + idx * 1000,
            'capturedAtEpochMs': baseEpoch + idx * 1000,
            'takenTimeSource': 'exif',
            'mediaType': i % 10 == 0 ? 'motion_photo' : 'still',
            'sha256': sha,
            'dHash': dHash,
            'fileSizeBytes': 1024 * 1024 + idx * 512,
            'motionWidth': 1440,
            'motionHeight': 1920,
            'motionRotation': 0,
            'isLightTone': true,
            'paletteVersion': PhotoItem.currentPaletteVersion,
            'primaryAuraHex': '#FAF7F2',
            'secondaryAuraHex': '#F3EDE4',
            'highlightAuraHex': '#B56576',
            'presetWhispers': <Map<String, dynamic>>[
              <String, dynamic>{
                'author': '小满',
                'text': '第 $idx 帧：那一天的风很温柔，光线刚刚好落在你的肩上。',
                'timeLabel': '18:20',
              },
            ],
          });
        }
        albumsJson.add(<String, dynamic>{
          'albumId': 'mega_album_$a',
          'title': '大型压测相册 #$a',
          'date': '2025.05.20',
          'subtitle': '包含 50 张照片的高密度快照分段',
          'coupleLabel': '我 & 你',
          'coverPhotoId': 'mega_p_${a * 50}',
          'closingLine': '共 50 张',
          'category': '旅行',
          'createdAtMs': baseEpoch + a * 100000,
          'photos': photosJson,
        });
      }

      final rawJson = jsonEncode(<String, dynamic>{
        'schemaVersion': 3,
        'categories': const <String>['旅行', '日常', '纪念日', '美食'],
        'coupleLabel': '千图压力测试情侣',
        'anniversaryDate': '2023.05.20',
        'albums': albumsJson,
      });

      final byteLength = utf8.encode(rawJson).length;
      expect(
        byteLength,
        greaterThanOrEqualTo(250 * 1024),
        reason: '测试快照必须超过 250KB（触发 >= 200KB Isolate 解码分支）',
      );
      expect(rawJson.length, greaterThanOrEqualTo(AlbumLibraryStore.isolateDecodeByteThreshold));

      storageRig.files['library_state.json'] = rawJson;

      final store = AlbumLibraryStore(extractPalette: _instantPalette);
      addTearDown(store.dispose);

      final sw = Stopwatch()..start();
      await store.load();
      sw.stop();

      expect(store.isLoaded, isTrue);
      expect(store.albums.length, 8);
      final allEntries = store.orderedPhotoEntries;
      expect(allEntries.length, 400);
      expect(store.coupleLabel, '千图压力测试情侣');

      // 抽查首尾照片元数据无损
      final first = store.albumById('mega_album_0')!.photos.first;
      final last = store.albumById('mega_album_7')!.photos.last;
      expect(first.id, 'mega_p_0');
      expect(first.dHash, '0000000000000000');
      expect(last.id, 'mega_p_399');
      expect(last.sha256, 399.toRadixString(16).padLeft(64, 'a'));
      expect(last.fileSizeBytes, 1024 * 1024 + 399 * 512);

      // 触发 >=150 张照片的 Isolate 编码落盘路径
      store.updateCoupleLabel('千图写盘验证');
      await store.flushChanges();
      final written = storageRig.files['library_state.json']!;
      expect(written, contains('千图写盘验证'));
      expect((jsonDecode(written) as Map)['albums'], hasLength(8));
    });

    test('MemoryInteractionStore 创建 >300 个无监听 notifier 后触发 <=256 自动回收，且活跃监听不被误回收', () {
      final store = MemoryInteractionStore();
      addTearDown(store.dispose);

      // 挂 10 个活跃监听器，确保回收只驱逐无监听 notifier
      final activeHandles = <ValueListenable<int>>[];
      var activeNotifications = 0;
      void activeListener() => activeNotifications++;
      for (var i = 0; i < 10; i++) {
        final h = store.extraHeartListenableFor('active_$i');
        h.addListener(activeListener);
        activeHandles.add(h);
      }

      // 创建 320 个无监听 notifier（超过 256 上限触发回收）
      final idleHandles = <ValueListenable<int>>[];
      for (var i = 0; i < 320; i++) {
        idleHandles.add(store.extraHeartListenableFor('idle_$i'));
      }

      // 回收应在第 256 阈值处驱逐掉最早一批无监听 notifier：
      // 检查首部一批旧 handle 已被驱逐（不再与重新获取的同一实例 identical）
      final freshFirst = store.extraHeartListenableFor('idle_0');
      expect(
        identical(idleHandles[0], freshFirst),
        isFalse,
        reason: '超过 256 上限后，早期无监听 notifier 必须被回收驱逐',
      );

      // 精确统计 320 个无监听 handle 中仍在内存池驻留的数量，加上 10 个活跃 handle 必须严格 <= 256
      var survivingIdle = 0;
      // 仅对尾部尚未检查过的做抽样/计数，注意调用 extraHeartListenableFor 会重新插入，
      // 因此从尾部倒推核验：第 246 号触发回收（10 活跃 + 246 无监听 == 256），
      // 驱逐全部 246 个无监听后仅剩 10 活跃，后续 246..319 共 74 个驻留，总计 84 <= 256！
      for (var i = 246; i < 320; i++) {
        final probe = store.extraHeartListenableFor('idle_$i');
        if (identical(idleHandles[i], probe)) {
          survivingIdle++;
        }
      }
      expect(survivingIdle, 74);
      expect(10 + survivingIdle, lessThanOrEqualTo(256));

      // 确认 10 个带监听器的活跃 handle 完全未被误回收且通知正常
      for (var i = 0; i < 10; i++) {
        expect(
          identical(activeHandles[i], store.extraHeartListenableFor('active_$i')),
          isTrue,
        );
        store.addHeart('active_$i');
      }
      expect(activeNotifications, 10);

      for (final h in activeHandles) {
        h.removeListener(activeListener);
      }
    });

    test('PhotoPaletteExtractor 并发派发 10 个提取任务时，同时在途并发严格 <= 2', () async {
      PhotoPaletteExtractor.clearCache();
      PhotoPaletteExtractor.setPaused(false);

      final files = <String>[];
      for (var i = 0; i < 10; i++) {
        files.add(await writeTempTestPhoto(tempDir, fileName: 'pal_$i.png'));
      }

      var maxObservedConcurrent = 0;
      var polling = true;

      // 启动高频微任务/定时器采样监控 activeExtractionCount
      final sampler = Future<void>(() async {
        while (polling) {
          final current = PhotoPaletteExtractor.activeExtractionCount;
          if (current > maxObservedConcurrent) {
            maxObservedConcurrent = current;
          }
          await Future<void>.delayed(Duration.zero);
        }
      });

      final futures = <Future<ExtractedPhotoPalette>>[];
      for (final path in files) {
        futures.add(PhotoPaletteExtractor.extractFromPath(path));
        final current = PhotoPaletteExtractor.activeExtractionCount;
        if (current > maxObservedConcurrent) {
          maxObservedConcurrent = current;
        }
      }

      final results = await Future.wait<ExtractedPhotoPalette>(futures);
      polling = false;
      await sampler;

      expect(results, hasLength(10));
      for (final palette in results) {
        expect(palette.isFallback, isFalse);
      }
      expect(
        maxObservedConcurrent,
        lessThanOrEqualTo(2),
        reason: '10 并发取色任务期间同时在途并发必须严格 <= 2（实测峰值 $maxObservedConcurrent）',
      );
      expect(maxObservedConcurrent, greaterThanOrEqualTo(1));
      expect(PhotoPaletteExtractor.activeExtractionCount, 0);
    });

    test('resolveTodayCapsule 在相同 (libraryRevision, interactionRevision) 严格命中缓存，仅在 revision 变化后失效刷新', () async {
      final p0 = await writeTempTestPhoto(tempDir, fileName: 'cap_0.png');
      final p1 = await writeTempTestPhoto(tempDir, fileName: 'cap_1.png');

      final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      // 设置纪念日为 2025.01.01，并在第 100 天（2025.04.10）查询里程碑胶囊（依赖 heartCountFor/whisperCountFor 排序）
      final album = _buildTriageAlbum(<String>[p0, p1], id: 'cap_album');
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();
      libraryStore.updateCoupleProfile(anniversaryDate: '2025.01.01');

      final milestoneDay = DateTime(2025, 4, 10); // 第 100 天纪念日
      var heartScoreCalls = 0;
      var whisperScoreCalls = 0;

      int countedHearts(PhotoItem p) {
        heartScoreCalls++;
        return interactionStore.heartCountFor(p);
      }

      int countedWhispers(PhotoItem p) {
        whisperScoreCalls++;
        return interactionStore.whispersFor(p).length;
      }

      // 第 1 次计算：应执行真实聚合与排序
      final first = libraryStore.resolveTodayCapsule(
        now: milestoneDay,
        heartCountFor: countedHearts,
        whisperCountFor: countedWhispers,
        interactionRevision: interactionStore.revision,
      );
      expect(first, isNotNull);
      expect(first!.kind, MemoriesCapsuleKind.milestone);
      expect(heartScoreCalls, greaterThan(0));
      expect(whisperScoreCalls, greaterThan(0));

      final callsAfterFirst = heartScoreCalls + whisperScoreCalls;

      // 相同 (libraryRevision, interactionRevision) 连续调用 5 次：严格命中缓存（0 次回调重算、同对象引用）
      for (var i = 0; i < 5; i++) {
        final cached = libraryStore.resolveTodayCapsule(
          now: milestoneDay,
          heartCountFor: countedHearts,
          whisperCountFor: countedWhispers,
          interactionRevision: interactionStore.revision,
        );
        expect(identical(cached, first), isTrue);
      }
      expect(
        heartScoreCalls + whisperScoreCalls,
        callsAfterFirst,
        reason: '相同 (libraryRevision, interactionRevision) 多次调用必须 100% 命中缓存',
      );

      // 修改互动（给第 2 张照片多次心动，递增 interactionStore.revision）-> 必须失效刷新且排序变化
      final prevIntRev = interactionStore.revision;
      interactionStore.addHeart(album.photos[1].id);
      interactionStore.addHeart(album.photos[1].id);
      expect(interactionStore.revision, greaterThan(prevIntRev));

      final afterInteraction = libraryStore.resolveTodayCapsule(
        now: milestoneDay,
        heartCountFor: countedHearts,
        whisperCountFor: countedWhispers,
        interactionRevision: interactionStore.revision,
      );
      expect(afterInteraction, isNotNull);
      expect(identical(afterInteraction, first), isFalse);
      expect(heartScoreCalls + whisperScoreCalls, greaterThan(callsAfterFirst));
      expect(afterInteraction!.entries.first.photo.id, album.photos[1].id);

      // 再次相同 revision 命中新缓存
      final callsAfterSecond = heartScoreCalls + whisperScoreCalls;
      final cachedSecond = libraryStore.resolveTodayCapsule(
        now: milestoneDay,
        heartCountFor: countedHearts,
        whisperCountFor: countedWhispers,
        interactionRevision: interactionStore.revision,
      );
      expect(identical(cachedSecond, afterInteraction), isTrue);
      expect(heartScoreCalls + whisperScoreCalls, callsAfterSecond);

      // 修改图库（新增照片递增 libraryRevision）-> 必须失效刷新
      final prevLibRev = libraryStore.libraryRevision;
      final p2 = await writeTempTestPhoto(tempDir, fileName: 'cap_2.png');
      libraryStore.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[
        PhotoItem(
          id: 'cap_p_new',
          assetPath: p2,
          timeLabel: '16:00',
          dateLabel: '2025.04.09',
          caption: '新增回忆',
          aspectHint: 'portrait',
          location: '花房',
          weatherTag: '晴',
          exifTag: '50mm',
          initialHearts: 10,
          isLightTone: true,
          paletteVersion: PhotoItem.currentPaletteVersion,
        ),
      ]);
      expect(libraryStore.libraryRevision, greaterThan(prevLibRev));

      final afterLibraryChange = libraryStore.resolveTodayCapsule(
        now: milestoneDay,
        heartCountFor: countedHearts,
        whisperCountFor: countedWhispers,
        interactionRevision: interactionStore.revision,
      );
      expect(afterLibraryChange, isNotNull);
      expect(identical(afterLibraryChange, afterInteraction), isFalse);
      expect(afterLibraryChange!.entries.length, 3);
      expect(afterLibraryChange.entries.first.photo.id, 'cap_p_new');
    });

    test('主题切换矩阵（eveningCinema -> warmPaper -> seaSalt -> eveningCinema -> adaptive）零暗色滞留', () async {
      final store = AlbumLibraryStore(extractPalette: _instantPalette);
      addTearDown(store.dispose);
      await store.load();

      // Step 1: eveningCinema（暗色）
      store.setGalleryTheme(GalleryThemeId.eveningCinema);
      expect(store.galleryTheme, GalleryThemeId.eveningCinema);
      expect(store.themeAtmosphere, ThemeAtmosphere.velvetDark);
      expect(store.activeThemePack.isDark, isTrue);
      expect(
        AdaptivePhotoTheme.fromGalleryTheme(themeId: store.galleryTheme).isLight,
        isFalse,
      );

      // Step 2: warmPaper（亮色）
      store.setGalleryTheme(GalleryThemeId.warmPaper);
      expect(store.galleryTheme, GalleryThemeId.warmPaper);
      expect(store.themeAtmosphere, ThemeAtmosphere.morningLight);
      expect(store.activeThemePack.isDark, isFalse);
      expect(
        AdaptivePhotoTheme.fromGalleryTheme(themeId: store.galleryTheme).isLight,
        isTrue,
      );

      // Step 3: seaSalt（亮色）
      store.setGalleryTheme(GalleryThemeId.seaSalt);
      expect(store.galleryTheme, GalleryThemeId.seaSalt);
      expect(store.themeAtmosphere, ThemeAtmosphere.morningLight);
      expect(store.activeThemePack.isDark, isFalse);

      // Step 4: eveningCinema（再次切暗色）
      store.setGalleryTheme(GalleryThemeId.eveningCinema);
      expect(store.galleryTheme, GalleryThemeId.eveningCinema);
      expect(store.themeAtmosphere, ThemeAtmosphere.velvetDark);
      expect(store.activeThemePack.isDark, isTrue);

      // Step 5: 切回 ThemeAtmosphere.adaptive -> 必须回落到上次亮色主题 seaSalt，绝无暗色滞留！
      store.setThemeAtmosphere(ThemeAtmosphere.adaptive);
      expect(store.themeAtmosphere, ThemeAtmosphere.adaptive);
      expect(store.galleryTheme, GalleryThemeId.seaSalt);
      expect(store.galleryTheme.isDark, isFalse);
      expect(store.activeThemePack.isDark, isFalse);
      expect(
        AdaptivePhotoTheme.fromGalleryTheme(themeId: store.galleryTheme).isLight,
        isTrue,
        reason: '切回 ThemeAtmosphere.adaptive 后严禁出现暗色主题滞留',
      );

      // Step 6: 落盘并冷启重读验证仍保持亮色 seaSalt + adaptive，无持久化暗色回弹
      await store.flushChanges();
      final reloaded = AlbumLibraryStore(extractPalette: _instantPalette);
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.themeAtmosphere, ThemeAtmosphere.adaptive);
      expect(reloaded.galleryTheme, GalleryThemeId.seaSalt);
      expect(reloaded.activeThemePack.isDark, isFalse);
    });

    test('后台取色 _runPaletteHydrationPass 仅原地同步色板快照，不应使 resolveTodayCapsule 缓存失效重算', () async {
      final p0 = _writeTempPngSync(tempDir, 'hyd_0.png');
      final p1 = _writeTempPngSync(tempDir, 'hyd_1.png');

      final paletteGate = Completer<ExtractedPhotoPalette>();
      final libraryStore = AlbumLibraryStore(
        extractPalette: (_) => paletteGate.future,
      );
      final interactionStore = MemoryInteractionStore();
      addTearDown(() {
        libraryStore.dispose();
        interactionStore.dispose();
      });

      final album = AlbumModel(
        albumId: 'hyd_album',
        title: '取色缓存审计',
        date: '2024.05.20',
        subtitle: '验证原地更新不误清胶囊缓存',
        coupleLabel: '我 & 你',
        coverPhotoId: 'hyd_p_0',
        closingLine: '共 2 张',
        category: '旅行',
        createdAtMs: 1716163200000,
        photos: <PhotoItem>[
          PhotoItem(
            id: 'hyd_p_0',
            assetPath: p0,
            timeLabel: '10:00',
            dateLabel: '2024.05.20',
            caption: '未取色照片 0',
            aspectHint: 'portrait',
            location: '海边',
            weatherTag: '晴',
            exifTag: '35mm',
            initialHearts: 2,
            takenAtMs: DateTime(2024, 5, 20, 10, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
            isLightTone: null, // 待后台取色
          ),
          PhotoItem(
            id: 'hyd_p_1',
            assetPath: p1,
            timeLabel: '11:00',
            dateLabel: '2024.05.20',
            caption: '未取色照片 1',
            aspectHint: 'portrait',
            location: '海边',
            weatherTag: '晴',
            exifTag: '35mm',
            initialHearts: 3,
            takenAtMs: DateTime(2024, 5, 20, 11, 0).millisecondsSinceEpoch,
            takenTimeSource: 'exif',
            isLightTone: null, // 待后台取色
          ),
        ],
      );

      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      final today = DateTime(2025, 5, 20);
      final revBeforeHydrate = libraryStore.libraryRevision;
      final beforeCapsule = libraryStore.resolveTodayCapsule(now: today);
      expect(beforeCapsule, isNotNull);

      // 放行后台取色完成
      paletteGate.complete(
        const ExtractedPhotoPalette(
          primaryHex: '#FAF7F2',
          secondaryHex: '#F3EDE4',
          highlightHex: '#B56576',
          isLight: true,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final afterCapsule = libraryStore.resolveTodayCapsule(now: today);
      expect(
        libraryStore.libraryRevision,
        revBeforeHydrate,
        reason:
            '红队性能发现：AlbumLibraryStore._runPaletteHydrationPass (L988/997) '
            '在调用 _syncAlbumPaletteSnapshotInPlace 原地更新后又调用了 _notifyLibraryDataChanged()，'
            '导致 libraryRevision 由 $revBeforeHydrate 递增至 ${libraryStore.libraryRevision} 并清空全部查询与胶囊缓存！',
      );
      expect(identical(afterCapsule, beforeCapsule), isTrue);
    });
  });

  // =========================================================================
  // 红队项目 6：全仓热路径性能代码只读审查（自动化源码守卫断言）
  // =========================================================================
  group('红队 #6: 全仓 V7.0 热路径性能代码只读审查与资源释放审计', () {
    test('全部 lib/ Dart 文件热路径零同步文件 IO、零 material.dart、V7.0 新页面零 BackdropFilter/blur', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final allDartFiles = libDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList(growable: false);
      expect(allDartFiles, isNotEmpty);

      final syncIoPattern = RegExp(
        r'\b(existsSync|readAsBytesSync|readAsStringSync|statSync|lengthSync|listSync)\s*\(',
      );
      final materialImportPattern = RegExp(
        r'''package:flutter/material\.dart''',
      );
      final blurPattern = RegExp(
        r'(BackdropFilter\s*\(|ImageFilter\.blur\s*\(|enableBlur\s*:\s*true)',
      );

      final v7NewUiFiles = <String>{
        'quick_triage_page.dart',
        'photo_compare_page.dart',
        'trash_bin_page.dart',
        'vault_gate_page.dart',
        'vault_home_page.dart',
        'vault_setup_sheet.dart',
      };

      final syncIoHits = <String>[];
      final materialHits = <String>[];
      final v7BlurHits = <String>[];

      for (final file in allDartFiles) {
        final normalizedPath = file.path.replaceAll('\\', '/');
        final fileName = normalizedPath.split('/').last;
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.startsWith('//')) continue;
          if (syncIoPattern.hasMatch(trimmed)) {
            syncIoHits.add('$normalizedPath:${i + 1}: $trimmed');
          }
          if (materialImportPattern.hasMatch(trimmed)) {
            materialHits.add('$normalizedPath:${i + 1}: $trimmed');
          }
          if (v7NewUiFiles.contains(fileName) && blurPattern.hasMatch(trimmed)) {
            v7BlurHits.add('$normalizedPath:${i + 1}: $trimmed');
          }
        }
      }

      expect(syncIoHits, isEmpty, reason: '严禁热路径同步文件 IO: $syncIoHits');
      expect(materialHits, isEmpty, reason: '严禁引入 material.dart: $materialHits');
      expect(
        v7BlurHits,
        isEmpty,
        reason: 'V7.0 新建页面严禁使用 BackdropFilter/ImageFilter.blur: $v7BlurHits',
      );
    });

    test('V7.0 缩略图网格严格走 stillForTier/VaultDecryptedImageProvider(allowAnimated:false)，且全部新建页面控制器在 dispose 释放', () {
      final gridFiles = <String>[
        'lib/pages/trash_bin_page.dart',
        'lib/pages/quick_triage_page.dart',
        'lib/pages/home_shell_page.dart',
        'lib/pages/album_page.dart',
      ];
      final bypassPattern = RegExp(r'\b(FileImage|Image\.file|Image\.asset)\s*\(');
      final bypassHits = <String>[];

      for (final path in gridFiles) {
        final lines = File(path).readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final line = lines[i].trim();
          if (line.startsWith('//')) continue;
          if (bypassPattern.hasMatch(line)) {
            bypassHits.add('$path:${i + 1}: $line');
          }
        }
      }
      expect(bypassHits, isEmpty, reason: '缩略图网格严禁绕过 stillForTier 直接解图: $bypassHits');

      // 检查暗室网格强制 allowAnimated: false
      final vaultHomeSrc = File('lib/pages/vault_home_page.dart').readAsStringSync();
      expect(vaultHomeSrc, contains('allowAnimated: false'));

      // 核对 V7.0 新建 Stateful 页面全部可释放资源在 dispose() 中有对应释放调用
      final disposeChecks = <String, List<String>>{
        'lib/pages/quick_triage_page.dart': <String>[
          '_cardAnimCtrl.dispose()',
          '_dragOffset.dispose()',
        ],
        'lib/pages/photo_compare_page.dart': <String>[
          '_controllerA.dispose()',
          '_controllerB.dispose()',
          '_zoomScaleNotifier.dispose()',
        ],
        'lib/pages/vault_gate_page.dart': <String>[
          '_cooldownTimer?.cancel()',
          '_errorCapsuleTimer?.cancel()',
          '_errorFlashTimer?.cancel()',
        ],
        'lib/pages/vault_home_page.dart': <String>[
          '_pageController.dispose()',
          'ctrl.dispose()',
        ],
      };

      for (final entry in disposeChecks.entries) {
        final content = File(entry.key).readAsStringSync();
        for (final needle in entry.value) {
          expect(
            content.contains(needle),
            isTrue,
            reason: '${entry.key} 缺少资源释放调用: $needle',
          );
        }
      }
    });

    testWidgets(
      'GallerySettingsSheet 加密导出弹窗关闭退场动画期间 TextEditingController 不应提前 dispose 引发异常',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final p0 = _writeTempPngSync(tempDir, 'gs_0.png');
        final libraryStore = AlbumLibraryStore(extractPalette: _instantPalette);
        final interactionStore = MemoryInteractionStore();
        addTearDown(() {
          libraryStore.dispose();
          interactionStore.dispose();
        });
        await libraryStore.load(
          initialSeedAlbum: _buildTriageAlbum(<String>[p0], id: 'gs_album'),
        );
        await interactionStore.load();

        const backupChannel = MethodChannel('couple_photo_prototype/backup');
        const backupProgressChannel = MethodChannel(
          'couple_photo_prototype/backup_progress',
        );
        messenger.setMockMethodCallHandler(
          backupProgressChannel,
          (call) async => null,
        );
        messenger.setMockMethodCallHandler(backupChannel, (call) async {
          if (call.method == 'exportBackup') {
            return <String, Object?>{'status': 'cancelled'};
          }
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(backupChannel, null);
          messenger.setMockMethodCallHandler(backupProgressChannel, null);
        });

        final backupService = BackupArchiveService(channel: backupChannel);
        final errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) {
          errors.add(details);
        };
        addTearDown(() => FlutterError.onError = prevOnError);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings_btn'),
                    onPressed: () {
                      showGallerySettingsSheet(
                        context,
                        libraryStore: libraryStore,
                        interactionStore: interactionStore,
                        theme: AdaptivePhotoTheme.fromGalleryTheme(
                          themeId: GalleryThemeId.warmPaper,
                        ),
                        backupService: backupService,
                      );
                    },
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_settings_btn')));
        await tester.pumpAndSettle();

        // 点击导出弹出二合一选项与密码弹窗
        final exportBtn = find.byKey(const Key('settings_export_backup_btn'));
        await tester.ensureVisible(exportBtn);
        await tester.tap(exportBtn);
        await tester.pumpAndSettle();

        // 在弹窗内打开密码加密导出开关
        final encryptSwitch = find.byKey(
          const Key('backup_export_encrypt_switch'),
        );
        await tester.ensureVisible(encryptSwitch);
        await tester.tap(encryptSwitch);
        await tester.pumpAndSettle();

        // 输入口令并点击“加密导出”立刻 pop 弹窗，同时在退场动画逐帧泵送检测 use-after-dispose！
        await tester.enterText(
          find.byKey(const Key('backup_export_passphrase_field')),
          'pass1234',
        );
        await tester.enterText(
          find.byKey(const Key('backup_export_passphrase_confirm_field')),
          'pass1234',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const Key('backup_export_passphrase_confirm_btn')),
        );
        // 逐帧推进退场动画（每帧 16ms 共 20 帧）以充分覆盖 DialogRoute reverse transition！
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        await tester.pumpAndSettle();

        FlutterError.onError = prevOnError;
        expect(
          errors,
          isEmpty,
          reason:
              '红队实锤崩溃缺陷：GallerySettingsSheet 在 showDialog 返回后的 finally 中同步 dispose '
              'TextEditingController，导致弹窗退场动画期间触发 use-after-dispose 异常：'
              '${errors.map((e) => e.exceptionAsString()).join('; ')}',
        );
      },
    );
  });
}
