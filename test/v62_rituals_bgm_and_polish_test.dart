import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/memory_player_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/diagnostic_log_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/create_album_sheet.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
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
const EventChannel _soundEventChannel = EventChannel(
  'couple_photo_prototype/sound_events',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const EventChannel _motionPlayerEventChannel = EventChannel(
  'couple_photo_prototype/motion_player_events',
);
const MethodChannel _backupChannel = MethodChannel(
  'couple_photo_prototype/backup',
);
const EventChannel _backupProgressChannel = EventChannel(
  'couple_photo_prototype/backup_progress',
);
const EventChannel _importProgressChannel = EventChannel(
  'couple_photo_prototype/media_import_progress',
);

Future<String> _writeSolidPng(
  Directory dir, {
  required String fileName,
  int width = 120,
  int height = 160,
  Color color = const Color(0xFF2B4157),
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawColor(color, BlendMode.src);
  final image = await recorder.endRecording().toImage(width, height);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.png))!;
  image.dispose();
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
  return file.path;
}

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 450]) async {
  await tester.pump();
  const step = Duration(milliseconds: 50);
  final count = (totalMs / 50).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

PhotoItem _makePhoto({
  required String id,
  required String assetPath,
  required String dateLabel,
  String timeLabel = '18:30',
  String? takenTimeSource = 'exif',
  String caption = '海边落日',
  int initialHearts = 1,
  List<WhisperNote> presetWhispers = const <WhisperNote>[],
  String? mediaType,
  String? motionVideoPath,
  bool? isLightTone = false,
}) {
  final ts = AlbumLibraryStore.composeTakenAtMs(dateLabel, timeLabel);
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: timeLabel,
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: 'portrait',
    location: '星海栈道',
    weatherTag: '微风',
    primaryAuraHex: '#232F40',
    secondaryAuraHex: '#282336',
    highlightAuraHex: '#B9CCE3',
    isLightTone: isLightTone,
    exifTag: '35mm · Film',
    initialHearts: initialHearts,
    presetWhispers: presetWhispers,
    createdAtMs: ts ?? 1765000000000,
    takenAtMs: ts,
    takenTimeSource: takenTimeSource,
    mediaType: mediaType,
    motionVideoPath: motionVideoPath,
  );
}

String _resolveStorageFile(Object? rawArgs) {
  if (rawArgs is Map<Object?, Object?>) {
    final name = rawArgs['fileName'];
    if (name is String && name.isNotEmpty) return name;
  }
  return 'memories_state.json';
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  setUp(() {
    GlassToast.dismiss();
    DiagnosticLogService.instance.clear();
    PhotoImageProviders.clearProviderCache();
    SoundService.instance.isMuted.value = false;
    SoundService.instance.acknowledgeAudioFocusLost();
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _soundEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _backupProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _importProgressChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    messenger.setMockStreamHandler(
      _motionPlayerEventChannel,
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  tearDown(() {
    GlassToast.dismiss();
    DiagnosticLogService.instance.clear();
    SoundService.instance.isMuted.value = false;
    SoundService.instance.acknowledgeAudioFocusLost();
    PhotoImageProviders.clearProviderCache();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockMethodCallHandler(_backupChannel, null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
    messenger.setMockStreamHandler(_soundEventChannel, null);
    messenger.setMockStreamHandler(_backupProgressChannel, null);
    messenger.setMockStreamHandler(_importProgressChannel, null);
    messenger.setMockStreamHandler(_motionPlayerEventChannel, null);
  });

  group('1. 时光胶囊聚合引擎（往年今日 / 闰年 / 周年与整天数 / 按日收起）', () {
    test('严格过滤 unknown/null 拍摄来源；跨多年往年今日按年份倒序聚合', () async {
      final storage = <String, String>{};
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFile(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          final args = call.arguments as Map<Object?, Object?>;
          storage[fileName] = args['content'] as String;
          return true;
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();
      store.createAlbum(
        title: '多年前的夏天',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'p_unknown',
            assetPath: '/p/u.jpg',
            dateLabel: '2023.06.15',
            takenTimeSource: 'unknown',
          ),
          _makePhoto(
            id: 'p_null_src',
            assetPath: '/p/n.jpg',
            dateLabel: '2023.06.15',
            takenTimeSource: null,
          ),
          _makePhoto(
            id: 'p_this_year',
            assetPath: '/p/2026.jpg',
            dateLabel: '2026.06.15',
            takenTimeSource: 'exif',
          ),
          _makePhoto(
            id: 'p_2022',
            assetPath: '/p/2022.jpg',
            dateLabel: '2022.06.15',
            timeLabel: '09:00',
            takenTimeSource: 'manual',
          ),
          _makePhoto(
            id: 'p_2025_early',
            assetPath: '/p/2025a.jpg',
            dateLabel: '2025.06.15',
            timeLabel: '10:00',
            takenTimeSource: 'media_store',
          ),
          _makePhoto(
            id: 'p_2025_late',
            assetPath: '/p/2025b.jpg',
            dateLabel: '2025.06.15',
            timeLabel: '20:30',
            takenTimeSource: 'exif',
          ),
        ],
      );

      final capsule = store.resolveTodayCapsule(now: DateTime(2026, 6, 15));
      expect(capsule, isNotNull);
      expect(capsule!.kind, MemoriesCapsuleKind.onThisDay);
      expect(capsule.badgeLabel, '往年今日');
      expect(capsule.yearsSpanned, equals(<int>[2025, 2022]));
      expect(
        capsule.entries.map((e) => e.photo.id).toList(),
        equals(<String>['p_2025_late', 'p_2025_early', 'p_2022']),
      );
      expect(capsule.subtitle, contains('跨越 2 年 · 3 帧回忆'));
      expect(capsule.isLeapDayFallback, isFalse);

      // 非匹配日无纪念日时返回 null
      expect(store.resolveTodayCapsule(now: DateTime(2026, 6, 16)), isNull);
      store.dispose();
    });

    test('闰年 2/29 照片在平年 2/28 合并展示并标 2.29 · 闰年记忆', () async {
      final store = AlbumLibraryStore();
      await store.load();
      store.createAlbum(
        title: '闰年约定',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'p_leap',
            assetPath: '/p/leap.jpg',
            dateLabel: '2024.02.29',
            takenTimeSource: 'exif',
          ),
          _makePhoto(
            id: 'p_feb28',
            assetPath: '/p/feb28.jpg',
            dateLabel: '2023.02.28',
            takenTimeSource: 'manual',
          ),
        ],
      );

      // 平年 2025.02.28 合并 2/28 与 2/29
      final commonYear = store.resolveTodayCapsule(now: DateTime(2025, 2, 28));
      expect(commonYear, isNotNull);
      expect(commonYear!.isLeapDayFallback, isTrue);
      expect(commonYear.title, contains('2.29 · 闰年记忆'));
      expect(commonYear.subtitle, contains('2.29 · 闰年记忆'));
      expect(
        commonYear.entries.map((e) => e.photo.id).toSet(),
        equals(<String>{'p_leap', 'p_feb28'}),
      );

      // 闰年 2028.02.28 仅匹配 2/28，2028.02.29 精确匹配 2/29
      final leapFeb28 = store.resolveTodayCapsule(now: DateTime(2028, 2, 28));
      expect(leapFeb28!.isLeapDayFallback, isFalse);
      expect(leapFeb28.entries.map((e) => e.photo.id), equals(<String>['p_feb28']));

      final leapFeb29 = store.resolveTodayCapsule(now: DateTime(2028, 2, 29));
      expect(leapFeb29!.isLeapDayFallback, isFalse);
      expect(leapFeb29.entries.map((e) => e.photo.id), equals(<String>['p_leap']));

      store.dispose();
    });

    test('整天数里程碑、精确日历周年（不差 1 天 & 2/29->2/28）、合并胶囊与 16 张高光精选', () async {
      final store = AlbumLibraryStore();
      await store.load();
      store.updateCoupleProfile(anniversaryDate: '2024.05.20');

      // 1) 空库恰好 1 周年（2025.05.20，civilDayCount=366 但精确命中 1 周年，2025.05.19 不命中）
      expect(store.resolveTodayCapsule(now: DateTime(2025, 5, 19)), isNull);
      final emptyAnniv = store.resolveTodayCapsule(now: DateTime(2025, 5, 20));
      expect(emptyAnniv, isNotNull);
      expect(emptyAnniv!.kind, MemoriesCapsuleKind.milestone);
      expect(emptyAnniv.anniversaryYears, 1);
      expect(emptyAnniv.entries, isEmpty);

      // 2) 构造 20 张照片检验里程碑精选最多 16 张，且「有悄悄话优先 + 心动高优先」
      final photos = <PhotoItem>[
        for (var i = 0; i < 20; i++)
          _makePhoto(
            id: 'm_$i',
            assetPath: '/p/m_$i.jpg',
            dateLabel: '2024.08.${(i + 1).toString().padLeft(2, '0')}',
            initialHearts: i == 5 ? 99 : i,
            presetWhispers: i == 3
                ? const <WhisperNote>[
                    WhisperNote(author: '我', text: '悄悄话优先', timeLabel: '18:00'),
                  ]
                : const <WhisperNote>[],
          ),
      ];
      store.createAlbum(title: '大画册', initialPhotos: photos);

      // 2024.05.20 为第 1 天，第 100 天 = 2024.08.27
      final day100 = store.resolveTodayCapsule(now: DateTime(2024, 8, 27));
      expect(day100, isNotNull);
      expect(day100!.kind, MemoriesCapsuleKind.milestone);
      expect(day100.milestoneDays, 100);
      expect(day100.entries.length, 16);
      expect(day100.entries.first.photo.id, 'm_3'); // 有悄悄话排第一
      expect(day100.entries[1].photo.id, 'm_5'); // 无悄悄话中心动最高排第二

      // 3) 2025.05.20 加入 2024.05.20 合照 -> 命中 combined 双徽章胶囊
      store.createAlbum(
        title: '一周年当天',
        initialPhotos: <PhotoItem>[
          _makePhoto(
            id: 'anniv_photo',
            assetPath: '/p/anniv.jpg',
            dateLabel: '2024.05.20',
            takenTimeSource: 'exif',
          ),
        ],
      );
      final combined = store.resolveTodayCapsule(now: DateTime(2025, 5, 20));
      expect(combined, isNotNull);
      expect(combined!.kind, MemoriesCapsuleKind.combined);
      expect(combined.anniversaryYears, 1);
      expect(combined.badgeLabel, contains('相爱 1 周年'));
      expect(combined.badgeLabel, contains('往年今日'));
      expect(combined.entries.map((e) => e.photo.id), equals(<String>['anniv_photo']));

      // 4) 闰年纪念日 2024.02.29 -> 平年 2025.02.28 精确 1 周年
      store.updateCoupleProfile(anniversaryDate: '2024.02.29');
      final leapAnniv = store.resolveTodayCapsule(now: DateTime(2025, 2, 28));
      expect(leapAnniv, isNotNull);
      expect(leapAnniv!.anniversaryYears, 1);

      store.dispose();
    });

    test('按自然日收起状态持久化、次日自动恢复且 reloadFromDisk 同步重置', () async {
      final storage = <String, String>{};
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final fileName = _resolveStorageFile(call.arguments);
        if (call.method == 'read') return storage[fileName];
        if (call.method == 'write') {
          final args = call.arguments as Map<Object?, Object?>;
          storage[fileName] = args['content'] as String;
          return true;
        }
        return null;
      });

      final store = AlbumLibraryStore();
      await store.load();
      final day1 = DateTime(2026, 5, 20);
      final day2 = DateTime(2026, 5, 21);

      expect(store.isCapsuleDismissedOn(day1), isFalse);
      store.dismissCapsuleForDate(day1);
      expect(store.isCapsuleDismissedOn(day1), isTrue);
      expect(store.isCapsuleDismissedOn(day2), isFalse);
      await store.flushChanges();

      final saved =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(saved['dismissedCapsuleDate'], '2026.05.20');

      // 重启加载后当日仍为收起态
      final restored = AlbumLibraryStore();
      await restored.load();
      expect(restored.isCapsuleDismissedOn(day1), isTrue);
      expect(restored.isCapsuleDismissedOn(day2), isFalse);

      // 展开后清除持久化标记
      restored.expandCapsule();
      expect(restored.isCapsuleDismissedOn(day1), isFalse);
      await restored.flushChanges();
      final savedExpanded =
          jsonDecode(storage['library_state.json']!) as Map<String, dynamic>;
      expect(savedExpanded['dismissedCapsuleDate'], isNull);

      // reloadFromDisk 重置内存状态
      restored.dismissCapsuleForDate(day1);
      await restored.reloadFromDisk();
      expect(restored.isCapsuleDismissedOn(day1), isFalse);

      store.dispose();
      restored.dispose();
    });
  });

  group('2. 首页时光胶囊 UI 与首屏单槽位互斥协同', () {
    testWidgets(
      '无胶囊时动态瞬间在置顶画报上方；有胶囊时胶囊占上方唯一槽位且动态瞬间顺延至画报下方；支持收起/展开与虚拟剧场无 BGM 钮',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v62_home_capsule_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final imgPath = (await tester.runAsync(
          () => _writeSolidPng(tempDir, fileName: 'home_sample.png'),
        ))!;

        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final now = DateTime.now();
        final prevYear = (now.month == 2 && now.day == 29)
            ? now.year - 4
            : now.year - 1;
        final lastYearToday =
            '${prevYear.toString().padLeft(4, '0')}.${now.month.toString().padLeft(2, '0')}.${now.day.toString().padLeft(2, '0')}';

        // 1) 无胶囊 + 有动态图：动态瞬间卡在置顶大画报上方
        final storeNoCapsule = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await storeNoCapsule.load();
        await interactionStore.load();
        storeNoCapsule.createAlbum(
          title: '纯动态置顶画册',
          isPinned: true,
          initialPhotos: <PhotoItem>[
            _makePhoto(
              id: 'live_today',
              assetPath: imgPath,
              dateLabel: '2026.01.02',
              takenTimeSource: 'unknown', // 不触发往年今日
              mediaType: 'motion_photo',
              motionVideoPath: '${tempDir.path}/live.motion.mp4',
            ),
          ],
        );
        storeNoCapsule.clearRecentlyAddedMarkers();
        addTearDown(storeNoCapsule.dispose);
        addTearDown(interactionStore.dispose);

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            home: HomeShellPage(
              libraryStore: storeNoCapsule,
              interactionStore: interactionStore,
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        expect(find.byKey(const Key('home_memories_capsule')), findsNothing);
        final motionEntryFinder = find.byKey(
          const Key('home_motion_moments_entry'),
        );
        final featuredTitleFinder = find.text('纯动态置顶画册');
        expect(motionEntryFinder, findsOneWidget);
        expect(featuredTitleFinder, findsOneWidget);
        expect(
          tester.getTopLeft(motionEntryFinder).dy,
          lessThan(tester.getTopLeft(featuredTitleFinder).dy),
        );

        // 2) 加入往年今日照片：胶囊占据画报上方唯一槽位，动态瞬间自动顺延至画报下方
        storeNoCapsule.createAlbum(
          title: '往年相册',
          initialPhotos: <PhotoItem>[
            _makePhoto(
              id: 'on_this_day_1',
              assetPath: imgPath,
              dateLabel: lastYearToday,
              takenTimeSource: 'exif',
              caption: '去年今日的海风',
            ),
          ],
        );
        storeNoCapsule.clearRecentlyAddedMarkers();
        await _pumpFrames(tester, 400);

        final capsuleFinder = find.byKey(const Key('home_memories_capsule'));
        expect(capsuleFinder, findsOneWidget);
        expect(motionEntryFinder, findsOneWidget);
        final capsuleY = tester.getTopLeft(capsuleFinder).dy;
        final featuredY = tester.getTopLeft(featuredTitleFinder).dy;
        final motionY = tester.getTopLeft(motionEntryFinder).dy;
        expect(capsuleY, lessThan(featuredY));
        expect(motionY, greaterThan(featuredY));

        // 3) 收起胶囊 -> 变成紧凑折叠条；点折叠条重新展开
        await tester.tap(find.byKey(const Key('home_memories_capsule_dismiss')));
        await _pumpFrames(tester, 250);
        expect(find.byKey(const Key('home_memories_capsule')), findsNothing);
        expect(
          find.byKey(const Key('home_memories_capsule_collapsed')),
          findsOneWidget,
        );
        expect(storeNoCapsule.isCapsuleDismissedOn(DateTime.now()), isTrue);

        await tester.tap(
          find.byKey(const Key('home_memories_capsule_collapsed')),
        );
        await _pumpFrames(tester, 250);
        expect(find.byKey(const Key('home_memories_capsule')), findsOneWidget);

        // 4) 点胶囊右侧放映钮 -> 进入虚拟合集 MemoryPlayerPage 且隐藏 theater_bgm_btn
        await tester.tap(find.byKey(const Key('home_memories_capsule_play')));
        await _pumpFrames(tester, 450);
        expect(find.byType(MemoryPlayerPage), findsOneWidget);
        expect(find.byKey(const Key('theater_bgm_btn')), findsNothing);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });

  group('3. 相册专属 BGM 模型、事务回收、弹窗与剧场热切', () {
    test(
      '旧档缺省 bgmPath/bgmTitle 兼容；换曲(含无 title)不留旧曲名；写失败不删文件；跨相册共享保护至最后引用消失',
      () async {
        var allowWrite = true;
        final storage = <String, String>{
          'library_state.json': jsonEncode(<String, dynamic>{
            'schemaVersion': 2,
            'categories': <String>['日常'],
            'coupleLabel': '旧档恋人',
            'albums': <Map<String, dynamic>>[
              <String, dynamic>{
                'albumId': 'legacy_alb',
                'title': 'V6.1 旧相册',
                'date': '2026.05.20',
                'subtitle': '无 BGM 字段',
                'coupleLabel': '旧档恋人',
                'coverPhotoId': '',
                'closingLine': '珍藏',
                'photos': const <Map<String, dynamic>>[],
              },
            ],
          }),
        };
        final deletedPaths = <String>[];
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            if (!allowWrite) return false;
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'deletePhotoFile') {
            final args = call.arguments as Map<Object?, Object?>;
            deletedPaths.add(args['path'] as String);
            return true;
          }
          return null;
        });

        final store = AlbumLibraryStore();
        await store.load();
        final legacy = store.albumById('legacy_alb')!;
        expect(legacy.bgmPath, isNull);
        expect(legacy.bgmTitle, isNull);
        expect(legacy.hasCustomBgm, isFalse);

        const sharedBgm = '/private/user_audio/shared_song.mp3';
        const replacedBgm = '/private/user_audio/new_song.m4a';

        // 两本相册共享同一本地 BGM
        store.updateAlbum(
          albumId: 'legacy_alb',
          bgmPath: sharedBgm,
          bgmTitle: '晴天',
        );
        final album2 = store.createAlbum(
          title: '共享配乐相册 2',
          bgmPath: sharedBgm,
          bgmTitle: '晴天',
        );
        await store.flush();
        expect(store.containsMediaPath(sharedBgm), isTrue);

        // 写盘失败时换曲：绝不删除物理文件
        allowWrite = false;
        store.updateAlbum(
          albumId: 'legacy_alb',
          bgmPath: replacedBgm,
          bgmTitle: null, // 验证换新音频且未传 bgmTitle 时不残留旧曲名 '晴天'
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(store.albumById('legacy_alb')!.bgmPath, replacedBgm);
        expect(store.albumById('legacy_alb')!.bgmTitle, isNot('晴天'));
        expect(deletedPaths, isEmpty);

        // 恢复写盘并 flush：因 album2 仍共享 sharedBgm，仍不能删 sharedBgm
        allowWrite = true;
        await store.flush();
        expect(deletedPaths, isNot(contains(sharedBgm)));
        expect(store.containsMediaPath(sharedBgm), isTrue);

        // 删除 album2 后最后一个引用消失 -> sharedBgm 被安全删除
        await store.deleteAlbum(album2.albumId);
        expect(deletedPaths, contains(sharedBgm));
        expect(store.containsMediaPath(sharedBgm), isFalse);

        // 清空 legacy_alb 的 BGM -> replacedBgm 落盘后被清理
        store.updateAlbum(albumId: 'legacy_alb', clearBgm: true);
        await store.flush();
        expect(store.albumById('legacy_alb')!.hasCustomBgm, isFalse);
        expect(deletedPaths, contains(replacedBgm));

        store.dispose();
      },
    );

    testWidgets(
      'CreateAlbumSheet 深浅双向极性锁定 + 选曲失败中文提示 + 连续换曲后取消自动回收草稿且不误删原 BGM',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v62_create_sheet_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final lightImgPath = (await tester.runAsync(
          () => _writeSolidPng(
            tempDir,
            fileName: 'bright.png',
            color: const Color(0xFFF6F2EC),
          ),
        ))!;
        final darkImgPath = (await tester.runAsync(
          () => _writeSolidPng(
            tempDir,
            fileName: 'dark.png',
            color: const Color(0xFF141820),
          ),
        ))!;

        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final deletedAudioPaths = <String>[];
        var audioPickTurn = 0;
        var currentPhotoToPick = lightImgPath;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'listPendingImports') return const <Object>[];
          if (call.method == 'pickPhotosDetailed') {
            return <String, dynamic>{
              'operationId': 'op-polar-$currentPhotoToPick',
              'status': 'success',
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'index': 0,
                  'record': <String, dynamic>{
                    'path': currentPhotoToPick,
                    'width': 120,
                    'height': 160,
                    'dateLabel': '2026.05.20',
                    'timeLabel': '18:00',
                    'createdAtMs': 1765000000000,
                  },
                },
              ],
            };
          }
          if (call.method == 'pickAudio') {
            audioPickTurn++;
            if (audioPickTurn == 1) {
              return <String, dynamic>{
                'status': 'failure',
                'errorCode': 'unsupported_audio',
              };
            }
            if (audioPickTurn == 2) {
              return <String, dynamic>{
                'status': 'success',
                'path': '/private/user_audio/draft_a.mp3',
                'title': '草稿曲 A',
                'durationMs': 45000,
              };
            }
            return <String, dynamic>{
              'status': 'success',
              'path': '/private/user_audio/draft_b.m4a',
              'title': '草稿曲 B',
              'durationMs': 60000,
            };
          }
          if (call.method == 'deletePhotoFile') {
            final args = call.arguments as Map<Object?, Object?>;
            deletedAudioPaths.add(args['path'] as String);
            return true;
          }
          return null;
        });

        final store = AlbumLibraryStore();
        await store.load();
        final existing = store.createAlbum(
          title: '原相册',
          bgmPath: '/private/user_audio/original_keep.mp3',
          bgmTitle: '原配乐',
        );
        addTearDown(store.dispose);

        final darkTheme = AdaptivePhotoTheme.fallbackDark;
        final lightTheme = AdaptivePhotoTheme.fromPhoto(
          _makePhoto(
            id: 'lt',
            assetPath: lightImgPath,
            dateLabel: '2026.05.20',
            isLightTone: true,
          ),
          atmosphere: ThemeAtmosphere.morningLight,
        );
        expect(darkTheme.isLight, isFalse);
        expect(lightTheme.isLight, isTrue);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Column(
                  children: <Widget>[
                    TextButton(
                      key: const Key('open_dark_edit'),
                      onPressed: () {
                        unawaited(
                          showCreateOrEditAlbumSheet(
                            context,
                            libraryStore: store,
                            theme: darkTheme,
                            existingAlbum: existing,
                          ),
                        );
                      },
                      child: const Text('深色编辑'),
                    ),
                    TextButton(
                      key: const Key('open_light_create'),
                      onPressed: () {
                        unawaited(
                          showCreateOrEditAlbumSheet(
                            context,
                            libraryStore: store,
                            theme: lightTheme,
                          ),
                        );
                      },
                      child: const Text('浅色新建'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 1) 深色进场编辑：选浅色图保持深色底不翻白；测试选曲失败->草稿 A->草稿 B->取消回收 A & B、保留原配乐
        await tester.tap(find.byKey(const Key('open_dark_edit')));
        await _pumpFrames(tester, 400);
        await tester.ensureVisible(
          find.byKey(const Key('create_album_pick_bgm_btn')),
        );
        await _pumpFrames(tester, 150);
        expect(find.text('原配乐'), findsOneWidget);

        // 选曲 1：加密/不支持音频 -> 弹友好中文提示
        await tester.tap(find.byKey(const Key('create_album_pick_bgm_btn')));
        await _pumpFrames(tester, 300);
        expect(find.textContaining('暂不支持该音频格式'), findsOneWidget);

        // 选曲 2：草稿 A
        await tester.tap(find.byKey(const Key('create_album_pick_bgm_btn')));
        await _pumpFrames(tester, 300);
        expect(find.text('草稿曲 A'), findsOneWidget);

        // 选曲 3：换为草稿 B（草稿 A 立即被回收）
        await tester.tap(find.byKey(const Key('create_album_pick_bgm_btn')));
        await _pumpFrames(tester, 300);
        expect(find.text('草稿曲 B'), findsOneWidget);
        expect(deletedAudioPaths, contains('/private/user_audio/draft_a.mp3'));

        // 点右上角关闭不保存：草稿 B 被回收，原配乐原封不动
        await tester.tap(find.byIcon(Icons.close_rounded));
        await _pumpFrames(tester, 400);
        expect(deletedAudioPaths, contains('/private/user_audio/draft_b.m4a'));
        expect(
          deletedAudioPaths,
          isNot(contains('/private/user_audio/original_keep.mp3')),
        );
        expect(
          store.albumById(existing.albumId)!.bgmPath,
          '/private/user_audio/original_keep.mp3',
        );

        // 2) 双向极性锁定验证：浅色进场选深色图后，面板文字仍维持深色文字（浅底极性未翻黑）
        currentPhotoToPick = darkImgPath;
        await tester.tap(find.byKey(const Key('open_light_create')));
        await _pumpFrames(tester, 400);
        await tester.tap(find.text('从手机挑照片并自动取色'));
        await _pumpFrames(tester, 350);
        await tester.tap(find.text('从手机相册选择（支持多选）'));
        await _pumpFrames(tester, 450);

        final sheetHeading = tester.widget<Text>(find.text('新建专属相册'));
        expect(
          sheetHeading.style!.color!.computeLuminance(),
          lessThan(0.35),
          reason: '浅色进场选深色图必须保持浅底深字，不得翻黑变白字',
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'AlbumPage 更多菜单配乐入口 + MemoryPlayerPage 真实相册热切、暂停态延迟切换与异步回落提示',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v62_bgm_theater_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final imgPath = (await tester.runAsync(
          () => _writeSolidPng(tempDir, fileName: 'theater_bgm.png'),
        ))!;

        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final soundCalls = <MethodCall>[];
        messenger.setMockMethodCallHandler(_soundChannel, (call) async {
          soundCalls.add(call);
          return null;
        });
        MockStreamHandlerEventSink? soundSink;
        messenger.setMockStreamHandler(
          _soundEventChannel,
          MockStreamHandler.inline(
            onListen: (_, sink) {
              soundSink = sink;
            },
            onCancel: (_) {
              soundSink = null;
            },
          ),
        );

        var pickSeq = 0;
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'pickAudio') {
            pickSeq++;
            return <String, dynamic>{
              'status': 'success',
              'path': '/private/user_audio/song_$pickSeq.mp3',
              'title': '海风钢琴 $pickSeq',
              'durationMs': 120000,
            };
          }
          if (call.method == 'deletePhotoFile') return true;
          return null;
        });

        final store = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await store.load();
        await interactionStore.load();
        final album = store.createAlbum(
          title: '有歌的相册',
          initialPhotos: <PhotoItem>[
            _makePhoto(
              id: 'p_bgm_1',
              assetPath: imgPath,
              dateLabel: '2026.05.20',
            ),
          ],
        );
        addTearDown(store.dispose);
        addTearDown(interactionStore.dispose);

        // 1) 相册内页更多菜单设置剧场配乐
        await tester.pumpWidget(
          MaterialApp(
            home: AlbumPage(
              albumId: album.albumId,
              libraryStore: store,
              interactionStore: interactionStore,
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        await tester.tap(find.byIcon(Icons.more_horiz_rounded));
        await _pumpFrames(tester, 350);
        expect(find.byKey(const Key('album_more_bgm_tile')), findsOneWidget);
        await tester.tap(find.byKey(const Key('album_more_bgm_tile')));
        await _pumpFrames(tester, 350);
        expect(find.byKey(const Key('album_bgm_sheet')), findsOneWidget);
        await tester.tap(find.byKey(const Key('album_bgm_pick_btn')));
        await _pumpFrames(tester, 350);

        expect(
          store.albumById(album.albumId)!.bgmPath,
          '/private/user_audio/song_1.mp3',
        );
        expect(store.albumById(album.albumId)!.bgmTitle, '海风钢琴 1');

        // 2) 进入真实相册 MemoryPlayerPage：携带自定义 BGM 起播、展示 theater_bgm_btn、热切与回落提示
        soundCalls.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: MemoryPlayerPage(
              album: store.albumById(album.albumId)!,
              store: interactionStore,
              libraryStore: store,
            ),
          ),
        );
        await _pumpFrames(tester, 1750);

        final startCall = soundCalls.firstWhere(
          (c) => c.method == 'startAmbient',
        );
        expect(
          (startCall.arguments as Map)['customAudioPath'],
          '/private/user_audio/song_1.mp3',
        );
        expect(find.byKey(const Key('theater_bgm_btn')), findsOneWidget);

        // 点击音符钮热切新曲（播放态立即 switchAmbient）
        await tester.tap(find.byKey(const Key('theater_bgm_btn')));
        await _pumpFrames(tester, 350);
        expect(find.byKey(const Key('theater_bgm_sheet')), findsOneWidget);
        await tester.tap(find.byKey(const Key('theater_bgm_pick_btn')));
        await _pumpFrames(tester, 350);

        expect(
          store.albumById(album.albumId)!.bgmPath,
          '/private/user_audio/song_2.mp3',
        );
        expect(
          soundCalls.any(
            (c) =>
                c.method == 'switchAmbient' &&
                (c.arguments as Map)['customAudioPath'] ==
                    '/private/user_audio/song_2.mp3',
          ),
          isTrue,
        );

        // 收到原生异步 custom_bgm_fallback 事件 -> 弹出温和提示且剧场不退出
        expect(soundSink, isNotNull);
        soundSink!.success(<String, dynamic>{'type': 'custom_bgm_fallback'});
        await _pumpFrames(tester, 250);
        expect(find.text('自定义配乐不可用，已切换为海浪氛围音'), findsOneWidget);
        expect(find.byType(MemoryPlayerPage), findsOneWidget);

        // 手动暂停后再恢复默认海浪音：暂停期间不立刻 switchAmbient，点继续播放才生效
        await tester.tap(find.byIcon(Icons.pause_rounded));
        await _pumpFrames(tester, 200);
        soundCalls.clear();

        await tester.tap(find.byKey(const Key('theater_bgm_btn')));
        await _pumpFrames(tester, 350);
        await tester.tap(find.byKey(const Key('theater_bgm_reset_btn')));
        await _pumpFrames(tester, 300);
        expect(store.albumById(album.albumId)!.hasCustomBgm, isFalse);
        expect(
          soundCalls.where((c) => c.method == 'switchAmbient'),
          isEmpty,
          reason: '手动暂停态换曲不应在画面暂停时强行起播音乐',
        );

        await tester.tap(find.byIcon(Icons.play_arrow_rounded));
        await _pumpFrames(tester, 200);
        expect(
          soundCalls.any((c) => c.method == 'switchAmbient'),
          isTrue,
          reason: '恢复播放时应平滑热切至待生效的新配乐',
        );

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      '含专属音频的 .withyou 备份导出/预览展示 customAudioCount，且 V6.1 旧包（缺省字段）零报错兼容',
      (tester) async {
        // 模型兼容 V6.1 旧包（无 customAudioCount / customAudioBytes）
        final legacyExport = BackupExportResult.fromRaw(<String, dynamic>{
          'status': 'success',
          'albumCount': 2,
          'photoCount': 10,
          'motionPhotoCount': 1,
          'whisperCount': 3,
        });
        expect(legacyExport.customAudioCount, 0);

        final legacyInspect = BackupInspectResult.fromRaw(<String, dynamic>{
          'status': 'ready',
          'sessionId': 'sess-v61-old',
          'albumCount': 2,
          'photoCount': 10,
          'motionPhotoCount': 1,
          'whisperCount': 3,
        });
        expect(legacyInspect.customAudioCount, 0);
        expect(legacyInspect.customAudioBytes, 0);

        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        messenger.setMockMethodCallHandler(_backupChannel, (call) async {
          if (call.method == 'exportBackup') {
            return <String, dynamic>{
              'status': 'success',
              'albumCount': 2,
              'photoCount': 8,
              'motionPhotoCount': 2,
              'whisperCount': 4,
              'customAudioCount': 2,
            };
          }
          if (call.method == 'inspectBackup') {
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess-v62-audio',
              'albumCount': 2,
              'photoCount': 8,
              'motionPhotoCount': 2,
              'whisperCount': 4,
              'customAudioCount': 2,
              'customAudioBytes': 6 * 1024 * 1024,
              'estimatedBytes': 24 * 1024 * 1024,
            };
          }
          if (call.method == 'cancelRestore') return true;
          return null;
        });

        final store = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await store.load();
        await interactionStore.load();
        addTearDown(store.dispose);
        addTearDown(interactionStore.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings'),
                    onPressed: () {
                      unawaited(
                        showGallerySettingsSheet(
                          context,
                          libraryStore: store,
                          interactionStore: interactionStore,
                          theme: AdaptivePhotoTheme.fallbackDark,
                        ),
                      );
                    },
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_settings')));
        await _pumpFrames(tester, 400);

        await tester.tap(find.byKey(const Key('settings_export_backup_btn')));
        await _pumpFrames(tester, 250);
        await tester.tap(
          find.byKey(const Key('backup_export_passphrase_confirm_btn')),
        );
        await _pumpFrames(tester, 350);
        expect(
          find.text('已导出 2 本相册 · 8 张照片（含 2 张动态） · 含 2 首专属配乐'),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('settings_restore_backup_btn')));
        await _pumpFrames(tester, 350);
        expect(
          find.descendant(
            of: find.byKey(const Key('backup_restore_preview_dialog')),
            matching: find.textContaining('2 首专属配乐'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.text('取消'));
        await _pumpFrames(tester, 250);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });

  group('4. 明信片 2 行悄悄话防溢出与统一错误码/脱敏诊断日志', () {
    testWidgets(
      'PostcardExportSheet 拍立得与杂志胶片卡 2 行长悄悄话在 360dp + 1.3x/1.5x 大字体下零溢出',
      (tester) async {
        final tempDir = Directory.systemTemp.createTempSync('v62_postcard_');
        addTearDown(() {
          if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
        });
        final imgPath = (await tester.runAsync(
          () => _writeSolidPng(tempDir, fileName: 'postcard.png'),
        ))!;

        const longWhispers = <WhisperNote>[
          WhisperNote(
            author: '我',
            text: '希望以后的每一个黄昏，都能这样牵着你的手一起慢慢散步到天黑，把每次心跳都留在这张纸片里',
            timeLabel: '19:20',
            isUserCreated: true,
          ),
          WhisperNote(
            author: '你',
            text: '第二条悄悄话也会被妥善收藏在背面，永远不褪色',
            timeLabel: '19:25',
            isUserCreated: true,
          ),
        ];
        final photo = _makePhoto(
          id: 'p_card',
          assetPath: imgPath,
          dateLabel: '2026.05.20',
          caption: '那天的晚风吹过海岸线，路灯把两个人的影子拉得很长很长',
          presetWhispers: longWhispers,
        );
        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });
        final libraryStore = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await libraryStore.load();
        await interactionStore.load();
        libraryStore.updateCoupleProfile(
          coupleLabel: '我 & 你',
          anniversaryDate: '2024.05.20',
        );
        final album = libraryStore.createAlbum(
          title: '海风明信片',
          initialPhotos: <PhotoItem>[photo],
        );
        final entry = LibraryPhotoEntry(album: album, photo: photo);
        addTearDown(libraryStore.dispose);
        addTearDown(interactionStore.dispose);

        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: TextButton(
                      key: const Key('open_postcard'),
                      onPressed: () {
                        unawaited(
                          showPostcardExportSheet(
                            context,
                            entry: entry,
                            libraryStore: libraryStore,
                            interactionStore: interactionStore,
                            theme: AdaptivePhotoTheme.fallbackDark,
                          ),
                        );
                      },
                      child: const Text('导出明信片'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_postcard')));
        await _pumpFrames(tester, 450);

        // 勾选「悄悄话」开关，检验拍立得版式：精选首条 2 行展示 + 「等 2 条悄悄话」提示，零溢出
        await tester.tap(find.text('悄悄话'));
        await _pumpFrames(tester, 300);
        expect(find.text('等 2 条悄悄话'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 切至杂志胶片卡版式：同样 2 行完整展示且零溢出
        await tester.tap(find.text('杂志胶片卡'));
        await _pumpFrames(tester, 350);
        expect(find.textContaining('希望以后的每一个黄昏'), findsOneWidget);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );

    testWidgets(
      'DiagnosticLogService 80 条上限/零敏感泄露 + 设置面板连点版本号 5 次复制脱敏摘要',
      (tester) async {
        final log = DiagnosticLogService.instance;
        log.clear();

        // 注入超过 80 条并夹带恶意路径/中文/悄悄话内容，验证全部清洗拦截
        for (var i = 0; i < 95; i++) {
          log.record(
            module: i == 94 ? '/data/user/0/user_audio/私密曲名.mp3' : 'backup',
            action: i == 94 ? '我的相册悄悄话' : 'export',
            code: i == 94 ? 'C:\\secret\\path' : 'disk_full',
            timestampMs: 1765000000000 + i * 1000,
          );
        }
        expect(log.events.length, DiagnosticLogService.maxEvents);
        expect(log.events.last.module, 'app');
        expect(log.events.last.action, 'op');
        expect(log.events.last.code, 'unknown');

        // 验证所有结构化错误码均映射到清晰中文且无路径泄露
        const codes = <String>[
          'disk_full',
          'insufficient_space',
          'permission_denied',
          'decode_failed',
          'unsupported_audio',
          'audio_too_large',
          'audio_too_long',
          'audio_too_short',
          'corrupted_archive',
          'corrupt_archive',
          'invalid_manifest',
          'checksum_mismatch',
          'unreadable_media',
          'invalid_session',
          'cancelled',
          'busy',
          'io_error',
        ];
        for (final code in codes) {
          final msg = DiagnosticLogService.describeStructuredError(code);
          expect(msg, isNotEmpty);
          expect(msg, isNot(contains('/data/')));
          expect(msg, isNot(contains('/storage/')));
          expect(msg, isNot(contains('\\')));
          expect(msg, isNot(contains('user_audio')));
          expect(msg, isNot(contains('user_photos')));
        }

        // Mock 原生 exportDiagnostics + 剪贴板，测试连点 5 次版本号复制脱敏诊断摘要
        messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
          if (call.method == 'exportDiagnostics') {
            return <Map<String, Object>>[
              <String, Object>{
                'timestampMs': 1765000999000,
                'module': 'audio_import',
                'action': 'pick',
                'code': 'unsupported_audio',
                'count': 1,
              },
            ];
          }
          return null;
        });

        String? copiedClipboardText;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            final args = call.arguments as Map<Object?, Object?>;
            copiedClipboardText = args['text'] as String?;
            return null;
          }
          return null;
        });

        final storage = <String, String>{};
        messenger.setMockMethodCallHandler(_storageChannel, (call) async {
          final fileName = _resolveStorageFile(call.arguments);
          if (call.method == 'read') return storage[fileName];
          if (call.method == 'write') {
            final args = call.arguments as Map<Object?, Object?>;
            storage[fileName] = args['content'] as String;
            return true;
          }
          return null;
        });

        final store = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        await store.load();
        await interactionStore.load();
        addTearDown(store.dispose);
        addTearDown(interactionStore.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    key: const Key('open_settings'),
                    onPressed: () {
                      unawaited(
                        showGallerySettingsSheet(
                          context,
                          libraryStore: store,
                          interactionStore: interactionStore,
                          theme: AdaptivePhotoTheme.fallbackDark,
                        ),
                      );
                    },
                    child: const Text('打开设置'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_settings')));
        await _pumpFrames(tester, 400);

        final footer = find.byKey(const Key('settings_version_footer'));
        expect(footer, findsOneWidget);

        for (var i = 0; i < 4; i++) {
          await tester.tap(footer);
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(copiedClipboardText, isNull);

        // 第 5 次点击触发复制脱敏诊断摘要
        await tester.tap(footer);
        await _pumpFrames(tester, 300);

        expect(copiedClipboardText, isNotNull);
        expect(copiedClipboardText, contains('WithYou Diagnostics (Sanitized)'));
        expect(copiedClipboardText, contains('audio_import.pick -> unsupported_audio'));
        expect(copiedClipboardText, isNot(contains('user_audio')));
        expect(copiedClipboardText, isNot(contains('私密曲名')));
        expect(copiedClipboardText, isNot(contains('我的相册悄悄话')));
        expect(copiedClipboardText, isNot(contains('/data/')));
        expect(find.text('已复制脱敏诊断摘要'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      },
    );
  });
}
