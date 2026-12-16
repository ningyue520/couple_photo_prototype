import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/rituals_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'glass_toast.dart';

class WidgetInstanceBindingSection extends StatefulWidget {
  const WidgetInstanceBindingSection({
    super.key,
    required this.rituals,
    required this.library,
    required this.theme,
  });

  final RitualsStore rituals;
  final AlbumLibraryStore library;
  final AdaptivePhotoTheme theme;

  @override
  State<WidgetInstanceBindingSection> createState() => _BindingSectionState();
}

class _BindingSectionState extends State<WidgetInstanceBindingSection>
    with WidgetsBindingObserver {
  List<WidgetInstanceBinding> _items = const [];
  bool _saving = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_reload());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_reload());
  }

  Future<void> _reload() async {
    final request = ++_request;
    try {
      final items = await widget.rituals.listWidgetInstances();
      if (mounted && request == _request) setState(() => _items = items);
    } catch (_) {
      if (mounted && request == _request) setState(() => _items = const []);
    }
  }

  Future<void> _save(WidgetInstanceBinding binding) async {
    if (_saving) return;
    setState(() => _saving = true);
    final saved = await widget.rituals.publishWidgetSnapshot(
      widget.library,
      change: binding,
    );
    if (!mounted) return;
    if (!saved) {
      GlassToast.show(context, '组件已移除或更新失败，请重新选择', theme: widget.theme);
    }
    await _reload();
    if (mounted) setState(() => _saving = false);
  }

  Widget _choice(
    int id,
    String field,
    String title,
    String? current,
    Map<String, String> choices,
    ValueChanged<String> change,
  ) {
    return Row(
      children: [
        Text(
          title,
          style: ThemeTypography.bodyStyle(color: widget.theme.textSecondary),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              key: ValueKey('widget_binding_${id}_$field'),
              isExpanded: true,
              value: choices.containsKey(current) ? current : '',
              dropdownColor: widget.theme.surfacePrimary,
              iconEnabledColor: widget.theme.textSecondary,
              style: ThemeTypography.bodyStyle(color: widget.theme.textPrimary),
              items: [
                for (final option in choices.entries)
                  DropdownMenuItem(
                    value: option.key,
                    child: Text(
                      option.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: _saving
                  ? null
                  : (value) {
                      if (value != null) change(value);
                    },
            ),
          ),
        ),
      ],
    );
  }

  Widget _card(
    WidgetInstanceBinding item,
    Map<String, String> albums,
    Map<String, String> events,
  ) {
    final id = item.widgetId;
    final album = albums.containsKey(item.albumId) ? item.albumId : null;
    final event = events.containsKey(item.anniversaryId)
        ? item.anniversaryId
        : null;
    final delivery = item.deliveryPriority;
    final global = album == null && event == null && delivery == null;
    void update(String? a, String? e, bool? d) {
      unawaited(
        _save(
          WidgetInstanceBinding(
            widgetId: id,
            size: item.size,
            albumId: a,
            anniversaryId: e,
            deliveryPriority: d,
          ),
        ),
      );
    }

    return Container(
      key: ValueKey('widget_binding_$id'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: widget.theme.surfaceSecondary,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: item.size == '4x2' ? 44 : 25,
                height: 25,
                decoration: BoxDecoration(
                  color: widget.theme.accent.withValues(alpha: .15),
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: widget.theme.accent),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${item.size.replaceAll('x', ' × ')}  ·  #$id',
                  style: ThemeTypography.monoMetaStyle(
                    color: widget.theme.textPrimary,
                  ),
                ),
              ),
              if (!global)
                TextButton(
                  key: ValueKey('widget_reset_$id'),
                  onPressed: _saving ? null : () => update(null, null, null),
                  child: const Text('恢复全局'),
                ),
            ],
          ),
          _choice(
            id,
            'album',
            '相册',
            album,
            albums,
            (v) => update(v.isEmpty ? null : v, event, delivery),
          ),
          _choice(
            id,
            'event',
            '纪念日',
            event,
            events,
            (v) => update(album, v.isEmpty ? null : v, delivery),
          ),
          _choice(id, 'delivery', '传情', delivery?.toString(), const {
            '': '跟随全局',
            'true': '优先显示',
            'false': '不接收',
          }, (v) => update(album, event, bool.tryParse(v))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_items.length < 2) return const SizedBox.shrink();
    final albums = {
      '': '跟随全局',
      for (final a in widget.library.albums) a.albumId: a.title,
    };
    final events = {
      '': '跟随全局',
      for (final e in widget.library.anniversaries) e.id: e.title,
    };
    return ExpansionTile(
      key: const Key('widget_instance_bindings'),
      tilePadding: EdgeInsets.zero,
      iconColor: widget.theme.accent,
      title: Text(
        '按桌面组件分别指定内容',
        style: ThemeTypography.sectionHeadingStyle(
          color: widget.theme.textPrimary,
        ),
      ),
      children: [for (final item in _items) _card(item, albums, events)],
    );
  }
}
