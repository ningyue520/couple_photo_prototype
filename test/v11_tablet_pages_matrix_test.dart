import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/couple_activity_feed_page.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
);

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

const List<({String label, Size size})> _kViewportMatrix =
    <({String label, Size size})>[
      (label: '手机竖屏 390×844', size: Size(390, 844)),
      (label: '平板竖屏 768×1024', size: Size(768, 1024)),
      (label: '平板横屏 1280×800', size: Size(1280, 800)),
      (label: '折叠方屏 840×840', size: Size(840, 840)),
    ];

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#233042',
      secondaryHex: '#2D2537',
      highlightHex: '#C5D5E8',
      isLight: false,
    );

String _writeTempPng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 350]) async {
  const int stepMs = 50;
  final int steps = (totalMs / stepMs).ceil();
  for (int i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

class _MatrixTestFixture {
  _MatrixTestFixture({
    required this.tempDir,
    required this.libraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    required this.vaultStore,
    required this.album,
    required this.theme,
  });

  final Directory tempDir;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final VaultStore vaultStore;
  final AlbumModel album;
  final AdaptivePhotoTheme theme;

  List<LibraryPhotoEntry> get entries => album.photos
      .map((p) => LibraryPhotoEntry(album: album, photo: p))
      .toList(growable: false);
}

Future<_MatrixTestFixture> _buildFixture({
  bool unlockVault = false,
}) async {
  final dir = Directory.systemTemp.createTempSync('v11_tablet_pages_matrix_');
  final p1 = _writeTempPng(dir, 'day1_a.png');
  final p2 = _writeTempPng(dir, 'day1_b.png');
  final p3 = _writeTempPng(dir, 'day2_a.png');

  final Map<String, String> storageFiles = <String, String>{};
  bool vaultUnlocked = false;
  final String vaultStateJson = jsonEncode(<String, dynamic>{
    'version': 1,
    'items': <Map<String, dynamic>>[
      const VaultPhotoItem(
        id: 'vault_still_1',
        vaultFileName: 'vault_still_1.wyvm',
        originalAlbumId: 'alb_v11',
        originalAlbumTitle: '海边晴日',
        isHearted: true,
        extraHearts: 1,
        addedAt: 1715000000000,
      ).toJson(),
      const VaultPhotoItem(
        id: 'vault_motion_1',
        vaultFileName: 'vault_motion_1.wyvm',
        originalAlbumId: 'alb_v11',
        originalAlbumTitle: '海边晴日',
        isLivePhoto: true,
        addedAt: 1715100000000,
      ).toJson(),
    ],
  });

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_storageChannel, (call) async {
    final args = call.arguments is Map
        ? Map<Object?, Object?>.from(call.arguments as Map)
        : const <Object?, Object?>{};
    final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
    switch (call.method) {
      case 'read':
        return storageFiles[fileName];
      case 'readDetailed':
        final content = storageFiles[fileName];
        return <String, Object?>{
          'ok': true,
          'exists': content != null,
          'content': ?content,
          'recoveredFromBackup': false,
        };
      case 'write':
        storageFiles[fileName] = (args['content'] as String?) ?? '';
        return true;
      case 'writeDetailed':
        storageFiles[fileName] = (args['content'] as String?) ?? '';
        return <String, Object?>{'ok': true};
      default:
        return null;
    }
  });
  messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
  messenger.setMockMethodCallHandler(
    _syncChannel,
    (_) async => throw MissingPluginException('test pure-memory sync fallback'),
  );
  messenger.setMockStreamHandler(
    _tiltChannel,
    MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
  );
  messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
    switch (call.method) {
      case 'getVaultStatus':
        return <String, Object?>{
          'initialized': true,
          'unlocked': vaultUnlocked,
          'mode': vaultUnlocked ? 'primary' : 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'lockoutRemainingMs': 0,
          'failedAttempts': 0,
        };
      case 'unlockWithPin':
        vaultUnlocked = true;
        return <String, Object?>{
          'initialized': true,
          'unlocked': true,
          'mode': 'primary',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'lockoutRemainingMs': 0,
          'failedAttempts': 0,
        };
      case 'lockVault':
        vaultUnlocked = false;
        return <String, Object?>{
          'initialized': true,
          'unlocked': false,
          'mode': 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'lockoutRemainingMs': 0,
          'failedAttempts': 0,
        };
      case 'setScreenSecure':
        return <String, Object?>{
          'initialized': true,
          'unlocked': vaultUnlocked,
          'mode': vaultUnlocked ? 'primary' : 'none',
          'biometricAvailable': false,
          'biometricEnabled': false,
          'screenSecureEnabled': true,
          'lockoutRemainingMs': 0,
          'failedAttempts': 0,
        };
      case 'readVaultState':
        return vaultUnlocked ? vaultStateJson : null;
      case 'writeVaultState':
        return true;
      case 'readVaultImageBytes':
        return Uint8List.fromList(_kTinyPng);
      default:
        return null;
    }
  });

  final libraryStore = AlbumLibraryStore(extractPalette: _stubPalette);
  final interactionStore = MemoryInteractionStore();
  final ritualsStore = RitualsStore();
  await libraryStore.load();
  await interactionStore.load();
  await ritualsStore.load();

  final created = libraryStore.createAlbum(
    title: '海边晴日',
    subtitle: '两日漫步与盐味海风',
    category: '旅行',
    initialPhotos: <PhotoItem>[
      PhotoItem(
        id: 'p_day1_a',
        assetPath: p1,
        aspectHint: 'landscape',
        caption: '清晨洱海边的第一缕日光',
        dateLabel: '2025.05.01',
        timeLabel: '09:15',
        takenAtMs: DateTime(2025, 5, 1, 9, 15).millisecondsSinceEpoch,
        location: '云南 · 大理',
      ),
      PhotoItem(
        id: 'p_day1_b',
        assetPath: p2,
        aspectHint: 'portrait',
        caption: '午后咖啡馆窗台的橘猫',
        dateLabel: '2025.05.01',
        timeLabel: '14:30',
        takenAtMs: DateTime(2025, 5, 1, 14, 30).millisecondsSinceEpoch,
        location: '云南 · 大理',
      ),
      PhotoItem(
        id: 'p_day2_a',
        assetPath: p3,
        aspectHint: 'landscape',
        caption: '次日黄昏的橘色晚霞',
        dateLabel: '2025.05.02',
        timeLabel: '18:20',
        takenAtMs: DateTime(2025, 5, 2, 18, 20).millisecondsSinceEpoch,
        location: '福建 · 厦门',
      ),
    ],
  );
  interactionStore.addWhisper(
    photoId: 'p_day1_a',
    author: '林叙',
    text: '海风和日出都刚好停在我们面前',
  );
  final resolvedAlbum = libraryStore.albumById(created.albumId)!;

  final now = DateTime.now();
  await ritualsStore.createTimeCapsule(
    title: '写给明年夏天的我们',
    body: '愿明年再看海时仍然牵着彼此的手。',
    senderLabel: '林叙',
    unlockAt: now.add(const Duration(days: 30)),
    sealStyle: WaxSealStyle.amberHearts,
    libraryStore: libraryStore,
  );

  final vaultStore = VaultStore(
    service: VaultService(channel: _vaultChannel),
  );
  if (unlockVault) {
    await vaultStore.unlockWithPin('2580');
  }

  final theme = AdaptivePhotoTheme.fromGalleryTheme(
    themeId: GalleryThemeId.warmPaper,
  );

  return _MatrixTestFixture(
    tempDir: dir,
    libraryStore: libraryStore,
    interactionStore: interactionStore,
    ritualsStore: ritualsStore,
    vaultStore: vaultStore,
    album: resolvedAlbum,
    theme: theme,
  );
}

void _disposeFixture(_MatrixTestFixture fixture) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in <MethodChannel>[
    _storageChannel,
    _mediaChannel,
    _hapticsChannel,
    _soundChannel,
    _ritualsChannel,
    _systemUxChannel,
    _vaultChannel,
    _wakelockChannel,
    _syncChannel,
  ]) {
    messenger.setMockMethodCallHandler(ch, null);
  }
  messenger.setMockStreamHandler(_tiltChannel, null);
  if (fixture.tempDir.existsSync()) {
    try {
      fixture.tempDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Future<List<FlutterErrorDetails>> _pumpAcrossMatrix(
  WidgetTester tester, {
  required Size size,
  required Widget child,
  VaultStore? vaultStore,
  int settleMs = 350,
}) async {
  final errors = <FlutterErrorDetails>[];
  final prevHandler = FlutterError.onError;
  FlutterError.onError = (details) {
    errors.add(details);
  };
  try {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      MaterialApp(
        key: ValueKey<String>(
          '${size.width}x${size.height}_${vaultStore?.hashCode ?? 0}_${child.runtimeType}',
        ),
        debugShowCheckedModeBanner: false,
        home: vaultStore != null
            ? VaultScope(notifier: vaultStore, child: child)
            : child,
      ),
    );
    await _pumpFrames(tester, settleMs);
  } finally {
    FlutterError.onError = prevHandler;
  }
  return errors;
}

Future<void> _drainTimers(WidgetTester tester) async {
  // 清空 AlbumLibraryStore 等 2s 防抖写盘定时器，满足测试不变量
  await tester.pump(const Duration(seconds: 3));
}

void _resetView(WidgetTester tester) {
  tester.view.resetPhysicalSize();
  tester.view.resetDevicePixelRatio();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('1. AlbumPage 四端零溢出 + 平板横屏双栏扉页与章节目录跳转', () {
    testWidgets('390×844 / 768×1024 / 1280×800 / 840×840 全端渲染与双栏交互', (
      tester,
    ) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      bool coViewTapped = false;
      bool triageTapped = false;

      Widget buildPage() => AlbumPage(
        albumId: fixture.album.albumId,
        interactionStore: fixture.interactionStore,
        libraryStore: fixture.libraryStore,
        headerExtraBadge: const Text('双人共管', key: Key('test_couple_badge')),
        onOpenCoView: () => coViewTapped = true,
        onOpenCoupleTriage: () => triageTapped = true,
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildPage(),
          vaultStore: fixture.vaultStore,
        );
        expect(errors, isEmpty, reason: 'AlbumPage 在 ${vp.label} 产生异常: $errors');

        if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('album_tablet_landscape_split_view')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('album_tablet_portrait_hero_card')),
            findsNothing,
          );
        } else if (vp.size == const Size(768, 1024) ||
            vp.size == const Size(840, 840)) {
          expect(
            find.byKey(const Key('album_tablet_landscape_split_view')),
            findsNothing,
          );
          final heroFinder = find.byKey(
            const Key('album_tablet_portrait_hero_card'),
          );
          expect(heroFinder, findsOneWidget);
          expect(tester.getSize(heroFinder).height, lessThanOrEqualTo(170.5));
        } else if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('album_tablet_landscape_split_view')),
            findsOneWidget,
          );
          final leftRail = find.byKey(const Key('album_tablet_left_rail'));
          expect(leftRail, findsOneWidget);
          expect(tester.getSize(leftRail).width, inInclusiveRange(310.0, 330.0));
          expect(find.byKey(const Key('test_couple_badge')), findsOneWidget);

          // 点击左侧按天章节目录项与预留共管槽位
          expect(
            find.byKey(const Key('album_tablet_chapter_tree')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('album_rail_chapter_2025-05-01')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('album_rail_chapter_2025-05-02')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('album_rail_chapter_2025-05-02')),
          );
          await _pumpFrames(tester, 300);

          await tester.tap(find.text('同屏翻看'));
          await tester.tap(find.text('默契挑图'));
          await _pumpFrames(tester, 150);
          expect(coViewTapped, isTrue);
          expect(triageTapped, isTrue);
        }
      }
      await _drainTimers(tester);
    });
  });

  group('2. PhotoViewerPage 四端零溢出 + 侧板双标签/收起 + 外接键盘快捷键', () {
    testWidgets('四端渲染、平板横屏 372dp 双标签侧板与收起恢复、平板竖屏 560dp 背面限宽、键盘翻页/Esc', (
      tester,
    ) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      Widget buildViewer() => PhotoViewerPage(
        entries: fixture.entries,
        initialIndex: 0,
        interactionStore: fixture.interactionStore,
        libraryStore: fixture.libraryStore,
        thumbnailProviders: const <String, ImageProvider>{},
        ritualsStore: fixture.ritualsStore,
        pinNotesOverlayBuilder: (_, _, pure) => pure
            ? const SizedBox.shrink()
            : const Align(
                alignment: Alignment.topLeft,
                child: SizedBox(key: Key('test_pin_slot'), width: 4, height: 4),
              ),
        coViewOverlayBuilder: (_, _, pure) => pure
            ? const SizedBox.shrink()
            : const Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  key: Key('test_coview_slot'),
                  width: 4,
                  height: 4,
                ),
              ),
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildViewer(),
          vaultStore: fixture.vaultStore,
        );
        expect(
          errors,
          isEmpty,
          reason: 'PhotoViewerPage 在 ${vp.label} 产生异常: $errors',
        );

        if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('viewer_wide_spread_layout')),
            findsNothing,
          );
          expect(find.byKey(const Key('test_pin_slot')), findsOneWidget);
          expect(find.byKey(const Key('test_coview_slot')), findsOneWidget);
        } else if (vp.size == const Size(768, 1024)) {
          expect(
            find.byKey(const Key('viewer_wide_spread_layout')),
            findsNothing,
          );
          // 平板竖屏点击翻面按钮（底部悄悄话入口），验证背面明信片居中限宽 <= 560dp
          final flipBtn = find.byIcon(Icons.chat_bubble_outline_rounded);
          if (flipBtn.evaluate().isNotEmpty) {
            await tester.tap(flipBtn.first);
            await _pumpFrames(tester, 550);
            final bounds = find.byKey(
              const Key('viewer_tablet_portrait_postcard_bounds'),
            );
            if (bounds.evaluate().isNotEmpty) {
              expect(tester.getSize(bounds).width, lessThanOrEqualTo(560.5));
            }
          }
        } else if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('viewer_wide_spread_layout')),
            findsOneWidget,
          );
          final sidePanel = find.byKey(
            const Key('viewer_wide_spread_side_panel'),
          );
          expect(sidePanel, findsOneWidget);
          expect(
            tester.getSize(sidePanel).width,
            inInclusiveRange(360.0, 380.0),
          );

          // 切换右侧标签：明信片手记 -> EXIF 参数 -> 明信片手记
          await tester.tap(find.byKey(const Key('viewer_spread_tab_exif')));
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const Key('viewer_spread_exif_panel')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('viewer_spread_tab_postcard')));
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const Key('viewer_spread_exif_panel')),
            findsNothing,
          );

          // 一键收起侧栏再展开
          await tester.tap(find.byKey(const Key('viewer_spread_collapse_btn')));
          await _pumpFrames(tester, 250);
          expect(sidePanel, findsNothing);
          expect(
            find.byKey(const Key('viewer_spread_expand_btn')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('viewer_spread_expand_btn')));
          await _pumpFrames(tester, 250);
          expect(sidePanel, findsOneWidget);

          // 外接键盘快捷键：ArrowRight -> 02 / 03，ArrowLeft -> 01 / 03
          expect(find.text('01 / 03'), findsOneWidget);
          await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
          await _pumpFrames(tester, 450);
          expect(find.text('02 / 03'), findsOneWidget);

          await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
          await _pumpFrames(tester, 450);
          expect(find.text('01 / 03'), findsOneWidget);
        }
      }

      // 独立验证 Esc 退出看图页返回上一路由
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: GestureDetector(
                  key: const Key('open_viewer_trigger'),
                  onTap: () => Navigator.of(ctx).push<void>(
                    PageRouteBuilder<void>(
                      pageBuilder: (_, _, _) => buildViewer(),
                    ),
                  ),
                  child: const Text('打开看图'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('open_viewer_trigger')));
      await _pumpFrames(tester, 350);
      expect(find.byType(PhotoViewerPage), findsOneWidget);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await _pumpFrames(tester, 500);
      expect(find.byType(PhotoViewerPage), findsNothing);
      await _drainTimers(tester);
    });
  });

  group('3. HomeMomentsTab 四端零溢出 + 平板横屏 46/54 双栏与竖屏 720dp 3 列宫格', () {
    testWidgets('四端渲染与预留 coupleFeedSlot 校验', (tester) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      Widget buildMoments() => Scaffold(
        backgroundColor: fixture.theme.canvasBase,
        body: HomeMomentsTab(
          theme: fixture.theme,
          libraryStore: fixture.libraryStore,
          interactionStore: fixture.interactionStore,
          ritualsStore: fixture.ritualsStore,
          safeBottom: 0,
          nowOverride: DateTime(2026, 5, 20),
          coupleFeedSlot: const SizedBox(
            key: Key('test_couple_feed_slot'),
            height: 44,
          ),
          onOpenPhotoEntries: (_, _) {},
          onPlayDayEntries: (_, _) {},
          onOpenTheaterHub: (_) {},
          onOpenWidgetStudio: () {},
          onOpenAnniversaries: () {},
          onScrollDelta: (_, _) {},
        ),
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildMoments(),
        );
        expect(
          errors,
          isEmpty,
          reason: 'HomeMomentsTab 在 ${vp.label} 产生异常: $errors',
        );
        expect(find.byKey(const Key('test_couple_feed_slot')), findsOneWidget);

        if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('moments_tablet_landscape_split')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('moments_tablet_portrait_stage')),
            findsNothing,
          );
        } else if (vp.size == const Size(768, 1024) ||
            vp.size == const Size(840, 840)) {
          final stage = find.byKey(const Key('moments_tablet_portrait_stage'));
          expect(stage, findsOneWidget);
          expect(tester.getSize(stage).width, lessThanOrEqualTo(760.5));
          expect(
            find.byKey(const Key('moments_tablet_portrait_grid')),
            findsOneWidget,
          );
        } else if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('moments_tablet_landscape_split')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('moments_tablet_countdown_card')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('moments_card_bucket_list')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('moments_widget_studio_entry')),
            findsOneWidget,
          );
        }
      }
      await _drainTimers(tester);
    });
  });

  group('4. FootprintAndAnnualPage 四端零溢出 + 平板横屏 62/38 地图与年报双模对开', () {
    testWidgets('四端渲染与地图/年报模式切换', (tester) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      Widget buildPage() => FootprintAndAnnualPage(
        theme: fixture.theme,
        libraryStore: fixture.libraryStore,
        interactionStore: fixture.interactionStore,
        ritualsStore: fixture.ritualsStore,
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildPage(),
        );
        expect(
          errors,
          isEmpty,
          reason: 'FootprintAndAnnualPage 在 ${vp.label} 产生异常: $errors',
        );

        if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('footprint_tablet_landscape_split')),
            findsNothing,
          );
        } else if (vp.size == const Size(768, 1024)) {
          expect(
            find.byKey(const Key('footprint_tablet_portrait_stage')),
            findsOneWidget,
          );
        } else if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('footprint_tablet_landscape_split')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('footprint_vector_map_canvas')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('footprint_tablet_mode_annual')));
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const Key('footprint_tablet_annual_split')),
            findsOneWidget,
          );

          await tester.tap(find.byKey(const Key('footprint_tablet_mode_map')));
          await _pumpFrames(tester, 250);
          expect(
            find.byKey(const Key('footprint_tablet_landscape_split')),
            findsOneWidget,
          );
        }
      }
      await _drainTimers(tester);
    });
  });

  group('5. LoveBucketListPage / TimeCapsulesPage / VaultHomePage / EditorialCollageStudioPage 四端矩阵', () {
    testWidgets('LoveBucketListPage 四端零溢出与平板横屏 260dp 章节侧轨', (tester) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      Widget buildPage() => LoveBucketListPage(
        theme: fixture.theme,
        libraryStore: fixture.libraryStore,
        interactionStore: fixture.interactionStore,
        ritualsStore: fixture.ritualsStore,
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildPage(),
          vaultStore: fixture.vaultStore,
        );
        expect(
          errors,
          isEmpty,
          reason: 'LoveBucketListPage 在 ${vp.label} 产生异常: $errors',
        );
        if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('bucket_tablet_landscape_split')),
            findsOneWidget,
          );
        } else if (vp.size == const Size(768, 1024)) {
          expect(
            find.byKey(const Key('bucket_tablet_portrait_stage')),
            findsOneWidget,
          );
        } else if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('bucket_tablet_landscape_split')),
            findsNothing,
          );
        }
      }
      await _drainTimers(tester);
    });

    testWidgets('TimeCapsulesPage 四端零溢出与平板横屏 260dp 侧轨切换', (tester) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      Widget buildPage() => TimeCapsulesPage(
        theme: fixture.theme,
        libraryStore: fixture.libraryStore,
        ritualsStore: fixture.ritualsStore,
        interactionStore: fixture.interactionStore,
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildPage(),
        );
        expect(
          errors,
          isEmpty,
          reason: 'TimeCapsulesPage 在 ${vp.label} 产生异常: $errors',
        );
        if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('capsules_tablet_landscape_split')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('capsules_tab_opened')));
          await _pumpFrames(tester, 200);
          await tester.tap(find.byKey(const Key('capsules_tab_sealed')));
          await _pumpFrames(tester, 200);
        } else if (vp.size == const Size(768, 1024)) {
          expect(
            find.byKey(const Key('capsules_tablet_portrait_stage')),
            findsOneWidget,
          );
        } else if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('capsules_tablet_landscape_split')),
            findsNothing,
          );
        }
      }
      await _drainTimers(tester);
    });

    testWidgets('VaultHomePage 锁定零明文防窥 + 解锁四端零溢出与平板横屏 260dp 分组侧轨', (
      tester,
    ) async {
      final lockedFixture = await _buildFixture(unlockVault: false);
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(lockedFixture);
      });

      // 锁定态在平板横屏下首帧即呈现防窥锁定遮罩，随后自动退回门禁页，绝不暴露明文网格
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          home: VaultScope(
            notifier: lockedFixture.vaultStore,
            child: VaultHomePage(
              libraryStore: lockedFixture.libraryStore,
              interactionStore: lockedFixture.interactionStore,
              vaultStore: lockedFixture.vaultStore,
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('vault_home_locked_shield')), findsOneWidget);
      expect(find.byKey(const Key('vault_tablet_landscape_split')), findsNothing);
      await _pumpFrames(tester, 350);
      expect(find.byType(VaultGatePage), findsOneWidget);
      expect(find.byKey(const Key('vault_home_grid')), findsNothing);

      // 解锁态四端矩阵 + 侧轨介质筛选
      final unlockedFixture = await _buildFixture(unlockVault: true);
      addTearDown(() => _disposeFixture(unlockedFixture));

      Widget buildUnlockedVault() => VaultHomePage(
        libraryStore: unlockedFixture.libraryStore,
        interactionStore: unlockedFixture.interactionStore,
        vaultStore: unlockedFixture.vaultStore,
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildUnlockedVault(),
          vaultStore: unlockedFixture.vaultStore,
          settleMs: 420,
        );
        expect(
          errors,
          isEmpty,
          reason: 'VaultHomePage 在 ${vp.label} 产生异常: $errors',
        );
        if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('vault_tablet_landscape_split')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('vault_home_grid')), findsOneWidget);
          await tester.tap(find.byKey(const Key('vault_filter_motion')));
          await _pumpFrames(tester, 200);
          expect(
            find.byKey(const Key('vault_grid_item_vault_motion_1')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('vault_grid_item_vault_still_1')),
            findsNothing,
          );
          await tester.tap(find.byKey(const Key('vault_filter_all')));
          await _pumpFrames(tester, 200);
        } else if (vp.size == const Size(768, 1024)) {
          expect(
            find.byKey(const Key('vault_tablet_portrait_stage')),
            findsOneWidget,
          );
        } else if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('vault_tablet_landscape_split')),
            findsNothing,
          );
        }
      }
      await _drainTimers(tester);
    });

    testWidgets('EditorialCollageStudioPage 四端零溢出与平板横屏 62% 画布 + 340dp 控制台', (
      tester,
    ) async {
      final fixture = await _buildFixture();
      addTearDown(() {
        _resetView(tester);
        _disposeFixture(fixture);
      });

      Widget buildPage() => EditorialCollageStudioPage(
        theme: fixture.theme,
        libraryStore: fixture.libraryStore,
        initialEntries: fixture.entries,
      );

      for (final vp in _kViewportMatrix) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: vp.size,
          child: buildPage(),
        );
        expect(
          errors,
          isEmpty,
          reason: 'EditorialCollageStudioPage 在 ${vp.label} 产生异常: $errors',
        );
        if (vp.size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('collage_tablet_landscape_split')),
            findsOneWidget,
          );
          final rail = find.byKey(const Key('collage_tablet_control_rail'));
          expect(rail, findsOneWidget);
          expect(tester.getSize(rail).width, closeTo(340.0, 0.5));
        } else if (vp.size == const Size(390, 844)) {
          expect(
            find.byKey(const Key('collage_tablet_landscape_split')),
            findsNothing,
          );
        }
      }
      await _drainTimers(tester);
    });
  });

  group('6. V11.0 已配对双人实时共管全链路接线（手机 390×844 与平板横屏 1280×800）', () {
    Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
    createPairedCoupleStores() async {
      int clock = 1765000000000;
      int nextNow() {
        clock += 1000;
        return clock;
      }

      final hub = MockSyncRelayHub(nowMsProvider: nextNow);
      final me = CoupleSpaceStore(
        initialMemberId: 'mem_me',
        initialDeviceId: 'dev_me_tablet',
        initialDisplayName: '林深',
        initialDeviceName: '林深的横屏平板',
        initialFormFactor: DeviceFormFactor.tablet,
        nowMsProvider: nextNow,
      );
      final partner = CoupleSpaceStore(
        initialMemberId: 'mem_ta',
        initialDeviceId: 'dev_ta_phone',
        initialDisplayName: '阿柠',
        initialDeviceName: '阿柠的手机',
        initialFormFactor: DeviceFormFactor.phone,
        nowMsProvider: nextNow,
      );
      final invite = await me.createWaxPairingInvite(spaceName: '山海同框空间');
      await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
      me.completePairingWithPartner(
        partnerMemberId: partner.myMemberId,
        partnerDisplayName: '阿柠',
        partnerDeviceId: partner.myDeviceId,
        partnerPublicKeyB64: partner.myPublicKeyB64,
        partnerDeviceName: '阿柠的手机',
        partnerFormFactor: DeviceFormFactor.phone,
      );
      await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
      await partner.connectTransport(
        hub.attachDevice(deviceId: partner.myDeviceId),
      );
      return (me: me, partner: partner, hub: hub);
    }

    testWidgets('相册页已配对共管：协作模式徽章、我传的/Ta传的/双人挚爱筛选、本地隐藏过滤与默契挑图跳转', (
      tester,
    ) async {
      final fixture = await _buildFixture();
      final paired = await createPairedCoupleStores();
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        _resetView(tester);
        _disposeFixture(fixture);
      });

      final String albumId = fixture.album.albumId;
      await paired.me.configureAlbumCollab(
        albumId: albumId,
        title: fixture.album.title,
        mode: AlbumCollabMode.equal,
      );
      await paired.me.addPhoto(
        photoId: 'p_day1_a',
        albumId: albumId,
        caption: '清晨洱海边的第一缕日光',
      );
      await paired.partner.addPhoto(
        photoId: 'p_day1_b',
        albumId: albumId,
        caption: '午后咖啡馆窗台的橘猫',
      );
      await paired.me.toggleDualHeart(photoId: 'p_day1_a', liked: true);
      await paired.partner.toggleDualHeart(photoId: 'p_day1_a', liked: true);
      await paired.me.syncNow();
      await paired.partner.syncNow();
      await paired.me.syncNow();

      for (final size in const <Size>[Size(390, 844), Size(1280, 800)]) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: size,
          child: AlbumPage(
            albumId: albumId,
            libraryStore: fixture.libraryStore,
            interactionStore: fixture.interactionStore,
            coupleSpaceStore: paired.me,
          ),
          vaultStore: fixture.vaultStore,
        );
        expect(errors, isEmpty, reason: '已配对 AlbumPage 在 $size 产生异常: $errors');
        expect(find.byKey(const Key('album_couple_collab_badge')), findsOneWidget);
        expect(find.byKey(const Key('album_filter_mine')), findsOneWidget);
        expect(find.byKey(const Key('album_filter_partner')), findsOneWidget);
        expect(find.byKey(const Key('album_filter_mutual')), findsOneWidget);
      }

      // 平板横屏打开协作模式弹层，并验证进入双人默契挑图页
      await tester.tap(find.byKey(const Key('album_couple_collab_badge')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('album_collab_mode_sheet')), findsOneWidget);
      Navigator.of(
        tester.element(find.byKey(const Key('album_collab_mode_sheet'))),
      ).pop();
      await _pumpFrames(tester, 250);

      await tester.tap(find.text('默契挑图'));
      await _pumpFrames(tester, 350);
      expect(find.byType(CoupleMatchTriagePage), findsOneWidget);
      await _drainTimers(tester);
    });

    testWidgets('看图页已配对共管：同屏浮层、微光批注展开/纯净态100%隐藏、双心切换与明信片交换面板', (
      tester,
    ) async {
      final fixture = await _buildFixture();
      final paired = await createPairedCoupleStores();
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        _resetView(tester);
        _disposeFixture(fixture);
      });

      await paired.me.addPhoto(
        photoId: 'p_day1_a',
        albumId: fixture.album.albumId,
        caption: '清晨洱海边的第一缕日光',
      );
      await paired.me.upsertPinNote(
        noteId: 'pin_v11_1',
        photoId: 'p_day1_a',
        normalizedX: 0.42,
        normalizedY: 0.36,
        text: '这里光线绝美',
      );

      for (final size in const <Size>[Size(390, 844), Size(1280, 800)]) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: size,
          child: PhotoViewerPage(
            entries: fixture.entries,
            initialIndex: 0,
            interactionStore: fixture.interactionStore,
            libraryStore: fixture.libraryStore,
            thumbnailProviders: const <String, ImageProvider>{},
            ritualsStore: fixture.ritualsStore,
            coupleSpaceStore: paired.me,
            initialCoViewing: true,
          ),
          vaultStore: fixture.vaultStore,
        );
        expect(
          errors,
          isEmpty,
          reason: '已配对 PhotoViewerPage 在 $size 产生异常: $errors',
        );
        expect(
          find.byKey(const Key('viewer_couple_pin_notes_overlay')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('viewer_couple_co_view_overlay')),
          findsOneWidget,
        );
        expect(find.text('这里光线绝美'), findsOneWidget);
        expect(
          find.byKey(const Key('viewer_dual_favorite_heart_btn')),
          findsOneWidget,
        );
        if (size == const Size(1280, 800)) {
          expect(
            find.byKey(const Key('viewer_couple_exchange_panel')),
            findsOneWidget,
          );
        }
      }

      // 在平板横屏下点退出同屏后轻点照片左舞台中央进入纯净态：微光批注与侧板 100% 隐藏
      await tester.tap(find.byKey(const Key('viewer_toggle_coview_btn')));
      await _pumpFrames(tester, 250);
      expect(
        find.byKey(const Key('viewer_couple_co_view_overlay')),
        findsNothing,
      );

      await tester.tapAt(const Offset(350, 380));
      await _pumpFrames(tester, 350);
      expect(find.text('这里光线绝美'), findsNothing);
      expect(
        find.byKey(const Key('viewer_wide_spread_side_panel')),
        findsNothing,
      );
      await _drainTimers(tester);
    });

    testWidgets('拾光页与时光胶囊页已配对共管：同框动态摘要卡跳转与远端投递胶囊卡零溢出，单人态零渲染', (
      tester,
    ) async {
      final fixture = await _buildFixture();
      final paired = await createPairedCoupleStores();
      addTearDown(() {
        paired.me.dispose();
        paired.partner.dispose();
        _resetView(tester);
        _disposeFixture(fixture);
      });

      // 单人未配对态：拾光页不渲染同框动态摘要卡（0 像素）
      final soloErrors = await _pumpAcrossMatrix(
        tester,
        size: const Size(390, 844),
        child: Scaffold(
          backgroundColor: fixture.theme.canvasBase,
          body: HomeMomentsTab(
            theme: fixture.theme,
            libraryStore: fixture.libraryStore,
            interactionStore: fixture.interactionStore,
            ritualsStore: fixture.ritualsStore,
            safeBottom: 0,
            onOpenPhotoEntries: (_, _) {},
            onPlayDayEntries: (_, _) {},
            onOpenTheaterHub: (_) {},
            onOpenWidgetStudio: () {},
            onOpenAnniversaries: () {},
            onScrollDelta: (_, _) {},
          ),
        ),
      );
      expect(soloErrors, isEmpty);
      expect(
        find.byKey(const Key('moments_couple_feed_summary_card')),
        findsNothing,
      );

      // 已配对态：手机竖屏与平板横屏均呈现同框动态摘要卡且点击可进入动态信箱
      for (final size in const <Size>[Size(390, 844), Size(1280, 800)]) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: size,
          child: Scaffold(
            backgroundColor: fixture.theme.canvasBase,
            body: HomeMomentsTab(
              theme: fixture.theme,
              libraryStore: fixture.libraryStore,
              interactionStore: fixture.interactionStore,
              ritualsStore: fixture.ritualsStore,
              coupleSpaceStore: paired.me,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: '已配对 HomeMomentsTab 在 $size 产生异常: $errors',
        );
        expect(
          find.byKey(const Key('moments_couple_feed_summary_card')),
          findsOneWidget,
        );
      }

      await tester.tap(find.byKey(const Key('moments_couple_feed_summary_card')));
      await _pumpFrames(tester, 350);
      expect(find.byType(CoupleActivityFeedPage), findsOneWidget);

      // 伴侣远端投递火漆时光胶囊 -> TimeCapsulesPage 零溢出渲染 RemoteTimeCapsuleDeliveryCard
      await paired.partner.deliverRemoteTimeCapsule(
        capsuleId: 'rc_v11_1',
        title: '来自阿柠的远方来信',
        unlockAtMs: DateTime.now()
            .add(const Duration(days: 7))
            .millisecondsSinceEpoch,
        sealedCiphertextB64: base64Encode(utf8.encode('encrypted-letter')),
      );
      await paired.partner.syncNow();
      await paired.me.syncNow();

      for (final size in const <Size>[Size(390, 844), Size(1280, 800)]) {
        final errors = await _pumpAcrossMatrix(
          tester,
          size: size,
          child: TimeCapsulesPage(
            theme: fixture.theme,
            libraryStore: fixture.libraryStore,
            ritualsStore: fixture.ritualsStore,
            interactionStore: fixture.interactionStore,
            coupleSpaceStore: paired.me,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: '已配对 TimeCapsulesPage 在 $size 产生异常: $errors',
        );
        expect(
          find.byKey(const ValueKey<String>('capsule_remote_delivery_rc_v11_1')),
          findsOneWidget,
        );
      }
      await _drainTimers(tester);
    });
  });
}
