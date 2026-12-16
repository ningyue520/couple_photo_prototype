import 'package:couple_photo_prototype/services/sync/lan_coview_back_cue_codec.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/widgets/co_view_pin_and_heart_burst.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _theme = AdaptivePhotoTheme(
  surfacePrimary: Color(0xFFFFFFFF),
  surfaceSecondary: Color(0xFFF0F0F0),
  accent: Color(0xFFAA5577),
  isLight: true,
  lightFactor: 1,
);

void main() {
  testWidgets('pin follows the current image rectangle, moves and clears', (
    tester,
  ) async {
    final cue = ValueNotifier<CoViewBackCue?>(null);
    final rect = ValueNotifier(const Rect.fromLTWH(30, 80, 200, 300));
    addTearDown(cue.dispose);
    addTearDown(rect.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<Rect>(
            valueListenable: rect,
            builder: (_, value, _) => SizedBox.expand(
              child: CoViewPinAndHeartBurst(
                cue: cue,
                contentRect: value,
                theme: _theme,
              ),
            ),
          ),
        ),
      ),
    );
    cue.value = const CoViewBackCue.pin(
      'photo',
      noteId: 'p1',
      x: .5,
      y: .4,
      text: '甜甜的',
      colorTag: 'rose_mist',
      signalId: '1',
    );
    await tester.pump();
    final pin = find.byKey(const ValueKey('coview_reaction_pin_p1'));
    expect(pin, findsOneWidget);
    expect(find.text('甜甜的'), findsOneWidget);
    expect(tester.getTopLeft(pin), const Offset(118, 186));
    rect.value = const Rect.fromLTWH(50, 110, 300, 200);
    await tester.pump();
    expect(tester.getTopLeft(pin), const Offset(188, 176));
    cue.value = const CoViewBackCue.pin(
      'photo',
      noteId: 'p1',
      x: .2,
      y: .3,
      text: '新位置',
      colorTag: 'warm_gold',
      signalId: '2',
    );
    await tester.pump();
    expect(pin, findsOneWidget);
    expect(find.text('甜甜的'), findsNothing);
    expect(find.text('新位置'), findsOneWidget);
    cue.value = null;
    await tester.pump();
    expect(pin, findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('heart particles are bounded and animation becomes idle', (
    tester,
  ) async {
    final cue = ValueNotifier<CoViewBackCue?>(null);
    addTearDown(cue.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: CoViewPinAndHeartBurst(
              cue: cue,
              contentRect: const Rect.fromLTWH(20, 40, 300, 500),
              theme: _theme,
            ),
          ),
        ),
      ),
    );
    cue.value = const CoViewBackCue.hearts('p', deltaCount: 999, x: .2, y: .8);
    await tester.pump();
    final canvas = find.byKey(const ValueKey('coview_reaction_heart_canvas'));
    final painter =
        tester.widget<CustomPaint>(canvas).painter! as CoViewReactionPainter;
    expect(painter.particles.length, 24);
    await tester.pump(const Duration(milliseconds: 1000));
    cue.value = const CoViewBackCue.hearts('p', deltaCount: 8, x: .8, y: .2);
    await tester.pump();
    expect(
      (tester.widget<CustomPaint>(canvas).painter! as CoViewReactionPainter)
          .particles
          .length,
      lessThanOrEqualTo(24),
    );
    await tester.pump(const Duration(milliseconds: 2100));
    await tester.pump();
    expect(
      (tester.widget<CustomPaint>(canvas).painter! as CoViewReactionPainter)
          .particles,
      isEmpty,
    );
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('reduced motion uses a static reaction and clears it', (
    tester,
  ) async {
    final cue = ValueNotifier<CoViewBackCue?>(null);
    addTearDown(cue.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: Scaffold(
            body: SizedBox.expand(
              child: CoViewPinAndHeartBurst(
                cue: cue,
                contentRect: const Rect.fromLTWH(0, 0, 300, 500),
                theme: _theme,
              ),
            ),
          ),
        ),
      ),
    );
    cue.value = const CoViewBackCue.pin(
      'p',
      noteId: 'static',
      x: .5,
      y: .5,
      text: '好看',
      colorTag: 'sea_salt',
    );
    await tester.pump();
    expect(find.text('好看'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 1000));
    cue.value = const CoViewBackCue.pin(
      'p',
      noteId: 'other',
      x: .3,
      y: .5,
      text: '新消息',
      colorTag: 'sea_salt',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1001));
    await tester.pump();
    expect(find.text('好看'), findsNothing);
    expect(find.text('新消息'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.pump();
    expect(find.text('新消息'), findsNothing);
  });
}
