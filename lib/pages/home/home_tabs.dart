part of '../home_shell_page.dart';

/// 独立持有一份 [PageController] 与分类导航作用域的「相册」Tab 内容视图，
/// 避免 260ms `AnimatedSwitcher` 淡入淡出重叠期内出现重复 Key 或双 PageView 抢占同一控制器。
class _HomeAlbumsTabView extends StatefulWidget {
  const _HomeAlbumsTabView({
    required this.tabs,
    required this.selectedCategory,
    required this.selectedCategoryListenable,
    required this.categoryPageValue,
    required this.theme,
    required this.atmosphere,
    required this.coupleListenable,
    required this.coupleLabelBuilder,
    required this.isCouplePairedBuilder,
    required this.togetherDays,
    required this.albumCount,
    required this.totalPhotoCount,
    this.compactLandscape = false,
    this.couplePresenceHeaderSlotBuilder,
    required this.onSearchTap,
    required this.onAtmosphereTap,
    required this.onSettingsTap,
    this.onVaultSecretTrigger,
    this.onHeaderTap,
    this.statusBanner,
    required this.onCoupleProfileTap,
    required this.onSelectCategory,
    required this.onLongPressCategory,
    required this.onAddCategoryTap,
    required this.onPageCategoryChanged,
    required this.pageBuilder,
  });

  final List<String> tabs;
  final String selectedCategory;
  final ValueListenable<String> selectedCategoryListenable;
  final ValueNotifier<double> categoryPageValue;
  final AdaptivePhotoTheme theme;
  final ThemeAtmosphere atmosphere;
  final Listenable coupleListenable;
  final String Function() coupleLabelBuilder;
  final bool Function() isCouplePairedBuilder;
  final int? togetherDays;
  final int albumCount;
  final int totalPhotoCount;
  final bool compactLandscape;
  final Widget? Function()? couplePresenceHeaderSlotBuilder;
  final VoidCallback onSearchTap;
  final VoidCallback onAtmosphereTap;
  final VoidCallback onSettingsTap;
  final VoidCallback? onVaultSecretTrigger;
  final VoidCallback? onHeaderTap;
  final Widget? statusBanner;
  final VoidCallback onCoupleProfileTap;
  final ValueChanged<String> onSelectCategory;
  final ValueChanged<String> onLongPressCategory;
  final VoidCallback onAddCategoryTap;
  final ValueChanged<String> onPageCategoryChanged;
  final Widget Function(
    BuildContext context,
    String category,
    ValueListenable<String> settledCategory,
  ) pageBuilder;

  @override
  State<_HomeAlbumsTabView> createState() => _HomeAlbumsTabViewState();
}

class _HomeAlbumsTabViewState extends State<_HomeAlbumsTabView> {
  late final PageController _pageCtrl;
  late final ValueNotifier<String> _settledCategory;
  int? _programmaticTargetPage;
  int _programmaticEpoch = 0;
  bool _isUserDragging = false;

  @override
  void initState() {
    super.initState();
    final initial = widget.tabs
        .indexOf(widget.selectedCategory)
        .clamp(0, widget.tabs.isEmpty ? 0 : widget.tabs.length - 1);
    widget.categoryPageValue.value = initial.toDouble();
    _settledCategory = ValueNotifier(widget.selectedCategory);
    _pageCtrl = PageController(initialPage: initial);
    _pageCtrl.addListener(_onPageScroll);
  }

  @override
  void didUpdateWidget(covariant _HomeAlbumsTabView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final tabsChanged = !listEquals(oldWidget.tabs, widget.tabs);
    final categoryChanged =
        oldWidget.selectedCategory != widget.selectedCategory;
    // A swipe updates the notifier without rebuilding this widget. The old
    // widget may still name the tab the user now wants to return to.
    final expectedIdx = widget.tabs.indexOf(widget.selectedCategory);
    if (!tabsChanged && !categoryChanged) {
      if (_isUserDragging ||
          !_pageCtrl.hasClients ||
          !_pageCtrl.position.haveDimensions ||
          _pageCtrl.page?.round() == expectedIdx) {
        return;
      }
    }
    if (expectedIdx < 0) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pageCtrl.hasClients) return;
      final currentPage = _pageCtrl.position.haveDimensions
          ? (_pageCtrl.page ?? expectedIdx.toDouble()).round()
          : -1;

      if (tabsChanged || AppMotion.reduceMotionOf(context)) {
        _programmaticTargetPage = null;
        _programmaticEpoch += 1;
        final double currentPos = _pageCtrl.position.haveDimensions
            ? (_pageCtrl.page ?? -1.0)
            : -1.0;
        if ((currentPos - expectedIdx).abs() > 0.01) {
          _pageCtrl.jumpToPage(expectedIdx);
        }
        widget.categoryPageValue.value = expectedIdx.toDouble();
        _settledCategory.value = widget.selectedCategory;
      } else if (currentPage == expectedIdx) {
        _programmaticTargetPage = null;
        _programmaticEpoch += 1;
        widget.categoryPageValue.value = expectedIdx.toDouble();
      } else {
        final int epoch = ++_programmaticEpoch;
        _programmaticTargetPage = expectedIdx;
        _pageCtrl
            .animateToPage(
              expectedIdx,
              duration: const Duration(milliseconds: 340),
              curve: Curves.easeOutCubic,
            )
            .whenComplete(() {
              if (mounted && _programmaticEpoch == epoch) {
                _programmaticTargetPage = null;
              }
            });
      }
    });
  }

  @override
  void dispose() {
    _programmaticTargetPage = null;
    _programmaticEpoch += 1;
    _settledCategory.dispose();
    _pageCtrl
      ..removeListener(_onPageScroll)
      ..dispose();
    super.dispose();
  }

  void _onPageScroll() {
    if (!_pageCtrl.hasClients || !mounted) return;
    final page = _pageCtrl.page;
    if (page == null) return;
    if (page == page.roundToDouble() ||
        (page - widget.categoryPageValue.value).abs() > 0.002) {
      widget.categoryPageValue.value = page;
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = AppMotion.reduceMotionOf(context);
    return Column(
      key: const ValueKey<String>('home_albums_tab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        RepaintBoundary(
          child: AnimatedBuilder(
            animation: widget.coupleListenable,
            builder: (context, _) => HomeMagazineHeader(
              theme: widget.theme,
              atmosphere: widget.atmosphere,
              coupleLabel: widget.coupleLabelBuilder(),
              isCouplePaired: widget.isCouplePairedBuilder(),
              togetherDays: widget.togetherDays,
              albumCount: widget.albumCount,
              totalPhotoCount: widget.totalPhotoCount,
              compactLandscape: widget.compactLandscape,
              couplePresenceSlot: widget.couplePresenceHeaderSlotBuilder?.call(),
              onSearchTap: widget.onSearchTap,
              onAtmosphereTap: widget.onAtmosphereTap,
              onSettingsTap: widget.onSettingsTap,
              onVaultSecretTrigger: widget.onVaultSecretTrigger,
              onHeaderTap: widget.onHeaderTap,
              onCoupleProfileTap: widget.onCoupleProfileTap,
            ),
          ),
        ),
        if (widget.statusBanner != null) widget.statusBanner!,
        RepaintBoundary(
          child: HomeCategoryTabBar(
            tabs: widget.tabs,
            categoryPageValue: widget.categoryPageValue,
            selectedCategory: widget.selectedCategory,
            selectedCategoryListenable: widget.selectedCategoryListenable,
            theme: widget.theme,
            onSelectCategory: widget.onSelectCategory,
            onLongPressCategory: widget.onLongPressCategory,
            onAddCategoryTap: widget.onAddCategoryTap,
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (notification.depth != 0) return false;
              if (notification is ScrollStartNotification &&
                  notification.dragDetails != null) {
                _isUserDragging = true;
                if (_programmaticTargetPage != null) {
                  _programmaticTargetPage = null;
                  _programmaticEpoch += 1;
                }
              } else if (notification is ScrollEndNotification) {
                _isUserDragging = false;
                if (_programmaticTargetPage == null &&
                    _pageCtrl.hasClients &&
                    _pageCtrl.position.haveDimensions &&
                    widget.tabs.isNotEmpty) {
                  final int settledIdx = (_pageCtrl.page ?? 0.0)
                      .round()
                      .clamp(0, widget.tabs.length - 1);
                  final String settledCat = widget.tabs[settledIdx];
                  // A second pointer can interrupt the ballistic scroll mid-page.
                  if (((_pageCtrl.page ?? 0) - settledIdx).abs() > 0.0001) {
                    return false;
                  }
                  widget.categoryPageValue.value = settledIdx.toDouble();
                  _settledCategory.value = settledCat;
                  if (widget.selectedCategoryListenable.value != settledCat) {
                    widget.onPageCategoryChanged(settledCat);
                  }
                }
              }
              return false;
            },
            child: HomePageWindow(
              controller: _pageCtrl,
              physics: HomePagingPhysics(albumGlide: !reduceMotion),
              itemCount: widget.tabs.length,
              onPageChanged: (idx) {
                if (idx < 0 || idx >= widget.tabs.length) return;
                if (_programmaticTargetPage != null) {
                  if (idx != _programmaticTargetPage) {
                    return;
                  }
                  _programmaticTargetPage = null;
                }
                // 手势横滑途中绝不触发整壳 setState，交由 ScrollEndNotification 落定后再提交状态。
                if (_isUserDragging) return;
                final cat = widget.tabs[idx];
                if (widget.selectedCategoryListenable.value != cat) {
                  widget.onPageCategoryChanged(cat);
                }
              },
              itemBuilder: (context, index) {
                final category = widget.tabs[index];
                final content = RepaintBoundary(
                  key: ValueKey<String>('cat_page_$category'),
                  child: widget.pageBuilder(context, category, _settledCategory),
                );
                // Keep the photo subtree stable while the compositor moves it.
                return AnimatedBuilder(
                  animation: _pageCtrl,
                  child: content,
                  builder: (context, child) {
                    final page = _pageCtrl.positions.length == 1 &&
                            _pageCtrl.position.haveDimensions
                        ? _pageCtrl.page
                        : null;
                    final current = page ?? widget.categoryPageValue.value;
                    // Keep the same subtree when accessibility settings change.
                    final delta = reduceMotion
                        ? 0.0
                        : (index - current).clamp(-1.0, 1.0);
                    return Transform.translate(
                      offset: Offset(-delta * 12, 0),
                      child: Transform.scale(
                        scale: 1 - 0.032 * delta.abs(),
                        child: child,
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

/// O(1) 懒查找缩略图 Provider 映射：
/// - 打开看图器瞬间不再 O(N) 遍历全库构造所有 `ImageProvider`；
/// - 优先精准返回被点击源卡片当前正在显示的 `seedProvider`（确保 100% 命中 `ImageCache`）；
/// - 仅当看图器滑动到其他照片请求占位图时才按 `photoId` 懒创建并缓存在本次会话中。
class _LazyPhotoThumbProviderMap extends MapBase<String, ImageProvider> {
  _LazyPhotoThumbProviderMap({
    required List<LibraryPhotoEntry> entries,
    required String seedPhotoId,
    required ImageProvider seedProvider,
    required ImageProvider Function(PhotoItem photo) resolveFallback,
  }) : this._internal(
         entries,
         seedPhotoId,
         seedProvider,
         resolveFallback,
       );

  _LazyPhotoThumbProviderMap._internal(
    this._entries,
    String seedPhotoId,
    ImageProvider seedProvider,
    this._resolveFallback,
  ) {
    _cache[seedPhotoId] = seedProvider;
  }

  final List<LibraryPhotoEntry> _entries;
  final ImageProvider Function(PhotoItem photo) _resolveFallback;
  final Map<String, ImageProvider> _cache = <String, ImageProvider>{};
  Map<String, PhotoItem>? _photoIndex;

  Map<String, PhotoItem> _ensurePhotoIndex() {
    final existing = _photoIndex;
    if (existing != null) return existing;
    final map = <String, PhotoItem>{};
    for (final entry in _entries) {
      map[entry.photo.id] = entry.photo;
    }
    _photoIndex = map;
    return map;
  }

  @override
  ImageProvider? operator [](Object? key) {
    if (key is! String) return null;
    final cached = _cache[key];
    if (cached != null) return cached;
    final photo = _ensurePhotoIndex()[key];
    if (photo == null) return null;
    final created = _resolveFallback(photo);
    _cache[key] = created;
    return created;
  }

  @override
  void operator []=(String key, ImageProvider value) {
    _cache[key] = value;
  }

  @override
  void clear() {
    _cache.clear();
  }

  @override
  Iterable<String> get keys => _cache.keys;

  @override
  ImageProvider? remove(Object? key) => _cache.remove(key);
}
