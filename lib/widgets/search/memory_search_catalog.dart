part of '../memory_search_sheet.dart';

extension _SearchCatalog on _MemorySearchSheetBodyState {
  Widget _buildQuickFacetsStrip(
    AdaptivePhotoTheme theme,
    bool reduceMotion, {
    required bool isWide,
    required bool isCompactPhone,
  }) {
    final duration = reduceMotion ? Duration.zero : AppMotion.quickSwitch;
    final selectedCity = _filter.normalizedCity;
    final cities = _cachedCities;

    Widget buildChip({
      required Key chipKey,
      required IconData icon,
      required String label,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Semantics(
        button: true,
        selected: selected,
        label: label,
        child: SpringPressable(
          key: chipKey,
          onTap: onTap,
          borderRadius: 999,
          rippleColor: theme.accent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Center(
              widthFactor: 1.0,
              heightFactor: 1.0,
              child: AnimatedContainer(
                duration: duration,
                curve: AppMotion.switchCurve,
                padding: EdgeInsets.symmetric(
                  horizontal: isCompactPhone ? 10 : 12,
                  vertical: 6.5,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: selected
                      ? theme.controlActiveBg
                      : (isWide
                            ? theme.pack.glassFillElevated
                            : theme.surfaceSecondary),
                  border: Border.all(
                    color: selected ? theme.accent : theme.cardBorderColor,
                    width: selected ? 1.0 : theme.cardBorderWidth,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(
                      icon,
                      size: 14,
                      color: selected
                          ? theme.controlActiveFg
                          : theme.textSecondary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      style: ThemeTypography.metaStyle(
                        fontSize: isCompactPhone ? 11.5 : 12.2,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected
                            ? theme.controlActiveFg
                            : theme.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final chips = <Widget>[
      buildChip(
        chipKey: const Key('search_facet_whisper_chip'),
        icon: Icons.chat_bubble_outline_rounded,
        label: '有悄悄话',
        selected: _filter.onlyWithWhisper,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyWithWhisper: !_filter.onlyWithWhisper),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_voice_chip'),
        icon: Icons.graphic_eq_rounded,
        label: '有留声',
        selected: _filter.onlyWithVoice,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyWithVoice: !_filter.onlyWithVoice),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_my_favorites_chip'),
        icon: Icons.favorite_rounded,
        label: '我喜欢的',
        selected: _favoriteScope == V124HeartFilterScope.myFavorites,
        onTap: () => _toggleFavoriteScope(V124HeartFilterScope.myFavorites),
      ),
      buildChip(
        chipKey: const Key('search_facet_mutual_heart_chip'),
        icon: Icons.favorite_outline_rounded,
        label: '我们都喜欢',
        selected:
            _favoriteScope == V124HeartFilterScope.mutualFavorites ||
            _filter.onlyMutualHeart,
        onTap: () => _toggleFavoriteScope(V124HeartFilterScope.mutualFavorites),
      ),
      buildChip(
        chipKey: const Key('search_facet_motion_chip'),
        icon: Icons.motion_photos_on_outlined,
        label: '实况',
        selected: _filter.onlyMotion,
        onTap: () => _updateFacetFilter(
          _filter.copyWith(onlyMotion: !_filter.onlyMotion),
        ),
      ),
      buildChip(
        chipKey: const Key('search_facet_city_chip'),
        icon: Icons.location_on_outlined,
        label: selectedCity != null ? '城市 · $selectedCity' : '城市',
        selected: selectedCity != null || _cityPickerExpanded,
        onTap: () {
          V3HapticsBridge.trigger('light_tap');
          if (selectedCity != null && !_cityPickerExpanded) {
            _applyState(() => _cityPickerExpanded = true);
          } else if (cities.isNotEmpty) {
            _applyState(() => _cityPickerExpanded = !_cityPickerExpanded);
          } else if (selectedCity != null) {
            _updateFacetFilter(_filter.copyWith(clearCity: true));
          }
        },
      ),
      for (final tag in {for (final entry in _cachedPublicEntries) ...entry.photo.customTags})
        buildChip(chipKey: ValueKey('custom_tag_$tag'), icon: Icons.label_outline,
          label: tag, selected: _query == tag, onTap: () => _applyTag(tag)),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SingleChildScrollView(
          key: const Key('search_quick_facets_bar'),
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: <Widget>[
              for (var i = 0; i < chips.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(width: 7),
                chips[i],
              ],
            ],
          ),
        ),
        if (_cityPickerExpanded) ...<Widget>[
          const SizedBox(height: 6),
          if (cities.isEmpty)
            Text(
              '暂无已解析的城市坐标，可在看图页为照片补充地点',
              style: ThemeTypography.editorialCaptionStyle(
                color: theme.textSecondary,
                fontSize: 11.5,
              ),
            )
          else
            SingleChildScrollView(
              key: const Key('search_facet_city_picker_row'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: <Widget>[
                  if (selectedCity != null) ...<Widget>[
                    SpringPressable(
                      key: const Key('search_facet_city_clear_btn'),
                      onTap: () {
                        _applyState(() => _cityPickerExpanded = false);
                        _updateFacetFilter(_filter.copyWith(clearCity: true));
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: theme.surfaceSecondary,
                              border: Border.all(
                                color: theme.cardBorderColor,
                                width: theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              '全部城市',
                              style: ThemeTypography.metaStyle(
                                fontSize: 11.8,
                                color: theme.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  for (var i = 0; i < cities.length; i++) ...<Widget>[
                    if (i > 0) const SizedBox(width: 6),
                    SpringPressable(
                      key: ValueKey<String>(
                        'search_facet_city_option_${cities[i].city}',
                      ),
                      onTap: () {
                        final cityName = cities[i].city;
                        final isSame = selectedCity == cityName;
                        _applyState(() => _cityPickerExpanded = false);
                        _updateFacetFilter(
                          isSame
                              ? _filter.copyWith(clearCity: true)
                              : _filter.copyWith(city: cityName),
                        );
                      },
                      borderRadius: 999,
                      rippleColor: theme.accent,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 44),
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: selectedCity == cities[i].city
                                  ? theme.accent.withValues(alpha: 0.16)
                                  : theme.surfaceSecondary.withValues(
                                      alpha: 0.72,
                                    ),
                              border: Border.all(
                                color: selectedCity == cities[i].city
                                    ? theme.accent
                                    : theme.cardBorderColor,
                                width: selectedCity == cities[i].city
                                    ? 1.0
                                    : theme.cardBorderWidth,
                              ),
                            ),
                            child: Text(
                              '${cities[i].city} (${cities[i].count})',
                              style: ThemeTypography.metaStyle(
                                fontSize: 11.8,
                                fontWeight: selectedCity == cities[i].city
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: selectedCity == cities[i].city
                                    ? theme.accent
                                    : theme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildColorToneStrip(
    AdaptivePhotoTheme theme,
    bool reduceMotion, {
    required bool isWide,
    required bool isCompactPhone,
  }) {
    final duration = reduceMotion ? Duration.zero : AppMotion.quickSwitch;
    final selectedTone = _filter.colorTone;
    final selectedCount = selectedTone == null
        ? 0
        : (_cachedColorToneCounts[selectedTone] ?? 0);
    final double dotTargetSize = isWide ? 36.0 : 34.0;

    final Widget dotsRow = Row(
      key: const Key('search_color_tone_strip'),
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        for (final tone in PhotoColorTone.values)
          _buildColorToneDot(
            tone: tone,
            selected: selectedTone == tone,
            theme: theme,
            duration: duration,
            targetSize: dotTargetSize,
          ),
      ],
    );

    final Widget headerRow = Row(
      children: <Widget>[
        Text(
          isWide ? '按主色调寻影' : '色调',
          style: ThemeTypography.editorialCaptionStyle(
            color: theme.textSecondary,
            fontSize: isCompactPhone ? 11.2 : 12.0,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            child: (selectedTone != null || isWide)
                ? Text(
                    selectedTone != null
                        ? '${selectedTone.label} · $selectedCount 帧'
                        : '7 色莫兰迪',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: ThemeTypography.monoMetaStyle(
                      color: selectedTone != null
                          ? theme.accent
                          : theme.textSecondary.withValues(alpha: 0.72),
                      fontSize: isCompactPhone ? 10.6 : 11.2,
                      fontWeight: selectedTone != null
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isWide ? 2 : 0,
        vertical: isCompactPhone ? 2 : 4,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          headerRow,
          SizedBox(height: isCompactPhone ? 4 : 6),
          if (isWide)
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: dotsRow,
              ),
            )
          else
            dotsRow,
        ],
      ),
    );
  }

  Widget _buildColorToneDot({
    required PhotoColorTone tone,
    required bool selected,
    required AdaptivePhotoTheme theme,
    required Duration duration,
    required double targetSize,
  }) {
    final isLightSwatch = tone == PhotoColorTone.snowWhite;
    return Semantics(
      button: true,
      selected: selected,
      label: '按色调筛选：${tone.label}',
      child: GestureDetector(
        key: ValueKey<String>('search_color_tone_${tone.storageKey}'),
        behavior: HitTestBehavior.opaque,
        onTap: () => _toggleColorTone(tone),
        child: Tooltip(
          message: tone.label,
          child: SizedBox(
            width: targetSize,
            height: targetSize,
            child: Center(
              child: AnimatedContainer(
                duration: duration,
                curve: AppMotion.switchCurve,
                width: selected ? 26 : 22,
                height: selected ? 26 : 22,
                padding: EdgeInsets.all(selected ? 2.4 : 0),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected
                        ? theme.accent
                        : (isLightSwatch
                              ? theme.cardBorderColor
                              : Colors.transparent),
                    width: selected ? 1.5 : 0.7,
                  ),
                ),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: tone.swatchColor,
                    border: Border.all(
                      color: theme.textPrimary.withValues(
                        alpha: isLightSwatch ? 0.18 : 0.10,
                      ),
                      width: 0.5,
                    ),
                  ),
                  child: selected
                      ? Icon(
                          Icons.check_rounded,
                          size: 12.5,
                          color: isLightSwatch
                              ? (theme.isLight
                                    ? theme.textPrimary
                                    : theme.pack.opticalShadowInk)
                              : Colors.white,
                        )
                      : null,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyQueryCatalog({
    required AdaptivePhotoTheme theme,
    required double dpr,
    required int totalClusterCards,
    required bool hasMotionCard,
    required List<LibraryPhotoEntry> motionEntries,
    required List<({VisionCategory category, List<LibraryPhotoEntry> entries})>
    visionClusters,
    required List<String> quickTags,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (totalClusterCards > 0) ...<Widget>[
          Text(
            '按画面找回忆',
            key: const Key('search_vision_clusters_title'),
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 108,
            child: ListView.separated(
              key: const Key('search_vision_clusters_strip'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: totalClusterCards,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (context, index) {
                if (hasMotionCard && index == 0) {
                  final cover = motionEntries.first.photo;
                  return SpringPressable(
                    key: const Key('search_vision_cluster_motion'),
                    onTap: () {
                      V3HapticsBridge.trigger('light_tap');
                      final navigator = Navigator.of(context);
                      navigator.pop();
                      if (widget.onOpenMotionMoments != null) {
                        widget.onOpenMotionMoments!();
                      } else {
                        navigator.push<void>(
                          GalleryPageRoute<void>(
                            builder: (_) => MotionMomentsPage(
                              libraryStore: widget.libraryStore,
                              interactionStore: widget.interactionStore,
                              coupleSpaceStore: widget.coupleSpaceStore,
                            ),
                          ),
                        );
                      }
                    },
                    borderRadius: 16,
                    rippleColor: theme.accent,
                    child: _buildClusterCoverCard(
                      theme: theme,
                      cover: cover,
                      dpr: dpr,
                      title: '动态瞬间',
                      countLabel: '${motionEntries.length} 帧',
                      badge: 'LIVE',
                    ),
                  );
                }

                final item =
                    visionClusters[hasMotionCard ? index - 1 : index];
                final cover = item.entries.first.photo;
                return SpringPressable(
                  key: ValueKey<String>(
                    'search_vision_cluster_${item.category.storageKey}',
                  ),
                  onTap: () {
                    V3HapticsBridge.trigger('light_tap');
                    Navigator.of(context).pop();
                    openVisionClusterPage(
                      context,
                      theme: theme,
                      libraryStore: widget.libraryStore,
                      interactionStore: widget.interactionStore,
                      category: item.category,
                      coupleSpaceStore: widget.coupleSpaceStore,
                    );
                  },
                  borderRadius: 16,
                  rippleColor: theme.accent,
                  child: _buildClusterCoverCard(
                    theme: theme,
                    cover: cover,
                    dpr: dpr,
                    title: item.category.label,
                    countLabel: '${item.entries.length} 帧',
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 14),
        ],
        if (quickTags.isNotEmpty) ...<Widget>[
          Text(
            '常去的地方与主题',
            style: ThemeTypography.editorialCaptionStyle(
              color: theme.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: quickTags
                .map((tag) {
                  return SpringPressable(
                    onTap: () => _applyTag(tag),
                    borderRadius: 999,
                    rippleColor: theme.accent,
                    child: OpticalSurfaceCard(
                      theme: theme,
                      borderRadius: 999,
                      compact: true,
                      suppressShadow: true,
                      borderWidth: 0.5,
                      color: theme.surfaceSecondary.withValues(
                        alpha: theme.isLight ? 0.56 : 0.48,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 6.5,
                      ),
                      child: Text(
                        tag,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: ThemeTypography.metaStyle(
                          color: theme.textPrimary,
                          fontSize: 12.2,
                        ),
                      ),
                    ),
                  );
                })
                .toList(growable: false),
          ),
        ],
      ],
    );
  }

  Widget _buildClusterCoverCard({
    required AdaptivePhotoTheme theme,
    required PhotoItem cover,
    required double dpr,
    required String title,
    required String countLabel,
    String? badge,
  }) {
    return clampResponsiveTextScale(
      context: context,
      maxScale: 1.25,
      child: Container(
        width: 96,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          color: theme.cardSurfaceBg,
          border: Border.all(
            color: theme.cardBorderColor,
            width: theme.cardBorderWidth,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Image(
              image: PhotoImageProviders.stillForTier(
                cover.assetPath,
                tier: PhotoDecodeTier.microGrid,
                logicalScreenWidth: 160,
                devicePixelRatio: dpr,
                isAnimated: cover.isAnimatedImage,
                sha256: cover.sha256,
              ),
              fit: BoxFit.cover,
              alignment: cover.smartAlignment,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) =>
                  ColoredBox(color: theme.surfaceSecondary),
            ),
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const <double>[0.38, 1.0],
                    colors: <Color>[
                      theme.pack.opticalShadowInk.withValues(alpha: 0.0),
                      theme.pack.opticalShadowInk.withValues(alpha: 0.62),
                    ],
                  ),
                ),
              ),
            ),
            if (badge != null)
              Positioned(
                top: 6,
                left: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5.5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    color: theme.pack.opticalShadowInk.withValues(alpha: 0.46),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.20),
                      width: 0.5,
                    ),
                  ),
                  child: Text(
                    badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: Colors.white,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 8,
              right: 8,
              bottom: 7,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.metaStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    countLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: ThemeTypography.monoMetaStyle(
                      color: Colors.white.withValues(alpha: 0.84),
                      fontSize: 10.2,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
