import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../services/burst_similarity_helper.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/framed_photo_shell.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import 'photo_compare_page.dart';

/// 闪电滑卡筛图退出结果：用于在调用方（如 [AlbumPage]）仍在树上的上下文展示 5 秒撤销条。
class QuickTriageResult {
  const QuickTriageResult({
    this.deletedBatchId,
    this.deletedCount = 0,
  });

  final String? deletedBatchId;
  final int deletedCount;

  bool get hasDeletedBatch =>
      deletedBatchId != null && deletedBatchId!.isNotEmpty && deletedCount > 0;
}

enum _TriageAction { keep, delete, heart }

class _TriageStep {
  const _TriageStep({
    required this.previousIndex,
    required this.photoId,
    required this.action,
    required this.didHeart,
    this.wasPreEliminatedOther = false,
  });

  final int previousIndex;
  final String photoId;
  final _TriageAction action;
  final bool didHeart;
  final bool wasPreEliminatedOther;
}

/// V7.0 120Hz 闪电滑卡筛图页。
///
/// 性能与交互契约：
/// - 顶层卡片拖拽位移严格由独立 [ValueNotifier<Offset>] 驱动，[onPanUpdate] 零 [setState]；
/// - 顶层卡片包裹 [RepaintBoundary]，图片与相框作为 [ValueListenableBuilder.child] 静态复用；
/// - 筛图期间零磁盘写 IO，待删照片全部暂存在 [_pendingDeleteIds]，仅在退出/筛完确认时单次软删入回收站；
/// - 支持右滑保留、左滑待删、上滑心动、无限撤回栈与连拍相似照自动探测双图对比。
class QuickTriagePage extends StatefulWidget {
  const QuickTriagePage({
    super.key,
    required this.albumId,
    required this.libraryStore,
    required this.interactionStore,
    this.initialIndex = 0,
  });

  final String albumId;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final int initialIndex;

  @override
  State<QuickTriagePage> createState() => _QuickTriagePageState();
}

class _QuickTriagePageState extends State<QuickTriagePage>
    with SingleTickerProviderStateMixin {
  static const double _swipeThreshold = 86.0;
  static const double _velocityThreshold = 620.0;

  final ValueNotifier<Offset> _dragOffset = ValueNotifier<Offset>(Offset.zero);
  late final AnimationController _cardAnimCtrl;

  Animation<Offset>? _cardOffsetAnim;
  VoidCallback? _onCardAnimDone;

  late List<PhotoItem> _photos;
  late int _currentIndex;
  final Set<String> _pendingDeleteIds = <String>{};
  final Set<String> _preEliminatedIds = <String>{};
  final Set<String> _precachedKeys = <String>{};
  final Map<String, int> _pendingHeartAdds = <String, int>{};
  final List<_TriageStep> _undoStack = <_TriageStep>[];

  Set<String> _burstBestFrameIds = const <String>{};
  PhotoItem? _similarCandidate;
  bool _isAnimatingOut = false;
  bool _isCommittingExit = false;
  bool _allowSystemPop = false;
  bool _autoPromptedFinishSheet = false;
  bool _didInitialPrecache = false;
  bool _heartsCommitted = false;

  // 高频推进热路径缓存：主题与未变静态子树按引用复用，命中 Flutter Element identical O(1) 短路。
  AlbumModel? _cachedThemeAlbum;
  GalleryThemeId? _cachedThemeId;
  bool? _cachedThemeAmbientTint;
  AdaptivePhotoTheme? _cachedTheme;

  AdaptivePhotoTheme? _cachedOverlayStyleTheme;
  SystemUiOverlayStyle? _cachedOverlayStyle;

  AdaptivePhotoTheme? _cachedTextureTheme;
  Widget? _cachedTextureLayer;

  AdaptivePhotoTheme? _cachedCloseTheme;
  bool? _cachedCloseCompact;
  Widget? _cachedCloseButton;

  String? _cachedTitleText;
  AdaptivePhotoTheme? _cachedTitleTheme;
  bool? _cachedTitleCompact;
  Widget? _cachedTitleWidget;

  AdaptivePhotoTheme? _cachedBurstBadgeTheme;
  Widget? _cachedBurstBestBadge;

  AdaptivePhotoTheme? _cachedCompareTheme;
  bool? _cachedCompareCompact;
  Widget? _cachedCompareCapsule;

  AdaptivePhotoTheme? _cachedDockTheme;
  bool? _cachedDockCompact;
  bool? _cachedDockFinished;
  bool? _cachedDockCanUndo;
  Widget? _cachedActionDock;

  // 背景叠卡轻量缓存（容量上限 4），当 depth=2 推进到 depth=1 时命中 identical 零重建短路。
  final Map<String, Widget> _bgCardCache = <String, Widget>{};

  @override
  void initState() {
    super.initState();
    final album = widget.libraryStore.albumById(widget.albumId);
    _photos = List<PhotoItem>.unmodifiable(album?.photos ?? const <PhotoItem>[]);
    _currentIndex = _photos.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, _photos.length - 1);

    _cardAnimCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 190),
    );
    _cardAnimCtrl.addListener(_onCardAnimTick);
    _cardAnimCtrl.addStatusListener(_onCardAnimStatus);

    _recomputeBurstRecommendations();
    _recomputeSimilarCandidate();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInitialPrecache) {
      _didInitialPrecache = true;
      _precacheUpcoming();
    }
  }

  @override
  void didUpdateWidget(covariant QuickTriagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.albumId != widget.albumId) {
      final album = widget.libraryStore.albumById(widget.albumId);
      _photos = List<PhotoItem>.unmodifiable(
        album?.photos ?? const <PhotoItem>[],
      );
      _currentIndex = _photos.isEmpty
          ? 0
          : widget.initialIndex.clamp(0, _photos.length - 1);
      _pendingDeleteIds.clear();
      _preEliminatedIds.clear();
      _precachedKeys.clear();
      _pendingHeartAdds.clear();
      _undoStack.clear();
      _bgCardCache.clear();
      _autoPromptedFinishSheet = false;
      _heartsCommitted = false;
      _dragOffset.value = Offset.zero;
      _recomputeBurstRecommendations();
      _recomputeSimilarCandidate();
      _precacheUpcoming();
    }
  }

  void _recomputeBurstRecommendations() {
    final groups = BurstSimilarityHelper.groupBurstRuns(_photos);
    if (groups.isEmpty) {
      _burstBestFrameIds = const <String>{};
      return;
    }
    final bestIds = <String>{};
    for (final group in groups) {
      final best = BurstSimilarityHelper.pickBestFrameInBurst(group);
      if (best != null) {
        bestIds.add(best.id);
      }
    }
    _burstBestFrameIds = Set<String>.unmodifiable(bestIds);
  }

  @override
  void dispose() {
    _cardAnimCtrl.removeListener(_onCardAnimTick);
    _cardAnimCtrl.removeStatusListener(_onCardAnimStatus);
    _cardAnimCtrl.dispose();
    _dragOffset.dispose();
    super.dispose();
  }

  void _onCardAnimTick() {
    final anim = _cardOffsetAnim;
    if (anim != null) {
      _dragOffset.value = anim.value;
    }
  }

  void _onCardAnimStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      final callback = _onCardAnimDone;
      _onCardAnimDone = null;
      _cardOffsetAnim = null;
      callback?.call();
    }
  }

  bool _isPhotoActive(PhotoItem photo) =>
      !_preEliminatedIds.contains(photo.id) &&
      !_pendingDeleteIds.contains(photo.id);

  /// 从 [startIndex]（含）起定位下一张未淘汰、未待删的有效照片索引；不存在则返回 `_photos.length`。
  int _nextActiveIndex(int startIndex) {
    var next = startIndex < 0 ? 0 : startIndex;
    while (next < _photos.length && !_isPhotoActive(_photos[next])) {
      next++;
    }
    return next;
  }

  void _recomputeSimilarCandidate() {
    if (_currentIndex >= _photos.length) {
      _similarCandidate = null;
      return;
    }
    final current = _photos[_currentIndex];
    final nextIdx = _nextActiveIndex(_currentIndex + 1);
    if (nextIdx >= _photos.length) {
      _similarCandidate = null;
      return;
    }
    final nextPhoto = _photos[nextIdx];
    _similarCandidate =
        BurstSimilarityHelper.arePhotosSimilar(current, nextPhoto)
        ? nextPhoto
        : null;
  }

  void _precacheUpcoming() {
    if (!mounted || _photos.isEmpty) return;
    final Size? screenSize = MediaQuery.maybeSizeOf(context);
    final double? dprMaybe = MediaQuery.maybeDevicePixelRatioOf(context);
    if (screenSize == null || dprMaybe == null) return;
    final double width = screenSize.width;
    final double dpr = dprMaybe;
    var cachedCount = 0;
    var cursor = _nextActiveIndex(_currentIndex + 1);
    while (cursor < _photos.length && cachedCount < 2) {
      final photo = _photos[cursor];
      cachedCount++;
      final cacheKey = '${photo.assetPath}|${photo.sha256 ?? ''}';
      if (_precachedKeys.add(cacheKey)) {
        final provider = PhotoImageProviders.stillForTier(
          photo.assetPath,
          tier: PhotoDecodeTier.editorialCard,
          logicalScreenWidth: width,
          devicePixelRatio: dpr,
          isAnimated: photo.isAnimatedImage,
          sha256: photo.sha256,
        );
        unawaited(
          precacheImage(
            provider,
            context,
            onError: (Object _, StackTrace? _) {},
          ).catchError((Object _) {}),
        );
      }
      cursor = _nextActiveIndex(cursor + 1);
    }
  }

  int get _effectiveTotal =>
      math.max(0, _photos.length - _preEliminatedIds.length);

  int get _reviewedCount {
    if (_preEliminatedIds.isEmpty) {
      return _currentIndex < _photos.length ? _currentIndex : _photos.length;
    }
    var reviewed = 0;
    for (var i = 0; i < _currentIndex && i < _photos.length; i++) {
      if (!_preEliminatedIds.contains(_photos[i].id)) {
        reviewed++;
      }
    }
    return reviewed;
  }

  int get _keptCount =>
      _undoStack
          .where(
            (s) =>
                s.action == _TriageAction.keep ||
                s.action == _TriageAction.heart,
          )
          .length;

  int get _heartedCount => _undoStack.where((s) => s.didHeart).length;

  void _handlePanStart(DragStartDetails details) {
    if (_isAnimatingOut || _currentIndex >= _photos.length) return;
    if (_cardAnimCtrl.isAnimating) {
      _cardAnimCtrl.stop();
      _cardOffsetAnim = null;
      _onCardAnimDone = null;
    }
  }

  void _handlePanUpdate(DragUpdateDetails details) {
    if (_isAnimatingOut || _currentIndex >= _photos.length) return;
    // 120Hz 硬性契约：拖拽过程绝不调用 setState，只更新局部 ValueNotifier。
    _dragOffset.value = _dragOffset.value + details.delta;
  }

  void _handlePanEnd(DragEndDetails details) {
    if (_isAnimatingOut || _currentIndex >= _photos.length) return;
    final offset = _dragOffset.value;
    final velocity = details.velocity.pixelsPerSecond;

    final bool swipeUpHeart =
        (offset.dy < -_swipeThreshold &&
            offset.dy.abs() >= offset.dx.abs() * 0.85) ||
        (velocity.dy < -_velocityThreshold &&
            velocity.dy.abs() >= velocity.dx.abs());
    final bool swipeRightKeep =
        offset.dx > _swipeThreshold || velocity.dx > _velocityThreshold;
    final bool swipeLeftDelete =
        offset.dx < -_swipeThreshold || velocity.dx < -_velocityThreshold;

    if (swipeUpHeart) {
      _triggerAction(_TriageAction.heart);
    } else if (swipeRightKeep) {
      _triggerAction(_TriageAction.keep);
    } else if (swipeLeftDelete) {
      _triggerAction(_TriageAction.delete);
    } else {
      _springBackToCenter();
    }
  }

  void _handlePanCancel() {
    if (_isAnimatingOut || _currentIndex >= _photos.length) return;
    _springBackToCenter();
  }

  void _springBackToCenter() {
    final bool reduceMotion = AppMotion.reduceMotionOf(context);
    if (reduceMotion) {
      _dragOffset.value = Offset.zero;
      return;
    }
    _cardAnimCtrl.stop();
    _cardAnimCtrl.duration = AppMotion.quickSwitch;
    _cardOffsetAnim = Tween<Offset>(
      begin: _dragOffset.value,
      end: Offset.zero,
    ).animate(
      CurvedAnimation(parent: _cardAnimCtrl, curve: AppMotion.switchCurve),
    );
    _onCardAnimDone = () {
      _dragOffset.value = Offset.zero;
    };
    _cardAnimCtrl.forward(from: 0.0);
  }

  void _triggerAction(_TriageAction action) {
    if (_isAnimatingOut || _currentIndex >= _photos.length) return;
    final photo = _photos[_currentIndex];
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);

    switch (action) {
      case _TriageAction.keep:
        V3HapticsBridge.trigger('light_tap');
      case _TriageAction.delete:
        V3HapticsBridge.trigger('glass_switch');
      case _TriageAction.heart:
        V3HapticsBridge.trigger('heart_bloom');
    }

    if (reduceMotion) {
      _dragOffset.value = Offset.zero;
      _commitStep(photo: photo, action: action);
      return;
    }

    final size = MediaQuery.sizeOf(context);
    final Offset currentOffset = _dragOffset.value;
    final Offset targetOffset = switch (action) {
      _TriageAction.keep => Offset(size.width * 1.25, currentOffset.dy * 0.4),
      _TriageAction.delete => Offset(-size.width * 1.25, currentOffset.dy * 0.4),
      _TriageAction.heart => Offset(currentOffset.dx * 0.35, -size.height * 0.9),
    };

    _isAnimatingOut = true;
    _cardAnimCtrl.stop();
    _cardAnimCtrl.duration = const Duration(milliseconds: 170);
    _cardOffsetAnim = Tween<Offset>(
      begin: currentOffset,
      end: targetOffset,
    ).animate(
      CurvedAnimation(parent: _cardAnimCtrl, curve: Curves.easeInCubic),
    );
    _onCardAnimDone = () {
      _isAnimatingOut = false;
      _dragOffset.value = Offset.zero;
      if (!mounted) return;
      _commitStep(photo: photo, action: action);
    };
    _cardAnimCtrl.forward(from: 0.0);
  }

  void _commitStep({
    required PhotoItem photo,
    required _TriageAction action,
  }) {
    final int prevIndex = _currentIndex;
    bool didHeart = false;
    if (action == _TriageAction.delete) {
      _pendingDeleteIds.add(photo.id);
    } else if (action == _TriageAction.heart) {
      // 筛图期间仅本地内存暂存心动增量，确保全程零磁盘写盘与零异步竞态。
      _pendingHeartAdds[photo.id] = (_pendingHeartAdds[photo.id] ?? 0) + 1;
      didHeart = true;
    }

    _undoStack.add(
      _TriageStep(
        previousIndex: prevIndex,
        photoId: photo.id,
        action: action,
        didHeart: didHeart,
      ),
    );

    final int nextIndex = _nextActiveIndex(prevIndex + 1);
    setState(() {
      _currentIndex = nextIndex;
      _recomputeSimilarCandidate();
    });
    _precacheUpcoming();

    if (_currentIndex >= _photos.length &&
        _pendingDeleteIds.isNotEmpty &&
        !_autoPromptedFinishSheet) {
      _autoPromptedFinishSheet = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _currentIndex >= _photos.length && _pendingDeleteIds.isNotEmpty) {
          unawaited(_showExitConfirmSheet());
        }
      });
    }
  }

  void _handleUndo() {
    if (_isAnimatingOut || _undoStack.isEmpty) return;
    V3HapticsBridge.trigger('light_tap');
    final step = _undoStack.removeLast();
    if (step.action == _TriageAction.delete) {
      _pendingDeleteIds.remove(step.photoId);
    }
    if (step.wasPreEliminatedOther) {
      _preEliminatedIds.remove(step.photoId);
    }
    if (step.didHeart) {
      final currentPending = _pendingHeartAdds[step.photoId] ?? 0;
      if (currentPending <= 1) {
        _pendingHeartAdds.remove(step.photoId);
      } else {
        _pendingHeartAdds[step.photoId] = currentPending - 1;
      }
    }
    _dragOffset.value = Offset.zero;
    setState(() {
      _currentIndex = step.previousIndex;
      _autoPromptedFinishSheet = false;
      _recomputeSimilarCandidate();
    });
  }

  void _commitPendingHeartsOnce() {
    if (_heartsCommitted || _pendingHeartAdds.isEmpty) return;
    _heartsCommitted = true;
    final entries = _pendingHeartAdds.entries
        .where((e) => e.value > 0)
        .toList(growable: false);
    _pendingHeartAdds.clear();
    if (entries.isEmpty) return;
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      if (i == entries.length - 1) {
        if (entry.value > 1) {
          widget.interactionStore.addHearts(entry.key, count: entry.value - 1);
        }
        widget.interactionStore.addHeart(entry.key);
      } else {
        widget.interactionStore.addHearts(entry.key, count: entry.value);
      }
    }
  }

  Future<void> _openCompareWithSimilar() async {
    if (_isAnimatingOut || _currentIndex >= _photos.length) return;
    final current = _photos[_currentIndex];
    final similar = _similarCandidate;
    if (similar == null) return;
    V3HapticsBridge.trigger('light_tap');

    await Navigator.of(context).push<PhotoItem?>(
      GalleryPageRoute<PhotoItem?>(
        builder: (_) => PhotoComparePage(
          photoA: current,
          photoB: similar,
          albumId: widget.albumId,
          libraryStore: widget.libraryStore,
          interactionStore: widget.interactionStore,
          onEliminate: (eliminated) {
            if (!mounted) return;
            if (eliminated.id == current.id) {
              _commitStep(photo: current, action: _TriageAction.delete);
            } else if (eliminated.id == similar.id) {
              _pendingDeleteIds.add(similar.id);
              _preEliminatedIds.add(similar.id);
              _undoStack.add(
                _TriageStep(
                  previousIndex: _currentIndex,
                  photoId: similar.id,
                  action: _TriageAction.delete,
                  didHeart: false,
                  wasPreEliminatedOther: true,
                ),
              );
              setState(() {
                _recomputeSimilarCandidate();
              });
            }
          },
        ),
      ),
    );
  }

  Future<void> _handleAttemptExit() async {
    if (_isCommittingExit) return;
    if (_pendingDeleteIds.isEmpty) {
      _exitSilently();
      return;
    }
    await _showExitConfirmSheet();
  }

  void _exitSilently([QuickTriageResult? result]) {
    _commitPendingHeartsOnce();
    if (!mounted) return;
    setState(() {
      _allowSystemPop = true;
    });
    if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop(result);
    }
  }

  String _describeSoftDeleteFailure(Object error) {
    if (error is AlbumDeletionException) {
      if (error.message != null && error.message!.trim().isNotEmpty) {
        return error.message!.trim();
      }
      final cause = error.cause;
      if (cause is String && cause.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause);
      }
      if (cause is StorageFreezeException &&
          cause.errorCode != null &&
          cause.errorCode!.trim().isNotEmpty) {
        return DiagnosticLogService.describeStructuredError(cause.errorCode);
      }
      return error.displayMessage;
    }
    if (error is StorageFreezeException &&
        error.errorCode != null &&
        error.errorCode!.trim().isNotEmpty) {
      return DiagnosticLogService.describeStructuredError(error.errorCode);
    }
    return '移入回收站失败，原相册已保留，请重试';
  }

  int _estimatePendingDeleteBytes() {
    var total = 0;
    for (final photo in _photos) {
      if (_pendingDeleteIds.contains(photo.id) &&
          photo.fileSizeBytes != null &&
          photo.fileSizeBytes! > 0) {
        total += photo.fileSizeBytes!;
      }
    }
    return total;
  }

  String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).round()} KB';
    }
    return '$bytes B';
  }

  Future<void> _showExitConfirmSheet() async {
    if (_isCommittingExit || _pendingDeleteIds.isEmpty || !mounted) return;
    final theme = _resolveTheme();
    final int pendingCount = _pendingDeleteIds.length;
    final int estimatedBytes = _estimatePendingDeleteBytes();

    final choice = await showGalleryModalSheet<String>(
      context: context,
      theme: theme,
      sheetKey: const Key('triage_exit_confirm_sheet'),
      maxHeightFactor: 0.78,
      contentPadding: const EdgeInsets.fromLTRB(20, 6, 20, 18),
      builder: (sheetCtx) {
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.2,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                        Row(
                          children: <Widget>[
                            Container(
                              width: 38,
                              height: 38,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: theme.dangerColor.withValues(alpha: 0.14),
                              ),
                              child: Icon(
                                Icons.delete_sweep_outlined,
                                size: 20,
                                color: theme.dangerColor,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    '确认整理这 $pendingCount 张照片？',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.sectionHeadingStyle(
                                      color: theme.textPrimary,
                                      fontSize: 16,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    estimatedBytes > 0
                                        ? '预计释放 ${_formatBytes(estimatedBytes)} · 移入 30 天回收站，随时可恢复'
                                        : '将移入 30 天回收站，30 天内可一键恢复',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: theme.textSecondary,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 18),
                        SpringPressable(
                          key: const Key('triage_confirm_trash_btn'),
                          onTap: () => Navigator.of(sheetCtx).pop('commit'),
                          borderRadius: 999,
                          rippleColor: theme.dangerColor,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 18,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.dangerColor,
                            ),
                            child: Center(
                              child: Text(
                                '移入 30 天回收站（$pendingCount 张）',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  fontSize: 13.5,
                                  color: theme.pack.onAccent,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: SpringPressable(
                                key: const Key('triage_discard_exit_btn'),
                                onTap: () =>
                                    Navigator.of(sheetCtx).pop('discard'),
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.pack.cardSurface,
                                    border: Border.all(
                                      color: theme.pack.cardBorder,
                                    ),
                                  ),
                                  child: Center(
                                    child: Text(
                                      '暂不删除退出',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 12.5,
                                        color: theme.textSecondary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: SpringPressable(
                                key: const Key('triage_continue_btn'),
                                onTap: () =>
                                    Navigator.of(sheetCtx).pop('continue'),
                                borderRadius: 999,
                                rippleColor: theme.accent,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(999),
                                    color: theme.pack.controlActiveBg,
                                  ),
                                  child: Center(
                                    child: Text(
                                      '继续筛图',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: ThemeTypography.metaStyle(
                                        fontSize: 12.5,
                                        color: theme.pack.controlActiveFg,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
          ),
        );
      },
    );

    if (!mounted || choice == null || choice == 'continue') return;
    if (choice == 'discard') {
      _exitSilently();
      return;
    }
    if (choice == 'commit') {
      if (_isCommittingExit) return;
      _isCommittingExit = true;
      try {
        final ids = _pendingDeleteIds.toList(growable: false);
        final batchId = await widget.libraryStore.softDeletePhotos(
          albumId: widget.albumId,
          photoIds: ids,
        );
        if (!mounted) return;
        if (batchId == null) {
          GlassToast.show(
            context,
            '未找到可移入回收站的照片，请重试',
            theme: _resolveTheme(),
            icon: Icons.info_outline_rounded,
          );
          return;
        }
        V3HapticsBridge.trigger('heart_bloom');
        final result = QuickTriageResult(
          deletedBatchId: batchId,
          deletedCount: ids.length,
        );
        if (!Navigator.of(context).canPop()) {
          GlassToast.show(
            context,
            '已将 ${ids.length} 张照片移入 30 天回收站',
            theme: _resolveTheme(),
            icon: Icons.delete_outline_rounded,
          );
        }
        _exitSilently(result);
      } catch (error) {
        if (!mounted) return;
        GlassToast.show(
          context,
          _describeSoftDeleteFailure(error),
          theme: _resolveTheme(),
          icon: Icons.error_outline_rounded,
        );
      } finally {
        _isCommittingExit = false;
      }
    }
  }

  AdaptivePhotoTheme _resolveTheme() {
    final album = widget.libraryStore.albumById(widget.albumId);
    final GalleryThemeId effectiveThemeId =
        widget.libraryStore.effectiveGalleryTheme();
    final bool ambientTint = widget.libraryStore.ambientTintEnabled;
    if (_cachedTheme != null &&
        identical(_cachedThemeAlbum, album) &&
        _cachedThemeId == effectiveThemeId &&
        _cachedThemeAmbientTint == ambientTint) {
      return _cachedTheme!;
    }
    final AdaptivePhotoTheme resolved = album != null
        ? AdaptivePhotoTheme.fromAlbumWithPack(
            album,
            themeId: effectiveThemeId,
            ambientTintEnabled: ambientTint,
          )
        : AdaptivePhotoTheme.fromGalleryTheme(
            themeId: effectiveThemeId,
            ambientTintEnabled: ambientTint,
          );
    _cachedThemeAlbum = album;
    _cachedThemeId = effectiveThemeId;
    _cachedThemeAmbientTint = ambientTint;
    _cachedTheme = resolved;
    return resolved;
  }

  SystemUiOverlayStyle _resolveOverlayStyle(AdaptivePhotoTheme theme) {
    if (_cachedOverlayStyle != null &&
        identical(_cachedOverlayStyleTheme, theme)) {
      return _cachedOverlayStyle!;
    }
    _cachedOverlayStyleTheme = theme;
    _cachedOverlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: theme.isLight
          ? Brightness.dark
          : Brightness.light,
      statusBarBrightness: theme.isLight
          ? Brightness.light
          : Brightness.dark,
      systemNavigationBarColor: theme.pack.canvasBase,
      systemNavigationBarIconBrightness: theme.isLight
          ? Brightness.dark
          : Brightness.light,
    );
    return _cachedOverlayStyle!;
  }

  Widget _resolveBurstBestBadge(AdaptivePhotoTheme theme) {
    if (_cachedBurstBestBadge != null &&
        identical(_cachedBurstBadgeTheme, theme)) {
      return _cachedBurstBestBadge!;
    }
    _cachedBurstBadgeTheme = theme;
    _cachedBurstBestBadge = Positioned(
      top: 10,
      right: 10,
      child: Container(
        key: const Key('triage_burst_best_badge'),
        padding: const EdgeInsets.symmetric(
          horizontal: 9,
          vertical: 4.5,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: theme.paperFrameBg.withValues(alpha: 0.92),
          border: Border.all(
            color: theme.accent.withValues(alpha: 0.55),
            width: 0.8,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              Icons.auto_awesome_rounded,
              size: 12.5,
              color: theme.accent,
            ),
            const SizedBox(width: 4),
            Text(
              '清晰最佳帧',
              semanticsLabel: '连拍清晰最佳帧推荐',
              style: ThemeTypography.metaStyle(
                fontSize: 11,
                color: theme.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
    return _cachedBurstBestBadge!;
  }

  Widget _resolveTextureLayer(AdaptivePhotoTheme theme) {
    if (_cachedTextureLayer != null && identical(_cachedTextureTheme, theme)) {
      return _cachedTextureLayer!;
    }
    _cachedTextureTheme = theme;
    _cachedTextureLayer = RepaintBoundary(
      child: SurfaceTextureLayer(theme: theme),
    );
    return _cachedTextureLayer!;
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.libraryStore,
      builder: (context, _) {
        final album = widget.libraryStore.albumById(widget.albumId);
        final theme = _resolveTheme();
        final Size screenSize = MediaQuery.sizeOf(context);
        final double dpr = MediaQuery.devicePixelRatioOf(context);
        final spec = AppWindowSpec.of(context);
        final bool isTablet = spec.isTabletDevice;
        final bool isTabletLandscape = spec.useLeftNavRail;
        final bool useSplit = spec.useCompactSplit || isTabletLandscape;
        final bool isCompactSplit = useSplit && !isTabletLandscape;
        final bool isCompactHeight = spec.isCompactHeight;
        final bool compact =
            !isTabletLandscape &&
            (isCompactHeight ||
                screenSize.width <= 350 ||
                screenSize.height <= 600);
        final bool isFinished = _currentIndex >= _photos.length;
        final Widget mainStage = _photos.isEmpty
            ? _buildEmptyState(theme, compact: compact)
            : isFinished
            ? _buildFinishedState(theme, compact: compact)
            : _buildCardDeckStage(
                theme: theme,
                compact: compact,
                logicalScreenWidth: screenSize.width,
                devicePixelRatio: dpr,
                maxCardWidth: isTablet ? 520.0 : 460.0,
              );
        final double splitHPad = isTabletLandscape
            ? spec.horizontalPadding
            : 12.0;
        final double compactRailWidth = math.min(
          280.0,
          math.max(240.0, screenSize.width * 0.34),
        );

        return PopScope(
          canPop: _allowSystemPop,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) {
              unawaited(_handleAttemptExit());
            }
          },
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: _resolveOverlayStyle(theme),
            child: Scaffold(
              backgroundColor: theme.pack.canvasBase,
              body: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  Positioned.fill(
                    child: _resolveTextureLayer(theme),
                  ),
                  SafeArea(
                    child: useSplit
                        ? Center(
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth:
                                    isTabletLandscape &&
                                        spec.contentMaxWidth.isFinite
                                    ? spec.contentMaxWidth
                                    : screenSize.width,
                              ),
                              child: Column(
                                children: <Widget>[
                                  _buildTopBar(
                                    albumTitle: album?.title ?? '闪电筛图',
                                    theme: theme,
                                    compact: isCompactSplit || isCompactHeight,
                                    horizontalPadding: splitHPad,
                                  ),
                                  Expanded(
                                    child: Padding(
                                      padding: EdgeInsets.fromLTRB(
                                        splitHPad,
                                        isCompactHeight ? 2 : 6,
                                        splitHPad,
                                        isCompactHeight ? 8 : 16,
                                      ),
                                      child: Row(
                                        key: const Key(
                                          'triage_tablet_landscape_split',
                                        ),
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: <Widget>[
                                          Expanded(
                                            flex: isCompactSplit ? 1 : 62,
                                            child: mainStage,
                                          ),
                                          SizedBox(
                                            width: isCompactSplit ? 12 : 20,
                                          ),
                                          if (isCompactSplit)
                                            SizedBox(
                                              width: compactRailWidth,
                                              child: _buildTabletSideConsole(
                                                theme: theme,
                                                isFinished: isFinished,
                                                compact: true,
                                              ),
                                            )
                                          else
                                            Expanded(
                                              flex: 38,
                                              child: _buildTabletSideConsole(
                                                theme: theme,
                                                isFinished: isFinished,
                                                compact: false,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : Column(
                            children: <Widget>[
                              _buildTopBar(
                                albumTitle: album?.title ?? '闪电筛图',
                                theme: theme,
                                compact: compact,
                                horizontalPadding: isTablet
                                    ? spec.horizontalPadding
                                    : null,
                              ),
                              Expanded(child: mainStage),
                              if (_photos.isNotEmpty && !isFinished)
                                SizedBox(
                                  height: compact ? 36 : 42,
                                  child: _similarCandidate != null
                                      ? _buildCompareCapsule(
                                          theme,
                                          compact: compact,
                                        )
                                      : null,
                                ),
                              if (_photos.isNotEmpty)
                                Center(
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: isTablet
                                          ? 540.0
                                          : double.infinity,
                                    ),
                                    child: _buildActionDock(
                                      theme: theme,
                                      compact: compact,
                                      isFinished: isFinished,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTabletSideConsole({
    required AdaptivePhotoTheme theme,
    required bool isFinished,
    bool compact = false,
  }) {
    final int total = _effectiveTotal;
    final int reviewed = _reviewedCount;
    final double progress = total > 0 ? (reviewed / total).clamp(0.0, 1.0) : 0.0;
    final int pendingCount = _pendingDeleteIds.length;
    final bool canUndo = _undoStack.isNotEmpty;
    final bool hasPhotos = _photos.isNotEmpty;

    Widget statTile({
      required String label,
      required int count,
      required Color accentColor,
      VoidCallback? onTap,
    }) {
      final Widget tile = Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 7 : 11,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          color: theme.surfaceSecondary,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              '$count',
              style: ThemeTypography.displayNumeralStyle(
                color: accentColor,
                fontSize: compact ? 18 : 22,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textSecondary,
                fontSize: compact ? 10.5 : 11.2,
              ),
            ),
          ],
        ),
      );
      if (onTap == null) return tile;
      return SpringPressable(
        onTap: onTap,
        borderRadius: 14,
        rippleColor: accentColor,
        child: tile,
      );
    }

    return Center(
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        child: OpticalSurfaceCard(
          key: const Key('triage_tablet_side_console'),
          theme: theme,
          color: theme.cardSurfaceBg,
          borderRadius: compact ? 18 : 22,
          elevation: 0.85,
          padding: EdgeInsets.all(compact ? 12 : 20),
          child: MediaQuery.withClampedTextScaling(
            maxScaleFactor: 1.15,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '筛选进度',
                        style: ThemeTypography.sectionHeadingStyle(
                          color: theme.textPrimary,
                          fontSize: compact ? 13.5 : 15,
                        ),
                      ),
                    ),
                    Text(
                      '$reviewed / $total',
                      style: ThemeTypography.monoMetaStyle(
                        color: theme.accent,
                        fontSize: compact ? 11.5 : 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
                SizedBox(height: compact ? 6 : 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    height: 6,
                    color: theme.surfaceSecondary,
                    alignment: Alignment.centerLeft,
                    child: FractionallySizedBox(
                      widthFactor: progress,
                      child: Container(color: theme.accent),
                    ),
                  ),
                ),
                SizedBox(height: compact ? 10 : 16),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: statTile(
                        label: '已保留',
                        count: _keptCount,
                        accentColor: theme.accent,
                      ),
                    ),
                    SizedBox(width: compact ? 6 : 8),
                    Expanded(
                      child: statTile(
                        label: '心动',
                        count: _heartedCount,
                        accentColor: theme.accent,
                      ),
                    ),
                    SizedBox(width: compact ? 6 : 8),
                    Expanded(
                      child: statTile(
                        label: '待删',
                        count: pendingCount,
                        accentColor: pendingCount > 0
                            ? theme.dangerColor
                            : theme.textSecondary,
                        onTap: pendingCount > 0
                            ? () => unawaited(_showExitConfirmSheet())
                            : null,
                      ),
                    ),
                  ],
                ),
                if (hasPhotos && !isFinished && _similarCandidate != null) ...<Widget>[
                  SizedBox(height: compact ? 8 : 14),
                  _buildCompareCapsule(theme, compact: compact),
                ],
                if (hasPhotos) ...<Widget>[
                  SizedBox(height: compact ? 10 : 16),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _buildDockButton(
                          key: const Key('triage_delete_btn'),
                          icon: Icons.delete_outline_rounded,
                          label: '待删',
                          color: theme.dangerColor,
                          enabled: !isFinished,
                          theme: theme,
                          compact: compact,
                          onTap: () => _triggerAction(_TriageAction.delete),
                        ),
                      ),
                      SizedBox(width: compact ? 6 : 10),
                      Expanded(
                        child: _buildDockButton(
                          key: const Key('triage_keep_btn'),
                          icon: Icons.check_rounded,
                          label: '保留',
                          color: theme.accent,
                          enabled: !isFinished,
                          theme: theme,
                          compact: compact,
                          onTap: () => _triggerAction(_TriageAction.keep),
                        ),
                      ),
                    ],
                  ),
                  SizedBox(height: compact ? 6 : 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: _buildDockButton(
                          key: const Key('triage_undo_btn'),
                          icon: Icons.undo_rounded,
                          label: '撤回',
                          color: theme.textPrimary,
                          enabled: canUndo,
                          theme: theme,
                          compact: compact,
                          onTap: _handleUndo,
                        ),
                      ),
                      SizedBox(width: compact ? 6 : 10),
                      Expanded(
                        child: _buildDockButton(
                          key: const Key('triage_heart_btn'),
                          icon: Icons.favorite_rounded,
                          label: '心动',
                          color: theme.accent,
                          enabled: !isFinished,
                          theme: theme,
                          compact: compact,
                          onTap: () => _triggerAction(_TriageAction.heart),
                        ),
                      ),
                    ],
                  ),
                ],
                SizedBox(height: compact ? 8 : 14),
                Text(
                  '右滑保留 · 左滑待删 · 上滑点亮心动',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: compact ? 10.5 : 11.4,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar({
    required String albumTitle,
    required AdaptivePhotoTheme theme,
    required bool compact,
    double? horizontalPadding,
  }) {
    final int total = _effectiveTotal;
    final int currentDisplay = total == 0
        ? 0
        : math.min(_reviewedCount + 1, total);

    Widget closeBtn;
    if (_cachedCloseButton != null &&
        identical(_cachedCloseTheme, theme) &&
        _cachedCloseCompact == compact) {
      closeBtn = _cachedCloseButton!;
    } else {
      closeBtn = GalleryBackButton(
        key: const Key('triage_close_btn'),
        theme: theme,
        tooltip: '退出闪电筛图',
        onTap: () => unawaited(_handleAttemptExit()),
      );
      _cachedCloseTheme = theme;
      _cachedCloseCompact = compact;
      _cachedCloseButton = closeBtn;
    }

    Widget titleWidget;
    if (_cachedTitleWidget != null &&
        _cachedTitleText == albumTitle &&
        identical(_cachedTitleTheme, theme) &&
        _cachedTitleCompact == compact) {
      titleWidget = _cachedTitleWidget!;
    } else {
      titleWidget = Text(
        albumTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: compact ? 13.5 : 15,
        ),
      );
      _cachedTitleText = albumTitle;
      _cachedTitleTheme = theme;
      _cachedTitleCompact = compact;
      _cachedTitleWidget = titleWidget;
    }

    final double resolvedHPad = horizontalPadding ?? (compact ? 10 : 16);
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          resolvedHPad,
          compact ? 4 : 8,
          resolvedHPad,
          compact ? 4 : 6,
        ),
        child: Row(
          children: <Widget>[
            closeBtn,
            SizedBox(width: compact ? 8 : 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  titleWidget,
                  Text(
                    total == 0
                        ? '暂无照片'
                        : '闪电筛图 · $currentDisplay / $total',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: compact ? 10.5 : 11.5,
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(width: compact ? 6 : 10),
            if (_pendingDeleteIds.isNotEmpty)
              SpringPressable(
                key: const Key('triage_pending_trash_chip'),
                onTap: () => unawaited(_showExitConfirmSheet()),
                borderRadius: 999,
                rippleColor: theme.dangerColor,
                child: _buildPureSurface(
                  theme: theme,
                  borderRadius: 999,
                  fillColor: theme.dangerColor.withValues(alpha: 0.14),
                  borderColor: theme.dangerColor.withValues(alpha: 0.35),
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 9 : 12,
                    vertical: compact ? 5.5 : 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.delete_outline_rounded,
                        size: 14,
                        color: theme.dangerColor,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '待删 ${_pendingDeleteIds.length}',
                        style: ThemeTypography.numeralStyle(
                          fontSize: compact ? 11 : 12,
                          color: theme.dangerColor,
                        ),
                      ),
                    ],
                  ),
                ),
              )
            else
              Container(
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 10,
                  vertical: compact ? 4.5 : 6,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: theme.pack.cardSurface,
                  border: Border.all(color: theme.pack.cardBorder),
                ),
                child: Text(
                  '已筛 $_reviewedCount',
                  style: ThemeTypography.numeralStyle(
                    fontSize: compact ? 11 : 12,
                    color: theme.textSecondary,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildCardDeckStage({
    required AdaptivePhotoTheme theme,
    required bool compact,
    required double logicalScreenWidth,
    required double devicePixelRatio,
    double maxCardWidth = 460.0,
  }) {
    // 收集最多 3 张可见卡片（顶层 + 后方 2 张有效照片，统一复用 _nextActiveIndex）
    final visibleIndices = <int>[];
    var cursor = _nextActiveIndex(_currentIndex);
    while (cursor < _photos.length && visibleIndices.length < 3) {
      visibleIndices.add(cursor);
      cursor = _nextActiveIndex(cursor + 1);
    }
    if (visibleIndices.isEmpty) {
      return _buildFinishedState(theme, compact: compact);
    }

    return Padding(
      key: const Key('triage_photo_stage'),
      padding: EdgeInsets.fromLTRB(
        compact ? 8 : 20,
        compact ? 2 : 8,
        compact ? 8 : 20,
        compact ? 2 : 8,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final double maxW = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : logicalScreenWidth - (compact ? 16 : 40);
          final double maxH = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 420.0;
          final double cardWidth = math.min(maxW, maxCardWidth);
          final double cardMetaH = compact ? 72.0 : 90.0;
          final double stackReserve = compact ? 12.0 : 24.0;
          final double availPhotoH = math.max(
            80.0,
            maxH - cardMetaH - stackReserve,
          );
          final double photoHeight = math.min(560.0, availPhotoH);

          return Stack(
            alignment: Alignment.center,
            children: <Widget>[
              for (var depth = visibleIndices.length - 1; depth >= 0; depth--)
                if (depth > 0)
                  _buildBackgroundCard(
                    photo: _photos[visibleIndices[depth]],
                    depth: depth,
                    cardWidth: cardWidth,
                    photoHeight: photoHeight,
                    theme: theme,
                    compact: compact,
                    logicalScreenWidth: cardWidth,
                    devicePixelRatio: devicePixelRatio,
                  )
                else
                  _buildTopInteractiveCard(
                    photo: _photos[visibleIndices[0]],
                    index: visibleIndices[0],
                    cardWidth: cardWidth,
                    photoHeight: photoHeight,
                    theme: theme,
                    compact: compact,
                    logicalScreenWidth: cardWidth,
                    devicePixelRatio: devicePixelRatio,
                  ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBackgroundCard({
    required PhotoItem photo,
    required int depth,
    required double cardWidth,
    required double photoHeight,
    required AdaptivePhotoTheme theme,
    required bool compact,
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) {
    final double scale = 1.0 - depth * 0.045;
    final double dy = depth * (compact ? 6.0 : 12.0);
    final String cacheKey =
        '${photo.id}|${cardWidth.round()}|${photoHeight.round()}|$compact|${theme.pack.id.name}';
    Widget? cachedSurface = _bgCardCache[cacheKey];
    if (cachedSurface == null) {
      final pack = theme.pack;
      final double outerRadius = compact
          ? (pack.cardRadius * 0.78).clamp(10.0, 18.0)
          : pack.cardRadius;
      final double innerRadius = compact
          ? (pack.photoRadius * 0.78).clamp(6.0, 12.0)
          : pack.photoRadius;
      final double framePad = compact ? 6.0 : 10.0;
      final ImageProvider provider = PhotoImageProviders.stillForTier(
        photo.assetPath,
        tier: PhotoDecodeTier.editorialCard,
        logicalScreenWidth: logicalScreenWidth,
        devicePixelRatio: devicePixelRatio,
        isAnimated: photo.isAnimatedImage,
        sha256: photo.sha256,
      );
      cachedSurface = SizedBox(
        width: cardWidth,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(outerRadius),
            color: theme.paperFrameBg,
            border: Border.all(
              color: theme.cardBorderColor,
              width: pack.cardBorderWidth,
            ),
          ),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              framePad,
              framePad,
              framePad,
              compact ? 48.0 : 58.0,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(innerRadius),
              child: ColoredBox(
                color: pack.cardSurface,
                child: Image(
                  image: provider,
                  fit: BoxFit.cover,
                  alignment: photo.smartAlignment,
                  width: double.infinity,
                  height: photoHeight,
                  gaplessPlayback: true,
                  errorBuilder: (_, _, _) => SizedBox(height: photoHeight),
                ),
              ),
            ),
          ),
        ),
      );
      if (_bgCardCache.length >= 4) {
        _bgCardCache.remove(_bgCardCache.keys.first);
      }
      _bgCardCache[cacheKey] = cachedSurface;
    }

    return IgnorePointer(
      key: ValueKey<String>('triage_bg_${photo.id}'),
      child: RepaintBoundary(
        child: Transform.translate(
          offset: Offset(0, dy),
          child: Transform.scale(
            scale: scale,
            child: FadeTransition(
              opacity: AlwaysStoppedAnimation<double>(
                (1.0 - depth * 0.22).clamp(0.45, 1.0),
              ),
              child: cachedSurface,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopInteractiveCard({
    required PhotoItem photo,
    required int index,
    required double cardWidth,
    required double photoHeight,
    required AdaptivePhotoTheme theme,
    required bool compact,
    required double logicalScreenWidth,
    required double devicePixelRatio,
  }) {
    // 静态照片装裱内容作为 ValueListenableBuilder.child，拖拽 120Hz 期间零重建。
    final Widget staticCard = _buildPhotoCardSurface(
      key: ValueKey<String>('triage_card_${photo.id}_$index'),
      photo: photo,
      cardWidth: cardWidth,
      photoHeight: photoHeight,
      theme: theme,
      compact: compact,
      logicalScreenWidth: logicalScreenWidth,
      devicePixelRatio: devicePixelRatio,
      showBurstBadges: true,
    );

    return RepaintBoundary(
      child: GestureDetector(
        key: const Key('triage_top_card_gesture'),
        behavior: HitTestBehavior.opaque,
        onPanStart: _handlePanStart,
        onPanUpdate: _handlePanUpdate,
        onPanEnd: _handlePanEnd,
        onPanCancel: _handlePanCancel,
        child: ValueListenableBuilder<Offset>(
          valueListenable: _dragOffset,
          child: staticCard,
          builder: (context, offset, child) {
            final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
            final double rotation = reduceMotion
                ? 0.0
                : (offset.dx / 380.0).clamp(-0.22, 0.22);
            final double keepAlpha = (offset.dx / _swipeThreshold).clamp(
              0.0,
              1.0,
            );
            final double deleteAlpha = (-offset.dx / _swipeThreshold).clamp(
              0.0,
              1.0,
            );
            final double heartAlpha =
                (offset.dy < -16 && offset.dy.abs() >= offset.dx.abs() * 0.8)
                ? (-offset.dy / _swipeThreshold).clamp(0.0, 1.0)
                : 0.0;

            return Transform.translate(
              offset: offset,
              child: Transform.rotate(
                angle: rotation,
                child: Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    child!,
                    if (keepAlpha > 0.04)
                      Positioned(
                        top: 22,
                        left: 20,
                        child: RepaintBoundary(
                          child: FadeTransition(
                            opacity: AlwaysStoppedAnimation<double>(keepAlpha),
                            child: _buildStampBadge(
                              label: '保留',
                              icon: Icons.check_rounded,
                              color: theme.accent,
                              theme: theme,
                            ),
                          ),
                        ),
                      ),
                    if (deleteAlpha > 0.04)
                      Positioned(
                        top: 22,
                        right: 20,
                        child: RepaintBoundary(
                          child: FadeTransition(
                            opacity: AlwaysStoppedAnimation<double>(
                              deleteAlpha,
                            ),
                            child: _buildStampBadge(
                              label: '待删',
                              icon: Icons.delete_outline_rounded,
                              color: theme.dangerColor,
                              theme: theme,
                            ),
                          ),
                        ),
                      ),
                    if (heartAlpha > 0.04)
                      Positioned(
                        bottom: 24,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: RepaintBoundary(
                            child: FadeTransition(
                              opacity: AlwaysStoppedAnimation<double>(
                                heartAlpha,
                              ),
                              child: _buildStampBadge(
                                label: '心动',
                                icon: Icons.favorite_rounded,
                                color: theme.accent,
                                theme: theme,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildStampBadge({
    required String label,
    required IconData icon,
    required Color color,
    required AdaptivePhotoTheme theme,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: theme.pack.paperSurface.withValues(alpha: 0.92),
        border: Border.all(color: color, width: 1.8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: ThemeTypography.metaStyle(
              fontSize: 13,
              color: color,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoCardSurface({
    Key? key,
    required PhotoItem photo,
    required double cardWidth,
    required double photoHeight,
    required AdaptivePhotoTheme theme,
    required bool compact,
    required double logicalScreenWidth,
    required double devicePixelRatio,
    bool showBurstBadges = false,
  }) {
    final ImageProvider provider = PhotoImageProviders.stillForTier(
      photo.assetPath,
      tier: PhotoDecodeTier.editorialCard,
      logicalScreenWidth: logicalScreenWidth,
      devicePixelRatio: devicePixelRatio,
      isAnimated: photo.isAnimatedImage,
      sha256: photo.sha256,
    );

    return SizedBox(
      width: cardWidth,
      child: FramedPhotoShell(
        key: key,
        theme: theme,
        compact: compact,
        animateThemeTransition: false,
        framePadding: EdgeInsets.fromLTRB(
          compact ? 6 : 10,
          compact ? 6 : 10,
          compact ? 6 : 10,
          0,
        ),
        footer: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.15,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              compact ? 10 : 14,
              compact ? 6 : 8,
              compact ? 10 : 14,
              compact ? 8 : 11,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        photo.caption.trim().isNotEmpty
                            ? photo.caption.trim()
                            : '${photo.dateLabel} · ${photo.location}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          fontSize: compact ? 12.5 : 13.5,
                          color: theme.textPrimary,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${photo.dateLabel} · ${photo.location} · ${photo.displayExifTag}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: compact ? 10.5 : 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                if (photo.isMotion) ...<Widget>[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.accent.withValues(alpha: 0.14),
                    ),
                    child: Text(
                      photo.motionBadgeLabel ?? 'LIVE',
                      style: ThemeTypography.numeralStyle(
                        fontSize: 10,
                        color: theme.accent,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: 6),
                Container(
                  key: ValueKey<String>('triage_heart_count_${photo.id}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: theme.accent.withValues(alpha: 0.14),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        Icons.favorite_rounded,
                        size: 10.5,
                        color: theme.accent,
                      ),
                      const SizedBox(width: 3),
                      Text(
                        '${widget.interactionStore.heartCountFor(photo) + (_pendingHeartAdds[photo.id] ?? 0)}',
                        style: ThemeTypography.numeralStyle(
                          fontSize: 10.5,
                          color: theme.accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        child: SizedBox(
          width: double.infinity,
          height: photoHeight,
          child: () {
            final Widget imageBox = ColoredBox(
              color: theme.pack.cardSurface,
              child: Image(
                image: provider,
                fit: BoxFit.cover,
                alignment: photo.smartAlignment,
                width: double.infinity,
                height: photoHeight,
                gaplessPlayback: true,
                errorBuilder: (context, error, stackTrace) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.photo_outlined,
                          size: 32,
                          color: theme.textSecondary,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          photo.dateLabel,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
            if (!showBurstBadges || !_burstBestFrameIds.contains(photo.id)) {
              return imageBox;
            }
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                imageBox,
                _resolveBurstBestBadge(theme),
              ],
            );
          }(),
        ),
      ),
    );
  }

  Widget _buildCompareCapsule(
    AdaptivePhotoTheme theme, {
    required bool compact,
  }) {
    if (_cachedCompareCapsule != null &&
        identical(_cachedCompareTheme, theme) &&
        _cachedCompareCompact == compact) {
      return _cachedCompareCapsule!;
    }
    final widgetTree = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 14 : 20,
          2,
          compact ? 14 : 20,
          compact ? 4 : 6,
        ),
        child: Center(
          child: SpringPressable(
            key: const Key('triage_compare_capsule'),
            onTap: () => unawaited(_openCompareWithSimilar()),
            borderRadius: 999,
            rippleColor: theme.accent,
            child: _buildPureSurface(
              theme: theme,
              borderRadius: 999,
              fillColor: theme.glassFillElevated,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12 : 14,
                vertical: compact ? 6 : 7.5,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.compare_rounded,
                    size: 14,
                    color: theme.accent,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '发现相似连拍 · 双图对比',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        fontSize: compact ? 11.5 : 12.5,
                        color: theme.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 15,
                    color: theme.accent,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    _cachedCompareTheme = theme;
    _cachedCompareCompact = compact;
    _cachedCompareCapsule = widgetTree;
    return widgetTree;
  }

  Widget _buildActionDock({
    required AdaptivePhotoTheme theme,
    required bool compact,
    required bool isFinished,
  }) {
    final bool canUndo = _undoStack.isNotEmpty;
    if (_cachedActionDock != null &&
        identical(_cachedDockTheme, theme) &&
        _cachedDockCompact == compact &&
        _cachedDockFinished == isFinished &&
        _cachedDockCanUndo == canUndo) {
      return _cachedActionDock!;
    }
    final dockTree = MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.15,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          compact ? 10 : 18,
          compact ? 4 : 8,
          compact ? 10 : 18,
          compact ? 8 : 14,
        ),
        child: _buildPureSurface(
          theme: theme,
          borderRadius: 999,
          fillColor: theme.glassFillElevated,
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 8 : 12,
            vertical: compact ? 6 : 8,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: _buildDockButton(
                  key: const Key('triage_delete_btn'),
                  icon: Icons.delete_outline_rounded,
                  label: '待删',
                  color: theme.dangerColor,
                  enabled: !isFinished,
                  theme: theme,
                  compact: compact,
                  onTap: () => _triggerAction(_TriageAction.delete),
                ),
              ),
              SizedBox(width: compact ? 4 : 8),
              Expanded(
                child: _buildDockButton(
                  key: const Key('triage_undo_btn'),
                  icon: Icons.undo_rounded,
                  label: '撤回',
                  color: theme.textPrimary,
                  enabled: canUndo,
                  theme: theme,
                  compact: compact,
                  onTap: _handleUndo,
                ),
              ),
              SizedBox(width: compact ? 4 : 8),
              Expanded(
                child: _buildDockButton(
                  key: const Key('triage_heart_btn'),
                  icon: Icons.favorite_rounded,
                  label: '心动',
                  color: theme.accent,
                  enabled: !isFinished,
                  theme: theme,
                  compact: compact,
                  onTap: () => _triggerAction(_TriageAction.heart),
                ),
              ),
              SizedBox(width: compact ? 4 : 8),
              Expanded(
                child: _buildDockButton(
                  key: const Key('triage_keep_btn'),
                  icon: Icons.check_rounded,
                  label: '保留',
                  color: theme.accent,
                  enabled: !isFinished,
                  theme: theme,
                  compact: compact,
                  onTap: () => _triggerAction(_TriageAction.keep),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    _cachedDockTheme = theme;
    _cachedDockCompact = compact;
    _cachedDockFinished = isFinished;
    _cachedDockCanUndo = canUndo;
    _cachedActionDock = dockTree;
    return dockTree;
  }

  Widget _buildDockButton({
    required Key key,
    required IconData icon,
    required String label,
    required Color color,
    required bool enabled,
    required AdaptivePhotoTheme theme,
    required bool compact,
    required VoidCallback onTap,
  }) {
    final Color effectiveColor = enabled
        ? color
        : theme.textSecondary.withValues(alpha: 0.42);
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: SpringPressable(
        key: key,
        onTap: enabled ? onTap : null,
        borderRadius: 999,
        rippleColor: color,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Container(
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(
              horizontal: compact ? 4 : 8,
              vertical: compact ? 6 : 8,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: enabled
                  ? color.withValues(alpha: 0.12)
                  : Colors.transparent,
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(icon, size: compact ? 15 : 17, color: effectiveColor),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    maxLines: 1,
                    style: ThemeTypography.metaStyle(
                      fontSize: compact ? 11.5 : 12.5,
                      color: effectiveColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(AdaptivePhotoTheme theme, {required bool compact}) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(compact ? 16 : 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: _buildPureSurface(
            theme: theme,
            borderRadius: 24,
            fillColor: theme.paperFrameBg,
            padding: EdgeInsets.all(compact ? 18 : 24),
            useOpticalCard: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: theme.accent.withValues(alpha: 0.14),
                  ),
                  child: Icon(
                    Icons.photo_library_outlined,
                    size: 26,
                    color: theme.accent,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  '这本相册还没有可筛选的照片',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: compact ? 15 : 16,
                  ),
                ),
                const SizedBox(height: 16),
                SpringPressable(
                  onTap: _exitSilently,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.pack.controlActiveBg,
                    ),
                    child: Text(
                      '返回相册',
                      style: ThemeTypography.metaStyle(
                        fontSize: 13,
                        color: theme.pack.controlActiveFg,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildFinishedState(
    AdaptivePhotoTheme theme, {
    required bool compact,
  }) {
    final int pendingCount = _pendingDeleteIds.length;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: _buildPureSurface(
          theme: theme,
          borderRadius: 24,
          fillColor: theme.paperFrameBg,
          padding: EdgeInsets.all(compact ? 18 : 24),
          useOpticalCard: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: theme.accent.withValues(alpha: 0.14),
                ),
                child: Icon(
                  Icons.auto_awesome_rounded,
                  size: 26,
                  color: theme.accent,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                '这一册已经全部过完啦',
                textAlign: TextAlign.center,
                style: ThemeTypography.sectionHeadingStyle(
                  color: theme.textPrimary,
                  fontSize: compact ? 16 : 18,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '保留 $_keptCount 张 · 心动 $_heartedCount 张 · 待删 $pendingCount 张',
                textAlign: TextAlign.center,
                style: ThemeTypography.metaStyle(
                  color: theme.textSecondary,
                  fontSize: compact ? 12 : 13,
                ),
              ),
              const SizedBox(height: 18),
              SpringPressable(
                key: const Key('triage_finish_primary_btn'),
                onTap: () => unawaited(_handleAttemptExit()),
                borderRadius: 999,
                rippleColor: pendingCount > 0 ? theme.dangerColor : theme.accent,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: pendingCount > 0
                        ? theme.dangerColor
                        : theme.pack.controlActiveBg,
                  ),
                  child: Text(
                    pendingCount > 0
                        ? '移入 30 天回收站（$pendingCount 张）'
                        : '完成并返回相册',
                    style: ThemeTypography.metaStyle(
                      fontSize: 13,
                      color: pendingCount > 0
                          ? theme.onDanger
                          : theme.pack.controlActiveFg,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPureSurface({
    Key? key,
    required AdaptivePhotoTheme theme,
    required Widget child,
    double borderRadius = 22.0,
    Color? fillColor,
    Color? borderColor,
    EdgeInsetsGeometry? padding,
    bool useOpticalCard = false,
  }) {
    if (useOpticalCard) {
      return OpticalSurfaceCard(
        key: key,
        theme: theme,
        color: fillColor ?? theme.cardSurfaceBg,
        borderRadius: borderRadius,
        borderColor: borderColor ?? theme.cardBorderColor,
        padding: padding,
        compact: true,
        child: Material(type: MaterialType.transparency, child: child),
      );
    }
    return Container(
      key: key,
      padding: padding,
      decoration: BoxDecoration(
        color: fillColor ?? theme.cardSurfaceBg,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(
          color: borderColor ?? theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}
