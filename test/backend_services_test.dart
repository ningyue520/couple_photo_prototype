import 'dart:async';
import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_repository.dart';
import 'package:couple_photo_prototype/services/haptics_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/services/tilt_sensor_service.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _storage = MethodChannel('couple_photo_prototype/storage');
const _sound = MethodChannel('couple_photo_prototype/sound');
const _haptics = MethodChannel('couple_photo_prototype/haptics');
const _tilt = MethodChannel('couple_photo_prototype/tilt');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  tearDown(() {
    for (final channel in [
      _storage,
      _sound,
      _haptics,
      _tilt,
      SystemChannels.platform,
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test(
    'loads nine photos with safe silk colors and interpolates adjacent pages',
    () async {
      final album = await const AlbumRepository().loadSeasideAlbum();
      expect(album.photos.map((photo) => photo.id), [
        'photo_01',
        'photo_02',
        'photo_03',
        'photo_04',
        'photo_05',
        'photo_06',
        'photo_07',
        'photo_08',
        'photo_09',
      ]);
      expect(album.photos.last.exifTag, '35mm · Cinestill 800T · f/1.4');
      for (final photo in album.photos) {
        final palette = photo.velvetAura;
        for (final color in [palette.primary, palette.secondary]) {
          final hsl = HSLColor.fromColor(color);
          expect(hsl.lightness, inInclusiveRange(0.16, 0.28));
          expect(hsl.saturation, inInclusiveRange(0.18, 0.52));
        }
      }
      expect(
        album.auraAtProgress(-1).primary,
        album.photos.first.velvetAura.primary,
      );
      expect(
        album.auraAtProgress(2).secondary,
        album.photos.last.velvetAura.secondary,
      );
      expect(
        album.auraAtPage(double.nan).primary,
        album.photos.first.velvetAura.primary,
      );
      expect(
        album.auraAtPage(3.5).highlight,
        Color.lerp(
          album.photos[3].velvetAura.highlight,
          album.photos[4].velvetAura.highlight,
          0.5,
        ),
      );
      expect(
        album.auraAtProgress(0.5).highlight,
        album.photos[4].velvetAura.highlight,
      );
    },
  );

  test(
    'shares in-flight manifest loads and reloads after clearing the cache',
    () async {
      const repository = AlbumRepository();
      AlbumRepository.clearCache();
      final results = await Future.wait([
        repository.loadSeasideAlbum(),
        repository.loadSeasideAlbum(),
      ]);
      expect(results.last, same(results.first));
      expect(await repository.loadSeasideAlbum(), same(results.first));
      AlbumRepository.clearCache();
      expect(await repository.loadSeasideAlbum(), isNot(same(results.first)));
    },
  );

  testWidgets(
    'legacy state loads, local heart updates debounce, and flush saves the tutorial',
    (tester) async {
      var persisted = '{"hearts":{"one":2},"whispers":{}}';
      var writes = 0;
      messenger.setMockMethodCallHandler(_storage, (call) async {
        if (call.method == 'read') return persisted;
        persisted = (call.arguments as Map)['content'] as String;
        writes++;
        return true;
      });
      final store = MemoryInteractionStore();
      final one = store.extraHeartListenableFor('one');
      final two = store.extraHeartListenableFor('two');
      var oneUpdates = 0;
      var twoUpdates = 0;
      var globalUpdates = 0;
      one.addListener(() => oneUpdates++);
      two.addListener(() => twoUpdates++);
      await store.load();
      expect(one.value, 2);
      expect(store.hasDiscoveredFlip, isFalse);
      expect(store.totalExtraHeartsNotifier.value, 2);
      store.addListener(() => globalUpdates++);
      store.addHearts('one', count: 3);
      await tester.pump(const Duration(milliseconds: 399));
      expect(writes, 0);
      store.addHearts('one', count: 2);
      expect(store.extraHeartsFor('one'), 7);
      expect(store.totalExtraHeartsNotifier.value, 7);
      expect(oneUpdates, 3);
      expect(twoUpdates, 0);
      expect(globalUpdates, 0);
      await tester.pump(const Duration(milliseconds: 399));
      expect(writes, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(writes, 1);
      expect(jsonDecode(persisted)['hearts'], {'one': 7});

      store.addHeart('two');
      expect(globalUpdates, 1);
      store.markFlipDiscovered();
      expect(globalUpdates, 2);
      await store.flush();
      await tester.pump(const Duration(milliseconds: 400));
      expect(writes, 2);
      expect(jsonDecode(persisted)['hearts'], {'one': 7, 'two': 1});
      store.dispose();

      final restored = MemoryInteractionStore();
      await restored.load();
      expect(restored.hasDiscoveredFlip, isTrue);
      expect(restored.extraHeartsFor('two'), 1);
      restored.dispose();
    },
  );

  testWidgets(
    'edits during a storage read merge and failed writes can be retried',
    (tester) async {
      final read = Completer<String>();
      final writes = <Map<String, dynamic>>[];
      messenger.setMockMethodCallHandler(_storage, (call) async {
        if (call.method == 'read') return read.future;
        final payload = (call.arguments as Map)['content'] as String;
        writes.add(jsonDecode(payload) as Map<String, dynamic>);
        return writes.length > 1;
      });
      final store = MemoryInteractionStore();
      final loaded = store.load();
      store.addHearts('one', count: 3);
      final firstFlush = store.flush();
      await tester.pump();
      expect(writes, isEmpty);
      read.complete('{"hearts":{"one":2},"whispers":{}}');
      await loaded;
      await firstFlush;
      expect(writes.single['hearts'], {'one': 5});
      await store.flush();
      expect(writes.last['hearts'], {'one': 5});
      expect(writes, hasLength(2));
      store.dispose();
    },
  );

  testWidgets('edits still debounce while an earlier write is completing', (
    tester,
  ) async {
    final firstWrite = Completer<bool>();
    final counts = <int>[];
    messenger.setMockMethodCallHandler(_storage, (call) async {
      if (call.method == 'read') return null;
      final payload = (call.arguments as Map)['content'] as String;
      counts.add(jsonDecode(payload)['hearts']['one'] as int);
      return counts.length == 1 ? firstWrite.future : true;
    });
    final store = MemoryInteractionStore();
    await store.load();
    store.addHearts('one');
    await tester.pump(const Duration(milliseconds: 400));
    expect(counts, [1]);

    store.addHearts('one', count: 2);
    firstWrite.complete(true);
    await tester.pump(const Duration(milliseconds: 399));
    expect(counts, [1]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(counts, [1, 3]);

    store.addHearts('one');
    store.dispose();
    await tester.pump();
    expect(counts, [1, 3, 4]);
  });

  test('each image tier enforces its decode limit and pools providers', () {
    const asset = 'assets/photos/example.jpg';
    const limits = [480, 1080, 960, 1440, 2600];
    for (final tier in PhotoDecodeTier.values) {
      ImageProvider provider() => PhotoImageProviders.forTier(
        asset,
        tier: tier,
        logicalScreenWidth: 3000,
        devicePixelRatio: 4,
      );
      final image = provider();
      expect((image as ResizeImage).width, limits[tier.index]);
      expect(provider(), same(image));
    }
    final old = PhotoImageProviders.thumbnail(asset, cacheWidth: 280);
    expect(PhotoImageProviders.thumbnail(asset, cacheWidth: 280), same(old));
    PhotoImageProviders.clearProviderCache();
    expect(
      PhotoImageProviders.thumbnail(asset, cacheWidth: 280),
      isNot(same(old)),
    );
  });

  testWidgets(
    'warmup configures the image cache and exits for an unmounted page',
    (tester) async {
      final cache = PaintingBinding.instance.imageCache;
      final previousSize = cache.maximumSize;
      final previousBytes = cache.maximumSizeBytes;
      addTearDown(() {
        cache.maximumSize = previousSize;
        cache.maximumSizeBytes = previousBytes;
      });
      PhotoWarmupService.configureImageCache();
      expect(cache.maximumSize, 120);
      expect(cache.maximumSizeBytes, 180 << 20);
      late BuildContext pageContext;
      await tester.pumpWidget(
        Builder(
          builder: (context) {
            pageContext = context;
            return const SizedBox();
          },
        ),
      );
      await tester.pumpWidget(const SizedBox());
      const album = AlbumModel(
        albumId: 'test',
        title: '',
        date: '',
        subtitle: '',
        coupleLabel: '',
        coverPhotoId: 'test',
        closingLine: '',
        photos: [
          PhotoItem(
            id: 'test',
            assetPath: 'unused',
            timeLabel: '',
            caption: '',
            aspectHint: '',
          ),
        ],
      );
      await PhotoWarmupService.warmupEditorialBatch(pageContext, album);
      await PhotoWarmupService.warmupPolaroidTheater(pageContext, album);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'haptic cues map to the native channel and throttle only sparkles',
    (tester) async {
      final cues = <String>[];
      messenger.setMockMethodCallHandler(_haptics, (call) async {
        expect(call.method, 'play');
        cues.add((call.arguments as Map)['cue'] as String);
        throw PlatformException(code: 'unavailable');
      });
      final service = HapticsService.instance;
      await service.trigger(HapticCue.sparkleCharge);
      await service.trigger(HapticCue.sparkleCharge);
      for (final cue in HapticCue.values.where(
        (cue) => cue != HapticCue.sparkleCharge,
      )) {
        await service.trigger(cue);
      }
      expect(cues, [
        'sparkle_charge',
        'light_tap',
        'glass_switch',
        'magnetic_snap',
        'polaroid_drop',
      ]);
      await tester.pump(const Duration(milliseconds: 85));
      await service.trigger(HapticCue.sparkleCharge);
      expect(cues.last, 'sparkle_charge');
      expect(cues, hasLength(6));

      messenger.setMockMethodCallHandler(_haptics, (_) async {
        throw MissingPluginException();
      });
      final fallback = <Object?>[];
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          fallback.add(call.arguments);
        }
        return null;
      });
      await service.trigger(HapticCue.lightTap);
      expect(fallback, ['HapticFeedbackType.lightImpact']);
      await tester.pump(const Duration(milliseconds: 85));
    },
  );

  test(
    'ambient fades go to Android and missing or failed plugins are safe',
    () async {
      final service = SoundService.instance;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(_sound, (call) async {
        calls.add(call);
        throw PlatformException(code: 'unavailable');
      });
      await service.startAmbient();
      await service.pauseAmbient(fadeOutMs: 25);
      await service.resumeAmbient(fadeInMs: 20);
      await service.stopAmbient();
      expect(calls.map((call) => call.method), [
        'startAmbient',
        'pauseAmbient',
        'resumeAmbient',
        'stopAmbient',
      ]);
      expect(calls.map((call) => call.arguments), [
        {'fadeInMs': 600},
        {'fadeOutMs': 25},
        {'fadeInMs': 20},
        {'fadeOutMs': 320},
      ]);
      messenger.setMockMethodCallHandler(_sound, null);
      await service.startAmbient();
      await service.stopAmbient();
    },
  );

  testWidgets('editorial warmup caches the first image within maxCount', (
    tester,
  ) async {
    late BuildContext pageContext;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(390, 844), devicePixelRatio: 2),
        child: Builder(
          builder: (context) {
            pageContext = context;
            return const SizedBox();
          },
        ),
      ),
    );

    final album = await tester.runAsync(
      const AlbumRepository().loadSeasideAlbum,
    );
    final cache = PaintingBinding.instance.imageCache;
    final configuration = createLocalImageConfiguration(pageContext);
    final providers = album!.photos
        .take(2)
        .map(
          (photo) => PhotoImageProviders.forTier(
            photo.assetPath,
            tier: PhotoDecodeTier.editorialCard,
            logicalScreenWidth: 390,
            devicePixelRatio: 2,
          ),
        );
    final keys = (await tester.runAsync(
      () => Future.wait(
        providers.map((provider) async => provider.obtainKey(configuration)),
      ),
    ))!;
    for (final key in keys) {
      cache.evict(key);
      addTearDown(() => cache.evict(key));
    }
    await tester.runAsync(
      () => PhotoWarmupService.warmupEditorialBatch(
        pageContext,
        album,
        maxCount: 1,
      ),
    );
    expect(cache.statusForKey(keys[0]).keepAlive, isTrue);
    expect(cache.statusForKey(keys[1]).untracked, isTrue);
    await tester.pump();
  });

  test(
    'tilt calibration applies an offset and detaching resets the output',
    () async {
      messenger.setMockMethodCallHandler(_tilt, (_) async => null);
      final service = TiltSensorService.instance;
      const codec = StandardMethodCodec();
      Future<void> send(double x, double y) async {
        await messenger.handlePlatformMessage(
          _tilt.name,
          codec.encodeSuccessEnvelope([x, y]),
          (_) {},
        );
      }

      service.attach();
      addTearDown(service.detach);
      await Future<void>.delayed(Duration.zero);
      await send(0.5, -0.25);
      expect(service.tilt.value, const Offset(0.5, -0.25));
      service.calibrateNeutral();
      expect(service.tilt.value, Offset.zero);
      await send(-0.75, 1);
      expect(service.tilt.value, const Offset(-1, 1));
      service.resetCalibration();
      expect(service.tilt.value, const Offset(-0.75, 1));
      service.detach();
      expect(service.tilt.value, Offset.zero);
    },
  );
}
