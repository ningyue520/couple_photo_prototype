import 'dart:convert';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/vault_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/services/sync/lan_realtime_transport.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const _storage = MethodChannel('couple_photo_prototype/storage');
const _vision = MethodChannel('couple_photo_prototype/vision_index');
const _photo = PhotoItem(id: 'review_photo', assetPath: 'assets/review.jpg', caption: '静夜', aspectHint: 'portrait', timeLabel: '12:00');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: GalleryThemeId.warmPaper, ambientTintEnabled: false);
  setUp(() => messenger.setMockMethodCallHandler(_storage, (call) async => call.method == 'read' ? null : true));
  tearDown(() {
    messenger.setMockMethodCallHandler(_storage, null);
    messenger.setMockMethodCallHandler(_vision, null);
  });

  testWidgets('F-04 a solo whisper never satisfies the mutual-heart chip', (tester) async {
    final (library, memory) = await _openSearch(tester, theme);
    memory.addWhisper(photoId: _photo.id, author: '我', text: '只有我留言');
    final facet = find.byKey(const Key('search_facet_mutual_heart_chip'));
    await tester.ensureVisible(facet);
    await tester.tap(facet);
    await tester.pumpAndSettle();
    expect(find.text('当前筛选条件下暂无匹配照片'), findsOneWidget);
    expect(library.orderedPhotoEntries.any((entry) => entry.photo.id == _photo.id), isTrue);
  });

  testWidgets('F-04 a deleted whisper disappears with the search sheet still open and the native hit unchanged', (tester) async {
    final (library, memory) = await _openSearch(tester, theme);
    var nativeQueries = 0;
    messenger.setMockMethodCallHandler(_vision, (call) async {
      if (call.method != 'querySearchIndex') return null;
      nativeQueries++;
      return {'matches': [{'photoId': _photo.id, 'albumId': library.albums.last.albumId, 'matchedField': 'whispers'}]};
    });
    memory.addWhisper(photoId: _photo.id, author: '我', text: '落日橘海');
    await tester.enterText(find.byKey(const Key('memory_search_input')), '落日橘海');
    await tester.pump(const Duration(milliseconds: 140));
    await tester.pumpAndSettle();
    expect(nativeQueries, greaterThan(0));
    expect(find.text('悄悄话命中'), findsOneWidget);
    memory.removePhotoInteractions([_photo.id]);
    await tester.pumpAndSettle();
    expect(find.text('悄悄话命中'), findsNothing);
  });

  test('F-05 displayed short code selects only the paired LAN endpoint', () {
    const peer = SyncPeerPresence(deviceId: 'partner', memberId: 'other', deviceName: 'Partner', host: '192.168.1.8', port: 48813);
    final code = pairedLanShortCode('space1', peer.deviceId, peer.port!);
    SyncPeerPresence? resolve(Iterable<SyncPeerPresence> peers, {String spaceId = 'space1'}) => resolvePairedLanShortCode(
      code: code, spaceId: spaceId, localDeviceId: 'mine', peers: peers,
    );
    expect(code, matches(RegExp(r'^\d{6}$')));
    expect(resolve([peer]), same(peer));
    expect(resolve([peer], spaceId: 'other-space'), isNull);
    expect(resolve([peer, peer]), isNull);
    expect(resolve([]), isNull);
  });

  testWidgets('F-08 recovered shared-photo history retains two clips and plays both in order', (tester) async {
    final entries = [
      for (var i = 1; i <= 2; i++)
        ExchangeDiaryEntry(entryId: 'take_$i', photoId: _photo.id, authorMemberId: 'partner', createdAtMs: i, text: '第 $i 条', voiceBlobHash: 'vn_history_$i.m4a', voiceDurationMs: 1100),
    ];
    final disk = jsonEncode({'archivedExchangeDiary': [for (final entry in entries) entry.toJson()]});
    messenger.setMockMethodCallHandler(_storage, (call) async => call.method == 'read' ? disk : true);
    final memory = MemoryInteractionStore();
    final couple = CoupleSpaceStore();
    addTearDown(memory.dispose);
    addTearDown(couple.dispose);
    await memory.load();
    expect(memory.archivedExchangeDiaryFor(_photo.id), entries);
    expect(memory.allVoiceFileNames, {'vn_history_1.m4a', 'vn_history_2.m4a'});
    final played = <String>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: CouplePostcardExchangePanel(
      store: couple, theme: theme, photoId: _photo.id, historyOnly: true,
      archivedEntries: memory.archivedExchangeDiaryFor(_photo.id),
      onPlayVoiceEntry: (entry) async { played.add(entry.voiceBlobHash); return true; },
    )))));
    await tester.tap(find.byKey(const Key('postcard_voice_playlist_btn')));
    await tester.pumpAndSettle();
    expect(played, ['vn_history_1.m4a', 'vn_history_2.m4a']);
    expect(find.byKey(const Key('postcard_diary_input')), findsNothing);
    final vaultItem = VaultPhotoItem(id: _photo.id, vaultFileName: 'photo.wyv', originalAlbumId: 'album', originalAlbumTitle: '相册', addedAt: 1, archivedExchangeDiary: entries);
    expect(VaultPhotoItem.fromJson(vaultItem.toJson()).archivedExchangeDiary, entries);
  });
}

Future<(AlbumLibraryStore, MemoryInteractionStore)> _openSearch(WidgetTester tester, AdaptivePhotoTheme theme) async {
  final library = AlbumLibraryStore();
  final memory = MemoryInteractionStore();
  addTearDown(library.dispose);
  addTearDown(memory.dispose);
  await library.load();
  await memory.load();
  library.createAlbum(title: '回忆', initialPhotos: [_photo]);
  await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) => Scaffold(body: TextButton(
    onPressed: () => showMemorySearchSheet(context, libraryStore: library, interactionStore: memory, theme: theme, onOpenAlbum: (_) {}, onOpenPhoto: (_, _) {}),
    child: const Text('打开检索'),
  )))));
  await tester.tap(find.text('打开检索'));
  await tester.pumpAndSettle();
  return (library, memory);
}
