import 'dart:async';
import 'dart:io';

import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/pages/vault_gate_page.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/vault_service.dart';
import 'package:couple_photo_prototype/services/vault_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/widgets/expandable_otp_capsule.dart';
import 'package:couple_photo_prototype/widgets/fluted_glass_veil_background.dart';
import 'package:couple_photo_prototype/widgets/glass_toast.dart';
import 'package:couple_photo_prototype/widgets/memory_search_sheet.dart';
import 'package:couple_photo_prototype/widgets/optical_surface_card.dart';
import 'package:couple_photo_prototype/widgets/vault_setup_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _visionChannel = MethodChannel(
  'couple_photo_prototype/vision_index',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _vaultChannel = MethodChannel(
  'couple_photo_prototype/vault',
);
const MethodChannel _syncChannel = MethodChannel(
  'couple_photo_prototype/couple_sync',
);
const MethodChannel _soundChannel = MethodChannel(
  'couple_photo_prototype/sound',
);
const MethodChannel _wakelockChannel = MethodChannel(
  'couple_photo_prototype/wakelock',
);
const EventChannel _tiltChannel = EventChannel('couple_photo_prototype/tilt');

Future<void> _pumpFrames(WidgetTester tester, [int totalMs = 300]) async {
  await tester.pump();
  const step = Duration(milliseconds: 40);
  final count = (totalMs / 40).ceil();
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

class _ReentryVaultHarness {
  bool initialized = false;
  bool unlocked = false;
  String mode = 'none';
  String primaryPin = '';
  bool biometricAvailable = true;
  bool biometricEnabled = true;

  int setupCalls = 0;
  int changePinCalls = 0;
  int biometricUnlockCalls = 0;
  Completer<void>? setupGate;
  Completer<void>? changePinGate;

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
        setupCalls++;
        if (setupGate != null && !setupGate!.isCompleted) {
          await setupGate!.future;
        }
        primaryPin = (args['primaryPin'] as String?) ?? '';
        initialized = true;
        unlocked = true;
        mode = 'primary';
        return _statusMap();
      case 'changePins':
        changePinCalls++;
        if (changePinGate != null && !changePinGate!.isCompleted) {
          await changePinGate!.future;
        }
        primaryPin = (args['newPrimaryPin'] as String?) ?? primaryPin;
        return _statusMap();
      case 'unlockWithPin':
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
      case 'unlockWithBiometric':
        biometricUnlockCalls++;
        unlocked = true;
        mode = 'primary';
        return _statusMap();
      case 'lockVault':
        unlocked = false;
        mode = 'none';
        return _statusMap();
      case 'readVaultState':
        return '{"version":1,"items":[]}';
      default:
        return _statusMap();
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ReentryVaultHarness fakeVault;
  late Map<String, String> disk;

  setUp(() {
    GlassToast.dismiss();
    FlutedGlassVeilBackground.resetShaderCacheForTesting();
    disk = <String, String>{};
    fakeVault = _ReentryVaultHarness()..install();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'library_state.json';
      switch (call.method) {
        case 'read':
          return disk[fileName];
        case 'readDetailed':
          final content = disk[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'write':
          disk[fileName] = args!['content'] as String;
          return true;
        case 'writeDetailed':
          disk[fileName] = args!['content'] as String;
          return <String, dynamic>{'ok': true};
        default:
          return true;
      }
    });
    messenger.setMockMethodCallHandler(_visionChannel, (_) async {
      return <String, dynamic>{'engine': 'fts5', 'matches': <dynamic>[]};
    });
    messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_soundChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_wakelockChannel, (_) async => null);
    messenger.setMockMethodCallHandler(_syncChannel, (_) async {
      throw MissingPluginException('memory test');
    });
    messenger.setMockStreamHandler(
      _tiltChannel,
      MockStreamHandler.inline(onListen: (_, _) {}, onCancel: (_) {}),
    );
  });

  tearDown(() {
    GlassToast.dismiss();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final ch in const <MethodChannel>[
      _storageChannel,
      _visionChannel,
      _hapticsChannel,
      _vaultChannel,
      _syncChannel,
      _soundChannel,
      _wakelockChannel,
    ]) {
      messenger.setMockMethodCallHandler(ch, null);
    }
    messenger.setMockStreamHandler(_tiltChannel, null);
  });

  group('1. 通病 A 根源治理：全站 InputDecorationTheme 零全局下划线泄漏', () {
    test('全部 6 套 GalleryThemePack 主题均不设全局 enabledBorder / focusedBorder', () {
      for (final pack in GalleryThemePack.all) {
        final themeData = AppTheme.buildTheme(pack: pack);
        final inputTheme = themeData.inputDecorationTheme;
        expect(
          inputTheme.enabledBorder,
          isNull,
          reason: '${pack.label} 禁止设置全局 enabledBorder，否则会压过局部 InputBorder.none',
        );
        expect(
          inputTheme.focusedBorder,
          isNull,
          reason: '${pack.label} 禁止设置全局 focusedBorder，否则聚焦会强行顶出下划线',
        );
        expect(inputTheme.border, isA<UnderlineInputBorder>());
      }
    });

    testWidgets('局部仅写 InputBorder.none 或 OutlineInputBorder 在聚焦前后均不被全局下划线顶出', (
      tester,
    ) async {
      final borderlessCtrl = TextEditingController();
      final outlinedCtrl = TextEditingController();
      addTearDown(borderlessCtrl.dispose);
      addTearDown(outlinedCtrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
          home: Scaffold(
            body: Column(
              children: <Widget>[
                TextField(
                  key: const Key('test_borderless_field'),
                  controller: borderlessCtrl,
                  decoration: const InputDecoration(
                    border: InputBorder.none,
                    hintText: '无边输入框',
                  ),
                ),
                TextField(
                  key: const Key('test_outlined_field'),
                  controller: outlinedCtrl,
                  decoration: InputDecoration(
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    hintText: '圆角边框输入框',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final themeDefaults = Theme.of(
        tester.element(find.byKey(const Key('test_borderless_field'))),
      ).inputDecorationTheme;

      // 未聚焦和聚焦态均校验 applyDefaults 结果
      final borderlessWidget = tester.widget<TextField>(
        find.byKey(const Key('test_borderless_field')),
      );
      final effectiveBorderless = borderlessWidget.decoration!.applyDefaults(
        themeDefaults,
      );
      expect(effectiveBorderless.border, InputBorder.none);
      expect(effectiveBorderless.enabledBorder, isNull);
      expect(effectiveBorderless.focusedBorder, isNull);

      final outlinedWidget = tester.widget<TextField>(
        find.byKey(const Key('test_outlined_field')),
      );
      final effectiveOutlined = outlinedWidget.decoration!.applyDefaults(
        themeDefaults,
      );
      expect(effectiveOutlined.border, isA<OutlineInputBorder>());
      expect(effectiveOutlined.enabledBorder, isNull);
      expect(effectiveOutlined.focusedBorder, isNull);

      // 真实点击聚焦并输入，确认零异常
      await tester.tap(find.byKey(const Key('test_borderless_field')));
      await tester.enterText(
        find.byKey(const Key('test_borderless_field')),
        '京都',
      );
      await tester.tap(find.byKey(const Key('test_outlined_field')));
      await tester.enterText(
        find.byKey(const Key('test_outlined_field')),
        '洱海',
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('2. 图三搜索弹窗高定重塑：无下划线、7 色圆点全宽零切半、去伪按钮与编组防悬尾', () {
    Future<({AlbumLibraryStore lib, MemoryInteractionStore mem})>
    seedLibrary() async {
      final lib = AlbumLibraryStore();
      final mem = MemoryInteractionStore();
      await lib.load();
      await mem.load();
      lib.createAlbum(
        title: '四季光影',
        category: '旅行',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_sunset',
            assetPath: '/tmp/sunset.jpg',
            timeLabel: '18:20',
            dateLabel: '2025.10.01',
            caption: '大理日落',
            location: '大理',
            aspectHint: 'portrait',
            primaryAuraHex: '#DE8544',
            highlightAuraHex: '#F2A663',
            isLightTone: false,
          ),
          PhotoItem(
            id: 'p_brown',
            assetPath: '/tmp/film.jpg',
            timeLabel: '15:10',
            dateLabel: '2025.09.12',
            caption: '胶片街角',
            location: '京都',
            aspectHint: 'portrait',
            primaryAuraHex: '#8A664E',
            highlightAuraHex: '#AE8B72',
            isLightTone: false,
          ),
        ],
      );
      return (lib: lib, mem: mem);
    }

    for (final width in const <double>[320.0, 360.0, 390.0]) {
      testWidgets('手机宽度 ${width.toInt()}dp 下 7 枚莫兰迪圆点零切半且无横向裁切滚动', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, width == 320.0 ? 568.0 : 800.0);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final stores = await seedLibrary();
        addTearDown(stores.lib.dispose);
        addTearDown(stores.mem.dispose);

        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: GalleryThemeId.eveningCinema,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(width == 320.0 ? 1.5 : 1.0),
              ),
              child: child!,
            ),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    key: const Key('open_search_btn'),
                    onPressed: () => showMemorySearchSheet(
                      ctx,
                      libraryStore: stores.lib,
                      interactionStore: stores.mem,
                      theme: theme,
                      onOpenAlbum: (_) {},
                      onOpenPhoto: (_, _) {},
                    ),
                    child: const Text('搜索'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_search_btn')));
        await _pumpFrames(tester, 360);

        // 1. 搜索框显式全态 InputBorder.none 且提示词精简
        final searchField = tester.widget<TextField>(
          find.byKey(const Key('memory_search_input')),
        );
        final dec = searchField.decoration!;
        expect(dec.border, InputBorder.none);
        expect(dec.enabledBorder, InputBorder.none);
        expect(dec.focusedBorder, InputBorder.none);
        expect(dec.disabledBorder, InputBorder.none);
        expect(dec.contentPadding, EdgeInsets.zero);
        expect(dec.hintText, '搜索地点、拼音或心情…');

        // 2. 移除非交互粗边「自然语检索」伪按钮胶囊，并编组「拍下的 + 瞬间胶囊」
        expect(
          find.byKey(const Key('inline_phrase_eyebrow_badge')),
          findsNothing,
        );
        expect(find.text('自然语检索'), findsNothing);
        expect(
          find.byKey(const Key('inline_phrase_moment_group')),
          findsOneWidget,
        );

        // 3. 色调条为 Row(spaceBetween) 无横滚裁切，7 枚圆点全部完整落于视口内
        final stripFinder = find.byKey(const Key('search_color_tone_strip'));
        expect(stripFinder, findsOneWidget);
        final stripRow = tester.widget<Row>(stripFinder);
        expect(stripRow.mainAxisAlignment, MainAxisAlignment.spaceBetween);

        final stripRect = tester.getRect(stripFinder);
        for (final tone in PhotoColorTone.values) {
          final dotFinder = find.byKey(
            ValueKey<String>('search_color_tone_${tone.storageKey}'),
          );
          expect(dotFinder, findsOneWidget);
          final dotRect = tester.getRect(dotFinder);
          expect(
            dotRect.left,
            greaterThanOrEqualTo(stripRect.left - 0.5),
            reason: 'width=$width 色点 ${tone.label} 左侧越界',
          );
          expect(
            dotRect.right,
            lessThanOrEqualTo(stripRect.right + 0.5),
            reason: 'width=$width 色点 ${tone.label} 右侧被切半',
          );
          expect(
            dotRect.right,
            lessThanOrEqualTo(width),
            reason: 'width=$width 第 7 枚色点 ${tone.label} 超出屏幕右边界',
          );
        }

        // 4. 点选第 7 枚圆点（胶片褐）后计数出现在上方行，7 枚圆点依旧 100% 完整零切半
        final seventhDot = find.byKey(
          ValueKey<String>(
            'search_color_tone_${PhotoColorTone.values.last.storageKey}',
          ),
        );
        await tester.tap(seventhDot);
        await _pumpFrames(tester, 220);
        final seventhRectAfter = tester.getRect(seventhDot);
        expect(seventhRectAfter.right, lessThanOrEqualTo(width));
        expect(find.textContaining('帧'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('3. 图七长虹玻璃引擎、无框呼吸圆点与无界暗室门禁重塑', () {
    test('Shader 源文件符合舒展棱宽、柔光剖面、零 pow() 与预乘 Alpha 规范', () {
      final fragSource = File('shaders/fluted_glass_veil.frag').readAsStringSync();
      final activeCodeOnly = fragSource
          .split('\n')
          .map((line) => line.split('//').first)
          .join('\n');
      expect(RegExp(r'\bpow\s*\(').hasMatch(activeCodeOnly), isFalse);
      expect(fragSource.contains('clamp(safeSize.x / 28.0, 14.0, 28.0)'), isTrue);
      expect(fragSource.contains('centerBand'), isFalse);
      expect(fragSource.contains('frostSpan = 0.024'), isTrue);
      expect(fragSource.contains('0.085'), isTrue);
      expect(fragSource.contains('0.042'), isTrue);
      expect(fragSource.contains('0.018'), isTrue);
      expect(fragSource.contains('fragColor = vec4(col * alpha, alpha);'), isTrue);

      final cinema = FlutedGlassVeilPalette.forThemeId(
        GalleryThemeId.eveningCinema,
      );
      expect(cinema.amberGlow, const Color(0xFF8F6540));
      expect(cinema.seaSaltMist, const Color(0xFF4F606E));

      final slate = FlutedGlassVeilPalette.forThemeId(
        GalleryThemeId.graphiteSlate,
      );
      expect(slate.amberGlow, const Color(0xFF7A634E));
      expect(slate.seaSaltMist, const Color(0xFF4A5A6A));
    });

    testWidgets('ExpandableOtpCapsule(framelessInput: true) 输入态无外框裸浮，校验态平滑浮现轻透胶囊', (
      tester,
    ) async {
      var phase = OtpCapsulePhase.input;
      late StateSetter setHostState;
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
        ambientTintEnabled: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.eveningCinema),
          home: Scaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  setHostState = setState;
                  return ExpandableOtpCapsule(
                    theme: theme,
                    slotStyle: OtpCapsuleSlotStyle.dots,
                    framelessInput: true,
                    readOnly: true,
                    phase: phase,
                    value: phase == OtpCapsulePhase.input ? '12' : '123456',
                    verifyingText: '正在验证暗室密码…',
                    verifiedText: '暗室已解锁',
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // 输入态：OpticalRimOverlay 不绘制且外壳底色全透明无边框
      final rimBefore = tester.widget<OpticalRimOverlay>(
        find.descendant(
          of: find.byType(ExpandableOtpCapsule),
          matching: find.byType(OpticalRimOverlay),
        ),
      );
      expect(rimBefore.enabled, isFalse);

      final shellContainerBefore = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(OpticalRimOverlay),
              matching: find.byType(Container),
            )
            .first,
      );
      final boxBefore = shellContainerBefore.decoration as BoxDecoration;
      expect(boxBefore.color, Colors.transparent);
      expect(boxBefore.border, isNull);

      // 进入 verifying 收拢态 -> 平滑浮现轻透磨砂状态胶囊
      setHostState(() => phase = OtpCapsulePhase.verifying);
      await _pumpFrames(tester, 480);

      expect(find.byKey(const Key('otp_capsule_status_pill')), findsOneWidget);
      expect(find.text('正在验证暗室密码…'), findsOneWidget);
      final rimAfter = tester.widget<OpticalRimOverlay>(
        find.descendant(
          of: find.byType(ExpandableOtpCapsule),
          matching: find.byType(OpticalRimOverlay),
        ),
      );
      expect(rimAfter.enabled, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('VaultGatePage 平板横屏 1280×800 与手机竖屏 390×844 无实心黑砖、正圆轻透玻璃键且零 BackdropFilter', (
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
        ..biometricAvailable = true
        ..biometricEnabled = true;
      await vaultStore.refreshStatus();

      for (final viewport in const <({Size size, bool isLandscape, GalleryThemeId themeId})>[
        (size: Size(1280, 800), isLandscape: true, themeId: GalleryThemeId.eveningCinema),
        (size: Size(1280, 800), isLandscape: true, themeId: GalleryThemeId.warmPaper),
        (size: Size(390, 844), isLandscape: false, themeId: GalleryThemeId.eveningCinema),
        (size: Size(390, 844), isLandscape: false, themeId: GalleryThemeId.warmPaper),
      ]) {
        tester.view.physicalSize = viewport.size;
        tester.view.devicePixelRatio = 1.0;
        lib.setGalleryTheme(viewport.themeId);

        await tester.pumpWidget(
          MaterialApp(
            key: UniqueKey(),
            theme: AppTheme.buildTheme(
              pack: GalleryThemePack.of(viewport.themeId),
            ),
            home: VaultGatePage(
              libraryStore: lib,
              interactionStore: mem,
              vaultStore: vaultStore,
              autoPromptBiometric: false,
            ),
          ),
        );
        await _pumpFrames(tester, 240);

        // 1. 彻底拆除双实心黑砖（零 OpticalSurfaceCard）且严守零 BackdropFilter
        expect(find.byType(OpticalSurfaceCard), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // 2. OTP 胶囊开启无框裸浮输入
        final otp = tester.widget<ExpandableOtpCapsule>(
          find.byKey(const Key('vault_pin_otp_capsule')),
        );
        expect(otp.framelessInput, isTrue);

        // 3. 全量既有 Key 完整保留
        expect(find.byKey(const Key('vault_gate_page')), findsOneWidget);
        expect(find.byKey(const Key('vault_gate_back_btn')), findsOneWidget);
        expect(
          find.byKey(const Key('vault_gate_local_only_badge')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('vault_keypad_stage')), findsOneWidget);
        expect(find.byKey(const Key('vault_pin_dots')), findsOneWidget);
        expect(find.byKey(const Key('vault_pin_biometric')), findsOneWidget);
        expect(find.byKey(const Key('vault_pin_backspace')), findsOneWidget);
        expect(find.byKey(const Key('vault_pin_submit')), findsOneWidget);
        if (viewport.isLandscape) {
          expect(
            find.byKey(const Key('vault_gate_tablet_landscape_split')),
            findsOneWidget,
          );
          final stageWidth = tester
              .getSize(find.byKey(const Key('vault_keypad_stage')))
              .width;
          expect(stageWidth, inInclusiveRange(276.0, 296.0));
        }

        // 4. 全部 0-9 数字键均为精致正圆（width == height），彻底告别扁长砖
        for (var d = 0; d <= 9; d++) {
          final keyFinder = find.byKey(Key('vault_pin_key_$d'));
          expect(keyFinder, findsOneWidget);
          final sz = tester.getSize(keyFinder);
          expect(
            (sz.width - sz.height).abs(),
            lessThan(0.5),
            reason: '${viewport.size} 数字键 $d 必须为正圆，实际 $sz',
          );
          if (viewport.isLandscape) {
            expect(sz.width, inInclusiveRange(58.0, 64.0));
          } else {
            expect(sz.width, inInclusiveRange(64.0, 70.0));
          }
        }
        expect(tester.takeException(), isNull);
      }

      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    testWidgets('VaultSetupSheet 连续提交具备严格 _submitting 防重入保护', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      fakeVault
        ..initialized = false
        ..unlocked = false
        ..setupGate = Completer<void>();

      final vaultStore = VaultStore(service: VaultService.instance);
      addTearDown(vaultStore.dispose);
      await vaultStore.refreshStatus();

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.buildTheme(pack: GalleryThemePack.warmPaper),
          home: Scaffold(
            body: VaultSetupSheet(
              vaultStore: vaultStore,
              theme: theme,
              isChangeMode: false,
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 160);

      Future<void> enterSixDigits(String pin) async {
        for (final ch in pin.split('')) {
          await tester.tap(find.byKey(Key('vault_setup_digit_$ch')));
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      // 第一步输入 6 位自动推进至确认页
      await enterSixDigits('258369');
      await _pumpFrames(tester, 160);

      // 第二步输满 6 位自动触发 _submitSetupVault，此时原生 setupVault 挂起在 setupGate
      await enterSixDigits('258369');
      await tester.pump();
      expect(fakeVault.setupCalls, 1);

      // 在挂起期间连点确认提交按钮，必须被防重入拦截
      final submitBtn = find.byKey(const Key('vault_setup_submit_btn'));
      expect(submitBtn, findsOneWidget);
      await tester.tap(submitBtn, warnIfMissed: false);
      await tester.pump();
      await tester.tap(submitBtn, warnIfMissed: false);
      await tester.pump();
      expect(fakeVault.setupCalls, 1);

      // 放行原生调用并等待落稳
      fakeVault.setupGate!.complete();
      await _pumpFrames(tester, 260);
      expect(fakeVault.initialized, isTrue);
      expect(fakeVault.setupCalls, 1);
      expect(tester.takeException(), isNull);
    });
  });
}
