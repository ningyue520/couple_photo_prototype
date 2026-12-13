part of 'viewer_postcard_back.dart';

extension _RecordingStrip on _FloatingCrystalPostcardState {
  Widget _buildCompactRecordingStrip(
    BuildContext context,
    VoiceRecordState state, {
    required bool compactViewport,
    bool ultraCompact = false,
  }) {
    final theme = widget.theme;
    final elapsedText = _FloatingCrystalPostcardState._formatClockMs(state.elapsedMs);
    const maxText = '01:00';
    final List<double> bars = state.liveBars.isNotEmpty
        ? VoiceNoteAttachment.normalizeWaveform(
            state.liveBars,
            targetBars: VoiceNoteAttachment.defaultBarCount,
          )
        : List<double>.filled(
            VoiceNoteAttachment.defaultBarCount,
            state.currentLevel.clamp(0.08, 1.0),
          );

    return Container(
      key: const Key('viewer_postcard_recording_strip'),
      padding: EdgeInsets.fromLTRB(
        compactViewport ? 10 : 12,
        ultraCompact ? 4 : (compactViewport ? 7 : 8),
        compactViewport ? 10 : 12,
        ultraCompact ? 4 : (compactViewport ? 6 : 7),
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: theme.cardSurfaceBg,
        border: Border.all(
          color: theme.accent.withValues(alpha: 0.45),
          width: 0.6,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              RepaintBoundary(
                child: AnimatedBuilder(
                  animation: _pulseCtrl,
                  builder: (context, _) {
                    final alpha = 0.45 + 0.55 * _pulseCtrl.value;
                    return Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: theme.dangerColor.withValues(alpha: alpha),
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: SizedBox(
                  height: ultraCompact ? 14 : (compactViewport ? 18 : 22),
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: VoiceWaveformPainter(
                        bars: bars,
                        progress: 1.0,
                        activeColor: theme.accent,
                        inactiveColor: theme.textSecondary.withValues(
                          alpha: 0.24,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '$elapsedText / $maxText',
                maxLines: 1,
                style: ThemeTypography.monoMetaStyle(
                  color: theme.textPrimary,
                  fontSize: compactViewport ? 10.2 : 10.8,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '再点麦克风即保存',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: ThemeTypography.metaStyle(
                    color: theme.textSecondary,
                    fontSize: compactViewport ? 10.4 : 11.0,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                excludeSemantics: true,
                label: '取消录音',
                child: SpringPressable(
                  key: const Key('viewer_postcard_voice_cancel_btn'),
                  onTap: _busy ? null : _cancelRecording,
                  borderRadius: 999,
                  rippleColor: theme.textSecondary,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 44,
                      minHeight: 44,
                    ),
                    child: Center(
                      widthFactor: 1.0,
                      child: Container(
                        alignment: Alignment.center,
                        padding: EdgeInsets.symmetric(
                          horizontal: compactViewport ? 10 : 12,
                          vertical: 4.5,
                        ),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(999),
                          color: theme.surfaceSecondary,
                          border: Border.all(
                            color: theme.cardBorderColor,
                            width: 0.6,
                          ),
                        ),
                        child: Text(
                          '取消',
                          maxLines: 1,
                          style: ThemeTypography.metaStyle(
                            color: theme.textSecondary,
                            fontSize: compactViewport ? 10.6 : 11.2,
                            fontWeight: FontWeight.w500,
                          ),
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
    );
  }

  Widget _buildCompactNoticeBanner(
    BuildContext context,
    _PostcardVoiceNoticeKind kind,
    String text, {
    required bool compactViewport,
  }) {
    final theme = widget.theme;
    final IconData icon = switch (kind) {
      _PostcardVoiceNoticeKind.permissionDenied => Icons.mic_off_outlined,
      _PostcardVoiceNoticeKind.tooShort => Icons.schedule_rounded,
      _PostcardVoiceNoticeKind.error => Icons.info_outline_rounded,
    };

    return Container(
      key: const Key('viewer_postcard_voice_notice'),
      padding: EdgeInsets.symmetric(
        horizontal: compactViewport ? 10 : 11,
        vertical: compactViewport ? 6.5 : 7.5,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: theme.surfaceSecondary,
        border: Border.all(
          color: theme.cardBorderColor,
          width: 0.6,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Icon(icon, size: 14, color: theme.accent),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: ThemeTypography.metaStyle(
                color: theme.textPrimary,
                fontSize: compactViewport ? 10.8 : 11.2,
                height: 1.32,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Semantics(
            button: true,
            excludeSemantics: true,
            label: '关闭提示',
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _clearNotice,
              child: SizedBox(
                width: 44,
                height: 44,
                child: Center(
                  child: Icon(
                    Icons.close_rounded,
                    size: 15,
                    color: theme.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
