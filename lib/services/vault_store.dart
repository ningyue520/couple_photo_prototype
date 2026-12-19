import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../models/album_model.dart';
import '../models/couple_space_model.dart';
import '../models/text_highlight_span.dart';
import '../models/vault_model.dart';
import '../models/voice_note_model.dart';
import '../utils/image_providers.dart';
import '../utils/vault_image_provider.dart';
import 'album_library_store.dart';
import 'diagnostic_log_service.dart';
import 'media_import_service.dart';
import 'memory_interaction_store.dart';
import 'sync/couple_sync_protocol.dart' show SyncCryptoHelper;
import 'vault_service.dart';
import 'voice_note_service.dart';

/// 暗室全局状态作用域：方便任意页面通过 `VaultScope.maybeOf(context)` 获取 [VaultStore]，
/// 无需破坏 `HomeShellPage` / `AlbumPage` 等既有页面构造函数签名。
class VaultScope extends InheritedNotifier<VaultStore> {
  const VaultScope({
    super.key,
    required VaultStore notifier,
    required super.child,
  }) : super(notifier: notifier);

  /// 订阅式获取 [VaultStore]（若当前子树未挂载 [VaultScope] 返回 `null`）。
  static VaultStore? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<VaultScope>()?.notifier;
  }

  /// 非订阅式获取 [VaultStore]（适合按钮回调或生命周期钩子读取）。
  static VaultStore? readMaybeOf(BuildContext context) {
    return context.getInheritedWidgetOfExactType<VaultScope>()?.notifier;
  }

  /// 订阅式获取 [VaultStore]，若缺失则抛出清晰诊断错误。
  static VaultStore of(BuildContext context) {
    final store = maybeOf(context);
    if (store == null) {
      throw FlutterError.fromParts(<DiagnosticsNode>[
        ErrorSummary(
          'VaultScope.of() called with a context that does not contain a VaultScope.',
        ),
        ErrorDescription(
          'No VaultScope ancestor could be found starting from the context that was passed to VaultScope.of().',
        ),
      ]);
    }
    return store;
  }
}

/// 隐私暗室独立内存状态仓库：
/// 仅在已解锁态于内存中持有当前模式（`primary` / `decoy`）解密后的元数据与可恢复迁移事务；
/// 一旦锁定或退后台立即清零内存条目、递增 [sessionEpoch] 并清空图片解码缓存。
class VaultStore extends ChangeNotifier {
  VaultStore({
    VaultService? service,
    MediaImportService? mediaService,
    MethodChannel? voiceVaultChannel,
  }) : _service = service ?? VaultService.instance,
       _mediaService = mediaService ?? MediaImportService.instance,
       _voiceVaultChannel = voiceVaultChannel ?? VaultService.defaultChannel;

  final VaultService _service;
  final MediaImportService _mediaService;
  final MethodChannel _voiceVaultChannel;

  VaultStatus _status = VaultStatus.uninitialized;
  List<VaultPhotoItem> _items = const <VaultPhotoItem>[];
  Map<String, VoiceNoteAttachment> _voiceNotes =
      const <String, VoiceNoteAttachment>{};
  List<VaultPendingTransfer> _pendingTransfers = const <VaultPendingTransfer>[];
  List<String> _pendingVaultMediaDeletions = const <String>[];
  List<VaultTransferJournalEntry> _journalEntries =
      const <VaultTransferJournalEntry>[];
  VaultTransferResult? _lastTransferResult;

  AlbumLibraryStore? _boundLibraryStore;
  MemoryInteractionStore? _boundInteractionStore;

  bool _busy = false;
  String? _lastError;
  int _sessionEpoch = 0;
  int _transferOpSeq = 0;
  int _screenSecureOpSeq = 0;
  final Map<String, int> _transientScreenSecureTokenCounts = <String, int>{};
  bool _disposed = false;

  VaultService get service => _service;
  VaultStatus get status => _status;
  List<VaultPhotoItem> get items => List<VaultPhotoItem>.unmodifiable(_items);
  VoiceNoteAttachment? voiceNoteFor(String vaultItemId) =>
      _voiceNotes[vaultItemId];
  bool hasVoiceNote(String vaultItemId) => _voiceNotes.containsKey(vaultItemId);
  Map<String, VoiceNoteAttachment> get voiceNotesSnapshot =>
      Map<String, VoiceNoteAttachment>.unmodifiable(_voiceNotes);
  List<VaultPendingTransfer> get pendingTransfers =>
      List<VaultPendingTransfer>.unmodifiable(_pendingTransfers);
  List<String> get pendingVaultMediaDeletions =>
      List<String>.unmodifiable(_pendingVaultMediaDeletions);
  List<VaultTransferJournalEntry> get pendingJournalEntries {
    if (!isUnlocked) return const <VaultTransferJournalEntry>[];
    final mode = activeMode;
    return List<VaultTransferJournalEntry>.unmodifiable(
      _journalEntries.where((entry) => entry.mode == mode),
    );
  }

  bool get hasPendingTransfers {
    if (!isUnlocked) {
      return _journalEntries.isNotEmpty;
    }
    final mode = activeMode;
    final hasModePending = _pendingTransfers.any(
      (tx) => tx.mode == VaultMode.none || tx.mode == mode,
    );
    final hasModeJournal = _journalEntries.any((entry) => entry.mode == mode);
    return hasModePending ||
        hasModeJournal ||
        _pendingVaultMediaDeletions.isNotEmpty;
  }
  VaultTransferResult? get lastTransferResult => _lastTransferResult;

  bool get isInitialized => _status.initialized;
  bool get isUnlocked => _status.unlocked && _status.mode != VaultMode.none;
  VaultMode get activeMode => isUnlocked ? _status.mode : VaultMode.none;
  bool get isPrimaryMode => isUnlocked && _status.mode == VaultMode.primary;
  bool get isDecoyMode => isUnlocked && _status.mode == VaultMode.decoy;
  bool get biometricAvailable => _status.biometricAvailable;
  bool get biometricEnabled => _status.biometricEnabled;
  bool get screenSecureEnabled => _status.screenSecureEnabled;
  bool get hasTransientScreenSecure =>
      _transientScreenSecureTokenCounts.isNotEmpty;
  int get lockoutRemainingMs => _status.lockoutRemainingMs;
  int get failedAttempts => _status.failedAttempts;
  bool get busy => _busy;
  String? get lastError => _lastError;
  int get sessionEpoch => _sessionEpoch;

  /// 绑定公开图库与互动仓库引用，以便任意页面解锁暗室时自动重放挂起的迁移事务。
  void attachStores({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
  }) {
    _boundLibraryStore = libraryStore;
    _boundInteractionStore = interactionStore;
  }

  void clearLastError() {
    if (_lastError == null) return;
    _lastError = null;
    _safeNotify();
  }

  void clearLastTransferResult() {
    if (_lastTransferResult == null) return;
    _lastTransferResult = null;
    _safeNotify();
  }

  /// 为指定暗室条目构造带当前 [sessionEpoch] 与实时会话守卫的纯内存解密 [ImageProvider]。
  VaultDecryptedImageProvider imageProviderFor(
    VaultPhotoItem item, {
    int? maxDimension,
    bool allowAnimated = false,
  }) {
    final capturedEpoch = _sessionEpoch;
    return VaultDecryptedImageProvider(
      vaultFileName: item.vaultFileName,
      maxDimension: maxDimension,
      allowAnimated: allowAnimated,
      sessionEpoch: capturedEpoch,
      service: _service,
      isSessionValid: () =>
          !_disposed && isUnlocked && _sessionEpoch == capturedEpoch,
    );
  }

  /// 始终向原生拉取最新暗室配置、锁状态与实时冷却倒计时；
  /// 若原生已自动锁定或切换模式，同步清空内存并刷新 epoch。
  Future<VaultStatus> refreshStatus() async {
    final opEpoch = _sessionEpoch;
    try {
      final previousUnlocked = isUnlocked;
      final previousMode = activeMode;
      final next = await _service.getVaultStatus();
      if (_disposed) return _status;
      if (_sessionEpoch != opEpoch) {
        if (!isUnlocked && !next.unlocked) {
          _status = next.copyWith(unlocked: false, mode: VaultMode.none);
          _safeNotify();
        }
        return _status;
      }
      _status = next;
      _lastError = null;
      if (!isUnlocked) {
        if (previousUnlocked ||
            _items.isNotEmpty ||
            _pendingTransfers.isNotEmpty) {
          _clearDecryptedMemory(clearImageCache: true);
        }
      } else if (!previousUnlocked || previousMode != activeMode) {
        _bumpSessionEpoch();
        final loadEpoch = _sessionEpoch;
        await _loadUnlockedState(loadEpoch);
        await _autoResumeBoundStoresBestEffort(loadEpoch);
      }
      _safeNotify();
      return _status;
    } on VaultException catch (error) {
      if (_sessionEpoch == opEpoch) {
        _lastError = error.code;
        _safeNotify();
      }
      rethrow;
    }
  }

  /// 初始化暗室主密码、可选访客伪装密码与生物识别开关。
  Future<VaultStatus> setupVault({
    required String primaryPin,
    String? decoyPin,
    bool enableBiometric = false,
  }) {
    return _runBusy<VaultStatus>(() async {
      final startEpoch = _sessionEpoch;
      final next = await _service.setupVault(
        primaryPin: primaryPin,
        decoyPin: decoyPin,
        enableBiometric: enableBiometric,
      );
      if (_disposed || _sessionEpoch != startEpoch) {
        if (next.unlocked) {
          unawaited(_service.lockVault().catchError((Object _) => next));
        }
        return _status;
      }
      _status = next;
      _lastError = null;
      _bumpSessionEpoch();
      final unlockedEpoch = _sessionEpoch;
      if (isUnlocked) {
        await _loadUnlockedState(unlockedEpoch);
        await _autoResumeBoundStoresBestEffort(unlockedEpoch);
      } else {
        _items = const <VaultPhotoItem>[];
        _voiceNotes = const <String, VoiceNoteAttachment>{};
        _pendingTransfers = const <VaultPendingTransfer>[];
        _pendingVaultMediaDeletions = const <String>[];
      }
      return _status;
    });
  }

  /// 使用主密码或伪装密码解锁暗室并加载对应分舱加密状态（若有待恢复迁移自动重放）。
  Future<VaultStatus> unlockWithPin(String pin) {
    return _runBusy<VaultStatus>(() async {
      final startEpoch = _sessionEpoch;
      final previousMode = activeMode;
      try {
        final next = await _service.unlockWithPin(pin);
        if (_disposed || _sessionEpoch != startEpoch) {
          if (next.unlocked) {
            unawaited(_service.lockVault().catchError((Object _) => next));
          }
          return _status;
        }
        _status = next;
        _lastError = null;
        if (!isUnlocked || previousMode != activeMode) {
          _clearDecryptedMemory(clearImageCache: previousMode != VaultMode.none);
        }
        final unlockedEpoch = _sessionEpoch;
        if (isUnlocked) {
          await _loadUnlockedState(unlockedEpoch);
          await _autoResumeBoundStoresBestEffort(unlockedEpoch);
        }
        return _status;
      } on VaultException catch (error) {
        if (_sessionEpoch == startEpoch) {
          _applyAuthFailureToStatus(error);
        }
        rethrow;
      }
    });
  }

  /// 使用系统生物识别解锁主密码模式暗室并加载加密状态（若有待恢复迁移自动重放）。
  Future<VaultStatus> unlockWithBiometric({
    String? title,
    String? subtitle,
  }) {
    return _runBusy<VaultStatus>(() async {
      final startEpoch = _sessionEpoch;
      final previousMode = activeMode;
      try {
        final next = await _service.unlockWithBiometric(
          title: title,
          subtitle: subtitle,
        );
        if (_disposed || _sessionEpoch != startEpoch) {
          if (next.unlocked) {
            unawaited(_service.lockVault().catchError((Object _) => next));
          }
          return _status;
        }
        _status = next;
        _lastError = null;
        if (!isUnlocked || previousMode != activeMode) {
          _clearDecryptedMemory(clearImageCache: previousMode != VaultMode.none);
        }
        final unlockedEpoch = _sessionEpoch;
        if (isUnlocked) {
          await _loadUnlockedState(unlockedEpoch);
          await _autoResumeBoundStoresBestEffort(unlockedEpoch);
        }
        return _status;
      } on VaultException catch (error) {
        if (_sessionEpoch == startEpoch) {
          _applyAuthFailureToStatus(error);
        }
        rethrow;
      }
    });
  }

  /// 主动锁定暗室：立即清零内存条目、递增 [sessionEpoch]、清空图片缓存、停播语音并通知原生销毁 DEK。
  Future<void> lock() async {
    _clearDecryptedMemory(clearImageCache: true);
    unawaited(VoiceNoteService.instance.stopPlayback());
    final lockEpoch = _sessionEpoch;
    _status = _status.copyWith(unlocked: false, mode: VaultMode.none);
    _lastError = null;
    _safeNotify();
    try {
      final next = await _service.lockVault();
      if (!_disposed && _sessionEpoch == lockEpoch) {
        _status = next.copyWith(unlocked: false, mode: VaultMode.none);
      }
    } catch (_) {
      // 本地内存与缓存已彻底清空，原生通道异常不阻断锁定态。
    }
    _safeNotify();
  }

  /// 修改主密码或访客伪装密码（原生仅重封 DEK，不重加密媒体文件）。
  Future<VaultStatus> changePins({
    required String currentPrimaryPin,
    required String newPrimaryPin,
    String? newDecoyPin,
  }) {
    return _runBusy<VaultStatus>(() async {
      final startEpoch = _sessionEpoch;
      final next = await _service.changePins(
        currentPrimaryPin: currentPrimaryPin,
        newPrimaryPin: newPrimaryPin,
        newDecoyPin: newDecoyPin,
      );
      if (!_disposed && _sessionEpoch == startEpoch) {
        _status = next;
        _lastError = null;
      }
      return _status;
    });
  }

  /// 启用或撤销生物识别解锁绑定。
  Future<VaultStatus> setBiometricEnabled(bool enabled) {
    return _runBusy<VaultStatus>(() async {
      final startEpoch = _sessionEpoch;
      final next = await _service.setBiometricEnabled(enabled);
      if (!_disposed && _sessionEpoch == startEpoch) {
        _status = next;
        _lastError = null;
      }
      return _status;
    });
  }

  /// 动态开关 `FLAG_SECURE` 防截屏/防录屏/多任务黑屏保护：
  /// 采用 0 延迟乐观更新且不占用 `_busy` 互斥锁，确保拨动开关瞬间丝滑响应、面板零闪灰；
  /// 若原生持久化异常则自动回滚至先前状态。
  Future<VaultStatus> setScreenSecure(bool enabled) async {
    final previous = _status.screenSecureEnabled;
    final opSeq = ++_screenSecureOpSeq;
    if (!_disposed && previous != enabled) {
      _status = _status.copyWith(screenSecureEnabled: enabled);
      _lastError = null;
      notifyListeners();
    }
    try {
      final next = await _service.setScreenSecure(enabled);
      if (!_disposed && opSeq == _screenSecureOpSeq) {
        _status = _status.copyWith(
          screenSecureEnabled: next.screenSecureEnabled,
        );
        _lastError = null;
        notifyListeners();
      }
      return _status;
    } catch (error) {
      if (!_disposed && opSeq == _screenSecureOpSeq) {
        _status = _status.copyWith(screenSecureEnabled: previous);
        _lastError = error.toString();
        notifyListeners();
      }
      rethrow;
    }
  }

  /// 为敏感页面（如暗室门禁 PIN 输入、设密抽屉、空间主密钥二维码配对、火漆口令输入）
  /// 按 token 引用计数申请临时防截屏与多任务防窥保护（转发原生 `VaultSecurityController`，
  /// 同时驱动顶层切后台模糊防窥遮罩）。
  Future<void> acquireTransientScreenSecure(String token) async {
    final clean = token.trim();
    if (_disposed || clean.isEmpty) return;
    final current = _transientScreenSecureTokenCounts[clean] ?? 0;
    if (current == 0 && _transientScreenSecureTokenCounts.length >= 64) return;
    _transientScreenSecureTokenCounts[clean] = (current + 1).clamp(1, 64);
    if (current == 0) {
      _safeNotify();
    }
    try {
      await VaultService.defaultChannel.invokeMethod<Object?>(
        'acquireTransientScreenSecure',
        <String, Object?>{'token': clean},
      );
    } on MissingPluginException {
      // 纯 Dart / 桌面测试环境安全忽略，保留内存引用计数供顶层防窥遮罩校验。
    } on PlatformException {
      // 忽略偶发平台异常，避免阻断敏感界面渲染。
    } catch (error) {
      _recordBestEffortError('acquire_screen_secure', error);
    }
  }

  /// 释放由 [acquireTransientScreenSecure] 申请的临时防截屏保护（按 token 引用计数递减）。
  Future<void> releaseTransientScreenSecure(String token) async {
    final clean = token.trim();
    if (clean.isEmpty) return;
    final current = _transientScreenSecureTokenCounts[clean];
    if (current == null || current <= 0) return;
    if (current <= 1) {
      _transientScreenSecureTokenCounts.remove(clean);
      _safeNotify();
    } else {
      _transientScreenSecureTokenCounts[clean] = current - 1;
    }
    try {
      await VaultService.defaultChannel.invokeMethod<Object?>(
        'releaseTransientScreenSecure',
        <String, Object?>{'token': clean},
      );
    } on MissingPluginException {
      // 纯 Dart / 桌面测试环境安全忽略。
    } on PlatformException {
      // 忽略偶发平台异常。
    } catch (error) {
      _recordBestEffortError('release_screen_secure', error);
    }
  }

  /// 将公开相册中的指定照片迁入当前已解锁的隐私暗室（兼容既有 `List<VaultPhotoItem>` 返回类型，
  /// 并同步更新 [lastTransferResult] 区分「迁移完成」与「迁移尚在处理」）。
  Future<List<VaultPhotoItem>> movePhotosToVault({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required String sourceAlbumId,
    required List<String> photoIds,
  }) async {
    final outcome = await _executeMovePhotosToVault(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      sourceAlbumId: sourceAlbumId,
      photoIds: photoIds,
      rethrowOnPostCommitInterrupt: true,
    );
    return outcome.items;
  }

  /// 将公开相册中的指定照片以可恢复事务迁入暗室，返回结构化 [VaultTransferResult]
  /// 以供界面明确区分「迁移完成」与「迁移尚在处理」。
  Future<VaultTransferResult> movePhotosToVaultDetailed({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required String sourceAlbumId,
    required List<String> photoIds,
  }) async {
    final outcome = await _executeMovePhotosToVault(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      sourceAlbumId: sourceAlbumId,
      photoIds: photoIds,
      rethrowOnPostCommitInterrupt: false,
    );
    return outcome.result;
  }

  Future<({List<VaultPhotoItem> items, VaultTransferResult result})>
  _executeMovePhotosToVault({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required String sourceAlbumId,
    required List<String> photoIds,
    required bool rethrowOnPostCommitInterrupt,
  }) {
    attachStores(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
    );
    return _runBusy<({List<VaultPhotoItem> items, VaultTransferResult result})>(
      () async {
        final opEpoch = _sessionEpoch;
        _assertSessionActive(opEpoch);
        final currentMode = activeMode;

        final idSet = photoIds.where((id) => id.trim().isNotEmpty).toSet();
        if (idSet.isEmpty) {
          const emptyRes = VaultTransferResult(
            status: VaultTransferOutcomeStatus.completed,
            direction: VaultTransferDirection.toVault,
            count: 0,
            opId: '',
            message: '未选择可移入的照片',
          );
          _lastTransferResult = emptyRes;
          return (items: const <VaultPhotoItem>[], result: emptyRes);
        }

        final sourceAlbum = libraryStore.albumById(sourceAlbumId);
        if (sourceAlbum == null) {
          const emptyRes = VaultTransferResult(
            status: VaultTransferOutcomeStatus.completed,
            direction: VaultTransferDirection.toVault,
            count: 0,
            opId: '',
            message: '原相册不存在',
          );
          _lastTransferResult = emptyRes;
          return (items: const <VaultPhotoItem>[], result: emptyRes);
        }

        final targets = sourceAlbum.photos
            .where((photo) => idSet.contains(photo.id) && photo.isLocalFile)
            .toList(growable: false);
        if (targets.isEmpty) {
          const emptyRes = VaultTransferResult(
            status: VaultTransferOutcomeStatus.completed,
            direction: VaultTransferDirection.toVault,
            count: 0,
            opId: '',
            message: '没有可移入暗室的本地照片',
          );
          _lastTransferResult = emptyRes;
          return (items: const <VaultPhotoItem>[], result: emptyRes);
        }

        final movingEntireAlbum = targets.length == sourceAlbum.photos.length;
        final sourceBgmPath =
            movingEntireAlbum &&
                sourceAlbum.hasCustomBgm &&
                !sourceAlbum.bgmPath!.startsWith('assets/')
            ? sourceAlbum.bgmPath!
            : null;
        final bgmExtension = sourceBgmPath != null
            ? _sanitizeAudioExtension(sourceBgmPath)
            : null;

        // 预先精确计算独享源明文路径（严格排除仍被其他公开相册或回收站共享引用的照片/实况/BGM）。
        final movedIds = targets.map((p) => p.id).toList(growable: false);
        final movedIdSet = movedIds.toSet();
        final exclusivePlaintextPaths = _collectExclusiveSourcePaths(
          libraryStore: libraryStore,
          sourceAlbumId: sourceAlbumId,
          movingEntireAlbum: movingEntireAlbum,
          targets: targets,
          sourceBgmPath: sourceBgmPath,
        );

        final opId = _nextTransferOpId('in');
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final previousItems = _items;
        final previousPending = _pendingTransfers;
        final legacyDirectVaultFiles = <String>[];
        final stagedPaths = <String>[];
        final newVaultItems = <VaultPhotoItem>[];
        var journalBegun = false;
        var pendingStateWritten = false;
        var publicSnapshotCommitted = false;

        try {
          // Step 1: 先持久化写公开侧迁移意图日志，再创建私有暂存目录。
          final begun = await _service.beginTransferJournal(
            opId: opId,
            direction: VaultTransferDirection.toVault,
            mode: currentMode,
            itemIds: movedIds,
            phase: 'staging',
          );
          if (!begun) {
            throw const VaultException(code: 'io_error');
          }
          journalBegun = true;
          _upsertLocalJournal(
            VaultTransferJournalEntry(
              opId: opId,
              direction: VaultTransferDirection.toVault,
              mode: currentMode,
              phase: 'staging',
              itemIds: movedIds,
              cleanupPaths: exclusivePlaintextPaths,
              createdAtMs: nowMs,
              updatedAtMs: nowMs,
            ),
          );
          _assertSessionActive(opEpoch);

          // Step 2: 确定性加密暂存主图、实况、独享 BGM（绝不删除源文件）+ 采集互动快照并落盘暗室待迁移态。
          String? encryptedBgmFileName;
          if (sourceBgmPath != null) {
            final bgmRes = await _service.stageEncryptFileIntoVault(
              opId: opId,
              photoId: 'album_bgm',
              role: 'bgm',
              sourcePath: sourceBgmPath,
            );
            if (bgmRes.isLegacyDirect) {
              legacyDirectVaultFiles.add(bgmRes.vaultFileName);
            } else if (bgmRes.stagedPath.isNotEmpty) {
              stagedPaths.add(bgmRes.stagedPath);
            }
            _assertSessionActive(opEpoch);
            encryptedBgmFileName = bgmRes.vaultFileName;
          }

          for (var i = 0; i < targets.length; i++) {
            _assertSessionActive(opEpoch);
            final photo = targets[i];
            final photoRes = await _service.stageEncryptFileIntoVault(
              opId: opId,
              photoId: photo.id,
              role: 'photo',
              sourcePath: photo.assetPath,
            );
            if (photoRes.isLegacyDirect) {
              legacyDirectVaultFiles.add(photoRes.vaultFileName);
            } else if (photoRes.stagedPath.isNotEmpty) {
              stagedPaths.add(photoRes.stagedPath);
            }
            _assertSessionActive(opEpoch);

            String? motionVaultName;
            if (photo.hasLocalMotionVideo) {
              final motionRes = await _service.stageEncryptFileIntoVault(
                opId: opId,
                photoId: photo.id,
                role: 'motion',
                sourcePath: photo.motionVideoPath!,
              );
              if (motionRes.isLegacyDirect) {
                legacyDirectVaultFiles.add(motionRes.vaultFileName);
              } else if (motionRes.stagedPath.isNotEmpty) {
                stagedPaths.add(motionRes.stagedPath);
              }
              _assertSessionActive(opEpoch);
              motionVaultName = motionRes.vaultFileName;
            }

            final extraHearts = interactionStore.extraHeartsFor(photo.id);
            final userWhispers = List<WhisperNote>.unmodifiable(
              interactionStore.userWhispersFor(photo.id).map((note) {
                final spans = interactionStore.whisperHighlightsFor(
                  photo.id,
                  note,
                );
                return note.copyWith(highlights: spans);
              }),
            );
            final presetWhispers = List<WhisperNote>.unmodifiable(
              photo.presetWhispers.map((preset) {
                final spans = interactionStore.whisperHighlightsFor(
                  photo.id,
                  preset,
                );
                return preset.copyWith(highlights: spans);
              }),
            );
            final (width, height) = _resolveDimensions(photo);

            newVaultItems.add(
              VaultPhotoItem(
                id: photo.id,
                vaultFileName: photoRes.vaultFileName,
                vaultMotionFileName: motionVaultName,
                vaultBgmFileName: encryptedBgmFileName,
                vaultBgmTitle: encryptedBgmFileName != null
                    ? sourceAlbum.bgmTitle
                    : null,
                originalAlbumId: sourceAlbum.albumId,
                originalAlbumTitle: sourceAlbum.title,
                caption: photo.caption,
                location: photo.location,
                takenDate: photo.dateLabel,
                isHearted: extraHearts > 0,
                whispers: userWhispers,
                archivedExchangeDiary: interactionStore.archivedExchangeDiaryFor(photo.id),
                width: width,
                height: height,
                isLivePhoto: photo.isLivePhoto,
                isAnimatedImage: photo.isAnimatedImage,
                sha256: photo.sha256,
                dHash: photo.dHash,
                addedAt: nowMs + i,
                fileSizeBytes: photo.fileSizeBytes ?? photoRes.fileSizeBytes,
                extraHearts: extraHearts,
                initialHearts: photo.initialHearts,
                presetWhispers: presetWhispers,
                timeLabel: photo.timeLabel,
                aspectHint: photo.aspectHint,
                weatherTag: photo.weatherTag,
                exifTag: photo.exifTag,
                exifSummary: photo.exifSummary,
                takenAtMs: photo.takenAtMs ?? photo.capturedAtEpochMs,
                takenTimeSource: photo.takenTimeSource,
                createdAtMs: photo.createdAtMs,
                mediaType: photo.mediaType,
                motionDurationMs: photo.motionDurationMs,
                hasMotionAudio: photo.hasMotionAudio,
                motionWidth: photo.motionWidth,
                motionHeight: photo.motionHeight,
                motionRotation: photo.motionRotation,
                sourceExtension: _defaultPhotoExtension(),
                motionExtension: photo.hasLocalMotionVideo
                    ? 'motion.mp4'
                    : null,
                bgmExtension: encryptedBgmFileName != null
                    ? bgmExtension
                    : null,
              ),
            );
          }

          final interactionsSnapshot = interactionStore.snapshotInteractions(
            movedIds,
          );
          final pendingTx = VaultPendingTransfer(
            opId: opId,
            direction: VaultTransferDirection.toVault,
            mode: currentMode,
            sourceAlbumId: sourceAlbumId,
            removeEmptyAlbum: movingEntireAlbum,
            stagedItems: newVaultItems,
            interactionsSnapshot: interactionsSnapshot,
            sourcePlaintextPaths: exclusivePlaintextPaths,
            createdAtMs: nowMs,
          );
          final nextPending = <VaultPendingTransfer>[
            ...previousPending.where((tx) => tx.opId != opId),
            pendingTx,
          ];
          _assertSessionActive(opEpoch);
          final wrotePending = await _service.writeVaultState(
            _encodeVaultStateJson(
              items: previousItems,
              pendingTransfers: nextPending,
              pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
              voiceNotes: _voiceNotes,
            ),
          );
          if (!wrotePending) {
            throw const VaultException(code: 'io_error');
          }
          pendingStateWritten = true;
          if (!_disposed && _sessionEpoch == opEpoch && isUnlocked) {
            _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
              nextPending,
            );
          }
          _assertSessionActive(opEpoch);

          try {
            await _service.updateTransferJournal(
              opId: opId,
              phase: 'staging',
              stagingPaths: stagedPaths,
              cleanupPaths: exclusivePlaintextPaths,
            );
          } catch (_) {
            // 非关键状态更新失败不中断主事务。
          }

          // Step 3 (Commit Point): 通过单次公开图库原子快照移除照片、记录 opId 与待删源文件路径。
          await libraryStore.removePhotosForVaultTransfer(
            sourceAlbumId,
            movedIds,
            removeEmptyAlbum: movingEntireAlbum,
            transferOpId: opId,
            pendingPlaintextDeletions: exclusivePlaintextPaths,
            deferFileCleanup: true,
          );
          publicSnapshotCommitted = true;

          try {
            await _service.updateTransferJournal(
              opId: opId,
              phase: 'committed',
              stagingPaths: stagedPaths,
              cleanupPaths: exclusivePlaintextPaths,
            );
          } catch (error) {
            _recordBestEffortError('to_vault_journal_committed', error);
          }
          _upsertLocalJournal(
            VaultTransferJournalEntry(
              opId: opId,
              direction: VaultTransferDirection.toVault,
              mode: currentMode,
              phase: 'committed',
              itemIds: movedIds,
              stagingPaths: stagedPaths,
              cleanupPaths: exclusivePlaintextPaths,
              createdAtMs: nowMs,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );

          // Step 4–6: 公开快照已提交，进入可幂等重放的收尾流水线（移除互动 -> 发布密文与索引 -> 清理独享明文）。
          final result = await _finalizeCommittedToVaultTransfer(
            tx: pendingTx,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            opEpoch: opEpoch,
          );
          _lastTransferResult = result;
          _lastError = null;
          return (
            items: List<VaultPhotoItem>.unmodifiable(
              newVaultItems.where((i) => movedIdSet.contains(i.id)),
            ),
            result: result,
          );
        } catch (error) {
          final committed =
              publicSnapshotCommitted ||
              libraryStore.hasCommittedVaultTransferOp(opId);
          if (!committed) {
            // 公开快照未提交：保留原图库与源文件，彻底清理未提交的暗室暂存产物与日志。
            await _abortUncommittedToVault(
              opId: opId,
              opEpoch: opEpoch,
              previousItems: previousItems,
              previousPending: previousPending,
              pendingStateWritten: pendingStateWritten,
              journalBegun: journalBegun,
              legacyDirectVaultFiles: legacyDirectVaultFiles,
            );
            _lastTransferResult = VaultTransferResult(
              status: VaultTransferOutcomeStatus.failed,
              direction: VaultTransferDirection.toVault,
              count: 0,
              opId: opId,
              message: '移入隐私暗室未完成，原相册已完整保留',
              errorCode: _extractErrorCode(error),
            );
            rethrow;
          }

          // 公开快照已提交但收尾中断（如切后台、互动落盘失败或暗室索引写入失败）：
          // 保留公开日志与暗室 pendingTransfer 待重启/解锁自动重放，绝不伪造“迁移完成”！
          final inProgressResult = VaultTransferResult(
            status: VaultTransferOutcomeStatus.inProgress,
            direction: VaultTransferDirection.toVault,
            count: newVaultItems.length,
            opId: opId,
            message: '暗室迁移尚在处理中，将在重新解锁或下次启动后自动完成',
            pendingPlaintextCleanup: exclusivePlaintextPaths.isNotEmpty,
            errorCode: _extractErrorCode(error) ?? 'transfer_in_progress',
          );
          _lastTransferResult = inProgressResult;
          _lastError = inProgressResult.errorCode;
          if (rethrowOnPostCommitInterrupt) {
            rethrow;
          }
          return (
            items: const <VaultPhotoItem>[],
            result: inProgressResult,
          );
        }
      },
    );
  }

  /// 将暗室照片解密还原至公开相册（兼容既有 `List<PhotoItem>` 返回类型，
  /// 并同步更新 [lastTransferResult] 区分「迁移完成」与「迁移尚在处理」）。
  Future<List<PhotoItem>> restorePhotosFromVault({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required List<String> vaultItemIds,
    String? targetAlbumId,
  }) async {
    final outcome = await _executeRestorePhotosFromVault(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      vaultItemIds: vaultItemIds,
      targetAlbumId: targetAlbumId,
      rethrowOnPostCommitInterrupt: true,
    );
    return outcome.photos;
  }

  /// 将暗室照片以可恢复事务移出至公开相册，返回结构化 [VaultTransferResult]。
  Future<VaultTransferResult> restorePhotosFromVaultDetailed({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required List<String> vaultItemIds,
    String? targetAlbumId,
  }) async {
    final outcome = await _executeRestorePhotosFromVault(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      vaultItemIds: vaultItemIds,
      targetAlbumId: targetAlbumId,
      rethrowOnPostCommitInterrupt: false,
    );
    return outcome.result;
  }

  Future<({List<PhotoItem> photos, VaultTransferResult result})>
  _executeRestorePhotosFromVault({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required List<String> vaultItemIds,
    String? targetAlbumId,
    required bool rethrowOnPostCommitInterrupt,
  }) {
    attachStores(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
    );
    return _runBusy<({List<PhotoItem> photos, VaultTransferResult result})>(
      () async {
        final opEpoch = _sessionEpoch;
        _assertSessionActive(opEpoch);
        final currentMode = activeMode;

        final idSet = vaultItemIds.where((id) => id.trim().isNotEmpty).toSet();
        if (idSet.isEmpty) {
          const emptyRes = VaultTransferResult(
            status: VaultTransferOutcomeStatus.completed,
            direction: VaultTransferDirection.fromVault,
            count: 0,
            opId: '',
            message: '未选择要移出的暗室照片',
          );
          _lastTransferResult = emptyRes;
          return (photos: const <PhotoItem>[], result: emptyRes);
        }

        final snapshotItems = _items;
        final previousPending = _pendingTransfers;
        final targets = snapshotItems
            .where((item) => idSet.contains(item.id))
            .toList(growable: false);
        if (targets.isEmpty) {
          const emptyRes = VaultTransferResult(
            status: VaultTransferOutcomeStatus.completed,
            direction: VaultTransferDirection.fromVault,
            count: 0,
            opId: '',
            message: '未找到目标暗室照片',
          );
          _lastTransferResult = emptyRes;
          return (photos: const <PhotoItem>[], result: emptyRes);
        }

        final explicitTarget = targetAlbumId?.trim();
        final resolvedExplicitTarget =
            (explicitTarget != null && explicitTarget.isNotEmpty)
            ? explicitTarget
            : null;
        final targetIds = targets.map((e) => e.id).toList(growable: false);
        final opId = _nextTransferOpId('out');
        final nowMs = DateTime.now().millisecondsSinceEpoch;
        final interactionsSnapshot = _buildRestoreInteractionsSnapshot(
          targets,
          voiceNotes: _voiceNotes,
        );
        final vaultCleanupNames = _collectVaultFileNames(targets);

        final stagedPaths = <String>[];
        final committedLocalTargetPaths = <String>[];
        final legacyDirectPaths = <String>[];
        final targetRestoreFiles = <Map<String, String>>[];
        final restoredEntries =
            <({VaultPhotoItem vaultItem, PhotoItem photo, String? bgmPath})>[];
        final decryptedBgmByVaultName = <String, String>{};

        var journalBegun = false;
        var pendingStateWritten = false;
        var publicSnapshotCommitted = false;

        try {
          // Step 1: 先写迁移意图日志，并在暗室加密态登记 pendingTransfer（保留原暗室条目与 .wyvm 不动）。
          final begun = await _service.beginTransferJournal(
            opId: opId,
            direction: VaultTransferDirection.fromVault,
            mode: currentMode,
            itemIds: targetIds,
            phase: 'staging',
          );
          if (!begun) {
            throw const VaultException(code: 'io_error');
          }
          journalBegun = true;
          _upsertLocalJournal(
            VaultTransferJournalEntry(
              opId: opId,
              direction: VaultTransferDirection.fromVault,
              mode: currentMode,
              phase: 'staging',
              itemIds: targetIds,
              createdAtMs: nowMs,
              updatedAtMs: nowMs,
            ),
          );
          _assertSessionActive(opEpoch);

          var pendingTx = VaultPendingTransfer(
            opId: opId,
            direction: VaultTransferDirection.fromVault,
            mode: currentMode,
            targetAlbumId: resolvedExplicitTarget,
            stagedItems: targets,
            interactionsSnapshot: interactionsSnapshot,
            vaultCleanupFileNames: vaultCleanupNames,
            createdAtMs: nowMs,
          );
          final pendingListStep1 = <VaultPendingTransfer>[
            ...previousPending.where((tx) => tx.opId != opId),
            pendingTx,
          ];
          final wroteIntent = await _service.writeVaultState(
            _encodeVaultStateJson(
              items: snapshotItems,
              pendingTransfers: pendingListStep1,
              pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
              voiceNotes: _voiceNotes,
            ),
          );
          if (!wroteIntent) {
            throw const VaultException(code: 'io_error');
          }
          pendingStateWritten = true;
          if (!_disposed && _sessionEpoch == opEpoch && isUnlocked) {
            _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
              pendingListStep1,
            );
          }
          _assertSessionActive(opEpoch);

          // Step 2: 逐张将媒体/实况/BGM 确定性解密至独立私有暂存区（保留原 .wyvm 密文）。
          for (final item in targets) {
            _assertSessionActive(opEpoch);
            final decryptedPhoto = await _service.stageDecryptFileFromVault(
              opId: opId,
              photoId: item.id,
              role: 'photo',
              vaultFileName: item.vaultFileName,
              targetDir: 'user_photos',
              targetExtension: _defaultPhotoExtension(),
            );
            if (decryptedPhoto.isLegacyDirect) {
              legacyDirectPaths.add(decryptedPhoto.targetPath);
            } else {
              stagedPaths.add(decryptedPhoto.stagedPath);
              targetRestoreFiles.add(<String, String>{
                'stagedPath': decryptedPhoto.stagedPath,
                'targetPath': decryptedPhoto.targetPath,
                'photoId': item.id,
                'role': 'photo',
              });
            }
            _assertSessionActive(opEpoch);

            String? restoredMotionPath;
            if (item.hasMotionVideo) {
              final decryptedMotion = await _service.stageDecryptFileFromVault(
                opId: opId,
                photoId: item.id,
                role: 'motion',
                vaultFileName: item.vaultMotionFileName!,
                targetDir: 'user_photos',
                targetExtension: 'motion.mp4',
              );
              restoredMotionPath = decryptedMotion.targetPath;
              if (decryptedMotion.isLegacyDirect) {
                legacyDirectPaths.add(decryptedMotion.targetPath);
              } else {
                stagedPaths.add(decryptedMotion.stagedPath);
                targetRestoreFiles.add(<String, String>{
                  'stagedPath': decryptedMotion.stagedPath,
                  'targetPath': decryptedMotion.targetPath,
                  'photoId': item.id,
                  'role': 'motion',
                });
              }
              _assertSessionActive(opEpoch);
            }

            String? restoredBgmPath;
            if (item.hasBgm) {
              final bgmVaultName = item.vaultBgmFileName!;
              restoredBgmPath = decryptedBgmByVaultName[bgmVaultName];
              if (restoredBgmPath == null) {
                final decryptedBgm = await _service.stageDecryptFileFromVault(
                  opId: opId,
                  photoId: 'bgm_${_safeRoleToken(bgmVaultName)}',
                  role: 'bgm',
                  vaultFileName: bgmVaultName,
                  targetDir: 'user_audio',
                  targetExtension: _sanitizeAudioExtension(item.bgmExtension),
                );
                restoredBgmPath = decryptedBgm.targetPath;
                decryptedBgmByVaultName[bgmVaultName] = restoredBgmPath;
                if (decryptedBgm.isLegacyDirect) {
                  legacyDirectPaths.add(decryptedBgm.targetPath);
                } else {
                  stagedPaths.add(decryptedBgm.stagedPath);
                  targetRestoreFiles.add(<String, String>{
                    'stagedPath': decryptedBgm.stagedPath,
                    'targetPath': decryptedBgm.targetPath,
                    'photoId': item.id,
                    'role': 'bgm',
                  });
                }
                _assertSessionActive(opEpoch);
              }
            }

            final restoredPhoto = _toPublicPhotoItem(
              item,
              restoredPhotoPath: decryptedPhoto.targetPath,
              restoredMotionPath: restoredMotionPath,
              restoredFileSizeBytes: decryptedPhoto.fileSizeBytes,
            );
            restoredEntries.add((
              vaultItem: item,
              photo: restoredPhoto,
              bgmPath: restoredBgmPath,
            ));
          }

          pendingTx = pendingTx.copyWith(
            targetRestoreFiles: targetRestoreFiles,
          );
          final pendingListStep2 = <VaultPendingTransfer>[
            ...previousPending.where((tx) => tx.opId != opId),
            pendingTx,
          ];
          _assertSessionActive(opEpoch);
          final wroteTargetMap = await _service.writeVaultState(
            _encodeVaultStateJson(
              items: snapshotItems,
              pendingTransfers: pendingListStep2,
              pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
              voiceNotes: _voiceNotes,
            ),
          );
          if (!wroteTargetMap) {
            throw const VaultException(code: 'io_error');
          }
          if (!_disposed && _sessionEpoch == opEpoch && isUnlocked) {
            _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
              pendingListStep2,
            );
          }

          final allTargetPaths = <String>[
            ...legacyDirectPaths,
            for (final f in targetRestoreFiles)
              if ((f['targetPath'] ?? '').isNotEmpty) f['targetPath']!,
          ];
          try {
            await _service.updateTransferJournal(
              opId: opId,
              phase: 'staging',
              stagingPaths: stagedPaths,
              cleanupPaths: allTargetPaths,
            );
          } catch (error) {
            _recordBestEffortError('from_vault_journal_staging', error);
          }

          // Step 3 (Commit Point): 原子移入正式目录 + 单次原子批量提交公开图库（携带 opId）。
          _assertSessionActive(opEpoch);
          if (targetRestoreFiles.isNotEmpty) {
            final movedTargets = await _service.commitStagedRestoredFiles(
              opId: opId,
              files: targetRestoreFiles,
            );
            committedLocalTargetPaths.addAll(movedTargets);
          }
          _assertSessionActive(opEpoch);

          final batchEntries = restoredEntries
              .map((entry) {
                final resolvedAlbumId =
                    resolvedExplicitTarget ?? entry.vaultItem.originalAlbumId;
                final fallbackTitle =
                    entry.vaultItem.originalAlbumTitle.trim().isNotEmpty
                    ? entry.vaultItem.originalAlbumTitle.trim()
                    : '恢复的回忆';
                return VaultRestorePhotoEntry(
                  photo: entry.photo,
                  targetAlbumId: resolvedAlbumId,
                  fallbackAlbumTitle: fallbackTitle,
                  bgmPath: entry.bgmPath,
                  bgmTitle: entry.vaultItem.vaultBgmTitle,
                );
              })
              .toList(growable: false);

          await libraryStore.restorePhotosFromVaultBatch(
            batchEntries,
            transferOpId: opId,
          );
          publicSnapshotCommitted = true;

          try {
            await _service.updateTransferJournal(
              opId: opId,
              phase: 'committed',
              stagingPaths: stagedPaths,
              cleanupPaths: allTargetPaths,
            );
          } catch (error) {
            _recordBestEffortError('from_vault_journal_committed', error);
          }
          _upsertLocalJournal(
            VaultTransferJournalEntry(
              opId: opId,
              direction: VaultTransferDirection.fromVault,
              mode: currentMode,
              phase: 'committed',
              itemIds: targetIds,
              stagingPaths: stagedPaths,
              cleanupPaths: allTargetPaths,
              createdAtMs: nowMs,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );

          // Step 4–6: 公开图库已提交，进入可幂等重放的收尾流水线（合并互动 -> 更新暗室索引 -> 删原 .wyvm）。
          final result = await _finalizeCommittedFromVaultTransfer(
            tx: pendingTx,
            libraryStore: libraryStore,
            interactionStore: interactionStore,
            opEpoch: opEpoch,
          );
          _lastTransferResult = result;
          _lastError = null;
          return (
            photos: List<PhotoItem>.unmodifiable(
              restoredEntries.map((e) => e.photo),
            ),
            result: result,
          );
        } catch (error) {
          final committed =
              publicSnapshotCommitted ||
              libraryStore.hasCommittedVaultTransferOp(opId);
          if (!committed) {
            // 公开图库提交前失败：彻底清除未提交的明文暂存与已搬入但未引用的明文文件，
            // 100% 保留原暗室记录与原 .wyvm 密文！
            final activePaths = libraryStore.collectAllActiveMediaPaths();
            final filesToClean = <String>{
              ...legacyDirectPaths,
              ...committedLocalTargetPaths,
            };
            for (final path in filesToClean) {
              if (activePaths.contains(path)) continue;
              try {
                await _mediaService.deleteLocalFile(path);
              } catch (error) {
                _recordBestEffortError('abort_from_vault_delete_plaintext', error);
              }
            }
            await _abortUncommittedFromVault(
              opId: opId,
              opEpoch: opEpoch,
              previousItems: snapshotItems,
              previousPending: previousPending,
              pendingStateWritten: pendingStateWritten,
              journalBegun: journalBegun,
            );
            _lastTransferResult = VaultTransferResult(
              status: VaultTransferOutcomeStatus.failed,
              direction: VaultTransferDirection.fromVault,
              count: 0,
              opId: opId,
              message: '移出隐私暗室未完成，原暗室记录已完整保留',
              errorCode: _extractErrorCode(error),
            );
            rethrow;
          }

          // 公开图库已提交，但互动合并/更新暗室索引/清理 .wyvm 中途被中断：
          // 保留日志与暗室 pendingTransfer 待重启/解锁自动重放，绝不伪造“迁移完成”！
          final inProgressResult = VaultTransferResult(
            status: VaultTransferOutcomeStatus.inProgress,
            direction: VaultTransferDirection.fromVault,
            count: targets.length,
            opId: opId,
            message: '移出暗室尚在处理中，将在重新解锁或下次启动后自动完成',
            errorCode: _extractErrorCode(error) ?? 'transfer_in_progress',
          );
          _lastTransferResult = inProgressResult;
          _lastError = inProgressResult.errorCode;
          if (rethrowOnPostCommitInterrupt) {
            rethrow;
          }
          return (
            photos: List<PhotoItem>.unmodifiable(
              restoredEntries.map((e) => e.photo),
            ),
            result: inProgressResult,
          );
        }
      },
    );
  }

  /// 冷启动对账（**暗室锁定态下安全执行**）：
  /// - 公开快照尚未提交（`!libraryStore.hasCommittedVaultTransferOp(opId)`）：立刻清理未提交的明文/密文暂存文件，
  ///   保留原公开库或原暗室记录，并完结未提交日志；
  /// - 公开快照已提交：对移入方向可先幂等清理公开互动与待删明文，涉及暗室密钥的步骤严格维持锁定态，
  ///   留待对应暗室解锁后由 [resumePendingTransfersIfUnlocked] 自动重放。
  Future<void> reconcilePendingTransfersOnStartup({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
  }) async {
    attachStores(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
    );
    if (_disposed) return;

    List<VaultTransferJournalEntry> journals;
    try {
      journals = await _service.readTransferJournals();
    } catch (_) {
      journals = const <VaultTransferJournalEntry>[];
    }

    if (journals.isEmpty) {
      _journalEntries = const <VaultTransferJournalEntry>[];
      if (libraryStore.hasUnheldPendingFileDeletions) {
        try {
          await libraryStore.flushPendingFileDeletionsNow();
        } catch (error) {
          _recordBestEffortError('reconcile_flush_deletions_empty', error);
        }
      }
      if (isUnlocked) {
        await resumePendingTransfersIfUnlocked(
          libraryStore: libraryStore,
          interactionStore: interactionStore,
        );
      } else {
        _safeNotify();
      }
      return;
    }

    final remaining = <VaultTransferJournalEntry>[];
    final activePaths = libraryStore.collectAllActiveMediaPaths();
    var hasUnpublishedToVault = false;

    for (final entry in journals) {
      if (_disposed) return;
      final isPublicCommitted = libraryStore.hasCommittedVaultTransferOp(
        entry.opId,
      );

      if (!isPublicCommitted) {
        // 公开快照未提交：清理私有暂存（明文或密文）及任何未引用的半成品移出文件。
        try {
          await _service.cleanupStagedTransferFiles(entry.opId);
        } catch (error) {
          _recordBestEffortError('reconcile_cleanup_staged', error);
        }

        if (entry.direction == VaultTransferDirection.fromVault) {
          var plaintextCleanupFailed = false;
          for (final path in entry.cleanupPaths) {
            if (activePaths.contains(path)) continue;
            try {
              final deleted = await _mediaService.deleteLocalFile(path);
              if (!deleted) {
                plaintextCleanupFailed = true;
                _recordBestEffortError(
                  'reconcile_cleanup_plaintext',
                  const VaultException(code: 'delete_failed'),
                );
              }
            } catch (error) {
              plaintextCleanupFailed = true;
              _recordBestEffortError('reconcile_cleanup_plaintext', error);
            }
          }
          if (plaintextCleanupFailed) {
            remaining.add(entry);
          } else {
            final completed = await _tryCompleteJournalPersistently(entry.opId);
            if (!completed.ok) {
              remaining.add(entry);
            }
          }
        } else {
          // 移入未提交：暂存已清理，完结公开日志（下次解锁对应暗室时会自动清除暗室里的过期 pendingTransfer）。
          final completed = await _tryCompleteJournalPersistently(entry.opId);
          if (!completed.ok) {
            remaining.add(entry);
          }
        }
      } else {
        // 公开快照已提交：
        if (entry.direction == VaultTransferDirection.toVault) {
          // 无需暗室密钥的公开侧隐私收尾可先行幂等执行：立即移除公开明文互动。
          if (entry.itemIds.isNotEmpty) {
            try {
              await interactionStore.removeInteractionsForPhotoIds(
                entry.itemIds,
              );
            } catch (error) {
              _recordBestEffortError('reconcile_remove_interactions', error);
            }
          }
          if (entry.phase == 'completed') {
            // 暗室正式索引已确认发布，仅剩独享源明文清理：解除本 opId 的 hold 并冲刷，全清则安全完结日志。
            var cleanupDone =
                entry.cleanupPaths.isEmpty &&
                !libraryStore.hasPendingFileDeletions;
            if (!cleanupDone) {
              try {
                cleanupDone = await libraryStore.flushPendingFileDeletionsNow(
                  releaseVaultOpId: entry.opId,
                );
              } catch (_) {
                cleanupDone = false;
              }
            }
            if (cleanupDone) {
              final completed = await _tryCompleteJournalPersistently(
                entry.opId,
              );
              if (completed.ok) {
                continue;
              }
            }
          } else {
            // 暗室正式索引尚未发布：严格等待对应暗室解锁并完成索引发布后再解除 hold 清独享源明文，绝不提前删源图。
            hasUnpublishedToVault = true;
          }
        }
        // 涉及暗室密钥的步骤（发布/更新加密索引、删原 .wyvm、读加密互动快照）严格等待对应模式解锁后重放。
        remaining.add(entry);
      }
    }

    _journalEntries = List<VaultTransferJournalEntry>.unmodifiable(remaining);
    if (!hasUnpublishedToVault && libraryStore.hasUnheldPendingFileDeletions) {
      try {
        await libraryStore.flushPendingFileDeletionsNow();
      } catch (error) {
        _recordBestEffortError('reconcile_flush_deletions', error);
      }
    }
    if (isUnlocked) {
      await resumePendingTransfersIfUnlocked(
        libraryStore: libraryStore,
        interactionStore: interactionStore,
      );
    } else {
      _safeNotify();
    }
  }

  /// 在暗室处于解锁态时重放当前模式的全部未完成迁移事务（100% 幂等，支持连续调用多次）。
  Future<void> resumePendingTransfersIfUnlocked({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
  }) async {
    attachStores(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
    );
    if (!isUnlocked || _disposed) return;
    final opEpoch = _sessionEpoch;
    await _resumePendingTransfersInternal(
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      opEpoch: opEpoch,
    );
  }

  Future<void> _autoResumeBoundStoresBestEffort(int expectedEpoch) async {
    final lib = _boundLibraryStore;
    final inter = _boundInteractionStore;
    if (lib == null || inter == null) return;
    if (_disposed || !isUnlocked || _sessionEpoch != expectedEpoch) return;
    try {
      await _resumePendingTransfersInternal(
        libraryStore: lib,
        interactionStore: inter,
        opEpoch: expectedEpoch,
      );
    } catch (_) {
      // 自动重放遇短暂错误（如磁盘仍满）保持 pending 状态不阻断解锁。
    }
  }

  Future<void> _resumePendingTransfersInternal({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required int opEpoch,
  }) async {
    if (_disposed || !isUnlocked || _sessionEpoch != opEpoch) return;
    final currentMode = activeMode;

    try {
      final latestJournals = await _service.readTransferJournals();
      if (_disposed || _sessionEpoch != opEpoch || !isUnlocked) return;
      _journalEntries = latestJournals;
    } catch (error) {
      _recordBestEffortError('resume_read_journals', error);
    }

    // 1. 重放当前模式暗室加密态中登记的 pendingTransfers。
    final pendingSnapshot = List<VaultPendingTransfer>.of(_pendingTransfers);
    for (final tx in pendingSnapshot) {
      if (_disposed || _sessionEpoch != opEpoch || !isUnlocked) return;
      if (tx.mode != VaultMode.none && tx.mode != currentMode) continue;

      final isPublicCommitted = libraryStore.hasCommittedVaultTransferOp(
        tx.opId,
      );

      if (!isPublicCommitted) {
        // 未提交公开图库 -> 幂等回滚清理暂存并从暗室移除该 pendingTransfer。
        try {
          await _service.cleanupStagedTransferFiles(tx.opId);
        } catch (error) {
          _recordBestEffortError('resume_cleanup_staged', error);
        }
        if (tx.direction == VaultTransferDirection.fromVault) {
          final activePaths = libraryStore.collectAllActiveMediaPaths();
          for (final fileEntry in tx.targetRestoreFiles) {
            final target = fileEntry['targetPath'];
            if (target != null &&
                target.isNotEmpty &&
                !activePaths.contains(target)) {
              try {
                await _mediaService.deleteLocalFile(target);
              } catch (error) {
                _recordBestEffortError('resume_cleanup_plaintext', error);
              }
            }
          }
        }
        if (_disposed || _sessionEpoch != opEpoch || !isUnlocked) return;
        final remainingPending = _pendingTransfers
            .where((item) => item.opId != tx.opId)
            .toList(growable: false);
        final wrote = await _service.writeVaultState(
          _encodeVaultStateJson(
            items: _items,
            pendingTransfers: remainingPending,
            pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
            voiceNotes: _voiceNotes,
          ),
        );
        if (wrote && !_disposed && _sessionEpoch == opEpoch && isUnlocked) {
          _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
            remainingPending,
          );
        }
        try {
          await _service.completeTransferJournal(tx.opId);
        } catch (error) {
          _recordBestEffortError('resume_complete_journal', error);
        }
        _removeLocalJournal(tx.opId);
        continue;
      }

      // 公开图库已提交 -> 幂等向前收尾。
      if (tx.direction == VaultTransferDirection.toVault) {
        final res = await _finalizeCommittedToVaultTransfer(
          tx: tx,
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          opEpoch: opEpoch,
        );
        _lastTransferResult = res;
      } else {
        final res = await _finalizeCommittedFromVaultTransfer(
          tx: tx,
          libraryStore: libraryStore,
          interactionStore: interactionStore,
          opEpoch: opEpoch,
        );
        _lastTransferResult = res;
      }
    }

    // 2. 处理暗室索引已发布完毕、仅剩公开日志与待删明文清理的残留 journal（例如上次删源文件失败）。
    final residualJournals = List<VaultTransferJournalEntry>.of(
      _journalEntries,
    );
    final activePendingIds = _pendingTransfers.map((t) => t.opId).toSet();
    for (final entry in residualJournals) {
      if (_disposed || _sessionEpoch != opEpoch || !isUnlocked) return;
      if (activePendingIds.contains(entry.opId)) continue;
      if (entry.mode != VaultMode.none && entry.mode != currentMode) continue;

      final isPublicCommitted = libraryStore.hasCommittedVaultTransferOp(
        entry.opId,
      );
      if (!isPublicCommitted) {
        try {
          await _service.cleanupStagedTransferFiles(entry.opId);
        } catch (error) {
          _recordBestEffortError('residual_cleanup_staged', error);
        }
        final completed = await _tryCompleteJournalPersistently(entry.opId);
        if (completed.ok) {
          _removeLocalJournal(entry.opId);
        }
        continue;
      }

      if (entry.direction == VaultTransferDirection.toVault) {
        if (entry.itemIds.isNotEmpty) {
          await interactionStore.removeInteractionsForPhotoIds(entry.itemIds);
        }
        final allItemsPublished = entry.itemIds.every(
          (id) => _items.any((item) => item.id == id),
        );
        if (entry.phase == 'completed' || allItemsPublished) {
          if (entry.phase != 'completed') {
            final marked = await _tryMarkJournalPhasePersistently(
              opId: entry.opId,
              phase: 'completed',
              cleanupPaths: entry.cleanupPaths,
            );
            if (!marked.ok) {
              _lastTransferResult = VaultTransferResult(
                status: VaultTransferOutcomeStatus.inProgress,
                direction: VaultTransferDirection.toVault,
                count: entry.itemIds.length,
                opId: entry.opId,
                message: '已加密移入暗室，事务日志同步尚在处理中',
                pendingPlaintextCleanup: true,
                errorCode: marked.errorCode,
              );
              continue;
            }
            _upsertLocalJournal(
              VaultTransferJournalEntry(
                opId: entry.opId,
                direction: VaultTransferDirection.toVault,
                mode: entry.mode,
                phase: 'completed',
                itemIds: entry.itemIds,
                cleanupPaths: entry.cleanupPaths,
                createdAtMs: entry.createdAtMs,
                updatedAtMs: DateTime.now().millisecondsSinceEpoch,
              ),
            );
          }
          final allDeleted = await libraryStore.flushPendingFileDeletionsNow(
            releaseVaultOpId: entry.opId,
          );
          if (allDeleted) {
            final completed = await _tryCompleteJournalPersistently(entry.opId);
            if (completed.ok) {
              _removeLocalJournal(entry.opId);
              _lastTransferResult = VaultTransferResult(
                status: VaultTransferOutcomeStatus.completed,
                direction: VaultTransferDirection.toVault,
                count: entry.itemIds.length,
                opId: entry.opId,
                message: '已移入隐私暗室并完成原文件清理',
                pendingPlaintextCleanup: false,
              );
            } else {
              _lastTransferResult = VaultTransferResult(
                status: VaultTransferOutcomeStatus.inProgress,
                direction: VaultTransferDirection.toVault,
                count: entry.itemIds.length,
                opId: entry.opId,
                message: '已加密移入暗室，事务收尾尚在处理中',
                pendingPlaintextCleanup: false,
                errorCode: completed.errorCode,
              );
            }
          } else {
            _lastTransferResult = VaultTransferResult(
              status: VaultTransferOutcomeStatus.inProgress,
              direction: VaultTransferDirection.toVault,
              count: entry.itemIds.length,
              opId: entry.opId,
              message: '已加密移入暗室，原文件清理尚在处理中',
              pendingPlaintextCleanup: true,
            );
          }
        }
      } else {
        if (entry.phase != 'completed') {
          final marked = await _tryMarkJournalPhasePersistently(
            opId: entry.opId,
            phase: 'completed',
            cleanupPaths: entry.cleanupPaths,
          );
          if (!marked.ok) {
            _lastTransferResult = VaultTransferResult(
              status: VaultTransferOutcomeStatus.inProgress,
              direction: VaultTransferDirection.fromVault,
              count: entry.itemIds.length,
              opId: entry.opId,
              message: '已移出暗室，事务日志同步尚在处理中',
              errorCode: marked.errorCode,
            );
            continue;
          }
          _upsertLocalJournal(
            VaultTransferJournalEntry(
              opId: entry.opId,
              direction: VaultTransferDirection.fromVault,
              mode: entry.mode,
              phase: 'completed',
              itemIds: entry.itemIds,
              cleanupPaths: entry.cleanupPaths,
              createdAtMs: entry.createdAtMs,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
            ),
          );
        }
        final cleanup = await _flushPendingVaultMediaDeletions(
          opEpoch: opEpoch,
        );
        if (cleanup.allCleared) {
          final completed = await _tryCompleteJournalPersistently(entry.opId);
          if (completed.ok) {
            _removeLocalJournal(entry.opId);
            _lastTransferResult = VaultTransferResult(
              status: VaultTransferOutcomeStatus.completed,
              direction: VaultTransferDirection.fromVault,
              count: entry.itemIds.length,
              opId: entry.opId,
              message: '已移出暗室并完成原加密文件清理',
            );
          } else {
            _lastTransferResult = VaultTransferResult(
              status: VaultTransferOutcomeStatus.inProgress,
              direction: VaultTransferDirection.fromVault,
              count: entry.itemIds.length,
              opId: entry.opId,
              message: '已移出暗室，事务收尾尚在处理中',
              errorCode: completed.errorCode,
            );
          }
        } else {
          _lastTransferResult = VaultTransferResult(
            status: VaultTransferOutcomeStatus.inProgress,
            direction: VaultTransferDirection.fromVault,
            count: entry.itemIds.length,
            opId: entry.opId,
            message: '已移出暗室，原加密文件清理尚在处理中',
            errorCode: cleanup.lastErrorCode ?? 'transfer_in_progress',
          );
        }
      }
    }

    // 3. 兜底冲刷当前模式的待回收原 `.wyvm` 队列与公开库遗留待删明文队列
    // （公开待删明文仅当所有模式均无未发布暗室索引的移入事务时安全执行；
    //   暗室原密文仅当当前模式无尚未确认 phase='completed' 的移出日志时安全执行）。
    final hasAnyUnconfirmedFromVault = _journalEntries.any(
      (entry) =>
          entry.direction == VaultTransferDirection.fromVault &&
          entry.phase != 'completed' &&
          (entry.mode == VaultMode.none || entry.mode == currentMode) &&
          libraryStore.hasCommittedVaultTransferOp(entry.opId),
    );
    if (!hasAnyUnconfirmedFromVault && _pendingVaultMediaDeletions.isNotEmpty) {
      await _flushPendingVaultMediaDeletions(opEpoch: opEpoch);
    }
    final hasAnyUnpublishedToVault = _journalEntries.any(
      (entry) =>
          entry.direction == VaultTransferDirection.toVault &&
          entry.phase != 'completed' &&
          libraryStore.hasCommittedVaultTransferOp(entry.opId),
    );
    if (!hasAnyUnpublishedToVault &&
        libraryStore.hasUnheldPendingFileDeletions) {
      try {
        await libraryStore.flushPendingFileDeletionsNow();
      } catch (error) {
        _recordBestEffortError('resume_flush_deletions', error);
      }
    }

    _safeNotify();
  }

  /// 移入已提交后的可重放收尾（Step 4 移互动 -> Step 5 发布密文与索引 -> Step 6 清独享明文与完结日志）。
  Future<VaultTransferResult> _finalizeCommittedToVaultTransfer({
    required VaultPendingTransfer tx,
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required int opEpoch,
  }) async {
    final movedIds = tx.stagedItems.map((p) => p.id).toList(growable: false);

    // Step 4: 幂等持久化移除公开互动（落盘失败则抛出进入可重放态，绝不静默残留明文悄悄话）。
    if (movedIds.isNotEmpty) {
      await interactionStore.removeInteractionsForPhotoIds(movedIds);
    }

    // Step 5: 校验暗室仍处于同一解锁会话 -> 原子发布暂存密文 -> 正式发布暗室索引并移除 pendingTransfer。
    _assertSessionActive(opEpoch);
    final vaultFileNames = _collectVaultFileNames(tx.stagedItems);
    final publishedFiles = await _service.publishStagedVaultFiles(
      opId: tx.opId,
      vaultFileNames: vaultFileNames,
    );
    if (!publishedFiles) {
      throw const VaultException(code: 'io_error');
    }
    _assertSessionActive(opEpoch);

    final incomingVoiceNotes = _extractVoiceNotesFromSnapshot(
      tx.interactionsSnapshot,
    );
    final encryptedVoiceNotes = <String, VoiceNoteAttachment>{};
    for (final entry in incomingVoiceNotes.entries) {
      _assertSessionActive(opEpoch);
      final enc = await _encryptVoiceToVault(
        voiceFileName: entry.value.voiceFileName,
        vaultId: entry.key,
        deleteSource: false,
      );
      if (enc.ok) {
        encryptedVoiceNotes[entry.key] = entry.value;
      } else if (enc.unsupported) {
        // 无原生插件的纯 Dart 单测环境保留元数据兼容，但绝不误删公开语音文件
        encryptedVoiceNotes[entry.key] = entry.value;
      } else {
        throw VaultException(
          code: enc.errorCode ?? 'io_error',
          message: '加密留声语音至暗室失败，已保留原语音以便重试',
        );
      }
    }

    final movedIdSet = movedIds.toSet();
    final publishedItems = <VaultPhotoItem>[
      ...tx.stagedItems,
      ..._items.where((existing) => !movedIdSet.contains(existing.id)),
    ];
    final publishedVoiceNotes = Map<String, VoiceNoteAttachment>.of(_voiceNotes)
      ..addAll(encryptedVoiceNotes);
    final remainingPending = _pendingTransfers
        .where((item) => item.opId != tx.opId)
        .toList(growable: false);
    final persistedState = await _service.writeVaultState(
      _encodeVaultStateJson(
        items: publishedItems,
        pendingTransfers: remainingPending,
        pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
        voiceNotes: publishedVoiceNotes,
      ),
    );
    if (!persistedState) {
      throw const VaultException(code: 'io_error');
    }

    if (!_disposed && _sessionEpoch == opEpoch && isUnlocked) {
      _items = List<VaultPhotoItem>.unmodifiable(publishedItems);
      _voiceNotes = Map<String, VoiceNoteAttachment>.unmodifiable(
        publishedVoiceNotes,
      );
      _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
        remainingPending,
      );
    }
    if (encryptedVoiceNotes.isNotEmpty) {
      final remainingPublicVoiceFiles = interactionStore.allVoiceFileNames;
      for (final voice in encryptedVoiceNotes.values) {
        unawaited(
          VoiceNoteService.instance.deleteVoiceFileIfUnreferenced(
            voice.voiceFileName,
            referencedFileNames: remainingPublicVoiceFiles,
          ),
        );
      }
    }
    _evictAllImageCaches();

    // 暗室正式索引已落盘确认：必须先将公开日志阶段原子推进至原生标准阶段 'completed'，
    // 确认落盘成功后才允许更新内存阶段与释放源明文删除锁，严禁吞错导致内存与磁盘分叉。
    final phaseUpdate = await _tryMarkJournalPhasePersistently(
      opId: tx.opId,
      phase: 'completed',
      cleanupPaths: tx.sourcePlaintextPaths,
    );
    if (!phaseUpdate.ok) {
      return VaultTransferResult(
        status: VaultTransferOutcomeStatus.inProgress,
        direction: VaultTransferDirection.toVault,
        count: tx.stagedItems.length,
        opId: tx.opId,
        message: '已移入隐私暗室，原文件清理尚在处理中',
        pendingPlaintextCleanup: tx.sourcePlaintextPaths.isNotEmpty,
        errorCode: phaseUpdate.errorCode,
      );
    }
    _upsertLocalJournal(
      VaultTransferJournalEntry(
        opId: tx.opId,
        direction: VaultTransferDirection.toVault,
        mode: tx.mode,
        phase: 'completed',
        itemIds: movedIds,
        cleanupPaths: tx.sourcePlaintextPaths,
        createdAtMs: tx.createdAtMs,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );

    // Step 6: 通过持久化 `_pendingFileDeletions` 队列清理独享源明文（删除前复核公开/回收站引用）。
    if (tx.sourcePlaintextPaths.isEmpty) {
      // 本次移入的媒体全部存在其他公开/回收站共享引用，无须删除任何源文件。
      final completed = await _tryCompleteJournalPersistently(tx.opId);
      if (!completed.ok) {
        return VaultTransferResult(
          status: VaultTransferOutcomeStatus.inProgress,
          direction: VaultTransferDirection.toVault,
          count: tx.stagedItems.length,
          opId: tx.opId,
          message: '已移入隐私暗室，事务日志收尾尚在处理中',
          pendingPlaintextCleanup: false,
          errorCode: completed.errorCode,
        );
      }
      _removeLocalJournal(tx.opId);
      return VaultTransferResult(
        status: VaultTransferOutcomeStatus.completed,
        direction: VaultTransferDirection.toVault,
        count: tx.stagedItems.length,
        opId: tx.opId,
        message: '已移入隐私暗室',
        pendingPlaintextCleanup: false,
      );
    }

    final allDeleted = await libraryStore.flushPendingFileDeletionsNow(
      releaseVaultOpId: tx.opId,
    );
    if (allDeleted) {
      final completed = await _tryCompleteJournalPersistently(tx.opId);
      if (!completed.ok) {
        return VaultTransferResult(
          status: VaultTransferOutcomeStatus.inProgress,
          direction: VaultTransferDirection.toVault,
          count: tx.stagedItems.length,
          opId: tx.opId,
          message: '已移入隐私暗室，事务日志收尾尚在处理中',
          pendingPlaintextCleanup: false,
          errorCode: completed.errorCode,
        );
      }
      _removeLocalJournal(tx.opId);
      return VaultTransferResult(
        status: VaultTransferOutcomeStatus.completed,
        direction: VaultTransferDirection.toVault,
        count: tx.stagedItems.length,
        opId: tx.opId,
        message: '已移入隐私暗室',
        pendingPlaintextCleanup: false,
      );
    }

    // 若源明文删除失败，保留日志与 `_pendingFileDeletions`，明确向 UI 汇报“尚在处理中”。
    return VaultTransferResult(
      status: VaultTransferOutcomeStatus.inProgress,
      direction: VaultTransferDirection.toVault,
      count: tx.stagedItems.length,
      opId: tx.opId,
      message: '已移入隐私暗室，原文件清理尚在处理中',
      pendingPlaintextCleanup: true,
    );
  }

  /// 移出已提交后的可重放收尾（Step 4 按 opId 幂等合并互动 -> Step 5 单次原子移除暗室索引/pendingTransfer
  /// 并将无引用原 `.wyvm` 排队持久化进 `pendingVaultMediaDeletions` -> Step 6 冲刷密文回收并完结日志）。
  Future<VaultTransferResult> _finalizeCommittedFromVaultTransfer({
    required VaultPendingTransfer tx,
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    required int opEpoch,
  }) async {
    // 幂等补齐：若重启前刚写完公开快照但暂存尚有未移完的正式文件，先幂等收口。
    if (tx.targetRestoreFiles.isNotEmpty) {
      try {
        await _service.commitStagedRestoredFiles(
          opId: tx.opId,
          files: tx.targetRestoreFiles,
        );
      } catch (error) {
        _recordBestEffortError('finalize_commit_staged_restored', error);
      }
    }

    // Step 4: 按原始 ID 与 opId 严格幂等合并去重公开互动（先以 deleteVaultFile=false 解密还原附带留声文件至 user_voice/，
    // 校验全部解密成功且公开互动与暗室索引均落盘后再删除原 .wyvm 密文，彻底消除语音丢失风险）。
    final restoringVoiceNotes = _extractVoiceNotesFromSnapshot(
      tx.interactionsSnapshot,
    );
    final decryptedVoiceVaultIds = <String>[];
    for (final entry in restoringVoiceNotes.entries) {
      _assertSessionActive(opEpoch);
      final dec = await _decryptVoiceFromVaultToPublic(
        vaultId: entry.key,
        voiceFileName: entry.value.voiceFileName,
        deleteVaultFile: false,
      );
      if (dec.ok) {
        decryptedVoiceVaultIds.add(entry.key);
      } else if (!dec.unsupported) {
        throw VaultException(
          code: dec.errorCode ?? 'io_error',
          message: '解密暗室留声语音失败，已保留暗室密文以便重试',
        );
      }
    }
    if (tx.interactionsSnapshot.isNotEmpty) {
      await interactionStore.importInteractions(
        tx.interactionsSnapshot,
        transferOpId: tx.opId,
      );
    }

    // Step 5: 双方状态确认前先在单次 writeVaultState 原子移除已迁出条目、附带语音元数据与 pendingTransfer，
    // 并将不再被剩余条目或挂起迁移引用的原 .wyvm 持久化入 pendingVaultMediaDeletions 队列。
    _assertSessionActive(opEpoch);
    final migratedIds = tx.stagedItems.map((e) => e.id).toSet();
    final remainingItems = _items
        .where((item) => !migratedIds.contains(item.id))
        .toList(growable: false);
    final remainingVoiceNotes = Map<String, VoiceNoteAttachment>.of(_voiceNotes)
      ..removeWhere((key, _) => migratedIds.contains(key) || restoringVoiceNotes.containsKey(key));
    final remainingPendingWithoutTx = _pendingTransfers
        .where((item) => item.opId != tx.opId)
        .toList(growable: false);

    final activeVaultFiles = _collectActiveVaultFileNames(
      remaining: remainingItems,
      remainingPending: remainingPendingWithoutTx,
    );
    final rawCandidates = tx.vaultCleanupFileNames.isNotEmpty
        ? tx.vaultCleanupFileNames
        : _collectVaultFileNames(tx.stagedItems);
    final nextPendingDeletions = <String>[..._pendingVaultMediaDeletions];
    final existingSet = nextPendingDeletions.toSet();
    for (final rawName in rawCandidates) {
      final name = rawName.trim();
      if (name.isEmpty || activeVaultFiles.contains(name)) continue;
      if (existingSet.add(name)) {
        nextPendingDeletions.add(name);
      }
    }

    final persisted = await _service.writeVaultState(
      _encodeVaultStateJson(
        items: remainingItems,
        pendingTransfers: remainingPendingWithoutTx,
        pendingVaultMediaDeletions: nextPendingDeletions,
        voiceNotes: remainingVoiceNotes,
      ),
    );
    if (!persisted) {
      throw const VaultException(code: 'io_error');
    }
    if (!_disposed && _sessionEpoch == opEpoch && isUnlocked) {
      _items = List<VaultPhotoItem>.unmodifiable(remainingItems);
      _voiceNotes = Map<String, VoiceNoteAttachment>.unmodifiable(
        remainingVoiceNotes,
      );
      _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
        remainingPendingWithoutTx,
      );
      _pendingVaultMediaDeletions = List<String>.unmodifiable(
        nextPendingDeletions,
      );
    }
    // R-05 (B-02)：必须先确认事务日志 phase='completed' 落盘成功，再执行原 `.wyvm` 密文与暗室语音回收；
    // 若日志持久化失败，保留全部原密文在持久化待删队列中并返回 inProgress 待下次解锁/重启幂等重放。
    final phaseUpdate = await _tryMarkJournalPhasePersistently(
      opId: tx.opId,
      phase: 'completed',
    );
    if (!phaseUpdate.ok) {
      return VaultTransferResult(
        status: VaultTransferOutcomeStatus.inProgress,
        direction: VaultTransferDirection.fromVault,
        count: tx.stagedItems.length,
        opId: tx.opId,
        message: '已移出暗室，事务日志同步尚在处理中',
        errorCode: phaseUpdate.errorCode ?? 'transfer_in_progress',
      );
    }
    _upsertLocalJournal(
      VaultTransferJournalEntry(
        opId: tx.opId,
        direction: VaultTransferDirection.fromVault,
        mode: tx.mode,
        phase: 'completed',
        itemIds: tx.stagedItems.map((e) => e.id).toList(growable: false),
        createdAtMs: tx.createdAtMs,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    for (final vaultId in decryptedVoiceVaultIds) {
      if (!remainingVoiceNotes.containsKey(vaultId)) {
        await _deleteVaultVoiceBestEffort(vaultId);
      }
    }

    // Step 6: 双方状态与 completed 日志均确认落盘后，按持久化队列回收原 .wyvm 密文；任一失败保留队列与日志返 inProgress 待重放。
    final cleanup = await _flushPendingVaultMediaDeletions(opEpoch: opEpoch);
    if (!cleanup.allCleared) {
      return VaultTransferResult(
        status: VaultTransferOutcomeStatus.inProgress,
        direction: VaultTransferDirection.fromVault,
        count: tx.stagedItems.length,
        opId: tx.opId,
        message: '已移出暗室，原加密文件清理尚在处理中',
        errorCode: cleanup.lastErrorCode ?? 'transfer_in_progress',
      );
    }

    final completed = await _tryCompleteJournalPersistently(tx.opId);
    if (!completed.ok) {
      return VaultTransferResult(
        status: VaultTransferOutcomeStatus.inProgress,
        direction: VaultTransferDirection.fromVault,
        count: tx.stagedItems.length,
        opId: tx.opId,
        message: '已移出暗室，事务日志收尾尚在处理中',
        errorCode: completed.errorCode,
      );
    }
    _removeLocalJournal(tx.opId);

    return VaultTransferResult(
      status: VaultTransferOutcomeStatus.completed,
      direction: VaultTransferDirection.fromVault,
      count: tx.stagedItems.length,
      opId: tx.opId,
      message: '已移出暗室并还原至相册',
    );
  }

  Future<({bool ok, String? errorCode})> _tryMarkJournalPhasePersistently({
    required String opId,
    required String phase,
    List<String>? stagingPaths,
    List<String>? cleanupPaths,
  }) async {
    try {
      final ok = await _service.updateTransferJournal(
        opId: opId,
        phase: phase,
        stagingPaths: stagingPaths,
        cleanupPaths: cleanupPaths,
      );
      if (!ok) {
        DiagnosticLogService.instance.record(
          module: 'vault_store',
          action: 'update_transfer_journal',
          code: 'io_error',
        );
        return (ok: false, errorCode: 'io_error');
      }
      return (ok: true, errorCode: null);
    } catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        _extractErrorCode(error) ?? 'io_error',
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'vault_store',
        action: 'update_transfer_journal',
        code: code,
      );
      return (ok: false, errorCode: code);
    }
  }

  Future<({bool ok, String? errorCode})> _tryCompleteJournalPersistently(
    String opId,
  ) async {
    try {
      final ok = await _service.completeTransferJournal(opId);
      if (!ok) {
        DiagnosticLogService.instance.record(
          module: 'vault_store',
          action: 'complete_transfer_journal',
          code: 'io_error',
        );
        return (ok: false, errorCode: 'io_error');
      }
      return (ok: true, errorCode: null);
    } catch (error) {
      final code = DiagnosticLogService.sanitizeToken(
        _extractErrorCode(error) ?? 'io_error',
        fallback: 'io_error',
      );
      DiagnosticLogService.instance.record(
        module: 'vault_store',
        action: 'complete_transfer_journal',
        code: code,
      );
      return (ok: false, errorCode: code);
    }
  }

  /// 冲刷持久化 `pendingVaultMediaDeletions` 队列：
  /// 逐项复核当前暗室条目与待迁移事务均无有效引用后调用 `deleteVaultMedia`；
  /// 仅当返回 `true` 且无异常时出队并持久化更新，失败项严格保留供重启解锁重放。
  Future<({bool allCleared, String? lastErrorCode})>
  _flushPendingVaultMediaDeletions({required int opEpoch}) async {
    if (_pendingVaultMediaDeletions.isEmpty) {
      return (allCleared: true, lastErrorCode: null);
    }
    if (_disposed || _sessionEpoch != opEpoch || !isUnlocked) {
      return (allCleared: false, lastErrorCode: 'vault_locked');
    }

    final snapshotQueue = List<String>.of(_pendingVaultMediaDeletions);
    final activeVaultFiles = _collectActiveVaultFileNames(
      remaining: _items,
      remainingPending: _pendingTransfers,
    );

    final remaining = <String>[];
    var changed = false;
    String? lastErrorCode;

    for (var i = 0; i < snapshotQueue.length; i++) {
      final fileName = snapshotQueue[i];
      if (fileName.trim().isEmpty || activeVaultFiles.contains(fileName)) {
        changed = true;
        continue;
      }
      if (_disposed || _sessionEpoch != opEpoch || !isUnlocked) {
        remaining.addAll(snapshotQueue.sublist(i));
        lastErrorCode ??= 'vault_locked';
        break;
      }
      try {
        final deleted = await _service.deleteVaultMedia(fileName);
        if (deleted) {
          changed = true;
        } else {
          remaining.add(fileName);
          lastErrorCode ??= 'io_error';
        }
      } catch (error) {
        final code = _extractErrorCode(error) ?? 'io_error';
        lastErrorCode ??= code;
        if (code == 'vault_locked') {
          remaining.addAll(snapshotQueue.sublist(i));
          break;
        }
        remaining.add(fileName);
      }
    }

    if (changed && !_disposed && _sessionEpoch == opEpoch && isUnlocked) {
      try {
        final persisted = await _service.writeVaultState(
          _encodeVaultStateJson(
            items: _items,
            pendingTransfers: _pendingTransfers,
            pendingVaultMediaDeletions: remaining,
            voiceNotes: _voiceNotes,
          ),
        );
        if (persisted && !_disposed && _sessionEpoch == opEpoch && isUnlocked) {
          _pendingVaultMediaDeletions = List<String>.unmodifiable(remaining);
        } else {
          return (
            allCleared: false,
            lastErrorCode: lastErrorCode ?? 'io_error',
          );
        }
      } catch (error) {
        return (
          allCleared: false,
          lastErrorCode: lastErrorCode ?? _extractErrorCode(error) ?? 'io_error',
        );
      }
    }

    return (
      allCleared: _pendingVaultMediaDeletions.isEmpty,
      lastErrorCode: lastErrorCode,
    );
  }

  Future<void> _abortUncommittedToVault({
    required String opId,
    required int opEpoch,
    required List<VaultPhotoItem> previousItems,
    required List<VaultPendingTransfer> previousPending,
    required bool pendingStateWritten,
    required bool journalBegun,
    required List<String> legacyDirectVaultFiles,
  }) async {
    try {
      await _service.cleanupStagedTransferFiles(opId);
    } catch (error) {
      _recordBestEffortError('abort_to_vault_cleanup_staged', error);
    }

    if (legacyDirectVaultFiles.isNotEmpty) {
      await _rollbackCreatedVaultFiles(legacyDirectVaultFiles);
    }

    if (pendingStateWritten &&
        !_disposed &&
        _sessionEpoch == opEpoch &&
        isUnlocked) {
      try {
        final rolledBack = await _service.writeVaultState(
          _encodeVaultStateJson(
            items: previousItems,
            pendingTransfers: previousPending,
            pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
            voiceNotes: _voiceNotes,
          ),
        );
        if (rolledBack) {
          _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
            previousPending,
          );
        }
      } catch (error) {
        _recordBestEffortError('abort_to_vault_write_state', error);
      }
    }

    if (journalBegun) {
      try {
        await _service.completeTransferJournal(opId);
      } catch (error) {
        _recordBestEffortError('abort_to_vault_complete_journal', error);
      }
      _removeLocalJournal(opId);
    }
  }

  Future<void> _abortUncommittedFromVault({
    required String opId,
    required int opEpoch,
    required List<VaultPhotoItem> previousItems,
    required List<VaultPendingTransfer> previousPending,
    required bool pendingStateWritten,
    required bool journalBegun,
  }) async {
    try {
      await _service.cleanupStagedTransferFiles(opId);
    } catch (error) {
      _recordBestEffortError('abort_from_vault_cleanup_staged', error);
    }

    if (pendingStateWritten &&
        !_disposed &&
        _sessionEpoch == opEpoch &&
        isUnlocked) {
      try {
        final rolledBack = await _service.writeVaultState(
          _encodeVaultStateJson(
            items: previousItems,
            pendingTransfers: previousPending,
            pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
            voiceNotes: _voiceNotes,
          ),
        );
        if (rolledBack) {
          _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
            previousPending,
          );
        }
      } catch (error) {
        _recordBestEffortError('abort_from_vault_write_state', error);
      }
    }

    if (journalBegun) {
      try {
        await _service.completeTransferJournal(opId);
      } catch (error) {
        _recordBestEffortError('abort_from_vault_complete_journal', error);
      }
      _removeLocalJournal(opId);
    }
  }

  /// 将已由原生 `WaxEnvelopeController` 流式加密落盘为 `.wyvm` 的火漆信封媒体写入暗室加密状态（`vault_state.wyv`）。
  ///
  /// 要求当前暗室处于已解锁状态；按 `sha256` 跳过暗室中已存在的重复密文项，
  /// 若写盘失败则自动清理本批次孤儿 `.wyvm` 文件确保零残留。
  Future<({int addedCount, int skippedDuplicateCount})>
  importEnvelopeVaultItems({
    required AlbumModel importedAlbum,
    required Map<String, String> importedPhotoFiles,
    Map<String, String> importedMotionFiles = const <String, String>{},
    Map<String, String> importedVoiceFiles = const <String, String>{},
    String? importedAudioPath,
    Map<String, dynamic>? interactionsSnapshot,
  }) async {
    if (!isUnlocked) {
      throw const VaultException(
        code: 'vault_locked',
        message: '私密暗室未解锁',
      );
    }
    return _runBusy<({int addedCount, int skippedDuplicateCount})>(() async {
      final opEpoch = _sessionEpoch;
      _assertSessionActive(opEpoch);

      final existingShas = _items
          .map((e) => e.sha256?.trim().toLowerCase())
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .toSet();
      final existingIds = _items.map((e) => e.id).toSet();

      final rawHearts = interactionsSnapshot?['hearts'];
      final rawWhispers = interactionsSnapshot?['whispers'];
      final rawWhisperHighlights = interactionsSnapshot?['whisperHighlights'];
      final incomingEnvelopeVoices = _extractVoiceNotesFromSnapshot(
        interactionsSnapshot ?? const <String, dynamic>{},
      );
      final mappedVaultVoices = <String, VoiceNoteAttachment>{};

      String? resolveMappedFile(
        String original,
        String photoId,
        Map<String, String> mapping,
      ) {
        if (mapping.isEmpty) return null;
        final direct = mapping[original] ?? mapping[photoId];
        if (direct != null && direct.trim().isNotEmpty) return direct.trim();
        final baseName = original.replaceAll('\\', '/').split('/').last;
        final byBase = mapping[baseName];
        if (byBase != null && byBase.trim().isNotEmpty) return byBase.trim();
        return null;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final newVaultItems = <VaultPhotoItem>[];
      final keptFiles = <String>{};
      final allPreCreatedFiles = <String>{};
      for (final raw in importedPhotoFiles.values) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) allPreCreatedFiles.add(trimmed);
      }
      for (final raw in importedMotionFiles.values) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) allPreCreatedFiles.add(trimmed);
      }
      for (final raw in importedVoiceFiles.values) {
        final trimmed = raw.trim();
        if (trimmed.isNotEmpty) allPreCreatedFiles.add(trimmed);
      }
      var skippedDuplicateCount = 0;

      final cleanBgm = importedAudioPath?.trim();
      final hasVaultBgm = cleanBgm != null && cleanBgm.isNotEmpty;
      if (hasVaultBgm) {
        allPreCreatedFiles.add(cleanBgm);
      }

      for (var i = 0; i < importedAlbum.photos.length; i++) {
        final photo = importedAlbum.photos[i];
        final sha = photo.sha256?.trim().toLowerCase();
        if (sha != null && sha.isNotEmpty && existingShas.contains(sha)) {
          skippedDuplicateCount++;
          continue;
        }
        final vaultFileName = resolveMappedFile(
          photo.assetPath,
          photo.id,
          importedPhotoFiles,
        );
        if (vaultFileName == null || vaultFileName.isEmpty) {
          continue;
        }
        keptFiles.add(vaultFileName);

        String? motionVaultName;
        if (photo.motionVideoPath != null &&
            photo.motionVideoPath!.trim().isNotEmpty) {
          motionVaultName = resolveMappedFile(
            photo.motionVideoPath!,
            photo.id,
            importedMotionFiles,
          );
          if (motionVaultName != null && motionVaultName.isNotEmpty) {
            keptFiles.add(motionVaultName);
          }
        }

        final extraHearts = rawHearts is Map && rawHearts[photo.id] is num
            ? (rawHearts[photo.id] as num).toInt().clamp(0, 999999)
            : 0;
        final photoHighlightsMap = _extractPhotoWhisperHighlightsRaw(
          rawWhisperHighlights,
          photo.id,
        );
        final userWhispers = <WhisperNote>[];
        if (rawWhispers is Map && rawWhispers[photo.id] is List) {
          for (final item in rawWhispers[photo.id] as List) {
            WhisperNote? parsedNote;
            if (item is WhisperNote) {
              parsedNote = item;
            } else if (item is Map<String, dynamic>) {
              try {
                parsedNote = WhisperNote.fromJson(item);
              } catch (error) {
                _recordBestEffortError(
                  'import_envelope_parse_whisper',
                  error,
                  fallbackCode: 'invalid_payload',
                );
              }
            } else if (item is Map) {
              try {
                parsedNote = WhisperNote.fromJson(
                  item.map((k, v) => MapEntry(k.toString(), v)),
                );
              } catch (error) {
                _recordBestEffortError(
                  'import_envelope_parse_whisper',
                  error,
                  fallbackCode: 'invalid_payload',
                );
              }
            }
            if (parsedNote != null) {
              userWhispers.add(
                _applyHighlightsFromSnapshotMap(parsedNote, photoHighlightsMap),
              );
            }
          }
        }
        final presetWhispers = List<WhisperNote>.unmodifiable(
          photo.presetWhispers.map(
            (preset) =>
                _applyHighlightsFromSnapshotMap(preset, photoHighlightsMap),
          ),
        );

        final (width, height) = _resolveDimensions(photo);
        var nextId = photo.id.trim().isEmpty
            ? 'vault_env_${nowMs}_$i'
            : photo.id.trim();
        if (existingIds.contains(nextId)) {
          nextId = 'vault_env_${nowMs}_$i';
        }
        existingIds.add(nextId);
        if (sha != null && sha.isNotEmpty) {
          existingShas.add(sha);
        }
        final voice = incomingEnvelopeVoices[photo.id];
        if (voice != null) {
          mappedVaultVoices[nextId] = voice;
        }

        newVaultItems.add(
          VaultPhotoItem(
            id: nextId,
            vaultFileName: vaultFileName,
            vaultMotionFileName: motionVaultName,
            vaultBgmFileName: hasVaultBgm ? cleanBgm : null,
            vaultBgmTitle: hasVaultBgm ? importedAlbum.bgmTitle : null,
            originalAlbumId: importedAlbum.albumId,
            originalAlbumTitle: importedAlbum.title,
            caption: photo.caption,
            location: photo.location,
            takenDate: photo.dateLabel,
            isHearted: extraHearts > 0,
            whispers: List<WhisperNote>.unmodifiable(userWhispers),
            width: width,
            height: height,
            isLivePhoto: photo.isLivePhoto,
            isAnimatedImage: photo.isAnimatedImage,
            sha256: photo.sha256,
            dHash: photo.dHash,
            addedAt: nowMs + i,
            fileSizeBytes: photo.fileSizeBytes ?? 0,
            extraHearts: extraHearts,
            initialHearts: photo.initialHearts,
            presetWhispers: presetWhispers,
            timeLabel: photo.timeLabel,
            aspectHint: photo.aspectHint,
            weatherTag: photo.weatherTag,
            exifTag: photo.exifTag,
            exifSummary: photo.exifSummary,
            takenAtMs: photo.takenAtMs ?? photo.capturedAtEpochMs,
            takenTimeSource: photo.takenTimeSource,
            createdAtMs: photo.createdAtMs,
            mediaType: photo.mediaType,
            motionDurationMs: photo.motionDurationMs,
            hasMotionAudio: photo.hasMotionAudio,
            motionWidth: photo.motionWidth,
            motionHeight: photo.motionHeight,
            motionRotation: photo.motionRotation,
            sourceExtension: _defaultPhotoExtension(),
            motionExtension: motionVaultName != null ? 'motion.mp4' : null,
            bgmExtension: hasVaultBgm ? 'audio' : null,
          ),
        );
      }

      if (newVaultItems.isEmpty) {
        // 全部条目被判定重复跳过时，统一清理原生已预生成的全部 .wyvm 文件（含照片/实况/BGM/语音）防暗室孤儿残留。
        if (allPreCreatedFiles.isNotEmpty) {
          await _rollbackCreatedVaultFiles(
            allPreCreatedFiles.toList(growable: false),
          );
        }
        return (
          addedCount: 0,
          skippedDuplicateCount: skippedDuplicateCount,
        );
      }
      if (hasVaultBgm) {
        keptFiles.add(cleanBgm);
      }

      _assertSessionActive(opEpoch);
      final encryptedEnvelopeVoices = <String, VoiceNoteAttachment>{};
      for (final entry in mappedVaultVoices.entries) {
        final preEncryptedWyvm = resolveMappedFile(
          entry.value.voiceFileName,
          entry.key,
          importedVoiceFiles,
        );
        final enc = await _encryptVoiceToVault(
          voiceFileName: entry.value.voiceFileName,
          vaultId: entry.key,
          deleteSource: false,
        );
        if (enc.ok || enc.unsupported) {
          encryptedEnvelopeVoices[entry.key] = entry.value;
        } else if (preEncryptedWyvm != null && preEncryptedWyvm.isNotEmpty) {
          keptFiles.add(preEncryptedWyvm);
          encryptedEnvelopeVoices[entry.key] = entry.value;
        }
      }
      final nextItems = List<VaultPhotoItem>.unmodifiable(<VaultPhotoItem>[
        ...newVaultItems,
        ..._items,
      ]);
      final nextVoiceNotes = Map<String, VoiceNoteAttachment>.of(_voiceNotes)
        ..addAll(encryptedEnvelopeVoices);
      final persisted = await _service.writeVaultState(
        _encodeVaultStateJson(
          items: nextItems,
          pendingTransfers: _pendingTransfers,
          pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
          voiceNotes: nextVoiceNotes,
        ),
      );
      if (!persisted) {
        await _rollbackCreatedVaultFiles(
          allPreCreatedFiles.toList(growable: false),
        );
        for (final vaultId in encryptedEnvelopeVoices.keys) {
          await _deleteVaultVoiceBestEffort(vaultId);
        }
        throw const VaultException(
          code: 'io_error',
          message: '写入暗室加密索引失败',
        );
      }
      // 清理因重复跳过或未挂接而未被新暗室条目引用的原生预生成 .wyvm 孤儿文件。
      final unusedPreCreatedFiles = allPreCreatedFiles
          .where((fileName) => !keptFiles.contains(fileName))
          .toList(growable: false);
      if (unusedPreCreatedFiles.isNotEmpty) {
        await _rollbackCreatedVaultFiles(unusedPreCreatedFiles);
      }
      _assertSessionActive(opEpoch);
      _items = nextItems;
      _voiceNotes = Map<String, VoiceNoteAttachment>.unmodifiable(
        nextVoiceNotes,
      );
      _lastError = null;
      _safeNotify();
      return (
        addedCount: newVaultItems.length,
        skippedDuplicateCount: skippedDuplicateCount,
      );
    });
  }

  /// 永久删除暗室中的指定条目及其对应的 `.wyvm` 密文媒体。
  Future<int> deleteVaultItems(List<String> vaultItemIds) {
    return _runBusy<int>(() async {
      final opEpoch = _sessionEpoch;
      _assertSessionActive(opEpoch);

      final idSet = vaultItemIds.where((id) => id.trim().isNotEmpty).toSet();
      if (idSet.isEmpty) return 0;

      final snapshotItems = _items;
      final removed = snapshotItems
          .where((item) => idSet.contains(item.id))
          .toList(growable: false);
      if (removed.isEmpty) return 0;

      final remaining = snapshotItems
          .where((item) => !idSet.contains(item.id))
          .toList(growable: false);
      final removedVoiceIds = <String>[
        for (final item in removed)
          if (_voiceNotes.containsKey(item.id)) item.id,
        for (final item in removed)
          for (final entry in item.archivedExchangeDiary)
            if (entry.hasVoiceNote) _archivedVaultVoiceId(entry),
      ];
      final remainingVoiceNotes = Map<String, VoiceNoteAttachment>.of(_voiceNotes)
        ..removeWhere((key, _) => removedVoiceIds.contains(key));
      final persisted = await _service.writeVaultState(
        _encodeVaultStateJson(
          items: remaining,
          pendingTransfers: _pendingTransfers,
          pendingVaultMediaDeletions: _pendingVaultMediaDeletions,
          voiceNotes: remainingVoiceNotes,
        ),
      );
      if (!persisted) {
        throw const VaultException(code: 'io_error');
      }

      if (!_disposed && _sessionEpoch == opEpoch && isUnlocked) {
        _items = List<VaultPhotoItem>.unmodifiable(remaining);
        _voiceNotes = Map<String, VoiceNoteAttachment>.unmodifiable(
          remainingVoiceNotes,
        );
      }
      await _deleteUnreferencedVaultMedia(
        removed: removed,
        remaining: remaining,
        remainingPending: _pendingTransfers,
      );
      for (final vaultId in removedVoiceIds) {
        await _deleteVaultVoiceBestEffort(vaultId);
      }
      _evictAllImageCaches();
      _lastError = null;
      return removed.length;
    });
  }

  /// 应用退入后台时立刻执行：
  /// 同步清空内存暗室列表与待迁移密文明文引用、递增 [sessionEpoch]、清空图片解码缓存，并通知原生销毁 DEK。
  Future<void> onAppBackgrounded() async {
    final hadSensitiveSession =
        isUnlocked ||
        _items.isNotEmpty ||
        _voiceNotes.isNotEmpty ||
        _pendingTransfers.isNotEmpty ||
        _pendingVaultMediaDeletions.isNotEmpty;
    _clearDecryptedMemory(clearImageCache: hadSensitiveSession);
    if (hadSensitiveSession) {
      unawaited(VoiceNoteService.instance.stopPlayback());
    }
    final lockEpoch = _sessionEpoch;
    if (_status.unlocked || _status.mode != VaultMode.none) {
      _status = _status.copyWith(unlocked: false, mode: VaultMode.none);
    }
    _safeNotify();

    try {
      final lockedStatus = await _service.lockVault();
      if (!_disposed && _sessionEpoch == lockEpoch) {
        _status = lockedStatus.copyWith(unlocked: false, mode: VaultMode.none);
      }
    } catch (_) {
      // 忽略无插件环境或通道异常，确保前端始终处于已锁定清空态。
    }
    if (hadSensitiveSession && !_disposed && _sessionEpoch == lockEpoch) {
      _clearImageCacheOnly();
    }
    _safeNotify();
  }

  String _nextTransferOpId(String tag) {
    _transferOpSeq++;
    return 'vt_${tag}_${DateTime.now().microsecondsSinceEpoch}_$_transferOpSeq';
  }

  void _upsertLocalJournal(VaultTransferJournalEntry entry) {
    final next = <VaultTransferJournalEntry>[
      ..._journalEntries.where((e) => e.opId != entry.opId),
      entry,
    ];
    _journalEntries = List<VaultTransferJournalEntry>.unmodifiable(next);
  }

  void _removeLocalJournal(String opId) {
    if (_journalEntries.every((e) => e.opId != opId)) return;
    _journalEntries = List<VaultTransferJournalEntry>.unmodifiable(
      _journalEntries.where((e) => e.opId != opId),
    );
  }

  void _bumpSessionEpoch() {
    _sessionEpoch++;
    _service.bumpSessionVersion();
  }

  void _assertSessionActive(int expectedEpoch) {
    if (_disposed || _sessionEpoch != expectedEpoch || !isUnlocked) {
      throw const VaultException(code: 'vault_locked');
    }
  }

  Future<void> _loadUnlockedState(int expectedEpoch) async {
    final rawJson = await _service.readVaultState();
    // 异步解密读盘返回前若已切后台锁定，严禁回填明文 _items 或 _pendingTransfers。
    if (_disposed || _sessionEpoch != expectedEpoch || !isUnlocked) {
      return;
    }
    if (rawJson == null || rawJson.trim().isEmpty) {
      _items = const <VaultPhotoItem>[];
      _voiceNotes = const <String, VoiceNoteAttachment>{};
      _pendingTransfers = const <VaultPendingTransfer>[];
      _pendingVaultMediaDeletions = const <String>[];
      return;
    }
    try {
      final snapshot = VaultStateSnapshot.fromJsonString(rawJson);
      _items = List<VaultPhotoItem>.unmodifiable(snapshot.items);
      _voiceNotes = _parseVaultStateVoiceNotes(rawJson);
      _pendingTransfers = List<VaultPendingTransfer>.unmodifiable(
        snapshot.pendingTransfers,
      );
      _pendingVaultMediaDeletions = List<String>.unmodifiable(
        snapshot.pendingVaultMediaDeletions,
      );
    } on FormatException {
      _items = const <VaultPhotoItem>[];
      _voiceNotes = const <String, VoiceNoteAttachment>{};
      _pendingTransfers = const <VaultPendingTransfer>[];
      _pendingVaultMediaDeletions = const <String>[];
    }
  }

  Future<T> _runBusy<T>(Future<T> Function() action) async {
    if (_busy) {
      throw const VaultException(
        code: 'busy',
        message: '暗室操作正在进行，请稍候',
      );
    }
    _busy = true;
    _safeNotify();
    try {
      return await action();
    } on VaultException catch (error) {
      _lastError = error.code;
      rethrow;
    } finally {
      _busy = false;
      _safeNotify();
    }
  }

  void _applyAuthFailureToStatus(VaultException error) {
    _lastError = error.code;
    final nextLockout = error.lockoutRemainingMs;
    final nextFailed = error.failedAttempts;
    if (nextLockout > 0 || nextFailed != null) {
      _status = _status.copyWith(
        unlocked: false,
        mode: VaultMode.none,
        lockoutRemainingMs: nextLockout > 0
            ? nextLockout
            : _status.lockoutRemainingMs,
        failedAttempts: nextFailed ?? _status.failedAttempts,
      );
    }
  }

  void _clearDecryptedMemory({required bool clearImageCache}) {
    _items = const <VaultPhotoItem>[];
    _voiceNotes = const <String, VoiceNoteAttachment>{};
    _pendingTransfers = const <VaultPendingTransfer>[];
    _pendingVaultMediaDeletions = const <String>[];
    _bumpSessionEpoch();
    if (clearImageCache) {
      _clearImageCacheOnly();
    }
  }

  MethodChannel get _resolvedVoiceVaultChannel => _voiceVaultChannel;

  Future<({bool ok, bool unsupported, String? errorCode})>
  _encryptVoiceToVault({
    required String voiceFileName,
    required String vaultId,
    bool deleteSource = false,
  }) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceFileName) ||
        vaultId.trim().isEmpty) {
      return (ok: false, unsupported: false, errorCode: 'invalid_file_name');
    }
    try {
      final raw = await _resolvedVoiceVaultChannel.invokeMethod<Object?>(
        'encryptVoiceToVault',
        <String, dynamic>{
          'voiceFileName': voiceFileName,
          'vaultId': vaultId.trim(),
          'deleteSource': deleteSource,
        },
      );
      if (raw is bool) {
        return (
          ok: raw,
          unsupported: false,
          errorCode: raw ? null : 'io_error',
        );
      }
      if (raw is Map) {
        final ok = raw['ok'] == true;
        final code = raw['errorCode']?.toString().trim();
        return (
          ok: ok,
          unsupported: false,
          errorCode: ok ? null : (code != null && code.isNotEmpty ? code : 'io_error'),
        );
      }
      return (
        ok: raw != null,
        unsupported: false,
        errorCode: raw != null ? null : 'io_error',
      );
    } on MissingPluginException {
      return (ok: false, unsupported: true, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      final code = error.code.trim().isNotEmpty ? error.code.trim() : 'io_error';
      return (ok: false, unsupported: false, errorCode: code);
    }
  }

  Future<({bool ok, bool unsupported, String? errorCode})>
  _decryptVoiceFromVaultToPublic({
    required String vaultId,
    required String voiceFileName,
    bool deleteVaultFile = false,
  }) async {
    if (!VoiceNoteAttachment.isValidFileName(voiceFileName) ||
        vaultId.trim().isEmpty) {
      return (ok: false, unsupported: false, errorCode: 'invalid_file_name');
    }
    try {
      final raw = await _resolvedVoiceVaultChannel.invokeMethod<Object?>(
        'decryptVoiceFromVaultToPublic',
        <String, dynamic>{
          'vaultId': vaultId.trim(),
          'voiceFileName': voiceFileName,
          'deleteVaultFile': deleteVaultFile,
        },
      );
      if (raw is bool) {
        return (
          ok: raw,
          unsupported: false,
          errorCode: raw ? null : 'io_error',
        );
      }
      if (raw is Map) {
        final ok = raw['ok'] == true;
        final code = raw['errorCode']?.toString().trim();
        return (
          ok: ok,
          unsupported: false,
          errorCode: ok ? null : (code != null && code.isNotEmpty ? code : 'io_error'),
        );
      }
      return (
        ok: raw != null,
        unsupported: false,
        errorCode: raw != null ? null : 'io_error',
      );
    } on MissingPluginException {
      return (ok: false, unsupported: true, errorCode: 'unsupported');
    } on PlatformException catch (error) {
      final code = error.code.trim().isNotEmpty ? error.code.trim() : 'io_error';
      return (ok: false, unsupported: false, errorCode: code);
    }
  }

  Future<bool> _deleteVaultVoiceBestEffort(String vaultId) async {
    if (vaultId.trim().isEmpty) return false;
    try {
      final raw = await _resolvedVoiceVaultChannel.invokeMethod<Object?>(
        'deleteVaultVoice',
        <String, dynamic>{'vaultId': vaultId.trim()},
      );
      if (raw is bool) return raw;
      if (raw is Map) return raw['ok'] == true;
      return raw != null;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  void _clearImageCacheOnly() {
    try {
      final imageCache = PaintingBinding.instance.imageCache;
      imageCache.clear();
      imageCache.clearLiveImages();
    } catch (_) {
      // 在非 Flutter Binding 单元测试环境中安全跳过。
    }
  }

  void _evictAllImageCaches() {
    PhotoImageProviders.clearProviderCache();
    _clearImageCacheOnly();
  }

  Future<void> _rollbackCreatedVaultFiles(List<String> files) async {
    for (final fileName in files) {
      try {
        await _service.deleteVaultMedia(fileName);
      } catch (error) {
        _recordBestEffortError('rollback_delete_vault_media', error);
      }
    }
  }

  Set<String> _collectActiveVaultFileNames({
    required List<VaultPhotoItem> remaining,
    required List<VaultPendingTransfer> remainingPending,
  }) {
    final activeVaultFiles = <String>{};
    for (final item in remaining) {
      activeVaultFiles.add(item.vaultFileName);
      if (item.hasMotionVideo) activeVaultFiles.add(item.vaultMotionFileName!);
      if (item.hasBgm) activeVaultFiles.add(item.vaultBgmFileName!);
    }
    for (final tx in remainingPending) {
      for (final item in tx.stagedItems) {
        activeVaultFiles.add(item.vaultFileName);
        if (item.hasMotionVideo) {
          activeVaultFiles.add(item.vaultMotionFileName!);
        }
        if (item.hasBgm) activeVaultFiles.add(item.vaultBgmFileName!);
      }
    }
    return activeVaultFiles;
  }

  Future<void> _deleteUnreferencedVaultMedia({
    required List<VaultPhotoItem> removed,
    required List<VaultPhotoItem> remaining,
    required List<VaultPendingTransfer> remainingPending,
  }) async {
    final activeVaultFiles = _collectActiveVaultFileNames(
      remaining: remaining,
      remainingPending: remainingPending,
    );

    final candidates = _collectVaultFileNames(removed);
    for (final fileName in candidates) {
      if (activeVaultFiles.contains(fileName)) continue;
      try {
        await _service.deleteVaultMedia(fileName);
      } catch (error) {
        _recordBestEffortError('delete_unreferenced_vault_media', error);
      }
    }
  }

  /// 仅记录脱敏安全错误码（严禁记录原始异常文本、路径或隐私字段）。
  static void _recordBestEffortError(
    String action,
    Object error, {
    String fallbackCode = 'io_error',
  }) {
    final String rawCode;
    final extracted = _extractErrorCode(error);
    if (extracted != null && extracted.isNotEmpty) {
      rawCode = extracted;
    } else if (error is MissingPluginException) {
      rawCode = 'plugin_unavailable';
    } else if (error is PlatformException) {
      rawCode = error.code;
    } else if (error is FormatException) {
      rawCode = 'invalid_format';
    } else {
      rawCode = fallbackCode;
    }
    DiagnosticLogService.instance.record(
      module: 'vault_store',
      action: action,
      code: DiagnosticLogService.sanitizeToken(rawCode, fallback: fallbackCode),
    );
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_transientScreenSecureTokenCounts.isNotEmpty) {
      final leakedEntries = Map<String, int>.from(
        _transientScreenSecureTokenCounts,
      );
      _transientScreenSecureTokenCounts.clear();
      for (final entry in leakedEntries.entries) {
        for (var i = 0; i < entry.value; i++) {
          try {
            unawaited(
              VaultService.defaultChannel
                  .invokeMethod<Object?>(
                    'releaseTransientScreenSecure',
                    <String, Object?>{'token': entry.key},
                  )
                  .catchError((Object _) => null),
            );
          } catch (error) {
            _recordBestEffortError('dispose_release_screen_secure', error);
          }
        }
      }
    }
    _items = const <VaultPhotoItem>[];
    _voiceNotes = const <String, VoiceNoteAttachment>{};
    _pendingTransfers = const <VaultPendingTransfer>[];
    _pendingVaultMediaDeletions = const <String>[];
    _journalEntries = const <VaultTransferJournalEntry>[];
    _boundLibraryStore = null;
    _boundInteractionStore = null;
    _bumpSessionEpoch();
    super.dispose();
  }
}

List<String> _collectExclusiveSourcePaths({
  required AlbumLibraryStore libraryStore,
  required String sourceAlbumId,
  required bool movingEntireAlbum,
  required List<PhotoItem> targets,
  required String? sourceBgmPath,
}) {
  final targetIds = targets.map((p) => p.id).toSet();
  final externalPaths = <String>{};

  for (final album in libraryStore.albums) {
    final isSourceAlbum = album.albumId == sourceAlbumId;
    if (!(isSourceAlbum && movingEntireAlbum)) {
      if (album.hasCustomBgm && !album.bgmPath!.startsWith('assets/')) {
        externalPaths.add(album.bgmPath!);
      }
    }
    for (final photo in album.photos) {
      if (isSourceAlbum && targetIds.contains(photo.id)) continue;
      if (photo.isLocalFile) externalPaths.add(photo.assetPath);
      if (photo.hasLocalMotionVideo) externalPaths.add(photo.motionVideoPath!);
    }
  }

  for (final trash in libraryStore.trashItems) {
    externalPaths.addAll(trash.referencedLocalMediaPaths);
  }

  final exclusive = <String>{};
  for (final photo in targets) {
    if (photo.isLocalFile && !externalPaths.contains(photo.assetPath)) {
      exclusive.add(photo.assetPath);
    }
    if (photo.hasLocalMotionVideo &&
        !externalPaths.contains(photo.motionVideoPath!)) {
      exclusive.add(photo.motionVideoPath!);
    }
  }
  if (sourceBgmPath != null && !externalPaths.contains(sourceBgmPath)) {
    exclusive.add(sourceBgmPath);
  }
  return List<String>.unmodifiable(exclusive);
}

List<String> _collectVaultFileNames(List<VaultPhotoItem> items) {
  final names = <String>{};
  for (final item in items) {
    if (item.vaultFileName.trim().isNotEmpty) names.add(item.vaultFileName);
    if (item.hasMotionVideo) names.add(item.vaultMotionFileName!);
    if (item.hasBgm) names.add(item.vaultBgmFileName!);
  }
  return List<String>.unmodifiable(names);
}

Map<String, dynamic> _buildRestoreInteractionsSnapshot(
  List<VaultPhotoItem> targets, {
  Map<String, VoiceNoteAttachment> voiceNotes =
      const <String, VoiceNoteAttachment>{},
}) {
  final hearts = <String, int>{};
  final whispers = <String, List<Map<String, dynamic>>>{};
  final whisperHighlights =
      <String, Map<String, List<Map<String, dynamic>>>>{};
  final restoredVoices = <String, Map<String, dynamic>>{};
  final archivedExchangeDiary = <Map<String, dynamic>>[];
  for (final item in targets) {
    archivedExchangeDiary.addAll(item.archivedExchangeDiary.map((entry) => entry.toJson()));
    final heartsCount = item.extraHearts > 0
        ? item.extraHearts
        : (item.isHearted ? 1 : 0);
    if (heartsCount > 0) {
      hearts[item.id] = heartsCount;
    }
    if (item.whispers.isNotEmpty) {
      whispers[item.id] = item.whispers
          .map((w) => w.toJson())
          .toList(growable: false);
    }
    final itemHighlights = whisperHighlights[item.id] ??
        <String, List<Map<String, dynamic>>>{};
    void collectHighlights(List<WhisperNote> notes) {
      for (final note in notes) {
        if (note.highlights.isEmpty || note.text.isEmpty) continue;
        final normalized = TextHighlightSpan.normalizeForText(
          note.highlights,
          note.text,
        );
        if (normalized.isEmpty) continue;
        final noteKey = MemoryInteractionStore.whisperNoteKey(note);
        itemHighlights[noteKey] = normalized
            .map((span) => span.toJson())
            .toList(growable: false);
      }
    }

    collectHighlights(item.presetWhispers);
    collectHighlights(item.whispers);
    if (itemHighlights.isNotEmpty) {
      whisperHighlights[item.id] = itemHighlights;
    }
    final voice = voiceNotes[item.id];
    if (voice != null) {
      restoredVoices[item.id] = voice.toJson();
    }
  }
  if (hearts.isEmpty &&
      whispers.isEmpty &&
      whisperHighlights.isEmpty &&
      restoredVoices.isEmpty && archivedExchangeDiary.isEmpty) {
    return const <String, dynamic>{};
  }
  return <String, dynamic>{
    'hearts': hearts,
    'whispers': whispers,
    if (whisperHighlights.isNotEmpty) 'whisperHighlights': whisperHighlights,
    if (restoredVoices.isNotEmpty) 'voiceNotes': restoredVoices,
    if (archivedExchangeDiary.isNotEmpty) 'archivedExchangeDiary': archivedExchangeDiary,
  };
}

Map<String, Object?>? _extractPhotoWhisperHighlightsRaw(
  Object? rawWhisperHighlights,
  String photoId,
) {
  if (rawWhisperHighlights is! Map || rawWhisperHighlights.isEmpty) {
    return null;
  }
  final rawForPhoto =
      rawWhisperHighlights[photoId] ?? rawWhisperHighlights[photoId.trim()];
  if (rawForPhoto is! Map || rawForPhoto.isEmpty) {
    return null;
  }
  final result = <String, Object?>{};
  for (final entry in rawForPhoto.entries) {
    final key = entry.key?.toString() ?? '';
    if (key.isEmpty) continue;
    result[key] = entry.value;
  }
  return result.isEmpty ? null : result;
}

WhisperNote _applyHighlightsFromSnapshotMap(
  WhisperNote note,
  Map<String, Object?>? photoHighlightsMap,
) {
  if (photoHighlightsMap == null ||
      photoHighlightsMap.isEmpty ||
      note.text.isEmpty) {
    return note;
  }
  final primaryKey = MemoryInteractionStore.whisperNoteKey(note);
  Object? rawSpans = photoHighlightsMap[primaryKey];
  if (rawSpans == null && note.noteId.trim().isNotEmpty) {
    rawSpans =
        photoHighlightsMap[MemoryInteractionStore.legacyWhisperNoteKey(note)];
  }
  if (rawSpans == null) {
    return note;
  }
  final parsed = TextHighlightSpan.parseList(rawSpans, text: note.text);
  if (parsed.isEmpty) {
    return note;
  }
  return note.copyWith(highlights: parsed);
}

String _encodeVaultStateJson({
  required List<VaultPhotoItem> items,
  required List<VaultPendingTransfer> pendingTransfers,
  required List<String> pendingVaultMediaDeletions,
  required Map<String, VoiceNoteAttachment> voiceNotes,
}) {
  final map = VaultStateSnapshot(
    items: items,
    pendingTransfers: pendingTransfers,
    pendingVaultMediaDeletions: pendingVaultMediaDeletions,
  ).toJson();
  if (voiceNotes.isNotEmpty) {
    map['voiceNotes'] = voiceNotes.map(
      (key, value) => MapEntry(key, value.toJson()),
    );
  }
  return jsonEncode(map);
}

Map<String, VoiceNoteAttachment> _parseVaultStateVoiceNotes(String rawJson) {
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) return const <String, VoiceNoteAttachment>{};
    return _extractVoiceNotesFromSnapshot(
      decoded.map((k, v) => MapEntry(k.toString(), v)),
    );
  } catch (_) {
    return const <String, VoiceNoteAttachment>{};
  }
}

Map<String, VoiceNoteAttachment> _extractVoiceNotesFromSnapshot(
  Map<String, dynamic> snapshot,
) {
  final rawVoiceNotes = snapshot['voiceNotes'];
  final parsed = <String, VoiceNoteAttachment>{};
  for (final entry in (rawVoiceNotes is Map ? rawVoiceNotes : const {}).entries) {
    final id = entry.key?.toString().trim() ?? '';
    if (id.isEmpty) continue;
    final VoiceNoteAttachment? note = entry.value is VoiceNoteAttachment
        ? entry.value as VoiceNoteAttachment
        : VoiceNoteAttachment.fromJson(entry.value);
    if (note != null) {
      parsed[id] = note;
    }
  }
  for (final entry in ExchangeDiaryEntry.parseHistory(snapshot['archivedExchangeDiary'])) {
    if (!entry.hasVoiceNote) continue;
    parsed[_archivedVaultVoiceId(entry)] = VoiceNoteAttachment(
      voiceFileName: entry.voiceBlobHash,
      durationMs: entry.voiceDurationMs,
      waveformBars: entry.waveformBars,
      recordedAtMs: entry.createdAtMs,
    );
  }
  return parsed.isEmpty
      ? const <String, VoiceNoteAttachment>{}
      : Map<String, VoiceNoteAttachment>.unmodifiable(parsed);
}

String _archivedVaultVoiceId(ExchangeDiaryEntry entry) =>
    'hist_${SyncCryptoHelper.sha256Hex('${entry.photoId}\u0000${entry.entryId}').substring(0, 32)}';

String? _extractErrorCode(Object error) {
  if (error is VaultException) return error.code;
  if (error is StorageFreezeException) return error.errorCode ?? 'storage_busy';
  return null;
}

String _safeRoleToken(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  if (cleaned.isEmpty) return 'item';
  return cleaned.length > 32 ? cleaned.substring(0, 32) : cleaned;
}

PhotoItem _toPublicPhotoItem(
  VaultPhotoItem item, {
  required String restoredPhotoPath,
  required String? restoredMotionPath,
  required int restoredFileSizeBytes,
}) {
  final resolvedMediaType = item.mediaType ??
      (item.isLivePhoto
          ? PhotoMediaType.motionPhoto.storageValue
          : (item.isAnimatedImage
                ? PhotoMediaType.animatedGif.storageValue
                : PhotoMediaType.still.storageValue));
  final resolvedDate = item.takenDate.trim();
  return PhotoItem(
    id: item.id,
    assetPath: restoredPhotoPath,
    timeLabel: item.timeLabel,
    caption: item.caption,
    aspectHint: item.resolvedAspectHint,
    location: item.location,
    weatherTag: item.weatherTag,
    exifTag: item.exifTag,
    initialHearts: item.initialHearts,
    presetWhispers: List<WhisperNote>.unmodifiable(item.presetWhispers),
    dateLabel: resolvedDate,
    createdAtMs: item.createdAtMs ?? item.addedAt,
    takenAtMs: item.takenAtMs,
    takenTimeSource: item.takenTimeSource,
    exifSummary: item.exifSummary,
    mediaType: resolvedMediaType,
    motionVideoPath: restoredMotionPath,
    motionDurationMs: item.motionDurationMs,
    hasMotionAudio: item.hasMotionAudio,
    sha256: item.sha256,
    dHash: item.dHash,
    motionWidth: item.motionWidth,
    motionHeight: item.motionHeight,
    motionRotation: item.motionRotation,
    fileSizeBytes: item.fileSizeBytes > 0
        ? item.fileSizeBytes
        : (restoredFileSizeBytes > 0 ? restoredFileSizeBytes : null),
    capturedAtEpochMs: item.takenAtMs,
  );
}

(int, int) _resolveDimensions(PhotoItem photo) {
  final match = RegExp(r'(\d+)\s*[×xX]\s*(\d+)').firstMatch(photo.exifTag);
  if (match != null) {
    final w = int.tryParse(match.group(1) ?? '');
    final h = int.tryParse(match.group(2) ?? '');
    if (w != null && w > 0 && h != null && h > 0) {
      return (w, h);
    }
  }
  if ((photo.motionWidth ?? 0) > 0 && (photo.motionHeight ?? 0) > 0) {
    return (photo.motionWidth!, photo.motionHeight!);
  }
  return (0, 0);
}

/// 统一兜底返回 `photo`（静态与 GIF/WebP 原图均以 `.photo` 存于 `user_photos/`，
/// 确保 100% 满足 `BackupArchiveEngine.isAllowedMediaFileName` 白名单）。
String _defaultPhotoExtension() => 'photo';

/// 严格对齐原生 `BackupArchiveController.ALLOWED_AUDIO_EXTENSIONS` 白名单
/// (`{mp3, m4a, ogg, aac, flac, wav, opus, audio}`)，默认兜底 `m4a`。
String _sanitizeAudioExtension(String? rawPathOrExt) {
  const allowedAudioExts = <String>{
    'mp3',
    'm4a',
    'ogg',
    'aac',
    'flac',
    'wav',
    'opus',
    'audio',
  };
  if (rawPathOrExt == null || rawPathOrExt.trim().isEmpty) return 'm4a';
  final trimmed = rawPathOrExt.trim().toLowerCase();
  if (allowedAudioExts.contains(trimmed)) return trimmed;
  final slashIdx = _maxInt(trimmed.lastIndexOf('/'), trimmed.lastIndexOf('\\'));
  final baseName = slashIdx >= 0 ? trimmed.substring(slashIdx + 1) : trimmed;
  final dotIdx = baseName.lastIndexOf('.');
  if (dotIdx > 0 && dotIdx < baseName.length - 1) {
    final ext = baseName.substring(dotIdx + 1);
    if (allowedAudioExts.contains(ext)) return ext;
  }
  return 'm4a';
}

int _maxInt(int a, int b) => a > b ? a : b;
