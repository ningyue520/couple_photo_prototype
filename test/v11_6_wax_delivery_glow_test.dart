import 'package:couple_photo_prototype/models/album_model.dart';
import 'package:couple_photo_prototype/models/time_capsule_model.dart';
import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/memory_interaction_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/theme/theme_typography.dart';
import 'package:couple_photo_prototype/widgets/optical_surface_card.dart';
import 'package:couple_photo_prototype/widgets/time_capsule_editor_sheet.dart';
import 'package:couple_photo_prototype/widgets/wax_delivery_glow_dialog.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_export_sheet.dart';
import 'package:couple_photo_prototype/widgets/wax_envelope_reveal_dialog.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _hapticsChannel = MethodChannel(
  'couple_photo_prototype/haptics',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);
const MethodChannel _envelopeChannel = MethodChannel(
  'couple_photo_prototype/envelope',
);

const List<WaxDeliveryDetailRow> _sampleDetails = <WaxDeliveryDetailRow>[
  WaxDeliveryDetailRow(label: '收件人', value: '阿澈 · 双人空间'),
  WaxDeliveryDetailRow(label: '胶囊内容', value: '1 封长信 · 3 张合影 · 1 段留声'),
  WaxDeliveryDetailRow(label: '加密方式', value: 'X25519 + AES-256 端到端加密'),
  WaxDeliveryDetailRow(label: '启封前状态', value: '双方不可提前窥看'),
];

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
  return MaterialApp(
    theme: AppTheme.buildTheme(pack: theme.pack),
    builder: (context, appChild) => MediaQuery(
      data: MediaQueryData(
        size: size,
        devicePixelRatio: 1.0,
        textScaler: TextScaler.linear(textScale),
        disableAnimations: disableAnimations,
      ),
      child: appChild ?? const SizedBox.shrink(),
    ),
    home: child,
  );
}

void _installChannelMocks({
  Future<Object?> Function(MethodCall call)? onEnvelopeCall,
}) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final Map<String, String> kv = <String, String>{};
  messenger.setMockMethodCallHandler(_storageChannel, (call) async {
    if (call.method == 'readDetailed' || call.method == 'writeDetailed') {
      final args = call.arguments as Map;
      final file = args['fileName'] as String;
      if (call.method == 'writeDetailed') {
        kv[file] = args['content'] as String;
        return {'ok': true};
      }
      return {'ok': true, 'exists': kv.containsKey(file), 'content': kv[file]};
    }
    if (call.method == 'readJson') {
      final key = (call.arguments as Map<Object?, Object?>)['key'] as String;
      return kv[key];
    }
    if (call.method == 'writeJson') {
      final args = call.arguments as Map<Object?, Object?>;
      kv[args['key'] as String] = args['value'] as String;
      return true;
    }
    return null;
  });
  messenger.setMockMethodCallHandler(_hapticsChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (_) async => true);
  messenger.setMockMethodCallHandler(_envelopeChannel, (call) async {
    if (onEnvelopeCall != null) {
      return onEnvelopeCall(call);
    }
    return <String, dynamic>{
      'status': 'ok',
      'photoCount': 1,
      'motionCount': 0,
      'estimatedBytes': 1024000,
      'encrypted': true,
      'filePath': '/cache/shared_envelopes/demo.withyou-album',
    };
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_hapticsChannel, null);
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, null);
    messenger.setMockMethodCallHandler(_envelopeChannel, null);
  });

  group('V11.6 模块 1 · WaxDeliveryGlowDialog 柔光光雾封蜡投递确认卡', () {
    testWidgets('确认/取消流程、明细展示、WithYouMono 大字、0 BackdropFilter 与 <=0.9s 两段提示完成', (
      tester,
    ) async {
      _installChannelMocks();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 硬上限保护：任意超时请求都被钳制到 <= 900ms
      expect(
        WaxDeliveryGlowDialog.clampDeliveryDuration(
          const Duration(milliseconds: 2500),
        ),
        lessThanOrEqualTo(const Duration(milliseconds: 900)),
      );
      expect(
        WaxDeliveryGlowDialog.defaultDeliveryDuration,
        lessThanOrEqualTo(const Duration(milliseconds: 900)),
      );

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      bool? lastResult;
      int confirmCallbackCount = 0;

      await _runZeroError(tester, 'ConfirmCancelAndGlowTimeline', () async {
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(390, 844),
            theme: theme,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    key: const Key('open_glow_dialog_btn'),
                    onPressed: () async {
                      lastResult = await showWaxDeliveryGlowDialog(
                        ctx,
                        theme: theme,
                        heroValue: '2027.05.20',
                        details: _sampleDetails,
                        sealStyle: WaxSealStyle.amberHearts,
                        onConfirm: () async {
                          confirmCallbackCount++;
                          return true;
                        },
                      );
                    },
                    child: const Text('打开确认卡'),
                  ),
                ),
              ),
            ),
          ),
        );

        // 平时 0 常驻
        expect(find.byKey(const Key('wax_delivery_glow_dialog')), findsNothing);

        // 1) 打开 -> 校验全部核心字段、WithYouMono、火漆纹章、0 BackdropFilter -> 点「再检查一下」返回 false
        await tester.tap(find.byKey(const Key('open_glow_dialog_btn')));
        await _pumpFrames(tester, 240);

        expect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
          findsOneWidget,
        );
        expect(find.text('确认封蜡投递'), findsOneWidget);
        expect(find.text('加密封存后将送达伴侣的同框信箱'), findsOneWidget);
        expect(find.text('时光胶囊启封日'), findsOneWidget);
        expect(find.text('2027.05.20'), findsOneWidget);
        expect(find.byKey(const Key('wax_delivery_glow_seal')), findsOneWidget);
        expect(find.byType(WaxSealMedallionWidget), findsOneWidget);
        expect(find.text('阿澈 · 双人空间'), findsOneWidget);
        expect(find.text('1 封长信 · 3 张合影 · 1 段留声'), findsOneWidget);
        expect(find.text('X25519 + AES-256 端到端加密'), findsOneWidget);
        expect(find.text('双方不可提前窥看'), findsOneWidget);
        expect(find.text('再检查一下'), findsOneWidget);
        expect(find.text('确认封蜡寄出'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        final heroText = tester.widget<Text>(
          find.byKey(const Key('wax_delivery_glow_hero_value')),
        );
        expect(heroText.style?.fontFamily, ThemeTypography.monoNumeralFamily);

        await tester.tap(find.byKey(const Key('wax_delivery_glow_cancel_btn')));
        await _pumpFrames(tester, 240);
        expect(find.byKey(const Key('wax_delivery_glow_dialog')), findsNothing);
        expect(lastResult, isFalse);
        expect(confirmCallbackCount, 0);

        // 2) 再次打开 -> 点「确认封蜡寄出」-> 校验香槟金柔雾 + 两段轻提示 + <= 0.9s 内收口返回 true
        await tester.tap(find.byKey(const Key('open_glow_dialog_btn')));
        await _pumpFrames(tester, 240);
        expect(
          find.byKey(const Key('wax_delivery_glow_mist_layer')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('wax_delivery_glow_confirm_btn')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // 阶段一：香槟粉金柔雾微光浮现 + 提示「正在封蜡加密投递…」+ 0 BackdropFilter
        expect(
          find.byKey(const Key('wax_delivery_glow_mist_layer')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('wax_delivery_glow_status_pill')),
          findsOneWidget,
        );
        expect(find.text('正在封蜡加密投递…'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // 阶段二：约 560ms 时切换为「已安全封存送达」
        await tester.pump(const Duration(milliseconds: 440));
        expect(find.text('已安全封存送达'), findsOneWidget);

        // 再推进 320ms（自点击累计 880ms <= 0.9s）柔光完成触发弹窗关闭，退场 200ms 后消失
        await tester.pump(const Duration(milliseconds: 320));
        await _pumpFrames(tester, 220);

        expect(find.byKey(const Key('wax_delivery_glow_dialog')), findsNothing);
        expect(lastResult, isTrue);
        expect(confirmCallbackCount, 1);
      });
    });

    testWidgets('AppMotion.reduceMotion 下瞬切状态、零慢动效且快速完成', (tester) async {
      _installChannelMocks();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );
      bool? dialogResult;

      await _runZeroError(tester, 'ReduceMotionInstantState', () async {
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(390, 844),
            theme: theme,
            disableAnimations: true,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    key: const Key('open_rm_dialog_btn'),
                    onPressed: () async {
                      dialogResult = await showWaxDeliveryGlowDialog(
                        ctx,
                        theme: theme,
                        heroValue: '2027.05.20',
                        details: _sampleDetails,
                      );
                    },
                    child: const Text('打开'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_rm_dialog_btn')));
        await tester.pump();
        expect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('wax_delivery_glow_confirm_btn')));
        await tester.pump();
        // reduceMotion 下直接瞬切至「已安全封存送达」，不拖慢播过渡文案
        expect(find.text('已安全封存送达'), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump();
        expect(find.byKey(const Key('wax_delivery_glow_dialog')), findsNothing);
        expect(dialogResult, isTrue);
      });
    });

    testWidgets('动效中途强行卸载 widget 树时严格 dispose AnimationController 无报错无泄漏', (
      tester,
    ) async {
      _installChannelMocks();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      await _runZeroError(tester, 'MidAnimationDisposeSafety', () async {
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(390, 844),
            theme: theme,
            child: Scaffold(
              body: WaxDeliveryGlowDialog(
                theme: theme,
                heroValue: '2027.05.20',
                details: _sampleDetails,
                autoConfirm: true,
              ),
            ),
          ),
        );

        await tester.pump(const Duration(milliseconds: 240));
        expect(
          find.byKey(const Key('wax_delivery_glow_mist_layer')),
          findsOneWidget,
        );

        // 动效进行中直接卸载整棵组件树，验证无 pending timer / ticker 异常
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    });

    testWidgets('全 6 套 GalleryThemePack（含晨光奶白与静夜暖炭）光学表面与细边适配无异常', (
      tester,
    ) async {
      _installChannelMocks();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final themeId in GalleryThemeId.values) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(themeId: themeId);
        await _runZeroError(tester, 'Theme_${themeId.storageValue}', () async {
          await tester.pumpWidget(
            _wrapViewport(
              size: const Size(390, 844),
              theme: theme,
              child: Scaffold(
                body: WaxDeliveryGlowDialog(
                  theme: theme,
                  heroValue: '2027.05.20',
                  heroSubValue: '09:00',
                  sealStyle: themeId.isDark
                      ? WaxSealStyle.crimsonSea
                      : WaxSealStyle.amberHearts,
                  details: _sampleDetails,
                ),
              ),
            ),
          );
          await tester.pump();

          final dialogContainer = tester.widget<Container>(
            find.byKey(const Key('wax_delivery_glow_dialog')),
          );
          final decoration = dialogContainer.decoration! as BoxDecoration;
          expect(decoration.color, theme.glassFillElevated);
          expect(find.byType(OpticalRimOverlay), findsOneWidget);
          expect(find.byType(BackdropFilter), findsNothing);
        });
      }
    });

    testWidgets('320×568 @1.5x 极端窄屏左右 20dp 留白零溢出 & 平板 440dp 居中限宽', (
      tester,
    ) async {
      _installChannelMocks();

      // A. 320×568 @1.5x 极端窄屏 + 晨光奶白
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lightTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await _runZeroError(tester, 'NarrowPhone320x568At1_5x', () async {
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(320, 568),
            theme: lightTheme,
            textScale: 1.5,
            child: Scaffold(
              body: WaxDeliveryGlowDialog(
                theme: lightTheme,
                heroValue: '2027.05.20',
                heroSubValue: '20:20',
                details: _sampleDetails,
                onDelivered: () {},
              ),
            ),
          ),
        );
        await tester.pump();

        final rect = tester.getRect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
        );
        // 320dp 宽屏扣除左右各 20dp 留白 -> 280dp
        expect(rect.left, closeTo(20.0, 0.5));
        expect(rect.right, closeTo(300.0, 0.5));
        expect(rect.width, closeTo(280.0, 0.5));
        expect(find.byType(SingleChildScrollView), findsOneWidget);

        // 点击确认推进完整香槟粉金柔雾动效，极端大字号下依然 0 溢出
        final confirmBtn = find.byKey(const Key('wax_delivery_glow_confirm_btn'));
        await tester.ensureVisible(confirmBtn);
        await tester.tap(confirmBtn);
        await _pumpFrames(tester, 860);
      });

      // B. 平板 1280×800 居中限宽 440dp + 静夜暖炭
      tester.view.physicalSize = const Size(1280, 800);
      final darkTheme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.eveningCinema,
      );

      await _runZeroError(tester, 'TabletCentered440dp', () async {
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(1280, 800),
            theme: darkTheme,
            child: Scaffold(
              body: WaxDeliveryGlowDialog(
                theme: darkTheme,
                heroValue: '2027.05.20',
                details: _sampleDetails,
              ),
            ),
          ),
        );
        await tester.pump();

        final rect = tester.getRect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
        );
        expect(rect.width, closeTo(WaxDeliveryGlowDialog.tabletMaxWidth, 0.5));
        expect(rect.center.dx, closeTo(640.0, 1.0));
      });
    });

    testWidgets('时光胶囊编辑器与火漆信封导出台无缝接入柔光确认流（含取消与确认闭环）', (
      tester,
    ) async {
      int exportCalls = 0;
      _installChannelMocks(
        onEnvelopeCall: (call) async {
          if (call.method == 'exportSingleAlbum') {
            exportCalls++;
            return <String, dynamic>{
              'status': 'ok',
              'photoCount': 1,
              'motionCount': 0,
              'estimatedBytes': 2048000,
              'encrypted': true,
              'filePath': '/cache/shared_envelopes/glow_test.withyou-album',
            };
          }
          return null;
        },
      );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final lib = AlbumLibraryStore();
      await lib.load();
      addTearDown(lib.dispose);
      final mem = MemoryInteractionStore();
      await mem.load();
      addTearDown(mem.dispose);
      final rit = RitualsStore();
      await rit.load();
      addTearDown(rit.dispose);

      final album = lib.createAlbum(
        title: '晚风摄影集',
        initialPhotos: const <PhotoItem>[
          PhotoItem(
            id: 'p_glow_1',
            assetPath: '/data/user_photos/sunset.jpg',
            timeLabel: '18:10',
            dateLabel: '2026.08.20',
            caption: '日落晚霞',
            aspectHint: 'portrait',
            location: '青岛',
          ),
        ],
      );
      final theme = AdaptivePhotoTheme.fromGalleryTheme(
        themeId: GalleryThemeId.warmPaper,
      );

      await _runZeroError(tester, 'CapsuleAndExportIntegration', () async {
        // 1) 时光胶囊编辑器（开启前置确认模式）：写信 -> 压蜡 -> 确认卡点「再检查一下」不落盘 -> 再次压蜡点「确认封蜡寄出」落盘关闭
        await tester.pumpWidget(
          _wrapViewport(
            size: const Size(390, 844),
            theme: theme,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      TextButton(
                        key: const Key('open_capsule_confirm_btn'),
                        onPressed: () {
                          showTimeCapsuleEditorSheet(
                            ctx,
                            theme: theme,
                            libraryStore: lib,
                            ritualsStore: rit,
                            isPaired: true,
                            partnerName: '阿澈',
                            confirmBeforeSeal: true,
                          );
                        },
                        child: const Text('写时光信'),
                      ),
                      TextButton(
                        key: const Key('open_export_confirm_btn'),
                        onPressed: () {
                          showWaxEnvelopeExportSheet(
                            ctx,
                            theme: theme,
                            album: album,
                            libraryStore: lib,
                            interactionStore: mem,
                            confirmBeforeExport: true,
                          );
                        },
                        child: const Text('导火漆信封'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open_capsule_confirm_btn')));
        await _pumpFrames(tester, 320);
        await tester.enterText(
          find.byKey(const Key('capsule_editor_body_input')),
          '明年此时再一起看海吧',
        );
        await _pumpFrames(tester, 120);

        final countBefore = rit.timeCapsules.length;
        await tester.tap(find.byKey(const Key('capsule_editor_hold_seal_btn')));
        await _pumpFrames(tester, 1240);
        expect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
          findsOneWidget,
        );
        expect(find.text('阿澈 · 双人空间'), findsOneWidget);
        expect(find.text('双人端到端私密加密'), findsOneWidget);

        // 点「再检查一下」取消，不应落盘
        await tester.tap(find.byKey(const Key('wax_delivery_glow_cancel_btn')));
        await _pumpFrames(tester, 260);
        expect(rit.timeCapsules.length, countBefore);
        expect(find.byKey(const Key('time_capsule_editor_sheet')), findsOneWidget);

        // 再次提交并点「确认封蜡寄出」-> 柔光投递完成并落盘关闭编辑器
        await tester.tap(find.byKey(const Key('capsule_editor_hold_seal_btn')));
        await _pumpFrames(tester, 1240);
        expect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('wax_delivery_glow_confirm_btn')));
        await _pumpFrames(tester, 1100);
        expect(rit.timeCapsules.length, countBefore + 1);
        expect(find.byKey(const Key('time_capsule_editor_sheet')), findsNothing);

        // 2) 火漆信封导出台（开启前置确认模式）：取消不导出，确认后柔光完成并触发导出
        await tester.tap(find.byKey(const Key('open_export_confirm_btn')));
        await _pumpFrames(tester, 320);
        await tester.ensureVisible(
          find.byKey(const Key('wax_export_share_btn')),
        );
        await tester.tap(find.byKey(const Key('wax_export_share_btn')));
        await _pumpFrames(tester, 280);
        expect(
          find.byKey(const Key('wax_delivery_glow_dialog')),
          findsOneWidget,
        );
        expect(find.textContaining('晚风摄影集'), findsWidgets);

        await tester.tap(find.byKey(const Key('wax_delivery_glow_cancel_btn')));
        await _pumpFrames(tester, 260);
        expect(exportCalls, 0);

        await tester.tap(find.byKey(const Key('wax_export_share_btn')));
        await _pumpFrames(tester, 280);
        await tester.tap(find.byKey(const Key('wax_delivery_glow_confirm_btn')));
        await tester.pumpAndSettle();
        expect(exportCalls, 1);
      });
    });
  });
}
