import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../services/haptics_service.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';
import 'glass_toast.dart';
import 'spring_pressable.dart';

/// V11.0 照片角落微光批注（Pin Note）浮层：
/// - 纯净赏图态（`isChromeVisible == false`）100% 隐藏，零噪点、零拦截；
/// - 展开态按跨手机/平板归一化坐标 `(0..1, 0..1)` 呈现半透明微光点与 `<= 20` 字贴身彩蛋批注气泡；
/// - 支持长按照片任意角落落点写新批注。
class PhotoPinNotesOverlay extends StatefulWidget {
  const PhotoPinNotesOverlay({
    super.key,
    required this.store,
    required this.theme,
    required this.photoId,
    required this.isChromeVisible,
    this.contentRect,
    this.allowCreateByLongPress = true,
    this.expandBubblesByDefault = true,
    this.requireExplicitPinMode = false,
    this.showFloatingTogglePill = true,
    this.pinModeActive,
    this.onPinModeChanged,
    this.topHintInset = 0,
    this.bottomInset = 0,
    this.topOverlayReserve = 0.0,
    this.bottomOverlayReserve = 0.0,
    this.themeListenable,
    this.themeResolver,
    this.child,
  });

  static const int maxNoteLength = 20;

  static final RegExp _unsafeNoteCharsPattern = RegExp(
    r'[\r\n\u0000-\u001F\u007F-\u009F\u061C\u200B-\u200F\u2028\u2029\u202A-\u202E\u2066-\u2069\uFEFF]',
  );

  /// 净化角落批注文本：剥离换行、C0/C1/DEL、Unicode Bidi 控制符（\u202A-\u202E,
  /// \u2066-\u2069, \u200E-\u200F, \u061C）与零宽字符（\u200B-\u200D, \uFEFF），
  /// 并按字素簇严格限长 [maxNoteLength]。
  static String sanitizeNoteText(String raw) {
    if (raw.isEmpty) return '';
    final String cleaned = raw.replaceAll(_unsafeNoteCharsPattern, '').trim();
    if (cleaned.isEmpty) return '';
    final Characters chars = cleaned.characters;
    if (chars.length <= maxNoteLength) return cleaned;
    return chars.take(maxNoteLength).toString().trimRight();
  }

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String photoId;
  final bool isChromeVisible;
  final Rect? contentRect;
  final bool allowCreateByLongPress;
  final bool expandBubblesByDefault;
  final bool requireExplicitPinMode;

  /// 是否在画面右下展示常驻悬空「贴批注」浮动开关（默认 `true` 保单测兼容；看图页传 `false` 收入 `…` 轻菜单）。
  final bool showFloatingTogglePill;

  /// 外部受控贴批注落点模式（非 null 时由父级受控）。
  final bool? pinModeActive;

  /// 贴批注落点模式变更通知（贴完一条、切图或点取消后自动退回 `false`）。
  final ValueChanged<bool>? onPinModeChanged;

  /// 无右下浮动开关时，激活态顶部单行轻提示的顶部偏移。
  final double topHintInset;
  final double bottomInset;

  /// 顶部/底部浮层保留区高度（用于钳制批注展开气泡，防止钻入顶栏或底栏）。
  /// 默认 0.0，未传时按安全区与提示条自动推算合理保留区。
  final double topOverlayReserve;
  final double bottomOverlayReserve;
  final Listenable? themeListenable;
  final AdaptivePhotoTheme Function()? themeResolver;
  final Widget? child;

  @override
  State<PhotoPinNotesOverlay> createState() => _PhotoPinNotesOverlayState();
}

class _PinGlowOption {
  const _PinGlowOption({
    required this.tag,
    required this.label,
    required this.color,
  });

  final String tag;
  final String label;
  final Color color;
}

class _PhotoPinNotesOverlayState extends State<PhotoPinNotesOverlay> {
  final Set<String> _toggledNoteIds = <String>{};
  final Set<String> _deletingNoteIds = <String>{};
  bool _pinModeActive = false;
  bool _editorOpen = false;
  PhotoPinNote? _movingNote;
  Rect? _movingRect;
  Offset? _movingPosition;
  String? _movingSpaceId;
  bool? _movingPaired;
  CoupleSpaceStore? _movingStore;

  void _cancelMove({bool rebuild = true}) {
    if (_movingNote == null) return;
    _movingNote = null;
    _movingRect = null;
    _movingPosition = null;
    _movingSpaceId = null;
    _movingPaired = null;
    _movingStore = null;
    if (rebuild && mounted) setState(() {});
  }

  bool _canMove(PhotoPinNote note) {
    final store = widget.store;
    final canonical = store.mergeEngine.resolveCanonicalPhotoId(widget.photoId);
    final photo = store.mergeEngine.photos[canonical];
    return widget.isChromeVisible && widget.requireExplicitPinMode &&
        _effectivePinModeActive && note.authorMemberId == store.myMemberId &&
        photo != null && !photo.isTrashed &&
        !photo.hiddenByMemberIds.contains(store.myMemberId);
  }

  void _beginMove(PhotoPinNote note, Rect rect) {
    if (!_canMove(note) || rect.isEmpty || !rect.width.isFinite || !rect.height.isFinite) return;
    _movingNote = note;
    _movingRect = rect;
    _movingPosition = Offset(note.clampedX, note.clampedY);
    _movingStore = widget.store;
    _movingSpaceId = widget.store.space.spaceId;
    _movingPaired = widget.store.isPaired;
  }

  void _updateMove(DragUpdateDetails details) {
    final rect = _movingRect;
    final position = _movingPosition;
    if (rect == null || position == null || _movingNote == null) return;
    setState(() => _movingPosition = Offset(
      (position.dx + details.delta.dx / rect.width).clamp(0.0, 1.0),
      (position.dy + details.delta.dy / rect.height).clamp(0.0, 1.0),
    ));
  }

  Future<void> _finishMove() async {
    final note = _movingNote;
    final position = _movingPosition;
    final rect = _movingRect;
    final store = _movingStore;
    final spaceId = _movingSpaceId;
    final paired = _movingPaired;
    _cancelMove();
    if (note == null || position == null || rect == null || store == null ||
        !identical(store, widget.store) || store.space.spaceId != spaceId ||
        store.isPaired != paired || !_canMove(note) || widget.photoId != note.photoId ||
        (widget.contentRect != null && widget.contentRect != rect)) {
      return;
    }
    final current = store.mergeEngine.pinNotesForPhoto(widget.photoId)
        .where((item) => item.noteId == note.noteId).firstOrNull;
    if (current == null || current.authorMemberId != note.authorMemberId ||
        current.updatedAtMs != note.updatedAtMs || current.text != note.text ||
        current.colorTag != note.colorTag || current.normalizedX != note.normalizedX ||
        current.normalizedY != note.normalizedY ||
        (position.dx == note.clampedX && position.dy == note.clampedY)) {
      return;
    }
    try {
      final result = await store.upsertPinNote(
        noteId: note.noteId, photoId: widget.photoId,
        normalizedX: position.dx, normalizedY: position.dy,
        text: current.text, colorTag: current.colorTag,
      );
      if (!result.didMutateState && mounted) {
        GlassToast.show(context, '批注暂未移动，请稍后重试', theme: widget.theme,
            icon: Icons.error_outline_rounded);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(context, '批注暂未移动，请稍后重试', theme: widget.theme,
            icon: Icons.error_outline_rounded);
      }
    }
  }

  CoupleSpaceStore? _cachedStore;
  String _cachedPhotoId = '';
  int _cachedStateRevision = -1;
  int _cachedNotesDigest = 0;
  List<PhotoPinNote> _cachedNotes = const <PhotoPinNote>[];

  bool get _effectivePinModeActive => widget.pinModeActive ?? _pinModeActive;

  int _computeNotesDigest(List<PhotoPinNote> notes) {
    if (notes.isEmpty) return 0;
    return Object.hashAll(
      notes.map(
        (n) => Object.hash(
          n.noteId,
          n.photoId,
          n.authorMemberId,
          n.clampedX,
          n.clampedY,
          n.text,
          n.colorTag,
          n.updatedAtMs,
        ),
      ),
    );
  }

  List<PhotoPinNote> _resolveCachedPinNotes() {
    final int revision = widget.store.mergeEngine.stateRevision;
    if (identical(_cachedStore, widget.store) &&
        _cachedPhotoId == widget.photoId &&
        _cachedStateRevision == revision) {
      return _cachedNotes;
    }
    final List<PhotoPinNote> nextNotes = widget.store.mergeEngine
        .pinNotesForPhoto(widget.photoId);
    final int nextDigest = _computeNotesDigest(nextNotes);
    final bool sameList =
        identical(_cachedStore, widget.store) &&
        _cachedPhotoId == widget.photoId &&
        nextNotes.length == _cachedNotes.length &&
        nextDigest == _cachedNotesDigest;
    _cachedStore = widget.store;
    _cachedPhotoId = widget.photoId;
    _cachedStateRevision = revision;
    if (!sameList) {
      _cachedNotesDigest = nextDigest;
      _cachedNotes = nextNotes;
    }
    return _cachedNotes;
  }

  void _setPinModeActive(bool next) {
    if (_effectivePinModeActive == next) return;
    if (widget.pinModeActive == null) {
      if (mounted) {
        setState(() => _pinModeActive = next);
      } else {
        _pinModeActive = next;
      }
    }
    widget.onPinModeChanged?.call(next);
  }

  List<_PinGlowOption> _glowOptionsFor(AdaptivePhotoTheme theme) =>
      <_PinGlowOption>[
        _PinGlowOption(
          tag: 'warm_gold',
          label: '暖金',
          color: theme.warmGoldInk,
        ),
        _PinGlowOption(tag: 'rose_mist', label: '玫雾', color: theme.roseInk),
        _PinGlowOption(
          tag: 'pine_sage',
          label: '松青',
          color: theme.successColor,
        ),
        _PinGlowOption(tag: 'sea_salt', label: '海盐', color: theme.accent),
      ];

  @override
  void didUpdateWidget(covariant PhotoPinNotesOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photoId != widget.photoId ||
        !identical(oldWidget.store, widget.store) ||
        !widget.isChromeVisible || !_effectivePinModeActive) {
      _cancelMove(rebuild: false);
    }
    if (oldWidget.photoId != widget.photoId) {
      _toggledNoteIds.clear();
      _deletingNoteIds.clear();
    }
    if (oldWidget.photoId != widget.photoId ||
        !widget.isChromeVisible ||
        !widget.requireExplicitPinMode) {
      if (_effectivePinModeActive) {
        _pinModeActive = false;
        if (widget.onPinModeChanged != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              widget.onPinModeChanged?.call(false);
            }
          });
        }
      }
    }
  }

  Color _colorForTag(String tag, AdaptivePhotoTheme theme) {
    for (final item in _glowOptionsFor(theme)) {
      if (item.tag == tag) return item.color;
    }
    return theme.warmGoldInk;
  }

  bool _isBubbleExpanded(String noteId) {
    if (widget.expandBubblesByDefault) {
      return !_toggledNoteIds.contains(noteId);
    }
    return _toggledNoteIds.contains(noteId);
  }

  String _authorLabel(String memberId) {
    if (memberId == widget.store.myMemberId) {
      return widget.store.space.me?.displayName ?? '我';
    }
    return widget.store.space.findMember(memberId)?.displayName ??
        widget.store.space.partner?.displayName ??
        'Ta';
  }

  Future<void> _openCreatePinNoteSheet({
    required double nx,
    required double ny,
  }) async {
    if (_editorOpen) return;
    _editorOpen = true;
    try {
      await showGalleryModalSheet<void>(
        context: context,
        theme: widget.theme,
        themeListenable: widget.themeListenable,
        themeResolver: widget.themeResolver,
        title: '贴角落批注',
        subtitle: '限 20 字以内的贴身彩蛋，仅在展开态温柔浮现',
        sheetKey: const Key('pin_note_create_sheet'),
        builder: (sheetCtx) => _PinNoteEditorSheetBody(
          store: widget.store,
          theme: GalleryModalSheetScope.themeOf(sheetCtx) ?? widget.theme,
          photoId: widget.photoId,
          nx: nx,
          ny: ny,
          glowOptionsBuilder: _glowOptionsFor,
          hostContext: context,
        ),
      );
    } finally {
      _editorOpen = false;
      if (mounted && _effectivePinModeActive) {
        _setPinModeActive(false);
      }
    }
  }

  Future<void> _handleDeleteNote(String noteId) async {
    if (_deletingNoteIds.contains(noteId)) return;
    setState(() => _deletingNoteIds.add(noteId));
    unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
    try {
      await widget.store.deletePinNote(
        noteId: noteId,
        photoId: widget.photoId,
      );
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '删除批注暂未成功，请稍后重试',
          theme: widget.theme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _deletingNoteIds.remove(noteId));
      }
    }
  }

  void _triggerPinAt(Offset localPosition, Rect contentRect) {
    if (_editorOpen) return;
    unawaited(HapticsService.instance.trigger(HapticCue.magneticSnap));
    final norm = CoViewState.screenToNormalized(
      localX: localPosition.dx,
      localY: localPosition.dy,
      contentLeft: contentRect.left,
      contentTop: contentRect.top,
      contentWidth: contentRect.width,
      contentHeight: contentRect.height,
    );
    unawaited(_openCreatePinNoteSheet(nx: norm.nx, ny: norm.ny));
  }

  @override
  Widget build(BuildContext context) {
    final EdgeInsets mediaPadding = MediaQuery.paddingOf(context);
    // 保持稳定树拓扑（始终为 AnimatedBuilder -> LayoutBuilder -> Stack -> child），
    // 切换纯净赏图态（isChromeVisible）绝不引起底层 widget.child 重建。
    return AnimatedBuilder(
      animation: widget.store,
      child: widget.child,
      builder: (context, child) {
        final List<PhotoPinNote> notes = widget.isChromeVisible
            ? _resolveCachedPinNotes()
            : const <PhotoPinNote>[];

        return LayoutBuilder(
          builder: (context, constraints) {
            final fullSize = constraints.biggest;
            final contentRect =
                widget.contentRect ??
                Rect.fromLTWH(0, 0, fullSize.width, fullSize.height);

            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                ?child,
                if (widget.isChromeVisible)
                  Positioned.fill(
                    key: const Key('pin_notes_overlay_active'),
                    child: Stack(
                      fit: StackFit.expand,
                      children: <Widget>[
                        if (!widget.requireExplicitPinMode &&
                            widget.allowCreateByLongPress)
                          Positioned.fill(
                            child: GestureDetector(
                              key: const Key('pin_notes_long_press_canvas'),
                              behavior: HitTestBehavior.translucent,
                              onLongPressStart: (details) => _triggerPinAt(
                                details.localPosition,
                                contentRect,
                              ),
                              child: const SizedBox.expand(),
                            ),
                          ),
                        // 贴批注落点层采用 translucent + 仅即时单击，绝不锁死底层双指缩放与左右翻页。
                        if (widget.requireExplicitPinMode &&
                            _effectivePinModeActive)
                          Positioned.fill(
                            child: RawGestureDetector(
                              key: const Key(
                                'pin_notes_explicit_capture_canvas',
                              ),
                              behavior: HitTestBehavior.translucent,
                              gestures: <Type, GestureRecognizerFactory>{
                                _ImmediatePinTapGestureRecognizer:
                                    GestureRecognizerFactoryWithHandlers<
                                      _ImmediatePinTapGestureRecognizer
                                    >(
                                      _ImmediatePinTapGestureRecognizer.new,
                                      (instance) {
                                        instance.onTapUp = (details) =>
                                            _triggerPinAt(
                                              details.localPosition,
                                              contentRect,
                                            );
                                      },
                                    ),
                              },
                              child: const SizedBox.expand(),
                            ),
                          ),
                        for (final note in notes)
                          ..._buildProjectedPinNote(
                            note,
                            contentRect,
                            fullSize,
                            mediaPadding,
                          ),
                        if (widget.requireExplicitPinMode &&
                            widget.showFloatingTogglePill)
                          Positioned(
                            left: 14,
                            right: 14,
                            bottom: widget.bottomInset > 0
                                ? widget.bottomInset
                                : 16,
                            child: SafeArea(
                              top: false,
                              bottom: widget.bottomInset <= 0,
                              child: Align(
                                alignment: Alignment.bottomRight,
                                child: _buildPinModeTogglePill(),
                              ),
                            ),
                          )
                        else if (widget.requireExplicitPinMode &&
                            !widget.showFloatingTogglePill &&
                            _effectivePinModeActive)
                          Positioned(
                            top: widget.topHintInset,
                            left: 14,
                            right: 14,
                            child: SafeArea(
                              top: widget.topHintInset <= 0,
                              bottom: false,
                              child: Padding(
                                padding: EdgeInsets.only(
                                  top: widget.topHintInset > 0 ? 1 : 5,
                                ),
                                child: Center(
                                  child: _buildActiveTopPinBanner(),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _buildActiveTopPinBanner() {
    return Stack(
      alignment: Alignment.center,
      children: <Widget>[
        Positioned(
          left: 0,
          right: 0,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: Container(
              key: const Key('pin_note_active_banner'),
              height: 34,
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg.withValues(
                  alpha: widget.theme.isLight ? 0.94 : 0.90,
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: widget.theme.accent.withValues(alpha: 0.45),
                  width: 0.7,
                ),
                boxShadow: widget.theme.opticalCardShadows(compact: true),
              ),
            ),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.only(left: 12, right: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: <Widget>[
                Icon(
                  Icons.push_pin_rounded,
                  size: 14,
                  color: widget.theme.accent,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '轻点照片任意角落贴批注',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.editorialCaptionStyle(
                      color: widget.theme.textPrimary,
                      fontSize: 11.6,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Semantics(
                  button: true,
                  label: '退出贴批注模式',
                  child: SpringPressable(
                    key: const Key('pin_note_mode_toggle_btn'),
                    onTap: () {
                      unawaited(
                        HapticsService.instance.trigger(HapticCue.lightTap),
                      );
                      _setPinModeActive(false);
                    },
                    borderRadius: 999,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 40,
                      ),
                      child: Center(
                        child: Container(
                          height: 26,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: widget.theme.controlActiveBg,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '取消',
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.controlActiveFg,
                              fontSize: 11.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPinModeTogglePill() {
    final bool active = _effectivePinModeActive;
    final bg = active
        ? widget.theme.controlActiveBg
        : widget.theme.cardSurfaceBg.withValues(
            alpha: widget.theme.isLight ? 0.90 : 0.84,
          );
    final fg = active ? widget.theme.controlActiveFg : widget.theme.textPrimary;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (active) ...<Widget>[
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg.withValues(
                  alpha: widget.theme.isLight ? 0.92 : 0.88,
                ),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: widget.theme.accent.withValues(alpha: 0.45),
                  width: 0.65,
                ),
                boxShadow: widget.theme.opticalCardShadows(compact: true),
              ),
              child: Text(
                '轻点照片落点贴批注',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: ThemeTypography.editorialCaptionStyle(
                  color: widget.theme.textPrimary,
                  fontSize: 11.2,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
        Semantics(
          button: true,
          toggled: active,
          label: active ? '退出贴批注模式' : '开启贴批注模式',
          child: SpringPressable(
            key: const Key('pin_note_mode_toggle_btn'),
            onTap: () {
              unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
              _setPinModeActive(!active);
            },
            borderRadius: 999,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: bg,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: active
                          ? Colors.transparent
                          : widget.theme.cardBorderColor,
                      width: 0.65,
                    ),
                    boxShadow: widget.theme.opticalCardShadows(compact: true),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(
                        active ? Icons.close_rounded : Icons.push_pin_outlined,
                        size: 14,
                        color: active ? fg : widget.theme.accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        active ? '退出贴批注' : '贴角落批注',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.editorialCaptionStyle(
                          color: fg,
                          fontSize: 11.6,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildProjectedPinNote(
    PhotoPinNote note,
    Rect contentRect,
    Size viewport,
    EdgeInsets mediaPadding,
  ) {
    final pos = CoViewState.normalizedToScreen(
      nx: _movingNote?.noteId == note.noteId ? _movingPosition!.dx : note.clampedX,
      ny: _movingNote?.noteId == note.noteId ? _movingPosition!.dy : note.clampedY,
      contentLeft: contentRect.left,
      contentTop: contentRect.top,
      contentWidth: contentRect.width,
      contentHeight: contentRect.height,
    );
    final dotColor = _colorForTag(note.colorTag, widget.theme);
    final expanded = _isBubbleExpanded(note.noteId);
    final canDelete = note.authorMemberId == widget.store.myMemberId;
    final bool isDeleting = _deletingNoteIds.contains(note.noteId);
    final clippedText = PhotoPinNotesOverlay.sanitizeNoteText(note.text);

    final dotX = pos.x.clamp(22.0, math.max(22.0, viewport.width - 22.0));
    final dotY = pos.y.clamp(22.0, math.max(22.0, viewport.height - 22.0));

    final double bubbleMaxWidth = math.min(
      224.0,
      math.max(160.0, viewport.width - 24.0),
    );
    final double bubbleLeft = (dotX - bubbleMaxWidth * 0.42).clamp(
      12.0,
      math.max(12.0, viewport.width - bubbleMaxWidth - 12.0),
    );
    final double defaultTopReserve = widget.topHintInset > 0
        ? widget.topHintInset +
              ((widget.requireExplicitPinMode &&
                      !widget.showFloatingTogglePill &&
                      _effectivePinModeActive)
                  ? 44.0
                  : 0.0)
        : mediaPadding.top;
    final double safeTopReserve = widget.topOverlayReserve > 0
        ? widget.topOverlayReserve
        : defaultTopReserve;
    final double defaultBottomReserve = widget.bottomInset > 0
        ? widget.bottomInset
        : mediaPadding.bottom;
    final double safeBottomReserve = widget.bottomOverlayReserve > 0
        ? widget.bottomOverlayReserve
        : defaultBottomReserve;
    const double bubbleH = 62.0;
    final double minBubbleTop = safeTopReserve + 8.0;
    final double maxBubbleTop = math.max(
      minBubbleTop,
      viewport.height - safeBottomReserve - bubbleH - 8.0,
    );
    final double aboveTop = dotY - bubbleH - 10.0;
    final double belowTop = dotY + 20.0;
    final double rawBubbleTop =
        aboveTop >= minBubbleTop ? aboveTop : belowTop;
    final double bubbleTop = rawBubbleTop.clamp(minBubbleTop, maxBubbleTop);

    return <Widget>[
      Positioned(
        left: dotX - 22,
        top: dotY - 22,
        child: Semantics(
          button: true,
          toggled: expanded,
          label: '微光批注：$clippedText',
          child: GestureDetector(
            key: Key('pin_note_dot_${note.noteId}'),
            dragStartBehavior: DragStartBehavior.down,
            behavior: HitTestBehavior.opaque,
            onTap: () {
              unawaited(HapticsService.instance.trigger(HapticCue.lightTap));
              setState(() {
                if (!_toggledNoteIds.remove(note.noteId)) {
                  _toggledNoteIds.add(note.noteId);
                }
              });
            },
            onPanStart: _canMove(note) ? (_) => _beginMove(note, contentRect) : null,
            onPanUpdate: _canMove(note) ? _updateMove : null,
            onPanEnd: _canMove(note) ? (_) => unawaited(_finishMove()) : null,
            onPanCancel: _canMove(note) ? _cancelMove : null,
            child: Listener(
              onPointerCancel: (_) => _cancelMove(),
              child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Container(
                  width: 20,
                  height: 20,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: dotColor.withValues(alpha: 0.24),
                    border: Border.all(
                      color: dotColor.withValues(alpha: 0.72),
                      width: 0.8,
                    ),
                  ),
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: dotColor,
                    ),
                  ),
                ),
              ),
            ),
            ),
          ),
        ),
      ),
      if (expanded)
        Positioned(
          left: bubbleLeft,
          top: bubbleTop,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: bubbleMaxWidth),
              child: Container(
              key: Key('pin_note_bubble_${note.noteId}'),
              padding: EdgeInsets.fromLTRB(10, 4, canDelete ? 2 : 10, 4),
              decoration: BoxDecoration(
                color: widget.theme.cardSurfaceBg.withValues(
                  alpha: widget.theme.isLight ? 0.94 : 0.90,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: dotColor.withValues(alpha: 0.55),
                  width: 0.65,
                ),
                boxShadow: widget.theme.opticalCardShadows(compact: true),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: dotColor,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(
                            _authorLabel(note.authorMemberId),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.editorialCaptionStyle(
                              color: widget.theme.textSecondary,
                              fontSize: 10,
                            ),
                          ),
                          Text(
                            clippedText,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: widget.theme.textPrimary,
                              fontSize: 12.2,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (canDelete)
                    Semantics(
                      button: true,
                      enabled: !isDeleting,
                      label: '删除微光批注',
                      child: GestureDetector(
                        key: Key('pin_note_delete_${note.noteId}'),
                        behavior: HitTestBehavior.opaque,
                        onTap: isDeleting
                            ? null
                            : () => _handleDeleteNote(note.noteId),
                        child: SizedBox(
                          width: 44,
                          height: 44,
                          child: Center(
                            child: Icon(
                              Icons.close_rounded,
                              size: 15,
                              color: widget.theme.textSecondary.withValues(
                                alpha: isDeleting ? 0.4 : 1.0,
                              ),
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
    ];
  }
}

class _ImmediatePinTapGestureRecognizer extends TapGestureRecognizer {
  @override
  void handlePrimaryPointer(PointerEvent event) {
    super.handlePrimaryPointer(event);
    if (event is PointerUpEvent && state == GestureRecognizerState.possible) {
      resolve(GestureDisposition.accepted);
    }
  }
}

class _PinNoteEditorSheetBody extends StatefulWidget {
  const _PinNoteEditorSheetBody({
    required this.store,
    required this.theme,
    required this.photoId,
    required this.nx,
    required this.ny,
    required this.glowOptionsBuilder,
    required this.hostContext,
  });

  final CoupleSpaceStore store;
  final AdaptivePhotoTheme theme;
  final String photoId;
  final double nx;
  final double ny;
  final List<_PinGlowOption> Function(AdaptivePhotoTheme) glowOptionsBuilder;
  final BuildContext hostContext;

  @override
  State<_PinNoteEditorSheetBody> createState() =>
      _PinNoteEditorSheetBodyState();
}

class _PinNoteEditorSheetBodyState extends State<_PinNoteEditorSheetBody> {
  static int _noteIdSeq = 0;

  final TextEditingController _textCtrl = TextEditingController();
  late String _selectedTag;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _selectedTag = widget.glowOptionsBuilder(widget.theme).first.tag;
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit(AdaptivePhotoTheme activeTheme) async {
    if (_submitting) return;
    final clipped = PhotoPinNotesOverlay.sanitizeNoteText(_textCtrl.text);
    if (clipped.isEmpty) {
      GlassToast.show(
        context,
        '请先写一句简短的微光批注',
        theme: activeTheme,
        icon: Icons.edit_outlined,
      );
      return;
    }
    setState(() => _submitting = true);
    _noteIdSeq += 1;
    final noteId =
        'pin_${DateTime.now().millisecondsSinceEpoch}_${_noteIdSeq}_${(widget.nx * 100).round()}';
    unawaited(HapticsService.instance.trigger(HapticCue.sparkleCharge));
    try {
      await widget.store.upsertPinNote(
        noteId: noteId,
        photoId: widget.photoId,
        normalizedX: widget.nx,
        normalizedY: widget.ny,
        text: clipped,
        colorTag: _selectedTag,
      );
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop();
      }
      if (widget.hostContext.mounted) {
        GlassToast.show(
          widget.hostContext,
          '微光批注已落点保存',
          theme: activeTheme,
          icon: Icons.auto_awesome_outlined,
        );
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '批注包含受限字符或暂不可保存，请修改后重试',
          theme: activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeTheme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
    final glowOptions = widget.glowOptionsBuilder(activeTheme);
    final currentLen = PhotoPinNotesOverlay.sanitizeNoteText(
      _textCtrl.text,
    ).characters.length;
    return SingleChildScrollView(
      child: KeyboardAwareSheetWrapper(
        theme: activeTheme,
        maxLength: PhotoPinNotesOverlay.maxNoteLength,
        currentLength: currentLen,
        counterHint: '已锁定当前位置',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              key: const Key('pin_note_text_field'),
              controller: _textCtrl,
              maxLength: PhotoPinNotesOverlay.maxNoteLength,
              autofocus: true,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(activeTheme),
              onChanged: (_) => setState(() {}),
              style: ThemeTypography.bodyStyle(color: activeTheme.textPrimary),
              decoration: InputDecoration(
                counterText: '',
                hintText: '比如：你偷笑被抓拍啦',
                filled: true,
                fillColor: activeTheme.surfaceSecondary.withValues(alpha: 0.48),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.accent,
                    width: 1.0,
                  ),
                ),
                disabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: activeTheme.cardBorderColor,
                    width: 0.6,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: glowOptions.map((opt) {
                final selected = opt.tag == _selectedTag;
                return Semantics(
                  button: true,
                  selected: selected,
                  label: '批注微光颜色：${opt.label}',
                  child: SpringPressable(
                    onTap: _submitting
                        ? null
                        : () => setState(() => _selectedTag = opt.tag),
                    borderRadius: 999,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: 44,
                        minHeight: 44,
                      ),
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: selected
                                ? opt.color.withValues(alpha: 0.18)
                                : activeTheme.surfaceSecondary.withValues(
                                    alpha: 0.45,
                                  ),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: selected
                                  ? opt.color
                                  : activeTheme.cardBorderColor,
                              width: selected ? 1.0 : 0.6,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: opt.color,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                opt.label,
                                style: ThemeTypography.editorialCaptionStyle(
                                  color: activeTheme.textPrimary,
                                  fontSize: 11.8,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(growable: false),
            ),
            const SizedBox(height: 14),
            Semantics(
              button: true,
              enabled: !_submitting,
              label: '贴上微光批注',
              child: SpringPressable(
                key: const Key('pin_note_submit_btn'),
                onTap: _submitting ? null : () => _submit(activeTheme),
                borderRadius: 14,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 46),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: activeTheme.controlActiveBg.withValues(
                      alpha: _submitting ? 0.55 : 1.0,
                    ),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    _submitting ? '正在保存…' : '贴上微光批注',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.bodyStyle(
                      color: activeTheme.controlActiveFg,
                      fontSize: 14,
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
}
