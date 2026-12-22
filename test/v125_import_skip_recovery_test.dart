import 'dart:io';

import 'package:couple_photo_prototype/services/media_import_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('uncommitted skip requires the original recorded bytes', () async {
    final directory = await Directory.systemTemp.createTemp('withyou_skip_');
    addTearDown(() => directory.delete(recursive: true));
    final original = File('${directory.path}/original.jpg');
    await original.writeAsString('abc');
    const digest =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
    final item = SkippedImportItem(
      index: 0,
      matchedPhotoId: 'photo',
      originalPath: original.path,
      originalSha256: digest,
    );
    Future<bool> verify() =>
        item.verifyOriginal(currentPath: original.path, currentSha256: digest);
    expect(await verify(), isTrue);
    await original.writeAsString('changed');
    expect(await verify(), isFalse);
    await original.delete();
    expect(await verify(), isFalse);
    expect(
      await const SkippedImportItem(
        index: 0,
        matchedPhotoId: 'photo',
      ).verifyOriginal(currentPath: original.path, currentSha256: digest),
      isFalse,
    );
  });
}
