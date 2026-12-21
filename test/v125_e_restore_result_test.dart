import 'package:couple_photo_prototype/services/backup_archive_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('v125_restore_result_test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Object? response;
  setUp(() {
    messenger.setMockMethodCallHandler(channel, (call) async => response);
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('verification hold never implies safe automatic deletion', () {
    for (final status in ['failure', 'success']) {
      final pending = BackupRestoreResult.fromRaw({
        'status': status,
        'errorCode': 'committed_cleanup_verification_required',
      });
      expect(pending.verificationRequired, isTrue);
      expect(pending.cleanupPending, isTrue);
      expect(pending.pendingCleanupMessage, contains('待核实'));
      expect(pending.blockedByCommittedCleanup, status == 'failure');
    }
    final conflict = BackupRestoreResult.fromRaw({
      'status': 'success',
      'rollbackIncomplete': true,
      'committedCleanupPending': true,
    });
    expect(conflict.status, BackupOpStatus.failure);
    expect(conflict.pendingCleanupMessage, isNull);
  });

  test(
    'restore and migration distinguish committed cleanup from rejected request',
    () async {
      final service = BackupArchiveService(channel: channel);
      response = {
        'status': 'success',
        'cleanupPending': true,
        'committedCleanupPending': true,
        'errorCode': 'committed_cleanup_pending',
      };
      for (final result in [
        await service.commitRestore('session'),
        await service.receiveLanMigration('synthetic'),
      ]) {
        expect(result.status, BackupOpStatus.success);
        expect(result.cleanupPending, isTrue);
        expect(result.blockedByCommittedCleanup, isFalse);
        expect(result.pendingCleanupMessage, contains('恢复已生效'));
      }
      response = {
        'status': 'failure',
        'cleanupPending': true,
        'committedCleanupPending': true,
        'errorCode': 'committed_cleanup_pending',
      };
      for (final result in [
        await service.commitRestore('session'),
        await service.receiveLanMigration('synthetic'),
      ]) {
        expect(result.status, BackupOpStatus.failure);
        expect(result.blockedByCommittedCleanup, isTrue);
        expect(result.pendingCleanupMessage, contains('上次恢复已经生效'));
        expect(result.pendingCleanupMessage, isNot(contains('原图库已完整保留')));
      }
    },
  );

  test(
    'rollback pending and incomplete remain separate and legacy responses work',
    () {
      final rolled = BackupRestoreResult.fromRaw({
        'status': 'failure',
        'errorCode': 'rolled_back_cleanup_pending',
      });
      expect(rolled.rollbackIncomplete, isFalse);
      expect(rolled.cleanupPending, isTrue);
      expect(rolled.pendingCleanupMessage, contains('原图库已恢复'));
      final incomplete = BackupRestoreResult.fromRaw({
        'status': 'failure',
        'errorCode': 'rollback_incomplete',
      });
      expect(incomplete.rollbackIncomplete, isTrue);
      expect(incomplete.pendingCleanupMessage, isNull);
      final oldSuccess = BackupRestoreResult.fromRaw({'status': 'success'});
      expect(oldSuccess.cleanupPending, isFalse);
      expect(oldSuccess.pendingCleanupMessage, isNull);
      final malformed = BackupRestoreResult.fromRaw(null);
      expect(malformed.status, BackupOpStatus.failure);
      expect(malformed.errorCode, 'invalid_response');
    },
  );

  test(
    'channel exception keeps cleanup status for both entry points',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'committed_cleanup_pending');
      });
      final service = BackupArchiveService(channel: channel);
      final restored = await service.commitRestore('session');
      final migrated = await service.receiveLanMigration('synthetic');
      expect(restored.blockedByCommittedCleanup, isTrue);
      expect(migrated.blockedByCommittedCleanup, isTrue);
    },
  );
}
