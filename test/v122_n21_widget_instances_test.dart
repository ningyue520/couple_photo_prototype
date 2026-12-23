import 'dart:async';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/widget_instance_binding_section.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

PhotoItem photo(String id) => PhotoItem(
  id: id,
  assetPath: '/data/user_photos/$id.jpg',
  timeLabel: '',
  caption: id,
  aspectHint: 'portrait',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('n21/test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late AlbumLibraryStore library;
  late RitualsStore store;
  late AlbumModel cats, trips;
  late String birthday;
  late List<Map<String, Object?>> live;
  late List<Map> writes;

  setUp(() {
    library = AlbumLibraryStore();
    const storage = MethodChannel('n21/rituals-storage');
    String? saved;
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'writeDetailed') {
        saved = call.arguments['content'] as String;
        return {'ok': true};
      }
      return {'ok': true, 'exists': saved != null, 'content': saved};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    store = RitualsStore(storageChannel: storage, widgetChannel: channel);
    cats = library.createAlbum(
      title: '猫咪',
      initialPhotos: [photo('cat'), photo('kitten')],
    );
    trips = library.createAlbum(
      title: '旅行',
      initialPhotos: [photo('trip'), photo('sea')],
    );
    birthday = library.addAnniversary(title: '生日', date: '2020-04-19').id;
    live = [
      {'widgetId': 101, 'size': '2x2'},
      {'widgetId': 102, 'size': '4x2'},
      {'widgetId': 103, 'size': '4x4'},
    ];
    writes = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listWidgetInstances') return live;
      if (call.method == 'syncWidgetSnapshot') {
        final payload = call.arguments as Map;
        writes.add(payload);
        final overrides = payload['perWidgetOverrides'] as Map? ?? {};
        for (final item in live) {
          final config = overrides[item['widgetId'].toString()] as Map?;
          for (final key in ['albumId', 'anniversaryId', 'deliveryPriority']) {
            item[key] = config?[key];
          }
        }
        return true;
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    store.dispose();
    library.dispose();
  });

  test(
    'three launchers, serialized changes, hidden photos and delivery rules',
    () async {
      store.widgetDeliveryProvider = () =>
          (albumId: trips.albumId, photoIds: {'sea'}, note: '海风');
      final a = WidgetInstanceBinding(
        widgetId: 101,
        size: '2x2',
        albumId: cats.albumId,
        anniversaryId: birthday,
        deliveryPriority: false,
      );
      final b = WidgetInstanceBinding(
        widgetId: 102,
        size: '4x2',
        albumId: trips.albumId,
        deliveryPriority: true,
      );
      expect(
        await Future.wait([
          store.publishWidgetSnapshot(library, change: a),
          store.publishWidgetSnapshot(library, change: b),
        ]),
        [true, true],
      );
      Map snapshot(int id) =>
          writes.last['perWidgetOverrides'][id.toString()]['snapshot'] as Map;
      expect(
        writes.last['perWidgetOverrides'].keys,
        unorderedEquals(['101', '102']),
      );
      expect(snapshot(101)['photos'].map((p) => p['id']), ['cat', 'kitten']);
      expect(snapshot(101)['nearestAnniversaryTitle'], contains('生日'));
      expect(snapshot(101)['showTogetherDays'], isFalse);
      expect(snapshot(102)['photos'].first['id'], 'sea');
      expect(snapshot(102)['photos'].first['widgetDelivery'], isTrue);
      expect(snapshot(102)['photos'].first['albumId'], trips.albumId);
      store.setHiddenPhotoIdsProvider(() => {'cat', 'sea'});
      await store.publishWidgetSnapshot(library);
      for (final pool in [writes.last, snapshot(101), snapshot(102)]) {
        expect(
          (pool['photos'] as List).any((p) => ['cat', 'sea'].contains(p['id'])),
          isFalse,
        );
      }
      expect(snapshot(101)['photos'].single['id'], 'kitten');
      await store.updateWidgetPreference(
        store.widgetPreference.copyWith(privacyTextOnly: true),
      );
      await store.publishWidgetSnapshot(library);
      for (final pool in [writes.last, snapshot(101), snapshot(102)]) {
        expect(pool['photos'], isEmpty);
      }
      live.removeAt(0);
      expect(await store.publishWidgetSnapshot(library, change: a), isFalse);
      await store.publishWidgetSnapshot(library);
      expect(writes.last['perWidgetOverrides'].keys, ['102']);
      expect(
        await store.publishWidgetSnapshot(
          library,
          change: const WidgetInstanceBinding(widgetId: 102, size: '4x2'),
        ),
        isTrue,
      );
      expect(writes.last.containsKey('perWidgetOverrides'), isFalse);
    },
  );

  test(
    'removed sources revert to global; malformed launcher ids are rejected',
    () async {
      final data = store.buildWidgetSnapshot(
        library,
        instances: const [
          WidgetInstanceBinding(
            widgetId: 103,
            size: '4x4',
            albumId: 'gone',
            anniversaryId: 'removed',
          ),
        ],
      );
      expect(data.containsKey('perWidgetOverrides'), isFalse);
      live.addAll([
        {'widgetId': -1, 'size': '2x2'},
        {'widgetId': 3, 'size': '8x8'},
        live.first,
      ]);
      expect((await store.listWidgetInstances()).length, 3);
    },
  );

  test(
    'sealed capsule attachments are excluded from every widget pool',
    () async {
      store.widgetDeliveryProvider = () =>
          (albumId: cats.albumId, photoIds: {'cat'}, note: 'private');
      final capsule = await store.addTimeCapsule(
        title: 'surprise',
        body: 'private',
        unlockAt: DateTime.now().add(const Duration(days: 1)),
        attachedPhotoPaths: [cats.photos.first.assetPath],
      );
      final binding = WidgetInstanceBinding(
        widgetId: 101,
        size: '2x2',
        albumId: cats.albumId,
      );
      Map build() => store.buildWidgetSnapshot(library, instances: [binding]);
      void check(bool excluded) {
        final snapshot = build();
        final override =
            snapshot['perWidgetOverrides']['101']['snapshot'] as Map;
        for (final pool in [snapshot, override]) {
          final ids = (pool['photos'] as List).map((p) => p['id']);
          expect(ids.contains('cat'), !excluded);
        }
      }

      check(true);
      await store.openTimeCapsule(capsule.id, early: true);
      check(false);
    },
  );

  test(
    'sealing refreshes widgets while the state write is still pending',
    () async {
      const storage = MethodChannel('n21/delayed-storage');
      final writeStarted = Completer<void>();
      final releaseWrite = Completer<void>();
      final snapshotSent = Completer<void>();
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'writeDetailed') {
          if (!writeStarted.isCompleted) writeStarted.complete();
          await releaseWrite.future;
          return true;
        }
        return null;
      });
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'listWidgetInstances') return live;
        if (call.method == 'syncWidgetSnapshot') {
          final payload = call.arguments as Map;
          expect(
            (payload['photos'] as List).any((p) => p['id'] == 'cat'),
            isFalse,
          );
          if (!snapshotSent.isCompleted) snapshotSent.complete();
          return true;
        }
        return true;
      });
      store.dispose();
      store = RitualsStore(storageChannel: storage, widgetChannel: channel);
      await store.load();
      var finished = false;
      final sealing = store
          .addTimeCapsule(
            title: 'surprise',
            body: 'private',
            unlockAt: DateTime.now().add(const Duration(days: 1)),
            attachedPhotoPaths: [cats.photos.first.assetPath],
            libraryStore: library,
          )
          .then((_) => finished = true);
      await writeStarted.future.timeout(const Duration(seconds: 5));
      await snapshotSent.future.timeout(const Duration(seconds: 5));
      expect(finished, isFalse);
      releaseWrite.complete();
      await sealing;
      messenger.setMockMethodCallHandler(storage, null);
    },
  );

  test('a rejected seal restores the previous widget photo pool', () async {
    const storage = MethodChannel('n21/rejected-storage');
    final release = Completer<void>();
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'writeDetailed') {
        await release.future;
        return {'ok': false};
      }
      return {'ok': true, 'exists': false};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    store.dispose();
    store = RitualsStore(storageChannel: storage, widgetChannel: channel);
    await store.load();
    final hidden = Completer<void>();
    final visible = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'listWidgetInstances') return live;
      if (call.method == 'syncWidgetSnapshot') {
        final photos = call.arguments['photos'] as List;
        visible.add(photos.any((photo) => photo['id'] == 'cat'));
        if (!hidden.isCompleted) hidden.complete();
      }
      return true;
    });
    final pending = store.addTimeCapsule(
      title: 'surprise',
      body: 'private',
      unlockAt: DateTime.now().add(const Duration(days: 1)),
      attachedPhotoPaths: [cats.photos.first.assetPath],
      libraryStore: library,
    );
    await hidden.future.timeout(const Duration(seconds: 5));
    expect(visible, [false]);
    expect(store.timeCapsules, isEmpty);
    release.complete();
    await expectLater(pending, throwsA(isA<CapsulePersistenceException>()));
    expect(visible.last, isTrue);
    expect(store.timeCapsules, isEmpty);
  });

  test('clock switches default off and persist independently', () {
    final defaults = LibraryThemePreferences.fromJson({});
    expect(defaults.clockChargingAutoEnabled, isFalse);
    expect(defaults.clockAnniversaryEnabled, isFalse);
    final saved = defaults.copyWith(
      clockChargingAutoEnabled: true,
      clockAnniversaryEnabled: true,
    );
    final restored = LibraryThemePreferences.fromJson(saved.toJsonFields());
    expect(restored.clockChargingAutoEnabled, isTrue);
    expect(
      restored
          .copyWith(clockChargingAutoEnabled: false)
          .clockAnniversaryEnabled,
      isTrue,
    );
  });

  testWidgets(
    'only multiple active widgets show controls and a selection saves to one ID',
    (tester) async {
      store.dispose();
      store = RitualsStore(widgetChannel: channel);
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Widget page(int key) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: WidgetInstanceBindingSection(
              key: ValueKey(key),
              library: library,
              rituals: store,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.warmPaper,
              ),
            ),
          ),
        ),
      );
      final rest = live.sublist(1);
      live.removeRange(1, live.length);
      await tester.pumpWidget(page(1));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const Key('widget_instance_bindings'));
      expect(toggle, findsNothing);
      live.addAll(rest);
      await tester.pumpWidget(page(2));
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('widget_binding_101_album')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('猫咪').last);
      await tester.pumpAndSettle();
      expect(live.first['albumId'], cats.albumId);
      expect(live[1]['albumId'], isNull);
      expect(find.byKey(const Key('widget_reset_101')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
