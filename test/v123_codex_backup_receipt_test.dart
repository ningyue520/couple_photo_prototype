import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('export receipt reports integrity only after native verification', () {
    final verified = BackupExportResult.fromRaw(<String, Object?>{
      'status': 'success',
      'photoCount': 12,
      'motionPhotoCount': 2,
      'integrityVerified': true,
    });
    expect(verified.status, BackupOpStatus.success);
    expect(verified.photoCount, 12);
    expect(verified.motionPhotoCount, 2);
    expect(verified.integrityVerified, isTrue);

    final unsupported = BackupExportResult.fromRaw(<String, Object?>{
      'status': 'success',
      'integrityVerified': 'true',
    });
    expect(unsupported.integrityVerified, isFalse);
    final legacy = BackupExportResult.fromRaw(<String, Object?>{
      'status': 'success',
    });
    expect(legacy.integrityVerified, isFalse);
  });
}