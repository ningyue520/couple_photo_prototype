import 'package:material_ui/material_ui.dart' show StringCharacters;

/// Ephemeral fields live only inside the authenticated LAN co-view envelope.
class CoViewBackCue {
  const CoViewBackCue.flip(
    this.photoId,
    bool back, {
    this.signalId = '',
    this.remainingMs = ttlMs,
  }) : isBack = back,
       voiceId = '',
       action = '',
       positionMs = 0,
       noteId = '',
       x = 0,
       y = 0,
       text = '',
       colorTag = '',
       deltaCount = 0;
  const CoViewBackCue.voice(
    this.photoId,
    this.voiceId,
    this.action,
    this.positionMs, {
    this.signalId = '',
  }) : isBack = null,
       remainingMs = ttlMs,
       noteId = '',
       x = 0,
       y = 0,
       text = '',
       colorTag = '',
       deltaCount = 0;

  const CoViewBackCue.pin(
    this.photoId, {
    required this.noteId,
    required this.x,
    required this.y,
    required this.text,
    required this.colorTag,
    this.signalId = '',
  }) : isBack = null,
       voiceId = '',
       action = '',
       positionMs = 0,
       remainingMs = ttlMs,
       deltaCount = 0;

  const CoViewBackCue.hearts(
    this.photoId, {
    required this.deltaCount,
    required this.x,
    required this.y,
    this.signalId = '',
  }) : isBack = null,
       voiceId = '',
       action = '',
       positionMs = 0,
       remainingMs = ttlMs,
       noteId = '',
       text = '',
       colorTag = '';

  final String photoId;
  final String signalId;
  final bool? isBack;
  final String voiceId;
  final String action;
  final int positionMs;
  final String noteId, text, colorTag;
  final double x, y;
  final int deltaCount;
  bool get isReaction => noteId.isNotEmpty || deltaCount > 0;

  static const ttlMs = 2400;
  final int remainingMs;

  Map<String, Object> encode() => isReaction
      ? noteId.isNotEmpty
            ? {
                'pin_cue': {
                  'photoId': photoId,
                  'noteId': noteId,
                  'normX': x,
                  'normY': y,
                  'text': text,
                  'colorTag': colorTag,
                },
              }
            : {
                'heart_burst': {
                  'photoId': photoId,
                  'deltaCount': deltaCount,
                  'anchorX': x,
                  'anchorY': y,
                },
              }
      : isBack != null
      ? {
          'flip_state': {'photoId': photoId, 'isBack': isBack},
        }
      : {
          'voice_cue': {
            'photoId': photoId,
            'voiceId': voiceId,
            'action': action,
            'positionMs': positionMs,
          },
        };

  static CoViewBackCue? decode(
    Map raw, {
    required String activePhotoId,
    required String signalId,
    required int ageMs,
  }) {
    final keys = [
      'flip_state',
      'flip_face',
      'voice_cue',
      'pin_cue',
      'heart_burst',
    ].where(raw.containsKey);
    if (keys.length != 1 ||
        ageMs.abs() > ttlMs ||
        signalId.isEmpty ||
        signalId.length > 128) {
      return null;
    }
    final body = raw[keys.single];
    if (body is! Map ||
        activePhotoId.isEmpty ||
        activePhotoId.length > 256 ||
        body['photoId'] != activePhotoId) {
      return null;
    }
    if (keys.single == 'pin_cue' || keys.single == 'heart_burst') {
      final pin = keys.single == 'pin_cue';
      final rawX = body[pin ? 'normX' : 'anchorX'];
      final rawY = body[pin ? 'normY' : 'anchorY'];
      if (rawX is! num ||
          rawY is! num ||
          !rawX.isFinite ||
          !rawY.isFinite ||
          rawX < 0 ||
          rawX > 1 ||
          rawY < 0 ||
          rawY > 1) {
        return null;
      }
      if (!pin) {
        final count = body['deltaCount'];
        if (body.length != 4 || count is! int || count < 1 || count > 1000) {
          return null;
        }
        return CoViewBackCue.hearts(
          activePhotoId,
          deltaCount: count,
          x: rawX.toDouble(),
          y: rawY.toDouble(),
          signalId: signalId,
        );
      }
      final noteId = body['noteId'],
          text = body['text'],
          color = body['colorTag'];
      if (body.length != 6 ||
          noteId is! String ||
          noteId.isEmpty ||
          noteId.length > 128 ||
          !RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(noteId) ||
          text is! String ||
          text.trim() != text ||
          text.characters.isEmpty ||
          text.characters.length > 20 ||
          text.length > 256 ||
          RegExp(r'[\x00-\x1f\x7f]').hasMatch(text) ||
          color is! String ||
          !const {
            'warm_gold',
            'rose_mist',
            'pine_sage',
            'sea_salt',
          }.contains(color)) {
        return null;
      }
      return CoViewBackCue.pin(
        activePhotoId,
        noteId: noteId,
        x: rawX.toDouble(),
        y: rawY.toDouble(),
        text: text,
        colorTag: color,
        signalId: signalId,
      );
    }
    if (keys.single != 'voice_cue') {
      final back = body['isBack'];
      return body.length == 2 && back is bool
          ? CoViewBackCue.flip(
              activePhotoId,
              back,
              signalId: signalId,
              remainingMs: ttlMs - ageMs.abs(),
            )
          : null;
    }
    final id = body['voiceId'],
        action = body['action'],
        position = body['positionMs'];
    if (body.length != 4 ||
        id is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
        action is! String ||
        !const {'play', 'pause', 'stop'}.contains(action) ||
        position is! int ||
        position < 0 ||
        position > 60000) {
      return null;
    }
    return CoViewBackCue.voice(
      activePhotoId,
      id,
      action,
      position,
      signalId: signalId,
    );
  }
}
