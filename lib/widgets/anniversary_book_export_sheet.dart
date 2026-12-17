import 'package:material_ui/material_ui.dart';

import '../services/album_library_store.dart';
import '../services/anniversary_book_print_renderer.dart';
import '../services/memory_interaction_store.dart';
import '../services/postcard_batch_print_renderer.dart';
import '../services/rituals_store.dart';
import '../services/sync/couple_space_store.dart';
import '../theme/app_theme.dart';
import '../theme/theme_typography.dart';
import 'gallery_modal_sheet.dart';

/// Offered inside the two existing poster sheets, outside their capture areas.
class AnniversaryBookOption extends StatelessWidget {
  const AnniversaryBookOption({
    super.key,
    required this.library,
    required this.interactions,
    required this.theme,
    this.rituals,
    this.couple,
  });

  final AlbumLibraryStore library;
  final MemoryInteractionStore interactions;
  final AdaptivePhotoTheme theme;
  final RitualsStore? rituals;
  final CoupleSpaceStore? couple;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      key: const Key('anniversary_book_option'),
      style: TextButton.styleFrom(foregroundColor: theme.textPrimary),
      icon: const Icon(Icons.auto_stories_outlined),
      label: const Text('周年实体纪念书 · 300 DPI'),
      onPressed: () => showGalleryModalSheet<void>(
        context: context,
        theme: theme,
        maxHeightFactor: .94,
        showFloatingClose: false,
        showDragHandle: false,
        enableDrag: false,
        isDismissible: false,
        builder: (_) => _BookSheet(option: this),
      ),
    );
  }
}

class _BookSheet extends StatefulWidget {
  const _BookSheet({required this.option});
  final AnniversaryBookOption option;
  @override
  State<_BookSheet> createState() => _BookSheetState();
}

class _BookSheetState extends State<_BookSheet> {
  bool _yearOnly = true;
  bool _includeNotes = false;
  late AnniversaryBook _book;
  BatchPrintCancelToken? _token;
  int _saved = 0;
  String? _message;

  @override
  void initState() {
    super.initState();
    _select(true);
  }

  void _select(bool current) {
    _yearOnly = current;
    _message = null;
    _saved = 0;
    final option = widget.option;
    _book = AnniversaryBook.select(
      library: option.library,
      interactions: option.interactions,
      rituals: option.rituals,
      couple: option.couple,
      includeNotes: _includeNotes,
      year: current ? DateTime.now().year : null,
    );
  }

  @override
  void dispose() {
    _token?.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    if (_token != null) return;
    final token = BatchPrintCancelToken();
    setState(() {
      _token = token;
      _saved = 0;
      _message = null;
    });
    final result = await AnniversaryBookPrintRenderer.export(
      _book,
      cancel: token,
      onSaved: (n) {
        if (mounted) setState(() => _saved = n);
      },
    );
    if (!mounted) return;
    setState(() {
      _token = null;
      _select(_yearOnly);
      final status = result.error ?? (result.cancelled ? '已停止' : '导出完成');
      _message = '$status，已保存 ${result.saved} 张到系统相册';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = widget.option.theme;
    final token = _token;
    final count = _book.pages.length;
    final running = token != null;
    final primary = theme.textPrimary;
    final secondary = theme.textSecondary;
    final sections = _book.pages.map((p) => p.section).toSet();
    return PopScope(
      canPop: !running,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '周年实体纪念书',
                    style: ThemeTypography.sectionHeadingStyle(
                      color: primary,
                      fontSize: 19,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (!running)
                  IconButton(
                    tooltip: '关闭纪念书',
                    color: primary,
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              children: [
                for (final current in [true, false])
                  ChoiceChip(
                    backgroundColor: theme.surfaceSecondary,
                    selectedColor: theme.accentSoft,
                    checkmarkColor: primary,
                    labelStyle: ThemeTypography.bodyStyle(color: primary),
                    label: Text(current ? '今年' : '全部时光'),
                    selected: _yearOnly == current,
                    onSelected: running
                        ? null
                        : (_) => setState(() => _select(current)),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (!running) ...[
              Text(
                count == 0
                    ? '这个时段还没有可印制的内容，试试其他时段或先点亮一件小事。'
                    : '$count 张双页对开图 · 2400 × 1800 像素 · 300 DPI',
                style: ThemeTypography.bodyStyle(
                  color: primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (count > 0) ...[
                const SizedBox(height: 8),
                Text(
                  [
                    ...sections,
                    if (_book.pages.any((p) => p.voice)) '留声声纹',
                  ].join('  /  '),
                  style: ThemeTypography.bodyStyle(color: secondary),
                ),
                const SizedBox(height: 8),
                Text(
                  '包含照片和公开说明，不含私语及音频。按页保存，停止后保留已导出的图片。',
                  style: ThemeTypography.bodyStyle(color: secondary),
                ),
              ],
              if (sections.contains('恋爱百事志'))
                CheckboxListTile(
                  title: Text(
                    '印上百事志打卡备注',
                    style: ThemeTypography.bodyStyle(color: primary),
                  ),
                  value: _includeNotes,
                  activeColor: theme.accent,
                  contentPadding: EdgeInsets.zero,
                  onChanged: (value) => setState(() {
                    _includeNotes = value ?? false;
                    _select(_yearOnly);
                  }),
                ),
              if (_book.missing > 0)
                Text(
                  '已跳过 ${_book.missing} 张尚未下载原图的照片。',
                  style: ThemeTypography.bodyStyle(color: secondary),
                ),
            ],
            if (running) ...[
              LinearProgressIndicator(
                value: _saved / count,
                color: theme.accent,
                semanticsLabel: '纪念书保存进度',
              ),
              const SizedBox(height: 8),
              Text(
                '已保存 $_saved / $count 张',
                style: ThemeTypography.bodyStyle(color: primary),
              ),
            ],
            if (_message != null)
              Semantics(
                liveRegion: true,
                child: Text(
                  _message!,
                  style: ThemeTypography.bodyStyle(color: primary),
                ),
              ),
            const SizedBox(height: 16),
            if (running)
              OutlinedButton(
                key: const Key('book_cancel'),
                onPressed: token.isCancelled
                    ? null
                    : () => setState(token.cancel),
                child: Text(
                  token.isCancelled ? '正在停止…' : '停止导出',
                  style: ThemeTypography.bodyStyle(color: primary),
                ),
              )
            else
              FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(44, 48),
                  backgroundColor: theme.accent,
                  foregroundColor: theme.onAccent,
                ),
                key: const Key('book_save'),
                onPressed: count == 0 ? null : _start,
                child: const Text('保存纪念书到相册'),
              ),
          ],
        ),
      ),
    );
  }
}
