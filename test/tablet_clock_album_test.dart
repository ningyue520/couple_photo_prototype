import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/pages/clock_album/clock_album_models.dart';
import 'package:couple_photo_prototype/pages/clock_album/clock_backdrop_stage.dart';
import 'package:couple_photo_prototype/pages/clock_album/clock_control_dock.dart';
import 'package:couple_photo_prototype/pages/clock_album/clock_face_avoidance.dart';
import 'package:couple_photo_prototype/pages/clock_album/faces/cinematic_glass_clock_face.dart';
import 'package:couple_photo_prototype/pages/clock_album/faces/dot_matrix_clock_face.dart';
import 'package:couple_photo_prototype/pages/clock_album/faces/frosted_flip_clock_face.dart';
import 'package:couple_photo_prototype/pages/clock_album/faces/liquid_whisper_clock_face.dart';
import 'package:couple_photo_prototype/pages/clock_album/faces/stacked_editorial_clock_face.dart';
import 'package:couple_photo_prototype/pages/clock_album/system_second_clock_controller.dart';
import 'package:couple_photo_prototype/pages/home/desk_floating_nav_rail.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/tablet_clock_album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/utils/lunar_calendar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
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
const EventChannel _soundEventsChannel = EventChannel(
  'couple_photo_prototype/sound_events',
);
const MethodChannel _ritualsChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _systemUxChannel = MethodChannel(
  'couple_photo_prototype/system_ux',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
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
      primaryHex: '#23201E',
      secondaryHex: '#181513',
      highlightHex: '#E2C08D',
      isLight: false,
    );

String _writePng(Directory dir, String name) {
  final file = File('${dir.path}${Platform.pathSeparator}$name');
  file.writeAsBytesSync(_kTinyPng, flush: true);
  return file.path;
}

PhotoItem _makePhoto(
  String id,
  String assetPath, {
  String caption = '傍晚的风吹过栈桥',
  String location = '京都南禅寺',
  String dateLabel = '2026.12.01',
  String aspectHint = 'landscape',
  String? sha256,
  int? takenAtMs,
  double? focusX,
  double? focusY,
  List<WhisperNote> presetWhispers = const <WhisperNote>[],
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:20',
    caption: caption,
    aspectHint: aspectHint,
    location: location,
    dateLabel: dateLabel,
    sha256: sha256,
    takenAtMs: takenAtMs ?? DateTime(2026, 12, 1, 18, 20).millisecondsSinceEpoch,
    focusX: focusX,
    focusY: focusY,
    presetWhispers: presetWhispers,
  );
}

void _noopVoid() {}

void _noopStyle(ClockFaceStyle _) {}

void _noopSource(ClockPhotoSource _) {}

Future<({CoupleSpaceStore me, CoupleSpaceStore partner})>
_createPairedCoupleStores({int baseNowMs = 1765000000000}) async {
  int clock = baseNowMs;
  int nextNow() {
    clock += 1000;
    return clock;
  }

  final me = CoupleSpaceStore(
    enableDiskPersistence: false,
    initialMemberId: 'mem_me_clock_v118',
    initialDeviceId: 'dev_me_tablet_v118',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: nextNow,
  );
  final partner = CoupleSpaceStore(
    enableDiskPersistence: false,
    initialMemberId: 'mem_ta_clock_v118',
    initialDeviceId: 'dev_ta_phone_v118',
    initialDisplayName: '陈屿',
    initialDeviceName: '陈屿的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: nextNow,
  );

  final invite = await me.createWaxPairingInvite(spaceName: '山海时钟画廊');
  await partner.acceptWaxPairingInvite(invite, myDisplayName: '陈屿');
  final receipt = partner.buildPartnerPairingReceipt()!;
  me.completePairingWithReceipt(receipt);
  return (me: me, partner: partner);
}

List<String> _installSystemUiModeInterceptor() {
  final List<String> recordedModes = <String>[];
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
      recordedModes.add('${call.arguments}');
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return recordedModes;
}

double _projectCoverAxis({
  required double coord,
  required double alignment,
  required double visibleRatio,
}) {
  return (coord - alignment * (1.0 - visibleRatio)) / visibleRatio;
}

List<String> _collectSemanticLabels(SemanticsNode node) {
  final List<String> labels = <String>[];
  void visit(SemanticsNode current) {
    final String label = current.label.trim();
    if (label.isNotEmpty) {
      labels.add(label);
    }
    current.visitChildren((SemanticsNode child) {
      visit(child);
      return true;
    });
  }

  visit(node);
  return labels;
}

ValueKey<String> _backdropKeyFor(PhotoItem photo) =>
    ValueKey<String>('clock_backdrop_${photo.id}_${photo.assetPath}');

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  const int step = 45;
  final int count = (totalMs / step).ceil();
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: step));
  }
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
}

Future<void> _runCapturingFlutterErrors(
  Future<void> Function(List<FlutterErrorDetails> errors) body,
) async {
  final List<FlutterErrorDetails> captured = <FlutterErrorDetails>[];
  final FlutterExceptionHandler? originalOnError = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    captured.add(details);
  };
  try {
    await body(captured);
  } finally {
    FlutterError.onError = originalOnError;
  }
}

Future<
  ({
    AlbumLibraryStore libraryStore,
    MemoryInteractionStore interactionStore,
    AlbumModel primaryAlbum,
    AlbumModel secondaryAlbum,
    PhotoItem firstPhoto,
    PhotoItem secondPhoto,
    PhotoItem thirdPhoto,
  })
>
_createSeededStores(Directory tempDir, {bool favoriteThird = true}) async {
  final p1 = _writePng(tempDir, 'clock_p1.png');
  final p2 = _writePng(tempDir, 'clock_p2.png');
  final p3 = _writePng(tempDir, 'clock_p3.png');

  final lib = AlbumLibraryStore(
    extractPalette: _stubPalette,
    useDetailedStorage: false,
  );
  await lib.load();
  lib.addAnniversary(
    title: '五周年',
    date: '2025.07.06',
    isPrimary: true,
    repeatYearly: true,
  );

  final photo1 = _makePhoto(
    'photo_lower_face',
    p1,
    location: '京都南禅寺',
    caption: '雨后庭院青苔很静',
    takenAtMs: DateTime(2026, 12, 1, 18, 30).millisecondsSinceEpoch,
    focusX: 0.10,
    focusY: 0.45,
    presetWhispers: const <WhisperNote>[
      WhisperNote(
        author: '林晚',
        text: '这片庭院的秋色真安静，想把此刻留很久。',
        timeLabel: '2026.11.20',
      ),
    ],
  );
  final photo2 = _makePhoto(
    'photo_no_whisper',
    p2,
    location: '大理洱海',
    caption: '傍晚的橘色海面',
    takenAtMs: DateTime(2026, 12, 1, 18, 20).millisecondsSinceEpoch,
    focusX: -0.20,
    focusY: -0.45,
  );
  final photo3 = _makePhoto(
    'photo_harbor',
    p3,
    location: '青岛栈桥',
    caption: '海风里的热拿铁',
    takenAtMs: DateTime(2026, 12, 1, 18, 10).millisecondsSinceEpoch,
    focusX: 0.0,
    focusY: 0.0,
  );

  final album1 = lib.createAlbum(
    title: '京都庭院',
    category: '旅行',
    initialPhotos: <PhotoItem>[photo1, photo2],
  );

  final album2 = lib.createAlbum(
    title: '冬日海港',
    category: '日常',
    initialPhotos: <PhotoItem>[photo3],
  );

  final mem = MemoryInteractionStore(useDetailedStorage: false);
  await mem.load();
  if (favoriteThird) {
    mem.toggleFavorite(photo3.id);
  }

  return (
    libraryStore: lib,
    interactionStore: mem,
    primaryAlbum: album1,
    secondaryAlbum: album2,
    firstPhoto: photo1,
    secondPhoto: photo2,
    thirdPhoto: photo3,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Map<String, String> storageFiles;
  late List<MethodCall> wakelockCalls;
  late List<MethodCall> soundCalls;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('v118_clock_album_');
    storageFiles = <String, String>{};
    wakelockCalls = <MethodCall>[];
    soundCalls = <MethodCall>[];
    SoundService.instance.acknowledgeAudioFocusLost();

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments is Map
          ? Map<Object?, Object?>.from(call.arguments as Map)
          : const <Object?, Object?>{};
      final fileName = (args['fileName'] as String?) ?? 'library_state.json';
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
    messenger.setMockMethodCallHandler(_localGalleryChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_systemUxChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_wakelockChannel, (call) async {
      wakelockCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(_soundChannel, (call) async {
      soundCalls.add(call);
      return null;
    });
    messenger.setMockMethodCallHandler(
      _syncChannel,
      (_) async => throw MissingPluginException('pure-memory test sync'),
    );
    for (final ev in <EventChannel>[
      _soundEventsChannel,
      _tiltChannel,
      _tiltLegacyChannel,
      _syncEventChannel,
    ]) {
      messenger.setMockStreamHandler(
        ev,
        MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
      );
    }
  });

  tearDown(() async {
    SoundService.instance.acknowledgeAudioFocusLost();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in <MethodChannel>[
      _storageChannel,
      _mediaChannel,
      _localGalleryChannel,
      _hapticsChannel,
      _soundChannel,
      _ritualsChannel,
      _systemUxChannel,
      _wakelockChannel,
      _syncChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    for (final ev in <EventChannel>[
      _soundEventsChannel,
      _tiltChannel,
      _tiltLegacyChannel,
      _syncEventChannel,
    ]) {
      messenger.setMockStreamHandler(ev, null);
    }
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  // =========================================================================
  // Group 1：整秒同步与零漂移
  // =========================================================================
  group('Group 1 · 整秒同步与零漂移（SystemSecondClockController）', () {
    testWidgets(
      '23:59:59.350 精准调度 650ms、跨午夜 00:00:00 刷新公历/星期/农历且 4 路监听零误触发',
      (tester) async {
        DateTime fakeNow = DateTime(2026, 12, 7, 23, 59, 59, 350);
        final controller = SystemSecondClockController(
          clock: () => fakeNow,
          autoStart: false,
        );

        int hourHits = 0;
        int minuteHits = 0;
        int hourMinuteHits = 0;
        int secondHits = 0;
        int dateHits = 0;
        controller.hourNotifier.addListener(() => hourHits++);
        controller.minuteNotifier.addListener(() => minuteHits++);
        controller.hourMinuteNotifier.addListener(() => hourMinuteHits++);
        controller.secondNotifier.addListener(() => secondHits++);
        controller.dateSnapshotNotifier.addListener(() => dateHits++);

        expect(controller.isTimerActive, isFalse);
        expect(controller.hourNotifier.value, 23);
        expect(controller.minuteNotifier.value, 59);
        expect(controller.hourMinuteNotifier.value, 23 * 60 + 59);
        expect(controller.secondNotifier.value, 59);
        expect(controller.dateSnapshotNotifier.value.dateKey, '2026.12.07');
        expect(controller.dateSnapshotNotifier.value.weekdayZh, '星期一');
        expect(controller.dateSnapshotNotifier.value.isNightCareWindow, isTrue);

        controller.start();
        expect(controller.lastScheduledDelayMs, 650);
        expect(controller.isTimerActive, isTrue);
        expect(controller.isPaused, isFalse);

        // 推进 649ms 尚未跨过整秒边界
        fakeNow = DateTime(2026, 12, 7, 23, 59, 59, 999);
        await tester.pump(const Duration(milliseconds: 649));
        expect(controller.secondNotifier.value, 59);
        expect(dateHits, 0);

        // 再推 1ms 精准跨越 00:00:00 午夜
        fakeNow = DateTime(2026, 12, 8, 0, 0, 0, 0);
        await tester.pump(const Duration(milliseconds: 1));
        expect(controller.hourNotifier.value, 0);
        expect(controller.minuteNotifier.value, 0);
        expect(controller.hourMinuteNotifier.value, 0);
        expect(controller.secondNotifier.value, 0);
        expect(controller.lastScheduledDelayMs, 1000);
        expect(hourHits, 1);
        expect(minuteHits, 1);
        expect(hourMinuteHits, 1);
        expect(secondHits, 1);
        expect(dateHits, 1);

        final ClockDateSnapshot midnightSnap =
            controller.dateSnapshotNotifier.value;
        expect(midnightSnap.dateKey, '2026.12.08');
        expect(midnightSnap.weekdayZh, '星期二');
        expect(midnightSnap.weekdayEnShort, 'TUE');
        expect(
          midnightSnap.lunarText,
          LunarCalendar.solarToLunar(DateTime(2026, 12, 8))?.formatChinese(),
        );
        expect(
          midnightSnap.lunarText,
          isNot(
            LunarCalendar.solarToLunar(DateTime(2026, 12, 7))?.formatChinese(),
          ),
        );

        // 下一整秒仅秒数跳变：小时/分钟/原子时分/日期监听绝不误触发
        fakeNow = DateTime(2026, 12, 8, 0, 0, 1, 120);
        await tester.pump(const Duration(milliseconds: 1000));
        expect(controller.secondNotifier.value, 1);
        expect(controller.lastScheduledDelayMs, 880);
        expect(secondHits, 2);
        expect(hourHits, 1);
        expect(minuteHits, 1);
        expect(hourMinuteHits, 1);
        expect(dateHits, 1);

        controller.dispose();
        expect(controller.isDisposed, isTrue);
        expect(controller.isTimerActive, isFalse);
      },
    );

    testWidgets(
      '夜间护眼窗口跨界（22:00 开启、06:31 关闭）精准刷新 dateSnapshotNotifier',
      (tester) async {
        DateTime fakeNow = DateTime(2026, 12, 7, 21, 59, 59, 500);
        final controller = SystemSecondClockController(
          clock: () => fakeNow,
          autoStart: true,
        );
        expect(controller.dateSnapshotNotifier.value.isNightCareWindow, isFalse);
        expect(controller.lastScheduledDelayMs, 500);

        fakeNow = DateTime(2026, 12, 7, 22, 0, 0, 0);
        await tester.pump(const Duration(milliseconds: 500));
        expect(controller.dateSnapshotNotifier.value.isNightCareWindow, isTrue);

        // 模拟跳到次日 06:30:59.200 仍处于护眼窗口内
        fakeNow = DateTime(2026, 12, 8, 6, 30, 59, 200);
        controller.syncNow();
        expect(controller.dateSnapshotNotifier.value.isNightCareWindow, isTrue);
        expect(controller.lastScheduledDelayMs, 800);

        // 推进 800ms 到 06:31:00 退出夜间护眼窗口
        fakeNow = DateTime(2026, 12, 8, 6, 31, 0, 0);
        await tester.pump(const Duration(milliseconds: 800));
        expect(controller.dateSnapshotNotifier.value.isNightCareWindow, isFalse);

        controller.dispose();
      },
    );

    testWidgets(
      'pause() / syncNow() / dispose() 生命周期幂等且绝对零定时器泄漏',
      (tester) async {
        DateTime fakeNow = DateTime(2026, 12, 7, 14, 20, 10, 250);
        final controller = SystemSecondClockController(
          clock: () => fakeNow,
          autoStart: true,
        );
        expect(controller.isTimerActive, isTrue);
        expect(controller.lastScheduledDelayMs, 750);

        controller.pause();
        controller.pause(); // 幂等
        expect(controller.isPaused, isTrue);
        expect(controller.isTimerActive, isFalse);

        fakeNow = DateTime(2026, 12, 7, 14, 25, 42, 400);
        await tester.pump(const Duration(seconds: 5));
        expect(controller.minuteNotifier.value, 20);
        expect(controller.secondNotifier.value, 10);

        controller.syncNow();
        expect(controller.isPaused, isFalse);
        expect(controller.isTimerActive, isTrue);
        expect(controller.minuteNotifier.value, 25);
        expect(controller.secondNotifier.value, 42);
        expect(controller.lastScheduledDelayMs, 600);

        controller.dispose();
        expect(controller.isDisposed, isTrue);
        expect(controller.isTimerActive, isFalse);
        expect(() => controller.start(), returnsNormally);
        expect(() => controller.pause(), returnsNormally);
        expect(() => controller.syncNow(), returnsNormally);
        expect(() => controller.dispose(), returnsNormally);
      },
    );
  });

  // =========================================================================
  // Group 2：AI 避脸纯算法全矩阵 + OLED 防烧屏偏移
  // =========================================================================
  group('Group 2 · AI 避脸纯算法全矩阵与防烧屏漂移（ClockFaceAvoidance）', () {
    const List<ClockFaceStyle> floatingFaces = <ClockFaceStyle>[
      ClockFaceStyle.frostedFlip,
      ClockFaceStyle.cinematicGlass,
      ClockFaceStyle.stackedEditorial,
      ClockFaceStyle.dotMatrix,
    ];

    test('focusY = 0.45（人偏下）与 focusY = -0.45（人偏上）表盘 1～4 精准避让与动态暗角', () {
      final lowerFacePhoto = _makePhoto(
        'lower',
        'stub.png',
        focusX: 0.15,
        focusY: 0.45,
      );
      final upperFacePhoto = _makePhoto(
        'upper',
        'stub.png',
        focusX: -0.15,
        focusY: -0.45,
      );

      for (final style in floatingFaces) {
        final lowerPlan = ClockFaceAvoidance.resolve(
          faceStyle: style,
          avoidFaceEnabled: true,
          photo: lowerFacePhoto,
        );
        expect(lowerPlan.clockAlignment, const Alignment(0.0, -0.46));
        expect(lowerPlan.photoAlignment, Alignment.center);
        expect(lowerPlan.isFaceAvoided, isTrue);
        expect(lowerPlan.topScrimAlpha, greaterThan(lowerPlan.bottomScrimAlpha));

        final upperPlan = ClockFaceAvoidance.resolve(
          faceStyle: style,
          avoidFaceEnabled: true,
          photo: upperFacePhoto,
        );
        expect(upperPlan.clockAlignment, const Alignment(0.0, 0.44));
        expect(upperPlan.photoAlignment, Alignment.center);
        expect(upperPlan.isFaceAvoided, isTrue);
        expect(upperPlan.bottomScrimAlpha, greaterThan(upperPlan.topScrimAlpha));
      }
    });

    test('focusY = 0.0（人居中）双向微推避让 & hasFaceFocus = false / null / NaN 优雅兜底', () {
      final centerFacePhoto = _makePhoto(
        'center',
        'stub.png',
        focusX: 0.5,
        focusY: 0.0,
      );
      final landscapePhoto = _makePhoto('landscape', 'stub.png');
      final nanFacePhoto = _makePhoto(
        'nan',
        'stub.png',
        focusX: double.nan,
        focusY: 0.2,
      );

      for (final style in floatingFaces) {
        final centerPlan = ClockFaceAvoidance.resolve(
          faceStyle: style,
          avoidFaceEnabled: true,
          photo: centerFacePhoto,
        );
        expect(centerPlan.clockAlignment, const Alignment(0.0, -0.48));
        expect(centerPlan.photoAlignment.x, closeTo(0.20, 1e-6));
        expect(centerPlan.photoAlignment.y, closeTo(-0.45, 1e-6));
        expect(centerPlan.isFaceAvoided, isTrue);

        for (final PhotoItem? noFace in <PhotoItem?>[
          landscapePhoto,
          null,
          nanFacePhoto,
        ]) {
          final fallbackPlan = ClockFaceAvoidance.resolve(
            faceStyle: style,
            avoidFaceEnabled: true,
            photo: noFace,
          );
          expect(fallbackPlan.clockAlignment, const Alignment(0.0, -0.14));
          expect(fallbackPlan.photoAlignment, Alignment.center);
          expect(fallbackPlan.isFaceAvoided, isFalse);
        }
      }
    });

    test('avoidFaceEnabled = false 强制居中 & 表盘 5（liquidWhisper）focusY > 0.28 上提人物', () {
      final lowFacePhoto = _makePhoto(
        'low_whisper',
        'stub.png',
        focusX: 0.5,
        focusY: 0.45,
      );
      final mildFacePhoto = _makePhoto(
        'mild_whisper',
        'stub.png',
        focusX: 0.3,
        focusY: 0.10,
      );

      for (final style in floatingFaces) {
        final offPlan = ClockFaceAvoidance.resolve(
          faceStyle: style,
          avoidFaceEnabled: false,
          photo: lowFacePhoto,
        );
        expect(offPlan.clockAlignment, const Alignment(0.0, -0.06));
        expect(offPlan.photoAlignment, Alignment.center);
        expect(offPlan.isFaceAvoided, isFalse);
      }

      final whisperOff = ClockFaceAvoidance.resolve(
        faceStyle: ClockFaceStyle.liquidWhisper,
        avoidFaceEnabled: false,
        photo: lowFacePhoto,
      );
      expect(whisperOff.clockAlignment, const Alignment(0.0, 0.78));
      expect(whisperOff.photoAlignment, Alignment.center);
      expect(whisperOff.isFaceAvoided, isFalse);

      final whisperLift = ClockFaceAvoidance.resolve(
        faceStyle: ClockFaceStyle.liquidWhisper,
        avoidFaceEnabled: true,
        photo: lowFacePhoto,
      );
      expect(whisperLift.clockAlignment, const Alignment(0.0, 0.78));
      expect(whisperLift.photoAlignment.x, closeTo(0.20, 1e-6));
      expect(whisperLift.photoAlignment.y, closeTo(0.35, 1e-6));
      expect(whisperLift.isFaceAvoided, isTrue);

      final whisperNormal = ClockFaceAvoidance.resolve(
        faceStyle: ClockFaceStyle.liquidWhisper,
        avoidFaceEnabled: true,
        photo: mildFacePhoto,
      );
      expect(whisperNormal.clockAlignment, const Alignment(0.0, 0.78));
      expect(whisperNormal.photoAlignment, Alignment.center);
      expect(whisperNormal.isFaceAvoided, isFalse);
    });

    test('OLED 防烧屏微移 24 小时全量采样严格 <= maxBurnInShiftDp (12dp) 且相邻分钟步进 <= 0.6dp', () {
      Offset? prev;
      double maxAbsX = 0.0;
      double maxAbsY = 0.0;
      double maxStep = 0.0;

      for (int m = 0; m <= 1440; m++) {
        final Offset offset = ClockFaceAvoidance.burnInOffsetForMinute(m);
        expect(offset.dx.abs(), lessThanOrEqualTo(ClockFaceAvoidance.maxBurnInShiftDp));
        expect(offset.dy.abs(), lessThanOrEqualTo(ClockFaceAvoidance.maxBurnInShiftDp));
        if (offset.dx.abs() > maxAbsX) maxAbsX = offset.dx.abs();
        if (offset.dy.abs() > maxAbsY) maxAbsY = offset.dy.abs();
        if (prev != null) {
          final double step = (offset - prev).distance;
          if (step > maxStep) maxStep = step;
        }
        prev = offset;
      }

      expect(maxAbsX, greaterThan(8.0));
      expect(maxAbsY, greaterThan(8.0));
      expect(maxStep, lessThanOrEqualTo(0.6));
    });
  });

  // =========================================================================
  // Group 3：入口与 5 款表盘自由切换 Widget 严测 + 持久化 + 边界压力矩阵
  // =========================================================================
  group('Group 3 · 入口守卫、5 款表盘切换、持久化与极端压力矩阵', () {
    testWidgets(
      '平板横屏 1280×800 渲染并打开 rail_clock_album_btn；手机竖屏 390×844 零挂载零回归',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          final seeded = await _createSeededStores(tempDir);
          final rituals = RitualsStore();
          await rituals.load();

          // 1) 单独验证 DeskFloatingNavRail 在平板横屏渲染 rail_clock_album_btn
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          bool railCallbackFired = false;
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: Align(
                  alignment: Alignment.centerLeft,
                  child: DeskFloatingNavRail(
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: GalleryThemeId.eveningCinema,
                    ),
                    activeTab: HomeTab.albums,
                    onSelectTab: (_) {},
                    onPlusPressed: () {},
                    onSearchTap: () {},
                    onAtmosphereTap: () {},
                    onSettingsTap: () {},
                    onClockAlbumTap: () => railCallbackFired = true,
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 200);
          expect(find.byKey(const Key('rail_clock_album_btn')), findsOneWidget);
          await tester.tap(find.byKey(const Key('rail_clock_album_btn')));
          await _pumpFrames(tester, 120);
          expect(railCallbackFired, isTrue);

          // 2) 完整 HomeShellPage 平板横屏 1280×800：挂载入口且连点防重入只推入 1 页
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(1280, 800),
                  disableAnimations: true,
                ),
                child: HomeShellPage(
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  ritualsStore: rituals,
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 360);
          expect(find.byKey(const Key('rail_clock_album_btn')), findsOneWidget);

          await tester.tap(find.byKey(const Key('rail_clock_album_btn')));
          await tester.pump(const Duration(milliseconds: 20));
          if (find.byKey(const Key('rail_clock_album_btn')).evaluate().isNotEmpty) {
            await tester.tap(
              find.byKey(const Key('rail_clock_album_btn')),
              warnIfMissed: false,
            );
          }
          await _pumpFrames(tester, 360);
          expect(find.byType(TabletClockAlbumPage), findsOneWidget);

          // 退出时钟页以清理其所有定时器
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 180);
          await tester.tap(find.byKey(const Key('clock_exit_btn')));
          await _pumpFrames(tester, 360);
          expect(find.byType(TabletClockAlbumPage), findsNothing);

          // 3) 标准手机竖屏 390×844：严禁挂载 rail_clock_album_btn 且零回归
          _setViewport(tester, const Size(390, 844));
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(390, 844),
                  disableAnimations: true,
                ),
                child: HomeShellPage(
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  ritualsStore: rituals,
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 360);
          expect(find.byKey(const Key('rail_clock_album_btn')), findsNothing);
          expect(find.byKey(const Key('dock_tab_albums')), findsOneWidget);
          expect(find.byKey(const Key('dock_plus_btn')), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();
          rituals.dispose();

          expect(errors, isEmpty, reason: '入口与双端回归零异常/零 overflow');
        });
      },
    );

    testWidgets(
      '左右轻滑（含左缘 < 36dp 防误触）与控台点击自由切换全部 5 款表盘，均 0 overflow 且见秒数节点',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          final fakeNow = DateTime(2026, 12, 7, 15, 28, 42, 100);
          final clockCtrl = SystemSecondClockController(clock: () => fakeNow);

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: seeded.libraryStore,
                interactionStore: seeded.interactionStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          expect(find.byType(FrostedFlipClockFace), findsOneWidget);
          expect(find.byKey(const Key('clock_seconds_display')), findsOneWidget);

          // 从左缘 < 36dp（dx = 16）开始向右拖：0px 拦截防误触，表盘保持不变
          await tester.dragFrom(const Offset(16, 400), const Offset(160, 0));
          await _pumpFrames(tester, 220);
          expect(find.byType(FrostedFlipClockFace), findsOneWidget);
          expect(find.byKey(const Key('clock_face_toast')), findsNothing);

          // 从中央连续向左轻滑依次遍历全部 5 款表盘并验证 1.4s 极简提示胶囊与持久化
          final List<({ClockFaceStyle style, Type faceType, String toast})>
          swipeSteps = <({ClockFaceStyle style, Type faceType, String toast})>[
            (
              style: ClockFaceStyle.cinematicGlass,
              faceType: CinematicGlassClockFace,
              toast: '2/5 · 电影通透',
            ),
            (
              style: ClockFaceStyle.stackedEditorial,
              faceType: StackedEditorialClockFace,
              toast: '3/5 · 画报叠字',
            ),
            (
              style: ClockFaceStyle.dotMatrix,
              faceType: DotMatrixClockFace,
              toast: '4/5 · 镂空点阵',
            ),
            (
              style: ClockFaceStyle.liquidWhisper,
              faceType: LiquidWhisperClockFace,
              toast: '5/5 · 玻璃悄悄话',
            ),
            (
              style: ClockFaceStyle.frostedFlip,
              faceType: FrostedFlipClockFace,
              toast: '1/5 · 磨砂翻页',
            ),
          ];

          for (final step in swipeSteps) {
            await tester.dragFrom(
              const Offset(680, 400),
              const Offset(-160, 0),
            );
            await _pumpFrames(tester, 360);
            expect(find.byType(step.faceType), findsOneWidget);
            expect(
              find.byKey(const Key('clock_seconds_display')),
              findsOneWidget,
            );
            expect(find.byKey(const Key('clock_face_toast')), findsOneWidget);
            expect(find.text(step.toast), findsOneWidget);
            expect(
              seeded.libraryStore.clockFaceStyleId,
              step.style.storageValue,
            );
          }

          // 1.4s 后切表盘提示胶囊自动隐退
          await tester.pump(const Duration(milliseconds: 1500));
          await _pumpFrames(tester, 260);
          expect(find.byKey(const Key('clock_face_toast')), findsNothing);

          // 向右轻滑切回上一款（frostedFlip -> liquidWhisper）
          await tester.dragFrom(const Offset(520, 400), const Offset(160, 0));
          await _pumpFrames(tester, 360);
          expect(find.byType(LiquidWhisperClockFace), findsOneWidget);
          expect(find.text('5/5 · 玻璃悄悄话'), findsOneWidget);

          // 轻触空白处唤出控台，依次点击 5 枚中文款式胶囊精准直达目标表盘
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 280);

          final Map<ClockFaceStyle, Type> faceTypeByStyle =
              <ClockFaceStyle, Type>{
                ClockFaceStyle.frostedFlip: FrostedFlipClockFace,
                ClockFaceStyle.cinematicGlass: CinematicGlassClockFace,
                ClockFaceStyle.stackedEditorial: StackedEditorialClockFace,
                ClockFaceStyle.dotMatrix: DotMatrixClockFace,
                ClockFaceStyle.liquidWhisper: LiquidWhisperClockFace,
              };

          for (final style in ClockFaceStyle.values) {
            await tester.tap(
              find.byKey(Key('clock_face_chip_${style.storageValue}')),
            );
            await _pumpFrames(tester, 360);
            expect(find.byType(faceTypeByStyle[style]!), findsOneWidget);
            expect(
              find.byKey(const Key('clock_seconds_display')),
              findsOneWidget,
            );
            expect(seeded.libraryStore.clockFaceStyleId, style.storageValue);
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty, reason: '5 款表盘自由切换全程零 overflow 与零异常');
        });
      },
    );

    testWidgets(
      '控台全部开关（秒数/避脸/轮播/来源/切图/3.5s重置与自动隐退/热区）+ 边缘双击真实切图 + 偏好 JSON 向下兼容',
      (tester) async {
        // 1) 纯数据层验证 LibraryThemePreferences JSON 向下兼容反序列化
        final legacyPrefs = LibraryThemePreferences.fromJson(
          const <String, dynamic>{
            'themeAtmosphere': 'velvet_dark',
            'galleryTheme': 'evening_cinema',
          },
        );
        expect(
          legacyPrefs.clockFaceStyleId,
          LibraryThemePreferences.defaultClockFaceStyleId,
        );
        expect(legacyPrefs.clockShowSeconds, isTrue);
        expect(legacyPrefs.clockAvoidFaceEnabled, isTrue);
        expect(legacyPrefs.clockSlideIntervalSeconds, 30);
        expect(legacyPrefs.clockAlbumFilterId, isNull);

        final defaultJson = const LibraryThemePreferences().toJsonFields();
        expect(defaultJson.containsKey('clockFaceStyleId'), isFalse);
        expect(defaultJson.containsKey('clockShowSeconds'), isFalse);
        expect(defaultJson.containsKey('clockAvoidFaceEnabled'), isFalse);
        expect(defaultJson.containsKey('clockSlideIntervalSeconds'), isFalse);
        expect(defaultJson.containsKey('clockAlbumFilterId'), isFalse);

        final customPrefs = const LibraryThemePreferences().copyWith(
          clockFaceStyleId: 'dot_matrix',
          clockShowSeconds: false,
          clockAvoidFaceEnabled: false,
          clockSlideIntervalSeconds: 60,
          clockAlbumFilterId: ClockPhotoSource.favoritesFilterId,
        );
        final roundTripped = LibraryThemePreferences.fromJson(
          customPrefs.toJsonFields(),
        );
        expect(roundTripped.clockFaceStyleId, 'dot_matrix');
        expect(roundTripped.clockShowSeconds, isFalse);
        expect(roundTripped.clockAvoidFaceEnabled, isFalse);
        expect(roundTripped.clockSlideIntervalSeconds, 60);
        expect(
          roundTripped.clockAlbumFilterId,
          ClockPhotoSource.favoritesFilterId,
        );

        // 2) Widget 交互层严测
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          final fakeNow = DateTime(2026, 12, 7, 15, 10, 5, 0);
          final clockCtrl = SystemSecondClockController(clock: () => fakeNow);

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: seeded.libraryStore,
                interactionStore: seeded.interactionStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          // 初始进入控台完全隐退（零按钮、零活跃控台 BackdropFilter、边缘双击热区激活）
          ClockControlDock dock = tester.widget<ClockControlDock>(
            find.byType(ClockControlDock),
          );
          expect(dock.visible, isFalse);
          expect(find.byKey(const Key('clock_dock_card')), findsNothing);
          expect(
            find.byKey(const Key('clock_left_edge_double_tap')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('clock_right_edge_double_tap')),
            findsOneWidget,
          );
          expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);

          // 首张图 focusY = 0.45 -> 自动避脸时时钟落于上部安全区 -0.46
          AnimatedAlign alignWidget = tester.widget<AnimatedAlign>(
            find.byKey(const Key('clock_face_animated_align')),
          );
          expect(alignWidget.alignment, const Alignment(0.0, -0.46));

          // 轻触画面中央唤出控台 -> 展开态自动卸载边缘双击热区，消除 300ms 延迟
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 280);
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.visible, isTrue);
          expect(
            find.byKey(const Key('clock_left_edge_double_tap')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('clock_right_edge_double_tap')),
            findsNothing,
          );
          expect(find.text('已实时同步系统时间 · 防息屏常亮中'), findsOneWidget);

          // 验证顶栏左右胶囊等高 >= 44dp、切图微钮热区 >= 44dp
          final Size statusPillSize = tester.getSize(
            find.byKey(const Key('clock_status_pill')),
          );
          final Size exitPillSize = tester.getSize(
            find.byKey(const Key('clock_exit_btn')),
          );
          expect(statusPillSize.height, greaterThanOrEqualTo(44.0));
          expect(exitPillSize.height, greaterThanOrEqualTo(44.0));
          expect((statusPillSize.height - exitPillSize.height).abs(), lessThan(2.0));
          expect(
            tester.getSize(find.byKey(const Key('clock_prev_photo_btn'))).width,
            greaterThanOrEqualTo(44.0),
          );
          expect(
            tester.getSize(find.byKey(const Key('clock_next_photo_btn'))).height,
            greaterThanOrEqualTo(44.0),
          );

          // 验证控台操作重置 3.5s 隐退计时：先等 2.5s -> 点「显示秒数」-> 再等 2.5s 控台仍可见
          await tester.pump(const Duration(milliseconds: 2500));
          await tester.tap(find.byKey(const Key('clock_seconds_chip')));
          await _pumpFrames(tester, 220);
          expect(seeded.libraryStore.clockShowSeconds, isFalse);
          expect(find.byKey(const Key('clock_seconds_display')), findsNothing);
          expect(find.text('显示秒数: 关'), findsOneWidget);

          await tester.pump(const Duration(milliseconds: 2500));
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.visible, isTrue, reason: '控台交互应重置 3.5s 自动隐退计时');

          // 恢复显示秒数
          await tester.tap(find.byKey(const Key('clock_seconds_chip')));
          await _pumpFrames(tester, 220);
          expect(seeded.libraryStore.clockShowSeconds, isTrue);
          expect(find.byKey(const Key('clock_seconds_display')), findsOneWidget);

          // 点击「自动避脸」切为居中 -> 持久化；控台展开态临时钳位至安全上区 -0.22 防遮挡
          await tester.tap(find.byKey(const Key('clock_avoid_face_chip')));
          await _pumpFrames(tester, 220);
          expect(seeded.libraryStore.clockAvoidFaceEnabled, isFalse);
          expect(find.text('自动避脸: 居中'), findsOneWidget);
          alignWidget = tester.widget<AnimatedAlign>(
            find.byKey(const Key('clock_face_animated_align')),
          );
          expect(alignWidget.alignment, const Alignment(0.0, -0.22));

          // 点击「轮播间隔」循环切换 30秒 -> 1分钟 -> 5分钟 -> 固定 -> 15秒
          for (final expected in const <(int, String)>[
            (60, '轮播: 1分钟'),
            (300, '轮播: 5分钟'),
            (0, '轮播: 固定'),
            (15, '轮播: 15秒'),
          ]) {
            await tester.tap(find.byKey(const Key('clock_interval_chip')));
            await _pumpFrames(tester, 180);
            expect(seeded.libraryStore.clockSlideIntervalSeconds, expected.$1);
            expect(find.text(expected.$2), findsOneWidget);
          }

          // 打开来源浮层 -> 关闭钮热区 >= 44dp -> 超过 3.5s 控台不隐退
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 220);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
          );
          final Size pickerCloseSize = tester.getSize(
            find.byKey(const Key('clock_source_picker_close_btn')),
          );
          expect(pickerCloseSize.width, greaterThanOrEqualTo(44.0));
          expect(pickerCloseSize.height, greaterThanOrEqualTo(44.0));

          await tester.pump(const Duration(milliseconds: 4000));
          await _pumpFrames(tester, 180);
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.visible, isTrue);

          // 来源浮层打开期间点击底栏其它按钮（如自动避脸）应自动关闭浮层并恢复 3.5s 倒计时
          await tester.tap(find.byKey(const Key('clock_avoid_face_chip')));
          await _pumpFrames(tester, 220);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsNothing,
            reason: '点击底栏其它按钮应自动收起来源浮层，杜绝控台卡死不隐退',
          );

          // 重新打开浮层选择「心动精选」（仅 1 张心动图 -> 切图微钮自动禁用）
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 200);
          await tester.tap(find.byKey(const Key('clock_source_option_favorites')));
          await _pumpFrames(tester, 260);
          expect(
            seeded.libraryStore.clockAlbumFilterId,
            ClockPhotoSource.favoritesFilterId,
          );
          expect(find.text('相册: 心动精选'), findsOneWidget);
          expect(find.text('轮播: 仅1张'), findsOneWidget);
          expect(find.byKey(_backdropKeyFor(seeded.thirdPhoto)), findsOneWidget);
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.canSwitchPhoto, isFalse);

          // 切回指定相册「冬日海港」，随后删空该相册验证优雅回落「全部照片」
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 200);
          await tester.tap(
            find.byKey(
              Key('clock_source_option_${seeded.secondaryAlbum.albumId}'),
            ),
          );
          await _pumpFrames(tester, 260);
          expect(
            seeded.libraryStore.clockAlbumFilterId,
            seeded.secondaryAlbum.albumId,
          );
          expect(find.text('相册: 冬日海港'), findsOneWidget);

          await seeded.libraryStore.deleteAlbum(
            seeded.secondaryAlbum.albumId,
            deleteLocalFiles: false,
          );
          await _pumpFrames(tester, 260);
          expect(seeded.libraryStore.clockAlbumFilterId, isNull);
          expect(find.text('相册: 全部照片'), findsOneWidget);
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.canSwitchPhoto, isTrue);

          // 强断言：控台切图微钮真正切换底层照片（firstPhoto <-> secondPhoto）
          expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);
          await tester.tap(find.byKey(const Key('clock_next_photo_btn')));
          await _pumpFrames(tester, 1000);
          expect(
            find.byKey(_backdropKeyFor(seeded.secondPhoto)),
            findsOneWidget,
            reason: '点击下一张按钮必须真实切换到底层第二张照片',
          );
          expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsNothing);

          await tester.tap(find.byKey(const Key('clock_prev_photo_btn')));
          await _pumpFrames(tester, 1000);
          expect(
            find.byKey(_backdropKeyFor(seeded.firstPhoto)),
            findsOneWidget,
            reason: '点击上一张按钮必须真实切回第一张照片',
          );

          // 等待 3.5s 无操作，控台自动隐退并卸载 BackdropFilter 卡片子树
          await tester.pump(const Duration(milliseconds: 3600));
          await _pumpFrames(tester, 300);
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.visible, isFalse);
          expect(find.byKey(const Key('clock_dock_card')), findsNothing);

          // 强断言：控台隐藏态下双击右/左 10% 边缘真实切换底层照片，且控台保持隐藏绝不误弹
          await tester.tapAt(const Offset(1180, 400));
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tapAt(const Offset(1180, 400));
          await _pumpFrames(tester, 1000);
          expect(
            find.byKey(_backdropKeyFor(seeded.secondPhoto)),
            findsOneWidget,
            reason: '双击右 10% 边缘必须真实切到下一张照片',
          );
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.visible, isFalse, reason: '边缘双击切图绝不可误弹控台');

          await tester.tapAt(const Offset(90, 400));
          await tester.pump(const Duration(milliseconds: 60));
          await tester.tapAt(const Offset(90, 400));
          await _pumpFrames(tester, 1000);
          expect(
            find.byKey(_backdropKeyFor(seeded.firstPhoto)),
            findsOneWidget,
            reason: '双击左 10% 边缘必须真实切回上一张照片',
          );
          dock = tester.widget<ClockControlDock>(find.byType(ClockControlDock));
          expect(dock.visible, isFalse, reason: '边缘双击切图绝不可误弹控台');

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty, reason: '控台交互与持久化全程零异常');
        });
      },
    );

    testWidgets(
      '跨午夜 23:59:59.500 -> 00:00:00 实时刷新相伴天数与公历农历文案',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          DateTime fakeNow = DateTime(2026, 12, 7, 23, 59, 59, 500);
          final clockCtrl = SystemSecondClockController(clock: () => fakeNow);

          final int dayBefore = seeded.libraryStore.togetherDaysOn(
            DateTime(2026, 12, 7),
          )!;
          final int dayAfter = seeded.libraryStore.togetherDaysOn(
            DateTime(2026, 12, 8),
          )!;
          expect(dayAfter, dayBefore + 1);

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: seeded.libraryStore,
                interactionStore: seeded.interactionStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 260);

          expect(find.textContaining('2026.12.07'), findsOneWidget);
          expect(find.textContaining('记录 $dayBefore 天'), findsOneWidget);
          expect(find.textContaining('相伴'), findsNothing);

          fakeNow = DateTime(2026, 12, 8, 0, 0, 0, 0);
          await tester.pump(const Duration(milliseconds: 500));
          await _pumpFrames(tester, 220);

          expect(find.textContaining('2026.12.08'), findsOneWidget);
          expect(find.textContaining('记录 $dayAfter 天'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      '空照片库兜底（滑切 Toast 避让零重叠）+ 单张无悄悄话进表盘 5 绝不含「暂无悄悄话」+ 有悄悄话正常展示',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final emptyLib = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          await emptyLib.load();
          final emptyMem = MemoryInteractionStore(useDetailedStorage: false);
          await emptyMem.load();

          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 16, 40, 12),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: emptyLib,
                interactionStore: emptyMem,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          expect(
            find.byKey(const Key('clock_empty_library_hint')),
            findsOneWidget,
          );
          expect(find.text('导入照片后即可自动轮播'), findsOneWidget);
          // 空库（单/零图）不挂载边缘双击层
          expect(
            find.byKey(const Key('clock_left_edge_double_tap')),
            findsNothing,
          );

          // 空图库左右滑切表盘时，滑切 Toast 出现且顶部空库提示自动避让隐去（绝不重叠）
          await tester.dragFrom(const Offset(680, 400), const Offset(-160, 0));
          await _pumpFrames(tester, 240);
          expect(find.byKey(const Key('clock_face_toast')), findsOneWidget);
          expect(
            find.byKey(const Key('clock_empty_library_hint')),
            findsNothing,
            reason: '滑切 Toast 展示期间空库提示应自动避让，零重叠',
          );

          // 剩余 4 款依次滑切均 0 崩溃 0 overflow
          for (int i = 0; i < 4; i++) {
            await tester.dragFrom(
              const Offset(680, 400),
              const Offset(-160, 0),
            );
            await _pumpFrames(tester, 320);
            expect(
              find.byKey(const Key('clock_seconds_display')),
              findsOneWidget,
            );
          }

          // 单张无悄悄话照片进入表盘 5（liquidWhisper）优雅回落短胶囊
          final pSingle = _writePng(tempDir, 'single_no_whisper.png');
          emptyLib.createAlbum(
            title: '纯静风景',
            category: '旅行',
            initialPhotos: <PhotoItem>[
              _makePhoto(
                'solo_photo',
                pSingle,
                location: '镰仓海岸',
                caption: '午后电车驶过海边',
              ),
            ],
          );
          emptyLib.setClockFaceStyleId(ClockFaceStyle.liquidWhisper.storageValue);
          await _pumpFrames(tester, 360);

          expect(find.byType(LiquidWhisperClockFace), findsOneWidget);
          expect(find.byKey(const Key('clock_seconds_display')), findsOneWidget);
          expect(find.textContaining('暂无悄悄话'), findsNothing);
          expect(find.textContaining('镰仓海岸'), findsOneWidget);

          // 为该照片写入悄悄话后实时呈现正文
          emptyMem.addWhisper(
            photoId: 'solo_photo',
            author: '阿屿',
            text: '一起看海的下午特别温柔。',
          );
          await _pumpFrames(tester, 320);
          expect(find.textContaining('一起看海的下午特别温柔'), findsOneWidget);

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await emptyLib.flush();
          await emptyMem.flush();
          emptyLib.dispose();
          emptyMem.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      '极端窄横屏 840×500 + 1.3x 字体缩放 + reduceMotion + 夜间护眼 23:30 全 5 表盘与控台 0 overflow',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(840, 500));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          final nightClock = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 23, 30, 18),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(840, 500),
                  textScaler: TextScaler.linear(1.3),
                  disableAnimations: true,
                ),
                child: TabletClockAlbumPage(
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  theme: AdaptivePhotoTheme.fromGalleryTheme(
                    themeId: GalleryThemeId.eveningCinema,
                  ),
                  clockController: nightClock,
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          final ColoredBox nightVeil = tester.widget<ColoredBox>(
            find.byKey(const Key('clock_night_care_veil')),
          );
          expect(nightVeil.color.a, closeTo(0.34, 0.02));

          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 220);

          for (final style in ClockFaceStyle.values) {
            final chipFinder = find.byKey(
              Key('clock_face_chip_${style.storageValue}'),
            );
            await tester.ensureVisible(chipFinder);
            await tester.tap(chipFinder);
            await _pumpFrames(tester, 220);
            expect(
              find.byKey(const Key('clock_seconds_display')),
              findsOneWidget,
            );
          }

          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 220);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          nightClock.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(
            errors,
            isEmpty,
            reason: '840×500 @1.3x + reduceMotion + 23:30 夜间护眼必须严格 0 overflow',
          );
        });
      },
    );
  });

  // =========================================================================
  // Group 4：退出清理与生命周期验证
  // =========================================================================
  group('Group 4 · 退出清理与生命周期验证（防息屏 / 海浪声 / 后台停表 / 零 Timer 泄漏）', () {
    testWidgets(
      '拦截 wakelock 与 sound 通道：进入 enable、开海浪 startAmbient、切后台 hidden->paused 单次停表/释防息屏/暂停、退出 disable + stopAmbient 且无遗留 Timer',
      (tester) async {
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final seeded = await _createSeededStores(tempDir);
        final clockCtrl = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 20, 15, 30, 200),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: GestureDetector(
                    key: const Key('host_open_clock_btn'),
                    onTap: () {
                      Navigator.of(context).push<void>(
                        PageRouteBuilder<void>(
                          pageBuilder: (_, _, _) => TabletClockAlbumPage(
                            libraryStore: seeded.libraryStore,
                            interactionStore: seeded.interactionStore,
                            theme: AdaptivePhotoTheme.fromGalleryTheme(
                              themeId: GalleryThemeId.eveningCinema,
                            ),
                            clockController: clockCtrl,
                          ),
                          transitionDuration: const Duration(milliseconds: 120),
                          reverseTransitionDuration: const Duration(
                            milliseconds: 120,
                          ),
                        ),
                      );
                    },
                    child: const Text('打开时钟'),
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 180);

        // 1) 进入全屏时钟页 -> 自动调用 WakelockService.enable，不擅自开启海浪声
        await tester.tap(find.byKey(const Key('host_open_clock_btn')));
        await _pumpFrames(tester, 260);
        expect(find.byType(TabletClockAlbumPage), findsOneWidget);
        expect(
          wakelockCalls.where((c) => c.method == 'enable').length,
          greaterThanOrEqualTo(1),
        );
        expect(soundCalls.where((c) => c.method == 'startAmbient'), isEmpty);
        expect(clockCtrl.isTimerActive, isTrue);

        // 2) 唤出控台，检查退出钮热区 >= 44dp 并开启海浪声 -> 调用 startAmbient
        await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
        await _pumpFrames(tester, 240);
        final Size exitBtnSize = tester.getSize(
          find.byKey(const Key('clock_exit_btn')),
        );
        expect(exitBtnSize.width, greaterThanOrEqualTo(44.0));
        expect(exitBtnSize.height, greaterThanOrEqualTo(44.0));

        await tester.tap(find.byKey(const Key('clock_ambient_chip')));
        await _pumpFrames(tester, 200);
        expect(soundCalls.where((c) => c.method == 'startAmbient').length, 1);

        // 3) 模拟 Flutter 3.x 连续切后台 hidden -> paused -> 单次停表、单次释放防息屏、单次 pauseAmbient
        final int disableBeforeBg = wakelockCalls
            .where((c) => c.method == 'disable')
            .length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump(const Duration(milliseconds: 30));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFrames(tester, 180);

        expect(clockCtrl.isPaused, isTrue);
        expect(clockCtrl.isTimerActive, isFalse);
        expect(
          wakelockCalls.where((c) => c.method == 'disable').length,
          disableBeforeBg + 1,
          reason: '退后台应配对释放防息屏且 hidden->paused 仅释放一次',
        );
        expect(
          soundCalls.where((c) => c.method == 'pauseAmbient').length,
          1,
          reason: 'hidden->paused 绝不重复调用 pauseAmbient',
        );

        // 4) 模拟回到前台 resumed -> 立即 syncNow 恢复定时器、防息屏与海浪声
        final int enableCountBeforeResume = wakelockCalls
            .where((c) => c.method == 'enable')
            .length;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFrames(tester, 180);
        expect(clockCtrl.isPaused, isFalse);
        expect(clockCtrl.isTimerActive, isTrue);
        expect(
          wakelockCalls.where((c) => c.method == 'enable').length,
          greaterThan(enableCountBeforeResume),
        );
        expect(soundCalls.where((c) => c.method == 'resumeAmbient').length, 1);

        // 5) 点击右上角退出钮退出页面 -> 调用 WakelockService.disable 与 SoundService.stopAmbient 且零活跃 Timer
        final int disableBeforeExit = wakelockCalls
            .where((c) => c.method == 'disable')
            .length;
        await tester.tap(find.byKey(const Key('clock_exit_btn')));
        await _pumpFrames(tester, 300);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();

        expect(find.byType(TabletClockAlbumPage), findsNothing);
        expect(find.byKey(const Key('host_open_clock_btn')), findsOneWidget);
        expect(
          wakelockCalls.where((c) => c.method == 'disable').length,
          greaterThan(disableBeforeExit),
        );
        expect(
          soundCalls.where((c) => c.method == 'stopAmbient').length,
          greaterThanOrEqualTo(1),
        );
        expect(clockCtrl.isTimerActive, isFalse);

        clockCtrl.dispose();
        await seeded.libraryStore.flush();
        await seeded.interactionStore.flush();
        seeded.libraryStore.dispose();
        seeded.interactionStore.dispose();
      },
    );
  });

  // =========================================================================
  // Group 5：红队极限边界、120Hz 重建隔离、竞态与全主题端到端兼容（8 类红队用例）
  // =========================================================================
  group('Group 5 · 红队极限边界、120Hz 隔离、竞态守卫与全主题恢复兼容', () {
    testWidgets(
      '红队 1：秒跳变真实计数断言外层页/背景舞台/防烧屏/主表盘 0 rebuild，且表盘 2 关秒后 0 呼吸 tick',
      (tester) async {
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final seeded = await _createSeededStores(tempDir);
        DateTime fakeNow = DateTime(2026, 12, 7, 14, 20, 10, 0);
        final clockCtrl = SystemSecondClockController(clock: () => fakeNow);

        await tester.pumpWidget(
          MaterialApp(
            home: TabletClockAlbumPage(
              libraryStore: seeded.libraryStore,
              interactionStore: seeded.interactionStore,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.eveningCinema,
              ),
              clockController: clockCtrl,
            ),
          ),
        );
        await _pumpFrames(tester, 400);

        // 切换到表盘 4（点阵钟）验证秒跳变时外层/背景/主表盘零 rebuild
        seeded.libraryStore.setClockFaceStyleId(
          ClockFaceStyle.dotMatrix.storageValue,
        );
        await _pumpFrames(tester, 450);

        final List<Type> rebuiltOnSecondTick = <Type>[];
        final RebuildDirtyWidgetCallback? originalHook =
            debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          rebuiltOnSecondTick.add(e.widget.runtimeType);
        };
        try {
          fakeNow = DateTime(2026, 12, 7, 14, 20, 11, 0);
          await tester.pump(const Duration(seconds: 1));
          fakeNow = DateTime(2026, 12, 7, 14, 20, 12, 0);
          await tester.pump(const Duration(seconds: 1));
        } finally {
          debugOnRebuildDirtyWidget = originalHook;
        }

        expect(
          rebuiltOnSecondTick.contains(TabletClockAlbumPage),
          isFalse,
          reason: '秒跳变绝不能触发外层主页面 rebuild',
        );
        expect(
          rebuiltOnSecondTick.contains(ClockBackdropStage),
          isFalse,
          reason: '秒跳变绝不能触发背景舞台 rebuild',
        );
        expect(
          rebuiltOnSecondTick.contains(ClockBurnInShiftWrapper),
          isFalse,
          reason: '秒跳变绝不能触发整分防烧屏容器 rebuild',
        );
        expect(
          rebuiltOnSecondTick.contains(DotMatrixClockFace),
          isFalse,
          reason: '秒跳变绝不能触发点阵表盘整树 rebuild',
        );

        // 切至表盘 2（电影通透）并关闭秒数 -> 推进 3 秒确认无呼吸动画帧预约（0 tick）
        seeded.libraryStore.setClockFaceStyleId(
          ClockFaceStyle.cinematicGlass.storageValue,
        );
        seeded.libraryStore.setClockShowSeconds(false);
        await _pumpFrames(tester, 450);
        expect(find.byType(CinematicGlassClockFace), findsOneWidget);
        expect(find.byKey(const Key('clock_seconds_display')), findsNothing);

        final List<Type> rebuiltWhenSecondsOff = <Type>[];
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          rebuiltWhenSecondsOff.add(e.widget.runtimeType);
        };
        try {
          fakeNow = DateTime(2026, 12, 7, 14, 20, 13, 0);
          await tester.pump(const Duration(seconds: 1));
          expect(
            SchedulerBinding.instance.hasScheduledFrame,
            isFalse,
            reason: '表盘 2 关秒后冒号应保持静态柔光，0 呼吸动画 tick',
          );
          fakeNow = DateTime(2026, 12, 7, 14, 20, 14, 0);
          await tester.pump(const Duration(seconds: 1));
          expect(SchedulerBinding.instance.hasScheduledFrame, isFalse);
        } finally {
          debugOnRebuildDirtyWidget = originalHook;
        }
        expect(rebuiltWhenSecondsOff.contains(CinematicGlassClockFace), isFalse);

        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester, 180);
        clockCtrl.dispose();
        await seeded.libraryStore.flush();
        await seeded.interactionStore.flush();
        seeded.libraryStore.dispose();
        seeded.interactionStore.dispose();
      },
    );

    testWidgets(
      '红队 2：校时 ms=0/985/995/999 边界 + 系统时间回拨 + 整点原子 hourMinuteNotifier 单次触发 + 回调重入 syncNow 无野 Timer',
      (tester) async {
        // 1) ms == 0 / 985 / 995 / 999 边界对齐
        DateTime fakeNow = DateTime(2026, 12, 7, 14, 59, 58, 0);
        final ctrl = SystemSecondClockController(clock: () => fakeNow);
        ctrl.start();
        expect(ctrl.lastScheduledDelayMs, 1000);

        fakeNow = DateTime(2026, 12, 7, 14, 59, 58, 985);
        ctrl.syncNow();
        expect(ctrl.lastScheduledDelayMs, 16);

        fakeNow = DateTime(2026, 12, 7, 14, 59, 58, 995);
        ctrl.syncNow();
        expect(ctrl.lastScheduledDelayMs, 16);

        fakeNow = DateTime(2026, 12, 7, 14, 59, 59, 999);
        ctrl.syncNow();
        expect(ctrl.lastScheduledDelayMs, 16);

        // 2) 整点 14:59:59 -> 15:00:00 原子 hourMinuteNotifier 严格仅通知 1 次，无幽灵 15:59
        final List<int> observedHourMinutes = <int>[];
        ctrl.hourMinuteNotifier.addListener(() {
          observedHourMinutes.add(ctrl.hourMinuteNotifier.value);
        });
        fakeNow = DateTime(2026, 12, 7, 15, 0, 0, 15);
        await tester.pump(const Duration(milliseconds: 16));
        expect(observedHourMinutes, <int>[15 * 60]);
        expect(ctrl.hourNotifier.value, 15);
        expect(ctrl.minuteNotifier.value, 0);
        expect(ctrl.secondNotifier.value, 0);

        // 3) 系统时间手动回拨（跨日回拨 2026-12-08 10:00:30 -> 2026-12-07 09:59:10）
        fakeNow = DateTime(2026, 12, 8, 10, 0, 30, 0);
        ctrl.syncNow();
        expect(ctrl.dateSnapshotNotifier.value.dateKey, '2026.12.08');
        observedHourMinutes.clear();

        fakeNow = DateTime(2026, 12, 7, 9, 59, 10, 200);
        ctrl.syncNow();
        expect(ctrl.dateSnapshotNotifier.value.dateKey, '2026.12.07');
        expect(ctrl.hourNotifier.value, 9);
        expect(ctrl.minuteNotifier.value, 59);
        expect(ctrl.secondNotifier.value, 10);
        expect(observedHourMinutes, <int>[9 * 60 + 59]);
        expect(ctrl.lastScheduledDelayMs, 800);

        // 4) listener 回调内同步重入 syncNow() 零野 Timer
        bool reentered = false;
        ctrl.secondNotifier.addListener(() {
          if (!reentered && ctrl.secondNotifier.value == 11) {
            reentered = true;
            fakeNow = DateTime(2026, 12, 7, 9, 59, 12, 300);
            ctrl.syncNow();
          }
        });
        fakeNow = DateTime(2026, 12, 7, 9, 59, 11, 0);
        await tester.pump(const Duration(milliseconds: 800));
        expect(reentered, isTrue);
        expect(ctrl.secondNotifier.value, 12);
        expect(ctrl.lastScheduledDelayMs, 700);

        ctrl.dispose();
        expect(ctrl.isTimerActive, isFalse);
      },
    );

    testWidgets(
      '红队 3：翻页 260ms 中途连跳/动态开 reduceMotion/退出 + 点阵 880ms 整点波浪中途退出零异常零 Ticker 泄漏',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          DateTime fakeNow = DateTime(2026, 12, 7, 14, 59, 59, 500);
          final clockCtrl = SystemSecondClockController(clock: () => fakeNow);

          // A) 表盘 1 翻页中途连跳 + 动态开启 reduceMotion + 直接退出
          final ValueNotifier<bool> reduceMotion = ValueNotifier<bool>(false);
          await tester.pumpWidget(
            MaterialApp(
              home: ValueListenableBuilder<bool>(
                valueListenable: reduceMotion,
                builder: (_, bool reduced, _) => MediaQuery(
                  data: MediaQueryData(
                    size: const Size(1280, 800),
                    disableAnimations: reduced,
                  ),
                  child: TabletClockAlbumPage(
                    libraryStore: seeded.libraryStore,
                    interactionStore: seeded.interactionStore,
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: GalleryThemeId.eveningCinema,
                    ),
                    clockController: clockCtrl,
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 200);

          // 触发第 1 次翻页，100ms 后（260ms 动画进行中）连跳第 2 次
          fakeNow = DateTime(2026, 12, 7, 15, 0, 0, 0);
          clockCtrl.syncNow();
          await tester.pump(const Duration(milliseconds: 100));

          fakeNow = DateTime(2026, 12, 7, 15, 0, 1, 0);
          clockCtrl.syncNow();
          await tester.pump(const Duration(milliseconds: 60));

          // 动画中途动态开启 reduceMotion -> 立即停止翻页 Ticker
          reduceMotion.value = true;
          await tester.pump(const Duration(milliseconds: 30));

          // 直接切至表盘 4 并关 reduceMotion 触发整点 880ms 波浪动画，200ms 中途直接卸载
          reduceMotion.value = false;
          seeded.libraryStore.setClockFaceStyleId(
            ClockFaceStyle.dotMatrix.storageValue,
          );
          await _pumpFrames(tester, 360);
          expect(find.byType(DotMatrixClockFace), findsOneWidget);

          fakeNow = DateTime(2026, 12, 7, 15, 59, 59, 500);
          clockCtrl.syncNow();
          await tester.pump(const Duration(milliseconds: 100));

          fakeNow = DateTime(2026, 12, 7, 16, 0, 0, 0);
          clockCtrl.syncNow();
          await tester.pump(const Duration(milliseconds: 200));

          // 880ms 波浪动画中途直接销毁页面 -> 0 异常、0 Ticker 泄漏
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);

          reduceMotion.dispose();
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      '红队 4：图库非空但心动精选 0 张时优雅回落全部照片，且来源浮层置灰禁用并提示',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(
            tempDir,
            favoriteThird: false,
          );
          // 模拟历史持久化指向 0 张照片的「心动精选」
          seeded.libraryStore.setClockAlbumFilterId(
            ClockPhotoSource.favoritesFilterId,
          );

          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 15, 0, 0),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: seeded.libraryStore,
                interactionStore: seeded.interactionStore,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 300);

          // 绝不黑屏、绝不误显「导入照片后即可自动轮播」
          expect(
            find.byKey(const Key('clock_empty_library_hint')),
            findsNothing,
          );
          expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);

          // 唤出控台打开来源浮层 -> 心动精选 0 张置灰禁用并展示温柔提示，点击不改变来源
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 260);
          expect(find.text('相册: 全部照片'), findsOneWidget);

          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 220);
          expect(find.text('先给喜欢的照片点亮心动'), findsOneWidget);
          await tester.tap(find.byKey(const Key('clock_source_option_favorites')));
          await _pumpFrames(tester, 180);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
            reason: '0 张心动精选已禁用，点击不选中也不误关闭浮层',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      '红队 5：不存在/损坏图片路径触发 precacheImage 并在中途 dispose 零未捕获异步异常',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final lib = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          await lib.load();
          lib.createAlbum(
            title: '缺图容错册',
            category: '旅行',
            initialPhotos: <PhotoItem>[
              _makePhoto(
                'broken_1',
                '${tempDir.path}${Platform.pathSeparator}nonexistent_clock_1.jpg',
              ),
              _makePhoto(
                'broken_2',
                '${tempDir.path}${Platform.pathSeparator}nonexistent_clock_2.jpg',
              ),
            ],
          );
          final mem = MemoryInteractionStore(useDetailedStorage: false);
          await mem.load();
          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 17, 12, 5),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: lib,
                interactionStore: mem,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 30));

          // 预解码在途直接卸载页面，推进异步回调确认零未捕获异常
          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 220);
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();

          clockCtrl.dispose();
          await lib.flush();
          await mem.flush();
          lib.dispose();
          mem.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      '红队 6：未开海浪回前台不误开 + audioFocusLost 自动关海浪 + 快退重入沉浸态防旧页 dispose 竞态',
      (tester) async {
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final List<String> systemUiModes = <String>[];
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
            systemUiModes.add('${call.arguments}');
          }
          return null;
        });
        addTearDown(
          () => messenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );

        final seeded = await _createSeededStores(tempDir);
        final clockCtrl1 = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 18, 0, 0),
        );
        final clockCtrl2 = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 18, 0, 5),
        );

        // 1) 未开海浪声：退后台 hidden->paused 再回前台 resumed，绝不误调 startAmbient/resumeAmbient
        await tester.pumpWidget(
          MaterialApp(
            home: TabletClockAlbumPage(
              key: const ValueKey<String>('clock_page_1'),
              libraryStore: seeded.libraryStore,
              interactionStore: seeded.interactionStore,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.warmPaper,
              ),
              clockController: clockCtrl1,
            ),
          ),
        );
        await _pumpFrames(tester, 220);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFrames(tester, 120);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _pumpFrames(tester, 120);

        expect(soundCalls, isEmpty, reason: '未开海浪声时前后台切换绝不触发任何音频调用');

        // 2) 开海浪声后收到 audioFocusLostNotifier -> 自动同步关闭海浪声并调 stopAmbient
        await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
        await _pumpFrames(tester, 240);
        await tester.tap(find.byKey(const Key('clock_ambient_chip')));
        await _pumpFrames(tester, 180);
        expect(find.text('海浪声: 开'), findsOneWidget);

        SoundService.instance.audioFocusLostNotifier.value = true;
        await _pumpFrames(tester, 200);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(find.text('海浪声: 关'), findsOneWidget);
        expect(
          soundCalls.where((c) => c.method == 'stopAmbient').length,
          greaterThanOrEqualTo(1),
        );

        // 3) 快退重入 SystemUiMode 竞态：新页已挂载持有新会话令牌，随后旧页 dispose 绝不冲回 edgeToEdge
        systemUiModes.clear();
        await tester.pumpWidget(
          MaterialApp(
            home: Stack(
              children: <Widget>[
                TabletClockAlbumPage(
                  key: const ValueKey<String>('clock_page_1'),
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  theme: AdaptivePhotoTheme.fromGalleryTheme(
                    themeId: GalleryThemeId.warmPaper,
                  ),
                  clockController: clockCtrl1,
                ),
                TabletClockAlbumPage(
                  key: const ValueKey<String>('clock_page_2'),
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  theme: AdaptivePhotoTheme.fromGalleryTheme(
                    themeId: GalleryThemeId.eveningCinema,
                  ),
                  clockController: clockCtrl2,
                ),
              ],
            ),
          ),
        );
        await _pumpFrames(tester, 180);
        expect(
          systemUiModes.last,
          contains('immersiveSticky'),
          reason: '新页进入后沉浸态应生效',
        );

        // 移除旧页（保留新页）-> 旧页 dispose 绝不能把系统栏冲回 edgeToEdge
        await tester.pumpWidget(
          MaterialApp(
            home: Stack(
              children: <Widget>[
                TabletClockAlbumPage(
                  key: const ValueKey<String>('clock_page_2'),
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  theme: AdaptivePhotoTheme.fromGalleryTheme(
                    themeId: GalleryThemeId.eveningCinema,
                  ),
                  clockController: clockCtrl2,
                ),
              ],
            ),
          ),
        );
        await _pumpFrames(tester, 180);
        expect(
          systemUiModes.where((m) => m.contains('edgeToEdge')),
          isEmpty,
          reason: '旧页 dispose 不得覆盖新活跃会话的 immersiveSticky',
        );

        // 最后新页退出 -> 正常恢复 edgeToEdge
        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester, 180);
        expect(
          systemUiModes.last,
          contains('edgeToEdge'),
          reason: '最后活跃时钟页退出时必须恢复 edgeToEdge',
        );

        clockCtrl1.dispose();
        clockCtrl2.dispose();
        await seeded.libraryStore.flush();
        await seeded.interactionStore.flush();
        seeded.libraryStore.dispose();
        seeded.interactionStore.dispose();
      },
    );

    testWidgets(
      '红队 7：极限分屏 480×800 与 720×450 + @1.3x 大字号动态视口旋转，全 5 表盘/控台/来源浮层 0 overflow',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 21, 45, 39),
          );
          final ValueNotifier<Size> viewportNotifier = ValueNotifier<Size>(
            const Size(480, 800),
          );

          _setViewport(tester, const Size(480, 800));
          await tester.pumpWidget(
            MaterialApp(
              home: ValueListenableBuilder<Size>(
                valueListenable: viewportNotifier,
                builder: (_, Size size, _) => MediaQuery(
                  data: MediaQueryData(
                    size: size,
                    textScaler: const TextScaler.linear(1.3),
                    disableAnimations: true,
                  ),
                  child: TabletClockAlbumPage(
                    libraryStore: seeded.libraryStore,
                    interactionStore: seeded.interactionStore,
                    theme: AdaptivePhotoTheme.fromGalleryTheme(
                      themeId: GalleryThemeId.eveningCinema,
                    ),
                    clockController: clockCtrl,
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 260);

          for (final Size size in const <Size>[
            Size(480, 800),
            Size(720, 450),
          ]) {
            _setViewport(tester, size);
            viewportNotifier.value = size;
            await _pumpFrames(tester, 240);

            // 确保控台展开
            final ClockControlDock dock = tester.widget<ClockControlDock>(
              find.byType(ClockControlDock),
            );
            if (!dock.visible) {
              await tester.tap(
                find.byKey(const Key('clock_canvas_gesture_layer')),
              );
              await _pumpFrames(tester, 220);
            }

            for (final style in ClockFaceStyle.values) {
              final chip = find.byKey(
                Key('clock_face_chip_${style.storageValue}'),
              );
              await tester.ensureVisible(chip);
              await tester.tap(chip);
              await _pumpFrames(tester, 220);
              expect(
                find.byKey(const Key('clock_seconds_display')),
                findsOneWidget,
              );
            }

            final sourceChip = find.byKey(const Key('clock_source_chip'));
            await tester.ensureVisible(sourceChip);
            await tester.tap(sourceChip);
            await _pumpFrames(tester, 220);
            expect(
              find.byKey(const Key('clock_source_picker_sheet')),
              findsOneWidget,
            );
            await tester.tap(
              find.byKey(const Key('clock_source_picker_close_btn')),
            );
            await _pumpFrames(tester, 180);
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          viewportNotifier.dispose();
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(
            errors,
            isEmpty,
            reason: '480×800 与 720×450 @1.3x 动态分屏旋转全 5 表盘+控台+浮层必须 0 overflow',
          );
        });
      },
    );

    testWidgets(
      '红队 8：跨全部 6 套 GalleryThemeId 渲染 + AlbumLibraryStore.load() 端到端加载老 JSON 与脏值 JSON 兼容',
      (tester) async {
        // 1) 端到端加载老版本 JSON（不含 5 个 clock* 键）
        storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
          'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
          'categories': <String>['旅行', '日常'],
          'themeAtmosphere': 'velvet_dark',
          'galleryTheme': 'warm_paper',
          'albums': const <Object>[],
        });
        final legacyStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        await legacyStore.load();
        expect(
          legacyStore.clockFaceStyleId,
          LibraryThemePreferences.defaultClockFaceStyleId,
        );
        expect(legacyStore.clockShowSeconds, isTrue);
        expect(legacyStore.clockAvoidFaceEnabled, isTrue);
        expect(legacyStore.clockSlideIntervalSeconds, 30);
        expect(legacyStore.clockAlbumFilterId, isNull);
        legacyStore.dispose();

        // 2) 端到端加载脏值 JSON（非法枚举/类型错误/负数间隔/纯空格筛选）
        storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
          'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
          'categories': <String>['旅行'],
          'clockFaceStyleId': 'unknown_legacy_style_999',
          'clockShowSeconds': 'not_a_bool',
          'clockAvoidFaceEnabled': 123,
          'clockSlideIntervalSeconds': -45,
          'clockAlbumFilterId': '   ',
          'albums': const <Object>[],
        });
        final dirtyStore = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        await dirtyStore.load();
        expect(
          dirtyStore.clockFaceStyleId,
          LibraryThemePreferences.defaultClockFaceStyleId,
        );
        expect(
          ClockFaceStyle.fromStorage(dirtyStore.clockFaceStyleId),
          ClockFaceStyle.frostedFlip,
        );
        expect(dirtyStore.clockShowSeconds, isTrue);
        expect(dirtyStore.clockAvoidFaceEnabled, isTrue);
        expect(dirtyStore.clockSlideIntervalSeconds, 0);
        expect(
          ClockSlideInterval.fromSeconds(dirtyStore.clockSlideIntervalSeconds),
          ClockSlideInterval.paused,
        );
        expect(dirtyStore.clockAlbumFilterId, isNull);
        dirtyStore.dispose();

        // 3) 跨全部 6 套 GalleryThemeId 渲染，均 0 异常且顶层 AnnotatedRegion 锁定浅色状态栏图标
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 10, 20, 30),
          );

          expect(GalleryThemeId.values.length, 6);
          final Set<Color?> observedBackdropBottoms = <Color?>{};
          for (final GalleryThemeId themeId in GalleryThemeId.values) {
            final AdaptivePhotoTheme theme =
                AdaptivePhotoTheme.fromGalleryTheme(themeId: themeId);
            await tester.pumpWidget(
              MaterialApp(
                home: TabletClockAlbumPage(
                  key: ValueKey<GalleryThemeId>(themeId),
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  theme: theme,
                  clockController: clockCtrl,
                ),
              ),
            );
            await _pumpFrames(tester, 200);
            final AnnotatedRegion<SystemUiOverlayStyle> region = tester
                .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
                  find
                      .descendant(
                        of: find.byType(TabletClockAlbumPage),
                        matching: find.byType(
                          AnnotatedRegion<SystemUiOverlayStyle>,
                        ),
                      )
                      .first,
                );
            expect(region.value, SystemUiOverlayStyle.light);
            final Scaffold pageScaffold = tester.widget<Scaffold>(
              find.descendant(
                of: find.byType(TabletClockAlbumPage),
                matching: find.byType(Scaffold),
              ),
            );
            expect(
              pageScaffold.backgroundColor,
              ClockThemePalette.fromTheme(theme).backdropBottom,
            );
            observedBackdropBottoms.add(pageScaffold.backgroundColor);
          }
          expect(
            observedBackdropBottoms.length,
            greaterThanOrEqualTo(5),
            reason: '6 套主题应派生差异化冷暖暗幕色板，绝非硬编码单色',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );
  });

  // =========================================================================
  // Group 6：V11.8 控制坞 P0-P3 全量验收（顶栏居右 / 受控浮层 / 矮横屏防撞 / 44dp / 保活 / 语义 / 主题）
  // =========================================================================
  group('Group 6 · V11.8 控制坞 P0-P3 专项验收', () {
    testWidgets(
      '宽屏退出钮居右对齐 + 10 枚高频胶囊与来源项均 >= 44dp + 状态胶囊防穿透 + 单/零图禁用轮播 + 全员无障碍语义',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          int backgroundCanvasTaps = 0;
          int interactionCount = 0;
          int intervalCycleCount = 0;

          final List<ClockPhotoSourceOption> options = <ClockPhotoSourceOption>[
            const ClockPhotoSourceOption(
              source: ClockPhotoSource.all,
              photoCount: 3,
            ),
            const ClockPhotoSourceOption(
              source: ClockPhotoSource.favorites,
              photoCount: 1,
            ),
            const ClockPhotoSourceOption(
              source: ClockPhotoSource(filterId: 'alb_1', label: '京都庭院'),
              photoCount: 2,
            ),
          ];

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: BackdropGroup(
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      GestureDetector(
                        key: const Key('dock_test_bg_canvas'),
                        behavior: HitTestBehavior.opaque,
                        onTap: () => backgroundCanvasTaps++,
                        child: const SizedBox.expand(),
                      ),
                      ClockControlDock(
                        visible: true,
                        activeStyle: ClockFaceStyle.frostedFlip,
                        currentSource: ClockPhotoSource.all,
                        sourceOptions: options,
                        slideInterval: ClockSlideInterval.sec30,
                        showSeconds: true,
                        avoidFaceEnabled: true,
                        ambientSoundEnabled: false,
                        canSwitchPhoto: true,
                        reduceMotion: true,
                        onExitTap: () {},
                        onSelectStyle: (_) {},
                        onSelectPhotoSource: (_) {},
                        onCycleSlideInterval: () => intervalCycleCount++,
                        onToggleShowSeconds: () {},
                        onToggleAvoidFace: () {},
                        onToggleAmbientSound: () {},
                        onPrevPhotoTap: () {},
                        onNextPhotoTap: () {},
                        onUserInteraction: () => interactionCount++,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 200);

          // 1) V118-U-01: 顶栏退出钮在 1280 宽屏必须贴右安全缘对齐，不再紧贴左上角状态胶囊
          final Rect statusRect = tester.getRect(
            find.byKey(const Key('clock_status_pill')),
          );
          final Rect exitRect = tester.getRect(
            find.byKey(const Key('clock_exit_btn')),
          );
          expect(
            exitRect.right,
            closeTo(1280.0 - 28.0, 2.0),
            reason: '退出桌面时钟按钮必须在宽屏右对齐（距右缘 28dp）',
          );
          expect(
            exitRect.left - statusRect.right,
            greaterThan(500.0),
            reason: '状态胶囊与退出按钮之间应由 spaceBetween 拉开对称间距',
          );

          // 2) V118-U-15: 点击状态胶囊吸收误触不穿透到底层画布，且续期交互回调
          final int interactionsBeforeStatusTap = interactionCount;
          await tester.tap(find.byKey(const Key('clock_status_pill')));
          await _pumpFrames(tester, 120);
          expect(backgroundCanvasTaps, 0, reason: '点击状态胶囊绝不穿透关闭控台');
          expect(interactionCount, greaterThan(interactionsBeforeStatusTap));

          // 3) V118-U-11: 10 枚高频胶囊热区全部 >= 44dp
          for (final ClockFaceStyle style in ClockFaceStyle.values) {
            final Size s = tester.getSize(
              find.byKey(Key('clock_face_chip_${style.storageValue}')),
            );
            expect(
              s.height,
              greaterThanOrEqualTo(44.0),
              reason: '表盘款式胶囊 ${style.displayName} 触控高度须 >= 44dp',
            );
          }
          for (final String chipKey in const <String>[
            'clock_source_chip',
            'clock_interval_chip',
            'clock_seconds_chip',
            'clock_avoid_face_chip',
            'clock_ambient_chip',
          ]) {
            final Size s = tester.getSize(find.byKey(Key(chipKey)));
            expect(
              s.height,
              greaterThanOrEqualTo(44.0),
              reason: '快捷设置胶囊 $chipKey 触控高度须 >= 44dp',
            );
          }

          // 4) V118-U-14: 底部提示带暗玻璃底托且明确提示「双击左右边缘切图」
          expect(
            find.byKey(const Key('clock_bottom_hint_pill')),
            findsOneWidget,
          );
          expect(find.textContaining('双击左右边缘切图'), findsOneWidget);

          // 5) V118-C-07 / U-11 / U-12: 展开来源浮层 -> 列表项 >= 44dp、点击浮层标题不穿透关闭、全按钮 excludeSemantics
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 200);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
          );
          for (final String optKey in const <String>[
            'clock_source_option_all',
            'clock_source_option_favorites',
            'clock_source_option_alb_1',
          ]) {
            expect(
              tester.getSize(find.byKey(Key(optKey))).height,
              greaterThanOrEqualTo(44.0),
              reason: '来源列表项 $optKey 高度须 >= 44dp',
            );
          }

          // 点击来源浮层标题文字区（由 Listener(opaque) 拦住，不穿透至遮罩关闭浮层）
          await tester.tap(find.text('选择照片来源'));
          await _pumpFrames(tester, 120);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
          );

          // 校验控台内所有带自定义 label 的 button Semantics 均开启 excludeSemantics: true
          final Iterable<Semantics> dockSemantics = tester.widgetList<Semantics>(
            find.descendant(
              of: find.byType(ClockControlDock),
              matching: find.byType(Semantics),
            ),
          );
          int checkedButtons = 0;
          for (final Semantics s in dockSemantics) {
            if (s.properties.button == true &&
                (s.properties.label?.isNotEmpty ?? false)) {
              checkedButtons++;
              expect(
                s.excludeSemantics,
                isTrue,
                reason: '按钮语义 "${s.properties.label}" 必须设置 excludeSemantics: true 防 TalkBack 双倍朗读',
              );
            }
          }
          expect(checkedButtons, greaterThanOrEqualTo(15));

          // 6) V118-U-14: 单图态展示「轮播: 仅1张」并禁用；零图态展示「轮播: 无照片」并禁用
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ClockControlDock(
                  visible: true,
                  activeStyle: ClockFaceStyle.frostedFlip,
                  currentSource: ClockPhotoSource.favorites,
                  sourceOptions: options,
                  slideInterval: ClockSlideInterval.sec30,
                  showSeconds: true,
                  avoidFaceEnabled: true,
                  ambientSoundEnabled: false,
                  canSwitchPhoto: false,
                  reduceMotion: true,
                  onExitTap: () {},
                  onSelectStyle: (_) {},
                  onSelectPhotoSource: (_) {},
                  onCycleSlideInterval: () => intervalCycleCount++,
                  onToggleShowSeconds: () {},
                  onToggleAvoidFace: () {},
                  onToggleAmbientSound: () {},
                  onPrevPhotoTap: () {},
                  onNextPhotoTap: () {},
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 180);
          expect(find.text('轮播: 仅1张'), findsOneWidget);
          await tester.tap(find.byKey(const Key('clock_interval_chip')));
          await _pumpFrames(tester, 120);
          expect(intervalCycleCount, 0, reason: '仅 1 张照片时轮播胶囊禁用不响应点击');

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ClockControlDock(
                  visible: true,
                  activeStyle: ClockFaceStyle.frostedFlip,
                  currentSource: ClockPhotoSource.all,
                  sourceOptions: const <ClockPhotoSourceOption>[
                    ClockPhotoSourceOption(
                      source: ClockPhotoSource.all,
                      photoCount: 0,
                    ),
                  ],
                  slideInterval: ClockSlideInterval.sec30,
                  showSeconds: true,
                  avoidFaceEnabled: true,
                  ambientSoundEnabled: false,
                  canSwitchPhoto: false,
                  reduceMotion: true,
                  onExitTap: () {},
                  onSelectStyle: (_) {},
                  onSelectPhotoSource: (_) {},
                  onCycleSlideInterval: () => intervalCycleCount++,
                  onToggleShowSeconds: () {},
                  onToggleAvoidFace: () {},
                  onToggleAmbientSound: () {},
                  onPrevPhotoTap: () {},
                  onNextPhotoTap: () {},
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 180);
          expect(find.text('轮播: 无照片'), findsOneWidget);
          await tester.tap(find.byKey(const Key('clock_interval_chip')));
          await _pumpFrames(tester, 120);
          expect(intervalCycleCount, 0, reason: '无照片时轮播胶囊禁用不响应点击');

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      '受控 sourcePickerOpen 闭环 + 844×390 叠 SafeArea 浮层不撞顶栏 + 320×568 窄屏文案 + 滑动/按压保活 + 冷暖调色板',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final List<ClockPhotoSourceOption> manyOptions =
              <ClockPhotoSourceOption>[
                const ClockPhotoSourceOption(
                  source: ClockPhotoSource.all,
                  photoCount: 12,
                ),
                const ClockPhotoSourceOption(
                  source: ClockPhotoSource.favorites,
                  photoCount: 4,
                ),
                for (int i = 1; i <= 6; i++)
                  ClockPhotoSourceOption(
                    source: ClockPhotoSource(
                      filterId: 'alb_$i',
                      label: '旅途相册 $i',
                    ),
                    photoCount: i + 1,
                  ),
              ];

          // 1) V118-U-02 & V118-U-04: 844×390 矮横屏叠 SafeArea 展开多相册浮层 -> 绝不撞穿顶栏退出钮且自动隐藏底部提示
          _setViewport(tester, const Size(844, 390));
          final ValueNotifier<bool> controlledPicker = ValueNotifier<bool>(
            false,
          );
          final ClockThemePalette seaSaltPalette = ClockThemePalette.fromTheme(
            AdaptivePhotoTheme.fromGalleryTheme(
              themeId: GalleryThemeId.seaSalt,
            ),
          );
          final List<bool> holdEvents = <bool>[];
          int interactions = 0;

          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(844, 390),
                  padding: EdgeInsets.only(top: 24, bottom: 20),
                  disableAnimations: true,
                ),
                child: Scaffold(
                  body: ValueListenableBuilder<bool>(
                    valueListenable: controlledPicker,
                    builder: (_, bool isOpen, _) => ClockControlDock(
                      visible: true,
                      activeStyle: ClockFaceStyle.cinematicGlass,
                      currentSource: ClockPhotoSource.all,
                      sourceOptions: manyOptions,
                      slideInterval: ClockSlideInterval.sec30,
                      showSeconds: true,
                      avoidFaceEnabled: true,
                      ambientSoundEnabled: false,
                      canSwitchPhoto: true,
                      reduceMotion: true,
                      sourcePickerOpen: isOpen,
                      onSourcePickerOpenChanged: (bool next) =>
                          controlledPicker.value = next,
                      onUserInteractionHoldChanged: holdEvents.add,
                      palette: seaSaltPalette,
                      onExitTap: () {},
                      onSelectStyle: (_) {},
                      onSelectPhotoSource: (_) {},
                      onCycleSlideInterval: () {},
                      onToggleShowSeconds: () {},
                      onToggleAvoidFace: () {},
                      onToggleAmbientSound: () {},
                      onPrevPhotoTap: () {},
                      onNextPhotoTap: () {},
                      onUserInteraction: () => interactions++,
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 200);
          expect(
            find.byKey(const Key('clock_bottom_hint_pill')),
            findsOneWidget,
          );

          // 点击来源胶囊 -> 受控回调打开浮层 -> 自动隐藏底部提示且浮层顶边严格在顶栏退出钮下方
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 200);
          expect(controlledPicker.value, isTrue);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('clock_bottom_hint_pill')),
            findsNothing,
            reason: '矮横屏展开来源浮层时应临时隐藏底部提示以释放垂直净空',
          );
          final Rect exitRect = tester.getRect(
            find.byKey(const Key('clock_exit_btn')),
          );
          final Rect sheetRect = tester.getRect(
            find.byKey(const Key('clock_source_picker_sheet')),
          );
          expect(
            sheetRect.top,
            greaterThanOrEqualTo(exitRect.bottom),
            reason: '844×390 叠 SafeArea 展开来源浮层绝不得撞穿顶栏退出按钮',
          );

          // 校验海盐冷调色板已生效于来源浮层选中勾选图标（非硬编码暖金 0xFFF2D4A9）
          final Icon checkIcon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const Key('clock_source_option_all')),
              matching: find.byIcon(Icons.check_rounded),
            ),
          );
          expect(checkIcon.color, seaSaltPalette.accentInk);
          expect(checkIcon.color, isNot(ClockThemePalette.warmDefault.accentInk));

          // 外部受控关闭来源浮层（模拟 PopScope 返回拦截先收浮层）
          controlledPicker.value = false;
          await _pumpFrames(tester, 180);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('clock_bottom_hint_pill')),
            findsOneWidget,
          );

          // 2) V118-U-06: 按住控台卡与横向滑动快捷设置栏期间保活计时器
          holdEvents.clear();
          final int interactionsBeforeScroll = interactions;
          final TestGesture holdGesture = await tester.startGesture(
            tester.getCenter(find.byKey(const Key('clock_dock_card'))),
          );
          await tester.pump(const Duration(milliseconds: 50));
          expect(holdEvents, contains(true));
          await holdGesture.up();
          await tester.pump(const Duration(milliseconds: 50));
          expect(holdEvents.last, isFalse);

          // 横向滚动快捷设置行保活：惯性滑行中途保持 hold=true，完全停稳后释放 hold=false 并续期
          holdEvents.clear();
          await tester.drag(
            find.byKey(const Key('clock_source_chip')),
            const Offset(-120, 0),
          );
          await _pumpFrames(tester, 180);
          expect(holdEvents, contains(true));
          await tester.pumpAndSettle();
          expect(holdEvents.last, isFalse);
          expect(interactions, greaterThan(interactionsBeforeScroll));

          // 3) V118-U-10: 极窄屏 320×568 @1.5x 自动缩短顶栏状态胶囊文案为「已校时 · 常亮中」且 0 overflow
          _setViewport(tester, const Size(320, 568));
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 568),
                  textScaler: TextScaler.linear(1.5),
                  disableAnimations: true,
                ),
                child: Scaffold(
                  body: ClockControlDock(
                    visible: true,
                    activeStyle: ClockFaceStyle.frostedFlip,
                    currentSource: ClockPhotoSource.all,
                    sourceOptions: manyOptions.take(2).toList(),
                    slideInterval: ClockSlideInterval.sec30,
                    showSeconds: true,
                    avoidFaceEnabled: true,
                    ambientSoundEnabled: false,
                    canSwitchPhoto: true,
                    reduceMotion: true,
                    onExitTap: () {},
                    onSelectStyle: (_) {},
                    onSelectPhotoSource: (_) {},
                    onCycleSlideInterval: () {},
                    onToggleShowSeconds: () {},
                    onToggleAvoidFace: () {},
                    onToggleAmbientSound: () {},
                    onPrevPhotoTap: () {},
                    onNextPhotoTap: () {},
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 200);
          expect(find.text('已校时 · 常亮中'), findsOneWidget);

          controlledPicker.dispose();
          expect(errors, isEmpty);
        });
      },
    );
  });

  // =========================================================================
  // Group 7：隐私硬隔离、路由生命周期与三段返回闭环（T1 ~ T5）
  // =========================================================================
  group('Group 7 · 隐私硬隔离、路由生命周期与三段返回闭环（T1 ~ T5）', () {
    testWidgets(
      'T1：双人共管隐私硬隔离（本地隐藏/alias canonical 隐藏/未揭晓惊喜盲盒与草稿/实时刷新）+ 情侣/单人态文案切换',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final paired = await _createPairedCoupleStores();
          final lib = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          final mem = MemoryInteractionStore(useDetailedStorage: false);
          final rit = RitualsStore();
          await lib.load();
          await mem.load();
          await rit.load();

          // 先挂载 CoupleLibraryBridge（此时空库立即标记已初始化，避免 FakeAsync 下触发文件异步 I/O 阻塞）
          final bridge = CoupleLibraryBridge(
            libraryStore: lib,
            coupleSpaceStore: paired.me,
            interactionStore: mem,
            ritualsStore: rit,
          );
          addTearDown(() async {
            bridge.dispose();
            paired.me.dispose();
            paired.partner.dispose();
          });

          lib.addAnniversary(
            title: '相识纪念日',
            date: '2025.07.06',
            isPrimary: true,
            repeatYearly: true,
          );

          final pVis1Path = _writePng(tempDir, 't1_vis_1.png');
          final pVis2Path = _writePng(tempDir, 't1_vis_2.png');
          final pLocalHiddenPath = _writePng(tempDir, 't1_local_hidden.png');
          final pAliasHiddenPath = _writePng(tempDir, 't1_alias_hidden.png');
          final pSealed1Path = _writePng(tempDir, 't1_sealed_1.png');
          final pSealed2Path = _writePng(tempDir, 't1_sealed_2.png');
          final pDraft1Path = _writePng(tempDir, 't1_draft_1.png');

          const String kAliasSha =
              'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

          final photoVis1 = _makePhoto(
            't1_vis_1',
            pVis1Path,
            caption: '清晨的洱海微光',
            location: '大理洱海',
            sha256:
                '1111111111111111111111111111111111111111111111111111111111111111',
            takenAtMs: DateTime(2026, 12, 5, 10, 0).millisecondsSinceEpoch,
            presetWhispers: const <WhisperNote>[
              WhisperNote(
                author: '林晚',
                text: '海风很轻，今天的晨光刚好落在窗边。',
                timeLabel: '2026.12.05',
              ),
            ],
          );
          final photoVis2 = _makePhoto(
            't1_vis_2',
            pVis2Path,
            caption: '秋日银杏步道',
            location: '京都哲学之道',
            sha256:
                '2222222222222222222222222222222222222222222222222222222222222222',
            takenAtMs: DateTime(2026, 12, 4, 10, 0).millisecondsSinceEpoch,
            presetWhispers: const <WhisperNote>[
              WhisperNote(
                author: '陈屿',
                text: '明年秋天再一起走一次这条小路。',
                timeLabel: '2026.12.04',
              ),
            ],
          );
          final photoLocalHidden = _makePhoto(
            't1_local_hidden',
            pLocalHiddenPath,
            sha256:
                '3333333333333333333333333333333333333333333333333333333333333333',
            takenAtMs: DateTime(2026, 12, 6, 10, 0).millisecondsSinceEpoch,
          );
          final photoAliasLocal = _makePhoto(
            't1_alias_local_zzz',
            pAliasHiddenPath,
            sha256: kAliasSha,
            takenAtMs: DateTime(2026, 12, 6, 11, 0).millisecondsSinceEpoch,
          );
          final photoSealed1 = _makePhoto(
            't1_sealed_1',
            pSealed1Path,
            sha256:
                '4444444444444444444444444444444444444444444444444444444444444444',
            takenAtMs: DateTime(2026, 12, 6, 12, 0).millisecondsSinceEpoch,
          );
          final photoSealed2 = _makePhoto(
            't1_sealed_2',
            pSealed2Path,
            sha256:
                '5555555555555555555555555555555555555555555555555555555555555555',
            takenAtMs: DateTime(2026, 12, 6, 13, 0).millisecondsSinceEpoch,
          );
          final photoDraft1 = _makePhoto(
            't1_draft_1',
            pDraft1Path,
            sha256:
                '6666666666666666666666666666666666666666666666666666666666666666',
            takenAtMs: DateTime(2026, 12, 6, 14, 0).millisecondsSinceEpoch,
          );

          final sharedAlbum = lib.createAlbum(
            title: '共管旅行册',
            category: '旅行',
            initialPhotos: <PhotoItem>[
              photoVis1,
              photoVis2,
              photoLocalHidden,
              photoAliasLocal,
            ],
          );
          final sealedSurpriseAlbum = lib.createAlbum(
            title: '未揭晓惊喜盲盒',
            category: '旅行',
            initialPhotos: <PhotoItem>[photoSealed1, photoSealed2],
          );
          final draftSurpriseAlbum = lib.createAlbum(
            title: '秘密筹备草稿册',
            category: '日常',
            initialPhotos: <PhotoItem>[photoDraft1],
          );

          // 先刷清建册出站队列，再配置隔离层/盲盒与隐藏照，避免出站任务以默认 equal 覆写测试配置
          await bridge.flushPendingBridgeTasks();

          // 1) 配置未揭晓惊喜盲盒（mergeEngine.isSealedSurprise == true，layer 保持 shared 验证纯 isSealedSurprise 拦截）
          //    与惊喜草稿（bridge.layerForAlbum == surpriseDraft）
          await paired.me.configureAlbumCollab(
            albumId: sealedSurpriseAlbum.albumId,
            title: sealedSurpriseAlbum.title,
            mode: AlbumCollabMode.surpriseBox,
            layer: SpaceIsolationLayer.shared,
            surpriseTeaserTitle: '冬日神秘礼盒',
          );
          await bridge.setAlbumIsolation(
            albumId: draftSurpriseAlbum.albumId,
            layer: SpaceIsolationLayer.surpriseDraft,
            collabMode: AlbumCollabMode.surpriseBox,
          );

          // 2) 配置本地隐藏照（hiddenByMemberIds）与 alias canonical 隐藏照
          await bridge.hidePhotoForMeOnly(
            albumId: sharedAlbum.albumId,
            photoId: photoLocalHidden.id,
          );
          await paired.me.addPhoto(
            photoId: 't1_alias_canonical_000',
            albumId: sharedAlbum.albumId,
            sha256: kAliasSha,
          );
          await paired.me.addPhoto(
            photoId: photoAliasLocal.id,
            albumId: sharedAlbum.albumId,
            sha256: kAliasSha,
          );
          await paired.me.hidePhotoForMeOnly(
            photoId: 't1_alias_canonical_000',
            hidden: true,
          );
          await bridge.flushPendingBridgeTasks();

          expect(
            paired.me.mergeEngine.albums[sealedSurpriseAlbum.albumId]
                ?.isSealedSurprise,
            isTrue,
          );
          expect(
            bridge.layerForAlbum(draftSurpriseAlbum.albumId),
            SpaceIsolationLayer.surpriseDraft,
          );
          expect(
            paired.me.mergeEngine.resolveCanonicalPhotoId(photoAliasLocal.id),
            't1_alias_canonical_000',
          );

          // 公共契约单/双人态文案校验（V118-R2-10）
          const ClockPhotoDisplayContext pairedCtx = ClockPhotoDisplayContext(
            togetherDays: 520,
            isCouplePaired: true,
          );
          const ClockPhotoDisplayContext soloCtx = ClockPhotoDisplayContext(
            togetherDays: 520,
            isCouplePaired: false,
          );
          expect(pairedCtx.togetherDaysLabel, '相伴 520 天');
          expect(pairedCtx.companionMetaLine, '♥ 相伴 520 天');
          expect(soloCtx.togetherDaysLabel, '记录 520 天');
          expect(soloCtx.companionMetaLine, '记录 520 天');

          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 15, 30, 12),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: lib,
                interactionStore: mem,
                coupleSpaceStore: paired.me,
                coupleLibraryBridge: bridge,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          // 初始仅显示可见照 photoVis1（时间更新的所有隐藏照/盲盒照均已被硬拦截）
          expect(find.byKey(_backdropKeyFor(photoVis1)), findsOneWidget);
          expect(find.byKey(_backdropKeyFor(photoLocalHidden)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoAliasLocal)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoSealed1)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoDraft1)), findsNothing);

          // 唤出控台并打开来源浮层：精确排除隐藏照与未揭晓惊喜相册，且未揭晓相册不出现在列表
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 240);
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 240);

          expect(
            find.descendant(
              of: find.byKey(const Key('clock_source_option_all')),
              matching: find.text('2 张'),
            ),
            findsOneWidget,
            reason: '全部照片计数必须严格排除本地隐藏照、alias 隐藏照与未揭晓惊喜盲盒/草稿',
          );
          expect(
            find.descendant(
              of: find.byKey(Key('clock_source_option_${sharedAlbum.albumId}')),
              matching: find.text('2 张'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              Key('clock_source_option_${sealedSurpriseAlbum.albumId}'),
            ),
            findsNothing,
            reason: '未揭晓惊喜盲盒相册绝不可出现在来源列表',
          );
          expect(
            find.byKey(
              Key('clock_source_option_${draftSurpriseAlbum.albumId}'),
            ),
            findsNothing,
            reason: '惊喜草稿相册绝不可出现在来源列表',
          );

          // 3) 运行期隐藏当前展示照片 photoVis1 -> 实时切走至 photoVis2 并更新来源计数为 1 张
          await bridge.hidePhotoForMeOnly(
            albumId: sharedAlbum.albumId,
            photoId: photoVis1.id,
          );
          await bridge.flushPendingBridgeTasks();
          await _pumpFrames(tester, 960);

          expect(find.byKey(_backdropKeyFor(photoVis1)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoVis2)), findsOneWidget);
          expect(
            find.descendant(
              of: find.byKey(const Key('clock_source_option_all')),
              matching: find.text('1 张'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(Key('clock_source_option_${sharedAlbum.albumId}')),
              matching: find.text('1 张'),
            ),
            findsOneWidget,
          );

          // 4) 运行期揭晓惊喜盲盒相册 -> 实时纳入播放池与来源列表，总数升为 3 张
          final bool revealed = await bridge.revealSurpriseAlbumAndSync(
            sealedSurpriseAlbum.albumId,
          );
          await bridge.flushPendingBridgeTasks();
          expect(revealed, isTrue);
          await _pumpFrames(tester, 360);

          expect(
            find.byKey(
              Key('clock_source_option_${sealedSurpriseAlbum.albumId}'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(
                Key('clock_source_option_${sealedSurpriseAlbum.albumId}'),
              ),
              matching: find.text('2 张'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('clock_source_option_all')),
              matching: find.text('3 张'),
            ),
            findsOneWidget,
          );

          // 收起来源浮层，验证已配对态 5 款表盘均展示爱心 / '相伴 N 天'
          await tester.tap(
            find.byKey(const Key('clock_source_picker_close_btn')),
          );
          await _pumpFrames(tester, 200);

          for (final style in ClockFaceStyle.values) {
            final chip = find.byKey(
              Key('clock_face_chip_${style.storageValue}'),
            );
            await tester.ensureVisible(chip);
            await tester.tap(chip);
            await _pumpFrames(tester, 340);

            expect(
              find.textContaining('相伴', findRichText: true),
              findsWidgets,
              reason: '已配对双人态下表盘 ${style.displayName} 应展示相伴文案',
            );
            if (style == ClockFaceStyle.stackedEditorial) {
              expect(find.text('TOGETHER'), findsOneWidget);
            } else {
              expect(
                find.byIcon(Icons.favorite_rounded),
                findsWidgets,
                reason: '已配对双人态下表盘 ${style.displayName} 应展示爱心图标',
              );
            }
          }

          // 切回表盘 1 并执行解绑 -> 自动回落单人中性文案（'记录 N 天'，无爱心无 '相伴'）
          await tester.tap(
            find.byKey(
              Key('clock_face_chip_${ClockFaceStyle.frostedFlip.storageValue}'),
            ),
          );
          await _pumpFrames(tester, 320);
          await paired.me.gracefulUnbind();
          await _pumpFrames(tester, 320);

          expect(paired.me.isPaired, isFalse);
          expect(
            find.textContaining('记录', findRichText: true),
            findsWidgets,
            reason: '解绑后应立即回落单人中性记录文案',
          );
          expect(find.textContaining('相伴', findRichText: true), findsNothing);
          expect(
            find.descendant(
              of: find.byType(FrostedFlipClockFace),
              matching: find.byIcon(Icons.favorite_rounded),
            ),
            findsNothing,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await lib.flush();
          await mem.flush();
          lib.dispose();
          mem.dispose();
          rit.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      'T2：暗室(.wyv/.wyvm/private_vault/vault_staging/decoy_vault/..)、回收站、待删队列与未落盘 sync:// 纵深隔离及落盘秒显',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          const String syncBlobHash =
              'deadbeef00112233445566778899aabbccddeeff00112233445566778899aabb';
          final String cleanPath = _writePng(tempDir, 't2_clean.png');
          final String trashedPath = _writePng(tempDir, 't2_trashed.png');
          final String pendingDelPath = _writePng(tempDir, 't2_pending_del.png');
          final String syncedOrigPath = _writePng(tempDir, 't2_sync_orig.png');

          addTearDown(() {
            PhotoImageProviders.evictDiskThumbnail(
              sha256: syncBlobHash,
              thumbPath: syncedOrigPath,
            );
          });

          final photoClean = _makePhoto(
            't2_clean',
            cleanPath,
            takenAtMs: DateTime(2026, 12, 1, 12, 0).millisecondsSinceEpoch,
          );
          final photoTrashed = _makePhoto(
            't2_trashed',
            trashedPath,
            takenAtMs: DateTime(2026, 12, 2, 12, 0).millisecondsSinceEpoch,
          );
          final photoPendingDel = _makePhoto(
            't2_pending_del',
            pendingDelPath,
            takenAtMs: DateTime(2026, 12, 3, 12, 0).millisecondsSinceEpoch,
          );
          final photoWyv = _makePhoto(
            't2_wyv',
            '${tempDir.path}${Platform.pathSeparator}secret.wyv',
            takenAtMs: DateTime(2026, 12, 4, 12, 0).millisecondsSinceEpoch,
          );
          final photoWyvm = _makePhoto(
            't2_wyvm',
            '${tempDir.path}${Platform.pathSeparator}secret_live.wyvm',
            takenAtMs: DateTime(2026, 12, 4, 13, 0).millisecondsSinceEpoch,
          );
          final photoPrivVault = _makePhoto(
            't2_priv_vault',
            '/data/user/0/app/files/private_vault/img_01.jpg',
            takenAtMs: DateTime(2026, 12, 4, 14, 0).millisecondsSinceEpoch,
          );
          final photoVaultStaging = _makePhoto(
            't2_vault_staging',
            '/data/user/0/app/files/vault_staging/img_02.jpg',
            takenAtMs: DateTime(2026, 12, 4, 15, 0).millisecondsSinceEpoch,
          );
          final photoDecoyVault = _makePhoto(
            't2_decoy_vault',
            '/data/user/0/app/files/decoy_vault/img_03.jpg',
            takenAtMs: DateTime(2026, 12, 4, 16, 0).millisecondsSinceEpoch,
          );
          final photoTraversal = _makePhoto(
            't2_traversal',
            '/storage/emulated/0/Pictures/../private/leak.jpg',
            takenAtMs: DateTime(2026, 12, 4, 17, 0).millisecondsSinceEpoch,
          );
          final photoSyncPending = _makePhoto(
            't2_sync_blob',
            'sync://blob/$syncBlobHash',
            takenAtMs: DateTime(2026, 12, 5, 12, 0).millisecondsSinceEpoch,
          );

          final seededAlbum = AlbumModel(
            albumId: 't2_mixed_album',
            title: '安全边界测试册',
            date: '2026.12',
            category: '旅行',
            subtitle: '纵深隐私隔离',
            coupleLabel: '我 & 你',
            coverPhotoId: photoClean.id,
            closingLine: '光影留存',
            photos: <PhotoItem>[
              photoClean,
              photoTrashed,
              photoPendingDel,
              photoWyv,
              photoWyvm,
              photoPrivVault,
              photoVaultStaging,
              photoDecoyVault,
              photoTraversal,
              photoSyncPending,
            ],
            createdAtMs: DateTime(2026, 12, 5, 12, 0).millisecondsSinceEpoch,
          );

          // 预写 JSON 使 pendingDelPath 位于持久化 pendingFileDeletions 待删队列中（并被 heldVaultDeletions 挂起保活，模拟暗室迁移中途待删路径）
          storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
            'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
            'categories': <String>['旅行', '日常'],
            'albums': <Map<String, dynamic>>[seededAlbum.toJson()],
            'pendingFileDeletions': <String>[pendingDelPath],
            'heldVaultDeletions': <String, List<String>>{
              'op_vault_hold_t2': <String>[pendingDelPath],
            },
          });

          final lib = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          final mem = MemoryInteractionStore(useDetailedStorage: false);
          await lib.load();
          await mem.load();

          expect(lib.isPhotoPathDeletedOrPending(pendingDelPath), isTrue);

          // 软删 photoTrashed 进入回收站
          final String? trashBatch = await lib.softDeletePhotos(
            albumId: seededAlbum.albumId,
            photoIds: <String>[photoTrashed.id],
          );
          expect(trashBatch, isNotNull);

          final clockCtrl = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 14, 10, 20),
          );

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: lib,
                interactionStore: mem,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: clockCtrl,
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          // 全部 9 张敏感/回收站/待删/未落盘 sync:// 照片必须被 100% 拦截，仅展示 photoClean
          expect(find.byKey(_backdropKeyFor(photoClean)), findsOneWidget);
          expect(find.byKey(_backdropKeyFor(photoTrashed)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoPendingDel)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoWyv)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoWyvm)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoPrivVault)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoVaultStaging)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoDecoyVault)), findsNothing);
          expect(find.byKey(_backdropKeyFor(photoTraversal)), findsNothing);
          expect(
            find.byKey(
              ValueKey<String>('clock_backdrop_sync_host_${photoSyncPending.id}'),
            ),
            findsNothing,
          );

          // 展开控台与来源浮层校验精确张数 = 1
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 280);
          expect(find.text('轮播: 仅1张'), findsOneWidget);
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 280);
          expect(
            find.byKey(const Key('clock_source_picker_sheet')),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('clock_source_option_all')),
              matching: find.text('1 张'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(
                Key('clock_source_option_${seededAlbum.albumId}'),
              ),
              matching: find.text('1 张'),
            ),
            findsOneWidget,
          );

          // 落盘真实 PNG 到 sync://blob 缓存 -> syncBlobRevision 自动将其纳入播放池并零异常展示
          PhotoImageProviders.registerSyncBlobFile(
            syncBlobHash,
            syncedOrigPath,
            isOriginal: true,
          );
          await _pumpFrames(tester, 360);

          expect(
            find.descendant(
              of: find.byKey(const Key('clock_source_option_all')),
              matching: find.text('2 张'),
            ),
            findsOneWidget,
            reason: 'sync:// 原图落盘后 syncBlobRevision 应自动纳入播放池并更新来源计数',
          );
          expect(
            find.descendant(
              of: find.byKey(
                Key('clock_source_option_${seededAlbum.albumId}'),
              ),
              matching: find.text('2 张'),
            ),
            findsOneWidget,
          );

          // 收起来源浮层，切下一张 -> 秒显已落盘的 sync:// 照片且零异常
          await tester.tap(
            find.byKey(const Key('clock_source_picker_close_btn')),
          );
          await _pumpFrames(tester, 180);
          await tester.tap(find.byKey(const Key('clock_next_photo_btn')));
          await _pumpFrames(tester, 960);

          expect(
            find.byKey(
              ValueKey<String>('clock_backdrop_sync_host_${photoSyncPending.id}'),
            ),
            findsOneWidget,
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          clockCtrl.dispose();
          await lib.flush();
          await mem.flush();
          lib.dispose();
          mem.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      'T3：顶层全站防窥遮罩（CouplePhotoApp._PrivacyRecentsBlurOverlay）在 inactive/paused 时完整覆盖时钟页，resumed 后还原',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          _setViewport(tester, const Size(1280, 800));
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
            if (call.method == 'getVaultStatus' || call.method == 'getStatus') {
              return <String, Object?>{
                'initialized': false,
                'unlocked': false,
                'mode': 'none',
                'biometricAvailable': false,
                'biometricEnabled': false,
                'screenSecureEnabled': true,
                'failedAttempts': 0,
                'lockoutRemainingMs': 0,
              };
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(_vaultChannel, null),
          );

          final seeded = await _createSeededStores(tempDir);
          seeded.libraryStore.markIntroSeen();
          seeded.libraryStore.setPrivacyRecentsBlurEnabled(true);
          await seeded.libraryStore.flush();

          final rituals = RitualsStore();
          await rituals.load();
          final vault = VaultStore();
          await vault.refreshStatus();
          final coupleStore = CoupleSpaceStore(enableDiskPersistence: false);

          await tester.pumpWidget(
            CouplePhotoApp(
              libraryStoreOverride: seeded.libraryStore,
              ritualsStoreOverride: rituals,
              vaultStoreOverride: vault,
              coupleSpaceStoreOverride: coupleStore,
              skipIntro: true,
              maintenanceDelay: const Duration(hours: 1),
              nowOverride: DateTime(2026, 6, 10),
              launchIntentStreamOverride:
                  const Stream<Map<String, dynamic>>.empty(),
            ),
          );
          await _pumpFrames(tester, 450);

          expect(find.byType(HomeShellPage), findsOneWidget);
          expect(
            find.byKey(const Key('rail_clock_album_btn')),
            findsOneWidget,
          );

          // 进入全屏桌面时钟页
          await tester.tap(
            find.byKey(const Key('rail_clock_album_btn')),
            warnIfMissed: false,
          );
          await _pumpFrames(tester, 420);
          expect(find.byType(TabletClockAlbumPage), findsOneWidget);
          expect(
            find.byKey(const Key('privacy_recents_blur_overlay')),
            findsNothing,
          );

          // 切入多任务视图（inactive）-> 顶层防窥遮罩立即以 1.0 不透明度完整覆盖时钟页
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          await _pumpFrames(tester, 260);
          final Finder overlayFinder = find.byKey(
            const Key('privacy_recents_blur_overlay'),
          );
          expect(overlayFinder, findsOneWidget);
          expect(tester.widget<AnimatedOpacity>(overlayFinder).opacity, 1.0);
          expect(
            tester.getRect(overlayFinder),
            const Rect.fromLTWH(0, 0, 1280, 800),
          );
          expect(find.text('隐私防窥保护中'), findsOneWidget);

          // 进一步退后台（paused）-> 防窥遮罩持续覆盖时钟页
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await _pumpFrames(tester, 200);
          expect(overlayFinder, findsOneWidget);
          expect(tester.widget<AnimatedOpacity>(overlayFinder).opacity, 1.0);

          // 返回前台（resumed）-> 防窥遮罩丝滑淡出卸载，时钟页完好恢复
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await _pumpFrames(tester, 450);
          expect(overlayFinder, findsNothing);
          expect(find.byType(TabletClockAlbumPage), findsOneWidget);

          // 退出时钟页并清理顶层 App，保证无挂起 Timer
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 240);
          await tester.tap(find.byKey(const Key('clock_exit_btn')));
          await _pumpFrames(tester, 360);
          expect(find.byType(TabletClockAlbumPage), findsNothing);

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);

          coupleStore.dispose();
          vault.dispose();
          rituals.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      'T4：路由压栈（全屏新路由 + 透明弹窗）停放校时/轮播/防息屏/海浪声并释放 edgeToEdge；期间 resumed 不越权恢复，pop 后全部恢复',
      (tester) async {
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final List<String> systemUiModes = _installSystemUiModeInterceptor();

        final seeded = await _createSeededStores(tempDir);
        seeded.libraryStore.setClockSlideIntervalSeconds(15);
        final clockCtrl = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 16, 10, 0),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: GestureDetector(
                    key: const Key('t4_open_clock_btn'),
                    onTap: () {
                      Navigator.of(context).push<void>(
                        PageRouteBuilder<void>(
                          pageBuilder: (_, _, _) => TabletClockAlbumPage(
                            libraryStore: seeded.libraryStore,
                            interactionStore: seeded.interactionStore,
                            theme: AdaptivePhotoTheme.fromGalleryTheme(
                              themeId: GalleryThemeId.eveningCinema,
                            ),
                            clockController: clockCtrl,
                          ),
                          transitionDuration: const Duration(milliseconds: 100),
                          reverseTransitionDuration: const Duration(
                            milliseconds: 100,
                          ),
                        ),
                      );
                    },
                    child: const Text('打开时钟'),
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 150);

        // 进入时钟页并开启海浪声
        await tester.tap(find.byKey(const Key('t4_open_clock_btn')));
        await _pumpFrames(tester, 260);
        expect(find.byType(TabletClockAlbumPage), findsOneWidget);
        expect(systemUiModes.last, contains('immersiveSticky'));
        expect(clockCtrl.isPaused, isFalse);
        expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);

        await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
        await _pumpFrames(tester, 220);
        await tester.tap(find.byKey(const Key('clock_ambient_chip')));
        await _pumpFrames(tester, 180);
        expect(soundCalls.where((c) => c.method == 'startAmbient').length, 1);
        // 收起控台回归纯享态
        await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
        await _pumpFrames(tester, 220);

        // === 子场景 A：压入全屏新路由 ===
        final int disableBeforePush = wakelockCalls
            .where((c) => c.method == 'disable')
            .length;
        final int pauseAmbientBeforePush = soundCalls
            .where((c) => c.method == 'pauseAmbient')
            .length;

        final BuildContext clockCtx = tester.element(
          find.byType(TabletClockAlbumPage),
        );
        Navigator.of(clockCtx).push<void>(
          PageRouteBuilder<void>(
            pageBuilder: (_, _, _) => const Scaffold(
              key: Key('t4_top_pushed_page'),
              body: Center(child: Text('上层业务页')),
            ),
            transitionDuration: const Duration(milliseconds: 100),
            reverseTransitionDuration: const Duration(milliseconds: 100),
          ),
        );
        await _pumpFrames(tester, 240);

        expect(find.byKey(const Key('t4_top_pushed_page')), findsOneWidget);
        expect(clockCtrl.isPaused, isTrue);
        expect(clockCtrl.isTimerActive, isFalse);
        expect(
          wakelockCalls.where((c) => c.method == 'disable').length,
          greaterThan(disableBeforePush),
        );
        expect(
          soundCalls.where((c) => c.method == 'pauseAmbient').length,
          pauseAmbientBeforePush + 1,
        );
        expect(
          systemUiModes.last,
          contains('edgeToEdge'),
          reason: 'V118-R2-04：路由压栈遮挡时必须临时释放 immersiveSticky 避免吞没上层系统栏',
        );

        // 推进 20s（超过 15s 轮播间隔），断言轮播暂停不切图
        await tester.pump(const Duration(seconds: 20));
        await _pumpFrames(tester, 120);

        // 栈底被遮挡期间收到 resumed：绝不越权恢复沉浸态/Wakelock/海浪声/校时
        final int enableBeforeStaleResume = wakelockCalls
            .where((c) => c.method == 'enable')
            .length;
        final int resumeAmbientBeforeStale = soundCalls
            .where((c) => c.method == 'resumeAmbient')
            .length;
        final int modesBeforeStaleResume = systemUiModes.length;

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFrames(tester, 90);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pumpFrames(tester, 120);

        expect(clockCtrl.isPaused, isTrue);
        expect(
          wakelockCalls.where((c) => c.method == 'enable').length,
          enableBeforeStaleResume,
          reason: '栈底时钟页在被压栈遮挡时绝不可越权重新开启防息屏',
        );
        expect(
          soundCalls.where((c) => c.method == 'resumeAmbient').length,
          resumeAmbientBeforeStale,
          reason: '栈底时钟页在被压栈遮挡时绝不可越权恢复海浪声',
        );
        expect(
          systemUiModes
              .skip(modesBeforeStaleResume)
              .where((m) => m.contains('immersiveSticky')),
          isEmpty,
          reason: '栈底时钟页在被压栈遮挡时绝不可越权恢复 immersiveSticky',
        );

        // pop 返回时钟页 -> 自动恢复 immersiveSticky、校时、Wakelock 与海浪声，且仍在 firstPhoto
        final int enableBeforePop = wakelockCalls
            .where((c) => c.method == 'enable')
            .length;
        final int resumeAmbientBeforePop = soundCalls
            .where((c) => c.method == 'resumeAmbient')
            .length;
        Navigator.of(clockCtx).pop();
        await _pumpFrames(tester, 260);

        expect(find.byKey(const Key('t4_top_pushed_page')), findsNothing);
        expect(systemUiModes.last, contains('immersiveSticky'));
        expect(clockCtrl.isPaused, isFalse);
        expect(clockCtrl.isTimerActive, isTrue);
        expect(
          wakelockCalls.where((c) => c.method == 'enable').length,
          greaterThan(enableBeforePop),
        );
        expect(
          soundCalls.where((c) => c.method == 'resumeAmbient').length,
          resumeAmbientBeforePop + 1,
        );
        expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);

        // === 子场景 B：透明弹窗（Dialog / opaque: false ModalRoute）覆盖 ===
        final int disableBeforeDialog = wakelockCalls
            .where((c) => c.method == 'disable')
            .length;
        final int pauseAmbientBeforeDialog = soundCalls
            .where((c) => c.method == 'pauseAmbient')
            .length;

        showDialog<void>(
          context: clockCtx,
          builder: (_) => const Dialog(
            key: Key('t4_transparent_dialog'),
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text('到期胶囊弹窗'),
            ),
          ),
        );
        await _pumpFrames(tester, 260);

        expect(find.byKey(const Key('t4_transparent_dialog')), findsOneWidget);
        expect(clockCtrl.isPaused, isTrue);
        expect(
          wakelockCalls.where((c) => c.method == 'disable').length,
          greaterThan(disableBeforeDialog),
        );
        expect(
          soundCalls.where((c) => c.method == 'pauseAmbient').length,
          pauseAmbientBeforeDialog + 1,
        );
        expect(systemUiModes.last, contains('edgeToEdge'));

        // 弹窗覆盖期间推进 20s + 派发 resumed 均不越权恢复
        await tester.pump(const Duration(seconds: 20));
        final int enableDuringDialog = wakelockCalls
            .where((c) => c.method == 'enable')
            .length;
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pumpFrames(tester, 120);
        expect(clockCtrl.isPaused, isTrue);
        expect(
          wakelockCalls.where((c) => c.method == 'enable').length,
          enableDuringDialog,
        );

        // 关闭透明弹窗 -> 恢复沉浸态、校时、海浪声，且轮播重新生效
        final int resumeAmbientBeforeDialogPop = soundCalls
            .where((c) => c.method == 'resumeAmbient')
            .length;
        Navigator.of(clockCtx).pop();
        await _pumpFrames(tester, 260);

        expect(find.byKey(const Key('t4_transparent_dialog')), findsNothing);
        expect(systemUiModes.last, contains('immersiveSticky'));
        expect(clockCtrl.isPaused, isFalse);
        expect(
          soundCalls.where((c) => c.method == 'resumeAmbient').length,
          resumeAmbientBeforeDialogPop + 1,
        );
        expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);

        // 恢复后推进 15.2s 轮播正常切至第 2 张
        await tester.pump(const Duration(milliseconds: 15200));
        await _pumpFrames(tester, 960);
        expect(find.byKey(_backdropKeyFor(seeded.secondPhoto)), findsOneWidget);

        // 清理退出
        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester, 180);
        clockCtrl.dispose();
        await seeded.libraryStore.flush();
        await seeded.interactionStore.flush();
        seeded.libraryStore.dispose();
        seeded.interactionStore.dispose();
      },
    );

    testWidgets(
      'T5：PopScope 真实三段返回闭环（第 1 次关来源浮层 -> 第 2 次收控台 -> 第 3 次退出并恢复 edgeToEdge 与关闭 Wakelock）',
      (tester) async {
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final List<String> systemUiModes = _installSystemUiModeInterceptor();

        final seeded = await _createSeededStores(tempDir);
        final clockCtrl = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 17, 20, 30),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: GestureDetector(
                    key: const Key('t5_open_clock_btn'),
                    onTap: () {
                      Navigator.of(context).push<void>(
                        PageRouteBuilder<void>(
                          pageBuilder: (_, _, _) => TabletClockAlbumPage(
                            libraryStore: seeded.libraryStore,
                            interactionStore: seeded.interactionStore,
                            theme: AdaptivePhotoTheme.fromGalleryTheme(
                              themeId: GalleryThemeId.eveningCinema,
                            ),
                            clockController: clockCtrl,
                          ),
                          transitionDuration: const Duration(milliseconds: 100),
                          reverseTransitionDuration: const Duration(
                            milliseconds: 100,
                          ),
                        ),
                      );
                    },
                    child: const Text('打开时钟'),
                  ),
                ),
              ),
            ),
          ),
        );
        await _pumpFrames(tester, 150);

        await tester.tap(find.byKey(const Key('t5_open_clock_btn')));
        await _pumpFrames(tester, 260);
        expect(find.byType(TabletClockAlbumPage), findsOneWidget);
        expect(systemUiModes.last, contains('immersiveSticky'));

        // 唤出控台并打开来源浮层
        await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
        await _pumpFrames(tester, 240);
        await tester.tap(find.byKey(const Key('clock_source_chip')));
        await _pumpFrames(tester, 240);

        expect(
          find.byKey(const Key('clock_source_picker_sheet')),
          findsOneWidget,
        );
        expect(
          tester.widget<ClockControlDock>(find.byType(ClockControlDock)).visible,
          isTrue,
        );

        final NavigatorState navigator = Navigator.of(
          tester.element(find.byType(TabletClockAlbumPage)),
        );

        // 第 1 次 maybePop：PopScope 拦截退页，仅收起来源浮层，控台保持展开、页面未退
        final bool pop1 = await navigator.maybePop();
        await _pumpFrames(tester, 220);
        expect(pop1, isTrue);
        expect(
          find.byKey(const Key('clock_source_picker_sheet')),
          findsNothing,
        );
        expect(
          tester.widget<ClockControlDock>(find.byType(ClockControlDock)).visible,
          isTrue,
        );
        expect(find.byType(TabletClockAlbumPage), findsOneWidget);

        // 第 2 次 maybePop：PopScope 拦截退页，仅收起控台，页面未退
        final bool pop2 = await navigator.maybePop();
        await _pumpFrames(tester, 260);
        expect(pop2, isTrue);
        expect(
          tester.widget<ClockControlDock>(find.byType(ClockControlDock)).visible,
          isFalse,
        );
        expect(find.byType(TabletClockAlbumPage), findsOneWidget);

        // 第 3 次 maybePop：真正退出时钟页并触发 _restoreSystemUi(edgeToEdge) + WakelockService.disable
        final int disableBeforeExit = wakelockCalls
            .where((c) => c.method == 'disable')
            .length;
        final bool pop3 = await navigator.maybePop();
        await _pumpFrames(tester, 260);

        expect(pop3, isTrue);
        expect(find.byType(TabletClockAlbumPage), findsNothing);
        expect(find.byKey(const Key('t5_open_clock_btn')), findsOneWidget);
        expect(systemUiModes.last, contains('edgeToEdge'));
        expect(
          wakelockCalls.where((c) => c.method == 'disable').length,
          greaterThan(disableBeforeExit),
        );
        expect(clockCtrl.isTimerActive, isFalse);

        clockCtrl.dispose();
        await seeded.libraryStore.flush();
        await seeded.interactionStore.flush();
        seeded.libraryStore.dispose();
        seeded.interactionStore.dispose();
      },
    );
  });

  // =========================================================================
  // Group 8：多形态入口、省电/轮播定时器、精准避脸与第 2 轮专项回归（T6 ~ T10）
  // =========================================================================
  group('Group 8 · 多形态入口、省电/轮播定时器、精准避脸与第 2 轮专项回归（T6 ~ T10）', () {
    testWidgets(
      'T6：多形态视口入口守卫与设置页进出闭环（手机横屏 844×390 无入口；平板竖屏 768×1024 与折叠屏方屏 840×840 经设置页进出时钟页零报错）',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
            if (call.method == 'getVaultStatus' || call.method == 'getStatus') {
              return <String, Object?>{
                'initialized': false,
                'unlocked': false,
                'mode': 'none',
                'biometricAvailable': false,
                'biometricEnabled': false,
                'screenSecureEnabled': true,
                'failedAttempts': 0,
                'lockoutRemainingMs': 0,
              };
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(_vaultChannel, null),
          );

          final seeded = await _createSeededStores(tempDir);
          final rituals = RitualsStore();
          await rituals.load();

          // 1) 手机横屏 844×390（shortestSide = 390 < 600）：无 rail_clock_album_btn 且设置页无 settings_clock_album_tile
          _setViewport(tester, const Size(844, 390));
          await tester.pumpWidget(
            MaterialApp(
              key: const ValueKey<String>('t6_phone_landscape'),
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(844, 390),
                  disableAnimations: true,
                ),
                child: HomeShellPage(
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  ritualsStore: rituals,
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          expect(find.byKey(const Key('rail_clock_album_btn')), findsNothing);
          expect(find.byKey(const Key('home_settings_btn')), findsOneWidget);

          await tester.tap(
            find.byKey(const Key('home_settings_btn')),
            warnIfMissed: false,
          );
          await _pumpFrames(tester, 360);
          expect(
            find.byKey(const Key('gallery_settings_modal_sheet')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('settings_clock_album_tile')),
            findsNothing,
            reason: '手机横屏绝不可在设置页暴露平板专属时钟入口',
          );

          // 向下滚动设置页确认整页均无 settings_clock_album_tile
          final Finder sheetScrollable = find.descendant(
            of: find.byKey(const Key('gallery_settings_modal_sheet')),
            matching: find.byType(Scrollable),
          );
          if (sheetScrollable.evaluate().isNotEmpty) {
            await tester.drag(sheetScrollable.first, const Offset(0, -360));
            await _pumpFrames(tester, 180);
            expect(
              find.byKey(const Key('settings_clock_album_tile')),
              findsNothing,
            );
          }

          // 关闭设置页
          final NavigatorState phoneNav = Navigator.of(
            tester.element(
              find.byKey(const Key('gallery_settings_modal_sheet')),
            ),
          );
          await phoneNav.maybePop();
          await _pumpFrames(tester, 260);
          expect(
            find.byKey(const Key('gallery_settings_modal_sheet')),
            findsNothing,
          );

          // 2) 平板竖屏 768×1024 与 折叠屏方屏 840×840：无左侧 Rail 入口，经设置页 tile 进出时钟页闭环
          for (final ({String label, Size size}) spec
              in const <({String label, Size size})>[
                (label: '平板竖屏 768×1024', size: Size(768, 1024)),
                (label: '折叠屏方屏 840×840', size: Size(840, 840)),
              ]) {
            _setViewport(tester, spec.size);
            await tester.pumpWidget(
              MaterialApp(
                key: ValueKey<String>('t6_${spec.label}'),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: spec.size,
                    disableAnimations: true,
                  ),
                  child: HomeShellPage(
                    libraryStore: seeded.libraryStore,
                    interactionStore: seeded.interactionStore,
                    ritualsStore: rituals,
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 360);

            expect(
              find.byKey(const Key('rail_clock_album_btn')),
              findsNothing,
              reason: '${spec.label} 不展示左侧 Rail，不应挂载 rail_clock_album_btn',
            );
            expect(find.byKey(const Key('home_settings_btn')), findsOneWidget);

            await tester.tap(
              find.byKey(const Key('home_settings_btn')),
              warnIfMissed: false,
            );
            await _pumpFrames(tester, 360);
            expect(
              find.byKey(const Key('gallery_settings_modal_sheet')),
              findsOneWidget,
            );

            final Finder tileFinder = find.byKey(
              const Key('settings_clock_album_tile'),
            );
            final Finder modalScroll = find.descendant(
              of: find.byKey(const Key('gallery_settings_modal_sheet')),
              matching: find.byType(Scrollable),
            );
            if (modalScroll.evaluate().isNotEmpty) {
              await tester.scrollUntilVisible(
                tileFinder,
                220,
                scrollable: modalScroll.first,
              );
              await _pumpFrames(tester, 180);
            }
            expect(
              tileFinder,
              findsOneWidget,
              reason: '${spec.label} 设置页必须展示全屏桌面电子时钟入口',
            );

            await tester.tap(tileFinder);
            await _pumpFrames(tester, 450);

            expect(
              find.byKey(const Key('gallery_settings_modal_sheet')),
              findsNothing,
              reason: '${spec.label} 点击入口后应先关闭设置页再进入时钟页',
            );
            expect(find.byType(TabletClockAlbumPage), findsOneWidget);

            // 退出时钟页直接回到首页且无残留设置页
            await tester.tap(
              find.byKey(const Key('clock_canvas_gesture_layer')),
            );
            await _pumpFrames(tester, 220);
            await tester.tap(find.byKey(const Key('clock_exit_btn')));
            await _pumpFrames(tester, 360);

            expect(find.byType(TabletClockAlbumPage), findsNothing);
            expect(
              find.byKey(const Key('gallery_settings_modal_sheet')),
              findsNothing,
            );
            expect(find.byType(HomeShellPage), findsOneWidget);
          }

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();
          rituals.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      'T7：自动轮播定时器真实推进（14.9s 不切 -> +0.2s 切第 2 张）+ 固定模式 60s 不切 + 退后台 30s 零切图 + 回前台恢复',
      (tester) async {
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final seeded = await _createSeededStores(tempDir);
        seeded.libraryStore.setClockSlideIntervalSeconds(15);
        final clockCtrl = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 13, 10, 0),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: TabletClockAlbumPage(
              libraryStore: seeded.libraryStore,
              interactionStore: seeded.interactionStore,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.eveningCinema,
              ),
              clockController: clockCtrl,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);
        expect(find.byKey(_backdropKeyFor(seeded.secondPhoto)), findsNothing);

        // 推进 14.9s（此时已累计 360ms + 14.5s = 14.86s < 15.0s）-> 仍在第 1 张
        await tester.pump(const Duration(milliseconds: 14500));
        expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsOneWidget);
        expect(find.byKey(_backdropKeyFor(seeded.secondPhoto)), findsNothing);

        // 再推进 250ms 跨过 15.0s 边界 -> 自动触发切至第 2 张
        await tester.pump(const Duration(milliseconds: 250));
        await _pumpFrames(tester, 960);
        expect(find.byKey(_backdropKeyFor(seeded.secondPhoto)), findsOneWidget);
        expect(find.byKey(_backdropKeyFor(seeded.firstPhoto)), findsNothing);

        // 切换为固定模式（paused = 0）-> 推进 60s 绝不切图
        seeded.libraryStore.setClockSlideIntervalSeconds(0);
        await _pumpFrames(tester, 180);
        await tester.pump(const Duration(seconds: 60));
        await _pumpFrames(tester, 180);
        expect(find.byKey(_backdropKeyFor(seeded.secondPhoto)), findsOneWidget);
        expect(find.byKey(_backdropKeyFor(seeded.thirdPhoto)), findsNothing);

        // 切回 15s 后派发 AppLifecycleState.paused -> 推进 30s 零切图
        seeded.libraryStore.setClockSlideIntervalSeconds(15);
        await _pumpFrames(tester, 180);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await _pumpFrames(tester, 120);
        await tester.pump(const Duration(seconds: 30));
        await _pumpFrames(tester, 120);
        expect(find.byKey(_backdropKeyFor(seeded.secondPhoto)), findsOneWidget);
        expect(find.byKey(_backdropKeyFor(seeded.thirdPhoto)), findsNothing);

        // 回到前台 resumed -> 重新启动 15s 轮播，推进 15.2s 切至第 3 张
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await _pumpFrames(tester, 120);
        await tester.pump(const Duration(milliseconds: 15200));
        await _pumpFrames(tester, 960);
        expect(find.byKey(_backdropKeyFor(seeded.thirdPhoto)), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester, 180);
        clockCtrl.dispose();
        await seeded.libraryStore.flush();
        await seeded.interactionStore.flush();
        seeded.libraryStore.dispose();
        seeded.interactionStore.dispose();
      },
    );

    testWidgets(
      'T8：60× 分钟级省电调度（setPerSecond）+ 非法正整数档位脏 JSON 规范化与落盘回写 + softDeleteAlbum/VaultTransfer/reloadFromDisk 悬空 ID 自愈',
      (tester) async {
        // 1) SystemSecondClockController 60× 分钟级省电调度
        DateTime fakeNow = DateTime(2026, 12, 7, 14, 20, 15, 250);
        final ctrl = SystemSecondClockController(
          clock: () => fakeNow,
          autoStart: true,
          perSecond: true,
        );
        expect(ctrl.perSecond, isTrue);
        expect(ctrl.lastScheduledDelayMs, 750);

        ctrl.setPerSecond(false);
        expect(ctrl.perSecond, isFalse);
        expect(
          ctrl.lastScheduledDelayMs,
          44750,
          reason: '14:20:15.250 切分钟级调度应精准计算 (60-15)*1000-250 = 44750ms',
        );

        // 推进 44749ms 尚未跨整分边界
        fakeNow = DateTime(2026, 12, 7, 14, 20, 59, 999);
        await tester.pump(const Duration(milliseconds: 44749));
        expect(ctrl.minuteNotifier.value, 20);
        expect(ctrl.hourMinuteNotifier.value, 14 * 60 + 20);

        // 再推 1ms 精准落 14:21:00 并排程下一整分 60000ms
        fakeNow = DateTime(2026, 12, 7, 14, 21, 0, 0);
        await tester.pump(const Duration(milliseconds: 1));
        expect(ctrl.minuteNotifier.value, 21);
        expect(ctrl.hourMinuteNotifier.value, 14 * 60 + 21);
        expect(ctrl.lastScheduledDelayMs, 60000);

        // 切回逐秒模式 -> 立即 syncNow() 对齐当前秒与下一整秒边界
        fakeNow = DateTime(2026, 12, 7, 14, 21, 23, 400);
        ctrl.setPerSecond(true);
        expect(ctrl.perSecond, isTrue);
        expect(ctrl.secondNotifier.value, 23);
        expect(ctrl.lastScheduledDelayMs, 600);

        // 暂停态切换 setPerSecond(false) 绝不误唤醒定时器
        ctrl.pause();
        ctrl.setPerSecond(false);
        expect(ctrl.isPaused, isTrue);
        expect(ctrl.isTimerActive, isFalse);
        ctrl.dispose();

        // 2) 脏 JSON 非法正整数档位 42 与 999999 规范化回 30，并校验落盘回写后磁盘 JSON 无脏值
        for (final int dirtyInterval in const <int>[42, 999999]) {
          storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
            'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
            'categories': <String>['旅行'],
            'clockFaceStyleId': 'corrupted_face_$dirtyInterval',
            'clockSlideIntervalSeconds': dirtyInterval,
            'clockAlbumFilterId': '   ',
            'albums': const <Object>[],
          });

          final dirtyStore = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          await dirtyStore.load();
          expect(
            dirtyStore.clockSlideIntervalSeconds,
            30,
            reason: '非法正整数轮播档位 $dirtyInterval 必须规范化回默认 30s',
          );
          expect(
            dirtyStore.clockFaceStyleId,
            LibraryThemePreferences.defaultClockFaceStyleId,
          );
          expect(dirtyStore.clockAlbumFilterId, isNull);

          // 触发真实持久化回写并校验磁盘 JSON 已不含任何脏键/脏值（默认值按设计省略写入）
          dirtyStore.setClockShowSeconds(false);
          await dirtyStore.flushChanges();
          final String persistedRaw = storageFiles['library_state.json']!;
          final Map<String, dynamic> persisted =
              jsonDecode(persistedRaw) as Map<String, dynamic>;
          expect(persisted.containsKey('clockSlideIntervalSeconds'), isFalse);
          expect(persisted.containsKey('clockFaceStyleId'), isFalse);
          expect(persisted.containsKey('clockAlbumFilterId'), isFalse);
          expect(persisted['clockSlideIntervalSeconds'], isNot(dirtyInterval));
          expect(persistedRaw.contains('corrupted_face_'), isFalse);
          dirtyStore.dispose();

          // 再次从落盘后的 JSON 重新加载，确认回读稳定为规范值 30s
          final reloadedStore = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          await reloadedStore.load();
          expect(reloadedStore.clockSlideIntervalSeconds, 30);
          expect(
            reloadedStore.clockFaceStyleId,
            LibraryThemePreferences.defaultClockFaceStyleId,
          );
          expect(reloadedStore.clockAlbumFilterId, isNull);
          reloadedStore.dispose();
        }

        // 3) softDeleteAlbum / removeAlbumForVaultTransfer 清理 clockAlbumFilterId & reloadFromDisk 悬空 ID 自愈
        storageFiles.clear();
        final store = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        await store.load();
        final String pA = _writePng(tempDir, 't8_a.png');
        final String pB = _writePng(tempDir, 't8_b.png');
        final String pAlive = _writePng(tempDir, 't8_alive.png');
        final albumA = store.createAlbum(
          title: '待软删相册',
          category: '旅行',
          initialPhotos: <PhotoItem>[_makePhoto('t8_pa', pA)],
        );
        final albumB = store.createAlbum(
          title: '待迁暗室相册',
          category: '日常',
          initialPhotos: <PhotoItem>[_makePhoto('t8_pb', pB)],
        );
        final albumAlive = store.createAlbum(
          title: '长期保留相册',
          category: '旅行',
          initialPhotos: <PhotoItem>[_makePhoto('t8_palive', pAlive)],
        );

        // 3a) softDeleteAlbum 清理对应 clockAlbumFilterId
        store.setClockAlbumFilterId(albumA.albumId);
        expect(store.clockAlbumFilterId, albumA.albumId);
        final String? softBatch = await store.softDeleteAlbum(albumA.albumId);
        expect(softBatch, isNotNull);
        expect(
          store.clockAlbumFilterId,
          isNull,
          reason: 'softDeleteAlbum 后指向被删相册的 clockAlbumFilterId 必须清零',
        );

        // 3b) removeAlbumForVaultTransfer 清理对应 clockAlbumFilterId
        store.setClockAlbumFilterId(albumB.albumId);
        expect(store.clockAlbumFilterId, albumB.albumId);
        final AlbumModel? removedForVault = await store
            .removeAlbumForVaultTransfer(albumB.albumId);
        expect(removedForVault?.albumId, albumB.albumId);
        expect(
          store.clockAlbumFilterId,
          isNull,
          reason: 'removeAlbumForVaultTransfer 后指向迁入暗室相册的筛选 ID 必须清零',
        );

        // 3c) reloadFromDisk() 悬空相册 ID 自动清零，而心动精选 '__favorites__' 正确保留
        storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
          'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
          'categories': <String>['旅行'],
          'clockAlbumFilterId': 'dangling_ghost_album_999',
          'albums': <Map<String, dynamic>>[albumAlive.toJson()],
        });
        await store.reloadFromDisk();
        expect(
          store.clockAlbumFilterId,
          isNull,
          reason: 'reloadFromDisk 加载到不存在的悬空相册 ID 必须自动自愈清零',
        );

        storageFiles['library_state.json'] = jsonEncode(<String, dynamic>{
          'schemaVersion': AlbumLibraryStore.currentSchemaVersion,
          'categories': <String>['旅行'],
          'clockAlbumFilterId': ClockPhotoSource.favoritesFilterId,
          'albums': <Map<String, dynamic>>[albumAlive.toJson()],
        });
        await store.reloadFromDisk();
        expect(
          store.clockAlbumFilterId,
          ClockPhotoSource.favoritesFilterId,
          reason: '合法保留值 __favorites__ 在 reloadFromDisk 后不得被误清',
        );

        store.dispose();
      },
    );

    testWidgets(
      'T9：BoxFit.cover 避脸几何正反解全矩阵（3:4 & 9:16 竖图 / 16:9 横图横竖屏 / 0.08 阈值 / 迟滞防翻飞）+ 表盘 5 切回表盘 1 不污染迟滞状态',
      (tester) async {
        // 1) 3:4 (0.75) 与 9:16 (0.5625) 竖图放 16:10 (1.6) 横屏：全 fy 矩阵反解绝不切头、表盘 5 绝不盖脸
        const double tabletLandRd = 1.6;
        for (final double portraitRs in const <double>[0.75, 9.0 / 16.0]) {
          final double rhoY = portraitRs / tabletLandRd;
          for (final double fy in const <double>[-0.55, 0.0, 0.55]) {
            final PhotoItem p = _makePhoto(
              't9_p_${portraitRs}_$fy',
              'dummy.jpg',
              aspectHint: '$portraitRs',
              focusX: 0.0,
              focusY: fy,
            );

            for (final ClockFaceStyle style in const <ClockFaceStyle>[
              ClockFaceStyle.frostedFlip,
              ClockFaceStyle.cinematicGlass,
              ClockFaceStyle.stackedEditorial,
              ClockFaceStyle.dotMatrix,
            ]) {
              final ClockAvoidancePlan plan = ClockFaceAvoidance.resolve(
                faceStyle: style,
                avoidFaceEnabled: true,
                photo: p,
                viewportAspectRatio: tabletLandRd,
                imageAspectRatio: portraitRs,
              );
              final double screenY = _projectCoverAxis(
                coord: fy,
                alignment: plan.photoAlignment.y,
                visibleRatio: rhoY,
              );
              expect(
                screenY,
                inInclusiveRange(-0.78, 0.78),
                reason:
                    'Rs=$portraitRs fy=$fy 表盘 ${style.displayName} 正投影 screenY=$screenY 不得越出 [-0.78, 0.78] 切头',
              );
              expect(plan.isFaceAvoided, isTrue);
              // 人像与表盘分处安全垂距，不正面盖脸
              expect(
                (screenY - plan.clockAlignment.y).abs(),
                greaterThanOrEqualTo(0.45),
                reason:
                    'Rs=$portraitRs fy=$fy 表盘 ${style.displayName} 时钟 y=${plan.clockAlignment.y} 应与人像 y=$screenY 保持安全分离',
              );
            }

            // 表盘 5（底部胶囊 y=0.78）：反解将人像送到上方安全区，永不切头且永不盖脸
            final ClockAvoidancePlan whisperPlan = ClockFaceAvoidance.resolve(
              faceStyle: ClockFaceStyle.liquidWhisper,
              avoidFaceEnabled: true,
              photo: p,
              viewportAspectRatio: tabletLandRd,
              imageAspectRatio: portraitRs,
            );
            final double whisperScreenY = _projectCoverAxis(
              coord: fy,
              alignment: whisperPlan.photoAlignment.y,
              visibleRatio: rhoY,
            );
            expect(whisperPlan.clockAlignment.y, closeTo(0.78, 1e-6));
            expect(
              whisperScreenY,
              inInclusiveRange(-0.78, 0.10),
              reason:
                  '表盘 5 在 Rs=$portraitRs fy=$fy 下人像投影 screenY=$whisperScreenY 必须位于上方安全区远离 0.78 胶囊',
            );
          }
        }

        // 2) 16:9 横图放 16:10 横屏（Rd=1.6, Rs=1.778）：居中人脸走 -0.68 且水平不裁人；放竖屏（Rd=0.625）侧偏人像不切脸
        const double wideRs = 16.0 / 9.0;
        final PhotoItem wideCenteredRightFace = _makePhoto(
          't9_wide_center',
          'dummy.jpg',
          aspectHint: '$wideRs',
          focusX: 0.75,
          focusY: 0.0,
        );
        final ClockAvoidancePlan wideOnLand = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: wideCenteredRightFace,
          viewportAspectRatio: 1.6,
          imageAspectRatio: wideRs,
        );
        expect(wideOnLand.clockAlignment.y, closeTo(-0.68, 1e-6));
        expect(wideOnLand.photoAlignment.y, closeTo(0.0, 1e-6));
        // 16:9 放 16:10 水平可见比 rhoX=0.9（总裁剪余量仅 0.1），对右偏 fx=0.75 应拉满右对齐 ax=+1.0，
        // 将屏幕投影从无避让的 0.75/0.9=0.8333 拉回物理最优 0.65/0.9=0.7222，绝不水平裁脸
        expect(wideOnLand.photoAlignment.x, closeTo(1.0, 1e-6));
        final double wideOnLandScreenX = _projectCoverAxis(
          coord: 0.75,
          alignment: wideOnLand.photoAlignment.x,
          visibleRatio: 1.6 / wideRs,
        );
        expect(wideOnLandScreenX, closeTo(0.65 / 0.9, 1e-4));
        expect(wideOnLandScreenX, lessThan(0.75 / 0.9));
        // 适度偏侧 fx=0.55 在 16:10 横屏上水平余量充足，精准落入 [-0.65, 0.65]
        final ClockAvoidancePlan wideModerateFace = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: _makePhoto(
            't9_wide_mod',
            'dummy.jpg',
            aspectHint: '$wideRs',
            focusX: 0.55,
            focusY: 0.0,
          ),
          viewportAspectRatio: 1.6,
          imageAspectRatio: wideRs,
        );
        expect(
          _projectCoverAxis(
            coord: 0.55,
            alignment: wideModerateFace.photoAlignment.x,
            visibleRatio: 1.6 / wideRs,
          ),
          inInclusiveRange(-0.65, 0.65),
        );

        // 16:9 横图放竖屏 Rd=0.625 左右侧偏人像均不水平裁脸
        const double portraitRd = 0.625;
        for (final double fx in const <double>[-0.75, 0.75]) {
          final PhotoItem sideFace = _makePhoto(
            't9_side_$fx',
            'dummy.jpg',
            aspectHint: '$wideRs',
            focusX: fx,
            focusY: 0.2,
          );
          final ClockAvoidancePlan sidePlan = ClockFaceAvoidance.resolve(
            faceStyle: ClockFaceStyle.cinematicGlass,
            avoidFaceEnabled: true,
            photo: sideFace,
            viewportAspectRatio: portraitRd,
            imageAspectRatio: wideRs,
          );
          final double screenX = _projectCoverAxis(
            coord: fx,
            alignment: sidePlan.photoAlignment.x,
            visibleRatio: portraitRd / wideRs,
          );
          expect(
            screenX,
            inInclusiveRange(-0.65, 0.65),
            reason: '16:9 横图放竖屏侧偏人脸 fx=$fx 投影 screenX=$screenX 不得越出 [-0.65, 0.65]',
          );
        }

        // 近等比画面（Rd - Rs = 0.05 < 0.08 阈值）不误入场景 A 伪裁剪
        final PhotoItem nearRatioPhoto = _makePhoto(
          't9_near_ratio',
          'dummy.jpg',
          aspectHint: '1.55',
          focusX: 0.0,
          focusY: -0.02,
        );
        final ClockAvoidancePlan nearPlan = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: nearRatioPhoto,
          viewportAspectRatio: 1.6,
          imageAspectRatio: 1.55,
        );
        expect(nearPlan.photoAlignment.y, closeTo(0.0, 1e-6));
        expect(nearPlan.clockAlignment.y, closeTo(-0.68, 1e-6));

        // 3) 居中边界迟滞不产生 1.14 屏高翻飞（含 fy = -0.15 ± 0.04 与场景 A 裁剪受限区 fy = ±0.001）
        final ClockAvoidancePlan stayBottom = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: _makePhoto('t9_h1', 'dummy.jpg', focusX: 0.0, focusY: -0.11),
          viewportAspectRatio: 1.6,
          imageAspectRatio: wideRs,
          previousClockAlignment: const Alignment(0.0, 0.56),
        );
        expect(stayBottom.clockAlignment.y, closeTo(0.68, 1e-6));

        final ClockAvoidancePlan stayTop = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: _makePhoto('t9_h2', 'dummy.jpg', focusX: 0.0, focusY: -0.19),
          viewportAspectRatio: 1.6,
          imageAspectRatio: wideRs,
          previousClockAlignment: const Alignment(0.0, -0.46),
        );
        expect(stayTop.clockAlignment.y, lessThan(0.0));

        // 场景 A 裁剪余量受限（Rs = 1.48 < 1.6 - 0.08）下 fy = +0.001 与 -0.001 均稳落 -0.68，杜绝 1.14 屏高跳变
        final ClockAvoidancePlan tightPos = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: _makePhoto('t9_t1', 'dummy.jpg', focusX: 0.0, focusY: 0.001),
          viewportAspectRatio: 1.6,
          imageAspectRatio: 1.48,
        );
        final ClockAvoidancePlan tightNeg = ClockFaceAvoidance.resolve(
          faceStyle: ClockFaceStyle.frostedFlip,
          avoidFaceEnabled: true,
          photo: _makePhoto('t9_t2', 'dummy.jpg', focusX: 0.0, focusY: -0.001),
          viewportAspectRatio: 1.6,
          imageAspectRatio: 1.48,
        );
        expect(tightPos.clockAlignment.y, closeTo(-0.68, 1e-6));
        expect(tightNeg.clockAlignment.y, closeTo(-0.68, 1e-6));

        // 4) 端到端验证：从表盘 5（固定 y=0.78）切回表盘 1 不受 0.78 迟滞污染
        _setViewport(tester, const Size(1280, 800));
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lib = AlbumLibraryStore(
          extractPalette: _stubPalette,
          useDetailedStorage: false,
        );
        final mem = MemoryInteractionStore(useDetailedStorage: false);
        await lib.load();
        await mem.load();
        final String pPath = _writePng(tempDir, 't9_hysteresis_clean.png');
        lib.createAlbum(
          title: '避脸回归册',
          category: '旅行',
          initialPhotos: <PhotoItem>[
            _makePhoto(
              't9_fy_minus_011',
              pPath,
              aspectHint: '1.778',
              focusX: 0.0,
              focusY: -0.11,
            ),
          ],
        );
        lib.setClockFaceStyleId(ClockFaceStyle.liquidWhisper.storageValue);

        final clockCtrl = SystemSecondClockController(
          clock: () => DateTime(2026, 12, 7, 15, 0, 0),
        );
        await tester.pumpWidget(
          MaterialApp(
            home: TabletClockAlbumPage(
              libraryStore: lib,
              interactionStore: mem,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.eveningCinema,
              ),
              clockController: clockCtrl,
            ),
          ),
        );
        await _pumpFrames(tester, 360);

        // 表盘 5 初始落于底部 0.78
        final AnimatedAlign whisperAlign = tester.widget<AnimatedAlign>(
          find.byKey(const Key('clock_face_animated_align')),
        );
        expect((whisperAlign.alignment as Alignment).y, closeTo(0.78, 1e-6));

        // 切回表盘 1：若受 0.78 污染会错落底部 0.68；清空迟滞状态后应正确落顶部 -0.68
        lib.setClockFaceStyleId(ClockFaceStyle.frostedFlip.storageValue);
        await _pumpFrames(tester, 360);

        final AnimatedAlign flipAlign = tester.widget<AnimatedAlign>(
          find.byKey(const Key('clock_face_animated_align')),
        );
        expect(
          (flipAlign.alignment as Alignment).y,
          closeTo(-0.68, 0.02),
          reason: '从表盘 5 切回表盘 1 绝不可受表盘 5 固定 0.78 迟滞污染而错落底部',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await _pumpFrames(tester, 180);
        clockCtrl.dispose();
        await lib.flush();
        await mem.flush();
        lib.dispose();
        mem.dispose();
      },
    );

    testWidgets(
      'T10：第 2 轮新修 5 项专项回归（右缘/手势区拦截、BackdropKey 持久化隔离、表盘 1 语义去重、控台退后台恢复隐退与回调去重、表盘 3/5 极窄屏与空库胶囊真防烧屏微移）',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          // =================================================================
          // 专项 1 + 专项 2 + 专项 4a：右缘/systemGestureInsets 拦截、BackdropKey 稳定隔离、按压退后台恢复 3.5s 隐退
          // =================================================================
          _setViewport(tester, const Size(1280, 800));
          final seeded = await _createSeededStores(tempDir);
          DateTime fakeNow = DateTime(2026, 12, 7, 14, 28, 35);
          final clockCtrl = SystemSecondClockController(clock: () => fakeNow);

          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(1280, 800),
                  systemGestureInsets: EdgeInsets.symmetric(horizontal: 48),
                ),
                child: TabletClockAlbumPage(
                  libraryStore: seeded.libraryStore,
                  interactionStore: seeded.interactionStore,
                  theme: AdaptivePhotoTheme.fromGalleryTheme(
                    themeId: GalleryThemeId.eveningCinema,
                  ),
                  clockController: clockCtrl,
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 360);

          expect(find.byType(FrostedFlipClockFace), findsOneWidget);

          // 专项 1：右缘 dx=1264 左滑、systemGestureInsets(48) 内左缘 dx=42 右滑与右缘 dx=1238 左滑均拦截
          await tester.dragFrom(const Offset(1264, 400), const Offset(-160, 0));
          await _pumpFrames(tester, 200);
          expect(find.byType(FrostedFlipClockFace), findsOneWidget);
          expect(find.byKey(const Key('clock_face_toast')), findsNothing);

          await tester.dragFrom(const Offset(42, 400), const Offset(160, 0));
          await _pumpFrames(tester, 200);
          expect(find.byType(FrostedFlipClockFace), findsOneWidget);
          expect(find.byKey(const Key('clock_face_toast')), findsNothing);

          await tester.dragFrom(const Offset(1238, 400), const Offset(-160, 0));
          await _pumpFrames(tester, 200);
          expect(find.byType(FrostedFlipClockFace), findsOneWidget);
          expect(find.byKey(const Key('clock_face_toast')), findsNothing);

          // 专项 2：记录表盘 BackdropGroup.backdropKey，在多次 setState 后校验引用 identical 不变且层间隔离
          final Finder faceBackdropGroupFinder = find.ancestor(
            of: find.byKey(const Key('clock_face_animated_align')),
            matching: find.byType(BackdropGroup),
          );
          expect(faceBackdropGroupFinder, findsOneWidget);
          final BackdropKey faceKeyInitial = tester
              .widget<BackdropGroup>(faceBackdropGroupFinder)
              .backdropKey;

          // 中央 dx=640 左滑 -> 正常切至表盘 2（验证手势层可用非假阳性）
          await tester.dragFrom(const Offset(640, 400), const Offset(-160, 0));
          await _pumpFrames(tester, 360);
          expect(find.byType(CinematicGlassClockFace), findsOneWidget);

          // 唤出控台、切表盘 1、切图、展开来源浮层触发多次 setState
          await tester.tap(find.byKey(const Key('clock_canvas_gesture_layer')));
          await _pumpFrames(tester, 280);
          await tester.tap(
            find.byKey(
              Key('clock_face_chip_${ClockFaceStyle.frostedFlip.storageValue}'),
            ),
          );
          await _pumpFrames(tester, 320);
          await tester.tap(find.byKey(const Key('clock_next_photo_btn')));
          await _pumpFrames(tester, 240);
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 240);

          final BackdropKey faceKeyAfterStates = tester
              .widget<BackdropGroup>(faceBackdropGroupFinder)
              .backdropKey;
          expect(
            identical(faceKeyAfterStates, faceKeyInitial),
            isTrue,
            reason: 'V118-R2-01：多次 setState 后表盘 BackdropGroup.backdropKey 必须保持 identical 引用不变',
          );

          // 控台顶栏 BackdropGroup 使用独立持久化 Key，不与表盘共用
          final Finder dockTopGroupFinder = find.descendant(
            of: find.byType(ClockControlDock),
            matching: find.byType(BackdropGroup),
          );
          expect(dockTopGroupFinder, findsOneWidget);
          final BackdropKey dockTopKey1 = tester
              .widget<BackdropGroup>(dockTopGroupFinder)
              .backdropKey;
          expect(identical(dockTopKey1, faceKeyInitial), isFalse);

          // 底栏主卡（clock_dock_card）与来源浮层（clock_source_picker_sheet）为独立 RenderBackdropFilter，
          // 既不在表盘 BackdropGroup 内，其 backdropKey 也严格为 null，绝不与表盘或顶栏共享采样导致串影
          expect(
            find.ancestor(
              of: find.byKey(const Key('clock_dock_card')),
              matching: find.byType(BackdropGroup),
            ),
            findsNothing,
          );
          expect(
            find.ancestor(
              of: find.byKey(const Key('clock_source_picker_sheet')),
              matching: find.byType(BackdropGroup),
            ),
            findsNothing,
          );
          final RenderBackdropFilter dockCardRender = tester
              .renderObject<RenderBackdropFilter>(
                find.descendant(
                  of: find.byKey(const Key('clock_dock_card')),
                  matching: find.byType(BackdropFilter),
                ),
              );
          final RenderBackdropFilter pickerSheetRender = tester
              .renderObject<RenderBackdropFilter>(
                find.descendant(
                  of: find.byKey(const Key('clock_source_picker_sheet')),
                  matching: find.byType(BackdropFilter),
                ),
              );
          expect(dockCardRender.backdropKey, isNull);
          expect(pickerSheetRender.backdropKey, isNull);

          // 校验表盘 1 内部三枚翻页牌的 RenderBackdropFilter 均真实共享同一个持久化 faceKeyInitial
          final Iterable<Element> faceBlurElements = find
              .descendant(
                of: find.byType(FrostedFlipClockFace),
                matching: find.byType(BackdropFilter),
              )
              .evaluate();
          expect(faceBlurElements.length, 3);
          for (final Element el in faceBlurElements) {
            final RenderBackdropFilter ro =
                el.renderObject! as RenderBackdropFilter;
            expect(identical(ro.backdropKey, faceKeyInitial), isTrue);
          }

          // 关闭来源浮层触发 setState -> 顶栏 BackdropKey 依然 identical 不变
          await tester.tap(
            find.byKey(const Key('clock_source_picker_close_btn')),
          );
          await _pumpFrames(tester, 200);
          final BackdropKey dockTopKey2 = tester
              .widget<BackdropGroup>(dockTopGroupFinder)
              .backdropKey;
          expect(identical(dockTopKey2, dockTopKey1), isTrue);

          // 专项 4a：按住控台卡不松手时触发 paused -> resumed，系统吞掉 PointerUp 也不卡死，3.5s 后自动隐退
          final TestGesture stuckHold = await tester.startGesture(
            tester.getCenter(find.byKey(const Key('clock_dock_card'))),
          );
          await tester.pump(const Duration(milliseconds: 80));
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await _pumpFrames(tester, 120);
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await _pumpFrames(tester, 120);
          expect(
            tester
                .widget<ClockControlDock>(find.byType(ClockControlDock))
                .visible,
            isTrue,
          );
          await tester.pump(const Duration(milliseconds: 3600));
          await _pumpFrames(tester, 300);
          expect(
            tester
                .widget<ClockControlDock>(find.byType(ClockControlDock))
                .visible,
            isFalse,
            reason: 'V118-R2-07：按住控台退后台返回前台后，_dockInteractionHeld 须已重置且 3.5s 正常自动隐退',
          );
          await stuckHold.cancel();

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);

          // =================================================================
          // 专项 4b：ClockControlDock 开/关来源浮层不重复派发回调
          // =================================================================
          final List<bool> primaryPickerEvents = <bool>[];
          final List<bool> legacyOverlayEvents = <bool>[];
          final ValueNotifier<bool> controlledOpen = ValueNotifier<bool>(false);

          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: ValueListenableBuilder<bool>(
                  valueListenable: controlledOpen,
                  builder: (_, bool open, _) => ClockControlDock(
                    visible: true,
                    activeStyle: ClockFaceStyle.frostedFlip,
                    currentSource: ClockPhotoSource.all,
                    sourceOptions: const <ClockPhotoSourceOption>[
                      ClockPhotoSourceOption(
                        source: ClockPhotoSource.all,
                        photoCount: 3,
                      ),
                    ],
                    slideInterval: ClockSlideInterval.sec30,
                    showSeconds: true,
                    avoidFaceEnabled: true,
                    ambientSoundEnabled: false,
                    canSwitchPhoto: true,
                    reduceMotion: true,
                    sourcePickerOpen: open,
                    onSourcePickerOpenChanged: (bool next) {
                      primaryPickerEvents.add(next);
                      controlledOpen.value = next;
                    },
                    onOverlayOpenChanged: legacyOverlayEvents.add,
                    onExitTap: _noopVoid,
                    onSelectStyle: _noopStyle,
                    onSelectPhotoSource: _noopSource,
                    onCycleSlideInterval: _noopVoid,
                    onToggleShowSeconds: _noopVoid,
                    onToggleAvoidFace: _noopVoid,
                    onToggleAmbientSound: _noopVoid,
                    onPrevPhotoTap: _noopVoid,
                    onNextPhotoTap: _noopVoid,
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 200);
          await tester.tap(find.byKey(const Key('clock_source_chip')));
          await _pumpFrames(tester, 180);
          expect(primaryPickerEvents, <bool>[true]);
          expect(legacyOverlayEvents, isEmpty);

          await tester.tap(
            find.byKey(const Key('clock_source_picker_close_btn')),
          );
          await _pumpFrames(tester, 180);
          expect(primaryPickerEvents, <bool>[true, false]);
          expect(legacyOverlayEvents, isEmpty);
          controlledOpen.dispose();

          // =================================================================
          // 专项 3：表盘 1（FrostedFlipClockFace）语义去重（单次当前时间 + 单次秒数，零双倍/三倍重复朗读）
          // =================================================================
          final SemanticsHandle semanticsHandle = tester.ensureSemantics();
          final semClock = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 14, 28, 35),
          );
          try {
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: Center(
                    child: FrostedFlipClockFace(
                      controller: semClock,
                      displayContext: const ClockPhotoDisplayContext(
                        showSeconds: true,
                        reduceMotion: true,
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 180);

            final List<String> labelsWithSec = _collectSemanticLabels(
              tester.getSemantics(find.byType(FrostedFlipClockFace)),
            );
            expect(
              labelsWithSec.where((l) => l == '当前时间 14:28').length,
              1,
              reason: '表盘 1 主时间语义必须恰好出现 1 次',
            );
            expect(
              labelsWithSec.where((l) => l == '35 秒').length,
              1,
              reason: '开启秒数时表盘 1 秒数语义必须恰好出现 1 次',
            );
            for (final String dup in const <String>[
              '14',
              '28',
              '35',
              'PM',
              'SEC',
            ]) {
              expect(
                labelsWithSec.contains(dup),
                isFalse,
                reason:
                    '表盘 1 不得暴露重复叶片/角标语义节点 "$dup"（实际语义：$labelsWithSec）',
              );
            }

            // 关闭秒数 -> 仅保留单一 '当前时间 14:28'，不含 '35 秒'
            await tester.pumpWidget(
              MaterialApp(
                home: Scaffold(
                  body: Center(
                    child: FrostedFlipClockFace(
                      controller: semClock,
                      displayContext: const ClockPhotoDisplayContext(
                        showSeconds: false,
                        reduceMotion: true,
                      ),
                    ),
                  ),
                ),
              ),
            );
            await _pumpFrames(tester, 180);
            final List<String> labelsNoSec = _collectSemanticLabels(
              tester.getSemantics(find.byType(FrostedFlipClockFace)),
            );
            expect(labelsNoSec.where((l) => l == '当前时间 14:28').length, 1);
            expect(labelsNoSec.where((l) => l.contains('秒')), isEmpty);
          } finally {
            semanticsHandle.dispose();
            semClock.dispose();
          }

          // =================================================================
          // 专项 5a & 5b：表盘 3 无数据不渲染右栏 + 大天数 '已过 10000 天' 在 320×568 @1.5x 夜间零越界
          // =================================================================
          _setViewport(tester, const Size(320, 568));
          final narrowClock = SystemSecondClockController(
            clock: () => DateTime(2026, 12, 7, 23, 15, 42),
          );

          // 5a) 无数据态不渲染右栏
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 568),
                  textScaler: TextScaler.linear(1.5),
                  disableAnimations: true,
                ),
                child: Scaffold(
                  body: Center(
                    child: StackedEditorialClockFace(
                      controller: narrowClock,
                      displayContext: const ClockPhotoDisplayContext(
                        showSeconds: true,
                        reduceMotion: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 180);
          expect(find.text('DATE'), findsOneWidget);
          expect(find.text('TOGETHER'), findsNothing);
          expect(find.text('DAYS'), findsNothing);
          expect(find.text('COUNTDOWN'), findsNothing);
          expect(find.text('MOMENT'), findsNothing);

          // 5b) 大天数 '已过 10000 天' 在 320×568 @1.5x + 夜间护眼下零溢出越界且侧栏不透明度 >= 0.72
          final ResolvedAnniversary bigDaysAnn = ResolvedAnniversary(
            item: AnniversaryItem(
              id: 'ann_10000',
              title: '初次相遇纪念日',
              date: '1999.07.22',
              isPrimary: true,
              repeatYearly: false,
            ),
            nextOccurrence: DateTime(1999, 7, 22),
            daysUntil: -10000,
            anniversaryNumber: null,
            elapsedDays: 10000,
          );
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 568),
                  textScaler: TextScaler.linear(1.5),
                  disableAnimations: true,
                ),
                child: Scaffold(
                  body: Center(
                    child: StackedEditorialClockFace(
                      controller: narrowClock,
                      displayContext: ClockPhotoDisplayContext(
                        togetherDays: 10000,
                        nearestAnniversary: bigDaysAnn,
                        isCouplePaired: true,
                        nightCareActive: true,
                        showSeconds: true,
                        reduceMotion: true,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 180);

          final Finder countdownFinder = find.text('已过 10000 天');
          expect(countdownFinder, findsOneWidget);
          final Rect countdownRect = tester.getRect(countdownFinder);
          expect(
            countdownRect.right,
            lessThanOrEqualTo(320.0 + 0.5),
            reason: 'V118-R2-09：320×568 @1.5x 下表盘 3 大天数倒数绝不得绘制越出屏幕右缘',
          );
          final Text dateKicker = tester.widget<Text>(find.text('DATE'));
          expect(
            dateKicker.style?.color?.a ?? 0.0,
            greaterThanOrEqualTo(0.72 - 0.01),
            reason: 'V118-R2-09：夜间护眼下表盘 3 侧栏辅助小字不透明度下限须 >= 0.72',
          );

          // =================================================================
          // 专项 5c：表盘 5（LiquidWhisperClockFace）在 320×568 @1.5x 切换上下紧凑布局零溢出
          // =================================================================
          const String whisperBody = '晚风吹过海面，把今晚的灯光都揉得很软。';
          await tester.pumpWidget(
            MaterialApp(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 568),
                  textScaler: TextScaler.linear(1.5),
                  disableAnimations: true,
                ),
                child: Scaffold(
                  body: Center(
                    child: LiquidWhisperClockFace(
                      controller: narrowClock,
                      displayContext: const ClockPhotoDisplayContext(
                        togetherDays: 520,
                        isCouplePaired: true,
                        showSeconds: true,
                        reduceMotion: true,
                        whispers: <WhisperNote>[
                          WhisperNote(
                            author: '林晚',
                            text: whisperBody,
                            timeLabel: '2026.12.07',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 180);

          final Rect timeRect = tester.getRect(
            find.byKey(const Key('clock_seconds_display')),
          );
          final Rect whisperRect = tester.getRect(
            find.textContaining(whisperBody),
          );
          expect(
            whisperRect.top,
            greaterThanOrEqualTo(timeRect.bottom - 2.0),
            reason: '320×568 窄屏下表盘 5 必须切换为上下两段紧凑排版（悄悄话在主时间下方）',
          );
          expect(whisperRect.right, lessThanOrEqualTo(320.0 + 0.5));
          narrowClock.dispose();

          // =================================================================
          // 专项 5d：空库提示胶囊 clock_empty_library_hint 随分钟推进真实产生精确防烧屏微移
          // =================================================================
          _setViewport(tester, const Size(1280, 800));
          storageFiles.clear();
          final emptyLib = AlbumLibraryStore(
            extractPalette: _stubPalette,
            useDetailedStorage: false,
          );
          final emptyMem = MemoryInteractionStore(useDetailedStorage: false);
          await emptyLib.load();
          await emptyMem.load();
          expect(emptyLib.albums, isEmpty);

          DateTime burnInNow = DateTime(2026, 12, 7, 14, 0, 0);
          final burnInClock = SystemSecondClockController(
            clock: () => burnInNow,
          );

          await tester.pumpWidget(
            MaterialApp(
              home: TabletClockAlbumPage(
                libraryStore: emptyLib,
                interactionStore: emptyMem,
                theme: AdaptivePhotoTheme.fromGalleryTheme(
                  themeId: GalleryThemeId.eveningCinema,
                ),
                clockController: burnInClock,
              ),
            ),
          );
          await _pumpFrames(tester, 260);

          final Finder emptyHintFinder = find.byKey(
            const Key('clock_empty_library_hint'),
          );
          expect(emptyHintFinder, findsOneWidget);
          final Offset posAt1400 = tester.getTopLeft(emptyHintFinder);

          // 推进 5 分钟至 14:05 -> 验证空库胶囊随 hourMinuteNotifier 真实产生精确微移
          burnInNow = DateTime(2026, 12, 7, 14, 5, 0);
          burnInClock.syncNow();
          await _pumpFrames(tester, 180);

          final Offset posAt1405 = tester.getTopLeft(emptyHintFinder);
          final Offset expectedDelta =
              (ClockFaceAvoidance.burnInOffsetForMinute(14 * 60 + 5) -
                  ClockFaceAvoidance.burnInOffsetForMinute(14 * 60)) *
              0.35;
          expect(expectedDelta.distance, greaterThan(0.1));
          expect(
            (posAt1405 - posAt1400).dx,
            closeTo(expectedDelta.dx, 0.05),
            reason: 'V118-R2-08：空库提示胶囊须随分钟推进真实产生防烧屏水平微移',
          );
          expect(
            (posAt1405 - posAt1400).dy,
            closeTo(expectedDelta.dy, 0.05),
            reason: 'V118-R2-08：空库提示胶囊须随分钟推进真实产生防烧屏垂直微移',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 180);
          burnInClock.dispose();
          clockCtrl.dispose();
          await emptyLib.flush();
          await emptyMem.flush();
          emptyLib.dispose();
          emptyMem.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );

    testWidgets(
      'T11：平板横屏看图轻菜单新增「以此图开启桌面时钟」精准定位当前图+自动展控台+严守隐私过滤，手机竖屏 100% 隐藏',
      (tester) async {
        await _runCapturingFlutterErrors((errors) async {
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          final seeded = await _createSeededStores(tempDir);
          final vaultStore = VaultStore();
          final List<LibraryPhotoEntry> entries =
              seeded.libraryStore.orderedPhotoEntries;
          final int targetIndex = entries.indexWhere(
            (e) => e.photo.id == seeded.thirdPhoto.id,
          );
          expect(targetIndex, greaterThanOrEqualTo(0));
          final LibraryPhotoEntry targetEntry = entries[targetIndex];

          // 故意先将时钟偏好过滤锁到 primaryAlbum（不含 thirdPhoto），验证临时精准定位该图且不覆盖原偏好
          seeded.libraryStore.setClockAlbumFilterId(seeded.primaryAlbum.albumId);
          expect(
            seeded.libraryStore.clockAlbumFilterId,
            seeded.primaryAlbum.albumId,
          );

          // 1) 平板横屏 1280×800：看图液态轻菜单可见「以此图开启桌面时钟」
          _setViewport(tester, const Size(1280, 800));
          await tester.pumpWidget(
            VaultScope(
              notifier: vaultStore,
              child: MaterialApp(
                home: PhotoViewerPage(
                  entries: entries,
                  initialIndex: targetIndex,
                  interactionStore: seeded.interactionStore,
                  libraryStore: seeded.libraryStore,
                  thumbnailProviders: const <String, ImageProvider>{},
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 400);

          await tester.tap(find.byTooltip('更多操作'));
          await _pumpFrames(tester, 360);

          final Finder clockTile = find.byKey(
            const Key('viewer_clock_album_tile'),
          );
          expect(clockTile, findsOneWidget);
          await tester.ensureVisible(clockTile);
          await _pumpFrames(tester, 120);
          await tester.tap(clockTile);
          await _pumpFrames(tester, 420);

          expect(find.byType(TabletClockAlbumPage), findsOneWidget);
          expect(
            find.byKey(_backdropKeyFor(targetEntry.photo)),
            findsOneWidget,
            reason: '从看图页进入时钟必须首屏精准定位到当前正在看的照片',
          );
          final ClockControlDock openedDock = tester.widget<ClockControlDock>(
            find.byType(ClockControlDock),
          );
          expect(
            openedDock.visible,
            isTrue,
            reason: '从看图页进入时钟应自动升起底部控台，方便直接设置当前照片的时钟样式',
          );
          expect(
            seeded.libraryStore.clockAlbumFilterId,
            seeded.primaryAlbum.albumId,
            reason: '仅临时定位当前图，不得静默覆盖用户原保存的时钟相册筛选偏好',
          );

          // 退出时钟页平滑回到看图页
          await tester.tap(find.byKey(const Key('clock_exit_btn')));
          await _pumpFrames(tester, 380);
          expect(find.byType(TabletClockAlbumPage), findsNothing);
          expect(find.byType(PhotoViewerPage), findsOneWidget);

          // 2) 标准手机竖屏 390×844：绝对不挂载「以此图开启桌面时钟」，守卫手机 0 改动
          _setViewport(tester, const Size(390, 844));
          await tester.pumpWidget(
            VaultScope(
              notifier: vaultStore,
              child: MaterialApp(
                key: const ValueKey<String>('phone_viewer_clock_guard'),
                home: PhotoViewerPage(
                  entries: entries,
                  initialIndex: targetIndex,
                  interactionStore: seeded.interactionStore,
                  libraryStore: seeded.libraryStore,
                  thumbnailProviders: const <String, ImageProvider>{},
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 400);

          await tester.tap(find.byTooltip('更多操作'));
          await _pumpFrames(tester, 360);
          expect(
            find.byKey(const Key('viewer_clock_album_tile')),
            findsNothing,
            reason: '标准手机竖屏看图菜单不得显示平板专属桌面时钟入口',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await _pumpFrames(tester, 200);
          vaultStore.dispose();
          await seeded.libraryStore.flush();
          await seeded.interactionStore.flush();
          seeded.libraryStore.dispose();
          seeded.interactionStore.dispose();

          expect(errors, isEmpty);
        });
      },
    );
  });
}
