/// 100% 离线轻量中文常用字拼音与首字母检索辅助引擎（严格 `< 60KB`）。
///
/// 覆盖全部 3,755 个 GB2312 国标一级常用汉字、离线地理/视觉词库二级汉字及常见多音字，
/// 支持全拼（`dali` -> 大理）、首字母（`dl` -> 大理、`hb` -> 海边）、前缀边输边搜与中英混合零延迟匹配。
class OfflinePinyinHelper {
  const OfflinePinyinHelper._();

  static Map<int, List<String>>? _runeToPinyins;

  static Map<int, List<String>> get _index => _runeToPinyins ??= _buildIndex();

  static Map<int, List<String>> _buildIndex() {
    final map = <int, List<String>>{};
    for (final entry in _syllableTable.entries) {
      final py = entry.key;
      final single = <String>[py];
      for (final rune in entry.value.runes) {
        map[rune] = single;
      }
    }
    for (final entry in _polyphoneOverrides.entries) {
      final rune = entry.key.runes.first;
      final existing = map[rune];
      if (existing == null) {
        map[rune] = entry.value;
      } else {
        final merged = <String>[...entry.value];
        for (final py in existing) {
          if (!merged.contains(py)) merged.add(py);
        }
        map[rune] = List<String>.unmodifiable(merged);
      }
    }
    return map;
  }

  static bool _isAsciiAlphaNum(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) ||
      (codeUnit >= 0x41 && codeUnit <= 0x5A) ||
      (codeUnit >= 0x61 && codeUnit <= 0x7A);

  static bool _isCjkRune(int rune) =>
      (rune >= 0x4E00 && rune <= 0x9FFF) ||
      (rune >= 0x3400 && rune <= 0x4DBF) ||
      (rune >= 0xF900 && rune <= 0xFAFF);

  static bool _isIgnorableSeparator(int codeUnit) {
    if (codeUnit <= 0x20 || codeUnit == 0x3000) return true;
    return codeUnit == 0x2D || // '-'
        codeUnit == 0x5F || // '_'
        codeUnit == 0x2E || // '.'
        codeUnit == 0xB7 || // '·'
        codeUnit == 0x2F || // '/'
        codeUnit == 0x3A || // ':'
        codeUnit == 0x2C || // ','
        codeUnit == 0xFF0C || // '，'
        codeUnit == 0x3002; // '。'
  }

  static String _normalizeQueryForPinyin(String raw) {
    final buf = StringBuffer();
    for (final rune in raw.toLowerCase().runes) {
      if (_isIgnorableSeparator(rune)) continue;
      buf.writeCharCode(rune);
    }
    return buf.toString();
  }

  /// 返回单个 Unicode 码点的可能无声调小写拼音列表（支持常见多音字）。
  static List<String> pinyinsForRune(int rune) {
    if (_isAsciiAlphaNum(rune)) {
      final lower = (rune >= 0x41 && rune <= 0x5A) ? rune + 32 : rune;
      return <String>[String.fromCharCode(lower)];
    }
    return _index[rune] ?? const <String>[];
  }

  /// 将中文/中英文本转为主全拼小写串（保留 ASCII 字母与数字）。
  static String toFullPinyin(String text) {
    if (text.isEmpty) return '';
    final buf = StringBuffer();
    final idx = _index;
    for (final rune in text.runes) {
      if (_isAsciiAlphaNum(rune)) {
        final lower = (rune >= 0x41 && rune <= 0x5A) ? rune + 32 : rune;
        buf.writeCharCode(lower);
      } else {
        final pys = idx[rune];
        if (pys != null && pys.isNotEmpty) {
          buf.write(pys.first);
        }
      }
    }
    return buf.toString();
  }

  /// 将中文/中英文本转为首字母缩写小写串（如 `'大理'` -> `'dl'`，`'海边日落'` -> `'hbrl'`）。
  static String toInitials(String text) {
    if (text.isEmpty) return '';
    final buf = StringBuffer();
    final idx = _index;
    for (final rune in text.runes) {
      if (_isAsciiAlphaNum(rune)) {
        final lower = (rune >= 0x41 && rune <= 0x5A) ? rune + 32 : rune;
        buf.writeCharCode(lower);
      } else {
        final pys = idx[rune];
        if (pys != null && pys.isNotEmpty && pys.first.isNotEmpty) {
          buf.write(pys.first[0]);
        }
      }
    }
    return buf.toString();
  }

  /// 判断 [text] 是否命中 [query]（支持精确子串、全拼、首字母、前缀与中英混合匹配）。
  static bool matches(String text, String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || text.isEmpty) return false;
    final lowerQuery = trimmed.toLowerCase();
    if (text.toLowerCase().contains(lowerQuery)) return true;
    return findMatchRange(text, trimmed) != null;
  }

  /// 查找 [query] 在 [text] 中的命中区间 `[start, end)`（UTF-16 索引，供 UI 精准高亮）。
  ///
  /// - 优先返回直接子串命中区间；
  /// - 其次执行全拼/首字母/中英混合对齐，命中时返回对应的原汉字切片区间（如 `dl`/`dali` 高亮 `'大理'`）。
  static ({int start, int end})? findMatchRange(String text, String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty || text.isEmpty) return null;
    final lowerQuery = trimmed.toLowerCase();
    final lowerText = text.toLowerCase();
    final directIdx = lowerText.indexOf(lowerQuery);
    if (directIdx >= 0) {
      return (start: directIdx, end: directIdx + lowerQuery.length);
    }

    final compactQuery = _normalizeQueryForPinyin(lowerQuery);
    if (compactQuery.isEmpty) return null;

    // 仅当查询含 ASCII 字母或中英混合且文本含中文时才启用拼音状态机，避免纯中文无谓回溯。
    var hasAsciiLetter = false;
    for (var i = 0; i < compactQuery.length; i++) {
      final cu = compactQuery.codeUnitAt(i);
      if (cu >= 0x61 && cu <= 0x7A) {
        hasAsciiLetter = true;
        break;
      }
    }
    if (!hasAsciiLetter) return null;

    final idx = _index;
    final units = <({int start, int end, String rawLower, List<String> pys, bool isCjk})>[];
    var hasCjk = false;
    for (var i = 0; i < text.length; ) {
      final cu = text.codeUnitAt(i);
      int rune;
      int charLen;
      if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < text.length) {
        final low = text.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          rune = 0x10000 + ((cu - 0xD800) << 10) + (low - 0xDC00);
          charLen = 2;
        } else {
          rune = cu;
          charLen = 1;
        }
      } else {
        rune = cu;
        charLen = 1;
      }
      final end = i + charLen;
      if (!_isIgnorableSeparator(rune)) {
        final isCjk = _isCjkRune(rune);
        if (isCjk) hasCjk = true;
        final rawLower = text.substring(i, end).toLowerCase();
        final pys = isCjk ? (idx[rune] ?? const <String>[]) : const <String>[];
        units.add((start: i, end: end, rawLower: rawLower, pys: pys, isCjk: isCjk));
      }
      i = end;
    }
    if (!hasCjk || units.isEmpty) return null;

    final qLen = compactQuery.length;
    final uLen = units.length;

    // 对每个起始位置执行带失败记忆化的拼音对齐（首字母 / 完整音节 / 末位前缀 / 字面字符）。
    for (var startUnit = 0; startUnit < uLen; startUnit++) {
      // 剪枝：检查首字符能否与 compactQuery[0] 产生任何候选匹配
      final first = units[startUnit];
      final qFirst = compactQuery[0];
      var canStart = first.rawLower == qFirst;
      if (!canStart && first.isCjk) {
        for (final py in first.pys) {
          if (py.isNotEmpty && py[0] == qFirst) {
            canStart = true;
            break;
          }
        }
      }
      if (!canStart) continue;

      final failedStates = <int>{};

      int? matchFrom(int uIdx, int qIdx) {
        if (qIdx >= qLen) return uIdx;
        if (uIdx >= uLen) return null;
        final stateKey = (uIdx << 10) | qIdx;
        if (failedStates.contains(stateKey)) return null;

        final unit = units[uIdx];
        final remaining = qLen - qIdx;

        // 1. 直接字面匹配（支持中英混合，如 `dali古城` 或 `海bian`）
        if (unit.rawLower.length <= remaining &&
            compactQuery.startsWith(unit.rawLower, qIdx)) {
          final res = matchFrom(uIdx + 1, qIdx + unit.rawLower.length);
          if (res != null) return res;
        }

        // 2. 汉字拼音匹配：完整音节 > 末位前缀 > 首字母缩写
        if (unit.isCjk && unit.pys.isNotEmpty) {
          for (final py in unit.pys) {
            if (py.isEmpty) continue;
            // 2a. 完整音节匹配（如 `da` + `li`）
            if (py.length <= remaining && compactQuery.startsWith(py, qIdx)) {
              final res = matchFrom(uIdx + 1, qIdx + py.length);
              if (res != null) return res;
            }
            // 2b. 查询末尾前缀匹配（如 `dal` 边输入边命中 `大理`）
            if (remaining < py.length &&
                py.startsWith(compactQuery.substring(qIdx))) {
              return uIdx + 1;
            }
            // 2c. 首字母缩写匹配（如 `dl` -> `大理`、`hb` -> `海边`）
            if (compactQuery.codeUnitAt(qIdx) == py.codeUnitAt(0)) {
              final res = matchFrom(uIdx + 1, qIdx + 1);
              if (res != null) return res;
            }
          }
        }

        failedStates.add(stateKey);
        return null;
      }

      final endUnitExclusive = matchFrom(startUnit, 0);
      if (endUnitExclusive != null && endUnitExclusive > startUnit) {
        return (
          start: units[startUnit].start,
          end: units[endUnitExclusive - 1].end,
        );
      }
    }
    return null;
  }

  static const Map<String, List<String>> _polyphoneOverrides = <String, List<String>>{
    '丽': <String>['li'],
    '乐': <String>['le', 'yue'],
    '了': <String>['le', 'liao'],
    '仇': <String>['chou', 'qiu'],
    '任': <String>['ren'],
    '传': <String>['chuan', 'zhuan'],
    '佛': <String>['fo', 'fu'],
    '六': <String>['liu', 'lu'],
    '区': <String>['qu', 'ou'],
    '单': <String>['dan', 'shan'],
    '卡': <String>['ka', 'qia'],
    '卷': <String>['juan'],
    '厦': <String>['xia', 'sha'],
    '参': <String>['can', 'shen'],
    '只': <String>['zhi'],
    '台': <String>['tai'],
    '和': <String>['he', 'huo'],
    '咖': <String>['ka', 'ga'],
    '圈': <String>['quan', 'juan'],
    '地': <String>['di', 'de'],
    '奇': <String>['qi', 'ji'],
    '宁': <String>['ning'],
    '差': <String>['cha', 'chai'],
    '弹': <String>['tan', 'dan'],
    '得': <String>['de', 'dei'],
    '拎': <String>['lin', 'ling'],
    '数': <String>['shu'],
    '景': <String>['jing'],
    '曲': <String>['qu'],
    '曾': <String>['ceng', 'zeng'],
    '朝': <String>['zhao', 'chao'],
    '柏': <String>['bai', 'bo'],
    '查': <String>['cha', 'zha'],
    '栖': <String>['qi', 'xi'],
    '校': <String>['xiao', 'jiao'],
    '模': <String>['mo', 'mu'],
    '沈': <String>['shen', 'chen'],
    '泊': <String>['bo', 'po'],
    '燕': <String>['yan'],
    '率': <String>['lv', 'shuai'],
    '番': <String>['fan', 'pan'],
    '的': <String>['de', 'di'],
    '盛': <String>['sheng', 'cheng'],
    '省': <String>['sheng', 'xing'],
    '着': <String>['zhe', 'zhao'],
    '石': <String>['shi', 'dan'],
    '秘': <String>['mi', 'bi'],
    '系': <String>['xi', 'ji'],
    '给': <String>['gei', 'ji'],
    '绿': <String>['lv', 'lu'],
    '色': <String>['se', 'shai'],
    '莞': <String>['guan', 'wan'],
    '落': <String>['luo', 'la'],
    '蔚': <String>['wei', 'yu'],
    '薄': <String>['bao', 'bo'],
    '藏': <String>['cang', 'zang'],
    '蚌': <String>['bang', 'beng'],
    '血': <String>['xue', 'xie'],
    '行': <String>['xing', 'hang'],
    '觉': <String>['jue', 'jiao'],
    '角': <String>['jiao', 'jue'],
    '解': <String>['jie', 'xie'],
    '调': <String>['tiao', 'diao'],
    '过': <String>['guo'],
    '还': <String>['hai', 'huan'],
    '都': <String>['du', 'dou'],
    '重': <String>['chong', 'zhong'],
    '长': <String>['chang', 'zhang'],
    '阿': <String>['a', 'e'],
    '降': <String>['jiang', 'xiang'],
    '露': <String>['lu', 'lou'],
    '鲜': <String>['xian'],
  };

  static const Map<String, String> _syllableTable = <String, String>{
    'a': '啊阿',
    'ai': '埃挨哎唉哀皑癌蔼矮艾碍爱隘',
    'an': '鞍氨安俺按暗岸胺案垵',
    'ang': '肮昂盎',
    'ao': '凹敖熬翱袄傲奥懊澳鳌',
    'ba': '芭捌扒叭吧笆八疤巴拔跋靶把耙坝霸罢爸鲅',
    'bai': '白柏百摆佰败拜稗',
    'ban': '斑班搬扳般颁板版扮拌伴瓣半办绊阪',
    'bang': '邦帮梆榜膀绑棒磅蚌镑傍谤',
    'bao': '苞胞包褒剥薄雹保堡饱宝抱报暴豹鲍爆趵',
    'bei': '杯碑悲卑北辈背贝钡倍狈备惫焙被陂',
    'ben': '奔苯本笨',
    'beng': '崩绷甭泵蹦迸',
    'bi': '逼鼻比鄙笔彼碧蓖蔽毕毙毖币庇痹闭敝弊必辟壁臂避陛',
    'bian': '鞭边编贬扁便变卞辨辩辫遍',
    'biao': '标彪膘表',
    'bie': '鳖憋别瘪',
    'bin': '彬斌濒滨宾摈槟',
    'bing': '兵冰柄丙秉饼炳病并',
    'bo': '玻菠播拨钵波博勃搏铂箔伯帛舶脖膊渤泊驳亳',
    'bu': '捕卜哺补埠不布步簿部怖',
    'ca': '擦',
    'cai': '猜裁材才财睬踩采彩菜蔡',
    'can': '餐参蚕残惭惨灿',
    'cang': '苍舱仓沧藏',
    'cao': '操糙槽曹草',
    'ce': '厕策侧册测',
    'ceng': '层蹭',
    'cha': '插叉茬茶查碴搽察岔差诧猹',
    'chai': '拆柴豺',
    'chan': '搀掺蝉馋谗缠铲产阐颤',
    'chang': '昌猖场尝常长偿肠厂敞畅唱倡',
    'chao': '超抄钞朝嘲潮巢吵炒',
    'che': '车扯撤掣彻澈',
    'chen': '郴臣辰尘晨忱沉陈趁衬',
    'cheng': '撑称城橙成呈乘程惩澄诚承逞骋秤',
    'chi': '吃痴持匙池迟弛驰耻齿侈尺赤翅斥炽敕',
    'chong': '充冲虫崇宠',
    'chou': '抽酬畴踌稠愁筹仇绸瞅丑臭',
    'chu': '初出橱厨躇锄雏滁除楚础储矗搐触处',
    'chuai': '揣',
    'chuan': '川穿椽传船喘串疮钏',
    'chuang': '窗幢床闯创',
    'chui': '吹炊捶锤垂',
    'chun': '春椿醇唇淳纯蠢',
    'chuo': '戳绰',
    'ci': '疵茨磁雌辞慈瓷词此刺赐次祠',
    'cong': '聪葱囱匆从丛',
    'cou': '凑',
    'cu': '粗醋簇促',
    'cuan': '蹿篡窜',
    'cui': '摧崔催脆瘁粹淬翠',
    'cun': '村存寸',
    'cuo': '磋撮搓措挫错厝',
    'da': '搭达答瘩打大',
    'dai': '呆歹傣戴带殆代贷袋待逮怠',
    'dan': '耽担丹单郸掸胆旦氮但惮淡诞弹蛋儋',
    'dang': '当挡党荡档氹',
    'dao': '刀捣蹈倒岛祷导到稻悼道盗',
    'de': '德得的',
    'deng': '蹬灯登等瞪凳邓',
    'di': '堤低滴迪敌笛狄涤翟嫡抵底地蒂第帝弟递缔嘀',
    'dian': '颠掂滇碘点典靛垫电佃甸店惦奠淀殿',
    'diao': '碉叼雕凋刁掉吊钓调',
    'die': '跌爹碟蝶迭谍叠',
    'ding': '丁盯叮钉顶鼎锭定订仃',
    'diu': '丢',
    'dong': '东冬董懂动栋侗恫冻洞兜抖斗陡豆逗痘峒',
    'dou': '都',
    'du': '督毒犊独读堵睹赌杜镀肚度渡妒',
    'duan': '端短锻段断缎',
    'dui': '堆兑队对',
    'dun': '墩吨蹲敦顿囤钝盾遁',
    'duo': '掇哆多夺垛躲朵跺舵剁惰堕',
    'e': '蛾峨鹅俄额讹娥恶厄扼遏鄂饿',
    'en': '恩',
    'er': '而儿耳尔饵洱二贰珥',
    'fa': '发罚筏伐乏阀法珐',
    'fan': '藩帆番翻樊矾钒繁凡烦反返范贩犯饭泛梵',
    'fang': '坊芳方肪房防妨仿访纺放',
    'fei': '菲非啡飞肥匪诽吠肺废沸费翡绯',
    'fen': '芬酚吩氛分纷坟焚汾粉奋份忿愤粪',
    'feng': '丰封枫蜂峰锋风疯烽逢冯缝讽奉凤沣',
    'fo': '佛',
    'fou': '否',
    'fu': '夫敷肤孵扶拂辐幅氟符伏俘服浮涪福袱弗甫抚辅俯釜斧脯腑府腐赴副覆赋复傅付阜父腹负富讣附妇缚咐芙茯',
    'ga': '噶嘎尕',
    'gai': '该改概钙盖溉',
    'gan': '干甘杆柑竿肝赶感秆敢赣',
    'gang': '冈刚钢缸肛纲岗港杠',
    'gao': '篙皋高膏羔糕搞镐稿告',
    'ge': '哥歌搁戈鸽胳疙割革葛格蛤阁隔铬个各',
    'gei': '给',
    'gen': '根跟',
    'geng': '耕更庚羹埂耿梗',
    'gong': '工攻功恭龚供躬公宫弓巩汞拱贡共',
    'gou': '钩勾沟苟狗垢构购够枸',
    'gu': '辜菇咕箍估沽孤姑鼓古蛊骨谷股故顾固雇',
    'gua': '刮瓜剐寡挂褂',
    'guai': '乖拐怪',
    'guan': '棺关官冠观管馆罐惯灌贯莞鹳',
    'guang': '光广逛',
    'gui': '瑰规圭硅归龟闺轨鬼诡癸桂柜跪贵刽',
    'gun': '辊滚棍',
    'guo': '锅郭国果裹过',
    'ha': '哈',
    'hai': '骸孩海氦亥害骇',
    'han': '酣憨邯韩含涵寒函喊罕翰撼捍旱憾悍焊汗汉菡',
    'hang': '夯杭航',
    'hao': '壕嚎豪毫郝好耗号浩',
    'he': '呵喝荷菏核禾和何合盒貉阂河涸赫褐鹤贺',
    'hei': '嘿黑',
    'hen': '痕很狠恨',
    'heng': '哼亨横衡恒',
    'hong': '轰哄烘虹鸿洪宏弘红泓',
    'hou': '喉侯猴吼厚候后',
    'hu': '呼乎忽瑚壶葫胡蝴狐糊湖弧虎唬护互沪户',
    'hua': '花哗华猾滑画划化话桦',
    'huai': '槐徊怀淮坏',
    'huan': '欢环桓还缓换患唤痪豢焕涣宦幻',
    'huang': '荒慌黄磺蝗簧皇凰惶煌晃幌恍谎篁',
    'hui': '灰挥辉徽恢蛔回毁悔慧卉惠晦贿秽会烩汇讳诲绘晖珲',
    'hun': '荤昏婚魂浑混',
    'huo': '豁活伙火获或惑霍货祸',
    'ji': '击圾基机畸稽积箕肌饥迹激讥鸡姬绩缉吉极棘辑籍集及急疾汲即嫉级挤几脊己蓟技冀季伎祭剂悸济寄寂计记既忌际妓继纪矶麂霁',
    'jia': '嘉枷夹佳家加荚颊贾甲钾假稼价架驾嫁伽戛迦岬',
    'jian': '歼监坚尖笺间煎兼肩艰奸缄茧检柬碱硷拣捡简俭剪减荐槛鉴践贱见键箭件健舰剑饯渐溅涧建',
    'jiang': '僵姜将浆江疆蒋桨奖讲匠酱降',
    'jiao': '蕉椒礁焦胶交郊浇骄娇嚼搅铰矫侥脚狡角饺缴绞剿教酵轿较叫窖皎',
    'jie': '揭接皆秸街阶截劫节桔杰捷睫竭洁结解姐戒藉芥界借介疥诫届',
    'jin': '巾筋斤金今津襟紧锦仅谨进靳晋禁近烬浸尽劲缙瑾',
    'jing': '荆兢茎睛晶鲸京惊精粳经井警景颈静境敬镜径痉靖竟竞净婧',
    'jiong': '炯窘',
    'jiu': '揪究纠玖韭久灸九酒厩救旧臼舅咎就疚',
    'ju': '鞠拘狙疽居驹菊局咀矩举沮聚拒据巨具距踞锯俱句惧炬剧橘掬',
    'juan': '捐鹃娟倦眷卷绢',
    'jue': '撅攫抉掘倔爵觉决诀绝',
    'jun': '均菌钧军君峻俊竣浚郡骏',
    'ka': '喀咖卡咯',
    'kai': '开揩楷凯慨',
    'kan': '刊堪勘坎砍看崁',
    'kang': '康慷糠扛抗亢炕',
    'kao': '考拷烤靠',
    'ke': '坷苛柯棵磕颗科壳咳可渴克刻客课',
    'ken': '肯啃垦恳',
    'keng': '坑吭',
    'kong': '空恐孔控崆',
    'kou': '抠口扣寇',
    'ku': '枯哭窟苦酷库裤堀',
    'kua': '夸垮挎跨胯',
    'kuai': '块筷侩快',
    'kuan': '宽款',
    'kuang': '匡筐狂框矿眶旷况',
    'kui': '亏盔岿窥葵奎魁傀馈愧溃',
    'kun': '坤昆捆困',
    'kuo': '括扩廓阔',
    'la': '垃拉喇蜡腊辣啦',
    'lai': '莱来赖',
    'lan': '蓝婪栏拦篮阑兰澜谰揽览懒缆烂滥岚斓',
    'lang': '琅榔狼廊郎朗浪崀阆',
    'lao': '捞劳牢老佬姥酪烙涝崂',
    'le': '勒乐叻',
    'lei': '雷镭蕾磊累儡垒擂肋类泪罍',
    'leng': '棱楞冷',
    'li': '厘梨犁黎篱狸离漓理李里鲤礼莉荔吏栗丽厉励砾历利傈例俐痢立粒沥隶力璃哩',
    'lia': '俩',
    'lian': '联莲连镰廉怜涟帘敛脸链恋炼练',
    'liang': '粮凉梁粱良两辆量晾亮谅',
    'liao': '撩聊僚疗燎寥辽潦了撂镣廖料寮',
    'lie': '列裂烈劣猎',
    'lin': '琳林磷霖临邻鳞淋凛赁吝拎粼',
    'ling': '玲菱零龄铃伶羚凌灵陵岭领另令',
    'liu': '溜琉榴硫馏留刘瘤流柳六',
    'long': '龙聋咙笼窿隆垄拢陇',
    'lou': '楼娄搂篓漏陋',
    'lu': '芦卢颅庐炉掳卤虏鲁麓碌露路赂鹿潞禄录陆戮泸鹭',
    'luan': '峦挛孪滦卵乱銮',
    'lue': '掠略',
    'lun': '抡轮伦仑沦纶论',
    'luo': '萝螺罗逻锣箩骡裸落洛骆络',
    'lv': '驴吕铝侣旅履屡缕虑氯律率滤绿榈',
    'ma': '妈麻玛码蚂马骂嘛吗',
    'mai': '埋买麦卖迈脉',
    'man': '瞒馒蛮满蔓曼慢漫谩',
    'mang': '芒茫盲氓忙莽',
    'mao': '猫茅锚毛矛铆卯茂冒帽貌贸',
    'me': '么',
    'mei': '玫枚梅酶霉煤没眉媒镁每美昧寐妹媚湄莓',
    'men': '门闷们',
    'meng': '萌蒙檬盟锰猛梦孟',
    'mi': '眯醚靡糜迷谜弥米秘觅泌蜜密幂咪',
    'mian': '棉眠绵冕免勉娩缅面',
    'miao': '苗描瞄藐秒渺庙妙喵淼',
    'mie': '蔑灭',
    'min': '民抿皿敏悯闽',
    'ming': '明螟鸣铭名命茗',
    'miu': '谬',
    'mo': '摸摹蘑模膜磨摩魔抹末莫墨默沫漠寞陌茉',
    'mou': '谋牟某',
    'mu': '拇牡亩姆母墓暮幕募慕木目睦牧穆沐',
    'na': '拿哪呐钠那娜纳氖',
    'nai': '乃奶耐奈',
    'nan': '南男难楠',
    'nang': '囊',
    'nao': '挠脑恼闹淖硇瑙',
    'ne': '呢',
    'nei': '馁内',
    'nen': '嫩',
    'neng': '能',
    'ni': '妮霓倪泥尼拟你匿腻逆溺',
    'nian': '蔫拈年碾撵捻念',
    'niang': '娘酿',
    'niao': '鸟尿',
    'nie': '捏聂孽啮镊镍涅',
    'nin': '您',
    'ning': '柠狞凝宁拧泞',
    'niu': '牛扭钮纽',
    'nong': '脓浓农弄',
    'nu': '奴努怒',
    'nuan': '暖',
    'nue': '虐疟',
    'nuo': '挪懦糯诺',
    'nv': '女',
    'o': '哦',
    'ou': '欧鸥殴藕呕偶沤',
    'pa': '啪趴爬帕怕琶',
    'pai': '拍排牌徘湃派',
    'pan': '攀潘盘磐盼畔判叛',
    'pang': '乓庞旁耪胖',
    'pao': '抛咆刨炮袍跑泡',
    'pei': '呸胚培裴赔陪配佩沛',
    'pen': '喷盆',
    'peng': '砰抨烹澎彭蓬棚硼篷膨朋鹏捧碰',
    'pi': '坯砒霹批披劈琵毗啤脾疲皮匹痞僻屁譬',
    'pian': '篇偏片骗',
    'piao': '飘漂瓢票',
    'pie': '撇瞥',
    'pin': '拼频贫品聘',
    'ping': '乒坪苹萍平凭瓶评屏',
    'po': '坡泼颇婆破魄迫粕剖珀鄱',
    'pu': '扑铺仆莆葡菩蒲埔朴圃普浦谱曝瀑',
    'qi': '期欺栖戚妻七凄漆柒沏其棋奇歧畦崎脐齐旗祈祁骑起岂乞企启契砌器气迄弃汽泣讫杞祇碛琪',
    'qia': '掐恰洽',
    'qian': '牵扦钎铅千迁签仟谦乾黔钱钳前潜遣浅谴堑嵌欠歉茜',
    'qiang': '枪呛腔羌墙蔷强抢',
    'qiao': '橇锹敲悄桥瞧乔侨巧鞘撬翘峭俏窍荞',
    'qie': '切茄且怯窃',
    'qin': '钦侵亲秦琴勤芹擒禽寝沁',
    'qing': '青轻氢倾卿清擎晴氰情顷请庆',
    'qiong': '琼穷邛',
    'qiu': '秋丘邱球求囚酋泅',
    'qu': '趋区蛆曲躯屈驱渠取娶龋趣去衢',
    'quan': '圈颧权醛泉全痊拳犬券劝',
    'que': '缺炔瘸却鹊榷确雀',
    'qun': '裙群',
    'ran': '然燃冉染苒',
    'rang': '瓤壤攘嚷让',
    'rao': '饶扰绕',
    're': '惹热',
    'ren': '壬仁人忍韧任认刃妊纫',
    'reng': '扔仍',
    'ri': '日',
    'rong': '戎茸蓉荣融熔溶容绒冗榕',
    'rou': '揉柔肉',
    'ru': '茹蠕儒孺如辱乳汝入褥',
    'ruan': '软阮',
    'rui': '蕊瑞锐睿',
    'run': '闰润',
    'ruo': '若弱',
    'sa': '撒洒萨',
    'sai': '腮鳃塞赛',
    'san': '三叁伞散',
    'sang': '桑嗓丧',
    'sao': '搔骚扫嫂',
    'se': '瑟色涩',
    'sen': '森',
    'seng': '僧',
    'sha': '莎砂杀刹沙纱傻啥煞',
    'shai': '筛晒',
    'shan': '珊苫杉山删煽衫闪陕擅赡膳善汕扇缮',
    'shang': '墒伤商赏晌上尚裳',
    'shao': '梢捎稍烧芍勺韶少哨邵绍',
    'she': '奢赊蛇舌舍赦摄射慑涉社设',
    'shen': '砷申呻伸身深娠绅神沈审婶甚肾慎渗',
    'sheng': '声生甥牲升绳省盛剩胜圣晟',
    'shi': '师失狮施湿诗尸虱十石拾时什食蚀实识史矢使屎驶始式示士世柿事拭誓逝势是嗜噬适仕侍释饰氏市恃室视试',
    'shou': '收手首守寿授售受瘦兽',
    'shu': '蔬枢梳殊抒输叔舒淑疏书赎孰熟薯暑曙署蜀黍鼠属术述树束戍竖墅庶数漱恕',
    'shua': '刷耍',
    'shuai': '摔衰甩帅',
    'shuan': '栓拴',
    'shuang': '霜双爽',
    'shui': '谁水睡税',
    'shun': '吮瞬顺舜',
    'shuo': '说硕朔烁',
    'si': '斯撕嘶思私司丝死肆寺嗣四伺似饲巳',
    'song': '松耸怂颂送宋讼诵凇嵩',
    'sou': '搜艘擞嗽',
    'su': '苏酥俗素速粟僳塑溯宿诉肃',
    'suan': '酸蒜算',
    'sui': '虽隋随绥髓碎岁穗遂隧祟',
    'sun': '孙损笋',
    'suo': '蓑梭唆缩琐索锁所',
    'ta': '塌他它她塔獭挞蹋踏',
    'tai': '胎苔抬台泰酞太态汰',
    'tan': '坍摊贪瘫滩坛檀痰潭谭谈坦毯袒碳探叹炭昙',
    'tang': '汤塘搪堂棠膛唐糖倘躺淌趟烫',
    'tao': '掏涛滔绦萄桃逃淘陶讨套',
    'te': '特',
    'teng': '藤腾疼誊滕',
    'ti': '梯剔踢锑提题蹄啼体替嚏惕涕剃屉',
    'tian': '天添填田甜恬舔腆',
    'tiao': '挑条迢眺跳',
    'tie': '贴铁帖',
    'ting': '厅听烃汀廷停亭庭挺艇町',
    'tong': '通桐酮瞳同铜彤童桶捅筒统痛',
    'tou': '偷投头透',
    'tu': '凸秃突图徒途涂屠土吐兔',
    'tuan': '湍团',
    'tui': '推颓腿蜕褪退',
    'tun': '吞屯臀',
    'tuo': '拖托脱鸵陀驮驼椭妥拓唾',
    'wa': '挖哇蛙洼娃瓦袜',
    'wai': '歪外',
    'wan': '豌弯湾玩顽丸烷完碗挽晚皖惋宛婉万腕',
    'wang': '汪王亡枉网往旺望忘妄',
    'wei': '威巍微危韦违桅围唯惟为潍维苇萎委伟伪尾纬未蔚味畏胃喂魏位渭谓尉慰卫涠薇',
    'wen': '瘟温蚊文闻纹吻稳紊问雯',
    'weng': '嗡翁瓮',
    'wo': '挝蜗涡窝我斡卧握沃',
    'wu': '巫呜钨乌污诬屋无芜梧吾吴毋武五捂午舞伍侮坞戊雾晤物勿务悟误婺蜈',
    'xi': '昔熙析西硒矽晰嘻吸锡牺稀息希悉膝夕惜熄烯溪汐犀檄袭席习媳喜铣洗系隙戏细禧曦',
    'xia': '瞎虾匣霞辖暇峡侠狭下厦夏吓',
    'xian': '掀锨先仙鲜纤咸贤衔舷闲涎弦嫌显险现献县腺馅羡宪陷限线岘暹',
    'xiang': '相厢镶香箱襄湘乡翔祥详想响享项巷橡像向象',
    'xiao': '萧硝霄削哮嚣销消宵淆晓小孝校肖啸笑效',
    'xie': '楔些歇蝎鞋协挟携邪斜胁谐写械卸蟹懈泄泻谢屑榭',
    'xin': '薪芯锌欣辛新忻心信衅馨',
    'xing': '星腥猩惺兴刑型形邢行醒幸杏性姓',
    'xiong': '兄凶胸匈汹雄熊',
    'xiu': '休修羞朽嗅锈秀袖绣',
    'xu': '墟戌需虚嘘须徐许蓄酗叙旭序畜恤絮婿绪续',
    'xuan': '轩喧宣悬旋玄选癣眩绚',
    'xue': '靴薛学穴雪血',
    'xun': '勋熏循旬询寻驯巡殉汛训讯逊迅巽浔蟳薰',
    'ya': '压押鸦鸭呀丫芽牙蚜崖衙涯雅哑亚讶琊',
    'yan': '焉咽阉烟淹盐严研蜒岩延言颜阎炎沿奄掩眼衍演艳堰燕厌砚雁唁彦焰宴谚验妍',
    'yang': '殃央鸯秧杨扬佯疡羊洋阳氧仰痒养样漾',
    'yao': '邀腰妖瑶摇尧遥窑谣姚咬舀药要耀',
    'ye': '椰噎耶爷野冶也页掖业叶曳腋夜液',
    'yi': '一壹医揖铱依伊衣颐夷遗移仪胰疑沂宜姨彝椅蚁倚已乙矣以艺抑易邑屹亿役臆逸肄疫亦裔意毅忆义益溢诣议谊译异翼翌绎怡',
    'yin': '茵荫因殷音阴姻吟银淫寅饮尹引隐印',
    'ying': '英樱婴鹰应缨莹萤营荧蝇迎赢盈影颖硬映',
    'yo': '哟',
    'yong': '拥佣臃痈庸雍踊蛹咏泳涌永恿勇用俑',
    'you': '幽优悠忧尤由邮铀犹油游酉有友右佑釉诱又幼柚',
    'yu': '迂淤于盂榆虞愚舆余俞逾鱼愉渝渔隅予娱雨与屿禹宇语羽玉域芋郁吁遇喻峪御愈欲狱育誉浴寓裕预豫驭嵛阈昱',
    'yuan': '鸳渊冤元垣袁原援辕园员圆猿源缘远苑愿怨院鼋鸢',
    'yue': '曰约越跃钥岳粤月悦阅',
    'yun': '耘云郧匀陨允运蕴酝晕韵孕昀',
    'za': '匝砸杂',
    'zai': '栽哉灾宰载再在',
    'zan': '咱攒暂赞',
    'zang': '赃脏葬',
    'zao': '遭糟凿藻枣早澡蚤躁噪造皂灶燥',
    'ze': '责择则泽',
    'zei': '贼',
    'zen': '怎',
    'zeng': '增憎曾赠',
    'zha': '扎喳渣札轧铡闸眨栅榨咋乍炸诈',
    'zhai': '摘斋宅窄债寨',
    'zhan': '瞻毡詹粘沾盏斩辗崭展蘸栈占战站湛绽',
    'zhang': '樟章彰漳张掌涨杖丈帐账仗胀瘴障',
    'zhao': '招昭找沼赵照罩兆肇召',
    'zhe': '遮折哲蛰辙者锗蔗这浙',
    'zhen': '珍斟真甄砧臻贞针侦枕疹诊震振镇阵圳榛',
    'zheng': '蒸挣睁征狰争怔整拯正政帧症郑证',
    'zhi': '芝枝支吱蜘知肢脂汁之织职直植殖执值侄址指止趾只旨纸志挚掷至致置帜峙制智秩稚质炙痔滞治窒栀',
    'zhong': '中盅忠钟衷终种肿重仲众',
    'zhou': '舟周州洲诌粥轴肘帚咒皱宙昼骤',
    'zhu': '珠株蛛朱猪诸诛逐竹烛煮拄瞩嘱主著柱助蛀贮铸筑住注祝驻渚',
    'zhua': '抓爪',
    'zhuai': '拽',
    'zhuan': '专砖转撰赚篆',
    'zhuang': '桩庄装妆撞壮状',
    'zhui': '椎锥追赘坠缀棰',
    'zhun': '谆准',
    'zhuo': '捉拙卓桌琢茁酌啄着灼浊',
    'zi': '兹咨资姿滋淄孜紫仔籽滓子自渍字梓',
    'zong': '鬃棕踪宗综总纵',
    'zou': '邹走奏揍',
    'zu': '租足卒族祖诅阻组',
    'zuan': '钻纂',
    'zui': '嘴醉最罪',
    'zun': '尊遵樽',
    'zuo': '昨左佐柞做作坐座',
  };
}
