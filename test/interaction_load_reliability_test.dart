import 'dart:convert';

import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const storage = MethodChannel('couple_photo_prototype/storage');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(storage, null));

  testWidgets(
    'failed read blocks automatic writes until an explicit retry succeeds',
    (tester) async {
      var reads = 0;
      final writes = <Map<String, dynamic>>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'read') {
          reads++;
          if (reads == 1) throw PlatformException(code: 'io');
          return '{"hearts":{"one":2},"whispers":{}}';
        }
        writes.add(
          jsonDecode((call.arguments as Map)['content'] as String)
              as Map<String, dynamic>,
        );
        return true;
      });
      final store = MemoryInteractionStore();
      store.addHearts('one', count: 3);
      await expectLater(store.load(), throwsA(isA<PlatformException>()));
      await tester.pump(const Duration(milliseconds: 500));
      expect(reads, 1);
      expect(writes, isEmpty);
      await store.load();
      expect(store.extraHeartsFor('one'), 5);
      await store.flush();
      expect(writes.single['hearts'], {'one': 5});
      store.dispose();
    },
  );

  testWidgets(
    'malformed nested state never partially merges and dispose does not write',
    (tester) async {
      var writes = 0;
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'read') {
          return '{"hearts":{"one":7},"whispers":{"one":[{"text":42}]}}';
        }
        writes++;
        return true;
      });
      final store = MemoryInteractionStore();
      store.addHearts('one');
      await expectLater(store.load(), throwsA(isA<FormatException>()));
      expect(store.extraHeartsFor('one'), 1);
      store.dispose();
      await tester.pump(const Duration(milliseconds: 500));
      expect(writes, 0);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'missing plugin remains usable and missing flip retains its default',
    () async {
      final store = MemoryInteractionStore();
      await store.load();
      expect(store.hasDiscoveredFlip, isFalse);
      store.dispose();
    },
  );
}
