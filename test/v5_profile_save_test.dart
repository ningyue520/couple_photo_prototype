import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/album_action_sheets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _storage = MethodChannel('couple_photo_prototype/storage');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(_storage, null));

  testWidgets('profile stays open after a failed write and retries', (
    tester,
  ) async {
    var writes = 0;
    messenger.setMockMethodCallHandler(_storage, (call) async {
      if (call.method == 'read') return null;
      return ++writes > 1;
    });
    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load(
      initialSeedAlbum: const AlbumModel(
        albumId: 'archive',
        title: 'Archive',
        date: '',
        subtitle: '',
        coupleLabel: 'Before',
        coverPhotoId: '',
        closingLine: '',
        photos: [],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () => showCoupleLabelDialog(
                  context,
                  libraryStore: store,
                  theme: AdaptivePhotoTheme.fallbackDark,
                ),
                child: const Text('Open profile'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open profile'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('couple_self_name_field')),
      'After',
    );
    await tester.ensureVisible(find.byKey(const Key('couple_profile_save_btn')));
    await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
    await tester.pumpAndSettle();
    expect(find.text('档案尚未保存，请重试。'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('couple_self_name_field')),
        matching: find.text('After'),
      ),
      findsOneWidget,
    );
    expect(writes, 1);

    await tester.ensureVisible(find.byKey(const Key('couple_profile_save_btn')));
    await tester.tap(find.byKey(const Key('couple_profile_save_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('couple_anniversary_sheet')), findsNothing);
    expect(store.coupleLabel, 'After & 你');
    expect(writes, 2);
  });
}
