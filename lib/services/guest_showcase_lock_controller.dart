import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../theme/app_theme.dart';
import '../widgets/glass_toast.dart';
import '../models/couple_space_model.dart';
import 'album_library_store.dart';
import 'sync/couple_space_store.dart';
import 'vault_service.dart';
import 'vault_store.dart';
import 'voice_note_service.dart';

/// Only the native owner verifier can clear a committed lock. A restart has
/// no in-memory selection, so it opens the verification screen alone.
class GuestShowcaseLockController extends ChangeNotifier {
  static final instance = GuestShowcaseLockController();
  bool _locked = false;
  int _lockRevision = 0;

  /// A late owner action stays invalid even if the guest session already ended.
  int get lockRevision => _lockRevision;

  void _setLocked(bool value) {
    if (_locked == value) return;
    _locked = value;
    _lockRevision++;
  }

  bool _busy = false;
  bool _biometric = false;
  bool _primary = false;
  bool get locked => _locked;
  bool get biometric => _biometric;
  bool get primary => _primary;
  String _albumId = '';
  String _initialId = '';
  String get initialId => _initialId;
  List<PhotoItem> _photos = const [];
  List<PhotoItem> get photos => _photos;
  AlbumLibraryStore? _library;
  CoupleSpaceStore? _couple;
  VaultStore? _vault;

  Future<bool> _readStatus() async {
    final status = await VaultService.defaultChannel
        .invokeMapMethod<String, dynamic>('guestStatus');
    if (status == null || status['locked'] is! bool) {
      throw const FormatException();
    }
    _biometric = status['biometric'] == true;
    _primary = status['primary'] == true;
    return status['locked'] == true;
  }

  Future<void> restore() async {
    try {
      _setLocked(await _readStatus());
    } catch (_) {
      _setLocked(true);
    }
    notifyListeners();
  }

  static bool _safe(PhotoItem photo, CoupleSpaceStore? couple) {
    if (photo.id.trim().isEmpty ||
        photo.isSyncedRemoteBlob ||
        !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath) ||
        (photo.hasLocalMotionVideo &&
            !LibraryQuerySelector.isPublicSafeAssetPath(
              photo.motionVideoPath!,
            ))) {
      return false;
    }
    if (couple == null) return true;
    final engine = couple.mergeEngine;
    final record = engine.photos[engine.resolveCanonicalPhotoId(photo.id)];
    return record == null ||
        (!record.isTrashed &&
            record.layer != SpaceIsolationLayer.surpriseDraft &&
            !record.hiddenByMemberIds.contains(couple.myMemberId));
  }

  List<PhotoItem> _available() {
    final couple = _couple;
    if (couple != null &&
        (!couple.isLoaded ||
            couple.loadFailed ||
            couple.isStorageFrozen ||
            couple.mergeEngine.albumForMedia(_albumId)?.isSealedSurprise ==
                true)) {
      return const [];
    }
    final album = _library?.albumById(_albumId);
    if (album == null) return const [];
    return album.photos.where((p) => _safe(p, couple)).toList();
  }

  void _prune() {
    if (!_locked || _photos.isEmpty) return;
    final current = {for (final p in _available()) p.id: p};
    final kept = _photos.where((p) {
      final match = current[p.id];
      return match != null &&
          match.assetPath == p.assetPath &&
          match.sha256 == p.sha256 &&
          match.motionVideoPath == p.motionVideoPath;
    }).toList();
    if (kept.length == _photos.length) return;
    _photos = List.unmodifiable(kept);
    notifyListeners();
  }

  Future<bool> begin(
    BuildContext context, {
    required AlbumLibraryStore library,
    required CoupleSpaceStore? couple,
    required String albumId,
    Set<String>? selectedIds,
    String? initialId,
  }) async {
    if (_busy || locked || albumId.isEmpty) return false;
    _busy = true;
    final vault = VaultScope.readMaybeOf(context);
    var message = '暂时无法开启展示锁定，请稍后重试';
    var committing = false;
    try {
      if (vault?.isDecoyMode == true) return false;
      _library = library;
      _couple = couple;
      _albumId = albumId;
      _photos = List.unmodifiable(
        _available().where(
          (p) => selectedIds == null || selectedIds.contains(p.id),
        ),
      );
      if (_photos.isEmpty ||
          _photos.map((p) => p.id).toSet().length != _photos.length ||
          (selectedIds != null && _photos.length != selectedIds.length) ||
          (initialId != null && !_photos.any((p) => p.id == initialId))) {
        message = '没有可展示的照片，或所选照片已不可用';
        return false;
      }
      _initialId = initialId ?? _photos.first.id;
      if (await _readStatus()) {
        _photos = const [];
        _setLocked(true);
        notifyListeners();
        return true;
      }
      if (!_primary && !_biometric) {
        message = '请先设置系统生物识别或暗室主密码，再开启展示锁定';
        return false;
      }
      if (vault?.isUnlocked == true) await vault!.lock();
      if (vault?.isUnlocked == true) return false;
      await VoiceNoteService.instance.stopPlayback();
      if (!context.mounted) return false;
      FocusManager.instance.primaryFocus?.unfocus();
      committing = true;
      final result = await VaultService.defaultChannel.invokeMethod<bool>(
        'guestBegin',
      );
      if (result != true) {
        _photos = const [];
        await restore();
        return locked;
      }
      _setLocked(true);
      _vault = vault;
      library.addListener(_prune);
      couple?.addListener(_prune);
      _prune();
      notifyListeners();
      unawaited(vault?.acquireTransientScreenSecure('guest_showcase'));
      return true;
    } catch (_) {
      if (committing) {
        _photos = const [];
        await restore();
      }
      return locked;
    } finally {
      _busy = false;
      if (!locked) {
        _clear();
        if (context.mounted) {
          GlassToast.show(
            context,
            message,
            theme: AdaptivePhotoTheme.fromGalleryTheme(
              themeId: library.effectiveGalleryTheme(),
            ),
          );
        }
      }
    }
  }

  Future<bool> verify({String? pin}) async {
    if (!locked || _busy) return false;
    _busy = true;
    try {
      final success = await VaultService.defaultChannel.invokeMethod<bool>(
        'guestExit',
        {'pin': ?pin},
      );
      if (success != true) return false;
      _clear();
      _setLocked(false);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    } finally {
      _busy = false;
    }
  }

  void _clear() {
    _library?.removeListener(_prune);
    _couple?.removeListener(_prune);
    unawaited(_vault?.releaseTransientScreenSecure('guest_showcase'));
    _library = null;
    _couple = null;
    _vault = null;
    _photos = const [];
    _albumId = '';
    _initialId = '';
  }
}
