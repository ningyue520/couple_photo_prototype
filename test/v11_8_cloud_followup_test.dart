import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:couple_photo_prototype/services/sync/cloud_sync_transport.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

CloudHttpResponse response(
  int status, [
  Map<String, Object?> body = const {},
]) => CloudHttpResponse(
  statusCode: status,
  bodyBytes: Uint8List.fromList(utf8.encode(jsonEncode(body))),
);

class ControlledClient implements CloudHttpClient {
  bool holdUpload = false;
  final uploadStarted = Completer<void>();
  final uploadResponse = Completer<CloudHttpResponse>();
  bool holdQuota = false;
  final quotaStarted = Completer<void>();
  final quotaResponse = Completer<CloudHttpResponse>();
  final refreshStarted = Completer<void>();
  final refreshResponse = Completer<CloudHttpResponse>();
  @override
  Future<CloudHttpResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    Uint8List? bodyBytes,
    Duration timeout = const Duration(seconds: 15),
  }) {
    if (uri.path.endsWith('/blobs/presign') && holdUpload) {
      return Future.value(
        response(200, {
          'url': 'https://storage.example.com/blob',
          'mode': 'worker_signed_relay',
        }),
      );
    }
    if (holdUpload && method == 'PUT') {
      holdUpload = false;
      uploadStarted.complete();
      return uploadResponse.future;
    }
    if (holdQuota && uri.path.endsWith('/quota')) {
      holdQuota = false;
      quotaStarted.complete();
      return quotaResponse.future;
    }
    if (uri.path == CloudApiRoutes.sessionRefreshPath) {
      refreshStarted.complete();
      return refreshResponse.future;
    }
    if (uri.path == CloudApiRoutes.healthPath) {
      return Future.value(
        response(200, {
          'status': 'ok',
          'e2eeRequired': true,
          'zeroKnowledge': true,
        }),
      );
    }
    return Future.value(response(200));
  }

  @override
  Future<void> close() async {}
}

SyncTransportConfig config(
  String endpoint,
  String member,
  String device,
  String token,
) => SyncTransportConfig(
  spaceId: 'space_1',
  memberId: member,
  deviceId: device,
  cloudBaseUrl: endpoint,
  sessionToken: 'access_$token',
  extra: {
    'refreshToken': 'refresh_$token',
    'accessTokenExpiresAtMs': 9999999999999,
  },
);

void main() {
  for (final status in [200, 401, 403]) {
    test('stale refresh $status cannot change replacement session', () async {
      final client = ControlledClient();
      final credentials = InMemoryCloudSessionCredentialStore();
      final transport = CloudSyncTransport(
        httpClient: client,
        credentialStore: credentials,
        enableRealtimeWebSocket: false,
      );
      addTearDown(transport.dispose);
      expect(
        await transport.connect(
          config('https://first.example.com', 'member_a', 'device_a', 'a'),
        ),
        isTrue,
      );
      final oldRefresh = transport.refreshSession();
      await client.refreshStarted.future;
      expect(
        await transport.connect(
          config('https://second.example.com', 'member_b', 'device_b', 'b'),
        ),
        isTrue,
      );
      client.refreshResponse.complete(
        response(
          status,
          status == 200
              ? {
                  'spaceId': 'space_1',
                  'memberId': 'member_a',
                  'deviceId': 'device_a',
                  'accessToken': 'old_rotated',
                  'refreshToken': 'old_rotated_refresh',
                }
              : {'error': status == 403 ? 'DEVICE_REVOKED' : 'TOKEN_EXPIRED'},
        ),
      );
      expect(await oldRefresh, isNull);
      expect(transport.currentAccessToken, 'access_b');
      expect(transport.currentRefreshToken, 'refresh_b');
      expect(transport.isAuthenticated, isTrue);
      expect(credentials.peek('space_1')?.memberId, 'member_b');
      expect(credentials.peek('space_1')?.accessToken, 'access_b');
    });
  }
  test('stale quota revocation cannot clear replacement session', () async {
    final client = ControlledClient();
    final credentials = InMemoryCloudSessionCredentialStore();
    final transport = CloudSyncTransport(
      httpClient: client,
      credentialStore: credentials,
      enableRealtimeWebSocket: false,
    );
    addTearDown(transport.dispose);
    expect(
      await transport.connect(
        config('https://first.example.com', 'member_a', 'device_a', 'a'),
      ),
      isTrue,
    );
    client.holdQuota = true;
    final oldQuota = transport.fetchQuota();
    await client.quotaStarted.future;
    expect(
      await transport.connect(
        config('https://second.example.com', 'member_b', 'device_b', 'b'),
      ),
      isTrue,
    );
    client.quotaResponse.complete(response(403, {'error': 'DEVICE_REVOKED'}));
    expect(await oldQuota, isNull);
    expect(transport.currentAccessToken, 'access_b');
    expect(transport.isAuthenticated, isTrue);
    expect(credentials.peek('space_1')?.accessToken, 'access_b');
  });
  test(
    'completed old upload cannot mark the new repository as uploaded',
    () async {
      final client = ControlledClient();
      final transport = CloudSyncTransport(
        httpClient: client,
        credentialStore: InMemoryCloudSessionCredentialStore(),
        enableRealtimeWebSocket: false,
      );
      addTearDown(transport.dispose);
      expect(
        await transport.connect(
          config('https://first.example.com', 'member_a', 'device_a', 'a'),
        ),
        isTrue,
      );
      client.holdUpload = true;
      final oldUpload = transport.uploadBlob(
        blobHash: 'a' * 64,
        tier: SyncBlobTier.thumbnail,
        encryptedBytes: Uint8List(32),
      );
      await client.uploadStarted.future;
      expect(
        await transport.connect(
          config('https://second.example.com', 'member_b', 'device_b', 'b'),
        ),
        isTrue,
      );
      client.uploadResponse.complete(response(200));
      expect((await oldUpload).ok, isFalse);
      expect(transport.isAuthenticated, isTrue);
    },
  );
}
