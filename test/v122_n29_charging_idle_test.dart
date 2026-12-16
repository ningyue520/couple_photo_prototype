import 'dart:async';

import 'package:couple_photo_prototype/services/charging_idle_clock_trigger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'only an unobstructed charging home enters after 180 idle seconds',
    (tester) async {
      final events = StreamController<bool>.broadcast(sync: true);
      var enabled = true;
      var clearHome = true;
      var entries = 0;
      final trigger = ChargingIdleClockTrigger(
        chargingEvents: events.stream,
        enabled: () => enabled,
        canEnter: () => clearHome,
        onEnter: () => entries++,
      )..start();
      events.add(true);
      await tester.pump(const Duration(seconds: 100));
      events.add(true);
      await tester.pump(const Duration(seconds: 79));
      expect(entries, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(entries, 1);
      await tester.pump(const Duration(seconds: 179));
      await tester.pump(const Duration(milliseconds: 500));
      trigger.reset();
      await tester.pump(const Duration(seconds: 179, milliseconds: 999));
      expect(entries, 1);
      clearHome = false;
      await tester.pump(const Duration(seconds: 1));
      clearHome = true;
      await tester.pump(const Duration(seconds: 179));
      expect(entries, 1);
      trigger.setResumed(false);
      await tester.pump(const Duration(seconds: 500));
      trigger.setResumed(true);
      events.add(true);
      await tester.pump(const Duration(seconds: 179));
      expect(entries, 1);
      events.add(false);
      await tester.pump(const Duration(seconds: 500));
      events.add(true);
      enabled = false;
      trigger.update();
      await tester.pump(const Duration(seconds: 500));
      expect(entries, 1);
      enabled = true;
      trigger.update();
      events.add(true);
      await tester.pump(const Duration(seconds: 180));
      expect(entries, 2);
      trigger.dispose();
      await events.close();
    },
  );

  testWidgets('charging channel errors fail closed', (tester) async {
    final events = StreamController<bool>.broadcast(sync: true);
    var entries = 0;
    final trigger = ChargingIdleClockTrigger(
      chargingEvents: events.stream,
      enabled: () => true,
      canEnter: () => true,
      onEnter: () => entries++,
    )..start();
    events.add(true);
    await tester.pump(const Duration(seconds: 100));
    events.addError(StateError('unavailable'));
    await tester.pump(const Duration(seconds: 200));
    expect(entries, 0);
    trigger.dispose();
    await events.close();
  });
}
