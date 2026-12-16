import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/offline_vision_service.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'v12_2_stage2_n18_date_city_sync_e2e_test.dart' hide main;

void main() {
  installStorage();
  test('photo search intersects current city and tags including pinyin', () {
    final store = library();
    addTearDown(store.dispose);
    final photo = makePhoto(
      'p',
      location: '上海',
    ).copyWith(customTags: const ['初次约会'], fineTags: const ['樱花']);
    store.createAlbum(title: '相册', initialPhotos: [photo]);
    expect(
      store.searchPhotos('上海 樱花').map((x) => x.entry.photo.id),
      contains('p'),
    );
    expect(
      store.searchPhotos('上海 chuciyuehui').map((x) => x.entry.photo.id),
      contains('p'),
    );
    expect(store.searchPhotos('北京 樱花'), isEmpty);
  });

  testWidgets('mixed OCR checks current metadata and excludes missing photos', (
    tester,
  ) async {
    const channel = MethodChannel('couple_photo_prototype/vision_index');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'querySearchIndex') {
        final query = (call.arguments as Map)['query'];
        return {
          'ok': true,
          'engine': 'fts5',
          'matches': query == '上海 南站'
              ? [
                  for (final id in ['current', 'stale', 'missing', 'private', 'replaced'])
                    {
                      'photoId': id,
                      'albumId': '',
                      'matchedField': 'ocrText',
                      'ocrMatchedTermIndexes': [1],
                      'indexedSha256': 'a' * 64,
                    },
                ]
              : [
                  for (final id in ['current','replaced','stale'])
                    {
                      'photoId':id, 'albumId':'', 'matchedField':'ocrText',
                      if (id != 'stale') 'indexedSha256':'a' * 64,
                    },
                ],
        };
      }
      return {'ok': true, 'engine': 'fts5'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    OfflineVisionService.instance.setEnabled(true);
    await OfflineVisionService.instance.resume();
    final store = library();
    final interactions = MemoryInteractionStore(useDetailedStorage: false);
    addTearDown(store.dispose);
    addTearDown(interactions.dispose);
    store.createAlbum(
      title: '相册',
      initialPhotos: [
        makePhoto('current', location: '上海', sha256: 'a' * 64),
        makePhoto('stale', location: '北京', sha256: 'a' * 64),
        makePhoto('private', location: '上海', sha256: 'a' * 64, assetPath: '/data/user_vault/private.wyv'),
        makePhoto('replaced', location: '上海', sha256: 'b' * 64),
      ],
    );
    final theme = AdaptivePhotoTheme.fromGalleryTheme(
      themeId: GalleryThemeId.warmPaper,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: ElevatedButton(
              key: const Key('open'),
              onPressed: () => showMemorySearchSheet(
                ctx,
                libraryStore: store,
                interactionStore: interactions,
                theme: theme,
                onOpenAlbum: (_) {},
                onOpenPhoto: (_, _) {},
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('memory_search_input')),
      '上海 南站',
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.byKey(const ValueKey('search_result_current')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_result_stale')), findsNothing);
    expect(find.byKey(const ValueKey('search_result_missing')), findsNothing);
    expect(find.byKey(const ValueKey('search_result_private')), findsNothing);
    expect(find.byKey(const ValueKey('search_result_replaced')), findsNothing);
    await tester.enterText(find.byKey(const Key('memory_search_input')), '南站');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.byKey(const ValueKey('search_result_current')), findsOneWidget);
    expect(find.byKey(const ValueKey('search_result_replaced')), findsNothing);
    expect(find.byKey(const ValueKey('search_result_stale')), findsNothing);
  });
}
