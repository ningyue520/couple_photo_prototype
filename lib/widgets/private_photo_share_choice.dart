import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/album_library_store.dart';
import '../services/media_import_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_motion.dart';
import '../theme/theme_typography.dart';

/// V12.4 H6 分享前格式与权限预检状态。
enum _PrivateSharePreflightStatus {
  skippedLegacyNoPaths,
  checking,
  overLimit,
  revoked,
  unavailable,
  checked,
}

/// 分享确认对话框：
/// - 传入 [filePaths] 时真实调用 [MediaImportService.checkPrivatePhotos] 进行逐项预检；
/// - 超过 50 张、返回 null（不可用/未知/撤权）或任一项返回 false 时严格禁用「隐私分享」；
/// - 绝不猜测具体不支持原因（如 ICC/HEIC），绝不自动降级发送原图，不记忆原图为默认；
/// - 返回 `true` 表示隐私副本（静图），`false` 表示显式原图，`null` 表示取消/返回重选。
Future<bool?> choosePrivatePhotoShare(
  BuildContext context, {
  List<String>? filePaths,
  int motionCount = 0,
  bool Function()? canPublish,
  Listenable? authorizationListenable,
  MediaImportService? mediaService,
}) {
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => _PrivatePhotoShareChoiceDialog(
      filePaths: filePaths,
      motionCount: motionCount,
      canPublish: canPublish,
      authorizationListenable: authorizationListenable,
      mediaService: mediaService ?? MediaImportService.instance,
    ),
  );
}

class _PrivatePhotoShareChoiceDialog extends StatefulWidget {
  const _PrivatePhotoShareChoiceDialog({
    this.filePaths,
    this.motionCount = 0,
    this.canPublish,
    this.authorizationListenable,
    required this.mediaService,
  });

  final List<String>? filePaths;
  final int motionCount;
  final bool Function()? canPublish;
  final Listenable? authorizationListenable;
  final MediaImportService mediaService;

  @override
  State<_PrivatePhotoShareChoiceDialog> createState() =>
      _PrivatePhotoShareChoiceDialogState();
}

class _PrivatePhotoShareChoiceDialogState
    extends State<_PrivatePhotoShareChoiceDialog> {
  static const int _maxPreflightCount = 50;

  late _PrivateSharePreflightStatus _status;
  List<bool>? _flags;
  int _checkEpoch = 0;

  bool get _isAuthorized => widget.canPublish?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.authorizationListenable?.addListener(_onAuthorizationChanged);
    final paths = widget.filePaths;
    if (paths == null) {
      _status = _PrivateSharePreflightStatus.skippedLegacyNoPaths;
      return;
    }
    if (!_isAuthorized) {
      _status = _PrivateSharePreflightStatus.revoked;
      return;
    }
    if (paths.isEmpty || paths.length > _maxPreflightCount) {
      _status = _PrivateSharePreflightStatus.overLimit;
      return;
    }
    _status = _PrivateSharePreflightStatus.checking;
    unawaited(_runPreflight(paths));
  }

  @override
  void dispose() {
    widget.authorizationListenable?.removeListener(_onAuthorizationChanged);
    super.dispose();
  }

  void _onAuthorizationChanged() {
    if (!mounted) return;
    if (!_isAuthorized && _status != _PrivateSharePreflightStatus.revoked) {
      setState(() {
        _flags = null;
        _status = _PrivateSharePreflightStatus.revoked;
      });
    }
  }

  void _confirmSelection(bool privacy) {
    if (!_isAuthorized) {
      Navigator.pop(context, null);
      return;
    }
    Navigator.pop(context, privacy);
  }

  Future<void> _runPreflight(List<String> paths) async {
    final epoch = ++_checkEpoch;
    final flags = await widget.mediaService.checkPrivatePhotos(
      paths,
      canPublish: () => mounted && _isAuthorized,
    );
    if (!mounted || epoch != _checkEpoch) return;
    if (!_isAuthorized) {
      setState(() {
        _flags = null;
        _status = _PrivateSharePreflightStatus.revoked;
      });
      return;
    }
    if (flags == null) {
      setState(() {
        _flags = null;
        _status = _PrivateSharePreflightStatus.unavailable;
      });
      return;
    }
    setState(() {
      _flags = flags;
      _status = _PrivateSharePreflightStatus.checked;
    });
  }

  @override
  Widget build(BuildContext context) {
    final paths = widget.filePaths;
    final int selectedCount = paths?.length ?? 0;
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    final ColorScheme scheme = Theme.of(context).colorScheme;

    final int supportedCount =
        _flags?.where((ok) => ok).length ?? 0;
    final int unsupportedCount =
        _flags == null ? 0 : (_flags!.length - supportedCount);

    final bool canChoosePrivate = switch (_status) {
      _PrivateSharePreflightStatus.skippedLegacyNoPaths => _isAuthorized,
      _PrivateSharePreflightStatus.checked =>
        _isAuthorized && _flags != null && unsupportedCount == 0 && supportedCount > 0,
      _PrivateSharePreflightStatus.checking ||
      _PrivateSharePreflightStatus.overLimit ||
      _PrivateSharePreflightStatus.revoked ||
      _PrivateSharePreflightStatus.unavailable => false,
    };

    final bool canChooseOriginal = switch (_status) {
      _PrivateSharePreflightStatus.revoked => false,
      _PrivateSharePreflightStatus.overLimit => false,
      _ => _isAuthorized,
    };

    final String titleText = paths == null
        ? '分享照片'
        : '分享结果预览（已选 $selectedCount 张）';

    final String statusNotice = switch (_status) {
      _PrivateSharePreflightStatus.skippedLegacyNoPaths =>
        '原图可能暴露位置和设备信息。隐私分享仅发送移除这些信息的静态副本，画面中的车牌、人脸和文字仍可见。',
      _PrivateSharePreflightStatus.checking =>
        '正在检查所选 $selectedCount 张照片是否支持生成隐私副本…',
      _PrivateSharePreflightStatus.overLimit =>
        '已选 $selectedCount 张，超出单次最多 $_maxPreflightCount 张的分享与预检上限。无法发起外发，请返回重选。',
      _PrivateSharePreflightStatus.revoked =>
        '所选照片的访问权限或共享状态已变化，已停止外发，请返回重选。',
      _PrivateSharePreflightStatus.unavailable =>
        '当前无法确认所选照片是否支持隐私副本，已禁用隐私分享（不会自动改发原图）。你可以返回重选，或自行选择分享原图。',
      _PrivateSharePreflightStatus.checked =>
        unsupportedCount > 0
            ? '预检结果：支持隐私副本 $supportedCount 张 · 不支持 $unsupportedCount 张。存在不支持项时无法直接发送隐私副本，也不会自动改发原图，请返回重选。'
            : '预检通过：全部 $supportedCount 张支持隐私副本（移除定位、设备及扩展元信息，仅输出静图）。',
    };

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          statusNotice,
          key: const Key('private_share_preflight_summary'),
          style: ThemeTypography.bodyStyle(
            color:
                (_status == _PrivateSharePreflightStatus.revoked ||
                    _status == _PrivateSharePreflightStatus.overLimit ||
                    unsupportedCount > 0)
                ? scheme.error
                : scheme.onSurface,
            fontSize: 13.8,
          ),
        ),
        if (paths != null &&
            _status != _PrivateSharePreflightStatus.revoked &&
            _status != _PrivateSharePreflightStatus.overLimit) ...<Widget>[
          const SizedBox(height: 8),
          if (widget.motionCount > 0) ...<Widget>[
            Text(
              '含 ${widget.motionCount} 张实况照片：隐私副本只分享静图，附加动态片段会被移除。',
              key: const Key('private_share_motion_still_notice'),
              style: ThemeTypography.editorialCaptionStyle(
                color: scheme.onSurfaceVariant,
                fontSize: 12.5,
              ),
            ),
            const SizedBox(height: 4),
          ],
          Text(
            '画面中的车牌、人脸和文字仍然可见；交出给系统分享面板后无法撤回。',
            style: ThemeTypography.editorialCaptionStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12.5,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '选择「分享原图」可能包含定位、设备信息或动态内容，每次均需手动选择且不设为默认。',
            style: ThemeTypography.editorialCaptionStyle(
              color: scheme.onSurfaceVariant,
              fontSize: 12.2,
            ),
          ),
        ],
      ],
    );

    return AlertDialog(
      key: const Key('private_photo_share_choice_dialog'),
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: Text(
        titleText,
        style: ThemeTypography.sectionHeadingStyle(
          color: scheme.onSurface,
          fontSize: 16.5,
        ),
      ),
      content: reduceMotion
          ? body
          : AnimatedSwitcher(
              duration: AppMotion.quickSwitch,
              child: KeyedSubtree(
                key: ValueKey<_PrivateSharePreflightStatus>(_status),
                child: body,
              ),
            ),
      actions: <Widget>[
        Semantics(
          button: true,
          excludeSemantics: true,
          label: '取消',
          onTap: () => Navigator.pop(context),
          child: TextButton(
            key: const Key('private_share_cancel_btn'),
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
        Semantics(
          button: true,
          enabled: canChooseOriginal,
          excludeSemantics: true,
          label: '分享原图',
          onTap: canChooseOriginal ? () => _confirmSelection(false) : null,
          child: TextButton(
            key: const Key('private_share_original_btn'),
            onPressed: canChooseOriginal
                ? () => _confirmSelection(false)
                : null,
            child: const Text('分享原图'),
          ),
        ),
        Semantics(
          button: true,
          enabled: canChoosePrivate,
          excludeSemantics: true,
          label: '隐私分享',
          onTap: canChoosePrivate ? () => _confirmSelection(true) : null,
          child: FilledButton(
            key: const Key('private_share_protected_btn'),
            onPressed: canChoosePrivate
                ? () => _confirmSelection(true)
                : null,
            child: const Text('隐私分享'),
          ),
        ),
      ],
    );
  }
}

/// Captures the authority and path shown before the confirmation dialog.
class PhotoShareSnapshot {
  PhotoShareSnapshot(this.entry, this.library, this.space)
    : _wasPaired = space?.isPaired ?? false,
      _memberId = space?.myMemberId,
      _spaceId = space?.space.spaceId,
      _partnerId = space?.space.partner?.memberId,
      _deviceId = space?.myDeviceId,
      _record = _recordFor(space, entry.photo.id);

  final LibraryPhotoEntry entry;
  final AlbumLibraryStore library;
  final CoupleSpaceStore? space;
  final bool _wasPaired;
  final String? _memberId;
  final String? _spaceId;
  final String? _partnerId;
  final String? _deviceId;
  final SyncPhotoRecord? _record;

  static SyncPhotoRecord? _recordFor(CoupleSpaceStore? space, String id) {
    if (space == null) return null;
    return space.mergeEngine.photos[space.mergeEngine.resolveCanonicalPhotoId(
      id,
    )];
  }

  bool get stillAllowed {
    if (library.isStorageFrozen ||
        (space?.isOutboundSyncBlocked ?? false) ||
        space?.space.spaceId != _spaceId ||
        space?.space.partner?.memberId != _partnerId ||
        space?.myDeviceId != _deviceId ||
        (space?.isPaired ?? false) != _wasPaired ||
        space?.myMemberId != _memberId) {
      return false;
    }
    final album = library.albumById(entry.album.albumId);
    if (album == null) return false;
    final matches = album.photos.where(
      (p) => p.id == entry.photo.id && p.assetPath == entry.photo.assetPath,
    );
    if (matches.length != 1) return false;
    final photo = matches.single;
    if (photo.sha256 != entry.photo.sha256 ||
        !photo.isLocalFile ||
        !library.isSearchablePhoto(photo) ||
        !LibraryQuerySelector.isPublicSafeAssetPath(photo.assetPath) ||
        library.trashItems
            .expand((t) => t.allPhotos)
            .any((p) => p.id == photo.id || p.assetPath == photo.assetPath)) {
      return false;
    }
    final current = _recordFor(space, photo.id);
    if (current?.photoId != _record?.photoId ||
        current?.sha256 != _record?.sha256 ||
        current?.albumId != _record?.albumId ||
        current?.layer != _record?.layer) {
      return false;
    }
    if (current != null &&
        (current.isTrashed ||
            space == null ||
            !current.isVisibleTo(space!.myMemberId))) {
      return false;
    }
    return true;
  }
}
