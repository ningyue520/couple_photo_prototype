part of 'rituals_store.dart';

@immutable
class WidgetInstanceBinding {
  const WidgetInstanceBinding({
    required this.widgetId,
    required this.size,
    this.albumId,
    this.anniversaryId,
    this.deliveryPriority,
  });

  final int widgetId;
  final String size;
  final String? albumId;
  final String? anniversaryId;
  final bool? deliveryPriority;

  static WidgetInstanceBinding? parse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['widgetId'];
    final size = raw['size'];
    if (id is! int ||
        id <= 0 ||
        id > 0x7fffffff ||
        size is! String ||
        !const {'2x2', '4x2', '4x4'}.contains(size)) {
      return null;
    }
    String? readId(Object? value) =>
        value is String && value.trim().isNotEmpty ? value.trim() : null;
    final priority = raw['deliveryPriority'];
    return WidgetInstanceBinding(
      widgetId: id,
      size: size,
      albumId: readId(raw['albumId']),
      anniversaryId: readId(raw['anniversaryId']),
      deliveryPriority: priority is bool ? priority : null,
    );
  }
}

extension RitualsWidgetSync on RitualsStore {
  Future<List<WidgetInstanceBinding>> listWidgetInstances() async {
    final raw = await _widgetChannel.invokeMethod<Object?>(
      'listWidgetInstances',
    );
    if (raw is! List) return const [];
    final unique = <int, WidgetInstanceBinding>{};
    for (final value in raw) {
      final binding = WidgetInstanceBinding.parse(value);
      if (binding != null) unique[binding.widgetId] = binding;
    }
    return unique.values.toList(growable: false);
  }

  /// Read after the previous native commit. A concurrent preference write or
  /// privacy refresh must never restore an older collection of bindings.
  Future<bool> publishWidgetSnapshot(
    AlbumLibraryStore library, {
    WidgetInstanceBinding? change,
    Set<String>? hiddenPhotoIds,
  }) {
    return _widgetQueue = _widgetQueue.then((_) async {
      if (_disposed || _storageFrozen) return false;
      try {
        final live = await listWidgetInstances();
        if (_disposed || _storageFrozen) return false;
        if (change != null) {
          final i = live.indexWhere(
            (b) => b.widgetId == change.widgetId && b.size == change.size,
          );
          if (i < 0) return false;
          live[i] = change;
        }
        final snapshot = buildWidgetSnapshot(
          library,
          hiddenPhotoIds: hiddenPhotoIds,
          instances: live,
        );
        return await _widgetChannel.invokeMethod<Object?>(
              'syncWidgetSnapshot',
              snapshot,
            ) ==
            true;
      } on MissingPluginException {
        return false;
      } catch (_) {
        DiagnosticLogService.instance.record(
          module: 'rituals_widget',
          action: 'sync_snapshot',
          code: 'io_error',
        );
        return false;
      }
    });
  }

  /// 构建脱敏桌面小组件快照（严格排除回收站、暗室与「仅对我隐藏」照片，仅含公开活跃照片最多 30 张）。
  Map<String, dynamic> _buildSnapshot(
    AlbumLibraryStore libraryStore, {
    required List<WidgetInstanceBinding> instances,
    DateTime? now,
    Set<String>? hiddenPhotoIds,
  }) {
    final currentNow = now ?? DateTime.now();
    final pref = _state.widgetPreference;
    final resolvedList = libraryStore.resolveAnniversariesOn(currentNow);
    final nearest = resolvedList.isNotEmpty ? resolvedList.first : null;
    AnniversaryItem? primaryItem;
    for (final item in libraryStore.anniversaries) {
      if (item.isPrimary) {
        primaryItem = item;
        break;
      }
    }

    final trashedPhotoIds = libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.id)
        .toSet();
    final trashedPaths = libraryStore.trashItems
        .expand((e) => e.allPhotos)
        .map((p) => p.assetPath)
        .toSet();
    final sealedPaths = <String>{};
    for (final capsule in [
      ...sealedTimeCapsules,
      ..._pendingWidgetSealedCapsules,
    ]) {
      for (final path in capsule.attachedPhotoPaths) {
        sealedPaths.add(path);
        sealedPaths.add(PhotoImageProviders.resolveEffectivePath(path));
        sealedPaths.add(
          PhotoImageProviders.resolveEffectivePath(path, preferOriginal: true),
        );
      }
    }
    final providerHidden = _hiddenPhotoIdsProvider?.call();
    final effectiveHiddenPhotoIds = <String>{
      ...?providerHidden,
      ...?hiddenPhotoIds,
    };

    String? publicPath(String id, String assetPath) {
      bool safe(String path) =>
          !trashedPaths.contains(path) &&
          !sealedPaths.contains(path) &&
          !libraryStore.isPhotoPathDeletedOrPending(path) &&
          RitualsStore._isPublicSafePhotoPath(path);
      if (id.isEmpty ||
          trashedPhotoIds.contains(id) ||
          effectiveHiddenPhotoIds.contains(id) ||
          !safe(assetPath)) {
        return null;
      }
      final path = PhotoImageProviders.resolveEffectivePath(assetPath);
      if (path.startsWith(PhotoImageProviders.syncBlobScheme) ||
          (path != assetPath && !safe(path))) {
        return null;
      }
      return path;
    }

    final delivery = widgetDeliveryProvider?.call();
    List<Map<String, dynamic>> collect(WidgetPreference source, bool priority) {
      final photos = <Map<String, dynamic>>[];
      if (!pref.privacyTextOnly) {
        final candidates = _collectPublicActiveCandidates(libraryStore, source);
        final seenIds = <String>{};

        final album = delivery == null
            ? null
            : libraryStore.albumById(delivery.albumId);
        if (priority && delivery != null && album != null) {
          for (final photo in album.photos) {
            if (!delivery.photoIds.contains(photo.id)) continue;
            final path = publicPath(photo.id, photo.assetPath);
            if (path == null) continue;
            seenIds.add(photo.id);
            photos.add(<String, dynamic>{
              'id': photo.id,
              'albumId': album.albumId,
              'path': path,
              'caption': delivery.note,
              'dateLabel': photo.dateLabel,
              'widgetDelivery': true,
            });
            break;
          }
        }
        for (final entry in candidates) {
          if (photos.length >= RitualsStore.maxSnapshotPhotos) break;
          final photo = entry.photo;
          if (seenIds.contains(photo.id)) continue;
          final path = publicPath(photo.id, photo.assetPath);
          if (path == null) continue;
          seenIds.add(photo.id);
          photos.add(<String, dynamic>{
            'id': photo.id,
            'albumId': entry.album.albumId,
            'path': path,
            'caption': photo.caption,
            'dateLabel': photo.dateLabel,
          });
        }
      }

      return photos;
    }

    final rawOverride = pref.themeOverride?.trim();
    final hasThemeOverride = rawOverride != null && rawOverride.isNotEmpty;
    final effectiveThemeId = hasThemeOverride
        ? rawOverride
        : libraryStore.effectiveGalleryTheme(now: currentNow).storageValue;
    final int? togetherDays = pref.showTogetherDays
        ? AlbumLibraryStore.civilDayCount(
            libraryStore.anniversaryDate,
            currentNow,
          )
        : null;

    final globalPhotos = collect(pref, true);
    final root = <String, dynamic>{
      'coupleLabel': libraryStore.coupleLabel,
      'togetherDays': togetherDays,
      'primaryAnniversaryTitle': primaryItem?.title,
      'nearestAnniversaryTitle': nearest?.cardTitle,
      'nearestAnniversaryDaysUntil': nearest?.daysUntil,
      'nearestAnniversaryDate': nearest?.item.displayDateLabel,
      'themeId': effectiveThemeId,
      'hasThemeOverride': hasThemeOverride,
      'themeScheduleMode': libraryStore.themeScheduleMode.storageValue,
      'dayThemeId': libraryStore.dayThemeId.storageValue,
      'nightThemeId': libraryStore.nightThemeId.storageValue,
      'dayStartMinutes': libraryStore.dayStartMinutes,
      'nightStartMinutes': libraryStore.nightStartMinutes,
      'refreshHours': pref.refreshHours,
      'privacyTextOnly': pref.privacyTextOnly,
      'showTogetherDays': pref.showTogetherDays,
      'updatedAtMs': currentNow.millisecondsSinceEpoch,
      'photos': globalPhotos,
    };
    final overrides = <String, dynamic>{};
    final pools = <(String?, bool), List<Map<String, dynamic>>>{
      (null, true): globalPhotos,
    };
    for (final binding in instances) {
      final albumId = libraryStore.albumById(binding.albumId ?? '')?.albumId;
      final event = resolvedList
          .where((r) => r.item.id == binding.anniversaryId)
          .firstOrNull;
      if (albumId == null &&
          event == null &&
          binding.deliveryPriority == null) {
        continue;
      }
      final priority = binding.deliveryPriority ?? true;
      final pool = pools.putIfAbsent(
        (albumId, priority),
        () => collect(
          albumId == null
              ? pref
              : pref.copyWith(
                  sourceMode: WidgetPreference.sourceModeAlbum,
                  specificAlbumId: albumId,
                ),
          priority,
        ),
      );
      overrides[binding.widgetId.toString()] = {
        'albumId': ?albumId,
        'anniversaryId': ?event?.item.id,
        'deliveryPriority': ?binding.deliveryPriority,
        'snapshot': {
          ...root,
          'photos': pool,
          if (event != null) ...{
            'showTogetherDays': false,
            'togetherDays': null,
            'primaryAnniversaryTitle': event.item.title,
            'nearestAnniversaryTitle': event.cardTitle,
            'nearestAnniversaryDaysUntil': event.daysUntil,
            'nearestAnniversaryDate': event.item.displayDateLabel,
          },
        },
      };
    }
    if (overrides.isNotEmpty) root['perWidgetOverrides'] = overrides;
    return root;
  }
}
