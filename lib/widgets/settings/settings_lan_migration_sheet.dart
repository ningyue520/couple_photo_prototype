part of '../gallery_settings_sheet.dart';

class _LanMigrationCodeDialog extends StatefulWidget {
  const _LanMigrationCodeDialog({
    required this.invitation,
    required this.progress,
    required this.lease,
    required this.service,
    required this.theme,
  });

  final String invitation;
  final ValueNotifier<BackupProgress?> progress;
  final MigrationScreenLease lease;
  final BackupArchiveService service;
  final AdaptivePhotoTheme theme;

  @override
  State<_LanMigrationCodeDialog> createState() =>
      _LanMigrationCodeDialogState();
}

class _LanMigrationCodeDialogState extends State<_LanMigrationCodeDialog> {
  final _elapsed = Stopwatch()..start();

  @override
  void dispose() {
    unawaited(widget.lease.release());
    super.dispose();
  }

  late final Stream<String> _status =
      Stream<void>.periodic(const Duration(milliseconds: 750), (_) {}).asyncMap(
        (_) async {
          var status = 'failure';
          try {
            status = await widget.service.lanMigrationStatus();
            return status;
          } finally {
            if (status != 'waiting' && status != 'sending') {
              await widget.lease.release();
            }
          }
        },
      );

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String>(
      stream: _status,
      initialData: 'waiting',
      builder: (context, snapshot) {
        final status = snapshot.hasError ? 'failure' : snapshot.data;
        final waiting = status == 'waiting';
        final sending = status == 'sending';
        final message = switch (status) {
          'waiting' =>
            '请用新手机当面扫描，换机码剩余 ${(120 - _elapsed.elapsed.inSeconds).clamp(0, 120)} 秒。',
          'sending' => '正在加密直传。请让两台手机保持在换机页面。',
          'success' => '新手机已完成接收与校验。',
          'cancelled' => '换机已取消。',
          'failure:migration_missing_originals' =>
            BackupArchiveService.describeError('migration_missing_originals'),
          'failure:migration_missing_voice' =>
            BackupArchiveService.describeError('migration_missing_voice'),
          _ => '未收到新手机的完成确认，请检查新机结果。',
        };
        return GalleryActionDialog(
          title: const Text('面对面换机'),
          theme: widget.theme,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (waiting)
                StandardQrCodeView(
                  data: widget.invitation,
                  size: 192,
                  borderColor: widget.theme.cardBorderColor,
                  semanticsLabel: '一次性换机码',
                ),
              if (sending) _MigrationMeter(progress: widget.progress),
              const SizedBox(height: 12),
              Text(message),
            ],
          ),
          actions: GalleryModalActionRow(
            theme: widget.theme,
            primaryLabel: waiting || sending ? '取消' : '完成',
            onPrimary: () => Navigator.pop(context),
          ),
        );
      },
    );
  }
}

class _MigrationMeter extends StatelessWidget {
  const _MigrationMeter({required this.progress});
  final ValueNotifier<BackupProgress?> progress;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<BackupProgress?>(
    valueListenable: progress,
    builder: (context, value, _) {
      if (value == null) return const Text('正在建立加密传输…');
      final known = value.totalBytes > 0;
      final rate = value.bytesPerSec;
      final left = value.totalBytes - value.transferredBytes;
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LinearProgressIndicator(value: known ? value.fraction : null),
          const SizedBox(height: 8),
          Text(
            known
                ? '${(100 * value.fraction).floor()}% · 已传 ${value.processed} / ${value.total} 项'
                : '已传 ${value.processed} 项 · ${(value.transferredBytes / 1000000).toStringAsFixed(1)} MB',
          ),
          Text(
            '${(rate / 1000000).toStringAsFixed(2)} MB/s · ${!known
                ? "旧手机未提供总量"
                : left <= 0
                ? "正在校验"
                : rate <= 0
                ? "正在估算"
                : "预计剩余 ${(left / rate).ceil()} 秒"}',
          ),
        ],
      );
    },
  );
}

class LanMigrationPreflightDialog extends StatefulWidget {
  const LanMigrationPreflightDialog({
    super.key,
    required this.theme,
    required this.initial,
    required this.inspect,
    required this.fetch,
  });
  final AdaptivePhotoTheme theme;
  final MigrationPreflight initial;
  final Future<MigrationPreflight> Function() inspect;
  final Future<void> Function(List<String>, void Function(int), bool Function())
  fetch;

  @override
  State<LanMigrationPreflightDialog> createState() => _PreflightState();
}

class _PreflightState extends State<LanMigrationPreflightDialog> {
  late MigrationPreflight snapshot = widget.initial;
  final lease = MigrationScreenLease();
  int done = 0;
  bool running = false;
  bool failed = false;
  bool cancelled = false;

  @override
  void dispose() {
    cancelled = true;
    unawaited(lease.release());
    super.dispose();
  }

  Future<void> _fetch() async {
    if (running) return;
    setState(() {
      running = true;
      failed = false;
      done = 0;
    });
    try {
      await lease.run(
        () => widget.fetch(snapshot.missing, (value) {
          if (mounted && !cancelled) setState(() => done = value);
        }, () => cancelled || !mounted),
      );
      if (cancelled || !mounted) return;
      final updated = await widget.inspect();
      if (cancelled || !mounted) return;
      setState(() {
        snapshot = updated;
        failed = snapshot.missing.isNotEmpty;
      });
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = snapshot.missing.length;
    return GalleryActionDialog(
      theme: widget.theme,
      title: const Text('换机前检查'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '相册 ${snapshot.albums} 本 · 本机原图 ${snapshot.originals} 张\n实况 ${snapshot.motion} 段 · 留声 ${snapshot.voice} 条 · 暗室 ${snapshot.vault} 项',
          ),
          const SizedBox(height: 10),
          Text(
            '本机待传约 ${(snapshot.totalBytes / 1000000).toStringAsFixed(1)} MB',
          ),
          const SizedBox(height: 12),
          Text(n == 0 ? '原图已备齐，可生成一次性换机码。' : '还有 $n 张伴侣共享原图未下载到本机'),
          if (n > 0) const Text('请让伴侣打开应用，并连接同一 Wi-Fi 或热点。'),
          if (running && n > 0) ...[
            LinearProgressIndicator(value: done / n),
            Text('已拉齐 $done / $n 张'),
          ],
          if (failed) const Text('未能全部拉齐，请检查伴侣连接、原图和剩余空间后重试。'),
        ],
      ),
      actions: GalleryModalActionRow(
        theme: widget.theme,
        primaryLabel: n == 0 ? '生成换机码' : '同 Wi-Fi 一键拉齐原图',
        secondaryLabel: '取消',
        onPrimary: running
            ? null
            : n > 0
            ? _fetch
            : () => Navigator.pop(context, true),
        onSecondary: () {
          cancelled = true;
          Navigator.pop(context, false);
        },
      ),
    );
  }
}
