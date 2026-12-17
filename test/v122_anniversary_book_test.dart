import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:couple_photo_prototype/data/love_bucket_list_catalog.dart';
import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/anniversary_book_print_renderer.dart';
import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/postcard_batch_print_renderer.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/anniversary_book_export_sheet.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AlbumLibraryStore library;
  late MemoryInteractionStore interactions;
  late RitualsStore rituals;
  final path = File('web/icons/Icon-512.png').absolute.path;
  PhotoItem photo(String id, {String? assetPath, int year = 2026}) => PhotoItem(
    id: id,
    assetPath: assetPath ?? path,
    dateLabel: '$year.04.21',
    caption: '在海边见面',
    timeLabel: '',
    aspectHint: 'portrait',
  );
  AnniversaryBook select([int? year]) => AnniversaryBook.select(
    library: library,
    interactions: interactions,
    rituals: rituals,
    year: year,
  );
  setUp(() {
    library = AlbumLibraryStore();
    interactions = MemoryInteractionStore();
    rituals = RitualsStore();
  });
  tearDown(() {
    library.dispose();
    interactions.dispose();
    rituals.dispose();
  });
  test('Only public originals enter the selected year and the page count is bounded', () {
    expect(select().pages, isEmpty);
    library.createAlbum(
      title: '一同出发',
      initialPhotos: [
        photo('public'),
        photo('old', year: 2024),
        photo('hidden'),
        photo('vault', assetPath: '/private_vault/x.wyv'),
        photo(
          'missing',
          assetPath: 'sync://blob/1234567890abcdef1234567890abcdef',
        ),
      ],
    );
    rituals.setHiddenPhotoIdsProvider(() => {'hidden'});
    final book = select(2026);
    expect(book.pages.length, 4);
    expect(book.pages.every((p) => p.entry?.photo.id == 'public'), isTrue);
    expect(book.missing, 1);
    expect(select().pages.any((p) => p.entry?.photo.id == 'old'), isTrue);
    library.createAlbum(
      title: '夏天',
      initialPhotos: List.generate(25, (i) => photo('extra$i')),
    );
    expect(select().pages.length, 16);
  });

  test('Book year follows completion day, notes need consent and inaccessible stories never print', () async {
    final album = library.createAlbum(
      title: '旧册',
      initialPhotos: [photo('old', year: 2022), photo('hidden')],
    );
    rituals.setHiddenPhotoIdsProvider(() => {'hidden'});
    for (final (i, id) in ['old', null, 'hidden'].indexed) {
      await rituals.completeBucketItem(
        itemId: LoveBucketCatalog.volume1[i].id,
        albumId: id == null ? null : album.albumId,
        photoId: id,
        completedDayKey: '2026-05-20',
        note: 'story-$i',
      );
    }
    final pages = select(2026).pages;
    expect(pages.every((p) => p.story.isEmpty), isTrue);
    expect(pages.any((p) => p.entry?.photo.id == 'old'), isTrue);
    expect(pages.any((p) => p.entry == null && p.section == '恋爱百事志'), isTrue);
    final consent = AnniversaryBook.select(
      library: library,
      interactions: interactions,
      rituals: rituals,
      year: 2026,
      includeNotes: true,
    );
    expect(
      consent.pages.map((p) => p.story).where((s) => s.isNotEmpty),
      unorderedEquals(['story-0', 'story-1']),
    );
    final result = await AnniversaryBookPrintRenderer.export(
      consent,
      cancel: BatchPrintCancelToken(),
      onSaved: (_) {},
      save: (_, _) async => const MediaFileActionResult(ok: true),
    );
    expect(result.saved, consent.pages.length);
  });
  test('Ten serial print spreads include a story and waveform with PNG print density', () async {
    final album = library.createAlbum(
      title: '一同出发',
      initialPhotos: List.generate(8, (i) => photo('p$i')),
    );
    interactions.setVoiceNote(
      'p1',
      VoiceNoteAttachment(
        voiceFileName: 'vn_booktest01.m4a',
        durationMs: 4600,
        waveformBars: List.generate(28, (i) => i / 28),
        recordedAtMs: 1745193600000,
      ),
    );
    await rituals.completeBucketItem(
      itemId: LoveBucketCatalog.volume1.first.id,
      photoId: 'p2',
      albumId: album.albumId,
      completedDayKey: '2026-04-21',
    );
    final book = select();
    expect(book.pages.length, 10);
    expect(book.pages.any((p) => p.voice), isTrue);
    expect(book.pages.any((p) => p.section == '恋爱百事志'), isTrue);
    final names = <String>[];
    final progress = <int>[];
    final open = <ui.Image>{};
    final oldCreate = ui.Image.onCreate;
    final oldDispose = ui.Image.onDispose;
    ui.Image.onCreate = open.add;
    ui.Image.onDispose = open.remove;
    addTearDown(() {
      ui.Image.onCreate = oldCreate;
      ui.Image.onDispose = oldDispose;
    });
    final result = await AnniversaryBookPrintRenderer.export(
      book,
      cancel: BatchPrintCancelToken(),
      onSaved: progress.add,
      save: (bytes, name) async {
        names.add(name);
        expect(open, isEmpty);
        final data = ByteData.sublistView(bytes);
        expect(data.getUint32(16), 2400);
        expect(data.getUint32(20), 1800);
        expect(String.fromCharCodes(bytes.sublist(37, 41)), 'pHYs');
        expect(data.getUint32(41), 11811);
        expect(data.getUint32(45), 11811);
        expect(data.getUint8(49), 1);
        final codec = await ui.instantiateImageCodec(bytes, targetWidth: 240);
        final frame = await codec.getNextFrame();
        expect(frame.image.height, 180);
        frame.image.dispose();
        codec.dispose();
        return const MediaFileActionResult(ok: true);
      },
    );
    expect(result.error, isNull);
    expect(result.saved, 10);
    expect(progress, List.generate(10, (i) => i + 1));
    expect(names.toSet().length, 10);
    expect(names.last, endsWith('_10.png'));
    expect(open, isEmpty);
  });

  test('Cancel, revoked access and failed gallery writes stop before the next spread', () async {
    library.createAlbum(title: '旅行', initialPhotos: [photo('a'), photo('b')]);
    for (final reason in ['cancel', 'failed', 'revoked']) {
      final cancel = BatchPrintCancelToken();
      var writes = 0;
      final result = await AnniversaryBookPrintRenderer.export(
        select(),
        cancel: cancel,
        onSaved: (_) {
          if (reason == 'cancel') cancel.cancel();
          if (reason == 'revoked') {
            rituals.setHiddenPhotoIdsProvider(() => {'a'});
          }
        },
        save: (bytes, name) async {
          writes++;
          return MediaFileActionResult(ok: reason != 'failed');
        },
      );
      expect(writes, 1);
      expect(result.cancelled, reason == 'cancel');
      expect(result.saved, reason == 'failed' ? 0 : 1);
      expect(result.error == null, reason == 'cancel');
    }
  });
  test(
    'permission wait rechecks hidden photos and cancellation before saving',
    () async {
      library.createAlbum(title: '旅行', initialPhotos: [photo('a')]);
      for (final action in ['hidden', 'cancel', 'denied']) {
        rituals.setHiddenPhotoIdsProvider(() => const {});
        final pending = Completer<bool>();
        final permissionRequested = Completer<void>();
        final cancel = BatchPrintCancelToken();
        var writes = 0;
        final operation = AnniversaryBookPrintRenderer.export(
          select(),
          cancel: cancel,
          onSaved: (_) {},
          requestPermission: () {
            permissionRequested.complete();
            return pending.future;
          },
          save: (_, _) async {
            writes++;
            return const MediaFileActionResult(ok: true);
          },
        );
        await permissionRequested.future.timeout(const Duration(seconds: 10));
        if (action == 'hidden') rituals.setHiddenPhotoIdsProvider(() => {'a'});
        if (action == 'cancel') cancel.cancel();
        pending.complete(action != 'denied');
        final result = await operation;
        expect(writes, 0, reason: action);
        expect(result.saved, 0, reason: action);
        expect(result.cancelled, action == 'cancel', reason: action);
        expect(result.error != null, action != 'cancel', reason: action);
      }
    },
  );

  testWidgets('Book actions stay reachable in compact windows at large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    library.createAlbum(title: '海边', initialPhotos: [photo('a')]);
    for (final (size, scale) in [
      (const Size(320, 420), 1.75),
      (const Size(360, 360), 1.5),
      (const Size(390, 844), 2.0),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: AnniversaryBookOption(
              library: library,
              interactions: interactions,
              rituals: rituals,
              theme: AdaptivePhotoTheme.fromGalleryTheme(
                themeId: GalleryThemeId.warmPaper,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('anniversary_book_option')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('全部时光'));
      await tester.tap(find.text('全部时光'));
      await tester.pumpAndSettle();
      final save = find.byKey(const Key('book_save'));
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      expect(save.hitTestable(), findsOneWidget);
      final close = find.byTooltip('关闭纪念书');
      await tester.ensureVisible(close);
      await tester.pumpAndSettle();
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(save, findsNothing);
      expect(tester.takeException(), isNull);
    }
  });
}
