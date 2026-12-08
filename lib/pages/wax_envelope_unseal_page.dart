import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/text_highlight_span.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/diagnostic_log_service.dart';
import '../services/memory_interaction_store.dart';
import '../services/rituals_store.dart';
import '../services/vault_store.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../theme/app_window_spec.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../widgets/gallery_back_button.dart';
import '../widgets/gallery_page_route.dart';
import '../widgets/glass_toast.dart';
import '../widgets/optical_surface_card.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/wax_envelope_reveal_dialog.dart';

/// 打开「拆封火漆信封」页面（支持 `.withyou-album` 单册与 `.withyou-capsule` 时光胶囊信）。
///
/// 返回 `true` 表示已成功破蜡收录至图库、暗室或时光胶囊馆。
Future<bool> openWaxEnvelopeUnsealPage(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  required RitualsStore ritualsStore,
  VaultStore? vaultStore,
  String? initialUri,
}) async {
  final result = await Navigator.of(context).push<bool>(
    GalleryPageRoute<bool>(
      builder: (_) => WaxEnvelopeUnsealPage(
        theme: theme,
        libraryStore: libraryStore,
        interactionStore: interactionStore,
        ritualsStore: ritualsStore,
        vaultStore: vaultStore,
        initialUri: initialUri,
      ),
    ),
  );
  return result == true;
}

enum _AlbumImportTargetMode { newAlbum, mergeExisting, privateVault }

class WaxEnvelopeUnsealPage extends StatefulWidget {
  const WaxEnvelopeUnsealPage({
    super.key,
    required this.theme,
    required this.libraryStore,
    required this.interactionStore,
    required this.ritualsStore,
    this.vaultStore,
    this.initialUri,
  });

  final AdaptivePhotoTheme theme;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final RitualsStore ritualsStore;
  final VaultStore? vaultStore;
  final String? initialUri;

  @override
  State<WaxEnvelopeUnsealPage> createState() => _WaxEnvelopeUnsealPageState();
}

class _WaxEnvelopeUnsealPageState extends State<WaxEnvelopeUnsealPage> {
  static int _secureTokenSeq = 0;

  late final String _transientScreenSecureToken =
      'wax_envelope_unseal_${++_secureTokenSeq}';

  final TextEditingController _passphraseController = TextEditingController();

  WaxEnvelopeInspectResult? _inspect;
  String? _activeSessionId;
  bool _busy = false;
  bool _committed = false;
  bool _obscurePassphrase = true;
  String? _errorText;
  Timer? _cooldownTimer;
  int _cooldownRemainingSeconds = 0;

  _AlbumImportTargetMode _targetMode = _AlbumImportTargetMode.newAlbum;
  String? _mergeAlbumId;
  VaultStore? _transientSecureStore;

  bool get _needsTransientScreenSecure =>
      (_inspect?.needsPassphrase == true) ||
      (_targetMode == _AlbumImportTargetMode.privateVault);

  void _runWhenTreeUnlocked(VoidCallback action) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.postFrameCallbacks) {
      action();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => action());
    }
  }

  void _syncTransientScreenSecure({bool forceRelease = false}) {
    final VaultStore? resolvedStore = forceRelease
        ? null
        : (_needsTransientScreenSecure
              ? (widget.vaultStore ??
                    (mounted ? VaultScope.maybeOf(context) : null))
              : null);
    if (identical(_transientSecureStore, resolvedStore)) return;
    final prev = _transientSecureStore;
    _transientSecureStore = resolvedStore;
    _runWhenTreeUnlocked(() {
      if (prev != null && !identical(_transientSecureStore, prev)) {
        unawaited(
          prev.releaseTransientScreenSecure(_transientScreenSecureToken),
        );
      }
      if (resolvedStore != null &&
          mounted &&
          identical(_transientSecureStore, resolvedStore)) {
        unawaited(
          resolvedStore.acquireTransientScreenSecure(
            _transientScreenSecureToken,
          ),
        );
      }
    });
  }

  AdaptivePhotoTheme get _activeTheme => AdaptivePhotoTheme.fromGalleryTheme(
    themeId: widget.libraryStore.effectiveGalleryTheme(),
    ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
  );

  void _clearCooldown() {
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _cooldownRemainingSeconds = 0;
  }

  void _startCooldownCountdown(int remainingMs) {
    _clearCooldown();
    final seconds = (remainingMs / 1000).ceil().clamp(1, 3600);
    _cooldownRemainingSeconds = seconds;
    _errorText = '口令连续输错次数较多，请 $_cooldownRemainingSeconds 秒后再试';
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_cooldownRemainingSeconds <= 1) {
        timer.cancel();
        _cooldownTimer = null;
        setState(() {
          _cooldownRemainingSeconds = 0;
          _errorText = null;
        });
      } else {
        setState(() {
          _cooldownRemainingSeconds -= 1;
          _errorText = '口令连续输错次数较多，请 $_cooldownRemainingSeconds 秒后再试';
        });
      }
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.libraryStore.albums.isNotEmpty) {
      _mergeAlbumId = widget.libraryStore.albums.first.albumId;
    }
    final initial = widget.initialUri?.trim();
    if (initial != null && initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_inspectEnvelope(uri: initial));
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTransientScreenSecure();
  }

  @override
  void didUpdateWidget(covariant WaxEnvelopeUnsealPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.vaultStore, widget.vaultStore)) {
      _syncTransientScreenSecure();
    }
  }

  @override
  void dispose() {
    _syncTransientScreenSecure(forceRelease: true);
    _clearCooldown();
    final sessionId = _activeSessionId;
    if (sessionId != null && !_committed) {
      unawaited(WaxEnvelopeService.instance.cancelEnvelopeSession(sessionId));
    }
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _inspectEnvelope({String? uri}) async {
    if (_busy) return;
    V3HapticsBridge.trigger('light_tap');
    _clearCooldown();
    final previousSession = _activeSessionId;
    if (previousSession != null && !_committed) {
      unawaited(
        WaxEnvelopeService.instance.cancelEnvelopeSession(previousSession),
      );
      _activeSessionId = null;
    }

    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final res = await WaxEnvelopeService.instance.inspectEnvelope(uri: uri);
      if (!mounted) {
        if (res.sessionId != null) {
          unawaited(
            WaxEnvelopeService.instance.cancelEnvelopeSession(res.sessionId!),
          );
        }
        return;
      }
      if (res.isCancelled) {
        return;
      }
      setState(() {
        _inspect = res;
        _activeSessionId = res.sessionId;
        _passphraseController.clear();
        _errorText = res.isFailure
            ? _friendlyError(res.errorCode, fallback: '无法识别该火漆信封文件')
            : null;
      });
      _syncTransientScreenSecure();
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'wax_envelope',
        action: 'inspect',
        code: error is PlatformException ? error.code : 'inspect_failed',
      );
      if (mounted) {
        setState(() {
          _errorText = error is PlatformException
              ? _friendlyError(error.code, fallback: '读取火漆信封失败，请重试')
              : '读取火漆信封失败，请确认文件完整后重试';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<void> _unlockWithPassphrase() async {
    final sessionId = _activeSessionId;
    final pass = _passphraseController.text.trim();
    if (_busy || sessionId == null || _cooldownRemainingSeconds > 0) return;
    if (pass.isEmpty) {
      setState(() => _errorText = '请输入对方告知的封缄口令');
      return;
    }
    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      final res = await WaxEnvelopeService.instance.unlockEnvelope(
        sessionId: sessionId,
        passphrase: pass,
      );
      if (!mounted) {
        if (res.sessionId != null && res.sessionId != sessionId) {
          unawaited(
            WaxEnvelopeService.instance.cancelEnvelopeSession(res.sessionId!),
          );
        }
        return;
      }
      if (res.isInCooldown) {
        _passphraseController.clear();
        setState(() {
          if (res.sessionId != null) _activeSessionId = res.sessionId;
          _startCooldownCountdown(res.cooldownRemainingMs);
        });
        return;
      }
      if (res.isWrongPassphrase) {
        _passphraseController.clear();
        setState(() {
          _errorText = '口令不正确，请向对方确认后再试';
        });
        return;
      }
      _clearCooldown();
      setState(() {
        if (res.isReady || res.needsPassphrase) {
          _inspect = res;
          if (res.sessionId != null) _activeSessionId = res.sessionId;
          if (res.isReady) {
            _passphraseController.clear();
          }
        } else {
          _errorText = _friendlyError(res.errorCode, fallback: '解锁失败，请重试');
        }
      });
      _syncTransientScreenSecure();
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'wax_envelope',
        action: 'unlock',
        code: error is PlatformException ? error.code : 'unlock_failed',
      );
      if (mounted) {
        setState(() {
          _errorText = error is PlatformException
              ? _friendlyError(error.code, fallback: '口令校验异常，请重试')
              : '口令校验未能完成，请重试';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<void> _commitUnseal() async {
    final inspect = _inspect;
    final sessionId = _activeSessionId;
    if (_busy || inspect == null || !inspect.isReady || sessionId == null) {
      return;
    }
    final isCapsule = inspect.packageType == WaxEnvelopePackageType.timeCapsule;
    final importToVault =
        !isCapsule && _targetMode == _AlbumImportTargetMode.privateVault;

    if (importToVault &&
        (widget.vaultStore == null || !widget.vaultStore!.isUnlocked)) {
      setState(() {
        _errorText = '私密暗室尚未解锁，请先解锁暗室后再直接收入';
      });
      return;
    }

    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _busy = true;
      _errorText = null;
    });

    try {
      final existingShaList = <String>[];
      if (importToVault && widget.vaultStore != null) {
        for (final item in widget.vaultStore!.items) {
          final sha = item.sha256?.trim();
          if (sha != null && sha.isNotEmpty) {
            existingShaList.add(sha);
          }
        }
      } else if (!isCapsule &&
          _targetMode == _AlbumImportTargetMode.mergeExisting &&
          _mergeAlbumId != null) {
        final target = widget.libraryStore.albumById(_mergeAlbumId!);
        if (target != null) {
          for (final p in target.photos) {
            final sha = p.sha256?.trim();
            if (sha != null && sha.isNotEmpty) {
              existingShaList.add(sha);
            }
          }
        }
      }

      final commit = await WaxEnvelopeService.instance.commitEnvelopeImport(
        sessionId: sessionId,
        existingSha256List: existingShaList,
        importToVault: importToVault,
      );
      if (!mounted) return;
      if (!commit.isOk) {
        setState(() {
          _errorText = _friendlyError(
            commit.errorCode,
            fallback: '破蜡收录未完成，已自动回滚',
          );
        });
        return;
      }

      final resolvedType = commit.packageType ?? inspect.packageType;
      if (resolvedType == WaxEnvelopePackageType.timeCapsule) {
        final saved = await _finalizeTimeCapsuleImport(inspect, commit);
        if (!mounted) return;
        if (!saved) {
          setState(() {
            _errorText = '时光胶囊信解析失败，请确认文件完整';
          });
          return;
        }
        _committed = true;
        GlassToast.show(
          context,
          '时光胶囊信已收进「拾光 · 时光胶囊信」，静候启封日',
          theme: _activeTheme,
          icon: Icons.mark_email_unread_rounded,
        );
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(true);
        }
        return;
      }

      final summary = await _finalizeAlbumImport(
        commit,
        importToVault: importToVault,
      );
      if (!mounted) return;
      if (summary == null) {
        setState(() {
          _errorText = '相册数据解析失败，请确认文件完整';
        });
        return;
      }
      _committed = true;
      GlassToast.show(
        context,
        summary,
        theme: _activeTheme,
        icon: Icons.check_circle_outline_rounded,
      );
      if (ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(true);
      }
    } catch (error) {
      DiagnosticLogService.instance.record(
        module: 'wax_envelope',
        action: 'commit_unseal',
        code: error is PlatformException ? error.code : 'commit_failed',
      );
      if (mounted) {
        setState(() {
          _errorText = error is PlatformException
              ? _friendlyError(error.code, fallback: '破蜡收录异常，已保护原图库')
              : '破蜡收录未能完成，请重试';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      } else {
        _busy = false;
      }
    }
  }

  Future<bool> _finalizeTimeCapsuleImport(
    WaxEnvelopeInspectResult inspect,
    WaxEnvelopeCommitResult commit,
  ) async {
    final rawJson = commit.capsulePayloadJson;
    if (rawJson == null || rawJson.trim().isEmpty) return false;
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return false;
      final parsed = TimeCapsuleEntry.fromJson(decoded);
      if (parsed == null) return false;
      final mappedPhotos = <String>[];
      final seenMapped = <String>{};
      for (final oldPath in parsed.attachedPhotoPaths) {
        final cleanOld = oldPath.trim();
        if (cleanOld.isEmpty) continue;
        String? resolved;
        if (cleanOld.startsWith('assets/')) {
          resolved = cleanOld;
        } else {
          final direct = commit.importedPhotoFiles[cleanOld];
          if (direct != null && direct.trim().isNotEmpty) {
            resolved = direct.trim();
          } else {
            final base = cleanOld.replaceAll('\\', '/').split('/').last;
            final byBase = commit.importedPhotoFiles[base];
            if (byBase != null && byBase.trim().isNotEmpty) {
              resolved = byBase.trim();
            }
          }
        }
        // 严禁回退写入发件方旧路径，仅保留成功落盘到本地或内置资源路径
        if (resolved != null && seenMapped.add(resolved)) {
          mappedPhotos.add(resolved);
        }
      }
      VoiceNoteAttachment? resolvedVoiceNote = parsed.voiceNote;
      if (resolvedVoiceNote != null) {
        final mappedVoiceName = _resolveImportedVoiceFileName(
          resolvedVoiceNote.voiceFileName,
          commit.importedVoiceFiles,
        );
        if (mappedVoiceName != null &&
            mappedVoiceName != resolvedVoiceNote.voiceFileName) {
          resolvedVoiceNote = resolvedVoiceNote.copyWith(
            voiceFileName: mappedVoiceName,
          );
        }
      }
      final partnerEntry = parsed.copyWith(
        attachedPhotoPaths: mappedPhotos.isNotEmpty
            ? mappedPhotos
            : commit.importedPhotoFiles.values.toSet().toList(growable: false),
        status: TimeCapsuleStatus.sealed,
        isFromPartner: true,
        senderLabel: parsed.senderLabel.trim().isNotEmpty
            ? parsed.senderLabel
            : inspect.coverMeta.senderLabel,
        voiceNote: resolvedVoiceNote,
      );
      await widget.ritualsStore.importPartnerCapsule(
        partnerEntry,
        libraryStore: widget.libraryStore,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _finalizeAlbumImport(
    WaxEnvelopeCommitResult commit, {
    required bool importToVault,
  }) async {
    final rawAlbumJson = commit.albumPayloadJson;
    if (rawAlbumJson == null || rawAlbumJson.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(rawAlbumJson);
      if (decoded is! Map<String, dynamic>) return null;
      final importedAlbum = AlbumModel.fromJson(decoded);

      if (importToVault) {
        final vaultStore = widget.vaultStore;
        if (vaultStore == null || !vaultStore.isUnlocked) {
          return null;
        }
        Map<String, dynamic>? interactionsSnapshot;
        final rawWhispers = commit.whispersJson;
        if (rawWhispers != null && rawWhispers.trim().isNotEmpty) {
          final decodedWhispers = jsonDecode(rawWhispers);
          if (decodedWhispers is Map<String, dynamic>) {
            interactionsSnapshot = decodedWhispers;
          }
        }
        final vaultOutcome = await vaultStore.importEnvelopeVaultItems(
          importedAlbum: importedAlbum,
          importedPhotoFiles: commit.importedPhotoFiles,
          importedMotionFiles: commit.importedMotionFiles,
          importedVoiceFiles: commit.importedVoiceFiles,
          importedAudioPath: commit.importedAudioPath,
          interactionsSnapshot: interactionsSnapshot,
        );
        final skipped = math.max(
          vaultOutcome.skippedDuplicateCount,
          commit.skippedDuplicateCount,
        );
        if (skipped > 0) {
          return '已安全破蜡收入私密暗室 ${vaultOutcome.addedCount} 帧（跳过 $skipped 帧重复）';
        }
        return '已安全破蜡收入私密暗室 ${vaultOutcome.addedCount} 帧';
      }

      final outcome = widget.libraryStore.applyWaxEnvelopeImport(
        importedAlbum: importedAlbum,
        mergeIntoAlbumId: _targetMode == _AlbumImportTargetMode.mergeExisting
            ? _mergeAlbumId
            : null,
        importedPhotoFiles: commit.importedPhotoFiles,
        importedPhotoSha256s: commit.importedPhotoSha256s,
        importedMotionFiles: commit.importedMotionFiles,
        importedAudioPath: commit.importedAudioPath,
      );

      final rawWhispers = commit.whispersJson;
      if (rawWhispers != null && rawWhispers.trim().isNotEmpty) {
        final decodedWhispers = jsonDecode(rawWhispers);
        if (decodedWhispers is Map<String, dynamic>) {
          final remapped = _remapInteractionsSnapshot(
            decodedWhispers,
            outcome.photoIdMap,
            importedVoiceFiles: commit.importedVoiceFiles,
          );
          await widget.interactionStore.importInteractions(remapped);
        }
      }

      final skipped = math.max(
        outcome.skippedDuplicateCount,
        commit.skippedDuplicateCount,
      );
      if (_targetMode == _AlbumImportTargetMode.mergeExisting) {
        return skipped > 0
            ? '已合并新增 ${outcome.addedCount} 帧（自动跳过 $skipped 帧重复）'
            : '已合并新增 ${outcome.addedCount} 帧至《${outcome.album.title}》';
      }
      return '已破蜡收录《${outcome.album.title}》（${outcome.addedCount} 帧）';
    } catch (_) {
      return null;
    }
  }

  static String? _resolveImportedVoiceFileName(
    String rawName,
    Map<String, String> importedVoiceFiles,
  ) {
    final trimmed = rawName.trim();
    if (trimmed.isEmpty) return null;
    if (importedVoiceFiles.isNotEmpty) {
      final leaf = trimmed.replaceAll('\\', '/').split('/').last;
      final candidate =
          importedVoiceFiles[trimmed] ??
          importedVoiceFiles['voice/$leaf'] ??
          importedVoiceFiles[leaf];
      if (candidate != null) {
        final cleanCandidate = candidate.trim().replaceAll('\\', '/').split('/').last;
        if (VoiceNoteAttachment.isValidFileName(cleanCandidate)) {
          return cleanCandidate;
        }
      }
    }
    return VoiceNoteAttachment.isValidFileName(trimmed) ? trimmed : null;
  }

  Map<String, dynamic> _remapInteractionsSnapshot(
    Map<String, dynamic> raw,
    Map<String, String> photoIdMap, {
    Map<String, String> importedVoiceFiles = const <String, String>{},
  }) {
    final remappedHearts = <String, dynamic>{};
    final remappedWhispers = <String, dynamic>{};
    final remappedWhisperHighlights =
        <String, Map<String, List<Map<String, dynamic>>>>{};
    final remappedVoiceNotes = <String, dynamic>{};
    final rawHearts = raw['hearts'];
    if (rawHearts is Map) {
      for (final entry in rawHearts.entries) {
        final mappedId = photoIdMap[entry.key.toString()];
        if (mappedId != null) remappedHearts[mappedId] = entry.value;
      }
    }
    final rawWhispers = raw['whispers'];
    if (rawWhispers is Map) {
      for (final entry in rawWhispers.entries) {
        final mappedId = photoIdMap[entry.key.toString()];
        if (mappedId != null) remappedWhispers[mappedId] = entry.value;
      }
    }
    final rawWhisperHighlights = raw['whisperHighlights'];
    if (rawWhisperHighlights is Map) {
      for (final entry in rawWhisperHighlights.entries) {
        final rawKey = entry.key.toString();
        final mappedId = photoIdMap[rawKey] ?? photoIdMap[rawKey.trim()];
        final noteMap = entry.value;
        if (mappedId == null || noteMap is! Map) continue;
        final serializedNotes = <String, List<Map<String, dynamic>>>{};
        for (final inner in noteMap.entries) {
          final noteKey = inner.key.toString();
          if (noteKey.isEmpty) continue;
          final parsedSpans = TextHighlightSpan.parseList(inner.value);
          if (parsedSpans.isEmpty) continue;
          serializedNotes[noteKey] = parsedSpans
              .map((span) => span.toJson())
              .toList(growable: false);
        }
        if (serializedNotes.isNotEmpty) {
          final bucket = remappedWhisperHighlights.putIfAbsent(
            mappedId,
            () => <String, List<Map<String, dynamic>>>{},
          );
          for (final noteEntry in serializedNotes.entries) {
            final existing = bucket[noteEntry.key];
            if (existing == null || existing.isEmpty) {
              bucket[noteEntry.key] = noteEntry.value;
            } else {
              final merged = TextHighlightSpan.parseList(<Object?>[
                ...existing,
                ...noteEntry.value,
              ]);
              if (merged.isNotEmpty) {
                bucket[noteEntry.key] = merged
                    .map((span) => span.toJson())
                    .toList(growable: false);
              }
            }
          }
        }
      }
    }
    final rawVoiceNotes = raw['voiceNotes'];
    if (rawVoiceNotes is Map) {
      for (final entry in rawVoiceNotes.entries) {
        final mappedId = photoIdMap[entry.key.toString()];
        if (mappedId == null) continue;
        final VoiceNoteAttachment? parsed = entry.value is VoiceNoteAttachment
            ? entry.value as VoiceNoteAttachment
            : VoiceNoteAttachment.fromJson(entry.value);
        if (parsed == null) continue;
        final resolvedName = _resolveImportedVoiceFileName(
          parsed.voiceFileName,
          importedVoiceFiles,
        );
        if (resolvedName == null) continue;
        remappedVoiceNotes[mappedId] = parsed
            .copyWith(voiceFileName: resolvedName)
            .toJson();
      }
    }
    return <String, dynamic>{
      'hearts': remappedHearts,
      'whispers': remappedWhispers,
      if (remappedWhisperHighlights.isNotEmpty)
        'whisperHighlights': remappedWhisperHighlights,
      if (remappedVoiceNotes.isNotEmpty) 'voiceNotes': remappedVoiceNotes,
    };
  }

  String _friendlyError(String? code, {required String fallback}) {
    return switch (code) {
      'wrong_passphrase' => '口令不正确，请向对方确认后再试',
      'invalid_magic' ||
      'corrupt_archive' ||
      'corrupted_archive' => '该文件不是有效的火漆信封或已损坏',
      'vault_locked' => '私密暗室未解锁，请先解锁暗室后再试',
      'disk_full' => '设备剩余存储空间不足，请清理后重试',
      'unsupported_version' => '信封版本较新，请升级应用后再拆封',
      'unsupported' => '当前设备暂不支持火漆信封拆封',
      _ => fallback,
    };
  }

  String _formatDate(int? epochMs) {
    if (epochMs == null || epochMs <= 0) return '待定启封日';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochMs);
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}.$m.$d';
  }

  String _formatMb(int bytes) {
    if (bytes <= 0) return '未知体积';
    final mb = bytes / (1024 * 1024);
    if (mb < 1) return '< 1 MB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.libraryStore,
      builder: (context, _) {
        final pack = widget.libraryStore.activeThemePack;
        final theme = _themeForPack(pack);
        final spec = AppWindowSpec.of(context);
        final bool isTablet = spec.isTabletDevice;
        final bool useCenteredStage = isTablet || spec.isPhoneLandscape;
        final bool compactHeight = spec.isCompactHeight;
        final inspect = _inspect;
        final iconBrightness = pack.isDark ? Brightness.light : Brightness.dark;

        final Widget bodyContentColumn = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (inspect == null || inspect.isFailure)
              _buildPickerEmptyCard(
                pack,
                theme,
                compactHeight: compactHeight,
              ),
            if (inspect != null && inspect.needsPassphrase)
              _buildPassphraseCard(
                pack,
                theme,
                inspect,
                compactHeight: compactHeight,
              ),
            if (inspect != null && inspect.isReady)
              inspect.packageType == WaxEnvelopePackageType.timeCapsule
                  ? _buildCapsuleReadyCard(
                      pack,
                      theme,
                      inspect,
                      compactHeight: compactHeight,
                    )
                  : _buildAlbumReadyCard(
                      pack,
                      theme,
                      inspect,
                      compactHeight: compactHeight,
                    ),
            if (_errorText != null) ...<Widget>[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: pack.dangerColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: pack.dangerColor.withValues(alpha: 0.32),
                    width: 0.6,
                  ),
                ),
                child: Text(
                  _errorText!,
                  key: const Key('wax_unseal_error_text'),
                  style: ThemeTypography.metaStyle(
                    color: pack.dangerColor,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
          ],
        );

        return PopScope(
          canPop: !_busy,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _busy) {
              GlassToast.show(
                context,
                '正在破蜡收录，请稍候片刻再离开',
                theme: theme,
                icon: Icons.hourglass_top_rounded,
              );
            }
          },
          child: AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarColor: Colors.transparent,
              statusBarIconBrightness: iconBrightness,
              statusBarBrightness: pack.isDark
                  ? Brightness.dark
                  : Brightness.light,
              systemNavigationBarColor: pack.canvasBase,
              systemNavigationBarIconBrightness: iconBrightness,
              systemNavigationBarContrastEnforced: false,
            ),
            child: Scaffold(
              key: const Key('wax_envelope_unseal_page'),
              backgroundColor: pack.canvasBase,
              body: SafeArea(
                child: Column(
                  children: <Widget>[
                    _buildTopBar(context, pack, theme, spec: spec),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final double vPad = compactHeight ? 12.0 : 48.0;
                          final double minStageH = useCenteredStage
                              ? math.max(0.0, constraints.maxHeight - vPad)
                              : 0.0;
                          return SingleChildScrollView(
                            key: const PageStorageKey<String>(
                              'wax_unseal_scroll',
                            ),
                            padding: EdgeInsets.fromLTRB(
                              spec.horizontalPadding,
                              compactHeight ? 6 : (useCenteredStage ? 16 : 12),
                              spec.horizontalPadding,
                              compactHeight
                                  ? 16
                                  : (useCenteredStage ? 32 : 28),
                            ),
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: minStageH,
                              ),
                              child: Align(
                                alignment: useCenteredStage
                                    ? Alignment.center
                                    : Alignment.topCenter,
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: useCenteredStage
                                        ? 560.0
                                        : double.infinity,
                                  ),
                                  child: Stack(
                                    children: <Widget>[
                                      if (isTablet)
                                        const SizedBox.shrink(
                                          key: Key('wax_unseal_tablet_stage'),
                                        ),
                                      bodyContentColumn,
                                    ],
                                  ),
                                ),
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
          ),
        );
      },
    );
  }

  AdaptivePhotoTheme _themeForPack(GalleryThemePack pack) =>
      AdaptivePhotoTheme.fromGalleryTheme(
        themeId: pack.id,
        ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
      );

  Widget _buildTopBar(
    BuildContext context,
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required AppWindowSpec spec,
  }) {
    final bool isTablet = spec.isTabletDevice;
    final bool compactHeight = spec.isCompactHeight;
    final double leftPad = math.max(8.0, spec.horizontalPadding - 5.0);
    final Widget bar = Padding(
      padding: EdgeInsets.fromLTRB(
        leftPad,
        compactHeight ? 4 : 8,
        spec.horizontalPadding,
        compactHeight ? 2 : 6,
      ),
      child: Row(
        children: <Widget>[
          GalleryBackButton(
            key: const Key('wax_unseal_back_btn'),
            theme: theme,
            enabled: !_busy,
            tooltip: '返回上一页',
            onTap: () {
              if (_busy) {
                GlassToast.show(
                  context,
                  '正在破蜡收录，请稍候片刻再离开',
                  theme: theme,
                  icon: Icons.hourglass_top_rounded,
                );
                return;
              }
              if (ModalRoute.of(context)?.isCurrent == true) {
                Navigator.of(context).pop(false);
              }
            },
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '拆封火漆信封',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.sectionHeadingStyle(
                    color: pack.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '支持单本相册与时光胶囊火漆信',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          if (_inspect != null && !_inspect!.isFailure) ...<Widget>[
            const SizedBox(width: 6),
            Semantics(
              button: true,
              enabled: !_busy,
              label: '重新选择火漆信封文件',
              child: SpringPressable(
                key: const Key('wax_unseal_repick_file_btn'),
                onTap: _busy ? null : () => _inspectEnvelope(),
                borderRadius: 999,
                rippleColor: pack.accent,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Center(
                    widthFactor: 1.0,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: pack.cardSurface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: pack.cardBorder,
                          width: 0.6,
                        ),
                      ),
                      child: Text(
                        '重选文件',
                        style: ThemeTypography.metaStyle(
                          color: _busy ? pack.textSecondary : pack.textPrimary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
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
    if (!isTablet || !spec.contentMaxWidth.isFinite) return bar;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: spec.contentMaxWidth),
        child: bar,
      ),
    );
  }

  Widget _buildPickerEmptyCard(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme, {
    required bool compactHeight,
  }) {
    final double sealSize = compactHeight ? 52.0 : 68.0;
    final double haloSize = sealSize + 20.0;
    return OpticalSurfaceCard(
      theme: theme,
      color: pack.cardSurface,
      borderRadius: 22,
      borderColor: pack.cardBorder,
      borderWidth: 0.6,
      padding: EdgeInsets.all(compactHeight ? 16 : 22),
      child: Column(
        children: <Widget>[
          Container(
            width: haloSize,
            height: haloSize,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: <Color>[
                  pack.accent.withValues(alpha: theme.isLight ? 0.16 : 0.24),
                  pack.accent.withValues(alpha: 0.0),
                ],
              ),
            ),
            child: WaxSealMedallionWidget(
              style: WaxSealStyle.amberHearts,
              size: sealSize,
            ),
          ),
          SizedBox(height: compactHeight ? 10 : 14),
          Text(
            '选择一封 TA 寄来的火漆信封',
            textAlign: TextAlign.center,
            style: ThemeTypography.sectionHeadingStyle(
              color: pack.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '离线解析无损相册、实况照片、悄悄话或封存待启封的时光胶囊信',
            textAlign: TextAlign.center,
            style: ThemeTypography.bodyStyle(
              color: pack.textSecondary,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
          SizedBox(height: compactHeight ? 14 : 18),
          SizedBox(
            width: double.infinity,
            child: SpringPressable(
              key: const Key('wax_unseal_pick_file_btn'),
              onTap: _busy ? null : () => _inspectEnvelope(),
              borderRadius: 999,
              rippleColor: pack.accent,
              child: Container(
                padding: EdgeInsets.symmetric(
                  vertical: compactHeight ? 11 : 13,
                ),
                decoration: BoxDecoration(
                  color: theme.controlActiveBg,
                  borderRadius: BorderRadius.circular(999),
                ),
                alignment: Alignment.center,
                child: Text(
                  _busy ? '读取中…' : '从手机文件中选取火漆信封',
                  style: ThemeTypography.bodyStyle(
                    color: theme.controlActiveFg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPassphraseCard(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
    WaxEnvelopeInspectResult inspect, {
    required bool compactHeight,
  }) {
    return OpticalSurfaceCard(
      theme: theme,
      color: pack.cardSurface,
      borderRadius: 22,
      borderColor: pack.cardBorder,
      borderWidth: 0.6,
      padding: EdgeInsets.all(compactHeight ? 16 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildEnvelopeCoverBanner(pack, inspect),
          SizedBox(height: compactHeight ? 12 : 16),
          Text(
            '这封信以 6 位口令火漆封缄',
            style: ThemeTypography.sectionHeadingStyle(
              color: pack.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.only(left: 12, right: 4),
            decoration: BoxDecoration(
              color: pack.canvasBase,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: pack.cardBorder, width: 0.6),
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    key: const Key('wax_unseal_passphrase_input'),
                    controller: _passphraseController,
                    maxLength: 12,
                    obscureText: _obscurePassphrase,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    enableInteractiveSelection: false,
                    contextMenuBuilder: null,
                    autofillHints: null,
                    style: ThemeTypography.sectionHeadingStyle(
                      color: pack.textPrimary,
                      fontSize: 16,
                    ).copyWith(letterSpacing: 2.0),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      counterText: '',
                      hintText: '输入 TA 告诉你的封缄口令',
                      hintStyle: ThemeTypography.metaStyle(
                        color: pack.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
                Semantics(
                  button: true,
                  excludeSemantics: true,
                  label: _obscurePassphrase ? '显示口令' : '隐藏口令',
                  child: SpringPressable(
                    key: const Key('wax_unseal_passphrase_visibility_btn'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      setState(
                        () => _obscurePassphrase = !_obscurePassphrase,
                      );
                    },
                    borderRadius: 999,
                    rippleColor: pack.accent,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Icon(
                          _obscurePassphrase
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          size: 18,
                          color: pack.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          SpringPressable(
            key: const Key('wax_unseal_unlock_btn'),
            onTap: (_busy || _cooldownRemainingSeconds > 0)
                ? null
                : _unlockWithPassphrase,
            borderRadius: 999,
            rippleColor: pack.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 13),
              decoration: BoxDecoration(
                color: _cooldownRemainingSeconds > 0
                    ? theme.controlActiveBg.withValues(alpha: 0.48)
                    : theme.controlActiveBg,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.center,
              child: Text(
                _busy
                    ? '校验口令中…'
                    : (_cooldownRemainingSeconds > 0
                          ? '请等待 ${_cooldownRemainingSeconds}s 后重试'
                          : '校验口令并拆封'),
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCapsuleReadyCard(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
    WaxEnvelopeInspectResult inspect, {
    required bool compactHeight,
  }) {
    final sealStyle = WaxSealStyle.fromStorage(inspect.resolvedSealStyle);
    return OpticalSurfaceCard(
      key: const Key('wax_unseal_capsule_card'),
      theme: theme,
      color: pack.cardSurface,
      borderRadius: 22,
      borderColor: pack.cardBorder,
      borderWidth: 0.6,
      padding: EdgeInsets.all(compactHeight ? 16 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildEnvelopeCoverBanner(pack, inspect),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: pack.canvasBase,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: pack.cardBorder, width: 0.6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: sealStyle.waxColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '火漆样式：${sealStyle.label}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.bodyStyle(
                          color: pack.textPrimary,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '约定启封日：${_formatDate(inspect.resolvedUnlockAtMs)}',
                  style: ThemeTypography.metaStyle(
                    color: pack.accent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '收入后将保持封印状态静候到期日，届时打开软件将自动弹出立体火漆信封。',
                  style: ThemeTypography.metaStyle(
                    color: pack.textSecondary,
                    fontSize: 11.5,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          SpringPressable(
            key: const Key('wax_unseal_commit_capsule_btn'),
            onTap: _busy ? null : _commitUnseal,
            borderRadius: 999,
            rippleColor: pack.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 13),
              decoration: BoxDecoration(
                color: theme.controlActiveBg,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.center,
              child: Text(
                _busy ? '收入胶囊馆中…' : '收进我的时光胶囊馆',
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAlbumReadyCard(
    GalleryThemePack pack,
    AdaptivePhotoTheme theme,
    WaxEnvelopeInspectResult inspect, {
    required bool compactHeight,
  }) {
    final albums = widget.libraryStore.albums;
    return OpticalSurfaceCard(
      key: const Key('wax_unseal_album_card'),
      theme: theme,
      color: pack.cardSurface,
      borderRadius: 22,
      borderColor: pack.cardBorder,
      borderWidth: 0.6,
      padding: EdgeInsets.all(compactHeight ? 16 : 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildEnvelopeCoverBanner(pack, inspect),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              _MetaBadge(pack: pack, label: '${inspect.photoCount} 帧照片'),
              if (inspect.motionCount > 0)
                _MetaBadge(pack: pack, label: '${inspect.motionCount} 实况/动图'),
              if (inspect.whisperCount > 0)
                _MetaBadge(pack: pack, label: '${inspect.whisperCount} 条悄悄话'),
              if (inspect.hasBgm) _MetaBadge(pack: pack, label: '含相册配乐'),
              _MetaBadge(pack: pack, label: _formatMb(inspect.estimatedBytes)),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            '选择收录方式',
            style: ThemeTypography.bodyStyle(
              color: pack.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          _TargetModeTile(
            key: const Key('wax_unseal_mode_new'),
            pack: pack,
            title: '作为新相册收录',
            subtitle: '保留原相册名、配乐与全部悄悄话',
            selected: _targetMode == _AlbumImportTargetMode.newAlbum,
            onTap: _busy
                ? null
                : () {
                    setState(
                      () => _targetMode = _AlbumImportTargetMode.newAlbum,
                    );
                    _syncTransientScreenSecure();
                  },
          ),
          if (albums.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            _TargetModeTile(
              key: const Key('wax_unseal_mode_merge'),
              pack: pack,
              title: '增量合并到已有相册',
              subtitle: '智能跳过重复照片，完整保留双方悄悄话',
              selected: _targetMode == _AlbumImportTargetMode.mergeExisting,
              onTap: _busy
                  ? null
                  : () {
                      setState(
                        () =>
                            _targetMode = _AlbumImportTargetMode.mergeExisting,
                      );
                      _syncTransientScreenSecure();
                    },
            ),
            if (_targetMode == _AlbumImportTargetMode.mergeExisting) ...<Widget>[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 168),
                child: SingleChildScrollView(
                  physics: const BouncingScrollPhysics(),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: albums.map((album) {
                      final active = _mergeAlbumId == album.albumId;
                      return SpringPressable(
                        key: Key('wax_unseal_merge_target_${album.albumId}'),
                        onTap: _busy
                            ? null
                            : () => setState(
                                () => _mergeAlbumId = album.albumId,
                              ),
                        borderRadius: 999,
                        rippleColor: pack.accent,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            minWidth: 40,
                            minHeight: 40,
                          ),
                          child: Center(
                            widthFactor: 1.0,
                            heightFactor: 1.0,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: active
                                    ? theme.controlActiveBg
                                    : pack.canvasBase,
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: active
                                      ? theme.controlActiveBg
                                      : pack.cardBorder,
                                  width: 0.6,
                                ),
                              ),
                              child: Text(
                                album.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: ThemeTypography.metaStyle(
                                  color: active
                                      ? theme.controlActiveFg
                                      : pack.textPrimary,
                                  fontSize: 11.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
          ],
          if (widget.vaultStore != null) ...<Widget>[
            const SizedBox(height: 8),
            _TargetModeTile(
              key: const Key('wax_unseal_mode_vault'),
              pack: pack,
              title: '直接收入私密暗室',
              subtitle: '加密直存私密暗室，不在公开相册展示',
              selected: _targetMode == _AlbumImportTargetMode.privateVault,
              onTap: _busy
                  ? null
                  : () {
                      setState(
                        () => _targetMode = _AlbumImportTargetMode.privateVault,
                      );
                      _syncTransientScreenSecure();
                    },
            ),
          ],
          const SizedBox(height: 18),
          SpringPressable(
            key: const Key('wax_unseal_commit_album_btn'),
            onTap: _busy ? null : _commitUnseal,
            borderRadius: 999,
            rippleColor: pack.accent,
            child: Container(
              padding: const EdgeInsets.symmetric(vertical: 13),
              decoration: BoxDecoration(
                color: theme.controlActiveBg,
                borderRadius: BorderRadius.circular(999),
              ),
              alignment: Alignment.center,
              child: Text(
                _busy ? '破蜡收录中…' : '破蜡并收录进图库',
                style: ThemeTypography.bodyStyle(
                  color: theme.controlActiveFg,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEnvelopeCoverBanner(
    GalleryThemePack pack,
    WaxEnvelopeInspectResult inspect,
  ) {
    final sender = inspect.coverMeta.senderLabel.isEmpty
        ? '你的另一半'
        : inspect.coverMeta.senderLabel;
    final greeting = inspect.coverMeta.greeting.isEmpty
        ? '亲启这份专属于我们的光影封缄'
        : inspect.coverMeta.greeting;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: pack.canvasBase,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                inspect.packageType == WaxEnvelopePackageType.timeCapsule
                    ? Icons.hourglass_bottom_rounded
                    : Icons.auto_stories_outlined,
                size: 15,
                color: pack.accent,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '来自 $sender · ${inspect.packageType?.label ?? '火漆信封'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: pack.accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            inspect.displayTitle,
            style: ThemeTypography.sectionHeadingStyle(
              color: pack.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '“$greeting”',
            style: ThemeTypography.bodyStyle(
              color: pack.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({required this.pack, required this.label});

  final GalleryThemePack pack;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: pack.canvasBase,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Text(
        label,
        style: ThemeTypography.metaStyle(
          color: pack.textSecondary,
          fontSize: 11,
        ),
      ),
    );
  }
}

class _TargetModeTile extends StatelessWidget {
  const _TargetModeTile({
    super.key,
    required this.pack,
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final GalleryThemePack pack;
  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      excludeSemantics: true,
      label: '$title，$subtitle',
      child: Opacity(
        opacity: enabled ? 1.0 : 0.55,
        child: SpringPressable(
          onTap: enabled
              ? () {
                  V3HapticsBridge.trigger('light_tap');
                  onTap!();
                }
              : null,
          borderRadius: 14,
          rippleColor: pack.accent,
          child: AnimatedContainer(
            duration: AppMotion.quickSwitch,
            curve: AppMotion.switchCurve,
            constraints: const BoxConstraints(minHeight: 48),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: selected
                  ? pack.accent.withValues(alpha: 0.12)
                  : pack.canvasBase,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: selected ? pack.accent : pack.cardBorder,
                width: selected ? 1.0 : 0.6,
              ),
            ),
            child: Row(
              children: <Widget>[
                Icon(
                  selected
                      ? Icons.radio_button_checked_rounded
                      : Icons.radio_button_unchecked_rounded,
                  size: 18,
                  color: selected ? pack.accent : pack.textSecondary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: ThemeTypography.bodyStyle(
                          color: pack.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        subtitle,
                        style: ThemeTypography.metaStyle(
                          color: pack.textSecondary,
                          fontSize: 11,
                        ),
                      ),
                    ],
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
