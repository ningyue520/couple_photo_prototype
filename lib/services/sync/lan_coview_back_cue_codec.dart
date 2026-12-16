/// Ephemeral fields live only inside the authenticated LAN co-view envelope.
class CoViewBackCue {
  const CoViewBackCue.flip(this.photoId, bool back, {
    this.signalId = '',
    this.remainingMs = ttlMs,
  })
    : isBack = back,
      voiceId = '',
      action = '',
      positionMs = 0;
  const CoViewBackCue.voice(
    this.photoId,
    this.voiceId,
    this.action,
    this.positionMs, {
    this.signalId = '',
  }) : isBack = null, remainingMs = ttlMs;

  final String photoId;
  final String signalId;
  final bool? isBack;
  final String voiceId;
  final String action;
  final int positionMs;

  static const ttlMs = 2400;
  final int remainingMs;

  Map<String, Object> encode() => isBack != null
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
    if (keys.single != 'voice_cue') {
      final back = body['isBack'];
      return body.length == 2 && back is bool
          ? CoViewBackCue.flip(activePhotoId, back, signalId: signalId,
              remainingMs: ttlMs - ageMs.abs())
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
