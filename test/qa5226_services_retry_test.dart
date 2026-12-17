import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/utils/photo_edit_fields.dart';
import 'package:flutter_test/flutter_test.dart';

import 'v12_2_stage2_n18_date_city_sync_e2e_test.dart' hide main;

void main() {
  installStorage();
  test('media retry preserves a newer weather edit on both devices', () async {
    final pair = await createPairedBridgeNodes();
    final a = pair.alice;
    final b = pair.bob;
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    final photo = makePhoto('weather-photo', sha256: 'd' * 64);
    final album = a.library.createAlbum(title: 'shared', initialPhotos: [photo]);
    await syncNodes(a, b);
    pair.clock.advance(100);
    await b.space.updatePhotoField(photoId: photo.id, field: 'weatherTag', value: 'rain');
    await syncNodes(b, a);
    expect(a.space.mergeEngine.photos[photo.id]!.weatherTag, 'rain');
    pair.clock.advance(100);
    await a.space.addPhoto(photoId: photo.id, albumId: album.albumId,
      sha256: photo.sha256!, weatherTag: photo.weatherTag,
      editFields: photoEditDelta(null, photo));
    await syncNodes(a, b);
    expect(a.space.mergeEngine.photos[photo.id]!.weatherTag, 'rain');
    expect(b.space.mergeEngine.photos[photo.id]!.weatherTag, 'rain');
  });
}
