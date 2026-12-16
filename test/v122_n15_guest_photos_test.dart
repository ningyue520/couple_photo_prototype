import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/guest_showcase_photos.dart';
import 'package:couple_photo_prototype/services/sync/media_reference_guard.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _player = MethodChannel('couple_photo_prototype/motion_player');
const _events = EventChannel('couple_photo_prototype/motion_player_events');

String _imagePath = '';
PhotoItem _photo(String id, {bool live = false}) => PhotoItem(
  id: id,
  assetPath: _imagePath,
  timeLabel: '',
  caption: 'private text',
  aspectHint: 'portrait',
  mediaType: live ? 'motion_photo' : null,
  motionVideoPath: live ? '/private/user_photos/$id.motion.mp4' : null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  MockStreamHandlerEventSink? sink;
  final calls = <MethodCall>[];
  late Directory imageDirectory;

  setUpAll(() async {
    imageDirectory = await Directory.systemTemp.createTemp('guest_photo_test_');
    _imagePath = '${imageDirectory.path}/test.png';
    await File(_imagePath).writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAG0lEQVR4nGP0qtj5X4jhBwMuzMLAw4AXDA8FALkYCjJo7pkaAAAAAElFTkSuQmCC',
      ),
    );
  });
  tearDownAll(() async {
    await File(_imagePath).delete();
    await imageDirectory.delete();
  });

  setUp(() {
    calls.clear();
    messenger.setMockMethodCallHandler(_player, (call) async {
      calls.add(call);
      if (call.method == 'prepare') {
        return {
          'textureId': 77,
          'width': 640,
          'height': 480,
          'durationMs': 1200,
        };
      }
      return true;
    });
    messenger.setMockStreamHandler(
      _events,
      MockStreamHandler.inline(
        onListen: (_, eventSink) {
          sink = eventSink;
        },
        onCancel: (_) {
          sink = null;
        },
      ),
    );
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_player, null);
    messenger.setMockStreamHandler(_events, null);
  });

  testWidgets('only supplied photos remain reachable after shrinking', (
    tester,
  ) async {
    final readers = MediaReferenceGuard.activeReaders.value;
    Widget page(List<PhotoItem> photos) => MaterialApp(
      home: Scaffold(
        body: GuestShowcasePhotos(photos: photos, initialId: 'b'),
      ),
    );
    await tester.pumpWidget(page([_photo('a'), _photo('b'), _photo('c')]));
    await tester.pump();
    expect(MediaReferenceGuard.activeReaders.value, readers + 1);
    expect(find.byKey(const ValueKey('guest_photo_b')), findsOneWidget);
    expect(find.text('private text'), findsNothing);
    await tester.pumpWidget(page([_photo('c')]));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('guest_photo_b')), findsNothing);
    expect(find.byKey(const ValueKey('guest_photo_c')), findsOneWidget);
    final image = tester.widget<ExtendedImage>(find.byType(ExtendedImage));
    expect(image.mode, ExtendedImageMode.gesture);
    final first = await tester.startGesture(
      const Offset(350, 300),
      pointer: 11,
    );
    final second = await tester.startGesture(
      const Offset(450, 300),
      pointer: 12,
    );
    await first.moveBy(const Offset(-30, 0));
    await second.moveBy(const Offset(30, 0));
    await first.up();
    await second.up();
    await tester.pump();
    await tester.drag(
      find.byKey(const ValueKey('guest_photo_c')),
      const Offset(500, 0),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('guest_photo_c')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(MediaReferenceGuard.activeReaders.value, readers);
  });

  testWidgets('long press starts audio and leaving releases the texture', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GuestShowcasePhotos(
            photos: [_photo('a', live: true), _photo('b')],
            initialId: 'a',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.longPress(find.byKey(const ValueKey('guest_photo_a')));
    await tester.pump();
    final prepare = calls.singleWhere((call) => call.method == 'prepare');
    expect((prepare.arguments as Map)['muted'], false);
    expect((prepare.arguments as Map)['looping'], false);
    expect(find.byType(Texture), findsNothing);
    expect(calls.any((call) => call.method == 'play'), true);
    sink!.success({'textureId': 77, 'type': 'first_frame'});
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(
      find.byType(Texture),
      findsOneWidget,
      reason: calls.map((c) => c.method).join(','),
    );
    await tester.drag(
      find.byKey(const ValueKey('guest_photo_a')),
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Texture), findsNothing);
    expect(
      calls.any(
        (call) =>
            call.method == 'dispose' &&
            (call.arguments as Map)['textureId'] == 77,
      ),
      true,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a pending prepare is invalidated by backgrounding', (
    tester,
  ) async {
    final prepare = Completer<Map<String, Object>>();
    messenger.setMockMethodCallHandler(_player, (call) async {
      calls.add(call);
      if (call.method == 'prepare') return prepare.future;
      return true;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GuestShowcasePhotos(
            photos: [_photo('a', live: true)],
            initialId: 'a',
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.longPress(find.byKey(const ValueKey('guest_photo_a')));
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(calls.any((call) => call.method == 'dispose'), true);
    prepare.complete({
      'textureId': 88,
      'width': 1,
      'height': 1,
      'durationMs': 1000,
    });
    await tester.pump();
    expect(calls.any((call) => call.method == 'play'), false);
    expect(
      calls.any(
        (call) =>
            call.method == 'dispose' &&
            (call.arguments as Map)['textureId'] == 88,
      ),
      true,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox());
  });
}
