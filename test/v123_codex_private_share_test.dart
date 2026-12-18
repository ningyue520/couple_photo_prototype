import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/widgets/private_photo_share_choice.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('couple_photo_prototype/media');

  testWidgets('requires an explicit choice and provides a protected action', (
    tester,
  ) async {
    bool? choice;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return TextButton(
              onPressed: () async =>
                  choice = await choosePrivatePhotoShare(context),
              child: const Text('Open'),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(choice, isNull);
    expect(find.text('隐私分享'), findsOneWidget);
    await tester.tap(find.text('隐私分享'));
    await tester.pumpAndSettle();
    expect(choice, isTrue);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享原图'));
    await tester.pumpAndSettle();
    expect(choice, isFalse);
  });

  testWidgets('choice remains usable on a narrow screen with large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => choosePrivatePhotoShare(context),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    for (final label in ['取消', '分享原图', '隐私分享']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
  });

  test(
    'postcard save and share reject revocation while native work is queued',
    () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var allowed = true;
      final names = <String>{};
      const codec = StandardMethodCodec();
      Future<bool> check(String name) async {
        var accepted = false;
        await messenger.handlePlatformMessage(
          name,
          codec.encodeMethodCall(const MethodCall('canPublish')),
          (reply) {
            accepted = reply != null && codec.decodeEnvelope(reply) == true;
          },
        );
        return accepted;
      }

      messenger.setMockMethodCallHandler(channel, (call) async {
        final args = call.arguments as Map;
        final name = args['publicationChannel'] as String;
        expect(names.add(name), isTrue);
        expect(await check(name), isTrue);
        allowed = false;
        final ok = await check(name);
        return call.method == 'shareImage' ? ok : {'ok': ok};
      });
      final service = MediaImportService.instance;
      final bytes = Uint8List.fromList([1, 2]);
      expect(
        await service.sharePostcard(
          bytes,
          fileName: 'card.png',
          canPublish: () => allowed,
        ),
        isFalse,
      );
      allowed = true;
      final result = await service.savePostcardToGalleryDetailed(
        bytes,
        fileName: 'card.png',
        canPublish: () => allowed,
      );
      expect(result.ok, isFalse);
      expect(names.length, 2);
      allowed = true;
      for (final name in names) {
        expect(await check(name), isFalse);
      }
    },
  );

  test('queued photo shares recheck access and retire the callback', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var allowed = true;
    late String name;
    Future<bool> check() async {
      const codec = StandardMethodCodec();
      final message = codec.encodeMethodCall(const MethodCall('canPublish'));
      var accepted = false;
      await messenger.handlePlatformMessage(name, message, (reply) {
        accepted = reply != null && codec.decodeEnvelope(reply) == true;
      });
      return accepted;
    }

    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      expect(args['privacy'], true);
      name = args['publicationChannel'] as String;
      expect(await check(), isTrue);
      allowed = false;
      return {'ok': await check()};
    });
    final response = await MediaImportService.instance.shareFiles(
      ['/private/a.jpg', '/private/b.png'],
      privacy: true,
      canPublish: () => allowed,
    );
    expect(response.ok, isFalse);
    allowed = true;
    expect(await check(), isFalse);
  });

  test(
    'privacy selection propagates for single and multi-file requests',
    () async {
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return <String, Object?>{'ok': true};
          });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      await MediaImportService.instance.shareFile(
        '/one.jpg',
        privacy: true,
        canPublish: () => true,
      );
      await MediaImportService.instance.shareFiles(
        ['/one.jpg'],
        privacy: true,
        canPublish: () => true,
      );
      await MediaImportService.instance.shareFiles(
        ['/one.jpg', '/two.jpg'],
        privacy: true,
        canPublish: () => true,
      );
      expect(calls.map((c) => c.method), [
        'shareFile',
        'shareFile',
        'shareFiles',
      ]);
      for (final call in calls) {
        expect((call.arguments as Map)['privacy'], true);
        expect((call.arguments as Map)['publicationChannel'], isNotEmpty);
        expect((call.arguments as Map).containsKey('text'), false);
      }
    },
  );
}
