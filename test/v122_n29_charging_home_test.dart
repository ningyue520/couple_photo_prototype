import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:couple_photo_prototype/pages/tablet_clock_album_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'charging idle opens a clock and any touch or background closes it',
    (tester) async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel('couple_photo_prototype/envelope'),
        (_) async => null,
      );
      const charging = EventChannel('couple_photo_prototype/charging_state');
      MockStreamHandlerEventSink? power;
      messenger.setMockStreamHandler(
        charging,
        MockStreamHandler.inline(
          onListen: (_, sink) {
            power = sink;
            sink.success(true);
          },
          onCancel: (_) {
            power = null;
          },
        ),
      );
      for (final name in [
        'storage',
        'media',
        'local_gallery',
        'sound',
        'haptics',
        'rituals_widget',
        'system_ux',
        'wakelock',
      ]) {
        messenger.setMockMethodCallHandler(
          MethodChannel('couple_photo_prototype/$name'),
          (call) async {
            if (call.method == 'read') return null;
            return true;
          },
        );
      }
      final library = AlbumLibraryStore();
      final interaction = MemoryInteractionStore();
      final rituals = RitualsStore();
      await library.load(initialSeedAlbum: buildTestSeasideAlbum());
      await interaction.load();
      await rituals.load();
      library.setClockChargingAutoEnabled(true);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(
        MaterialApp(
          home: HomeShellPage(
            libraryStore: library,
            interactionStore: interaction,
            ritualsStore: rituals,
          ),
        ),
      );
      await tester.pump();
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final homeContext = tester.element(find.byType(HomeShellPage));
      showDialog<void>(
        context: homeContext,
        builder: (_) => const AlertDialog(content: Text('settings open')),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 181));
      expect(find.byType(TabletClockAlbumPage), findsNothing);
      Navigator.of(homeContext).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(seconds: 179));
      expect(power, isNotNull);
      expect(find.byType(TabletClockAlbumPage), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TabletClockAlbumPage), findsOneWidget);
      await tester.tapAt(const Offset(200, 300));
      await tester.pump();
      expect(find.byType(TabletClockAlbumPage), findsNothing);
      await tester.pump(const Duration(seconds: 180));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(TabletClockAlbumPage), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.byType(TabletClockAlbumPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      library.dispose();
      interaction.dispose();
      rituals.dispose();
      messenger.setMockStreamHandler(charging, null);
    },
  );
}
