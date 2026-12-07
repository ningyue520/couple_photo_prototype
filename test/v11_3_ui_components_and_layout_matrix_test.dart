import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/pages/home/home_floating_dock.dart';
import 'package:couple_photo_prototype/pages/home/home_moments_tab.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/love_milestones_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/app_window_spec.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_presence_bouncy_pill.dart';
import 'package:couple_photo_prototype/widgets/elastic_photo_accordion.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/perforated_stamp_card.dart';
import 'package:couple_photo_prototype/widgets/stacked_metadata_pills.dart';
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
const MethodChannel _overlayCameraChannel = MethodChannel(
  'couple_photo_prototype/camera',
);
const EventChannel _cameraEventChannel = EventChannel(
  'couple_photo_prototype/camera_events',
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
const MethodChannel _qrChannel = MethodChannel(
  'couple_photo_prototype/qr_scanner',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
);
const EventChannel _tiltLegacyChannel = EventChannel(
  'couple_photo_prototype/tilt',
);
const EventChannel _syncEventChannel = EventChannel(
  'couple_photo_prototype/couple_sync_events',
);
const EventChannel _qrEventChannel = EventChannel(
  'couple_photo_prototype/qr_scanner_events',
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

class _ViewportCase {
  const _ViewportCase({
    required this.label,
    required this.size,
    required this.padding,
    this.textScale = 1.0,
  });

  final String label;
  final Size size;
  final EdgeInsets padding;
  final double textScale;
}

/// V11.3 全量 10 档端态视口矩阵（覆盖窄屏大字、手机竖横、折叠方屏、平板竖横全尺寸）。
const List<_ViewportCase> _kAllTenViewports = <_ViewportCase>[
  _ViewportCase(
    label: '窄屏大字 320×568 @1.5x',
    size: Size(320, 568),
    padding: EdgeInsets.fromLTRB(0, 20, 0, 12),
    textScale: 1.5,
  ),
  _ViewportCase(
    label: '手机竖屏 390×844',
    size: Size(390, 844),
    padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
  ),
  _ViewportCase(
    label: '手机横屏 844×390',
    size: Size(844, 390),
    padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
  ),
  _ViewportCase(
    label: '宽手机横屏 915×412',
    size: Size(915, 412),
    padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
  ),
  _ViewportCase(
    label: '折叠方屏 840×840 @1.2x',
    size: Size(840, 840),
    padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
    textScale: 1.2,
  ),
  _ViewportCase(
    label: '平板竖屏 768×1024',
    size: Size(768, 1024),
    padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
  ),
  _ViewportCase(
    label: '矮横屏平板 1024×600',
    size: Size(1024, 600),
    padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
  ),
  _ViewportCase(
    label: '中矮横屏平板 1180×720',
    size: Size(1180, 720),
    padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
  ),
  _ViewportCase(
    label: '主流横屏平板 1280×800',
    size: Size(1280, 800),
    padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
  ),
  _ViewportCase(
    label: '大屏平板 1600×1000',
    size: Size(1600, 1000),
    padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
  ),
];

const List<String> _kEightLegacyPlusKeys = <String>[
  'plus_action_import_photos',
  'plus_action_new_album',
  'plus_action_time_frame_camera',
  'plus_action_editorial_collage',
  'plus_action_unseal_envelope',
  'plus_action_scan_today_captures',
  'plus_action_capture_photo',
  'plus_action_new_category',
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

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  const stepMs = 45;
  final steps = (totalMs / stepMs).ceil();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

class _V113Fixture {
  _V113Fixture({
    required this.tempDir,
    required this.libraryStore,
    required this.emptyLibraryStore,
    required this.twoPhotoDayLibraryStore,
    required this.fourPhotoDayLibraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    required this.vaultStore,
    required this.pairedMeStore,
    required this.pairedPartnerStore,
    required this.unpairedStore,
    required this.hub,
    required this.mainAlbumId,
    required this.focusDay,
  });

  final Directory tempDir;
  final AlbumLibraryStore libraryStore;
  final AlbumLibraryStore emptyLibraryStore;
  final AlbumLibraryStore twoPhotoDayLibraryStore;
  final AlbumLibraryStore fourPhotoDayLibraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final VaultStore vaultStore;
  final CoupleSpaceStore pairedMeStore;
  final CoupleSpaceStore pairedPartnerStore;
  final CoupleSpaceStore unpairedStore;
  final MockSyncRelayHub hub;
  final String mainAlbumId;
  final DateTime focusDay;
}

Future<_V113Fixture> _buildFixture() async {
  final dir = Directory.systemTemp.createTempSync('v11_3_ui_matrix_');
  final imgPaths = List<String>.generate(
    10,
    (i) => _writeTempPng(dir, 'v113_photo_$i.png'),
    growable: false,
  );

  final storageFiles = <String, String>{};
  final vaultStateJson = jsonEncode(<String, dynamic>{
    'version': 1,
    'items': <Map<String, dynamic>>[
      const VaultPhotoItem(
        id: 'vault_v113_1',
        vaultFileName: 'vault_v113_1.wyvm',
        originalAlbumId: 'alb_v113',
        originalAlbumTitle: '山海日笺',
        isHearted: true,
        extraHearts: 1,
        addedAt: 1765000000000,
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
  messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
    switch (call.method) {
      case 'checkPermission':
      case 'requestPermission':
        return <String, Object?>{'status': 'granted'};
      case 'listBuckets':
        return <Map<String, Object?>>[
          <String, Object?>{'id': 'b_all', 'name': '全部照片', 'count': 3},
        ];
      case 'queryMediaPage':
      case 'queryTodayMedia':
        return <String, Object?>{'hasMore': false, 'items': <Object?>[]};
      default:
        return null;
    }
  });
  messenger.setMockMethodCallHandler(_overlayCameraChannel, (_) async {
    return <String, Object?>{'ok': true, 'granted': true};
  });
  messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
  messenger.setMockMethodCallHandler(_qrChannel, (_) async {
    return <String, Object?>{'ok': false, 'permissionDenied': true};
  });
  messenger.setMockMethodCallHandler(
    _syncChannel,
    (_) async => throw MissingPluginException('pure-memory test sync'),
  );
  for (final ev in <EventChannel>[
    _tiltChannel,
    _tiltLegacyChannel,
    _syncEventChannel,
    _qrEventChannel,
    _cameraEventChannel,
  ]) {
    messenger.setMockStreamHandler(
      ev,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
  }
  messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
    switch (call.method) {
      case 'getVaultStatus':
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
      case 'unlockWithPin':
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
      case 'readVaultState':
        return vaultStateJson;
      case 'writeVaultState':
        return true;
      case 'readVaultImageBytes':
        return Uint8List.fromList(_kTinyPng);
      default:
        return null;
    }
  });

  final focusDay = DateTime(2026, 6, 15, 14, 0);

  final libraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final emptyLibraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final twoPhotoDayLibraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final fourPhotoDayLibraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
  final ritualsStore = RitualsStore();

  await libraryStore.load();
  await emptyLibraryStore.load();
  await twoPhotoDayLibraryStore.load();
  await fourPhotoDayLibraryStore.load();
  await interactionStore.load();
  await ritualsStore.load();

  // 主相册：同一天（2026.06.15）含 7 张照片，覆盖手风琴 > 5 张 + 里程碑多图邮票墙（10 个不同城市场景）
  final cities = const <({String loc, double lat, double lng})>[
    (loc: '云南 · 大理', lat: 25.6065, lng: 100.2676),
    (loc: '福建 · 厦门', lat: 24.4798, lng: 118.0894),
    (loc: '浙江 · 杭州', lat: 30.2741, lng: 120.1551),
    (loc: '四川 · 成都', lat: 30.5728, lng: 104.0668),
    (loc: '山东 · 青岛', lat: 36.0671, lng: 120.3826),
    (loc: '江苏 · 苏州', lat: 31.2989, lng: 120.5853),
    (loc: '陕西 · 西安', lat: 34.3416, lng: 108.9398),
  ];

  final sameDaySeven = List<PhotoItem>.generate(7, (i) {
    final c = cities[i % cities.length];
    final dt = DateTime(2026, 6, 15, 9 + i, 10);
    return PhotoItem(
      id: 'day7_p$i',
      assetPath: imgPaths[i],
      aspectHint: i.isEven ? 'landscape' : 'portrait',
      caption: '海风散步第 ${i + 1} 帧',
      dateLabel: '2026.06.15',
      timeLabel: '${(9 + i).toString().padLeft(2, '0')}:10',
      takenAtMs: dt.millisecondsSinceEpoch,
      location: c.loc,
      latitude: c.lat,
      longitude: c.lng,
    );
  });

  final createdMain = libraryStore.createAlbum(
    title: '山海日笺',
    subtitle: '六月环海行记',
    category: '旅行',
    initialPhotos: sameDaySeven,
  );

  // 额外多本相册用于触发里程碑（多年度 + 多城市，确保超过 8 个有图里程碑节点以测 <=8 截断）
  for (int k = 0; k < 4; k++) {
    final c = cities[(k + 2) % cities.length];
    final dt = DateTime(2024 + (k % 3), 2 + k * 2, 10, 17, 30);
    libraryStore.createAlbum(
      title: '纪念册 ${k + 1}',
      subtitle: '四季风物第 ${k + 1} 卷',
      category: '日常',
      initialPhotos: <PhotoItem>[
        PhotoItem(
          id: 'mile_p_$k',
          assetPath: imgPaths[(k + 5) % imgPaths.length],
          aspectHint: 'landscape',
          caption: '里程碑瞬间 ${k + 1}',
          dateLabel:
              '${dt.year}.${dt.month.toString().padLeft(2, '0')}.${dt.day.toString().padLeft(2, '0')}',
          timeLabel: '17:30',
          takenAtMs: dt.millisecondsSinceEpoch,
          location: c.loc,
          latitude: c.lat,
          longitude: c.lng,
        ),
      ],
    );
  }

  // 2 张同日库（用于测试 1~2 张降级保留 74dp 胶片条）
  twoPhotoDayLibraryStore.createAlbum(
    title: '轻日两帧',
    subtitle: '两张降级测试',
    category: '日常',
    initialPhotos: sameDaySeven.take(2).toList(growable: false),
  );

  // 4 张同日库（用于测试 3~5 张手风琴默认居中展开与恒定总宽）
  fourPhotoDayLibraryStore.createAlbum(
    title: '四帧手风琴',
    subtitle: '四张居中展开测试',
    category: '旅行',
    initialPhotos: sameDaySeven.take(4).toList(growable: false),
  );

  // 打卡百事志第一项 + 定时光胶囊，丰富清单视图与里程碑节点
  final vol1Items = LoveBucketCatalog.volume1;
  await ritualsStore.completeBucketItem(
    itemId: vol1Items.first.id,
    photoId: 'day7_p0',
    albumId: createdMain.albumId,
    photoPathSnapshot: imgPaths[0],
    note: '在洱海边看了第一场日出',
    completedDayKey: '2026-06-15',
    isLiveOnSite: true,
    locationLabel: '大理 · 洱海',
  );
  await ritualsStore.completeBucketItem(
    itemId: vol1Items[1].id,
    photoId: 'day7_p1',
    albumId: createdMain.albumId,
    photoPathSnapshot: imgPaths[1],
    note: '鼓浪屿午后散步',
    completedDayKey: '2026-06-16',
    isLiveOnSite: false,
    locationLabel: '厦门 · 鼓浪屿',
  );
  await ritualsStore.createTimeCapsule(
    title: '写给明年夏天的长信',
    body: '等到明年夏天再一起吹晚风。',
    senderLabel: '林深',
    unlockAt: DateTime(2027, 6, 15),
    sealStyle: WaxSealStyle.amberHearts,
    libraryStore: libraryStore,
  );

  final vaultStore = VaultStore(
    service: VaultService(channel: _vaultChannel),
  );
  await vaultStore.unlockWithPin('2580');

  // 真实双人空间（连上 MockSyncRelayHub，具备在线态 + 动态 + 伴侣打卡）
  var clock = 1765000000000;
  int nextNow() => clock += 1000;
  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final pairedMeStore = CoupleSpaceStore(
    initialMemberId: 'mem_v113_me',
    initialDeviceId: 'dev_v113_me_phone',
    initialDisplayName: '林深',
    initialDeviceName: '林深的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final pairedPartnerStore = CoupleSpaceStore(
    initialMemberId: 'mem_v113_ta',
    initialDeviceId: 'dev_v113_ta_tablet',
    initialDisplayName: '阿柠',
    initialDeviceName: '阿柠的横屏平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final unpairedStore = CoupleSpaceStore(
    initialMemberId: 'mem_v113_solo',
    initialDeviceId: 'dev_v113_solo_phone',
    initialDisplayName: '林深',
    initialDeviceName: '我的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );

  final invite = await pairedMeStore.createWaxPairingInvite(spaceName: '山海同框');
  await pairedPartnerStore.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
  pairedMeStore.completePairingWithReceipt(
    pairedPartnerStore.buildPartnerPairingReceipt()!,
  );
  await pairedMeStore.connectTransport(
    hub.attachDevice(deviceId: pairedMeStore.myDeviceId),
  );
  await pairedPartnerStore.connectTransport(
    hub.attachDevice(deviceId: pairedPartnerStore.myDeviceId),
  );

  // 伴侣完成第 1、2 项打卡并产生真实同步动态
  await pairedPartnerStore.upsertBucketPerspective(
    bucketItemId: vol1Items.first.id,
    note: '日出真的太美啦',
    completed: true,
    linkedPhotoId: 'day7_p0',
  );
  await pairedPartnerStore.upsertBucketPerspective(
    bucketItemId: vol1Items[2].id,
    note: '想和你一起去听一次海边音乐会',
    completed: true,
  );

  return _V113Fixture(
    tempDir: dir,
    libraryStore: libraryStore,
    emptyLibraryStore: emptyLibraryStore,
    twoPhotoDayLibraryStore: twoPhotoDayLibraryStore,
    fourPhotoDayLibraryStore: fourPhotoDayLibraryStore,
    interactionStore: interactionStore,
    ritualsStore: ritualsStore,
    vaultStore: vaultStore,
    pairedMeStore: pairedMeStore,
    pairedPartnerStore: pairedPartnerStore,
    unpairedStore: unpairedStore,
    hub: hub,
    mainAlbumId: createdMain.albumId,
    focusDay: focusDay,
  );
}

void _disposeFixture(_V113Fixture f) {
  f.libraryStore.dispose();
  f.emptyLibraryStore.dispose();
  f.twoPhotoDayLibraryStore.dispose();
  f.fourPhotoDayLibraryStore.dispose();
  f.interactionStore.dispose();
  f.ritualsStore.dispose();
  f.vaultStore.dispose();
  f.pairedMeStore.dispose();
  f.pairedPartnerStore.dispose();
  f.unpairedStore.dispose();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final ch in <MethodChannel>[
    _storageChannel,
    _mediaChannel,
    _localGalleryChannel,
    _overlayCameraChannel,
    _hapticsChannel,
    _soundChannel,
    _ritualsChannel,
    _systemUxChannel,
    _vaultChannel,
    _wakelockChannel,
    _syncChannel,
    _qrChannel,
  ]) {
    messenger.setMockMethodCallHandler(ch, null);
  }
  for (final ev in <EventChannel>[
    _tiltChannel,
    _tiltLegacyChannel,
    _syncEventChannel,
    _qrEventChannel,
    _cameraEventChannel,
  ]) {
    messenger.setMockStreamHandler(ev, null);
  }
  if (f.tempDir.existsSync()) {
    try {
      f.tempDir.deleteSync(recursive: true);
    } catch (_) {}
  }
}

Future<List<FlutterErrorDetails>> _pumpViewport(
  WidgetTester tester, {
  required _ViewportCase vp,
  required Widget child,
  VaultStore? vaultStore,
  GalleryThemeId themeId = GalleryThemeId.warmPaper,
  bool disableAnimations = false,
  int settleMs = 300,
}) async {
  final pack = GalleryThemePack.of(themeId);
  final errors = <FlutterErrorDetails>[];
  final prevHandler = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    tester.view.physicalSize = vp.size;
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      MaterialApp(
        key: ValueKey<String>(
          '${vp.label}_${vp.textScale}_${themeId.storageValue}_${child.runtimeType}_${identityHashCode(child)}',
        ),
        debugShowCheckedModeBanner: false,
        theme: AppTheme.buildTheme(isLight: !pack.isDark, pack: pack),
        builder: (context, w) {
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(
              padding: vp.padding,
              viewPadding: vp.padding,
              textScaler: TextScaler.linear(vp.textScale),
              disableAnimations: disableAnimations,
            ),
            child: w!,
          );
        },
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

Future<List<FlutterErrorDetails>> _runCapturingErrors(
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final prev = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  return errors;
}

void _assertNoErrors(
  List<FlutterErrorDetails> errors,
  String contextLabel,
) {
  expect(
    errors,
    isEmpty,
    reason:
        '$contextLabel 发生未预期错误/溢出:\n${errors.map((e) => e.exceptionAsString()).join('\n---\n')}',
  );
}

void _assertInsideViewport(
  WidgetTester tester,
  Finder finder,
  Size viewportSize,
  String label,
) {
  expect(finder, findsOneWidget, reason: '$label 必须可见');
  final rect = tester.getRect(finder);
  expect(
    rect.left,
    greaterThanOrEqualTo(-1.0),
    reason: '$label 左越界 (left=${rect.left})',
  );
  expect(
    rect.right,
    lessThanOrEqualTo(viewportSize.width + 1.5),
    reason: '$label 右越界 (right=${rect.right} > ${viewportSize.width})',
  );
  expect(
    rect.top,
    greaterThanOrEqualTo(-1.0),
    reason: '$label 顶越界 (top=${rect.top})',
  );
  expect(
    rect.bottom,
    lessThanOrEqualTo(viewportSize.height + 1.5),
    reason: '$label 底越界 (bottom=${rect.bottom} > ${viewportSize.height})',
  );
}

void _assertSplitTopAligned(
  WidgetTester tester,
  _ViewportCase vp,
  String pageName,
) {
  final left = find.byKey(const Key('split_left_pane_top'));
  final right = find.byKey(const Key('split_right_pane_top'));
  expect(left, findsOneWidget, reason: '$pageName @ ${vp.label} 缺左栏顶锚点');
  expect(right, findsOneWidget, reason: '$pageName @ ${vp.label} 缺右栏顶锚点');
  final diff = (tester.getRect(left).top - tester.getRect(right).top).abs();
  expect(
    diff,
    lessThanOrEqualTo(2.0),
    reason:
        '$pageName @ ${vp.label} 双栏顶线对齐偏差 $diff > 2.0dp '
        '(left=${tester.getRect(left).top}, right=${tester.getRect(right).top})',
  );
}

Future<void> _cleanupTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlassToast.dismiss();
    LoveBucketListPage.resetViewModePreferenceForTest();
  });

  tearDown(() {
    GlassToast.dismiss();
    LoveBucketListPage.resetViewModePreferenceForTest();
  });

  group('模块 3 · 手机端独有 Dock 原地展开快捷菜单（1A 排布 / 8 旧 Key / 排他锁 / 返回键与暗幕关闭 / 平板严禁挂载）', () {
    testWidgets('手机竖屏/窄屏大字/手机横屏原地展开：8 个旧入口 Key 全通、单双人排他锁正确、支持暗幕/再点×/返回键关闭', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      // 1) 单人态手机竖屏 390×844
      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );
      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.unpairedStore,
        ),
      );
      _assertNoErrors(errors, '单人态手机竖屏初始渲染');
      expect(find.byKey(const Key('home_plus_creation_sheet')), findsNothing);
      expect(find.byKey(const Key('home_plus_menu_scrim')), findsNothing);

      // 点 Dock + 原地展开
      errors = await _runCapturingErrors(() async {
        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 400);
      });
      _assertNoErrors(errors, '手机竖屏展开 Dock 快捷菜单');

      final sheetFinder = find.byKey(const Key('home_plus_creation_sheet'));
      final scrimFinder = find.byKey(const Key('home_plus_menu_scrim'));
      final dockPlusFinder = find.byKey(const Key('dock_plus_btn'));
      expect(sheetFinder, findsOneWidget);
      expect(scrimFinder, findsOneWidget);

      // 8 个既有 plus_action_* Key 全在且都在视口内、不与 Dock 重叠
      final dockRect = tester.getRect(dockPlusFinder);
      final sheetRect = tester.getRect(sheetFinder);
      expect(
        sheetRect.bottom,
        lessThanOrEqualTo(dockRect.top + 1.0),
        reason: '浮盘必须浮于 Dock 上方，不得遮挡 Dock',
      );
      for (final keyName in _kEightLegacyPlusKeys) {
        _assertInsideViewport(
          tester,
          find.byKey(Key(keyName)),
          phonePortrait.size,
          '单人手机竖屏 $keyName',
        );
      }
      // 单人态显示扫码配对，绝不显示双人已配对入口
      expect(
        find.byKey(const Key('plus_action_couple_quick_pair')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plus_action_couple_match_triage')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('plus_action_couple_activity_feed')),
        findsNothing,
      );

      // 1a) 点暗幕关闭
      await tester.tapAt(const Offset(24, 96));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('home_plus_creation_sheet')), findsNothing);

      // 1b) 再次展开 -> 再点 dock_plus_btn（× 态）关闭
      await tester.tap(dockPlusFinder);
      await _pumpFrames(tester, 380);
      expect(sheetFinder, findsOneWidget);
      await tester.tap(dockPlusFinder);
      await _pumpFrames(tester, 350);
      expect(sheetFinder, findsNothing);

      // 1c) 再次展开 -> 系统返回键拦截收起，页面留在 HomeShellPage
      await tester.tap(dockPlusFinder);
      await _pumpFrames(tester, 380);
      expect(sheetFinder, findsOneWidget);
      await tester.binding.handlePopRoute();
      await _pumpFrames(tester, 350);
      expect(sheetFinder, findsNothing);
      expect(find.byType(HomeShellPage), findsOneWidget);

      // 1d) 验证入口真实可通（点击「新建分类」弹出分类名对话框并收起浮盘）
      await tester.tap(dockPlusFinder);
      await _pumpFrames(tester, 380);
      await tester.tap(find.byKey(const Key('plus_action_new_category')));
      await _pumpFrames(tester, 350);
      expect(sheetFinder, findsNothing);
      expect(find.text('新建相册分类'), findsOneWidget);

      // 2) 双人已配对态 + 手机横屏 844×390（1×6 单行模式 + 总高 <= 186dp + V11.2 排他锁）
      const phoneLandscape = _ViewportCase(
        label: '手机横屏 844×390',
        size: Size(844, 390),
        padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
      );
      errors = await _pumpViewport(
        tester,
        vp: phoneLandscape,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, '双人态手机横屏初始渲染');

      errors = await _runCapturingErrors(() async {
        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 400);
      });
      _assertNoErrors(errors, '双人态手机横屏展开 Dock 浮盘');

      final landSheetRect = tester.getRect(sheetFinder);
      expect(
        landSheetRect.height,
        lessThanOrEqualTo(186.5),
        reason: '手机横屏浮盘总高应 <= 186dp (实测 ${landSheetRect.height})',
      );
      _assertInsideViewport(
        tester,
        sheetFinder,
        phoneLandscape.size,
        '手机横屏浮盘整体',
      );
      for (final keyName in _kEightLegacyPlusKeys) {
        _assertInsideViewport(
          tester,
          find.byKey(Key(keyName)),
          phoneLandscape.size,
          '双人手机横屏 $keyName',
        );
      }
      // V11.2 排他锁：已配对严禁出现扫码配对，必须出现默契挑图与双人信箱
      expect(
        find.byKey(const Key('plus_action_couple_quick_pair')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('plus_action_couple_match_triage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('plus_action_couple_activity_feed')),
        findsOneWidget,
      );

      // 3) 窄屏大字 320×568 @1.5x 零溢出校验
      const narrowBig = _ViewportCase(
        label: '窄屏大字 320×568 @1.5x',
        size: Size(320, 568),
        padding: EdgeInsets.fromLTRB(0, 20, 0, 12),
        textScale: 1.5,
      );
      errors = await _pumpViewport(
        tester,
        vp: narrowBig,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, '窄屏大字初始渲染');
      errors = await _runCapturingErrors(() async {
        await tester.tap(find.byKey(const Key('dock_plus_btn')));
        await _pumpFrames(tester, 400);
      });
      _assertNoErrors(errors, '窄屏大字展开 Dock 浮盘');
      _assertInsideViewport(tester, sheetFinder, narrowBig.size, '窄屏大字浮盘');

      await _cleanupTree(tester);
    });

    testWidgets('严格设备隔离：平板竖屏/折叠方屏/平板横屏绝不挂载手机 Dock 浮盘，保持原有 ModalSheet', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final tabletCases = const <_ViewportCase>[
        _ViewportCase(
          label: '平板竖屏 768×1024',
          size: Size(768, 1024),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
        _ViewportCase(
          label: '折叠方屏 840×840 @1.2x',
          size: Size(840, 840),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
          textScale: 1.2,
        ),
        _ViewportCase(
          label: '平板横屏 1280×800',
          size: Size(1280, 800),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
      ];

      for (final vp in tabletCases) {
        final errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.pairedMeStore,
          ),
        );
        _assertNoErrors(errors, '平板设备初始渲染 @ ${vp.label}');

        // 严禁挂载手机独有 HomePlusCreationPopover
        expect(
          find.byType(HomePlusCreationPopover),
          findsNothing,
          reason: '${vp.label} 属平板设备，绝不可挂载手机 Dock 原地展开组件',
        );

        // 点击对应 + 入口应打开原 ModalSheet 而非手机浮盘暗幕
        final plusFinder = find.byKey(const Key('dock_plus_btn'));
        expect(plusFinder, findsOneWidget);
        await tester.tap(plusFinder);
        await _pumpFrames(tester, 350);

        expect(
          find.byKey(const Key('home_plus_menu_scrim')),
          findsNothing,
          reason: '${vp.label} 点 + 不应出现手机浮盘暗幕',
        );
        expect(
          find.byKey(const Key('home_plus_creation_sheet')),
          findsOneWidget,
          reason: '${vp.label} 原有 ModalSheet 须保留 Key(home_plus_creation_sheet)',
        );
        expect(
          find.byType(ListTile),
          findsWidgets,
          reason: '${vp.label} 应走原 ModalSheet ListTile 弹层',
        );
      }

      await _cleanupTree(tester);
    });
  });

  group('模块 4 · 双人灵动弹性在线与动态胶囊（单人 0px 隐藏 / 双人 4 端态展开 / 无重影同屏邀请 / 左轨齐平）', () {
    testWidgets('单人未配对态 4 端严格 0px 隐藏，双人已配对态 4 端展开并完整消除同屏邀请重影横幅', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final fourForms = const <_ViewportCase>[
        _ViewportCase(
          label: '手机竖屏 390×844',
          size: Size(390, 844),
          padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
        ),
        _ViewportCase(
          label: '手机横屏 844×390',
          size: Size(844, 390),
          padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
        ),
        _ViewportCase(
          label: '平板竖屏 768×1024',
          size: Size(768, 1024),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
        _ViewportCase(
          label: '平板横屏 1280×800',
          size: Size(1280, 800),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
      ];

      // 1) 单人未配对态：4 端均严格 0px 隐藏
      for (final vp in fourForms) {
        final errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.unpairedStore,
          ),
        );
        _assertNoErrors(errors, '单人态胶囊隐藏 @ ${vp.label}');
        expect(
          find.byKey(const Key('couple_presence_bouncy_pill')),
          findsNothing,
          reason: '单人态在 ${vp.label} 绝不可渲染双人胶囊',
        );
      }

      // 2) 由伴侣发起真实同屏邀请（验证无双层重影横幅，且标题解析到真实相册名《山海日笺》）
      await f.pairedPartnerStore.broadcastCoViewState(
        sessionId: 'cv_v113_invite',
        activeAlbumId: f.mainAlbumId,
        activePhotoId: 'day7_p0',
      );
      await tester.pump(const Duration(milliseconds: 80));

      for (final vp in fourForms) {
        final spec = AppWindowSpec.fromSize(vp.size);
        var errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.pairedMeStore,
          ),
        );
        _assertNoErrors(errors, '双人态胶囊收起 @ ${vp.label}');

        final pillFinder = find.byKey(const Key('couple_presence_bouncy_pill'));
        _assertInsideViewport(tester, pillFinder, vp.size, '双人胶囊 @ ${vp.label}');

        // 严格无双层重影横幅：全局恰好 1 个 home_co_view_invite_banner + 1 个加入同屏钮
        expect(
          find.byKey(const Key('home_co_view_invite_banner')),
          findsOneWidget,
          reason: '${vp.label} 必须由双人胶囊唯一呈现同屏邀请，严禁双层重影',
        );
        expect(
          find.byKey(const Key('home_co_view_invite_join_btn')),
          findsOneWidget,
          reason: '${vp.label} 同屏邀请加入按钮必须唯一存在',
        );

        // 平板横屏额外校验：胶囊嵌入顶栏槽位高度 <= 34dp，且不破坏顶栏和左轨顶齐平
        if (spec.useLeftNavRail) {
          final pillRect = tester.getRect(pillFinder);
          expect(
            pillRect.height,
            lessThanOrEqualTo(34.5),
            reason: '平板横屏顶栏胶囊收起高必须 <= 34dp (实测 ${pillRect.height})',
          );
          final railFinder = find.byKey(const Key('desk_floating_nav_rail'));
          if (railFinder.evaluate().isNotEmpty) {
            expect(
              tester.getRect(pillFinder).left,
              greaterThanOrEqualTo(tester.getRect(railFinder).right - 1.0),
              reason: '平板横屏胶囊不得与左侧悬浮轨重叠',
            );
          }
        }

        // 点击展开
        errors = await _runCapturingErrors(() async {
          await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
          await _pumpFrames(tester, 420);
        });
        _assertNoErrors(errors, '双人态胶囊展开 @ ${vp.label}');

        final expandedFinder = find.byKey(
          const Key('couple_presence_expanded_card'),
        );
        _assertInsideViewport(
          tester,
          expandedFinder,
          vp.size,
          '双人展开态卡片 @ ${vp.label}',
        );
        expect(find.textContaining('阿柠的横屏平板'), findsWidgets);
        expect(find.textContaining('山海日笺'), findsWidgets);
        expect(find.byKey(const Key('presence_pill_coview_btn')), findsOneWidget);
        expect(find.byKey(const Key('presence_pill_feed_btn')), findsOneWidget);
        expect(find.byKey(const Key('presence_pill_space_btn')), findsOneWidget);

        if (spec.useLeftNavRail || spec.isPhoneLandscape) {
          // OverlayPortal 模式验证：点击透明屏障收拢
          final barrier = find.byKey(const Key('presence_pill_overlay_barrier'));
          expect(barrier, findsOneWidget);
          await tester.tapAt(const Offset(16, 16));
          await _pumpFrames(tester, 360);
          expect(expandedFinder, findsNothing);
        } else {
          // 原地展开模式：再点头部收拢
          await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
          await _pumpFrames(tester, 360);
        }
      }

      await _cleanupTree(tester);
    });
  });

  group('模块 1 · 拾光弹性手风琴横栏（>=3 展开 / 1~2 降级 / >5 查看全部 / 恒定总宽 / 横滑不卡纵滚）', () {
    testWidgets('1~2 张降级 74dp 胶片条；4 张居中展开、总宽恒定、再点焦点进看图、横滑与外层纵滚互不冲突；7 张显示 +2 全部', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      // 1) 2 张日照 -> 严格降级为原 74dp 胶片条（allPhotoEntries 按 takenAtMs 倒序，day7_p1 在前）
      var openedCount = 0;
      var openedIndex = -1;
      String? openedPhotoId;
      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        child: Scaffold(
          body: HomeMomentsTab(
            theme: theme,
            libraryStore: f.twoPhotoDayLibraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            safeBottom: 34,
            nowOverride: f.focusDay,
            onOpenPhotoEntries: (entries, index) {
              openedCount = entries.length;
              openedIndex = index;
              openedPhotoId = entries[index].photo.id;
            },
            onPlayDayEntries: (_, _) {},
            onOpenTheaterHub: (_) {},
            onOpenWidgetStudio: () {},
            onOpenAnniversaries: () {},
            onScrollDelta: (_, _) {},
          ),
        ),
      );
      _assertNoErrors(errors, '拾光 2 张日照降级');
      expect(
        find.byKey(const Key('moments_elastic_photo_accordion')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p0')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p1')),
      );
      await _pumpFrames(tester, 160);
      expect(openedCount, 2);
      expect(openedPhotoId, 'day7_p1');
      expect(openedIndex, 0);

      // 2) 4 张日照 -> 弹性手风琴，按 takenAtMs 倒序为 [day7_p3, day7_p2, day7_p1, day7_p0]，
      //    默认展开居中项 (4-1)~/2 == 1（即 day7_p2）
      openedCount = 0;
      openedIndex = -1;
      openedPhotoId = null;
      errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        child: Scaffold(
          body: HomeMomentsTab(
            theme: theme,
            libraryStore: f.fourPhotoDayLibraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            safeBottom: 34,
            nowOverride: f.focusDay,
            onOpenPhotoEntries: (entries, index) {
              openedCount = entries.length;
              openedIndex = index;
              openedPhotoId = entries[index].photo.id;
            },
            onPlayDayEntries: (_, _) {},
            onOpenTheaterHub: (_) {},
            onOpenWidgetStudio: () {},
            onOpenAnniversaries: () {},
            onScrollDelta: (_, _) {},
          ),
        ),
      );
      _assertNoErrors(errors, '拾光 4 张日照弹性手风琴');
      final accordionFinder = find.byKey(
        const Key('moments_elastic_photo_accordion'),
      );
      expect(accordionFinder, findsOneWidget);
      expect(find.byKey(const Key('moments_day_strip_more_btn')), findsNothing);

      final slot0 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p3'),
      );
      final slot1 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p2'),
      );
      final slot2 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p1'),
      );
      final slot3 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p0'),
      );

      double sumWidths() =>
          tester.getSize(slot0).width +
          tester.getSize(slot1).width +
          tester.getSize(slot2).width +
          tester.getSize(slot3).width;

      final initialTotalW = sumWidths();
      // 默认居中项 index 1（day7_p2）最宽
      expect(
        tester.getSize(slot1).width,
        greaterThan(tester.getSize(slot3).width * 2.0),
      );

      // 点击非焦点 slot3（index 3，day7_p0）：只切换展开，不进看图；总宽恒定
      await tester.tap(slot3);
      await _pumpFrames(tester, 520);
      expect(openedCount, 0, reason: '首次点击非焦点窄条应展开手风琴而非直接跳看图');
      expect(
        tester.getSize(slot3).width,
        greaterThan(tester.getSize(slot1).width * 2.0),
      );
      expect(
        (sumWidths() - initialTotalW).abs(),
        lessThanOrEqualTo(1.5),
        reason: '弹性手风琴整排总宽必须恒定零抖动',
      );

      // 再点已展开的 slot3：触发进入看图页
      await tester.tap(slot3);
      await _pumpFrames(tester, 180);
      expect(openedCount, 4);
      expect(openedIndex, 3);
      expect(openedPhotoId, 'day7_p0');

      // 手势不冲突 1：相对方向横扫平滑切邻项（当前焦点在 slot3，向右滑 1 步切上一张 slot2，再向左滑 1 步切回 slot3，无反向跳焦）
      final accRect = tester.getRect(accordionFinder);
      await tester.dragFrom(
        Offset(accRect.center.dx - 30, accRect.center.dy),
        const Offset(68, 0),
      );
      await _pumpFrames(tester, 520);
      expect(
        tester.getSize(slot2).width,
        greaterThan(tester.getSize(slot3).width * 1.5),
        reason: '焦点在最右项 slot3 时向右滑（dx > 0）应平滑切至上一张 slot2',
      );
      await tester.dragFrom(
        Offset(accRect.center.dx + 30, accRect.center.dy),
        const Offset(-68, 0),
      );
      await _pumpFrames(tester, 520);
      expect(
        tester.getSize(slot3).width,
        greaterThan(tester.getSize(slot2).width * 1.5),
        reason: '焦点在 slot2 时向左滑（dx < 0）应平滑切回下一张 slot3',
      );

      // 手势不冲突 2：在手风琴区域执行纵向拖动，外层 CustomScrollView 必须顺畅滚动
      final scrollableFinder = find.byType(CustomScrollView).first;
      final scrollPosBefore = tester
          .widget<CustomScrollView>(scrollableFinder)
          .controller;
      final offsetBefore = scrollPosBefore?.offset ?? 0.0;
      await tester.drag(accordionFinder, const Offset(0, -180));
      await _pumpFrames(tester, 300);
      final offsetAfter = scrollPosBefore?.offset ?? 0.0;
      expect(
        offsetAfter,
        greaterThan(offsetBefore + 40.0),
        reason: '在弹性手风琴上纵向拖拽必须交给外层滚动，不得截断纵滚',
      );

      // 3) 7 张日照（> 5）：仅呈现前 5 张 slot（倒序 day7_p6..day7_p2）+ 「+2 · 全部」按钮直达全部 7 张
      openedCount = 0;
      openedIndex = -1;
      openedPhotoId = null;
      errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        child: Scaffold(
          body: HomeMomentsTab(
            theme: theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            safeBottom: 34,
            nowOverride: f.focusDay,
            onOpenPhotoEntries: (entries, index) {
              openedCount = entries.length;
              openedIndex = index;
              openedPhotoId = entries[index].photo.id;
            },
            onPlayDayEntries: (_, _) {},
            onOpenTheaterHub: (_) {},
            onOpenWidgetStudio: () {},
            onOpenAnniversaries: () {},
            onScrollDelta: (_, _) {},
          ),
        ),
      );
      _assertNoErrors(errors, '拾光 7 张日照查看全部');
      expect(accordionFinder, findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p6')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p2')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p1')),
        findsNothing,
      );
      final moreBtn = find.byKey(const Key('moments_day_strip_more_btn'));
      expect(moreBtn, findsOneWidget);
      expect(find.text('+2 · 全部'), findsOneWidget);
      await tester.tap(moreBtn);
      await _pumpFrames(tester, 180);
      expect(openedCount, 7);
      expect(
        openedIndex,
        5,
        reason: '+2 · 全部 必须直达未展示的首张照片（index = 5，第 6 张）',
      );
      expect(openedPhotoId, 'day7_p1');

      await _cleanupTree(tester);
    });
  });

  group('模块 2 · 里程碑齿孔邮票纪念卡片墙（0 张隐藏 / <=8 张截断 / 平板横屏双栏顶线对齐 <= 2dp）', () {
    testWidgets('0 张有图节点占 0px；有图节点最多渲染 8 张；平板横屏 split_left/right_pane_top 齐平 <= 2dp', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );

      // 1) 空相册库（0 张有图节点）-> 齿孔邮票条严格不渲染
      final emptyRituals = RitualsStore();
      await emptyRituals.load();
      addTearDown(emptyRituals.dispose);
      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        child: LoveMilestonesPage(
          libraryStore: f.emptyLibraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: emptyRituals,
        ),
      );
      _assertNoErrors(errors, '里程碑 0 图隐藏');
      expect(
        find.byKey(const Key('milestones_perforated_stamp_strip')),
        findsNothing,
      );

      // 2) 多图里程碑：手机竖屏与 4 档平板横屏验证渲染、<= 8 截断与双栏顶线齐平
      final milestoneViewports = const <_ViewportCase>[
        phonePortrait,
        _ViewportCase(
          label: '矮横屏平板 1024×600',
          size: Size(1024, 600),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
        _ViewportCase(
          label: '主流横屏平板 1280×800',
          size: Size(1280, 800),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
        _ViewportCase(
          label: '大屏平板 1600×1000',
          size: Size(1600, 1000),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
      ];

      for (final vp in milestoneViewports) {
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: LoveMilestonesPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
          ),
        );
        _assertNoErrors(errors, '里程碑齿孔邮票 @ ${vp.label}');

        final stripFinder = find.byKey(
          const Key('milestones_perforated_stamp_strip'),
        );
        expect(stripFinder, findsOneWidget);
        final renderedCards = find.byType(PerforatedStampCard).evaluate().length;
        expect(renderedCards, greaterThanOrEqualTo(1));
        expect(renderedCards, lessThanOrEqualTo(8));

        if (AppWindowSpec.fromSize(vp.size).useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'LoveMilestonesPage');
          // 邮票条顶线须贴近右栏顶线
          final rightTop = tester
              .getRect(find.byKey(const Key('split_right_pane_top')))
              .top;
          final stripTop = tester.getRect(stripFinder).top;
          expect(
            (stripTop - rightTop).abs(),
            lessThanOrEqualTo(2.0),
            reason: '平板横屏邮票墙顶部必须与右栏顶线齐平 ($stripTop vs $rightTop)',
          );
        }
      }

      await _cleanupTree(tester);
    });
  });

  group('模块 6 · 百事志 2B 双视图 + StackedMetadataPills（默认照片墙 / 切换记忆 / 点标签不误触详情 / 单双人隔离）', () {
    testWidgets('默认照片墙、切清单立现叠放胶囊并记忆会话偏好、点胶囊仅展开不弹窗且同屏手风琴单行、单双人标签严守隔离', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final vol1Items = LoveBucketCatalog.volume1;

      // 1) 单人态默认进入：2B 必须默认保留照片墙
      LoveBucketListPage.resetViewModePreferenceForTest();
      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        vaultStore: f.vaultStore,
        child: LoveBucketListPage(
          theme: theme,
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: null,
        ),
      );
      _assertNoErrors(errors, '百事志默认照片墙');
      expect(find.byKey(const Key('bucket_view_mode_toggle_btn')), findsOneWidget);
      expect(find.byType(StackedMetadataPills), findsNothing);

      // 点击切换至清单视图 -> 立现 StackedMetadataPills
      errors = await _runCapturingErrors(() async {
        await tester.tap(find.byKey(const Key('bucket_view_mode_toggle_btn')));
        await _pumpFrames(tester, 360);
      });
      _assertNoErrors(errors, '百事志切至清单视图');
      expect(find.byType(StackedMetadataPills), findsWidgets);

      // 单人态标签隔离断言：严禁虚构「双人」「双方已打卡」「Ta已打卡」或伴侣名
      expect(find.text('双方已打卡'), findsNothing);
      expect(find.text('双人'), findsNothing);
      expect(find.text('阿柠'), findsNothing);
      expect(find.text('现场'), findsWidgets);

      // 手势不冲突：轻点第 1 行叠放胶囊 -> 展开宽度增大，且绝不误触行详情弹窗
      final pill0Finder = find.byKey(
        ValueKey<String>('bucket_row_metadata_pills_${vol1Items[0].id}'),
      );
      final pill1Finder = find.byKey(
        ValueKey<String>('bucket_row_metadata_pills_${vol1Items[1].id}'),
      );
      expect(pill0Finder, findsOneWidget);
      expect(pill1Finder, findsOneWidget);

      expect(tester.widget<StackedMetadataPills>(pill0Finder).expanded, isFalse);
      final widthCollapsed = tester.getSize(pill0Finder).width;

      await tester.tap(pill0Finder);
      await _pumpFrames(tester, 450);

      expect(tester.widget<StackedMetadataPills>(pill0Finder).expanded, isTrue);
      expect(
        tester.getSize(pill0Finder).width,
        greaterThan(widthCollapsed + 6.0),
        reason: '轻点叠放胶囊应向左弹性舒展增大宽度',
      );
      // 绝未弹出详情/打卡底部弹层
      expect(find.text('写下这一刻的回忆'), findsNothing);
      expect(find.text('编辑打卡记录'), findsNothing);
      expect(find.text('移除打卡'), findsNothing);

      // 手风琴同屏仅展开 1 行：点第 2 行胶囊时第 1 行自动收拢
      await tester.tap(pill1Finder);
      await _pumpFrames(tester, 450);
      expect(tester.widget<StackedMetadataPills>(pill1Finder).expanded, isTrue);
      expect(tester.widget<StackedMetadataPills>(pill0Finder).expanded, isFalse);

      // 会话偏好记忆验证：重建页面后默认保持在清单视图，且接入双人空间后呈现真实双人标签
      errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        vaultStore: f.vaultStore,
        child: LoveBucketListPage(
          theme: theme,
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, '百事志会话偏好记忆与双人态清单');
      expect(
        find.byType(StackedMetadataPills),
        findsWidgets,
        reason: '同会话再次进入百事志应记住用户切换后的清单视图',
      );
      expect(
        find.text('双方已打卡'),
        findsWidgets,
        reason: '双人已配对且双方完成第 1 项时应显示「双方已打卡」',
      );

      // 平板横屏清单视图 2 列 + 左右顶线对齐 <= 2dp
      const tabletLandscape = _ViewportCase(
        label: '主流横屏平板 1280×800',
        size: Size(1280, 800),
        padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
      );
      errors = await _pumpViewport(
        tester,
        vp: tabletLandscape,
        vaultStore: f.vaultStore,
        child: LoveBucketListPage(
          theme: theme,
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, '百事志平板横屏清单视图');
      _assertSplitTopAligned(tester, tabletLandscape, 'LoveBucketListPage(清单)');
      expect(find.byType(StackedMetadataPills), findsWidgets);

      await _cleanupTree(tester);
    });
  });

  group('全量排版矩阵 · 6 套 GalleryThemePack × 全部 10 档端态尺寸零溢出、零异常、零遮挡', () {
    testWidgets('10 档全尺寸矩阵：首页（双人胶囊 + 手机 Dock 展开）/ 拾光手风琴 / 里程碑邮票 / 百事志清单全绿', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final allThemes = GalleryThemeId.values;

      for (int i = 0; i < _kAllTenViewports.length; i++) {
        final vp = _kAllTenViewports[i];
        final themeId = allThemes[i % allThemes.length];
        f.libraryStore.setGalleryTheme(themeId);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );
        final spec = AppWindowSpec.fromSize(vp.size);

        // A. HomeShellPage（含双人胶囊收起/展开 + 手机端 Dock 原地展开）
        var errors = await _pumpViewport(
          tester,
          vp: vp,
          themeId: themeId,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.pairedMeStore,
          ),
        );
        _assertNoErrors(errors, 'HomeShellPage @ ${vp.label} / ${themeId.label}');

        // 展开双人胶囊并收起
        final togglePill = find.byKey(const Key('presence_pill_toggle_btn'));
        expect(togglePill, findsOneWidget);
        errors = await _runCapturingErrors(() async {
          await tester.tap(togglePill);
          await _pumpFrames(tester, 360);
        });
        _assertNoErrors(errors, '双人胶囊展开 @ ${vp.label} / ${themeId.label}');
        _assertInsideViewport(
          tester,
          find.byKey(const Key('couple_presence_expanded_card')),
          vp.size,
          '双人展开卡 @ ${vp.label}',
        );
        if (spec.useLeftNavRail || spec.isPhoneLandscape) {
          await tester.tapAt(const Offset(12, 12));
        } else {
          await tester.tap(togglePill);
        }
        await _pumpFrames(tester, 300);

        // 纯手机端：展开底部 Dock 原地菜单并断言零溢出/不遮挡
        if (!spec.isTabletDevice) {
          errors = await _runCapturingErrors(() async {
            await tester.tap(find.byKey(const Key('dock_plus_btn')));
            await _pumpFrames(tester, 360);
          });
          _assertNoErrors(errors, '手机 Dock 展开 @ ${vp.label} / ${themeId.label}');
          _assertInsideViewport(
            tester,
            find.byKey(const Key('home_plus_creation_sheet')),
            vp.size,
            '手机 Dock 浮盘 @ ${vp.label}',
          );
          await tester.tap(find.byKey(const Key('dock_plus_btn')));
          await _pumpFrames(tester, 280);
        } else {
          expect(find.byType(HomePlusCreationPopover), findsNothing);
        }

        // B. HomeMomentsTab（弹性手风琴 7 张态）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          themeId: themeId,
          child: Scaffold(
            body: HomeMomentsTab(
              theme: theme,
              libraryStore: f.libraryStore,
              interactionStore: f.interactionStore,
              ritualsStore: f.ritualsStore,
              safeBottom: vp.padding.bottom,
              nowOverride: f.focusDay,
              onOpenPhotoEntries: (_, _) {},
              onPlayDayEntries: (_, _) {},
              onOpenTheaterHub: (_) {},
              onOpenWidgetStudio: () {},
              onOpenAnniversaries: () {},
              onScrollDelta: (_, _) {},
            ),
          ),
        );
        _assertNoErrors(errors, 'HomeMomentsTab @ ${vp.label} / ${themeId.label}');
        expect(
          find.byKey(const Key('moments_elastic_photo_accordion')),
          findsOneWidget,
        );

        // C. LoveMilestonesPage（齿孔邮票墙 + 平板横屏双栏齐平）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          themeId: themeId,
          child: LoveMilestonesPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
          ),
        );
        _assertNoErrors(
          errors,
          'LoveMilestonesPage @ ${vp.label} / ${themeId.label}',
        );
        expect(
          find.byKey(const Key('milestones_perforated_stamp_strip')),
          findsOneWidget,
        );
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'LoveMilestonesPage');
        }

        // D. LoveBucketListPage（切换清单视图并展开第一行叠放胶囊）
        LoveBucketListPage.resetViewModePreferenceForTest();
        errors = await _pumpViewport(
          tester,
          vp: vp,
          themeId: themeId,
          vaultStore: f.vaultStore,
          child: LoveBucketListPage(
            theme: theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.pairedMeStore,
          ),
        );
        _assertNoErrors(
          errors,
          'LoveBucketListPage(画廊) @ ${vp.label} / ${themeId.label}',
        );
        errors = await _runCapturingErrors(() async {
          await tester.tap(find.byKey(const Key('bucket_view_mode_toggle_btn')));
          await _pumpFrames(tester, 320);
          var pillFinder = find.byType(StackedMetadataPills);
          if (pillFinder.evaluate().isEmpty) {
            final scrollView = find.byType(CustomScrollView).first;
            for (int step = 0; step < 3 && pillFinder.evaluate().isEmpty; step++) {
              await tester.drag(scrollView, const Offset(0, -240));
              await _pumpFrames(tester, 200);
              pillFinder = find.byType(StackedMetadataPills);
            }
          }
          expect(
            pillFinder,
            findsWidgets,
            reason: '百事志清单视图在 ${vp.label} 必须渲染 StackedMetadataPills',
          );
          await tester.ensureVisible(pillFinder.first);
          await _pumpFrames(tester, 160);
          await tester.tap(pillFinder.first);
          await _pumpFrames(tester, 360);
        });
        _assertNoErrors(
          errors,
          'LoveBucketListPage(清单+胶囊展开) @ ${vp.label} / ${themeId.label}',
        );
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'LoveBucketListPage(清单)');
        }
      }

      await _cleanupTree(tester);
    });

    testWidgets('全部 6 套 GalleryThemePack 主题深度遍历（窄屏大字 / 手机横屏 / 平板横屏全组件 0 溢出）', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final keyViewports = const <_ViewportCase>[
        _ViewportCase(
          label: '窄屏大字 320×568 @1.5x',
          size: Size(320, 568),
          padding: EdgeInsets.fromLTRB(0, 20, 0, 12),
          textScale: 1.5,
        ),
        _ViewportCase(
          label: '手机横屏 844×390',
          size: Size(844, 390),
          padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
        ),
        _ViewportCase(
          label: '主流横屏平板 1280×800',
          size: Size(1280, 800),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
      ];

      expect(GalleryThemeId.values.length, 6);

      for (final themeId in GalleryThemeId.values) {
        f.libraryStore.setGalleryTheme(themeId);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );

        for (final vp in keyViewports) {
          final spec = AppWindowSpec.fromSize(vp.size);
          // 1) HomeShellPage + 双人胶囊展开 +（手机端）Dock 浮盘展开
          var errors = await _pumpViewport(
            tester,
            vp: vp,
            themeId: themeId,
            vaultStore: f.vaultStore,
            disableAnimations: true,
            settleMs: 180,
            child: HomeShellPage(
              libraryStore: f.libraryStore,
              interactionStore: f.interactionStore,
              ritualsStore: f.ritualsStore,
              coupleSpaceStore: f.pairedMeStore,
            ),
          );
          _assertNoErrors(
            errors,
            '6主题 HomeShellPage @ ${themeId.label} / ${vp.label}',
          );

          errors = await _runCapturingErrors(() async {
            await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
            await _pumpFrames(tester, 160);
          });
          _assertNoErrors(
            errors,
            '6主题 胶囊展开 @ ${themeId.label} / ${vp.label}',
          );
          if (spec.useLeftNavRail || spec.isPhoneLandscape) {
            await tester.tapAt(const Offset(10, 10));
          } else {
            await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
          }
          await _pumpFrames(tester, 140);

          if (!spec.isTabletDevice) {
            errors = await _runCapturingErrors(() async {
              await tester.tap(find.byKey(const Key('dock_plus_btn')));
              await _pumpFrames(tester, 160);
            });
            _assertNoErrors(
              errors,
              '6主题 手机 Dock 展开 @ ${themeId.label} / ${vp.label}',
            );
            await tester.tap(find.byKey(const Key('dock_plus_btn')));
            await _pumpFrames(tester, 120);
          }

          // 2) 组件组合台（弹性手风琴 + 齿孔邮票墙 + 叠放元信息胶囊收起/展开）覆盖全 6 主题亮暗配色
          var pillsExpanded = false;
          errors = await _pumpViewport(
            tester,
            vp: vp,
            themeId: themeId,
            disableAnimations: true,
            settleMs: 150,
            child: StatefulBuilder(
              builder: (context, setState) {
                return Scaffold(
                  body: ListView(
                    padding: const EdgeInsets.all(16),
                    children: <Widget>[
                      ElasticPhotoAccordion(
                        entries: f.libraryStore
                            .allPhotoEntries()
                            .take(5)
                            .toList(growable: false),
                        theme: theme,
                        selectedKey: '2026-06-15',
                        height: 156,
                        dpr: 1.0,
                        onOpenPhotoIndex: (_) {},
                      ),
                      const SizedBox(height: 12),
                      StackedMetadataPills(
                        pills: const <MetadataPillSpec>[
                          MetadataPillSpec(
                            label: '大理',
                            icon: Icons.location_on_outlined,
                          ),
                          MetadataPillSpec(
                            label: '06.15',
                            icon: Icons.calendar_today_outlined,
                          ),
                          MetadataPillSpec(
                            label: '双方已打卡',
                            highlighted: true,
                          ),
                        ],
                        expanded: pillsExpanded,
                        onToggle: () =>
                            setState(() => pillsExpanded = !pillsExpanded),
                        theme: theme,
                        maxWidth: 220,
                      ),
                    ],
                  ),
                );
              },
            ),
          );
          _assertNoErrors(
            errors,
            '6主题 组件组合台 @ ${themeId.label} / ${vp.label}',
          );
          await tester.tap(find.byType(StackedMetadataPills));
          await _pumpFrames(tester, 150);
        }
      }

      await _cleanupTree(tester);
    });
  });

  group('模块 7 · V11.3 流畅度与可用性精修防回归实锤', () {
    testWidgets('1) 双人灵动胶囊横屏展开 OverlayPortal 后旋转回竖屏（mode 切换）零 build 期崩溃', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final shellKey = GlobalKey();
      const landscapeSize = Size(844, 390);
      const portraitSize = Size(390, 844);
      var currentPadding = const EdgeInsets.fromLTRB(44, 0, 44, 21);
      late StateSetter outerSetState;

      tester.view.physicalSize = landscapeSize;
      tester.view.devicePixelRatio = 1.0;

      final errors = await _runCapturingErrors(() async {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                final mq = MediaQuery.of(context);
                return MediaQuery(
                  data: mq.copyWith(padding: currentPadding),
                  child: VaultScope(
                    notifier: f.vaultStore,
                    child: HomeShellPage(
                      key: shellKey,
                      libraryStore: f.libraryStore,
                      interactionStore: f.interactionStore,
                      ritualsStore: f.ritualsStore,
                      coupleSpaceStore: f.pairedMeStore,
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        // 手机横屏展开 OverlayPortal 浮卡
        expect(
          find.byKey(const Key('presence_pill_toggle_btn')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('couple_presence_expanded_card')),
          findsOneWidget,
        );

        // 保持同一 HomeShellPage State 存活，直接旋转屏幕回竖屏（compactOverlayBelow -> inlineExpand）
        tester.view.physicalSize = portraitSize;
        outerSetState(() {
          currentPadding = const EdgeInsets.fromLTRB(0, 44, 0, 34);
        });
        await _pumpFrames(tester, 360);
      });

      _assertNoErrors(errors, '双人胶囊横屏展开 OverlayPortal 后旋转回竖屏');
      // 旋转切 mode 后展开卡自动收起，且竖屏下可再次正常展开与收起
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsNothing,
      );
      final postRotateErrors = await _runCapturingErrors(() async {
        await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
        await _pumpFrames(tester, 320);
        expect(
          find.byKey(const Key('couple_presence_expanded_card')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('presence_pill_collapse_btn')));
        await _pumpFrames(tester, 320);
        expect(
          find.byKey(const Key('couple_presence_expanded_card')),
          findsNothing,
        );
      });
      _assertNoErrors(postRotateErrors, '旋转回竖屏后再次展开收起双人胶囊');

      await _cleanupTree(tester);
    });

    testWidgets('6) 手机 1A Dock 浮盘展开态点击当前高亮 Tab 立即收起且不触发双击回顶', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      // A. 组件单测：plusMenuExpanded == true 时连续点当前 Tab，每次都回调 onSelectTab 且绝不触发 onActiveTabDoubleTap
      final selectedTabs = <HomeTab>[];
      var doubleTapCount = 0;
      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        child: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: HomeFloatingDock(
              theme: theme,
              tilt: Offset.zero,
              activeTab: HomeTab.albums,
              dimmed: false,
              plusMenuExpanded: true,
              onSelectTab: selectedTabs.add,
              onPlusPressed: () {},
              onActiveTabDoubleTap: (_) => doubleTapCount += 1,
            ),
          ),
        ),
      );
      _assertNoErrors(errors, 'Dock 展开态渲染');

      final activeTabFinder = find.byKey(const Key('dock_tab_albums'));
      await tester.tap(activeTabFinder);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(activeTabFinder);
      await _pumpFrames(tester, 200);
      expect(selectedTabs, <HomeTab>[HomeTab.albums, HomeTab.albums]);
      expect(
        doubleTapCount,
        0,
        reason: '浮盘展开态点击当前高亮 Tab 绝不可触发双击回顶',
      );

      // B. 端到端 HomeShellPage：展开 1A 浮盘 -> 点当前高亮 Tab「画册」-> 浮盘立即收起
      errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, 'HomeShellPage 手机竖屏渲染');

      await tester.tap(find.byKey(const Key('dock_plus_btn')));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('home_plus_creation_sheet')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('dock_tab_albums')));
      await _pumpFrames(tester, 320);
      expect(
        find.byKey(const Key('home_plus_creation_sheet')),
        findsNothing,
        reason: '1A 浮盘展开时轻点当前高亮 Tab 必须立即收起浮盘',
      );

      await _cleanupTree(tester);
    });

    testWidgets('7) 拾光手风琴居中右半边左滑无反向跳焦、超窄屏限显 4 张窄条 >= 36dp 且 +N 全部开未展首张', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      // A. 常规手机竖屏（5 张可见，默认居中 index = 2，即 day7_p4）
      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );
      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        child: Scaffold(
          body: HomeMomentsTab(
            theme: theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            safeBottom: 34,
            nowOverride: f.focusDay,
            onOpenPhotoEntries: (_, _) {},
            onPlayDayEntries: (_, _) {},
            onOpenTheaterHub: (_) {},
            onOpenWidgetStudio: () {},
            onOpenAnniversaries: () {},
            onScrollDelta: (_, _) {},
          ),
        ),
      );
      _assertNoErrors(errors, '拾光 5 张手风琴横扫防反向跳焦');

      final accFinder = find.byKey(
        const Key('moments_elastic_photo_accordion'),
      );
      final slot1 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p5'),
      );
      final slot2 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p4'),
      );
      final slot3 = find.byKey(
        const ValueKey<String>('moments_day_strip_photo_day7_p3'),
      );
      // 初始居中为 index=2 (day7_p4)
      expect(
        tester.getSize(slot2).width,
        greaterThan(tester.getSize(slot3).width * 2.0),
      );

      // 按在展开图偏右（x=65%）向左横扫 -> 必须平滑切到下一张 index=3 (slot3)，绝不反向跳到 index=1
      final accRect = tester.getRect(accFinder);
      await tester.dragFrom(
        Offset(accRect.left + accRect.width * 0.65, accRect.center.dy),
        const Offset(-90, 0),
      );
      await _pumpFrames(tester, 520);
      expect(
        tester.getSize(slot3).width,
        greaterThan(tester.getSize(slot2).width * 1.5),
        reason: '居中项右半边起手向左扫必须切到下一张 index=3，零反向跳焦',
      );

      // 再向右滑 2 次：index=3 -> index=2 -> index=1
      await tester.dragFrom(
        Offset(accRect.left + accRect.width * 0.35, accRect.center.dy),
        const Offset(90, 0),
      );
      await _pumpFrames(tester, 480);
      expect(
        tester.getSize(slot2).width,
        greaterThan(tester.getSize(slot3).width * 1.5),
      );
      await tester.dragFrom(
        Offset(accRect.left + accRect.width * 0.35, accRect.center.dy),
        const Offset(90, 0),
      );
      await _pumpFrames(tester, 480);
      expect(
        tester.getSize(slot1).width,
        greaterThan(tester.getSize(slot2).width * 1.5),
      );

      // B. 超窄屏 320×568：7 张图限显 4 张（day7_p6..day7_p3），非焦点窄条 >= 36dp，「+3 · 全部」开 index=4 (day7_p2)
      const narrowPhone = _ViewportCase(
        label: '窄屏 320×568',
        size: Size(320, 568),
        padding: EdgeInsets.fromLTRB(0, 20, 0, 12),
      );
      var openedCount = 0;
      var openedIndex = -1;
      String? openedPhotoId;
      errors = await _pumpViewport(
        tester,
        vp: narrowPhone,
        child: Scaffold(
          body: HomeMomentsTab(
            theme: theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            safeBottom: 12,
            nowOverride: f.focusDay,
            onOpenPhotoEntries: (entries, index) {
              openedCount = entries.length;
              openedIndex = index;
              openedPhotoId = entries[index].photo.id;
            },
            onPlayDayEntries: (_, _) {},
            onOpenTheaterHub: (_) {},
            onOpenWidgetStudio: () {},
            onOpenAnniversaries: () {},
            onScrollDelta: (_, _) {},
          ),
        ),
      );
      _assertNoErrors(errors, '超窄屏拾光手风琴 4 张布局');

      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p6')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p3')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('moments_day_strip_photo_day7_p2')),
        findsNothing,
        reason: '320dp 窄屏手风琴应限显 4 张以保障非焦点条触控宽度',
      );
      final narrowNonFocusW = tester
          .getSize(
            find.byKey(
              const ValueKey<String>('moments_day_strip_photo_day7_p6'),
            ),
          )
          .width;
      expect(
        narrowNonFocusW,
        greaterThanOrEqualTo(36.0),
        reason: '320dp 窄屏非焦点窄条宽度必须 >= 36dp (实测 $narrowNonFocusW)',
      );
      expect(find.text('+3 · 全部'), findsOneWidget);
      await tester.tap(find.byKey(const Key('moments_day_strip_more_btn')));
      await _pumpFrames(tester, 180);
      expect(openedCount, 7);
      expect(openedIndex, 4);
      expect(openedPhotoId, 'day7_p2');

      await _cleanupTree(tester);
    });

    testWidgets('8) 首页 PopScope 返回键优先收起双人灵动胶囊浮卡（竖屏 inline & 横屏 OverlayPortal）', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final cases = const <_ViewportCase>[
        _ViewportCase(
          label: '手机竖屏 390×844',
          size: Size(390, 844),
          padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
        ),
        _ViewportCase(
          label: '手机横屏 844×390',
          size: Size(844, 390),
          padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
        ),
      ];

      for (final vp in cases) {
        final errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.pairedMeStore,
          ),
        );
        _assertNoErrors(errors, 'PopScope 首页渲染 @ ${vp.label}');

        await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('couple_presence_expanded_card')),
          findsOneWidget,
        );

        // 模拟系统返回键：拦截 pop 并优先收起双人胶囊浮卡
        final popScopeFinder = find
            .byWidgetPredicate((w) => w is PopScope)
            .first;
        expect((tester.widget(popScopeFinder) as PopScope).canPop, isFalse);
        await tester.binding.handlePopRoute();
        await _pumpFrames(tester, 360);

        expect(
          find.byKey(const Key('couple_presence_expanded_card')),
          findsNothing,
          reason: '${vp.label} 按返回键必须优先收起双人胶囊浮卡',
        );
        expect(
          find.byKey(const Key('couple_presence_bouncy_pill')),
          findsOneWidget,
          reason: '${vp.label} 收起双人胶囊浮卡时不可退出首页',
        );
      }

      await _cleanupTree(tester);
    });

    testWidgets('9) 同屏共看目标照片缺失（未同步 / 回收站）绝不误开相册第 0 张并弹温柔提示', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );

      // 场景 A：伴侣分享了尚未同步到本机的照片 ID（虽带有效 mainAlbumId，也绝不可误开第 0 张）
      await f.pairedPartnerStore.broadcastCoViewState(
        sessionId: 'cv_missing_unsynced',
        activeAlbumId: f.mainAlbumId,
        activePhotoId: 'missing_unsynced_photo_404',
      );
      await tester.pump(const Duration(milliseconds: 80));

      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, '同屏共看缺失照片首页渲染');

      await tester.tap(find.byKey(const Key('home_co_view_invite_join_btn')));
      await _pumpFrames(tester, 320);

      expect(
        find.byType(PhotoViewerPage),
        findsNothing,
        reason: '同屏目标照片未同步时绝不可静默误开相册第 0 张 PhotoViewerPage',
      );
      expect(
        find.text('该照片尚未同步到本机，稍候同步完成后再试'),
        findsOneWidget,
        reason: '同屏目标照片未同步时必须弹出明确温柔的 GlassToast 提示',
      );
      GlassToast.dismiss();
      await tester.pump();

      // 场景 B：目标照片已被移入本机回收站 -> 精准提示「已移入回收站」且绝不误开看图器
      final movedPhotoId = 'day7_p0';
      await f.libraryStore.softDeletePhotos(
        albumId: f.mainAlbumId,
        photoIds: <String>[movedPhotoId],
      );
      await f.pairedPartnerStore.broadcastCoViewState(
        sessionId: 'cv_missing_in_trash',
        activeAlbumId: f.mainAlbumId,
        activePhotoId: movedPhotoId,
      );
      await _pumpFrames(tester, 200);

      await tester.tap(find.byKey(const Key('home_co_view_invite_join_btn')));
      await _pumpFrames(tester, 320);

      expect(
        find.byType(PhotoViewerPage),
        findsNothing,
        reason: '同屏目标照片在回收站时绝不可误开相册第 0 张 PhotoViewerPage',
      );
      expect(
        find.text('该照片已移入回收站，暂无法同屏共看'),
        findsOneWidget,
        reason: '同屏目标照片在回收站时必须弹出精准的回收站温柔提示',
      );

      await _cleanupTree(tester);
    });
  });

  group('模块 8 · Wave 3 UI 红队回归（P0-01 返回键防崩 / P1-09 切 Tab 收起 / P1-18 108dp 零溢出 / P1-20 单人 0 Ticker 与 2.0x / 44dp 热区）', () {
    testWidgets('10) V113-P0-01：平板横屏展开双人胶囊后伴侣解绑卸载，按系统返回键零崩溃且不再锁死 PopScope', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const tabletLandscape = _ViewportCase(
        label: '主流横屏平板 1280×800',
        size: Size(1280, 800),
        padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
      );
      final errors = await _pumpViewport(
        tester,
        vp: tabletLandscape,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, 'P0-01 平板横屏首页渲染');

      // 展开轻顶栏双人灵动胶囊，验证 PopScope 已接管返回键
      await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsOneWidget,
      );
      final popScopeFinder = find
          .byWidgetPredicate((w) => w is PopScope)
          .first;
      expect((tester.widget(popScopeFinder) as PopScope).canPop, isFalse);

      // 展开态下执行解绑，平板横屏胶囊直接卸载，controller 必须正常 detach 并释放 PopScope 锁
      await tester.runAsync(
        () => f.pairedMeStore.gracefulUnbind(reason: 'v113_p0_01_regression'),
      );
      await _pumpFrames(tester, 360);

      expect(
        find.byKey(const Key('couple_presence_bouncy_pill')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsNothing,
      );
      expect(
        (tester.widget(popScopeFinder) as PopScope).canPop,
        isTrue,
        reason: '卸载胶囊后 CouplePresencePillController 必须成功 detach 并解锁首页 PopScope',
      );

      // 模拟用户按下系统返回键：绝不回调已 dispose State 的 _collapse() 导致崩溃
      await tester.binding.handlePopRoute();
      await _pumpFrames(tester, 240);
      _assertNoErrors(errors, 'P0-01 解绑卸载胶囊后按返回键');

      await _cleanupTree(tester);
    });

    testWidgets('11) V113-P1-09：展开双人胶囊后切换首页 Tab 立即自动收起浮卡且零全屏僵尸遮罩', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      // 场景 A：手机竖屏展开双人胶囊 -> 点击底部 Tab 切到拾光 -> 胶囊自动收起，切回首页无残留
      const phonePortrait = _ViewportCase(
        label: '手机竖屏 390×844',
        size: Size(390, 844),
        padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
      );
      var errors = await _pumpViewport(
        tester,
        vp: phonePortrait,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, 'P1-09 手机竖屏渲染');

      await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('dock_tab_moments')));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsNothing,
        reason: '切换首页 Tab 时必须立即收起双人胶囊浮卡',
      );
      expect(
        find.byKey(const Key('presence_pill_overlay_barrier')),
        findsNothing,
        reason: '切 Tab 后严禁残留全局透明屏障遮罩',
      );

      await tester.tap(find.byKey(const Key('dock_tab_albums')));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsNothing,
      );
      _assertNoErrors(errors, 'P1-09 手机竖屏切 Tab 自动收起');

      // 场景 B：手机横屏 OverlayPortal 展开后点击外部屏障立即收起且可正常点击底栏切 Tab
      const phoneLandscape = _ViewportCase(
        label: '手机横屏 844×390',
        size: Size(844, 390),
        padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
      );
      errors = await _pumpViewport(
        tester,
        vp: phoneLandscape,
        vaultStore: f.vaultStore,
        child: HomeShellPage(
          libraryStore: f.libraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.pairedMeStore,
        ),
      );
      _assertNoErrors(errors, 'P1-09 手机横屏渲染');

      await tester.tap(find.byKey(const Key('presence_pill_toggle_btn')));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('presence_pill_overlay_barrier')),
        findsOneWidget,
      );

      // 点击屏障边角收起浮卡
      await tester.tapAt(const Offset(16, 16));
      await _pumpFrames(tester, 360);
      expect(
        find.byKey(const Key('couple_presence_expanded_card')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('presence_pill_overlay_barrier')),
        findsNothing,
      );
      _assertNoErrors(errors, 'P1-09 手机横屏 OverlayPortal 屏障收起');

      await _cleanupTree(tester);
    });

    testWidgets('12) V113-P1-18：108dp 极窄约束下 3 枚带图标 StackedMetadataPills 0 RenderFlex 溢出且满足 >= 44×44dp 热区', (
      tester,
    ) async {
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      const threeIconPills = <MetadataPillSpec>[
        MetadataPillSpec(
          label: '大理洱海环湖',
          icon: Icons.place_outlined,
        ),
        MetadataPillSpec(
          label: '2026.06.15',
          icon: Icons.calendar_today_outlined,
        ),
        MetadataPillSpec(
          label: '双人同赴',
          icon: Icons.favorite_rounded,
          highlighted: true,
        ),
      ];

      for (final compact in const <bool>[false, true]) {
        for (final scale in const <double>[1.0, 2.0]) {
          var expanded = false;
          final errors = await _runCapturingErrors(() async {
            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: const Size(320, 568),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Scaffold(
                    body: Center(
                      child: StatefulBuilder(
                        builder: (ctx, setState) {
                          return SizedBox(
                            width: 108,
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: StackedMetadataPills(
                                pills: threeIconPills,
                                expanded: expanded,
                                compact: compact,
                                maxWidth: 108,
                                theme: theme,
                                onToggle: () =>
                                    setState(() => expanded = !expanded),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 220);
          });
          _assertNoErrors(
            errors,
            'P1-18 108dp 宽 + 3 带图标胶囊渲染 (compact=$compact, scale=$scale)',
          );

          final pillFinder = find.byType(StackedMetadataPills);
          expect(pillFinder, findsOneWidget);
          final size = tester.getSize(pillFinder);
          expect(
            size.width,
            greaterThanOrEqualTo(44.0),
            reason:
                'StackedMetadataPills 触控宽度必须 >= 44dp (compact=$compact, scale=$scale)',
          );
          expect(
            size.height,
            greaterThanOrEqualTo(44.0),
            reason:
                'StackedMetadataPills 触控高度必须 >= 44dp (compact=$compact, scale=$scale)',
          );

          final tapErrors = await _runCapturingErrors(() async {
            await tester.tap(pillFinder);
            await _pumpFrames(tester, 260);
            await tester.tap(pillFinder);
            await _pumpFrames(tester, 260);
          });
          _assertNoErrors(
            tapErrors,
            'P1-18 108dp 宽 + 3 带图标胶囊展开收拢 (compact=$compact, scale=$scale)',
          );
        }
      }

      await _cleanupTree(tester);
    });

    testWidgets('13) V113-P1-20：单人未配对态严格 0px / 0 Ticker + 已配对 2.0x 大字零溢出与 >= 44dp 热区', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      // A. 单人未配对态 3 种模式均严格 0px 占位、0 Ticker / 0 AnimationController
      for (final mode in CouplePresencePresentationMode.values) {
        final errors = await _runCapturingErrors(() async {
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
              home: Scaffold(
                body: Center(
                  child: CouplePresenceBouncyPill(
                    theme: theme,
                    coupleSpaceStore: f.unpairedStore,
                    mode: mode,
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        });
        _assertNoErrors(errors, 'P1-20 单人 0px/0 Ticker @ $mode');
        expect(
          tester.getSize(find.byType(CouplePresenceBouncyPill)),
          Size.zero,
          reason: '单人未配对态 $mode 必须严格 0px 占位',
        );
        expect(
          find.byKey(const Key('couple_presence_bouncy_pill')),
          findsNothing,
        );
        expect(
          tester.binding.transientCallbackCount,
          0,
          reason: '单人未配对态 $mode 严禁创建或激活任何 Ticker',
        );
        final hasTickerProvider = find.descendant(
          of: find.byType(CouplePresenceBouncyPill),
          matching: find.byWidgetPredicate(
            (w) => w is AnimatedWidget && w is! AnimatedBuilder,
          ),
        );
        expect(hasTickerProvider, findsNothing);
      }

      // B. 已配对态 2.0x 大字号（手机竖屏 390×844 与手机横屏 844×390）0 溢出且关键按钮热区 >= 44dp
      final bigFontCases = const <_ViewportCase>[
        _ViewportCase(
          label: '手机竖屏 390×844 @2.0x',
          size: Size(390, 844),
          padding: EdgeInsets.fromLTRB(0, 44, 0, 34),
          textScale: 2.0,
        ),
        _ViewportCase(
          label: '手机横屏 844×390 @2.0x',
          size: Size(844, 390),
          padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
          textScale: 2.0,
        ),
      ];
      for (final vp in bigFontCases) {
        final errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.pairedMeStore,
          ),
        );
        _assertNoErrors(errors, 'P1-20 2.0x 首页渲染 @ ${vp.label}');

        final toggleFinder = find.byKey(const Key('presence_pill_toggle_btn'));
        expect(toggleFinder, findsOneWidget);
        expect(
          tester.getSize(toggleFinder).height,
          greaterThanOrEqualTo(44.0),
          reason: '${vp.label} 双人胶囊触发按钮高度必须 >= 44dp',
        );

        await tester.tap(toggleFinder);
        await _pumpFrames(tester, 360);
        expect(
          find.byKey(const Key('couple_presence_expanded_card')),
          findsOneWidget,
        );

        final collapseBtn = find.byKey(const Key('presence_pill_collapse_btn'));
        expect(collapseBtn, findsOneWidget);
        final collapseSize = tester.getSize(collapseBtn);
        expect(
          collapseSize.width,
          greaterThanOrEqualTo(44.0),
          reason: '${vp.label} 折叠按钮宽度必须 >= 44dp',
        );
        expect(
          collapseSize.height,
          greaterThanOrEqualTo(44.0),
          reason: '${vp.label} 折叠按钮高度必须 >= 44dp',
        );
        _assertNoErrors(errors, 'P1-20 2.0x 展开双人胶囊零溢出 @ ${vp.label}');
      }

      await _cleanupTree(tester);
    });
  });
}
