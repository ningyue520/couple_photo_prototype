import 'dart:convert';
import 'package:couple_photo_prototype/utils/photo_edit_fields.dart';
import 'package:couple_photo_prototype/data/offline_geo_catalog.dart';
import 'package:couple_photo_prototype/utils/photo_metadata_override_helper.dart';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/photo_palette_extractor.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/mock_sync_transport.dart';

class CountingTransport extends MockDualDeviceTransport {
  CountingTransport({required super.hub,required super.deviceId});
  int uploads=0;
  @override
  Future<SyncBlobTransferResult> uploadBlob({required String blobHash,required SyncBlobTier tier,required Uint8List encryptedBytes}){
    uploads++;
    return super.uploadBlob(blobHash:blobHash,tier:tier,encryptedBytes:encryptedBytes);
  }
}

class TestClock {
  TestClock(this.nowMs);
  int nowMs;
  int call() => nowMs;
  void advance(int deltaMs) => nowMs += deltaMs;
}

class DeviceNode {
  DeviceNode({
    required this.library,
    required this.interaction,
    required this.rituals,
    required this.space,
    required this.bridge,
    required this.transport,
  });

  final AlbumLibraryStore library;
  final MemoryInteractionStore interaction;
  final RitualsStore rituals;
  final CoupleSpaceStore space;
  final CoupleLibraryBridge bridge;
  final CountingTransport transport;

  Future<void> dispose() async {
    bridge.dispose();
    await transport.dispose();
    space.dispose();
    library.dispose();
    interaction.dispose();
    rituals.dispose();
  }
}

PhotoItem makePhoto(
  String id, {
  String assetPath = 'assets/sample/demo.jpg',
  String caption = '海边散步',
  String location = '厦门',
  String dateLabel = '2026.05.20',
  String? sha256,
  int takenAtMs = 1779235200000,
}) {
  return PhotoItem(
    id: id,
    assetPath: assetPath,
    timeLabel: '18:30',
    dateLabel: dateLabel,
    caption: caption,
    aspectHint: 'portrait',
    location: location,
    createdAtMs: takenAtMs,
    takenAtMs: takenAtMs,
    takenTimeSource: 'manual',
    sha256: sha256,
  );
}

Future<ExtractedPhotoPalette> stubPalette(String _) async =>
    const ExtractedPhotoPalette(
      primaryHex: '#2A2220',
      secondaryHex: '#3A2E2B',
      highlightHex: '#DDA8B3',
      isLight: false,
    );

Future<({DeviceNode alice, DeviceNode bob, MockSyncRelayHub hub, TestClock clock})>
createPairedBridgeNodes({int startMs = 1765000000000}) async {
  final clock = TestClock(startMs);
  final hub = MockSyncRelayHub(nowMsProvider: clock.call);

  final aliceLib = AlbumLibraryStore(
    extractPalette: stubPalette,
    useDetailedStorage: false,
  );
  final bobLib = AlbumLibraryStore(
    extractPalette: stubPalette,
    useDetailedStorage: false,
  );
  final aliceInt = MemoryInteractionStore(useDetailedStorage: false);
  final bobInt = MemoryInteractionStore(useDetailedStorage: false);
  final aliceRituals = RitualsStore();
  final bobRituals = RitualsStore();

  final aliceSpace = CoupleSpaceStore(
    initialMemberId: 'member_alice',
    initialDeviceId: 'dev_alice_phone',
    initialDisplayName: '林晚',
    initialDeviceName: '林晚的手机',
    initialFormFactor: DeviceFormFactor.phone,
    nowMsProvider: clock.call,
  );
  final bobSpace = CoupleSpaceStore(
    initialMemberId: 'member_bob',
    initialDeviceId: 'dev_bob_tablet',
    initialDisplayName: '周序',
    initialDeviceName: '周序的平板',
    initialFormFactor: DeviceFormFactor.tablet,
    nowMsProvider: clock.call,
  );

  final invite = await aliceSpace.createWaxPairingInvite(
    spaceName: '同框双人相册',
    customSpaceId: 'spc_bridge_e2e',
  );
  await bobSpace.acceptWaxPairingInvite(invite, myDisplayName: '周序');
  aliceSpace.completePairingWithPartner(
    partnerMemberId: bobSpace.myMemberId,
    partnerDisplayName: '周序',
    partnerDeviceId: bobSpace.myDeviceId,
    partnerPublicKeyB64: bobSpace.myPublicKeyB64,
  );

  final aliceTransport = CountingTransport(hub:hub, deviceId: aliceSpace.myDeviceId);
  final bobTransport = CountingTransport(hub:hub, deviceId: bobSpace.myDeviceId);
  await aliceSpace.connectTransport(aliceTransport);
  await bobSpace.connectTransport(bobTransport);

  final aliceBridge = CoupleLibraryBridge(
    libraryStore: aliceLib,
    coupleSpaceStore: aliceSpace,
    interactionStore: aliceInt,
    ritualsStore: aliceRituals,
  );
  final bobBridge = CoupleLibraryBridge(
    libraryStore: bobLib,
    coupleSpaceStore: bobSpace,
    interactionStore: bobInt,
    ritualsStore: bobRituals,
  );

  return (
    alice: DeviceNode(
      library: aliceLib,
      interaction: aliceInt,
      rituals: aliceRituals,
      space: aliceSpace,
      bridge: aliceBridge,
      transport: aliceTransport,
    ),
    bob: DeviceNode(
      library: bobLib,
      interaction: bobInt,
      rituals: bobRituals,
      space: bobSpace,
      bridge: bobBridge,
      transport: bobTransport,
    ),
    hub: hub,
    clock: clock,
  );
}

final memoryFiles=<String,String>{};
void installStorage() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 为存储通道提供轻量内存回执，保证 softDeletePhotos 等持久化事务在单测中直接落盘成功。
  const storageChannel = MethodChannel('couple_photo_prototype/storage');
  setUp(() {
    memoryFiles.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, (call) async {
          final args = (call.arguments as Map?) ?? const <Object?, Object?>{};
          final fileName = args['fileName']?.toString() ?? '';
          switch (call.method) {
            case 'read':
              return memoryFiles[fileName];
            case 'readDetailed':
              return <String, Object?>{
                'ok': true,
                'content': memoryFiles[fileName],
              };
            case 'write':
              memoryFiles[fileName] = args['content']?.toString() ?? '';
              return true;
            case 'writeDetailed':
              memoryFiles[fileName] = args['content']?.toString() ?? '';
              return <String, Object?>{'ok': true};
            default:
              return true;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storageChannel, null);
  });

}
Future<void> syncNodes(DeviceNode a,DeviceNode b)async{
  await a.bridge.flushPendingBridgeTasks();
  await b.bridge.flushPendingBridgeTasks();
  await a.space.syncNow();
  await b.space.syncNow();
  await a.space.syncNow();
}
AlbumLibraryStore library()=>AlbumLibraryStore(extractPalette:stubPalette,useDetailedStorage:false);
void main(){
 installStorage();
 final edit=PhotoDateCityEdit(day:DateTime(2030,1,5),shift:true,city:OfflineGeoCatalog.searchCities('杭州').first);
 test('100 photos one notification, one event, exact media, restart and restore',()async{
   final lib=library();
   addTearDown(lib.dispose);
   final photos=List.generate(100,(i)=>makePhoto('p$i',sha256:'a'*64,takenAtMs:1779235200000+i*60000).copyWith(motionVideoPath:'/user_photos/$i.mp4'));
   final album=lib.createAlbum(title:'batch',initialPhotos:photos);
   lib.updatePhotoMeta(albumId:album.albumId,photoId:'p0',caption:'concurrent');
   final hearts=MemoryInteractionStore(useDetailedStorage:false);
   addTearDown(hearts.dispose);
   final baseline=hearts.heartCountFor(photos.first);hearts.addHeart('p0');
   var notified=0,events=0;
   lib.addListener(()=>notified++);
   lib.addLocalMutationListener((e){events++;expect(e.photoIds.length,100);});
   final timer=Stopwatch()..start();
   final updated=await lib.batchUpdatePhotoDateAndCity(photos,edit);
   timer.stop();
   expect(timer.elapsedMicroseconds,lessThan(60000));
   expect(notified,1);expect(events,1);
   expect(updated.first.caption,'concurrent');expect(hearts.heartCountFor(photos.first),baseline+1);
   for(final p in updated){
     final old=photos.firstWhere((x)=>x.id==p.id);
     expect((p.sha256,p.assetPath,p.motionVideoPath),(old.sha256,old.assetPath,old.motionVideoPath));
     expect(p.originalTakenAtMs,old.takenAtMs);
     expect(p.takenAtMs!-updated.first.takenAtMs!,old.takenAtMs!-photos.first.takenAtMs!);
   }
   await lib.flushChanges();
   final reload=library();addTearDown(reload.dispose);await reload.load();
   final saved=reload.albumById(album.albumId)!.photos;
   expect(saved.every((p)=>p.hasDateOverride&&p.hasCityOverride),isTrue);
   await reload.batchRestorePhotoDateAndCity(saved);
   await reload.flushChanges();
   final restored=library();addTearDown(restored.dispose);await restored.load();
   for(final p in restored.albumById(album.albumId)!.photos){
     expect(p.hasDateOverride||p.hasCityOverride,false);
     expect(p.resolvedCity,isNull);
     expect(p.takenAtMs,photos.firstWhere((x)=>x.id==p.id).takenAtMs);
   }
 });
 test('shared edit, late caption and reverse restore send no media',()async{
   final pair=await createPairedBridgeNodes();
   final a=pair.alice,b=pair.bob;
   addTearDown(a.dispose);addTearDown(b.dispose);
   final p=makePhoto('source',sha256:'b'*64).copyWith(capturedUtcOffsetMinutes:480);
   final album=a.library.createAlbum(title:'shared',initialPhotos:[p]);
   await syncNodes(a,b);
   PhotoItem photo(DeviceNode n)=>n.library.albumById(album.albumId)!.photos.single;
   final before=a.transport.uploads+b.transport.uploads;
   pair.clock.advance(100);
   await a.library.batchUpdatePhotoDateAndCity([p],edit);
   b.library.updatePhotoMeta(albumId:album.albumId,photoId:p.id,caption:'parallel',location:p.location,dateLabel:p.dateLabel,timeLabel:p.timeLabel);
   await syncNodes(a,b);
   expect(photo(b).takenAtMs,greaterThan(p.takenAtMs!));
   expect(photo(b).takenAtMs,photo(a).takenAtMs);
   expect(photo(a).caption,'parallel');
   expect(photo(b).originalTakenAtMs,p.takenAtMs);
   expect(photo(b).resolvedCity,contains('杭州'));
   final snapshot=a.space.mergeEngine.exportFilteredSnapshotForPeer(isSameMemberDevice:false,myMemberId:a.space.myMemberId);
   final recovered=CoupleSyncMergeEngine();
   recovered.mergeFilteredSnapshot(snapshot,senderMemberId:a.space.myMemberId,myMemberId:b.space.myMemberId,allowedMemberIds:{a.space.myMemberId,b.space.myMemberId});
   expect(recovered.photos[p.id]!.editFields, isNotEmpty);
   final wire=recovered.photos[p.id]!.toJson();
   final legacy=SyncPhotoRecord.fromJson({...wire}..remove('editFields'));
   expect(legacy.editFields,isEmpty);
   expect(SyncPhotoRecord.fromJson({...wire,'futureOptional':true}).photoId,p.id);
   expect(jsonEncode(snapshot),isNot(contains('fineTags')));
   pair.clock.advance(100);
   await b.library.batchRestorePhotoDateAndCity([photo(b)]);
   await syncNodes(b,a);
   for(final n in [a,b]){
     expect(photo(n).takenAtMs,p.takenAtMs);
     expect(photo(n).location,p.location);
     expect(photo(n).resolvedCity,isNull);
     expect(photo(n).hasCityOverride||photo(n).hasDateOverride,false);
   }
   expect(a.transport.uploads+b.transport.uploads,before);
 });
 test('replacing capture date can clear an obsolete time zone',(){
   final p=makePhoto('zone').copyWith(capturedUtcOffsetMinutes:480);
   final materialized=applyEditFields(p,{'captureDate':jsonEncode({
     'dateLabel':'2026.12.16','timeLabel':'00:00','dateOverridden':false,
     'capturedUtcOffsetMinutes':null,
   })});
   expect(materialized.capturedUtcOffsetMinutes,isNull);
 });
 test('first share preserves prior edits when the partner adds another tag',()async{
   final pair=await createPairedBridgeNodes();
   final a=pair.alice,b=pair.bob;
   addTearDown(a.dispose);addTearDown(b.dispose);
   final before=makePhoto('pre-edited',sha256:'c'*64);
   final p=before.copyWith(
     originalCity:(location:before.location,resolvedCity:null,resolvedProvince:null),
     location:'杭州',resolvedCity:'杭州',resolvedProvince:'浙江',
     originalDate:(dateLabel:before.dateLabel,timeLabel:before.timeLabel,takenAtMs:before.takenAtMs,takenTimeSource:before.takenTimeSource),
     dateLabel:'2030.01.05',takenAtMs:1893801600000,
     capturedUtcOffsetMinutes:480,customTags:['prior']);
   final album=a.library.createAlbum(title:'shared',initialPhotos:[p]);
   await syncNodes(a,b);
   PhotoItem photo(DeviceNode n)=>n.library.albumById(album.albumId)!.photos.single;
   for(final n in [a,b]){
     expect(n.space.mergeEngine.photos[p.id]!.editFields['customTag:prior'],'1');
     expect(photo(n).resolvedProvince,p.resolvedProvince);
     expect(photo(n).originalCity,p.originalCity);
     expect(photo(n).originalDate,p.originalDate);
     expect(photo(n).capturedUtcOffsetMinutes,480);
   }
   pair.clock.advance(100);
   b.library.batchUpdatePhotoCustomTags([photo(b)],add:['new']);
   await syncNodes(b,a);
   for(final n in [a,b]){
     expect(photo(n).customTags,unorderedEquals(['prior','new']));
   }
   pair.clock.advance(100);
   b.library.batchUpdatePhotoCustomTags([photo(b)],add:[],remove:['prior']);
   await syncNodes(b,a);
   pair.clock.advance(100);
   await a.space.addPhoto(photoId:p.id,albumId:album.albumId,
     sha256:p.sha256!,editFields:photoEditDelta(null,p));
   await syncNodes(a,b);
   for(final n in [a,b]){
     expect(n.space.mergeEngine.photos[p.id]!.editFields['customTag:prior'],'0');
   }
 });
}
