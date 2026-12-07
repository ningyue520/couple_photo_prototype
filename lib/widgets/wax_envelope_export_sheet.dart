import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/album_model.dart';
import '../models/wax_envelope_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/wax_envelope_service.dart';
import '../theme/app_theme.dart';
import '../theme/gallery_theme_pack.dart';
import '../theme/theme_typography.dart';
import '../utils/couple_label_parser.dart';
import '../widgets/gallery_modal_sheet.dart';
import '../widgets/glass_toast.dart';
import '../widgets/pure_switch.dart';
import '../widgets/spring_pressable.dart';

/// 弹出「封缄寄给 TA（.withyou-album 单册火漆信封）」底部工作台。
Future<WaxEnvelopeExportResult?> showWaxEnvelopeExportSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required AlbumModel album,
  required AlbumLibraryStore libraryStore,
  required MemoryInteractionStore interactionStore,
  bool isVaultAlbum = false,
}) {
  return showGalleryModalSheet<WaxEnvelopeExportResult>(
    context: context,
    theme: theme,
    showDragHandle: false,
    contentPadding: EdgeInsets.zero,
    maxHeightFactor: 0.90,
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
  });

  final AdaptivePhotoTheme theme;
  final AlbumModel album;
  final AlbumLibraryStore libraryStore;
  final MemoryInteractionStore interactionStore;
  final bool isVaultAlbum;

  @override
  State<WaxEnvelopeExportSheet> createState() => _WaxEnvelopeExportSheetState();
}

class _WaxEnvelopeExportSheetState extends State<WaxEnvelopeExportSheet> {
  late final TextEditingController _greetingController;
  late final TextEditingController _senderController;
  late final TextEditingController _passphraseController;

  late bool _encryptWithPassphrase;
  late bool _compressCopyForShare;
  bool _submitting = false;
  String? _errorText;

  late final int _estimatedTotalBytes;
  late final int _motionCount;

  @override
  void initState() {
    super.initState();
    _greetingController = TextEditingController(
      text: '把《${widget.album.title}》这一册的温柔封好寄给你',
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

  Future<void> _submit(WaxEnvelopeDeliveryMode deliveryMode) async {
    if (_submitting) return;
    final passphrase = _passphraseController.text.trim();
    if (_encryptWithPassphrase && passphrase.length < 4) {
      setState(() => _errorText = '请填写 4–12 位封缄口令（推荐 6 位数字）');
      return;
    }

    V3HapticsBridge.trigger('light_tap');
    setState(() {
      _submitting = true;
      _errorText = null;
    });

    try {
      final photoIds = widget.album.photos
          .map((p) => p.id)
          .toList(growable: false);
      final photoPaths = widget.album.photos
          .where((p) => p.isLocalFile)
          .map((p) => p.assetPath)
          .toList(growable: false);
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

      final albumJson = jsonEncode(widget.album.toJson());
      final whispersJson = jsonEncode(
        widget.interactionStore.snapshotInteractions(photoIds),
      );

      final result = await WaxEnvelopeService.instance.exportSingleAlbum(
        albumPayloadJson: albumJson,
        whispersJson: whispersJson,
        photoPaths: photoPaths,
        motionPaths: motionPaths,
        audioPath: audioPath,
        greeting: _greetingController.text,
        senderLabel: _senderController.text,
        themeId: widget.libraryStore.galleryTheme.storageValue,
        passphrase: _encryptWithPassphrase ? passphrase : null,
        compressCopyForShare: _compressCopyForShare,
        deliveryMode: deliveryMode,
      );

      if (!mounted) return;
      if (result.isOk) {
        GlassToast.show(
          context,
          deliveryMode == WaxEnvelopeDeliveryMode.share
              ? '火漆信封已封缄，正在调起系统分享'
              : '火漆信封已保存至所选目录',
          theme: GalleryModalSheetScope.themeOf(context) ?? widget.theme,
          icon: Icons.mark_email_read_rounded,
        );
        if (ModalRoute.of(context)?.isCurrent == true) {
          Navigator.of(context).pop(result);
        }
      } else if (result.isCancelled) {
        setState(() => _submitting = false);
      } else {
        setState(() {
          _submitting = false;
          _errorText = '封缄失败（${result.errorCode ?? '请检查存储空间后重试'}）';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _errorText = '封缄过程出现异常，请检查存储空间后重试';
        });
      }
    } finally {
      if (mounted && _submitting) {
        setState(() => _submitting = false);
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
    final activeTheme = GalleryModalSheetScope.themeOf(context) ?? widget.theme;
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
                      '封缄火漆信封寄给 TA',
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
                  label: '信封寄语（对方未破蜡前可见）',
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
                                      ? '暗室相册 · 建议 6 位口令加密'
                                      : '使用 6 位口令封缄加密（AES-256）',
                                  style: ThemeTypography.bodyStyle(
                                    color: pack.textPrimary,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  '通过微信或隔空传输也不怕被旁人打开',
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
                            value: _encryptWithPassphrase,
                            theme: widget.theme,
                            onChanged: (v) {
                              setState(() {
                                _encryptWithPassphrase = v;
                                _errorText = null;
                              });
                            },
                          ),
                        ],
                      ),
                      if (_encryptWithPassphrase) ...<Widget>[
                        const SizedBox(height: 10),
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: pack.cardSurface,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: pack.cardBorder,
                                    width: 0.6,
                                  ),
                                ),
                                child: TextField(
                                  key: const Key('wax_export_passphrase_input'),
                                  controller: _passphraseController,
                                  maxLength: 12,
                                  style: ThemeTypography.bodyStyle(
                                    color: pack.textPrimary,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ).copyWith(letterSpacing: 1.5),
                                  decoration: InputDecoration(
                                    border: InputBorder.none,
                                    counterText: '',
                                    hintText: '输入 6 位口令',
                                    hintStyle: ThemeTypography.metaStyle(
                                      color: pack.textSecondary,
                                      fontSize: 12.5,
                                    ),
                                  ),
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
                                  : '本次副本 3840px 高清瘦身',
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
                        theme: widget.theme,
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
                            _submitting ? '封缄中…' : '封缄并寄给 TA',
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
    if (isDesktopModal) {
      return Container(
        key: const Key('wax_envelope_export_sheet'),
        child: scrollContent,
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: ConstrainedBox(
        key: const Key('wax_envelope_export_sheet'),
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.86,
        ),
        child: scrollContent,
      ),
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
