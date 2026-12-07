import 'package:flutter/widgets.dart' show Characters, StringCharacters;

/// 双人档案落款解析与格式化纯工具类。
///
/// 统一支持 4 枚克制连接符：`&`、`·`、`与`、`♡`，
/// 100% 向下兼容既有 `library_state.json` 单字符串 `coupleLabel` 持久化格式。
class CoupleLabelParser {
  const CoupleLabelParser._();

  static const String defaultSelfName = '我';
  static const String defaultPartnerName = '你';
  static const String defaultConnector = '&';

  /// 单次解析可扫描的最大原始输入长度（防止超巨型异常输入占用过多内存）。
  static const int maxInputLength = 65536;

  /// 清洗并折叠空白后的合理称呼上限。
  static const int _maxSanitizedLength = 256;

  static const List<String> connectors = <String>['&', '·', '与', '♡'];

  static const List<(String, String)> _tokenOrder = <(String, String)>[
    ('&', '&'),
    ('＆', '&'),
    ('♡', '♡'),
    ('♥', '♡'),
    ('·', '·'),
    ('•', '·'),
    ('与', '与'),
  ];

  static bool _isSpaceCodeUnit(int codeUnit) {
    return codeUnit == 0x0020 ||
        codeUnit == 0x00A0 ||
        codeUnit == 0x1680 ||
        (codeUnit >= 0x2000 && codeUnit <= 0x200A) ||
        codeUnit == 0x202F ||
        codeUnit == 0x205F ||
        codeUnit == 0x3000;
  }

  static bool _isEmojiContextCodeUnit(int codeUnit) {
    return (codeUnit >= 0xD800 && codeUnit <= 0xDFFF) ||
        codeUnit == 0xFE0E ||
        codeUnit == 0xFE0F ||
        (codeUnit >= 0x2300 && codeUnit <= 0x23FF) ||
        (codeUnit >= 0x2600 && codeUnit <= 0x27BF) ||
        (codeUnit >= 0x2B00 && codeUnit <= 0x2BFF);
  }

  static bool _isStrippedControlOrInvisible(
    String input,
    int index,
    int codeUnit,
  ) {
    // 剥离 \r / \n / \t 及全部 C0/C1 控制字符
    if (codeUnit <= 0x1F || (codeUnit >= 0x7F && codeUnit <= 0x9F)) {
      return true;
    }
    // 剥离零宽字符（\u200B, \u200C, \u2060, \uFEFF）与 BiDi 欺骗/方向控制符
    if (codeUnit == 0x061C ||
        codeUnit == 0x200B ||
        codeUnit == 0x200C ||
        codeUnit == 0x200E ||
        codeUnit == 0x200F ||
        (codeUnit >= 0x202A && codeUnit <= 0x202E) ||
        codeUnit == 0x2060 ||
        (codeUnit >= 0x2066 && codeUnit <= 0x2069) ||
        codeUnit == 0xFEFF) {
      return true;
    }
    // 对 \u200D (ZWJ)：仅保留合法 Emoji 扩展字素簇粘合（如 👩‍❤️‍👨），其余零宽场景一律剥离
    if (codeUnit == 0x200D) {
      final bool hasEmojiPrev =
          index > 0 && _isEmojiContextCodeUnit(input.codeUnitAt(index - 1));
      final bool hasEmojiNext =
          index + 1 < input.length &&
          _isEmojiContextCodeUnit(input.codeUnitAt(index + 1));
      return !(hasEmojiPrev && hasEmojiNext);
    }
    return false;
  }

  /// 统一称呼清洗：单趟线性剥离 `\r`/`\n`/`\t`/控制字符/零宽字符/BiDi 欺骗符并折叠连续空白。
  static String sanitizeName(String raw) {
    if (raw.isEmpty) return '';
    final int limit = raw.length > maxInputLength ? maxInputLength : raw.length;
    final StringBuffer out = StringBuffer();
    bool pendingSpace = false;
    int written = 0;

    for (int i = 0; i < limit; i++) {
      final int cu = raw.codeUnitAt(i);
      if (_isStrippedControlOrInvisible(raw, i, cu)) {
        continue;
      }
      if (_isSpaceCodeUnit(cu)) {
        if (written > 0) {
          pendingSpace = true;
        }
        continue;
      }
      if (pendingSpace) {
        if (written >= _maxSanitizedLength) break;
        out.writeCharCode(0x0020);
        written++;
        pendingSpace = false;
      }
      if (written >= _maxSanitizedLength) {
        // 避免在代理对中间截断
        break;
      }
      // 若遇到高代理且紧随低代理，成对写入避免残缺 UTF-16
      if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < limit) {
        final int low = raw.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          if (written + 2 > _maxSanitizedLength) break;
          out.writeCharCode(cu);
          out.writeCharCode(low);
          written += 2;
          i++;
          continue;
        }
      }
      out.writeCharCode(cu);
      written++;
    }
    return out.toString();
  }

  static String? _isolatedConnectorCanonical(String cleaned) {
    for (final (rawToken, canonical) in _tokenOrder) {
      if (cleaned == rawToken) return canonical;
    }
    return null;
  }

  static String _cleanSideName(String raw) {
    final cleaned = sanitizeName(raw);
    if (cleaned.isEmpty || _isolatedConnectorCanonical(cleaned) != null) {
      return '';
    }
    return cleaned;
  }

  /// 若整串仅由连接符与空白构成（如 `"&"` / `"& ·"`），返回首个命中的规范连接符；否则返回 `null`。
  static String? _onlyConnectorsCanonical(String cleaned) {
    String? firstCanonical;
    for (int i = 0; i < cleaned.length; i++) {
      final int cu = cleaned.codeUnitAt(i);
      if (_isSpaceCodeUnit(cu)) continue;
      final String ch = String.fromCharCode(cu);
      final String? canonical = _isolatedConnectorCanonical(ch);
      if (canonical == null) return null;
      firstCanonical ??= canonical;
    }
    return firstCanonical;
  }

  /// 将持久化 `coupleLabel` 解析为 `(selfName, partnerName, connector)`。
  ///
  /// 规则（严格两阶段线性匹配，零动态 `RegExp`）：
  /// 1. 统一清洗控制字符/零宽字符/BiDi 欺骗符并折叠空白；孤立连接符安全回退 `('我', '你', canonical)`；
  /// 2. **第一阶段**：遍历全部连接符，仅匹配两侧均带空格的标准分隔符（完整保护含符号昵称往返，如 `'小满♡ · 阿泽'`、`'迪丽·热巴 与 阿泽'`、`'R&B · 小晚'`）；
  /// 3. **第二阶段**：第一阶段全未命中时回退无空格兼容拆分（保留对中文单名中「与」字及末尾装饰符的安全保护）；
  /// 4. 单名时 `selfName = cleaned`, `partnerName = '你'`, `connector = '&'`；空串兜底 `('我', '你', '&')`。
  static ({String selfName, String partnerName, String connector}) parse(
    String coupleLabel,
  ) {
    final String cleaned = sanitizeName(coupleLabel);
    if (cleaned.isEmpty) {
      return (
        selfName: defaultSelfName,
        partnerName: defaultPartnerName,
        connector: defaultConnector,
      );
    }

    final String? onlyConnector = _onlyConnectorsCanonical(cleaned);
    if (onlyConnector != null) {
      return (
        selfName: defaultSelfName,
        partnerName: defaultPartnerName,
        connector: onlyConnector,
      );
    }

    // 第一阶段：严格匹配两侧均带空格的标准连接符（线性 indexOf + O(1) 空白校验）
    for (final (rawToken, canonical) in _tokenOrder) {
      int searchFrom = 0;
      while (searchFrom < cleaned.length) {
        final int idx = cleaned.indexOf(rawToken, searchFrom);
        if (idx < 0) break;
        final int afterIdx = idx + rawToken.length;
        final bool hasLeadingSpace =
            idx > 0 && _isSpaceCodeUnit(cleaned.codeUnitAt(idx - 1));
        final bool hasTrailingSpace =
            afterIdx < cleaned.length &&
            _isSpaceCodeUnit(cleaned.codeUnitAt(afterIdx));
        if (hasLeadingSpace && hasTrailingSpace) {
          final String left = _cleanSideName(cleaned.substring(0, idx));
          final String right = _cleanSideName(cleaned.substring(afterIdx));
          if (left.isNotEmpty || right.isNotEmpty) {
            return (
              selfName: left.isEmpty ? defaultSelfName : left,
              partnerName: right.isEmpty ? defaultPartnerName : right,
              connector: canonical,
            );
          }
        }
        searchFrom = afterIdx;
      }
    }

    // 第二阶段：回退无空格（或单侧空格）兼容拆分
    for (final (rawToken, canonical) in _tokenOrder) {
      int searchFrom = 0;
      while (searchFrom < cleaned.length) {
        final int idx = cleaned.indexOf(rawToken, searchFrom);
        if (idx < 0) break;
        final int afterIdx = idx + rawToken.length;
        final bool hasLeadingSpace =
            idx > 0 && _isSpaceCodeUnit(cleaned.codeUnitAt(idx - 1));
        final bool hasTrailingSpace =
            afterIdx < cleaned.length &&
            _isSpaceCodeUnit(cleaned.codeUnitAt(afterIdx));
        final String left = _cleanSideName(cleaned.substring(0, idx));
        final String right = _cleanSideName(cleaned.substring(afterIdx));

        if (canonical == '与') {
          // 保护常见单名（如「林与安」「与你同框」）：无空格「与」仅在单侧带空格、默认「我与你」或左右均 >= 2 字时拆分
          if (left.isEmpty || right.isEmpty) {
            searchFrom = afterIdx;
            continue;
          }
          final bool isExplicitSplit =
              hasLeadingSpace ||
              hasTrailingSpace ||
              (left == defaultSelfName && right == defaultPartnerName) ||
              (left.characters.length >= 2 && right.characters.length >= 2);
          if (isExplicitSplit) {
            return (selfName: left, partnerName: right, connector: canonical);
          }
          searchFrom = afterIdx;
          continue;
        }

        if (left.isNotEmpty && right.isNotEmpty) {
          return (selfName: left, partnerName: right, connector: canonical);
        }
        if ((hasLeadingSpace || hasTrailingSpace) &&
            (left.isNotEmpty || right.isNotEmpty)) {
          return (
            selfName: left.isEmpty ? defaultSelfName : left,
            partnerName: right.isEmpty ? defaultPartnerName : right,
            connector: canonical,
          );
        }
        searchFrom = afterIdx;
      }
    }

    return (
      selfName: cleaned,
      partnerName: defaultPartnerName,
      connector: defaultConnector,
    );
  }

  /// 将左右双方称呼与连接符格式化为标准 `coupleLabel`（如 `林晚 · 陈屿` / `我 & 你`）。
  static String format({
    required String selfName,
    required String partnerName,
    String connector = defaultConnector,
  }) {
    final String leftClean = _cleanSideName(selfName);
    final String rightClean = _cleanSideName(partnerName);
    final String left = leftClean.isEmpty ? defaultSelfName : leftClean;
    final String right = rightClean.isEmpty ? defaultPartnerName : rightClean;
    final String rawConn = sanitizeName(connector);
    final String conn = connectors.contains(rawConn)
        ? rawConn
        : (_isolatedConnectorCanonical(rawConn) ?? defaultConnector);
    return '$left $conn $right';
  }

  /// 返回去重非空的双人署名选项列表 `[selfName, partnerName]`，供翻面悄悄话自动切换署名。
  static List<String> authorOptions(String coupleLabel) {
    final parsed = parse(coupleLabel);
    final result = <String>[];
    final selfClean = sanitizeName(parsed.selfName);
    final partnerClean = sanitizeName(parsed.partnerName);
    if (selfClean.isNotEmpty) result.add(selfClean);
    if (partnerClean.isNotEmpty && !result.contains(partnerClean)) {
      result.add(partnerClean);
    }
    return List<String>.unmodifiable(
      result.isEmpty ? const <String>[defaultSelfName] : result,
    );
  }

  /// 返回左侧「我」作为本机默认落款，供时光胶囊与火漆信封默认发件人使用。
  static String primarySender(String coupleLabel) {
    return parse(coupleLabel).selfName;
  }

  /// 提取用于双人扉页藏书票微交叠首字圆章的安全首个字素簇
  /// （基于 `Characters` 完整保护 `'❤️'`/`'🇨🇳'`/`'👩‍❤️‍👨'`/`e\u0301'` 等扩展字素簇）。
  static String monogramOf(String name, {String fallback = defaultSelfName}) {
    final String cleanFallback = sanitizeName(fallback);
    final String safeFallback =
        cleanFallback.isEmpty ? defaultSelfName : cleanFallback;
    final String clean = sanitizeName(name);
    final String source = clean.isEmpty ? safeFallback : clean;
    final Characters chars = source.characters;
    if (chars.isEmpty) {
      return safeFallback.characters.first.toUpperCase();
    }
    return chars.first.toUpperCase();
  }

  /// 提取单人展示名：
  /// - 若原值为空、`'我 & 你'`（含任意连接符的默认双人态）或旧示例占位 `'小满 & 阿泽'`，返回 `'我'`；
  /// - 若用户已自定义左名（如 `'阿墨 & 你'` 或 `'阿墨'`），返回自定义左名 `'阿墨'`。
  static String soloNameOf(String coupleLabel) {
    final String cleaned = sanitizeName(coupleLabel);
    if (cleaned.isEmpty ||
        cleaned == '$defaultSelfName $defaultConnector $defaultPartnerName' ||
        cleaned == '小满 & 阿泽') {
      return defaultSelfName;
    }
    final parsed = parse(cleaned);
    final String selfClean = sanitizeName(parsed.selfName);
    final String partnerClean = sanitizeName(parsed.partnerName);
    if (selfClean.isEmpty ||
        (selfClean == defaultSelfName && partnerClean == defaultPartnerName) ||
        (selfClean == '小满' && partnerClean == '阿泽')) {
      return defaultSelfName;
    }
    return selfClean;
  }

  /// 按单人 / 双人配对状态智能返回当前档案展示称呼：
  /// - `isPaired == false`：仅返回单人称呼（优先 `selfNameOverride`，否则 `soloNameOf(coupleLabel)`；
  ///   若结果为默认 `'我'` 则回落为 [soloFallback]，默认 `'我的画册'`）；
  /// - `isPaired == true`：返回完整双人格式（优先合并覆写名与原连接符）。
  static String displayLabelForMode(
    String coupleLabel, {
    required bool isPaired,
    String? selfNameOverride,
    String? partnerNameOverride,
    String soloFallback = '我的画册',
  }) {
    final parsed = parse(coupleLabel);
    final String cleanSelfCandidate =
        selfNameOverride == null ? '' : _cleanSideName(selfNameOverride);
    final String? cleanSelfOverride =
        cleanSelfCandidate.isNotEmpty ? cleanSelfCandidate : null;
    if (!isPaired) {
      final String solo = cleanSelfOverride ?? soloNameOf(coupleLabel);
      if (solo.isEmpty || solo == defaultSelfName) {
        return soloFallback;
      }
      return solo;
    }
    final String cleanPartnerCandidate =
        partnerNameOverride == null ? '' : _cleanSideName(partnerNameOverride);
    final String? cleanPartnerOverride =
        cleanPartnerCandidate.isNotEmpty ? cleanPartnerCandidate : null;
    return format(
      selfName: cleanSelfOverride ?? parsed.selfName,
      partnerName: cleanPartnerOverride ?? parsed.partnerName,
      connector: parsed.connector,
    );
  }

  static bool _startsWithDuplicateLabel(String subtitle, String label) {
    if (subtitle == label) return true;
    if (!subtitle.startsWith(label)) return false;
    final String rest = subtitle.substring(label.length);
    return rest.startsWith(' · ') ||
        rest.startsWith('·') ||
        rest.startsWith(' ') ||
        rest.startsWith('｜') ||
        rest.startsWith('|') ||
        rest.startsWith('—') ||
        rest.startsWith('-');
  }

  /// 按单人 / 双人状态返回零重复的展示副标题，供拾光页、扉页等处统一复用。
  static String displaySubtitleForMode(
    String coupleLabel, {
    required bool isPaired,
    required String defaultSoloSubtitle,
    required String defaultCoupleSubtitle,
    String? selfNameOverride,
    String? partnerNameOverride,
  }) {
    final String cleanSelfCandidate =
        selfNameOverride == null ? '' : _cleanSideName(selfNameOverride);
    final String? cleanSelfOverride =
        cleanSelfCandidate.isNotEmpty ? cleanSelfCandidate : null;

    if (!isPaired) {
      final String cleanDefault = sanitizeName(defaultSoloSubtitle);
      final String solo = cleanSelfOverride ?? soloNameOf(coupleLabel);
      if (solo.isEmpty || solo == defaultSelfName) {
        return cleanDefault;
      }
      if (cleanDefault.isEmpty) return solo;
      if (_startsWithDuplicateLabel(cleanDefault, solo)) return cleanDefault;
      return '$solo · $cleanDefault';
    }

    final String cleanDefault = sanitizeName(defaultCoupleSubtitle);
    final parsed = parse(coupleLabel);
    final String cleanPartnerCandidate =
        partnerNameOverride == null ? '' : _cleanSideName(partnerNameOverride);
    final String? cleanPartnerOverride =
        cleanPartnerCandidate.isNotEmpty ? cleanPartnerCandidate : null;
    final String effectiveSelf = cleanSelfOverride ?? parsed.selfName;
    final String effectivePartner = cleanPartnerOverride ?? parsed.partnerName;
    if (effectiveSelf == defaultSelfName &&
        effectivePartner == defaultPartnerName) {
      return cleanDefault;
    }
    final String pairLabel = format(
      selfName: effectiveSelf,
      partnerName: effectivePartner,
      connector: parsed.connector,
    );
    if (cleanDefault.isEmpty) return pairLabel;
    if (_startsWithDuplicateLabel(cleanDefault, pairLabel)) return cleanDefault;
    return '$pairLabel · $cleanDefault';
  }
}
