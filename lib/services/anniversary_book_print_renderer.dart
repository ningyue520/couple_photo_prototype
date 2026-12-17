import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import '../data/love_bucket_list_catalog.dart';
import '../models/couple_space_model.dart';
import '../models/milestone_model.dart';
import '../theme/theme_typography.dart';
import '../utils/image_providers.dart';
import '../widgets/postcard_voice_waveform_stamp.dart';
import 'album_library_store.dart';
import 'guest_showcase_lock_controller.dart';
import 'memory_interaction_store.dart';
import 'media_import_service.dart';
import 'milestone_timeline_service.dart';
import 'postcard_batch_print_renderer.dart';
import 'rituals_store.dart';
import 'sync/couple_space_store.dart';
import 'sync/media_reference_guard.dart';

typedef BookSpread = ({
  LibraryPhotoEntry? entry,
  String section,
  String story,
  String title,
  String date,
  bool voice,
});

/// One immutable selection per preview. A changed library invalidates the
/// selection instead of silently publishing a different set of memories.
class AnniversaryBook {
  AnniversaryBook._(
    this.pages,
    this.missing,
    this._current,
    this._interactions,
    this._couple,
  );

  final List<BookSpread> pages;
  final int missing;
  final bool Function() _current;
  final MemoryInteractionStore _interactions;
  final CoupleSpaceStore? _couple;

  static AnniversaryBook select({
    required AlbumLibraryStore library,
    required MemoryInteractionStore interactions,
    RitualsStore? rituals,
    CoupleSpaceStore? couple,
    int? year,
    bool includeNotes = false,
  }) {
    var revision = library.libraryRevision;
    final interactionRevision = interactions.interactionRevision;
    final state = rituals?.state;
    final syncRevision = couple?.mergeEngine.stateRevision;
    final albumLabel = library.coupleLabel;
    final anniversary = library.anniversaryDate;
    final hidden = rituals?.widgetHiddenPhotoIds ?? const <String>{};
    final blockedPaths = <String>{
      for (final item in library.trashItems)
        for (final photo in item.allPhotos) photo.assetPath,
      if (rituals != null)
        for (final capsule in rituals.sealedTimeCapsules)
          ...capsule.attachedPhotoPaths,
    };
    final trashed = {
      for (final item in library.trashItems)
        for (final photo in item.allPhotos) photo.id,
    };
    bool safe(String path) =>
        LibraryQuerySelector.isPublicSafeAssetPath(path) &&
        !MilestoneTimelineService.isForbiddenPrivatePath(path) &&
        !blockedPaths.contains(path) &&
        !library.isPhotoPathDeletedOrPending(path);

    bool allowed(LibraryPhotoEntry entry, Set<String> exclusions) {
      final p = entry.photo;
      if (p.id.isEmpty ||
          exclusions.contains(p.id) ||
          trashed.contains(p.id) ||
          !safe(p.assetPath)) {
        return false;
      }
      final engine = couple?.mergeEngine;
      if (engine == null) return true;
      final id = engine.resolveCanonicalPhotoId(p.id);
      final rec = engine.photos[id];
      if (exclusions.contains(id) ||
          engine.albumForMedia(entry.album.albumId)?.isSealedSurprise == true) {
        return false;
      }
      return rec == null ||
          (!rec.isTrashed &&
              rec.layer != SpaceIsolationLayer.surpriseDraft &&
              !rec.hiddenByMemberIds.contains(couple!.myMemberId) &&
              engine.albumForMedia(rec.albumId)?.isSealedSurprise != true);
    }

    String? original(LibraryPhotoEntry e) {
      final raw = e.photo.assetPath;
      final key = PhotoImageProviders.extractSyncBlobKey(raw);
      if (key != null && !PhotoImageProviders.hasCachedSyncBlobOriginal(key)) {
        return null;
      }
      final path = PhotoImageProviders.resolveEffectivePath(
        raw,
        preferOriginal: true,
      );
      return path.startsWith(PhotoImageProviders.syncBlobScheme) || !safe(path)
          ? null
          : path;
    }

    final stories =
        <String, List<({String? album, String? path, BookSpread page})>>{};
    final textPages = <BookSpread>[];
    final bucket = rituals?.bucketList;
    if (bucket != null) {
      for (final record in bucket.completions.values) {
        final day = record.effectiveDayKey;
        if (year != null && day?.startsWith('$year') != true) continue;
        final item = LoveBucketCatalog.findItem(bucket, record.itemId);
        if (item == null) continue;
        final page = (
          entry: null,
          section: '恋爱百事志',
          title: item.title,
          date: day ?? '',
          voice: false,
          story: includeNotes ? record.note.trim() : '',
        );
        if (!record.hasPhotoReference) {
          if (record.albumId == null) textPages.add(page);
          continue;
        }
        final id = record.photoId;
        if (id == null) continue;
        (stories[id] ??= []).add((
          album: record.albumId,
          path: record.photoPathSnapshot,
          page: page,
        ));
      }
    }
    Iterable<BookSpread> linkedStories(LibraryPhotoEntry entry) sync* {
      final matches = stories[entry.photo.id];
      if (matches == null) return;
      for (final item in matches) {
        if ((item.album == null || item.album == entry.album.albumId) &&
            (item.path == null || item.path == entry.photo.assetPath)) {
          yield item.page;
        }
      }
    }

    final milestones = <String, String>{};
    for (final node in MilestoneTimelineService.build(
      libraryStore: library,
      interactionStore: interactions,
      ritualsStore: rituals,
    )) {
      if (year != null && node.year != year) continue;
      final id = node.photoEntry?.photo.id;
      if (id != null) {
        milestones[id] = node.title;
      } else if (node.kind == MilestoneKind.togetherDaysMilestone ||
          node.kind == MilestoneKind.anniversaryMoment) {
        textPages.add((
          entry: null,
          section: '我们的里程碑',
          title: node.title,
          date: node.dateLabel,
          story: '',
          voice: false,
        ));
      }
    }
    var missing = 0;
    var order = 0;
    final candidates =
        <({int score, int order, BookSpread page, String path})>[];
    final seen = <String>{};
    for (final entry in library.orderedPhotoEntries) {
      final p = entry.photo;
      final story = linkedStories(entry).firstOrNull;
      if (year != null &&
          story == null &&
          !milestones.containsKey(p.id) &&
          LibraryQuerySelector.resolveMemoryDate(p)?.year != year) {
        continue;
      }
      if (!allowed(entry, hidden) || !seen.add(p.id)) continue;
      final path = original(entry);
      if (path == null) {
        missing++;
        continue;
      }

      final milestone = milestones[p.id];
      final voice = interactions.voiceNoteFor(p.id) != null;
      final score =
          (story != null ? 500 : 0) +
          (voice ? 400 : 0) +
          (milestone != null ? 250 : 0) +
          (p.isCouplePhoto ? 200 : 0) +
          (p.initialHearts + interactions.extraHeartsFor(p.id))
              .clamp(0, 99)
              .toInt();
      // Retain only the book capacity, preferring newer photos for ties.
      if (candidates.length == 14 && score <= candidates.last.score) continue;
      final position = candidates.indexWhere((e) => score > e.score);
      candidates.insert(position < 0 ? candidates.length : position, (
        score: score,
        order: order++,
        path: path,
        page: (
          entry: entry,
          section: story != null
              ? '恋爱百事志'
              : milestone != null
              ? '我们的里程碑'
              : p.isCouplePhoto
              ? '我们的合照'
              : '时光拾影',
          title:
              story?.title ??
              milestone ??
              (p.caption.trim().isEmpty ? entry.album.title : p.caption),
          date: story?.date ?? p.dateLabel,
          story: story?.story ?? '',
          voice: voice,
        ),
      ));
      if (candidates.length > 14) candidates.removeLast();
    }
    textPages.sort((a, b) => b.date.compareTo(a.date));
    final chosen = candidates.take(14 - textPages.length.clamp(0, 4)).toList();
    final pages = <BookSpread>[];
    if (chosen.isNotEmpty || textPages.isNotEmpty) {
      final cover = chosen.firstOrNull?.page.entry;
      pages.add((
        entry: cover,
        section: year == null ? '周年纪念书' : '$year 年度纪念书',
        title: albumLabel,
        date: anniversary,
        story: '',
        voice: false,
      ));
      chosen.sort((a, b) => b.order.compareTo(a.order));
      for (final candidate in chosen) {
        final page = candidate.page;
        final stamp = PostcardVoiceStampResolver.resolveForEntry(
          entry: page.entry!,
          interactionStore: interactions,
          coupleSpaceStore: couple,
        );
        pages.add((
          entry: page.entry,
          title: page.title,
          section: page.section,
          date: page.date,
          story: page.story,
          voice: stamp != null,
        ));
        final other = linkedStories(page.entry!);
        if (other.isNotEmpty) {
          for (final extra in other.skip(1)) {
            textPages.add((
              entry: page.entry,
              title: extra.title,
              section: extra.section,
              date: extra.date,
              story: extra.story,
              voice: false,
            ));
          }
        }
      }
      pages.addAll(textPages.take(15 - pages.length));
      if (pages.length == 2) {
        pages.add((
          entry: cover,
          section: '相遇的日子',
          title: cover?.album.title ?? albumLabel,
          date: cover?.photo.dateLabel ?? pages.last.date,
          story: '',
          voice: false,
        ));
      }
      pages.add((
        entry: chosen.lastOrNull?.page.entry,
        section: '写在最后',
        title: '下一页，继续与你同框',
        date: albumLabel,
        story: '',
        voice: false,
      ));
    }
    bool current() {
      if (GuestShowcaseLockController.instance.locked ||
          library.isStorageFrozen ||
          interactions.interactionRevision != interactionRevision ||
          rituals?.state != state ||
          rituals?.isStorageFrozen == true ||
          couple?.mergeEngine.stateRevision != syncRevision ||
          library.coupleLabel != albumLabel ||
          library.anniversaryDate != anniversary) {
        return false;
      }
      // Palette hydration also changes the library revision. Revalidate the
      // actual selection before writing instead of rejecting that benign edit.
      if (library.libraryRevision != revision) {
        final fresh = select(
          library: library,
          interactions: interactions,
          rituals: rituals,
          couple: couple,
          year: year,
          includeNotes: includeNotes,
        ).pages;
        if (fresh.length != pages.length) return false;
        for (var i = 0; i < pages.length; i++) {
          final a = pages[i];
          final b = fresh[i];
          if (a.entry?.album.albumId != b.entry?.album.albumId ||
              a.entry?.photo.id != b.entry?.photo.id ||
              a.entry?.photo.assetPath != b.entry?.photo.assetPath ||
              a.title != b.title ||
              a.date != b.date ||
              a.section != b.section) {
            return false;
          }
        }
        revision = library.libraryRevision;
      }
      final exclusions = rituals?.widgetHiddenPhotoIds ?? const <String>{};
      return chosen.every(
        (e) =>
            allowed(e.page.entry!, exclusions) &&
            original(e.page.entry!) == e.path,
      );
    }

    return AnniversaryBook._(
      List.unmodifiable(pages),
      missing,
      current,
      interactions,
      couple,
    );
  }
}

typedef BookResult = ({int saved, bool cancelled, String? error});

class AnniversaryBookPrintRenderer {
  AnniversaryBookPrintRenderer._();

  /// Save in reading order and stop on the first failed or revoked spread.
  static Future<BookResult> export(
    AnniversaryBook book, {
    required BatchPrintCancelToken cancel,
    required ValueChanged<int> onSaved,
    BatchPrintSaveCardDelegate? save,
    Future<bool> Function()? requestPermission,
  }) async {
    final prefix = 'WithYou_Book_${DateTime.now().microsecondsSinceEpoch}';
    var count = 0;
    BookResult result([String? message]) => (
      saved: count,
      cancelled: cancel.isCancelled,
      error: cancel.isCancelled ? null : message,
    );
    bool allowed() => !cancel.isCancelled && book._current();
    if (book.pages.isEmpty) return result('没有可印制的照片');
    const changed = '相册或分享权限已变化，请重新选择';
    VoidCallback? release;
    try {
      release = await MediaReferenceGuard.acquireConfirmed();
      for (final page in book.pages) {
        if (!allowed()) return result(changed);
        PostcardVoiceStampData? voice;
        if (page.voice) {
          final initial = PostcardVoiceStampResolver.resolveForEntry(
            entry: page.entry!,
            interactionStore: book._interactions,
            coupleSpaceStore: book._couple,
          );
          if (initial != null) {
            voice = await PostcardVoiceStampResolver.refineWithNativeExtractor(
              initial,
              coupleSpaceStore: book._couple,
            );
          }
        }
        if (!allowed()) return result(changed);
        final bytes = await _render(page, count, book.pages.length, voice);
        if (!allowed()) return result(changed);
        if (bytes == null) return result('原图无法读取，请检查照片后重试');
        final permission =
            requestPermission ??
            (save != null
                ? () async => true
                : MediaImportService.instance.requestGalleryWritePermission);
        final granted = await permission();
        if (!allowed()) return result(changed);
        if (!granted) return result('保存失败，请检查相册权限和剩余空间');
        final name = '${prefix}_${(count + 1).toString().padLeft(2, '0')}.png';
        final response = save != null
            ? await save(bytes, name)
            : await PostcardBatchPrintRenderer.savePrintPng(
                bytes,
                name,
                canPublish: allowed,
                requirePreauthorized: true,
              );
        if (!response.ok) {
          return result(allowed() ? '保存失败，请检查相册权限和剩余空间' : changed);
        }
        count++;
        onSaved(count);
        if (count % 3 == 0) {
          PhotoImageProviders.releaseHighResViewerCache();
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
      }
      return result();
    } catch (_) {
      return result('生成中断，请检查照片与可用空间');
    } finally {
      release?.call();
    }
  }

  static Future<Uint8List?> _render(
    BookSpread page,
    int index,
    int total,
    PostcardVoiceStampData? voice,
  ) async {
    final source = page.entry == null
        ? null
        : await PostcardBatchPrintRenderer.decodePrintPhoto(
            page.entry!.photo,
            originalOnly: true,
          );
    if (source == null && page.entry != null) return null;
    final recorder = ui.PictureRecorder();
    late ui.Image output;
    try {
      _paint(Canvas(recorder), source, page, index, total, voice);
      final picture = recorder.endRecording();
      try {
        output = await picture.toImage(2400, 1800);
      } finally {
        picture.dispose();
      }
    } finally {
      if (recorder.isRecording) recorder.endRecording().dispose();
      source?.dispose();
    }
    try {
      final png = await output.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) return null;
      // PNG pHYs after IHDR, 11811 pixels/metre on each axis (300 dpi).
      const density = [
        0,
        0,
        0,
        9,
        112,
        72,
        89,
        115,
        0,
        0,
        46,
        35,
        0,
        0,
        46,
        35,
        1,
        120,
        165,
        63,
        118,
      ];
      final raw = Uint8List.sublistView(png);
      final data = Uint8List(raw.length + density.length)
        ..setRange(0, 33, raw)
        ..setAll(33, density)
        ..setRange(54, raw.length + density.length, raw, 33);
      return data;
    } finally {
      output.dispose();
    }
  }

  static void _paint(
    Canvas canvas,
    ui.Image? source,
    BookSpread page,
    int index,
    int total,
    PostcardVoiceStampData? voice,
  ) {
    final cover = index == 0 || index == total - 1;
    final left = index.isOdd;
    final x = left ? 120.0 : 1320.0;
    final photoX = left ? 1320.0 : 120.0;
    final ink = cover ? const Color(0xfffcf6ea) : const Color(0xff382b26);
    final accent = cover ? const Color(0xffefc7a0) : const Color(0xff884627);
    canvas.drawColor(
      cover ? const Color(0xff48372f) : const Color(0xfffff9ef),
      BlendMode.src,
    );
    void text(
      String value,
      double dx,
      double dy,
      double fontSize, {
      int lines = 1,
      bool small = false,
    }) {
      final painter = TextPainter(
        text: TextSpan(
          text: value,
          style: ThemeTypography.bodyStyle(
            fontSize: fontSize,
            height: 1.35,
            color: small ? accent : ink,
            fontWeight: small ? FontWeight.w400 : FontWeight.w600,
            letterSpacing: small ? 3 : 1,
          ).copyWith(fontFamily: 'Roboto'),
        ),
        textDirection: TextDirection.ltr,
        maxLines: lines,
        ellipsis: '…',
      );
      try {
        painter.layout(maxWidth: 960);
        painter.paint(canvas, Offset(dx, dy));
      } finally {
        painter.dispose();
      }
    }

    if (source != null) {
      final paper = Rect.fromLTWH(photoX, 160, 960, 1420);
      final size = Size(source.width.toDouble(), source.height.toDouble());
      final fitted = applyBoxFit(BoxFit.contain, size, paper.size);
      final frame = Alignment.center.inscribe(fitted.destination, paper);
      canvas.drawImageRect(
        source,
        Offset.zero & size,
        frame,
        Paint()..filterQuality = FilterQuality.high,
      );
    } else {
      text(page.date.isEmpty ? '与你同框' : page.date, photoX, 710, 94, lines: 2);
    }
    text(page.section, x, 160, 44, small: true);
    canvas.drawLine(
      Offset(x, 258),
      Offset(x + 960, 258),
      Paint()
        ..color = accent
        ..strokeWidth = 2,
    );
    if (page.story.isEmpty) {
      text(page.title, x, 540, cover ? 104 : 84, lines: 4);
    } else {
      text(page.title, x, 340, 72, lines: 3);
      text(page.story, x, 690, 44, lines: 7, small: true);
    }
    text(page.date, x, 1140, 46, small: true);
    if (voice != null) {
      VoiceWaveformStampPainter.paintBarsOnCanvas(
        canvas,
        Rect.fromLTWH(x, 1320, 720, 126),
        bars: voice.bars,
        primaryColor: ink,
        peakAccentColor: accent,
      );
      text('留声   ${voice.formattedDuration}', x, 1470, 36, small: true);
    }
    text(
      '与你同框     /     ${(index + 1).toString().padLeft(2, '0')}     /     $total',
      x,
      1620,
      32,
      small: true,
    );
  }
}
