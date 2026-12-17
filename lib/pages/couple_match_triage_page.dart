import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/physics.dart' show SpringDescription, SpringSimulation;
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/sync/couple_sync_merge_engine.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/surface_texture_layer.dart';
import '../widgets/triage_deck_controls.dart';

/// 默契挑图一键新建精选相册的结构化写盘结果契约。
@immutable
class MatchTriageAlbumCreateResult {
  const MatchTriageAlbumCreateResult({
    required this.savedCount,
    this.albumTitle,
    this.errorMessage,
    this.retryable = true,
  });

  final int savedCount;
  final String? albumTitle;
  final String? errorMessage;
  final bool retryable;

  bool get isSuccess => savedCount > 0 && errorMessage == null;
}

/// V11.0 双人背靠背默契挑图（Couple Match）：
/// - 支持发起挑图目标张数；
/// - 背靠背手势划卡（右滑留 / 左滑弃 / 上滑超爱，带 `HapticsService` 轻触感）；
/// - 顶部显示对端进度绝不剧透单张选择；
/// - 双方完成后呈现仪式感揭晓报告（💯 默契一致 / 🤔 分歧待商量 / 🗑️ 双方淘汰一键入回收站）；
/// - 平板横屏采用左 `62%` 划卡舞台 + 右 `340dp` 实时进度与队列。
class CoupleMatchTriagePage extends StatefulWidget {
  const CoupleMatchTriagePage({
    super.key,
    required this.store,
    required this.theme,
    this.albumId = 'album_default',
    this.albumTitle = '双人默契挑图',
    this.initialSessionId,
    this.candidatePhotoIds,
    this.photoPreviewBuilder,
    this.embedded = false,
    this.bridge,
    this.onTrashEliminatedPhotos,
    this.onCreateMatchedAlbum,
    this.onStarMatchedPhotos,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String albumId;
  final String albumTitle;
  final String? initialSessionId;
  final List<String>? candidatePhotoIds;
  final Widget Function(BuildContext context, String photoId)? photoPreviewBuilder;
  final bool embedded;
  final CoupleLibraryBridge? bridge;
  final Future<int> Function(String albumId, List<String> photoIds)?
  onTrashEliminatedPhotos;
  final Future<Object?> Function(List<String> photoIds)? onCreateMatchedAlbum;
  final Future<Object?> Function(List<String> photoIds)? onStarMatchedPhotos;

  @override
  State<CoupleMatchTriagePage> createState() => _CoupleMatchTriagePageState();
}

class _CoupleMatchTriagePageState extends State<CoupleMatchTriagePage>
    with TickerProviderStateMixin {
  static const SpringDescription _cardSpring =
      TriageSwipePhysics.cardReturnSpring;

  String? _activeSessionId;
  int _selectedTargetCount = 10;
  final ValueNotifier<Offset> _dragOffsetNotifier = ValueNotifier<Offset>(
    Offset.zero,
  );
  Offset _springStartOffset = Offset.zero;
  bool _startingSession = false;
  bool _closingSession = false;
  bool _submittingVote = false;
  bool _trashingEliminated = false;
  bool _creatingMatchedAlbum = false;
  bool _starringMatched = false;
  final Set<String> _hidingConflictPhotoIds = <String>{};
  final Set<String> _createdAlbumSessionIds = <String>{};
  final List<({String sessionId, String photoId})> _voteUndoStack =
      <({String sessionId, String photoId})>[];
  final List<String> _revisitPhotoIds = <String>[];

  late final AnimationController _springBackCtrl;
  late final AnimationController _flyOutCtrl;

  ({
    String photoId,
    int orderIndex,
    int totalCount,
    Offset startOffset,
    Offset targetOffset,
    CoTriageVote vote,
  })?
  _exitingCard;

  bool get _hasInFlightMutation =>
      _startingSession ||
      _closingSession ||
      _submittingVote ||
      _trashingEliminated ||
      _creatingMatchedAlbum ||
      _starringMatched ||
      _hidingConflictPhotoIds.isNotEmpty;

  late Listenable _mergedListenable;
  String? _userExplicitlyClosedSessionId;

  void _rebuildMergedListenable() {
    final lib = widget.bridge?.libraryStore;
    _mergedListenable = lib == null
        ? widget.store
        : Listenable.merge(<Listenable>[widget.store, lib]);
  }

  @override
  void initState() {
    super.initState();
    _springBackCtrl = AnimationController.unbounded(vsync: this)
      ..addListener(_onSpringBackTick);
    _flyOutCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 180),
    )..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        setState(() => _exitingCard = null);
      }
    });

    _rebuildMergedListenable();
    widget.store.addListener(_onStoreOrLibraryChanged);
    widget.bridge?.libraryStore.addListener(_onStoreOrLibraryChanged);
    _syncSessionAndTargetCount(resetExplicitSession: true);
  }

  void _onStoreOrLibraryChanged() {
    if (!mounted) return;
    final sessions = widget.store.mergeEngine.coTriageSessions;
    final current = _activeSessionId == null ? null : sessions[_activeSessionId];
    var changed = false;

    // P1-4 & R2-P2-APP-03: 监听 store 变化自动切入伴侣新发起的挑图会话；
    // 改为按已关闭 sessionId 过滤，确保用户主动结轮后仍可自动切入伴侣新发起的下一轮！
    if (current == null || current.isClosed) {
      final activeOpen = sessions.values.where((s) => !s.isClosed).toList()
        ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
      CoTriageSession? picked;
      for (final s in activeOpen) {
        if (s.sessionId == _userExplicitlyClosedSessionId) continue;
        if (s.albumId == widget.albumId) {
          picked = s;
          break;
        }
      }
      if (picked == null) {
        for (final s in activeOpen) {
          if (s.sessionId != _userExplicitlyClosedSessionId) {
            picked = s;
            break;
          }
        }
      }
      if (picked != null &&
          (current == null || picked.createdAtMs > current.createdAtMs) &&
          picked.sessionId != _activeSessionId) {
        _activeSessionId = picked.sessionId;
        changed = true;
      }
    }

    final candidates = _resolveCandidatePhotoIds();
    if (candidates.isNotEmpty) {
      final nextTarget = _selectedTargetCount.clamp(1, candidates.length);
      if (nextTarget != _selectedTargetCount) {
        _selectedTargetCount = nextTarget;
        changed = true;
      }
    }
    if (changed) {
      setState(() {});
    }
  }

  void _syncSessionAndTargetCount({required bool resetExplicitSession}) {
    if (resetExplicitSession) {
      _userExplicitlyClosedSessionId = null;
      _activeSessionId = widget.initialSessionId;
      if (_activeSessionId == null &&
          widget.store.mergeEngine.coTriageSessions.isNotEmpty) {
        final matching = widget.store.mergeEngine.coTriageSessions.values
            .where((s) => s.albumId == widget.albumId)
            .toList()
          ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
        if (matching.isNotEmpty) {
          _activeSessionId = matching.first.sessionId;
        } else {
          final openAny = widget.store.mergeEngine.coTriageSessions.values
              .where((s) => !s.isClosed)
              .toList()
            ..sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
          if (openAny.isNotEmpty) {
            _activeSessionId = openAny.first.sessionId;
          }
        }
      }
    }
    final candidates = _resolveCandidatePhotoIds();
    if (candidates.isNotEmpty) {
      _selectedTargetCount = _selectedTargetCount.clamp(1, candidates.length);
      if (resetExplicitSession) {
        _selectedTargetCount = math.min(10, candidates.length);
      }
    }
  }

  @override
  void didUpdateWidget(covariant CoupleMatchTriagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final bool storeChanged = !identical(oldWidget.store, widget.store);
    final bool bridgeChanged = !identical(oldWidget.bridge, widget.bridge);
    final bool albumChanged = oldWidget.albumId != widget.albumId;
    final bool initialSessionChanged =
        oldWidget.initialSessionId != widget.initialSessionId;
    final bool candidatesChanged =
        oldWidget.candidatePhotoIds != widget.candidatePhotoIds;

    if (storeChanged) {
      oldWidget.store.removeListener(_onStoreOrLibraryChanged);
      widget.store.addListener(_onStoreOrLibraryChanged);
    }
    if (bridgeChanged) {
      oldWidget.bridge?.libraryStore.removeListener(_onStoreOrLibraryChanged);
      widget.bridge?.libraryStore.addListener(_onStoreOrLibraryChanged);
    }
    if (storeChanged || bridgeChanged) {
      _rebuildMergedListenable();
    }

    if (storeChanged || albumChanged || initialSessionChanged) {
      _springBackCtrl.stop();
      _dragOffsetNotifier.value = Offset.zero;
      _exitingCard = null;
      _hidingConflictPhotoIds.clear();
      if (storeChanged) {
        _createdAlbumSessionIds.clear();
      }
      _syncSessionAndTargetCount(resetExplicitSession: true);
    } else if (candidatesChanged || bridgeChanged) {
      _syncSessionAndTargetCount(resetExplicitSession: false);
    }
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreOrLibraryChanged);
    widget.bridge?.libraryStore.removeListener(_onStoreOrLibraryChanged);
    _springBackCtrl
      ..removeListener(_onSpringBackTick)
      ..dispose();
    _flyOutCtrl.dispose();
    _dragOffsetNotifier.dispose();
    super.dispose();
  }

  void _onSpringBackTick() {
    if (!mounted) return;
    _dragOffsetNotifier.value = Offset.lerp(
      _springStartOffset,
      Offset.zero,
      _springBackCtrl.value,
    )!;
  }

  bool _isPhotoTrashed(String photoId) {
    final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(photoId);
    final photo = widget.store.mergeEngine.photos[canonical];
    if (photo != null && photo.isTrashed) return true;
    final trash = widget.store.mergeEngine.trashBin[canonical];
    if (trash != null && !trash.isRestored) return true;
    return false;
  }

  List<String> _resolveCandidatePhotoIds() {
    final List<String> raw;
    if (widget.candidatePhotoIds != null &&
        widget.candidatePhotoIds!.isNotEmpty) {
      raw = widget.candidatePhotoIds!;
    } else if (widget.bridge != null) {
      // P1-4: 动态从 libraryStore + sync mergeEngine 实时汇总候选照片，本地增删或远端同步立即生效。
      final bridge = widget.bridge!;
      final dynamicIds = <String>[];
      final targetAlbum = widget.albumId.trim().isNotEmpty
          ? bridge.libraryStore.albumById(widget.albumId.trim())
          : null;
      if (targetAlbum != null &&
          bridge.layerForAlbum(targetAlbum.albumId) !=
              SpaceIsolationLayer.personal) {
        for (final p in bridge.visibleAlbumPhotos(targetAlbum.albumId)) {
          dynamicIds.add(p.id);
        }
      }
      if (dynamicIds.isEmpty) {
        for (final album in bridge.libraryStore.albums) {
          if (bridge.layerForAlbum(album.albumId) ==
              SpaceIsolationLayer.personal) {
            continue;
          }
          for (final p in bridge.visibleAlbumPhotos(album.albumId)) {
            dynamicIds.add(p.id);
          }
        }
      }
      final syncedAlbumPhotos = widget.store.visiblePhotosInAlbum(
        widget.albumId,
      );
      for (final p in syncedAlbumPhotos) {
        dynamicIds.add(p.photoId);
      }
      if (dynamicIds.isEmpty) {
        for (final p in widget.store.mergeEngine.photos.values) {
          if (p.isVisibleTo(widget.store.myMemberId)) {
            dynamicIds.add(p.photoId);
          }
        }
      }
      raw = dynamicIds;
    } else {
      final albumPhotos = widget.store.visiblePhotosInAlbum(widget.albumId);
      if (albumPhotos.isNotEmpty) {
        raw = albumPhotos.map((p) => p.photoId).toList(growable: false);
      } else {
        raw = widget.store.mergeEngine.photos.values
            .where((p) => p.isVisibleTo(widget.store.myMemberId))
            .map((p) => p.photoId)
            .toList(growable: false);
      }
    }
    final seen = <String>{};
    final filtered = <String>[];
    for (final pid in raw) {
      final clean = pid.trim();
      if (clean.isEmpty || !seen.add(clean)) continue;
      if (_isPhotoTrashed(clean)) continue;
      filtered.add(clean);
    }
    return filtered;
  }

  /// P1-4: 跨相册加星前精准解析照片真实归属相册 ID，严禁统一硬塞进 `widget.albumId`。
  String _resolveAlbumIdForPhoto(String photoId) {
    final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(photoId);
    final bridge = widget.bridge;
    if (bridge != null) {
      for (final album in bridge.libraryStore.albums) {
        if (album.photos.any((p) => p.id == photoId || p.id == canonical)) {
          return album.albumId;
        }
      }
    }
    final syncedAlbumId =
        widget.store.mergeEngine.photos[canonical]?.albumId.trim() ?? '';
    if (syncedAlbumId.isNotEmpty) {
      return syncedAlbumId;
    }
    return widget.albumId;
  }

  CoTriageSession? get _activeSession {
    final id = _activeSessionId;
    if (id == null) return null;
    return widget.store.mergeEngine.coTriageSessions[id];
  }

  String get _myMemberId => widget.store.myMemberId;
  String? get _partnerMemberId => widget.store.space.partner?.memberId;
  bool get _isSoloOfflineMode => !widget.store.isPaired;

  List<String> _computeMemberPair(CoTriageSession? session) {
    final partner = _partnerMemberId;
    if (partner != null && partner.isNotEmpty) {
      return <String>[_myMemberId, partner];
    }
    // 兼容单机演练时伴侣投票来自外部模拟成员 ID 的情况
    if (session != null) {
      for (final map in session.votes.values) {
        for (final mid in map.keys) {
          if (mid != _myMemberId) {
            return <String>[_myMemberId, mid];
          }
        }
      }
    }
    return <String>[_myMemberId];
  }

  int _votedCountFor(CoTriageSession session, String memberId) {
    var count = 0;
    for (final pid in session.photoIds) {
      if (session.votes[pid]?.containsKey(memberId) == true) {
        count += 1;
      }
    }
    return count;
  }

  String? _nextUnvotedPhotoId(CoTriageSession session) {
    while (_revisitPhotoIds.isNotEmpty) {
      final candidate = _revisitPhotoIds.first;
      if (session.photoIds.contains(candidate) && !_isPhotoTrashed(candidate)) {
        return candidate;
      }
      _revisitPhotoIds.removeAt(0);
    }
    for (final pid in session.photoIds) {
      if (session.votes[pid]?.containsKey(_myMemberId) != true) {
        return pid;
      }
    }
    return null;
  }

  String? _secondUnvotedPhotoId(
    CoTriageSession session,
    String currentPhotoId,
  ) {
    var passedCurrent = false;
    for (final pid in session.photoIds) {
      if (pid == currentPhotoId) {
        passedCurrent = true;
        continue;
      }
      if (passedCurrent &&
          (session.votes[pid]?.containsKey(_myMemberId) != true ||
              _revisitPhotoIds.contains(pid))) {
        return pid;
      }
    }
    return null;
  }

  bool _isSessionReadyForReveal(CoTriageSession session, List<String> pair) {
    if (_revisitPhotoIds.isNotEmpty) return false;
    if (session.isClosed) return true;
    if (pair.length < 2) {
      return _votedCountFor(session, _myMemberId) >= session.photoIds.length;
    }
    return _votedCountFor(session, pair[0]) >= session.photoIds.length &&
        _votedCountFor(session, pair[1]) >= session.photoIds.length;
  }

  Future<void> _startNewSession() async {
    if (_startingSession || _submittingVote) return;
    final candidates = _resolveCandidatePhotoIds();
    if (candidates.isEmpty) {
      GlassToast.show(
        context,
        '当前相册暂无可挑选的照片',
        theme: widget.theme,
        icon: Icons.photo_library_outlined,
      );
      return;
    }
    setState(() => _startingSession = true);
    try {
      final count = _selectedTargetCount.clamp(1, candidates.length);
      final chosen = candidates.take(count).toList(growable: false);
      final sessionId =
          'triage_${DateTime.now().millisecondsSinceEpoch}_${chosen.length}';
      unawaited(HapticsService.instance.trigger(HapticCue.polaroidDrop));
      await widget.store.createCoTriageSession(
        sessionId: sessionId,
        albumId: widget.albumId,
        photoIds: chosen,
        revealOnlyWhenBothVoted: true,
      );
      if (!mounted) return;
      _springBackCtrl.stop();
      _dragOffsetNotifier.value = Offset.zero;
      _voteUndoStack.clear();
      _revisitPhotoIds.clear();
      setState(() {
        _activeSessionId = sessionId;
        _exitingCard = null;
      });
      GlassToast.show(
        context,
        _isSoloOfflineMode
            ? '已开始 ${chosen.length} 张单人快速挑图'
            : '已发起 ${chosen.length} 张背靠背默契挑图，各自划卡互不剧透',
        theme: widget.theme,
        icon: Icons.style_outlined,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '挑图会话参数安全校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '发起挑图会话失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _startingSession = false);
    }
  }

  Future<void> _castVote(CoTriageVote vote) async {
    final session = _activeSession;
    if (session == null || _submittingVote || _closingSession) return;
    final currentPhotoId = _nextUnvotedPhotoId(session);
    if (currentPhotoId == null) return;

    final reduceMotion = AppMotion.reduceMotionOf(context);
    final idx = session.photoIds.indexOf(currentPhotoId);
    final startOffset = _dragOffsetNotifier.value;
    final targetOffset = switch (vote) {
      CoTriageVote.keep => const Offset(420, 32),
      CoTriageVote.discard => const Offset(-420, 32),
      CoTriageVote.superLike => const Offset(0, -440),
    };

    _springBackCtrl.stop();
    _dragOffsetNotifier.value = Offset.zero;
    setState(() {
      _submittingVote = true;
      if (!reduceMotion) {
        _exitingCard = (
          photoId: currentPhotoId,
          orderIndex: idx,
          totalCount: session.photoIds.length,
          startOffset: startOffset,
          targetOffset: targetOffset,
          vote: vote,
        );
      } else {
        _exitingCard = null;
      }
    });
    if (!reduceMotion) {
      unawaited(_flyOutCtrl.forward(from: 0.0));
    }

    try {
      final cue = switch (vote) {
        CoTriageVote.keep => HapticCue.polaroidDrop,
        CoTriageVote.discard => HapticCue.paperFlip,
        CoTriageVote.superLike => HapticCue.sparkleCharge,
      };
      unawaited(HapticsService.instance.trigger(cue));
      await widget.store.castCoTriageVote(
        sessionId: session.sessionId,
        photoId: currentPhotoId,
        vote: vote,
        albumId: session.albumId,
      );
      _revisitPhotoIds.remove(currentPhotoId);
      if (_voteUndoStack.length >= 24) {
        _voteUndoStack.removeAt(0);
      }
      _voteUndoStack.add((sessionId: session.sessionId, photoId: currentPhotoId));
    } on SyncSecurityViolationException {
      if (mounted) {
        GlassToast.show(
          context,
          '投票校验未通过，请重试当前照片',
          theme: widget.theme,
          icon: Icons.shield_outlined,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '提交划卡选择失败，请重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _springBackCtrl.stop();
      _dragOffsetNotifier.value = Offset.zero;
      if (mounted) {
        setState(() => _submittingVote = false);
      }
    }
  }

  void _onCardPanStart(DragStartDetails details) {
    if (_submittingVote || _closingSession) return;
    if (_springBackCtrl.isAnimating) {
      _springBackCtrl.stop();
    }
  }

  void _onCardPanUpdate(DragUpdateDetails details) {
    if (_submittingVote || _closingSession) return;
    _dragOffsetNotifier.value = _dragOffsetNotifier.value + details.delta;
  }

  void _springBackToCenter({Offset velocity = Offset.zero}) {
    final current = _dragOffsetNotifier.value;
    if (AppMotion.reduceMotionOf(context) || current.distance < 1.0) {
      _springBackCtrl.stop();
      _dragOffsetNotifier.value = Offset.zero;
      return;
    }
    _springStartOffset = current;
    final dist = math.max(1.0, _springStartOffset.distance);
    final projectedVel =
        -(velocity.dx * _springStartOffset.dx +
            velocity.dy * _springStartOffset.dy) /
        (dist * dist);
    final sim = SpringSimulation(
      _cardSpring,
      0.0,
      1.0,
      projectedVel.clamp(-6.0, 6.0),
    );
    _springBackCtrl.animateWith(sim);
  }

  void _onCardPanCancel() {
    if (_submittingVote) {
      _springBackCtrl.stop();
      _dragOffsetNotifier.value = Offset.zero;
      return;
    }
    _springBackToCenter();
  }

  Future<void> _undoLastVote(CoTriageSession session) async {
    if (_submittingVote || _closingSession) return;
    final int idx = _voteUndoStack.lastIndexWhere(
      (item) => item.sessionId == session.sessionId,
    );
    if (idx < 0) return;
    final item = _voteUndoStack.removeAt(idx);
    if (!session.photoIds.contains(item.photoId) ||
        _isPhotoTrashed(item.photoId)) {
      return;
    }
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    _springBackCtrl.stop();
    _dragOffsetNotifier.value = Offset.zero;
    setState(() {
      _submittingVote = true;
    });
    try {
      await widget.store.retractCoTriageVote(
        sessionId: session.sessionId,
        photoId: item.photoId,
        albumId: session.albumId,
      );
      if (!mounted) return;
      setState(() {
        _revisitPhotoIds.remove(item.photoId);
        _revisitPhotoIds.insert(0, item.photoId);
        _exitingCard = null;
      });
    } catch (_) {
      if (_voteUndoStack.length >= 24) {
        _voteUndoStack.removeAt(0);
      }
      _voteUndoStack.add(item);
      if (mounted) {
        GlassToast.show(
          context,
          '撤回上一张失败，请重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _submittingVote = false);
      }
    }
  }

  void _onCardPanEnd(DragEndDetails details) {
    if (_submittingVote || _closingSession) {
      _dragOffsetNotifier.value = Offset.zero;
      return;
    }
    final TriageSwipeIntent? intent = TriageSwipePhysics.evaluateSwipeIntent(
      offset: _dragOffsetNotifier.value,
      velocity: details.velocity.pixelsPerSecond,
    );
    switch (intent) {
      case TriageSwipeIntent.superLike:
        unawaited(_castVote(CoTriageVote.superLike));
      case TriageSwipeIntent.keep:
        unawaited(_castVote(CoTriageVote.keep));
      case TriageSwipeIntent.discard:
        unawaited(_castVote(CoTriageVote.discard));
      case null:
        _springBackToCenter(velocity: details.velocity.pixelsPerSecond);
    }
  }

  Future<void> _trashAllEliminated(
    CoTriageSession session,
    List<String> eliminatedIds,
  ) async {
    final List<String> pendingIds = eliminatedIds
        .where((pid) => !_isPhotoTrashed(pid))
        .toList(growable: false);
    if (pendingIds.isEmpty || _trashingEliminated) {
      if (pendingIds.isEmpty && mounted) {
        GlassToast.show(
          context,
          '淘汰照片已全部在 30 天回收站中',
          theme: widget.theme,
          icon: Icons.check_circle_outline_rounded,
        );
      }
      return;
    }
    setState(() => _trashingEliminated = true);
    int moved = 0;
    int blockedCount = 0;
    int failedCount = 0;
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
      if (widget.onTrashEliminatedPhotos != null) {
        moved = await widget.onTrashEliminatedPhotos!(
          session.albumId,
          pendingIds,
        );
        blockedCount = math.max(0, pendingIds.length - moved);
      } else if (widget.bridge != null) {
        moved = await widget.bridge!.trashTriageEliminatedPhotos(
          albumId: session.albumId,
          photoIds: pendingIds,
        );
        blockedCount = math.max(0, pendingIds.length - moved);
      } else {
        for (final pid in pendingIds) {
          try {
            final res = await widget.store.requestTrashPhoto(
              photoId: pid,
              confirmedByBoth: true,
              reason: '双人默契挑图一致淘汰',
            );
            if (res.didMutateState) {
              moved += 1;
            } else if (res.outcome == MergeApplyOutcome.blockedByCuratorGuard ||
                res.outcome == MergeApplyOutcome.blockedByFavoriteProtectionLock ||
                res.outcome == MergeApplyOutcome.blockedBySecurityGuard) {
              blockedCount += 1;
            } else {
              failedCount += 1;
            }
          } catch (_) {
            failedCount += 1;
          }
        }
      }
      if (!mounted) return;
      final String msg;
      if (moved > 0 && blockedCount == 0 && failedCount == 0) {
        msg = '已将 $moved 张淘汰照片移入 30 天共同回收站';
      } else if (moved > 0 && blockedCount > 0) {
        msg = '已移入 $moved 张，另有 $blockedCount 张受策展人或双人挚爱保护锁守护未删';
      } else if (moved > 0 && failedCount > 0) {
        msg = '已移入 $moved 张，另有 $failedCount 张未能处理';
      } else if (blockedCount > 0) {
        msg = '全部 $blockedCount 张受策展人或双人挚爱保护锁守护，未移入回收站';
      } else {
        msg = '未能移入回收站，请稍后重试';
      }
      GlassToast.show(
        context,
        msg,
        theme: widget.theme,
        icon: moved > 0
            ? Icons.delete_sweep_outlined
            : Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '移入回收站时发生异常，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _trashingEliminated = false);
    }
  }

  Future<void> _handleCreateMatchedAlbum(
    CoTriageSession session,
    List<String> matchedIds,
  ) async {
    if (matchedIds.isEmpty ||
        _creatingMatchedAlbum ||
        _createdAlbumSessionIds.contains(session.sessionId)) {
      return;
    }
    setState(() => _creatingMatchedAlbum = true);
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.polaroidDrop));
      final MatchTriageAlbumCreateResult result;
      if (widget.onCreateMatchedAlbum != null) {
        final Object? raw = await widget.onCreateMatchedAlbum!(matchedIds);
        if (raw is MatchTriageAlbumCreateResult) {
          result = raw;
        } else if (raw is int) {
          result = raw > 0
              ? MatchTriageAlbumCreateResult(savedCount: raw)
              : const MatchTriageAlbumCreateResult(
                  savedCount: 0,
                  errorMessage: '未找到可保存的本地照片，请稍后重试',
                );
        } else if (raw is bool) {
          result = raw
              ? MatchTriageAlbumCreateResult(savedCount: matchedIds.length)
              : const MatchTriageAlbumCreateResult(
                  savedCount: 0,
                  errorMessage: '新建精选相册失败，请稍后重试',
                );
        } else {
          // 兼容历史 Future<void> 回调（含箭头赋值表达式返回非结果对象）
          result = MatchTriageAlbumCreateResult(savedCount: matchedIds.length);
        }
      } else if (widget.bridge != null) {
        final lib = widget.bridge!.libraryStore;
        final mergeEngine = widget.store.mergeEngine;
        final byId = <String, PhotoItem>{};
        final byCanonical = <String, PhotoItem>{};
        for (final entry in lib.allPhotoEntries()) {
          byId.putIfAbsent(entry.photo.id, () => entry.photo);
          final canonical = mergeEngine.resolveCanonicalPhotoId(entry.photo.id);
          byCanonical.putIfAbsent(canonical, () => entry.photo);
        }
        final orderedPhotos = <PhotoItem>[];
        final seenIds = <String>{};
        for (final rawId in matchedIds) {
          final cleanId = rawId.trim();
          if (cleanId.isEmpty) continue;
          final canonical = mergeEngine.resolveCanonicalPhotoId(cleanId);
          final matched = byId[cleanId] ?? byCanonical[canonical];
          if (matched != null && seenIds.add(matched.id)) {
            orderedPhotos.add(matched);
          }
        }
        if (orderedPhotos.isEmpty) {
          result = const MatchTriageAlbumCreateResult(
            savedCount: 0,
            errorMessage: '未在本地相册中找到匹配的原图，暂无法创建空相册',
          );
        } else {
          final created = await lib.createAlbumAndFlush(
            title: '${widget.albumTitle} · 默契精选',
            subtitle: '挑图精选 ${orderedPhotos.length} 张珍藏瞬间',
            category: '纪念日',
            initialPhotos: orderedPhotos,
          );
          result = MatchTriageAlbumCreateResult(
            savedCount: created.photos.length,
            albumTitle: created.title,
          );
        }
      } else {
        result = const MatchTriageAlbumCreateResult(
          savedCount: 0,
          errorMessage: '请在完整相册视图执行一键新建精选相册',
          retryable: false,
        );
      }

      if (!mounted) return;
      if (!result.isSuccess) {
        final String failMsg =
            (result.errorMessage != null &&
                result.errorMessage!.trim().isNotEmpty)
            ? result.errorMessage!.trim()
            : '新建精选相册失败，请稍后重试';
        GlassToast.show(
          context,
          failMsg,
          theme: widget.theme,
          icon: result.retryable
              ? Icons.error_outline_rounded
              : Icons.info_outline_rounded,
        );
        return;
      }

      setState(() => _createdAlbumSessionIds.add(session.sessionId));
      final String? cleanTitle = result.albumTitle?.trim();
      final String successMsg = (cleanTitle != null && cleanTitle.isNotEmpty)
          ? '已新建精选相册《$cleanTitle》（${result.savedCount} 张）'
          : '已一键新建精选相册（${result.savedCount} 张）';
      GlassToast.show(
        context,
        successMsg,
        theme: widget.theme,
        icon: Icons.photo_album_outlined,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '相册名称安全校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '精选相册保存失败，请检查存储空间后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _creatingMatchedAlbum = false);
    }
  }

  Future<void> _handleStarMatchedPhotos(List<String> matchedIds) async {
    if (matchedIds.isEmpty || _starringMatched) return;
    setState(() => _starringMatched = true);
    try {
      unawaited(HapticsService.instance.trigger(HapticCue.sparkleCharge));
      final int starredCount;
      if (widget.onStarMatchedPhotos != null) {
        final Object? raw = await widget.onStarMatchedPhotos!(matchedIds);
        if (raw is int) {
          if (raw < 0) {
            if (!mounted) return;
            GlassToast.show(
              context,
              '正在处理上一项操作，请稍候重试',
              theme: widget.theme,
              icon: Icons.info_outline_rounded,
            );
            return;
          }
          starredCount = raw;
        } else if (raw is bool) {
          starredCount = raw ? matchedIds.length : 0;
        } else {
          // 兼容历史 Future<void> 回调
          starredCount = matchedIds.length;
        }
      } else if (widget.bridge != null) {
        var count = 0;
        for (final pid in matchedIds) {
          final realAlbumId = _resolveAlbumIdForPhoto(pid);
          await widget.bridge!.toggleFavoriteHeart(
            albumId: realAlbumId,
            photoId: pid,
            liked: true,
          );
          count += 1;
        }
        starredCount = count;
      } else {
        var count = 0;
        for (final pid in matchedIds) {
          await widget.store.toggleDualHeart(photoId: pid, liked: true);
          count += 1;
        }
        starredCount = count;
      }
      if (!mounted) return;
      if (starredCount <= 0) {
        GlassToast.show(
          context,
          '未找到可点亮的匹配照片，请稍后重试',
          theme: widget.theme,
          icon: Icons.info_outline_rounded,
        );
        return;
      }
      GlassToast.show(
        context,
        '已批量点亮 $starredCount 张照片的挚爱印记',
        theme: widget.theme,
        icon: Icons.auto_awesome_rounded,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '挚爱印记安全校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '批量点亮挚爱失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _starringMatched = false);
    }
  }

  Future<void> _handleToggleConflictHide(
    CoTriageSession session,
    String photoId, {
    required bool currentlyHidden,
  }) async {
    if (_hidingConflictPhotoIds.contains(photoId)) return;
    setState(() => _hidingConflictPhotoIds.add(photoId));
    final bool nextHidden = !currentlyHidden;
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      if (widget.bridge != null) {
        await widget.bridge!.hidePhotoForMeOnly(
          albumId: session.albumId,
          photoId: photoId,
          hidden: nextHidden,
        );
        final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(
          photoId,
        );
        final syncedHidden =
            widget.store.mergeEngine.photos[canonical]?.hiddenByMemberIds
                .contains(_myMemberId) ==
            true;
        if (syncedHidden != nextHidden) {
          await widget.store.hidePhotoForMeOnly(
            photoId: photoId,
            hidden: nextHidden,
          );
        }
      } else {
        await widget.store.hidePhotoForMeOnly(
          photoId: photoId,
          hidden: nextHidden,
        );
      }
      if (!mounted) return;
      GlassToast.show(
        context,
        nextHidden ? '已仅在我这里隐藏，伴侣端完整保留' : '已取消隐藏，照片重新回到你的相册',
        theme: widget.theme,
        icon: nextHidden
            ? Icons.visibility_off_outlined
            : Icons.visibility_outlined,
      );
    } on SyncSecurityViolationException {
      if (!mounted) return;
      GlassToast.show(
        context,
        '操作校验未通过，请稍后重试',
        theme: widget.theme,
        icon: Icons.shield_outlined,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '更新隐藏状态失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) {
        setState(() => _hidingConflictPhotoIds.remove(photoId));
      }
    }
  }

  Future<void> _closeAndRevealNow(CoTriageSession session) async {
    if (_closingSession || _submittingVote) return;
    setState(() => _closingSession = true);
    unawaited(HapticsService.instance.trigger(HapticCue.waxCrack));
    try {
      await widget.store.closeCoTriageSession(session.sessionId);
      _userExplicitlyClosedSessionId = session.sessionId;
      if (!mounted) return;
      GlassToast.show(
        context,
        '已揭晓本轮默契挑图报告',
        theme: widget.theme,
        icon: Icons.auto_awesome_rounded,
      );
    } catch (_) {
      if (!mounted) return;
      GlassToast.show(
        context,
        '揭晓报告失败，请稍后重试',
        theme: widget.theme,
        icon: Icons.error_outline_rounded,
      );
    } finally {
      if (mounted) setState(() => _closingSession = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spec = AppWindowSpec.of(context);

    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final session = _activeSession;
        final List<String> pair = _computeMemberPair(session);
        final bool isTrueSolo = _isSoloOfflineMode && pair.length < 2;

        Widget buildMainStage(bool useSplit, double availableWidth) {
          if (session == null) {
            return _buildStartSetupView(spec);
          }
          if (useSplit) {
            return _buildTabletSplitStage(
              spec,
              session,
              pair: pair,
              isTrueSolo: isTrueSolo,
              availableWidth: availableWidth,
            );
          }
          return _buildPhoneStage(
            spec,
            session,
            pair: pair,
            isTrueSolo: isTrueSolo,
          );
        }

        final Widget innerBody = LayoutBuilder(
          builder: (context, constraints) {
            final bool useSplit = widget.embedded
                ? (spec.useCompactSplit && constraints.maxWidth >= 680.0)
                : spec.useCompactSplit;
            return Column(
              children: <Widget>[
                if (!widget.embedded) _buildTopBar(context, spec, session),
                if (widget.embedded && session != null && !spec.isCompactHeight)
                  _buildEmbeddedSessionToolbar(spec),
                if (_isSoloOfflineMode && !spec.isCompactHeight)
                  _buildSoloOfflineBanner(spec),
                Expanded(
                  child: buildMainStage(useSplit, constraints.maxWidth),
                ),
              ],
            );
          },
        );

        final Widget guardedBody = PopScope(
          canPop: !_hasInFlightMutation,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _hasInFlightMutation) {
              GlassToast.show(
                context,
                '正在提交本轮挑图操作，请稍候片刻…',
                theme: widget.theme,
                icon: Icons.hourglass_top_rounded,
              );
            }
          },
          child: innerBody,
        );

        if (widget.embedded) {
          return guardedBody;
        }

        final SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: widget.theme.statusBarIconBrightness,
          statusBarBrightness: widget.theme.isLight
              ? Brightness.light
              : Brightness.dark,
        );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: overlayStyle,
          child: Scaffold(
            backgroundColor: widget.theme.canvasBase,
            body: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                SurfaceTextureLayer(theme: widget.theme),
                SafeArea(child: guardedBody),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildEmbeddedSessionToolbar(AppWindowSpec spec) {
    final bool canReset = !_hasInFlightMutation;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 0, 0, 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              _isSoloOfflineMode
                  ? '单人快速划卡挑图'
                  : '背靠背双人盲选 · 零剧透默契挑图',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            enabled: canReset,
            label: '重选挑图张数',
            child: SpringPressable(
              key: const Key('triage_new_session_btn'),
              onTap: canReset
                  ? () => setState(() => _activeSessionId = null)
                  : null,
              borderRadius: 999,
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: widget.theme.cardSurfaceBg.withValues(
                    alpha: canReset ? 1.0 : 0.55,
                  ),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: widget.theme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                child: Text(
                  '重选张数',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 11.6,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSoloOfflineBanner(AppWindowSpec spec) {
    final card = OpticalSurfaceCard(
      key: const Key('triage_solo_offline_banner'),
      theme: widget.theme,
      color: widget.theme.accentSoft.withValues(alpha: 0.55),
      borderColor: widget.theme.accent.withValues(alpha: 0.35),
      suppressShadow: true,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: <Widget>[
          Icon(
            Icons.auto_awesome_outlined,
            size: 16,
            color: widget.theme.accent,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              '当前为单人离线模式 · 完成火漆配对后可与伴侣背靠背盲选',
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textPrimary,
                fontSize: 12,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
    if (widget.embedded) {
      return Padding(padding: const EdgeInsets.fromLTRB(0, 0, 0, 6), child: card);
    }
    return AppResponsiveStage(
      spec: spec,
      topPadding: 4,
      bottomPadding: 4,
      child: card,
    );
  }

  Widget _buildCompactResetSessionButton({required bool dense}) {
    final bool canReset = !_hasInFlightMutation;
    return clampResponsiveTextScale(
      context: context,
      maxScale: 1.15,
      child: Semantics(
        button: true,
        enabled: canReset,
        label: '重选挑图张数',
        child: SpringPressable(
          key: const Key('triage_new_session_btn'),
          onTap: canReset
              ? () => setState(() => _activeSessionId = null)
              : null,
          borderRadius: 999,
          child: Container(
            constraints: BoxConstraints(
              minWidth: 44,
              minHeight: dense ? 36 : 44,
            ),
            alignment: Alignment.center,
            padding: EdgeInsets.symmetric(
              horizontal: dense ? 10 : 12,
              vertical: dense ? 6 : 9,
            ),
            decoration: BoxDecoration(
              color: widget.theme.cardSurfaceBg.withValues(
                alpha: canReset ? 1.0 : 0.55,
              ),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: widget.theme.cardBorderColor,
                width: widget.theme.cardBorderWidth,
              ),
            ),
            child: Text(
              '重选张数',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textPrimary,
                fontSize: dense ? 11.2 : 11.8,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(
    BuildContext context,
    AppWindowSpec spec,
    CoTriageSession? session,
  ) {
    return AppResponsiveStage(
      spec: spec,
      topPadding: spec.isCompactHeight ? 4 : 10,
      bottomPadding: spec.isCompactHeight ? 2 : 8,
      child: Row(
        children: <Widget>[
          if (Navigator.of(context).canPop()) ...<Widget>[
            GalleryBackButton(theme: widget.theme),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.albumTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.titleStyle(
                    color: widget.theme.textPrimary,
                    fontSize: spec.isCompactHeight ? 18.0 : 20.5,
                  ),
                ),
                if (!spec.isCompactHeight)
                  Text(
                    session == null
                        ? '背靠背双人盲选 · 零剧透默契挑图'
                        : '顶部仅显示彼此进度 · 绝不剧透单张选择',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
          if (session != null) ...<Widget>[
            const SizedBox(width: 8),
            _buildCompactResetSessionButton(dense: spec.isCompactHeight),
          ],
        ],
      ),
    );
  }

  Widget _buildStartSetupView(AppWindowSpec spec) {
    final candidates = _resolveCandidatePhotoIds();
    final maxCount = candidates.length;
    final int effectiveTarget = maxCount > 0
        ? _selectedTargetCount.clamp(1, maxCount)
        : 0;
    final presets = <int>{
      if (maxCount >= 3) 3,
      if (maxCount >= 5) 5,
      if (maxCount >= 10) 10,
      if (maxCount >= 20) 20,
      if (maxCount > 0) maxCount,
    }.toList()..sort();

    final Widget setupCard = OpticalSurfaceCard(
      key: const Key('triage_setup_card'),
      theme: widget.theme,
      padding: EdgeInsets.all(spec.isCompactHeight ? 16 : 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: widget.theme.accentSoft,
                ),
                child: Icon(
                  Icons.style_outlined,
                  size: 21,
                  color: widget.theme.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      _isSoloOfflineMode ? '发起单人快速挑图' : '发起背靠背默契挑图',
                      style: ThemeTypography.sectionHeadingStyle(
                        color: widget.theme.textPrimary,
                        fontSize: 17.5,
                      ),
                    ),
                    Text(
                      '当前相册共有 $maxCount 张候选照片',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '选择本轮目标张数',
            style: ThemeTypography.editorialCaptionStyle(
              color: widget.theme.textSecondary,
            ),
          ),
          const SizedBox(height: 10),
          if (presets.isEmpty)
            GalleryEmptyState(
              theme: widget.theme,
              title: '相册还没有候选照片',
              subtitle: '先向共管相册添加几张照片，再来一起背靠背划卡挑图吧',
              privacyBadgeLabel: _isSoloOfflineMode
                  ? '单人离线整理 · 仅存本机'
                  : '双人端到端加密 · 仅你们可见',
              padding: const EdgeInsets.symmetric(vertical: 16),
            )
          else ...<Widget>[
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: presets.map((n) {
                final selected = effectiveTarget == n;
                final label = n == maxCount ? '全部 $n 张' : '$n 张';
                return Semantics(
                  button: true,
                  selected: selected,
                  label: '选择本轮目标张数：$label',
                  child: SpringPressable(
                    key: Key('triage_target_count_$n'),
                    onTap: _startingSession
                        ? null
                        : () {
                            unawaited(
                              HapticsService.instance.trigger(
                                HapticCue.glassSwitch,
                              ),
                            );
                            setState(() => _selectedTargetCount = n);
                          },
                    borderRadius: 14,
                    child: Container(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? widget.theme.controlActiveBg
                            : widget.theme.surfaceSecondary.withValues(
                                alpha: 0.55,
                              ),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        label,
                        style: ThemeTypography.numeralStyle(
                          color: selected
                              ? widget.theme.controlActiveFg
                              : widget.theme.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(13),
              decoration: BoxDecoration(
                color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                '• 右滑留下 · 左滑舍弃 · 上滑金色超爱\n'
                '• 过程严格盲选不剧透，双方投完同步揭晓 💯 默契 / 🤔 分歧 / 🗑️ 淘汰',
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textSecondary,
                  fontSize: 12.2,
                  height: 1.55,
                ),
              ),
            ),
            const SizedBox(height: 18),
            Semantics(
              button: true,
              enabled: !_startingSession,
              label: _isSoloOfflineMode
                  ? '开始单人快速挑图，共 $effectiveTarget 张'
                  : '开始背靠背挑图，共 $effectiveTarget 张',
              child: SpringPressable(
                key: const Key('triage_start_session_btn'),
                onTap: _startingSession ? null : _startNewSession,
                borderRadius: 16,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 48),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: widget.theme.controlActiveBg.withValues(
                      alpha: _startingSession ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Text(
                    _startingSession
                        ? '正在准备本轮挑图…'
                        : (_isSoloOfflineMode
                              ? '开始单人快速挑图（$effectiveTarget 张）'
                              : '开始背靠背挑图（$effectiveTarget 张）'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: ThemeTypography.bodyStyle(
                      color: widget.theme.controlActiveFg,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    final previewIds = candidates.take(6).toList(growable: false);
    final bool showWidePreview =
        !spec.isCompactHeight && previewIds.isNotEmpty && spec.width >= 880.0;

    final Widget setupStageContent = LayoutBuilder(
      builder: (context, setupConstraints) {
        final bool twoColSetup =
            showWidePreview && setupConstraints.maxWidth >= 780.0;
        if (!twoColSetup) {
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: setupCard,
            ),
          );
        }
        final double stageW = math.min(920.0, setupConstraints.maxWidth);
        final double previewPaneInnerW = math.max(
          160.0,
          (stageW - 18.0) * (44.0 / 100.0) - 40.0,
        );
        const double previewGap = 10.0;
        final int previewCols = previewIds.length <= 2 ? 2 : 3;
        final double previewTileW = math.max(
          56.0,
          (previewPaneInnerW - previewGap * (previewCols - 1)) / previewCols,
        );
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(flex: 56, child: setupCard),
                  const SizedBox(width: 18),
                  Expanded(
                    flex: 44,
                    child: OpticalSurfaceCard(
                      theme: widget.theme,
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Text(
                            '候选照片预览',
                            style: ThemeTypography.sectionHeadingStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 15.5,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '本轮将按序抽取 $effectiveTarget 张背靠背独立划卡',
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: previewGap,
                            runSpacing: previewGap,
                            children: List<Widget>.generate(
                              previewIds.length,
                              (i) {
                                final pid = previewIds[i];
                                final photo =
                                    widget.store.mergeEngine.photos[pid];
                                return SizedBox(
                                  width: previewTileW,
                                  height: previewTileW,
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(12),
                                    child: widget.photoPreviewBuilder != null
                                        ? widget.photoPreviewBuilder!(
                                            context,
                                            pid,
                                          )
                                        : _DefaultPolaroidPreview(
                                            photoId: pid,
                                            photo: photo,
                                            theme: widget.theme,
                                            orderLabel:
                                                'NO.${(i + 1).toString().padLeft(2, '0')}',
                                          ),
                                  ),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );

    return Center(
      child: SingleChildScrollView(
        key: const PageStorageKey<String>('triage_setup_scroll'),
        padding: widget.embedded
            ? const EdgeInsets.fromLTRB(0, 0, 0, 20)
            : EdgeInsets.symmetric(vertical: spec.isCompactHeight ? 8 : 20),
        child: widget.embedded
            ? setupStageContent
            : AppResponsiveStage(spec: spec, child: setupStageContent),
      ),
    );
  }

  Widget _buildPhoneStage(
    AppWindowSpec spec,
    CoTriageSession session, {
    required List<String> pair,
    required bool isTrueSolo,
  }) {
    final readyForReveal = _isSessionReadyForReveal(session, pair);
    final nextPhoto = _nextUnvotedPhotoId(session);
    final double maxW = spec.isPhoneLandscape ? 600.0 : spec.contentMaxWidth;
    final Widget stage = Column(
      key: const Key('triage_phone_stage'),
      children: <Widget>[
        Padding(
          padding: widget.embedded
              ? const EdgeInsets.fromLTRB(0, 0, 0, 6)
              : EdgeInsets.symmetric(
                  horizontal: spec.horizontalPadding,
                  vertical: spec.isCompactHeight ? 2 : 6,
                ),
          child: _buildProgressHeader(
            session,
            spec: spec,
            pair: pair,
            isTrueSolo: isTrueSolo,
            showCompactResetAction: widget.embedded && spec.isCompactHeight,
          ),
        ),
        Expanded(
          child: readyForReveal
              ? _buildRevealReport(
                  session,
                  spec,
                  pair: pair,
                  isTrueSolo: isTrueSolo,
                )
              : (nextPhoto == null
                    ? _buildWaitingForPartnerCard(session)
                    : _buildSwipeDeckArea(
                        spec,
                        session,
                        nextPhoto,
                        isWide: spec.isTabletDevice,
                      )),
        ),
      ],
    );
    if (widget.embedded || !maxW.isFinite) return stage;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW),
        child: stage,
      ),
    );
  }

  /// 平板横屏 / 手机横屏紧凑双栏：左划卡舞台（含 `triage_photo_stage`）+ 右实时进度与懒加载队列。
  Widget _buildTabletSplitStage(
    AppWindowSpec spec,
    CoTriageSession session, {
    required List<String> pair,
    required bool isTrueSolo,
    required double availableWidth,
  }) {
    final readyForReveal = _isSessionReadyForReveal(session, pair);
    final nextPhoto = _nextUnvotedPhotoId(session);
    final double effectiveW =
        availableWidth.isFinite && availableWidth > 0
        ? (spec.contentMaxWidth.isFinite && !widget.embedded
              ? math.min(availableWidth, spec.contentMaxWidth)
              : availableWidth)
        : spec.width;
    final double rightRailWidth = widget.embedded
        ? math.min(320.0, effectiveW * 0.34).clamp(220.0, 320.0)
        : (spec.isCompactHeight
              ? math.min(272.0, effectiveW * 0.35).clamp(210.0, 272.0)
              : math.min(400.0, effectiveW * 0.34).clamp(280.0, 400.0));

    final Widget splitRow = Row(
      key: const Key('triage_tablet_split_stage'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Expanded(
          flex: 62,
          child: KeyedSubtree(
            key: widget.embedded ? null : const Key('split_left_pane_top'),
            child: Container(
              key: const Key('triage_tablet_left_stage'),
              child: readyForReveal
                  ? _buildRevealReport(
                      session,
                      spec,
                      pair: pair,
                      isTrueSolo: isTrueSolo,
                    )
                  : (nextPhoto == null
                        ? _buildWaitingForPartnerCard(session)
                        : _buildSwipeDeckArea(
                            spec,
                            session,
                            nextPhoto,
                            isWide: true,
                          )),
            ),
          ),
        ),
        SizedBox(width: spec.isCompactHeight ? 10 : 16),
        SizedBox(
          key: const Key('triage_tablet_right_rail'),
          width: rightRailWidth,
          child: KeyedSubtree(
            key: widget.embedded ? null : const Key('split_right_pane_top'),
            child: _buildLazyRightRail(
              session,
              spec: spec,
              pair: pair,
              isTrueSolo: isTrueSolo,
              revealed: readyForReveal,
            ),
          ),
        ),
      ],
    );

    if (widget.embedded) {
      return Padding(
        padding: EdgeInsets.fromLTRB(0, 0, 0, spec.isCompactHeight ? 4 : 8),
        child: splitRow,
      );
    }
    return AppResponsiveStage(
      spec: spec,
      topPadding: spec.isCompactHeight ? 2 : 6,
      bottomPadding: spec.isCompactHeight ? 6 : 20,
      child: splitRow,
    );
  }

  Widget _buildLazyRightRail(
    CoTriageSession session, {
    required AppWindowSpec spec,
    required List<String> pair,
    required bool isTrueSolo,
    required bool revealed,
  }) {
    final String? partnerId = pair.length >= 2 ? pair[1] : null;
    final double cardRadius = widget.theme.pack.cardRadius;
    final double borderW = widget.theme.cardBorderWidth;
    final bool hasItems = session.photoIds.isNotEmpty;
    return CustomScrollView(
      key: const PageStorageKey<String>('triage_right_rail_scroll'),
      slivers: <Widget>[
        SliverToBoxAdapter(
          child: _buildProgressHeader(
            session,
            spec: spec,
            pair: pair,
            isTrueSolo: isTrueSolo,
            showCompactResetAction: widget.embedded && spec.isCompactHeight,
          ),
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 12)),
        SliverToBoxAdapter(
          child: OpticalRimOverlay(
            theme: widget.theme,
            borderRadius: cardRadius,
            child: Container(
              key: const Key('triage_blind_queue_panel'),
              padding: EdgeInsets.fromLTRB(16, 14, 16, hasItems ? 10 : 14),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: hasItems
                    ? BorderRadius.vertical(top: Radius.circular(cardRadius))
                    : BorderRadius.circular(cardRadius),
                border: Border(
                  top: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  left: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  right: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  bottom: hasItems
                      ? BorderSide.none
                      : BorderSide(
                          color: widget.theme.cardBorderColor,
                          width: borderW,
                        ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    '实时挑图队列（${session.photoIds.length} 张）',
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    revealed ? '已完成揭晓' : '仅展示我的选择，绝不剧透 Ta 的单张决策',
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        SliverList.builder(
          itemCount: session.photoIds.length,
          itemBuilder: (context, index) {
            final bool isLast = index == session.photoIds.length - 1;
            return Container(
              padding: EdgeInsets.fromLTRB(16, 0, 16, isLast ? 16 : 6),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: isLast
                    ? BorderRadius.vertical(bottom: Radius.circular(cardRadius))
                    : BorderRadius.zero,
                border: Border(
                  left: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  right: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  bottom: isLast
                      ? BorderSide(
                          color: widget.theme.cardBorderColor,
                          width: borderW,
                        )
                      : BorderSide.none,
                ),
              ),
              child: _buildQueueRow(
                session,
                session.photoIds[index],
                index,
                partnerId: partnerId,
                revealed: revealed,
              ),
            );
          },
        ),
        const SliverToBoxAdapter(child: SizedBox(height: 16)),
      ],
    );
  }

  Widget _buildProgressHeader(
    CoTriageSession session, {
    required AppWindowSpec spec,
    required List<String> pair,
    required bool isTrueSolo,
    bool showCompactResetAction = false,
  }) {
    final total = math.max(1, session.photoIds.length);
    final myDone = _votedCountFor(session, _myMemberId);
    final partnerId = pair.length >= 2 ? pair[1] : null;
    final partnerDone = partnerId == null
        ? 0
        : _votedCountFor(session, partnerId);
    final partnerName = widget.store.space.partner?.displayName ?? 'Ta';

    return OpticalSurfaceCard(
      key: const Key('triage_progress_header'),
      theme: widget.theme,
      padding: EdgeInsets.all(spec.isCompactHeight ? 10 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _ProgressBarColumn(
                  theme: widget.theme,
                  label: '我的进度',
                  valueText: '$myDone/$total',
                  ratio: myDone / total,
                  barColor: widget.theme.accent,
                ),
              ),
              if (!isTrueSolo) ...<Widget>[
                const SizedBox(width: 12),
                Expanded(
                  child: _ProgressBarColumn(
                    theme: widget.theme,
                    label: '$partnerName 的进度',
                    valueText: '$partnerDone/$total',
                    ratio: partnerDone / total,
                    barColor: widget.theme.roseInk,
                  ),
                ),
              ],
            ],
          ),
          SizedBox(height: spec.isCompactHeight ? 6 : 8),
          Row(
            children: <Widget>[
              Icon(
                isTrueSolo
                    ? Icons.style_outlined
                    : Icons.visibility_off_outlined,
                size: 13.5,
                color: widget.theme.textSecondary,
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  isTrueSolo
                      ? '单人快速挑图体验中 · 划完即可一键建精选相册或批量清理'
                      : (session.isClosed ||
                                _isSessionReadyForReveal(session, pair)
                            ? '双方已完成盲选 · 默契报告已揭晓'
                            : '背靠背盲选保护中 · 双方完成前不剧透任意单张结果'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.4,
                  ),
                ),
              ),
              if (showCompactResetAction) ...<Widget>[
                const SizedBox(width: 8),
                _buildCompactResetSessionButton(dense: true),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSwipeDeckArea(
    AppWindowSpec spec,
    CoTriageSession session,
    String currentPhotoId, {
    required bool isWide,
  }) {
    final total = session.photoIds.length;
    final idx = session.photoIds.indexOf(currentPhotoId);
    final secondPhotoId = _secondUnvotedPhotoId(session, currentPhotoId);
    final secondIdx = secondPhotoId == null
        ? -1
        : session.photoIds.indexOf(secondPhotoId);
    final reduceMotion = AppMotion.reduceMotionOf(context);
    final compact = spec.isCompactHeight;
    final bool canInteract = !_submittingVote && !_closingSession;
    final bool isTabletPortrait = isWide && !spec.useCompactSplit && !compact;
    final double cardMaxW = isTabletPortrait ? 560.0 : (isWide ? 500.0 : 390.0);
    final double cardMaxH = isTabletPortrait ? 680.0 : (isWide ? 540.0 : 470.0);
    final exiting = _exitingCard;
    final Widget? staticSecondCard = secondPhotoId == null
        ? null
        : RepaintBoundary(
            child: _buildPhotoCardSurface(
              photoId: secondPhotoId,
              orderIndex: secondIdx,
              totalCount: total,
              compact: compact,
              stamp: null,
            ),
          );
    final Widget staticCurrentCard = RepaintBoundary(
      child: _buildPhotoCardSurface(
        photoId: currentPhotoId,
        orderIndex: idx,
        totalCount: total,
        compact: compact,
        stamp: null,
      ),
    );
    final Widget? staticExitingCard = (!reduceMotion && exiting != null)
        ? RepaintBoundary(
            child: _buildPhotoCardSurface(
              photoId: exiting.photoId,
              orderIndex: exiting.orderIndex,
              totalCount: exiting.totalCount,
              compact: compact,
              stamp: _stampForVote(exiting.vote),
            ),
          )
        : null;

    final Widget cardStack = Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 4 : (isWide ? 20 : 16),
          vertical: compact ? 2 : 8,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: cardMaxW, maxHeight: cardMaxH),
          child: RepaintBoundary(
            child: AnimatedBuilder(
              animation: _flyOutCtrl,
              child: staticExitingCard,
              builder: (context, cachedExitingChild) {
                final activeExiting = _exitingCard;
                final flyT = Curves.easeInCubic.transform(
                  _flyOutCtrl.value.clamp(0.0, 1.0),
                );
                final double activeScale =
                    (!reduceMotion && activeExiting != null)
                    ? (0.94 + 0.06 * flyT)
                    : 1.0;

                return ValueListenableBuilder<Offset>(
                  valueListenable: _dragOffsetNotifier,
                  builder: (context, dragOffset, _) {
                    final stamp = _resolveDragStamp(dragOffset);
                    final rotation = reduceMotion
                        ? 0.0
                        : (dragOffset.dx / 380.0).clamp(-0.18, 0.18);
                    final dragProgress = (dragOffset.distance / 140.0).clamp(
                      0.0,
                      1.0,
                    );
                    final double underScale = reduceMotion
                        ? 0.96
                        : (0.94 + 0.06 * dragProgress);
                    final double underOpacity =
                        (0.72 + 0.28 * dragProgress).clamp(0.72, 1.0);
                    final Offset? exitOffset =
                        (!reduceMotion && activeExiting != null)
                        ? Offset.lerp(
                            activeExiting.startOffset,
                            activeExiting.targetOffset,
                            flyT,
                          )
                        : null;

                    return Stack(
                      clipBehavior: Clip.none,
                      fit: StackFit.expand,
                      children: <Widget>[
                        if (staticSecondCard != null)
                          IgnorePointer(
                            child: Transform.scale(
                              scale: underScale,
                              child: FadeTransition(
                                opacity: AlwaysStoppedAnimation<double>(
                                  underOpacity,
                                ),
                                child: staticSecondCard,
                              ),
                            ),
                          ),
                        Semantics(
                          container: true,
                          label: '挑选照片，第 ${idx + 1} 张，共 $total 张',
                          hint: canInteract ? '使用自定义操作选择保留、淘汰或特别喜欢' : '正在处理，请稍候',
                          customSemanticsActions: canInteract ? {
                            const CustomSemanticsAction(label: '保留照片'): () => unawaited(_castVote(CoTriageVote.keep)),
                            const CustomSemanticsAction(label: '淘汰照片'): () => unawaited(_castVote(CoTriageVote.discard)),
                            const CustomSemanticsAction(label: '特别喜欢'): () => unawaited(_castVote(CoTriageVote.superLike)),
                          } : null,
                          child: GestureDetector(
                          key: const Key('triage_swipe_card'),
                          onPanStart: canInteract ? _onCardPanStart : null,
                          onPanUpdate: canInteract ? _onCardPanUpdate : null,
                          onPanEnd: canInteract ? _onCardPanEnd : null,
                          onPanCancel: _onCardPanCancel,
                          child: Transform.scale(
                            scale: activeScale,
                            child: Transform.translate(
                              offset: reduceMotion ? Offset.zero : dragOffset,
                              child: Transform.rotate(
                                angle: rotation,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: <Widget>[
                                    staticCurrentCard,
                                    if (stamp != null)
                                      Positioned(
                                        top: (compact ? 10.0 : 14.0) + 12,
                                        left: stamp.isLeft
                                            ? (compact ? 10.0 : 14.0) + 12
                                            : null,
                                        right: stamp.isLeft
                                            ? null
                                            : (compact ? 10.0 : 14.0) + 12,
                                        child: IgnorePointer(
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 6,
                                            ),
                                            decoration: BoxDecoration(
                                              color: stamp.bg.withValues(
                                                alpha: 0.94,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: Text(
                                              stamp.label,
                                              style: ThemeTypography.bodyStyle(
                                                color: stamp.fg,
                                                fontSize: 13,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          ),
                        ),
                        if (!reduceMotion &&
                            activeExiting != null &&
                            exitOffset != null &&
                            cachedExitingChild != null)
                          IgnorePointer(
                            child: FadeTransition(
                              opacity: AlwaysStoppedAnimation<double>(
                                (1.0 - flyT).clamp(0.0, 1.0),
                              ),
                              child: Transform.translate(
                                offset: exitOffset,
                                child: Transform.rotate(
                                  angle: (exitOffset.dx / 380.0).clamp(
                                    -0.26,
                                    0.26,
                                  ),
                                  child: cachedExitingChild,
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );

    final Widget discardBtn = _VoteActionCircle(
      key: const Key('triage_vote_discard_btn'),
      theme: widget.theme,
      icon: Icons.close_rounded,
      label: '左滑舍弃',
      accentColor: widget.theme.dangerColor,
      onAccentColor: widget.theme.onDanger,
      compact: compact,
      showLabel: !compact,
      onTap: canInteract ? () => _castVote(CoTriageVote.discard) : null,
    );
    final Widget superBtn = _VoteActionCircle(
      key: const Key('triage_vote_super_btn'),
      theme: widget.theme,
      icon: Icons.auto_awesome_rounded,
      label: '上滑超爱',
      accentColor: widget.theme.warmGoldInk,
      onAccentColor: widget.theme.onWarmGold,
      highlighted: true,
      compact: compact,
      showLabel: !compact,
      onTap: canInteract ? () => _castVote(CoTriageVote.superLike) : null,
    );
    final Widget keepBtn = _VoteActionCircle(
      key: const Key('triage_vote_keep_btn'),
      theme: widget.theme,
      icon: Icons.favorite_rounded,
      label: '右滑留下',
      accentColor: widget.theme.successColor,
      onAccentColor: widget.theme.onSuccess,
      compact: compact,
      showLabel: !compact,
      onTap: canInteract ? () => _castVote(CoTriageVote.keep) : null,
    );

    final bool canUndoVote =
        canInteract &&
        _voteUndoStack.any((item) => item.sessionId == session.sessionId);
    final Widget undoBtn = TriageUndoPillButton(
      buttonKey: const Key('match_triage_undo_btn'),
      theme: widget.theme,
      enabled: canUndoVote,
      label: '撤回上一张',
      compact: compact,
      onTap: canUndoVote ? () => unawaited(_undoLastVote(session)) : null,
    );

    // 手机横屏等矮屏改为「左照片卡 + 右竖排 3 紧凑圆钮」，释放底部约 125dp 给主照片舞台。
    if (compact) {
      return Row(
        key: const Key('triage_photo_stage'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(child: cardStack),
          Padding(
            padding: const EdgeInsets.only(left: 10, right: 4),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    keepBtn,
                    const SizedBox(height: 10),
                    superBtn,
                    const SizedBox(height: 10),
                    discardBtn,
                    const SizedBox(height: 10),
                    undoBtn,
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Column(
      key: const Key('triage_photo_stage'),
      children: <Widget>[
        Expanded(child: cardStack),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: <Widget>[
                    discardBtn,
                    const SizedBox(width: 18),
                    superBtn,
                    const SizedBox(width: 18),
                    keepBtn,
                  ],
                ),
              ),
              if (canUndoVote) ...<Widget>[
                const SizedBox(height: 8),
                undoBtn,
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPhotoCardSurface({
    required String photoId,
    required int orderIndex,
    required int totalCount,
    required bool compact,
    required ({String label, Color bg, Color fg, bool isLeft})? stamp,
  }) {
    final photo = widget.store.mergeEngine.photos[photoId];
    return OpticalSurfaceCard(
      theme: widget.theme,
      padding: EdgeInsets.all(compact ? 10 : 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: widget.photoPreviewBuilder != null
                      ? widget.photoPreviewBuilder!(context, photoId)
                      : _DefaultPolaroidPreview(
                          photoId: photoId,
                          photo: photo,
                          theme: widget.theme,
                          orderLabel:
                              'NO.${(orderIndex + 1).toString().padLeft(2, '0')}',
                        ),
                ),
                if (stamp != null)
                  Positioned(
                    top: 12,
                    left: stamp.isLeft ? 12 : null,
                    right: stamp.isLeft ? null : 12,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: stamp.bg.withValues(alpha: 0.94),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        stamp.label,
                        style: ThemeTypography.bodyStyle(
                          color: stamp.fg,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(height: compact ? 6 : 12),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  photo?.caption.trim().isNotEmpty == true
                      ? photo!.caption
                      : '候选照片 $photoId',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: compact ? 13.8 : 15.5,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${orderIndex + 1}/$totalCount',
                style: ThemeTypography.monoMetaStyle(
                  color: widget.theme.textSecondary,
                  fontSize: compact ? 11.2 : 12,
                ),
              ),
            ],
          ),
          if (!compact &&
              photo != null &&
              (photo.location.isNotEmpty ||
                  photo.dateLabel.isNotEmpty)) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              <String>[
                if (photo.dateLabel.isNotEmpty) photo.dateLabel,
                if (photo.location.isNotEmpty) photo.location,
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textSecondary,
                fontSize: 12,
              ),
            ),
          ],
        ],
      ),
    );
  }

  ({String label, Color bg, Color fg, bool isLeft}) _stampForVote(
    CoTriageVote vote,
  ) {
    return switch (vote) {
      CoTriageVote.superLike => (
        label: '上滑 · 金色超爱',
        bg: widget.theme.warmGoldInk,
        fg: widget.theme.onWarmGold,
        isLeft: true,
      ),
      CoTriageVote.keep => (
        label: '右滑 · 留下',
        bg: widget.theme.successColor,
        fg: widget.theme.onSuccess,
        isLeft: true,
      ),
      CoTriageVote.discard => (
        label: '左滑 · 舍弃',
        bg: widget.theme.dangerColor,
        fg: widget.theme.onDanger,
        isLeft: false,
      ),
    };
  }

  ({String label, Color bg, Color fg, bool isLeft})? _resolveDragStamp(
    Offset dragOffset,
  ) {
    if (dragOffset.dy < -30) {
      return _stampForVote(CoTriageVote.superLike);
    }
    if (dragOffset.dx > 30) {
      return _stampForVote(CoTriageVote.keep);
    }
    if (dragOffset.dx < -30) {
      return _stampForVote(CoTriageVote.discard);
    }
    return null;
  }

  Widget _buildWaitingForPartnerCard(CoTriageSession session) {
    final partnerName = widget.store.space.partner?.displayName ?? 'Ta';
    return Center(
      child: SingleChildScrollView(
        key: const PageStorageKey<String>('triage_waiting_partner_scroll'),
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: OpticalSurfaceCard(
            key: const Key('triage_waiting_partner_card'),
            theme: widget.theme,
            padding: const EdgeInsets.all(22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Icon(
                  Icons.hourglass_top_rounded,
                  size: 32,
                  color: widget.theme.accent,
                ),
                const SizedBox(height: 12),
                Text(
                  '你已全部划完，静候 $partnerName 完成',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 16.5,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '为守住背靠背盲选默契感，双方都投完后将立即同步揭晓完整报告。',
                  textAlign: TextAlign.center,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                  ),
                ),
                const SizedBox(height: 16),
                Semantics(
                  button: true,
                  enabled: !_closingSession,
                  label: '立即结束并揭晓当前结果',
                  child: SpringPressable(
                    key: const Key('triage_close_reveal_now_btn'),
                    onTap: _closingSession
                        ? null
                        : () => _closeAndRevealNow(session),
                    borderRadius: 14,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 46),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: widget.theme.controlActiveBg.withValues(
                          alpha: _closingSession ? 0.55 : 1.0,
                        ),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Text(
                        _closingSession ? '正在揭晓报告…' : '立即结束并揭晓当前结果',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: ThemeTypography.bodyStyle(
                          color: widget.theme.controlActiveFg,
                          fontSize: 13.8,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
                if (!session.isClosed &&
                    _voteUndoStack.any(
                      (item) => item.sessionId == session.sessionId,
                    )) ...<Widget>[
                  const SizedBox(height: 10),
                  Center(
                    child: TriageUndoPillButton(
                      buttonKey: const Key('match_triage_undo_btn'),
                      theme: widget.theme,
                      enabled: !_submittingVote && !_closingSession,
                      label: '撤回上一张',
                      onTap: (!_submittingVote && !_closingSession)
                          ? () => unawaited(_undoLastVote(session))
                          : null,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRevealReport(
    CoTriageSession session,
    AppWindowSpec spec, {
    required List<String> pair,
    required bool isTrueSolo,
  }) {
    final results = session.evaluateAll(
      memberIds: pair,
      viewerMemberId: _myMemberId,
    );
    final matched = results
        .where((r) => r.outcome.isMatched)
        .toList(growable: false);
    final conflicts = results
        .where((r) => r.outcome == CoTriageOutcome.conflict)
        .toList(growable: false);
    final eliminated = results
        .where((r) => r.outcome == CoTriageOutcome.eliminated)
        .toList(growable: false);
    final pending = results
        .where((r) => r.outcome == CoTriageOutcome.pending)
        .toList(growable: false);

    final decidedTotal = matched.length + conflicts.length + eliminated.length;
    final String scoreLabel;
    if (decidedTotal == 0) {
      scoreLabel = isTrueSolo ? '保留 --' : '--';
    } else if (isTrueSolo) {
      final keepPct = ((matched.length / decidedTotal) * 100).round();
      scoreLabel = '保留 $keepPct%';
    } else {
      final tacitnessPct =
          (((matched.length + eliminated.length) / decidedTotal) * 100).round();
      scoreLabel = '$tacitnessPct%';
    }

    final matchedIds = matched.map((e) => e.photoId).toList(growable: false);
    final pendingEliminatedIds = eliminated
        .map((e) => e.photoId)
        .where((pid) => !_isPhotoTrashed(pid))
        .toList(growable: false);
    final bool albumAlreadyCreated = _createdAlbumSessionIds.contains(
      session.sessionId,
    );
    final String? partnerId = pair.length >= 2 ? pair[1] : null;

    final EdgeInsetsGeometry listPadding = widget.embedded
        ? const EdgeInsets.fromLTRB(0, 4, 0, 24)
        : EdgeInsets.fromLTRB(
            spec.useCompactSplit ? 4 : spec.horizontalPadding,
            8,
            spec.useCompactSplit ? 4 : spec.horizontalPadding,
            28,
          );

    if (results.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: listPadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              GalleryEmptyState(
                theme: widget.theme,
                illustration: GalleryEmptyIllustration.albumFrame,
                title: '本轮挑图暂无可汇总照片',
                subtitle: '当前会话不包含有效候选照片，可重选张数发起新一轮挑图',
                privacyBadgeLabel: _isSoloOfflineMode
                    ? '单人离线整理 · 仅存本机'
                    : '双人端到端加密 · 仅你们可见',
              ),
              const SizedBox(height: 14),
              Semantics(
                button: true,
                label: '发起新一轮挑图',
                child: SpringPressable(
                  onTap: () => setState(() => _activeSessionId = null),
                  borderRadius: 999,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: widget.theme.controlActiveBg,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '重选张数重新开始',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.controlActiveFg,
                        fontSize: 12.6,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final List<Widget> slivers = <Widget>[
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          listPadding.resolve(TextDirection.ltr).left,
          listPadding.resolve(TextDirection.ltr).top,
          listPadding.resolve(TextDirection.ltr).right,
          14,
        ),
        sliver: SliverToBoxAdapter(
          child: OpticalSurfaceCard(
            theme: widget.theme,
            padding: const EdgeInsets.all(20),
            child: Column(
              children: <Widget>[
                Text(
                  isTrueSolo ? '单人快速挑图整理报告' : '本轮双人挑图默契揭晓',
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  runSpacing: 8,
                  children: <Widget>[
                    Text(
                      scoreLabel,
                      key: const Key('triage_tacitness_score'),
                      style: ThemeTypography.displayNumeralStyle(
                        color: widget.theme.warmGoldInk,
                        fontSize: isTrueSolo ? 34 : 44,
                      ),
                    ),
                    if (!session.isClosed &&
                        _voteUndoStack.any(
                          (item) => item.sessionId == session.sessionId,
                        ))
                      TriageUndoPillButton(
                        buttonKey: const Key('match_triage_undo_btn'),
                        theme: widget.theme,
                        enabled: !_submittingVote && !_closingSession,
                        label: '撤回上一张',
                        onTap: (!_submittingVote && !_closingSession)
                            ? () => unawaited(_undoLastVote(session))
                            : null,
                      ),
                  ],
                ),
                if (isTrueSolo) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '当前为单人离线快筛 · 配对后即可与伴侣盲选计算真实双人默契度',
                    textAlign: TextAlign.center,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 11.4,
                    ),
                  ),
                ] else if (decidedTotal == 0 && pending.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    '伴侣尚未对这些照片表态，待双方都做出选择后将计算真实默契度',
                    textAlign: TextAlign.center,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 11.4,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: _ReportBucketCounter(
                        theme: widget.theme,
                        label: isTrueSolo ? '✨ 保留' : '💯 默契',
                        count: matched.length,
                      ),
                    ),
                    if (!isTrueSolo) ...<Widget>[
                      const SizedBox(width: 8),
                      Expanded(
                        child: _ReportBucketCounter(
                          theme: widget.theme,
                          label: '🤔 分歧',
                          count: conflicts.length,
                        ),
                      ),
                    ],
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ReportBucketCounter(
                        theme: widget.theme,
                        label: '🗑️ 淘汰',
                        count: eliminated.length,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
      ..._buildOutcomeSectionSlivers(
        sectionKey: const Key('triage_section_matched'),
        hPadLeft: listPadding.resolve(TextDirection.ltr).left,
        hPadRight: listPadding.resolve(TextDirection.ltr).right,
        title: isTrueSolo
            ? '✨ 本轮保留（${matched.length}）'
            : '💯 默契一致（${matched.length}）',
        subtitle: isTrueSolo
            ? '你标记为留下或超爱的照片，可直接新建精选相册或批量点亮挚爱'
            : '双方都选择留下或金色超爱，建议优先留在精选页',
        session: session,
        items: matched,
        partnerId: partnerId,
        isTrueSolo: isTrueSolo,
        footerAction: matched.isEmpty
            ? null
            : LayoutBuilder(
                builder: (ctx, btnConstraints) {
                  final double textScale = MediaQuery.textScalerOf(
                    ctx,
                  ).scale(1.0);
                  final bool stackButtons =
                      btnConstraints.maxWidth < 310 || textScale >= 1.25;
                  final Widget createBtn = Semantics(
                    button: true,
                    enabled: !_creatingMatchedAlbum && !albumAlreadyCreated,
                    label: albumAlreadyCreated ? '已为本轮创建精选相册' : '一键新建精选相册',
                    child: SpringPressable(
                      key: const Key('triage_create_matched_album_btn'),
                      onTap: (_creatingMatchedAlbum || albumAlreadyCreated)
                          ? null
                          : () =>
                                _handleCreateMatchedAlbum(session, matchedIds),
                      borderRadius: 14,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: widget.theme.controlActiveBg.withValues(
                            alpha:
                                (_creatingMatchedAlbum || albumAlreadyCreated)
                                ? 0.52
                                : 1.0,
                          ),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Icon(
                              albumAlreadyCreated
                                  ? Icons.check_rounded
                                  : Icons.photo_album_outlined,
                              size: 15,
                              color: widget.theme.controlActiveFg,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                _creatingMatchedAlbum
                                    ? '正在新建…'
                                    : (albumAlreadyCreated
                                          ? '已新建精选相册'
                                          : '一键新建精选相册'),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.controlActiveFg,
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                  final Widget starBtn = Semantics(
                    button: true,
                    enabled: !_starringMatched,
                    label: '批量点亮 ${matchedIds.length} 张保留照片挚爱印记',
                    child: SpringPressable(
                      key: const Key('triage_star_matched_btn'),
                      onTap: _starringMatched
                          ? null
                          : () => _handleStarMatchedPhotos(matchedIds),
                      borderRadius: 14,
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 10,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: widget.theme.warmGoldInk.withValues(
                            alpha: widget.theme.isLight ? 0.14 : 0.20,
                          ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: widget.theme.warmGoldInk.withValues(
                              alpha: 0.55,
                            ),
                            width: 0.7,
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 15,
                              color: widget.theme.warmGoldInk,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                _starringMatched ? '点亮中…' : '批量点亮挚爱',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: widget.theme.warmGoldInk,
                                  fontSize: 12.2,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                  if (stackButtons) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        createBtn,
                        const SizedBox(height: 8),
                        starBtn,
                      ],
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(child: createBtn),
                      const SizedBox(width: 8),
                      Expanded(child: starBtn),
                    ],
                  );
                },
              ),
      ),
      if (!isTrueSolo)
        ..._buildOutcomeSectionSlivers(
          sectionKey: const Key('triage_section_conflicts'),
          hPadLeft: listPadding.resolve(TextDirection.ltr).left,
          hPadRight: listPadding.resolve(TextDirection.ltr).right,
          title: '🤔 分歧待商量（${conflicts.length}）',
          subtitle: '一边想留、一边想弃，可点击「仅我隐藏」保留伴侣所爱',
          session: session,
          items: conflicts,
          partnerId: partnerId,
          isTrueSolo: isTrueSolo,
          showHideOption: true,
        ),
      if (pending.isNotEmpty)
        ..._buildOutcomeSectionSlivers(
          sectionKey: const Key('triage_section_pending'),
          hPadLeft: listPadding.resolve(TextDirection.ltr).left,
          hPadRight: listPadding.resolve(TextDirection.ltr).right,
          title: isTrueSolo
              ? '⏳ 未完成划卡（${pending.length}）'
              : '⏳ 待伴侣表态（${pending.length}）',
          subtitle: isTrueSolo
              ? '以下照片尚未做出选择'
              : '本轮提前揭晓时伴侣尚未划到以下照片，暂不计入淘汰或默契分',
          session: session,
          items: pending,
          partnerId: partnerId,
          isTrueSolo: isTrueSolo,
        ),
      ..._buildOutcomeSectionSlivers(
        sectionKey: const Key('triage_section_eliminated'),
        hPadLeft: listPadding.resolve(TextDirection.ltr).left,
        hPadRight: listPadding.resolve(TextDirection.ltr).right,
        title: isTrueSolo
            ? '🗑️ 本轮淘汰（${eliminated.length}）'
            : '🗑️ 双方淘汰（${eliminated.length}）',
        subtitle: isTrueSolo
            ? '本轮舍弃的照片，可一键安全移入 30 天回收站'
            : '双方都选择舍弃，可一键安全移入 30 天共同回收站',
        session: session,
        items: eliminated,
        partnerId: partnerId,
        isTrueSolo: isTrueSolo,
        footerAction: eliminated.isEmpty
            ? null
            : Semantics(
                button: true,
                enabled: !_trashingEliminated && pendingEliminatedIds.isNotEmpty,
                label: pendingEliminatedIds.isEmpty
                    ? '本轮淘汰照片均已移入回收站'
                    : '一键将 ${pendingEliminatedIds.length} 张淘汰照片移入 30 天共同回收站',
                child: SpringPressable(
                  key: const Key('triage_trash_eliminated_btn'),
                  onTap: (_trashingEliminated || pendingEliminatedIds.isEmpty)
                      ? null
                      : () => _trashAllEliminated(session, pendingEliminatedIds),
                  borderRadius: 14,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 46),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: pendingEliminatedIds.isEmpty
                          ? widget.theme.surfaceSecondary
                          : widget.theme.dangerColor.withValues(
                              alpha: _trashingEliminated ? 0.55 : 1.0,
                            ),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      _trashingEliminated
                          ? '正在移入共同回收站…'
                          : (pendingEliminatedIds.isEmpty
                                ? '本轮淘汰照片已全部在回收站中'
                                : '一键入 30 天共同回收站（${pendingEliminatedIds.length} 张）'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: ThemeTypography.bodyStyle(
                        color: pendingEliminatedIds.isEmpty
                            ? widget.theme.textSecondary
                            : widget.theme.onDanger,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 24)),
    ];

    return CustomScrollView(
      key: const Key('triage_reveal_report'),
      slivers: slivers,
    );
  }

  List<Widget> _buildOutcomeSectionSlivers({
    required Key sectionKey,
    required double hPadLeft,
    required double hPadRight,
    required String title,
    required String subtitle,
    required CoTriageSession session,
    required List<CoTriagePhotoResult> items,
    required String? partnerId,
    required bool isTrueSolo,
    bool showHideOption = false,
    Widget? footerAction,
  }) {
    final bool hasFooter = footerAction != null;
    final bool hasItems = items.isNotEmpty;
    final double cardRadius = widget.theme.pack.cardRadius;
    final double borderW = widget.theme.cardBorderWidth;

    return <Widget>[
      SliverPadding(
        padding: EdgeInsets.fromLTRB(hPadLeft, 0, hPadRight, 0),
        sliver: SliverToBoxAdapter(
          child: OpticalRimOverlay(
            theme: widget.theme,
            borderRadius: cardRadius,
            child: Container(
              key: sectionKey,
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                (!hasItems && !hasFooter) ? 16 : 10,
              ),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: (!hasItems && !hasFooter)
                    ? BorderRadius.circular(cardRadius)
                    : BorderRadius.vertical(top: Radius.circular(cardRadius)),
                border: Border(
                  top: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  left: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  right: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  bottom: (!hasItems && !hasFooter)
                      ? BorderSide(
                          color: widget.theme.cardBorderColor,
                          width: borderW,
                        )
                      : BorderSide.none,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Text(
                    title,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 15.5,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textSecondary,
                      fontSize: 11.8,
                    ),
                  ),
                  if (!hasItems) ...<Widget>[
                    const SizedBox(height: 10),
                    Text(
                      '本分组暂无照片',
                      style: ThemeTypography.editorialCaptionStyle(
                        color: widget.theme.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
      if (hasItems)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPadLeft, 0, hPadRight, 0),
          sliver: SliverLayoutBuilder(
            builder: (context, constraints) {
              final bool twoCols =
                  constraints.crossAxisExtent >= 620.0 && items.length >= 2;
              final int rowCount = twoCols
                  ? (items.length + 1) ~/ 2
                  : items.length;
              return SliverList.builder(
                itemCount: rowCount,
                itemBuilder: (context, rowIndex) {
                  final bool isLast = rowIndex == rowCount - 1;
                  final bool closeBottom = isLast && !hasFooter;
                  final Widget rowContent;
                  if (!twoCols) {
                    rowContent = _buildOutcomeItemRow(
                      session: session,
                      item: items[rowIndex],
                      partnerId: partnerId,
                      isTrueSolo: isTrueSolo,
                      showHideOption: showHideOption,
                    );
                  } else {
                    final int firstIdx = rowIndex * 2;
                    final int secondIdx = firstIdx + 1;
                    rowContent = IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          Expanded(
                            child: _buildOutcomeItemRow(
                              session: session,
                              item: items[firstIdx],
                              partnerId: partnerId,
                              isTrueSolo: isTrueSolo,
                              showHideOption: showHideOption,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: secondIdx < items.length
                                ? _buildOutcomeItemRow(
                                    session: session,
                                    item: items[secondIdx],
                                    partnerId: partnerId,
                                    isTrueSolo: isTrueSolo,
                                    showHideOption: showHideOption,
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ],
                      ),
                    );
                  }
                  return Container(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, closeBottom ? 16 : 8),
                    decoration: BoxDecoration(
                      color: widget.theme.cardSurfaceBg,
                      borderRadius: closeBottom
                          ? BorderRadius.vertical(
                              bottom: Radius.circular(cardRadius),
                            )
                          : BorderRadius.zero,
                      border: Border(
                        left: BorderSide(
                          color: widget.theme.cardBorderColor,
                          width: borderW,
                        ),
                        right: BorderSide(
                          color: widget.theme.cardBorderColor,
                          width: borderW,
                        ),
                        bottom: closeBottom
                            ? BorderSide(
                                color: widget.theme.cardBorderColor,
                                width: borderW,
                              )
                            : BorderSide.none,
                      ),
                    ),
                    child: rowContent,
                  );
                },
              );
            },
          ),
        ),
      if (hasFooter)
        SliverPadding(
          padding: EdgeInsets.fromLTRB(hPadLeft, 0, hPadRight, 0),
          sliver: SliverToBoxAdapter(
            child: Container(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg,
                borderRadius: BorderRadius.vertical(
                  bottom: Radius.circular(cardRadius),
                ),
                border: Border(
                  left: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  right: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                  bottom: BorderSide(
                    color: widget.theme.cardBorderColor,
                    width: borderW,
                  ),
                ),
              ),
              child: footerAction,
            ),
          ),
        ),
      const SliverToBoxAdapter(child: SizedBox(height: 12)),
    ];
  }

  Widget _buildOutcomeItemRow({
    required CoTriageSession session,
    required CoTriagePhotoResult item,
    required String? partnerId,
    required bool isTrueSolo,
    required bool showHideOption,
  }) {
    final canonical = widget.store.mergeEngine.resolveCanonicalPhotoId(
      item.photoId,
    );
    final photo = widget.store.mergeEngine.photos[canonical];
    final myVote = item.votesByMember[_myMemberId];
    final partnerVote = partnerId != null
        ? item.votesByMember[partnerId]
        : null;
    final bool isHiddenForMe =
        photo?.hiddenByMemberIds.contains(_myMemberId) == true;
    final bool isHidingBusy = _hidingConflictPhotoIds.contains(item.photoId);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: <Widget>[
          _buildOutcomeThumbnail(item),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  photo?.caption.trim().isNotEmpty == true
                      ? photo!.caption
                      : item.photoId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.bodyStyle(
                    color: widget.theme.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                Text(
                  isTrueSolo
                      ? '我的选择：${myVote?.label ?? "未选"}'
                      : '我：${myVote?.label ?? "未选"} · Ta：${partnerVote?.label ?? "待表态"}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.editorialCaptionStyle(
                    color: widget.theme.textSecondary,
                    fontSize: 11.4,
                  ),
                ),
              ],
            ),
          ),
          if (showHideOption) ...<Widget>[
            const SizedBox(width: 6),
            Semantics(
              button: true,
              enabled: !isHidingBusy,
              toggled: isHiddenForMe,
              label: isHiddenForMe ? '已仅在我这里隐藏，点击可取消隐藏' : '仅在我这里隐藏这张照片',
              child: SpringPressable(
                key: Key('triage_conflict_hide_${item.photoId}'),
                onTap: isHidingBusy
                    ? null
                    : () => _handleToggleConflictHide(
                        session,
                        item.photoId,
                        currentlyHidden: isHiddenForMe,
                      ),
                borderRadius: 999,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 44,
                    minHeight: 44,
                  ),
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: isHiddenForMe
                            ? widget.theme.accentSoft
                            : widget.theme.cardSurfaceBg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isHiddenForMe
                              ? widget.theme.accent
                              : widget.theme.cardBorderColor,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        isHidingBusy
                            ? '处理中…'
                            : (isHiddenForMe ? '已隐藏' : '仅我隐藏'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: isHiddenForMe
                              ? widget.theme.accent
                              : widget.theme.textPrimary,
                          fontSize: 11.2,
                          fontWeight: isHiddenForMe
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOutcomeThumbnail(CoTriagePhotoResult item) {
    final bool isSuper = item.outcome == CoTriageOutcome.superMatch;
    if (widget.photoPreviewBuilder != null) {
      return SizedBox(
        width: 44,
        height: 44,
        child: Stack(
          clipBehavior: Clip.none,
          children: <Widget>[
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: widget.photoPreviewBuilder!(context, item.photoId),
              ),
            ),
            if (isSuper)
              Positioned(
                right: -3,
                top: -3,
                child: Container(
                  width: 17,
                  height: 17,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.theme.warmGoldInk,
                    border: Border.all(
                      color: widget.theme.cardSurfaceBg,
                      width: 1.2,
                    ),
                  ),
                  child: Icon(
                    Icons.auto_awesome_rounded,
                    size: 10,
                    color: widget.theme.onWarmGold,
                  ),
                ),
              ),
          ],
        ),
      );
    }
    return Icon(
      isSuper ? Icons.auto_awesome_rounded : Icons.photo_outlined,
      size: 18,
      color: isSuper ? widget.theme.warmGoldInk : widget.theme.accent,
    );
  }

  Widget _buildQueueRow(
    CoTriageSession session,
    String photoId,
    int index, {
    required String? partnerId,
    required bool revealed,
  }) {
    final photo = widget.store.mergeEngine.photos[photoId];
    final myVote = session.votes[photoId]?[_myMemberId];
    final partnerVoted =
        partnerId != null &&
        session.votes[photoId]?.containsKey(partnerId) == true;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(11),
      ),
      child: Row(
        children: <Widget>[
          Text(
            (index + 1).toString().padLeft(2, '0'),
            style: ThemeTypography.monoMetaStyle(
              color: widget.theme.textSecondary,
              fontSize: 11,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              photo?.caption.trim().isNotEmpty == true
                  ? photo!.caption
                  : photoId,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.editorialCaptionStyle(
                color: widget.theme.textPrimary,
                fontSize: 12.2,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            flex: 0,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 74),
              child: Text(
                myVote != null
                    ? '我:${myVote.label}'
                    : (partnerVoted && !revealed ? 'Ta已选' : '待划'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: myVote != null
                      ? widget.theme.accent
                      : widget.theme.textSecondary,
                  fontSize: 11.2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ProgressBarColumn extends StatelessWidget {
  const _ProgressBarColumn({
    required this.theme,
    required this.label,
    required this.valueText,
    required this.ratio,
    required this.barColor,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final String valueText;
  final double ratio;
  final Color barColor;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: theme.textSecondary,
                  fontSize: 11.5,
                ),
              ),
            ),
            Text(
              valueText,
              style: ThemeTypography.monoMetaStyle(
                color: theme.textPrimary,
                fontSize: 11.8,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(999),
          child: Container(
            height: 5,
            color: theme.surfaceSecondary,
            child: Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: ratio.clamp(0.0, 1.0),
                child: ColoredBox(color: barColor),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _DefaultPolaroidPreview extends StatelessWidget {
  const _DefaultPolaroidPreview({
    required this.photoId,
    required this.photo,
    required this.theme,
    required this.orderLabel,
  });

  final String photoId;
  final SyncPhotoRecord? photo;
  final AdaptivePhotoTheme theme;
  final String orderLabel;

  @override
  Widget build(BuildContext context) {
    final hash = photoId.codeUnits.fold<int>(0, (acc, c) => acc + c);
    const surfaces = <Color>[
      Color(0xFFE4DDD4),
      Color(0xFFD6E0E6),
      Color(0xFFD9E1DA),
      Color(0xFFE5DBD8),
    ];
    final bg = theme.isLight
        ? surfaces[hash % surfaces.length]
        : theme.surfaceSecondary;
    return Container(
      color: bg,
      padding: const EdgeInsets.all(14),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Text(
                orderLabel,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 10),
              Icon(
                Icons.photo_camera_outlined,
                size: 38,
                color: theme.textSecondary.withValues(alpha: 0.72),
              ),
              const SizedBox(height: 10),
              Text(
                photo?.caption.trim().isNotEmpty == true
                    ? photo!.caption
                    : photoId,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.bodyStyle(
                  color: theme.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VoteActionCircle extends StatelessWidget {
  const _VoteActionCircle({
    super.key,
    required this.theme,
    required this.icon,
    required this.label,
    required this.accentColor,
    required this.onAccentColor,
    required this.onTap,
    this.highlighted = false,
    this.compact = false,
    this.showLabel = true,
  });

  final AdaptivePhotoTheme theme;
  final IconData icon;
  final String label;
  final Color accentColor;
  final Color onAccentColor;
  final VoidCallback? onTap;
  final bool highlighted;
  final bool compact;
  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    final diameter = compact
        ? (highlighted ? 48.0 : 44.0)
        : (highlighted ? 62.0 : 54.0);
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      label: label,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SpringPressable(
            onTap: onTap,
            borderRadius: 999,
            feedbackStyle: highlighted
                ? SpringFeedbackStyle.ritual
                : SpringFeedbackStyle.subtle,
            child: Container(
              width: diameter,
              height: diameter,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: highlighted
                    ? accentColor.withValues(alpha: enabled ? 1.0 : 0.5)
                    : theme.cardSurfaceBg.withValues(alpha: enabled ? 1.0 : 0.5),
                border: Border.all(
                  color: highlighted
                      ? Colors.transparent
                      : accentColor.withValues(alpha: 0.38),
                  width: 0.8,
                ),
                boxShadow: theme.opticalCardShadows(compact: true),
              ),
              child: Icon(
                icon,
                size: compact
                    ? (highlighted ? 21 : 18)
                    : (highlighted ? 26 : 22),
                color: highlighted ? onAccentColor : accentColor,
              ),
            ),
          ),
          if (showLabel) ...<Widget>[
            SizedBox(height: compact ? 3 : 6),
            Text(
              label,
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.textSecondary,
                fontSize: compact ? 10.2 : 11.2,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ReportBucketCounter extends StatelessWidget {
  const _ReportBucketCounter({
    required this.theme,
    required this.label,
    required this.count,
  });

  final AdaptivePhotoTheme theme;
  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
      decoration: BoxDecoration(
        color: theme.surfaceSecondary.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: <Widget>[
          Text(
            '$count',
            style: ThemeTypography.numeralStyle(
              color: theme.textPrimary,
              fontSize: 19,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.textSecondary,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
