import 'dart:math' as math;

import '../data/love_bucket_list_catalog.dart';
import '../data/offline_geo_catalog.dart';
import '../models/milestone_model.dart';
import '../models/time_capsule_model.dart';
import '../models/voice_note_model.dart';
import 'album_library_store.dart';
import 'memory_interaction_store.dart';
import 'rituals_store.dart';

/// V9.0-M4「我们的里程碑」纯离线发现引擎：
/// - 严格隐私隔离：仅扫描 `libraryStore.albums` 公开活跃相册，彻底排除回收站、暗室路径
///   （`/private_vault/`、`/vault_media/`、`/vault_thumbs/`、`.wyv`）及所有未启封时光胶囊信；
/// - 自动提炼影像序数、双人初帧、时间相伴（100/365/520/1000 天与每周年 ±3 天匹配）、
///   首个共同新年、城市足迹（第 1/5/10 城）、首封已启封时光信、首条留声与百事志第一卷圆满节点；
/// - 输出稳定去重，支持倒序（最新在上）与正序（从初遇到今）。
class MilestoneTimelineService {
  const MilestoneTimelineService._();

  static const List<int> _photoCountMilestones = <int>[100, 300, 500, 1000];
  static const List<int> _togetherDaysMilestones = <int>[100, 365, 520, 1000];
  static const Set<int> _cityCountMilestones = <int>{5, 10};
  static const int _maxCityCountMilestone = 10;
  static const int _maxValidEpochMs = 4102444800000;
  static const int _maxAnniversaryYears = 100;
  static final RegExp _datePattern = RegExp(
    r'(\d{4})[./-](\d{1,2})[./-](\d{1,2})',
  );
  static final RegExp _hourMinutePattern = RegExp(r'^(\d{1,2}):(\d{2})');

  /// 判断路径是否属于私密暗室或加密媒资，任何情况严禁进入公开里程碑。
  static bool isForbiddenPrivatePath(String? rawPath) {
    if (rawPath == null) return false;
    final normalized = rawPath.trim().replaceAll('\\', '/').toLowerCase();
    if (normalized.isEmpty) return false;
    return normalized.contains('/private_vault/') ||
        normalized.contains('private_vault/') ||
        normalized.contains('/vault_media/') ||
        normalized.contains('vault_media/') ||
        normalized.contains('/vault_thumbs/') ||
        normalized.contains('vault_thumbs/') ||
        normalized.endsWith('.wyv') ||
        normalized.endsWith('.wyvm');
  }

  /// 构建「我们的里程碑」纵轴节点列表。
  static List<LoveMilestoneNode> build({
    required AlbumLibraryStore libraryStore,
    required MemoryInteractionStore interactionStore,
    RitualsStore? ritualsStore,
    bool descending = true,
    DateTime? now,
  }) {
    final referenceNow = now ?? DateTime.now();
    final today = DateTime(
      referenceNow.year,
      referenceNow.month,
      referenceNow.day,
    );

    // 1. 收集公开活跃照片并施加双重隐私过滤（排除回收站与暗室路径）
    final trashedPhotoIds = <String>{};
    for (final trash in libraryStore.trashItems) {
      for (final p in trash.allPhotos) {
        trashedPhotoIds.add(p.id);
      }
    }

    final timedPhotos = <_TimedPublicPhoto>[];
    final seenPhotoIds = <String>{};
    final publicByPhotoId = <String, _TimedPublicPhoto>{};

    for (final album in libraryStore.albums) {
      for (final photo in album.photos) {
        if (photo.id.trim().isEmpty) continue;
        if (trashedPhotoIds.contains(photo.id)) continue;
        if (isForbiddenPrivatePath(photo.assetPath) ||
            isForbiddenPrivatePath(photo.motionVideoPath)) {
          continue;
        }
        if (!seenPhotoIds.add(photo.id)) continue;

        final entry = LibraryPhotoEntry(album: album, photo: photo);
        final resolved = _resolvePhotoTimestamp(entry, fallbackDate: today);
        final timed = _TimedPublicPhoto(
          entry: entry,
          date: resolved.date,
          dayOrdinal: _dayOrdinalOf(resolved.date),
          sortMs: resolved.sortMs,
        );
        timedPhotos.add(timed);
        publicByPhotoId[photo.id] = timed;
      }
    }

    // 稳定正序排序：先按自然日序数、再按拍摄/创建时间戳、再按照片 ID 稳定破平，
    // 保证 dayOrdinal 严格非递减以支持 O(log N) 二分检索。
    timedPhotos.sort((a, b) {
      final dayCmp = a.dayOrdinal.compareTo(b.dayOrdinal);
      if (dayCmp != 0) return dayCmp;
      final cmp = a.sortMs.compareTo(b.sortMs);
      if (cmp != 0) return cmp;
      return a.entry.photo.id.compareTo(b.entry.photo.id);
    });

    final rawNodes = <LoveMilestoneNode>[];

    // 2. 影像序数里程碑：第 1 张、第 100 / 300 / 500 / 1000 张、第 1 张双人合照
    if (timedPhotos.isNotEmpty) {
      final first = timedPhotos.first;
      rawNodes.add(
        _node(
          id: 'first_photo_${first.entry.photo.id}',
          kind: MilestoneKind.firstPhoto,
          date: first.date,
          badgeLabel: 'NO.001',
          title: '第一帧同框记忆',
          subtitle: _photoSubtitle(
            first.entry,
            prefix: '故事开始的地方',
          ),
          photoEntry: first.entry,
        ),
      );

      for (final threshold in _photoCountMilestones) {
        if (timedPhotos.length >= threshold) {
          final target = timedPhotos[threshold - 1];
          rawNodes.add(
            _node(
              id: 'photo_count_$threshold',
              kind: MilestoneKind.photoCountMilestone,
              date: target.date,
              badgeLabel: 'NO.$threshold',
              title: '第 $threshold 张珍藏光影',
              subtitle: _photoSubtitle(
                target.entry,
                prefix: '公开影集累积至第 $threshold 帧',
              ),
              photoEntry: target.entry,
            ),
          );
        }
      }

      for (final item in timedPhotos) {
        final photo = item.entry.photo;
        final isCouple =
            (photo.faceCount != null &&
                photo.faceCount! >= 2 &&
                !photo.mutedAutoTags.contains('couple')) ||
            photo.isCouplePhoto;
        if (isCouple) {
          rawNodes.add(
            _node(
              id: 'first_couple_photo_${photo.id}',
              kind: MilestoneKind.firstCouplePhoto,
              date: item.date,
              badgeLabel: 'COUPLE 01',
              title: '第一张双人合照',
              subtitle: _photoSubtitle(
                item.entry,
                prefix: '并肩入画的第一帧',
              ),
              photoEntry: item.entry,
            ),
          );
          break;
        }
      }
    }

    // 3. 时间相伴里程碑：主纪念日第 100 / 365 / 520 / 1000 天、每周年与首个共同新年
    final anniversaryStart = _parseDateString(libraryStore.anniversaryDate);
    if (anniversaryStart != null && !anniversaryStart.isAfter(today)) {
      for (final days in _togetherDaysMilestones) {
        // 与全站 togetherDays（含起始日为第 1 天）保持一致口径
        final targetDate = DateTime(
          anniversaryStart.year,
          anniversaryStart.month,
          anniversaryStart.day + days - 1,
        );
        if (targetDate.isAfter(today)) continue;
        final matched = _findNearestPhotoAround(
          timedPhotos,
          targetDate: targetDate,
          maxDeltaDays: 3,
          interactionStore: interactionStore,
        );
        final nodeDate = matched?.date ?? targetDate;
        rawNodes.add(
          _node(
            id: 'together_days_$days',
            kind: MilestoneKind.togetherDaysMilestone,
            date: nodeDate,
            badgeLabel: 'DAY $days',
            title: '相伴第 $days 天',
            subtitle: matched != null
                ? _photoSubtitle(matched.entry, prefix: '第 $days 天留影')
                : '从 ${LoveMilestoneNode.formatDateLabel(anniversaryStart)} 一起走过的第 $days 天',
            photoEntry: matched?.entry,
          ),
        );
      }

      for (var yearNum = 1; yearNum <= _maxAnniversaryYears; yearNum++) {
        final annivDate = _anniversaryDateForYear(
          anniversaryStart,
          anniversaryStart.year + yearNum,
        );
        if (annivDate.isAfter(today)) break;
        final matched = _findNearestPhotoAround(
          timedPhotos,
          targetDate: annivDate,
          maxDeltaDays: 3,
          interactionStore: interactionStore,
        );
        final nodeDate = matched?.date ?? annivDate;
        rawNodes.add(
          _node(
            id: 'anniversary_year_$yearNum',
            kind: MilestoneKind.anniversaryMoment,
            date: nodeDate,
            badgeLabel: 'YEAR ${yearNum.toString().padLeft(2, '0')}',
            title: '相伴第 $yearNum 周年',
            subtitle: matched != null
                ? _photoSubtitle(matched.entry, prefix: '$yearNum 周年纪念')
                : '一起走过的第 $yearNum 个四季轮回',
            photoEntry: matched?.entry,
          ),
        );
      }
    }

    // 共同跨过的第 1 个新年（1 月 1 日前后 3 天内或跨入新一年首张照片）
    _appendFirstNewYearMilestone(
      out: rawNodes,
      timedPhotos: timedPhotos,
      anniversaryStart: anniversaryStart,
      today: today,
      interactionStore: interactionStore,
    );

    // 4. 足迹城市里程碑：第 1 / 5 / 10 座点亮城市
    final litCities = <String>{};
    for (final item in timedPhotos) {
      final geo = OfflineGeoCatalog.resolvePhoto(item.entry.photo);
      final city = geo?.city.trim() ?? '';
      if (city.isEmpty) continue;
      if (!litCities.add(city)) continue;
      final cityCount = litCities.length;
      if (cityCount == 1) {
        final regionPrefix =
            geo!.province.trim().isNotEmpty && geo.province.trim() != city
            ? '${geo.province.trim()} · $city'
            : city;
        rawNodes.add(
          _node(
            id: 'first_footprint_city_$city',
            kind: MilestoneKind.firstFootprintCity,
            date: item.date,
            badgeLabel: 'CITY 01',
            title: '点亮第一座城市 · $city',
            subtitle: _photoSubtitle(item.entry, prefix: regionPrefix),
            photoEntry: item.entry,
          ),
        );
      } else if (_cityCountMilestones.contains(cityCount)) {
        rawNodes.add(
          _node(
            id: 'footprint_cities_$cityCount',
            kind: MilestoneKind.footprintCitiesMilestone,
            date: item.date,
            badgeLabel: 'CITY ${cityCount.toString().padLeft(2, '0')}',
            title: '足迹抵达第 $cityCount 座城 · $city',
            subtitle: _photoSubtitle(
              item.entry,
              prefix: '共同点亮 $cityCount 座城市',
            ),
            photoEntry: item.entry,
          ),
        );
        if (cityCount >= _maxCityCountMilestone) {
          break;
        }
      }
    }

    // 5. 第 1 封已启封时光胶囊信（严格仅统计 isOpened == true，严禁泄露未启封信件）
    final openedCapsules = <TimeCapsuleEntry>[
      if (ritualsStore != null)
        for (final c in ritualsStore.openedTimeCapsules)
          if (c.isOpened) c,
    ];
    if (openedCapsules.isNotEmpty) {
      openedCapsules.sort((a, b) {
        final atA = a.openedAtMs ?? a.createdAtMs;
        final atB = b.openedAtMs ?? b.createdAtMs;
        final cmp = atA.compareTo(atB);
        if (cmp != 0) return cmp;
        return a.id.compareTo(b.id);
      });
      final firstCapsule = openedCapsules.first;
      final capsuleDate = _resolveCapsuleDate(firstCapsule, fallback: today);
      final daysSpanned = firstCapsule.daysSpannedAt(
        firstCapsule.openedAt ?? referenceNow,
      );
      rawNodes.add(
        _node(
          id: 'first_opened_capsule_${firstCapsule.id}',
          kind: MilestoneKind.firstOpenedCapsule,
          date: capsuleDate,
          badgeLabel: 'LETTER 01',
          title: '第一封启封的时光信',
          subtitle: '《${firstCapsule.title}》 · 跨越 $daysSpanned 天再次相逢',
          capsule: firstCapsule,
        ),
      );
    }

    // 6. 第 1 条留声语音（仅限公开活跃照片留声 或 已启封胶囊留声）
    _appendFirstVoiceNoteMilestone(
      out: rawNodes,
      interactionStore: interactionStore,
      publicByPhotoId: publicByPhotoId,
      openedCapsules: openedCapsules,
      fallbackDate: today,
    );

    // 7. 恋爱百事志第一卷满 100 件启封节点
    if (ritualsStore != null &&
        (ritualsStore.isVolume1Completed || ritualsStore.isVolume2Unlocked)) {
      final bucketState = ritualsStore.bucketList;
      var latestCompletedMs = 0;
      LibraryPhotoEntry? linkedPhotoEntry;
      for (final def in LoveBucketCatalog.volume1) {
        final rec = bucketState.completionOf(def.id);
        if (rec == null) continue;
        if (rec.completedAtMs >= latestCompletedMs) {
          latestCompletedMs = rec.completedAtMs;
          final candidateId = rec.photoId?.trim();
          if (candidateId != null &&
              candidateId.isNotEmpty &&
              !isForbiddenPrivatePath(rec.photoPathSnapshot)) {
            linkedPhotoEntry = publicByPhotoId[candidateId]?.entry;
          }
        }
      }
      final completeDate = _dateFromValidMs(latestCompletedMs) ?? today;
      rawNodes.add(
        _node(
          id: 'bucket_volume1_complete',
          kind: MilestoneKind.bucketVolume1Complete,
          date: completeDate,
          badgeLabel: 'VOL.01 100',
          title: '恋爱百事志 · 第一卷圆满',
          subtitle: '第一卷《初见与烟火》100 件小事全部点亮，开启新篇章',
          photoEntry: linkedPhotoEntry,
        ),
      );
    }

    // 8. 稳定去重与排序
    final deduped = <LoveMilestoneNode>[];
    final seenIds = <String>{};
    for (final node in rawNodes) {
      if (seenIds.add(node.id)) {
        deduped.add(node);
      }
    }

    deduped.sort((a, b) {
      final dateCmp = descending
          ? b.date.compareTo(a.date)
          : a.date.compareTo(b.date);
      if (dateCmp != 0) return dateCmp;
      final kindCmp = a.kind.index.compareTo(b.kind.index);
      if (kindCmp != 0) return kindCmp;
      return a.id.compareTo(b.id);
    });

    return List<LoveMilestoneNode>.unmodifiable(deduped);
  }

  static void _appendFirstNewYearMilestone({
    required List<LoveMilestoneNode> out,
    required List<_TimedPublicPhoto> timedPhotos,
    required DateTime? anniversaryStart,
    required DateTime today,
    required MemoryInteractionStore interactionStore,
  }) {
    DateTime? targetNewYear;
    if (anniversaryStart != null && !anniversaryStart.isAfter(today)) {
      final candidate = DateTime(anniversaryStart.year + 1, 1, 1);
      if (!candidate.isAfter(today)) {
        targetNewYear = candidate;
      }
    } else if (timedPhotos.length >= 2) {
      final firstYear = timedPhotos.first.date.year;
      final lastYear = timedPhotos.last.date.year;
      if (lastYear > firstYear) {
        final candidate = DateTime(firstYear + 1, 1, 1);
        if (!candidate.isAfter(today)) {
          targetNewYear = candidate;
        }
      }
    }
    if (targetNewYear == null) return;

    // 1) 优先匹配 1 月 1 日前后 ±3 天内照片
    _TimedPublicPhoto? matched = _findNearestPhotoAround(
      timedPhotos,
      targetDate: targetNewYear,
      maxDeltaDays: 3,
      interactionStore: interactionStore,
    );

    // 2) 若 ±3 天内无照，则经二分查找跨入该新年后的首张公开照片
    if (matched == null && timedPhotos.isNotEmpty) {
      final targetOrdinal = _dayOrdinalOf(targetNewYear);
      final idx = _lowerBoundDayOrdinal(timedPhotos, targetOrdinal);
      if (idx < timedPhotos.length &&
          timedPhotos[idx].date.year == targetNewYear.year) {
        matched = timedPhotos[idx];
      }
    }

    // 无主纪念日且无匹配照片时不臆造空节点
    if (matched == null && anniversaryStart == null) return;

    final nodeDate = matched?.date ?? targetNewYear;
    out.add(
      _node(
        id: 'first_new_year_${targetNewYear.year}',
        kind: MilestoneKind.firstNewYear,
        date: nodeDate,
        badgeLabel: 'NY ${targetNewYear.year}',
        title: '第一个共同新年',
        subtitle: matched != null
            ? _photoSubtitle(
                matched.entry,
                prefix: '一起迈入 ${targetNewYear.year} 年',
              )
            : '一起迎接的第一个新年 · ${targetNewYear.year}.01.01',
        photoEntry: matched?.entry,
      ),
    );
  }

  static void _appendFirstVoiceNoteMilestone({
    required List<LoveMilestoneNode> out,
    required MemoryInteractionStore interactionStore,
    required Map<String, _TimedPublicPhoto> publicByPhotoId,
    required List<TimeCapsuleEntry> openedCapsules,
    required DateTime fallbackDate,
  }) {
    _VoiceCandidate? earliest;

    void consider(_VoiceCandidate candidate) {
      if (earliest == null) {
        earliest = candidate;
        return;
      }
      final cmp = candidate.sortMs.compareTo(earliest!.sortMs);
      if (cmp < 0 ||
          (cmp == 0 && candidate.stableKey.compareTo(earliest!.stableKey) < 0)) {
        earliest = candidate;
      }
    }

    // 公开照片留声（仅限 publicByPhotoId 中存在的活跃公开照片，彻底隔离回收站与暗室）
    final voiceSnapshot = interactionStore.voiceNotesSnapshot;
    for (final entry in voiceSnapshot.entries) {
      final photoId = entry.key;
      final VoiceNoteAttachment note = entry.value;
      final publicPhoto = publicByPhotoId[photoId];
      if (publicPhoto == null) continue;
      if (!interactionStore.hasVoiceNote(photoId)) continue;

      final resolvedDate =
          _dateFromValidMs(note.recordedAtMs) ?? publicPhoto.date;
      final sortMs = _isValidEpochMs(note.recordedAtMs)
          ? note.recordedAtMs
          : publicPhoto.sortMs;
      consider(
        _VoiceCandidate(
          stableKey: 'photo_$photoId',
          date: resolvedDate,
          sortMs: sortMs,
          note: note,
          photoEntry: publicPhoto.entry,
        ),
      );
    }

    // 已启封胶囊附带留声（严禁读取未启封胶囊）
    for (final capsule in openedCapsules) {
      if (!capsule.isOpened || !capsule.hasVoiceNote) continue;
      final VoiceNoteAttachment? note = capsule.voiceNote;
      if (note == null) continue;
      final fallbackMs = capsule.openedAtMs ?? capsule.createdAtMs;
      final resolvedDate =
          _dateFromValidMs(note.recordedAtMs) ??
          _resolveCapsuleDate(capsule, fallback: fallbackDate);
      final sortMs = _isValidEpochMs(note.recordedAtMs)
          ? note.recordedAtMs
          : (_isValidEpochMs(fallbackMs)
                ? fallbackMs
                : resolvedDate.millisecondsSinceEpoch);
      consider(
        _VoiceCandidate(
          stableKey: 'capsule_${capsule.id}',
          date: resolvedDate,
          sortMs: sortMs,
          note: note,
          capsule: capsule,
        ),
      );
    }

    final best = earliest;
    if (best == null) return;

    if (best.photoEntry != null) {
      final entry = best.photoEntry!;
      out.add(
        _node(
          id: 'first_voice_note_${entry.photo.id}',
          kind: MilestoneKind.firstVoiceNote,
          date: best.date,
          badgeLabel: 'VOICE 01',
          title: '第一条留声记忆',
          subtitle: '${best.note.formattedDuration} · 留在《${entry.album.title}》的声音印记',
          photoEntry: entry,
        ),
      );
    } else if (best.capsule != null) {
      final capsule = best.capsule!;
      out.add(
        _node(
          id: 'first_voice_note_capsule_${capsule.id}',
          kind: MilestoneKind.firstVoiceNote,
          date: best.date,
          badgeLabel: 'VOICE 01',
          title: '第一条留声记忆',
          subtitle: '${best.note.formattedDuration} · 封存于时光信《${capsule.title}》',
          capsule: capsule,
        ),
      );
    }
  }

  static LoveMilestoneNode _node({
    required String id,
    required MilestoneKind kind,
    required DateTime date,
    required String badgeLabel,
    required String title,
    required String subtitle,
    LibraryPhotoEntry? photoEntry,
    TimeCapsuleEntry? capsule,
  }) {
    final cleanDate = DateTime(date.year, date.month, date.day);
    return LoveMilestoneNode(
      id: id,
      kind: kind,
      date: cleanDate,
      dateLabel: LoveMilestoneNode.formatDateLabel(cleanDate),
      year: cleanDate.year,
      badgeLabel: badgeLabel,
      title: title,
      subtitle: subtitle,
      photoEntry: photoEntry,
      capsule: capsule,
    );
  }

  static String _photoSubtitle(
    LibraryPhotoEntry entry, {
    required String prefix,
  }) {
    final caption = entry.photo.caption.trim();
    if (caption.isNotEmpty) {
      return '$prefix · $caption';
    }
    final albumTitle = entry.album.title.trim();
    if (albumTitle.isNotEmpty) {
      return '$prefix · 收录于《$albumTitle》';
    }
    return prefix;
  }

  static _TimedPublicPhoto? _findNearestPhotoAround(
    List<_TimedPublicPhoto> timedPhotos, {
    required DateTime targetDate,
    required int maxDeltaDays,
    required MemoryInteractionStore interactionStore,
  }) {
    if (timedPhotos.isEmpty) return null;
    final int targetOrdinal = _dayOrdinalOf(targetDate);
    final int minOrdinal = targetOrdinal - maxDeltaDays;
    final int maxOrdinal = targetOrdinal + maxDeltaDays;
    final int startIdx = _lowerBoundDayOrdinal(timedPhotos, minOrdinal);

    _TimedPublicPhoto? best;
    var bestAbsDays = maxDeltaDays + 1;
    var bestScore = -1;

    for (var i = startIdx; i < timedPhotos.length; i++) {
      final item = timedPhotos[i];
      if (item.dayOrdinal > maxOrdinal) break;
      final deltaDays = (item.dayOrdinal - targetOrdinal).abs();
      final score =
          (item.entry.photo.isCouplePhoto ? 1000 : 0) +
          interactionStore.heartCountFor(item.entry.photo) * 10;
      if (deltaDays < bestAbsDays ||
          (deltaDays == bestAbsDays && score > bestScore)) {
        best = item;
        bestAbsDays = deltaDays;
        bestScore = score;
      }
    }
    return best;
  }

  static int _lowerBoundDayOrdinal(
    List<_TimedPublicPhoto> sorted,
    int minOrdinal,
  ) {
    var low = 0;
    var high = sorted.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (sorted[mid].dayOrdinal < minOrdinal) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  static int _dayOrdinalOf(DateTime date) {
    return DateTime.utc(date.year, date.month, date.day)
            .millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;
  }

  static DateTime _anniversaryDateForYear(DateTime start, int year) {
    final lastDay = DateTime(year, start.month + 1, 0).day;
    return DateTime(year, start.month, math.min(start.day, lastDay));
  }

  static DateTime _resolveCapsuleDate(
    TimeCapsuleEntry capsule, {
    required DateTime fallback,
  }) {
    final fromOpened = _dateFromValidMs(capsule.openedAtMs);
    if (fromOpened != null) return fromOpened;
    final fromCreated = _dateFromValidMs(capsule.createdAtMs);
    if (fromCreated != null) return fromCreated;
    return fallback;
  }

  static ({DateTime date, int sortMs}) _resolvePhotoTimestamp(
    LibraryPhotoEntry entry, {
    required DateTime fallbackDate,
  }) {
    final photo = entry.photo;
    final takenMs = photo.takenAtMs ?? photo.capturedAtEpochMs;
    if (_isValidEpochMs(takenMs)) {
      final dt = DateTime.fromMillisecondsSinceEpoch(takenMs!);
      return (date: DateTime(dt.year, dt.month, dt.day), sortMs: takenMs);
    }

    final parsedDate =
        _parseDateString(photo.dateLabel) ?? _parseDateString(entry.album.date);
    if (parsedDate != null) {
      if (_isValidEpochMs(photo.createdAtMs)) {
        final createdDt = DateTime.fromMillisecondsSinceEpoch(photo.createdAtMs);
        if (createdDt.year == parsedDate.year &&
            createdDt.month == parsedDate.month &&
            createdDt.day == parsedDate.day) {
          return (date: parsedDate, sortMs: photo.createdAtMs);
        }
      }
      final timeOffset = _parseHourMinute(photo.timeLabel);
      final combined = DateTime(
        parsedDate.year,
        parsedDate.month,
        parsedDate.day,
        timeOffset.hour,
        timeOffset.minute,
      );
      return (date: parsedDate, sortMs: combined.millisecondsSinceEpoch);
    }

    if (_isValidEpochMs(photo.createdAtMs)) {
      final dt = DateTime.fromMillisecondsSinceEpoch(photo.createdAtMs);
      return (
        date: DateTime(dt.year, dt.month, dt.day),
        sortMs: photo.createdAtMs,
      );
    }

    return (
      date: fallbackDate,
      sortMs: fallbackDate.millisecondsSinceEpoch,
    );
  }

  static bool _isValidEpochMs(int? ms) =>
      ms != null && ms > 0 && ms <= _maxValidEpochMs;

  static DateTime? _dateFromValidMs(int? ms) {
    if (!_isValidEpochMs(ms)) return null;
    try {
      final dt = DateTime.fromMillisecondsSinceEpoch(ms!);
      return DateTime(dt.year, dt.month, dt.day);
    } catch (_) {
      return null;
    }
  }

  static DateTime? _parseDateString(String raw) {
    final clean = raw.trim();
    if (clean.isEmpty) return null;
    final match = _datePattern.firstMatch(clean);
    if (match == null) return null;
    final y = int.tryParse(match.group(1)!);
    final m = int.tryParse(match.group(2)!);
    final d = int.tryParse(match.group(3)!);
    if (y == null ||
        m == null ||
        d == null ||
        y < 1900 ||
        y > 2100 ||
        m < 1 ||
        m > 12 ||
        d < 1 ||
        d > 31) {
      return null;
    }
    final dt = DateTime(y, m, d);
    if (dt.year != y || dt.month != m || dt.day != d) return null;
    return dt;
  }

  static ({int hour, int minute}) _parseHourMinute(String raw) {
    final match = _hourMinutePattern.firstMatch(raw.trim());
    if (match == null) return (hour: 12, minute: 0);
    final h = int.tryParse(match.group(1)!) ?? 12;
    final m = int.tryParse(match.group(2)!) ?? 0;
    if (h < 0 || h > 23 || m < 0 || m > 59) {
      return (hour: 12, minute: 0);
    }
    return (hour: h, minute: m);
  }
}

class _TimedPublicPhoto {
  const _TimedPublicPhoto({
    required this.entry,
    required this.date,
    required this.dayOrdinal,
    required this.sortMs,
  });

  final LibraryPhotoEntry entry;
  final DateTime date;
  final int dayOrdinal;
  final int sortMs;
}

class _VoiceCandidate {
  const _VoiceCandidate({
    required this.stableKey,
    required this.date,
    required this.sortMs,
    required this.note,
    this.photoEntry,
    this.capsule,
  });

  final String stableKey;
  final DateTime date;
  final int sortMs;
  final VoiceNoteAttachment note;
  final LibraryPhotoEntry? photoEntry;
  final TimeCapsuleEntry? capsule;
}
