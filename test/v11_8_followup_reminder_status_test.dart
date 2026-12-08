import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reminder scheduling reports failures and can retry', () async {
    const channel = MethodChannel('test/reminder-schedule-result');
    Object? result = false;
    var calls = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'scheduleReminders') {
            calls++;
            if (result is PlatformException) throw result;
            return result;
          }
          return true;
        });
    final rituals = RitualsStore(widgetChannel: channel);
    final library = AlbumLibraryStore();
    addTearDown(() {
      rituals.dispose();
      library.dispose();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    expect(await rituals.syncFromLibraryWithResult(library), isFalse);
    result = PlatformException(code: 'schedule_failed');
    expect(await rituals.syncFromLibraryWithResult(library), isFalse);
    result = null;
    expect(await rituals.syncFromLibraryWithResult(library), isFalse);
    result = true;
    expect(await rituals.syncFromLibraryWithResult(library), isTrue);
    expect(calls, 4);
  });
}
