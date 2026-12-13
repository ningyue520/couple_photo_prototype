import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/haptics_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/photo_warmup_service.dart';
import 'package:couple_photo_prototype/services/sound_service.dart';
import 'package:couple_photo_prototype/services/tilt_sensor_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/album_repository.dart';
import 'helpers/test_fixtures.dart';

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
      final album = await const AlbumRepository().loadSeasideAlbum(
        TestSeasideAssetBundle(),
      );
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
      final bundle = TestSeasideAssetBundle();
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        final key = utf8.decode(
          message!.buffer.asUint8List(message.offsetInBytes, message.lengthInBytes),
        );
        return bundle.load(key);
      });
      addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
      rootBundle.evict('assets/data/album_seaside.json');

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
    const limits = [120, 480, 1080, 960, 1440, 1600, 2600];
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
        'pre_detent_tension',
        'detent_snap',
        'boundary_thud',
        'paper_flip',
        'wax_crack',
        'brass_stamp',
        'crown_tick',
      ]);
      await tester.pump(const Duration(milliseconds: 85));
      await service.trigger(HapticCue.sparkleCharge);
      expect(cues.last, 'sparkle_charge');
      expect(cues, hasLength(HapticCue.values.length + 1));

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

    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('warmup_test_'),
    ))!;
    addTearDown(() => tempDir.delete(recursive: true));
    final album = (await tester.runAsync(
      () => createTempSeasideAlbum(tempDir),
    ))!;
    final cache = PaintingBinding.instance.imageCache;
    final configuration = createLocalImageConfiguration(pageContext);
    final providers = album.photos
        .take(2)
        .map(
          (photo) => PhotoImageProviders.forTier(
            photo.assetPath,
            tier: PhotoDecodeTier.editorialCard,
            // 与 PhotoWarmupService.warmupEditorialBatch / DeskAlbumLayout 的 0.92 宽度系数对齐
            logicalScreenWidth: 390 * 0.92,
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

  test(
    'extracts light and dark adaptive palettes and derives matching UI themes',
    () {
      // 构造 8x8 高明度暖米白像素块
      final lightRgba = Uint8List(8 * 8 * 4);
      for (var i = 0; i < 8 * 8; i++) {
        lightRgba[i * 4] = 246;
        lightRgba[i * 4 + 1] = 236;
        lightRgba[i * 4 + 2] = 222;
        lightRgba[i * 4 + 3] = 255;
      }
      final lightExtracted = PhotoPaletteExtractor.extractFromRgba(
        lightRgba,
        width: 8,
        height: 8,
      );
      expect(lightExtracted.isLight, isTrue);

      final lightPhoto = PhotoItem(
        id: 'light_1',
        assetPath: 'assets/photos/01.jpg',
        timeLabel: '10:00',
        caption: '日光',
        aspectHint: 'portrait',
        primaryAuraHex: lightExtracted.primaryHex,
        secondaryAuraHex: lightExtracted.secondaryHex,
        highlightAuraHex: lightExtracted.highlightHex,
        isLightTone: lightExtracted.isLight,
      );
      final lightTheme = AdaptivePhotoTheme.fromPhoto(lightPhoto);
      expect(lightTheme.isLight, isTrue);
      expect(lightTheme.statusBarIconBrightness, Brightness.dark);
      expect(
        lightTheme.textPrimary.computeLuminance(),
        lessThan(0.25),
      );
      expect(
        HSVColor.fromColor(lightTheme.surfacePrimary).saturation,
        lessThanOrEqualTo(0.10),
      );

      // 构造 8x8 深海夜蓝像素块
      final darkRgba = Uint8List(8 * 8 * 4);
      for (var i = 0; i < 8 * 8; i++) {
        darkRgba[i * 4] = 18;
        darkRgba[i * 4 + 1] = 44;
        darkRgba[i * 4 + 2] = 96;
        darkRgba[i * 4 + 3] = 255;
      }
      final darkExtracted = PhotoPaletteExtractor.extractFromRgba(
        darkRgba,
        width: 8,
        height: 8,
      );
      expect(darkExtracted.isLight, isFalse);

      final darkPhoto = PhotoItem(
        id: 'dark_1',
        assetPath: 'assets/photos/09.jpg',
        timeLabel: '21:00',
        caption: '夜蓝',
        aspectHint: 'portrait',
        primaryAuraHex: darkExtracted.primaryHex,
        secondaryAuraHex: darkExtracted.secondaryHex,
        highlightAuraHex: darkExtracted.highlightHex,
        isLightTone: darkExtracted.isLight,
      );
      final darkTheme = AdaptivePhotoTheme.fromPhoto(darkPhoto);
      expect(darkTheme.isLight, isFalse);
      expect(darkTheme.statusBarIconBrightness, Brightness.light);
      expect(
        darkTheme.textPrimary.computeLuminance(),
        greaterThan(0.70),
      );
      expect(
        HSLColor.fromColor(darkTheme.surfacePrimary).saturation,
        lessThanOrEqualTo(0.24),
      );
    },
  );

  test(
    'AlbumLibraryStore manages categories, albums, photo moves, and disk persistence',
    () async {
      final files = <String, String>{};
      messenger.setMockMethodCallHandler(_storage, (call) async {
        final args = call.arguments as Map<dynamic, dynamic>?;
        final fileName = (args?['fileName'] as String?) ?? 'default';
        if (call.method == 'read') {
          return files[fileName];
        }
        if (call.method == 'write') {
          files[fileName] = args!['content'] as String;
          return true;
        }
        return null;
      });

      final seed = buildTestSeasideAlbum();
      final store1 = AlbumLibraryStore();
      addTearDown(store1.dispose);
      await store1.load(initialSeedAlbum: seed);

      expect(store1.albums.length, 1);
      expect(store1.hasSeenIntro, isFalse);
      expect(store1.categories, contains('旅行'));

      store1.markIntroSeen();
      store1.updateCoupleLabel('星星 & 阿屿');
      expect(store1.addCategory('胶片'), isTrue);
      expect(store1.addCategory('全部'), isFalse);

      final created = store1.createAlbum(
        title: '周末漫步',
        subtitle: '梧桐树下的午后',
        category: '胶片',
        isPinned: true,
      );
      expect(store1.albums.first.albumId, created.albumId);

      // 跨相册移动照片并更新元信息
      final movingId = seed.photos.first.id;
      store1.movePhotos(
        fromAlbumId: seed.albumId,
        toAlbumId: created.albumId,
        photoIds: <String>[movingId],
      );
      expect(
        store1.albumById(created.albumId)!.photos.map((p) => p.id),
        contains(movingId),
      );
      expect(
        store1.albumById(seed.albumId)!.photos.map((p) => p.id),
        isNot(contains(movingId)),
      );

      store1.updatePhotoMeta(
        albumId: created.albumId,
        photoId: movingId,
        caption: '阳光正好落在肩头',
        location: '安福路',
      );
      expect(
        store1.albumById(created.albumId)!.photos.first.location,
        '安福路',
      );

      // 重命名和删除分类后相册自动保留并清除为未分类（保留在「全部」中）
      expect(store1.renameCategory('胶片', '街拍'), isTrue);
      expect(store1.albumById(created.albumId)!.category, '街拍');
      store1.deleteCategory('街拍');
      expect(store1.albumById(created.albumId)!.category, '');

      await store1.flush();
      expect(files['library_state.json'], isNotNull);

      // 模拟冷启动重建实例，验证持久化数据完整恢复
      final store2 = AlbumLibraryStore();
      addTearDown(store2.dispose);
      await store2.load();
      expect(store2.hasSeenIntro, isTrue);
      expect(store2.coupleLabel, '星星 & 阿屿');
      expect(store2.albumById(created.albumId)?.title, '周末漫步');
      expect(
        store2.albumById(created.albumId)?.photos.first.caption,
        '阳光正好落在肩头',
      );
    },
  );

  test(
    '防脏取色规避暗泥黄与无彩灰，且 ThemeAtmosphere 强制明暗与高定控件反色严格生效',
    () {
      // 1. 构造偏土黄/暖黄像素块 (RGB 210, 185, 95 -> hue ~47deg)
      final yellowRgba = Uint8List(8 * 8 * 4);
      for (var i = 0; i < 8 * 8; i++) {
        yellowRgba[i * 4] = 210;
        yellowRgba[i * 4 + 1] = 185;
        yellowRgba[i * 4 + 2] = 95;
        yellowRgba[i * 4 + 3] = 255;
      }
      final yellowExtracted = PhotoPaletteExtractor.extractFromRgba(
        yellowRgba,
        width: 8,
        height: 8,
      );
      final yellowAccent = Color(
        int.parse('FF${yellowExtracted.highlightHex.substring(1)}', radix: 16),
      );
      final yellowHue = HSLColor.fromColor(yellowAccent).hue;
      expect(yellowHue < 34.0 || yellowHue >= 72.0, isTrue);

      // 2. 构造无彩中灰像素块 -> 回退干枯玫瑰默认强调色（浅底 #B56576）
      final grayRgba = Uint8List(8 * 8 * 4);
      for (var i = 0; i < 8 * 8; i++) {
        grayRgba[i * 4] = 180;
        grayRgba[i * 4 + 1] = 180;
        grayRgba[i * 4 + 2] = 180;
        grayRgba[i * 4 + 3] = 255;
      }
      final grayExtracted = PhotoPaletteExtractor.extractFromRgba(
        grayRgba,
        width: 8,
        height: 8,
      );
      expect(grayExtracted.highlightHex, '#B56576');

      // 3. 强制浅色晨光 / 深色暗房模式
      const samplePhoto = PhotoItem(
        id: 'p_atm',
        assetPath: 'assets/photos/01_window.jpg',
        timeLabel: '12:00',
        caption: '测试',
        aspectHint: 'portrait',
        primaryAuraHex: '#203040',
        secondaryAuraHex: '#402030',
        highlightAuraHex: '#D8B450',
        isLightTone: false,
      );
      final forcedLight = AdaptivePhotoTheme.fromPhoto(
        samplePhoto,
        atmosphere: ThemeAtmosphere.morningLight,
      );
      expect(forcedLight.isLight, isTrue);
      expect(forcedLight.statusBarIconBrightness, Brightness.dark);
      expect(forcedLight.controlActiveBg.computeLuminance(), lessThan(0.1));

      final forcedDark = AdaptivePhotoTheme.fromPhoto(
        samplePhoto,
        atmosphere: ThemeAtmosphere.velvetDark,
      );
      expect(forcedDark.isLight, isFalse);
      expect(forcedDark.statusBarIconBrightness, Brightness.light);
      expect(forcedDark.controlActiveBg.computeLuminance(), greaterThan(0.75));
    },
  );

  test(
    'AlbumLibraryStore 支持纪念日天数、签名、氛围模式持久化以及相册/悄悄话全局搜索',
    () async {
      final files = <String, String>{};
      messenger.setMockMethodCallHandler(_storage, (call) async {
        final args = call.arguments as Map<dynamic, dynamic>?;
        final fileName = (args?['fileName'] as String?) ?? 'default';
        if (call.method == 'read') {
          return files[fileName];
        }
        if (call.method == 'write') {
          files[fileName] = args!['content'] as String;
          return true;
        }
        return null;
      });

      final seed = buildTestSeasideAlbum();
      final store1 = AlbumLibraryStore();
      addTearDown(store1.dispose);
      await store1.load(initialSeedAlbum: seed);

      expect(store1.themeAtmosphere, ThemeAtmosphere.adaptive);
      expect(store1.cycleThemeAtmosphere(), ThemeAtmosphere.morningLight);
      expect(store1.cycleThemeAtmosphere(), ThemeAtmosphere.velvetDark);

      final now = DateTime.now();
      final tenDaysAgo = now.subtract(const Duration(days: 9));
      final formatted =
          '${tenDaysAgo.year.toString().padLeft(4, '0')}.'
          '${tenDaysAgo.month.toString().padLeft(2, '0')}.'
          '${tenDaysAgo.day.toString().padLeft(2, '0')}';

      store1.updateCoupleProfile(
        coupleLabel: '阿白 & 晚晴',
        anniversaryDate: formatted,
        signature: '一起去看下一场日落',
      );
      expect(store1.togetherDays, 10);
      expect(store1.nextMilestoneSummary, isNotNull);

      final albumHits = store1.searchAlbums('海边');
      expect(albumHits, isNotEmpty);

      final firstPhotoId = seed.photos.first.id;
      final whisperHits = store1.searchPhotos(
        '草莓冰淇淋',
        userWhispersByPhotoId: <String, List<WhisperNote>>{
          firstPhotoId: const <WhisperNote>[
            WhisperNote(
              author: '晚晴',
              text: '下次还要一起吃草莓冰淇淋',
              timeLabel: '18:30',
              isUserCreated: true,
            ),
          ],
        },
      );
      expect(whisperHits, hasLength(1));
      expect(whisperHits.first.matchHint, contains('悄悄话'));

      await store1.flush();

      final store2 = AlbumLibraryStore();
      addTearDown(store2.dispose);
      await store2.load();
      expect(store2.themeAtmosphere, ThemeAtmosphere.velvetDark);
      expect(store2.coupleLabel, '阿白 & 晚晴');
      expect(store2.anniversaryDate, formatted);
      expect(store2.coupleSignature, '一起去看下一场日落');
      expect(store2.togetherDays, 10);
    },
  );

  test(
    'AlbumLibraryStore.resolveTodayCapsule 过滤未知拍摄时间并精确聚合往年今日与里程碑',
    () async {
      final emptyStore = AlbumLibraryStore();
      addTearDown(emptyStore.dispose);
      await emptyStore.load();
      expect(
        emptyStore.resolveTodayCapsule(now: DateTime(2026, 12, 4)),
        isNull,
      );

      final seed = buildTestSeasideAlbum();
      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load(initialSeedAlbum: seed);

      // 无可信往年今日且未设置纪念日时返回 null
      expect(store.resolveTodayCapsule(now: DateTime(2026, 12, 4)), isNull);

      // takenTimeSource 为 unknown 或 null 时必须排除
      final unknownPhoto = PhotoItem(
        id: 'unknown_source_photo',
        assetPath: seed.photos.first.assetPath,
        timeLabel: '14:00',
        caption: '未知时间照片',
        aspectHint: 'portrait',
        dateLabel: '2024.12.04',
        takenTimeSource: 'unknown',
      );
      store.createAlbum(
        title: '未知时间',
        category: '日常',
        initialPhotos: <PhotoItem>[unknownPhoto],
      );
      expect(store.resolveTodayCapsule(now: DateTime(2026, 12, 4)), isNull);

      // 可信 EXIF 往年今日照片精确命中
      final pastPhoto = PhotoItem(
        id: 'on_this_day_photo',
        assetPath: seed.photos.first.assetPath,
        timeLabel: '15:20',
        caption: '初雪落在了围巾上',
        aspectHint: 'portrait',
        dateLabel: '2024.12.04',
        takenTimeSource: 'exif',
      );
      store.createAlbum(
        title: '初雪那日',
        category: '纪念日',
        initialPhotos: <PhotoItem>[pastPhoto],
      );

      final onThisDay = store.resolveTodayCapsule(now: DateTime(2026, 12, 4));
      expect(onThisDay, isNotNull);
      expect(onThisDay!.kind, MemoriesCapsuleKind.onThisDay);
      expect(onThisDay.badgeLabel, '往年今日');
      expect(onThisDay.yearsSpanned, <int>[2024]);
      expect(onThisDay.entries.map((e) => e.photo.id), <String>[
        'on_this_day_photo',
      ]);
      expect(onThisDay.subtitle, contains('2 年前的今天'));

      // 同日命中日历周年时合并为 combined 胶囊
      store.updateCoupleProfile(anniversaryDate: '2025.12.04');
      final combined = store.resolveTodayCapsule(now: DateTime(2026, 12, 4));
      expect(combined, isNotNull);
      expect(combined!.kind, MemoriesCapsuleKind.combined);
      expect(combined.anniversaryYears, 1);
      expect(combined.badgeLabel, '相爱 1 周年 · 往年今日');
    },
  );
}
