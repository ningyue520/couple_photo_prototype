import 'dart:convert';

import 'package:flutter/services.dart';

import '../models/album_model.dart';

/// 从本地资源清单加载示例影集。
class AlbumRepository {
  const AlbumRepository({
    this.manifestAssetPath = 'assets/data/album_seaside.json',
  });

  final String manifestAssetPath;

  Future<AlbumModel> loadSeasideAlbum([AssetBundle? bundle]) async {
    final activeBundle = bundle ?? rootBundle;
    final jsonString = await activeBundle.loadString(manifestAssetPath);
    final decoded = jsonDecode(jsonString) as Map<String, dynamic>;
    return AlbumModel.fromJson(decoded);
  }
}
