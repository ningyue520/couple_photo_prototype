/// 双人档案落款解析与格式化纯工具类。
///
/// 统一支持 4 枚克制连接符：`&`、`·`、`与`、`♡`，
/// 100% 向下兼容既有 `library_state.json` 单字符串 `coupleLabel` 持久化格式。
class CoupleLabelParser {
  const CoupleLabelParser._();

  static const String defaultSelfName = '我';
  static const String defaultPartnerName = '你';
  static const String defaultConnector = '&';

  static const List<String> connectors = <String>['&', '·', '与', '♡'];

  /// 将持久化 `coupleLabel` 解析为 `(selfName, partnerName, connector)`。
  ///
  /// 规则：
  /// - 优先按显式符号连接符（`&`/`＆` → `♡`/`♥` → `·`/`•` → `与`）拆分，避免误拆姓名中的「与」字；
  /// - 单名时 `selfName = trimmed`, `partnerName = '你'`, `connector = '&'`；
  /// - 空串兜底 `('我', '你', '&')`。
  static ({String selfName, String partnerName, String connector}) parse(
    String coupleLabel,
  ) {
    final trimmed = coupleLabel.trim();
    if (trimmed.isEmpty) {
      return (
        selfName: defaultSelfName,
        partnerName: defaultPartnerName,
        connector: defaultConnector,
      );
    }

    const tokenOrder = <(String, String)>[
      ('&', '&'),
      ('＆', '&'),
      ('♡', '♡'),
      ('♥', '♡'),
      ('·', '·'),
      ('•', '·'),
      ('与', '与'),
    ];

    for (final (rawToken, canonical) in tokenOrder) {
      // 优先匹配两侧有空格的分隔符（特别是中文「与」，如「小安 与 小屿」）
      final spacedPattern = RegExp('\\s+${RegExp.escape(rawToken)}\\s+');
      final spacedMatch = spacedPattern.firstMatch(trimmed);
      if (spacedMatch != null) {
        final left = trimmed.substring(0, spacedMatch.start).trim();
        final right = trimmed.substring(spacedMatch.end).trim();
        if (left.isNotEmpty || right.isNotEmpty) {
          return (
            selfName: left.isEmpty ? defaultSelfName : left,
            partnerName: right.isEmpty ? defaultPartnerName : right,
            connector: canonical,
          );
        }
      }
      final idx = trimmed.indexOf(rawToken);
      if (idx >= 0) {
        final left = trimmed.substring(0, idx).trim();
        final right = trimmed.substring(idx + rawToken.length).trim();
        // 对无空格的「与」，要求左右均非空才视为连接符（防止「与你同框」被误拆时也能合理切分「林与陈」）
        if (canonical == '与' && (left.isEmpty || right.isEmpty)) {
          continue;
        }
        if (left.isNotEmpty || right.isNotEmpty) {
          return (
            selfName: left.isEmpty ? defaultSelfName : left,
            partnerName: right.isEmpty ? defaultPartnerName : right,
            connector: canonical,
          );
        }
      }
    }

    return (
      selfName: trimmed,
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
    final left = selfName.trim().isEmpty ? defaultSelfName : selfName.trim();
    final right = partnerName.trim().isEmpty
        ? defaultPartnerName
        : partnerName.trim();
    final conn = connectors.contains(connector.trim())
        ? connector.trim()
        : defaultConnector;
    return '$left $conn $right';
  }

  /// 返回去重非空的双人署名选项列表 `[selfName, partnerName]`，供翻面悄悄话自动切换署名。
  static List<String> authorOptions(String coupleLabel) {
    final parsed = parse(coupleLabel);
    final result = <String>[];
    final selfClean = parsed.selfName.trim();
    final partnerClean = parsed.partnerName.trim();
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

  /// 提取用于双人扉页藏书票微交叠首字圆章的安全首个字符（完整支持中文与代理对字符）。
  static String monogramOf(String name, {String fallback = defaultSelfName}) {
    final clean = name.trim();
    final source = clean.isEmpty ? fallback : clean;
    final iter = source.runes.iterator;
    if (!iter.moveNext()) return fallback;
    final first = String.fromCharCode(iter.current);
    return first.toUpperCase();
  }
}
