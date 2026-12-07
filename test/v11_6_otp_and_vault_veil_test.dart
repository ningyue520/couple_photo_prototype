import 'dart:async';

import 'package:couple_photo_prototype/pages/couple_space_hub_page.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/sync/couple_space_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/theme/theme_typography.dart';
import 'package:couple_photo_prototype/utils/qr_code_encoder.dart';
import 'package:couple_photo_prototype/widgets/expandable_otp_capsule.dart';
import 'package:couple_photo_prototype/widgets/fluted_glass_veil_background.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/optical_surface_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _mediaChannel = MethodChannel(
  'couple_photo_prototype/media',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');

AdaptivePhotoTheme _makeTheme([
  GalleryThemeId id = GalleryThemeId.warmPaper,
]) => AdaptivePhotoTheme.fromGalleryTheme(
  themeId: id,
  ambientTintEnabled: false,
);

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 360]) async {
  await tester.pump();
  const step = Duration(milliseconds: 40);
  final count = (totalMs / 40).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

Future<List<FlutterErrorDetails>> _pumpWithErrorCapture(
  WidgetTester tester,
  Widget child, {
  required Size size,
  GalleryThemeId themeId = GalleryThemeId.warmPaper,
  double textScale = 1.0,
  bool disableAnimations = false,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final errors = <FlutterErrorDetails>[];
  final oldHandler = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    final pack = GalleryThemePack.of(themeId);
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        debugShowCheckedModeBanner: false,
        theme: AppTheme.buildTheme(pack: pack),
        builder: (context, widget) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: disableAnimations,
          ),
          child: widget!,
        ),
        home: child,
      ),
    );
    await _pumpFrames(tester, 240);
  } finally {
    FlutterError.onError = oldHandler;
  }
  return errors;
}

class _FakeVaultChannelHarness {
  bool initialized = true;
  bool unlocked = false;
  String mode = 'none';
  String primaryPin = '258369';
  bool biometricAvailable = true;
  bool biometricEnabled = true;
  Completer<void>? unlockGate;

  Map<String, Object?> _statusMap() => <String, Object?>{
    'initialized': initialized,
    'unlocked': unlocked,
    'mode': unlocked ? mode : 'none',
    'biometricAvailable': biometricAvailable,
    'biometricEnabled': biometricEnabled,
    'screenSecureEnabled': false,
    'lockoutRemainingMs': 0,
    'failedAttempts': 0,
  };

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_vaultChannel, _handleCall);
  }

  Future<Object?> _handleCall(MethodCall call) async {
    final args = call.arguments is Map
        ? Map<String, Object?>.from(
            (call.arguments as Map).map((k, v) => MapEntry(k.toString(), v)),
          )
        : const <String, Object?>{};
    switch (call.method) {
      case 'getVaultStatus':
        return _statusMap();
      case 'setupVault':
        primaryPin = (args['primaryPin'] as String?) ?? '';
        initialized = true;
        unlocked = true;
        mode = 'primary';
        return _statusMap();
      case 'unlockWithPin':
        if (unlockGate != null && !unlockGate!.isCompleted) {
          await unlockGate!.future;
        }
        final pin = (args['pin'] as String?) ?? '';
        if (pin == primaryPin && primaryPin.isNotEmpty) {
          unlocked = true;
          mode = 'primary';
          return _statusMap();
        }
        throw PlatformException(
          code: 'wrong_pin',
          details: <String, Object?>{
            'failedAttempts': 1,
            'remainingAttempts': 4,
          },
        );
      case 'lockVault':
        unlocked = false;
        mode = 'none';
        return _statusMap();
      case 'readVaultState':
        return '{"version":1,"items":[]}';
      case 'writeVaultState':
      case 'setScreenSecure':
      case 'setBiometricEnabled':
        return _statusMap();
      default:
        return true;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeVaultChannelHarness fakeVault;

  setUp(() {
    GlassToast.dismiss();
    FlutedGlassVeilBackground.resetShaderCacheForTesting();
    fakeVault = _FakeVaultChannelHarness()..install();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_syncChannel, (_) async {
      throw MissingPluginException('pure memory test');
    });
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_storageChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_mediaChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
  });

  tearDown(() {
    GlassToast.dismiss();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_syncChannel, null);
    messenger.setMockMethodCallHandler(_soundChannel, null);
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_mediaChannel, null);
    messenger.setMockMethodCallHandler(_wakelockChannel, null);
    messenger.setMockMethodCallHandler(_vaultChannel, null);
    messenger.setMockStreamHandler(_tiltChannel, null);
  });

  group('1. ExpandableOtpCapsule · 默认直显 6 格、粘贴/退格、收拢核验与错误回弹', () {
    testWidgets('默认直显 6 格 WithYouMono 槽、支持退格删字、一键粘贴满 6 位自动收拢并松青点亮', (
      tester,
    ) async {
      final verifyCompleter = Completer<bool?>();
      final changedLog = <String>[];
      String? completedCode;
      final theme = _makeTheme(GalleryThemeId.warmPaper);

      final errors = await _pumpWithErrorCapture(
        tester,
        Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: ExpandableOtpCapsule(
                theme: theme,
                digitsOnly: true,
                clipboardReader: () async => '520-814',
                minVerifyingDuration: Duration.zero,
                onChanged: changedLog.add,
                onCompleted: (code) {
                  completedCode = code;
                  return verifyCompleter.future;
                },
              ),
            ),
          ),
        ),
        size: const Size(390, 844),
      );
      expect(errors, isEmpty);

      // 默认直接展开 6 格，绝不藏成待点击按钮
      expect(find.byKey(const Key('otp_capsule_slots')), findsOneWidget);
      for (var i = 0; i < 6; i++) {
        expect(find.byKey(Key('otp_slot_$i')), findsOneWidget);
      }

      final expandedWidth = tester
          .getSize(find.byType(OpticalRimOverlay).first)
          .width;

      // 输入 4 位后退格删去 1 位
      await tester.enterText(
        find.byKey(const Key('otp_capsule_text_field')),
        '5208',
      );
      await tester.pump();
      expect(changedLog.last, '5208');
      expect(find.text('5'), findsOneWidget);
      expect(find.text('8'), findsOneWidget);

      final charText = tester.widget<Text>(find.text('5'));
      expect(charText.style?.fontFamily, ThemeTypography.monoNumeralFamily);

      await tester.enterText(
        find.byKey(const Key('otp_capsule_text_field')),
        '520',
      );
      await tester.pump();
      expect(changedLog.last, '520');
      expect(find.text('8'), findsNothing);

      // 一键粘贴 6 位码（自动去除连字符 '-'），填满 6 位自动进入收拢校验态
      await tester.tap(find.byKey(const Key('otp_capsule_paste_btn')));
      await _pumpFrames(tester, 480);

      expect(completedCode, '520814');
      expect(find.byKey(const Key('otp_capsule_status_pill')), findsOneWidget);
      expect(find.text('正在核验安全纹章…'), findsOneWidget);

      final collapsedWidth = tester
          .getSize(find.byType(OpticalRimOverlay).first)
          .width;
      expect(
        collapsedWidth,
        lessThan(expandedWidth),
        reason: '填满 6 位进入 verifying 应由临界阻尼弹簧平滑收拢宽度',
      );

      // 校验通过 -> 柔和松青点亮
      verifyCompleter.complete(true);
      await _pumpFrames(tester, 240);

      expect(find.text('安全纹章核验通过'), findsOneWidget);
      final checkIcon = tester.widget<Icon>(
        find.byIcon(Icons.check_circle_rounded),
      );
      expect(checkIcon.color, theme.successColor);
    });

    testWidgets('校验失败横向轻抖并平滑弹回 6 格清空重输，重输正确码可顺利通过', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      var resetCount = 0;

      final errors = await _pumpWithErrorCapture(
        tester,
        Scaffold(
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: ExpandableOtpCapsule(
                theme: _makeTheme(GalleryThemeId.eveningCinema),
                controller: controller,
                digitsOnly: true,
                minVerifyingDuration: Duration.zero,
                errorResetDelay: const Duration(milliseconds: 300),
                onErrorReset: () => resetCount++,
                onCompleted: (code) async => code == '666888',
              ),
            ),
          ),
        ),
        size: const Size(390, 844),
        themeId: GalleryThemeId.eveningCinema,
      );
      expect(errors, isEmpty);

      // 1. 输入错误 6 位码 -> 进入 error 态横抖提示
      await tester.enterText(
        find.byKey(const Key('otp_capsule_text_field')),
        '111222',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      expect(find.text('短码不一致，请重新输入'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);

      // 2. 等待自动回弹清空 -> 回到 6 格 input 态且 controller 清空
      await _pumpFrames(tester, 600);
      expect(resetCount, 1);
      expect(controller.text, isEmpty);
      expect(find.byKey(const Key('otp_capsule_slots')), findsOneWidget);

      // 3. 重新输入正确 6 位码 -> 柔和松青点亮
      await tester.enterText(
        find.byKey(const Key('otp_capsule_text_field')),
        '666888',
      );
      await _pumpFrames(tester, 360);
      expect(find.text('安全纹章核验通过'), findsOneWidget);
    });

    testWidgets('reduceMotion（disableAnimations: true）跳过弹簧形变与抖动直接简洁切换', (
      tester,
    ) async {
      var phase = OtpCapsulePhase.input;
      late StateSetter updateHost;

      final errors = await _pumpWithErrorCapture(
        tester,
        StatefulBuilder(
          builder: (context, setState) {
            updateHost = setState;
            return Scaffold(
              body: Center(
                child: ExpandableOtpCapsule(
                  theme: _makeTheme(),
                  phase: phase,
                  value: phase == OtpCapsulePhase.input ? '123' : '123456',
                  readOnly: true,
                ),
              ),
            );
          },
        ),
        size: const Size(390, 844),
        disableAnimations: true,
      );
      expect(errors, isEmpty);
      expect(find.byKey(const Key('otp_capsule_slots')), findsOneWidget);

      // 切到 verifying：无需等待多帧弹簧即可瞬切到状态胶囊
      updateHost(() => phase = OtpCapsulePhase.verifying);
      await tester.pump();
      expect(find.byKey(const Key('otp_capsule_status_pill')), findsOneWidget);
      expect(find.text('正在核验安全纹章…'), findsOneWidget);

      // 切到 error：瞬切且水平偏移为 0（不产生横抖）
      updateHost(() => phase = OtpCapsulePhase.error);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final transforms = tester.widgetList<Transform>(
        find.descendant(
          of: find.byType(ExpandableOtpCapsule),
          matching: find.byType(Transform),
        ),
      );
      for (final tr in transforms) {
        expect(tr.transform.getTranslation().x.abs(), lessThan(0.01));
      }

      // 切到 verified
      updateHost(() => phase = OtpCapsulePhase.verified);
      await tester.pump();
      expect(find.text('安全纹章核验通过'), findsOneWidget);
    });

    testWidgets('6 套 GalleryThemePack × 320×568 @1.5x 与平板 1280×800 零溢出，快速 mount/dispose 零泄漏', (
      tester,
    ) async {
      for (final themeId in GalleryThemeId.values) {
        final errors = await _pumpWithErrorCapture(
          tester,
          Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  ExpandableOtpCapsule(
                    theme: _makeTheme(themeId),
                    digitsOnly: false,
                  ),
                  const SizedBox(height: 12),
                  ExpandableOtpCapsule(
                    theme: _makeTheme(themeId),
                    phase: OtpCapsulePhase.verifying,
                    readOnly: true,
                  ),
                ],
              ),
            ),
          ),
          size: const Size(320, 568),
          themeId: themeId,
          textScale: 1.5,
        );
        expect(errors, isEmpty, reason: '主题 ${themeId.label} 窄屏大字出现溢出/异常: $errors');
      }

      // 平板横屏 1280×800 零溢出
      final tabletErrors = await _pumpWithErrorCapture(
        tester,
        Scaffold(
          body: Center(
            child: ExpandableOtpCapsule(
              theme: _makeTheme(GalleryThemeId.graphiteSlate),
            ),
          ),
        ),
        size: const Size(1280, 800),
        themeId: GalleryThemeId.graphiteSlate,
      );
      expect(tabletErrors, isEmpty);

      // 快速连续 mount/dispose 零异常泄漏
      for (var i = 0; i < 6; i++) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ExpandableOtpCapsule(
                key: ValueKey<int>(i),
                theme: _makeTheme(),
                phase: i.isEven
                    ? OtpCapsulePhase.verifying
                    : OtpCapsulePhase.error,
                readOnly: true,
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('2. CoupleSpaceHubPage · 双端 6 位核验短码直显与真实核验', () {
    testWidgets('手机 320×568 @1.5x「扫码加入」默认直显 6 格短码；平板 1280×800 待配对态真值校验松青/横抖回弹', (
      tester,
    ) async {
      final nowMs = 1767200000000;
      final store = CoupleSpaceStore(
        initialMemberId: 'mem_otp_hub',
        initialDeviceId: 'dev_otp_hub',
        initialDisplayName: '林深',
        initialDeviceName: '我的手机',
        nowMsProvider: () => nowMs,
      );
      addTearDown(store.dispose);

      // 1. 窄屏大字 320×568 @1.5x 进入「扫码加入」直接可见 6 格核验短码且零溢出
      final narrowErrors = await _pumpWithErrorCapture(
        tester,
        CoupleSpaceHubPage(
          store: store,
          theme: _makeTheme(GalleryThemeId.warmPaper),
          nowMsProvider: () => nowMs,
        ),
        size: const Size(320, 568),
        textScale: 1.5,
      );
      expect(narrowErrors, isEmpty);

      final joinTab = find.byKey(const Key('ritual_mode_join'));
      await tester.ensureVisible(joinTab);
      await tester.tap(joinTab);
      await _pumpFrames(tester, 260);

      expect(find.byKey(const Key('couple_join_otp_section')), findsOneWidget);
      expect(find.byKey(const Key('couple_join_otp_slots')), findsOneWidget);
      expect(find.byKey(const Key('open_qr_scanner_btn')), findsOneWidget);
      expect(find.byKey(const Key('join_code_input_field')), findsOneWidget);

      // 2. 平板横屏 1280×800 切回「邀请另一半」一键出码，验证 Step 2 二维码与 6 位短码核验卡并排零溢出
      final tabletErrors = await _pumpWithErrorCapture(
        tester,
        CoupleSpaceHubPage(
          store: store,
          theme: _makeTheme(GalleryThemeId.warmPaper),
          nowMsProvider: () => nowMs,
        ),
        size: const Size(1280, 800),
      );
      expect(tabletErrors, isEmpty);

      await tester.tap(find.byKey(const Key('generate_wax_invite_btn')));
      await _pumpFrames(tester, 320);

      expect(find.byKey(const Key('wax_pairing_qr_widget')), findsOneWidget);
      expect(find.byKey(const Key('wax_pairing_six_digit_code')), findsOneWidget);
      expect(find.byKey(const Key('couple_pending_otp_slots')), findsOneWidget);

      final codeText = tester
          .widget<Text>(find.byKey(const Key('wax_pairing_six_digit_code')))
          .data!;
      final cleanExpected = ExpandableOtpCapsule.sanitizeCode(
        codeText,
        maxLength: 6,
        digitsOnly: false,
      );
      expect(cleanExpected.length, 6);

      // 输错 6 位短码 -> 横抖提示并弹回清空
      final wrongCode = cleanExpected == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
      await tester.enterText(
        find.byKey(const Key('couple_pending_otp_input')),
        wrongCode,
      );
      await _pumpFrames(tester, 460);
      expect(find.text('短码与当前二维码不一致，请重输'), findsOneWidget);

      // 等待自动回弹清空后输入正确 6 位短码 -> 柔和松青点亮
      await _pumpFrames(tester, 800);
      expect(find.byKey(const Key('couple_pending_otp_slots')), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('couple_pending_otp_input')),
        cleanExpected,
      );
      await _pumpFrames(tester, 520);
      expect(find.text('安全短码核对一致'), findsOneWidget);

      // 校验既有二维码载荷未被破坏
      final qrWidget = tester.widget<StandardQrCodeView>(
        find.descendant(
          of: find.byKey(const Key('wax_pairing_qr_widget')),
          matching: find.byType(StandardQrCodeView),
        ),
      );
      expect(WaxPairingInvite.tryParseQrOrJson(qrWidget.data), isNotNull);
    });
  });

  group('3. VaultGatePage · 长虹锁幕挂载/解锁淡散 + PIN 校验收拢胶囊 + 全 Key 回归', () {
    testWidgets('锁屏态渲染长虹锁幕与全部既有 vault_pin_* Key，输满 6 位自动收拢校验并解锁 220ms 淡散进入暗室', (
      tester,
    ) async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      await lib.load();
      await mem.load();
      final vaultStore = VaultStore(service: VaultService.instance);
      addTearDown(() {
        vaultStore.dispose();
        lib.dispose();
        mem.dispose();
      });

      fakeVault
        ..initialized = true
        ..unlocked = false
        ..primaryPin = '258369'
        ..unlockGate = Completer<void>();
      await vaultStore.refreshStatus();

      final errors = await _pumpWithErrorCapture(
        tester,
        VaultGatePage(
          libraryStore: lib,
          interactionStore: mem,
          vaultStore: vaultStore,
          autoPromptBiometric: false,
        ),
        size: const Size(390, 844),
        themeId: GalleryThemeId.eveningCinema,
      );
      expect(errors, isEmpty);

      // 1. 锁屏前长虹锁幕激活渲染，且全部既有 Key 100% 存在
      final veilBefore = tester.widget<FlutedGlassVeilBackground>(
        find.byKey(const Key('vault_gate_fluted_veil')),
      );
      expect(veilBefore.active, isTrue);
      expect(veilBefore.dismissed, isFalse);
      expect(veilBefore.fadeOutDuration, const Duration(milliseconds: 220));

      expect(find.byKey(const Key('vault_gate_page')), findsOneWidget);
      expect(find.byKey(const Key('vault_gate_back_btn')), findsOneWidget);
      expect(find.byKey(const Key('vault_keypad_stage')), findsOneWidget);
      expect(find.byKey(const Key('vault_pin_dots')), findsOneWidget);
      expect(find.byKey(const Key('vault_pin_biometric')), findsOneWidget);
      expect(find.byKey(const Key('vault_pin_backspace')), findsOneWidget);
      expect(find.byKey(const Key('vault_pin_submit')), findsOneWidget);
      for (var d = 0; d <= 9; d++) {
        expect(find.byKey(Key('vault_pin_key_$d')), findsOneWidget);
      }

      // 2. 输满 6 位自动触发收拢校验状态胶囊
      for (final ch in '258369'.split('')) {
        await tester.tap(find.byKey(Key('vault_pin_key_$ch')));
        await tester.pump(const Duration(milliseconds: 20));
      }
      await _pumpFrames(tester, 360);

      expect(find.byKey(const Key('vault_pin_status_capsule')), findsOneWidget);
      expect(find.text('正在验证暗室密码…'), findsOneWidget);

      // 3. 放行原生解锁 -> 长虹锁幕 220ms 淡散并平滑进入暗室主页（0 锁幕遮挡）
      fakeVault.unlockGate!.complete();
      await _pumpFrames(tester, 480);

      expect(find.byKey(const Key('vault_home_page')), findsOneWidget);
      expect(find.byKey(const Key('vault_gate_fluted_veil')), findsNothing);
    });

    testWidgets('暗室已解锁重定向态锁幕立即 dismissed 零耗电且保留 vault_gate_enter_btn；错密横抖回弹；320×568@1.5x 与 1280×800 零溢出', (
      tester,
    ) async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      await lib.load();
      await mem.load();
      final vaultStore = VaultStore(service: VaultService.instance);
      addTearDown(() {
        vaultStore.dispose();
        lib.dispose();
        mem.dispose();
      });

      // 1. 窄屏大字 320×568 @1.5x 锁定态：输入错误 6 位密码触发错误胶囊并自动弹回清空重输，零溢出
      fakeVault
        ..initialized = true
        ..unlocked = false
        ..primaryPin = '258369';
      await vaultStore.refreshStatus();

      final narrowErrors = await _pumpWithErrorCapture(
        tester,
        VaultGatePage(
          libraryStore: lib,
          interactionStore: mem,
          vaultStore: vaultStore,
          autoPromptBiometric: false,
        ),
        size: const Size(320, 568),
        textScale: 1.5,
      );
      expect(narrowErrors, isEmpty);

      for (final ch in '111111'.split('')) {
        final keyFinder = find.byKey(Key('vault_pin_key_$ch'));
        await tester.ensureVisible(keyFinder);
        await tester.tap(keyFinder);
        await tester.pump(const Duration(milliseconds: 20));
      }
      await _pumpFrames(tester, 260);
      // 详细错误文案（含剩余次数）仅由 vault_gate_status_text 唯一展示，绝不与状态胶囊叠词重复
      expect(find.textContaining('密码不正确'), findsOneWidget);
      expect(find.text('密码有误，请重输'), findsOneWidget);

      // 等待横抖完成自动回到 6 颗清空圆点
      await _pumpFrames(tester, 450);
      expect(find.byKey(const Key('vault_pin_dots')), findsOneWidget);

      // 2. 平板横屏 1280×800 双栏（保留 vault_gate_tablet_landscape_split）+ disableAnimations: true 零帧降级
      final tabletErrors = await _pumpWithErrorCapture(
        tester,
        VaultGatePage(
          libraryStore: lib,
          interactionStore: mem,
          vaultStore: vaultStore,
          autoPromptBiometric: false,
        ),
        size: const Size(1280, 800),
        themeId: GalleryThemeId.eveningCinema,
        disableAnimations: true,
      );
      expect(tabletErrors, isEmpty);
      expect(
        find.byKey(const Key('vault_gate_tablet_landscape_split')),
        findsOneWidget,
      );
      final dots = tester
          .widgetList<AnimatedContainer>(
            find.descendant(
              of: find.byKey(const Key('vault_pin_dots')),
              matching: find.byType(AnimatedContainer),
            ),
          )
          .toList(growable: false);
      expect(dots, hasLength(6));
      expect(dots.first.duration, Duration.zero);

      // 3. 已解锁态且位于非栈顶时，保留 vault_gate_enter_btn 且长虹锁幕直接 dismissed 停帧
      fakeVault
        ..initialized = true
        ..unlocked = true
        ..mode = 'primary';
      await vaultStore.refreshStatus();

      final unlockedErrors = await _pumpWithErrorCapture(
        tester,
        Stack(
          children: <Widget>[
            VaultGatePage(
              libraryStore: lib,
              interactionStore: mem,
              vaultStore: vaultStore,
              autoPromptBiometric: false,
              popOnUnlock: true,
            ),
          ],
        ),
        size: const Size(390, 844),
      );
      expect(unlockedErrors, isEmpty);
      final veilUnlocked = tester.widget<FlutedGlassVeilBackground>(
        find.byKey(const Key('vault_gate_fluted_veil')),
      );
      expect(veilUnlocked.dismissed, isTrue);
      expect(veilUnlocked.active, isFalse);
      expect(find.byKey(const Key('vault_gate_enter_btn')), findsOneWidget);
    });
  });
}
