import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/album_model.dart';
import 'album_order_helper.dart';

/// V12.0 M2 (`P-05`) 首屏极速启动摘要单张画册卡片（仅公开封面与标题，严格排除暗室）。
@immutable
class StartupDigestAlbumCard {
  const StartupDigestAlbumCard({
    required this.albumId,
    required this.title,
    required this.coverPath,
    this.sha256,
    this.diskThumbPath,
    this.photoCount = 0,
    this.isPinned = false,
  });

  final String albumId;
  final String title;
  final String coverPath;
  final String? sha256;
  final String? diskThumbPath;
  final int photoCount;
  final bool isPinned;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'albumId': albumId,
    'title': title,
    'coverPath': coverPath,
    if (sha256 != null && sha256!.isNotEmpty) 'sha256': sha256,
    if (diskThumbPath != null && diskThumbPath!.isNotEmpty)
      'diskThumbPath': diskThumbPath,
    'photoCount': photoCount,
    if (isPinned) 'isPinned': true,
  };

  static StartupDigestAlbumCard? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final albumId = raw['albumId']?.toString().trim() ?? '';
    final coverPath = raw['coverPath']?.toString().trim() ?? '';
    if (albumId.isEmpty ||
        coverPath.isEmpty ||
        !StartupDigestService.isSafePublicCoverPath(coverPath)) {
      return null;
    }
    final rawThumb = raw['diskThumbPath']?.toString().trim();
    final safeThumb =
        (rawThumb != null &&
            rawThumb.isNotEmpty &&
            StartupDigestService.isSafePublicCoverPath(rawThumb))
        ? rawThumb
        : null;
    final title = raw['title']?.toString().trim() ?? '';
    final sha = raw['sha256']?.toString().trim().toLowerCase();
    final photoCount = (raw['photoCount'] as num?)?.toInt() ?? 0;
    final isPinned = raw['isPinned'] == true;
    return StartupDigestAlbumCard(
      albumId: albumId,
      title: title,
      coverPath: coverPath,
      sha256: (sha != null && sha.isNotEmpty) ? sha : null,
      diskThumbPath: safeThumb,
      photoCount: photoCount < 0 ? 0 : photoCount,
      isPinned: isPinned,
    );
  }
}

/// V12.0 M2 (`P-05`) 首屏 `< 20KB` 极速摘要快照（供冷启第 1 帧零等待渲染主题与画报摘要）。
@immutable
class StartupHomeDigest {
  const StartupHomeDigest({
    this.schemaVersion = 1,
    required this.themePackId,
    required this.isDark,
    required this.coupleLabel,
    required this.anniversaryDate,
    required this.albumCount,
    required this.photoCount,
    required this.cards,
    this.albumSortMode = 'recently_updated',
  });

  final int schemaVersion;
  final String themePackId;
  final bool isDark;
  final String coupleLabel;
  final String anniversaryDate;
  final int albumCount;
  final int photoCount;
  final List<StartupDigestAlbumCard> cards;
  final String albumSortMode;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'schemaVersion': schemaVersion,
    'themePackId': themePackId,
    'isDark': isDark,
    'coupleLabel': coupleLabel,
    'anniversaryDate': anniversaryDate,
    'albumCount': albumCount,
    'photoCount': photoCount,
    if (albumSortMode != 'recently_updated' && albumSortMode.isNotEmpty)
      'albumSortMode': albumSortMode,
    'cards': cards.map((c) => c.toJson()).toList(growable: false),
  };

  static StartupHomeDigest? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final schemaVersion = (raw['schemaVersion'] as num?)?.toInt() ?? 1;
    final themePackId = raw['themePackId']?.toString().trim() ?? '';
    final isDark = raw['isDark'] == true;
    final coupleLabel = raw['coupleLabel']?.toString().trim() ?? '我 & 你';
    final anniversaryDate = raw['anniversaryDate']?.toString().trim() ?? '';
    final albumCount = (raw['albumCount'] as num?)?.toInt() ?? 0;
    final photoCount = (raw['photoCount'] as num?)?.toInt() ?? 0;
    final albumSortMode = AlbumSortMode.fromWireName(
      raw['albumSortMode']?.toString(),
    ).wireName;
    final rawCards = raw['cards'];
    final parsedCards = <StartupDigestAlbumCard>[];
    if (rawCards is List) {
      for (final item in rawCards) {
        final card = StartupDigestAlbumCard.tryFromJson(item);
        if (card != null) {
          parsedCards.add(card);
        }
        if (parsedCards.length >= StartupDigestService.maxCards) {
          break;
        }
      }
    }
    return StartupHomeDigest(
      schemaVersion: schemaVersion,
      themePackId: themePackId,
      isDark: isDark,
      coupleLabel: coupleLabel.isEmpty ? '我 & 你' : coupleLabel,
      anniversaryDate: anniversaryDate,
      albumCount: albumCount < 0 ? 0 : albumCount,
      photoCount: photoCount < 0 ? 0 : photoCount,
      cards: List<StartupDigestAlbumCard>.unmodifiable(parsedCards),
      albumSortMode: albumSortMode,
    );
  }
}

/// V12.0 M2 (`P-05`) 首屏 `< 20KB` 极速启动摘要持久化服务。
class StartupDigestService {
  StartupDigestService._();

  static const String fileName = 'startup_home_digest.json';
  static const int maxDigestBytes = 20480;
  static const int maxCards = 18;

  static const MethodChannel _channel = MethodChannel(
    'couple_photo_prototype/storage',
  );

  static final List<String> _forbiddenVaultFragments = <String>[
    'vault_media',
    'vault_state',
    'vault_header',
    'vault_voice_tmp',
    'vault_staging',
    'vault_transfer_journal',
    '.vault_hmac_fallback',
    'private_vault',
    '/vault/',
    'decoy',
    '.wyvm',
    '.wyv',
    'backup_staging',
    'backup_restore_tmp',
    'backup_rollback_tmp',
    '.restore_rb_tmp',
    'restore_tx',
    'envelope_work',
    'envelope_sessions',
    'shared_envelopes',
    'media_import_tmp',
    '.withyou_space_key_seed.bin',
    '.withyou_webdav_seed.bin',
  ];

  static String _decodePercentOnce(String raw) {
    if (!raw.contains('%')) return raw;
    final sb = StringBuffer();
    var i = 0;
    while (i < raw.length) {
      final code = raw.codeUnitAt(i);
      if (code == 0x25 && i + 2 < raw.length) {
        final hi = int.tryParse(raw.substring(i + 1, i + 2), radix: 16);
        final lo = int.tryParse(raw.substring(i + 2, i + 3), radix: 16);
        if (hi != null && lo != null) {
          sb.writeCharCode((hi << 4) | lo);
          i += 3;
          continue;
        }
      }
      sb.writeCharCode(code);
      i++;
    }
    return sb.toString();
  }

  /// 严守暗室物理隔离红线：任何暗室路径、路径穿越、URL 编码逃逸或密文扩展名绝不允许写入启动摘要；
  /// 当提供 [allowedPublicRoots] 时，同时强制校验路径位于公开媒体白名单根目录内。
  static bool isSafePublicCoverPath(
    String rawPath, {
    Iterable<String>? allowedPublicRoots,
  }) {
    final trimmed = rawPath.trim();
    if (trimmed.isEmpty) return false;
    var candidate = trimmed;
    for (var round = 0; round <= 4; round++) {
      for (var i = 0; i < candidate.length; i++) {
        final c = candidate.codeUnitAt(i);
        if (c < 0x20 || c == 0x7F) return false;
      }
      final normalized = candidate.trim().replaceAll('\\', '/').toLowerCase();
      if (normalized.isEmpty) return false;
      if (normalized.contains('..') ||
          normalized.contains('%2e') ||
          normalized.contains('%2f') ||
          normalized.contains('%5c') ||
          normalized.contains('%00')) {
        return false;
      }
      if (normalized.endsWith('/vault') ||
          normalized.startsWith('vault/') ||
          normalized == 'vault' ||
          normalized.endsWith('.wyv') ||
          normalized.contains('.wyv/') ||
          normalized.contains('.wyv.')) {
        return false;
      }
      for (final frag in _forbiddenVaultFragments) {
        if (normalized.contains(frag)) {
          return false;
        }
      }
      final decoded = _decodePercentOnce(candidate);
      if (decoded == candidate) break;
      candidate = decoded;
    }
    if (allowedPublicRoots != null) {
      final normPath = trimmed.replaceAll('\\', '/');
      var matchedRoot = false;
      for (final rawRoot in allowedPublicRoots) {
        final root = rawRoot.trim().replaceAll('\\', '/');
        if (root.isEmpty) continue;
        final cleanRoot = root.endsWith('/')
            ? root.substring(0, root.length - 1)
            : root;
        if (normPath == cleanRoot || normPath.startsWith('$cleanRoot/')) {
          matchedRoot = true;
          break;
        }
      }
      if (!matchedRoot) return false;
    }
    return true;
  }

  static bool _isExtendingCodePoint(int cp) {
    if (cp == 0x200D || cp == 0x20E3) return true;
    if (cp >= 0xFE00 && cp <= 0xFE0F) return true;
    if (cp >= 0x1F3FB && cp <= 0x1F3FF) return true;
    if (cp >= 0x0300 && cp <= 0x036F) return true;
    if (cp >= 0x1AB0 && cp <= 0x1AFF) return true;
    if (cp >= 0x1DC0 && cp <= 0x1DFF) return true;
    if (cp >= 0x20D0 && cp <= 0x20FF) return true;
    if (cp >= 0xFE20 && cp <= 0xFE2F) return true;
    if (cp >= 0xE0020 && cp <= 0xE007F) return true;
    return false;
  }

  static bool _isRegionalIndicator(int cp) =>
      cp >= 0x1F1E6 && cp <= 0x1F1FF;

  static List<String> _splitGraphemes(String value) {
    if (value.isEmpty) return const <String>[];
    final codePoints = value.runes.toList(growable: false);
    final clusters = <String>[];
    var i = 0;
    while (i < codePoints.length) {
      final sb = StringBuffer()..writeCharCode(codePoints[i]);
      final firstCp = codePoints[i];
      i++;
      if (_isRegionalIndicator(firstCp) &&
          i < codePoints.length &&
          _isRegionalIndicator(codePoints[i])) {
        sb.writeCharCode(codePoints[i]);
        i++;
      }
      while (i < codePoints.length) {
        final nextCp = codePoints[i];
        if (nextCp == 0x200D) {
          sb.writeCharCode(nextCp);
          i++;
          if (i < codePoints.length) {
            sb.writeCharCode(codePoints[i]);
            i++;
          }
          continue;
        }
        if (_isExtendingCodePoint(nextCp)) {
          sb.writeCharCode(nextCp);
          i++;
          continue;
        }
        break;
      }
      clusters.add(sb.toString());
    }
    return clusters;
  }

  static String _truncateGraphemes(String value, int maxGraphemes) {
    if (maxGraphemes <= 0 || value.isEmpty) return '';
    final clusters = _splitGraphemes(value);
    if (clusters.length <= maxGraphemes) return value;
    return clusters.take(maxGraphemes).join();
  }

  /// 将摘要裁剪序列化为严格 `<= maxBytes`（默认 20KB）的 JSON 串。
  static String encodeBoundedJson(
    StartupHomeDigest digest, {
    int maxBytes = maxDigestBytes,
  }) {
    if (maxBytes <= 0) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be positive');
    }
    final safeCards = digest.cards
        .where((c) => isSafePublicCoverPath(c.coverPath))
        .take(maxCards)
        .map((c) {
          final safeAlbumId = _truncateGraphemes(c.albumId, 128);
          final safeTitle = _truncateGraphemes(c.title, 64);
          final safeCover = _truncateGraphemes(c.coverPath, 1024);
          final safeThumb =
              (c.diskThumbPath != null &&
                  isSafePublicCoverPath(c.diskThumbPath!))
              ? _truncateGraphemes(c.diskThumbPath!, 1024)
              : null;
          return StartupDigestAlbumCard(
            albumId: safeAlbumId,
            title: safeTitle,
            coverPath: safeCover,
            sha256: c.sha256,
            diskThumbPath: safeThumb,
            photoCount: c.photoCount < 0 ? 0 : c.photoCount,
            isPinned: c.isPinned,
          );
        })
        .toList();

    var candidate = StartupHomeDigest(
      schemaVersion: digest.schemaVersion,
      themePackId: _truncateGraphemes(digest.themePackId, 32),
      isDark: digest.isDark,
      coupleLabel: _truncateGraphemes(digest.coupleLabel, 48),
      anniversaryDate: _truncateGraphemes(digest.anniversaryDate, 32),
      albumCount: digest.albumCount < 0 ? 0 : digest.albumCount,
      photoCount: digest.photoCount < 0 ? 0 : digest.photoCount,
      cards: safeCards,
      albumSortMode: AlbumSortMode.fromWireName(digest.albumSortMode).wireName,
    );

    var encoded = jsonEncode(candidate.toJson());
    while (utf8.encode(encoded).length > maxBytes && safeCards.isNotEmpty) {
      safeCards.removeLast();
      candidate = StartupHomeDigest(
        schemaVersion: candidate.schemaVersion,
        themePackId: candidate.themePackId,
        isDark: candidate.isDark,
        coupleLabel: candidate.coupleLabel,
        anniversaryDate: candidate.anniversaryDate,
        albumCount: candidate.albumCount,
        photoCount: candidate.photoCount,
        cards: safeCards,
        albumSortMode: candidate.albumSortMode,
      );
      encoded = jsonEncode(candidate.toJson());
    }
    if (utf8.encode(encoded).length > maxBytes) {
      var minimal = StartupHomeDigest(
        schemaVersion: candidate.schemaVersion,
        themePackId: candidate.themePackId,
        isDark: candidate.isDark,
        coupleLabel: candidate.coupleLabel,
        anniversaryDate: candidate.anniversaryDate,
        albumCount: candidate.albumCount,
        photoCount: candidate.photoCount,
        cards: const <StartupDigestAlbumCard>[],
      );
      encoded = jsonEncode(minimal.toJson());
      var byteLen = utf8.encode(encoded).length;

      String shrinkFieldOnce(String current, int excessBytes) {
        final clusters = _splitGraphemes(current);
        if (clusters.isEmpty || clusters.length == 1) return '';
        final curBytes = utf8.encode(current).length;
        final ratio = ((curBytes - excessBytes).clamp(0, curBytes)) / curBytes;
        var nextLen = (clusters.length * ratio).floor();
        if (nextLen >= clusters.length) {
          nextLen = clusters.length - 1;
        }
        return nextLen <= 0 ? '' : clusters.take(nextLen).join();
      }

      while (byteLen > maxBytes && minimal.coupleLabel.isNotEmpty) {
        final nextLabel = shrinkFieldOnce(
          minimal.coupleLabel,
          byteLen - maxBytes,
        );
        minimal = StartupHomeDigest(
          schemaVersion: minimal.schemaVersion,
          themePackId: minimal.themePackId,
          isDark: minimal.isDark,
          coupleLabel: nextLabel,
          anniversaryDate: minimal.anniversaryDate,
          albumCount: minimal.albumCount,
          photoCount: minimal.photoCount,
          cards: const <StartupDigestAlbumCard>[],
        );
        encoded = jsonEncode(minimal.toJson());
        byteLen = utf8.encode(encoded).length;
      }
      while (byteLen > maxBytes && minimal.anniversaryDate.isNotEmpty) {
        final nextDate = shrinkFieldOnce(
          minimal.anniversaryDate,
          byteLen - maxBytes,
        );
        minimal = StartupHomeDigest(
          schemaVersion: minimal.schemaVersion,
          themePackId: minimal.themePackId,
          isDark: minimal.isDark,
          coupleLabel: minimal.coupleLabel,
          anniversaryDate: nextDate,
          albumCount: minimal.albumCount,
          photoCount: minimal.photoCount,
          cards: const <StartupDigestAlbumCard>[],
        );
        encoded = jsonEncode(minimal.toJson());
        byteLen = utf8.encode(encoded).length;
      }
      while (byteLen > maxBytes && minimal.themePackId.isNotEmpty) {
        final nextTheme = shrinkFieldOnce(
          minimal.themePackId,
          byteLen - maxBytes,
        );
        minimal = StartupHomeDigest(
          schemaVersion: minimal.schemaVersion,
          themePackId: nextTheme,
          isDark: minimal.isDark,
          coupleLabel: minimal.coupleLabel,
          anniversaryDate: minimal.anniversaryDate,
          albumCount: minimal.albumCount,
          photoCount: minimal.photoCount,
          cards: const <StartupDigestAlbumCard>[],
        );
        encoded = jsonEncode(minimal.toJson());
        byteLen = utf8.encode(encoded).length;
      }
      if (byteLen > maxBytes) {
        throw ArgumentError.value(
          maxBytes,
          'maxBytes',
          'too small to hold minimal StartupHomeDigest ($byteLen bytes)',
        );
      }
    }
    assert(utf8.encode(encoded).length <= maxBytes);
    return encoded;
  }

  /// 按与首页一致的排序规则构建首屏摘要卡片，确保冷启首帧与全量库顺序 0 跳变。
  static List<StartupDigestAlbumCard> buildOrderedCards(
    Iterable<AlbumModel> albums, {
    AlbumSortMode sortMode = AlbumSortMode.recentlyUpdated,
    List<String> customOrderIds = const <String>[],
    String? Function(String? sha256)? diskThumbPathResolver,
    Iterable<String>? allowedPublicRoots,
  }) {
    final ordered = AlbumOrderHelper.sortAlbums(
      albums,
      mode: sortMode,
      customOrderIds: customOrderIds,
    );
    final cards = <StartupDigestAlbumCard>[];
    for (final album in ordered) {
      if (cards.length >= maxCards) break;
      final coverPhoto = album.coverPhotoOrNull;
      if (coverPhoto == null) continue;
      final coverPath = coverPhoto.assetPath.trim();
      if (!isSafePublicCoverPath(
        coverPath,
        allowedPublicRoots: allowedPublicRoots,
      )) {
        continue;
      }
      final sha = coverPhoto.sha256?.trim().toLowerCase();
      final rawThumb = diskThumbPathResolver?.call(sha)?.trim();
      final safeThumb =
          (rawThumb != null &&
              rawThumb.isNotEmpty &&
              isSafePublicCoverPath(
                rawThumb,
                allowedPublicRoots: allowedPublicRoots,
              ))
          ? rawThumb
          : null;
      cards.add(
        StartupDigestAlbumCard(
          albumId: album.albumId,
          title: album.title,
          coverPath: coverPath,
          sha256: (sha != null && sha.isNotEmpty) ? sha : null,
          diskThumbPath: safeThumb,
          photoCount: album.photos.length,
          isPinned: album.isPinned,
        ),
      );
    }
    return List<StartupDigestAlbumCard>.unmodifiable(cards);
  }

  static Future<bool> save(
    StartupHomeDigest digest, {
    MethodChannel? channelOverride,
  }) async {
    final channel = channelOverride ?? _channel;
    try {
      final json = encodeBoundedJson(digest);
      final raw = await channel.invokeMethod<Object?>('write', <String, Object?>{
        'fileName': fileName,
        'content': json,
      });
      if (raw is bool) return raw;
      if (raw is Map && raw['ok'] is bool) return raw['ok'] as bool;
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<StartupHomeDigest?> load({
    MethodChannel? channelOverride,
  }) async {
    final channel = channelOverride ?? _channel;
    try {
      String? content;
      try {
        final detailed = await channel.invokeMethod<Object?>(
          'readDetailed',
          <String, Object?>{'fileName': fileName},
        );
        if (detailed is Map) {
          if (detailed['ok'] == false || detailed['exists'] == false) {
            return null;
          }
          final rawContent = detailed['content'];
          if (rawContent is String) {
            content = rawContent;
          }
        } else if (detailed is String) {
          content = detailed;
        }
      } on MissingPluginException {
        content = await channel.invokeMethod<String>(
          'read',
          <String, Object?>{'fileName': fileName},
        );
      }
      if (content == null || content.trim().isEmpty) {
        return null;
      }
      if (utf8.encode(content).length > maxDigestBytes * 2) {
        return null;
      }
      final decoded = jsonDecode(content);
      return StartupHomeDigest.tryFromJson(decoded);
    } catch (_) {
      return null;
    }
  }
}
