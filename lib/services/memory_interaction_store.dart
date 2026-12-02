import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';

/// 本地持久化存储：管理每张照片的「心动微光计数」与「双人悄悄话」。
class MemoryInteractionStore extends ChangeNotifier {
  MemoryInteractionStore();

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/storage',
  );

  final Map<String, int> _hearts = <String, int>{};
  final Map<String, List<WhisperNote>> _userWhispers =
      <String, List<WhisperNote>>{};
  bool _loaded = false;

  Future<void> load() async {
    if (_loaded) {
      return;
    }
    _loaded = true;
    try {
      final raw = await _channel.invokeMethod<String>('read');
      if (raw == null || raw.isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final rawHearts = decoded['hearts'] as Map<String, dynamic>?;
      if (rawHearts != null) {
        for (final entry in rawHearts.entries) {
          _hearts[entry.key] = (entry.value as num).toInt();
        }
      }
      final rawWhispers = decoded['whispers'] as Map<String, dynamic>?;
      if (rawWhispers != null) {
        for (final entry in rawWhispers.entries) {
          final list = (entry.value as List<dynamic>)
              .map((item) => WhisperNote.fromJson(item as Map<String, dynamic>))
              .toList();
          _userWhispers[entry.key] = list;
        }
      }
      notifyListeners();
    } on MissingPluginException {
      // 桌面及测试环境使用内存态即可
    } on PlatformException {
      // 忽略读取异常
    } on FormatException {
      // 忽略损坏 JSON
    }
  }

  int heartCountFor(PhotoItem photo) {
    return photo.initialHearts + (_hearts[photo.id] ?? 0);
  }

  int totalHearts(AlbumModel album) {
    var total = 0;
    for (final photo in album.photos) {
      total += heartCountFor(photo);
    }
    return total;
  }

  List<WhisperNote> whispersFor(PhotoItem photo) {
    return <WhisperNote>[
      ...photo.presetWhispers,
      ...(_userWhispers[photo.id] ?? const <WhisperNote>[]),
    ];
  }

  void addHeart(String photoId) {
    _hearts[photoId] = (_hearts[photoId] ?? 0) + 1;
    notifyListeners();
    unawaited(_persist());
  }

  void addWhisper({
    required String photoId,
    required String author,
    required String text,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return;
    }
    final now = DateTime.now();
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    final note = WhisperNote(
      author: author,
      text: trimmed,
      timeLabel: '$hh:$mm',
      isUserCreated: true,
    );
    final list = _userWhispers.putIfAbsent(photoId, () => <WhisperNote>[]);
    list.add(note);
    notifyListeners();
    unawaited(_persist());
  }

  Future<void> _persist() async {
    try {
      final payload = <String, dynamic>{
        'hearts': _hearts,
        'whispers': _userWhispers.map(
          (key, value) => MapEntry(
            key,
            value.map((w) => w.toJson()).toList(),
          ),
        ),
      };
      await _channel.invokeMethod<bool>('write', <String, dynamic>{
        'content': jsonEncode(payload),
      });
    } on MissingPluginException {
      // 忽略
    } on PlatformException {
      // 忽略
    }
  }
}
