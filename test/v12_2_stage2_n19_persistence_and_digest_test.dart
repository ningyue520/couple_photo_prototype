import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'dart:convert';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/album_order_helper.dart';
import 'package:couple_photo_prototype/services/startup_digest_service.dart';
import 'package:couple_photo_prototype/utils/photo_metadata_override_helper.dart';
import 'package:flutter_test/flutter_test.dart';
import 'v12_2_stage2_n18_date_city_sync_e2e_test.dart' hide main;

void main(){
 installStorage();
 for(final count in [30,100]){
 test('cold restart $count albums with pins and custom order',()async{
  final lib=library();addTearDown(lib.dispose);
  final ids=[for(var i=0;i<count;i++)lib.createAlbum(title:'album $i',initialPhotos:[makePhoto('p$i')]).albumId];
  final events=<LocalLibraryMutationEvent>[];
  lib.addLocalMutationListener(events.add);
  lib.commitAlbumReorder(ids.reversed.toList());
  lib.setAlbumPinned(ids.first,true);
  lib.setAlbumSortMode(AlbumSortMode.capturedYear);
  lib.setAlbumSortMode(AlbumSortMode.custom);
  expect(events,isEmpty);
  await lib.flushChanges();
  final reloaded=library();addTearDown(reloaded.dispose);
  await reloaded.load();
  final order=reloaded.albums.map((a)=>a.albumId).toList();
  expect(order,[ids.first,...ids.reversed.where((id)=>id!=ids.first)]);
  final digest=reloaded.buildStartupDigest();
  expect(digest.cards.first.isPinned,true);
  expect(digest.cards.map((a)=>a.albumId),order.take(StartupDigestService.maxCards));
  expect(digest.albumSortMode,AlbumSortMode.custom.wireName);
  expect(utf8.encode(jsonEncode(digest.toJson())).length,lessThanOrEqualTo(20480));
 });
 }
 test('storage freeze rejects all four mutations without a snapshot change',()async{
  final lib=library();addTearDown(lib.dispose);
  final album=lib.createAlbum(title:'frozen',initialPhotos:[makePhoto('p')]);
  await lib.flushChanges();
  final before=memoryFiles['library_state.json'];
  await lib.beginExclusiveStorageFreeze();
  expect(lib.isStorageFrozen,true);
  await expectLater(lib.batchUpdatePhotoDateAndCity(album.photos,PhotoDateCityEdit(day:DateTime(2029))),throwsStateError);
  expect(()=>lib.batchUpdatePhotoCustomTags(album.photos,add:['tag']),throwsStateError);
  lib.commitAlbumReorder([album.albumId]);
  lib.setAlbumPinned(album.albumId,true);
  expect(lib.albums.single.isPinned,false);expect(lib.albumSortMode,AlbumSortMode.recentlyUpdated);
  await lib.endExclusiveStorageFreeze();
  await lib.flushChanges();
  expect(memoryFiles['library_state.json'],before);
 });
 test('local pin and reorder emit no envelope and leave partner untouched',()async{
   final pair=await createPairedBridgeNodes();
   final a=pair.alice,b=pair.bob;
   addTearDown(a.dispose);addTearDown(b.dispose);
   for(var i=0;i<3;i++){a.library.createAlbum(title:'a$i',initialPhotos:[makePhoto('p$i')]);}
   await syncNodes(a,b);
   final before=b.library.albums.map((a)=>a.albumId).toList();
   expect(before.length,3);
   final n=pair.hub.observedEnvelopes.length;
   a.library.commitAlbumReorder(before.reversed.toList());
   a.library.setAlbumPinned(before.last,true);
   await syncNodes(a,b);
   expect(a.library.albums.first.albumId,before.last);
   expect(b.library.albums.map((a)=>a.albumId),before);
   expect(b.library.albums.any((a)=>a.isPinned),false);
   expect(pair.hub.observedEnvelopes.length,n);
   final wire=jsonEncode(a.space.mergeEngine.exportSnapshot());
   for(final key in ['isPinned','customAlbumOrderIds','albumSortMode']){expect(wire,isNot(contains(key)));}
 });
}