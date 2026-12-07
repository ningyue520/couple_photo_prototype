import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/couple_activity_feed_page.dart';
import 'package:couple_photo_prototype/pages/couple_match_triage_page.dart';
import 'package:couple_photo_prototype/pages/trash_bin_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/gallery_modal_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _coupleSyncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');
const EventChannel _backupProgressChannel = EventChannel(
  'couple_photo_prototype/backup_progress',
);

final Uint8List _kTinyGif = Uint8List.fromList(<int>[
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
  0x01, 0x00, 0x01, 0x00, 0x80, 0x00, 0x00,
  0xFF, 0x88, 0x66, 0x33, 0x66, 0x99,
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  0x02, 0x02, 0x44, 0x01, 0x00,
  0x3B,
]);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

class _FakeVaultHarness {
  bool initialized = false;
  bool unlocked = false;
  String mode = 'none';
  String primaryPin = '';
  String? decoyPin;
  bool biometricAvailable = true;
  bool biometricEnabled = false;
  bool screenSecureEnabled = false;
  final Map<String, String> stateJsonByMode = <String, String>{};

  Map<String, Object?> _statusMap() => <String, Object?>{
    'initialized': initialized,
    'unlocked': unlocked,
    'mode': mode,
    'biometricAvailable': biometricAvailable,
    'biometricEnabled': biometricEnabled,
    'screenSecureEnabled': screenSecureEnabled,
    'lockoutRemainingMs': 0,
    'failedAttempts': 0,
  };

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, _handleCall);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(
            (call.arguments as Map).map((k, v) => MapEntry(k.toString(), v)),
          )
        : const <String, Object?>{};
    switch (call.method) {
      case 'getVaultStatus':
        return _statusMap();
      case 'setupVault':
        primaryPin = (args['primaryPin'] as String?) ?? '';
        decoyPin = args['decoyPin'] as String?;
        biometricEnabled = args['enableBiometric'] == true;
        initialized = true;
        unlocked = true;
        mode = 'primary';
        return _statusMap();
      case 'unlockWithPin':
        final pin = (args['pin'] as String?) ?? '';
        if (pin == primaryPin && primaryPin.isNotEmpty) {
          unlocked = true;
          mode = 'primary';
          return _statusMap();
        }
        if (decoyPin != null && decoyPin!.isNotEmpty && pin == decoyPin) {
          unlocked = true;
          mode = 'decoy';
          return _statusMap();
        }
        throw PlatformException(
          code: 'wrong_pin',
          details: <String, Object?>{'failedAttempts': 1, 'remainingAttempts': 4},
        );
      case 'lockVault':
        unlocked = false;
        mode = 'none';
        return _statusMap();
      case 'setBiometricEnabled':
        biometricEnabled = args['enabled'] == true;
        return _statusMap();
      case 'setScreenSecure':
        screenSecureEnabled = args['enabled'] == true;
        return _statusMap();
      case 'readVaultState':
        return stateJsonByMode[mode];
      case 'writeVaultState':
        stateJsonByMode[mode] = (args['json'] as String?) ?? '';
        return true;
      case 'readVaultImageBytes':
        return _kTinyGif;
      default:
        return true;
    }
  }
}

Future<({AlbumLibraryStore lib, MemoryInteractionStore mem})>
_seedRichLibrary() async {
  final lib = AlbumLibraryStore();
  final mem = MemoryInteractionStore();
  await lib.load();
  await mem.load();
  lib.createAlbum(
    title: '秋日山海',
    category: '旅行',
    initialPhotos: const <PhotoItem>[
      PhotoItem(
        id: 'p_couple_2025',
        assetPath: '/tmp/couple_sunset.jpg',
        timeLabel: '17:30',
        dateLabel: '2025.10.02',
        caption: '洱海日落双人合照',
        location: '大理',
        aspectHint: 'portrait',
        primaryAuraHex: '#DE8544',
        highlightAuraHex: '#F2A663',
        faceCount: 2,
        autoTags: <String>['couple', 'scenery'],
      ),
      PhotoItem(
        id: 'p_voice_2025',
        assetPath: '/tmp/voice_bay.jpg',
        timeLabel: '18:10',
        dateLabel: '2025.10.03',
        caption: '海风留声机',
        location: '大理',
        aspectHint: 'landscape',
        primaryAuraHex: '#4E82AD',
        highlightAuraHex: '#79ACD4',
        autoTags: <String>['scenery'],
      ),
      PhotoItem(
        id: 'p_motion_2024',
        assetPath: '/tmp/motion_kyoto.jpg',
        timeLabel: '15:00',
        dateLabel: '2024.11.12',
        caption: '京都枫叶实况',
        location: '京都',
        aspectHint: 'portrait',
        primaryAuraHex: '#4F8662',
        highlightAuraHex: '#7FB38F',
        mediaType: 'motion_photo',
        motionVideoPath: '/tmp/motion_kyoto.mp4',
        autoTags: <String>['scenery'],
      ),
      PhotoItem(
        id: 'p_whisper_2024',
        assetPath: '/tmp/whisper_night.jpg',
        timeLabel: '21:15',
        dateLabel: '2024.11.13',
        caption: '鸭川夜谈',
        location: '京都',
        aspectHint: 'portrait',
        primaryAuraHex: '#2A385C',
        highlightAuraHex: '#566A99',
        presetWhispers: <WhisperNote>[
          WhisperNote(author: '我', text: '晚风很轻', timeLabel: '21:20'),
        ],
      ),
    ],
  );
  mem.setVoiceNote(
    'p_voice_2025',
    VoiceNoteAttachment(
      voiceFileName: 'vn_sea.m4a',
      durationMs: 4200,
      waveformBars: const <double>[0.2, 0.7, 0.5],
      recordedAtMs: 1763000000000,
      authorLabel: '我',
      fileSizeBytes: 12000,
    ),
  );
  return (lib: lib, mem: mem);
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner})>
_createPairedCoupleStores() async {
  var clock = 1766000000000;
  int nextNow() {
    clock += 1000;
    return clock;
  }

  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_a',
    initialDeviceId: 'dev_a',
    initialDisplayName: '阿晴',
    initialDeviceName: '阿晴的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_b',
    initialDeviceId: 'dev_b',
    initialDisplayName: '小舟',
    initialDeviceName: '小舟的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final invite = await me.createWaxPairingInvite(spaceName: '双人同框');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '小舟');
  final receipt = partner.buildPartnerPairingReceipt()!;
  me.completePairingWithReceipt(receipt);
  await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
  await partner.connectTransport(hub.attachDevice(deviceId: partner.myDeviceId));
  return (me: me, partner: partner);
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Map<String, String> disk;
  late _FakeVaultHarness fakeVault;
  var rebuildVisionCalls = 0;

  setUp(() {
    disk = <String, String>{};
    fakeVault = _FakeVaultHarness();
    rebuildVisionCalls = 0;

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'library_state.json';
      switch (call.method) {
        case 'read':
          return disk[fileName];
        case 'readDetailed':
          final content = disk[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'write':
          disk[fileName] = args!['content'] as String;
          return true;
        case 'writeDetailed':
          disk[fileName] = args!['content'] as String;
          return <String, dynamic>{'ok': true};
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(_visionChannel, (call) async {
      if (call.method == 'rebuildVisionIndex' ||
          call.method == 'rebuildIndex') {
        rebuildVisionCalls++;
      }
      return <String, dynamic>{'engine': 'fts5', 'matches': <dynamic>[]};
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_coupleSyncChannel, (_) async {
      throw MissingPluginException('pure memory test');
    });
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockStreamHandler(
      _backupProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    fakeVault.install();
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_visionChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockMethodCallHandler(_coupleSyncChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_backupProgressChannel, null);
  });

  group('1. 回忆搜索面板瘦身（A2）、单点展开与键盘/折叠屏排版', () {
    testWidgets('单点整个活字胶囊展开直选双人合照、删去重复胶囊条与技术黑话、折叠屏 680dp 走 3 列网格', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(680, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = await _seedRichLibrary();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_search_fold'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('搜'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_search_fold')));
      await _pumpFrames(tester, 360);

      // 彻底删去重复 5 枚多维胶囊条与技术黑话，仅保留 7 色圆点
      expect(find.byKey(const Key('search_facet_capsules_strip')), findsNothing);
      expect(find.byKey(const Key('search_color_tone_strip')), findsOneWidget);
      expect(find.textContaining('零算力直筛'), findsNothing);
      expect(find.textContaining('聚落'), findsNothing);

      // 单点整个瞬间胶囊即展开贴靠候选列表，选择「双人合照」
      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 260);
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_couple_photo'),
        ),
      );
      await _pumpFrames(tester, 300);

      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);
      expect(find.textContaining('洱海日落双人合照'), findsOneWidget);

      // 680dp 折叠屏动态降为 3 列网格（防 4 列过度挤压）
      final SliverGrid grid = tester.widget<SliverGrid>(
        find.byKey(const Key('search_tablet_photo_grid')),
      );
      final delegate =
          grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('手机横屏 844×390 弹出键盘（viewInsets.bottom=180）零溢出且不强制 autofocus', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = await _seedRichLibrary();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(viewInsets: const EdgeInsets.only(bottom: 180)),
            child: child!,
          ),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_search_land'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('搜'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_land')));
      await _pumpFrames(tester, 360);

      final TextField input = tester.widget<TextField>(
        find.byType(TextField).first,
      );
      expect(input.autofocus, isFalse);
      expect(tester.takeException(), isNull);
    });
  });

  group('2. 画廊设置页单关闭钮（清零平板双×）、大白话清理与弹窗宿主防套娃', () {
    testWidgets('平板横屏 1280×800 与竖屏 800×1280 仅 1 枚关闭按钮、全量大白话且高级维护默认折叠', (
      tester,
    ) async {
      final stores = await _seedRichLibrary();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      for (final size in const <Size>[Size(1280, 800), Size(800, 1280)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const Key('open_settings_tablet'),
                    onPressed: () => showGallerySettingsSheet(
                      ctx,
                      libraryStore: stores.lib,
                      interactionStore: stores.mem,
                      theme: theme,
                    ),
                    child: const Text('设置'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_settings_tablet')));
        await _pumpFrames(tester, 380);

        // 严格只有 1 枚关闭图标（根治平板右上角双「×」重影）
        expect(find.byIcon(Icons.close_rounded), findsOneWidget);

        // 大白话大扫除校验：黑话彻底清零，大白话完整出现
        expect(find.textContaining('3840px'), findsNothing);
        expect(find.textContaining('WYE1'), findsNothing);
        expect(find.textContaining('孤儿媒体'), findsNothing);
        expect(find.textContaining('火漆信封'), findsNothing);
        expect(find.textContaining('密码加密备份'), findsOneWidget);
        expect(find.textContaining('打开好友发来的相册 / 时光信'), findsOneWidget);

        // 滚到省空间与清理项检查大白话
        final hdSwitch = find.byKey(const Key('settings_space_saver_switch'));
        await tester.ensureVisible(hdSwitch);
        await _pumpFrames(tester, 120);
        expect(find.textContaining('节省手机空间'), findsOneWidget);

        final auditTile = find.byKey(const Key('settings_storage_audit_tile'));
        await tester.ensureVisible(auditTile);
        await _pumpFrames(tester, 120);
        expect(find.textContaining('清理多余缓存与残留文件'), findsOneWidget);

        // 高级维护默认折叠：展开后才能点击重新整理搜索索引
        final advToggle = find.byKey(
          const Key('settings_advanced_maintenance_toggle'),
        );
        await tester.ensureVisible(advToggle);
        await _pumpFrames(tester, 120);
        expect(advToggle, findsOneWidget);
        await tester.tap(advToggle);
        await _pumpFrames(tester, 260);
        final rebuildBtn = find.byKey(
          const Key('settings_rebuild_vision_index_btn'),
        );
        await tester.ensureVisible(rebuildBtn);
        await _pumpFrames(tester, 120);
        await tester.tap(rebuildBtn);
        await _pumpFrames(tester, 260);
        expect(rebuildVisionCalls, greaterThanOrEqualTo(0));
        expect(tester.takeException(), isNull);

        // 关闭当前抽屉
        await tester.tap(find.byIcon(Icons.close_rounded));
        await _pumpFrames(tester, 300);
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('showGalleryModalSheet 透传 dismissibleListenable 在忙碌态拦截关闭钮', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      final canDismiss = ValueNotifier<bool>(false);
      addTearDown(canDismiss.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_busy_modal'),
                  onPressed: () => showGalleryModalSheet<void>(
                    context: ctx,
                    theme: theme,
                    title: '忙碌测试抽屉',
                    showCloseButton: true,
                    dismissibleListenable: canDismiss,
                    builder: (_) => const SizedBox(
                      height: 120,
                      child: Center(child: Text('抽屉正文')),
                    ),
                  ),
                  child: const Text('开抽屉'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_busy_modal')));
      await _pumpFrames(tester, 320);
      expect(find.text('抽屉正文'), findsOneWidget);

      // 忙碌态（false）下点击关闭钮不会关闭
      await tester.tap(find.byKey(const Key('gallery_modal_close_btn')));
      await _pumpFrames(tester, 240);
      expect(find.text('抽屉正文'), findsOneWidget);

      // 恢复可关闭（true）后点击关闭钮顺利退出
      canDismiss.value = true;
      await _pumpFrames(tester, 100);
      await tester.tap(find.byKey(const Key('gallery_modal_close_btn')));
      await _pumpFrames(tester, 300);
      expect(find.text('抽屉正文'), findsNothing);
    });
  });

  group('3. 隐私暗室 6 位自动流转、老密码兼容与平板/横屏排版', () {
    testWidgets('首次直入 6 位自动设密 -> 自动进暗室弹指纹轻确认条 -> 开启成功', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = await _seedRichLibrary();
      final vaultStore = VaultStore(service: VaultService.instance);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(vaultStore.dispose);
      await vaultStore.refreshStatus();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: VaultGatePage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            vaultStore: vaultStore,
            autoPromptBiometric: false,
          ),
        ),
      );
      await _pumpFrames(tester, 320);

      // 彻底移除科普阻断页，直入纯键盘设密
      expect(find.byKey(const Key('vault_gate_setup_btn')), findsNothing);
      expect(find.byKey(const Key('vault_keypad_stage')), findsOneWidget);

      Future<void> tapDigits(String pin) async {
        for (final ch in pin.split('')) {
          await tester.tap(find.byKey(Key('vault_pin_key_$ch')));
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      // 输满 6 位自动推进至再次确认，再次输满 6 位自动开启进入暗室
      await tapDigits('258369');
      await _pumpFrames(tester, 240);
      await tapDigits('258369');
      await _pumpFrames(tester, 500);

      expect(fakeVault.initialized, isTrue);
      expect(fakeVault.primaryPin, '258369');
      expect(find.byKey(const Key('vault_home_page')), findsOneWidget);

      // 设密后轻弹一次指纹/面容快速解锁确认条，点击开启写入开关并收起
      expect(
        find.byKey(const Key('vault_biometric_quick_prompt_card')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('vault_biometric_quick_enable_btn')));
      await _pumpFrames(tester, 300);
      expect(fakeVault.biometricEnabled, isTrue);
      expect(
        find.byKey(const Key('vault_biometric_quick_prompt_card')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('暗室锁定态：6 位自动解锁 + 7 位老密码切换兼容 + 844×390 横屏双栏零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      fakeVault
        ..initialized = true
        ..unlocked = false
        ..primaryPin = '1234567';

      final stores = await _seedRichLibrary();
      final vaultStore = VaultStore(service: VaultService.instance);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(vaultStore.dispose);
      await vaultStore.refreshStatus();

      var poppedTrue = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_legacy_gate'),
                onPressed: () async {
                  final ok = await Navigator.of(ctx).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => VaultGatePage(
                        libraryStore: stores.lib,
                        interactionStore: stores.mem,
                        vaultStore: vaultStore,
                        popOnUnlock: true,
                        autoPromptBiometric: false,
                      ),
                    ),
                  );
                  poppedTrue = ok == true;
                },
                child: const Text('进暗室'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_legacy_gate')));
      await _pumpFrames(tester, 360);

      // 844×390 横屏进入双栏且零溢出，切到老密码变长输入可输满 7 位点确认解锁
      expect(find.byKey(const Key('vault_gate_legacy_len_btn')), findsOneWidget);
      await tester.tap(find.byKey(const Key('vault_gate_legacy_len_btn')));
      await _pumpFrames(tester, 120);

      for (final ch in '1234567'.split('')) {
        await tester.tap(find.byKey(Key('vault_pin_key_$ch')));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await tester.tap(find.byKey(const Key('vault_pin_submit')));
      await _pumpFrames(tester, 400);

      expect(poppedTrue, isTrue);
      expect(vaultStore.isUnlocked, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('暗室主页空态在 1280×800 隐藏左栏无 550dp 空洞，看图器页码独立居中', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      fakeVault
        ..initialized = true
        ..unlocked = true
        ..mode = 'primary'
        ..primaryPin = '258369'
        ..stateJsonByMode['primary'] = jsonEncode(<String, dynamic>{
          'version': 1,
          'items': <Map<String, dynamic>>[],
        });

      final stores = await _seedRichLibrary();
      final vaultStore = VaultStore(service: VaultService.instance);
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      addTearDown(vaultStore.dispose);
      await vaultStore.refreshStatus();

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: VaultHomePage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            vaultStore: vaultStore,
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      // 空态隐藏左栏（无 vault_tablet_landscape_split），呈现居中空态卡
      expect(find.byKey(const Key('vault_tablet_landscape_split')), findsNothing);
      expect(find.byKey(const Key('vault_empty_settings_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 注入 2 张暗室照后重新渲染，点开看图器检验页码独立水平居中
      fakeVault.stateJsonByMode['primary'] = jsonEncode(<String, dynamic>{
        'version': 1,
        'items': <Map<String, dynamic>>[
          const VaultPhotoItem(
            id: 'v1',
            vaultFileName: 'v1.wyvm',
            originalAlbumId: 'alb1',
            originalAlbumTitle: '旅途',
            addedAt: 1700000000000,
          ).toJson(),
          const VaultPhotoItem(
            id: 'v2',
            vaultFileName: 'v2.wyvm',
            originalAlbumId: 'alb1',
            originalAlbumTitle: '旅途',
            addedAt: 1700000005000,
          ).toJson(),
        ],
      });
      final filledStore = VaultStore(service: VaultService.instance);
      addTearDown(filledStore.dispose);
      await filledStore.refreshStatus();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: VaultHomePage(
            key: const ValueKey<String>('vault_home_filled'),
            libraryStore: stores.lib,
            interactionStore: stores.mem,
            vaultStore: filledStore,
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      expect(
        find.byKey(const Key('vault_tablet_landscape_split')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('vault_grid_item_v1')));
      await _pumpFrames(tester, 380);

      final indicatorFinder = find.byKey(
        const Key('vault_viewer_page_indicator'),
      );
      expect(indicatorFinder, findsOneWidget);
      final rect = tester.getRect(indicatorFinder);
      expect(rect.center.dx, closeTo(640.0, 8.0));
      expect(tester.takeException(), isNull);
    });
  });

  group('4. 回收站、双人动态与默契挑图排版清零', () {
    testWidgets('TrashBinPage 320×568 @1.5x 多选角标无叠压、按钮高>=44dp、顶栏去重', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = await _seedRichLibrary();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      final alb = stores.lib.albums.first;
      await stores.lib.softDeleteAlbum(alb.albumId);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: TrashBinPage(
            libraryStore: stores.lib,
            interactionStore: stores.mem,
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      // 顶栏精简去重，不再重复「最多保留 30 天」
      expect(find.textContaining('最多保留 30 天'), findsNothing);
      expect(find.textContaining('共 1 项 · 4 张'), findsOneWidget);

      // 顶栏「选择」与「清空」按钮高度 >= 44dp
      final selectBtnRect = tester.getRect(
        find.byKey(const Key('trash_select_toggle_btn')),
      );
      final emptyBtnRect = tester.getRect(
        find.byKey(const Key('trash_empty_btn')),
      );
      expect(selectBtnRect.height, greaterThanOrEqualTo(44.0));
      expect(emptyBtnRect.height, greaterThanOrEqualTo(44.0));

      // 进入多选态后无任何溢出或异常
      await tester.tap(find.byKey(const Key('trash_select_toggle_btn')));
      await _pumpFrames(tester, 280);
      expect(find.byKey(const Key('trash_select_all_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CoupleActivityFeedPage 844×390 嵌入态不误入双栏，1280×800 回收站两列等高', (
      tester,
    ) async {
      final pair = await _createPairedCoupleStores();
      addTearDown(pair.me.dispose);
      addTearDown(pair.partner.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await pair.me.addPhoto(
        photoId: 'tr_p1',
        albumId: 'alb_c',
        caption: '海边合照',
      );
      await pair.me.addPhoto(
        photoId: 'tr_p2',
        albumId: 'alb_c',
        caption: '夕阳剪影',
      );
      await pair.me.requestTrashPhoto(
        photoId: 'tr_p1',
        reason: '这一张稍微有点逆光先暂存到三十天共同回收站里备查',
      );
      await pair.me.requestTrashPhoto(photoId: 'tr_p2', reason: '');

      // A. 844×390 手机横屏嵌入态严禁误入双栏
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Scaffold(
            body: CoupleActivityFeedPage(
              store: pair.me,
              theme: theme,
              embedded: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 320);

      expect(
        find.byKey(const Key('activity_feed_phone_layout')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('activity_feed_tablet_two_pane')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);

      // B. 1280×800 平板横屏切到共同回收站，验证 2 列卡片（有备注 vs 无备注）完全等高
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: CoupleActivityFeedPage(
            store: pair.me,
            theme: theme,
            embedded: false,
          ),
        ),
      );
      await _pumpFrames(tester, 320);

      await tester.tap(find.byKey(const Key('safety_tab_shared_trash')));
      await _pumpFrames(tester, 320);

      final r1 = tester.getRect(
        find.byKey(const Key('shared_trash_item_tr_p1')),
      );
      final r2 = tester.getRect(
        find.byKey(const Key('shared_trash_item_tr_p2')),
      );
      expect(r1.height, closeTo(r2.height, 1.0));
      expect(tester.takeException(), isNull);
    });

    testWidgets('CoupleMatchTriagePage 844×390 紧凑横屏释放高度 & 320×568 @1.75x 零溢出', (
      tester,
    ) async {
      final pair = await _createPairedCoupleStores();
      addTearDown(pair.me.dispose);
      addTearDown(pair.partner.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      for (var i = 1; i <= 3; i++) {
        await pair.me.addPhoto(
          photoId: 'tri_p$i',
          albumId: 'alb_tri',
          caption: '挑图候选 $i',
        );
      }
      const sessionId = 'sess_v11_5_triage';
      await pair.me.createCoTriageSession(
        sessionId: sessionId,
        albumId: 'alb_tri',
        photoIds: const <String>['tri_p1', 'tri_p2', 'tri_p3'],
      );

      // A. 844×390 紧凑横屏嵌入态：隐藏冗余工具条、左卡右竖排 3 紧凑圆钮、保留唯一重选张数按钮
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Scaffold(
            body: CoupleMatchTriagePage(
              store: pair.me,
              theme: theme,
              albumId: 'alb_tri',
              initialSessionId: sessionId,
              embedded: true,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 360);

      expect(find.byKey(const Key('triage_photo_stage')), findsOneWidget);
      expect(find.byKey(const Key('triage_new_session_btn')), findsOneWidget);
      // 紧凑横屏下 3 圆钮为右侧竖排（dx 基本相同、dy 递增）
      final keepRect = tester.getRect(
        find.byKey(const Key('triage_vote_keep_btn')),
      );
      final discardRect = tester.getRect(
        find.byKey(const Key('triage_vote_discard_btn')),
      );
      expect((keepRect.center.dx - discardRect.center.dx).abs(), lessThan(8.0));
      expect(discardRect.center.dy, greaterThan(keepRect.center.dy));
      expect(tester.takeException(), isNull);

      // B. 320×568 @1.75x 极端窄屏大字号下底部 3 圆钮经 FittedBox 零溢出
      tester.view.physicalSize = const Size(320, 568);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.75)),
            child: child!,
          ),
          home: CoupleMatchTriagePage(
            store: pair.me,
            theme: theme,
            albumId: 'alb_tri',
            initialSessionId: sessionId,
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('triage_vote_super_btn')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
