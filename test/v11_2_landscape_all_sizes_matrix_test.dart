import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/models/vision_cluster_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/couple_co_manage_center_page.dart';
import 'package:couple_photo_prototype/pages/editorial_collage_studio_page.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/love_milestones_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/pages/moments_theater_hub_page.dart';
import 'package:couple_photo_prototype/pages/motion_moments_page.dart';
import 'package:couple_photo_prototype/pages/photo_compare_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/qr_scanner_page.dart';
import 'package:couple_photo_prototype/pages/quick_triage_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/pages/time_curtain_compare_page.dart';
import 'package:couple_photo_prototype/pages/time_frame_camera_page.dart';
import 'package:couple_photo_prototype/pages/today_capture_scan_page.dart';
import 'package:couple_photo_prototype/pages/trash_bin_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/pages/vision_cluster_page.dart';
import 'package:couple_photo_prototype/pages/wax_envelope_unseal_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/app_window_spec.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/theme_palette_sheet.dart';
import 'package:couple_photo_prototype/widgets/viewer_exif_darkroom_sheet.dart';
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

/// V11.2 7 档标准横屏/宽屏验收视口矩阵（含安全区模拟与 1.2x 大字号压测）。
const List<_ViewportCase> _kSevenLandscapeViewports = <_ViewportCase>[
  _ViewportCase(
    label: '手机横屏 844×390',
    size: Size(844, 390),
    padding: EdgeInsets.fromLTRB(44, 0, 44, 21),
  ),
  _ViewportCase(
    label: '安卓宽手机横屏 915×412',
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

bool _compactMatrix = false;

/// Reuse the same page fixtures at compact and large-text sizes.
void registerCompactViewportMatrix() {
  _compactMatrix = true;
  main();
}

List<_ViewportCase> get _pageViewports => _compactMatrix
    ? const [
        _ViewportCase(label: '320x420 @1.75', size: Size(320, 420), padding: EdgeInsets.zero, textScale: 1.75),
        _ViewportCase(label: '360x360 @1.5', size: Size(360, 360), padding: EdgeInsets.zero, textScale: 1.5),
        _ViewportCase(label: '390x844 @2', size: Size(390, 844), padding: EdgeInsets.zero, textScale: 2),
      ]
    : _kSevenLandscapeViewports;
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

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 300]) async {
  const stepMs = 50;
  final steps = (totalMs / stepMs).ceil();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

class _FullMatrixFixture {
  _FullMatrixFixture({
    required this.tempDir,
    required this.libraryStore,
    required this.emptyLibraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    required this.vaultStore,
    required this.coupleStore,
    required this.partnerStore,
    required this.album,
    required this.theme,
  });

  final Directory tempDir;
  final AlbumLibraryStore libraryStore;
  final AlbumLibraryStore emptyLibraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final VaultStore vaultStore;
  final CoupleSpaceStore coupleStore;
  final CoupleSpaceStore partnerStore;
  final AlbumModel album;
  final AdaptivePhotoTheme theme;

  List<LibraryPhotoEntry> get entries => album.photos
      .map((p) => LibraryPhotoEntry(album: album, photo: p))
      .toList(growable: false);
}

Future<_FullMatrixFixture> _buildFixture() async {
  final dir = Directory.systemTemp.createTempSync('v11_2_landscape_matrix_');
  final p1 = _writeTempPng(dir, 'land_1.png');
  final p2 = _writeTempPng(dir, 'port_2.png');
  final p3 = _writeTempPng(dir, 'land_3.png');

  final storageFiles = <String, String>{};
  var vaultUnlocked = true;
  final vaultStateJson = jsonEncode(<String, dynamic>{
    'version': 1,
    'items': <Map<String, dynamic>>[
      const VaultPhotoItem(
        id: 'vault_m_1',
        vaultFileName: 'vault_m_1.wyvm',
        originalAlbumId: 'alb_v112',
        originalAlbumTitle: '海边晴日',
        isHearted: true,
        extraHearts: 1,
        addedAt: 1715000000000,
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
          <String, Object?>{
            'id': 'b_all',
            'name': '全部照片',
            'count': 2,
          },
        ];
      case 'queryMediaPage':
        return <String, Object?>{
          'hasMore': false,
          'items': <Map<String, Object?>>[],
        };
      case 'queryTodayMedia':
        return <String, Object?>{
          'items': <Map<String, Object?>>[],
        };
      default:
        return null;
    }
  });
  messenger.setMockMethodCallHandler(_overlayCameraChannel, (call) async {
    switch (call.method) {
      case 'checkPermission':
      case 'requestPermission':
        return <String, Object?>{'granted': true, 'permanentlyDenied': false};
      case 'openCamera':
        return <String, Object?>{
          'textureId': 7,
          'previewWidth': 1080,
          'previewHeight': 1440,
          'rotationDegrees': 90,
          'isFrontMirror': false,
          'hasFront': true,
          'hasFlash': true,
          'minZoom': 1.0,
          'maxZoom': 4.0,
        };
      default:
        return <String, Object?>{'ok': true};
    }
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
    (_) async => throw MissingPluginException('test pure-memory sync fallback'),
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

  final libraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final emptyLibraryStore = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
  final ritualsStore = RitualsStore();
  await libraryStore.load();
  await emptyLibraryStore.load();
  emptyLibraryStore.setGalleryTheme(GalleryThemeId.eveningCinema);
  await interactionStore.load();
  await ritualsStore.load();

  final created = libraryStore.createAlbum(
    title: '山海长卷',
    subtitle: '两日海风与暮色',
    category: '旅行',
    initialPhotos: <PhotoItem>[
      PhotoItem(
        id: 'm_p1',
        assetPath: p1,
        aspectHint: 'landscape',
        caption: '清晨洱海边的第一缕日光',
        dateLabel: '2026.05.01',
        timeLabel: '09:15',
        takenAtMs: DateTime(2026, 5, 1, 9, 15).millisecondsSinceEpoch,
        location: '云南 · 大理',
        latitude: 25.6065,
        longitude: 100.2676,
      ),
      PhotoItem(
        id: 'm_p2',
        assetPath: p2,
        aspectHint: 'portrait',
        caption: '19:59 窗前晚风与竖幅肖像',
        dateLabel: '2026.12.04',
        timeLabel: '19:59',
        takenAtMs: DateTime(2026, 12, 4, 19, 59).millisecondsSinceEpoch,
        location: '福建 · 厦门',
        latitude: 24.4798,
        longitude: 118.0894,
      ),
      PhotoItem(
        id: 'm_p3',
        assetPath: p3,
        aspectHint: 'landscape',
        caption: '黄昏落日与长椅余温',
        dateLabel: '2026.12.05',
        timeLabel: '18:20',
        takenAtMs: DateTime(2026, 12, 5, 18, 20).millisecondsSinceEpoch,
        location: '浙江 · 杭州',
        latitude: 30.2741,
        longitude: 120.1551,
      ),
    ],
  );
  interactionStore.addWhisper(
    photoId: 'm_p1',
    author: '林晚',
    text: '海风和日出都停在我们面前',
  );
  final resolvedAlbum = libraryStore.albumById(created.albumId)!;

  await ritualsStore.createTimeCapsule(
    title: '写给明年夏天的我们',
    body: '愿明年再看海时仍然牵着彼此的手。',
    senderLabel: '林晚',
    unlockAt: DateTime.now().add(const Duration(days: 30)),
    sealStyle: WaxSealStyle.amberHearts,
    libraryStore: libraryStore,
  );

  final vaultStore = VaultStore(
    service: VaultService(channel: _vaultChannel),
  );
  await vaultStore.unlockWithPin('2580');

  var clock = 1765000000000;
  int nextNow() => clock += 1000;
  final coupleStore = CoupleSpaceStore(
    initialMemberId: 'mem_matrix_me',
    initialDeviceId: 'dev_matrix_pad',
    initialDisplayName: '林晚',
    initialDeviceName: '我的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partnerStore = CoupleSpaceStore(
    initialMemberId: 'mem_matrix_ta',
    initialDeviceId: 'dev_matrix_ta',
    initialDisplayName: '陈屿',
    initialDeviceName: '陈屿的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final invite = await coupleStore.createWaxPairingInvite(spaceName: '山海同框');
  await partnerStore.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
  coupleStore.completePairingWithReceipt(
    partnerStore.buildPartnerPairingReceipt()!,
  );

  final theme = AdaptivePhotoTheme.fromGalleryTheme(
    themeId: GalleryThemeId.warmPaper,
    ambientTintEnabled: false,
  );

  return _FullMatrixFixture(
    tempDir: dir,
    libraryStore: libraryStore,
    emptyLibraryStore: emptyLibraryStore,
    interactionStore: interactionStore,
    ritualsStore: ritualsStore,
    vaultStore: vaultStore,
    coupleStore: coupleStore,
    partnerStore: partnerStore,
    album: resolvedAlbum,
    theme: theme,
  );
}

void _disposeFixture(_FullMatrixFixture f) {
  f.libraryStore.dispose();
  f.emptyLibraryStore.dispose();
  f.interactionStore.dispose();
  f.ritualsStore.dispose();
  f.vaultStore.dispose();
  f.coupleStore.dispose();
  f.partnerStore.dispose();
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
  GalleryThemePack? pack,
  int settleMs = 280,
}) async {
  final errors = <FlutterErrorDetails>[];
  final prevHandler = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    tester.view.physicalSize = vp.size;
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpWidget(
      MaterialApp(
        key: ValueKey<String>(
          '${vp.label}_${vp.textScale}_${child.runtimeType}_${pack?.id.storageValue ?? 'w'}',
        ),
        debugShowCheckedModeBanner: false,
        theme: AppTheme.buildTheme(pack: pack ?? GalleryThemePack.warmPaper),
        builder: (context, w) {
          final mq = MediaQuery.of(context);
          return MediaQuery(
            data: mq.copyWith(
              padding: vp.padding,
              viewPadding: vp.padding,
              textScaler: TextScaler.linear(vp.textScale),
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

void _assertStageInsideViewport(
  WidgetTester tester,
  Finder finder,
  _ViewportCase vp,
  String stageLabel, {
  double? minHeightOverride,
}) {
  expect(
    finder,
    findsOneWidget,
    reason: '$stageLabel 在 ${vp.label} 必须存在于首屏',
  );
  final rect = tester.getRect(finder);
  expect(
    rect.top,
    greaterThanOrEqualTo(-0.5),
    reason: '$stageLabel 在 ${vp.label} 顶边不可超出视口顶部 (top=${rect.top})',
  );
  expect(
    rect.bottom,
    lessThanOrEqualTo(vp.size.height + 1.5),
    reason:
        '$stageLabel 在 ${vp.label} 底边遭静默裁切 (bottom=${rect.bottom} > ${vp.size.height})',
  );
  final minH = minHeightOverride ?? (_compactMatrix ? math.min(80.0, vp.size.height * 0.20) : math.min(140.0, vp.size.height * 0.35));
  expect(
    rect.height,
    greaterThanOrEqualTo(minH),
    reason:
        '$stageLabel 在 ${vp.label} 高度被过度压缩 (height=${rect.height} < $minH)',
  );
}

void _assertSplitTopAligned(
  WidgetTester tester,
  _ViewportCase vp,
  String pageName,
) {
  final leftFinder = find.byKey(const Key('split_left_pane_top'));
  final rightFinder = find.byKey(const Key('split_right_pane_top'));
  expect(
    leftFinder,
    findsOneWidget,
    reason: '$pageName 在 ${vp.label} 缺少 split_left_pane_top',
  );
  expect(
    rightFinder,
    findsOneWidget,
    reason: '$pageName 在 ${vp.label} 缺少 split_right_pane_top',
  );
  final leftRect = tester.getRect(leftFinder);
  final rightRect = tester.getRect(rightFinder);
  expect(
    (leftRect.top - rightRect.top).abs(),
    lessThanOrEqualTo(2.0),
    reason:
        '$pageName 在 ${vp.label} 双栏顶线未齐平 (left.top=${leftRect.top}, right.top=${rightRect.top})',
  );
}

Future<void> _cleanupTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 3));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    GlassToast.dismiss();
  });

  tearDown(() {
    GlassToast.dismiss();
  });

  if (!_compactMatrix) {
  group('红线 1 · AppWindowSpec 7 档全尺寸横屏断点语义严格验证', () {
    test('手机横屏 844×390 / 915×412 永不误判为平板；方屏与矮横屏平板高度分级准确', () {
      for (final s in const <Size>[Size(844, 390), Size(915, 412)]) {
        final spec = AppWindowSpec.fromSize(s);
        expect(spec.sizeClass, AppWindowSizeClass.phoneLandscape);
        expect(spec.isTabletDevice, isFalse);
        expect(spec.isPhoneLayout, isTrue);
        expect(spec.isPhoneLandscape, isTrue);
        expect(spec.isCompactHeight, isTrue);
        expect(spec.useLeftNavRail, isFalse);
        expect(spec.useCompactSplit, isTrue);
        expect(spec.useTwoPaneHome, isFalse);
      }

      // 折叠方屏 840×840：属平板但不启左轨、不挤首页双栏
      final fold = AppWindowSpec.fromSize(const Size(840, 840));
      expect(fold.isTabletDevice, isTrue);
      expect(fold.isPhoneLayout, isFalse);
      expect(fold.useLeftNavRail, isFalse);
      expect(fold.useTwoPaneHome, isFalse);

      // 矮横屏平板 1024×600：启左轨 + 标记 isShortTabletLandscape
      final shortTab = AppWindowSpec.fromSize(const Size(1024, 600));
      expect(shortTab.isTabletDevice, isTrue);
      expect(shortTab.useLeftNavRail, isTrue);
      expect(shortTab.isShortTabletLandscape, isTrue);
      expect(shortTab.useTwoPaneHome, isTrue);

      // 1180×720 / 1280×800 / 1600×1000
      for (final s in const <Size>[
        Size(1180, 720),
        Size(1280, 800),
        Size(1600, 1000),
      ]) {
        final spec = AppWindowSpec.fromSize(s);
        expect(spec.isTabletDevice, isTrue);
        expect(spec.isPhoneLayout, isFalse);
        expect(spec.useLeftNavRail, isTrue);
        expect(spec.isShortTabletLandscape, isFalse);
        expect(spec.useTwoPaneHome, isTrue);
      }
    });
  });

  }
  group('红线 2 & 3 & 4 · 全站高频与高危页面 7 档横屏视口零溢出、防裁切与双栏顶线齐平', () {
    testWidgets('核心主流程页：首页、相册（图2顶线齐平）、看图器对开、足迹与年度画报（图5满屏地图不裁切）', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      for (final vp in _pageViewports) {
        // 1. HomeShellPage
        var errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: HomeShellPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            coupleSpaceStore: f.coupleStore,
          ),
        );
        expect(errors, isEmpty, reason: 'HomeShellPage @ ${vp.label}: $errors');

        // 2. AlbumPage（图 2 平板横屏左右顶线 <= 2dp 齐平）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: AlbumPage(
            albumId: f.album.albumId,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
          ),
        );
        expect(errors, isEmpty, reason: 'AlbumPage @ ${vp.label}: $errors');
        if (AppWindowSpec.fromSize(vp.size).useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'AlbumPage');
        }

        // 3. PhotoViewerPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: PhotoViewerPage(
            entries: f.entries,
            initialIndex: 1,
            interactionStore: f.interactionStore,
            libraryStore: f.libraryStore,
            ritualsStore: f.ritualsStore,
            thumbnailProviders: const <String, ImageProvider>{},
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'PhotoViewerPage @ ${vp.label}: $errors',
        );

        // 4. FootprintAndAnnualPage（图 5 地图防底边静默裁切 + 双栏顶线齐平 + 年度画报不裁切）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: FootprintAndAnnualPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'FootprintAndAnnualPage @ ${vp.label}: $errors',
        );
        final spec = AppWindowSpec.fromSize(vp.size);
        if (spec.useLeftNavRail) {
          _assertStageInsideViewport(
            tester,
            find.byKey(const Key('footprint_china_map_card')),
            vp,
            'footprint_china_map_card',
          );
          _assertSplitTopAligned(tester, vp, 'FootprintAndAnnualPage');

          // 切至年度画报同样验证不裁切零溢出
          final annualBtn = find.byKey(const Key('footprint_tablet_mode_annual'));
          if (annualBtn.evaluate().isNotEmpty) {
            await tester.tap(annualBtn);
            await _pumpFrames(tester, 250);
            _assertStageInsideViewport(
              tester,
              find.byKey(const Key('annual_poster_stage')),
              vp,
              'annual_poster_stage',
            );
          }
        }
      }
      await _cleanupTree(tester);
    });

    testWidgets('影像创意与筛选高危页：放映室、大厅、拼图、快筛、对比、时光帘、相机、选图、今日扫拍', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      for (final vp in _pageViewports) {
        final spec = AppWindowSpec.fromSize(vp.size);

        // 5. MemoryPlayerPage（图 6）
        var errors = await _pumpViewport(
          tester,
          vp: vp,
          child: MemoryPlayerPage(
            album: f.album,
            store: f.interactionStore,
            libraryStore: f.libraryStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'MemoryPlayerPage @ ${vp.label}: $errors',
        );

        // 6. MomentsTheaterHubPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: MomentsTheaterHubPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'MomentsTheaterHubPage @ ${vp.label}: $errors',
        );

        // 7. EditorialCollageStudioPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: EditorialCollageStudioPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            initialEntries: f.entries.take(2).toList(),
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'EditorialCollageStudioPage @ ${vp.label}: $errors',
        );
        _assertStageInsideViewport(
          tester,
          find.byKey(const Key('collage_canvas_stage')),
          vp,
          'collage_canvas_stage',
        );
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'EditorialCollageStudioPage');
        }

        // 8. QuickTriagePage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: QuickTriagePage(
            albumId: f.album.albumId,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'QuickTriagePage @ ${vp.label}: $errors',
        );
        _assertStageInsideViewport(
          tester,
          find.byKey(const Key('triage_photo_stage')),
          vp,
          'triage_photo_stage',
        );

        // 9. PhotoComparePage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: PhotoComparePage(
            photoA: f.album.photos[0],
            photoB: f.album.photos[1],
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            albumId: f.album.albumId,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'PhotoComparePage @ ${vp.label}: $errors',
        );
        _assertStageInsideViewport(
          tester,
          find.byKey(const Key('compare_stage')),
          vp,
          'compare_stage',
        );

        // 10. TimeCurtainComparePage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: TimeCurtainComparePage(
            theme: f.theme,
            currentPhoto: f.album.photos[0],
            originPhoto: f.album.photos[1],
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'TimeCurtainComparePage @ ${vp.label}: $errors',
        );

        // 11. TimeFrameCameraPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: TimeFrameCameraPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            initialReferencePhoto: f.album.photos[0],
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'TimeFrameCameraPage @ ${vp.label}: $errors',
        );
        _assertStageInsideViewport(
          tester,
          find.byKey(const Key('camera_viewfinder_stage')),
          vp,
          'camera_viewfinder_stage',
        );

        // 12. LocalMediaPickerPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: LocalMediaPickerPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'LocalMediaPickerPage @ ${vp.label}: $errors',
        );

        // 13. TodayCaptureScanPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: TodayCaptureScanPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'TodayCaptureScanPage @ ${vp.label}: $errors',
        );
      }
      await _cleanupTree(tester);
    });

    testWidgets('暗室、工具与双人仪式全页：暗室解锁/主页、回收站、动图、视觉聚类、扫码、火漆、胶囊、百事志、里程碑、双人共管中心', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      for (final vp in _pageViewports) {
        final spec = AppWindowSpec.fromSize(vp.size);

        // 14. VaultGatePage（暗室解锁键盘完整落位）
        var errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: VaultGatePage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            vaultStore: f.vaultStore,
            autoPromptBiometric: false,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'VaultGatePage @ ${vp.label}: $errors',
        );
        final keypadFinder = find.byKey(const Key('vault_keypad_stage'));
        if (keypadFinder.evaluate().isNotEmpty) {
          _assertStageInsideViewport(
            tester,
            keypadFinder,
            vp,
            'vault_keypad_stage',
          );
        }

        // 15. VaultHomePage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: VaultHomePage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            vaultStore: f.vaultStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'VaultHomePage @ ${vp.label}: $errors',
        );

        // 16. TrashBinPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: TrashBinPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
          ),
        );
        expect(errors, isEmpty, reason: 'TrashBinPage @ ${vp.label}: $errors');

        // 17. MotionMomentsPage（空态高危溢出回归）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: MotionMomentsPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'MotionMomentsPage @ ${vp.label}: $errors',
        );

        // 18. VisionClusterPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: VisionClusterPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            category: VisionCategory.couple,
            ritualsStore: f.ritualsStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'VisionClusterPage @ ${vp.label}: $errors',
        );

        // 19. QrScannerPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: QrScannerPage(theme: f.theme),
        );
        expect(
          errors,
          isEmpty,
          reason: 'QrScannerPage @ ${vp.label}: $errors',
        );

        // 20. WaxEnvelopeUnsealPage
        errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: WaxEnvelopeUnsealPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
            vaultStore: f.vaultStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'WaxEnvelopeUnsealPage @ ${vp.label}: $errors',
        );

        // 21. TimeCapsulesPage（双栏顶线齐平）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: TimeCapsulesPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            ritualsStore: f.ritualsStore,
            interactionStore: f.interactionStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'TimeCapsulesPage @ ${vp.label}: $errors',
        );
        if (_compactMatrix) {
          for (final key in ['capsules_tab_opened', 'capsules_tab_sealed']) {
            final tab = find.byKey(Key(key));
            expect(tab.hitTestable(), findsOneWidget, reason: '${vp.label}: $key');
            await tester.tap(tab);
            await _pumpFrames(tester, 300);
            expect(tester.takeException(), isNull, reason: '${vp.label}: $key');
          }
        }
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'TimeCapsulesPage');
        }

        // 22. LoveBucketListPage（双栏顶线齐平）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          vaultStore: f.vaultStore,
          child: LoveBucketListPage(
            theme: f.theme,
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'LoveBucketListPage @ ${vp.label}: $errors',
        );
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'LoveBucketListPage');
        }

        // 23. LoveMilestonesPage（双栏顶线齐平）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: LoveMilestonesPage(
            libraryStore: f.libraryStore,
            interactionStore: f.interactionStore,
            ritualsStore: f.ritualsStore,
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'LoveMilestonesPage @ ${vp.label}: $errors',
        );
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'LoveMilestonesPage');
        }

        // 24. CoupleCoManageCenterPage（双栏顶线齐平）
        errors = await _pumpViewport(
          tester,
          vp: vp,
          child: CoupleCoManageCenterPage(
            store: f.coupleStore,
            theme: f.theme,
            albumId: f.album.albumId,
            albumTitle: f.album.title,
            candidatePhotoIds: f.album.photos.map((p) => p.id).toList(),
          ),
        );
        expect(
          errors,
          isEmpty,
          reason: 'CoupleCoManageCenterPage @ ${vp.label}: $errors',
        );
        if (_compactMatrix) {
          for (final name in ['sync', 'activity', 'triage', 'space']) {
            final tab = find.byKey(Key('co_manage_nav_$name'));
            expect(tab.hitTestable(), findsOneWidget, reason: '${vp.label}: $name');
            expect(tester.getSize(tab).height, greaterThanOrEqualTo(44));
            final text = find.descendant(of: tab, matching: find.byType(Text));
            expect(text, findsOneWidget);
            expect(MediaQuery.textScalerOf(tester.element(text)).scale(1), vp.textScale);
            await tester.tap(tab);
            await _pumpFrames(tester, 400);
            expect(tester.takeException(), isNull, reason: '${vp.label}: $name');
          }
        }
        if (spec.useLeftNavRail) {
          _assertSplitTopAligned(tester, vp, 'CoupleCoManageCenterPage');
        }
      }
      await _cleanupTree(tester);
    });
  });

  if (!_compactMatrix) {
  group('红线 5 · 图 1 EXIF 侧栏、图 3 主题贴底浮岛与深色空态居中、图 6 放映室零黑边与 844×390 空态护栏', () {
    testWidgets('图 1 看图器对开 EXIF 侧栏：embeddedSpreadMode=true、无手机拉手、时间行零截断', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const vp = _ViewportCase(
        label: '图1 平板横屏 1280×800',
        size: Size(1280, 800),
        padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
      );
      final errors = await _pumpViewport(
        tester,
        vp: vp,
        vaultStore: f.vaultStore,
        child: PhotoViewerPage(
          entries: f.entries,
          initialIndex: 1,
          interactionStore: f.interactionStore,
          libraryStore: f.libraryStore,
          ritualsStore: f.ritualsStore,
          thumbnailProviders: const <String, ImageProvider>{},
        ),
      );
      expect(errors, isEmpty);

      await tester.tap(find.byKey(const Key('viewer_spread_tab_exif')));
      await _pumpFrames(tester, 300);

      final exifWidget = tester.widget<ViewerExifDarkroomSheet>(
        find.byType(ViewerExifDarkroomSheet),
      );
      expect(exifWidget.embeddedSpreadMode, isTrue);

      final timeFinder = find.byKey(const Key('darkroom_taken_at_text'));
      final calibrateFinder = find.byKey(
        const Key('darkroom_calibrate_time_btn'),
      );
      expect(timeFinder, findsOneWidget);
      expect(calibrateFinder, findsOneWidget);
      // 时间文案与校准按钮不重叠，且时间包含完整 19:59
      expect(find.textContaining('19:59'), findsOneWidget);
      final timeRect = tester.getRect(timeFinder);
      final calRect = tester.getRect(calibrateFinder);
      expect(timeRect.right, lessThanOrEqualTo(calRect.left + 1.0));

      // 校验 EXIF 侧栏内不存在 36×3.5 手机顶部抓手横杠
      final containers = tester
          .widgetList<Container>(
            find.descendant(
              of: find.byType(ViewerExifDarkroomSheet),
              matching: find.byType(Container),
            ),
          )
          .where((c) {
            final box = c.constraints;
            return box != null &&
                box.minWidth == 36.0 &&
                box.minHeight == 3.5;
          });
      expect(containers, isEmpty);

      await _cleanupTree(tester);
    });

    testWidgets('图 3 平板贴底主题浮岛（6 卡全展、<=780dp、露出上方桌面）+ 深色空态垂直居中', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const vp = _ViewportCase(
        label: '图3 平板横屏 1280×800',
        size: Size(1280, 800),
        padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
      );

      // 1) 深色空态首页居中校验（告别旧版底部误留 104dp 顶偏 52dp）
      final emptyErrors = await _pumpViewport(
        tester,
        vp: vp,
        vaultStore: f.vaultStore,
        pack: GalleryThemePack.eveningCinema,
        child: HomeShellPage(
          libraryStore: f.emptyLibraryStore,
          interactionStore: f.interactionStore,
          ritualsStore: f.ritualsStore,
          coupleSpaceStore: f.coupleStore,
        ),
      );
      expect(emptyErrors, isEmpty);
      final createAlbumFinder = find.text('创建第一本相册');
      expect(createAlbumFinder, findsOneWidget);
      final ctaCenter = tester.getCenter(createAlbumFinder);
      // 空态卡重心应落在视口中段区域而非偏顶孤小
      expect(ctaCenter.dy, inInclusiveRange(300.0, 620.0));

      // 2) 平板贴底主题浮岛校验
      final triggerErrors = await _pumpViewport(
        tester,
        vp: vp,
        child: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: GestureDetector(
                key: const Key('open_palette_btn'),
                onTap: () => showThemePaletteSheet(
                  ctx,
                  libraryStore: f.libraryStore,
                  theme: f.theme,
                ),
                child: const Text('打开主题'),
              ),
            ),
          ),
        ),
      );
      expect(triggerErrors, isEmpty);

      await tester.tap(find.byKey(const Key('open_palette_btn')));
      await _pumpFrames(tester, 400);

      final surfaceFinder = find.byKey(
        const Key('gallery_modal_dialog_surface'),
      );
      expect(surfaceFinder, findsOneWidget);
      final surfaceRect = tester.getRect(surfaceFinder);
      expect(surfaceRect.width, lessThanOrEqualTo(780.5));
      // 贴底浮岛：底部紧邻安全区底缘、顶部留出上方画廊预览空间
      expect(surfaceRect.bottom, greaterThanOrEqualTo(vp.size.height - 60.0));
      expect(surfaceRect.top, greaterThanOrEqualTo(vp.size.height * 0.35));

      // 全部 6 套主题选项均在同一屏内完整展示
      for (final id in GalleryThemeId.values) {
        final optFinder = find.byKey(Key('theme_option_${id.storageValue}'));
        expect(optFinder, findsOneWidget);
        final r = tester.getRect(optFinder);
        expect(r.left, greaterThanOrEqualTo(surfaceRect.left - 1.0));
        expect(r.right, lessThanOrEqualTo(surfaceRect.right + 1.0));
      }

      await _cleanupTree(tester);
    });

    testWidgets('图 6 放映室彻底移除 _LetterboxBar 黑边、0 实时 Blur，且 844×390 空态零溢出', (
      tester,
    ) async {
      // 1) 源码静态校验彻底废除 _LetterboxBar
      final playerSrc = File(
        'lib${Platform.pathSeparator}pages${Platform.pathSeparator}memory_player_page.dart',
      ).readAsStringSync();
      expect(playerSrc, isNot(contains('_LetterboxBar')));

      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      // 2) 横屏 1280×800 播竖照：零溢出、0 ImageFiltered、0 BackdropFilter
      final portraitOnlyAlbum = AlbumModel(
        albumId: 'alb_port_theater',
        title: '竖照影院测试',
        date: '2026.12.04',
        subtitle: '左画框右诗签',
        coupleLabel: '林晚 & 陈屿',
        coverPhotoId: f.album.photos[1].id,
        closingLine: '光影长存',
        photos: <PhotoItem>[f.album.photos[1]],
      );
      final errors = await _pumpViewport(
        tester,
        vp: const _ViewportCase(
          label: '图6 横屏 1280×800',
          size: Size(1280, 800),
          padding: EdgeInsets.fromLTRB(0, 24, 0, 20),
        ),
        child: MemoryPlayerPage(
          album: portraitOnlyAlbum,
          store: f.interactionStore,
          libraryStore: f.libraryStore,
        ),
      );
      expect(errors, isEmpty);
      expect(find.byType(ImageFiltered), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);

      // 3) 844×390 极矮手机横屏渲染 GalleryEmptyState 零溢出
      final emptyErrors = await _pumpViewport(
        tester,
        vp: _kSevenLandscapeViewports.first,
        child: Scaffold(
          body: GalleryEmptyState(
            theme: f.theme,
            icon: Icons.photo_library_outlined,
            title: '这里还没有珍藏瞬间',
            subtitle: '在极矮手机横屏 844×390 下空态依然居中呼吸、可滚动且绝不产生任何像素溢出。',
            actionLabel: '立即添加照片',
            onAction: () {},
          ),
        ),
      );
      expect(emptyErrors, isEmpty);

      // 4) 真实 pump MemoryPlayerPage 空相册态（844×390）：零溢出且空态不启 120Hz Ticker / 常亮 / 音频
      final emptyAlbum = AlbumModel(
        albumId: 'alb_empty_theater_v112',
        title: '空相册影院测试',
        date: '2026.12.07',
        subtitle: '等待第一张照片',
        coupleLabel: '林晚 & 陈屿',
        coverPhotoId: '',
        closingLine: '光影长存',
        photos: const <PhotoItem>[],
      );
      final playerEmptyErrors = await _pumpViewport(
        tester,
        vp: _kSevenLandscapeViewports.first,
        child: MemoryPlayerPage(
          album: emptyAlbum,
          store: f.interactionStore,
          libraryStore: f.libraryStore,
        ),
      );
      expect(playerEmptyErrors, isEmpty);
      expect(find.text('返回画册'), findsOneWidget);
      // 若空态仍在 120Hz 永转 Ticker，pumpAndSettle 会直接抛出 timed out 异常
      await tester.pumpAndSettle(const Duration(milliseconds: 50));

      // 5) 非空 MemoryPlayerPage 切入后台暂停态后不空转且安全释放
      final pausedErrors = await _pumpViewport(
        tester,
        vp: const _ViewportCase(
          label: '图6 横屏暂停校验',
          size: Size(844, 390),
          padding: EdgeInsets.fromLTRB(44, 0, 44, 16),
        ),
        child: MemoryPlayerPage(
          album: portraitOnlyAlbum,
          store: f.interactionStore,
          libraryStore: f.libraryStore,
        ),
      );
      expect(pausedErrors, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(milliseconds: 200));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 120));

      await _cleanupTree(tester);
    });

    testWidgets('折叠屏展开横持 800×700 与 1.5x 大字回归：窗口语义准确且放映室/主题浮岛/空态零溢出', (
      tester,
    ) async {
      final f = await _buildFixture();
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        _disposeFixture(f);
      });

      const foldLandscapeSpec = Size(800, 700);
      final spec = AppWindowSpec.fromSize(foldLandscapeSpec);
      expect(spec.isTabletDevice, isTrue);
      expect(spec.isPhoneLayout, isFalse);

      const foldLargeTextVp = _ViewportCase(
        label: '折叠屏展开横持 800×700 @1.5x',
        size: foldLandscapeSpec,
        padding: EdgeInsets.fromLTRB(0, 24, 0, 16),
        textScale: 1.5,
      );

      // 1) 放映室（有照态）在 800×700 @1.5x 零溢出
      final playerErrors = await _pumpViewport(
        tester,
        vp: foldLargeTextVp,
        child: MemoryPlayerPage(
          album: f.album,
          store: f.interactionStore,
          libraryStore: f.libraryStore,
        ),
      );
      expect(playerErrors, isEmpty);

      // 2) 放映室空态在 800×700 @1.5x 零溢出且不空转
      final emptyAlbum = AlbumModel(
        albumId: 'alb_empty_fold_800',
        title: '折叠屏空态测试',
        date: '2026.12.07',
        subtitle: '等待第一张照片',
        coupleLabel: '林晚 & 陈屿',
        coverPhotoId: '',
        closingLine: '光影长存',
        photos: const <PhotoItem>[],
      );
      final emptyPlayerErrors = await _pumpViewport(
        tester,
        vp: foldLargeTextVp,
        child: MemoryPlayerPage(
          album: emptyAlbum,
          store: f.interactionStore,
          libraryStore: f.libraryStore,
        ),
      );
      expect(emptyPlayerErrors, isEmpty);
      await tester.pumpAndSettle(const Duration(milliseconds: 50));

      // 3) 主题调色浮岛在 800×700 @1.5x 大字下自动回退横滑防截断且零溢出
      final paletteErrors = await _pumpViewport(
        tester,
        vp: foldLargeTextVp,
        child: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: GestureDetector(
                key: const Key('open_palette_fold_btn'),
                onTap: () => showThemePaletteSheet(
                  context,
                  libraryStore: f.libraryStore,
                  theme: f.theme,
                ),
                child: const Text('打开主题'),
              ),
            ),
          ),
        ),
      );
      expect(paletteErrors, isEmpty);
      await tester.tap(find.byKey(const Key('open_palette_fold_btn')));
      await _pumpFrames(tester, 350);
      expect(
        find.byKey(const Key('gallery_modal_dialog_surface')),
        findsOneWidget,
      );

      await _cleanupTree(tester);
    });
  });
  }
}
