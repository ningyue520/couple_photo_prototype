import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/couple_space_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/models/voice_note_model.dart';
import 'package:couple_photo_prototype/pages/time_capsules_page.dart';
import 'package:couple_photo_prototype/pages/wax_envelope_unseal_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_library_bridge.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_sync_protocol.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/utils/image_providers.dart';
import 'package:couple_photo_prototype/widgets/couple_postcard_exchange_panel.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/time_capsule_editor_sheet.dart';
import 'package:couple_photo_prototype/widgets/wax_delivery_glow_dialog.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_reveal_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _envelopeChannel = MethodChannel(
  'couple_photo_prototype/envelope',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _voiceChannel = MethodChannel(
  'couple_photo_prototype/voice_note',
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 300]) async {
  await tester.pump();
  const step = Duration(milliseconds: 40);
  final count = (totalMs / 40).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

Future<void> _runZeroError(
  WidgetTester tester,
  String label,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final prev = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = prev;
  }
  final uncaught = tester.takeException();
  expect(
    errors,
    isEmpty,
    reason: '$label 捕获到 FlutterError:\n${errors.join('\n---\n')}',
  );
  expect(uncaught, isNull, reason: '$label 发生未捕获异常: $uncaught');
}

Widget _wrapViewport({
  required Size size,
  required AdaptivePhotoTheme theme,
  required Widget child,
  double textScale = 1.0,
  bool disableAnimations = false,
}) {
  return MediaQuery(
    data: MediaQueryData(
      size: size,
      devicePixelRatio: 1.0,
      textScaler: TextScaler.linear(textScale),
      disableAnimations: disableAnimations,
    ),
    child: MaterialApp(
      theme: AppTheme.buildTheme(pack: theme.pack),
      builder: (context, inner) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: disableAnimations,
        ),
        child: inner ?? const SizedBox.shrink(),
      ),
      home: child,
    ),
  );
}

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  late Directory tempDir;
  late String tempPhotoPath;
  late Map<String, String> memoryFiles;

  setUpAll(() async {
    tempDir = Directory.systemTemp.createTempSync('v117_wax_capsule_');
    tempPhotoPath = await writeTempTestPhoto(tempDir);
  });

  tearDownAll(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  void installMocks({
    Future<Object?> Function(MethodCall call)? onEnvelopeCall,
    Future<Object?> Function(MethodCall call)? onVoiceCall,
  }) {
    memoryFiles = <String, String>{};
    TimeCapsulesPage.resetDeletedRemoteCapsuleCacheForTesting();

    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final file =
          (args?['fileName'] as String?) ??
          (args?['key'] as String?) ??
          'default';
      if (call.method == 'read' || call.method == 'readJson') {
        return memoryFiles[file];
      }
      if (call.method == 'readDetailed') {
        if (!memoryFiles.containsKey(file)) {
          return <String, Object?>{'ok': true, 'exists': false};
        }
        return <String, Object?>{
          'ok': true,
          'exists': true,
          'content': memoryFiles[file],
        };
      }
      if (call.method == 'write' || call.method == 'writeJson') {
        memoryFiles[file] =
            (args?['content'] as String?) ?? (args?['value'] as String?) ?? '';
        return true;
      }
      if (call.method == 'writeDetailed') {
        memoryFiles[file] = (args?['content'] as String?) ?? '';
        return <String, Object?>{'ok': true};
      }
      return null;
    });

    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (_) async => true);
    messenger.setMockMethodCallHandler(_syncChannel, (_) async {
      throw MissingPluginException('test pure-memory sync fallback');
    });
    messenger.setMockMethodCallHandler(_voiceChannel, (call) async {
      if (onVoiceCall != null) return onVoiceCall(call);
      if (call.method == 'readVoiceFileBytes') {
        return Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]);
      }
      if (call.method == 'writeVoiceFileBytes') return true;
      return null;
    });
    messenger.setMockMethodCallHandler(_envelopeChannel, (call) async {
      if (onEnvelopeCall != null) return onEnvelopeCall(call);
      return <String, Object?>{
        'status': 'ok',
        'photoCount': 1,
        'motionCount': 0,
        'estimatedBytes': 2048,
        'encrypted': false,
        'filePath': '${tempDir.path}/demo.withyou-capsule',
      };
    });
  }

  tearDown(() {
    GlassToast.dismiss();
    for (final ch in <MethodChannel>[
      _storageChannel,
      _hapticsChannel,
      _soundChannel,
      _ritualsWidgetChannel,
      _envelopeChannel,
      _syncChannel,
      _voiceChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
  });

  group('V11.7 P0-1 · 伴侣加密胶囊统一解密启封协调器（不丢正文/不吞破蜡仪式/单次回执）', () {
    testWidgets(
      'openTimeCapsuleWithUnifiedReveal 破蜡前完整解密还原正文/印章/署名/纪念日，点稍后 0 落盘，破蜡后单次落盘与回执',
      (tester) async {
        installMocks();
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final libA = AlbumLibraryStore();
        final libB = AlbumLibraryStore();
        final ritB = RitualsStore();
        await libA.load();
        await libB.load();
        await ritB.load();
        addTearDown(libA.dispose);
        addTearDown(libB.dispose);
        addTearDown(ritB.dispose);

        var clockMs = DateTime(2026, 6, 1, 10, 0).millisecondsSinceEpoch;
        final spaceA = CoupleSpaceStore(
          initialMemberId: 'mem_a_01',
          initialDeviceId: 'dev_a_01',
          initialDisplayName: '阿泽',
          initialDeviceName: '阿泽的手机',
          nowMsProvider: () => clockMs += 1000,
        );
        final spaceB = CoupleSpaceStore(
          initialMemberId: 'mem_b_01',
          initialDeviceId: 'dev_b_01',
          initialDisplayName: '小满',
          initialDeviceName: '小满的手机',
          nowMsProvider: () => clockMs += 1000,
        );
        addTearDown(spaceA.dispose);
        addTearDown(spaceB.dispose);

        final invite = await spaceA.createWaxPairingInvite(
          spaceName: '阿泽与小满',
        );
        await spaceB.acceptWaxPairingInvite(invite, myDisplayName: '小满');
        spaceA.completePairingWithPartner(
          partnerMemberId: spaceB.myMemberId,
          partnerDisplayName: '小满',
          partnerDeviceId: spaceB.myDeviceId,
          partnerPublicKeyB64: spaceB.myPublicKeyB64,
          partnerDeviceName: '小满的手机',
        );

        final bridgeB = CoupleLibraryBridge(
          libraryStore: libB,
          coupleSpaceStore: spaceB,
          ritualsStore: ritB,
        );
        addTearDown(bridgeB.dispose);

        final dueUnlock = DateTime(2026, 6, 1, 9, 0);
        final sentCapsule = TimeCapsuleEntry(
          id: 'cap_partner_enc_01',
          title: '给小满的松青密信',
          body: '破蜡瞬间才能看见的秘密情书正文。',
          senderLabel: '永远爱你的阿泽',
          sealStyle: WaxSealStyle.pineStar,
          createdAtMs: DateTime(2025, 6, 1).millisecondsSinceEpoch,
          unlockAtMs: dueUnlock.millisecondsSinceEpoch,
          linkedAnniversaryTitle: '五周年纪念',
          voiceNote: const VoiceNoteAttachment(
            voiceFileName: 'vn_partner123456.m4a',
            durationMs: 12000,
            waveformBars: <double>[0.2, 0.5, 0.8],
            recordedAtMs: 1700000000000,
            authorLabel: '阿泽',
          ),
        );

        // 通过 P0-3 完整加密投递器封装密文并回放到 B 端
        final status = await deliverTimeCapsuleToCoupleSpace(
          capsule: sentCapsule,
          coupleSpaceStore: spaceA,
          libraryStore: libA,
        );
        // 未连线传输通道时必须准确返回 queuedOffline 而非 deliveredLive
        expect(status, CoupleCapsuleDeliveryStatus.queuedOffline);

        final deliveredNotice = spaceA.mergeEngine.capsules[sentCapsule.id]!;
        // 模拟 B 端落盘：仅存密文，body 为空、sealStyle 为默认
        await spaceB.deliverRemoteTimeCapsule(
          capsuleId: sentCapsule.id,
          title: sentCapsule.title,
          unlockAtMs: sentCapsule.unlockAtMs,
          sealedCiphertextB64: deliveredNotice.sealedCiphertextB64,
        );
        final sealedLocalB = await ritB.importPartnerCapsule(
          TimeCapsuleEntry(
            id: sentCapsule.id,
            title: sentCapsule.title,
            body: '',
            senderLabel: 'Ta',
            sealStyle: WaxSealStyle.amberHearts,
            createdAtMs: sentCapsule.createdAtMs,
            unlockAtMs: sentCapsule.unlockAtMs,
            isFromPartner: true,
            sealedCiphertextB64: deliveredNotice.sealedCiphertextB64,
          ),
          libraryStore: libB,
        );
        expect(sealedLocalB.body, isEmpty);
        expect(sealedLocalB.isSealed, isTrue);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        final openNow = DateTime(2026, 6, 1, 12, 0);

        await _runZeroError(tester, 'UnifiedRevealPartnerCapsule', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              disableAnimations: true,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      key: const Key('trigger_unified_reveal_btn'),
                      onPressed: () {
                        unawaited(
                          openTimeCapsuleWithUnifiedReveal(
                            ctx,
                            capsule: ritB.timeCapsuleById(sentCapsule.id)!,
                            ritualsStore: ritB,
                            theme: theme,
                            libraryStore: libB,
                            coupleSpaceStore: spaceB,
                            coupleLibraryBridge: bridgeB,
                            now: openNow,
                          ),
                        );
                      },
                      child: const Text('统一启封'),
                    ),
                  ),
                ),
              ),
            ),
          );

          // 1) 点开 -> 点「稍后」：绝不提前标记 opened、不发 capsuleOpen
          await tester.tap(find.byKey(const Key('trigger_unified_reveal_btn')));
          await _pumpFrames(tester, 260);
          expect(
            find.byKey(const Key('wax_envelope_reveal_dialog')),
            findsOneWidget,
          );
          expect(find.textContaining('五周年纪念'), findsOneWidget);

          await tester.tap(find.byKey(const Key('wax_envelope_later_btn')));
          await _pumpFrames(tester, 240);
          expect(ritB.timeCapsuleById(sentCapsule.id)!.isSealed, isTrue);
          expect(
            spaceB.pendingOutboundOps
                .where((o) => o.type == SyncOpType.capsuleOpen)
                .length,
            0,
          );

          // 2) 再次打开并破蜡 -> 展示解密后的完整正文/署名/纪念日，落盘保留全部字段且单次入队 capsuleOpen
          await tester.tap(find.byKey(const Key('trigger_unified_reveal_btn')));
          await _pumpFrames(tester, 260);
          await tester.tap(
            find.byKey(const Key('wax_envelope_seal_tap_target')),
          );
          await _pumpFrames(tester, 320);

          expect(find.textContaining('破蜡瞬间才能看见的秘密情书正文。'), findsOneWidget);
          expect(find.textContaining('永远爱你的阿泽'), findsOneWidget);
          expect(find.textContaining('五周年纪念'), findsOneWidget);

          final saved = ritB.timeCapsuleById(sentCapsule.id)!;
          expect(saved.isOpened, isTrue);
          expect(saved.body, '破蜡瞬间才能看见的秘密情书正文。');
          expect(saved.senderLabel, '永远爱你的阿泽');
          expect(saved.sealStyle, WaxSealStyle.pineStar);
          expect(saved.linkedAnniversaryTitle, '五周年纪念');
          expect(saved.voiceNote?.voiceFileName, 'vn_partner123456.m4a');

          final capsuleOpenOps = spaceB.pendingOutboundOps
              .where((o) => o.type == SyncOpType.capsuleOpen)
              .toList();
          expect(capsuleOpenOps.length, 1, reason: '破蜡只允许单次入队 capsuleOpen');
        });
      },
    );
  });

  group('V11.7 P0-2 & P1-2 · 生产默认确认卡、失败不静默与 SAF 完成态停留 >= 240ms', () {
    testWidgets(
      'WaxDeliveryGlowDialog 失败展示明确错误不静默回退；慢异步返回后绿勾至少停留 240ms',
      (tester) async {
        installMocks();
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await _runZeroError(tester, 'GlowFailureAndSafMinHold', () async {
          // A. 嵌入式失败（dismissOnFailure: false）：显式展示错误横幅绝不静默
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: Scaffold(
                body: WaxDeliveryGlowDialog(
                  theme: theme,
                  heroValue: '2027.05.20',
                  details: const <WaxDeliveryDetailRow>[
                    WaxDeliveryDetailRow(label: '收件人', value: '小满'),
                  ],
                  dismissOnFailure: false,
                  failureHint: '存储空间不足，请清理后重试',
                  onConfirm: () async => false,
                ),
              ),
            ),
          );
          await tester.pump();
          await tester.tap(
            find.byKey(const Key('wax_delivery_glow_confirm_btn')),
          );
          await _pumpFrames(tester, 200);
          expect(
            find.byKey(const Key('wax_delivery_glow_error_banner')),
            findsOneWidget,
          );
          expect(find.text('存储空间不足，请清理后重试'), findsOneWidget);

          // B. 模拟 SAF 耗时 1200ms 超过 800ms 动画后返回：绿色完成态至少停留 240ms 再收口
          bool? dialogResult;
          final safCompleter = Completer<bool>();
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      key: const Key('open_saf_glow_btn'),
                      onPressed: () async {
                        dialogResult = await showWaxDeliveryGlowDialog(
                          ctx,
                          theme: theme,
                          heroValue: '2027.05.20',
                          details: const <WaxDeliveryDetailRow>[
                            WaxDeliveryDetailRow(label: '收件人', value: '本机目录'),
                          ],
                          deliveredHint: '已安全封缄打包',
                          onConfirm: () => safCompleter.future,
                        );
                      },
                      child: const Text('打开'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.byKey(const Key('open_saf_glow_btn')));
          await _pumpFrames(tester, 220);
          await tester.tap(
            find.byKey(const Key('wax_delivery_glow_confirm_btn')),
          );
          // 推进 1200ms，动画已走到 1.0，但 SAF 仍在等待
          await _pumpFrames(tester, 1200);
          expect(find.byKey(const Key('wax_delivery_glow_dialog')), findsOneWidget);

          // SAF 返回 true -> 进入绿色完成态
          safCompleter.complete(true);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.text('已安全封缄打包'), findsOneWidget);
          expect(
            find.byKey(const Key('wax_delivery_glow_dialog')),
            findsOneWidget,
            reason: 'SAF 返回后仅 120ms 时完成态不应同帧闪退',
          );

          // 再推进 160ms（累计 280ms >= 240ms）后优雅收口
          await tester.pump(const Duration(milliseconds: 160));
          await _pumpFrames(tester, 240);
          expect(find.byKey(const Key('wax_delivery_glow_dialog')), findsNothing);
          expect(dialogResult, isTrue);
        });
      },
    );

    testWidgets(
      'showTimeCapsuleEditorSheet 生产默认 confirmBeforeSeal=true：点再检查一下不落盘',
      (tester) async {
        installMocks();
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lib = AlbumLibraryStore();
        final rit = RitualsStore();
        await lib.load();
        await rit.load();
        addTearDown(lib.dispose);
        addTearDown(rit.dispose);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await _runZeroError(tester, 'DefaultConfirmBeforeSeal', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      key: const Key('open_default_editor'),
                      onPressed: () {
                        unawaited(
                          showTimeCapsuleEditorSheet(
                            ctx,
                            theme: theme,
                            libraryStore: lib,
                            ritualsStore: rit,
                          ),
                        );
                      },
                      child: const Text('写信'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.byKey(const Key('open_default_editor')));
          await _pumpFrames(tester, 300);

          await tester.enterText(
            find.byKey(const Key('capsule_editor_body_input')),
            '默认开启前置核对卡测试正文',
          );
          await _pumpFrames(tester, 100);
          await tester.tap(find.byKey(const Key('capsule_editor_hold_seal_btn')));
          await _pumpFrames(tester, 1240);

          expect(
            find.byKey(const Key('wax_delivery_glow_dialog')),
            findsOneWidget,
          );
          // 点「再检查一下」应退回编辑且不落盘
          await tester.tap(find.byKey(const Key('wax_delivery_glow_cancel_btn')));
          await _pumpFrames(tester, 260);
          expect(rit.timeCapsules, isEmpty);
          expect(find.byKey(const Key('time_capsule_editor_sheet')), findsOneWidget);
        });
      },
    );
  });

  group('V11.7 P0-4 · RemoteTimeCapsuleDeliveryCard 防双写、精准倒计时与真实印章', () {
    testWidgets(
      '有 onOpened 接管时不抢先调 openRemoteTimeCapsule；剩余 10 分钟精确显示分钟而非 1 天',
      (tester) async {
        installMocks();
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var nowMs = DateTime(2026, 7, 1, 12, 0).millisecondsSinceEpoch;
        final spaceA = CoupleSpaceStore(
          initialMemberId: 'mem_a_02',
          initialDeviceId: 'dev_a_02',
          initialDisplayName: '阿泽',
          nowMsProvider: () => nowMs += 100,
        );
        final spaceB = CoupleSpaceStore(
          initialMemberId: 'mem_b_02',
          initialDeviceId: 'dev_b_02',
          initialDisplayName: '小满',
          nowMsProvider: () => nowMs += 100,
        );
        addTearDown(spaceA.dispose);
        addTearDown(spaceB.dispose);

        final invite = await spaceA.createWaxPairingInvite(spaceName: '双人小屋');
        await spaceB.acceptWaxPairingInvite(invite, myDisplayName: '小满');
        spaceA.completePairingWithPartner(
          partnerMemberId: spaceB.myMemberId,
          partnerDisplayName: '小满',
          partnerDeviceId: spaceB.myDeviceId,
          partnerPublicKeyB64: spaceB.myPublicKeyB64,
        );

        final payloadPlain = Uint8List.fromList(
          utf8.encode(
            jsonEncode(<String, Object?>{
              'body': '十分钟后见',
              'sealStyle': WaxSealStyle.pineStar.storageKey,
            }),
          ),
        );
        final encrypted = await spaceA.encryptMediaBlob(
          blobHash: 'capsule:rc_10m',
          plainBytes: payloadPlain,
        );
        final sealed = 'v2_enc:${base64UrlEncode(encrypted!)}';

        final unlock10m = nowMs + const Duration(minutes: 10).inMilliseconds;
        await spaceB.deliverRemoteTimeCapsule(
          capsuleId: 'rc_10m',
          title: '十分钟惊喜',
          unlockAtMs: unlock10m,
          sealedCiphertextB64: sealed,
        );
        final notice10m = spaceB.mergeEngine.capsules['rc_10m']!;

        final dueNotice = RemoteTimeCapsuleNotice(
          capsuleId: 'rc_due',
          title: '已到期胶囊',
          senderMemberId: spaceA.myMemberId,
          unlockAtMs: nowMs - 60000,
          createdAtMs: nowMs - 3600000,
          sealedCiphertextB64: sealed,
        );

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );
        var hostCallbackCount = 0;

        await _runZeroError(tester, 'RemoteCardPrecisionAndNoDoubleWrite', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: Scaffold(
                body: Column(
                  children: <Widget>[
                    RemoteTimeCapsuleDeliveryCard(
                      store: spaceB,
                      theme: theme,
                      capsule: notice10m,
                      nowMsProvider: () => nowMs,
                    ),
                    RemoteTimeCapsuleDeliveryCard(
                      store: spaceB,
                      theme: theme,
                      capsule: dueNotice,
                      nowMsProvider: () => nowMs,
                      onOpened: () => hostCallbackCount++,
                    ),
                  ],
                ),
              ),
            ),
          );
          await _pumpFrames(tester, 260);

          expect(find.text('距火漆解锁还有 10 分钟'), findsOneWidget);
          expect(find.textContaining('还有 1 天'), findsNothing);

          // 印章异步解密还原为松青星月
          final medallions = tester
              .widgetList<WaxSealMedallionWidget>(
                find.byType(WaxSealMedallionWidget),
              )
              .toList();
          expect(medallions.first.style, WaxSealStyle.pineStar);

          final beforeOps = spaceB.pendingOutboundOps
              .where((o) => o.type == SyncOpType.capsuleOpen)
              .length;
          await tester.tap(find.byKey(const Key('remote_capsule_open_btn_rc_due')));
          await _pumpFrames(tester, 200);
          expect(hostCallbackCount, 1);
          final afterOps = spaceB.pendingOutboundOps
              .where((o) => o.type == SyncOpType.capsuleOpen)
              .length;
          expect(
            afterOps,
            beforeOps,
            reason: '有 onOpened 宿主接管时卡片绝不可抢先入队 openRemoteTimeCapsule',
          );
        });
      },
    );
  });

  group('V11.7 P1-3 & P1-4 · 火漆拆封冷却提示/全量合并/重选文件/防幽灵裂图与同步图打包', () {
    test('applyWaxEnvelopeImport 去重跳过时绝不回退发件方旧路径造幽灵裂图，且正确回填 sha256', () async {
      installMocks();
      final store = AlbumLibraryStore();
      await store.load();
      addTearDown(store.dispose);

      final imported = AlbumModel(
        albumId: 'remote_a',
        title: '海边合集',
        date: '2026.07.01',
        subtitle: '',
        coupleLabel: '我们',
        coverPhotoId: 'p1',
        closingLine: '',
        photos: const <PhotoItem>[
          PhotoItem(
            id: 'p1',
            assetPath: '/sender/device/valid.jpg',
            timeLabel: '10:00',
            dateLabel: '2026.07.01',
            caption: '有效照片',
            aspectHint: 'portrait',
            location: '青岛',
          ),
          PhotoItem(
            id: 'p2',
            assetPath: '/sender/device/deduped_ghost.jpg',
            timeLabel: '10:05',
            dateLabel: '2026.07.01',
            caption: '原生二次去重跳过',
            aspectHint: 'portrait',
            location: '青岛',
            motionVideoPath: '/sender/device/ghost_motion.mp4',
          ),
        ],
      );

      final outcome = store.applyWaxEnvelopeImport(
        importedAlbum: imported,
        importedPhotoFiles: const <String, String>{
          '/sender/device/valid.jpg': '/data/user_photos/env_valid.photo',
        },
        importedPhotoSha256s: const <String, String>{
          '/data/user_photos/env_valid.photo': 'abc123sha',
        },
      );

      expect(outcome.addedCount, 1);
      expect(outcome.album.photos.length, 1);
      expect(outcome.album.photos.first.assetPath, '/data/user_photos/env_valid.photo');
      expect(outcome.album.photos.first.sha256, 'abc123sha');
      expect(
        outcome.album.photos.any((p) => p.assetPath.contains('deduped_ghost')),
        isFalse,
      );
    });

    testWidgets(
      'WaxEnvelopeUnsealPage 显示口令冷却倒计时、解除 8 本合并截断可选第 10 本并提供重选文件入口',
      (tester) async {
        installMocks(
          onEnvelopeCall: (call) async {
            switch (call.method) {
              case 'inspectEnvelope':
                return <String, Object?>{
                  'status': 'needs_passphrase',
                  'sessionId': 'sess_cd_1',
                  'packageType': 'single_album_delta',
                  'encrypted': true,
                  'albumTitle': '冷却测试册',
                  'coverMeta': <String, Object?>{'senderLabel': '阿泽'},
                };
              case 'unlockEnvelope':
                final pass =
                    (call.arguments as Map<Object?, Object?>)['passphrase'];
                if (pass == 'bad000') {
                  return <String, Object?>{
                    'status': 'needs_passphrase',
                    'sessionId': 'sess_cd_1',
                    'packageType': 'single_album_delta',
                    'encrypted': true,
                    'errorCode': 'wrong_passphrase',
                    'cooldownRemainingMs': 12000,
                    'coverMeta': <String, Object?>{'senderLabel': '阿泽'},
                  };
                }
                return <String, Object?>{
                  'status': 'ready',
                  'sessionId': 'sess_cd_1',
                  'packageType': 'single_album_delta',
                  'encrypted': true,
                  'albumTitle': '冷却测试册',
                  'photoCount': 1,
                  'coverMeta': <String, Object?>{'senderLabel': '阿泽'},
                };
              case 'cancelEnvelopeSession':
                return <String, Object?>{'ok': true};
              default:
                return null;
            }
          },
        );

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final store = AlbumLibraryStore();
        final mem = MemoryInteractionStore();
        final rit = RitualsStore();
        await store.load();
        await mem.load();
        await rit.load();
        addTearDown(store.dispose);
        addTearDown(mem.dispose);
        addTearDown(rit.dispose);

        for (var i = 1; i <= 10; i++) {
          store.createAlbum(title: '测试相册 #$i');
        }
        final tenthAlbum = store.albums.firstWhere((a) => a.title == '测试相册 #10');
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await _runZeroError(tester, 'UnsealCooldownAndAllAlbums', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: WaxEnvelopeUnsealPage(
                theme: theme,
                libraryStore: store,
                interactionStore: mem,
                ritualsStore: rit,
                initialUri: 'content://test/cool.withyou-album',
              ),
            ),
          );
          await _pumpFrames(tester, 300);

          // 顶栏存在「重选文件」入口
          expect(
            find.byKey(const Key('wax_unseal_repick_file_btn')),
            findsOneWidget,
          );

          // 触发冷却期 -> 清晰展示冷却倒计时而非误报「口令不正确」
          await tester.enterText(
            find.byKey(const Key('wax_unseal_passphrase_input')),
            'bad000',
          );
          await tester.tap(find.byKey(const Key('wax_unseal_unlock_btn')));
          await _pumpFrames(tester, 200);
          expect(find.textContaining('请 12 秒后再试'), findsOneWidget);
          expect(find.textContaining('口令不正确'), findsNothing);

          // 等待冷却结束再输入正确口令解锁 -> 增量合并列表可见第 10 本相册
          await tester.pump(const Duration(seconds: 12));
          await _pumpFrames(tester, 200);
          await tester.enterText(
            find.byKey(const Key('wax_unseal_passphrase_input')),
            '666888',
          );
          await tester.tap(find.byKey(const Key('wax_unseal_unlock_btn')));
          await _pumpFrames(tester, 240);

          await tester.ensureVisible(find.byKey(const Key('wax_unseal_mode_merge')));
          await tester.tap(find.byKey(const Key('wax_unseal_mode_merge')));
          await _pumpFrames(tester, 200);

          expect(
            find.byKey(Key('wax_unseal_merge_target_${tenthAlbum.albumId}')),
            findsOneWidget,
          );
        });
      },
    );

    testWidgets(
      'WaxEnvelopeExportSheet 导出 sync://blob/ 同步图本地缓存，且英文 errorCode 转大白话无黑话',
      (tester) async {
        Map<Object?, Object?>? lastArgs;
        var shouldFail = true;
        installMocks(
          onEnvelopeCall: (call) async {
            if (call.method == 'exportSingleAlbum') {
              lastArgs = call.arguments as Map<Object?, Object?>?;
              if (shouldFail) {
                return <String, Object?>{
                  'status': 'failure',
                  'errorCode': 'disk_full',
                };
              }
              return <String, Object?>{
                'status': 'ok',
                'photoCount': 1,
                'motionCount': 0,
                'estimatedBytes': 1024,
                'encrypted': false,
                'filePath': '/cache/ok.withyou-album',
              };
            }
            return null;
          },
        );
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        PhotoImageProviders.registerSyncBlobFile(
          'abcdef1234567890',
          tempPhotoPath,
          isOriginal: true,
        );

        final store = AlbumLibraryStore();
        final mem = MemoryInteractionStore();
        await store.load();
        await mem.load();
        addTearDown(store.dispose);
        addTearDown(mem.dispose);

        final album = store.createAlbum(
          title: '同步照片册',
          initialPhotos: const <PhotoItem>[
            PhotoItem(
              id: 'sync_p1',
              assetPath: 'sync://blob/abcdef1234567890',
              timeLabel: '12:00',
              dateLabel: '2026.07.02',
              caption: '伴侣同步照片',
              aspectHint: 'portrait',
              location: '大理',
            ),
          ],
        );
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await _runZeroError(tester, 'ExportSyncBlobAndFriendlyErrors', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      key: const Key('open_export_sync'),
                      onPressed: () {
                        unawaited(
                          showWaxEnvelopeExportSheet(
                            ctx,
                            theme: theme,
                            album: album,
                            libraryStore: store,
                            interactionStore: mem,
                          ),
                        );
                      },
                      child: const Text('导出'),
                    ),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.byKey(const Key('open_export_sync')));
          await _pumpFrames(tester, 300);

          // 确认无 AES-256 / 3840px 技术黑话
          expect(find.textContaining('AES-256'), findsNothing);
          expect(find.textContaining('3840px'), findsNothing);

          // 首次提交模拟 disk_full：确认卡关闭回退宿主并显示中文友好错误，不暴露英文 disk_full
          await tester.ensureVisible(
            find.byKey(const Key('wax_export_share_btn')),
          );
          await tester.tap(find.byKey(const Key('wax_export_share_btn')));
          await _pumpFrames(tester, 240);
          await tester.tap(
            find.byKey(const Key('wax_delivery_glow_confirm_btn')),
          );
          await _pumpFrames(tester, 320);

          expect(find.textContaining('手机剩余存储空间不足'), findsOneWidget);
          expect(find.textContaining('disk_full'), findsNothing);
          expect(lastArgs?['photoPaths'], <String>[tempPhotoPath]);

          // 清理空间后二次确认成功导出
          shouldFail = false;
          await tester.tap(find.byKey(const Key('wax_export_share_btn')));
          await _pumpFrames(tester, 240);
          await tester.tap(
            find.byKey(const Key('wax_delivery_glow_confirm_btn')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('wax_envelope_export_sheet')), findsNothing);
        });
      },
    );
  });

  group('V11.7 P1-6/7 & P2-2/3/4 · 月末钳制、横屏滚轮零溢出、持久化删远端胶囊与展信画布修复', () {
    test('addMonthsClamped 杜绝 8/31 半年后进位成 3/3 与闰年 2/29 一年后变 3/1', () {
      expect(
        addMonthsClamped(DateTime(2026, 8, 31, 18, 30), 6),
        DateTime(2027, 2, 28, 18, 30),
      );
      expect(
        addMonthsClamped(DateTime(2027, 8, 31, 9, 0), 6),
        DateTime(2028, 2, 29, 9, 0),
      );
      expect(
        addMonthsClamped(DateTime(2024, 2, 29, 12, 0), 12),
        DateTime(2025, 2, 28, 12, 0),
      );
    });

    testWidgets(
      '5 列机械滚轮在手机横屏 640×360 @1.5x 零溢出，且标题输入实时更新「标题 ✓」',
      (tester) async {
        installMocks();
        const phoneLandscape = Size(640, 360);
        tester.view.physicalSize = phoneLandscape;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lib = AlbumLibraryStore();
        final rit = RitualsStore();
        await lib.load();
        await rit.load();
        addTearDown(lib.dispose);
        addTearDown(rit.dispose);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await _runZeroError(tester, 'LandscapeWheelAndTitleChip', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: phoneLandscape,
              textScale: 1.5,
              theme: theme,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      key: const Key('open_ls_editor'),
                      onPressed: () {
                        unawaited(
                          showTimeCapsuleEditorSheet(
                            ctx,
                            theme: theme,
                            libraryStore: lib,
                            ritualsStore: rit,
                          ),
                        );
                      },
                      child: const Text('写信'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.byKey(const Key('open_ls_editor')));
          await _pumpFrames(tester, 300);

          // 标题输入实时更新芯片为「标题 ✓」
          await tester.tap(find.byKey(const Key('capsule_tool_title_btn')));
          await _pumpFrames(tester, 200);
          await tester.enterText(
            find.byKey(const Key('capsule_editor_title_input')),
            '实时响应标题',
          );
          await _pumpFrames(tester, 120);
          expect(find.text('标题 ✓'), findsOneWidget);

          // 打开 5 列机械滚轮：横屏 360dp 高 + 1.5x 字体必须零溢出
          final pill = find.byKey(const Key('capsule_custom_datetime_pill'));
          await tester.ensureVisible(pill);
          await tester.tap(pill);
          await _pumpFrames(tester, 300);
          expect(
            find.byKey(const Key('capsule_wheel_datetime_sheet')),
            findsOneWidget,
          );
          await tester.tap(find.byKey(const Key('capsule_wheel_confirm_btn')));
          await _pumpFrames(tester, 200);
        });
      },
    );

    testWidgets(
      '已删远端胶囊持久化防重启复活 & 已启封珍藏卡片具备删除钮 & 提前启封顶字与收录附图新建「时光胶囊珍藏」册',
      (tester) async {
        installMocks();
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final lib = AlbumLibraryStore();
        final rit = RitualsStore();
        await lib.load();
        await rit.load();
        addTearDown(lib.dispose);
        addTearDown(rit.dispose);

        // 先建一本无关首册，验证「收录附图进相册」绝不塞进首册
        final unrelatedFirstAlbum = lib.createAlbum(title: '无关首册');
        var nowMs = DateTime(2026, 8, 1, 10, 0).millisecondsSinceEpoch;
        final spaceA = CoupleSpaceStore(
          initialMemberId: 'mem_a_03',
          initialDeviceId: 'dev_a_03',
          initialDisplayName: '阿泽',
          nowMsProvider: () => nowMs += 100,
        );
        final spaceB = CoupleSpaceStore(
          initialMemberId: 'mem_b_03',
          initialDeviceId: 'dev_b_03',
          initialDisplayName: '小满',
          nowMsProvider: () => nowMs += 100,
        );
        addTearDown(spaceA.dispose);
        addTearDown(spaceB.dispose);
        final invite = await spaceA.createWaxPairingInvite(spaceName: '双人小屋');
        await spaceB.acceptWaxPairingInvite(invite, myDisplayName: '小满');
        spaceA.completePairingWithPartner(
          partnerMemberId: spaceB.myMemberId,
          partnerDisplayName: '小满',
          partnerDeviceId: spaceB.myDeviceId,
          partnerPublicKeyB64: spaceB.myPublicKeyB64,
        );

        // A 投递一封远端胶囊，同时存在在 B 的远端表和本地表
        await spaceB.deliverRemoteTimeCapsule(
          capsuleId: 'cap_del_persist',
          title: '删后永不复活信',
          unlockAtMs: nowMs + 86400000,
          sealedCiphertextB64: base64UrlEncode(utf8.encode('{"body":"hi"}')),
        );
        final localCap = await rit.importPartnerCapsule(
          TimeCapsuleEntry(
            id: 'cap_del_persist',
            title: '删后永不复活信',
            body: 'hi',
            createdAtMs: nowMs,
            unlockAtMs: nowMs + 86400000,
            isFromPartner: true,
          ),
          libraryStore: lib,
        );
        final openedCap = await rit.addTimeCapsule(
          title: '已启封可删信',
          body: '珍藏正文',
          unlockAt: DateTime(2026, 7, 1),
          attachedPhotoPaths: <String>[tempPhotoPath],
          createdAt: DateTime(2026, 6, 1),
          libraryStore: lib,
        );
        await rit.openTimeCapsule(
          openedCap.id,
          early: true,
          now: DateTime(2026, 6, 15),
          libraryStore: lib,
        );

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.warmPaper,
        );

        await _runZeroError(tester, 'PersistDeletedRemoteAndRevealFixes', () async {
          // 1) 删除本地同 ID 胶囊 -> 持久化墓碑 -> 重置内存缓存模拟重启后，远端同 ID 胶囊绝不复活
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: TimeCapsulesPage(
                theme: theme,
                libraryStore: lib,
                ritualsStore: rit,
                coupleSpaceStore: spaceB,
                clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          await tester.tap(
            find.byKey(ValueKey<String>('capsule_delete_${localCap.id}')),
          );
          await _pumpFrames(tester, 240);
          await tester.tap(find.text('删除'));
          await _pumpFrames(tester, 300);

          // 模拟 App 重启：清空内存缓存后重建页面
          TimeCapsulesPage.resetDeletedRemoteCapsuleCacheForTesting();
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: TimeCapsulesPage(
                theme: theme,
                libraryStore: lib,
                ritualsStore: rit,
                coupleSpaceStore: spaceB,
                clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
              ),
            ),
          );
          await _pumpFrames(tester, 300);
          expect(find.text('删后永不复活信'), findsNothing);

          // 切到已启封珍藏 Tab 验证已启封卡片带删除钮
          await tester.tap(find.byKey(const Key('capsules_tab_opened')));
          await _pumpFrames(tester, 240);
          expect(
            find.byKey(ValueKey<String>('capsule_delete_${openedCap.id}')),
            findsOneWidget,
          );

          // 2) 展信画布：提前启封顶字绝不错写「已到期」；收录附图自动新建「时光胶囊珍藏」册不塞进无关首册
          final earlyEntry = rit.timeCapsuleById(openedCap.id)!;
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              disableAnimations: true,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: TextButton(
                      key: const Key('open_early_reveal_btn'),
                      onPressed: () {
                        unawaited(
                          showTimeCapsuleRevealExperience(
                            ctx,
                            theme: theme,
                            capsule: earlyEntry,
                            libraryStore: lib,
                            ritualsStore: rit,
                            isEarlyOpen: true,
                          ),
                        );
                      },
                      child: const Text('展信'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.byKey(const Key('open_early_reveal_btn')));
          await _pumpFrames(tester, 240);
          expect(find.textContaining('提前启封时光胶囊信'), findsOneWidget);
          expect(find.textContaining('已到期'), findsNothing);

          // 破蜡展开后点「收录附图进相册」
          await tester.tap(
            find.byKey(const Key('wax_envelope_seal_tap_target')),
          );
          await _pumpFrames(tester, 280);
          final saveBtn = find.byKey(
            const Key('capsule_save_photos_to_album_btn'),
          );
          await tester.ensureVisible(saveBtn);
          await tester.tap(saveBtn);
          await _pumpFrames(tester, 260);

          expect(
            lib.albumById(unrelatedFirstAlbum.albumId)!.photos,
            isEmpty,
            reason: '收录胶囊附图绝不可塞进无关首册',
          );
          final capsuleAlbum = lib.albums
              .where((a) => a.title == '时光胶囊珍藏')
              .firstOrNull;
          expect(capsuleAlbum, isNotNull);
          expect(capsuleAlbum!.photos.length, 1);
        });
      },
    );
  });
}
