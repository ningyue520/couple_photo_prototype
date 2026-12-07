import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../config/test_lab_flags.dart';
import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_library_bridge.dart';
import '../services/sync/couple_space_store.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../widgets/app_responsive_stage.dart';
import '../widgets/couple_postcard_exchange_panel.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/time_capsule_editor_sheet.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';

/// 打开「火漆时光胶囊信 · 主珍藏馆」独立二级页（双 Tab：待启封 / 已启封珍藏）。
Future<void> openTimeCapsulesPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required RitualsStore ritualsStore,
  MemoryInteractionStore? interactionStore,
  int initialTabIndex = 0,
  String? highlightCapsuleId,
  WaxEnvelopeService? envelopeService,
  CoupleSpaceStore? coupleSpaceStore,
  CoupleLibraryBridge? coupleLibraryBridge,
}) {
  V3HapticsBridge.trigger('light_tap');
  return Navigator.of(context).push<void>(
    GalleryPageRoute<void>(
      builder: (_) => TimeCapsulesPage(
        theme: theme,
        libraryStore: libraryStore,
        ritualsStore: ritualsStore,
        interactionStore: interactionStore,
        initialTabIndex: initialTabIndex,
        highlightCapsuleId: highlightCapsuleId,
        envelopeService: envelopeService,
        coupleSpaceStore: coupleSpaceStore,
        coupleLibraryBridge: coupleLibraryBridge,
      ),
    ),
  );
}

class TimeCapsulesPage extends StatefulWidget {
  const TimeCapsulesPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.ritualsStore,
    this.interactionStore,
    this.initialTabIndex = 0,
    this.highlightCapsuleId,
    this.envelopeService,
    this.clock,
    this.coupleSpaceStore,
    this.coupleLibraryBridge,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final RitualsStore ritualsStore;
  final MemoryInteractionStore? interactionStore;
  final int initialTabIndex;
  final String? highlightCapsuleId;
  final WaxEnvelopeService? envelopeService;
  final DateTime Function()? clock;

  /// V11.0 可选双人实时共管仓库（已配对时嵌入远端投递未拆封火漆胶囊状态卡；单人态 0 变化）。
  final CoupleSpaceStore? coupleSpaceStore;

  /// V11.2 可选双人数据总线（用于破蜡瞬间端到端解密伴侣胶囊并同步启封回执）。
  final CoupleLibraryBridge? coupleLibraryBridge;

  @override
  State<TimeCapsulesPage> createState() => _TimeCapsulesPageState();
}

void _safePopCapsuleRoute<T>(BuildContext ctx, [T? result]) {
  if (!ctx.mounted) return;
  if (ModalRoute.of(ctx)?.isCurrent == true) {
    Navigator.of(ctx).pop<T>(result);
  }
}

class _TimeCapsulesPageState extends State<TimeCapsulesPage> {
  static const String _sealedCapsuleV2Prefix = 'v2_enc:';
  static final Set<String> _deletedRemoteCapsuleIds = <String>{};

  late int _tabIndex; // 0 = 待启封, 1 = 已启封珍藏
  late Listenable _mergedListenable;
  Timer? _countdownTicker;
  Duration? _activeTickerInterval;
  bool _openingCapsule = false;

  DateTime get _now => (widget.clock ?? DateTime.now)();
  WaxEnvelopeService get _envelopeService =>
      widget.envelopeService ?? WaxEnvelopeService.instance;

  AdaptivePhotoTheme get _activeTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  Listenable _buildMergedListenable() => Listenable.merge(<Listenable>[
    widget.ritualsStore,
    widget.libraryStore,
    ?widget.coupleSpaceStore,
  ]);

  @override
  void initState() {
    super.initState();
    _tabIndex = widget.initialTabIndex == 1 ? 1 : 0;
    _mergedListenable = _buildMergedListenable();
    widget.ritualsStore.addListener(_syncCountdownTicker);
    widget.coupleSpaceStore?.addListener(_syncCountdownTicker);
    if (!widget.ritualsStore.isLoaded) {
      unawaited(widget.ritualsStore.load().catchError((Object _) {}));
    }
    _syncCountdownTicker();
    if (widget.highlightCapsuleId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final target = widget.ritualsStore.timeCapsuleById(
          widget.highlightCapsuleId!,
        );
        if (target != null && target.isOpened) {
          setState(() => _tabIndex = 1);
          unawaited(_openLetterForReading(target, isReplay: false));
        } else if (target != null && target.isDueAt(_now)) {
          unawaited(_openDueCapsule(target));
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant TimeCapsulesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore)) {
      oldWidget.ritualsStore.removeListener(_syncCountdownTicker);
      widget.ritualsStore.addListener(_syncCountdownTicker);
    }
    if (!identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      oldWidget.coupleSpaceStore?.removeListener(_syncCountdownTicker);
      widget.coupleSpaceStore?.addListener(_syncCountdownTicker);
    }
    if (!identical(oldWidget.ritualsStore, widget.ritualsStore) ||
        !identical(oldWidget.libraryStore, widget.libraryStore) ||
        !identical(oldWidget.coupleSpaceStore, widget.coupleSpaceStore)) {
      _mergedListenable = _buildMergedListenable();
      _syncCountdownTicker();
    }
  }

  @override
  void dispose() {
    widget.ritualsStore.removeListener(_syncCountdownTicker);
    widget.coupleSpaceStore?.removeListener(_syncCountdownTicker);
    _countdownTicker?.cancel();
    _countdownTicker = null;
    _activeTickerInterval = null;
    super.dispose();
  }

  /// 仅当存在 24 小时内未到期胶囊（含本地与远端伴侣投递）时开启轻量自动刷新定时器。
  void _syncCountdownTicker() {
    if (!mounted) return;
    final now = _now;
    Duration? shortest;
    final sealedLocal = widget.ritualsStore.sealedTimeCapsules;
    for (final c in sealedLocal) {
      final rem = c.remainingDurationAt(now);
      if (rem > Duration.zero && rem < const Duration(hours: 24)) {
        if (shortest == null || rem < shortest) {
          shortest = rem;
        }
      }
    }
    final localIds = <String>{
      ...sealedLocal.map((c) => c.id),
      ...widget.ritualsStore.openedTimeCapsules.map((c) => c.id),
    };
    final remoteSealed = _dedupedRemoteCapsules(
      opened: false,
      localIds: localIds,
    );
    final int nowMs = now.millisecondsSinceEpoch;
    for (final rc in remoteSealed) {
      if (rc.unlockAtMs > nowMs) {
        final rem = Duration(milliseconds: rc.unlockAtMs - nowMs);
        if (rem > Duration.zero && rem < const Duration(hours: 24)) {
          if (shortest == null || rem < shortest) {
            shortest = rem;
          }
        }
      }
    }
    final Duration? desiredInterval = shortest == null
        ? null
        : (shortest < const Duration(minutes: 2)
              ? const Duration(seconds: 1)
              : const Duration(seconds: 15));

    if (desiredInterval == _activeTickerInterval) return;
    _countdownTicker?.cancel();
    _countdownTicker = null;
    _activeTickerInterval = desiredInterval;
    if (desiredInterval != null) {
      _countdownTicker = Timer.periodic(desiredInterval, (_) {
        if (!mounted) return;
        setState(() {});
        _syncCountdownTicker();
      });
    }
  }

  bool get _isCouplePaired => widget.coupleSpaceStore?.isPaired == true;
  String? get _pairedSelfName => widget.coupleSpaceStore?.space.me?.displayName;
  String? get _pairedPartnerName =>
      widget.coupleSpaceStore?.space.partner?.displayName;

  List<RemoteTimeCapsuleNotice> _dedupedRemoteCapsules({
    required bool opened,
    required Set<String> localIds,
  }) {
    final coupleStore = widget.coupleSpaceStore;
    if (coupleStore == null || !coupleStore.isPaired) {
      return const <RemoteTimeCapsuleNotice>[];
    }
    final list = coupleStore.mergeEngine.capsules.values
        .where((c) {
          final cleanId = c.capsuleId.trim();
          return c.isOpened == opened &&
              !localIds.contains(cleanId) &&
              !_deletedRemoteCapsuleIds.contains(cleanId);
        })
        .toList();
    list.sort((a, b) => b.createdAtMs.compareTo(a.createdAtMs));
    return list;
  }

  Future<Map<String, Object?>?> _decodeSealedPayloadMap({
    required String capsuleId,
    required String rawSealed,
  }) async {
    final trimmed = rawSealed.trim();
    if (trimmed.isEmpty) return null;
    try {
      if (trimmed.startsWith(_sealedCapsuleV2Prefix)) {
        final coupleStore = widget.coupleSpaceStore;
        if (coupleStore == null) return null;
        final b64 = trimmed.substring(_sealedCapsuleV2Prefix.length);
        final encrypted = Uint8List.fromList(
          base64Url.decode(base64Url.normalize(b64)),
        );
        final plain = await coupleStore.decryptMediaBlob(
          blobHash: 'capsule:$capsuleId',
          encryptedBytes: encrypted,
        );
        if (plain == null || plain.isEmpty) return null;
        final parsed = jsonDecode(utf8.decode(plain));
        if (parsed is Map) {
          return parsed.map((k, v) => MapEntry(k.toString(), v));
        }
        return null;
      }
      final normalized = base64Url.normalize(trimmed);
      final decodedText = utf8.decode(base64Url.decode(normalized));
      final parsed = jsonDecode(decodedText);
      if (parsed is Map) {
        return parsed.map((k, v) => MapEntry(k.toString(), v));
      }
    } catch (_) {
      try {
        final decodedText = utf8.decode(base64.decode(trimmed));
        if (decodedText.trim().isNotEmpty && !decodedText.contains('\u0000')) {
          return <String, Object?>{'body': decodedText.trim()};
        }
      } catch (_) {}
    }
    return null;
  }

  Future<TimeCapsuleEntry> _materializeRemoteCapsuleAsync(
    RemoteTimeCapsuleNotice rc, {
    required bool opened,
  }) async {
    final existingLocal = widget.ritualsStore.timeCapsuleById(rc.capsuleId);
    if (existingLocal != null) {
      if (opened && !existingLocal.isOpened) {
        return existingLocal.copyWith(
          status: TimeCapsuleStatus.opened,
          openedAtMs: rc.openedAtMs ?? _now.millisecondsSinceEpoch,
        );
      }
      return existingLocal;
    }

    final coupleStore = widget.coupleSpaceStore;
    final bool isFromPartner =
        coupleStore == null || rc.senderMemberId != coupleStore.myMemberId;
    var body = '';
    var senderLabel = isFromPartner
        ? (coupleStore?.space.findMember(rc.senderMemberId)?.displayName ??
              _pairedPartnerName ??
              'Ta')
        : (_pairedSelfName ?? widget.libraryStore.soloDisplayName());
    var sealStyle = WaxSealStyle.crimsonSea;
    String? linkedAnniversaryTitle;

    final parsed = await _decodeSealedPayloadMap(
      capsuleId: rc.capsuleId,
      rawSealed: rc.sealedCiphertextB64,
    );
    if (parsed != null) {
      body = (parsed['body'] as String?)?.trim() ?? '';
      final fromLabel = (parsed['senderLabel'] as String?)?.trim() ?? '';
      if (fromLabel.isNotEmpty) {
        senderLabel = fromLabel;
      }
      final rawStyle = parsed['sealStyle']?.toString();
      if (rawStyle != null && rawStyle.trim().isNotEmpty) {
        sealStyle = WaxSealStyle.fromStorage(rawStyle);
      }
      final rawAnniv = parsed['linkedAnniversaryTitle']?.toString().trim();
      if (rawAnniv != null && rawAnniv.isNotEmpty) {
        linkedAnniversaryTitle = rawAnniv;
      }
    }

    return TimeCapsuleEntry(
      id: rc.capsuleId,
      title: rc.title.trim().isNotEmpty ? rc.title.trim() : '火漆时光胶囊信',
      body: body.isNotEmpty
          ? body
          : '这是一封跨越时光寄来的火漆胶囊信，愿此刻的温柔与你长伴。',
      senderLabel: senderLabel,
      sealStyle: sealStyle,
      createdAtMs: rc.createdAtMs > 0
          ? rc.createdAtMs
          : _now.millisecondsSinceEpoch,
      unlockAtMs: rc.unlockAtMs > 0
          ? rc.unlockAtMs
          : _now.millisecondsSinceEpoch,
      status: opened ? TimeCapsuleStatus.opened : TimeCapsuleStatus.sealed,
      openedAtMs: opened ? (rc.openedAtMs ?? _now.millisecondsSinceEpoch) : null,
      isFromPartner: isFromPartner,
      linkedAnniversaryTitle: linkedAnniversaryTitle,
    );
  }

  Future<void> _openRemoteCapsuleExperience(
    RemoteTimeCapsuleNotice rc, {
    required bool isJustOpened,
  }) async {
    if (_openingCapsule || !mounted) return;
    final now = _now;
    if (isJustOpened && !rc.isOpened && !rc.canOpenAt(now.millisecondsSinceEpoch)) {
      GlassToast.show(
        context,
        '尚未到达约定解封时间，再耐心等等这份惊喜吧',
        theme: _activeTheme,
        icon: Icons.hourglass_bottom_rounded,
      );
      return;
    }
    _openingCapsule = true;
    try {
      TimeCapsuleEntry? openedEntry;
      final bridge = widget.coupleLibraryBridge;
      final existingLocal = widget.ritualsStore.timeCapsuleById(rc.capsuleId);
      if (bridge != null && existingLocal != null) {
        openedEntry = await bridge.openPartnerTimeCapsuleAndSync(
          rc.capsuleId,
          early: false,
          now: now,
        );
      }
      if (openedEntry == null) {
        var entry = await _materializeRemoteCapsuleAsync(rc, opened: true);
        if (!mounted) return;
        if (widget.ritualsStore.timeCapsuleById(entry.id) == null) {
          entry = await widget.ritualsStore.importPartnerCapsule(
            entry.copyWith(
              status: TimeCapsuleStatus.sealed,
              clearOpenedAt: true,
            ),
            libraryStore: widget.libraryStore,
          );
        }
        openedEntry =
            await widget.ritualsStore.openTimeCapsule(
              entry.id,
              early: false,
              now: now,
              libraryStore: widget.libraryStore,
              resolvedBody: entry.body,
            ) ??
            entry.copyWith(
              status: TimeCapsuleStatus.opened,
              openedAtMs: rc.openedAtMs ?? now.millisecondsSinceEpoch,
            );
        final coupleStore = widget.coupleSpaceStore;
        if (coupleStore != null && coupleStore.isPaired && !rc.isOpened) {
          try {
            await coupleStore.openRemoteTimeCapsule(rc.capsuleId);
          } catch (_) {}
        }
      }
      if (!mounted) return;
      await showTimeCapsuleRevealExperience(
        context,
        theme: _activeTheme,
        capsule: openedEntry,
        libraryStore: widget.libraryStore,
        ritualsStore: widget.ritualsStore,
        isReplay: false,
        skipEnvelopeToLetter: !isJustOpened,
        openedAtOverride: now,
        isPaired: _isCouplePaired,
        pairedSelfName: _pairedSelfName,
        pairedPartnerName: _pairedPartnerName,
      );
      if (isJustOpened && mounted) {
        setState(() => _tabIndex = 1);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '启封远端火漆信时遇到问题，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _openingCapsule = false;
    }
  }

  Future<void> _composeNewCapsule() async {
    final theme = _activeTheme;
    final created = await showTimeCapsuleEditorSheet(
      context,
      theme: theme,
      libraryStore: widget.libraryStore,
      ritualsStore: widget.ritualsStore,
      envelopeService: _envelopeService,
      isPaired: _isCouplePaired,
      partnerName: _pairedPartnerName,
    );
    if (!mounted || created == null) return;
    _deletedRemoteCapsuleIds.remove(created.id.trim());
    final coupleStore = widget.coupleSpaceStore;
    bool deliveredToPartner = false;
    bool deliveryFailed = false;
    if (coupleStore != null && coupleStore.isPaired) {
      try {
        final plainBytes = Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'title': created.title,
              'body': created.body,
              'senderLabel': created.senderLabel,
              'sealStyle': created.sealStyle.storageKey,
              if (created.linkedAnniversaryTitle != null &&
                  created.linkedAnniversaryTitle!.trim().isNotEmpty)
                'linkedAnniversaryTitle':
                    created.linkedAnniversaryTitle!.trim(),
            }),
          ),
        );
        final encrypted = await coupleStore.encryptMediaBlob(
          blobHash: 'capsule:${created.id}',
          plainBytes: plainBytes,
        );
        if (encrypted != null && encrypted.length >= 28) {
          final sealedPayload =
              '$_sealedCapsuleV2Prefix${base64UrlEncode(encrypted)}';
          await coupleStore.deliverRemoteTimeCapsule(
            capsuleId: created.id,
            title: created.title,
            unlockAtMs: created.unlockAtMs,
            sealedCiphertextB64: sealedPayload,
          );
          deliveredToPartner = true;
        } else {
          deliveryFailed = true;
        }
      } catch (_) {
        deliveryFailed = true;
      }
    }
    if (!mounted) return;
    setState(() => _tabIndex = 0);
    GlassToast.show(
      context,
      deliveryFailed
          ? '已本地火漆封存《${created.title}》，远端加密投递暂未完成'
          : (deliveredToPartner
                ? '已用「${created.sealStyle.label}」火漆封存《${created.title}》并加密投递给伴侣'
                : '已用「${created.sealStyle.label}」火漆封存《${created.title}》'),
      theme: _activeTheme,
      icon: deliveryFailed
          ? Icons.cloud_off_rounded
          : Icons.auto_awesome_rounded,
    );
  }

  Future<TimeCapsuleEntry?> _openLocalCapsuleAndSync(
    TimeCapsuleEntry capsule, {
    required bool early,
    required DateTime now,
  }) async {
    final bridge = widget.coupleLibraryBridge;
    if (bridge != null && capsule.hasSealedCiphertext) {
      try {
        final synced = await bridge.openPartnerTimeCapsuleAndSync(
          capsule.id,
          early: early,
          now: now,
        );
        if (synced != null) return synced;
      } catch (_) {}
    }

    String? resolvedBody;
    if (capsule.hasSealedCiphertext) {
      final parsed = await _decodeSealedPayloadMap(
        capsuleId: capsule.id,
        rawSealed: capsule.sealedCiphertextB64!,
      );
      resolvedBody = (parsed?['body'] as String?)?.trim();
    }

    final updated = await widget.ritualsStore.openTimeCapsule(
      capsule.id,
      early: early,
      now: now,
      libraryStore: widget.libraryStore,
      resolvedBody: resolvedBody,
    );

    final coupleStore = widget.coupleSpaceStore;
    if (updated != null && coupleStore != null && coupleStore.isPaired) {
      try {
        if (coupleStore.mergeEngine.capsules.containsKey(capsule.id)) {
          await coupleStore.openRemoteTimeCapsule(capsule.id);
        }
      } catch (_) {}
    }
    return updated;
  }

  Future<void> _openDueCapsule(TimeCapsuleEntry capsule) async {
    if (_openingCapsule || !mounted) return;
    _openingCapsule = true;
    try {
      final now = _now;
      TimeCapsuleEntry displayCapsule = capsule;
      if (capsule.hasSealedCiphertext) {
        final parsed = await _decodeSealedPayloadMap(
          capsuleId: capsule.id,
          rawSealed: capsule.sealedCiphertextB64!,
        );
        final decodedBody = (parsed?['body'] as String?)?.trim();
        if (decodedBody != null && decodedBody.isNotEmpty) {
          displayCapsule = capsule.copyWith(body: decodedBody);
        }
      }
      if (!mounted) return;
      var markedOpened = false;
      final opened = await showTimeCapsuleRevealExperience(
        context,
        theme: _activeTheme,
        capsule: displayCapsule,
        libraryStore: widget.libraryStore,
        ritualsStore: widget.ritualsStore,
        isReplay: false,
        openedAtOverride: now,
        isPaired: _isCouplePaired,
        pairedSelfName: _pairedSelfName,
        pairedPartnerName: _pairedPartnerName,
        onOpened: () {
          if (!markedOpened) {
            markedOpened = true;
            unawaited(
              _openLocalCapsuleAndSync(capsule, early: false, now: now),
            );
          }
        },
      );
      if (!mounted) return;
      if (opened && !markedOpened) {
        await _openLocalCapsuleAndSync(capsule, early: false, now: now);
      }
      if (opened && mounted) {
        setState(() => _tabIndex = 1);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '启封时光胶囊失败，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _openingCapsule = false;
    }
  }

  Future<void> _confirmAndOpenEarly(TimeCapsuleEntry capsule) async {
    if (_openingCapsule || !mounted) return;
    V3HapticsBridge.trigger('light_tap');
    final theme = _activeTheme;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dCtx) {
        final Size dSize = MediaQuery.sizeOf(dCtx);
        final bool tightDialog = dSize.width < 360 || dSize.height < 520;
        return AlertDialog(
          key: const Key('capsule_early_open_confirm_dialog'),
          scrollable: true,
          insetPadding: tightDialog
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
              : const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          backgroundColor: theme.paperFrameBg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(
              color: theme.cardBorderColor,
              width: theme.cardBorderWidth,
            ),
          ),
          title: Row(
            children: <Widget>[
              Icon(
                Icons.warning_amber_rounded,
                size: 19,
                color: theme.dangerColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '确认紧急提前启封？',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            '《${capsule.title}》距离原定解封时间还剩（${capsule.countdownLabelAt(_now)}）。\n\n提前破蜡后无法重新封存，信纸将永久刻录「提前启封印记」并移入已启封珍藏馆。',
            style: AppTheme.bodyStyle.copyWith(
              color: theme.textPrimary,
              fontSize: 13.5,
              height: 1.55,
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => _safePopCapsuleRoute(dCtx, false),
              child: Text(
                '再等等',
                style: TextStyle(color: theme.textSecondary),
              ),
            ),
            TextButton(
              key: const Key('capsule_early_open_confirm_btn'),
              onPressed: () => _safePopCapsuleRoute(dCtx, true),
              child: Text(
                '确认提前启封',
                style: TextStyle(
                  color: theme.dangerColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (!mounted || confirmed != true) return;

    _openingCapsule = true;
    try {
      final updated = await _openLocalCapsuleAndSync(
        capsule,
        early: true,
        now: _now,
      );
      if (!mounted || updated == null) return;
      await showTimeCapsuleRevealExperience(
        context,
        theme: _activeTheme,
        capsule: updated,
        libraryStore: widget.libraryStore,
        ritualsStore: widget.ritualsStore,
        isReplay: false,
        isPaired: _isCouplePaired,
        pairedSelfName: _pairedSelfName,
        pairedPartnerName: _pairedPartnerName,
      );
      if (mounted) {
        setState(() => _tabIndex = 1);
      }
    } catch (_) {
      if (mounted) {
        GlassToast.show(
          context,
          '提前启封失败，请稍后重试',
          theme: _activeTheme,
          icon: Icons.error_outline_rounded,
        );
      }
    } finally {
      _openingCapsule = false;
    }
  }

  Future<void> _openLetterForReading(
    TimeCapsuleEntry capsule, {
    required bool isReplay,
  }) async {
    await showTimeCapsuleRevealExperience(
      context,
      theme: _activeTheme,
      capsule: capsule,
      libraryStore: widget.libraryStore,
      ritualsStore: widget.ritualsStore,
      isReplay: isReplay,
      skipEnvelopeToLetter: !isReplay,
      isPaired: _isCouplePaired,
      pairedSelfName: _pairedSelfName,
      pairedPartnerName: _pairedPartnerName,
    );
  }

  Future<void> _sendCapsuleToPartner(TimeCapsuleEntry capsule) async {
    V3HapticsBridge.trigger('light_tap');
    final theme = _activeTheme;
    final mode = await showDialog<({WaxEnvelopeDeliveryMode mode, String pass})>(
      context: context,
      builder: (_) => _SendCapsulePartnerDialog(theme: theme),
    );
    if (!mounted || mode == null) return;

    final result = await _envelopeService.exportTimeCapsule(
      capsulePayloadJson: jsonEncode(capsule.toJson()),
      photoPaths: capsule.attachedPhotoPaths,
      voiceNote: capsule.voiceNote,
      greeting:
          '一封封存至 ${TimeCapsuleEntry.formatDotDate(capsule.unlockAtMs)} 的时光胶囊信',
      senderLabel: capsule.senderLabel.isNotEmpty
          ? capsule.senderLabel
          : CoupleLabelParser.displayLabelForMode(
              widget.libraryStore.coupleLabel,
              isPaired: _isCouplePaired,
              selfNameOverride: _pairedSelfName,
              partnerNameOverride: _pairedPartnerName,
              soloFallback: widget.libraryStore.soloDisplayName(),
            ),
      themeId: widget.libraryStore.effectiveGalleryTheme().storageValue,
      unlockAtMs: capsule.unlockAtMs,
      sealStyle: capsule.sealStyle.storageKey,
      passphrase: mode.pass.isEmpty ? null : mode.pass,
      deliveryMode: mode.mode,
    );
    if (!mounted) return;
    if (result.isOk) {
      V3HapticsBridge.trigger('heart_bloom');
      GlassToast.show(
        context,
        mode.mode == WaxEnvelopeDeliveryMode.share
            ? '火漆时光胶囊已准备就绪，请发送给 TA'
            : '已保存时光胶囊火漆信文件',
        theme: _activeTheme,
        icon: Icons.check_circle_outline_rounded,
      );
    } else if (!result.isCancelled) {
      GlassToast.show(
        context,
        '导出时光胶囊失败，请稍后重试',
        theme: _activeTheme,
        icon: Icons.error_outline_rounded,
      );
    }
  }

  Future<void> _confirmDeleteCapsule(TimeCapsuleEntry capsule) async {
    final theme = _activeTheme;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) {
        final Size dSize = MediaQuery.sizeOf(dCtx);
        final bool tightDialog = dSize.width < 360 || dSize.height < 520;
        return AlertDialog(
          scrollable: true,
          insetPadding: tightDialog
              ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
              : const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
          backgroundColor: theme.paperFrameBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        title: Text(
          '删除这封时光胶囊信？',
          style: ThemeTypography.sectionHeadingStyle(
            color: theme.textPrimary,
            fontSize: 15.8,
            fontWeight: FontWeight.w600,
          ),
        ),
        content: Text(
          '删除《${capsule.title}》后无法恢复，但不会影响你公开相册中的原照片。',
          style: AppTheme.bodyStyle.copyWith(
            color: theme.textSecondary,
            fontSize: 13.2,
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => _safePopCapsuleRoute(dCtx, false),
            child: Text('取消', style: TextStyle(color: theme.textSecondary)),
          ),
          TextButton(
            onPressed: () => _safePopCapsuleRoute(dCtx, true),
            child: Text(
              '删除',
              style: TextStyle(
                color: theme.dangerColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      );
      },
    );
    if (!mounted || ok != true) return;
    // 先记录远端屏蔽墓碑，防止本地删除后下一帧远端胶囊回流复活。
    _deletedRemoteCapsuleIds.add(capsule.id.trim());
    await widget.ritualsStore.deleteTimeCapsule(
      capsule.id,
      libraryStore: widget.libraryStore,
      externalReferencedVoiceFileNames:
          widget.interactionStore?.allVoiceFileNames ?? const <String>{},
    );
    if (mounted) {
      _syncCountdownTicker();
      setState(() {});
      GlassToast.show(
        context,
        '已删除《${capsule.title}》',
        theme: _activeTheme,
        icon: Icons.delete_outline_rounded,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _mergedListenable,
      builder: (context, _) {
        final theme = _activeTheme;
        final windowSpec = AppWindowSpec.of(context);
        final mediaSize = MediaQuery.sizeOf(context);
        final bool isTabletLandscape = windowSpec.useLeftNavRail;
        final bool isTabletPortrait =
            windowSpec.isTabletDevice && !isTabletLandscape;
        final bool isPhoneLandscape = windowSpec.isPhoneLandscape;
        final bool compactHeight = windowSpec.isCompactHeight;
        final compact = mediaSize.width <= 345;
        final double hPad = windowSpec.horizontalPadding;
        final double leftRailOuterWidth = 268.0 + hPad + 8.0;
        final now = _now;
        final sealedList = widget.ritualsStore.sealedTimeCapsules;
        final openedList = widget.ritualsStore.openedTimeCapsules;
        final localIds = <String>{
          ...sealedList.map((c) => c.id),
          ...openedList.map((c) => c.id),
        };
        final remoteSealedOnly = _dedupedRemoteCapsules(
          opened: false,
          localIds: localIds,
        );
        final remoteOpenedOnly = _dedupedRemoteCapsules(
          opened: true,
          localIds: localIds,
        );
        final totalSealedCount = sealedList.length + remoteSealedOnly.length;
        final totalOpenedCount = openedList.length + remoteOpenedOnly.length;
        final dueCount =
            sealedList.where((c) => c.isDueAt(now)).length +
            remoteSealedOnly
                .where((c) => c.canOpenAt(now.millisecondsSinceEpoch))
                .length;
        final double stageOuterWidth = windowSpec.contentMaxWidth.isFinite
            ? math.min(mediaSize.width, windowSpec.contentMaxWidth)
            : mediaSize.width;
        final double rightAreaNetWidth = math.max(
          240.0,
          stageOuterWidth - leftRailOuterWidth - 8.0 - hPad,
        );
        // 3 列阈值提至净宽 >= 960dp，避免 1024~1120dp 平板强开 3 列挤压文字；手机横屏 2 列利用宽幅视口
        final int cardColumns = isTabletLandscape
            ? (rightAreaNetWidth >= 960.0 ? 3 : 2)
            : ((isTabletPortrait || isPhoneLandscape) ? 2 : 1);

        Widget buildSegmentBar() {
          return clampResponsiveTextScale(
            context: context,
            maxScale: 1.25,
            child: Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: theme.surfaceSecondary,
                border: Border.all(
                  color: theme.cardBorderColor,
                  width: theme.cardBorderWidth,
                ),
              ),
              child: Row(
                children: <Widget>[
                  _buildSegmentTab(
                    key: const Key('capsules_tab_sealed'),
                    index: 0,
                    label: '待启封 · $totalSealedCount',
                    theme: theme,
                  ),
                  _buildSegmentTab(
                    key: const Key('capsules_tab_opened'),
                    index: 1,
                    label: '已启封珍藏 · $totalOpenedCount',
                    theme: theme,
                  ),
                ],
              ),
            ),
          );
        }

        final Widget? inlineCompactHeaderSliver =
            (!isTabletLandscape && compactHeight)
            ? SliverPadding(
                padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 10),
                sliver: SliverToBoxAdapter(child: buildSegmentBar()),
              )
            : null;

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarBrightness: theme.isLight
                ? Brightness.light
                : Brightness.dark,
            statusBarIconBrightness: theme.statusBarIconBrightness,
            systemNavigationBarColor: theme.canvasBase,
            systemNavigationBarIconBrightness: theme.statusBarIconBrightness,
          ),
          child: Scaffold(
            key: const Key('time_capsules_page'),
            backgroundColor: theme.canvasBase,
            body: SafeArea(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // 顶栏：统一 AppResponsiveStage 对齐左右版心，消除三层阶梯错位
                  AppResponsiveStage(
                    spec: windowSpec,
                    horizontalPadding: hPad,
                    topPadding: compactHeight ? 2 : 6,
                    bottomPadding: compactHeight ? 2 : 6,
                    child: clampResponsiveTextScale(
                      context: context,
                      maxScale: 1.25,
                      child: Row(
                        children: <Widget>[
                          GalleryBackButton(
                            key: const Key('capsules_back_btn'),
                            theme: theme,
                            tooltip: '返回上一页',
                            onTap: () => _safePopCapsuleRoute(context),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  '时光胶囊信',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: ThemeTypography.sectionHeadingStyle(
                                    color: theme.textPrimary,
                                    fontSize: compactHeight ? 16 : 17.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (!compactHeight)
                                  Text(
                                    dueCount > 0
                                        ? '有 $dueCount 封火漆信已到期可启封'
                                        : '火漆封存 · 永久时光信笺陈列馆',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: ThemeTypography.metaStyle(
                                      color: dueCount > 0
                                          ? theme.accent
                                          : theme.textSecondary,
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 6),
                          Semantics(
                            button: true,
                            label: '写一封时光胶囊信',
                            child: SpringPressable(
                              key: const Key('capsules_compose_btn'),
                              onTap: _composeNewCapsule,
                              borderRadius: 999,
                              rippleColor: theme.accent,
                              child: ConstrainedBox(
                                constraints: BoxConstraints(
                                  minHeight: compactHeight ? 40 : 48,
                                ),
                                child: Center(
                                  widthFactor: 1.0,
                                  child: Container(
                                    padding: EdgeInsets.symmetric(
                                      horizontal: compact ? 10 : 12,
                                      vertical: 7,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: theme.controlActiveBg,
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: <Widget>[
                                        Icon(
                                          Icons.edit_outlined,
                                          size: 14,
                                          color: theme.controlActiveFg,
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '写一封',
                                          style: ThemeTypography.metaStyle(
                                            color: theme.controlActiveFg,
                                            fontSize: 11.8,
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
                      ),
                    ),
                  ),

                  // 双分段极简 Tab（平板横屏收进左轨；矮横屏随正文滚入 CustomScrollView 压缩双固定头；其余统一 AppResponsiveStage）
                  if (!isTabletLandscape && !compactHeight)
                    AppResponsiveStage(
                      spec: windowSpec,
                      horizontalPadding: hPad,
                      topPadding: 2,
                      bottomPadding: 12,
                      child: buildSegmentBar(),
                    ),

                  Expanded(
                    child: isTabletLandscape
                        ? AppResponsiveStage(
                            spec: windowSpec,
                            horizontalPadding: 0,
                            child: Row(
                              key: const Key('capsules_tablet_landscape_split'),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                SizedBox(
                                  width: leftRailOuterWidth,
                                  child: _buildTabletSideRail(
                                    theme: theme,
                                    hPad: hPad,
                                    sealedCount: totalSealedCount,
                                    openedCount: totalOpenedCount,
                                    dueCount: dueCount,
                                  ),
                                ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 8),
                                    child: KeyedSubtree(
                                      key: const Key('split_right_pane_top'),
                                      child: _tabIndex == 0
                                          ? _buildSealedTab(
                                              sealedList,
                                              remoteSealedOnly,
                                              now,
                                              theme,
                                              hPad,
                                              compact,
                                              columns: cardColumns,
                                              leftPadding: 8.0,
                                              topPadding: 0.0,
                                              compactHeight: compactHeight,
                                            )
                                          : _buildOpenedArchiveTab(
                                              openedList,
                                              remoteOpenedOnly,
                                              theme,
                                              hPad,
                                              compact,
                                              columns: cardColumns,
                                              leftPadding: 8.0,
                                              topPadding: 0.0,
                                              compactHeight: compactHeight,
                                            ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          )
                        : AppResponsiveStage(
                            spec: windowSpec,
                            horizontalPadding: 0,
                            child: KeyedSubtree(
                              key: isTabletPortrait
                                  ? const Key('capsules_tablet_portrait_stage')
                                  : null,
                              child: _tabIndex == 0
                                  ? _buildSealedTab(
                                      sealedList,
                                      remoteSealedOnly,
                                      now,
                                      theme,
                                      hPad,
                                      compact,
                                      columns: cardColumns,
                                      compactHeight: compactHeight,
                                      leadingSliver: inlineCompactHeaderSliver,
                                    )
                                  : _buildOpenedArchiveTab(
                                      openedList,
                                      remoteOpenedOnly,
                                      theme,
                                      hPad,
                                      compact,
                                      columns: cardColumns,
                                      compactHeight: compactHeight,
                                      leadingSliver: inlineCompactHeaderSliver,
                                    ),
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
  }

  Widget _buildSegmentTab({
    required Key key,
    required int index,
    required String label,
    required AdaptivePhotoTheme theme,
  }) {
    final active = _tabIndex == index;
    return Expanded(
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            setState(() => _tabIndex = index);
          },
          child: AnimatedContainer(
            duration: AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7.5),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(999),
              color: active ? theme.paperFrameBg : Colors.transparent,
            ),
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: active ? theme.textPrimary : theme.textSecondary,
                fontSize: 12.2,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
              ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTabletSideRail({
    required AdaptivePhotoTheme theme,
    required double hPad,
    required int sealedCount,
    required int openedCount,
    required int dueCount,
  }) {
    Widget navRow({
      required Key key,
      required int index,
      required IconData icon,
      required String title,
      required int count,
    }) {
      final bool active = _tabIndex == index;
      return Semantics(
        button: true,
        selected: active,
        label: '$title（$count）',
        child: GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            V3HapticsBridge.trigger('light_tap');
            setState(() => _tabIndex = index);
          },
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              color: active
                  ? theme.surfaceSecondary.withValues(
                      alpha: theme.isLight ? 0.85 : 0.92,
                    )
                  : Colors.transparent,
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  icon,
                  size: 16,
                  color: active ? theme.accent : theme.textSecondary,
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: active ? theme.textPrimary : theme.textSecondary,
                      fontSize: 13,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
                Text(
                  '$count',
                  style: ThemeTypography.monoMetaStyle(
                    color: active ? theme.accent : theme.textSecondary,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 8, 8, 20),
      child: Container(
        key: const Key('split_left_pane_top'),
        decoration: BoxDecoration(
          color: theme.cardSurfaceBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SingleChildScrollView(
            key: const PageStorageKey<String>('capsules_side_rail_scroll'),
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.surfaceSecondary.withValues(
                      alpha: theme.isLight ? 0.62 : 0.72,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        '时光信笺馆',
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        dueCount > 0
                            ? '$dueCount 封已到期可启封'
                            : '封存中 $sealedCount 封 · 珍藏 $openedCount 封',
                        style: ThemeTypography.bodyStyle(
                          color: theme.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                navRow(
                  key: const Key('capsules_tab_sealed'),
                  index: 0,
                  icon: Icons.mark_email_unread_outlined,
                  title: '待启封',
                  count: sealedCount,
                ),
                const SizedBox(height: 6),
                navRow(
                  key: const Key('capsules_tab_opened'),
                  index: 1,
                  icon: Icons.auto_stories_outlined,
                  title: '已启封珍藏',
                  count: openedCount,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildLazyMultiColumnSliver({
    required int itemCount,
    required int columns,
    required Widget Function(int index) itemBuilder,
  }) {
    if (columns <= 1) {
      return SliverList.builder(
        itemCount: itemCount,
        itemBuilder: (context, idx) => Padding(
          padding: EdgeInsets.only(bottom: idx == itemCount - 1 ? 0 : 10),
          child: itemBuilder(idx),
        ),
      );
    }
    final int rowCount = (itemCount + columns - 1) ~/ columns;
    return SliverList.builder(
      itemCount: rowCount,
      itemBuilder: (context, rowIdx) {
        final int base = rowIdx * columns;
        return Padding(
          padding: EdgeInsets.only(bottom: rowIdx == rowCount - 1 ? 0 : 12),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (int c = 0; c < columns; c++) ...<Widget>[
                  if (c > 0) const SizedBox(width: 12),
                  Expanded(
                    child: (base + c) < itemCount
                        ? itemBuilder(base + c)
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSealedTab(
    List<TimeCapsuleEntry> list,
    List<RemoteTimeCapsuleNotice> remoteCapsules,
    DateTime now,
    AdaptivePhotoTheme theme,
    double hPad,
    bool compact, {
    int columns = 1,
    double? leftPadding,
    double? topPadding,
    bool compactHeight = false,
    Widget? leadingSliver,
  }) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;

    if (list.isEmpty && remoteCapsules.isEmpty) {
      final Widget emptyBody = _buildEmptyState(
        theme: theme,
        icon: Icons.mark_email_unread_outlined,
        title: '还没有封存中的时光胶囊信',
        subtitle: '写一封信寄给明年的今天或下一个纪念日，让时光替你们保存这份心动',
        ctaLabel: '写下第一封时光胶囊信',
        onCta: _composeNewCapsule,
        compactHeight: compactHeight,
      );
      if (leadingSliver != null) {
        return CustomScrollView(
          key: const PageStorageKey<String>('capsules_sealed_scroll'),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: <Widget>[
            leadingSliver,
            SliverFillRemaining(hasScrollBody: false, child: emptyBody),
          ],
        );
      }
      return emptyBody;
    }

    Widget buildSealedCard(TimeCapsuleEntry c) {
      final isDue = c.isDueAt(now);
      final countdownText = c.countdownLabelAt(now);
      final style = c.sealStyle;
      return OpticalSurfaceCard(
        key: ValueKey<String>('capsule_sealed_card_${c.id}'),
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: theme.cardRadius,
        borderColor: isDue
            ? style.waxColor.withValues(alpha: 0.6)
            : theme.cardBorderColor,
        borderWidth: isDue ? 1.1 : theme.cardBorderWidth,
        padding: const EdgeInsets.all(15),
        compact: true,
        child: _buildSealedCardContent(
          c,
          isDue,
          countdownText,
          style,
          theme,
          compact,
        ),
      );
    }

    final int remoteCount = isCouplePaired ? remoteCapsules.length : 0;
    final double resolvedLeft = leftPadding ?? hPad;
    final double resolvedTop = topPadding ?? (columns > 1 ? 6 : 2);
    final int remoteCols = resolveAdaptiveGridColumns(
      maxColumns: columns,
      itemCount: remoteCount,
      minColumns: 1,
    );
    final int localCols = resolveAdaptiveGridColumns(
      maxColumns: columns,
      itemCount: list.length,
      minColumns: 1,
    );

    // 远端伴侣投递胶囊卡与本地封存胶囊卡严格分块渲染，彻底避免高度差异在同行内互相拉歪
    return CustomScrollView(
      key: const PageStorageKey<String>('capsules_sealed_scroll'),
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: <Widget>[
        ?leadingSliver,
        if (remoteCount > 0) ...<Widget>[
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              resolvedLeft + 2,
              resolvedTop,
              hPad + 2,
              8,
            ),
            sliver: SliverToBoxAdapter(
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '双人同步 · 待启封火漆信',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: theme.accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    '共 $remoteCount 封',
                    style: ThemeTypography.metaStyle(
                      color: theme.textSecondary,
                      fontSize: 11.2,
                    ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                  ),
                ],
              ),
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              resolvedLeft,
              0,
              hPad,
              list.isNotEmpty ? 14 : 28,
            ),
            sliver: _buildLazyMultiColumnSliver(
              itemCount: remoteCount,
              columns: remoteCols,
              itemBuilder: (idx) {
                final rc = remoteCapsules[idx];
                return RemoteTimeCapsuleDeliveryCard(
                  key: ValueKey<String>(
                    'capsule_remote_delivery_${rc.capsuleId}',
                  ),
                  store: coupleStore!,
                  theme: theme,
                  capsule: rc,
                  nowMsProvider: () => _now.millisecondsSinceEpoch,
                  onOpened: () => unawaited(
                    _openRemoteCapsuleExperience(rc, isJustOpened: true),
                  ),
                  onTapRead: () => unawaited(
                    _openRemoteCapsuleExperience(rc, isJustOpened: false),
                  ),
                );
              },
            ),
          ),
        ],
        if (list.isNotEmpty) ...<Widget>[
          if (remoteCount > 0)
            SliverPadding(
              padding: EdgeInsets.fromLTRB(resolvedLeft + 2, 0, hPad + 2, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '我的封存信笺',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '共 ${list.length} 封',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
            ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              resolvedLeft,
              remoteCount > 0 ? 0 : resolvedTop,
              hPad,
              28,
            ),
            sliver: _buildLazyMultiColumnSliver(
              itemCount: list.length,
              columns: localCols,
              itemBuilder: (idx) => buildSealedCard(list[idx]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildSealedCardContent(
    TimeCapsuleEntry c,
    bool isDue,
    String countdownText,
    WaxSealStyle style,
    AdaptivePhotoTheme theme,
    bool compact,
  ) {
    return Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  WaxSealMedallionWidget(style: style, size: 46),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: <Widget>[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: isDue
                                      ? style.waxColor.withValues(
                                          alpha: theme.isLight ? 0.14 : 0.28,
                                        )
                                      : theme.surfaceSecondary,
                                ),
                                child: Text(
                                  countdownText,
                                  key: ValueKey<String>(
                                    'capsule_countdown_${c.id}',
                                  ),
                                  style: ThemeTypography.metaStyle(
                                    color: isDue
                                        ? (theme.isLight
                                              ? style.waxShadow
                                              : style.emblemColor)
                                        : theme.textSecondary,
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w600,
                                  ).copyWith(
                                    fontFeatures:
                                        ThemeTypography.tabularFigures,
                                  ),
                                ),
                            ),
                            if (c.isFromPartner)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(999),
                                  color: theme.accent.withValues(alpha: 0.14),
                                ),
                                child: Text(
                                  '来自 TA',
                                  style: ThemeTypography.metaStyle(
                                    color: theme.accent,
                                    fontSize: 10.4,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 5),
                        Text(
                          c.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: AppTheme.albumTitleStyle.copyWith(
                            fontSize: compact ? 16 : 17.5,
                            color: theme.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '封存于 ${TimeCapsuleEntry.formatDotDate(c.createdAtMs)} · 解封 ${TimeCapsuleEntry.formatDotDateTime(c.unlockAtMs)}'
                          '${c.linkedAnniversaryTitle != null ? ' · ${c.linkedAnniversaryTitle}' : ''}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11,
                          ).copyWith(
                            fontFeatures: ThemeTypography.tabularFigures,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: <Widget>[
                  if (isDue)
                    SpringPressable(
                      key: ValueKey<String>('capsule_open_due_${c.id}'),
                      onTap: () => _openDueCapsule(c),
                      borderRadius: 999,
                      rippleColor: style.waxHighlight,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 7.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: style.waxColor,
                        ),
                        child: Text(
                          '立即破蜡启封',
                          style: ThemeTypography.metaStyle(
                            color: style.emblemColor,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                  else ...<Widget>[
                    if (kWithYouTestLabEnabled)
                      SpringPressable(
                        key: ValueKey<String>('capsule_test_make_due_${c.id}'),
                        onTap: () async {
                          V3HapticsBridge.trigger('light_tap');
                          await widget.ritualsStore.debugMakeCapsuleDueNow(
                            c.id,
                            now: _now,
                            libraryStore: widget.libraryStore,
                          );
                          if (!mounted) return;
                          GlassToast.show(
                            context,
                            '已模拟到期：可立即破蜡，或退回首页验证自动弹出',
                            theme: theme,
                            icon: Icons.science_outlined,
                          );
                        },
                        borderRadius: 999,
                        rippleColor: theme.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6.5,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: theme.accent.withValues(
                              alpha: theme.isLight ? 0.12 : 0.22,
                            ),
                            border: Border.all(
                              color: theme.accent.withValues(alpha: 0.45),
                              width: theme.cardBorderWidth,
                            ),
                          ),
                          child: Text(
                            '模拟到期',
                            style: ThemeTypography.metaStyle(
                              color: theme.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    SpringPressable(
                      key: ValueKey<String>('capsule_early_open_${c.id}'),
                      onTap: () => _confirmAndOpenEarly(c),
                      borderRadius: 999,
                      rippleColor: theme.dangerColor,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Text(
                          '紧急提前启封',
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: 11.2,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ],
                  SpringPressable(
                    key: ValueKey<String>('capsule_send_partner_${c.id}'),
                    onTap: () => _sendCapsuleToPartner(c),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 6.5,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: theme.cardSurfaceBg,
                        border: Border.all(
                          color: theme.cardBorderColor,
                          width: theme.cardBorderWidth,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.send_outlined,
                            size: 13,
                            color: theme.accent,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '寄给 TA',
                            style: ThemeTypography.metaStyle(
                              color: theme.textPrimary,
                              fontSize: 11.4,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Semantics(
                    button: true,
                    label: '删除时光胶囊《${c.title}》',
                    child: GestureDetector(
                      key: ValueKey<String>('capsule_delete_${c.id}'),
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _confirmDeleteCapsule(c),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          minWidth: 44,
                          minHeight: 44,
                        ),
                        child: Center(
                          widthFactor: 1.0,
                          heightFactor: 1.0,
                          child: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: theme.textSecondary.withValues(alpha: 0.72),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
  }

  /// 「已启封珍藏」：按年份排成「时光信笺陈列架」，支持随时重读、一键重播 4 阶开封动效、导出长信图。
  Widget _buildOpenedArchiveTab(
    List<TimeCapsuleEntry> list,
    List<RemoteTimeCapsuleNotice> remoteOpenedCapsules,
    AdaptivePhotoTheme theme,
    double hPad,
    bool compact, {
    int columns = 1,
    double? leftPadding,
    double? topPadding,
    bool compactHeight = false,
    Widget? leadingSliver,
  }) {
    final CoupleSpaceStore? coupleStore = widget.coupleSpaceStore;
    final bool isCouplePaired = coupleStore != null && coupleStore.isPaired;

    if (list.isEmpty && remoteOpenedCapsules.isEmpty) {
      final Widget emptyBody = _buildEmptyState(
        theme: theme,
        icon: Icons.auto_stories_outlined,
        title: '时光信笺陈列架还是空的',
        subtitle: '每一封亲手破蜡拆开的时光胶囊信，都会按年份永久珍藏在这里，随时重读或重播开封仪式',
        ctaLabel: '去封存一封新信',
        onCta: _composeNewCapsule,
        compactHeight: compactHeight,
      );
      if (leadingSliver != null) {
        return CustomScrollView(
          key: const PageStorageKey<String>('capsules_opened_scroll'),
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: <Widget>[
            leadingSliver,
            SliverFillRemaining(hasScrollBody: false, child: emptyBody),
          ],
        );
      }
      return emptyBody;
    }

    // 按启封年份降序分组
    final byYear = <int, List<TimeCapsuleEntry>>{};
    for (final c in list) {
      byYear.putIfAbsent(c.archiveYear, () => <TimeCapsuleEntry>[]).add(c);
    }
    final years = byYear.keys.toList(growable: false)
      ..sort((a, b) => b.compareTo(a));
    final bool hasRemoteSection =
        isCouplePaired && remoteOpenedCapsules.isNotEmpty;
    final double resolvedLeft = leftPadding ?? hPad;
    final double resolvedTop = topPadding ?? 2;

    return KeyedSubtree(
      key: const Key('capsules_archive_shelf_list'),
      child: CustomScrollView(
        key: const PageStorageKey<String>('capsules_opened_scroll'),
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        slivers: <Widget>[
          ?leadingSliver,
          if (hasRemoteSection) ...<Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(resolvedLeft + 2, resolvedTop, hPad + 2, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '双人同步 · 已启封火漆信',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Text(
                      '共 ${remoteOpenedCapsules.length} 封',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                resolvedLeft,
                0,
                hPad,
                years.isNotEmpty ? 14 : 28,
              ),
              sliver: _buildLazyMultiColumnSliver(
                itemCount: remoteOpenedCapsules.length,
                columns: columns,
                itemBuilder: (idx) {
                  final rc = remoteOpenedCapsules[idx];
                  return RemoteTimeCapsuleDeliveryCard(
                    key: ValueKey<String>(
                      'capsule_remote_opened_${rc.capsuleId}',
                    ),
                    store: coupleStore,
                    theme: theme,
                    capsule: rc,
                    nowMsProvider: () => _now.millisecondsSinceEpoch,
                    onTapRead: () => unawaited(
                      _openRemoteCapsuleExperience(rc, isJustOpened: false),
                    ),
                  );
                },
              ),
            ),
          ],
          for (int yearIdx = 0; yearIdx < years.length; yearIdx++) ...<Widget>[
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                resolvedLeft + 2,
                (yearIdx == 0 && !hasRemoteSection) ? resolvedTop : 14,
                hPad + 2,
                8,
              ),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '${years[yearIdx]} 年 · 时光信笺陈列架',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '共 ${byYear[years[yearIdx]]!.length} 封',
                      style: ThemeTypography.metaStyle(
                        color: theme.textSecondary,
                        fontSize: 11.2,
                      ).copyWith(fontFeatures: ThemeTypography.tabularFigures),
                    ),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                resolvedLeft,
                0,
                hPad,
                yearIdx == years.length - 1 ? 28 : 0,
              ),
              sliver: _buildLazyMultiColumnSliver(
                itemCount: byYear[years[yearIdx]]!.length,
                columns: columns,
                itemBuilder: (idx) => _buildOpenedShelfCard(
                  byYear[years[yearIdx]]![idx],
                  theme,
                  compact,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOpenedShelfCard(
    TimeCapsuleEntry c,
    AdaptivePhotoTheme theme,
    bool compact,
  ) {
    final style = c.sealStyle;
    final int fallbackMs = c.unlockAtMs > 0
        ? c.unlockAtMs
        : math.max(1, c.createdAtMs);
    final int openedMs =
        (c.openedAtMs != null && c.openedAtMs! > 0) ? c.openedAtMs! : fallbackMs;
    final daysSpanned = c.daysSpannedAt(
      DateTime.fromMillisecondsSinceEpoch(openedMs),
    );
    return SpringPressable(
      key: ValueKey<String>('capsule_opened_card_${c.id}'),
      onTap: () => _openLetterForReading(c, isReplay: false),
      borderRadius: theme.cardRadius,
      rippleColor: theme.accent,
      child: OpticalSurfaceCard(
        theme: theme,
        color: theme.paperFrameBg,
        borderRadius: theme.cardRadius,
        padding: const EdgeInsets.all(15),
        compact: true,
        child: Stack(
          children: <Widget>[
            Positioned(
              right: -2,
              top: -2,
              child: Opacity(
                opacity: 0.25,
                child: WaxSealMedallionWidget(
                  style: style,
                  size: 40,
                  brokenRemnant: true,
                ),
              ),
            ),
            Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(right: 44),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: <Widget>[
                          Text(
                            '封存于 ${TimeCapsuleEntry.formatDotDate(c.createdAtMs)} · 启封于 ${TimeCapsuleEntry.formatDotDate(openedMs)} · 跨越 $daysSpanned 天',
                            style: ThemeTypography.metaStyle(
                              color: theme.textSecondary,
                              fontSize: 10.6,
                            ).copyWith(
                              fontFeatures: ThemeTypography.tabularFigures,
                            ),
                          ),
                          if (c.isOpenedEarly)
                            Container(
                              key: ValueKey<String>(
                                'capsule_early_mark_${c.id}',
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6.5,
                                vertical: 1.5,
                              ),
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(999),
                                color: theme.accent.withValues(alpha: 0.14),
                              ),
                              child: Text(
                                '提前启封印记',
                                style: ThemeTypography.metaStyle(
                                  color: theme.accent,
                                  fontSize: 9.8,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(right: 44),
                      child: Text(
                        c.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTheme.albumTitleStyle.copyWith(
                          fontSize: compact ? 16.5 : 18,
                          color: theme.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      c.body.trim(),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTheme.bodyStyle.copyWith(
                        color: theme.textSecondary,
                        fontSize: 12.6,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 11),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    SpringPressable(
                      key: ValueKey<String>('capsule_reread_${c.id}'),
                      onTap: () => _openLetterForReading(c, isReplay: false),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.controlActiveBg,
                        ),
                        child: Text(
                          '重读信笺',
                          style: ThemeTypography.metaStyle(
                            color: theme.controlActiveFg,
                            fontSize: 11.4,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    SpringPressable(
                      key: ValueKey<String>('capsule_replay_${c.id}'),
                      onTap: () => _openLetterForReading(c, isReplay: true),
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: theme.cardBorderWidth,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.replay_rounded,
                              size: 13,
                              color: theme.accent,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '重播开封动效',
                              style: ThemeTypography.metaStyle(
                                color: theme.textPrimary,
                                fontSize: 11.4,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (c.attachedPhotoPaths.isNotEmpty)
                      Text(
                        '附 ${c.attachedPhotoPaths.length} 张相纸',
                        style: ThemeTypography.metaStyle(
                          color: theme.textSecondary,
                          fontSize: 10.8,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmptyState({
    required AdaptivePhotoTheme theme,
    required IconData icon,
    required String title,
    required String subtitle,
    required String ctaLabel,
    required VoidCallback onCta,
    bool compactHeight = false,
  }) {
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.symmetric(
          horizontal: 24,
          vertical: compactHeight ? 12 : 24,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: OpticalSurfaceCard(
            theme: theme,
            color: theme.paperFrameBg,
            borderRadius: theme.cardRadius,
            compact: true,
            padding: EdgeInsets.symmetric(
              horizontal: 22,
              vertical: compactHeight ? 18 : 26,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 58,
                  height: 58,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: <Color>[
                        theme.accent.withValues(
                          alpha: theme.isLight ? 0.18 : 0.26,
                        ),
                        theme.accent.withValues(alpha: 0.03),
                      ],
                    ),
                    border: Border.all(
                      color: theme.accent.withValues(alpha: 0.24),
                      width: 0.7,
                    ),
                  ),
                  child: Icon(icon, size: 26, color: theme.accent),
                ),
                SizedBox(height: compactHeight ? 10 : 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: theme.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  textAlign: TextAlign.center,
                  style: AppTheme.bodyStyle.copyWith(
                    color: theme.textSecondary,
                    fontSize: 12.5,
                    height: 1.5,
                  ),
                ),
                SizedBox(height: compactHeight ? 12 : 16),
                SpringPressable(
                  onTap: onCta,
                  borderRadius: 999,
                  rippleColor: theme.accent,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 18,
                      vertical: 9.5,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(999),
                      color: theme.controlActiveBg,
                    ),
                    child: Text(
                      ctaLabel,
                      style: ThemeTypography.metaStyle(
                        color: theme.controlActiveFg,
                        fontSize: 12.4,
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
}

class _SendCapsulePartnerDialog extends StatefulWidget {
  const _SendCapsulePartnerDialog({required this.theme});

  final AdaptivePhotoTheme theme;

  @override
  State<_SendCapsulePartnerDialog> createState() =>
      _SendCapsulePartnerDialogState();
}

class _SendCapsulePartnerDialogState extends State<_SendCapsulePartnerDialog> {
  late final TextEditingController _passCtrl;

  @override
  void initState() {
    super.initState();
    _passCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _passCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.theme;
    final Size dSize = MediaQuery.sizeOf(context);
    final bool tightDialog = dSize.width < 360 || dSize.height < 520;
    return AlertDialog(
      key: const Key('capsule_send_partner_dialog'),
      scrollable: true,
      insetPadding: tightDialog
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 12)
          : const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
      backgroundColor: theme.paperFrameBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(
          color: theme.cardBorderColor,
          width: theme.cardBorderWidth,
        ),
      ),
      title: Text(
        '寄出火漆时光胶囊',
        style: ThemeTypography.sectionHeadingStyle(
          color: theme.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              '生成专属加密火漆信包寄给 TA，对方导入后同样保持火漆锁定，静待解封日。',
              style: AppTheme.bodyStyle.copyWith(
                color: theme.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _passCtrl,
              maxLength: 16,
              cursorColor: theme.accent,
              style: TextStyle(color: theme.textPrimary, fontSize: 13.5),
              decoration: InputDecoration(
                isDense: true,
                counterText: '',
                labelText: '6 位拆信口令（选填）',
                labelStyle: TextStyle(color: theme.textSecondary),
                hintText: '留空则明文封缄',
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => _safePopCapsuleRoute(context),
          child: Text('取消', style: TextStyle(color: theme.textSecondary)),
        ),
        TextButton(
          key: const Key('capsule_send_save_saf_btn'),
          onPressed: () => _safePopCapsuleRoute(context, (
            mode: WaxEnvelopeDeliveryMode.saveSaf,
            pass: _passCtrl.text.trim(),
          )),
          child: Text('另存文件', style: TextStyle(color: theme.textPrimary)),
        ),
        TextButton(
          key: const Key('capsule_send_share_btn'),
          onPressed: () => _safePopCapsuleRoute(context, (
            mode: WaxEnvelopeDeliveryMode.share,
            pass: _passCtrl.text.trim(),
          )),
          child: Text(
            '立即分享给 TA',
            style: TextStyle(
              color: theme.accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
