import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../models/album_model.dart';

/// 离线地理城市条目（零地图 SDK、零联网）。
@immutable
class OfflineGeoCity {
  const OfflineGeoCity({
    required this.name,
    required this.province,
    required this.country,
    required this.latitude,
    required this.longitude,
    this.aliases = const <String>[],
  });

  final String name;
  final String province;
  final String country;
  final double latitude;
  final double longitude;
  final List<String> aliases;

  bool get isChina => country == '中国';

  String get displayRegion => isChina ? province : country;

  String get displayLabel => isChina
      ? (province == name ? name : '$province · $name')
      : '$country · $name';
}

/// 中国 34 省级行政区精简矢量轮廓（真实经纬度多边形，归一化投影至画布）。
@immutable
class OfflineProvinceOutline {
  const OfflineProvinceOutline({
    required this.name,
    required this.shortName,
    required this.centerLat,
    required this.centerLng,
    required this.rings,
  });

  final String name;
  final String shortName;
  final double centerLat;
  final double centerLng;

  /// 每个环由 `[lat, lng]` 经纬度顶点序列组成。
  final List<List<(double, double)>> rings;
}

/// 单张照片的离线地理匹配结果。
@immutable
class ResolvedPhotoGeo {
  const ResolvedPhotoGeo({
    required this.city,
    required this.province,
    required this.country,
    required this.latitude,
    required this.longitude,
    required this.source,
  });

  final String city;
  final String province;
  final String country;
  final double latitude;
  final double longitude;

  /// `'manual'` / `'gps'` / `'location'`
  final String source;

  bool get isChina => country == '中国';
}

/// `< 40KB` 100% 离线地理目录：中国 34 省级行政区精简矢量轮廓 + ~380 个国内外城市坐标与别名表。
class OfflineGeoCatalog {
  OfflineGeoCatalog._();

  static const double chinaMinLng = 73.0;
  static const double chinaMaxLng = 135.5;
  static const double chinaMinLat = 17.8;
  static const double chinaMaxLat = 53.8;

  static const Set<String> _ignoredLocationTokens = <String>{
    '',
    '此刻',
    '当下',
    '本地',
    '相册',
    '未知',
    '未知地点',
    '日常',
    '家里',
    '路上',
    '随拍',
    '回忆',
  };

  static List<OfflineGeoCity>? _cachedCities;
  static Map<String, OfflineGeoCity>? _cityByName;
  static List<({String token, RegExp? pattern, OfflineGeoCity city})>?
  _aliasIndex;
  static List<OfflineProvinceOutline>? _cachedProvinces;
  static final Map<String, OfflineGeoCity?> _locCache =
      <String, OfflineGeoCity?>{};
  static const int _maxLocCache = 512;

  static ({double x, double y}) projectChinaLatLng(double lat, double lng) {
    final x = ((lng - chinaMinLng) / (chinaMaxLng - chinaMinLng)).clamp(0.0, 1.0);
    final y = (1.0 - (lat - chinaMinLat) / (chinaMaxLat - chinaMinLat)).clamp(0.0, 1.0);
    return (x: x, y: y);
  }

  static List<OfflineGeoCity> get cities => _cachedCities ??= _parseCities();

  static List<OfflineProvinceOutline> get chinaProvinces =>
      _cachedProvinces ??= _buildChinaProvinces();

  static Map<String, OfflineGeoCity> get _byNameMap {
    if (_cityByName != null) return _cityByName!;
    final map = <String, OfflineGeoCity>{};
    for (final c in cities) {
      map[c.name] = c;
    }
    return _cityByName = map;
  }

  static List<({String token, RegExp? pattern, OfflineGeoCity city})>
  get _sortedAliasIndex {
    if (_aliasIndex != null) return _aliasIndex!;
    final entries = <({String token, RegExp? pattern, OfflineGeoCity city})>[];
    void addToken(String token, OfflineGeoCity city) {
      if (token.length <= 1) return;
      final pattern = _isAsciiWord(token)
          ? RegExp('(^|[^a-z])${RegExp.escape(token)}(\$|[^a-z])')
          : null;
      entries.add((token: token, pattern: pattern, city: city));
    }
    for (final city in cities) {
      addToken(city.name.toLowerCase(), city);
      for (final alias in city.aliases) {
        addToken(alias.trim().toLowerCase(), city);
      }
    }
    entries.sort((a, b) => b.token.length.compareTo(a.token.length));
    return _aliasIndex = entries;
  }

  /// 统一离线地理归因：优先手动补选 `resolvedCity` → EXIF GPS 最近邻 → 手写 `location` 文本匹配。
  static ResolvedPhotoGeo? resolvePhoto(PhotoItem photo) {
    final manualCity = photo.resolvedCity?.trim();
    if (manualCity != null && manualCity.isNotEmpty) {
      final matched = findByName(manualCity);
      if (matched != null) {
        return ResolvedPhotoGeo(
          city: matched.name,
          province: photo.resolvedProvince?.trim().isNotEmpty == true
              ? photo.resolvedProvince!.trim()
              : matched.province,
          country: matched.country,
          latitude: photo.hasGpsCoordinates ? photo.latitude! : matched.latitude,
          longitude: photo.hasGpsCoordinates
              ? photo.longitude!
              : matched.longitude,
          source: 'manual',
        );
      }
      final fallbackProvince =
          photo.resolvedProvince?.trim().isNotEmpty == true
          ? photo.resolvedProvince!.trim()
          : '海外/其他';
      return ResolvedPhotoGeo(
        city: manualCity,
        province: fallbackProvince,
        country: _isChinaProvinceName(fallbackProvince) ? '中国' : fallbackProvince,
        latitude: photo.hasGpsCoordinates ? photo.latitude! : 35.0,
        longitude: photo.hasGpsCoordinates ? photo.longitude! : 105.0,
        source: 'manual',
      );
    }

    if (photo.hasGpsCoordinates) {
      final byGps = resolveFromLatLng(photo.latitude!, photo.longitude!);
      if (byGps != null) {
        return ResolvedPhotoGeo(
          city: byGps.name,
          province: byGps.province,
          country: byGps.country,
          latitude: photo.latitude!,
          longitude: photo.longitude!,
          source: 'gps',
        );
      }
    }

    final byLocation = resolveFromLocationText(photo.location);
    if (byLocation != null) {
      return ResolvedPhotoGeo(
        city: byLocation.name,
        province: byLocation.province,
        country: byLocation.country,
        latitude: byLocation.latitude,
        longitude: byLocation.longitude,
        source: 'location',
      );
    }
    return null;
  }

  /// 按精确城市名查找。
  static OfflineGeoCity? findByName(String name) {
    final clean = name.trim();
    if (clean.isEmpty) return null;
    final direct = _byNameMap[clean];
    if (direct != null) return direct;
    if (clean.endsWith('市') && clean.length > 2) {
      return _byNameMap[clean.substring(0, clean.length - 1)];
    }
    return null;
  }

  /// 按 GPS 经纬度离线反查最近城市（阈值 `maxDistanceKm = 180km`）。
  static OfflineGeoCity? resolveFromLatLng(
    double latitude,
    double longitude, {
    double maxDistanceKm = 180.0,
  }) {
    if (!latitude.isFinite ||
        !longitude.isFinite ||
        latitude.abs() > 90.0 ||
        longitude.abs() > 180.0 ||
        (latitude.abs() < 0.001 && longitude.abs() < 0.001)) {
      return null;
    }
    OfflineGeoCity? best;
    var bestKm = double.infinity;
    for (final city in cities) {
      // 粗筛 bounding box 提速
      if ((city.latitude - latitude).abs() > 3.5) continue;
      final km = _haversineKm(
        latitude,
        longitude,
        city.latitude,
        city.longitude,
      );
      if (km < bestKm) {
        bestKm = km;
        best = city;
      }
    }
    if (best != null && bestKm <= maxDistanceKm) {
      return best;
    }
    return null;
  }

  static OfflineGeoCity? resolveFromLocationText(String rawLocation) {
    final n = rawLocation.trim().toLowerCase();
    if (n.isEmpty || _ignoredLocationTokens.contains(n)) return null;
    if (_locCache.containsKey(n)) {
      final hit = _locCache.remove(n);
      _locCache[n] = hit;
      return hit;
    }
    OfflineGeoCity? matched;
    for (final e in _sortedAliasIndex) {
      final p = e.pattern;
      if (p != null ? p.hasMatch(n) : n.contains(e.token)) {
        matched = e.city;
        break;
      }
    }
    if (_locCache.length >= _maxLocCache) _locCache.remove(_locCache.keys.first);
    _locCache[n] = matched;
    return matched;
  }

  /// 供「秘密角落」手动补选城市搜索使用。
  static List<OfflineGeoCity> searchCities(String query, {int limit = 24}) {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) {
      return cities.take(limit).toList(growable: false);
    }
    final exact = <OfflineGeoCity>[];
    final partial = <OfflineGeoCity>[];
    for (final city in cities) {
      final nameLow = city.name.toLowerCase();
      final provLow = city.province.toLowerCase();
      final countryLow = city.country.toLowerCase();
      if (nameLow == clean) {
        exact.add(city);
        continue;
      }
      if (nameLow.contains(clean) ||
          provLow.contains(clean) ||
          countryLow.contains(clean) ||
          city.aliases.any((a) => a.toLowerCase().contains(clean))) {
        partial.add(city);
      }
    }
    return <OfflineGeoCity>[...exact, ...partial]
        .take(limit)
        .toList(growable: false);
  }

  static bool _isChinaProvinceName(String province) {
    for (final p in chinaProvinces) {
      if (p.name == province || p.shortName == province) return true;
    }
    return false;
  }

  static bool _isAsciiWord(String text) {
    for (var i = 0; i < text.length; i++) {
      final code = text.codeUnitAt(i);
      if (code > 127) return false;
    }
    return true;
  }

  static double _haversineKm(
    double lat1,
    double lng1,
    double lat2,
    double lng2,
  ) {
    const earthRadiusKm = 6371.0;
    final dLat = _deg2Rad(lat2 - lat1);
    final dLng = _deg2Rad(lng2 - lng1);
    final a =
        math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_deg2Rad(lat1)) *
            math.cos(_deg2Rad(lat2)) *
            math.sin(dLng / 2) *
            math.sin(dLng / 2);
    final c = 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
    return earthRadiusKm * c;
  }

  static double _deg2Rad(double deg) => deg * math.pi / 180.0;

  static List<OfflineGeoCity> _parseCities() {
    final result = <OfflineGeoCity>[];
    final lines = _compactCityData.split('\n');
    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final parts = line.split('|');
      if (parts.length < 5) continue;
      final lat = double.tryParse(parts[3]);
      final lng = double.tryParse(parts[4]);
      if (lat == null || lng == null) continue;
      final aliases = parts.length > 5 && parts[5].trim().isNotEmpty
          ? parts[5]
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(growable: false)
          : const <String>[];
      result.add(
        OfflineGeoCity(
          name: parts[0].trim(),
          province: parts[1].trim(),
          country: parts[2].trim().isEmpty ? '中国' : parts[2].trim(),
          latitude: lat,
          longitude: lng,
          aliases: aliases,
        ),
      );
    }
    return List<OfflineGeoCity>.unmodifiable(result);
  }

  static List<OfflineProvinceOutline> _buildChinaProvinces() {
    final out = <OfflineProvinceOutline>[];
    for (final raw in _compactChinaProvinceOutlines.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      final parts = line.split('|');
      if (parts.length < 5) continue;
      final name = parts[0].trim();
      final shortName = parts[1].trim();
      final cLat = double.tryParse(parts[2]) ?? 35.0;
      final cLng = double.tryParse(parts[3]) ?? 105.0;
      final rings = <List<(double, double)>>[];
      for (final ringStr in parts[4].split(';')) {
        final pts = <(double, double)>[];
        for (final pair in ringStr.trim().split(' ')) {
          final coords = pair.split(',');
          if (coords.length != 2) continue;
          final lat = double.tryParse(coords[0]);
          final lng = double.tryParse(coords[1]);
          if (lat != null && lng != null) {
            pts.add((lat, lng));
          }
        }
        if (pts.length >= 3) {
          rings.add(List<(double, double)>.unmodifiable(pts));
        }
      }
      if (rings.isNotEmpty) {
        out.add(
          OfflineProvinceOutline(
            name: name,
            shortName: shortName,
            centerLat: cLat,
            centerLng: cLng,
            rings: List<List<(double, double)>>.unmodifiable(rings),
          ),
        );
      }
    }
    return List<OfflineProvinceOutline>.unmodifiable(out);
  }

  /// 34 省级行政区精简经纬度轮廓：`省名|简称|中心lat|中心lng|lat,lng lat,lng ...`
  static const String _compactChinaProvinceOutlines = '''
黑龙江|黑|47.8|127.8|53.3,121.2 53.5,124.2 51.4,126.9 49.4,129.6 48.4,134.8 45.2,133.2 44.0,131.0 44.3,128.8 45.8,125.0 47.6,123.5 50.2,121.5
吉林|吉|43.7|126.2|45.8,123.2 45.2,126.2 44.2,129.2 43.2,131.1 41.9,128.2 41.1,126.2 42.1,124.4 43.7,123.5 44.8,122.0
辽宁|辽|41.3|122.6|43.2,123.8 42.1,125.5 40.0,124.4 38.8,121.4 40.6,122.2 40.2,120.2 41.3,119.2 42.3,121.6
内蒙古|蒙|43.8|113.8|53.1,121.0 50.2,121.4 47.5,123.4 44.8,121.9 43.2,123.6 42.2,120.0 41.2,115.6 40.2,111.5 39.2,107.0 38.0,104.0 40.2,99.0 42.4,97.5 42.8,104.0 44.5,111.8 46.8,119.8 49.8,117.5
新疆|新|41.8|85.2|49.1,87.4 47.2,90.5 44.0,96.2 40.0,92.8 36.2,89.8 35.2,79.8 37.2,75.0 39.6,73.6 42.2,79.8 45.2,82.0 47.8,85.2
西藏|藏|31.6|88.4|35.8,80.0 36.2,89.8 32.8,92.2 31.8,98.6 28.4,98.2 27.6,92.0 27.9,85.8 30.2,80.8 33.4,78.8
青海|青|35.6|96.2|39.2,94.0 38.2,101.8 35.6,102.8 33.0,101.6 31.8,97.2 33.0,92.2 36.2,89.8 38.4,90.6
甘肃|甘|37.8|101.2|42.5,97.0 40.2,99.0 38.2,104.2 37.2,108.5 34.4,106.8 32.6,104.8 34.6,102.4 37.5,102.0 39.4,98.6 40.6,93.2
宁夏|宁|37.3|106.1|39.3,106.6 38.0,107.5 35.4,106.4 36.2,105.2 37.8,104.6
陕西|陕|35.4|108.9|39.5,110.8 37.2,110.6 34.4,110.5 32.1,109.6 32.6,105.8 34.6,106.4 37.4,107.8 39.2,108.8
山西|晋|37.6|112.3|40.6,114.2 38.2,113.8 35.2,113.2 34.7,110.4 37.2,110.6 39.6,111.2
河北|冀|39.2|115.6|42.5,117.4 40.1,119.8 38.4,117.8 36.2,115.0 36.6,113.8 39.6,114.2 41.8,114.8
北京|京|40.1|116.4|40.9,116.4 40.3,117.4 39.5,116.8 39.6,115.6 40.4,115.8
天津|津|39.2|117.3|40.1,117.4 39.2,118.0 38.6,117.4 39.2,116.8
山东|鲁|36.4|118.2|38.1,118.2 37.5,122.6 36.0,120.5 34.9,119.2 34.5,116.0 36.2,115.0 37.6,116.6
河南|豫|33.9|113.6|36.2,114.6 34.8,116.5 32.0,115.6 32.2,111.6 34.5,110.5 35.6,112.6
江苏|苏|32.9|119.6|35.0,119.2 33.6,120.8 31.8,121.8 31.0,120.4 31.8,118.4 34.4,116.5
上海|沪|31.2|121.5|31.6,121.4 31.2,122.0 30.7,121.5 31.1,121.0
安徽|皖|31.9|117.2|34.4,116.6 33.4,118.6 31.0,119.6 29.5,118.2 30.0,116.0 32.6,115.0
湖北|鄂|31.0|112.3|33.2,110.4 32.0,114.6 29.8,116.0 29.2,113.2 29.8,109.2 31.8,109.6
浙江|浙|29.2|120.2|31.0,120.4 30.2,122.2 28.0,121.4 27.2,120.4 28.2,118.4 30.0,118.6
江西|赣|27.6|115.8|29.8,116.0 29.0,118.4 26.2,116.8 24.5,115.2 25.8,113.8 28.6,113.8
湖南|湘|27.6|111.7|29.8,113.4 27.6,114.0 25.0,113.2 25.4,111.0 27.0,109.2 29.6,109.4
福建|闽|26.1|118.0|28.1,120.2 26.4,119.8 24.4,118.2 23.6,117.2 25.4,116.0 27.6,117.2
广东|粤|23.3|113.4|25.4,113.6 24.2,116.8 22.8,116.4 21.8,113.0 20.2,110.2 21.8,109.8 24.0,111.4
广西|桂|23.8|108.8|26.0,111.0 24.0,111.5 21.6,109.8 21.5,108.0 22.8,106.4 24.8,104.8 25.8,107.6
海南|琼|19.2|109.8|20.1,110.4 19.2,110.8 18.2,109.5 19.2,108.7
重庆|渝|30.0|107.6|31.8,109.6 29.4,109.2 28.6,106.6 29.8,105.4 31.4,107.8
四川|川|30.6|102.8|34.2,102.6 32.4,106.8 29.4,105.6 26.4,102.6 28.0,99.2 31.6,98.6 33.4,99.8
贵州|贵|26.8|106.7|29.0,107.6 27.8,109.2 25.4,108.6 24.8,105.0 27.0,103.8 28.4,105.8
云南|云|25.0|101.5|28.8,99.0 27.6,104.6 23.6,105.8 21.4,101.6 22.4,99.0 24.8,97.8 27.8,98.4
香港|港|22.3|114.2|22.5,114.0 22.5,114.4 22.2,114.4 22.2,113.9
澳门|澳|22.2|113.5|22.24,113.50 22.24,113.62 22.10,113.62 22.10,113.50
台湾|台|23.7|121.0|25.3,121.6 24.2,121.9 22.0,120.8 23.2,120.1 24.8,120.8
''';

  /// ~380 个国内外城市离线坐标与别名表：`城市|省/州|国家|lat|lng|别名1,别名2...`
  static const String _compactCityData = '''
北京|北京||39.90|116.40|beijing,帝都,故宫,天安门,颐和园,什刹海,南锣鼓巷,三里屯,长城,八达岭,环球影城
上海|上海||31.23|121.47|shanghai,魔都,外滩,陆家嘴,迪士尼,武康路,安福路,静安,徐汇,崇明
天津|天津||39.08|117.20|tianjin,五大道,意风区,天津之眼,滨海
重庆|重庆||29.56|106.55|chongqing,山城,洪崖洞,解放碑,磁器口,李子坝,南山,武隆,仙女山
广州|广东||23.12|113.26|guangzhou,羊城,广州塔,小蛮腰,沙面,永庆坊,珠江,长隆,天河,越秀
深圳|广东||22.54|114.05|shenzhen,南山,福田,大梅沙,较场尾,桔钓沙,深圳湾,世界之窗,盐田
珠海|广东||22.27|113.57|zhuhai,日月贝,情侣路,长隆海洋王国,桂山岛,东澳岛,外伶仃岛
佛山|广东||23.02|113.12|顺德,清晖园,岭南天地,祖庙
东莞|广东||23.02|113.75|松山湖
中山|广东||22.51|113.39
惠州|广东||23.11|114.41|双月湾,巽寮湾,罗浮山,西湖
江门|广东||22.57|113.08|开平,碉楼,赤坎
肇庆|广东||23.04|112.46|七星岩,鼎湖山
汕头|广东||23.35|116.68|南澳岛,小公园,潮汕
潮州|广东||23.65|116.62|牌坊街,广济桥
揭阳|广东||23.55|116.37
湛江|广东||21.27|110.35|硇洲岛
茂名|广东||21.66|110.92
阳江|广东||21.85|111.98|海陵岛
清远|广东||23.68|113.05|古龙峡,英西峰林
韶关|广东||24.81|113.59|丹霞山
梅州|广东||24.28|116.12
河源|广东||23.74|114.70|万绿湖
汕尾|广东||22.78|115.37|红海湾,金町湾
云浮|广东||22.91|112.04
杭州|浙江||30.27|120.15|hangzhou,西湖,灵隐寺,西溪,千岛湖,雷峰塔,钱塘江,良渚
宁波|浙江||29.86|121.54|东钱湖,象山,老外滩
温州|浙江||27.99|120.70|雁荡山,楠溪江,南麂岛
嘉兴|浙江||30.74|120.75|乌镇,西塘,南湖
湖州|浙江||30.89|120.08|莫干山,南浔,安吉
绍兴|浙江||30.03|120.58|鲁迅故里,安昌,书圣故里
金华|浙江||29.07|119.64|横店,义乌
衢州|浙江||28.93|118.87
舟山|浙江||30.01|122.10|普陀山,东极岛,枸杞岛,花鸟岛,朱家尖
台州|浙江||28.65|121.42|临海,神仙居,温岭,天台山
丽水|浙江||28.46|119.92|松阳,缙云,古堰画乡,云和梯田
南京|江苏||32.06|118.79|nanjing,金陵,夫子庙,玄武湖,紫金山,梧桐大道,鸡鸣寺,秦淮河,先锋书店
苏州|江苏||31.29|120.58|suzhou,姑苏,平江路,拙政园,金鸡湖,太湖,周庄,同里,寒山寺
无锡|江苏||31.49|120.31|鼋头渚,灵山,拈花湾,惠山古镇
常州|江苏||31.81|119.97|恐龙园,天目湖
南通|江苏||31.98|120.89
徐州|江苏||34.20|117.28|云龙湖
扬州|江苏||32.39|119.41|瘦西湖,东关街,何园,个园
镇江|江苏||32.18|119.42|金山寺,西津渡
泰州|江苏||32.45|119.92|兴化
盐城|江苏||33.34|120.16
淮安|江苏||33.61|119.01
连云港|江苏||34.59|119.22|花果山,连岛
宿迁|江苏||33.96|118.27
成都|四川||30.57|104.06|chengdu,蓉城,太古里,春熙路,宽窄巷子,锦里,熊猫基地,都江堰,青城山,玉林
绵阳|四川||31.46|104.67
德阳|四川||31.12|104.39|三星堆
乐山|四川||29.55|103.76|峨眉山,乐山大佛
眉山|四川||30.07|103.84|瓦屋山
宜宾|四川||28.75|104.64|蜀南竹海
泸州|四川||28.87|105.44
南充|四川||30.83|106.11|阆中
达州|四川||31.21|107.46
雅安|四川||29.98|103.01|碧峰峡,牛背山
攀枝花|四川||26.58|101.71
自贡|四川||29.33|104.77
广元|四川||32.43|105.84|剑门关
遂宁|四川||30.53|105.59
内江|四川||29.58|105.05
巴中|四川||31.86|106.74|光雾山
阿坝|四川||32.89|102.22|九寨沟,黄龙,四姑娘山,毕棚沟,达古冰川,若尔盖
甘孜|四川||30.05|101.96|川西,康定,稻城亚丁,新都桥,色达,理塘,海螺沟,墨石公园,鱼子西
凉山|四川||27.88|102.26|西昌,邛海,泸沽湖
昆明|云南||25.03|102.71|kunming,春城,滇池,海埂,翠湖,石林,抚仙湖
大理|云南||25.60|100.26|dali,洱海,苍山,双廊,喜洲,沙溪,才村
丽江|云南||26.85|100.22|lijiang,玉龙雪山,束河,白沙,蓝月谷,泸沽湖
香格里拉|云南||27.82|99.70|shangrila,迪庆,普达措,松赞林寺,梅里雪山,雨崩,虎跳峡
西双版纳|云南||22.00|100.79|景洪,告庄,星光夜市,野象谷
保山|云南||25.11|99.16|腾冲,和顺古镇,银杏村,热海
德宏|云南||24.43|98.58|芒市,瑞丽
红河|云南||23.36|103.37|弥勒,建水,元阳梯田,蒙自
玉溪|云南||24.35|102.54|抚仙湖
曲靖|云南||25.49|103.79|罗平
普洱|云南||22.82|100.96
文山|云南||23.36|104.24|普者黑
楚雄|云南||25.04|101.52
昭通|云南||27.33|103.71
临沧|云南||23.88|100.08
怒江|云南||25.85|98.85|丙中洛
三亚|海南||18.25|109.51|sanya,亚龙湾,海棠湾,蜈支洲岛,天涯海角,椰梦长廊,后海,大东海,西岛
海口|海南||20.04|110.19|haikou,骑楼老街,假日海滩,云洞图书馆
万宁|海南||18.79|110.38|日月湾,神州半岛,石梅湾
陵水|海南||18.50|110.03|分界洲岛,呆呆岛,清水湾
文昌|海南||19.54|110.79|石头公园,月亮湾
琼海|海南||19.24|110.46|博鳌,潭门
儋州|海南||19.52|109.58|海花岛
厦门|福建||24.47|118.08|xiamen,鼓浪屿,环岛路,曾厝垵,沙坡尾,植物园,厦大,黄厝
福州|福建||26.07|119.29|fuzhou,三坊七巷,烟台山,平潭,平潭岛,鼓岭
泉州|福建||24.87|118.67|西街,开元寺,蟳埔,洛伽寺,清源山
漳州|福建||24.51|117.64|东山岛,火山岛,云水谣,土楼
宁德|福建||26.66|119.54|霞浦,太姥山,嵛山岛
莆田|福建||25.45|119.00|湄洲岛
南平|福建||26.64|118.17|武夷山
龙岩|福建||25.07|117.01|永定土楼
三明|福建||26.26|117.63|泰宁
青岛|山东||36.06|120.38|qingdao,栈桥,八大关,崂山,小麦岛,琴屿路,石老人,金沙滩,信号山
济南|山东||36.65|117.12|jinan,趵突泉,大明湖,千佛山,超然楼,曲水亭街
烟台|山东||37.46|121.44|蓬莱,长岛,养马岛,所城里
威海|山东||37.51|122.12|weihai,火炬八街,猫头山,刘公岛,那香海,布鲁威斯,成山头
日照|山东||35.41|119.52|万平口
淄博|山东||36.81|118.05|八大局
潍坊|山东||36.70|119.16|青州
泰安|山东||36.20|117.08|泰山
济宁|山东||35.41|116.58|曲阜,三孔
临沂|山东||35.10|118.35
枣庄|山东||34.81|117.32|台儿庄
聊城|山东||36.45|115.98
德州|山东||37.43|116.35
滨州|山东||37.38|117.97
东营|山东||37.43|118.67
菏泽|山东||35.23|115.48
西安|陕西||34.34|108.94|xian,长安,大唐不夜城,兵马俑,大雁塔,回民街,钟楼,城墙,终南山
咸阳|陕西||34.33|108.70
渭南|陕西||34.50|109.51|华山
宝鸡|陕西||34.36|107.23|太白山,法门寺
延安|陕西||36.58|109.49|壶口瀑布,波浪谷
榆林|陕西||38.28|109.73|靖边
汉中|陕西||33.06|107.02
安康|陕西||32.68|109.02
商洛|陕西||33.87|109.94
铜川|陕西||34.89|108.94
武汉|湖北||30.59|114.30|wuhan,黄鹤楼,东湖,武大,樱花,江汉路,黎黄陂路,昙华林,长江大桥,光谷
宜昌|湖北||30.69|111.28|三峡,清江画廊
襄阳|湖北||32.00|112.12|唐城
十堰|湖北||32.62|110.79|武当山
恩施|湖北||30.27|109.48|屏山峡谷,大峡谷,仙山贡水
神农架|湖北||31.74|110.67
荆州|湖北||30.33|112.24
黄冈|湖北||30.45|114.87
咸宁|湖北||29.84|114.32
荆门|湖北||31.03|112.19
孝感|湖北||30.92|113.91
黄石|湖北||30.20|115.03
随州|湖北||31.69|113.38
长沙|湖南||28.22|112.93|changsha,橘子洲,岳麓山,五一广场,茶颜悦色,文和友,梅溪湖,太平老街
张家界|湖南||29.11|110.47|天门山,武陵源,七十二奇楼
湘西|湖南||28.31|109.73|凤凰古城,芙蓉镇,边城,墨戎苗寨
郴州|湖南||25.77|113.01|东江湖,高椅岭,仰天湖,莽山
岳阳|湖南||29.35|113.12|岳阳楼,洞庭湖
衡阳|湖南||26.89|112.57|南岳,衡山
常德|湖南||29.03|111.69|桃花源
株洲|湖南||27.82|113.13
湘潭|湖南||27.83|112.94|韶山
邵阳|湖南||27.23|111.46|崀山
怀化|湖南||27.57|110.00|洪江
永州|湖南||26.42|111.61
益阳|湖南||28.55|112.35
娄底|湖南||27.70|111.99
桂林|广西||25.27|110.29|guilin,阳朔,漓江,遇龙河,象鼻山,龙脊梯田,兴坪
南宁|广西||22.81|108.36|青秀山,三街两巷
北海|广西||21.48|109.12|涠洲岛,银滩,侨港
柳州|广西||24.32|109.42|窑埠古镇
崇左|广西||22.37|107.36|德天瀑布,明仕田园
防城港|广西||21.68|108.35|东兴
百色|广西||23.90|106.61|靖西,鹅泉
梧州|广西||23.47|111.27
玉林|广西||22.65|110.18
钦州|广西||21.98|108.65
河池|广西||24.69|108.08|巴马
贺州|广西||24.40|111.56|黄姚古镇
贵阳|贵州||26.64|106.63|guiyang,甲秀楼,黔灵山,青岩古镇,花溪
遵义|贵州||27.72|106.92|赤水,乌江寨
安顺|贵州||26.25|105.94|黄果树,龙宫
黔东南|贵州||26.58|107.98|西江千户苗寨,肇兴侗寨,镇远,凯里
黔南|贵州||26.25|107.52|荔波,小七孔,中国天眼
铜仁|贵州||27.73|109.19|梵净山
黔西南|贵州||25.08|104.90|兴义,万峰林
毕节|贵州||27.29|105.30|织金洞,百里杜鹃
六盘水|贵州||26.59|104.83|乌蒙大草原
合肥|安徽||31.82|117.22|hefei,巢湖,罍街
黄山|安徽||29.71|118.33|宏村,西递,屯溪,呈坎,徽州,迎客松
宣城|安徽||30.94|118.75|查济,桃花潭,皖南川藏线
池州|安徽||30.66|117.49|九华山
芜湖|安徽||31.35|118.43|方特
安庆|安徽||30.54|117.06|天柱山
马鞍山|安徽||31.67|118.50
蚌埠|安徽||32.91|117.38
阜阳|安徽||32.89|115.81
滁州|安徽||32.30|118.31|琅琊山
六安|安徽||31.73|116.52|天堂寨
铜陵|安徽||30.94|117.81
淮南|安徽||32.62|116.99
宿州|安徽||33.64|116.96
亳州|安徽||33.84|115.77
南昌|江西||28.68|115.85|nanchang,滕王阁,八一广场,秋水广场
景德镇|江西||29.26|117.17|陶溪川,瑶里,三宝村,御窑
上饶|江西||28.45|117.94|婺源,篁岭,望仙谷,三清山,葛仙村
九江|江西||29.70|116.00|庐山,鄱阳湖
萍乡|江西||27.62|113.85|武功山
赣州|江西||25.83|114.93|郁孤台
宜春|江西||27.81|114.41|明月山
吉安|江西||27.11|114.99|井冈山
抚州|江西||27.94|116.35
鹰潭|江西||28.26|117.06|龙虎山
新余|江西||27.81|114.91|仙女湖
郑州|河南||34.74|113.62|zhengzhou,只有河南,嵩山,少林寺,建业电影小镇
洛阳|河南||34.62|112.45|luoyang,龙门石窟,老君山,应天门,洛邑古城,白马寺
开封|河南||34.79|114.30|清明上河园,万岁山
安阳|河南||36.09|114.39|殷墟,太行大峡谷,红旗渠
焦作|河南||35.21|113.24|云台山
新乡|河南||35.30|113.92|宝泉,万仙山,南太行
南阳|河南||32.99|112.52
许昌|河南||34.03|113.85|胖东来
信阳|河南||32.14|114.09|鸡公山
商丘|河南||34.41|115.65
平顶山|河南||33.76|113.19
驻马店|河南||33.01|114.02
周口|河南||33.62|114.69
三门峡|河南||34.77|111.20
石家庄|河北||38.04|114.51|正定,抱犊寨
秦皇岛|河北||39.93|119.60|阿那亚,北戴河,山海关,鸽子窝,蔚蓝海岸
承德|河北||40.95|117.96|避暑山庄,坝上,木兰围场,金山岭
张家口|河北||40.76|114.88|崇礼,草原天路,蔚县
保定|河北||38.87|115.46|白洋淀,野三坡,狼牙山
唐山|河北||39.63|118.18|河头老街
廊坊|河北||39.53|116.68|只有红楼梦
邯郸|河北||36.62|114.53
沧州|河北||38.30|116.83
邢台|河北||37.07|114.50
衡水|河北||37.73|115.67
太原|山西||37.87|112.54|晋祠,太原古县城
大同|山西||40.07|113.30|云冈石窟,悬空寺,恒山,华严寺
晋中|山西||37.68|112.75|平遥,平遥古城,王家大院,乔家大院
忻州|山西||38.41|112.73|五台山,雁门关,忻州古城
运城|山西||35.02|111.00|永乐宫,鹳雀楼
临汾|山西||36.08|111.51|壶口瀑布,小西天,广胜寺
长治|山西||36.19|113.11|太行山大峡谷
晋城|山西||35.49|112.85|皇城相府
吕梁|山西||37.51|111.14|碛口
沈阳|辽宁||41.80|123.43|shenyang,沈阳故宫,中街,西塔,小河沿
大连|辽宁||38.91|121.61|dalian,星海广场,棒棰岛,渔人码头,金石滩,威尼斯水城,跨海大桥
丹东|辽宁||40.00|124.35|鸭绿江,断桥,银杏大道
鞍山|辽宁||41.10|122.99|千山
本溪|辽宁||41.29|123.76|关门山,本溪水洞
锦州|辽宁||41.10|121.12|笔架山
盘锦|辽宁||41.12|122.07|红海滩
营口|辽宁||40.66|122.23|鲅鱼圈
葫芦岛|辽宁||40.71|120.83|兴城,觉华岛
长春|吉林||43.81|125.32|changchun,净月潭,这有山,伪满皇宫,南湖
吉林市|吉林||43.83|126.54|雾凇岛,松花湖,北大湖
延边|吉林||42.89|129.50|延吉,长白山,天池,图们,珲春,网红弹幕墙
通化|吉林||41.72|125.94
白山|吉林||41.94|126.42|长白山南坡,松江河
松原|吉林||45.14|124.82|查干湖
哈尔滨|黑龙江||45.80|126.53|harbin,冰城,冰雪大世界,中央大街,索菲亚教堂,松花江,亚布力,伏尔加庄园
牡丹江|黑龙江||44.55|129.63|雪乡,镜泊湖,横道河子
漠河|黑龙江||52.97|122.53|大兴安岭,北极村,龙江第一湾,圣诞村
伊春|黑龙江||47.72|128.84|五营,汤旺河
齐齐哈尔|黑龙江||47.35|123.91|扎龙
黑河|黑龙江||50.24|127.52|五大连池
大庆|黑龙江||46.58|125.10
佳木斯|黑龙江||46.80|130.31|抚远,黑瞎子岛
呼和浩特|内蒙古||40.84|111.74|青城,大召寺,敕勒川,哈素海
呼伦贝尔|内蒙古||49.21|119.76|海拉尔,满洲里,额尔古纳,恩和,莫日格勒河,室韦,阿尔山,根河
包头|内蒙古||40.65|109.84|赛汗塔拉
鄂尔多斯|内蒙古||39.60|109.78|响沙湾,康巴什
赤峰|内蒙古||42.25|118.88|乌兰布统,克什克腾,玉龙沙湖
锡林郭勒|内蒙古||43.93|116.04|锡林浩特,多伦,乌拉盖
阿拉善|内蒙古||38.85|105.72|额济纳,胡杨林,腾格里,巴丹吉林
乌兰察布|内蒙古||40.99|113.13|辉腾锡勒,乌兰哈达火山
兴安盟|内蒙古||46.07|122.06|阿尔山,乌兰浩特
通辽|内蒙古||43.65|122.24
兰州|甘肃||36.06|103.83|中山桥,黄河,白塔山
敦煌|甘肃||40.14|94.66|dunhuang,莫高窟,鸣沙山,月牙泉,雅丹,阳关,玉门关
张掖|甘肃||38.92|100.45|七彩丹霞,平山湖,马蹄寺
嘉峪关|甘肃||39.77|98.29
酒泉|甘肃||39.73|98.49
天水|甘肃||34.58|105.72|麦积山
甘南|甘肃||34.98|102.91|扎尕那,拉卜楞寺,郎木寺,桑科草原
武威|甘肃||37.92|102.63
平凉|甘肃||35.54|106.66|崆峒山
陇南|甘肃||33.40|104.92|官鹅沟
西宁|青海||36.61|101.77|xining,塔尔寺,青海湖,日月山
海西|青海||37.37|97.37|茶卡盐湖,翡翠湖,大柴旦,察尔汗,茫崖,艾肯泉,东台吉乃尔,水上雅丹,德令哈,格尔木
海北|青海||36.95|100.90|门源,祁连,卓尔山,刚察
海南州|青海||36.28|100.62|二郎剑,黑马河,龙羊峡
玉树|青海||33.00|97.00|可可西里
银川|宁夏||38.48|106.23|yinchuan,镇北堡,贺兰山,西夏王陵,览山公园,怀远夜市
中卫|宁夏||37.50|105.19|沙坡头,66号公路,腾格里沙漠,黄河宿集
吴忠|宁夏||37.99|106.19
固原|宁夏||36.01|106.24|六盘山
乌鲁木齐|新疆||43.82|87.61|urumqi,国际大巴扎,天山天池,南山牧场
阿勒泰|新疆||47.84|88.14|喀纳斯,禾木,白哈巴,可可托海,五彩滩,布尔津,将军山
伊犁|新疆||43.91|81.32|伊宁,赛里木湖,那拉提,喀拉峻,夏塔,琼库什台,恰西,独库公路,霍城,果子沟
喀什|新疆||39.46|75.99|喀什古城,帕米尔,白沙湖,喀拉库勒湖,盘龙古道,塔县,慕士塔格峰
吐鲁番|新疆||42.95|89.19|火焰山,葡萄沟,库木塔格,交河故城
巴音郭楞|新疆||41.76|86.14|库尔勒,巴音布鲁克,博斯腾湖,罗布人村寨
克拉玛依|新疆||45.58|84.88|魔鬼城,乌尔禾
阿克苏|新疆||41.16|80.26|温宿大峡谷
和田|新疆||37.11|79.92
哈密|新疆||42.82|93.51|大海道
博尔塔拉|新疆||44.90|82.06|博乐,赛里木湖
拉萨|西藏||29.65|91.17|lhasa,布达拉宫,大昭寺,八廓街,纳木错,羊卓雍措,羊湖,色拉寺
林芝|西藏||29.64|94.36|南迦巴瓦,巴松措,雅鲁藏布,索松村,波密,鲁朗,墨脱
日喀则|西藏||29.26|88.88|珠峰,珠穆朗玛,扎什伦布寺,定日
阿里|西藏||32.50|80.10|冈仁波齐,玛旁雍错,古格王朝,札达土林
山南|西藏||29.23|91.77|羊卓雍措,桑耶寺,普莫雍错
那曲|西藏||31.47|92.05|圣象天门,萨普神山
昌都|西藏||31.14|97.17|然乌湖,来古冰川
香港|香港||22.31|114.16|hongkong,hong kong,维多利亚港,太平山,尖沙咀,中环,旺角,铜锣湾,香港迪士尼,石澳,南丫岛
澳门|澳门||22.19|113.54|macau,macao,大三巴,威尼斯人,伦敦人,官也街,路环,氹仔
台北|台湾||25.03|121.56|taipei,101,九份,淡水,阳明山,西门町,士林,猫空
高雄|台湾||22.62|120.30|kaohsiung,驳二,旗津,西子湾
台中|台湾||24.14|120.67|日月潭,高美湿地,清境农场,逢甲
台南|台湾||22.99|120.22|安平,赤崁楼
花莲|台湾||23.98|121.60|太鲁阁,七星潭,清水断崖
垦丁|台湾||21.94|120.79|屏东,鹅銮鼻,白沙湾
阿里山|台湾||23.51|120.80|嘉义
宜兰|台湾||24.75|121.75|礁溪,罗东
东京|东京|日本|35.67|139.65|tokyo,涩谷,新宿,浅草,银座,秋叶原,台场,东京塔,晴空塔,表参道,原宿
京都|京都|日本|35.01|135.76|kyoto,清水寺,伏见稻荷,岚山,鸭川,祇园,金阁寺,宇治
大阪|大阪|日本|34.69|135.50|osaka,道顿堀,心斋桥,环球影城,大阪城,梅田,通天阁
奈良|奈良|日本|34.68|135.80|nara,奈良公园,东大寺
札幌|北海道|日本|43.06|141.35|sapporo,北海道,小樽,富良野,函馆,登别,洞爷湖,旭川,二世谷
冲绳|冲绳|日本|26.21|127.68|okinawa,那霸,宫古岛,石垣岛,美丽海水族馆
福冈|福冈|日本|33.59|130.40|fukuoka,博多,天神,由布院,熊本
镰仓|神奈川|日本|35.31|139.54|kamakura,江之岛,湘南,横滨,箱根,富士山,河口湖
名古屋|爱知|日本|35.18|136.90|nagoya,白川乡,高山,热海
神户|兵库|日本|34.69|135.19|kobe,有马温泉,姬路
首尔|首尔|韩国|37.56|126.97|seoul,明洞,弘大,景福宫,江南,圣水洞,汉江,南山塔,梨泰院
釜山|釜山|韩国|35.18|129.07|busan,海云台,广安里,甘川文化村
济州岛|济州|韩国|33.49|126.53|jeju,济州,城山日出峰,牛岛,涯月邑,汉拿山
新加坡|新加坡|新加坡|1.35|103.82|singapore,鱼尾狮,滨海湾,圣淘沙,乌节路,牛车水,樟宜
曼谷|曼谷|泰国|13.75|100.50|bangkok,大皇宫,郑王庙,湄南河,暹罗,考山路
清迈|清迈|泰国|18.78|98.98|chiangmai,chiang mai,宁曼路,双龙寺,清莱,拜县
普吉岛|普吉|泰国|7.88|98.39|phuket,芭东,皮皮岛,斯米兰,皇帝岛,神仙半岛
苏梅岛|素叻他尼|泰国|9.51|100.01|koh samui,samui,涛岛
芭提雅|春武里|泰国|12.92|100.88|pattaya,格兰岛
甲米|甲米|泰国|8.08|98.90|krabi,奥南,兰塔岛
吉隆坡|吉隆坡|马来西亚|3.13|101.68|kuala lumpur,双子塔,茨厂街,马六甲,云顶
槟城|槟城|马来西亚|5.41|100.33|penang,乔治市
沙巴|沙巴|马来西亚|5.98|116.07|sabah,亚庇,仙本那,丹绒亚路,美人鱼岛,神山
兰卡威|吉打|马来西亚|6.35|99.80|langkawi
巴厘岛|巴厘|印度尼西亚|-8.40|115.18|bali,乌布,库塔,水明漾,金巴兰,佩妮达岛,努沙杜瓦,乌鲁瓦图
雅加达|雅加达|印度尼西亚|-6.20|106.84|jakarta,日惹,布罗莫
河内|河内|越南|21.02|105.85|hanoi,下龙湾,还剑湖
胡志明市|胡志明|越南|10.82|106.63|ho chi minh,西贡,美奈
岘港|岘港|越南|16.05|108.20|danang,会安,巴拿山,顺化
芽庄|庆和|越南|12.23|109.19|nha trang,大叻
富国岛|坚江|越南|10.29|103.98|phu quoc
马尼拉|马尼拉|菲律宾|14.59|120.98|manila,长滩岛,宿务,薄荷岛,巴拉望
马累|马尔代夫|马尔代夫|4.17|73.50|maldives,male,麻袋
科伦坡|斯里兰卡|斯里兰卡|6.92|79.86|colombo,sri lanka,加勒,康提,努沃勒埃利耶
加德满都|尼泊尔|尼泊尔|27.71|85.32|kathmandu,博卡拉
迪拜|迪拜|阿联酋|25.20|55.27|dubai,哈利法塔,棕榈岛,帆船酒店
阿布扎比|阿布扎比|阿联酋|24.45|54.37|abu dhabi,谢赫扎耶德
伊斯坦布尔|伊斯坦布尔|土耳其|41.00|28.97|istanbul,蓝色清真寺,圣索菲亚,博斯普鲁斯
卡帕多奇亚|内夫谢希尔|土耳其|38.64|34.82|cappadocia,格雷梅,热气球,棉花堡,安塔利亚,费特希耶
开罗|开罗|埃及|30.04|31.23|cairo,金字塔,卢克索,阿斯旺,红海,赫尔格达
开普敦|西开普|南非|-33.92|18.42|cape town,好望角,桌山
伦敦|英格兰|英国|51.50|-0.12|london,大本钟,伦敦眼,泰晤士河,大英博物馆,海德公园,白金汉宫,牛津,剑桥
爱丁堡|苏格兰|英国|55.95|-3.18|edinburgh,苏格兰高地,天空岛,曼彻斯特
巴黎|法兰西岛|法国|48.85|2.35|paris,埃菲尔铁塔,卢浮宫,塞纳河,凯旋门,香榭丽舍,凡尔赛,蒙马特
尼斯|蔚蓝海岸|法国|43.71|7.26|nice,普罗旺斯,马赛,戛纳,摩纳哥,阿维尼翁,里昂,安纳西
罗马|拉齐奥|意大利|41.90|12.49|rome,斗兽场,梵蒂冈,许愿池,西班牙广场
威尼斯|威尼托|意大利|45.44|12.31|venice,圣马可,彩虹岛,多洛米蒂
佛罗伦萨|托斯卡纳|意大利|43.77|11.25|florence,翡冷翠,圣母百花,比萨,托斯卡纳,五渔村
米兰|伦巴第|意大利|45.46|9.19|milan,科莫湖,维罗纳
那不勒斯|坎帕尼亚|意大利|40.85|14.26|naples,阿马尔菲,波西塔诺,庞贝,西西里
巴塞罗那|加泰罗尼亚|西班牙|41.38|2.16|barcelona,圣家堂,巴特罗之家,高迪
马德里|马德里|西班牙|40.41|-3.70|madrid,塞维利亚,格拉纳达,托莱多,龙达
里斯本|里斯本|葡萄牙|38.72|-9.13|lisbon,辛特拉,罗卡角,波尔图
苏黎世|苏黎世|瑞士|47.37|8.54|zurich,卢塞恩,琉森,日内瓦
因特拉肯|伯尔尼|瑞士|46.68|7.86|interlaken,少女峰,格林德瓦,劳特布龙嫩,采尔马特,马特洪峰
维也纳|维也纳|奥地利|48.20|16.37|vienna,美泉宫,萨尔茨堡,哈尔施塔特,因斯布鲁克
布拉格|布拉格|捷克|50.07|14.43|prague,查理大桥,CK小镇
布达佩斯|布达佩斯|匈牙利|47.49|19.04|budapest,渔人堡,多瑙河
慕尼黑|巴伐利亚|德国|48.13|11.58|munich,新天鹅堡,国王湖,海德堡
柏林|柏林|德国|52.52|13.40|berlin,法兰克福,科隆,汉堡
阿姆斯特丹|北荷兰|荷兰|52.36|4.90|amsterdam,羊角村,风车村,鹿特丹
布鲁塞尔|布鲁塞尔|比利时|50.85|4.35|brussels,布鲁日,根特
雅典|阿提卡|希腊|37.98|23.72|athens,卫城
圣托里尼|爱琴海|希腊|36.39|25.46|santorini,伊亚,费拉,米克诺斯
雷克雅未克|冰岛|冰岛|64.14|-21.94|reykjavik,iceland,蓝湖,黄金圈,维克,黑沙滩,极光
斯德哥尔摩|瑞典|瑞典|59.32|18.06|stockholm,基律纳
哥本哈根|丹麦|丹麦|55.67|12.56|copenhagen,新港
奥斯陆|挪威|挪威|59.91|10.75|oslo,卑尔根,峡湾,特罗姆瑟,罗弗敦
赫尔辛基|芬兰|芬兰|60.17|24.93|helsinki,罗瓦涅米,圣诞老人村,拉普兰
莫斯科|莫斯科|俄罗斯|55.75|37.61|moscow,红场,克里姆林宫
圣彼得堡|圣彼得堡|俄罗斯|59.93|30.33|saint petersburg,冬宫,摩尔曼斯克,贝加尔湖
纽约|纽约州|美国|40.71|-74.00|new york,manhattan,曼哈顿,时代广场,自由女神,中央公园,布鲁克林
旧金山|加州|美国|37.77|-122.41|san francisco,金门大桥,硅谷,渔人码头,一号公路
洛杉矶|加州|美国|34.05|-118.24|los angeles,好莱坞,圣莫尼卡,比弗利,加州迪士尼,圣地亚哥
西雅图|华盛顿州|美国|47.60|-122.33|seattle,太空针塔,雷尼尔
波士顿|马萨诸塞|美国|42.36|-71.05|boston,哈佛,华盛顿
芝加哥|伊利诺伊|美国|41.87|-87.63|chicago,千禧公园
拉斯维加斯|内华达|美国|36.16|-115.14|las vegas,大峡谷,羚羊谷,黄石
夏威夷|夏威夷|美国|21.30|-157.85|hawaii,檀香山,火奴鲁鲁,威基基,茂宜岛
迈阿密|佛罗里达|美国|25.76|-80.19|miami,奥兰多,基韦斯特
温哥华|卑诗|加拿大|49.28|-123.12|vancouver,维多利亚,惠斯勒
多伦多|安大略|加拿大|43.65|-79.38|toronto,尼亚加拉,蒙特利尔,魁北克
班夫|阿尔伯塔|加拿大|51.17|-115.57|banff,露易丝湖,贾斯珀,黄刀镇
悉尼|新南威尔士|澳大利亚|-33.86|151.20|sydney,歌剧院,海港大桥,邦迪海滩,蓝山
墨尔本|维多利亚|澳大利亚|-37.81|144.96|melbourne,大洋路,十二门徒,菲利普岛,塔斯马尼亚
布里斯班|昆士兰|澳大利亚|-27.47|153.02|brisbane,黄金海岸,凯恩斯,大堡礁,圣灵群岛
奥克兰|北岛|新西兰|-36.84|174.76|auckland,霍比特村,罗托鲁瓦,惠灵顿
皇后镇|南岛|新西兰|-45.03|168.66|queenstown,瓦纳卡,特卡波,基督城,库克山,米尔福德
''';
}
