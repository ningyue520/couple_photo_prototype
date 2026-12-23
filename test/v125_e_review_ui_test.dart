import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:couple_photo_prototype/services/guest_showcase_lock_controller.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/gallery_settings_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const backup = MethodChannel('v125_review_ui_backup');
  const vault = MethodChannel('couple_photo_prototype/vault');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var locked = false;
  var pending = true;
  var resolveCalls = 0;
  var reportReads = 0;
  late AlbumLibraryStore library;
  late MemoryInteractionStore interactions;

  setUp(() async {
    locked = false;
    pending = true;
    resolveCalls = 0;
    reportReads = 0;
    messenger.setMockMethodCallHandler(
      vault,
      (call) async => call.method == 'guestStatus' ? {'locked': locked} : null,
    );
    messenger.setMockMethodCallHandler(backup, (call) async {
      if (call.method == 'getPendingImportReview') {
        return pending ? 'opaque-handle' : null;
      }
      if (call.method == 'resolvePendingImportReview') {
        expect((call.arguments as Map)['reviewId'], 'opaque-handle');
        resolveCalls++;
        pending = false;
        return true;
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/storage'),
      (call) async {
        if (call.method == 'readDetailed') {
          if ((call.arguments as Map)['fileName'] ==
              'import_report_history.json') {
            reportReads++;
          }
          return {'ok': true, 'exists': false};
        }
        return null;
      },
    );
    await GuestShowcaseLockController.instance.restore();
    library = AlbumLibraryStore();
    interactions = MemoryInteractionStore();
    await library.load();
    await interactions.load();
  });
  tearDown(() {
    library.dispose();
    interactions.dispose();
    messenger.setMockMethodCallHandler(vault, null);
    messenger.setMockMethodCallHandler(backup, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('couple_photo_prototype/storage'),
      null,
    );
  });
  Future<void> openSettings(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              key: const Key('open_review_settings'),
              onPressed: () => showGallerySettingsSheet(
                context,
                libraryStore: library,
                interactionStore: interactions,
                theme: AdaptivePhotoTheme.fallbackLight,
                backupService: BackupArchiveService(channel: backup),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open_review_settings')));
    await tester.pumpAndSettle();
  }

  testWidgets('user confirms retained records then reports refresh', (
    tester,
  ) async {
    await openSettings(tester);
    final entry = find.byKey(const Key('settings_pending_import_review'));
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    expect(find.textContaining('可能包含旧图库的记录'), findsOneWidget);
    expect(resolveCalls, 0);
    final previousReads = reportReads;
    await tester.tap(find.byKey(const Key('pending_import_review_confirm')));
    await tester.pumpAndSettle();
    expect(resolveCalls, 1);
    expect(reportReads, greaterThan(previousReads));
    expect(entry, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('guest lock hides entry and invalidates an open confirmation', (
    tester,
  ) async {
    await openSettings(tester);
    final entry = find.byKey(const Key('settings_pending_import_review'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    locked = true;
    await GuestShowcaseLockController.instance.restore();
    await tester.pumpAndSettle();
    expect(entry, findsNothing);
    expect(find.textContaining('可能包含旧图库的记录'), findsNothing);
    expect(
      find.byKey(const Key('pending_import_review_confirm')),
      findsNothing,
    );
    expect(resolveCalls, 0);
    locked = false;
    await GuestShowcaseLockController.instance.restore();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending_import_review_dialog')), findsNothing);
    expect(resolveCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('lock cycle between frames invalidates the review dialog', (
    tester,
  ) async {
    await openSettings(tester);
    final entry = find.byKey(const Key('settings_pending_import_review'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    final confirm = find.byKey(const Key('pending_import_review_confirm'));
    expect(confirm, findsOneWidget);
    locked = true;
    await GuestShowcaseLockController.instance.restore();
    locked = false;
    await GuestShowcaseLockController.instance.restore();
    await tester.pumpAndSettle();
    expect(confirm, findsNothing);
    expect(resolveCalls, 0);
    expect(entry, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('native refusal retains the review action and records', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(backup, (call) async {
      if (call.method == 'getPendingImportReview') return 'opaque-handle';
      if (call.method == 'resolvePendingImportReview') {
        resolveCalls++;
        return false;
      }
      return null;
    });
    await openSettings(tester);
    final entry = find.byKey(const Key('settings_pending_import_review'));
    await tester.ensureVisible(entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('pending_import_review_confirm')));
    await tester.pumpAndSettle();
    expect(resolveCalls, 1);
    expect(entry, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('no pending review and older native method hide the action', (
    tester,
  ) async {
    pending = false;
    await openSettings(tester);
    expect(
      find.byKey(const Key('settings_pending_import_review')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    messenger.setMockMethodCallHandler(
      backup,
      (_) async => throw MissingPluginException(),
    );
    await openSettings(tester);
    expect(
      find.byKey(const Key('settings_pending_import_review')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
