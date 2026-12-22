import 'package:material_ui/material_ui.dart';

import '../data/offline_geo_catalog.dart';
import '../models/album_model.dart';
import '../theme/app_motion.dart';
import '../theme/app_theme.dart';
import '../utils/cross_timezone_formatter.dart';
import '../utils/photo_metadata_override_helper.dart';
import 'gallery_modal_sheet.dart';

/// Return the committed selection so an already open darkroom can refresh.
typedef ApplyPhotoDateCity = Future<List<PhotoItem>> Function(
  List<PhotoItem> photos,
  PhotoDateCityEdit edit,
);

Future<List<PhotoItem>?> showPhotoDateCityEditSheet(
  BuildContext context, {
  required AdaptivePhotoTheme theme,
  required List<PhotoItem> photos,
  required ApplyPhotoDateCity onApply,
  Listenable? accessChanges,
  bool Function()? canEdit,
}) {
  if (photos.isEmpty) return Future.value();
  final selection = List<PhotoItem>.unmodifiable(photos);
  Future<List<PhotoItem>> applyIfAuthorized(
    List<PhotoItem> selected,
    PhotoDateCityEdit edit,
  ) {
    if (canEdit != null && !canEdit()) {
      throw StateError('Photo access changed');
    }
    return onApply(selected, edit);
  }

  Widget editor() => _Editor(
    photos: selection,
    onApply: applyIfAuthorized,
    theme: theme,
    accessChanges: accessChanges,
    canEdit: canEdit,
  );
  return showGalleryModalSheet<List<PhotoItem>>(
    context: context,
    theme: theme,
    title: '拍摄日期与城市',
    maxHeightFactor: 0.85,
    builder: (_) => accessChanges == null
        ? editor()
        : ListenableBuilder(
            listenable: accessChanges,
            builder: (context, _) =>
                canEdit?.call() == false ? const SizedBox.shrink() : editor(),
          ),
  );
}

class _Editor extends StatefulWidget {
  const _Editor({
    required this.photos,
    required this.onApply,
    required this.theme,
    this.accessChanges,
    this.canEdit,
  });
  final List<PhotoItem> photos;
  final ApplyPhotoDateCity onApply;
  final AdaptivePhotoTheme theme;
  final Listenable? accessChanges;
  final bool Function()? canEdit;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  DateTime? day;
  OfflineGeoCity? city;
  bool shift = false;
  bool saving = false;
  bool failed = false;
  String query = '';

  Future<void> pickDay() async {
    final initial =
        day ??
        CrossTimezoneFormatter.wallClock(widget.photos.first) ??
        DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: DateTime(
        initial.year.clamp(1900, 2100),
        initial.month,
        initial.day,
      ),
      firstDate: DateTime(1900),
      lastDate: DateTime(2100, 12, 31),
      builder: (context, child) => widget.accessChanges == null
          ? child ?? const SizedBox.shrink()
          : ListenableBuilder(
              listenable: widget.accessChanges!,
              builder: (context, _) => widget.canEdit?.call() == false
                  ? const SizedBox.shrink()
                  : child ?? const SizedBox.shrink(),
            ),
    );
    if (mounted && picked != null) setState(() => day = picked);
  }

  Future<void> save(PhotoDateCityEdit edit) async {
    if (saving) return;
    setState(() {
      saving = true;
      failed = false;
    });
    try {
      final updated = await widget.onApply(widget.photos, edit);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      Navigator.of(context).pop(updated);
    } catch (_) {
      if (mounted) {
        setState(() {
          saving = false;
          failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final matches = query.isEmpty
        ? const <OfflineGeoCity>[]
        : OfflineGeoCatalog.searchCities(query);
    final theme = widget.theme;
    final Duration buttonMotion = AppMotion.reduceMotionOf(context)
        ? Duration.zero
        : AppMotion.quickSwitch;
    final ButtonStyle textButtonStyle = TextButton.styleFrom(
      animationDuration: buttonMotion,
    );
    final ButtonStyle filledButtonStyle = FilledButton.styleFrom(
      animationDuration: buttonMotion,
    );
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton(
            style: textButtonStyle,
            onPressed: saving ? null : pickDay,
            child: Text(
              day == null
                  ? '选择拍摄日期'
                  : '${day!.year}年${day!.month}月${day!.day}日',
            ),
          ),
          if (widget.photos.length > 1)
            Wrap(
              spacing: 8,
              children: [
                for (final mode in [false, true])
                  ChoiceChip(
                    label: Text(mode ? '按原间隔平移' : '统一设日'),
                    selected: shift == mode,
                    onSelected: saving
                        ? null
                        : (_) => setState(() => shift = mode),
                  ),
              ],
            ),
          if (shift)
            Text(
              '以首张有拍摄时间的照片为准，无时间的照片设为目标日。',
              style: TextStyle(color: theme.textSecondary),
            ),
          TextField(
            enabled: !saving,
            style: TextStyle(color: theme.textPrimary),
            decoration: InputDecoration(
              hintText: '搜索离线城市',
              hintStyle: TextStyle(color: theme.textSecondary),
            ),
            onChanged: (value) => setState(() {
              query = value.trim();
              city = null;
            }),
          ),
          if (city != null)
            Text(city!.displayLabel, style: TextStyle(color: theme.textPrimary))
          else if (query.isNotEmpty && matches.isEmpty)
            Text('未找到城市', style: TextStyle(color: theme.textSecondary))
          else if (matches.isNotEmpty)
            SizedBox(
              height: 144,
              child: ListView.builder(
                primary: false,
                itemCount: matches.length,
                itemBuilder: (_, index) => TextButton(
                  style: textButtonStyle,
                  onPressed: saving
                      ? null
                      : () {
                          FocusScope.of(context).unfocus();
                          setState(() => city = matches[index]);
                        },
                  child: Text(matches[index].displayLabel),
                ),
              ),
            ),
          if (failed)
            Text('保存失败，请重试', style: TextStyle(color: theme.textPrimary)),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            children: [
              TextButton(
                style: textButtonStyle,
                onPressed: saving
                    ? null
                    : () => save(const PhotoDateCityEdit.restore()),
                child: const Text('恢复原始日期与位置'),
              ),
              FilledButton(
                style: filledButtonStyle,
                onPressed: saving || (day == null && city == null)
                    ? null
                    : () => save(
                        PhotoDateCityEdit(day: day, shift: shift, city: city),
                      ),
                child: Text(saving ? '保存中…' : '保存'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
