import 'package:material_ui/material_ui.dart';

import '../../services/sync/couple_library_bridge.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_motion.dart';
import '../glass_toast.dart';

/// Keep the action within the original shared-album header.
class AlbumCacheStar extends StatelessWidget {
  const AlbumCacheStar({
    super.key,
    required this.bridge,
    required this.albumId,
    required this.theme,
  });

  final CoupleLibraryBridge bridge;
  final String albumId;
  final AdaptivePhotoTheme theme;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: bridge.cachePolicyRevision,
    builder: (context, _, _) {
      final pinned = bridge.isResident(albumId);
      String label(int n) => n == 0 ? '不限' : '$n GB';
      void toggle() {
        bridge.setCachePolicy(albumId, resident: !pinned);
        GlassToast.show(
          context,
          pinned ? '已取消本机常驻' : '本机常驻原图与实况 · 长按星标可调整普通缓存上限',
          theme: theme,
        );
      }

      void changeBudget() {
        const next = {0: 1, 1: 3, 3: 5, 5: 0};
        bridge.setCachePolicy(albumId, budget: next[bridge.budgetGiB]);
        GlassToast.show(
          context,
          '普通共享缓存上限 · ${label(bridge.budgetGiB)}',
          theme: theme,
        );
      }

      return Semantics(
        label: '本机常驻原图与实况',
        hint: '长按切换普通共享缓存上限，当前${label(bridge.budgetGiB)}',
        toggled: pinned,
        button: true,
        child: GestureDetector(
          key: const Key('shared_album_cache_star'),
          behavior: HitTestBehavior.opaque,
          onTap: toggle,
          onLongPress: changeBudget,
          child: SizedBox(
            width: 40,
            height: 22,
            child: AnimatedSwitcher(
              duration: AppMotion.reduceMotionOf(context)
                  ? Duration.zero
                  : AppMotion.quickSwitch,
              child: Icon(
                pinned ? Icons.star_rounded : Icons.star_border_rounded,
                key: ValueKey(pinned),
                size: 21,
                color: pinned ? theme.accent : theme.textSecondary,
              ),
            ),
          ),
        ),
      );
    },
  );
}
