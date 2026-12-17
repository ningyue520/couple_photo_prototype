import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/couple_space_model.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import '../services/album_library_store.dart';
import '../services/memory_interaction_store.dart';
import '../services/sync/couple_space_store.dart';
import '../services/voice_note_service.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'pure_switch.dart';

/// V12.1 C-08「声纹拍立得」单张照片关联留声印章快照。
@immutable
class PostcardVoiceStampData {
  const PostcardVoiceStampData({
    required this.voiceFileName,
    required this.durationMs,
    required this.recordedAtMs,
    required this.bars,
    this.authorLabel = '',
    this.fallbackDateLabel = '',
    this.voiceCipherSha256 = '',
    this.isFromNativeSample = false,
  });

  static const int stampBarCount = 36;
  static const double minBarLevel = 0.12;
  static const double maxBarLevel = 1.0;

  final String voiceFileName;
  final int durationMs;
  final int recordedAtMs;
  final List<double> bars;
  final String authorLabel;
  final String fallbackDateLabel;
  final String voiceCipherSha256;
  final bool isFromNativeSample;

  /// 格式化为等宽时长铭牌（如 `00:14`），至少 `00:01`。
  String get formattedDuration {
    final safeMs = durationMs < VoiceNoteAttachment.minDurationMs
        ? VoiceNoteAttachment.minDurationMs
        : durationMs.clamp(
            VoiceNoteAttachment.minDurationMs,
            VoiceNoteAttachment.maxDurationMs,
          );
    final totalSeconds = (safeMs ~/ 1000).clamp(1, 3599);
    final minutes = totalSeconds ~/ 60;
    final seconds = totalSeconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  /// 格式化录音日期（优先真实录音时间戳 `YYYY.MM.DD`，缺省回退照片日期）。
  String get formattedRecordedDate {
    if (recordedAtMs > 0) {
      final dt = DateTime.fromMillisecondsSinceEpoch(recordedAtMs);
      final y = dt.year.toString().padLeft(4, '0');
      final m = dt.month.toString().padLeft(2, '0');
      final d = dt.day.toString().padLeft(2, '0');
      return '$y.$m.$d';
    }
    final cleanFallback = fallbackDateLabel.trim();
    return cleanFallback.isNotEmpty ? cleanFallback : '留声印记';
  }

  PostcardVoiceStampData copyWith({
    List<double>? bars,
    bool? isFromNativeSample,
  }) {
    return PostcardVoiceStampData(
      voiceFileName: voiceFileName,
      durationMs: durationMs,
      recordedAtMs: recordedAtMs,
      bars: bars == null ? this.bars : List<double>.unmodifiable(bars),
      authorLabel: authorLabel,
      fallbackDateLabel: fallbackDateLabel,
      voiceCipherSha256: voiceCipherSha256,
      isFromNativeSample: isFromNativeSample ?? this.isFromNativeSample,
    );
  }
}

/// 统一解析照片关联的本地留声、双人已同步交换日记留声或换机归档留声，并提取 36 段 `[0.12..1.0]` 振幅包络。
class PostcardVoiceStampResolver {
  PostcardVoiceStampResolver._();

  static const int _maxCachedWaveforms = 128;
  static final Map<String, List<double>> _nativeWaveformCache =
      <String, List<double>>{};

  @visibleForTesting
  static void clearCacheForTest() => _nativeWaveformCache.clear();

  /// 同步解析照片当前可用的公开留声（暗室路径或无留声照片严格返回 `null`）。
  static PostcardVoiceStampData? resolveForEntry({
    required LibraryPhotoEntry entry,
    required MemoryInteractionStore interactionStore,
    CoupleSpaceStore? coupleSpaceStore,
  }) {
    final photo = entry.photo;
    if (TimeCapsuleEntry.isForbiddenVaultPath(photo.assetPath)) {
      return null;
    }

    // 1. 优先读取本地单图留声
    final localVoice = interactionStore.voiceNoteFor(photo.id);
    if (localVoice != null &&
        VoiceNoteAttachment.isValidFileName(localVoice.voiceFileName)) {
      final cached = _nativeWaveformCache[localVoice.voiceFileName];
      return PostcardVoiceStampData(
        voiceFileName: localVoice.voiceFileName,
        durationMs: localVoice.durationMs,
        recordedAtMs: localVoice.recordedAtMs,
        bars:
            cached ??
            normalizeToStampBars(
              localVoice.waveformBars,
              seedKey: '${localVoice.voiceFileName}:${localVoice.durationMs}',
            ),
        authorLabel: localVoice.authorLabel,
        fallbackDateLabel: photo.dateLabel,
        isFromNativeSample: cached != null,
      );
    }

    // 2. 读取双人空间已同步交换日记留声（仅已配对共享层且照片当前可见，按最新录制时间优先）
    ExchangeDiaryEntry? latestSharedVoice;
    if (coupleSpaceStore != null && coupleSpaceStore.isPaired) {
      final mergeEngine = coupleSpaceStore.mergeEngine;
      final canonicalPhotoId = mergeEngine.resolveCanonicalPhotoId(photo.id);
      final syncedPhoto = mergeEngine.photos[canonicalPhotoId];
      final photoVisibleInSpace =
          syncedPhoto == null ||
          syncedPhoto.isVisibleTo(coupleSpaceStore.myMemberId);
      if (photoVisibleInSpace) {
        final diaryEntries = mergeEngine.diaryEntriesForPhoto(photo.id);
        for (final diary in diaryEntries) {
          if (!diary.hasVoiceNote ||
              mergeEngine.diaryLayerById(diary.entryId) !=
                  SpaceIsolationLayer.shared ||
              !VoiceNoteAttachment.isValidFileName(diary.voiceBlobHash)) {
            continue;
          }
          if (latestSharedVoice == null ||
              diary.createdAtMs >= latestSharedVoice.createdAtMs) {
            latestSharedVoice = diary;
          }
        }
      }
    }

    // 3. 回退换机迁移归档的只读交换日记留声
    if (latestSharedVoice == null) {
      for (final archived in interactionStore.archivedExchangeDiaryFor(
        photo.id,
      )) {
        if (!archived.hasVoiceNote ||
            !VoiceNoteAttachment.isValidFileName(archived.voiceBlobHash)) {
          continue;
        }
        if (latestSharedVoice == null ||
            archived.createdAtMs >= latestSharedVoice.createdAtMs) {
          latestSharedVoice = archived;
        }
      }
    }

    if (latestSharedVoice != null) {
      final fileName = latestSharedVoice.voiceBlobHash.trim();
      final cached = _nativeWaveformCache[fileName];
      return PostcardVoiceStampData(
        voiceFileName: fileName,
        durationMs: latestSharedVoice.voiceDurationMs,
        recordedAtMs: latestSharedVoice.createdAtMs,
        bars:
            cached ??
            normalizeToStampBars(
              latestSharedVoice.waveformBars,
              seedKey: '$fileName:${latestSharedVoice.voiceDurationMs}',
            ),
        fallbackDateLabel: photo.dateLabel,
        voiceCipherSha256: latestSharedVoice.voiceCipherSha256,
        isFromNativeSample: cached != null,
      );
    }

    return null;
  }

  /// 异步向原生 `VoiceWaveformExtractor` 请求离线音频真实 36 段振幅采样；若无插件或文件未落盘则平滑保留现有包络。
  static Future<PostcardVoiceStampData> refineWithNativeExtractor(
    PostcardVoiceStampData initial, {
    VoiceNoteService? voiceService,
    CoupleSpaceStore? coupleSpaceStore,
  }) async {
    final cached = _nativeWaveformCache[initial.voiceFileName];
    if (cached != null) {
      return initial.copyWith(bars: cached, isFromNativeSample: true);
    }

    final service = voiceService ?? VoiceNoteService.instance;
    List<double>? extracted = await service.extractVoiceWaveform(
      initial.voiceFileName,
      barCount: PostcardVoiceStampData.stampBarCount,
    );

    if (extracted == null &&
        coupleSpaceStore?.onEnsureSyncedVoiceNoteLocal != null) {
      try {
        final cipherSha = initial.voiceCipherSha256.trim();
        final ok = await coupleSpaceStore!.onEnsureSyncedVoiceNoteLocal!(
          voiceFileName: initial.voiceFileName,
          voiceCipherSha256: cipherSha.isNotEmpty ? cipherSha : null,
        );
        if (ok) {
          extracted = await service.extractVoiceWaveform(
            initial.voiceFileName,
            barCount: PostcardVoiceStampData.stampBarCount,
          );
        }
      } catch (_) {}
    }

    if (extracted != null && extracted.isNotEmpty) {
      final normalized = normalizeToStampBars(
        extracted,
        seedKey: initial.voiceFileName,
      );
      if (_nativeWaveformCache.length >= _maxCachedWaveforms) {
        _nativeWaveformCache.remove(_nativeWaveformCache.keys.first);
      }
      _nativeWaveformCache[initial.voiceFileName] = normalized;
      return initial.copyWith(bars: normalized, isFromNativeSample: true);
    }
    return initial;
  }

  /// 将输入序列重采样并钳制为 36 段 `[0.12..1.0]` 包络；若全平直或为空则生成确定性温润包络。
  static List<double> normalizeToStampBars(
    List<num> raw, {
    int targetBars = PostcardVoiceStampData.stampBarCount,
    String seedKey = 'withyou_voice_stamp',
  }) {
    if (targetBars <= 0) return const <double>[];
    final valid = <double>[];
    var minVal = double.infinity;
    var maxVal = 0.0;
    for (final item in raw) {
      final v = item.toDouble();
      if (!v.isFinite || v < 0.0) continue;
      valid.add(v);
      if (v < minVal) minVal = v;
      if (v > maxVal) maxVal = v;
    }

    // 空序列或全同值默认占位数组时，使用基于种子的确定性呼吸包络避免印出死板直线
    if (valid.isEmpty || maxVal <= 0.0 || (valid.length > 2 && (maxVal - minVal).abs() < 1e-4)) {
      return deterministicEnvelope(seedKey, targetBars: targetBars);
    }

    final scale = maxVal > 1.0 ? (1.0 / maxVal) : 1.0;
    final scaled = valid
        .map(
          (v) => (v * scale)
              .clamp(
                PostcardVoiceStampData.minBarLevel,
                PostcardVoiceStampData.maxBarLevel,
              )
              .toDouble(),
        )
        .toList(growable: false);

    if (scaled.length == targetBars) {
      return List<double>.unmodifiable(scaled);
    }
    if (targetBars == 1) {
      return List<double>.unmodifiable(<double>[
        maxVal.clamp(
          PostcardVoiceStampData.minBarLevel,
          PostcardVoiceStampData.maxBarLevel,
        ),
      ]);
    }

    final out = List<double>.filled(
      targetBars,
      PostcardVoiceStampData.minBarLevel,
    );
    final count = scaled.length;
    if (count > targetBars) {
      for (var i = 0; i < targetBars; i++) {
        final start = (i * count) ~/ targetBars;
        var end = ((i + 1) * count) ~/ targetBars;
        if (end <= start) end = start + 1;
        if (end > count) end = count;
        var peak = PostcardVoiceStampData.minBarLevel;
        for (var j = start; j < end; j++) {
          if (scaled[j] > peak) peak = scaled[j];
        }
        out[i] = peak;
      }
    } else {
      for (var i = 0; i < targetBars; i++) {
        final pos = (i * (count - 1)) / (targetBars - 1);
        final low = pos.floor().clamp(0, count - 1);
        final high = pos.ceil().clamp(0, count - 1);
        final t = pos - low;
        final interp = scaled[low] * (1.0 - t) + scaled[high] * t;
        out[i] = interp
            .clamp(
              PostcardVoiceStampData.minBarLevel,
              PostcardVoiceStampData.maxBarLevel,
            )
            .toDouble();
      }
    }
    return List<double>.unmodifiable(out);
  }

  /// 基于种子串生成确定性 `[0.12..0.92]` 声波曲线（零随机抖动）。
  static List<double> deterministicEnvelope(
    String seedKey, {
    int targetBars = PostcardVoiceStampData.stampBarCount,
  }) {
    if (targetBars <= 0) return const <double>[];
    final cleanSeed = seedKey.trim().isEmpty ? 'withyou_voice' : seedKey.trim();
    var hash = 0x811C9DC5;
    for (final unit in cleanSeed.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
    }
    final out = List<double>.filled(
      targetBars,
      PostcardVoiceStampData.minBarLevel,
    );
    for (var i = 0; i < targetBars; i++) {
      hash ^= (i + 1) * 0x9E3779B9;
      hash = (hash * 0x01000193) & 0x7FFFFFFF;
      final n1 = (hash & 0xFF) / 255.0;
      final n2 = ((hash >> 8) & 0xFF) / 255.0;
      final arch = math.sin(math.pi * (i + 0.5) / targetBars).clamp(0.18, 1.0);
      final v = 0.22 + 0.72 * arch * (0.36 + 0.64 * (0.6 * n1 + 0.4 * n2));
      out[i] = v.clamp(PostcardVoiceStampData.minBarLevel, 0.92).toDouble();
    }
    return List<double>.unmodifiable(out);
  }
}

/// 明信片导出面板中的「印上真实声波纹与时长铭牌」控制行（底层使用 [PureSwitch]，热区 >= 44dp）。
class PostcardVoiceStampSwitchRow extends StatelessWidget {
  const PostcardVoiceStampSwitchRow({
    super.key,
    required this.value,
    required this.stampData,
    required this.theme,
    required this.enabled,
    required this.onChanged,
  });

  final bool value;
  final PostcardVoiceStampData stampData;
  final AdaptivePhotoTheme theme;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('postcard_voice_stamp_toggle_row'),
      behavior: HitTestBehavior.opaque,
      onTap: enabled ? () => onChanged(!value) : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            color: theme.cardSurfaceBg,
            border: Border.all(
              color: value
                  ? theme.accent.withValues(alpha: 0.45)
                  : theme.cardBorderColor,
            ),
          ),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.graphic_eq_rounded,
                size: 17,
                color: value ? theme.accent : theme.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      '印上真实声波纹与时长铭牌',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.bodyStyle(
                        fontSize: 12.6,
                        fontWeight: FontWeight.w600,
                        color: theme.textPrimary,
                      ),
                    ),
                    Text(
                      '声波纹印章 · ${stampData.formattedRecordedDate} · ${stampData.formattedDuration}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: ThemeTypography.monoMetaStyle(
                        fontSize: 10.5,
                        color: theme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              PureSwitch(
                switchKey: const Key('postcard_voice_stamp_switch'),
                value: value,
                theme: theme,
                semanticLabel: '印上声波纹印章',
                onChanged: enabled ? onChanged : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 渲染在拍立得/杂志胶片明信片留白处的矢量声波纹印章与时长铭牌。
class PostcardVoiceWaveformStamp extends StatelessWidget {
  const PostcardVoiceWaveformStamp({
    super.key,
    required this.data,
    required this.accentColor,
    this.darkFilmStyle = false,
    this.compact = false,
  });

  final PostcardVoiceStampData data;
  final Color accentColor;
  final bool darkFilmStyle;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final Color bgColor = darkFilmStyle
        ? Colors.white.withValues(alpha: 0.06)
        : const Color(0x0D241F1B);
    final Color borderColor = darkFilmStyle
        ? accentColor.withValues(alpha: 0.32)
        : const Color(0x22241F1B);
    final Color primaryInk = darkFilmStyle
        ? const Color(0xFFEDE6DD)
        : const Color(0xFF332C26);
    final Color secondaryInk = darkFilmStyle
        ? const Color(0xFFA89E93)
        : const Color(0xFF786E65);
    final Color badgeBg = darkFilmStyle
        ? accentColor.withValues(alpha: 0.18)
        : const Color(0x14241F1B);

    return Semantics(
      label: '留声印记，${data.formattedRecordedDate}，时长 ${data.formattedDuration}',
      excludeSemantics: true,
      child: Container(
      key: const Key('postcard_voice_waveform_stamp'),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 9,
        vertical: compact ? 4 : 6,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: bgColor,
        border: Border.all(color: borderColor, width: 0.7),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.graphic_eq_rounded,
                size: 12,
                color: accentColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: SizedBox(
                  height: compact ? 15 : 17,
                  child: CustomPaint(
                    key: const Key('postcard_voice_waveform_custom_paint'),
                    painter: VoiceWaveformStampPainter(
                      bars: data.bars,
                      primaryColor: primaryInk.withValues(
                        alpha: darkFilmStyle ? 0.78 : 0.72,
                      ),
                      peakAccentColor: accentColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 7),
              Container(
                key: const Key('postcard_voice_duration_plaque'),
                padding: EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: compact ? 1.5 : 2,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: badgeBg,
                ),
                child: Text(
                  data.formattedDuration,
                  maxLines: 1,
                  style: ThemeTypography.monoMetaStyle(
                    fontSize: 9.2,
                    fontWeight: FontWeight.w600,
                    color: darkFilmStyle ? accentColor : primaryInk,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 2 : 3),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '留声印记',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 8.6,
                    letterSpacing: 0.5,
                    color: secondaryInk,
                  ),
                ),
              ),
              Text(
                data.formattedRecordedDate,
                key: const Key('postcard_voice_recorded_date_label'),
                maxLines: 1,
                style: ThemeTypography.monoMetaStyle(
                  fontSize: 8.8,
                  color: secondaryInk,
                ),
              ),
            ],
          ),
        ],
      ),
      ),
    );
  }
}

/// 36 段细腻对称矢量声波印章绘制器（同时暴露静态绘制方法供批量离屏 4×6 冲印画布复用）。
class VoiceWaveformStampPainter extends CustomPainter {
  const VoiceWaveformStampPainter({
    required this.bars,
    required this.primaryColor,
    required this.peakAccentColor,
  });

  final List<double> bars;
  final Color primaryColor;
  final Color peakAccentColor;

  static void paintBarsOnCanvas(
    Canvas canvas,
    Rect area, {
    required List<double> bars,
    required Color primaryColor,
    required Color peakAccentColor,
  }) {
    if (area.isEmpty || bars.isEmpty) return;
    final int count = bars.length;
    final double slotWidth = area.width / count;
    final double barWidth = (slotWidth * 0.54).clamp(1.2, 7.5);
    final double centerY = area.center.dy;
    final double minBarH = math.max(2.0, area.height * 0.16);
    final double maxBarH = math.max(minBarH + 1.5, area.height * 0.94);

    final basePaint = Paint()
      ..color = primaryColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;
    final peakPaint = Paint()
      ..color = peakAccentColor
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    for (var i = 0; i < count; i++) {
      final double level = bars[i]
          .clamp(
            PostcardVoiceStampData.minBarLevel,
            PostcardVoiceStampData.maxBarLevel,
          )
          .toDouble();
      final double h = minBarH + (maxBarH - minBarH) * level;
      final double x = area.left + i * slotWidth + (slotWidth - barWidth) * 0.5;
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, centerY - h * 0.5, barWidth, h),
        Radius.circular(barWidth * 0.5),
      );
      canvas.drawRRect(rrect, level >= 0.66 ? peakPaint : basePaint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    paintBarsOnCanvas(
      canvas,
      Offset.zero & size,
      bars: bars,
      primaryColor: primaryColor,
      peakAccentColor: peakAccentColor,
    );
  }

  @override
  bool shouldRepaint(covariant VoiceWaveformStampPainter oldDelegate) {
    return oldDelegate.bars != bars ||
        oldDelegate.primaryColor != primaryColor ||
        oldDelegate.peakAccentColor != peakAccentColor;
  }
}
