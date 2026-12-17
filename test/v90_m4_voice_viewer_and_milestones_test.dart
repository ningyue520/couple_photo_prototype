import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/milestone_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/love_milestones_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/milestone_timeline_service.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/voice_note_bar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);

final Uint8List _kTinyPng = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

class _FakeVoiceDelegate implements VoiceNoteServiceDelegate {
  bool permissionGranted = true;
  bool startOk = true;
  String? startErrorCode;
  bool stopTooShort = false;
  VoiceNoteAttachment? nextSavedNote;
  int playCalls = 0;
  int pauseCalls = 0;
  int stopPlaybackCalls = 0;
  int cancelCalls = 0;
  int lastSeekMs = -1;
  final List<String> deletedFiles = <String>[];

  @override
  Future<bool> checkPermission() async => permissionGranted;

  @override
  Future<bool> requestPermission() async => permissionGranted;

  @override
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    required int maxDurationMs,
  }) async {
    if (!startOk) {
      return (ok: false, errorCode: startErrorCode ?? 'record_failed');
    }
    return (ok: true, errorCode: null);
  }

  @override
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({required String authorLabel}) async {
    if (stopTooShort) {
      return (ok: false, note: null, errorCode: 'too_short');
    }
    final note =
        nextSavedNote ??
        VoiceNoteAttachment(
          voiceFileName: 'vn_demo_voice_001.m4a',
          durationMs: 12400,
          waveformBars: VoiceNoteAttachment.normalizeWaveform(const <num>[
            0.2,
            0.7,
            0.5,
            0.9,
            0.4,
          ]),
          recordedAtMs: 1747700000000,
          authorLabel: authorLabel,
          fileSizeBytes: 98304,
        );
    return (ok: true, note: note, errorCode: null);
  }

  @override
  Future<void> cancelRecording() async {
    cancelCalls++;
  }

  @override
  Future<bool> play(
    VoiceNoteAttachment note, {
    required String targetKey,
    int? startPositionMs,
    bool isVault = false,
    String? vaultId,
  }) async {
    playCalls++;
    return true;
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
  }

  @override
  Future<void> seek(int positionMs) async {
    lastSeekMs = positionMs;
  }

  @override
  Future<void> stopPlayback() async {
    stopPlaybackCalls++;
  }

  @override
  Future<bool> deleteVoiceFile(String voiceFileName) async {
    deletedFiles.add(voiceFileName);
    return true;
  }

  @override
  Future<int> pruneOrphanVoiceFiles(Set<String> referencedFileNames) async => 0;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late Map<String, String> memoryFiles;

  setUp(() {
    memoryFiles = <String, String>{};
    VoiceNoteService.instance.resetForTesting();
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'default';
      switch (call.method) {
        case 'read':
          return memoryFiles[fileName];
        case 'readDetailed':
          final content = memoryFiles[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'write':
          memoryFiles[fileName] = args!['content'] as String;
          return true;
        case 'writeDetailed':
          memoryFiles[fileName] = args!['content'] as String;
          return <String, dynamic>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
      return true;
    });
    messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
      return null;
    });
  });

  tearDown(() {
    VoiceNoteService.instance.resetForTesting();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    GlassToast.dismiss();
  });

  group('V9.0-M4 VoiceNoteAttachment / 持久化回环 / VoiceNoteService 状态机', () {
    test('VoiceNoteAttachment 白名单防穿越、波形重采样归一化与 JSON 回环', () {
      expect(VoiceNoteAttachment.isValidFileName('vn_abc12345.m4a'), isTrue);
      expect(VoiceNoteAttachment.isValidFileName('vn_2026_05-20_ok.m4a'), isTrue);
      expect(VoiceNoteAttachment.isValidFileName('../vn_abc12345.m4a'), isFalse);
      expect(VoiceNoteAttachment.isValidFileName('vn_short.m4a'), isFalse);
      expect(VoiceNoteAttachment.isValidFileName('user_voice/vn_abc12345.m4a'), isFalse);
      expect(VoiceNoteAttachment.isValidFileName('vn_abc12345.mp3'), isFalse);

      // 波形归一化：空、少于 28、多于 28、超 1.0 峰值
      final fallbackBars = VoiceNoteAttachment.normalizeWaveform(const <num>[]);
      expect(fallbackBars, hasLength(28));
      expect(fallbackBars.every((v) => v == 0.12), isTrue);

      final upsampled = VoiceNoteAttachment.normalizeWaveform(const <num>[
        0.0,
        200.0,
        100.0,
      ]);
      expect(upsampled, hasLength(28));
      expect(upsampled.every((v) => v >= 0.05 && v <= 1.0), isTrue);

      final downsampled = VoiceNoteAttachment.normalizeWaveform(
        List<num>.generate(120, (i) => (i % 10) / 10.0),
      );
      expect(downsampled, hasLength(28));
      expect(downsampled.every((v) => v >= 0.05 && v <= 1.0), isTrue);

      final note = VoiceNoteAttachment(
        voiceFileName: 'vn_memory_001.m4a',
        durationMs: 18900,
        waveformBars: downsampled,
        recordedAtMs: 1747700000000,
        authorLabel: '林深',
        sha256: 'deadbeef',
        fileSizeBytes: 123456,
      );
      expect(note.formattedDuration, '00:18');

      final shortNote = note.copyWith(durationMs: 400);
      expect(shortNote.formattedDuration, '00:01');

      final roundtrip = VoiceNoteAttachment.fromJson(note.toJson());
      expect(roundtrip, equals(note));
      expect(
        VoiceNoteAttachment.fromJson(<String, dynamic>{
          'voiceFileName': '../evil.m4a',
          'durationMs': 5000,
        }),
        isNull,
      );
    });

    test('MemoryInteractionStore 与 TimeCapsuleEntry 语音持久化回环及老数据兼容', () async {
      final voice = VoiceNoteAttachment(
        voiceFileName: 'vn_photo_back_01.m4a',
        durationMs: 9500,
        waveformBars: List<double>.filled(28, 0.45),
        recordedAtMs: 1747700000000,
        authorLabel: '初夏',
      );

      final inter1 = MemoryInteractionStore();
      addTearDown(inter1.dispose);
      await inter1.load();
      expect(inter1.isFeaturedPhoto('p_voice_1'), isFalse);

      inter1.setVoiceNote('p_voice_1', voice);
      expect(inter1.hasVoiceNote('p_voice_1'), isTrue);
      expect(inter1.isFeaturedPhoto('p_voice_1'), isTrue);
      expect(inter1.allVoiceFileNames, contains('vn_photo_back_01.m4a'));
      await inter1.flush();

      final inter2 = MemoryInteractionStore();
      addTearDown(inter2.dispose);
      await inter2.load();
      expect(inter2.voiceNoteFor('p_voice_1'), equals(voice));
      expect(inter2.isFeaturedPhoto('p_voice_1'), isTrue);

      // 删图清理同步移除语音引用
      final removed = inter2.removeVoiceNote('p_voice_1');
      expect(removed, equals(voice));
      expect(inter2.hasVoiceNote('p_voice_1'), isFalse);

      // 时光胶囊伴信语音持久化回环 + 无 voiceNote 老数据兼容
      final capVoice = voice.copyWith(voiceFileName: 'vn_capsule_0001.m4a');
      final rituals1 = RitualsStore();
      addTearDown(rituals1.dispose);
      await rituals1.load();
      final created = await rituals1.createTimeCapsule(
        title: '听见你的声音',
        body: '拆封时记得打开声音。',
        unlockAt: DateTime(2026, 6, 1),
        voiceNote: capVoice,
        createdAt: DateTime(2026, 5, 20),
      );
      expect(created.hasVoiceNote, isTrue);
      expect(rituals1.allCapsuleVoiceFileNames, contains('vn_capsule_0001.m4a'));

      final rituals2 = RitualsStore();
      addTearDown(rituals2.dispose);
      await rituals2.load();
      final loadedCap = rituals2.timeCapsules.firstWhere(
        (c) => c.id == created.id,
      );
      expect(loadedCap.voiceNote, equals(capVoice));

      // 老版无 voiceNote 胶囊 JSON 向后兼容
      final legacyCap = TimeCapsuleEntry.fromJson(<String, dynamic>{
        'id': 'cap_legacy',
        'title': '旧胶囊',
        'body': '旧内容',
        'unlockAtMs': 1747700000000,
        'createdAtMs': 1747600000000,
      })!;
      expect(legacyCap.hasVoiceNote, isFalse);
      expect(legacyCap.voiceNote, isNull);
    });

    test('VoiceNoteService 录音、不足 1 秒拦截、权限拒绝降级与播放状态机完整校验', () async {
      final service = VoiceNoteService.instance;
      final fake = _FakeVoiceDelegate();
      service.testDelegate = fake;

      // 1) 权限拒绝场景
      fake.permissionGranted = false;
      expect(await service.checkPermission(), isFalse);
      expect(await service.requestPermission(), isFalse);

      // 2) 正常录音 -> 不足 1 秒拦截
      fake.permissionGranted = true;
      fake.stopTooShort = true;
      final startRes = await service.startRecording(targetKey: 'photo:p1');
      expect(startRes.ok, isTrue);
      expect(service.recordStateNotifier.value.isRecording, isTrue);
      expect(service.recordStateNotifier.value.activeTargetKey, 'photo:p1');

      final shortStop = await service.stopRecording(authorLabel: '林深');
      expect(shortStop.ok, isFalse);
      expect(shortStop.errorCode, 'too_short');
      expect(service.recordStateNotifier.value.isRecording, isFalse);

      // 3) 正常录音 -> 完整提交
      fake.stopTooShort = false;
      expect(
        (await service.startRecording(targetKey: 'photo:p1')).ok,
        isTrue,
      );
      final okStop = await service.stopRecording(authorLabel: '林深');
      expect(okStop.ok, isTrue);
      expect(okStop.note, isNotNull);
      expect(okStop.note!.authorLabel, '林深');

      // 4) 播放 -> 暂停 -> seek -> 停止状态机
      final played = await service.play(okStop.note!, targetKey: 'photo:p1');
      expect(played, isTrue);
      expect(service.playbackStateNotifier.value.isPlaying, isTrue);
      expect(
        service.playbackStateNotifier.value.playingFileName,
        okStop.note!.voiceFileName,
      );

      await service.seek(5000);
      expect(fake.lastSeekMs, 5000);
      expect(service.playbackStateNotifier.value.positionMs, 5000);

      await service.pause();
      expect(service.playbackStateNotifier.value.isPlaying, isFalse);

      await service.stopPlayback();
      expect(service.playbackStateNotifier.value, VoicePlaybackState.idle);

      // 5) 无插件/通道降级零崩溃
      service.resetForTesting();
      expect(await service.checkPermission(), isFalse);
      final fallbackStart = await service.startRecording(targetKey: 'photo:p2');
      expect(fallbackStart.ok, isFalse);
    });
  });

  group('V9.0-M4 VoiceNoteRecorderPlayerBar 全状态与 320x568 @1.5x 零溢出', () {
    testWidgets('未录/权限拒绝/录制中/不足1秒/保存后播放/只读态在 320x568 @1.5x 全部零溢出', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fake = _FakeVoiceDelegate();
      final service = VoiceNoteService.instance..testDelegate = fake;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.graphiteSlate,
        ambientTintEnabled: false,
      );

      VoiceNoteAttachment? currentNote;
      var readOnly = false;
      late StateSetter outerSetState;

      try {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
              disableAnimations: true,
            ),
            child: MaterialApp(
              home: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(14),
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      outerSetState = setState;
                      return VoiceNoteRecorderPlayerBar(
                        theme: theme,
                        targetKey: 'postcard:p_bar_1',
                        note: currentNote,
                        readOnly: readOnly,
                        service: service,
                        onSaved: (n) => setState(() => currentNote = n),
                        onDeleted: () => setState(() => currentNote = null),
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) 未录态 -> 权限拒绝温和提示
        fake.permissionGranted = false;
        await tester.tap(find.byKey(const Key('voice_note_record_btn')));
        await tester.pumpAndSettle();
        expect(find.textContaining('未开启麦克风权限'), findsOneWidget);

        // 2) 允许权限 -> 录制态 -> 不足 1 秒提示
        fake.permissionGranted = true;
        fake.stopTooShort = true;
        await tester.tap(find.byKey(const Key('voice_note_record_btn')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('voice_note_recording_panel')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('voice_note_stop_btn')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('voice_note_short_notice')), findsOneWidget);

        // 3) 再次录制 -> 正常完成保存进入已录播放态
        fake.stopTooShort = false;
        await tester.tap(find.byKey(const Key('voice_note_record_btn')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('voice_note_stop_btn')));
        await tester.pumpAndSettle();
        expect(currentNote, isNotNull);
        expect(find.byKey(const Key('voice_note_player_panel')), findsOneWidget);
        expect(find.byKey(const Key('voice_note_play_btn')), findsOneWidget);
        expect(find.byKey(const Key('voice_note_rerecord_btn')), findsOneWidget);
        expect(find.byKey(const Key('voice_note_delete_btn')), findsOneWidget);

        // 点击播放再点击暂停
        await tester.tap(find.byKey(const Key('voice_note_play_btn')));
        await tester.pumpAndSettle();
        expect(fake.playCalls, 1);
        await tester.tap(find.byKey(const Key('voice_note_play_btn')));
        await tester.pumpAndSettle();
        expect(fake.pauseCalls, 1);

        // 4) 切只读态（展信页模式）：隐藏重录与删除钮，保留播放条
        outerSetState(() => readOnly = true);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('voice_note_player_panel')), findsOneWidget);
        expect(find.byKey(const Key('voice_note_rerecord_btn')), findsNothing);
        expect(find.byKey(const Key('voice_note_delete_btn')), findsNothing);
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            'VoiceNoteRecorderPlayerBar 在 320x568 @1.5x 不得溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });

  group('V9.0-M4 PhotoViewerPage 真·绝对纯净模式与实况/留声长按起播动态指示', () {
    testWidgets('纯净静止态零静态黑点与零旋转胶囊，长按起播留声/实况仅播放瞬间浮现干净细线指示，停播彻底归零', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      messenger.setMockMethodCallHandler(_motionPlayerChannel, (call) async {
        switch (call.method) {
          case 'prepare':
            return <String, Object?>{
              'textureId': 501,
              'width': 1080,
              'height': 1440,
              'durationMs': 1800,
            };
          case 'play':
          case 'pause':
          case 'dispose':
            return true;
          default:
            return null;
        }
      });

      final fakeVoice = _FakeVoiceDelegate();
      VoiceNoteService.instance.testDelegate = fakeVoice;

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);

      const stillPhoto = PhotoItem(
        id: 'pv_still_voice',
        assetPath: 'assets/photos/seaside_01.jpg',
        timeLabel: '10:00',
        caption: '静态留声图',
        aspectHint: 'portrait',
        dateLabel: '2025.10.01',
      );
      const motionPhoto = PhotoItem(
        id: 'pv_motion_voice',
        assetPath: 'assets/photos/seaside_02.jpg',
        timeLabel: '11:00',
        caption: '实况留声图',
        aspectHint: 'portrait',
        dateLabel: '2025.10.01',
        mediaType: 'motion_photo',
        motionVideoPath: '/tmp/fake_motion.mp4',
      );
      final album = AlbumModel(
        albumId: 'alb_viewer',
        title: '看图验证',
        date: '2025.10.01',
        subtitle: '',
        coupleLabel: '林深 · 初夏',
        coverPhotoId: stillPhoto.id,
        closingLine: '',
        photos: const <PhotoItem>[stillPhoto, motionPhoto],
      );
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      interactionStore.setVoiceNote(
        stillPhoto.id,
        VoiceNoteAttachment(
          voiceFileName: 'vn_viewer_still01.m4a',
          durationMs: 7000,
          waveformBars: List<double>.filled(28, 0.5),
          recordedAtMs: 1747700000000,
        ),
      );
      interactionStore.setVoiceNote(
        motionPhoto.id,
        VoiceNoteAttachment(
          voiceFileName: 'vn_viewer_motion1.m4a',
          durationMs: 8000,
          waveformBars: List<double>.filled(28, 0.6),
          recordedAtMs: 1747700000000,
        ),
      );

      final entries = <LibraryPhotoEntry>[
        LibraryPhotoEntry(album: album, photo: stillPhoto),
        LibraryPhotoEntry(album: album, photo: motionPhoto),
      ];
      final thumbs = <String, ImageProvider>{
        stillPhoto.id: MemoryImage(_kTinyPng),
        motionPhoto.id: MemoryImage(_kTinyPng),
      };

      await tester.pumpWidget(
        MaterialApp(
          home: PhotoViewerPage(
            entries: entries,
            initialIndex: 0,
            interactionStore: interactionStore,
            libraryStore: libraryStore,
            thumbnailProviders: thumbs,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // 初始为非纯净模式：顶底栏与方向锁可见，零静态黑点
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);
      expect(find.byKey(const Key('viewer_pure_voice_dot')), findsNothing);
      expect(find.byKey(const Key('viewer_pure_motion_dot')), findsNothing);

      // 轻点屏幕中央进入绝对纯净模式
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 320));
      await tester.pump(const Duration(milliseconds: 220));

      // 静止纯净态：彻底零黑点、零旋转胶囊、零播放微标
      expect(find.byKey(const Key('viewer_pure_voice_dot')), findsNothing);
      expect(find.byKey(const Key('viewer_pure_motion_dot')), findsNothing);
      expect(find.byKey(const Key('viewer_orientation_lock_pill')), findsNothing);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsNothing);
      expect(
        find.byKey(const Key('viewer_pure_voice_playing_indicator')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('viewer_pure_live_playing_indicator')),
        findsNothing,
      );

      // 长按照片中央起播留声 -> 播放瞬间浮现 3 根动态声波，松手停止后彻底淡出归零
      final voicePress = await tester.startGesture(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 650));
      await tester.pump(const Duration(milliseconds: 120));
      expect(fakeVoice.playCalls, 1);
      expect(
        find.byKey(const Key('viewer_pure_voice_playing_indicator')),
        findsOneWidget,
      );

      await voicePress.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(
        find.byKey(const Key('viewer_pure_voice_playing_indicator')),
        findsNothing,
      );

      // 左滑切到第 2 张（实况 + 留声）：仍零静态黑点与零旋转胶囊
      await tester.dragFrom(const Offset(340, 422), const Offset(-300, 0));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('viewer_pure_motion_dot')), findsNothing);
      expect(find.byKey(const Key('viewer_pure_voice_dot')), findsNothing);
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsNothing);

      // 长按实况图重播 -> 正在播放实况瞬间浮现干净细线 LIVE 指示
      final livePress = await tester.startGesture(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 650));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        find.byKey(const Key('viewer_pure_live_playing_indicator')),
        findsOneWidget,
      );
      await livePress.up();
      await tester.pump(const Duration(milliseconds: 160));

      // 再次轻点照片空白区退出纯净模式，顶底栏与方向锁恢复可见，播放指示消失
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 320));
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byKey(const Key('viewer_orientation_lock_btn')), findsOneWidget);
      expect(
        find.byKey(const Key('viewer_pure_live_playing_indicator')),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('V9.0-M4 明信片背面底部一键留声、全链路删除与边界保护', () {
    Future<
      ({
        AlbumLibraryStore libraryStore,
        MemoryInteractionStore interactionStore,
        RitualsStore ritualsStore,
        PhotoItem photo,
        _FakeVoiceDelegate fakeVoice,
      })
    >
    pumpPostcardBackViewer(
      WidgetTester tester, {
      Size viewport = const Size(390, 844),
      double textScale = 1.0,
      GalleryThemeId themeId = GalleryThemeId.warmPaper,
      VoiceNoteAttachment? initialVoice,
      bool shareVoiceInCapsule = false,
      bool disableAnimations = true,
      bool checkSemantics = false,
    }) async {
      tester.view.physicalSize = viewport;
      tester.view.devicePixelRatio = 1.0;

      final fakeVoice = _FakeVoiceDelegate();
      VoiceNoteService.instance.testDelegate = fakeVoice;

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      addTearDown(ritualsStore.dispose);

      const photo = PhotoItem(
        id: 'pv_postcard_voice_01',
        assetPath: 'assets/photos/seaside_01.jpg',
        timeLabel: '18:20',
        caption: '黄昏海风',
        aspectHint: 'portrait',
        dateLabel: '2025.10.05',
        location: '大理洱海边',
      );
      final album = AlbumModel(
        albumId: 'alb_postcard_voice',
        title: '明信片留声专项',
        date: '2025.10.05',
        subtitle: '',
        coupleLabel: '林深 · 初夏',
        coverPhotoId: photo.id,
        closingLine: '',
        photos: const <PhotoItem>[photo],
      );

      await libraryStore.load(initialSeedAlbum: album);
      libraryStore.setGalleryTheme(themeId);
      await interactionStore.load();
      await ritualsStore.load();

      if (checkSemantics) {
        interactionStore.addWhisper(photoId: photo.id, author: '林深', text: '只在背面读到的私语');
      }

      if (initialVoice != null) {
        interactionStore.setVoiceNote(photo.id, initialVoice);
        if (shareVoiceInCapsule) {
          await ritualsStore.createTimeCapsule(
            title: '共享留声胶囊',
            body: '保留同一段海边录音',
            unlockAt: DateTime(2027, 5, 20),
            voiceNote: initialVoice,
            createdAt: DateTime(2025, 10, 5),
          );
        }
      }

      final entries = <LibraryPhotoEntry>[
        LibraryPhotoEntry(album: album, photo: photo),
      ];
      final thumbs = <String, ImageProvider>{photo.id: MemoryImage(_kTinyPng)};

      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: viewport,
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: MaterialApp(
            home: PhotoViewerPage(
              entries: entries,
              initialIndex: 0,
              interactionStore: interactionStore,
              libraryStore: libraryStore,
              ritualsStore: ritualsStore,
              thumbnailProviders: thumbs,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 220));

      // 翻至背面明信片
      if (checkSemantics) {
        final semantics = tester.ensureSemantics();
        await tester.pump();
        expect(find.semantics.byLabel(RegExp('只在背面读到的私语')), findsNothing);
        tester.semantics.tap(find.semantics.byLabel('上滑翻面查看悄悄话'));
        semantics.dispose();
      } else {
        await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));

      return (
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        photo: photo,
        fakeVoice: fakeVoice,
      );
    }

    testWidgets('screen reader flips, plays voice and hides the back after returning', (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final note = VoiceNoteAttachment(
        voiceFileName: 'vn_accessible_voice.m4a', durationMs: 9000,
        waveformBars: List<double>.filled(28, .5), recordedAtMs: 1747700000000,
        authorLabel: '林深', fileSizeBytes: 65536,
      );
      final ctx = await pumpPostcardBackViewer(tester, initialVoice: note, checkSemantics: true);
      final semantics = tester.ensureSemantics();
      await tester.pump();
      expect(find.semantics.byLabel(RegExp('只在背面读到的私语')), findsOne);
      await tester.ensureVisible(find.byKey(const Key('voice_note_play_btn')));
      await tester.pump();
      tester.semantics.tap(find.semantics.byLabel('播放留声'));
      await tester.pump(const Duration(milliseconds: 120));
      expect(ctx.fakeVoice.playCalls, 1);
      expect(find.semantics.byLabel('暂停留声'), findsOne);
      tester.semantics.increase(find.semantics.byLabel('留声播放进度'));
      await tester.pump();
      expect(ctx.fakeVoice.lastSeekMs, 900);
      await tester.ensureVisible(find.bySemanticsLabel('下拉翻回正面'));
      await tester.pump();
      tester.semantics.tap(find.semantics.byLabel('下拉翻回正面'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 750));
      expect(find.semantics.byLabel(RegExp('只在背面读到的私语')), findsNothing);
      semantics.dispose();
    });

    testWidgets('未录态信纸纯净留白 + 底部小按钮一键录存持久化 + 录音中屏蔽下拉翻面 + 播放暂停', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ctx = await pumpPostcardBackViewer(tester, disableAnimations: false);
      final toggleBtn = find.byKey(const Key('viewer_postcard_voice_toggle_btn'));
      final whisperInput = find.byKey(const Key('viewer_whisper_input'));
      final submitBtn = find.byKey(const Key('viewer_whisper_submit_btn'));

      // 先输入一段未提交草稿，验证进入/退出录音态不卸载 TextField、不丢失草稿
      await tester.enterText(whisperInput, '半句未发出的草稿');
      await tester.pump();
      final editableStateBefore = tester.state<EditableTextState>(
        find.descendant(of: whisperInput, matching: find.byType(EditableText)),
      );

      // 1) 未录态位置与极净留白校验：信纸正中央绝不渲染旧的大横条胶囊
      expect(find.byKey(const Key('viewer_postcard_voice_bar')), findsNothing);
      expect(find.byKey(const Key('voice_note_record_btn')), findsNothing);
      expect(find.text('录一段留声（最长 60 秒）'), findsNothing);
      expect(find.text('写下这一刻想告诉对方的话吧'), findsOneWidget);

      // 底部输入栏存在麦克风小按钮，热区 >= 40x40dp，且位于输入框与「记下」之间
      expect(toggleBtn, findsOneWidget);
      final toggleSize = tester.getSize(toggleBtn);
      expect(toggleSize.width, greaterThanOrEqualTo(40.0));
      expect(toggleSize.height, greaterThanOrEqualTo(40.0));
      expect(
        tester.getCenter(toggleBtn).dx,
        greaterThan(tester.getCenter(whisperInput).dx),
      );
      expect(
        tester.getCenter(toggleBtn).dx,
        lessThan(tester.getCenter(submitBtn).dx),
      );
      expect(find.bySemanticsLabel('开始录制留声'), findsOneWidget);

      // 2) 第一次点击底部小按钮进入录音态
      final savedNote = VoiceNoteAttachment(
        voiceFileName: 'vn_postcard_oneclick01.m4a',
        durationMs: 9600,
        waveformBars: List<double>.filled(28, 0.55),
        recordedAtMs: 1747700000000,
        authorLabel: '林深',
        fileSizeBytes: 65536,
      );
      ctx.fakeVoice.nextSavedNote = savedNote;

      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 240));

      expect(
        VoiceNoteService.instance.recordStateNotifier.value.isRecording,
        isTrue,
      );
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsOneWidget,
      );
      expect(find.text('再点麦克风即保存'), findsOneWidget);
      expect(find.bySemanticsLabel('停止并保存留声'), findsOneWidget);

      // 验证切入录音态不卸载 TextField 且草稿完整保留
      final editableStateRecording = tester.state<EditableTextState>(
        find.descendant(of: whisperInput, matching: find.byType(EditableText)),
      );
      expect(identical(editableStateBefore, editableStateRecording), isTrue);
      expect(editableStateRecording.widget.controller.text, '半句未发出的草稿');

      // 录音中下拉翻面手势必须被安全屏蔽，绝不误翻回正面中断录音
      final dragGesture = await tester.startGesture(const Offset(195, 190));
      await dragGesture.moveBy(const Offset(0, 240));
      await tester.pump(const Duration(milliseconds: 120));
      await dragGesture.up();
      await tester.pump(const Duration(milliseconds: 260));
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsOneWidget,
      );
      expect(
        VoiceNoteService.instance.recordStateNotifier.value.isRecording,
        isTrue,
      );

      // 3) 再次点击同一个小按钮立即停止并保存落盘
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 180));

      final editableStateSaved = tester.state<EditableTextState>(
        find.descendant(of: whisperInput, matching: find.byType(EditableText)),
      );
      expect(identical(editableStateBefore, editableStateSaved), isTrue);
      expect(editableStateSaved.widget.controller.text, '半句未发出的草稿');

      expect(
        VoiceNoteService.instance.recordStateNotifier.value.isRecording,
        isFalse,
      );
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsNothing,
      );
      expect(ctx.interactionStore.hasVoiceNote(ctx.photo.id), isTrue);
      expect(
        ctx.interactionStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_postcard_oneclick01.m4a',
      );

      // 校验真正持久化到存储层
      await ctx.interactionStore.flush();
      final reloadedStore = MemoryInteractionStore();
      addTearDown(reloadedStore.dispose);
      await reloadedStore.load();
      expect(
        reloadedStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_postcard_oneclick01.m4a',
      );

      // 4) 信纸区出现声波播放条并支持正常播放与暂停
      expect(
        find.byKey(const Key('viewer_postcard_voice_bar')),
        findsOneWidget,
      );
      final playBtn = find.byKey(const Key('voice_note_play_btn'));
      expect(playBtn, findsOneWidget);

      await tester.tap(playBtn);
      await tester.pump(const Duration(milliseconds: 120));
      expect(ctx.fakeVoice.playCalls, 1);
      expect(
        VoiceNoteService.instance.playbackStateNotifier.value.isPlaying,
        isTrue,
      );

      await tester.tap(playBtn);
      await tester.pump(const Duration(milliseconds: 120));
      expect(ctx.fakeVoice.pauseCalls, 1);
      expect(
        VoiceNoteService.instance.playbackStateNotifier.value.isPlaying,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('删除录音全链路：播放态即刻停播 + 清理 Store 与 .m4a + 胶囊共享防误删 + 删后可重录', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final initialVoice = VoiceNoteAttachment(
        voiceFileName: 'vn_delete_target_01.m4a',
        durationMs: 11200,
        waveformBars: List<double>.filled(28, 0.62),
        recordedAtMs: 1747700000000,
        authorLabel: '林深',
        fileSizeBytes: 81920,
      );
      final ctx = await pumpPostcardBackViewer(
        tester,
        initialVoice: initialVoice,
      );

      expect(
        find.byKey(const Key('viewer_postcard_voice_bar')),
        findsOneWidget,
      );

      // 1) 先点击播放进入正在播放态
      await tester.tap(find.byKey(const Key('voice_note_play_btn')));
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        VoiceNoteService.instance.playbackStateNotifier.value.isPlaying,
        isTrue,
      );

      // 2) 正在播放态下点击删除按钮
      final deleteBtn = find.byKey(const Key('voice_note_delete_btn'));
      expect(deleteBtn, findsOneWidget);
      await tester.tap(deleteBtn);
      await tester.pump(const Duration(milliseconds: 180));

      // 断言：播放被立即停止 + Store 移除 + 底层 .m4a 被精准调用 deleteVoiceFile + UI 恢复纯净留白
      expect(
        VoiceNoteService.instance.playbackStateNotifier.value.isPlaying,
        isFalse,
      );
      expect(ctx.fakeVoice.stopPlaybackCalls, greaterThanOrEqualTo(1));
      expect(ctx.interactionStore.voiceNoteFor(ctx.photo.id), isNull);
      expect(ctx.interactionStore.hasVoiceNote(ctx.photo.id), isFalse);
      expect(ctx.fakeVoice.deletedFiles, contains('vn_delete_target_01.m4a'));
      expect(find.byKey(const Key('viewer_postcard_voice_bar')), findsNothing);
      expect(find.text('写下这一刻想告诉对方的话吧'), findsOneWidget);

      // 持久化复核：删除结果已落盘
      await ctx.interactionStore.flush();
      final afterDeleteStore = MemoryInteractionStore();
      addTearDown(afterDeleteStore.dispose);
      await afterDeleteStore.load();
      expect(afterDeleteStore.voiceNoteFor(ctx.photo.id), isNull);

      // 3) 删除后再次点击底部小按钮 -> 再次点击保存，验证可顺畅重新录存新语音
      final rebornVoice = VoiceNoteAttachment(
        voiceFileName: 'vn_reborn_voice_02.m4a',
        durationMs: 7400,
        waveformBars: List<double>.filled(28, 0.48),
        recordedAtMs: 1747700100000,
        authorLabel: '林深',
      );
      ctx.fakeVoice.nextSavedNote = rebornVoice;
      final toggleBtn = find.byKey(const Key('viewer_postcard_voice_toggle_btn'));
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsOneWidget,
      );
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 180));

      expect(
        ctx.interactionStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_reborn_voice_02.m4a',
      );
      expect(
        find.byKey(const Key('viewer_postcard_voice_bar')),
        findsOneWidget,
      );

      // 4) 时光胶囊共享同一语音文件名时：删除明信片留声绝不误删底层共享 .m4a
      final sharedVoice = VoiceNoteAttachment(
        voiceFileName: 'vn_shared_capsule_03.m4a',
        durationMs: 8800,
        waveformBars: List<double>.filled(28, 0.5),
        recordedAtMs: 1747700200000,
        authorLabel: '初夏',
      );
      await ctx.ritualsStore.createTimeCapsule(
        title: '伴信共享语音',
        body: '与照片共享同一段原声',
        unlockAt: DateTime(2028, 5, 20),
        voiceNote: sharedVoice,
        createdAt: DateTime(2025, 10, 5),
      );
      ctx.interactionStore.setVoiceNote(ctx.photo.id, sharedVoice);
      await tester.pump(const Duration(milliseconds: 150));
      ctx.fakeVoice.deletedFiles.clear();

      await tester.tap(find.byKey(const Key('voice_note_delete_btn')));
      await tester.pump(const Duration(milliseconds: 180));

      expect(ctx.interactionStore.voiceNoteFor(ctx.photo.id), isNull);
      expect(find.byKey(const Key('viewer_postcard_voice_bar')), findsNothing);
      expect(
        ctx.fakeVoice.deletedFiles,
        isNot(contains('vn_shared_capsule_03.m4a')),
        reason: '语音文件仍被时光胶囊引用时，删除明信片留声严禁误删底层 .m4a 文件',
      );

      // 5) 时光胶囊共享同一语音文件名时：重录替换也不得误删共享旧文件
      ctx.interactionStore.setVoiceNote(ctx.photo.id, sharedVoice);
      await tester.pump(const Duration(milliseconds: 150));
      ctx.fakeVoice.deletedFiles.clear();
      ctx.fakeVoice.nextSavedNote = VoiceNoteAttachment(
        voiceFileName: 'vn_replaced_after_share4.m4a',
        durationMs: 6500,
        waveformBars: List<double>.filled(28, 0.7),
        recordedAtMs: 1747700300000,
        authorLabel: '林深',
      );
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 180));

      expect(
        ctx.interactionStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_replaced_after_share4.m4a',
      );
      expect(
        ctx.fakeVoice.deletedFiles,
        isNot(contains('vn_shared_capsule_03.m4a')),
        reason: '重录替换时旧语音若仍被时光胶囊共享引用，严禁误删旧 .m4a 文件',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('边界路径：权限拒绝仍可写悄悄话 + 不足1秒提示自动消失 + 取消保原态 + 重录替换清理旧文件', (
      tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ctx = await pumpPostcardBackViewer(tester);
      final toggleBtn = find.byKey(const Key('viewer_postcard_voice_toggle_btn'));

      // 1) 拒授麦克风权限 -> 温和提示，且文字悄悄话输入与提交照常工作
      ctx.fakeVoice.permissionGranted = false;
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 140));
      expect(
        find.byKey(const Key('viewer_postcard_voice_notice')),
        findsOneWidget,
      );
      expect(find.textContaining('未开启麦克风权限'), findsOneWidget);
      expect(
        VoiceNoteService.instance.recordStateNotifier.value.isRecording,
        isFalse,
      );

      await tester.enterText(
        find.byKey(const Key('viewer_whisper_input')),
        '没有麦克风也要记下今晚的海风',
      );
      await tester.tap(find.byKey(const Key('viewer_whisper_submit_btn')));
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('没有麦克风也要记下今晚的海风'), findsOneWidget);
      expect(
        ctx.interactionStore.userWhispersFor(ctx.photo.id).map((w) => w.text),
        contains('没有麦克风也要记下今晚的海风'),
      );

      // 2) 允许权限 -> 录音不足 1 秒再点小按钮 -> 温和提示不保存，3 秒后自动消失
      ctx.fakeVoice.permissionGranted = true;
      ctx.fakeVoice.stopTooShort = true;
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 120));
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsOneWidget,
      );
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 160));

      expect(
        find.byKey(const Key('viewer_postcard_voice_notice')),
        findsOneWidget,
      );
      expect(find.text('录制满 1 秒即可留存'), findsOneWidget);
      expect(ctx.interactionStore.voiceNoteFor(ctx.photo.id), isNull);

      await tester.pump(const Duration(milliseconds: 3100));
      expect(
        find.byKey(const Key('viewer_postcard_voice_notice')),
        findsNothing,
      );

      // 3) 录音中点击取消 -> 不落盘、保持原状态（未录态仍留白）
      ctx.fakeVoice.stopTooShort = false;
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 120));
      final cancelBtn = find.byKey(const Key('viewer_postcard_voice_cancel_btn'));
      expect(cancelBtn, findsOneWidget);
      await tester.tap(cancelBtn);
      await tester.pump(const Duration(milliseconds: 140));

      expect(ctx.fakeVoice.cancelCalls, greaterThanOrEqualTo(1));
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsNothing,
      );
      expect(ctx.interactionStore.voiceNoteFor(ctx.photo.id), isNull);

      // 4) 先录存第一段语音 -> 点击播放条重录钮（统一走底部紧凑条）再点取消 -> 保留原语音
      ctx.fakeVoice.nextSavedNote = VoiceNoteAttachment(
        voiceFileName: 'vn_boundary_old_01.m4a',
        durationMs: 6200,
        waveformBars: List<double>.filled(28, 0.45),
        recordedAtMs: 1747700400000,
        authorLabel: '林深',
      );
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 180));
      expect(
        ctx.interactionStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_boundary_old_01.m4a',
      );

      await tester.tap(find.byKey(const Key('voice_note_rerecord_btn')));
      await tester.pump(const Duration(milliseconds: 140));
      expect(
        find.byKey(const Key('viewer_postcard_recording_strip')),
        findsOneWidget,
      );
      // 严禁同时出现第二个内联录音面板
      expect(find.byKey(const Key('voice_note_recording_panel')), findsNothing);

      await tester.tap(find.byKey(const Key('viewer_postcard_voice_cancel_btn')));
      await tester.pump(const Duration(milliseconds: 140));
      expect(
        ctx.interactionStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_boundary_old_01.m4a',
      );

      // 5) 已有语音时再点底部小按钮重录替换 -> 更新为新语音且精准清理旧文件
      ctx.fakeVoice.deletedFiles.clear();
      ctx.fakeVoice.nextSavedNote = VoiceNoteAttachment(
        voiceFileName: 'vn_boundary_new_02.m4a',
        durationMs: 8500,
        waveformBars: List<double>.filled(28, 0.72),
        recordedAtMs: 1747700500000,
        authorLabel: '林深',
      );
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.tap(toggleBtn);
      await tester.pump(const Duration(milliseconds: 180));

      expect(
        ctx.interactionStore.voiceNoteFor(ctx.photo.id)?.voiceFileName,
        'vn_boundary_new_02.m4a',
      );
      expect(
        ctx.fakeVoice.deletedFiles,
        contains('vn_boundary_old_01.m4a'),
        reason: '重录替换非共享旧语音时必须清理旧 .m4a 文件',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('V9.0-M4 MilestoneTimelineService 隐私隔离与全节点发现 + LoveMilestonesPage', () {
    test('严格排除回收站/暗室/未启封胶囊，准确发现影像序数/相伴天数/足迹城市/已启封胶囊/留声/百事满卷', () async {
      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      addTearDown(ritualsStore.dispose);

      // 构造 100 张公开照（跨 5 座离线可识别城市 + 含 1 张双人照 + 第 100 天与 1 周年 + 跨新年）
      // + 1 张拟进回收站照片 + 2 张伪装暗室路径照片
      final cities = const <String>['杭州', '大理', '成都', '厦门', '青岛'];
      final photos = <PhotoItem>[];
      // 相爱起始日：2024.05.20 -> 第 100 天约 2024.08.27，首个新年 2025.01.01，1 周年 2025.05.20
      final specialDates = <int, DateTime>{
        0: DateTime(2024, 5, 20, 10, 0), // 第 1 张
        1: DateTime(2024, 6, 1, 14, 0), // 第 1 张双人合照
        2: DateTime(2024, 8, 27, 16, 0), // 第 100 天
        3: DateTime(2025, 1, 1, 0, 10), // 首个新年
        4: DateTime(2025, 5, 20, 18, 0), // 1 周年
      };

      for (var i = 0; i < 100; i++) {
        final dt = specialDates[i] ?? DateTime(2024, 5, 21).add(Duration(days: i));
        photos.add(
          PhotoItem(
            id: 'ms_pub_$i',
            assetPath: '/data/user/0/app/files/user_photos/ms_pub_$i.jpg',
            timeLabel: '12:00',
            caption: '公开光影 #$i',
            aspectHint: 'portrait',
            dateLabel: LoveMilestoneNode.formatDateLabel(dt),
            location: i < 5 ? cities[i] : cities[i % 5],
            resolvedCity: i < 5 ? cities[i] : cities[i % 5],
            takenAtMs: dt.millisecondsSinceEpoch,
            faceCount: i == 1 ? 2 : 1,
          ),
        );
      }
      // 回收站照片（更早日期，若泄露会抢占 firstPhoto）
      photos.add(
        PhotoItem(
          id: 'ms_trashed_early',
          assetPath: '/data/user/0/app/files/user_photos/ms_trashed_early.jpg',
          timeLabel: '08:00',
          caption: '已删秘密',
          aspectHint: 'portrait',
          dateLabel: '2020.01.01',
          takenAtMs: DateTime(2020, 1, 1, 8, 0).millisecondsSinceEpoch,
        ),
      );
      // 暗室路径伪装照片（更早日期，若泄露会抢占 firstPhoto）
      photos.add(
        PhotoItem(
          id: 'ms_vault_secret_1',
          assetPath: '/data/user/0/app/files/private_vault/secret.wyv',
          timeLabel: '07:00',
          caption: '暗室绝密1',
          aspectHint: 'portrait',
          dateLabel: '2019.01.01',
          takenAtMs: DateTime(2019, 1, 1, 7, 0).millisecondsSinceEpoch,
        ),
      );
      photos.add(
        PhotoItem(
          id: 'ms_vault_secret_2',
          assetPath: '/data/user/0/app/files/vault_media/secret2.jpg',
          timeLabel: '07:30',
          caption: '暗室绝密2',
          aspectHint: 'portrait',
          dateLabel: '2019.01.02',
          takenAtMs: DateTime(2019, 1, 2, 7, 30).millisecondsSinceEpoch,
        ),
      );

      final album = AlbumModel(
        albumId: 'alb_milestones',
        title: '四季相册',
        date: '2024.05.20',
        subtitle: '',
        coupleLabel: '林深 · 初夏',
        coverPhotoId: 'ms_pub_0',
        closingLine: '',
        photos: photos,
      );

      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();
      await ritualsStore.load();

      libraryStore.addAnniversary(
        title: '在一起',
        date: '2024.05.20',
        isPrimary: true,
      );

      // 把 ms_trashed_early 移入回收站
      await libraryStore.softDeletePhotos(
        albumId: album.albumId,
        photoIds: const <String>['ms_trashed_early'],
      );

      // 给暗室/回收站挂更早语音（严禁泄露），给公开照 ms_pub_2 挂语音
      interactionStore.setVoiceNote(
        'ms_vault_secret_1',
        VoiceNoteAttachment(
          voiceFileName: 'vn_vault_leak_001.m4a',
          durationMs: 4000,
          waveformBars: List<double>.filled(28, 0.5),
          recordedAtMs: DateTime(2020, 1, 1).millisecondsSinceEpoch,
        ),
      );
      interactionStore.setVoiceNote(
        'ms_pub_2',
        VoiceNoteAttachment(
          voiceFileName: 'vn_public_ms_001.m4a',
          durationMs: 6500,
          waveformBars: List<double>.filled(28, 0.5),
          recordedAtMs: DateTime(2024, 8, 28).millisecondsSinceEpoch,
        ),
      );

      // 1 封未启封胶囊（更早，严禁泄露）+ 1 封已启封胶囊
      final sealedCap = await ritualsStore.createTimeCapsule(
        title: '未拆封保密信',
        body: '绝不提前剧透',
        unlockAt: DateTime(2028, 1, 1),
        createdAt: DateTime(2024, 6, 1),
      );
      final openedCap = await ritualsStore.createTimeCapsule(
        title: '已拆封的温柔信',
        body: '愿我们长长久久',
        unlockAt: DateTime(2024, 10, 1),
        createdAt: DateTime(2024, 9, 1),
      );
      await ritualsStore.openTimeCapsule(
        openedCap.id,
        now: DateTime(2024, 10, 2),
      );

      // 完成百事志第一卷全部 100 件
      for (var i = 0; i < LoveBucketCatalog.volume1.length; i++) {
        await ritualsStore.completeBucketItem(
          itemId: LoveBucketCatalog.volume1[i].id,
          completedAtMs: DateTime(2025, 4, 1).add(Duration(hours: i)).millisecondsSinceEpoch,
          completedDayKey: '2025-04-01',
        );
      }

      final nodes = MilestoneTimelineService.build(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        now: DateTime(2025, 6, 1),
      );

      final kinds = nodes.map((n) => n.kind).toSet();
      expect(kinds, contains(MilestoneKind.firstPhoto));
      expect(kinds, contains(MilestoneKind.photoCountMilestone));
      expect(kinds, contains(MilestoneKind.firstCouplePhoto));
      expect(kinds, contains(MilestoneKind.togetherDaysMilestone));
      expect(kinds, contains(MilestoneKind.anniversaryMoment));
      expect(kinds, contains(MilestoneKind.firstNewYear));
      expect(kinds, contains(MilestoneKind.firstFootprintCity));
      expect(kinds, contains(MilestoneKind.footprintCitiesMilestone));
      expect(kinds, contains(MilestoneKind.firstOpenedCapsule));
      expect(kinds, contains(MilestoneKind.firstVoiceNote));
      expect(kinds, contains(MilestoneKind.bucketVolume1Complete));

      // 严格隐私隔离校验：无回收站照、无暗室照、无未启封胶囊
      for (final node in nodes) {
        final pid = node.photoEntry?.photo.id;
        expect(pid, isNot('ms_trashed_early'));
        expect(pid, isNot('ms_vault_secret_1'));
        expect(pid, isNot('ms_vault_secret_2'));
        expect(node.capsule?.id, isNot(sealedCap.id));
        expect(node.title, isNot(contains('未拆封保密信')));
      }
      final firstPhotoNode = nodes.firstWhere(
        (n) => n.kind == MilestoneKind.firstPhoto,
      );
      expect(firstPhotoNode.photoEntry?.photo.id, 'ms_pub_0');

      final firstVoiceNode = nodes.firstWhere(
        (n) => n.kind == MilestoneKind.firstVoiceNote,
      );
      expect(firstVoiceNode.photoEntry?.photo.id, 'ms_pub_2');

      final firstCapNode = nodes.firstWhere(
        (n) => n.kind == MilestoneKind.firstOpenedCapsule,
      );
      expect(firstCapNode.capsule?.id, openedCap.id);
    });

    testWidgets('LoveMilestonesPage 空态与有节点态在 320x568 @1.5x 零溢出且支持正倒序切换', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      addTearDown(ritualsStore.dispose);

      await libraryStore.load();
      await interactionStore.load();
      await ritualsStore.load();

      try {
        // 1) 空态校验
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(1.5),
            ),
            child: MaterialApp(
              home: LoveMilestonesPage(
                libraryStore: libraryStore,
                interactionStore: interactionStore,
                ritualsStore: ritualsStore,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('milestones_empty_state')), findsOneWidget);

        // 2) 注入公开相册与已启封胶囊，验证纵轴卡片与正倒序切换零溢出
        libraryStore.createAlbum(
          title: '初夏海风',
          initialPhotos: <PhotoItem>[
            PhotoItem(
              id: 'ui_ms_1',
              assetPath: 'assets/photos/seaside_01.jpg',
              timeLabel: '10:00',
              caption: '第一帧',
              aspectHint: 'portrait',
              dateLabel: '2024.05.20',
              location: '杭州',
              resolvedCity: '杭州',
              faceCount: 2,
              takenAtMs: DateTime(2024, 5, 20, 10, 0).millisecondsSinceEpoch,
            ),
          ],
        );
        final cap = await ritualsStore.createTimeCapsule(
          title: '一封给未来的信',
          body: '慢慢相爱',
          unlockAt: DateTime(2025, 1, 1),
          createdAt: DateTime(2024, 6, 1),
        );
        await ritualsStore.openTimeCapsule(cap.id, now: DateTime(2025, 1, 2));

        await tester.pumpAndSettle();
        expect(find.byKey(const Key('milestones_empty_state')), findsNothing);
        expect(
          find.byKey(const Key('milestones_export_poster_btn')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('milestones_sort_toggle_btn')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('milestones_sort_toggle_btn')));
        await tester.pumpAndSettle();
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            'LoveMilestonesPage 在 320x568 @1.5x 不得溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });
}
