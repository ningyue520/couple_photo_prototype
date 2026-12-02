import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:flutter/services.dart';

/// 最小合法 8x8 RGBA PNG 测试图像字节，可用于 FileImage 解码与色彩提取测试。
final Uint8List kTestPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAYAAADED76LAAAAG0lEQVR4nGP0qtj5X4jhBwMuzMLAw4AXDA8FALkYCjJo7pkaAAAAAElFTkSuQmCC',
);

/// 创建临时测试图片文件并返回绝对路径。
Future<String> writeTempTestPhoto(
  Directory dir, {
  String fileName = 'test_photo.png',
}) async {
  final file = File('${dir.path}${Platform.pathSeparator}$fileName');
  await file.writeAsBytes(kTestPngBytes, flush: true);
  return file.path;
}

/// 构造包含 9 张照片的纯测试端示例相册（每张照片默认使用独立路径以避免 ImageCache key 碰撞）。
AlbumModel buildTestSeasideAlbum({String? photoPath}) {
  final json = _buildSeasideJson(
    (i) => photoPath ?? '/test_fixtures/sample_${i + 1}.png',
  );
  return AlbumModel.fromJson(json);
}

/// 在临时目录下为 9 张测试照片各自写出合法 PNG 文件，并构造对应示例相册。
Future<AlbumModel> createTempSeasideAlbum(Directory dir) async {
  final paths = <String>[];
  for (var i = 0; i < 9; i++) {
    paths.add(await writeTempTestPhoto(dir, fileName: 'sample_${i + 1}.png'));
  }
  return AlbumModel.fromJson(_buildSeasideJson((i) => paths[i]));
}

Map<String, dynamic> _buildSeasideJson(String Function(int index) pathAt) =>
    <String, dynamic>{
  'albumId': 'seaside_20260919',
  'title': '海边那天',
  'date': '2026.09.19',
  'subtitle': '风很大，但橘子汽水是甜的',
  'coupleLabel': '小满 & 阿泽',
  'coverPhotoId': 'photo_01',
  'closingLine': '那天一共 9 张，下一次去哪呢',
  'photos': <Map<String, dynamic>>[
    <String, dynamic>{
      'id': 'photo_01',
      'assetPath': pathAt(0),
      'timeLabel': '14:12',
      'caption': '刚上高速就闻到海风了',
      'aspectHint': 'landscape',
      'chapterIndex': 0,
      'chapterTag': '01 · 起 · 期待',
      'chapterNote': '摇下车窗的那一刻，周末才真正开始',
      'location': '滨海环岛公路',
      'weatherTag': '晴 · 微风 24°C',
      'ambientHex': '#E6EEF7',
      'initialHearts': 3,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '小满',
          'text': '耳机里正好放到你昨天推荐的那首歌',
          'timeLabel': '14:13',
        },
        <String, dynamic>{
          'author': '阿泽',
          'text': '那片云好像棉花糖，难得你没在副驾睡着',
          'timeLabel': '14:15',
        },
      ],
      'primaryAuraHex': '#243548',
      'secondaryAuraHex': '#33293D',
      'highlightAuraHex': '#B9CCE3',
      'exifTag': '35mm · Portra 400 · f/4',
    },
    <String, dynamic>{
      'id': 'photo_02',
      'assetPath': pathAt(1),
      'timeLabel': '14:48',
      'caption': '橘子汽水的冰块化得好快',
      'aspectHint': 'portrait',
      'chapterIndex': 0,
      'chapterTag': '01 · 起 · 期待',
      'chapterNote': '摇下车窗的那一刻，周末才真正开始',
      'location': '礁石边木桌小店',
      'weatherTag': '日光透明 · 26°C',
      'ambientHex': '#EBF0F6',
      'initialHearts': 2,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '小满',
          'text': '冰块咔哒咔哒响的时候突然觉得好开心',
          'timeLabel': '14:50',
        },
      ],
      'primaryAuraHex': '#293A4C',
      'secondaryAuraHex': '#3E2D3A',
      'highlightAuraHex': '#C9D6E8',
      'exifTag': '35mm · Gold 200 · 1/500s',
    },
    <String, dynamic>{
      'id': 'photo_03',
      'assetPath': pathAt(2),
      'timeLabel': '15:25',
      'caption': '终于看见海的那一秒',
      'aspectHint': 'landscape',
      'chapterIndex': 1,
      'chapterTag': '02 · 承 · 松弛',
      'chapterNote': '把城市的待办都留在岸上，只管吹风',
      'location': '南湾防波堤长廊',
      'weatherTag': '海风轻拂 · 25°C',
      'ambientHex': '#D5E7EE',
      'initialHearts': 4,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '阿泽',
          'text': '你站在栏杆边不肯走，我偷偷按了好几张',
          'timeLabel': '15:26',
        },
      ],
      'primaryAuraHex': '#1F3947',
      'secondaryAuraHex': '#3A4652',
      'highlightAuraHex': '#9EC6D8',
      'exifTag': '35mm · Ektar 100 · f/8',
    },
    <String, dynamic>{
      'id': 'photo_04',
      'assetPath': pathAt(3),
      'timeLabel': '15:52',
      'caption': '你回头喊我看浪花',
      'aspectHint': 'portrait',
      'chapterIndex': 1,
      'chapterTag': '02 · 承 · 松弛',
      'chapterNote': '把城市的待办都留在岸上，只管吹风',
      'location': '白沙海滨栈道',
      'weatherTag': '海浪阵风 · 24°C',
      'ambientHex': '#D7E8EC',
      'initialHearts': 3,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '阿泽',
          'text': '这一张被我偷偷设成备用锁屏了',
          'timeLabel': '15:55',
        },
      ],
      'primaryAuraHex': '#243D48',
      'secondaryAuraHex': '#473A42',
      'highlightAuraHex': '#B8D0D8',
      'exifTag': '35mm · Portra 400 · f/2.8',
    },
    <String, dynamic>{
      'id': 'photo_05',
      'assetPath': pathAt(4),
      'timeLabel': '16:18',
      'caption': '风把头发吹得乱糟糟',
      'aspectHint': 'portrait',
      'chapterIndex': 1,
      'chapterTag': '02 · 承 · 松弛',
      'chapterNote': '把城市的待办都留在岸上，只管吹风',
      'location': '海岸灯塔旁小摊',
      'weatherTag': '海盐风 · 23°C',
      'ambientHex': '#E5EDF4',
      'initialHearts': 2,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '小满',
          'text': '海盐冰淇淋化到手指上你帮我擦掉的那下',
          'timeLabel': '16:20',
        },
      ],
      'primaryAuraHex': '#2D3D47',
      'secondaryAuraHex': '#3B3144',
      'highlightAuraHex': '#AFC4DD',
      'exifTag': '35mm · Portra 400 · f/2',
    },
    <String, dynamic>{
      'id': 'photo_06',
      'assetPath': pathAt(5),
      'timeLabel': '16:55',
      'caption': '笑得有点糊，但很喜欢',
      'aspectHint': 'portrait',
      'chapterIndex': 2,
      'chapterTag': '03 · 转 · 亲密',
      'chapterNote': '光斑和快门都慢下来，世界只剩肩并肩的温度',
      'location': '金色沙滩西角',
      'weatherTag': '斜阳暖照 · 22°C',
      'ambientHex': '#F2D2C7',
      'initialHearts': 5,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '小满',
          'text': '虽然没对上焦，但眼睛弯弯的特别像我们',
          'timeLabel': '16:58',
        },
      ],
      'primaryAuraHex': '#4E2F38',
      'secondaryAuraHex': '#3B2E3E',
      'highlightAuraHex': '#E49EB0',
      'exifTag': '35mm · Portra 800 · f/2',
    },
    <String, dynamic>{
      'id': 'photo_07',
      'assetPath': pathAt(6),
      'timeLabel': '17:34',
      'caption': '夕阳把我们拉得很长',
      'aspectHint': 'landscape',
      'chapterIndex': 2,
      'chapterTag': '03 · 转 · 亲密',
      'chapterNote': '光斑和快门都慢下来，世界只剩肩并肩的温度',
      'location': '退潮细沙滩',
      'weatherTag': '落日余晖 · 21°C',
      'ambientHex': '#F2DCE2',
      'initialHearts': 3,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '阿泽',
          'text': '两个影子挨在一起走着走着就天黑了',
          'timeLabel': '17:36',
        },
      ],
      'primaryAuraHex': '#322A44',
      'secondaryAuraHex': '#482D3B',
      'highlightAuraHex': '#DF8FA3',
      'exifTag': '35mm · Gold 200 · 1/250s',
    },
    <String, dynamic>{
      'id': 'photo_08',
      'assetPath': pathAt(7),
      'timeLabel': '18:06',
      'caption': '谁也没说话，吹了很久的风',
      'aspectHint': 'landscape',
      'chapterIndex': 3,
      'chapterTag': '04 · 合 · 余韵',
      'chapterNote': '晚霞褪进夜色里，回程的路灯刚好亮起来',
      'location': '观海木台',
      'weatherTag': '粉橘晚霞 · 20°C',
      'ambientHex': '#EBC4CA',
      'initialHearts': 4,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '小满',
          'text': '那五分钟什么话都没讲，却觉得特别安心',
          'timeLabel': '18:10',
        },
      ],
      'primaryAuraHex': '#4A2B36',
      'secondaryAuraHex': '#272B45',
      'highlightAuraHex': '#E9A0A8',
      'exifTag': '35mm · Cinestill 800T · f/2.8',
    },
    <String, dynamic>{
      'id': 'photo_09',
      'assetPath': pathAt(8),
      'timeLabel': '19:20',
      'caption': '约定好秋天再来一次',
      'aspectHint': 'portrait',
      'chapterIndex': 3,
      'chapterTag': '04 · 合 · 余韵',
      'chapterNote': '晚霞褪进夜色里，回程的路灯刚好亮起来',
      'location': '海边回程小路',
      'weatherTag': '蓝调夜风 · 19°C',
      'ambientHex': '#D9E3F2',
      'initialHearts': 4,
      'presetWhispers': <Map<String, dynamic>>[
        <String, dynamic>{
          'author': '阿泽',
          'text': '拉钩说好了，十月起风的时候再来看同一盏灯',
          'timeLabel': '19:22',
        },
      ],
      'primaryAuraHex': '#1B243B',
      'secondaryAuraHex': '#2F2B44',
      'highlightAuraHex': '#B9CCE3',
      'exifTag': '35mm · Cinestill 800T · f/1.4',
    },
  ],
};

/// 纯内存测试 AssetBundle，用于不依赖生产 assets/ 的 AlbumRepository 测试。
class TestSeasideAssetBundle extends CachingAssetBundle {
  TestSeasideAssetBundle({this.manifestPath = 'assets/data/album_seaside.json'});

  final String manifestPath;

  @override
  Future<ByteData> load(String key) async {
    if (key == manifestPath) {
      final bytes = utf8.encode(
        jsonEncode(_buildSeasideJson((i) => '/test_fixtures/sample_${i + 1}.png')),
      );
      return ByteData.sublistView(Uint8List.fromList(bytes));
    }
    return ByteData.sublistView(kTestPngBytes);
  }
}
