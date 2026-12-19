part of '../memory_search_sheet.dart';

typedef _Hit = ({LibraryPhotoEntry entry, String matchHint});

extension _SearchBatch on _MemorySearchSheetBodyState {
  void _submitQuery(String value) {
    _changeQuery(value, immediately: true);
    if (value.trim().isNotEmpty &&
        _mergeMatchedPhotos(value.trim()).isNotEmpty) {
      unawaited(RecentMemorySearches.submit(value));
    }
  }

  Widget _recentStrip() => ValueListenableBuilder(
    valueListenable: RecentMemorySearches.terms,
    builder: (context, recent, _) {
      // A removed note or now-hidden photo must not leave a visible suggestion.
      final terms = recent
          .where((term) => _mergeMatchedPhotos(term).isNotEmpty)
          .toList();
      if (terms.isEmpty) return const SizedBox.shrink();
      return Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final term in terms)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        label: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 160),
                          child: Text(
                            term,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        onPressed: () => _applyTag(term),
                      ),
                    ),
                ],
              ),
            ),
          ),
          TextButton(
            onPressed: RecentMemorySearches.clear,
            child: const Text('× 清空'),
          ),
        ],
      );
    },
  );

  void _toggle(String id) {
    if (_batchBusy) return;
    FocusScope.of(context).unfocus();
    _applyState(() {
      if (!_selected.add(id)) _selected.remove(id);
    });
  }

  void _tapResult(List<_Hit> hits, int index) {
    if (_selected.isNotEmpty) return _toggle(hits[index].entry.photo.id);
    Navigator.pop(context);
    widget.onOpenPhoto(
      hits.map((hit) => hit.entry).toList(growable: false),
      index,
    );
  }

  Widget _selectable(String id, Widget child) => Semantics(
    selected: _selected.contains(id),
    child: GestureDetector(
      key: ValueKey('search_result_$id'),
      behavior: HitTestBehavior.opaque,
      onLongPress: () => _toggle(id),
      child: Stack(
        children: [
          child,
          if (_selected.isNotEmpty)
            Positioned(
              top: 5,
              left: 5,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: widget.theme.cardSurfaceBg,
                  ),
                  child: Icon(
                    _selected.contains(id)
                        ? Icons.check_circle
                        : Icons.circle_outlined,
                    color: _selected.contains(id)
                        ? widget.theme.accent
                        : widget.theme.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );

  Widget _batchDock(List<_Hit> hits) {
    final theme = widget.theme;
    final visibleSelectedCount = hits
        .where((e) => _selected.contains(e.entry.photo.id))
        .length;
    final all = hits.isNotEmpty && visibleSelectedCount == hits.length;
    Widget action(String label, VoidCallback? onTap) => TextButton(
      onPressed: _batchBusy ? null : onTap,
      style: TextButton.styleFrom(
        foregroundColor: theme.accent,
        animationDuration: AppMotion.reduceMotionOf(context) ? Duration.zero : AppMotion.quickSwitch,
        minimumSize: const Size(44, 44),
      ),
      child: Text(label),
    );
    final controls = [
      action(
        all ? '取消全选' : '全选结果',
        () => _applyState(() {
          if (all) {
            _selected.clear();
          } else {
            _selected.addAll(hits.map((e) => e.entry.photo.id));
          }
        }),
      ),
      action('标签', () => _runBatch(_BatchAction.tags)),
      action('收入相册', () => _runBatch(_BatchAction.album)),
      action(
        '去拼图',
        visibleSelectedCount == 2 ? () => _runBatch(_BatchAction.collage) : null,
      ),
      action('系统分享', () => _runBatch(_BatchAction.share)),
    ];
    return OpticalSurfaceCard(
      theme: theme,
      borderRadius: 20,
      compact: true,
      color: theme.cardSurfaceBg,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            tooltip: '退出多选',
            onPressed: _batchBusy ? null : () => _applyState(_selected.clear),
            icon: Icon(Icons.close, color: theme.textPrimary),
          ),
          Text(
            '$visibleSelectedCount 张',
            style: TextStyle(color: theme.textPrimary),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: LayoutBuilder(
              builder: (context, bounds) {
                final minWidth =
                    28 + 4 * MediaQuery.textScalerOf(context).scale(14);
                if (bounds.maxWidth >= 4 * minWidth) {
                  return Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: controls,
                  );
                }
                if (bounds.maxWidth < 2 * minWidth ||
                    MediaQuery.sizeOf(context).height < 540) {
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(children: controls),
                  );
                }
                return Wrap(
                  children: [
                    for (final control in controls)
                      SizedBox(width: bounds.maxWidth / 2, child: control),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _runBatch(_BatchAction action) async {
    if (_batchBusy || _selected.isEmpty) return;
    final store = widget.libraryStore;
    final theme = widget.theme;
    final ids = Set.of(_selected);
    _applyState(() => _batchBusy = true);
    try {
      final target = action == _BatchAction.album
          ? await showMovePhotosSheet(
              context,
              libraryStore: store,
              theme: theme,
            )
          : null;
      if (!mounted || (target == null && action == _BatchAction.album)) return;
      final entries = _mergeMatchedPhotos(_query.trim())
          .map((hit) => hit.entry)
          .where((e) => ids.contains(e.photo.id))
          .toList();
      if (entries.length != ids.length ||
          !_selected.containsAll(ids) ||
          store.isStorageFrozen) {
        GlassToast.show(context, '照片或图库状态已变化，请重新选择', theme: theme);
        return;
      }
      switch (action) {
        case _BatchAction.tags:
          await editPhotoSelection(context, theme, store, entries.map((e) => e.photo).toList(), tags: true);
        case _BatchAction.collage:
          if (entries.length != 2) return;
          await openEditorialCollageStudioPage(
            context,
            theme: theme,
            libraryStore: store,
            initialEntries: entries,
          );
        case _BatchAction.album:
          if (target == null || store.albumById(target) == null) return;
          final groups = <String, List<String>>{};
          for (final entry in entries) {
            if (entry.album.albumId != target) {
              (groups[entry.album.albumId] ??= []).add(entry.photo.id);
            }
          }
          for (final group in groups.entries) {
            store.movePhotos(
              fromAlbumId: group.key,
              toAlbumId: target,
              photoIds: group.value,
            );
          }
          await store.flushChanges();
          if (!mounted) return;
          _applyState(_selected.clear);
          GlassToast.show(
            context,
            groups.isEmpty ? '所选照片已在该相册' : '已移入相册',
            theme: theme,
          );
        case _BatchAction.share:
          final paths = entries.map((e) => e.photo.assetPath).toSet();
          if (paths.length > 50) {
            GlassToast.show(context, '系统分享一次最多 50 张，请分批选择', theme: theme);
            return;
          }
          if (entries.any((e) => !e.photo.isLocalFile)) {
            GlassToast.show(context, '包含无法直接分享的照片，请只选择本机原图', theme: theme);
            return;
          }
          final snapshots = [
            for (final entry in entries)
              PhotoShareSnapshot(entry, store, widget.coupleSpaceStore),
          ];
          final orderedPaths = paths.toList(growable: false);
          final motionCount = entries.where((e) => e.photo.isLivePhoto).length;
          final privacy = await choosePrivatePhotoShare(
            context,
            filePaths: orderedPaths,
            motionCount: motionCount,
            canPublish: () =>
                mounted &&
                _selected.containsAll(ids) &&
                snapshots.every((s) => s.stillAllowed),
          );
          if (!mounted || privacy == null) return;
          if (snapshots.any((snapshot) => !snapshot.stillAllowed) ||
              !_selected.containsAll(ids)) {
            GlassToast.show(context, '照片状态已变化，请重新选择', theme: theme);
            return;
          }
          final result = await MediaImportService.instance.shareFiles(
            orderedPaths,
            privacy: privacy,
            canPublish: () => mounted && _selected.containsAll(ids) && snapshots.every((s) => s.stillAllowed),
          );
          if (mounted && !result.ok) {
            GlassToast.show(context, privacy ? '隐私分享失败，请确认照片仍可访问且为支持的 JPEG 或 PNG' : '未能打开系统分享', theme: theme);
          }
      }
    } catch (_) {
      if (mounted) GlassToast.show(context, '操作未完成，请重试', theme: theme);
    } finally {
      if (mounted) _applyState(() => _batchBusy = false);
    }
  }
}

enum _BatchAction { tags, album, collage, share }
