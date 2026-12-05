import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:couple_photo_prototype/services/album_library_store.dart';
import 'package:couple_photo_prototype/services/rituals_store.dart';
import 'package:couple_photo_prototype/theme/app_theme.dart';
import 'package:couple_photo_prototype/theme/gallery_theme_pack.dart';
import 'package:couple_photo_prototype/theme/theme_typography.dart';
import 'package:couple_photo_prototype/widgets/optical_surface_card.dart';
import 'package:couple_photo_prototype/widgets/theme_palette_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/test_fixtures.dart';

const MethodChannel _storageChannel = MethodChannel(
  'couple_photo_prototype/storage',
);
const MethodChannel _ritualsWidgetChannel = MethodChannel(
  'couple_photo_prototype/rituals_widget',
);

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final hi = math.max(l1, l2);
  final lo = math.min(l1, l2);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;

  late Map<String, String> memoryFiles;

  setUp(() {
    memoryFiles = <String, String>{};
    messenger.setMockMethodCallHandler(_storageChannel, (call) async {
      final args = call.arguments as Map<dynamic, dynamic>?;
      final fileName = (args?['fileName'] as String?) ?? 'default';
      switch (call.method) {
        case 'read':
          return memoryFiles[fileName];
        case 'readDetailed':
          final content = memoryFiles[fileName];
          return <String, dynamic>{
            'ok': true,
            'exists': content != null,
            'content': content,
          };
        case 'write':
          memoryFiles[fileName] = args!['content'] as String;
          return true;
        case 'writeDetailed':
          memoryFiles[fileName] = args!['content'] as String;
          return <String, dynamic>{'ok': true};
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, (call) async {
      if (call.method == 'syncWidgetSnapshot' ||
          call.method == 'scheduleReminders') {
        return true;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(_storageChannel, null);
    messenger.setMockMethodCallHandler(_ritualsWidgetChannel, null);
  });

  group('V9.0-M2 字体资产与 6 级出版物排印标尺', () {
    test('WithYouMono 三档字重字体存在、非空且总大小严格小于 120KB', () {
      const fontPaths = <String>[
        'assets/fonts/WithYouMono-Regular.ttf',
        'assets/fonts/WithYouMono-Medium.ttf',
        'assets/fonts/WithYouMono-SemiBold.ttf',
      ];
      var totalBytes = 0;
      for (final path in fontPaths) {
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: '缺失子集字体文件: $path');
        final bytes = file.lengthSync();
        expect(bytes, greaterThan(0), reason: '字体文件不能为空: $path');
        totalBytes += bytes;
      }
      expect(
        totalBytes,
        lessThan(120 * 1024),
        reason: 'WithYouMono 三档总大小 ($totalBytes B) 必须严格 < 122880 B',
      );

      final pubspec = File('pubspec.yaml').readAsStringSync();
      expect(pubspec, contains('family: WithYouMono'));
      for (final path in fontPaths) {
        expect(pubspec, contains(path));
      }
    });

    test('6 级排印标尺：数字与铭牌用 WithYouMono + 无衬线回落，中文标题与正文保持无衬线非 serif', () {
      final displayNum = ThemeTypography.displayNumeralStyle(
        color: Colors.black,
      );
      final numeral = ThemeTypography.numeralStyle(color: Colors.black);
      final monoMeta = ThemeTypography.monoMetaStyle(color: Colors.black);
      final pageTitle = ThemeTypography.titleStyle(color: Colors.black);
      final sectionHeading = ThemeTypography.sectionHeadingStyle(
        color: Colors.black,
      );
      final body = ThemeTypography.bodyStyle(color: Colors.black);
      final editorialCaption = ThemeTypography.editorialCaptionStyle(
        color: Colors.black,
      );
      final meta = ThemeTypography.metaStyle(color: Colors.black);

      for (final style in <TextStyle>[displayNum, numeral, monoMeta]) {
        expect(style.fontFamily, ThemeTypography.monoNumeralFamily);
        expect(style.fontFamily, 'WithYouMono');
        expect(style.fontFamilyFallback, ThemeTypography.sansBodyFallback);
        expect(style.fontFamilyFallback, contains('sans-serif'));
        expect(style.fontFeatures, contains(const FontFeature.tabularFigures()));
      }

      for (final style in <TextStyle>[
        pageTitle,
        sectionHeading,
        body,
        editorialCaption,
        meta,
      ]) {
        expect(style.fontFamily, isNull);
        expect(style.fontFamily, isNot('serif'));
        expect(style.fontFamilyFallback, ThemeTypography.sansBodyFallback);
        expect(
          style.fontFamilyFallback!.any(
            (f) => f.toLowerCase() == 'serif' || f.toLowerCase().contains('songti'),
          ),
          isFalse,
          reason: '中文主体排印严禁回落至衬线字体',
        );
      }
      expect(AppTheme.albumTitleStyle.fontFamily, isNot('serif'));
      expect(displayNum.fontSize!, greaterThan(pageTitle.fontSize!));
      expect(pageTitle.fontSize!, greaterThan(sectionHeading.fontSize!));
      expect(sectionHeading.fontSize!, greaterThan(body.fontSize!));
      expect(body.fontSize!, greaterThan(editorialCaption.fontSize!));
      expect(numeral.fontSize!, greaterThan(monoMeta.fontSize!));
    });
  });

  group('V9.0-M2 六套纯色主题、石墨深灰中性低饱和与全色阶 WCAG AA', () {
    test('6 套主题含 4 浅 + 2 深，石墨深灰精准对齐色值、极低饱和度与全色阶高对比', () {
      expect(GalleryThemeId.values, hasLength(6));
      expect(GalleryThemePack.all, hasLength(6));
      expect(GalleryThemePack.all.where((p) => !p.isDark), hasLength(4));
      expect(GalleryThemePack.all.where((p) => p.isDark), hasLength(2));

      expect(GalleryThemeId.graphiteSlate.storageValue, 'graphite_slate');
      expect(GalleryThemeId.graphiteSlate.label, '石墨深灰');
      expect(GalleryThemeId.graphiteSlate.isDark, isTrue);
      expect(
        GalleryThemeId.fromStorage('graphite_slate'),
        GalleryThemeId.graphiteSlate,
      );

      final graphite = GalleryThemePack.of(GalleryThemeId.graphiteSlate);
      expect(graphite, same(GalleryThemePack.graphiteSlate));
      expect(graphite.canvasBase, const Color(0xFF151517));
      expect(graphite.paperSurface, const Color(0xFF1F1F22));
      expect(graphite.cardSurface, const Color(0xFF1F1F22));
      expect(graphite.surfaceSecondary, const Color(0xFF2A2A2E));
      expect(graphite.textPrimary, const Color(0xFFF2F2F4));
      expect(graphite.textSecondary, const Color(0xFFA6A6AE));
      expect(graphite.accent, const Color(0xFFC5C6CC));
      expect(graphite.onAccent, const Color(0xFF18181B));
      expect(graphite.secondaryAccent, const Color(0xFF74757C));
      expect(graphite.dangerColor, const Color(0xFFE88D98));
      expect(graphite.controlActiveBg, const Color(0xFFECECEF));
      expect(graphite.controlActiveFg, const Color(0xFF18181B));
      expect(graphite.cardBorderWidth, 0.6);
      expect(graphite.showHeaderSeal, isFalse);
      expect(graphite.showHeaderEditorialRule, isFalse);
      expect(graphite.usesHardEditorialOutline, isFalse);

      // 石墨深灰核心画布与点缀色严格保持中性哑灰极低饱和
      for (final neutralColor in <Color>[
        graphite.canvasBase,
        graphite.paperSurface,
        graphite.surfaceSecondary,
        graphite.accent,
        graphite.secondaryAccent,
      ]) {
        expect(
          HSVColor.fromColor(neutralColor).saturation,
          lessThanOrEqualTo(0.12),
          reason: '石墨深灰必须维持纯粹中性低饱和度: $neutralColor',
        );
      }

      // 全部 6 套主题全色阶 WCAG AA >= 4.5:1 且高对比主字 / 主控按钮 >= 7.0:1
      for (final pack in GalleryThemePack.all) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: pack.id,
          ambientTintEnabled: false,
        );
        expect(theme.isLight, !pack.isDark);
        expect(
          _contrastRatio(pack.textPrimary, pack.canvasBase),
          greaterThanOrEqualTo(7.0),
          reason: '${pack.label} textPrimary on canvasBase 必须 >= 7.0:1',
        );
        expect(
          _contrastRatio(pack.textPrimary, pack.paperSurface),
          greaterThanOrEqualTo(7.0),
          reason: '${pack.label} textPrimary on paperSurface 必须 >= 7.0:1',
        );
        expect(
          _contrastRatio(pack.controlActiveFg, pack.controlActiveBg),
          greaterThanOrEqualTo(7.0),
          reason: '${pack.label} controlActiveFg on controlActiveBg 必须 >= 7.0:1',
        );

        for (final bg in <MapEntry<String, Color>>[
          MapEntry('canvasBase', pack.canvasBase),
          MapEntry('paperSurface', pack.paperSurface),
          MapEntry('surfaceSecondary', pack.surfaceSecondary),
        ]) {
          expect(
            _contrastRatio(pack.textPrimary, bg.value),
            greaterThanOrEqualTo(4.5),
            reason: '${pack.label} textPrimary on ${bg.key}',
          );
          expect(
            _contrastRatio(pack.textSecondary, bg.value),
            greaterThanOrEqualTo(4.5),
            reason: '${pack.label} textSecondary on ${bg.key}',
          );
          expect(
            _contrastRatio(pack.accent, bg.value),
            greaterThanOrEqualTo(4.5),
            reason: '${pack.label} accent on ${bg.key}',
          );
          expect(
            _contrastRatio(pack.dangerColor, bg.value),
            greaterThanOrEqualTo(4.5),
            reason: '${pack.label} dangerColor on ${bg.key}',
          );
        }
        final dockDeleteBg = Color.alphaBlend(
          pack.dangerColor.withValues(alpha: pack.isDark ? 0.12 : 0.10),
          pack.glassFillElevated,
        );
        expect(
          _contrastRatio(pack.dangerColor, dockDeleteBg),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label} dangerColor on semi-transparent delete pill',
        );
        expect(
          _contrastRatio(pack.onAccent, pack.accent),
          greaterThanOrEqualTo(4.5),
          reason: '${pack.label} onAccent on accent',
        );
      }

      // 主题插值过渡至石墨深灰零异常
      final mid = GalleryThemePack.lerp(
        GalleryThemePack.warmPaper,
        GalleryThemePack.graphiteSlate,
        0.5,
      );
      expect(mid.id, GalleryThemeId.graphiteSlate);
      expect(
        GalleryThemePack.lerp(
          GalleryThemePack.warmPaper,
          GalleryThemePack.graphiteSlate,
          0.0,
        ),
        same(GalleryThemePack.warmPaper),
      );
      expect(
        GalleryThemePack.lerp(
          GalleryThemePack.warmPaper,
          GalleryThemePack.graphiteSlate,
          1.0,
        ),
        same(GalleryThemePack.graphiteSlate),
      );
    });
  });

  group('V9.0-M2 ThemeScheduleResolver 与 AlbumLibraryStore 昼夜随光', () {
    test('ThemeScheduleResolver 常规昼夜、跨午夜反转、相等兜底与 timeUntilNextBoundary 全覆盖', () {
      expect(ThemeScheduleMode.fromStorage('manual'), ThemeScheduleMode.manual);
      expect(ThemeScheduleMode.fromStorage('system'), ThemeScheduleMode.system);
      expect(
        ThemeScheduleMode.fromStorage('schedule'),
        ThemeScheduleMode.schedule,
      );
      expect(ThemeScheduleMode.fromStorage('unknown'), ThemeScheduleMode.manual);
      expect(ThemeScheduleMode.fromStorage(null), ThemeScheduleMode.manual);

      expect(
        ThemeScheduleResolver.normalizeMinutesOfDay(420, fallback: 600),
        420,
      );
      expect(
        ThemeScheduleResolver.normalizeMinutesOfDay(-1, fallback: 600),
        600,
      );
      expect(
        ThemeScheduleResolver.normalizeMinutesOfDay(1440, fallback: 600),
        600,
      );
      expect(
        ThemeScheduleResolver.normalizeMinutesOfDay(9999, fallback: -5),
        ThemeScheduleResolver.defaultDayStartMinutes,
      );

      expect(
        ThemeScheduleResolver.normalizeDayTheme(GalleryThemeId.porcelain),
        GalleryThemeId.porcelain,
      );
      expect(
        ThemeScheduleResolver.normalizeDayTheme(GalleryThemeId.graphiteSlate),
        GalleryThemeId.warmPaper,
      );
      expect(
        ThemeScheduleResolver.normalizeNightTheme(GalleryThemeId.graphiteSlate),
        GalleryThemeId.graphiteSlate,
      );
      expect(
        ThemeScheduleResolver.normalizeNightTheme(GalleryThemeId.seaSalt),
        GalleryThemeId.eveningCinema,
      );

      expect(ThemeScheduleResolver.formatMinutes(0), '00:00');
      expect(ThemeScheduleResolver.formatMinutes(420), '07:00');
      expect(ThemeScheduleResolver.formatMinutes(1260), '21:00');
      expect(ThemeScheduleResolver.formatMinutes(1439), '23:59');
      expect(ThemeScheduleResolver.formatMinutes(-60), '23:00');

      // 常规昼夜：07:00 (420) - 21:00 (1260)
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 0,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isTrue,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 419,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isTrue,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 420,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 720,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1259,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1260,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isTrue,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1439,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        isTrue,
      );

      // 跨午夜反转：20:00 (1200) 日间开始，06:00 (360) 夜间开始 -> 夜间为 [06:00, 20:00)
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 0,
          dayStartMinutes: 1200,
          nightStartMinutes: 360,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 359,
          dayStartMinutes: 1200,
          nightStartMinutes: 360,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 360,
          dayStartMinutes: 1200,
          nightStartMinutes: 360,
        ),
        isTrue,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1199,
          dayStartMinutes: 1200,
          nightStartMinutes: 360,
        ),
        isTrue,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1200,
          dayStartMinutes: 1200,
          nightStartMinutes: 360,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1439,
          dayStartMinutes: 1200,
          nightStartMinutes: 360,
        ),
        isFalse,
      );

      // 相等兜底：视作日间
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 420,
          dayStartMinutes: 420,
          nightStartMinutes: 420,
        ),
        isFalse,
      );
      expect(
        ThemeScheduleResolver.isNightAtMinutes(
          currentMinutes: 1300,
          dayStartMinutes: 420,
          nightStartMinutes: 420,
        ),
        isFalse,
      );

      // timeUntilNextBoundary 精确计算（日出前、日间中、入夜跨天、正好踩边界点）
      expect(
        ThemeScheduleResolver.timeUntilNextBoundary(
          now: DateTime(2026, 5, 20, 6, 30, 15),
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        const Duration(minutes: 29, seconds: 45),
      );
      expect(
        ThemeScheduleResolver.timeUntilNextBoundary(
          now: DateTime(2026, 5, 20, 7, 0, 0),
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        const Duration(hours: 14),
      );
      expect(
        ThemeScheduleResolver.timeUntilNextBoundary(
          now: DateTime(2026, 5, 20, 12, 0, 0),
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        const Duration(hours: 9),
      );
      expect(
        ThemeScheduleResolver.timeUntilNextBoundary(
          now: DateTime(2026, 5, 20, 21, 0, 0),
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        const Duration(hours: 10),
      );
      expect(
        ThemeScheduleResolver.timeUntilNextBoundary(
          now: DateTime(2026, 5, 20, 22, 30, 0),
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        const Duration(hours: 8, minutes: 30),
      );

      // resolve 在 3 种模式下的精确映射与异常昼夜主题自动纠偏
      expect(
        ThemeScheduleResolver.resolve(
          mode: ThemeScheduleMode.manual,
          manualThemeId: GalleryThemeId.graphiteSlate,
          dayThemeId: GalleryThemeId.seaSalt,
          nightThemeId: GalleryThemeId.eveningCinema,
          isSystemDark: false,
          currentMinutesOfDay: 720,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        GalleryThemeId.graphiteSlate,
      );
      expect(
        ThemeScheduleResolver.resolve(
          mode: ThemeScheduleMode.system,
          manualThemeId: GalleryThemeId.teaHerb,
          dayThemeId: GalleryThemeId.graphiteSlate, // 非法深色自动回落 warmPaper
          nightThemeId: GalleryThemeId.seaSalt, // 非法浅色自动回落 eveningCinema
          isSystemDark: false,
          currentMinutesOfDay: 1380,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        GalleryThemeId.warmPaper,
      );
      expect(
        ThemeScheduleResolver.resolve(
          mode: ThemeScheduleMode.system,
          manualThemeId: GalleryThemeId.teaHerb,
          dayThemeId: GalleryThemeId.porcelain,
          nightThemeId: GalleryThemeId.graphiteSlate,
          isSystemDark: true,
          currentMinutesOfDay: 720,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        GalleryThemeId.graphiteSlate,
      );
      expect(
        ThemeScheduleResolver.resolve(
          mode: ThemeScheduleMode.schedule,
          manualThemeId: GalleryThemeId.teaHerb,
          dayThemeId: GalleryThemeId.porcelain,
          nightThemeId: GalleryThemeId.graphiteSlate,
          isSystemDark: true,
          currentMinutesOfDay: 720,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        GalleryThemeId.porcelain,
      );
      expect(
        ThemeScheduleResolver.resolve(
          mode: ThemeScheduleMode.schedule,
          manualThemeId: GalleryThemeId.teaHerb,
          dayThemeId: GalleryThemeId.porcelain,
          nightThemeId: GalleryThemeId.graphiteSlate,
          isSystemDark: false,
          currentMinutesOfDay: 1300,
          dayStartMinutes: 420,
          nightStartMinutes: 1260,
        ),
        GalleryThemeId.graphiteSlate,
      );
    });

    test('AlbumLibraryStore 昼夜随光持久化回环、老数据向后兼容与 effectiveGalleryTheme 全模式输出', () async {
      final seed = buildTestSeasideAlbum();

      // 1) 老数据（无昼夜随光字段的旧版 library_state.json）向后兼容加载
      memoryFiles['library_state.json'] = jsonEncode(<String, dynamic>{
        'schemaVersion': 3,
        'coupleLabel': '林深 & 初夏',
        'galleryTheme': 'sea_salt',
        'themeAtmosphere': 'morning_light',
        'ambientTintEnabled': false,
        'categories': <String>['旅行', '日常'],
        'albums': <Map<String, dynamic>>[seed.toJson()],
      });

      final legacyStore = AlbumLibraryStore();
      addTearDown(legacyStore.dispose);
      await legacyStore.load();

      expect(legacyStore.galleryTheme, GalleryThemeId.seaSalt);
      expect(legacyStore.themeScheduleMode, ThemeScheduleMode.manual);
      expect(legacyStore.dayThemeId, GalleryThemeId.seaSalt);
      expect(legacyStore.nightThemeId, GalleryThemeId.eveningCinema);
      expect(
        legacyStore.dayStartMinutes,
        ThemeScheduleResolver.defaultDayStartMinutes,
      );
      expect(
        legacyStore.nightStartMinutes,
        ThemeScheduleResolver.defaultNightStartMinutes,
      );
      expect(
        legacyStore.effectiveGalleryTheme(
          platformBrightness: Brightness.dark,
          now: DateTime(2026, 5, 20, 23, 0),
        ),
        GalleryThemeId.seaSalt,
      );

      // 2) 配置跟随系统、自定义昼夜主题与时段并测试通知行为
      var notifyCount = 0;
      legacyStore.addListener(() => notifyCount++);

      legacyStore.setDayThemeId(GalleryThemeId.porcelain);
      legacyStore.setNightThemeId(GalleryThemeId.graphiteSlate);
      legacyStore.setThemeScheduleMinutes(
        dayStartMinutes: 8 * 60,
        nightStartMinutes: 20 * 60,
      );
      // manual 模式下平台亮度变更不触发多余通知
      final countBeforeManualBrightness = notifyCount;
      legacyStore.updatePlatformBrightness(Brightness.dark);
      expect(notifyCount, countBeforeManualBrightness);

      // 切到 system 模式
      legacyStore.setThemeScheduleMode(ThemeScheduleMode.system);
      expect(legacyStore.effectiveGalleryTheme(), GalleryThemeId.graphiteSlate);
      expect(legacyStore.activeThemePack, same(GalleryThemePack.graphiteSlate));

      final countBeforeSystemBrightness = notifyCount;
      legacyStore.updatePlatformBrightness(Brightness.light);
      expect(notifyCount, greaterThan(countBeforeSystemBrightness));
      expect(legacyStore.effectiveGalleryTheme(), GalleryThemeId.porcelain);
      expect(
        legacyStore.effectiveGalleryTheme(platformBrightness: Brightness.dark),
        GalleryThemeId.graphiteSlate,
      );

      // 切到 schedule 模式并测试精准昼夜切换
      legacyStore.setThemeScheduleMode(ThemeScheduleMode.schedule);
      expect(
        legacyStore.effectiveGalleryTheme(
          platformBrightness: Brightness.dark,
          now: DateTime(2026, 5, 20, 10, 0),
        ),
        GalleryThemeId.porcelain,
      );
      expect(
        legacyStore.effectiveGalleryTheme(
          platformBrightness: Brightness.light,
          now: DateTime(2026, 5, 20, 20, 0),
        ),
        GalleryThemeId.graphiteSlate,
      );

      await legacyStore.flush();

      // 3) 持久化回环：重新创建 Store 读取恢复
      final reloaded = AlbumLibraryStore();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.themeScheduleMode, ThemeScheduleMode.schedule);
      expect(reloaded.dayThemeId, GalleryThemeId.porcelain);
      expect(reloaded.nightThemeId, GalleryThemeId.graphiteSlate);
      expect(reloaded.dayStartMinutes, 8 * 60);
      expect(reloaded.nightStartMinutes, 20 * 60);
      expect(
        reloaded.effectiveGalleryTheme(now: DateTime(2026, 5, 20, 21, 30)),
        GalleryThemeId.graphiteSlate,
      );

      // 4) 手动选主题与暗室氛围兼容性
      reloaded.setGalleryTheme(GalleryThemeId.graphiteSlate);
      expect(reloaded.themeScheduleMode, ThemeScheduleMode.manual);
      expect(reloaded.galleryTheme, GalleryThemeId.graphiteSlate);
      expect(reloaded.nightThemeId, GalleryThemeId.graphiteSlate);
      // 已经是深色主题时切换 velvetDark 保持当前石墨深灰不硬写死 eveningCinema
      reloaded.setThemeAtmosphere(ThemeAtmosphere.velvetDark);
      expect(reloaded.effectiveGalleryTheme(), GalleryThemeId.graphiteSlate);
    });
  });

  group('V9.0-M2 微距光学层次（OpticalRimOverlay / OpticalSurfaceCard / opticalCardShadows）', () {
    testWidgets('全 6 套主题光学阴影令牌、受光细边与浮卡渲染零异常且支持降级关闭', (tester) async {
      for (final pack in GalleryThemePack.all) {
        final normalShadows = pack.opticalCardShadows();
        final compactShadows = pack.opticalCardShadows(compact: true);
        expect(normalShadows, hasLength(2));
        expect(compactShadows, hasLength(2));
        expect(
          normalShadows[1].blurRadius,
          greaterThan(normalShadows[0].blurRadius),
          reason: '${pack.label} 弥散环境影模糊半径应大于近距接触影',
        );
        expect(pack.opticalCardShadows(elevation: 0.0), isEmpty);
        expect(pack.opticalCardShadows(elevation: double.nan), isEmpty);
        expect(pack.topSpecularColor.a, greaterThan(0));
        expect(pack.opticalShadowInk, isNot(const Color(0xFF000000)));
      }

      for (final id in GalleryThemeId.values) {
        final theme = AdaptivePhotoTheme.fromGalleryTheme(
          themeId: id,
          ambientTintEnabled: false,
        );
        expect(theme.topSpecularColor, GalleryThemePack.of(id).topSpecularColor);
        expect(theme.opticalCardShadows(), hasLength(2));

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              backgroundColor: theme.canvasBase,
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SizedBox(
                    key: const Key('rim_enabled'),
                    width: 160,
                    height: 60,
                    child: OpticalRimOverlay(
                      theme: theme,
                      borderRadius: 18,
                      child: const ColoredBox(color: Colors.transparent),
                    ),
                  ),
                  SizedBox(
                    key: const Key('rim_disabled'),
                    width: 160,
                    height: 60,
                    child: OpticalRimOverlay(
                      theme: theme,
                      borderRadius: 18,
                      enabled: false,
                      child: const Text('rim_off'),
                    ),
                  ),
                  OpticalSurfaceCard(
                    key: const Key('optical_card_full'),
                    theme: theme,
                    padding: const EdgeInsets.all(12),
                    child: Text('光学浮卡 ${id.label}'),
                  ),
                  OpticalSurfaceCard(
                    key: const Key('optical_card_flat'),
                    theme: theme,
                    suppressShadow: true,
                    showRim: false,
                    child: const Text('平层浮卡'),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const Key('rim_enabled')),
            matching: find.byType(CustomPaint),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('rim_disabled')),
            matching: find.byType(CustomPaint),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('optical_card_flat')),
            matching: find.byType(CustomPaint),
          ),
          findsNothing,
        );
        final flatContainer = tester.widget<Container>(
          find.descendant(
            of: find.byKey(const Key('optical_card_flat')),
            matching: find.byType(Container),
          ),
        );
        final flatDec = flatContainer.decoration as BoxDecoration;
        expect(flatDec.boxShadow, isEmpty);
        expect(tester.takeException(), isNull);
      }
    });
  });

  group('V9.0-M2 ThemePaletteSheet 极端小屏 320x568 @1.5x 全交互无溢出', () {
    testWidgets('6 套主题切换、跟随系统昼夜分设、定时步进调整与零 FlutterError', (tester) async {
      final errors = <FlutterErrorDetails>[];
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        errors.add(details);
      };
      addTearDown(() {
        FlutterError.onError = prevOnError;
      });

      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final store = AlbumLibraryStore();
      addTearDown(store.dispose);
      await store.load(initialSeedAlbum: buildTestSeasideAlbum());

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(1.5),
          ),
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      showThemePaletteSheet(
                        context,
                        libraryStore: store,
                        theme: AdaptivePhotoTheme.fallbackLight,
                      );
                    },
                    child: const Text('打开主题画板'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开主题画板'));
      await tester.pumpAndSettle();

      // 1) 6 张样卡全部挂载，横滑点选第 6 套「石墨深灰」
      for (final id in GalleryThemeId.values) {
        expect(
          find.byKey(Key('theme_option_${id.storageValue}')),
          findsOneWidget,
        );
      }
      final graphiteCard = find.byKey(
        const Key('theme_option_graphite_slate'),
      );
      await tester.ensureVisible(graphiteCard);
      await tester.pumpAndSettle();
      await tester.tap(graphiteCard);
      await tester.pumpAndSettle();
      expect(store.galleryTheme, GalleryThemeId.graphiteSlate);
      expect(store.themeScheduleMode, ThemeScheduleMode.manual);

      // 2) 切换「跟随系统」，确认出现日/夜徽标与分别设定提示，并点击浅/深卡分别设定
      final systemBtn = find.byKey(const Key('theme_schedule_system'));
      await tester.ensureVisible(systemBtn);
      await tester.pumpAndSettle();
      await tester.tap(systemBtn);
      await tester.pumpAndSettle();
      expect(store.themeScheduleMode, ThemeScheduleMode.system);
      expect(find.text('点击上方浅色/深色卡可分别设定昼夜主题'), findsOneWidget);
      expect(
        find.byKey(Key('theme_role_badge_${store.dayThemeId.storageValue}')),
        findsOneWidget,
      );
      expect(
        find.byKey(Key('theme_role_badge_${store.nightThemeId.storageValue}')),
        findsOneWidget,
      );

      // 在自动模式下点击浅色卡（月光冷灰）仅更新 dayThemeId，模式保持 system
      final porcelainCard = find.byKey(const Key('theme_option_porcelain'));
      await tester.ensureVisible(porcelainCard);
      await tester.pumpAndSettle();
      await tester.tap(porcelainCard);
      await tester.pumpAndSettle();
      expect(store.themeScheduleMode, ThemeScheduleMode.system);
      expect(store.dayThemeId, GalleryThemeId.porcelain);

      // 点击深色卡（静夜暖炭）更新 nightThemeId，模式仍保持 system
      final cinemaCard = find.byKey(const Key('theme_option_evening_cinema'));
      await tester.ensureVisible(cinemaCard);
      await tester.pumpAndSettle();
      await tester.tap(cinemaCard);
      await tester.pumpAndSettle();
      expect(store.themeScheduleMode, ThemeScheduleMode.system);
      expect(store.nightThemeId, GalleryThemeId.eveningCinema);

      // 3) 切换「定时昼夜」，验证默认 07:00 / 21:00 与 ±1 小时步进控件
      final scheduleBtn = find.byKey(const Key('theme_schedule_schedule'));
      await tester.ensureVisible(scheduleBtn);
      await tester.pumpAndSettle();
      await tester.tap(scheduleBtn);
      await tester.pumpAndSettle();
      expect(store.themeScheduleMode, ThemeScheduleMode.schedule);
      expect(find.text('07:00 日间'), findsOneWidget);
      expect(find.text('21:00 夜间'), findsOneWidget);

      final dayPlus = find.byKey(const Key('theme_schedule_day_plus'));
      await tester.ensureVisible(dayPlus);
      await tester.pumpAndSettle();
      await tester.tap(dayPlus);
      await tester.pumpAndSettle();
      expect(store.dayStartMinutes, 8 * 60);
      expect(find.text('08:00 日间'), findsOneWidget);

      final dayMinus = find.byKey(const Key('theme_schedule_day_minus'));
      await tester.tap(dayMinus);
      await tester.pumpAndSettle();
      expect(store.dayStartMinutes, 7 * 60);

      final nightPlus = find.byKey(const Key('theme_schedule_night_plus'));
      await tester.ensureVisible(nightPlus);
      await tester.pumpAndSettle();
      await tester.tap(nightPlus);
      await tester.pumpAndSettle();
      expect(store.nightStartMinutes, 22 * 60);
      expect(find.text('22:00 夜间'), findsOneWidget);

      final nightMinus = find.byKey(const Key('theme_schedule_night_minus'));
      await tester.tap(nightMinus);
      await tester.pumpAndSettle();
      expect(store.nightStartMinutes, 21 * 60);

      // 4) 切回手动并关闭抽屉
      final manualBtn = find.byKey(const Key('theme_schedule_manual'));
      await tester.ensureVisible(manualBtn);
      await tester.pumpAndSettle();
      await tester.tap(manualBtn);
      await tester.pumpAndSettle();
      expect(store.themeScheduleMode, ThemeScheduleMode.manual);

      final closeBtn = find.byKey(const Key('theme_palette_close_btn'));
      await tester.ensureVisible(closeBtn);
      await tester.pumpAndSettle();
      await tester.tap(closeBtn);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('theme_palette_sheet')), findsNothing);
      expect(tester.takeException(), isNull);
      expect(
        errors,
        isEmpty,
        reason:
            '320x568 @1.5x 极端小屏下严禁出现任何 FlutterError/溢出: ${errors.map((e) => e.exceptionAsString()).join('; ')}',
      );
    });
  });

  group('V9.0-M2 RitualsStore.buildWidgetSnapshot 昼夜透传与覆盖优先', () {
    test('无覆盖时按昼夜策略解析并透传全部 6 个新字段；设置 themeOverride 时严格覆盖优先', () async {
      final libraryStore = AlbumLibraryStore();
      final ritualsStore = RitualsStore();
      addTearDown(libraryStore.dispose);
      addTearDown(ritualsStore.dispose);

      await libraryStore.load(initialSeedAlbum: buildTestSeasideAlbum());
      await ritualsStore.load();

      // 1) 手动石墨深灰且无 themeOverride
      libraryStore.setGalleryTheme(GalleryThemeId.graphiteSlate);
      final manualSnap = ritualsStore.buildWidgetSnapshot(
        libraryStore,
        now: DateTime(2026, 5, 20, 14, 0),
      );
      expect(manualSnap['themeId'], 'graphite_slate');
      expect(manualSnap['hasThemeOverride'], isFalse);
      expect(manualSnap['themeScheduleMode'], 'manual');
      expect(manualSnap['nightThemeId'], 'graphite_slate');
      expect(manualSnap['dayStartMinutes'], 420);
      expect(manualSnap['nightStartMinutes'], 1260);

      // 2) 定时昼夜：日间 porcelain / 夜间 graphite_slate，08:00 - 20:00
      libraryStore.setDayThemeId(GalleryThemeId.porcelain);
      libraryStore.setNightThemeId(GalleryThemeId.graphiteSlate);
      libraryStore.setThemeScheduleMinutes(
        dayStartMinutes: 8 * 60,
        nightStartMinutes: 20 * 60,
      );
      libraryStore.setThemeScheduleMode(ThemeScheduleMode.schedule);

      final daySnap = ritualsStore.buildWidgetSnapshot(
        libraryStore,
        now: DateTime(2026, 5, 20, 10, 30),
      );
      expect(daySnap['themeId'], 'porcelain');
      expect(daySnap['hasThemeOverride'], isFalse);
      expect(daySnap['themeScheduleMode'], 'schedule');
      expect(daySnap['dayThemeId'], 'porcelain');
      expect(daySnap['nightThemeId'], 'graphite_slate');
      expect(daySnap['dayStartMinutes'], 8 * 60);
      expect(daySnap['nightStartMinutes'], 20 * 60);

      final nightSnap = ritualsStore.buildWidgetSnapshot(
        libraryStore,
        now: DateTime(2026, 5, 20, 22, 0),
      );
      expect(nightSnap['themeId'], 'graphite_slate');
      expect(nightSnap['hasThemeOverride'], isFalse);
      expect(nightSnap['themeScheduleMode'], 'schedule');

      // 3) 跟随系统：按平台亮度透出有效主题
      libraryStore.setThemeScheduleMode(ThemeScheduleMode.system);
      libraryStore.updatePlatformBrightness(Brightness.dark, notify: false);
      final sysDarkSnap = ritualsStore.buildWidgetSnapshot(
        libraryStore,
        now: DateTime(2026, 5, 20, 12, 0),
      );
      expect(sysDarkSnap['themeId'], 'graphite_slate');
      expect(sysDarkSnap['themeScheduleMode'], 'system');

      // 4) 设置小组件专属 themeOverride -> 无论昼夜模式如何，严格遵循 themeOverride 优先
      await ritualsStore.updateWidgetPreference(
        ritualsStore.widgetPreference.copyWith(themeOverride: 'tea_herb'),
        libraryStore: libraryStore,
      );
      libraryStore.setThemeScheduleMode(ThemeScheduleMode.schedule);
      final overrideSnap = ritualsStore.buildWidgetSnapshot(
        libraryStore,
        now: DateTime(2026, 5, 20, 23, 30),
      );
      expect(overrideSnap['themeId'], 'tea_herb');
      expect(overrideSnap['hasThemeOverride'], isTrue);
      expect(overrideSnap['themeScheduleMode'], 'schedule');
      expect(overrideSnap['dayThemeId'], 'porcelain');
      expect(overrideSnap['nightThemeId'], 'graphite_slate');
      expect(overrideSnap['dayStartMinutes'], 8 * 60);
      expect(overrideSnap['nightStartMinutes'], 20 * 60);
    });
  });
}
