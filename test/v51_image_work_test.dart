import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'tall photo decode stays within tier bounds and preserves aspect',
    (tester) async {
      await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('v51_photo_');
        addTearDown(() => directory.delete(recursive: true));
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawColor(const Color(0xff123456), BlendMode.src);
        final source = await recorder.endRecording().toImage(300, 3000);
        final bytes = (await source.toByteData(
          format: ui.ImageByteFormat.png,
        ))!;
        source.dispose();
        final file = File('${directory.path}/tall.png');
        await file.writeAsBytes(bytes.buffer.asUint8List());
        final provider = PhotoImageProviders.forTier(
          file.path,
          tier: PhotoDecodeTier.microGrid,
          logicalScreenWidth: 300,
          devicePixelRatio: 1,
        );
        expect(
          identical(
            provider,
            PhotoImageProviders.forTier(
              file.path,
              tier: PhotoDecodeTier.microGrid,
              logicalScreenWidth: 300,
              devicePixelRatio: 1,
            ),
          ),
          isTrue,
        );
        final stream = provider.resolve(ImageConfiguration.empty);
        final result = Completer<ImageInfo>();
        late ImageStreamListener listener;
        listener = ImageStreamListener(
          (info, _) {
            stream.removeListener(listener);
            result.complete(info);
          },
          onError: (error, stack) {
            stream.removeListener(listener);
            result.completeError(error, stack);
          },
        );
        stream.addListener(listener);
        final info = await result.future;
        expect(info.image.height, lessThanOrEqualTo(480));
        expect(info.image.width / info.image.height, closeTo(0.1, 0.005));
        info.dispose();
      });
    },
  );

  testWidgets('cancelled warmup completes even when idle tasks are deferred', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      Builder(
        builder: (value) {
          context = value;
          return const SizedBox();
        },
      ),
    );
    const album = AlbumModel(
      albumId: 'a',
      title: '',
      date: '',
      subtitle: '',
      coupleLabel: '',
      coverPhotoId: 'p',
      closingLine: '',
      photos: [
        PhotoItem(
          id: 'p',
          assetPath: 'missing',
          timeLabel: '',
          caption: '',
          aspectHint: '',
        ),
      ],
    );
    final scheduler = SchedulerBinding.instance;
    final oldStrategy = scheduler.schedulingStrategy;
    scheduler.schedulingStrategy = ({required priority, required scheduler}) =>
        false;
    addTearDown(() {
      scheduler.schedulingStrategy = oldStrategy;
    });
    var current = true;
    var completed = false;
    final future = PhotoWarmupService.warmupPolaroidTheater(
      context,
      album,
      isCurrent: () => current,
    ).then((_) => completed = true);
    current = false;
    await tester.pump(const Duration(milliseconds: 20));
    expect(completed, isTrue);
    scheduler.schedulingStrategy = oldStrategy;
    await tester.pump();
    await future;
  });
}
