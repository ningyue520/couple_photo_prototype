import 'dart:convert';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _storageChannel = MethodChannel('couple_photo_prototype/storage');

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(_storageChannel, null));

  testWidgets('纯净端首次启动默认为空画廊，无测试图且署名默认「我 & 你」', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      if (call.method == 'read') return null;
      return true;
    });

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);

    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(size: Size(390, 844)),
        child: CouplePhotoApp(
          skipIntro: true,
          libraryStoreOverride: store,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(store.albums, isEmpty);
    expect(store.coupleLabel, '我 & 你');
    expect(store.categories, AlbumLibraryStore.defaultCategories);
    expect(find.text('私人画廊还是空的'), findsOneWidget);
    expect(find.text('创建第一本相册'), findsOneWidget);
    expect(find.text('海边那天'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('旧版测试包升级覆盖时自动移除测试相册与测试图，同时保留用户自建相册', () async {
    final legacySnapshot = jsonEncode(<String, dynamic>{
      'coupleLabel': '小满 & 阿泽',
      'albums': <Map<String, dynamic>>[
        <String, dynamic>{
          'albumId': 'seaside_20260919',
          'title': '海边那天',
          'date': '2026.09.19',
          'subtitle': '示例',
          'coupleLabel': '小满 & 阿泽',
          'coverPhotoId': 'photo_01',
          'closingLine': '',
          'category': '旅行',
          'isPinned': true,
          'photos': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'photo_01',
              'assetPath': 'assets/photos/01_window.jpg',
              'timeLabel': '14:12',
              'caption': '示例图',
              'aspectHint': 'landscape',
            },
          ],
        },
        <String, dynamic>{
          'albumId': 'user_album_1',
          'title': '周末漫步',
          'date': '2026.10.01',
          'subtitle': '真实相册',
          'coupleLabel': '小满 & 阿泽',
          'coverPhotoId': 'user_photo_1',
          'closingLine': '',
          'category': '日常',
          'photos': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'user_photo_1',
              'assetPath': '/private/user_photos/real.jpg',
              'timeLabel': '10:00',
              'caption': '真实照片',
              'aspectHint': 'portrait',
              'isLightTone': true,
            },
          ],
        },
      ],
    });

    String? writtenSnapshot;
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      if (call.method == 'read') return legacySnapshot;
      if (call.method == 'write') {
        writtenSnapshot = (call.arguments as Map)['content'] as String;
        return true;
      }
      return true;
    });

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load();
    await store.flushChanges();

    expect(store.albums.map((a) => a.albumId), <String>['user_album_1']);
    expect(store.albums.single.photos.single.assetPath, '/private/user_photos/real.jpg');
    expect(store.coupleLabel, '小满 & 阿泽');
    expect(writtenSnapshot, isNotNull);
    expect(writtenSnapshot, isNot(contains('assets/photos/')));
  });

  test('旧版仅有内置示例相册时升级后清空为空库并重置默认署名', () async {
    final onlyDemoSnapshot = jsonEncode(<String, dynamic>{
      'coupleLabel': '小满 & 阿泽',
      'albums': <Map<String, dynamic>>[
        <String, dynamic>{
          'albumId': 'seaside_20260919',
          'title': '海边那天',
          'date': '2026.09.19',
          'subtitle': '示例',
          'coupleLabel': '小满 & 阿泽',
          'coverPhotoId': 'photo_01',
          'closingLine': '',
          'category': '旅行',
          'photos': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'photo_01',
              'assetPath': 'assets/photos/01_window.jpg',
              'timeLabel': '14:12',
              'caption': '示例图',
              'aspectHint': 'landscape',
            },
          ],
        },
      ],
    });

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      if (call.method == 'read') return onlyDemoSnapshot;
      return true;
    });

    final store = AlbumLibraryStore();
    addTearDown(store.dispose);
    await store.load();

    expect(store.albums, isEmpty);
    expect(store.coupleLabel, '我 & 你');
  });
}
