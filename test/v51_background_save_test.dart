import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/main.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/home_shell_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const _storage = MethodChannel('couple_photo_prototype/storage');

void main() {
  testWidgets('backgrounding submits both state snapshots before debounce', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final snapshots = <String, Map<String, Object?>>{};
    messenger.setMockMethodCallHandler(_storage, (call) async {
      if (call.method == 'read') return null;
      final arguments = call.arguments as Map<Object?, Object?>;
      final file = arguments['fileName'] as String? ?? 'memories_state.json';
      snapshots[file] =
          jsonDecode(arguments['content'] as String) as Map<String, Object?>;
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_storage, null));
    final binding = tester.binding;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() {
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    final tempDir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('v51_bg_test_'),
    ))!;
    addTearDown(() => tempDir.delete(recursive: true));
    final samplePath = (await tester.runAsync(
      () => writeTempTestPhoto(tempDir),
    ))!;
    final photo = PhotoItem(
      id: 'sample',
      assetPath: samplePath,
      timeLabel: '12:00',
      caption: 'Sample',
      aspectHint: 'landscape',
      isLightTone: true,
    );
    final album = AlbumModel(
      albumId: 'sample',
      title: 'Sample',
      date: '',
      subtitle: '',
      coupleLabel: '',
      coverPhotoId: 'sample',
      closingLine: '',
      photos: [photo],
    );
    await tester.pumpWidget(
      CouplePhotoApp(skipIntro: true, albumOverride: album),
    );
    await tester.pump();
    final home = tester.widget<HomeShellPage>(find.byType(HomeShellPage));
    home.libraryStore.addCategory('Background edit');
    home.interactionStore.addHeart(photo.id);
    expect(snapshots, isEmpty);

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    expect(
      snapshots['library_state.json']?['categories'],
      contains('Background edit'),
    );
    expect(snapshots['memories_state.json']?['hearts'], {photo.id: 1});

    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox());
  });
}
