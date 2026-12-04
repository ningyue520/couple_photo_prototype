import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:flutter/services.dart';

/// 从本地资源清单加载示例影集（仅供单元测试使用）。
class AlbumRepository {
  const AlbumRepository({
    this.manifestAssetPath = 'assets/data/album_seaside.json',
  });

  final String manifestAssetPath;

  static final Map<String, Future<AlbumModel>> _cache = {};

  static void clearCache() => _cache.clear();

  Future<AlbumModel> loadSeasideAlbum([AssetBundle? bundle]) {
    Future<AlbumModel> load(AssetBundle source) async {
      final jsonString = await source.loadString(manifestAssetPath);
      return AlbumModel.fromJson(
        jsonDecode(jsonString) as Map<String, dynamic>,
      );
    }

    if (bundle != null) return load(bundle);
    final cached = _cache[manifestAssetPath];
    if (cached != null) return cached;
    late final Future<AlbumModel> future;
    future = load(rootBundle).then(
      (album) => album,
      onError: (Object error, StackTrace stack) {
        if (identical(_cache[manifestAssetPath], future)) {
          _cache.remove(manifestAssetPath);
        }
        Error.throwWithStackTrace(error, stack);
      },
    );
    _cache[manifestAssetPath] = future;
    return future;
  }
}
