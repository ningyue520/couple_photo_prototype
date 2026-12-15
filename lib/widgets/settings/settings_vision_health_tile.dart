import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/album_library_store.dart';
import '../../services/memory_interaction_store.dart';
import '../../services/offline_vision_service.dart';
import '../../theme/app_theme.dart';

class SettingsVisionHealthTile extends StatefulWidget {
  const SettingsVisionHealthTile({
    super.key,
    required this.library,
    required this.interactions,
    required this.theme,
    required this.busy,
  });

  final AlbumLibraryStore library;
  final MemoryInteractionStore interactions;
  final AdaptivePhotoTheme theme;
  final bool busy;

  @override
  State<SettingsVisionHealthTile> createState() =>
      _SettingsVisionHealthTileState();
}

class _SettingsVisionHealthTileState extends State<SettingsVisionHealthTile> {
  final service = OfflineVisionService.instance;
  String _status = '正在检查…';
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    service.enabledNotifier.addListener(_refresh);
    service.isRunningNotifier.addListener(_refresh);
    _refresh();
  }

  @override
  void dispose() {
    service.enabledNotifier.removeListener(_refresh);
    service.isRunningNotifier.removeListener(_refresh);
    super.dispose();
  }

  Future<int?> _ocrCount() async {
    const channel = MethodChannel('couple_photo_prototype/vision_index');
    try {
      final count = await channel.invokeMethod<Object?>('getOcrCount');
      return count is int && count >= 0 ? count : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<void> _refresh() async {
    final request = ++_generation;
    if (!service.isEnabled || service.isRunning) {
      setState(() => _status = service.isEnabled ? '正在扫描…' : '已关闭，请先开启智能识图');
      return;
    }
    final health = await service.getVisionHealthSnapshot();
    final recognized = await _ocrCount();
    final ocr = recognized == null ? '' : ' · 已识字 $recognized 张';
    if (!mounted || request != _generation) return;
    final count = service.indexedPhotoCount(widget.library);
    final status = switch (health.error) {
      'paused' => '扫描暂停，请在前台并保持电量充足后重试',
      'decode' || 'path' => '部分照片无法读取，请检查原图后重试',
      'init' => '模型初始化失败，请重新扫描',
      'face' => '人脸检测失败，请重新扫描',
      'label' => '场景识别失败，请重新扫描',
      'channel' => '无法读取自检结果，请重启应用',
      null when health.supported && health.indexed > 0 && count > 0 =>
        '正常（已索引 $count 张$ocr）\n${health.faces > 0 ? "最近检出 ${health.faces} 张人脸" : "本次尚未检出人脸，请用清晰正脸照复验"}',
      null when health.indexed == 0 || count == 0 =>
        '尚未验证（已索引 $count 张$ocr），请导入正脸照后重新扫描',
      _ => '识图异常，请重新扫描',
    };
    setState(() => _status = status);
  }

  Future<void> _scan() async {
    if (widget.busy || service.isRunning || !service.isEnabled) return;
    try {
      await service.scheduleIdleIndexing(
        widget.library,
        widget.interactions,
        forceReindex: true,
      );
      if (mounted) await _refresh();
    } catch (_) {
      if (mounted) setState(() => _status = '扫描中断，请稍后重试');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Text(
          '本机离线智能识图：$_status',
          key: const Key('vision_health_status'),
          style: TextStyle(color: widget.theme.textPrimary, fontSize: 14),
        ),
        TextButton(
          key: const Key('vision_health_rescan'),
          style: TextButton.styleFrom(
            minimumSize: const Size(44, 44),
            foregroundColor: widget.theme.accent,
          ),
          onPressed: widget.busy || service.isRunning || !service.isEnabled
              ? null
              : _scan,
          child: const Text('重新扫描'),
        ),
      ],
    );
  }
}
