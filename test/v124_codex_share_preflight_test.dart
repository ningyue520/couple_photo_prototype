import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const channel = MethodChannel('couple_photo_prototype/media');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  test('preflight rejects partial, revoked and ambiguous selections', () async {
    var allowed = true;
    var revoke = false;
    var calls = 0;
    var flags = <Object>[true, false];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'checkPrivatePhotos');
      calls++;
      if (revoke) allowed = false;
      return flags;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<List<bool>?> check(List<String> paths) => MediaImportService.instance
        .checkPrivatePhotos(paths, canPublish: () => allowed);
    const pair = ['one', 'two'];
    expect(await check(['one', 'one']), isNull);
    expect(calls, 0);
    expect(await check(pair), [true, false]);
    flags = [true];
    expect(await check(pair), isNull);
    flags = [true, 1];
    expect(await check(pair), isNull);
    flags = [true, true];
    revoke = true;
    expect(await check(pair), isNull);
    expect(await check(pair), isNull);
    expect(calls, 4);
  });
}
