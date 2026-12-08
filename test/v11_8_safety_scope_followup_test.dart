import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

Future<void> pumpUi(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

void main() {
  testWidgets('new device can compare identity-only emblems with an old peer', (
    tester,
  ) async {
    const channel = MethodChannel('test/followup_safety');
    var key = '';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'generateKeyPair':
              return {'publicKeyB64': 'pub_alice'};
            case 'storeSpaceMasterKey':
              return {'ok': true};
            case 'loadSpaceMasterKey':
              return {'hasKey': true, 'keyBase64': key};
            case 'getExclusiveBindingLock':
              return {'locked': false, 'spaceIdHash': ''};
            default:
              throw MissingPluginException();
          }
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final paired = await tester.runAsync(() async {
      final alice = CoupleSpaceStore(
        initialMemberId: 'mem_alice',
        initialDeviceId: 'dev_alice',
        initialDisplayName: 'Alice',
        syncChannel: channel,
        enableDiskPersistence: false,
        allowPureMemoryCryptoFallback: true,
      );
      final bob = CoupleSpaceStore(
        initialMemberId: 'mem_bob',
        initialDeviceId: 'dev_bob',
        initialDisplayName: 'Bob',
        enableDiskPersistence: false,
        allowPureMemoryCryptoFallback: true,
      );
      final invite = await alice.createWaxPairingInvite(spaceName: 'Test');
      key = invite.sharedSpaceKeyMaterial;
      await bob.acceptWaxPairingInvite(invite, myDisplayName: 'Bob');
      final receipt = await bob.buildPartnerPairingReceiptAsync(
        challengeCode: invite.challengeCode,
      );
      await alice.completePairingWithReceiptAsync(receipt!);
      return (alice, bob);
    });
    addTearDown(paired!.$1.dispose);
    addTearDown(paired.$2.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(412, 915);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.buildTheme(),
        home: CoupleSpaceHubPage(
          store: paired.$1,
          theme: AdaptivePhotoTheme.fromGalleryTheme(
            themeId: GalleryThemeId.warmPaper,
            ambientTintEnabled: false,
          ),
        ),
      ),
    );
    await pumpUi(tester);
    final panel = find.byKey(const Key('hub_privacy_verify_toggle'));
    await tester.ensureVisible(panel);
    await tester.tap(panel);
    await pumpUi(tester);
    final toggle = find.byKey(const Key('safety_verification_scope_toggle'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await pumpUi(tester);
    expect(
      tester
          .widget<Text>(
            find.byKey(const Key('safety_verification_description')),
          )
          .data,
      contains('不代表已验证当前空间密钥'),
    );
    expect(find.text('我已与伴侣核对上述 4 枚双方身份公钥纹章一致'), findsWidgets);
  });
}
