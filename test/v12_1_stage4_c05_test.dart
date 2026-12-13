import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/smart_trip_cluster_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/smart_album_preview_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const storage = MethodChannel('couple_photo_prototype/storage');
  const media = MethodChannel('couple_photo_prototype/media');
  final theme = AdaptivePhotoTheme.fromGalleryTheme(
    themeId: GalleryThemeId.warmPaper,
    ambientTintEnabled: false,
  );
  late AlbumLibraryStore library;
  late MemoryInteractionStore memory;
  Future<void> seed() async {
    messenger.setMockMethodCallHandler(
      storage,
      (call) async => call.method == 'read' ? null : true,
    );
    library = AlbumLibraryStore();
    memory = MemoryInteractionStore();
    await library.load();
    await memory.load();
    await RecentMemorySearches.clear();
    final now = DateTime.now();
    for (final name in ['a', 'b']) {
      library.createAlbum(
        title: name,
        initialPhotos: [
          for (var day = 0; day < 4; day++)
            for (var i = 0; i < 3; i++)
              PhotoItem(
                id: '$name$day$i',
                assetPath: '/data/files/user_photos/$name$day$i.photo',
                aspectHint: 'portrait',
                timeLabel: '12:00',
                caption: '海边 $day',
                location: '杭州',
                takenAtMs: now
                    .subtract(Duration(days: day * 6, minutes: i))
                    .millisecondsSinceEpoch,
                mediaType: day == 0 && i == 0 ? 'motion_photo' : 'still',
              ),
        ],
      );
    }
  }

  tearDown(() {
    library.dispose();
    memory.dispose();
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(media, null);
  });

  List<SmartAlbumSuggestion> suggestions() =>
      SmartTripClusterService.recentSuggestions(library, hiddenPhotoIds: {});

  Future<Future<void> Function(Finder)> openSearch(
    WidgetTester tester, {
    VoidCallback? onOpen,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMemorySearchSheet(
                context,
                libraryStore: library,
                interactionStore: memory,
                theme: theme,
                onOpenAlbum: (_) {},
                onOpenPhoto: (_, _) => onOpen?.call(),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.text('open'));
    return tap;
  }

  test(
    'Three independent suggestions replace only the dismissed cluster',
    () async {
      await seed();
      final original = suggestions();
      expect(original, hasLength(3));
      library.dismissSmartCluster(original[1].clusterId);
      expect(suggestions().take(2).map((e) => e.clusterId), [
        original.first.clusterId,
        original.last.clusterId,
      ]);
      expect(suggestions(), hasLength(3));
      final entries = smartPreviewEntries(library, original.first, {'a00'});
      expect(entries.any((entry) => entry.photo.id == 'a00'), isFalse);
    },
  );

  test(
    'Recent terms deduplicate, cap at five and survive automatic cleanup only',
    () async {
      await seed();
      for (final term in ['1', '2', '3', '4', '5', '6', ' 2 ', '  ']) {
        await RecentMemorySearches.submit(term);
      }
      await MediaImportService.instance.purgeOrphanMedia(
        {},
        clearSearchHistory: false,
      );
      expect(RecentMemorySearches.terms.value, ['2', '6', '5', '4', '3']);
      await MediaImportService.instance.purgeOrphanMedia({});
      expect(RecentMemorySearches.terms.value, isEmpty);
    },
  );

  testWidgets(
    'Swipe to a second suggestion, private by default, edit its selection and title',
    (tester) async {
      await seed();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 700);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final items = suggestions();
      SmartAlbumSelection? result;
      String? active;
      bool? shared;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: TextScaler.linear(1.5)),
                child: SmartAlbumCarousel(
                  suggestions: items,
                  theme: theme,
                  isPaired: true,
                  dpr: 1,
                  onDismiss: (_) {},
                  onCreate: (item, share) {
                    active = item.clusterId;
                    shared = share;
                  },
                  onPreview: (item, share) async {
                    result = await showSmartAlbumPreview(
                      context,
                      theme: theme,
                      suggestion: item,
                      library: library,
                      space: null,
                      hiddenIds: () => {},
                      canShare: false,
                      share: share,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.drag(find.byType(PageView), const Offset(-280, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('一键建册'));
      expect(active, items[1].clusterId);
      expect(shared, isFalse);
      await tester.tap(find.text('预览选片'));
      await tester.pumpAndSettle();
      for (final id in items[1].photoIds.take(2)) {
        await tester.tap(find.byKey(ValueKey('preview_$id')));
        await tester.pump();
      }
      await tester.enterText(find.byType(TextFormField), '  海边假日  ');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      final extra = find.byKey(const ValueKey('preview_a00'));
      await tester.ensureVisible(extra);
      await tester.tap(extra);
      await tester.pumpAndSettle();
      expect(find.text('建册 · 5 张'), findsOneWidget);
      await tester.tap(extra);
      await tester.pumpAndSettle();
      await tester.drag(
        find.byType(CustomScrollView).last,
        const Offset(0, 600),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .controller
            .text
            .trim(),
        '海边假日',
      );
      await tester.pump();
      await tester.tap(find.text('建册 · 4 张'));
      await tester.pumpAndSettle();
      expect(result?.ids, unorderedEquals(items[1].photoIds.skip(2)));
      expect(result?.title, '海边假日');
      expect(result?.share, isFalse);
    },
  );

  testWidgets(
    'Only a submitted public query appears in recents and a deleted note drops its selection',
    (tester) async {
      await seed();
      memory.addWhisper(photoId: 'a00', author: '我', text: '湖畔聚餐');
      final tap = await openSearch(tester);

      final field = find.byKey(const Key('memory_search_input'));
      await tester.enterText(field, '湖畔聚餐');
      await tester.pumpAndSettle(const Duration(milliseconds: 150));
      expect(RecentMemorySearches.terms.value, isEmpty);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(RecentMemorySearches.terms.value, ['湖畔聚餐']);
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      await tap(find.byType(ActionChip).first);
      final result = find.byKey(const Key('search_result_a00'));
      await tester.ensureVisible(result);
      await tester.longPress(result);
      await tester.pumpAndSettle();
      expect(find.byTooltip('退出多选'), findsOneWidget);
      memory.removePhotoInteractions(['a00']);
      await tester.pumpAndSettle();
      expect(find.byTooltip('退出多选'), findsNothing);
      await tester.enterText(field, '');
      await tester.pumpAndSettle();
      expect(find.text('湖畔聚餐'), findsNothing);
    },
  );

  testWidgets(
    'Collect filtered results in the selected album and keep other photos in place',
    (tester) async {
      await seed();
      final target = library.createAlbum(title: '目的相册');
      final tap = await openSearch(tester);

      await tap(find.byKey(const Key('search_facet_motion_chip')));
      final result = find.byKey(const Key('search_result_a00'));
      await tester.ensureVisible(result);
      await tester.longPress(result);
      await tester.pumpAndSettle();
      await tap(find.text('全选结果'));
      await tap(find.text('收入相册'));
      await tap(find.text('目的相册'));
      expect(
        library.albumById(target.albumId)?.photos.map((photo) => photo.id),
        unorderedEquals(['a00', 'b00']),
      );
      expect(
        library.orderedPhotoEntries
            .where((entry) => entry.photo.id == 'a01')
            .single
            .album
            .title,
        'a',
      );
      expect(find.byTooltip('退出多选'), findsNothing);
    },
  );

  for (final width in [390.0, 920.0]) {
    testWidgets(
      'Motion chip without typing supports long press, share, deselect and open at $width',
      (tester) async {
        await seed();
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 850);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var opens = 0;
        List<dynamic>? sent;
        messenger.setMockMethodCallHandler(media, (call) async {
          if (call.method == 'shareFiles') {
            sent = call.arguments['filePaths'] as List;
          }
          return {'ok': true};
        });
        final tap = await openSearch(tester, onOpen: () => opens++);
        await tap(find.byKey(const Key('search_facet_motion_chip')));
        final first = find.byKey(const Key('search_result_a00'));
        await tester.ensureVisible(first);
        await tester.pumpAndSettle();
        await tester.longPress(first);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '去拼图'))
              .onPressed,
          isNull,
        );
        await tap(find.text('全选结果'));
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '去拼图'))
              .onPressed,
          isNotNull,
        );
        await tap(find.text('系统分享'));
        expect(
          sent,
          unorderedEquals([
            '/data/files/user_photos/a00.photo',
            '/data/files/user_photos/b00.photo',
          ]),
        );
        expect(opens, 0);
        await tap(find.byTooltip('退出多选'));
        await tap(first);
        expect(opens, 1);
        expect(RecentMemorySearches.terms.value, isEmpty);
      },
    );
  }
}
