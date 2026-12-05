import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/local_media_picker_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/local_media_gallery_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/couple_label_parser.dart';
import 'package:couple_photo_prototype/utils/lunar_calendar.dart';
import 'package:couple_photo_prototype/widgets/couple_anniversary_sheet.dart';
import 'package:couple_photo_prototype/widgets/widget_studio_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _localGalleryChannel = MethodChannel(
  'couple_photo_prototype/local_gallery',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);

/// 1×1 合法透明 PNG 字节，用于在 Widget 测试中通过 `Image.memory` 解码。
final Uint8List _kTinyPng = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

Future<void> _pumpFrames(WidgetTester tester, int ms) async {
  const int step = 50;
  for (int elapsed = 0; elapsed < ms; elapsed += step) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, null);
    messenger.setMockMethodCallHandler(_localGalleryChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    LocalMediaGalleryService.instance.clearThumbnailCache();
  });

  group('1900–2100 纯 Dart 公农历互转与闰月算法（LunarCalendar）', () {
    test('201 年位图长度、天文台基准点互转与全年份正月初一往返一致', () {
      expect(LunarCalendar.lunarInfo.length, 201);

      final checks = <(DateTime, int, int, int, bool)>[
        (DateTime(1900, 1, 31), 1900, 1, 1, false),
        (DateTime(1901, 1, 20), 1900, 12, 1, false),
        (DateTime(2000, 2, 5), 2000, 1, 1, false),
        (DateTime(2020, 1, 25), 2020, 1, 1, false),
        (DateTime(2020, 5, 23), 2020, 4, 1, true),
        (DateTime(2020, 10, 1), 2020, 8, 15, false),
        (DateTime(2023, 1, 22), 2023, 1, 1, false),
        (DateTime(2023, 3, 22), 2023, 2, 1, true),
        (DateTime(2024, 2, 10), 2024, 1, 1, false),
        (DateTime(2024, 9, 17), 2024, 8, 15, false),
        (DateTime(2025, 1, 29), 2025, 1, 1, false),
        (DateTime(2025, 7, 25), 2025, 6, 1, true),
        (DateTime(2025, 8, 3), 2025, 6, 10, true),
        (DateTime(2025, 10, 6), 2025, 8, 15, false),
        (DateTime(2026, 2, 17), 2026, 1, 1, false),
        (DateTime(2026, 9, 25), 2026, 8, 15, false),
        (DateTime(2028, 1, 26), 2028, 1, 1, false),
        (DateTime(2050, 1, 23), 2050, 1, 1, false),
        (DateTime(2100, 2, 9), 2100, 1, 1, false),
      ];

      for (final (solar, y, m, d, leap) in checks) {
        final toLunar = LunarCalendar.solarToLunar(solar);
        expect(toLunar, LunarDate(year: y, month: m, day: d, isLeapMonth: leap));
        final backSolar = LunarCalendar.lunarToSolar(
          y,
          m,
          d,
          isLeapMonth: leap,
        );
        expect(backSolar, solar);
      }

      // 1900–2100 全部 201 年的正月初一、闰月初一与腊月初一（覆盖闰月后月份）双向校验
      for (var y = LunarCalendar.minYear; y <= LunarCalendar.maxYear; y++) {
        final newYearSolar = LunarCalendar.lunarToSolar(y, 1, 1)!;
        final back = LunarCalendar.solarToLunar(newYearSolar);
        expect(back, LunarDate(year: y, month: 1, day: 1));

        final decSolar = LunarCalendar.lunarToSolar(y, 12, 1)!;
        final decBack = LunarCalendar.solarToLunar(decSolar);
        expect(decBack, LunarDate(year: y, month: 12, day: 1));

        final leap = LunarCalendar.leapMonthOfYear(y);
        if (leap > 0) {
          final leapSolar = LunarCalendar.lunarToSolar(
            y,
            leap,
            1,
            isLeapMonth: true,
          )!;
          final leapBack = LunarCalendar.solarToLunar(leapSolar);
          expect(
            leapBack,
            LunarDate(year: y, month: leap, day: 1, isLeapMonth: true),
          );
        }
      }
    });

    test('中文农历格式化、平年无闰月回落正同月与小月钳制规则', () {
      expect(LunarCalendar.formatMonthDay(8, 15), '农历八月十五');
      expect(
        LunarCalendar.formatMonthDay(6, 10, isLeapMonth: true),
        '闰六月初十',
      );
      expect(LunarCalendar.formatDayOnly(1), '初一');
      expect(LunarCalendar.formatDayOnly(10), '初十');
      expect(LunarCalendar.formatDayOnly(20), '二十');
      expect(LunarCalendar.formatDayOnly(29), '廿九');
      expect(LunarCalendar.formatDayOnly(30), '三十');

      // 2025 年有闰六月；2026 年无闰六月 -> 回落至 2026 年正六月初十
      expect(LunarCalendar.leapMonthOfYear(2025), 6);
      expect(LunarCalendar.leapMonthOfYear(2026), 0);

      final fallback2026 = LunarCalendar.resolveOccurrenceInLunarYear(
        lunarYear: 2026,
        targetMonth: 6,
        targetDay: 10,
        targetIsLeapMonth: true,
      )!;
      expect(fallback2026.isLeapMonthFallback, isTrue);
      expect(fallback2026.actualLunarDate.isLeapMonth, isFalse);
      expect(fallback2026.actualLunarDate.month, 6);
      expect(fallback2026.actualLunarDate.day, 10);
      expect(
        fallback2026.solarDate,
        LunarCalendar.lunarToSolar(2026, 6, 10, isLeapMonth: false),
      );

      // 小月（29天）无三十时自动钳制为廿九
      var testedSmallMonth = false;
      for (var m = 1; m <= 12; m++) {
        if (LunarCalendar.monthDays(2026, m) == 29) {
          final clamped = LunarCalendar.resolveOccurrenceInLunarYear(
            lunarYear: 2026,
            targetMonth: m,
            targetDay: 30,
          )!;
          expect(clamped.isDayClamped, isTrue);
          expect(clamped.actualLunarDate.day, 29);
          testedSmallMonth = true;
          break;
        }
      }
      expect(testedSmallMonth, isTrue);
    });
  });

  group('AnniversaryItem & PhotoMediaType 向后兼容与农历计算', () {
    test('旧版无 calendarType JSON 无损解析，农历闰月纪念日平年回落标注与 APNG 兼容', () {
      // 1) V7 旧版 JSON 向后兼容
      final legacy = AnniversaryItem.tryFromJson(
        <String, dynamic>{
          'id': 'legacy_1',
          'title': '在一起',
          'date': '2024.05.20',
          'repeatYearly': true,
          'isPrimary': true,
        },
        normalizeDate: AlbumLibraryStore.normalizeAnniversaryDate,
      )!;
      expect(legacy.calendarType, AnniversaryItem.calendarTypeSolar);
      expect(legacy.isSolar, isTrue);
      expect(legacy.isLeapMonth, isFalse);
      expect(legacy.leadDays, const <int>[7, 1, 0]);
      expect(legacy.reminderEnabled, isFalse);

      // 2) V8 农历闰六月初十纪念日与平年 2026 回落计算
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      final lunarLeapItem = store.addAnniversary(
        title: '闰月生日',
        date: '2025.06.10',
        repeatYearly: true,
        calendarType: AnniversaryItem.calendarTypeLunar,
        isLeapMonth: true,
        leadDays: const <int>[7, 3, 0],
        reminderEnabled: true,
      );
      expect(lunarLeapItem.isLunar, isTrue);
      expect(lunarLeapItem.isLeapMonth, isTrue);
      expect(lunarLeapItem.displayDateLabel, '闰六月初十');

      final serialized = lunarLeapItem.toJson();
      final reparsed = AnniversaryItem.tryFromJson(
        serialized,
        normalizeDate: AlbumLibraryStore.normalizeAnniversaryDate,
      )!;
      expect(reparsed, lunarLeapItem);

      // 在 2026-07-01 查询：2026 年无闰六月，应回落至 2026 正六月初十并给出标注
      final resolved = store.resolveNearestAnniversaryOn(DateTime(2026, 7, 1))!;
      expect(resolved.isLeapMonthFallback, isTrue);
      expect(resolved.anniversaryNumber, 1);
      expect(
        resolved.nextOccurrence,
        LunarCalendar.lunarToSolar(2026, 6, 10, isLeapMonth: false),
      );
      expect(resolved.panelSubtitle, contains('闰六月初十'));
      expect(resolved.panelSubtitle, contains('无闰月'));

      // 3) PhotoMediaType.animatedPng 向下 100% 兼容
      expect(
        PhotoMediaType.fromStorage('animated_png'),
        PhotoMediaType.animatedPng,
      );
      const apngPhoto = PhotoItem(
        id: 'p_apng',
        assetPath: '/tmp/a.png',
        timeLabel: '10:00',
        caption: '',
        aspectHint: 'square',
        mediaType: 'animated_png',
      );
      expect(apngPhoto.resolvedMediaType, PhotoMediaType.animatedPng);
      expect(apngPhoto.isAnimatedImage, isTrue);
      expect(apngPhoto.isMotion, isTrue);
      expect(apngPhoto.motionBadgeLabel, 'APNG');

      const webpPhoto = PhotoItem(
        id: 'p_webp',
        assetPath: '/tmp/a.webp',
        timeLabel: '10:00',
        caption: '',
        aspectHint: 'square',
        mediaType: 'animated_webp',
      );
      expect(webpPhoto.isAnimatedImage, isTrue);
      expect(webpPhoto.motionBadgeLabel, 'GIF');
    });
  });

  group('RitualsStore 分舱持久化、脱敏排除回收站/暗室与原生通道', () {
    test('读写 rituals_state.json 保留 M3/M4 预留字段，脱敏快照严禁泄露回收站与暗室并限 30 张', () async {
      final storageFiles = <String, String>{
        'rituals_state.json': jsonEncode(<String, dynamic>{
          'schemaVersion': 1,
          'widgetPreference': <String, dynamic>{
            'sourceMode': 'all',
            'themeOverride': 'tea_herb',
            'refreshHours': 12,
            'privacyTextOnly': false,
            'showTogetherDays': true,
          },
          'bucketList': <String, dynamic>{'completed': <String>['NO.001']},
          'timeCapsules': <Map<String, dynamic>>[
            <String, dynamic>{'id': 'cap_1', 'status': 'sealed'},
          ],
        }),
      };
      Map<Object?, Object?>? lastSyncedSnapshot;
      Map<Object?, Object?>? lastRemindersPayload;
      String? lastPinnedSize;

      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        final args = call.arguments as Map?;
        final fileName = args?['fileName'] as String? ?? '';
        if (call.method == 'readDetailed') {
          final content = storageFiles[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        }
        if (call.method == 'read') {
          return storageFiles[fileName];
        }
        if (call.method == 'writeDetailed') {
          storageFiles[fileName] = args?['content'] as String? ?? '';
          return <String, dynamic>{'ok': true};
        }
        if (call.method == 'write') {
          storageFiles[fileName] = args?['content'] as String? ?? '';
          return true;
        }
        return null;
      });

      messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
        switch (call.method) {
          case 'syncWidgetSnapshot':
            lastSyncedSnapshot = call.arguments as Map<Object?, Object?>?;
            return true;
          case 'scheduleReminders':
            lastRemindersPayload = call.arguments as Map<Object?, Object?>?;
            return true;
          case 'consumePendingDeepLink':
            return <String, dynamic>{
              'albumId': 'album_public',
              'photoId': 'pub_1',
              'tab': 'moments',
            };
          case 'requestPinWidget':
            lastPinnedSize = (call.arguments as Map?)?['size'] as String?;
            return <String, dynamic>{'supported': true, 'requested': true};
          case 'requestNotificationPermission':
            return true;
          default:
            return null;
        }
      });

      final ritualsStore = RitualsStore();
      final libraryStore = AlbumLibraryStore();
      addTearDown(ritualsStore.dispose);
      addTearDown(libraryStore.dispose);

      await ritualsStore.load();
      expect(ritualsStore.widgetPreference.sourceMode, 'all');
      expect(ritualsStore.widgetPreference.themeOverride, 'tea_herb');
      expect(ritualsStore.widgetPreference.refreshHours, 12);
      expect(ritualsStore.state.bucketList?['completed'], contains('NO.001'));
      expect(ritualsStore.state.timeCapsules.length, 1);

      // 构造 35 张公开活跃照 + 1 张伪装暗室路径照 + 移入回收站 1 张
      await libraryStore.load();
      final photos = <PhotoItem>[
        for (var i = 0; i < 35; i++)
          PhotoItem(
            id: 'pub_$i',
            assetPath: '/data/user/0/app/files/user_photos/pub_$i.jpg',
            timeLabel: '12:00',
            caption: '公开回忆 $i',
            aspectHint: 'portrait',
            dateLabel: '2026.05.20',
            createdAtMs: 1700000000000 + i * 1000,
          ),
        const PhotoItem(
          id: 'vault_leak',
          assetPath: '/data/user/0/app/files/private_vault/secret.wyv',
          timeLabel: '22:00',
          caption: '绝密',
          aspectHint: 'portrait',
        ),
      ];
      final album = libraryStore.createAlbum(
        title: '公开影集',
        initialPhotos: photos,
      );
      libraryStore.addAnniversary(
        title: '在一起',
        date: '2024.05.20',
        isPrimary: true,
        reminderEnabled: true,
      );
      // 将 pub_0 移入回收站
      await libraryStore.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['pub_0'],
      );
      expect(libraryStore.trashItems.length, 1);

      await ritualsStore.syncFromLibrary(libraryStore);
      expect(lastSyncedSnapshot, isNotNull);
      expect(lastRemindersPayload, isNotNull);

      final syncedPhotos = (lastSyncedSnapshot!['photos'] as List)
          .cast<Map<Object?, Object?>>();
      expect(syncedPhotos.length, RitualsStore.maxSnapshotPhotos);
      final syncedIds = syncedPhotos.map((e) => e['id']).toSet();
      expect(syncedIds.contains('pub_0'), isFalse, reason: '回收站照片严禁进入小组件快照');
      expect(syncedIds.contains('vault_leak'), isFalse, reason: '暗室路径严禁进入小组件快照');

      // 开启防偷窥纯文字模式并持久化 -> photos 为空，且 M3/M4 预留字段不丢失
      await ritualsStore.updateWidgetPreference(
        ritualsStore.widgetPreference.copyWith(privacyTextOnly: true),
        libraryStore: libraryStore,
      );
      expect((lastSyncedSnapshot!['photos'] as List), isEmpty);
      expect(lastSyncedSnapshot!['privacyTextOnly'], isTrue);

      final persisted =
          jsonDecode(storageFiles['rituals_state.json']!) as Map<String, dynamic>;
      expect(persisted['bucketList'], isNotNull);
      expect(persisted['timeCapsules'], isNotEmpty);

      // 验证 reloadFromDisk 在备份恢复后强制重读磁盘新配置
      storageFiles['rituals_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': 1,
        'widgetPreference': <String, dynamic>{
          'sourceMode': 'recent',
          'themeOverride': 'porcelain',
          'refreshHours': 3,
          'privacyTextOnly': false,
          'showTogetherDays': false,
        },
      });
      await ritualsStore.reloadFromDisk();
      expect(ritualsStore.widgetPreference.themeOverride, 'porcelain');
      expect(ritualsStore.widgetPreference.refreshHours, 3);
      expect(ritualsStore.widgetPreference.privacyTextOnly, isFalse);
      expect(ritualsStore.widgetPreference.showTogetherDays, isFalse);

      // 深链、固定添桌与通知权限 API 验证
      final deepLink = await ritualsStore.consumePendingDeepLink();
      expect(deepLink?['albumId'], 'album_public');
      expect(deepLink?['tab'], 'moments');

      final pinResult = await ritualsStore.requestPinWidget('4x2');
      expect(pinResult.supported, isTrue);
      expect(pinResult.requested, isTrue);
      expect(lastPinnedSize, '4x2');

      expect(await ritualsStore.requestNotificationPermission(), isTrue);
    });
  });

  group('LocalMediaPickerPage、WidgetStudioSheet 与 CoupleAnniversarySheet 交互测试', () {
    testWidgets('全分类切换、动图异步探针点亮徽章、筛选、多选并调用 importUrisDetailed 一步返回', (
      tester,
    ) async {
      List<String>? importedUris;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
        switch (call.method) {
          case 'checkPermission':
            return <String, dynamic>{'status': 'granted'};
          case 'listBuckets':
            return <String, dynamic>{
              'buckets': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': '__all__',
                  'name': '全部照片',
                  'count': 3,
                  'coverId': 'm1',
                },
                <String, dynamic>{
                  'id': 'b_wechat',
                  'name': '微信',
                  'count': 1,
                  'coverId': 'm3',
                },
              ],
            };
          case 'listMedia':
            final bucketId = (call.arguments as Map)['bucketId'] as String?;
            if (bucketId == 'b_wechat') {
              return <String, dynamic>{
                'hasMore': false,
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 'm3',
                    'uri': 'content://media/external/images/media/3',
                    'displayName': 'wechat_anim.png',
                    'mimeType': 'image/png',
                    'width': 1080,
                    'height': 1440,
                    'dateModifiedSec': 1700000300,
                    'quickMediaKind': 'still',
                  },
                ],
              };
            }
            return <String, dynamic>{
              'hasMore': false,
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'm1',
                  'uri': 'content://media/external/images/media/1',
                  'displayName': 'still.jpg',
                  'mimeType': 'image/jpeg',
                  'width': 1080,
                  'height': 1440,
                  'dateModifiedSec': 1700000100,
                  'quickMediaKind': 'still',
                },
                <String, dynamic>{
                  'id': 'm2',
                  'uri': 'content://media/external/images/media/2',
                  'displayName': 'live.jpg',
                  'mimeType': 'image/jpeg',
                  'width': 1080,
                  'height': 1440,
                  'dateModifiedSec': 1700000200,
                  'quickMediaKind': 'still',
                },
                <String, dynamic>{
                  'id': 'm3',
                  'uri': 'content://media/external/images/media/3',
                  'displayName': 'anim.png',
                  'mimeType': 'image/png',
                  'width': 1080,
                  'height': 1440,
                  'dateModifiedSec': 1700000300,
                  'quickMediaKind': 'still',
                },
              ],
            };
          case 'loadThumbnail':
            return _kTinyPng;
          case 'probeAnimatedBatch':
            return <String, dynamic>{
              'kinds': <String, String>{
                'm1': 'still',
                'm2': 'motion_photo',
                'm3': 'animated_png',
              },
            };
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'listPendingImports') return <Object?>[];
        if (call.method == 'importUrisDetailed') {
          final args = call.arguments as Map;
          importedUris = (args['uris'] as List).cast<String>();
          return <String, dynamic>{
            'operationId': 'op_v8_1',
            'status': 'success',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 0,
                'record': <String, dynamic>{
                  'path': '/data/user/0/app/files/user_photos/m2.jpg',
                  'width': 1080,
                  'height': 1440,
                  'aspectHint': 'portrait',
                  'dateLabel': '2026.12.05',
                  'timeLabel': '15:00',
                  'createdAtMs': 1700000200000,
                  'mediaType': 'motion_photo',
                },
              },
            ],
          };
        }
        return null;
      });

      final lib = AlbumLibraryStore();
      addTearDown(lib.dispose);
      await lib.load();
      final targetAlbum = lib.createAlbum(title: '周末漫步');

      LocalMediaPickerResult? pickerResult;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  key: const Key('open_picker_btn'),
                  onPressed: () async {
                    pickerResult = await showLocalMediaPickerPage(
                      context,
                      theme: theme,
                      libraryStore: lib,
                      initialAlbumId: targetAlbum.albumId,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_picker_btn')));
      await _pumpFrames(tester, 450);

      // 验证异步探针点亮 LIVE 与 APNG 徽章
      expect(find.byKey(const ValueKey<String>('local_picker_badge_m2')), findsOneWidget);
      expect(find.text('LIVE'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('local_picker_badge_m3')), findsOneWidget);
      expect(find.text('APNG'), findsOneWidget);

      // 切换「实况与动图」筛选 -> m1 静态图被过滤
      await tester.tap(find.byKey(const Key('local_picker_filter_animated')));
      await _pumpFrames(tester, 200);
      expect(find.byKey(const ValueKey<String>('local_picker_tile_m1')), findsNothing);
      expect(find.byKey(const ValueKey<String>('local_picker_tile_m2')), findsOneWidget);

      // 切回分类下拉 -> 切换到「微信」分类
      await tester.tap(find.byKey(const Key('local_picker_bucket_dropdown')));
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('local_picker_bucket_sheet')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('local_picker_bucket_search_input')),
        '微信',
      );
      await _pumpFrames(tester, 150);
      await tester.tap(
        find.byKey(const ValueKey<String>('local_picker_bucket_item_b_wechat')),
      );
      await _pumpFrames(tester, 300);
      expect(find.byKey(const ValueKey<String>('local_picker_tile_m3')), findsOneWidget);

      // 选中 m3 并一步导入
      await tester.tap(find.byKey(const ValueKey<String>('local_picker_tile_m3')));
      await _pumpFrames(tester, 150);
      expect(find.text('导入(1)'), findsOneWidget);

      await tester.tap(find.byKey(const Key('local_picker_import_btn')));
      await _pumpFrames(tester, 400);

      expect(importedUris, <String>['content://media/external/images/media/3']);
      expect(pickerResult, isNotNull);
      expect(pickerResult!.targetAlbumId, targetAlbum.albumId);
      expect(pickerResult!.records.length, 1);
      expect(pickerResult!.records.first.mediaType, 'motion_photo');
    });

    testWidgets('权限拒绝优雅降级：展示引导并支持一键切回系统照片选择器兜底', (tester) async {
      var systemPickerCalled = false;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
        if (call.method == 'checkPermission' ||
            call.method == 'requestPermission') {
          return <String, dynamic>{'status': 'denied'};
        }
        return null;
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'listPendingImports') return <Object?>[];
        if (call.method == 'pickPhotosDetailed') {
          systemPickerCalled = true;
          return <String, dynamic>{
            'operationId': 'op_fallback_1',
            'status': 'success',
            'items': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 0,
                'record': <String, dynamic>{
                  'path': '/data/user/0/app/files/user_photos/sys.jpg',
                  'width': 1200,
                  'height': 1600,
                  'aspectHint': 'portrait',
                  'dateLabel': '2026.12.05',
                  'timeLabel': '16:00',
                  'createdAtMs': 1700000500000,
                },
              },
            ],
          };
        }
        return null;
      });

      final lib = AlbumLibraryStore();
      addTearDown(lib.dispose);
      await lib.load();
      final album = lib.createAlbum(title: '兜底测试');
      LocalMediaPickerResult? pickerResult;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                key: const Key('open_denied_picker'),
                onPressed: () async {
                  pickerResult = await showLocalMediaPickerPage(
                    context,
                    theme: theme,
                    libraryStore: lib,
                    initialAlbumId: album.albumId,
                    lockTargetAlbum: true,
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open_denied_picker')));
      await _pumpFrames(tester, 400);

      expect(find.byKey(const Key('local_picker_permission_guide')), findsOneWidget);
      await tester.tap(find.byKey(const Key('local_picker_system_fallback_btn')));
      await _pumpFrames(tester, 400);

      expect(systemPickerCalled, isTrue);
      expect(pickerResult, isNotNull);
      expect(pickerResult!.targetAlbumId, album.albumId);
      expect(pickerResult!.records.single.path, contains('sys.jpg'));
    });

    testWidgets('WidgetStudioSheet 预览/防偷窥开关与不支持添桌自动展开指引 + 纪念日农历提醒保存联动', (
      tester,
    ) async {
      var remindersScheduledCount = 0;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        if (call.method == 'read' || call.method == 'readDetailed') return null;
        if (call.method == 'writeDetailed') return <String, dynamic>{'ok': true};
        return true;
      });
      messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
        if (call.method == 'syncWidgetSnapshot') return true;
        if (call.method == 'scheduleReminders') {
          remindersScheduledCount++;
          return true;
        }
        if (call.method == 'requestPinWidget') {
          return <String, dynamic>{'supported': false, 'requested': false};
        }
        if (call.method == 'requestNotificationPermission') return true;
        return null;
      });

      final lib = AlbumLibraryStore();
      final rituals = RitualsStore();
      addTearDown(lib.dispose);
      addTearDown(rituals.dispose);
      await lib.load();
      await rituals.load();
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: Column(
                children: <Widget>[
                  ElevatedButton(
                    key: const Key('open_widget_studio'),
                    onPressed: () => showWidgetStudioSheet(
                      context,
                      theme: theme,
                      libraryStore: lib,
                      ritualsStore: rituals,
                    ),
                    child: const Text('Widget'),
                  ),
                  ElevatedButton(
                    key: const Key('open_anniv_sheet'),
                    onPressed: () => showCoupleAnniversarySheet(
                      context,
                      libraryStore: lib,
                      theme: theme,
                      ritualsStore: rituals,
                    ),
                    child: const Text('Anniv'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      // 1) 打开小组件工坊：切换 2x2 预览、开启防偷窥模式、点一键添桌降级显示手动指引
      await tester.tap(find.byKey(const Key('open_widget_studio')));
      await _pumpFrames(tester, 350);
      expect(find.byKey(const Key('widget_studio_sheet')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('widget_size_2x2')));
      await _pumpFrames(tester, 200);
      expect(find.byKey(const ValueKey<String>('widget_preview_2x2')), findsOneWidget);

      final privacySwitch = find.byKey(const Key('widget_privacy_text_switch'));
      await tester.ensureVisible(privacySwitch);
      await tester.tap(privacySwitch);
      await _pumpFrames(tester, 250);
      expect(rituals.widgetPreference.privacyTextOnly, isTrue);

      final pinBtn = find.byKey(const Key('widget_pin_btn'));
      await tester.ensureVisible(pinBtn);
      await tester.tap(pinBtn);
      await _pumpFrames(tester, 300);
      expect(find.byKey(const Key('widget_manual_guide_card')), findsOneWidget);

      Navigator.of(tester.element(find.byKey(const Key('widget_studio_sheet')))).pop();
      await _pumpFrames(tester, 300);

      // 2) 打开纪念日面板：新增一条农历开启提醒的纪念日并验证 scheduleReminders 联动
      final beforeCount = remindersScheduledCount;
      await tester.tap(find.byKey(const Key('open_anniv_sheet')));
      await _pumpFrames(tester, 350);
      await tester.tap(find.byKey(const Key('anniversary_add_btn')));
      await _pumpFrames(tester, 350);

      await tester.enterText(
        find.byKey(const Key('anniversary_title_input')),
        '农历中秋约会',
      );
      await tester.tap(find.byKey(const Key('anniversary_calendar_lunar')));
      await _pumpFrames(tester, 200);

      final remSwitch = find.byKey(const Key('anniversary_reminder_switch'));
      await tester.ensureVisible(remSwitch);
      await tester.tap(remSwitch);
      await _pumpFrames(tester, 200);

      await tester.tap(find.byKey(const Key('anniversary_editor_save_btn')));
      await _pumpFrames(tester, 400);

      expect(lib.anniversaries.length, 1);
      expect(lib.anniversaries.single.isLunar, isTrue);
      expect(lib.anniversaries.single.reminderEnabled, isTrue);
      expect(remindersScheduledCount, greaterThan(beforeCount));
    });

    testWidgets('红队对抗：分页 hasMore 零 build 期 setState 异常、320×568 @1.5x 零溢出、畸形通道安全降级', (
      tester,
    ) async {
      var listMediaCalls = 0;
      var openSettingsCalled = false;
      messenger.setMockMethodCallHandler(_storageChannel, (call) async {
        // 模拟损坏 JSON 字符串
        if (call.method == 'readDetailed') {
          return <String, dynamic>{
            'ok': true,
            'exists': true,
            'content': '{broken-json',
          };
        }
        if (call.method == 'read') return null;
        return true;
      });
      messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
        // 模拟原生返回非预期类型，验证 TypeError 兜底不崩
        if (call.method == 'consumePendingDeepLink') return 'unexpected_string';
        if (call.method == 'requestPinWidget') return 12345;
        if (call.method == 'requestNotificationPermission') return 'yes';
        return true;
      });
      messenger.setMockMethodCallHandler(_localGalleryChannel, (call) async {
        switch (call.method) {
          case 'checkPermission':
            return <String, dynamic>{'status': 'granted'};
          case 'listBuckets':
            return <String, dynamic>{
              'buckets': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': '__all__',
                  'name': '全部照片',
                  'count': 2,
                  'coverId': 'p1',
                },
              ],
            };
          case 'listMedia':
            listMediaCalls++;
            if (listMediaCalls == 1) {
              return <String, dynamic>{
                'hasMore': true,
                'items': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'id': 'p1',
                    'uri': 'content://media/external/images/media/1',
                    'displayName': 'a.jpg',
                    'mimeType': 'image/jpeg',
                    'width': double.nan,
                    'height': double.infinity,
                    'dateModifiedSec': 1700000100,
                    'quickMediaKind': 'motion_photo',
                  },
                ],
              };
            }
            return <String, dynamic>{
              'hasMore': false,
              'items': <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'p2',
                  'uri': 'content://media/external/images/media/2',
                  'displayName': 'b.jpg',
                  'mimeType': 'image/jpeg',
                  'width': 1000,
                  'height': 1000,
                  'dateModifiedSec': 1700000200,
                  'quickMediaKind': 'still',
                },
              ],
            };
          case 'loadThumbnail':
            return _kTinyPng;
          case 'probeAnimatedBatch':
            return <String, dynamic>{'kinds': <String, String>{}};
          case 'openAppSettings':
            openSettingsCalled = true;
            return true;
          default:
            return null;
        }
      });
      messenger.setMockMethodCallHandler(_mediaChannel, (call) async {
        if (call.method == 'listPendingImports') return <Object?>[];
        return null;
      });

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final rituals = RitualsStore();
      final lib = AlbumLibraryStore();
      addTearDown(rituals.dispose);
      addTearDown(lib.dispose);
      await rituals.load();
      await lib.load();
      expect(await rituals.consumePendingDeepLink(), isNull);
      expect((await rituals.requestPinWidget('2x2')).supported, isFalse);
      expect(await rituals.requestNotificationPermission(), isFalse);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: LocalMediaPickerPage(
            theme: theme,
            libraryStore: lib,
          ),
        ),
      );
      await _pumpFrames(tester, 500);

      // 触发 hasMore 第二页加载无 build 期 setState 异常，且 320dp @1.5x 零溢出
      expect(listMediaCalls, greaterThanOrEqualTo(2));
      expect(find.byKey(const ValueKey<String>('local_picker_tile_p2')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey<String>('local_picker_tile_p1')));
      await _pumpFrames(tester, 200);
      expect(tester.takeException(), isNull);

      // 320×568 @1.5x 下校验 WidgetStudioSheet 零溢出
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: const TextScaler.linear(1.5),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                key: const Key('narrow_widget_studio'),
                onPressed: () => showWidgetStudioSheet(
                  context,
                  theme: theme,
                  libraryStore: lib,
                  ritualsStore: rituals,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('narrow_widget_studio')));
      await _pumpFrames(tester, 400);
      expect(find.byKey(const Key('widget_studio_sheet')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 验证 openAppSettings 封装
      expect(await LocalMediaGalleryService.instance.openAppSettings(), isTrue);
      expect(openSettingsCalled, isTrue);
    });
  });

  group('CoupleLabelParser 双人档案 2.0 落款解析契约', () {
    test('完整支持 4 种连接符、姓名含「与」防误拆、单名/空串兜底与署名/发件人推导', () {
      expect(CoupleLabelParser.connectors, const <String>['&', '·', '与', '♡']);

      final empty = CoupleLabelParser.parse('   ');
      expect(empty.selfName, '我');
      expect(empty.partnerName, '你');
      expect(empty.connector, '&');

      final single = CoupleLabelParser.parse('林晚');
      expect(single.selfName, '林晚');
      expect(single.partnerName, '你');
      expect(single.connector, '&');

      final dot = CoupleLabelParser.parse('林晚 · 陈屿');
      expect(dot.selfName, '林晚');
      expect(dot.partnerName, '陈屿');
      expect(dot.connector, '·');

      final heart = CoupleLabelParser.parse('林晚♡陈屿');
      expect(heart.selfName, '林晚');
      expect(heart.partnerName, '陈屿');
      expect(heart.connector, '♡');

      final yu = CoupleLabelParser.parse('林晚 与 陈屿');
      expect(yu.selfName, '林晚');
      expect(yu.partnerName, '陈屿');
      expect(yu.connector, '与');

      // 姓名含「与」字但显式用 & 连接时，绝不误拆
      final containsYu = CoupleLabelParser.parse('林与安 & 陈屿');
      expect(containsYu.selfName, '林与安');
      expect(containsYu.partnerName, '陈屿');
      expect(containsYu.connector, '&');

      expect(
        CoupleLabelParser.format(
          selfName: '林晚',
          partnerName: '陈屿',
          connector: '·',
        ),
        '林晚 · 陈屿',
      );
      expect(
        CoupleLabelParser.authorOptions('林晚 ♡ 陈屿'),
        const <String>['林晚', '陈屿'],
      );
      expect(CoupleLabelParser.primarySender('林晚 · 陈屿'), '林晚');
      expect(CoupleLabelParser.monogramOf('林晚'), '林');
      expect(CoupleLabelParser.monogramOf('alice'), 'A');
    });
  });
}
