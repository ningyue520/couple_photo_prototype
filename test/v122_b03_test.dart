import 'dart:convert';

import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_merge_engine.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

SyncOp operation(
  String id,
  int clock,
  SyncOpType type,
  Map<String, Object?> payload,
) => SyncOp(
  opId: id,
  spaceId: 'space',
  entityId: 'photo',
  layer: SpaceIsolationLayer.shared,
  authorMemberId: 'member_a',
  deviceId: 'device_a',
  type: type,
  hlc: HlcTimestamp(physicalMs: clock, logicalCounter: 0, deviceId: 'device_a'),
  payload: payload,
);

void main() {
  const city =
      '{"location":"Old","resolvedCity":"Old","resolvedProvince":null,"cityOverridden":false}';
  const date =
      '{"dateLabel":"2020.01.01","timeLabel":"12:00","takenAtMs":123,"takenTimeSource":"manual","dateOverridden":false}';
  final initial = operation('initial', 100, SyncOpType.photoUpsert, {
    'albumId': 'album',
    'location': 'Origin',
    'dateLabel': '2019.01.01',
    'timeLabel': '10:00',
  });
  SyncOp edit(String id, int time, String field, String value) => operation(
    id,
    time,
    SyncOpType.photoFieldUpdate,
    {'field': field, 'value': value},
  );
  test('new scalar edits survive grouped edits in either delivery order', () {
    for (final reverse in [false, true]) {
      final e = CoupleSyncMergeEngine()..applyOp(initial);
      final updates = [
        edit('city', 200, 'captureCity', city),
        edit('date', 200, 'captureDate', date),
        edit('newcity', 300, 'location', 'New'),
        edit('newdate', 300, 'dateLabel', '2021.01.01'),
      ];
      for (final op in reverse ? updates.reversed : updates) {
        e.applyOp(op);
      }
      final photo = e.photos['photo']!;
      expect(photo.location, 'New');
      expect(photo.dateLabel, '2021.01.01');
      expect(photo.timeLabel, '12:00');
      expect(jsonDecode(photo.editFields['captureCity']!)['location'], 'New');
      expect(
        jsonDecode(photo.editFields['captureDate']!)['dateLabel'],
        '2021.01.01',
      );
    }
  });
  test(
    'upsert accepts and applies edit fields at same timestamp as scalar fields',
    () {
      final e = CoupleSyncMergeEngine()
        ..applyOp(
          operation('upsert', 100, SyncOpType.photoUpsert, {
            'albumId': 'album',
            'location': 'Old',
            'editFields': {'captureCity': city, 'customTag:cat': '1'},
          }),
        );
      expect(e.photos['photo']!.editFields['captureCity'], isNotNull);
      expect(e.photos['photo']!.editFields['customTag:cat'], '1');
    },
  );
  test('legacy upsert with unchanged scalar preserves structured metadata', () {
    final e = CoupleSyncMergeEngine()
      ..applyOp(initial)
      ..applyOp(edit('city', 200, 'captureCity', city))
      ..applyOp(
        operation('legacy', 300, SyncOpType.photoUpsert, {
          'albumId': 'album',
          'location': 'Old',
        }),
      );
    expect(
      jsonDecode(e.photos['photo']!.editFields['captureCity']!)['resolvedCity'],
      'Old',
    );
  });
  test('legacy scalar updates preserve the original values used for restore', () {
    const originalCity =
        '{"location":"Old","resolvedCity":"Old","resolvedProvince":null,"cityOverridden":true,"originalCity":{"location":"Origin","resolvedCity":null,"resolvedProvince":null}}';
    const originalDate =
        '{"dateLabel":"2020.01.01","timeLabel":"12:00","takenAtMs":123,"takenTimeSource":"manual","dateOverridden":true,"originalDate":{"dateLabel":"2019.01.01","timeLabel":"10:00","takenAtMs":100,"takenTimeSource":"exif"}}';
    final e = CoupleSyncMergeEngine()
      ..applyOp(initial)
      ..applyOp(edit('city', 200, 'captureCity', originalCity))
      ..applyOp(edit('date', 200, 'captureDate', originalDate))
      ..applyOp(edit('legacy-city', 300, 'location', 'New'))
      ..applyOp(edit('legacy-date', 300, 'dateLabel', '2021.01.01'));
    final photo = e.photos['photo']!;
    expect(
      jsonDecode(photo.editFields['captureCity']!)['originalCity']['location'],
      'Origin',
    );
    expect(
      jsonDecode(photo.editFields['captureDate']!)['originalDate']['dateLabel'],
      '2019.01.01',
    );
  });
  test('snapshot merge converges for both delivery orders', () {
    final grouped = CoupleSyncMergeEngine()
      ..applyOp(initial)
      ..applyOp(edit('city', 200, 'captureCity', city))
      ..applyOp(edit('date', 200, 'captureDate', date));
    final scalar = CoupleSyncMergeEngine()
      ..applyOp(initial)
      ..applyOp(edit('newcity', 300, 'location', 'New'))
      ..applyOp(edit('newdate', 300, 'dateLabel', '2021.01.01'));
    Map<String, Object?> snapshot(CoupleSyncMergeEngine e) =>
        e.exportFilteredSnapshotForPeer(
          isSameMemberDevice: false,
          myMemberId: 'member_a',
        );
    for (final reverse in [false, true]) {
      final target = CoupleSyncMergeEngine();
      for (final e in reverse ? [scalar, grouped] : [grouped, scalar]) {
        target.mergeFilteredSnapshot(
          snapshot(e),
          senderMemberId: 'member_a',
          myMemberId: 'member_b',
          allowedMemberIds: {'member_a', 'member_b'},
        );
      }
      final photo = target.photos['photo']!;
      expect(photo.location, 'New');
      expect(photo.dateLabel, '2021.01.01');
      expect(photo.timeLabel, '12:00');
      expect(jsonDecode(photo.editFields['captureCity']!)['location'], 'New');
      expect(
        jsonDecode(photo.editFields['captureDate']!)['dateLabel'],
        '2021.01.01',
      );
    }
  });
  test('newer structured edit supersedes older scalar in either order', () {
    final newer = edit('newgroup', 400, 'captureCity', city);
    final older = edit('oldscalar', 300, 'location', 'New');
    for (final reverse in [false, true]) {
      final e = CoupleSyncMergeEngine()..applyOp(initial);
      for (final op in reverse ? [newer, older] : [older, newer]) {
        e.applyOp(op);
      }
      final photo = e.photos['photo']!;
      expect(photo.location, 'Old');
      expect(
        jsonDecode(photo.editFields['captureCity']!)['resolvedCity'],
        'Old',
      );
    }
  });
  test('fresh snapshot with newer scalar keeps grouped data coherent', () {
    final source = CoupleSyncMergeEngine()
      ..applyOp(initial)
      ..applyOp(edit('city', 200, 'captureCity', city))
      ..applyOp(edit('newcity', 300, 'location', 'New'));
    final target = CoupleSyncMergeEngine();
    target.mergeFilteredSnapshot(
      source.exportFilteredSnapshotForPeer(
        isSameMemberDevice: false,
        myMemberId: 'member_a',
      ),
      senderMemberId: 'member_a',
      myMemberId: 'member_b',
      allowedMemberIds: {'member_a', 'member_b'},
    );
    final photo = target.photos['photo']!;
    expect(photo.location, 'New');
    expect(jsonDecode(photo.editFields['captureCity']!)['location'], 'New');
  });
}
