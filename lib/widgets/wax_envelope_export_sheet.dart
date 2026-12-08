import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/time_capsule_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../utils/image_providers.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/pure_switch.dart';
import '../widgets/spring_pressable.dart';
import '../widgets/wax_delivery_glow_dialog.dart';

/// 弹出「封缄寄给 TA（单册火漆信封）」底部工作台。
Future<WaxEnvelopeExportResult?> showWaxEnvelopeExportSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumModel album,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  bool isVaultAlbum = false,
  bool isPaired = true,
  bool confirmBeforeExport = true,
}) {
  final ValueNotifier<bool> dismissibleNotifier = ValueNotifier<bool>(true);
  return showGalleryModalSheet<WaxEnvelopeExportResult>(
    context: context,
    theme: theme,
    showDragHandle: false,
    showFloatingClose: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
    dismissibleListenable: dismissibleNotifier,
    ownedNotifiers: <ChangeNotifier>[dismissibleNotifier],
    presentation: GallerySheetPresentation.dialog,
    themeListenable: libraryStore,
    themeResolver: () => AdaptivePhotoTheme.fromGalleryTheme(
      themeId: libraryStore.effectiveGalleryTheme(),
      ambientTintEnabled: libraryStore.ambientTintEnabled,
    ),
    builder: (_) => WaxEnvelopeExportSheet(
      theme: theme,
      album: album,
      libraryStore: libraryStore,
      interactionStore: interactionStore,
      isVaultAlbum: isVaultAlbum,
      isPaired: isPaired,
      confirmBeforeExport: confirmBeforeExport,
      dismissibleNotifier: dismissibleNotifier,
    ),
  );
}

class WaxEnvelopeExportSheet extends StatefulWidget {
  const WaxEnvelopeExportSheet({
    super.key,
    required this.theme,
    required this.album,
    required this.libraryStore,
    required this.interactionStore,
    this.isVaultAlbum = false,
    this.isPaired = true,
    this.confirmBeforeExport = true,
    this.dismissibleNotifier,
  });

  final AdaptivePhotoTheme theme;
  final AlbumModel album;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final bool isVaultAlbum;
  final bool isPaired;
  final bool confirmBeforeExport;
  final ValueNotifier<bool>? dismissibleNotifier;

  @override
  State<WaxEnvelopeExportSheet> createState() => _WaxEnvelopeExportSheetState();
}

class _WaxEnvelopeExportSheetState extends State<WaxEnvelopeExportSheet> {
  late final TextEditingController _greetingController;
  late final TextEditingController _senderController;
  late final TextEditingController _passphraseController;

  late bool _encryptWithPassphrase;
  late bool _compressCopyForShare;
  bool _obscurePassphrase = true;
  bool _submitting = false;
  String? _errorText;

  late final int _estimatedTotalBytes;
  late final int _motionCount;

  @override
  void initState() {
    super.initState();
    _greetingController = TextEditingController(
      text: widget.isPaired
          ? '把《${widget.album.title}》这一册的温柔封好寄给你'
          : '把《${widget.album.title}》这一册的光影妥帖封存',
    );
    _senderController = TextEditingController(
      text: CoupleLabelParser.primarySender(widget.libraryStore.coupleLabel),
    );
    _passphraseController = TextEditingController();
    _encryptWithPassphrase = widget.isVaultAlbum;

    var bytes = 0;
    var motions = 0;
    for (final p in widget.album.photos) {
      bytes += p.fileSizeBytes ?? (2 * 1024 * 1024);
      if (p.isMotion) motions++;
    }
    _estimatedTotalBytes = bytes;
    _motionCount = motions;
    _compressCopyForShare =
        bytes > WaxEnvelopeService.shareSizeWarningThresholdBytes;
  }

  @override
  void dispose() {
    _greetingController.dispose();
    _senderController.dispose();
    _passphraseController.dispose();
    super.dispose();
  }

  bool get _exceedsShareSoftLimit =>
      _estimatedTotalBytes > WaxEnvelopeService.shareSizeWarningThresholdBytes;

  void _generateRandomPassphrase() {
    V3HapticsBridge.trigger('light_tap');
    final rng = math.Random.secure();
    final code = List<int>.generate(6, (_) => rng.nextInt(10)).join();
    setState(() {
      _passphraseController.text = code;
      _errorText = null;
    });
  }

  void _setSubmitting(bool value) {
    if (_submitting != value) {
      _submitting = value;
      if (mounted) {
        widget.dismissibleNotifier?.value = !value;
      }
    }
  }

  static String _friendlyExportError(String? code) {
    return switch (code?.trim().toLowerCase()) {
      'disk_full' => '手机剩余存储空间不足，请清理后再试',
      'busy' => '正在处理另一项封缄任务，请稍候片刻重试',
      'vault_locked' => '私密暗室尚未解锁，请先解锁后再封缄',
      'wrong_passphrase' => '私密暗室相册必须设置 4–12 位封缄口令',
      'restore_in_progress' => '正在进行备份恢复，请完成后再封缄',
      'unsupported' => '当前设备暂不支持火漆信封导出',
      'io_error' ||
      'corrupt_archive' ||
      'corrupted_archive' ||
      'invalid_response' => '封缄读写未完成，请检查存储空间后重试',
      _ => '封缄未能完成，请检查存储空间后重试',
    };
  }

  ({AlbumModel exportAlbum, List<String> photoPaths})
  _resolvePackableAlbumAndPhotos() {
    final photoPaths = <String>[];
    final remappedPhotos = <PhotoItem>[];
    var changed = false;
    for (final p in widget.album.photos) {
      final rawPath = p.assetPath.trim();
      if (p.isLocalFile) {
        photoPaths.add(rawPath);
        remappedPhotos.add(p);
        continue;
      }
      final blobKey = PhotoImageProviders.extractSyncBlobKey(rawPath);
      if (blobKey != null) {
        final cachedPath = PhotoImageProviders.cachedSyncBlobPath(
          blobKey,
          preferOriginal: true,
        );
        if (cachedPath != null && cachedPath.trim().isNotEmpty) {
          final resolved = cachedPath.trim();
          photoPaths.add(resolved);
          remappedPhotos.add(p.copyWith(assetPath: resolved));
          changed = true;
        } else {
          // 保留 sync://blob/ 交由原生层在 sync_blobs 缓存目录中二次定位，不静默丢弃。
          photoPaths.add(rawPath);
          remappedPhotos.add(p);
        }
      } else {
        remappedPhotos.add(p);
      }
    }
    return (
      exportAlbum: changed
          ? widget.album.copyWith(photos: remappedPhotos)
          : widget.album,
      photoPaths: List<String>.unmodifiable(photoPaths),
    );
  }

  Future<void> _submit(WaxEnvelopeDeliveryMode deliveryMode) async {
    if (_submitting) return;
    final passphrase = _passphraseController.text.trim();
    if (_encryptWithPassphrase && passphrase.length < 4) {
      setState(() => _errorText = '请填写 4–12 位封缄口令（推荐 6 位数字）');
      return;
    }

    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _setSubmitting(true);
      _errorText = null;
    });

    try {
      final photoIds = widget.album.photos
          .map((p) => p.id)
          .toList(growable: false);
      final packable = _resolvePackableAlbumAndPhotos();
      final photoPaths = packable.photoPaths;
      final motionPaths = widget.album.photos
          .where((p) => p.hasLocalMotionVideo)
          .map((p) => p.motionVideoPath!)
          .toList(growable: false);
      final audioPath =
          widget.album.bgmPath != null &&
              widget.album.bgmPath!.trim().isNotEmpty &&
              !widget.album.bgmPath!.startsWith('assets/')
          ? widget.album.bgmPath!.trim()
          : null;

      final albumJson = jsonEncode(packable.exportAlbum.toJson());
      final whispersJson = jsonEncode(
        widget.interactionStore.snapshotInteractions(photoIds),
      );
      final AdaptivePhotoTheme activeTheme =
          GalleryModalSheetScope.themeOf(context) ?? widget.theme;
      final bool isShare = deliveryMode == WaxEnvelopeDeliveryMode.share;
      final String partnerName = CoupleLabelParser.parse(
        widget.libraryStore.coupleLabel,
      ).partnerName;
      final String heroDate = widget.album.date.trim().isNotEmpty
          ? widget.album.date.trim()
          : TimeCapsuleEntry.formatDotDate(
              DateTime.now().millisecondsSinceEpoch,
            );
      final String contentSummary =
          '《${widget.album.title}》· ${widget.album.photos.length} 帧'
          '${_motionCount > 0 ? ' · $_motionCount 实况' : ''}';
      final List<WaxDeliveryDetailRow> details = <WaxDeliveryDetailRow>[
        WaxDeliveryDetailRow(
          label: '收件人',
          value: isShare
              ? (widget.isPaired ? '$partnerName · 火漆信封' : '火漆礼封分享')
              : '本机安全目录',
        ),
        WaxDeliveryDetailRow(
          label: '信封内容',
          value: contentSummary,
        ),
        WaxDeliveryDetailRow(
          label: '保护方式',
          value: _encryptWithPassphrase
              ? '封缄口令私密加密'
              : '火漆礼封封装（未设口令）',
        ),
        WaxDeliveryDetailRow(
          label: '启封前状态',
          value: _encryptWithPassphrase
              ? '需凭封缄口令破蜡查收'
              : (widget.isPaired ? '对方破蜡后即可珍藏' : '破蜡后即可珍藏'),
        ),
      ];

      WaxEnvelopeExportResult? result;
      Object? exportError;
      final bool confirmed = await showWaxDeliveryGlowDialog(
        context,
        theme: activeTheme,
        title: isShare
            ? (widget.isPaired ? '确认封蜡投递' : '确认封蜡导出分享')
            : '确认封蜡另存',
        subtitle: isShare
            ? (widget.isPaired
                  ? '加密封缄后将调起分享送达伴侣'
                  : '封缄打包后将调起系统分享导出')
            : '火漆封缄后将保存至你选择的安全目录',
        heroLabel: '封缄相册日期',
        heroValue: heroDate,
        heroSubValue:
            '${widget.album.photos.length} 帧 · 约 ${_formatMb(_estimatedTotalBytes)}',
        sealStyle: widget.isVaultAlbum
            ? WaxSealStyle.crimsonSea
            : WaxSealStyle.amberHearts,
        details: details,
        confirmLabel: isShare
            ? (widget.isPaired ? '确认封蜡寄出' : '确认打包分享')
            : '确认封蜡另存',
        deliveringHint: isShare
            ? (widget.isPaired ? '正在封蜡加密投递…' : '正在封蜡打包分享…')
            : '正在封蜡加密打包…',
        deliveredHint: isShare
            ? (widget.isPaired ? '已安全封存送达' : '已安全封缄导出')
            : '已安全封缄打包',
        deliveryDuration: const Duration(milliseconds: 780),
        autoConfirm: !widget.confirmBeforeExport,
        onConfirm: () async {
          try {
            result = await WaxEnvelopeService.instance.exportSingleAlbum(
              albumPayloadJson: albumJson,
              whispersJson: whispersJson,
              photoPaths: photoPaths,
              motionPaths: motionPaths,
              audioPath: audioPath,
              greeting: _greetingController.text,
              senderLabel: _senderController.text,
              themeId: widget.libraryStore.effectiveGalleryTheme().storageValue,
              passphrase: _encryptWithPassphrase ? passphrase : null,
              compressCopyForShare: _compressCopyForShare,
              deliveryMode: deliveryMode,
            );
            return result!.isOk;
          } catch (err) {
            exportError = err;
            return false;
          }
        },
      );

      if (!mounted) return;
      if (exportError != null) {
        setState(() {
          _setSubmitting(false);
          _errorText = '封缄过程出现异常，请检查存储空间后重试';
        });
        return;
      }
      if (!confirmed && result == null) {
        setState(() => _setSubmitting(false));
        return;
      }
      final WaxEnvelopeExportResult? resolvedResult = result;
      if (resolvedResult == null) {
        setState(() => _setSubmitting(false));
        return;
      }

      if (resolvedResult.isOk) {
        GlassToast.show(
          context,
          isShare ? '火漆信封已封缄，正在调起系统分享' : '火漆信封已保存至所选目录',
          theme: activeTheme,
          icon: Icons.mark_email_read_rounded,
        );
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(resolvedResult);
        }
      } else if (resolvedResult.isCancelled) {
        setState(() => _setSubmitting(false));
      } else {
        setState(() {
          _setSubmitting(false);
          _errorText = _friendlyExportError(resolvedResult.errorCode);
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _setSubmitting(false);
          _errorText = '封缄过程出现异常，请检查存储空间后重试';
        });
      }
    } finally {
      if (mounted && _submitting) {
        setState(() => _setSubmitting(false));
      } else if (!mounted) {
        _submitting = false;
      }
    }
  }

  String _formatMb(int bytes) {
    final mb = bytes / (1024 * 1024);
    if (mb < 1) return '< 1 MB';
    return '${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.libraryStore,
      builder: (context, _) {
        final activeTheme =
            GalleryModalSheetScope.themeOf(context) ??
            AdaptivePhotoTheme.fromGalleryTheme(
              themeId: widget.libraryStore.effectiveGalleryTheme(),
              ambientTintEnabled: widget.libraryStore.ambientTintEnabled,
            );
        final pack = widget.libraryStore.activeThemePack;
    final bool isDesktopModal = GalleryModalSheetScope.isDesktopModalOf(
      context,
    );
    final double bottomInset = isDesktopModal
        ? 0.0
        : MediaQuery.viewInsetsOf(context).bottom;

    final Widget scrollContent = SingleChildScrollView(
      padding: isDesktopModal
          ? const EdgeInsets.fromLTRB(22, 16, 16, 20)
          : const EdgeInsets.fromLTRB(18, 10, 18, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (!isDesktopModal) ...<Widget>[
            Center(
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: pack.cardBorder,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            const SizedBox(height: 14),
          ],
          Row(
            children: <Widget>[
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: pack.accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.mail_lock_outlined,
                  size: 20,
                  color: pack.accent,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      widget.isPaired ? '封缄火漆信封寄给 TA' : '火漆信封打包 / 导出分享',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.sectionHeadingStyle(
                        color: pack.textPrimary,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      '《${widget.album.title}》· ${widget.album.photos.length} 帧'
                      '${_motionCount > 0 ? ' · $_motionCount 实况/动图' : ''}'
                      ' · 约 ${_formatMb(_estimatedTotalBytes)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.metaStyle(
                        color: pack.textSecondary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (isDesktopModal) ...<Widget>[
                const SizedBox(width: 4),
                Semantics(
                  button: true,
                  enabled: !_submitting,
                  excludeSemantics: true,
                  label: '关闭火漆信封面板',
                  child: SpringPressable(
                    key: const Key('wax_export_close_btn'),
                    onTap: _submitting
                        ? null
                        : () {
                            if (ModalRoute.of(context)?.isCurrent != true) {
                              return;
                            }
                            Navigator.of(context).pop();
                          },
                    borderRadius: 999,
                    rippleColor: pack.accent,
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Center(
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: pack.canvasBase,
                            border: Border.all(
                              color: pack.cardBorder,
                              width: 0.6,
                            ),
                          ),
                          child: Icon(
                            Icons.close_rounded,
                            size: 16,
                            color: pack.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
                const SizedBox(height: 14),
                _buildFieldCard(
                  pack: pack,
                  label: widget.isPaired
                      ? '信封寄语（对方未破蜡前可见）'
                      : '信封寄语（未破蜡前可见）',
                  child: TextField(
                    key: const Key('wax_export_greeting_input'),
                    controller: _greetingController,
                    maxLength: 60,
                    maxLines: 2,
                    style: ThemeTypography.bodyStyle(
                      color: pack.textPrimary,
                      fontSize: 13.5,
                    ),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      counterText: '',
                      hintText: '写一句想在信封上说的话',
                      hintStyle: ThemeTypography.metaStyle(
                        color: pack.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                _buildFieldCard(
                  pack: pack,
                  label: '寄件署名',
                  child: TextField(
                    key: const Key('wax_export_sender_input'),
                    controller: _senderController,
                    maxLength: 24,
                    style: ThemeTypography.bodyStyle(
                      color: pack.textPrimary,
                      fontSize: 13.5,
                    ),
                    decoration: InputDecoration(
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      disabledBorder: InputBorder.none,
                      counterText: '',
                      hintText: '你的称呼',
                      hintStyle: ThemeTypography.metaStyle(
                        color: pack.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: pack.canvasBase,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: pack.cardBorder, width: 0.6),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  widget.isVaultAlbum
                                      ? '暗室相册 · 强制口令加密'
                                      : '使用 6 位口令封缄加密',
                                  style: ThemeTypography.bodyStyle(
                                    color: pack.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  widget.isVaultAlbum
                                      ? '私密暗室相册导出必须设置 4–12 位封缄口令'
                                      : '通过微信或隔空传输也不怕被旁人打开',
                                  style: ThemeTypography.metaStyle(
                                    color: pack.textSecondary,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          PureSwitch(
                            switchKey: const Key('wax_export_encrypt_switch'),
                            value: widget.isVaultAlbum
                                ? true
                                : _encryptWithPassphrase,
                            theme: activeTheme,
                            onChanged: widget.isVaultAlbum
                                ? null
                                : (v) {
                                    setState(() {
                                      _encryptWithPassphrase = v;
                                      _errorText = null;
                                    });
                                  },
                          ),
                        ],
                      ),
                      if (widget.isVaultAlbum ||
                          _encryptWithPassphrase) ...<Widget>[
                        const SizedBox(height: 10),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.only(
                                  left: 10,
                                  right: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: pack.cardSurface,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: pack.cardBorder,
                                    width: 0.6,
                                  ),
                                ),
                                child: Row(
                                  children: <Widget>[
                                    Expanded(
                                      child: TextField(
                                        key: const Key(
                                          'wax_export_passphrase_input',
                                        ),
                                        controller: _passphraseController,
                                        maxLength: 12,
                                        obscureText: _obscurePassphrase,
                                        autocorrect: false,
                                        enableSuggestions: false,
                                        enableIMEPersonalizedLearning: false,
                                        enableInteractiveSelection: false,
                                        contextMenuBuilder: null,
                                        autofillHints: null,
                                        style: ThemeTypography.bodyStyle(
                                          color: pack.textPrimary,
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                        ).copyWith(letterSpacing: 1.5),
                                        decoration: InputDecoration(
                                          border: InputBorder.none,
                                          enabledBorder: InputBorder.none,
                                          focusedBorder: InputBorder.none,
                                          disabledBorder: InputBorder.none,
                                          counterText: '',
                                          hintText: '输入 6 位口令',
                                          hintStyle: ThemeTypography.metaStyle(
                                            color: pack.textSecondary,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Semantics(
                                      button: true,
                                      excludeSemantics: true,
                                      label: _obscurePassphrase
                                          ? '显示口令'
                                          : '隐藏口令',
                                      child: SpringPressable(
                                        key: const Key(
                                          'wax_export_passphrase_visibility_btn',
                                        ),
                                        onTap: () {
                                          V3HapticsBridge.trigger('light_tap');
                                          setState(
                                            () => _obscurePassphrase =
                                                !_obscurePassphrase,
                                          );
                                        },
                                        borderRadius: 999,
                                        rippleColor: pack.accent,
                                        child: SizedBox(
                                          width: 40,
                                          height: 40,
                                          child: Center(
                                            child: Icon(
                                              _obscurePassphrase
                                                  ? Icons
                                                        .visibility_off_outlined
                                                  : Icons.visibility_outlined,
                                              size: 17,
                                              color: pack.textSecondary,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SpringPressable(
                              key: const Key('wax_export_random_pass_btn'),
                              onTap: _generateRandomPassphrase,
                              borderRadius: 10,
                              rippleColor: pack.accent,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 11,
                                ),
                                decoration: BoxDecoration(
                                  color: pack.accent.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  '随机 6 位',
                                  style: ThemeTypography.metaStyle(
                                    color: pack.accent,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    color: pack.canvasBase,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: pack.cardBorder, width: 0.6),
                  ),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              _exceedsShareSoftLimit
                                  ? '本次体积超过 95MB · 建议高清副本瘦身'
                                  : '本次副本高清画质轻量化',
                              style: ThemeTypography.bodyStyle(
                                color: pack.textPrimary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              '不动本机原图，完整保留实况视频与悄悄话',
                              style: ThemeTypography.metaStyle(
                                color: pack.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      PureSwitch(
                        switchKey: const Key('wax_export_compress_switch'),
                        value: _compressCopyForShare,
                        theme: activeTheme,
                        onChanged: (v) =>
                            setState(() => _compressCopyForShare = v),
                      ),
                    ],
                  ),
                ),
                if (_errorText != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    _errorText!,
                    style: ThemeTypography.metaStyle(
                      color: activeTheme.dangerColor,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: SpringPressable(
                        key: const Key('wax_export_save_saf_btn'),
                        onTap: _submitting
                            ? null
                            : () => _submit(WaxEnvelopeDeliveryMode.saveSaf),
                        borderRadius: 14,
                        rippleColor: pack.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            color: pack.canvasBase,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: pack.cardBorder,
                              width: 0.6,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            _submitting ? '封缄中…' : '另存到文件',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: pack.textPrimary,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: SpringPressable(
                        key: const Key('wax_export_share_btn'),
                        onTap: _submitting
                            ? null
                            : () => _submit(WaxEnvelopeDeliveryMode.share),
                        borderRadius: 14,
                        rippleColor: pack.accent,
                        child: Container(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          decoration: BoxDecoration(
                            color: pack.accent,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            _submitting
                                ? '封缄中…'
                                : (widget.isPaired ? '封缄并寄给 TA' : '火漆导出分享'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: ThemeTypography.bodyStyle(
                              color: activeTheme.onAccent,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );

    // 宿主 GalleryModalSheet（手机端与平板弹窗）已提供顶圆角、描边、阴影与 SafeArea，严禁手机端再套第二层容器。
    return PopScope(
      canPop: !_submitting,
      child: isDesktopModal
          ? Container(
              key: const Key('wax_envelope_export_sheet'),
              child: scrollContent,
            )
          : Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: ConstrainedBox(
                key: const Key('wax_envelope_export_sheet'),
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.86,
                ),
                child: scrollContent,
              ),
            ),
    );
      },
    );
  }

  Widget _buildFieldCard({
    required GalleryThemePack pack,
    required String label,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      decoration: BoxDecoration(
        color: pack.canvasBase,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: pack.cardBorder, width: 0.6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: ThemeTypography.metaStyle(
              color: pack.textSecondary,
              fontSize: 11,
            ),
          ),
          child,
        ],
      ),
    );
  }
}
