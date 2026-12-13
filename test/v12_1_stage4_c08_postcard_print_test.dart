import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/postcard_batch_print_renderer.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/gallery_photo_card.dart';
import 'package:couple_photo_prototype/widgets/postcard_batch_print_sheet.dart';
import 'package:couple_photo_prototype/widgets/postcard_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/postcard_voice_waveform_stamp.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

/// 物理像素 64×32（左半纯红 235,30,30 / 右半纯蓝 25,85,235）且携带 EXIF Orientation=6（顺时针旋转 90°）的真实 JPEG。
/// 旋转端正后应为 32×64 竖图：上半部纯红、下半部纯蓝。
final Uint8List _kExifRotate90CwRedTopBlueBottomJpeg = base64Decode(
  '/9j/4QAiRXhpZgAATU0AKgAAAAgAAQESAAMAAAABAAYAAAAAAAD/4AAQSkZJRgABAQAAAQABAAD/'
  '2wBDAAIBAQEBAQIBAQECAgICAgQDAgICAgUEBAMEBgUGBgYFBgYGBwkIBgcJBwYGCAsICQoKCgoK'
  'BggLDAsKDAkKCgr/2wBDAQICAgICAgUDAwUKBwYHCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoK'
  'CgoKCgoKCgoKCgoKCgoKCgoKCgoKCgr/wAARCAAgAEADAREAAhEBAxEB/8QAHwAAAQUBAQEBAQEA'
  'AAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJx'
  'FDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNk'
  'ZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJ'
  'ytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQF'
  'BgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMz'
  'UvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3'
  'eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna'
  '4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD5rr+cz/ZgKACgAoAw6/3gP+b8KACgAoA3'
  'K/wfP+kAKACgAoAw6/3gP+b8KACgAoA3K/wfP+kAKACgAoAw6/3gP+b8KACgAoA3K/wfP+kAKACg'
  'AoAw6/3gP+b8KACgAoA//9k=',
);

Future<Uint8List> _encodeSolidPng({
  required int width,
  required int height,
  required Color color,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(
    recorder,
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
  );
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  try {
    final bd = await image.toByteData(format: ui.ImageByteFormat.png);
    return Uint8List.fromList(bd!.buffer.asUint8List());
  } finally {
    image.dispose();
  }
}

Future<ui.Image> _decodePng(Uint8List bytes) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  final codec = await descriptor.instantiateCodec();
  try {
    final frame = await codec.getNextFrame();
    return frame.image;
  } finally {
    codec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const voiceChannel = MethodChannel('couple_photo_prototype/voice_note');

  setUp(() {
    PostcardVoiceStampResolver.clearCacheForTest();
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(voiceChannel, null);
    PostcardVoiceStampResolver.clearCacheForTest();
  });

  testWidgets(
    'C-08-1: 无留声照片隐藏空开关；本地/已同步留声照片开启声波纹印章后渲染36段矢量声波、日期与00:14时长铭牌（320x568@1.5x零溢出）',
    (tester) async {
      final tempDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('c08_voice_stamp_'),
      ))!;
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final photoPath = (await tester.runAsync(
        () => writeTempTestPhoto(tempDir, fileName: 'p1.png'),
      ))!;

      final nativeBars = List<double>.generate(
        36,
        (i) => (0.14 + (i % 9) * 0.095).clamp(0.12, 1.0),
      );
      var extractCalls = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(voiceChannel, (
        call,
      ) async {
        if (call.method == 'extractWaveform') {
          extractCalls += 1;
          return <String, Object?>{
            'ok': true,
            'bars': nativeBars,
            'usedFallback': false,
            'timedOut': false,
            'sourceFormat': 'm4a',
          };
        }
        return null;
      });

      final silentPhoto = PhotoItem(
        id: 'photo_silent',
        assetPath: photoPath,
        timeLabel: '16:20',
        dateLabel: '2026.10.02',
        caption: '安静的海边午后',
        aspectHint: 'portrait',
      );
      final voicedPhoto = PhotoItem(
        id: 'photo_voiced',
        assetPath: photoPath,
        timeLabel: '18:05',
        dateLabel: '2026.10.02',
        caption: '落日时录下海浪和你笑出声的十四秒',
        aspectHint: 'portrait',
        presetWhispers: const <WhisperNote>[
          WhisperNote(
            author: '小满',
            text: '要把这一秒的声音印在相纸上收进手账里',
            timeLabel: '18:06',
          ),
        ],
      );
      final syncedVoicedPhoto = PhotoItem(
        id: 'photo_synced_voice',
        assetPath: photoPath,
        timeLabel: '19:10',
        dateLabel: '2026.10.03',
        caption: '伴侣同步过来的晚安留声',
        aspectHint: 'portrait',
      );

      final album = AlbumModel(
        albumId: 'alb_c08',
        title: '秋日海岸',
        date: '2026.10.02',
        subtitle: '',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: voicedPhoto.id,
        closingLine: '',
        photos: <PhotoItem>[silentPhoto, voicedPhoto, syncedVoicedPhoto],
      );

      final library = AlbumLibraryStore();
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      // 为 voicedPhoto 挂载 14 秒本地留声（recordedAt = 2026-10-02 18:05:00 本地时间）
      final recordedAt = DateTime(2026, 10, 2, 18, 5).millisecondsSinceEpoch;
      interactions.setVoiceNote(
        voicedPhoto.id,
        VoiceNoteAttachment(
          voiceFileName: 'vn_local_voice_0014s.m4a',
          durationMs: 14400,
          waveformBars: List<double>.filled(28, 0.45),
          recordedAtMs: recordedAt,
          authorLabel: '小满',
        ),
      );

      // 为 syncedVoicedPhoto 注入已归档/同步交换日记留声（验证无本地 _voiceNotes 时同样可解析）
      await tester.runAsync(
        () => interactions.importInteractions(<String, dynamic>{
          'voiceNotes': <String, dynamic>{
            voicedPhoto.id: VoiceNoteAttachment(
              voiceFileName: 'vn_local_voice_0014s.m4a',
              durationMs: 14400,
              waveformBars: List<double>.filled(28, 0.45),
              recordedAtMs: recordedAt,
              authorLabel: '小满',
            ).toJson(),
          },
          'archivedExchangeDiary': <Map<String, dynamic>>[
            ExchangeDiaryEntry(
              entryId: 'ed_sync_01',
              photoId: syncedVoicedPhoto.id,
              authorMemberId: 'partner_b',
              createdAtMs: DateTime(2026, 10, 3, 21, 0).millisecondsSinceEpoch,
              voiceBlobHash: 'vn_partner_synced_09s.m4a',
              voiceDurationMs: 9200,
            ).toJson(),
          ],
        }),
      );

      // 1) 无留声照片：绝不显示空声波纹开关
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                hostContext = ctx;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      unawaited(
        showPostcardExportSheet(
          hostContext,
          entry: LibraryPhotoEntry(album: album, photo: silentPhoto),
          libraryStore: library,
          interactionStore: interactions,
          theme: AdaptivePhotoTheme.fallbackDark,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('postcard_voice_stamp_switch')), findsNothing);
      expect(find.text('印上真实声波纹与时长铭牌'), findsNothing);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 2) 含 14 秒留声照片（在 320×568 @1.5x 大字极窄屏验证开关、36段矢量声波、录音日期与 00:14 铭牌且零溢出）
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                hostContext = ctx;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );

      unawaited(
        showPostcardExportSheet(
          hostContext,
          entry: LibraryPhotoEntry(album: album, photo: voicedPhoto),
          libraryStore: library,
          interactionStore: interactions,
          theme: AdaptivePhotoTheme.fallbackDark,
        ),
      );
      await tester.pumpAndSettle();

      expect(extractCalls, greaterThanOrEqualTo(1));
      expect(
        find.byKey(const Key('postcard_voice_stamp_switch')),
        findsOneWidget,
      );
      // 开启前画布不印声纹印章
      expect(
        find.byKey(const Key('postcard_voice_waveform_stamp')),
        findsNothing,
      );

      // 同时开启悄悄话与声波纹印章
      await tester.tap(find.text('悄悄话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('postcard_voice_stamp_switch')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('postcard_voice_waveform_stamp')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('postcard_voice_duration_plaque')),
          matching: find.text('00:14'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('postcard_voice_waveform_stamp')),
          matching: find.text('2026.10.02'),
        ),
        findsOneWidget,
      );

      final customPaint = tester.widget<CustomPaint>(
        find.byKey(const Key('postcard_voice_waveform_custom_paint')),
      );
      final painter = customPaint.painter! as VoiceWaveformStampPainter;
      expect(painter.bars.length, 36);
      expect(painter.bars.every((b) => b >= 0.12 && b <= 1.0), isTrue);

      // 切换到杂志胶片卡同样正常渲染且零溢出
      await tester.tap(find.text('杂志胶片卡'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('postcard_voice_waveform_stamp')),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();

      // 3) 伴侣同步/归档交换日记留声（00:09）同样准确识别
      final resolvedSynced = PostcardVoiceStampResolver.resolveForEntry(
        entry: LibraryPhotoEntry(album: album, photo: syncedVoicedPhoto),
        interactionStore: interactions,
      );
      expect(resolvedSynced, isNotNull);
      expect(resolvedSynced!.formattedDuration, '00:09');
      expect(resolvedSynced.formattedRecordedDate, '2026.10.03');
    },
  );

  test(
    'C-08-2: 15张混合横竖拍与sync://伴侣照片批量冲印4x6卡：精确1200x1800(2:3)、严格单张串行(maxConcurrent==1)与逐张纹理释放',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('c08_batch_15_');
      addTearDown(() async {
        PhotoImageProviders.clearProviderCache();
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final portraitPng = await _encodeSolidPng(
        width: 240,
        height: 360,
        color: const Color(0xFF8C5E48),
      );
      final landscapePng = await _encodeSolidPng(
        width: 400,
        height: 240,
        color: const Color(0xFF3E6B7E),
      );

      final photos = <PhotoItem>[];
      for (var i = 0; i < 15; i++) {
        final isLandscape = i.isOdd;
        final file = File(
          '${tempDir.path}${Platform.pathSeparator}src_${i + 1}.png',
        );
        await file.writeAsBytes(
          isLandscape ? landscapePng : portraitPng,
          flush: true,
        );

        String assetPath = file.path;
        // 第 3、8、13 张模拟伴侣 `sync://blob/<key>` 已同步落盘照片
        if (i == 2 || i == 7 || i == 12) {
          final blobKey =
              'sync_c08_partner_blob_${i.toString().padLeft(4, '0')}abcdef123456';
          PhotoImageProviders.registerSyncBlobFile(
            blobKey,
            file.path,
            isOriginal: true,
          );
          assetPath = '${PhotoImageProviders.syncBlobScheme}$blobKey';
        }

        photos.add(
          PhotoItem(
            id: 'batch_p_${i + 1}',
            assetPath: assetPath,
            timeLabel: '15:${(10 + i).toString().padLeft(2, '0')}',
            dateLabel: '2026.11.08',
            caption: '旅行冲印第 ${i + 1} 帧',
            location: '厦门沙坡尾',
            aspectHint: isLandscape ? 'landscape' : 'portrait',
          ),
        );
      }

      final album = AlbumModel(
        albumId: 'batch_album_15',
        title: '沙坡尾散步',
        date: '2026.11.08',
        subtitle: '',
        coupleLabel: '小满 & 阿泽',
        coverPhotoId: photos.first.id,
        closingLine: '',
        photos: photos,
      );
      final entries = photos
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(interactions.dispose);
      interactions.setVoiceNote(
        photos[0].id,
        VoiceNoteAttachment(
          voiceFileName: 'vn_batch_voice_001.m4a',
          durationMs: 18000,
          waveformBars: List<double>.generate(
            28,
            (idx) => 0.18 + (idx % 7) * 0.11,
          ),
          recordedAtMs: DateTime(2026, 11, 8, 15, 10).millisecondsSinceEpoch,
        ),
      );

      final exportedDimensions = <(int, int)>[];
      final stepSnapshots = <BatchPrintTelemetrySnapshot>[];

      final summary = await PostcardBatchPrintRenderer.exportBatchSerial(
        entries: entries,
        layout: PostcardBatchPrintLayout.standard4x6,
        includeVoiceStamp: true,
        coupleLabel: '小满 & 阿泽',
        togetherDays: 520,
        theme: AdaptivePhotoTheme.fallbackLight,
        interactionStore: interactions,
        onStepTelemetry: (index, snap) async {
          // 每一步解码期有且仅有 1 个活跃流水线和 1 张源图纹理，绝无第 2 张预解码抢跑
          expect(snap.activePipelines, 1);
          expect(snap.activeSourceImages, 1);
          expect(snap.activeOutputImages, 0);
          expect(snap.disposedSourceImages, index);
          expect(snap.disposedOutputImages, index);
          stepSnapshots.add(snap);
        },
        saveDelegate: (pngBytes, fileName) async {
          final decoded = await _decodePng(pngBytes);
          try {
            exportedDimensions.add((decoded.width, decoded.height));
          } finally {
            decoded.dispose();
          }
          return const MediaFileActionResult(
            ok: true,
            label: 'Pictures/WithYou',
          );
        },
      );

      expect(summary.cancelled, isFalse);
      expect(summary.requestedCount, 15);
      expect(summary.succeededCount, 15);
      expect(summary.failedCount, 0);
      expect(stepSnapshots.length, 15);
      expect(exportedDimensions.length, 15);

      // 全部 15 张（含横拍、竖拍与 sync:// 伴侣照）输出精确 1200×1800 (2:3)
      for (final (w, h) in exportedDimensions) {
        expect(w, 1200);
        expect(h, 1800);
        expect(w * 3, h * 2);
      }

      // R-07 峰值内存与逐张释放硬指标核验
      final t = summary.telemetry;
      expect(t.maxConcurrentPipelines, 1);
      expect(t.maxConcurrentSourceImages, 1);
      expect(t.maxConcurrentOutputImages, 1);
      expect(t.activePipelines, 0);
      expect(t.activeSourceImages, 0);
      expect(t.activeOutputImages, 0);
      expect(t.decodedSourceImages, 15);
      expect(t.disposedSourceImages, 15);
      expect(t.renderedOutputImages, 15);
      expect(t.disposedOutputImages, 15);
      // 15 张每 5 张触发 1 次（共 3 次）+ finally 收尾 1 次 >= 3 次
      expect(t.highResCacheReleaseCalls, greaterThanOrEqualTo(3));
    },
  );

  test(
    'C-08-3: EXIF Orientation=6 竖拍旋转照片导出 4x6 冲印卡方向端正（上红下蓝像素实证）',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('c08_exif_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final exifJpegFile = File(
        '${tempDir.path}${Platform.pathSeparator}exif_rot90.jpg',
      );
      await exifJpegFile.writeAsBytes(
        _kExifRotate90CwRedTopBlueBottomJpeg,
        flush: true,
      );

      final photo = PhotoItem(
        id: 'exif_p1',
        assetPath: exifJpegFile.path,
        timeLabel: '10:00',
        dateLabel: '2026.12.01',
        caption: 'EXIF 竖拍方向校验',
        aspectHint: 'portrait',
      );
      final album = AlbumModel(
        albumId: 'exif_alb',
        title: '方向测试',
        date: '2026.12.01',
        subtitle: '',
        coupleLabel: '与你同框',
        coverPhotoId: photo.id,
        closingLine: '',
        photos: <PhotoItem>[photo],
      );

      final renderedBytes =
          await PostcardBatchPrintRenderer.renderSinglePrintCardPngForTest(
            entry: LibraryPhotoEntry(album: album, photo: photo),
            layout: PostcardBatchPrintLayout.standard4x6,
          );
      expect(renderedBytes, isNotNull);

      final renderedImg = await _decodePng(renderedBytes!);
      try {
        expect(renderedImg.width, 1200);
        expect(renderedImg.height, 1800);
        final rgba = (await renderedImg.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;

        (int r, int g, int b) pixelAt(int x, int y) {
          final offset = (y * renderedImg.width + x) * 4;
          return (
            rgba.getUint8(offset),
            rgba.getUint8(offset + 1),
            rgba.getUint8(offset + 2),
          );
        }

        // 画框中心 X=600：上半部 Y=360 应为红色，下半部 Y=1320 应为蓝色
        final (topR, _, topB) = pixelAt(600, 360);
        final (botR, _, botB) = pixelAt(600, 1320);
        expect(
          topR > 175 && topB < 95,
          isTrue,
          reason: 'Expected red on upper half after EXIF Orientation=6, got R=$topR B=$topB',
        );
        expect(
          botB > 175 && botR < 95,
          isTrue,
          reason: 'Expected blue on lower half after EXIF Orientation=6, got R=$botR B=$botB',
        );
      } finally {
        renderedImg.dispose();
      }
    },
  );

  test(
    'C-08-4: 批量冲印途中取消即刻中断、保留已导出张数且零纹理残留；超50张自动截断分批保护',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('c08_cancel_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final png = await _encodeSolidPng(
        width: 120,
        height: 180,
        color: const Color(0xFF6A7D5B),
      );
      final file = File('${tempDir.path}${Platform.pathSeparator}card.png');
      await file.writeAsBytes(png, flush: true);

      final photos55 = List<PhotoItem>.generate(
        55,
        (i) => PhotoItem(
          id: 'cap_$i',
          assetPath: file.path,
          timeLabel: '12:00',
          caption: '第 $i 张',
          aspectHint: 'portrait',
        ),
      );
      final album = AlbumModel(
        albumId: 'cap_alb',
        title: '分批相册',
        date: '2026.12.13',
        subtitle: '',
        coupleLabel: '与你同框',
        coverPhotoId: photos55.first.id,
        closingLine: '',
        photos: photos55,
      );
      final entries55 = photos55
          .map((p) => LibraryPhotoEntry(album: album, photo: p))
          .toList(growable: false);

      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(interactions.dispose);

      // 1) 12 张冲印在第 4 张落盘后立即取消 -> 保留已导出的 4 张且零残留纹理
      final cancelToken = BatchPrintCancelToken();
      final savedNames = <String>[];
      final cancelSummary = await PostcardBatchPrintRenderer.exportBatchSerial(
        entries: entries55.sublist(0, 12),
        layout: PostcardBatchPrintLayout.classicPolaroid,
        includeVoiceStamp: false,
        coupleLabel: '与你同框',
        togetherDays: null,
        theme: AdaptivePhotoTheme.fallbackDark,
        interactionStore: interactions,
        cancelToken: cancelToken,
        saveDelegate: (_, name) async {
          savedNames.add(name);
          if (savedNames.length == 4) {
            cancelToken.cancel();
          }
          return const MediaFileActionResult(ok: true, label: 'Pictures/WithYou');
        },
      );

      expect(cancelSummary.cancelled, isTrue);
      expect(cancelSummary.succeededCount, 4);
      expect(savedNames.length, 4);
      expect(cancelSummary.telemetry.activePipelines, 0);
      expect(cancelSummary.telemetry.activeSourceImages, 0);
      expect(cancelSummary.telemetry.activeOutputImages, 0);
      expect(
        cancelSummary.telemetry.disposedSourceImages,
        cancelSummary.telemetry.decodedSourceImages,
      );
      expect(
        cancelSummary.telemetry.disposedOutputImages,
        cancelSummary.telemetry.renderedOutputImages,
      );

      // 2) 传入 55 张硬上限自动钳制为 50 张
      var count55Saved = 0;
      final cappedSummary = await PostcardBatchPrintRenderer.exportBatchSerial(
        entries: entries55,
        layout: PostcardBatchPrintLayout.standard4x6,
        includeVoiceStamp: false,
        coupleLabel: '与你同框',
        togetherDays: null,
        theme: AdaptivePhotoTheme.fallbackLight,
        interactionStore: interactions,
        saveDelegate: (_, _) async {
          count55Saved += 1;
          return const MediaFileActionResult(ok: true, label: 'Pictures/WithYou');
        },
      );
      expect(cappedSummary.requestedCount, 50);
      expect(cappedSummary.succeededCount, 50);
      expect(count55Saved, 50);
    },
  );

  testWidgets(
    'C-08-5: 相册页长按多选底栏接入「批量冲印卡」入口并支持超50张温和分批提示面板',
    (tester) async {
      final tempDir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('c08_album_ui_'),
      ))!;
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final photoPath = (await tester.runAsync(
        () => writeTempTestPhoto(tempDir, fileName: 'a1.png'),
      ))!;

      final library = AlbumLibraryStore(useDetailedStorage: false);
      final interactions = MemoryInteractionStore(useDetailedStorage: false);
      addTearDown(library.dispose);
      addTearDown(interactions.dispose);

      final created = library.createAlbum(
        title: '冲印测试册',
        initialPhotos: <PhotoItem>[
          PhotoItem(
            id: 'ui_p1',
            assetPath: photoPath,
            timeLabel: '11:00',
            dateLabel: '2026.12.10',
            caption: '第一张纪念',
            aspectHint: 'portrait',
          ),
          PhotoItem(
            id: 'ui_p2',
            assetPath: photoPath,
            timeLabel: '11:05',
            dateLabel: '2026.12.10',
            caption: '第二张纪念',
            aspectHint: 'landscape',
          ),
        ],
      );

      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: AlbumPage(
            albumId: created.albumId,
            libraryStore: library,
            interactionStore: interactions,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      // 滚动到第一张照片卡片并长按进入多选态
      final firstPhotoCard = find.byType(GalleryPhotoCard).first;
      await tester.ensureVisible(firstPhotoCard);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.longPress(firstPhotoCard);
      await tester.pump(const Duration(milliseconds: 350));

      final batchBtn = find.byKey(const Key('album_selection_batch_print_btn'));
      expect(batchBtn, findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(batchBtn);
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('批量导出 4×6 冲印卡'), findsOneWidget);
      expect(find.text('4×6 标准冲印版'), findsOneWidget);
      expect(find.text('经典拍立得留白版'), findsOneWidget);

      // 切换版式到经典拍立得留白版并验证无溢出
      final polaroidBtn = find.byKey(
        const Key('batch_print_layout_classicPolaroid'),
      );
      await tester.ensureVisible(polaroidBtn);
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(polaroidBtn);
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('batch_print_close_btn')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      // 直接验证 52 张打开面板时顶部展示温和分批提示横幅，且暗室路径被声纹/批量渲染双拦截
      final vaultPhoto = PhotoItem(
        id: 'vault_secret',
        assetPath: '/data/user/0/app/files/private_vault/secret.wyv',
        timeLabel: '23:00',
        dateLabel: '2026.12.10',
        caption: '暗室照片',
        aspectHint: 'portrait',
      );
      expect(
        PostcardVoiceStampResolver.resolveForEntry(
          entry: LibraryPhotoEntry(album: created, photo: vaultPhoto),
          interactionStore: interactions,
        ),
        isNull,
      );
      final vaultBytes = await tester.runAsync(
        () => PostcardBatchPrintRenderer.renderSinglePrintCardPngForTest(
          entry: LibraryPhotoEntry(album: created, photo: vaultPhoto),
          layout: PostcardBatchPrintLayout.standard4x6,
        ),
      );
      expect(vaultBytes, isNull);

      final overEntries = List<LibraryPhotoEntry>.generate(
        52,
        (i) => LibraryPhotoEntry(
          album: created,
          photo: created.photos.first.copyWith(id: 'over_$i'),
        ),
      );
      late BuildContext sheetHost;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) {
                sheetHost = ctx;
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      );
      unawaited(
        showPostcardBatchPrintSheet(
          sheetHost,
          entries: overEntries,
          libraryStore: library,
          interactionStore: interactions,
          theme: AdaptivePhotoTheme.fallbackLight,
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const Key('batch_print_cap_notice')), findsOneWidget);
    },
  );
}
