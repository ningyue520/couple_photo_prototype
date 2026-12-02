import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';

import 'helpers/test_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('concurrent requests for one path share extraction', () async {
    PhotoPaletteExtractor.clearCache();
    final first = PhotoPaletteExtractor.extractFromPath('missing-photo.jpg');
    final second = PhotoPaletteExtractor.extractFromPath('missing-photo.jpg');
    expect(identical(first, second), isTrue);
    await Future.wait([first, second]);
  });
  test('failed extraction is retryable and a valid result is cached', () async {
    PhotoPaletteExtractor.clearCache();
    final directory = await Directory.systemTemp.createTemp('palette_test_');
    addTearDown(() => directory.delete(recursive: true));
    final path = '${directory.path}/photo.jpg';
    await PhotoPaletteExtractor.extractFromPath(path);
    expect(PhotoPaletteExtractor.cachedFor(path), isNull);
    await writeTempTestPhoto(directory, fileName: 'photo.png');
    await File('${directory.path}/photo.png').copy(path);
    final palette = await PhotoPaletteExtractor.extractFromPath(path);
    expect(PhotoPaletteExtractor.cachedFor(path), same(palette));
  });

  testWidgets('theater warmup honors its window and playback provider', (
    tester,
  ) async {
    late BuildContext context;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(390, 844), devicePixelRatio: 2),
        child: Builder(
          builder: (value) {
            context = value;
            return const SizedBox();
          },
        ),
      ),
    );
    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('theater_warmup_'),
    ))!;
    addTearDown(() => tempDir.delete(recursive: true));
    final album = (await tester.runAsync(
      () => createTempSeasideAlbum(tempDir),
    ))!;
    final cache = PaintingBinding.instance.imageCache;
    final config = createLocalImageConfiguration(context);
    final providers = album.photos
        .take(5)
        .map(
          (photo) => PhotoImageProviders.forTier(
            photo.assetPath,
            tier: PhotoDecodeTier.fullHero,
            logicalScreenWidth: 390,
            devicePixelRatio: 2,
          ),
        )
        .toList();
    final keys = (await tester.runAsync(
      () =>
          Future.wait(providers.map((provider) => provider.obtainKey(config))),
    ))!;
    for (final key in keys) {
      cache.evict(key);
      addTearDown(() => cache.evict(key));
    }
    await tester.runAsync(
      () => PhotoWarmupService.warmupPolaroidTheater(
        context,
        album,
        startingIndex: 3,
        count: 1,
        tier: PhotoDecodeTier.fullHero,
      ),
    );
    for (var i = 0; i < keys.length; i++) {
      expect(cache.statusForKey(keys[i]).keepAlive, i == 3);
    }
    await tester.pump();
  });
}
