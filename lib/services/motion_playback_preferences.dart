import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Local playback preferences shared by the viewer and motion collection.
class MotionPlaybackPreferences extends ChangeNotifier {
  MotionPlaybackPreferences({MethodChannel? channel})
    : _channel =
          channel ?? const MethodChannel('couple_photo_prototype/storage');

  static final MotionPlaybackPreferences instance = MotionPlaybackPreferences();
  static const _fileName = 'motion_playback_preferences.json';
  final MethodChannel _channel;
  bool _autoPreview = true;
  bool _looping = false;
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writeQueue = Future<void>.value();

  bool get autoPreview => _autoPreview;
  bool get looping => _looping;

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _read();
  }

  Future<void> _read() async {
    try {
      final raw = await _channel.invokeMethod<String>('read', {
        'fileName': _fileName,
      });
      if (raw != null) {
        final data = jsonDecode(raw);
        if (data is Map) {
          if (data['autoPreview'] is bool) {
            _autoPreview = data['autoPreview'] as bool;
          }
          if (data['looping'] is bool) _looping = data['looping'] as bool;
        }
      }
    } on PlatformException {
      // The defaults remain usable if local storage is unavailable.
    } on MissingPluginException {
      // The platform bridge is optional in desktop and widget test environments.
    } on FormatException {
      // Invalid preferences fall back to safe defaults.
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> setAutoPreview(bool value) async {
    await load();
    if (_autoPreview == value) return;
    _autoPreview = value;
    notifyListeners();
    await _persist();
  }

  Future<void> setLooping(bool value) async {
    await load();
    if (_looping == value) return;
    _looping = value;
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() {
    final content = jsonEncode({
      'autoPreview': _autoPreview,
      'looping': _looping,
    });
    _writeQueue = _writeQueue.then((_) async {
      try {
        await _channel.invokeMethod<bool>('write', {
          'fileName': _fileName,
          'content': content,
        });
      } on PlatformException {
        // Keep the in-memory choice available for this session.
      } on MissingPluginException {
        // The platform bridge is optional in desktop and widget test environments.
      }
    });
    return _writeQueue;
  }
}
