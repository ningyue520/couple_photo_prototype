import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/inline_phrase_filter_bar.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/optical_surface_card.dart';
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
const MethodChannel _coupleSyncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);

Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  const step = 50;
  for (var elapsed = 0; elapsed < ms; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner, MockSyncRelayHub hub})>
_createPairedCoupleStores() async {
  var clock = 1765000000000;
  int nextNow() {
    clock += 1000;
    return clock;
  }

  final hub = MockSyncRelayHub(nowMsProvider: nextNow);
  final me = CoupleSpaceStore(
    initialMemberId: 'mem_me_phrase',
    initialDeviceId: 'dev_me_phrase',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    initialMemberId: 'mem_ta_phrase',
    initialDeviceId: 'dev_ta_phrase',
    initialDisplayName: '陈屿',
    initialDeviceName: '陈屿的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );

  final invite = await me.createWaxPairingInvite(spaceName: '京都秋日画廊');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
  final receipt = partner.buildPartnerPairingReceipt()!;
  me.completePairingWithReceipt(receipt);

  final tMe = hub.attachDevice(deviceId: me.myDeviceId);
  final tTa = hub.attachDevice(deviceId: partner.myDeviceId);
  await me.connectTransport(tMe);
  await partner.connectTransport(tTa);
  return (me: me, partner: partner, hub: hub);
}

({AlbumLibraryStore lib, MemoryInteractionStore mem}) _seedSearchStores() {
  final lib = AlbumLibraryStore();
  final mem = MemoryInteractionStore();
  return (lib: lib, mem: mem);
}

Future<void> _populateSampleLibrary(
  AlbumLibraryStore lib,
  MemoryInteractionStore mem, {
  String longLocation = '大理洱海',
}) async {
  await lib.load();
  await mem.load();

  lib.createAlbum(
    title: '京都秋日行',
    category: '旅行',
    initialPhotos: <PhotoItem>[
      const PhotoItem(
        id: 'p_kyoto_2025_mutual',
        assetPath: '/tmp/kyoto_maple.jpg',
        timeLabel: '16:20',
        dateLabel: '2025.11.14',
        caption: '岚山枫叶牵手',
        location: '京都',
        aspectHint: 'portrait',
        primaryAuraHex: '#DE8544',
        highlightAuraHex: '#F2A663',
        isLightTone: false,
        faceCount: 2,
        autoTags: <String>['couple', 'scenery'],
      ),
      const PhotoItem(
        id: 'p_kyoto_2025_voice',
        assetPath: '/tmp/kyoto_duckriver.jpg',
        timeLabel: '17:45',
        dateLabel: '2025.11.16',
        caption: '鸭川黄昏留声',
        location: '京都',
        aspectHint: 'portrait',
        primaryAuraHex: '#4E82AD',
        highlightAuraHex: '#79ACD4',
        isLightTone: false,
        autoTags: <String>['scenery'],
      ),
      PhotoItem(
        id: 'p_kyoto_2025_whisper',
        assetPath: '/tmp/kyoto_night.jpg',
        timeLabel: '20:10',
        dateLabel: '2025.11.17',
        caption: '花见小路夜灯',
        location: '京都',
        aspectHint: 'portrait',
        primaryAuraHex: '#334366',
        highlightAuraHex: '#6A7FA8',
        isLightTone: false,
        presetWhispers: const <WhisperNote>[
          WhisperNote(
            author: '我',
            text: '石板路灯影真温柔',
            timeLabel: '20:15',
          ),
        ],
      ),
      PhotoItem(
        id: 'p_dali_2024_motion',
        assetPath: '/tmp/dali_live.jpg',
        timeLabel: '18:30',
        dateLabel: '2024.08.08',
        caption: '洱海微风实况',
        location: longLocation,
        aspectHint: 'landscape',
        primaryAuraHex: '#5D8AA8',
        highlightAuraHex: '#92B7D1',
        isLightTone: false,
        mediaType: 'motion_photo',
        motionVideoPath: '/tmp/dali_live.mp4',
        autoTags: <String>['scenery'],
      ),
      const PhotoItem(
        id: 'p_qingdao_2024_plain',
        assetPath: '/tmp/qingdao_coast.jpg',
        timeLabel: '10:05',
        dateLabel: '2024.05.01',
        caption: '八大关海风',
        location: '',
        resolvedCity: '青岛',
        aspectHint: 'portrait',
        primaryAuraHex: '#5E8B6E',
        highlightAuraHex: '#94BA9F',
        isLightTone: true,
      ),
    ],
  );

  // 给京都挚爱照添加单机心动（单机精选），给鸭川照挂载留声
  mem.addHeart('p_kyoto_2025_mutual');
  mem.setVoiceNote(
    'p_kyoto_2025_voice',
    VoiceNoteAttachment(
      voiceFileName: 'vn_kyoto_river.m4a',
      durationMs: 5100,
      waveformBars: const <double>[0.3, 0.7, 0.5, 0.8],
      recordedAtMs: 1763286300000,
      authorLabel: '我',
      fileSizeBytes: 28000,
    ),
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Map<String, String> disk;

  setUp(() {
    disk = <String, String>{};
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
      return <String, dynamic>{'engine': 'fts5', 'matches': <dynamic>[]};
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_coupleSyncChannel, (_) async {
      throw MissingPluginException('test pure-memory sync fallback');
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_visionChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_coupleSyncChannel, null);
  });

  group('1. InlinePhraseCatalog 离线提取与暗室/回收站零泄露', () {
    test('按年份降序、地点频次降序提取真实目录，支持 resolvedCity 回退并隔离暗室与回收站', () {
      const album = AlbumModel(
        albumId: 'alb_1',
        title: '四季足迹',
        date: '2025.11.14',
        subtitle: '',
        coupleLabel: '我们',
        coverPhotoId: 'p1',
        closingLine: '',
        photos: <PhotoItem>[
          PhotoItem(
            id: 'p1',
            assetPath: '/tmp/a.jpg',
            timeLabel: '10:00',
            dateLabel: '2025.11.14',
            caption: '京都红叶',
            location: '京都',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'p2',
            assetPath: '/tmp/b.jpg',
            timeLabel: '12:00',
            dateLabel: '2025.11.15',
            caption: '京都庭院',
            location: '京都',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'p3',
            assetPath: '/tmp/c.jpg',
            timeLabel: '16:00',
            dateLabel: '2024.06.01',
            caption: '海滨栈道',
            location: '',
            resolvedCity: '青岛',
            aspectHint: 'landscape',
          ),
          PhotoItem(
            id: 'p_trashed',
            assetPath: '/tmp/trash.jpg',
            timeLabel: '09:00',
            dateLabel: '2022.01.01',
            caption: '已删草稿',
            location: '绝密回收站地点',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'p_vault',
            assetPath: '/data/files/private_vault/secret.wyv',
            timeLabel: '22:00',
            dateLabel: '2021.02.02',
            caption: '私密暗室照',
            location: '绝密暗室地点',
            aspectHint: 'portrait',
          ),
        ],
      );

      final entries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      final catalog = InlinePhraseCatalog.extract(
        orderedEntries: entries,
        trashedPhotoIds: const <String>{'p_trashed'},
      );

      expect(catalog.totalPublicPhotoCount, 3);
      expect(
        catalog.yearOptions.map((o) => o.label).toList(),
        <String>['全部年份', '2025年', '2024年'],
      );
      expect(catalog.yearOptions[1].count, 2);
      expect(catalog.yearOptions[2].count, 1);

      expect(
        catalog.locationOptions.map((o) => o.label).toList(),
        <String>['全部地点', '京都', '青岛'],
      );
      expect(
        catalog.locationOptions.any((o) => o.label.contains('绝密')),
        isFalse,
      );
      expect(
        catalog.yearOptions.any((o) => o.value == 2022 || o.value == 2021),
        isFalse,
      );
    });
  });

  group('2. InlinePhraseFilterBar 单点展开贴靠直选、全维度与 reduceMotion 瞬切', () {
    testWidgets('单点整个活字胶囊展开贴靠列表直选、包含双人合照及清空筛选', (tester) async {
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      const catalog = InlinePhraseCatalog(
        yearOptions: <InlinePhraseOption<int?>>[
          InlinePhraseOption<int?>(value: null, label: '全部年份', count: 5),
          InlinePhraseOption<int?>(value: 2025, label: '2025年', count: 3),
          InlinePhraseOption<int?>(value: 2024, label: '2024年', count: 2),
        ],
        locationOptions: <InlinePhraseOption<String?>>[
          InlinePhraseOption<String?>(value: null, label: '全部地点', count: 5),
          InlinePhraseOption<String?>(value: '京都', label: '京都', count: 3),
          InlinePhraseOption<String?>(value: '大理洱海', label: '大理洱海', count: 2),
        ],
        totalPublicPhotoCount: 5,
      );

      var currentFilter = InlinePhraseFilter.empty;
      var matchedCount = 5;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: InlinePhraseFilterBar(
                    theme: theme,
                    value: currentFilter,
                    catalog: catalog,
                    matchedCount: matchedCount,
                    onChanged: (next) {
                      setState(() {
                        currentFilter = next;
                        if (next.year == 2025 && next.location == '京都') {
                          matchedCount = next.moment == InlinePhraseMoment.mutualLove
                              ? 1
                              : 3;
                        } else if (next.year == 2025) {
                          matchedCount = 3;
                        } else if (next.year == 2024) {
                          matchedCount = 2;
                        } else {
                          matchedCount = 5;
                        }
                      });
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 200);

      // V11.7 移除非交互粗边「自然语检索」伪按钮胶囊，直接突出自然语活字筛选句
      expect(
        find.byKey(const Key('inline_phrase_eyebrow_badge')),
        findsNothing,
      );
      expect(find.text('自然语检索'), findsNothing);
      expect(find.text('全部年份'), findsOneWidget);
      expect(find.text('全部地点'), findsOneWidget);
      expect(find.text('全部瞬间'), findsOneWidget);
      expect(find.textContaining('已找到 5 张回忆'), findsOneWidget);

      // 1) 单点整个年份胶囊直接展开贴靠列表，直选 2025年 后自动收起
      await tester.tap(find.byKey(const Key('inline_phrase_slot_year')));
      await _pumpFrames(tester, 280);
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2025')),
      );
      await _pumpFrames(tester, 300);
      expect(currentFilter.year, 2025);
      expect(find.text('2025年'), findsOneWidget);
      expect(find.textContaining('已找到 3 张回忆'), findsOneWidget);
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsNothing,
      );

      // 2) 再次点击年份胶囊切到 2024年，再切回 2025年
      await tester.tap(find.byKey(const Key('inline_phrase_slot_year')));
      await _pumpFrames(tester, 280);
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2024')),
      );
      await _pumpFrames(tester, 300);
      expect(currentFilter.year, 2024);
      expect(find.text('2024年'), findsOneWidget);
      expect(find.textContaining('已找到 2 张回忆'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('inline_phrase_picker_trigger_year')),
      );
      await _pumpFrames(tester, 280);
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2025')),
      );
      await _pumpFrames(tester, 280);
      expect(currentFilter.year, 2025);
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsNothing,
      );

      // 3) 单点地点胶囊唤起贴靠选择列表并直选「京都」
      await tester.tap(
        find.byKey(const Key('inline_phrase_slot_location')),
      );
      await _pumpFrames(tester, 280);
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_location_京都')),
      );
      await _pumpFrames(tester, 280);
      expect(currentFilter.location, '京都');

      // 4) 单点瞬间胶囊展开贴靠列表，确认「双人合照」存在并直选「双人挚爱」
      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 280);
      expect(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_couple_photo'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_mutual_love'),
        ),
      );
      await _pumpFrames(tester, 300);
      expect(currentFilter.moment, InlinePhraseMoment.mutualLove);
      expect(find.text('双人挚爱'), findsOneWidget);
      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);

      // 5) 点击「清空筛选」回到全默认态
      await tester.tap(find.byKey(const Key('inline_phrase_reset_btn')));
      await _pumpFrames(tester, 300);
      expect(currentFilter.isEmpty, isTrue);
      expect(find.text('全部年份'), findsOneWidget);
      expect(find.text('全部地点'), findsOneWidget);
      expect(find.text('全部瞬间'), findsOneWidget);
      expect(find.textContaining('已找到 5 张回忆'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('reduceMotion 开启时所有活字变形退化为 Duration.zero 无过冲瞬切', (
      tester,
    ) async {
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      const catalog = InlinePhraseCatalog(
        yearOptions: <InlinePhraseOption<int?>>[
          InlinePhraseOption<int?>(value: null, label: '全部年份', count: 2),
          InlinePhraseOption<int?>(value: 2025, label: '2025年', count: 2),
        ],
        locationOptions: <InlinePhraseOption<String?>>[
          InlinePhraseOption<String?>(value: null, label: '全部地点', count: 2),
          InlinePhraseOption<String?>(value: '京都', label: '京都', count: 2),
        ],
        totalPublicPhotoCount: 2,
      );

      var filter = InlinePhraseFilter.empty;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => InlinePhraseFilterBar(
                theme: theme,
                value: filter,
                catalog: catalog,
                matchedCount: 2,
                onChanged: (next) => setState(() => filter = next),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 校验 reduceMotion 下跳过 AnimatedSize 且 AnimatedSwitcher 均已零时长退化
      expect(find.byType(AnimatedSize), findsNothing);
      final switchers = tester
          .widgetList<AnimatedSwitcher>(find.byType(AnimatedSwitcher))
          .toList();
      expect(switchers, isNotEmpty);
      expect(switchers.every((w) => w.duration == Duration.zero), isTrue);

      // 仅 pump 单帧即可展开贴靠面板并直选 2025年，无过冲、零异常
      await tester.tap(find.byKey(const Key('inline_phrase_slot_year')));
      await tester.pump();
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2025')),
      );
      await tester.pump();
      expect(find.text('2025年'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.byKey(const Key('inline_phrase_slot_moment')),
      );
      await tester.pump();
      expect(
        find.byKey(const Key('inline_phrase_anchored_picker')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('3. showMemorySearchSheet 活字筛选端到端、CoupleSpaceStore 双人挚爱与防回归', () {
    testWidgets('单机模式自然语组合筛选 + 实时计数 + 莫兰迪色调/多维胶囊/视觉聚落兼容', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = _seedSearchStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      await _populateSampleLibrary(stores.lib, stores.mem);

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
                  key: const Key('open_search_phone'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('打开搜索'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_phone')));
      await _pumpFrames(tester, 360);

      expect(
        find.byKey(const Key('memory_search_modal_sheet')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('inline_phrase_filter_bar')), findsOneWidget);
      expect(find.textContaining('已找到 5 张回忆'), findsOneWidget);
      // 瘦身后保留视觉分组与 7 枚色调圆点，不再重复展示 5 枚多维胶囊条
      expect(
        find.byKey(const Key('search_vision_clusters_strip')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('search_facet_capsules_strip')),
        findsNothing,
      );
      expect(find.byKey(const Key('search_color_tone_strip')), findsOneWidget);

      // 单点年份胶囊展开并直选 2025年 -> 命中 3 张京都回忆
      await tester.tap(find.byKey(const Key('inline_phrase_slot_year')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2025')),
      );
      await _pumpFrames(tester, 320);
      expect(find.textContaining('已找到 3 张回忆'), findsOneWidget);
      expect(find.textContaining('岚山枫叶牵手'), findsOneWidget);
      expect(find.textContaining('洱海微风实况'), findsNothing);

      // 再通过贴靠列表直选地点「京都」+ 瞬间「双人挚爱」（单机回落为单机精选）
      await tester.tap(
        find.byKey(const Key('inline_phrase_slot_location')),
      );
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_location_京都')),
      );
      await _pumpFrames(tester, 260);

      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_mutual_love'),
        ),
      );
      await _pumpFrames(tester, 300);
      // 单机精选：p_kyoto_2025_mutual（有额外心动）与 p_kyoto_2025_voice（有留声）均属精选
      expect(find.textContaining('已找到 2 张回忆'), findsOneWidget);
      expect(find.textContaining('岚山枫叶牵手'), findsOneWidget);
      expect(find.textContaining('鸭川黄昏留声'), findsOneWidget);
      expect(find.textContaining('花见小路夜灯'), findsNothing);

      // 切换瞬间到「双人合照」-> 精准命中 1 张（faceCount == 2）
      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_couple_photo'),
        ),
      );
      await _pumpFrames(tester, 300);
      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);
      expect(find.textContaining('岚山枫叶牵手'), findsOneWidget);
      expect(find.textContaining('鸭川黄昏留声'), findsNothing);

      // 再切换瞬间到「有留声」-> 精准命中 1 张
      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_with_voice'),
        ),
      );
      await _pumpFrames(tester, 300);
      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);
      expect(find.textContaining('鸭川黄昏留声'), findsOneWidget);
      expect(find.textContaining('岚山枫叶牵手'), findsNothing);

      // 切换回「全部年份 / 全部地点 / 实况动图」验证实况动图精准命中
      await tester.tap(find.byKey(const Key('inline_phrase_reset_btn')));
      await _pumpFrames(tester, 280);
      await tester.tap(
        find.byKey(const Key('inline_phrase_slot_moment')),
      );
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_moment_motion')),
      );
      await _pumpFrames(tester, 280);
      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);
      expect(find.textContaining('洱海微风实况'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('传入已配对 CoupleSpaceStore 时「双人挚爱」精准仅命中双向金色点心照片', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = _seedSearchStores();
      final pair = await _createPairedCoupleStores();
      addTearDown(() {
        stores.lib.dispose();
        stores.mem.dispose();
        pair.me.dispose();
        pair.partner.dispose();
      });
      await _populateSampleLibrary(stores.lib, stores.mem);

      // 仅对 p_kyoto_2025_mutual 建立双人双向点心；p_kyoto_2025_voice 虽在单机有留声但未双向点心
      await pair.me.addPhoto(
        photoId: 'p_kyoto_2025_mutual',
        albumId: 'alb_kyoto',
        caption: '岚山枫叶牵手',
      );
      await pair.me.addPhoto(
        photoId: 'p_kyoto_2025_voice',
        albumId: 'alb_kyoto',
        caption: '鸭川黄昏留声',
      );
      await pair.me.syncNow();
      await pair.partner.syncNow();
      await pair.partner.toggleDualHeart(
        photoId: 'p_kyoto_2025_mutual',
        liked: true,
      );
      await pair.partner.syncNow();
      await pair.me.syncNow();
      await pair.me.toggleDualHeart(
        photoId: 'p_kyoto_2025_mutual',
        liked: true,
      );
      // 另一张仅单方点心，不构成双人挚爱
      await pair.me.toggleDualHeart(
        photoId: 'p_kyoto_2025_voice',
        liked: true,
      );
      expect(
        pair.me.dualHeartStateOf('p_kyoto_2025_mutual').isMutual,
        isTrue,
      );
      expect(
        pair.me.dualHeartStateOf('p_kyoto_2025_voice').isMutual,
        isFalse,
      );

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
                  key: const Key('open_search_paired'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    coupleSpaceStore: pair.me,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('打开双人搜索'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_paired')));
      await _pumpFrames(tester, 360);

      // 展开瞬间贴靠列表并直选「双人挚爱」
      await tester.tap(find.byKey(const Key('inline_phrase_slot_moment')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(
          const ValueKey<String>('inline_phrase_option_moment_mutual_love'),
        ),
      );
      await _pumpFrames(tester, 320);

      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);
      expect(find.textContaining('岚山枫叶牵手'), findsOneWidget);
      expect(find.textContaining('鸭川黄昏留声'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('4. 主题适配（晨光奶白 + 静夜暖炭 + 全 6 套 GalleryThemePack）', () {
    for (final themeId in <GalleryThemeId>[
      GalleryThemeId.warmPaper,
      GalleryThemeId.eveningCinema,
    ]) {
      testWidgets('showMemorySearchSheet 完整适配 ${themeId.label} 主题且渲染光学顶缘受光层', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final stores = _seedSearchStores();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);
        await _populateSampleLibrary(stores.lib, stores.mem);

        final pack = GalleryThemePack.of(themeId);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: themeId);

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: pack),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: ValueKey<String>('open_${themeId.storageValue}'),
                    onPressed: () => showMemorySearchSheet(
                      ctx,
                      libraryStore: stores.lib,
                      interactionStore: stores.mem,
                      theme: theme,
                      onOpenAlbum: (_) {},
                      onOpenPhoto: (_, _) {},
                    ),
                    child: const Text('搜索'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(
          find.byKey(ValueKey<String>('open_${themeId.storageValue}')),
        );
        await _pumpFrames(tester, 360);

        expect(find.byType(OpticalRimOverlay), findsWidgets);
        expect(
          find.byKey(const Key('inline_phrase_filter_bar')),
          findsOneWidget,
        );

        // 展开贴靠选择列表验证深浅主题下均无渲染异常
        await tester.tap(
          find.byKey(const Key('inline_phrase_picker_trigger_location')),
        );
        await _pumpFrames(tester, 280);
        expect(
          find.byKey(const Key('inline_phrase_anchored_picker')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('全 6 套 GalleryThemePack 主题渲染 InlinePhraseFilterBar 零异常', (
      tester,
    ) async {
      const catalog = InlinePhraseCatalog(
        yearOptions: <InlinePhraseOption<int?>>[
          InlinePhraseOption<int?>(value: null, label: '全部年份', count: 4),
          InlinePhraseOption<int?>(value: 2025, label: '2025年', count: 4),
        ],
        locationOptions: <InlinePhraseOption<String?>>[
          InlinePhraseOption<String?>(value: null, label: '全部地点', count: 4),
          InlinePhraseOption<String?>(value: '京都', label: '京都', count: 4),
        ],
        totalPublicPhotoCount: 4,
      );

      for (final pack in GalleryThemePack.all) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: pack.id);
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: pack),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: InlinePhraseFilterBar(
                  theme: theme,
                  value: const InlinePhraseFilter(
                    year: 2025,
                    location: '京都',
                    moment: InlinePhraseMoment.mutualLove,
                  ),
                  catalog: catalog,
                  matchedCount: 4,
                  onChanged: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('2025年'), findsOneWidget);
        expect(find.text('京都'), findsOneWidget);
        expect(find.text('双人挚爱'), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('5. 极端窄屏 320x568 @1.5x 与平板横/竖屏 4 列网格双端响应式无溢出', () {
    testWidgets('320x568 @1.5x 极端窄屏大字体 + 超长地点名 + 展开贴靠选择列表零溢出且零 shrinkWrap', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = _seedSearchStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      await _populateSampleLibrary(
        stores.lib,
        stores.mem,
        longLocation: '日本京都府右京区岚山渡月桥畔秋日红叶林荫古道超长地点测试',
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_search_narrow'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('窄屏搜索'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_narrow')));
      await _pumpFrames(tester, 360);
      expect(tester.takeException(), isNull);

      // 校验 CustomScrollView 零 shrinkWrap
      final scrollViews = tester
          .widgetList<CustomScrollView>(find.byType(CustomScrollView))
          .toList();
      expect(scrollViews, isNotEmpty);
      expect(scrollViews.every((v) => !v.shrinkWrap), isTrue);

      // 展开地点贴靠列表并直选超长地点名，验证胶囊 ConstrainedBox 限宽省略零溢出
      await tester.tap(
        find.byKey(const Key('inline_phrase_picker_trigger_location')),
      );
      await _pumpFrames(tester, 280);
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.byKey(
          const ValueKey<String>(
            'inline_phrase_option_location_日本京都府右京区岚山渡月桥畔秋日红叶林荫古道超长地点测试',
          ),
        ),
      );
      await _pumpFrames(tester, 320);
      expect(find.textContaining('已找到 1 张回忆'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 组合无匹配条件验证空结果态在 320x568 @1.5x 下依然零溢出
      await tester.tap(find.byKey(const Key('inline_phrase_slot_year')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2025')),
      );
      await _pumpFrames(tester, 300);
      expect(find.textContaining('已找到 0 张回忆'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('平板横屏 1280x800 呈现宽幅居中浮窗 + 4 列匹配照片网格（含日期与 matchHint）且零溢出', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = _seedSearchStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      await _populateSampleLibrary(stores.lib, stores.mem);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      LibraryPhotoEntry? openedEntry;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_search_tablet'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (entries, index) {
                      openedEntry = entries[index];
                    },
                  ),
                  child: const Text('平板搜索'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_tablet')));
      await _pumpFrames(tester, 360);

      final modalFinder = find.byKey(const Key('memory_search_modal_sheet'));
      expect(modalFinder, findsOneWidget);
      expect(find.text('回忆检索'), findsOneWidget);

      // 验证宽幅居中排布
      final sentenceRect = tester.getRect(
        find.byKey(const Key('inline_phrase_sentence')),
      );
      expect(sentenceRect.center.dx, closeTo(640.0, 24.0));

      // 单点年份胶囊展开并直选 2025年，触发 4 列匹配照片网格
      await tester.tap(find.byKey(const Key('inline_phrase_slot_year')));
      await _pumpFrames(tester, 260);
      await tester.tap(
        find.byKey(const ValueKey<String>('inline_phrase_option_year_2025')),
      );
      await _pumpFrames(tester, 320);

      final gridFinder = find.byKey(const Key('search_tablet_photo_grid'));
      expect(gridFinder, findsOneWidget);
      final SliverGrid gridWidget = tester.widget<SliverGrid>(gridFinder);
      final delegate =
          gridWidget.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 4);

      // 卡片保留日期铭牌与 matchHint/caption，点击可直达看图回调
      expect(find.text('2025.11.14'), findsOneWidget);
      expect(find.textContaining('岚山枫叶牵手'), findsOneWidget);
      await tester.tap(find.textContaining('岚山枫叶牵手').first);
      await _pumpFrames(tester, 320);
      expect(openedEntry?.photo.id, 'p_kyoto_2025_mutual');
      expect(tester.takeException(), isNull);
    });

    testWidgets('平板竖屏 768x1024 宽幅居中 + 静夜暖炭主题 4 列网格零溢出', (tester) async {
      tester.view.physicalSize = const Size(768, 1024);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final stores = _seedSearchStores();
      addTearDown(stores.lib.dispose);
      addTearDown(stores.mem.dispose);
      await _populateSampleLibrary(stores.lib, stores.mem);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_search_tablet_portrait'),
                  onPressed: () => showMemorySearchSheet(
                    ctx,
                    libraryStore: stores.lib,
                    interactionStore: stores.mem,
                    theme: theme,
                    onOpenAlbum: (_) {},
                    onOpenPhoto: (_, _) {},
                  ),
                  child: const Text('平板竖屏搜索'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_search_tablet_portrait')));
      await _pumpFrames(tester, 360);

      expect(
        find.byKey(const Key('search_tablet_photo_grid')),
        findsOneWidget,
      );
      expect(find.textContaining('已找到 5 张回忆'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
