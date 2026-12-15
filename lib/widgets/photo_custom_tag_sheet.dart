import 'package:material_ui/material_ui.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import 'gallery_modal_sheet.dart';

/// Returns the edited set, or null on dismissal. For batch edits, apply the
/// difference from the initial common tags to preserve photo-specific tags.
Future<List<String>?> showPhotoCustomTagSheet({
  required BuildContext context,
  required AdaptivePhotoTheme theme,
  required Iterable<String> initialTags,
  Iterable<String> suggestions = const [],
}) => showGalleryModalSheet<List<String>>(
  context: context,
  theme: theme,
  title: '标签',
  showCloseButton: true,
  builder: (_) => PhotoCustomTagSheet(
    theme: theme,
    initialTags: initialTags,
    suggestions: suggestions,
  ),
);

class PhotoCustomTagSheet extends StatefulWidget {
  const PhotoCustomTagSheet({
    super.key,
    required this.theme,
    required this.initialTags,
    this.suggestions = const [],
  });

  final AdaptivePhotoTheme theme;
  final Iterable<String> initialTags;
  final Iterable<String> suggestions;

  @override
  State<PhotoCustomTagSheet> createState() => _PhotoCustomTagSheetState();
}

class _PhotoCustomTagSheetState extends State<PhotoCustomTagSheet> {
  final _input = TextEditingController();
  final _tags = <String, String>{};
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final tag in widget.initialTags) {
      _add(tag);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  bool _add(String value) {
    final tag = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    final key = tag.toLowerCase();
    _error = null;
    if (tag.isEmpty || _tags.containsKey(key)) return true;
    if (tag.characters.length > 16 || _tags.length >= 12) {
      _error = tag.characters.length > 16 ? '每个标签最多 16 个字' : '每张照片最多 12 个标签';
      return false;
    }
    _tags[key] = tag;
    return true;
  }

  void _submit({bool save = false}) {
    final valid = _add(_input.text);
    if (valid) _input.clear();
    if (save && valid) {
      Navigator.pop(context, _tags.values.toList(growable: false));
      return;
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final Duration buttonMotion = AppMotion.reduceMotionOf(context)
        ? Duration.zero
        : AppMotion.pressDown;
    final choices = widget.suggestions
        .where((tag) => !_tags.containsKey(tag.trim().toLowerCase()))
        .take(12);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _input,
            maxLength: 16,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: '添加标签（${_tags.length}/12）',
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: '添加',
                style: IconButton.styleFrom(animationDuration: buttonMotion),
                onPressed: _submit,
                icon: const Icon(Icons.add),
              ),
            ),
          ),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final entry in _tags.entries)
                InputChip(
                  label: Text(entry.value),
                  onDeleted: () => setState(() {
                    _tags.remove(entry.key);
                    _error = null;
                  }),
                ),
              if (_tags.length < 12)
                for (final tag in choices)
                  ActionChip(
                    label: Text(tag),
                    onPressed: () => setState(() => _add(tag)),
                  ),
            ],
          ),
          const SizedBox(height: 16),
          GalleryModalActionRow(
            theme: widget.theme,
            primaryLabel: '保存',
            onPrimary: () => _submit(save: true),
            secondaryLabel: '取消',
            onSecondary: () => Navigator.pop(context),
          ),
        ],
      ),
    );
  }
}
