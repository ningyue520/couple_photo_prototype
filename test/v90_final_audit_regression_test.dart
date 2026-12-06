import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/rituals_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/models/wax_envelope_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/pages/footprint_and_annual_page.dart';
import 'package:couple_photo_prototype/pages/home/home_timeline_view.dart';
import 'package:couple_photo_prototype/pages/home/home_types.dart';
import 'package:couple_photo_prototype/pages/love_bucket_list_page.dart';
import 'package:couple_photo_prototype/pages/photo_viewer_page.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/pages/vault_home_page.dart';
import 'package:couple_photo_prototype/pages/wax_envelope_unseal_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/services/voice_note_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/silk_shader_canvas.dart';
import 'package:couple_photo_prototype/widgets/timeline_fast_scrubber.dart';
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
const MethodChannel _motionPlayerChannel = MethodChannel(
  'couple_photo_prototype/motion_player',
);
const MethodChannel _envelopeChannel = MethodChannel(
  'couple_photo_prototype/envelope',
);
const MethodChannel _vaultChannel = MethodChannel(
  VaultService.channelName,
);
const MethodChannel _voiceMethodChannel = MethodChannel(
  VoiceNoteService.methodChannelName,
);
const EventChannel _voiceEventChannel = EventChannel(
  VoiceNoteService.eventChannelName,
);

final Uint8List _kTinyPng = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

double _contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = math.max(la, lb);
  final lo = math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

AlbumModel _makeTestAlbum(String id, {int count = 4}) {
  final photos = <PhotoItem>[
    for (var i = 0; i < count; i++)
      PhotoItem(
        id: '${id}_p_$i',
        assetPath: 'assets/photos/seaside_0${(i % 4) + 1}.jpg',
        timeLabel: '${(9 + i % 12).toString().padLeft(2, '0')}:15',
        caption: '审核测试短句 #$i',
        aspectHint: i.isEven ? 'portrait' : 'landscape',
        dateLabel:
            '2025.${((i % 5) + 1).toString().padLeft(2, '0')}.${((i % 20) + 1).toString().padLeft(2, '0')}',
        location: i.isEven ? '大理古城' : '杭州西湖',
        resolvedCity: i.isEven ? '大理' : '杭州',
        takenAtMs: DateTime(
          2025,
          (i % 5) + 1,
          (i % 20) + 1,
          10,
          i % 60,
        ).millisecondsSinceEpoch,
        mediaType: i == 1 ? 'motion_photo' : 'still',
        motionVideoPath: i == 1 ? '/tmp/fake_live.mp4' : null,
      ),
  ];
  return AlbumModel(
    albumId: id,
    title: '红队验收画册 $id',
    date: '2025.05.20',
    subtitle: '阳光桌面极净记录',
    coupleLabel: '林深 · 初夏',
    coverPhotoId: photos.first.id,
    closingLine: '留存温柔光影',
    category: '旅行',
    photos: photos,
  );
}

class _DelayedVoiceDelegate implements VoiceNoteServiceDelegate {
  Completer<bool>? pendingPlayCompleter;
  int playCalls = 0;
  int stopCalls = 0;
  bool? lastPlayIsVault;
  String? lastPlayVaultId;
  String? lastPlayFileName;

  @override
  Future<bool> checkPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    required int maxDurationMs,
  }) async => (ok: true, errorCode: null);

  @override
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({required String authorLabel}) async =>
      (ok: false, note: null, errorCode: 'too_short');

  @override
  Future<void> cancelRecording() async {}

  @override
  Future<bool> play(
    VoiceNoteAttachment note, {
    required String targetKey,
    int? startPositionMs,
    bool isVault = false,
    String? vaultId,
  }) async {
    playCalls++;
    lastPlayIsVault = isVault;
    lastPlayVaultId = vaultId;
    lastPlayFileName = note.voiceFileName;
    final c = pendingPlayCompleter;
    if (c != null) {
      pendingPlayCompleter = null;
      return c.future;
    }
    return true;
  }

  @override
  Future<void> pause() async {}

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<void> stopPlayback() async {
    stopCalls++;
  }

  @override
  Future<bool> deleteVoiceFile(String voiceFileName) async => true;

  @override
  Future<int> pruneOrphanVoiceFiles(Set<String> referencedFileNames) async => 0;
}

class _PostcardVoiceAuditDelegate implements VoiceNoteServiceDelegate {
  bool permissionGranted = true;
  bool stopTooShort = false;
  VoiceNoteAttachment? nextSavedNote;
  int playCalls = 0;
  int stopCalls = 0;
  final List<String> deletedFiles = <String>[];

  @override
  Future<bool> checkPermission() async => permissionGranted;

  @override
  Future<bool> requestPermission() async => permissionGranted;

  @override
  Future<({bool ok, String? errorCode})> startRecording({
    required String targetKey,
    required int maxDurationMs,
  }) async => (ok: true, errorCode: null);

  @override
  Future<({bool ok, VoiceNoteAttachment? note, String? errorCode})>
  stopRecording({required String authorLabel}) async {
    if (stopTooShort) {
      return (ok: false, note: null, errorCode: 'too_short');
    }
    return (
      ok: true,
      note:
          nextSavedNote ??
          VoiceNoteAttachment(
            voiceFileName: 'vn_audit_vp_001.m4a',
            durationMs: 8200,
            waveformBars: List<double>.filled(28, 0.52),
            recordedAtMs: 1747700000000,
            authorLabel: authorLabel,
            fileSizeBytes: 64000,
          ),
      errorCode: null,
    );
  }

  @override
  Future<void> cancelRecording() async {}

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
  Future<void> pause() async {}

  @override
  Future<void> seek(int positionMs) async {}

  @override
  Future<void> stopPlayback() async {
    stopCalls++;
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
      if (call.method == 'requestPinWidget') {
        return <String, dynamic>{'supported': true, 'requested': true};
      }
      return true;
    });
    messenger.setMockMethodCallHandler(_motionPlayerChannel, (_) async => null);
  });

  tearDown(() {
    VoiceNoteService.instance.resetForTesting();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, null);
    messenger.setMockMethodCallHandler(_motionPlayerChannel, null);
    messenger.setMockMethodCallHandler(_envelopeChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockMethodCallHandler(_voiceMethodChannel, null);
    messenger.setMockStreamHandler(_voiceEventChannel, null);
    GlassToast.dismiss();
  });

  group('1. AlbumLibraryStore 不可变缓存引用与 5 处封面变更自动复位构图', () {
    test('allPhotoEntries 连续调用返回 identical 不可变引用，5 处封面变更全部复位裁切', () async {
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);

      final a1 = _makeTestAlbum('alb_cover_reset', count: 6);
      final a2 = _makeTestAlbum('alb_target_dest', count: 2);
      await store.load(initialSeedAlbum: a1);
      store.createAlbum(title: a2.title, initialPhotos: a2.photos);
      final destId = store.albums.firstWhere((a) => a.title == a2.title).albumId;

      // 1) allPhotoEntries 不可变缓存引用
      final ref1 = store.allPhotoEntries();
      final ref2 = store.allPhotoEntries();
      expect(identical(ref1, ref2), isTrue);
      expect(identical(ref1, store.orderedPhotoEntries), isTrue);
      expect(() => ref1.clear(), throwsUnsupportedError);

      void applyCropAndAssertCustom(String albumId) {
        store.updateAlbumCoverCrop(
          albumId,
          alignmentX: 0.42,
          alignmentY: -0.35,
          scale: 1.75,
        );
        final alb = store.albumById(albumId)!;
        expect(alb.hasCustomCoverCrop, isTrue);
        expect(alb.coverScale, closeTo(1.75, 0.001));
      }

      void expectCropReset(String albumId, String scene) {
        final alb = store.albumById(albumId)!;
        expect(alb.coverAlignmentX, 0.0, reason: '$scene 必须复位 coverAlignmentX');
        expect(alb.coverAlignmentY, 0.0, reason: '$scene 必须复位 coverAlignmentY');
        expect(alb.coverScale, 1.0, reason: '$scene 必须复位 coverScale');
        expect(alb.hasCustomCoverCrop, isFalse, reason: '$scene 必须清除自定义裁切');
      }

      // (1) updateAlbum 换封面
      applyCropAndAssertCustom(a1.albumId);
      final currentCover1 = store.albumById(a1.albumId)!.coverPhotoId;
      final nextCover = store
          .albumById(a1.albumId)!
          .photos
          .firstWhere((p) => p.id != currentCover1);
      store.updateAlbum(albumId: a1.albumId, coverPhotoId: nextCover.id);
      expectCropReset(a1.albumId, 'updateAlbum 换封面');

      // (2) movePhotos 移走当前封面照
      applyCropAndAssertCustom(a1.albumId);
      final coverBeforeMove = store.albumById(a1.albumId)!.coverPhotoId;
      store.movePhotos(
        fromAlbumId: a1.albumId,
        toAlbumId: destId,
        photoIds: <String>[coverBeforeMove],
      );
      expectCropReset(a1.albumId, 'movePhotos 移走封面');

      // (3) softDeletePhotos 软删当前封面照
      applyCropAndAssertCustom(a1.albumId);
      final coverBeforeSoftDel = store.albumById(a1.albumId)!.coverPhotoId;
      await store.softDeletePhotos(
        albumId: a1.albumId,
        photoIds: <String>[coverBeforeSoftDel],
      );
      expectCropReset(a1.albumId, 'softDeletePhotos 软删封面');

      // (4) deletePhotos 硬删当前封面照
      applyCropAndAssertCustom(a1.albumId);
      final coverBeforeHardDel = store.albumById(a1.albumId)!.coverPhotoId;
      await store.deletePhotos(
        albumId: a1.albumId,
        photoIds: <String>[coverBeforeHardDel],
      );
      expectCropReset(a1.albumId, 'deletePhotos 硬删封面');

      // (5) removePhotosForVaultTransfer 移入暗室移除当前封面照
      applyCropAndAssertCustom(a1.albumId);
      final coverBeforeVault = store.albumById(a1.albumId)!.coverPhotoId;
      await store.removePhotosForVaultTransfer(
        a1.albumId,
        <String>[coverBeforeVault],
        transferOpId: 'op_vault_cover_reset',
      );
      expectCropReset(a1.albumId, 'removePhotosForVaultTransfer 移入暗室封面');
    });
  });

  group('2. VoiceNoteService record_cancelled 解除锁死与过期异步 play 防回写', () {
    test('收到原生 record_cancelled 立即恢复 idle 不阻塞后续 play，且过期异步 play 不反向写回', () async {
      MockStreamHandlerEventSink? eventSink;
      var nativeStopCount = 0;
      var nativePlayCount = 0;

      messenger.setMockStreamHandler(
        _voiceEventChannel,
        MockStreamHandler.inline(
          onListen: (_, sink) => eventSink = sink,
          onCancel: (_) => eventSink = null,
        ),
      );
      messenger.setMockMethodCallHandler(_voiceMethodChannel, (call) async {
        switch (call.method) {
          case 'startRecording':
            return <String, dynamic>{'ok': true};
          case 'play':
            nativePlayCount++;
            return <String, dynamic>{'ok': true};
          case 'stop':
            nativeStopCount++;
            return true;
          default:
            return true;
        }
      });

      final service = VoiceNoteService.instance;
      final startRes = await service.startRecording(targetKey: 'photo:cancel_1');
      expect(startRes.ok, isTrue);
      expect(service.recordStateNotifier.value.isRecording, isTrue);

      // 模拟原生退后台/失焦推送 record_cancelled
      expect(eventSink, isNotNull);
      eventSink!.success(<String, dynamic>{
        'type': 'record_cancelled',
        'errorCode': 'audio_focus_lost',
      });
      await Future<void>.delayed(Duration.zero);

      expect(service.recordStateNotifier.value.isRecording, isFalse);

      // 后续 play() 不被卡死
      final note1 = VoiceNoteAttachment(
        voiceFileName: 'vn_cancel_after_01.m4a',
        durationMs: 6000,
        waveformBars: List<double>.filled(28, 0.5),
        recordedAtMs: 1747700000000,
      );
      expect(await service.play(note1, targetKey: 'photo:cancel_1'), isTrue);
      expect(nativePlayCount, 1);
      expect(service.playbackStateNotifier.value.isPlaying, isTrue);

      // 过期异步 play 防回写：用可控延迟 delegate 测试
      service.resetForTesting();
      final delayed = _DelayedVoiceDelegate();
      service.testDelegate = delayed;
      final staleCompleter = Completer<bool>();
      delayed.pendingPlayCompleter = staleCompleter;

      final firstPlayFuture = service.play(note1, targetKey: 'photo:stale_1');
      // 尚未返回即调用 stopPlayback() 使首次 play 过期
      await service.stopPlayback();
      expect(service.playbackStateNotifier.value, VoicePlaybackState.idle);

      // 延迟让过期 play 返回 true -> 绝不能反向把状态写回 isPlaying=true，且应补调 stopPlayback
      staleCompleter.complete(true);
      final firstPlayResult = await firstPlayFuture;
      expect(firstPlayResult, isFalse);
      expect(service.playbackStateNotifier.value.isPlaying, isFalse);
      expect(delayed.stopCalls, greaterThanOrEqualTo(2));
      expect(nativeStopCount, greaterThanOrEqualTo(0));
    });
  });

  group('3. WaxEnvelopeCommitResult 解析 importedVoiceFiles 与公开拆封保留 voiceNotes', () {
    testWidgets('commitEnvelopeImport 透传 importedVoiceFiles 并重映射改名后语音入库', (
      tester,
    ) async {
      final commitParsed = WaxEnvelopeCommitResult.fromRaw(<String, dynamic>{
        'status': 'ok',
        'packageType': 'single_album_delta',
        'importedVoiceFiles': <String, String>{
          'vn_origin_0001.m4a': 'vn_renamed_0001.m4a',
        },
      });
      expect(commitParsed.isOk, isTrue);
      expect(
        commitParsed.importedVoiceFiles['vn_origin_0001.m4a'],
        'vn_renamed_0001.m4a',
      );

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      addTearDown(ritualsStore.dispose);
      await libraryStore.load();
      await interactionStore.load();
      await ritualsStore.load();

      final remoteAlbum = AlbumModel(
        albumId: 'remote_alb_voice',
        title: '带留声的火漆画册',
        date: '2026.05.20',
        subtitle: '寄给你的声音',
        coupleLabel: '林深 · 初夏',
        coverPhotoId: 'remote_p_v1',
        closingLine: '完',
        photos: const <PhotoItem>[
          PhotoItem(
            id: 'remote_p_v1',
            assetPath: '/remote/p_v1.jpg',
            timeLabel: '18:00',
            dateLabel: '2026.05.20',
            caption: '海边留声',
            aspectHint: 'portrait',
            sha256: 'sha_voice_env_001',
          ),
        ],
      );

      messenger.setMockMethodCallHandler(_envelopeChannel, (call) async {
        switch (call.method) {
          case 'inspectEnvelope':
            return <String, dynamic>{
              'status': 'ready',
              'sessionId': 'sess_voice_1',
              'packageType': 'single_album_delta',
              'encrypted': false,
              'albumTitle': '带留声的火漆画册',
              'photoCount': 1,
              'motionCount': 0,
              'whisperCount': 0,
              'hasBgm': false,
              'estimatedBytes': 524288,
              'coverMeta': <String, dynamic>{
                'senderLabel': '初夏',
                'greeting': '听听海风',
              },
            };
          case 'commitEnvelopeImport':
            return <String, dynamic>{
              'status': 'ok',
              'packageType': 'single_album_delta',
              'importedPhotoFiles': <String, String>{
                '/remote/p_v1.jpg': '/data/user_photos/local_p_v1.jpg',
              },
              'importedMotionFiles': <String, String>{},
              'importedVoiceFiles': <String, String>{
                'vn_origin_0001.m4a': 'vn_renamed_0001.m4a',
              },
              'albumPayloadJson': jsonEncode(remoteAlbum.toJson()),
              'whispersJson': jsonEncode(<String, dynamic>{
                'hearts': <String, int>{'remote_p_v1': 1},
                'whispers': <String, dynamic>{},
                'voiceNotes': <String, dynamic>{
                  'remote_p_v1': <String, dynamic>{
                    'voiceFileName': 'vn_origin_0001.m4a',
                    'durationMs': 8400,
                    'waveformBars': List<double>.filled(28, 0.5),
                    'recordedAtMs': 1747700000000,
                    'authorLabel': '初夏',
                  },
                },
              }),
              'skippedDuplicateCount': 0,
            };
          case 'cancelEnvelopeSession':
            return <String, dynamic>{'ok': true};
          default:
            return null;
        }
      });

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: WaxEnvelopeUnsealPage(
            theme: theme,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            ritualsStore: ritualsStore,
            initialUri: 'content://test/voice.withyou-album',
          ),
        ),
      );
      await tester.pumpAndSettle();

      final commitBtn = find.byKey(const Key('wax_unseal_commit_album_btn'));
      expect(commitBtn, findsOneWidget);
      await tester.ensureVisible(commitBtn);
      await tester.pumpAndSettle();
      await tester.tap(commitBtn);
      await tester.pumpAndSettle();

      // 验证拆封后语音已按新 photoId 重映射并校正为重命名后的 voiceFileName
      final importedAlbum = libraryStore.albums.firstWhere(
        (a) => a.title == '带留声的火漆画册',
      );
      final newPhotoId = importedAlbum.photos.single.id;
      final restoredVoice = interactionStore.voiceNoteFor(newPhotoId);
      expect(restoredVoice, isNotNull);
      expect(restoredVoice!.voiceFileName, 'vn_renamed_0001.m4a');
      expect(restoredVoice.durationMs, 8400);
      expect(tester.takeException(), isNull);
    });
  });

  group('4. HomeTimelineView 按月快切零控制器崩溃与 TimelineFastScrubber 直达底部', () {
    testWidgets('按月连切筛选 + 220ms 内快切按日↔按月零崩溃，且滑块拖底直达 maxScrollExtent', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final interactionStore = MemoryInteractionStore();
      addTearDown(interactionStore.dispose);
      await interactionStore.load();

      final album = _makeTestAlbum('alb_fast_switch', count: 30);
      final allEntries = album.photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);
      final hidden = ValueNotifier<String?>(null);
      addTearDown(hidden.dispose);
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.graphiteSlate,
        ambientTintEnabled: false,
      );

      var filter = TimelineFilter.all;
      var columns = 3;
      late StateSetter outerSetState;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                outerSetState = setState;
                return HomeTimelineView(
                  theme: theme,
                  interactionStore: interactionStore,
                  filteredEntries: allEntries,
                  entriesForFilter: (f) =>
                      f == TimelineFilter.all ? allEntries : allEntries.take(6).toList(),
                  gridColumns: columns,
                  timelineFilter: filter,
                  isSelecting: false,
                  selectedCompositeKeys: const <String>{},
                  hiddenSourcePhotoId: hidden,
                  safeBottom: 0,
                  compositeKeyFor: (e) => '${e.album.albumId}::${e.photo.id}',
                  onGridColumnsChanged: (c) => setState(() => columns = c),
                  onToggleSelecting: () {},
                  onFilterChanged: (f) => setState(() => filter = f),
                  onEmptyActionTap: () {},
                  onToggleSelectEntry: (_, _) {},
                  onStartSelectEntry: (_) {},
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 切到按月 -> 在 220ms 过渡窗口内疯狂切换筛选并反复按日↔按月快切
      await tester.tap(find.byKey(const Key('timeline_zoom_month')));
      await tester.pump(const Duration(milliseconds: 60));
      outerSetState(() => filter = TimelineFilter.hearts);
      await tester.pump(const Duration(milliseconds: 50));
      outerSetState(() => filter = TimelineFilter.whispers);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byKey(const Key('timeline_zoom_day')));
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byKey(const Key('timeline_zoom_month')));
      await tester.pump(const Duration(milliseconds: 60));
      outerSetState(() => filter = TimelineFilter.all);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tap(find.byKey(const Key('timeline_zoom_day')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // 独立验证 TimelineFastScrubber 拖到底部直达 maxScrollExtent
      final scrollCtrl = ScrollController();
      addTearDown(scrollCtrl.dispose);
      final stops = const <TimelineScrubberStop>[
        TimelineScrubberStop(
          monthKey: '2025.05',
          displayLabel: '2025 · 05',
          estimatedOffset: 0,
          fraction: 0.0,
        ),
        TimelineScrubberStop(
          monthKey: '2025.03',
          displayLabel: '2025 · 03',
          estimatedOffset: 800,
          fraction: 0.5,
        ),
        TimelineScrubberStop(
          monthKey: '2025.01',
          displayLabel: '2025 · 01',
          estimatedOffset: 1600,
          fraction: 1.0,
        ),
      ];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                ListView.builder(
                  controller: scrollCtrl,
                  itemCount: 40,
                  itemBuilder: (_, i) => SizedBox(
                    height: 80,
                    child: Center(child: Text('item_$i')),
                  ),
                ),
                TimelineFastScrubber(
                  theme: theme,
                  scrollController: scrollCtrl,
                  stops: stops,
                  totalPhotoCount: 40,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      // 先滚动唤出滑块，再一拖到底
      scrollCtrl.jumpTo(120);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));

      final handle = find.byKey(const Key('timeline_fast_scrubber_handle'));
      final start = tester.getCenter(handle);
      final gesture = await tester.startGesture(start);
      await gesture.moveTo(Offset(start.dx, 820));
      await tester.pump();
      await gesture.up();
      await tester.pump();

      expect(
        scrollCtrl.position.pixels,
        closeTo(scrollCtrl.position.maxScrollExtent, 2.0),
        reason: '滑块拖至底部必须连续直达 maxScrollExtent，不得卡在估算偏移阶梯处',
      );
      await tester.pump(const Duration(milliseconds: 1600));
      expect(tester.takeException(), isNull);
    });
  });

  group('5. AlbumPage 吸顶轻栏（精选+动态+按天分章+DAY）在 320x568@1.5x 与 360x780@1.35x 零溢出', () {
    testWidgets('双行吸顶轻栏在双极端视口零溢出且核心按钮可点选不被压碎', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);

      final album = _makeTestAlbum('alb_pinned_bar', count: 6).copyWith(
        chapterByDayEnabled: true,
      );
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();
      interactionStore.addHeart(album.photos.first.id);

      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      try {
        for (final vp in const <(Size, double)>[
          (Size(320, 568), 1.5),
          (Size(360, 780), 1.35),
        ]) {
          tester.view.physicalSize = vp.$1;
          tester.view.devicePixelRatio = 1.0;

          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: vp.$1,
                textScaler: TextScaler.linear(vp.$2),
              ),
              child: MaterialApp(
                home: AlbumPage(
                  albumId: album.albumId,
                  libraryStore: libraryStore,
                  interactionStore: interactionStore,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (final key in const <Key>[
            Key('album_filter_all'),
            Key('album_filter_featured'),
            Key('album_chapter_toggle'),
            Key('album_chapter_toc_btn'),
          ]) {
            final finder = find.byKey(key);
            expect(finder, findsOneWidget);
            expect(
              tester.getSize(finder).height,
              greaterThanOrEqualTo(24.0),
              reason: '$key 在 ${vp.$1} @${vp.$2}x 下高度不得压成蚂蚁字',
            );
          }
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(seconds: 2));
        }
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            'AlbumPage 吸顶轻栏严禁溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });

  group('6. PhotoViewerPage 昼夜入夜/石墨深灰不爆闪奶白 + 背面不被返回键压盖', () {
    testWidgets('跟随系统暗色与石墨深灰看图背景保持深色，320x568 背面内容安全避让返回键', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);

      final album = _makeTestAlbum('alb_viewer_dark', count: 2);
      await libraryStore.load(initialSeedAlbum: album);
      await interactionStore.load();

      // 设为跟随系统且系统暗色，夜间主题石墨深灰
      libraryStore.setDayThemeId(GalleryThemeId.warmPaper);
      libraryStore.setNightThemeId(GalleryThemeId.graphiteSlate);
      libraryStore.setThemeScheduleMode(ThemeScheduleMode.system);
      libraryStore.updatePlatformBrightness(Brightness.dark);
      expect(libraryStore.effectiveGalleryTheme(), GalleryThemeId.graphiteSlate);

      final entries = <LibraryPhotoEntry>[
        LibraryPhotoEntry(album: album, photo: album.photos.first),
      ];
      final thumbs = <String, ImageProvider>{
        album.photos.first.id: MemoryImage(_kTinyPng),
      };

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            padding: EdgeInsets.only(top: 24, bottom: 16),
          ),
          child: MaterialApp(
            home: PhotoViewerPage(
              entries: entries,
              initialIndex: 0,
              interactionStore: interactionStore,
              libraryStore: libraryStore,
              thumbnailProviders: thumbs,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final bgCanvas = tester.widget<SilkShaderCanvas>(
        find.byType(SilkShaderCanvas).first,
      );
      final bgTheme = bgCanvas.theme!;
      expect(bgTheme.pack.id, GalleryThemeId.graphiteSlate);
      expect(
        bgTheme.canvasBase.computeLuminance(),
        lessThan(0.12),
        reason: '跟随系统暗色 + 石墨深灰下看图背景必须保持深色，严禁爆闪奶白',
      );
      expect(
        bgTheme.canvasBase,
        GalleryThemePack.graphiteSlate.canvasBase,
      );
      final annotated = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
        find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first,
      );
      expect(
        annotated.value.systemNavigationBarColor,
        GalleryThemePack.graphiteSlate.canvasBase,
      );

      // 翻面至明信片背面，核验未录态恢复极净留白（无中央大胶囊）、底栏小按钮就位且内容避让顶部返回键
      await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));

      expect(find.byKey(const Key('viewer_postcard_voice_bar')), findsNothing);
      expect(find.text('录一段留声（最长 60 秒）'), findsNothing);
      expect(
        find.byKey(const Key('viewer_postcard_voice_toggle_btn')),
        findsOneWidget,
      );
      final locationTitle = find.text(album.photos.first.location);
      expect(locationTitle, findsOneWidget);
      expect(
        tester.getTopLeft(locationTitle).dy,
        greaterThanOrEqualTo(60.0),
        reason: '背面地点标题不得被顶部返回键压盖',
      );
      final emptyHint = find.text('写下这一刻想告诉对方的话吧');
      expect(emptyHint, findsOneWidget);
      expect(
        tester.getTopLeft(emptyHint).dy,
        greaterThanOrEqualTo(60.0),
        reason: '背面空态留白文案不得被顶部返回键压盖',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '明信片底部一键留声四态（未录/提示/录音/已录播放）在 320x568@1.5x 与 360x780@1.35x 及浅色+石墨深灰 0 溢出',
      (tester) async {
        final errors = <FlutterErrorDetails>[];
        final prevOnError = FlutterError.onError;
        FlutterError.onError = (details) => errors.add(details);

        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fakeVoice = _PostcardVoiceAuditDelegate();
        VoiceNoteService.instance.testDelegate = fakeVoice;

        final libraryStore = AlbumLibraryStore();
        final interactionStore = MemoryInteractionStore();
        final ritualsStore = RitualsStore();
        addTearDown(libraryStore.dispose);
        addTearDown(interactionStore.dispose);
        addTearDown(ritualsStore.dispose);

        final album = _makeTestAlbum('alb_postcard_vp', count: 1);
        await libraryStore.load(initialSeedAlbum: album);
        await interactionStore.load();
        await ritualsStore.load();

        final photo = album.photos.first;
        final entries = <LibraryPhotoEntry>[
          LibraryPhotoEntry(album: album, photo: photo),
        ];
        final thumbs = <String, ImageProvider>{
          photo.id: MemoryImage(_kTinyPng),
        };

        try {
          for (final themeId in const <GalleryThemeId>[
            GalleryThemeId.warmPaper,
            GalleryThemeId.graphiteSlate,
          ]) {
            libraryStore.setThemeScheduleMode(ThemeScheduleMode.manual);
            libraryStore.setGalleryTheme(themeId);

            for (final vp in const <(Size, double)>[
              (Size(320, 568), 1.5),
              (Size(360, 780), 1.35),
            ]) {
              VoiceNoteService.instance.resetForTesting();
              VoiceNoteService.instance.testDelegate = fakeVoice;
              fakeVoice.permissionGranted = true;
              fakeVoice.stopTooShort = false;
              interactionStore.removeVoiceNote(
                photo.id,
                deleteFileIfUnreferenced: false,
              );

              tester.view.physicalSize = vp.$1;
              tester.view.devicePixelRatio = 1.0;

              await tester.pumpWidget(
                MediaQuery(
                  key: ValueKey<String>(
                    'pv_voice_media_${themeId.name}_${vp.$1.width}',
                  ),
                  data: MediaQueryData(
                    size: vp.$1,
                    textScaler: TextScaler.linear(vp.$2),
                    disableAnimations: true,
                  ),
                  child: MaterialApp(
                    key: ValueKey<String>(
                      'pv_voice_app_${themeId.name}_${vp.$1.width}',
                    ),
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

              // 翻到背面明信片
              await tester.tap(find.bySemanticsLabel('上滑翻面查看悄悄话'));
              await tester.pump();
              await tester.pump(const Duration(milliseconds: 420));

              final toggleBtn = find.byKey(
                const Key('viewer_postcard_voice_toggle_btn'),
              );

              // 1) 未录态
              expect(
                find.byKey(const Key('viewer_postcard_voice_bar')),
                findsNothing,
              );
              expect(toggleBtn, findsOneWidget);

              // 2) 提示态（权限拒绝）
              fakeVoice.permissionGranted = false;
              await tester.tap(toggleBtn);
              await tester.pump(const Duration(milliseconds: 120));
              expect(
                find.byKey(const Key('viewer_postcard_voice_notice')),
                findsOneWidget,
              );

              // 3) 录音态 + 不足 1 秒提示态
              fakeVoice.permissionGranted = true;
              fakeVoice.stopTooShort = true;
              await tester.tap(toggleBtn);
              await tester.pump(const Duration(milliseconds: 120));
              expect(
                find.byKey(const Key('viewer_postcard_recording_strip')),
                findsOneWidget,
              );

              await tester.tap(toggleBtn);
              await tester.pump(const Duration(milliseconds: 140));
              expect(
                find.byKey(const Key('viewer_postcard_voice_notice')),
                findsOneWidget,
              );
              expect(find.text('录制满 1 秒即可留存'), findsOneWidget);

              // 4) 录音保存 -> 已录播放态（含点击播放 + 删除回未录态）
              fakeVoice.stopTooShort = false;
              fakeVoice.nextSavedNote = VoiceNoteAttachment(
                voiceFileName:
                    'vn_vp_${themeId.index}_${vp.$1.width.toInt()}.m4a',
                durationMs: 9100,
                waveformBars: List<double>.filled(28, 0.58),
                recordedAtMs: 1747700000000,
                authorLabel: '林深',
              );
              await tester.tap(toggleBtn);
              await tester.pump(const Duration(milliseconds: 120));
              expect(
                find.byKey(const Key('viewer_postcard_recording_strip')),
                findsOneWidget,
              );
              await tester.tap(toggleBtn);
              await tester.pump(const Duration(milliseconds: 180));

              expect(
                find.byKey(const Key('viewer_postcard_voice_bar')),
                findsOneWidget,
              );
              await tester.tap(find.byKey(const Key('voice_note_play_btn')));
              await tester.pump(const Duration(milliseconds: 120));

              await tester.tap(find.byKey(const Key('voice_note_delete_btn')));
              await tester.pump(const Duration(milliseconds: 180));
              expect(
                find.byKey(const Key('viewer_postcard_voice_bar')),
                findsNothing,
              );

              await tester.pumpWidget(const SizedBox.shrink());
              await tester.pump(const Duration(milliseconds: 100));
            }
          }
        } finally {
          FlutterError.onError = prevOnError;
        }

        expect(tester.takeException(), isNull);
        expect(
          errors,
          isEmpty,
          reason:
              '明信片底部留声四态在 320x568@1.5x 与 360x780@1.35x 及浅色/石墨深灰下严禁任何溢出或 FlutterError: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
        );
      },
    );
  });

  group('7. VaultHomePage 暗室看图器展示并播放暗室密文留声（仅有留声无文字）', () {
    testWidgets('仅有留声无文字悄悄话的暗室项在看图底栏与私密留声抽屉均可直接播放密文语音', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final fakeVoice = _DelayedVoiceDelegate();
      VoiceNoteService.instance.testDelegate = fakeVoice;

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      await libraryStore.load();
      await interactionStore.load();

      const vaultItem = VaultPhotoItem(
        id: 'vault_voice_only_1',
        vaultFileName: 'vault_voice_only_1.wyvm',
        originalAlbumId: 'alb_src',
        originalAlbumTitle: '旧日私藏',
        caption: '只有留声没有文字悄悄话',
        takenDate: '2025.05.20',
        location: '暗房',
        aspectHint: 'portrait',
        addedAt: 1747700000000,
      );
      final vaultVoice = VoiceNoteAttachment(
        voiceFileName: 'vn_vault_secret01.m4a',
        durationMs: 9200,
        waveformBars: List<double>.filled(28, 0.5),
        recordedAtMs: 1747700000000,
        authorLabel: '林深',
      );

      final vaultStateJson = jsonEncode(<String, dynamic>{
        'version': 1,
        'items': <Map<String, dynamic>>[vaultItem.toJson()],
        'voiceNotes': <String, dynamic>{
          vaultItem.id: vaultVoice.toJson(),
        },
      });

      const unlockedStatus = VaultStatus(
        initialized: true,
        unlocked: true,
        mode: VaultMode.primary,
      );
      messenger.setMockMethodCallHandler(_vaultChannel, (call) async {
        switch (call.method) {
          case 'getVaultStatus':
            return unlockedStatus.toMap();
          case 'readVaultState':
            return vaultStateJson;
          case 'readTransferJournals':
            return <Map<String, dynamic>>[];
          case 'readDecryptedThumb':
          case 'readDecryptedMedia':
            return _kTinyPng;
          case 'setScreenSecure':
            return unlockedStatus.toMap();
          default:
            return true;
        }
      });

      final vaultStore = VaultStore();
      addTearDown(vaultStore.dispose);
      await vaultStore.refreshStatus();
      expect(vaultStore.isUnlocked, isTrue);
      expect(vaultStore.items, hasLength(1));
      expect(vaultStore.voiceNoteFor(vaultItem.id), equals(vaultVoice));

      await tester.pumpWidget(
        MaterialApp(
          home: VaultHomePage(
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            vaultStore: vaultStore,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // 验证网格项出现留声微标，并精准点击网格项打开 _VaultPhotoViewerPage
      expect(
        find.byKey(Key('vault_grid_voice_badge_${vaultItem.id}')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(Key('vault_grid_item_${vaultItem.id}')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      // 1) 看图页底部直接露出暗室留声播放条，点击播放必须透传 isVault=true & vaultId
      final viewerBar = find.byKey(const Key('vault_viewer_voice_bar'));
      expect(viewerBar, findsOneWidget);
      final playBtn = find.descendant(
        of: viewerBar,
        matching: find.byKey(const Key('voice_note_play_btn')),
      );
      await tester.tap(playBtn);
      await tester.pump(const Duration(milliseconds: 100));
      expect(fakeVoice.playCalls, 1);
      expect(fakeVoice.lastPlayIsVault, isTrue);
      expect(fakeVoice.lastPlayVaultId, vaultItem.id);
      expect(fakeVoice.lastPlayFileName, vaultVoice.voiceFileName);

      // 2) 仅有留声、0 文字悄悄话时，底部也应露出悄悄话/留声入口钮，点击打开抽屉可见 vault_whispers_voice_bar
      final whispersBtn = find.byKey(const Key('vault_viewer_whispers_btn'));
      expect(whispersBtn, findsOneWidget);
      await tester.tap(whispersBtn);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const Key('vault_whispers_voice_bar')), findsOneWidget);

      expect(tester.takeException(), isNull);
    });
  });

  group('8. 三大重点页面极端双视口（320x568@1.5x 与 360x780@1.35x）零溢出全检', () {
    testWidgets('WidgetStudioSheet(4x2防偷窥) + LoveBucketListPage + FootprintAndAnnualPage 零溢出', (
      tester,
    ) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) => errors.add(details);

      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final libraryStore = AlbumLibraryStore();
      final interactionStore = MemoryInteractionStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(interactionStore.dispose);
      addTearDown(ritualsStore.dispose);

      // 造 25 张跨城市带大心数的公开照让年度统计出现高数值
      final bigAlbum = _makeTestAlbum('alb_annual_big', count: 12);
      await libraryStore.load(initialSeedAlbum: bigAlbum);
      await interactionStore.load();
      await ritualsStore.load();
      libraryStore.addAnniversary(
        title: '在一起',
        date: '2022.05.20',
        isPrimary: true,
      );
      await ritualsStore.updateWidgetPreference(
        const WidgetPreference(privacyTextOnly: true, showTogetherDays: true),
        libraryStore: libraryStore,
      );
      // 模拟百事志现场打卡 + 今日打卡徽章状态
      await ritualsStore.completeBucketItem(
        itemId: LoveBucketCatalog.volume1.first.id,
        isLiveOnSite: true,
        note: '海风现场见证',
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.graphiteSlate,
        ambientTintEnabled: false,
      );

      try {
        for (final vp in const <(Size, double)>[
          (Size(320, 568), 1.5),
          (Size(360, 780), 1.35),
        ]) {
          tester.view.physicalSize = vp.$1;
          tester.view.devicePixelRatio = 1.0;

          // A) WidgetStudioSheet（4x2 防偷窥纯字模式）
          await tester.pumpWidget(
            MediaQuery(
              key: ValueKey<String>('ws_media_${vp.$1.width}'),
              data: MediaQueryData(
                size: vp.$1,
                textScaler: TextScaler.linear(vp.$2),
                disableAnimations: true,
              ),
              child: MaterialApp(
                key: ValueKey<String>('ws_app_${vp.$1.width}'),
                home: Builder(
                  builder: (ctx) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        key: ValueKey<String>('open_ws_${vp.$1.width}'),
                        onPressed: () => showWidgetStudioSheet(
                          ctx,
                          theme: theme,
                          libraryStore: libraryStore,
                          ritualsStore: ritualsStore,
                        ),
                        child: const Text('open_ws'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(ValueKey<String>('open_ws_${vp.$1.width}')),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          expect(find.text('4×2 宽幅'), findsOneWidget);

          // B) LoveBucketListPage（2 列卡 + 现场徽章 + 篇章横滑栏）
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: vp.$1,
                textScaler: TextScaler.linear(vp.$2),
                disableAnimations: true,
              ),
              child: MaterialApp(
                home: LoveBucketListPage(
                  theme: theme,
                  libraryStore: libraryStore,
                  interactionStore: interactionStore,
                  ritualsStore: ritualsStore,
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 300));

          // C) FootprintAndAnnualPage（足迹地图 + 切到年度画报检验标题/统计/画报指标）
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: vp.$1,
                textScaler: TextScaler.linear(vp.$2),
                disableAnimations: true,
              ),
              child: MaterialApp(
                home: FootprintAndAnnualPage(
                  theme: theme,
                  libraryStore: libraryStore,
                  interactionStore: interactionStore,
                  ritualsStore: ritualsStore,
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 300));
          final annualTab = find.text('年度画报');
          if (annualTab.evaluate().isNotEmpty) {
            await tester.tap(annualTab.first);
            await tester.pump(const Duration(milliseconds: 300));
          }
        }
      } finally {
        FlutterError.onError = prevOnError;
      }

      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            '三大重点页在 320x568@1.5x 与 360x780@1.35x 不得溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });

  group('9. GlassToast / 时光胶囊深色对比度 + 全库 lib/ 静态门禁（0 shrinkWrap / 0 material.dart）', () {
    testWidgets('GlassToast 与 TimeCapsulesPage 在石墨深灰和静夜暖炭下具备 WCAG AA 高对比度', (
      tester,
    ) async {
      final libraryStore = AlbumLibraryStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(ritualsStore.dispose);
      await libraryStore.load();
      await ritualsStore.load();

      await ritualsStore.createTimeCapsule(
        title: '深色主题火漆对比度实检',
        body: '确保在石墨深灰与静夜暖炭下文字与火漆清晰可读。',
        unlockAt: DateTime(2028, 5, 20),
        sealStyle: WaxSealStyle.terracottaFrame,
        createdAt: DateTime(2025, 5, 20),
      );

      for (final darkId in const <GalleryThemeId>[
        GalleryThemeId.graphiteSlate,
        GalleryThemeId.eveningCinema,
      ]) {
        libraryStore.setGalleryTheme(darkId);
        final pack = GalleryThemePack.of(darkId);
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: darkId,
          ambientTintEnabled: false,
        );

        // GlassToast 深色浮卡背景、文字与图标对比度校验
        expect(_contrastRatio(pack.textPrimary, pack.glassFillElevated), greaterThanOrEqualTo(7.0));
        expect(_contrastRatio(pack.accent, pack.glassFillElevated), greaterThanOrEqualTo(4.5));

        // 全部火漆配色在深色卡片上使用 emblemColor 均满足高对比度
        for (final style in WaxSealStyle.values) {
          expect(
            _contrastRatio(style.emblemColor, pack.cardSurface),
            greaterThanOrEqualTo(7.0),
            reason: '${darkId.label} 下 ${style.label} 的 emblemColor 对比度必须 >= 7.0',
          );
        }

        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Stack(
                  children: <Widget>[
                    TimeCapsulesPage(
                      theme: theme,
                      libraryStore: libraryStore,
                      ritualsStore: ritualsStore,
                    ),
                    Positioned(
                      right: 8,
                      bottom: 8,
                      child: TextButton(
                        onPressed: () => GlassToast.show(
                          ctx,
                          '深色高对比提示',
                          theme: theme,
                          icon: Icons.check_circle_outline_rounded,
                        ),
                        child: const Text('toast_btn'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.text('toast_btn'));
        await tester.pump(const Duration(milliseconds: 260));
        expect(find.text('深色高对比提示'), findsOneWidget);
        GlassToast.dismiss();
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
      }
    });

    test('全库 lib/ 静态门禁：严格 0 处代码 shrinkWrap: true 与 0 处 package:flutter/material.dart', () {
      final libDir = Directory('lib');
      expect(libDir.existsSync(), isTrue);

      final shrinkWrapRegex = RegExp(r'\bshrinkWrap\s*:\s*true\b');
      final materialImportRegex = RegExp(
        r'''^\s*import\s+['"]package:flutter/material\.dart['"]''',
      );

      final shrinkWrapViolations = <String>[];
      final materialViolations = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final lines = entity.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trim();
          if (trimmed.startsWith('//') ||
              trimmed.startsWith('*') ||
              trimmed.startsWith('/*')) {
            continue;
          }
          if (shrinkWrapRegex.hasMatch(trimmed)) {
            shrinkWrapViolations.add('${entity.path}:${i + 1}: $trimmed');
          }
          if (materialImportRegex.hasMatch(trimmed)) {
            materialViolations.add('${entity.path}:${i + 1}: $trimmed');
          }
        }
      }

      expect(
        shrinkWrapViolations,
        isEmpty,
        reason: '全库 lib/ 严禁残留 shrinkWrap: true: $shrinkWrapViolations',
      );
      expect(
        materialViolations,
        isEmpty,
        reason: '全库 lib/ 严禁引入 package:flutter/material.dart: $materialViolations',
      );
    });
  });
}
