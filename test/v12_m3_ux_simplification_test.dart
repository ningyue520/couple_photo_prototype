import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/couple_sync_center_page.dart';
import 'package:couple_photo_prototype/pages/home/home_header_bar.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/love_milestones_page.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/time_curtain_compare_page.dart';
import 'package:couple_photo_prototype/pages/today_capture_scan_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_anniversary_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/grid_drag_select_controller.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/top_dynamic_status_slot.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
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

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#233042',
      secondaryHex: '#2D2537',
      highlightHex: '#C5D5E8',
      isLight: false,
    );

AdaptivePhotoTheme _makeTheme([GalleryThemeId id = GalleryThemeId.warmPaper]) {
  return AdaptivePhotoTheme.fromGalleryTheme(
    themeId: id,
    ambientTintEnabled: false,
  );
}

String _writePng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

PhotoItem _photo(
  String id,
  String path, {
  String dateLabel = '2026.12.01',
  String location = '杭州西湖',
}) {
  return PhotoItem(
    id: id,
    assetPath: path,
    aspectHint: 'portrait',
    caption: '日常记录 $id',
    location: location,
    dateLabel: dateLabel,
    timeLabel: '18:20',
    takenAtMs: DateTime(2026, 12, 1, 18, 20).millisecondsSinceEpoch,
  );
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 300]) async {
  const int step = 45;
  final int count = (totalMs / step).ceil();
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void _setViewport(WidgetTester tester, Size size, {double dpr = 1.0}) {
  tester.view.physicalSize = size * dpr;
  tester.view.devicePixelRatio = dpr;
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores() async {
  var clock = 1765000000000;
  int nextNow() => clock += 1000;
  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_m3_me',
    initialDeviceId: 'dev_m3_me',
    initialDisplayName: '林深',
    initialDeviceName: '林深的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_m3_ta',
    initialDeviceId: 'dev_m3_ta',
    initialDisplayName: '阿柠',
    initialDeviceName: '阿柠的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final invite = await me.createWaxPairingInvite(spaceName: '山海同框空间');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
  me.completePairingWithPartner(
    partnerMemberId: partner.myMemberId,
    partnerDisplayName: '阿柠',
    partnerDeviceId: partner.myDeviceId,
    partnerPublicKeyB64: partner.myPublicKeyB64,
    partnerDeviceName: '阿柠的平板',
    partnerFormFactor: DeviceFormFactor.tablet,
  );
  await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
  await partner.connectTransport(hub.attachDevice(deviceId: partner.myDeviceId));
  return (me: me, partner: partner, hub: hub);
}

void main() {
  testWidgets('home header controls execute their screen reader actions', (tester) async {
    final handle = tester.ensureSemantics();
    var searches = 0;
    var settings = 0;
    var profiles = 0;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HomeMagazineHeader(
      theme: _makeTheme(), atmosphere: ThemeAtmosphere.morningLight,
      coupleLabel: '林深 & 阿柠', togetherDays: 520, albumCount: 3, totalPhotoCount: 18,
      onSearchTap: () => searches++, onAtmosphereTap: () {},
      onCoupleProfileTap: () => profiles++, onSettingsTap: () => settings++,
    ))));
    tester.semantics.tap(find.semantics.byLabel('搜索回忆'));
    tester.semantics.tap(find.semantics.byLabel('画廊设置与备份'));
    expect(searches, 1);
    expect(settings, 1);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HomeMagazineHeader(
      theme: _makeTheme(), atmosphere: ThemeAtmosphere.morningLight,
      coupleLabel: '林深 & 阿柠', togetherDays: 520, albumCount: 3, totalPhotoCount: 18,
      compactLandscape: true, onSearchTap: () {}, onAtmosphereTap: () {},
      onCoupleProfileTap: () => profiles++, onHeaderTap: () {},
    ))));
    tester.semantics.tap(find.semantics.byLabel('林深 & 阿柠，相伴 520 天，点按编辑纪念档案'));
    expect(profiles, 1);
    handle.dispose();
  });
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUpAll(() {
    tempDir = Directory.systemTemp.createTempSync('withyou_v12_m3_test_');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      if (call.method == 'read') return null;
      return true;
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_syncChannel, (call) async {
      throw MissingPluginException('test pure-memory sync fallback');
    });
    messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      switch (call.method) {
        case 'checkPermission':
          return <String, dynamic>{'status': 'granted'};
        case 'listMediaInRange':
          return <String, dynamic>{
            'totalCount': 2,
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'id': 'm3_t1',
                'uri': 'content://media/external/images/media/201',
                'displayName': 'scan_1.jpg',
                'mimeType': 'image/jpeg',
                'width': 1080,
                'height': 1440,
                'dateModifiedSec': nowMs ~/ 1000,
                'dateTakenMs': nowMs,
                'sizeBytes': 120000,
                'isScreenshot': false,
                'quickMediaKind': 'still',
              },
              <String, dynamic>{
                'id': 'm3_t2',
                'uri': 'content://media/external/images/media/202',
                'displayName': 'scan_2.jpg',
                'mimeType': 'image/jpeg',
                'width': 1080,
                'height': 1080,
                'dateModifiedSec': nowMs ~/ 1000,
                'dateTakenMs': nowMs - 30000,
                'sizeBytes': 110000,
                'isScreenshot': false,
                'quickMediaKind': 'still',
              },
            ],
          };
        case 'loadThumbnail':
          return Uint8List.fromList(_kTinyPng);
        case 'probeAnimatedBatch':
          return <String, dynamic>{};
        default:
          return null;
      }
    });
  });

  tearDownAll(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('V12.0 M3 · U-01 ~ U-10 页面极简重构与零缺口回归验收', () {
    testWidgets('U-01 单一灵动状态槽仲裁 + 首页刊头去框去铅笔去计数且大字号清晰', (
      tester,
    ) async {
      expect(
        TopDynamicStatusCoordinator.canShowImportProgress(
          toastVisible: false,
          importVisible: true,
        ),
        isTrue,
      );
      expect(
        TopDynamicStatusCoordinator.canShowImportProgress(
          toastVisible: true,
          importVisible: true,
        ),
        isFalse,
      );
      expect(
        TopDynamicStatusCoordinator.canShowCoViewInvite(
          toastVisible: false,
          importVisible: true,
          hasInvite: true,
        ),
        isFalse,
      );
      expect(
        TopDynamicStatusCoordinator.canShowCoViewInvite(
          toastVisible: false,
          importVisible: false,
          hasInvite: true,
        ),
        isTrue,
      );

      _setViewport(tester, const Size(320, 568));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = _makeTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.4),
            ),
            child: Scaffold(
              body: HomeMagazineHeader(
                theme: theme,
                atmosphere: ThemeAtmosphere.morningLight,
                coupleLabel: '林深 & 阿柠',
                togetherDays: 520,
                albumCount: 3,
                totalPhotoCount: 18,
                isCouplePaired: true,
                onSearchTap: () {},
                onAtmosphereTap: () {},
                onCoupleProfileTap: () {},
                onSettingsTap: () {},
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 180);

      expect(find.text('与你同框'), findsOneWidget);
      expect(find.byIcon(Icons.edit_outlined), findsNothing);
      expect(find.textContaining('3 本 · 18 帧'), findsNothing);
      final subtitleBtn = find.byKey(
        const Key('home_header_couple_subtitle_btn'),
      );
      expect(subtitleBtn, findsOneWidget);
      expect(tester.getSize(subtitleBtn).height, greaterThanOrEqualTo(44.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-02 & U-03 双人共管中心去重 + 安全折叠栏 + 同步中心移除网盘仅保留局域网与去黑话', (
      tester,
    ) async {
      final paired = await _createPairedStores();
      addTearDown(paired.me.dispose);
      addTearDown(paired.partner.dispose);

      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = _makeTheme();

      // U-02
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoupleSpaceHubPage(
              store: paired.me,
              theme: theme,
              embedded: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      expect(find.byKey(const Key('overview_quick_unbind_btn')), findsNothing);
      expect(
        find.byKey(const Key('couple_safety_actions_accordion')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('open_graceful_unbind_btn')), findsNothing);

      final toggle = find.byKey(const Key('couple_safety_actions_toggle'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const Key('open_graceful_unbind_btn')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // U-03：仅保留局域网连接与去黑话，同步/备份界面不再出现任何网盘/云端选项
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoupleSyncCenterPage(
              store: paired.me,
              theme: theme,
              embedded: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      expect(
        find.byKey(const Key('sync_simple_connection_card')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('sync_simple_sync_now_btn')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('sync_show_my_lan_qr_btn')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('bandwidth_policy_card')), findsOneWidget);
      expect(
        find.byKey(const Key('sync_privacy_vault_footnote')),
        findsOneWidget,
      );
      expect(find.textContaining('Handshake'), findsNothing);
      expect(find.textContaining('Endpoint'), findsNothing);
      expect(find.textContaining('WebDAV'), findsNothing);
      expect(tester.takeException(), isNull);

      // 主人决策回归：即使导入含旧版网盘/云端配置的快照，同步中心也绝不展示任何网盘/云端入口或文案
      final snap = Map<String, dynamic>.from(
        paired.me.exportPersistenceSnapshot(),
      );
      snap['space'] =
          Map<String, dynamic>.from(snap['space'] as Map<String, dynamic>)
            ..['transportKind'] = 'webdav';
      snap['transportMeta'] = <String, dynamic>{
        'webdavUrl': 'https://demo.invalid/dav/',
        'webdavBaseUrl': 'https://demo.invalid/dav/',
        'cloudUrl': 'https://cloud.demo.invalid/',
        'endpointUrl': 'https://demo.invalid/dav/',
        'webdavUser': 'tester@demo.invalid',
      };
      final legacyStore = CoupleSpaceStore(
        initialMemberId: paired.me.myMemberId,
        initialDeviceId: paired.me.myDeviceId,
        initialDisplayName: '林深',
        initialDeviceName: '林深的手机',
        initialFormFactor: DeviceFormFactor.phone,
      );
      addTearDown(legacyStore.dispose);
      await tester.runAsync(() async {
        legacyStore.importPersistenceSnapshot(snap);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoupleSyncCenterPage(
              key: const ValueKey<String>('lan_only_legacy_snapshot_sync_center'),
              store: legacyStore,
              theme: theme,
              embedded: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      for (final removedKey in const <String>[
        'sync_standby_channels_section',
        'sync_standby_webdav_toggle',
        'sync_standby_cloud_toggle',
        'webdav_preset_jianguoyun',
        'webdav_preset_synology',
        'webdav_preset_nextcloud',
        'webdav_preset_custom',
        'sync_webdav_url_field',
        'webdav_reauth_banner',
        'webdav_unreachable_banner',
        'cloud_readiness_status_badge',
        'sync_restore_cloud_banner',
      ]) {
        expect(find.byKey(Key(removedKey)), findsNothing);
      }
      for (final removedText in const <String>[
        '坚果云',
        '群晖',
        'Nextcloud',
        '自定义网盘',
        '加密网盘',
        '备用同步通道',
        '异地云同步',
        '恢复云同步',
        '云盘',
      ]) {
        expect(find.textContaining(removedText), findsNothing);
      }
      expect(
        tester
            .widget<Text>(find.byKey(const Key('sync_simple_status_title')))
            .data,
        '等待自动连线',
      );
      expect(find.byKey(const Key('scan_lan_qr_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('sync_show_my_lan_qr_btn')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-04 拾光 Tab：手机首屏 6 入口全保留带徽标 + 平板移除重复 4 格统计块', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'mom_m3.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      lib.createAlbum(
        title: '拾光手账',
        category: '日常',
        initialPhotos: <PhotoItem>[_photo('m3_mom_p1', p1)],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      final rit = RitualsStore();
      await rit.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rit.dispose);

      final theme = _makeTheme();

      // P2-8：320×568 小屏不滚动首屏 6 张入口卡片全部直接 hitTestable() 且末张可点
      var widgetStudioTappedCount = 0;
      _setViewport(tester, const Size(320, 568));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              ritualsStore: rit,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () => widgetStudioTappedCount += 1,
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      for (final cardKey in const <Key>[
        Key('moments_card_bucket_list'),
        Key('moments_card_footprint'),
        Key('moments_card_capsule'),
        Key('moments_card_theater'),
        Key('moments_milestones_entry'),
        Key('moments_widget_studio_entry'),
      ]) {
        expect(
          find.byKey(cardKey).hitTestable(),
          findsOneWidget,
          reason: '320x568 首屏不滚动应直接可点: $cardKey',
        );
      }
      await tester.tap(find.byKey(const Key('moments_widget_studio_entry')));
      await _pumpFrames(tester, 120);
      expect(widgetStudioTappedCount, 1);

      _setViewport(tester, const Size(390, 844));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              ritualsStore: rit,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () => widgetStudioTappedCount += 1,
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      expect(
        find.byKey(const Key('moments_phone_six_entry_grid')),
        findsOneWidget,
      );
      for (final cardKey in const <Key>[
        Key('moments_card_bucket_list'),
        Key('moments_card_footprint'),
        Key('moments_card_capsule'),
        Key('moments_card_theater'),
        Key('moments_milestones_entry'),
        Key('moments_widget_studio_entry'),
      ]) {
        expect(
          find.byKey(cardKey).hitTestable(),
          findsOneWidget,
          reason: '390x844 首屏不滚动应直接可点: $cardKey',
        );
      }
      expect(find.text('0/100'), findsOneWidget);
      expect(find.text('1 城'), findsOneWidget);

      _setViewport(tester, const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: lib,
              interactionStore: mem,
              ritualsStore: rit,
              safeBottom: 0,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 260);

      expect(find.byKey(const Key('moments_tablet_metrics_2x2')), findsNothing);
      expect(
        find.byKey(const Key('moments_countdown_anniversary_pill')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-05 看图页：0 悄悄话极简微横线消 ·0 噪音 + 更多菜单顶排 4 枚高频大图标', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'viewer_m3_1.png');
      final p2 = _writePng(tempDir, 'viewer_m3_2.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final album = lib.createAlbum(
        title: '看图极简测试',
        category: '日常',
        initialPhotos: <PhotoItem>[_photo('vm3_1', p1), _photo('vm3_2', p2)],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);

      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final entries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: mem,
            libraryStore: lib,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      expect(find.byKey(const Key('viewer_flip_edge_handle')), findsOneWidget);
      expect(find.textContaining('· 0'), findsNothing);

      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);

      expect(find.byKey(const Key('liquid_menu_top_quick_row')), findsOneWidget);
      final quickShareBtn = find.byKey(const Key('viewer_quick_share_btn'));
      expect(quickShareBtn.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const Key('viewer_quick_postcard_btn')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('viewer_quick_compare_btn')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('viewer_quick_widget_btn')).hitTestable(),
        findsOneWidget,
      );
      expect(find.text('编辑心情短句与地点'), findsOneWidget);

      // P2-7：看图更多顶排、清单与底部双分按钮热区尺寸严格 >= 44×44dp
      for (final btnKey in const <Key>[
        Key('viewer_quick_share_btn'),
        Key('viewer_quick_postcard_btn'),
        Key('viewer_quick_compare_btn'),
        Key('viewer_quick_widget_btn'),
      ]) {
        final sz = tester.getSize(find.byKey(btnKey));
        expect(sz.width, greaterThanOrEqualTo(44.0));
        expect(sz.height, greaterThanOrEqualTo(44.0));
      }
      expect(
        tester.getSize(find.text('编辑心情短句与地点')).height,
        greaterThanOrEqualTo(14.0),
      );
      expect(
        tester
            .getSize(find.byKey(const Key('viewer_move_to_vault_tile')))
            .height,
        greaterThanOrEqualTo(44.0),
      );
      expect(
        tester.getSize(find.text('删除这张照片')).height,
        greaterThanOrEqualTo(14.0),
      );

      // P2-5：拦截系统分享通道，验证看图顶排「分享」走原生 shareFile 原图分享
      final List<({String method, Object? args})> viewerMediaCalls =
          <({String method, Object? args})>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        viewerMediaCalls.add((method: call.method, args: call.arguments));
        if (call.method == 'checkPrivatePhotos') {
          return List<bool>.filled((call.arguments['filePaths'] as List).length, true);
        }
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null));

      await tester.tap(quickShareBtn);
      await _pumpFrames(tester, 260);
      lib.setHiddenSearchIds(['vm3_1']);
      await tester.tap(find.text('隐私分享'));
      await _pumpFrames(tester, 260);
      expect(viewerMediaCalls.where((c) => c.method == 'shareFile'), isEmpty);

      lib.setHiddenSearchIds([]);
      await tester.tap(find.byTooltip('更多操作'));
      await _pumpFrames(tester, 360);
      await tester.tap(find.byKey(const Key('viewer_quick_share_btn')));
      await _pumpFrames(tester, 260);
      await tester.tap(find.text('隐私分享'));
      await _pumpFrames(tester, 260);
      expect(
        viewerMediaCalls.any(
          (c) =>
              c.method == 'shareFile' &&
              c.args is Map &&
              (c.args as Map)['filePath'] == p1,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-06 画廊设置中心：单排金刚方块 + 4 分类锚点 + 5 舱存储明细折叠且 320dp 零溢出', (
      tester,
    ) async {
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);

      _setViewport(tester, const Size(320, 568));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = _makeTheme();
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.4),
            ),
            child: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('m3_open_settings'),
                    onPressed: () => unawaited(
                      showGallerySettingsSheet(
                        context,
                        libraryStore: lib,
                        interactionStore: mem,
                        theme: theme,
                      ),
                    ),
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('m3_open_settings')));
      await _pumpFrames(tester, 360);

      expect(find.byKey(const Key('settings_quick_hub_grid')), findsOneWidget);
      // P2-11：手机端补齐第 4 枚「离线换机」快捷方块，且继续严禁手机展示电子时钟
      expect(find.byKey(const Key('settings_trash_tile')), findsOneWidget);
      expect(find.byKey(const Key('settings_vault_tile')), findsOneWidget);
      expect(
        find.byKey(const Key('settings_widget_studio_tile')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('settings_quick_backup_tile')), findsOneWidget);
      expect(find.byKey(const Key('settings_clock_album_tile')), findsNothing);

      expect(find.byKey(const Key('settings_anchor_bar')), findsOneWidget);
      for (final anchorKey in const <Key>[
        Key('settings_anchor_experience'),
        Key('settings_anchor_backup'),
        Key('settings_anchor_privacy'),
        Key('settings_anchor_storage'),
      ]) {
        final anchorFinder = find.byKey(anchorKey);
        expect(anchorFinder, findsOneWidget);
        // P2-7：320dp 极窄屏设置锚点芯片热区必须严格 >= 44×44dp
        final sz = tester.getSize(anchorFinder);
        expect(sz.width, greaterThanOrEqualTo(44.0));
        expect(sz.height, greaterThanOrEqualTo(44.0));
      }

      // P2-6：打开备份导出弹窗验证已接入 GalleryModalActionRow 且在 320dp 零异常
      await tester.tap(find.byKey(const Key('settings_quick_backup_tile')));
      await _pumpFrames(tester, 300);
      if (find
          .byKey(const Key('backup_export_passphrase_dialog'))
          .evaluate()
          .isNotEmpty) {
        expect(
          find.descendant(
            of: find.byKey(const Key('backup_export_passphrase_dialog')),
            matching: find.byType(GalleryModalActionRow),
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('取消'));
        await _pumpFrames(tester, 220);
      }

      final storageCard = find.byKey(
        const Key('settings_storage_dashboard_card'),
      );
      await tester.ensureVisible(storageCard);
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const Key('settings_storage_segments_detail')),
        findsNothing,
      );

      final detailsToggle = find.byKey(
        const Key('settings_storage_details_toggle'),
      );
      await tester.ensureVisible(detailsToggle);
      await tester.tap(detailsToggle);
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const Key('settings_storage_segments_detail')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('settings_storage_quick_clean_btn')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      // 平板端（1280x800）传入 onOpenClockAlbum 时 4 枚中包含电子时钟
      await tester.tapAt(const Offset(10, 10));
      await _pumpFrames(tester, 220);
      _setViewport(tester, const Size(1280, 800));
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('m3_open_tablet_settings'),
                  onPressed: () => unawaited(
                    showGallerySettingsSheet(
                      context,
                      libraryStore: lib,
                      interactionStore: mem,
                      theme: theme,
                      onOpenClockAlbum: () {},
                    ),
                  ),
                  child: const Text('打开平板设置'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('m3_open_tablet_settings')));
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('settings_clock_album_tile')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-07 对比模式同页互切 + 今日快扫与默契挑图一键撤回上一张', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'cmp_m3_a.png');
      final p2 = _writePng(tempDir, 'cmp_m3_b.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final photoA = _photo('cmp_a', p1);
      final photoB = _photo('cmp_b', p2, dateLabel: '2025.05.20');
      final album = lib.createAlbum(
        title: '同框对比册',
        category: '旅行',
        initialPhotos: <PhotoItem>[photoA, photoB],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      final paired = await _createPairedStores();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(paired.me.dispose);
      addTearDown(paired.partner.dispose);

      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final theme = _makeTheme();

      // 1) PhotoComparePage 同页切时光卷帘再切回并排
      await tester.pumpWidget(
        MaterialApp(
          home: PhotoComparePage(
            photoA: photoA,
            photoB: photoB,
            libraryStore: lib,
            interactionStore: mem,
            albumId: album.albumId,
          ),
        ),
      );
      await _pumpFrames(tester, 260);
      expect(find.byKey(const Key('compare_stage')), findsOneWidget);
      await tester.tap(find.byKey(const Key('compare_mode_curtain_btn')));
      await _pumpFrames(tester, 200);
      expect(find.byKey(const Key('inline_curtain_stage')), findsOneWidget);
      await tester.tap(find.byKey(const Key('compare_mode_side_by_side_btn')));
      await _pumpFrames(tester, 200);
      expect(find.byKey(const Key('compare_stage')), findsOneWidget);

      // 2) TimeCurtainComparePage 同页切并排微距
      await tester.pumpWidget(
        MaterialApp(
          home: TimeCurtainComparePage(
            theme: theme,
            currentPhoto: photoA,
            originPhoto: photoB,
          ),
        ),
      );
      await _pumpFrames(tester, 260);
      expect(
        find.byKey(const Key('time_curtain_drag_surface')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('compare_mode_side_by_side_btn')));
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const Key('inline_side_by_side_stage')),
        findsOneWidget,
      );

      // 3) TodayCaptureScanPage 一键撤回勾选 + P2-4 拖选记录快照并支持撤回
      await tester.pumpWidget(
        MaterialApp(
          home: TodayCaptureScanPage(theme: theme, libraryStore: lib),
        ),
      );
      await _pumpFrames(tester, 400);
      expect(find.text('导入 0'), findsOneWidget);
      await tester.tap(find.byKey(const Key('today_scan_select_all_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('导入 2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('today_scan_undo_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('导入 0'), findsOneWidget);

      final dragRegion = tester.widget<GridDragSelectRegion>(
        find.byType(GridDragSelectRegion),
      );
      dragRegion.onApplySelection('m3_t1', true);
      await _pumpFrames(tester, 180);
      expect(find.text('导入 1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('today_scan_undo_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('导入 0'), findsOneWidget);

      // 4) CoupleMatchTriagePage 一键撤回上一张投票 + P1-3 会话投票真撤回 & 末张等待/报告页可撤回
      await paired.me.createCoTriageSession(
        sessionId: 'm3_triage_sess',
        albumId: album.albumId,
        photoIds: <String>['cmp_a', 'cmp_b'],
        revealOnlyWhenBothVoted: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoupleMatchTriagePage(
              store: paired.me,
              theme: theme,
              albumId: album.albumId,
              initialSessionId: 'm3_triage_sess',
              candidatePhotoIds: const <String>['cmp_a', 'cmp_b'],
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('match_triage_undo_btn')), findsNothing);
      await tester.tap(find.byKey(const Key('triage_vote_keep_btn')));
      await _pumpFrames(tester, 280);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_a']?[paired.me.myMemberId],
        CoTriageVote.keep,
      );
      expect(find.byKey(const Key('match_triage_undo_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('match_triage_undo_btn')));
      await _pumpFrames(tester, 240);
      expect(find.textContaining('NO.01'), findsOneWidget);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_a']?[paired.me.myMemberId],
        isNull,
      );

      // 重新投完第 1 张和第 2 张进入等待伴侣页：末张之后仍可撤回最后一张的投票
      await tester.tap(find.byKey(const Key('triage_vote_keep_btn')));
      await _pumpFrames(tester, 240);
      await tester.tap(find.byKey(const Key('triage_vote_discard_btn')));
      await _pumpFrames(tester, 280);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_b']?[paired.me.myMemberId],
        CoTriageVote.discard,
      );
      expect(find.byKey(const Key('match_triage_undo_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('match_triage_undo_btn')));
      await _pumpFrames(tester, 240);
      expect(find.textContaining('NO.02'), findsOneWidget);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_b']?[paired.me.myMemberId],
        isNull,
      );

      // 伴侣完成投票后自己也投完末张进入结果报告页：未关闭会话前仍保留撤回能力
      await paired.me.syncNow();
      await paired.partner.syncNow();
      await paired.partner.castCoTriageVote(
        sessionId: 'm3_triage_sess',
        photoId: 'cmp_a',
        vote: CoTriageVote.keep,
        albumId: album.albumId,
      );
      await paired.partner.castCoTriageVote(
        sessionId: 'm3_triage_sess',
        photoId: 'cmp_b',
        vote: CoTriageVote.keep,
        albumId: album.albumId,
      );
      await paired.partner.syncNow();
      await paired.me.syncNow();
      await _pumpFrames(tester, 180);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_a']?[paired.partner.myMemberId],
        CoTriageVote.keep,
      );
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_b']?[paired.partner.myMemberId],
        CoTriageVote.keep,
      );
      await tester.tap(find.byKey(const Key('triage_vote_keep_btn')));
      await _pumpFrames(tester, 300);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_b']?[paired.me.myMemberId],
        CoTriageVote.keep,
        reason: 'my cmp_b vote should apply after revisit',
      );
      expect(find.byKey(const Key('triage_reveal_report')), findsOneWidget);
      expect(find.byKey(const Key('match_triage_undo_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('match_triage_undo_btn')));
      await _pumpFrames(tester, 260);
      expect(find.textContaining('NO.02'), findsOneWidget);
      expect(
        paired.me.mergeEngine.coTriageSessions['m3_triage_sess']
            ?.votes['cmp_b']?[paired.me.myMemberId],
        isNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-08 相册内页顶栏列数切换与多选无缩字直达操作坞（全选当天 / 移入暗室 / 分享）', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'alb_m3_1.png');
      final p2 = _writePng(tempDir, 'alb_m3_2.png');
      final p3 = _writePng(tempDir, 'alb_m3_3.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final album = lib.createAlbum(
        title: '春日旅行',
        category: '旅行',
        initialPhotos: <PhotoItem>[
          _photo('am3_1', p1, dateLabel: '2026.12.01'),
          _photo('am3_2', p2, dateLabel: '2026.12.01'),
          _photo('am3_3', p3, dateLabel: '2026.12.02'),
        ],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);

      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: album.albumId,
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      final colToggle = find.byKey(const Key('album_column_count_toggle'));
      await tester.ensureVisible(colToggle);
      expect(colToggle, findsOneWidget);
      await tester.tap(colToggle);
      await _pumpFrames(tester, 220);

      await tester.tap(find.text('管理').first);
      await _pumpFrames(tester, 220);

      expect(
        find.byKey(const Key('album_selection_bottom_bar')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('album_selection_bottom_bar')),
          matching: find.byType(FittedBox),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const Key('album_selection_select_day_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('album_selection_vault_btn')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('album_selection_share_btn')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('album_selection_select_day_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('已选 2 帧'), findsOneWidget);
      expect(
        find.byKey(const Key('album_selection_collage_btn')),
        findsOneWidget,
      );

      // P2-5：相册多选点「分享」1 张走 shareFile、2 张与 7 张及以上直接走 shareFiles 原图多图分享
      final List<({String method, Object? args})> albumShareCalls =
          <({String method, Object? args})>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        albumShareCalls.add((method: call.method, args: call.arguments));
        if (call.method == 'checkPrivatePhotos') {
          return List<bool>.filled((call.arguments['filePaths'] as List).length, true);
        }
        return true;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null),
      );

      // 先测已选 2 帧 -> shareFiles
      await tester.tap(find.byKey(const Key('album_selection_share_btn')));
      await _pumpFrames(tester, 220);
      await tester.tap(find.text('隐私分享'));
      await _pumpFrames(tester, 220);
      expect(
        albumShareCalls.any(
          (c) =>
              c.method == 'shareFiles' &&
              c.args is Map &&
              ((c.args as Map)['filePaths'] as List).length == 2,
        ),
        isTrue,
      );

      // P1-2：新增空日期照片场景（首张 dateLabel 为空且无拍摄/创建时间），全选当天仅选中 1 帧，绝不跨天扩选到其他日期
      final undatedPhoto = PhotoItem(
        id: 'undated_1',
        assetPath: p1,
        aspectHint: 'portrait',
        caption: '无日期旧照片',
        location: '老家',
        dateLabel: '',
        timeLabel: '',
        createdAtMs: 0,
      );
      final undatedAlbum = lib.createAlbum(
        title: '空日期防误选测试',
        category: '日常',
        initialPhotos: <PhotoItem>[
          undatedPhoto,
          _photo('dated_a', p2, dateLabel: '2026.11.01'),
          _photo('dated_b', p3, dateLabel: '2026.12.02'),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: undatedAlbum.albumId,
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      );
      await _pumpFrames(tester, 300);
      await tester.tap(find.text('管理').first);
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('album_selection_select_day_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('已选 1 帧'), findsOneWidget);

      // 选 1 张点分享 -> 走 shareFile 原图分享
      await tester.tap(find.byKey(const Key('album_selection_share_btn')));
      await _pumpFrames(tester, 200);
      await tester.tap(find.text('隐私分享'));
      await _pumpFrames(tester, 200);
      expect(
        albumShareCalls.any((c) => c.method == 'shareFile'),
        isTrue,
      );

      // 7 张以上照片全选点分享 -> 走 shareFiles 多图分享（不限 2~6 张）
      final sevenAlbum = lib.createAlbum(
        title: '七图原图分享',
        category: '旅行',
        initialPhotos: List<PhotoItem>.generate(
          7,
          (i) => _photo('s7_$i', _writePng(tempDir, 's7_$i.png'), dateLabel: '2026.12.05'),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: sevenAlbum.albumId,
            libraryStore: lib,
            interactionStore: mem,
          ),
        ),
      );
      await _pumpFrames(tester, 300);
      await tester.tap(find.text('管理').first);
      await _pumpFrames(tester, 200);
      await tester.tap(find.byKey(const Key('album_selection_select_day_btn')));
      await _pumpFrames(tester, 200);
      expect(find.text('已选 7 帧'), findsOneWidget);
      await tester.tap(find.byKey(const Key('album_selection_share_btn')));
      await _pumpFrames(tester, 220);
      await tester.tap(find.text('隐私分享'));
      await _pumpFrames(tester, 220);
      expect(
        albumShareCalls.any(
          (c) =>
              c.method == 'shareFiles' &&
              c.args is Map &&
              ((c.args as Map)['filePaths'] as List).length == 7,
        ),
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('U-09 纪念日抽屉 ↔ 里程碑纵轴双向打通 & U-10 空状态隐私小标与三端弹窗按钮', (
      tester,
    ) async {
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);

      final theme = _makeTheme();

      // 1) U-09 纪念日抽屉底部直达里程碑回调
      var jumpedToMilestones = false;
      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('m3_open_anniv'),
                  onPressed: () => unawaited(
                    showCoupleAnniversarySheet(
                      context,
                      libraryStore: lib,
                      theme: theme,
                      onOpenMilestones: () => jumpedToMilestones = true,
                    ),
                  ),
                  child: const Text('打开纪念日'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('m3_open_anniv')));
      await _pumpFrames(tester, 320);

      final toMilestonesBtn = find.byKey(
        const Key('anniversary_open_milestones_btn'),
      );
      await tester.ensureVisible(toMilestonesBtn);
      expect(
        tester.getSize(toMilestonesBtn).height,
        greaterThanOrEqualTo(44.0),
      );
      await tester.tap(toMilestonesBtn);
      await _pumpFrames(tester, 240);
      expect(jumpedToMilestones, isTrue);

      // 2) U-09 里程碑页面顶栏直达纪念日管理回调
      var jumpedToAnniv = false;
      await tester.pumpWidget(
        MaterialApp(
          home: LoveMilestonesPage(
            libraryStore: lib,
            interactionStore: mem,
            onOpenAnniversaries: () => jumpedToAnniv = true,
          ),
        ),
      );
      await _pumpFrames(tester, 260);
      final manageAnnivBtn = find.byKey(
        const Key('milestones_manage_anniversaries_btn'),
      );
      expect(manageAnnivBtn, findsOneWidget);
      expect(tester.getSize(manageAnnivBtn).height, greaterThanOrEqualTo(44.0));
      await tester.tap(manageAnnivBtn);
      await _pumpFrames(tester, 160);
      expect(jumpedToAnniv, isTrue);

      // 3) U-10 三视口压测（320x568@1.4x, 390x844@1.5x, 1280x800）空状态隐私弹窗 & GalleryModalActionRow
      for (final vp in const <({Size size, double scale})>[
        (size: Size(320, 568), scale: 1.4),
        (size: Size(390, 844), scale: 1.5),
        (size: Size(1280, 800), scale: 1.0),
      ]) {
        _setViewport(tester, vp.size);
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(
                size: vp.size,
                textScaler: TextScaler.linear(vp.scale),
              ),
              child: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Expanded(
                        child: GalleryEmptyState(
                          theme: theme,
                          title: '这里静候第一段回忆',
                          subtitle: '把日常光影都安心存放在这',
                          actionLabel: '新建相册',
                          onAction: () {},
                          privacyBadgeLabel: '本机存储 · 零外联说明',
                        ),
                      ),
                      GalleryModalActionRow(
                        theme: theme,
                        secondaryLabel: '稍后再说',
                        secondaryKey: const Key('m3_modal_secondary'),
                        onSecondary: () {},
                        primaryLabel: '立即确认保存',
                        primaryKey: const Key('m3_modal_primary'),
                        onPrimary: () {},
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 200);

        final badge = find.byKey(const Key('empty_state_privacy_badge'));
        expect(badge, findsOneWidget);
        expect(tester.getSize(badge).height, greaterThanOrEqualTo(44.0));
        expect(
          tester
              .getSize(find.byKey(const Key('m3_modal_primary')))
              .height,
          greaterThanOrEqualTo(44.0),
        );
        expect(
          tester
              .getSize(find.byKey(const Key('m3_modal_secondary')))
              .height,
          greaterThanOrEqualTo(44.0),
        );

        await tester.tap(badge);
        await _pumpFrames(tester, 220);
        expect(
          find.byKey(const Key('empty_state_privacy_dialog')),
          findsOneWidget,
        );
        await tester.tap(find.text('知道了'));
        await _pumpFrames(tester, 180);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('P2-6 真实业务空态隐私小标区分单/双人 & 移除设备弹窗用 GalleryModalActionRow', (
      tester,
    ) async {
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      final theme = _makeTheme();

      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1) HomeTimelineView 未配对 vs 已配对空态分别呈现本机与双人加密隐私标签
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeTimelineView(
              theme: theme,
              interactionStore: mem,
              filteredEntries: const <LibraryPhotoEntry>[],
              gridColumns: 3,
              timelineFilter: TimelineFilter.all,
              isSelecting: false,
              selectedCompositeKeys: const <String>{},
              hiddenSourcePhotoId: ValueNotifier<String?>(null),
              safeBottom: 0,
              compositeKeyFor: (e) => e.photo.id,
              onGridColumnsChanged: (_) {},
              onToggleSelecting: () {},
              onFilterChanged: (_) {},
              onEmptyActionTap: () {},
              onToggleSelectEntry: (_, _) {},
              onStartSelectEntry: (_) {},
              isCouplePaired: false,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);
      expect(
        find.byKey(const Key('empty_state_privacy_badge')),
        findsOneWidget,
      );
      expect(find.textContaining('仅存本机'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HomeTimelineView(
              theme: theme,
              interactionStore: mem,
              filteredEntries: const <LibraryPhotoEntry>[],
              gridColumns: 3,
              timelineFilter: TimelineFilter.all,
              isSelecting: false,
              selectedCompositeKeys: const <String>{},
              hiddenSourcePhotoId: ValueNotifier<String?>(null),
              safeBottom: 0,
              compositeKeyFor: (e) => e.photo.id,
              onGridColumnsChanged: (_) {},
              onToggleSelecting: () {},
              onFilterChanged: (_) {},
              onEmptyActionTap: () {},
              onToggleSelectEntry: (_, _) {},
              onStartSelectEntry: (_) {},
              isCouplePaired: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);
      expect(find.textContaining('双人端到端加密'), findsOneWidget);

      // 2) showMemorySearchSheet 搜索无结果真实页面渲染本机离线检索隐私徽标
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  key: const Key('m3_open_search_sheet'),
                  onPressed: () => unawaited(
                    showMemorySearchSheet(
                      context,
                      libraryStore: lib,
                      interactionStore: mem,
                      theme: theme,
                      onOpenAlbum: (_) {},
                      onOpenPhoto: (_, _) {},
                    ),
                  ),
                  child: const Text('打开搜索'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 120);
      await tester.tap(find.byKey(const Key('m3_open_search_sheet')));
      await _pumpFrames(tester, 300);
      await tester.enterText(find.byType(TextField).first, '绝对不存在的关键词_xyz');
      await _pumpFrames(tester, 450);
      expect(
        find.byKey(const Key('empty_state_privacy_badge')),
        findsOneWidget,
      );
      expect(find.textContaining('本机离线检索'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await _pumpFrames(tester, 220);

      // 3) CoupleSpaceHubPage 移除设备弹窗使用 GalleryModalActionRow
      final paired = await _createPairedStores();
      addTearDown(paired.me.dispose);
      addTearDown(paired.partner.dispose);
      final rawSnap = Map<String, dynamic>.from(
        paired.me.exportPersistenceSnapshot(),
      );
      final rawSpace = Map<String, dynamic>.from(
        rawSnap['space'] as Map<dynamic, dynamic>,
      );
      final rawMembers = List<dynamic>.from(
        rawSpace['members'] as List<dynamic>,
      );
      for (int i = 0; i < rawMembers.length; i++) {
        final m = Map<String, dynamic>.from(rawMembers[i] as Map);
        if (m['memberId'] == paired.me.myMemberId) {
          final devs = List<dynamic>.from(m['devices'] as List<dynamic>);
          devs.add(<String, dynamic>{
            'deviceId': 'dev_m3_me_second',
            'deviceName': '林深的备用平板',
            'formFactor': 'tablet',
            'appVersion': '12.0.0',
            'isCurrentDevice': false,
            'isOnline': false,
            'addedAtMs': 1765000000000,
          });
          m['devices'] = devs;
          rawMembers[i] = m;
        }
      }
      rawSpace['members'] = rawMembers;
      rawSnap['space'] = rawSpace;
      final twoDeviceStore = CoupleSpaceStore(
        initialMemberId: paired.me.myMemberId,
        initialDeviceId: paired.me.myDeviceId,
        initialDisplayName: '林深',
        initialDeviceName: '林深的手机',
        initialFormFactor: DeviceFormFactor.phone,
      );
      addTearDown(twoDeviceStore.dispose);
      await tester.runAsync(() async {
        twoDeviceStore.importPersistenceSnapshot(rawSnap);
      });

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CoupleSpaceHubPage(
              store: twoDeviceStore,
              theme: theme,
              embedded: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 300);

      final revokeBtn = find.byKey(const Key('revoke_device_btn_dev_m3_me_second'));
      await tester.ensureVisible(revokeBtn);
      await tester.tap(revokeBtn);
      await _pumpFrames(tester, 260);
      expect(
        find.byKey(const Key('revoke_device_confirm_dialog')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('revoke_device_confirm_dialog')),
          matching: find.byType(GalleryModalActionRow),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('先留着'));
      await _pumpFrames(tester, 200);
      expect(tester.takeException(), isNull);
    });

    testWidgets('P2-9 里程碑↔纪念日互跳不叠栈 & P2-10 相册页同屏邀请接入顶部单一状态槽仲裁', (
      tester,
    ) async {
      final p1 = _writePng(tempDir, 'shell_m3_1.png');
      final lib = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await lib.load();
      final sharedAlb = lib.createAlbum(
        title: '双人同看册',
        category: '日常',
        initialPhotos: <PhotoItem>[_photo('sh_m3_1', p1)],
      );
      final mem = MemoryInteractionStore(useDetailedStorage: false);
      await mem.load();
      final rit = RitualsStore();
      await rit.load();
      final paired = await _createPairedStores();
      addTearDown(lib.dispose);
      addTearDown(mem.dispose);
      addTearDown(rit.dispose);
      addTearDown(paired.me.dispose);
      addTearDown(paired.partner.dispose);

      _setViewport(tester, const Size(390, 844));
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // P2-10：伴侣发起同屏邀请时，停在首页相册页也走 TopDynamicStatusCoordinator 与 GlassToast 严格互斥
      await tester.runAsync(() async {
        await paired.partner.addPhoto(
          photoId: 'sh_m3_1',
          albumId: sharedAlb.albumId,
          caption: '同看照片',
          layerOverride: SpaceIsolationLayer.shared,
        );
        await paired.partner.broadcastCoViewState(
          sessionId: 'sess_coview_m3',
          activeAlbumId: sharedAlb.albumId,
          activePhotoId: 'sh_m3_1',
          isFollowing: true,
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            libraryStore: lib,
            interactionStore: mem,
            ritualsStore: rit,
            coupleSpaceStore: paired.me,
          ),
        ),
      );
      await _pumpFrames(tester, 450);

      expect(
        TopDynamicStatusCoordinator.instance.activeKind,
        TopDynamicStatusKind.coViewInvite,
      );
      expect(
        find.byKey(const Key('home_co_view_invite_banner')),
        findsOneWidget,
      );

      final ctx = tester.element(find.byType(HomeShellPage));
      GlassToast.show(ctx, '短时提示占用状态槽', theme: _makeTheme());
      await _pumpFrames(tester, 180);
      expect(
        TopDynamicStatusCoordinator.instance.activeKind,
        TopDynamicStatusKind.toast,
      );
      expect(find.byKey(const Key('home_co_view_invite_banner')), findsNothing);

      GlassToast.dismiss();
      await _pumpFrames(tester, 220);
      expect(
        TopDynamicStatusCoordinator.instance.activeKind,
        TopDynamicStatusKind.coViewInvite,
      );
      expect(
        find.byKey(const Key('home_co_view_invite_banner')),
        findsOneWidget,
      );

      // P2-9：从 HomeShellPage 进拾光 -> 里程碑 -> 管理纪念日 -> 点「查看完整里程碑时光轴」仅关抽屉不叠栈
      await tester.tap(find.byKey(const Key('dock_tab_moments')));
      await _pumpFrames(tester, 320);

      final milestoneEntry = find.byKey(const Key('moments_milestones_entry'));
      await tester.ensureVisible(milestoneEntry);
      await tester.tap(milestoneEntry);
      await _pumpFrames(tester, 360);
      expect(find.byType(LoveMilestonesPage), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('milestones_manage_anniversaries_btn')),
      );
      await _pumpFrames(tester, 320);
      final jumpBackBtn = find.byKey(
        const Key('anniversary_open_milestones_btn'),
      );
      if (jumpBackBtn.evaluate().isNotEmpty) {
        await tester.ensureVisible(jumpBackBtn);
        await tester.tap(jumpBackBtn);
        await _pumpFrames(tester, 260);
      }

      // 此时栈内只有 1 层 LoveMilestonesPage，点击返回一次直接回到 HomeShellPage
      expect(find.byType(LoveMilestonesPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('milestones_back_btn')));
      await _pumpFrames(tester, 360);
      expect(find.byType(LoveMilestonesPage), findsNothing);
      expect(find.byType(HomeShellPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
