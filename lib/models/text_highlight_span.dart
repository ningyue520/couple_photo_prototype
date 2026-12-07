import 'package:material_ui/material_ui.dart';

/// V11.3 莫兰迪 5 色选字高亮色板（覆盖 6 套 GalleryThemePack 亮/暗高可读双色阶）。
enum MorandiHighlightColor {
  driedRose(
    id: 'dried_rose',
    label: '干枯玫瑰',
    swatchColor: Color(0xFFB87D89),
    lightFillColor: Color(0x40B87D89),
    lightTextColor: Color(0xFF5D2E38),
    darkFillColor: Color(0x54B87D89),
    darkTextColor: Color(0xFFF6DAE0),
  ),
  terracotta(
    id: 'terracotta',
    label: '陶土棕',
    swatchColor: Color(0xFFB47B63),
    lightFillColor: Color(0x40B47B63),
    lightTextColor: Color(0xFF5C3422),
    darkFillColor: Color(0x54B47B63),
    darkTextColor: Color(0xFFF6DED3),
  ),
  mistPine(
    id: 'mist_pine',
    label: '雾松青',
    swatchColor: Color(0xFF7E9A8A),
    lightFillColor: Color(0x427E9A8A),
    lightTextColor: Color(0xFF284636),
    darkFillColor: Color(0x507E9A8A),
    darkTextColor: Color(0xFFD9EEE1),
  ),
  seaSaltBlue(
    id: 'sea_salt_blue',
    label: '海盐蓝',
    swatchColor: Color(0xFF7E94A8),
    lightFillColor: Color(0x427E94A8),
    lightTextColor: Color(0xFF273F54),
    darkFillColor: Color(0x507E94A8),
    darkTextColor: Color(0xFFD9E7F5),
  ),
  amberWheat(
    id: 'amber_wheat',
    label: '琥珀麦',
    swatchColor: Color(0xFFC5A26B),
    lightFillColor: Color(0x44C5A26B),
    lightTextColor: Color(0xFF59421B),
    darkFillColor: Color(0x54C5A26B),
    darkTextColor: Color(0xFFF8E6C5),
  );

  const MorandiHighlightColor({
    required this.id,
    required this.label,
    required this.swatchColor,
    required this.lightFillColor,
    required this.lightTextColor,
    required this.darkFillColor,
    required this.darkTextColor,
  });

  /// 持久化与网络协议标识（同时用于 Widget Key：`morandi_highlight_color_$id`）。
  final String id;

  /// 中文无障碍与提示标签。
  final String label;

  /// 莫兰迪调色圆点主色。
  final Color swatchColor;

  /// 浅色画廊纸面下的柔和荧光笔底色。
  final Color lightFillColor;

  /// 浅色画廊纸面下的高对比墨色文字。
  final Color lightTextColor;

  /// 深色暗房背景下的温润半透底色。
  final Color darkFillColor;

  /// 深色暗房背景下的高可读提亮文字。
  final Color darkTextColor;

  Color fillFor({required bool isLight}) =>
      isLight ? lightFillColor : darkFillColor;

  Color textFor({required bool isLight}) =>
      isLight ? lightTextColor : darkTextColor;

  Color borderFor({required bool isLight}) => swatchColor.withValues(
    alpha: isLight ? 0.42 : 0.56,
  );

  /// 宽容解析颜色 ID（支持 snake_case [id] 与 enum [name]），非法或未知返回 `null`。
  static MorandiHighlightColor? tryFromId(String? raw) {
    final cleaned = raw?.trim().toLowerCase();
    if (cleaned == null || cleaned.isEmpty) return null;
    for (final value in MorandiHighlightColor.values) {
      if (value.id == cleaned || value.name.toLowerCase() == cleaned) {
        return value;
      }
    }
    return null;
  }
}

/// 单段文本莫兰迪高亮区间模型（基于 UTF-16 code unit `[start, end)` 左闭右开区间）。
@immutable
class TextHighlightSpan {
  const TextHighlightSpan({
    required this.start,
    required this.end,
    required this.colorId,
    this.updatedAtMs = 0,
  });

  /// 单条文本最大允许保留的高亮区间上限（防止异常输入或恶意载荷膨胀）。
  static const int maxSpansPerEntry = 32;

  /// UTF-16 起始偏移（含）。
  final int start;

  /// UTF-16 结束偏移（不含）。
  final int end;

  /// 莫兰迪色板 ID（对应 [MorandiHighlightColor.id]）。
  final String colorId;

  /// 最后更新时间戳（毫秒）。
  final int updatedAtMs;

  MorandiHighlightColor? get color => MorandiHighlightColor.tryFromId(colorId);

  bool get isValid => start >= 0 && end > start && color != null;

  TextHighlightSpan copyWith({
    int? start,
    int? end,
    String? colorId,
    int? updatedAtMs,
  }) {
    return TextHighlightSpan(
      start: start ?? this.start,
      end: end ?? this.end,
      colorId: colorId ?? this.colorId,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'start': start,
    'end': end,
    'colorId': color?.id ?? colorId,
    'updatedAtMs': updatedAtMs,
  };

  /// 安全反序列化：非法类型、负值、空/倒置区间或未知色板均返回 `null`。
  static TextHighlightSpan? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final rawStart = raw['start'];
    final rawEnd = raw['end'];
    final rawColorId = raw['colorId'];
    final rawUpdated = raw['updatedAtMs'];

    if (rawStart is! num || !rawStart.isFinite) return null;
    if (rawEnd is! num || !rawEnd.isFinite) return null;
    final start = rawStart.toInt();
    final end = rawEnd.toInt();
    if (start < 0 || end <= start) return null;

    if (rawColorId is! String) return null;
    final resolvedColor = MorandiHighlightColor.tryFromId(rawColorId);
    if (resolvedColor == null) return null;

    final updatedAtMs =
        rawUpdated is num && rawUpdated.isFinite && rawUpdated >= 0
        ? rawUpdated.toInt()
        : 0;

    return TextHighlightSpan(
      start: start,
      end: end,
      colorId: resolvedColor.id,
      updatedAtMs: updatedAtMs,
    );
  }

  /// 安全解析列表（可选配合 [textLength] 做越界钳制与去重规范化）。
  static List<TextHighlightSpan> parseList(
    Object? raw, {
    int? textLength,
    int maxCount = maxSpansPerEntry,
  }) {
    if (raw is! List || raw.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    final parsed = <TextHighlightSpan>[];
    final int safeCap = maxCount <= 0 ? maxSpansPerEntry : maxCount;
    for (final item in raw) {
      final span = item is TextHighlightSpan ? item : tryFromJson(item);
      if (span != null) {
        parsed.add(span);
      }
    }
    if (parsed.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    if (textLength != null) {
      return normalize(parsed, textLength, maxCount: safeCap);
    }
    // 尚无正文长度（如乱序先到的同步高亮）：去非法重叠并限额保留
    final maxEnd = parsed.fold<int>(
      0,
      (acc, s) => s.end > acc ? s.end : acc,
    );
    return normalize(parsed, maxEnd, maxCount: safeCap);
  }

  /// 将 UTF-16 code unit 偏移安全吸附至完整 `Characters` 字素簇边界，
  /// 彻底防止任何切片劈断 UTF-16 代理对或 ZWJ 组合 Emoji（如 `🌅`、`👨‍👩‍👧`）。
  ///
  /// - [roundUp] 为 `false`（默认，适合区间起点 `start`）时向左吸附至所在字素簇开头；
  /// - [roundUp] 为 `true`（适合区间终点 `end`）时向右吸附至所在字素簇结尾。
  static int snapOffsetToGraphemeBoundary(
    String text,
    int offset, {
    bool roundUp = false,
  }) {
    if (text.isEmpty || offset <= 0) return 0;
    if (offset >= text.length) return text.length;
    var cursor = 0;
    for (final grapheme in text.characters) {
      final next = cursor + grapheme.length;
      if (offset == cursor) return cursor;
      if (offset < next) {
        return roundUp ? next : cursor;
      }
      cursor = next;
    }
    return text.length;
  }

  static List<int> _graphemeBoundaries(String text) {
    final boundaries = <int>[0];
    var cursor = 0;
    for (final grapheme in text.characters) {
      cursor += grapheme.length;
      boundaries.add(cursor);
    }
    return boundaries;
  }

  static int _snapInSortedBoundaries(
    List<int> boundaries,
    int offset, {
    required bool roundUp,
  }) {
    if (offset <= 0) return 0;
    final last = boundaries.last;
    if (offset >= last) return last;
    var lo = 0;
    var hi = boundaries.length - 1;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      final value = boundaries[mid];
      if (value == offset) return offset;
      if (value < offset) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    if (boundaries[lo] == offset) return offset;
    if (boundaries[hi] == offset) return offset;
    return roundUp ? boundaries[hi] : boundaries[lo];
  }

  /// 规范化高亮列表：
  /// 1. 钳制到 `[0, textLength]` 并过滤非法色板与空区间；
  /// 2. 消除重叠冲突（按 `updatedAtMs` 升序叠加，较晚更新覆盖重叠区域，时间戳相同时靠后者胜）；
  /// 3. 合并相邻同色区间并按 `start` 升序排列，限制最多 [maxCount] 段。
  static List<TextHighlightSpan> normalize(
    List<TextHighlightSpan> raw,
    int textLength, {
    int maxCount = maxSpansPerEntry,
  }) {
    if (textLength <= 0 || raw.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    final indexed = <({TextHighlightSpan span, int order})>[];
    for (var i = 0; i < raw.length; i++) {
      final s = raw[i];
      final resolved = s.color;
      if (resolved == null) continue;
      final clampedStart = s.start < 0
          ? 0
          : (s.start > textLength ? textLength : s.start);
      final clampedEnd = s.end < 0
          ? 0
          : (s.end > textLength ? textLength : s.end);
      if (clampedEnd <= clampedStart) continue;
      indexed.add((
        span: TextHighlightSpan(
          start: clampedStart,
          end: clampedEnd,
          colorId: resolved.id,
          updatedAtMs: s.updatedAtMs < 0 ? 0 : s.updatedAtMs,
        ),
        order: i,
      ));
    }
    return _resolveNormalizedIndexed(indexed, maxCount: maxCount);
  }

  /// 按完整 `Characters` 字素簇边界对齐并规范化高亮列表（彻底杜绝代理对/ZWJ Emoji 劈裂）。
  static List<TextHighlightSpan> normalizeForText(
    List<TextHighlightSpan> raw,
    String text, {
    int maxCount = maxSpansPerEntry,
  }) {
    final textLength = text.length;
    if (textLength <= 0 || raw.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    final boundaries = _graphemeBoundaries(text);
    final indexed = <({TextHighlightSpan span, int order})>[];
    for (var i = 0; i < raw.length; i++) {
      final s = raw[i];
      final resolved = s.color;
      if (resolved == null) continue;
      final clampedStart = s.start < 0
          ? 0
          : (s.start > textLength ? textLength : s.start);
      final clampedEnd = s.end < 0
          ? 0
          : (s.end > textLength ? textLength : s.end);
      if (clampedEnd <= clampedStart) continue;
      final alignedStart = _snapInSortedBoundaries(
        boundaries,
        clampedStart,
        roundUp: false,
      );
      final alignedEnd = _snapInSortedBoundaries(
        boundaries,
        clampedEnd,
        roundUp: true,
      );
      if (alignedEnd <= alignedStart) continue;
      indexed.add((
        span: TextHighlightSpan(
          start: alignedStart,
          end: alignedEnd,
          colorId: resolved.id,
          updatedAtMs: s.updatedAtMs < 0 ? 0 : s.updatedAtMs,
        ),
        order: i,
      ));
    }
    return _resolveNormalizedIndexed(indexed, maxCount: maxCount);
  }

  static List<TextHighlightSpan> _resolveNormalizedIndexed(
    List<({TextHighlightSpan span, int order})> indexed, {
    required int maxCount,
  }) {
    if (indexed.isEmpty) {
      return const <TextHighlightSpan>[];
    }
    final int safeCap = maxCount <= 0 ? maxSpansPerEntry : maxCount;
    // 较晚更新者排后，从而在逐层叠加时覆盖旧重叠区域；同时间戳保持原输入序确定性收敛
    indexed.sort((a, b) {
      final byTs = a.span.updatedAtMs.compareTo(b.span.updatedAtMs);
      if (byTs != 0) return byTs;
      return a.order.compareTo(b.order);
    });

    var current = <TextHighlightSpan>[];
    for (final entry in indexed) {
      current = _overlayRange(current, entry.span);
    }

    final merged = _sortAndCoalesce(current);
    if (merged.length > safeCap) {
      return List<TextHighlightSpan>.unmodifiable(merged.sublist(0, safeCap));
    }
    return List<TextHighlightSpan>.unmodifiable(merged);
  }

  /// 对指定 `[start, end)` 应用莫兰迪色板（传 `colorId == null` 时清除该区域高亮）。
  ///
  /// 传入完整正文 [text] 时，自动按 `Characters` 字素簇边界对齐，防止任何切片劈断代理对或 ZWJ Emoji。
  static List<TextHighlightSpan> applyRange(
    List<TextHighlightSpan> existing, {
    required int start,
    required int end,
    required int textLength,
    required String? colorId,
    String? text,
    int? updatedAtMs,
    int maxCount = maxSpansPerEntry,
  }) {
    final effectiveLength = text?.length ?? textLength;
    if (effectiveLength <= 0) return const <TextHighlightSpan>[];
    var rangeStart = start < 0
        ? 0
        : (start > effectiveLength ? effectiveLength : start);
    var rangeEnd = end < 0
        ? 0
        : (end > effectiveLength ? effectiveLength : end);
    final base = text != null
        ? normalizeForText(existing, text, maxCount: maxCount)
        : normalize(existing, effectiveLength, maxCount: maxCount);
    if (rangeEnd <= rangeStart) {
      return base;
    }
    if (text != null) {
      rangeStart = snapOffsetToGraphemeBoundary(
        text,
        rangeStart,
        roundUp: false,
      );
      rangeEnd = snapOffsetToGraphemeBoundary(text, rangeEnd, roundUp: true);
      if (rangeEnd <= rangeStart) {
        return base;
      }
    }

    final carved = _carveOutRange(base, rangeStart, rangeEnd);
    final resolved = MorandiHighlightColor.tryFromId(colorId);
    if (resolved != null) {
      final ts = updatedAtMs ?? DateTime.now().millisecondsSinceEpoch;
      carved.add(
        TextHighlightSpan(
          start: rangeStart,
          end: rangeEnd,
          colorId: resolved.id,
          updatedAtMs: ts < 0 ? 0 : ts,
        ),
      );
    }
    final merged = _sortAndCoalesce(carved);
    final int safeCap = maxCount <= 0 ? maxSpansPerEntry : maxCount;
    if (merged.length > safeCap) {
      return List<TextHighlightSpan>.unmodifiable(merged.sublist(0, safeCap));
    }
    return List<TextHighlightSpan>.unmodifiable(merged);
  }

  /// 按中文/英文常见停顿标点（`，。！？；、\n` 与英文 `,!?;` 及句末 `.`）智能切分自然分句。
  ///
  /// - 返回的分句区间自动剔除前后空白与尾随标点，确保高亮胶囊精准包裹语句本身；
  /// - 若整段无标点或全为标点符号，兜底返回整条作为单个可点击分句。
  static List<({int start, int end, String text})> splitSemanticClauses(
    String text,
  ) {
    if (text.trim().isEmpty) {
      return const <({int start, int end, String text})>[];
    }

    final result = <({int start, int end, String text})>[];
    var segmentStart = 0;

    void flushSegment(int rawStart, int rawEnd) {
      var s = rawStart;
      var e = rawEnd;
      while (s < e && _isTrimmableEdge(text.codeUnitAt(s))) {
        s++;
      }
      while (e > s && _isTrimmableEdge(text.codeUnitAt(e - 1))) {
        e--;
      }
      if (e > s) {
        result.add((start: s, end: e, text: text.substring(s, e)));
      }
    }

    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (_isClauseDelimiter(text, i, code)) {
        flushSegment(segmentStart, i);
        segmentStart = i + 1;
      }
    }
    flushSegment(segmentStart, text.length);

    if (result.isEmpty) {
      var s = 0;
      var e = text.length;
      while (s < e && _isWhitespace(text.codeUnitAt(s))) {
        s++;
      }
      while (e > s && _isWhitespace(text.codeUnitAt(e - 1))) {
        e--;
      }
      if (e > s) {
        result.add((start: s, end: e, text: text.substring(s, e)));
      } else {
        result.add((start: 0, end: text.length, text: text));
      }
    }
    return List<({int start, int end, String text})>.unmodifiable(result);
  }

  static bool _isClauseDelimiter(String text, int index, int code) {
    // 中文标点：， 。 ！ ？ ； 、 与换行
    switch (code) {
      case 0xFF0C: // ，
      case 0x3002: // 。
      case 0xFF01: // ！
      case 0xFF1F: // ？
      case 0xFF1B: // ；
      case 0x3001: // 、
      case 0x000A: // \n
      case 0x000D: // \r
      case 0x002C: // ,
      case 0x0021: // !
      case 0x003F: // ?
      case 0x003B: // ;
        return true;
      case 0x002E: // '.' 仅当不夹在两个数字或字母中间（避免切碎 2025.11.16 或 v11.3）
        final hasNext = index + 1 < text.length;
        if (!hasNext) return true;
        final nextCode = text.codeUnitAt(index + 1);
        return _isWhitespace(nextCode) || nextCode == 0x000A || nextCode == 0x000D;
      default:
        return false;
    }
  }

  static bool _isWhitespace(int code) {
    return code == 0x0020 ||
        code == 0x0009 ||
        code == 0x000A ||
        code == 0x000D ||
        code == 0x3000;
  }

  static bool _isTrimmableEdge(int code) {
    if (_isWhitespace(code)) return true;
    return code == 0xFF0C ||
        code == 0x3002 ||
        code == 0xFF01 ||
        code == 0xFF1F ||
        code == 0xFF1B ||
        code == 0x3001 ||
        code == 0x002C ||
        code == 0x002E ||
        code == 0x0021 ||
        code == 0x003F ||
        code == 0x003B;
  }

  static List<TextHighlightSpan> _carveOutRange(
    List<TextHighlightSpan> spans,
    int rangeStart,
    int rangeEnd,
  ) {
    final result = <TextHighlightSpan>[];
    for (final s in spans) {
      if (s.end <= rangeStart || s.start >= rangeEnd) {
        result.add(s);
      } else {
        if (s.start < rangeStart) {
          result.add(s.copyWith(end: rangeStart));
        }
        if (s.end > rangeEnd) {
          result.add(s.copyWith(start: rangeEnd));
        }
      }
    }
    return result;
  }

  static List<TextHighlightSpan> _overlayRange(
    List<TextHighlightSpan> spans,
    TextHighlightSpan incoming,
  ) {
    final carved = _carveOutRange(spans, incoming.start, incoming.end);
    carved.add(incoming);
    return carved;
  }

  static List<TextHighlightSpan> _sortAndCoalesce(
    List<TextHighlightSpan> spans,
  ) {
    if (spans.isEmpty) return const <TextHighlightSpan>[];
    final sorted = List<TextHighlightSpan>.of(spans)
      ..sort((a, b) {
        final byStart = a.start.compareTo(b.start);
        if (byStart != 0) return byStart;
        return a.end.compareTo(b.end);
      });

    final merged = <TextHighlightSpan>[];
    for (final s in sorted) {
      if (merged.isEmpty) {
        merged.add(s);
        continue;
      }
      final prev = merged.last;
      if (prev.end == s.start && prev.colorId == s.colorId) {
        merged[merged.length - 1] = prev.copyWith(
          end: s.end,
          updatedAtMs: s.updatedAtMs > prev.updatedAtMs
              ? s.updatedAtMs
              : prev.updatedAtMs,
        );
      } else {
        merged.add(s);
      }
    }
    return merged;
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is TextHighlightSpan &&
            other.start == start &&
            other.end == end &&
            other.colorId == colorId &&
            other.updatedAtMs == updatedAtMs);
  }

  @override
  int get hashCode => Object.hash(start, end, colorId, updatedAtMs);

  @override
  String toString() =>
      'TextHighlightSpan($start..$end, $colorId, updatedAtMs=$updatedAtMs)';
}
