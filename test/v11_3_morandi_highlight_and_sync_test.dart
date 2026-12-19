import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/text_highlight_span.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/love_milestones_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/viewer/viewer_postcard_back.dart';
import 'package:couple_photo_prototype/pages/wax_envelope_unseal_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/morandi_highlight_text.dart';
import 'package:couple_photo_prototype/widgets/stacked_metadata_pills.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_reveal_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'helpers/mock_sync_transport.dart';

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
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const EventChannel _syncEventChannel = EventChannel(
  'couple_photo_prototype/couple_sync_events',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _envelopeChannel = MethodChannel(
  'couple_photo_prototype/envelope',
);
const MethodChannel _qrChannel = MethodChannel(
  'couple_photo_prototype/qr_scanner',
);
const EventChannel _qrEventChannel = EventChannel(
  'couple_photo_prototype/qr_scanner_events',
);
const EventChannel _tiltChannel = EventChannel(
  'couple_photo_prototype/tilt_sensor',
);
const EventChannel _tiltLegacyChannel = EventChannel(
  'couple_photo_prototype/tilt',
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

class _MemoryStorageEnv {
  final Map<String, String> files = <String, String>{};
  int saveGalleryCalls = 0;

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments is Map
          ? Map<Object?, Object?>.from(call.arguments as Map)
          : const <Object?, Object?>{};
      final fileName = (args['fileName'] as String?) ?? 'memories_state.json';
      switch (call.method) {
        case 'read':
          return files[fileName];
        case 'readDetailed':
          final content = files[fileName];
          return <String, Object?>{
            'ok': true,
            'exists': content != null,
            'content': ?content,
            'recoveredFromBackup': false,
          };
        case 'write':
          files[fileName] = (args['content'] as String?) ?? '';
          return true;
        case 'writeDetailed':
          files[fileName] = (args['content'] as String?) ?? '';
          return <String, Object?>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
      if (call.method == 'saveFileToGallery') {
        saveGalleryCalls += 1;
        return <String, Object?>{'ok': true, 'label': '测试相册'};
      }
      if (call.method == 'shareFile') {
        return <String, Object?>{'ok': true};
      }
      return null;
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
      if (call.method == 'hasPermission') return false;
      if (call.method == 'getAlbums') return <Object?>[];
      return null;
    });
    messenger.setMockMethodCallHandler(_vaultChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_envelopeChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_qrChannel, (_) async => null);
    messenger.setMockStreamHandler(
      _qrEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockMethodCallHandler(
      _syncChannel,
      (_) async => throw MissingPluginException('test memory sync fallback'),
    );
    messenger.setMockStreamHandler(
      _syncEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
    messenger.setMockStreamHandler(
      _tiltLegacyChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
  }

  void uninstall() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in <MethodChannel>[
      _storageChannel,
      _mediaChannel,
      _hapticsChannel,
      _soundChannel,
      _ritualsChannel,
      _systemUxChannel,
      _wakelockChannel,
      _localGalleryChannel,
      _vaultChannel,
      _envelopeChannel,
      _qrChannel,
      _syncChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    messenger.setMockStreamHandler(_syncEventChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_tiltLegacyChannel, null);
    messenger.setMockStreamHandler(_qrEventChannel, null);
  }
}

Future<ExtractedPhotoPalette> _stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#233042',
      secondaryHex: '#2D2537',
      highlightHex: '#C5D5E8',
      isLight: false,
    );

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 260]) async {
  const stepMs = 45;
  final steps = (totalMs / stepMs).ceil();
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: stepMs));
  }
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedStores({int baseNowMs = 1765000000000}) async {
  var clock = baseNowMs;
  int nextNow() => clock += 1000;

  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_hl_me',
    initialDeviceId: 'dev_hl_me',
    initialDisplayName: '林深',
    initialDeviceName: '林深的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_hl_ta',
    initialDeviceId: 'dev_hl_ta',
    initialDisplayName: '阿柠',
    initialDeviceName: '阿柠的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );
  final invite = await me.createWaxPairingInvite(spaceName: '山海手账');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '阿柠');
  me.completePairingWithReceipt(partner.buildPartnerPairingReceipt()!);
  await me.connectTransport(hub.attachDevice(deviceId: me.myDeviceId));
  await partner.connectTransport(hub.attachDevice(deviceId: partner.myDeviceId));
  return (me: me, partner: partner, hub: hub);
}

void _assertNoErrors(List<FlutterErrorDetails> errors, String label) {
  expect(
    errors,
    isEmpty,
    reason:
        '$label 出现未预期错误或溢出:\n${errors.map((e) => e.exceptionAsString()).join('\n---\n')}',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MemoryStorageEnv env;
  late Directory tempDir;
  late String tinyImgPath;

  setUp(() {
    GlassToast.dismiss();
    env = _MemoryStorageEnv()..install();
    tempDir = Directory.systemTemp.createTempSync('v11_3_highlight_sync_');
    final file = File('${tempDir.path}${Platform.pathSeparator}hl_demo.png');
    file.writeAsBytesSync(_kTinyPng, flush: true);
    tinyImgPath = file.path;
  });

  tearDown(() {
    GlassToast.dismiss();
    env.uninstall();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('1. TextHighlightSpan 核心模型、老 JSON 向下兼容与持久化重启恢复', () {
    test('splitSemanticClauses 正确切分中英文标点，不切碎日期/版本号，无标点单句兜底', () {
      final clauses = TextHighlightSpan.splitSemanticClauses(
        '2026.06.15 在洱海看日出，微风吹过 v11.3 的书页！今晚还要一起散步。',
      );
      expect(clauses.length, 3);
      expect(clauses[0].text, '2026.06.15 在洱海看日出');
      expect(clauses[1].text, '微风吹过 v11.3 的书页');
      expect(clauses[2].text, '今晚还要一起散步');

      final single = TextHighlightSpan.splitSemanticClauses('没有标点的一整句话');
      expect(single.length, 1);
      expect(single.first.text, '没有标点的一整句话');
      expect(single.first.start, 0);
      expect(single.first.end, '没有标点的一整句话'.length);
    });

    test('normalize / applyRange 严守越界钳制、去重叠、同色合并、清除与 32 段上限', () {
      // 越界与非法色板过滤 + 重叠按 updatedAtMs 晚者胜
      final normalized = TextHighlightSpan.normalize(
        const <TextHighlightSpan>[
          TextHighlightSpan(
            start: -5,
            end: 8,
            colorId: 'dried_rose',
            updatedAtMs: 100,
          ),
          TextHighlightSpan(
            start: 4,
            end: 15,
            colorId: 'amber_wheat',
            updatedAtMs: 200,
          ),
          TextHighlightSpan(
            start: 0,
            end: 5,
            colorId: 'invalid_neon_color',
            updatedAtMs: 300,
          ),
        ],
        12,
      );
      expect(normalized.length, 2);
      expect(normalized[0].start, 0);
      expect(normalized[0].end, 4);
      expect(normalized[0].colorId, 'dried_rose');
      expect(normalized[1].start, 4);
      expect(normalized[1].end, 12);
      expect(normalized[1].colorId, 'amber_wheat');

      // applyRange 清除中段 [2, 6)
      final cleared = TextHighlightSpan.applyRange(
        normalized,
        start: 2,
        end: 6,
        textLength: 12,
        colorId: null,
      );
      expect(cleared.length, 2);
      expect((cleared[0].start, cleared[0].end), (0, 2));
      expect((cleared[1].start, cleared[1].end), (6, 12));

      // 超过 32 段限额截断防载荷膨胀
      final huge = List<TextHighlightSpan>.generate(
        50,
        (i) => TextHighlightSpan(
          start: i * 2,
          end: i * 2 + 1,
          colorId: i.isEven ? 'dried_rose' : 'mist_pine',
          updatedAtMs: i + 1,
        ),
      );
      final capped = TextHighlightSpan.normalize(huge, 200);
      expect(capped.length, TextHighlightSpan.maxSpansPerEntry);
    });

    test('老 JSON 缺失 highlights 字段 100% 向下兼容，新高亮持久化并在重启后完整恢复', () async {
      // 1) 模型级老 JSON 兼容（缺 highlights 与 highlightsUpdatedAtMs）
      final legacyWhisper = WhisperNote.fromJson(const <String, dynamic>{
        'author': '林深',
        'text': '老版本悄悄话没有 highlights 字段',
        'timeLabel': '2025.05.01',
        'isUserCreated': true,
      });
      expect(legacyWhisper.highlights, isEmpty);
      expect(legacyWhisper.toJson().containsKey('highlights'), isFalse);

      final legacyCapsule = TimeCapsuleEntry.fromJson(const <String, dynamic>{
        'id': 'cap_legacy_1',
        'title': '老胶囊信',
        'body': '第一行回忆\n第二行约定',
        'senderLabel': '阿柠',
        'sealStyle': 'crimsonWax',
        'createdAtMs': 1700000000000,
        'unlockAtMs': 1700000001000,
        'status': 'opened',
      })!;
      expect(legacyCapsule.highlights, isEmpty);
      expect(legacyCapsule.toJson().containsKey('highlights'), isFalse);

      final legacyDiary = ExchangeDiaryEntry.fromJson(const <String, dynamic>{
        'entryId': 'd_legacy_1',
        'photoId': 'p_1',
        'authorMemberId': 'mem_a',
        'authorDeviceId': 'dev_a',
        'createdAtMs': 1700000000000,
        'text': '老交换日记没有高亮字段',
      });
      expect(legacyDiary.highlights, isEmpty);
      expect(legacyDiary.highlightsUpdatedAtMs, 0);
      expect(legacyDiary.toJson().containsKey('highlights'), isFalse);

      // 2) MemoryInteractionStore 悄悄话高亮（用户 + 预设）落盘 & 冷启恢复
      final presetNote = const WhisperNote(
        author: '预设手记',
        text: '清晨的海风很轻，晚霞也很温柔。',
        timeLabel: '08:30',
        isUserCreated: false,
      );
      final interaction1 = MemoryInteractionStore(useDetailedStorage: false);
      await interaction1.load();
      interaction1.addWhisper(
        photoId: 'p_persist',
        author: '林深',
        text: '一起听雨，一起煮茶。',
      );
      final userNote = interaction1.userWhispersFor('p_persist').first;

      const userSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 4,
          colorId: 'dried_rose',
          updatedAtMs: 1001,
        ),
        TextHighlightSpan(
          start: 5,
          end: 9,
          colorId: 'amber_wheat',
          updatedAtMs: 1002,
        ),
      ];
      const presetSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 7,
          colorId: 'sea_salt_blue',
          updatedAtMs: 1003,
        ),
      ];
      interaction1.updateWhisperHighlights(
        photoId: 'p_persist',
        note: userNote,
        highlights: userSpans,
      );
      interaction1.updateWhisperHighlights(
        photoId: 'p_persist',
        note: presetNote,
        highlights: presetSpans,
      );
      await interaction1.flush();
      interaction1.dispose();

      // 冷启新实例读取同一持久化存储
      final interaction2 = MemoryInteractionStore(useDetailedStorage: false);
      await interaction2.load();
      addTearDown(interaction2.dispose);
      final restoredUserNote = interaction2.userWhispersFor('p_persist').first;
      expect(
        interaction2.whisperHighlightsFor('p_persist', restoredUserNote),
        userSpans,
      );
      expect(
        interaction2.whisperHighlightsFor('p_persist', presetNote),
        presetSpans,
      );

      // 3) RitualsStore 时光胶囊信未启封拦截（V113-P1-07）+ 启封后高亮落盘 & 冷启恢复
      final libStore = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      await libStore.load();
      addTearDown(libStore.dispose);

      final rituals1 = RitualsStore();
      await rituals1.load();
      final createdCap = await rituals1.createTimeCapsule(
        title: '夏日海风信',
        body: '第一段看海听浪。\n第二段并肩数星。',
        senderLabel: '林深',
        unlockAt: DateTime(2025, 1, 1),
        sealStyle: WaxSealStyle.amberHearts,
        libraryStore: libStore,
      );
      const capSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 7,
          colorId: 'mist_pine',
          updatedAtMs: 2001,
        ),
      ];
      // 未启封态严禁写入高亮，防止正文长度侧信道泄露与密文态高亮静默蒸发
      final blockedWhileSealed = await rituals1.updateCapsuleHighlights(
        createdCap.id,
        capSpans,
      );
      expect(blockedWhileSealed, isFalse);
      expect(rituals1.timeCapsuleById(createdCap.id)!.highlights, isEmpty);

      // 正式启封后才允许写入莫兰迪高亮并原子落盘
      final openedCap = await rituals1.openTimeCapsule(
        createdCap.id,
        libraryStore: libStore,
      );
      expect(openedCap, isNotNull);
      expect(openedCap!.isOpened, isTrue);
      final ok = await rituals1.updateCapsuleHighlights(createdCap.id, capSpans);
      expect(ok, isTrue);
      rituals1.dispose();

      final rituals2 = RitualsStore();
      await rituals2.load();
      addTearDown(rituals2.dispose);
      final restoredCap = rituals2.timeCapsuleById(createdCap.id)!;
      expect(restoredCap.highlights, capSpans);
    });
  });

  group('2. 双人 CRDT diaryHighlightUpdate 加密同步、乱序幂等收敛与单人 0 字节外联', () {
    test('CRDT 引擎乱序到达 + 重复重投 + 检查点压缩恢复严格满足交换律与幂等律', () {
      const text = '山风吹过旧书页，月光洒在明信片上。';
      final opAppend = SyncOp(
        opId: 'op_diary_1',
        spaceId: 'sp_crdt',
        hlc: const HlcTimestamp(
          physicalMs: 1000,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryAppend,
        entityId: 'entry_1',
        layer: SpaceIsolationLayer.shared,
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        payload: const <String, Object?>{
          'photoId': 'photo_1',
          'text': text,
          'createdAtMs': 1000,
        },
      );
      final opHighlightOld = SyncOp(
        opId: 'op_hl_old',
        spaceId: 'sp_crdt',
        hlc: const HlcTimestamp(
          physicalMs: 2000,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_1',
        layer: SpaceIsolationLayer.shared,
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        payload: <String, Object?>{
          'photoId': 'photo_1',
          'highlights': const <TextHighlightSpan>[
            TextHighlightSpan(
              start: 0,
              end: 7,
              colorId: 'terracotta',
              updatedAtMs: 2000,
            ),
          ].map((e) => e.toJson()).toList(),
        },
      );
      final opHighlightNew = SyncOp(
        opId: 'op_hl_new',
        spaceId: 'sp_crdt',
        hlc: const HlcTimestamp(
          physicalMs: 3000,
          logicalCounter: 0,
          deviceId: 'dev_b',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_1',
        layer: SpaceIsolationLayer.shared,
        authorMemberId: 'mem_b',
        deviceId: 'dev_b',
        payload: <String, Object?>{
          'photoId': 'photo_1',
          'highlights': const <TextHighlightSpan>[
            TextHighlightSpan(
              start: 0,
              end: 7,
              colorId: 'dried_rose',
              updatedAtMs: 3000,
            ),
            TextHighlightSpan(
              start: 8,
              end: 16,
              colorId: 'amber_wheat',
              updatedAtMs: 3000,
            ),
          ].map((e) => e.toJson()).toList(),
        },
      );

      // 引擎 A：顺序到达 [append -> old -> new]
      final engineA = CoupleSyncMergeEngine();
      engineA.applyOp(opAppend);
      engineA.applyOp(opHighlightOld);
      engineA.applyOp(opHighlightNew);
      // 重复重投幂等检查
      final dupRes = engineA.applyOp(opHighlightNew);
      expect(dupRes.didMutateState, isFalse);

      // 引擎 B：极端乱序 [new 先到 -> old 被忽略 -> append 后到] + 再重投同 opId（duplicateIgnored）与新 opId 旧 HLC（staleIgnored）
      final engineB = CoupleSyncMergeEngine();
      engineB.applyOp(opHighlightNew);
      final staleBeforeAppend = engineB.applyOp(opHighlightOld);
      expect(staleBeforeAppend.outcome, MergeApplyOutcome.staleIgnored);
      engineB.applyOp(opAppend);
      final dupAfterAppend = engineB.applyOp(opHighlightOld);
      expect(dupAfterAppend.outcome, MergeApplyOutcome.duplicateIgnored);
      final opHighlightStaleFreshId = SyncOp(
        opId: 'op_hl_stale_fresh_id',
        spaceId: 'sp_crdt',
        hlc: const HlcTimestamp(
          physicalMs: 2500,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_1',
        layer: SpaceIsolationLayer.shared,
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        payload: opHighlightOld.payload,
      );
      expect(
        engineB.applyOp(opHighlightStaleFreshId).outcome,
        MergeApplyOutcome.staleIgnored,
      );

      final entryA = engineA.diaryEntryById('entry_1')!;
      final entryB = engineB.diaryEntryById('entry_1')!;
      expect(entryA.highlights, entryB.highlights);
      expect(entryA.highlights.length, 2);
      expect(entryA.highlights[0].colorId, 'dried_rose');
      expect(entryA.highlights[1].colorId, 'amber_wheat');
      expect(entryA.highlightsUpdatedAtMs, 3000);
      expect(entryB.highlightsUpdatedAtMs, 3000);
      expect(
        engineA.computeDeterministicDigest(),
        engineB.computeDeterministicDigest(),
        reason: '乱序与顺序到达后双端确定性 CRDT 指纹必须 100% 比特一致',
      );

      // 检查点导出 & 导入完整恢复高亮与时钟防旧写回退
      final checkpoint = engineB.exportSnapshot();
      final engineC = CoupleSyncMergeEngine();
      engineC.importSnapshot(checkpoint);
      expect(engineC.diaryEntryById('entry_1')!.highlights, entryA.highlights);
      final opHighlightStaleAfterRestore = SyncOp(
        opId: 'op_hl_stale_after_restore',
        spaceId: 'sp_crdt',
        hlc: const HlcTimestamp(
          physicalMs: 2600,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_1',
        layer: SpaceIsolationLayer.shared,
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        payload: opHighlightOld.payload,
      );
      expect(
        engineC.applyOp(opHighlightStaleAfterRestore).outcome,
        MergeApplyOutcome.staleIgnored,
      );
    });

    test('双人 E2EE 实时传输 diaryHighlightUpdate 秒级收敛，单人未配对 0 字节外联', () async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      const diaryText = '黄昏海边的云是粉色的，晚风吹着你笑起来的样子。';
      await pair.me.appendExchangeDiary(
        photoId: 'photo_sync_1',
        entryId: 'entry_sync_1',
        text: diaryText,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(pair.partner.mergeEngine.diaryEntryById('entry_sync_1'), isNotNull);

      // 伴侣端标双色高亮，经 E2EE 加密信封实时同步至我方
      const spans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 10,
          colorId: 'dried_rose',
          updatedAtMs: 5000,
        ),
        TextHighlightSpan(
          start: 11,
          end: 22,
          colorId: 'sea_salt_blue',
          updatedAtMs: 5001,
        ),
      ];
      final op = await pair.partner.updateExchangeDiaryHighlights(
        photoId: 'photo_sync_1',
        entryId: 'entry_sync_1',
        highlights: spans,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(op, isNotNull);
      expect(op!.type, SyncOpType.diaryHighlightUpdate);

      final meEntry = pair.me.mergeEngine.diaryEntryById('entry_sync_1')!;
      expect(meEntry.highlights.length, 2);
      expect(meEntry.highlights[0].colorId, 'dried_rose');
      expect(meEntry.highlights[1].colorId, 'sea_salt_blue');
      expect(
        pair.me.mergeEngine.computeDeterministicDigest(),
        pair.partner.mergeEngine.computeDeterministicDigest(),
      );

      // E2EE 密文零明文红队校验：中继观测到的全部信封绝不可含日记明文与色板明文
      expect(pair.hub.observedEnvelopes, isNotEmpty);
      for (final env in pair.hub.observedEnvelopes) {
        expect(
          SyncSecurityGuard.isEnvelopeOpaque(
            env,
            forbiddenPlaintexts: const <String>[
              diaryText,
              'dried_rose',
              'sea_salt_blue',
            ],
          ),
          isTrue,
          reason: 'E2EE 信封外壳严禁泄露日记正文或高亮色板明文',
        );
      }

      // 单人未配对态：本地更新正常但物理 0 字节外联、0 待发离线队列
      final solo = CoupleSpaceStore(
        initialMemberId: 'mem_solo',
        initialDeviceId: 'dev_solo',
      );
      addTearDown(solo.dispose);
      await solo.appendExchangeDiary(
        photoId: 'p_solo',
        entryId: 'e_solo',
        text: '独处日记一句，安静读完。',
      );
      await solo.updateExchangeDiaryHighlights(
        photoId: 'p_solo',
        entryId: 'e_solo',
        highlights: const <TextHighlightSpan>[
          TextHighlightSpan(start: 0, end: 6, colorId: 'mist_pine'),
        ],
      );
      expect(solo.isPaired, isFalse);
      expect(solo.syncStatus, CoupleSyncStatus.soloOffline);
      expect(solo.pendingOfflineOpCount, 0);
      expect(solo.trafficAudit.totalBytesSent, 0);
      expect(solo.trafficAudit.totalBytesReceived, 0);
      expect(solo.trafficAudit.recentEntries, isEmpty);
      expect(solo.trafficAudit.soloModeZeroByteGuaranteed, isTrue);
      expect(
        solo.mergeEngine.diaryEntryById('e_solo')!.highlights.length,
        1,
      );
      expect(
        solo.mergeEngine.diaryEntryById('e_solo')!.highlights.first.colorId,
        'mist_pine',
      );
    });
  });

  group('3. 端到端 UI 交互：分句多色、退暗、跳至上次标记、软键盘自动收起不丢焦、导出隐条留底色', () {
    testWidgets('明信片分句双色高亮、非当前段 0.42 退暗、跳至上次标记、输入框获焦+软键盘弹起自动收起且零丢焦', (
      tester,
    ) async {
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      await interactionStore.load();
      addTearDown(interactionStore.dispose);

      final photo = PhotoItem(
        id: 'photo_ui_hl',
        assetPath: tinyImgPath,
        aspectHint: 'landscape',
        caption: '海边晚风',
        dateLabel: '2026.06.15',
        timeLabel: '18:30',
        takenAtMs: DateTime(2026, 6, 15, 18, 30).millisecondsSinceEpoch,
      );
      // 用两行显式换行确保两分句坐标绝对分离，精确命中不同分句
      interactionStore.addWhisper(
        photoId: photo.id,
        author: '林深',
        text: '第一句是海边玫瑰晚霞，\n第二句是落日琥珀余温。',
      );
      interactionStore.addWhisper(
        photoId: photo.id,
        author: '阿柠',
        text: '另一段回忆安静躺在下面。',
      );

      final textCtrl = TextEditingController();
      final scrollCtrl = ScrollController();
      final focusNode = FocusNode();
      addTearDown(() {
        textCtrl.dispose();
        scrollCtrl.dispose();
        focusNode.dispose();
      });

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      var simulatedKeyboardHeight = 0.0;
      late StateSetter outerSetState;

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: StatefulBuilder(
            builder: (context, setState) {
              outerSetState = setState;
              final mq = MediaQuery.of(context);
              return MediaQuery(
                data: mq.copyWith(
                  padding: const EdgeInsets.fromLTRB(0, 44, 0, 34),
                  viewInsets: EdgeInsets.only(bottom: simulatedKeyboardHeight),
                ),
                child: Scaffold(
                  body: AnimatedBuilder(
                    animation: interactionStore,
                    builder: (context, _) {
                      return FloatingCrystalPostcard(
                        photo: photo,
                        whispers: interactionStore.whispersFor(photo),
                        activeAuthor: '林深',
                        authorOptions: const <String>['林深', '阿柠'],
                        theme: theme,
                        tilt: Offset.zero,
                        textController: textCtrl,
                        scrollController: scrollCtrl,
                        focusNode: focusNode,
                        onAuthorChanged: (_) {},
                        onSubmit: () {},
                        onFlipBack: () {},
                        onExportPostcard: () {},
                        resolveHighlights: (note) =>
                            interactionStore.whisperHighlightsFor(photo.id, note),
                        onUpdateHighlights: (note, spans) =>
                            interactionStore.updateWhisperHighlights(
                              photoId: photo.id,
                              note: note,
                              highlights: spans,
                            ),
                      );
                    },
                  ),
                ),
              );
            },
          ),
        ),
      );
      await _pumpFrames(tester, 240);

      final item0Finder = find.byKey(
        const ValueKey<String>('whisper_highlight_text_0'),
      );
      final item1Finder = find.byKey(
        const ValueKey<String>('whisper_highlight_text_1'),
      );
      expect(item0Finder, findsOneWidget);
      expect(item1Finder, findsOneWidget);

      // 1) 点第 1 段第 1 分句（顶部左）-> 弹出莫兰迪调色胶囊 + 第 2 段退暗至 0.42
      final r0 = tester.getRect(item0Finder);
      await tester.tapAt(Offset(r0.left + 20, r0.top + 8));
      await _pumpFrames(tester, 260);
      expect(
        find.byKey(const Key('morandi_highlight_palette_bar')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('morandi_highlight_done_btn')),
        findsOneWidget,
      );

      final opacity0WhileFocus0 = tester.widget<AnimatedOpacity>(
        find.descendant(of: item0Finder, matching: find.byType(AnimatedOpacity)),
      );
      final opacity1WhileFocus0 = tester.widget<AnimatedOpacity>(
        find.descendant(of: item1Finder, matching: find.byType(AnimatedOpacity)),
      );
      expect(opacity0WhileFocus0.opacity, 1.0);
      expect(opacity1WhileFocus0.opacity, closeTo(0.42, 0.01));

      // 给第 1 分句染「干枯玫瑰」
      await tester.tap(
        find.byKey(const Key('morandi_highlight_color_dried_rose')),
      );
      await _pumpFrames(tester, 220);

      // 2) 点同一条悄悄话的第 2 分句（底部左）-> 给第 2 分句染「琥珀麦」，验证同条多色共存
      await tester.tapAt(Offset(r0.left + 20, r0.bottom - 8));
      await _pumpFrames(tester, 220);
      await tester.tap(
        find.byKey(const Key('morandi_highlight_color_amber_wheat')),
      );
      await _pumpFrames(tester, 220);

      final note0 = interactionStore.whispersFor(photo).first;
      final savedSpans = interactionStore.whisperHighlightsFor(photo.id, note0);
      expect(savedSpans.length, 2, reason: '同一条悄悄话不同分句应共存双色高亮');
      expect(savedSpans.map((s) => s.colorId).toSet(), <String>{
        'dried_rose',
        'amber_wheat',
      });

      // 3) 切换点第 2 段 -> 第 1 段退暗至 0.42 -> 点「↗ 跳至上次标记」跳回第 1 段！
      final r1 = tester.getRect(item1Finder);
      await tester.tapAt(Offset(r1.left + 20, r1.top + 8));
      await _pumpFrames(tester, 240);
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.descendant(
                of: item0Finder,
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .opacity,
        closeTo(0.42, 0.01),
      );

      await tester.tap(
        find.byKey(const Key('morandi_highlight_jump_last_btn')),
      );
      await _pumpFrames(tester, 300);
      // 跳回第 1 段后，第 1 段恢复清晰 1.0，第 2 段退暗 0.42
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.descendant(
                of: item0Finder,
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .opacity,
        1.0,
      );
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.descendant(
                of: item1Finder,
                matching: find.byType(AnimatedOpacity),
              ),
            )
            .opacity,
        closeTo(0.42, 0.01),
      );

      // 4) 软键盘弹出 + 输入框获焦：调色浮条自动收起，输入框牢牢保有焦点零丢焦
      focusNode.requestFocus();
      outerSetState(() => simulatedKeyboardHeight = 280.0);
      await _pumpFrames(tester, 260);
      expect(
        find.byKey(const Key('morandi_highlight_palette_bar')),
        findsNothing,
        reason: '软键盘弹出与输入框获焦后必须自动收起调色浮条',
      );
      expect(focusNode.hasFocus, isTrue, reason: '收起调色浮条绝不可夺走输入框焦点');

      // 恢复无键盘态后再次聚焦并清除第 2 分句高亮，验证精准清除仅删当前句、保留另一句
      focusNode.unfocus();
      outerSetState(() => simulatedKeyboardHeight = 0.0);
      await _pumpFrames(tester, 220);
      await tester.tapAt(Offset(r0.left + 20, r0.bottom - 8));
      await _pumpFrames(tester, 220);
      await tester.tap(find.byKey(const Key('morandi_highlight_clear_btn')));
      await _pumpFrames(tester, 220);
      final afterClear = interactionStore.whisperHighlightsFor(
        photo.id,
        interactionStore.whispersFor(photo).first,
      );
      expect(afterClear.length, 1);
      expect(afterClear.first.colorId, 'dried_rose');

      // 点击「完成」退出聚光灯
      await tester.tap(find.byKey(const Key('morandi_highlight_done_btn')));
      await _pumpFrames(tester, 220);
      expect(
        find.byKey(const Key('morandi_highlight_palette_bar')),
        findsNothing,
      );
    });

    testWidgets('双人交换日记对开面板：点选分句染色即时经 CRDT 加密同步至伴侣端', (tester) async {
      final pair = await _createPairedStores();
      addTearDown(() {
        pair.me.dispose();
        pair.partner.dispose();
      });

      await pair.me.appendExchangeDiary(
        photoId: 'photo_spread_1',
        entryId: 'diary_spread_1',
        text: '平板对开侧板写下的晚风日记，\n点一下就能同步给屏幕另一头的你。',
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.buildTheme(
            isLight: false,
            pack: GalleryThemePack.eveningCinema,
          ),
          home: Scaffold(
            body: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: 360,
                height: 720,
                child: CouplePostcardExchangePanel(
                  store: pair.me,
                  theme: theme,
                  photoId: 'photo_spread_1',
                  embeddedSpreadMode: true,
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 240);

      final diaryTextFinder = find.byKey(
        const ValueKey<String>('diary_highlight_text_diary_spread_1'),
      );
      expect(diaryTextFinder, findsOneWidget);
      final rect = tester.getRect(diaryTextFinder);
      await tester.tapAt(Offset(rect.left + 18, rect.top + 8));
      await _pumpFrames(tester, 240);

      expect(
        find.byKey(const Key('morandi_highlight_palette_bar')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('morandi_highlight_color_mist_pine')),
      );
      await _pumpFrames(tester, 240);

      // 验证我方与伴侣端双双收到同一雾松青莫兰迪高亮
      final partnerDiary = pair.partner.mergeEngine.diaryEntryById(
        'diary_spread_1',
      )!;
      expect(partnerDiary.highlights.length, 1);
      expect(partnerDiary.highlights.first.colorId, 'mist_pine');
    });

    testWidgets('时光胶囊长信：选句染色持久化至 RitualsStore，导出长信瞬间自动隐藏浮条与退暗蒙版并保留纸面底色', (
      tester,
    ) async {
      final libStore = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final ritualsStore = RitualsStore();
      await libStore.load();
      await ritualsStore.load();
      addTearDown(() {
        libStore.dispose();
        ritualsStore.dispose();
      });

      final cap = await ritualsStore.createTimeCapsule(
        title: '致明年夏夜的我们',
        body: '第一段是鼓浪屿的橘色落日，\n第二段是永远不会过期的偏爱。',
        senderLabel: '林深',
        unlockAt: DateTime(2025, 1, 1),
        sealStyle: WaxSealStyle.amberHearts,
        libraryStore: libStore,
      );
      final opened = await ritualsStore.openTimeCapsule(
        cap.id,
        now: DateTime(2026, 6, 15),
      );
      expect(opened, isNotNull);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_capsule_btn'),
                  onPressed: () {
                    showTimeCapsuleRevealExperience(
                      context,
                      theme: theme,
                      capsule: opened!,
                      libraryStore: libStore,
                      ritualsStore: ritualsStore,
                      skipEnvelopeToLetter: true,
                    );
                  },
                  child: const Text('拆信'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('open_capsule_btn')));
      await _pumpFrames(tester, 480);

      final p0Finder = find.byKey(
        const ValueKey<String>('capsule_highlight_paragraph_0'),
      );
      final p1Finder = find.byKey(
        const ValueKey<String>('capsule_highlight_paragraph_1'),
      );
      expect(p0Finder, findsOneWidget);
      expect(p1Finder, findsOneWidget);

      // 点击第 1 段并染「海盐蓝」
      final r0 = tester.getRect(p0Finder);
      await tester.tapAt(Offset(r0.left + 18, r0.top + 8));
      await _pumpFrames(tester, 240);
      expect(
        find.byKey(const Key('morandi_highlight_palette_bar')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('morandi_highlight_color_sea_salt_blue')),
      );
      await _pumpFrames(tester, 260);

      // 持久化已写入 RitualsStore
      final persisted = ritualsStore.timeCapsuleById(cap.id)!;
      expect(persisted.highlights.length, 1);
      expect(persisted.highlights.first.colorId, 'sea_salt_blue');
      // 此时仍聚焦于第 1 段，第 2 段退暗 0.42
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.descendant(of: p1Finder, matching: find.byType(AnimatedOpacity)),
            )
            .opacity,
        closeTo(0.42, 0.01),
      );

      // 点击「保存长信图」按钮 -> 立即清空聚光灯隐藏浮条与退暗蒙版，同时保留纸面莫兰迪底色
      final exportBtn = find.byKey(const Key('capsule_export_long_letter_btn'));
      await tester.ensureVisible(exportBtn);
      await _pumpFrames(tester, 140);
      await tester.tap(exportBtn);
      await _pumpFrames(tester, 260);

      expect(
        find.byKey(const Key('morandi_highlight_palette_bar')),
        findsNothing,
        reason: '导出纪念长信时必须自动隐藏莫兰迪调色浮条',
      );
      expect(
        find.byKey(const Key('morandi_highlight_done_btn')),
        findsNothing,
        reason: '导出纪念长信时必须隐藏完成按钮',
      );
      expect(
        tester
            .widget<AnimatedOpacity>(
              find.descendant(of: p1Finder, matching: find.byType(AnimatedOpacity)),
            )
            .opacity,
        1.0,
        reason: '导出纪念长信时必须取消非当前段退暗蒙版',
      );
      // 纸面莫兰迪底色数据完整保留
      final p0Widget = tester.widget<MorandiHighlightText>(p0Finder);
      expect(p0Widget.highlights.length, 1);
      expect(p0Widget.highlights.first.colorId, 'sea_salt_blue');
    });
  });

  group('4. 6 套 GalleryThemePack × 全尺寸横竖屏零溢出与调色条视口钳制矩阵', () {
    testWidgets('全部 6 主题 × 6 档代表横竖屏尺寸（含 320×568 @1.5x 与 340dp 平板对开侧板）0 溢出且浮条不越界', (
      tester,
    ) async {
      final sizes = const <({String label, Size size, double textScale, bool spread})>[
        (label: '窄屏大字 320×568 @1.5x', size: Size(320, 568), textScale: 1.5, spread: false),
        (label: '手机竖屏 390×844', size: Size(390, 844), textScale: 1.0, spread: false),
        (label: '手机横屏 844×390', size: Size(844, 390), textScale: 1.0, spread: false),
        (label: '平板竖屏 768×1024', size: Size(768, 1024), textScale: 1.0, spread: false),
        (label: '矮横屏平板对开 1024×600', size: Size(1024, 600), textScale: 1.0, spread: true),
        (label: '主流平板对开 1280×800', size: Size(1280, 800), textScale: 1.0, spread: true),
      ];

      final photo = PhotoItem(
        id: 'photo_matrix_hl',
        assetPath: tinyImgPath,
        aspectHint: 'landscape',
        caption: '六主题压测',
        dateLabel: '2026.06.15',
        timeLabel: '20:00',
        takenAtMs: DateTime(2026, 6, 15, 20, 0).millisecondsSinceEpoch,
      );
      final whispers = const <WhisperNote>[
        WhisperNote(
          author: '林深',
          text: '晨光奶白与静夜暖炭之下，每一句标注都要清晰温柔。',
          timeLabel: '20:00',
          isUserCreated: true,
          highlights: <TextHighlightSpan>[
            TextHighlightSpan(start: 0, end: 11, colorId: 'dried_rose'),
          ],
        ),
        WhisperNote(
          author: '阿柠',
          text: '贴近屏幕顶边时调色浮条也会聪明翻转到下方避免裁切。',
          timeLabel: '20:05',
          isUserCreated: true,
        ),
      ];

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final themeId in GalleryThemeId.values) {
        final pack = GalleryThemePack.of(themeId);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: themeId,
          ambientTintEnabled: false,
        );

        for (final vp in sizes) {
          final errors = <FlutterErrorDetails>[];
          final prevHandler = FlutterError.onError;
          FlutterError.onError = errors.add;
          final textCtrl = TextEditingController();
          final scrollCtrl = ScrollController();
          try {
            tester.view.physicalSize = vp.size;
            tester.view.devicePixelRatio = 1.0;

            final card = FloatingCrystalPostcard(
              photo: photo,
              whispers: whispers,
              activeAuthor: '林深',
              authorOptions: const <String>['林深', '阿柠'],
              theme: theme,
              tilt: Offset.zero,
              textController: textCtrl,
              scrollController: scrollCtrl,
              embeddedSpreadMode: vp.spread,
              onAuthorChanged: (_) {},
              onSubmit: () {},
              onFlipBack: () {},
              onExportPostcard: () {},
              resolveHighlights: (n) => n.highlights,
              onUpdateHighlights: (_, _) {},
            );

            await tester.pumpWidget(
              MaterialApp(
                key: ValueKey<String>('${themeId.storageValue}_${vp.label}'),
                debugShowCheckedModeBanner: false,
                theme: AppTheme.buildTheme(isLight: !pack.isDark, pack: pack),
                builder: (context, child) {
                  final mq = MediaQuery.of(context);
                  return MediaQuery(
                    data: mq.copyWith(
                      padding: const EdgeInsets.fromLTRB(0, 20, 0, 16),
                      textScaler: TextScaler.linear(vp.textScale),
                      disableAnimations: true,
                    ),
                    child: child!,
                  );
                },
                home: Scaffold(
                  body: vp.spread
                      ? Align(
                          alignment: Alignment.centerRight,
                          child: SizedBox(width: 344, child: card),
                        )
                      : card,
                ),
              ),
            );
            await _pumpFrames(tester, 160);

            final firstText = find.byKey(
              const ValueKey<String>('whisper_highlight_text_0'),
            );
            expect(firstText, findsOneWidget);
            final rect = tester.getRect(firstText);
            await tester.tapAt(Offset(rect.left + 16, rect.top + 8));
            await _pumpFrames(tester, 160);

            final barFinder = find.byKey(
              const Key('morandi_highlight_palette_bar'),
            );
            expect(barFinder, findsOneWidget);
            final barRect = tester.getRect(barFinder);
            expect(
              barRect.left,
              greaterThanOrEqualTo(-0.5),
              reason: '调色条在 ${themeId.label} / ${vp.label} 左越界',
            );
            expect(
              barRect.right,
              lessThanOrEqualTo(vp.size.width + 1.0),
              reason: '调色条在 ${themeId.label} / ${vp.label} 右越界',
            );
            expect(
              barRect.top,
              greaterThanOrEqualTo(-0.5),
              reason: '调色条在 ${themeId.label} / ${vp.label} 顶越界',
            );
            expect(
              barRect.bottom,
              lessThanOrEqualTo(vp.size.height + 1.0),
              reason: '调色条在 ${themeId.label} / ${vp.label} 底越界',
            );
          } finally {
            FlutterError.onError = prevHandler;
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
            textCtrl.dispose();
            scrollCtrl.dispose();
          }
          _assertNoErrors(errors, '莫兰迪高亮矩阵 ${themeId.label} / ${vp.label}');
        }
      }
    });
  });

  group('5. V11.3 流畅度与可用性精修防回归实锤', () {
    testWidgets('2 & 3 & 8) 平板横屏对开看图器切 EXIF 调色条立即消失、PopScope 优先收起调色条、聚焦态切图零报错零串图', (
      tester,
    ) async {
      final libStore = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      await libStore.load();
      await interactionStore.load();
      addTearDown(() {
        libStore.dispose();
        interactionStore.dispose();
      });

      final album = libStore.createAlbum(
        title: '对开看图回归',
        subtitle: '两张照片切换',
        category: '旅行',
      );
      final p1 = PhotoItem(
        id: 'spread_photo_1',
        assetPath: tinyImgPath,
        aspectHint: 'landscape',
        caption: '第一张海边晚风',
        dateLabel: '2026.06.15',
        timeLabel: '18:00',
        takenAtMs: DateTime(2026, 6, 15, 18, 0).millisecondsSinceEpoch,
      );
      final p2 = PhotoItem(
        id: 'spread_photo_2',
        assetPath: tinyImgPath,
        aspectHint: 'landscape',
        caption: '第二张山顶晨光',
        dateLabel: '2026.06.16',
        timeLabel: '07:30',
        takenAtMs: DateTime(2026, 6, 16, 7, 30).millisecondsSinceEpoch,
      );
      libStore.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[p1, p2]);
      interactionStore.addWhisper(
        photoId: p1.id,
        author: '林深',
        text: '第一张的温柔落日，值得用干枯玫瑰划重点。',
      );
      interactionStore.addWhisper(
        photoId: p2.id,
        author: '阿柠',
        text: '第二张崭新晨光，初始应当没有任何高亮残留。',
      );

      final refreshedAlbum = libStore.albumById(album.albumId)!;
      final entries = refreshedAlbum.photos
          .map((p) => LibraryPhotoEntry(album: refreshedAlbum, photo: p))
          .toList(growable: false);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const Key('open_spread_viewer_btn'),
                    onPressed: () {
                      Navigator.of(context).push<void>(
                        MaterialPageRoute<void>(
                          builder: (_) => PhotoViewerPage(
                            entries: entries,
                            initialIndex: 0,
                            interactionStore: interactionStore,
                            libraryStore: libStore,
                            thumbnailProviders: const <String, ImageProvider>{},
                          ),
                        ),
                      );
                    },
                    child: const Text('打开对开看图器'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_spread_viewer_btn')));
        await _pumpFrames(tester, 450);

        expect(find.byType(PhotoViewerPage), findsOneWidget);
        expect(
          find.byKey(const Key('viewer_spread_tab_exif')),
          findsOneWidget,
        );

        // 1) 在右侧对开明信片点击第 1 张照片的悄悄话 -> 调色条弹出
        final whisper0Finder = find.byKey(
          const ValueKey<String>('whisper_highlight_text_0'),
        );
        expect(whisper0Finder, findsOneWidget);
        final wRect = tester.getRect(whisper0Finder);
        await tester.tapAt(Offset(wRect.left + 16, wRect.top + 8));
        await _pumpFrames(tester, 260);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsOneWidget,
        );

        // 2) 切换至 EXIF 参数 Tab -> 莫兰迪调色条必须立即消失（零僵尸浮条）
        await tester.tap(find.byKey(const Key('viewer_spread_tab_exif')));
        await _pumpFrames(tester, 260);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
          reason: '平板横屏对开看图器切换至 EXIF 参数 Tab 后调色条必须立即消失，严禁僵尸浮条',
        );

        // 3) 切回明信片 Tab 并再次聚焦 -> 系统返回键（PopScope）优先收起调色条而不关闭看图器
        await tester.tap(find.byKey(const Key('viewer_spread_tab_postcard')));
        await _pumpFrames(tester, 260);
        final wRect2 = tester.getRect(whisper0Finder);
        await tester.tapAt(Offset(wRect2.left + 16, wRect2.top + 8));
        await _pumpFrames(tester, 260);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsOneWidget,
        );

        await tester.binding.handlePopRoute();
        await _pumpFrames(tester, 260);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
          reason: '看图器聚焦态按系统返回键应优先收起莫兰迪调色条',
        );
        expect(
          find.byType(PhotoViewerPage),
          findsOneWidget,
          reason: '看图器按返回键优先退聚光灯，绝不可直接关闭看图页',
        );

        // 4) 再次聚焦给第 1 张照片染「干枯玫瑰」，保持聚焦态直接左滑切换至第 2 张照片：
        //    必须零 build 期 setState 报错、调色条收起且第 2 张照片零串图残留
        final wRect3 = tester.getRect(whisper0Finder);
        await tester.tapAt(Offset(wRect3.left + 16, wRect3.top + 8));
        await _pumpFrames(tester, 240);
        await tester.tap(
          find.byKey(const Key('morandi_highlight_color_dried_rose')),
        );
        await _pumpFrames(tester, 240);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsOneWidget,
        );
        expect(
          interactionStore
              .whisperHighlightsFor(p1.id, interactionStore.whispersFor(p1).first)
              .length,
          1,
        );

        // 在平板左半屏照片舞台区域快速左滑（fling）切换至第 2 张照片（对开左舞台宽 ~920dp）
        await tester.flingFrom(
          const Offset(700, 400),
          const Offset(-560, 0),
          1400,
        );
        await _pumpFrames(tester, 560);

        expect(
          find.byKey(ValueKey<String>('whisper_highlight_text_${p2.id}_0')),
          findsOneWidget,
          reason: '左滑必须成功切换至第 2 张照片',
        );
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
          reason: '聚焦态左右切图后必须收起上一张照片的调色条',
        );
        final p2TextWidget = tester.widget<MorandiHighlightText>(
          find.byKey(
            ValueKey<String>('whisper_highlight_text_${p2.id}_0'),
          ),
        );
        expect(
          p2TextWidget.highlights,
          isEmpty,
          reason: '切换至第 2 张照片后必须零串图高亮残留',
        );

        // 切回第 1 张照片验证第 1 张历史标记完整保留
        await tester.flingFrom(
          const Offset(160, 400),
          const Offset(560, 0),
          1400,
        );
        await _pumpFrames(tester, 560);
        final p1TextWidget = tester.widget<MorandiHighlightText>(
          find.byKey(
            ValueKey<String>('whisper_highlight_text_${p1.id}_0'),
          ),
        );
        expect(p1TextWidget.highlights.length, 1);
        expect(p1TextWidget.highlights.first.colorId, 'dried_rose');
      } finally {
        FlutterError.onError = prevOnError;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
      _assertNoErrors(errors, '平板对开看图器 EXIF 切换 / PopScope / 聚焦态切图');
    });

    testWidgets('4) Emoji 代理对/ZWJ Emoji、纯空白、超长段落划重点与百事志短签零乱码零异常', (
      tester,
    ) async {
      // A. 模型层：代理对（🌅❤️）与 ZWJ Emoji（👨‍👩‍👧）偏移劈裂自动对齐完整字素簇边界
      const emojiText = '🌅❤️看海👨‍👩‍👧真好.一起出发';
      final snapped = TextHighlightSpan.normalizeForText(
        const <TextHighlightSpan>[
          TextHighlightSpan(start: 1, end: 11, colorId: 'dried_rose'),
        ],
        emojiText,
      );
      expect(snapped.length, 1);
      final slice = emojiText.substring(snapped.first.start, snapped.first.end);
      // 合法 UTF-16 不含孤立高/低代理码元（0xD800..0xDFFF）
      expect(
        slice.runes.any((r) => r >= 0xD800 && r <= 0xDFFF),
        isFalse,
        reason: '对齐后的高亮切片绝不可劈裂代理对产生孤立代理码元: $slice',
      );
      expect(slice.contains('👨‍👩‍👧'), isTrue);

      // 纯空白返回空分句列表，且英文句点边缘被正确修剪
      expect(TextHighlightSpan.splitSemanticClauses('   \n\t  '), isEmpty);
      final dotClauses = TextHighlightSpan.splitSemanticClauses('Hello world. ');
      expect(dotClauses.length, 1);
      expect(dotClauses.first.text, 'Hello world');

      // B. UI 层：Emoji + 纯空白 + 无标点超长多行段落划重点零乱码、纯空白不可划、超长段点击中间行锚定附近
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );
      final longUnpunctuated = List<String>.filled(
        28,
        '这是一段没有标点符号的超长连续回忆文字用来验证点击中间行时浮条锚定在点击行附近',
      ).join();
      var emojiSpans = const <TextHighlightSpan>[];
      var blankSpans = const <TextHighlightSpan>[];
      var longSpans = const <TextHighlightSpan>[];
      final scope = MorandiHighlightScopeController();
      addTearDown(scope.dispose);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: StatefulBuilder(
              builder: (context, setState) {
                return Scaffold(
                  body: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 48, 16, 48),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        MorandiHighlightText(
                          key: const Key('test_emoji_hl'),
                          text: emojiText,
                          style: const TextStyle(fontSize: 15, height: 1.5),
                          theme: theme,
                          highlights: emojiSpans,
                          scopeController: scope,
                          itemId: 'emoji_item',
                          onHighlightsChanged: (next) =>
                              setState(() => emojiSpans = next),
                        ),
                        const SizedBox(height: 12),
                        MorandiHighlightText(
                          key: const Key('test_blank_hl'),
                          text: '   \n\t  ',
                          style: const TextStyle(fontSize: 15, height: 1.5),
                          theme: theme,
                          highlights: blankSpans,
                          scopeController: scope,
                          itemId: 'blank_item',
                          onHighlightsChanged: (next) =>
                              setState(() => blankSpans = next),
                        ),
                        const SizedBox(height: 12),
                        MorandiHighlightText(
                          key: const Key('test_long_hl'),
                          text: longUnpunctuated,
                          style: const TextStyle(fontSize: 15, height: 1.6),
                          theme: theme,
                          highlights: longSpans,
                          scopeController: scope,
                          itemId: 'long_item',
                          onHighlightsChanged: (next) =>
                              setState(() => longSpans = next),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await _pumpFrames(tester, 220);

        // 1) 点击纯空白段落：绝不弹出调色条
        final blankRect = tester.getRect(find.byKey(const Key('test_blank_hl')));
        await tester.tapAt(blankRect.center);
        await _pumpFrames(tester, 180);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
          reason: '纯空白文本绝不可触发莫兰迪调色条',
        );

        // 2) 点击 Emoji 代理对/ZWJ 段落并染色：零乱码零异常
        final emojiRect = tester.getRect(find.byKey(const Key('test_emoji_hl')));
        await tester.tapAt(Offset(emojiRect.left + 20, emojiRect.top + 8));
        await _pumpFrames(tester, 220);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('morandi_highlight_color_amber_wheat')),
        );
        await _pumpFrames(tester, 200);
        expect(emojiSpans, isNotEmpty);

        // 3) 点击无标点超长多行段落中间区域 -> 浮条应锚定在点击行附近（不在视口底边压死）
        final longRect = tester.getRect(find.byKey(const Key('test_long_hl')));
        final tapY = (longRect.top + 160.0).clamp(longRect.top + 20.0, 560.0);
        await tester.tapAt(Offset(longRect.left + 80, tapY));
        await _pumpFrames(tester, 240);
        final barFinder = find.byKey(
          const Key('morandi_highlight_palette_bar'),
        );
        expect(barFinder, findsOneWidget);
        final barRect = tester.getRect(barFinder);
        expect(
          (barRect.center.dy - tapY).abs(),
          lessThan(140.0),
          reason: '无标点超长段点击中间行时，调色条应锚定在点击行附近而非压死屏底 (tapY=$tapY, bar=$barRect)',
        );
        expect(barRect.bottom, lessThanOrEqualTo(844.0));

        // C. 百事志短签含 Emoji 代理对与 ZWJ Emoji 渲染零乱码零异常
        final libStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final interactionStore = MemoryInteractionStore(
          useDetailedStorage: false,
        );
        final ritualsStore = RitualsStore();
        await libStore.load();
        await interactionStore.load();
        await ritualsStore.load();
        addTearDown(() {
          libStore.dispose();
          interactionStore.dispose();
          ritualsStore.dispose();
        });

        final album = libStore.createAlbum(
          title: 'Emoji短签测试',
          subtitle: '百事志',
          category: '旅行',
        );
        final emojiPhoto = PhotoItem(
          id: 'emoji_bucket_photo',
          assetPath: tinyImgPath,
          aspectHint: 'portrait',
          caption: '日出全家福',
          dateLabel: '2026.06.15',
          timeLabel: '06:00',
          location: '🌅❤️👨‍👩‍👧海滨栈道日出观景台',
          takenAtMs: DateTime(2026, 6, 15, 6, 0).millisecondsSinceEpoch,
        );
        libStore.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[emojiPhoto]);
        await ritualsStore.completeBucketItem(
          itemId: LoveBucketCatalog.volume1.first.id,
          photoId: emojiPhoto.id,
          albumId: album.albumId,
          note: '🌅❤️👨‍👩‍👧 一起看海',
          locationLabel: '🌅❤️👨‍👩‍👧海滨栈道日出观景台',
        );

        LoveBucketListPage.resetViewModePreferenceForTest();
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: LoveBucketListPage(
              theme: theme,
              libraryStore: libStore,
              interactionStore: interactionStore,
              ritualsStore: ritualsStore,
            ),
          ),
        );
        await _pumpFrames(tester, 260);
        await tester.tap(find.byKey(const Key('bucket_view_mode_toggle_btn')));
        await _pumpFrames(tester, 320);

        final firstPills = tester.widget<StackedMetadataPills>(
          find.byKey(
            ValueKey<String>(
              'bucket_row_metadata_pills_${LoveBucketCatalog.volume1.first.id}',
            ),
          ),
        );
        expect(firstPills.pills, isNotEmpty);
        final locationLabel = firstPills.pills.first.label;
        // 短签截断严守 Characters 边界，无孤立 UTF-16 代理码元
        expect(
          locationLabel.runes.any((r) => r >= 0xD800 && r <= 0xDFFF),
          isFalse,
          reason: '百事志短签绝不可劈裂 Emoji 代理对或 ZWJ 序列: $locationLabel',
        );
      } finally {
        FlutterError.onError = prevOnError;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
      _assertNoErrors(errors, 'Emoji/纯空白/超长段/百事志短签防回归');
    });

    testWidgets('5 & 8) 胶囊信无 ritualsStore 不假可编辑；里程碑与首页传入 ritualsStore 持久保存；PopScope/重播/导出零退暗残留', (
      tester,
    ) async {
      final libStore = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final interactionStore = MemoryInteractionStore(useDetailedStorage: false);
      final ritualsStore = RitualsStore();
      await libStore.load();
      await interactionStore.load();
      await ritualsStore.load();
      addTearDown(() {
        libStore.dispose();
        interactionStore.dispose();
        ritualsStore.dispose();
      });

      final album = libStore.createAlbum(
        title: '胶囊回归相册',
        subtitle: '纪念日',
        category: '纪念日',
      );
      libStore.addPhotoItemsToAlbum(album.albumId, <PhotoItem>[
        PhotoItem(
          id: 'cap_reg_p1',
          assetPath: tinyImgPath,
          aspectHint: 'landscape',
          caption: '海边夕阳',
          dateLabel: '2026.06.15',
          timeLabel: '18:30',
          takenAtMs: DateTime(2026, 6, 15, 18, 30).millisecondsSinceEpoch,
        ),
      ]);

      final openedCap = await ritualsStore.createTimeCapsule(
        title: '写给里程碑的信',
        body: '第一段留在里程碑的落日余晖，\n第二段陪伴你走过漫长四季。',
        senderLabel: '林深',
        unlockAt: DateTime(2025, 1, 1),
        sealStyle: WaxSealStyle.amberHearts,
        libraryStore: libStore,
      );
      final openedEntry = (await ritualsStore.openTimeCapsule(
        openedCap.id,
        now: DateTime(2026, 6, 15),
      ))!;

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = errors.add;
      try {
        // A. ritualsStore == null 时不假可编辑（点击段落绝不弹出调色条）
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const Key('open_null_rituals_cap'),
                    onPressed: () {
                      showTimeCapsuleRevealExperience(
                        context,
                        theme: theme,
                        capsule: openedEntry,
                        libraryStore: libStore,
                        ritualsStore: null,
                        skipEnvelopeToLetter: true,
                      );
                    },
                    child: const Text('无store打开'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open_null_rituals_cap')));
        await _pumpFrames(tester, 400);

        final p0Null = find.byKey(
          const ValueKey<String>('capsule_highlight_paragraph_0'),
        );
        expect(p0Null, findsOneWidget);
        expect(
          tester.widget<MorandiHighlightText>(p0Null).interactive,
          isFalse,
          reason: 'ritualsStore == null 时正文必须不可交互，杜绝假可编辑',
        );
        final nullRect = tester.getRect(p0Null);
        await tester.tapAt(Offset(nullRect.left + 16, nullRect.top + 8));
        await _pumpFrames(tester, 200);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
        );
        // 清理场景 A 的 Navigator 路由栈，避免残留旧弹窗干扰场景 B
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // B. 从 LoveMilestonesPage 入口打开胶囊信 -> 传入 ritualsStore -> 划高亮持久化 + PopScope / 重播 / 导出瞬时零退暗残留
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey<String>('capsule_milestone_app'),
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: LoveMilestonesPage(
              libraryStore: libStore,
              interactionStore: interactionStore,
              ritualsStore: ritualsStore,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        final capsuleMilestoneFinder = find.byKey(
          Key('milestone_node_first_opened_capsule_${openedCap.id}'),
        );
        await tester.scrollUntilVisible(
          capsuleMilestoneFinder,
          240,
          scrollable: find.byType(Scrollable).first,
        );
        await _pumpFrames(tester, 180);
        await tester.tap(capsuleMilestoneFinder);
        await _pumpFrames(tester, 450);

        final p0Milestone = find.byKey(
          const ValueKey<String>('capsule_highlight_paragraph_0'),
        );
        final p1Milestone = find.byKey(
          const ValueKey<String>('capsule_highlight_paragraph_1'),
        );
        expect(p0Milestone, findsOneWidget);
        expect(
          tester.widget<MorandiHighlightText>(p0Milestone).interactive,
          isTrue,
          reason: '从里程碑打开胶囊信必须传入 ritualsStore 启用真实持久化高亮',
        );

        // 划高亮并验证持久落入 ritualsStore
        final mRect = tester.getRect(p0Milestone);
        await tester.tapAt(Offset(mRect.left + 16, mRect.top + 8));
        await _pumpFrames(tester, 240);
        await tester.tap(
          find.byKey(const Key('morandi_highlight_color_mist_pine')),
        );
        await _pumpFrames(tester, 260);
        expect(
          ritualsStore.timeCapsuleById(openedCap.id)!.highlights.length,
          1,
        );
        expect(
          ritualsStore.timeCapsuleById(openedCap.id)!.highlights.first.colorId,
          'mist_pine',
        );
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.descendant(
                  of: p1Milestone,
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          closeTo(0.42, 0.01),
        );

        // PopScope 返回键优先收起调色条而不关闭胶囊信页面
        await tester.binding.handlePopRoute();
        await _pumpFrames(tester, 240);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
          reason: '胶囊信聚焦态按返回键必须优先收起调色条',
        );
        expect(
          find.byKey(const Key('wax_envelope_reveal_dialog')),
          findsOneWidget,
          reason: '胶囊信聚焦态按返回键不可直接退出整封信',
        );

        // 再次聚焦 -> 点击「重播开封」-> 调色条立即消失、零退暗残留
        final mRect2 = tester.getRect(p0Milestone);
        await tester.tapAt(Offset(mRect2.left + 16, mRect2.top + 8));
        await _pumpFrames(tester, 240);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsOneWidget,
        );
        final replayBtn = find.byKey(const Key('capsule_reading_replay_btn'));
        await tester.tap(replayBtn);
        await _pumpFrames(tester, 2500);
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
          reason: '重播开封后绝不可残留莫兰迪调色条',
        );
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.descendant(
                  of: p1Milestone,
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          1.0,
          reason: '重播开封后非焦点段必须归位 1.0，零退暗残留',
        );

        // 再次聚焦 -> 点击导出长信图 -> 仅等待 1 帧后第 2 段退暗立即瞬归 1.0（0ms 零退暗残留）
        final mRect3 = tester.getRect(p0Milestone);
        await tester.tapAt(Offset(mRect3.left + 16, mRect3.top + 8));
        await _pumpFrames(tester, 240);
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.descendant(
                  of: p1Milestone,
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          closeTo(0.42, 0.01),
        );
        final exportBtn = find.byKey(
          const Key('capsule_export_long_letter_btn'),
        );
        await tester.ensureVisible(exportBtn);
        await _pumpFrames(tester, 120);
        await tester.tap(exportBtn);
        await tester.pump(); // 仅推进 1 帧验证瞬时归位 1.0
        expect(
          find.byKey(const Key('morandi_highlight_palette_bar')),
          findsNothing,
        );
        expect(
          tester
              .widget<AnimatedOpacity>(
                find.descendant(
                  of: p1Milestone,
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity,
          1.0,
          reason: '导出瞬间仅 1 帧内非焦点段退暗必须瞬归 1.0，绝不截出半透明残次图',
        );
        await _pumpFrames(tester, 260);

        // 清理场景 B 的 Navigator 路由栈后再构建首页场景 C
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // C. 从 HomeShellPage 首页到期弹窗入口打开未启封到期胶囊信 -> 破蜡后划高亮持久化写入 ritualsStore
        final dueCap = await ritualsStore.createTimeCapsule(
          title: '首页到期惊喜信',
          body: '首页弹出的到期胶囊信，划重点后必须永久保存。',
          senderLabel: '阿柠',
          unlockAt: DateTime(2025, 1, 1),
          sealStyle: WaxSealStyle.amberHearts,
          libraryStore: libStore,
        );
        expect(ritualsStore.dueSealedCapsules(DateTime.now()), isNotEmpty);
        final soloCoupleStore = CoupleSpaceStore(
          initialMemberId: 'mem_cap_solo',
          initialDeviceId: 'dev_cap_solo',
        );
        addTearDown(soloCoupleStore.dispose);
        await tester.pumpWidget(
          MaterialApp(
            key: const ValueKey<String>('capsule_home_app'),
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
            home: HomeShellPage(
              libraryStore: libStore,
              interactionStore: interactionStore,
              ritualsStore: ritualsStore,
              coupleSpaceStore: soloCoupleStore,
            ),
          ),
        );
        // 等待首页启动深链/信封检查 + 400ms 到期弹窗自动弹出
        await _pumpFrames(tester, 1200);
        _assertNoErrors(errors, 'HomeShellPage 到期胶囊信弹出前');
        expect(
          find.byKey(const Key('wax_envelope_reveal_dialog')),
          findsOneWidget,
          reason: '首页应自动弹出到期未启封胶囊信',
        );

        // 点击破蜡启封，推进 2.4s 完整开封动效进入阅读画布
        await tester.tap(find.byKey(const Key('wax_envelope_break_btn')));
        await _pumpFrames(tester, 2500);

        final p0Home = find.byKey(
          const ValueKey<String>('capsule_highlight_paragraph_0'),
        );
        expect(p0Home, findsOneWidget);
        expect(
          tester.widget<MorandiHighlightText>(p0Home).interactive,
          isTrue,
          reason: '从首页到期弹窗打开胶囊信必须传入 ritualsStore 启用持久化划重点',
        );
        final hRect = tester.getRect(p0Home);
        await tester.tapAt(Offset(hRect.left + 16, hRect.top + 8));
        await _pumpFrames(tester, 240);
        await tester.tap(
          find.byKey(const Key('morandi_highlight_color_dried_rose')),
        );
        await _pumpFrames(tester, 260);
        final persistedDue = ritualsStore.timeCapsuleById(dueCap.id)!;
        expect(
          persistedDue.highlights.length,
          1,
          reason: '首页到期弹窗划重点必须持久化保存至 RitualsStore 不丢失',
        );
        expect(persistedDue.highlights.first.colorId, 'dried_rose');
      } finally {
        FlutterError.onError = prevOnError;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      }
      _assertNoErrors(errors, '胶囊信 ritualsStore/里程碑/首页/PopScope/重播/导出防回归');
    });
  });

  group('7. Wave 3 后端红队回归（P0-02 隔离层 / P1-01 火漆与暗室 / P1-02 桥接镜像 / P1-03~08 CRDT 与防复活）', () {
    test('V113-P0-02：私享与未揭晓惊喜盲盒出站 Fail-Closed 零外发 + 入站跨层越权与已吊销设备硬拦截', () async {
      final pair = await _createPairedStores();
      final libMe = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final interMe = MemoryInteractionStore(useDetailedStorage: false);
      await libMe.load();
      await interMe.load();

      final tempDir = Directory.systemTemp.createTempSync('v113_p0_02_');
      final imgFile = File('${tempDir.path}${Platform.pathSeparator}p.png')
        ..writeAsBytesSync(_kTinyPng, flush: true);

      final personalAlbum = libMe.createAlbum(
        title: '私享手记',
        subtitle: '仅自己可见',
        date: '2026.06',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'photo_personal_1',
            assetPath: imgFile.path,
            timeLabel: '10:00',
            caption: '私享手记照片',
            aspectHint: 'portrait',
            location: '书房',
          ),
        ],
      );
      final surpriseAlbum = libMe.createAlbum(
        title: '未揭晓惊喜盲盒',
        subtitle: '待揭晓',
        date: '2026.06',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'photo_surprise_1',
            assetPath: imgFile.path,
            timeLabel: '11:00',
            caption: '盲盒照片',
            aspectHint: 'portrait',
            location: '秘密基地',
          ),
        ],
      );
      final sharedAlbum = libMe.createAlbum(
        title: '共管相册',
        subtitle: '双人可见',
        date: '2026.06',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'photo_shared_1',
            assetPath: imgFile.path,
            timeLabel: '12:00',
            caption: '共管照片',
            aspectHint: 'portrait',
            location: '海边',
          ),
        ],
      );

      final bridgeMe = CoupleLibraryBridge(
        libraryStore: libMe,
        coupleSpaceStore: pair.me,
        interactionStore: interMe,
      );
      addTearDown(() {
        bridgeMe.dispose();
        libMe.dispose();
        interMe.dispose();
        pair.me.dispose();
        pair.partner.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      await bridgeMe.setAlbumIsolation(
        albumId: personalAlbum.albumId,
        layer: SpaceIsolationLayer.personal,
      );
      await bridgeMe.setAlbumIsolation(
        albumId: surpriseAlbum.albumId,
        layer: SpaceIsolationLayer.surpriseDraft,
        surpriseTeaserTitle: '未揭晓的秘密',
      );
      await bridgeMe.setAlbumIsolation(
        albumId: sharedAlbum.albumId,
        layer: SpaceIsolationLayer.shared,
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));

      final personalPhotoId = personalAlbum.photos.first.id;
      final surprisePhotoId = surpriseAlbum.photos.first.id;
      final sharedPhotoId = sharedAlbum.photos.first.id;

      // 1) 前端门禁判定：私享/未揭晓盲盒/未知照片一律不可外发伴侣
      expect(
        pair.me.isPhotoDeliverableToPartner(
          photoId: personalPhotoId,
          albumId: personalAlbum.albumId,
        ),
        isFalse,
      );
      expect(
        pair.me.isPhotoDeliverableToPartner(
          photoId: surprisePhotoId,
          albumId: surpriseAlbum.albumId,
        ),
        isFalse,
      );
      expect(
        pair.me.isPhotoDeliverableToPartner(photoId: 'unknown_untracked_photo'),
        isFalse,
        reason: '已挂载桥接但未定位到的照片必须 Fail-Closed 绝不回落 shared',
      );
      expect(
        bridgeMe.canSyncPhotoToPartner(
          photoId: personalPhotoId,
          albumId: personalAlbum.albumId,
        ),
        isFalse,
      );
      expect(
        bridgeMe.canSyncPhotoToPartner(
          photoId: sharedPhotoId,
          albumId: sharedAlbum.albumId,
        ),
        isTrue,
      );

      // 2) 出站 Fail-Closed：对私享与盲盒照片写日记及高亮严禁外发伴侣
      await pair.me.appendExchangeDiary(
        photoId: personalPhotoId,
        entryId: 'dia_personal_secret',
        text: '这是一条仅自己可见的私密日记。',
      );
      await pair.me.appendExchangeDiary(
        photoId: surprisePhotoId,
        entryId: 'dia_surprise_secret',
        text: '这是一条未揭晓盲盒的惊喜日记。',
      );
      final personalOp = await pair.me.updateExchangeDiaryHighlights(
        photoId: personalPhotoId,
        entryId: 'dia_personal_secret',
        highlights: const <TextHighlightSpan>[
          TextHighlightSpan(start: 0, end: 6, colorId: 'dried_rose'),
        ],
      );
      final surpriseOp = await pair.me.updateExchangeDiaryHighlights(
        photoId: surprisePhotoId,
        entryId: 'dia_surprise_secret',
        highlights: const <TextHighlightSpan>[
          TextHighlightSpan(start: 0, end: 6, colorId: 'amber_wheat'),
        ],
      );
      final unknownOp = await pair.me.updateExchangeDiaryHighlights(
        photoId: 'unknown_untracked_photo',
        entryId: 'dia_unknown_secret',
        highlights: const <TextHighlightSpan>[
          TextHighlightSpan(start: 0, end: 4, colorId: 'mist_pine'),
        ],
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(personalOp?.layer, SpaceIsolationLayer.personal);
      expect(surpriseOp?.layer, SpaceIsolationLayer.surpriseDraft);
      expect(unknownOp?.layer, SpaceIsolationLayer.personal);
      expect(
        pair.partner.mergeEngine.diaryEntryById('dia_personal_secret'),
        isNull,
        reason: '私享日记与高亮绝不可泄露给伴侣',
      );
      expect(
        pair.partner.mergeEngine.diaryEntryById('dia_surprise_secret'),
        isNull,
        reason: '未揭晓惊喜盲盒日记与高亮绝不可泄露给伴侣',
      );
      expect(
        pair.partner.mergeEngine.diaryEntryById('dia_unknown_secret'),
        isNull,
        reason: '未知归属照片高亮必须 Fail-Closed 不外发',
      );

      // 3) 入站红队：伴侣伪造 layer: shared 试图跨层篡改我方私享日记高亮 -> 硬拦截
      final forgedCrossLayerOp = SyncOp(
        opId: 'op_forged_cross_layer_hl',
        spaceId: pair.me.space.spaceId,
        authorMemberId: pair.partner.myMemberId,
        deviceId: pair.partner.myDeviceId,
        hlc: const HlcTimestamp(
          physicalMs: 1765999000000,
          logicalCounter: 1,
          deviceId: 'dev_hl_ta',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'dia_personal_secret',
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'photoId': personalPhotoId,
          'highlights': const <TextHighlightSpan>[
            TextHighlightSpan(
              start: 0,
              end: 10,
              colorId: 'terracotta',
              updatedAtMs: 1765999000000,
            ),
          ].map((s) => s.toJson()).toList(),
        },
      );
      final crossLayerRes = pair.me.mergeEngine.applyOp(
        forgedCrossLayerOp,
        throwOnSecurityViolation: false,
      );
      expect(crossLayerRes.outcome, MergeApplyOutcome.blockedBySecurityGuard);
      expect(
        pair.me.mergeEngine.diaryEntryById('dia_personal_secret')!.highlights
            .first
            .colorId,
        'dried_rose',
      );

      // 4) 已吊销设备发出的 diaryHighlightUpdate 亦被引擎直接硬拦截
      final revokeOp = SyncOp(
        opId: 'op_revoke_dev_bad',
        spaceId: pair.me.space.spaceId,
        authorMemberId: pair.partner.myMemberId,
        deviceId: pair.partner.myDeviceId,
        hlc: const HlcTimestamp(
          physicalMs: 1765999001000,
          logicalCounter: 0,
          deviceId: 'dev_hl_ta',
        ),
        type: SyncOpType.deviceRevoke,
        entityId: 'dev_revoked_evil',
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{'deviceId': 'dev_revoked_evil'},
      );
      pair.me.mergeEngine.applyOp(revokeOp);
      final fromRevokedOp = SyncOp(
        opId: 'op_hl_from_revoked',
        spaceId: pair.me.space.spaceId,
        authorMemberId: pair.partner.myMemberId,
        deviceId: 'dev_revoked_evil',
        hlc: const HlcTimestamp(
          physicalMs: 1765999002000,
          logicalCounter: 0,
          deviceId: 'dev_revoked_evil',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'dia_any_shared',
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{
          'photoId': 'photo_shared',
          'highlights': <Map<String, Object?>>[
            <String, Object?>{
              'start': 0,
              'end': 3,
              'colorId': 'dried_rose',
              'updatedAtMs': 1765999002000,
            },
          ],
        },
      );
      final revokedRes = pair.me.mergeEngine.applyOp(
        fromRevokedOp,
        throwOnSecurityViolation: false,
      );
      expect(revokedRes.outcome, MergeApplyOutcome.blockedBySecurityGuard);
    });

    testWidgets('V113-P1-01：暗室移入/移出往返 + 火漆公开拆封完整保留预设悄悄话莫兰迪高亮', (
      tester,
    ) async {
      final tempDir = Directory.systemTemp.createTempSync('v113_p1_01_');
      final vaultMediaDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}vault_media',
      )..createSync(recursive: true);
      final stagingDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}staging',
      )..createSync(recursive: true);
      final restoredDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}restored',
      )..createSync(recursive: true);
      final imgFile = File('${tempDir.path}${Platform.pathSeparator}origin.png')
        ..writeAsBytesSync(_kTinyPng, flush: true);
      final unsealPhotoFile = File(
        '${tempDir.path}${Platform.pathSeparator}unsealed.png',
      )..writeAsBytesSync(_kTinyPng, flush: true);

      String? vaultStateJson;
      var vaultSeq = 0;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        final args = call.arguments is Map
            ? Map<Object?, Object?>.from(call.arguments as Map)
            : const <Object?, Object?>{};
        switch (call.method) {
          case 'getVaultStatus':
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
            vaultStateJson = (args['json'] as String?) ?? '';
            return true;
          case 'beginTransferJournal':
          case 'updateTransferJournal':
          case 'completeTransferJournal':
          case 'cleanupStagedTransferFiles':
            return true;
          case 'readTransferJournals':
            return const <Object?>[];
          case 'stageEncryptFileIntoVault':
            final src = File((args['sourcePath'] as String?) ?? '');
            final bytes = src.existsSync()
                ? src.readAsBytesSync()
                : Uint8List.fromList(_kTinyPng);
            final name = 'vt_hl_${++vaultSeq}.wyvm';
            final staged = File(
              '${stagingDir.path}${Platform.pathSeparator}$name',
            )..writeAsBytesSync(bytes, flush: true);
            return <String, Object?>{
              'vaultFileName': name,
              'fileSizeBytes': bytes.length,
              'stagedPath': staged.path,
            };
          case 'publishStagedVaultFiles':
            final names =
                (args['vaultFileNames'] as List?)?.cast<String>() ??
                const <String>[];
            for (final name in names) {
              final s = File(
                '${stagingDir.path}${Platform.pathSeparator}$name',
              );
              final t = File(
                '${vaultMediaDir.path}${Platform.pathSeparator}$name',
              );
              if (s.existsSync()) {
                s.renameSync(t.path);
              }
            }
            return true;
          case 'stageDecryptFileFromVault':
            final vName = (args['vaultFileName'] as String?) ?? '';
            final vFile = File(
              '${vaultMediaDir.path}${Platform.pathSeparator}$vName',
            );
            final bytes = vFile.existsSync()
                ? vFile.readAsBytesSync()
                : Uint8List.fromList(_kTinyPng);
            final outName = 'vr_hl_${++vaultSeq}.png';
            final staged = File(
              '${stagingDir.path}${Platform.pathSeparator}$outName',
            )..writeAsBytesSync(bytes, flush: true);
            final target = File(
              '${restoredDir.path}${Platform.pathSeparator}$outName',
            );
            return <String, Object?>{
              'stagedPath': staged.path,
              'targetPath': target.path,
              'fileSizeBytes': bytes.length,
            };
          case 'commitStagedRestoredFiles':
            final files = (args['files'] as List?) ?? const <Object?>[];
            final committed = <String>[];
            for (final raw in files) {
              if (raw is! Map) continue;
              final sp = (raw['stagedPath'] as String?) ?? '';
              final tp = (raw['targetPath'] as String?) ?? '';
              if (tp.isEmpty) continue;
              if (File(sp).existsSync()) {
                File(sp).renameSync(tp);
              }
              committed.add(tp);
            }
            return committed;
          case 'deleteVaultMedia':
            return true;
          default:
            return null;
        }
      });

      final libStore = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final interStore = MemoryInteractionStore(useDetailedStorage: false);
      final ritualsStore = RitualsStore();
      final vaultStore = VaultStore(
        service: VaultService(channel: _vaultChannel),
      );
      addTearDown(() {
        vaultStore.dispose();
        ritualsStore.dispose();
        interStore.dispose();
        libStore.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });
      await libStore.load();
      await interStore.load();
      await ritualsStore.load();
      await vaultStore.unlockWithPin('123456');

      const presetWhisper = WhisperNote(
        author: '预设手记',
        text: '海风记住这一瞬间的晚霞，也记住你笑起来的样子。',
        timeLabel: '18:20',
        isUserCreated: false,
      );
      const presetSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 11,
          colorId: 'dried_rose',
          updatedAtMs: 8001,
        ),
      ];
      final sourceAlbum = libStore.createAlbum(
        title: '暗室往返册',
        subtitle: '测试',
        date: '2026.06',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'photo_vault_preset_1',
            assetPath: imgFile.path,
            timeLabel: '18:20',
            caption: '洱海晚霞',
            aspectHint: 'portrait',
            location: '洱海',
            presetWhispers: const <WhisperNote>[presetWhisper],
          ),
        ],
      );
      final withPreset = sourceAlbum.photos.first;
      interStore.updateWhisperHighlights(
        photoId: withPreset.id,
        note: presetWhisper,
        highlights: presetSpans,
      );
      expect(
        interStore.whisperHighlightsFor(withPreset.id, presetWhisper),
        presetSpans,
      );

      // Part 1: 移入暗室 -> 公开库清除 -> 暗室记录保留预设悄悄话高亮 -> 移出暗室完整恢复
      final moved = await vaultStore.movePhotosToVault(
        libraryStore: libStore,
        interactionStore: interStore,
        sourceAlbumId: sourceAlbum.albumId,
        photoIds: <String>[withPreset.id],
      );
      expect(moved.length, 1);
      expect(
        moved.first.presetWhispers.first.highlights,
        presetSpans,
        reason: '移入暗室构造 VaultPhotoItem 必须完整携带预设悄悄话高亮加密落盘',
      );
      expect(
        interStore.whisperHighlightsFor(withPreset.id, presetWhisper),
        isEmpty,
        reason: '移入暗室后公开库不应残留该照片高亮',
      );

      final restoredPhotos = await vaultStore.restorePhotosFromVault(
        libraryStore: libStore,
        interactionStore: interStore,
        vaultItemIds: <String>[moved.first.id],
      );
      expect(restoredPhotos.length, 1);
      final restored = restoredPhotos.first;
      expect(
        interStore.whisperHighlightsFor(restored.id, presetWhisper),
        presetSpans,
        reason: '移出暗室还原必须无损恢复预设悄悄话的莫兰迪高亮',
      );

      // Part 2: 火漆公开拆封（WaxEnvelopeUnsealPage._remapInteractionsSnapshot）重映射预设悄悄话高亮
      const envPreset = WhisperNote(
        author: '火漆来信',
        text: '跨越山海寄来的这句悄悄话，拆封后荧光笔仍在。',
        timeLabel: '21:00',
        isUserCreated: false,
      );
      const envSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 12,
          colorId: 'sea_salt_blue',
          updatedAtMs: 9001,
        ),
      ];
      final envAlbumPayload = AlbumModel(
        albumId: 'env_alb_src',
        title: '火漆海风集',
        date: '2026.06',
        subtitle: '伴侣来信',
        coupleLabel: '阿柠 & 林深',
        coverPhotoId: 'env_old_photo_id',
        closingLine: '山海有信',
        photos: <PhotoItem>[
          PhotoItem(
            id: 'env_old_photo_id',
            assetPath: unsealPhotoFile.path,
            timeLabel: '21:00',
            caption: '火漆拆封测试',
            aspectHint: 'portrait',
            presetWhispers: const <WhisperNote>[envPreset],
          ),
        ],
      );
      final envWhispersPayload = <String, dynamic>{
        'hearts': <String, int>{'env_old_photo_id': 2},
        'whispers': <String, List<Map<String, dynamic>>>{},
        'whisperHighlights': <String, Map<String, List<Map<String, dynamic>>>>{
          'env_old_photo_id': <String, List<Map<String, dynamic>>>{
            MemoryInteractionStore.whisperNoteKey(envPreset): envSpans
                .map((s) => s.toJson())
                .toList(growable: false),
          },
        },
      };

      messenger.setMockMethodCallHandler(_envelopeChannel, (call) async {
        switch (call.method) {
          case 'inspectEnvelope':
            return <String, Object?>{
              'status': 'ready',
              'sessionId': 'sess_hl_unseal',
              'packageType': 'album',
              'encrypted': false,
              'photoCount': 1,
              'motionCount': 0,
              'whisperCount': 1,
              'hasBgm': false,
              'estimatedBytes': 4096,
              'coverMeta': <String, Object?>{
                'albumTitle': '火漆海风集',
                'senderLabel': '阿柠',
                'greeting': '请查收带高亮的纪念册',
                'themeId': 'warm_paper',
              },
            };
          case 'commitEnvelopeImport':
            return <String, Object?>{
              'status': 'success',
              'packageType': 'album',
              'albumPayloadJson': jsonEncode(envAlbumPayload.toJson()),
              'whispersJson': jsonEncode(envWhispersPayload),
              'importedPhotoFiles': <String, String>{
                unsealPhotoFile.path: unsealPhotoFile.path,
              },
              'importedMotionFiles': <String, String>{},
              'importedVoiceFiles': <String, String>{},
              'skippedDuplicateCount': 0,
            };
          case 'cleanupEnvelopeSession':
          case 'cancelEnvelopeSession':
            return true;
          default:
            return null;
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: WaxEnvelopeUnsealPage(
            theme: AdaptivePhotoTheme.fromGalleryTheme(
              themeId: GalleryThemeId.warmPaper,
              ambientTintEnabled: false,
            ),
            libraryStore: libStore,
            interactionStore: interStore,
            ritualsStore: ritualsStore,
            vaultStore: vaultStore,
            initialUri: 'content://test/hl.withyou-album',
          ),
        ),
      );
      await _pumpFrames(tester, 360);
      expect(find.byKey(const Key('wax_unseal_commit_album_btn')), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('wax_unseal_commit_album_btn')),
      );
      await tester.tap(find.byKey(const Key('wax_unseal_commit_album_btn')));
      await _pumpFrames(tester, 500);

      final importedAlbum = libStore.albums.firstWhere(
        (a) => a.title == '火漆海风集',
      );
      final importedPhoto = importedAlbum.photos.first;
      expect(
        interStore.whisperHighlightsFor(importedPhoto.id, envPreset),
        envSpans,
        reason: '火漆公开拆封必须将 whisperHighlights 重映射至新 photoId 并无损恢复',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });

    test('V113-P1-02：CoupleLibraryBridge 收到远端 diaryHighlightUpdate 自动镜像回写 MemoryInteractionStore 并持久化', () async {
      final pair = await _createPairedStores();
      final libMe = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final libTa = AlbumLibraryStore(
        extractPalette: _stubPalette,
        useDetailedStorage: false,
      );
      final interMe = MemoryInteractionStore(useDetailedStorage: false);
      final interTa = MemoryInteractionStore(useDetailedStorage: false);
      await libMe.load();
      await libTa.load();
      await interMe.load();
      await interTa.load();

      final tempDir = Directory.systemTemp.createTempSync('v113_p1_02_');
      final imgFile = File('${tempDir.path}${Platform.pathSeparator}bridge.png')
        ..writeAsBytesSync(_kTinyPng, flush: true);

      final bridgeMe = CoupleLibraryBridge(
        libraryStore: libMe,
        coupleSpaceStore: pair.me,
        interactionStore: interMe,
      );
      final bridgeTa = CoupleLibraryBridge(
        libraryStore: libTa,
        coupleSpaceStore: pair.partner,
        interactionStore: interTa,
      );
      addTearDown(() {
        bridgeMe.dispose();
        bridgeTa.dispose();
        libMe.dispose();
        libTa.dispose();
        interMe.dispose();
        interTa.dispose();
        pair.me.dispose();
        pair.partner.dispose();
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final sharedAlbum = libMe.createAlbum(
        title: '双人桥接册',
        subtitle: '共享',
        date: '2026.06',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'photo_bridge_1',
            assetPath: imgFile.path,
            timeLabel: '19:30',
            caption: '西湖晚霞',
            aspectHint: 'landscape',
            location: '杭州',
          ),
        ],
      );
      final photoId = sharedAlbum.photos.first.id;
      await bridgeMe.flushPendingBridgeTasks();
      await bridgeMe.setAlbumIsolation(
        albumId: sharedAlbum.albumId,
        layer: SpaceIsolationLayer.shared,
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await bridgeMe.addWhisperAndSync(
        albumId: sharedAlbum.albumId,
        photoId: photoId,
        author: '林深',
        text: '雨停的时候，我们一起去看西湖晚霞。',
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      final syncedEntries = pair.partner.mergeEngine.diaryEntriesForPhoto(
        photoId,
      );
      expect(syncedEntries.length, 1);
      final sharedEntryId = syncedEntries.first.entryId;

      // 伴侣端标亮重点句子
      const partnerSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 6,
          end: 16,
          colorId: 'amber_wheat',
          updatedAtMs: 7001,
        ),
      ];
      await pair.partner.updateExchangeDiaryHighlights(
        photoId: photoId,
        entryId: sharedEntryId,
        highlights: partnerSpans,
      );
      await Future<void>.delayed(const Duration(milliseconds: 60));

      // 我方 MemoryInteractionStore 必须已通过 CoupleLibraryBridge 自动镜像回写
      final meWhisper = interMe.findUserWhisperByNoteId(photoId, sharedEntryId);
      expect(meWhisper, isNotNull);
      expect(
        interMe.whisperHighlightsFor(photoId, meWhisper!),
        partnerSpans,
        reason: 'CoupleLibraryBridge 必须把远端 diaryHighlightUpdate 镜像回写到 MemoryInteractionStore',
      );

      // 落盘冷启重读验证持久化一致
      await interMe.flush();
      final reloaded = MemoryInteractionStore(useDetailedStorage: false);
      await reloaded.load();
      addTearDown(reloaded.dispose);
      final reloadedNote = reloaded.findUserWhisperByNoteId(
        photoId,
        sharedEntryId,
      )!;
      expect(
        reloaded.whisperHighlightsFor(photoId, reloadedNote),
        partnerSpans,
      );
    });

    test('V113-P1-03/04/05/08：CRDT 2-span 交换律反例、1500 段 DoS 截断、离线并发分句并集、未知非空 colorId 防误擦除', () {
      // 1) V113-P1-03：2-span 越界相邻同色乱序到达严守 CRDT 交换律
      const shortText = '十个字日记正文在这里'; // length == 10
      final opDiary = SyncOp(
        opId: 'op_comm_diary',
        spaceId: 'sp_comm',
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        hlc: const HlcTimestamp(
          physicalMs: 1000,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryAppend,
        entityId: 'entry_comm',
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{
          'photoId': 'photo_comm',
          'text': shortText,
        },
      );
      final opTwoSpans = SyncOp(
        opId: 'op_comm_hl',
        spaceId: 'sp_comm',
        authorMemberId: 'mem_b',
        deviceId: 'dev_b',
        hlc: const HlcTimestamp(
          physicalMs: 2000,
          logicalCounter: 0,
          deviceId: 'dev_b',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_comm',
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'photoId': 'photo_comm',
          'highlights': const <TextHighlightSpan>[
            TextHighlightSpan(
              start: 5,
              end: 10,
              colorId: 'dried_rose',
              updatedAtMs: 100,
            ),
            TextHighlightSpan(
              start: 10,
              end: 15,
              colorId: 'dried_rose',
              updatedAtMs: 200,
            ),
          ].map((s) => s.toJson()).toList(),
        },
      );
      final orderedEngine = CoupleSyncMergeEngine()
        ..applyOp(opDiary)
        ..applyOp(opTwoSpans);
      final outOfOrderEngine = CoupleSyncMergeEngine()
        ..applyOp(opTwoSpans)
        ..applyOp(opDiary);
      expect(
        orderedEngine.diaryEntryById('entry_comm'),
        outOfOrderEngine.diaryEntryById('entry_comm'),
      );
      expect(
        orderedEngine.diaryEntryById('entry_comm')!.highlights.first.updatedAtMs,
        100,
      );
      expect(
        orderedEngine.computeDeterministicDigest(),
        outOfOrderEngine.computeDeterministicDigest(),
        reason: '乱序 pending 严禁提前预合并，双端指纹必须 100% 比特一致',
      );

      // 2) V113-P1-04：1500 段 DoS 截断 + SyncSecurityGuard 集合上限 + pending 有界 256
      final dosRaw = List<Map<String, Object?>>.generate(
        1500,
        (i) => <String, Object?>{
          'start': i % 200,
          'end': (i % 200) + 3,
          'colorId': i.isEven ? 'dried_rose' : 'mist_pine',
          'updatedAtMs': i + 1,
        },
      )..add(<String, Object?>{
          'start': 0,
          'end': 1e18,
          'colorId': 'amber_wheat',
          'updatedAtMs': 99999,
        });
      final sw = Stopwatch()..start();
      final dosParsed = TextHighlightSpan.parseList(dosRaw, textLength: 500);
      sw.stop();
      expect(dosParsed.length, lessThanOrEqualTo(TextHighlightSpan.maxSpansPerEntry));
      expect(sw.elapsedMilliseconds, lessThan(200));

      final hugeOp = SyncOp(
        opId: 'op_dos_huge',
        spaceId: 'sp_dos',
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        hlc: const HlcTimestamp(
          physicalMs: 3000,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_dos',
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{'highlights': dosRaw},
      );
      expect(SyncSecurityGuard.validateOp(hugeOp).isAllowed, isFalse);

      final pendingFloodEngine = CoupleSyncMergeEngine();
      for (var i = 0; i < 300; i++) {
        pendingFloodEngine.applyOp(
          SyncOp(
            opId: 'op_pf_$i',
            spaceId: 'sp_pf',
            authorMemberId: 'mem_a',
            deviceId: 'dev_a',
            hlc: HlcTimestamp(
              physicalMs: 1000 + i,
              logicalCounter: 0,
              deviceId: 'dev_a',
            ),
            type: SyncOpType.diaryHighlightUpdate,
            entityId: 'ghost_entry_$i',
            layer: SpaceIsolationLayer.shared,
            payload: const <String, Object?>{
              'highlights': <Map<String, Object?>>[
                <String, Object?>{
                  'start': 0,
                  'end': 3,
                  'colorId': 'dried_rose',
                  'updatedAtMs': 100,
                },
              ],
            },
          ),
        );
      }
      final floodSnap = pendingFloodEngine.exportSnapshot();
      final pendingMap = floodSnap['pendingDiaryHighlights'] as Map;
      expect(
        pendingMap.length,
        lessThanOrEqualTo(CoupleSyncMergeEngine.maxPendingDiaryHighlightEntries),
      );

      // 3) V113-P1-05：双人离线并发标亮无冲突分句取并集，不互相抹除，且双端指纹一致
      final opAlice = SyncOp(
        opId: 'op_conc_alice',
        spaceId: 'sp_comm',
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        hlc: const HlcTimestamp(
          physicalMs: 2100,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_comm',
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'photoId': 'photo_comm',
          'highlights': const <TextHighlightSpan>[
            TextHighlightSpan(
              start: 0,
              end: 4,
              colorId: 'dried_rose',
              updatedAtMs: 2100,
            ),
          ].map((s) => s.toJson()).toList(),
        },
      );
      final opBob = SyncOp(
        opId: 'op_conc_bob',
        spaceId: 'sp_comm',
        authorMemberId: 'mem_b',
        deviceId: 'dev_b',
        hlc: const HlcTimestamp(
          physicalMs: 2200,
          logicalCounter: 0,
          deviceId: 'dev_b',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_comm',
        layer: SpaceIsolationLayer.shared,
        payload: <String, Object?>{
          'photoId': 'photo_comm',
          'highlights': const <TextHighlightSpan>[
            TextHighlightSpan(
              start: 6,
              end: 10,
              colorId: 'sea_salt_blue',
              updatedAtMs: 2200,
            ),
          ].map((s) => s.toJson()).toList(),
        },
      );
      final engAB = CoupleSyncMergeEngine()
        ..applyOp(opDiary)
        ..applyOp(opAlice)
        ..applyOp(opBob);
      final engBA = CoupleSyncMergeEngine()
        ..applyOp(opDiary)
        ..applyOp(opBob)
        ..applyOp(opAlice);
      final spansAB = engAB.diaryEntryById('entry_comm')!.highlights;
      final spansBA = engBA.diaryEntryById('entry_comm')!.highlights;
      expect(spansAB.length, 2, reason: '离线并发无冲突分句必须保留双方并集');
      expect(spansAB[0].colorId, 'dried_rose');
      expect(spansAB[1].colorId, 'sea_salt_blue');
      expect(spansAB, spansBA);
      expect(
        engAB.computeDeterministicDigest(),
        engBA.computeDeterministicDigest(),
      );

      // 显式全空清空（更新的 HLC）精准生效
      final opClearAll = SyncOp(
        opId: 'op_conc_clear',
        spaceId: 'sp_comm',
        authorMemberId: 'mem_a',
        deviceId: 'dev_a',
        hlc: const HlcTimestamp(
          physicalMs: 3500,
          logicalCounter: 0,
          deviceId: 'dev_a',
        ),
        type: SyncOpType.diaryHighlightUpdate,
        entityId: 'entry_comm',
        layer: SpaceIsolationLayer.shared,
        payload: const <String, Object?>{
          'photoId': 'photo_comm',
          'highlights': <Object?>[],
        },
      );
      engAB.applyOp(opClearAll);
      engBA.applyOp(opClearAll);
      expect(engAB.diaryEntryById('entry_comm')!.highlights, isEmpty);
      expect(engBA.diaryEntryById('entry_comm')!.highlights, isEmpty);

      // 4) V113-P1-08：applyRange 传入非空未知 colorId 绝不误擦除已有合法高亮
      const existing = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 6,
          colorId: 'dried_rose',
          updatedAtMs: 100,
        ),
      ];
      final preserved = TextHighlightSpan.applyRange(
        existing,
        start: 0,
        end: 6,
        textLength: 10,
        colorId: 'unknown_future_palette_v12',
      );
      expect(
        preserved,
        existing,
        reason: '未知非空色板 ID 必须安全忽略，绝不可先挖空误擦除已有高亮',
      );
    });

    test('V113-P1-06：同分钟同文案两条悄悄话不串台 + 清空预设与磁盘高亮重启后绝不僵尸复活', () async {
      // 1) 同分钟同文案两条悄悄话独立高亮零串台
      final store1 = MemoryInteractionStore(useDetailedStorage: false);
      await store1.load();
      store1.addWhisper(photoId: 'p_dup', author: '林深', text: '好想你');
      store1.addWhisper(photoId: 'p_dup', author: '林深', text: '好想你');
      final notes = store1.userWhispersFor('p_dup').toList();
      expect(notes.length, 2);
      expect(notes[0].noteId, isNotEmpty);
      expect(notes[1].noteId, isNotEmpty);
      expect(notes[0].noteId, isNot(notes[1].noteId));
      expect(
        MemoryInteractionStore.whisperNoteKey(notes[0]),
        isNot(MemoryInteractionStore.whisperNoteKey(notes[1])),
      );

      const secondSpans = <TextHighlightSpan>[
        TextHighlightSpan(
          start: 0,
          end: 3,
          colorId: 'amber_wheat',
          updatedAtMs: 500,
        ),
      ];
      store1.updateWhisperHighlights(
        photoId: 'p_dup',
        note: notes[1],
        highlights: secondSpans,
      );
      expect(store1.whisperHighlightsFor('p_dup', notes[0]), isEmpty);
      expect(store1.whisperHighlightsFor('p_dup', notes[1]), secondSpans);

      // 2) 自带初始高亮的预设悄悄话被清空后，立即与冷启重启后均绝不复活
      const presetWithInit = WhisperNote(
        author: '预设手记',
        text: '初始自带高亮的悄悄话',
        timeLabel: '09:00',
        isUserCreated: false,
        highlights: <TextHighlightSpan>[
          TextHighlightSpan(
            start: 0,
            end: 4,
            colorId: 'dried_rose',
            updatedAtMs: 10,
          ),
        ],
      );
      expect(
        store1.whisperHighlightsFor('p_dup', presetWithInit).length,
        1,
      );
      store1.updateWhisperHighlights(
        photoId: 'p_dup',
        note: presetWithInit,
        highlights: const <TextHighlightSpan>[],
      );
      expect(
        store1.whisperHighlightsFor('p_dup', presetWithInit),
        isEmpty,
        reason: '清空自带初始高亮的预设悄悄话后不得回落复活',
      );
      await store1.flush();
      store1.dispose();

      final store2 = MemoryInteractionStore(useDetailedStorage: false);
      await store2.load();
      addTearDown(store2.dispose);
      expect(
        store2.whisperHighlightsFor('p_dup', presetWithInit),
        isEmpty,
        reason: '冷启重读后显式清空墓碑必须继续阻止预设初始高亮复活',
      );

      // 3) 冷启读盘完成前抢先清空某条磁盘已有高亮，await load() 绝不把旧高亮复活回内存
      final store3 = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(store3.dispose);
      store3.updateWhisperHighlights(
        photoId: 'p_dup',
        note: notes[1],
        highlights: const <TextHighlightSpan>[],
      );
      await store3.load();
      expect(
        store3.whisperHighlightsFor('p_dup', notes[1]),
        isEmpty,
        reason: '冷启 load() 合并磁盘旧高亮时必须尊重读盘前的显式清空墓碑',
      );
    });
  });
}
