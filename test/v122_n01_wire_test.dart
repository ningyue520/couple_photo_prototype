import 'package:couple_photo_prototype/services/sync/lan_coview_back_cue_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  CoViewBackCue? parse(
    Map raw, {
    String id = 'photo',
    String signal = 'signal',
    int age = 0,
  }) => CoViewBackCue.decode(
    raw,
    activePhotoId: id,
    signalId: signal,
    ageMs: age,
  );

  test('both reactions round trip without changing the older cue formats', () {
    final pin = CoViewBackCue.pin(
      'photo',
      noteId: 'pin_1',
      x: .25,
      y: .75,
      text: '好美',
      colorTag: 'rose_mist',
    );
    final parsed = parse(pin.encode())!;
    expect(
      (
        parsed.isReaction,
        parsed.noteId,
        parsed.x,
        parsed.y,
        parsed.text,
        parsed.colorTag,
      ),
      (true, 'pin_1', .25, .75, '好美', 'rose_mist'),
    );
    final hearts = parse(
      const CoViewBackCue.hearts('photo', deltaCount: 15, x: 0, y: 1).encode(),
    )!;
    expect(
      (hearts.isReaction, hearts.deltaCount, hearts.x, hearts.y),
      (true, 15, 0, 1),
    );
    expect(
      parse(const CoViewBackCue.flip('photo', true).encode())!.isReaction,
      false,
    );
  });

  test(
    'rejects expired, mixed, mismatched, unbounded and malformed reactions',
    () {
      final valid = CoViewBackCue.pin(
        'photo',
        noteId: 'pin_1',
        x: .25,
        y: .75,
        text: 'hello',
        colorTag: 'warm_gold',
      ).encode();
      expect(parse(valid, id: 'different'), isNull);
      expect(parse(valid, age: 2401), isNull);
      expect(parse(valid, signal: ''), isNull);
      expect(
        parse({...valid, ...const CoViewBackCue.flip('photo', true).encode()}),
        isNull,
      );
      final body = Map<String, Object>.from(valid['pin_cue']! as Map);
      for (final invalid in [
        {...body, 'noteId': '../vault'},
        {...body, 'normX': double.nan},
        {...body, 'normY': 1.01},
        {...body, 'text': 'a' * 21},
        {...body, 'text': 'line\nnext'},
        {...body, 'colorTag': 'other'},
        {...body, 'extra': true},
      ]) {
        expect(parse({'pin_cue': invalid}), isNull);
      }
      for (final count in [0, -1, 1001, 1.5]) {
        expect(
          parse({
            'heart_burst': {
              'photoId': 'photo',
              'deltaCount': count,
              'anchorX': .5,
              'anchorY': .5,
            },
          }),
          isNull,
        );
      }
    },
  );
}
