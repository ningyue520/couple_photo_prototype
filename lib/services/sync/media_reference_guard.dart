import 'package:flutter/foundation.dart';

import '../album_library_store.dart';
import '../rituals_store.dart';
import 'couple_space_store.dart';

/// Re-evaluate immediately before deletion. No cached snapshot can grant permission.
class MediaReferenceGuard {
  const MediaReferenceGuard(this.library, this.rituals, this.space);

  final AlbumLibraryStore library;
  final RitualsStore? rituals;
  final CoupleSpaceStore? space;

  static final lastViewed = <String, int>{};

  static void viewed(String? path) {
    if (path == null || !path.startsWith('sync://blob/')) return;
    final hash = path.substring('sync://blob/'.length);
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(hash)) return;
    lastViewed.remove(hash);
    if (lastViewed.length >= 2048) lastViewed.remove(lastViewed.keys.first);
    lastViewed[hash] = DateTime.now().millisecondsSinceEpoch;
  }

  static final ValueNotifier<int> activeReaders = ValueNotifier(0);

  static final Set<Future<void> Function()> _trimBarriers =
      <Future<void> Function()>{};

  static bool get hasTrimBarriers => _trimBarriers.isNotEmpty;

  static void registerTrimBarrier(Future<void> Function() barrier) {
    _trimBarriers.add(barrier);
  }

  static void unregisterTrimBarrier(Future<void> Function() barrier) {
    _trimBarriers.remove(barrier);
  }

  /// Waits for registered native cache-trim barriers to confirm cancellation
  /// under their atomic eviction lock.
  static Future<void> syncTrimBarrier() async {
    if (_trimBarriers.isEmpty) return;
    final barriers = List<Future<void> Function()>.of(_trimBarriers);
    for (final barrier in barriers) {
      await barrier();
    }
  }

  /// A viewer, player, migration or print operation may switch files mid-read.
  static VoidCallback acquire() {
    activeReaders.value++;
    var held = true;
    return () {
      if (!held) return;
      held = false;
      activeReaders.value--;
    };
  }

  /// Acquires a reader lease synchronously and waits until native partner-cache
  /// eviction confirms serialization before returning the release callback.
  static Future<VoidCallback> acquireConfirmed() async {
    final release = acquire();
    try {
      await syncTrimBarrier();
      return release;
    } catch (_) {
      release();
      rethrow;
    }
  }

  static String normalize(String path) =>
      path.trim().replaceAll('\\', '/').toLowerCase();

  Set<String> protectedPaths() => {
    ...library.collectAllActiveMediaPaths().map(normalize),
    ...?rituals?.collectAllReferencedMediaPaths().map(normalize),
    if (rituals != null)
      for (final entry in rituals!.bucketList.completions.values)
        if (entry.photoPathSnapshot != null)
          normalize(entry.photoPathSnapshot!),
  };

  bool canDeleteLocal(String path) {
    if (activeReaders.value != 0 ||
        !library.isLoaded ||
        library.loadFailed ||
        library.isStorageFrozen ||
        rituals?.isLoaded != true ||
        rituals?.isLoadCorrupted != false ||
        rituals?.isStorageFrozen != false ||
        space?.isLoaded != true ||
        space?.loadFailed != false ||
        space?.isStorageFrozen != false) {
      return false;
    }
    final name = normalize(path);
    if (!RegExp(r'(^|/)user_photos/[^/]+$').hasMatch(name) ||
        name.contains('..') ||
        name.contains('vault')) {
      return false;
    }
    return !protectedPaths().contains(name);
  }

  /// All records, including aliases outside the visible album, must agree on the track.
  static bool conflictingMotion(
    String? selected, {
    required bool isMotion,
    required String digest,
  }) =>
      selected != null && (isMotion || digest.isNotEmpty) && selected != digest;

  /// A single protected reference overrides any number of recoverable aliases.
  static Set<String> eligibleHashes({
    required Iterable<String> recoverable,
    required Iterable<String> protected,
  }) {
    if (activeReaders.value != 0) return {};
    return recoverable.toSet()..removeAll(protected);
  }
}
